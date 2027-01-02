module vpanda

// Browser: spawn the engine on demand (Lightpanda by default, Chromium
// optional), connect the WS, create pages, and shut the process down
// deterministically in close(). The pattern follows builder's proven
// CDP path: both backends via /json/version + Target.createTarget/
// attach flatten (Lightpanda telemetry off; Chromium headless with a
// temporary profile). The effective capability is updated from runtime
// enable probing, not version assumptions.

import json2
import net
import net.http
import os
import time

pub struct LaunchOptions {
pub:
	backend           BackendKind = .lightpanda
	binary            string
	port              int
	timeout_ms        int = 30000
	launch_timeout_ms int = 30000
	// auto_download: when no local Lightpanda binary is found, download
	// the pinned release (checksum verified) into cache_dir.
	// force_download forces the download path even when a local binary
	// exists (test/version refresh).
	auto_download bool = true
	force_download bool
	cache_dir       string // '' → ~/.cache/vpanda
	// auto_recover: when the engine dies mid-flight (LMK kill, crash),
	// relaunch it, recreate registered pages, reload each page's last
	// URL, and retry the failed call exactly once. Off means the death
	// error is surfaced as-is.
	auto_recover bool = true
	// Dialog handling: auto_dismiss_dialogs accepts/dismisses JS dialogs
	// (alert/confirm/prompt) as they open, with dialog_accept and
	// dialog_prompt_text for prompts. Off keeps dialogs queued for
	// manual Page.handle_dialog calls.
	auto_dismiss_dialogs bool
	dialog_accept        bool = true
	dialog_prompt_text   string
}

// NetworkEntry is one network log entry (from a responseReceived event).
// headers holds only the security-relevant response headers (filtered
// like builder's CDP client); set-cookie is split into names/attrs
// without values.
pub struct NetworkEntry {
pub mut:
	request_id      string
	url             string
	method          string
	status          int
	mime_type       string
	resource_type   string
	headers         map[string]string
	set_cookie_names []string
	set_cookie_attrs []string
	timestamp       f64
}

// DialogInfo describes one queued JavaScript dialog (alert/confirm/prompt).
pub struct DialogInfo {
pub:
	session_id     string
	message        string
	dialog_type    string
	default_prompt string
}

// InterceptedRequest is one request paused by Fetch interception.
pub struct InterceptedRequest {
pub:
	request_id    string
	url           string
	method        string
	resource_type string
}

pub struct Browser {
pub mut:
	backend     BackendKind
	transport   &WsTransport
	pipeline    Pipeline
	process     &os.Process
	binary      string
	port        int
	profile_dir string // temporary Chromium profile dir ('' for Lightpanda)
	targets     []string // all created page targets
	next_id     int
	call_timeout_ms int = 30000
	events      Demux // events interrupted while awaiting a response, for wait_*
	notes       []string
	inflight    map[string]bool // unfinished network requests (network idle)
	net_pending map[string]NetworkEntry
	net_log     []NetworkEntry
	launch_opts LaunchOptions // kept for relaunch on auto-recovery
	pages       []&Page       // all created pages (for recovery)
	session_map map[string]string // old → new sessionId after relaunch
	recovering  bool
	closing     bool
	// safe_evaluate_next marks the next Runtime.evaluate call as a
	// read-only/idempotent one whose recovery-retry is safe (set only
	// by read helpers; consumed by the next call_cdp).
	safe_evaluate_next bool
	contexts    map[string]int // frameId → execution contextId (frame evaluate)
	ignore_ids  map[int]bool // response ids of fire-and-forget handles
	intercepted []InterceptedRequest
	pending_dialogs []DialogInfo
	intercept_auto_continue bool
}

fn free_port() !int {
	mut l := net.listen_tcp(.ip, '127.0.0.1:0')!
	addr := l.addr()!
	port := int(addr.port()!)
	l.close()!
	return port
}

fn version_ws_url(body string) string {
	decoded := json2.decode[json2.Any](body, json2.DecoderOptions{}) or { return '' }
	if decoded is map[string]json2.Any {
		m := decoded.clone()
		return str_of(any_at(m, 'webSocketDebuggerUrl'))
	}
	return ''
}

