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
	page.wait_for_selector('p')!
	t1 := page.evaluate_string('document.title')!
	println('TITLE1: ${t1}')

	page.goto('https://quotes.toscrape.com')!
	page.wait_for_selector('.quote')!
	t2 := page.evaluate_string('document.title')!
	println('TITLE2: ${t2}')

	page.go_back()!
	t3 := page.evaluate_string('document.title')!
	println('TITLE_BACK: ${t3}')
	if t3 != t1 {
		return error('go_back did not return to the first page')
	}

	page.go_forward()!
	t4 := page.evaluate_string('document.title')!
	println('TITLE_FWD: ${t4}')
	if t4 != t2 {
		return error('go_forward did not return to the second page')
	}

	page.reload()!
	t5 := page.evaluate_string('document.title')!
	println('TITLE_RELOAD: ${t5}')
	if t5 != t2 {
		return error('reload changed the page unexpectedly')
	}
	println('HISTORY_OK backend=${name}')
}

fn main() {
	run() or {
		eprintln('HISTORY_FAIL: ${err}')
		exit(1)
	}
}
