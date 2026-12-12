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
		frame.mouse_click.x,
		frame.click_count,
		mod & sdl.KMOD_SHIFT != {},
	)
	app.pending_redraw = true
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
		uri := app.selected
		if app.play_index >= 0 && app.play_index < len(app.play_queue) {
			uri = app.play_queue[app.play_index].uri
		} else if uri == "" {
			uri = app.app_state.last_played.track
		}
		if uri !=
		   "" {open_link_menu(&app.menu, frame.mouse_right, uri)} else {app.menu.open = false}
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
	frame.track_selected = false
	if frame.clicked && app.menu.open {
		picked := false
		if app.menu.picker_open {
			for entry, index in app.menu.picker_items {
				if !hit("picker_item", frame.mouse_click, u32(index)) {continue}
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
				if !hit("menu_item", frame.mouse_click, u32(index)) {continue}
				switch app.menu.entries[index].action {
				case .Pin:
					_ = state_toggle_pin(&app.app_state, app.menu.uri)
					if app.menu.uri == detail_card_uri(app.library_client.detail) {
						app.detail_pinned = state_is_pinned(&app.app_state, app.menu.uri)
					}
					app.order_dirty = true
					app.state_dirty = true
				case .Pick_Sort:
					app.app_state.sort[app.filter] = app.menu.sorts[index]
					app.order_dirty = true
					app.state_dirty = true
				case .Copy_Link:
					copy_link(app, app.menu.uri)
				case .Open_In_Spotify:
					open_spotify_uri(app.menu.uri)
				case .Save_Album:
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
						frame.track_selected = app_queue_detail(app, app.menu.track)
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
					app_sign_out(app, reset_client_id = false)
				case .Change_Client_ID:
					app_sign_out(app, reset_client_id = true)
				}
				break
			}
		}
		if !keep_open {app.menu.open = false}
	} else if frame.clicked {
		toggle_queue := hit("footer_queue", frame.mouse_click)
		if toggle_queue || hit("queue_close", frame.mouse_click) {
			app.queue_open = toggle_queue && !app.queue_open
			app.smooth[.Queue] = {}
			if data := clay.GetScrollContainerData(clay.ID("queue_rows"));
			   data.found && data.scrollPosition != nil {data.scrollPosition.y = 0}
			app.pending_redraw = true
		} else if app.queue_open && hit("queue_scrollbar", frame.mouse_click) {
			begin_scrollbar_drag(&app.scrollbar_drag, "queue_rows", frame.mouse_click.y)
		} else if app.queue_open && hit("queue_panel", frame.mouse_click) {
			index := queue_item_at(app.play_index, visible.queue, frame.mouse_click)
			if index >= 0 && index < len(app.play_queue) {
				uris := [1]string{app.play_queue[index].uri}
				if app_start_playback(app, "", "", uris[:]) {
					frame.track_selected = app_select_play_item(app, index)
				}
				app.pending_redraw = true
			}
		} else if hit("toolbar_account", frame.mouse_click) {
			anchor := clay.GetElementData(clay.ID("toolbar_account")).boundingBox
			open_account_menu(&app.menu, anchor, frame.density)
		} else if hit("toolbar_releases", frame.mouse_click) {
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
		} else if option, matched := feed_filter_at(frame.mouse_click);
		   app.library_client.release_feed.open && matched {
			if app.release_filter != option {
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
		} else if app.library_client.release_feed.open && hit("detail_rows", frame.mouse_click) {
			for index in release_feed_visible_indices(app.library_client.release_feed.items[:], app.release_filter, visible.feed) {
				if !hit_clipped(
					"feed_row",
					"detail_rows",
					frame.mouse_click,
					u32(index),
				) {continue}
				release := &app.library_client.release_feed.items[index]
				if hit("feed_save", frame.mouse_click, u32(index)) {
					_ = library.toggle_like(
						&app.library_client,
						.Album,
						release.entry.uri[len("spotify:album:"):],
						!release_feed_saved(&app.library_client, release),
					)
				} else if hit("feed_play", frame.mouse_click, u32(index)) {
					if release_feed_open_album(&app.library_client, release.entry) {
						replace_string(&app.release_play_uri, release.entry.uri)
					}
				} else {
					entry := release.entry
					if link := artist_link_at(
						release.artist_links,
						"feed_artist_link",
						artist_link_id(u32(index), 0),
						frame.mouse_click,
					); link != nil {
						entry = {
							name = link.name,
							uri  = link.uri,
						}
					}
					_ = open_entry_page(&app.nav_ctx, entry)
				}
				break
			}
		} else if hit("library_scrollbar", frame.mouse_click) {
			begin_scrollbar_drag(&app.scrollbar_drag, "library_grid", frame.mouse_click.y)
		} else if hit("detail_scrollbar", frame.mouse_click) {
			app.detail_scroll_armed = false
			begin_scrollbar_drag(&app.scrollbar_drag, "detail_rows", frame.mouse_click.y)
		} else if hit("sidebar_handle", frame.mouse_click) {
			app.resizing = true
		} else if hit("sort_button", frame.mouse_click) {
			open_sort_menu(&app.menu, frame.mouse_click, app.app_state.sort[app.filter])
		} else if hit("setup_field", frame.mouse_click) {
			app_input_click(app, frame)
		} else if hit("setup_redirect", frame.mouse_click) {
			c_uri := strings.clone_to_cstring(oauth.WEB_REDIRECT_URI)
			defer delete(c_uri)
			show_toast(
				app,
				sdl.SetClipboardText(c_uri) ? "Redirect URI copied" : "Could not copy redirect URI",
			)
		} else if hit("setup_dashboard", frame.mouse_click) {
			_ = sdl.OpenURL(SPOTIFY_DASHBOARD)
		} else if hit("setup_save", frame.mouse_click) {
			submit_setup(app)
		} else if hit("soloist_field", frame.mouse_click) {
			app_input_click(app, frame)
		} else if hit("soloist_dashboard", frame.mouse_click) {
			_ = sdl.OpenURL(SOLOIST_DASHBOARD)
		} else if hit("soloist_save", frame.mouse_click) {
			submit_soloist_key(app)
		} else if hit("soloist_retry", frame.mouse_click) {
			soloist.send(&app.soloist_client, .Retry)
		} else if hit("soloist_change_key", frame.mouse_click) {
			app_open_soloist_setup(app, edit_key = true)
		} else if hit("soloist_quality", frame.mouse_click, 0) {
			if app.app_state.soloist_lossless {
				app.app_state.soloist_lossless = false
				app.state_dirty = true
				soloist.send(&app.soloist_client, .Set_Lossless, flag = false)
				show_toast(app, "Audio quality set to Very high (320 kbps)")
			}
		} else if hit("soloist_quality", frame.mouse_click, 1) {
			if !app.app_state.soloist_lossless {
				app.app_state.soloist_lossless = true
				app.state_dirty = true
				soloist.send(&app.soloist_client, .Set_Lossless, flag = true)
				show_toast(app, "Audio quality set to Lossless")
			}
		} else if hit("soloist_skip", frame.mouse_click) {
			app_dismiss_soloist_setup(app)
		} else if hit("library_sign_in", frame.mouse_click) {
			_ = open_prompt_url(.Library)
		} else if hit("library_retry", frame.mouse_click) {
			if library.restart(&app.library_client) {frame.redraw = true}
		} else if hit("setup_change_client_id", frame.mouse_click) {
			app_sign_out(app, reset_client_id = true)
		} else if hit("detail_retry", frame.mouse_click) {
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
			if hit("toolbar_back", frame.mouse_click) {
				app.nav_back_pressed = true
				handled = true
			} else if hit("toolbar_forward", frame.mouse_click) {
				app.nav_forward_pressed = true
				handled = true
			} else if hit("search_clear", frame.mouse_click) {
				ui.editor_select_all(&app.editor)
				app.input_changed = ui.editor_delete(&app.editor, .Left) || app.input_changed
				app.editor.selecting = false
				app.pending_redraw = true
				handled = true
			} else if hit("track_input", frame.mouse_click) {
				app_input_click(app, frame)
				handled = true
			}
			if !handled {
				library_tabs, search_tabs := LIBRARY_TABS, SEARCH_TABS
				tabs := library_tabs[:]
				if app.search_mode {tabs = search_tabs[:]}
				for tab, index in tabs {
					if !hit("chip", frame.mouse_click, u32(index)) {continue}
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
			if !handled {
				for index in visible.cards.first ..< visible.cards.last {
					entry := frame.display_page.items[index]
					if !hit_clipped(
						"card",
						"library_grid",
						frame.mouse_click,
						u32(index),
					) {continue}
					if app.search_mode && frame.display_kind == .Tracks {
						if app_start_playback(
							app,
							"",
							"",
							collect_uris(frame.display_page.items[index:]),
						) {
							build_play_queue(&app.play_queue, frame.display_page.items[:])
							replace_string(&app.queue_detail, "")
							frame.track_selected = app_select_play_item(app, index)
							handled = frame.track_selected
						}
					} else {
						handled = open_entry_page(&app.nav_ctx, entry)
					}
					break
				}
			}
			if !handled && app.library_client.detail.ready {
				if link := artist_link_at(
					app.library_client.detail.artist_links,
					"hero_artist_link",
					0,
					frame.mouse_click,
				); link != nil {
					handled = open_entry_page(
						&app.nav_ctx,
						library.Entry{name = link.name, uri = link.uri},
					)
				}
			}
			if !handled && app.library_client.detail.ready {
				if detail := &app.library_client.detail;
				   detail.source == .Artist &&
				   !library.detail_loading_visible(&app.library_client) &&
				   hit("hero_radio", frame.mouse_click) {
					handled = app_open_radio(
						app,
						detail_card_uri(detail^),
						detail.name,
						detail.image,
					)
					if !handled {show_toast(app, "Couldn't open artist radio")}
				} else if hit("hero_like", frame.mouse_click) {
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
				} else if hit("hero_pin", frame.mouse_click) {
					app.detail_pinned = state_toggle_pin(
						&app.app_state,
						detail_card_uri(app.library_client.detail),
					)
					app.order_dirty = true
					app.state_dirty = true
					handled = true
				} else if hit("hero_copy_link", frame.mouse_click) &&
				   !library.detail_loading_visible(&app.library_client) {
					copy_link(app, detail_card_uri(app.library_client.detail))
					handled = true
				} else if hit("spotify_link", frame.mouse_click) &&
				   !app.library_client.detail_loading {
					open_spotify_uri(detail_card_uri(app.library_client.detail))
					handled = true
				} else if app.library_client.detail.source == .Artist {
					handled =
						open_release_card(
							&app.nav_ctx,
							frame.mouse_click,
							"release_card",
							app.library_client.detail.albums.items[:],
							visible.releases,
						) ||
						open_release_card(
							&app.nav_ctx,
							frame.mouse_click,
							"single_card",
							app.library_client.detail.singles.items[:],
							visible.singles,
						)
				}
				if !handled {
					for index in visible.tracks.first ..< visible.tracks.last {
						if !hit_clipped(
							"track_row",
							"detail_rows",
							frame.mouse_click,
							u32(index),
						) {continue}
						// A linked artist opens its own page instead of
						// playing the row. Same compound IDs as the layout.
						row_slot, loaded, _ := library.detail_visual_slot(
							app.library_client.detail,
							index,
						)
						if !loaded || app.library_client.detail.rows[row_slot].uri == "" {break}
						row := app.library_client.detail.rows[row_slot]
						slot := u32(index - visible.tracks.first)
						if link := artist_link_at(
							row.artist_links,
							"artist_link",
							artist_link_id(slot, 0),
							frame.mouse_click,
						); link != nil {
							handled = open_entry_page(
								&app.nav_ctx,
								library.Entry{name = link.name, uri = link.uri},
							)
						}
						if !handled &&
						   row.album_uri != "" &&
						   hit_clipped(
							   "album_link",
							   "detail_rows",
							   frame.mouse_click,
							   u32(index),
						   ) {
							handled = open_entry_page(
								&app.nav_ctx,
								library.Entry {
									name = row.album,
									uri = row.album_uri,
									image = row.image,
								},
							)
						}
						if handled {break}
						// Arm a drag instead of playing: the play only fires
						// on release without a drag, so a drop onto a
						// playlist never also starts the track.
						ui.editor_set_text(&app.editor, "")
						app.drag_candidate = true
						app.dragging = false
						app.drag_index = row_slot
						app.drag_start = frame.mouse_click
						delete(app.drag_uri)
						app.drag_uri = strings.clone(row.uri)
						delete(app.drag_label)
						app.drag_label = strings.clone(row.name)
						handled = true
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