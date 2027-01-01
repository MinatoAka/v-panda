import time
import vpanda

const page_html = '<p id="m">main</p><iframe srcdoc="<p id=\'x\'>inside</p>"></iframe>'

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
	page.set_content(page_html)!
	page.wait_for_selector('#m')!

	mut list := page.frames() or {
		if backend == .chromium {
			return error(err.msg())
		}
		println('FRAMES_UNSUPPORTED_OK backend=${name}: ${err}')
		return
	}
	mut child_id := ''
	for _ in 0 .. 20 {
		for f in list {
			if f.parent_id != '' {
				child_id = f.id
				break
			}
		}
		if child_id != '' {
			break
		}
		time.sleep(100 * time.millisecond)
		list = page.frames()!
	}
	if child_id == '' {
		if backend == .chromium {
			return error('no child frame found')
		}
		println('FRAMES_UNSUPPORTED_OK backend=${name}: no child frame')
		return
	}
	println('FRAME_COUNT: ${list.len} child=${child_id}')
	inside := page.evaluate_string_in_frame(child_id, "document.querySelector('#x').textContent")!
	println('INSIDE_TEXT: ${inside}')
	if inside != 'inside' {
		return error('frame text mismatch: ${inside}')
	}
	println('FRAMES_OK backend=${name}')
}

fn main() {
	run() or {
		eprintln('FRAMES_FAIL: ${err}')
		exit(1)
	}
}
