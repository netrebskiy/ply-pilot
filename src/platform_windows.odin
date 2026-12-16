#+build windows
package main

import "base:runtime"
import "core:mem"
import "core:sys/windows"
import "core:time"
import "core:testing"

WM_APP_WAKE :: windows.WM_APP + 1
MODAL_RESIZE_TIMER_ID :: windows.UINT_PTR(1)

HTCLIENT      :: windows.LRESULT(1)
HTCAPTION     :: windows.LRESULT(2)
HTLEFT        :: windows.LRESULT(10)
HTRIGHT       :: windows.LRESULT(11)
HTTOP         :: windows.LRESULT(12)
HTTOPLEFT     :: windows.LRESULT(13)
HTTOPRIGHT    :: windows.LRESULT(14)
HTBOTTOM      :: windows.LRESULT(15)
HTBOTTOMLEFT  :: windows.LRESULT(16)
HTBOTTOMRIGHT :: windows.LRESULT(17)

Win32_Platform :: struct {
	hwnd:            windows.HWND,
	width:           u32,
	height:          u32,
	running:         bool,
	needs_redraw:    bool,
	high_surrogate:  rune,
	in_size_move:    bool,

	mouse_pos:       Vec2,
	prev_mouse:      Vec2,
	wrap_capture:    bool,
	mouse_wheel:     f32,
	mouse_left:      bool,
	mouse_left_dn:   bool,
	mouse_left_up:   bool,
	mouse_left_dbl:  bool,
	mouse_right:     bool,
	mouse_right_dn:  bool,
	mouse_right_up:  bool,
	mouse_middle:    bool,
	mouse_middle_dn: bool,
	mouse_middle_up: bool,

	keys:            [UI_MAX_KEY_EVENTS]UI_Key_Event,
	key_count:       int,
	focus_lost:      bool,

	cur_arrow:       windows.HCURSOR,
	cur_size_we:     windows.HCURSOR,
	cur_size_ns:     windows.HCURSOR,
	cur_hand:        windows.HCURSOR,
	cur_ibeam:       windows.HCURSOR,

	app:             ^App_State,
	last_tick:       time.Tick,
}

g_win32_platform: ^Win32_Platform = nil

platform_wake_window :: proc(ctx: rawptr) {
	hwnd := windows.HWND(ctx)
	if hwnd != nil {
		windows.PostMessageW(hwnd, WM_APP_WAKE, 0, 0)
	}
}

platform_dialog_file :: proc(ctx: rawptr, is_save: bool, default_path: string, allocator := context.temp_allocator, ext := "plyp") -> (path: string, ok: bool) {
	hwnd := windows.HWND(ctx)
	filter := "Ply-Pilot Project (*.plyp)\x00*.plyp\x00All Files (*.*)\x00*.*\x00\x00"
	caption := is_save ? "Save Ply-Pilot Project" : "Open Ply-Pilot Project"
	if ext == "svg" {
		filter = "SVG (*.svg)\x00*.svg\x00\x00"
		caption = is_save ? "Export SVG" : "Import SVG artwork"
	} else if ext == "dxf" {
		filter = "DXF (*.dxf)\x00*.dxf\x00\x00"
		caption = is_save ? "Export DXF" : "Import DXF artwork"
	}
	wfilter := windows.utf8_to_utf16(filter, context.temp_allocator)
	file_buf: [512]u16
	if len(default_path) > 0 {
		wdef := windows.utf8_to_utf16(default_path, context.temp_allocator)
		n := min(len(wdef), len(file_buf) - 1)
		if n > 0 {
			mem.copy(&file_buf[0], raw_data(wdef), n * size_of(u16))
		}
		file_buf[n] = 0
	}

	def_ext := windows.utf8_to_wstring(ext, context.temp_allocator)
	title := windows.utf8_to_wstring(caption, context.temp_allocator)
	ofn := windows.OPENFILENAMEW{
		lStructSize = size_of(windows.OPENFILENAMEW),
		hwndOwner   = hwnd,
		lpstrFilter = cstring16(&wfilter[0]),
		lpstrFile   = &file_buf[0],
		nMaxFile    = u32(len(file_buf)),
		lpstrTitle  = title,
		lpstrDefExt = def_ext,
		Flags       = windows.OFN_EXPLORER | windows.OFN_NOCHANGEDIR | windows.OFN_PATHMUSTEXIST | (is_save ? windows.OFN_OVERWRITEPROMPT : windows.OFN_FILEMUSTEXIST),
	}

	res := is_save ? windows.GetSaveFileNameW(&ofn) : windows.GetOpenFileNameW(&ofn)
	if !res {
		return "", false
	}
	wlen := 0
	for wlen < len(file_buf) && file_buf[wlen] != 0 {
		wlen += 1
	}
	if wlen == 0 {
		return "", false
	}
	out, uerr := windows.utf16_to_utf8(file_buf[:wlen], allocator)
	if uerr != nil {
		return "", false
	}
	return out, true
}

