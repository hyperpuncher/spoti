// Right-click menu for library cards and track rows.
package main

import "core:fmt"
import "core:strings"
import library "spotify/library"
import ui "ui"
import clay "vendor/clay"
import sdl "vendor:sdl3"

MENU_ITEMS_MAX :: 7

SPOTI_REPO_URL :: "https://github.com/hyperpuncher/spoti"

Menu_Item :: enum {
	Pin,
	Unpin,
	Copy_Link,
	Open_In_Spotify,
	Play,
	Add_To_Queue,
	Save_Album,
	Remove_Album,
	Save_Track,
	Remove_Saved_Track,
	Song_Radio,
	Add_To_Playlist,
	Remove_From_Playlist,
	Local_Playback,
	Sign_Out,
	Change_Client_ID,
	Open_Source,
	Sort_Option,
}

Menu_Spec :: struct {
	label:       string,
	icon:        string,
	destructive: bool,
}

@(rodata)
MENU_SPECS := [Menu_Item]Menu_Spec {
	.Pin                  = {"Pin", "pin-filled", false},
	.Unpin                = {"Unpin", "pin-off", false},
	.Copy_Link            = {"Copy Link", "link", false},
	.Open_In_Spotify      = {"Open in Spotify", "external-link", false},
	.Play                 = {"Play", "play-filled", false},
	.Add_To_Queue         = {"Add to Queue", "list-music", false},
	.Save_Album           = {"Save to Library", "circle-plus", false},
	.Remove_Album         = {"Remove from Library", "circle-minus", true},
	.Save_Track           = {"Save to Liked Songs", "circle-plus", false},
	.Remove_Saved_Track   = {"Remove from Liked Songs", "circle-minus", true},
	.Song_Radio           = {"Go to Song Radio", "radio", false},
	.Add_To_Playlist      = {"Add to Playlist", "list-plus", false},
	.Remove_From_Playlist = {"Remove from Playlist", "circle-minus", true},
	.Local_Playback       = {"Playback Settings", "speaker", false},
	.Sign_Out             = {"Sign Out", "log-out", true},
	.Change_Client_ID     = {"Change Client ID", "key-round", false},
	.Open_Source          = {"Source", "code-xml", false},
	.Sort_Option          = {"", "check", false},
}

Menu_Entry :: struct {
	action:    Menu_Item,
	separator: bool, // subtle hairline divider rendered above this entry
	sort:      Sort, // payload for .Sort_Option entries
	checked:   bool, // shows a green checkmark in the icon slot
}

menu_entry_label :: proc(entry: Menu_Entry) -> string {
	if entry.action == .Sort_Option {return sort_name(entry.sort)}
	return MENU_SPECS[entry.action].label
}

menu_entry_detail :: proc(entry: Menu_Entry) -> string {
	if entry.action == .Open_Source {return ui.APP_VERSION}
	return ""
}

MENU_PAD :: 5
MENU_ITEM_PAD_X :: 10
MENU_ROW_HEIGHT :: 28
MENU_ROW_GAP :: 1
MENU_SEP_HEIGHT :: 7
MENU_ICON_SIZE :: 14
MENU_ICON_GAP :: 8

Context_Menu :: struct {
	open:         bool,
	anchored:     bool, // re-place below target each frame instead of staying at point
	point:        sdl.FPoint,
	target:       clay.ElementId, // highlighted element while open, or zero
	track:        int, // detail row index, or -1 for cards
	uri:          string, // owned clone of the target
	entries:      [MENU_ITEMS_MAX]Menu_Entry,
	count:        int,
	picker_open:  bool, // the nested add-to-playlist submenu is showing
	picker_items: [dynamic]library.Entry, // reused, owned; the editable playlists
}

free_context_menu :: proc(menu: ^Context_Menu) {
	delete(menu.uri)
	delete(menu.picker_items)
	menu^ = {}
}

set_menu :: proc(menu: ^Context_Menu, entries: []Menu_Entry) {
	assert(len(entries) <= MENU_ITEMS_MAX)
	copy(menu.entries[:], entries)
	menu.count = len(entries)
}

@(private)
menu_text_width :: proc(state: ^ui.State, text: string, d: f32) -> f32 {
	if state != nil {
		if measured, _ := ui.text_size(state, text, f32(FONT_BODY) * d); measured > 0 {
			return measured
		}
	}
	return f32(len(text)) * 7 * d
}

