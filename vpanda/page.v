module vpanda

// Page (M1 inti): navigasi dengan tunggu lifecycle (event Page.loadEventFired
// yang disela call_cdp sudah terantre di Browser.events; fallback polling
// document.readyState seperti pola builder), content() dan evaluate_string
// lewat Runtime.evaluate — jalur evaluate-first yang portabel antar-backend.

import encoding.base64
import json2
import os
import time

pub struct Page {
pub mut:
	browser    &Browser
	session_id string
	target_id  string // diisi untuk backend Lightpanda (close per halaman)
}

// ElementHandle adalah pegangan ke elemen pertama yang cocok dengan
// selektor, di halaman tertentu. Disimpan sebagai selektor (bukan node
// id CDP) supaya portabel antar-backend: tiap operasi me-query ulang
// elemennya lewat jalur evaluate/Input yang berlaku saat itu.
pub struct ElementHandle {
pub mut:
	page     &Page
	selector string
}

fn (mut p Page) evaluate_frame(expression string) !Frame {
	mut b := p.browser
	params := json2.Any(map[string]json2.Any{
		'expression':    expression
		'returnByValue': true
		'awaitPromise':  true
	})
	return b.call_cdp('evaluate', 'Runtime.evaluate', params, p.session_id, b.call_timeout_ms)
}

// remote_map mengambil RemoteObject dari respons Runtime.evaluate:
// bentuk CDP-nya bersarang dua lapis (result.result), beda dengan
// panggilan domain biasa yang result-nya satu lapis.
fn remote_map(frame Frame) map[string]json2.Any {
	result := frame.result_value()
	if result is map[string]json2.Any {
		rm := result.clone()
		inner := any_at(rm, 'result')
		if inner is map[string]json2.Any {
			return inner.clone()
		}
	}
	return map[string]json2.Any{}
}

fn remote_str(frame Frame, key string) string {
	return str_of(any_at(remote_map(frame), key))
}

// evaluate_result_map menjalankan ekspresi dan mengembalikan RemoteObject
// hasilnya; exception di halaman menjadi error V berpesan exception-nya.
fn (mut p Page) evaluate_result_map(expression string) !map[string]json2.Any {
	frame := p.evaluate_frame(expression)!
	result := frame.result_value()
	if result is map[string]json2.Any {
		rm := result.clone()
		if 'exceptionDetails' in rm {
			return error('exception saat evaluasi: ${exception_text(any_at(rm, 'exceptionDetails'))}')
		}
		return remote_map(frame)
	}
	return error('hasil Runtime.evaluate bukan objek result')
}

// evaluate_any menjalankan ekspresi dan mengembalikan result.value
// sebagai json2.Any apa adanya (string/number/bool/array/objek) —
// fondasi untuk konsumen yang butuh nilai terstruktur, bukan teks.
pub fn (mut p Page) evaluate_any(expression string) !json2.Any {
	m := p.evaluate_result_map(expression)!
	return any_at(m, 'value')
}

// evaluate_string menjalankan ekspresi dan mengembalikan result.value
// sebagai string (nilai non-string diserialisasi JSON).
pub fn (mut p Page) evaluate_string(expression string) !string {
	m := p.evaluate_result_map(expression)!
	return str_of(any_at(m, 'value'))
}

fn exception_text(details json2.Any) string {
	if details is map[string]json2.Any {
		dm := details.clone()
		ex := any_at(dm, 'exception')
		if ex is map[string]json2.Any {
			em := ex.clone()
			desc := str_of(any_at(em, 'description'))
			if desc != '' && desc != 'null' {
				return first_line(desc, 300)
			}
		}
		text := str_of(any_at(dm, 'text'))
		if text != '' && text != 'null' {
			return first_line(text, 300)
		}
	}
	return 'exceptionDetails tanpa teks'
}

fn first_line(s string, max_len int) string {
	line := s.split_into_lines()[0]
	if line.len > max_len {
		return line[..max_len]
	}
	return line
}

