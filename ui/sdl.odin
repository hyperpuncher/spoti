package ui

import c "core:c/libc"
import "core:fmt"
import "core:log"
import "core:math"
import "core:os"
import native "native_text"
import sdl "vendor:sdl3"

// On-screen fps is a development aid: dev builds define it in, release
// builds only show it with SPOTI_DEBUG set in the environment.
SPOTI_DEBUG :: #config(SPOTI_DEBUG, false)
APP_VERSION :: #config(SPOTI_VERSION, "dev")

Cursor_Kind :: enum {
	Default,
	Pointer,
	Text,
	Resize,
}

Rounded_Mask :: struct {
	texture: ^sdl.Texture,
	used:    bool,
}

State :: struct {
	window:             ^sdl.Window,
	renderer:           ^sdl.Renderer,
	text_backend:       ^native.Engine,
	text_cache:         ^Text_Cache,
	text_texture_bytes: int,
	density:            f32,
	masks:              map[u64]Rounded_Mask,
	cursors:            [Cursor_Kind]^sdl.Cursor,
	cursor:             Cursor_Kind,
	vsync:              bool,
	debug:              bool,
	fps_started:        u64,
	fps_frames:         u32,
	fps:                u32,
	text_measures:      u64,
}

open :: proc(title: cstring, width, height: int) -> (state: State, ok: bool) {
	_ = sdl.SetAppMetadata("spoti", APP_VERSION, "app.spoti")
	when ODIN_OS == .Linux {
		// Override wayland,x11 in the environment: XWayland is not a fallback.
		if !sdl.SetHintWithPriority(sdl.HINT_VIDEO_DRIVER, "wayland", .OVERRIDE) {
			log.error("could not require the SDL3 Wayland driver")
			return
		}
	}
	if !sdl.Init(sdl.INIT_VIDEO) {
		log.errorf("could not initialize SDL3 video: %s", sdl.GetError())
		return
	}
	when ODIN_OS == .Linux {
		if string(sdl.GetCurrentVideoDriver()) != "wayland" {
			log.error("native Wayland is required; refusing the SDL3 video fallback")
			sdl.Quit()
			return
		}
	}
	if !sdl.CreateWindowAndRenderer(
		title,
		c.int(width),
		c.int(height),
		{.RESIZABLE, .HIGH_PIXEL_DENSITY},
		&state.window,
		&state.renderer,
	) {
		log.errorf("could not create SDL3 window: %s", sdl.GetError())
		close(&state)
		return
	}
	when ODIN_OS == .Darwin {configure_macos_window(state.window)}
	when ODIN_OS == .Windows {configure_windows_window(state.window)}
	state.vsync = sdl.SetRenderVSync(state.renderer, 1)
	_ = sdl.SetRenderDrawBlendMode(state.renderer, sdl.BLENDMODE_BLEND)
	if !state.vsync {log.warn("SDL3 vsync unavailable; limiting frames to about 60 fps")}
	state.debug = SPOTI_DEBUG || len(os.get_env("SPOTI_DEBUG", context.temp_allocator)) > 0
	state.fps_started = sdl.GetTicks()
	if !init_text(&state) {close(&state); return}
	state.masks = make(map[u64]Rounded_Mask)
	state.cursors[.Default] = sdl.GetDefaultCursor()
	state.cursors[.Pointer] = sdl.CreateSystemCursor(.POINTER)
	state.cursors[.Text] = sdl.CreateSystemCursor(.TEXT)
	state.cursors[.Resize] = sdl.CreateSystemCursor(.EW_RESIZE)
	_ = update_scale(&state)
	return state, true
}

close :: proc(state: ^State) {
	destroy_text(state)
	for _, mask in state.masks {sdl.DestroyTexture(mask.texture)}
	delete(state.masks)
	if state.cursors[.Default] != nil {_ = sdl.SetCursor(state.cursors[.Default])}
	for kind := Cursor_Kind.Pointer; kind <= .Resize; kind = Cursor_Kind(int(kind) + 1) {
		if state.cursors[kind] != nil {sdl.DestroyCursor(state.cursors[kind])}
	}
	if state.renderer != nil {sdl.DestroyRenderer(state.renderer)}
	if state.window != nil {sdl.DestroyWindow(state.window)}
	sdl.Quit()
}

set_cursor :: proc(state: ^State, kind: Cursor_Kind) {
	if state.cursor == kind || state.cursors[kind] == nil {return}
	if sdl.SetCursor(state.cursors[kind]) {state.cursor = kind}
}

// SDL window/input coordinates are logical; the renderer is in drawable pixels.
// SDL's own conversion also handles fractional Wayland scaling and resizes.
mouse_position :: proc(state: ^State, x, y: f32) -> (point: sdl.FPoint) {
	_ = sdl.RenderCoordinatesFromWindow(state.renderer, x, y, &point.x, &point.y)
	return
}

