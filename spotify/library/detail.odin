// A playlist, album, artist or liked-songs page: header metadata plus its rows.
// Like a library page, a detail owns one arena and is released in one call.
package library

import http "../http"
import session "../session"
import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:log"
import "core:mem/virtual"
import "core:net"
import "core:slice"
import "core:strings"
import "core:time"

Source :: enum {
	Liked,
	Playlist,
	Album,
	Artist,
	Radio,
}

LIKED_SONGS_ID :: "tracks"
LIKED_SONGS_URI :: "spotify:collection:tracks"

SOURCE_URI_PREFIX := [Source]string {
	.Liked    = "spotify:collection:",
	.Playlist = "spotify:playlist:",
	.Album    = "spotify:album:",
	.Artist   = "spotify:artist:",
	.Radio    = "spotify:station:",
}

// Split a card URI into its source and id, without validating the id.
split_uri :: proc(uri: string) -> (source: Source, id: string, ok: bool) {
	for prefix, kind in SOURCE_URI_PREFIX {
		if prefix != "" && strings.has_prefix(uri, prefix) {return kind, uri[len(prefix):], true}
	}
	return
}

// True when uri names the collection source and id.
uri_is :: proc(uri: string, source: Source, id: string) -> bool {
	prefix := SOURCE_URI_PREFIX[source]
	return prefix != "" && strings.has_prefix(uri, prefix) && uri[len(prefix):] == id
}

// One link per artist: names render joined with separators, and each name
// with a URI opens its own page. Sources that omit URIs render plain text.
Artist_Link :: struct {
	name: string,
	uri:  string,
}

Track_Row :: struct {
	uri:          string,
	name:         string,
	artists:      string,
	artist_links: []Artist_Link, // arena-owned, in display order
	album:        string,
	album_uri:    string, // empty for album pages, stamped from the detail
	duration_ms:  int,
	explicit:     bool,
	play_count:   i64, // zero means no count was supplied
	added_at:     i64, // playlist occurrence timestamp, Unix milliseconds; zero is unknown
	image:        string,
	image_small:  string,
}

Detail :: struct {
	arena:             ^virtual.Arena,
	ready:             bool,
	header_pending:    bool, // header metadata is incomplete; do not choose its layout yet
	liked:             bool, // in the account library; hero heart state
	source:            Source,
	id:                string,
	label:             string, // Album, Playlist, Artist or Liked Songs
	name:              string,
	subtitle:          string,
	artist_links:      []Artist_Link, // arena-owned; albums only
	year:              string, // album release year, e.g. "2024"
	release_date:      string, // album date formatted to the supplied precision
	image:             string,
	image_small:       string,
	image_preview:     string, // selected card cover, retained until hero texture is ready
	banner:            string, // separate wide artwork, never a stretched cover
	monthly_listeners: i64,
	total:             int,
	owner_id:          string, // playlist only; who can change the items
	collaborative:     bool, // playlist only; collaborators can change the items
	live_session:      bool, // server-driven live playlist (e.g. AI DJ); rows come from playback
	revision:          string, // playlist4 revision bytes (arena-owned) for exact cache reuse
	rows:              [dynamic]Track_Row, // sparse-indexed by slot; uri == "" means unloaded
	pages:             [dynamic]Detail_Page, // per-page loaded state and playable count
	rows_version:      u64, // bumped on page merges so an active queue syncs new rows
	albums:            Release_Group,
	singles:           Release_Group,
	compilations:      Release_Group,
	next_offset:       int,
	has_more:          bool,
	rows_error:        int,
	more_failures:     int, // consecutive failed page fetches; the auto-chain stops at 3
	generation:        uint, // a reopened page keeps its URI but never its generation
}

// One paged side of an artist page. Albums and singles page independently,
// so each group keeps its own cursor instead of sharing one list.
Release_Group :: struct {
	items:       [dynamic]Entry,
	total:       int,
	next_offset: int,
	has_more:    bool,
	error:       int, // last failed request; zero means no error
}

// The /albums group being paged, mirrored in request and result so the
// merge lands in the right group.
Album_Group :: enum {
	Album,
	Single,
	Compilation,
}

ALBUM_GROUP_PARAMS := [Album_Group]string {
	.Album       = "album",
	.Single      = "single",
	.Compilation = "compilation",
}

album_group_param :: proc(group: Album_Group) -> string {
	return ALBUM_GROUP_PARAMS[group]
}

