import vpanda

const form_html = '<form id="f"><input id="name" name="name" value=""><button id="go" type="submit">Send</button></form><p id="result"></p><script>document.getElementById(\'f\').addEventListener(\'submit\',function(ev){ev.preventDefault();document.getElementById(\'result\').textContent=\'submitted:\'+document.getElementById(\'name\').value})</script>'

fn run() ! {
	backend := vpanda.backend_from_env()
	mut browser := vpanda.launch_with(vpanda.LaunchOptions{
		backend: backend
	})!
	println('BACKEND: ${if backend == .chromium { 'chromium' } else { 'lightpanda' }}')
	defer {
		browser.close() or { eprintln('close failed: ${err}') }
	}
	mut page := browser.new_page()!
	page.set_content(form_html)!
	page.wait_for_selector('#name')!

	page.type_text('#name', 'panda')!
	value := page.query_selector('#name')!
	println('FIELD_HTML: ${value}')
	dom_value := page.evaluate_string("document.querySelector('#name').value")!
	println('FIELD_VALUE: ${dom_value}')
	if dom_value != 'panda' {
		return error('field value from DOM is not panda: ${dom_value}')
	}

	page.click('#go')!
	page.wait_for_selector('#result')!
	result := page.evaluate_string("document.querySelector('#result').textContent")!
	println('RESULT_TEXT: ${result}')
	if result != 'submitted:panda' {
		return error('submit result from DOM does not match: ${result}')
	}

	println('FORM_OK')
}

fn main() {
	run() or {
		eprintln('FORM_FAIL: ${err}')
		exit(1)
	}
}
