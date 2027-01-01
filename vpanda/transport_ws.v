module vpanda

// L0 — WebSocket transport adapter (the ONLY file touching the stdlib
// net.websocket; this isolation is deliberate because the stdlib API is
// still 0.x and its callback shape has changed before — see blueprint).
// A listener thread pumps incoming text frames into a FIFO queue;
// recv_timeout takes them with an explicit deadline.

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

fn ws_on_close(mut c websocket.Client, code int, reason string, v voidptr) ! {
	mut t := unsafe { &WsTransport(v) }
	t.mutex.lock()
	t.closed = true
	t.mutex.unlock()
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

// new_ws_transport connects to the CDP endpoint and starts the listener.
pub fn new_ws_transport(url string) !&WsTransport {
	mut client := websocket.new_client(url, websocket.ClientOpt{})!
	mut t := &WsTransport{
		client: client
	}
	client.on_message_ref(ws_on_message, voidptr(t))
	client.on_close_ref(ws_on_close, voidptr(t))
	client.connect()!
	t.listener = spawn fn [client] () {
		client.listen() or {}
	}()
	return t
}

pub fn (mut t WsTransport) send(text string) ! {
	t.client.write_string(text)!
}

// recv_timeout takes the next text frame, waiting at most timeout_ms.
// Running out of time is an error — never an invented empty frame.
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
			return error('WebSocket transport already closed')
		}
		if time.now().unix_milli() >= deadline {
			return error('timeout waiting for a CDP frame after ${timeout_ms}ms')
		}
		time.sleep(5 * time.millisecond)
	}
}

pub fn (mut t WsTransport) recv() !string {
	return t.recv_timeout(30000)
}

// close_ws closes the handshake, waits for the listener, then disposes.
pub fn (mut t WsTransport) close_ws() {
	if t.closed {
		return
	}
	t.closed = true
	t.client.close(1000, 'vpanda close') or {}
	t.listener.wait()
	t.client.dispose()
}
