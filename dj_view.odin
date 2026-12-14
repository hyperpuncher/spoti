// Live session view for server-driven dynamic playlists (Spotify AI DJ).
package main

import "core:fmt"
import "core:math"
import library "spotify/library"
import ui "ui"
import clay "vendor/clay"
import sdl "vendor:sdl3"

DJ_PREVIOUS_LIMIT :: 20
// Minimum pane width to fit hero_play + DJ pills + 4 library icons on one row.
DJ_SINGLE_ROW_MIN_WIDTH :: f32(540)

dj_current_item :: proc(items: []Play_Item, index: int) -> (item: Play_Item, ok: bool) {
	if index >= 0 && index < len(items) {return items[index], true}
	return {}, false
}

dj_upcoming_slice :: proc(items: []Play_Item, index: int) -> []Play_Item {
	start := index >= 0 && index < len(items) ? index + 1 : 0
	return start < len(items) ? items[start:] : nil
}

// Count music tracks coming up in the current set (before the next DJ break).
dj_set_upcoming_count :: proc(view: View) -> int {
	count := 0
	for item in dj_upcoming_slice(view.queue_items, view.queue_index) {
		if item.commentary {
			if count > 0 {break}
			continue
		}
		count += 1
	}
	return count
}

dj_hero_status :: proc(detail: ^library.Detail, view: View) -> string {
	owner := detail.subtitle != "" ? detail.subtitle : "spotify"
	if view.dj_starting {
		return fmt.tprintf("%s  •  Starting…", owner)
	}
	if !view.dj_active {
		return fmt.tprintf("%s  •  Personalized mix with commentary", owner)
	}
	if !view.playing {
		return fmt.tprintf("%s  •  Paused", owner)
	}
	if current, ok := dj_current_item(view.queue_items, view.queue_index);
	   ok && current.commentary {
		return fmt.tprintf("%s  •  DJ commentary", owner)
	}
	upcoming := dj_set_upcoming_count(view)
	if upcoming > 0 {
		return fmt.tprintf("%s  •  Playing now  •  %d upcoming", owner, upcoming)
	}
	return fmt.tprintf("%s  •  Playing now", owner)
}

// Minimum width of a pill so Clay never compresses a SizingFit button below
// its non-wrapping label (per Clay docs: CLAY_SIZING_FIT shrinks down to min).
@(private)
dj_pill_width :: proc(ui_state: ^ui.State, label: string, d: f32) -> f32 {
	text_w := hero_text_width(ui_state, label, FONT_BODY, FONT_MEDIUM)
	if text_w <= 0 {return 0}
	return math.ceil(text_w) + (12 + 14 + 14 + 7 + 2) * d
}

dj_action_pills :: proc(view: View, textures: ^Textures, ui_state: ^ui.State, d: f32) {
	if !view.dj_active {return}
	dj_action_pill("dj_skip", "skip-forward-filled", "Skip", textures, ui_state, d)
	dj_action_pill("dj_restart", "rotate-cw", "New Session", textures, ui_state, d)
}

@(private)
dj_action_pill :: proc(id, icon, label: string, textures: ^Textures, ui_state: ^ui.State, d: f32) {
	element_id := clay.ID(id)
	min_w := dj_pill_width(ui_state, label, d)
	if clay.UI(element_id)(
	{
		layout = {
			sizing = {width = clay.SizingFit({min = min_w}), height = clay.SizingFixed(34 * d)},
			padding = {left = u16(12 * d), right = u16(14 * d)},
			childGap = u16(7 * d),
			childAlignment = {y = .Center},
		},
		backgroundColor = hover(element_id) ? theme.hover : theme.panel,
		cornerRadius = clay.CornerRadiusAll(17 * d),
	},
	) {
		icon_element(textures, icon, .White, 14 * d)
		clay.Text(
			label,
			{fontId = FONT_MEDIUM, fontSize = FONT_BODY, textColor = theme.text, wrapMode = .None},
		)
	}
}

@(private)
dj_section_label :: proc(text: string, top_pad: f32, d: f32) {
	if clay.UI()(
	{
		layout = {
			sizing = {width = clay.SizingGrow()},
			padding = {top = u16(top_pad), bottom = u16(6 * d)},
		},
	},
	) {
		clay.Text(
			text,
			{
				fontId = FONT_SEMIBOLD,
				fontSize = FONT_BODY,
				textColor = theme.text,
				wrapMode = .None,
			},
		)
	}
}

