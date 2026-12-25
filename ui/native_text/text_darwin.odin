#+build darwin
package native_text

import "core:c"
import "core:math"
import "core:mem"
import CF "core:sys/darwin/CoreFoundation"
import CG "core:sys/darwin/CoreGraphics"
import CT "core:sys/darwin/CoreText"

Engine :: struct {
	allocator:  mem.Allocator,
	descriptor: CT.FontDescriptorRef,
}

@(private = "file")
Line :: struct {
	value:    CT.LineRef,
	range:    CF.Range,
	baseline: f32,
	height:   f32,
}

Layout :: struct {
	allocator:      mem.Allocator,
	text:           CF.AttributedStringRef,
	utf8:           []u8,
	lines:          []Line,
	line_count:     int,
	layout_metrics: Metrics,
}

@(private = "file")
UTF8_ENCODING :: CF.StringEncoding(CF.StringBuiltInEncodings.UTF8)

open :: proc(path: cstring) -> ^Engine {
	if path == nil {return nil}
	path_bytes := string(path)
	url := CF.URLCreateFromFileSystemRepresentation(
		nil,
		raw_data(path_bytes),
		CF.Index(len(path_bytes)),
		false,
	)
	if url == nil {return nil}
	descriptors := CT.FontManagerCreateFontDescriptorsFromURL(url)
	CF.Release(url)
	if descriptors == nil {return nil}
	defer CF.Release(descriptors)
	if CF.ArrayGetCount(descriptors) == 0 {return nil}
	engine := new(Engine)
	engine.allocator = context.allocator
	engine.descriptor = CT.FontDescriptorRef(CF.Retain(CF.ArrayGetValueAtIndex(descriptors, 0)))
	return engine
}

close :: proc(engine: ^Engine) {
	if engine == nil {return}
	if engine.descriptor != nil {CF.Release(engine.descriptor)}
	free(engine, engine.allocator)
}

layout :: proc(engine: ^Engine, text: [^]u8, length: c.int, size: f32, weight: c.int) -> ^Layout {
	if engine == nil || length < 0 || !is_finite(size) || size <= 0 {
		return nil
	}
	empty: u8
	ptr := text if text != nil else ([^]u8)(&empty)
	cf_str := CF.StringCreateWithBytes(nil, ptr, CF.Index(length), UTF8_ENCODING, false)
	if cf_str == nil {return nil}

	l := new(Layout)
	l.allocator = context.allocator
	l.utf8 = make([]u8, int(length), l.allocator)
	if length > 0 {mem.copy(raw_data(l.utf8), ptr, int(length))}

	axis := c.int(0x7767_6874) // OpenType wght axis
	number := CF.NumberCreate(nil, .IntType, &axis)
	desc := CT.FontDescriptorCreateCopyWithVariation(engine.descriptor, number, CG.Float(weight))
	CF.Release(number)
	font := CT.FontCreateWithFontDescriptor(desc, CG.Float(size), nil)
	CF.Release(desc)

	keys := [2]rawptr {
		rawptr(CT.kFontAttributeName),
		rawptr(CT.kForegroundColorFromContextAttributeName),
	}
	values := [2]rawptr{rawptr(font), rawptr(CF.kBooleanTrue)}
	attrs := CF.DictionaryCreate(
		nil,
		&keys[0],
		&values[0],
		2,
		&CF.kTypeDictionaryKeyCallBacks,
		&CF.kTypeDictionaryValueCallBacks,
	)
	l.text = CF.AttributedStringCreate(nil, cf_str, attrs)
	CF.Release(attrs)

	total := CF.StringGetLength(cf_str)
	trailing_break := false
	if total > 0 {
		newline_set := CF.CharacterSetGetPredefined(.Newline)
		last_ch := CF.StringGetCharacterAtIndex(cf_str, total - 1)
		trailing_break = bool(CF.CharacterSetIsCharacterMember(newline_set, last_ch))
	}
	CF.Release(cf_str)

	typesetter := CT.TypesetterCreateWithAttributedString(l.text)
	defer {
		CF.Release(typesetter)
		CF.Release(font)
	}
	// One slot per UTF-16 unit is an upper bound on hard lines, plus empty text.
	l.lines = make([]Line, int(total) + 1, l.allocator)

	at := CF.Index(0)
	ink := CG.RectNull
	for {
		count := CT.TypesetterSuggestLineBreak(typesetter, at, 1_000_000_000) if at < total else 0
		if at < total && count <= 0 {break}
		line := &l.lines[l.line_count]
		l.line_count += 1
		line.range = CF.Range{at, count}
		line.value = CT.TypesetterCreateLine(typesetter, line.range)
		ascent, descent, leading: CG.Float
		width := CT.LineGetTypographicBounds(line.value, &ascent, &descent, &leading)
		if ascent + descent <= 0 {
			ascent = CT.FontGetAscent(font)
			descent = CT.FontGetDescent(font)
			leading = CT.FontGetLeading(font)
		}
		line.height = f32(math.ceil(f64(ascent + descent + leading)))
		line.baseline = l.layout_metrics.height + f32(ascent)
		if l.line_count == 1 {l.layout_metrics.baseline = line.baseline}
		l.layout_metrics.height += line.height
		l.layout_metrics.width = max(l.layout_metrics.width, f32(width))
		bounds := CT.LineGetImageBounds(line.value, nil)
		if !CG.RectIsNull(bounds) && !CG.RectIsEmpty(bounds) {
			bounds.origin.y = CG.Float(line.baseline) - CG.RectGetMaxY(bounds)
			ink = CG.RectUnion(ink, bounds)
		}
		at += count
		if at == total && count > 0 && trailing_break {
			trailing_break = false
			continue
		}
		if at >= total {break}
	}
	if !CG.RectIsNull(ink) {
		l.layout_metrics.ink = Rect {
			f32(ink.origin.x),
			f32(ink.origin.y),
			f32(ink.size.width),
			f32(ink.size.height),
		}
	}
	return l
}

