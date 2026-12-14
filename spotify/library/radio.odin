package library

import session "../session"
import track "../track"
import "base:runtime"
import "core:encoding/base64"
import "core:fmt"
import "core:strings"

valid_radio_id :: proc(id: string) -> bool {
	prefixes := [?]string{"track:", "artist:"}
	for prefix in prefixes {
		if strings.has_prefix(id, prefix) && len(id) == len(prefix) + 22 {
			return safe_id(id[len(prefix):])
		}
	}
	return false
}

radio_uri :: proc(seed: string) -> string {
	if !strings.has_prefix(seed, "spotify:") {return ""}
	id := seed[len("spotify:"):]
	if !valid_radio_id(id) {return ""}
	return fmt.tprintf("spotify:station:%s", id)
}

RADIO_TRACK_LIMIT :: 50

append_context_tracks :: proc(
	uris: ^[dynamic]string,
	seen: ^map[string]bool,
	page: session.Context_Page,
	limit: int = RADIO_TRACK_LIMIT,
) {
	for item in page.tracks {
		if len(uris^) >= limit {return}
		uri := item.uri
		if uri == "" && item.gid != "" {
			gid, err := base64.decode(item.gid, allocator = context.temp_allocator)
			if err == nil && len(gid) == 16 {
				raw: [16]u8
				copy(raw[:], gid)
				uri = fmt.tprintf("spotify:track:%s", track.base62_id(raw, context.temp_allocator))
			}
		}
		if _, valid := playlist_track_id(uri); !valid || uri in seen^ {continue}
		seen^[uri] = true
		append(uris, uri)
	}
}

radio_tracks :: proc(ctx: session.Playback_Context) -> []string {
	uris := make([dynamic]string, 0, RADIO_TRACK_LIMIT, context.temp_allocator)
	seen := make(map[string]bool, context.temp_allocator)
	for page in ctx.pages {
		append_context_tracks(&uris, &seen, page, RADIO_TRACK_LIMIT)
		if len(uris) == RADIO_TRACK_LIMIT {return uris[:]}
	}
	return uris[:]
}

hydrate_context_tracks :: proc(
	access: string,
	uris: []string,
	allocator: runtime.Allocator,
	cancel: ^bool,
	reuse: rawptr,
) -> (
	rows: [dynamic]Track_Row,
	status: int,
	ok: bool,
) {
	if len(uris) == 0 {return nil, 404, false}
	request := playlist_metadata_request(uris)
	defer delete(request)
	body, metadata_code, received := fetch_track_metadata_batch(access, request[:], reuse, cancel)
	defer delete(body)
	if !received {return nil, metadata_code, false}
	parsed_rows, parsed := parse_playlist_metadata(body[:], uris, allocator)
	if !parsed {return nil, PLAYLIST_INVALID_RESPONSE, false}
	if len(parsed_rows) == 0 {return nil, 404, false}
	return parsed_rows, 200, true
}

// Resolve one mix and hydrate its rows in a batch. Playback uses these
// rows, not another request for a fresh mix.
read_radio :: proc(
	access, id: string,
	cancel: ^bool,
	reuse: rawptr,
) -> (
	detail: Detail,
	status: int,
	ok: bool,
) {
	if !valid_radio_id(id) {return {}, -1, false}
	uri := fmt.tprintf("spotify:station:%s", id)
	resolved, code, fetched := session.fetch_context(access, uri, cancel, reuse)
	if !fetched {return {}, code, false}
	allocator, arena_ok := init_arena(&detail.arena)
	if !arena_ok {return {}, -1, false}
	defer if !ok {free_detail(&detail)}
	rows, hydrate_status, hydrated := hydrate_context_tracks(
		access,
		radio_tracks(resolved),
		allocator,
		cancel,
		reuse,
	)
	if !hydrated {status = hydrate_status; return}
	detail.ready, detail.source = true, .Radio
	detail.id, detail.label = strings.clone(id, allocator), "Radio"
	detail.rows, detail.total = rows, len(rows)
	status, ok = 200, true
	return
}
