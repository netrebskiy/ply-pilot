#+build windows
package main

import "base:intrinsics"
import "base:runtime"
import "core:thread"
import "core:mem"
import "core:math"
import "core:mem/virtual"
import "core:sys/windows"
import "core:time"
import "core:testing"
import stbi "vendor:stb/image"
import "core:c"

WM_APP_WAKE :: windows.WM_APP + 1
MODAL_RESIZE_TIMER_ID :: windows.UINT_PTR(1)
TOUCH_SCROLL_TIMER :: windows.UINT_PTR(2)
NOTICE_TIMER :: windows.UINT_PTR(5)

foreign import touch_user32 "system:user32.lib"
foreign touch_user32 {
	GetPointerType :: proc "system" (id: u32, kind: ^u32) -> windows.BOOL ---
	GetMessageTime :: proc "system" () -> u32 ---
	GetCurrentInputMessageSource :: proc "system" (source: ^[2]u32) -> windows.BOOL ---
}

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
	recovery_failed: bool,
	minimized: bool,
	last_recovery: Timer,
	recovered: bool,
	high_surrogate:  rune,
	in_size_move:    bool,

	mouse_pos:       Vec2,
	prev_mouse:      Vec2,
	wrap_capture:    bool,
	mouse_wheel:     f32,
	pad:             Win32_Trackpad,
	raw_pad:         Raw_Pad,
	touch_scroll:    Vec2,
	touch_pan:       Vec2,
	touch_zoom:      f32,
	raw_time:        u32,
	raw_delta:       i32,
	touch_end:       bool,
	mouse_left:      bool,
	mouse_left_dn:   bool,
	mouse_left_origin: Vec2,
	mouse_left_up:   bool,
	mouse_left_dbl:  bool,
	mouse_right:     bool,
	mouse_right_origin: Vec2,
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
	cur_size_nwse,cur_size_nesw: windows.HCURSOR,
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
	if ext == "lbrn2" {
		filter = "LightBurn (*.lbrn2)\x00*.lbrn2\x00\x00"
		caption = "Export LightBurn"
	} else if ext == "svg" {
		filter = "SVG (*.svg)\x00*.svg\x00\x00"
		caption = is_save ? "Export SVG" : "Import SVG artwork"
	} else if ext == "dxf" {
		filter = "DXF (*.dxf)\x00*.dxf\x00\x00"
		caption = is_save ? "Export DXF" : "Import DXF artwork"
	} else if ext == "png" {
		filter = "PNG (*.png)\x00*.png\x00\x00"
		caption = "Export instruction page"
	} else if ext == "pdf" {
		filter = "PDF (*.pdf)\x00*.pdf\x00\x00"
		caption = "Export assembly instructions"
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

win32_transform_held :: proc(win: ^Win32_Platform,vk,scan: u32) -> bool {
	code := vk
	if win.app != nil && win.app.studio == .Instructions { code = windows.MapVirtualKeyW(scan,1) }
	return (u16(windows.GetKeyState(i32(code))) & 0x8000) != 0
}

win32_modifiers :: proc() -> (ctrl, shift, alt: bool) {
	ctrl = (u16(windows.GetKeyState(windows.VK_CONTROL)) & 0x8000) != 0
	shift = (u16(windows.GetKeyState(windows.VK_SHIFT)) & 0x8000) != 0
	alt = (u16(windows.GetKeyState(windows.VK_MENU)) & 0x8000) != 0
	return ctrl, shift, alt
}

// Raw mouse reports can arrive late. Route ambiguous wheels as mouse input
// unless the user opted into gestures for a wheel-only touchpad driver.
win32_touch_scroll :: proc(mode: Scroll_Mode, source: u32) -> bool {
	if mode == .Touchpad { return true }
	if mode == .Mouse { return false }
	return source == 0x10 // IMDT_TOUCHPAD
}

win32_accumulate_touch :: proc(win: ^Win32_Platform, horizontal: bool, delta: f32, flags: windows.WPARAM) {
	// Key-up may arrive before the frame. Capture modifiers per wheel packet.
	// Wheel-only drivers report notches. Approximate a swipe in pixels, Y down.
	d := horizontal ? Vec2{delta,0} : Vec2{0,-delta}
	if flags & windows.MK_CONTROL != 0 { win.touch_zoom += delta }
	else if flags & windows.MK_SHIFT != 0 { win.touch_pan += d*32 }
	else { win.touch_scroll += d*16 }
	win.touch_end = false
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
	case .Size_NWSE:
		c = win.cur_size_nwse
	case .Size_NESW:
		c = win.cur_size_nesw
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

	when DEV_RELOAD {
		if msg==WM_DEV_UPDATE {
			dev_request(win,u32(wparam),u64(lparam))
			return 0
		}
		if (dev.paused || dev.incoming) && msg==windows.WM_CLOSE { return 0 }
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
		if win.app == nil {
			windows.DestroyWindow(hwnd)
		} else {
			win.app.close_state = .Requested
			win.needs_redraw = true
		}
		return 0

	case windows.WM_DESTROY:
		trackpad_destroy(win)
		win.running = false
		windows.PostQuitMessage(0)
		return 0

	case windows.WM_SIZE:
		w := u32(uintptr(lparam) & 0xffff)
		h := u32((uintptr(lparam) >> 16) & 0xffff)
		win.minimized = wparam == windows.SIZE_MINIMIZED || w == 0 || h == 0
		if !win.minimized {
			win.width = w
			win.height = h
			if win.app != nil { win.app.ui.window_maximized = bool(windows.IsZoomed(hwnd)) }
			win.needs_redraw = true
		}
		return 0

	case windows.WM_ENTERSIZEMOVE:
		win.in_size_move = true
		windows.SetTimer(hwnd, MODAL_RESIZE_TIMER_ID, 4, nil)
		return 0

	case windows.WM_EXITSIZEMOVE:
		win.in_size_move = false
		windows.KillTimer(hwnd, MODAL_RESIZE_TIMER_ID)
		win.needs_redraw = true
		return 0

	case windows.WM_TIMER:
		if windows.UINT_PTR(wparam) == NOTICE_TIMER {
			windows.KillTimer(hwnd,NOTICE_TIMER)
			if win.app != nil && win.app.notice == .Visible {
				win.app.notice,win.needs_redraw = .Hidden,true
			}
		}
		if windows.UINT_PTR(wparam) == THREE_FINGER_TIMER { raw_pad_end(win) }
		if windows.UINT_PTR(wparam) == TRACKPAD_TIMER { trackpad_update(win) }
		if windows.UINT_PTR(wparam) == TOUCH_SCROLL_TIMER {
			windows.KillTimer(hwnd,TOUCH_SCROLL_TIMER)
			win.touch_end,win.needs_redraw = true,true
		}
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
		win.mouse_left_origin = win.mouse_pos
		windows.SetCapture(hwnd)
		win.needs_redraw = true
		return 0

	case windows.WM_LBUTTONDBLCLK:
		mx, my := win32_lparam_xy(lparam)
		win.mouse_pos = {mx, my}
		win.mouse_left = true
		windows.SetCapture(hwnd)
		win.mouse_left_dbl = true
		win.mouse_left_origin = win.mouse_pos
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
		win.prev_mouse = win.mouse_pos
		win.mouse_right = true
		win.mouse_right_dn = true
		win.mouse_right_origin = win.mouse_pos
		windows.SetCapture(hwnd)
		win.needs_redraw = true
		return 0

	case windows.WM_RBUTTONUP:
		mx, my := win32_lparam_xy(lparam)
		win.mouse_pos = {mx, my}
		win.mouse_right = false
		win.mouse_right_up = true
		if !win.mouse_left && !win.mouse_middle { windows.ReleaseCapture() }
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

	case 0x0250: // DM_POINTERHITTEST
		id := u32(wparam & 0xffff)
		kind: u32
		if !win.raw_pad.claimed && trackpad_over_view(win) &&
		   GetPointerType(id,&kind) && kind == 5 && trackpad_contact(win,id) {
			return 0
		}
		return windows.DefWindowProcW(hwnd,msg,wparam,lparam)
	case windows.WM_INPUT_DEVICE_CHANGE:
		if win.raw_pad.device == windows.HANDLE(uintptr(lparam)) {
			raw_pad_end(win)
			win.raw_pad = {}
		}
		return 0
	case windows.WM_INPUT:
		win32_raw_input(win,windows.HRAWINPUT(lparam))
		return windows.DefWindowProcW(hwnd,msg,wparam,lparam)
	case windows.WM_MOUSEWHEEL, windows.WM_MOUSEHWHEEL:
		units := i32(i16(u16((uintptr(wparam) >> 16) & 0xffff)))
		delta := f32(units)/120
		horizontal := msg == windows.WM_MOUSEHWHEEL
		raw_mouse := !horizontal && units == win.raw_delta && GetMessageTime()-win.raw_time <= 8
		win.raw_delta = 0
		source: [2]u32
		_ = GetCurrentInputMessageSource(&source)
		if (win.pad.active || win.raw_pad.claimed) && (!raw_mouse || source[0] == 0x10) { return 0 }
		if win.app != nil && win.app.ui.has_design_rect && rect_contains(win.app.ui.design_rect,win.mouse_pos) &&
		   win32_touch_scroll(win.app.scroll_mode,source[0]) {
			win32_accumulate_touch(win,horizontal,delta,wparam)
			windows.SetTimer(hwnd,TOUCH_SCROLL_TIMER,180,nil)
		} else if msg == windows.WM_MOUSEWHEEL { win.mouse_wheel += delta }
		win.needs_redraw = true
		return 0

	case windows.WM_SETFOCUS, windows.WM_DISPLAYCHANGE:
		win.needs_redraw = true
		return 0
	case windows.WM_KILLFOCUS:
		raw_pad_end(win)
		trackpad_end(win)
		win.touch_scroll,win.touch_pan,win.touch_zoom,win.raw_delta = {},{},0,0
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
				scan = u32((uintptr(lparam) >> 16) & 0x1ff),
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
		if vk == 'Z' || win.app != nil && win.app.instr.edit.mode != .None { win.needs_redraw = true }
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
	when DEV_RELOAD { if dev.paused { return } }
	// A driver reset invalidates every GPU cache. Keep the project and CPU font atlas.
	r := &win.app.renderer
	// Collapse resize bursts into the last client size outside the window procedure.
	r.suspended = win.minimized
	if !win.minimized && r.initialized && !r.rebuild_pending {
		if r.occluded { render_present(r,true) }
		if !r.occluded && !r.rebuild_pending && !render_resize(r,win.width,win.height) {
			log_msg(.Error,"Resize failed at %dx%d, device status 0x%x",win.width,win.height,u32(r.device->GetDeviceRemovedReason()))
			r.rebuild_pending = true
		}
	}
	// Try the adapter again after a reset. A second quick failure gets a
	// software cooldown. Retry on an active frame without waking an idle app.
	if r.software && !win.recovered && !r.rebuild_pending {
		// Startup can also fall back when the adapter is temporarily unavailable.
		win.last_recovery,win.recovered = timer_start(),true
	}
	recent := win.recovered && timer_elapsed_ms(win.last_recovery) < 10000
	recovering := r.rebuild_pending && !win.minimized
	recovery_start := timer_start()
	if recovering {
		software := recent && !r.software
		render_destroy(r)
		_ = render_create_device(r,software=software)
	} else if win.recovered && r.software && !recent && !win.minimized && !r.occluded {
		win.last_recovery = timer_start()
		replacement: D3D11_Renderer
		if render_create_device(&replacement,probe=true) {
			render_destroy(r)
			r^ = replacement
			recovering = true
		}
	}
	if recovering {
		win.last_recovery,win.recovered = timer_start(),true
		defer free_all(context.temp_allocator)
		if r.device == nil ||
		   !render_init_windowed(r, win.hwnd, win.width, win.height) ||
		   !render_upload_font_atlas(r, &win.app.ui.font) || !render_init_geometry(r) {
			log_msg(.Error, "Failed to restore D3D11 renderer")
			win.recovery_failed = r.software || r.device == nil
			render_destroy(r)
			r.rebuild_pending = true
			win.needs_redraw = !win.recovery_failed
			return
		}
		win.recovery_failed = false
		win.last_recovery = timer_start()
		log_msg(.Info, "Restored D3D11 renderer (%s) in %.1f ms", r.software ? "WARP" : "hardware",timer_elapsed_ms(recovery_start))
	}
	now := time.tick_now()
	dt := f32(time.duration_seconds(time.tick_diff(win.last_tick, now)))
	win.last_tick = now
	dt = clamp_f32(dt, 0.0005, 0.05)

	ctrl, shift, alt := win32_modifiers()
	if win32_arrange_move(win) && !alt && !win.mouse_middle && !win.mouse_right && !win.mouse_right_up && win.mouse_pos != win.prev_mouse {
		win32_wrap_arrange(win)
	}
	input := UI_Input{
		mouse_pos       = win.mouse_pos,
		mouse_delta     = win.mouse_pos - win.prev_mouse,
		mouse_wheel     = win.mouse_wheel,
		touch_scroll    = win.touch_scroll,
		touch_pan       = win.touch_pan,
		touch_zoom      = win.touch_zoom,
		touch_routed    = true,
		touch_end       = win.touch_end,
		mouse_left      = win.mouse_left,
		mouse_left_dn   = win.mouse_left_dn,
		mouse_left_travel = win.mouse_left_dn || win.mouse_left_dbl ? win.mouse_pos-win.mouse_left_origin : Vec2{},
		mouse_left_up   = win.mouse_left_up,
		mouse_left_dbl  = win.mouse_left_dbl,
		mouse_right     = win.mouse_right,
		mouse_right_dn  = win.mouse_right_dn,
		mouse_right_travel = win.mouse_right_dn ? win.mouse_pos-win.mouse_right_origin : Vec2{},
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
		a_held          = win32_transform_held(win,'A',30),
		e_held          = (u16(windows.GetKeyState('E')) & 0x8000) != 0,
		d_held          = win32_transform_held(win,'D',32),
		g_held          = win32_transform_held(win,'G',34),
		s_held          = win32_transform_held(win,'S',31),
		r_held          = win32_transform_held(win,'R',19),
		keys            = win.keys,
		key_count       = win.key_count,
		viewport_w      = f32(win.width),
		viewport_h      = f32(win.height),
		dt              = dt,
	}

	win.prev_mouse = win.mouse_pos
	win.mouse_wheel = 0
	win.touch_scroll,win.touch_end = {},false
	win.touch_pan,win.touch_zoom = {},0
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

	when #config(IO_PROFILE,false) {
		if startup.benchmark && project_timing.model && !project_timing.orbit {
			input.mouse_pos = rect_center(win.app.ui.design_rect)
			input.mouse_delta = {4,2}
			input.mouse_right,input.mouse_right_dn = true,true
		}
	}
	app_gui_frame(win.app, input)
	// One wake-up to dismiss the notice. No continuous redraw while idle.
	if win.app.notice == .New {
		windows.SetTimer(win.hwnd,NOTICE_TIMER,3000,nil)
		win.app.notice = .Visible
	}
	if r.rebuild_pending && !win.minimized {
		// A failing software device must not spin.
		win.recovery_failed = recovering && r.software
		win.needs_redraw = !win.recovery_failed
	}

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

// Render the blank sheet from the same UI list and glyph atlas. A short
// top-down DIB strip avoids a second full-resolution window surface.
win32_blank_pixel :: #force_inline proc(dst: ^u32, c: u32, alpha: u32) {
	a := (c>>24)*alpha/255
	if a == 0 { return }
	rgb := ((c&255)<<16) | (c&0xff00) | ((c>>16)&255)
	if a == 255 { dst^ = rgb; return }
	a += 1
	rb := ((rgb&0xff00ff)*a + (dst^&0xff00ff)*(256-a))>>8
	g := ((rgb&0xff00)*a + (dst^&0xff00)*(256-a))>>8
	dst^ = (rb&0xff00ff) | (g&0xff00)
}

win32_draw_empty :: proc(app: ^App_State, lines: ^Vector_2D_Draw_List) {
	win := g_win32_platform
	if win == nil || win.app != app { return }
	dc := windows.GetDC(win.hwnd)
	if dc == nil { return }
	defer windows.ReleaseDC(win.hwnd, dc)
	w,h := int(win.width),int(win.height)
	if w <= 0 || h <= 0 { return }
	ui := &app.ui
	font := &ui.font
	dl := &ui.draw_list
	height := max(1,32768/w)
	pixels := make([]u32,w*height,context.temp_allocator)
	info := windows.BITMAPINFO{bmiHeader = {
		biSize = size_of(windows.BITMAPINFOHEADER), biWidth = i32(w), biPlanes = 1, biBitCount = 32,
	}}
	for y0 := 0; y0 < h; y0 += height {
		y1 := min(h,y0+height)
		for &pixel in pixels[:w*(y1-y0)] { pixel = 0x09090a }
		vr := ui.vector_rect
		if ui.has_vector_rect {
			grid := vector_grid(&app.vector_space,vr)
			top,bot := max(y0,int(vr.y0)),min(y1,int(vr.y1))
			left,right := max(0,int(vr.x0)),min(w,int(vr.x1))
			step := grid.z
			gy := grid.y+math.ceil((f32(top)-grid.y-2)/step)*step
			gx := grid.x+math.ceil((f32(left)-grid.x-2)/step)*step
			for py := gy; py < f32(bot)+2; py += step {
				for px := gx; px < f32(right)+2; px += step {
					for y in max(top,int(py)-2)..<min(bot,int(py)+3) {
						for x in max(left,int(px)-2)..<min(right,int(px)+3) {
							dx,dy := f32(x)+0.5-px,f32(y)+0.5-py
							t := clamp((1.65-math.sqrt(dx*dx+dy*dy))/1.1,0,1)
							win32_blank_pixel(&pixels[(y-y0)*w+x],pack_rgba8(60,65,76,190),u32(255*t*t*(3-2*t)))
						}
					}
				}
			}
		}
		for i := 0; i+1 < lines.count; i += 2 {
			a,b := lines.verts[i],lines.verts[i+1]
			x := max(0,int(vr.x0),int(min(a.pos.x,b.pos.x)))
			y := max(y0,int(vr.y0),int(min(a.pos.y,b.pos.y)))
			right := min(w,int(vr.x1),int(max(a.pos.x,b.pos.x))+1)
			bottom := min(y1,int(vr.y1),int(max(a.pos.y,b.pos.y))+1)
			if x >= right || y >= bottom { continue }
			if a.pos.x != b.pos.x && a.pos.y != b.pos.y {
				d := b.pos-a.pos
				steps := int(max(math.abs(d.x),math.abs(d.y),1))
				for j in 0..=steps {
					pt := a.pos+d*(f32(j)/f32(steps))
					px,py := int(pt.x),int(pt.y)
					if px >= x && px < right && py >= y && py < bottom {
						win32_blank_pixel(&pixels[(py-y0)*w+px],a.color,255)
					}
				}
				continue
			}
			for row in y..<bottom {
				for col in x..<right { win32_blank_pixel(&pixels[(row-y0)*w+col],a.color,255) }
			}
		}
		for &q in dl.quads[:dl.count] {
			r,c := q.rect,q.clip_rect
			top := max(y0,int(r[1]),int(c[1]))
			bot := min(y1,int(r[3]),int(c[3]))
			if top >= bot { continue }
			left := max(0,int(r[0]),int(c[0]))
			right := min(w,int(r[2]),int(c[2]))
			if left >= right { continue }
			uv := q.uv_rect
			flags := q.flags_border & 0xffff
			border := int((q.flags_border+8)>>16)
			color := q.color
			opaque := (color>>24) == 255
			bgr := ((color&255)<<16) | (color&0xff00) | ((color>>16)&255)
			for y in top..<bot {
				row := pixels[(y-y0)*w:][:w]
				if flags == 256 {
					for x in left..<right { if x%3!=0 { win32_blank_pixel(&row[x],color,255) } }
					continue
				}
				if flags == 1 {
					ty := int(math.round(uv[1]*f32(font.atlas_h)))+y-int(r[1])
					tx := int(math.round(uv[0]*f32(font.atlas_w)))-int(r[0])
					if ty < 0 || ty >= font.atlas_h { continue }
					for x in left..<right {
						if tx+x < 0 || tx+x >= font.atlas_w { continue }
						win32_blank_pixel(&row[x],color,u32(font.atlas_pixels[ty*font.atlas_w+tx+x]))
					}
					continue
				}
				if flags == 8 {
					cx,cy := int(r[0]+r[2])/2,int(r[1]+r[3])/2
					for x in left..<right {
						dx,dy := x-cx,y-cy
						on := false
						#partial switch UI_Icon(int(uv[0])) {
						case .Chevron_Right: on = abs(dy) <= 3 && dx == 1-abs(dy)
						case .Chevron_Down: on = abs(dx) <= 3 && dy == 1-abs(dx)
						case .Plus: on = dx == 0 && abs(dy) <= 3 || dy == 0 && abs(dx) <= 3
						case .Minus: on = dy == 0 && abs(dx) <= 3
						case .Check: on = abs(dx) <= 3 && dy == 2-abs(dx+1)
						case .Tag: on = abs(dy) <= 3 && (abs(dy)==3 && dx >= -4 && dx <= 1 || dx == -4 || dx == 4-abs(dy) || dy == 0 && dx == -2)
						case .Flat_Part: on = abs(dx) <= 4 && abs(dy) <= 3 && (abs(dx)==4 || abs(dy)==3 || max(abs(dx+1),abs(dy))==1)
						case .Cube: on = abs(dx) <= 4 && (abs(dy) == 5-abs(dx)/2 || abs(dx)==4 && abs(dy)<=3 || dy == -abs(dx)/2 || dx==0 && dy>=0 && dy<=5)
						case .Assembly: on = max(abs(dx+1),abs(dy-1)) == 3 || max(abs(dx-1),abs(dy+1)) == 3
						case .Sheet: on = abs(dx) <= 3 && abs(dy) <= 4 && (abs(dx)==3 || abs(dy)==4)
						case: on = max(abs(dx),abs(dy)) == 3
						}
						if on { win32_blank_pixel(&row[x],color,255) }
					}
					continue
				}
				if flags != 0 { continue }
				edge := y < int(r[1])+border || y >= int(r[3])-border
				x0 := edge ? right : clamp(int(r[0])+border,left,right)
				x1 := edge ? right : clamp(int(r[2])-border,x0,right)
				for x in left..<x0 { win32_blank_pixel(&row[x],q.border_color,255) }
				for x in x1..<right { win32_blank_pixel(&row[x],q.border_color,255) }
				if opaque {
					for &pixel in row[x0:x1] { pixel = bgr }
				} else if color>>24 != 0 {
					for x in x0..<x1 { win32_blank_pixel(&row[x],color,255) }
				}
			}
		}
		n := i32(y1-y0)
		info.bmiHeader.biHeight = -n
		windows.StretchDIBits(dc,0,i32(y0),i32(w),n,0,0,i32(w),n,raw_data(pixels),&info,windows.DIB_RGB_COLORS,windows.SRCCOPY)
	}
	if startup.enabled && app.renderer.profile.frame == 0 { startup_mark("present") }
	app.renderer.profile.frame += 1
}

