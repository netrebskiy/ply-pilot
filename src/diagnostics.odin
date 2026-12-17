package main

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:sys/windows"
import "core:time"

DIAG_RING_SIZE       :: 64 * 1024
DIAG_FLUSH_THRESHOLD :: 4 * 1024
DIAG_MAX_STACK_FRAMES :: 48
DIAG_DEFAULT_MAX_FILES :: 10

Log_Level :: enum u8 {
	Debug = 0,
	Info  = 1,
	Warn  = 2,
	Error = 3,
	Fatal = 4,
}

g_log_quiet: bool = false

Diag_Config :: struct {
	log_dir:               string,
	crash_dir:             string,
	min_level:             Log_Level,
	file_enabled:          bool,
	stderr_enabled:        bool,
	install_crash_handler: bool,
	max_log_files:         int,
	max_crash_files:       int,
}

Diag_Dump_Result :: struct {
	ok:               bool,
	report_path:      [512]u8,
	report_path_len:  int,
	minidump_path:    [512]u8,
	minidump_path_len: int,
	minidump_written: bool,
}

Diag_State :: struct {
	initialized:           bool,
	lock:                  sync.Atomic_Mutex,
	min_level:             Log_Level,
	file_enabled:          bool,
	stderr_enabled:        bool,
	crash_handler_installed: bool,
	prev_exception_filter: windows.LPTOP_LEVEL_EXCEPTION_FILTER,

	log_dir:               [512]u8,
	log_dir_len:           int,
	log_path:              [512]u8,
	log_path_len:          int,
	crash_dir:             [512]u8,
	crash_dir_len:         int,
	log_file:              windows.HANDLE,

	// Circular byte buffer holding recent formatted log lines (zero heap allocation)
	ring:                  [DIAG_RING_SIZE]u8,
	ring_head:             u64,
	ring_flushed:          u64,

	// Session metrics & breadcrumbs
	session_start:         time.Tick,
	counts:                [Log_Level]u64,
	last_command:          [128]u8,
	last_command_len:      int,
	active_project:        [260]u8,
	active_project_len:    int,

	// Crash-handler static scratch (avoids large stack frames during stack overflow)
	crash_in_progress:     i32,
	crash_report_buf:      [32768]u8,
	crash_ring_copy:       [16384]u8,
	crash_wpath:           [512]u16,
	crash_frames:          [DIAG_MAX_STACK_FRAMES]rawptr,
	crash_sym_buf:         [size_of(windows.SYMBOL_INFO) + 256]u8,
}

g_diag: Diag_State = {
	min_level      = .Info,
	stderr_enabled = true,
	log_file       = windows.INVALID_HANDLE_VALUE,
}

when ODIN_OS == .Windows {
	foreign import diag_kernel32 "system:Kernel32.lib"

	@(default_calling_convention = "system")
	foreign diag_kernel32 {
		GetLocalTime      :: proc(lpSystemTime: ^windows.SYSTEMTIME) ---
		IsDebuggerPresent :: proc() -> windows.BOOL ---
	}

	Diag_MiniDumpWriteDump_Proc :: #type proc "system" (
		hProcess:        windows.HANDLE,
		ProcessId:       windows.DWORD,
		hFile:           windows.HANDLE,
		DumpType:        windows.MINIDUMP_TYPE,
		ExceptionParam:  ^windows.MINIDUMP_EXCEPTION_INFORMATION,
		UserStreamParam: ^windows.MINIDUMP_USER_STREAM_INFORMATION,
		CallbackPara:    ^windows.MINIDUMP_CALLBACK_INFORMATION,
	) -> windows.BOOL

	Diag_SymSetOptions_Proc :: #type proc "system" (SymOptions: windows.DWORD) -> windows.DWORD
	Diag_SymInitialize_Proc :: #type proc "system" (hProcess: windows.HANDLE, UserSearchPath: windows.PCSTR, fInvadeProcess: windows.BOOL) -> windows.BOOL
	Diag_SymCleanup_Proc :: #type proc "system" (hProcess: windows.HANDLE) -> windows.BOOL
	Diag_SymFromAddr_Proc :: #type proc "system" (hProcess: windows.HANDLE, Address: windows.DWORD64, Displacement: windows.PDWORD64, Symbol: windows.PSYMBOL_INFO) -> windows.BOOL
	Diag_SymGetLineFromAddr64_Proc :: #type proc "system" (hProcess: windows.HANDLE, Address: windows.DWORD64, Displacement: windows.PDWORD, Line: windows.PIMAGEHLP_LINE64) -> windows.BOOL
}

// --- Static Buffer & UTF-16 Helpers (Zero-Allocation, Crash-Safe) ---

diag_copy_str :: proc(dst: []u8, src: string) -> int {
	n := min(len(src), len(dst))
	if n > 0 {
		mem.copy(&dst[0], raw_data(src), n)
	}
	return n
}

diag_buf_append :: proc(buf: []u8, used: ^int, s: string) {
	rem := len(buf) - used^
	if rem <= 0 || len(s) == 0 {
		return
	}
	n := min(len(s), rem)
	mem.copy(&buf[used^], raw_data(s), n)
	used^ += n
}

diag_buf_printf :: proc(buf: []u8, used: ^int, format: string, args: ..any) {
	if used^ >= len(buf) {
		return
	}
	s := fmt.bprintf(buf[used^:], format, ..args)
	used^ += len(s)
}