detail_release_group :: proc(detail: ^Detail, group: Album_Group) -> ^Release_Group {
	switch group {
	case .Album:
		return &detail.albums
	case .Single:
		return &detail.singles
	case .Compilation:
		return &detail.compilations
	}
	return &detail.albums
}

detail_has_discography :: proc(detail: Detail) -> bool {
	return(
		len(detail.albums.items) > 0 ||
		len(detail.singles.items) > 0 ||
		len(detail.compilations.items) > 0 \
	)
}

detail_discography_error :: proc(detail: Detail) -> bool {
	return detail.albums.error != 0 || detail.singles.error != 0 || detail.compilations.error != 0
}

sync_artist_totals :: proc(detail: ^Detail) {
	total := 0
	has_more := false
	for group in Album_Group {
		section := detail_release_group(detail, group)
		total += section.total
		if section.has_more {has_more = true}
	}
	detail.total = total
	detail.has_more = has_more
}

DETAIL_PAGE_SIZE :: PLAYLIST_PAGE_SIZE

Detail_Page :: struct {
	loaded: bool,
	count:  int, // playable rows in this page once loaded (0..DETAIL_PAGE_SIZE)
}

free_detail :: proc(detail: ^Detail) {
	destroy_arena(&detail.arena)
	detail^ = {}
}

row_loaded :: proc(row: Track_Row) -> bool {
	return row.uri != "" || row.name != ""
}

@(private)
detail_page_rows :: proc(detail: Detail, p: int) -> int {
	page := detail.pages[p]
	if page.loaded {return page.count}
	return clamp(detail.total - p * DETAIL_PAGE_SIZE, 0, DETAIL_PAGE_SIZE)
}

detail_set_page_loaded :: proc(
	detail: ^Detail,
	offset, count, total: int,
	allocator: runtime.Allocator,
) {
	if offset < 0 {return}
	page := offset / DETAIL_PAGE_SIZE
	total_pages := max(page + 1, (max(total, 0) + DETAIL_PAGE_SIZE - 1) / DETAIL_PAGE_SIZE)
	if detail.pages.allocator.procedure == nil {detail.pages.allocator = allocator}
	if total_pages > len(detail.pages) {resize(&detail.pages, total_pages)}
	detail.pages[page] = {
		loaded = true,
		count  = clamp(count, 0, DETAIL_PAGE_SIZE),
	}
}

// Total visible track rows: loaded pages contribute only their playable count
// so unavailable/removed tracks never leave blank gaps.
detail_visual_count :: proc(detail: Detail) -> int {
	if len(detail.pages) == 0 {
		if !detail.has_more || detail.total <= len(detail.rows) {return len(detail.rows)}
		return detail.total
	}
	total := 0
	for p in 0 ..< len(detail.pages) {total += detail_page_rows(detail, p)}
	return total
}

// Map a visual row index (gap-free) to its storage slot in detail.rows.
// loaded is true only when the mapped slot holds a populated row.
detail_visual_slot :: proc(detail: Detail, visual: int) -> (slot: int, loaded: bool, ok: bool) {
	if visual < 0 {return}
	if len(detail.pages) == 0 {
		if visual < len(detail.rows) {return visual, true, true}
		if detail.has_more && visual < detail.total {return visual, false, true}
		return
	}
	seen := 0
	for page, p in detail.pages {
		count := detail_page_rows(detail, p)
		if visual < seen + count {
			s := p * DETAIL_PAGE_SIZE + (visual - seen)
			ready := page.loaded && s < len(detail.rows) && row_loaded(detail.rows[s])
			return s, ready, true
		}
		seen += count
	}
	return
}

// First unloaded page offset covering visual range [first, last).
detail_missing_visual_offset :: proc(
	detail: Detail,
	first, last: int,
) -> (
	offset: int,
	found: bool,
) {
	if last <= first {return}
	lo := max(0, first)
	if len(detail.pages) == 0 {
		if detail.has_more && last > len(detail.rows) {return detail.next_offset, true}
		return
	}
	seen := 0
	for page, p in detail.pages {
		count := detail_page_rows(detail, p)
		if seen >= last {break}
		if !page.loaded && seen + count > lo {return p * DETAIL_PAGE_SIZE, true}
		seen += count
	}
	return
}

