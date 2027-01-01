import vpanda

fn run() ! {
	backend := vpanda.backend_from_env()
	if backend == .chromium {
		// Koneksi Chromium bersifat page-scoped; multi-page adalah
		// kemampuan backend Lightpanda (target flatten) saat ini.
		println('MULTIPAGE_SKIPPED backend=chromium')
		return
	}

	mut browser := vpanda.launch_with(vpanda.LaunchOptions{
		backend: backend
	})!
	defer {
		browser.close() or { eprintln('close gagal: ${err}') }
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
		return error('halaman 1 salah: ${t1}')
	}

	// Menutup halaman 1 tidak boleh mengganggu halaman 2.
	p1.close()!
	still := p2.text()!
	println('P2_TEXT_LEN_SESUDAH_P1_CLOSE: ${still.len}')
	if still.len < 100 {
		return error('halaman 2 rusak sesudah halaman 1 ditutup')
	}

	println('MULTIPAGE_OK')
}

fn main() {
	run() or {
		eprintln('MULTIPAGE_FAIL: ${err}')
		exit(1)
	}
}
