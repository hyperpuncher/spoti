package main

import "base:runtime"
import c "core:c/libc"
import "core:fmt"
import "core:log"
import "core:os"
import "core:strings"
import "core:sync"
import "core:time"
import "core:unicode"
import diagnostic "diagnostic"
import artwork "spotify/artwork"
import credential "spotify/credential"
import http "spotify/http"
import library "spotify/library"
import mpris "spotify/mpris"
import oauth "spotify/oauth"
import session "spotify/session"
import soloist "spotify/soloist"
import track "spotify/track"
import ui "ui"
import clay "vendor/clay"
import sdl "vendor:sdl3"

// MPRIS and Connect workers use this event to wake the idle frame loop.
WAKE_EVENT: u32

// Browser approval URLs arrive from worker threads. Playback sign-in opens
// the browser directly; the library pane offers a button instead.
prompt_mutex: sync.Mutex
prompt_urls: [oauth.Prompt]string

prompt_arrived :: proc(kind: oauth.Prompt, url: string) {
	sync.guard(&prompt_mutex)
	delete(prompt_urls[kind])
	prompt_urls[kind] = len(url) > 0 ? strings.clone(url) : ""
	if WAKE_EVENT != 0 {wake_app(nil)}
}

active_prompt :: proc() -> Maybe(oauth.Prompt) {
	sync.guard(&prompt_mutex)
	if prompt_urls[.Playback] != "" {return .Playback}
	if prompt_urls[.Library] != "" {return .Library}
	return nil
}

open_prompt_url :: proc(kind: oauth.Prompt) -> bool {
	sync.guard(&prompt_mutex)
	url := prompt_urls[kind]
	if len(url) == 0 {return false}
	c_url := strings.clone_to_cstring(url)
	defer delete(c_url)
	return sdl.OpenURL(c_url)
}

// Native window controls receive their own clicks; only unused header
// space drags. SDL hit-test points are logical, Clay boxes are render pixels.
window_header_hit_test :: proc "c" (
	window: ^sdl.Window,
	point: ^sdl.Point,
	data: rawptr,
) -> sdl.HitTestResult {
	context = runtime.default_context()
	state := (^ui.State)(data)
	position := ui.mouse_position(state, f32(point.x), f32(point.y))
	d := ui.scale(state)
	controls := sdl.FRect{0, 0, 96 * d, 58 * d}
	when ODIN_OS == .Windows {
		width, _ := ui.size(state)
		caption := ui.windows_caption_width(window)
		controls = {f32(width) - caption, 0, caption, 58 * d}
		flags := sdl.GetWindowFlags(window)
		if .FULLSCREEN in flags {return .NORMAL}
		if .MAXIMIZED not_in flags && position.y < 6 * d {
			if position.x < 6 * d {return .RESIZE_TOPLEFT}
			if position.x >= f32(width) - 6 * d {return .RESIZE_TOPRIGHT}
			return .RESIZE_TOP
		}
	}
	if !header_can_drag(position, d, controls) {return .NORMAL}
	return .DRAGGABLE
}

header_can_drag :: proc(point: sdl.FPoint, d: f32, controls: sdl.FRect) -> bool {
	if point.y < 0 || point.y >= 58 * d {return false}
	if point.x >= controls.x &&
	   point.x < controls.x + controls.w &&
	   point.y >= controls.y &&
	   point.y < controls.y + controls.h {return false}
	for id in ([]string{"toolbar_back", "toolbar_forward", "track_input", "toolbar_releases", "toolbar_account"}) {
		if hit(id, point) {return false}
	}
	return true
}

wake_app :: proc "c" (_: rawptr) {
	event := sdl.Event {
		type = sdl.EventType(WAKE_EVENT),
	}
	_ = sdl.PushEvent(&event)
}

wake_soloist :: proc() {
	if WAKE_EVENT != 0 {wake_app(nil)}
}

hit :: proc(id: string, point: sdl.FPoint, index: u32 = 0) -> bool {
	data := clay.GetElementData(clay.ID(id, index))
	return data.found && point_in_box(point, data.boundingBox)
}

// Point test against a known box, for floating panels whose state is latched
// one frame behind the layout.
point_in_box :: proc(point: sdl.FPoint, box: clay.BoundingBox) -> bool {
	return(
		box.width > 0 &&
		box.height > 0 &&
		sdl.PointInRectFloat(point, {box.x, box.y, box.width, box.height}) \
	)
}

// Overscan items can have rectangles outside their scroll viewport. Drawing
// is clipped by Clay, but explicit rectangle hit tests must check the clip too.
hit_clipped :: proc(id, clip: string, point: sdl.FPoint, index: u32 = 0) -> bool {
	return hit(clip, point) && hit(id, point, index)
}

// A click activates a target only when both press and release land inside it,
// so dragging off a control cancels the click cleanly.
click_hit :: proc(id: string, press, release: sdl.FPoint, index: u32 = 0) -> bool {
	data := clay.GetElementData(clay.ID(id, index))
	return(
		data.found &&
		point_in_box(press, data.boundingBox) &&
		point_in_box(release, data.boundingBox) \
	)
}

// The grid card under the pointer, or -1. Overscan cards outside the viewport
// are skipped, so a drop or hover never lands on one the user cannot see.
grid_card_at :: proc(page: ^library.Page, visible: Visible_Items, point: sdl.FPoint) -> int {
	for index in visible.first ..< visible.last {
		if index >= len(page.items) {continue}
		if hit_clipped("card", "library_grid", point, u32(index)) {return index}
	}
	return -1
}

pointer_over :: proc(id: string, index: u32 = 0) -> bool {
	return clay.PointerOver(clay.ID(id, index))
}

// The caller checks the containing row or clip before looking for a link.
artist_link_at :: proc(
	links: []library.Artist_Link,
	id: string,
	base: u32,
	point: sdl.FPoint,
) -> ^library.Artist_Link {
	for index in 0 ..< min(len(links), 64) {
		if links[index].uri != "" && hit(id, point, base + u32(index)) {return &links[index]}
	}
	return nil
}

artist_link_clicked :: proc(
	links: []library.Artist_Link,
	id: string,
	base: u32,
	press, release: sdl.FPoint,
) -> ^library.Artist_Link {
	for index in 0 ..< min(len(links), 64) {
		if links[index].uri != "" && click_hit(id, press, release, base + u32(index)) {
			return &links[index]
		}
	}
	return nil
}

// Follows the desktop theme through SDL; unknown means dark, and
// SPOTI_THEME forces light or dark for testing and user control.
system_dark :: proc() -> bool {
	value := os.get_env("SPOTI_THEME", context.temp_allocator)
	if value == "light" {return false}
	if value == "dark" {return true}
	return sdl.GetSystemTheme() != .LIGHT
}


// Artist release cards use the same history and preview path as other albums.
open_release_card :: proc(
	ctx: ^Nav_Ctx,
	press, release: sdl.FPoint,
	id: string,
	items: []library.Entry,
	visible: Visible_Items,
) -> bool {
	if !click_hit("detail_rows", press, release) {return false}
	for index in visible.first ..< min(visible.last, len(items)) {
		if click_hit(id, press, release, u32(index)) {
			return open_entry_page(ctx, items[index])
		}
	}
	return false
}

// One value threads the navigation state through every click target instead
// of eleven params per call. input rides a pointer because row presses clear
// it mid-frame; everything else is only read.
Nav_Ctx :: struct {
	client:        ^library.Client,
	nav:           ^Nav,
	app_state:     ^State,
	textures:      ^Textures,
	detail_pinned: ^bool,
	scroll_armed:  ^bool,
	filter:        library.Kind,
	search_mode:   bool,
	search_kind:   library.Kind,
	input:         ^string,
}

