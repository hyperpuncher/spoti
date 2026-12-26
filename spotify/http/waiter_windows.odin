#+build windows
package http

import "core:net"
import win32 "core:sys/windows"
import "core:time"

// Cross-thread wait handle backed by a Win32 event and WSAEventSelect.
Waiter :: struct {
	wake:       win32.HANDLE,
	sock_event: win32.WSAEVENT,
	bound_sock: net.TCP_Socket,
	bound:      bool,
}

waiter_open :: proc() -> Waiter {
	wake := win32.CreateEventW(nil, false, false, nil)
	if wake == nil {return {}}
	sock_event := win32.WSACreateEvent()
	if sock_event == nil {
		win32.CloseHandle(wake)
		return {}
	}
	return {wake = wake, sock_event = sock_event}
}

waiter_wake :: proc(waiter: ^Waiter) {
	if waiter.wake != nil {win32.SetEvent(waiter.wake)}
}

waiter_close :: proc(waiter: ^Waiter) {
	if waiter.sock_event != nil {_ = win32.WSACloseEvent(waiter.sock_event)}
	if waiter.wake != nil {win32.CloseHandle(waiter.wake)}
	waiter^ = {}
}

// Wait up to timeout_ms for incoming data on socket (if non-nil) or a wake.
waiter_wait :: proc(waiter: ^Waiter, socket: ^WebSocket, timeout_ms: i32) {
	if timeout_ms <= 0 || ws_has_buffered(socket) {return}
	if waiter.wake == nil {
		cap_ms: i32 = socket != nil ? 20 : 100
		time.sleep(time.Duration(min(timeout_ms, cap_ms)) * time.Millisecond)
		return
	}
	events: [2]win32.WSAEVENT = {win32.WSAEVENT(waiter.wake), waiter.sock_event}
	count: win32.DWORD = 1
	if socket != nil && socket.open && waiter.sock_event != nil {
		if !waiter.bound || waiter.bound_sock != socket.sock {
			_ = win32.WSAEventSelect(
				win32.SOCKET(socket.sock),
				waiter.sock_event,
				win32.FD_READ | win32.FD_CLOSE,
			)
			waiter.bound_sock = socket.sock
			waiter.bound = true
		}
		count = 2
	} else {
		waiter.bound = false
	}
	_ = win32.WSAWaitForMultipleEvents(count, &events[0], false, win32.DWORD(timeout_ms), false)
	if count == 2 {
		net_events: win32.WSANETWORKEVENTS
		_ = win32.WSAEnumNetworkEvents(win32.SOCKET(socket.sock), waiter.sock_event, &net_events)
	}
}
