// Bounded pages of real account library entries from Spotify's Web API.
// Each page owns one arena; strings and slices live there and are released in
// a single arena_destroy, the idiom from core:mem/virtual's own doc example.
package library

import session "../session"
import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:hash"
import "core:mem/virtual"
import "core:net"
import "core:strings"
import "core:time"

Kind :: enum {
	Playlists,
	Tracks,
	Albums,
	Artists,
}

// One library card: a playlist, album or artist with its cover and metadata.
Entry :: struct {
	name:          string,
	uri:           string,
	image:         string, // cover URL; never a token or signed CDN URL
	subtitle:      string, // owner or artists
	year:          string, // album release year, e.g. "2024"
	saved:         bool, // came from a library tab, so membership needs no check
	library_order: int, // original index order; negative for new local saves
	added_at:      i64, // Unix seconds; zero if not reported
	explicit:      bool, // track entries only
	duration_ms:   int, // track entries only
	total:         int, // track count where Spotify reports one
	album:         string, // track entries only, for the footer link
	album_uri:     string, // track entries only, for the footer link
	first_artist:  string, // track entries only, for the footer link
	artist_uri:    string, // track entries only, for the footer link
	owner_id:      string, // playlist entries only; who can add items
	collaborative: bool, // playlist entries only; collaborators can add items
}

Page :: struct {
	arena:       ^virtual.Arena,
	account:     string, // rootlist pagination belongs to this streaming account
	ready:       bool,
	items:       [dynamic]Entry,
	total:       int,
	next_offset: int,
	cursor:      string,
	has_more:    bool,
	local_order: int, // decreases for each local save until the index is refreshed
}

// Heap-allocated Single_Thread arenas stay at a fixed address across moves,
// so dynamic arrays never lose their allocator pointer when structs transfer.
init_arena :: proc(slot: ^^virtual.Arena) -> (allocator: runtime.Allocator, ok: bool) {
	if slot^ == nil {
		arena, err := new(virtual.Arena)
		if err != nil {return}
		arena.flags = {.Single_Thread}
		if virtual.arena_init_growing(arena) != nil {
			free(arena)
			return
		}
		slot^ = arena
	}
	return virtual.arena_allocator(slot^), true
}

destroy_arena :: proc(slot: ^^virtual.Arena) {
	if slot^ == nil {return}
	virtual.arena_destroy(slot^)
	free(slot^)
	slot^ = nil
}

free_page :: proc(page: ^Page) {
	destroy_arena(&page.arena)
	page^ = {}
}

clone_entry :: proc(entry: Entry, allocator: runtime.Allocator) -> Entry {
	copy := entry
	copy.name = strings.clone(entry.name, allocator)
	copy.uri = strings.clone(entry.uri, allocator)
	copy.image = strings.clone(entry.image, allocator)
	copy.subtitle = strings.clone(entry.subtitle, allocator)
	copy.year = strings.clone(entry.year, allocator)
	copy.album = strings.clone(entry.album, allocator)
	copy.album_uri = strings.clone(entry.album_uri, allocator)
	copy.first_artist = strings.clone(entry.first_artist, allocator)
	copy.artist_uri = strings.clone(entry.artist_uri, allocator)
	copy.owner_id = strings.clone(entry.owner_id, allocator)
	return copy
}

Image :: struct {
	url:    string,
	width:  int,
	height: int,
}

Artist :: struct {
	id:     string,
	name:   string,
	uri:    string,
	images: []Image,
}

Owner :: struct {
	id:           string,
	display_name: string,
}

Count :: struct {
	total: int,
}

Album_Ref :: struct {
	id:                     string,
	name:                   string,
	uri:                    string,
	images:                 []Image,
	artists:                []Artist,
	release_date:           string,
	release_date_precision: string,
	total_tracks:           int,
	album_type:             string,
}

Track_Ref :: struct {
	id:          string,
	name:        string,
	uri:         string,
	duration_ms: int,
	artists:     []Artist,
	album:       Album_Ref,
	is_playable: json.Value, // absent/null means availability is unknown
	explicit:    bool,
}

Playlist_Ref :: struct {
	id:            string,
	name:          string,
	uri:           string,
	images:        []Image,
	owner:         Owner,
	description:   string,
	collaborative: bool,
	banner:        string,
	context_url:   string,
	items:         Count,
}

Saved_Track :: struct {
	track: Track_Ref,
}

Playlist_Item :: struct {
	added_at: string,
	item:     Track_Ref,
}

Saved_Album :: struct {
	added_at: string,
	album:    Album_Ref,
}

Artist_Cursor :: struct {
	after: string,
}