// Shared by card clicks and row/footer links: opens the entry page unless it
// is already open, and records the navigation like any card click. The
// preview is only borrowed; the detail and history own their copies.
open_entry_page :: proc(ctx: ^Nav_Ctx, entry: library.Entry) -> bool {
	if detail_already_open(ctx.client, entry.uri) {return true}
	source, id, valid := parse_card_uri(entry.uri)
	if !valid {return false}
	nav_save_scroll(ctx.nav, detail_scroll_y())
	ctx.scroll_armed^ = false
	if !library.open_detail(ctx.client, source, id, entry) {return false}
	retry_failed_covers(ctx.textures)
	ctx.detail_pinned^ = state_is_pinned(ctx.app_state, entry.uri)
	nav_commit(
		ctx.nav,
		nav_capture(ctx.client, ctx.filter, ctx.search_mode, ctx.search_kind, ctx.input^),
	)
	return true
}

show_toast :: proc(app: ^App, message: string) {
	replace_string(&app.toast, message)
	app.toast_until = sdl.GetTicksNS() + 2_500_000_000
	app.pending_redraw = true
}

copy_link :: proc(app: ^App, uri: string) {
	show_toast(app, copy_spotify_uri(uri) ? "Link copied" : "Could not copy link")
}

ui_reset_input :: proc(app: ^App) {
	ui.editor_set_text(&app.editor, "")
	app.input_active = false
	_ = sdl.StopTextInput(app.state.window)
}

submit_soloist_key :: proc(app: ^App) {
	key := strings.trim_space(app.input)
	if len(key) < 8 {
		replace_string(&app.setup_error, "Paste your Soloist API key from Spotify Dashboard.")
		return
	}
	if !credential.save(key, .Soloist_Key) {
		replace_string(&app.setup_error, "Could not store the key in the system keyring.")
		return
	}
	replace_string(&app.setup_error, "")
	ui_reset_input(app)
	app.soloist_edit_key = false
	soloist.send(&app.soloist_client, .Retry)
	app.pending_redraw = true
}

app_dismiss_soloist_setup :: proc(app: ^App) {
	// Soloist is required for playback; only allow closing when ready (or cancelling key edit).
	if app.soloist_snap.status != .Ready && app.soloist_snap.status != .Disabled {return}
	app.soloist_setup_open = false
	app.soloist_edit_key = false
	replace_string(&app.setup_error, "")
	ui_reset_input(app)
	app.pending_redraw = true
}

// Validate the pasted app key, store it in the system keyring, and start
// the library worker. A bad key or unavailable keyring keeps the setup screen
// open with an error line.
submit_setup :: proc(app: ^App) {
	id := strings.trim_space(app.input)
	if !library.valid_client_id(id) {
		replace_string(&app.setup_error, "That key is not a 32-character client id.")
		return
	}
	if !credential.save(id, .Library_Client) {
		replace_string(&app.setup_error, "Could not store the key in the system keyring.")
		return
	}
	replace_string(&app.setup_error, "")
	ui.editor_set_text(&app.editor, "")
	app.input_active = false
	_ = sdl.StopTextInput(app.state.window)
	_ = library.restart(&app.library_client)
}

clear_credentials :: proc(reset_client_id: bool) -> bool {
	playback := credential.clear(.Playback)
	lib := credential.clear(.Library)
	client := reset_client_id ? credential.clear(.Library_Client) : false
	soloist_key := reset_client_id ? credential.clear(.Soloist_Key) : false
	return playback || lib || client || soloist_key
}

// Clear saved Spotify session tokens (and optionally the Client ID), stop
// playback and workers, and return cleanly to the sign-in or setup screen.
app_sign_out :: proc(app: ^App, frame: ^Frame, reset_client_id: bool) {
	clear_pending_play(&app.pending_play)
	if app_soloist_active(app) {soloist.send(&app.soloist_client, .Pause)}
	if reset_client_id {soloist.send(&app.soloist_client, .Clear_Key)}
	library.stop(&app.library_client)
	session.clear_authorization()
	prompt_arrived(.Library, "")
	prompt_arrived(.Playback, "")
	_ = clear_credentials(reset_client_id)
	library.cache_prune("api", 0)
	free_context_menu(&app.menu)
	nav_free_all(&app.nav)
	free_play_queue(&app.play_queue)
	free_play_queue(&app.play_previous)
	app.play_index = -1
	clear_dj_start(&app.dj_start)
	app.stage = .Idle
	app.remote_control, app.device_open, app.queue_open = false, false, false
	app.remote_synced_at, app.remote_refresh_at, app.remote_probe_retries = 0, 0, 0
	app.soloist_setup_open, app.soloist_edit_key = false, false
	app.search_mode, app.input_active, app.restore_pending = false, false, false
	app.auth_prompt_shown = nil
	app.press_point = nil
	if frame != nil {
		frame.pressed, frame.clicked, frame.queue_at, frame.link_album = false, false, false, false
		frame.foot_album, frame.foot_album_uri, frame.foot_artists = "", "", nil
	}
	ui.editor_set_text(&app.editor, "")
	_ = sdl.StopTextInput(app.state.window)
	for field in ([]^string{&app.setup_error, &app.toast, &app.title, &app.artist, &app.player_cover, &app.displayed_cover, &app.footer_uri, &app.selected}) {
		replace_string(field, "")
	}
	_ = library.start(&app.library_client)
	app.pending_redraw = true
}

// Search accepts any text except control characters. Track links are
// validated on submit, so pasted URLs and Unicode queries share a field.
input_text_ok :: proc(value: string) -> bool {
	for rune in value {
		if unicode.is_control(rune) {return false}
	}
	return true
}

// The search and setup fields are single-line. Clipboard text often carries a
// trailing newline; join its lines with one space instead of rejecting all of it.
// Ordinary spaces stay untouched, including leading and trailing ones.
paste_text :: proc(value: string) -> string {
	builder: strings.Builder
	strings.builder_init(&builder, 0, len(value), context.temp_allocator)
	pending_space := false
	for rune in value {
		if rune == '\r' || rune == '\n' || rune == '\t' {
			pending_space = true
			continue
		}
		if unicode.is_control(rune) {continue}
		if pending_space && rune != ' ' && strings.builder_len(builder) > 0 {
			strings.write_byte(&builder, ' ')
		}
		pending_space = false
		strings.write_rune(&builder, rune)
	}
	return strings.to_string(builder)
}

// Debounce catalog searches while typing; Enter searches immediately.
SEARCH_DEBOUNCE_NS :: u64(300_000_000)

load_more_near_bottom :: proc(client: ^library.Client, filter: library.Kind, d: f32) {
	page := &client.pages[filter]
	// A page that never loaded still has to be asked for again.
	if (page.ready && !page.has_more) || client.pending[filter] {return}
	scroll := clay.GetScrollContainerData(clay.ID("library_grid"))
	if !scroll.found || scroll.scrollPosition == nil {return}
	remaining :=
		scroll.contentDimensions.height -
		scroll.scrollContainerDimensions.height +
		scroll.scrollPosition.y
	if remaining <= 480 * d {library.more(client, filter)}
}

// Page the next detail chunk once the drawn rows reach the loaded end. Using
// the drawn range, not the full-total spacer, keeps paging to the viewport
// and stops a long playlist from flooding the single worker up front.
DETAIL_LOOKAHEAD :: 20

detail_needs_more :: proc(
	client: ^library.Client,
	visible: Frame_Visible,
	group: library.Album_Group = .Album,
) -> bool {
	if client.release_feed.open ||
	   !client.detail.ready ||
	   !client.detail.has_more ||
	   client.detail_loading {return false}
	detail := &client.detail
	if detail.source == .Artist {
		section, shown := &detail.albums, visible.releases
		if group == .Single {section, shown = &detail.singles, visible.singles}
		// Card ranges already include an extra row. A track-sized lookahead
		// fetched hidden sections and several extra ten-release pages.
		return section.has_more && shown.last > shown.first && shown.last >= len(section.items)
	}
	_, needed := detail_target_offset(client, visible)
	return group == .Album && needed
}