// kill_process terminates the process deterministically: SIGTERM, a
// short wait, SIGKILL if still alive, then reap. Total failure is an error.
fn kill_process(mut p &os.Process) ! {
	if p.is_alive() {
		p.signal_term()
	}
	deadline := time.now().unix_milli() + 2000
	for p.is_alive() && time.now().unix_milli() < deadline {
		time.sleep(50 * time.millisecond)
	}
	if p.is_alive() {
		p.signal_kill()
	}
	p.wait()
	if p.is_alive() {
		return error('browser process still alive after SIGTERM+SIGKILL')
	}
}

// launch spawns Lightpanda and connects its CDP transport.
pub fn launch() !&Browser {
	return launch_with(LaunchOptions{})
}

pub fn launch_with(opts LaunchOptions) !&Browser {
	mut resolved_backend := opts.backend
	if opts.backend == .auto {
		lp_found := (opts.binary != '' && os.exists(opts.binary)) || lightpanda_binary_found()
		resolved_backend = resolve_auto_backend(.auto, lp_found, chromium_binary_found())
	}
	if resolved_backend == .chromium {
		return launch_chromium(opts)
	}
	force_download := opts.force_download || os.getenv('VPANDA_FORCE_DOWNLOAD') == '1'
	mut binary := opts.binary
	if binary == '' && !force_download {
		found := os.find_abs_path_of_executable('lightpanda') or { '' }
		resolved := resolve_binary(os.getenv('VPANDA_BINARY'), found, os.home_dir())
		if os.exists(resolved) {
			binary = resolved
		}
	}
	if binary == '' {
		if opts.auto_download || force_download {
			mut cache_root := opts.cache_dir
			if cache_root == '' {
				cache_root = '${os.home_dir()}/.cache/vpanda'
			}
			binary = ensure_lightpanda_binary(cache_root)!
		} else {
			return error('Lightpanda binary not found (set VPANDA_BINARY, PATH, or ~/.local/bin/lightpanda; auto_download is off)')
		}
	}
	if !os.exists(binary) {
		return error('Lightpanda binary not found: ${binary} (set VPANDA_BINARY, PATH, or ~/.local/bin/lightpanda)')
	}
	mut port := opts.port
	if port == 0 {
		port = free_port()!
	}

	mut proc := os.new_process(binary)
	proc.set_args([
		'serve',
		'--host', '127.0.0.1',
		'--port', '${port}',
		'--log-level', 'error',
	])
	proc.set_environment({
		'PATH':                        os.getenv('PATH')
		'HOME':                        os.home_dir()
		'LIGHTPANDA_DISABLE_TELEMETRY': 'true'
	})
	proc.run()

	// Poll /json/version until the debugging endpoint is ready.
	mut ws_url := ''
	deadline := time.now().unix_milli() + i64(opts.launch_timeout_ms)
	for time.now().unix_milli() < deadline {
		if !proc.is_alive() {
			return error('Lightpanda process (${binary}) exited before the CDP endpoint was ready')
		}
		if r := http.get('http://127.0.0.1:${port}/json/version') {
			ws_url = version_ws_url(r.body)
			if ws_url != '' {
				break
			}
		}
		time.sleep(200 * time.millisecond)
	}
	if ws_url == '' {
		kill_process(mut proc) or {}
		return error('debugging endpoint http://127.0.0.1:${port}/json/version did not respond within ${opts.launch_timeout_ms}ms')
	}

	mut transport := new_ws_transport(ws_url) or {
		kill_process(mut proc) or {}
		return error('CDP WebSocket connection failed: ${err}')
	}

	return &Browser{
		backend:         .lightpanda
		transport:       transport
		pipeline:        Pipeline{
			capability:   lightpanda_capability()
			backend_name: 'lightpanda'
		}
		process:         proc
		binary:          binary
		port:            port
		call_timeout_ms: opts.timeout_ms
		inflight:        {}
		net_pending:     {}
		launch_opts:     opts
		session_map:     {}
		contexts:        {}
		ignore_ids:      {}
	}
}

fn resolve_chromium_binary(explicit string) string {
	if explicit != '' {
		return explicit
	}
	env := os.getenv('VPANDA_CHROMIUM')
	if env != '' {
		return env
	}
	for name in ['google-chrome', 'google-chrome-stable', 'chromium', 'chromium-browser'] {
		found := os.find_abs_path_of_executable(name) or { '' }
		if found != '' {
			return found
		}
	}
	return ''
}