destroy :: proc(l: ^Layout) {
	if l == nil {return}
	for i in 0 ..< l.line_count {
		CF.Release(l.lines[i].value)
	}
	if l.text != nil {CF.Release(l.text)}
	delete(l.lines, l.allocator)
	delete(l.utf8, l.allocator)
	free(l, l.allocator)
}

metrics :: proc(l: ^Layout) -> Metrics {
	return l.layout_metrics
}

fit :: proc(l: ^Layout, width: f32) -> c.int {
	if !is_finite(width) || width < 0 || l.line_count == 0 {return -1}
	if l.layout_metrics.width <= width {return c.int(len(l.utf8))}

	base := CF.AttributedStringGetAttributes(l.text, 0, nil)
	attrs := CF.DictionaryCreateMutableCopy(nil, 0, base)
	marker_key := CF.StringCreateWithCString(nil, "spoti.ellipsis", UTF8_ENCODING)
	ellipsis_str := CF.StringCreateWithCString(nil, "…", UTF8_ENCODING)
	defer {
		CF.Release(marker_key)
		CF.Release(ellipsis_str)
	}
	CF.DictionarySetValue(attrs, rawptr(marker_key), rawptr(CF.kBooleanTrue))
	text := CF.AttributedStringCreate(nil, ellipsis_str, CF.DictionaryRef(attrs))
	CF.Release(attrs)
	token := CT.LineCreateWithAttributedString(text)
	CF.Release(text)
	defer CF.Release(token)

	trimmed := CT.LineCreateTruncatedLine(l.lines[0].value, f64(width), .End, token)
	defer if trimmed != nil {CF.Release(trimmed)}

	prefix := c.int(-1)
	if trimmed != nil && CT.LineGetTypographicBounds(token, nil, nil, nil) <= f64(width) {
		prefix = 0
		runs := CT.LineGetGlyphRuns(trimmed)
		for i in 0 ..< CF.ArrayGetCount(runs) {
			run := CT.RunRef(CF.ArrayGetValueAtIndex(runs, i))
			if bool(CF.DictionaryContainsKey(CT.RunGetAttributes(run), rawptr(marker_key))) {
				continue
			}
			rng := CT.RunGetStringRange(run)
			end := c.int(utf16_to_utf8_bytes(l.utf8, int(rng.location + rng.length)))
			if end > prefix {prefix = end}
		}
	}
	return prefix
}

