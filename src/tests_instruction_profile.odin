package main

import "core:fmt"
import "core:os"
import "core:slice"
import "core:testing"

// Opt in separately from correctness. Each record is a real input and draw.
// Headless presentation is synchronized by readback and reported separately.
when #config(INSTRUCTION_PROFILE,false) {
	@(test)
	profile_instruction_frame :: proc(t: ^testing.T) { measure_instruction_frame(t) }
}

measure_instruction_frame :: proc(t: ^testing.T) {
	a: App_State
	if !app_init(&a,true,0,nil,nil,".build/out",context.allocator) { testing.expect(t,false); return }
	defer app_destroy(&a)
	defer free_all(context.temp_allocator)
	_ = app_execute_command(&a,Cmd_Load_Sample{"cabinet_v1"})
	_ = app_execute_command(&a,Cmd_Switch_Studio{.Instructions})
	_ = app_execute_command(&a,Cmd_Instr{action=.New_Step})
	if !app_execute_command(&a,Cmd_Render_PNG{"profile-instructions.png",960,540,""}) { testing.expect(t,false); return }
	s,r := &a.instr,&a.renderer
	area := Rect{0,0,960,540}
	a.ui.has_design_rect = false
	s.manual_maps = true
	origin := s.views[0]
	pixels := make([]u8,960*540*4)
	defer delete(pixels)
	fmt.printf("Instruction profile 960x540, software=%v\n",r.software)
	for n in ([]int{1,10000,200000}) {
		resize(&s.views,n)
		s.next_id = u32(n)
		for &v,i in s.views {
			v = origin
			v.id,v.pos = u32(i+1),{10+f64(i%500)*200,10+f64(i/500)*200}
		}
		for mode in ([]string{"pan","dense","box","move","insert"}) {
			s.board.zoom = mode == "dense" ? 0.65 : 2
			clear(&s.selected)
			s.selected[1] = true
			if mode == "move" || mode == "insert" { _ = instr_edit_begin(&a,{canvas=true,mode=.Move}) }
			cpu,wait: [32]f64
			gpu: [dynamic]f64
			defer delete(gpu)
			visible := 0
			for sample in -10 ..< len(cpu) {
				free_all(context.temp_allocator)
				k3_frame_begin(&a.k3,a.allocator)
				a.ui.draw_list.count = 0
				t0 := timer_start()
				m := Vec2{f32(15+sample),20}
				if mode == "pan" || mode == "dense" { s.board.pan = Vec2_f64(m) }
				if mode == "box" { _ = instr_apply(&a,{action=.Box,span=true,area={0,0,300+m.x,250}}) }
				if s.edit.canvas { instr_edit_input(&a,{mouse_pos=m,d_held=mode == "insert"}) }
				instr_canvas(&a,0,area)
				scene := app_build_render_params(&a,nil,&a.ui.draw_list)
				visible = len(scene.tiles)
				render_draw_frame(r,&scene)
				submit := timer_elapsed_ms(t0)
				if !render_read_image(r,"","",pixels) { testing.expect(t,false); return }
				if sample >= 0 {
					cpu[sample],wait[sample] = submit,timer_elapsed_ms(t0)-submit
					if r.profile.gpu_frame > 0 { append(&gpu,r.profile.gpu_ms) }
				}
			}
			instr_edit_end(s,false)
			slice.sort(cpu[:])
			slice.sort(wait[:])
			slice.sort(gpu[:])
			fmt.printf("%s n=%d visible=%d CPU median/p95/max %.3f %.3f %.3f GPU median/p95 %.3f %.3f readback median %.3f ms\n",
				mode,n,visible,cpu[16],cpu[30],cpu[31],len(gpu)>0 ? gpu[len(gpu)/2] : -1,len(gpu)>0 ? gpu[len(gpu)*95/100] : -1,wait[16])
		}
	}
}

when #config(INSTRUCTION_PROFILE,false) {
	@(test)
	profile_instruction_scene :: proc(t: ^testing.T) { measure_instruction_scene(t) }
}

