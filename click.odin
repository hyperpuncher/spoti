package main

import "core:fmt"
import "core:strings"
import library "spotify/library"
import oauth "spotify/oauth"
import soloist "spotify/soloist"
import ui "ui"
import clay "vendor/clay"
import sdl "vendor:sdl3"

// Right-click menu plus the whole left-click cascade: toolbar, chips,
// cards, hero, rows and the click-away input release.
app_input_click :: proc(app: ^App, frame: ^Frame) {
	if !app.input_active {app.input_active = sdl.StartTextInput(app.state.window)}
	mod := sdl.GetModState()
	ui.editor_press(
		&app.state,
		&app.editor,
		frame.mouse_press.x,
		frame.click_count,
		mod & sdl.KMOD_SHIFT != {},
	)
	app.pending_redraw = true
}

// Arm a drag when pressing a track row outside its embedded artist/album links;
// returns true if the press was consumed by drag-arming.
arm_track_drag :: proc(app: ^App, p: sdl.FPoint, tracks: Visible_Items) -> bool {
	if !app.library_client.detail.ready ||
	   app.library_client.detail.live_session ||
	   app.library_client.release_feed.open ||
	   app.queue_open && hit("queue_panel", p) ||
	   app.device_open && hit("device_panel", p) ||
	   !hit("detail_rows", p) {return false}
	for index in tracks.first ..< tracks.last {
		if !hit_clipped("track_row", "detail_rows", p, u32(index)) {continue}
		row_slot, loaded, _ := library.detail_visual_slot(app.library_client.detail, index)
		if !loaded || app.library_client.detail.rows[row_slot].uri == "" {return false}
		row := app.library_client.detail.rows[row_slot]
		slot := u32(index - tracks.first)
		if artist_link_at(row.artist_links, "artist_link", artist_link_id(slot, 0), p) != nil ||
		   row.album_uri != "" && hit_clipped("album_link", "detail_rows", p, u32(index)) {
			return false
		}
		ui.editor_set_text(&app.editor, "")
		app.drag_candidate = true
		app.dragging = false
		app.drag_index = row_slot
		app.drag_start = p
		replace_string(&app.drag_uri, row.uri)
		replace_string(&app.drag_label, row.name)
		return true
	}
	return false
}

app_open_radio :: proc(app: ^App, seed, name, image: string) -> bool {
	uri := library.radio_uri(seed)
	if uri == "" {return false}
	title := name != "" ? fmt.tprintf("%s Radio", name) : "Song Radio"
	return open_entry_page(&app.nav_ctx, library.Entry{uri = uri, name = title, image = image})
}