// Request the visible track page first (so jumping to the bottom of a long
// playlist loads in one round trip), then prefetch immediately below and above.
detail_target_offset :: proc(
	client: ^library.Client,
	visible: Frame_Visible,
) -> (
	offset: int,
	needed: bool,
) {
	if client.release_feed.open ||
	   !client.detail.ready ||
	   !client.detail.has_more ||
	   client.detail_loading ||
	   client.detail.source == .Artist {return}
	first, last := visible.tracks.first, visible.tracks.last
	if last <= first {return}
	for span in ([3][2]int{{first, last}, {last, last + DETAIL_LOOKAHEAD}, {max(0, first - DETAIL_LOOKAHEAD), first}}) {
		if o, ok := library.detail_missing_visual_offset(client.detail, span[0], span[1]); ok {
			return o, true
		}
	}
	return
}


// Spend the frame's request budget only when the artwork worker accepts it.
ensure_cover :: proc(client: ^library.Client, textures: ^Textures, url: string, budget: ^int) {
	if budget^ == 0 || url == "" {return}
	key := cover_key(url)
	previous := textures.requested[key]
	if key in textures.by_key || previous.pending || previous.attempts >= 2 {return}
	if library.request_cover(client, url, key) {
		textures.requested[key] = {
			pending  = true,
			attempts = previous.attempts + 1,
		}
		budget^ -= 1
	}
}

ensure_covers :: proc(
	client: ^library.Client,
	textures: ^Textures,
	page: ^library.Page,
	player_cover: string,
	visible: Frame_Visible,
	release_filter: Release_Filter = .All,
) {
	budget := 4
	ensure_cover(client, textures, player_cover, &budget)
	COVER_PENDING_MAX :: 16
	if client.covers_pending < COVER_PENDING_MAX {
		for entry in page.items[visible.cards.first:visible.cards.last] {
			ensure_cover(client, textures, entry.image, &budget)
		}
	}
	if client.release_feed.open {
		if client.covers_pending < COVER_PENDING_MAX {
			for index in release_feed_visible_indices(client.release_feed.items[:], release_filter, visible.feed) {
				ensure_cover(
					client,
					textures,
					client.release_feed.items[index].entry.image,
					&budget,
				)
			}
		}
		return
	}
	if client.detail.ready {
		ensure_cover(client, textures, client.detail.banner, &budget)
		ensure_cover(client, textures, client.detail.image, &budget)
		ensure_cover(client, textures, client.detail.image_preview, &budget)
		ensure_cover(client, textures, client.detail.image_small, &budget)
		// Rows stream in behind the visible window; never slice placeholders,
		// and stop prefetching while a backlog is still draining so fast
		// scrolling cannot queue the whole collection as textures.
		if client.covers_pending < COVER_PENDING_MAX {
			for v in visible.tracks.first ..< visible.tracks.last {
				slot, loaded, _ := library.detail_visual_slot(client.detail, v)
				if !loaded {continue}
				row := client.detail.rows[slot]
				ensure_cover(client, textures, row.image, &budget)
				ensure_cover(client, textures, row.image_small, &budget)
			}
			album_first := min(visible.releases.first, len(client.detail.albums.items))
			album_last := min(visible.releases.last, len(client.detail.albums.items))
			for release in client.detail.albums.items[album_first:album_last] {
				ensure_cover(client, textures, release.image, &budget)
			}
			single_first := min(visible.singles.first, len(client.detail.singles.items))
			single_last := min(visible.singles.last, len(client.detail.singles.items))
			for release in client.detail.singles.items[single_first:single_last] {
				ensure_cover(client, textures, release.image, &budget)
			}
		}
	}
}


// Keep unchanged strings; copy before freeing so the input may alias the owner.
replace_string :: proc(destination: ^string, value: string) {
	if destination^ == value {return}
	next := strings.clone(value)
	delete(destination^)
	destination^ = next
}

parse_card_uri :: proc(uri: string) -> (source: library.Source, id: string, ok: bool) {
	source, id = library.split_uri(uri) or_return
	if !(source == .Radio ? library.valid_radio_id(id) : library.safe_id(id)) {return {}, "", false}
	return source, id, true
}

// Pixels the pointer must travel before a press becomes a drag.
DRAG_THRESHOLD :: 6.0

drag_started :: proc(current, start: sdl.FPoint, threshold: f32) -> bool {
	dx := current.x - start.x
	dy := current.y - start.y
	return dx * dx + dy * dy >= threshold * threshold
}

// The whole program state in one value. main owns it and passes ^App
// to each frame stage instead of threading sixty locals through signatures.
App :: struct {
	state:                 ui.State,
	soloist_client:        soloist.Client,
	soloist_snap:          soloist.Snapshot,
	soloist_version:       u64,
	soloist_device_id:     string,
	soloist_setup_open:    bool,
	soloist_edit_key:      bool,
	pending_play:          Pending_Play,
	preview_setup:         bool,
	preview_step:          int,
	title:                 string,
	artist:                string,
	selected:              string,
	player_cover:          string,
	displayed_cover:       string,
	footer_uri:            string, // URI currently matched by title/artist/displayed_cover
	play_queue:            [dynamic]Play_Item,
	play_previous:         [dynamic]Play_Item,
	play_index:            int,
	dj_start:              DJ_Start,
	queue_detail:          string,
	using editor:          ui.Editor,
	search_mode:           bool,
	search_kind:           library.Kind,
	release_filter:        Release_Filter,
	search_pending:        bool,
	search_deadline:       u64,
	input_changed:         bool, // clicks run after app_search; consume next frame
	textures:              Textures,
	theme_dark:            bool,
	mpris_active:          bool,
	library_client:        library.Client,
	app_state:             State,
	state_saver:           State_Saver,
	filter:                library.Kind,
	sidebar_width:         f32,
	sidebar_motion:        Sidebar_Motion,
	state_dirty:           bool,
	order_dirty:           bool,
	pending_redraw:        bool,
	detail_pinned:         bool,
	nav:                   Nav,
	nav_ctx:               Nav_Ctx,
	nav_back_pressed:      bool,
	nav_forward_pressed:   bool,
	auth_prompt_shown:     Maybe(oauth.Prompt),
	menu:                  Context_Menu,
	device_open:           bool, // the Connect device panel is showing
	queue_open:            bool,
	resizing:              bool,
	press_point:           Maybe(sdl.FPoint), // left press inside window for a click
	scrollbar_drag:        Scrollbar_Drag,
	detail_scroll_target:  f32,
	detail_scroll_armed:   bool,
	last_detail_uri:       string,
	release_play_uri:      string,
	autoscroll_container:  string,
	autoscroll_anchor:     sdl.FPoint,
	autoscroll_moving:     bool,
	smooth:                [Scroll_Area]Smooth,
	toast:                 string,
	setup_error:           string, // setup screen error, owned
	toast_until:           u64,
	last_write_pending:    bool,
	remote_control:        bool, // the footer commands the API-active device
	remote_polled_at:      u64, // last player-state poll, ticks
	remote_synced_at:      u64, // tick when remote.progress/playing was anchored
	remote_refresh_at:     u64, // early follow-up poll after a remote command, or 0
	remote_probe_retries:  int, // bounded retries after Soloist deactivation or transfer
	drag_candidate:        bool,
	dragging:              bool,
	drag_index:            int,
	drag_start:            sdl.FPoint,
	drag_uri:              string,
	drag_label:            string,
	drop_target:           int,
	stage_sum:             [3]f64,
	stage_max:             [3]f64,
	stage_n:               int,
	restore_pending:       bool,
	button_anims:          map[u32]Button_Fx,
	hero_cache:            Hero_Cache,
	stage:                 Stage,
	repeat:                bool,
	fx_animating:          bool,
	fx_next_frame:         u64, // tick of the next stepped animation frame, or 0
	shuffle:               bool,
	volume:                f32,
	volume_dragging:       bool,
	// A remote volume change waits until REMOTE_VOLUME_NS after the last one
	// sent, so a drag sends a few Web API calls instead of one per motion.
	remote_volume_pending: bool,
	remote_volume_at:      u64, // next allowed send, in SDL ticks
	seek_dragging:         bool,
	seek_pending_ms:       int,
	seek_pending_at_ms:    i64,
	seek_pending_until_ms: i64,
	duration_ms:           int,
	displayed_ms:          int,
	last:                  u64,
	playback_tick:         u64, // last 30 fps playback wake
	first_frame:           bool,
	running:               bool,
	width:                 c.int,
	height:                c.int,
}

