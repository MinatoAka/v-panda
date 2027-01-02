import json2
import vpanda

// Conformance: the same normalized assertions must pass on every
// backend, so consumers never have to guess behavior per engine.
fn run() ! {
	backend := vpanda.backend_from_env()
	mut browser := vpanda.launch_with(vpanda.LaunchOptions{
		backend: backend
	})!
	defer {
		browser.close() or { eprintln('close failed: ${err}') }
	}
	name := if browser.backend == .chromium { 'chromium' } else { 'lightpanda' }
	println('BACKEND_RESOLVED: ${name} protocol=${vpanda.helper_protocol_version}')

	mut page := browser.new_page()!
	page.goto_with('https://example.com', vpanda.GotoOptions{
		wait_until: 'networkidle'
	})!
	page.wait_for_selector('p')!
	page.wait_for_function("document.querySelector('p') !== null")!

	// Typed evaluate round-trips identically on every backend.
	s := page.evaluate_any("'sv'")!
	if s is string {
		if s != 'sv' {
			return error('conform string mismatch: ${s}')
		}
	} else {
		return error('conform string not a string')
	}
	n := page.evaluate_any('1 + 2')!
	mut nval := 0
	if n is int {
		nval = n
	} else if n is f64 {
		nval = int(n)
	}
	if nval != 3 {
		return error('conform number mismatch: ${nval}')
	}
	b := page.evaluate_any('true')!
	if b is bool {
		if !b {
			return error('conform bool mismatch')
		}
	} else {
		return error('conform bool not a bool')
	}
	arr := page.evaluate_any('[1, 2]')!
	if arr is []json2.Any {
		if arr.len != 2 {
			return error('conform array length mismatch: ${arr.len}')
		}
	} else {
		return error('conform array not an array')
	}
	obj := page.evaluate_any('({a: 1})')!
	mut oval := 0
	if obj is map[string]json2.Any {
		om := obj.clone()
		av := om['a'] or { json2.null }
		oval = match av {
			int { av }
			f64 { int(av) }
			else { 0 }
		}
	}
	if oval != 1 {
		return error('conform object field mismatch: ${oval}')
	}

	// Network log entries carry the same key shape on every backend.
	page.wait_for_network_idle(300)!
	log := browser.network_log()
	println('NETWORK_LOG_COUNT: ${log.len}')
	if log.len == 0 {
		return error('conform: empty network log')
	}
	first := log[0]
	if first.url == '' || first.method == '' || first.status == 0 {
		return error('conform: first network entry incomplete')
	}

	// Screenshot metadata lies about nothing: backend label must match
	// the resolved backend and pixel_accurate must match its nature.
	meta := page.screenshot_labeled('/tmp/vpanda-conformance.png', vpanda.ScreenshotOptions{})!
	if meta.backend != name {
		return error('conform: screenshot backend label mismatch')
	}
	want_accurate := browser.backend == .chromium
	if meta.pixel_accurate != want_accurate {
		return error('conform: pixel_accurate mismatch for ${name}')
	}
	if meta.bytes <= 0 || meta.width <= 0 {
		return error('conform: screenshot metadata incomplete')
	}
	println('CONFORMANCE_OK backend=${name} protocol=${vpanda.helper_protocol_version}')
}

fn main() {
	run() or {
		eprintln('CONFORMANCE_FAIL: ${err}')
		exit(1)
	}
}
