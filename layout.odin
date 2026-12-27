package main

import "core:fmt"
import library "spotify/library"
import oauth "spotify/oauth"
import soloist "spotify/soloist"
import ui "ui"
import clay "vendor/clay"
import sdl "vendor:sdl3"

// Active palette, updated on startup and SDL_EVENT_SYSTEM_THEME_CHANGED.
theme := DARK_THEME

Theme :: struct {
	bg:           clay.Color,
	sidebar:      clay.Color,
	panel:        clay.Color,
	card:         clay.Color,
	keycap:       clay.Color,
	hover:        clay.Color,
	selected:     clay.Color,
	player:       clay.Color,
	text:         clay.Color,
	footer_hover: clay.Color,
	hero_hover:   clay.Color,
	muted:        clay.Color,
	green:        clay.Color,
	pill:         clay.Color, // secondary buttons inside theme.panel cards
	badge_bg:     clay.Color,
	badge_text:   clay.Color,
	danger:       clay.Color,
}

// Shared 5-step UI type scale (plus adaptive HERO_TITLE_SIZES 30..96 and
// the 10px Explicit micro-badge).
FONT_CAPTION :: u16(12)
FONT_BODY :: u16(14)
FONT_SUBHEAD :: u16(16)
FONT_SECTION :: u16(20)
FONT_TITLE :: u16(26)

FONT_REGULAR :: u16(ui.Font_Role.Regular)
FONT_NUMERIC :: u16(ui.Font_Role.Numeric)
FONT_BOLD :: u16(ui.Font_Role.Bold)
FONT_MEDIUM :: u16(ui.Font_Role.Medium)
FONT_SEMIBOLD :: u16(ui.Font_Role.Semibold)

DARK_THEME :: Theme {
	bg           = {18, 18, 18, 255},
	sidebar      = {24, 24, 24, 255},
	panel        = {32, 32, 32, 255},
	card         = {45, 45, 45, 255},
	keycap       = {45, 45, 45, 255},
	hover        = {52, 52, 52, 255},
	selected     = {36, 36, 36, 255},
	player       = {12, 12, 12, 255},
	text         = {245, 245, 245, 255},
	footer_hover = {225, 225, 225, 255},
	hero_hover   = {38, 224, 106, 255},
	muted        = {165, 165, 165, 255},
	green        = {30, 215, 96, 255},
	pill         = {45, 45, 45, 255},
	badge_bg     = {30, 215, 96, 42},
	badge_text   = {30, 215, 96, 255},
	danger       = {248, 113, 113, 255},
}

LIGHT_THEME :: Theme {
	bg           = {255, 255, 255, 255},
	sidebar      = {242, 242, 242, 255},
	panel        = {233, 233, 233, 255},
	card         = {229, 229, 229, 255},
	keycap       = {255, 255, 255, 255},
	hover        = {214, 214, 214, 255},
	selected     = {226, 226, 226, 255},
	player       = {247, 247, 247, 255},
	text         = {28, 28, 28, 255},
	footer_hover = {70, 70, 70, 255},
	hero_hover   = {38, 224, 106, 255},
	muted        = {112, 112, 112, 255},
	green        = {30, 215, 96, 255},
	pill         = {255, 255, 255, 255},
	badge_bg     = {22, 163, 74, 38},
	badge_text   = {15, 118, 54, 255},
	danger       = {205, 43, 49, 255},
}

apply_theme :: proc(dark: bool) {
	theme = dark ? DARK_THEME : LIGHT_THEME
}

SIDEBAR_MIN :: 320
SIDEBAR_MAX :: 1280
SIDEBAR_EXPANDED_GAP :: 8
SIDEBAR_EASE_DURATION :: f32(0.22)

// Split sidebar caps at half the viewport (within SIDEBAR_MIN..SIDEBAR_MAX)
// so wide monitors can drag past 4 columns while smaller windows stay readable.
sidebar_max_width :: proc(viewport_width, d: f32) -> f32 {
	return clamp(viewport_width / max(d, 1) * 0.5, SIDEBAR_MIN, SIDEBAR_MAX)
}

// True while the right pane has content to show (a detail page, loading,
// error, or What's New) or a startup collection restore is pending.
detail_pane_open :: proc(client: ^library.Client, restore_pending := false) -> bool {
	return(
		restore_pending ||
		client.release_feed.open ||
		client.detail.ready ||
		client.detail_loading ||
		client.detail_error != 0 \
	)
}

// Animated logical sidebar width. Snaps on first frame, divider drag, and
// window resize; cubic ease-out when opening/closing the right pane or queue.
Sidebar_Motion :: struct {
	shown:      f32,
	start:      f32,
	elapsed:    f32,
	animating:  bool,
	pane_open:  bool,
	queue_open: bool,
}

// Target logical sidebar width: full viewport minus the right-edge gap when
// no right pane is open (or minus Queue when toggled), otherwise split width.
sidebar_target_width :: proc(
	saved_width, viewport_width, d: f32,
	pane_open, queue_open: bool,
) -> f32 {
	clamped := clamp(saved_width, SIDEBAR_MIN, sidebar_max_width(viewport_width, d))
	if pane_open {return clamped}
	margin := f32(SIDEBAR_EXPANDED_GAP) + (queue_open ? f32(QUEUE_WIDTH) : 0)
	return max(clamped, viewport_width / max(d, 1) - margin)
}

sidebar_motion_step :: proc(
	motion: ^Sidebar_Motion,
	saved_width, viewport_width, d, dt: f32,
	pane_open, queue_open, resizing: bool,
) -> (
	shown, target: f32,
) {
	target = sidebar_target_width(saved_width, viewport_width, d, pane_open, queue_open)
	if motion.shown <= 0 || resizing {
		motion^ = {
			shown      = target,
			pane_open  = pane_open,
			queue_open = queue_open,
		}
		return target, 0
	}
	if pane_open != motion.pane_open || (!pane_open && queue_open != motion.queue_open) {
		motion.start = motion.shown
		motion.elapsed = 0
		motion.pane_open, motion.queue_open = pane_open, queue_open
		motion.animating = abs(target - motion.shown) > 0.5
	}
	if !motion.animating {
		motion.shown = target
		return target, 0
	}
	motion.elapsed += clamp(dt, 0, 1.0 / 30.0)
	progress := clamp(motion.elapsed / SIDEBAR_EASE_DURATION, 0, 1)
	inv := 1 - progress
	motion.shown = motion.start + (target - motion.start) * (1 - inv * inv * inv)
	if progress >= 1 || abs(target - motion.shown) <= 0.5 {
		motion.shown = target
		motion.animating = false
		return target, 0
	}
	return motion.shown, target
}

@(private)
pane_queue_width :: proc(right_width, d: f32, pane_open, queue_open: bool) -> f32 {
	if !queue_open {return 0}
	return !pane_open || right_width < (QUEUE_WIDTH + 280) * d ? right_width : QUEUE_WIDTH * d
}
// The player seek bar stays a comfortable length on very wide windows.
SEEK_MAX_WIDTH :: 620