// Per-frame scratch. Zeroed every iteration; stages share it instead of
// threading temps through signatures.
Frame :: struct {
	wheel:            sdl.FPoint,
	mouse_press:      sdl.FPoint,
	mouse_click:      sdl.FPoint,
	mouse_right:      sdl.FPoint,
	middle_click:     sdl.FPoint,
	pressed:          bool,
	clicked:          bool,
	click_count:      u8,
	right_clicked:    bool,
	space_pressed:    bool,
	middle_clicked:   bool,
	track_selected:   bool,
	restart_playback: bool,
	redraw:           bool,
	mouse:            sdl.FPoint,
	buttons:          sdl.MouseButtonFlags,
	density:          f32,
	seek_enabled:     bool,
	link_album:       bool,
	queue_at:         bool,
	foot_album:       string,
	foot_album_uri:   string,
	foot_artists:     []library.Artist_Link,
	auth_prompt:      Maybe(oauth.Prompt),
	display_page:     ^library.Page,
	display_kind:     library.Kind,
}

SPOTI_DEBUG :: #config(SPOTI_DEBUG, false)
PREVIEW_STEPS :: 9

apply_preview_setup :: proc(app: ^App) {
	step := app.preview_step %% PREVIEW_STEPS
	app.preview_step = step
	app.library_client.state = .Ready
	app.soloist_setup_open = false
	app.soloist_edit_key = false
	soloist.free_snapshot(&app.soloist_snap)
	app.soloist_snap = {
		status        = .Ready,
		device_name   = strings.clone("spoti"),
		build_version = strings.clone("2.0.0.24"),
	}
	label := ""
	switch step {
	case 0:
		app.library_client.state = .Missing_Client_ID
		label = "1/9 Client ID setup"
	case 1:
		app.library_client.state = .Authorizing
		label = "2/9 Browser sign-in"
	case 2:
		app.library_client.state = .Authorizing
		label = "3/9 Full library session"
	case 3:
		app.soloist_setup_open = true
		app.soloist_snap.status = .Missing_Key
		label = "4/9 Soloist API key"
	case 4:
		app.soloist_setup_open = true
		app.soloist_snap.status = .Downloading
		app.soloist_snap.download_done = 19_293_798
		app.soloist_snap.download_total = 30_303_846
		label = "5/9 Downloading Soloist"
	case 5:
		app.soloist_setup_open = true
		app.soloist_snap.status = .Starting
		label = "6/9 Starting Soloist"
	case 6:
		app.soloist_setup_open = true
		app.soloist_snap.status = .Waiting_Pair
		label = "7/9 Pair once in Spotify"
	case 7:
		app.soloist_setup_open = true
		app.soloist_snap.status = .Ready
		label = "8/9 Playback settings"
	case 8:
		app.soloist_setup_open = true
		app.soloist_snap.status = .Error
		delete(app.soloist_snap.error)
		app.soloist_snap.error = strings.clone("Could not download Soloist from Spotify")
		label = "9/9 Soloist error"
	}
	show_toast(app, fmt.tprintf("%s  (←/→ switch, T theme)", label))
}

@(private = "file")
sdl_log_callback :: proc "c" (
	userdata: rawptr,
	category: sdl.LogCategory,
	priority: sdl.LogPriority,
	message: cstring,
) {
	_ = userdata
	_ = category
	if message == nil {return}
	context = runtime.default_context()
	context.logger = diagnostic.logger()
	txt := strings.trim_right(string(message), "\r\n")
	if txt == "" {return}
	#partial switch priority {
	case .CRITICAL, .ERROR:
		log.errorf("sdl: %s", txt)
	case .WARN:
		log.warnf("sdl: %s", txt)
	case .INFO:
		log.infof("sdl: %s", txt)
	case:
		log.debugf("sdl: %s", txt)
	}
}