app_click :: proc(app: ^App, frame: ^Frame, visible: Frame_Visible) {
	if frame.right_clicked && app.queue_open && hit("queue_panel", frame.mouse_right) {
		if index := queue_item_at(app.play_index, visible.queue, frame.mouse_right);
		   index >= 0 && index < len(app.play_queue) {
			target :=
				index == app.play_index ? clay.ID("queue_current") : clay.ID("queue_item", u32(index))
			open_link_menu(&app.menu, frame.mouse_right, app.play_queue[index].uri, target)
		} else {app.menu.open = false}
	} else if link := artist_link_at(frame.foot_artists, "footer_artist", 0, frame.mouse_right);
	   frame.right_clicked && link != nil {
		open_card_menu(
			&app.menu,
			frame.mouse_right,
			link.uri,
			state_is_pinned(&app.app_state, link.uri),
		)
	} else if frame.right_clicked && hit("footer_metadata", frame.mouse_right) {
		uri := current_playback(app).uri
		if uri !=
		   "" {open_link_menu(&app.menu, frame.mouse_right, uri)} else {app.menu.open = false}
	} else if frame.right_clicked && open_dj_menu_at(app, frame.mouse_right) {
		// Handled by the live DJ session view.
	} else if frame.right_clicked {
		open_menu_at(
			&app.menu,
			&app.library_client,
			frame.display_page,
			frame.display_kind,
			visible,
			frame.mouse_right,
			&app.app_state,
			app.release_filter,
		)
	}
	// Direct manipulation and popup dismissal start on mouse down; buttons,
	// links, cards, chips and menu items activate on mouse up over the same target.
	if frame.pressed {
		p := frame.mouse_press
		consumed := true
		if app.menu.open {
			if hit("context_menu", p) || app.menu.picker_open && hit("playlist_picker_panel", p) {
				consumed = false
			} else {
				app.menu.open = false
				frame.pressed = false
				app.pending_redraw = true
			}
		} else if app.device_open && !hit("device_panel", p) && !hit("footer_devices", p) {
			app.device_open = false
			frame.pressed = false
			app.pending_redraw = true
		} else if app.queue_open && hit("queue_scrollbar", p) {
			begin_scrollbar_drag(&app.scrollbar_drag, "queue_rows", p.y)
		} else if hit("library_scrollbar", p) {
			begin_scrollbar_drag(&app.scrollbar_drag, "library_grid", p.y)
		} else if hit("detail_scrollbar", p) {
			app.detail_scroll_armed = false
			begin_scrollbar_drag(&app.scrollbar_drag, "detail_rows", p.y)
		} else if hit("sidebar_handle", p) {
			app.resizing = true
		} else if hit("setup_field", p) ||
		   hit("soloist_field", p) ||
		   hit("track_input", p) && !hit("search_clear", p) {
			app_input_click(app, frame)
		} else {
			consumed = arm_track_drag(app, p, visible.tracks)
		}
		if consumed {app.press_point = nil}
	}
	press, has_press := app.press_point.?
	clicked := frame.clicked && has_press
	release := frame.mouse_click
	if clicked && app.menu.open {
		picked := false
		if app.menu.picker_open {
			for entry, index in app.menu.picker_items {
				if !click_hit("picker_item", press, release, u32(index)) {continue}
				if strings.has_prefix(entry.uri, "spotify:playlist:") {
					_ = library.queue_playlist_write(
						&app.library_client,
						entry.uri[len("spotify:playlist:"):],
						entry.name,
						app.menu.uri,
					)
				}
				picked = true
				break
			}
		}
		keep_open := false
		if !picked {
			for index in 0 ..< app.menu.count {
				if !click_hit("menu_item", press, release, u32(index)) {continue}
				switch app.menu.entries[index].action {
				case .Pin, .Unpin:
					_ = state_toggle_pin(&app.app_state, app.menu.uri)
					if app.menu.uri == detail_card_uri(app.library_client.detail) {
						app.detail_pinned = state_is_pinned(&app.app_state, app.menu.uri)
					}
					app.order_dirty = true
					app.state_dirty = true
				case .Copy_Link:
					copy_link(app, app.menu.uri)
				case .Open_In_Spotify:
					open_spotify_uri(app.menu.uri)
				case .Save_Album, .Remove_Album:
					if release := release_feed_find(&app.library_client, app.menu.uri);
					   release != nil {
						_ = library.toggle_like(
							&app.library_client,
							.Album,
							app.menu.uri[len("spotify:album:"):],
							!release_feed_saved(&app.library_client, release),
						)
					}
				case .Save_Track:
					_ = library.toggle_track_like(&app.library_client, app.menu.uri, true)
				case .Remove_Saved_Track:
					_ = library.toggle_track_like(&app.library_client, app.menu.uri, false)
				case .Play:
					if release := release_feed_find(&app.library_client, app.menu.uri);
					   app.menu.track < 0 && release != nil {
						if release_feed_open_album(&app.library_client, release.entry) {
							replace_string(&app.release_play_uri, app.menu.uri)
						}
					} else if app.menu.track >= 0 &&
					   app.menu.track < len(app.library_client.detail.rows) &&
					   app.library_client.detail.rows[app.menu.track].uri != "" {
						if app_queue_detail(app, app.menu.track) {
							replace_string(&app.release_play_uri, "")
						}
					}
				case .Song_Radio:
					row: library.Track_Row
					if idx := app.menu.track;
					   idx >= 0 && idx < len(app.library_client.detail.rows) {
						candidate := app.library_client.detail.rows[idx]
						if candidate.uri == app.menu.uri {row = candidate}
					}
					if !app_open_radio(app, app.menu.uri, row.name, row.image) {
						show_toast(app, "Couldn't open song radio")
					}
				case .Add_To_Queue:
					if !app_enqueue_uri(app, app.menu.uri) {
						show_toast(app, "Couldn't add to queue")
					}
				case .Add_To_Playlist:
					app.menu.picker_open = true
					keep_open = true
				case .Remove_From_Playlist:
					if len(app.library_client.detail.id) > 0 {
						_ = library.queue_playlist_write(
							&app.library_client,
							app.library_client.detail.id,
							app.library_client.detail.name,
							app.menu.uri,
							remove = true,
						)
					}
				case .Local_Playback:
					app_open_soloist_setup(app)
				case .Sign_Out:
					app_sign_out(app, frame, reset_client_id = false)
				case .Change_Client_ID:
					app_sign_out(app, frame, reset_client_id = true)
				case .Open_Source:
					_ = sdl.OpenURL(SPOTI_REPO_URL)
				case .Sort_Option:
					sort := app.menu.entries[index].sort
					if app.app_state.sort[app.filter] != sort {
						app.app_state.sort[app.filter] = sort
						library.set_index_order(
							&app.library_client,
							app.filter,
							index_order_for(sort),
						)
						scroll_reset_area(&app.smooth, .Grid)
						app.order_dirty = true
						app.state_dirty = true
					}
				}
				break
			}
		}
		if !keep_open {app.menu.open = false}
	} else if clicked {
		toggle_queue := click_hit("footer_queue", press, release)
		if toggle_queue || click_hit("queue_close", press, release) {
			app.queue_open = toggle_queue && !app.queue_open
			app.smooth[.Queue] = {}
			if data := clay.GetScrollContainerData(clay.ID("queue_rows"));
			   data.found && data.scrollPosition != nil {data.scrollPosition.y = 0}
			app.pending_redraw = true
		} else if app.device_open && hit("device_panel", press) {
			// Device picker clicks are handled by app_transport without clicking through.
		} else if app.queue_open && hit("queue_panel", press) {
			index := queue_item_at(app.play_index, visible.queue, press)
			if index >= 0 &&
			   index == queue_item_at(app.play_index, visible.queue, release) &&
			   index < len(app.play_queue) &&
			   !app.play_queue[index].commentary {
				item := app.play_queue[index]
				started := false
				if !item.queued &&
				   (strings.has_prefix(app.queue_detail, "spotify:album:") ||
						   strings.has_prefix(app.queue_detail, "spotify:playlist:")) {
					started = app_start_playback(app, app.queue_detail, item.uri)
				} else {
					started = app_start_playback(app, "", "", collect_uris(app.play_queue[index:]))
				}
				if started {
					replace_string(&app.release_play_uri, "")
					app_note_optimistic_track(app, item)
				}
				app.pending_redraw = true
			}
		} else if click_hit("toolbar_account", press, release) {
			open_account_menu(&app.menu)
		} else if click_hit("toolbar_releases", press, release) {
			if !app.library_client.release_feed.open {nav_save_scroll(&app.nav, detail_scroll_y())}
			was_open := app.library_client.release_feed.open
			library.open_releases(&app.library_client)
			if !was_open {
				app.detail_scroll_armed = false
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
		} else if option, matched := feed_filter_at(press);
		   app.library_client.release_feed.open && matched {
			if up_option, up_matched := feed_filter_at(release);
			   up_matched && up_option == option && app.release_filter != option {
				app.release_filter = option
				if data := clay.GetScrollContainerData(clay.ID("detail_rows"));
				   data.found && data.scrollPosition != nil {
					data.scrollPosition.y = 0
				}
				app.smooth[.Detail].target = 0
				app.smooth[.Detail].active = false
				app.detail_scroll_armed = false
				app.pending_redraw = true
			}
		} else if app.library_client.release_feed.open &&
		   click_hit("detail_rows", press, release) {
			for index in release_feed_visible_indices(app.library_client.release_feed.items[:], app.release_filter, visible.feed) {
				if !click_hit("feed_row", press, release, u32(index)) {continue}
				release_item := &app.library_client.release_feed.items[index]
				if click_hit("feed_save", press, release, u32(index)) {
					_ = library.toggle_like(
						&app.library_client,
						.Album,
						release_item.entry.uri[len("spotify:album:"):],
						!release_feed_saved(&app.library_client, release_item),
					)
				} else if click_hit("feed_play", press, release, u32(index)) {
					if release_feed_open_album(&app.library_client, release_item.entry) {
						replace_string(&app.release_play_uri, release_item.entry.uri)
					}
				} else if !hit("feed_save", press, u32(index)) &&
				   !hit("feed_play", press, u32(index)) {
					base := artist_link_id(u32(index), 0)
					if pressed := artist_link_at(
						release_item.artist_links,
						"feed_artist_link",
						base,
						press,
					); pressed != nil {
						if pressed ==
						   artist_link_at(
							   release_item.artist_links,
							   "feed_artist_link",
							   base,
							   release,
						   ) {
							_ = open_entry_page(
								&app.nav_ctx,
								library.Entry{name = pressed.name, uri = pressed.uri},
							)
						}
					} else {
						_ = open_entry_page(&app.nav_ctx, release_item.entry)
					}
				}
				break
			}
		} else if click_hit("sort_button", press, release) {
			open_sort_menu(&app.menu, app.filter, app.app_state.sort[app.filter])
		} else if click_hit("setup_redirect", press, release) {
			c_uri := strings.clone_to_cstring(oauth.WEB_REDIRECT_URI)
			defer delete(c_uri)
			show_toast(
				app,
				sdl.SetClipboardText(c_uri) ? "Redirect URI copied" : "Could not copy redirect URI",
			)
		} else if click_hit("setup_dashboard", press, release) {
			_ = sdl.OpenURL(SPOTIFY_DASHBOARD)
		} else if click_hit("setup_save", press, release) {
			submit_setup(app)
		} else if click_hit("soloist_dashboard", press, release) {
			_ = sdl.OpenURL(SOLOIST_DASHBOARD)
		} else if click_hit("soloist_save", press, release) {
			submit_soloist_key(app)
		} else if click_hit("soloist_retry", press, release) {
			soloist.send(&app.soloist_client, .Retry)
		} else if click_hit("soloist_change_key", press, release) {
			app_open_soloist_setup(app, edit_key = true)
		} else if click_hit("soloist_quality", press, release, 0) {
			if app.app_state.soloist_lossless {
				app.app_state.soloist_lossless = false
				app.state_dirty = true
				soloist.send(&app.soloist_client, .Set_Lossless, flag = false)
				show_toast(app, "Audio quality set to Very high (320 kbps)")
			}
		} else if click_hit("soloist_quality", press, release, 1) {
			if !app.app_state.soloist_lossless {
				app.app_state.soloist_lossless = true
				app.state_dirty = true
				soloist.send(&app.soloist_client, .Set_Lossless, flag = true)
				show_toast(app, "Audio quality set to Lossless")
			}
		} else if click_hit("soloist_skip", press, release) {
			app_dismiss_soloist_setup(app)
		} else if click_hit("library_sign_in", press, release) {
			if kind, ok := frame.auth_prompt.?; ok {_ = open_prompt_url(kind)}
		} else if click_hit("library_retry", press, release) {
			if library.restart(&app.library_client) {frame.redraw = true}
		} else if click_hit("setup_change_client_id", press, release) {
			app_sign_out(app, frame, reset_client_id = true)
		} else if click_hit("detail_retry", press, release) {
			detail := &app.library_client.detail
			if library.open_detail(
				&app.library_client,
				detail.source,
				detail.id,
				{
					name = detail.name,
					image = detail.image,
					subtitle = detail.subtitle,
					year = detail.year,
					saved = detail.liked,
					total = detail.total,
				},
			) {frame.redraw = true}
		} else {
			handled := false
			if click_hit("toolbar_back", press, release) {
				app.nav_back_pressed = true
				handled = true
			} else if click_hit("toolbar_forward", press, release) {
				app.nav_forward_pressed = true
				handled = true
			} else if click_hit("search_clear", press, release) {
				ui.editor_select_all(&app.editor)
				app.input_changed = ui.editor_delete(&app.editor, .Left) || app.input_changed
				app.editor.selecting = false
				app.pending_redraw = true
				handled = true
			}
			if !handled {
				library_tabs, search_tabs := LIBRARY_TABS, SEARCH_TABS
				tabs := library_tabs[:]
				if app.search_mode {tabs = search_tabs[:]}
				for tab, index in tabs {
					if !click_hit("chip", press, release, u32(index)) {continue}
					current := app.search_mode ? app.search_kind : app.filter
					if current != tab {
						if app.search_mode {app.search_kind = tab} else {
							app.filter, app.app_state.tab = tab, tab
							app.state_dirty = true
						}
						nav_save_scroll(&app.nav, detail_scroll_y())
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
					if !app.search_mode {retry_failed_covers(&app.textures)}
					handled = true
					break
				}
			}
			if !handled && click_hit("library_grid", press, release) {
				for index in visible.cards.first ..< visible.cards.last {
					entry := frame.display_page.items[index]
					if !click_hit("card", press, release, u32(index)) {continue}
					if app.search_mode && frame.display_kind == .Tracks {
						if app_start_playback(
							app,
							"",
							"",
							collect_uris(frame.display_page.items[index:]),
						) {
							replace_string(&app.queue_detail, "")
							replace_string(&app.release_play_uri, "")
							links: [1]library.Artist_Link
							artist_links: []library.Artist_Link
							if entry.first_artist != "" || entry.artist_uri != "" {
								links[0] = {
									name = entry.first_artist,
									uri  = entry.artist_uri,
								}
								artist_links = links[:]
							}
							app_note_optimistic_track(
								app,
								{
									uri = entry.uri,
									name = entry.name,
									artist = entry.subtitle,
									album = entry.album,
									album_uri = entry.album_uri,
									cover = entry.image,
									duration_ms = entry.duration_ms,
									artist_links = artist_links,
								},
							)
							handled = true
						}
					} else {
						handled = open_entry_page(&app.nav_ctx, entry)
					}
					break
				}
			}
			if !handled && app.library_client.detail.ready {
				if link := artist_link_clicked(
					app.library_client.detail.artist_links,
					"hero_artist_link",
					0,
					press,
					release,
				); link != nil {
					handled = open_entry_page(
						&app.nav_ctx,
						library.Entry{name = link.name, uri = link.uri},
					)
				}
			}
			if !handled && app.library_client.detail.ready {
				if detail := &app.library_client.detail;
				   detail.live_session && click_hit("dj_skip", press, release) {
					if app.remote_control {
						_ = library.send_player_command(&app.library_client, .Next)
					} else if app_soloist_ready(app) {
						soloist.send(&app.soloist_client, .Next)
					}
					handled = true
				} else if detail.live_session && click_hit("dj_restart", press, release) {
					_ = app_start_dj(app, detail^)
					handled = true
				} else if detail.source == .Artist &&
				   !library.detail_loading_visible(&app.library_client) &&
				   click_hit("hero_radio", press, release) {
					handled = app_open_radio(
						app,
						detail_card_uri(detail^),
						detail.name,
						detail.image,
					)
					if !handled {show_toast(app, "Couldn't open artist radio")}
				} else if click_hit("hero_like", press, release) {
					detail := app.library_client.detail
					if detail.source != .Liked &&
					   !app.library_client.detail_loading &&
					   library.toggle_like(
						   &app.library_client,
						   detail.source,
						   detail.id,
						   !detail.liked,
					   ) {
						handled = true
					}
				} else if click_hit("hero_pin", press, release) {
					app.detail_pinned = state_toggle_pin(
						&app.app_state,
						detail_card_uri(app.library_client.detail),
					)
					app.order_dirty = true
					app.state_dirty = true
					handled = true
				} else if click_hit("hero_copy_link", press, release) &&
				   !library.detail_loading_visible(&app.library_client) {
					copy_link(app, detail_card_uri(app.library_client.detail))
					handled = true
				} else if click_hit("spotify_link", press, release) &&
				   !app.library_client.detail_loading {
					open_spotify_uri(detail_card_uri(app.library_client.detail))
					handled = true
				} else if app.library_client.detail.source == .Artist {
					for group in library.Album_Group {
						if open_release_card(
							&app.nav_ctx,
							press,
							release,
							RELEASE_CARD_IDS[group],
							library.detail_release_group(&app.library_client.detail, group).items[:],
							visible_release_section(visible, group),
						) {
							handled = true
							break
						}
					}
				}
				if !handled && dj_detail_active(app, app.library_client.detail) {
					handled = dj_click_links(app, press, release)
				}
				if !handled &&
				   !app.library_client.detail.live_session &&
				   click_hit("detail_rows", press, release) {
					for index in visible.tracks.first ..< visible.tracks.last {
						if !click_hit("track_row", press, release, u32(index)) {continue}
						// A linked artist or album opens its own page instead
						// of playing the row. Same compound IDs as the layout.
						row_slot, loaded, _ := library.detail_visual_slot(
							app.library_client.detail,
							index,
						)
						if !loaded || app.library_client.detail.rows[row_slot].uri == "" {break}
						row := app.library_client.detail.rows[row_slot]
						slot := u32(index - visible.tracks.first)
						if link := artist_link_clicked(
							row.artist_links,
							"artist_link",
							artist_link_id(slot, 0),
							press,
							release,
						); link != nil {
							handled = open_entry_page(
								&app.nav_ctx,
								library.Entry{name = link.name, uri = link.uri},
							)
						}
						if !handled &&
						   row.album_uri != "" &&
						   click_hit("album_link", press, release, u32(index)) {
							handled = open_entry_page(
								&app.nav_ctx,
								library.Entry {
									name = row.album,
									uri = row.album_uri,
									image = row.image,
								},
							)
						}
						break
					}
				}
			}
			if !handled && app.input_active {
				app.input_active = false
				app.editor.selecting = false
				ui.editor_move(&app.editor, app.editor.editing.selection[0])
				_ = sdl.StopTextInput(app.state.window)
			}
		}
	}
}
