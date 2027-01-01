import vpanda

fn run() ! {
	backend := vpanda.backend_from_env()
	if backend == .chromium {
		// The Chromium connection is page-scoped; multi-page is a
		// Lightpanda-backend capability (flatten targets) for now.
		println('MULTIPAGE_SKIPPED backend=chromium')
		return
	}

	mut browser := vpanda.launch_with(vpanda.LaunchOptions{
		backend: backend
	})!
	defer {
		browser.close() or { eprintln('close failed: ${err}') }
	}

	mut p1 := browser.new_page()!
	mut p2 := browser.new_page()!

	p1.goto('https://example.com')!
	p1.wait_for_selector('p')!
	t1 := p1.evaluate_string('document.title')!
	println('P1_TITLE: ${t1}')

	p2.goto('https://quotes.toscrape.com')!
	p2.wait_for_selector('.quote')!
	t2 := p2.evaluate_string('document.title')!
	println('P2_TITLE: ${t2}')

	if t1 != 'Example Domain' {
		return error('page 1 wrong: ${t1}')
	}

	// Closing page 1 must not disturb page 2.
	p1.close()!
	still := p2.text()!
	println('P2_TEXT_LEN_SESUDAH_P1_CLOSE: ${still.len}')
	if still.len < 100 {
		return error('page 2 broken after page 1 was closed')
	}

	println('MULTIPAGE_OK')
}

fn main() {
	run() or {
		eprintln('MULTIPAGE_FAIL: ${err}')
		exit(1)
	}
}
