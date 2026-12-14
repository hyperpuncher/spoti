package main

import "core:fmt"
import "core:time"
import library "spotify/library"
import ui "ui"
import clay "vendor/clay"
import sdl "vendor:sdl3"

FEED_COVER_SIZE :: 168
FEED_ROW_HEIGHT :: FEED_COVER_SIZE + 24

Release_Filter :: enum {
	All,
	Albums,
	Singles,
}

RELEASE_FILTERS :: [3]Release_Filter{.All, .Albums, .Singles}
RELEASE_FILTER_LABELS :: [3]string{"All", "Albums", "Singles"}

release_filter_matches :: proc(kind: string, filter: Release_Filter) -> bool {
	switch filter {
	case .All:
		return true
	case .Albums:
		return kind == "Album" || kind == "EP" || kind == "Compilation"
	case .Singles:
		return kind == "Single"
	}
	return true
}

release_feed_count :: proc(items: []library.New_Release, filter: Release_Filter) -> int {
	if filter == .All {return len(items)}
	count := 0
	for item in items {
		if release_filter_matches(item.kind, filter) {count += 1}
	}
	return count
}

// Returns original item indices for the visible slice of a filtered feed so
// layout, cover prefetch, clicks and right-clicks stay aligned.
release_feed_visible_indices :: proc(
	items: []library.New_Release,
	filter: Release_Filter,
	visible: Visible_Items,
	allocator := context.temp_allocator,
) -> []int {
	if visible.last <= visible.first || len(items) == 0 {return nil}
	first := max(visible.first, 0)
	if filter == .All {
		last := min(visible.last, len(items))
		if last <= first {return nil}
		out := make([]int, last - first, allocator)
		for index in first ..< last {out[index - first] = index}
		return out
	}
	out := make([dynamic]int, 0, visible.last - first, allocator)
	matched := 0
	for item, index in items {
		if !release_filter_matches(item.kind, filter) {continue}
		if matched >= first {append(&out, index)}
		matched += 1
		if matched >= visible.last {break}
	}
	return out[:]
}

feed_filter_at :: proc(point: sdl.FPoint) -> (option: Release_Filter, ok: bool) {
	filters := RELEASE_FILTERS
	for filter, index in filters {
		if hit("feed_filter", point, u32(index)) {return filter, true}
	}
	return .All, false
}

release_age_label :: proc(released_at, now: time.Time) -> string {
	age := time.diff(released_at, now)
	if age < time.Minute {return "just now"}
	unit, step := "minute", time.Minute
	if age >= 24 * time.Hour {
		unit, step = "day", 24 * time.Hour
	} else if age >= time.Hour {
		unit, step = "hour", time.Hour
	}
	count := int(age / step)
	return fmt.tprintf("%d %s%s ago", count, unit, count == 1 ? "" : "s")
}

// Open an album detail under the feed without changing the visible feed or history.
release_feed_open_album :: proc(client: ^library.Client, entry: library.Entry) -> bool {
	source, id, valid := parse_card_uri(entry.uri)
	if !valid || source != .Album {return false}
	was_open := client.release_feed.open
	defer client.release_feed.open = was_open
	return library.open_detail(client, source, id, entry)
}

release_feed_find :: proc(client: ^library.Client, uri: string) -> ^library.New_Release {
	for &release in client.release_feed.items {
		if release.entry.uri == uri {return &release}
	}
	return nil
}

release_feed_saved :: proc(client: ^library.Client, release: ^library.New_Release) -> bool {
	if release.entry.saved {return true}
	for entry in client.pages[.Albums].items {if entry.uri == release.entry.uri {return true}}
	return false
}

