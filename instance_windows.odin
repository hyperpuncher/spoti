#+build windows
// Single-instance guard using a Win32 named mutex. A second launch restores
// and focuses the existing spoti window and exits immediately.
package main

import win "core:sys/windows"

foreign import kernel32 "system:Kernel32.lib"

@(default_calling_convention = "system")
foreign kernel32 {
	CreateMutexW :: proc(lpMutexAttributes: rawptr, bInitialOwner: win.BOOL, lpName: win.LPCWSTR) -> win.HANDLE ---
}

Single_Instance :: struct {
	mutex_handle: win.HANDLE,
}

instance_acquire :: proc(inst: ^Single_Instance) -> bool {
	handle := CreateMutexW(nil, false, win.L("Local\\app.spoti.instance"))
	if handle == nil {return true}
	if win.GetLastError() == win.ERROR_ALREADY_EXISTS {
		win.CloseHandle(handle)
		if hwnd := win.FindWindowW(nil, win.L("spoti")); hwnd != nil {
			if win.IsIconic(hwnd) {win.ShowWindow(hwnd, win.SW_RESTORE)}
			win.SetForegroundWindow(hwnd)
		}
		return false
	}
	inst.mutex_handle = handle
	return true
}

instance_set_wake :: proc(inst: ^Single_Instance, wake: proc "c" (_: rawptr)) {}

instance_take_raise :: proc(
	inst: ^Single_Instance,
	allocator := context.temp_allocator,
) -> (
	token: string,
	raised: bool,
) {
	return "", false
}

instance_release :: proc(inst: ^Single_Instance) {
	if inst.mutex_handle != nil {
		win.CloseHandle(inst.mutex_handle)
		inst.mutex_handle = nil
	}
}