Artist_Window :: struct {
	items:   []Artist,
	total:   int,
	next:    string,
	cursors: Artist_Cursor,
}

Offset_Page :: struct($T: typeid) {
	items:  []T,
	total:  int,
	offset: int,
	next:   string,
}

Raw_Followed_Artists :: struct {
	artists: Artist_Window,
}

Cover_Size :: enum {
	Card,
	Smallest,
	Largest,
}

// Cover choice shares URL validation and keeps the first image on ties.
// Missing dimensions count as 640 for cards/player, but 1 for heroes.
cover_url :: proc(images: []Image, size: Cover_Size = .Card) -> string {
	best := ""
	best_score := max(int)
	for image in images {
		if image.url == "" ||
		   len(image.url) > 512 ||
		   !strings.has_prefix(image.url, "https://") {continue}
		width := image.width
		if width <= 0 {width = size == .Largest ? 1 : 640}
		score := abs(width - 300)
		switch size {
		case .Card:
		case .Smallest:
			score = width
		case .Largest:
			score = -width
		}
		if best == "" || score < best_score {
			best, best_score = image.url, score
		}
	}
	return best
}

// Artist names joined into one display string, allocated on `allocator`.
joined_artists :: proc(artists: []Artist, allocator: runtime.Allocator) -> string {
	length := max(0, len(artists) - 1) * 2
	for artist in artists {length += len(artist.name)}
	builder: strings.Builder
	strings.builder_init(&builder, 0, length, allocator)
	for artist, index in artists {
		if index > 0 {strings.write_string(&builder, ", ")}
		strings.write_string(&builder, artist.name)
	}
	return strings.to_string(builder)
}

// Shared card builder for library and search grids. Missing artwork does
// not remove a saved collection; the grid draws its normal placeholder.
append_card_entry :: proc(
	items: ^[dynamic]Entry,
	name, uri, image, subtitle, year: string,
	total: int,
	allocator: runtime.Allocator,
	owner_id: string = "",
	collaborative: bool = false,
) {
	if len(name) == 0 ||
	   len(uri) == 0 ||
	   len(uri) > 128 ||
	   !strings.has_prefix(uri, "spotify:") {return}
	append(
		items,
		Entry {
			name = strings.clone(name, allocator),
			uri = strings.clone(uri, allocator),
			image = strings.clone(image, allocator),
			subtitle = strings.clone(subtitle, allocator),
			year = release_year(year, allocator),
			total = total,
			owner_id = strings.clone(owner_id, allocator),
			collaborative = collaborative,
		},
	)
}

// Spotify sends a full release date; the hero and the cards only show a year.
release_year :: proc(date: string, allocator: runtime.Allocator) -> string {
	if len(date) < 4 {return ""}
	return strings.clone(date[:4], allocator)
}

track_available :: proc(track: Track_Ref) -> bool {
	if playable, reported := track.is_playable.(bool); reported && !playable {return false}
	return !session.track_unavailable(track.uri)
}

