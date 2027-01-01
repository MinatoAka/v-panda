module vpanda

// Page: navigation with lifecycle waiting (Page.loadEventFired events
// interrupted by call_cdp are already queued in Browser.events; polling
// document.readyState is the fallback, builder-style), content() and
// evaluate_string over Runtime.evaluate — the evaluate-first path that
// is portable across backends.

import encoding.base64
import json2
import os
import time

pub struct Page {
pub mut:
	browser    &Browser
	session_id string
	target_id  string // filled on the Lightpanda backend (per-page close)
	last_url   string // last successful URL (for automatic recovery)
}

// ElementHandle is a handle to the first element matching a selector,
// on a specific page. It stores the selector (not a CDP node id) so it
// stays portable across backends: each operation re-queries the element
// over the evaluate/Input path in effect at that moment.
pub struct ElementHandle {
pub mut:
	page     &Page
	selector string
}

fn (mut p Page) evaluate_frame(expression string) !Frame {
	mut b := p.browser
	params := json2.Any(map[string]json2.Any{
		'expression':    expression
		'returnByValue': true
		'awaitPromise':  true
	})
	return b.call_cdp('evaluate', 'Runtime.evaluate', params, p.session_id, b.call_timeout_ms)
}

// remote_map takes the RemoteObject from a Runtime.evaluate response:
// the CDP shape nests two levels deep (result.result), unlike ordinary
// domain calls whose result is a single level.
fn remote_map(frame Frame) map[string]json2.Any {
	result := frame.result_value()
	if result is map[string]json2.Any {
		rm := result.clone()
		inner := any_at(rm, 'result')
		if inner is map[string]json2.Any {
			return inner.clone()
		}
	}
	return map[string]json2.Any{}
}

fn remote_str(frame Frame, key string) string {
	return str_of(any_at(remote_map(frame), key))
}

// evaluate_result_map runs an expression and returns its RemoteObject;
// a page exception becomes a V error carrying the exception text.
fn (mut p Page) evaluate_result_map(expression string) !map[string]json2.Any {
	frame := p.evaluate_frame(expression)!
	result := frame.result_value()
	if result is map[string]json2.Any {
		rm := result.clone()
		if 'exceptionDetails' in rm {
			return error('exception during evaluation: ${exception_text(any_at(rm, 'exceptionDetails'))}')
		}
		return remote_map(frame)
	}
	return error('Runtime.evaluate result is not a result object')
}

// evaluate_any runs an expression and returns result.value as a raw
// json2.Any (string/number/bool/array/object) — the foundation for
// consumers that need structured values, not text.
pub fn (mut p Page) evaluate_any(expression string) !json2.Any {
	m := p.evaluate_result_map(expression)!
	return any_at(m, 'value')
}

// evaluate_string runs an expression and returns result.value as a
// string (non-string values are JSON-serialized).
pub fn (mut p Page) evaluate_string(expression string) !string {
	m := p.evaluate_result_map(expression)!
	return str_of(any_at(m, 'value'))
}

fn exception_text(details json2.Any) string {
	if details is map[string]json2.Any {
		dm := details.clone()
		ex := any_at(dm, 'exception')
		if ex is map[string]json2.Any {
			em := ex.clone()
			desc := str_of(any_at(em, 'description'))
			if desc != '' && desc != 'null' {
				return first_line(desc, 300)
			}
		}
		text := str_of(any_at(dm, 'text'))
		if text != '' && text != 'null' {
			return first_line(text, 300)
		}
	}
	return 'exceptionDetails without text'
}

fn first_line(s string, max_len int) string {
	line := s.split_into_lines()[0]
	if line.len > max_len {
		return line[..max_len]
	}
	return line
}

// GotoOptions tunes a single navigation.
pub struct GotoOptions {
pub:
	timeout_ms int = 0 // 0 = Browser.call_timeout_ms
	wait_until string = 'load' // load | domcontentloaded | networkidle
}

