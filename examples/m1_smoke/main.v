import vpanda

fn run() ! {
	mut browser := vpanda.launch()!
	defer {
		browser.close() or { eprintln('close failed: ${err}') }
	}
	mut page := browser.new_page()!
	page.goto('https://example.com')!
	html := page.content()!
	title := page.evaluate_string('document.title')!
	println('TITLE: ${title}')
	println('HTML_LEN: ${html.len}')
	if !html.contains('<title>Example Domain</title>') {
		return error('content() does not contain <title>Example Domain</title>')
	}
	if title != 'Example Domain' {
		return error('document.title is not Example Domain: ${title}')
	}
	println('M1_SMOKE_OK')
}

fn main() {
	run() or {
		eprintln('M1_SMOKE_FAIL: ${err}')
		exit(1)
	}
}
