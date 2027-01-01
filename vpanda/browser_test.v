module vpanda

fn test_launch_option_defaults() {
	opts := LaunchOptions{}
	assert opts.auto_recover
	assert opts.auto_download
	assert opts.launch_timeout_ms == 30000
	assert opts.backend == .lightpanda

	gopts := GotoOptions{}
	assert gopts.timeout_ms == 0
	assert gopts.wait_until == 'load'
}

fn test_mapped_session_follows_chain() {
	mut b := Browser{
		transport:   unsafe { nil }
		process:     unsafe { nil }
		inflight:    {}
		net_pending: {}
		session_map: {'a': 'b', 'b': 'c'}
	}
	assert b.mapped_session('a') == 'c'
	assert b.mapped_session('b') == 'c'
	assert b.mapped_session('x') == 'x'
	assert b.mapped_session('') == ''
}

fn test_is_transport_dead_classification() {
	mut b := Browser{
		transport:   unsafe { nil }
		process:     unsafe { nil }
		inflight:    {}
		net_pending: {}
		session_map: {}
	}
	assert b.is_transport_dead('WebSocket transport already closed')
	assert b.is_transport_dead('connection reset by peer')
	assert b.is_transport_dead('trying to write on a closed socket!')
	assert !b.is_transport_dead('timeout waiting for a CDP frame after 30000ms')
	assert !b.is_transport_dead('timeout waiting for CDP response Page.navigate after 30000ms')
}