// goto menavigasi dan menunggu lifecycle selesai: event load bila datang,
// selain itu document.readyState complete/interactive — sampai timeout.
pub fn (mut p Page) goto(url string) ! {
	mut b := p.browser
	timeout := b.call_timeout_ms

	// Buang event load basi dari halaman awal (about:blank ikut menembak
	// Page.loadEventFired dan terantre di Browser.events) — tanpa ini
	// goto pulang sebelum navigasi nyata selesai.
	for _ in 0 .. 16 {
		if ev := b.events.take_event(p.session_id, 'Page.loadEventFired') {
			assert ev.event_method() == 'Page.loadEventFired'
		} else {
			break
		}
	}

	nav := b.call_cdp('navigate', 'Page.navigate', json2.Any(map[string]json2.Any{
		'url': url,
	}), p.session_id, timeout)!
	et := result_str(nav, 'errorText')
	if et != '' && et != 'null' {
		return error('navigasi gagal: ${et}')
	}

	deadline := time.now().unix_milli() + i64(timeout)
	for time.now().unix_milli() < deadline {
		if p.load_done(url) {
			return
		}
		time.sleep(100 * time.millisecond)
	}
	return error('halaman tidak selesai dimuat dalam ${timeout}ms: ${url}')
}

// load_done: event load segar sesudah drain, atau fallback readyState
// 'complete' yang dokumennya sudah dokumen tujuan (location.href cocok) —
// readyState halaman lama tidak dihitung selesai.
fn (mut p Page) load_done(url string) bool {
	mut b := p.browser
	if ev := b.events.take_event(p.session_id, 'Page.loadEventFired') {
		assert ev.event_method() == 'Page.loadEventFired'
		return true
	}
	f := p.evaluate_frame('document.readyState') or { return false }
	if remote_str(f, 'value') != 'complete' {
		return false
	}
	fh := p.evaluate_frame('location.href') or { return false }
	return remote_str(fh, 'value') == url
}

// content mengembalikan HTML halaman saat ini (DOM serialisasi via evaluate).
pub fn (mut p Page) content() !string {
	return p.evaluate_string('document.documentElement.outerHTML')
}

// js_string mengutip string sebagai literal JS yang aman (JSON encoding
// dipakai apa adanya — untuk selektor dan ekspresi buatan wrapper).
fn js_string(s string) string {
	return json2.encode(s, json2.EncoderOptions{})
}

// text mengembalikan teks halaman: textContent dari clone body tanpa
// script/style/noscript, di-trim. Layout-free (bukan innerText) karena
// engine tidak me-paint — teks yang dibaca mesin adalah jalur utama.
pub fn (mut p Page) text() !string {
	s := p.evaluate_string("(()=>{const b=document.body;if(!b)return'';const c=b.cloneNode(true);c.querySelectorAll('script,style,noscript').forEach(e=>e.remove());return c.textContent||''})()")!
	return s.trim_space()
}

// query_selector mengembalikan outerHTML elemen pertama yang cocok,
// atau '' bila tidak ada. Jalur evaluate menggantikan domain DOM parsial.
pub fn (mut p Page) query_selector(selector string) !string {
	expr := "(()=>{const e=document.querySelector(${js_string(selector)});return e?e.outerHTML:''})()"
	return p.evaluate_string(expr)
}

// query_selector_all mengembalikan outerHTML semua elemen yang cocok.
pub fn (mut p Page) query_selector_all(selector string) ![]string {
	expr := "Array.from(document.querySelectorAll(${js_string(selector)})).map(e=>e.outerHTML)"
	m := p.evaluate_result_map(expr)!
	v := any_at(m, 'value')
	mut out := []string{}
	if v is []json2.Any {
		for item in v {
			out << str_of(item)
		}
	}
	return out
}

fn float_of(v json2.Any) f64 {
	return match v {
		f64 { v }
		int { f64(v) }
		i64 { f64(v) }
		else { 0.0 }
	}
}

// query_handle mengembalikan ElementHandle untuk selektor ini setelah
// memverifikasi elemennya ada saat ini; selektor tak cocok = error jelas.
pub fn (mut p Page) query_handle(selector string) !&ElementHandle {
	exists := p.evaluate_string("!!document.querySelector(${js_string(selector)})")!
	if exists != 'true' {
		return error('elemen tidak ditemukan untuk query_handle: ${selector}')
	}
	return &ElementHandle{
		page:     p
		selector: selector
	}
}

// click pada elemen pegangan ini (rute mengikuti capability halaman).
pub fn (mut h ElementHandle) click() ! {
	mut p := h.page
	p.click(h.selector)!
}

// type_text mengisi elemen pegangan ini (rute mengikuti capability).
pub fn (mut h ElementHandle) type_text(text string) ! {
	mut p := h.page
	p.type_text(h.selector, text)!
}

