#!/bin/sh
set -eu

export MSYS_NO_PATHCONV=1

# Odin's MSVC linker and the SDK resource compiler share the Visual Studio developer shell.
command -v rc.exe >/dev/null || {
	printf '%s\n' 'start Git Bash from a Visual Studio developer terminal' >&2
	exit 1
}
mkdir -p build
if [ ! -f build/app.res ] || [ packaging/windows/app.rc -nt build/app.res ] ||
	[ assets/app/icon.ico -nt build/app.res ]; then
	rc.exe /nologo /fo build/app.res packaging/windows/app.rc
fi
