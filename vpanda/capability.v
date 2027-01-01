module vpanda

// Capability dan pemilihan rute: inti intervensi jalur CDP dari sisi klien
// untuk M0. Setiap metode fasad dipetakan ke rute terbaik per backend aktif
// (native CDP vs fallback evaluate vs unsupported) berdasarkan tabel
// capability backend. Tabel bawaan di bawah adalah deklarasi awal dari
// blueprint — probe runtime terhadap binary nyata (M1) yang menggantikannya
// dengan fakta teramati, bukan asumsi versi.

pub enum BackendKind {
	lightpanda
	chromium
}

// Capability adalah matriks dukungan satu backend: domain CDP mana yang
// tersedia dan apakah screenshot didukung.
pub struct Capability {
pub:
	backend   BackendKind
	domains   map[string]bool
	screenshot bool
}

pub fn (c Capability) supports(domain string) bool {
	return c.domains[domain]
}

// apply_probe memperbarui satu domain capability dari hasil probe runtime
// (enable berhasil/gagal pada binary yang sedang berjalan), capability
// asalnya — termasuk tabel deklarasi awal — tidak diubah.
pub fn apply_probe(cap Capability, domain string, ok bool) Capability {
	mut domains := cap.domains.clone()
	domains[domain] = ok
	return Capability{
		backend:    cap.backend
		domains:    domains
		screenshot: cap.screenshot
	}
}

// lightpanda_capability adalah deklarasi awal blueprint: Page/Runtime
// inti tersedia; DOM parsial dan Input tidak tersedia sehingga metode
// terkait jatuh ke evaluate; screenshot best-effort dari layout aproksimasi.
pub fn lightpanda_capability() Capability {
	return Capability{
		backend: .lightpanda
		domains: {
			'Page':      true
			'Runtime':   true
			'DOM':       false
			'Input':     false
			'Network':   false
			'Emulation': false
		}
		screenshot: true
	}
}

// chromium_capability: backend pembanding penuh (di CI) — semua domain
// utama tersedia sehingga rute native yang dipakai.
pub fn chromium_capability() Capability {
	return Capability{
		backend: .chromium
		domains: {
			'Page':      true
			'Runtime':   true
			'DOM':       true
			'Input':     true
			'Network':   true
			'Emulation': true
		}
		screenshot: true
	}
}

// Route adalah jalur terpilih untuk satu panggilan fasad.
pub enum Route {
	native      // domain CDP asli backend
	evaluate    // Runtime.evaluate (portabel antar-backend)
	unsupported // backend aktif tidak bisa melayani
}

// route_for memilih rute metode fasad pada capability backend tertentu.
// Prinsip blueprint: selector/content evaluate-first; input memakai domain
// Input bila tersedia, jatuh ke dispatch event via evaluate bila tidak.
pub fn route_for(cap Capability, facade_method string) Route {
	match facade_method {
		'evaluate', 'query_selector', 'query_selector_all', 'content', 'text', 'wait_for_selector' {
			if cap.supports('Runtime') {
				return .evaluate
			}
			return .unsupported
		}
		'goto', 'navigate', 'page' {
			if cap.supports('Page') {
				return .native
			}
			return .unsupported
		}
		'target' {
			// Target.createTarget/attachToTarget adalah level browser:
			// kedua backend melayaninya (bukti builder untuk Lightpanda).
			return .native
		}
		'click', 'type' {
			if cap.supports('Input') {
				return .native
			}
			if cap.supports('Runtime') {
				return .evaluate
			}
			return .unsupported
		}
		'keyboard' {
			if cap.supports('Input') {
				return .native
			}
			if cap.supports('Runtime') {
				return .evaluate
			}
			return .unsupported
		}
		'mouse' {
			// Mouse tepercaya hanya dari domain Input; event sintetis JS
			// tidak dihitung sebagai dukungan mouse.
			if cap.supports('Input') {
				return .native
			}
			return .unsupported
		}
		'emulate' {
			if cap.supports('Emulation') {
				return .native
			}
			return .unsupported
		}
		'screenshot' {
			if cap.screenshot {
				return .native
			}
			return .unsupported
		}
		else {
			return .unsupported
		}
	}
}
