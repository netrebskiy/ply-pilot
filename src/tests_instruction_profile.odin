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
	for mode in ([]string{"orbit-off","orbit-on","part","visibility","rope","long-rope","duplicate-rope"}) {
		if mode == "duplicate-rope" {
			// Leave the long rope stationary while duplicating a single span.
			run(&a,{action=.Rope})
			run(&a,{action=.Duplicate_Objects,keep=true})
		}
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
		ok := app_execute_command(&a,Cmd_Instr_PDF{path=fmt.tprintf("profile-%d.pdf",dpi),dpi=dpi})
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

// Run against an existing assembly in memory. Only the destination is drawn.
when #config(INSTRUCTION_PROFILE,false) {
	@(test)
	profile_step_copy_project :: proc(t: ^testing.T) {
		path := os.get_env("PLY_PROFILE_COPY",context.temp_allocator)
		if path == "" { return }
		a: App_State
		if !app_init(&a,true,1) { return }
		defer app_destroy(&a)
		defer free_all(context.temp_allocator)
		if !testing.expect(t,app_execute_command(&a,Cmd_Load_Project{path=path})) { return }
		_ = app_execute_command(&a,Cmd_Switch_Studio{.Instructions})
		s,r := &a.instr,&a.renderer
		if instr_draft(s) { _ = app_execute_command(&a,Cmd_Instr{action=.New_Step}) }
		_ = app_execute_command(&a,Cmd_Instr{action=.Duplicate})
		dest := s.active-1
		_ = app_execute_command(&a,Cmd_Instr{action=.Select,id=s.views[dest].id})
		_ = app_execute_command(&a,Cmd_Select_Part{0,false})
		_ = app_execute_command(&a,Cmd_Select_Part{1,true})
		if !testing.expect(t,render_init_headless(r,960,540)) { return }
		pixels := make([]u8,960*540*4)
		defer delete(pixels)
		area := Rect{0,0,960,540}
		fmt.printf("Project %d bodies, %d selected, %d views, %d details\n",len(s.keys),app_selected_part_count(&a),len(s.views),len(s.details))
		for i in 0 ..< 4 {
			free_all(context.temp_allocator)
			_ = app_execute_command(&a,Cmd_Instr{action=.Color,text=i%2 == 0 ? "113399" : "aa5533"})
			start := timer_start()
			_ = app_execute_command(&a,Cmd_Instr{action=.Copy_Selected})
			elapsed := timer_elapsed_ms(start)
			scene := app_build_render_params(&a,nil,&a.ui.draw_list)
			scene.canvas = area
			scene.tiles = []View_3D{instr_tile(&a,dest,area)}
			render_draw_frame(r,&scene)
			if !render_read_image(r,"","",pixels) { return }
			fmt.printf("Copy with history %.3f ms, destination frame scene %d bytes, ropes %d bytes\n",elapsed,r.profile.scene_bytes,r.profile.rope_bytes)
		}
	}
}