merge_detail_page :: proc(
	detail: ^Detail,
	offset: int,
	rows: []Track_Row,
	total: int,
	has_more: bool,
	allocator: runtime.Allocator,
) {
	if detail.rows.allocator.procedure == nil {detail.rows.allocator = allocator}
	if total > 0 {detail.total = total}
	end := offset + len(rows)
	if end > len(detail.rows) {resize(&detail.rows, end)}
	for row, index in rows {detail.rows[offset + index] = clone_row(row, allocator)}
	page_end := min(offset + DETAIL_PAGE_SIZE, len(detail.rows))
	if end < page_end {slice.zero(detail.rows[end:page_end])}
	detail_set_page_loaded(detail, offset, len(rows), detail.total, allocator)
	page_index := offset / DETAIL_PAGE_SIZE
	if !has_more && page_index + 1 < len(detail.pages) {
		resize(&detail.pages, page_index + 1)
	}
	detail.has_more = false
	detail.next_offset = detail.total
	for p_info, p in detail.pages {
		if !p_info.loaded {
			detail.next_offset = p * DETAIL_PAGE_SIZE
			detail.has_more = true
			break
		}
	}
	detail.rows_version += 1
}

move_detail :: proc(destination, source: ^Detail) {
	free_detail(destination)
	destination^ = source^
	source^ = {}
}

// History and membership updates own the same collection header fields.
// The URI can be a temporary view; clone_entry copies every string.
clone_detail_entry :: proc(detail: Detail, uri: string, allocator: runtime.Allocator) -> Entry {
	return clone_entry(
		Entry {
			name = detail.name,
			uri = uri,
			image = detail.image,
			subtitle = detail.subtitle,
			year = detail.year,
			saved = detail.liked,
			total = detail.total,
		},
		allocator,
	)
}

clone_row :: proc(row: Track_Row, allocator: runtime.Allocator) -> Track_Row {
	return {
		uri = strings.clone(row.uri, allocator),
		name = strings.clone(row.name, allocator),
		artists = strings.clone(row.artists, allocator),
		artist_links = clone_artist_links(row.artist_links, allocator),
		album = strings.clone(row.album, allocator),
		album_uri = strings.clone(row.album_uri, allocator),
		duration_ms = row.duration_ms,
		explicit = row.explicit,
		play_count = row.play_count,
		added_at = row.added_at,
		image = strings.clone(row.image, allocator),
		image_small = strings.clone(row.image_small, allocator),
	}
}

// Deep-copies row links (arena) onto a new owner; empty stays nil so
// plain text never pays for links.
clone_artist_links :: proc(links: []Artist_Link, allocator := context.allocator) -> []Artist_Link {
	if len(links) == 0 {return nil}
	cloned := make([]Artist_Link, len(links), allocator)
	for link, index in links {
		cloned[index] = Artist_Link {
			name = strings.clone(link.name, allocator),
			uri  = strings.clone(link.uri, allocator),
		}
	}
	return cloned
}

free_artist_links :: proc(links: []Artist_Link) {
	for link in links {
		delete(link.name)
		delete(link.uri)
	}
	delete(links)
}

Raw_Artist :: struct {
	name:   string,
	images: []Image,
}

// Format album dates once on the library worker, without inventing missing days.
release_date_text :: proc(date, precision: string, allocator: runtime.Allocator) -> string {
	if precision == "year" || len(date) == 4 {return release_year(date, allocator)}
	month_only := precision == "month" || precision == "" && len(date) == 7
	length := month_only ? 7 : 10
	if len(date) < length || precision != "" && precision != "month" && precision != "day" {
		return release_year(date, allocator)
	}
	iso_date := date[:length]
	if month_only {iso_date = fmt.tprintf("%s-01", iso_date)}
	stamp := fmt.tprintf("%sT00:00:00Z", iso_date)
	at, consumed := time.rfc3339_to_time_utc(stamp)
	if consumed != len(stamp) {return release_year(date, allocator)}
	year, month, day := time.date(at)
	name, _ := fmt.enum_value_to_string(month)
	if month_only {return fmt.aprintf("%s %d", name, year, allocator = allocator)}
	return fmt.aprintf("%s %d, %d", name, day, year, allocator = allocator)
}

