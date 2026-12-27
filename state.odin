// Persisted app state as one JSON document: preferences (window chrome, tab,
// sort) and session state (pins, resume, API retry deadline).
// Never store credentials, tokens or signed URLs. Playlist URIs are the user's
// own pins. Enum names keep the file readable and stable
// across reorder; a corrupt file falls back to defaults, so it can never
// stop the app from opening.
package main

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:thread"
import diagnostic "diagnostic"
import library "spotify/library"

DEFAULT_SIDEBAR_WIDTH :: f32(360)
DEFAULT_VOLUME :: f32(0.5)
STATE_FILE :: "state.json"
MAX_PINNED :: 32

// Everything the footer resumes: display strings plus both links. Future
// resume data lands inside this object instead of new top-level keys.
Last_Played :: struct {
	track:        string, // spotify:track:<id>
	title:        string,
	artist:       string, // joined display names
	cover:        string,
	album:        string,
	album_uri:    string, // spotify:album:<id>
	first_artist: string,
	artist_uri:   string, // spotify:artist:<id>
	collection:   string, // playing source, independent of the browsed page
}

State :: struct {
	soloist_lossless:  bool, // false = Very high (320 kbps), true = Lossless (24-bit/44.1 kHz)
	sidebar_width:     f32,
	volume:            f32,
	tab:               library.Kind,
	sort:              [library.Kind]Sort, // per-tab card order
	pinned:            [dynamic]string, // pin order; drawn first
	last_played:       Last_Played, // footer resume
	last_collection:   string, // spotify:<source>:<id> reopened on launch
	last_name:         string, // collection name for the optimistic header
	last_saved:        bool, // membership of that collection, for the hero heart
	web_api_resume_ns: i64, // Unix nanoseconds; shared Web API retry deadline
}

free_state :: proc(app_state: ^State) {
	for uri in app_state.pinned {delete(uri)}
	delete(app_state.pinned)
	delete(app_state.last_played.track)
	delete(app_state.last_played.title)
	delete(app_state.last_played.artist)
	delete(app_state.last_played.cover)
	delete(app_state.last_played.album)
	delete(app_state.last_played.album_uri)
	delete(app_state.last_played.first_artist)
	delete(app_state.last_played.artist_uri)
	delete(app_state.last_played.collection)
	delete(app_state.last_collection)
	delete(app_state.last_name)
	app_state^ = {}
}

// Card order per library tab. Maps to Pathfinder libraryV3 server sorts.
Sort :: enum {
	Default, // Recently added
	Played, // Recents
	Alphabetical,
	Creator, // Playlists, Albums
	Custom, // Custom order (Playlists)
	Release_Date, // Albums
}

Sort_Set :: bit_set[Sort]

@(rodata)
SORT_NAMES := [Sort]string {
	.Default      = "Recently added",
	.Played       = "Recents",
	.Alphabetical = "Alphabetical",
	.Creator      = "Creator",
	.Custom       = "Custom order",
	.Release_Date = "Release date",
}

@(rodata)
SORT_INDEX_ORDERS := [Sort]library.Index_Order {
	.Default      = .Recently_Added,
	.Played       = .Recents,
	.Alphabetical = .Alphabetical,
	.Creator      = .Creator,
	.Custom       = .Custom_Order,
	.Release_Date = .Release_Date,
}

@(rodata)
ALLOWED_SORTS := #partial [library.Kind]Sort_Set {
	.Playlists = {.Played, .Default, .Alphabetical, .Creator, .Custom},
	.Albums    = {.Played, .Default, .Alphabetical, .Creator, .Release_Date},
	.Artists   = {.Played, .Default, .Alphabetical},
}

@(rodata)
SORT_MENU_ORDER := [?]Sort{.Played, .Default, .Alphabetical, .Creator, .Custom, .Release_Date}

sort_name :: proc(sort: Sort) -> string {
	return SORT_NAMES[sort]
}

index_order_for :: proc(sort: Sort) -> library.Index_Order {
	return SORT_INDEX_ORDERS[sort]
}

index_orders_from_state :: proc(
	sorts: [library.Kind]Sort,
) -> (
	orders: [library.Kind]library.Index_Order,
) {
	for kind in library.Kind {orders[kind] = index_order_for(sorts[kind])}
	return
}

parse_state :: proc(data: string, allocator := context.allocator) -> State {
	// Defaults first, so missing keys behave like the old absent lines.
	loaded := default_state()
	if err := json.unmarshal_string(data, &loaded, allocator = allocator); err != nil {
		#partial switch e in err {
		case json.Unsupported_Type_Error:
			delete(e.field, allocator)
		case json.Unknown_Field_Error:
			delete(e.field, allocator)
		}
		free_state(&loaded)
		return default_state()
	}
	sanitize_state(&loaded)
	return loaded
}

