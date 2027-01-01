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
	mut emu_err := ''
	page.set_user_agent('vpanda-emulation-test/1.0') or { emu_err = err.msg() }
	if emu_err != '' {
		if emu_err.contains("wasn't found") || emu_err.contains('not supported') {
			println('EMULATION_UNSUPPORTED_OK backend=${name}: ${emu_err}')
			return
		}
		return error(emu_err)
	}

	page.goto('https://example.com')!
	ua := page.evaluate_string('navigator.userAgent')!
	println('UA: ${ua}')
	if !ua.contains('vpanda-emulation-test') {
		return error('user agent override not applied')
	}

	page.emulate_viewport(400, 800, 1.0, false)!
	inner := page.evaluate_string('String(window.innerWidth)')!
	println('INNER_WIDTH: ${inner}')
	if inner != '400' {
		return error('viewport override not applied (innerWidth=${inner})')
	}
	println('EMULATION_OK backend=${name}')
}

fn main() {
	run() or {
		eprintln('EMULATION_FAIL: ${err}')
		exit(1)
	}
}
