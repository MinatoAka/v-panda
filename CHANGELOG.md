# Changelog

All notable changes to v-panda are recorded here. Versions follow the
blueprint milestones. Status: a young project on top of pre-1.0 V —
since 1.0.0 the Stable API is frozen by semantic versioning; Low-level
API may change at any time. The API reference in `docs/api.md` is
generated from source doc comments (`v run docs/generate_docs.v`) and
CI fails when it drifts.

## [Unreleased]

- Documentation system: generated `docs/api.md` with mandatory
  Stable/Low-level classification of every public declaration
  (`docs/generate_docs.v`, verified in sync by CI), this structured
  changelog, and a pull-request template. README condensed.
- Wording precision: the headline no longer presents this repository
  as “headless browser automation” by itself — the headless browser is
  Lightpanda (external process); this repo is its V client wrapper.
  Logo (transparent SVG panda head) and badges added to the README.
- README: installation instructions (VPM install, consumer import path
  `v_panda.vpanda` verified with an external test program, engine
  binary discovery order + pinned auto-download, optional manual
  binary install, Chromium note).
- Upper layer: typed `evaluate_any` values, `wait_for_function`,
  network-idle waiting with a network log (`NetworkEntry`), multi-page
  sessions on Lightpanda (`Page.close`; Chromium reports a clear
  unsupported error), and a stdio JSON helper (`helper/`) so non-V
  agent tools can consume the library without writing a CDP wrapper.
- Fix: default launch timeout raised 10 s → 30 s (a loaded Chromium
  occasionally exceeds 10 s to expose `/json/list` in CI).
- Measured on the development phone (Termux/arm64, `examples/measure`):
  Lightpanda launches in ~0.23 s at ~9 MB RSS (~22 MB after navigating
  to example.com); Chromium 159 launches in 1.8–2.7 s at ~178 MB RSS
  main-process only. Numbers recorded in the README (with a chart in
  `assets/measure-chart.svg` generated from the measured runs); CI
  runs the measurement on both backends.
- `emulate_color_scheme` (Emulation domain where supported; a clear
  capability error on Lightpanda). Verified end-to-end through the
  stdio helper with a builder-style extraction flow (structured
  evaluate, network idle/log, screenshot) against a live site.
- `ElementHandle` (selector-backed) with `click`/`type_text`/`text`,
  `press_key` keyboard input, and trusted `mouse_move`/`mouse_click`
  where the backend supports `Input` (clear capability error
  otherwise); verified live on Lightpanda (evaluate paths) and Termux
  Chromium (native paths) via `examples/input_more`.
- Chromium multi-page: the Chromium backend now connects at browser
  level (`/json/version` + flatten attach, like Lightpanda), so
  multiple pages and per-page `close()` work there too; session
  recovery recreates pages uniformly on both backends.
- Navigation/screenshot options: `goto_with` (per-call timeout,
  `wait_until` load/domcontentloaded/networkidle) and
  `screenshot_options` full-page capture; helper ops accept the same
  fields.
- Documentation language: all source doc comments and error messages
  translated to English (the generated `docs/api.md` is now fully
  English); README/examples aligned.