platform_dialog_save_plyp :: proc(ctx: rawptr, default_path: string, allocator := context.temp_allocator) -> (string, bool) {
	return platform_dialog_file(ctx, true, default_path, allocator)
}

platform_dialog_open_plyp :: proc(ctx: rawptr, default_path: string, allocator := context.temp_allocator) -> (string, bool) {
	return platform_dialog_file(ctx, false, default_path, allocator)
}

platform_clipboard_set :: proc(text: string) -> bool {
	if g_win32_platform == nil || !windows.OpenClipboard(g_win32_platform.hwnd) { return false }
	defer windows.CloseClipboard()
	w := windows.utf8_to_utf16(text, context.temp_allocator)
	nbytes := windows.SIZE_T((len(w) + 1) * size_of(u16))
	hmem := windows.GlobalAlloc(0x0002, nbytes) // GMEM_MOVEABLE
	if hmem == nil { return false }
	dst := windows.GlobalLock(windows.HGLOBAL(hmem))
	if dst == nil {
		windows.GlobalFree(hmem)
		return false
	}
	if len(w) > 0 {
		mem.copy(dst, raw_data(w), len(w) * size_of(u16))
	}
	(cast([^]u16)dst)[len(w)] = 0
	windows.GlobalUnlock(windows.HGLOBAL(hmem))
	if !windows.EmptyClipboard() || windows.SetClipboardData(windows.CF_UNICODETEXT, windows.HANDLE(hmem)) == nil {
		windows.GlobalFree(hmem)
		return false
	}
	return true
}

platform_clipboard_get :: proc(allocator := context.temp_allocator) -> string {
	if !windows.IsClipboardFormatAvailable(windows.CF_UNICODETEXT) { return "" }
	if !windows.OpenClipboard(nil) { return "" }
	defer windows.CloseClipboard()
	h := windows.GetClipboardData(windows.CF_UNICODETEXT)
	if h == nil { return "" }
	p := windows.GlobalLock(windows.HGLOBAL(h))
	if p == nil { return "" }
	defer windows.GlobalUnlock(windows.HGLOBAL(h))
	wptr := cast([^]u16)p
	wlen := 0
	for wlen < 4096 && wptr[wlen] != 0 {
		wlen += 1
	}
	if wlen == 0 { return "" }
	s, err := windows.utf16_to_utf8(wptr[:wlen], allocator)
	if err != nil { return "" }
	return s
}

win32_lparam_xy :: proc "contextless" (lp: windows.LPARAM) -> (x: f32, y: f32) {
	sx := i16(u16(uintptr(lp) & 0xffff))
	sy := i16(u16((uintptr(lp) >> 16) & 0xffff))
	return f32(sx), f32(sy)
}

win32_modifiers :: proc() -> (ctrl, shift, alt: bool) {
	ctrl = (u16(windows.GetKeyState(windows.VK_CONTROL)) & 0x8000) != 0
	shift = (u16(windows.GetKeyState(windows.VK_SHIFT)) & 0x8000) != 0
	alt = (u16(windows.GetKeyState(windows.VK_MENU)) & 0x8000) != 0
	return ctrl, shift, alt
}

win32_push_key :: proc(win: ^Win32_Platform, ev: UI_Key_Event) {
	if win.key_count < UI_MAX_KEY_EVENTS {
		win.keys[win.key_count] = ev
		win.key_count += 1
	}
}

