// Private reads use the streaming grant, never the user's Web API grant.
package library

import oauth "../oauth"
import session "../session"
import "core:encoding/json"
import "core:sync"

PLAYLIST_AUTH_REQUIRED :: -3
PATHFINDER_QUERY_ADDRESS :: "https://api-partner.spotify.com/pathfinder/v2/query"

persisted_query_request :: proc(operation, hash: string, variables: $T) -> ([]u8, bool) {
	request := struct {
		operation_name: string `json:"operationName"`,
		variables:      T,
		extensions:     struct {
			query: struct {
				version: int,
				hash:    string `json:"sha256Hash"`,
			} `json:"persistedQuery"`,
		},
	} {
		operation_name = operation,
		variables = variables,
		extensions = {query = {version = 1, hash = hash}},
	}
	encoded, err := json.marshal(request, allocator = context.temp_allocator)
	return encoded, err == nil
}

// interactive=false never starts browser approval. It reuses a live or
// saved grant, or waits for a grant another worker is already obtaining.
authorize_session :: proc(
	client: ^Client,
	tokens: ^oauth.Tokens,
	force: bool = false,
	interactive: bool = true,
) -> bool {
	if sync.atomic_load(&client.cancel) {return false}
	if !force && tokens.access != "" && !oauth.expired(tokens^) {return true}
	fresh, ok := session.authorize(
		.Remember,
		&client.cancel,
		tokens.refresh,
		force,
		interactive = interactive,
	)
	// Drop the worker copy on failure. The shared grant and the keyring keep
	// any refresh token that is still valid, and a rejected one must not be
	// replayed on every request.
	oauth.wipe_tokens(tokens)
	if !ok {return false}
	tokens^ = fresh
	return !sync.atomic_load(&client.cancel)
}

read_session_library :: proc(
	client: ^Client,
	tokens: ^oauth.Tokens,
	request: Request,
	reuse: rawptr = nil,
	retry_after: ^int = nil,
) -> (
	page: Page,
	status: int,
	ok: bool,
) {
	if !authorize_session(client, tokens, interactive = false) {return}
	return fetch_library_v3(
		tokens.access,
		request.list,
		request.order,
		request.offset,
		reuse,
		&client.cancel,
		request.refresh,
		retry_after,
	)
}

// Artist artwork, listeners and Popular rows share the response arena.
// This optional read never starts browser approval.
read_artist_overview :: proc(
	client: ^Client,
	tokens: ^oauth.Tokens,
	detail: ^Detail,
	reuse: rawptr = nil,
) {
	if !authorize_session(client, tokens, interactive = false) {return}
	_ = fetch_artist_overview(tokens.access, detail, "", reuse, &client.cancel)
}

read_album_counts :: proc(
	client: ^Client,
	tokens: ^oauth.Tokens,
	id: string,
	offset: int,
	rows: []Track_Row,
	reuse: rawptr,
) {
	if len(rows) == 0 || fetch_album_counts("", id, offset, rows, nil, nil) {return}
	access := ""
	if authorize_session(client, tokens, interactive = false) {access = tokens.access}
	_ = fetch_album_counts(
		access,
		id,
		offset,
		rows,
		reuse,
		&client.cancel,
		cache_only = access == "",
	)
}
