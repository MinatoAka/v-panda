module vpanda

// Browser: spawn engine on-demand (Lightpanda default, Chromium opsional),
// hubungkan WS, buat halaman, matikan proses deterministik di close().
// Pola mengikuti jalur CDP builder yang terbukti: Lightpanda via
// /json/version + Target.createTarget/attach flatten (telemetri mati);
// Chromium via /json/list halaman langsung. Capability efektif diperbarui
// dari probe enable runtime, bukan asumsi versi.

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
	// auto_download: bila binary Lightpanda lokal tak ditemukan, unduh
	// rilis terpin (checksum diverifikasi) ke cache_dir. force_download
	// memaksa jalur unduhan meski binary lokal ada (uji/refresh versi).
	auto_download bool = true
	force_download bool
	cache_dir       string // '' → ~/.cache/vpanda
}

// NetworkEntry adalah satu entri log jaringan (dari event responseReceived).
pub struct NetworkEntry {
pub mut:
	request_id    string
	url           string
	method        string
	status        int
	mime_type     string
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
	profile_dir string // direktori profil Chromium sementara ('' untuk Lightpanda)
	targets     []string // semua target halaman yang dibuat (Lightpanda: per halaman)
	next_id     int
	call_timeout_ms int = 30000
	events      Demux // event yang disela saat menunggu respons, untuk wait_* M1/M2
	notes       []string
	inflight    map[string]bool // request jaringan yang belum selesai (network idle)
	net_pending map[string]NetworkEntry
	net_log     []NetworkEntry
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

// kill_process mematikan proses secara deterministik: SIGTERM, tunggu
// sebentar, SIGKILL bila masih hidup, lalu reap. Gagal total = error.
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
		return error('proses browser masih hidup sesudah SIGTERM+SIGKILL')
	}
}

// launch men-spawn Lightpanda dan menghubungkan transport CDP-nya.
pub fn launch() !&Browser {
	return launch_with(LaunchOptions{})
}

pub fn launch_with(opts LaunchOptions) !&Browser {
	if opts.backend == .chromium {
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
			return error('binary lightpanda tidak ditemukan (set VPANDA_BINARY, PATH, atau ~/.local/bin/lightpanda; auto_download nonaktif)')
		}
	}
	if !os.exists(binary) {
		return error('binary lightpanda tidak ditemukan: ${binary} (set VPANDA_BINARY, PATH, atau ~/.local/bin/lightpanda)')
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

	// Poll /json/version sampai endpoint debugging siap.
	mut ws_url := ''
	deadline := time.now().unix_milli() + i64(opts.launch_timeout_ms)
	for time.now().unix_milli() < deadline {
		if !proc.is_alive() {
			return error('proses lightpanda (${binary}) keluar sebelum endpoint CDP siap')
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
		return error('endpoint debugging http://127.0.0.1:${port}/json/version tidak merespons dalam ${opts.launch_timeout_ms}ms')
	}

	mut transport := new_ws_transport(ws_url) or {
		kill_process(mut proc) or {}
		return error('koneksi WebSocket CDP gagal: ${err}')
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
	}
}

struct PageTarget {
pub:
	ws_url string
	id     string
}

fn parse_page_target(body string) PageTarget {
	decoded := json2.decode[json2.Any](body, json2.DecoderOptions{}) or { return PageTarget{} }
	if decoded is []json2.Any {
		for item in decoded {
			if item is map[string]json2.Any {
				m := item.clone()
				if str_of(any_at(m, 'type')) == 'page' {
					ws := str_of(any_at(m, 'webSocketDebuggerUrl'))
					if ws != '' && ws != 'null' {
						return PageTarget{
							ws_url: ws
							id:     str_of(any_at(m, 'id'))
						}
					}
				}
			}
		}
	}
	return PageTarget{}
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

// launch_chromium men-spawn Chromium headless dan menghubungkan langsung
// ke target halaman dari /json/list (berbeda dengan Lightpanda yang
// selalu browser-level + createTarget). Argumen mengikuti pola builder
// yang terbukti terhadap Chrome headless.
fn launch_chromium(opts LaunchOptions) !&Browser {
	binary := resolve_chromium_binary(opts.binary)
	if binary == '' || !os.exists(binary) {
		return error('binary chromium tidak ditemukan (set LaunchOptions.binary, env VPANDA_CHROMIUM, atau pasang google-chrome/chromium di PATH)')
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

	mut target := PageTarget{}
	deadline := time.now().unix_milli() + i64(opts.launch_timeout_ms)
	for time.now().unix_milli() < deadline {
		if !proc.is_alive() {
			os.rmdir_all(profile) or {}
			return error('proses chromium (${binary}) keluar sebelum endpoint CDP siap')
		}
		if r := http.get('http://127.0.0.1:${port}/json/list') {
			target = parse_page_target(r.body)
			if target.ws_url != '' {
				break
			}
		}
		time.sleep(200 * time.millisecond)
	}
	if target.ws_url == '' {
		kill_process(mut proc) or {}
		os.rmdir_all(profile) or {}
		return error('endpoint debugging http://127.0.0.1:${port}/json/list tidak merespons dalam ${opts.launch_timeout_ms}ms')
	}

	mut transport := new_ws_transport(target.ws_url) or {
		kill_process(mut proc) or {}
		os.rmdir_all(profile) or {}
		return error('koneksi WebSocket CDP chromium gagal: ${err}')
	}

	mut targets := []string{}
	if target.id != '' {
		targets << target.id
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
		targets:         targets
		call_timeout_ms: opts.timeout_ms
		inflight:        {}
		net_pending:     {}
	}
}

// result_str membaca field string dari result respons CDP ('' bila absen).
fn result_str(frame Frame, key string) string {
	result := frame.result_value()
	if result is map[string]json2.Any {
		m := result.clone()
		return str_of(any_at(m, key))
	}
	return ''
}

// call_cdp mengirim satu request dan menunggu respons ber-id yang sama;
// event yang menyela disimpan ke antrean events untuk wait_* berikutnya.
pub fn (mut b Browser) call_cdp(facade_method string, method string, params json2.Any, session_id string, timeout_ms int) !Frame {
	b.next_id++
	req := CdpRequest{
		id:         b.next_id
		method:     method
		params:     params
		session_id: session_id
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
			return error('timeout menunggu respons CDP ${method} setelah ${timeout_ms}ms di backend ${b.pipeline.backend_name}')
		}
		mut frame := classify_frame(raw)!
		if frame.is_response() && frame.response_id() == prepared.id {
			return b.pipeline.finish(facade_method, req, mut frame)!
		}
		b.events.pending << frame
	}
	return error('timeout menunggu respons CDP ${method} setelah ${timeout_ms}ms di backend ${b.pipeline.backend_name}')
}

// call_raw mengirim panggilan CDP tanpa pemeriksaan rute capability —
// untuk probe domain (fasad 'target' selalu native sehingga prepare
// lolos; konteks error menyebutnya apa adanya).
pub fn (mut b Browser) call_raw(method string, params json2.Any, session_id string, timeout_ms int) !Frame {
	return b.call_cdp('target', method, params, session_id, timeout_ms)
}

// probe_domains memperbarui capability efektif dari enable runtime
// terhadap binary yang sedang berjalan; hasilnya dicatat di notes.
// Domain Input tidak di-probe lewat enable: CDP memang tidak punya
// perintah Input.enable (Chromium pun menolaknya) — dukungannya diambil
// dari tabel deklarasi backend (Lightpanda: tidak ada; Chromium: ada).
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
			b.notes << 'probe ${domain}.enable: gagal (${detail})'
		}
	}
}

