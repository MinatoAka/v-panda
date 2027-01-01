module vpanda

fn test_js_string_plain_and_empty() {
	assert js_string('.quote') == '".quote"'
	assert js_string('') == '""'
}

fn test_js_string_escapes_quotes_and_backslash() {
	assert js_string('a"b') == '"a\\"b"'
	assert js_string('a\\b') == '"a\\\\b"'
}
