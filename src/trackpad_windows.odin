#+build windows
package main

import "core:math"
import w "core:sys/windows"

// Windows SDK directmanipulation.h. Preserve unused COM slots in SDK order.
DM_Manager :: struct { using vt: ^DM_Manager_VTable }
DM_Manager_VTable :: struct {
	base: w.IUnknownVtbl,
	activate, deactivate: proc "system" (self: ^DM_Manager, hwnd: w.HWND) -> i32,
	register_hit_target, process_input: rawptr,
	get_update_manager: proc "system" (self: ^DM_Manager, iid: ^w.GUID, out: ^^DM_Update) -> i32,
	create_viewport: proc "system" (self: ^DM_Manager, frame: rawptr, hwnd: w.HWND, iid: ^w.GUID, out: ^^DM_Viewport) -> i32,
}
DM_Update :: struct { using vt: ^DM_Update_VTable }
DM_Update_VTable :: struct {
	base: w.IUnknownVtbl,
	register_wait, unregister_wait: rawptr,
	update: proc "system" (self: ^DM_Update, frame: rawptr) -> i32,
}
DM_Viewport :: struct { using vt: ^DM_Viewport_VTable }
DM_Viewport_VTable :: struct {
	base: w.IUnknownVtbl,
	enable, disable: proc "system" (self: ^DM_Viewport) -> i32,
	set_contact: proc "system" (self: ^DM_Viewport, id: u32) -> i32,
	release_contact: rawptr,
	release_all: proc "system" (self: ^DM_Viewport) -> i32,
	status: proc "system" (self: ^DM_Viewport, status: ^u32) -> i32,
	get_tag, set_tag, get_rect: rawptr,
	set_rect: proc "system" (self: ^DM_Viewport, rect: ^w.RECT) -> i32,
	zoom_to_rect: proc "system" (self: ^DM_Viewport, l,t,r,b: f32, animate: w.BOOL) -> i32,
	set_transform, sync_transform: rawptr,
	primary_content: proc "system" (self: ^DM_Viewport, iid: ^w.GUID, out: ^^DM_Content) -> i32,
	add_content, remove_content: rawptr,
	options: proc "system" (self: ^DM_Viewport, flags: u32) -> i32,
	add_configuration, remove_configuration: rawptr,
	configure: proc "system" (self: ^DM_Viewport, flags: u32) -> i32,
	manual_gesture, chaining, add_handler, remove_handler, input_mode, update_mode: rawptr,
	stop, abandon: proc "system" (self: ^DM_Viewport) -> i32,
}
DM_Content :: struct { using vt: ^DM_Content_VTable }
DM_Content_VTable :: struct {
	base: w.IUnknownVtbl,
	get_rect, set_rect, viewport, get_tag, set_tag, output_transform: rawptr,
	transform: proc "system" (self: ^DM_Content, values: ^[6]f32, count: u32) -> i32,
}

TRACKPAD_TIMER :: w.UINT_PTR(3)
THREE_FINGER_TIMER :: w.UINT_PTR(4)

// HID digitizer page 0x0d, touch pad 0x05. Link collections identify report
// slots, while contact IDs identify fingers across frames and slot reordering.
Pad_Slot :: struct {
	link, id, x, y, tip, confidence: u16,
	has_x, has_y, has_tip, has_confidence: bool,
}
Pad_Frame :: struct {
	remaining, down: int,
	ids: u64,
	sum: Vec2,
	invalid: bool,
}
Raw_Pad :: struct {
	device: w.HANDLE,
	descriptor: [1024]u64,
	report_id: w.BYTE,
	report_size, count_index: u16,
	slots: [10]Pad_Slot,
	slot_count: int,
	pixels: Vec2,
	frame: Pad_Frame,
	claimed: bool,
	ids: u64,
	center: Vec2,
}

