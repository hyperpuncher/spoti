// One bounded Web API worker handles account data. A second worker handles
// public cover images, so slow artwork can never block navigation. Each API
// result owns one arena and is released in one call.
package library

import diagnostic "../../diagnostic"
import artwork "../artwork"
import credential "../credential"
import http "../http"
import oauth "../oauth"
import "base:runtime"
import "core:crypto"
import "core:fmt"
import "core:log"
import "core:mem/virtual"
import "core:strings"
import "core:sync"
import "core:sync/chan"
import "core:thread"
import "core:time"

State :: enum {
	Idle,
	Authorizing,
	Sign_In_Failed,
	Loading,
	Ready,
	Missing_Client_ID,
	Failed,
}

Request_Kind :: enum {
	Index,
	Detail,
	More,
	Search,
	Like,
	Me, // the signed-in account profile
	Add_To_Playlist,
	Remove_From_Playlist,
	Devices,
	Transfer,
	Command,
	Play_Context,
	Player_State,
	Auth, // result-only: the worker could not sign in
	Release_Feed,
	Queue_Album,
}

Request :: struct {
	kind:          Request_Kind,
	list:          Kind,
	offset:        int,
	group:         Album_Group, // More; which artist section to page
	cursor:        string, // Index; worker frees
	order:         Index_Order, // Index; Pathfinder libraryV3 sort order
	native:        bool, // Index; continue Pathfinder libraryV3 pagination
	source:        Source,
	id:            string, // Detail, More; worker frees
	query:         string, // Search; worker frees
	serial:        u64, // Search; echoes back so stale results are dropped
	liked:         bool, // Like; the membership to set
	saved:         bool, // Detail; the preview already knows the membership
	refresh:       bool, // Index; a revalidation that bypasses fresh cache and replaces the page
	replace:       bool, // Index; replaces the page on sort switch while still allowing fresh cache
	revision:      string, // More; playlist4 revision for exact cache reuse, worker frees
	playlist_id:   string, // Add/Remove_From_Playlist; worker frees
	playlist_name: string, // Add/Remove_From_Playlist; worker frees, echoed for the toast
	item_uri:      string, // track or album to add; track to remove; worker frees
	device_id:     string, // Transfer; worker frees
	play:          bool, // Transfer; start playback on the target
	command:       Command, // Command; the player command to send
	command_value: int, // Command; seek ms, volume percent or shuffle bit
	command_state: string, // Command; worker frees, the repeat mode
	context_uri:   string, // Play_Context; worker frees
	play_uris:     [dynamic]string, // Play_Context; worker frees
}

Result :: struct {
	using request: Request, // owned; moved from the worker's input queue
	page:          Page,
	detail:        Detail,
	rows:          [dynamic]Track_Row, // allocated in rows_arena
	releases:      [dynamic]Entry, // allocated in rows_arena
	new_releases:  [dynamic]New_Release, // allocated in rows_arena
	rows_arena:    ^virtual.Arena,
	search_pages:  [Kind]Page, // Search; receiver frees or adopts
	total:         int,
	next_offset:   int,
	has_more:      bool,
	status:        int,
	ok:            bool,
	auth:          Auth_Result, // Auth; why sign-in stopped
	retry_after:   int, // Index; seconds the server asked us to wait
	me_id:         string, // Me; receiver frees
	devices:       [dynamic]Device, // Devices; receiver frees or adopts
	player:        Player_State, // Player_State; receiver frees or adopts
}

Cover_Request :: struct {
	url: string,
	key: u64,
}

Cover_Result :: struct {
	key:   u64,
	image: artwork.Image,
}

COVER_WORKERS :: 4

Client :: struct {
	state:                 State,
	pages:                 [Kind]Page,
	pending:               [Kind]bool,
	pages_dirty:           [Kind]bool, // index changes to sort before layout
	index_order:           [Kind]Index_Order,
	detail:                Detail,
	prev_detail:           Detail, // last page left, with its rows; instant back-nav
	prev_at:               time.Time,
	detail_loading:        bool,
	detail_loading_at:     time.Time,
	detail_error:          int,
	detail_request_id:     string,
	detail_request_source: Source,
	cover_queue:           [dynamic]Cover_Result,
	covers_pending:        int,
	requests:              chan.Chan(Request),
	playback_requests:     chan.Chan(Request),
	results:               chan.Chan(Result),
	cover_requests:        chan.Chan(Cover_Request),
	cover_results:         chan.Chan(Cover_Result),
	worker:                ^thread.Thread,
	playback_worker:       ^thread.Thread,
	cover_workers:         [COVER_WORKERS]^thread.Thread,
	tokens_mutex:          sync.Mutex,
	shared_tokens:         oauth.Tokens,
	cancel:                bool,
	remaining_initial:     int,
	last_http_status:      int,
	failed:                bool,
	page_at:               time.Time, // earliest time the next page request may go out
	saved_at:              time.Time, // earliest time the next membership check may go out
	rate_limited:          u8, // consecutive 429s; drives the doubling backoff
	page_failures:         u8, // consecutive transient page failures; drives doubling retry backoff
	search_query:          string, // applied query; owned
	search_serial:         u64, // latest request; stale results are dropped
	search_loading:        bool,
	search_error:          int,
	search_pages:          [Kind]Page,
	likes_pending:         [dynamic]struct {
		source: Source,
		id:     string,
	},
	me_id:                 string, // owned; the signed-in account id
	devices:               [dynamic]Device, // owned; Connect devices
	devices_pending:       bool,
	devices_error:         bool,
	transfer_pending:      bool, // Connect transfer in flight
	player_state_pending:  bool,
	remote:                Player_State, // owned; last polled playback
	write_pending:         bool, // add or remove write in flight
	write_ok:              bool, // last write result
	write_partial:         bool, // some album tracks were added before a failure
	write_name:            string, // owned; playlist name for the toast
	write_removed:         bool, // last write removed an item rather than added one
	stale_playlist:        string, // owned; a playlist changed by a write, re-fetched on open
	stale_liked:           bool, // Liked Songs changed by a track like/unlike, re-fetched on open
	release_feed:          Release_Feed,
	// Optional; workers call it after each send so an idle UI wakes at once.
	wake:                  proc "c" (_: rawptr),
}

run :: proc(pointer: rawptr) {
	context.logger = diagnostic.logger()
	client := (^Client)(pointer)
	// Read-time TTLs only hide old bodies, so sweep them once at startup.
	cache_prune("api", API_STALE)
	// One easy handle for the worker's lifetime keeps TCP/TLS sessions
	// alive across sequential API requests. Never shared with the cover
	// worker; easy handles are thread-confined.
	reuse := http.open_handle()
	defer http.close_handle(reuse)
	tokens, auth := authorize(&client.cancel)
	log.infof("library auth=%v", auth)
	if auth != .Ready {
		if auth != .Cancelled {
			_ = send(client, Result{kind = .Auth, auth = auth})
		}
		return
	}
	{
		sync.guard(&client.tokens_mutex)
		oauth.wipe_tokens(&client.shared_tokens)
		client.shared_tokens = tokens
	}
	streaming: oauth.Tokens
	defer oauth.wipe_tokens(&streaming)
	if !authorize_session(client, &streaming) {
		if !sync.atomic_load(&client.cancel) {
			_ = send(client, Result{kind = .Auth, auth = .Unavailable})
		}
		return
	}
	for request in chan.recv(client.requests) {
		defer free_all(context.temp_allocator)
		if sync.atomic_load(&client.cancel) {free_request(request); break}
		handle(client, &client.shared_tokens, &streaming, request, reuse)
	}
}

