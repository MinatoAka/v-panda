# v-panda

Headless browser automation untuk V, di atas Lightpanda via CDP — dengan
pipeline intervensi jalur CDP dari sisi klien: setiap panggilan fasad
diterjemahkan ke rute terbaik per backend (CDP native vs fallback
`evaluate`), request diaugmentasi (sessionId flatten, hook, timeout), dan
respons dinormalisasi ke satu bentuk hasil V. Engine tetap milik Lightpanda
(proses eksternal); v-panda adalah klien CDP berdisiplin Puppeteer, bukan
browser engine baru dan **tidak berafiliasi dengan / didukung Lightpanda**.

Target medan utama: HP Android/Termux ARM — spawn on-demand, `close()`
deterministik, text-first, timeout eksplisit, tanpa runtime tambahan.

## Status: M0 (scaffold + helper murni)

Yang sudah ada dan teruji unit (`v test .`, tanpa browser):

- `cdp.v` — bangun request CDP (`CdpRequest.to_json`) dan klasifikasi frame
  masuk menjadi respons/event (`classify_frame`).
- `demux.v` — antrean demux respons (per `id`) dan event (per
  `sessionId`+method), toleran urutan datang.
- `capability.v` — tabel capability per backend + pemilihan rute fasad
  (`route_for`): native vs evaluate vs unsupported.
- `pipeline.v` — pipeline intervensi (hook kirim/terima + suntik sessionId +
  error berkonteks backend/rute) di atas interface `Transport`, diuji dengan
  `MockTransport`.
- `backend.v` — discovery binary murni: env `VPANDA_BINARY` → PATH →
  `~/.local/bin/lightpanda`.

Yang **belum** ada (milestone berikut di blueprint, belum terverifikasi):
transport WebSocket nyata, spawn/`launch`, `Browser`/`Page` fasad
(`goto`, `content`, `evaluate`, selector, input, screenshot). Jangan baca
dokumen ini sebagai klaim bahwa v-panda sudah bisa membuka halaman —
milestone M1 adalah bukti pertama terhadap binary Lightpanda nyata dan
baru setelah itu metode fasad boleh diklaim bekerja.

## Batasan jujur

- Lightpanda tidak me-paint halaman: screenshot darinya bukan render
  pixel-accurate seperti Chrome; untuk bukti visual pixel, backend Chromium.
- Cakupan domain CDP Lightpanda tidak lengkap (`Input`, `PDF`, `Emulation`,
  sebagian `DOM`): capability per backend adalah bagian API — metode yang
  tak didukung backend aktif mengembalikan error jelas, bukan pura-pura
  berhasil. Tabel capability bawaan saat ini deklarasi awal blueprint;
  probe runtime M1 yang akan menggantikannya dengan fakta.
- Event sintetis JS (`isTrusted=false`) tidak bisa dijadikan event tepercaya
  oleh wrapper; yang butuh itu memakai domain `Input` backend yang
  mendukungnya atau backend Chromium.
- `goto` pada halaman berat tetap bergantung HTTP/network engine; tidak ada
  scheduler/obfuscation handling khusus di v-panda.
- Klaim ringan (RAM/waktu start) belum terukur; akan diukur nyata di HP pada
  contoh M1/M2 sebelum dinyatakan di dokumen mana pun.

## Sketsa API target (belum tersedia — M1/M2)

```v
import vpanda

mut browser := vpanda.launch()!
mut page := browser.new_page()!
page.goto('https://example.com')!
html := page.content()!
title := page.evaluate_string('document.title')!
page.click('#more')!
page.type('#name', 'panda')!
page.wait_for_selector('.done')!
page.screenshot('shot.png')! // best-effort: Lightpanda dari layout aproksimasi
browser.close()!
```

## Lisensi

Kode v-panda: MIT (lihat `LICENSE`). Engine Lightpanda: AGPL-3.0, dipakai
sebagai proses eksternal lewat CDP — tidak ada kode engine di repo ini.
Informasi umum, bukan nasihat hukum.

## Test

```sh
v test .
```