// text mengembalikan textContent elemen pegangan ini, dipangkas.
// Elemen yang sudah hilang dari DOM menghasilkan error jelas.
pub fn (mut h ElementHandle) text() !string {
	mut p := h.page
	s := p.evaluate_string("(()=>{const e=document.querySelector(${js_string(h.selector)});return e?(e.textContent||''):null})()")!
	if s == 'null' {
		return error('elemen tidak ditemukan untuk text: ${h.selector}')
	}
	return s.trim_space()
}

fn key_code(key string) int {
	return match key {
		'Backspace' { 8 }
		'Tab' { 9 }
		'Enter' { 13 }
		'Escape' { 27 }
		' ' { 32 }
		'ArrowLeft' { 37 }
		'ArrowUp' { 38 }
		'ArrowRight' { 39 }
		'ArrowDown' { 40 }
		'Delete' { 46 }
		else {
			if key.len == 1 {
				return int(key[0])
			}
			return 0
		}
	}
}

// press_key menekan satu tombol (keydown+keyup): Input.dispatchKeyEvent
// bila didukung, selain itu KeyboardEvent sintetis ke elemen aktif.
pub fn (mut p Page) press_key(key string) ! {
	mut b := p.browser
	route := route_for(b.pipeline.capability, 'keyboard')
	if route == .unsupported {
		return error('keyboard tidak didukung backend ${b.pipeline.backend_name} (capability)')
	}
	if route == .native {
		for typ in ['keyDown', 'keyUp'] {
			b.call_cdp('keyboard', 'Input.dispatchKeyEvent', json2.Any(map[string]json2.Any{
				'type':                typ
				'key':                 key
				'windowsVirtualKeyCode': key_code(key)
			}), p.session_id, b.call_timeout_ms)!
		}
		return
	}
	js := "(()=>{const t=document.activeElement||document.body;if(!t)return false;t.dispatchEvent(new KeyboardEvent('keydown',{key:${js_string(key)},bubbles:true}));t.dispatchEvent(new KeyboardEvent('keyup',{key:${js_string(key)},bubbles:true}));return true})()"
	ok := p.evaluate_string(js)!
	if ok != 'true' {
		return error('press_key gagal: tidak ada elemen aktif')
	}
}

// mouse_move menggerakkan pointer mouse tepercaya ke koordinat halaman.
// Hanya backend dengan domain Input; selain itu error capability jelas.
pub fn (mut p Page) mouse_move(x f64, y f64) ! {
	mut b := p.browser
	if route_for(b.pipeline.capability, 'mouse') != .native {
		return error('mouse tidak didukung backend ${b.pipeline.backend_name} (capability)')
	}
	b.call_cdp('mouse', 'Input.dispatchMouseEvent', json2.Any(map[string]json2.Any{
		'type': 'mouseMoved'
		'x':    x
		'y':    y
	}), p.session_id, b.call_timeout_ms)!
}

// mouse_click mengklik kiri di koordinat halaman: move + press + release
// lewat domain Input (event tepercaya). Backend tanpa Input = error jelas.
pub fn (mut p Page) mouse_click(x f64, y f64) ! {
	mut b := p.browser
	if route_for(b.pipeline.capability, 'mouse') != .native {
		return error('mouse tidak didukung backend ${b.pipeline.backend_name} (capability)')
	}
	p.mouse_move(x, y)!
	b.call_cdp('mouse', 'Input.dispatchMouseEvent', json2.Any(map[string]json2.Any{
		'type':       'mousePressed'
		'x':          x
		'y':          y
		'button':     'left'
		'clickCount': 1
	}), p.session_id, b.call_timeout_ms)!
	b.call_cdp('mouse', 'Input.dispatchMouseEvent', json2.Any(map[string]json2.Any{
		'type':       'mouseReleased'
		'x':          x
		'y':          y
		'button':     'left'
		'clickCount': 1
	}), p.session_id, b.call_timeout_ms)!
}

// set_content mengganti dokumen halaman dengan HTML yang diberikan
// (document.open/write/close via evaluate) — primitif untuk halaman
// lokal/contoh tanpa dependensi jaringan.
pub fn (mut p Page) set_content(html string) ! {
	p.evaluate_string('document.open();document.write(${js_string(html)});document.close()')!
}

// element_center_js adalah ekspresi JS pusat bounding-box elemen (JSON).
fn element_center_js(selector string) string {
	return "(()=>{const e=document.querySelector(${js_string(selector)});if(!e)return null;const r=e.getBoundingClientRect();return JSON.stringify({x:r.x+r.width/2,y:r.y+r.height/2})})()"
}

