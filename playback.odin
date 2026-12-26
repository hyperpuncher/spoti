package main

import "core:fmt"
import "core:math"
import "core:strings"
import "core:sync"
import "core:time"
import library "spotify/library"
import soloist "spotify/soloist"
import sdl "vendor:sdl3"

PREVIOUS_RESTART_MS :: 3000

Play_Item :: struct {
	uri:          string,
	name:         string,
	duration_ms:  int,
	artist:       string, // joined display names
	artist_links: []library.Artist_Link, // owned, in display order
	album:        string,
	album_uri:    string,
	cover:        string,
	explicit:     bool,
	commentary:   bool, // true for DJ voice breaks (spotify:media: / unknown entity)
	queued:       bool, // added manually; not a row from the playing collection
}

free_play_item :: proc(item: Play_Item) {
	delete(item.uri)
	delete(item.name)
	delete(item.artist)
	library.free_artist_links(item.artist_links)
	delete(item.album)
	delete(item.album_uri)
	delete(item.cover)
}

free_play_queue :: proc(items: ^[dynamic]Play_Item) {
	for item in items^ {free_play_item(item)}
	delete(items^)
	items^ = nil
}

collect_uris :: proc(rows: []$T, allocator := context.temp_allocator) -> []string {
	uris := make([dynamic]string, 0, min(len(rows), 100), allocator)
	for row in rows {
		if row.uri == "" {continue}
		append(&uris, row.uri)
		if len(uris) >= 100 {break}
	}
	return uris[:]
}

PENDING_PLAY_TIMEOUT_NS :: u64(8 * time.Second)
PENDING_PLAY_DEVICES_INTERVAL_NS :: u64(time.Second)

Pending_Play :: struct {
	active:          bool,
	activated:       bool,
	deadline:        u64, // sdl.GetTicksNS()
	next_devices_at: u64, // sdl.GetTicksNS()
	context_uri:     string,
	offset_uri:      string,
	uris:            [dynamic]string,
}

clear_pending_play :: proc(p: ^Pending_Play) {
	delete(p.context_uri)
	delete(p.offset_uri)
	for uri in p.uris {delete(uri)}
	delete(p.uris)
	p^ = {}
}

set_pending_play :: proc(
	p: ^Pending_Play,
	context_uri, offset_uri: string,
	uris: []string,
	now_ns: u64 = 0,
) {
	clear_pending_play(p)
	at := now_ns != 0 ? now_ns : sdl.GetTicksNS()
	p.active = true
	p.deadline = at + PENDING_PLAY_TIMEOUT_NS
	p.next_devices_at = at
	p.context_uri = strings.clone(context_uri)
	p.offset_uri = strings.clone(offset_uri)
	if len(uris) > 0 {
		p.uris = make([dynamic]string, 0, len(uris))
		for uri in uris {append(&p.uris, strings.clone(uri))}
	}
}

app_advance_pending_play :: proc(app: ^App, now_ns: u64 = 0) {
	if !app.pending_play.active {return}
	now := now_ns != 0 ? now_ns : sdl.GetTicksNS()
	if app.soloist_device_id != "" {
		app_begin_play_start(app)
		_ = library.play_context(
			&app.library_client,
			app.soloist_device_id,
			app.pending_play.context_uri,
			app.pending_play.offset_uri,
			app.pending_play.uris[:],
		)
		clear_pending_play(&app.pending_play)
		return
	}
	if now >= app.pending_play.deadline {
		clear_pending_play(&app.pending_play)
		show_toast(app, "Couldn't start playback")
		return
	}
	if !app.pending_play.activated && !app_soloist_active(app) {
		app.pending_play.activated = true
		soloist.send(&app.soloist_client, .Activate)
	}
	if !app.library_client.devices_pending && now >= app.pending_play.next_devices_at {
		app.pending_play.next_devices_at = now + PENDING_PLAY_DEVICES_INTERVAL_NS
		_ = library.refresh_devices(&app.library_client)
	}
}

app_soloist_ready :: proc(app: ^App) -> bool {
	return app.soloist_snap.status == .Ready
}

app_soloist_active :: proc(app: ^App) -> bool {
	return app.soloist_snap.status == .Ready && app.soloist_snap.state.active
}