size :: proc(state: ^State) -> (width, height: c.int) {
	_ = sdl.GetRenderOutputSize(state.renderer, &width, &height)
	return
}

// Refresh once before layout; text measurement and drawing use the same scale.
update_scale :: proc(state: ^State) -> f32 {
	density := sdl.GetWindowPixelDensity(state.window)
	state.density = density > 0 ? density : 1
	return state.density
}

scale :: proc(state: ^State) -> f32 {
	return state.density
}

// Unequal corner radii use a triangle fan. Uniform radii use cached masks.
ROUND_SEGMENTS :: 24

// Corner radii run clockwise from the top left.
draw_rounded :: proc(state: ^State, rect: sdl.FRect, radius: [4]f32, color: sdl.Color) {
	if rect.w <= 0 || rect.h <= 0 {return}
	corners: [4]f32
	for r, i in radius {corners[i] = clamp(r, 0, min(rect.w, rect.h) / 2)}
	if max(max(corners[0], corners[1]), max(corners[2], corners[3])) <= 0.5 {
		fill(state, rect, color)
		return
	}
	fill_color := sdl.FColor {
		f32(color.r) / 255,
		f32(color.g) / 255,
		f32(color.b) / 255,
		f32(color.a) / 255,
	}
	vertices: [1 + 4 * (ROUND_SEGMENTS + 1)]sdl.Vertex
	indices: [3 * 4 * (ROUND_SEGMENTS + 1)]c.int
	vertices[0] = {
		position = {rect.x + rect.w / 2, rect.y + rect.h / 2},
		color    = fill_color,
	}
	arcs := [4][3]f32 {
		{rect.x + corners[0], rect.y + corners[0], 180},
		{rect.x + rect.w - corners[1], rect.y + corners[1], 270},
		{rect.x + rect.w - corners[2], rect.y + rect.h - corners[2], 0},
		{rect.x + corners[3], rect.y + rect.h - corners[3], 90},
	}
	perimeter := 0
	for arc, i in arcs {
		if corners[i] == 0 {
			perimeter += 1
			vertices[perimeter] = {
				position = {arc[0], arc[1]},
				color    = fill_color,
			}
			continue
		}
		for step in 0 ..= ROUND_SEGMENTS {
			angle := (arc[2] + f32(step) * 90 / ROUND_SEGMENTS) * math.PI / 180
			x := arc[0] + corners[i] * f32(math.cos(f64(angle)))
			y := arc[1] + corners[i] * f32(math.sin(f64(angle)))
			perimeter += 1
			vertices[perimeter] = {
				position = {x, y},
				color    = fill_color,
			}
		}
	}
	index_count := 0
	for i in 1 ..= perimeter {
		next := i == perimeter ? 1 : i + 1
		indices[index_count + 0] = 0
		indices[index_count + 1] = c.int(i)
		indices[index_count + 2] = c.int(next)
		index_count += 3
	}
	_ = sdl.RenderGeometry(
		state.renderer,
		nil,
		&vertices[0],
		c.int(perimeter + 1),
		&indices[0],
		c.int(index_count),
	)
}

fill :: proc(state: ^State, rect: sdl.FRect, color: sdl.Color) {
	_ = sdl.SetRenderDrawColor(state.renderer, color.r, color.g, color.b, color.a)
	area := rect
	// Opaque fills skip blending; the software renderer otherwise blends
	// every rectangle through a temporary surface.
	if color.a == 255 {_ = sdl.SetRenderDrawBlendMode(state.renderer, sdl.BLENDMODE_NONE)}
	_ = sdl.RenderFillRect(state.renderer, &area)
	if color.a == 255 {_ = sdl.SetRenderDrawBlendMode(state.renderer, sdl.BLENDMODE_BLEND)}
}

create_texture :: proc {
	create_texture_pixels,
	create_texture_surface,
}

// Procedural masks already own tightly packed RGBA pixels.
create_texture_pixels :: proc(state: ^State, pixels: []u8, width, height: int) -> ^sdl.Texture {
	if len(pixels) < width * height * 4 || width <= 0 || height <= 0 {return nil}
	texture := sdl.CreateTexture(state.renderer, .RGBA32, .STATIC, c.int(width), c.int(height))
	if texture == nil {return nil}
	if !sdl.UpdateTexture(texture, nil, raw_data(pixels), c.int(width * 4)) {
		sdl.DestroyTexture(texture)
		return nil
	}
	_ = sdl.SetTextureScaleMode(texture, .LINEAR)
	_ = sdl.SetTextureBlendMode(texture, sdl.BLENDMODE_BLEND)
	return texture
}

