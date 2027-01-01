# v-panda

Headless browser automation for V, on top of Lightpanda via CDP — with a
client-side CDP intervention pipeline: every facade call is translated to
the best route for the active backend (native CDP vs `evaluate` fallback),
requests are augmented (flatten `sessionId`, hooks, timeouts), and
responses are normalized into one V result shape. **The browser engine is
Lightpanda, an external AGPL-3.0 process; this repository is only its V
client wrapper** — not an engine fork, not a port, and not affiliated with
or endorsed by Lightpanda.

Primary target terrain: small machines, first of all Android phones on
Termux/ARM — on-demand spawn, deterministic `close()`, text-first,
explicit timeouts, no extra runtime. Desktop/server Linux (with an
optional Chromium backend) is secondary.

## Status: M4 (complete planned scope; cross-backend exercised in CI)

Implemented and verified by execution:

- **M0 — pure helpers, unit-tested without a browser** (`vpanda/cdp.v`,
  `demux.v`, `capability.v`, `pipeline.v`, `backend.v`): CDP request
  building, response/event demultiplexing, per-backend capability routing
  (`native` / `evaluate` / `unsupported`), and the intervention pipeline
  (send/receive hooks, session injection, backend/route-context errors)
  exercised over a mock transport.
- **M1 — live transport to Lightpanda** (`vpanda/transport_ws.v` — the only
  file touching `net.websocket`; `browser.v`, `page.v`): spawn
  `lightpanda serve` on demand, discover the endpoint from
  `/json/version`, connect the browser-level WebSocket,
  `Target.createTarget` + `Target.attachToTarget {flatten: true}`,
  `Page.enable`/`Runtime.enable`, navigation waiting
  (load event + `readyState` fallback scoped to the target URL), and
  deterministic shutdown (close target → close socket → SIGTERM/SIGKILL
  with reap).
- **M2 — core facade via evaluate** (`vpanda/page.v`): `text()`
  (layout-free `textContent` without script/style), `query_selector` /
  `query_selector_all` (`outerHTML` via evaluate, covering Lightpanda's
  partial DOM domain), and `wait_for_selector` (evaluate polling with an
  explicit timeout). Verified against a live site: `examples/scraping`
  on quotes.toscrape.com extracted 10 `.quote` elements and 4404
  characters of page text in one 2079 ms run, exiting 0; the M1 smoke
  example still passes unchanged.
- **M3 — input** (`vpanda/page.v`): `click` and `type_text` choose their
  route from the backend capability — trusted `Input` domain events where
  supported, otherwise evaluate dispatch (`el.click()`; native value
  setter plus `input`/`change` events for controlled fields) — with the
  outcome verified from the DOM and a clear error for a missing element.
  `set_content` installs a local document via evaluate. Verified on a
  self-contained form: typing `panda` reads back from the DOM
  (`FIELD_VALUE: panda`) and the submit handler's `submitted:panda`
  reads back after the click (`FORM_OK`, 471 ms for that run, exit 0).
- **M4 — second backend, probing, screenshot, install-free start**:
  optional Chromium backend (discovery via launch option,
  `VPANDA_CHROMIUM`, or PATH; page target from `/json/list`); runtime
  capability probing at `new_page` (enable outcomes update the effective
  capability and are recorded in `Browser.notes` — on Lightpanda,
  `Input.enable` correctly probes as not found); best-effort
  `screenshot(path)` (real PNG verified on Lightpanda: 58437 bytes with
  correct PNG magic on example.com — still not pixel-accurate there);
  and a pinned Lightpanda download fallback (release 1.0.11,
  SHA-256-verified cache under `~/.cache/vpanda` — verified locally with
  a forced download whose cached binary independently matched the pinned
  digest), so a fresh machine needs no manual Lightpanda install.
  `examples/cross_backend` runs the same assertions on either backend
  via `VPANDA_BACKEND`; CI executes it live on both Lightpanda and
  Chromium.

Verified on the development device (Termux/arm64, local Lightpanda
binary): `examples/m1_smoke` navigates to `https://example.com`, reads
`document.title` = `Example Domain` and 2358 bytes of HTML, prints
`M1_SMOKE_OK`, exits 0 in ~2.1 s total for that single run — and no
`lightpanda` process remains afterwards (`pgrep` clean). That duration is
one measurement on this phone for one small page, not a benchmark claim;
RAM has not been measured yet, so no RAM/lightweight number is stated
anywhere in this project until one is measured on-device.

Not yet implemented (future work beyond the planned milestones):
multi-page sessions (one tracked page per `Browser` today), a general
keyboard/mouse API beyond `click`/`type_text`, and an `ElementHandle`
type. Capability tables are the blueprint's initial declaration,
corrected at runtime by probing.

## Honest limitations

- Lightpanda does not paint pages: screenshots from it are not
  pixel-accurate like Chrome's. For pixel-proof visuals, use a Chromium
  backend.
- Lightpanda's CDP coverage is incomplete (`Input`, `PDF`, `Emulation`,
  parts of `DOM`): unsupported methods return a clear error naming the
  facade method, backend, and route — never a fake success.
- Synthetic JS events (`isTrusted=false`) cannot be turned into trusted
  events by this wrapper; trusted input needs a backend whose `Input`
  domain works, or Chromium.
- `goto` on heavy pages still depends on the engine's HTTP/network stack;
  v-panda adds no scheduler or obfuscation handling.
- Page-level script injection (polyfills) is sparing, documented per
  patched API, and can be disabled — it is not a default.

## API (current core; target shape beyond it)

```v
import vpanda

mut browser := vpanda.launch()!          // spawn lightpanda, find ws endpoint
mut page := browser.new_page()!
page.goto('https://example.com')!
html := page.content()!                  // M1: via Runtime.evaluate
title := page.evaluate_string('document.title')!
page.wait_for_selector('.quote')!            // M2
first := page.query_selector('.quote .text')!
body := page.text()!
page.type_text('#name', 'panda')!  // M3: Input domain if supported, else evaluate setter
page.click('#go')!
page.screenshot('/tmp/shot.png')!  // M4: best-effort PNG (Chromium = pixel-accurate)
browser.close()!
// Chromium backend (where available): launch_with(LaunchOptions{backend: .chromium})
```

## Tests and smoke example

```sh
v test ./vpanda
v -o /tmp/m1_smoke examples/m1_smoke && /tmp/m1_smoke       # against local lightpanda
v -o /tmp/scraping examples/scraping && /tmp/scraping       # live-site scraping demo
v -o /tmp/form_submit examples/form_submit && /tmp/form_submit  # local form: fill + submit
VPANDA_BACKEND=chromium /tmp/cross_backend                      # same assertions on Chromium (CI)
```

On proot/Termux machines whose locally built V has no bundled `libgc.a`,
builds need explicit flags (same note as v-tui):
`v -cc clang -d use_bundled_libgc test ./vpanda`. Note: this V build's
module cache occasionally emits broken C after interrupted builds; if C
compilation fails with missing `multi_return_*` typedefs, run
`v wipe-cache` and rebuild.

## License

Wrapper code: MIT (see `LICENSE`). Engine: Lightpanda is AGPL-3.0 and runs
as a separate external process speaking CDP — no engine code lives in
this repository. General information, not legal advice.
