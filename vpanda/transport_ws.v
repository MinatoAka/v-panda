module vpanda

// L0 — adapter transport WebSocket (SATU-SATUNYA file yang menyentuh
// net.websocket stdlib; isolasi ini sengaja, karena API stdlib masih 0.x
// dan pernah berubah bentuk callback — lihat blueprint). Thread listener
// memompa frame teks masuk ke antrean FIFO; recv_timeout mengambilnya
// dengan batas waktu eksplisit.

import net.websocket
import sync
import time

@[heap]
pub struct WsTransport {
pub mut:
	client   &websocket.Client
	listener thread
	queue    []string
	mutex    sync.Mutex
	closed   bool
}

fn ws_on_message(mut c websocket.Client, msg &websocket.Message, v voidptr) ! {
	mut t := unsafe { &WsTransport(v) }
	if msg.opcode == .text_frame || msg.opcode == .binary_frame {
		text := msg.payload.bytestr()
		t.mutex.lock()
		t.queue << text
		t.mutex.unlock()
	}
}

// new_ws_transport menghubungkan ke endpoint CDP dan menyalakan listener.
pub fn new_ws_transport(url string) !&WsTransport {
	mut client := websocket.new_client(url, websocket.ClientOpt{})!
	mut t := &WsTransport{
		client: client
	}
	client.on_message_ref(ws_on_message, voidptr(t))
	client.connect()!
	t.listener = spawn fn [client] () {
		client.listen() or {}
	}()
	return t
}

pub fn (mut t WsTransport) send(text string) ! {
	t.client.write_string(text)!
}

// recv_timeout mengambil frame teks berikutnya, menunggu maksimal
// timeout_ms. Habis waktu adalah error — bukan frame kosong karangan.
pub fn (mut t WsTransport) recv_timeout(timeout_ms int) !string {
	deadline := time.now().unix_milli() + i64(timeout_ms)
	for {
		t.mutex.lock()
		if t.queue.len > 0 {
			head := t.queue[0]
			t.queue.delete(0)
			t.mutex.unlock()
			return head
		}
		closed := t.closed
		t.mutex.unlock()
		if closed {
			return error('transport WebSocket sudah ditutup')
		}
		if time.now().unix_milli() >= deadline {
			return error('timeout menunggu frame CDP setelah ${timeout_ms}ms')
		}
		time.sleep(5 * time.millisecond)
	}
}

pub fn (mut t WsTransport) recv() !string {
	return t.recv_timeout(30000)
}

// close_ws menutup handshake, menunggu listener selesai, lalu dispose.
pub fn (mut t WsTransport) close_ws() {
	if t.closed {
		return
	}
	t.closed = true
	t.client.close(1000, 'vpanda close') or {}
	t.listener.wait()
	t.client.dispose()
}