LIBRARY_TABS :: [3]library.Kind{.Playlists, .Albums, .Artists}
LIBRARY_TAB_LABELS :: [3]string{"Playlists", "Albums", "Artists"}
SEARCH_TABS :: [4]library.Kind{.Playlists, .Albums, .Artists, .Tracks}
SEARCH_TAB_LABELS :: [4]string{"Playlists", "Albums", "Artists", "Tracks"}

View :: struct {
	title:              string,
	status:             string,
	button:             string,
	progress:           f32,
	elapsed:            string,
	total:              string,
	input:              string,
	cover:              string,
	repeat:             bool,
	shuffle:            bool,
	volume:             f32,
	input_active:       bool,
	input_editor:       ^ui.Editor, // borrowed until this frame is rendered
	setup_error:        string, // borrowed; setup screen error line
	caption_width:      f32, // native Windows controls, render pixels
	album_linked:       bool, // footer title opens the playing album
	seek_enabled:       bool, // the progress bar accepts clicks and drags
	artist_links:       []library.Artist_Link, // borrowed; each footer artist opens its own page
	pinned:             bool,
	auth_prompt:        Maybe(oauth.Prompt), // browser approval waiting for a click
	can_back:           bool,
	can_forward:        bool,
	search_mode:        bool,
	releases:           bool,
	release_filter:     Release_Filter,
	search_kind:        library.Kind,
	menu:               ^Context_Menu, // borrowed while layout runs
	queue_open:         bool,
	queue_items:        []Play_Item, // borrowed; playback owns the queue
	queue_index:        int,
	device_open:        bool, // the Connect device panel is showing
	active_device:      string, // borrowed id of the current output
	device_rows:        []library.Device, // borrowed; the last fetched list
	device_loading:     bool,
	device_error:       bool,
	drag_active:        bool, // a track is being dragged onto a playlist card
	drag_x:             f32,
	drag_y:             f32,
	drag_label:         string,
	drop_target:        int, // playlist card index under the drag, or -1
	toast:              string, // transient add-to-playlist feedback
	scroll_active:      bool, // middle-click autoscroll anchor indicator
	current_uri:        string, // borrowed URI of the current local or remote track
	playing:            bool, // the active player is playing; freezes the row bars when false
	scroll_x:           f32,
	scroll_y:           f32,
	soloist_setup:      bool,
	soloist_edit_key:   bool,
	soloist_status:     soloist.Status,
	soloist_error:      string,
	soloist_version:    string,
	soloist_downloaded: i64,
	soloist_total:      i64,
	soloist_lossless:   bool,
	dj_active:          bool, // open dynamic playlist matches Soloist's active context
	dj_starting:        bool, // fresh DJ session requested; suppress stale pre-play snapshot
	dj_previous:        []Play_Item, // borrowed; tracks already played in this session
}

chip :: proc(
	label: string,
	id: u32,
	active: bool,
	d: f32,
	name: string = "chip",
	inactive: clay.Color = {},
) {
	element_id := clay.ID(name, id)
	base := inactive.a > 0 ? inactive : theme.card
	if clay.UI(element_id)(
	{
		layout = {
			sizing = {width = clay.SizingFit(), height = clay.SizingFixed(32 * d)},
			padding = clay.PaddingAll(u16(14 * d)),
			childAlignment = {y = .Center},
		},
		backgroundColor = active ? theme.text : hover(element_id) ? theme.hover : base,
		cornerRadius = clay.CornerRadiusAll(16 * d),
	},
	) {
		clay.Text(
			label,
			{
				fontId = FONT_MEDIUM,
				fontSize = FONT_BODY,
				textColor = active ? theme.bg : theme.text,
				wrapMode = .None,
			},
		)
	}
}

panel_chip :: proc(label: string, id: u32, active: bool, d: f32, name: string) {
	chip(label, id, active, d, name, theme.pill)
}

// Snappy press feedback for fixed-size buttons. The icon shrinks instantly
// while held and springs back over a fast ease-out on release; the outer
// hitbox never moves, so siblings never shift. Hover only tints, and
// keyboard activation never animates.
BUTTON_PRESS :: 0.95
BUTTON_SPRING_MS :: 70.0

Button_Fx :: struct {
	held:     bool, // pressed last frame; a clean release stamps released
	released: u64, // ticksns of release; 0 at rest
}

Button_Fx_Ctx :: struct {
	anims:       ^map[u32]Button_Fx,
	press_point: Maybe(sdl.FPoint), // active left press inside the window
	animating:   bool, // a UI animation is running; main keeps frames coming
	next_frame:  u64, // a stepped animation wants a frame at this tick, or 0
}

// The cursor this layout asks for. Widgets call hover() while declaring
// themselves, so the hover test and the pointer cursor cannot drift apart.
// Layout runs on the UI thread only, like Clay's own context.
layout_cursor: ui.Cursor_Kind

// Hover for an interactive element; it also requests the pointer cursor.
hover :: proc(id: clay.ElementId, cursor := ui.Cursor_Kind.Pointer) -> bool {
	if !clay.PointerOver(id) {return false}
	layout_cursor = cursor
	return true
}

// Icon scale for a button id plus its hover state. Disabled buttons skip
// the map entirely and only report hover for the cursor.
button_fx :: proc(
	ctx: ^Button_Fx_Ctx,
	id: string,
	enabled: bool = true,
	index: u32 = 0,
) -> (
	scale: f32,
	hovered: bool,
) {
	scale = 1
	element_id := clay.ID(id, index)
	if !enabled {return scale, false}
	hovered = hover(element_id)
	fx := ctx.anims[element_id.id]
	pressed := false
	if press, down := ctx.press_point.?; hovered && down {
		data := clay.GetElementData(element_id)
		pressed = data.found && point_in_box(press, data.boundingBox)
	}
	if pressed {
		fx.held = true
		scale = BUTTON_PRESS
	} else {
		if fx.held {
			fx.held = false
			fx.released = sdl.GetTicksNS()
		}
		if fx.released != 0 {
			t := f32(sdl.GetTicksNS() - fx.released) / 1e9 * 1000 / BUTTON_SPRING_MS
			if t >= 1 {
				fx.released = 0
			} else {
				k := 1 - (1 - t) * (1 - t) * (1 - t)
				scale = BUTTON_PRESS + (1 - BUTTON_PRESS) * k
				ctx.animating = true
			}
		}
	}
	ctx.anims[element_id.id] = fx
	return scale, hovered
}

input_text :: proc(view: View) {
	if view.input_editor == nil {
		clay.Text(view.input, {fontSize = FONT_BODY, textColor = theme.muted, wrapMode = .None})
		return
	}
	view.input_editor.placeholder = view.input
	clay.UI(clay.ID("input_content"))(
	{
		layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingGrow()}},
		custom = {customData = view.input_editor},
	},
	)
}