// launch_chromium spawns headless Chromium and connects at browser
// level (from /json/version), exactly like Lightpanda: pages are made
// with Target.createTarget + flatten attach in new_page, which is what
// makes multi-page work here too. Arguments follow builder's proven
// pattern for headless Chrome.
fn launch_chromium(opts LaunchOptions) !&Browser {
	binary := resolve_chromium_binary(opts.binary)
	if binary == '' || !os.exists(binary) {
		return error('Chromium binary not found (set LaunchOptions.binary, env VPANDA_CHROMIUM, or install google-chrome/chromium on PATH)')
	}
	mut port := opts.port
	if port == 0 {
		port = free_port()!
	}
	profile := '${os.temp_dir()}/vpanda-chrome-${port}'
	os.mkdir_all(profile)!

	mut proc := os.new_process(binary)
	proc.set_args([
		'--headless',
		'--disable-gpu',
		'--no-sandbox',
		'--hide-scrollbars',
		'--remote-debugging-port=${port}',
		'--remote-debugging-address=127.0.0.1',
		'--user-data-dir=${profile}',
		'about:blank',
	])
	proc.set_environment({
		'PATH': os.getenv('PATH')
		'HOME': os.home_dir()
	})
	proc.run()

	mut ws_url := ''
	deadline := time.now().unix_milli() + i64(opts.launch_timeout_ms)
	for time.now().unix_milli() < deadline {
		if !proc.is_alive() {
			os.rmdir_all(profile) or {}
			return error('Chromium process (${binary}) exited before the CDP endpoint was ready')
		}
		if r := http.get('http://127.0.0.1:${port}/json/version') {
			ws_url = version_ws_url(r.body)
			if ws_url != '' {
				break
			}
		}
		time.sleep(200 * time.millisecond)
	}
	if ws_url == '' {
		kill_process(mut proc) or {}
		os.rmdir_all(profile) or {}
		return error('debugging endpoint http://127.0.0.1:${port}/json/version did not respond within ${opts.launch_timeout_ms}ms')
	}

	mut transport := new_ws_transport(ws_url) or {
		kill_process(mut proc) or {}
		os.rmdir_all(profile) or {}
		return error('CDP WebSocket connection (chromium) failed: ${err}')
	}

	return &Browser{
		backend:         .chromium
		transport:       transport
		pipeline:        Pipeline{
			capability:   chromium_capability()
			backend_name: 'chromium'
		}
		process:         proc
		binary:          binary
		port:            port
		profile_dir:     profile
		call_timeout_ms: opts.timeout_ms
		inflight:        {}
		net_pending:     {}
		launch_opts:     opts
		session_map:     {}
		contexts:        {}
		ignore_ids:      {}
	}
}

// result_str reads a string field from a CDP response result ('' if absent).
fn result_str(frame Frame, key string) string {
	result := frame.result_value()
	if result is map[string]json2.Any {
		m := result.clone()
		return str_of(any_at(m, key))
	}
	return ''
}

// mapped_session follows the old → new sessionId mapping after a
// relaunch (recovery), so calling Pages never notice.
fn (mut b Browser) mapped_session(session_id string) string {
	mut cur := session_id
	for _ in 0 .. 16 {
		if cur in b.session_map {
			cur = b.session_map[cur]
		} else {
			break
		}
	}
	return cur
}

fn (mut b Browser) is_transport_dead(msg string) bool {
	if !isnil(b.transport) && b.transport.closed {
		return true
	}
	return msg.contains('already closed') || msg.contains('closed socket')
		|| msg.contains('roken pipe') || msg.contains('connection reset')
}

// is_retry_safe_method reports whether repeating this CDP method after
// an engine death cannot double-apply its effect. Reads and idempotent
// setters are safe; everything else (input dispatch, reload, dialog
// answers, Fetch decisions) is outcome-uncertain: the engine may have
// executed it just before dying.
fn (mut b Browser) is_retry_safe_method(method string) bool {
	return method in ['Page.navigate', 'Page.getFrameTree', 'Page.getNavigationHistory',
		'Network.getCookies', 'Network.setCookie', 'Network.clearBrowserCookies',
		'DOM.getDocument', 'DOM.querySelector',
		'Emulation.setDeviceMetricsOverride', 'Emulation.setUserAgentOverride',
		'Emulation.setEmulatedMedia']
}

