// Saved library grids (Playlists, Albums, Artists) via Pathfinder libraryV3.
// Sorts server-side by "Recently Added" or "Recents" in ~9-35 KB per page with
// zero Web API quota. Web API index endpoints stay as automatic fallbacks.
package library

import http "../http"
import "core:encoding/json"
import "core:fmt"
import "core:strings"
import "core:time"

LIBRARY_V3_HASH :: "83c39c86ce0bd2f045ba068154ef1bf7a75483951fa1c7f1bf28a77b9540f38c"
LIBRARY_V3_PAGE_SIZE :: 36
LIBRARY_V3_RESPONSE_LIMIT :: 512 * 1024

LIBRARY_V3_FILTERS := #partial [Kind]string {
	.Playlists = "Playlists",
	.Albums    = "Albums",
	.Artists   = "Artists",
}
LIBRARY_V3_ORDERS := [Index_Order]string {
	.Recently_Added = "Recently Added",
	.Recents        = "Recents",
	.Alphabetical   = "Alphabetical",
	.Creator        = "Creator",
	.Custom_Order   = "Custom Order",
	.Release_Date   = "Release Date",
}

library_v3_cache_key :: proc(kind: Kind, order: Index_Order, offset: int) -> string {
	return fmt.tprintf("library-v3:%v:%v:%s:%d", kind, order, LIBRARY_V3_HASH, offset)
}

cached_library_v3 :: proc(
	kind: Kind,
	order: Index_Order,
	offset := 0,
	max_age: time.Duration = API_STALE,
) -> (
	page: Page,
	ok: bool,
) {
	if LIBRARY_V3_FILTERS[kind] == "" {return}
	body, found := cache_read("api", library_v3_cache_key(kind, order, offset), max_age)
	defer delete(body)
	if !found {return}
	return parse_library_v3(body[:], kind, offset)
}

Library_V3_Vars :: struct {
	filters, features:               []string,
	order:                           string,
	text_filter:                     string `json:"textFilter"`,
	limit, offset:                   int,
	flatten:                         bool,
	expanded_folders:                []string `json:"expandedFolders"`,
	folder_uri:                      json.Null `json:"folderUri"`,
	include_folders_when_flattening: bool `json:"includeFoldersWhenFlattening"`,
}

Library_V3_Sources :: struct {
	sources: []Image,
}

Library_V3_Item_Data :: struct {
	typename:     string `json:"__typename"`,
	name, uri:    string,
	date:         struct {
		iso: string `json:"isoString"`,
	},
	artists:      struct {
		items: []struct {
			profile: struct {
				name: string,
			},
		},
	},
	cover:        Library_V3_Sources `json:"coverArt"`,
	images:       struct {
		items: []Library_V3_Sources,
	},
	owner:        struct {
		data: struct {
			name, id, username: string,
		},
	} `json:"ownerV2"`,
	capabilities: struct {
		can_edit: bool `json:"canEditItems"`,
	} `json:"currentUserCapabilities"`,
	profile:      struct {
		name: string,
	},
	visuals:      struct {
		avatar: Library_V3_Sources `json:"avatarImage"`,
	},
}

Library_V3_Response :: struct {
	errors: []json.Value,
	data:   struct {
		me: struct {
			library: struct {
				total_count: int `json:"totalCount"`,
				paging:      struct {
					offset, limit: int,
				} `json:"pagingInfo"`,
				items:       []struct {
					item: struct {
						uri:  string `json:"_uri"`,
						data: Library_V3_Item_Data,
					},
				},
			} `json:"libraryV3"`,
		},
	},
}

valid_entity_uri :: proc(uri, prefix: string) -> bool {
	if !strings.has_prefix(uri, prefix) {return false}
	id := uri[len(prefix):]
	return len(id) == 22 && safe_id(id)
}