// Header and the first page of rows, so a page opens with one cached round trip
// per Spotify resource. Never follow a server-supplied pagination URL.
fetch_detail :: proc(
	access: string,
	source: Source,
	id: string,
	session_access: string = "",
	reuse: rawptr = nil,
	cache_only: bool = false,
	refresh: bool = false,
) -> (
	detail: Detail,
	status: int,
	ok: bool,
) {
	allocator, arena_ok := init_arena(&detail.arena)
	if !arena_ok {return {}, 0, false}
	detail.ready = true
	detail.source = source
	switch source {
	case .Radio:
		free_detail(&detail)
		return {}, -1, false
	case .Liked:
		detail.id = strings.clone(LIKED_SONGS_ID, allocator)
		detail.label = strings.clone("Playlist", allocator)
		detail.name = strings.clone("Liked Songs", allocator)
		detail.subtitle = strings.clone("Your saved songs", allocator)
	case .Playlist:
		header, header_status, header_ok := fetch_header(
			Playlist_Ref,
			access,
			id,
			"playlists",
			reuse = reuse,
			cache_only = cache_only,
			refresh = refresh,
		)
		if !header_ok {
			free_detail(&detail)
			return {}, header_status, false
		}
		detail.label = strings.clone("Playlist", allocator)
		detail.name = strings.clone(header.name, allocator)
		detail.subtitle = strings.clone(header.owner.display_name, allocator)
		detail.owner_id = strings.clone(header.owner.id, allocator)
		detail.collaborative = header.collaborative
		detail.image = strings.clone(cover_url(header.images, .Largest), allocator)
		detail.image_small = strings.clone(cover_url(header.images, .Smallest), allocator)
		detail.total = header.items.total
	case .Album:
		header, header_status, header_ok := fetch_header(
			Album_Ref,
			access,
			id,
			"albums",
			reuse = reuse,
			cache_only = cache_only,
			refresh = refresh,
		)
		if !header_ok {
			free_detail(&detail)
			return {}, header_status, false
		}
		detail.label = strings.clone(
			release_kind(header.album_type, header.total_tracks),
			allocator,
		)
		detail.name = strings.clone(header.name, allocator)
		detail.subtitle = joined_artists(header.artists, allocator)
		detail.artist_links = artist_links_from(header.artists, allocator)
		detail.year = release_year(header.release_date, allocator)
		detail.release_date = release_date_text(
			header.release_date,
			header.release_date_precision,
			allocator,
		)
		detail.image = strings.clone(cover_url(header.images, .Largest), allocator)
		detail.image_small = strings.clone(cover_url(header.images, .Smallest), allocator)
		detail.total = header.total_tracks
	case .Artist:
		header, header_status, header_ok := fetch_header(
			Raw_Artist,
			access,
			id,
			"artists",
			reuse = reuse,
			cache_only = cache_only,
			refresh = refresh,
		)
		if !header_ok {
			free_detail(&detail)
			return {}, header_status, false
		}
		detail.label = strings.clone("Artist", allocator)
		detail.name = strings.clone(header.name, allocator)
		detail.subtitle = ""
		detail.image = strings.clone(cover_url(header.images, .Largest), allocator)
		detail.image_small = strings.clone(cover_url(header.images, .Smallest), allocator)
	}
	detail.id = strings.clone(id, allocator)
	if source == .Artist {
		albums, albums_total, albums_next, albums_more, albums_status, albums_ok :=
			fetch_artist_albums(access, id, 0, .Album, allocator, cache_only = cache_only)
		if !albums_ok {
			free_detail(&detail)
			return {}, albums_status, false
		}
		detail.albums = Release_Group {
				items       = albums,
				total       = albums_total,
				next_offset = albums_next,
				has_more    = albums_more,
			}
		// Singles and compilations ride along when they can; a failed secondary
		// group must not fail the page. It keeps its cursor at zero with more set,
		// so the scroll chain retries it instead of dropping the section.
		for secondary in ([2]Album_Group{.Single, .Compilation}) {
			slot := detail_release_group(&detail, secondary)
			items, total, next, more, group_status, group_ok := fetch_artist_albums(
				access,
				id,
				0,
				secondary,
				allocator,
				cache_only = cache_only,
			)
			if group_ok {
				slot^ = Release_Group {
					items       = items,
					total       = total,
					next_offset = next,
					has_more    = more,
				}
			} else {
				slot^ = Release_Group {
					items    = make([dynamic]Entry, 0, 0, allocator),
					has_more = true,
					error    = cache_only ? 0 : group_status != 0 ? group_status : -1,
				}
			}
		}
		sync_artist_totals(&detail)
		return detail, 200, true
	}
	rows, total, next_offset, has_more, rows_status, rows_ok := fetch_track_page(
		access,
		source,
		id,
		0,
		allocator,
		session_access,
		reuse,
		cache_only,
		refresh,
	)
	if !rows_ok {
		if source == .Playlist {
			detail.rows_error = rows_status != 0 ? rows_status : -1
			return detail, 200, true
		}
		free_detail(&detail)
		return {}, rows_status, false
	}
	if detail.total == 0 {detail.total = total}
	detail.rows = rows
	detail.next_offset = next_offset
	detail.has_more = has_more
	detail_set_page_loaded(&detail, 0, len(detail.rows), detail.total, allocator)
	detail.rows_version = 1
	return detail, 200, true
}

