module vpanda

fn test_sha256_hex_known_vector() {
	// sha256("abc") is the standard FIPS 180-4 test vector.
	assert sha256_hex('abc'.bytes()) == 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad'
	assert sha256_hex(''.bytes()) == 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855'
}

fn test_pinned_asset_for_supported_arch() {
	x := pinned_asset_for('x86_64')!
	assert x.asset == 'lightpanda-x86_64-linux'
	assert x.sha256.len == 64
	a := pinned_asset_for('aarch64')!
	assert a.asset == 'lightpanda-aarch64-linux'
	assert a.sha256.len == 64
	assert x.sha256 != a.sha256
}

fn test_resolve_auto_backend_matrix() {
	// Explicit requests pass through unchanged.
	assert resolve_auto_backend(.lightpanda, false, true) == .lightpanda
	assert resolve_auto_backend(.chromium, true, false) == .chromium
	// Auto: Lightpanda preferred when found, Chromium next, then
	// Lightpanda again (pinned-download path) when neither exists.
	assert resolve_auto_backend(.auto, true, true) == .lightpanda
	assert resolve_auto_backend(.auto, true, false) == .lightpanda
	assert resolve_auto_backend(.auto, false, true) == .chromium
	assert resolve_auto_backend(.auto, false, false) == .lightpanda
}

fn test_pinned_asset_for_unknown_arch_errors() {
	mut got_err := false
	if a := pinned_asset_for('mips') {
		assert a.asset == 'pasti-beda' // tak tercapai
	} else {
		got_err = true
	}
	assert got_err
}
