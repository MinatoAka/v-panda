// Generates docs/api.md from the doc comments in vpanda/*.v.
// Run from the repo root: v run docs/generate_docs.v
// (on proot machines add -cc clang -d use_bundled_libgc)
// CI fails when the committed docs/api.md differs from the generated
// output, so the reference can never drift from the source.
//
// Every public declaration must be classified below as Stable or
// Low-level (exact signature title as key). An unclassified or stale
// entry makes the generator exit non-zero and name the offender, so
// new API cannot slip in without a conscious tier decision — and a
// signature change forces re-classification review.
import os

struct Entry {
	title     string
	signature string
	comment   string
}

struct FileDocs {
	file    string
	entries []Entry
}

fn strip_suffix(s string, suf string) string {
	if s.ends_with(suf) {
		return s[..s.len - suf.len]
	}
	return s
}

// stable_titles is the promised facade surface: launch options and the
// Browser/Page lifecycle, navigation, evaluate-first extraction, input,
// screenshot, and the backend/capability vocabulary users configure with.
fn stable_titles() map[string]bool {
	return {
		'pub fn backend_from_env() BackendKind':                          true
		'pub fn resolve_auto_backend(requested BackendKind, lightpanda_found bool, chromium_found bool) BackendKind': true
		'pub const helper_protocol_version = 1':                                                                       true
		'pub struct LaunchOptions':                                       true
		'pub struct Browser':                                             true
		'pub fn launch() !&Browser':                                      true
		'pub fn launch_with(opts LaunchOptions) !&Browser':               true
		'pub fn (mut b Browser) new_page() !&Page':                       true
		'pub fn (mut b Browser) close() !':                               true
		'pub struct NetworkEntry':                                        true
		'pub fn (mut b Browser) network_log() []NetworkEntry':            true
		'pub enum BackendKind':                                           true
		'pub struct Capability':                                          true
		'pub fn (c Capability) supports(domain string) bool':             true
		'pub fn lightpanda_capability() Capability':                      true
		'pub fn chromium_capability() Capability':                        true
		'pub struct Page':                                                true
		'pub fn (mut p Page) evaluate_string(expression string) !string': true
		'pub fn (mut p Page) goto(url string) !':                         true
		'pub struct GotoOptions':                                         true
		'pub fn (mut p Page) goto_with(url string, opts GotoOptions) !':  true
		'pub fn (mut p Page) screenshot_options(path string, opts ScreenshotOptions) !int': true
		'pub struct ScreenshotOptions':                                       true
		'pub struct ScreenshotResult':                                        true
		'pub fn (mut p Page) screenshot_labeled(path string, opts ScreenshotOptions) !ScreenshotResult': true
		'pub struct FrameInfo':                                             true
		'pub fn (mut p Page) frames() ![]FrameInfo':                        true
		'pub fn (mut p Page) evaluate_any_in_frame(frame_id string, expression string) !json2.Any': true
		'pub fn (mut p Page) evaluate_string_in_frame(frame_id string, expression string) !string': true
		'pub fn (mut p Page) mouse_down(x f64, y f64, button string) !':    true
		'pub fn (mut p Page) mouse_up(x f64, y f64, button string) !':      true
		'pub fn (mut p Page) mouse_wheel(x f64, y f64, delta_x f64, delta_y f64) !': true
		'pub struct Cookie':                                                true
		'pub fn (mut p Page) cookies() ![]Cookie':                          true
		'pub fn (mut p Page) set_cookie(name string, value string) !':      true
		'pub fn (mut p Page) clear_cookies() !':                            true
		'pub fn (mut p Page) local_storage() !map[string]string':           true
		'pub fn (mut p Page) set_local_storage(key string, value string) !': true
		'pub struct DialogInfo':                                            true
		'pub fn (mut p Page) pending_dialog() !DialogInfo':                 true
		'pub fn (mut p Page) handle_dialog(accept bool) !':                 true
		'pub struct InterceptedRequest':                                    true
		'pub fn (mut p Page) enable_interception(url_pattern string, auto_continue bool) !': true
		'pub fn (mut p Page) disable_interception() !':                     true
		'pub fn (mut p Page) intercepted_requests() []InterceptedRequest':  true
		'pub fn (mut p Page) continue_request(request_id string) !':        true
		'pub fn (mut p Page) abort_request(request_id string) !':           true
		'pub fn (mut p Page) set_file_input(selector string, paths []string) !': true
		'pub fn (mut p Page) reload() !':                                   true
		'pub fn (mut p Page) go_back() !':                                  true
		'pub fn (mut p Page) go_forward() !':                               true
		'pub fn (mut p Page) emulate_viewport(width int, height int, device_scale_factor f64, mobile bool) !': true
		'pub fn (mut p Page) set_user_agent(ua string) !':                  true
		'pub fn (mut p Page) content() !string':                          true
		'pub fn (mut p Page) text() !string':                             true
		'pub fn (mut p Page) readable_text() !string':                    true
		'pub fn (mut p Page) query_selector(selector string) !string':    true
		'pub fn (mut p Page) query_selector_all(selector string) ![]string': true
		'pub fn (mut p Page) set_content(html string) !':                 true
		'pub fn (mut p Page) click(selector string) !':                   true
		'pub fn (mut p Page) type_text(selector string, text string) !':  true
		'pub fn (mut p Page) screenshot(path string) !int':               true
		'pub fn (mut p Page) wait_for_selector(selector string) !':       true
		'pub fn (mut p Page) evaluate_any(expression string) !json2.Any': true
		'pub fn (mut p Page) wait_for_function(expression string) !':     true
		'pub fn (mut p Page) wait_for_network_idle(quiet_ms int) !':      true
		'pub fn (mut p Page) emulate_color_scheme(scheme string) !':      true
		'pub struct ElementHandle':                                       true
		'pub fn (mut p Page) query_handle(selector string) !&ElementHandle': true
		'pub fn (mut h ElementHandle) click() !':                         true
		'pub fn (mut h ElementHandle) type_text(text string) !':          true
		'pub fn (mut h ElementHandle) text() !string':                    true
		'pub fn (mut p Page) press_key(key string) !':                    true
		'pub fn (mut p Page) mouse_move(x f64, y f64) !':                 true
		'pub fn (mut p Page) mouse_click(x f64, y f64) !':                true
		'pub fn (mut p Page) close() !':                                  true
	}
}