pad_axis_pixels :: proc(c: w.HIDP_VALUE_CAPS, dpi: f32) -> f32 {
	// Convert absolute coordinates to screen pixels with 2x pointer gain.
	span := f32(c.LogicalMax)-f32(c.LogicalMin)
	if span <= 0 { return 0 }
	mm := f32(100)
	if c.Units == 0x11 && c.PhysicalMax > c.PhysicalMin {
		exp := i32(c.UnitsExp & 15)
		if exp >= 8 { exp -= 16 }
		mm = (f32(c.PhysicalMax)-f32(c.PhysicalMin))*math.pow(f32(10),f32(exp+1))
	}
	return 2*dpi*mm/(25.4*span)
}

raw_pad_open :: proc(p: ^Raw_Pad, device: w.HANDLE, dpi: f32) -> bool {
	p^ = {device=device}
	size := u32(size_of(p.descriptor))
	if w.GetRawInputDeviceInfoW(device,w.RIDI_PREPARSEDDATA,&p.descriptor,&size) == max(u32) { return false }
	desc := cast(w.PHIDP_PREPARSED_DATA)&p.descriptor
	c: w.HIDP_CAPS
	if w.HidP_GetCaps(desc,&c) < 0 || c.UsagePage != 13 || c.Usage != 5 || c.NumberInputDataIndices > 128 { return false }
	values: [128]w.HIDP_VALUE_CAPS
	buttons: [64]w.HIDP_BUTTON_CAPS
	nv,nb := u16(len(values)),u16(len(buttons))
	if w.HidP_GetValueCaps(.Input,&values[0],&nv,desc) < 0 ||
	   w.HidP_GetButtonCaps(.Input,&buttons[0],&nb,desc) < 0 { return false }
	found := false
	for v in values[:nv] {
		if v.UsagePage == 13 && v.Range.UsageMin == 0x54 {
			p.count_index,p.report_id,found = v.Range.DataIndexMin,v.ReportID,true
		}
	}
	if !found { return false }
	for v in values[:nv] {
		if v.ReportID != p.report_id || v.UsagePage != 13 || v.Range.UsageMin != 0x51 { continue }
		if p.slot_count == len(p.slots) { return false }
		s := &p.slots[p.slot_count]
		s.link,s.id = v.LinkCollection,v.Range.DataIndexMin
		p.slot_count += 1
		for axis in values[:nv] {
			if axis.ReportID != p.report_id || axis.LinkCollection != s.link || axis.UsagePage != 1 { continue }
			if axis.Range.UsageMin == 0x30 {
				s.x,s.has_x,p.pixels.x = axis.Range.DataIndexMin,true,pad_axis_pixels(axis,dpi)
			}
			if axis.Range.UsageMin == 0x31 {
				s.y,s.has_y,p.pixels.y = axis.Range.DataIndexMin,true,pad_axis_pixels(axis,dpi)
			}
		}
		for b in buttons[:nb] {
			if b.ReportID != p.report_id || b.LinkCollection != s.link || b.UsagePage != 13 { continue }
			lo := u16(b.Range.UsageMin)
			hi := b.IsRange ? u16(b.Range.UsageMax) : lo
			if lo <= 0x42 && hi >= 0x42 { s.tip,s.has_tip = b.Range.DataIndexMin+(0x42-lo),true }
			if lo <= 0x47 && hi >= 0x47 { s.confidence,s.has_confidence = b.Range.DataIndexMin+(0x47-lo),true }
		}
		if !s.has_tip || !s.has_x || !s.has_y { return false }
	}
	if p.slot_count == 0 || p.pixels.x <= 0 || p.pixels.y <= 0 { return false }
	p.report_size = c.InputReportByteLength
	return true
}

raw_pad_end :: proc(win: ^Win32_Platform) {
	p := &win.raw_pad
	p.frame = {}
	if !p.claimed { return }
	p.claimed,p.ids = false,0
	if win.hwnd != nil { w.KillTimer(win.hwnd,THREE_FINGER_TIMER) }
	win.touch_end,win.needs_redraw = true,true
}

