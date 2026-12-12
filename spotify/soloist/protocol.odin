// Soloist local WebSocket API (ws://127.0.0.1:<port>) JSON encoding and decoding.
package soloist

import "core:encoding/json"
import "core:strings"
import "core:time"

Track_Info :: struct {
	uri:         string,
	name:        string,
	artist:      string,
	artist_uri:  string,
	album:       string,
	album_uri:   string,
	cover:       string,
	duration_ms: int,
	queued:      bool, // true when source == "queue" (manual addition)
}

Repeat_Mode :: enum {
	Off,
	Context,
	Track,
}

Playback_State :: struct {
	logged_in:    bool,
	active:       bool,
	playing:      bool,
	volume:       int, // 0..100, or -1 if unknown
	position_ms:  int,
	timestamp_ms: i64, // Unix ms when position_ms was sampled
	speed:        f64,
	context_uri:  string,
	shuffle:      bool,
	repeat:       Repeat_Mode,
	track:        Track_Info,
}

Message_Kind :: enum {
	None,
	Auth_State,
	Playback_State,
	Track_Changed,
	Playback_Changed,
	Volume_Changed,
	Device_Changed,
	Context_Changed,
	Options_Changed,
	Position_Sync,
	Queue_Changed,
	Command_Result,
	Error,
}

free_track_info :: proc(t: ^Track_Info) {
	delete(t.uri)
	delete(t.name)
	delete(t.artist)
	delete(t.artist_uri)
	delete(t.album)
	delete(t.album_uri)
	delete(t.cover)
	t^ = {}
}

clone_track_info :: proc(t: Track_Info, allocator := context.allocator) -> Track_Info {
	return {
		uri = strings.clone(t.uri, allocator),
		name = strings.clone(t.name, allocator),
		artist = strings.clone(t.artist, allocator),
		artist_uri = strings.clone(t.artist_uri, allocator),
		album = strings.clone(t.album, allocator),
		album_uri = strings.clone(t.album_uri, allocator),
		cover = strings.clone(t.cover, allocator),
		duration_ms = t.duration_ms,
		queued = t.queued,
	}
}

free_playback_state :: proc(s: ^Playback_State) {
	delete(s.context_uri)
	free_track_info(&s.track)
	s^ = {}
}

clone_playback_state :: proc(s: Playback_State, allocator := context.allocator) -> Playback_State {
	return {
		logged_in = s.logged_in,
		active = s.active,
		playing = s.playing,
		volume = s.volume,
		position_ms = s.position_ms,
		timestamp_ms = s.timestamp_ms,
		speed = s.speed,
		context_uri = strings.clone(s.context_uri, allocator),
		shuffle = s.shuffle,
		repeat = s.repeat,
		track = clone_track_info(s.track, allocator),
	}
}

free_queue :: proc(q: ^[dynamic]Track_Info) {
	for &item in q^ {free_track_info(&item)}
	delete(q^)
	q^ = nil
}

// Live interpolated playback position in milliseconds.
current_position_ms :: proc(s: Playback_State) -> int {
	return current_position_ms_at(s, time.to_unix_nanoseconds(time.now()) / 1_000_000)
}

current_position_ms_at :: proc(s: Playback_State, now_ms: i64) -> int {
	pos := max(0, s.position_ms)
	if s.playing && s.speed > 0 && s.timestamp_ms > 0 && now_ms > s.timestamp_ms {
		elapsed := f64(now_ms - s.timestamp_ms) * clamp(s.speed, 0.0, 4.0)
		pos += int(elapsed)
	}
	if s.track.duration_ms > 0 {pos = min(pos, s.track.duration_ms)}
	return pos
}

@(private)
wire_cover :: struct {
	url:  string,
	size: string,
}

@(private)
wire_entity :: struct {
	uri:         string,
	decorations: struct {
		identity:        struct {
			name: string,
		},
		playback:        struct {
			duration_ms: int,
		},
		visual_identity: struct {
			cover: []wire_cover,
		},
		parent:          struct {
			entity: struct {
				uri:         string,
				decorations: struct {
					identity: struct {
						name: string,
					},
				},
			},
		},
		creators:        []struct {
			entity: struct {
				uri:         string,
				decorations: struct {
					identity: struct {
						name: string,
					},
				},
			},
		},
	},
}

@(private)
pick_cover :: proc(covers: []wire_cover) -> string {
	best := ""
	best_rank := 0
	for c in covers {
		if c.url == "" {continue}
		rank := 1
		switch c.size {
		case "default":
			rank = 4
		case "large":
			rank = 3
		case "small":
			rank = 2
		}
		if rank > best_rank {
			best = c.url
			best_rank = rank
		}
	}
	return best
}

@(private)
extract_track :: proc(
	e: wire_entity,
	queued := false,
	allocator := context.allocator,
) -> (
	info: Track_Info,
	ok: bool,
) {
	if e.uri == "" {return}
	artists := strings.builder_make(context.temp_allocator)
	first_artist_uri := ""
	for creator in e.decorations.creators {
		name := creator.entity.decorations.identity.name
		if name == "" {continue}
		if strings.builder_len(artists) > 0 {strings.write_string(&artists, ", ")}
		strings.write_string(&artists, name)
		if first_artist_uri == "" {first_artist_uri = creator.entity.uri}
	}
	return {
			uri = strings.clone(e.uri, allocator),
			name = strings.clone(e.decorations.identity.name, allocator),
			artist = strings.clone(strings.to_string(artists), allocator),
			artist_uri = strings.clone(first_artist_uri, allocator),
			album = strings.clone(
				e.decorations.parent.entity.decorations.identity.name,
				allocator,
			),
			album_uri = strings.clone(e.decorations.parent.entity.uri, allocator),
			cover = strings.clone(pick_cover(e.decorations.visual_identity.cover), allocator),
			duration_ms = max(0, e.decorations.playback.duration_ms),
			queued = queued,
		},
		true
}