context_menu_metrics :: proc(
	menu: ^Context_Menu,
	state: ^ui.State,
	d: f32,
) -> (
	width, height: f32,
) {
	if menu.count <= 0 {return}
	widest: f32
	separators := 0
	for entry, index in menu.entries[:menu.count] {
		if index > 0 && entry.separator {separators += 1}
		w := menu_text_width(state, menu_entry_label(entry), d)
		if entry.action == .Add_To_Playlist {
			w += f32(2 * MENU_ICON_GAP + MENU_ICON_SIZE) * d
		} else if detail := menu_entry_detail(entry); detail != "" {
			w += f32(2 * MENU_ICON_GAP) * d + menu_text_width(state, detail, d)
		}
		widest = max(widest, w)
	}
	width = widest + f32(2 * (MENU_PAD + MENU_ITEM_PAD_X) + MENU_ICON_SIZE + MENU_ICON_GAP) * d
	children := menu.count + separators
	height =
		f32(
			2 * MENU_PAD +
			menu.count * MENU_ROW_HEIGHT +
			separators * MENU_SEP_HEIGHT +
			max(0, children - 1) * MENU_ROW_GAP,
		) *
		d
	return
}

// Keep the menu on screen: flip it left or up when its normal anchor would
// cross the viewport edge.
place_context_menu :: proc(
	menu: ^Context_Menu,
	state: ^ui.State,
	viewport_width, viewport_height, d: f32,
) -> (
	x, y: f32,
) {
	width, height := context_menu_metrics(menu, state, d)
	point := menu.point
	if menu.anchored && menu.target.id != 0 {
		if data := clay.GetElementData(menu.target); data.found {
			point = {data.boundingBox.x, data.boundingBox.y + data.boundingBox.height + 4 * d}
		}
	}
	x = point.x
	if x + width > viewport_width {x -= width}
	x = clamp(x, 0, max(0, viewport_width - width))
	y = point.y
	if y + height > viewport_height {y -= height}
	y = clamp(y, 0, max(0, viewport_height - height))
	return
}

// Row index of the add-to-playlist action, or -1 when the menu has none.
menu_add_index :: proc(menu: ^Context_Menu) -> int {
	for entry, index in menu.entries[:menu.count] {
		if entry.action == .Add_To_Playlist {return index}
	}
	return -1
}

menu_targets :: proc(menu: ^Context_Menu, id: clay.ElementId, uri: string = "") -> bool {
	if menu == nil || !menu.open || menu.target.id == 0 || menu.target.id != id.id {return false}
	return uri == "" || menu.uri == uri
}

open_context_menu :: proc(
	menu: ^Context_Menu,
	point: sdl.FPoint,
	uri: string = "",
	track: int = -1,
	target: clay.ElementId = {},
	anchored: bool = false,
) {
	free_context_menu(menu)
	menu.open = true
	menu.anchored = anchored
	menu.point = point
	menu.target = target
	menu.track = track
	menu.uri = strings.clone(uri)
}

open_card_menu :: proc(menu: ^Context_Menu, point: sdl.FPoint, uri: string, pinned: bool) {
	open_context_menu(menu, point, uri)
	set_menu(
		menu,
		[]Menu_Entry {
			{action = pinned ? .Unpin : .Pin},
			{action = .Copy_Link, separator = true},
			{action = .Open_In_Spotify},
		},
	)
}

open_track_menu :: proc(
	menu: ^Context_Menu,
	point: sdl.FPoint,
	track: int,
	uri: string,
	removable: bool = false,
	in_liked: bool = false,
) {
	open_context_menu(menu, point, uri, track, clay.ID("track_row", u32(track)))
	set_menu(
		menu,
		[]Menu_Entry {
			{action = .Play},
			{action = .Add_To_Queue},
			{action = .Song_Radio},
			{action = in_liked ? .Remove_Saved_Track : .Save_Track, separator = true},
			{action = removable ? .Remove_From_Playlist : .Add_To_Playlist},
			{action = .Copy_Link, separator = true},
			{action = .Open_In_Spotify},
		},
	)
}