free_request :: proc(request: Request) {
	delete(request.cursor)
	delete(request.id)
	delete(request.query)
	delete(request.playlist_id)
	delete(request.playlist_name)
	delete(request.item_uri)
	delete(request.device_id)
	delete(request.command_state)
	delete(request.revision)
	delete(request.context_uri)
	for u in request.play_uris {delete(u)}
	delete(request.play_uris)
}

PLAYBACK_REQUESTS :: bit_set[Request_Kind] {
	.Devices,
	.Transfer,
	.Command,
	.Play_Context,
	.Player_State,
}

// Consumes an owned request, freeing it if the worker cannot accept it.
queue_request :: proc(client: ^Client, request: ^Request) -> bool {
	if client.worker != nil &&
	   (client.state == .Ready || request.kind == .Release_Feed && release_worker_ready(client)) {
		target :=
			request.kind in PLAYBACK_REQUESTS && client.playback_worker != nil ? client.playback_requests : client.requests
		if chan.try_send(target, request^) {return true}
	}
	free_request(request^)
	return false
}

wipe_secret :: proc(secret: ^string) {
	if len(secret^) > 0 {crypto.zero_explicit(raw_data(secret^), len(secret^))}
	delete(secret^)
	secret^ = ""
}

acquire_access_token :: proc(
	client: ^Client,
	tokens: ^oauth.Tokens,
) -> (
	access: string,
	status: int,
) {
	sync.guard(&client.tokens_mutex)
	if tokens.access == "" && tokens.refresh == "" {return "", -1}
	status = ensure_tokens(client, tokens)
	if status != 200 {return "", status}
	return strings.clone(tokens.access), 200
}

execute_playback_request :: proc(
	access: string,
	request: Request,
	result: ^Result,
	reuse: rawptr,
) {
	#partial switch request.kind {
	case .Devices:
		result.devices, result.status, result.ok = fetch_devices(access, reuse)
	case .Transfer:
		result.status, result.ok = transfer_playback(
			access,
			request.device_id,
			request.play,
			reuse,
		)
	case .Command:
		result.status, result.ok = send_command(
			access,
			request.command,
			request.command_value,
			request.command_state,
			reuse,
		)
	case .Play_Context:
		result.status, result.ok = play_on_device(
			access,
			request.device_id,
			request.context_uri,
			request.item_uri,
			request.play_uris[:],
			reuse,
		)
	case .Player_State:
		result.player, result.status, result.ok = fetch_player_state(access, reuse)
	}
}

// Dedicated Connect playback worker so transport commands never stall behind
// library detail, search, or release-feed fetches.
run_playback :: proc(pointer: rawptr) {
	context.logger = diagnostic.logger()
	client := (^Client)(pointer)
	reuse := http.open_handle()
	defer http.close_handle(reuse)
	for request in chan.recv(client.playback_requests) {
		defer free_all(context.temp_allocator)
		if sync.atomic_load(&client.cancel) {free_request(request); break}
		result := Result {
			request = request,
		}
		access, status := acquire_access_token(client, &client.shared_tokens)
		defer wipe_secret(&access)
		if status == 200 {
			execute_playback_request(access, request, &result, reuse)
		} else {
			result.status = status
		}
		_ = send(client, result)
	}
}

// The access token lives about an hour. Search and pagination fire long
// after startup, so they renew it on demand instead of failing with 401.
// A failed renewal fails the request with status -1, which callers retry.
// A rejected grant fails with 401 and is dropped, so retries cannot hammer
// the token endpoint; signing in again needs a new approval.
ensure_tokens :: proc(
	client: ^Client,
	tokens: ^oauth.Tokens,
	refresh: type_of(oauth.refresh) = oauth.refresh,
) -> (
	status: int,
) {
	if !oauth.expired(tokens^) {return 200}
	if sync.atomic_load(&client.cancel) {return -1}
	if tokens.refresh == "" {return 401}
	client_id, found := resolve_client_id()
	defer delete(client_id)
	if !found {return 401}
	grant := oauth.web_grant(client_id)
	fresh, result := refresh(tokens.refresh, grant)
	if result == .Rejected {
		log.warn("library refresh rejected; sign-in required")
		credential.clear(.Library)
		oauth.wipe_tokens(tokens)
		tokens.expires_at = time.time_add(time.now(), -time.Second)
		return 401
	}
	if result != .Authorized {return -1}
	oauth.wipe_tokens(tokens)
	tokens^ = fresh
	if len(fresh.refresh) > 0 {
		_ = credential.save(fresh.refresh, .Library)
	}
	return 200
}

