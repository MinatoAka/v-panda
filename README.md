<p align="center">
  <img src="assets/logo.svg" alt="v-panda logo" width="160">
</p>

<h1 align="center">v-panda</h1>

<p align="center">
  <strong>Browser automation for V — Puppeteer-style control of Lightpanda, a headless browser engine, over CDP.</strong><br>
  Puppeteer-style facade in pure V — text-first, built for small machines (Termux/ARM)
</p>

<p align="center">
  <a href="https://github.com/MinatoAka/v-panda/actions/workflows/ci.yml"><img alt="CI" src="https://img.shields.io/github/actions/workflow/status/MinatoAka/v-panda/ci.yml?branch=main"></a>
  <a href="LICENSE"><img alt="License: MIT" src="https://img.shields.io/badge/License-MIT-blue.svg"></a>
  <a href="releases"><img alt="Version: 0.9.0" src="https://img.shields.io/badge/Version-0.9.0-blueviolet"></a>
  <a href="https://lightpanda.io"><img alt="Engine: Lightpanda via CDP" src="https://img.shields.io/badge/Engine-Lightpanda%20via%20CDP-lightgrey"></a>
  <a href="https://saweria.co/AKaAturDompet"><img src="https://img.shields.io/badge/Support-Saweria-orange" alt="Support via Saweria"></a>
</p>

A client-side CDP intervention pipeline routes every call to the best
operation for the active backend (native CDP or `evaluate` fallback) and
normalizes the result. The browser engine is **Lightpanda, an external
AGPL-3.0 process**; this repository is only its MIT-licensed V client
wrapper — not an engine fork, and not affiliated with Lightpanda.

## Installation