win32_apply_cursor :: proc(win: ^Win32_Platform) {
	if win == nil || win.app == nil {
		return
	}
	c := win.cur_arrow
	switch win.app.ui.cursor_kind {
	case .Arrow:
		c = win.cur_arrow
	case .Size_WE:
		c = win.cur_size_we
	case .Size_NS:
		c = win.cur_size_ns
	case .Hand:
		c = win.cur_hand
	case .IBeam:
		c = win.cur_ibeam
	}
	if c != nil {
		windows.SetCursor(c)
	}
}

win32_wndproc :: proc "system" (
	hwnd: windows.HWND,
	msg: windows.UINT,
	wparam: windows.WPARAM,
	lparam: windows.LPARAM,
) -> windows.LRESULT {
	context = runtime.default_context()
	win := g_win32_platform
	if win == nil {
		return windows.DefWindowProcW(hwnd, msg, wparam, lparam)
	}

	switch msg {
	case windows.WM_NCCALCSIZE:
		// Keep WS_OVERLAPPEDWINDOW (managed by komorebi) while removing the native title bar
		if wparam != 0 {
			params := cast(^windows.NCCALCSIZE_PARAMS)uintptr(lparam)
			if windows.IsZoomed(hwnd) {
				mon := windows.MonitorFromWindow(hwnd, .MONITOR_DEFAULTTONEAREST)
				mi := windows.MONITORINFO{cbSize = size_of(windows.MONITORINFO)}
				if mon != nil && windows.GetMonitorInfoW(mon, &mi) {
					params.rgrc[0] = mi.rcWork
				}
			}
			return 0
		}
		return 0

	case windows.WM_NCHITTEST:
		sx, sy := win32_lparam_xy(lparam)
		pt := windows.POINT{x = i32(sx), y = i32(sy)}
		windows.ScreenToClient(hwnd, &pt)
		cx := f32(pt.x)
		cy := f32(pt.y)
		w := f32(win.width)
		h := f32(win.height)

		if !windows.IsZoomed(hwnd) {
			border :: f32(6.0)
			on_l := cx < border
			on_r := cx >= w - border
			on_t := cy < border
			on_b := cy >= h - border
			if on_t && on_l { return HTTOPLEFT }
			if on_t && on_r { return HTTOPRIGHT }
			if on_b && on_l { return HTBOTTOMLEFT }
			if on_b && on_r { return HTBOTTOMRIGHT }
			if on_l { return HTLEFT }
			if on_r { return HTRIGHT }
			if on_t { return HTTOP }
			if on_b { return HTBOTTOM }
		}

		// Custom top bar drag caption (anywhere inside titlebar_h that is not an interactive control)
		if win.app != nil && cy >= 0 && cy < win.app.ui.titlebar_h {
			p2 := Vec2{cx, cy}
			over_ctrl := false
			for i in 0 ..< win.app.ui.titlebar_hit_count {
				if rect_contains(win.app.ui.titlebar_hit_rects[i], p2) {
					over_ctrl = true
					break
				}
			}
			if !over_ctrl {
				return HTCAPTION
			}
		}
		return HTCLIENT

	case windows.WM_CLOSE:
		win.running = false
		windows.DestroyWindow(hwnd)
		return 0

	case windows.WM_DESTROY:
		win.running = false
		windows.PostQuitMessage(0)
		return 0

	case windows.WM_SIZE:
		w := u32(uintptr(lparam) & 0xffff)
		h := u32((uintptr(lparam) >> 16) & 0xffff)
		if w > 0 && h > 0 {
			win.width = w
			win.height = h
			if win.app != nil {
				win.app.ui.window_maximized = bool(windows.IsZoomed(hwnd))
				if win.app.renderer.initialized {
					render_resize(&win.app.renderer, w, h)
				}
			}
			win.needs_redraw = true
		}
		return 0

	case windows.WM_ENTERSIZEMOVE:
		win.in_size_move = true
		windows.SetTimer(hwnd, MODAL_RESIZE_TIMER_ID, 16, nil)
		return 0

	case windows.WM_EXITSIZEMOVE:
		win.in_size_move = false
		windows.KillTimer(hwnd, MODAL_RESIZE_TIMER_ID)
		win.needs_redraw = true
		return 0

	case windows.WM_TIMER:
		if windows.UINT_PTR(wparam) == MODAL_RESIZE_TIMER_ID && win.app != nil {
			win32_pump_frame(win)
		}
		return 0

	case WM_APP_WAKE:
		win.needs_redraw = true
		return 0

	case windows.WM_SETCURSOR:
		if (uintptr(lparam) & 0xffff) == 1 { // HTCLIENT
			win32_apply_cursor(win)
			return 1
		}

	case windows.WM_MOUSEMOVE:
		mx, my := win32_lparam_xy(lparam)
		win.mouse_pos = {mx, my}
		win.needs_redraw = true
		return 0

	case windows.WM_LBUTTONDOWN:
		mx, my := win32_lparam_xy(lparam)
		win.mouse_pos = {mx, my}
		win.mouse_left = true
		win.mouse_left_dn = true
		windows.SetCapture(hwnd)
		win.needs_redraw = true
		return 0

	case windows.WM_LBUTTONDBLCLK:
		mx, my := win32_lparam_xy(lparam)
		win.mouse_pos = {mx, my}
		win.mouse_left_dbl = true
		win.needs_redraw = true
		return 0

	case windows.WM_LBUTTONUP:
		mx, my := win32_lparam_xy(lparam)
		win.mouse_pos = {mx, my}
		win.mouse_left = false
		win.mouse_left_up = true
		windows.ReleaseCapture()
		win.needs_redraw = true
		return 0

	case windows.WM_RBUTTONDOWN:
		mx, my := win32_lparam_xy(lparam)
		win.mouse_pos = {mx, my}
		win.mouse_right = true
		win.mouse_right_dn = true
		windows.SetCapture(hwnd)
		win.needs_redraw = true
		return 0

	case windows.WM_RBUTTONUP:
		mx, my := win32_lparam_xy(lparam)
		win.mouse_pos = {mx, my}
		win.mouse_right = false
		win.mouse_right_up = true
		windows.ReleaseCapture()
		win.needs_redraw = true
		return 0

	case windows.WM_MBUTTONDOWN:
		mx, my := win32_lparam_xy(lparam)
		win.mouse_pos = {mx, my}
		win.mouse_middle = true
		win.mouse_middle_dn = true
		windows.SetCapture(hwnd)
		win.needs_redraw = true
		return 0

	case windows.WM_MBUTTONUP:
		mx, my := win32_lparam_xy(lparam)
		win.mouse_pos = {mx, my}
		win.mouse_middle = false
		win.mouse_middle_up = true
		windows.ReleaseCapture()
		win.needs_redraw = true
		return 0

	case windows.WM_MOUSEWHEEL:
		delta := i16(u16((uintptr(wparam) >> 16) & 0xffff))
		win.mouse_wheel += f32(delta) / 120.0
		win.needs_redraw = true
		return 0

	case windows.WM_KILLFOCUS:
		win.focus_lost = true
		win.needs_redraw = true
		return 0

	case windows.WM_KEYDOWN, windows.WM_SYSKEYDOWN:
		vk := u32(wparam)
		ctrl, shift, alt := win32_modifiers()
		// Let Alt+F4 close normally via DefWindowProcW
		if msg == windows.WM_SYSKEYDOWN && vk == windows.VK_F4 && alt {
			return windows.DefWindowProcW(hwnd, msg, wparam, lparam)
		}
		is_repeat := (uintptr(lparam) & (1 << 30)) != 0
		is_modifier := vk == windows.VK_SHIFT || vk == windows.VK_CONTROL || vk == windows.VK_MENU
		if !(is_repeat && (is_modifier || vk == 'F' || (vk == 'Z' && !ctrl))) {
			win32_push_key(win, UI_Key_Event{
				vk    = vk,
				repeated = is_repeat,
				ctrl  = ctrl,
				shift = shift,
				alt   = alt,
			})
			win.needs_redraw = true
		}
		return 0

	case windows.WM_KEYUP, windows.WM_SYSKEYUP:
		vk := u32(wparam)
		if vk == 'Z' { win.needs_redraw = true }
		if vk == windows.VK_CONTROL || vk == windows.VK_SHIFT || vk == windows.VK_MENU || vk == 'W' || vk == 'A' || vk == 'E' || vk == 'R' || vk == 'G' || vk == 'S' {
			win.needs_redraw = true
		}
		// Swallow Alt key-up so Windows does not activate the invisible system menu focus trap
		if msg == windows.WM_SYSKEYUP && vk == windows.VK_MENU {
			return 0
		}
		return windows.DefWindowProcW(hwnd, msg, wparam, lparam)

	case windows.WM_CHAR:
		ch := rune(wparam)
		if ch >= 0xd800 && ch <= 0xdbff {
			win.high_surrogate = ch
			return 0
		}
		high := win.high_surrogate
		win.high_surrogate = 0
		if ch >= 0xdc00 && ch <= 0xdfff {
			if high == 0 { return 0 }
			ch = 0x10000 + ((high-0xd800) << 10) + ch-0xdc00
		}
		if ch >= 32 && ch != 127 {
			ctrl, shift, alt := win32_modifiers()
			if ch >= 128 || (!ctrl && !alt) {
				win32_push_key(win, UI_Key_Event{
					char_rune = ch,
					ctrl      = ctrl,
					shift     = shift,
					alt       = alt,
				})
				win.needs_redraw = true
			}
		}
		return 0

	case windows.WM_PAINT:
		ps: windows.PAINTSTRUCT
		windows.BeginPaint(hwnd, &ps)
		windows.EndPaint(hwnd, &ps)
		win.needs_redraw = true
		return 0
	}

	return windows.DefWindowProcW(hwnd, msg, wparam, lparam)
}

