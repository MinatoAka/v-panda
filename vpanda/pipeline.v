module vpanda

// CDP intervention pipeline over any transport (M0 tested it over
// MockTransport; the live WS transport is M1): before sending — pick the
// route from the backend capability, inject the flatten sessionId, run
// send hooks; after receiving — classify the frame, run receive hooks
// (normalization), and wrap raw CDP errors into contextual V errors
// (facade method, backend, route). An unsupported route fails before
// anything is sent.

// Transport is the bidirectional text path CDP frames flow over.
pub interface Transport {
	send(text string) !
	recv() !string
}

// MockTransport is an in-memory transport for unit tests without a
// browser: outgoing text is recorded in `sent`, incoming text is taken
// in order from `incoming`. Receiving from an empty queue is an error,
// not a guess.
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
		return error('mock transport: incoming queue is empty')
	}
	head := t.incoming[0]
	t.incoming.delete(0)
	return head
}

// Send hooks transform the request after pipeline augmentation, before
// serialization; receive hooks normalize the frame after classification.
pub struct Pipeline {
pub mut:
	capability Capability
	backend_name string
	session_id string // filled into requests whose session_id is empty
	send_hooks []fn (mut CdpRequest)
	recv_hooks []fn (mut Frame)
}

// prepare is the send half of the pipeline: route selection (unsupported
// fails here, before anything is sent), default sessionId injection,
// then send hooks. Used by `call` (mock transport) and by Browser, which
// handles real-frame demultiplexing itself.
pub fn (p Pipeline) prepare(facade_method string, req CdpRequest) !CdpRequest {
	route := route_for(p.capability, facade_method)
	if route == .unsupported {
		return error('${facade_method} not supported by backend ${p.backend_name} (capability)')
	}
	mut r := req
	if r.session_id == '' && p.session_id != '' {
		r.session_id = p.session_id
	}
	for h in p.send_hooks {
		h(mut r)
	}
	return r
}

// finish is the receive half of the pipeline: receive hooks
// (normalization), then raw CDP errors wrapped with facade method,
// backend, and route context.
pub fn (p Pipeline) finish(facade_method string, req CdpRequest, mut frame Frame) !Frame {
	for h in p.recv_hooks {
		h(mut frame)
	}
	msg := frame.error_message()
	if msg != '' {
		route := route_for(p.capability, facade_method)
		return error('CDP ${req.method} failed on backend ${p.backend_name} via ${route} route for ${facade_method}: ${msg}')
	}
	return frame
}

// call runs one facade call through the pipeline over a simple
// synchronous transport (the M0 mock). `req` is the CDP request
// actually sent.
pub fn (p Pipeline) call(mut t Transport, facade_method string, req CdpRequest) !Frame {
	r := p.prepare(facade_method, req)!
	t.send(r.to_json())!
	mut frame := classify_frame(t.recv()!)!
	return p.finish(facade_method, req, mut frame)
}
