package main

import "core:fmt"
import "core:strings"
import edit "core:text/edit"
import "core:time"
import library "spotify/library"
import track "spotify/track"
import ui "ui"
import sdl "vendor:sdl3"

PLAYBACK_FRAME_NS :: u64(1_000_000_000 / 30)

window_visible :: proc(state: ^ui.State) -> bool {
	return sdl.GetWindowFlags(state.window) & {.HIDDEN, .MINIMIZED, .OCCLUDED} == {}
}
REMOTE_POLL_NS :: u64(5 * time.Second)
REMOTE_ACTION_PROBE_NS :: u64(400 * time.Millisecond)
REMOTE_PROBE_RETRY_NS :: u64(1500 * time.Millisecond)
REMOTE_HANDOFF_RETRIES :: 3

// Lower an SDL wait (-1 waits forever) so it ends at a tick deadline.
wait_until :: proc(wait_ms: ^i32, now, deadline: u64) {
	remaining :=
		deadline > now ? i32(min((deadline - now + 999_999) / 1_000_000, u64(max(i32)))) : 0
	wait_ms^ = wait_ms^ < 0 ? remaining : min(wait_ms^, remaining)
}

// SDL ticks for a wall-clock deadline; past deadlines return now.
ticks_at :: proc(at: time.Time, now: u64) -> u64 {
	delay := -time.since(at)
	return delay > 0 ? now + u64(delay) : now
}

// Work whose result only a worker can deliver. With a wake event these
// results push SDL events; without one the loop polls.
app_waiting_on_workers :: proc(app: ^App) -> bool {
	client := &app.library_client
	for pending in client.pending {if pending {return true}}
	return(
		client.state == .Authorizing ||
		client.state == .Loading ||
		client.detail_loading ||
		client.search_loading ||
		client.covers_pending > 0 ||
		client.devices_pending ||
		client.transfer_pending ||
		client.release_feed.pending ||
		app.soloist_client.worker != nil \
	)
}

