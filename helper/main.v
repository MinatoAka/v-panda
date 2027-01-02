// vpanda-helper: JSON stdio bridge for non-V consumers (TypeScript/
// Python agent tools, etc.). One JSON request per stdin line, one JSON
// response per stdout line. Protocol:
//
//   {"id":1,"op":"launch","backend":"chromium"}
//   {"id":2,"op":"new_page"}                       -> {"result":{"page":1}}
//   {"id":3,"op":"goto","page":1,"url":"https://example.com"}
//   {"id":4,"op":"evaluate_any","page":1,"expr":"document.title"}
//   {"id":5,"op":"close"}
//
// Success response: {"id":N,"ok":true,"result":...}
// Failure response: {"id":N,"ok":false,"error":"..."}
// The browser is opened once (launch op) and closed by the close op or EOF.
import json2
import vpanda

struct Helper {
mut:
	browser  &vpanda.Browser = unsafe { nil }
	pages    map[int]&vpanda.Page
	next_page int
	done     bool
}

fn req_str(m map[string]json2.Any, key string) string {
	v := m[key] or { json2.null }
	return match v {
		string { v }
		else { '' }
	}
}

fn req_int(m map[string]json2.Any, key string) int {
	v := m[key] or { json2.null }
	return match v {
		int { v }
		i64 { int(v) }
		f64 { int(v) }
		else { 0 }
	}
}

fn req_num(m map[string]json2.Any, key string) f64 {
	v := m[key] or { json2.null }
	return match v {
		int { f64(v) }
		i64 { f64(v) }
		f64 { v }
		else { 0.0 }
	}
}

fn req_bool(m map[string]json2.Any, key string) bool {
	v := m[key] or { json2.null }
	return match v {
		bool { v }
		else { false }
	}
}

fn any_str(v json2.Any) string {
	return match v {
		string { v }
		else { json2.encode(v, json2.EncoderOptions{}) }
	}
}

fn (mut h Helper) page_of(m map[string]json2.Any) !&vpanda.Page {
	id := req_int(m, 'page')
	p := h.pages[id] or { return error('unknown page: ${id}') }
	return p
}

