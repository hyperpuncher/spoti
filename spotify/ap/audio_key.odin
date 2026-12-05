package ap

import "core:encoding/endian"

// Audio-key request is file ID (20 bytes), track GID (16 bytes), a big-endian
// sequence (4 bytes), then two zero bytes. AP commands: 0x0c request,
// 0x0d key, 0x0e refusal. Keys must never be printed or stored on disk.
request_audio_key :: proc(file_id: [20]u8, track_id: [16]u8, sequence: u32) -> [42]u8 {
	packet: [42]u8
	file, track := file_id, track_id
	copy(packet[:20], file[:])
	copy(packet[20:36], track[:])
	endian.unchecked_put_u32be(packet[36:], sequence)
	return packet
}

Audio_Key_Result :: enum {
	Invalid,
	Granted,
	Refused,
}

read_audio_key :: proc(
	command: u8,
	packet: []u8,
	expected_sequence: u32,
) -> (
	key: [16]u8,
	result: Audio_Key_Result,
) {
	if len(packet) < 4 {return {}, .Invalid}
	sequence := endian.unchecked_get_u32be(packet[:4])
	if sequence != expected_sequence {return {}, .Invalid}
	switch command {
	case 0x0d:
		if len(packet) != 20 {return {}, .Invalid}
		copy(key[:], packet[4:20])
		return key, .Granted
	case 0x0e:
		if len(packet) < 5 {return {}, .Invalid}
		return {}, .Refused
	}
	return {}, .Invalid
}