// call_cdp sends one request; when the transport dies mid-flight
// (engine killed by LMK / crash) and auto_recover is on, it relaunches
// the engine and recreates registered pages. Retry-safe calls (reads,
// idempotent setters, and Runtime.evaluate flagged safe by read
// helpers) are then retried exactly once. Uncertain calls are NOT
// retried — recovery still restores the session, but the caller gets
// an explicit uncertain-outcome error instead of a possible
// double-execution (e.g. a submit click that landed before the death).
pub fn (mut b Browser) call_cdp(facade_method string, method string, params json2.Any, session_id string, timeout_ms int) !Frame {
	safe_eval := b.safe_evaluate_next
	b.safe_evaluate_next = false
	return b.call_cdp_inner(facade_method, method, params, session_id, timeout_ms) or {
		if b.launch_opts.auto_recover && !b.closing && !b.recovering
			&& b.is_transport_dead(err.msg()) {
			b.recover()!
			if !safe_eval && !b.is_retry_safe_method(method) {
				return error('outcome uncertain after engine death during ${method} on backend ${b.pipeline.backend_name}: engine relaunched and pages recreated, but the call was NOT retried because it may have executed before dying: ${err.msg()}')
			}
			return b.call_cdp_inner(facade_method, method, params, session_id, timeout_ms)
		}
		return error(err.msg())
	}
}

// recover relaunches the engine and recreates registered pages
// (new target/session, enable+probe, re-navigate to the last URL).
fn (mut b Browser) recover() ! {
	b.recovering = true
	defer {
		b.recovering = false
	}
	old_transport := b.transport
	mut old_process := b.process
	old_profile := b.profile_dir

	opts := LaunchOptions{
		backend:           b.backend
		binary:            b.binary
		port:              0
		timeout_ms:        b.launch_opts.timeout_ms
		launch_timeout_ms: b.launch_opts.launch_timeout_ms
		auto_download:     b.launch_opts.auto_download
		force_download:    false
		cache_dir:         b.launch_opts.cache_dir
		auto_recover:      b.launch_opts.auto_recover
	}
	fresh := launch_with(opts)!

	b.transport = fresh.transport
	b.process = fresh.process
	b.port = fresh.port
	b.profile_dir = fresh.profile_dir
	b.pipeline = fresh.pipeline
	b.targets = fresh.targets
	b.events = Demux{}
	b.inflight = {}
	b.net_pending = {}
	b.net_log = []
	b.contexts = {}
	b.ignore_ids = {}
	b.intercepted = []
	b.pending_dialogs = []

	old_transport.close_ws()
	kill_process(mut old_process) or {}
	if old_profile != '' && old_profile != b.profile_dir {
		os.rmdir_all(old_profile) or {}
	}

	timeout := b.call_timeout_ms
	for i in 0 .. b.pages.len {
		mut page := b.pages[i]
		created := b.call_cdp_inner('target', 'Target.createTarget', json2.Any(map[string]json2.Any{
			'url': 'about:blank',
		}), '', timeout)!
		tid := result_str(created, 'targetId')
		attached := b.call_cdp_inner('target', 'Target.attachToTarget', json2.Any(map[string]json2.Any{
			'targetId': tid
			'flatten':  true,
		}), '', timeout)!
		new_sid := result_str(attached, 'sessionId')
		b.session_map[page.session_id] = new_sid
		page.session_id = new_sid
		page.target_id = tid
		b.targets << tid
		b.call_cdp_inner('page', 'Page.enable', json2.null, new_sid, timeout)!
		b.pipeline.capability = apply_probe(b.pipeline.capability, 'Page', true)
		b.probe_domains(new_sid)
		if page.last_url != '' {
			page.goto(page.last_url)!
		}
	}
}

// call_cdp_inner sends one request and waits for the response with the
// same id; events interrupted along the way are queued in events for
// later wait_* calls.
fn (mut b Browser) call_cdp_inner(facade_method string, method string, params json2.Any, session_id string, timeout_ms int) !Frame {
	sid := b.mapped_session(session_id)
	b.next_id++
	req := CdpRequest{
		id:         b.next_id
		method:     method
		params:     params
		session_id: sid
	}
	prepared := b.pipeline.prepare(facade_method, req)!
	b.transport.send(prepared.to_json())!
	deadline := time.now().unix_milli() + i64(timeout_ms)
	for time.now().unix_milli() < deadline {
		remaining := int(deadline - time.now().unix_milli())
		if remaining <= 0 {
			break
		}
		raw := b.transport.recv_timeout(remaining) or {
			return error('timeout waiting for CDP response ${method} after ${timeout_ms}ms on backend ${b.pipeline.backend_name}')
		}
		mut frame := classify_frame(raw)!
		if frame.is_response() && frame.response_id() in b.ignore_ids {
			b.ignore_ids.delete(frame.response_id())
			continue
		}
		if frame.is_response() && frame.response_id() == prepared.id {
			return b.pipeline.finish(facade_method, req, mut frame)!
		}
		b.events.pending << frame
		b.note_frame_event(frame)
		b.maybe_auto_handle(frame)
	}
	return error('timeout waiting for CDP response ${method} after ${timeout_ms}ms on backend ${b.pipeline.backend_name}')
}