// Search and queue tracks can be queued, added to a playlist, or opened
// without a network lookup.
open_link_menu :: proc(
	menu: ^Context_Menu,
	point: sdl.FPoint,
	uri: string,
	target: clay.ElementId = {},
) {
	open_context_menu(menu, point, uri, target = target)
	if strings.has_prefix(uri, "spotify:track:") {
		set_menu(
			menu,
			[]Menu_Entry {
				{action = .Add_To_Queue},
				{action = .Song_Radio},
				{action = .Save_Track, separator = true},
				{action = .Add_To_Playlist},
				{action = .Copy_Link, separator = true},
				{action = .Open_In_Spotify},
			},
		)
	} else if strings.has_prefix(uri, "spotify:album:") {
		set_menu(
			menu,
			[]Menu_Entry {
				{action = .Add_To_Queue},
				{action = .Add_To_Playlist, separator = true},
				{action = .Copy_Link, separator = true},
				{action = .Open_In_Spotify},
			},
		)
	} else {
		set_menu(menu, []Menu_Entry{{action = .Copy_Link}, {action = .Open_In_Spotify}})
	}
}

open_release_menu :: proc(menu: ^Context_Menu, point: sdl.FPoint, uri: string, saved: bool) {
	open_context_menu(menu, point, uri)
	set_menu(
		menu,
		[]Menu_Entry {
			{action = .Play},
			{action = .Add_To_Queue},
			{action = saved ? .Remove_Album : .Save_Album, separator = true},
			{action = .Add_To_Playlist},
			{action = .Copy_Link, separator = true},
			{action = .Open_In_Spotify},
		},
	)
}

open_account_menu :: proc(menu: ^Context_Menu) {
	open_context_menu(menu, {}, target = clay.ID("toolbar_account"), anchored = true)
	set_menu(
		menu,
		[]Menu_Entry {
			{action = .Local_Playback},
			{action = .Change_Client_ID},
			{action = .Open_Source},
			{action = .Sign_Out, separator = true},
		},
	)
}

open_sort_menu :: proc(menu: ^Context_Menu, kind: library.Kind, current: Sort) {
	open_context_menu(menu, {}, target = clay.ID("sort_button"), anchored = true)
	entries: [len(Sort)]Menu_Entry
	count := 0
	allowed := ALLOWED_SORTS[kind]
	for sort in SORT_MENU_ORDER {
		if sort not_in allowed {continue}
		entries[count] = {
			action  = .Sort_Option,
			sort    = sort,
			checked = sort == current,
		}
		count += 1
	}
	set_menu(menu, entries[:count])
}

context_menu :: proc(
	menu: ^Context_Menu,
	textures: ^Textures,
	state: ^ui.State,
	viewport_width, viewport_height, d: f32,
) {
	if menu == nil || !menu.open {return}
	x, y := place_context_menu(menu, state, viewport_width, viewport_height, d)
	if clay.UI(clay.ID("context_menu"))(
	{
		layout = {
			layoutDirection = .TopToBottom,
			sizing = {width = clay.SizingFit(), height = clay.SizingFit()},
			padding = clay.PaddingAll(u16(MENU_PAD * d)),
			childGap = u16(MENU_ROW_GAP * d),
		},
		floating = {offset = {x, y}, zIndex = 10, attachTo = .Root},
		backgroundColor = theme.panel,
		cornerRadius = clay.CornerRadiusAll(8 * d),
	},
	) {
		for entry, index in menu.entries[:menu.count] {
			spec := MENU_SPECS[entry.action]
			if index > 0 && entry.separator {
				if clay.UI()(
				{
					layout = {
						sizing = {
							width = clay.SizingGrow(),
							height = clay.SizingFixed(MENU_SEP_HEIGHT * d),
						},
						padding = {left = u16(8 * d), right = u16(8 * d)},
						childAlignment = {y = .Center},
					},
				},
				) {
					if clay.UI()(
					{
						layout = {
							sizing = {
								width = clay.SizingGrow(),
								height = clay.SizingFixed(max(1, d)),
							},
						},
						backgroundColor = theme.hover,
					},
					) {}
				}
			}
			hovered := hover(clay.ID("menu_item", u32(index)))
			icon_tint :=
				spec.destructive ? Icon_Tint.Danger : hovered ? Icon_Tint.White : Icon_Tint.Muted
			if clay.UI(clay.ID("menu_item", u32(index)))(
			{
				layout = {
					sizing = {
						width = clay.SizingGrow(),
						height = clay.SizingFixed(MENU_ROW_HEIGHT * d),
					},
					padding = {left = u16(MENU_ITEM_PAD_X * d), right = u16(MENU_ITEM_PAD_X * d)},
					childGap = u16(MENU_ICON_GAP * d),
					childAlignment = {y = .Center},
				},
				backgroundColor = hovered ? theme.hover : clay.Color{},
				cornerRadius = clay.CornerRadiusAll(5 * d),
			},
			) {
				icon_name := entry.action == .Sort_Option && !entry.checked ? "" : spec.icon
				menu_icon_slot(textures, icon_name, entry.checked ? .Green : icon_tint, d)
				clay.Text(
					menu_entry_label(entry),
					{
						fontSize = FONT_BODY,
						textColor = spec.destructive ? theme.danger : entry.checked ? theme.green : theme.text,
						wrapMode = .None,
					},
				)
				if entry.action == .Add_To_Playlist {
					if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
					menu_icon_slot(
						textures,
						"chevron-right",
						hovered || menu.picker_open ? .White : .Muted,
						d,
					)
				} else if detail := menu_entry_detail(entry); detail != "" {
					if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
					clay.Text(
						detail,
						{fontSize = FONT_BODY, textColor = theme.muted, wrapMode = .None},
					)
				}
			}
		}
	}
	if menu.picker_open {playlist_picker(menu, d, viewport_width, viewport_height)}
}

