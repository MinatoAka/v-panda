import os
import vpanda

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
	page.goto('https://example.com')!

	path := os.getenv('VPANDA_SCREENSHOT_PATH')
	mut target := path
	if target == '' {
		target = '/tmp/vpanda-shot.png'
	}
	meta := page.screenshot_labeled(target, vpanda.ScreenshotOptions{}) or {
		println('SCREENSHOT_UNSUPPORTED backend=${name}: ${err}')
		return
	}
	println('SCREENSHOT_META backend=${meta.backend} pixel_accurate=${meta.pixel_accurate} format=${meta.format} size=${meta.width}x${meta.height}')
	if meta.backend != name {
		return error('screenshot backend label mismatch: ${meta.backend} != ${name}')
	}
	want_accurate := backend == .chromium
	if meta.pixel_accurate != want_accurate {
		return error('pixel_accurate label mismatch for backend ${name}')
	}
	data := os.read_bytes(target)!
	is_png := data.len >= 4 && data[0] == 0x89 && data[1] == 0x50 && data[2] == 0x4e && data[3] == 0x47
	println('PNG_MAGIC: ${is_png}')
	if !is_png {
		return error('screenshot file is not PNG (backend ${name})')
	}
	println('SCREENSHOT_OK backend=${name}')

	full_path := '${target}.full.png'
	full_n := page.screenshot_options(full_path, vpanda.ScreenshotOptions{
		full_page: true
	}) or {
		println('SCREENSHOT_FULLPAGE_UNSUPPORTED backend=${name}: ${err}')
		return
	}
	println('SCREENSHOT_FULLPAGE_BYTES: ${full_n} path=${full_path}')
	if full_n <= 0 {
		return error('full-page screenshot returned 0 bytes')
	}
	println('SCREENSHOT_FULLPAGE_OK backend=${name}')

	jpeg_path := '${target}.jpg'
	jpeg_n := page.screenshot_options(jpeg_path, vpanda.ScreenshotOptions{
		format:  'jpeg'
		quality: 80
	}) or {
		println('SCREENSHOT_JPEG_UNSUPPORTED_OK backend=${name}: ${err}')
		return
	}
	println('JPEG_BYTES: ${jpeg_n} path=${jpeg_path}')
	jdata := os.read_bytes(jpeg_path)!
	is_jpeg := jdata.len >= 2 && jdata[0] == 0xff && jdata[1] == 0xd8
	println('JPEG_MAGIC: ${is_jpeg}')
	if !is_jpeg {
		return error('jpeg capture is not JPEG')
	}
	println('SCREENSHOT_JPEG_OK backend=${name}')
}

fn main() {
	run() or {
		eprintln('SCREENSHOT_FAIL: ${err}')
		exit(1)
	}
}
