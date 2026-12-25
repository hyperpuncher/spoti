#+build windows
package native_text

import "core:c"
import "core:mem"
import win "core:sys/windows"

foreign import dwrite_lib "system:dwrite.lib"
foreign import d2d1_lib "system:d2d1.lib"
foreign import kernel32_extra "system:kernel32.lib"

@(default_calling_convention = "system")
foreign dwrite_lib {
	DWriteCreateFactory :: proc(factoryType: u32, iid: win.REFIID, factory: ^rawptr) -> win.HRESULT ---
}

@(default_calling_convention = "system")
foreign d2d1_lib {
	D2D1CreateFactory :: proc(factoryType: u32, riid: win.REFIID, options: rawptr, factory: ^rawptr) -> win.HRESULT ---
}

@(default_calling_convention = "system")
foreign kernel32_extra {
	GetUserDefaultLocaleName :: proc(lpLocaleName: win.LPWSTR, cchLocaleName: c.int) -> c.int ---
	GetStringTypeW :: proc(dwInfoType: win.DWORD, lpSrcStr: win.LPCWSTR, cchSrc: c.int, lpCharType: [^]win.WORD) -> win.BOOL ---
}

@(private = "file")
CT_CTYPE2 :: win.DWORD(0x0002)
@(private = "file")
C2_LEFTTORIGHT :: win.WORD(0x0001)
@(private = "file")
C2_RIGHTTOLEFT :: win.WORD(0x0002)

@(private = "file")
DWRITE_FACTORY_TYPE_ISOLATED :: u32(1)
@(private = "file")
DWRITE_FONT_STYLE_NORMAL :: u32(0)
@(private = "file")
DWRITE_FONT_STRETCH_NORMAL :: u32(5)
@(private = "file")
DWRITE_WORD_WRAPPING_NO_WRAP :: u32(1)
@(private = "file")
DWRITE_READING_DIRECTION_RIGHT_TO_LEFT :: u32(1)
@(private = "file")
DWRITE_TRIMMING_GRANULARITY_NONE :: u32(0)
@(private = "file")
DWRITE_TRIMMING_GRANULARITY_CHARACTER :: u32(1)

@(private = "file")
D2D1_FACTORY_TYPE_SINGLE_THREADED :: u32(0)
@(private = "file")
D2D1_RENDER_TARGET_TYPE_SOFTWARE :: u32(1)
@(private = "file")
DXGI_FORMAT_B8G8R8A8_UNORM :: u32(0x57)
@(private = "file")
D2D1_ALPHA_MODE_PREMULTIPLIED :: u32(1)
@(private = "file")
D2D1_TEXT_ANTIALIAS_MODE_GRAYSCALE :: u32(2)
@(private = "file")
D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT :: u32(0x0000_0004)

@(private = "file")
WIC_BITMAP_CACHE_ON_LOAD :: u32(0x2)
@(private = "file")
WIC_BITMAP_LOCK_READ :: win.DWORD(0x1)

@(private = "file")
IID_IDWriteFactory5 := win.GUID {
	0x958d_b99a,
	0xbe2a,
	0x4f09,
	{0xaf, 0x7d, 0x65, 0x18, 0x98, 0x03, 0xd1, 0xd3},
}
@(private = "file")
IID_ID2D1Factory := win.GUID {
	0x0615_2247,
	0x6f50,
	0x465a,
	{0x92, 0x45, 0x11, 0x8b, 0xfd, 0x3b, 0x60, 0x07},
}
@(private = "file")
CLSID_WICImagingFactory := win.GUID {
	0xcaca_f262,
	0x9370,
	0x4615,
	{0xa1, 0x3b, 0x9f, 0x55, 0x39, 0xda, 0x4c, 0x0a},
}
@(private = "file")
IID_IWICImagingFactory := win.GUID {
	0xec5e_c8a9,
	0xc395,
	0x4314,
	{0x9c, 0x77, 0x54, 0xd7, 0xa9, 0x35, 0xff, 0x70},
}
@(private = "file")
GUID_WICPixelFormat32bppPBGRA := win.GUID {
	0x6fdd_c324,
	0x4e03,
	0x4bfe,
	{0xb1, 0x85, 0x3d, 0x77, 0x76, 0x8d, 0xc9, 0x10},
}