@(private)
dj_commentary_divider :: proc(d: f32) {
	if clay.UI()(
	{
		layout = {
			sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(36 * d)},
			padding = {left = u16(10 * d), right = u16(10 * d)},
			childGap = u16(10 * d),
			childAlignment = {y = .Center},
		},
	},
	) {
		if clay.UI()(
		{
			layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(max(1, d))}},
			backgroundColor = theme.card,
		},
		) {}
		if clay.UI()(
		{
			layout = {
				sizing = {width = clay.SizingFixed(6 * d), height = clay.SizingFixed(6 * d)},
			},
			backgroundColor = theme.green,
			cornerRadius = clay.CornerRadiusAll(3 * d),
		},
		) {}
		clay.Text(
			"DJ commentary  •  next set",
			{fontSize = FONT_CAPTION, textColor = theme.muted, wrapMode = .None},
		)
		if clay.UI()(
		{
			layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(max(1, d))}},
			backgroundColor = theme.card,
		},
		) {}
	}
}

@(private)
dj_now_card :: proc(
	detail: ^library.Detail,
	item: Play_Item,
	view: View,
	textures: ^Textures,
	ui_state: ^ui.State,
	usable, d: f32,
) {
	id := clay.ID("dj_now")
	highlighted :=
		!item.commentary && (hover(id, .Default) || menu_targets(view.menu, id, item.uri))
	bg := item.commentary ? theme.badge_bg : highlighted ? theme.hover : theme.panel
	time_label :=
		view.total != "" && view.total != "0:00" ? fmt.tprintf("%s / %s", view.elapsed, view.total) : item.duration_ms > 0 ? duration_text_alloc(item.duration_ms) : ""
	time_width :=
		time_label != "" ? max(64 * d, hero_text_width(ui_state, time_label, FONT_BODY, FONT_NUMERIC) + 8 * d) : 0
	text_budget := max(80 * d, usable - 88 * d - time_width)
	if clay.UI(id)(
	{
		layout = {
			sizing = {width = clay.SizingGrow()},
			padding = {
				left = u16(12 * d),
				right = u16(14 * d),
				top = u16(10 * d),
				bottom = u16(10 * d),
			},
			childGap = u16(12 * d),
			childAlignment = {y = .Center},
		},
		backgroundColor = bg,
		cornerRadius = clay.CornerRadiusAll(8 * d),
	},
	) {
		cover := item.commentary ? detail.image : item.cover != "" ? item.cover : view.cover
		cover_element(textures, cover, 44 * d, 6 * d)
		if clay.UI()(
		{
			layout = {
				layoutDirection = .TopToBottom,
				sizing = {width = clay.SizingGrow()},
				childGap = u16(3 * d),
			},
		},
		) {
			if item.commentary {
				heading :=
					item.name != "" ? fmt.tprintf("DJ commentary  •  %s", item.name) : "DJ commentary"
				clay.Text(
					heading,
					{
						fontId = FONT_SEMIBOLD,
						fontSize = FONT_SUBHEAD,
						textColor = theme.green,
						wrapMode = .None,
					},
				)
				fitted_text(
					ui_state,
					"Introducing the next set",
					text_budget,
					{fontSize = FONT_BODY, textColor = theme.muted, wrapMode = .None},
				)
			} else {
				title_budget :=
					item.explicit ? max(0, text_budget - (EXPLICIT_BADGE_SIZE + EXPLICIT_BADGE_GAP) * d) : text_budget
				title_text := hero_fit_text(
					ui_state,
					item.name != "" ? item.name : "Track title unavailable",
					title_budget,
					FONT_SUBHEAD,
					FONT_SEMIBOLD,
					context.temp_allocator,
				)
				if clay.UI()(
				{
					layout = {
						sizing = {width = clay.SizingGrow()},
						childAlignment = {y = .Center},
						childGap = u16(EXPLICIT_BADGE_GAP * d),
					},
				},
				) {
					clay.Text(
						title_text,
						{
							fontId = FONT_SEMIBOLD,
							fontSize = FONT_SUBHEAD,
							textColor = theme.green,
							wrapMode = .None,
						},
					)
					if item.explicit {explicit_badge(ui_state, d)}
				}
				if clay.UI()(
				{layout = {sizing = {width = clay.SizingGrow()}, childAlignment = {y = .Center}}},
				) {
					artist_budget := item.album != "" ? text_budget * 0.55 : text_budget
					if len(item.artist_links) > 0 {
						artist_links_row(
							ui_state,
							item.artist_links,
							artist_budget,
							"dj_now_artist",
							0,
							size = FONT_BODY,
						)
					} else if item.artist != "" {
						fitted_text(
							ui_state,
							item.artist,
							artist_budget,
							{fontSize = FONT_BODY, textColor = theme.muted, wrapMode = .None},
						)
					}
					if item.album != "" {
						clay.Text(
							"  •  ",
							{fontSize = FONT_BODY, textColor = theme.muted, wrapMode = .None},
						)
						album_name := hero_fit_text(
							ui_state,
							item.album,
							max(0, text_budget * 0.42),
							FONT_BODY,
							FONT_REGULAR,
							context.temp_allocator,
						)
						metadata_link(
							"dj_now_album",
							0,
							album_name,
							item.album_uri != "",
							{fontSize = FONT_BODY, textColor = theme.muted, wrapMode = .None},
						)
					}
				}
			}
		}
		if time_label != "" {
			if clay.UI()(
			{
				layout = {
					sizing = {width = clay.SizingFixed(time_width)},
					childAlignment = {x = .Right, y = .Center},
				},
			},
			) {
				clay.Text(
					time_label,
					{
						fontId = FONT_NUMERIC,
						fontSize = FONT_BODY,
						textColor = theme.muted,
						wrapMode = .None,
					},
				)
			}
		}
	}
}