// Stack-safe UTF-8 to NUL-terminated UTF-16 converter (no allocator calls)
diag_utf8_to_utf16_buf :: proc(src: string, dst: []u16) -> int {
	if len(dst) == 0 {
		return 0
	}
	out := 0
	max_out := len(dst) - 1
	i := 0
	n := len(src)
	for i < n && out < max_out {
		b := src[i]
		if b < 0x80 {
			dst[out] = u16(b)
			out += 1
			i += 1
		} else if (b & 0xE0) == 0xC0 && i + 1 < n {
			cp := (u32(b & 0x1F) << 6) | u32(src[i + 1] & 0x3F)
			dst[out] = u16(cp)
			out += 1
			i += 2
		} else if (b & 0xF0) == 0xE0 && i + 2 < n {
			cp := (u32(b & 0x0F) << 12) | (u32(src[i + 1] & 0x3F) << 6) | u32(src[i + 2] & 0x3F)
			dst[out] = u16(cp)
			out += 1
			i += 3
		} else if (b & 0xF8) == 0xF0 && i + 3 < n && out + 1 < max_out {
			cp := (u32(b & 0x07) << 18) | (u32(src[i + 1] & 0x3F) << 12) | (u32(src[i + 2] & 0x3F) << 6) | u32(src[i + 3] & 0x3F)
			cp -= 0x10000
			dst[out] = u16(0xD800 + (cp >> 10))
			dst[out + 1] = u16(0xDC00 + (cp & 0x3FF))
			out += 2
			i += 4
		} else {
			dst[out] = '?'
			out += 1
			i += 1
		}
	}
	dst[out] = 0
	return out
}

diag_level_tag :: proc(level: Log_Level) -> string {
	switch level {
	case .Debug: return "DEBUG"
	case .Info:  return "INFO"
	case .Warn:  return "WARN"
	case .Error: return "ERROR"
	case .Fatal: return "FATAL"
	}
	return "INFO"
}

diag_parse_level :: proc(s: string) -> (Log_Level, bool) {
	lower := strings.to_lower(strings.trim_space(s), context.temp_allocator)
	switch lower {
	case "debug": return .Debug, true
	case "info":  return .Info, true
	case "warn", "warning": return .Warn, true
	case "error": return .Error, true
	case "fatal": return .Fatal, true
	}
	return .Info, false
}

diag_default_base_dir :: proc(allocator := context.temp_allocator) -> (string, bool) {
	exe, _ := os.get_executable_directory(context.temp_allocator)
	if portable_directory(exe) {
		dir, err := filepath.join({exe, "diagnostics"}, allocator)
		return dir, err == nil
	}
	base := os.get_env("LOCALAPPDATA", context.temp_allocator)
	if len(base) == 0 {
		base = os.get_env("APPDATA", context.temp_allocator)
	}
	if len(base) > 0 {
		dir, err := filepath.join({base, "PlyPilot"}, allocator)
		if err == nil && len(dir) > 0 {
			return dir, true
		}
	}
	exe_dir, eerr := os.get_executable_directory(context.temp_allocator)
	if eerr == nil && len(exe_dir) > 0 {
		out, jerr := filepath.join({exe_dir, "diagnostics"}, allocator)
		if jerr == nil {
			return out, true
		}
	}
	return "", false
}

diag_format_timestamp_file :: proc(buf: []u8) -> string {
	when ODIN_OS == .Windows {
		st: windows.SYSTEMTIME
		GetLocalTime(&st)
		return fmt.bprintf(
			buf,
			"%04d%02d%02d_%02d%02d%02d",
			st.year, st.month, st.day,
			st.hour, st.minute, st.second,
		)
	} else {
		return fmt.bprintf(buf, "session")
	}
}

diag_format_timestamp_log :: proc(buf: []u8) -> string {
	when ODIN_OS == .Windows {
		st: windows.SYSTEMTIME
		GetLocalTime(&st)
		return fmt.bprintf(
			buf,
			"%04d-%02d-%02d %02d:%02d:%02d.%03d",
			st.year, st.month, st.day,
			st.hour, st.minute, st.second, st.milliseconds,
		)
	} else {
		return fmt.bprintf(buf, "0000-00-00 00:00:00.000")
	}
}

diag_write_handle_all :: proc(h: windows.HANDLE, data: []u8) -> bool {
	if h == windows.INVALID_HANDLE_VALUE || h == nil || len(data) == 0 {
		return false
	}
	offset := 0
	for offset < len(data) {
		written: windows.DWORD
		chunk := min(len(data) - offset, 1 << 20)
		if !windows.WriteFile(h, &data[offset], windows.DWORD(chunk), &written, nil) || written == 0 {
			return false
		}
		offset += int(written)
	}
	return true
}

// --- Zero-Allocation File Rotation (Keeps newest `keep` files matching `pattern`) ---

Diag_File_Entry :: struct {
	name:       [260]u16,
	write_time: u64,
}