@(private = "file")
DWRITE_TEXT_METRICS :: struct {
	left:                                f32,
	top:                                 f32,
	width:                               f32,
	width_including_trailing_whitespace: f32,
	height:                              f32,
	layout_width:                        f32,
	layout_height:                       f32,
	max_bidi_reordering_depth:           u32,
	line_count:                          u32,
}

@(private = "file")
DWRITE_OVERHANG_METRICS :: struct {
	left, top, right, bottom: f32,
}

@(private = "file")
DWRITE_LINE_METRICS :: struct {
	length:                     u32,
	trailing_whitespace_length: u32,
	newline_length:             u32,
	height:                     f32,
	baseline:                   f32,
	is_trimmed:                 win.BOOL,
}

@(private = "file")
DWRITE_INLINE_OBJECT_METRICS :: struct {
	width:             f32,
	height:            f32,
	baseline:          f32,
	supports_sideways: win.BOOL,
}

@(private = "file")
DWRITE_TRIMMING :: struct {
	granularity:     u32,
	delimiter:       u32,
	delimiter_count: u32,
}

@(private = "file")
DWRITE_HIT_TEST_METRICS :: struct {
	text_position: u32,
	length:        u32,
	left:          f32,
	top:           f32,
	width:         f32,
	height:        f32,
	bidi_level:    u32,
	is_text:       win.BOOL,
	is_trimmed:    win.BOOL,
}

@(private = "file")
D2D1_PIXEL_FORMAT :: struct {
	format:     u32,
	alpha_mode: u32,
}

@(private = "file")
D2D1_RENDER_TARGET_PROPERTIES :: struct {
	type:         u32,
	pixel_format: D2D1_PIXEL_FORMAT,
	dpi_x:        f32,
	dpi_y:        f32,
	usage:        u32,
	min_level:    u32,
}

@(private = "file")
D2D1_COLOR_F :: struct {
	r, g, b, a: f32,
}

@(private = "file")
D2D1_POINT_2F :: struct {
	x, y: f32,
}

@(private = "file")
WICRect :: struct {
	x, y, width, height: c.int,
}

@(private = "file")
IDWriteFontFile :: struct {
	#subtype iunknown: win.IUnknown,
}

@(private = "file")
IDWriteFontSet :: struct {
	#subtype iunknown: win.IUnknown,
}

@(private = "file")
IDWriteFontCollection1 :: struct {
	#subtype iunknown: win.IUnknown,
}

@(private = "file")
IDWriteFontSetBuilder1 :: struct #raw_union {
	#subtype iunknown: win.IUnknown,
	using vtbl:        ^IDWriteFontSetBuilder1_VTable,
}
@(private = "file")
IDWriteFontSetBuilder1_VTable :: struct {
	using iunknown_vtable: win.IUnknown_VTable,
	_pad3_5:               [3]rawptr,
	CreateFontSet:         proc "com" (
		this: ^IDWriteFontSetBuilder1,
		font_set: ^^IDWriteFontSet,
	) -> win.HRESULT,
	AddFontFile:           proc "com" (
		this: ^IDWriteFontSetBuilder1,
		font_file: ^IDWriteFontFile,
	) -> win.HRESULT,
}
#assert(offset_of(IDWriteFontSetBuilder1_VTable, CreateFontSet) == 6 * size_of(rawptr))
#assert(offset_of(IDWriteFontSetBuilder1_VTable, AddFontFile) == 7 * size_of(rawptr))

@(private = "file")
IDWriteInlineObject :: struct #raw_union {
	#subtype iunknown: win.IUnknown,
	using vtbl:        ^IDWriteInlineObject_VTable,
}
@(private = "file")
IDWriteInlineObject_VTable :: struct {
	using iunknown_vtable: win.IUnknown_VTable,
	_pad3:                 rawptr,
	GetMetrics:            proc "com" (
		this: ^IDWriteInlineObject,
		metrics: ^DWRITE_INLINE_OBJECT_METRICS,
	) -> win.HRESULT,
}
#assert(offset_of(IDWriteInlineObject_VTable, GetMetrics) == 4 * size_of(rawptr))

