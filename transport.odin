package main

import "core:strings"
import diagnostic "diagnostic"
import library "spotify/library"
import mpris "spotify/mpris"
import soloist "spotify/soloist"
import clay "vendor/clay"

// Drag and drop, volume, shuffle, repeat, MPRIS commands, footer links,
// seeking and the play/pause/next/previous transport.
app_transport :: proc(app: ^App, frame: ^Frame, visible: Frame_Visible) {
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
					if entry.uri == library.LIKED_SONGS_URI {
						_ = library.toggle_track_like(&app.library_client, app.drag_uri, true)
					} else if strings.has_prefix(entry.uri, "spotify:playlist:") {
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
			app.remote_volume_pending = true
		}
		if .LEFT not_in frame.buttons {
			app.volume_dragging = false
			app.remote_volume_at = 0 // send the final value now
			app.state_dirty = true
		}
		app.first_frame = true
	}
	if frame.clicked &&
	   (hit("footer_shuffle", frame.mouse_click) ||
			   detail_play_enabled(&app.library_client) &&
				   hit("hero_shuffle", frame.mouse_click)) {
		app.shuffle = !app.shuffle
		if app.remote_control {
			_ = library.send_player_command(&app.library_client, .Shuffle, app.shuffle ? 1 : 0)
		} else if app_soloist_ready(app) {
			soloist.send(&app.soloist_client, .Shuffle, flag = app.shuffle)
		}
	}
	if frame.clicked && hit("footer_repeat", frame.mouse_click) {
		app.repeat = !app.repeat
		if app.remote_control {
			_ = library.send_player_command(
				&app.library_client,
				.Repeat,
				0,
				app.repeat ? "context" : "off",
			)
		} else if app_soloist_ready(app) {
			soloist.send(&app.soloist_client, .Repeat, value = app.repeat ? 1 : 0)
		}
	}
	if frame.clicked && hit("footer_devices", frame.mouse_click) {
		app.device_open = !app.device_open
		if app.device_open {
			_ = library.refresh_devices(&app.library_client)
			if !app_soloist_active(app) && !app.remote_control {app_probe_remote(app)}
		}
	}
	if app.device_open && frame.clicked {
		active_device := footer_active_device(app)
		target_name := app.soloist_snap.device_name != "" ? app.soloist_snap.device_name : "spoti"
		for device, index in app.library_client.devices {
			if device.restricted ||
			   !hit_clipped(
					   "device_item",
					   "device_picker",
					   frame.mouse_click,
					   u32(index),
				   ) {continue}
			if device.id != active_device {
				is_local :=
					app_soloist_ready(app) &&
					(device.id == app.soloist_device_id ||
							strings.equal_fold(device.name, target_name))
				if is_local {
					soloist.send(&app.soloist_client, .Activate)
					app.remote_control = false
				} else if !library.transfer_to_device(
					&app.library_client,
					device.id,
					app.stage == .Playing,
				) {break}
			}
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
	seek_requested, stop_pressed := false, false
	for {
		command, value, received := mpris.poll()
		if !received {break}
		switch command {
		case .Play:
			if app.remote_control {
				if !app.library_client.remote.playing {
					_ = library.send_player_command(&app.library_client, .Play)
				}
			} else if app.stage != .Playing {frame.space_pressed = true}
		case .Pause:
			if app.remote_control {
				if app.library_client.remote.playing {
					_ = library.send_player_command(&app.library_client, .Pause)
				}
			} else if app.stage == .Playing {frame.space_pressed = true}
		case .Play_Pause:
			frame.space_pressed = true
		case .Stop:
			stop_pressed = true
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
	if stop_pressed {
		if app.remote_control {
			_ = library.send_player_command(&app.library_client, .Pause)
		} else if app_soloist_active(app) {
			soloist.send(&app.soloist_client, .Pause)
		}
	}
	if frame.clicked && hit("footer_previous", frame.mouse_click) {track_delta = -1}
	if frame.clicked && hit("footer_next", frame.mouse_click) {track_delta = 1}
	if track_delta != 0 {
		if app.remote_control {
			_ = library.send_player_command(
				&app.library_client,
				track_delta > 0 ? .Next : .Previous,
			)
		} else if app_soloist_ready(app) {
			if track_delta < 0 && app.displayed_ms >= PREVIOUS_RESTART_MS {
				requested_ms, seek_requested = 0, true
			} else {
				soloist.send(&app.soloist_client, track_delta > 0 ? .Next : .Previous)
			}
		} else {
			app_open_soloist_setup(app)
		}
	}
	seek_duration := max(0, footer_duration(app))
	if seek_requested && seek_duration > 0 {
		position := clamp(requested_ms, 0, seek_duration)
		if app.remote_control {
			_ = library.send_player_command(&app.library_client, .Seek, position)
			app_begin_optimistic_seek(app, position)
		} else if app_soloist_ready(app) {
			soloist.send(&app.soloist_client, .Seek, value = position)
			app_begin_optimistic_seek(app, position)
			mpris.seeked(position)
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
					app_begin_optimistic_seek(app, position)
				} else if app_soloist_ready(app) {
					soloist.send(&app.soloist_client, .Seek, value = position)
					app_begin_optimistic_seek(app, position)
					mpris.seeked(position)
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
		   stop_pressed ||
		   !detail_matches_uri(app.library_client.detail, app.release_play_uri) ||
		   app.library_client.detail_error != 0 {
			replace_string(&app.release_play_uri, "")
		} else if detail_rows_ready(&app.library_client) {
			hero_start = true
			replace_string(&app.release_play_uri, "")
		}
	}
	frame.restart_playback = frame.track_selected || hero_start
	if hero_start {
		if app_queue_detail(app, 0) {
			state_note_recent(&app.app_state, detail_card_uri(app.library_client.detail))
			app.order_dirty = true
			app.state_dirty = true
		}
	}
	if frame.clicked && hit("footer_title", frame.mouse_click) {
		if !frame.link_album {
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
	play_pressed := frame.space_pressed || frame.clicked && hit("footer_play", frame.mouse_click)
	if play_pressed {
		if app.remote_control {
			_ = library.send_player_command(
				&app.library_client,
				app.library_client.remote.playing ? .Pause : .Play,
			)
		} else if app_soloist_ready(app) {
			if app_soloist_active(app) {
				soloist.send(&app.soloist_client, app.stage == .Playing ? .Pause : .Play)
			} else if (strings.has_prefix(app.queue_detail, "spotify:album:") ||
				   strings.has_prefix(app.queue_detail, "spotify:playlist:")) &&
			   app.selected != "" {
				_ = app_start_playback(app, app.queue_detail, app.selected)
			} else if app.play_index >= 0 &&
			   app.play_index < len(app.play_queue) &&
			   len(app.play_queue) > 1 {
				_ = app_start_playback(app, "", "", collect_uris(app.play_queue[app.play_index:]))
			} else if app.selected != "" {
				soloist.send(&app.soloist_client, .Play_Uri, app.selected)
			} else {
				soloist.send(&app.soloist_client, .Play)
			}
		} else {
			app_open_soloist_setup(app)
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
				playing = app.remote_control ? app.library_client.remote.playing : app.stage == .Playing,
				shuffle = app.shuffle,
				repeat = app.repeat,
				volume = app.volume,
				can_seek = frame.seek_enabled,
				can_next = app.remote_control || app_soloist_active(app),
				can_previous = app.remote_control || app_soloist_active(app),
			},
		)
	}
}