// Saved-item wrappers and direct search/rootlist objects share one card builder.
append_entry :: proc(items: ^[dynamic]Entry, row: $T, allocator: runtime.Allocator) {
	when T == Saved_Album {
		index := len(items^)
		append_entry(items, row.album, allocator)
		if len(items^) > index && row.added_at != "" {
			added, consumed := time.rfc3339_to_time_utc(row.added_at)
			if consumed == len(row.added_at) {
				items^[index].added_at = max(0, time.to_unix_seconds(added))
			}
		}
	} else when T == Saved_Track {
		append_entry(items, row.track, allocator)
	} else when T == Playlist_Ref {
		append_card_entry(
			items,
			row.name,
			row.uri,
			cover_url(row.images),
			row.owner.display_name,
			"",
			row.items.total,
			allocator,
			owner_id = row.owner.id,
			collaborative = row.collaborative,
		)
	} else when T == Album_Ref {
		append_card_entry(
			items,
			row.name,
			row.uri,
			cover_url(row.images),
			joined_artists(row.artists, context.temp_allocator),
			row.release_date,
			row.total_tracks,
			allocator,
		)
	} else when T == Artist {
		if row.id == "" {return}
		uri := row.uri
		if uri == "" {uri = fmt.tprintf("spotify:artist:%s", row.id)}
		append_card_entry(items, row.name, uri, cover_url(row.images), "Artist", "", 0, allocator)
	} else when T == Track_Ref {
		if !track_available(row) || row.name == "" || len(row.uri) > 128 {return}
		first_artist, artist_uri := "", ""
		if len(row.artists) > 0 {
			first_artist = strings.clone(row.artists[0].name, allocator)
			artist_uri = strings.clone(row.artists[0].uri, allocator)
		}
		append(
			items,
			Entry {
				name = strings.clone(row.name, allocator),
				uri = strings.clone(row.uri, allocator),
				image = strings.clone(cover_url(row.album.images), allocator),
				subtitle = joined_artists(row.artists, allocator),
				album = strings.clone(row.album.name, allocator),
				album_uri = strings.clone(row.album.uri, allocator),
				first_artist = first_artist,
				artist_uri = artist_uri,
				explicit = row.explicit,
				duration_ms = row.duration_ms,
			},
		)
	} else {#assert(false, "unsupported library card type")}
}

// Shared by reads and invalidation after a confirmed membership change.
index_address :: proc(kind: Kind, offset: int = 0, cursor: string = "") -> string {
	endpoint := "playlists"
	switch kind {
	case .Tracks:
		endpoint = "tracks"
	case .Albums:
		endpoint = "albums"
	case .Artists:
		endpoint = "following"
	case .Playlists:
	}
	query: string
	if kind == .Artists {
		query = fmt.aprintf("?type=artist&limit=36")
		if len(cursor) > 0 {
			encoded := net.percent_encode(cursor)
			defer delete(encoded)
			delete(query)
			query = fmt.aprintf("?type=artist&limit=36&after=%s", encoded)
		}
	} else {
		query = fmt.aprintf("?limit=36&offset=%d", offset)
	}
	defer delete(query)
	return fmt.aprintf("https://api.spotify.com/v1/me/%s%s", endpoint, query)
}

fetch_index :: proc(
	access: string,
	kind: Kind,
	offset: int = 0,
	cursor: string = "",
	reuse: rawptr = nil,
	retry_after: ^int = nil,
	cache_only: bool = false,
) -> (
	page: Page,
	status: int,
	ok: bool,
) {
	if offset < 0 || offset > 1_000_000 || len(cursor) > 128 {return}
	address := index_address(kind, offset, cursor)
	defer delete(address)
	bytes: [dynamic]u8
	fetched: bool
	// /v1/me/albums embeds up to 50 tracks per album plus available_markets.
	bytes, status, fetched = api_get(
		access,
		address,
		8 * 1024 * 1024,
		reuse,
		retry_after,
		PAGE_TTL,
		cache_only = cache_only,
	)
	if !fetched {return {}, status, false}
	defer delete(bytes)
	if status != 200 {return {}, status, false}
	page, ok = parse_index(bytes[:], kind)
	return page, status, ok
}

build_page :: proc(page: ^Page, window: $T) -> bool {
	allocator, ok := init_arena(&page.arena)
	if !ok {return false}
	page.ready = true
	page.total = window.total
	page.has_more = window.next != ""
	page.next_offset = len(window.items)
	when T == Artist_Window {
		page.has_more = page.has_more && window.cursors.after != ""
		if page.has_more {page.cursor = strings.clone(window.cursors.after, allocator)}
	} else {page.next_offset += window.offset}
	if !sane_page(page.total, len(window.items), page.next_offset) {
		free_page(page)
		return false
	}
	page.items = make([dynamic]Entry, 0, len(window.items), allocator)
	for row in window.items {append_entry(&page.items, row, allocator)}
	return true
}

parse_offset_page :: proc(body: []u8, page: ^Page, $T: typeid) -> bool {
	decoded: Offset_Page(T)
	if json.unmarshal(body, &decoded, allocator = context.temp_allocator) != nil {return false}
	return build_page(page, decoded)
}

parse_index :: proc(body: []u8, kind: Kind) -> (page: Page, ok: bool) {
	switch kind {
	case .Playlists:
		ok = parse_offset_page(body, &page, Playlist_Ref)
	case .Albums:
		ok = parse_offset_page(body, &page, Saved_Album)
	case .Tracks:
		ok = parse_offset_page(body, &page, Saved_Track)
	case .Artists:
		decoded: Raw_Followed_Artists
		if json.unmarshal(body, &decoded, allocator = context.temp_allocator) != nil {return}
		ok = build_page(&page, decoded.artists)
	}
	if !ok {free_page(&page); return}
	mark_index_entries(&page)
	return
}

mark_index_entries :: proc(page: ^Page) {
	for &entry, index in page.items {
		entry.saved = true
		entry.library_order = index
	}
}

// Stable cache key for a cover URL on the UI side.
url_key :: proc(url: string) -> u64 {
	return hash.fnv64a(transmute([]u8)url)
}

sane_page :: proc(total, rows, offset: int, limit := 50) -> bool {
	return total >= 0 && total <= 1_000_000 && rows <= limit && offset >= 0
}