// low_titles is usable but not promised: CDP plumbing (frames, demux,
// pipeline, WebSocket transport) and binary discovery/download internals.
fn low_titles() map[string]bool {
	return {
		'pub const default_binary_name = \'lightpanda\'':                                                              true
		'pub fn resolve_binary(env_value string, path_value string, home string) string':                              true
		'pub const pinned_lightpanda_version = \'1.0.11\'':                                                            true
		'pub struct PinnedAsset':                                                                                      true
		'pub fn sha256_hex(data []u8) string':                                                                         true
		'pub fn pinned_asset_for(arch string) !PinnedAsset':                                                           true
		'pub fn ensure_lightpanda_binary(cache_root string) !string':                                                  true
		'pub fn chromium_binary_found() bool':                                                                       true
		'pub fn (mut b Browser) call_cdp(facade_method string, method string, params json2.Any, session_id string, timeout_ms int) !Frame': true
		'pub fn (mut b Browser) call_raw(method string, params json2.Any, session_id string, timeout_ms int) !Frame':  true
		'pub fn apply_probe(cap Capability, domain string, ok bool) Capability':                                       true
		'pub enum Route':                                                                                              true
		'pub fn route_for(cap Capability, facade_method string) Route':                                                true
		'pub struct CdpRequest':                                                                                       true
		'pub fn (r CdpRequest) to_json() string':                                                                      true
		'pub struct ResponseFrame':                                                                                    true
		'pub struct EventFrame':                                                                                       true
		'pub type Frame = ResponseFrame | EventFrame':                                                                 true
		'pub fn (f Frame) is_response() bool':                                                                         true
		'pub fn (f Frame) session_id() string':                                                                        true
		'pub fn (f Frame) response_id() int':                                                                          true
		'pub fn (f Frame) result_value() json2.Any':                                                                   true
		'pub fn (f Frame) error_message() string':                                                                     true
		'pub fn (f Frame) event_method() string':                                                                      true
		'pub fn (f Frame) event_params() json2.Any':                                                                   true
		'pub fn classify_frame(text string) !Frame':                                                                  true
		'pub struct Demux':                                                                                            true
		'pub fn (d Demux) len() int':                                                                                  true
		'pub fn (mut d Demux) feed(text string) !':                                                                    true
		'pub fn (mut d Demux) take_response(id int) !Frame':                                                           true
		'pub fn (mut d Demux) take_event(session_id string, method string) !Frame':                                    true
		'pub interface Transport':                                                                                     true
		'pub struct MockTransport':                                                                                    true
		'pub fn (mut t MockTransport) send(text string) !':                                                            true
		'pub fn (mut t MockTransport) recv() !string':                                                                 true
		'pub struct Pipeline':                                                                                         true
		'pub fn (p Pipeline) prepare(facade_method string, req CdpRequest) !CdpRequest':                               true
		'pub fn (p Pipeline) finish(facade_method string, req CdpRequest, mut frame Frame) !Frame':                    true
		'pub fn (p Pipeline) call(mut t Transport, facade_method string, req CdpRequest) !Frame':                      true
		'pub struct WsTransport':                                                                                      true
		'pub fn new_ws_transport(url string) !&WsTransport':                                                           true
		'pub fn (mut t WsTransport) send(text string) !':                                                              true
		'pub fn (mut t WsTransport) recv_timeout(timeout_ms int) !string':                                             true
		'pub fn (mut t WsTransport) recv() !string':                                                                  true
		'pub fn (mut t WsTransport) close_ws()':                                                                       true
	}
}

