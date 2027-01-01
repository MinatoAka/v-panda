module vpanda

// Demux adalah antrean frame masuk hasil klasifikasi (lihat classify_frame):
// respons diambil berdasarkan id panggilan, event berdasarkan
// (sessionId, method). Frame yang belum cocok tinggal di antrean — urutan
// datang tidak diasumsikan, karena event sesi lain boleh menyela respons.

pub struct Demux {
pub mut:
	pending []Frame
}

pub fn (d Demux) len() int {
	return d.pending.len
}

// feed mem-parsing satu teks frame dan memasukkannya ke antrean. Teks yang
// bukan frame CDP valid menghasilkan error dan tidak mengotori antrean.
pub fn (mut d Demux) feed(text string) ! {
	d.pending << classify_frame(text)!
}

// take_response mengambil (dan menghapus) respons ber-id tersebut.
pub fn (mut d Demux) take_response(id int) !Frame {
	for i, f in d.pending {
		if f.is_response() && f.response_id() == id {
			d.pending.delete(i)
			return f
		}
	}
	return error('respons CDP id ${id} belum tiba (pending: ${d.pending.len} frame)')
}

// take_event mengambil (dan menghapus) event method pada sesi tersebut.
pub fn (mut d Demux) take_event(session_id string, method string) !Frame {
	for i, f in d.pending {
		if !f.is_response() && f.session_id() == session_id && f.event_method() == method {
			d.pending.delete(i)
			return f
		}
	}
	return error('event CDP ${method} sesi ${session_id} belum tiba (pending: ${d.pending.len} frame)')
}
