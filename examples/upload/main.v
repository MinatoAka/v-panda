import os
import time
import vpanda

const page_html = '<input type="file" id="f"><p id="result"></p><script>document.getElementById("f").addEventListener("change",function(){var el=document.getElementById("f");document.getElementById("result").textContent=el.files.length?el.files[0].name:"none"})</script>'

fn run() ! {
	backend := vpanda.backend_from_env()
	mut browser := vpanda.launch_with(vpanda.LaunchOptions{
		backend: backend
	})!
	defer {
		browser.close() or { eprintln('close failed: ${err}') }
	}
	name := if backend == .chromium { 'chromium' } else { 'lightpanda' }

	upload_path := os.temp_dir() + '/vpanda-upload-sample.txt'
	os.write_file(upload_path, 'vpanda upload payload\n')!

	mut page := browser.new_page()!
	page.set_content(page_html)!
	page.wait_for_selector('#f')!

	mut up_err := ''
	page.set_file_input('#f', [upload_path]) or { up_err = err.msg() }
	if up_err != '' {
		if up_err.contains("wasn't found") || up_err.contains('not supported') {
			println('UPLOAD_UNSUPPORTED_OK backend=${name}: ${up_err}')
			return
		}
		return error(up_err)
	}

	deadline := time.now().unix_milli() + 5000
	mut result := ''
	for time.now().unix_milli() < deadline {
		result = page.evaluate_string("document.getElementById('result').textContent")!
		if result == 'vpanda-upload-sample.txt' {
			break
		}
		time.sleep(100 * time.millisecond)
	}
	println('UPLOAD_RESULT: ${result}')
	if result != 'vpanda-upload-sample.txt' {
		return error('file input change did not report the uploaded name')
	}
	println('UPLOAD_OK backend=${name}')
}

fn main() {
	run() or {
		eprintln('UPLOAD_FAIL: ${err}')
		exit(1)
	}
}
