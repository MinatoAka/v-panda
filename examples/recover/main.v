import os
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
	pid1 := browser.process.pid
	title1 := page.evaluate_string('document.title')!
	println('TITLE1: ${title1} pid=${pid1}')
	if title1 != 'Example Domain' {
		return error('first title wrong: ${title1}')
	}

	// Simulate the engine being killed mid-flight (LMK/crash): SIGKILL
	// the engine process that just served us.
	os.exec(['kill', '-9', pid1.str()])

	// The next call must recover transparently: engine relaunched,
	// page recreated, last URL reloaded, call retried.
	title2 := page.evaluate_string('document.title')!
	pid2 := browser.process.pid
	println('TITLE2: ${title2} pid=${pid2}')
	if title2 != 'Example Domain' {
		return error('title after recovery wrong: ${title2}')
	}
	if pid2 == pid1 {
		return error('engine was not relaunched (same pid)')
	}

	readable := page.readable_text()!
	println('READABLE_LEN: ${readable.len}')
	if !readable.contains('documentation') {
		return error('readable_text does not contain documentation')
	}

	println('RECOVER_OK backend=${name}')
}

fn main() {
	run() or {
		eprintln('RECOVER_FAIL: ${err}')
		exit(1)
	}
}
