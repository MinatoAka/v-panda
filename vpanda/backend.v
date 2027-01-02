module vpanda

// Engine binary discovery: blueprint order is VPANDA_BINARY env →
// PATH lookup result → ~/.local/bin/lightpanda; when none is found,
// the pinned upstream download is the fallback (binary distribution
// decision in the blueprint) so users need no manual install step.

import crypto.sha256
import net.http
import os

pub const default_binary_name = 'lightpanda'

// resolve_binary picks the binary path by the priority above. An empty
// string means that source is unavailable.
pub fn resolve_binary(env_value string, path_value string, home string) string {
	if env_value != '' {
		return env_value
	}
	if path_value != '' {
		return path_value
	}
	return '${home}/.local/bin/${default_binary_name}'
}

// backend_from_env reads the chosen backend from VPANDA_BACKEND
// ('chromium' → chromium, 'auto' → auto, anything else → lightpanda default).
pub fn backend_from_env() BackendKind {
	env := os.getenv('VPANDA_BACKEND')
	if env == 'chromium' {
		return .chromium
	}
	if env == 'auto' {
		return .auto
	}
	return .lightpanda
}

// resolve_auto_backend resolves a launch-time backend request against
// local binary availability. Explicit requests pass through unchanged;
// .auto prefers Lightpanda, then Chromium, then Lightpanda again (its
// pinned-download path), so auto never invents a backend from nothing.
pub fn resolve_auto_backend(requested BackendKind, lightpanda_found bool, chromium_found bool) BackendKind {
	if requested != .auto {
		return requested
	}
	if lightpanda_found {
		return .lightpanda
	}
	if chromium_found {
		return .chromium
	}
	return .lightpanda
}

fn lightpanda_binary_found() bool {
	env := os.getenv('VPANDA_BINARY')
	if env != '' && os.exists(env) {
		return true
	}
	found := os.find_abs_path_of_executable('lightpanda') or { '' }
	if found != '' && os.exists(found) {
		return true
	}
	return os.exists('${os.home_dir()}/.local/bin/lightpanda')
}

pub fn chromium_binary_found() bool {
	p := resolve_chromium_binary('')
	return p != '' && os.exists(p)
}

// helper_protocol_version is the stdio JSON protocol version spoken
// by helper/ (v1: id/op request lines, ok/result|error responses).
pub const helper_protocol_version = 1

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
	return error('architecture not supported by the pinned Lightpanda download: ${arch}')
}

// ensure_lightpanda_binary returns the pinned binary path in the cache
// `${cache_root}/${version}-${arch}/lightpanda`, downloading it from the
// upstream release when missing or when the cached checksum mismatches.
// The checksum is verified before anything executes; stale cache
// versions are pruned; the binary must pass a `version` run before it
// is handed back.
pub fn ensure_lightpanda_binary(cache_root string) !string {
	arch := host_arch()
	asset := pinned_asset_for(arch)!
	dir := '${cache_root}/${pinned_lightpanda_version}-${arch}'
	path := '${dir}/lightpanda'
	write_notice := fn (d string) {
		notice := '${d}/LIGHTPANDA-NOTICE.txt'
		if !os.exists(notice) {
			os.write_file(notice, 'Lightpanda ${pinned_lightpanda_version} (unmodified upstream release binary)\nUpstream project: https://github.com/lightpanda-io/browser\nLicense: GNU Affero General Public License v3.0 (AGPL-3.0) — https://www.gnu.org/licenses/agpl-3.0.html\nDownloaded and SHA-256 verified by v-panda against the digest pinned in vpanda/backend.v.\n') or {}
		}
	}
	if os.exists(path) {
		existing := os.read_bytes(path)!
		if sha256_hex(existing) == asset.sha256 {
			write_notice(dir)
			return path
		}
	}
	os.mkdir_all(dir)!
	url := 'https://github.com/lightpanda-io/browser/releases/download/${pinned_lightpanda_version}/${asset.asset}'
	resp := http.get(url) or {
		return error('Lightpanda download failed (network?): ${err}. Offline? Pre-install the binary (VPANDA_BINARY, PATH, or ~/.local/bin/lightpanda) or set LaunchOptions.auto_download=false with a local binary present')
	}
	if resp.status_code != 200 {
		return error('Lightpanda download HTTP ${resp.status_code} from ${url}')
	}
	data := resp.body.bytes()
	digest := sha256_hex(data)
	if digest != asset.sha256 {
		return error('Lightpanda download checksum mismatch (got ${digest}, expected ${asset.sha256}); download discarded')
	}
	os.write_bytes(path, data)!
	write_notice(dir)
	chmod := os.exec(['chmod', '700', path])
	if chmod.exit_code != 0 {
		return error('chmod on downloaded Lightpanda binary failed: ${chmod.output}')
	}
	// Prune stale version/arch caches (best effort).
	keep := '${pinned_lightpanda_version}-${arch}'
	entries := os.ls(cache_root) or { []string{} }
	for name in entries {
		if name != keep {
			os.rmdir_all('${cache_root}/${name}') or {}
		}
	}
	vr := os.exec([path, 'version'])
	if vr.exit_code != 0 {
		return error('downloaded Lightpanda binary failed its version run: ${vr.output}')
	}
	return path
}
