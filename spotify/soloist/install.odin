// Spotify Soloist binary management: direct HTTPS download from Spotify's CDN,
// safe archive extraction, 90-day build-date expiry, silent background renewal,
// and automatic rollback on early crashes.
package soloist

import http "../http"
import "core:crypto/hash"
import "core:encoding/hex"
import "core:encoding/json"
import "core:fmt"
import "core:log"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"

CDN :: "soloist-builds.spotifycdn.com"
ARCHIVE_LIMIT :: i64(80 * 1024 * 1024)
DAY :: i64(86_400)
EXPIRY_DAYS :: i64(90)
TRIAL_DURATION :: 5 * time.Minute
CRASH_LIMIT :: 2
PROVEN_CRASH_LIMIT :: 3
BAD_LIMIT :: 8

Build :: struct {
	version: string,
	built:   i64,
	checked: i64,
	digest:  string,
	etag:    string,
}

Bad_Build :: struct {
	digest:  string,
	version: string,
	built:   i64,
}

Trial :: struct {
	proven:  string,
	crashed: string,
	crashes: int,
	bad:     [dynamic]Bad_Build,
}

free_build :: proc(build: ^Build) {
	delete(build.version)
	delete(build.digest)
	delete(build.etag)
	build^ = {}
}

free_trial :: proc(trial: ^Trial) {
	delete(trial.proven)
	_ = trial_clear_bad(trial)
	delete(trial.bad)
	trial^ = {}
}

artifact_name :: proc() -> (name: string, ok: bool) {
	when ODIN_OS == .Linux && ODIN_ARCH == .amd64 {
		return "soloist_release_x86_64.tar.gz", true
	} else when ODIN_OS == .Linux && ODIN_ARCH == .arm64 {
		return "soloist_release_arm64.tar.gz", true
	} else when ODIN_OS == .Darwin && ODIN_ARCH == .arm64 {
		return "soloist_release_osx_arm64.tar.gz", true
	} else when ODIN_OS == .Windows && ODIN_ARCH == .amd64 {
		return "soloist_release_windows_x86_64.zip", true
	} else {
		return "", false
	}
}

executable_name :: proc() -> string {
	when ODIN_OS == .Windows {
		return "soloist.exe"
	} else {
		return "soloist"
	}
}

now_unix :: proc() -> i64 {
	return time.to_unix_seconds(time.now())
}

is_hex_digest :: proc(s: string) -> bool {
	if len(s) != 64 {return false}
	for ch in transmute([]u8)s {
		switch ch {
		case '0' ..= '9', 'a' ..= 'f', 'A' ..= 'F':
		case:
			return false
		}
	}
	return true
}

build_usable :: proc(build: Build, at: i64) -> bool {
	return(
		build.built > 0 &&
		build.built <= at + DAY &&
		at < build.built + EXPIRY_DAYS * DAY &&
		is_hex_digest(build.digest) \
	)
}

// Check daily via a zero-body HEAD ETag probe so new Soloist releases are
// picked up promptly without re-downloading unchanged archives.
build_due :: proc(build: Build, at: i64) -> bool {
	return at - build.checked >= DAY
}

remote_etag :: proc(cancel: ^bool = nil) -> (etag: string, ok: bool) {
	artifact := artifact_name() or_return
	url := fmt.tprintf("https://%s/%s", CDN, artifact)
	return http.head_etag(url, CDN, cancel)
}

// Daily zero-body HEAD ETag probe; stages pending.json only when the remote
// archive changed and produces a new, non-bad build.
check_for_update :: proc(builds_dir: string, build: ^Build, trial: Trial, cancel: ^bool) -> bool {
	at := now_unix()
	if !build_due(build^, at) {return false}
	etag := remote_etag(cancel) or_return
	defer delete(etag)
	build.checked = at
	_ = save_pointer(builds_dir, "current.json", build^)
	if build.etag != "" && etag == build.etag {return false}
	fresh := download_build(builds_dir, cancel) or_return
	defer free_build(&fresh)
	if fresh.digest != build.digest && !trial_is_bad(trial, fresh.digest) {
		_ = save_pointer(builds_dir, "pending.json", fresh)
		log.infof("soloist staged background update version=%s", fresh.version)
		return true
	}
	if fresh.digest == build.digest && fresh.etag != "" && fresh.etag != build.etag {
		delete(build.etag)
		build.etag, fresh.etag = fresh.etag, ""
		_ = save_pointer(builds_dir, "current.json", build^)
	}
	return false
}

