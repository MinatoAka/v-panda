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

	path := os.getenv('VPANDA_SCREENSHOT_PATH')
	mut target := path
	if target == '' {
		target = '/tmp/vpanda-shot.png'
	}
	n := page.screenshot(target) or {
		println('SCREENSHOT_UNSUPPORTED backend=${name}: ${err}')
		return
	}
	println('SCREENSHOT_BYTES: ${n} path=${target}')
	data := os.read_bytes(target)!
	is_png := data.len >= 4 && data[0] == 0x89 && data[1] == 0x50 && data[2] == 0x4e && data[3] == 0x47
	println('PNG_MAGIC: ${is_png}')
	if !is_png {
		return error('file screenshot bukan PNG (backend ${name})')
	}
	println('SCREENSHOT_OK backend=${name}')

	full_path := '${target}.full.png'
	full_n := page.screenshot_options(full_path, true) or {
		println('SCREENSHOT_FULLPAGE_UNSUPPORTED backend=${name}: ${err}')
		return
	}
	println('SCREENSHOT_FULLPAGE_BYTES: ${full_n} path=${full_path}')
	if full_n <= 0 {
		return error('full-page screenshot returned 0 bytes')
	}
	println('SCREENSHOT_FULLPAGE_OK backend=${name}')
}

fn main() {
	run() or {
		eprintln('SCREENSHOT_FAIL: ${err}')
		exit(1)
	}
}