// Consumes the request. Success and failure return the same owned input fields.
handle :: proc(
	client: ^Client,
	tokens, streaming: ^oauth.Tokens,
	request: Request,
	reuse: rawptr = nil,
) {
	log.debugf("library request=%v offset=%d", request.kind, request.offset)
	if request.kind == .Auth {free_request(request); return} 	// result-only
	result := Result {
		request = request,
	}
	defer send(client, result)
	if request.kind == .Release_Feed {
		read_release_feed(client, streaming, &result, reuse)
		return
	}
	if request.kind == .Detail && request.source == .Radio {
		if authorize_session(client, streaming, interactive = false) {
			result.detail, result.status, result.ok = read_radio(
				streaming.access,
				request.id,
				&client.cancel,
				reuse,
			)
		}
		return
	}
	// Playlist reads use the streaming grant, not Web API approval.
	native_playlist :=
		request.source == .Playlist &&
		(request.kind == .Detail || request.kind == .More) &&
		authorize_session(client, streaming, interactive = false)
	access: string
	defer wipe_secret(&access)
	if !native_playlist {
		status: int
		access, status = acquire_access_token(client, tokens)
		if status != 200 {result.status = status; return}
	}
	#partial switch request.kind {
	case .Index:
		if request.list != .Tracks && (request.offset == 0 || request.native) {
			result.page, result.status, result.ok = read_session_library(
				client,
				streaming,
				request,
				reuse,
				&result.retry_after,
			)
			log.debugf(
				"library v3 kind=%v order=%v offset=%d status=%d ok=%v rows=%d",
				request.list,
				request.order,
				request.offset,
				result.status,
				result.ok,
				len(result.page.items),
			)
		}
		// Never mix libraryV3 offsets with Web API offsets.
		if !result.ok && !request.native {
			// request.refresh replaces the UI snapshot, not fresh cached API bodies.
			result.page, result.status, result.ok = fetch_index(
				access,
				request.list,
				request.offset,
				request.cursor,
				reuse,
				&result.retry_after,
			)
		}
	case .Detail:
		if native_playlist {
			result.detail, result.status, result.ok = fetch_session_playlist_detail(
				streaming.access,
				request.id,
				reuse,
				request.refresh,
			)
		} else {
			result.detail, result.status, result.ok = fetch_detail(
				access,
				request.source,
				request.id,
				reuse = reuse,
				refresh = request.refresh,
			)
		}
		detail := &result.detail
		if result.ok && request.source == .Playlist && detail.rows_error == 403 {
			if allocator, arena_ok := init_arena(&detail.arena); arena_ok {
				rows, total, next, more, status, ok := read_session_playlist(
					client,
					streaming,
					request.id,
					0,
					allocator,
					reuse,
				)
				if ok {
					detail.rows, detail.total, detail.next_offset, detail.has_more =
						rows, total, next, more
					detail.rows_error = 0
				} else {
					detail.rows_error = status != 0 ? status : -1
				}
			}
		}
		if result.ok {
			if request.source == .Artist {read_artist_overview(client, streaming, detail, reuse)}
			if request.source == .Album {
				read_album_counts(client, streaming, request.id, 0, detail.rows[:], reuse)
			}
			detail.liked = request.saved
			if !request.saved &&
			   request.source not_in (bit_set[Source]{.Liked, .Radio}) &&
			   time.since(client.saved_at) >= 0 {
				liked, known := false, false
				saved_access := access
				owned_saved: string
				defer wipe_secret(&owned_saved)
				if saved_access == "" {
					owned_saved, _ = acquire_access_token(client, tokens)
					saved_access = owned_saved
				}
				if saved_access != "" {
					liked, known = fetch_saved(saved_access, request.source, request.id, reuse)
				}
				if known {
					detail.liked = liked
				} else {
					client.saved_at = time.time_add(time.now(), SAVED_CHECK_BACKOFF)
				}
			}
		}
	case .Queue_Album:
		result.detail, result.status, result.ok = fetch_detail(
			access,
			.Album,
			request.id,
			reuse = reuse,
		)
		detail := &result.detail
		allocator, arena_ok := init_arena(&detail.arena)
		if !arena_ok {result.ok = false; result.status = -1; return}
		for result.ok && detail.has_more {
			if sync.atomic_load(&client.cancel) {result.ok = false; result.status = -1; break}
			rows, _, next, more, status, ok := fetch_track_page(
				access,
				.Album,
				request.id,
				detail.next_offset,
				allocator,
				reuse = reuse,
			)
			if !ok || more && next <= detail.next_offset {
				result.ok = false
				result.status = status != 0 ? status : PLAYLIST_INVALID_RESPONSE
				break
			}
			append(&detail.rows, ..rows[:])
			detail.next_offset, detail.has_more = next, more
		}
	case .Like:
		uri :=
			request.item_uri != "" ? request.item_uri : library_uri(request.source, request.id, context.temp_allocator)
		result.status, result.ok = set_saved(access, uri, request.liked, reuse)
		if result.ok {
			if request.source == .Liked {
				invalidate_detail_page_cache(.Liked, LIKED_SONGS_ID, 0)
			} else if kind, known := source_kind(request.source); known {
				address := index_address(kind)
				defer delete(address)
				cache_remove("api", address)
				for order in Index_Order {
					cache_remove("api", library_v3_cache_key(kind, order, 0))
				}
			}
		}
	case .More:
		allocator, arena_ok := init_arena(&result.rows_arena)
		if !arena_ok {return}
		if request.source == .Artist {
			result.releases, result.total, result.next_offset, result.has_more, result.status, result.ok =
				fetch_artist_albums(
					access,
					request.id,
					request.offset,
					request.group,
					allocator,
					reuse,
				)
		} else if native_playlist {
			result.rows, result.total, result.next_offset, result.has_more, result.status, result.ok =
				fetch_playlist_rows(
					streaming.access,
					request.id,
					request.offset,
					allocator,
					reuse,
					request.refresh,
					expected_revision = request.revision,
				)
		} else {
			result.rows, result.total, result.next_offset, result.has_more, result.status, result.ok =
				fetch_track_page(
					access,
					request.source,
					request.id,
					request.offset,
					allocator,
					"",
					reuse,
					refresh = request.refresh,
				)
		}
		if request.source == .Playlist && !result.ok && result.status == 403 {
			result.rows, result.total, result.next_offset, result.has_more, result.status, result.ok =
				read_session_playlist(
					client,
					streaming,
					request.id,
					request.offset,
					allocator,
					reuse,
				)
		}
		if result.ok && request.source == .Album {
			read_album_counts(client, streaming, request.id, request.offset, result.rows[:], reuse)
		}
	case .Search:
		result.search_pages, result.status, result.ok = fetch_search(access, request.query, reuse)
	case .Me:
		result.me_id, result.status, result.ok = fetch_me(access, reuse)
	case .Devices, .Transfer, .Command, .Play_Context, .Player_State:
		execute_playback_request(access, request, &result, reuse)
	case .Add_To_Playlist:
		result.status, result.ok, result.total = add_playlist_entry(
			access,
			request.playlist_id,
			request.item_uri,
			reuse,
		)
	case .Remove_From_Playlist:
		uris := [?]string{request.item_uri}
		result.status, result.ok = edit_playlist_items(
			access,
			request.playlist_id,
			uris[:],
			reuse,
			remove = true,
		)
	}
}

run_covers :: proc(pointer: rawptr) {
	context.logger = diagnostic.logger()
	client := (^Client)(pointer)
	reuse := http.open_handle()
	defer http.close_handle(reuse)
	for request in chan.recv(client.cover_requests) {
		defer free_all(context.temp_allocator)
		defer delete(request.url)
		if sync.atomic_load(&client.cancel) {break}
		image: artwork.Image
		if artwork.valid_cover_url(request.url) {
			bytes, status, fetched := cover_get(request.url, reuse)
			defer delete(bytes)
			if fetched && status == 200 {
				image, _ = artwork.decode(bytes[:])
				if image ==
				   nil {cache_remove("cover", request.url)} else {artwork.round_corners(image)}
			}
		}
		diagnostic.cover_decode_result(image != nil)
		result := Cover_Result {
			key   = request.key,
			image = image,
		}
		if !chan.send(client.cover_results, result) {artwork.free_image(&result.image); continue}
		if client.wake != nil {client.wake(nil)}
	}
}

send :: proc(client: ^Client, result: Result) -> bool {
	if chan.send(client.results, result) {
		if client.wake != nil {client.wake(nil)}
		return true
	}
	free_result(result)
	return false
}

free_result :: proc(result: Result) {
	local := result
	free_page(&local.page)
	free_detail(&local.detail)
	destroy_arena(&local.rows_arena)
	free_search_pages(&local.search_pages)
	free_request(local.request)
	delete(local.me_id)
	free_devices(local.devices)
	free_player_state(local.player)
}

start :: proc(client: ^Client, orders: [Kind]Index_Order = {}) -> (ok: bool) {
	if client.worker != nil {return true}
	cache_init()
	client.cancel, client.failed = false, false
	id, found := resolve_client_id()
	delete(id)
	if !found {
		client.state = .Missing_Client_ID
		return false
	}
	// Partial startup uses the same teardown as a normal stop.
	defer if !ok {stop_workers(client); client.state = .Failed}
	allocation: runtime.Allocator_Error
	client.requests, allocation = chan.create_buffered(chan.Chan(Request), 8, context.allocator)
	if allocation != nil {return false}
	client.playback_requests, allocation = chan.create_buffered(
		chan.Chan(Request),
		16,
		context.allocator,
	)
	if allocation != nil {return false}
	client.results, allocation = chan.create_buffered(chan.Chan(Result), 8, context.allocator)
	if allocation != nil {return false}
	client.cover_requests, allocation = chan.create_buffered(
		chan.Chan(Cover_Request),
		32,
		context.allocator,
	)
	if allocation != nil {return false}
	client.cover_results, allocation = chan.create_buffered(
		chan.Chan(Cover_Result),
		32,
		context.allocator,
	)
	if allocation != nil {return false}
	client.worker = thread.create_and_start_with_data(client, run)
	if client.worker == nil {return false}
	client.playback_worker = thread.create_and_start_with_data(client, run_playback)
	if client.playback_worker == nil {return false}
	for &worker in client.cover_workers {
		worker = thread.create_and_start_with_data(client, run_covers)
		if worker == nil {return false}
	}
	log.info("library and cover workers started")
	client.state = .Authorizing
	client.index_order = orders
	client.remaining_initial = 3
	for kind in ([]Kind{Kind.Playlists, Kind.Albums, Kind.Artists}) {
		// Paint the cached source, then let the worker replace the snapshot.
		page, cached := cached_library_v3(kind, orders[kind])
		if !cached {page, _, cached = fetch_index("", kind, cache_only = true)}
		if cached {adopt_index_page(client, kind, page)}
		client.pending[kind] = true
		_ = chan.send(
			client.requests,
			Request{kind = .Index, list = kind, order = orders[kind], refresh = true},
		)
	}
	// The account id tells owned playlists from followed ones for the picker.
	_ = chan.send(client.requests, Request{kind = .Me})
	return true
}

