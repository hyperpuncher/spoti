#+build linux
package native_text

import "core:c"
import "core:math"
import "core:mem"
import "core:sys/linux"

foreign import pango_libs {"system:pangocairo-1.0", "system:pangoft2-1.0", "system:pango-1.0", "system:fontconfig", "system:cairo", "system:gobject-2.0", "system:glib-2.0"}

@(private = "file")
PANGO_SCALE :: 1024
@(private = "file")
PANGO_ELLIPSIZE_END :: c.int(3)
@(private = "file")
PANGO_ANALYSIS_FLAG_IS_ELLIPSIS :: u8(2)
@(private = "file")
PANGO_GLYPH_EMPTY :: u32(0x0fff_ffff)

@(private = "file")
CAIRO_FORMAT_ARGB32 :: c.int(0)
@(private = "file")
CAIRO_ANTIALIAS_GRAY :: c.int(2)
@(private = "file")
CAIRO_HINT_STYLE_SLIGHT :: c.int(2)
@(private = "file")
CAIRO_HINT_METRICS_OFF :: c.int(1)
@(private = "file")
CAIRO_STATUS_SUCCESS :: c.int(0)

@(private = "file")
FcConfig :: struct {}
@(private = "file")
PangoFontMap :: struct {}
@(private = "file")
PangoContext :: struct {}
@(private = "file")
PangoFontDescription :: struct {}
@(private = "file")
PangoLayout :: struct {}
@(private = "file")
PangoLayoutIter :: struct {}
@(private = "file")
Cairo_Surface :: struct {}
@(private = "file")
Cairo_Context :: struct {}
@(private = "file")
Cairo_Font_Options :: struct {}

@(private = "file")
PangoRectangle :: struct {
	x, y, width, height: c.int,
}

@(private = "file")
GSList :: struct {
	data: rawptr,
	next: ^GSList,
}

@(private = "file")
PangoLayoutLine :: struct {
	layout:      ^PangoLayout,
	start_index: c.int,
	length:      c.int,
	runs:        ^GSList,
	flags:       u32,
}

@(private = "file")
PangoAnalysis :: struct {
	shape_engine: rawptr,
	lang_engine:  rawptr,
	font:         rawptr,
	level:        u8,
	gravity:      u8,
	flags:        u8,
	script:       u8,
	language:     rawptr,
	extra_attrs:  ^GSList,
}

@(private = "file")
PangoItem :: struct {
	offset:    c.int,
	length:    c.int,
	num_chars: c.int,
	analysis:  PangoAnalysis,
}

@(private = "file")
PangoGlyphVisAttr :: bit_field u32 {
	is_cluster_start: u32 | 1,
	is_color:         u32 | 1,
}

@(private = "file")
PangoGlyphInfo :: struct {
	glyph:    u32,
	geometry: [3]i32,
	attr:     PangoGlyphVisAttr,
}

@(private = "file")
PangoGlyphString :: struct {
	num_glyphs:   c.int,
	glyphs:       [^]PangoGlyphInfo,
	log_clusters: [^]c.int,
	space:        c.int,
}

@(private = "file")
PangoLayoutRun :: struct {
	item:   ^PangoItem,
	glyphs: ^PangoGlyphString,
}

#assert(size_of(PangoRectangle) == 16)
#assert(offset_of(PangoLayoutLine, runs) == 16)
#assert(size_of(PangoItem) == 64 && offset_of(PangoItem, analysis) == 16)
#assert(
	size_of(PangoAnalysis) == 48 &&
	offset_of(PangoAnalysis, level) == 24 &&
	offset_of(PangoAnalysis, flags) == 26,
)
#assert(size_of(PangoGlyphInfo) == 20 && offset_of(PangoGlyphInfo, attr) == 16)
#assert(offset_of(PangoGlyphString, glyphs) == 8)

