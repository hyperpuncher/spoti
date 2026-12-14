// Lucide SVGs are rasterized for the display scale. Clay carries each draw's tint.
package main

import "core:fmt"
import "core:math"
import "core:os"
import artwork "spotify/artwork"
import library "spotify/library"
import ui "ui"
import sdl "vendor:sdl3"
import stbi "vendor:stb/image"

Icon_Tint :: enum {
	White,
	Muted,
	Green,
	Dark,
	Disabled,
	Hover,
	Danger,
}

ICON_SIZE :: 48 // Keep the existing resolution through 2x display scale.
ICON_MAX_LOGICAL_SIZE :: 24
APP_LOGO_SIZE :: 48

ICON_NAMES :: []string {
	"bell",
	"search",
	"x",
	"list-music",
	"play-filled",
	"pause-filled",
	"shuffle",
	"repeat",
	"skip-back-filled",
	"skip-forward-filled",
	"pin-filled",
	"pin-off",
	"clock",
	"chevron-left",
	"chevron-right",
	"volume-2",
	"speaker",
	"music",
	"move-vertical",
	"check",
	"list-sort-descending",
	"circle-plus",
	"circle-check",
	"link",
	"copy",
	"command",
	"external-link",
	"radio",
	"user",
	"heart-filled",
	"rotate-cw",
	"dot",
	"list-plus",
	"circle-minus",
	"key-round",
	"log-out",
}

// Tint lives in the texture color mod, not the pixels, so a theme switch
// recolors every icon without redecoding. White and Dark swap sides;
// Muted deepens for contrast on white; the rest read on both.
icon_tint_color :: proc(tint: Icon_Tint, dark: bool) -> (r, g, b: u8) {
	switch tint {
	case .White:
		if dark {return 245, 245, 245}
		return 32, 32, 32
	case .Muted:
		if dark {return 165, 165, 165}
		return 120, 120, 120
	case .Green:
		return 30, 215, 96
	case .Dark:
		if dark {return 12, 12, 12}
		return 245, 245, 245
	case .Disabled:
		return 90, 90, 90
	case .Hover:
		color := dark ? DARK_THEME.footer_hover : LIGHT_THEME.footer_hover
		return u8(color.r), u8(color.g), u8(color.b)
	case .Danger:
		color := dark ? DARK_THEME.danger : LIGHT_THEME.danger
		return u8(color.r), u8(color.g), u8(color.b)
	}
	return 245, 245, 245
}

retint_icons :: proc(textures: ^Textures, dark: bool) {
	for tint in Icon_Tint {
		r, g, b := icon_tint_color(tint, dark)
		textures.icon_colors[tint] = {r, g, b, 255}
	}
}

icon_key :: proc(name: string) -> u64 {
	return library.url_key(name)
}

decode_app_icon :: proc() -> (image: artwork.Image, ok: bool) {
	path, found := ui.asset_path("app/icon.png")
	if !found {return}
	defer delete(path)
	encoded, err := os.read_entire_file_from_path(path, context.allocator)
	if err != nil {return}
	defer delete(encoded)
	return artwork.decode(encoded)
}

load_app_icon :: proc(state: ^ui.State) {
	// Bundled macOS apps get their Dock icon from Assets.car/AppIcon.icns;
	// SDL_SetWindowIcon would replace it with the flat PNG.
	when ODIN_OS == .Darwin {
		if path, bundled := ui.asset_path("Assets.car"); bundled {
			delete(path)
			return
		}
		if path, bundled := ui.asset_path("AppIcon.icns"); bundled {
			delete(path)
			return
		}
	}
	image, decoded := decode_app_icon()
	if !decoded {return}
	defer artwork.free_image(&image)
	// Wayland compositors without the icon protocol use the desktop entry.
	_ = sdl.SetWindowIcon(state.window, image)
}

// Resize 1024 px app artwork in sRGB with alpha weighting to exact display pixels.
load_app_logo :: proc(state: ^ui.State, textures: ^Textures) {
	size := max(1, int(math.round(APP_LOGO_SIZE * ui.scale(state))))
	if textures.app_icon_size == size && textures.app_icon != 0 {return}
	image, decoded := decode_app_icon()
	if !decoded {return}
	defer artwork.free_image(&image)
	if !sdl.LockSurface(image) {return}
	pixels := make([]u8, size * size * 4)
	defer delete(pixels)
	resized := stbi.resize_uint8_srgb(
		([^]u8)(image.pixels),
		i64(image.w),
		i64(image.h),
		i64(image.pitch),
		raw_data(pixels),
		i64(size),
		i64(size),
		0,
		.RGBA,
	)
	sdl.UnlockSurface(image)
	if resized == nil {return}
	texture := ui.create_texture(state, pixels, size, size)
	if texture == nil {return}
	if old := textures.by_key[textures.app_icon]; old != nil {
		sdl.DestroyTexture(old)
		delete_key(&textures.by_key, textures.app_icon)
	}
	key := u64(uintptr(texture))
	textures.by_key[key] = texture
	textures.app_icon = key
	textures.app_icon_size = size
}

// The artwork package is the only image decoder in the tree, so icons go
// through the same decode path as covers.
load_icons :: proc(state: ^ui.State, textures: ^Textures) {
	load_app_logo(state, textures)
	size := max(ICON_SIZE, int(math.ceil(ICON_MAX_LOGICAL_SIZE * ui.scale(state))))
	if textures.icon_size == size {return}
	textures.icon_size = size
	for name in ICON_NAMES {
		relative := fmt.tprintf("icons/%s.svg", name)
		path, found := ui.asset_path(relative)
		if !found {continue}
		bytes, read_error := os.read_entire_file_from_path(path, context.allocator)
		delete(path)
		if read_error != nil {continue}
		defer delete(bytes)
		upload_svg_icon(state, textures, bytes, name, size)
		if name == "heart-filled" {
			tile_size := clamp(int(math.ceil(128 * ui.scale(state))), 128, 256)
			upload_svg_icon(state, textures, bytes, "liked-heart", tile_size)
		}
	}
}

@(private)
upload_svg_icon :: proc(
	state: ^ui.State,
	textures: ^Textures,
	bytes: []u8,
	name: string,
	size: int,
) {
	image, decoded := artwork.decode(bytes, svg_size = size)
	if !decoded {return}
	defer artwork.free_image(&image)
	texture := ui.create_texture(state, image)
	if texture == nil {return}
	key := icon_key(name)
	if old := textures.by_key[key]; old != nil {sdl.DestroyTexture(old)}
	textures.by_key[key] = texture
}
