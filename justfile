set shell := ["bash", "-euo", "pipefail", "-c"]
set windows-shell := ["bash", "-euc"]
# Git Bash must not rewrite native compiler and linker switches as file paths.
export MSYS_NO_PATHCONV := "1"

vet_flags := "-vet -vet-cast -vet-style -vet-semicolon -vet-tabs -vet-atomic-access"
# Native library paths. macOS uses Homebrew curl for WebSockets; Windows
# links SDL's dev bundles from build/deps. SPOTI_LINKER_FLAGS overrides these.
linker_flags := env_var_or_default("SPOTI_LINKER_FLAGS", if os() == "macos" { "-L$(brew --prefix curl)/lib -L$(brew --prefix)/lib" } else if os() == "windows" { "/LIBPATH:build/deps/SDL3-3.4.20/lib/x64 /LIBPATH:build/deps/SDL3_image-3.4.10/lib/x64" } else { "" })
curl_flags := if linker_flags == "" { "" } else { '-extra-linker-flags:"' + linker_flags + '"' }
release_linker_flags := if os() == "linux" { if linker_flags == "" { '-extra-linker-flags:"-s"' } else { '-extra-linker-flags:"' + linker_flags + ' -s"' } } else { curl_flags }
release_flags := "-o:speed -source-code-locations:filename" + if os() == "linux" { " -no-rpath" } else { "" }
binary := if os() == "windows" { "build/spoti.exe" } else { "build/spoti" }
# Dev-only affordances such as the on-screen fps counter. Release builds
# stay clean unless SPOTI_DEBUG is set in the environment at runtime.
debug_flags := "-debug -define:SPOTI_DEBUG=true"
platform_flags := if os() == "windows" { "-linker:msvc -resource:build/app.res" } else { "" }
project_packages := "main,ap,artwork,audio,connect,credential,diagnostic,http,library,mpris,oauth,player,session,shannon,track,ui,native_text"

default:
	@just --list

prepare_windows := if os() == "windows" { "sh scripts/prepare-windows.sh && " } else { "" }

_prepare:
	{{prepare_windows}}sh scripts/build-mpris.sh && sh scripts/build-text.sh

# Fast dev build with default optimization.
build: _prepare
	odin build . -out:{{binary}} {{curl_flags}} {{platform_flags}} {{debug_flags}}

# Optimized portable release build. Keep runtime safety checks enabled.
release: _prepare
	odin build . -out:{{binary}} {{release_flags}} {{release_linker_flags}} {{platform_flags}}

dev *args: _prepare
	odin run . {{curl_flags}} {{platform_flags}} {{debug_flags}} -- {{args}}

alias run := dev

# Format Odin and shell source files.
fmt:
	odinfmt . -w
	shfmt -w scripts packaging

check: _prepare
	odin check . cmd/ap_probe cmd/ap_login cmd/logout -workspace {{vet_flags}} -vet-packages:{{project_packages}}

# Packages build and run in parallel; output stays per package. Clay and
# SDL font state are process-global, so the root and ui packages run their
# own tests on one thread.
test: _prepare
	#!/usr/bin/env bash
	set -u
	packages=(. ui spotify/ap spotify/shannon spotify/oauth spotify/session spotify/connect spotify/library spotify/track spotify/audio spotify/artwork spotify/http diagnostic)
	name() { [ "$1" = . ] && echo main || echo "${1//\//_}"; }
	pids=()
	for package in "${packages[@]}"; do
		threads=""
		if [ "$package" = . ] || [ "$package" = ui ]; then threads="-define:ODIN_TEST_THREADS=1"; fi
		# Binaries stay in build/ so asset lookup finds ../assets.
		out=build/test-$(name "$package")
		odin test "$package" $threads -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$out" {{curl_flags}} > "$out.log" 2>&1 &
		pids+=("$!")
	done
	status=0
	for i in "${!packages[@]}"; do
		wait "${pids[$i]}" && continue
		package=${packages[$i]}
		echo "--- $package failed"
		cat "build/test-$(name "$package").log"
		status=1
	done
	exit $status

# Linux headless check with both the C backend and Odin code instrumented.
test-ui-asan:
	CC=clang CFLAGS="-fsanitize=address -fno-omit-frame-pointer" sh scripts/build-text.sh
	odin test ui -define:ODIN_TEST_THREADS=1 -sanitize:address {{curl_flags}}
	sh scripts/build-text.sh

# Network diagnostic: connects to a Spotify AP without signing in.
probe:
	odin run cmd/ap_probe {{curl_flags}}

# Browser approval, AP login, audio key and first CDN range diagnostics.
login: _prepare
	odin run cmd/ap_login {{curl_flags}}

# Remove the saved refresh credential from the desktop keyring.
logout:
	odin run cmd/logout {{curl_flags}}