// click mengklik elemen pertama yang cocok. Rute mengikuti capability:
// domain Input yang mendukung memakai event mouse CDP tepercaya pada
// pusat elemen; selain itu dispatch click via evaluate. Elemen absen
// adalah error jelas, bukan klik kosong.
pub fn (mut p Page) click(selector string) ! {
	mut b := p.browser
	route := route_for(b.pipeline.capability, 'click')
	if route == .unsupported {
		return error('click tidak didukung backend ${b.pipeline.backend_name} (capability)')
	}
	if route == .native {
		raw := p.evaluate_string(element_center_js(selector))!
		if raw == '' || raw == 'null' {
			return error('elemen tidak ditemukan untuk click: ${selector}')
		}
		decoded := json2.decode[json2.Any](raw, json2.DecoderOptions{})!
		if decoded is map[string]json2.Any {
			cm := decoded.clone()
			cx := float_of(any_at(cm, 'x'))
			cy := float_of(any_at(cm, 'y'))
			b.call_cdp('click', 'Input.dispatchMouseEvent', json2.Any(map[string]json2.Any{
				'type': 'mouseMoved'
				'x':    cx
				'y':    cy
			}), p.session_id, b.call_timeout_ms)!
			b.call_cdp('click', 'Input.dispatchMouseEvent', json2.Any(map[string]json2.Any{
				'type':       'mousePressed'
				'x':          cx
				'y':          cy
				'button':     'left'
				'clickCount': 1
			}), p.session_id, b.call_timeout_ms)!
			b.call_cdp('click', 'Input.dispatchMouseEvent', json2.Any(map[string]json2.Any{
				'type':       'mouseReleased'
				'x':          cx
				'y':          cy
				'button':     'left'
				'clickCount': 1
			}), p.session_id, b.call_timeout_ms)!
			return
		}
		return error('elemen tidak ditemukan untuk click: ${selector}')
	}
	ok := p.evaluate_string("(()=>{const e=document.querySelector(${js_string(selector)});if(!e)return false;e.click();return true})()")!
	if ok != 'true' {
		return error('elemen tidak ditemukan untuk click: ${selector}')
	}
}

// type_text mengisi nilai field input/textarea yang cocok dengan text:
// fokus, lalu Input.insertText bila backend mendukungnya, selain itu
// native value setter + event input/change via evaluate (menembus
// binding framework yang hanya membaca event). Nilai akhir diverifikasi
// dari DOM — beda dengan hasil berarti error.
pub fn (mut p Page) type_text(selector string, text string) ! {
	mut b := p.browser
	route := route_for(b.pipeline.capability, 'type')
	if route == .unsupported {
		return error('type tidak didukung backend ${b.pipeline.backend_name} (capability)')
	}
	if route == .native {
		focused := p.evaluate_string("(()=>{const e=document.querySelector(${js_string(selector)});if(!e)return false;e.focus();return true})()")!
		if focused != 'true' {
			return error('elemen tidak ditemukan untuk type: ${selector}')
		}
		b.call_cdp('type', 'Input.insertText', json2.Any(map[string]json2.Any{
			'text': text,
		}), p.session_id, b.call_timeout_ms)!
		return
	}
	js := "(()=>{const e=document.querySelector(${js_string(selector)});if(!e)return false;e.focus();const proto=e.tagName==='TEXTAREA'?HTMLTextAreaElement.prototype:HTMLInputElement.prototype;const setter=Object.getOwnPropertyDescriptor(proto,'value').set;setter.call(e,${js_string(text)});e.dispatchEvent(new Event('input',{bubbles:true}));e.dispatchEvent(new Event('change',{bubbles:true}));return e.value===${js_string(text)}})()"
	ok := p.evaluate_string(js)!
	if ok != 'true' {
		return error('type gagal terverifikasi dari DOM untuk: ${selector}')
	}
}

// screenshot meminta tangkapan PNG halaman dan menulisnya ke path;
// mengembalikan jumlah byte. Best-effort: backend yang menolak
// Page.captureScreenshot menghasilkan error jelas berkonteks backend —
// di Lightpanda hasilnya bukan render pixel-accurate (engine tidak
// me-paint), di Chromium tangkapan layarnya nyata.
pub fn (mut p Page) screenshot(path string) !int {
	mut b := p.browser
	frame := b.call_cdp('screenshot', 'Page.captureScreenshot', json2.Any(map[string]json2.Any{
		'format': 'png',
	}), p.session_id, b.call_timeout_ms)!
	data_b64 := result_str(frame, 'data')
	if data_b64 == '' || data_b64 == 'null' {
		return error('screenshot: backend ${b.pipeline.backend_name} tidak mengembalikan data')
	}
	bytes := base64.decode(data_b64)
	os.write_bytes(path, bytes)!
	return bytes.len
}

