module vpanda

// Browser (M1): spawn Lightpanda on-demand, hubungkan WS browser-level,
// buat target flatten, dan matikan proses secara deterministik di close().
// Pola spawn/poll/target mengikuti jalur CDP builder yang sudah terbukti
// terhadap binary yang sama (serve --host/--port/--log-level error,
// /json/version, teletry dimatikan).

import json2
import net
import net.http
import os
import time

pub struct LaunchOptions {
pub:
	binary           string
	port             int
	timeout_ms       int = 30000
	launch_timeout_ms int = 10000
}

pub struct Browser {
pub mut:
	transport   &WsTransport
	pipeline    Pipeline
	process     &os.Process
	binary      string
	port        int
	target_id   string // target terakhir dari new_page (cakupan M1: satu halaman)
	next_id     int
	call_timeout_ms int = 30000
	events      Demux // event yang disela saat menunggu respons, untuk wait_* M1/M2
	notes       []string
}

fn free_port() !int {
	mut l := net.listen_tcp(.ip, '127.0.0.1:0')!
	addr := l.addr()!
	port := int(addr.port()!)
	l.close()!
	return port
}

fn version_ws_url(body string) string {
	decoded := json2.decode[json2.Any](body, json2.DecoderOptions{}) or { return '' }
	if decoded is map[string]json2.Any {
		m := decoded.clone()
		return str_of(any_at(m, 'webSocketDebuggerUrl'))
	}
	return ''
}

// kill_process mematikan proses secara deterministik: SIGTERM, tunggu
// sebentar, SIGKILL bila masih hidup, lalu reap. Gagal total = error.
fn kill_process(mut p &os.Process) ! {
	if p.is_alive() {
		p.signal_term()
	}
	deadline := time.now().unix_milli() + 2000
	for p.is_alive() && time.now().unix_milli() < deadline {
		time.sleep(50 * time.millisecond)
	}
	if p.is_alive() {
		p.signal_kill()
	}
	p.wait()
	if p.is_alive() {
		return error('proses browser masih hidup sesudah SIGTERM+SIGKILL')
	}
}

// launch men-spawn Lightpanda dan menghubungkan transport CDP-nya.
pub fn launch() !&Browser {
	return launch_with(LaunchOptions{})
}

pub fn launch_with(opts LaunchOptions) !&Browser {
	mut binary := opts.binary
	if binary == '' {
		found := os.find_abs_path_of_executable('lightpanda') or { '' }
		binary = resolve_binary(os.getenv('VPANDA_BINARY'), found, os.home_dir())
	}
	if !os.exists(binary) {
		return error('binary lightpanda tidak ditemukan: ${binary} (set VPANDA_BINARY, PATH, atau ~/.local/bin/lightpanda)')
	}
	mut port := opts.port
	if port == 0 {
		port = free_port()!
	}

	mut proc := os.new_process(binary)
	proc.set_args([
		'serve',
		'--host', '127.0.0.1',
		'--port', '${port}',
		'--log-level', 'error',
	])
	proc.set_environment({
		'PATH':                        os.getenv('PATH')
		'HOME':                        os.home_dir()
		'LIGHTPANDA_DISABLE_TELEMETRY': 'true'
	})
	proc.run()

	// Poll /json/version sampai endpoint debugging siap.
	mut ws_url := ''
	deadline := time.now().unix_milli() + i64(opts.launch_timeout_ms)
	for time.now().unix_milli() < deadline {
		if !proc.is_alive() {
			return error('proses lightpanda (${binary}) keluar sebelum endpoint CDP siap')
		}
		if r := http.get('http://127.0.0.1:${port}/json/version') {
			ws_url = version_ws_url(r.body)
			if ws_url != '' {
				break
			}
		}
		time.sleep(200 * time.millisecond)
	}
	if ws_url == '' {
		kill_process(mut proc) or {}
		return error('endpoint debugging http://127.0.0.1:${port}/json/version tidak merespons dalam ${opts.launch_timeout_ms}ms')
	}

	mut transport := new_ws_transport(ws_url) or {
		kill_process(mut proc) or {}
		return error('koneksi WebSocket CDP gagal: ${err}')
	}

	return &Browser{
		transport:       transport
		pipeline:        Pipeline{
			capability:   lightpanda_capability()
			backend_name: 'lightpanda'
		}
		process:         proc
		binary:          binary
		port:            port
		call_timeout_ms: opts.timeout_ms
	}
}

