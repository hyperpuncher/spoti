package main

import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "core:time"
import library "spotify/library"
import ui "ui"
import clay "vendor/clay"
import sdl "vendor:sdl3"

Visible_Items :: struct {
	first, last:   int,
	before, after: f32,
}

Frame_Visible :: struct {
	cards, tracks, releases, singles, compilations, feed, queue: Visible_Items,
}

RELEASE_CARD_IDS := [library.Album_Group]string {
	.Album       = "release_card",
	.Single      = "single_card",
	.Compilation = "compilation_card",
}

visible_release_section :: proc(
	visible: Frame_Visible,
	group: library.Album_Group,
) -> Visible_Items {
	switch group {
	case .Album:
		return visible.releases
	case .Single:
		return visible.singles
	case .Compilation:
		return visible.compilations
	}
	return visible.releases
}

// Fitting the hero title measures several font sizes, so the result is kept
// until the name, width or size limit changes. Metadata is cheap to rebuild.
Hero_Cache :: struct {
	title_valid:    bool,
	title_name:     string,
	title_width:    f32,
	title_max_size: u16,
	title_text:     string,
	title_size:     u16,
}

free_hero_cache :: proc(cache: ^Hero_Cache) {
	delete(cache.title_name)
	delete(cache.title_text)
	cache^ = {}
}

// A playlist card under a dragged track lights green.
DROP_TARGET :: clay.Color{30, 215, 96, 80}

// Keep one extra row on either side. Spacers retain the complete scroll extent.
visible_items :: proc(count, columns: int, stride, offset, height: f32) -> Visible_Items {
	if count == 0 {return {}}
	rows := (count + columns - 1) / columns
	top := clamp(offset, 0, max(0, f32(rows) * stride - height))
	first := max(0, int(math.floor(top / stride)) - 1)
	last := min(rows, int(math.ceil((top + height) / stride)) + 1)
	return {
		first = first * columns,
		last = min(count, last * columns),
		before = f32(first) * stride,
		after = f32(rows - last) * stride,
	}
}

scroll_items :: proc(
	id: string,
	count, columns: int,
	stride, viewport_height: f32,
	leading: f32 = 0,
) -> Visible_Items {
	scroll := clay.GetScrollContainerData(clay.ID(id))
	offset: f32
	height := viewport_height
	if scroll.found && scroll.scrollPosition != nil {
		offset = -scroll.scrollPosition.y - leading
		if scroll.scrollContainerDimensions.height > 0 {
			height = scroll.scrollContainerDimensions.height
		}
	}
	// Sections share one scroll container and each sees the viewport at its
	// own leading offset. A section wholly outside the viewport renders no
	// cards but keeps its full height as spacers: clamping its offset to
	// zero instead would draw a full viewport of off-screen cards and
	// overflow Clay's fixed 100-entry scroll container array.
	if count > 0 && columns > 0 && stride > 0 {
		section := f32((count + columns - 1) / columns) * stride
		if offset + height <= 0 || offset >= section {return {after = section}}
	}
	return visible_items(count, columns, stride, offset, height)
}

// While pages stream in, the list already spans the full total so the
// scrollbar thumb has its final size. Unknown tail rows render as
// placeholders and collapse away if the server over-reported its total.
detail_item_count :: proc(loaded, total: int, loading: bool) -> int {
	if !loading || total <= loaded {return loaded}
	return total
}

// Same stride as a track row: number plus a bar where the title will land.
track_skeleton :: proc(index: int, num_width, d: f32) {
	if clay.UI()(
	{
		layout = {
			sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(ROW_HEIGHT * d)},
			padding = {left = u16(ROW_PAD_LEFT * d), right = u16(ROW_PAD_RIGHT * d)},
			childAlignment = {y = .Center},
			childGap = u16(ROW_GAP * d),
		},
	},
	) {
		if clay.UI()(
		{layout = {sizing = {width = clay.SizingFixed(num_width)}, childAlignment = {x = .Right}}},
		) {
			clay.Text(
				fmt.tprintf("%d", index + 1),
				{
					fontId = FONT_NUMERIC,
					fontSize = FONT_BODY,
					textColor = theme.muted,
					wrapMode = .None,
				},
			)
		}
		if clay.UI()(
		{
			layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(14 * d)}},
			backgroundColor = theme.card,
			cornerRadius = clay.CornerRadiusAll(7 * d),
		},
		) {}
		if clay.UI()(
		{
			layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(14 * d)}},
			backgroundColor = theme.card,
			cornerRadius = clay.CornerRadiusAll(7 * d),
		},
		) {}
	}
}

// Fixed to the card row height so the grid stride never shifts as covers land.
release_skeleton :: proc(card_width, row_height, d: f32) {
	padding := 8 * d
	cover_size := card_width - padding * 2
	if clay.UI()(
	{
		layout = {
			layoutDirection = .TopToBottom,
			sizing = {width = clay.SizingFixed(card_width), height = clay.SizingFixed(row_height)},
			padding = clay.PaddingAll(u16(padding)),
			childGap = u16(7 * d),
		},
	},
	) {
		if clay.UI()(
		{
			layout = {
				sizing = {
					width = clay.SizingFixed(cover_size),
					height = clay.SizingFixed(cover_size),
				},
			},
			backgroundColor = theme.card,
			cornerRadius = clay.CornerRadiusAll(8 * d),
		},
		) {}
		if clay.UI()(
		{
			layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(13 * d)}},
			backgroundColor = theme.card,
			cornerRadius = clay.CornerRadiusAll(6 * d),
		},
		) {}
	}
}

list_spacer :: proc(height: f32) {
	if height <= 0 {return}
	clay.UI()({layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(height)}}})
}

// Scroll-edge fades over the library grid while content overflows past
// them. Dithered ramp strips stretched over each zone. Opacity eases in
// and out instead of popping. Only overflowed edges draw.
FADE_HEIGHT :: 16
FADE_RATE :: 12.0

approach_alpha :: proc(current, target, dt: f32) -> f32 {
	next := current + (target - current) * min(1, dt * FADE_RATE)
	if abs(next - target) < 0.01 {return target}
	return next
}

scroll_fades :: proc(
	id: string,
	textures: ^Textures,
	top_key, bottom_key: u64,
	top_alpha, bottom_alpha: ^f32,
	x, width, dt, d: f32,
) {
	top_target, bottom_target: f32
	data := clay.GetScrollContainerData(clay.ID(id))
	if data.found && data.scrollPosition != nil {
		pos := data.scrollPosition.y
		height := data.scrollContainerDimensions.height
		if pos < -1 {top_target = 1}
		if data.contentDimensions.height + pos > height + 1 {bottom_target = 1}
		fade_height := FADE_HEIGHT * d
		fade_image(textures, top_key, top_alpha^, x, width, fade_height, 0)
		fade_image(
			textures,
			bottom_key,
			bottom_alpha^,
			x,
			width,
			fade_height,
			height - fade_height,
		)
	}
	top_alpha^ = approach_alpha(top_alpha^, top_target, dt)
	bottom_alpha^ = approach_alpha(bottom_alpha^, bottom_target, dt)
}

fade_image :: proc(textures: ^Textures, key: u64, alpha, x, width, height, y: f32) {
	texture := textures.by_key[key]
	if texture == nil || alpha <= 0.005 {return}
	sdl.SetTextureAlphaMod(texture, u8(alpha * 255))
	if clay.UI()(
	{
		layout = {sizing = {width = clay.SizingFixed(width), height = clay.SizingFixed(height)}},
		image = {imageData = rawptr(uintptr(key))},
		floating = {
			offset = {x, y},
			zIndex = 1,
			pointerCaptureMode = .Passthrough,
			attachTo = .Parent,
		},
	},
	) {}
}