// wait_for_function menunggu ekspresi JS bernilai truthy: polling
// evaluate sampai timeout (pola page.waitForFunction Puppeteer).
pub fn (mut p Page) wait_for_function(expression string) ! {
	timeout := p.browser.call_timeout_ms
	deadline := time.now().unix_milli() + i64(timeout)
	for time.now().unix_milli() < deadline {
		if f := p.evaluate_frame(expression) {
			v := any_at(remote_map(f), 'value')
			truthy := match v {
				bool { v }
				string { v.len > 0 }
				else { true }
			}
			if truthy {
				return
			}
		}
		time.sleep(100 * time.millisecond)
	}
	return error('timeout menunggu fungsi ${expression} setelah ${timeout}ms')
}

// wait_for_network_idle menunggu jaringan tenang: memompa event masuk,
// melacak request yang masih menggantung (Network domain), dan pulang
// setelah quiet_ms tanpa request aktif. Timeout = error berkonteks
// jumlah request yang masih menggantung.
pub fn (mut p Page) wait_for_network_idle(quiet_ms int) ! {
	mut b := p.browser
	timeout := b.call_timeout_ms
	deadline := time.now().unix_milli() + i64(timeout)
	mut quiet_since := i64(0)
	for time.now().unix_milli() < deadline {
		b.pump_events(50)
		b.process_network_events()
		now := time.now().unix_milli()
		if b.inflight.len == 0 {
			if quiet_since == 0 {
				quiet_since = now
			}
			if now - quiet_since >= i64(quiet_ms) {
				return
			}
		} else {
			quiet_since = 0
		}
		time.sleep(20 * time.millisecond)
	}
	b.process_network_events()
	mut urls := []string{}
	for _, e in b.net_pending {
		urls << e.url
	}
	return error('timeout network idle setelah ${timeout}ms (${b.inflight.len} request masih menggantung: ${urls.join(', ')})')
}

// close menutup halaman ini saja (Target.closeTarget untuk Lightpanda).
// Backend Chromium memakai koneksi page-scoped: menutup halaman berarti
// menutup browser — error jelas, pakai browser.close().
pub fn (mut p Page) close() ! {
	mut b := p.browser
	if b.backend == .chromium {
		return error('page.close belum didukung backend chromium (koneksi page-scoped); pakai browser.close()')
	}
	if p.target_id == '' {
		return
	}
	target := p.target_id
	b.call_cdp('target', 'Target.closeTarget', json2.Any(map[string]json2.Any{
		'targetId': target,
	}), '', 5000)!
	mut kept := []string{}
	for t in b.targets {
		if t != target {
			kept << t
		}
	}
	b.targets = kept
	p.target_id = ''
}

// emulate_color_scheme menetapkan skema warna teremulasi
// (Emulation.setEmulatedMedia prefers-color-scheme). Backend tanpa
// domain Emulation menghasilkan error capability yang jelas.
pub fn (mut p Page) emulate_color_scheme(scheme string) ! {
	if scheme != 'light' && scheme != 'dark' && scheme != 'no-preference' {
		return error('skema warna tidak valid: ${scheme} (pakai light|dark|no-preference)')
	}
	mut b := p.browser
	mut feature := map[string]json2.Any{}
	feature['name'] = 'prefers-color-scheme'
	feature['value'] = scheme
	mut features := []json2.Any{}
	features << json2.Any(feature)
	params := json2.Any(map[string]json2.Any{
		'features': features
	})
	b.call_cdp('emulate', 'Emulation.setEmulatedMedia', params, p.session_id, b.call_timeout_ms)!
}

// wait_for_selector menunggu elemen muncul: polling evaluate `querySelector`
// sampai timeout — dirakit dari pola yang tersedia di semua backend,
// bukan bergantung pada satu domain event.
pub fn (mut p Page) wait_for_selector(selector string) ! {
	timeout := p.browser.call_timeout_ms
	expr := '!!document.querySelector(${js_string(selector)})'
	deadline := time.now().unix_milli() + i64(timeout)
	for time.now().unix_milli() < deadline {
		if f := p.evaluate_frame(expr) {
			if remote_str(f, 'value') == 'true' {
				return
			}
		}
		time.sleep(100 * time.millisecond)
	}
	return error('timeout menunggu selector ${selector} setelah ${timeout}ms')
}
