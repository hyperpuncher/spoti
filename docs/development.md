# development

## dependencies

install Odin `dev-2026-12a` or newer, `just`, and the platform build tools.
Linux also needs a C compiler and `pkg-config`.
the primary Geist fonts are included in `assets/fonts`. on Linux, install
pango, Fontconfig, Cairo, and the Noto script, symbol, and CJK font packages
for broad Unicode coverage (on Ubuntu: `fonts-noto-core`, `fonts-noto-cjk`,
`fonts-noto-extra`). install the color emoji font package for inline
emoji, such as Noto Color Emoji on Linux. see
[font details](../assets/fonts/FONTS.md).

| library          | Linux          | macOS                          | Windows                       |
| ---------------- | -------------- | ------------------------------ | ----------------------------- |
| SDL3             | system package | `brew install sdl3`            | official SDL dev bundle       |
| text             | pango + Cairo  | system CoreText + CoreGraphics | system DirectWrite + Direct2D |
| libcurl          | system package | `brew install curl`            | included with Odin            |
| SDL3_image       | system package | `brew install sdl3_image`      | official SDL dev bundle       |
| credential store | libsecret      | system Keychain                | system Credential Manager     |
| MPRIS            | libsystemd     | not used                       | not used                      |

macOS also needs the Xcode command line tools; packaging the app bundle
(`packaging/macos/bundle.sh`) requires full Xcode for `actool`.

on Windows, install Git for Windows, Odin, `just`, and Visual Studio Build
Tools with MSVC and the Windows SDK. the Visual Studio IDE is not needed.
start Git Bash from an x64 Visual Studio developer terminal, then run the
same `just` commands. CI loads that environment once with Microsoft's
installed setup script, then uses bash for builds, tests, and packaging.
`scripts/prepare-windows.sh` fetches the pinned SDL3 and SDL3_image dev bundles
and compiles the icon resource. `scripts/build-text.sh` compiles the native
text backend on each platform. no vcpkg, MSYS2, SDL_ttf, or fontconfig setup
is needed on Windows. packaging retains SDL_image's WebP codec DLLs.

## build and check

```sh
just build    # development binary: build/spoti
just build release  # optimized binary with runtime safety checks
just run      # build and start the application
just fmt
just check
just test
```

`just test` runs the test suites in parallel. root and ui tests use one thread
because Clay and SDL keep process-global state.
Odin memory tracking remains enabled. tests do not contact Spotify or start
browser approval.

for address-sanitizer checks:

```sh
odin test spotify/library -sanitize:address
odin test spotify/session -sanitize:address
odin test spotify/soloist -sanitize:address
just test-ui-asan # instruments both the native C backend and Odin on Linux
odin test . -define:ODIN_TEST_THREADS=1 -sanitize:address
```

on macOS, supply the Homebrew curl library path to direct `odin` commands.

Linux can type-check the macOS target:

```sh
odin check . -target:darwin_arm64
```

this does not verify macOS linking or runtime behavior. Windows target
checks require a Windows SDK. verify native builds on their target OS.

## bundled Clay library