// Three green bars replace the track number on the current row. Heights
// oscillate while audio plays and rest at fixed steps when paused.
playing_bars :: proc(playing: bool, num_width, d: f32) {
	if clay.UI()(
	{
		layout = {
			sizing = {width = clay.SizingFixed(num_width), height = clay.SizingFixed(16 * d)},
			childAlignment = {x = .Right, y = .Bottom},
			childGap = u16(3 * d),
		},
	},
	) {
		phase := f32(sdl.GetTicksNS()) / 1e9 * 7
		for i in 0 ..< 3 {
			height := 7 * d
			if i == 1 {height = 11 * d}
			if playing {
				height = (4 + 9 * (0.5 + 0.5 * math.sin(phase + f32(i) * 2.1))) * d
			}; if clay.UI()(
			{
				layout = {
					sizing = {width = clay.SizingFixed(4 * d), height = clay.SizingFixed(height)},
				},
				backgroundColor = theme.green,
				cornerRadius = clay.CornerRadiusAll(2 * d),
			},
			) {
			}
		}
	}
}

card_row_height :: proc(card_width, text_height, d: f32) -> f32 {
	return(
		card_width -
		16 * d +
		2 * f32(u16(8 * d)) +
		f32(u16(7 * d)) +
		f32(u16(3 * d)) +
		text_height \
	)
}

card_selected :: proc(entry: ^library.Entry, detail: ^library.Detail) -> bool {
	return detail.ready && library.uri_is(entry.uri, detail.source, detail.id)
}

EXPLICIT_BADGE_SIZE :: 14
EXPLICIT_BADGE_GAP :: 6

explicit_badge :: proc(state: ^ui.State, d: f32) {
	FONT_ID :: FONT_BOLD
	FONT_SIZE :: 10
	size := EXPLICIT_BADGE_SIZE * d
	label: clay.FloatingElementConfig
	if state != nil {
		ink := ui.label_bounds(state, "E", FONT_SIZE * d, FONT_ID)
		if ink.width > 0 {
			// Center the visible letter, excluding font bearings and descent space.
			label = {
				offset = {(size - ink.width) / 2 - ink.x, (size - ink.height) / 2 - ink.y},
				attachTo = .Parent,
				attachment = {element = .LeftTop, parent = .LeftTop},
				pointerCaptureMode = .Passthrough,
				clipTo = .AttachedParent,
			}
		}
	}
	if clay.UI()(
	{
		layout = {
			sizing = {width = clay.SizingFixed(size), height = clay.SizingFixed(size)},
			childAlignment = {x = .Center, y = .Center},
		},
		backgroundColor = theme.card,
		cornerRadius = clay.CornerRadiusAll(3 * d),
	},
	) {
		if clay.UI()({floating = label}) {
			clay.Text(
				"E",
				{fontId = FONT_ID, fontSize = FONT_SIZE, textColor = theme.text, wrapMode = .None},
			)
		}
	}
}

library_card :: proc(
	textures: ^Textures,
	ui_state: ^ui.State,
	entry: ^library.Entry,
	index: u32,
	card_width, d: f32,
	id: string = "card",
	selected: bool = false,
	pinned: bool = false,
	drop_target: bool = false,
) {
	hovered := hover(clay.ID(id, index))
	padding := 8 * d
	cover_size := card_width - padding * 2
	if clay.UI(clay.ID(id, index))(
	{
		layout = {
			layoutDirection = .TopToBottom,
			sizing = {width = clay.SizingFixed(card_width), height = clay.SizingFit()},
			padding = clay.PaddingAll(u16(padding)),
			childGap = u16(7 * d),
		},
		backgroundColor = hovered ? theme.hover : drop_target ? DROP_TARGET : selected ? theme.selected : clay.Color{},
		cornerRadius = clay.CornerRadiusAll(10 * d),
	},
	) {
		if entry.uri == library.LIKED_SONGS_URI {
			liked_cover_element(textures, cover_size, 8 * d)
		} else {
			cover_element(textures, entry.image, cover_size, 8 * d)
		}
		if pinned {
			if clay.UI(clay.ID("card_pin", index))(
			{
				layout = {
					sizing = {width = clay.SizingFixed(22 * d), height = clay.SizingFixed(22 * d)},
					childAlignment = {x = .Center, y = .Center},
				},
				floating = {
					offset = {padding + 4 * d, padding + 4 * d},
					zIndex = 2,
					attachTo = .Parent,
					attachment = {element = .LeftTop, parent = .LeftTop},
					pointerCaptureMode = .Passthrough,
					clipTo = .AttachedParent,
				},
				backgroundColor = theme.player,
				cornerRadius = clay.CornerRadiusAll(11 * d),
			},
			) {
				icon_element(textures, "pin-filled", .White, 13 * d)
			}
		}
		// Text is fitted to the card width; the grid owns clipping.
		if clay.UI()(
		{
			layout = {
				layoutDirection = .TopToBottom,
				sizing = {width = clay.SizingGrow()},
				childGap = u16(3 * d),
			},
		},
		) {
			text_width := card_width - padding * 2
			badge_width := entry.explicit ? (EXPLICIT_BADGE_SIZE + EXPLICIT_BADGE_GAP) * d : 0
			if clay.UI()(
			{
				layout = {
					sizing = {width = clay.SizingGrow()},
					childAlignment = {y = .Center},
					childGap = u16(EXPLICIT_BADGE_GAP * d),
				},
			},
			) {
				fitted_text(
					ui_state,
					entry.name,
					max(0, text_width - badge_width),
					{
						fontId = FONT_MEDIUM,
						fontSize = FONT_BODY,
						textColor = theme.text,
						wrapMode = .None,
					},
				)
				if entry.explicit {explicit_badge(ui_state, d)}
			}
			if len(entry.subtitle) > 0 {
				fitted_text(
					ui_state,
					entry.subtitle,
					text_width,
					{fontSize = FONT_CAPTION, textColor = theme.muted, wrapMode = .None},
				)
			}
		}
	}
}

sort_button :: proc(
	textures: ^Textures,
	app_state: ^State,
	active: library.Kind,
	label: bool,
	d: f32,
) {
	_ = hover(clay.ID("sort_button"))
	if clay.UI(clay.ID("sort_button"))(
	{
		layout = {
			sizing = {width = clay.SizingFit(), height = clay.SizingFixed(32 * d)},
			childGap = u16(6 * d),
			childAlignment = {y = .Center},
		},
	},
	) {
		icon_element(textures, "list-sort-descending", .Muted, 15 * d)
		if label {
			clay.Text(
				sort_name(app_state.sort[active]),
				{
					fontId = FONT_MEDIUM,
					fontSize = FONT_BODY,
					textColor = theme.muted,
					wrapMode = .None,
				},
			)
		}
	}
}

measured_text_width :: proc(ui_state: ^ui.State, text: string, size, font: u16, d: f32) -> f32 {
	if len(text) == 0 {return 0}
	if ui_state != nil {return hero_text_width(ui_state, text, size, font)}
	return f32(len(text)) * f32(size) * 0.5 * d
}

sidebar_tabs :: proc(
	textures: ^Textures,
	app_state: ^State,
	ui_state: ^ui.State,
	tabs: []library.Kind,
	labels: []string,
	active: library.Kind,
	searching: bool,
	row_width, d: f32,
) {
	gap_px := u16(8 * d)
	gap := f32(gap_px)
	chip_pad := f32(u16(14 * d)) * 2
	sort_icon_w := searching ? f32(0) : 15 * d
	sort_full_w := f32(0)
	if !searching {
		label_w := measured_text_width(
			ui_state,
			sort_name(app_state.sort[active]),
			FONT_BODY,
			FONT_MEDIUM,
			d,
		)
		sort_full_w = sort_icon_w + f32(u16(6 * d)) + label_w
	}
	if clay.UI()(
	{
		layout = {
			layoutDirection = .TopToBottom,
			sizing = {width = clay.SizingGrow()},
			childGap = gap_px,
		},
	},
	) {
		row_start := 0
		for row_start < len(tabs) {
			is_first := row_start == 0
			// The trailing SizingGrow spacer adds a second childGap before sort_button.
			limit := is_first && !searching ? max(0, row_width - sort_icon_w - 2 * gap) : row_width
			row_end := row_start
			used := f32(0)
			for row_end < len(tabs) {
				w :=
					measured_text_width(ui_state, labels[row_end], FONT_BODY, FONT_MEDIUM, d) +
					chip_pad
				next := row_end == row_start ? w : used + gap + w
				if row_end > row_start && next > limit {break}
				used = next
				row_end += 1
			}
			if clay.UI()(
			{
				layout = {
					sizing = {width = clay.SizingGrow()},
					childGap = gap_px,
					childAlignment = {y = .Center},
				},
			},
			) {
				for index in row_start ..< row_end {
					chip(labels[index], u32(index), active == tabs[index], d)
				}
				if is_first && !searching {
					if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
					show_label := used + 2 * gap + sort_full_w <= row_width
					sort_button(textures, app_state, active, show_label, d)
				}
			}
			row_start = row_end
		}
	}
}