release_feed_page :: proc(
	client: ^library.Client,
	filter: Release_Filter,
	textures: ^Textures,
	fx: ^Button_Fx_Ctx,
	width, height, dt, d: f32,
	ui_state: ^ui.State,
	visible: ^Visible_Items,
) {
	feed := &client.release_feed
	now := time.now()
	filtered_count := release_feed_count(feed.items[:], filter)
	if clay.UI()(
	{
		layout = {
			layoutDirection = .TopToBottom,
			sizing = {width = clay.SizingFixed(width), height = clay.SizingGrow()},
			padding = {right = u16(SCROLLBAR_OUTSET * d)},
		},
	},
	) {
		if clay.UI()(
		{
			layout = {
				layoutDirection = .TopToBottom,
				sizing = {width = clay.SizingGrow()},
				padding = clay.PaddingAll(u16(24 * d)),
				childGap = u16(8 * d),
			},
		},
		) {
			clay.Text(
				"What's New",
				{fontId = FONT_BOLD, fontSize = FONT_TITLE, textColor = theme.text},
			)
			clay.Text(
				"Music from artists you follow  •  Last seven days",
				{fontSize = FONT_BODY, textColor = theme.muted},
			)
			if clay.UI()(
			{
				layout = {
					sizing = {width = clay.SizingGrow()},
					padding = {top = u16(4 * d), bottom = u16(2 * d)},
					childGap = u16(8 * d),
					childAlignment = {y = .Center},
				},
			},
			) {
				filters, labels := RELEASE_FILTERS, RELEASE_FILTER_LABELS
				for option, index in filters {
					chip(labels[index], u32(index), filter == option, d, "feed_filter")
				}
			}
			status := ""
			if client.state == .Idle || client.state == .Authorizing {
				status = "Waiting for Spotify…"
			} else if client.state == .Missing_Client_ID || client.state == .Sign_In_Failed {
				status = "Library sign-in is required."
			} else if feed.error == library.PLAYLIST_AUTH_REQUIRED {
				status = "Spotify session approval is required. Sign out and sign in again to reconnect."
			} else if feed.error == 429 {
				status = "Spotify rate limit. Reopen this view after the wait period."
			} else if feed.error != 0 {
				status = "Could not load the feed. Select the bell to retry."
			} else if !feed.done {
				status = "Loading recent music…"
			} else if filtered_count == 0 {
				switch filter {
				case .All:
					status = "No music releases in the last seven days."
				case .Albums:
					status = "No albums in the last seven days."
				case .Singles:
					status = "No singles in the last seven days."
				}
			} else {
				noun := ""
				switch filter {
				case .All:
					noun = filtered_count == 1 ? "release" : "releases"
				case .Albums:
					noun = filtered_count == 1 ? "album" : "albums"
				case .Singles:
					noun = filtered_count == 1 ? "single" : "singles"
				}
				status = fmt.tprintf("%d %s", filtered_count, noun)
			}
			clay.Text(status, {fontSize = FONT_CAPTION, textColor = theme.muted})
		}
		if clay.UI(clay.ID("detail_rows"))(
		{
			layout = {
				layoutDirection = .TopToBottom,
				sizing = {width = clay.SizingGrow(), height = clay.SizingGrow()},
				padding = {left = u16(24 * d), right = u16(24 * d)},
			},
			clip = {horizontal = true, vertical = true, childOffset = scroll_offset()},
		},
		) {
			visible^ = scroll_items("detail_rows", filtered_count, 1, FEED_ROW_HEIGHT * d, height)
			list_spacer(visible.before)
			text_width := max(0, width - (FEED_COVER_SIZE + 80 + SCROLLBAR_OUTSET) * d)
			for index in release_feed_visible_indices(feed.items[:], filter, visible^) {
				release := &feed.items[index]
				entry := &release.entry
				_ = hover(clay.ID("feed_row", u32(index)))
				if clay.UI(clay.ID("feed_row", u32(index)))(
				{
					layout = {
						sizing = {
							width = clay.SizingGrow(),
							height = clay.SizingFixed(FEED_ROW_HEIGHT * d),
						},
						padding = {top = u16(12 * d), bottom = u16(12 * d)},
						childGap = u16(24 * d),
						childAlignment = {y = .Center},
					},
				},
				) {
					cover_element(textures, entry.image, FEED_COVER_SIZE * d, 8 * d)
					if clay.UI()(
					{
						layout = {
							layoutDirection = .TopToBottom,
							sizing = {width = clay.SizingGrow()},
							childGap = u16(8 * d),
						},
					},
					) {
						fitted_text(
							ui_state,
							entry.name,
							text_width,
							{
								fontId = FONT_BOLD,
								fontSize = FONT_SECTION,
								textColor = theme.text,
								wrapMode = .None,
							},
						)
						if clay.UI()({}) {
							artist_links_row(
								ui_state,
								release.artist_links,
								text_width,
								"feed_artist_link",
								artist_link_id(u32(index), 0),
							)
						}
						if clay.UI()(
						{layout = {childGap = u16(6 * d), childAlignment = {y = .Center}}},
						) {
							clay.Text(
								release.kind,
								{fontSize = FONT_CAPTION, textColor = theme.muted},
							)
							clay.Text("•", {fontSize = FONT_CAPTION, textColor = theme.muted})
							clay.Text(
								release_age_label(release.released_at, now),
								{fontSize = FONT_CAPTION, textColor = theme.muted},
							)
						}
						if clay.UI()(
						{layout = {childGap = u16(12 * d), childAlignment = {y = .Center}}},
						) {
							round_play_button(
								"feed_play",
								"play-filled",
								textures,
								fx,
								d,
								36,
								15,
								theme.text,
								theme.footer_hover,
								index = u32(index),
							)
							saved := release_feed_saved(client, release)
							icon_button(
								"feed_save",
								saved ? "circle-check" : "circle-plus",
								library.like_pending(client, .Album, entry.uri[len("spotify:album:"):]) ? .Disabled : saved ? .Green : .Muted,
								textures,
								fx,
								d,
								index = u32(index),
							)
						}
					}
				}
			}
			list_spacer(visible.after)
			scroll_fades(
				"detail_rows",
				textures,
				textures.fade_detail_top,
				textures.fade_detail_bottom,
				&textures.fade_detail_top_alpha,
				&textures.fade_detail_bottom_alpha,
				0,
				width - (48 + SCROLLBAR_OUTSET) * d,
				dt,
				d,
			)
		}
	}
}