the Linux arm64 archive uses Clay revision
[`e6cc36941ab2af5d81107617039d6f527a1c660b`](https://github.com/nicbarker/clay/tree/e6cc36941ab2af5d81107617039d6f527a1c660b),
which supplies our existing Odin bindings and platform archives.
rebuild it on Linux with clang and llvm-ar:

```sh
curl -fsSL https://raw.githubusercontent.com/nicbarker/clay/e6cc36941ab2af5d81107617039d6f527a1c660b/clay.h -o /tmp/spoti-clay.h
clang -x c -c -DCLAY_IMPLEMENTATION -ffreestanding -static -target aarch64-unknown-linux-gnu -fPIC -O3 /tmp/spoti-clay.h -o /tmp/spoti-clay-linux-arm64.o
mkdir -p vendor/clay/linux-arm64
llvm-ar rcsD vendor/clay/linux-arm64/clay.a /tmp/spoti-clay-linux-arm64.o
```

## CI

download the `.tar.zst`, `.deb`, or `.AppImage` artifact from a successful
manual run. Linux builds produce `.deb` packages (`amd64` and `arm64`) for
Debian 13+ and Ubuntu 26.04+, plus thin AppImages (`x86_64` and `aarch64`)
built on Ubuntu 24.04 (glibc 2.39+) that bundle SDL3, SDL3_image, and libcurl
(with WebSockets and private static OpenSSL) over the static FUSE3 runtime. Linux and Windows archives include the binary and
assets. Windows also includes the SDL and WebP DLLs, with no separate font
configuration. macOS includes an ad-hoc
signed `spoti.app` with icons and fonts, but no library copies. the Homebrew
cask installs its library dependencies. for a manual archive, first run
`brew install curl sdl3 sdl3_image`.
the app is not notarized.

## homebrew

the cask installs `spoti.app` on Apple Silicon with macOS 26 or newer.
the macOS CI runner stays on version 26 to match that minimum.
tagged releases generate the cask from the macOS archive checksum and push
it to `hyperpuncher/homebrew-tap`. this needs a `GH_PAT` repository secret
with contents write access to that tap. the app remains ad-hoc signed,
not notarized; the cask does not bypass Gatekeeper.

## curl and linker flags

Soloist's local WebSocket control API (`ws://127.0.0.1:<port>`) uses libcurl's WebSocket API, which needs curl
7.86 or newer with `ws`/`wss` support. check the protocol list with
`curl --version` on Linux and macOS. the HTTP package uses Odin's
`vendor:curl` bindings. Linux links the system library. macOS links Homebrew
curl because the system library lacks the WebSocket API; the `justfile`
adds its library path by default. Windows links Odin's bundled static curl,
not vcpkg curl. an offline HTTP test checks that the linked library supports
`https`, `ws`, and `wss`; CI runs it on Windows before building the archive.
`SPOTI_LINKER_FLAGS` is the single knob for native library paths: empty on
Linux, Homebrew paths on macOS, `/LIBPATH:` on Windows.

## keyboard input

text entry uses SDL UTF-8 text-input events. shortcuts use logical keycodes,
so they follow the keyboard layout. `ctrl` and macOS `cmd` support `a` to
select all, `c` to copy, `x` to cut, and `v` to paste. copy and cut require
a selection. `ctrl`+`insert` copies and `shift`+`insert` pastes. pasted text
is reduced to one line, so a trailing newline from a terminal or browser does
not block a search or track link. typing and paste replace the selected range
or insert at the caret. click to place the caret, drag to select, double-click to select a word,
and triple-click to select the line. Shift-click and Shift with arrow keys or
Home/End extend the selection. Ctrl-arrow moves by word; macOS Command-arrow
moves to a line edge. long text scrolls horizontally to keep the caret visible.
editing preserves spaces, including trailing spaces. the caret blinks while
idle and becomes visible again after typing or movement; blinking does not
require continuous redraw.
`escape` leaves the text field; it does not quit the app. `s` has no playback
shortcut. `space` toggles playback only when the text field is not active.

## runtime settings

- Linux requires native Wayland. there is no XWayland fallback.
- macOS draws app content behind a transparent native title bar. the
  traffic-light controls stay native; empty header space moves the window.
  the search field and toolbar buttons keep their normal click behavior.
- Windows extends the DWM frame into the header while keeping native
  minimise, maximise, and close buttons. native resize borders stay in
  place. caption-button bounds determine the reserved header space.
  see [Microsoft's custom-frame guide](https://learn.microsoft.com/windows/win32/dwm/customframe).
- the first-run setup screen stores the personal Spotify Web API app ID
  in the system keyring; `WEB_CLIENT_ID` overrides it for headless use.
- the local playback setup screen stores the Spotify Soloist API key in the
  system keyring; `SPOTI_SOLOIST_KEY` overrides it for headless use.
- `SPOTI_FONTS` overrides the font search directory.
- `SPOTI_THEME` selects `light` or `dark`.
- `SPOTI_DEBUG` shows the on-screen fps counter in release builds;
  dev `just build` and `just run` always show it.
- credentials use Secret Service, Keychain, or Credential Manager.
- state, cache, and logs use the operating system's application directories.

UI icons are SVGs in `assets/icons`. optimize edits with `svgo --multipass`.

## app icon and Linux desktop entry

[app icon source and generation](../assets/app/README.md) describes the
shared SVG, PNG, and ICO assets. Windows embeds the ICO; macOS compiles
`packaging/macos/AppIcon.icon` into `Assets.car` and `AppIcon.icns` in its app
bundle. SDL sets the running icon on the main thread on Linux and Windows.
Wayland compositors without the window-icon protocol use the desktop
entry matched by SDL's `app.spoti` application ID.

install a local Linux build and its desktop entry:

```sh
install -Dm755 build/spoti "$HOME/.local/bin/spoti"
mkdir -p "$HOME/.local/share/spoti"
cp -R assets/icons assets/fonts assets/app "$HOME/.local/share/spoti/"
install -Dm644 packaging/linux/app.spoti.desktop "$HOME/.local/share/applications/app.spoti.desktop"
install -Dm644 assets/app/icon.svg "$HOME/.local/share/icons/hicolor/scalable/apps/app.spoti.svg"
```
