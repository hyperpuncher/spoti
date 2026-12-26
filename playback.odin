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

Stage :: enum {
	Idle,
	Playing,
	Paused,
}

Play_Item :: struct {
	uri:          string,
	name:         string,
	duration_ms:  int,
	artist:       string, // joined display names
	artist_links: []library.Artist_Link, // owned, in display order
	album:        string,
	album_uri:    string,
	cover:        string,
	source_row:   int, // 1-based collection slot; 0 for manual additions or unknown
	explicit:     bool,
	commentary:   bool, // true for DJ voice breaks (spotify:media: / unknown entity)
	queued:       bool, // added manually; not a row from the playing collection
}

free_play_item :: proc(item: Play_Item) {
	delete(item.uri)
	delete(item.name)
	delete(item.artist)
	for link in item.artist_links {
		delete(link.name)
		delete(link.uri)
	}
	delete(item.artist_links)
	delete(item.album)
	delete(item.album_uri)
	delete(item.cover)
}

free_play_queue :: proc(items: ^[dynamic]Play_Item) {
	for item in items^ {free_play_item(item)}
	delete(items^)
	items^ = nil
}

clone_play_item :: proc(item: $T, fallback_cover: string = "", source_row: int = 0) -> Play_Item {
	row: library.Track_Row
	when T == library.Entry {
		first: [1]library.Artist_Link
		row = {
			uri         = item.uri,
			name        = item.name,
			artists     = item.subtitle,
			album       = item.album,
			album_uri   = item.album_uri,
			image       = item.image,
			duration_ms = item.duration_ms,
		}
		if item.first_artist != "" || item.artist_uri != "" {
			first[0] = {
				name = item.first_artist,
				uri  = item.artist_uri,
			}
			row.artist_links = first[:]
		}
	} else when T == Play_Item {
		row = {
			uri          = item.uri,
			name         = item.name,
			artists      = item.artist,
			artist_links = item.artist_links,
			album        = item.album,
			album_uri    = item.album_uri,
			image_small  = item.cover,
			duration_ms  = item.duration_ms,
		}
	} else {row = item}
	cover := row.image_small != "" ? row.image_small : row.image != "" ? row.image : fallback_cover
	return {
		uri = strings.clone(row.uri),
		name = strings.clone(row.name),
		duration_ms = row.duration_ms,
		artist = strings.clone(row.artists),
		artist_links = library.clone_artist_links(row.artist_links),
		album = strings.clone(row.album),
		album_uri = strings.clone(row.album_uri),
		cover = strings.clone(cover),
		source_row = source_row,
	}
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

build_play_queue :: proc(items: ^[dynamic]Play_Item, rows: []$T, fallback_cover: string = "") {
	free_play_queue(items)
	count := 0
	for item in rows {if item.uri != "" {count += 1}}
	items^ = make([dynamic]Play_Item, 0, count)
	for item, index in rows {
		if item.uri == "" {continue}
		append(items, clone_play_item(item, fallback_cover, source_row = index + 1))
	}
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

soloist_needs_setup :: proc(status: soloist.Status) -> bool {
	return status not_in (bit_set[soloist.Status]{.Ready, .Starting, .Disabled})
}

footer_duration :: proc(app: ^App) -> int {
	return app.remote_control ? app.library_client.remote.duration : app.duration_ms
}

footer_cover :: proc(app: ^App) -> string {
	return app.remote_control ? app.library_client.remote.cover : app.player_cover
}

footer_active_device :: proc(app: ^App) -> string {
	if app_soloist_active(app) && app.soloist_device_id != "" {return app.soloist_device_id}
	if app.remote_control {return app.library_client.remote.device_id}
	for device in app.library_client.devices {if device.active {return device.id}}
	return ""
}

app_is_playing :: proc(app: ^App) -> bool {
	return app.remote_control ? app.library_client.remote.playing : app.stage == .Playing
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
			now_ms := time.to_unix_nanoseconds(time.now()) / 1_000_000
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
		next_stage: Stage = st.playing ? .Playing : (st.track.uri != "" ? .Paused : .Idle)
		if next_stage != app.stage {frame.redraw = true}
		app.stage = next_stage
		if st.track.uri != "" {
			title := st.track.commentary && st.track.name == "" ? "DJ commentary" : st.track.name
			artist := st.track.commentary && st.track.artist == "" ? "DJ" : st.track.artist
			if st.track.uri != app.selected || title != app.title {frame.redraw = true}
			replace_string(&app.selected, st.track.uri)
			replace_string(&app.title, title)
			replace_string(&app.artist, artist)
			replace_string(&app.player_cover, st.track.cover)
			replace_string(&app.displayed_cover, st.track.cover)
			replace_string(&app.footer_uri, st.track.uri)
			app.duration_ms = st.track.duration_ms
		}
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
		app.stage = .Idle
		app.remote_probe_retries = REMOTE_HANDOFF_RETRIES
		app_probe_remote(app)
		frame.redraw = true
	}
}

SEEK_PENDING_WINDOW_MS :: i64(1500)
SEEK_CONFIRM_TOLERANCE_MS :: 2000

// Hold the clicked seek position briefly so the progress bar does not snap
// back to the pre-seek snapshot while Soloist processes the WebSocket seek.
app_begin_optimistic_seek :: proc(app: ^App, position: int, now_ms: i64 = 0) {
	if app.remote_control {
		app.library_client.remote.progress = position
		app.remote_synced_at = sdl.GetTicksNS()
		return
	}
	at_ms := now_ms > 0 ? now_ms : time.to_unix_nanoseconds(time.now()) / 1_000_000
	app.displayed_ms = position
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
	if app.seek_pending_until_ms == 0 {
		return soloist.current_position_ms_at(st, now_ms)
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
	live := soloist.current_position_ms_at(st, now_ms)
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
			app.remote_synced_at = sdl.GetTicksNS()
			if !app_soloist_active(app) {
				device := result.player
				is_soloist :=
					app.soloist_device_id != "" && device.device_id == app.soloist_device_id
				app.remote_control = device.device_id != "" && !is_soloist && !device.restricted
				if app.remote_control {app.remote_probe_retries = 0}
			}
		} else if result.status == 204 {
			app.remote_control = false
		}
	case .Queue_Album:
		if result.ok && len(result.detail.rows) > 0 {
			queued := 0
			for row in result.detail.rows {
				if row.uri == "" {continue}
				if app_soloist_ready(app) && !app.remote_control {
					soloist.send(&app.soloist_client, .Add_To_Queue, row.uri)
					queued += 1
				}
			}
			if queued > 0 {
				show_toast(app, "Added to queue")
			} else {
				show_toast(app, "Couldn't add to queue")
			}
		} else {
			show_toast(app, "Couldn't add to queue")
		}
	}
}

