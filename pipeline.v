module vpanda

// Pipeline intervensi jalur CDP di atas transport apa pun (M0 diuji di atas
// MockTransport; transport WS nyata adalah M1): sebelum kirim — pilih rute
// dari capability backend, suntik sessionId flatten, jalankan hook kirim;
// sesudah terima — klasifikasi frame, jalankan hook terima (normalisasi),
// dan bungkus error mentah CDP menjadi error V berkonteks (metode fasad,
// backend, rute). Rute yang unsupported gagal sebelum apa pun terkirim.

// Transport adalah jalur teks dua arah tempat frame CDP mengalir.
pub interface Transport {
	send(text string) !
	recv() !string
}

// MockTransport adalah transport in-memory untuk uji unit tanpa browser:
// teks keluar tercatat di `sent`, teks masuk diambil berurutan dari
// `incoming`. recv pada antrean kosong adalah error, bukan tebakan.
pub struct MockTransport {
pub mut:
	sent     []string
	incoming []string
}

pub fn (mut t MockTransport) send(text string) ! {
	t.sent << text
}

pub fn (mut t MockTransport) recv() !string {
	if t.incoming.len == 0 {
		return error('mock transport: antrean masuk kosong')
	}
	head := t.incoming[0]
	t.incoming.delete(0)
	return head
}

// Hook kirim mentransformasi request sesudah augmentasi pipeline, sebelum
// serialisasi; hook terima menormalisasi frame sesudah klasifikasi.
pub struct Pipeline {
pub mut:
	capability Capability
	backend_name string
	session_id string // diisi ke request yang session_id-nya kosong
	send_hooks []fn (mut CdpRequest)
	recv_hooks []fn (mut Frame)
}

// call menjalankan satu panggilan fasad melalui pipeline. `facade_method`
// dipakai untuk pemilihan rute dan konteks error; `req` adalah request CDP
// yang sebenarnya akan dikirim.
pub fn (p Pipeline) call(mut t Transport, facade_method string, req CdpRequest) !Frame {
	route := route_for(p.capability, facade_method)
	if route == .unsupported {
		return error('${facade_method} tidak didukung backend ${p.backend_name} (capability)')
	}
	mut r := req
	if r.session_id == '' && p.session_id != '' {
		r.session_id = p.session_id
	}
	for h in p.send_hooks {
		h(mut r)
	}
	t.send(r.to_json())!
	mut frame := classify_frame(t.recv()!)!
	for h in p.recv_hooks {
		h(mut frame)
	}
	msg := frame.error_message()
	if msg != '' {
		return error('CDP ${req.method} gagal di backend ${p.backend_name} via rute ${route} untuk ${facade_method}: ${msg}')
	}
	return frame
}
