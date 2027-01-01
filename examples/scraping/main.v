import vpanda

fn run() ! {
	mut browser := vpanda.launch()!
	defer {
		browser.close() or { eprintln('close gagal: ${err}') }
	}
	mut page := browser.new_page()!
	page.goto('https://quotes.toscrape.com')!
	page.wait_for_selector('.quote')!

	quotes := page.query_selector_all('.quote')!
	println('QUOTE_COUNT: ${quotes.len}')
	if quotes.len == 0 {
		return error('tidak ada elemen .quote di halaman')
	}

	first := page.query_selector('.quote .text')!
	println('FIRST_QUOTE_HTML: ${first}')
	if first == '' {
		return error('query_selector .quote .text kosong')
	}

	body_text := page.text()!
	println('TEXT_LEN: ${body_text.len}')
	if body_text.len < 100 {
		return error('text() terlalu pendek: ${body_text.len} karakter')
	}

	println('SCRAPING_OK')
}

fn main() {
	run() or {
		eprintln('SCRAPING_FAIL: ${err}')
		exit(1)
	}
}
