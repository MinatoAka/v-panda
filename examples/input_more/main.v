import json2
import time
import vpanda

const form_html = '<form id="f"><input id="name" name="name" value=""><button id="go" type="submit">Send</button></form><p id="result"></p><script>window.__lastKey="";document.addEventListener("keydown",function(ev){window.__lastKey=ev.key});document.getElementById("f").addEventListener("submit",function(ev){ev.preventDefault();document.getElementById("result").textContent="submitted:"+document.getElementById("name").value})</script>'

fn poll_value(mut p vpanda.Page, expr string, want string, timeout_ms int) bool {
	deadline := time.now().unix_milli() + i64(timeout_ms)
	for time.now().unix_milli() < deadline {
		if v := p.evaluate_string(expr) {
			if v == want {
				return true
			}
		}
		time.sleep(100 * time.millisecond)
	}
	return false
}

fn center_of(p &vpanda.Page, selector string) !(f64, f64) {
	js := "(()=>{const e=document.querySelector(${selector});if(!e)return null;const r=e.getBoundingClientRect();return JSON.stringify({x:r.x+r.width/2,y:r.y+r.height/2})})()"
	raw := p.evaluate_string(js)!
	if raw == '' || raw == 'null' {
		return error('elemen tidak ditemukan: ${selector}')
	}
	decoded := json2.decode[json2.Any](raw, json2.DecoderOptions{})!
	if decoded is map[string]json2.Any {
		m := decoded.clone()
		xv := m['x'] or { json2.null }
		yv := m['y'] or { json2.null }
		x := match xv {
			f64 { xv }
			int { f64(xv) }
			else { 0.0 }
		}
		y := match yv {
			f64 { yv }
			int { f64(yv) }
			else { 0.0 }
		}
		return x, y
	}
	return error('pusat elemen tak terurai')
}

fn run() ! {
	backend := vpanda.backend_from_env()
	mut browser := vpanda.launch_with(vpanda.LaunchOptions{
		backend: backend
	})!
	defer {
		browser.close() or { eprintln('close gagal: ${err}') }
	}
	name := if backend == .chromium { 'chromium' } else { 'lightpanda' }
	println('BACKEND: ${name}')

	mut page := browser.new_page()!
	page.set_content(form_html)!
	page.wait_for_selector('#name')!

	// ElementHandle: ketik lewat pegangan, nilai terbaca dari DOM.
	mut name_handle := page.query_handle('#name')!
	name_handle.type_text('panda')!
	if !poll_value(mut page, "document.querySelector('#name').value", 'panda', 3000) {
		return error('nilai field tidak terbaca dari DOM sesudah handle.type_text')
	}
	println('HANDLE_TYPE_OK')

	mut go_handle := page.query_handle('#go')!
	go_text := go_handle.text()!
	println('GO_TEXT: ${go_text}')
	if !go_text.contains('Send') {
		return error('teks elemen tombol tidak berisi Send')
	}

	// Keyboard: listener halaman merekam tombol terakhir.
	page.press_key('Tab')!
	if !poll_value(mut page, 'window.__lastKey', 'Tab', 3000) {
		return error('keydown Tab tidak terekam halaman')
	}
	println('KEY_TAB_OK')

	// Mouse: Chromium mengklik pusat tombol secara native dan submit
	// terjadi dar sana; Lightpanda menolak dengan error capability yang
	// jelas, lalu submit dilakukan lewat handle.click().
	cx, cy := center_of(page, '"#go"')!
	println('GO_CENTER: ${cx},${cy}')
	if backend == .chromium {
		page.mouse_click(cx, cy)!
	} else {
		mut mouse_err := ''
		page.mouse_click(cx, cy) or { mouse_err = err.msg() }
		if !mouse_err.contains('tidak didukung') {
			return error('mouse_click di lightpanda seharusnya error capability: ${mouse_err}')
		}
		println('MOUSE_UNSUPPORTED_OK: ${mouse_err}')
		go_handle.click()!
	}
	if !poll_value(mut page, "document.querySelector('#result').textContent", 'submitted:panda', 3000) {
		return error('submit tidak terverifikasi dari DOM')
	}
	println('INPUT_MORE_OK backend=${name}')
}

fn main() {
	run() or {
		eprintln('INPUT_MORE_FAIL: ${err}')
		exit(1)
	}
}