// call_raw sends a CDP call without the capability route check — for
// domain probing (the 'target' facade is always native so prepare
// passes; the error context says so as-is).
pub fn (mut b Browser) call_raw(method string, params json2.Any, session_id string, timeout_ms int) !Frame {
	return b.call_cdp('target', method, params, session_id, timeout_ms)
}

// probe_domains updates the effective capability from runtime enable
// results against the running binary; outcomes land in notes.
// The Input domain is not probed via enable: CDP has no Input.enable
// command (Chromium rejects it too) — its support comes from the
// backend declaration table (Lightpanda: no; Chromium: yes).
fn (mut b Browser) probe_domains(session_id string) {
	for domain in ['Runtime', 'DOM', 'Network'] {
		mut ok := false
		mut detail := ''
		if f := b.call_raw('${domain}.enable', json2.null, session_id, 2000) {
			assert f.is_response()
			ok = true
		} else {
			detail = err.msg()
		}
		b.pipeline.capability = apply_probe(b.pipeline.capability, domain, ok)
		if ok {
			b.notes << 'probe ${domain}.enable: ok'
		} else {
			b.notes << 'probe ${domain}.enable: failed (${detail})'
		}
	}
}

// note_frame_event tracks execution contexts per frame from Runtime
// events, for frame-scoped evaluation.
fn (mut b Browser) note_frame_event(frame Frame) {
	if frame.is_response() {
		return
	}
	params_any := frame.event_params()
	match frame.event_method() {
		'Runtime.executionContextCreated' {
			if params_any is map[string]json2.Any {
				pm := params_any.clone()
				ctx_any := any_at(pm, 'context')
				if ctx_any is map[string]json2.Any {
					cm := ctx_any.clone()
					cid := int_of(any_at(cm, 'id'))
					aux_any := any_at(cm, 'auxData')
					if aux_any is map[string]json2.Any {
						am := aux_any.clone()
						fid := str_of(any_at(am, 'frameId'))
						if fid != '' && cid != 0 {
							b.contexts[fid] = cid
						}
					}
				}
			}
		}
		'Runtime.executionContextDestroyed' {
			if params_any is map[string]json2.Any {
				pm := params_any.clone()
				cid := int_of(any_at(pm, 'executionContextId'))
				mut dead := []string{}
				for fid, cv in b.contexts {
					if cv == cid {
						dead << fid
					}
				}
				for fid in dead {
					b.contexts.delete(fid)
				}
			}
		}
		'Runtime.executionContextsCleared' {
			b.contexts = {}
		}
		else {}
	}
}

fn (mut b Browser) send_fire_and_forget(method string, params json2.Any, session_id string) {
	b.next_id++
	b.ignore_ids[b.next_id] = true
	req := CdpRequest{
		id:         b.next_id
		method:     method
		params:     params
		session_id: session_id
	}
	b.transport.send(req.to_json()) or {}
}

// maybe_auto_handle consumes dialog/intercept events in auto modes
// right where they are stashed (call/pump loops), because a blocked
// page script cannot proceed until the dialog/request is answered.
// In manual modes the events stay queued for process_network_events.
fn (mut b Browser) maybe_auto_handle(frame Frame) {
	if frame.is_response() {
		return
	}
	method := frame.event_method()
	if method == 'Page.javascriptDialogOpening' && b.launch_opts.auto_dismiss_dialogs {
		b.send_fire_and_forget('Page.handleJavaScriptDialog', json2.Any(map[string]json2.Any{
			'accept':     b.launch_opts.dialog_accept
			'promptText': b.launch_opts.dialog_prompt_text
		}), frame.session_id())
		// Consumed: remove the copy just queued by the caller.
		if b.events.pending.len > 0 {
			b.events.pending.delete(b.events.pending.len - 1)
		}
		return
	}
	if method == 'Fetch.requestPaused' && b.intercept_auto_continue {
		mut rid := ''
		params_any := frame.event_params()
		if params_any is map[string]json2.Any {
			pm := params_any.clone()
			rid = str_of(any_at(pm, 'requestId'))
		}
		if rid != '' {
			b.handle_network_event(frame)
			b.send_fire_and_forget('Fetch.continueRequest', json2.Any(map[string]json2.Any{
				'requestId': rid
			}), frame.session_id())
			if b.events.pending.len > 0 {
				b.events.pending.delete(b.events.pending.len - 1)
			}
		}
	}
}