@(private = "file")
IDWriteTextFormat :: struct #raw_union {
	#subtype iunknown: win.IUnknown,
	using vtbl:        ^IDWriteTextFormat_VTable,
}
@(private = "file")
IDWriteTextFormat_VTable :: struct {
	using iunknown_vtable: win.IUnknown_VTable,
	_pad3_4:               [2]rawptr,
	SetWordWrapping:       proc "com" (this: ^IDWriteTextFormat, wrapping: u32) -> win.HRESULT,
	SetReadingDirection:   proc "com" (this: ^IDWriteTextFormat, direction: u32) -> win.HRESULT,
	_pad7_8:               [2]rawptr,
	SetTrimming:           proc "com" (
		this: ^IDWriteTextFormat,
		options: ^DWRITE_TRIMMING,
		sign: ^IDWriteInlineObject,
	) -> win.HRESULT,
	_pad10_13:             [4]rawptr,
	GetReadingDirection:   proc "com" (this: ^IDWriteTextFormat) -> u32,
	_pad15_27:             [13]rawptr,
}
#assert(offset_of(IDWriteTextFormat_VTable, SetWordWrapping) == 5 * size_of(rawptr))
#assert(offset_of(IDWriteTextFormat_VTable, SetReadingDirection) == 6 * size_of(rawptr))
#assert(offset_of(IDWriteTextFormat_VTable, SetTrimming) == 9 * size_of(rawptr))
#assert(offset_of(IDWriteTextFormat_VTable, GetReadingDirection) == 14 * size_of(rawptr))
#assert(size_of(IDWriteTextFormat_VTable) == 28 * size_of(rawptr))

@(private = "file")
IDWriteTextLayout :: struct #raw_union {
	#subtype text_format: IDWriteTextFormat,
	using vtbl:           ^IDWriteTextLayout_VTable,
}
@(private = "file")
IDWriteTextLayout_VTable :: struct {
	using text_format_vtable: IDWriteTextFormat_VTable,
	SetMaxWidth:              proc "com" (this: ^IDWriteTextLayout, max_width: f32) -> win.HRESULT,
	SetMaxHeight:             proc "com" (
		this: ^IDWriteTextLayout,
		max_height: f32,
	) -> win.HRESULT,
	_pad30_41:                [12]rawptr,
	GetMaxWidth:              proc "com" (this: ^IDWriteTextLayout) -> f32,
	_pad43_58:                [16]rawptr,
	GetLineMetrics:           proc "com" (
		this: ^IDWriteTextLayout,
		metrics: [^]DWRITE_LINE_METRICS,
		max_count: u32,
		actual_count: ^u32,
	) -> win.HRESULT,
	GetMetrics:               proc "com" (
		this: ^IDWriteTextLayout,
		metrics: ^DWRITE_TEXT_METRICS,
	) -> win.HRESULT,
	GetOverhangMetrics:       proc "com" (
		this: ^IDWriteTextLayout,
		overhangs: ^DWRITE_OVERHANG_METRICS,
	) -> win.HRESULT,
	_pad62_63:                [2]rawptr,
	HitTestPoint:             proc "com" (
		this: ^IDWriteTextLayout,
		x, y: f32,
		is_trailing: ^win.BOOL,
		is_inside: ^win.BOOL,
		metrics: ^DWRITE_HIT_TEST_METRICS,
	) -> win.HRESULT,
	HitTestTextPosition:      proc "com" (
		this: ^IDWriteTextLayout,
		pos: u32,
		is_trailing: win.BOOL,
		x, y: ^f32,
		metrics: ^DWRITE_HIT_TEST_METRICS,
	) -> win.HRESULT,
	HitTestTextRange:         proc "com" (
		this: ^IDWriteTextLayout,
		pos, length: u32,
		origin_x, origin_y: f32,
		metrics: [^]DWRITE_HIT_TEST_METRICS,
		max_count: u32,
		actual_count: ^u32,
	) -> win.HRESULT,
}
#assert(offset_of(IDWriteTextLayout_VTable, SetMaxWidth) == 28 * size_of(rawptr))
#assert(offset_of(IDWriteTextLayout_VTable, SetMaxHeight) == 29 * size_of(rawptr))
#assert(offset_of(IDWriteTextLayout_VTable, GetMaxWidth) == 42 * size_of(rawptr))
#assert(offset_of(IDWriteTextLayout_VTable, GetLineMetrics) == 59 * size_of(rawptr))
#assert(offset_of(IDWriteTextLayout_VTable, GetMetrics) == 60 * size_of(rawptr))
#assert(offset_of(IDWriteTextLayout_VTable, GetOverhangMetrics) == 61 * size_of(rawptr))
#assert(offset_of(IDWriteTextLayout_VTable, HitTestPoint) == 64 * size_of(rawptr))
#assert(offset_of(IDWriteTextLayout_VTable, HitTestTextPosition) == 65 * size_of(rawptr))
#assert(offset_of(IDWriteTextLayout_VTable, HitTestTextRange) == 66 * size_of(rawptr))

