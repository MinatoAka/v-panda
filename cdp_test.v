module vpanda

import json2

fn parse_obj(text string) !map[string]json2.Any {
	return as_map(json2.decode[json2.Any](text, json2.DecoderOptions{})!)
}

fn test_build_request_minimal() {
	r := CdpRequest{
		id:     1
		method: 'Page.enable'
	}
	m := parse_obj(r.to_json())!
	assert int_of(any_at(m, 'id')) == 1
	assert str_of(any_at(m, 'method')) == 'Page.enable'
	assert 'params' !in m
	assert 'sessionId' !in m
}

fn test_build_request_with_session_and_params() {
	r := CdpRequest{
		id:         7
		method:     'Page.navigate'
		params:     json2.Any(map[string]json2.Any{'url': 'https://example.com/'})
		session_id: 'ABC123'
	}
	m := parse_obj(r.to_json())!
	assert int_of(any_at(m, 'id')) == 7
	assert str_of(any_at(m, 'method')) == 'Page.navigate'
	assert str_of(any_at(m, 'sessionId')) == 'ABC123'
	params := as_map(any_at(m, 'params'))
	assert str_of(any_at(params, 'url')) == 'https://example.com/'
}

fn test_classify_response_ok() {
	f := classify_frame('{"id": 3, "sessionId": "S1", "result": {"frameId": "F1"}}')!
	assert f.is_response()
	assert f.response_id() == 3
	assert f.session_id() == 'S1'
	assert f.error_message() == ''
	result := as_map(f.result_value())
	assert str_of(any_at(result, 'frameId')) == 'F1'
}

fn test_classify_response_error() {
	f := classify_frame('{"id": 4, "error": {"code": -32000, "message": "target crashed"}}')!
	assert f.is_response()
	assert f.response_id() == 4
	assert f.error_message() == 'target crashed'
}

fn test_classify_event() {
	f := classify_frame('{"method": "Page.loadEventFired", "sessionId": "S9", "params": {"timestamp": 1.5}}')!
	assert !f.is_response()
	assert f.event_method() == 'Page.loadEventFired'
	assert f.session_id() == 'S9'
	assert f.response_id() == -1
}

fn test_classify_invalid_frames_error() {
	mut errors := 0
	for bad in ['', 'bukan json', '[1,2]', '{"sessionId": "S1"}', '{"foo": 1}'] {
		if f := classify_frame(bad) {
			assert f.session_id() == f.session_id() // frame valid tak tercapai di data uji ini
		} else {
			errors++
		}
	}
	assert errors == 5
}

fn test_demux_out_of_order() {
	mut d := Demux{}
	d.feed('{"method": "Page.loadEventFired", "sessionId": "S1", "params": {}}')!
	d.feed('{"id": 2, "sessionId": "S1", "result": {"n": 2}}')!
	d.feed('{"id": 1, "sessionId": "S1", "result": {"n": 1}}')!
	assert d.len() == 3

	r1 := d.take_response(1)!
	assert r1.is_response()
	assert d.len() == 2

	ev := d.take_event('S1', 'Page.loadEventFired')!
	assert ev.event_method() == 'Page.loadEventFired'
	assert d.len() == 1

	// respons yang sudah diambil tidak bisa diambil dua kali
	mut missing := false
	if f := d.take_response(1) {
		assert f.response_id() == 1
	} else {
		missing = true
	}
	assert missing
	assert d.len() == 1
}