DJ_START_TIMEOUT_MS :: u64(3000)

DJ_Start :: struct {
	active:     bool,
	started_at: u64,
	prev_track: string,
	prev_gen:   u64,
}

clear_dj_start :: proc(s: ^DJ_Start) {
	delete(s.prev_track)
	s^ = {}
}

// True when the open dynamic playlist (e.g. Spotify AI DJ) is the live Soloist context.
dj_detail_active :: proc(app: ^App, detail: library.Detail) -> bool {
	return(
		detail.ready &&
		detail.live_session &&
		app_soloist_active(app) &&
		detail_matches_uri(detail, app.soloist_snap.state.context_uri) \
	)
}

// Start or restart a live DJ session and suppress the stale pre-play Soloist
// snapshot until the fresh session begins buffering or playing.
app_start_dj :: proc(app: ^App, detail: library.Detail) -> bool {
	uri := detail_card_uri(detail)
	if uri == "" || !app_start_playback(app, uri) {return false}
	replace_string(&app.queue_detail, uri)
	app.dj_start.active = true
	app.dj_start.started_at = sdl.GetTicks()
	replace_string(&app.dj_start.prev_track, app.soloist_snap.state.track.uri)
	app.dj_start.prev_gen = app.soloist_snap.queue_gen
	return true
}

SOLOIST_ACTIVE_STATUSES :: bit_set[soloist.Status]{.Ready, .Starting, .Disabled}

soloist_needs_setup :: proc(status: soloist.Status) -> bool {
	return status not_in SOLOIST_ACTIVE_STATUSES
}

Playback_Source :: enum {
	Idle,
	Local,
	Remote,
}

// Unified frame-scoped snapshot of the active playback target: live remote
// Connect state, live Soloist WebSocket state, or last_played when idle.
Playback_View :: struct {
	source:       Playback_Source,
	playing:      bool,
	buffering:    bool,
	uri:          string,
	title:        string,
	artist:       string,
	album:        string,
	album_uri:    string,
	artist_links: []library.Artist_Link,
	cover:        string,
	device:       string,
	device_id:    string,
	position_ms:  int,
	duration_ms:  int,
	commentary:   bool,
}

current_playback :: proc(app: ^App) -> Playback_View {
	if app.remote_control {
		remote := &app.library_client.remote
		return {
			source = .Remote,
			playing = remote.playing,
			uri = remote.uri,
			title = remote.title,
			artist = remote.artist,
			album = remote.album,
			album_uri = remote.album_uri,
			artist_links = remote.artist_links,
			cover = remote.cover,
			device = remote.device,
			device_id = remote.device_id,
			position_ms = app_remote_position_ms(app),
			duration_ms = remote.duration,
		}
	}
	if app_soloist_active(app) {
		st := &app.soloist_snap.state
		title := st.track.commentary && st.track.name == "" ? "DJ commentary" : st.track.name
		artist := st.track.commentary && st.track.artist == "" ? "DJ" : st.track.artist
		album, album_uri := st.track.album, st.track.album_uri
		artist_links: []library.Artist_Link
		if app.play_index >= 0 &&
		   app.play_index < len(app.play_queue) &&
		   app.play_queue[app.play_index].uri == st.track.uri {
			item := app.play_queue[app.play_index]
			album, album_uri, artist_links = item.album, item.album_uri, item.artist_links
		}
		return {
			source = .Local,
			playing = st.playing,
			buffering = st.buffering,
			uri = st.track.uri,
			title = title,
			artist = artist,
			album = album,
			album_uri = album_uri,
			artist_links = artist_links,
			cover = st.track.cover,
			device_id = app.soloist_device_id,
			position_ms = app.displayed_ms,
			duration_ms = st.track.duration_ms,
			commentary = st.track.commentary,
		}
	}
	played := &app.app_state.last_played
	artist_links: []library.Artist_Link
	if played.artist_uri != "" &&
	   played.first_artist != "" &&
	   played.artist == played.first_artist {
		artist_links = make([]library.Artist_Link, 1, context.temp_allocator)
		artist_links[0] = {
			name = played.first_artist,
			uri  = played.artist_uri,
		}
	}
	active_device := ""
	for device in app.library_client.devices {if device.active {active_device = device.id; break}}
	return {
		source = .Idle,
		uri = played.track,
		title = played.title,
		artist = played.artist,
		album = played.album,
		album_uri = played.album_uri,
		artist_links = artist_links,
		cover = played.cover,
		device_id = active_device,
	}
}