@(private)
menu_icon_slot :: proc(textures: ^Textures, name: string, tint: Icon_Tint, d: f32) {
	if clay.UI()(
	{
		layout = {
			sizing = {
				width = clay.SizingFixed(MENU_ICON_SIZE * d),
				height = clay.SizingFixed(MENU_ICON_SIZE * d),
			},
			childAlignment = {x = .Center, y = .Center},
		},
	},
	) {
		if name != "" {icon_element(textures, name, tint, MENU_ICON_SIZE * d)}
	}
}

PICKER_WIDTH :: 260
PICKER_ROW :: 30
PICKER_MAX_HEIGHT :: 360

// The playlists the account can add items to: owned or collaborative. Before
// the account id arrives every loaded playlist is offered, and a pick that
// turns out non-editable simply answers 403.
rebuild_picker_items :: proc(menu: ^Context_Menu, client: ^library.Client) {
	clear(&menu.picker_items)
	for entry in client.pages[.Playlists].items {
		if !strings.has_prefix(entry.uri, "spotify:playlist:") {continue}
		editable := len(client.me_id) == 0 || entry.owner_id == client.me_id || entry.collaborative
		if editable {append(&menu.picker_items, entry)}
	}
}

// Nested submenu of the track menu: the playlists the account can add items
// to. It opens beside the add-to-playlist row and scrolls when the list is
// taller than the panel.
playlist_picker :: proc(menu: ^Context_Menu, d, viewport_width, viewport_height: f32) {
	add_index := menu_add_index(menu)
	if add_index < 0 {return}
	menu_box := clay.GetElementData(clay.ID("context_menu")).boundingBox
	add_box := clay.GetElementData(clay.ID("menu_item", u32(add_index))).boundingBox
	picker_width := PICKER_WIDTH * d
	picker_x := menu_box.x + menu_box.width + 4 * d
	if picker_x + picker_width > viewport_width {
		picker_x = menu_box.x - picker_width - 4 * d
	}
	picker_x = clamp(picker_x, 0, max(0, viewport_width - picker_width))
	rows := f32(len(menu.picker_items))
	panel_height := rows == 0 ? 44 * d : min(rows * PICKER_ROW * d + 12 * d, PICKER_MAX_HEIGHT * d)
	picker_y := add_box.y
	if picker_y + panel_height > viewport_height {picker_y -= panel_height}
	picker_y = clamp(picker_y, 0, max(0, viewport_height - panel_height))
	if clay.UI(clay.ID("playlist_picker_panel"))(
	{
		layout = {
			layoutDirection = .TopToBottom,
			sizing = {
				width = clay.SizingFixed(picker_width),
				height = clay.SizingFixed(panel_height),
			},
			padding = clay.PaddingAll(u16(6 * d)),
		},
		floating = {offset = {picker_x, picker_y}, zIndex = 11, attachTo = .Root},
		backgroundColor = theme.panel,
		cornerRadius = clay.CornerRadiusAll(8 * d),
	},
	) {
		if rows == 0 {
			clay.Text(
				"No playlists you can edit",
				{fontSize = FONT_CAPTION, textColor = theme.muted},
			)
			return
		}
		if clay.UI(clay.ID("playlist_picker"))(
		{
			layout = {
				layoutDirection = .TopToBottom,
				sizing = {width = clay.SizingGrow(), height = clay.SizingGrow()},
				childGap = u16(2 * d),
			},
			clip = {vertical = true, childOffset = scroll_offset()},
		},
		) {
			gap := f32(u16(2 * d))
			visible := scroll_items(
				"playlist_picker",
				len(menu.picker_items),
				1,
				(PICKER_ROW - 2) * d + gap,
				panel_height,
			)
			list_spacer(visible.before - gap)
			for index in visible.first ..< visible.last {
				entry := menu.picker_items[index]
				hovered := hover(clay.ID("picker_item", u32(index)))
				if clay.UI(clay.ID("picker_item", u32(index)))(
				{
					layout = {
						sizing = {
							width = clay.SizingGrow(),
							height = clay.SizingFixed((PICKER_ROW - 2) * d),
						},
						padding = {left = u16(8 * d), right = u16(8 * d)},
						childGap = u16(8 * d),
						childAlignment = {y = .Center},
					},
					backgroundColor = hovered ? theme.hover : clay.Color{},
					cornerRadius = clay.CornerRadiusAll(5 * d),
				},
				) {
					if clay.UI()(
					{
						layout = {
							sizing = {width = clay.SizingGrow()},
							childGap = u16(8 * d),
							childAlignment = {y = .Center},
						},
						clip = {horizontal = true},
					},
					) {
						clay.Text(
							entry.name,
							{fontSize = FONT_BODY, textColor = theme.text, wrapMode = .None},
						)
						if len(entry.subtitle) > 0 {
							clay.Text(
								entry.subtitle,
								{
									fontSize = FONT_CAPTION,
									textColor = theme.muted,
									wrapMode = .None,
								},
							)
						}
					}
				}
			}
			list_spacer(visible.after - gap)
		}
	}
}