// Spotify answers request bursts with 429 on a rolling window, and every paged
// read counts against it, so pages are spaced out. A rejected page waits for
// the server's Retry-After or a doubling backoff instead of poisoning the
// client, which would also stop cover loading and search.
PAGE_INTERVAL :: 400 * time.Millisecond
PAGE_RATE_LIMIT_BACKOFF :: 2 * time.Second
PAGE_RETRY_BACKOFF :: 500 * time.Millisecond
// /me/library/contains shares a quota bucket with the album and artist tabs,
// so a failed check backs off instead of firing on every page open.
SAVED_CHECK_BACKOFF :: 5 * time.Minute
RATE_LIMIT_STEPS :: 4
PAGE_RETRY_STEPS :: 6
// A placeholder only appears when a fetch is actually slow: a cached page
// lands within a frame or two and must not flash "Loading tracks...".
DETAIL_LOADING_DELAY :: 150 * time.Millisecond

rate_limit_delay :: proc(client: ^Client, retry_after: int) -> time.Duration {
	client.rate_limited = min(client.rate_limited + 1, RATE_LIMIT_STEPS)
	if retry_after > 0 {return time.Duration(retry_after) * time.Second}
	return PAGE_RATE_LIMIT_BACKOFF * time.Duration(1 << (client.rate_limited - 1))
}

retry_delay :: proc(client: ^Client) -> time.Duration {
	client.page_failures = min(client.page_failures + 1, PAGE_RETRY_STEPS)
	return PAGE_RETRY_BACKOFF * time.Duration(1 << (client.page_failures - 1))
}

more :: proc(client: ^Client, kind: Kind) {
	if client.worker == nil || client.state != .Ready {return}
	i := kind
	page := &client.pages[i]
	// A page that never loaded keeps has_more false; ask again instead of
	// treating the tab as finished.
	if page.ready && !page.has_more {return}
	if client.pending[i] || time.since(client.page_at) < 0 {return}
	request := Request {
		kind   = .Index,
		list   = kind,
		offset = page.next_offset,
		cursor = strings.clone(page.cursor),
		order  = client.index_order[i],
		native = page.native,
	}
	if queue_request(client, &request) {
		client.pending[i] = true
		client.page_at = time.time_add(time.now(), PAGE_INTERVAL)
	}
}

adopt_index_page :: proc(client: ^Client, kind: Kind, page: Page) {
	destination := &client.pages[kind]
	free_page(destination)
	destination^ = page
	if kind == .Playlists {ensure_liked_songs_card(destination)}
	client.pages_dirty[kind] = true
}

set_index_order :: proc(client: ^Client, kind: Kind, order: Index_Order) {
	if kind == .Tracks || client.index_order[kind] == order {return}
	client.index_order[kind] = order
	// Paint any cached libraryV3 snapshot immediately, then let the worker serve
	// fresh cache or fetch page 0 for the new server-side sort order.
	if page, cached := cached_library_v3(kind, order); cached {
		adopt_index_page(client, kind, page)
	}
	request := Request {
		kind    = .Index,
		list    = kind,
		order   = order,
		replace = true,
	}
	if queue_request(client, &request) {
		client.pending[kind] = true
	}
}

open_detail :: proc(client: ^Client, source: Source, id: string, preview: Entry) -> bool {
	if len(id) == 0 || source == .Radio && !valid_radio_id(id) {return false}
	client.release_feed.open = false
	// A playlist or Liked Songs changed by a write re-fetches in the background,
	// while still opening from warm cache so the list never blanks.
	playlist_stale := source == .Playlist && id == client.stale_playlist
	stale := playlist_stale || source == .Liked && client.stale_liked
	if len(client.stale_playlist) > 0 && !playlist_stale {
		delete(client.stale_playlist)
		client.stale_playlist = ""
	}
	saved := preview.saved || in_library(client, source, id)
	// A page left minutes ago reopens with its rows in place: no request,
	// no paging chain, and the banked scroll offset applies at once.
	if !stale && detail_buffer_take(client, source, id, preview, saved) {return true}
	request := Request {
		kind    = .Detail,
		source  = source,
		id      = strings.clone(id),
		saved   = saved,
		refresh = stale,
	}
	queue_request(client, &request) or_return
	// Clone before releasing the current detail: discography cards can borrow
	// their strings from that arena. Keep the card cover through hero loading.
	next: Detail
	warm: Detail
	warm_ok := false
	if source == .Playlist {
		warm, _, warm_ok = fetch_session_playlist_detail("", id, cache_only = true)
	}
	if !warm_ok &&
	   source != .Radio {warm, _, warm_ok = fetch_detail("", source, id, cache_only = true)}
	if warm_ok && warm.rows_error == 0 {
		// The page is already on disk, so it opens with its rows in place.
		// The queued request above still revalidates it in the background.
		if source == .Album {
			_ = fetch_album_counts("", id, 0, warm.rows[:], nil, nil, cache_only = true)
		}
		if source == .Artist {
			warm.header_pending = !fetch_artist_overview(
				"",
				&warm,
				"",
				nil,
				nil,
				cache_only = true,
			)
		}
		next = warm
		if allocator, arena_ok := init_arena(&next.arena); arena_ok {
			next.image_preview = strings.clone(preview.image, allocator)
		}
	} else {
		if warm_ok {free_detail(&warm)}
		if allocator, arena_ok := init_arena(&next.arena); arena_ok {
			next.ready = true
			next.header_pending = true
			next.source = source
			next.id = strings.clone(id, allocator)
			next.name = strings.clone(preview.name, allocator)
			next.subtitle = strings.clone(preview.subtitle, allocator)
			next.year = strings.clone(preview.year, allocator)
			next.image = strings.clone(preview.image, allocator)
			// The placeholder URLs share one arena-owned string.
			next.image_preview, next.image_small = next.image, next.image
			next.total = preview.total
			switch source {
			case .Playlist, .Liked:
				next.label = strings.clone("Playlist", allocator)
			case .Album:
				next.label = strings.clone("Album", allocator)
			case .Artist:
				next.label = strings.clone("Artist", allocator)
			case .Radio:
				next.label = "Radio"
				if next.name == "" {
					next.name = strings.has_prefix(id, "artist:") ? "Artist Radio" : "Song Radio"
				}
			}
		}
	}
	next.liked = saved
	next.generation = client.detail.generation + 1
	request_id := strings.clone(id)
	detail_buffer_stash(client)
	move_detail(&client.detail, &next)
	delete(client.detail_request_id)
	client.detail_request_id = request_id
	client.detail_request_source = source
	client.detail_loading = true
	client.detail_loading_at = time.time_add(time.now(), DETAIL_LOADING_DELAY)
	client.detail_error = 0
	return true
}

