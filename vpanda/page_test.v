module vpanda

fn test_js_string_plain_and_empty() {
	assert js_string('.quote') == '".quote"'
	assert js_string('') == '""'
}

fn feed_ok(mut b Browser, line string) {
	b.events.feed(line) or { panic(err.msg()) }
}

fn test_process_network_events_tracks_inflight_and_log() {
	mut b := Browser{
		transport:   unsafe { nil }
		process:     unsafe { nil }
		inflight:    {}
		net_pending: {}
	}
	// One full batch (will → response → finished) processed at once:
	// forward order is mandatory — loadingFinished must not be
	// processed before its requestWillBeSent pair.
	feed_ok(mut b, '{"method":"Network.requestWillBeSent","sessionId":"S1","params":{"requestId":"r1","request":{"url":"https://example.com/","method":"GET"}}}')
	feed_ok(mut b, '{"method":"Network.responseReceived","sessionId":"S1","params":{"requestId":"r1","type":"Document","timestamp":123.5,"response":{"url":"https://example.com/","status":200,"mimeType":"text/html","headers":{"x-frame-options":"DENY","x-secret":"nope","set-cookie":"a=1; Path=/, b=2; HttpOnly"}}}}')
	feed_ok(mut b, '{"method":"Network.loadingFinished","sessionId":"S1","params":{"requestId":"r1"}}')
	b.process_network_events()
	assert b.inflight.len == 0
	assert b.net_log.len == 1
	assert b.net_log[0].url == 'https://example.com/'
	assert b.net_log[0].status == 200
	assert b.net_log[0].method == 'GET'
	assert b.net_log[0].mime_type == 'text/html'
	assert b.net_log[0].headers.len == 1
	assert b.net_log[0].headers['x-frame-options'] == 'DENY'
	assert b.net_log[0].set_cookie_names.len == 2
	assert b.net_log[0].set_cookie_names[0] == 'a'
	assert b.net_log[0].set_cookie_attrs[1] == 'b=2'
	assert b.net_log[0].timestamp == 123.5
	assert b.events.len() == 0
}

fn test_js_string_escapes_quotes_and_backslash() {
	assert js_string('a"b') == '"a\\"b"'
	assert js_string('a\\b') == '"a\\\\b"'
}