@(private = "file")
IDWriteFactory5 :: struct #raw_union {
	#subtype iunknown: win.IUnknown,
	using vtbl:        ^IDWriteFactory5_VTable,
}
@(private = "file")
IDWriteFactory5_VTable :: struct {
	using iunknown_vtable:           win.IUnknown_VTable,
	_pad3_6:                         [4]rawptr,
	CreateFontFileReference:         proc "com" (
		this: ^IDWriteFactory5,
		file_path: win.LPCWSTR,
		last_write_time: rawptr,
		font_file: ^^IDWriteFontFile,
	) -> win.HRESULT,
	_pad8_14:                        [7]rawptr,
	CreateTextFormat:                proc "com" (
		this: ^IDWriteFactory5,
		family_name: win.LPCWSTR,
		collection: ^IDWriteFontCollection1,
		weight, style, stretch: u32,
		size: f32,
		locale: win.LPCWSTR,
		format: ^^IDWriteTextFormat,
	) -> win.HRESULT,
	_pad16_17:                       [2]rawptr,
	CreateTextLayout:                proc "com" (
		this: ^IDWriteFactory5,
		text: win.LPCWSTR,
		length: u32,
		format: ^IDWriteTextFormat,
		max_width, max_height: f32,
		layout: ^^IDWriteTextLayout,
	) -> win.HRESULT,
	_pad19:                          rawptr,
	CreateEllipsisTrimmingSign:      proc "com" (
		this: ^IDWriteFactory5,
		format: ^IDWriteTextFormat,
		sign: ^^IDWriteInlineObject,
	) -> win.HRESULT,
	_pad21_36:                       [16]rawptr,
	CreateFontCollectionFromFontSet: proc "com" (
		this: ^IDWriteFactory5,
		font_set: ^IDWriteFontSet,
		collection: ^^IDWriteFontCollection1,
	) -> win.HRESULT,
	_pad38_42:                       [5]rawptr,
	CreateFontSetBuilder1:           proc "com" (
		this: ^IDWriteFactory5,
		builder: ^^IDWriteFontSetBuilder1,
	) -> win.HRESULT,
}
#assert(offset_of(IDWriteFactory5_VTable, CreateFontFileReference) == 7 * size_of(rawptr))
#assert(offset_of(IDWriteFactory5_VTable, CreateTextFormat) == 15 * size_of(rawptr))
#assert(offset_of(IDWriteFactory5_VTable, CreateTextLayout) == 18 * size_of(rawptr))
#assert(offset_of(IDWriteFactory5_VTable, CreateEllipsisTrimmingSign) == 20 * size_of(rawptr))
#assert(offset_of(IDWriteFactory5_VTable, CreateFontCollectionFromFontSet) == 37 * size_of(rawptr))
#assert(offset_of(IDWriteFactory5_VTable, CreateFontSetBuilder1) == 43 * size_of(rawptr))

@(private = "file")
ID2D1SolidColorBrush :: struct {
	#subtype iunknown: win.IUnknown,
}

@(private = "file")
ID2D1RenderTarget :: struct #raw_union {
	#subtype iunknown: win.IUnknown,
	using vtbl:        ^ID2D1RenderTarget_VTable,
}
@(private = "file")
ID2D1RenderTarget_VTable :: struct {
	using iunknown_vtable: win.IUnknown_VTable,
	_pad3_7:               [5]rawptr,
	CreateSolidColorBrush: proc "com" (
		this: ^ID2D1RenderTarget,
		color: ^D2D1_COLOR_F,
		props: rawptr,
		brush: ^^ID2D1SolidColorBrush,
	) -> win.HRESULT,
	_pad9_27:              [19]rawptr,
	DrawTextLayout:        proc "com" (
		this: ^ID2D1RenderTarget,
		origin: D2D1_POINT_2F,
		layout: ^IDWriteTextLayout,
		brush: ^ID2D1SolidColorBrush,
		options: u32,
	),
	_pad29_33:             [5]rawptr,
	SetTextAntialiasMode:  proc "com" (this: ^ID2D1RenderTarget, mode: u32),
	_pad35_46:             [12]rawptr,
	Clear:                 proc "com" (this: ^ID2D1RenderTarget, color: ^D2D1_COLOR_F),
	BeginDraw:             proc "com" (this: ^ID2D1RenderTarget),
	EndDraw:               proc "com" (this: ^ID2D1RenderTarget, tag1, tag2: ^u64) -> win.HRESULT,
}
#assert(offset_of(ID2D1RenderTarget_VTable, CreateSolidColorBrush) == 8 * size_of(rawptr))
#assert(offset_of(ID2D1RenderTarget_VTable, DrawTextLayout) == 28 * size_of(rawptr))
#assert(offset_of(ID2D1RenderTarget_VTable, SetTextAntialiasMode) == 34 * size_of(rawptr))
#assert(offset_of(ID2D1RenderTarget_VTable, Clear) == 47 * size_of(rawptr))
#assert(offset_of(ID2D1RenderTarget_VTable, BeginDraw) == 48 * size_of(rawptr))
#assert(offset_of(ID2D1RenderTarget_VTable, EndDraw) == 49 * size_of(rawptr))