- Agent-tool migration parity: `NetworkEntry` now carries filtered
  security headers, set-cookie names/attrs (values never stored), and
  timestamps; the stdio helper's `launch` op accepts a `binary` field.
  Builder integrates the helper in its own design (v0.37.1+):
  helper-first challenge rendering, fail-open to its TS CDP client,
  Chromium via helper as last resort — active wherever the helper
  binary is discoverable (verified live on Termux, including scraping
  the owner's blog). v-panda itself stays neutral: engine choice and
  any fallback chain are the consumer's explicit policy.
- Helper distribution: prebuilt `vpanda-helper` binaries (linux
  x86_64/aarch64 + SHA-256 sidecars) attach to GitHub releases via the
  manual `Helper release assets` workflow, installed by
  `scripts/install-helper.sh`. VPM module installs stay source-only
  (no post-install hooks); the helper is the optional add-on for
  non-V agent tools.
- Fix: helper `launch` response now reports the resolved backend
  (previously it echoed the request, so `auto` resolving to Chromium
  still reported lightpanda; consumers that read the field got the
  wrong engine name — builder does not read it, hence no impact there).
- Opt-in backend autodetect: `BackendKind.auto` /
  `VPANDA_BACKEND=auto` picks Lightpanda when its binary is present,
  else Chromium when installed, else the Lightpanda pinned-download
  path. The default remains explicit Lightpanda — the library never
  switches engines implicitly.
- Recovery retry classification: safe/read calls (navigation, reads,
  idempotent setters, flagged read-only evaluates) retry once after
  relaunch; mutating calls are never blindly retried — recovery
  restores the session and surfaces an explicit uncertain-outcome
  error instead of risking double execution (e.g. a submit click).
- Stale-handle contract: `ElementHandle`s carry a marker token
  stamped at creation and verified before every operation; replaced,
  navigated-away, or frame-moved elements fail loudly instead of
  silently targeting the wrong node.
- Download transparency: pinned Lightpanda downloads are documented
  (upstream source, pinned digest, cache layout with prune,
  corrupted-cache re-download, offline guidance via
  `auto_download=false` + a local binary); each cached binary gets a
  `LIGHTPANDA-NOTICE.txt` with upstream/AGPL information.
- Screenshot labels: `screenshot_labeled` returns backend,
  pixel-accuracy flag, format, and PNG dimensions alongside the byte
  count, so approximations are never mistaken for real renders.
- Helper protocol v1: `helper_protocol_version`, `ping` op, and a
  cross-backend conformance example (`examples/conformance`) pin the
  normalized shapes consumers rely on.
- Session recovery: when the engine is killed mid-flight (LMK/crash),
  `auto_recover` (default on) relaunches it, recreates registered
  pages, reloads each page's last URL, and retries the failed call
  once. `readable_text()` extracts main-content text. Verified live
  by killing the engine mid-session on both backends
  (`examples/recover`).
- Fix: capability probing no longer probes `Input` via `.enable`
  (CDP has no such command on either backend); Input support comes
  from the backend declaration, enabling the native Chromium input
  path (verified live on Termux Chromium and in CI).
- Browser services: frame tree + per-frame evaluation
  (`frames()`, `evaluate_*_in_frame`, Chromium verified; Lightpanda
  reports root-only trees where applicable), cookies
  (`cookies`/`set_cookie`/`clear_cookies`) and localStorage,
  JavaScript dialog auto/manual handling, Fetch request interception
  (auto-continue or manual continue/abort; Chromium verified),
  file upload via `set_file_input` (verified on both backends),
  history navigation (`reload`, `go_back`, `go_forward`), viewport
  and user-agent emulation, and complete mouse primitives
  (`mouse_down`/`mouse_up`/`mouse_wheel`). Each is capability-gated
  with a clear error where the backend lacks the domain.
- Breaking (pre-1.0): `screenshot_options` now takes a
  `ScreenshotOptions` struct (format png/jpeg, quality, full-page,
  clip rectangle) instead of the former `full_page` bool parameter.

## [0.1.0] - 2027-01-01

First complete release. The browser engine is Lightpanda (external
AGPL-3.0 process via CDP); this repository is its V client wrapper (MIT),
with a client-side CDP intervention pipeline: capability-based routing,
evaluate-first fallbacks, and normalized results across backends.

### Added

- M0: pure CDP helpers — request building, response/event demultiplexing,
  capability routing, and the intervention pipeline (send/recv hooks,
  session injection, contextual errors) over a mock transport.
- M1: live WebSocket transport in one isolated adapter file; on-demand
  Lightpanda spawn (`serve`), `/json/version` discovery,
  `Target.createTarget` + flatten attach; `goto` with lifecycle waiting
  (fresh load event or URL-scoped `readyState` fallback); `content()` and
  `evaluate_string` via `Runtime.evaluate` (two-level `result.result`
  unwrapping); deterministic `close()` (target → socket → SIGTERM/SIGKILL
  with reap, no orphan processes).
- M2: `text()` (layout-free text extraction), `query_selector` /
  `query_selector_all` (`outerHTML` via evaluate), and
  `wait_for_selector` (evaluate polling with explicit timeout).
- M3: `click` and `type_text` routed by backend capability — trusted
  `Input` domain events where supported, otherwise evaluate dispatch
  (`el.click()`; native value setter + `input`/`change` events), verified
  from the DOM after the fact; `set_content` for local documents.
- M4: optional Chromium backend (headless spawn, `/json/list` page
  target, discovery via option/env/PATH); runtime capability probing
  (`*.enable` outcomes update the effective capability and are recorded
  in `Browser.notes`); best-effort `screenshot(path)` PNG via
  `Page.captureScreenshot`; pinned Lightpanda download fallback
  (release 1.0.11, SHA-256 verified, cached under `~/.cache/vpanda`,
  old versions pruned) so users need no manual engine install;
  `cross_backend` and `screenshot` examples; GitHub Actions CI running
  unit tests and all examples live against both Lightpanda and Chromium.

### Notes

- Lightpanda does not paint: its screenshots are approximations, not
  pixel-accurate renders — use the Chromium backend for pixel proof.
- Examples verified on the development device (Termux/arm64) and in CI;
  timings quoted in the README are single-run observations, not
  benchmarks. RAM figures are deliberately not claimed until measured.