diag_rotate_files :: proc(dir: string, pattern: string, keep: int) {
	when ODIN_OS == .Windows {
		if len(dir) == 0 || keep <= 0 {
			return
		}
		search_utf8: [512]u8
		search_str := fmt.bprintf(search_utf8[:], "%s\\%s", dir, pattern)
		wsearch: [512]u16
		diag_utf8_to_utf16_buf(search_str, wsearch[:])

		fd: windows.WIN32_FIND_DATAW
		h := windows.FindFirstFileW(cstring16(&wsearch[0]), &fd)
		if h == windows.INVALID_HANDLE_VALUE {
			return
		}
		defer windows.FindClose(h)

		MAX_SCAN :: 64
		entries: [MAX_SCAN]Diag_File_Entry
		count := 0
		for {
			is_dir := (fd.dwFileAttributes & windows.FILE_ATTRIBUTE_DIRECTORY) != 0
			if !is_dir && count < MAX_SCAN {
				e := &entries[count]
				mem.copy(&e.name[0], &fd.cFileName[0], size_of(e.name))
				e.write_time = (u64(fd.ftLastWriteTime.dwHighDateTime) << 32) | u64(fd.ftLastWriteTime.dwLowDateTime)
				count += 1
			}
			if !windows.FindNextFileW(h, &fd) {
				break
			}
		}

		if count <= keep {
			return
		}

		// Insertion sort oldest first by write_time
		for i in 1 ..< count {
			key := entries[i]
			j := i - 1
			for j >= 0 && entries[j].write_time > key.write_time {
				entries[j + 1] = entries[j]
				j -= 1
			}
			entries[j + 1] = key
		}

		dir_w: [512]u16
		dir_wlen := diag_utf8_to_utf16_buf(dir, dir_w[:])
		del_count := count - keep
		for i in 0 ..< del_count {
			full_w: [512]u16
			pos := 0
			if dir_wlen > 0 && dir_wlen + 2 < len(full_w) {
				mem.copy(&full_w[0], &dir_w[0], dir_wlen * size_of(u16))
				pos = dir_wlen
				if full_w[pos - 1] != '\\' && full_w[pos - 1] != '/' {
					full_w[pos] = '\\'
					pos += 1
				}
			}
			k := 0
			for k < len(entries[i].name) && entries[i].name[k] != 0 && pos + 1 < len(full_w) {
				full_w[pos] = entries[i].name[k]
				pos += 1
				k += 1
			}
			full_w[pos] = 0
			windows.DeleteFileW(cstring16(&full_w[0]))
		}
	}
}

// --- Ring Buffer Operations (Caller must hold g_diag.lock) ---

diag_ring_write_locked :: proc(data: []u8) {
	if len(data) == 0 {
		return
	}
	src := data
	if len(src) > DIAG_RING_SIZE {
		src = src[len(src) - DIAG_RING_SIZE:]
	}
	pos := int(g_diag.ring_head % DIAG_RING_SIZE)
	first := min(len(src), DIAG_RING_SIZE - pos)
	mem.copy(&g_diag.ring[pos], &src[0], first)
	if first < len(src) {
		mem.copy(&g_diag.ring[0], &src[first], len(src) - first)
	}
	g_diag.ring_head += u64(len(src))
	if g_diag.ring_head - g_diag.ring_flushed > DIAG_RING_SIZE {
		g_diag.ring_flushed = g_diag.ring_head - DIAG_RING_SIZE
	}
}

diag_ring_flush_locked :: proc(sync_disk: bool) {
	if g_diag.log_file == windows.INVALID_HANDLE_VALUE || g_diag.log_file == nil {
		return
	}
	if g_diag.ring_flushed >= g_diag.ring_head {
		if sync_disk {
			windows.FlushFileBuffers(g_diag.log_file)
		}
		return
	}
	pending := g_diag.ring_head - g_diag.ring_flushed
	if pending > DIAG_RING_SIZE {
		g_diag.ring_flushed = g_diag.ring_head - DIAG_RING_SIZE
		pending = DIAG_RING_SIZE
	}
	start := int(g_diag.ring_flushed % DIAG_RING_SIZE)
	first := min(int(pending), DIAG_RING_SIZE - start)
	_ = diag_write_handle_all(g_diag.log_file, g_diag.ring[start : start + first])
	if first < int(pending) {
		_ = diag_write_handle_all(g_diag.log_file, g_diag.ring[0 : int(pending) - first])
	}
	g_diag.ring_flushed = g_diag.ring_head
	if sync_disk {
		windows.FlushFileBuffers(g_diag.log_file)
	}
}

diag_ring_snapshot_unlocked :: proc(dst: []u8) -> int {
	head := g_diag.ring_head
	avail := min(head, u64(DIAG_RING_SIZE))
	to_copy := min(int(avail), len(dst))
	if to_copy <= 0 {
		return 0
	}
	start_abs := head - u64(to_copy)
	start := int(start_abs % DIAG_RING_SIZE)
	first := min(to_copy, DIAG_RING_SIZE - start)
	mem.copy(&dst[0], &g_diag.ring[start], first)
	if first < to_copy {
		mem.copy(&dst[first], &g_diag.ring[0], to_copy - first)
	}
	return to_copy
}

// --- Public Initialization, Shutdown, Breadcrumbs ---