arrange_wrap_axis :: proc(p, lo, hi: f32) -> f32 {
	if hi - lo < 6 { return p }
	if p <= lo { return hi - 3 }
	if p >= hi - 1 { return lo + 2 }
	return p
}

@(test)
test_arrange_wrap :: proc(t: ^testing.T) {
	for p in ([4]f32{90, 100, 499, 510}) {
		q := arrange_wrap_axis(p, 100, 500)
		testing.expect(t, q == (p <= 100 ? f32(497) : f32(102)))
		testing.expect(t, arrange_wrap_axis(q, 100, 500) == q)
	}
	testing.expect(t, arrange_wrap_axis(250, 100, 500) == 250)
	testing.expect(t, arrange_wrap_axis(100, 100, 102) == 100)
}

win32_arrange_move :: proc(win: ^Win32_Platform) -> bool {
	app := win.app
	return app.vec_transform_active && app.vec_transform_mode == .Move &&
	       !app.vec_transform_ephemeral && !app.draw.dragging && app.vec_snap.stage == .Off &&
	       app.ui.has_vector_rect && !win.in_size_move && !win.focus_lost &&
	       windows.GetFocus() == win.hwnd
}

win32_wrap_arrange :: proc(win: ^Win32_Platform) {
	app := win.app
	r := app.ui.vector_rect
	p := win.mouse_pos
	q := Vec2{arrange_wrap_axis(p.x, r.x0, r.x1), arrange_wrap_axis(p.y, r.y0, r.y1)}
	if p == q { return }
	pt := windows.POINT{x = i32(q.x), y = i32(q.y)}
	if !windows.ClientToScreen(win.hwnd, &pt) || !windows.SetCursorPos(pt.x, pt.y) { return }
	// Rebase both absolute and relative motion so the warp contributes no movement.
	app.vec_transform_start_mm += vector_screen_to_mm(&app.vector_space, r, q) - vector_screen_to_mm(&app.vector_space, r, p)
	win.prev_mouse += q - p
	win.mouse_pos = q
}