build_exe_path :: proc(root: string, build: Build, allocator := context.allocator) -> string {
	return fmt.aprintf("%s/%s/%s", root, build.digest, executable_name(), allocator = allocator)
}

parse_version :: proc(text: string, at: i64) -> (version: string, built: i64, ok: bool) {
	fields := strings.fields(text, context.temp_allocator)
	if len(fields) < 4 || fields[0] != "soloist" {return}
	build_idx, found := slice.linear_search(fields, "build")
	if !found || build_idx + 1 >= len(fields) {return}
	ts, parsed := strconv.parse_i64(fields[build_idx + 1])
	if !parsed || ts <= 0 || ts > at + DAY || at >= ts + EXPIRY_DAYS * DAY {return}
	return strings.clone(fields[1]), ts, true
}

trial_on_trial :: proc(trial: Trial, digest: string) -> bool {
	return trial.proven != digest
}

trial_is_bad :: proc(trial: Trial, digest: string) -> bool {
	for b in trial.bad {if b.digest == digest {return true}}
	return false
}

trial_proved :: proc(trial: ^Trial, build: Build) -> bool {
	cleared := false
	if trial.crashed == build.digest {
		delete(trial.crashed)
		trial.crashed = ""
		trial.crashes = 0
		cleared = true
	}
	ended := trial_on_trial(trial^, build.digest)
	if ended {
		delete(trial.proven)
		trial.proven = strings.clone(build.digest)
	}
	return cleared || ended
}

trial_crashed :: proc(trial: ^Trial, build: Build) -> bool {
	if trial.crashed == build.digest {
		trial.crashes += 1
	} else {
		delete(trial.crashed)
		trial.crashed = strings.clone(build.digest)
		trial.crashes = 1
	}
	limit := trial_on_trial(trial^, build.digest) ? CRASH_LIMIT : PROVEN_CRASH_LIMIT
	if trial.crashes < limit {return false}
	delete(trial.crashed)
	trial.crashed = ""
	trial.crashes = 0
	if !trial_is_bad(trial^, build.digest) {
		append(
			&trial.bad,
			Bad_Build {
				digest = strings.clone(build.digest),
				version = strings.clone(build.version),
				built = build.built,
			},
		)
		for len(trial.bad) > BAD_LIMIT {
			old := trial.bad[0]
			delete(old.digest)
			delete(old.version)
			ordered_remove(&trial.bad, 0)
		}
	}
	return true
}

trial_clear_bad :: proc(trial: ^Trial) -> bool {
	if len(trial.bad) == 0 && trial.crashes == 0 && len(trial.crashed) == 0 {return false}
	delete(trial.crashed)
	trial.crashed = ""
	trial.crashes = 0
	for b in trial.bad {
		delete(b.digest)
		delete(b.version)
	}
	clear(&trial.bad)
	return true
}

soloist_root :: proc(allocator := context.allocator) -> (dir: string, ok: bool) {
	base, err := os.user_state_dir(context.temp_allocator)
	if err != nil || base == "" {return "", false}
	dir = fmt.aprintf("%s/spoti/soloist", base, allocator = allocator)
	if mk_err := os.make_directory_all(dir); mk_err != nil && mk_err != .Exist {
		delete(dir, allocator)
		return "", false
	}
	return dir, true
}

builds_root :: proc(root: string, allocator := context.allocator) -> string {
	dir := fmt.aprintf("%s/builds", root, allocator = allocator)
	_ = os.make_directory_all(dir)
	return dir
}

data_root :: proc(root: string, allocator := context.allocator) -> string {
	dir := fmt.aprintf("%s/data", root, allocator = allocator)
	_ = os.make_directory_all(dir)
	return dir
}

sha256_file :: proc(path: string, allocator := context.allocator) -> (digest: string, ok: bool) {
	raw, err := hash.hash_file_by_name(.SHA256, path, allocator = context.temp_allocator)
	if err != .None {return "", false}
	encoded, enc_err := hex.encode(raw, allocator)
	if enc_err != .None {return "", false}
	return string(encoded), true
}

@(private)
load_json_file :: proc($T: typeid, path: string) -> (value: T, ok: bool) {
	bytes, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {return}
	ok = json.unmarshal(bytes, &value) == nil
	return
}

@(private)
save_json_file :: proc(path: string, value: $T) -> bool {
	bytes, err := json.marshal(value, allocator = context.temp_allocator)
	if err != nil {return false}
	tmp := fmt.tprintf("%s.tmp", path)
	if os.write_entire_file(tmp, bytes) != nil {return false}
	if os.rename(tmp, path) != nil {
		_ = os.remove(tmp)
		return false
	}
	return true
}