search_input :: proc(view: View, textures: ^Textures, width: clay.SizingAxis, d: f32) {
	has_text := view.input_editor != nil && len(view.input_editor.input) > 0
	_ = hover(clay.ID("track_input"), .Text)
	if clay.UI(clay.ID("track_input"))(
	{
		layout = {
			sizing = {width = width, height = clay.SizingFixed(40 * d)},
			padding = {left = u16(12 * d), right = u16(8 * d)},
			childAlignment = {y = .Center},
			childGap = u16(8 * d),
		},
		backgroundColor = view.input_active ? theme.card : theme.panel,
		cornerRadius = clay.CornerRadiusAll(20 * d),
	},
	) {
		icon_element(textures, "search", .Muted, 16 * d)
		input_text(view)
		if has_text {
			hovered := hover(clay.ID("search_clear"))
			if clay.UI(clay.ID("search_clear"))(
			{
				layout = {
					sizing = {width = clay.SizingFixed(68 * d), height = clay.SizingFixed(28 * d)},
					childAlignment = {x = .Center, y = .Center},
				},
				backgroundColor = hovered ? theme.hover : clay.Color{},
				cornerRadius = clay.CornerRadiusAll(14 * d),
			},
			) {
				icon_element(textures, "x", hovered ? .White : .Muted, 16 * d)
			}
		} else if clay.UI()(
		{
			layout = {
				sizing = {width = clay.SizingFixed(68 * d), height = clay.SizingFixed(18 * d)},
				childAlignment = {x = .Center, y = .Center},
				childGap = u16(3 * d),
			},
		},
		) {
			if !view.input_active {
				for key, index in ([2]string{"ctrl", "k"}) {
					if clay.UI()(
					{
						layout = {
							sizing = {height = clay.SizingFixed(18 * d)},
							padding = {left = u16(6 * d), right = u16(6 * d)},
							childAlignment = {x = .Center, y = .Center},
						},
						backgroundColor = theme.keycap,
						cornerRadius = clay.CornerRadiusAll(5 * d),
					},
					) {
						if ODIN_OS == .Darwin && index == 0 {
							icon_element(textures, "command", .Muted, 11 * d)
						} else {
							clay.Text(
								key,
								{
									fontId = FONT_NUMERIC,
									fontSize = FONT_CAPTION,
									textColor = theme.muted,
									wrapMode = .None,
									userData = &LABEL_INK_BOUNDS,
								},
							)
						}
					}
				}
			}
		}
	}
}

top_bar :: proc(view: View, textures: ^Textures, fx: ^Button_Fx_Ctx, d: f32) {
	padding := u16(10 * d)
	search_width := clay.SizingFixed(440 * d)
	when ODIN_OS == .Darwin {
		padding = u16(96 * d)
		search_width = clay.SizingGrow({min = 160 * d, max = 440 * d})
	}
	when ODIN_OS == .Windows {
		padding = u16(view.caption_width + 10 * d)
		search_width = clay.SizingGrow({min = 160 * d, max = 440 * d})
	}
	if clay.UI()(
	{
		layout = {
			sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(58 * d)},
			padding = {left = padding, right = padding},
			childAlignment = {x = .Center, y = .Center},
			childGap = u16(4 * d),
		},
	},
	) {
		icon_button(
			"toolbar_back",
			"chevron-left",
			view.can_back ? .Muted : .Disabled,
			textures,
			fx,
			d,
			icon_size = 20,
			target_size = 40,
		)
		icon_button(
			"toolbar_forward",
			"chevron-right",
			view.can_forward ? .Muted : .Disabled,
			textures,
			fx,
			d,
			icon_size = 20,
			target_size = 40,
		)
		search_input(view, textures, search_width, d)
		icon_button(
			"toolbar_releases",
			"bell",
			view.releases ? .Green : .Muted,
			textures,
			fx,
			d,
			icon_size = 20,
			target_size = 40,
		)
		icon_button(
			"toolbar_account",
			"ellipsis",
			menu_targets(view.menu, clay.ID("toolbar_account")) ? .White : .Muted,
			textures,
			fx,
			d,
			icon_size = 20,
			target_size = 40,
		)
	}
}

// Toolbar, hero and player icons share a background-free target. Hover
// brightens muted icons and gives primary icons the play button's hover
// tone. Active and disabled colors retain their meaning.
icon_button :: proc(
	id, icon: string,
	tint: Icon_Tint,
	textures: ^Textures,
	fx: ^Button_Fx_Ctx,
	d: f32,
	icon_size: f32 = 21,
	target_size: f32 = 32,
	index: u32 = 0,
) {
	scale, hovered := button_fx(fx, id, tint != .Disabled, index)
	active := tint
	if hovered {
		#partial switch tint {
		case .Muted:
			active = .White
		case .White:
			active = .Hover
		}
	}
	size := icon_size * d * scale
	if clay.UI(clay.ID(id, index))(
	{
		layout = {
			sizing = {
				width = clay.SizingFixed(target_size * d),
				height = clay.SizingFixed(target_size * d),
			},
			childAlignment = {x = .Center, y = .Center},
		},
	},
	) {
		icon_element(textures, icon, active, size)
	}
}

round_play_button :: proc(
	id, icon: string,
	textures: ^Textures,
	fx: ^Button_Fx_Ctx,
	d, size, icon_size: f32,
	background, hover: clay.Color,
	enabled := true,
	index: u32 = 0,
) {
	scale, over := button_fx(fx, id, enabled, index)
	if clay.UI(clay.ID(id, index))(
	{
		layout = {
			sizing = {width = clay.SizingFixed(size * d), height = clay.SizingFixed(size * d)},
			childAlignment = {x = .Center, y = .Center},
		},
	},
	) {
		if clay.UI()(
		{
			layout = {
				sizing = {
					width = clay.SizingFixed(size * d * scale),
					height = clay.SizingFixed(size * d * scale),
				},
				childAlignment = {x = .Center, y = .Center},
			},
			backgroundColor = !enabled ? theme.card : over ? hover : background,
			cornerRadius = clay.CornerRadiusAll(size * d * scale / 2),
		},
		) {
			icon_element(textures, icon, enabled ? .Dark : .Disabled, icon_size * d * scale)
		}
	}
}