// Add a track or album to Soloist's playback queue.
app_enqueue_uri :: proc(app: ^App, uri: string) -> bool {
	if strings.has_prefix(uri, "spotify:album:") {
		return library.queue_album(&app.library_client, uri)
	}
	if !strings.has_prefix(uri, "spotify:track:") {return false}
	if app_soloist_ready(app) && !app.remote_control {
		soloist.send(&app.soloist_client, .Add_To_Queue, uri)
		show_toast(app, "Added to queue")
		return true
	}
	return false
}

app_restore_play_queue :: proc(app: ^App) {
	played := &app.app_state.last_played
	app.shuffle = played.shuffle
	if played.queue_index < 0 || played.queue_index >= len(played.queue) {return}
	if played.queue[played.queue_index].uri != played.track {return}
	free_play_queue(&app.play_queue)
	app.play_queue, played.queue = played.queue, nil
	app.play_index = played.queue_index
	replace_string(&app.queue_detail, played.collection)
}

// Builds the queue from the open detail. Album track objects carry no album
// block, so those rows would leave the footer title unlinked; stamp them
// from the open page while it is in scope.
queue_detail_rows :: proc(items: ^[dynamic]Play_Item, detail: ^library.Detail) {
	build_play_queue(items, detail.rows[:], detail.image_small)
	stamp_queue_album(items, detail)
}

// Row, menu, and hero playback: optimistically update footer metadata and
// start playback on Soloist or the active remote Connect device.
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
				app.stage == .Playing || app.soloist_snap.state.buffering ? .Pause : .Play,
			)
			return true
		}
		return app_start_dj(app, detail^)
	}
	if index < 0 || index >= len(detail.rows) {return false}
	target_uri := detail.rows[index].uri
	if target_uri == "" {return false}
	context_uri, offset_uri := "", ""
	uris: []string
	switch detail.source {
	case .Album, .Playlist:
		context_uri = detail_card_uri(detail^)
		if index > 0 || app.shuffle {offset_uri = target_uri}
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
	queue_detail_rows(&app.play_queue, detail)
	replace_string(&app.queue_detail, detail_card_uri(detail^))
	start := -1
	for item, at in app.play_queue {
		if item.source_row == index + 1 {start = at; break}
	}
	if start < 0 && len(app.play_queue) > 0 {start = 0}
	if start >= 0 {_ = app_select_play_item(app, start)}
	return true
}

stamp_queue_album :: proc(items: ^[dynamic]Play_Item, detail: ^library.Detail) {
	if detail.source != .Album || len(detail.id) == 0 {return}
	uri := fmt.tprintf("spotify:album:%s", detail.id)
	for &item in items {
		if item.queued || len(item.album_uri) > 0 {continue}
		item.album_uri = strings.clone(uri)
		item.album = strings.clone(detail.name)
	}
}

select_play_item :: proc(items: []Play_Item, index: int, selected, cover: ^string) -> bool {
	if index < 0 || index >= len(items) {return false}
	replace_string(selected, items[index].uri)
	replace_string(cover, items[index].cover)
	return true
}

app_select_play_item :: proc(app: ^App, index: int) -> bool {
	if !select_play_item(app.play_queue[:], index, &app.selected, &app.player_cover) {return false}
	app.play_index = index
	item := app.play_queue[index]
	if item.name != "" {
		replace_string(&app.title, item.name)
		replace_string(&app.artist, item.artist)
		replace_string(&app.footer_uri, item.uri)
		app.duration_ms = item.duration_ms
		app.displayed_ms = 0
		app.seek_pending_until_ms = 0
		if app.remote_control {
			remote := &app.library_client.remote
			replace_string(&remote.uri, item.uri)
			replace_string(&remote.title, item.name)
			replace_string(&remote.artist, item.artist)
			replace_string(&remote.cover, item.cover)
			remote.duration = item.duration_ms
			remote.progress = 0
			remote.playing = true
			app.remote_synced_at = sdl.GetTicksNS()
		}
	}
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
