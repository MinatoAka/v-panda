module vpanda

// Discovery binary engine: urutan blueprint adalah env VPANDA_BINARY →
// hasil lookup PATH → ~/.local/bin/lightpanda; bila tak ditemukan,
// unduhan terpin upstream sebagai fallback (keputusan distribusi biner
// di blueprint) supaya pengguna tidak perlu langkah manual.

import crypto.sha256
import net.http
import os

pub const default_binary_name = 'lightpanda'

// resolve_binary memilih path binary dengan prioritas di atas. String
// kosong berarti sumber tersebut tidak tersedia.
pub fn resolve_binary(env_value string, path_value string, home string) string {
	if env_value != '' {
		return env_value
	}
	if path_value != '' {
		return path_value
	}
	return '${home}/.local/bin/${default_binary_name}'
}

// backend_from_env membaca backend pilihan dari VPANDA_BACKEND
// ('chromium' → chromium, lainnya → lightpanda default).
pub fn backend_from_env() BackendKind {
	if os.getenv('VPANDA_BACKEND') == 'chromium' {
		return .chromium
	}
	return .lightpanda
}

pub const pinned_lightpanda_version = '1.0.11'

const pinned_x86_64_sha256 = '8734662871929c56651670a4ce382d5a08e8aa701db5cff333fff8296a1ec120'
const pinned_aarch64_sha256 = '8b0f4797f8a9f90bcfa8e76b7bf05603395df282cd9fd171df0d522a792de43e'

pub struct PinnedAsset {
pub:
	asset  string
	sha256 string
}

pub fn sha256_hex(data []u8) string {
	return sha256.sum256(data).hex()
}

fn host_arch() string {
	r := os.exec(['uname', '-m'])
	arch := r.output.trim_space()
	if arch == 'x86_64' || arch == 'amd64' {
		return 'x86_64'
	}
	if arch == 'aarch64' || arch == 'arm64' {
		return 'aarch64'
	}
	return ''
}

pub fn pinned_asset_for(arch string) !PinnedAsset {
	if arch == 'x86_64' {
		return PinnedAsset{
			asset:  'lightpanda-x86_64-linux'
			sha256: pinned_x86_64_sha256
		}
	}
	if arch == 'aarch64' {
		return PinnedAsset{
			asset:  'lightpanda-aarch64-linux'
			sha256: pinned_aarch64_sha256
		}
	}
	return error('arsitektur tidak didukung unduhan terpin lightpanda: ${arch}')
}

// ensure_lightpanda_binary mengembalikan path binary terpin di cache
// `${cache_root}/${versi}-${arch}/lightpanda`, mengunduhnya dari rilis
// upstream bila belum ada atau checksum cache tak cocok. Checksum
// diverifikasi sebelum eksekusi apa pun; versi cache lama diprune;
// binary diuji jalan (`version`) sebelum diserahkan.
pub fn ensure_lightpanda_binary(cache_root string) !string {
	arch := host_arch()
	asset := pinned_asset_for(arch)!
	dir := '${cache_root}/${pinned_lightpanda_version}-${arch}'
	path := '${dir}/lightpanda'
	if os.exists(path) {
		existing := os.read_bytes(path)!
		if sha256_hex(existing) == asset.sha256 {
			return path
		}
	}
	os.mkdir_all(dir)!
	url := 'https://github.com/lightpanda-io/browser/releases/download/${pinned_lightpanda_version}/${asset.asset}'
	resp := http.get(url) or {
		return error('unduh lightpanda gagal (jaringan?): ${err}')
	}
	if resp.status_code != 200 {
		return error('unduh lightpanda HTTP ${resp.status_code} dari ${url}')
	}
	data := resp.body.bytes()
	digest := sha256_hex(data)
	if digest != asset.sha256 {
		return error('checksum unduhan lightpanda tidak cocok (dapat ${digest}, harus ${asset.sha256}); unduhan dibatalkan')
	}
	os.write_bytes(path, data)!
	chmod := os.exec(['chmod', '700', path])
	if chmod.exit_code != 0 {
		return error('chmod binary lightpanda terunduh gagal: ${chmod.output}')
	}
	// Prune cache versi/arch lama (best-effort).
	keep := '${pinned_lightpanda_version}-${arch}'
	entries := os.ls(cache_root) or { []string{} }
	for name in entries {
		if name != keep {
			os.rmdir_all('${cache_root}/${name}') or {}
		}
	}
	vr := os.exec([path, 'version'])
	if vr.exit_code != 0 {
		return error('binary lightpanda terunduh gagal uji jalan: ${vr.output}')
	}
	return path
}