@(private)
dj_track_row :: proc(
	item: Play_Item,
	row_id, artist_id, album_id: string,
	index: int,
	number_label: string,
	muted: bool,
	view: View,
	textures: ^Textures,
	ui_state: ^ui.State,
	row_layout: Track_Row_Layout,
	d: f32,
) {
	id := clay.ID(row_id, u32(index))
	highlighted := hover(id, .Default) || menu_targets(view.menu, id, item.uri)
	title_color := muted && !highlighted ? theme.muted : theme.text
	badge_budget := item.explicit ? (EXPLICIT_BADGE_SIZE + EXPLICIT_BADGE_GAP) * d : 0
	title_box := max(0, row_layout.title_box - 12 * d)
	title_budget := max(0, (row_layout.columns ? title_box : row_layout.title_max) - badge_budget)
	title_text := hero_fit_text(
		ui_state,
		item.name != "" ? item.name : "Track title unavailable",
		title_budget,
		FONT_SUBHEAD,
		FONT_MEDIUM,
		context.temp_allocator,
	)
	artist_box :=
		row_layout.columns ? max(0, row_layout.row_text - row_layout.title_box - row_layout.album_width - 12 * d) : max(0, row_layout.row_text - hero_text_width(ui_state, title_text, FONT_SUBHEAD, FONT_MEDIUM) - badge_budget - 16 * d)

	if clay.UI(id)(
	{
		layout = {
			sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(42 * d)},
			padding = {left = u16(10 * d), right = u16(14 * d)},
			childAlignment = {y = .Center},
			childGap = u16(ROW_GAP * d),
		},
		backgroundColor = highlighted ? theme.hover : clay.Color{},
		cornerRadius = clay.CornerRadiusAll(6 * d),
	},
	) {
		if clay.UI()(
		{
			layout = {
				sizing = {width = clay.SizingFixed(row_layout.num_width)},
				childAlignment = {x = .Center, y = .Center},
			},
		},
		) {
			if number_label != "" {
				clay.Text(
					number_label,
					{
						fontId = FONT_NUMERIC,
						fontSize = FONT_BODY,
						textColor = theme.muted,
						wrapMode = .None,
					},
				)
			} else {
				icon_element(textures, "dot", .Muted, 16 * d)
			}
		}
		if clay.UI()(
		{
			layout = {
				sizing = {
					width = row_layout.columns ? clay.SizingFixed(title_box) : clay.SizingFit({max = row_layout.title_max}),
				},
				childAlignment = {y = .Center},
				childGap = u16(EXPLICIT_BADGE_GAP * d),
			},
		},
		) {
			clay.Text(
				title_text,
				{
					fontId = FONT_MEDIUM,
					fontSize = FONT_SUBHEAD,
					textColor = title_color,
					wrapMode = .None,
				},
			)
			if item.explicit {explicit_badge(ui_state, d)}
		}
		if clay.UI()(
		{layout = {sizing = {width = clay.SizingGrow()}, childAlignment = {y = .Center}}},
		) {
			if len(item.artist_links) > 0 {
				artist_links_row(
					ui_state,
					item.artist_links,
					artist_box,
					artist_id,
					artist_link_id(u32(index), 0),
					size = FONT_BODY,
				)
			} else if item.artist != "" {
				fitted_text(
					ui_state,
					item.artist,
					artist_box,
					{fontSize = FONT_BODY, textColor = theme.muted, wrapMode = .None},
				)
			}
		}
		if row_layout.album_width > 0 {
			if clay.UI()(
			{
				layout = {
					sizing = {width = clay.SizingFixed(row_layout.album_width)},
					childAlignment = {y = .Center},
				},
			},
			) {
				album_name := hero_fit_text(
					ui_state,
					item.album,
					max(0, row_layout.album_width - 16 * d),
					FONT_BODY,
					FONT_REGULAR,
					context.temp_allocator,
				)
				metadata_link(
					album_id,
					u32(index),
					album_name,
					item.album_uri != "",
					{fontSize = FONT_BODY, textColor = theme.muted, wrapMode = .None},
				)
			}
		}
		if clay.UI()(
		{
			layout = {
				sizing = {width = clay.SizingFixed(ROW_DUR_WIDTH * d)},
				childAlignment = {x = .Right, y = .Center},
			},
		},
		) {
			if item.duration_ms > 0 {
				clay.Text(
					duration_text_alloc(item.duration_ms),
					{
						fontId = FONT_NUMERIC,
						fontSize = FONT_BODY,
						textColor = theme.muted,
						wrapMode = .None,
					},
				)
			}
		}
	}
}

