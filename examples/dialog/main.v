import time
import vpanda

const page_html = '<button id="go">Go</button><script>window.__after="";document.getElementById("go").addEventListener("click",function(){alert("hi");window.__after="done"})</script>'

fn run() ! {
	backend := vpanda.backend_from_env()
	mut browser := vpanda.launch_with(vpanda.LaunchOptions{
		backend:             backend
		auto_dismiss_dialogs: true
	})!
	defer {
		browser.close() or { eprintln('close failed: ${err}') }
	}
	name := if backend == .chromium { 'chromium' } else { 'lightpanda' }

	mut page := browser.new_page()!
	page.set_content(page_html)!
	page.wait_for_selector('#go')!
	page.click('#go')!

	deadline := time.now().unix_milli() + 5000
	mut after := ''
	for time.now().unix_milli() < deadline {
		after = page.evaluate_string('window.__after')!
		if after == 'done' {
			break
		}
		time.sleep(100 * time.millisecond)
	}
	println('AFTER_ALERT: ${after}')
	if after != 'done' {
		return error('script did not continue after alert')
	}
	println('DIALOG_OK backend=${name}')
}

fn main() {
	run() or {
		eprintln('DIALOG_FAIL: ${err}')
		exit(1)
	}
}