Startup_Job :: struct {
	app: ^App_State,
	hwnd: windows.HWND,
	ready, graphics: bool,
	last: [260]u8,
	last_len: int,
}

startup_prepare :: proc(t: ^thread.Thread) {
	job := cast(^Startup_Job)t.data
	scratch: virtual.Arena
	if arena_init(&scratch, 2*mem.Megabyte) != .None {
		intrinsics.atomic_store_explicit(&job.ready, true, .Release)
		platform_wake_window(rawptr(job.hwnd))
		return
	}
	defer arena_destroy(&scratch)
	context.temp_allocator = arena_allocator(&scratch)
	ui := &job.app.ui
	if len(ui.font.atlas_pixels) == 0 {
		ui_font_init(&ui.font, arena_allocator(&ui.persist_arena), ui.font_size)
		if !job.graphics && !startup.benchmark {
			if path, ok := app_load_last_project_path(); ok && len(path) <= len(job.last) {
				job.last_len = copy(job.last[:], transmute([]u8)path)
				job.graphics = true
			}
		}
	}
	if job.graphics { _ = render_create_device(&job.app.renderer) }
	intrinsics.atomic_store_explicit(&job.ready, true, .Release)
	platform_wake_window(rawptr(job.hwnd))
}

// Pump messages during device startup, including when a blank workspace
// receives its first project. No worker touches the immediate context.
win32_prepare :: proc(win: ^Win32_Platform, job: ^Startup_Job, first: bool) -> bool {
	worker := thread.create(startup_prepare)
	if worker == nil { return false }
	worker.data = job
	thread.start(worker)
	defer thread.destroy(worker)
	defer thread.join(worker)
	if first {
		windows.ShowWindow(win.hwnd, windows.SW_SHOW)
		startup_mark("shown")
	}
	for !intrinsics.atomic_load_explicit(&job.ready, .Acquire) {
		msg: windows.MSG
		if windows.GetMessageW(&msg, nil, 0, 0) <= 0 { return false }
		windows.TranslateMessage(&msg)
		windows.DispatchMessageW(&msg)
		if !win.running { return false }
	}
	app := job.app
	app.ui.window_maximized = bool(windows.IsZoomed(win.hwnd))
	if len(app.ui.font.atlas_pixels) == 0 { return false }
	if !job.graphics { return true }
	startup_mark("device_and_font")
	if app.renderer.device == nil || !render_init_windowed(&app.renderer, win.hwnd, win.width, win.height) {
		log_msg(.Error, "Failed to initialize D3D11 windowed renderer")
		return false
	}
	startup_mark("renderer")
	if !render_upload_font_atlas(&app.renderer, &app.ui.font) { return false }
	startup_mark("font_uploaded")
	return true
}