dj_session_page :: proc(
	detail: ^library.Detail,
	view: View,
	textures: ^Textures,
	available_width, dt, d: f32,
	ui_state: ^ui.State,
) {
	usable := max(260 * d, available_width - (56 + SCROLLBAR_OUTSET) * d)
	if clay.UI(clay.ID("detail_rows"))(
	{
		layout = {
			layoutDirection = .TopToBottom,
			sizing = {width = clay.SizingGrow(), height = clay.SizingGrow()},
			padding = {left = u16(28 * d), right = u16(28 * d), bottom = u16(24 * d)},
			childGap = u16(2 * d),
		},
		clip = {horizontal = true, vertical = true, childOffset = scroll_offset()},
	},
	) {
		if !view.dj_active {
			if clay.UI()(
			{
				layout = {
					layoutDirection = .TopToBottom,
					sizing = {width = clay.SizingGrow(), height = clay.SizingGrow()},
					padding = {bottom = u16(48 * d)},
					childGap = u16(8 * d),
					childAlignment = {x = .Center, y = .Center},
				},
			},
			) {
				icon_element(textures, "radio", .Muted, 28 * d)
				clay.Text(
					view.dj_starting ? "Starting DJ…" : "Ready to play",
					{fontId = FONT_BOLD, fontSize = FONT_SUBHEAD, textColor = theme.text},
				)
				clay.Text(
					view.dj_starting ? "Connecting to Spotify Soloist…" : "Press Play to start your DJ mix.",
					{fontSize = FONT_BODY, textColor = theme.muted},
				)
			}
			return
		}

		if current, ok := dj_current_item(view.queue_items, view.queue_index); ok {
			dj_section_label("Now playing", 0, d)
			dj_now_card(detail, current, view, textures, ui_state, usable, d)
		}

		upcoming := dj_upcoming_slice(view.queue_items, view.queue_index)
		row_layout := track_row_boxes(
			available_width - 16 * d,
			max(1, len(upcoming)),
			ui_state,
			d,
			playlist = true,
		)
		row_layout.date_width = 0

		dj_section_label("Up next", 16 * d, d)
		if len(upcoming) == 0 {
			clay.Text(
				"Loading upcoming tracks…",
				{fontSize = FONT_CAPTION, textColor = theme.muted},
			)
		} else {
			track_num := 0
			for item, i in upcoming {
				if item.commentary {
					if track_num > 0 {dj_commentary_divider(d)}
					continue
				}
				track_num += 1
				dj_track_row(
					item,
					"dj_upcoming",
					"dj_up_artist",
					"dj_up_album",
					i,
					fmt.tprintf("%d", track_num),
					false,
					view,
					textures,
					ui_state,
					row_layout,
					d,
				)
			}
		}

		prev_count := min(len(view.dj_previous), DJ_PREVIOUS_LIMIT)
		if prev_count > 0 {
			dj_section_label("Played earlier", 16 * d, d)
			for i in 0 ..< prev_count {
				dj_track_row(
					view.dj_previous[i],
					"dj_previous",
					"dj_prev_artist",
					"dj_prev_album",
					i,
					"",
					true,
					view,
					textures,
					ui_state,
					row_layout,
					d,
				)
			}
		}

		scroll_fades(
			"detail_rows",
			textures,
			textures.fade_detail_top,
			textures.fade_detail_bottom,
			&textures.fade_detail_top_alpha,
			&textures.fade_detail_bottom_alpha,
			28 * d,
			usable,
			dt,
			d,
		)
	}
}

