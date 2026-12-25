// Each platform owns font fallback, shaping, bidi layout, and rasterization.
// All positions are drawable pixels. Editing offsets are UTF-8 byte offsets.
package native_text

import "core:c"
import "core:math"
import "core:mem"

Rect :: struct {
	x, y, width, height: f32,
}

Metrics :: struct {
	width, height, baseline: f32,
	ink:                     Rect,
}

Image :: struct {
	pixels:                      [^]u8, // owned, native-endian premultiplied ARGB32
	width, height, stride, x, y: c.int,
}

free_image :: proc(image: Image) {
	if image.pixels != nil {
		free(image.pixels)
	}
}

@(private)
is_finite :: proc(v: f32) -> bool {
	return !math.is_nan(v) && !math.is_inf(v)
}

// Limit any one raster allocation to 64 MiB, including overflow checks.
@(private)
alloc_image :: proc(ink: Rect) -> (image: Image) {
	if !is_finite(ink.x) ||
	   !is_finite(ink.y) ||
	   !is_finite(ink.width) ||
	   !is_finite(ink.height) ||
	   ink.width <= 0 ||
	   ink.height <= 0 ||
	   ink.width > 16382 ||
	   ink.height > 16382 ||
	   abs(ink.x) > f32(max(c.int) / 2) ||
	   abs(ink.y) > f32(max(c.int) / 2) {
		return image
	}
	image.x = c.int(math.floor(ink.x)) - 1
	image.y = c.int(math.floor(ink.y)) - 1
	image.width = c.int(math.ceil(ink.x + ink.width)) - image.x + 1
	image.height = c.int(math.ceil(ink.y + ink.height)) - image.y + 1
	if uint(image.width) * uint(image.height) > 16 * 1024 * 1024 {
		return Image{}
	}
	image.stride = image.width * 4
	raw, err := mem.alloc(int(image.height) * int(image.stride))
	if err != nil {
		return Image{}
	}
	image.pixels = ([^]u8)(raw)
	return image
}

// Inputs were already validated by the platform UTF-8 decoder. Keep one common
// mapping between its UTF-16 indices and the editor's UTF-8 byte offsets.
@(private)
utf8_to_utf16_units :: proc(text: []u8, bytes: int) -> int {
	units := 0
	for i := 0; i < len(text) && i < bytes; {
		b := text[i]
		n := 1 if b < 0x80 else 2 if b < 0xe0 else 3 if b < 0xf0 else 4
		if i + n > bytes {break}
		i += n
		units += 2 if n == 4 else 1
	}
	return units
}

@(private)
utf16_to_utf8_bytes :: proc(text: []u8, units: int) -> int {
	i := 0
	used := 0
	for i < len(text) && used < units {
		b := text[i]
		n := 1 if b < 0x80 else 2 if b < 0xe0 else 3 if b < 0xf0 else 4
		count := 2 if n == 4 else 1
		if used + count > units {break}
		used += count
		i += n
	}
	return i
}
