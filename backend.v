module vpanda

// Discovery binary engine (helper murni M0 — nilai env/PATH dimasukkan
// pemanggil, wiring os sesungguhnya di M1): urutan blueprint adalah env
// VPANDA_BINARY → hasil lookup PATH → ~/.local/bin/lightpanda.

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