app_soloist_playing :: proc(app: ^App) -> bool {
	return app_soloist_active(app) && app.soloist_snap.state.playing
}

app_is_playing :: proc(app: ^App) -> bool {
	return app.remote_control ? app.library_client.remote.playing : app_soloist_playing(app)
}

REMOTE_DRIFT_TOLERANCE_MS :: 1200

// Keep the local monotonic clock across periodic Web API polls when the same
// remote track stays within normal HTTP round-trip jitter.
reconcile_remote_progress :: proc(app: ^App, incoming: ^library.Player_State, now_ns: u64) {
	prev := app.library_client.remote
	if !app.remote_control || app.remote_synced_at == 0 {return}
	if !prev.playing || !incoming.playing {return}
	if prev.uri == "" || incoming.uri != prev.uri || incoming.device_id != prev.device_id {return}
	predicted := app_remote_position_ms(app, now_ns)
	if abs(incoming.progress - predicted) <= REMOTE_DRIFT_TOLERANCE_MS {
		incoming.progress = predicted
	}
}

app_remote_position_ms :: proc(app: ^App, now_ns: u64 = 0) -> int {
	remote := app.library_client.remote
	pos := remote.progress
	if remote.playing && app.remote_synced_at > 0 {
		now := now_ns != 0 ? now_ns : sdl.GetTicksNS()
		if now > app.remote_synced_at {
			pos += int((now - app.remote_synced_at) / u64(time.Millisecond))
		}
	}
	return clamp(pos, 0, max(0, remote.duration))
}

app_set_remote_playing :: proc(app: ^App, playing: bool, now_ns: u64 = 0) {
	now := now_ns != 0 ? now_ns : sdl.GetTicksNS()
	app.library_client.remote.progress = app_remote_position_ms(app, now)
	app.library_client.remote.playing = playing
	app.remote_synced_at = now
	_ = library.send_player_command(&app.library_client, playing ? .Play : .Pause)
}

app_remote_probe_deadline :: proc(app: ^App) -> (deadline: u64, ok: bool) {
	if app.remote_control {
		deadline = app.remote_polled_at + REMOTE_POLL_NS
		if app.remote_refresh_at != 0 {deadline = min(deadline, app.remote_refresh_at)}
		return deadline, true
	}
	if !app_soloist_active(app) && app.remote_probe_retries > 0 {
		return app.remote_polled_at + REMOTE_PROBE_RETRY_NS, true
	}
	return 0, false
}

app_probe_remote :: proc(app: ^App) {
	app.remote_polled_at = sdl.GetTicksNS()
	app.remote_refresh_at = 0
	_ = library.refresh_player_state(&app.library_client)
}

app_open_soloist_setup :: proc(app: ^App, edit_key: bool = false) {
	app.soloist_setup_open = true
	app.soloist_edit_key = edit_key
	replace_string(&app.setup_error, "")
	if edit_key || app.soloist_snap.status == .Missing_Key {
		ui_reset_input(app)
	}
	app.pending_redraw = true
}