main :: proc() {
	verbose, do_logout, do_reset, preview_setup := false, false, false, false
	for arg in os.args[1:] {
		switch arg {
		case "-v", "--verbose":
			verbose = true
		case "--logout":
			do_logout = true
		case "--reset":
			do_reset = true
		case "--preview-setup":
			when SPOTI_DEBUG {preview_setup = true}
		case "-h", "--help":
			fmt.println("usage: spoti [-v|--verbose] [--logout] [--reset] [-h|--help]")
			return
		}
	}
	if do_logout || do_reset {
		if clear_credentials(do_reset) {
			fmt.println(
				do_reset ? "cleared saved Spotify sign-in and Client ID" : "cleared saved Spotify sign-in",
			)
		} else {
			fmt.eprintln("no saved credentials removed; unlock your system keyring and try again")
		}
		return
	}
	context.logger = diagnostic.init(verbose)
	sdl.SetLogOutputFunction(sdl_log_callback, nil)
	log.info("application starting")
	defer {
		log.info("clean shutdown")
		sdl.SetLogOutputFunction(sdl.GetDefaultLogOutputFunction(), nil)
		diagnostic.close()
	}
	app := App{}
	ok := false
	app.state, ok = ui.open("spoti", 1280, 820)
	if !ok {return}
	defer ui.close(&app.state)
	when ODIN_OS == .Darwin || ODIN_OS == .Windows {
		if !sdl.SetWindowHitTest(app.state.window, window_header_hit_test, &app.state) {
			log.warnf("could not enable header dragging: %s", sdl.GetError())
		}
	}


	memory := make([]u8, int(clay.MinMemorySize()))
	defer delete(memory)
	app.width, app.height = ui.size(&app.state)
	clay.Initialize(
		clay.CreateArenaWithCapacityAndMemory(uint(len(memory)), &memory[0]),
		{f32(app.width), f32(app.height)},
		{handler = clay_error},
	)
	clay.SetMeasureTextFunction(measure_text, &app.state)
	ui.editor_init(&app.editor)
	app.play_index = -1
	app.textures = Textures {
		by_key    = make(map[u64]^sdl.Texture),
		requested = make(map[u64]Cover_Request_State),
	}
	app.theme_dark = system_dark()
	apply_theme(app.theme_dark)
	when ODIN_OS == .Windows {ui.windows_frame_theme(app.state.window, app.theme_dark)}
	load_app_icon(&app.state)
	retint_icons(&app.textures, app.theme_dark)
	load_icons(&app.state, &app.textures)
	load_fades(&app.state, &app.textures)
	WAKE_EVENT = sdl.RegisterEvents(1)
	app.mpris_active = mpris.start(WAKE_EVENT != 0 ? wake_app : nil)
	if WAKE_EVENT != 0 {app.library_client.wake = wake_app}
	oauth.set_prompt_handler(prompt_arrived)
	app.app_state = load_state()
	state_saver_start(&app.state_saver)
	http.web_api_defer_until(time.from_nanoseconds(app.app_state.web_api_resume_ns))
	app.preview_setup = preview_setup
	if app.preview_setup {
		apply_preview_setup(&app)
	} else {
		soloist.start(
			&app.soloist_client,
			"spoti",
			int(app.app_state.volume * 100 + 0.5),
			app.app_state.soloist_lossless,
			WAKE_EVENT != 0 ? wake_soloist : nil,
		)
	}
	app.filter = app.app_state.tab
	app.sidebar_width = app.app_state.sidebar_width
	defer delete(app.last_detail_uri)
	defer delete(app.release_play_uri)
	defer delete(app.toast)
	defer delete(app.setup_error)
	app.drag_index = -1
	defer delete(app.drag_uri)
	defer delete(app.drag_label)
	app.drop_target = -1
	// Resume the last played track and reopen its collection. The footer
	// shows it without starting playback; pressing play resumes it.
	played := &app.app_state.last_played
	app_restore_play_queue(&app)
	if played.track != "" {replace_string(&app.selected, played.track)}
	replace_string(&app.title, played.title)
	replace_string(&app.artist, played.artist)
	replace_string(&app.player_cover, played.cover)
	replace_string(&app.displayed_cover, played.cover)
	replace_string(&app.footer_uri, app.selected)
	app.restore_pending = len(app.app_state.last_collection) > 0
	app.button_anims = make(map[u32]Button_Fx)
	defer {
		soloist.stop(&app.soloist_client)
		soloist.free_snapshot(&app.soloist_snap)
		delete(app.soloist_device_id)
		clear_pending_play(&app.pending_play)
		library.stop(&app.library_client)
		// A request can receive its retry deadline while the worker shuts down.
		final_frame: Frame
		app_persist(&app, &final_frame)
		state_saver_stop(&app.state_saver)
		session.clear_authorization()
		for _, texture in app.textures.by_key {sdl.DestroyTexture(texture)}
		delete(app.textures.by_key)
		delete(app.textures.requested)
		delete(app.title)
		delete(app.artist)
		delete(app.selected)
		delete(app.player_cover)
		delete(app.displayed_cover)
		delete(app.footer_uri)
		free_play_queue(&app.play_queue)
		free_play_queue(&app.play_previous)
		clear_dj_start(&app.dj_start)
		delete(app.queue_detail)
		ui.editor_destroy(&app.editor)
		free_state(&app.app_state)
		free_context_menu(&app.menu)
		nav_free_all(&app.nav)
		delete(app.button_anims)
		free_hero_cache(&app.hero_cache)
		if app.mpris_active {mpris.close()}
	}
	// The library root is always the first history entry so back returns to it
	// from either a user click or a startup-restored collection.
	nav_commit(&app.nav, Nav_State{filter = app.filter})
	app.volume = app.app_state.volume
	app.last = sdl.GetTicksNS()
	app.first_frame = true
	app.running = true
	for app.running {
		defer free_all(context.temp_allocator)
		frame := Frame{}
		has_event, fades_animating := app_events(&app, &frame)
		frame.redraw =
			has_event ||
			app.first_frame ||
			app.fx_animating ||
			app.sidebar_motion.animating ||
			fades_animating ||
			app.pending_redraw
		app.pending_redraw = false
		app.first_frame = false
		if !app.running {break}
		if app.preview_setup {
			switch app.preview_step {
			case 1:
				frame.auth_prompt = .Library
			case 2:
				frame.auth_prompt = .Playback
			}
		} else {
			app_navigate(&app, &frame)
			app_search(&app, &frame)
			app_library(&app, &frame)
			app_soloist_sync(&app, &frame)
		}
		// Glide wheel targets toward their offsets before the idle check so
		// a settling glide keeps frames (and redraws) coming by itself.
		app_glide(&app, &frame)
		if len(app.toast) > 0 && sdl.GetTicksNS() >= app.toast_until {
			replace_string(&app.toast, "")
			frame.redraw = true
		}
		// A hidden window needs no progress-bar frames; SDL sends EXPOSED when it returns.
		if !frame.redraw && (!app_is_playing(&app) || !window_visible(&app.state)) {continue}

		visible := app_layout(&app, &frame)
		app_covers(&app, &frame, visible)
		app.nav_ctx = Nav_Ctx {
			client        = &app.library_client,
			nav           = &app.nav,
			app_state     = &app.app_state,
			textures      = &app.textures,
			detail_pinned = &app.detail_pinned,
			scroll_armed  = &app.detail_scroll_armed,
			filter        = app.filter,
			search_mode   = app.search_mode,
			search_kind   = app.search_kind,
			input         = &app.input,
		}
		if !app.preview_setup {
			app_click(&app, &frame, visible)
			// A track-row press arms a drag; a released press either drops the
			// track on a playlist card or plays the row. Dragging never plays.
			app_transport(&app, &frame, visible)
			if .LEFT not_in frame.buttons {app.press_point = nil}
			app_send_remote_volume(&app)
			app_persist(&app, &frame)
		}
	}
}

// History moves plus the banked scroll offset that follows them.
app_navigate :: proc(app: ^App, frame: ^Frame) {
	if app.nav_back_pressed || app.nav_forward_pressed {
		nav_state: Nav_State
		moved := false
		// The container vanishes while the next page loads, so the
		// offset is banked before leaving and restored after.
		nav_save_scroll(&app.nav, detail_scroll_y())
		if app.nav_back_pressed {
			app.nav_back_pressed = false
			nav_state, moved = nav_back(&app.nav)
		} else {
			app.nav_forward_pressed = false
			nav_state, moved = nav_forward(&app.nav)
		}
		if moved {
			nav_restore(
				nav_state,
				&app.library_client,
				&app.app_state,
				&app.state_dirty,
				&app.filter,
				&app.search_mode,
				&app.search_kind,
				&app.editor,
				&app.detail_pinned,
			)
			app.editor.selecting = false
			if len(nav_state.detail.uri) == 0 {
				app.detail_scroll_armed = false
			} else {
				app.detail_scroll_target = nav_state.detail_scroll
				app.detail_scroll_armed = true
			}
			frame.redraw = true
		}
	}
}

// Debounced catalog search driven by input edits.
app_search :: proc(app: ^App, frame: ^Frame) {
	if app.input_changed {
		app.input_changed = false
		trimmed := strings.trim_space(app.input)
		if len(trimmed) == 0 {
			library.clear_search(&app.library_client)
			app.search_mode = false
			app.search_pending = false
			nav_replace(
				&app.nav,
				nav_capture(&app.library_client, app.filter, false, app.search_kind, ""),
			)
		} else if _, valid := track.parse_id(trimmed); valid {
			// A pasted link waits for Enter; never catalog-search it.
			library.clear_search(&app.library_client)
			app.search_mode = false
			app.search_pending = false
			nav_replace(
				&app.nav,
				nav_capture(&app.library_client, app.filter, false, app.search_kind, app.input),
			)
		} else {
			app.search_pending = true
			app.search_deadline = sdl.GetTicksNS() + SEARCH_DEBOUNCE_NS
		}
	}
	if app.search_pending && sdl.GetTicksNS() >= app.search_deadline {
		app.search_pending = false
		if library.search(&app.library_client, app.input) {
			app.search_mode = true
			nav_save_scroll(&app.nav, detail_scroll_y())
			nav_record_search(
				&app.nav,
				&app.library_client,
				app.filter,
				app.search_kind,
				app.input,
			)
		}
	}
}