// Drops one row from the open detail by URI after the server confirmed the
// removal, so the list reflects it at once instead of after a full re-fetch.
remove_detail_row :: proc(client: ^Client, uri: string) -> bool {
	if !client.detail.ready || len(uri) == 0 {return false}
	for row, index in client.detail.rows {
		if row.uri != uri {continue}
		if len(client.detail.pages) > 0 {
			remove_page_slot(&client.detail, index)
		} else {
			ordered_remove(&client.detail.rows, index)
			if client.detail.next_offset > 0 {client.detail.next_offset -= 1}
		}
		if client.detail.total > 0 {client.detail.total -= 1}
		client.detail.revision = ""
		return true
	}
	return false
}

@(private)
remove_page_slot :: proc(detail: ^Detail, index: int) {
	page := index / DETAIL_PAGE_SIZE
	if page >= len(detail.pages) || !detail.pages[page].loaded {return}
	base := page * DETAIL_PAGE_SIZE
	end := min(base + detail.pages[page].count, len(detail.rows))
	if index < base || index >= end {return}
	copy(detail.rows[index:end - 1], detail.rows[index + 1:end])
	detail.rows[end - 1] = {}
	detail.pages[page].count -= 1
}

@(private)
invalidate_detail_page_cache :: proc(source: Source, id: string, offset: int) {
	if address, ok := track_page_address(source, id, offset); ok {
		cache_remove("api", address)
		delete(address)
	}
	if source == .Playlist {
		for prefix in ([]string{"ap-playlist-window", "ap-playlist-meta"}) {
			key := playlist_cache_key(prefix, id, offset)
			cache_remove("api", key)
			delete(key)
		}
	}
}

// Cold previews show loading at once. Known headers keep the short delay;
// pagination keeps existing rows instead of replacing them with a placeholder.
detail_loading_visible :: proc(client: ^Client) -> bool {
	if !client.detail_loading {return false}
	if client.detail.header_pending {return true}
	if time.since(client.detail_loading_at) < 0 {return false}
	return len(client.detail.rows) == 0 && !detail_has_discography(client.detail)
}

// Queue an add or removal. One pending write prevents a second write while
// the worker waits for server confirmation. Albums are resolved before adds.
queue_playlist_write :: proc(
	client: ^Client,
	playlist_id, playlist_name, item_uri: string,
	remove: bool = false,
) -> bool {
	if len(playlist_id) == 0 || len(item_uri) == 0 || client.write_pending {return false}
	request := Request {
		kind          = remove ? .Remove_From_Playlist : .Add_To_Playlist,
		playlist_id   = strings.clone(playlist_id),
		playlist_name = strings.clone(playlist_name),
		item_uri      = strings.clone(item_uri),
	}
	queue_request(client, &request) or_return
	client.write_pending = true
	return true
}

// Queues a Connect playback transfer to one device. Play starts it
// there when true, otherwise the current play state carries over. One
// transfer at a time; a playlist write in flight also blocks it.
transfer_to_device :: proc(client: ^Client, device_id: string, play: bool) -> bool {
	if len(device_id) == 0 || client.write_pending || client.transfer_pending {return false}
	request := Request {
		kind      = .Transfer,
		device_id = strings.clone(device_id),
		play      = play,
	}
	queue_request(client, &request) or_return
	client.transfer_pending = true
	return true
}

// Queues one player command at the API-active device. Fire-and-forget:
// the worker answers with a Command result that only reaches the log.
// A full request channel drops the send, which throttles volume drags.
// Starts playback of a context (album/playlist/artist + optional track offset)
// or a list of track URIs on the target (or active) Connect device.
play_context :: proc(
	client: ^Client,
	device_id, context_uri, offset_uri: string,
	uris: []string = nil,
) -> bool {
	cloned_uris: [dynamic]string
	if len(uris) > 0 {
		cloned_uris = make([dynamic]string, 0, min(len(uris), 100))
		for u in uris[:min(len(uris), 100)] {append(&cloned_uris, strings.clone(u))}
	}
	request := Request {
		kind        = .Play_Context,
		device_id   = strings.clone(device_id),
		context_uri = strings.clone(context_uri),
		item_uri    = strings.clone(offset_uri),
		play_uris   = cloned_uris,
	}
	return queue_request(client, &request)
}

send_player_command :: proc(
	client: ^Client,
	command: Command,
	value: int = 0,
	state: string = "",
) -> bool {
	request := Request {
		kind          = .Command,
		command       = command,
		command_value = value,
		command_state = strings.clone(state),
	}
	queue_request(client, &request) or_return
	return true
}

queue_album :: proc(client: ^Client, uri: string) -> bool {
	if !strings.has_prefix(uri, "spotify:album:") {return false}
	id := uri[len("spotify:album:"):]
	if !safe_id(id) {return false}
	request := Request {
		kind   = .Queue_Album,
		source = .Album,
		id     = strings.clone(id),
	}
	return queue_request(client, &request)
}

like_pending :: proc(client: ^Client, source: Source, id: string) -> bool {
	for pending in client.likes_pending {
		if pending.source == source && pending.id == id {return true}
	}
	return false
}

// A Like result updates the detail and library after confirmation.
toggle_like :: proc(
	client: ^Client,
	source: Source,
	id: string,
	liked: bool,
	item_uri: string = "",
) -> bool {
	if source == .Radio || len(id) == 0 || like_pending(client, source, id) {return false}
	request := Request {
		kind     = .Like,
		source   = source,
		id       = strings.clone(id),
		item_uri = strings.clone(item_uri),
		liked    = liked,
	}
	queue_request(client, &request) or_return
	append(&client.likes_pending, {source, strings.clone(id)})
	return true
}

// Save or remove one track in Liked Songs via /v1/me/library.
toggle_track_like :: proc(client: ^Client, track_uri: string, liked: bool) -> bool {
	if !strings.has_prefix(track_uri, "spotify:track:") {return false}
	id := track_uri[len("spotify:track:"):]
	if !safe_id(id) {return false}
	return toggle_like(client, .Liked, id, liked, track_uri)
}

// Keeps the synthetic Liked Songs card in the Playlists grid so it opens,
// pins, and restores like any other playlist.
ensure_liked_songs_card :: proc(page: ^Page) {
	for entry in page.items {
		if entry.uri == LIKED_SONGS_URI {return}
	}
	allocator, arena_ok := init_arena(&page.arena)
	if !arena_ok {return}
	if page.items.allocator.procedure == nil {page.items.allocator = allocator}
	inject_at(
		&page.items,
		0,
		Entry {
			name = strings.clone("Liked Songs", allocator),
			uri = strings.clone(LIKED_SONGS_URI, allocator),
			subtitle = strings.clone("Playlist", allocator),
			saved = true,
			library_order = min(int) / 2,
		},
	)
}

// Queues a Connect device list refresh. The worker answers with a
// Devices result that replaces the client's list; failures keep the old.
refresh_devices :: proc(client: ^Client) -> bool {
	if client.devices_pending {return true}
	request := Request {
		kind = .Devices,
	}
	if !queue_request(client, &request) {
		client.devices_error = true
		return false
	}
	client.devices_pending = true
	client.devices_error = false
	return true
}

// Queues a playback-state poll for the API-active device. The worker
// answers with a Player_State result that refreshes the remote footer.
refresh_player_state :: proc(client: ^Client) -> bool {
	if client.player_state_pending {return false}
	request := Request {
		kind = .Player_State,
	}
	queue_request(client, &request) or_return
	client.player_state_pending = true
	return true
}