// The bundled ICO has PNG entries. Decode the 32px entry with our existing
// decoder to avoid loading the Windows image codec stack for a single icon.
win32_app_icon :: proc(instance: windows.HINSTANCE) -> windows.HICON {
	ico := transmute([]u8)#load("../assets/ply-pilot.ico", string)
	for i in 0..<int(ico[4]) {
		at := 6+16*i
		if ico[at] != 32 || ico[at+1] != 32 { continue }
		offset := int(ico[at+12]) | int(ico[at+13])<<8 | int(ico[at+14])<<16 | int(ico[at+15])<<24
		w,h,channels: c.int
		data := stbi.load_from_memory(&ico[offset], c.int(len(ico)-offset), &w,&h,&channels,4)
		if data == nil { break }
		defer stbi.image_free(data)
		if w != 32 || h != 32 { break }
		mask: [128]u8
		for j in 0..<32*32 {
			p := data[j*4:j*4+4]
			p[0],p[2] = p[2],p[0]
			for &v in p[:3] { v = u8(u32(v)*u32(p[3])/255) }
		}
		return windows.CreateIcon(instance,32,32,1,32,windows.PBYTE(&mask[0]),windows.PBYTE(&data[0]))
	}
	return nil
}

run_gui_app :: proc(port: u16, initial_project_path := "") -> int {
	frame_scratch: virtual.Arena
	if arena_init(&frame_scratch, mem.Megabyte) != .None { return 1 }
	defer arena_destroy(&frame_scratch)
	context.temp_allocator = arena_allocator(&frame_scratch)
	windows.SetProcessDpiAwarenessContext(windows.DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2)

	hinst := windows.HINSTANCE(windows.GetModuleHandleW(nil))
	class_name := windows.utf8_to_wstring("PlyPilotWindowClass", context.temp_allocator)
	when DEV_RELOAD { class_name = dev_class() }
	title := windows.utf8_to_wstring("Ply-Pilot", context.temp_allocator)

	cur_arrow := windows.LoadCursorW(nil, transmute(windows.LPCWSTR)uintptr(32512)) // IDC_ARROW
	app_icon := win32_app_icon(hinst)
	defer if app_icon != nil { windows.DestroyIcon(app_icon) }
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
		cur_size_nwse = windows.LoadCursorW(nil, transmute(windows.LPCWSTR)uintptr(32642)),
		cur_size_nesw = windows.LoadCursorW(nil, transmute(windows.LPCWSTR)uintptr(32643)),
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
	mouse_device := windows.RAWINPUTDEVICE{usUsagePage=1,usUsage=2,hwndTarget=hwnd}
	_ = windows.RegisterRawInputDevices(&mouse_device,1,size_of(mouse_device))
	_ = raw_pad_register(hwnd)
	startup_mark("window")
	// Force WM_NCCALCSIZE before showing so the native title bar never flashes
	windows.SetWindowPos(hwnd, nil, 0, 0, 0, 0, windows.SWP_FRAMECHANGED | windows.SWP_NOMOVE | windows.SWP_NOSIZE | windows.SWP_NOZORDER | windows.SWP_NOACTIVATE)

	cr: windows.RECT
	windows.GetClientRect(hwnd, &cr)
	win.width = u32(max(i32(1), cr.right - cr.left))
	win.height = u32(max(i32(1), cr.bottom - cr.top))

	app: App_State
	if !app_init(&app, false, port, platform_wake_window, rawptr(hwnd), defer_font = true) {
		log_msg(.Error, "Failed to initialize App_State")
		return 1
	}
	defer app_destroy(&app)
	when DEV_RELOAD { defer if dev.phase==.Writing { io_worker_wait_idle(&app.io) } }
	defer startup_footprint(&app)
	// A benchmark must not replace the user's last-project preference.
	if !startup.benchmark {
		app.dialog_ctx = rawptr(hwnd)
		app.save_dialog_fn = platform_dialog_save_plyp
		app.open_dialog_fn = platform_dialog_open_plyp
	}

	show := true
	when DEV_RELOAD {
		if dev.incoming {
			show = false
			app.dialog_ctx = nil
			windows.EnableWindow(hwnd,false)
		}
	}
	job := Startup_Job{app = &app, hwnd = hwnd, graphics = len(initial_project_path) > 0}
	if !win32_prepare(&win, &job, show) { return win.running ? 1 : 0 }
	win.app = &app

	// Present Frame 1 immediately (empty panes), then load CLI project or latest valid project
	win32_pump_frame(&win)
	startup_mark("frame")
	if job.graphics && !render_init_geometry(&app.renderer) {
		log_msg(.Error, "Failed to initialize 3D renderer")
		return 1
	}
	startup_mark("ready")
	when #config(TEST_DEVICE_LOSS, false) {
		app.renderer.rebuild_pending = true
		win.needs_redraw = true
	}
	if startup.benchmark && len(initial_project_path) == 0 { return 0 }
	com_initialized := windows.CoInitializeEx() >= 0
	defer if com_initialized { windows.CoUninitialize() }
	_ = trackpad_init(&win)
	defer trackpad_destroy(&win)
	if len(initial_project_path) > 0 {
		startup_mark("open_request")
		app_push_command(&app, Cmd_Load_Project{path = initial_project_path})
	} else if job.last_len > 0 {
		_ = app_dispatch_async_load(&app, .Project, string(job.last[:job.last_len]))
	}

	input_pending, load_pending := startup.enabled, startup.enabled
	// Idle-friendly main loop: 0.0% idle CPU via WaitMessage()
	msg: windows.MSG
	for win.running {
		pool_idle := worker_pool_active_job(&app.pool) == .None
		has_pending_ingest := ingest_server_has_pending(&app.server)
		has_async_ready := app_has_completed_async_load(&app) || app_has_completed_async_save(&app) ||
			app_has_completed_export(&app) ||
			(pool_idle && (app.flat_job.snap != nil || app.joint_job.model != nil || app.analysis.pending ||
			               app.warp_job != nil || app.draw.pending))
		hidden := win.minimized || app.renderer.occluded && !app.renderer.rebuild_pending
		should_sleep := (hidden || !app.ui.animating && !app.needs_redraw) && !win.needs_redraw && !has_pending_ingest && !has_async_ready && len(app.cmd_queue) == 0

		when DEV_RELOAD { if dev.paused { should_sleep = true } }
		if (should_sleep || win.recovery_failed) && !windows.PeekMessageW(&msg,nil,0,0,windows.PM_NOREMOVE) {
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
			// A frame consumes one transition at its actual pointer position.
			// Leave later presses and releases in the ordered OS queue.
			if win.mouse_left_dn || win.mouse_left_up || win.mouse_left_dbl ||
			   win.mouse_right_dn || win.mouse_right_up || win.mouse_middle_dn || win.mouse_middle_up { break }
		}

		if !win.running {
			break
		}

		when DEV_RELOAD {
			if dev.paused {
				dev_tick(&win)
				continue
			}
		}
		if !app.renderer.initialized && !app.renderer.rebuild_pending && (!app_empty_workspace(&app) || ingest_server_has_pending(&app.server) ||
		                                app.async_load.in_flight || len(app.cmd_queue) > 0) {
			// Suppress reentrant resize frames while startup owns the device.
			win.app = nil
			device := Startup_Job{app = &app, hwnd = hwnd, graphics = true}
			if !win32_prepare(&win, &device, false) { return win.running ? 1 : 0 }
			if !render_init_geometry(&app.renderer) { return 1 }
			win.app = &app
		}
		had_input := input_pending && (win.key_count > 0 || win.mouse_left_dn || win.mouse_right_dn || win.mouse_middle_dn)
		win32_pump_frame(&win)
		when DEV_RELOAD {
			if dev.incoming && !app_is_loading(&app) && len(app.cmd_queue)==0 {
				if !dev_finish_launch(&win) { return 1 }
			}
			dev_tick(&win)
		}
		if app.close_state == .Requested && app_ready_to_close(&app) {
			windows.DestroyWindow(hwnd)
			break
		}
		if app.close_state == .Save_Failed {
			app.close_state = .None
			windows.MessageBoxW(hwnd, windows.utf8_to_wstring(app_get_status(&app), context.temp_allocator),
				windows.L("Could not save project"), windows.MB_OK | windows.MB_ICONERROR)
		}
		if had_input {
			startup_mark("input_frame")
			input_pending = false
		}
		if load_pending && !app_is_loading(&app) && len(app.cmd_queue) == 0 {
			startup_mark("load_finished")
			load_pending = false
			if startup.benchmark {
				when #config(IO_PROFILE,false) {
					if app.project_path_len > 0 {
						if project_timing.model && !project_timing.orbit { win32_pump_frame(&win) }
						if app.studio != .Arrange {
							_ = app_execute_command(&app,Cmd_Switch_Studio{.Arrange})
							win32_pump_frame(&win)
						}
					}
				}
				return app.project_path_len > 0 ? 0 : 1
			}
		}
	}

	return 0
}