// pump_events menunggu satu frame masuk sampai timeout_ms dan
// mengantrekannya ke events (untuk pemompaan di luar call_cdp, mis.
// wait_for_network_idle). Timeout/koneksi putus = false, bukan error.
fn (mut b Browser) pump_events(timeout_ms int) bool {
	raw := b.transport.recv_timeout(timeout_ms) or { return false }
	frame := classify_frame(raw) or { return true }
	b.events.pending << frame
	return true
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
			else {}
		}
	}
}

// process_network_events memproses event Network.* yang terantre di
// events menjadi pelacakan inflight + log, dan membuangnya dari antrean.
// Urutan maju wajib dipertahankan: loadingFinished yang diproses sebelum
// requestWillBeSent-nya akan meninggalkan inflight tak terbersihkan.
fn (mut b Browser) process_network_events() {
	mut i := 0
	for i < b.events.pending.len {
		frame := b.events.pending[i]
		if !frame.is_response() && frame.event_method().starts_with('Network.') {
			b.handle_network_event(frame)
			b.events.pending.delete(i)
		} else {
			i++
		}
	}
}

// network_log mengembalikan entri jaringan yang teramati sejauh ini
// (event yang terantre saat panggilan/wait diproses lebih dulu).
pub fn (mut b Browser) network_log() []NetworkEntry {
	b.process_network_events()
	return b.net_log
}

// new_page: Lightpanda lewat createTarget+attach flatten; Chromium
// langsung memakai target halaman dari /json/list (session ''). Page.enable
// wajib; domain lain di-probe runtime dan capability efektif diperbarui.
pub fn (mut b Browser) new_page() !&Page {
	timeout := b.call_timeout_ms
	mut session_id := ''
	mut page_target := ''
	if b.backend != .chromium {
		created := b.call_cdp('target', 'Target.createTarget', json2.Any(map[string]json2.Any{
			'url': 'about:blank',
		}), '', timeout)!
		target_id := result_str(created, 'targetId')
		if target_id == '' || target_id == 'null' {
			return error('Target.createTarget tidak mengembalikan targetId')
		}
		attached := b.call_cdp('target', 'Target.attachToTarget', json2.Any(map[string]json2.Any{
			'targetId': target_id
			'flatten':  true,
		}), '', timeout)!
		session_id = result_str(attached, 'sessionId')
		if session_id == '' || session_id == 'null' {
			return error('Target.attachToTarget tidak mengembalikan sessionId')
		}
		b.targets << target_id
		page_target = target_id
	} else if b.targets.len > 0 {
		page_target = b.targets[0]
	}

	b.call_cdp('page', 'Page.enable', json2.null, session_id, timeout)!
	b.pipeline.capability = apply_probe(b.pipeline.capability, 'Page', true)
	b.probe_domains(session_id)

	return &Page{
		browser:    b
		session_id: session_id
		target_id:  page_target
	}
}

// close menutup target, transport, dan proses — semua langkah dicoba
// meski langkah sebelumnya gagal; error pertama dilaporkan di akhir.
pub fn (mut b Browser) close() ! {
	mut first_err := ''
	if b.backend != .chromium {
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