fn (mut h Helper) handle(req map[string]json2.Any) !json2.Any {
	op := req_str(req, 'op')
	match op {
		'ping' {
			return json2.Any(map[string]json2.Any{
				'protocol': vpanda.helper_protocol_version
				'pong':     true
			})
		}
		'launch' {
			if !isnil(h.browser) {
				return error('browser already launched')
			}
			backend := if req_str(req, 'backend') == 'chromium' {
				vpanda.BackendKind.chromium
			} else if req_str(req, 'backend') == 'auto' {
				vpanda.BackendKind.auto
			} else {
				vpanda.BackendKind.lightpanda
			}
			h.browser = vpanda.launch_with(vpanda.LaunchOptions{
				backend: backend
				binary:  req_str(req, 'binary')
			})!
			resolved_backend := if h.browser.backend == .chromium { 'chromium' } else { 'lightpanda' }
			return json2.Any(map[string]json2.Any{
				'backend':  resolved_backend
				'protocol': vpanda.helper_protocol_version
			})
		}
		'new_page' {
			mut b := h.browser
			if isnil(b) {
				return error('browser not launched yet')
			}
			page := b.new_page()!
			h.next_page++
			h.pages[h.next_page] = page
			return json2.Any(map[string]json2.Any{
				'page': h.next_page
			})
		}
		'goto' {
			mut p := h.page_of(req)!
			wait_until := req_str(req, 'wait_until')
			p.goto_with(req_str(req, 'url'), vpanda.GotoOptions{
				timeout_ms: req_int(req, 'timeout_ms')
				wait_until: if wait_until != '' { wait_until } else { 'load' }
			})!
			return json2.Any(map[string]json2.Any{
				'url': req_str(req, 'url')
			})
		}
		'content' {
			mut p := h.page_of(req)!
			return json2.Any(p.content()!)
		}
		'readable_text' {
			mut p := h.page_of(req)!
			return json2.Any(p.readable_text()!)
		}
		'text' {
			mut p := h.page_of(req)!
			return json2.Any(p.text()!)
		}
		'evaluate_string' {
			mut p := h.page_of(req)!
			return json2.Any(p.evaluate_string(req_str(req, 'expr'))!)
		}
		'evaluate_any' {
			mut p := h.page_of(req)!
			return p.evaluate_any(req_str(req, 'expr'))!
		}
		'click' {
			mut p := h.page_of(req)!
			p.click(req_str(req, 'selector'))!
			return json2.null
		}
		'type_text' {
			mut p := h.page_of(req)!
			p.type_text(req_str(req, 'selector'), req_str(req, 'text'))!
			return json2.null
		}
		'wait_for_selector' {
			mut p := h.page_of(req)!
			p.wait_for_selector(req_str(req, 'selector'))!
			return json2.null
		}
		'wait_for_function' {
			mut p := h.page_of(req)!
			p.wait_for_function(req_str(req, 'expr'))!
			return json2.null
		}
		'element_text' {
			mut p := h.page_of(req)!
			mut handle := p.query_handle(req_str(req, 'selector'))!
			return json2.Any(handle.text()!)
		}
		'press_key' {
			mut p := h.page_of(req)!
			p.press_key(req_str(req, 'key'))!
			return json2.null
		}
		'mouse_move' {
			mut p := h.page_of(req)!
			p.mouse_move(req_num(req, 'x'), req_num(req, 'y'))!
			return json2.null
		}
		'mouse_click' {
			mut p := h.page_of(req)!
			p.mouse_click(req_num(req, 'x'), req_num(req, 'y'))!
			return json2.null
		}
		'emulate_color_scheme' {
			mut p := h.page_of(req)!
			p.emulate_color_scheme(req_str(req, 'scheme'))!
			return json2.null
		}
		'wait_for_network_idle' {
			mut p := h.page_of(req)!
			quiet := req_int(req, 'quiet_ms')
			p.wait_for_network_idle(if quiet > 0 { quiet } else { 300 })!
			return json2.null
		}
		'screenshot' {
			mut p := h.page_of(req)!
			meta := p.screenshot_labeled(req_str(req, 'path'), vpanda.ScreenshotOptions{
				format:      if req_str(req, 'format') != '' { req_str(req, 'format') } else { 'png' }
				quality:     req_int(req, 'quality')
				full_page:   req_bool(req, 'full_page')
				has_clip:    req_bool(req, 'has_clip')
				clip_x:      req_num(req, 'clip_x')
				clip_y:      req_num(req, 'clip_y')
				clip_width:  req_num(req, 'clip_width')
				clip_height: req_num(req, 'clip_height')
			})!
			return json2.Any(map[string]json2.Any{
				'bytes':          meta.bytes
				'backend':        meta.backend
				'pixel_accurate': meta.pixel_accurate
				'format':         meta.format
				'width':          meta.width
				'height':         meta.height
				'full_page':      meta.full_page
			})
		}
		'network_log' {
			mut b := h.browser
			if isnil(b) {
				return error('browser not launched yet')
			}
			mut entries := []json2.Any{}
			for e in b.network_log() {
				mut hm := map[string]json2.Any{}
				for hk, hv in e.headers {
					hm[hk] = hv
				}
				mut names := []json2.Any{}
				for n in e.set_cookie_names {
					names << json2.Any(n)
				}
				mut attrs := []json2.Any{}
				for a in e.set_cookie_attrs {
					attrs << json2.Any(a)
				}
				entries << json2.Any(map[string]json2.Any{
					'request_id':       e.request_id
					'url':              e.url
					'method':           e.method
					'status':           e.status
					'mime_type':        e.mime_type
					'resource_type':    e.resource_type
					'headers':          hm
					'set_cookie_names': names
					'set_cookie_attrs': attrs
					'timestamp':        e.timestamp
				})
			}
			return json2.Any(map[string]json2.Any{
				'entries': entries
			})
		}
		'frames' {
			mut p := h.page_of(req)!
			mut entries := []json2.Any{}
			for f in p.frames()! {
				entries << json2.Any(map[string]json2.Any{
					'id':        f.id
					'url':       f.url
					'name':      f.name
					'parent_id': f.parent_id
				})
			}
			return json2.Any(map[string]json2.Any{
				'entries': entries
			})
		}
		'evaluate_any_in_frame' {
			mut p := h.page_of(req)!
			return p.evaluate_any_in_frame(req_str(req, 'frame_id'), req_str(req, 'expr'))!
		}
		'evaluate_string_in_frame' {
			mut p := h.page_of(req)!
			return json2.Any(p.evaluate_string_in_frame(req_str(req, 'frame_id'), req_str(req, 'expr'))!)
		}
		'cookies' {
			mut p := h.page_of(req)!
			mut entries := []json2.Any{}
			for c in p.cookies()! {
				entries << json2.Any(map[string]json2.Any{
					'name':      c.name
					'value':     c.value
					'domain':    c.domain
					'path':      c.path
					'http_only': c.http_only
					'secure':    c.secure
					'expires':   c.expires
				})
			}
			return json2.Any(map[string]json2.Any{
				'entries': entries
			})
		}
		'set_cookie' {
			mut p := h.page_of(req)!
			p.set_cookie(req_str(req, 'name'), req_str(req, 'value'))!
			return json2.null
		}
		'clear_cookies' {
			mut p := h.page_of(req)!
			p.clear_cookies()!
			return json2.null
		}
		'local_storage' {
			mut p := h.page_of(req)!
			mut sm := map[string]json2.Any{}
			for k, v in p.local_storage()! {
				sm[k] = v
			}
			return json2.Any(sm)
		}
		'set_local_storage' {
			mut p := h.page_of(req)!
			p.set_local_storage(req_str(req, 'key'), req_str(req, 'value'))!
			return json2.null
		}
		'pending_dialog' {
			mut p := h.page_of(req)!
			d := p.pending_dialog()!
			return json2.Any(map[string]json2.Any{
				'session_id':     d.session_id
				'message':        d.message
				'type':           d.dialog_type
				'default_prompt': d.default_prompt
			})
		}
		'handle_dialog' {
			mut p := h.page_of(req)!
			p.handle_dialog(req_bool(req, 'accept'))!
			return json2.null
		}
		'enable_interception' {
			mut p := h.page_of(req)!
			p.enable_interception(req_str(req, 'url_pattern'), req_bool(req, 'auto_continue'))!
			return json2.null
		}
		'disable_interception' {
			mut p := h.page_of(req)!
			p.disable_interception()!
			return json2.null
		}
		'intercepted_requests' {
			mut p := h.page_of(req)!
			mut entries := []json2.Any{}
			for r in p.intercepted_requests() {
				entries << json2.Any(map[string]json2.Any{
					'request_id':    r.request_id
					'url':           r.url
					'method':        r.method
					'resource_type': r.resource_type
				})
			}
			return json2.Any(map[string]json2.Any{
				'entries': entries
			})
		}
		'continue_request' {
			mut p := h.page_of(req)!
			p.continue_request(req_str(req, 'request_id'))!
			return json2.null
		}
		'abort_request' {
			mut p := h.page_of(req)!
			p.abort_request(req_str(req, 'request_id'))!
			return json2.null
		}
		'set_file_input' {
			mut p := h.page_of(req)!
			mut paths := []string{}
			pv := req['paths'] or { json2.null }
			if pv is []json2.Any {
				for it in pv {
					paths << any_str(it)
				}
			}
			p.set_file_input(req_str(req, 'selector'), paths)!
			return json2.null
		}
		'reload' {
			mut p := h.page_of(req)!
			p.reload()!
			return json2.null
		}
		'go_back' {
			mut p := h.page_of(req)!
			p.go_back()!
			return json2.null
		}
		'go_forward' {
			mut p := h.page_of(req)!
			p.go_forward()!
			return json2.null
		}
		'mouse_down' {
			mut p := h.page_of(req)!
			p.mouse_down(req_num(req, 'x'), req_num(req, 'y'), req_str(req, 'button'))!
			return json2.null
		}
		'mouse_up' {
			mut p := h.page_of(req)!
			p.mouse_up(req_num(req, 'x'), req_num(req, 'y'), req_str(req, 'button'))!
			return json2.null
		}
		'mouse_wheel' {
			mut p := h.page_of(req)!
			p.mouse_wheel(req_num(req, 'x'), req_num(req, 'y'), req_num(req, 'delta_x'), req_num(req, 'delta_y'))!
			return json2.null
		}
		'emulate_viewport' {
			mut p := h.page_of(req)!
			p.emulate_viewport(req_int(req, 'width'), req_int(req, 'height'), req_num(req, 'device_scale_factor'), req_bool(req, 'mobile'))!
			return json2.null
		}
		'set_user_agent' {
			mut p := h.page_of(req)!
			p.set_user_agent(req_str(req, 'ua'))!
			return json2.null
		}
		'close_page' {
			mut p := h.page_of(req)!
			p.close()!
			id := req_int(req, 'page')
			h.pages.delete(id)
			return json2.null
		}
		'close' {
			h.done = true
			return json2.null
		}
		else {
			return error('unknown op: ${op}')
		}
	}
}