// goto navigates and waits for the lifecycle to finish: the load event
// when it arrives, otherwise document.readyState complete/interactive —
// until the timeout.
pub fn (mut p Page) goto(url string) ! {
	p.goto_with(url, GotoOptions{})!
}

// goto_with is goto with per-call options: timeout_ms overrides the
// browser default for this navigation; wait_until 'networkidle' also
// waits for the network to go quiet (500ms) after the load lifecycle,
// 'domcontentloaded' returns as soon as the readyState fallback sees
// interactive/complete instead of requiring the load event.
pub fn (mut p Page) goto_with(url string, opts GotoOptions) ! {
	if opts.wait_until != 'load' && opts.wait_until != 'domcontentloaded'
		&& opts.wait_until != 'networkidle' {
		return error('unknown wait_until: ${opts.wait_until} (use load|domcontentloaded|networkidle)')
	}
	mut b := p.browser
	mut timeout := b.call_timeout_ms
	if opts.timeout_ms > 0 {
		timeout = opts.timeout_ms
	}

	// Drain stale load events from the initial page (about:blank also
	// fires Page.loadEventFired, queued in Browser.events) — without
	// this, goto returns before the real navigation finishes.
	for _ in 0 .. 16 {
		if ev := b.events.take_event(p.session_id, 'Page.loadEventFired') {
			assert ev.event_method() == 'Page.loadEventFired'
		} else {
			break
		}
	}

	nav := b.call_cdp('navigate', 'Page.navigate', json2.Any(map[string]json2.Any{
		'url': url,
	}), p.session_id, timeout)!
	et := result_str(nav, 'errorText')
	if et != '' && et != 'null' {
		return error('navigation failed: ${et}')
	}
	p.last_url = url

	deadline := time.now().unix_milli() + i64(timeout)
	mut loaded := false
	for time.now().unix_milli() < deadline {
		if p.load_done(url, opts.wait_until == 'domcontentloaded') {
			loaded = true
			break
		}
		time.sleep(100 * time.millisecond)
	}
	if !loaded {
		return error('page did not finish loading within ${timeout}ms: ${url}')
	}
	if opts.wait_until == 'networkidle' {
		p.wait_for_network_idle(500)!
	}
}

// load_done: a fresh load event after the drain, or the readyState
// 'complete' fallback whose document is already the target document
// (location.href matches) — the old page's readyState does not count.
fn (mut p Page) load_done(url string, allow_interactive bool) bool {
	mut b := p.browser
	if ev := b.events.take_event(p.session_id, 'Page.loadEventFired') {
		assert ev.event_method() == 'Page.loadEventFired'
		return true
	}
	f := p.evaluate_frame('document.readyState') or { return false }
	state := remote_str(f, 'value')
	if state != 'complete' && !(allow_interactive && state == 'interactive') {
		return false
	}
	fh := p.evaluate_frame('location.href') or { return false }
	return remote_str(fh, 'value') == url
}

// content returns the current page HTML (DOM serialization via evaluate).
pub fn (mut p Page) content() !string {
	return p.evaluate_string('document.documentElement.outerHTML')
}

// js_string quotes a string as a safe JS literal (JSON encoding used
// as-is — for selectors and wrapper-built expressions).
fn js_string(s string) string {
	return json2.encode(s, json2.EncoderOptions{})
}

// text returns the page text: textContent of a body clone without
// script/style/noscript, trimmed. Layout-free (not innerText) because
// the engine does not paint — machine-read text is the primary path.
pub fn (mut p Page) text() !string {
	s := p.evaluate_string("(()=>{const b=document.body;if(!b)return'';const c=b.cloneNode(true);c.querySelectorAll('script,style,noscript').forEach(e=>e.remove());return c.textContent||''})()")!
	return s.trim_space()
}