raw_pad_frame :: proc(win: ^Win32_Platform, f: Pad_Frame) {
	p := &win.raw_pad
	if f.down < 2 { raw_pad_end(win); return }
	// Recover if a driver drops the final release report.
	if (p.claimed || (f.down == 3 && !f.invalid)) && win.hwnd != nil {
		w.SetTimer(win.hwnd,THREE_FINGER_TIMER,250,nil)
	}
	if f.down != 3 || f.invalid {
		// Keep the remaining fingers from orbiting as they lift.
		p.ids = 0
		return
	}
	if !p.claimed {
		trackpad_end(win)
		if win.hwnd != nil { w.KillTimer(win.hwnd,TOUCH_SCROLL_TIMER) }
		win.touch_scroll,win.touch_zoom,win.touch_end = {},0,false
		p.claimed = true
	}
	center := f.sum/3
	if p.ids == f.ids && center != p.center {
		win.touch_pan += (center-p.center)*p.pixels
		win.needs_redraw = true
	}
	p.ids,p.center = f.ids,center
}

raw_pad_values :: proc(win: ^Win32_Platform, values: ^[128]u32) {
	p := &win.raw_pad
	f := &p.frame
	count := int(values[p.count_index])
	// Hybrid devices put the total count in the first packet and zero in continuations.
	if count != 0 { f^ = {remaining=count} }
	if f.remaining > len(p.slots) { raw_pad_end(win); return }
	for s in p.slots[:min(f.remaining,p.slot_count)] {
		f.remaining -= 1
		if values[s.tip] == 0 { continue }
		f.down += 1
		id := values[s.id]
		if id >= 64 || f.ids & (u64(1)<<id) != 0 || (s.has_confidence && values[s.confidence] == 0) {
			f.invalid = true
			continue
		}
		f.ids |= u64(1)<<id
		f.sum += Vec2{f32(values[s.x]),f32(values[s.y])}
	}
	if f.remaining == 0 {
		raw_pad_frame(win,f^)
		f^ = {}
	}
}

raw_pad_report :: proc(win: ^Win32_Platform, report: []u8) {
	p := &win.raw_pad
	if len(report) == 0 || len(report) != int(p.report_size) || report[0] != u8(p.report_id) { return }
	items: [128]w.HIDP_DATA
	n := u32(len(items))
	desc := cast(w.PHIDP_PREPARSED_DATA)&p.descriptor
	if w.HidP_GetData(.Input,&items[0],&n,desc,cast(w.PCHAR)raw_data(report),u32(len(report))) < 0 { return }
	values: [128]u32
	for item in items[:n] {
		if item.DataIndex >= len(values) { return }
		values[item.DataIndex] = item.RawValue
	}
	raw_pad_values(win,&values)
}

trackpad_over_view :: proc(win: ^Win32_Platform) -> bool {
	return win.app != nil && win.app.scroll_mode != .Mouse && win.app.ui.has_design_rect &&
	       rect_contains(win.app.ui.design_rect,win.mouse_pos) && !win.app.ui.mouse_over_ui
}

// Only raw three-contact reports extend to the 2D canvases. Leave their
// two-finger wheel handling independent of 3D Direct Manipulation.
raw_pad_over_view :: proc(win: ^Win32_Platform) -> bool {
	return trackpad_over_view(win) || (win.app != nil && canvas_under_pointer(win.app,win.mouse_pos))
}

raw_pad_register :: proc(hwnd: w.HWND) -> bool {
	device := w.RAWINPUTDEVICE{usUsagePage=13,usUsage=5,dwFlags=w.RIDEV_DEVNOTIFY,hwndTarget=hwnd}
	return w.RegisterRawInputDevices(&device,1,size_of(device)) != false
}