// Worker joins, library polling and sorting, cover uploads and the
// reopened-collection restore.
app_library :: proc(app: ^App, frame: ^Frame) {
	if app.library_client.worker == nil && app.library_client.state == .Idle {
		_ = library.start(&app.library_client)
	}
	was_ready := app.library_client.state == .Ready
	if library.poll(&app.library_client, app_library_result, app) {frame.redraw = true}
	if !was_ready && app.library_client.state == .Ready {
		if !app_soloist_active(app) {app_probe_remote(app)}
		if app_soloist_ready(app) && app.soloist_device_id == "" {
			_ = library.refresh_devices(&app.library_client)
		}
	} else if deadline, ok := app_remote_probe_deadline(app);
	   ok && !app.library_client.player_state_pending && sdl.GetTicksNS() >= deadline {
		if !app.remote_control {app.remote_probe_retries -= 1}
		app_probe_remote(app)
	}
	if app.library_client.state == .Ready &&
	   soloist_needs_setup(app.soloist_snap.status) &&
	   !app.soloist_setup_open {
		app_open_soloist_setup(app)
	}
	library.advance_releases(&app.library_client)
	// Sort before layout so a landed revalidation or a fresh pin paints in
	// the correct order on the same frame instead of the next one.
	sort_library_pages(&app.library_client, &app.app_state, app.order_dirty)
	app.order_dirty = false
	frame.auth_prompt = active_prompt()
	if frame.auth_prompt != app.auth_prompt_shown {
		app.auth_prompt_shown = frame.auth_prompt
		frame.redraw = true
	}
	// Spread texture uploads across frames; draining a backlog at once
	// stalls a frame for every rounded corner and GPU upload in it.
	uploads := 6
	for uploads > 0 {
		cover, received := library.take_cover(&app.library_client)
		if !received {break}
		frame.redraw = true
		request := app.textures.requested[cover.key]
		request.pending = false
		app.textures.requested[cover.key] = request
		if cover.image != nil {
			uploads -= 1
			texture := ui.create_texture(&app.state, cover.image)
			if texture != nil {
				app.textures.by_key[cover.key] = texture
				request.bytes = int(cover.image.w) * int(cover.image.h) * 4
				request.used = app.textures.cover_frame + 1
				app.textures.requested[cover.key] = request
				app.textures.cover_bytes += request.bytes
			}
			artwork.free_image(&cover.image)
		}
	}
	if app.restore_pending && app.library_client.state == .Ready {
		app.restore_pending = false
		if !app.library_client.detail.ready &&
		   !app.library_client.detail_loading &&
		   len(app.app_state.last_collection) > 0 {
			source, id, valid := parse_card_uri(app.app_state.last_collection)
			if valid {
				preview := state_collection_preview(&app.app_state, &app.library_client)
				if library.open_detail(&app.library_client, source, id, preview) {
					app.detail_pinned = state_is_pinned(
						&app.app_state,
						app.app_state.last_collection,
					)
					nav_commit(
						&app.nav,
						nav_capture(
							&app.library_client,
							app.filter,
							app.search_mode,
							app.search_kind,
							app.input,
						),
					)
				}
			}
		}
	}
}

// Wheel glides ease toward their targets before the idle check so a
// settling glide keeps frames coming by itself.
app_glide :: proc(app: ^App, frame: ^Frame) {
	smooth_dt := f32(sdl.GetTicksNS() - app.last) / 1e9
	for &glide, area in app.smooth {
		if smooth_step(SCROLL_AREA_ID[area], &glide, smooth_dt) {frame.redraw = true}
	}
	// The autoscroll step runs after layout, so a gliding frame must
	// not take the idle continue. Last frame's flag keeps held-still
	// autoscroll advancing until it parks in the dead zone.
	if app.autoscroll_moving || app.editor.selecting {frame.redraw = true}
}