// query_selector returns the outerHTML of the first matching element,
// or '' when there is none. The evaluate path replaces the partial DOM
// domain.
pub fn (mut p Page) query_selector(selector string) !string {
	expr := "(()=>{const e=document.querySelector(${js_string(selector)});return e?e.outerHTML:''})()"
	return p.evaluate_string(expr)
}

// query_selector_all returns the outerHTML of every matching element.
pub fn (mut p Page) query_selector_all(selector string) ![]string {
	expr := "Array.from(document.querySelectorAll(${js_string(selector)})).map(e=>e.outerHTML)"
	m := p.evaluate_result_map(expr)!
	v := any_at(m, 'value')
	mut out := []string{}
	if v is []json2.Any {
		for item in v {
			out << str_of(item)
		}
	}
	return out
}

fn float_of(v json2.Any) f64 {
	return match v {
		f64 { v }
		int { f64(v) }
		i64 { f64(v) }
		else { 0.0 }
	}
}

// query_handle returns an ElementHandle for this selector after
// verifying the element currently exists; no match is a clear error.
pub fn (mut p Page) query_handle(selector string) !&ElementHandle {
	exists := p.evaluate_string("!!document.querySelector(${js_string(selector)})")!
	if exists != 'true' {
		return error('element not found for query_handle: ${selector}')
	}
	return &ElementHandle{
		page:     p
		selector: selector
	}
}

// click clicks this handle's element (route follows the page capability).
pub fn (mut h ElementHandle) click() ! {
	mut p := h.page
	p.click(h.selector)!
}

// type_text fills this handle's element (route follows the capability).
pub fn (mut h ElementHandle) type_text(text string) ! {
	mut p := h.page
	p.type_text(h.selector, text)!
}

// text returns this handle element's textContent, trimmed. An element
// that has left the DOM is a clear error.
pub fn (mut h ElementHandle) text() !string {
	mut p := h.page
	s := p.evaluate_string("(()=>{const e=document.querySelector(${js_string(h.selector)});return e?(e.textContent||''):null})()")!
	if s == 'null' {
		return error('element not found for text: ${h.selector}')
	}
	return s.trim_space()
}

fn key_code(key string) int {
	return match key {
		'Backspace' { 8 }
		'Tab' { 9 }
		'Enter' { 13 }
		'Escape' { 27 }
		' ' { 32 }
		'ArrowLeft' { 37 }
		'ArrowUp' { 38 }
		'ArrowRight' { 39 }
		'ArrowDown' { 40 }
		'Delete' { 46 }
		else {
			if key.len == 1 {
				return int(key[0])
			}
			return 0
		}
	}
}

// press_key presses one key (keydown+keyup): Input.dispatchKeyEvent
// where supported, otherwise synthetic KeyboardEvents to the active
// element.
pub fn (mut p Page) press_key(key string) ! {
	mut b := p.browser
	route := route_for(b.pipeline.capability, 'keyboard')
	if route == .unsupported {
		return error('keyboard not supported by backend ${b.pipeline.backend_name} (capability)')
	}
	if route == .native {
		for typ in ['keyDown', 'keyUp'] {
			b.call_cdp('keyboard', 'Input.dispatchKeyEvent', json2.Any(map[string]json2.Any{
				'type':                typ
				'key':                 key
				'windowsVirtualKeyCode': key_code(key)
			}), p.session_id, b.call_timeout_ms)!
		}
		return
	}
	js := "(()=>{const t=document.activeElement||document.body;if(!t)return false;t.dispatchEvent(new KeyboardEvent('keydown',{key:${js_string(key)},bubbles:true}));t.dispatchEvent(new KeyboardEvent('keyup',{key:${js_string(key)},bubbles:true}));return true})()"
	ok := p.evaluate_string(js)!
	if ok != 'true' {
		return error('press_key failed: no active element')
	}
}