// Start playback on the active remote device, on Soloist via local WebSocket,
// or via Web API PUT /v1/me/player/play targeting Soloist when an offset or
// track list is needed. Opens Soloist setup if no playback target is ready.
app_start_playback :: proc(
	app: ^App,
	context_uri: string,
	offset_uri: string = "",
	uris: []string = nil,
) -> bool {
	clear_pending_play(&app.pending_play)
	if app.remote_control && app.library_client.remote.device_id != "" {
		return library.play_context(
			&app.library_client,
			app.library_client.remote.device_id,
			context_uri,
			offset_uri,
			uris,
		)
	}
	if app_soloist_ready(app) {
		app_begin_play_start(app)
		if len(uris) == 0 && offset_uri == "" && context_uri != "" {
			soloist.send(&app.soloist_client, .Play_Uri, context_uri)
			return true
		}
		if len(uris) == 1 && context_uri == "" {
			soloist.send(&app.soloist_client, .Play_Uri, uris[0])
			return true
		}
		if app.soloist_device_id == "" {
			set_pending_play(&app.pending_play, context_uri, offset_uri, uris)
			app_advance_pending_play(app)
			return true
		}
		if !app_soloist_active(app) {
			soloist.send(&app.soloist_client, .Activate)
		}
		return library.play_context(
			&app.library_client,
			app.soloist_device_id,
			context_uri,
			offset_uri,
			uris,
		)
	}
	if app.soloist_snap.status == .Starting {
		set_pending_play(&app.pending_play, context_uri, offset_uri, uris)
		return true
	}
	// Fall back to any active Connect device when Soloist is not set up.
	for device in app.library_client.devices {
		if device.active && !device.restricted {
			app.remote_control = true
			return library.play_context(
				&app.library_client,
				device.id,
				context_uri,
				offset_uri,
				uris,
			)
		}
	}
	app_open_soloist_setup(app)
	return false
}

// Mirror Soloist's current track, upcoming queue, and recently played tracks,
// reusing album_uri and artist_links from existing items or the open detail page.
sync_soloist_queue :: proc(app: ^App) {
	old := app.play_queue
	defer free_play_queue(&old)
	old_prev := app.play_previous
	defer free_play_queue(&old_prev)
	st := app.soloist_snap.state
	count := (st.track.uri != "" ? 1 : 0) + len(app.soloist_snap.queue)
	app.play_queue = make([dynamic]Play_Item, 0, count)
	detail := &app.library_client.detail
	enrich := proc(
		info: soloist.Track_Info,
		old: []Play_Item,
		detail: ^library.Detail,
	) -> Play_Item {
		album_uri := info.album_uri
		artist_links: []library.Artist_Link
		if len(info.artists) > 0 {
			artist_links = make([]library.Artist_Link, len(info.artists))
			for a, i in info.artists {
				artist_links[i] = {
					name = strings.clone(a.name),
					uri  = strings.clone(a.uri),
				}
			}
		}
		borrowed_links: []library.Artist_Link
		if album_uri == "" || len(artist_links) == 0 {
			for prev in old {
				if prev.uri != info.uri {continue}
				if album_uri == "" && prev.album_uri != "" {album_uri = prev.album_uri}
				if len(artist_links) == 0 &&
				   len(borrowed_links) == 0 &&
				   len(prev.artist_links) > 0 {
					borrowed_links = prev.artist_links
				}
				if album_uri != "" && (len(artist_links) > 0 || len(borrowed_links) > 0) {break}
			}
		}
		if album_uri == "" || (len(artist_links) == 0 && len(borrowed_links) == 0) {
			for row in detail.rows {
				if row.uri != info.uri {continue}
				if album_uri == "" {
					album_uri = row.album_uri
					if album_uri == "" && detail.source == .Album && detail.id != "" {
						album_uri = library.library_uri(.Album, detail.id, context.temp_allocator)
					}
				}
				if len(artist_links) == 0 && len(borrowed_links) == 0 {
					borrowed_links = row.artist_links
				}
				break
			}
		}
		if len(artist_links) == 0 && len(borrowed_links) > 0 {
			artist_links = library.clone_artist_links(borrowed_links)
		}
		return {
			uri = strings.clone(info.uri),
			name = strings.clone(info.name),
			duration_ms = info.duration_ms,
			artist = strings.clone(info.artist),
			artist_links = artist_links,
			album = strings.clone(info.album),
			album_uri = strings.clone(album_uri),
			cover = strings.clone(info.cover),
			explicit = info.explicit,
			commentary = info.commentary,
			queued = info.queued,
		}
	}
	if st.track.uri != "" {
		append(&app.play_queue, enrich(st.track, old[:], detail))
	}
	for q in app.soloist_snap.queue {
		append(&app.play_queue, enrich(q, old[:], detail))
	}
	app.play_previous = make([dynamic]Play_Item, 0, len(app.soloist_snap.previous))
	for p in app.soloist_snap.previous {
		if p.commentary {continue}
		append(&app.play_previous, enrich(p, old_prev[:], detail))
	}
	app.play_index = st.track.uri != "" ? 0 : -1
}