@(private)
dj_click_item_links :: proc(
	app: ^App,
	item: Play_Item,
	artist_id: string,
	artist_base: u32,
	album_id: string,
	album_index: u32,
	press, release: sdl.FPoint,
) -> bool {
	if link := artist_link_clicked(item.artist_links, artist_id, artist_base, press, release);
	   link != nil {
		return open_entry_page(&app.nav_ctx, library.Entry{name = link.name, uri = link.uri})
	}
	if item.album_uri != "" && click_hit(album_id, press, release, album_index) {
		return open_entry_page(
			&app.nav_ctx,
			library.Entry{name = item.album, uri = item.album_uri, image = item.cover},
		)
	}
	return false
}

// Handle artist and album link clicks inside the live DJ session page.
dj_click_links :: proc(app: ^App, press, release: sdl.FPoint) -> bool {
	if !click_hit("detail_rows", press, release) {return false}
	if current, ok := dj_current_item(app.play_queue[:], app.play_index);
	   ok && !current.commentary && click_hit("dj_now", press, release) {
		return dj_click_item_links(
			app,
			current,
			"dj_now_artist",
			0,
			"dj_now_album",
			0,
			press,
			release,
		)
	}
	for item, i in dj_upcoming_slice(app.play_queue[:], app.play_index) {
		if item.commentary || !click_hit("dj_upcoming", press, release, u32(i)) {continue}
		return dj_click_item_links(
			app,
			item,
			"dj_up_artist",
			artist_link_id(u32(i), 0),
			"dj_up_album",
			u32(i),
			press,
			release,
		)
	}
	for item, i in app.play_previous[:min(len(app.play_previous), DJ_PREVIOUS_LIMIT)] {
		if !click_hit("dj_previous", press, release, u32(i)) {continue}
		return dj_click_item_links(
			app,
			item,
			"dj_prev_artist",
			artist_link_id(u32(i), 0),
			"dj_prev_album",
			u32(i),
			press,
			release,
		)
	}
	return false
}

// Open a non-destructive track context menu on right-click in the live DJ view.
open_dj_menu_at :: proc(app: ^App, point: sdl.FPoint) -> bool {
	if !dj_detail_active(app, app.library_client.detail) || !hit("detail_rows", point) {
		return false
	}
	if current, ok := dj_current_item(app.play_queue[:], app.play_index);
	   ok && !current.commentary && current.uri != "" && hit("dj_now", point) {
		open_link_menu(&app.menu, point, current.uri, clay.ID("dj_now"))
		return true
	}
	for item, i in dj_upcoming_slice(app.play_queue[:], app.play_index) {
		if item.commentary || item.uri == "" || !hit("dj_upcoming", point, u32(i)) {continue}
		open_link_menu(&app.menu, point, item.uri, clay.ID("dj_upcoming", u32(i)))
		return true
	}
	for item, i in app.play_previous[:min(len(app.play_previous), DJ_PREVIOUS_LIMIT)] {
		if item.uri == "" || !hit("dj_previous", point, u32(i)) {continue}
		open_link_menu(&app.menu, point, item.uri, clay.ID("dj_previous", u32(i)))
		return true
	}
	return false
}