load_pointer :: proc(builds_dir, name: string) -> (build: Build, ok: bool) {
	build, ok = load_json_file(Build, fmt.tprintf("%s/%s", builds_dir, name))
	if !ok {free_build(&build)}
	return
}

load_saved_build :: proc(builds_dir, name: string, at: i64) -> (build: Build, ok: bool) {
	b := load_pointer(builds_dir, name) or_return
	defer if !ok {free_build(&b)}
	if !build_usable(b, at) {return}
	exe := build_exe_path(builds_dir, b, context.temp_allocator)
	digest := sha256_file(exe, context.temp_allocator) or_return
	if digest != b.digest {return}
	return b, true
}

save_pointer :: proc(builds_dir, name: string, build: Build) -> bool {
	return save_json_file(fmt.tprintf("%s/%s", builds_dir, name), build)
}

load_trial :: proc(builds_dir: string) -> (trial: Trial) {
	t, ok := load_json_file(Trial, fmt.tprintf("%s/trial.json", builds_dir))
	if !ok {free_trial(&t); return}
	return t
}

save_trial :: proc(builds_dir: string, trial: Trial) {
	_ = save_json_file(fmt.tprintf("%s/trial.json", builds_dir), trial)
}

// Write Spotify's playback quality preference keys into <data-dir>/settings/prefs
// and every settings/Users/*/prefs while preserving all other lines.
// 4 = Very high (320 kbps), 5 = Lossless (up to 24-bit/44.1 kHz FLAC).
apply_quality_prefs :: proc(data_dir: string, lossless: bool) {
	settings_dir := fmt.tprintf("%s/settings", data_dir)
	if err := os.make_directory_all(settings_dir); err != nil && err != .Exist {return}
	level := lossless ? "5" : "4"
	write_prefs_file(fmt.tprintf("%s/prefs", settings_dir), level)
	users_dir := fmt.tprintf("%s/Users", settings_dir)
	if entries, err := os.read_all_directory_by_path(users_dir, context.temp_allocator);
	   err == nil {
		for entry in entries {
			if entry.type != .Directory {continue}
			user_prefs := fmt.tprintf("%s/prefs", entry.fullpath)
			if os.exists(user_prefs) {write_prefs_file(user_prefs, level)}
		}
	}
}

@(private)
write_prefs_file :: proc(path, level: string) {
	existing := ""
	if bytes, err := os.read_entire_file(path, context.temp_allocator); err == nil {
		existing = string(bytes)
	}
	b := strings.builder_make(context.temp_allocator)
	rem := existing
	for line in strings.split_lines_iterator(&rem) {
		if line == "" ||
		   strings.has_prefix(line, "audio.play_bitrate_enumeration=") ||
		   strings.has_prefix(line, "audio.play_bitrate_non_metered_enumeration=") {
			continue
		}
		strings.write_string(&b, line)
		strings.write_byte(&b, '\n')
	}
	fmt.sbprintf(&b, "audio.play_bitrate_enumeration=%s\n", level)
	fmt.sbprintf(&b, "audio.play_bitrate_non_metered_enumeration=%s\n", level)
	updated := strings.to_string(b)
	if updated == existing {return}
	tmp := fmt.tprintf("%s.spoti", path)
	if os.write_entire_file(tmp, transmute([]u8)updated) == nil {
		if os.rename(tmp, path) != nil {_ = os.remove(tmp)}
	}
}

adopt_build :: proc(builds_dir: string, build: Build, trial: Trial) {
	if current, ok := load_pointer(builds_dir, "current.json"); ok {
		defer free_build(&current)
		if current.digest != build.digest {
			if trial_is_bad(trial, current.digest) {
				_ = os.remove(fmt.tprintf("%s/previous.json", builds_dir))
			} else {
				_ = save_pointer(builds_dir, "previous.json", current)
			}
		}
	}
	_ = save_pointer(builds_dir, "current.json", build)
	_ = os.remove(fmt.tprintf("%s/pending.json", builds_dir))
	collect_old_builds(builds_dir)
}