// Event wait plus the drain switch. Fills the frame flags the later stages
// read and reports whether anything arrived plus whether fades animate.
app_events :: proc(app: ^App, frame: ^Frame) -> (bool, bool) {
	input_limit :=
		app.library_client.state == .Missing_Client_ID || app.soloist_setup_open ? 256 : 512
	event: sdl.Event
	wait_ms: i32 = -1 // no redraw while idle; SDL events wake the window
	fades_animating := false
	for alpha in ([4]f32{app.textures.fade_top_alpha, app.textures.fade_bottom_alpha, app.textures.fade_detail_top_alpha, app.textures.fade_detail_bottom_alpha}) {
		if alpha != 0 && alpha != 1 {fades_animating = true}
	}
	// Anything animating renders at the display rate, so the idle poll
	// below can never throttle a scroll glide or a button spring.
	if app.editor.selecting ||
	   app.autoscroll_moving ||
	   smooth_active(&app.smooth) ||
	   app.resizing ||
	   app.dragging ||
	   app.seek_dragging ||
	   app.volume_dragging ||
	   app.scrollbar_drag.container != "" ||
	   app.fx_animating ||
	   app.sidebar_motion.animating ||
	   fades_animating ||
	   app.first_frame ||
	   app.pending_redraw ||
	   len(app.library_client.cover_queue) > 0 {
		// Cover uploads are spread over frames; keep draining the backlog.
		wait_ms = 0
	} else if WAKE_EVENT == 0 && app_waiting_on_workers(app) {
		// Without a wake event, worker results need a short poll.
		wait_ms = 40
	}
	now := sdl.GetTicksNS()
	// Only steady visible playback uses 30 fps for the progress bar.
	if app_is_playing(app) && window_visible(&app.state) {
		if now - app.playback_tick >= PLAYBACK_FRAME_NS {app.playback_tick = now}
		wait_until(&wait_ms, now, max(app.last, app.playback_tick) + PLAYBACK_FRAME_NS)
	}
	if deadline, ok := app_remote_probe_deadline(app); ok {wait_until(&wait_ms, now, deadline)}
	if app.pending_play.active {
		wait_until(&wait_ms, now, min(app.pending_play.next_devices_at, app.pending_play.deadline))
	}
	if len(app.toast) > 0 {wait_until(&wait_ms, now, app.toast_until)}
	// These deadlines change what the frame shows, so reaching one redraws.
	show_at := max(u64)
	if app.fx_next_frame != 0 {show_at = app.fx_next_frame}
	if app.remote_volume_pending {show_at = min(show_at, app.remote_volume_at)}
	if app.search_pending {show_at = min(show_at, app.search_deadline)}
	// Wall-clock deadlines count only while they are still ahead.
	if app.library_client.detail_loading && time.since(app.library_client.detail_loading_at) < 0 {
		show_at = min(show_at, ticks_at(app.library_client.detail_loading_at, now))
	}
	if app.library_client.state == .Ready && time.since(app.library_client.page_at) < 0 {
		show_at = min(show_at, ticks_at(app.library_client.page_at, now))
	}
	if show_at != max(u64) {wait_until(&wait_ms, now, show_at)}
	if app.library_client.release_feed.open &&
	   !app.library_client.release_feed.done &&
	   time.since(app.library_client.release_feed.wait_until) < 0 {
		wait_until(&wait_ms, now, ticks_at(app.library_client.release_feed.wait_until, now))
	}
	// If the wake event could not be registered, poll the bus instead.
	if app.mpris_active && WAKE_EVENT == 0 {wait_until(&wait_ms, now, now + 100_000_000)}
	if blink_wait := ui.editor_blink_delay(&app.editor, sdl.GetTicks()); blink_wait >= 0 {
		wait_until(&wait_ms, now, now + u64(blink_wait) * 1_000_000)
	}
	has_event := sdl.WaitEventTimeout(&event, wait_ms)
	if has_event {
		for {
			#partial switch event.type {
			case .QUIT, .WINDOW_CLOSE_REQUESTED:
				app.running = false
			case .WINDOW_EXPOSED, .WINDOW_SHOWN, .WINDOW_RESTORED:
				app.first_frame = true
			case .WINDOW_FOCUS_LOST,
			     .WINDOW_HIDDEN,
			     .WINDOW_MINIMIZED,
			     .WINDOW_RESIZED,
			     .WINDOW_PIXEL_SIZE_CHANGED,
			     .WINDOW_DISPLAY_SCALE_CHANGED:
				app.press_point = nil
			case .SYSTEM_THEME_CHANGED:
				next_dark := system_dark()
				if next_dark != app.theme_dark {
					app.theme_dark = next_dark
					apply_theme(app.theme_dark)
					when ODIN_OS == .Windows {ui.windows_frame_theme(app.state.window, app.theme_dark)}
					retint_icons(&app.textures, app.theme_dark)
					retint_fades(&app.textures)
					app.first_frame = true
				}
			case .MOUSE_BUTTON_UP:
				if event.button.button == sdl.BUTTON_LEFT {
					if app.resizing {
						app.app_state.sidebar_width = app.sidebar_width
						app.state_dirty = true
					}
					app.resizing = false
					frame.mouse_click = ui.mouse_position(
						&app.state,
						event.button.x,
						event.button.y,
					)
					frame.clicked = true
				}
			case .KEY_DOWN:
				if event.key.key == sdl.K_ESCAPE && app.menu.open {
					app.press_point = nil
					free_context_menu(&app.menu)
					app.pending_redraw = true
					break
				}
				if event.key.key == sdl.K_ESCAPE && app.soloist_setup_open {
					app.press_point = nil
					app_dismiss_soloist_setup(app)
					break
				}
				if app.input_active {
					key_mod := event.key.mod
					gui := key_mod & sdl.KMOD_GUI != {}
					alt := .LALT in key_mod || .RALT in key_mod
					shift := key_mod & sdl.KMOD_SHIFT != {}
					cmd := key_mod & (sdl.KMOD_CTRL | sdl.KMOD_GUI) != {}
					switch event.key.key {
					case sdl.K_ESCAPE:
						ui.editor_move(&app.editor, app.editor.editing.selection[0])
						app.editor.selecting = false
						app.input_active = false
						_ = sdl.StopTextInput(app.state.window)
						if len(strings.trim_space(app.input)) == 0 && app.search_mode {
							library.clear_search(&app.library_client)
							app.search_mode, app.search_pending = false, false
							ui.editor_set_text(&app.editor, "")
							nav_replace(
								&app.nav,
								nav_capture(
									&app.library_client,
									app.filter,
									false,
									app.search_kind,
									"",
								),
							)
						}
					case sdl.K_BACKSPACE, sdl.K_DELETE, sdl.K_W:
						if event.key.key == sdl.K_W && !cmd {break}
						backward := event.key.key != sdl.K_DELETE
						direction: edit.Translation = backward ? .Left : .Right
						if gui && !alt {direction = backward ? .Start : .End} else if cmd || alt {
							direction = backward ? .Word_Left : .Word_Right
						}
						app.input_changed =
							ui.editor_delete(&app.editor, direction) || app.input_changed
					case sdl.K_LEFT, sdl.K_RIGHT, sdl.K_HOME, sdl.K_END:
						backward := event.key.key == sdl.K_LEFT || event.key.key == sdl.K_HOME
						direction: edit.Translation = backward ? .Left : .Right
						if event.key.key == sdl.K_HOME || event.key.key == sdl.K_END || gui {
							direction = backward ? .Start : .End
						} else if cmd || alt {direction = backward ? .Word_Left : .Word_Right}
						ui.editor_translate(&app.editor, direction, shift)
					case sdl.K_Z, sdl.K_Y:
						if cmd {
							redo := event.key.key == sdl.K_Y || shift
							app.input_changed =
								ui.editor_undo(&app.editor, redo, input_limit) || app.input_changed
						}
					case sdl.K_A:
						if cmd {ui.editor_select_all(&app.editor)}
					case sdl.K_U:
						if cmd {
							ui.editor_select_all(&app.editor)
							app.input_changed =
								ui.editor_delete(&app.editor, .Left) || app.input_changed
						}
					case sdl.K_C, sdl.K_X, sdl.K_V, sdl.K_INSERT:
						inserting := event.key.key == sdl.K_INSERT
						if !cmd && !(inserting && shift) {break}
						cutting := event.key.key == sdl.K_X
						copying := event.key.key == sdl.K_C || inserting && !shift
						if copying || cutting {
							low, high := edit.sorted_selection(&app.editor.editing)
							if low != high {
								c_input := strings.clone_to_cstring(app.input[low:high])
								defer delete(c_input)
								if sdl.SetClipboardText(c_input) && cutting {
									app.input_changed =
										ui.editor_delete(&app.editor, .Left) || app.input_changed
								}
							}
						} else {
							clipboard := sdl.GetClipboardText()
							if clipboard != nil {
								value := paste_text(string(cstring(clipboard)))
								app.input_changed =
									ui.editor_insert(&app.editor, value, input_limit) ||
									app.input_changed
								sdl.free(rawptr(clipboard))
							}
						}
					case sdl.K_RETURN, sdl.K_KP_ENTER:
						ui.editor_move(&app.editor, app.editor.editing.selection[0])
						if app.library_client.state == .Missing_Client_ID {
							submit_setup(app)
							break
						}
						if app.soloist_setup_open {
							submit_soloist_key(app)
							break
						}
						if track_id, valid := track.parse_id(app.input); valid {
							track_uri := fmt.tprintf(
								"spotify:track:%s",
								track.base62_id(track_id, context.temp_allocator),
							)
							uris := [1]string{track_uri}
							_ = app_start_playback(app, "", "", uris[:])
							replace_string(&app.selected, track_uri)
							replace_string(&app.player_cover, "")
							free_play_queue(&app.play_queue)
							replace_string(&app.queue_detail, "")
							app.play_index = -1
							ui.editor_set_text(&app.editor, "")
							app.input_active = false
							_ = sdl.StopTextInput(app.state.window)
							library.clear_search(&app.library_client)
							app.search_mode = false
							app.search_pending = false
						} else if len(strings.trim_space(app.input)) > 0 {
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
				} else if !event.key.repeat {
					when SPOTI_DEBUG {
						if app.preview_setup {
							switch event.key.key {
							case sdl.K_RIGHT, sdl.K_SPACE, sdl.K_TAB:
								app.preview_step += 1
								apply_preview_setup(app)
							case sdl.K_LEFT:
								app.preview_step -= 1
								apply_preview_setup(app)
							case sdl.K_T:
								app.theme_dark = !app.theme_dark
								apply_theme(app.theme_dark)
								when ODIN_OS == .Windows {ui.windows_frame_theme(app.state.window, app.theme_dark)}
								retint_icons(&app.textures, app.theme_dark)
								retint_fades(&app.textures)
								app.first_frame = true
							}
							break
						}
					}
					switch event.key.key {
					case sdl.K_SPACE:
						frame.space_pressed = true
					case sdl.K_LEFT:
						if .LALT in event.key.mod {app.nav_back_pressed = true}
					case sdl.K_RIGHT:
						if .LALT in event.key.mod {app.nav_forward_pressed = true}
					case sdl.K_K:
						if event.key.mod & (sdl.KMOD_CTRL | sdl.KMOD_GUI) != {} {
							if !app.input_active {
								app.input_active = sdl.StartTextInput(app.state.window)
								ui.editor_move(&app.editor, len(app.input))
							}
						}
					}
				}
			case .TEXT_INPUT:
				if app.input_active && sdl.GetModState() & (sdl.KMOD_CTRL | sdl.KMOD_GUI) == {} {
					added := string(event.text.text)
					if input_text_ok(added) {
						app.input_changed =
							ui.editor_insert(&app.editor, added, input_limit) || app.input_changed
					}
				}
			case .MOUSE_WHEEL:
				app.autoscroll_container = ""
				app.press_point = nil
				frame.wheel.x += event.wheel.x; frame.wheel.y += event.wheel.y
			case .MOUSE_BUTTON_DOWN:
				app.press_point = nil
				if event.button.button == sdl.BUTTON_MIDDLE {
					// Steering lasts while the button is held; releasing it
					// lands the anchor. Pressing again while held re-parks.
					if app.autoscroll_container == "" {
						frame.middle_click = ui.mouse_position(
							&app.state,
							event.button.x,
							event.button.y,
						)
						frame.middle_clicked = true
					}
				} else if app.autoscroll_container != "" {
					// Any other button lands the anchor; the click is swallowed.
					app.autoscroll_container = ""
				} else if event.button.button == sdl.BUTTON_LEFT {
					pos := ui.mouse_position(&app.state, event.button.x, event.button.y)
					frame.mouse_press = pos
					frame.pressed = true
					frame.click_count = event.button.clicks
					app.press_point = pos
				} else if event.button.button == sdl.BUTTON_RIGHT {
					frame.mouse_right = ui.mouse_position(
						&app.state,
						event.button.x,
						event.button.y,
					)
					frame.right_clicked = true
				} else if event.button.button == sdl.BUTTON_X1 {
					app.nav_back_pressed = true
				} else if event.button.button == sdl.BUTTON_X2 {
					app.nav_forward_pressed = true
				}
			}
			if !sdl.PollEvent(&event) {break}
		}
	}
	// A timed wake redraws: deadlines above change what the frame shows.
	show_due := show_at != max(u64) && sdl.GetTicksNS() >= show_at
	return has_event || show_due || ui.editor_blink_delay(&app.editor, sdl.GetTicks()) == 0,
		fades_animating
}
