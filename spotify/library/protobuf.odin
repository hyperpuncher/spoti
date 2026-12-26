// Minimal protobuf wire codec and extended-metadata helpers for
// Spotify playlist4 and track metadata reads.
package library

import varint "core:encoding/varint"

TRACK_V4 :: 10
EXTENDED_METADATA_ADDRESS :: "https://spclient.wg.spotify.com/extended-metadata/v0/extended-metadata"

read_varint :: proc(data: []u8, pos: ^int) -> (value: u64, ok: bool) {
	if pos^ >= len(data) {return 0, false}
	v, count, err := varint.decode_uleb128(data[pos^:])
	if err != .None || count > 10 || v > u128(max(u64)) {return 0, false}
	pos^ += count
	return u64(v), true
}

// Walk one protobuf field, skipping unused wire types safely.
next_field :: proc(
	data: []u8,
	pos: ^int,
) -> (
	field: u64,
	wire: u64,
	bytes: []u8,
	number: u64,
	ok: bool,
) {
	key, valid := read_varint(data, pos)
	if !valid || key >> 3 == 0 {return}
	field, wire = key >> 3, key & 7
	switch wire {
	case 0:
		number, ok = read_varint(data, pos)
	case 1:
		if len(data) - pos^ < 8 {return}
		pos^ += 8
		ok = true
	case 2:
		length, length_valid := read_varint(data, pos)
		if !length_valid || length > u64(len(data) - pos^) {return}
		bytes = data[pos^:pos^ + int(length)]
		pos^ += int(length)
		ok = true
	case 5:
		if len(data) - pos^ < 4 {return}
		pos^ += 4
		ok = true
	}
	return
}

get_bytes :: proc(data: []u8, wanted: u64) -> (value: []u8, found, valid: bool) {
	pos := 0
	for pos < len(data) {
		field, wire, bytes, _, ok := next_field(data, &pos)
		if !ok {return nil, false, false}
		if field == wanted {
			if found || wire != 2 {return nil, false, false}
			value, found = bytes, true
		}
	}
	return value, found, true
}

get_number :: proc(data: []u8, wanted: u64) -> (value: u64, found, valid: bool) {
	pos := 0
	for pos < len(data) {
		field, wire, _, number, ok := next_field(data, &pos)
		if !ok {return 0, false, false}
		if field == wanted {
			if found || wire != 0 {return 0, false, false}
			value, found = number, true
		}
	}
	return value, found, true
}

put_varint :: proc(out: ^[dynamic]u8, value: u64) {
	bytes: [10]u8
	count, _ := varint.encode_uleb128(bytes[:], u128(value))
	append(out, ..bytes[:count])
}

put_bytes :: proc(out: ^[dynamic]u8, field: u64, value: []u8) {
	put_varint(out, field << 3 | 2)
	put_varint(out, u64(len(value)))
	append(out, ..value)
}

extension_status :: proc(message: []u8) -> (code: u64, ok: bool) {
	header, _, valid := get_bytes(message, 1)
	if !valid {return}
	code, _, ok = get_number(header, 1)
	return
}

track_unavailable_everywhere :: proc(message: []u8) -> bool {
	blocked := false
	pos := 0
	for pos < len(message) {
		field, wire, restriction, _, valid := next_field(message, &pos)
		if !valid || field == 13 {return false}
		if field != 11 || wire != 2 {continue}
		allowed, present, readable := get_bytes(restriction, 2)
		_, catalogue, catalogue_valid := get_bytes(restriction, 1)
		_, named, named_valid := get_bytes(restriction, 5)
		kind, _, kind_valid := get_number(restriction, 4)
		if readable &&
		   present &&
		   len(allowed) == 0 &&
		   catalogue_valid &&
		   !catalogue &&
		   named_valid &&
		   !named &&
		   kind_valid &&
		   kind == 0 {
			blocked = true
		}
	}
	return blocked
}

extension_request :: proc(request: ^[dynamic]u8, uri: string, kind: u64) {
	entity := make([dynamic]u8)
	defer delete(entity)
	put_bytes(&entity, 1, transmute([]u8)uri)
	put_bytes(&entity, 2, []u8{0x08, u8(kind)})
	put_bytes(request, 2, entity[:])
}