@(private)
wire_message :: struct {
	type:      string,
	message:   string,
	logged_in: bool,
	is_active: bool,
	status:    string,
	volume:    json.Value,
	position:  struct {
		position_ms:  int,
		timestamp_ms: i64,
		speed:        f64,
	},
	ctx:       struct {
		uri: string,
	} `json:"context"`,
	options:   struct {
		shuffle: bool,
		repeat:  string,
	},
	item:      wire_entity,
	upcoming:  []struct {
		source: string,
		item:   wire_entity,
	},
}

@(private)
parse_volume :: proc(v: json.Value) -> int {
	#partial switch n in v {
	case json.Integer:
		return clamp(int(n), 0, 100)
	case json.Float:
		return clamp(int(n), 0, 100)
	}
	return -1
}

@(private)
parse_repeat :: proc(r: string) -> Repeat_Mode {
	switch r {
	case "track":
		return .Track
	case "context":
		return .Context
	}
	return .Off
}

@(private)
replace_str :: proc(slot: ^string, value: string, allocator := context.allocator) {
	if slot^ == value {return}
	delete(slot^, allocator)
	slot^ = strings.clone(value, allocator)
}

// Applies a Soloist WebSocket event directly onto state and/or queue.
apply_ws_message :: proc(
	body: []u8,
	state: ^Playback_State,
	queue: ^[dynamic]Track_Info,
	err_msg: ^string = nil,
	allocator := context.allocator,
) -> (
	kind: Message_Kind,
	ok: bool,
) {
	wire: wire_message
	if json.unmarshal(body, &wire, allocator = context.temp_allocator) != nil {return .None, false}
	switch wire.type {
	case "auth_state":
		state.logged_in = wire.logged_in
		state.active = wire.is_active
		if !state.active {state.playing = false}
		return .Auth_State, true
	case "playback_state":
		state.logged_in = true
		state.active = wire.is_active
		state.playing = wire.is_active && wire.status == "playing"
		if vol := parse_volume(wire.volume); vol >= 0 {state.volume = vol}
		state.position_ms = max(0, wire.position.position_ms)
		state.timestamp_ms = wire.position.timestamp_ms
		state.speed = wire.position.speed
		replace_str(&state.context_uri, wire.ctx.uri, allocator)
		state.shuffle = wire.options.shuffle
		state.repeat = parse_repeat(wire.options.repeat)
		free_track_info(&state.track)
		state.track, _ = extract_track(wire.item, false, allocator)
		return .Playback_State, true
	case "track_changed":
		free_track_info(&state.track)
		state.track, _ = extract_track(wire.item, false, allocator)
		return .Track_Changed, true
	case "playback_changed":
		was_playing := state.playing
		now_playing := state.active && wire.status == "playing"
		if wire.position.timestamp_ms > 0 {
			state.position_ms = max(0, wire.position.position_ms)
			state.timestamp_ms = wire.position.timestamp_ms
			state.speed = wire.position.speed
		} else {
			now_ms := time.to_unix_nanoseconds(time.now()) / 1_000_000
			if was_playing && !now_playing {
				state.position_ms = current_position_ms_at(state^, now_ms)
				state.timestamp_ms = now_ms
			} else if !was_playing && now_playing {
				state.timestamp_ms = now_ms
				if state.speed <= 0 {state.speed = 1}
			}
		}
		state.playing = now_playing
		return .Playback_Changed, true
	case "volume_changed":
		if vol := parse_volume(wire.volume); vol >= 0 {state.volume = vol}
		return .Volume_Changed, true
	case "device_changed":
		state.active = wire.is_active
		if !state.active && state.playing {
			now_ms := time.to_unix_nanoseconds(time.now()) / 1_000_000
			state.position_ms = current_position_ms_at(state^, now_ms)
			state.timestamp_ms = now_ms
			state.playing = false
		}
		return .Device_Changed, true
	case "context_changed":
		replace_str(&state.context_uri, wire.ctx.uri, allocator)
		return .Context_Changed, true
	case "options_changed":
		state.shuffle = wire.options.shuffle
		state.repeat = parse_repeat(wire.options.repeat)
		return .Options_Changed, true
	case "position_sync":
		state.position_ms = max(0, wire.position.position_ms)
		state.timestamp_ms = wire.position.timestamp_ms
		state.speed = wire.position.speed
		return .Position_Sync, true
	case "queue_changed":
		free_queue(queue)
		queue^ = make([dynamic]Track_Info, 0, len(wire.upcoming), allocator)
		for entry in wire.upcoming {
			t := extract_track(entry.item, entry.source == "queue", allocator) or_continue
			append(queue, t)
		}
		return .Queue_Changed, true
	case "command_result":
		return .Command_Result, true
	case "error":
		if err_msg != nil {err_msg^ = wire.message}
		return .Error, true
	}
	return .None, false
}