win32_pump_frame :: proc(win: ^Win32_Platform) {
	now := time.tick_now()
	dt := f32(time.duration_seconds(time.tick_diff(win.last_tick, now)))
	win.last_tick = now
	dt = clamp_f32(dt, 0.0005, 0.05)

	ctrl, shift, alt := win32_modifiers()
	if win32_arrange_move(win) && !alt && !win.mouse_middle && win.mouse_pos != win.prev_mouse {
		win32_wrap_arrange(win)
	}
	input := UI_Input{
		mouse_pos       = win.mouse_pos,
		mouse_delta     = win.mouse_pos - win.prev_mouse,
		mouse_wheel     = win.mouse_wheel,
		mouse_left      = win.mouse_left,
		mouse_left_dn   = win.mouse_left_dn,
		mouse_left_up   = win.mouse_left_up,
		mouse_left_dbl  = win.mouse_left_dbl,
		mouse_right     = win.mouse_right,
		mouse_right_dn  = win.mouse_right_dn,
		mouse_right_up  = win.mouse_right_up,
		mouse_middle    = win.mouse_middle,
		mouse_middle_dn = win.mouse_middle_dn,
		mouse_middle_up = win.mouse_middle_up,
		ctrl            = ctrl,
		shift           = shift,
		alt             = alt,
		w_held          = (u16(windows.GetKeyState('W')) & 0x8000) != 0,
		z_held          = (u16(windows.GetKeyState('Z')) & 0x8000) != 0,
		focus_lost      = win.focus_lost,
		a_held          = (u16(windows.GetKeyState('A')) & 0x8000) != 0,
		e_held          = (u16(windows.GetKeyState('E')) & 0x8000) != 0,
		g_held          = (u16(windows.GetKeyState('G')) & 0x8000) != 0,
		s_held          = (u16(windows.GetKeyState('S')) & 0x8000) != 0,
		r_held          = (u16(windows.GetKeyState('R')) & 0x8000) != 0,
		keys            = win.keys,
		key_count       = win.key_count,
		viewport_w      = f32(win.width),
		viewport_h      = f32(win.height),
		dt              = dt,
	}

	win.prev_mouse = win.mouse_pos
	win.mouse_wheel = 0
	win.mouse_left_dn = false
	win.mouse_left_up = false
	win.mouse_left_dbl = false
	win.mouse_right_dn = false
	win.mouse_right_up = false
	win.mouse_middle_dn = false
	win.mouse_middle_up = false
	win.key_count = 0
	win.focus_lost = false
	win.needs_redraw = false

	app_gui_frame(win.app, input)

	// Capture fast crossings even when the panel touches the window border.
	if win32_arrange_move(win) {
		if windows.GetCapture() == nil {
			windows.SetCapture(win.hwnd)
			win.wrap_capture = windows.GetCapture() == win.hwnd
		}
	} else if win.wrap_capture {
		if !win.mouse_left && !win.mouse_right && !win.mouse_middle && windows.GetCapture() == win.hwnd {
			windows.ReleaseCapture()
		}
		win.wrap_capture = false
	}

	// Handle custom titlebar window control actions
	switch win.app.ui.window_action {
	case .None:
	case .Minimize:
		windows.ShowWindow(win.hwnd, windows.SW_MINIMIZE)
	case .Toggle_Maximize:
		if windows.IsZoomed(win.hwnd) {
			windows.ShowWindow(win.hwnd, windows.SW_RESTORE)
		} else {
			windows.ShowWindow(win.hwnd, windows.SW_MAXIMIZE)
		}
	case .Close:
		windows.PostMessageW(win.hwnd, windows.WM_CLOSE, 0, 0)
	}

	win32_apply_cursor(win)
	free_all(context.temp_allocator)
}