// Keep only directories referenced by current/previous/pending pointers so old
// 90-day builds and interrupted staging directories do not accumulate on disk.
collect_old_builds :: proc(builds_dir: string) {
	keep: [3]string
	keep_count := 0
	for name in ([3]string{"current.json", "previous.json", "pending.json"}) {
		b := load_pointer(builds_dir, name) or_continue
		defer free_build(&b)
		keep[keep_count] = strings.clone(b.digest, context.temp_allocator)
		keep_count += 1
	}
	entries, err := os.read_all_directory_by_path(builds_dir, context.temp_allocator)
	if err != nil {return}
	for entry in entries {
		if entry.type != .Directory {continue}
		if !slice.contains(keep[:keep_count], entry.name) {
			_ = os.remove_all(entry.fullpath)
		}
	}
}

tar_executable :: proc() -> string {
	when ODIN_OS == .Windows {
		return `C:\Windows\System32\tar.exe`
	} else {
		return "tar"
	}
}

// Verify archive paths and entry types before extracting so a hostile archive
// cannot escape the staging directory or smuggle symlinks/hardlinks/devices.
archive_safe :: proc(archive_path: string) -> bool {
	state, stdout, stderr, err := os.process_exec(
		{command = {tar_executable(), "-tvf", archive_path}},
		context.temp_allocator,
	)
	_ = stderr
	if err != nil || state.exit_code != 0 {return false}
	count := 0
	rem := string(stdout)
	for raw in strings.split_lines_iterator(&rem) {
		line := strings.trim_space(raw)
		if line == "" {continue}
		count += 1
		if count > 64 {return false}
		// Only allow regular files ('-') and directories ('d').
		if line[0] != '-' && line[0] != 'd' {return false}
		fields := strings.fields(line, context.temp_allocator)
		if len(fields) < 6 {return false}
		name := fields[len(fields) - 1]
		if strings.has_prefix(name, "/") ||
		   strings.has_prefix(name, `\`) ||
		   strings.contains(name, "..") ||
		   strings.contains(line, " -> ") {return false}
	}
	return count > 0
}

download_build :: proc(
	builds_dir: string,
	cancel: ^bool = nil,
	progress: http.Download_Progress = nil,
	progress_user: rawptr = nil,
) -> (
	build: Build,
	ok: bool,
) {
	artifact := artifact_name() or_return
	stage, stage_err := os.make_directory_temp(builds_dir, "staging-*", context.temp_allocator)
	if stage_err != nil {return}
	defer if !ok {_ = os.remove_all(stage)}
	archive := fmt.tprintf("%s/%s", stage, artifact)
	url := fmt.tprintf("https://%s/%s", CDN, artifact)
	etag: string
	defer if !ok {delete(etag)}
	status, downloaded := http.download_file(
		url,
		archive,
		CDN,
		ARCHIVE_LIMIT,
		cancel,
		progress,
		progress_user,
		&etag,
	)
	if !downloaded || status != 200 {
		log.errorf("soloist download failed status=%d", status)
		return
	}
	if !archive_safe(archive) {
		log.error("soloist archive failed safety check")
		return
	}
	extract_flag := strings.has_suffix(artifact, ".zip") ? "-xf" : "-xzf"
	ex_state, _, _, ex_err := os.process_exec(
		{command = {tar_executable(), extract_flag, archive, "-C", stage}},
		context.temp_allocator,
	)
	_ = os.remove(archive)
	if ex_err != nil || ex_state.exit_code != 0 {
		log.error("soloist archive extract failed")
		return
	}
	exe := fmt.tprintf("%s/%s", stage, executable_name())
	info, stat_err := os.lstat(exe, context.temp_allocator)
	if stat_err != nil || info.type != .Regular {
		log.error("soloist executable missing or not a regular file")
		return
	}
	when ODIN_OS != .Windows {
		_ = os.chmod(exe, {.Read_User, .Write_User, .Execute_User})
	}
	ver_state, ver_out, _, ver_err := os.process_exec(
		{command = {exe, "--version"}},
		context.temp_allocator,
	)
	if ver_err != nil || ver_state.exit_code != 0 {
		log.error("soloist --version failed")
		return
	}
	at := now_unix()
	version, built, parsed := parse_version(string(ver_out), at)
	if !parsed {
		log.error("soloist --version expired or invalid")
		return
	}
	defer if !ok {delete(version)}
	digest := sha256_file(exe) or_return
	defer if !ok {delete(digest)}
	dest := fmt.tprintf("%s/%s", builds_dir, digest)
	if !os.exists(dest) {
		if os.rename(stage, dest) != nil {return}
	} else {
		_ = os.remove_all(stage)
	}
	build = {
		version = version,
		built   = built,
		checked = at,
		digest  = digest,
		etag    = etag,
	}
	log.infof("soloist downloaded version=%s", build.version)
	return build, true
}