// Keeps the sidebar grids in step with hero heart toggles. Unlike drops
// the card; like appends one built from the open detail, stamped now so a
// just-added collection sorts first. Anything else surfaces on the next
// full load.
in_library :: proc(client: ^Client, source: Source, id: string) -> bool {
	kind, ok := source_kind(source)
	if !ok {return false}
	uri := library_uri(source, id, context.temp_allocator)
	for entry in client.pages[kind].items {
		if entry.uri == uri {return true}
	}
	return false
}

sync_library_membership :: proc(client: ^Client, source: Source, id: string, liked: bool) {
	if client.prev_detail.ready &&
	   client.prev_detail.source == source &&
	   client.prev_detail.id == id {
		client.prev_detail.liked = liked
	}
	kind, ok := source_kind(source)
	if !ok {return}
	uri := library_uri(source, id)
	if len(uri) == 0 {return}
	defer delete(uri)
	page := &client.pages[kind]
	allocator, arena_ok := init_arena(&page.arena)
	if !arena_ok {return}
	if page.items.allocator.procedure == nil {page.items.allocator = allocator}
	if liked {
		for entry in page.items {if entry.uri == uri {return}}
		if client.detail.source != source || client.detail.id != id {
			if source == .Album {
				for release in client.release_feed.items {
					if release.entry.uri != uri {continue}
					insert_saved_entry(page, clone_entry(release.entry, allocator))
					client.pages_dirty[kind] = true
					return
				}
			}
			return
		}
		insert_saved_entry(page, clone_detail_entry(client.detail, uri, allocator))
		client.pages_dirty[kind] = true
	} else {
		for entry, index in page.items {
			if entry.uri != uri {continue}
			ordered_remove(&page.items, index)
			page.total = max(0, page.total - 1)
			return
		}
	}
}

insert_saved_entry :: proc(page: ^Page, entry: Entry) {
	entry := entry
	page.local_order -= 1
	entry.library_order = page.local_order
	entry.saved = true
	inject_at(&page.items, 0, entry)
	page.total += 1
}

source_kind :: proc(source: Source) -> (kind: Kind, ok: bool) {
	switch source {
	case .Playlist:
		return .Playlists, true
	case .Album:
		return .Albums, true
	case .Artist:
		return .Artists, true
	case .Liked, .Radio:
		return .Playlists, false
	}
	return .Playlists, false
}

// The page being left keeps its rows for the trip back: playlist to
// artist and back replays zero requests while the buffer stays fresh.
detail_buffer_stash :: proc(client: ^Client) {
	outgoing := &client.detail
	if !outgoing.ready ||
	   client.detail_error != 0 ||
	   outgoing.rows_error != 0 ||
	   detail_discography_error(outgoing^) {return}
	if len(outgoing.rows) == 0 && !detail_has_discography(outgoing^) {return}
	move_detail(&client.prev_detail, outgoing)
	client.prev_at = time.now()
}

detail_buffer_take :: proc(
	client: ^Client,
	source: Source,
	id: string,
	preview: Entry,
	saved: bool = false,
) -> bool {
	prev := &client.prev_detail
	if !prev.ready || prev.source != source || prev.id != id {return false}
	if prev.rows_error != 0 || detail_discography_error(prev^) {return false}
	if len(prev.rows) == 0 && !detail_has_discography(prev^) {return false}
	if time.since(client.prev_at) >= PAGE_TTL {return false}
	if preview.total > 0 && prev.total > 0 && preview.total != prev.total {return false}
	// Take first, then bank the outgoing page: the other order would free
	// the buffered rows while stashing over them and break ping-pong trips.
	outgoing := client.detail
	client.detail = {}
	move_detail(&client.detail, prev)
	move_detail(prev, &outgoing)
	client.prev_at = time.now()
	client.detail.liked = saved || client.detail.liked
	if allocator, arena_ok := init_arena(&client.detail.arena); arena_ok {
		client.detail.image_preview = strings.clone(preview.image, allocator)
	}
	client.detail.generation += 1
	delete(client.detail_request_id)
	client.detail_request_id = strings.clone(id)
	client.detail_request_source = source
	client.detail_loading = false
	client.detail_error = 0
	return true
}

clear_detail :: proc(client: ^Client) {
	client.release_feed.open = false
	detail_buffer_stash(client)
	free_detail(&client.detail)
	delete(client.detail_request_id)
	client.detail_request_id = ""
	client.detail_loading = false
	client.detail_error = 0
}

// A page already on disk costs no quota, so cached pages chain back to
// back while network pages keep their pacing between fetches.
detail_page_fresh :: proc(
	source: Source,
	id: string,
	offset: int,
	group: Album_Group = .Album,
) -> bool {
	switch source {
	case .Radio:
		return false
	case .Artist:
		address := artist_albums_address(id, offset, group)
		defer delete(address)
		return cache_fresh("api", address, PAGE_TTL)
	case .Liked, .Album:
		address, ok := track_page_address(source, id, offset)
		if !ok {return false}
		defer delete(address)
		return cache_fresh("api", address, PAGE_TTL)
	case .Playlist:
		address, ok := track_page_address(.Playlist, id, offset)
		if !ok {return false}
		defer delete(address)
		if cache_fresh("api", address, PAGE_TTL) {return true}
		window_key := playlist_cache_key("ap-playlist-window", id, offset)
		defer delete(window_key)
		meta_key := playlist_cache_key("ap-playlist-meta", id, offset)
		defer delete(meta_key)
		return cache_fresh("api", window_key, PAGE_TTL) && cache_fresh("api", meta_key, PAGE_TTL)
	}
	return false
}

more_rows :: proc(client: ^Client, group: Album_Group = .Album, target_offset: int = -1) -> bool {
	if client.detail_loading || !client.detail.has_more {return false}
	if len(client.detail.id) == 0 {return false}
	// Page the requested artist section, not hidden albums before singles.
	offset := client.detail.next_offset
	if client.detail.source == .Artist {
		section := detail_release_group(&client.detail, group)
		if !section.has_more {return false}
		offset = section.next_offset
	} else if target_offset >= 0 {
		offset = target_offset
	}
	// Native session playlists read over spclient, not the shared Web API quota,
	// so only pace Web API sources (existing failure/429 backoffs still apply).
	paced := client.detail.source != .Playlist
	fresh := detail_page_fresh(client.detail.source, client.detail.id, offset, group)
	if !fresh && time.since(client.page_at) < 0 {return false}
	request := Request {
		kind     = .More,
		source   = client.detail.source,
		id       = strings.clone(client.detail.id),
		offset   = offset,
		group    = group,
		refresh  = client.detail.source == .Playlist && client.detail.id == client.stale_playlist,
		revision = strings.clone(client.detail.revision),
	}
	queue_request(client, &request) or_return
	client.detail_loading = true
	client.detail_loading_at = time.time_add(time.now(), DETAIL_LOADING_DELAY)
	if paced && !fresh {client.page_at = time.time_add(time.now(), PAGE_INTERVAL)}
	return true
}

// Queue a catalog search. Only the latest request applies; rapid typing
// cannot repopulate the grid with an older query. Returns false when the
// library is not ready or the query is empty.
search :: proc(client: ^Client, query: string) -> bool {
	if client.worker == nil || client.state != .Ready {return false}
	trimmed := strings.trim_space(query)
	if len(trimmed) == 0 || len(trimmed) > 256 {return false}
	client.search_serial += 1
	request := Request {
		kind   = .Search,
		query  = strings.clone(trimmed),
		serial = client.search_serial,
	}
	queue_request(client, &request) or_return
	client.search_loading = true
	client.search_error = 0
	return true
}

