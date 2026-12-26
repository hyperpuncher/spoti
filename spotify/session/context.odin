package session

import http "../http"
import "core:encoding/json"
import "core:fmt"
import "core:net"
import "core:strings"

Context_Track :: struct {
	uri: string,
	gid: string, // protobuf JSON encodes raw IDs as base64
}

Context_Page :: struct {
	tracks: []Context_Track,
}

Playback_Context :: struct {
	pages: []Context_Page,
}

// Validate server-supplied hm://lexicon-session-provider/ URLs used to identify dynamic playlists.
LEXICON_PREFIX :: "hm://lexicon-session-provider/"

valid_lexicon_url :: proc(hm_url: string) -> bool {
	if len(hm_url) > 512 || !strings.has_prefix(hm_url, LEXICON_PREFIX) {return false}
	rest := hm_url[len(LEXICON_PREFIX):]
	if strings.contains(rest, "..") {return false}
	for ch in transmute([]u8)rest {
		if ch <= 0x20 || ch >= 0x7f || ch == '#' || ch == '@' {return false}
	}
	return true
}

// The returned strings and rows belong to the caller's temporary allocator.
fetch_context :: proc(
	access, uri: string,
	cancel: ^bool,
	reuse: rawptr,
) -> (
	ctx: Playback_Context,
	status: int,
	ok: bool,
) {
	encoded := net.percent_encode(uri, context.temp_allocator)
	address := fmt.tprintf("https://spclient.wg.spotify.com/context-resolve/v1/%s", encoded)
	body, code, fetched := http.get(
		address,
		{bearer = access, cancel = cancel, limit = 1024 * 1024},
		reuse,
	)
	defer delete(body)
	if !fetched || code != 200 {return {}, code, false}
	if json.unmarshal(body[:], &ctx, allocator = context.temp_allocator) != nil {
		return {}, -1, false
	}
	return ctx, code, true
}
