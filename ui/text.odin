package ui

import "core:container/lru"
import "core:math"
import "core:mem"
import "core:strings"
import native "native_text"
import sdl "vendor:sdl3"

TEXT_CACHE_SLOTS :: 2048
TEXT_TEXTURE_BUDGET :: 16 * 1024 * 1024

Text_Key :: struct {
	value:   string,
	size:    f32,
	font_id: u16,
}

// Measurement, drawing, fitting, and editing share complete layouts. The core
// cache callback needs this owner to stay at a stable address.
Text_Cache :: struct {
	layouts:   lru.Cache(Text_Key, ^Text_Entry),
	retired:   [dynamic]^Text_Entry,
	allocator: mem.Allocator,
}

Text_Color_Mode :: enum u8 {
	Unknown,
	Tintable,
	Baked,
}

Text_Bounds :: enum u8 {
	Logical, // full font box
	Ink, // tight ink box on both axes
	Ink_X, // optical left-edge alignment, keeping logical vertical line box
}

Text_Entry :: struct {
	using key:                          Text_Key,
	layout:                             ^native.Layout,
	metrics:                            native.Metrics,
	fit_width:                          f32,
	fit_cut:                            int,
	fit_valid:                          bool,
	texture:                            ^sdl.Texture,
	color:                              [3]u8,
	color_mode:                         Text_Color_Mode,
	image_x, image_y, image_w, image_h: f32,
	bytes:                              int,
}

@(private = "file")
is_ascii :: proc(s: string) -> bool {
	for i in 0 ..< len(s) {
		if s[i] >= 0x80 {return false}
	}
	return true
}

@(private = "file")
image_has_color :: proc(image: native.Image) -> bool {
	if image.pixels == nil {return false}
	for y in 0 ..< int(image.height) {
		row := image.pixels[y * int(image.stride):][:int(image.width) * 4]
		for x := 0; x < len(row); x += 4 {
			if row[x] != row[x + 1] || row[x + 1] != row[x + 2] {return true}
		}
	}
	return false
}

cached_text :: proc(state: ^State, value: string, size: f32, font_id: u16 = 0) -> ^Text_Entry {
	if !init_text(state) {return nil}
	cache := state.text_cache
	key := Text_Key{value, size, font_id}
	if entry, ok := lru.get(&cache.layouts, key); ok {return entry}
	entry := new(Text_Entry, cache.allocator)
	entry.key = {strings.clone(value, cache.allocator), size, font_id}
	entry.layout = native.layout(
		state.text_backend,
		raw_data(value),
		i32(len(value)),
		size,
		font_weight(font_id),
	)
	if entry.layout == nil {destroy_text_entry(state, entry); return nil}
	entry.metrics = native.metrics(entry.layout)
	if lru.set(&cache.layouts, entry.key, entry) != nil {
		destroy_text_entry(state, entry)
		return nil
	}
	return entry
}

// Entries remain valid until the frame ends, even if a later lookup evicts
// them. Release textures after SDL has consumed the queued draws.
retire_text_entry :: proc(_: Text_Key, entry: ^Text_Entry, user_data: rawptr) {
	cache := cast(^Text_Cache)user_data
	append(&cache.retired, entry)
}

text_size :: proc(
	state: ^State,
	value: string,
	size: f32,
	font_id: u16 = 0,
	bounds: Text_Bounds = .Logical,
) -> (
	width, height: f32,
) {
	entry := cached_text(state, value, size, font_id)
	if entry == nil {return}
	switch bounds {
	case .Logical:
		return entry.metrics.width, entry.metrics.height
	case .Ink:
		return entry.metrics.ink.width, entry.metrics.ink.height
	case .Ink_X:
		ink := entry.metrics.ink.width
		return ink > 0 ? ink : entry.metrics.width, entry.metrics.height
	}
	return
}

label_bounds :: proc(state: ^State, value: string, size: f32, font_id: u16 = 0) -> native.Rect {
	if entry := cached_text(state, value, size, font_id); entry != nil {return entry.metrics.ink}
	return {}
}

// Returns borrowed text if it fits, otherwise an owned string from the supplied
// allocator. Cache the native cut for the last width, not an allocator-owned result.
fit_text :: proc(
	state: ^State,
	value: string,
	width, size: f32,
	font_id: u16 = 0,
	allocator := context.allocator,
) -> string {
	entry := cached_text(state, value, size, font_id)
	if entry == nil {return ""}
	if entry.metrics.width <= width {return value}
	if !entry.fit_valid || entry.fit_width != width {
		entry.fit_cut = int(native.fit(entry.layout, width))
		entry.fit_width, entry.fit_valid = width, true
	}
	cut := entry.fit_cut
	if cut < 0 {return ""}
	if cut >= len(value) {return value}
	return strings.concatenate({value[:editor_boundary(value, cut)], "…"}, allocator)
}

