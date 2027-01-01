module vpanda

import json2

fn hook_override_session(mut r CdpRequest) {
	r.session_id = 'HOOKED'
}

fn hook_fill_event_session(mut f Frame) {
	if f.session_id() != '' {
		return
	}
	match f {
		ResponseFrame {
			f = ResponseFrame{
				id:            f.response_id()
				session_id:    'S1'
				result:        f.result_value()
				error_message: f.error_message()
			}
		}
		EventFrame {
			f = EventFrame{
				method:     f.event_method()
				session_id: 'S1'
				params:     f.event_params()
			}
		}
	}
}

fn test_pipeline_injects_session_and_returns_response() {
	mut t := MockTransport{
		incoming: ['{"id": 10, "sessionId": "S1", "result": {"frameId": "F1"}}']
	}
	p := Pipeline{
		capability:   lightpanda_capability()
		backend_name: 'lightpanda'
		session_id:   'S1'
	}
	f := p.call(mut t, 'goto', CdpRequest{
		id:     10
		method: 'Page.navigate'
		params: json2.Any(map[string]json2.Any{'url': 'https://example.com/'})
	})!
	assert f.is_response()
	assert f.response_id() == 10
	assert t.sent.len == 1
	sent := classify_frame(t.sent[0])!
	assert sent.response_id() == 10
	assert sent.session_id() == 'S1' // sessionId flatten disuntik pipeline
}

fn test_pipeline_send_hook_overrides_session() {
	mut t := MockTransport{
		incoming: ['{"id": 11, "result": {}}']
	}
	mut p := Pipeline{
		capability:   chromium_capability()
		backend_name: 'chromium'
		session_id:   'S1'
	}
	p.send_hooks << hook_override_session
	p.call(mut t, 'click', CdpRequest{
		id:     11
		method: 'Input.dispatchMouseEvent'
	})!
	assert t.sent.len == 1
	assert classify_frame(t.sent[0])!.session_id() == 'HOOKED'
}

fn test_pipeline_recv_hook_normalizes_event() {
	mut t := MockTransport{
		incoming: ['{"method": "Page.loadEventFired", "params": {"timestamp": 2}}']
	}
	mut p := Pipeline{
		capability:   lightpanda_capability()
		backend_name: 'lightpanda'
	}
	p.recv_hooks << hook_fill_event_session
	f := p.call(mut t, 'goto', CdpRequest{
		id:     12
		method: 'Page.navigate'
	})!
	assert !f.is_response()
	assert f.event_method() == 'Page.loadEventFired'
	assert f.session_id() == 'S1' // diisi hook terima
}

fn test_pipeline_error_has_backend_and_route_context() {
	mut t := MockTransport{
		incoming: ['{"id": 13, "error": {"code": -1, "message": "boom dari engine"}}']
	}
	p := Pipeline{
		capability:   lightpanda_capability()
		backend_name: 'lightpanda'
	}
	mut got_err := false
	if f := p.call(mut t, 'click', CdpRequest{
		id:     13
		method: 'Runtime.evaluate'
	}) {
		assert false // tak tercapai: respons engine membawa error
	} else {
		got_err = true
		msg := err.msg()
		assert msg.contains('Runtime.evaluate')
		assert msg.contains('lightpanda')
		assert msg.contains('click')
		assert msg.contains('boom dari engine')
	}
	assert got_err
}

fn test_pipeline_unsupported_route_sends_nothing() {
	mut t := MockTransport{}
	p := Pipeline{
		capability:   Capability{
			backend: .lightpanda
			domains: {}
		}
		backend_name: 'lightpanda'
	}
	mut got_err := false
	if f := p.call(mut t, 'evaluate', CdpRequest{
		id:     14
		method: 'Runtime.evaluate'
	}) {
		assert false // tak tercapai: rute unsupported
	} else {
		got_err = true
		assert err.msg().contains('tidak didukung')
	}
	assert got_err
	assert t.sent.len == 0
}

fn test_route_selection_per_backend() {
	lp := lightpanda_capability()
	ch := chromium_capability()
	// selector/content evaluate-first di kedua backend (Runtime tersedia)
	assert route_for(lp, 'query_selector') == .evaluate
	assert route_for(ch, 'query_selector') == .evaluate
	assert route_for(lp, 'content') == .evaluate
	assert route_for(lp, 'text') == .evaluate
	assert route_for(lp, 'wait_for_selector') == .evaluate
	assert route_for(ch, 'wait_for_selector') == .evaluate
	assert route_for(lp, 'keyboard') == .evaluate
	assert route_for(ch, 'keyboard') == .native
	assert route_for(lp, 'mouse') == .unsupported
	assert route_for(ch, 'mouse') == .native
	// input: native hanya bila domain Input ada, selain itu evaluate
	assert route_for(lp, 'click') == .evaluate
	assert route_for(ch, 'click') == .native
	assert route_for(lp, 'type') == .evaluate
	assert route_for(ch, 'type') == .native
	// navigasi native Page; screenshot best-effort native
	assert route_for(lp, 'goto') == .native
	assert route_for(lp, 'screenshot') == .native
	// tak dikenal selalu unsupported — tidak pernah pura-pura berhasil
	assert route_for(ch, 'halusinasi') == .unsupported
}

fn test_apply_probe_updates_copy_only() {
	lp := lightpanda_capability()
	up := apply_probe(lp, 'Input', true)
	assert up.supports('Input')
	assert !lp.supports('Input') // aslinya tidak berubah
	down := apply_probe(chromium_capability(), 'Input', false)
	assert !down.supports('Input')
	assert down.backend == .chromium
	assert down.screenshot
}

fn test_resolve_binary_priority() {
	assert resolve_binary('/env/lightpanda', '/path/lightpanda', '/home/x') == '/env/lightpanda'
	assert resolve_binary('', '/path/lightpanda', '/home/x') == '/path/lightpanda'
	assert resolve_binary('', '', '/home/x') == '/home/x/.local/bin/lightpanda'
}

fn test_mock_transport_empty_recv_errors() {
	mut t := MockTransport{}
	mut got_err := false
	if s := t.recv() {
		assert s == '' // tak tercapai: antrean kosong
	} else {
		got_err = true
	}
	assert got_err
}