fn parse_file(path string) []Entry {
	lines := (os.read_file(path) or { panic(err) }).split('\n')
	mut entries := []Entry{}
	mut pending := []string{}
	mut i := 0
	for i < lines.len {
		line := lines[i]
		trimmed := line.trim_space()
		if trimmed.starts_with('//') {
			pending << trimmed[2..].trim_space()
			i++
			continue
		}
		if trimmed.starts_with('pub ') {
			mut sig_lines := []string{}
			sig_lines << trimmed
			i++
			is_block := trimmed.contains('pub struct ') || trimmed.contains('pub enum ')
			// `pub const` and `pub type` are single-line declarations.
			is_single := trimmed.starts_with('pub type ') || trimmed.starts_with('pub const ')
			if is_block {
				for i < lines.len && lines[i].trim_space() != '}' {
					sig_lines << lines[i].trim_space()
					i++
				}
				if i < lines.len {
					sig_lines << '}'
					i++
				}
			} else if !is_single {
				for !sig_lines.last().ends_with('{') && i < lines.len {
					sig_lines << lines[i].trim_space()
					i++
				}
			}
			comment := pending.join('\n').trim_space()
			entries << Entry{
				title:     strip_suffix(sig_lines[0], ' {')
				signature: strip_suffix(sig_lines.join('\n'), ' {')
				comment:   comment
			}
			pending = []
			continue
		}
		pending = []
		i++
	}
	return entries
}