player_bar :: proc(
	view: View,
	textures: ^Textures,
	fx: ^Button_Fx_Ctx,
	ui_state: ^ui.State,
	width, d: f32,
) {
	padding, gap, cover_gap := u16(14 * d), u16(20 * d), u16(12 * d)
	// Share space beyond the seek bar's cap between both sides so controls
	// stay in place while the title and artist can use the empty left area.
	extra := max(f32(0), (width - 2 * f32(padding + gap) - (320 + 220 + SEEK_MAX_WIDTH) * d) / 2)
	left_width := 320 * d + extra
	text_width := left_width - 64 * d - f32(cover_gap)
	if clay.UI()(
	{
		layout = {
			sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(92 * d)},
			padding = clay.PaddingAll(padding),
			childGap = gap,
			childAlignment = {y = .Center},
		},
		backgroundColor = theme.player,
	},
	) {
		if clay.UI(clay.ID("footer_metadata"))(
		{
			layout = {
				sizing = {width = clay.SizingFixed(left_width), height = clay.SizingGrow()},
				childGap = cover_gap,
				childAlignment = {y = .Center},
			},
		},
		) {
			// The slot stays reserved so the title never shifts when art loads.
			if len(view.cover) > 0 {
				cover_element(textures, view.cover, 64 * d, 7 * d)
			} else if clay.UI()(
			{
				layout = {
					sizing = {width = clay.SizingFixed(64 * d), height = clay.SizingFixed(64 * d)},
					childAlignment = {x = .Center, y = .Center},
				},
				backgroundColor = theme.card,
				cornerRadius = clay.CornerRadiusAll(7 * d),
			},
			) {
				icon_element(textures, "music", .Muted, 24 * d)
			}
			if clay.UI()(
			{
				layout = {
					layoutDirection = .TopToBottom,
					sizing = {width = clay.SizingGrow()},
					childGap = u16(3 * d),
				},
			},
			) {
				// Hug boxes so exactly the text is clickable. The title is
				// already white; the pointer alone marks it, while the
				// artist brightens like every other quiet icon.
				if view.album_linked {_ = hover(clay.ID("footer_title"))}
				if clay.UI(clay.ID("footer_title"))(
				{layout = {sizing = {width = clay.SizingFit()}}},
				) {
					fitted_text(
						ui_state,
						view.title,
						text_width,
						{
							fontId = FONT_MEDIUM,
							fontSize = FONT_SUBHEAD,
							textColor = theme.text,
							wrapMode = .None,
						},
					)
				}
				if clay.UI()({}) {
					if len(view.artist_links) > 0 {
						artist_links_row(
							ui_state,
							view.artist_links,
							text_width,
							"footer_artist",
							0,
							size = FONT_BODY,
						)
					} else {
						fitted_text(
							ui_state,
							view.status,
							text_width,
							{fontSize = FONT_BODY, textColor = theme.muted, wrapMode = .None},
						)
					}
				}
			}
		}
		if clay.UI()(
		{
			layout = {
				layoutDirection = .TopToBottom,
				sizing = {width = clay.SizingGrow(), height = clay.SizingGrow()},
				childGap = u16(8 * d),
				childAlignment = {x = .Center, y = .Center},
			},
		},
		) {
			if clay.UI()(
			{layout = {childGap = u16(8 * d), childAlignment = {x = .Center, y = .Center}}},
			) {
				icon_button(
					"footer_shuffle",
					"shuffle",
					view.shuffle ? .Green : .Muted,
					textures,
					fx,
					d,
					icon_size = 18,
				)
				icon_button(
					"footer_previous",
					"skip-back-filled",
					.White,
					textures,
					fx,
					d,
					icon_size = 18,
				)
				round_play_button(
					"footer_play",
					view.button == "pause" ? "pause-filled" : "play-filled",
					textures,
					fx,
					d,
					44,
					18,
					theme.text,
					theme.footer_hover,
				)
				icon_button(
					"footer_next",
					"skip-forward-filled",
					.White,
					textures,
					fx,
					d,
					icon_size = 18,
				)
				icon_button(
					"footer_repeat",
					"repeat",
					view.repeat ? .Green : .Muted,
					textures,
					fx,
					d,
					icon_size = 18,
				)
			}
			if clay.UI()(
			{
				layout = {
					sizing = {width = clay.SizingGrow({max = SEEK_MAX_WIDTH * d})},
					childGap = u16(10 * d),
					childAlignment = {y = .Center},
				},
			},
			) {
				clay.Text(
					view.elapsed,
					{fontId = FONT_NUMERIC, fontSize = FONT_CAPTION, textColor = theme.muted},
				)
				if view.seek_enabled {_ = hover(clay.ID("seek_slider"))}
				if clay.UI(clay.ID("seek_slider"))(
				{
					layout = {
						sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(24 * d)},
						childAlignment = {y = .Center},
					},
				},
				) {
					if clay.UI()(
					{
						layout = {
							sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(4 * d)},
						},
						backgroundColor = theme.card,
						cornerRadius = clay.CornerRadiusAll(2 * d),
					},
					) {
						if view.progress > 0 {
							clay.UI(clay.ID("seek_progress"))(
							{
								layout = {
									sizing = {
										width = clay.SizingPercent(view.progress),
										height = clay.SizingFixed(4 * d),
									},
								},
								backgroundColor = theme.text,
								cornerRadius = clay.CornerRadiusAll(2 * d),
							},
							)
						}
					}
				}
				clay.Text(
					view.total,
					{fontId = FONT_NUMERIC, fontSize = FONT_CAPTION, textColor = theme.muted},
				)
			}
		}
		if clay.UI()(
		{
			layout = {
				sizing = {width = clay.SizingFixed(220 * d + extra), height = clay.SizingGrow()},
				childGap = u16(10 * d),
				childAlignment = {x = .Right, y = .Center},
			},
		},
		) {
			icon_button(
				"footer_queue",
				"list-music",
				view.queue_open ? .Green : .Muted,
				textures,
				fx,
				d,
				icon_size = 18,
			)
			icon_button(
				"footer_devices",
				"speaker",
				view.active_device != "" ? .Green : .Muted,
				textures,
				fx,
				d,
				icon_size = 18,
			)
			icon_element(textures, "volume-2", .Muted, 18 * d)
			_ = hover(clay.ID("volume_slider"))
			if clay.UI(clay.ID("volume_slider"))(
			{
				layout = {
					sizing = {width = clay.SizingFixed(90 * d), height = clay.SizingFixed(24 * d)},
					childAlignment = {y = .Center},
				},
			},
			) {
				if clay.UI()(
				{
					layout = {
						sizing = {
							width = clay.SizingFixed(90 * d),
							height = clay.SizingFixed(4 * d),
						},
					},
					backgroundColor = theme.card,
					cornerRadius = clay.CornerRadiusAll(2 * d),
				},
				) {
					clay.UI()(
					{
						layout = {
							sizing = {
								width = clay.SizingFixed(90 * d * view.volume),
								height = clay.SizingFixed(4 * d),
							},
						},
						backgroundColor = theme.text,
						cornerRadius = clay.CornerRadiusAll(2 * d),
					},
					)
				}
			}
		}
	}
}