fetch_header :: proc(
	$T: typeid,
	access, id, resource: string,
	reuse: rawptr = nil,
	cache_only: bool = false,
	refresh: bool = false,
) -> (
	header: T,
	status: int,
	ok: bool,
) {
	if !safe_id(id) {return {}, 0, false}
	address := fmt.aprintf("https://api.spotify.com/v1/%s/%s", resource, id)
	defer delete(address)
	bytes: [dynamic]u8
	fetched: bool
	bytes, status, fetched = api_get(
		access,
		address,
		1024 * 1024,
		reuse,
		ttl = PAGE_TTL,
		cache_only = cache_only,
		refresh = refresh,
	)
	if !fetched {return {}, status, false}
	defer delete(bytes)
	if status != 200 {return {}, status, false}
	if json.unmarshal(bytes[:], &header, allocator = context.temp_allocator) !=
	   nil {return {}, status, false}
	if len(header.name) == 0 {return {}, status, false}
	return header, status, true
}

fetch_track_page :: proc(
	access: string,
	source: Source,
	id: string,
	offset: int,
	allocator: runtime.Allocator,
	session_access: string = "",
	reuse: rawptr = nil,
	cache_only: bool = false,
	refresh: bool = false,
) -> (
	rows: [dynamic]Track_Row,
	total: int,
	next_offset: int,
	has_more: bool,
	status: int,
	ok: bool,
) {
	if offset < 0 || offset > 1_000_000 || !safe_id(id) {return}
	if source == .Artist {return}
	body, body_status, fetched := fetch_track_body(
		access,
		source,
		id,
		offset,
		reuse,
		cache_only,
		refresh,
	)
	defer delete(body)
	if fetched && source == .Playlist && body_status == 403 && session_access != "" {
		return fetch_playlist_rows(session_access, id, offset, allocator, reuse, refresh)
	}
	if !fetched || body_status != 200 {return nil, 0, 0, false, body_status, false}
	switch source {
	case .Album:
		return parse_track_rows(Track_Ref, body[:], allocator)
	case .Playlist:
		return parse_track_rows(Playlist_Item, body[:], allocator)
	case .Liked:
		return parse_track_rows(Saved_Track, body[:], allocator)
	case .Artist, .Radio:
	}
	return
}

// Rows only need identity, artists and covers; the shape is unchanged,
// but a full track object per item costs most of every page's bytes.
// Playlist items carry the object under `item`; `track` is deprecated and
// comes back unusable, so select `item` here, not `track`.
TRACK_FIELDS :: "uri,name,duration_ms,is_playable,explicit,artists(uri,name),album(uri,name,images)"

artist_albums_address :: proc(id: string, offset: int, group: Album_Group) -> string {
	return fmt.aprintf(
		"https://api.spotify.com/v1/artists/%s/albums?limit=10&offset=%d&include_groups=%s",
		id,
		offset,
		album_group_param(group),
	)
}

track_page_address :: proc(
	source: Source,
	id: string,
	offset: int,
) -> (
	address: string,
	ok: bool,
) {
	switch source {
	case .Liked:
		address = fmt.aprintf(
			"https://api.spotify.com/v1/me/tracks?limit=50&offset=%d&fields=total,offset,next,items(added_at,track(%s))",
			offset,
			TRACK_FIELDS,
		)
	case .Playlist:
		address = fmt.aprintf(
			"https://api.spotify.com/v1/playlists/%s/items?limit=50&offset=%d&fields=total,offset,next,items(added_at,item(%s))",
			id,
			offset,
			TRACK_FIELDS,
		)
	case .Album:
		address = fmt.aprintf(
			"https://api.spotify.com/v1/albums/%s/tracks?limit=50&offset=%d&fields=total,offset,next,items(uri,name,duration_ms,is_playable,explicit,artists(uri,name))",
			id,
			offset,
		)
	case .Artist, .Radio:
		return
	}
	return address, true
}

