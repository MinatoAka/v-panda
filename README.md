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
  <img alt="License: MIT" src="https://img.shields.io/badge/License-MIT-blue.svg">
  <img alt="Version: 0.1.1" src="https://img.shields.io/badge/Version-0.1.1-blueviolet">
  <img alt="Engine: Lightpanda via CDP" src="https://img.shields.io/badge/Engine-Lightpanda%20via%20CDP-lightgrey">
</p>

A client-side CDP intervention pipeline routes every call to the best
operation for the active backend (native CDP or `evaluate` fallback) and
normalizes the result. The browser engine is **Lightpanda, an external
AGPL-3.0 process**; this repository is only its MIT-licensed V client
wrapper — not an engine fork, and not affiliated with Lightpanda.

## Quick start

```v
import vpanda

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

## Examples & tests

```sh
v test ./vpanda
v -o /tmp/smoke examples/m1_smoke && /tmp/smoke             # example.com basics
v -o /tmp/scrape examples/scraping && /tmp/scrape           # live-site scraping
v -o /tmp/form examples/form_submit && /tmp/form            # fill + submit, DOM-verified
VPANDA_BACKEND=chromium /tmp/cross_backend                  # same checks, Chromium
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
- One tracked page per `Browser`; no `ElementHandle` type yet.

## License

Wrapper: MIT (see `LICENSE`). Engine: Lightpanda (AGPL-3.0), external
process only — no engine code in this repository. General information,
not legal advice.