@(private = "file")
IWICBitmapLock :: struct #raw_union {
	#subtype iunknown: win.IUnknown,
	using vtbl:        ^IWICBitmapLock_VTable,
}
@(private = "file")
IWICBitmapLock_VTable :: struct {
	using iunknown_vtable: win.IUnknown_VTable,
	_pad3:                 rawptr,
	GetStride:             proc "com" (this: ^IWICBitmapLock, stride: ^u32) -> win.HRESULT,
	GetDataPointer:        proc "com" (
		this: ^IWICBitmapLock,
		size: ^u32,
		data: ^[^]u8,
	) -> win.HRESULT,
}
#assert(offset_of(IWICBitmapLock_VTable, GetStride) == 4 * size_of(rawptr))
#assert(offset_of(IWICBitmapLock_VTable, GetDataPointer) == 5 * size_of(rawptr))

@(private = "file")
IWICBitmap :: struct #raw_union {
	#subtype iunknown: win.IUnknown,
	using vtbl:        ^IWICBitmap_VTable,
}
@(private = "file")
IWICBitmap_VTable :: struct {
	using iunknown_vtable: win.IUnknown_VTable,
	_pad3_7:               [5]rawptr,
	Lock:                  proc "com" (
		this: ^IWICBitmap,
		rect: ^WICRect,
		flags: win.DWORD,
		lock: ^^IWICBitmapLock,
	) -> win.HRESULT,
}
#assert(offset_of(IWICBitmap_VTable, Lock) == 8 * size_of(rawptr))

@(private = "file")
ID2D1Factory :: struct #raw_union {
	#subtype iunknown: win.IUnknown,
	using vtbl:        ^ID2D1Factory_VTable,
}
@(private = "file")
ID2D1Factory_VTable :: struct {
	using iunknown_vtable:       win.IUnknown_VTable,
	_pad3_12:                    [10]rawptr,
	CreateWicBitmapRenderTarget: proc "com" (
		this: ^ID2D1Factory,
		target: ^IWICBitmap,
		props: ^D2D1_RENDER_TARGET_PROPERTIES,
		render_target: ^^ID2D1RenderTarget,
	) -> win.HRESULT,
}
#assert(offset_of(ID2D1Factory_VTable, CreateWicBitmapRenderTarget) == 13 * size_of(rawptr))

@(private = "file")
IWICImagingFactory :: struct #raw_union {
	#subtype iunknown: win.IUnknown,
	using vtbl:        ^IWICImagingFactory_VTable,
}
@(private = "file")
IWICImagingFactory_VTable :: struct {
	using iunknown_vtable: win.IUnknown_VTable,
	_pad3_16:              [14]rawptr,
	CreateBitmap:          proc "com" (
		this: ^IWICImagingFactory,
		width, height: u32,
		format: ^win.GUID,
		option: u32,
		bitmap: ^^IWICBitmap,
	) -> win.HRESULT,
}
#assert(offset_of(IWICImagingFactory_VTable, CreateBitmap) == 17 * size_of(rawptr))

@(private = "file")
com_release :: proc(p: ^^$T) {
	if p^ != nil {
		(^win.IUnknown)(p^)->Release()
		p^ = nil
	}
}

Engine :: struct {
	allocator: mem.Allocator,
	write:     ^IDWriteFactory5,
	fonts:     ^IDWriteFontCollection1,
	draw:      ^ID2D1Factory,
	images:    ^IWICImagingFactory,
	apartment: bool,
}