DEVICE_ROW :: 54

// Connect device panel: the fetched devices with the active one checked.
// It floats above the footer speaker button; a pick transfers playback.
// Boxes are one frame old, like every other floating panel.
device_panel :: proc(view: View, textures: ^Textures, d: f32) {
	if !view.device_open {return}
	rows := view.device_rows
	panel_height :=
		len(rows) == 0 ? 64 * d : min(f32(len(rows)) * DEVICE_ROW * d + 12 * d, PICKER_MAX_HEIGHT * d)
	anchor := clay.GetElementData(clay.ID("footer_devices")).boundingBox
	panel_x := anchor.x + anchor.width - PICKER_WIDTH * d
	panel_y := anchor.y - panel_height - 8 * d
	if clay.UI(clay.ID("device_panel"))(
	{
		layout = {
			layoutDirection = .TopToBottom,
			sizing = {
				width = clay.SizingFixed(PICKER_WIDTH * d),
				height = clay.SizingFixed(panel_height),
			},
			padding = clay.PaddingAll(u16(6 * d)),
		},
		floating = {offset = {panel_x, panel_y}, zIndex = 11, attachTo = .Root},
		backgroundColor = theme.panel,
		cornerRadius = clay.CornerRadiusAll(8 * d),
	},
	) {
		if len(rows) == 0 {
			label :=
				view.device_loading ? "Finding devices…" : view.device_error ? "Could not load devices" : "No devices found"
			if clay.UI()(
			{
				layout = {
					sizing = {width = clay.SizingGrow(), height = clay.SizingGrow()},
					padding = {left = u16(10 * d), right = u16(10 * d)},
					childAlignment = {y = .Center},
				},
			},
			) {
				clay.Text(label, {fontSize = FONT_CAPTION, textColor = theme.muted})
			}
			return
		}
		if clay.UI(clay.ID("device_picker"))(
		{
			layout = {
				layoutDirection = .TopToBottom,
				sizing = {width = clay.SizingGrow(), height = clay.SizingGrow()},
				childGap = u16(2 * d),
			},
			clip = {vertical = true, childOffset = scroll_offset()},
		},
		) {
			for device, index in rows {
				hovered := !device.restricted && hover(clay.ID("device_item", u32(index)))
				if clay.UI(clay.ID("device_item", u32(index)))(
				{
					layout = {
						sizing = {
							width = clay.SizingGrow(),
							height = clay.SizingFixed((DEVICE_ROW - 2) * d),
						},
						padding = {left = u16(10 * d), right = u16(10 * d)},
						childGap = u16(10 * d),
						childAlignment = {y = .Center},
					},
					backgroundColor = hovered ? theme.hover : clay.Color{},
					cornerRadius = clay.CornerRadiusAll(5 * d),
				},
				) {
					if device.id == view.active_device {
						icon_element(textures, "check", .White, 14 * d)
					} else if clay.UI()({layout = {sizing = {width = clay.SizingFixed(14 * d)}}}) {
					}
					if clay.UI()(
					{
						layout = {
							layoutDirection = .TopToBottom,
							sizing = {width = clay.SizingGrow()},
							childGap = u16(3 * d),
						},
						clip = {horizontal = true},
					},
					) {
						clay.Text(
							device.name,
							{fontSize = FONT_BODY, textColor = theme.text, wrapMode = .None},
						)
						subtitle := device.restricted ? "restricted" : device.type
						clay.Text(
							subtitle,
							{fontSize = FONT_CAPTION, textColor = theme.muted, wrapMode = .None},
						)
					}
				}
			}
		}
	}
}

