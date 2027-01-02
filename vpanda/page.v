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
	handle_counter int // mints unique handle tokens
}

// ElementHandle is a handle to the first element matching a selector,
// on a specific page. It stores the selector plus a marker token
// stamped onto the element at creation (not a CDP node id), so it
// stays portable across backends. Stale contract is hard: every
// operation first re-verifies the marker on the currently matched
// element — if the node was replaced, the page navigated, or the
// element moved frames, the operation fails with a stale-handle
// error instead of silently acting on a different element. Re-query
// with Page.query_handle to obtain a fresh handle.
pub struct ElementHandle {
pub mut:
	page     &Page
	selector string
	token    string
}

fn (mut p Page) evaluate_frame_ctx(expression string, context_id int) !Frame {
	mut b := p.browser
	mut params := map[string]json2.Any{
		'expression':    expression
		'returnByValue': true
		'awaitPromise':  true
	}
	if context_id != 0 {
		params['contextId'] = context_id
	}
	return b.call_cdp('evaluate', 'Runtime.evaluate', json2.Any(params), p.session_id, b.call_timeout_ms)
}

fn (mut p Page) evaluate_frame(expression string) !Frame {
	return p.evaluate_frame_ctx(expression, 0)
}

// evaluate_frame_read is evaluate_frame for known read-only polling
// (readyState, existence checks): the call is flagged retry-safe, so
// an engine death mid-poll recovers and retries instead of erroring.
fn (mut p Page) evaluate_frame_read(expression string) !Frame {
	mut b := p.browser
	b.safe_evaluate_next = true
	return p.evaluate_frame_ctx(expression, 0)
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

// evaluate_result_map_ctx runs an expression (in the given execution
// context, 0 = page default) and returns its RemoteObject; a page
// exception becomes a V error carrying the exception text.
fn (mut p Page) evaluate_result_map_ctx(expression string, context_id int, safe bool) !map[string]json2.Any {
	if safe {
		mut b := p.browser
		b.safe_evaluate_next = true
	}
	frame := p.evaluate_frame_ctx(expression, context_id)!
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
// consumers that need structured values, not text. Like
// evaluate_string it is flagged retry-safe after engine death, so
// pass read-only/idempotent expressions.
pub fn (mut p Page) evaluate_any(expression string) !json2.Any {
	m := p.evaluate_result_map_ctx(expression, 0, true)!
	return any_at(m, 'value')
}

// evaluate_string_uncertain is evaluate_string for internally
// mutating expressions (click dispatch, value setters, set_content):
// never flagged retry-safe, so an engine death mid-call recovers the
// session but surfaces an uncertain-outcome error instead of retrying.
fn (mut p Page) evaluate_string_uncertain(expression string) !string {
	m := p.evaluate_result_map_ctx(expression, 0, false)!
	return str_of(any_at(m, 'value'))
}

// evaluate_string runs an expression and returns result.value as a
// string (non-string values are JSON-serialized). Recovery contract:
// public evaluate entry points are retry-safe after engine death, so
// pass read-only/idempotent expressions here; mutations belong in
// click/type_text/press_key, which are never blindly retried.
pub fn (mut p Page) evaluate_string(expression string) !string {
	m := p.evaluate_result_map_ctx(expression, 0, true)!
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

// drain_stale_loads discards queued load events from the previous
// document (about:blank also fires Page.loadEventFired).
fn (mut p Page) drain_stale_loads() {
	mut b := p.browser
	for _ in 0 .. 16 {
		if ev := b.events.take_event(p.session_id, 'Page.loadEventFired') {
			assert ev.event_method() == 'Page.loadEventFired'
		} else {
			break
		}
	}
}

// wait_loaded waits until load_done reports the target document loaded
// or the timeout expires.
fn (mut p Page) wait_loaded(url string, allow_interactive bool, timeout_ms int) ! {
	deadline := time.now().unix_milli() + i64(timeout_ms)
	for time.now().unix_milli() < deadline {
		if p.load_done(url, allow_interactive) {
			return
		}
		time.sleep(100 * time.millisecond)
	}
	return error('page did not finish loading within ${timeout_ms}ms: ${url}')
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

	p.drain_stale_loads()

	nav := b.call_cdp('navigate', 'Page.navigate', json2.Any(map[string]json2.Any{
		'url': url,
	}), p.session_id, timeout)!
	et := result_str(nav, 'errorText')
	if et != '' && et != 'null' {
		return error('navigation failed: ${et}')
	}
	p.last_url = url

	p.wait_loaded(url, opts.wait_until == 'domcontentloaded', timeout)!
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
	f := p.evaluate_frame_read('document.readyState') or { return false }
	state := remote_str(f, 'value')
	if state != 'complete' && !(allow_interactive && state == 'interactive') {
		return false
	}
	fh := p.evaluate_frame_read('location.href') or { return false }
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
	m := p.evaluate_result_map_ctx(expr, 0, true)!
	v := any_at(m, 'value')
	mut out := []string{}
	if v is []json2.Any {
		for item in v {
			out << str_of(item)
		}
	}
	return out
}

// result_obj returns a single-level CDP response result as a map
// ({} when the result is not an object).
fn result_obj(frame Frame) map[string]json2.Any {
	result := frame.result_value()
	if result is map[string]json2.Any {
		return result.clone()
	}
	return map[string]json2.Any{}
}

fn result_int(frame Frame, key string) int {
	return int_of(any_at(result_obj(frame), key))
}

fn bool_of(v json2.Any) bool {
	return match v {
		bool { v }
		else { false }
	}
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
// verifying the element currently exists and stamping it with this
// handle's token; no match is a clear error.
pub fn (mut p Page) query_handle(selector string) !&ElementHandle {
	p.handle_counter++
	token := 'vp-${p.handle_counter}-${time.now().unix_milli()}'
	assigned := p.evaluate_string("(()=>{const e=document.querySelector(${js_string(selector)});if(!e)return false;e.__vpanda_handle=${js_string(token)};return true})()")!
	if assigned != 'true' {
		return error('element not found for query_handle: ${selector}')
	}
	return &ElementHandle{
		page:     p
		selector: selector
		token:    token
	}
}

// verify_fresh enforces the stale contract: the element currently
// matched by the selector must still carry this handle's token.
fn (mut h ElementHandle) verify_fresh() ! {
	mut p := h.page
	ok := p.evaluate_string("(()=>{const e=document.querySelector(${js_string(h.selector)});return !!e && e.__vpanda_handle===${js_string(h.token)}})()")!
	if ok != 'true' {
		return error('stale element handle for selector ${h.selector}: element changed, page navigated, or frame moved since handle creation; re-query it')
	}
}

// click clicks this handle's element (route follows the page capability).
pub fn (mut h ElementHandle) click() ! {
	h.verify_fresh()!
	mut p := h.page
	p.click(h.selector)!
}

// type_text fills this handle's element (route follows the capability).
pub fn (mut h ElementHandle) type_text(text string) ! {
	h.verify_fresh()!
	mut p := h.page
	p.type_text(h.selector, text)!
}

// text returns this handle element's textContent, trimmed. An element
// that has left the DOM (or been replaced) is a clear stale error.
pub fn (mut h ElementHandle) text() !string {
	h.verify_fresh()!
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
	ok := p.evaluate_string_uncertain(js)!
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

// mouse_down presses a mouse button at page coordinates (trusted event).
pub fn (mut p Page) mouse_down(x f64, y f64, button string) ! {
	mut b := p.browser
	if route_for(b.pipeline.capability, 'mouse') != .native {
		return error('mouse not supported by backend ${b.pipeline.backend_name} (capability)')
	}
	p.mouse_button_event('mousePressed', x, y, button)!
}

// mouse_up releases a mouse button at page coordinates (trusted event).
pub fn (mut p Page) mouse_up(x f64, y f64, button string) ! {
	mut b := p.browser
	if route_for(b.pipeline.capability, 'mouse') != .native {
		return error('mouse not supported by backend ${b.pipeline.backend_name} (capability)')
	}
	p.mouse_button_event('mouseReleased', x, y, button)!
}

// mouse_wheel dispatches a wheel event at page coordinates (trusted
// event): positive delta_y scrolls down, like Puppeteer's mouse.wheel.
pub fn (mut p Page) mouse_wheel(x f64, y f64, delta_x f64, delta_y f64) ! {
	mut b := p.browser
	if route_for(b.pipeline.capability, 'mouse') != .native {
		return error('mouse not supported by backend ${b.pipeline.backend_name} (capability)')
	}
	b.call_cdp('mouse', 'Input.dispatchMouseEvent', json2.Any(map[string]json2.Any{
		'type':   'mouseWheel'
		'x':      x
		'y':      y
		'deltaX': delta_x
		'deltaY': delta_y
	}), p.session_id, b.call_timeout_ms)!
}

fn (mut p Page) mouse_button_event(typ string, x f64, y f64, button string) ! {
	mut b := p.browser
	b.call_cdp('mouse', 'Input.dispatchMouseEvent', json2.Any(map[string]json2.Any{
		'type':       typ
		'x':          x
		'y':          y
		'button':     button
		'clickCount': 1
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
	p.mouse_down(x, y, 'left')!
	p.mouse_up(x, y, 'left')!
}

// set_content replaces the page document with the given HTML
// (document.open/write/close via evaluate) — a primitive for local
// pages/examples without network dependency.
pub fn (mut p Page) set_content(html string) ! {
	p.evaluate_string_uncertain('document.open();document.write(${js_string(html)});document.close()')!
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
	ok := p.evaluate_string_uncertain("(()=>{const e=document.querySelector(${js_string(selector)});if(!e)return false;e.click();return true})()")!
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
	ok := p.evaluate_string_uncertain(js)!
	if ok != 'true' {
		return error('type verification from DOM failed for: ${selector}')
	}
}

// screenshot captures the page PNG and writes it to path, returning
// the byte count. Best-effort: a backend refusing Page.captureScreenshot
// produces a clear backend-contextual error — on Lightpanda the result
// is not pixel-accurate (the engine does not paint), on Chromium the
// capture is real.
// ScreenshotOptions tunes one capture. format is 'png' (default) or
// 'jpeg' (quality 1-100 applies there); full_page captures beyond the
// viewport; has_clip captures the given CSS-pixel rectangle instead.
pub struct ScreenshotOptions {
pub:
	format      string = 'png'
	quality     int = 0
	full_page   bool
	has_clip    bool
	clip_x      f64
	clip_y      f64
	clip_width  f64
	clip_height f64
}

pub fn (mut p Page) screenshot(path string) !int {
	return p.screenshot_options(path, ScreenshotOptions{})
}

// screenshot_options is screenshot with options: format/quality,
// full-page capture, and an explicit clip rectangle.
pub fn (mut p Page) screenshot_options(path string, opts ScreenshotOptions) !int {
	if opts.format != 'png' && opts.format != 'jpeg' {
		return error('unsupported screenshot format: ${opts.format} (use png|jpeg)')
	}
	mut b := p.browser
	mut params := map[string]json2.Any{
		'format': opts.format,
	}
	if opts.format == 'jpeg' && opts.quality > 0 {
		params['quality'] = opts.quality
	}
	if opts.full_page || opts.has_clip {
		params['captureBeyondViewport'] = true
	}
	if opts.has_clip {
		mut clip := map[string]json2.Any{}
		clip['x'] = opts.clip_x
		clip['y'] = opts.clip_y
		clip['width'] = opts.clip_width
		clip['height'] = opts.clip_height
		clip['scale'] = 1
		params['clip'] = json2.Any(clip)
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

// ScreenshotResult describes one capture for consumers (especially
// vision agents) that must not mistake an approximation for a real
// render: pixel_accurate is true only on backends whose engine paints
// (Chromium); width/height are decoded from the PNG header (0 for
// JPEG, whose dimensions this parser does not read).
pub struct ScreenshotResult {
pub:
	bytes          int
	backend        string
	pixel_accurate bool
	format         string
	width          int
	height         int
	full_page      bool
}

// screenshot_labeled captures like screenshot_options and reports the
// backend, approximation status, format, and PNG dimensions alongside
// the byte count, so an image is never silently mistaken for a
// pixel-accurate render.
pub fn (mut p Page) screenshot_labeled(path string, opts ScreenshotOptions) !ScreenshotResult {
	mut b := p.browser
	n := p.screenshot_options(path, opts)!
	mut w := 0
	mut ht := 0
	if opts.format == 'png' {
		data := os.read_bytes(path)!
		if data.len >= 24 && data[0] == 0x89 && data[1] == 0x50 && data[2] == 0x4e && data[3] == 0x47 {
			w = int(data[16]) * 16777216 + int(data[17]) * 65536 + int(data[18]) * 256 + int(data[19])
			ht = int(data[20]) * 16777216 + int(data[21]) * 65536 + int(data[22]) * 256 + int(data[23])
		}
	}
	return ScreenshotResult{
		bytes:          n
		backend:        b.pipeline.backend_name
		pixel_accurate: b.backend == .chromium
		format:         opts.format
		width:          w
		height:         ht
		full_page:      opts.full_page
	}
}

// wait_for_function waits for a JS expression to become truthy: poll
// evaluate until the timeout (the Puppeteer page.waitForFunction shape).
pub fn (mut p Page) wait_for_function(expression string) ! {
	timeout := p.browser.call_timeout_ms
	deadline := time.now().unix_milli() + i64(timeout)
	for time.now().unix_milli() < deadline {
		if f := p.evaluate_frame_read(expression) {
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

// close closes just this page (Target.closeTarget) on either backend;
// the page handle is detached from the Browser afterwards.
pub fn (mut p Page) close() ! {
	mut b := p.browser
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

// FrameInfo describes one frame in the page's frame tree.
pub struct FrameInfo {
pub:
	id        string
	url       string
	name      string
	parent_id string
}

fn walk_frame_tree(node json2.Any, parent string, mut out []FrameInfo) {
	if node is map[string]json2.Any {
		nm := node.clone()
		mut fid := ''
		fany := any_at(nm, 'frame')
		if fany is map[string]json2.Any {
			fm := fany.clone()
			fid = str_of(any_at(fm, 'id'))
			out << FrameInfo{
				id:        fid
				url:       str_of(any_at(fm, 'url'))
				name:      str_of(any_at(fm, 'name'))
				parent_id: parent
			}
		}
		children := any_at(nm, 'childFrames')
		if children is []json2.Any {
			for c in children {
				walk_frame_tree(c, fid, mut out)
			}
		}
	}
}

// frames returns the flattened frame tree of this page (root first).
pub fn (mut p Page) frames() ![]FrameInfo {
	mut b := p.browser
	frame := b.call_cdp('page', 'Page.getFrameTree', json2.null, p.session_id, b.call_timeout_ms)!
	result := frame.result_value()
	mut out := []FrameInfo{}
	if result is map[string]json2.Any {
		rm := result.clone()
		walk_frame_tree(any_at(rm, 'frameTree'), '', mut out)
		return out
	}
	return error('Page.getFrameTree result is not an object')
}

fn (mut p Page) context_for_frame(frame_id string) !int {
	mut b := p.browser
	for _ in 0 .. 20 {
		if frame_id in b.contexts {
			return b.contexts[frame_id]
		}
		b.pump_events(50)
	}
	return error('execution context not found for frame ${frame_id} (frame may not be loaded yet)')
}

// evaluate_any_in_frame is evaluate_any scoped to a frame's execution
// context (see frames() for ids).
pub fn (mut p Page) evaluate_any_in_frame(frame_id string, expression string) !json2.Any {
	cid := p.context_for_frame(frame_id)!
	m := p.evaluate_result_map_ctx(expression, cid, true)!
	return any_at(m, 'value')
}

// evaluate_string_in_frame is evaluate_string scoped to a frame.
pub fn (mut p Page) evaluate_string_in_frame(frame_id string, expression string) !string {
	v := p.evaluate_any_in_frame(frame_id, expression)!
	return str_of(v)
}

// Cookie is one browser cookie as reported by Network.getCookies.
pub struct Cookie {
pub:
	name      string
	value     string
	domain    string
	path      string
	http_only bool
	secure    bool
	expires   f64
}

// cookies returns the cookies visible to the current page URL (empty
// page URL lists none). Backends without Network.getCookies surface a
// clear CDP error.
pub fn (mut p Page) cookies() ![]Cookie {
	mut b := p.browser
	cur := p.evaluate_string('location.href')!
	mut urls := []json2.Any{}
	urls << json2.Any(cur)
	frame := b.call_raw('Network.getCookies', json2.Any(map[string]json2.Any{
		'urls': urls
	}), p.session_id, b.call_timeout_ms)!
	mut out := []Cookie{}
	cookies_any := any_at(result_obj(frame), 'cookies')
	if cookies_any is []json2.Any {
		for item in cookies_any {
			if item is map[string]json2.Any {
				cm := item.clone()
				out << Cookie{
					name:      str_of(any_at(cm, 'name'))
					value:     str_of(any_at(cm, 'value'))
					domain:    str_of(any_at(cm, 'domain'))
					path:      str_of(any_at(cm, 'path'))
					http_only: bool_of(any_at(cm, 'httpOnly'))
					secure:    bool_of(any_at(cm, 'secure'))
					expires:   float_of(any_at(cm, 'expires'))
				}
			}
		}
	}
	return out
}

// set_cookie sets one cookie for the current page URL.
pub fn (mut p Page) set_cookie(name string, value string) ! {
	mut b := p.browser
	cur := p.evaluate_string('location.href')!
	b.call_raw('Network.setCookie', json2.Any(map[string]json2.Any{
		'name':  name
		'value': value
		'url':   cur
	}), p.session_id, b.call_timeout_ms)!
}

// clear_cookies removes all browser cookies.
pub fn (mut p Page) clear_cookies() ! {
	mut b := p.browser
	b.call_raw('Network.clearBrowserCookies', json2.null, p.session_id, b.call_timeout_ms)!
}

// local_storage returns the page origin's localStorage as a map
// (via evaluate — portable across backends).
pub fn (mut p Page) local_storage() !map[string]string {
	v := p.evaluate_any('Object.assign({}, window.localStorage)')!
	mut out := map[string]string{}
	if v is map[string]json2.Any {
		vm := v.clone()
		for k, val in vm {
			out[k] = str_of(val)
		}
		return out
	}
	return error('localStorage is not available as an object on this page')
}

// set_local_storage writes one localStorage entry and verifies it by
// reading it back from the DOM.
pub fn (mut p Page) set_local_storage(key string, value string) ! {
	got := p.evaluate_string("(()=>{localStorage.setItem(${js_string(key)},${js_string(value)});return localStorage.getItem(${js_string(key)})})()")!
	if got != value {
		return error('localStorage verification failed for key ${key}')
	}
}

// pending_dialog returns the first queued JS dialog for this page
// (manual mode: auto_dismiss_dialogs off). Queued dialogs are also
// folded in from events stashed during calls/pumps.
pub fn (mut p Page) pending_dialog() !DialogInfo {
	mut b := p.browser
	b.process_network_events()
	for d in b.pending_dialogs {
		if d.session_id == p.session_id {
			return d
		}
	}
	return error('no pending dialog on this page')
}

// handle_dialog accepts or dismisses the first pending dialog on this
// page (manual mode). With auto_dismiss_dialogs on, dialogs are
// already answered in the pump/call loops and this errors accordingly.
pub fn (mut p Page) handle_dialog(accept bool) ! {
	mut b := p.browser
	b.process_network_events()
	mut idx := -1
	for i, d in b.pending_dialogs {
		if d.session_id == p.session_id {
			idx = i
			break
		}
	}
	if idx < 0 {
		return error('no pending dialog on this page')
	}
	b.call_cdp('page', 'Page.handleJavaScriptDialog', json2.Any(map[string]json2.Any{
		'accept':     accept
		'promptText': b.launch_opts.dialog_prompt_text
	}), p.session_id, 5000)!
	b.pending_dialogs.delete(idx)
}

// enable_interception turns on Fetch-domain request interception for
// this page. With auto_continue, paused requests are continued the
// moment they are seen (inside the pump/call loops); without it they
// stay queued in intercepted_requests() until continue/abort is called.
pub fn (mut p Page) enable_interception(url_pattern string, auto_continue bool) ! {
	mut b := p.browser
	mut pat := map[string]json2.Any{}
	pat['urlPattern'] = url_pattern
	pat['requestStage'] = 'Request'
	mut patterns := []json2.Any{}
	patterns << json2.Any(pat)
	b.call_cdp('intercept', 'Fetch.enable', json2.Any(map[string]json2.Any{
		'patterns': patterns
	}), p.session_id, b.call_timeout_ms)!
	b.intercept_auto_continue = auto_continue
}

// disable_interception turns Fetch interception off for this page.
pub fn (mut p Page) disable_interception() ! {
	mut b := p.browser
	b.call_cdp('intercept', 'Fetch.disable', json2.null, p.session_id, b.call_timeout_ms)!
	b.intercept_auto_continue = false
}

// intercepted_requests returns the requests paused by interception so
// far (queued events are processed first).
pub fn (mut p Page) intercepted_requests() []InterceptedRequest {
	mut b := p.browser
	b.process_network_events()
	return b.intercepted
}

// continue_request lets one paused request proceed to the network.
pub fn (mut p Page) continue_request(request_id string) ! {
	mut b := p.browser
	b.call_cdp('intercept', 'Fetch.continueRequest', json2.Any(map[string]json2.Any{
		'requestId': request_id
	}), p.session_id, b.call_timeout_ms)!
}

// abort_request blocks one paused request.
pub fn (mut p Page) abort_request(request_id string) ! {
	mut b := p.browser
	b.call_cdp('intercept', 'Fetch.failRequest', json2.Any(map[string]json2.Any{
		'requestId':   request_id
		'errorReason': 'Aborted'
	}), p.session_id, b.call_timeout_ms)!
}

// set_file_input assigns local files to a file input element via the
// DOM domain (no JS-only path exists for file inputs). Backends with a
// partial DOM domain surface a clear CDP error.
pub fn (mut p Page) set_file_input(selector string, paths []string) ! {
	mut b := p.browser
	timeout := b.call_timeout_ms
	doc := b.call_raw('DOM.getDocument', json2.Any(map[string]json2.Any{
		'depth': 1
	}), p.session_id, timeout)!
	root_any := any_at(result_obj(doc), 'root')
	mut root_id := 0
	if root_any is map[string]json2.Any {
		rm := root_any.clone()
		root_id = int_of(any_at(rm, 'nodeId'))
	}
	q := b.call_raw('DOM.querySelector', json2.Any(map[string]json2.Any{
		'nodeId':   root_id
		'selector': selector
	}), p.session_id, timeout)!
	node_id := result_int(q, 'nodeId')
	if node_id == 0 {
		return error('element not found for set_file_input: ${selector}')
	}
	mut files := []json2.Any{}
	for path in paths {
		files << json2.Any(path)
	}
	b.call_raw('DOM.setFileInputFiles', json2.Any(map[string]json2.Any{
		'files':  files
		'nodeId': node_id
	}), p.session_id, timeout)!
}

// reload reloads the current page and waits for the load lifecycle.
pub fn (mut p Page) reload() ! {
	mut b := p.browser
	p.drain_stale_loads()
	b.call_cdp('page', 'Page.reload', json2.null, p.session_id, b.call_timeout_ms)!
	if p.last_url != '' {
		p.wait_loaded(p.last_url, false, b.call_timeout_ms)!
	}
}

fn (mut p Page) nav_history_move(delta int) ! {
	mut b := p.browser
	timeout := b.call_timeout_ms
	frame := b.call_cdp('page', 'Page.getNavigationHistory', json2.null, p.session_id, timeout)!
	robj := result_obj(frame)
	current := int_of(any_at(robj, 'currentIndex'))
	entries_any := any_at(robj, 'entries')
	mut target_url := ''
	mut entry_id := 0
	mut found := false
	if entries_any is []json2.Any {
		target_idx := current + delta
		if target_idx >= 0 && target_idx < entries_any.len {
			entry_any := entries_any[target_idx]
			if entry_any is map[string]json2.Any {
				em := entry_any.clone()
				entry_id = int_of(any_at(em, 'id'))
				target_url = str_of(any_at(em, 'url'))
				found = true
			}
		}
	}
	if !found {
		return error('no history entry in that direction')
	}
	p.drain_stale_loads()
	b.call_cdp('page', 'Page.navigateToHistoryEntry', json2.Any(map[string]json2.Any{
		'entryId': entry_id
	}), p.session_id, timeout)!
	p.last_url = target_url
	p.wait_loaded(target_url, false, timeout)!
}

// go_back navigates one entry back in session history.
pub fn (mut p Page) go_back() ! {
	p.nav_history_move(-1)!
}

// go_forward navigates one entry forward in session history.
pub fn (mut p Page) go_forward() ! {
	p.nav_history_move(1)!
}

// emulate_viewport applies device metrics override (size, scale,
// mobile emulation) via the Emulation domain.
pub fn (mut p Page) emulate_viewport(width int, height int, device_scale_factor f64, mobile bool) ! {
	mut b := p.browser
	b.call_cdp('emulate', 'Emulation.setDeviceMetricsOverride', json2.Any(map[string]json2.Any{
		'width':             width
		'height':            height
		'deviceScaleFactor': device_scale_factor
		'mobile':            mobile
	}), p.session_id, b.call_timeout_ms)!
}

// set_user_agent overrides the user agent via the Emulation domain.
pub fn (mut p Page) set_user_agent(ua string) ! {
	mut b := p.browser
	b.call_cdp('emulate', 'Emulation.setUserAgentOverride', json2.Any(map[string]json2.Any{
		'userAgent': ua
	}), p.session_id, b.call_timeout_ms)!
}

// wait_for_selector waits for an element to appear: poll evaluate
// `querySelector` until the timeout — assembled from patterns available
// on every backend, not dependent on a single event domain.
pub fn (mut p Page) wait_for_selector(selector string) ! {
	timeout := p.browser.call_timeout_ms
	expr := '!!document.querySelector(${js_string(selector)})'
	deadline := time.now().unix_milli() + i64(timeout)
	for time.now().unix_milli() < deadline {
		if f := p.evaluate_frame_read(expr) {
			if remote_str(f, 'value') == 'true' {
				return
			}
		}
		time.sleep(100 * time.millisecond)
	}
	return error('timeout waiting for selector ${selector} after ${timeout}ms')
}