Layout :: struct {
	allocator:      mem.Allocator,
	engine:         ^Engine,
	value:          ^IDWriteTextLayout,
	text:           []u8,
	layout_metrics: Metrics,
}

open :: proc(path: cstring) -> ^Engine {
	if path == nil {return nil}
	e := new(Engine)
	e.allocator = context.allocator
	e.apartment = win.SUCCEEDED(win.CoInitializeEx(nil, .APARTMENTTHREADED))
	path_bytes := ([^]u8)(path)
	n := win.MultiByteToWideChar(win.CP_UTF8, win.MB_ERR_INVALID_CHARS, path_bytes, -1, nil, 0)
	if n <= 0 {
		close(e)
		return nil
	}
	wide := make([]u16, int(n))
	defer delete(wide)
	file: ^IDWriteFontFile
	builder: ^IDWriteFontSetBuilder1
	set: ^IDWriteFontSet
	defer {
		com_release(&set)
		com_release(&builder)
		com_release(&file)
	}
	write_raw, draw_raw, images_raw: rawptr
	ok :=
		win.MultiByteToWideChar(
			win.CP_UTF8,
			win.MB_ERR_INVALID_CHARS,
			path_bytes,
			-1,
			raw_data(wide),
			n,
		) >
			0 &&
		win.SUCCEEDED(
			DWriteCreateFactory(DWRITE_FACTORY_TYPE_ISOLATED, &IID_IDWriteFactory5, &write_raw),
		)
	e.write = (^IDWriteFactory5)(write_raw)
	if ok {
		ok =
			win.SUCCEEDED(
				e.write->CreateFontFileReference(cstring16(raw_data(wide)), nil, &file),
			) &&
			win.SUCCEEDED(e.write->CreateFontSetBuilder1(&builder)) &&
			win.SUCCEEDED(builder->AddFontFile(file)) &&
			win.SUCCEEDED(builder->CreateFontSet(&set)) &&
			win.SUCCEEDED(e.write->CreateFontCollectionFromFontSet(set, &e.fonts)) &&
			win.SUCCEEDED(
				D2D1CreateFactory(
					D2D1_FACTORY_TYPE_SINGLE_THREADED,
					&IID_ID2D1Factory,
					nil,
					&draw_raw,
				),
			)
		e.draw = (^ID2D1Factory)(draw_raw)
	}
	if ok {
		ok = win.SUCCEEDED(
			win.CoCreateInstance(
				&CLSID_WICImagingFactory,
				nil,
				win.CLSCTX_INPROC_SERVER,
				&IID_IWICImagingFactory,
				&images_raw,
			),
		)
		e.images = (^IWICImagingFactory)(images_raw)
	}
	if !ok {
		close(e)
		return nil
	}
	return e
}

close :: proc(e: ^Engine) {
	if e == nil {return}
	com_release(&e.images)
	com_release(&e.draw)
	com_release(&e.fonts)
	com_release(&e.write)
	if e.apartment {win.CoUninitialize()}
	free(e, e.allocator)
}

