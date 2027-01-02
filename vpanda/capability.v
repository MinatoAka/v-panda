module vpanda

// Capability and route selection: the core of client-side CDP path
// intervention. Every facade method maps to the best route on the
// active backend (native CDP vs evaluate fallback vs unsupported) from
// the backend capability table. The built-in tables below are the
// blueprint's initial declarations — runtime probing against the real
// binary replaces them with observed facts, not version assumptions.

pub enum BackendKind {
	lightpanda
	chromium
	// auto is a launch-time request only (never a Browser.backend
	// value): resolve_auto_backend picks Lightpanda when its binary is
	// present, otherwise Chromium when installed, otherwise Lightpanda
	// (which then downloads the pinned binary or errors clearly).
	auto
}

// Capability is one backend's support matrix: which CDP domains exist
// and whether screenshots are supported.
pub struct Capability {
pub:
	backend    BackendKind
	domains    map[string]bool
	screenshot bool
}

pub fn (c Capability) supports(domain string) bool {
	return c.domains[domain]
}

// apply_probe updates one capability domain from a runtime probe result
// (enable succeeded/failed on the running binary); the source
// capability — including the initial declaration table — is unchanged.
pub fn apply_probe(cap Capability, domain string, ok bool) Capability {
	mut domains := cap.domains.clone()
	domains[domain] = ok
	return Capability{
		backend:    cap.backend
		domains:    domains
		screenshot: cap.screenshot
	}
}

// lightpanda_capability is the blueprint's initial declaration: core
// Page/Runtime available; DOM partial and Input unavailable, so related
// methods fall back to evaluate; best-effort screenshot from an
// approximate layout.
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
			'Fetch':     false
		}
		screenshot: true
	}
}

// chromium_capability: the full comparison backend (used in CI) — all
// major domains available, so native routes are taken.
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
			'Fetch':     true
		}
		screenshot: true
	}
}

// Route is the chosen path for one facade call.
pub enum Route {
	native      // the backend's native CDP domain
	evaluate    // Runtime.evaluate (portable across backends)
	unsupported // the active backend cannot serve this
}

// route_for picks the route of a facade method on a backend capability.
// Blueprint principle: selectors/content are evaluate-first; input uses
// the Input domain when available and falls back to evaluate dispatch.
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
			// Target.createTarget/attachToTarget are browser-level:
			// both backends serve them (proven for Lightpanda via builder).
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
			// Trusted mouse exists only via the Input domain; synthetic
			// JS events do not count as mouse support.
			if cap.supports('Input') {
				return .native
			}
			return .unsupported
		}
		'intercept' {
			if cap.supports('Fetch') {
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