diag_init :: proc(cfg: Diag_Config) -> bool {
	sync.atomic_mutex_lock(&g_diag.lock)
	defer sync.atomic_mutex_unlock(&g_diag.lock)

	if g_diag.log_file != windows.INVALID_HANDLE_VALUE && g_diag.log_file != nil {
		diag_ring_flush_locked(true)
		windows.CloseHandle(g_diag.log_file)
		g_diag.log_file = windows.INVALID_HANDLE_VALUE
	}

	g_diag.min_level = cfg.min_level
	g_diag.file_enabled = cfg.file_enabled
	g_diag.stderr_enabled = cfg.stderr_enabled
	g_diag.session_start = time.tick_now()
	g_diag.log_path_len = 0
	g_diag.log_dir_len = 0
	g_diag.crash_dir_len = 0
	g_diag.ring_head = 0
	g_diag.ring_flushed = 0
	g_diag.counts = {}
	g_diag.last_command_len = 0
	g_diag.active_project_len = 0
	intrinsics.atomic_store_explicit(&g_diag.crash_in_progress, 0, .Seq_Cst)

	log_dir := cfg.log_dir
	crash_dir := cfg.crash_dir
	if len(log_dir) == 0 || len(crash_dir) == 0 {
		if base, ok := diag_default_base_dir(context.temp_allocator); ok {
			if len(log_dir) == 0 {
				if d, err := filepath.join({base, "logs"}, context.temp_allocator); err == nil {
					log_dir = d
				}
			}
			if len(crash_dir) == 0 {
				if d, err := filepath.join({base, "crashes"}, context.temp_allocator); err == nil {
					crash_dir = d
				}
			}
		}
	}

	g_diag.log_dir_len = diag_copy_str(g_diag.log_dir[:], log_dir)
	g_diag.crash_dir_len = diag_copy_str(g_diag.crash_dir[:], crash_dir)

	max_logs := cfg.max_log_files > 0 ? cfg.max_log_files : DIAG_DEFAULT_MAX_FILES
	max_crashes := cfg.max_crash_files > 0 ? cfg.max_crash_files : DIAG_DEFAULT_MAX_FILES

	if g_diag.file_enabled && g_diag.log_dir_len > 0 {
		ld := string(g_diag.log_dir[:g_diag.log_dir_len])
		_ = os.make_directory_all(ld)
		diag_rotate_files(ld, "plypilot_*.log", max(1, max_logs - 1))

		ts_buf: [32]u8
		ts := diag_format_timestamp_file(ts_buf[:])
		pid := windows.GetCurrentProcessId()
		path_str := fmt.bprintf(g_diag.log_path[:], "%s\\plypilot_%s_pid%d.log", ld, ts, pid)
		g_diag.log_path_len = len(path_str)

		wpath: [512]u16
		diag_utf8_to_utf16_buf(path_str, wpath[:])
		h := windows.CreateFileW(
			cstring16(&wpath[0]),
			windows.GENERIC_WRITE,
			windows.FILE_SHARE_READ | windows.FILE_SHARE_WRITE,
			nil,
			windows.CREATE_ALWAYS,
			windows.FILE_ATTRIBUTE_NORMAL,
			nil,
		)
		if h != windows.INVALID_HANDLE_VALUE {
			g_diag.log_file = h
		} else {
			g_diag.file_enabled = false
			g_diag.log_path_len = 0
		}
	}

	if g_diag.crash_dir_len > 0 && cfg.install_crash_handler {
		cd := string(g_diag.crash_dir[:g_diag.crash_dir_len])
		_ = os.make_directory_all(cd)
		diag_rotate_files(cd, "plypilot_crash_*.dmp", max_crashes)
		diag_rotate_files(cd, "plypilot_crash_*.txt", max_crashes)
	}

	if cfg.install_crash_handler && !g_diag.crash_handler_installed {
		g_diag.prev_exception_filter = windows.SetUnhandledExceptionFilter(diag_unhandled_exception_filter)
		g_diag.crash_handler_installed = true
	}

	g_diag.initialized = true

	// Write session header directly into the ring buffer / file
	hdr_buf: [256]u8
	ts_buf: [32]u8
	ts := diag_format_timestamp_log(ts_buf[:])
	build_mode := ODIN_DEBUG ? "debug" : "release"
	hdr := fmt.bprintf(
		hdr_buf[:],
		"[%s] [INFO] [T:%d] === Ply-Pilot session started (pid=%d, build=%s, level=%s) ===\r\n",
		ts,
		windows.GetCurrentThreadId(),
		windows.GetCurrentProcessId(),
		build_mode,
		diag_level_tag(g_diag.min_level),
	)
	diag_ring_write_locked(transmute([]u8)hdr)
	if g_diag.log_file != windows.INVALID_HANDLE_VALUE {
		diag_ring_flush_locked(false)
	}
	return true
}

diag_shutdown :: proc() {
	sync.atomic_mutex_lock(&g_diag.lock)
	defer sync.atomic_mutex_unlock(&g_diag.lock)

	if g_diag.initialized {
		ts_buf: [32]u8
		ts := diag_format_timestamp_log(ts_buf[:])
		uptime_ms := timer_elapsed_ms(Timer{start = g_diag.session_start})
		ftr_buf: [256]u8
		ftr := fmt.bprintf(
			ftr_buf[:],
			"[%s] [INFO] [T:%d] === Ply-Pilot session ended (uptime=%.1fms, warn=%d, err=%d) ===\r\n",
			ts,
			windows.GetCurrentThreadId(),
			uptime_ms,
			g_diag.counts[.Warn],
			g_diag.counts[.Error],
		)
		diag_ring_write_locked(transmute([]u8)ftr)
	}

	if g_diag.log_file != windows.INVALID_HANDLE_VALUE && g_diag.log_file != nil {
		diag_ring_flush_locked(true)
		windows.CloseHandle(g_diag.log_file)
		g_diag.log_file = windows.INVALID_HANDLE_VALUE
	}

	if g_diag.crash_handler_installed {
		windows.SetUnhandledExceptionFilter(g_diag.prev_exception_filter)
		g_diag.prev_exception_filter = nil
		g_diag.crash_handler_installed = false
	}

	g_diag.initialized = false
	g_diag.file_enabled = false
}

diag_flush :: proc() {
	sync.atomic_mutex_lock(&g_diag.lock)
	defer sync.atomic_mutex_unlock(&g_diag.lock)
	diag_ring_flush_locked(true)
}

