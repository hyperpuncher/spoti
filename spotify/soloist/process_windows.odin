#+build windows
package soloist

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import win "core:sys/windows"

@(private = "file")
JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE :: win.DWORD(0x00002000)

@(private = "file")
JobObjectExtendedLimitInformation :: win.DWORD(9)

@(private = "file")
JOBOBJECT_BASIC_LIMIT_INFORMATION :: struct {
	PerProcessUserTimeLimit: i64,
	PerJobUserTimeLimit:     i64,
	LimitFlags:              win.DWORD,
	MinimumWorkingSetSize:   uint,
	MaximumWorkingSetSize:   uint,
	ActiveProcessLimit:      win.DWORD,
	Affinity:                uint,
	PriorityClass:           win.DWORD,
	SchedulingClass:         win.DWORD,
}

@(private = "file")
IO_COUNTERS :: struct {
	ReadOperationCount:  u64,
	WriteOperationCount: u64,
	OtherOperationCount: u64,
	ReadTransferCount:   u64,
	WriteTransferCount:  u64,
	OtherTransferCount:  u64,
}

@(private = "file")
JOBOBJECT_EXTENDED_LIMIT_INFORMATION :: struct {
	BasicLimitInformation: JOBOBJECT_BASIC_LIMIT_INFORMATION,
	IoInfo:                IO_COUNTERS,
	ProcessMemoryLimit:    uint,
	JobMemoryLimit:        uint,
	PeakProcessMemoryUsed: uint,
	PeakJobMemoryUsed:     uint,
}

foreign import kernel32 "system:Kernel32.lib"

@(default_calling_convention = "system")
foreign kernel32 {
	CreateJobObjectW :: proc(lpJobAttributes: rawptr, lpName: win.LPCWSTR) -> win.HANDLE ---
	SetInformationJobObject :: proc(hJob: win.HANDLE, JobObjectInformationClass: win.DWORD, lpJobObjectInformation: rawptr, cbJobObjectInformationLength: win.DWORD) -> win.BOOL ---
	AssignProcessToJobObject :: proc(hJob: win.HANDLE, hProcess: win.HANDLE) -> win.BOOL ---
}

Process :: struct {
	handle:  win.HANDLE,
	job:     win.HANDLE,
	running: bool,
}

Daemon_Lock :: struct {
	handle: win.HANDLE,
}

// Acquire an exclusive, non-inheritable handle on <data_dir>/spoti.lock so only
// one spoti instance owns the Soloist daemon lifecycle.
try_acquire_lock :: proc(data_dir: string) -> (lock: Daemon_Lock, ok: bool) {
	path := win.utf8_to_wstring(fmt.tprintf("%s/spoti.lock", data_dir), context.temp_allocator)
	h := win.CreateFileW(
		path,
		win.GENERIC_WRITE,
		0,
		nil,
		win.OPEN_ALWAYS,
		win.FILE_ATTRIBUTE_NORMAL,
		nil,
	)
	if h == win.INVALID_HANDLE_VALUE {return {}, false}
	return {handle = h}, true
}

release_lock :: proc(lock: ^Daemon_Lock) {
	if lock.handle != nil && lock.handle != win.INVALID_HANDLE_VALUE {
		_ = win.CloseHandle(lock.handle)
		lock.handle = nil
	}
}

quote_windows_arg :: proc(b: ^strings.Builder, arg: string) {
	strings.write_byte(b, '"')
	for ch in arg {
		if ch == '"' {strings.write_byte(b, '\\')}
		strings.write_rune(b, ch)
	}
	strings.write_byte(b, '"')
}

start_process :: proc(exe: string, args: []string) -> (proc_handle: Process, ok: bool) {
	cmd := strings.builder_make(context.temp_allocator)
	quote_windows_arg(&cmd, exe)
	for arg in args {
		strings.write_byte(&cmd, ' ')
		quote_windows_arg(&cmd, arg)
	}
	cmdline := win.utf8_to_wstring(strings.to_string(cmd), context.temp_allocator)
	startup := win.STARTUPINFOW {
		cb = size_of(win.STARTUPINFOW),
	}
	info: win.PROCESS_INFORMATION
	if !win.CreateProcessW(
		nil,
		cmdline,
		nil,
		nil,
		false,
		win.CREATE_NO_WINDOW,
		nil,
		nil,
		&startup,
		&info,
	) {return {}, false}
	_ = win.CloseHandle(info.hThread)

	job := CreateJobObjectW(nil, nil)
	if job != nil {
		limit: JOBOBJECT_EXTENDED_LIMIT_INFORMATION
		limit.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
		_ = SetInformationJobObject(job, JobObjectExtendedLimitInformation, &limit, size_of(limit))
		_ = AssignProcessToJobObject(job, info.hProcess)
	}

	return {handle = info.hProcess, job = job, running = true}, true
}

poll_process :: proc(p: ^Process) -> (exited: bool, code: int) {
	if !p.running || p.handle == nil {return true, 0}
	if win.WaitForSingleObject(p.handle, 0) != win.WAIT_OBJECT_0 {return false, 0}
	exit_code: win.DWORD
	_ = win.GetExitCodeProcess(p.handle, &exit_code)
	_ = win.CloseHandle(p.handle)
	if p.job != nil {_ = win.CloseHandle(p.job)}
	p^ = {}
	return true, int(exit_code)
}

cleanup_stale_pid :: proc(data_dir: string) {
	path := fmt.tprintf("%s/soloist.pid", data_dir)
	bytes, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {return}
	n, parsed := strconv.parse_int(strings.trim_space(string(bytes)))
	if parsed && n > 0 {
		h := win.OpenProcess(win.PROCESS_TERMINATE | win.SYNCHRONIZE, false, win.DWORD(n))
		if h != nil {
			_ = win.TerminateProcess(h, 0)
			_ = win.WaitForSingleObject(h, 1000)
			_ = win.CloseHandle(h)
		}
	}
	_ = os.remove(path)
}

stop_process :: proc(p: ^Process) {
	if !p.running {return}
	if p.handle != nil {
		_ = win.TerminateProcess(p.handle, 0)
		_ = win.WaitForSingleObject(p.handle, 1500)
		_ = win.CloseHandle(p.handle)
	}
	if p.job != nil {_ = win.CloseHandle(p.job)}
	p^ = {}
}