SIDEBAR_COMPACT_MAX :: 640

// Keep 2 to 4 columns up to SIDEBAR_COMPACT_MAX, then scale smoothly on wider sidebars and full-width.
sidebar_columns :: proc(usable, d: f32) -> int {
	if usable <= (SIDEBAR_COMPACT_MAX - 36) * d {return clamp(int(usable / (140 * d)), 2, 4)}
	return max(4, int(usable / (160 * d)))
}

sidebar :: proc(
	client: ^library.Client,
	app_state: ^State,
	ui_state: ^ui.State,
	page: ^library.Page,
	tabs: []library.Kind,
	labels: []string,
	active: library.Kind,
	searching: bool,
	textures: ^Textures,
	width, grid_width, viewport_height, card_text_height, d, dt: f32,
	drop_target: int,
) -> (
	visible: Visible_Items,
) {
	if clay.UI()(
	{
		layout = {
			layoutDirection = .TopToBottom,
			sizing = {width = clay.SizingFixed(width * d), height = clay.SizingGrow()},
			padding = {left = u16(18 * d), right = u16(18 * d), top = u16(18 * d)},
			childGap = u16(18 * d),
		},
		backgroundColor = theme.sidebar,
		cornerRadius = clay.CornerRadius{topRight = 12 * d, bottomRight = 12 * d},
	},
	) {
		sidebar_tabs(
			textures,
			app_state,
			ui_state,
			tabs,
			labels,
			active,
			searching,
			(width - 36) * d,
			d,
		)
		if searching {
			status := ""
			if client.search_loading {
				status = "Searching…"
			} else if client.search_error != 0 {
				if client.search_error > 0 {
					status = fmt.tprintf(
						"Search failed (HTTP %d). Press Enter to retry.",
						client.search_error,
					)
				} else {
					status = "Search failed. Press Enter to retry."
				}
			} else if len(page.items) == 0 {
				status = "No results."
			}
			if len(status) > 0 {
				clay.Text(status, {fontSize = FONT_CAPTION, textColor = theme.muted})
			}
		}
		if clay.UI(clay.ID("library_grid"))(
		{
			layout = {
				layoutDirection = .TopToBottom,
				sizing = {width = clay.SizingGrow(), height = clay.SizingGrow()},
				childGap = 0,
			},
			clip = {horizontal = true, vertical = true, childOffset = scroll_offset()},
		},
		) {
			// Cards own their padding, so rows do not add a second outer gap.
			// Lock card_width to the destination width during transitions so card
			// text stays cached while columns smoothly settle with zero end pop.
			target_usable := max(180 * d, grid_width * d - 36 * d)
			card_width := target_usable / f32(sidebar_columns(target_usable, d))
			live_usable := max(180 * d, width * d - 36 * d)
			columns :=
				abs(grid_width - width) > 0.5 ? max(2, int(math.ceil((live_usable - 0.5) / card_width))) : sidebar_columns(live_usable, d)
			row_height := card_row_height(card_width, card_text_height, d)
			visible = scroll_items(
				"library_grid",
				len(page.items),
				columns,
				row_height,
				viewport_height,
			)
			list_spacer(visible.before)
			for index := visible.first; index < visible.last; index += columns {
				if clay.UI()({layout = {sizing = {height = clay.SizingFixed(row_height)}}}) {
					for column in 0 ..< columns {
						next := index + column
						if next >= len(page.items) {break}
						library_card(
							textures,
							ui_state,
							&page.items[next],
							u32(next),
							card_width,
							d,
							selected = !client.release_feed.open &&
							card_selected(&page.items[next], &client.detail),
							pinned = state_is_pinned(app_state, page.items[next].uri),
							drop_target = next == drop_target,
						)
					}
				}
			}
			list_spacer(visible.after)
			scroll_fades(
				"library_grid",
				textures,
				textures.fade_top,
				textures.fade_bottom,
				&textures.fade_top_alpha,
				&textures.fade_bottom_alpha,
				0,
				(width - 36) * d,
				dt,
				d,
			)
		}
	}
	return
}

SPINNER_STEP_MS :: 80

// The spinner changes every step, so it asks for one frame per step
// instead of redrawing at the display rate.
loading_spinner :: proc(fx: ^Button_Fx_Ctx, d: f32) {
	ticks := sdl.GetTicks()
	next := (ticks / SPINNER_STEP_MS + 1) * SPINNER_STEP_MS * 1_000_000
	fx.next_frame = fx.next_frame == 0 ? next : min(fx.next_frame, next)
	if clay.UI()(
	{
		layout = {
			sizing = {width = clay.SizingGrow(), height = clay.SizingGrow()},
			childAlignment = {x = .Center, y = .Center},
		},
	},
	) {
		if clay.UI(clay.ID("detail_spinner"))(
		{
			layout = {
				sizing = {width = clay.SizingFixed(24 * d), height = clay.SizingFixed(24 * d)},
			},
		},
		) {
			phase := int((ticks / SPINNER_STEP_MS) % 8)
			for offset, index in ([8]clay.Vector2{{0, -1}, {0.707, -0.707}, {1, 0}, {0.707, 0.707}, {0, 1}, {-0.707, 0.707}, {-1, 0}, {-0.707, -0.707}}) {
				color := theme.muted
				color.a = 48 + f32((index - phase + 8) % 8) * (207.0 / 7)
				clay.UI()(
				{
					layout = {
						sizing = {
							width = clay.SizingFixed(4 * d),
							height = clay.SizingFixed(4 * d),
						},
					},
					backgroundColor = color,
					cornerRadius = clay.CornerRadiusAll(2 * d),
					floating = {
						offset = offset * (9 * d),
						attachTo = .Parent,
						attachment = {element = .CenterCenter, parent = .CenterCenter},
						pointerCaptureMode = .Passthrough,
						clipTo = .AttachedParent,
					},
				},
				)
			}
		}
	}
}

// Row text budget where the track table switches from flowing rows to
// header-aligned columns.
ROW_COLUMN_BREAK :: 600

// One track row's geometry, shared by rows, skeletons, the header labels
// and the scroll strides so the columns never drift apart.
ROW_HEIGHT :: 38
ROW_PAD_LEFT :: 12
ROW_PAD_RIGHT :: 92
ROW_NUM_WIDTH :: 24
ROW_DUR_WIDTH :: 56
ROW_GAP :: 18

Track_Row_Layout :: struct {
	num_width:   f32,
	row_text:    f32,
	title_max:   f32,
	title_box:   f32,
	album_width: f32,
	date_width:  f32,
	gap:         f32,
	columns:     bool,
}

// Width of the right-aligned track number column in scaled pixels, sized to
// the list's widest row index so 3+ digit numbers never overflow into Title.
track_num_width :: proc(count: int, ui_state: ^ui.State, d: f32) -> f32 {
	digits := 2
	for n := count; n >= 100; n /= 10 {digits += 1}
	min_width := f32(ROW_NUM_WIDTH + (digits - 2) * 8) * d
	eights := "88888888"
	return max(
		min_width,
		math.ceil(
			hero_text_width(ui_state, eights[:min(digits, len(eights))], FONT_BODY, FONT_NUMERIC),
		),
	)
}