win32_raw_input :: proc(win: ^Win32_Platform, handle: w.HRAWINPUT) {
	// RAWHID has a variable length tail, potentially containing several reports.
	buf: [512]u64 = ---
	size := u32(size_of(buf))
	n := w.GetRawInputData(handle,w.RID_INPUT,&buf,&size,size_of(w.RAWINPUTHEADER))
	if n > size_of(buf) || n < size_of(w.RAWINPUTHEADER) { return }
	packet := cast(^w.RAWINPUT)&buf
	device := packet.header.hDevice
	if device == nil { return }
	if packet.header.dwType == w.RIM_TYPEMOUSE {
		if n >= size_of(w.RAWINPUT) && packet.data.mouse.usButtonFlags & w.RI_MOUSE_WHEEL != 0 {
			win.raw_delta = i32(i16(packet.data.mouse.usButtonData))
			win.raw_time = GetMessageTime()
		}
		return
	}
	offset :: u32(size_of(w.RAWINPUTHEADER)+offset_of(w.RAWHID,bRawData))
	if packet.header.dwType != w.RIM_TYPEHID || n < offset { return }
	if !raw_pad_over_view(win) { raw_pad_end(win); return }
	p := &win.raw_pad
	if p.device != device {
		raw_pad_end(win)
		if !raw_pad_open(p,device,f32(w.GetDpiForWindow(win.hwnd))) { return }
	}
	h := &packet.data.hid
	if p.report_size == 0 || h.dwSizeHid != u32(p.report_size) || h.dwCount > (n-offset)/h.dwSizeHid { return }
	bytes := (cast([^]u8)&buf)[offset:n]
	for i in 0..<int(h.dwCount) {
		raw_pad_report(win,bytes[i*int(p.report_size):][:int(p.report_size)])
	}
}

Win32_Trackpad :: struct {
	manager: ^DM_Manager,
	updates: ^DM_Update,
	view: ^DM_Viewport,
	content: ^DM_Content,
	active, running, pinch, ctrl, shift, reverse: bool,
	grace: int,
	scale, dpi_factor: f32,
	position: Vec2,
}

trackpad_destroy :: proc(win: ^Win32_Platform) {
	p := &win.pad
	if p.active { w.KillTimer(win.hwnd,TRACKPAD_TIMER) }
	if p.view != nil {
		p.view->stop()
		p.view->abandon()
	}
	if p.manager != nil { p.manager->deactivate(win.hwnd) }
	objects := [4]rawptr{p.content,p.view,p.updates,p.manager}
	for ptr in objects {
		if ptr != nil {
			obj := cast(^w.IUnknown)ptr
			obj->Release()
		}
	}
	p^ = {}
}

trackpad_init :: proc(win: ^Win32_Platform) -> bool {
	p := &win.pad
	cls := w.GUID{0x54E211B6,0x3650,0x4F75,{0x83,0x34,0xFA,0x35,0x95,0x98,0xE1,0xC5}}
	manager := w.GUID{0xFBF5D3B4,0x70C7,0x4163,{0x93,0x22,0x5A,0x6F,0x66,0x0D,0x6F,0xBC}}
	updates := w.GUID{0xB0AE62FD,0xBE34,0x46E7,{0x9C,0xAA,0xD3,0x61,0xFA,0xCB,0xB9,0xCC}}
	view := w.GUID{0x28B85A3D,0x60A0,0x48BD,{0x9B,0xA1,0x5C,0xE8,0xD9,0xEA,0x3A,0x6D}}
	content := w.GUID{0xB89962CB,0x3D89,0x442B,{0xBB,0x58,0x50,0x98,0xFA,0x0F,0x9F,0x16}}
	rect := w.RECT{0,0,10000,10000}
	// Interaction, XY translation with inertia, scaling. Manual updates keep idle windows asleep.
	if w.CoCreateInstance(&cls,nil,w.CLSCTX_INPROC_SERVER,&manager,cast(^rawptr)&p.manager) < 0 ||
	   p.manager->get_update_manager(&updates,&p.updates) < 0 ||
	   p.manager->create_viewport(nil,win.hwnd,&view,&p.view) < 0 ||
	   p.view->configure(0x37) < 0 || p.view->options(2) < 0 ||
	   p.view->set_rect(&rect) < 0 || p.view->primary_content(&content,&p.content) < 0 ||
	   p.manager->activate(win.hwnd) < 0 || p.view->enable() < 0 {
		trackpad_destroy(win)
		return false
	}
	direction: u32
	size := u32(size_of(direction))
	key := w.utf8_to_wstring("SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\PrecisionTouchPad",context.temp_allocator)
	name := w.utf8_to_wstring("ScrollDirection",context.temp_allocator)
	_ = w.RegGetValueW(w.HKEY_CURRENT_USER,key,name,w.RRF_RT_REG_DWORD,nil,&direction,&size)
	p.reverse = direction != 0
	return true
}