// mouse_move moves the trusted mouse pointer to page coordinates.
// Only backends with the Input domain; otherwise a clear capability error.
pub fn (mut p Page) mouse_move(x f64, y f64) ! {
	mut b := p.browser
	if route_for(b.pipeline.capability, 'mouse') != .native {
		return error('mouse not supported by backend ${b.pipeline.backend_name} (capability)')
	}
	b.call_cdp('mouse', 'Input.dispatchMouseEvent', json2.Any(map[string]json2.Any{
		'type': 'mouseMoved'
		'x':    x
		'y':    y
	}), p.session_id, b.call_timeout_ms)!
}

// mouse_click left-clicks at page coordinates: move + press + release
// over the Input domain (trusted events). Backends without Input get a
// clear capability error.
pub fn (mut p Page) mouse_click(x f64, y f64) ! {
	mut b := p.browser
	if route_for(b.pipeline.capability, 'mouse') != .native {
		return error('mouse not supported by backend ${b.pipeline.backend_name} (capability)')
	}
	p.mouse_move(x, y)!
	b.call_cdp('mouse', 'Input.dispatchMouseEvent', json2.Any(map[string]json2.Any{
		'type':       'mousePressed'
		'x':          x
		'y':          y
		'button':     'left'
		'clickCount': 1
	}), p.session_id, b.call_timeout_ms)!
	b.call_cdp('mouse', 'Input.dispatchMouseEvent', json2.Any(map[string]json2.Any{
		'type':       'mouseReleased'
		'x':          x
		'y':          y
		'button':     'left'
		'clickCount': 1
	}), p.session_id, b.call_timeout_ms)!
}

// set_content replaces the page document with the given HTML
// (document.open/write/close via evaluate) — a primitive for local
// pages/examples without network dependency.
pub fn (mut p Page) set_content(html string) ! {
	p.evaluate_string('document.open();document.write(${js_string(html)});document.close()')!
}

// element_center_js is the JS expression for an element's bounding-box
// center (JSON).
fn element_center_js(selector string) string {
	return "(()=>{const e=document.querySelector(${js_string(selector)});if(!e)return null;const r=e.getBoundingClientRect();return JSON.stringify({x:r.x+r.width/2,y:r.y+r.height/2})})()"
}

// click clicks the first matching element. The route follows the
// capability: a supporting Input domain uses trusted CDP mouse events
// at the element center; otherwise click dispatch via evaluate. A
// missing element is a clear error, not an empty click.
pub fn (mut p Page) click(selector string) ! {
	mut b := p.browser
	route := route_for(b.pipeline.capability, 'click')
	if route == .unsupported {
		return error('click not supported by backend ${b.pipeline.backend_name} (capability)')
	}
	if route == .native {
		raw := p.evaluate_string(element_center_js(selector))!
		if raw == '' || raw == 'null' {
			return error('element not found for click: ${selector}')
		}
		decoded := json2.decode[json2.Any](raw, json2.DecoderOptions{})!
		if decoded is map[string]json2.Any {
			cm := decoded.clone()
			cx := float_of(any_at(cm, 'x'))
			cy := float_of(any_at(cm, 'y'))
			b.call_cdp('click', 'Input.dispatchMouseEvent', json2.Any(map[string]json2.Any{
				'type': 'mouseMoved'
				'x':    cx
				'y':    cy
			}), p.session_id, b.call_timeout_ms)!
			b.call_cdp('click', 'Input.dispatchMouseEvent', json2.Any(map[string]json2.Any{
				'type':       'mousePressed'
				'x':          cx
				'y':          cy
				'button':     'left'
				'clickCount': 1
			}), p.session_id, b.call_timeout_ms)!
			b.call_cdp('click', 'Input.dispatchMouseEvent', json2.Any(map[string]json2.Any{
				'type':       'mouseReleased'
				'x':          cx
				'y':          cy
				'button':     'left'
				'clickCount': 1
			}), p.session_id, b.call_timeout_ms)!
			return
		}
		return error('element not found for click: ${selector}')
	}
	ok := p.evaluate_string("(()=>{const e=document.querySelector(${js_string(selector)});if(!e)return false;e.click();return true})()")!
	if ok != 'true' {
		return error('element not found for click: ${selector}')
	}
}