text :: proc(
	state: ^State,
	value: string,
	x, y, size: f32,
	color: sdl.Color,
	font_id: u16 = 0,
	bounds: Text_Bounds = .Logical,
) {
	if value == "" || state.renderer == nil {return}
	entry := cached_text(state, value, size, font_id)
	if entry == nil {return}
	if entry.color_mode == .Unknown && is_ascii(value) {entry.color_mode = .Tintable}
	rgb := [3]u8{color.r, color.g, color.b}
	if entry.texture == nil || (entry.color_mode == .Baked && entry.color != rgb) {
		drop_text_texture(state, entry)
		render_rgb := entry.color_mode == .Baked ? rgb : [3]u8{255, 255, 255}
		image := native.render(entry.layout, render_rgb[0], render_rgb[1], render_rgb[2])
		if image.pixels == nil {return}
		if entry.color_mode == .Unknown {
			if image_has_color(image) {
				entry.color_mode = .Baked
				if rgb != ([3]u8{255, 255, 255}) {
					native.free_image(image)
					render_rgb = rgb
					image = native.render(entry.layout, rgb[0], rgb[1], rgb[2])
					if image.pixels == nil {return}
				}
			} else {
				entry.color_mode = .Tintable
			}
		}
		defer native.free_image(image)
		texture := sdl.CreateTexture(state.renderer, .ARGB8888, .STATIC, image.width, image.height)
		if texture == nil {return}
		if !sdl.UpdateTexture(texture, nil, image.pixels, image.stride) ||
		   !sdl.SetTextureBlendMode(texture, sdl.BLENDMODE_BLEND_PREMULTIPLIED) {
			sdl.DestroyTexture(texture)
			return
		}
		entry.texture, entry.color = texture, render_rgb
		entry.image_x, entry.image_y = f32(image.x), f32(image.y)
		entry.image_w, entry.image_h = f32(image.width), f32(image.height)
		entry.bytes = int(image.stride) * int(image.height)
		state.text_texture_bytes += entry.bytes
	}
	pen_x, pen_y := x, y
	switch bounds {
	case .Logical:
	case .Ink:
		pen_x -= entry.metrics.ink.x
		pen_y -= entry.metrics.ink.y
	case .Ink_X:
		pen_x -= entry.metrics.ink.x
	}
	// Premultiplied textures must modulate both RGB and alpha for opacity.
	// Monochrome text renders once in white and tints on the GPU; color emoji
	// keep their baked RGB so tinting never discolors them.
	if entry.color_mode == .Tintable {
		mod_r := u8((u32(color.r) * u32(color.a) + 127) / 255)
		mod_g := u8((u32(color.g) * u32(color.a) + 127) / 255)
		mod_b := u8((u32(color.b) * u32(color.a) + 127) / 255)
		_ = sdl.SetTextureColorMod(entry.texture, mod_r, mod_g, mod_b)
	} else {
		_ = sdl.SetTextureColorMod(entry.texture, color.a, color.a, color.a)
	}
	_ = sdl.SetTextureAlphaMod(entry.texture, color.a)
	rect := sdl.FRect {
		math.round(pen_x + entry.image_x),
		math.round(pen_y + entry.image_y),
		entry.image_w,
		entry.image_h,
	}
	_ = sdl.RenderTexture(state.renderer, entry.texture, nil, &rect)
}

drop_text_texture :: proc(state: ^State, entry: ^Text_Entry) {
	if entry.texture != nil {sdl.DestroyTexture(entry.texture)}
	state.text_texture_bytes -= entry.bytes
	entry.texture, entry.bytes = nil, 0
}

destroy_text_entry :: proc(state: ^State, entry: ^Text_Entry) {
	drop_text_texture(state, entry)
	if entry.layout != nil {native.destroy(entry.layout)}
	delete(entry.value, state.text_cache.allocator)
	free(entry, state.text_cache.allocator)
}

// Call after presentation. Remove the least recently used textures first when
// retained pixel data exceeds its soft budget. Layout count has a fixed bound.
finish_text_frame :: proc(state: ^State, texture_budget: int = TEXT_TEXTURE_BUDGET) {
	cache := state.text_cache
	if cache == nil {return}
	for entry in cache.retired {destroy_text_entry(state, entry)}
	clear(&cache.retired)
	for node := cache.layouts.tail;
	    node != nil && state.text_texture_bytes > texture_budget;
	    node = node.prev {
		drop_text_texture(state, node.value)
	}
}

destroy_text :: proc(state: ^State) {
	if cache := state.text_cache; cache != nil {
		lru.destroy(&cache.layouts, true)
		finish_text_frame(state)
		delete(cache.retired)
		free(cache, cache.allocator)
		state.text_cache = nil
	}
	if state.text_backend != nil {native.close(state.text_backend); state.text_backend = nil}
}
