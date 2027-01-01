import vpanda

fn run() ! {
	backend := vpanda.backend_from_env()
	mut browser := vpanda.launch_with(vpanda.LaunchOptions{
		backend: backend
	})!
	defer {
		browser.close() or { eprintln('close failed: ${err}') }
	}
	name := if backend == .chromium { 'chromium' } else { 'lightpanda' }

	mut page := browser.new_page()!
	mut enable_err := ''
	page.enable_interception('*://example.com/*', true) or { enable_err = err.msg() }
	if enable_err != '' {
		if enable_err.contains("wasn't found") || enable_err.contains('not supported') {
			println('INTERCEPT_UNSUPPORTED_OK backend=${name}: ${enable_err}')
			return
		}
		return error(enable_err)
	}

	page.goto('https://example.com')!
	page.wait_for_network_idle(300)!
	reqs := page.intercepted_requests()
	println('INTERCEPTED_COUNT: ${reqs.len}')
	for r in reqs {
		println('INTERCEPTED: ${r.method} ${r.url}')
	}
	if reqs.len == 0 {
		return error('no requests were intercepted')
	}
	println('INTERCEPT_OK backend=${name}')
}

fn main() {
	run() or {
		eprintln('INTERCEPT_FAIL: ${err}')
		exit(1)
	}
}