@(default_calling_convention = "c")
foreign pango_libs {
	FcInitLoadConfigAndFonts :: proc() -> ^FcConfig ---
	FcConfigAppFontAddFile :: proc(config: ^FcConfig, file: cstring) -> c.int ---
	FcConfigDestroy :: proc(config: ^FcConfig) ---

	g_object_unref :: proc(object: rawptr) ---
	g_free :: proc(mem: rawptr) ---
	g_utf8_validate :: proc(str: [^]u8, max_len: c.ssize_t, end: ^[^]u8) -> c.int ---
	g_utf8_offset_to_pointer :: proc(str: [^]u8, offset: c.long) -> [^]u8 ---

	pango_cairo_font_map_new :: proc() -> ^PangoFontMap ---
	pango_fc_font_map_set_config :: proc(fcfontmap: ^PangoFontMap, fcconfig: ^FcConfig) ---
	pango_font_map_create_context :: proc(fontmap: ^PangoFontMap) -> ^PangoContext ---
	pango_cairo_context_set_font_options :: proc(ctx: ^PangoContext, options: ^Cairo_Font_Options) ---
	pango_cairo_show_layout :: proc(cr: ^Cairo_Context, layout: ^PangoLayout) ---

	pango_font_description_new :: proc() -> ^PangoFontDescription ---
	pango_font_description_free :: proc(desc: ^PangoFontDescription) ---
	pango_font_description_set_family :: proc(desc: ^PangoFontDescription, family: cstring) ---
	pango_font_description_set_absolute_size :: proc(desc: ^PangoFontDescription, size: f64) ---
	pango_font_description_set_weight :: proc(desc: ^PangoFontDescription, weight: c.int) ---

	pango_layout_new :: proc(ctx: ^PangoContext) -> ^PangoLayout ---
	pango_layout_copy :: proc(src: ^PangoLayout) -> ^PangoLayout ---
	pango_layout_set_font_description :: proc(layout: ^PangoLayout, desc: ^PangoFontDescription) ---
	pango_layout_set_text :: proc(layout: ^PangoLayout, text: [^]u8, length: c.int) ---
	pango_layout_get_text :: proc(layout: ^PangoLayout) -> [^]u8 ---
	pango_layout_get_size :: proc(layout: ^PangoLayout, width, height: ^c.int) ---
	pango_layout_get_extents :: proc(layout: ^PangoLayout, ink_rect, logical_rect: ^PangoRectangle) ---
	pango_layout_get_baseline :: proc(layout: ^PangoLayout) -> c.int ---
	pango_layout_get_line_count :: proc(layout: ^PangoLayout) -> c.int ---
	pango_layout_get_line_readonly :: proc(layout: ^PangoLayout, line: c.int) -> ^PangoLayoutLine ---
	pango_layout_line_x_to_index :: proc(line: ^PangoLayoutLine, x_pos: c.int, index, trailing: ^c.int) -> c.int ---
	pango_layout_line_get_x_ranges :: proc(line: ^PangoLayoutLine, start_index, end_index: c.int, ranges: ^[^]c.int, n_ranges: ^c.int) ---
	pango_layout_get_cursor_pos :: proc(layout: ^PangoLayout, index: c.int, strong_pos, weak_pos: ^PangoRectangle) ---
	pango_layout_xy_to_index :: proc(layout: ^PangoLayout, x, y: c.int, index, trailing: ^c.int) -> c.int ---
	pango_layout_set_width :: proc(layout: ^PangoLayout, width: c.int) ---
	pango_layout_set_ellipsize :: proc(layout: ^PangoLayout, ellipsize: c.int) ---
	pango_layout_set_height :: proc(layout: ^PangoLayout, height: c.int) ---
	pango_layout_get_iter :: proc(layout: ^PangoLayout) -> ^PangoLayoutIter ---
	pango_layout_iter_get_run_readonly :: proc(iter: ^PangoLayoutIter) -> ^PangoLayoutRun ---
	pango_layout_iter_next_run :: proc(iter: ^PangoLayoutIter) -> c.int ---
	pango_layout_iter_free :: proc(iter: ^PangoLayoutIter) ---
	pango_layout_get_unknown_glyphs_count :: proc(layout: ^PangoLayout) -> c.int ---

	cairo_font_options_create :: proc() -> ^Cairo_Font_Options ---
	cairo_font_options_destroy :: proc(options: ^Cairo_Font_Options) ---
	cairo_font_options_set_antialias :: proc(options: ^Cairo_Font_Options, antialias: c.int) ---
	cairo_font_options_set_hint_style :: proc(options: ^Cairo_Font_Options, hint_style: c.int) ---
	cairo_font_options_set_hint_metrics :: proc(options: ^Cairo_Font_Options, hint_metrics: c.int) ---
	cairo_image_surface_create_for_data :: proc(data: [^]u8, format, width, height, stride: c.int) -> ^Cairo_Surface ---
	cairo_surface_flush :: proc(surface: ^Cairo_Surface) ---
	cairo_surface_destroy :: proc(surface: ^Cairo_Surface) ---
	cairo_create :: proc(target: ^Cairo_Surface) -> ^Cairo_Context ---
	cairo_set_source_rgb :: proc(cr: ^Cairo_Context, red, green, blue: f64) ---
	cairo_move_to :: proc(cr: ^Cairo_Context, x, y: f64) ---
	cairo_status :: proc(cr: ^Cairo_Context) -> c.int ---
	cairo_destroy :: proc(cr: ^Cairo_Context) ---
}