when #config(INSTRUCTION_PROFILE,false) {
	@(test)
	profile_step_geometry :: proc(t: ^testing.T) {
		for n in ([]int{2,10000}) {
			a: App_State
			if !testing.expect(t,app_init(&a,true,0,nil,nil,".build/out",context.allocator)) { return }
			defer app_destroy(&a)
			defer free_all(context.temp_allocator)
			b: BRP0_Builder
			brep_builder_init(&b,context.temp_allocator)
			for i in 0..<n {
				brep_append_plate_body(&b,"Plate",{60*f64(i%100),60*f64(i/100),0},36,42,6,6,{},4)
			}
			if !testing.expect(t,app_execute_command(&a,Cmd_Ingest_Buffer{brep_builder_serialize(&b,context.temp_allocator),"plates"})) { return }
			_ = app_execute_command(&a,Cmd_Switch_Studio{.Instructions})
			_ = app_execute_command(&a,Cmd_Instr{action=.New_Step})
			_ = app_execute_command(&a,Cmd_Instr{action=.Top})
			_ = app_execute_command(&a,Cmd_Select_Part{0,false})
			r,s := &a.renderer,&a.instr
			if !testing.expect(t,render_init_headless(r,960,540)) { return }
			area := Rect{0,0,960,540}
			a.ui.has_design_rect,a.ui.design_rect = true,area
			cam := instr_camera(s,instr_work_view(&a))
			cam.target,cam.distance = {48,21,0},100
			vp,_,_,_ := camera_view_proj(instr_viewport_camera(instr_work_view(&a),area),960.0/540)
			origin := camera_project_point(vp,area,{0,0,6})
			dest := camera_project_point(vp,area,{96,42,6})
			other := camera_project_point(vp,area,{60,42,6})
			edge := camera_project_point(vp,area,{78,0,6})
			pixels := make([]u8,960*540*4)
			defer delete(pixels)
			scene := app_build_render_params(&a,nil,&a.ui.draw_list)
			render_draw_frame(r,&scene)
			for mode in ([]Instr_Mode{.Rotate,.Move}) {
				_ = instr_edit_begin(&a,{mode=mode})
				instr_edit_key(&a,{vk='C'})
				if mode == .Move { instr_edit_input(&a,{mouse_pos=origin,mouse_left_dn=true}) }
				pick,submit,total: [32]f64
				upload := 0
				for i in -4..<len(total) {
					free_all(context.temp_allocator)
					k3_frame_begin(&a.k3,a.allocator)
					ui_begin_frame(&a.ui,{viewport_w=960,viewport_h=540})
					a.ui.has_design_rect,a.ui.design_rect = true,area
					r.profile.scene_bytes = 0
					start := timer_start()
					p := mode == .Move ? (i&1 == 0 ? dest : other)+Vec2{0,1} : edge+Vec2{f32(i&1),-1}
					instr_edit_input(&a,{mouse_pos=p})
					if r.pick_pending {
						_,_ = render_read_pick(r,false)
						instr_edit_input(&a,{mouse_pos=p})
					}
					resolved := timer_elapsed_ms(start)
					if !testing.expect(t,s.edit.feature.found && (mode == .Rotate || s.edit.modified),fmt.tprintf("%v %v %v",mode,p,s.edit.pick)) { return }
					upload = r.profile.scene_bytes
					instr_axis_guide(&a,area)
					scene = app_build_render_params(&a,nil,&a.ui.draw_list)
					render_draw_frame(r,&scene)
					sent := timer_elapsed_ms(start)
					upload += r.profile.scene_bytes
					if !render_read_image(r,"","",pixels) { testing.expect(t,false); return }
					if i >= 0 { pick[i],submit[i],total[i] = resolved,sent,timer_elapsed_ms(start) }
				}
				slice.sort(pick[:])
				slice.sort(submit[:])
				slice.sort(total[:])
				fmt.printf("%v n=%d software=%v pick+resolve %.3f submit %.3f frame median/p95 %.3f/%.3f ms coedges=%d overrides=%d indices=%d upload=%d B\n",
					mode,n,r.software,pick[16],submit[16],total[16],total[30],s.edit.feature.visited,len(s.edit.overrides),r.mesh_index_count,upload)
				instr_edit_end(s,false)
			}
		}
	}
}