// SDL handles the row pitch and renderer format. The caller retains the
// surface and can release it after this upload.
create_texture_surface :: proc(state: ^State, surface: ^sdl.Surface) -> ^sdl.Texture {
	texture := sdl.CreateTextureFromSurface(state.renderer, surface)
	if texture == nil {return nil}
	_ = sdl.SetTextureScaleMode(texture, .LINEAR)
	_ = sdl.SetTextureBlendMode(texture, sdl.BLENDMODE_BLEND)
	return texture
}

draw_texture :: proc(state: ^State, texture: ^sdl.Texture, rect: sdl.FRect, crop: bool = false) {
	if texture == nil || rect.w <= 0 || rect.h <= 0 {return}
	area := rect
	if crop {
		w, h: f32
		if !sdl.GetTextureSize(texture, &w, &h) {return}
		source := crop_source_rect(w, h, rect.w, rect.h)
		_ = sdl.RenderTexture(state.renderer, texture, &source, &area)
	} else {
		_ = sdl.RenderTexture(state.renderer, texture, nil, &area)
	}
}

crop_source_rect :: proc(width, height, target_width, target_height: f32) -> sdl.FRect {
	scale := max(target_width / width, target_height / height)
	w, h := min(width, target_width / scale), min(height, target_height / scale)
	return {(width - w) / 2, (height - h) / 2, w, h}
}

// Scroll-edge fade strips: white pixels carrying a Bayer-dithered alpha
// ramp. Stretched with linear filtering, the dither dissolves into a smooth
// gradient with no banding on 8-bit outputs. The caller tints via color mod.
FADE_TEX_W :: 8
// Baked at the zone height so texels map 1:1 to screen rows and the
// ordered dither survives instead of being averaged into clean steps.
FADE_TEX_H :: 16
FADE_DITHER :: 8.0

// Ordered 8x8 Bayer threshold without the 64-entry table. Each level adds
// one coarse quadrant offset below the finer bits, ending at the 2x2
// base. Pinned by fade_bayer_matches_reference below.
bayer_value :: proc(x, y: int) -> u8 {
	quad := [4]int{0, 2, 3, 1}
	xx, yy := x & 7, y & 7
	value, mult, size := 0, 1, 8
	for _ in 0 ..< 2 {
		size /= 2
		qx := 0
		if xx >= size {qx = 1; xx -= size}
		qy := 0
		if yy >= size {qy = 1; yy -= size}
		value += quad[qx | (qy << 1)] * mult
		mult *= 4
	}
	return u8(value + quad[xx | (yy << 1)] * mult)
}

make_fade_texture :: proc(state: ^State, flip: bool, smooth: bool = false) -> ^sdl.Texture {
	pixels: [FADE_TEX_W * FADE_TEX_H * 4]u8
	for y in 0 ..< FADE_TEX_H {
		t := 1 - f32(y) / f32(FADE_TEX_H - 1)
		if flip {t = 1 - t}
		// Scroll edges use a cubic ramp; banners use smoothstep so the
		// image meets both the clear edge and the page color smoothly.
		t = smooth ? t * t * (3 - 2 * t) : t * t * t
		for x in 0 ..< FADE_TEX_W {
			threshold := (f32(bayer_value(x, y)) - 31.5) / 63 * FADE_DITHER
			alpha := u8(clamp(t * 255 + threshold, 0, 255))
			// Pin both ends so the strip meets clear content and its
			// background color exactly, without dither residue lines.
			tail := flip ? y : FADE_TEX_H - 1 - y
			if tail < 2 {alpha = 0}
			if tail >= FADE_TEX_H - 2 {alpha = 255}
			base := (y * FADE_TEX_W + x) * 4
			pixels[base + 0] = 255
			pixels[base + 1] = 255
			pixels[base + 2] = 255
			pixels[base + 3] = alpha
		}
	}
	return create_texture(state, pixels[:], FADE_TEX_W, FADE_TEX_H)
}

MASK_CACHE_MAX :: 32

// Square coverage masks serve rounded boxes and inverse banner corners.
rounded_mask :: proc(state: ^State, radius: int, inverse: bool = false) -> ^sdl.Texture {
	key := u64(radius) << 1 | u64(inverse ? 1 : 0)
	if mask, found := &state.masks[key]; found {
		mask.used = true
		return mask.texture
	}
	// Regular masks keep a 1 px transparent border around the 9-grid so
	// fractional widths blend smoothly without popping at half-pixel edges.
	side := radius * 2 + (inverse ? 0 : 4)
	pixels := make([]u8, side * side * 4)
	defer delete(pixels)
	half := f32(side) / 2
	r := f32(radius)
	inner := f32(inverse ? 0 : 1)
	for y in 0 ..< side {
		dy := max(abs(f32(y) + 0.5 - half) - inner, 0)
		dy2 := dy * dy
		for x in 0 ..< side {
			dx := max(abs(f32(x) + 0.5 - half) - inner, 0)
			dist := math.sqrt(dx * dx + dy2)
			alpha := u8(clamp(r - dist + 0.5, 0, 1) * 255 + 0.5)
			index := (y * side + x) * 4
			pixels[index + 0] = 255
			pixels[index + 1] = 255
			pixels[index + 2] = 255
			pixels[index + 3] = inverse ? 255 - alpha : alpha
		}
	}
	texture := create_texture(state, pixels, side, side)
	if texture != nil {state.masks[key] = {texture, true}}
	return texture
}

