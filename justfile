set shell := ["bash", "-euo", "pipefail", "-c"]
set windows-shell := ["bash", "-euc"]

# Git Bash must not rewrite native compiler and linker switches as file paths.
export MSYS_NO_PATHCONV := "1"

exe := if os() == "windows" { ".exe" } else { "" }
pkg_arch := if arch() == "x86_64" { "x64" } else if arch() == "aarch64" { "arm64" } else { error("unsupported arch: " + arch()) }
vet_flags := "-vet -vet-cast -vet-style -vet-semicolon -vet-tabs -vet-atomic-access"
# Native library paths. macOS links Homebrew sdl3 and sdl3_image with system libcurl.
# SPOTI_LINKER_FLAGS overrides these.
linker_flags := env("SPOTI_LINKER_FLAGS", if os() == "macos" { "-L$(brew --prefix)/lib" } else { "" })
extra_linker_flags := if linker_flags == "" { "" } else { '-extra-linker-flags:"' + linker_flags + '"' }
release_linker_flags := if os() == "linux" { if linker_flags == "" { '-extra-linker-flags:"-s"' } else { '-extra-linker-flags:"' + linker_flags + ' -s"' } } else { extra_linker_flags }
app_version := env("SPOTI_VERSION", `git describe --tags --always 2>/dev/null || echo dev`)
release_flags := "-o:speed -source-code-locations:filename -define:SPOTI_VERSION=" + app_version + if os() == "linux" { " -no-rpath" } else { "" }
binary := "build/spoti" + exe
# Dev-only affordances such as the on-screen fps counter. Release builds
# stay clean unless SPOTI_DEBUG is set in the environment at runtime.
debug_flags := "-debug -define:SPOTI_DEBUG=true"
platform_flags := if os() == "windows" { "-linker:msvc -resource:build/app.res" } else if os() == "macos" { "-minimum-os-version:26.0.0" } else { "" }
project_packages := "main,artwork,credential,diagnostic,http,library,mpris,oauth,session,soloist,track,ui,native_text"
default:
	@just --list

[private]
[windows]
_prepare:
	sh scripts/prepare-windows.sh

[private]
[unix]
_prepare:

# Build dev or optimized portable release binary (keeps runtime safety checks).
build profile="dev": _prepare
	mkdir -p build
	odin build . -out:{{binary}} {{platform_flags}} {{ if profile == "dev" { extra_linker_flags + " " + debug_flags } else if profile == "release" { release_flags + " " + release_linker_flags } else { error("unsupported profile: " + profile) } }}

# Build the release archive for the host platform.
bundle: (build "release")
	mkdir -p build/release
	sh packaging/{{os()}}/bundle.sh build/release/spoti-{{os()}}-{{pkg_arch}}.tar.zst

dev *args: _prepare
	odin run . {{extra_linker_flags}} {{platform_flags}} {{debug_flags}} -- {{args}}

alias run := dev

# Format Odin and shell source files.
fmt:
	odinfmt . -w
	shfmt -w scripts packaging

check:
	odin check . cmd/logout -workspace {{vet_flags}} -vet-packages:{{project_packages}}

# Packages build and run in parallel; output stays per package. Clay and
# SDL font state are process-global, so the root and ui packages run their
# own tests on one thread.
test:
	#!/usr/bin/env bash
	set -u
	mkdir -p build
	packages=(. ui spotify/oauth spotify/session spotify/soloist spotify/library spotify/track spotify/artwork spotify/http diagnostic)
	if [[ {{os()}} == linux ]]; then packages+=(spotify/mpris); fi
	if [[ {{os()}} == macos ]]; then packages+=(spotify/credential); fi
	name() { [ "$1" = . ] && echo main || echo "${1//\//_}"; }
	pids=()
	for package in "${packages[@]}"; do
		threads=""
		if [ "$package" = . ] || [ "$package" = ui ]; then threads="-define:ODIN_TEST_THREADS=1"; fi
		# Binaries stay in build/ so asset lookup finds ../assets.
		out=build/test-$(name "$package")
		odin test "$package" $threads -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$out" {{extra_linker_flags}} > "$out.log" 2>&1 &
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

# Linux headless check with Odin code instrumented.
[linux]
test-ui-asan:
	odin test ui -define:ODIN_TEST_THREADS=1 -sanitize:address {{extra_linker_flags}}

# Remove the saved refresh credential from the desktop keyring.
logout:
	odin run cmd/logout {{extra_linker_flags}}
