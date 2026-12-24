package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:sys/windows"
import "core:time"

WM_DEV_UPDATE :: windows.WM_APP + 41
DEV_TIMER :: windows.UINT_PTR(41)

// The candidate asks the old window to prepare a snapshot. No executable
// path or command is ever accepted from a window message.
Dev_Reload :: struct {
	phase: enum { Idle, Pending, Writing, Waiting },
	token: u64,
	peer,snapshot,ready,accept: windows.HANDLE,
	start: Timer,
	header: Dev_Session,
	ok,incoming,paused: bool,
	path: string,
	selection: []u64,
}

dev: Dev_Reload

dev_class :: proc() -> windows.LPCWSTR {
	dir,_ := os.get_executable_directory(context.temp_allocator)
	return windows.utf8_to_wstring(fmt.tprintf("PlyPilotDev-%x",hash_bytes_simd(transmute([]u8)dir)),context.temp_allocator)
}

dev_close_handles :: proc() {
	for handle in ([]windows.HANDLE{dev.peer,dev.snapshot,dev.ready,dev.accept}) {
		if handle!=nil { windows.CloseHandle(handle) }
	}
	dev.peer,dev.snapshot,dev.ready,dev.accept = nil,nil,nil,nil
}

dev_events :: proc(token: u64,pid: u32,existing: bool) -> bool {
	dev.token = token
	dev.peer = windows.OpenProcess(windows.SYNCHRONIZE,false,pid)
	if dev.peer==nil { return false }
	for target,i in ([]^windows.HANDLE{&dev.snapshot,&dev.ready,&dev.accept}) {
		name := fmt.tprintf("Local\\PlyPilotDev-%d-%d",token,i)
		target^ = windows.CreateEventW(nil,true,false,windows.utf8_to_wstring(name,context.temp_allocator))
		if target^==nil || (windows.GetLastError()==windows.ERROR_ALREADY_EXISTS)!=existing {
			dev_close_handles()
			return false
		}
	}
	return true
}

dev_wait :: proc(signal: windows.HANDLE,ms: u32) -> bool {
	handles := [2]windows.HANDLE{dev.peer,signal}
	return windows.WaitForMultipleObjects(2,&handles[0],false,ms)==windows.WAIT_OBJECT_0+1
}

dev_prepare_launch :: proc() -> bool {
	token: u64
	for arg,i in os.args {
		if arg=="--dev-update" {
			old := windows.FindWindowW(dev_class(),nil)
			if old==nil { return true }
			pid: u32
			windows.GetWindowThreadProcessId(old,&pid)
			token = u64(time.time_to_unix_nano(time.now()))
			if !dev_events(token,pid,false) { return false }
			if !windows.PostMessageW(old,WM_DEV_UPDATE,windows.WPARAM(os.get_pid()),windows.LPARAM(token)) ||
			   !dev_wait(dev.snapshot,300_000) { return false }
			break
		}
		if arg=="--recover" {
			if i+1>=len(os.args) || windows.FindWindowW(dev_class(),nil)!=nil { return false }
			id,ok := strconv.parse_u64(os.args[i+1])
			if !ok || id==0 { return false }
			token = id
			break
		}
	}
	if token==0 { return true }
	dev.path = strings.clone(dev_session_path(token),context.allocator)
	h,ids,ok := dev_read_session(dev.path,context.allocator)
	if !ok { return false }
	dev.header,dev.selection,dev.incoming = h,ids,true
	return true
}

dev_request :: proc(win: ^Win32_Platform,pid: u32,token: u64) {
	if token==0 { return }
	if dev.incoming || dev.phase!=.Idle || win.app==nil {
		// No snapshot will be written for a simultaneous update.
		name := fmt.tprintf("Local\\PlyPilotDev-%d-0",token)
		event := windows.CreateEventW(nil,true,false,windows.utf8_to_wstring(name,context.temp_allocator))
		if event!=nil { windows.SetEvent(event); windows.CloseHandle(event) }
		return
	}
	if !dev_events(token,pid,true) { return }
	dev.phase = .Pending
	win.needs_redraw = true
	windows.SetTimer(win.hwnd,DEV_TIMER,100,nil)
	app_set_status(win.app,"Development build ready · waiting for current edit")
}

dev_safe :: proc(win: ^Win32_Platform) -> bool {
	a := win.app
	return !win.minimized && !win.in_size_move && !win.mouse_left && !win.mouse_middle && !win.mouse_right &&
	       a.close_state==.None && !a.renderer.rebuild_pending && !app_is_loading(a) && !io_worker_is_busy(&a.io) &&
	       len(a.cmd_queue)==0 && a.pending_update==nil && a.flat_job.snap==nil && a.warp_job==nil &&
	       !a.instr.dragging && !a.instr.touching && !a.instr.inserting_page && a.instr.place.preset==.None &&
	       !a.draw.pressed && !a.draw.dragging && !a.draw.pending && a.draw.count==0 && !a.draw.position_edit &&
	       !a.instr.property.scrubbing && a.instr.property.menu==.None && !a.release_workspace &&
	       !a.ui.box_select.active && !a.design_orbiting && !a.vec_panning && a.ui.active_key==0 &&
	       app_active_modal(a)==.None && !app_is_overlay_modal(a) && !app_is_text_editing(a)
}