fn C.write(fd int, buf voidptr, count u64) i64

fn respond(id int, ok bool, result json2.Any, err_msg string) {
	mut m := map[string]json2.Any{
		'id': id
		'ok': ok
	}
	if ok {
		m['result'] = result
	} else {
		m['error'] = err_msg
	}
	line := json2.encode(m, json2.EncoderOptions{}) + '\n'
	// Write straight to fd 1 (no stdio buffering) so an interactive
	// agent receives each response line without waiting for a flush.
	mut sent := 0
	for sent < line.len {
		n := unsafe { C.write(1, line.str + sent, u64(line.len - sent)) }
		if n <= 0 {
			panic('failed to write helper response')
		}
		sent += int(n)
	}
}

fn C.read(fd int, buf voidptr, count u64) i64

fn read_stdin_line() (string, bool) {
	mut buf := []u8{}
	for {
		mut byte := u8(0)
		n := unsafe { C.read(0, &byte, 1) }
		if n <= 0 {
			return buf.bytestr(), true
		}
		if byte == 10 {
			return buf.bytestr(), false
		}
		if byte != 13 {
			buf << byte
		}
	}
}

fn main() {
	mut h := Helper{
		pages: {}
	}
	for {
		line, eof := read_stdin_line()
		if line.len > 0 {
			decoded := json2.decode[json2.Any](line, json2.DecoderOptions{}) or {
				respond(0, false, json2.null, 'request is not valid JSON')
				if eof {
					break
				}
				continue
			}
			if decoded is map[string]json2.Any {
				req := decoded.clone()
				id := req_int(req, 'id')
				mut ok := true
				result := h.handle(req) or {
					ok = false
					respond(id, false, json2.null, err.msg())
					json2.Any(json2.null)
				}
				if ok {
					respond(id, true, result, '')
				}
				if h.done {
					break
				}
			} else {
				respond(0, false, json2.null, 'request is not a JSON object')
			}
		}
		if eof {
			break
		}
	}
	if !isnil(h.browser) {
		h.browser.close() or { eprintln('close failed: ${err}') }
	}
}