// Drop results and invalidate any search still on the worker.
clear_search :: proc(client: ^Client) {
	client.search_serial += 1
	free_search_pages(&client.search_pages)
	delete(client.search_query)
	client.search_query = ""
	client.search_loading = false
	client.search_error = 0
}

request_cover :: proc(client: ^Client, url: string, key: u64) -> bool {
	if client.cover_workers[0] == nil || client.state != .Ready || len(url) == 0 {return false}
	request := Cover_Request {
		url = strings.clone(url),
		key = key,
	}
	if !chan.try_send(client.cover_requests, request) {
		delete(request.url)
		return false
	}
	client.covers_pending += 1
	return true
}

take_cover :: proc(client: ^Client) -> (cover: Cover_Result, ok: bool) {
	if len(client.cover_queue) == 0 {return}
	cover = pop(&client.cover_queue)
	return cover, true
}

// on_result borrows each response before apply updates the client and frees it.
poll :: proc(
	client: ^Client,
	on_result: proc(result: ^Result, user_data: rawptr) = nil,
	user_data: rawptr = nil,
) -> bool {
	changed := false
	for result in chan.try_recv(client.results) {
		changed = true
		local := result
		if on_result != nil {on_result(&local, user_data)}
		apply(client, local)
	}
	for result in chan.try_recv(client.cover_results) {
		changed = true
		client.covers_pending = max(0, client.covers_pending - 1)
		append(&client.cover_queue, result)
	}
	return changed
}

apply :: proc(client: ^Client, result: Result) {
	local := result
	defer free_result(local)
	defer {
		// A cached fallback can hide a 429 from the result status. The shared
		// HTTP deadline still applies to the next uncached page.
		resume := http.web_api_resume_at()
		if time.diff(client.page_at, resume) > 0 {client.page_at = resume}
	}
	switch local.kind {
	case .Index:
		if local.order != client.index_order[local.list] {return}
		if !local.ok {
			client.pending[local.list] = false
			client.last_http_status = local.status
			diagnostic.result(
				fmt.tprintf("index-%v", local.list),
				false,
				local.status,
				0,
				0,
				false,
			)
			switch {
			case local.status == 429:
				delay := rate_limit_delay(client, local.retry_after)
				client.page_at = time.time_add(time.now(), delay)
				log.warnf(
					"library rate limited retry-after=%ds backoff-ms=%d",
					local.retry_after,
					int(delay / time.Millisecond),
				)
			case local.status >= 500 || local.status <= 0:
				client.page_at = time.time_add(time.now(), retry_delay(client))
			case:
				// An authorization problem (401, 403) stops the session until
				// sign-in is fixed; everything else retries after the backoff.
				client.failed = true
				client.state = .Failed
				return
			}
			// A failed initial load still counts as attempted, so the tab can
			// leave the loading state and ask again later.
			if client.remaining_initial > 0 {client.remaining_initial -= 1}
			client.state = client.remaining_initial > 0 ? .Loading : .Ready
			return
		}
		i := local.list
		client.pending[i] = false
		client.rate_limited, client.page_failures = 0, 0
		if client.remaining_initial > 0 {client.remaining_initial -= 1}
		destination := &client.pages[i]
		log.debugf(
			"library page merge: kind=%v existing=%d incoming=%d capacity=%d",
			local.list,
			len(destination.items),
			len(local.page.items),
			cap(destination.items),
		)
		// Initial loads, revalidations, and sort switches replace the page;
		// later pages append.
		if !destination.ready || local.refresh || local.replace {
			free_page(destination)
			destination^ = local.page // arena ownership moves to the client
			local.page = {}
			if i == .Playlists {ensure_liked_songs_card(destination)}
		} else {
			// Grow in the owned arena without moving existing strings.
			allocator, arena_ok := init_arena(&destination.arena)
			if !arena_ok {return}
			if destination.items.allocator.procedure ==
			   nil {destination.items.allocator = allocator}
			for entry in local.page.items {
				copy := clone_entry(entry, allocator)
				copy.library_order += destination.next_offset
				append(&destination.items, copy)
			}
			destination.cursor = strings.clone(local.page.cursor, allocator)
			destination.native = local.page.native
			destination.has_more = local.page.has_more
			// Web API artist cursor pages report only their own row count;
			// libraryV3 artist pages report absolute offsets.
			if i == .Artists && !local.page.native {
				destination.next_offset += local.page.next_offset
			} else {
				destination.next_offset = local.page.next_offset
			}
			destination.total = local.page.total
		}
		diagnostic.result(
			fmt.tprintf("index-%v", local.list),
			local.ok,
			local.status,
			len(destination.items),
			destination.total,
			destination.has_more,
		)
		client.pages_dirty[local.list] = true
		if client.detail.ready &&
		   !client.detail.liked &&
		   in_library(client, client.detail.source, client.detail.id) {
			client.detail.liked = true
		}
		client.state = client.failed ? .Failed : client.remaining_initial > 0 ? .Loading : .Ready
	case .Release_Feed:
		apply_releases(client, &local)
	case .Queue_Album: // Consumed by the UI without replacing the visible detail.
	case .Auth:
		client.state = local.auth == .Missing_Client_ID ? .Missing_Client_ID : .Sign_In_Failed
	case .Detail:
		if local.source != client.detail_request_source ||
		   local.id != client.detail_request_id {return}
		client.detail_loading = false
		if !local.ok {
			client.detail.header_pending = false
			client.last_http_status = local.status
			client.detail_error = local.status != 0 ? local.status : -1
			if local.status == 401 && local.source != .Radio {client.state = .Failed}
			diagnostic.result("detail", false, local.status, 0, 0, false)
			return
		}
		diagnostic.result(
			"detail",
			local.ok,
			local.ok ? 200 : local.status,
			len(local.detail.rows),
			local.detail.total,
			local.detail.has_more,
		)
		// The metadata response can arrive before its larger cover. Keep the
		// selected card's cover alive in the incoming arena until texture upload.
		if allocator, arena_ok := init_arena(&local.detail.arena); arena_ok {
			local.detail.image_preview = strings.clone(client.detail.image_preview, allocator)
			if local.source == .Radio {
				local.detail.name = strings.clone(client.detail.name, allocator)
				local.detail.image, local.detail.image_small =
					local.detail.image_preview, local.detail.image_preview
			}
		}
		if !local.detail.liked && in_library(client, local.source, local.id) {
			local.detail.liked = true
		}
		move_detail(&client.detail, &local.detail)
		// The changed playlist now matches the server again, so later opens and
		// pages can use the cache instead of bypassing it forever.
		if client.detail.source == .Playlist && client.detail.id == client.stale_playlist {
			delete(client.stale_playlist)
			client.stale_playlist = ""
		}
		if client.detail.source == .Liked {client.stale_liked = false}
	case .Like:
		for pending, index in client.likes_pending {
			if pending.source != local.source || pending.id != local.id {continue}
			delete(pending.id)
			unordered_remove(&client.likes_pending, index)
			break
		}
		if !local.ok {
			client.last_http_status = local.status
			diagnostic.result("like", false, local.status, 0, 0, false)
			return
		}
		diagnostic.result("like", true, local.status, 0, 0, false)
		if local.source == .Liked {
			client.stale_liked = true
			if client.prev_detail.source == .Liked {free_detail(&client.prev_detail)}
			if !local.liked && client.detail.source == .Liked {
				_ = remove_detail_row(client, local.item_uri)
			}
			return
		}
		if local.source == client.detail.source && local.id == client.detail.id {
			client.detail.liked = local.liked
		}
		sync_library_membership(client, local.source, local.id, local.liked)
		if local.source == .Album {
			for &release in client.release_feed.items {
				if strings.has_suffix(
					release.entry.uri,
					local.id,
				) {release.entry.saved = local.liked}
			}
		}
	case .More:
		if local.source == client.detail.source && local.id == client.detail.id {
			client.detail_loading = false
			if !local.ok {
				if local.status == 429 {
					client.page_at = time.time_add(
						time.now(),
						rate_limit_delay(client, local.retry_after),
					)
				} else if local.status >= 500 ||
				   local.status <= 0 && local.status != PLAYLIST_AUTH_REQUIRED {
					client.page_at = time.time_add(time.now(), retry_delay(client))
				} else {
					// Transient failures wait out the backoff instead of spending
					// a retry and giving up on the rest of the page.
					client.detail.more_failures += 1
					if client.detail.more_failures >= 3 {client.detail.has_more = false}
				}
				if local.source == .Artist {
					group := detail_release_group(&client.detail, local.group)
					group.error = local.status != 0 ? local.status : -1
					if client.detail.more_failures >= 3 {group.has_more = false}
					sync_artist_totals(&client.detail)
				}
			}
			if local.ok && client.detail.ready {
				client.detail.more_failures = 0
				client.rate_limited, client.page_failures = 0, 0
				allocator, arena_ok := init_arena(&client.detail.arena)
				if !arena_ok {return}
				if local.source == .Artist {
					group := detail_release_group(&client.detail, local.group)
					if group.items.allocator.procedure == nil {group.items.allocator = allocator}
					for release in local.releases {
						append(&group.items, clone_entry(release, allocator))
					}
					group.error = 0
					group.total = local.total
					group.next_offset = local.next_offset
					group.has_more = local.has_more
					sync_artist_totals(&client.detail)
				} else if local.offset == 0 &&
				   len(client.detail.pages) == 0 &&
				   len(client.detail.rows) > 0 {
					for row in local.rows {append(&client.detail.rows, clone_row(row, allocator))}
					client.detail.total = local.total
					client.detail.next_offset = local.next_offset
					client.detail.has_more = local.has_more
					client.detail.rows_version += 1
				} else {
					merge_detail_page(
						&client.detail,
						local.offset,
						local.rows[:],
						local.total,
						local.has_more,
						allocator,
					)
				}
			}
			diagnostic.result(
				"more",
				local.ok,
				local.status,
				len(client.detail.rows),
				client.detail.total,
				client.detail.has_more,
			)
		}
	case .Search:
		if local.serial != client.search_serial {return}
		client.search_loading = false
		if !local.ok {
			client.search_error = local.status
			free_search_pages(&client.search_pages)
			delete(client.search_query)
			client.search_query = ""
			diagnostic.result("search", false, local.status, 0, 0, false)
			return
		}
		free_search_pages(&client.search_pages)
		for kind in Kind {
			client.search_pages[kind] = local.search_pages[kind]
			local.search_pages[kind] = {}
		}
		delete(client.search_query)
		client.search_query = local.query
		local.query = ""
		diagnostic.result("search", local.ok, local.status, 0, 0, false)
	case .Me:
		log.debugf(
			"library me status=%d ok=%v has_id=%v",
			local.status,
			local.ok,
			len(local.me_id) > 0,
		)
		if !local.ok {return}
		delete(client.me_id)
		client.me_id = local.me_id
		local.me_id = ""
	case .Devices:
		client.devices_pending = false
		client.devices_error = !local.ok
		log.debugf(
			"library devices status=%d ok=%v count=%d",
			local.status,
			local.ok,
			len(local.devices),
		)
		if !local.ok {return}
		free_devices(client.devices)
		client.devices = local.devices
		local.devices = nil
	case .Transfer:
		log.debugf("library transfer status=%d ok=%v", local.status, local.ok)
		client.transfer_pending = false
	case .Command:
		log.debugf("library command=%v status=%d ok=%v", local.command, local.status, local.ok)
	case .Play_Context:
		log.debugf("library play_context status=%d ok=%v", local.status, local.ok)
	case .Player_State:
		client.player_state_pending = false
		if local.ok || local.status == 204 {
			free_player_state(client.remote)
			client.remote = local.player
			local.player = {}
		}
	case .Add_To_Playlist, .Remove_From_Playlist:
		removed := local.kind == .Remove_From_Playlist
		client.write_pending = false
		client.write_ok = local.ok
		client.write_partial = !local.ok && local.total > 0
		client.write_removed = removed
		delete(client.write_name)
		client.write_name = local.playlist_name
		local.playlist_name = ""
		if local.ok || local.total > 0 {
			delete(client.stale_playlist)
			client.stale_playlist = strings.clone(local.playlist_id)
			if removed &&
			   local.ok &&
			   client.detail.source == .Playlist &&
			   client.detail.id == local.playlist_id {
				_ = remove_detail_row(client, local.item_uri)
			}
		}
		verb := removed ? "remove-from-playlist" : "add-to-playlist"
		log.debugf("library %s ok=%v status=%d", verb, local.ok, local.status)
		diagnostic.result(verb, local.ok, local.status, 0, 0, false)
	}
}

