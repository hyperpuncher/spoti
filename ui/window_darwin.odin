#+build darwin
package ui

import NS "vendor:darwin/AppKit"
import sdl "vendor:sdl3"

// Keep Cocoa's controls without replacing SDL's NSWindow or delegate.
configure_macos_window :: proc(window: ^sdl.Window) {
	properties := sdl.GetWindowProperties(window)
	native := (^NS.Window)(
		sdl.GetPointerProperty(properties, sdl.PROP_WINDOW_COCOA_WINDOW_POINTER, nil),
	)
	if native == nil {return}
	native->setStyleMask(native->styleMask() | {.FullSizeContentView})
	native->setTitleVisibility(.Hidden)
	native->setTitlebarAppearsTransparent(true)
}
