module vpanda

// Helper murni jalur CDP (M0): bangun request dan klasifikasikan frame masuk
// (respons vs event) tanpa menyentuh browser mana pun. Transport WS nyata
// adalah milestone M1; bentuk data di file ini adalah kontrak yang dipakai
// transport itu nanti.

import json2

// CdpRequest adalah satu panggilan CDP: id numerik wajib (kunci demux
// respons), method bertitik (mis. `Page.navigate`), params JSON mentah
// sebagai json2.Any (json2.null berarti tanpa params), dan session_id
// flatten opsional (kosong = level browser).
pub struct CdpRequest {
pub:
	id     int
	method string
	params json2.Any = json2.null
pub mut:
	session_id string // dapat ditulis pipeline/hook kirim
}

// to_json menyerialisasi request ke satu frame teks CDP. params yang null
// dan session_id kosong tidak ditulis, sesuai bentuk yang diterima engine.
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

// ResponseFrame adalah balasan atas CdpRequest: membawa id yang sama,
// result bila sukses, atau pesan error bila gagal.
pub struct ResponseFrame {
pub:
	id            int
	session_id    string
	result        json2.Any = json2.null
	error_message string
}

// EventFrame adalah notifikasi engine: method + params, per sesi target.
pub struct EventFrame {
pub:
	method     string
	session_id string
	params     json2.Any = json2.null
}

// Frame adalah satu pesan masuk terklasifikasi: respons atau event.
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

// as_map mengambil Any sebagai objek; dipakai test dan jalur yang sudah
// memvalidasi bentuknya. Panic di sini menandakan invariant pemanggil rusak,
// bukan input engine mentah (jalur mentah memakai match di classify_frame).
fn as_map(v json2.Any) map[string]json2.Any {
	if v is map[string]json2.Any {
		return v
	}
	panic('json2.Any bukan objek JSON')
}

// any_at membaca kunci objek JSON; kunci absen menghasilkan null (pemanggil
// yang butuh kepastian memeriksa `'kunci' in m` lebih dulu).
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

// classify_frame mem-parsing satu teks frame CDP menjadi Frame. Frame dengan
// `id` adalah respons; frame dengan `method` adalah event; selain itu (atau
// JSON tak valid / bukan objek) adalah error — demux tidak pernah menelan
// frame asing secara diam-diam.
pub fn classify_frame(text string) !Frame {
	decoded := json2.decode[json2.Any](text, json2.DecoderOptions{})!
	mut m := map[string]json2.Any{}
	if decoded is map[string]json2.Any {
		m = decoded.clone()
	} else {
		return error('frame CDP bukan objek JSON: ${text}')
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
	return error('frame CDP tanpa id/method (bukan respons/event): ${text}')
}
