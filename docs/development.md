# development

## dependencies

install Odin `dev-2026-12a` or newer, `just`, and the platform build tools. Geist fonts are bundled in `assets/fonts`. on Linux, install pango, Fontconfig, Cairo, and Noto font packages (`fonts-noto-core`, `fonts-noto-cjk`, `fonts-noto-extra`, and Noto Color Emoji) for Unicode and emoji fallback. see [font details](../assets/fonts/FONTS.md).

| library | Linux | macOS | Windows |
| --- | --- | --- | --- |
| SDL3 | system package | `brew install sdl3` | included with Odin |
| text | pango + Cairo | system CoreText + CoreGraphics | system DirectWrite + Direct2D |
| libcurl | system package | `brew install curl` | included with Odin |
| SDL3_image | system package | `brew install sdl3_image` | included with Odin |
| credential store | libsecret | system Keychain | system Credential Manager |
| MPRIS | libsystemd | not used | not used |

macOS needs Xcode command line tools (and full Xcode for `actool` when running `packaging/macos/bundle.sh`).

Windows needs Git for Windows, Odin, `just`, and Visual Studio Build Tools (MSVC + Windows SDK). run `just` commands from Git Bash started inside an x64 Visual Studio developer prompt. `scripts/prepare-windows.sh` compiles the icon resource.

## build, check, and test

```sh
just build          # development binary: build/spoti
just build release  # optimized binary with runtime safety checks
just run            # build and start the application
just fmt
just check
just test
```

`just test` runs package test suites in parallel with Odin bad-memory tracking enabled. root and `ui` suites run single-threaded because Clay and SDL hold process-global state. tests do not contact Spotify.

address-sanitizer checks:

```sh
odin test spotify/library -sanitize:address
odin test spotify/session -sanitize:address
odin test spotify/soloist -sanitize:address
just test-ui-asan
odin test . -define:ODIN_TEST_THREADS=1 -sanitize:address
```

on macOS, pass the Homebrew curl library path to direct `odin` commands. Linux can type-check macOS with `odin check . -target:darwin_arm64`, though native linking and runtime checks still require the target OS.

## curl and linker flags

Soloist's local WebSocket control API uses libcurl's WebSocket API (curl 7.86+ with `ws`/`wss`). Linux uses the system libcurl; macOS uses Homebrew curl (configured automatically by `justfile`); Windows uses Odin's bundled static curl. `SPOTI_LINKER_FLAGS` overrides native library linker flags.

## CI and packaging

- **Linux**: `.deb` packages (`amd64`/`arm64`) for Debian 13+ / Ubuntu 26.04+, plus thin AppImages (`x86_64`/`aarch64`) built on Ubuntu 24.04 (glibc 2.39+) bundling SDL3, SDL3_image, and libcurl.
- **macOS**: ad-hoc signed (not notarized) `spoti.app` on Apple Silicon (macOS 26+). tagged releases update the Homebrew cask in `hyperpuncher/homebrew-tap` (requires `GH_PAT`). manual archives need `brew install curl sdl3 sdl3_image`.
- **Windows**: zip archive with binary, assets, and SDL/WebP DLLs.

## runtime settings and shortcuts

- Linux requires native Wayland (no XWayland fallback).
- `WEB_CLIENT_ID`: overrides the keyring Spotify Web API client ID.
- `SPOTI_SOLOIST_KEY`: overrides the keyring Soloist API key.
- `SPOTI_FONTS`: overrides the font search directory.
- `SPOTI_THEME`: forces `light` or `dark`.
- `SPOTI_LOG`: sets log level (`debug`, `info`, `warn`, `error`).
- `SPOTI_DEBUG`: shows the FPS counter in release builds (always on in dev builds).
- shortcuts: `ctrl`/`cmd`+`k` focuses search, `escape` leaves text input without quitting, `space` toggles playback outside text input; pasted multi-line text flattens to one line for track links.

UI icons live in `assets/icons` as white SVGs; optimize edits with `svgo --multipass`.

## app icon and Linux desktop entry

see [app icon generation](../assets/app/README.md) for shared SVG/PNG/ICO assets and macOS `AppIcon.icon`. install a local Linux build and desktop entry:

```sh
install -Dm755 build/spoti "$HOME/.local/bin/spoti"
mkdir -p "$HOME/.local/share/spoti"
cp -R assets/icons assets/fonts assets/app "$HOME/.local/share/spoti/"
install -Dm644 packaging/linux/app.spoti.desktop "$HOME/.local/share/applications/app.spoti.desktop"
install -Dm644 assets/app/icon.svg "$HOME/.local/share/icons/hicolor/scalable/apps/app.spoti.svg"
```