// pump_events waits up to timeout_ms for one incoming frame and queues
// it in events (for pumping outside call_cdp, e.g. wait_for_network_idle).
// Timeout/dead connection is false, not an error.
fn (mut b Browser) pump_events(timeout_ms int) bool {
	raw := b.transport.recv_timeout(timeout_ms) or { return false }
	frame := classify_frame(raw) or { return true }
	b.events.pending << frame
	b.note_frame_event(frame)
	b.maybe_auto_handle(frame)
	return true
}

// split_set_cookie splits a combined Set-Cookie header value at commas
// that start a new cookie (token followed by '='), leaving commas inside
// attribute values (e.g. Expires dates) intact.
fn split_set_cookie(value string) []string {
	mut parts := []string{}
	mut start := 0
	bytes := value.bytes()
	mut i := 0
	for i < bytes.len {
		if bytes[i] == 44 {
			mut j := i + 1
			for j < bytes.len && (bytes[j] == 32 || bytes[j] == 9) {
				j++
			}
			mut k := j
			for k < bytes.len && bytes[k] != 44 && bytes[k] != 59 && bytes[k] != 61
				&& bytes[k] != 32 && bytes[k] != 9 {
				k++
			}
			if k > j && k < bytes.len && bytes[k] == 61 {
				seg := value[start..i].trim_space()
				if seg != '' {
					parts << seg
				}
				start = i + 1
				i = k
				continue
			}
		}
		i++
	}
	tail := value[start..].trim_space()
	if tail != '' {
		parts << tail
	}
	return parts
}

fn (mut b Browser) handle_network_event(frame Frame) {
	params_any := frame.event_params()
	if params_any is map[string]json2.Any {
		pm := params_any.clone()
		rid := str_of(any_at(pm, 'requestId'))
		match frame.event_method() {
			'Network.requestWillBeSent' {
				mut url := ''
				mut method := ''
				req_any := any_at(pm, 'request')
				if req_any is map[string]json2.Any {
					rm := req_any.clone()
					url = str_of(any_at(rm, 'url'))
					method = str_of(any_at(rm, 'method'))
				}
				if rid != '' {
					b.inflight[rid] = true
					b.net_pending[rid] = NetworkEntry{
						request_id: rid
						url:        url
						method:     method
					}
				}
			}
			'Network.responseReceived' {
				mut e := NetworkEntry{
					request_id: rid
				}
				if rid in b.net_pending {
					e = b.net_pending[rid]
				}
				resp_any := any_at(pm, 'response')
				if resp_any is map[string]json2.Any {
					sm := resp_any.clone()
					if e.url == '' {
						e.url = str_of(any_at(sm, 'url'))
					}
					e.status = int_of(any_at(sm, 'status'))
					e.mime_type = str_of(any_at(sm, 'mimeType'))
					e.timestamp = float_of(any_at(pm, 'timestamp'))
					hdrs_any := any_at(sm, 'headers')
					if hdrs_any is map[string]json2.Any {
						hm := hdrs_any.clone()
						mut filtered := map[string]string{}
						for hk, hv in hm {
							lk := hk.to_lower()
							if lk.starts_with('content-security')
								|| lk in ['strict-transport-security', 'x-content-type-options', 'x-frame-options', 'referrer-policy', 'permissions-policy', 'cross-origin-resource-policy'] {
								filtered[lk] = str_of(hv)
							}
							if lk == 'set-cookie' {
								for c in split_set_cookie(str_of(hv)) {
									name := c.split('=')[0].trim_space()
									if name != '' {
										e.set_cookie_names << name
										e.set_cookie_attrs << c.split(';')[0].trim_space()
									}
								}
							}
						}
						e.headers = filtered
					}
				}
				e.resource_type = str_of(any_at(pm, 'type'))
				if rid != '' {
					b.net_pending[rid] = e
				}
				b.net_log << e
			}
			'Network.loadingFinished', 'Network.loadingFailed' {
				if rid in b.inflight {
					b.inflight.delete(rid)
				}
				if rid in b.net_pending {
					b.net_pending.delete(rid)
				}
			}
			'Fetch.requestPaused' {
				mut url := ''
				mut pmethod := ''
				req_any2 := any_at(pm, 'request')
				if req_any2 is map[string]json2.Any {
					rm2 := req_any2.clone()
					url = str_of(any_at(rm2, 'url'))
					pmethod = str_of(any_at(rm2, 'method'))
				}
				b.intercepted << InterceptedRequest{
					request_id:    rid
					url:           url
					method:        pmethod
					resource_type: str_of(any_at(pm, 'resourceType'))
				}
			}
			'Page.javascriptDialogOpening' {
				b.pending_dialogs << DialogInfo{
					session_id:     frame.session_id()
					message:        str_of(any_at(pm, 'message'))
					dialog_type:    str_of(any_at(pm, 'type'))
					default_prompt: str_of(any_at(pm, 'defaultPrompt'))
				}
			}
			else {}
		}
	}
}