// type_text fills the matching input/textarea field with text: focus,
// then Input.insertText where the backend supports it, otherwise the
// native value setter + input/change events via evaluate (through
// framework bindings that only read events). The final value is
// verified from the DOM — a mismatch is an error.
pub fn (mut p Page) type_text(selector string, text string) ! {
	mut b := p.browser
	route := route_for(b.pipeline.capability, 'type')
	if route == .unsupported {
		return error('type not supported by backend ${b.pipeline.backend_name} (capability)')
	}
	if route == .native {
		focused := p.evaluate_string("(()=>{const e=document.querySelector(${js_string(selector)});if(!e)return false;e.focus();return true})()")!
		if focused != 'true' {
			return error('element not found for type: ${selector}')
		}
		b.call_cdp('type', 'Input.insertText', json2.Any(map[string]json2.Any{
			'text': text,
		}), p.session_id, b.call_timeout_ms)!
		return
	}
	js := "(()=>{const e=document.querySelector(${js_string(selector)});if(!e)return false;e.focus();const proto=e.tagName==='TEXTAREA'?HTMLTextAreaElement.prototype:HTMLInputElement.prototype;const setter=Object.getOwnPropertyDescriptor(proto,'value').set;setter.call(e,${js_string(text)});e.dispatchEvent(new Event('input',{bubbles:true}));e.dispatchEvent(new Event('change',{bubbles:true}));return e.value===${js_string(text)}})()"
	ok := p.evaluate_string(js)!
	if ok != 'true' {
		return error('type verification from DOM failed for: ${selector}')
	}
}

// screenshot captures the page PNG and writes it to path, returning
// the byte count. Best-effort: a backend refusing Page.captureScreenshot
// produces a clear backend-contextual error — on Lightpanda the result
// is not pixel-accurate (the engine does not paint), on Chromium the
// capture is real.
pub fn (mut p Page) screenshot(path string) !int {
	return p.screenshot_options(path, false)
}

// screenshot_options is screenshot with a fullPage toggle:
// captureBeyondViewport asks the engine for content beyond the viewport.
pub fn (mut p Page) screenshot_options(path string, full_page bool) !int {
	mut b := p.browser
	mut params := map[string]json2.Any{
		'format': 'png',
	}
	if full_page {
		params['captureBeyondViewport'] = true
	}
	frame := b.call_cdp('screenshot', 'Page.captureScreenshot', json2.Any(params), p.session_id, b.call_timeout_ms)!
	data_b64 := result_str(frame, 'data')
	if data_b64 == '' || data_b64 == 'null' {
		return error('screenshot: backend ${b.pipeline.backend_name} returned no data')
	}
	bytes := base64.decode(data_b64)
	os.write_bytes(path, bytes)!
	return bytes.len
}

// wait_for_function waits for a JS expression to become truthy: poll
// evaluate until the timeout (the Puppeteer page.waitForFunction shape).
pub fn (mut p Page) wait_for_function(expression string) ! {
	timeout := p.browser.call_timeout_ms
	deadline := time.now().unix_milli() + i64(timeout)
	for time.now().unix_milli() < deadline {
		if f := p.evaluate_frame(expression) {
			v := any_at(remote_map(f), 'value')
			truthy := match v {
				bool { v }
				string { v.len > 0 }
				else { true }
			}
			if truthy {
				return
			}
		}
		time.sleep(100 * time.millisecond)
	}
	return error('timeout waiting for function ${expression} after ${timeout}ms')
}