// The file is our own output, but clamps and prefix checks keep a
// hand-edited or truncated file from breaking layout, playback or calls.
// Unknown enum names already decode as their zero values, which match the
// historical defaults.
sanitize_state :: proc(app_state: ^State) {
	app_state.sidebar_width = clamp(app_state.sidebar_width, SIDEBAR_MIN, SIDEBAR_MAX)
	app_state.volume = clamp(app_state.volume, 0, 1)
	app_state.web_api_resume_ns = max(0, app_state.web_api_resume_ns)
	for kind in library.Kind {
		allowed := ALLOWED_SORTS[kind]
		if allowed != {} && app_state.sort[kind] not_in allowed {
			app_state.sort[kind] = .Default
		}
	}
	prune_strings(&app_state.pinned, MAX_PINNED)
	clear_unless_uri(
		&app_state.last_collection,
		"spotify:collection:",
		"spotify:playlist:",
		"spotify:album:",
		"spotify:artist:",
	)
	cap_string(&app_state.last_name, 256)
	played := &app_state.last_played
	clear_unless_uri(&played.track, "spotify:track:")
	cap_string(&played.title, 256)
	cap_string(&played.artist, 256)
	clear_unless_cover(&played.cover)
	cap_string(&played.album, 256)
	clear_unless_uri(&played.album_uri, "spotify:album:")
	cap_string(&played.first_artist, 256)
	clear_unless_uri(&played.artist_uri, "spotify:artist:")
	clear_unless_uri(
		&played.collection,
		"spotify:collection:",
		"spotify:playlist:",
		"spotify:album:",
		"spotify:artist:",
	)
}

// Only bounded HTTPS artwork URLs belong in saved playback metadata.
clear_unless_cover :: proc(cover: ^string) {
	if strings.has_prefix(cover^, "https://") && len(cover^) <= 512 {return}
	delete(cover^)
	cover^ = ""
}

// Blanks an owned string that outgrows its bound.
cap_string :: proc(value: ^string, cap: int) {
	if len(value^) >= cap {
		delete(value^)
		value^ = ""
	}
}

// Blanks an owned URI unless it carries one of the expected prefixes.
clear_unless_uri :: proc(uri: ^string, prefixes: ..string) {
	if len(uri^) == 0 {return}
	if len(uri^) < 128 {
		for prefix in prefixes {
			if strings.has_prefix(uri^, prefix) {return}
		}
	}
	delete(uri^)
	uri^ = ""
}

// Drops empties and caps the length, keeping the surviving order.
prune_strings :: proc(list: ^[dynamic]string, cap: int) {
	kept := 0
	for i in 0 ..< len(list) {
		if len(list[i]) == 0 || kept >= cap {
			delete(list[i])
			continue
		}
		list[kept] = list[i]
		kept += 1
	}
	resize(list, kept)
}

format_state :: proc(app_state: ^State, allocator := context.allocator) -> string {
	data, err := json.marshal(app_state^, {use_enum_names = true}, allocator)
	if err != nil {return ""}
	return string(data)
}

// Borrow the reopened collection's card, never the footer's track artwork.
// Without a matching card, keep the saved name and show a placeholder.
state_collection_preview :: proc(app_state: ^State, client: ^library.Client) -> library.Entry {
	for page in client.pages {
		for entry in page.items {
			if entry.uri == app_state.last_collection {return entry}
		}
	}
	return {
		name = app_state.last_name,
		uri = app_state.last_collection,
		saved = app_state.last_saved,
	}
}

state_is_pinned :: proc(app_state: ^State, uri: string) -> bool {
	return slice.contains(app_state.pinned[:], uri)
}

state_rank :: proc(list: [dynamic]string, uri: string) -> int {
	if index, found := slice.linear_search(list[:], uri); found {return index}
	return max(int)
}

// Returns the new pinned state.
state_toggle_pin :: proc(app_state: ^State, uri: string) -> bool {
	if len(uri) == 0 {return false}
	for pinned, index in app_state.pinned {
		if pinned != uri {continue}
		ordered_remove(&app_state.pinned, index)
		delete(pinned)
		return false
	}
	if len(app_state.pinned) < MAX_PINNED {
		append(&app_state.pinned, strings.clone(uri))
		return true
	}
	return false
}

state_directory :: proc() -> (dir: string, ok: bool) {
	base, err := os.user_state_dir(context.allocator)
	if err != nil {return "", false}
	defer delete(base)
	dir = fmt.aprintf("%s/spoti", base)
	directory_error := os.make_directory_all(dir)
	if directory_error != nil && directory_error != .Exist {
		delete(dir)
		return "", false
	}
	return dir, true
}