@(private = "file")
FONT_CACHE_MAX :: 32

@(private = "file")
Font_Slot :: struct {
	size:           f32,
	weight:         c.int,
	desc:           ^PangoFontDescription,
	ellipsis_pango: c.int,
	has_ellipsis:   bool,
}

Engine :: struct {
	allocator:  mem.Allocator,
	map_handle: ^PangoFontMap,
	ctx:        ^PangoContext,
	fonts:      [FONT_CACHE_MAX]Font_Slot,
	font_count: int,
}

Layout :: struct {
	allocator: mem.Allocator,
	engine:    ^Engine,
	value:     ^PangoLayout,
	size:      f32,
	weight:    c.int,
	length:    c.int,
}

@(private = "file")
font_slot :: proc(engine: ^Engine, size: f32, weight: c.int) -> ^Font_Slot {
	for i in 0 ..< engine.font_count {
		if engine.fonts[i].size == size && engine.fonts[i].weight == weight {
			return &engine.fonts[i]
		}
	}
	slot_idx := engine.font_count
	if slot_idx >= FONT_CACHE_MAX {
		slot_idx = FONT_CACHE_MAX - 1
		pango_font_description_free(engine.fonts[slot_idx].desc)
	} else {
		engine.font_count += 1
	}
	desc := pango_font_description_new()
	pango_font_description_set_family(desc, "Geist")
	pango_font_description_set_absolute_size(desc, f64(size) * PANGO_SCALE)
	pango_font_description_set_weight(desc, weight)
	engine.fonts[slot_idx] = Font_Slot {
		size   = size,
		weight = weight,
		desc   = desc,
	}
	return &engine.fonts[slot_idx]
}

@(private = "file")
ellipsis_pango :: proc(engine: ^Engine, size: f32, weight: c.int) -> c.int {
	slot := font_slot(engine, size, weight)
	if !slot.has_ellipsis {
		tmp := pango_layout_new(engine.ctx)
		pango_layout_set_font_description(tmp, slot.desc)
		ellipsis := [3]u8{0xe2, 0x80, 0xa6}
		pango_layout_set_text(tmp, &ellipsis[0], 3)
		width: c.int
		pango_layout_get_size(tmp, &width, nil)
		g_object_unref(tmp)
		slot.ellipsis_pango = width
		slot.has_ellipsis = true
	}
	return slot.ellipsis_pango
}

open :: proc(path: cstring) -> ^Engine {
	if path == nil || linux.access(path, linux.R_OK) != .NONE {return nil}
	engine := new(Engine)
	engine.allocator = context.allocator
	engine.map_handle = pango_cairo_font_map_new()
	// Fontconfig keeps bundled font loading compatible with Pango < 1.56 (e.g. Ubuntu 24.04).
	config := FcInitLoadConfigAndFonts()
	if config == nil || FcConfigAppFontAddFile(config, path) == 0 {
		if config != nil {FcConfigDestroy(config)}
		close(engine)
		return nil
	}
	pango_fc_font_map_set_config(engine.map_handle, config)
	FcConfigDestroy(config)
	engine.ctx = pango_font_map_create_context(engine.map_handle)
	// Transparent label textures need grayscale coverage, not LCD subpixels.
	options := cairo_font_options_create()
	cairo_font_options_set_antialias(options, CAIRO_ANTIALIAS_GRAY)
	cairo_font_options_set_hint_style(options, CAIRO_HINT_STYLE_SLIGHT)
	cairo_font_options_set_hint_metrics(options, CAIRO_HINT_METRICS_OFF)
	pango_cairo_context_set_font_options(engine.ctx, options)
	cairo_font_options_destroy(options)
	return engine
}