// Middle-click autoscroll parks a small anchor where the button went down;
// steering the mouse away scrolls that container until another click lands.
autoscroll_indicator :: proc(view: View, textures: ^Textures, d: f32) {
	if !view.scroll_active {return}
	size := 40 * d
	// Fill with the text color so the opposite icon tint contrasts in both
	// themes; dark mode flips the badge to a light circle.
	background := theme.text
	background.a = 220
	_ = hover(clay.ID("autoscroll"))
	if clay.UI(clay.ID("autoscroll"))(
	{
		layout = {
			sizing = {width = clay.SizingFixed(size), height = clay.SizingFixed(size)},
			childAlignment = {x = .Center, y = .Center},
		},
		floating = {
			offset = {view.scroll_x - size / 2, view.scroll_y - size / 2},
			zIndex = 11,
			attachTo = .Root,
		},
		backgroundColor = background,
		cornerRadius = clay.CornerRadiusAll(size / 2),
	},
	) {
		icon_element(textures, "move-vertical", .Dark, 20 * d)
	}
}

// A small label that follows the pointer while a track is dragged onto a
// playlist card. Passthrough so it never steals the pointer from the target.
drag_ghost :: proc(view: View, d: f32) {
	if !view.drag_active || len(view.drag_label) == 0 {return}
	if clay.UI(clay.ID("drag_ghost"))(
	{
		layout = {
			sizing = {width = clay.SizingFit({max = 220 * d}), height = clay.SizingFixed(34 * d)},
			padding = {left = u16(12 * d), right = u16(12 * d)},
			childAlignment = {y = .Center},
		},
		floating = {
			offset = {view.drag_x + 14 * d, view.drag_y + 14 * d},
			zIndex = 20,
			attachTo = .Root,
			pointerCaptureMode = .Passthrough,
		},
		backgroundColor = theme.panel,
		cornerRadius = clay.CornerRadiusAll(8 * d),
	},
	) {
		clay.Text(
			view.drag_label,
			{fontSize = FONT_BODY, textColor = theme.text, wrapMode = .None},
		)
	}
}

// Transient feedback for a playlist write, anchored above the player bar.
// Passthrough so it never blocks a click.
toast_banner :: proc(view: View, d: f32) {
	if len(view.toast) == 0 {return}
	if clay.UI(clay.ID("toast"))(
	{
		layout = {
			sizing = {width = clay.SizingFit({max = 420 * d}), height = clay.SizingFixed(40 * d)},
			padding = {left = u16(16 * d), right = u16(16 * d)},
			childAlignment = {x = .Center, y = .Center},
		},
		floating = {
			offset = {0, -110 * d},
			zIndex = 30,
			attachTo = .Root,
			attachment = {element = .CenterBottom, parent = .CenterBottom},
			pointerCaptureMode = .Passthrough,
		},
		backgroundColor = theme.text,
		cornerRadius = clay.CornerRadiusAll(8 * d),
	},
	) {
		clay.Text(view.toast, {fontSize = FONT_BODY, textColor = theme.bg})
	}
}

// First-run setup stores the personal Spotify app key in the system
// keyring, so no environment variable is needed afterwards.
SPOTIFY_DASHBOARD :: cstring("https://developer.spotify.com/dashboard")
SOLOIST_DASHBOARD :: cstring("https://developer.spotify.com/dashboard/soloist")

sign_in_screen :: proc(state: library.State, view: View, textures: ^Textures, d: f32) {
	if clay.UI()(
	{
		layout = {
			layoutDirection = .TopToBottom,
			sizing = {width = clay.SizingGrow(), height = clay.SizingGrow()},
			padding = clay.PaddingAll(u16(32 * d)),
			childGap = u16(12 * d),
			childAlignment = {x = .Center, y = .Center},
		},
	},
	) {
		if state == .Missing_Client_ID {
			setup_screen(view, textures, d)
		} else if clay.UI()(
		{
			layout = {
				layoutDirection = .TopToBottom,
				sizing = {width = clay.SizingFit()},
				childGap = u16(12 * d),
				childAlignment = {x = .Center},
			},
		},
		) {
			title := "Connect to Spotify"
			line := "Approve access in your browser to load your library."
			button_id, button_label := "", ""
			if kind, waiting := view.auth_prompt.?; waiting {
				button_id = "library_sign_in"
				switch kind {
				case .Library:
					button_label = "Sign In with Spotify"
				case .Playback:
					line = "Approve one more step in your browser."
					button_label = "Continue in Browser"
				}
			} else if state == .Sign_In_Failed {
				title = "Could not sign in"
				line = "Browser approval did not complete."
				button_id, button_label = "library_retry", "Try Again"
			}
			app_logo_element(textures, APP_LOGO_SIZE * d)
			clay.Text(title, {fontId = FONT_BOLD, fontSize = FONT_TITLE, textColor = theme.text})
			clay.Text(line, {fontSize = FONT_BODY, textColor = theme.muted})
			if len(button_id) > 0 {
				sign_in_button(button_id, button_label, d)
				if view.auth_prompt != .Playback {
					hovered := hover(clay.ID("setup_change_client_id"))
					if clay.UI(clay.ID("setup_change_client_id"))(
					{
						layout = {
							sizing = {width = clay.SizingFit(), height = clay.SizingFixed(32 * d)},
							padding = {left = u16(14 * d), right = u16(14 * d)},
							childAlignment = {x = .Center, y = .Center},
						},
						backgroundColor = hovered ? theme.panel : clay.Color{},
						cornerRadius = clay.CornerRadiusAll(16 * d),
					},
					) {
						clay.Text(
							"Change Client ID",
							{fontSize = FONT_BODY, textColor = hovered ? theme.text : theme.muted},
						)
					}
				}
			}
		}
	}
}

Setup_Step_Kind :: enum {
	Dashboard,
	Redirect,
	Client_ID,
	Soloist_Dashboard,
	Soloist_Key,
}

setup_card_header :: proc(textures: ^Textures, title, subtitle: string, d: f32) {
	if clay.UI()(
	{
		layout = {
			sizing = {width = clay.SizingGrow()},
			childGap = u16(14 * d),
			childAlignment = {y = .Center},
		},
	},
	) {
		app_logo_element(textures, APP_LOGO_SIZE * d)
		if clay.UI()(
		{
			layout = {
				layoutDirection = .TopToBottom,
				sizing = {width = clay.SizingGrow()},
				childGap = u16(3 * d),
			},
		},
		) {
			clay.Text(title, {fontId = FONT_BOLD, fontSize = FONT_SECTION, textColor = theme.text})
			clay.Text(subtitle, {fontSize = FONT_BODY, textColor = theme.muted, wrapMode = .Words})
		}
	}
}

setup_link_button :: proc(id, label: string, textures: ^Textures, d: f32) {
	hovered := hover(clay.ID(id))
	if clay.UI(clay.ID(id))(
	{
		layout = {
			sizing = {width = clay.SizingFit(), height = clay.SizingFixed(36 * d)},
			padding = {left = u16(14 * d), right = u16(14 * d)},
			childAlignment = {x = .Center, y = .Center},
			childGap = u16(7 * d),
		},
		backgroundColor = hovered ? theme.hover : theme.pill,
		cornerRadius = clay.CornerRadiusAll(18 * d),
	},
	) {
		clay.Text(
			label,
			{fontId = FONT_MEDIUM, fontSize = FONT_BODY, textColor = theme.text, wrapMode = .None},
		)
		icon_element(textures, "external-link", hovered ? .White : .Muted, 14 * d)
	}
}

