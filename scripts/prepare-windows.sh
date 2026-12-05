#!/bin/sh
set -eu
export MSYS_NO_PATHCONV=1

# Run Git Bash from a Visual Studio developer terminal. CI loads this environment
# once with Microsoft's setup script. Odin, the SDK resource compiler, and cl share it.
command -v cl.exe >/dev/null || {
	printf '%s\n' 'start Git Bash from a Visual Studio developer terminal' >&2
	exit 1
}
mkdir -p build/deps
fetch_sdl() (
	[ ! -d "build/deps/$1" ] || return 0
	# Native Windows tools need a relative path when MSYS conversion is disabled.
	zip=$(mktemp build/deps/sdl.XXXXXXXX)
	trap 'rm -f "$zip"' EXIT
	curl -fsSL --retry 3 "$2" -o "$zip"
	# Git Bash's GNU tar cannot read ZIP files. Use Windows' libarchive tar.
	"$(cygpath -u -S)/tar.exe" -xf "$zip" -C build/deps
)
fetch_sdl SDL3-3.4.20 https://github.com/libsdl-org/SDL/releases/download/release-3.4.20/SDL3-devel-3.4.20-VC.zip
fetch_sdl SDL3_image-3.4.10 https://github.com/libsdl-org/SDL_image/releases/download/release-3.4.10/SDL3_image-devel-3.4.10-VC.zip

if [ ! -f build/app.res ] || [ packaging/windows/app.rc -nt build/app.res ] ||
	[ assets/app/icon.ico -nt build/app.res ]; then
	rc.exe /nologo /fo build/app.res packaging/windows/app.rc
fi