close :: proc(engine: ^Engine) {
	if engine == nil {return}
	for i in 0 ..< engine.font_count {
		pango_font_description_free(engine.fonts[i].desc)
	}
	if engine.ctx != nil {g_object_unref(engine.ctx)}
	if engine.map_handle != nil {g_object_unref(engine.map_handle)}
	free(engine, engine.allocator)
}

layout :: proc(engine: ^Engine, text: [^]u8, length: c.int, size: f32, weight: c.int) -> ^Layout {
	empty: u8
	ptr := text if text != nil else ([^]u8)(&empty)
	if engine == nil ||
	   length < 0 ||
	   !is_finite(size) ||
	   size <= 0 ||
	   g_utf8_validate(ptr, c.ssize_t(length), nil) == 0 {
		return nil
	}
	l := new(Layout)
	l.allocator = context.allocator
	l.engine = engine
	l.value = pango_layout_new(engine.ctx)
	l.size = size
	l.weight = weight
	l.length = length
	slot := font_slot(engine, size, weight)
	pango_layout_set_font_description(l.value, slot.desc)
	pango_layout_set_text(l.value, ptr, length)
	return l
}

destroy :: proc(l: ^Layout) {
	if l == nil {return}
	g_object_unref(l.value)
	free(l, l.allocator)
}

metrics :: proc(l: ^Layout) -> Metrics {
	ink, logical: PangoRectangle
	pango_layout_get_extents(l.value, &ink, &logical)
	return Metrics {
		width = f32(logical.width) / PANGO_SCALE,
		height = f32(logical.height) / PANGO_SCALE,
		baseline = f32(pango_layout_get_baseline(l.value)) / PANGO_SCALE,
		ink = Rect {
			f32(ink.x) / PANGO_SCALE,
			f32(ink.y) / PANGO_SCALE,
			f32(ink.width) / PANGO_SCALE,
			f32(ink.height) / PANGO_SCALE,
		},
	}
}

@(private = "file")
is_simple_ltr :: proc(pl: ^PangoLayout) -> bool {
	if pango_layout_get_line_count(pl) != 1 {return false}
	line := pango_layout_get_line_readonly(pl, 0)
	if line == nil {return false}
	for node := line.runs; node != nil; node = node.next {
		run := (^PangoLayoutRun)(node.data)
		if run != nil && (run.item.analysis.level & 1) != 0 {return false}
	}
	return true
}

fit :: proc(l: ^Layout, width: f32) -> c.int {
	if !is_finite(width) || width < 0 {return -1}
	if metrics(l).width <= width {return l.length}
	limit := c.int(math.floor(width * PANGO_SCALE))
	ellipsis := ellipsis_pango(l.engine, l.size, l.weight)
	if ellipsis > limit {return -1}
	if is_simple_ltr(l.value) {
		target := limit - ellipsis
		if target <= 0 {return 0}
		line := pango_layout_get_line_readonly(l.value, 0)
		index, trailing: c.int
		_ = pango_layout_line_x_to_index(line, target, &index, &trailing)
		if index > l.length {index = l.length}
		pos: PangoRectangle
		pango_layout_get_cursor_pos(l.value, index, &pos, nil)
		if pos.x <= target && trailing > 0 {
			text := pango_layout_get_text(l.value)
			next_ptr := g_utf8_offset_to_pointer(text[index:], c.long(trailing))
			next := c.int(uintptr(next_ptr) - uintptr(text))
			if next <= l.length {
				next_pos: PangoRectangle
				pango_layout_get_cursor_pos(l.value, next, &next_pos, nil)
				if next_pos.x <= target {index = next}
			}
		}
		return index
	}
	copy_layout := pango_layout_copy(l.value)
	pango_layout_set_width(copy_layout, c.int(math.floor(width * PANGO_SCALE)))
	pango_layout_set_ellipsize(copy_layout, PANGO_ELLIPSIZE_END)
	pango_layout_set_height(copy_layout, -1)
	actual: c.int
	pango_layout_get_size(copy_layout, &actual, nil)
	prefix := c.int(-1)
	if f32(actual) / PANGO_SCALE <= width {
		iter := pango_layout_get_iter(copy_layout)
		for {
			run := pango_layout_iter_get_run_readonly(iter)
			if run != nil && (run.item.analysis.flags & PANGO_ANALYSIS_FLAG_IS_ELLIPSIS) != 0 {
				prefix = run.item.offset
				break
			}
			if pango_layout_iter_next_run(iter) == 0 {break}
		}
		pango_layout_iter_free(iter)
	}
	g_object_unref(copy_layout)
	return prefix
}