fetch_track_body :: proc(
	access: string,
	source: Source,
	id: string,
	offset: int,
	reuse: rawptr = nil,
	cache_only: bool = false,
	refresh: bool = false,
) -> (
	body: [dynamic]u8,
	status: int,
	ok: bool,
) {
	address, addressed := track_page_address(source, id, offset)
	if !addressed {return}
	defer delete(address)
	return api_get(
		access,
		address,
		2 * 1024 * 1024,
		reuse,
		ttl = PAGE_TTL,
		cache_only = cache_only,
		refresh = refresh,
	)
}

// The three public track windows share filtering and raw pagination.
// Their wire item wrappers differ; only playlist occurrences carry dates.
parse_track_rows :: proc(
	$T: typeid,
	body: []u8,
	allocator: runtime.Allocator,
) -> (
	rows: [dynamic]Track_Row,
	total, next_offset: int,
	has_more: bool,
	status: int,
	ok: bool,
) {
	decoded: Offset_Page(T)
	if json.unmarshal(body, &decoded, allocator = context.temp_allocator) != nil ||
	   !sane_page(decoded.total, len(decoded.items), decoded.offset) {return}
	rows = make([dynamic]Track_Row, 0, len(decoded.items), allocator)
	for item in decoded.items {
		ref: Track_Ref
		when T == Track_Ref {ref = item} else when T == Saved_Track {ref = item.track} else {ref = item.item}
		row, valid := track_row(ref, allocator)
		if !valid {continue}
		when T == Playlist_Item || T == Saved_Track {
			if at, consumed := time.rfc3339_to_time_utc(item.added_at);
			   consumed == len(item.added_at) && consumed > 0 {
				row.added_at = max(0, time.time_to_unix(at) * 1000)
			}
		}
		append(&rows, row)
	}
	return rows,
		decoded.total,
		decoded.offset + len(decoded.items),
		decoded.next != "" && len(decoded.items) > 0,
		200,
		true
}

fetch_artist_albums :: proc(
	access, id: string,
	offset: int,
	group: Album_Group,
	allocator: runtime.Allocator,
	reuse: rawptr = nil,
	cache_only: bool = false,
) -> (
	releases: [dynamic]Entry,
	total: int,
	next_offset: int,
	has_more: bool,
	status: int,
	ok: bool,
) {
	if !safe_id(id) || offset < 0 || offset > 1_000_000 {return}
	address := artist_albums_address(id, offset, group)
	defer delete(address)
	body, body_status, fetched := api_get(
		access,
		address,
		512 * 1024,
		reuse,
		ttl = PAGE_TTL,
		cache_only = cache_only,
	)
	if !fetched || body_status != 200 {delete(body); return {}, 0, 0, false, body_status, false}
	defer delete(body)
	return parse_artist_albums(body[:], allocator)
}

// Spotify reports only album/single/compilation. An EP is a short single,
// so the track count splits it from a true single.
release_kind :: proc(album_type: string, total_tracks: int) -> string {
	switch album_type {
	case "single":
		return total_tracks <= 3 ? "Single" : "EP"
	case "compilation":
		return "Compilation"
	}
	return "Album"
}

// The discography card subtitle: the release year, then the content kind,
// e.g. "2026 • EP".
release_subtitle :: proc(
	album_type, date: string,
	total_tracks: int,
	allocator: runtime.Allocator,
) -> string {
	kind := release_kind(album_type, total_tracks)
	if len(date) < 4 {return strings.clone(kind, allocator)}
	return fmt.aprintf("%s • %s", date[:4], kind, allocator = allocator)
}