trackpad_sample :: proc(win: ^Win32_Platform, m: [6]f32) {
	p := &win.pad
	if m[0] <= 0 { return }
	xy := Vec2{m[4],m[5]}
	d := xy - p.position
	// Pinch also translates around its center. Ignore that translation until release.
	p.pinch = p.pinch || math.abs(m[0]-1)*125 > 3e-5
	if p.pinch {
		win.touch_zoom += math.ln(m[0]/p.scale) / -math.ln(f32(0.88))
	} else if p.ctrl {
		win.touch_zoom -= d.y*p.dpi_factor/32
	} else if p.shift {
		win.touch_pan += d
	} else {
		win.touch_scroll += d * (p.reverse ? -p.dpi_factor : p.dpi_factor)
	}
	p.position,p.scale = xy,m[0]
	if win.touch_scroll != {} || win.touch_pan != {} || win.touch_zoom != 0 { win.needs_redraw = true }
}

trackpad_end :: proc(win: ^Win32_Platform) {
	p := &win.pad
	if !p.active { return }
	p.active = false
	w.KillTimer(win.hwnd,TRACKPAD_TIMER)
	p.view->release_all()
	p.view->stop()
	p.view->zoom_to_rect(0,0,10000,10000,false)
	win.touch_end,win.needs_redraw = true,true
}

trackpad_contact :: proc(win: ^Win32_Platform, id: u32) -> bool {
	p := &win.pad
	if p.view == nil || p.view->set_contact(id) < 0 { return false }
	if !p.active {
		p.position,p.scale,p.pinch,p.running = {},1,false,false
		p.dpi_factor = 96 / f32(max(w.GetDpiForWindow(win.hwnd),1))
		p.ctrl,p.shift,_ = win32_modifiers()
		p.active,win.touch_end = true,false
		w.KillTimer(win.hwnd,TOUCH_SCROLL_TIMER)
		w.SetTimer(win.hwnd,TRACKPAD_TIMER,8,nil)
	}
	p.grace = 10
	return true
}

trackpad_update :: proc(win: ^Win32_Platform) {
	p := &win.pad
	if !p.active { return }
	status: u32
	m: [6]f32
	if p.updates->update(nil) < 0 || p.view->status(&status) < 0 || p.content->transform(&m,6) < 0 {
		trackpad_end(win)
		return
	}
	if status == 3 || status == 4 { // RUNNING or INERTIA
		if status == 3 { p.ctrl,p.shift,_ = win32_modifiers() }
		p.running = true
		trackpad_sample(win,m)
	} else if status == 5 && (p.running || m[0] != 1 || m[4] != 0 || m[5] != 0) {
		// READY can follow a short swipe between updates. Read it before resetting.
		trackpad_sample(win,m)
		trackpad_end(win)
	} else if p.running || p.grace <= 0 {
		trackpad_end(win)
	} else {
		// SetContact can precede recognition by several timer ticks.
		p.grace -= 1
	}
}