cursor :: proc(l: ^Layout, index: c.int) -> f32 {
	strong: PangoRectangle
	pango_layout_get_cursor_pos(l.value, index, &strong, nil)
	return f32(strong.x) / PANGO_SCALE
}

hit :: proc(l: ^Layout, x: f32, nearest: c.int) -> c.int {
	index, trailing: c.int
	baseline := pango_layout_get_baseline(l.value)
	_ = pango_layout_xy_to_index(l.value, c.int(x * PANGO_SCALE), baseline / 2, &index, &trailing)
	if nearest != 0 {
		text := pango_layout_get_text(l.value)
		ptr := g_utf8_offset_to_pointer(text[index:], c.long(trailing))
		index = c.int(uintptr(ptr) - uintptr(text))
	}
	return index
}

selection :: proc(l: ^Layout, start, end: c.int, rects: [^]Rect, capacity: c.int) -> c.int {
	line := pango_layout_get_line_readonly(l.value, 0)
	ranges: [^]c.int
	count: c.int
	pango_layout_line_get_x_ranges(line, start, end, &ranges, &count)
	height := metrics(l).height
	limit := min(count, capacity)
	for i in 0 ..< limit {
		x := f32(ranges[i * 2]) / PANGO_SCALE
		rects[i] = Rect{x, 0, f32(ranges[i * 2 + 1] - ranges[i * 2]) / PANGO_SCALE, height}
	}
	g_free(ranges)
	return count
}

render :: proc(l: ^Layout, r, g, b: u8) -> Image {
	image := alloc_image(metrics(l).ink)
	if image.pixels == nil {return image}
	surface := cairo_image_surface_create_for_data(
		image.pixels,
		CAIRO_FORMAT_ARGB32,
		image.width,
		image.height,
		image.stride,
	)
	cr := cairo_create(surface)
	cairo_set_source_rgb(cr, f64(r) / 255.0, f64(g) / 255.0, f64(b) / 255.0)
	cairo_move_to(cr, f64(-image.x), f64(-image.y))
	pango_cairo_show_layout(cr, l.value)
	cairo_surface_flush(surface)
	ok := cairo_status(cr) == CAIRO_STATUS_SUCCESS
	cairo_destroy(cr)
	cairo_surface_destroy(surface)
	if !ok {
		free(image.pixels)
		image.pixels = nil
	}
	return image
}

// Test diagnostics: the system must supply the script and emoji fonts.
missing :: proc(l: ^Layout) -> c.int {
	return pango_layout_get_unknown_glyphs_count(l.value)
}

color_glyphs :: proc(l: ^Layout) -> c.int {
	count: c.int
	iter := pango_layout_get_iter(l.value)
	for {
		run := pango_layout_iter_get_run_readonly(iter)
		if run != nil {
			for i in 0 ..< run.glyphs.num_glyphs {
				glyph := &run.glyphs.glyphs[i]
				if glyph.glyph != PANGO_GLYPH_EMPTY && glyph.attr.is_color != 0 {
					count += 1
				}
			}
		}
		if pango_layout_iter_next_run(iter) == 0 {break}
	}
	pango_layout_iter_free(iter)
	return count
}