state_path :: proc() -> (path: string, ok: bool) {
	dir, has_dir := state_directory()
	if !has_dir {return "", false}
	defer delete(dir)
	return fmt.aprintf("%s/%s", dir, STATE_FILE), true
}

default_state :: proc() -> State {
	return State{sidebar_width = DEFAULT_SIDEBAR_WIDTH, volume = DEFAULT_VOLUME, tab = .Playlists}
}

load_state :: proc() -> State {
	path, ok := state_path()
	if !ok {return default_state()}
	defer delete(path)
	data, read_error := os.read_entire_file(path, context.temp_allocator)
	if read_error != nil {return default_state()}
	return parse_state(string(data))
}

save_state :: proc(app_state: ^State) {
	path, ok := state_path()
	if !ok {return}
	defer delete(path)
	data := format_state(app_state)
	defer delete(data)
	if len(data) == 0 {return}
	// A crash mid-write must not leave a truncated file behind.
	tmp := fmt.aprintf("%s.tmp", path)
	defer delete(tmp)
	if os.write_entire_file(tmp, transmute([]u8)data) == nil {
		os.rename(tmp, path)
	} else {
		os.remove(tmp)
	}
}

State_Snapshot :: struct {
	arena: ^virtual.Arena,
	state: State,
}

free_state_snapshot :: proc(snap: ^State_Snapshot) {
	context = runtime.default_context()
	library.destroy_arena(&snap.arena)
	snap^ = {}
}

clone_state_snapshot :: proc(src: ^State) -> (snap: State_Snapshot, ok: bool) {
	context = runtime.default_context()
	allocator, arena_ok := library.init_arena(&snap.arena)
	if !arena_ok {return}
	dst := src^
	dst.soloist_lossless = src.soloist_lossless
	dst.last_collection = strings.clone(src.last_collection, allocator)
	dst.last_name = strings.clone(src.last_name, allocator)
	dst.pinned = make([dynamic]string, len(src.pinned), allocator)
	for uri, i in src.pinned {dst.pinned[i] = strings.clone(uri, allocator)}
	lp := &dst.last_played
	lp.track = strings.clone(lp.track, allocator)
	lp.title = strings.clone(lp.title, allocator)
	lp.artist = strings.clone(lp.artist, allocator)
	lp.cover = strings.clone(lp.cover, allocator)
	lp.album = strings.clone(lp.album, allocator)
	lp.album_uri = strings.clone(lp.album_uri, allocator)
	lp.first_artist = strings.clone(lp.first_artist, allocator)
	lp.artist_uri = strings.clone(lp.artist_uri, allocator)
	lp.collection = strings.clone(lp.collection, allocator)
	snap.state = dst
	return snap, true
}

// Coalesced background state writer so large queue saves never stall UI frames.
State_Saver :: struct {
	mutex:       sync.Mutex,
	cond:        sync.Cond,
	pending:     State_Snapshot,
	has_pending: bool,
	stop:        bool,
	worker:      ^thread.Thread,
}

state_saver_run :: proc(pointer: rawptr) {
	context = runtime.default_context()
	context.logger = diagnostic.logger()
	saver := (^State_Saver)(pointer)
	for {
		snap: State_Snapshot
		sync.mutex_lock(&saver.mutex)
		for !saver.has_pending && !saver.stop {
			sync.cond_wait(&saver.cond, &saver.mutex)
		}
		if !saver.has_pending {
			sync.mutex_unlock(&saver.mutex)
			return
		}
		snap = saver.pending
		saver.pending = {}
		saver.has_pending = false
		sync.mutex_unlock(&saver.mutex)
		save_state(&snap.state)
		free_state_snapshot(&snap)
		free_all(context.temp_allocator)
	}
}

state_saver_start :: proc(saver: ^State_Saver) {
	if saver.worker != nil {return}
	saver.stop = false
	saver.worker = thread.create_and_start_with_data(saver, state_saver_run)
}

state_saver_queue :: proc(saver: ^State_Saver, view: ^State) {
	if saver.worker == nil {
		save_state(view)
		return
	}
	snap, ok := clone_state_snapshot(view)
	if !ok {
		save_state(view)
		return
	}
	old: State_Snapshot
	sync.mutex_lock(&saver.mutex)
	if saver.has_pending {old = saver.pending}
	saver.pending = snap
	saver.has_pending = true
	sync.cond_signal(&saver.cond)
	sync.mutex_unlock(&saver.mutex)
	free_state_snapshot(&old)
}

state_saver_stop :: proc(saver: ^State_Saver) {
	if saver.worker == nil {return}
	sync.mutex_lock(&saver.mutex)
	saver.stop = true
	sync.cond_signal(&saver.cond)
	sync.mutex_unlock(&saver.mutex)
	thread.destroy(saver.worker)
	saver.worker = nil
	free_state_snapshot(&saver.pending)
	saver.has_pending = false
}