diag_set_last_command :: proc(name: string) {
	sync.atomic_mutex_lock(&g_diag.lock)
	g_diag.last_command_len = diag_copy_str(g_diag.last_command[:], name)
	sync.atomic_mutex_unlock(&g_diag.lock)
}

diag_set_active_project :: proc(path: string) {
	sync.atomic_mutex_lock(&g_diag.lock)
	g_diag.active_project_len = diag_copy_str(g_diag.active_project[:], path)
	sync.atomic_mutex_unlock(&g_diag.lock)
}

diag_get_log_path :: proc() -> string {
	return string(g_diag.log_path[:g_diag.log_path_len])
}

diag_get_log_dir :: proc() -> string {
	return string(g_diag.log_dir[:g_diag.log_dir_len])
}

diag_get_crash_dir :: proc() -> string {
	return string(g_diag.crash_dir[:g_diag.crash_dir_len])
}

diag_copy_recent_logs :: proc(dst: []u8) -> int {
	sync.atomic_mutex_lock(&g_diag.lock)
	defer sync.atomic_mutex_unlock(&g_diag.lock)
	return diag_ring_snapshot_unlocked(dst)
}

// --- Core Logging API (Zero-Allocation Hot Path) ---

log_write_internal :: proc(level: Log_Level, to_stderr: bool, format: string, args: ..any) {
	if level < g_diag.min_level && level < .Warn {
		return
	}

	msg_buf: [768]u8
	msg := fmt.bprintf(msg_buf[:], format, ..args)

	ts_buf: [32]u8
	ts := diag_format_timestamp_log(ts_buf[:])
	tid := windows.GetCurrentThreadId()
	tag := diag_level_tag(level)

	line_buf: [1024]u8
	line := fmt.bprintf(line_buf[:], "[%s] [%s] [T:%d] %s\r\n", ts, tag, tid, msg)

	if to_stderr && g_diag.stderr_enabled && !(g_log_quiet && (level == .Info || level == .Debug)) {
		fmt.eprintf("[%s] %s\n", tag, msg)
	}

	when ODIN_OS == .Windows {
		if IsDebuggerPresent() != false {
			// Null-terminate in line_buf if space remains
			if len(line) < len(line_buf) {
				line_buf[len(line)] = 0
				windows.OutputDebugStringA(cstring(&line_buf[0]))
			}
		}
	}

	sync.atomic_mutex_lock(&g_diag.lock)
	g_diag.counts[level] += 1
	diag_ring_write_locked(transmute([]u8)line)
	if g_diag.log_file != windows.INVALID_HANDLE_VALUE && g_diag.log_file != nil {
		unflushed := g_diag.ring_head - g_diag.ring_flushed
		if level >= .Warn || unflushed >= DIAG_FLUSH_THRESHOLD {
			diag_ring_flush_locked(level >= .Error)
		}
	}
	sync.atomic_mutex_unlock(&g_diag.lock)
}

log_msg :: proc(level: Log_Level, format: string, args: ..any) {
	log_write_internal(level, true, format, ..args)
}

log_debug :: proc(format: string, args: ..any) {
	log_write_internal(.Debug, true, format, ..args)
}

log_info :: proc(format: string, args: ..any) {
	log_write_internal(.Info, true, format, ..args)
}

log_warn :: proc(format: string, args: ..any) {
	log_write_internal(.Warn, true, format, ..args)
}

log_error :: proc(format: string, args: ..any) {
	log_write_internal(.Error, true, format, ..args)
}

log_fatal :: proc(format: string, args: ..any) {
	log_write_internal(.Fatal, true, format, ..args)
}

// Records UI status messages into the session log & crash ring without spamming stderr.
diag_record_status :: proc(msg: string) {
	if len(msg) == 0 {
		return
	}
	log_write_internal(.Info, false, "[UI] %s", msg)
}

// --- Crash Dump & Report Generation (Zero-Allocation, Crash-Safe) ---

diag_exception_code_name :: proc(code: windows.DWORD) -> string {
	switch code {
	case 0xC0000005: return "EXCEPTION_ACCESS_VIOLATION"
	case 0xC000001D: return "EXCEPTION_ILLEGAL_INSTRUCTION"
	case 0xC0000025: return "EXCEPTION_NONCONTINUABLE_EXCEPTION"
	case 0xC000008C: return "EXCEPTION_ARRAY_BOUNDS_EXCEEDED"
	case 0xC000008D: return "EXCEPTION_FLT_DENORMAL_OPERAND"
	case 0xC000008E: return "EXCEPTION_FLT_DIVIDE_BY_ZERO"
	case 0xC0000090: return "EXCEPTION_FLT_INVALID_OPERATION"
	case 0xC0000091: return "EXCEPTION_FLT_OVERFLOW"
	case 0xC0000094: return "EXCEPTION_INT_DIVIDE_BY_ZERO"
	case 0xC0000095: return "EXCEPTION_INT_OVERFLOW"
	case 0xC0000096: return "EXCEPTION_PRIV_INSTRUCTION"
	case 0xC00000FD: return "EXCEPTION_STACK_OVERFLOW"
	case 0x80000003: return "EXCEPTION_BREAKPOINT"
	case 0x80000004: return "EXCEPTION_SINGLE_STEP"
	case 0xE06D7363: return "MSC_CPP_EXCEPTION"
	}
	return "UNKNOWN_EXCEPTION"
}