parse_artist_albums :: proc(
	body: []u8,
	allocator: runtime.Allocator,
) -> (
	releases: [dynamic]Entry,
	total: int,
	next_offset: int,
	has_more: bool,
	status: int,
	ok: bool,
) {
	decoded: Offset_Page(Album_Ref)
	if json.unmarshal(body, &decoded, allocator = context.temp_allocator) != nil {return}
	if !sane_page(decoded.total, len(decoded.items), decoded.offset, limit = 10) {return}
	releases = make([dynamic]Entry, 0, len(decoded.items), allocator)
	for album in decoded.items {
		if len(album.name) == 0 || len(album.uri) == 0 || len(album.uri) > 128 {continue}
		append(
			&releases,
			Entry {
				name = strings.clone(album.name, allocator),
				uri = strings.clone(album.uri, allocator),
				image = strings.clone(cover_url(album.images), allocator),
				subtitle = release_subtitle(
					album.album_type,
					album.release_date,
					album.total_tracks,
					allocator,
				),
				total = album.total_tracks,
			},
		)
	}
	return releases,
		decoded.total,
		decoded.offset + len(decoded.items),
		len(decoded.next) > 0 && len(decoded.items) > 0,
		200,
		true
}

// One Artist_Link per artist, in display order. Empty stays nil so plain
// text never pays for links.
artist_links_from :: proc(artists: []Artist, allocator: runtime.Allocator) -> []Artist_Link {
	if len(artists) == 0 {return nil}
	links := make([]Artist_Link, len(artists), allocator)
	for artist, index in artists {
		links[index] = Artist_Link {
			name = strings.clone(artist.name, allocator),
			uri  = strings.clone(artist.uri, allocator),
		}
	}
	return links
}

track_row :: proc(track: Track_Ref, allocator: runtime.Allocator) -> (row: Track_Row, ok: bool) {
	if !track_available(track) ||
	   len(track.name) == 0 ||
	   len(track.uri) > 128 ||
	   track.duration_ms < 0 {return}
	return {
			uri = strings.clone(track.uri, allocator),
			name = strings.clone(track.name, allocator),
			artists = joined_artists(track.artists, allocator),
			artist_links = artist_links_from(track.artists, allocator),
			album = strings.clone(track.album.name, allocator),
			album_uri = strings.clone(track.album.uri, allocator),
			duration_ms = track.duration_ms,
			explicit = track.explicit,
			image = strings.clone(cover_url(track.album.images), allocator),
			image_small = strings.clone(cover_url(track.album.images, .Smallest), allocator),
		},
		true
}

// Spotify ids are base62. Account ids additionally allow the legacy '.',
// '_' and '-' characters. The length cap keeps a hostile id from growing
// without bound.
safe_id :: proc(id: string, account := false) -> bool {
	if len(id) == 0 || len(id) > 64 {return false}
	for ch in transmute([]u8)id {
		switch {
		case ch >= '0' && ch <= '9', ch >= 'a' && ch <= 'z', ch >= 'A' && ch <= 'Z':
		case account && (ch == '.' || ch == '_' || ch == '-'):
		case:
			return false
		}
	}
	return true
}

// Library membership for the hero heart through the unified /me/library
// endpoints: GET contains to check, PUT to save, DELETE to remove. Liked
// Songs has no membership to check. Spotify IDs are alphanumeric, but the
// full URI still rides percent-encoded in the query string.
library_uri :: proc(source: Source, id: string, allocator := context.allocator) -> string {
	if !safe_id(id) || source in (bit_set[Source]{.Liked, .Radio}) {return ""}
	return strings.concatenate({SOURCE_URI_PREFIX[source], id}, allocator)
}

saved_check_url :: proc(source: Source, id: string, allocator := context.allocator) -> string {
	uri := library_uri(source, id, allocator)
	if len(uri) == 0 {return ""}
	defer delete(uri, allocator)
	encoded := net.percent_encode(uri)
	defer delete(encoded)
	return fmt.aprintf(
		"https://api.spotify.com/v1/me/library/contains?uris=%s",
		encoded,
		allocator = allocator,
	)
}

like_url :: proc(uri: string, allocator := context.allocator) -> string {
	if len(uri) == 0 {return ""}
	encoded := net.percent_encode(uri)
	defer delete(encoded)
	return fmt.aprintf(
		"https://api.spotify.com/v1/me/library?uris=%s",
		encoded,
		allocator = allocator,
	)
}