stop_workers :: proc(client: ^Client) {
	sync.atomic_store(&client.cancel, true)
	chan.close(client.requests)
	chan.close(client.playback_requests)
	chan.close(client.results)
	chan.close(client.cover_requests)
	chan.close(client.cover_results)
	if client.worker != nil {thread.destroy(client.worker)}
	if client.playback_worker != nil {thread.destroy(client.playback_worker)}
	for worker in client.cover_workers {
		if worker == nil {continue}
		thread.destroy(worker)
	}
	for request in chan.try_recv(client.requests) {free_request(request)}
	for request in chan.try_recv(client.playback_requests) {free_request(request)}
	for result in chan.try_recv(client.results) {free_result(result)}
	for request in chan.try_recv(client.cover_requests) {delete(request.url)}
	for result in chan.try_recv(client.cover_results) {
		image := result.image
		artwork.free_image(&image)
	}
	chan.destroy(client.requests)
	chan.destroy(client.playback_requests)
	chan.destroy(client.results)
	chan.destroy(client.cover_requests)
	chan.destroy(client.cover_results)
	oauth.wipe_tokens(&client.shared_tokens)
	client.requests = {}
	client.playback_requests = {}
	client.results = {}
	client.cover_requests = {}
	client.cover_results = {}
	client.worker = nil
	client.playback_worker = nil
	client.cover_workers = {}
}

// Retry a failed browser approval. The worker has already exited, so its
// channels are dropped and a fresh worker starts like it does at launch.
restart :: proc(client: ^Client) -> bool {
	if client.state != .Sign_In_Failed && client.state != .Missing_Client_ID {return false}
	orders := client.index_order
	stop_workers(client)
	return start(client, orders)
}

stop :: proc(client: ^Client) {
	log.info("library workers stopping")
	stop_workers(client)
	for &page in client.pages {free_page(&page)}
	free_detail(&client.detail)
	free_detail(&client.prev_detail)
	free_release_feed(&client.release_feed)
	delete(client.detail_request_id)
	free_search_pages(&client.search_pages)
	delete(client.search_query)
	delete(client.me_id)
	free_devices(client.devices)
	free_player_state(client.remote)
	delete(client.write_name)
	delete(client.stale_playlist)
	for pending in client.likes_pending {delete(pending.id)}
	delete(client.likes_pending)
	for i in 0 ..< len(client.cover_queue) {artwork.free_image(&client.cover_queue[i].image)}
	delete(client.cover_queue)
	client^ = {
		wake = client.wake,
	}
}