// result_str membaca field string dari result respons CDP ('' bila absen).
fn result_str(frame Frame, key string) string {
	result := frame.result_value()
	if result is map[string]json2.Any {
		m := result.clone()
		return str_of(any_at(m, key))
	}
	return ''
}

// call_cdp mengirim satu request dan menunggu respons ber-id yang sama;
// event yang menyela disimpan ke antrean events untuk wait_* berikutnya.
pub fn (mut b Browser) call_cdp(facade_method string, method string, params json2.Any, session_id string, timeout_ms int) !Frame {
	b.next_id++
	req := CdpRequest{
		id:         b.next_id
		method:     method
		params:     params
		session_id: session_id
	}
	prepared := b.pipeline.prepare(facade_method, req)!
	b.transport.send(prepared.to_json())!
	deadline := time.now().unix_milli() + i64(timeout_ms)
	for time.now().unix_milli() < deadline {
		remaining := int(deadline - time.now().unix_milli())
		if remaining <= 0 {
			break
		}
		raw := b.transport.recv_timeout(remaining) or {
			return error('timeout menunggu respons CDP ${method} setelah ${timeout_ms}ms di backend ${b.pipeline.backend_name}')
		}
		mut frame := classify_frame(raw)!
		if frame.is_response() && frame.response_id() == prepared.id {
			return b.pipeline.finish(facade_method, req, mut frame)!
		}
		b.events.pending << frame
	}
	return error('timeout menunggu respons CDP ${method} setelah ${timeout_ms}ms di backend ${b.pipeline.backend_name}')
}

// new_page membuat target baru dan attach flatten; Page.enable wajib,
// Runtime.enable best-effort (kegagalannya dicatat di notes Browser).
pub fn (mut b Browser) new_page() !&Page {
	timeout := b.call_timeout_ms
	created := b.call_cdp('target', 'Target.createTarget', json2.Any(map[string]json2.Any{
		'url': 'about:blank',
	}), '', timeout)!
	target_id := result_str(created, 'targetId')
	if target_id == '' || target_id == 'null' {
		return error('Target.createTarget tidak mengembalikan targetId')
	}
	attached := b.call_cdp('target', 'Target.attachToTarget', json2.Any(map[string]json2.Any{
		'targetId': target_id
		'flatten':  true,
	}), '', timeout)!
	session_id := result_str(attached, 'sessionId')
	if session_id == '' || session_id == 'null' {
		return error('Target.attachToTarget tidak mengembalikan sessionId')
	}
	b.target_id = target_id

	b.call_cdp('page', 'Page.enable', json2.null, session_id, timeout)!
	if f := b.call_cdp('evaluate', 'Runtime.enable', json2.null, session_id, timeout) {
		assert f.is_response()
	} else {
		b.notes << 'Runtime.enable gagal: ${err}'
	}

	return &Page{
		browser:    b
		session_id: session_id
	}
}

// close menutup target, transport, dan proses — semua langkah dicoba
// meski langkah sebelumnya gagal; error pertama dilaporkan di akhir.
pub fn (mut b Browser) close() ! {
	mut first_err := ''
	if b.target_id != '' {
		if f := b.call_cdp('target', 'Target.closeTarget', json2.Any(map[string]json2.Any{
			'targetId': b.target_id,
		}), '', 2000) {
			assert f.is_response()
		} else {
			first_err = 'Target.closeTarget: ${err}'
		}
	}
	if !isnil(b.transport) {
		b.transport.close_ws()
	}
	if !isnil(b.process) {
		kill_process(mut b.process) or {
			if first_err == '' {
				first_err = err.msg()
			}
		}
	}
	if first_err != '' {
		return error(first_err)
	}
	return
}