dev_write_job :: proc(data: rawptr) {
	dev.ok = dev_write_session(cast(^App_State)data,dev.header,dev_session_path(dev.token))
}

dev_resume_old :: proc(win: ^Win32_Platform) {
	windows.KillTimer(win.hwnd,DEV_TIMER)
	if dev.phase!=.Waiting { windows.SetEvent(dev.snapshot) }
	dev_close_handles()
	sync.mutex_lock(&win.app.server.handoff_mu)
	dev.paused = false
	sync.mutex_unlock(&win.app.server.handoff_mu)
	dev.phase = .Idle
	windows.EnableWindow(win.hwnd,true)
	win.needs_redraw = true
	app_set_status(win.app,"Reload failed · original session retained")
}

// Called only between frames. While the snapshot is in use, pump Windows
// messages but do not run commands, draw or mutate the captured workspace.
dev_tick :: proc(win: ^Win32_Platform) {
	if dev.phase==.Idle { return }
	a := win.app
	if dev.phase==.Writing && io_worker_is_busy(&a.io) { return }
	if windows.WaitForSingleObject(dev.peer,0)!=windows.WAIT_TIMEOUT { dev_resume_old(win); return }
	switch dev.phase {
	case .Idle:
	case .Pending:
		if !dev_safe(win) { return }
		sync.mutex_lock(&a.server.handoff_mu)
		dev.paused = !ingest_server_has_pending(&a.server)
		sync.mutex_unlock(&a.server.handoff_mu)
		if !dev.paused { return }
		placement := windows.WINDOWPLACEMENT{length=size_of(windows.WINDOWPLACEMENT)}
		windows.GetWindowPlacement(win.hwnd,&placement)
		dev.header,dev.ok = dev_capture_session(a,placement),false
		dev.phase = .Writing
		windows.EnableWindow(win.hwnd,false)
		if !io_worker_dispatch(&a.io,{kind=.Custom,proc_fn=dev_write_job,user_data=rawptr(a)}) { dev_resume_old(win) }
	case .Writing:
		if !dev.ok || !windows.SetEvent(dev.snapshot) { dev_resume_old(win); return }
		dev.phase,dev.start = .Waiting,timer_start()
		log_msg(.Info,"Recovery snapshot %s. To recover, run this build with --recover %d",dev_session_path(dev.token),dev.token)
	case .Waiting:
		if windows.WaitForSingleObject(dev.ready,0)==windows.WAIT_OBJECT_0 {
			if !windows.SetEvent(dev.accept) { dev_resume_old(win); return }
			windows.DestroyWindow(win.hwnd)
		} else if timer_elapsed_ms(dev.start)>90_000 { dev_resume_old(win) }
	}
}

dev_finish_launch :: proc(win: ^Win32_Platform) -> bool {
	a := win.app
	if app_get_project_path(a)!=dev.path || !dev_restore_session(a,dev.header,dev.selection) {
		log_msg(.Error,"Development snapshot could not be restored: %s",dev.path)
		return false
	}
	placement := dev.header.window
	if placement.showCmd!=u32(windows.SW_SHOWMAXIMIZED) { placement.showCmd = u32(windows.SW_SHOWNOACTIVATE) }
	if !windows.SetWindowPlacement(win.hwnd,&placement) {
		log_msg(.Error,"Restoring the window failed: %d",windows.GetLastError())
		return false
	}
	windows.ShowWindow(win.hwnd,cast(i32)placement.showCmd)
	win.needs_redraw = true
	// A hidden startup present can leave the swap chain marked occluded.
	// Submit the restored frame once, even on an inactive Windows desktop.
	a.renderer.occluded = false
	frame := a.renderer.profile.frame
	win32_pump_frame(win)
	if a.renderer.rebuild_pending || win.recovery_failed || a.renderer.profile.frame==frame {
		log_msg(.Error,"Development first frame failed (frame %d, occluded %t, device %t)",frame,a.renderer.occluded,a.renderer.initialized)
		return false
	}
	if dev.peer!=nil {
		if !windows.SetEvent(dev.ready) || windows.WaitForSingleObject(dev.accept,10_000)!=windows.WAIT_OBJECT_0 { return false }
		// The previous process owns the Fusion port until it exits.
		windows.WaitForSingleObject(dev.peer,5000)
	}
	dev_close_handles()
	a.dialog_ctx = rawptr(win.hwnd)
	if dev.header.port!=0 && !ingest_server_start(&a.server,dev.header.port,platform_wake_window,a.dialog_ctx,a.allocator) {
		app_set_status(a,"Session restored · Fusion port unavailable")
	} else { app_set_status(a,"Development build reloaded") }
	dev.incoming = false
	windows.EnableWindow(win.hwnd,true)
	windows.SetForegroundWindow(win.hwnd)
	win.needs_redraw = true
	return true
}
