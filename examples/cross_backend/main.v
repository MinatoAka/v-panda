import vpanda

fn run() ! {
	backend := vpanda.backend_from_env()
	mut browser := vpanda.launch_with(vpanda.LaunchOptions{
		backend: backend
	})!
	defer {
		browser.close() or { eprintln('close failed: ${err}') }
	}
	name := if browser.backend == .chromium { 'chromium' } else { 'lightpanda' }

	mut page := browser.new_page()!
	page.goto_with('https://example.com', vpanda.GotoOptions{
		wait_until: 'networkidle'
	})!
	// Note: example.com currently has no <h1> (verified from
	// Lightpanda's DOM tag list) — the stable marker is <p>.
	page.wait_for_selector('p')!

	title := page.evaluate_string('document.title')!
	println('TITLE: ${title}')
	if title != 'Example Domain' {
		return error('title mismatch on backend ${name}: ${title}')
	}
	html := page.content()!
	if !html.contains('<title>Example Domain</title>') {
		return error('content() does not contain the Example Domain title on backend ${name}')
	}
	text := page.text()!
	println('TEXT_LEN: ${text.len}')
	println('TEXT_HEAD: ${text[..160]}')
	if text.len < 200 || !text.contains('domain') {
		return error('text() does not contain domain on backend ${name}')
	}
	p := page.query_selector('p')!
	println('P_HTML: ${p}')
	if p == '' {
		return error('query_selector p kosong di backend ${name}')
	}
	title_any := page.evaluate_any('document.title')!
	if title_any is string {
		if title_any != 'Example Domain' {
			return error('evaluate_any title salah di backend ${name}: ${title_any}')
		}
	} else {
		return error('evaluate_any title bukan string di backend ${name}')
	}
	page.wait_for_function("document.querySelector('p') !== null")!
	page.wait_for_network_idle(300)!
	println('NETWORK_LOG_COUNT: ${browser.network_log().len}')
	println('NOTES: ${browser.notes}')
	println('CROSS_OK backend=${name}')
}

fn main() {
	run() or {
		eprintln('CROSS_FAIL: ${err}')
		exit(1)
	}
}