// process_network_events folds queued Network.* events (plus manual-mode
// Fetch.requestPaused and Page.javascriptDialogOpening) into inflight
// tracking, the network log, intercepted list, and pending dialogs,
// removing them from the queue.
// Forward order is mandatory: a loadingFinished processed before its
// requestWillBeSent would leave inflight permanently dirty.
fn (mut b Browser) process_network_events() {
	mut i := 0
	for i < b.events.pending.len {
		frame := b.events.pending[i]
		m := frame.event_method()
		if !frame.is_response()
			&& (m.starts_with('Network.') || m == 'Fetch.requestPaused'
				|| m == 'Page.javascriptDialogOpening') {
			b.handle_network_event(frame)
			b.events.pending.delete(i)
		} else {
			i++
		}
	}
}

// network_log returns the network entries observed so far (queued
// events from calls/waits are processed first).
pub fn (mut b Browser) network_log() []NetworkEntry {
	b.process_network_events()
	return b.net_log
}

// new_page creates a page on both backends the same way:
// Target.createTarget + flatten attach, then Page.enable (required)
// and runtime domain probing.
pub fn (mut b Browser) new_page() !&Page {
	timeout := b.call_timeout_ms
	created := b.call_cdp('target', 'Target.createTarget', json2.Any(map[string]json2.Any{
		'url': 'about:blank',
	}), '', timeout)!
	target_id := result_str(created, 'targetId')
	if target_id == '' || target_id == 'null' {
		return error('Target.createTarget returned no targetId')
	}
	attached := b.call_cdp('target', 'Target.attachToTarget', json2.Any(map[string]json2.Any{
		'targetId': target_id
		'flatten':  true,
	}), '', timeout)!
	session_id := result_str(attached, 'sessionId')
	if session_id == '' || session_id == 'null' {
		return error('Target.attachToTarget returned no sessionId')
	}
	b.targets << target_id
	page_target := target_id

	b.call_cdp('page', 'Page.enable', json2.null, session_id, timeout)!
	b.pipeline.capability = apply_probe(b.pipeline.capability, 'Page', true)
	b.probe_domains(session_id)

	mut page := &Page{
		browser:    b
		session_id: session_id
		target_id:  page_target
	}
	b.pages << page
	return page
}

// close closes targets, transport, and process — every step is
// attempted even when an earlier one fails; the first error is
// reported at the end.
pub fn (mut b Browser) close() ! {
	b.closing = true
	mut first_err := ''
	for target in b.targets {
		if f := b.call_cdp('target', 'Target.closeTarget', json2.Any(map[string]json2.Any{
			'targetId': target,
		}), '', 2000) {
			assert f.is_response()
		} else {
			if first_err == '' {
				first_err = 'Target.closeTarget ${target}: ${err}'
			}
		}
	}
	if !isnil(b.transport) {
		b.transport.close_ws()
	}
	if !isnil(b.process) {
		kill_process(mut b.process) or {
			if first_err == '' {
				first_err = err.msg()
			}
		}
	}
	if b.profile_dir != '' {
		os.rmdir_all(b.profile_dir) or {}
	}
	if first_err != '' {
		return error(first_err)
	}
	return
}
