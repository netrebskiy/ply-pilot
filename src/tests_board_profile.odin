package main

import "core:fmt"
import "core:slice"
import "core:sys/windows"
import "core:testing"
import dxgi "vendor:directx/dxgi"

when #config(BOARD_PROFILE,false) {
	@(test)
	profile_board :: proc(t: ^testing.T) {
		for count in ([2]int{2000,5000}) { measure_board(t,count) }
	}
}

measure_board :: proc(t: ^testing.T,count: int) {
	a: App_State
	if !testing.expect(t,app_init(&a,true,1)) { return }
	defer free_all(context.temp_allocator)
	hwnd := windows.CreateWindowExW(0,windows.utf8_to_wstring("STATIC",context.temp_allocator),nil,
	                               windows.WS_POPUP | windows.WS_VISIBLE,0,0,1920,1080,nil,nil,nil,nil)
	defer windows.DestroyWindow(hwnd)
	defer app_destroy(&a)
	r,s := &a.renderer,&a.instr
	if !testing.expect(t,hwnd != nil && render_create_device(r) && render_init_windowed(r,hwnd,1920,1080) &&
	                     render_upload_font_atlas(r,&a.ui.font) && render_init_geometry(r)) { return }
	if !testing.expect(t,app_execute_command(&a,Cmd_Ingest_Buffer{instance_move_sample(count,0),"linked"}) &&
	                     app_execute_command(&a,Cmd_Switch_Studio{.Instructions})) { return }
	stats :: proc(label: string,x: []f64) {
		if len(x) == 0 { fmt.println(label,"unavailable"); return }
		slice.sort(x)
		fmt.printf("%s n=%d median %.3f p95 %.3f p99 %.3f max %.3f ms\n",label,len(x),x[len(x)/2],x[len(x)*95/100],x[len(x)*99/100],x[len(x)-1])
	}
	begin :: proc(a: ^App_State) {
		free_all(context.temp_allocator)
		msg: windows.MSG
		for windows.PeekMessageW(&msg,nil,0,0,windows.PM_REMOVE) {
			windows.TranslateMessage(&msg)
			windows.DispatchMessageW(&msg)
		}
		k3_frame_begin(&a.k3,a.allocator)
		ui_begin_frame(&a.ui,{viewport_w=1920,viewport_h=1080})
	}
	fmt.println("linked plates",count,"software",r.software)
	s.board.rect,s.board.zoom = {0,0,1920,1080},3
	command,feedback,redraw: [1000]f64
	missing := 0
	for i in 0..<1000 {
		begin(&a)
		start := timer_start()
		if !testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.New_Step})) { return }
		command[i] = timer_elapsed_ms(start)
		instr_canvas(&a,0,s.board.rect)
		p := app_build_render_params(&a,nil,&a.ui.draw_list,true)
		render_draw_frame(r,&p)
		found := false
		for tile in p.tiles { if tile.image > 0 && tile.rect == s.board.bounds[0] { found = true; break } }
		if !found { missing += 1 }
		feedback[i] = timer_elapsed_ms(start)
		redraw[i] = feedback[i]-command[i]-r.profile.present_ms
	}
	fmt.println("captures without first-frame image",missing)
	for i in ([2]int{0,900}) {
		stats("capture",command[i:i+100])
		stats("redraw",redraw[i:i+100])
		stats("through Present",feedback[i:i+100])
	}
	if !testing.expect(t,instr_apply(&a,{action=.Overview})) { return }
	for unique in ([2]bool{false,true}) {
		if unique {
			for &v,i in s.views {
				v.camera.yaw += 0.005*f32(i+1)
				instr_write_override(s,{view=v.id,key=s.keys[i],visibility=BODY_FLAG_HIDDEN})
			}
			r.atlas.inputs_valid = false
		}
		for editor in ([2]bool{false,true}) {
			area := Rect{0,0,editor ? 1440 : 1920,1080}
			s.board.rect = area
			instr_canvas_fit(s)
			origin,zoom := s.board.pan,s.board.zoom
			stages: [4][180]f64
			cold_cpu,cold_gpu: [1300]f64
			cold,samples := 0,0
			first := r.profile.frame+1
			cpu,gpu,interval,prep,refresh: [180]f64
			warm,ng,ns,misses := 0,0,0,0
			mesh,uploads,late,visits := 0,0,0,0
			previous := timer_start()
			last: dxgi.FRAME_STATISTICS
			freq: windows.LARGE_INTEGER
			windows.QueryPerformanceFrequency(&freq)
			start := timer_start()
			visible := 0
			for frame in 0..<1300 {
				begin(&a)
				a.ui.has_design_rect,a.ui.design_rect = editor,editor ? Rect{1440,0,1920,1080} : Rect{}
				s.board.pan,s.board.zoom = origin,zoom
				canvas_navigate(&s.board.pan,&s.board.zoom,{f32(frame%12),0},-f32(frame%10)*0.015,{700,540},1e-12)
				t0 := timer_start()
				instr_canvas(&a,0,area)
				p := app_build_render_params(&a,nil,&a.ui.draw_list,true)
				elapsed := timer_elapsed_ms(t0)
				visible = len(p.tiles)
				render_draw_frame(r,&p)
				dt := timer_elapsed_ms(previous)
				previous = timer_start()
				if len(p.board.jobs) > 0 {
					cold_cpu[cold] = elapsed+r.profile.submit_ms
					cold += 1
					if r.profile.gpu_frame >= first {
						cold_gpu[samples] = r.profile.gpu_ms
						samples += 1
					}
					before := misses
					misses += len(p.board.jobs)
					for threshold in ([3]int{500,950,1000}) {
						if before < threshold && misses >= threshold { fmt.println("coverage",threshold,timer_elapsed_ms(start)) }
					}
					continue
				}
				if frame < cold+10 { continue }
				mesh += r.profile.mesh_views
				visits += len(p.poses)
				for tile in p.tiles { visits += len(tile.poses) }
				uploads += r.profile.pose_bytes
				if dt > 6.94445 { late += 1 }
				prep[warm],cpu[warm],interval[warm] = elapsed,elapsed+r.profile.submit_ms,dt
				if r.profile.gpu_frame != 0 {
					for v,j in r.profile.stages { stages[j][ng] = v }
					gpu[ng] = r.profile.gpu_ms
					ng += 1
				}
				now: dxgi.FRAME_STATISTICS
				if r.swapchain->GetFrameStatistics(&now) >= 0 {
					if last.PresentCount != 0 && now.PresentCount == last.PresentCount+1 {
						refresh[ns] = 1000*f64(now.SyncQPCTime-last.SyncQPCTime)/f64(freq)
						ns += 1
					}
					last = now
				}
				warm += 1
				if warm == len(cpu) { break }
			}
			m: windows.PROCESS_MEMORY_COUNTERS
			if windows.GetProcessMemoryInfo(windows.GetCurrentProcess(),&m,size_of(m)) {
				fmt.printf("working set %.1f MiB process peak %.1f MiB\n",f64(m.WorkingSetSize)/1048576,f64(m.PeakWorkingSetSize)/1048576)
			}
			fmt.println("unique",unique,"editor",editor,"visible",visible,"misses",misses,"resident",len(r.atlas.index))
			fmt.println("prepared body poses",visits,"mesh views",mesh,"pose bytes",uploads,"over 6.944 ms",late)
			if cold > 0 {
				stats("cold CPU",cold_cpu[:cold])
				stats("cold GPU",cold_gpu[:samples])
			}
			stats("prep",prep[:warm])
			stats("cpu",cpu[:warm])
			stats("gpu",gpu[:ng])
			labels := [4]string{"board","resolve","overlay","ui"}
			for &stage,j in stages { stats(labels[j],stage[:ng]) }
			stats("Present interval",interval[:warm])
			stats("DXGI sync",refresh[:ns])
		}
	}
}