// Reads through the shared worker handle but never the GET cache, so a
// just-toggled collection reports its new state on reopen. `known` is false
// when the check itself failed, which must not read as "not saved".
fetch_saved :: proc(
	access: string,
	source: Source,
	id: string,
	reuse: rawptr = nil,
) -> (
	liked: bool,
	known: bool,
) {
	address := saved_check_url(source, id)
	if len(address) == 0 {return false, false}
	defer delete(address)
	body, status, ok := http.get(address, {bearer = access, limit = 1024}, reuse)
	defer delete(body)
	if !ok || status != 200 {return false, false}
	flags: [dynamic]bool
	if json.unmarshal(body[:], &flags, allocator = context.temp_allocator) !=
	   nil {return false, false}
	if len(flags) == 0 {return false, false}
	return flags[0], true
}

set_saved :: proc(
	access, uri: string,
	liked: bool,
	reuse: rawptr = nil,
) -> (
	status: int,
	ok: bool,
) {
	address := like_url(uri)
	if len(address) == 0 {return 0, false}
	defer delete(address)
	status, ok = http.write(liked ? "PUT" : "DELETE", address, {bearer = access}, reuse)
	// A completed exchange is not a save: a 403 or a 429 must not flip the
	// heart while Spotify kept nothing.
	return status, ok && status >= 200 && status < 300
}

// Spotify caps one add at 100 items.
ADD_ITEMS_MAX :: 100

// The /items endpoint takes URI strings for adds and URI objects for removals.
playlist_items_body :: proc(uris: []string, remove: bool = false) -> (body: string, ok: bool) {
	if len(uris) == 0 || len(uris) > ADD_ITEMS_MAX {return "", false}
	for uri in uris {
		if len(uri) == 0 || len(uri) > 128 {return "", false}
		for ch in transmute([]u8)uri {
			if ch < 0x20 || ch == '"' || ch == '\\' {return "", false}
		}
	}
	request: struct {
		uris:  []string `json:",omitempty"`,
		items: []struct {
			uri: string,
		} `json:",omitempty"`,
	}
	if remove {
		request.items = make(type_of(request.items), len(uris), context.temp_allocator)
		for uri, index in uris {request.items[index].uri = uri}
	} else {request.uris = uris}
	encoded, err := json.marshal(request, allocator = context.temp_allocator)
	return string(encoded), err == nil
}

// Only a successful 2xx response confirms a playlist change. Never log the body.
edit_playlist_items :: proc(
	access, playlist_id: string,
	uris: []string,
	reuse: rawptr = nil,
	remove: bool = false,
) -> (
	status: int,
	ok: bool,
) {
	if !safe_id(playlist_id) {return 0, false}
	body_text, body_ok := playlist_items_body(uris, remove)
	if !body_ok {return 0, false}
	address := fmt.aprintf("https://api.spotify.com/v1/playlists/%s/items", playlist_id)
	defer delete(address)
	body, code, fetched := http.json_request(
		remove ? "DELETE" : "POST",
		address,
		body_text,
		{bearer = access, limit = 4096},
		reuse,
	)
	defer delete(body)
	return code, fetched && code >= 200 && code < 300
}

// The signed-in account's own id. Needed to tell owned playlists from the
// ones the account merely follows, since the Web API reports no edit flag.
// Cache only the ID, not the full profile response with unrelated personal data.
ME_CACHE_KEY :: "web-api-account"
ME_ADDRESS :: "https://api.spotify.com/v1/me"

fetch_me :: proc(access: string, reuse: rawptr = nil) -> (id: string, status: int, ok: bool) {
	cached, hit := cache_read("api", ME_CACHE_KEY, PAGE_TTL)
	defer delete(cached)
	if hit && safe_id(string(cached[:]), account = true) {
		session.set_account_name(string(cached[:]))
		return strings.clone(string(cached[:])), 200, true
	}
	body, code, fetched := http.get(ME_ADDRESS, {bearer = access, limit = 64 * 1024}, reuse)
	defer delete(body)
	if !fetched || code != 200 {
		log.warnf("library me fetch status=%d fetched=%v", code, fetched)
		return "", code, false
	}
	profile: struct {
		id: string,
	}
	if json.unmarshal(body[:], &profile, allocator = context.temp_allocator) != nil {
		log.warnf("library me parse status=%d bytes=%d", code, len(body))
		return "", code, false
	}
	if !safe_id(profile.id, account = true) {
		log.warnf("library me id rejected len=%d", len(profile.id))
		return "", code, false
	}
	cache_write("api", ME_CACHE_KEY, transmute([]u8)profile.id)
	session.set_account_name(profile.id)
	return strings.clone(profile.id), code, true
}