// Progress, view assembly, layout, cursor and render. Returns what the
// click and cover stages walk.
app_layout :: proc(app: ^App, frame: ^Frame) -> Frame_Visible {
	mouse_x, mouse_y: f32
	frame.buttons = sdl.GetMouseState(&mouse_x, &mouse_y)
	frame.mouse = ui.mouse_position(&app.state, mouse_x, mouse_y)
	if app.editor.selecting {
		ui.editor_drag(&app.state, &app.editor, frame.mouse.x)
		if .LEFT not_in frame.buttons {app.editor.selecting = false}
	}
	clay.SetPointerState({frame.mouse.x, frame.mouse.y}, .LEFT in frame.buttons)
	previous_density := ui.scale(&app.state)
	frame.density = ui.update_scale(&app.state)
	if frame.density != previous_density {
		app.press_point = nil
		clay.ResetMeasureTextCache()
		load_icons(&app.state, &app.textures)
	}

	remote := &app.library_client.remote
	shown_duration := footer_duration(app)
	shown_ms := app.remote_control ? app_remote_position_ms(app) : app.displayed_ms
	frame.seek_enabled =
		shown_duration > 0 && (app.remote_control || app.stage == .Playing || app.stage == .Paused)
	if app.seek_dragging && frame.seek_enabled {
		box := clay.GetElementData(clay.ID("seek_slider")).boundingBox
		preview_x: f32
		_ = sdl.GetMouseState(&preview_x, nil)
		point := ui.mouse_position(&app.state, preview_x, 0)
		shown_ms = seek_position_ms(point.x, box.x, box.width, shown_duration)
	}
	progress := shown_duration > 0 ? f32(shown_ms) / f32(shown_duration) : 0
	soloist_buffering := app_soloist_active(app) && app.soloist_snap.state.buffering
	button := "play"
	if app.stage == .Paused {button = "resume"}
	if app.stage == .Playing || soloist_buffering || app.dj_start.active {button = "pause"}
	if app.remote_control {button = remote.playing ? "pause" : "play"}
	status := ""
	switch app.stage {
	case .Playing:
		status = "Playing from Spotify"
	case .Paused:
		status = "Paused"
	case .Idle:
		status = len(app.title) > 0 ? "Ready to play" : ""
	}
	shown_title := app.title
	shown_status := len(app.artist) > 0 ? app.artist : status
	if app.remote_control {
		shown_title, shown_status = remote.title, remote.artist
		if remote.device != "" {
			if remote.artist != "" {
				shown_status = fmt.tprintf("%s  •  %s", remote.artist, remote.device)
			} else {
				shown_status = fmt.tprintf("Controlling %s", remote.device)
			}
		}
	}
	shown_input := app.input
	if app.library_client.state != .Missing_Client_ID && !app.soloist_setup_open {
		if len(shown_input) == 0 {
			shown_input = app.input_active ? "" : "Search Spotify or paste a track link"
		}
	}
	times: [2][16]u8
	footer_synced := app.footer_uri == app.selected
	shown_cover := footer_cover(app)
	if !app.remote_control {
		if footer_synced {replace_string(&app.displayed_cover, shown_cover)}
		shown_cover = app.displayed_cover
		if app.soloist_snap.state.track.commentary &&
		   app.library_client.detail.live_session &&
		   app.textures.by_key[cover_key(shown_cover)] == nil &&
		   app.library_client.detail.image != "" {
			shown_cover = app.library_client.detail.image
		}
	}
	// The footer links the playing album and each known artist.
	// Only expose live queue links when they belong to the displayed track,
	// so cover, title and artist never split across a track change.
	frame.queue_at = app.play_index >= 0 && app.play_index < len(app.play_queue)
	frame.foot_album, frame.foot_album_uri = "", ""
	frame.foot_artists = nil
	if !app.remote_control {
		if frame.queue_at && footer_synced {
			item := app.play_queue[app.play_index]
			frame.foot_album, frame.foot_album_uri = item.album, item.album_uri
			frame.foot_artists = item.artist_links
		} else if !frame.queue_at {
			played := &app.app_state.last_played
			frame.foot_album, frame.foot_album_uri = played.album, played.album_uri
			if played.artist_uri != "" && app.artist == played.first_artist {
				frame.foot_artists = make([]library.Artist_Link, 1, context.temp_allocator)
				frame.foot_artists[0] = {
					name = played.first_artist,
					uri  = played.artist_uri,
				}
			}
		}
	}
	frame.link_album = len(frame.foot_album_uri) > 0
	if shown_status != app.artist || app.artist == "" {frame.foot_artists = nil}
	active_device := footer_active_device(app)
	// A finished write shows its outcome for a moment; the toast is the
	// only signal that a change the user cannot see actually landed.
	if app.last_write_pending && !app.library_client.write_pending {
		verb := app.library_client.write_removed ? "Removed from" : "Added to"
		if !app.library_client.write_ok {
			verb =
				app.library_client.write_partial ? "Some tracks added; couldn't finish adding to" : app.library_client.write_removed ? "Couldn't remove from" : "Couldn't add to"
		}
		show_toast(app, fmt.tprintf("%s %s", verb, app.library_client.write_name))
	}
	app.last_write_pending = app.library_client.write_pending
	app.width, app.height = ui.size(&app.state)
	// The picker submenu opens while the pointer is over the add row and
	// stays open while it is over the menu or the panel, so the pointer
	// can cross the small gap between them. Boxes are one frame old.
	if app.menu.open {
		add_index := menu_add_index(&app.menu)
		add_box := clay.GetElementData(clay.ID("menu_item", u32(max(add_index, 0)))).boundingBox
		menu_box := clay.GetElementData(clay.ID("context_menu")).boundingBox
		panel_box := clay.GetElementData(clay.ID("playlist_picker_panel")).boundingBox
		corridor := menu_box
		corridor.width += 8 * frame.density
		over_add := add_index >= 0 && point_in_box(frame.mouse, add_box)
		over_picker := point_in_box(frame.mouse, panel_box) || point_in_box(frame.mouse, corridor)
		app.menu.picker_open = over_add || (app.menu.picker_open && over_picker)
	} else {
		app.menu.picker_open = false
	}
	if app.menu.picker_open {rebuild_picker_items(&app.menu, &app.library_client)}
	// A picker is an explicit ask for the full list, so keep paging the
	// sidebar's playlist tab while it is open; the page interval paces it.
	if app.menu.picker_open {library.more(&app.library_client, .Playlists)}
	view := View {
		title              = shown_title,
		status             = shown_status,
		album_linked       = frame.link_album,
		seek_enabled       = frame.seek_enabled,
		artist_links       = frame.foot_artists,
		button             = button,
		progress           = progress,
		elapsed            = duration_text(shown_ms, times[0][:]),
		total              = duration_text(shown_duration, times[1][:]),
		input              = shown_input,
		cover              = shown_cover,
		repeat             = app.repeat,
		shuffle            = app.shuffle,
		volume             = app.volume,
		input_active       = app.input_active,
		input_editor       = &app.editor,
		pinned             = app.detail_pinned,
		search_mode        = app.search_mode,
		releases           = app.library_client.release_feed.open,
		release_filter     = app.release_filter,
		auth_prompt        = frame.auth_prompt,
		setup_error        = app.setup_error,
		can_back           = nav_can_back(&app.nav),
		can_forward        = nav_can_forward(&app.nav),
		search_kind        = app.search_kind,
		menu               = &app.menu,
		queue_open         = app.queue_open,
		queue_items        = app.play_queue[:],
		queue_index        = app.play_index,
		device_open        = app.device_open,
		active_device      = active_device,
		device_rows        = app.library_client.devices[:],
		device_loading     = app.library_client.devices_pending,
		device_error       = app.library_client.devices_error,
		drag_active        = app.dragging,
		drag_x             = frame.mouse.x,
		drag_y             = frame.mouse.y,
		drag_label         = app.drag_label,
		drop_target        = app.drop_target,
		toast              = app.toast,
		scroll_active      = app.autoscroll_container != "",
		scroll_x           = app.autoscroll_anchor.x,
		scroll_y           = app.autoscroll_anchor.y,
		current_uri        = app.remote_control ? remote.uri : app.selected,
		playing            = app.remote_control ? remote.playing : app.stage == .Playing || soloist_buffering || app.dj_start.active,
		soloist_setup      = app.soloist_setup_open,
		soloist_edit_key   = app.soloist_edit_key,
		soloist_status     = app.soloist_snap.status,
		soloist_error      = app.soloist_snap.error,
		soloist_version    = app.soloist_snap.build_version,
		soloist_downloaded = app.soloist_snap.download_done,
		soloist_total      = app.soloist_snap.download_total,
		soloist_lossless   = app.app_state.soloist_lossless,
		dj_active          = !app.dj_start.active && dj_detail_active(app, app.library_client.detail),
		dj_starting        = app.dj_start.active && app.library_client.detail.live_session,
		dj_previous        = app.play_previous[:],
	}
	for &glide, area in app.smooth {
		if !scroll_wheel(SCROLL_AREA_ID[area], frame.wheel.y, frame.density, &glide) {continue}
		if area == .Detail {app.detail_scroll_armed = false}
		break
	}
	t0 := sdl.GetTicksNS()
	now := sdl.GetTicksNS()
	dt := f32(now - app.last) / 1e9
	app.last = now
	clay.UpdateScrollContainers(false, {}, dt)
	_, card_title_height := ui.text_size(
		&app.state,
		"",
		f32(FONT_BODY) * frame.density,
		FONT_MEDIUM,
	)
	_, card_subtitle_height := ui.text_size(&app.state, "", f32(FONT_CAPTION) * frame.density)
	card_text_height := card_title_height + card_subtitle_height
	t1 := sdl.GetTicksNS()
	fx := Button_Fx_Ctx {
		anims       = &app.button_anims,
		press_point = .LEFT in frame.buttons ? app.press_point : nil,
	}
	// Fresh pages start at the top. Warm opens keep the scroll
	// container alive across the switch, so without this the
	// previous page's offset (and glide) would carry over and a
	// long playlist would reopen at its bottom skeleton tail.
	detail_changed :=
		app.library_client.release_feed.open ? app.last_detail_uri != "spoti:releases" : !detail_matches_uri(app.library_client.detail, app.last_detail_uri)
	if detail_changed {
		delete(app.last_detail_uri)
		app.last_detail_uri = strings.clone(
			app.library_client.release_feed.open ? "spoti:releases" : detail_card_uri(app.library_client.detail),
		)
		if data := clay.GetScrollContainerData(clay.ID("detail_rows"));
		   data.found && data.scrollPosition != nil {
			data.scrollPosition.y = 0
		}
		app.smooth[.Detail].target = 0
		app.smooth[.Detail].active = false
	}
	shown_sidebar, target_sidebar := sidebar_motion_step(
		&app.sidebar_motion,
		app.sidebar_width,
		f32(app.width),
		frame.density,
		dt,
		detail_pane_open(&app.library_client, app.restore_pending),
		app.queue_open,
		app.resizing,
	)
	when ODIN_OS == .Windows {view.caption_width = ui.windows_caption_width(app.state.window)}
	commands: clay.ClayArray(clay.RenderCommand)
	visible: Frame_Visible
	for pass in 0 ..< 2 {
		commands, visible = layout(
			view,
			&app.library_client,
			&app.app_state,
			app.filter,
			&app.textures,
			&fx,
			shown_sidebar,
			f32(app.width),
			f32(app.height),
			card_text_height,
			pass == 0 ? dt : 0,
			frame.density,
			&app.state,
			&app.hero_cache,
			target_sidebar,
		)
		// Current dimensions are known only after layout. If history changes
		// the offset, rebuild the visible rows and commands before drawing.
		// The second pass must not advance animations again.
		if !app.detail_scroll_armed ||
		   !app.library_client.detail.ready ||
		   library.detail_loading_visible(&app.library_client) {break}
		scroll_data := clay.GetScrollContainerData(clay.ID("detail_rows"))
		if !scroll_data.found || scroll_data.scrollPosition == nil {break}
		viewport := scroll_data.scrollContainerDimensions.height
		content := scroll_data.contentDimensions.height
		if viewport <= 0 {break}
		loaded := !app.library_client.detail_loading && !app.library_client.detail.has_more
		pos := clamp(app.detail_scroll_target, min(0, viewport - content), 0)
		previous := scroll_data.scrollPosition.y
		scroll_data.scrollPosition.y = pos
		app.smooth[.Detail].target = pos
		app.smooth[.Detail].active = false
		// Keep the target while a partial page is still too short to reach it.
		if pos == app.detail_scroll_target || loaded {app.detail_scroll_armed = false}
		if pos == previous {break}
	}
	app.fx_animating = fx.animating
	app.fx_next_frame = fx.next_frame
	if frame.middle_clicked {
		frame.middle_clicked = false
		for id in ([]string{"queue_rows", "library_grid", "detail_rows"}) {
			if !hit(id, frame.middle_click) {continue}
			data := clay.GetScrollContainerData(clay.ID(id))
			if data.found &&
			   data.contentDimensions.height > data.scrollContainerDimensions.height {
				app.autoscroll_container = id
				app.autoscroll_anchor = frame.middle_click
				if id == "detail_rows" {app.detail_scroll_armed = false}
				break
			}
		}
	}
	if app.autoscroll_container != "" {
		smooth_cancel_id(&app.smooth, app.autoscroll_container)
		data := clay.GetScrollContainerData(clay.ID(app.autoscroll_container))
		if !data.found || .MIDDLE not_in frame.buttons {
			app.autoscroll_container = ""
			app.autoscroll_moving = false
		} else {
			app.autoscroll_moving = autoscroll_step(
				app.autoscroll_container,
				frame.mouse.y - app.autoscroll_anchor.y,
				dt,
				frame.density,
			)
			if app.autoscroll_moving {frame.redraw = true}
		}
	} else {app.autoscroll_moving = false}
	t2 := sdl.GetTicksNS()
	// Widgets request their cursor during layout; drags keep theirs.
	ui.set_cursor(&app.state, app.resizing ? .Resize : layout_cursor)
	// A hidden window keeps layout, input and transport state current but
	// draws nothing: present blocks for frame callbacks the compositor
	// withholds. SDL sends EXPOSED when the window returns.
	if window_visible(&app.state) {
		render(&commands, &app.state, &app.textures)
		ui.frame_done(&app.state)
	}
	trim_cover_textures(&app.textures, app.displayed_cover, footer_cover(app))
	t3 := sdl.GetTicksNS()
	app.stage_sum[0] += f64(t1 - t0) / 1e6
	app.stage_sum[1] += f64(t2 - t1) / 1e6
	app.stage_sum[2] += f64(t3 - t2) / 1e6
	app.stage_max[0] = max(app.stage_max[0], f64(t1 - t0) / 1e6)
	app.stage_max[1] = max(app.stage_max[1], f64(t2 - t1) / 1e6)
	app.stage_max[2] = max(app.stage_max[2], f64(t3 - t2) / 1e6)
	app.stage_n += 1
	if app.stage_n >= 240 {
		diagnostic.frame(
			app.stage_sum[0] / f64(app.stage_n),
			app.stage_sum[1] / f64(app.stage_n),
			app.stage_sum[2] / f64(app.stage_n),
			app.stage_max[0],
			app.stage_max[1],
			app.stage_max[2],
		)
		log.debugf("text measures per frame=%d", app.state.text_measures / u64(app.stage_n))
		app.state.text_measures = 0
		app.stage_sum, app.stage_max, app.stage_n = {}, {}, 0
	}
	return visible
}