fn main() {
	if !os.is_dir('vpanda') {
		eprintln('error: run from the repo root (vpanda/ not found here)')
		exit(1)
	}
	files := ['backend.v', 'browser.v', 'capability.v', 'cdp.v', 'demux.v', 'page.v', 'pipeline.v', 'transport_ws.v']
	stable := stable_titles()
	low := low_titles()
	mut docs := []FileDocs{}
	mut seen := map[string]bool{}
	mut problems := []string{}
	for file in files {
		entries := parse_file('vpanda/${file}')
		for e in entries {
			seen[e.title] = true
			in_stable := e.title in stable
			in_low := e.title in low
			if in_stable && in_low {
				problems << 'classified in BOTH tiers: ${e.title}'
			} else if !in_stable && !in_low {
				problems << 'unclassified public declaration in vpanda/${file}: ${e.title} — add it to stable_titles() or low_titles() in docs/generate_docs.v'
			}
		}
		docs << FileDocs{
			file:    file
			entries: entries
		}
	}
	for title in stable.keys() {
		if title !in seen {
			problems << 'stale Stable classification (not found in sources): ${title}'
		}
	}
	for title in low.keys() {
		if title !in seen {
			problems << 'stale Low-level classification (not found in sources): ${title}'
		}
	}
	if problems.len > 0 {
		for p in problems {
			eprintln('error: ${p}')
		}
		exit(1)
	}

	mut out := []string{}
	out << '# v-panda API reference'
	out << ''
	out << '> Generated by `v run docs/generate_docs.v` from the doc comments'
	out << '> in `vpanda/*.v`. Do not edit manually — CI verifies this file is'
	out << '> in sync with the sources. Canonical docs: `v doc ./vpanda`.'
	out << ''
	out << 'Consumers import the package as `vpanda` (see `examples/`).'
	out << 'The browser engine is Lightpanda, an external AGPL-3.0 process;'
	out << 'this library is only its V client wrapper.'
	out << ''
	out << '## API stability tiers'
	out << ''
	out << 'The **public surface** of v-panda is the Puppeteer-style facade:'
	out << '`launch`/`launch_with` and `LaunchOptions`, `Browser` lifecycle'
	out << '(`new_page`, `close`), `Page` operations (navigation, content and'
	out << 'text extraction, selectors, waiting, input, screenshot), and the'
	out << 'backend/capability vocabulary (`BackendKind`, `Capability`, the'
	out << 'per-backend capability constructors).'
	out << ''
	out << '- **Stable API** — the surface above. Breaking changes land only'
	out << '  in major releases once v-panda reaches 1.0; before 1.0 they'
	out << '  still happen, but are called out as breaking in the CHANGELOG.'
	out << '- **Low-level API** — CDP plumbing (frames, demux, pipeline,'
	out << '  WebSocket transport) and binary discovery/download internals.'
	out << '  Usable, but may change at any time.'
	out << ''
	out << 'The generator fails CI when a public declaration is not'
	out << 'classified, so new API always gets a conscious tier.'
	out << ''
	for tier in ['stable', 'low'] {
		if tier == 'stable' {
			out << '## Stable API'
		} else {
			out << '## Low-level API'
		}
		out << ''
		for fd in docs {
			mut tier_entries := []Entry{}
			for e in fd.entries {
				if tier == 'stable' && e.title in stable {
					tier_entries << e
				}
				if tier == 'low' && e.title in low {
					tier_entries << e
				}
			}
			if tier_entries.len == 0 {
				continue
			}
			out << '### vpanda/${fd.file}'
			out << ''
			for e in tier_entries {
				out << '#### `${e.title}`'
				out << ''
				if e.comment.len > 0 {
					out << e.comment
					out << ''
				}
				if e.signature.contains('\n') {
					out << '```v'
					out << e.signature
					out << '```'
					out << ''
				}
			}
		}
	}
	out << '## Known limitations'
	out << ''
	out << '- Lightpanda does not paint pages: screenshots from it are not'
	out << '  pixel-accurate like Chrome\'s. For pixel-proof visuals, use a'
	out << '  Chromium backend.'
	out << '- Lightpanda\'s CDP coverage is incomplete (`Input`, `PDF`,'
	out << '  `Emulation`, parts of `DOM`): unsupported methods return a clear'
	out << '  error naming the facade method, backend, and route — never a'
	out << '  fake success.'
	out << '- Synthetic JS events (`isTrusted=false`) cannot be turned into'
	out << '  trusted events by this wrapper; trusted input needs a backend'
	out << '  whose `Input` domain works, or Chromium.'
	out << '- `goto` on heavy pages still depends on the engine\'s HTTP/'
	out << '  network stack; v-panda adds no scheduler or obfuscation handling.'
	out << ''
	os.write_file('docs/api.md', out.join('\n'))!
	println('wrote docs/api.md')
}
