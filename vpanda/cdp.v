module vpanda

// Pure CDP path helpers (M0): build requests and classify incoming
// frames (response vs event) without touching any browser. The live WS
// transport is milestone M1; the data shapes in this file are the
// contract that transport uses.

import json2

// CdpRequest is one CDP call: a required numeric id (the response
// demux key), a dotted method (e.g. `Page.navigate`), raw JSON params
// as json2.Any (json2.null means no params), and an optional flatten
// session_id (empty means browser-level).
pub struct CdpRequest {
pub:
	id     int
	method string
	params json2.Any = json2.null
pub mut:
	session_id string // writable by the pipeline/send hooks
}

// to_json serializes the request into one CDP text frame. Null params
// and an empty session_id are omitted, matching the shape engines accept.
pub fn (r CdpRequest) to_json() string {
	mut m := map[string]json2.Any{}
	m['id'] = r.id
	m['method'] = r.method
	has_params := match r.params {
		map[string]json2.Any { true }
		[]json2.Any { true }
		else { false }
	}
	if has_params {
		m['params'] = r.params
	}
	if r.session_id != '' {
		m['sessionId'] = r.session_id
	}
	return json2.encode(m, json2.EncoderOptions{})
}

// ResponseFrame is the reply to a CdpRequest: it carries the same id,
// a result on success, or an error message on failure.
pub struct ResponseFrame {
pub:
	id            int
	session_id    string
	result        json2.Any = json2.null
	error_message string
}

// EventFrame is an engine notification: method + params, per target session.
pub struct EventFrame {
pub:
	method     string
	session_id string
	params     json2.Any = json2.null
}

// Frame is one classified incoming message: response or event.
pub type Frame = ResponseFrame | EventFrame

pub fn (f Frame) is_response() bool {
	return f is ResponseFrame
}

pub fn (f Frame) session_id() string {
	return match f {
		ResponseFrame { f.session_id }
		EventFrame { f.session_id }
	}
}

pub fn (f Frame) response_id() int {
	return match f {
		ResponseFrame { f.id }
		EventFrame { -1 }
	}
}

pub fn (f Frame) result_value() json2.Any {
	return match f {
		ResponseFrame { f.result }
		EventFrame { json2.null }
	}
}

pub fn (f Frame) error_message() string {
	return match f {
		ResponseFrame { f.error_message }
		EventFrame { '' }
	}
}

pub fn (f Frame) event_method() string {
	return match f {
		ResponseFrame { '' }
		EventFrame { f.method }
	}
}

pub fn (f Frame) event_params() json2.Any {
	return match f {
		ResponseFrame { json2.null }
		EventFrame { f.params }
	}
}

fn str_of(v json2.Any) string {
	return match v {
		string { v }
		else { json2.encode(v, json2.EncoderOptions{}) }
	}
}

// as_map takes an Any as an object; used by tests and by paths that have
// already validated the shape. A panic here means a broken caller
// invariant, not raw engine input (raw paths match in classify_frame).
fn as_map(v json2.Any) map[string]json2.Any {
	if v is map[string]json2.Any {
		return v
	}
	panic('json2.Any is not a JSON object')
}

// any_at reads a JSON object key; a missing key yields null (callers
// needing certainty check `'key' in m` first).
fn any_at(m map[string]json2.Any, key string) json2.Any {
	return m[key] or { json2.null }
}

fn int_of(v json2.Any) int {
	return match v {
		int { v }
		i64 { int(v) }
		f64 { int(v) }
		else { 0 }
	}
}

// classify_frame parses one CDP frame text into a Frame. A frame with
// `id` is a response; a frame with `method` is an event; anything else
// (or invalid JSON / a non-object) is an error — the demux never
// silently swallows a foreign frame.
pub fn classify_frame(text string) !Frame {
	decoded := json2.decode[json2.Any](text, json2.DecoderOptions{})!
	mut m := map[string]json2.Any{}
	if decoded is map[string]json2.Any {
		m = decoded.clone()
	} else {
		return error('CDP frame is not a JSON object: ${text}')
	}
	mut sid := ''
	if 'sessionId' in m {
		sid = str_of(any_at(m, 'sessionId'))
	}
	if 'id' in m {
		mut err_msg := ''
		if 'error' in m {
			err_any := any_at(m, 'error')
			if err_any is map[string]json2.Any {
				em := err_any.clone()
				if 'message' in em {
					err_msg = str_of(any_at(em, 'message'))
				}
			}
			if err_msg == '' {
				err_msg = str_of(err_any)
			}
		}
		mut result := json2.Any(json2.null)
		if 'result' in m {
			result = any_at(m, 'result')
		}
		return ResponseFrame{
			id:            int_of(any_at(m, 'id'))
			session_id:    sid
			result:        result
			error_message: err_msg
		}
	}
	if 'method' in m {
		mut params := json2.Any(json2.null)
		if 'params' in m {
			params = any_at(m, 'params')
		}
		return EventFrame{
			method:     str_of(any_at(m, 'method'))
			session_id: sid
			params:     params
		}
	}
	return error('CDP frame without id/method (neither response nor event): ${text}')
}