run_gui_app :: proc(port: u16, initial_project_path := "") -> int {
	windows.SetProcessDpiAwarenessContext(windows.DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2)

	hinst := windows.HINSTANCE(windows.GetModuleHandleW(nil))
	class_name := windows.utf8_to_wstring("PlyPilotWindowClass", context.temp_allocator)
	title := windows.utf8_to_wstring("Ply-Pilot", context.temp_allocator)

	cur_arrow := windows.LoadCursorW(nil, transmute(windows.LPCWSTR)uintptr(32512)) // IDC_ARROW
	app_icon := windows.LoadIconW(hinst, transmute(windows.LPCWSTR)uintptr(1))
	wc := windows.WNDCLASSEXW{
		cbSize        = size_of(windows.WNDCLASSEXW),
		style         = windows.CS_HREDRAW | windows.CS_VREDRAW | windows.CS_DBLCLKS,
		lpfnWndProc   = win32_wndproc,
		hInstance     = hinst,
		hIcon         = app_icon,
		hIconSm       = app_icon,
		hCursor       = cur_arrow,
		lpszClassName = class_name,
	}
	if windows.RegisterClassExW(&wc) == 0 {
		log_msg(.Error, "RegisterClassExW failed")
		return 1
	}

	win := Win32_Platform{
		width        = 1440,
		height       = 880,
		running      = true,
		needs_redraw = true,
		cur_arrow    = cur_arrow,
		cur_size_we  = windows.LoadCursorW(nil, transmute(windows.LPCWSTR)uintptr(32644)),
		cur_size_ns  = windows.LoadCursorW(nil, transmute(windows.LPCWSTR)uintptr(32645)),
		cur_hand     = windows.LoadCursorW(nil, transmute(windows.LPCWSTR)uintptr(32649)),
		cur_ibeam    = windows.LoadCursorW(nil, transmute(windows.LPCWSTR)uintptr(32513)),
		last_tick    = time.tick_now(),
	}
	g_win32_platform = &win
	defer g_win32_platform = nil

	// Standard WS_OVERLAPPEDWINDOW + WS_EX_APPWINDOW so tiling WMs (komorebi) manage this window,
	// paired with WM_NCCALCSIZE returning 0 for our custom borderless top bar.
	win_style := windows.WS_OVERLAPPEDWINDOW
	hwnd := windows.CreateWindowExW(
		windows.WS_EX_APPWINDOW,
		class_name,
		title,
		win_style,
		windows.CW_USEDEFAULT,
		windows.CW_USEDEFAULT,
		i32(win.width),
		i32(win.height),
		nil,
		nil,
		hinst,
		nil,
	)
	if hwnd == nil {
		log_msg(.Error, "CreateWindowExW failed")
		return 1
	}
	win.hwnd = hwnd
	// Force WM_NCCALCSIZE before showing so the native title bar never flashes
	windows.SetWindowPos(hwnd, nil, 0, 0, 0, 0, windows.SWP_FRAMECHANGED | windows.SWP_NOMOVE | windows.SWP_NOSIZE | windows.SWP_NOZORDER | windows.SWP_NOACTIVATE)
	windows.ShowWindow(hwnd, windows.SW_SHOW)

	cr: windows.RECT
	windows.GetClientRect(hwnd, &cr)
	win.width = u32(max(i32(1), cr.right - cr.left))
	win.height = u32(max(i32(1), cr.bottom - cr.top))

	app: App_State
	if !app_init(&app, false, port, platform_wake_window, rawptr(hwnd)) {
		log_msg(.Error, "Failed to initialize App_State")
		return 1
	}
	defer app_destroy(&app)
	app.dialog_ctx = rawptr(hwnd)
	app.save_dialog_fn = platform_dialog_save_plyp
	app.open_dialog_fn = platform_dialog_open_plyp
	app.ui.window_maximized = bool(windows.IsZoomed(hwnd))

	if !render_init_windowed(&app.renderer, hwnd, win.width, win.height, &app.ui.font) {
		log_msg(.Error, "Failed to initialize D3D11 windowed renderer")
		return 1
	}

	win.app = &app

	// Present Frame 1 immediately (empty panes), then load CLI project or latest valid project
	win32_pump_frame(&win)
	if len(initial_project_path) > 0 {
		app_push_command(&app, Cmd_Load_Project{path = initial_project_path})
	} else {
		_ = app_dispatch_async_load(&app, .Project, "")
	}

	// Idle-friendly main loop: 0.0% idle CPU via WaitMessage()
	msg: windows.MSG
	for win.running {
		active := app_is_loading(&app) || app.flat_job.snap != nil
		has_pending_ingest := ingest_server_has_pending(&app.server)
		has_async_ready := app_has_completed_async_load(&app) || app_has_completed_async_save(&app)
		should_sleep := !app.ui.animating && !app.needs_redraw && !active && !win.needs_redraw && !has_pending_ingest && !has_async_ready && len(app.cmd_queue) == 0

		if should_sleep {
			if windows.WaitMessage() == false {
				break
			}
		}

		for windows.PeekMessageW(&msg, nil, 0, 0, windows.PM_REMOVE) {
			if msg.message == windows.WM_QUIT {
				win.running = false
				break
			}
			windows.TranslateMessage(&msg)
			windows.DispatchMessageW(&msg)
		}

		if !win.running {
			break
		}

		win32_pump_frame(&win)
	}

	return 0
}