// Picks the card or track under a right-click and opens its menu.
open_menu_at :: proc(
	menu: ^Context_Menu,
	client: ^library.Client,
	page: ^library.Page,
	kind: library.Kind,
	visible: Frame_Visible,
	point: sdl.FPoint,
	app_state: ^State,
	release_filter: Release_Filter = .All,
) {
	if client.release_feed.open {
		for index in release_feed_visible_indices(client.release_feed.items[:], release_filter, visible.feed) {
			if !hit_clipped("feed_row", "detail_rows", point, u32(index)) {continue}
			release := &client.release_feed.items[index]
			if link := artist_link_at(
				release.artist_links,
				"feed_artist_link",
				artist_link_id(u32(index), 0),
				point,
			); link != nil {
				open_card_menu(menu, point, link.uri, state_is_pinned(app_state, link.uri))
				return
			}
			open_release_menu(menu, point, release.entry.uri, release_feed_saved(client, release))
			return
		}
	}
	if !client.release_feed.open && client.detail.source == .Artist {
		for group in library.Album_Group {
			section := visible_release_section(visible, group)
			items := library.detail_release_group(&client.detail, group).items[:]
			id := RELEASE_CARD_IDS[group]
			for index in section.first ..< min(section.last, len(items)) {
				if !hit_clipped(id, "detail_rows", point, u32(index)) {continue}
				entry := items[index]
				open_link_menu(menu, point, entry.uri)
				return
			}
		}
		if hit("hero_banner", point) {
			uri := detail_card_uri(client.detail)
			open_card_menu(menu, point, uri, state_is_pinned(app_state, uri))
			return
		}
	}
	for index in visible.tracks.first ..< visible.tracks.last {
		if !hit_clipped("track_row", "detail_rows", point, u32(index)) {continue}
		slot, loaded, _ := library.detail_visual_slot(client.detail, index)
		if !loaded || client.detail.rows[slot].uri == "" {return}
		removable :=
			client.detail.source == .Playlist &&
			(len(client.detail.owner_id) > 0 && client.detail.owner_id == client.me_id ||
					client.detail.collaborative)
		open_track_menu(
			menu,
			point,
			slot,
			client.detail.rows[slot].uri,
			removable,
			in_liked = client.detail.source == .Liked,
		)
		return
	}
	for index in visible.cards.first ..< visible.cards.last {
		if !hit_clipped("card", "library_grid", point, u32(index)) {continue}
		entry := page.items[index]
		if kind == .Tracks {
			open_link_menu(menu, point, entry.uri)
		} else {
			open_card_menu(menu, point, entry.uri, state_is_pinned(app_state, entry.uri))
		}
		return
	}
	menu.open = false
}

// Maps a Spotify URI to its web URL without ever logging it.
spotify_web_url :: proc(uri: string, allocator := context.allocator) -> string {
	// spotify:<kind>:<id> maps to open.spotify.com/<kind>/<id>.
	if !strings.has_prefix(uri, "spotify:") {return ""}
	kind, _, id := strings.partition(uri[len("spotify:"):], ":")
	switch kind {
	case "playlist", "album", "artist", "track", "collection":
	case:
		return ""
	}
	if len(id) == 0 {return ""}
	return fmt.aprintf("https://open.spotify.com/%s/%s", kind, id, allocator = allocator)
}

open_spotify_uri :: proc(uri: string) {
	address := spotify_web_url(uri)
	if len(address) == 0 {return}
	defer delete(address)
	c_address := strings.clone_to_cstring(address)
	defer delete(c_address)
	_ = sdl.OpenURL(c_address)
}

// The link lives only in the clipboard; it is never written to the log.
copy_spotify_uri :: proc(uri: string) -> bool {
	address := spotify_web_url(uri)
	if len(address) == 0 {return false}
	defer delete(address)
	c_address := strings.clone_to_cstring(address)
	defer delete(c_address)
	return sdl.SetClipboardText(c_address)
}