setup_key_field :: proc(id, placeholder: string, view: View, d: f32) {
	_ = hover(clay.ID(id), .Text)
	if clay.UI(clay.ID(id))(
	{
		layout = {
			sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(42 * d)},
			padding = {left = u16(14 * d), right = u16(14 * d)},
			childAlignment = {y = .Center},
		},
		backgroundColor = theme.bg,
		cornerRadius = clay.CornerRadiusAll(10 * d),
	},
	) {
		if len(view.input) > 0 || view.input_active {
			input_text(view)
		} else {
			clay.Text(
				placeholder,
				{fontSize = FONT_BODY, textColor = theme.muted, wrapMode = .None},
			)
		}
	}
	if len(view.setup_error) > 0 {
		if clay.UI()(
		{
			layout = {
				sizing = {width = clay.SizingGrow()},
				padding = {
					left = u16(12 * d),
					right = u16(12 * d),
					top = u16(9 * d),
					bottom = u16(9 * d),
				},
			},
			backgroundColor = theme.bg,
			cornerRadius = clay.CornerRadiusAll(8 * d),
		},
		) {
			clay.Text(
				view.setup_error,
				{
					fontId = FONT_MEDIUM,
					fontSize = FONT_CAPTION,
					textColor = theme.text,
					wrapMode = .Words,
				},
			)
		}
	}
}

setup_step :: proc(
	kind: Setup_Step_Kind,
	number, title, detail: string,
	view: View,
	textures: ^Textures,
	d: f32,
) {
	if clay.UI()(
	{
		layout = {
			sizing = {width = clay.SizingGrow()},
			childGap = u16(12 * d),
			childAlignment = {y = .Top},
		},
	},
	) {
		setup_step_badge(number, d)
		if clay.UI()(
		{
			layout = {
				layoutDirection = .TopToBottom,
				sizing = {width = clay.SizingGrow()},
				childGap = u16(8 * d),
			},
		},
		) {
			if detail != "" {
				if clay.UI()({layout = {layoutDirection = .TopToBottom, childGap = u16(3 * d)}}) {
					clay.Text(
						title,
						{fontId = FONT_MEDIUM, fontSize = FONT_BODY, textColor = theme.text},
					)
					clay.Text(
						detail,
						{fontSize = FONT_CAPTION, textColor = theme.muted, wrapMode = .Words},
					)
				}
			} else {
				clay.Text(
					title,
					{fontId = FONT_MEDIUM, fontSize = FONT_BODY, textColor = theme.text},
				)
			}
			switch kind {
			case .Dashboard:
				setup_link_button("setup_dashboard", "Open Spotify Dashboard", textures, d)
			case .Soloist_Dashboard:
				setup_link_button("soloist_dashboard", "Open Soloist Dashboard", textures, d)
			case .Redirect:
				hovered := hover(clay.ID("setup_redirect"))
				if clay.UI(clay.ID("setup_redirect"))(
				{
					layout = {
						sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(40 * d)},
						padding = {left = u16(14 * d), right = u16(14 * d)},
						childAlignment = {y = .Center},
						childGap = u16(8 * d),
					},
					backgroundColor = hovered ? theme.hover : theme.bg,
					cornerRadius = clay.CornerRadiusAll(10 * d),
				},
				) {
					clay.Text(
						oauth.WEB_REDIRECT_URI,
						{
							fontId = FONT_NUMERIC,
							fontSize = FONT_CAPTION,
							textColor = theme.text,
							wrapMode = .None,
						},
					)
					if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
					icon_element(textures, "copy", hovered ? .White : .Muted, 16 * d)
				}
			case .Client_ID:
				setup_key_field("setup_field", "Paste the 32-character Client ID", view, d)
			case .Soloist_Key:
				setup_key_field("soloist_field", "Paste your Soloist API key", view, d)
			}
		}
	}
}

setup_screen :: proc(view: View, textures: ^Textures, d: f32) {
	if clay.UI()(
	{
		layout = {
			layoutDirection = .TopToBottom,
			sizing = {width = clay.SizingGrow({max = 500 * d})},
			padding = clay.PaddingAll(u16(28 * d)),
			childGap = u16(22 * d),
		},
		backgroundColor = theme.panel,
		cornerRadius = clay.CornerRadiusAll(18 * d),
	},
	) {
		setup_card_header(
			textures,
			"Connect your Spotify app",
			"Create a personal developer app and paste its Client ID.",
			d,
		)
		if clay.UI()(
		{
			layout = {
				layoutDirection = .TopToBottom,
				sizing = {width = clay.SizingGrow()},
				childGap = u16(18 * d),
			},
		},
		) {
			setup_step(
				.Dashboard,
				"1",
				"Create an app in Spotify Dashboard",
				`Click "Create app". Name and description can be anything.`,
				view,
				textures,
				d,
			)
			setup_step(
				.Redirect,
				"2",
				"Add Redirect URI and save",
				`Paste under "Redirect URIs", click Add, accept the terms, and Save.`,
				view,
				textures,
				d,
			)
			setup_step(
				.Client_ID,
				"3",
				"Paste the Client ID",
				`Open your new app and copy its "Client ID" here.`,
				view,
				textures,
				d,
			)
		}
		sign_in_button("setup_save", "Save and Continue", d, grow = true)
	}
}

setup_step_badge :: proc(number: string, d: f32) {
	if clay.UI()(
	{
		layout = {
			sizing = {width = clay.SizingFixed(24 * d), height = clay.SizingFixed(24 * d)},
			childAlignment = {x = .Center, y = .Center},
		},
		backgroundColor = theme.badge_bg,
		cornerRadius = clay.CornerRadiusAll(12 * d),
	},
	) {
		clay.Text(
			number,
			{
				fontId = FONT_MEDIUM,
				fontSize = FONT_CAPTION,
				textColor = theme.badge_text,
				userData = &LABEL_INK_BOUNDS,
			},
		)
	}
}

soloist_secondary_button :: proc(id, label: string, d: f32) {
	hovered := hover(clay.ID(id))
	if clay.UI(clay.ID(id))(
	{
		layout = {
			sizing = {width = clay.SizingFit(), height = clay.SizingFixed(34 * d)},
			padding = {left = u16(14 * d), right = u16(14 * d)},
			childAlignment = {x = .Center, y = .Center},
		},
		backgroundColor = hovered ? theme.hover : theme.pill,
		cornerRadius = clay.CornerRadiusAll(17 * d),
	},
	) {
		clay.Text(label, {fontSize = FONT_BODY, textColor = hovered ? theme.text : theme.muted})
	}
}

