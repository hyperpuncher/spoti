package main

import "base:runtime"
import "core:strings"
import "core:sync"
import "core:sync/chan"
import "core:thread"
import diagnostic "diagnostic"
import connect "spotify/connect"
import library "spotify/library"
import mpris "spotify/mpris"
import player "spotify/player"
import session "spotify/session"
import clay "vendor/clay"
import sdl "vendor:sdl3"

// Drag and drop, volume, shuffle, repeat, MPRIS commands, footer links,
// seeking and the play/pause/next/previous transport.
app_transport :: proc(app: ^App, frame: ^Frame, visible: Frame_Visible) {
	incoming_load := false
	if app.drag_candidate && .LEFT in frame.buttons {
		if !app.dragging &&
		   drag_started(frame.mouse, app.drag_start, DRAG_THRESHOLD * frame.density) {
			app.dragging = true
		}
	}
	if app.drag_candidate && .LEFT not_in frame.buttons {
		if app.dragging {
			if frame.display_kind == .Playlists {
				if index := grid_card_at(frame.display_page, visible.cards, frame.mouse);
				   index >= 0 {
					entry := frame.display_page.items[index]
					if strings.has_prefix(entry.uri, "spotify:playlist:") {
						_ = library.queue_playlist_write(
							&app.library_client,
							entry.uri[len("spotify:playlist:"):],
							entry.name,
							app.drag_uri,
						)
					}
				}
			}
		} else if app.drag_index >= 0 &&
		   app.drag_index < len(app.library_client.detail.rows) &&
		   app.library_client.detail.rows[app.drag_index].uri != "" {
			index := app.drag_index
			frame.track_selected = app_queue_detail(app, index)
			if frame.track_selected {
				state_note_recent(&app.app_state, detail_card_uri(app.library_client.detail))
				app.order_dirty = true
				app.state_dirty = true
			}
		}
		app.drag_candidate = false
		app.dragging = false
		app.drag_index = -1
	}
	if app.resizing {
		if .LEFT not_in frame.buttons {
			app.resizing = false
			app.state_dirty = true
		} else {
			app.sidebar_width = clamp(
				frame.mouse.x / frame.density,
				SIDEBAR_MIN,
				sidebar_max_width(f32(app.width), frame.density),
			)
		}
		frame.redraw = true
	}
	if app.scrollbar_drag.container != "" {
		if .LEFT not_in frame.buttons {
			app.scrollbar_drag = {}
		} else if drag_scrollbar(&app.scrollbar_drag, frame.mouse.y, frame.density) {
			smooth_cancel_id(&app.smooth, app.scrollbar_drag.container)
			frame.redraw = true
		}
	}
	if frame.clicked && hit("volume_slider", frame.mouse_click) {app.volume_dragging = true}
	if app.volume_dragging {
		box := clay.GetElementData(clay.ID("volume_slider")).boundingBox
		if box.width > 0 {
			app.volume = clamp((frame.mouse.x - box.x) / box.width, 0, 1)
			app.app_state.volume = app.volume
			if app.stream != nil {_ = sdl.SetAudioStreamGain(app.stream, volume_gain(app.volume))}
			if app.remote_control {app.remote_volume_pending = true}
		}
		if .LEFT not_in frame.buttons {
			app.volume_dragging = false
			app.remote_volume_at = 0 // send the final value now
			// Save once when the drag ends; the live value already feeds audio.
			app.state_dirty = true
		}
		app.first_frame = true
	}
	if frame.clicked &&
	   (hit("footer_shuffle", frame.mouse_click) ||
			   detail_play_enabled(&app.library_client) &&
				   hit("hero_shuffle", frame.mouse_click)) {
		app.shuffle = !app.shuffle
		app.play_index = reorder_play_queue(app.play_queue[:], app.play_index, app.shuffle)
		if app.remote_control {
			_ = library.send_player_command(&app.library_client, .Shuffle, app.shuffle ? 1 : 0)
		}
	}
	if frame.clicked && hit("footer_repeat", frame.mouse_click) {
		app.repeat = !app.repeat
		app.replay_pending = app.repeat && app.stage == .Ended
		if app.remote_control {
			_ = library.send_player_command(
				&app.library_client,
				.Repeat,
				0,
				app.repeat ? "context" : "off",
			)
		}
	}
	if frame.clicked && hit("footer_devices", frame.mouse_click) {
		app.device_open = !app.device_open
		if app.device_open {
			_ = library.refresh_devices(&app.library_client)
			if app.worker == nil && !app.remote_control {app_probe_remote(app)}
		}
	}
	if app.device_open && frame.clicked {
		active_device := footer_active_device(app)
		for device, index in app.library_client.devices {
			if device.restricted ||
			   !hit_clipped(
					   "device_item",
					   "device_picker",
					   frame.mouse_click,
					   u32(index),
				   ) {continue}
			if device.id != active_device &&
			   !library.transfer_to_device(
					   &app.library_client,
					   device.id,
					   app.stage == .Playing,
				   ) {break}
			app.device_open = false
			break
		}
		if app.device_open {
			panel := clay.GetElementData(clay.ID("device_panel")).boundingBox
			if panel.width > 0 &&
			   !hit("footer_devices", frame.mouse_click) &&
			   !point_in_box(frame.mouse_click, panel) {app.device_open = false}
		}
	}
	track_delta := 0
	requested_ms := 0
	seek_requested := false
	for {
		command, value, received := mpris.poll()
		if !received {break}
		switch command {
		case .Play:
			if app.remote_control && app.worker == nil {
				if !app.library_client.remote.playing {
					_ = library.send_player_command(&app.library_client, .Play)
				}
			} else if app.stage != .Playing {frame.space_pressed = true}
		case .Pause:
			if app.remote_control && app.worker == nil {
				if app.library_client.remote.playing {
					_ = library.send_player_command(&app.library_client, .Pause)
				}
			} else if app.stage == .Playing {frame.space_pressed = true}
		case .Play_Pause:
			frame.space_pressed = true
		case .Stop:
			frame.stop_pressed = true
		case .Next:
			track_delta += 1
		case .Previous:
			track_delta -= 1
		case .Seek:
			position := app.remote_control ? app.library_client.remote.progress : app.displayed_ms
			requested_ms, seek_requested = position + value, true
		case .Set_Position:
			requested_ms, seek_requested = value, true
		case .Quit:
			app.running = false
		}
	}
	if app.remote_control && frame.stop_pressed {
		_ = library.send_player_command(&app.library_client, .Pause)
		frame.stop_pressed = false
	}
	for {
		event, received := connect.take_event(&app.connect_client)
		if !received {break}
		accepted := true
		switch event.action {
		case .Load:
			app.remote_control = false
			load_connect_queue(app, event.tracks[:])
			replace_string(&app.queue_detail, "")
			app.queue_rows = len(app.play_queue)
			frame.track_selected = app_select_play_item(app, 0)
			incoming_load = frame.track_selected
			app.seek_ms, app.start_paused = event.position, event.paused
			if app.footer_uri == app.selected &&
			   event.position > 0 {app.displayed_ms = event.position}
			app.shuffle, app.repeat, app.connect_repeat_context =
				event.shuffle, event.repeat_track, event.repeat_context
			accepted = frame.track_selected
			app.connect_load_pending = accepted
		case .Resume:
			if incoming_load {app.start_paused = false} else if app.remote_control || app.stage == .Idle && len(app.play_queue) == 0 {accepted = false} else if app.stage != .Playing {frame.space_pressed = true}
		case .Pause:
			if incoming_load {app.start_paused = true} else if app.remote_control {accepted = false} else if app.stage == .Playing && app.stream != nil {
				accepted = sdl.PauseAudioStreamDevice(app.stream)
				if accepted {app.stage = .Paused}
			} else if app.stage == .Buffering || app.stage == .Signing_In {app.start_paused = true}
		case .Seek:
			accepted = !app.remote_control && app.duration_ms > 0
			if accepted {requested_ms, seek_requested = event.position, true}
		case .Next, .Previous:
			accepted =
				!app.remote_control &&
				(event.action == .Next ? app.play_index >= 0 && app.play_index < len(app.play_queue) : app.play_index > 0 || app.displayed_ms >= PREVIOUS_RESTART_MS)
			if accepted {track_delta = event.action == .Next ? 1 : -1}
		case .Volume:
			app.volume = event.volume
			app.app_state.volume = app.volume
			app.state_dirty = true
			if app.stream != nil {_ = sdl.SetAudioStreamGain(app.stream, volume_gain(app.volume))}
		case .Options:
			if event.set_shuffle {
				app.shuffle = event.shuffle
				app.play_index = reorder_play_queue(app.play_queue[:], app.play_index, app.shuffle)
			}
			if event.set_repeat_track {app.repeat = event.repeat_track}
			if event.set_repeat_context {app.connect_repeat_context = event.repeat_context}
		case .Inactive:
			if app.worker != nil && app.stage != .Stopping {
				app_stop_audio(app)
			}
			app.play_after_stop, app.replay_pending = false, false
			app.connect_load_pending = false
			app_probe_remote(app)
		case .Remote_Active:
			if app.worker == nil && !app.remote_control {app_probe_remote(app)}
		}
		connect.acknowledge(&app.connect_client, event, accepted)
		connect.free_event(event)
	}
	if frame.clicked && hit("footer_previous", frame.mouse_click) {track_delta = -1}
	if frame.clicked && hit("footer_next", frame.mouse_click) {track_delta = 1}
	if app.remote_control && track_delta != 0 {
		_ = library.send_player_command(&app.library_client, track_delta > 0 ? .Next : .Previous)
		track_delta = 0
	}
	// All local previous commands share the seek path and preserve pause state.
	if track_delta < 0 && app.displayed_ms >= PREVIOUS_RESTART_MS {
		track_delta += 1
		requested_ms, seek_requested = 0, true
		app.displayed_ms = 0 // a second press can now select the previous track
	}
	seek_duration := max(0, footer_duration(app))
	if seek_requested {
		position := clamp(requested_ms, 0, seek_duration)
		if app.remote_control {
			if seek_duration >
			   0 {_ = library.send_player_command(&app.library_client, .Seek, position)}
			seek_requested = false
		} else {
			app.seek_ms = position
			app.start_paused = app.stage == .Paused
			mpris.seeked(app.seek_ms)
		}
	}
	if frame.clicked &&
	   frame.seek_enabled &&
	   hit("seek_slider", frame.mouse_click) {app.seek_dragging = true}
	if app.seek_dragging {
		if !frame.seek_enabled {app.seek_dragging = false} else {
			if .LEFT not_in frame.buttons {
				box := clay.GetElementData(clay.ID("seek_slider")).boundingBox
				position := seek_position_ms(frame.mouse.x, box.x, box.width, seek_duration)
				if app.remote_control {
					_ = library.send_player_command(&app.library_client, .Seek, position)
				} else {
					app.seek_ms = position
					app.start_paused = app.stage == .Paused
					seek_requested = true
				}
				app.seek_dragging = false
			}
			app.first_frame = true
		}
	}
	hero_start :=
		frame.clicked &&
		hit("hero_play", frame.mouse_click) &&
		detail_play_enabled(&app.library_client)
	if app.release_play_uri != "" {
		if frame.track_selected ||
		   frame.stop_pressed ||
		   !detail_matches_uri(app.library_client.detail, app.release_play_uri) ||
		   app.library_client.detail_error != 0 {
			replace_string(&app.release_play_uri, "")
		} else if detail_rows_ready(&app.library_client) {
			hero_start = true
			replace_string(&app.release_play_uri, "")
		}
	}
	frame.restart_playback = frame.track_selected || hero_start
	if app.remote_control && (frame.track_selected || hero_start) {
		// An explicit local pick takes the room back; quiet the remote first.
		_ = library.send_player_command(&app.library_client, .Pause)
		app.remote_control = false
	}
	if hero_start {
		_ = app_queue_detail(app, 0)
		state_note_recent(&app.app_state, detail_card_uri(app.library_client.detail))
		app.order_dirty = true
		app.state_dirty = true
	}
	if frame.clicked && hit("footer_title", frame.mouse_click) {
		if !frame.link_album {
			// Lengths only: URIs never reach the log.
			diagnostic.writef(
				"footer title dead queue=%v items=%d",
				frame.queue_at,
				len(app.play_queue),
			)
		} else {
			preview := library.Entry {
				name  = frame.foot_album,
				uri   = frame.foot_album_uri,
				image = app.player_cover,
			}
			_ = open_entry_page(&app.nav_ctx, preview)
		}
	}
	if frame.clicked && hit("footer_metadata", frame.mouse_click) {
		if link := artist_link_at(frame.foot_artists, "footer_artist", 0, frame.mouse_click);
		   link != nil {
			_ = open_entry_page(&app.nav_ctx, library.Entry{name = link.name, uri = link.uri})
		}
	}
	if track_delta > 0 &&
	   app.play_index >= 0 &&
	   app.play_index + track_delta >= len(app.play_queue) {
		app_finish_queue(app)
		frame.restart_playback, seek_requested = false, false
		frame.space_pressed = false
	} else if track_delta != 0 && app_select_play_item(app, app.play_index + track_delta) {
		frame.restart_playback = true
	}
	if frame.restart_playback {
		if frame.track_selected || hero_start {app.queue_restore_pending = false}
		if !incoming_load {app.seek_ms = 0; app.start_paused = false}
		app.seek_dragging = false
	}
	if frame.restart_playback || seek_requested {
		app.replay_pending = false
		if app.worker != nil {
			app_stop_audio(app)
			app.play_after_stop = true
		} else {
			frame.space_pressed = true
		}
	}
	play_pressed := frame.space_pressed || frame.clicked && hit("footer_play", frame.mouse_click)
	if app.remote_control && play_pressed {
		// The room plays elsewhere; the button resumes or pauses it.
		// Local worker starts always go through the switch below.
		_ = library.send_player_command(
			&app.library_client,
			app.library_client.remote.playing ? .Pause : .Play,
		)
		frame.space_pressed = false
		play_pressed = false
	}
	if play_pressed {
		#partial switch app.stage {
		case .Idle, .Ended, .Failed:
			if app.worker == nil || thread.is_done(app.worker) {
				if app.worker !=
				   nil {release_worker(app.worker, app.queue, &app.cancel); app.worker = nil}
				alloc_error: runtime.Allocator_Error
				app.queue, alloc_error = chan.create_buffered(
					chan.Chan(player.Packet),
					4,
					context.allocator,
				)
				if alloc_error != nil {
					app.play_after_stop, app.replay_pending = false, false
					app.stage = .Failed
				} else {
					sync.atomic_store(&app.cancel, false)
					app.work = Login_Work {
						queue     = app.queue,
						cancel    = &app.cancel,
						track_url = strings.clone(app.selected),
						start_ms  = app.seek_ms,
						source    = &app.play_source,
						next      = &app.next_track,
					}
					if app.preload_worker == nil &&
					   app.preload_work.track == app.selected &&
					   app.preload_work.source.url != "" {
						app.work.preloaded = app.preload_work.source
						app.preload_work.source = {}
					} else if app.preload_worker != nil {
						sync.atomic_store(&app.preload_work.cancel, true)
					}
					diagnostic.write("playback worker starting")
					app.worker = thread.create_and_start_with_data(&app.work, login_and_decode)
					if app.worker == nil {
						delete(app.work.track_url)
						session.close_source(&app.work.preloaded)
						chan.destroy(app.queue)
						app.play_after_stop, app.replay_pending = false, false
						app.stage = .Failed
					} else {
						clear_audio_stream(&app.stream)
						app.finished = false
						app.play_after_stop, app.replay_pending = false, false
						app.sent_frames, app.origin_frames, app.sample_rate = 0, 0, 0
						clear_upcoming(app)
						clear_next_track(&app.next_track)
						app.tracks_started = 0
						app.displayed_ms = app.seek_ms
						app.seek_ms = 0
						app.stage = .Signing_In
					}
				}
			}
		case .Playing:
			if app.stream != nil && sdl.PauseAudioStreamDevice(app.stream) {app.stage = .Paused}
		case .Paused:
			if app.stream != nil && sdl.ResumeAudioStreamDevice(app.stream) {app.stage = .Playing}
		}
	}
	if app.mpris_active {
		synced :=
			app.footer_uri == app.selected &&
			app.play_index >= 0 &&
			app.play_index < len(app.play_queue)
		mpris.update(
			{
				title = app.title,
				artist = app.artist,
				album = synced ? app.play_queue[app.play_index].album : "",
				art_url = app.displayed_cover,
				duration_ms = app.duration_ms,
				position_ms = app.displayed_ms,
				playing = app.stage == .Playing,
				shuffle = app.shuffle,
				repeat = app.repeat,
				volume = app.volume,
				can_seek = frame.seek_enabled,
				can_next = app.play_index >= 0 && app.play_index < len(app.play_queue),
				can_previous = app.play_index > 0 ||
				!app.remote_control && app.displayed_ms >= PREVIOUS_RESTART_MS,
			},
		)
	}
}