parse_library_v3 :: proc(body: []u8, kind: Kind, offset: int) -> (result: Page, ok: bool) {
	if LIBRARY_V3_FILTERS[kind] == "" || offset < 0 || offset > 1_000_000 {return}
	response: Library_V3_Response
	if json.unmarshal(body, &response, allocator = context.temp_allocator) != nil ||
	   len(response.errors) > 0 {return}
	lib := response.data.me.library
	if lib.paging.offset != offset ||
	   lib.paging.limit <= 0 ||
	   !sane_page(lib.total_count, len(lib.items), offset + len(lib.items), LIBRARY_V3_PAGE_SIZE) {
		return
	}
	page: Page
	allocator, arena_ok := init_arena(&page.arena)
	if !arena_ok {return}
	defer if !ok {free_page(&page)}
	page.items = make([dynamic]Entry, 0, len(lib.items), allocator)
	for row in lib.items {
		data := row.item.data
		uri := row.item.uri != "" ? row.item.uri : data.uri
		#partial switch kind {
		case .Playlists:
			if data.typename != "Playlist" ||
			   data.name == "" ||
			   !valid_entity_uri(uri, "spotify:playlist:") {continue}
			image := len(data.images.items) > 0 ? cover_url(data.images.items[0].sources) : ""
			owner_id :=
				data.owner.data.username != "" ? data.owner.data.username : data.owner.data.id
			subtitle := data.owner.data.name != "" ? data.owner.data.name : owner_id
			append_card_entry(
				&page.items,
				data.name,
				uri,
				image,
				subtitle,
				"",
				0,
				allocator,
				owner_id = owner_id,
				collaborative = data.capabilities.can_edit,
			)
		case .Albums:
			if data.typename != "Album" ||
			   data.name == "" ||
			   !valid_entity_uri(uri, "spotify:album:") {continue}
			subtitle := ""
			if len(data.artists.items) == 1 {
				subtitle = data.artists.items[0].profile.name
			} else if len(data.artists.items) > 1 {
				builder: strings.Builder
				strings.builder_init(&builder, context.temp_allocator)
				for artist, index in data.artists.items {
					if index > 0 {strings.write_string(&builder, ", ")}
					strings.write_string(&builder, artist.profile.name)
				}
				subtitle = strings.to_string(builder)
			}
			append_card_entry(
				&page.items,
				data.name,
				uri,
				cover_url(data.cover.sources),
				subtitle,
				data.date.iso,
				0,
				allocator,
			)
		case .Artists:
			if data.typename != "Artist" ||
			   data.profile.name == "" ||
			   !valid_entity_uri(uri, "spotify:artist:") {continue}
			append_card_entry(
				&page.items,
				data.profile.name,
				uri,
				cover_url(data.visuals.avatar.sources),
				"Artist",
				"",
				0,
				allocator,
			)
		}
	}
	page.ready, page.native = true, true
	page.total, page.next_offset = lib.total_count, offset + len(lib.items)
	page.has_more = len(lib.items) > 0 && page.next_offset < lib.total_count
	mark_index_entries(&page)
	ok = true
	return page, true
}

fetch_library_v3 :: proc(
	access: string,
	kind: Kind,
	order: Index_Order,
	offset: int,
	reuse: rawptr = nil,
	cancel: ^bool = nil,
	refresh: bool = false,
	retry_after: ^int = nil,
) -> (
	page: Page,
	status: int,
	ok: bool,
) {
	filter := LIBRARY_V3_FILTERS[kind]
	if filter == "" || offset < 0 || offset > 1_000_000 {return}
	if !refresh {
		if cached, hit := cached_library_v3(
			kind,
			order,
			offset,
			order == .Recents ? API_TTL : PAGE_TTL,
		); hit {
			return cached, 200, true
		}
	}
	filters := [1]string{filter}
	encoded, encoded_ok := persisted_query_request(
		"libraryV3",
		LIBRARY_V3_HASH,
		Library_V3_Vars {
			filters = filters[:],
			order = LIBRARY_V3_ORDERS[order],
			limit = LIBRARY_V3_PAGE_SIZE,
			offset = offset,
			flatten = kind == .Playlists,
		},
	)
	if !encoded_ok {return {}, PLAYLIST_INVALID_RESPONSE, false}
	body, code, fetched := http.json_request(
		"POST",
		PATHFINDER_QUERY_ADDRESS,
		string(encoded),
		{
			bearer = access,
			limit = LIBRARY_V3_RESPONSE_LIMIT,
			retry_after = retry_after,
			cancel = cancel,
		},
		reuse,
	)
	defer delete(body)
	if fetched && code == 200 {
		if parsed, valid := parse_library_v3(body[:], kind, offset); valid {
			cache_write("api", library_v3_cache_key(kind, order, offset), body[:])
			return parsed, 200, true
		}
		return {}, PLAYLIST_INVALID_RESPONSE, false
	}
	if cached, hit := cached_library_v3(kind, order, offset, API_STALE);
	   hit {return cached, 200, true}
	return {}, code, false
}