@(rodata)
SOLOIST_COPY := [soloist.Status]struct {
	title, subtitle: string,
} {
	.Missing_Key  = {
		"Set up local playback",
		"spoti plays audio through Spotify Soloist, Spotify's official local player.",
	},
	.Downloading  = {
		"Downloading Spotify Soloist",
		"Fetching the official Soloist runtime from Spotify.",
	},
	.Starting     = {"Starting Spotify Soloist", "Launching local playback engine…"},
	.Waiting_Pair = {
		"Pair once in Spotify",
		"Select this device in Connect from any Spotify app.",
	},
	.Ready        = {"Playback settings", "Soloist is running  •  updates automatically"},
	.Error        = {"Local playback unavailable", "Could not start Spotify Soloist."},
	.Disabled     = {
		"Local playback unsupported",
		"Spotify Soloist is not available on this platform. You can still control other Spotify Connect devices.",
	},
}

soloist_setup_screen :: proc(view: View, textures: ^Textures, d: f32) {
	if clay.UI()(
	{
		layout = {
			layoutDirection = .TopToBottom,
			sizing = {width = clay.SizingGrow(), height = clay.SizingGrow()},
			padding = clay.PaddingAll(u16(32 * d)),
			childAlignment = {x = .Center, y = .Center},
		},
	},
	) {
		if clay.UI()(
		{
			layout = {
				layoutDirection = .TopToBottom,
				sizing = {width = clay.SizingGrow({max = 500 * d})},
				padding = clay.PaddingAll(u16(28 * d)),
				childGap = u16(20 * d),
			},
			backgroundColor = theme.panel,
			cornerRadius = clay.CornerRadiusAll(18 * d),
		},
		) {
			status := view.soloist_edit_key ? soloist.Status.Missing_Key : view.soloist_status
			title, subtitle := SOLOIST_COPY[status].title, SOLOIST_COPY[status].subtitle
			if status == .Ready && len(view.soloist_version) > 0 {
				subtitle = fmt.tprintf(
					"Soloist %s  •  updates automatically",
					view.soloist_version,
				)
			} else if status == .Error && len(view.soloist_error) > 0 {
				subtitle = view.soloist_error
			}
			setup_card_header(textures, title, subtitle, d)

			#partial switch status {
			case .Missing_Key:
				if clay.UI()(
				{
					layout = {
						layoutDirection = .TopToBottom,
						sizing = {width = clay.SizingGrow()},
						childGap = u16(18 * d),
					},
				},
				) {
					setup_step(
						.Soloist_Dashboard,
						"1",
						"Generate a Soloist API key",
						"",
						view,
						textures,
						d,
					)
					setup_step(.Soloist_Key, "2", "Paste your API key", "", view, textures, d)
				}
				sign_in_button("soloist_save", "Download and Start", d, grow = true)
			case .Waiting_Pair:
				if clay.UI()(
				{
					layout = {
						sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(46 * d)},
						padding = {left = u16(14 * d), right = u16(14 * d)},
						childGap = u16(10 * d),
						childAlignment = {y = .Center},
					},
					backgroundColor = theme.bg,
					cornerRadius = clay.CornerRadiusAll(10 * d),
				},
				) {
					icon_element(textures, "speaker", .Green, 18 * d)
					clay.Text(
						"spoti",
						{
							fontId = FONT_MEDIUM,
							fontSize = FONT_BODY,
							textColor = theme.text,
							wrapMode = .None,
						},
					)
					if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
					clay.Text(
						"Waiting to connect…",
						{fontSize = FONT_CAPTION, textColor = theme.muted, wrapMode = .None},
					)
				}
			case .Downloading:
				ratio := f32(0)
				if view.soloist_total > 0 {
					ratio = clamp(f32(view.soloist_downloaded) / f32(view.soloist_total), 0, 1)
				}
				if clay.UI()(
				{
					layout = {
						layoutDirection = .TopToBottom,
						sizing = {width = clay.SizingGrow()},
						childGap = u16(8 * d),
					},
				},
				) {
					if clay.UI()(
					{
						layout = {
							sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(8 * d)},
						},
						backgroundColor = theme.bg,
						cornerRadius = clay.CornerRadiusAll(4 * d),
					},
					) {
						if ratio > 0 {
							if clay.UI()(
							{
								layout = {
									sizing = {
										width = clay.SizingPercent(ratio),
										height = clay.SizingGrow(),
									},
								},
								backgroundColor = theme.green,
								cornerRadius = clay.CornerRadiusAll(4 * d),
							},
							) {}
						}
					}
					progress_text := "Connecting to Spotify CDN…"
					if view.soloist_total > 0 {
						progress_text = fmt.tprintf(
							"%.1f / %.1f MB",
							f64(view.soloist_downloaded) / (1024 * 1024),
							f64(view.soloist_total) / (1024 * 1024),
						)
					} else if view.soloist_downloaded > 0 {
						progress_text = fmt.tprintf(
							"%.1f MB downloaded",
							f64(view.soloist_downloaded) / (1024 * 1024),
						)
					}
					clay.Text(progress_text, {fontSize = FONT_CAPTION, textColor = theme.muted})
				}
			case .Ready:
				if clay.UI()(
				{
					layout = {
						sizing = {width = clay.SizingGrow()},
						childGap = u16(8 * d),
						childAlignment = {y = .Center},
					},
				},
				) {
					clay.Text(
						"Audio quality",
						{fontId = FONT_MEDIUM, fontSize = FONT_BODY, textColor = theme.text},
					)
					if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
					panel_chip("Very High", 0, !view.soloist_lossless, d, "soloist_quality")
					panel_chip("Lossless", 1, view.soloist_lossless, d, "soloist_quality")
				}
			case .Error:
				sign_in_button("soloist_retry", "Try Again", d, grow = true)
			}

			show_change := status == .Waiting_Pair || status == .Ready || status == .Error
			show_done := view.soloist_status == .Ready || view.soloist_status == .Disabled
			if show_change || show_done {
				if clay.UI()(
				{
					layout = {
						sizing = {width = clay.SizingGrow()},
						childGap = u16(8 * d),
						childAlignment = {x = .Right, y = .Center},
					},
				},
				) {
					if show_change {
						soloist_secondary_button("soloist_change_key", "Change API Key", d)
					}
					if show_done {
						soloist_secondary_button(
							"soloist_skip",
							view.soloist_edit_key ? "Cancel" : "Done",
							d,
						)
					}
				}
			}
		}
	}
}

sign_in_button :: proc(id, label: string, d: f32, grow := false) {
	if clay.UI(clay.ID(id))(
	{
		layout = {
			sizing = {
				width = grow ? clay.SizingGrow() : clay.SizingFit(),
				height = clay.SizingFixed(40 * d),
			},
			padding = {left = u16(20 * d), right = u16(20 * d)},
			childAlignment = {x = .Center, y = .Center},
		},
		backgroundColor = hover(clay.ID(id)) ? theme.hero_hover : theme.green,
		cornerRadius = clay.CornerRadiusAll(20 * d),
	},
	) {
		// Spotify green keeps dark text in both themes, like the hero play icon.
		clay.Text(
			label,
			{fontId = FONT_SEMIBOLD, fontSize = FONT_BODY, textColor = {18, 18, 18, 255}},
		)
	}
}

