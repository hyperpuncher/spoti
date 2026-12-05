#+build windows
package connect

import "core:time"

Wake_Pipe :: struct {}

wake_open :: proc(_: ^Wake_Pipe) {}
wake_signal :: proc(_: ^Wake_Pipe) {}

wake_wait :: proc(_: ^Wake_Pipe, _: i64, timeout_ms: i32) {
	if timeout_ms > 0 {time.sleep(time.Duration(min(timeout_ms, 20)) * time.Millisecond)}
}

wake_close :: proc(_: ^Wake_Pipe) {}