diag_write_minidump_file :: proc(path_utf8: string, ep: ^windows.EXCEPTION_POINTERS) -> bool {
	when ODIN_OS == .Windows {
		dbghelp_name: [16]u16
		diag_utf8_to_utf16_buf("dbghelp.dll", dbghelp_name[:])
		mod := windows.LoadLibraryW(cstring16(&dbghelp_name[0]))
		if mod == nil {
			return false
		}
		defer windows.FreeLibrary(mod)

		fn_raw := windows.GetProcAddress(mod, "MiniDumpWriteDump")
		if fn_raw == nil {
			return false
		}
		write_dump := cast(Diag_MiniDumpWriteDump_Proc)fn_raw

		diag_utf8_to_utf16_buf(path_utf8, g_diag.crash_wpath[:])
		h := windows.CreateFileW(
			cstring16(&g_diag.crash_wpath[0]),
			windows.GENERIC_WRITE,
			0,
			nil,
			windows.CREATE_ALWAYS,
			windows.FILE_ATTRIBUTE_NORMAL,
			nil,
		)
		if h == windows.INVALID_HANDLE_VALUE {
			return false
		}
		defer windows.CloseHandle(h)

		mei: windows.MINIDUMP_EXCEPTION_INFORMATION
		mei_ptr: ^windows.MINIDUMP_EXCEPTION_INFORMATION = nil
		if ep != nil {
			mei = windows.MINIDUMP_EXCEPTION_INFORMATION{
				ThreadId          = windows.GetCurrentThreadId(),
				ExceptionPointers = ep,
				ClientPointers    = false,
			}
			mei_ptr = &mei
		}

		rich_flags := windows.MINIDUMP_TYPE(
			u32(windows.MINIDUMP_TYPE.WithDataSegs) |
			u32(windows.MINIDUMP_TYPE.WithHandleData) |
			u32(windows.MINIDUMP_TYPE.WithUnloadedModules) |
			u32(windows.MINIDUMP_TYPE.WithThreadInfo) |
			u32(windows.MINIDUMP_TYPE.WithIndirectlyReferencedMemory),
		)

		proc_h := windows.GetCurrentProcess()
		pid := windows.GetCurrentProcessId()
		ok := write_dump(proc_h, pid, h, rich_flags, mei_ptr, nil, nil)
		if !ok {
			// Fallback to MiniDumpNormal if extended flags fail on constrained systems
			ok = write_dump(proc_h, pid, h, .Normal, mei_ptr, nil, nil)
		}
		windows.FlushFileBuffers(h)
		return bool(ok)
	} else {
		return false
	}
}

diag_append_stack_trace :: proc(buf: []u8, used: ^int, skip_frames: u32) {
	when ODIN_OS == .Windows {
		count := windows.RtlCaptureStackBackTrace(
			windows.ULONG(skip_frames),
			windows.ULONG(DIAG_MAX_STACK_FRAMES),
			&g_diag.crash_frames[0],
			nil,
		)
		diag_buf_printf(buf, used, "\r\n--- Stack Trace (%d frames) ---\r\n", count)
		if count == 0 {
			diag_buf_append(buf, used, "  <no frames captured>\r\n")
			return
		}

		dbghelp_name: [16]u16
		diag_utf8_to_utf16_buf("dbghelp.dll", dbghelp_name[:])
		mod := windows.LoadLibraryW(cstring16(&dbghelp_name[0]))
		sym_ready := false
		sym_from_addr: Diag_SymFromAddr_Proc = nil
		sym_get_line: Diag_SymGetLineFromAddr64_Proc = nil
		sym_cleanup: Diag_SymCleanup_Proc = nil
		proc_h := windows.GetCurrentProcess()

		if mod != nil {
			sym_set_opts := cast(Diag_SymSetOptions_Proc)windows.GetProcAddress(mod, "SymSetOptions")
			sym_init := cast(Diag_SymInitialize_Proc)windows.GetProcAddress(mod, "SymInitialize")
			sym_from_addr = cast(Diag_SymFromAddr_Proc)windows.GetProcAddress(mod, "SymFromAddr")
			sym_get_line = cast(Diag_SymGetLineFromAddr64_Proc)windows.GetProcAddress(mod, "SymGetLineFromAddr64")
			sym_cleanup = cast(Diag_SymCleanup_Proc)windows.GetProcAddress(mod, "SymCleanup")
			if sym_set_opts != nil {
				_ = sym_set_opts(windows.SYMOPT_LOAD_LINES | windows.SYMOPT_DEFERRED_LOADS)
			}
			if sym_init != nil && sym_from_addr != nil {
				sym_ready = bool(sym_init(proc_h, nil, true))
			}
		}

		defer {
			if sym_ready && sym_cleanup != nil {
				_ = sym_cleanup(proc_h)
			}
			if mod != nil {
				windows.FreeLibrary(mod)
			}
		}

		for i in 0 ..< int(count) {
			addr := windows.DWORD64(uintptr(g_diag.crash_frames[i]))
			if sym_ready && sym_from_addr != nil {
				mem.zero(&g_diag.crash_sym_buf[0], len(g_diag.crash_sym_buf))
				sym := cast(^windows.SYMBOL_INFO)&g_diag.crash_sym_buf[0]
				sym.SizeOfStruct = size_of(windows.SYMBOL_INFO)
				sym.MaxNameLen = 255
				disp: windows.DWORD64
				if sym_from_addr(proc_h, addr, &disp, sym) {
					name_bytes := g_diag.crash_sym_buf[offset_of(windows.SYMBOL_INFO, Name):]
					name_len := min(int(sym.NameLen), 255)
					sym_name := string(name_bytes[:name_len])

					line_info := windows.IMAGEHLP_LINE64{SizeOfStruct = size_of(windows.IMAGEHLP_LINE64)}
					line_disp: windows.DWORD
					if sym_get_line != nil && sym_get_line(proc_h, addr, &line_disp, &line_info) && line_info.FileName != nil {
						diag_buf_printf(
							buf, used,
							"  #%02d  0x%016X  %s + 0x%X  (%s:%d)\r\n",
							i, addr, sym_name, disp, string(cstring(line_info.FileName)), line_info.LineNumber,
						)
					} else {
						diag_buf_printf(buf, used, "  #%02d  0x%016X  %s + 0x%X\r\n", i, addr, sym_name, disp)
					}
					continue
				}
			}
			diag_buf_printf(buf, used, "  #%02d  0x%016X\r\n", i, addr)
		}
	}
}