layout :: proc(
	view: View,
	client: ^library.Client,
	app_state: ^State,
	filter: library.Kind,
	textures: ^Textures,
	fx: ^Button_Fx_Ctx,
	sidebar_width, viewport_width, viewport_height, card_text_height, dt, d: f32,
	ui_state: ^ui.State,
	hero_cache: ^Hero_Cache = nil,
	sidebar_target: f32 = 0,
) -> (
	clay.ClayArray(clay.RenderCommand),
	Frame_Visible,
) {
	visible: Frame_Visible
	clay.SetLayoutDimensions({viewport_width, viewport_height})
	clay.BeginLayout()
	layout_cursor = .Default
	show_sign_in :=
		client.state == .Missing_Client_ID ||
		client.state == .Sign_In_Failed ||
		view.auth_prompt != nil
	if show_sign_in || view.soloist_setup {
		if clay.UI()(
		{
			layout = {
				layoutDirection = .TopToBottom,
				sizing = {width = clay.SizingGrow(), height = clay.SizingGrow()},
				childAlignment = {x = .Center, y = .Center},
			},
		},
		) {
			if show_sign_in {
				sign_in_screen(client.state, view, textures, d)
			} else {
				soloist_setup_screen(view, textures, d)
			}
			toast_banner(view, d)
		}
	} else if clay.UI()(
	{
		layout = {
			layoutDirection = .TopToBottom,
			// Page minimum sizes must not expand the shared toolbar and player.
			sizing = {
				width = clay.SizingFixed(viewport_width),
				height = clay.SizingFixed(viewport_height),
			},
		},
	},
	) {
		top_bar(view, textures, fx, d)
		detail_rows_shown, queue_rows_shown: bool
		if clay.UI()(
		{layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingGrow()}}},
		) {
			library_tabs := LIBRARY_TABS
			library_labels := LIBRARY_TAB_LABELS
			search_tabs := SEARCH_TABS
			search_labels := SEARCH_TAB_LABELS
			page := &client.pages[filter]
			tabs := library_tabs[:]
			labels := library_labels[:]
			active := filter
			if view.search_mode {
				page = &client.search_pages[view.search_kind]
				tabs = search_tabs[:]
				labels = search_labels[:]
				active = view.search_kind
			}
			pane_open := detail_pane_open(client)
			animating := sidebar_target > 0 && abs(sidebar_target - sidebar_width) > 0.5
			settled_sidebar := animating ? sidebar_target : sidebar_width
			sidebar_px := clamp(sidebar_width * d, 0, viewport_width)
			sidebar_logical := sidebar_px / max(d, 1)
			visible.cards = sidebar(
				client,
				app_state,
				ui_state,
				page,
				tabs,
				labels,
				active,
				view.search_mode,
				textures,
				sidebar_logical,
				animating ? settled_sidebar : sidebar_logical,
				viewport_height,
				card_text_height,
				d,
				dt,
				view.drag_active ? view.drop_target : -1,
			)
			gap_width: f32
			if pane_open {
				if viewport_width - sidebar_px >= 6 * d {gap_width = 6 * d}
			} else if view.queue_open {
				gap_width = min(SIDEBAR_EXPANDED_GAP * d, max(0, viewport_width - sidebar_px))
			}
			if gap_width > 0 {
				gap_decl := clay.ElementDeclaration {
					layout = {
						sizing = {width = clay.SizingFixed(gap_width), height = clay.SizingGrow()},
					},
				}
				if pane_open {
					_ = hover(clay.ID("sidebar_handle"), .Resize)
					if clay.UI(clay.ID("sidebar_handle"))(gap_decl) {}
				} else if clay.UI()(gap_decl) {}
			}
			right_width := max(0, viewport_width - sidebar_px - gap_width)
			queue_width := pane_queue_width(right_width, d, pane_open, view.queue_open)
			detail_width := max(0, right_width - queue_width)
			if pane_open && detail_width > 0 {
				// Lay out the detail pane at its settled width behind a horizontal
				// clip during the slide-in so hero and track text never thrash.
				settled_right := max(
					0,
					viewport_width - clamp(settled_sidebar * d, 0, viewport_width) - 6 * d,
				)
				detail_layout_width := max(
					detail_width,
					settled_right - pane_queue_width(settled_right, d, true, view.queue_open),
				)
				detail_clipped := detail_width < detail_layout_width - 1
				if clay.UI()(
				{
					layout = {
						sizing = {
							width = clay.SizingFixed(detail_width),
							height = clay.SizingGrow(),
						},
					},
					clip = detail_clipped ? clay.ClipElementConfig{horizontal = true} : {},
				},
				) {
					if detail_page(
						   view,
						   client,
						   textures,
						   fx,
						   detail_layout_width,
						   viewport_height,
						   card_text_height,
						   dt,
						   d,
						   ui_state,
						   &visible,
						   hero_cache,
					   ) &&
					   !detail_clipped {
						detail_rows_shown = true
					}
				}
			}
			if view.queue_open && queue_width > 0 {
				queue_clipped := animating && queue_width < QUEUE_WIDTH * d - 1
				queue_layout_width := queue_clipped ? QUEUE_WIDTH * d : queue_width
				if clay.UI()(
				{
					layout = {
						sizing = {
							width = clay.SizingFixed(queue_width),
							height = clay.SizingGrow(),
						},
					},
					clip = queue_clipped ? clay.ClipElementConfig{horizontal = true} : {},
				},
				) {
					visible.queue = queue_panel(
						view,
						textures,
						fx,
						queue_layout_width,
						viewport_height,
						d,
						ui_state,
					)
				}
				queue_rows_shown = !queue_clipped
			}
		}
		// Breathing room between the content row and the player bar.
		if clay.UI()(
		{
			layout = {
				sizing = {
					width = clay.SizingGrow(),
					height = clay.SizingFixed(SIDEBAR_EXPANDED_GAP * d),
				},
			},
		},
		) {}
		player_bar(view, textures, fx, ui_state, viewport_width, d)
		scrollbar("library_grid", "library_scrollbar", d)
		if detail_rows_shown {scrollbar("detail_rows", "detail_scrollbar", d)}
		if queue_rows_shown {scrollbar("queue_rows", "queue_scrollbar", d)}
		context_menu(view.menu, textures, ui_state, viewport_width, viewport_height, d)
		device_panel(view, textures, d)
		drag_ghost(view, d)
		toast_banner(view, d)
		autoscroll_indicator(view, textures, d)
	}
	return clay.EndLayout(dt), visible
}