// One track row: number, hover play icon, or playing bars, pre-shortened title,
// linked artists and duration. Shared by track tables and Popular.
track_list_row :: proc(
	row: ^library.Track_Row,
	index: int,
	slot: u32,
	view: View,
	textures: ^Textures,
	ui_state: ^ui.State,
	row_layout: Track_Row_Layout,
	d: f32,
) {
	// Each line is pre-shortened to its box: clay clips pixels but
	// never draws an ellipsis itself. With no fonts (layout tests)
	// everything below is the identity.
	title_box := row_layout.title_box
	badge_width := row.explicit ? (EXPLICIT_BADGE_SIZE + EXPLICIT_BADGE_GAP) * d : 0
	if !row_layout.columns {
		title_box = min(
			hero_text_width(ui_state, row.name, FONT_SUBHEAD, FONT_MEDIUM) + badge_width,
			row_layout.title_max,
		)
	}
	title_text := hero_fit_text(
		ui_state,
		row.name,
		max(0, title_box - badge_width),
		FONT_SUBHEAD,
		FONT_MEDIUM,
		context.temp_allocator,
	)
	// Boundary-fitted segments: whole artists that fit, then an
	// ellipsis. A first artist that alone overflows truncates with
	// one like before. Sources that omit URIs render plain text.
	count: string
	count_width: f32
	if row.play_count > 0 && row_layout.row_text >= 380 * d {
		count = count_text(row.play_count)
		count_width = max(100 * d, hero_text_width(ui_state, count, FONT_BODY, FONT_NUMERIC))
	}
	extra := row_layout.album_width + row_layout.date_width + count_width
	for width in ([3]f32{row_layout.album_width, row_layout.date_width, count_width}) {
		if width > 0 {extra += ROW_GAP * d}
	}
	artist_box := max(0, row_layout.row_text - title_box - extra)
	row_id := clay.ID("track_row", u32(index))
	highlighted := hover(row_id) || menu_targets(view.menu, row_id, row.uri)
	if clay.UI(row_id)(
	{
		layout = {
			sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(ROW_HEIGHT * d)},
			padding = {left = u16(ROW_PAD_LEFT * d), right = u16(ROW_PAD_RIGHT * d)},
			childAlignment = {y = .Center},
			childGap = u16(ROW_GAP * d),
		},
		backgroundColor = highlighted ? theme.hover : clay.Color{},
		cornerRadius = clay.CornerRadiusAll(4 * d),
	},
	) {
		current := view.current_uri != "" && row.uri == view.current_uri && view.button != "play"
		if current {
			playing_bars(view.playing, row_layout.num_width, d)
		} else if clay.UI()(
		{
			layout = {
				sizing = {width = clay.SizingFixed(row_layout.num_width)},
				childAlignment = {x = .Right, y = .Center},
			},
		},
		) {
			if highlighted {
				icon_element(textures, "play-filled", .White, 12 * d)
			} else {
				clay.Text(
					fmt.tprintf("%d", index + 1),
					{
						fontId = FONT_NUMERIC,
						fontSize = FONT_BODY,
						textColor = theme.muted,
						wrapMode = .None,
					},
				)
			}
		}
		// Wide rows share the header's title width. Narrow rows hug the text.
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
					textColor = current ? theme.green : theme.text,
					wrapMode = .None,
				},
			)
			if row.explicit {explicit_badge(ui_state, d)}
		}
		if clay.UI()(
		{layout = {sizing = {width = clay.SizingGrow()}, childAlignment = {y = .Center}}},
		) {
			artist_links_row(
				ui_state,
				row.artist_links,
				artist_box,
				"artist_link",
				artist_link_id(slot, 0),
			)
		}
		for width, i in ([2]f32{row_layout.album_width, row_layout.date_width}) {
			if width <= 0 {continue}
			id := i == 0 ? "track_album" : "track_added"
			if clay.UI(clay.ID(id, u32(index)))(
			{layout = {sizing = {width = clay.SizingFixed(width)}}},
			) {
				if i == 0 {
					name := hero_fit_text(
						ui_state,
						row.album,
						max(0, width - 24 * d),
						FONT_BODY,
						FONT_REGULAR,
						context.temp_allocator,
					)
					metadata_link(
						"album_link",
						u32(index),
						name,
						row.album_uri != "",
						{fontSize = FONT_BODY, textColor = theme.muted, wrapMode = .None},
					)
				} else {
					fitted_text(
						ui_state,
						added_at_text(row.added_at),
						width,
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
		if count_width > 0 {
			if clay.UI()(
			{
				layout = {
					sizing = {width = clay.SizingFixed(count_width)},
					childAlignment = {x = .Right},
				},
			},
			) {
				clay.Text(
					count,
					{
						fontId = FONT_NUMERIC,
						fontSize = FONT_BODY,
						textColor = theme.muted,
						wrapMode = .None,
					},
				)
			}
		}
		if clay.UI()(
		{
			layout = {
				sizing = {width = clay.SizingFixed(ROW_DUR_WIDTH * d)},
				childAlignment = {x = .Right, y = .Center},
			},
			floating = {
				offset = {-24 * d, 0},
				zIndex = 1,
				attachment = {element = .RightCenter, parent = .RightCenter},
				pointerCaptureMode = .Passthrough,
				attachTo = .Parent,
				clipTo = .AttachedParent,
			},
		},
		) {
			clay.Text(
				duration_text_alloc(row.duration_ms),
				{fontId = FONT_NUMERIC, fontSize = FONT_BODY, textColor = theme.muted},
			)
		}
	}
}

added_at_text :: proc(milliseconds: i64) -> string {
	if milliseconds <= 0 {return ""}
	at := time.unix(milliseconds / 1000, milliseconds % 1000 * 1_000_000)
	year, month, day := time.date(at)
	name, _ := fmt.enum_value_to_string(month)
	return fmt.tprintf("%s %d, %d", name[:3], day, year)
}

// Track-row column budgets shared by the header, rows and skeletons.
track_row_boxes :: proc(
	available_width: f32,
	row_count: int,
	ui_state: ^ui.State,
	d: f32,
	playlist := false,
) -> (
	row_layout: Track_Row_Layout,
) {
	row_layout.num_width = track_num_width(row_count, ui_state, d)
	row_layout.row_text = max(
		0,
		available_width - (SCROLLBAR_OUTSET + 158) * d - row_layout.num_width,
	)
	row_layout.columns = row_layout.row_text >= ROW_COLUMN_BREAK * d
	row_layout.title_max = row_layout.row_text * 0.6
	title_fraction: f32 = 0.5
	if playlist {
		if row_layout.row_text >= 700 * d {
			row_layout.album_width = row_layout.row_text * 0.26
			title_fraction = 0.35
		}
		if row_layout.row_text >= 1000 * d {row_layout.date_width = 140 * d}
	}
	row_layout.title_box =
		max(0, available_width - (SCROLLBAR_OUTSET + 134) * d - row_layout.num_width) *
		title_fraction
	row_layout.gap = f32(u16(2 * d))
	return
}

// One virtualized run of track rows into the shared scroll container.
// Skeletons cover the not-yet-loaded tail when the total outruns the rows.
track_row_list :: proc(
	detail: ^library.Detail,
	view: View,
	textures: ^Textures,
	ui_state: ^ui.State,
	visible: Visible_Items,
	row_layout: Track_Row_Layout,
	d: f32,
) {
	list_spacer(visible.before - row_layout.gap)
	for index in visible.first ..< visible.last {
		slot, loaded, ok := library.detail_visual_slot(detail^, index)
		if !ok {continue}
		if !loaded {
			track_skeleton(index, row_layout.num_width, d)
			continue
		}
		row := &detail.rows[slot]
		track_list_row(
			row,
			index,
			u32(index - visible.first),
			view,
			textures,
			ui_state,
			row_layout,
			d,
		)
	}
	list_spacer(visible.after - row_layout.gap)
}

track_table :: proc(
	detail: ^library.Detail,
	view: View,
	textures: ^Textures,
	available_width, viewport_height, dt, d: f32,
	ui_state: ^ui.State,
) -> (
	visible: Visible_Items,
) {
	visual_count := library.detail_visual_count(detail^)
	row_layout := track_row_boxes(
		available_width,
		visual_count,
		ui_state,
		d,
		detail.source == .Playlist || detail.source == .Liked,
	)
	if clay.UI()(
	{
		layout = {
			layoutDirection = .TopToBottom,
			sizing = {width = clay.SizingGrow(), height = clay.SizingGrow()},
			childGap = u16(2 * d),
		},
	},
	) {
		// Keep the shared column header outside the scrolling track list.
		if clay.UI(clay.ID("track_header"))(
		{
			layout = {
				sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(36 * d)},
				padding = {left = u16(ROW_PAD_LEFT * d), right = u16(ROW_PAD_RIGHT * d)},
				childAlignment = {y = .Center},
				childGap = u16(ROW_GAP * d),
			},
		},
		) {
			if clay.UI()(
			{
				layout = {
					sizing = {width = clay.SizingFixed(row_layout.num_width)},
					childAlignment = {x = .Right},
				},
			},
			) {
				clay.Text(
					"#",
					{fontId = FONT_MEDIUM, fontSize = FONT_CAPTION, textColor = theme.muted},
				)
			}
			if clay.UI()({layout = {sizing = {width = clay.SizingFixed(row_layout.title_box)}}}) {
				clay.Text(
					"Title",
					{fontId = FONT_MEDIUM, fontSize = FONT_CAPTION, textColor = theme.muted},
				)
			}
			if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {
				clay.Text(
					"Artist",
					{fontId = FONT_MEDIUM, fontSize = FONT_CAPTION, textColor = theme.muted},
				)
			}
			for width, i in ([2]f32{row_layout.album_width, row_layout.date_width}) {
				if width <= 0 {continue}
				id := i == 0 ? "album_header" : "added_header"
				if clay.UI(clay.ID(id))({layout = {sizing = {width = clay.SizingFixed(width)}}}) {
					clay.Text(
						i == 0 ? "Album" : "Date added",
						{fontId = FONT_MEDIUM, fontSize = FONT_CAPTION, textColor = theme.muted},
					)
				}
			}
			if detail.source == .Album && row_layout.row_text >= 380 * d {
				if clay.UI()(
				{
					layout = {
						sizing = {width = clay.SizingFixed(100 * d)},
						childAlignment = {x = .Right},
					},
				},
				) {
					clay.Text(
						"Plays",
						{fontId = FONT_MEDIUM, fontSize = FONT_CAPTION, textColor = theme.muted},
					)
				}
			}
			if clay.UI()(
			{
				layout = {
					sizing = {width = clay.SizingFixed(ROW_DUR_WIDTH * d)},
					childAlignment = {x = .Right, y = .Center},
				},
				floating = {
					offset = {-24 * d, 0},
					zIndex = 1,
					attachment = {element = .RightCenter, parent = .RightCenter},
					pointerCaptureMode = .Passthrough,
					attachTo = .Parent,
					clipTo = .AttachedParent,
				},
			},
			) {
				icon_element(textures, "clock", .Muted, 15 * d)
			}
		}
		if clay.UI(clay.ID("detail_rows"))(
		{
			layout = {
				layoutDirection = .TopToBottom,
				sizing = {width = clay.SizingGrow(), height = clay.SizingGrow()},
				childGap = u16(2 * d),
			},
			clip = {horizontal = true, vertical = true, childOffset = scroll_offset()},
		},
		) {
			visible = scroll_items(
				"detail_rows",
				visual_count,
				1,
				ROW_HEIGHT * d + row_layout.gap,
				viewport_height,
			)
			track_row_list(detail, view, textures, ui_state, visible, row_layout, d)
			scroll_fades(
				"detail_rows",
				textures,
				textures.fade_detail_top,
				textures.fade_detail_bottom,
				&textures.fade_detail_top_alpha,
				&textures.fade_detail_bottom_alpha,
				0,
				available_width - SCROLLBAR_OUTSET * d,
				dt,
				d,
			)
		}
	}
	return
}

artist_page :: proc(
	detail: ^library.Detail,
	view: View,
	textures: ^Textures,
	available_width, viewport_height, card_text_height, dt, d: f32,
	ui_state: ^ui.State,
	visible: ^Frame_Visible,
) {
	if clay.UI(clay.ID("detail_rows"))(
	{
		layout = {
			layoutDirection = .TopToBottom,
			sizing = {width = clay.SizingGrow(), height = clay.SizingGrow()},
			padding = {left = u16(20 * d), right = u16(20 * d)},
			childGap = u16(8 * d),
		},
		clip = {horizontal = true, vertical = true, childOffset = scroll_offset()},
	},
	) {
		usable := max(280 * d, available_width - (40 + SCROLLBAR_OUTSET) * d)
		columns := max(2, int(usable / (168 * d)))
		card_width := usable / f32(columns)
		row_height := card_row_height(card_width, card_text_height, d)
		row_gap := f32(u16(8 * d))
		leading: f32
		// Popular keeps the track table's tighter row gap inside its own
		// wrapper, so the container gap never enters the row stride.
		if len(detail.rows) > 0 {
			if clay.UI()(
			{
				layout = {
					layoutDirection = .TopToBottom,
					sizing = {width = clay.SizingGrow()},
					childGap = u16(2 * d),
				},
			},
			) {
				if clay.UI(clay.ID("popular_title"))({}) {
					clay.Text(
						"Popular",
						{fontId = FONT_SEMIBOLD, fontSize = FONT_SECTION, textColor = theme.text},
					)
				}
				row_layout := track_row_boxes(available_width, len(detail.rows), ui_state, d)
				popular_height := clay.GetElementData(clay.ID("popular_title")).boundingBox.height
				popular_leading := leading + popular_height + row_layout.gap
				visible.tracks = scroll_items(
					"detail_rows",
					len(detail.rows),
					1,
					ROW_HEIGHT * d + row_layout.gap,
					viewport_height,
					popular_leading,
				)
				track_row_list(detail, view, textures, ui_state, visible.tracks, row_layout, d)
				leading +=
					popular_height +
					row_layout.gap +
					f32(len(detail.rows)) * ROW_HEIGHT * d +
					f32(max(len(detail.rows) - 1, 0)) * row_layout.gap +
					row_gap
			}
		}
		leading = release_section(
			&detail.albums,
			"Albums",
			"albums_title",
			RELEASE_CARD_IDS[.Album],
			textures,
			ui_state,
			columns,
			card_width,
			row_height,
			row_gap,
			usable,
			viewport_height,
			leading,
			dt,
			d,
			&visible.releases,
		)
		leading = release_section(
			&detail.singles,
			"Singles and EPs",
			"singles_title",
			RELEASE_CARD_IDS[.Single],
			textures,
			ui_state,
			columns,
			card_width,
			row_height,
			row_gap,
			usable,
			viewport_height,
			leading,
			dt,
			d,
			&visible.singles,
		)
		leading = release_section(
			&detail.compilations,
			"Compilations",
			"compilations_title",
			RELEASE_CARD_IDS[.Compilation],
			textures,
			ui_state,
			columns,
			card_width,
			row_height,
			row_gap,
			usable,
			viewport_height,
			leading,
			dt,
			d,
			&visible.compilations,
		)
		scroll_fades(
			"detail_rows",
			textures,
			textures.fade_detail_top,
			textures.fade_detail_bottom,
			&textures.fade_detail_top_alpha,
			&textures.fade_detail_bottom_alpha,
			20 * d,
			usable,
			dt,
			d,
		)
	}
}

// One artist section: a title plus its virtualized card grid. Sections show
// while they hold cards, report a total, or keep paging; a group still on
// its first fetch renders one skeleton row so the title never sits alone.
// Returns the content height above the next section's first row, so each
// grid virtualizes against its own offset inside the shared container.
release_section :: proc(
	group: ^library.Release_Group,
	title, title_id, card_id: string,
	textures: ^Textures,
	ui_state: ^ui.State,
	columns: int,
	card_width, row_height, row_gap, usable, viewport_height, leading, dt, d: f32,
	visible: ^Visible_Items,
) -> (
	next_leading: f32,
) {
	next_leading = leading
	if len(group.items) == 0 && group.total == 0 && !group.has_more && group.error == 0 {return}
	if clay.UI(clay.ID(title_id))({layout = {layoutDirection = .TopToBottom}}) {
		clay.Text(title, {fontId = FONT_SEMIBOLD, fontSize = FONT_SECTION, textColor = theme.text})
		if group.error != 0 {
			clay.Text(
				page_error_text(group.error),
				{fontSize = FONT_BODY, textColor = theme.muted},
			)
		}
	}
	// Title heights come from the previous frame, like the old discography
	// heading did; the window settles after one layout.
	title_height := clay.GetElementData(clay.ID(title_id)).boundingBox.height
	next_leading += title_height + row_gap
	count := detail_item_count(len(group.items), group.total, group.has_more)
	if count == 0 && group.has_more {count = columns}
	visible^ = scroll_items(
		"detail_rows",
		count,
		columns,
		row_height + row_gap,
		viewport_height,
		next_leading,
	)
	list_spacer(visible.before - row_gap)
	for index := visible.first; index < visible.last; index += columns {
		if clay.UI()(
		{layout = {sizing = {height = clay.SizingFixed(row_height)}, childGap = u16(0)}},
		) {
			for column in 0 ..< columns {
				next := index + column
				if next >= count {break}
				if next < len(group.items) {
					library_card(
						textures,
						ui_state,
						&group.items[next],
						u32(next),
						card_width,
						d,
						card_id,
					)
				} else {
					release_skeleton(card_width, row_height, d)
				}
			}
		}
	}
	list_spacer(visible.after - row_gap)
	rows := count == 0 ? 0 : (count + columns - 1) / columns
	next_leading += f32(rows) * row_height + f32(max(rows - 1, 0)) * row_gap + row_gap
	return
}

// Shared single-line titles shrink before text is shortened.
HERO_TITLE_SIZES := [?]u16{96, 80, 64, 54, 44, 36, 30}
HERO_TITLE_FONT :: 2

hero_text_width :: proc(state: ^ui.State, text: string, size, font: u16) -> f32 {
	// Layout tests run without fonts; text keeps its full length there.
	if state == nil || len(text) == 0 {return 0}
	config := clay.TextElementConfig {
		fontId   = font,
		fontSize = size,
	}
	slice := clay.StringSlice {
		length = i32(len(text)),
		chars  = raw_data(text),
	}
	return measure_text(slice, &config, state).width
}

hero_max_title_size :: proc(viewport_height, d: f32) -> u16 {
	return u16(clamp(54 + max(0, viewport_height / d - 900) * 0.08, 54, 96))
}

hero_title_style :: proc(size: u16) -> clay.TextElementConfig {
	return {
		fontId = HERO_TITLE_FONT,
		fontSize = size,
		textColor = theme.text,
		wrapMode = .None,
		userData = &LABEL_INK_X,
	}
}

// Both cover and banner headers use the same font, fitting, and wrapping rules.
hero_title :: proc(
	state: ^ui.State,
	name: string,
	width: f32,
	max_size: u16,
	cache: ^Hero_Cache = nil,
) -> (
	string,
	clay.TextElementConfig,
) {
	if cache != nil &&
	   cache.title_valid &&
	   cache.title_name == name &&
	   cache.title_width == width &&
	   cache.title_max_size == max_size {
		return cache.title_text, hero_title_style(cache.title_size)
	}
	text, style := hero_title_uncached(state, name, width, max_size)
	if cache != nil {
		replace_string(&cache.title_name, name)
		cache.title_width = width
		cache.title_max_size = max_size
		replace_string(&cache.title_text, text)
		cache.title_size = style.fontSize
		cache.title_valid = true
		return cache.title_text, style
	}
	return text, style
}

hero_title_uncached :: proc(
	state: ^ui.State,
	name: string,
	width: f32,
	max_size: u16,
) -> (
	string,
	clay.TextElementConfig,
) {
	size := max_size
	if state != nil && name != "" {
		size = HERO_TITLE_SIZES[len(HERO_TITLE_SIZES) - 1]
		for candidate in HERO_TITLE_SIZES {
			if candidate <= max_size &&
			   hero_text_width(state, name, candidate, HERO_TITLE_FONT) <= width {
				size = candidate
				break
			}
		}
	}
	return hero_fit_text(
		state,
		name,
		width,
		size,
		HERO_TITLE_FONT,
		context.temp_allocator,
	), hero_title_style(size)
}

// Shortens one line at a grapheme boundary. Returns borrowed text when it fits,
// otherwise a copy from the supplied allocator.
hero_fit_text :: proc(
	state: ^ui.State,
	text: string,
	width: f32,
	size, font: u16,
	allocator := context.allocator,
) -> string {
	if state == nil || len(text) == 0 {return text}
	return ui.fit_text(state, text, width, f32(size) * ui.scale(state), font, allocator)
}

// Compound Clay index for one artist segment: the row slot owns the high
// bits, the artist offset the low six. main.odin hits the same IDs.
artist_link_id :: proc(slot: u32, ai: int) -> u32 {
	return slot * 64 + u32(ai)
}

// Artist and album links hug the fitted text, not the whole column.
// Missing URIs remain plain text. The caller owns truncation.
metadata_link :: proc(
	id: string,
	index: u32,
	name: string,
	linked: bool,
	style: clay.TextElementConfig,
) {
	config := style
	if linked && hover(clay.ID(id, index)) {config.textColor = theme.text}
	if !linked {
		clay.Text(name, config)
		return
	}
	if clay.UI(clay.ID(id, index))({layout = {sizing = {width = clay.SizingFit()}}}) {
		clay.Text(name, config)
	}
}

// Whole artist links that fit the box, then an ellipsis. A lone overlong
// first artist is shortened to fit.
artist_links_row :: proc(
	ui_state: ^ui.State,
	links: []library.Artist_Link,
	box: f32,
	id: string,
	base: u32,
	emphasized: bool = false,
	size: u16 = FONT_BODY,
) {
	style := clay.TextElementConfig {
		fontId    = emphasized ? FONT_MEDIUM : 0,
		fontSize  = size,
		textColor = emphasized ? theme.text : theme.muted,
		wrapMode  = .None,
	}
	comma_w: f32
	if len(links) > 1 {comma_w = hero_text_width(ui_state, ", ", size, style.fontId)}
	used := f32(0)
	for ai in 0 ..< min(len(links), 64) {
		link := links[ai]
		linked := len(link.uri) > 0
		separator := ai + 1 < len(links) ? ", " : ""
		need := hero_text_width(ui_state, link.name, size, style.fontId)
		if separator != "" {need += comma_w}
		if used + need > box {
			if ai == 0 {
				fit := hero_fit_text(
					ui_state,
					link.name,
					box,
					size,
					style.fontId,
					context.temp_allocator,
				)
				metadata_link(id, base + u32(ai), fit, linked, style)
			} else {
				clay.Text("…", style)
			}
			return
		}
		metadata_link(id, base + u32(ai), link.name, linked, style)
		if separator != "" {
			clay.Text(separator, style)
		}
		used += need
	}
}

fitted_text :: proc(state: ^ui.State, text: string, width: f32, style: clay.TextElementConfig) {
	clay.Text(
		hero_fit_text(state, text, width, style.fontSize, style.fontId, context.temp_allocator),
		style,
	)
}

detail_play_enabled :: proc(client: ^library.Client) -> bool {
	return !client.release_feed.open && detail_rows_ready(client)
}

detail_rows_ready :: proc(client: ^library.Client) -> bool {
	return(
		client.detail.ready &&
		client.detail.rows_error == 0 &&
		(client.detail.live_session ||
				slice.any_of_proc(client.detail.rows[:], library.row_loaded)) \
	)
}

count_text :: proc(value: i64) -> string {
	buffer: [20]u8
	digits := fmt.bprintf(buffer[:], "%d", max(0, value))
	out := make([]u8, len(digits) + (len(digits) - 1) / 3, context.temp_allocator)
	at := 0
	for ch, i in transmute([]u8)digits {
		if i > 0 && (len(digits) - i) % 3 == 0 {out[at] = ','; at += 1}
		out[at] = ch
		at += 1
	}
	return string(out)
}

// About 5 µs for a 5,000-row playlist, so it runs every frame.
hero_metadata :: proc(detail: ^library.Detail) -> (metadata, summary: string) {
	count_label := detail.source == .Artist ? "releases" : "songs"
	if detail.total == 1 {count_label = detail.source == .Artist ? "release" : "song"}
	if detail.source == .Artist && detail.monthly_listeners > 0 {
		summary = fmt.tprintf("%s monthly listeners", count_text(detail.monthly_listeners))
	} else if detail.source == .Playlist && detail.rows_error != 0 {
		summary = "tracks unavailable"
	} else {
		summary = fmt.tprintf("%s %s", count_text(i64(detail.total)), count_label)
	}
	// Linked album artists render separately. At most three parts share this line.
	parts := [3]string {
		len(detail.artist_links) == 0 ? detail.subtitle : "",
		detail.release_date != "" ? detail.release_date : detail.year,
		detail.source == .Artist ? summary : "",
	}
	used := 0
	for part in parts {
		if part != "" {parts[used] = part; used += 1}
	}
	metadata = strings.join(parts[:used], "  •  ", context.temp_allocator)
	if detail.source == .Artist {return metadata, ""}
	// A loaded page is not a collection total. Do not fetch extra pages here.
	visible_total := library.detail_visual_count(detail^)
	if detail.has_more ||
	   detail.rows_error != 0 ||
	   visible_total == 0 ||
	   len(detail.pages) == 0 && len(detail.rows) != detail.total {return}
	duration_ms: i64
	for row in detail.rows {
		if !library.row_loaded(row) {continue}
		if row.duration_ms <= 0 || i64(row.duration_ms) > max(i64) - duration_ms {return}
		duration_ms += i64(row.duration_ms)
	}
	seconds := duration_ms / 1000
	minutes := seconds / 60
	if minutes >= 60 {
		return metadata, fmt.tprintf("%s, %d hr %d min", summary, minutes / 60, minutes % 60)
	}
	if minutes > 0 {
		return metadata, fmt.tprintf("%s, %d min %d sec", summary, minutes, seconds % 60)
	}
	return metadata, fmt.tprintf("%s, %d sec", summary, seconds)
}

// Dedicated banners fill a bounded header; SDL crops without stretching.
hero_banner :: proc(
	detail: ^library.Detail,
	textures: ^Textures,
	ui_state: ^ui.State,
	width, viewport_height, d: f32,
	cache: ^Hero_Cache = nil,
) -> bool {
	// Metadata selects the layout; texture arrival only fills the artwork.
	if detail.banner == "" {return false}
	available := max(0, width - SCROLLBAR_OUTSET * d)
	// Stable height: 35% in small windows, up to 40% in larger ones.
	height := min(
		viewport_height * 0.40,
		viewport_height * 0.35 + max(0, viewport_height - 900 * d) * 0.15,
	)
	title_width := max(0, available - 48 * d)
	title, title_style := hero_title(
		ui_state,
		detail.name,
		title_width,
		hero_max_title_size(viewport_height, d),
		cache,
	)
	metadata, summary := hero_metadata(detail)
	if metadata == "" {
		metadata = summary
	} else if summary != "" {
		metadata = fmt.tprintf("%s  •  %s", metadata, summary)
	}
	if clay.UI(clay.ID("hero_banner"))(
	{layout = {sizing = {width = clay.SizingFixed(available), height = clay.SizingFixed(height)}}},
	) {
		clay.UI(clay.ID("hero_banner_image"))(
		{
			layout = {
				sizing = {width = clay.SizingFixed(available), height = clay.SizingFixed(height)},
			},
			image = {imageData = rawptr(uintptr(cover_key(detail.banner)))},
		},
		)
		fade_height := min(height, max(320 * d, f32(title_style.fontSize) * 4 * d))
		fade_image(
			textures,
			textures.hero_fade,
			1,
			0,
			available,
			fade_height,
			height - fade_height,
		)
		if clay.UI(clay.ID("hero_caption"))(
		{
			layout = {
				layoutDirection = .TopToBottom,
				sizing = {width = clay.SizingFixed(title_width)},
				childGap = u16(8 * d),
			},
			floating = {
				offset = {24 * d, -24 * d},
				zIndex = 2,
				attachTo = .Parent,
				attachment = {element = .LeftBottom, parent = .LeftBottom},
				pointerCaptureMode = .Passthrough,
			},
		},
		) {
			clay.Text(
				detail.label,
				{fontId = FONT_SEMIBOLD, fontSize = FONT_BODY, textColor = theme.text},
			)
			clay.Text(title, title_style)
			// Reserve one metadata line for every banner, including loading states.
			if clay.UI()({layout = {sizing = {height = clay.SizingFixed(20 * d)}}}) {
				fitted_text(
					ui_state,
					metadata,
					title_width,
					{fontSize = FONT_BODY, textColor = theme.text, wrapMode = .None},
				)
			}
		}
	}
	return true
}

detail_hero :: proc(
	detail: ^library.Detail,
	view: View,
	textures: ^Textures,
	ui_state: ^ui.State,
	available_width, viewport_height, d: f32,
	cache: ^Hero_Cache = nil,
) {
	// Spotify-style hero: substantial artwork and a strong, bold title.
	if hero_banner(detail, textures, ui_state, available_width, viewport_height, d, cache) {return}
	hero_cover := clamp(available_width * 0.28, 180 * d, 280 * d)
	// Keep a density unit of slack at the text boundary.
	title_width := max(0, available_width - hero_cover - (SCROLLBAR_OUTSET + 72) * d - d)
	title, title_style := hero_title(
		ui_state,
		detail.name,
		title_width,
		hero_max_title_size(viewport_height, d),
		cache,
	)
	if clay.UI()(
	{
		layout = {
			sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(hero_cover + 48 * d)},
			padding = clay.PaddingAll(u16(24 * d)),
			childGap = u16(24 * d),
			childAlignment = {y = .Center},
		},
	},
	) {
		cover := detail.image
		if textures.by_key[cover_key(cover)] == nil && len(detail.image_preview) > 0 {
			cover = detail.image_preview
		}
		if clay.UI()(
		{
			layout = {
				sizing = {
					width = clay.SizingFixed(hero_cover),
					height = clay.SizingFixed(hero_cover),
				},
			},
		},
		) {
			if detail.source == .Liked {
				liked_cover_element(textures, hero_cover, 10 * d)
			} else {
				cover_element(textures, cover, hero_cover, 10 * d)
			}
		}
		if clay.UI()(
		{
			layout = {
				layoutDirection = .TopToBottom,
				sizing = {width = clay.SizingGrow(), height = clay.SizingGrow()},
				childGap = u16(8 * d),
				childAlignment = {y = .Center},
			},
		},
		) {
			if detail.live_session {
				if clay.UI(clay.ID("dj_hero_label"))(
				{
					layout = {
						sizing = {width = clay.SizingFit()},
						childGap = u16(7 * d),
						childAlignment = {y = .Center},
					},
				},
				) {
					dot_live := view.dj_starting || (view.dj_active && view.playing)
					if clay.UI()(
					{
						layout = {
							sizing = {
								width = clay.SizingFixed(8 * d),
								height = clay.SizingFixed(8 * d),
							},
						},
						backgroundColor = dot_live ? theme.green : view.dj_active ? theme.muted : theme.card,
						cornerRadius = clay.CornerRadiusAll(4 * d),
					},
					) {}
					clay.Text(
						"Live DJ session",
						{
							fontId = FONT_SEMIBOLD,
							fontSize = FONT_BODY,
							textColor = theme.text,
							wrapMode = .None,
						},
					)
				}
			} else {
				clay.Text(
					detail.label,
					{fontId = FONT_SEMIBOLD, fontSize = FONT_BODY, textColor = theme.text},
				)
			}
			clay.Text(title, title_style)
			metadata, summary := "", ""
			if detail.live_session {
				metadata = dj_hero_status(detail, view)
			} else {
				metadata, summary = hero_metadata(detail)
			}
			if len(detail.artist_links) > 0 {
				tail := metadata == "" ? "" : fmt.tprintf("  •  %s", metadata)
				tail_width := hero_text_width(ui_state, tail, FONT_BODY, FONT_REGULAR)
				if clay.UI()(
				{
					layout = {
						sizing = {width = clay.SizingGrow()},
						childAlignment = {y = .Center},
					},
					clip = {horizontal = true},
				},
				) {
					artist_links_row(
						ui_state,
						detail.artist_links,
						max(0, title_width - tail_width),
						"hero_artist_link",
						0,
						emphasized = true,
					)
					clay.Text(
						tail,
						{fontSize = FONT_BODY, textColor = theme.muted, wrapMode = .None},
					)
				}
			} else if metadata != "" {
				fitted_text(
					ui_state,
					metadata,
					title_width,
					{fontSize = FONT_BODY, textColor = theme.muted},
				)
			}
			if summary != "" {
				fitted_text(
					ui_state,
					summary,
					title_width,
					{fontSize = FONT_BODY, textColor = theme.muted},
				)
			}
		}
	}
}

