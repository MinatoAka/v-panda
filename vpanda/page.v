module vpanda

// Page (M1 inti): navigasi dengan tunggu lifecycle (event Page.loadEventFired
// yang disela call_cdp sudah terantre di Browser.events; fallback polling
// document.readyState seperti pola builder), content() dan evaluate_string
// lewat Runtime.evaluate — jalur evaluate-first yang portabel antar-backend.

import json2
import time

pub struct Page {
pub mut:
	browser    &Browser
	session_id string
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

// evaluate_string menjalankan ekspresi dan mengembalikan result.value
// sebagai string (nilai non-string diserialisasi JSON). Exception di
// halaman menjadi error V berpesan exception-nya.
pub fn (mut p Page) evaluate_string(expression string) !string {
	frame := p.evaluate_frame(expression)!
	result := frame.result_value()
	if result is map[string]json2.Any {
		rm := result.clone()
		if 'exceptionDetails' in rm {
			return error('exception saat evaluasi: ${exception_text(any_at(rm, 'exceptionDetails'))}')
		}
		return str_of(any_at(remote_map(frame), 'value'))
	}
	return error('hasil Runtime.evaluate bukan objek result')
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