measure_instruction_scene :: proc(t: ^testing.T) {
	a: App_State
	if !app_init(&a,true,0,nil,nil,".build/out",context.allocator) { testing.expect(t,false); return }
	defer app_destroy(&a)
	defer free_all(context.temp_allocator)
	run :: proc(a: ^App_State,c: Cmd_Instr) { _ = app_execute_command(a,c) }
	_ = app_execute_command(&a,Cmd_Load_Sample{"pulley"})
	_ = app_execute_command(&a,Cmd_Switch_Studio{.Instructions})
	run(&a,{action=.New_Step})
	r,s := &a.renderer,&a.instr
	if !render_init_headless(r,960,540) { testing.expect(t,false); return }
	a.ui.has_design_rect,a.ui.design_rect = true,{0,0,960,540}
	_ = app_execute_command(&a,Cmd_Select_Part{body_id=0})
	pixels := make([]u8,960*540*4)
	defer delete(pixels)
	for mode in ([]string{"orbit-off","orbit-on","part","visibility","rope","long-rope"}) {
		if mode == "rope" { run(&a,{action=.Rope}) }
		if mode == "long-rope" {
			run(&a,{action=.Knot,id=3})
			for i in 0 ..< 30 { run(&a,{action=.Extrude,direction={f64(i),0,10}}) }
		}
		if mode == "rope" || mode == "long-rope" { run(&a,{action=.Knot,id=1}) }
		if mode == "part" || mode == "rope" || mode == "long-rope" { run(&a,{action=.Start_Edit,mode=.Move}) }
		cpu,wait,ao: [32]f64
		gpu: [dynamic]f64
		defer delete(gpu)
		for i in -12 ..< len(cpu) {
			free_all(context.temp_allocator)
			start := timer_start()
			if mode == "visibility" { run(&a,{action=i%2==0 ? .Hide : .Show}) }
			if s.edit.mode != .None { instr_edit_input(&a,{mouse_pos={f32(i),4}}) }
			scene := app_build_render_params(&a,nil,&a.ui.draw_list)
			scene.disable_ao = mode == "orbit-off"
			if mode == "orbit-on" || mode == "orbit-off" { camera_free_orbit(&scene.cam,0.01*f32(i),0,0) }
			render_draw_frame(r,&scene)
			submit := timer_elapsed_ms(start)
			if !render_read_image(r,"","",pixels) { testing.expect(t,false); return }
			if i >= 0 {
				cpu[i],wait[i] = submit,timer_elapsed_ms(start)-submit
				ao[i] = r.profile.gpu_ao_ms
				if r.profile.gpu_frame > 0 { append(&gpu,r.profile.gpu_ms) }
			}
		}
		slice.sort(ao[:])
		fmt.printf("%s AO GPU median/p95 %.3f %.3f ms, last scene/rope upload %d/%d bytes, touched knots %d\n",
			mode,ao[16],ao[30],r.profile.scene_bytes,r.profile.rope_bytes,len(s.edit.touched))
		instr_edit_end(s,false)
		slice.sort(cpu[:])
		slice.sort(wait[:])
		slice.sort(gpu[:])
		fmt.printf("%s knots=%d CPU median/p95/max %.3f %.3f %.3f GPU median/p95 %.3f %.3f readback median %.3f ms\n",
			mode,len(s.knots),cpu[16],cpu[30],cpu[31],len(gpu)>0 ? gpu[len(gpu)/2] : -1,len(gpu)>0 ? gpu[len(gpu)*95/100] : -1,wait[16])
	}
	for dpi in ([]int{150,300,600}) {
		start := timer_start()
		ok := app_execute_command(&a,Cmd_Instr_PDF{path=fmt.tprintf("profile-%d.pdf",dpi),dpi=dpi,strict=true})
		fmt.printf("PDF %d DPI %.2f ms ok=%v\n",dpi,timer_elapsed_ms(start),ok)
	}
}

// Set PLY_PROFILE_MAPS to a project with placed flats. Pan the page while
// excluding 3D tiles so their triangle count cannot mask map work.
when #config(INSTRUCTION_PROFILE,false) {
	@(test)
	profile_sheet_maps :: proc(t: ^testing.T) { measure_sheet_maps(t) }
}