diag_write_crash_artifacts :: proc(
	reason: string,
	ep: ^windows.EXCEPTION_POINTERS,
	base_dir_override: string,
	base_stem_override: string,
	include_minidump: bool,
	skip_frames: u32,
	is_crash: bool,
) -> Diag_Dump_Result {
	res: Diag_Dump_Result

	dir := base_dir_override
	if len(dir) == 0 {
		dir = string(g_diag.crash_dir[:g_diag.crash_dir_len])
	}
	if len(dir) == 0 {
		dir = "."
	}

	// Ensure directory exists (crash-safe Win32 CreateDirectoryW on leaf)
	wdir: [512]u16
	diag_utf8_to_utf16_buf(dir, wdir[:])
	_ = windows.CreateDirectoryW(cstring16(&wdir[0]), nil)

	stem_buf: [128]u8
	stem := base_stem_override
	if len(stem) == 0 {
		ts_buf: [32]u8
		ts := diag_format_timestamp_file(ts_buf[:])
		stem = fmt.bprintf(stem_buf[:], "plypilot_crash_%s_pid%d", ts, windows.GetCurrentProcessId())
	}

	dmp_str := fmt.bprintf(res.minidump_path[:], "%s\\%s.dmp", dir, stem)
	res.minidump_path_len = len(dmp_str)
	txt_str := fmt.bprintf(res.report_path[:], "%s\\%s.txt", dir, stem)
	res.report_path_len = len(txt_str)

	if include_minidump {
		res.minidump_written = diag_write_minidump_file(dmp_str, ep)
	}

	// Build human-readable crash/diagnostic report in static buffer
	used := 0
	buf := g_diag.crash_report_buf[:]
	ts_buf: [32]u8
	ts := diag_format_timestamp_log(ts_buf[:])
	build_mode := ODIN_DEBUG ? "debug" : "release"

	diag_buf_append(buf, &used, "============================================================\r\n")
	diag_buf_append(buf, &used, "  Ply-Pilot Diagnostic / Crash Report\r\n")
	diag_buf_append(buf, &used, "============================================================\r\n")
	diag_buf_printf(buf, &used, "Timestamp:      %s\r\n", ts)
	diag_buf_printf(buf, &used, "Reason:         %s\r\n", reason)
	diag_buf_printf(buf, &used, "Build:          %s (Windows x64)\r\n", build_mode)
	diag_buf_printf(buf, &used, "Process / TID:  pid=%d, tid=%d\r\n", windows.GetCurrentProcessId(), windows.GetCurrentThreadId())
	if g_diag.initialized {
		uptime_ms := timer_elapsed_ms(Timer{start = g_diag.session_start})
		diag_buf_printf(buf, &used, "Uptime:         %.1f ms\r\n", uptime_ms)
	}
	if g_diag.last_command_len > 0 {
		diag_buf_printf(buf, &used, "Last Command:   %s\r\n", string(g_diag.last_command[:g_diag.last_command_len]))
	}
	if g_diag.active_project_len > 0 {
		diag_buf_printf(buf, &used, "Active Project: %s\r\n", string(g_diag.active_project[:g_diag.active_project_len]))
	}
	if g_diag.log_path_len > 0 {
		diag_buf_printf(buf, &used, "Session Log:    %s\r\n", string(g_diag.log_path[:g_diag.log_path_len]))
	}
	if include_minidump {
		diag_buf_printf(buf, &used, "Minidump:       %s (%s)\r\n", dmp_str, res.minidump_written ? "written" : "failed")
	}

	if ep != nil && ep.ExceptionRecord != nil {
		er := ep.ExceptionRecord
		diag_buf_append(buf, &used, "\r\n--- Exception ---\r\n")
		diag_buf_printf(
			buf, &used,
			"Code:           0x%08X (%s)\r\n",
			er.ExceptionCode, diag_exception_code_name(er.ExceptionCode),
		)
		diag_buf_printf(buf, &used, "Address:        0x%016X\r\n", uintptr(er.ExceptionAddress))
		diag_buf_printf(buf, &used, "Flags:          0x%08X\r\n", er.ExceptionFlags)
		if er.ExceptionCode == 0xC0000005 && er.NumberParameters >= 2 {
			op := "read"
			kind := uintptr(er.ExceptionInformation[0])
			if kind == 1 {
				op = "write"
			} else if kind == 8 {
				op = "DEP execute"
			}
			diag_buf_printf(buf, &used, "Access Fault:   %s at 0x%016X\r\n", op, uintptr(er.ExceptionInformation[1]))
		}
	}

	if ep != nil && ep.ContextRecord != nil {
		ctx := ep.ContextRecord
		diag_buf_append(buf, &used, "\r\n--- CPU Registers (x64) ---\r\n")
		diag_buf_printf(buf, &used, "RIP=0x%016X  RSP=0x%016X  RBP=0x%016X  EFLAGS=0x%08X\r\n", ctx.Rip, ctx.Rsp, ctx.Rbp, ctx.EFlags)
		diag_buf_printf(buf, &used, "RAX=0x%016X  RBX=0x%016X  RCX=0x%016X  RDX=0x%016X\r\n", ctx.Rax, ctx.Rbx, ctx.Rcx, ctx.Rdx)
		diag_buf_printf(buf, &used, "RSI=0x%016X  RDI=0x%016X  R8 =0x%016X  R9 =0x%016X\r\n", ctx.Rsi, ctx.Rdi, ctx.R8, ctx.R9)
		diag_buf_printf(buf, &used, "R10=0x%016X  R11=0x%016X  R12=0x%016X  R13=0x%016X\r\n", ctx.R10, ctx.R11, ctx.R12, ctx.R13)
		diag_buf_printf(buf, &used, "R14=0x%016X  R15=0x%016X\r\n", ctx.R14, ctx.R15)
	}

	diag_append_stack_trace(buf, &used, skip_frames)

	ring_len := diag_ring_snapshot_unlocked(g_diag.crash_ring_copy[:])
	diag_buf_printf(buf, &used, "\r\n--- Recent Log Tail (%d bytes) ---\r\n", ring_len)
	if ring_len > 0 {
		diag_buf_append(buf, &used, string(g_diag.crash_ring_copy[:ring_len]))
	} else {
		diag_buf_append(buf, &used, "<no log entries>\r\n")
	}

	diag_utf8_to_utf16_buf(txt_str, g_diag.crash_wpath[:])
	rh := windows.CreateFileW(
		cstring16(&g_diag.crash_wpath[0]),
		windows.GENERIC_WRITE,
		windows.FILE_SHARE_READ,
		nil,
		windows.CREATE_ALWAYS,
		windows.FILE_ATTRIBUTE_NORMAL,
		nil,
	)
	if rh != windows.INVALID_HANDLE_VALUE {
		res.ok = diag_write_handle_all(rh, buf[:used])
		windows.FlushFileBuffers(rh)
		windows.CloseHandle(rh)
	}

	// Best-effort flush of active session log file
	if g_diag.log_file != windows.INVALID_HANDLE_VALUE && g_diag.log_file != nil {
		note_buf: [512]u8
		tag := is_crash ? "FATAL" : "INFO"
		kind := is_crash ? "Crash dump" : "Diagnostic dump"
		note_line := fmt.bprintf(
			note_buf[:],
			"[%s] [%s] [T:%d] %s written: report=%s minidump=%s\r\n",
			ts, tag, windows.GetCurrentThreadId(), kind, txt_str, res.minidump_written ? dmp_str : "<none>",
		)
		diag_ring_write_locked(transmute([]u8)note_line)
		diag_ring_flush_locked(true)
	}

	return res
}

