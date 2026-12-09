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
	next_page_url:       string,
	next_page_url_camel: string `json:"nextPageUrl"`,
	tracks:              []Context_Track,
}

Playback_Context :: struct {
	uri:      string,
	pages:    []Context_Page,
	metadata: struct {
		lexicon_context_url: string,
	},
}

context_page_next_url :: proc(page: Context_Page) -> string {
	return page.next_page_url != "" ? page.next_page_url : page.next_page_url_camel
}

// Only DJ lexicon session endpoints may be followed from server-supplied hm:// URLs.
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
// Empty shells that name a lexicon session (Spotify AI DJ) follow that session.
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
	ctx, status, ok = fetch_context_json(Playback_Context, access, endpoint, cancel, reuse)
	if !ok {return}
	for page in ctx.pages {
		if len(page.tracks) > 0 {return ctx, status, true}
	}
	if ctx.metadata.lexicon_context_url != "" {
		return fetch_context_url(access, ctx.metadata.lexicon_context_url, cancel, reuse)
	}
	return ctx, status, true
}

// Resolve a DJ lexicon session URL into its context pages.
fetch_context_url :: proc(
	access, hm_url: string,
	cancel: ^bool,
	reuse: rawptr,
) -> (
	ctx: Playback_Context,
	status: int,
	ok: bool,
) {
	endpoint, valid := lexicon_endpoint(hm_url)
	if !valid {return {}, -1, false}
	return fetch_context_json(
		Playback_Context,
		access,
		endpoint,
		cancel,
		reuse,
		accept = "application/json",
	)
}

// Fetch the next set of a paged lexicon context. The endpoint answers with a bare ContextPage.
fetch_context_page :: proc(
	access, next_page_url: string,
	cancel: ^bool,
	reuse: rawptr,
) -> (
	page: Context_Page,
	status: int,
	ok: bool,
) {
	endpoint, valid := lexicon_endpoint(next_page_url)
	if !valid {return {}, -1, false}
	return fetch_context_json(
		Context_Page,
		access,
		endpoint,
		cancel,
		reuse,
		accept = "application/json",
	)
}