measure_sheet_maps :: proc(t: ^testing.T) {
	a: App_State
	if !app_init(&a,true,0,nil,nil,".build/out",context.allocator) { testing.expect(t,false); return }
	defer app_destroy(&a)
	defer free_all(context.temp_allocator)
	path := os.get_env("PLY_PROFILE_MAPS",context.temp_allocator)
	if path == "" { return }
	if !testing.expect(t,app_execute_command(&a,Cmd_Load_Project{path=path})) { return }
	_ = app_execute_command(&a,Cmd_Switch_Studio{.Instructions})
	s,r := &a.instr,&a.renderer
	if len(s.views) == 0 { _ = app_execute_command(&a,Cmd_Instr{action=.New_Step}) }
	if !testing.expect(t,render_init_headless(r,1280,720)) { return }
	pixels := make([]u8,1280*720*4)
	defer delete(pixels)
	area := Rect{0,0,1280,720}
	fmt.printf("Flats/items %d, steps %d, pages %d, software=%v\n",len(a.vector_space.items),len(s.views),s.pages,r.software)
	start := timer_start()
	instr_resolve_maps(&a)
	page := u32(0)
	for p,i in s.usage.pages {
		if i > 0 && len(p.sheets) > len(s.usage.pages[page].sheets) { page = u32(i) }
	}
	if !testing.expect(t,page > 0) { return }
	paper := instr_page(s,page)^
	fmt.printf("page %d maps %d resolve %.3f ms\n",page,len(s.usage.pages[page].sheets),timer_elapsed_ms(start))
	for z,j in ([4]f32{3,12,3,3}) {
		if j == 2 { for sh in s.usage.pages[page].sheets { instr_set_map(s,{key=sh.key,scale=1,no_outlines=true}) } }
		if j == 3 { _ = app_execute_command(&a,Cmd_Instr{action=.Disable_Maps}) }
		cpu,submit,gpu,wait: [32]f64
		for i in -10..<len(cpu) {
			free_all(context.temp_allocator)
			k3_frame_begin(&a.k3,a.allocator)
			ui_begin_frame(&a.ui,{viewport_w=1280,viewport_h=720})
			s.board.zoom,s.board.pan = z,Vec2_f64{f64(i+14),10}-paper.pos
			t0 := timer_start()
			instr_canvas(&a,0,area)
			built := timer_elapsed_ms(t0)
			if i == -10 { fmt.printf("first frame canvas %.3f ms\n",built) }
			scene := Render_Scene_Params{canvas=area,k3=&a.k3,ui_draw_list=&a.ui.draw_list}
			render_draw_frame(r,&scene)
			sent := timer_elapsed_ms(t0)
			if !render_read_image(r,"","",pixels) { testing.expect(t,false); return }
			if i == 0 && j < 2 { _ = render_read_image(r,fmt.tprintf(".build/out/maps-%.0f.png",z),"",nil) }
			if i >= 0 {
				cpu[i],submit[i],gpu[i],wait[i] = built,sent,r.profile.gpu_ms,timer_elapsed_ms(t0)-sent
			}
		}
		for values in ([][]f64{cpu[:],submit[:],gpu[:],wait[:]}) { slice.sort(values) }
		fmt.printf("%s pan zoom %.1f CPU canvas %.3f submit total %.3f p95 %.3f GPU %.3f wait %.3f ms UI bytes %d vector bytes %d draws %d\n",
			j == 3 ? "disabled" : j == 2 ? "fills" : "maps",z,cpu[16],submit[16],submit[30],gpu[16],wait[16],r.profile.ui_bytes,r.profile.stroke_bytes+r.profile.vector_bytes,r.profile.vector_draws)
	}
}

when #config(INSTRUCTION_PROFILE,false) {
	@(test)
	profile_instruction_arrows :: proc(t: ^testing.T) {
		a: App_State
		if !testing.expect(t,app_init(&a,true,0,nil,nil,".build/out",context.allocator)) { return }
		defer app_destroy(&a)
		if !testing.expect(t,render_init_headless(&a.renderer,1280,720,&a.ui.font)) { return }
		_ = app_execute_command(&a,Cmd_Switch_Studio{.Instructions})
		s := &a.instr
		area := Rect{0,0,1280,720}
		s.board.zoom = 1
		resize(&s.objects,1000)
		for selected in ([2]bool{false,true}) {
			for &o,i in s.objects {
				o = {id=u32(i+1),kind=.Arrow,pos={20+f64(i%10)*110,20+f64(i/10)*30}}
				if selected { s.selected[instr_object_id(o)] = true }
			}
			for y in ([2]f64{-10000,0}) {
				cpu: [21]f64
				for j in -4..<len(cpu) {
					free_all(context.temp_allocator)
					k3_frame_begin(&a.k3,a.allocator)
					ui_begin_frame(&a.ui,{viewport_w=1280,viewport_h=720})
					s.board.pan = {f64(j),y}
					start := timer_start()
					instr_canvas(&a,0,area)
					if j >= 0 { cpu[j] = timer_elapsed_ms(start) }
					scene := Render_Scene_Params{canvas=area,k3=&a.k3,ui_draw_list=&a.ui.draw_list}
					render_draw_frame(&a.renderer,&scene)
				}
				slice.sort(cpu[:])
				p := a.renderer.profile
				fmt.printf("1000 arrows y=%.0f selected=%v build median %.3f ms, draws %d, UI %d B, vectors %d B\n",
					y,selected,cpu[10],p.vector_draws,p.ui_bytes,p.vector_bytes+p.stroke_bytes)
			}
		}
	}
}
