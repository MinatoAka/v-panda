# Changelog

## 0.1.0 — 2027-01-01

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
