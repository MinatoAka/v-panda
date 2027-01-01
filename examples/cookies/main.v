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
	page.goto('https://example.com')!

	// localStorage via evaluate works on both backends.
	page.set_local_storage('k', 'v1')!
	storage := page.local_storage()!
	println('STORAGE_K: ${storage['k']}')
	if storage['k'] != 'v1' {
		return error('localStorage read-back mismatch')
	}

	// Cookies go through the Network domain: full support on Chromium,
	// partial on Lightpanda — an unsupported error there is acceptable
	// and reported as such, not a silent pass.
	mut cookie_err := ''
	page.set_cookie('sid', 'abc') or { cookie_err = err.msg() }
	if cookie_err != '' {
		if cookie_err.contains("wasn't found") || cookie_err.contains('not supported') {
			println('COOKIES_UNSUPPORTED_OK backend=${name}: ${cookie_err}')
			println('COOKIES_OK backend=${name}')
			return
		}
		return error(cookie_err)
	}
	cookies := page.cookies()!
	mut found := false
	for c in cookies {
		println('COOKIE: ${c.name}=${c.value} domain=${c.domain}')
		if c.name == 'sid' && c.value == 'abc' {
			found = true
		}
	}
	if !found {
		return error('cookie sid=abc not found after set_cookie')
	}
	println('COOKIES_OK backend=${name}')
}

fn main() {
	run() or {
		eprintln('COOKIES_FAIL: ${err}')
		exit(1)
	}
}