// wait_for_network_idle waits for the network to go quiet: it pumps
// incoming events, tracks still-hanging requests (Network domain),
// and returns after quiet_ms with no active request. A timeout is an
// error carrying the count (and URLs) of hanging requests.
pub fn (mut p Page) wait_for_network_idle(quiet_ms int) ! {
	mut b := p.browser
	timeout := b.call_timeout_ms
	deadline := time.now().unix_milli() + i64(timeout)
	mut quiet_since := i64(0)
	for time.now().unix_milli() < deadline {
		b.pump_events(50)
		b.process_network_events()
		now := time.now().unix_milli()
		if b.inflight.len == 0 {
			if quiet_since == 0 {
				quiet_since = now
			}
			if now - quiet_since >= i64(quiet_ms) {
				return
			}
		} else {
			quiet_since = 0
		}
		time.sleep(20 * time.millisecond)
	}
	b.process_network_events()
	mut urls := []string{}
	for _, e in b.net_pending {
		urls << e.url
	}
	return error('timeout network idle after ${timeout}ms (${b.inflight.len} requests still hanging: ${urls.join(', ')})')
}

// close closes just this page (Target.closeTarget on Lightpanda).
// The Chromium backend uses a page-scoped connection: closing the page
// means closing the browser — a clear error; use browser.close().
pub fn (mut p Page) close() ! {
	mut b := p.browser
	if b.backend == .chromium {
		return error('page.close not supported on chromium backend (page-scoped connection); use browser.close()')
	}
	if p.target_id == '' {
		return
	}
	target := p.target_id
	b.call_cdp('target', 'Target.closeTarget', json2.Any(map[string]json2.Any{
		'targetId': target,
	}), '', 5000)!
	mut kept := []string{}
	for t in b.targets {
		if t != target {
			kept << t
		}
	}
	b.targets = kept
	p.target_id = ''
}

// emulate_color_scheme sets the emulated color scheme
// (Emulation.setEmulatedMedia prefers-color-scheme). Backends without
// the Emulation domain produce a clear capability error.
pub fn (mut p Page) emulate_color_scheme(scheme string) ! {
	if scheme != 'light' && scheme != 'dark' && scheme != 'no-preference' {
		return error('invalid color scheme: ${scheme} (use light|dark|no-preference)')
	}
	mut b := p.browser
	mut feature := map[string]json2.Any{}
	feature['name'] = 'prefers-color-scheme'
	feature['value'] = scheme
	mut features := []json2.Any{}
	features << json2.Any(feature)
	params := json2.Any(map[string]json2.Any{
		'features': features
	})
	b.call_cdp('emulate', 'Emulation.setEmulatedMedia', params, p.session_id, b.call_timeout_ms)!
}

// readable_text extracts the main-content text: the main/article
// subtree (or body) without script/style/nav/header/footer/aside/form,
// whitespace collapsed — for scraping and agent consumption. Unlike
// text(), which reads the whole body as-is.
pub fn (mut p Page) readable_text() !string {
	s := p.evaluate_string("(()=>{const root=document.querySelector('main')||document.querySelector('article')||document.body;if(!root)return'';const c=root.cloneNode(true);c.querySelectorAll('script,style,noscript,nav,header,footer,aside,form').forEach(e=>e.remove());return (c.textContent||'').replace(/\\s+/g,' ').trim()})()")!
	return s
}

// wait_for_selector waits for an element to appear: poll evaluate
// `querySelector` until the timeout — assembled from patterns available
// on every backend, not dependent on a single event domain.
pub fn (mut p Page) wait_for_selector(selector string) ! {
	timeout := p.browser.call_timeout_ms
	expr := '!!document.querySelector(${js_string(selector)})'
	deadline := time.now().unix_milli() + i64(timeout)
	for time.now().unix_milli() < deadline {
		if f := p.evaluate_frame(expr) {
			if remote_str(f, 'value') == 'true' {
				return
			}
		}
		time.sleep(100 * time.millisecond)
	}
	return error('timeout waiting for selector ${selector} after ${timeout}ms')
}