Requires V (see [vlang.org](https://vlang.org)). Install with VPM:

```sh
v install --git https://github.com/MinatoAka/v-panda
```

Import the package as `v_panda.vpanda` in your program (the examples in
this repo import the same package as plain `vpanda`).

### Engine binary

No manual engine install is needed: if no Lightpanda binary is found,
the first `launch()` downloads the pinned release (1.0.11, SHA-256
verified) into `~/.cache/vpanda`. Provenance: upstream
`lightpanda-io/browser` GitHub releases; the digest must match the pin
in `vpanda/backend.v` or the download is discarded, and a corrupted
cache entry is re-downloaded. The cache keeps the current
`<version>-<arch>` directory (stale versions pruned after a successful
fetch) plus a `LIGHTPANDA-NOTICE.txt` recording the upstream source
and AGPL-3.0 license of the engine binary. Offline: set
`LaunchOptions.auto_download=false` and provide a binary via
`VPANDA_BINARY`/PATH/`~/.local/bin` — launch then errors clearly
instead of downloading. Discovery order:
`LaunchOptions.binary` → `VPANDA_BINARY` env → PATH →
`~/.local/bin/lightpanda` → pinned download. Backend choice itself is
always explicit (default Lightpanda); opt into autodetection with
`BackendKind.auto` / `VPANDA_BACKEND=auto` to prefer a locally present
Lightpanda, then a locally installed Chromium.

Prefer your own binary? Install [upstream Lightpanda](https://lightpanda.io),
or place a release build yourself:

```sh
mkdir -p ~/.local/bin
curl -L -o ~/.local/bin/lightpanda https://github.com/lightpanda-io/browser/releases/download/1.0.11/lightpanda-aarch64-linux
chmod +x ~/.local/bin/lightpanda   # on x86_64 use lightpanda-x86_64-linux instead
```

Chromium (optional, for pixel-accurate screenshots): install it via
your OS package manager and set `VPANDA_CHROMIUM` if not on PATH,
or pass `LaunchOptions.binary`.

### Helper binary (agent tools, optional)

Non-V consumers (TypeScript/Python agent tools) drive the library
through the stdio JSON helper — one prebuilt binary per platform,
attached to each GitHub release:

```sh
scripts/install-helper.sh   # downloads + verifies + installs to ~/.local/bin
# or build it yourself from a clone: v -o vpanda-helper helper
```

The VPM install above provides the library only (VPM has no
post-install hooks); the helper executable is an optional add-on for
agent integrations, not needed by V programs.

First-class consumer: OpenCode's [`builder_webfetch`](https://github.com/MinatoAka/builder)
(builder plugin) renders challenged pages through this helper when it finds the binary
(option `vpandaHelperPath` → env `BUILDER_VPANDA_HELPER` → PATH →
`~/.local/bin`), falling open to its own TS CDP Lightpanda client on
helper failure, and to the helper's Chromium backend as a last resort
when a Chromium binary exists. That fallback chain is the consumer's
policy — the library and helper themselves stay neutral and never
switch engines on their own.

## Quick start

```v
import v_panda.vpanda

mut browser := vpanda.launch()!                 // spawns Lightpanda on demand
mut page := browser.new_page()!
page.goto('https://example.com')!
title := page.evaluate_string('document.title')!
body := page.text()!
page.type_text('#name', 'panda')!
page.click('#go')!
page.screenshot('/tmp/shot.png')!               // best-effort PNG
browser.close()!                                // deterministic: no orphan process
```

Chromium backend (where available, pixel-accurate screenshots):
`launch_with(LaunchOptions{backend: .chromium})`.

## Features

- **Backends:** Lightpanda (default) and Chromium (optional). Runtime
  capability probing; unsupported operations fail with a clear,
  contextual error — never a fake success.
- **No manual engine install:** with defaults kept, a missing Lightpanda
  binary is downloaded pinned (release digest verified) to
  `~/.cache/vpanda`. A local binary (`VPANDA_BINARY`, PATH,
  `~/.local/bin`) always takes precedence.
- **Evaluate-first facade:** navigation, `content()`, `text()`, selectors,
  waiting, and input work across backends even where CDP domains are
  partial; trusted `Input` events are used where supported.
- **Deterministic lifecycle:** on-demand spawn, explicit timeouts,
  `close()` terminates target, socket, and process.
- **Hardened contracts:** recovery retries only safe/read calls —
  mutating calls surface an uncertain-outcome error instead of
  double-executing; handles fail loudly when stale; screenshots carry
  backend + pixel-accuracy labels; the helper protocol is versioned
  (`helper_protocol_version`) with cross-backend conformance checks.
- **Navigation & capture options:** per-call `goto_with` timeout and
  `wait_until` (load / domcontentloaded / networkidle), full-page
  screenshots via `screenshot_options`.
- **Browser services:** frame/iframe evaluation, cookies +
  localStorage, JS dialog handling (auto or manual), Fetch request
  interception, file upload, history navigation, and viewport/UI
  emulation — each capability-gated with clear errors where a backend
  lacks the domain.
- **Resilient sessions:** if the engine dies mid-flight (LMK kill,
  crash), the next call relaunches it, recreates the page, reloads its
  last URL, and retries once (`LaunchOptions.auto_recover`, default on).
- **Upper layer:** typed `evaluate_any`, `readable_text`,
  `wait_for_function`, network
  idle + log, multi-page sessions on both backends, selector-backed
  `ElementHandle`s, keyboard (`press_key`) and trusted mouse where the
  backend supports `Input`, and a stdio JSON helper (`helper/`) for
  non-V agent tools.

## Measured performance (this device)

Measured 2027-01-01 on the development phone (Termux/arm64) with
`examples/measure`, loading `https://example.com`:

| Backend | Launch | New page | Engine RSS (main process) |
|---|---|---|---|
| Lightpanda | ~0.23 s | ~0.08 s | ~9 MB at launch, ~22 MB after navigation |
| Chromium 159 | 1.8–2.7 s | ~0.6–0.7 s | ~178 MB at launch, ~191 MB after navigation |

<p align="center">
  <img src="assets/measure-chart.svg" alt="Bar charts of measured launch time and engine RSS after navigation: Lightpanda (~0.23 s, ~21 MB) versus Chromium (~2.4 s, ~191 MB main process) on Termux/arm64" width="780">
</p>

Lightpanda is a single process; Chromium's figure excludes its
child/renderer processes, so its real footprint is higher. These are
observations on this device, not benchmarks — re-measure with
`examples/measure` on yours.

## Examples & tests

```sh
v test ./vpanda
v -o /tmp/smoke examples/m1_smoke && /tmp/smoke             # example.com basics
v -o /tmp/scrape examples/scraping && /tmp/scrape           # live-site scraping
v -o /tmp/form examples/form_submit && /tmp/form            # fill + submit, DOM-verified
v -o /tmp/input_more examples/input_more && /tmp/input_more # handles, keyboard, mouse
VPANDA_BACKEND=chromium /tmp/cross_backend                  # same checks, Chromium
/tmp/multipage                                              # two pages at once (Lightpanda)
printf '%s\n' '{"id":1,"op":"launch"}' '{"id":2,"op":"close"}' | /tmp/vpanda-helper  # stdio helper smoke
```

On Termux/proot with a locally built V (no bundled `libgc.a`), pass
`-cc clang -d use_bundled_libgc`; if C compilation fails with missing
`multi_return_*` typedefs after interrupted builds, run `v wipe-cache`.

## Documentation

- API reference (generated, CI-verified): [`docs/api.md`](docs/api.md)
- History: [`CHANGELOG.md`](CHANGELOG.md)

## Limitations

- Lightpanda does not paint pages: its screenshots are approximations;
  use Chromium for pixel-accurate captures.
- Lightpanda CDP coverage is incomplete (`Input`, `PDF`, `Emulation`,
  parts of `DOM`); synthetic JS events are not trusted input.
- Handles are selector-backed, not live CDP node ids; a handle whose
  element was replaced, navigated away, or moved across frames fails
  with a stale-handle error instead of acting on the wrong node.
- Frames, interception, and emulation depend on backend domains
  (Fetch/Emulation/DOM completeness varies); unsupported operations
  fail with clear capability errors instead of partial fakes.

## License

Wrapper: MIT (see `LICENSE`). Engine: Lightpanda (AGPL-3.0), external
process only — no engine code in this repository. General information,
not legal advice.