app_soloist_sync :: proc(app: ^App, frame: ^Frame) {
	// Fast path: skip locking and deep-cloning the queue when Soloist has no
	// new state, only interpolating the live progress clock.
	ver := sync.atomic_load(&app.soloist_client.version)
	changed := ver != app.soloist_version
	prev_status := app.soloist_snap.status
	prev_active := app.soloist_snap.state.active
	prev_playing := app.soloist_snap.state.playing
	prev_buffering := app.soloist_snap.state.buffering
	prev_queue_gen := app.soloist_snap.queue_gen
	prev_track := ""
	prev_track_name := ""
	if changed {
		prev_track = strings.clone(app.soloist_snap.state.track.uri, context.temp_allocator)
		prev_track_name = strings.clone(app.soloist_snap.state.track.name, context.temp_allocator)
		soloist.free_snapshot(&app.soloist_snap)
		app.soloist_snap = soloist.snapshot(&app.soloist_client)
		app.soloist_version = ver
	}

	if changed && app.soloist_snap.status != prev_status {
		frame.redraw = true
		if app.soloist_snap.status == .Ready {
			if app.soloist_setup_open {
				app.soloist_setup_open = false
				app.soloist_edit_key = false
			}
			_ = library.refresh_devices(&app.library_client)
		} else if soloist_needs_setup(app.soloist_snap.status) &&
		   app.library_client.state == .Ready {
			app.soloist_setup_open = true
		}
	}

	if changed && app.soloist_snap.status == .Downloading {
		frame.redraw = true
	}

	if app.soloist_snap.status != .Ready {return}

	// Match Soloist's Connect device ID from the Web API devices list.
	target_name := app.soloist_snap.device_name != "" ? app.soloist_snap.device_name : "spoti"
	for device in app.library_client.devices {
		if strings.equal_fold(device.name, target_name) {
			replace_string(&app.soloist_device_id, device.id)
			break
		}
	}
	st := app.soloist_snap.state
	if changed && prev_active && !st.active {
		clear_pending_play(&app.pending_play)
	}
	app_advance_pending_play(app)
	if app.dj_start.active {
		if sdl.GetTicks() - app.dj_start.started_at >= DJ_START_TIMEOUT_MS {
			clear_dj_start(&app.dj_start)
			frame.redraw = true
		} else if changed && st.active {
			matches := detail_matches_uri(app.library_client.detail, st.context_uri)
			if st.context_uri != "" && !matches {
				clear_dj_start(&app.dj_start)
				frame.redraw = true
			} else if matches &&
			   (st.playing || (st.buffering && len(app.soloist_snap.queue) > 0)) &&
			   (st.track.commentary ||
					   st.track.uri != app.dj_start.prev_track ||
					   app.soloist_snap.queue_gen != app.dj_start.prev_gen) {
				clear_dj_start(&app.dj_start)
				frame.redraw = true
			}
		}
	}
	if st.active {
		if !app.seek_dragging {
			now_ms := now_unix_ms()
			track_changed := changed && st.track.uri != prev_track
			app.displayed_ms = app_resolve_displayed_ms(
				app,
				st,
				changed,
				track_changed,
				prev_playing,
				now_ms,
			)
		}
		if !changed {return}
		if !prev_active {
			app.remote_control = false
			app.remote_probe_retries = 0
			app.remote_refresh_at = 0
		}
		if !prev_active || st.playing != prev_playing || st.buffering != prev_buffering {
			frame.redraw = true
		}
		if st.track.uri != prev_track || st.track.name != prev_track_name {frame.redraw = true}
		if st.context_uri != "" {
			replace_string(&app.queue_detail, st.context_uri)
		}
		app.shuffle = st.shuffle
		app.repeat = st.repeat != .Off
		if !app.volume_dragging && st.volume >= 0 {
			vol := f32(clamp(st.volume, 0, 100)) / 100.0
			if math.abs(vol - app.volume) > 0.005 {
				app.volume = vol
				app.app_state.volume = vol
				frame.redraw = true
			}
		}
		if app.soloist_snap.queue_gen != prev_queue_gen ||
		   st.track.uri != prev_track ||
		   st.track.name != prev_track_name ||
		   !prev_active {
			sync_soloist_queue(app)
			frame.redraw = true
		}
	} else if changed && prev_active {
		app.seek_pending_until_ms = 0
		app.play_start_until_ms = 0
		app.remote_probe_retries = REMOTE_HANDOFF_RETRIES
		app_probe_remote(app)
		frame.redraw = true
	}
}

