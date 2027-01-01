import os
import time
import vpanda

fn rss_kb(pid int) int {
	if pid <= 0 {
		return -1
	}
	content := os.read_file('/proc/${pid}/status') or { return -1 }
	for line in content.split_into_lines() {
		if line.starts_with('VmRSS:') {
			parts := line.fields()
			if parts.len >= 2 {
				return parts[1].int()
			}
		}
	}
	return -1
}

fn run() ! {
	backend := vpanda.backend_from_env()
	name := if backend == .chromium { 'chromium' } else { 'lightpanda' }

	t0 := time.now().unix_milli()
	mut browser := vpanda.launch_with(vpanda.LaunchOptions{
		backend: backend
	})!
	t1 := time.now().unix_milli()
	pid := browser.process.pid
	rss_idle := rss_kb(pid)

	mut page := browser.new_page()!
	t2 := time.now().unix_milli()

	page.goto('https://example.com')!
	t3 := time.now().unix_milli()

	rss_after := rss_kb(pid)

	mut close_err := ''
	browser.close() or { close_err = err.msg() }
	proc_gone := !os.exists('/proc/${pid}')

	println('MEASURE backend=${name} pid=${pid}')
	println('LAUNCH_MS: ${t1 - t0}')
	println('NEWPAGE_MS: ${t2 - t1}')
	println('GOTO_MS: ${t3 - t2}')
	println('RSS_IDLE_KB: ${rss_idle}')
	println('RSS_AFTER_GOTO_KB: ${rss_after}')
	println('PROC_GONE_AFTER_CLOSE: ${proc_gone}')
	if close_err != '' {
		return error('close failed: ${close_err}')
	}
	println('MEASURE_OK backend=${name}')
}

fn main() {
	run() or {
		eprintln('MEASURE_FAIL: ${err}')
		exit(1)
	}
}
