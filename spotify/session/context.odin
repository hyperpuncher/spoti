package session

import http "../http"
import "core:encoding/json"
import "core:fmt"
import "core:net"
import "core:strings"

Context_Track :: struct {
	uri, uid: string,
	gid:      string, // protobuf JSON encodes raw IDs as base64
}

Context_Page :: struct {
	tracks: []Context_Track,
}

Playback_Context :: struct {
	uri:   string,
	pages: []Context_Page,
}

// Validate server-supplied hm://lexicon-session-provider/ URLs used to identify dynamic playlists.
lexicon_endpoint :: proc(hm_url: string) -> (endpoint: string, ok: bool) {
	if len(hm_url) > 512 || !strings.has_prefix(hm_url, "hm://lexicon-session-provider/") {return}
	rest := hm_url[len("hm:/"):]
	if strings.contains(rest, "..") {return}
	for ch in transmute([]u8)rest {
		if ch <= 0x20 || ch >= 0x7f || ch == '#' || ch == '@' {return}
	}
	return rest, true
}

@(private)
fetch_context_json :: proc(
	$T: typeid,
	access, endpoint: string,
	cancel: ^bool,
	reuse: rawptr,
	accept: string = "",
) -> (
	value: T,
	status: int,
	ok: bool,
) {
	address := fmt.tprintf("https://spclient.wg.spotify.com%s", endpoint)
	body, code, fetched := http.get(
		address,
		{bearer = access, accept = accept, cancel = cancel, limit = 1024 * 1024},
		reuse,
	)
	defer delete(body)
	if !fetched || code != 200 {return {}, code, false}
	if json.unmarshal(body[:], &value, allocator = context.temp_allocator) != nil {
		return {}, -1, false
	}
	return value, code, true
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
	endpoint := fmt.tprintf("/context-resolve/v1/%s", encoded)
	return fetch_context_json(Playback_Context, access, endpoint, cancel, reuse)
}