SEEK_PENDING_WINDOW_MS :: i64(1500)
PLAY_START_WINDOW_MS :: i64(2500)
SEEK_CONFIRM_TOLERANCE_MS :: 2000

now_unix_ms :: proc() -> i64 {
	return time.to_unix_nanoseconds(time.now()) / i64(time.Millisecond)
}

// Hold the progress bar at 0:00 while starting a new local track so activating
// Soloist does not flash the previous Spotify Connect session's timestamp.
app_begin_play_start :: proc(app: ^App, now_ms: i64 = 0) {
	at_ms := now_ms > 0 ? now_ms : now_unix_ms()
	app.displayed_ms = 0
	app.seek_pending_until_ms = 0
	app.play_start_until_ms = at_ms + PLAY_START_WINDOW_MS
}

// Hold the clicked seek position briefly so the progress bar does not snap
// back to the pre-seek snapshot while Soloist processes the WebSocket seek.
app_begin_optimistic_seek :: proc(app: ^App, position: int, now_ms: i64 = 0) {
	if app.remote_control {
		app.library_client.remote.progress = position
		app.remote_synced_at = sdl.GetTicksNS()
		return
	}
	at_ms := now_ms > 0 ? now_ms : now_unix_ms()
	app.displayed_ms = position
	app.play_start_until_ms = 0
	app.seek_pending_ms = position
	app.seek_pending_at_ms = at_ms
	app.seek_pending_until_ms = at_ms + SEEK_PENDING_WINDOW_MS
	app.soloist_snap.state.position_ms = position
	app.soloist_snap.state.timestamp_ms = at_ms
}

app_resolve_displayed_ms :: proc(
	app: ^App,
	st: soloist.Playback_State,
	changed, track_changed, prev_playing: bool,
	now_ms: i64,
) -> int {
	if app.pending_play.active {return 0}
	live := soloist.current_position_ms_at(st, now_ms)
	if app.play_start_until_ms != 0 {
		if (st.playing && live <= SEEK_CONFIRM_TOLERANCE_MS) || now_ms >= app.play_start_until_ms {
			app.play_start_until_ms = 0
		} else {
			return 0
		}
	}
	if app.seek_pending_until_ms == 0 {
		return live
	}
	if track_changed || now_ms >= app.seek_pending_until_ms {
		app.seek_pending_until_ms = 0
		return soloist.current_position_ms_at(st, now_ms)
	}
	if changed && prev_playing && !st.playing {
		frozen := st
		frozen.playing = true
		frozen.position_ms = app.seek_pending_ms
		frozen.timestamp_ms = app.seek_pending_at_ms
		if frozen.speed <= 0 {frozen.speed = 1}
		app.seek_pending_ms = soloist.current_position_ms_at(frozen, now_ms)
		app.seek_pending_at_ms = now_ms
	} else if changed && !prev_playing && st.playing {
		app.seek_pending_at_ms = now_ms
	}
	optimistic := st
	optimistic.position_ms = app.seek_pending_ms
	optimistic.timestamp_ms = app.seek_pending_at_ms
	if optimistic.playing && optimistic.speed <= 0 {optimistic.speed = 1}
	expected := soloist.current_position_ms_at(optimistic, now_ms)
	if changed &&
	   st.timestamp_ms >= app.seek_pending_at_ms - 50 &&
	   abs(live - expected) <= SEEK_CONFIRM_TOLERANCE_MS {
		app.seek_pending_until_ms = 0
		return live
	}
	return expected
}