cursor :: proc(l: ^Layout, index: c.int) -> f32 {
	if l.line_count == 0 {return 0}
	units := CF.Index(utf8_to_utf16_units(l.utf8, int(index)))
	return f32(CT.LineGetOffsetForStringIndex(l.lines[0].value, units, nil))
}

hit :: proc(l: ^Layout, x: f32, nearest: c.int) -> c.int {
	if l.line_count == 0 {return 0}
	line := l.lines[0].value
	at := CT.LineGetStringIndexForPosition(line, CG.Point{CG.Float(x), 0})
	if at == CF.kNotFound {
		return 0 if x <= 0 else c.int(len(l.utf8))
	}
	if nearest == 0 && at > 0 {
		// Double-click uses the cluster under the pointer, not its nearest edge.
		here := CT.LineGetOffsetForStringIndex(line, at, nil)
		before := CT.LineGetOffsetForStringIndex(line, at - 1, nil)
		gx := CG.Float(x)
		if (before <= gx && gx < here) || (here < gx && gx <= before) {
			at -= 1
		}
	}
	return c.int(utf16_to_utf8_bytes(l.utf8, int(at)))
}

selection :: proc(l: ^Layout, start, end: c.int, rects: [^]Rect, capacity: c.int) -> c.int {
	if l.line_count == 0 {return 0}
	line := l.lines[0].value
	first := CF.Index(utf8_to_utf16_units(l.utf8, int(start)))
	last := CF.Index(utf8_to_utf16_units(l.utf8, int(end)))
	runs := CT.LineGetGlyphRuns(line)
	count: c.int
	for i in 0 ..< CF.ArrayGetCount(runs) {
		run := CT.RunRef(CF.ArrayGetValueAtIndex(runs, i))
		rng := CT.RunGetStringRange(run)
		a := max(first, rng.location)
		b := min(last, rng.location + rng.length)
		if a >= b {continue}
		left := max(CG.Float)
		right := -max(CG.Float)
		for g in 0 ..< CT.RunGetGlyphCount(run) {
			position: CG.Point
			advance: CG.Size
			CT.RunGetPositions(run, CF.Range{g, 1}, &position)
			CT.RunGetAdvances(run, CF.Range{g, 1}, &advance)
			left = min(left, position.x)
			right = max(right, position.x + advance.width)
		}
		secondary_a, secondary_b: CG.Float
		x := CT.LineGetOffsetForStringIndex(line, a, &secondary_a)
		y := CT.LineGetOffsetForStringIndex(line, b, &secondary_b)
		if x < left - 0.01 || x > right + 0.01 {x = secondary_a}
		if y < left - 0.01 || y > right + 0.01 {y = secondary_b}
		if count < capacity {
			rects[count] = Rect{f32(min(x, y)), 0, f32(abs(x - y)), l.lines[0].height}
		}
		count += 1
	}
	return count
}

render :: proc(l: ^Layout, r, g, b: u8) -> Image {
	image := alloc_image(l.layout_metrics.ink)
	if image.pixels == nil {return image}
	space := CG.ColorSpaceCreateDeviceRGB()
	bitmap_info := CG.BitmapInfo(
		u32(CG.BitmapInfo.ByteOrder32Little) | u32(CG.ImageAlphaInfo.PremultipliedFirst),
	)
	ctx := CG.BitmapContextCreate(
		image.pixels,
		uint(image.width),
		uint(image.height),
		8,
		uint(image.stride),
		space,
		bitmap_info,
	)
	CG.ColorSpaceRelease(space)
	if ctx == nil {
		free(image.pixels)
		image.pixels = nil
		return image
	}
	CG.ContextSetShouldSmoothFonts(ctx, false)
	CG.ContextSetShouldAntialias(ctx, true)
	CG.ContextSetTextMatrix(ctx, CG.AffineTransformIdentity)
	CG.ContextSetRGBFillColor(
		ctx,
		CG.Float(r) / 255.0,
		CG.Float(g) / 255.0,
		CG.Float(b) / 255.0,
		1,
	)
	for i in 0 ..< l.line_count {
		CG.ContextSetTextPosition(
			ctx,
			CG.Float(-image.x),
			CG.Float(image.height + image.y) - CG.Float(l.lines[i].baseline),
		)
		CT.LineDraw(l.lines[i].value, ctx)
	}
	CG.ContextRelease(ctx)
	return image
}
