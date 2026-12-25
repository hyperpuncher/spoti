#!/bin/sh
set -eu
out=${1:?usage: bundle.sh output.tar.zst}

odin_root=$(odin root)
if command -v cygpath >/dev/null 2>&1; then
	odin_root=$(cygpath -u "$odin_root")
fi
odin_root=${odin_root%/}
sdl_dir="$odin_root/vendor/sdl3"
sdl_image_dir="$sdl_dir/image"

cp "$sdl_dir/SDL3.dll" build/
cp "$sdl_image_dir/SDL3_image.dll" build/
# SDL_image loads WebP at runtime. Keep these codecs even though import scans
# do not find them. An explicit list excludes stale DLLs from older builds.
set -- build/spoti.exe build/SDL3.dll build/SDL3_image.dll
for codec in "$sdl_image_dir"/libwebp*.dll; do
	cp "$codec" build/
	set -- "$@" "build/$(basename "$codec")"
done
tar --zstd -cf "$out" "$@" assets/icons/*.svg assets/icons/LICENSE \
	assets/fonts/*.ttf assets/fonts/OFL.txt assets/app/icon.png \
	LICENSE vendor/clay/LICENSE.md docs/licenses/*.txt