http_error_text :: proc(status: int) -> string {
	if status > 0 {
		return fmt.tprintf("Spotify returned HTTP %d. Please try again.", status)
	}
	return "Could not reach Spotify. Please try again."
}

page_error_text :: proc(status: int) -> string {
	if status == 429 {return "Spotify is limiting requests. Please try again later."}
	return http_error_text(status)
}

detail_error_notice :: proc(client: ^library.Client, d: f32) {
	message :=
		client.detail.source == .Radio ? "Couldn't load radio. Check that local playback is set up and try again." : page_error_text(client.detail_error)
	clay.Text(message, {fontSize = FONT_BODY, textColor = theme.muted})
	if client.state == .Ready && time.since(client.page_at) >= 0 {
		sign_in_button("detail_retry", "Try Again", d)
	}
}

detail_page :: proc(
	view: View,
	client: ^library.Client,
	textures: ^Textures,
	fx: ^Button_Fx_Ctx,
	available_width, viewport_height, card_text_height, dt, d: f32,
	ui_state: ^ui.State,
	visible: ^Frame_Visible,
	hero_cache: ^Hero_Cache = nil,
) -> (
	has_scroll: bool,
) {
	if client.release_feed.open {
		release_feed_page(
			client,
			view.release_filter,
			textures,
			fx,
			available_width,
			viewport_height,
			dt,
			d,
			ui_state,
			&visible.feed,
		)
		return true
	}
	detail := &client.detail
	if clay.UI()(
	{
		layout = {
			layoutDirection = .TopToBottom,
			sizing = {width = clay.SizingFixed(available_width), height = clay.SizingGrow()},
			padding = {right = u16(SCROLLBAR_OUTSET * d)},
		},
	},
	) {
		if client.detail_loading && (!detail.ready || detail.header_pending) {
			loading_spinner(fx, d)
			return false
		}
		// A ready detail can be only a card preview. Keep it on failed opens too.
		if !detail.ready {
			if client.detail_error != 0 {
				if clay.UI()(
				{
					layout = {
						layoutDirection = .TopToBottom,
						sizing = {width = clay.SizingGrow(), height = clay.SizingGrow()},
						padding = clay.PaddingAll(u16(32 * d)),
						childGap = u16(12 * d),
					},
				},
				) {
					clay.Text(
						"Could not open this page",
						{fontSize = FONT_TITLE, textColor = theme.text},
					)
					detail_error_notice(client, d)
				}
			}
			return false
		}
		detail_hero(
			detail,
			view,
			textures,
			ui_state,
			available_width,
			viewport_height,
			d,
			hero_cache,
		)
		dj_split_actions :=
			detail.live_session && view.dj_active && available_width < DJ_SINGLE_ROW_MIN_WIDTH * d
		if clay.UI()(
		{
			layout = {
				sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(72 * d)},
				padding = {left = u16(28 * d), right = u16(28 * d)},
				childGap = u16(20 * d),
				childAlignment = {y = .Center},
			},
		},
		) {
			play_enabled := detail_play_enabled(client)
			loading := library.detail_loading_visible(client)
			has_library_actions := detail.source != .Liked && detail.source != .Radio
			// Artists play their Popular tracks; the queue builds from
			// the same rows as every other collection.
			{
				dj_running := view.dj_starting || (view.dj_active && view.playing)
				play_icon := detail.live_session && dj_running ? "pause-filled" : "play-filled"
				round_play_button(
					"hero_play",
					play_icon,
					textures,
					fx,
					d,
					56,
					22,
					theme.green,
					theme.hero_hover,
					play_enabled,
				)
				if !detail.live_session && detail.source != .Radio {
					icon_button(
						"hero_shuffle",
						"shuffle",
						!play_enabled ? .Disabled : view.shuffle ? .Green : .Muted,
						textures,
						fx,
						d,
					)
				}
			}
			if detail.source == .Artist {
				icon_button("hero_radio", "radio", loading ? .Disabled : .Muted, textures, fx, d)
			}
			if has_library_actions {
				like_disabled := loading || library.like_pending(client, detail.source, detail.id)
				icon_button(
					"hero_like",
					client.detail.liked ? "circle-check" : "circle-plus",
					like_disabled ? .Disabled : client.detail.liked ? .Green : .Muted,
					textures,
					fx,
					d,
				)
			}
			if client.detail.source == .Playlist || client.detail.source == .Liked {
				icon_button(
					"hero_pin",
					view.pinned ? "pin-filled" : "pin-off",
					loading ? .Disabled : view.pinned ? .Green : .Muted,
					textures,
					fx,
					d,
				)
			}
			if detail.source != .Radio {
				icon_button(
					"hero_copy_link",
					"link",
					loading ? .Disabled : .Muted,
					textures,
					fx,
					d,
				)
			}
			if detail.source != .Radio {
				icon_button(
					"spotify_link",
					"external-link",
					loading ? .Disabled : .Muted,
					textures,
					fx,
					d,
				)
			}
			if detail.live_session && view.dj_active && !dj_split_actions {
				if clay.UI()(
				{
					layout = {
						sizing = {width = clay.SizingFit()},
						childGap = u16(10 * d),
						childAlignment = {y = .Center},
					},
				},
				) {
					dj_action_pills(view, textures, ui_state, d)
				}
			}
		}
		if dj_split_actions {
			if clay.UI()(
			{
				layout = {
					sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(42 * d)},
					padding = {left = u16(28 * d), right = u16(28 * d)},
					childGap = u16(10 * d),
					childAlignment = {y = .Center},
				},
			},
			) {
				dj_action_pills(view, textures, ui_state, d)
			}
		}
		// All collection pages share the same space below their controls.
		list_spacer(24 * d)
		if client.detail_error != 0 {
			if clay.UI()(
			{
				layout = {
					layoutDirection = .TopToBottom,
					sizing = {width = clay.SizingGrow()},
					padding = clay.PaddingAll(u16(28 * d)),
					childGap = u16(8 * d),
				},
			},
			) {
				detail_error_notice(client, d)
			}
			if len(detail.rows) == 0 && !library.detail_has_discography(detail^) {return}
		}
		if library.detail_loading_visible(client) {
			loading_spinner(fx, d)
		} else if detail.live_session {
			dj_session_page(detail, view, textures, available_width, dt, d, ui_state)
			has_scroll = true
		} else if detail.source == .Artist {
			artist_page(
				detail,
				view,
				textures,
				available_width,
				viewport_height,
				card_text_height,
				dt,
				d,
				ui_state,
				visible,
			)
			has_scroll = true
		} else if detail.source == .Playlist && detail.rows_error != 0 {
			if clay.UI()(
			{
				layout = {
					layoutDirection = .TopToBottom,
					sizing = {width = clay.SizingGrow()},
					padding = clay.PaddingAll(u16(28 * d)),
					childGap = u16(8 * d),
				},
			},
			) {
				clay.Text(
					"Couldn't load playlist tracks",
					{fontId = FONT_BOLD, fontSize = FONT_SECTION, textColor = theme.text},
				)
				message := "The request failed. Select the playlist again to retry."
				if detail.rows_error == library.PLAYLIST_AUTH_REQUIRED {
					message = "Streaming approval did not complete. Select the playlist again to retry."
				} else if detail.rows_error == library.PLAYLIST_INVALID_RESPONSE {
					message = "Spotify returned incomplete or invalid playlist data. Please try again."
				} else if detail.rows_error > 0 {
					message = http_error_text(detail.rows_error)
				}
				clay.Text(message, {fontSize = FONT_BODY, textColor = theme.muted})
			}
		} else {
			visible.tracks = track_table(
				detail,
				view,
				textures,
				available_width,
				viewport_height,
				dt,
				d,
				ui_state,
			)
			has_scroll = true
		}
	}
	return
}