when #config(INSTRUCTION_PROFILE,false) {
	@(test)
	profile_instance_move :: proc(t: ^testing.T) {
		for counts in ([][3]int{{4,0,0},{4,9996,0},{4,9996,1},{10000,0,0}}) {
			a: App_State
			if !testing.expect(t,app_init(&a,true,0,nil,nil,".build/out",context.allocator)) { return }
			defer app_destroy(&a)
			defer free_all(context.temp_allocator)
			raw := instance_move_sample(counts[0],counts[1],counts[2]!=0)
			if !testing.expect(t,app_execute_command(&a,Cmd_Ingest_Buffer{raw,"linked"})) { return }
			_ = app_execute_command(&a,Cmd_Switch_Studio{.Instructions})
			_ = app_execute_command(&a,Cmd_Instr{action=.New_Step})
			_ = app_execute_command(&a,Cmd_Select_Part{0,false})
			r,s := &a.renderer,&a.instr
			if !testing.expect(t,render_init_headless(r,960,540)) { return }
			area := Rect{0,0,960,540}
			a.ui.has_design_rect,a.ui.design_rect = true,area
			cam := instr_camera(s,instr_work_view(&a))
			cam.target,cam.distance = {48,48,0},145
			pixels := make([]u8,960*540*4)
			defer delete(pixels)
			scene := app_build_render_params(&a,nil,&a.ui.draw_list)
			render_draw_frame(r,&scene)
			setup := timer_start()
			_ = instr_edit_begin(&a,{mode=.Move})
			begin := timer_elapsed_ms(setup)
			instr_edit_key(&a,{vk='G'})
			expand := timer_elapsed_ms(setup)-begin
			edit,submit,total: [32]f64
			for i in -6..<len(total) {
				free_all(context.temp_allocator)
				k3_frame_begin(&a.k3,a.allocator)
				ui_begin_frame(&a.ui,{viewport_w=960,viewport_h=540})
				a.ui.has_design_rect,a.ui.design_rect = true,area
				start := timer_start()
				instr_edit_input(&a,{mouse_pos={f32(20+i),12}})
				moved := timer_elapsed_ms(start)
				scene = app_build_render_params(&a,nil,&a.ui.draw_list)
				render_draw_frame(r,&scene)
				sent := timer_elapsed_ms(start)
				if !render_read_image(r,"","",pixels) { testing.expect(t,false); return }
				if i >= 0 { edit[i],submit[i],total[i] = moved,sent,timer_elapsed_ms(start) }
			}
			slice.sort(edit[:])
			slice.sort(submit[:])
			slice.sort(total[:])
			fmt.printf("GG bodies=%d affected=%d scatter=%d software=%v G %.4f expand %.4f edit median/p95 %.4f/%.4f submit %.3f frame median/p95 %.3f/%.3f ms indices=%d scene upload=%d B\n",
				len(s.keys),len(s.edit.overrides),counts[2],r.software,begin,expand,edit[16],edit[30],submit[16],total[16],total[30],r.mesh_index_count,r.profile.scene_bytes)
			instr_edit_end(s,false)
		}
	}
}

when #config(CALLOUT_PROFILE,false) {
	@(test)
	profile_auto_callouts :: proc(t: ^testing.T) {
		a: App_State
		if !testing.expect(t,app_init(&a,true,0,nil,nil,".build/out",context.allocator)) { return }
		defer app_destroy(&a)
		defer free_all(context.temp_allocator)
		for cmd in ([]Command{Cmd_Ingest_Buffer{instance_move_sample(10000,0),"brackets"},Cmd_Select_All_Parts{},Cmd_Send_Flat{}}) {
			if !testing.expect(t,app_execute_command(&a,cmd)) { return }
		}
		vs := &a.vector_space
		for &it in vs.items { if it.kind == .Part { it.pos_mm = {12,12} } }
		vector_space_recompute_ids(vs)
		for cmd in ([]Command{Cmd_Switch_Studio{.Instructions},Cmd_Instr{action=.Deselect},Cmd_Instr{action=.Frame},Cmd_Instr{action=.New_Step}}) {
			if !testing.expect(t,app_execute_command(&a,cmd)) { return }
		}
		// A loose frame can grow beyond the paper for the sparse measurement.
		for scale in ([2]f64{1,5000}) {
			a.instr.views[0].page = 0
			a.instr.views[0].scale = scale
			for run in 0..<2 {
				free_all(context.temp_allocator)
				profile_surfaces,profile_triangles,profile_mask_triangles = 0,0,0
				start := timer_start()
				ok := app_execute_command(&a,Cmd_Instr{action=.Auto_Callouts})
				ms := timer_elapsed_ms(start)
				testing.expect(t,ok)
				fmt.printf("scale %v run %d %.3f ms, %d surfaces %d anchor triangles %d mask triangles, %s\n",scale,run,ms,profile_surfaces,profile_triangles,profile_mask_triangles,string(a.last_status[:a.last_status_len]))
			}
			testing.expect(t,app_execute_command(&a,Cmd_Undo{}))
		}
	}
}