// --- Windows Top-Level Unhandled Exception Filter ---

diag_unhandled_exception_filter :: proc "system" (ep: ^windows.EXCEPTION_POINTERS) -> windows.LONG {
	context = runtime.default_context()
	_, swapped := intrinsics.atomic_compare_exchange_strong(&g_diag.crash_in_progress, 0, 1)
	if !swapped {
		return windows.EXCEPTION_CONTINUE_SEARCH
	}

	_ = diag_write_crash_artifacts("Unhandled Windows Exception", ep, "", "", true, 2, true)

	if g_diag.prev_exception_filter != nil {
		return g_diag.prev_exception_filter(ep)
	}
	return windows.EXCEPTION_CONTINUE_SEARCH
}

// --- Odin Assertion / Panic Hook ---

diag_assertion_failure_proc :: proc(prefix, message: string, loc: runtime.Source_Code_Location) -> ! {
	_, swapped := intrinsics.atomic_compare_exchange_strong(&g_diag.crash_in_progress, 0, 1)
	if swapped {
		reason_buf: [512]u8
		reason := fmt.bprintf(reason_buf[:], "%s at %s(%d:%d) %s: %s", prefix, loc.file_path, loc.line, loc.column, loc.procedure, message)
		_ = diag_write_crash_artifacts(reason, nil, "", "", true, 2, true)
	}
	runtime.default_assertion_failure_proc(prefix, message, loc)
}

// --- Non-Crashing On-Demand Diagnostic Dump ---

diag_write_manual_dump :: proc(out_path: string, include_minidump: bool) -> Diag_Dump_Result {
	sync.atomic_mutex_lock(&g_diag.lock)
	defer sync.atomic_mutex_unlock(&g_diag.lock)

	dir := ""
	stem := ""
	stem_buf: [128]u8
	if len(out_path) > 0 {
		dir = filepath.dir(out_path)
		if len(dir) > 0 {
			_ = os.make_directory_all(dir)
		}
		base := filepath.base(out_path)
		ext := filepath.ext(base)
		if len(ext) > 0 && len(ext) < len(base) {
			stem = base[:len(base) - len(ext)]
		} else {
			stem = base
		}
	} else {
		dir = string(g_diag.crash_dir[:g_diag.crash_dir_len])
		if len(dir) > 0 {
			_ = os.make_directory_all(dir)
		}
		ts_buf: [32]u8
		ts := diag_format_timestamp_file(ts_buf[:])
		stem = fmt.bprintf(stem_buf[:], "plypilot_diag_%s_pid%d", ts, windows.GetCurrentProcessId())
	}

	return diag_write_crash_artifacts("Manual Diagnostic Dump", nil, dir, stem, include_minidump, 2, false)
}