app_library_result :: proc(result: ^library.Result, user_data: rawptr) {
	app := (^App)(user_data)
	#partial switch result.kind {
	case .Transfer:
		if !result.ok {show_toast(app, "Couldn't transfer playback"); return}
		clear_pending_play(&app.pending_play)
		show_toast(app, "Playback transferred")
		if result.device_id == app.soloist_device_id && app.soloist_device_id != "" {
			app.remote_control = false
			return
		}
		app.seek_dragging = false
		app.seek_pending_until_ms = 0
		app.play_start_until_ms = 0
		app.remote_control = true
		app.remote_probe_retries = REMOTE_HANDOFF_RETRIES
		app_probe_remote(app)
		_ = library.refresh_devices(&app.library_client)
	case .Like:
		if result.source == .Liked {
			if result.ok {
				show_toast(app, result.liked ? "Saved to Liked Songs" : "Removed from Liked Songs")
			} else {
				show_toast(app, "Couldn't update Liked Songs")
			}
		}
	case .Command:
		if result.ok && app.remote_control && result.command != .Volume {
			app.remote_refresh_at = sdl.GetTicksNS() + REMOTE_ACTION_PROBE_NS
		}
	case .Play_Context:
		if !result.ok {
			show_toast(app, "Couldn't start playback")
			_ = library.refresh_devices(&app.library_client)
		} else if app.remote_control {
			app.remote_refresh_at = sdl.GetTicksNS() + REMOTE_ACTION_PROBE_NS
		}
	case .Player_State:
		if result.ok {
			now := sdl.GetTicksNS()
			reconcile_remote_progress(app, &result.player, now)
			app.remote_synced_at = now
			device := result.player
			if !app_soloist_active(app) {
				is_soloist :=
					app.soloist_device_id != "" && device.device_id == app.soloist_device_id
				app.remote_control = device.device_id != "" && !is_soloist && !device.restricted
				if app.remote_control {app.remote_probe_retries = 0}
			}
			if app.remote_control {
				app.shuffle = device.shuffle
				app.repeat = device.repeat
				if !app.volume_dragging && device.volume >= 0 {
					app.volume = f32(device.volume) / 100.0
				}
			}
		} else if result.status == 204 {
			app.remote_control = false
		}
	case .Queue_Album:
		if result.ok && len(result.detail.rows) > 0 {
			queued := 0
			for row in result.detail.rows {
				if row.uri == "" {continue}
				if enqueue_track(app, row.uri) {queued += 1}
			}
			show_toast(app, queued > 0 ? "Added to queue" : "Couldn't add to queue")
		} else {
			show_toast(app, "Couldn't add to queue")
		}
	}
}

enqueue_track :: proc(app: ^App, uri: string) -> bool {
	if app.remote_control {
		return library.send_player_command(&app.library_client, .Add_To_Queue, 0, uri)
	}
	if app_soloist_ready(app) {
		soloist.send(&app.soloist_client, .Add_To_Queue, uri)
		return true
	}
	return false
}

// Add a track or album to Soloist or the active remote Connect queue.
app_enqueue_uri :: proc(app: ^App, uri: string) -> bool {
	if strings.has_prefix(uri, "spotify:album:") {
		return library.queue_album(&app.library_client, uri)
	}
	if !strings.has_prefix(uri, "spotify:track:") {return false}
	if enqueue_track(app, uri) {
		show_toast(app, "Added to queue")
		return true
	}
	return false
}

// Optimistic footer update for the polled remote path and cold-start idle state.
// Active local Soloist updates directly from its loopback WebSocket.
app_note_optimistic_track :: proc(app: ^App, item: Play_Item) {
	if item.uri == "" || item.name == "" {return}
	if app.remote_control {
		remote := &app.library_client.remote
		replace_string(&remote.uri, item.uri)
		replace_string(&remote.title, item.name)
		replace_string(&remote.artist, item.artist)
		replace_string(&remote.album, item.album)
		replace_string(&remote.album_uri, item.album_uri)
		library.free_artist_links(remote.artist_links)
		remote.artist_links = library.clone_artist_links(item.artist_links)
		replace_string(&remote.cover, item.cover)
		remote.duration = item.duration_ms
		remote.progress = 0
		remote.playing = true
		app.remote_synced_at = sdl.GetTicksNS()
	} else if !app_soloist_active(app) {
		played := &app.app_state.last_played
		replace_string(&played.track, item.uri)
		replace_string(&played.title, item.name)
		replace_string(&played.artist, item.artist)
		replace_string(&played.album, item.album)
		replace_string(&played.album_uri, item.album_uri)
		replace_string(&played.cover, item.cover)
		first_artist, artist_uri := "", ""
		if len(item.artist_links) > 0 {
			first_artist, artist_uri = item.artist_links[0].name, item.artist_links[0].uri
		}
		replace_string(&played.first_artist, first_artist)
		replace_string(&played.artist_uri, artist_uri)
	}
}