// Cover the two top corners after drawing a cropped banner. Reuse a small
// cached inverse mask, not a render target or a full-size image mask.
mask_top_corners :: proc(state: ^State, rect: sdl.FRect, radius: f32, color: sdl.Color) {
	r := int(clamp(radius, 0, min(rect.w, rect.h) / 2) + 0.5)
	if r == 0 {return}
	mask := rounded_mask(state, r, inverse = true)
	if mask == nil {return}
	_ = sdl.SetTextureColorMod(mask, color.r, color.g, color.b)
	_ = sdl.SetTextureAlphaMod(mask, color.a)
	for side in 0 ..< 2 {
		source := sdl.FRect{f32(side * r), 0, f32(r), f32(r)}
		x := side == 0 ? rect.x : rect.x + rect.w - f32(r)
		target := sdl.FRect{x, rect.y, f32(r), f32(r)}
		_ = sdl.RenderTexture(state.renderer, mask, &source, &target)
	}
}

fill_rounded :: proc(
	state: ^State,
	rect: sdl.FRect,
	radius: [4]f32,
	color: sdl.Color,
	subpixel_w: bool = false,
) {
	if rect.w <= 0 || rect.h <= 0 {return}
	// Round edges, not sizes, so changing a bar's height keeps its bottom fixed.
	// Subpixel width keeps the leading edge fractional for smooth progress bars.
	x, y := math.round(rect.x), math.round(rect.y)
	w := subpixel_w ? rect.x + rect.w - x : math.round(rect.x + rect.w) - x
	h := math.round(rect.y + rect.h) - y
	if w <= 0 || h <= 0 {return}
	corners := int(clamp(radius[0], 0, (subpixel_w ? h : min(w, h)) / 2))
	if max(max(radius[0], radius[1]), max(radius[2], radius[3])) <= 0 {
		fill(state, {x, y, w, h}, color)
		return
	}
	if radius[0] != radius[1] || radius[1] != radius[2] || radius[2] != radius[3] || corners <= 0 {
		draw_rounded(state, rect, radius, color)
		return
	}
	// SDL's nine-grid copy stretches only the solid middle and straight edges.
	// One small padded mask per radius serves buttons, fields, and progress bars.
	texture := rounded_mask(state, corners)
	if texture == nil {
		draw_rounded(state, rect, radius, color)
		return
	}
	_ = sdl.SetTextureColorMod(texture, color.r, color.g, color.b)
	_ = sdl.SetTextureAlphaMod(texture, color.a)
	padded := sdl.FRect{x - 1, y - 1, w + 2, h + 2}
	r := f32(corners + 1)
	h_border := w >= f32(corners * 2) ? r : f32(1)
	_ = sdl.RenderTexture9Grid(state.renderer, texture, nil, h_border, h_border, r, r, 1, &padded)
	_ = sdl.SetTextureColorMod(texture, 255, 255, 255)
	_ = sdl.SetTextureAlphaMod(texture, 255)
}

// Retain a small working set across frames so menus, toasts and banners do
// not rebuild their masks every time they toggle; trim unused masks only past
// the cap (for example after DPI changes).
trim_masks :: proc(state: ^State) {
	evict := len(state.masks) > MASK_CACHE_MAX
	for key, &mask in state.masks {
		if mask.used || !evict {
			mask.used = false
			continue
		}
		sdl.DestroyTexture(mask.texture)
		delete_key(&state.masks, key)
	}
}

frame_done :: proc(state: ^State) {
	state.fps_frames += 1
	now := sdl.GetTicks()
	if now - state.fps_started >= 1000 {
		state.fps = u32(u64(state.fps_frames) * 1000 / (now - state.fps_started))
		state.fps_frames = 0
		state.fps_started = now
	}
	if state.debug {
		width, _ := size(state)
		density := scale(state)
		label := fmt.tprintf("%d", state.fps)
		label_width, _ := text_size(state, label, 14 * density, 1)
		if label_width > 0 {
			text(
				state,
				label,
				f32(width) - f32(label_width) - 8 * density,
				8 * density,
				14 * density,
				{120, 120, 120, 255},
				font_id = 1,
			)
		}
	}
	_ = sdl.RenderPresent(state.renderer)
	finish_text_frame(state)
	trim_masks(state)
	if !state.vsync {sdl.Delay(16)}
}
