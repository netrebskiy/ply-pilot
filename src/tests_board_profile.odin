package main

import "core:fmt"
import "core:slice"
import "core:sys/windows"
import "core:testing"
import dxgi "vendor:directx/dxgi"

when #config(BOARD_PROFILE,false) {
	@(test)
	profile_board :: proc(t: ^testing.T) {
		for count in ([2]int{2000,5000}) {
			measure_board(t,count)
			when #config(ACTIVE_PROFILE,false) { measure_board(t,count,true) }
		}
	}
}

measure_board :: proc(t: ^testing.T,count: int,dense := false) {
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
	data: []u8
	if dense {
		b: BRP0_Builder
		brep_builder_init(&b,context.temp_allocator)
		for i in 0..<count {
			origin := Vec3_f64{44*f64(i%64),44*f64(i/64),0}
			brep_append_plate_body(&b,fmt.tprintf("plate %d",i),origin,36+f64(i)/1000,42,6,6,{},4)
		}
		data = brep_builder_serialize(&b,context.temp_allocator)
	} else { data = instance_move_sample(count,0) }
	if !testing.expect(t,app_execute_command(&a,Cmd_Ingest_Buffer{data,"plates"}) &&
	                     app_execute_command(&a,Cmd_Switch_Studio{.Instructions})) { return }
	stats :: proc(label: string,x: []f64) {
		if len(x) == 0 { fmt.println(label,"unavailable"); return }
		slice.sort(x)
		miss := 0
		for v in x { if v > 4 { miss += 1 } }
		fmt.print("over4",miss," ")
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
	fmt.println("plates",count,"dense",dense,"software",r.software)
	if #config(ORBIT_PROFILE,false) {
		for _ in 0..<6 { if !testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.New_Step})) { return } }
		active :: #config(ACTIVE_PROFILE,false)
		N :: #config(ACTIVE_FRAMES,120)
		camera := instr_work_view(&a).camera
		when active {
			// Exercise the complete dock layout and frame loop independently of
			// the fixed rectangles below. Commands still use deterministic deltas.
			a.headless = false
			for action in 0..<3 {
				cpu,gpu,interval: [N]f64
				first := r.profile.frame+21
				ng,views := 0,0
				prev := timer_start()
				for frame in 0..<N+20+len(r.timers) {
					free_all(context.temp_allocator)
					msg: windows.MSG
					for windows.PeekMessageW(&msg,nil,0,0,windows.PM_REMOVE) {
						windows.TranslateMessage(&msg)
						windows.DispatchMessageW(&msg)
					}
					start := timer_start()
					dir: f32 = frame%80<40 ? 1 : -1
					switch action {
					case 0: app_push_command(&a,Cmd_Orbit_Camera{dyaw=dir*0.005})
					case 1: app_push_command(&a,Cmd_Pan_Camera{dir*2,dir,1080})
					case 2: app_push_command(&a,Cmd_Zoom_Camera{wheel_delta=dir*0.05})
					}
					app_gui_frame(&a,{viewport_w=1920,viewport_h=1080,dt=1.0/120})
					elapsed := timer_elapsed_ms(start)
					dt := timer_elapsed_ms(prev)
					prev = timer_start()
					if r.profile.gpu_frame>=first && r.profile.gpu_frame<first+N {
						gpu[ng] = r.profile.gpu_ms
						ng += 1
					}
					if frame>=20 && frame<20+N {
						cpu[frame-20],interval[frame-20] = elapsed-r.profile.present_ms,dt
						views += r.profile.mesh_views
					}
				}
				fmt.println("GUI",action,"editor",a.ui.design_rect,"board",s.board.rect,"views",views)
				stats("GUI-CPU",cpu[:])
				stats("GUI-GPU",gpu[:ng])
				stats("GUI-Present",interval[:])
			}
			a.headless = true
		}
		for run in 0..<(active ? 16 : 4) {
			trial := active ? run/2 : run
			reference := active && run%2==trial%2
			if active { fmt.println("reference",reference) }
			if active {
				s.draft_camera = camera
				if trial>=6 {
					v := instr_work_view(&a)
					for key,i in s.keys {
						if trial==6 && i>0 { break }
						instr_write_override(s,{view=v.id,key=key,move={0,0,1+f64(i%13)}})
					}
					r.atlas.inputs_valid = false
				}
			}
			sizes := [4]f32{0,192,620,960}
			size := sizes[trial%4]
			if active { size = trial<6 && trial%2 == 0 ? 0 : 620 }
			fmt.println("trial",trial)
			area := Rect{0,0,960,1080}
			s.board.rect,s.board.zoom = size == 0 ? Rect{} : area,1
			if size>0 {
				s.board.zoom = size/instr_size(s.views[0]).x
				s.board.pan = Vec2_f64(rect_center(area))/f64(s.board.zoom)-s.views[0].pos-Vec2_f64(instr_size(s.views[0]))*0.5
			}
			s.preview_view = 0
			if active && trial/2==2 {
				// Start below the zoom limit so every measured command moves.
				cam := view_camera(&a)
				cam.distance = min(cam.distance,40000)
			}
			cpu,gpu,interval,ao,refresh: [N]f64
			last: dxgi.FRAME_STATISTICS
			freq: windows.LARGE_INTEGER
			windows.QueryPerformanceFrequency(&freq)
			ns := 0
			stages: [4][N]f64
			edges: [N]f64
			nstage := 0
			first := r.profile.frame+21
			worst: f64
			feedback: f64
			slowest: Frame_Profile
			mesh,uploads,ng,visible := 0,0,0,0
			prev := timer_start()
			for frame in 0..<N+20+len(r.timers) {
				begin(&a)
				a.ui.has_design_rect,a.ui.design_rect = true,{960,0,1920,1080}
				if active && size == 0 { a.ui.design_rect = {0,0,1920,1080} }
				start := timer_start()
				dir: f32 = !active || frame%80<40 ? 1 : -1
				ok: bool
				switch active && trial<6 ? trial/2 : 0 {
				case 0: ok = app_execute_command(&a,Cmd_Orbit_Camera{dyaw=dir*0.005})
				case 1: ok = app_execute_command(&a,Cmd_Pan_Camera{dir*2,dir,1080})
				case 2: ok = app_execute_command(&a,Cmd_Zoom_Camera{wheel_delta=dir*0.05})
				}
				if !testing.expect(t,ok) { return }
				if size>0 { instr_canvas(&a,0,area) }
				p := app_build_render_params(&a,nil,&a.ui.draw_list,!(reference && size==0))
				if reference { p.identity_poses = false }
				prepare := timer_elapsed_ms(start)
				visible = len(p.tiles)
				render_draw_frame(r,&p)
				if frame==0 {
					feedback = timer_elapsed_ms(start)
					if active { fmt.println("identity",p.identity_poses) }
				}
				elapsed := timer_elapsed_ms(prev)
				prev = timer_start()
				if r.profile.gpu_frame >= first && r.profile.gpu_frame < first+N {
					if r.profile.gpu_ms>worst { worst,slowest = r.profile.gpu_ms,r.profile }
					if r.profile.stages != {} && r.profile.gpu_ao_ms>0 {
						for v,j in r.profile.stages { stages[j][nstage] = v }
						ao[nstage] = r.profile.gpu_ao_ms
						edges[nstage] = r.profile.stages[2]-r.profile.gpu_ao_ms
						nstage += 1
					}
					gpu[ng] = r.profile.gpu_ms
					ng += 1
				}
				if frame<20 || frame>=20+N { continue }
				i := frame-20
				mesh += r.profile.mesh_views
				uploads += r.profile.pose_bytes
				cpu[i],interval[i] = prepare+r.profile.submit_ms,elapsed
				now: dxgi.FRAME_STATISTICS
				if r.swapchain->GetFrameStatistics(&now) >= 0 {
					if last.PresentCount != 0 && now.PresentCount == last.PresentCount+1 {
						refresh[ns] = 1000*f64(now.SyncQPCTime-last.SyncQPCTime)/f64(freq)
						ns += 1
					}
					last = now
				}
			}
			fmt.println("step px",size,"visible",visible,"mesh views",mesh,"pose bytes",uploads)
			stats("cpu",cpu[:])
			stats("gpu",gpu[:ng])
			if active {
				fmt.println("first through Present",feedback,"indices",r.mesh_index_count,"worst frame",slowest.gpu_frame,"stages",slowest.stages)
				for label,j in ([4]string{"setup","mesh","effects+edges","finish"}) { stats(label,stages[j][:nstage]) }
				stats("AO",ao[:nstage])
				stats("effects+edges minus AO",edges[:nstage])
				fmt.println("missing GPU",N-ng,"missing stages",N-nstage)
				stats("sync",refresh[:ns])
			}
			m: windows.PROCESS_MEMORY_COUNTERS
			if windows.GetProcessMemoryInfo(windows.GetCurrentProcess(),&m,size_of(m)) {
				fmt.printf("working set %.1f MiB process peak %.1f MiB\n",f64(m.WorkingSetSize)/1048576,f64(m.PeakWorkingSetSize)/1048576)
			}
			stats("Present interval",interval[:])
		}
		return
	}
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