// End-of-frame bookkeeping: redraw bump, last-played persist, footer link
// carry-over, state save and the click feedback frame.
app_persist :: proc(app: ^App, frame: ^Frame) {
	resume := time.time_to_unix_nano(http.web_api_resume_at())
	if resume > app.app_state.web_api_resume_ns {
		app.app_state.web_api_resume_ns = resume
		app.state_dirty = true
	}
	if app.order_dirty {app.pending_redraw = true}
	// Persist the last played track. Title and artist change together on
	// the Ready packet, so watch every field, not only the URI.
	// The state holds the saved copy; no shadow variables.
	detail_ready := app.library_client.detail.ready
	collection_changed :=
		detail_ready &&
		!detail_matches_uri(app.library_client.detail, app.app_state.last_collection)
	played_state := &app.app_state.last_played
	playable_selected := strings.has_prefix(app.selected, "spotify:track:")
	if (playable_selected &&
		   (app.selected != played_state.track ||
				   app.title != played_state.title ||
				   app.artist != played_state.artist ||
				   app.player_cover != played_state.cover)) ||
	   (detail_ready &&
			   (collection_changed ||
					   app.app_state.last_saved != app.library_client.detail.liked)) {
		if playable_selected {
			replace_string(&played_state.track, app.selected)
			replace_string(&played_state.title, app.title)
			replace_string(&played_state.artist, app.artist)
			replace_string(&played_state.cover, app.player_cover)
		}
		if detail_ready {
			collection := detail_card_uri(app.library_client.detail)
			replace_string(&app.app_state.last_collection, collection)
			replace_string(&app.app_state.last_name, app.library_client.detail.name)
			app.app_state.last_saved = app.library_client.detail.liked
		}
		app.state_dirty = true
	}
	// Links persist only from a live queue item, never blanked by its
	// absence: the resumed footer keeps linking until a new track lands.
	if app.play_index >= 0 &&
	   app.play_index < len(app.play_queue) &&
	   !app.play_queue[app.play_index].commentary {
		item := app.play_queue[app.play_index]
		item_first, item_first_uri := "", ""
		if len(item.artist_links) > 0 {
			item_first, item_first_uri = item.artist_links[0].name, item.artist_links[0].uri
		}
		if item.album != played_state.album ||
		   item.album_uri != played_state.album_uri ||
		   item_first != played_state.first_artist ||
		   item_first_uri != played_state.artist_uri {
			replace_string(&played_state.album, item.album)
			replace_string(&played_state.album_uri, item.album_uri)
			replace_string(&played_state.first_artist, item_first)
			replace_string(&played_state.artist_uri, item_first_uri)
			app.state_dirty = true
		}
	}
	if frame.restart_playback ||
	   played_state.queue_index != app.play_index ||
	   played_state.shuffle != app.shuffle ||
	   played_state.collection != app.queue_detail {
		played_state.queue_index = app.play_index
		played_state.shuffle = app.shuffle
		replace_string(&played_state.collection, app.queue_detail)
		app.state_dirty = true
	}
	if app.state_dirty {
		app.state_dirty = false
		// Snapshot into an arena and write off the UI thread.
		// Omit DJ commentary entries so persisted resume queues only hold tracks.
		clean_queue := make([dynamic]Play_Item, 0, len(app.play_queue), context.temp_allocator)
		clean_index := -1
		for item, idx in app.play_queue {
			if item.commentary {continue}
			if idx == app.play_index {clean_index = len(clean_queue)}
			append(&clean_queue, item)
		}
		if clean_index < 0 {
			clear(&clean_queue)
			clean_index = 0
		}
		view := app.app_state
		view.last_played.queue = clean_queue
		view.last_played.queue_index = clean_index
		state_saver_queue(&app.state_saver, &view)
	}
	if frame.pressed || frame.clicked {app.first_frame = true}
}

// Display page selection, drag target, on-demand paging and cover uploads
// for what layout made visible.
app_covers :: proc(app: ^App, frame: ^Frame, visible: Frame_Visible) {
	frame.display_page = &app.library_client.pages[app.filter]
	frame.display_kind = app.filter
	if app.search_mode {
		frame.display_page = &app.library_client.search_pages[app.search_kind]
		frame.display_kind = app.search_kind
	}
	app.drop_target = -1
	if app.dragging && frame.display_kind == .Playlists {
		app.drop_target = grid_card_at(frame.display_page, visible.cards, frame.mouse)
	}
	// Pages stream in as the grid nears the bottom; sorting applies to what
	// is loaded, exactly like the reference client. Walking the whole
	// collection would burn the dev-mode quota bucket on every launch.
	if !app.search_mode {load_more_near_bottom(&app.library_client, app.filter, frame.density)}
	if app.library_client.detail.source == .Artist {
		for group in library.Album_Group {
			if detail_needs_more(&app.library_client, visible, group) {
				if library.more_rows(&app.library_client, group) {frame.redraw = true; break}
			}
		}
	} else if target, needed := detail_target_offset(&app.library_client, visible); needed {
		if library.more_rows(&app.library_client, .Album, target) {frame.redraw = true}
	}
	ensure_covers(
		&app.library_client,
		&app.textures,
		frame.display_page,
		footer_cover(app),
		visible,
		app.release_filter,
	)
}