layout :: proc(e: ^Engine, text: [^]u8, length: c.int, size: f32, weight: c.int) -> ^Layout {
	if e == nil || length < 0 || !is_finite(size) || size <= 0 {return nil}
	n :=
		win.MultiByteToWideChar(win.CP_UTF8, win.MB_ERR_INVALID_CHARS, text, length, nil, 0) if length > 0 else 0
	if length > 0 && n <= 0 {return nil}
	wide := make([]u16, int(n) + 1)
	defer delete(wide)
	if length > 0 {
		_ = win.MultiByteToWideChar(
			win.CP_UTF8,
			win.MB_ERR_INVALID_CHARS,
			text,
			length,
			raw_data(wide),
			n,
		)
	}
	l := new(Layout)
	l.allocator = context.allocator
	l.engine = e
	l.text = make([]u8, int(length), l.allocator)
	if length > 0 {mem.copy(raw_data(l.text), text, int(length))}

	locale: [win.LOCALE_NAME_MAX_LENGTH]u16
	_ = GetUserDefaultLocaleName(&locale[0], win.LOCALE_NAME_MAX_LENGTH)
	format: ^IDWriteTextFormat
	hr := e.write->CreateTextFormat(
		win.L("Geist"),
		e.fonts,
		u32(weight),
		DWRITE_FONT_STYLE_NORMAL,
		DWRITE_FONT_STRETCH_NORMAL,
		size,
		cstring16(&locale[0]),
		&format,
	)
	if win.SUCCEEDED(hr) {
		_ = format->SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP)
		// The layout engine resolves bidi runs. Select the paragraph's natural
		// base direction with the operating system's Unicode classification.
		if n > 0 {
			types := make([]win.WORD, int(n))
			defer delete(types)
			if GetStringTypeW(CT_CTYPE2, cstring16(raw_data(wide)), n, raw_data(types)) {
				for i in 0 ..< int(n) {
					if types[i] == C2_RIGHTTOLEFT {
						_ = format->SetReadingDirection(DWRITE_READING_DIRECTION_RIGHT_TO_LEFT)
						break
					}
					if types[i] == C2_LEFTTORIGHT {break}
				}
			}
		}
		hr = e.write->CreateTextLayout(
			cstring16(raw_data(wide)),
			u32(n),
			format,
			1_000_000,
			1_000_000,
			&l.value,
		)
	}
	com_release(&format)
	if win.FAILED(hr) {
		destroy(l)
		return nil
	}

	m: DWRITE_TEXT_METRICS
	_ = l.value->GetMetrics(&m)
	// Tight layout bounds also avoid cancellation error in overhang metrics.
	_ = l.value->SetMaxWidth(max(f32(1), m.width_including_trailing_whitespace))
	_ = l.value->SetMaxHeight(max(f32(1), m.height))
	_ = l.value->GetMetrics(&m)
	ink: DWRITE_OVERHANG_METRICS
	_ = l.value->GetOverhangMetrics(&ink)
	count: u32
	_ = l.value->GetLineMetrics(nil, 0, &count)
	baseline := size
	if count > 0 {
		lines := make([]DWRITE_LINE_METRICS, int(count))
		defer delete(lines)
		if win.SUCCEEDED(l.value->GetLineMetrics(raw_data(lines), count, &count)) && count > 0 {
			baseline = lines[0].baseline
		}
	}
	l.layout_metrics = Metrics {
		width    = m.width_including_trailing_whitespace,
		height   = m.height,
		baseline = baseline,
		ink      = Rect {
			-ink.left,
			-ink.top,
			m.layout_width + ink.left + ink.right,
			m.layout_height + ink.top + ink.bottom,
		},
	}
	return l
}

destroy :: proc(l: ^Layout) {
	if l == nil {return}
	com_release(&l.value)
	delete(l.text, l.allocator)
	free(l, l.allocator)
}

metrics :: proc(l: ^Layout) -> Metrics {
	return l.layout_metrics
}

fit :: proc(l: ^Layout, width: f32) -> c.int {
	if !is_finite(width) || width < 0 {return -1}
	if l.layout_metrics.width <= width {return c.int(len(l.text))}
	ellipsis: ^IDWriteInlineObject
	if win.FAILED(l.engine.write->CreateEllipsisTrimmingSign(&l.value.text_format, &ellipsis)) {
		return -1
	}
	defer com_release(&ellipsis)
	em: DWRITE_INLINE_OBJECT_METRICS
	_ = ellipsis->GetMetrics(&em)
	if em.width > width {return -1}
	old_width := l.value->GetMaxWidth()
	trimming := DWRITE_TRIMMING {
		granularity = DWRITE_TRIMMING_GRANULARITY_CHARACTER,
	}
	_ = l.value->SetTrimming(&trimming, ellipsis)
	_ = l.value->SetMaxWidth(max(width, f32(0.001)))
	trailing, inside: win.BOOL
	hit_metrics: DWRITE_HIT_TEST_METRICS
	// The trimming sign is the last visual cluster in reading direction.
	rtl := l.value->GetReadingDirection() == DWRITE_READING_DIRECTION_RIGHT_TO_LEFT
	_ = l.value->HitTestPoint(
		0 if rtl else width,
		l.layout_metrics.baseline / 2,
		&trailing,
		&inside,
		&hit_metrics,
	)
	prefix := c.int(utf16_to_utf8_bytes(l.text, int(hit_metrics.text_position)))
	trimming.granularity = DWRITE_TRIMMING_GRANULARITY_NONE
	_ = l.value->SetTrimming(&trimming, nil)
	_ = l.value->SetMaxWidth(old_width)
	return prefix
}

cursor :: proc(l: ^Layout, index: c.int) -> f32 {
	if len(l.text) == 0 {return 0}
	x, y: f32
	hit_metrics: DWRITE_HIT_TEST_METRICS
	units := u32(utf8_to_utf16_units(l.text, int(index)))
	if win.FAILED(l.value->HitTestTextPosition(units, win.FALSE, &x, &y, &hit_metrics)) {return 0}
	return x
}

