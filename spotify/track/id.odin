package track

import "core:strings"

// Spotify track IDs are 22 base-62 digits encoding a 128-bit identifier.
// Accept the URL the user supplied or its equivalent spotify:track: URI.
parse_id :: proc(input: string) -> (raw: [16]u8, ok: bool) {
	id := strings.trim_prefix(input, "https://open.spotify.com/track/")
	if len(id) == len(input) {id = strings.trim_prefix(input, "spotify:track:")}
	id, _, _ = strings.partition(id, "?")
	if len(id) != 22 {return {}, false}
	value: u128
	for ch in transmute([]u8)id {
		digit: u128
		switch {
		case ch >= '0' && ch <= '9':
			digit = u128(ch - '0')
		case ch >= 'a' && ch <= 'z':
			digit = u128(ch - 'a') + 10
		case ch >= 'A' && ch <= 'Z':
			digit = u128(ch - 'A') + 36
		case:
			return {}, false
		}
		if value > (max(u128) - digit) / 62 {return {}, false}
		value = value * 62 + digit
	}
	return transmute([16]u8)u128be(value), true
}

BASE62_ALPHABET :: "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"

// Raw bytes back to the 22-char base-62 Spotify ID, zero-padded like the
// dashboard shows. Artist and album GIDs from AP metadata become playable
// URIs through this; unknown bytes never appear in a URI.
base62_id :: proc(raw: [16]u8, allocator := context.allocator) -> string {
	value := u128(transmute(u128be)raw)
	alphabet := BASE62_ALPHABET
	digits: [22]u8
	for i := 21; i >= 0; i -= 1 {
		digits[i] = alphabet[int(value % 62)]
		value /= 62
	}
	return strings.clone(string(digits[:]), allocator)
}