// Row, menu, and hero playback on Soloist or the active remote Connect device.
app_queue_detail :: proc(app: ^App, index: int) -> bool {
	detail := &app.library_client.detail
	if detail.live_session {
		if app.dj_start.active {
			clear_dj_start(&app.dj_start)
			soloist.send(&app.soloist_client, .Pause)
			return true
		}
		if dj_detail_active(app, detail^) {
			soloist.send(
				&app.soloist_client,
				app_soloist_playing(app) || app.soloist_snap.state.buffering ? .Pause : .Play,
			)
			return true
		}
		return app_start_dj(app, detail^)
	}
	if index < 0 || index >= len(detail.rows) {return false}
	row := detail.rows[index]
	if row.uri == "" {return false}
	context_uri, offset_uri := "", ""
	uris: []string
	switch detail.source {
	case .Album, .Playlist:
		context_uri = detail_card_uri(detail^)
		if index > 0 || app.shuffle {offset_uri = row.uri}
	case .Artist:
		if index == 0 {
			context_uri = detail_card_uri(detail^)
		} else {
			uris = collect_uris(detail.rows[index:])
		}
	case .Liked, .Radio:
		uris = collect_uris(detail.rows[index:])
	}
	if !app_start_playback(app, context_uri, offset_uri, uris) {return false}
	replace_string(&app.queue_detail, detail_card_uri(detail^))
	album, album_uri := row.album, row.album_uri
	if album_uri == "" && detail.source == .Album && detail.id != "" {
		album = detail.name
		album_uri = library.library_uri(.Album, detail.id, context.temp_allocator)
	}
	cover :=
		row.image_small != "" ? row.image_small : row.image != "" ? row.image : detail.image_small
	app_note_optimistic_track(
		app,
		{
			uri = row.uri,
			name = row.name,
			artist = row.artists,
			album = album,
			album_uri = album_uri,
			cover = cover,
			duration_ms = row.duration_ms,
			artist_links = row.artist_links,
		},
	)
	return true
}

REMOTE_VOLUME_NS :: 150_000_000
SOLOIST_VOLUME_NS :: 50_000_000

app_send_remote_volume :: proc(app: ^App) {
	if !app.remote_volume_pending {return}
	now := sdl.GetTicksNS()
	if now < app.remote_volume_at {return}
	percent := int(app.volume * 100 + 0.5)
	if app.remote_control {
		_ = library.send_player_command(&app.library_client, .Volume, percent)
		app.remote_volume_at = now + REMOTE_VOLUME_NS
	} else if app_soloist_ready(app) {
		soloist.send(&app.soloist_client, .Volume, value = clamp(percent, 0, 100))
		app.remote_volume_at = now + SOLOIST_VOLUME_NS
	}
	app.remote_volume_pending = false
}

seek_position_ms :: proc(x, left, width: f32, duration_ms: int) -> int {
	if width <= 0 || duration_ms <= 0 {return 0}
	return min(duration_ms - 1, int(clamp((x - left) / width, 0, 1) * f32(duration_ms)))
}

duration_text :: proc(duration_ms: int, buffer: []u8) -> string {
	seconds := max(0, duration_ms) / 1000
	return fmt.bprintf(buffer, "%d:%02d", seconds / 60, seconds % 60)
}

duration_text_alloc :: proc(duration_ms: int) -> string {
	buffer: [32]u8
	return strings.clone(duration_text(duration_ms, buffer[:]), context.temp_allocator)
}