hit :: proc(l: ^Layout, x: f32, nearest: c.int) -> c.int {
	if len(l.text) == 0 {return 0}
	trailing, inside: win.BOOL
	hit_metrics: DWRITE_HIT_TEST_METRICS
	if win.FAILED(
		l.value->HitTestPoint(x, l.layout_metrics.baseline / 2, &trailing, &inside, &hit_metrics),
	) {
		return 0
	}
	units := hit_metrics.text_position + (hit_metrics.length if nearest != 0 && trailing else 0)
	return c.int(utf16_to_utf8_bytes(l.text, int(units)))
}

selection :: proc(l: ^Layout, start, end: c.int, rects: [^]Rect, capacity: c.int) -> c.int {
	first := u32(utf8_to_utf16_units(l.text, int(start)))
	length := u32(utf8_to_utf16_units(l.text, int(end))) - first
	count: u32
	_ = l.value->HitTestTextRange(first, length, 0, 0, nil, 0, &count)
	if count == 0 {return 0}
	hits := make([]DWRITE_HIT_TEST_METRICS, int(count))
	defer delete(hits)
	if win.SUCCEEDED(
		l.value->HitTestTextRange(first, length, 0, 0, raw_data(hits), count, &count),
	) {
		limit := min(int(count), int(capacity))
		for i in 0 ..< limit {
			rects[i] = Rect{hits[i].left, hits[i].top, hits[i].width, hits[i].height}
		}
		return c.int(count)
	}
	return 0
}

render :: proc(l: ^Layout, r, g, b: u8) -> Image {
	image := alloc_image(l.layout_metrics.ink)
	if image.pixels == nil {return image}
	bitmap: ^IWICBitmap
	target: ^ID2D1RenderTarget
	brush: ^ID2D1SolidColorBrush
	lock: ^IWICBitmapLock
	defer {
		com_release(&lock)
		com_release(&brush)
		com_release(&target)
		com_release(&bitmap)
	}
	props := D2D1_RENDER_TARGET_PROPERTIES {
		type = D2D1_RENDER_TARGET_TYPE_SOFTWARE,
		pixel_format = {
			format = DXGI_FORMAT_B8G8R8A8_UNORM,
			alpha_mode = D2D1_ALPHA_MODE_PREMULTIPLIED,
		},
		dpi_x = 96,
		dpi_y = 96,
	}
	color := D2D1_COLOR_F{f32(r) / 255.0, f32(g) / 255.0, f32(b) / 255.0, 1.0}
	ok :=
		win.SUCCEEDED(
			l.engine.images->CreateBitmap(
				u32(image.width),
				u32(image.height),
				&GUID_WICPixelFormat32bppPBGRA,
				WIC_BITMAP_CACHE_ON_LOAD,
				&bitmap,
			),
		) &&
		win.SUCCEEDED(l.engine.draw->CreateWicBitmapRenderTarget(bitmap, &props, &target)) &&
		win.SUCCEEDED(target->CreateSolidColorBrush(&color, nil, &brush))
	if ok {
		clear := D2D1_COLOR_F{0, 0, 0, 0}
		target->SetTextAntialiasMode(D2D1_TEXT_ANTIALIAS_MODE_GRAYSCALE)
		target->BeginDraw()
		target->Clear(&clear)
		target->DrawTextLayout(
			D2D1_POINT_2F{f32(-image.x), f32(-image.y)},
			l.value,
			brush,
			D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT,
		)
		ok = win.SUCCEEDED(target->EndDraw(nil, nil))
	}
	if ok {
		rect := WICRect{0, 0, image.width, image.height}
		ok = win.SUCCEEDED(bitmap->Lock(&rect, WIC_BITMAP_LOCK_READ, &lock))
		if ok {
			bytes, stride: u32
			pixels: [^]u8
			ok =
				win.SUCCEEDED(lock->GetStride(&stride)) &&
				win.SUCCEEDED(lock->GetDataPointer(&bytes, &pixels))
			if ok {
				for y in 0 ..< int(image.height) {
					mem.copy(
						image.pixels[y * int(image.stride):],
						pixels[y * int(stride):],
						int(image.stride),
					)
				}
			}
		}
	}
	if !ok {
		free(image.pixels)
		image.pixels = nil
	}
	return image
}
