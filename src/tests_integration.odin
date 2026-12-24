package main

import "core:fmt"
import deflate "core:compress/deflate"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"
import "core:sys/windows"
import "core:c"
import "core:mem"
import stbi "vendor:stb/image"
import "base:intrinsics"

@(test)
test_profiler_history :: proc(t: ^testing.T) {
	app: App_State
	if !testing.expect(t,app_init(&app,true,4,nil,nil,"build",context.allocator)) { return }
	defer app_destroy(&app)
	p := &app.profiler
	for i in 0 ..< len(p.history)+3 {
		profile_begin(p,timer_start())
		p.sample.candidates = i
		profile_record(&app,{},false)
	}
	n := p.count
	testing.expect(t,app_execute_command(&app,Cmd_Profiler{action=.Inspect,age=2}))
	profile_record(&app,{},false)
	testing.expect(t,p.frozen && p.count == n && p.history[(n-1-p.age)%len(p.history)].candidates == n-3)
	testing.expect(t,app_execute_command(&app,Cmd_Profiler{action=.Freeze}))
	profile_record(&app,{},false)
	testing.expect(t,!p.frozen && p.age == 0 && p.count == n+1)
}

@(test)
integration_step_visible_selection :: proc(t: ^testing.T) {
	r: D3D11_Renderer
	if !testing.expect(t,render_init_headless(&r,160,160)) { return }
	defer render_destroy(&r)
	snap := Render_Snapshot{generation=1}
	faces := [2]BRP0_Face{{body_id=0},{body_id=1}}
	verts: [6]BRP0_Mesh_Vertex
	indices := [6]u32{0,1,2,3,4,5}
	for i in 0..<2 {
		for pt,j in ([3]Vec3{{-30,-30,0},{30,-30,0},{-30,30,0}}) {
			verts[3*i+j] = {pos={pt.x,pt.y,-f32(i)},normal={0,0,1},face_id=u32(i),body_id=u32(i)}
		}
	}
	snap.model.faces,snap.model.mesh_verts,snap.model.mesh_indices = faces[:],verts[:],indices[:]
	poses: [2]Instr_Pose_GPU
	for &pose in poses { pose.rotation.w = 1 }
	flags: [2]u32
	p := Render_Scene_Params{curr_snap=&snap,design_rect={16,16,144,144},poses=poses[:],curr_body_flags=flags[:],
		cam={distance=100,has_basis=true,basis_right={1,0,0},basis_up={0,1,0},basis_fwd={0,0,-1}}}
	hits: [2]u8
	testing.expect(t,render_view_box(&r,&p,{16,16,144,144},false,hits[:]) && hits == {1,0})
	for hidden in 0..<2 {
		if hidden == 1 { flags[0] = BODY_FLAG_HIDDEN }
		hits = {}
		testing.expect(t,render_view_box(&r,&p,{48,96,56,104},true,hits[:]) && hits[0] == u8(1-hidden) && hits[1] == 1)
		id,ok := render_pick_face(&r,&snap,p.cam,p.design_rect,50,100,flags[:],false,poses[:])
		testing.expect(t,ok && id == u32(hidden))
		hits = {}
		testing.expect(t,render_view_box(&r,&p,{48,96,56,104},false,hits[:]) && hits[hidden] == 3)
		hits = {}
		testing.expect(t,render_view_box(&r,&p,{104,48,112,56},true,hits[:]) && hits == {})
	}
	// At x=35.5 the inclined surface is just in front of the flat one.
	// A slope bias of 1.5 pixels pushes it behind the rear triangle.
	flags[0] = 0
	verts[1].pos.z = -60
	snap.generation += 1
	id,ok := render_pick_face(&r,&snap,p.cam,p.design_rect,35,100,flags[:],false,poses[:])
	testing.expect(t,ok && id == 0)
	hits = {}
	testing.expect(t,render_view_box(&r,&p,{35,96,36,104},true,hits[:]) && hits == {1,1})
	id,ok = render_pick_face(&r,&snap,p.cam,p.design_rect,40,100,flags[:],false,poses[:])
	testing.expect(t,ok && id == 1)
	// Arrange has no step poses. Exercise the next word of the selection bitset.
	for &vertex in verts[3:] { vertex.body_id = 32 }
	faces[1].body_id = 32
	snap.generation += 1
	body_flags: [33]u32
	p.poses,p.curr_body_flags = nil,body_flags[:]
	all: [33]u8
	testing.expect(t,render_view_box(&r,&p,{48,96,56,104},true,all[:]) && all == {0=1,32=1})
}

@(test)
integration_mesh_ownership :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	raw := brep_build_sample_plate(allocator=context.temp_allocator)
	m,err := brep_load_from_bytes(raw)
	if !testing.expect(t,err == .None) { return }
	f := m.faces[1]
	start := f.mesh_index_start
	m.mesh_indices[start+1] = 0 // In range, but belongs to face zero.
	m.mesh_verts[m.mesh_indices[start+3]].body_id = 42
	expected := make([dynamic]u32,context.temp_allocator)
	for i := 0; i < len(m.mesh_indices); i += 3 {
		tri := m.mesh_indices[i:][:3]
		valid := true
		for k in tri {
			if m.mesh_verts[k].body_id != 0 || i == int(start) { valid = false }
		}
		if valid { append(&expected,..tri) }
	}
	snap,e := snapshot_create_from_bytes(raw,1,"ownership",borrow=true)
	if !testing.expect(t,e == .None) { return }
	defer snapshot_destroy(snap)
	testing.expect(t,len(expected) < len(m.mesh_indices))
	testing.expect(t,mem.compare(mem.slice_to_bytes(snap.model.mesh_indices),mem.slice_to_bytes(expected[:])) == 0)
	testing.expect(t,m.mesh_indices[start+1] == 0 && m.faces[1] == f)
}

@(test)
integration_instruction_artifact :: proc(t: ^testing.T) {
	when #config(ART_CHECK,false) {
		defer free_all(context.temp_allocator)
		a: App_State
		if !testing.expect(t,app_init(&a,true,1,nil,nil,".build/out",context.allocator)) { return }
		defer app_destroy(&a)
		if !testing.expect(t,app_execute_command(&a,Cmd_Load_Project{path="artifact.plyp"})) { return }
		testing.expect(t,app_execute_command(&a,Cmd_Switch_Studio{.Instructions}))
		s := &a.instr
		for v,i in s.views {
			if instr_number(s,i).step == 9 { testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.Activate_Step,id=v.id})); break }
		}
		snap := app_get_snapshot(&a)
		m := &snap.model
		testing.expect(t,instr_visible(s,snap,0) && !instr_visible(s,snap,45) && !instr_visible(s,snap,46) && !instr_visible(s,snap,74))
		testing.expect(t,app_execute_command(&a,Cmd_Render_PNG{"artifact.png",1600,900,""}))
		// The stray triangles crossed this empty region below the three rails.
		bytes,err := os.read_entire_file(".build/out/artifact.png",context.temp_allocator)
		if !testing.expect(t,err == nil) { return }
		w,h,channels: c.int
		image := stbi.load_from_memory(raw_data(bytes),c.int(len(bytes)),&w,&h,&channels,4)
		if !testing.expect(t,image != nil) { return }
		defer stbi.image_free(image)
		if !testing.expect(t,w == 1600 && h == 900) { return }
		rail,streak := 0,0
		for y in 200..<760 {
			for x in 330..<820 {
				if image[4*(1600*y+x)] < 100 { continue }
				if y < 500 { rail += 1 }
				if y > 620 && x > 680 { streak += 1 }
			}
		}
		testing.expect(t,rail > 500 && streak == 0)
		count := 0
		for f,i in m.faces {
			for k in m.mesh_indices[f.mesh_index_start:][:f.mesh_index_count] {
				v := m.mesh_verts[k]
				if !testing.expect(t,v.body_id == f.body_id && int(v.face_id) == i) { return }
				count += 1
			}
		}
		testing.expect(t,count == len(m.mesh_indices) && count > 0)
	}
}

@(test)
integration_instruction_atake :: proc(t: ^testing.T) {
	when #config(ATAKE_CHECK,false) {
		defer free_all(context.temp_allocator)
		a: App_State
		if !testing.expect(t,app_init(&a,true,1,nil,nil,".build/out",context.allocator)) { return }
		defer app_destroy(&a)
		if !testing.expect(t,app_execute_command(&a,Cmd_Load_Project{path="atake-check.plyp"})) { return }
		s := &a.instr
		if !testing.expect(t,len(s.views) >= 10) { return }
		for v,i in s.views {
			if instr_number(s,i).step == 10 { testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.Activate_Step,id=v.id})); break }
		}
		snap := app_get_snapshot(&a)
		m := &snap.model
		if !testing.expect(t,s.active == 9 && len(snap.material_coords) == len(m.mesh_verts) && len(snap.plate_frames) == len(m.bodies)) { return }
		expected := []int{3,4,102,127,138,213,273,275,281,283,290,305,306,308,314,317}
		visible := 0
		for b,i in m.bodies {
			if !instr_visible(s,snap,i) { continue }
			if !testing.expect(t,visible < len(expected) && expected[visible] == i) { return }
			visible += 1
			plate := snap.plate_frames[i]
			rolled := i == 273 || i == 275 || i == 283 || i == 290
			if !rolled && !testing.expect(t,abs(plate.origin.w-3.175) < 0.001,fmt.tprintf("missing plate %d",i)) { continue }
			missing,wrong,skins,cuts := 0,0,0,0
			for f in m.faces[b.face_start:][:b.face_count] {
				for k in m.mesh_indices[f.mesh_index_start:][:f.mesh_index_count] {
					v := m.mesh_verts[k]
					if rolled {
						c := snap.material_coords[k]
						if c.w == 0 { missing += 1; continue }
						// Independently identified veneer faces, including both tangents and mirrored arcs.
						skin := false
						switch v.face_id {
						case 19236,19239,19249,19250,19251,19252,19316,19317,19319,19338,19341,19344,
						     19492,19504,19505,19506,19691,19694,19704,19705,19706,19707: skin = true
						}
						if (c.w < 0) != skin || !(c.z >= 0 && c.z <= 1) || skin && min(c.z,1-c.z) > 0.001 { wrong += 1 }
						if skin { skins += 1 } else { cuts += 1 }
					} else {
						n := Vec3{plate.axis.x,plate.axis.y,plate.axis.z}
						p := v.pos-Vec3{plate.origin.x,plate.origin.y,plate.origin.z}
						depth := p.x*n.x+p.y*n.y+p.z*n.z
						if depth < -0.001 || depth > 3.176 { wrong += 1 }
						if abs(v.normal.x*n.x+v.normal.y*n.y+v.normal.z*n.z) > 0.9999 { skins += 1 } else { cuts += 1 }
					}
				}
			}
			fmt.println("body",i,"missing",missing,"wrong",wrong,"skin",skins,"cut",cuts)
			testing.expect(t,missing == 0 && wrong == 0 && skins > 0 && cuts > 0)
		}
		testing.expect(t,visible == len(expected))

		// Replay the worker math in isolation, comparing each mapped vertex with
		// the published snapshot. Include face discovery on every repetition.
		indices := make([dynamic]u32,context.temp_allocator)
		for v,k in m.mesh_verts {
			switch v.body_id {
			case 273,275,283,290: append(&indices,u32(k))
			}
		}
		skins := make([][]Rolled_Skin,len(m.bodies),context.temp_allocator)
		for reps in ([2]int{1,32}) {
			mismatches := 0
			start := timer_start()
			for _ in 0 ..< reps {
				for i in expected {
					body := m.bodies[i]
					ca := snap.comp_analysis[body.component_idx]
					if instr_plate_frame(m,body,ca) != snap.plate_frames[i] { mismatches += 1 }
					if i == 273 || i == 275 || i == 283 || i == 290 { skins[i] = rolled_skins(m,body,ca.thickness_mm) }
				}
				for k in indices {
					v := m.mesh_verts[k]
					if rolled_material_vertex(v,skins[v.body_id]) != snap.material_coords[k] { mismatches += 1 }
				}
			}
			fmt.printf("Step 10, %d rolled vertices, %d runs, %.3f ms/run\n",len(indices),reps,timer_elapsed_ms(start)/f64(reps))
			testing.expect(t,mismatches == 0)
		}
		testing.expect(t,app_execute_command(&a,Cmd_Render_PNG{"atake-step.png",1600,900,""}))
		testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.Frame}))
		testing.expect(t,app_execute_command(&a,Cmd_Render_PNG{"atake-framed.png",2280,1280,""}))
		testing.expect(t,app_execute_command(&a,Cmd_Toggle_Markings{}))
		testing.expect(t,app_execute_command(&a,Cmd_Render_PNG{"atake-material.png",1600,900,""}))
	}
}

@(test)
test_instruction_stock :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	// The largest wall is a cut. The second occurrence is rotated.
	faces := [6]BRP0_Face{
		{normal={0,0,1}}, {normal={0,0,-1},origin={0,0,-3}}, {normal={1,0,0},area=99},
		{normal={1,0,0}}, {normal={-1,0,0},origin={-3,0,0}}, {normal={0,0,1},area=99},
	}
	bodies := [2]BRP0_Body{{face_count=3},{face_count=3,face_start=3}}
	m := BRP0_Model{faces=faces[:],bodies=bodies[:]}
	frame := instr_plate_frame(&m,bodies[1],{lay_flattable=true,thickness_mm=3,default_front_face=0,default_back_face=1})
	testing.expect(t,frame.origin.w == 3 && frame.axis.x == -1)

	// A tangent at x=10 followed by a second radius. No flat pattern.
	verts := [6]BRP0_Mesh_Vertex{
		{pos={10,0,0},normal={1,0,0}}, {pos={0,10,0},normal={0,1,0}},
		{pos={8,0,0},normal={-1,0,0}},
		{pos={0,10,0},normal={0,1,0}}, {pos={-20,-10,0},normal={-1,0,0}},
		{pos={0,8,0},normal={0,-1,0}},
	}
	idx := [6]u32{0,1,2,3,4,5}
	m.mesh_verts,m.mesh_indices = verts[:],idx[:]
	for &f,i in faces[:4] {
		f = {surface_type=1,normal={0,0,1},mesh_index_start=u32((3*i+1)/2),mesh_index_count=i%2 == 0 ? 2 : 1}
		if i >= 2 { f.origin = {0,-10,0} }
	}
	testing.expect(t,len(rolled_skins(&m,{face_count=1},0)) == 0)
	skins := rolled_skins(&m,{face_count=4},0)
	if !testing.expect(t,len(skins) == 2) { return }
	for pt in ([]Vec3{{9,-12,0},{9,0,0},{0,9,0},{-19,-10,0}}) {
		c := rolled_material_vertex({pos=pt,normal={0,0,1}},skins)
		testing.expect(t,c.w == 1 && abs(c.z-0.5) < 1e-5)
	}
	testing.expect(t,rolled_material_vertex({pos={10,-12,0},normal={1,0,0}},skins).w == -1)
}

@(test)
test_instruction_alpha :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	r: Instr_Raster
	defer instr_raster_destroy(&r)
	print := Instr_Print{paper=[]Instr_Object{{kind=.Page}},dpi=10}
	if !testing.expect(t,instr_raster_create(&r,&print)) { return }
	// Two covered pixels, then untouched page. Preserve white paint as opaque.
	pixels := [2][4]u8{{255,255,255,255},{128,0,0,128}}
	instr_raster_blit(&r,{},0,-r.height,2,1,mem.slice_to_bytes(pixels[:]))
	job := Export_Job{path=".build/instruction-alpha.png"}
	if !testing.expect(t,instr_raster_write(&r,&job)) { return }
	bytes,err := os.read_entire_file(job.path,context.temp_allocator)
	if !testing.expect(t,err == nil) { return }
	w,h,channels: c.int
	image := stbi.load_from_memory(raw_data(bytes),c.int(len(bytes)),&w,&h,&channels,4)
	if !testing.expect(t,image != nil) { return }
	defer stbi.image_free(image)
	testing.expect(t,image[0] == 255 && image[3] == 255 && image[4] == 255 && image[7] == 128 && image[11] == 0)
}

test_instruction_touch_input :: proc(win: ^Win32_Platform) {
	win32_accumulate_touch(win,false,0.75,0)
	win32_accumulate_touch(win,true,0.5,0)
	win32_accumulate_touch(win,false,0.25,windows.MK_SHIFT)
	win32_accumulate_touch(win,false,0.125,windows.MK_CONTROL)
}

@(test)
test_portable_settings :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	dir, err := os.make_directory_temp(".build", "portable-*", context.temp_allocator)
	if !testing.expect(t, err == nil) { return }
	defer os.remove(dir)
	normal, ok := last_project_path(dir, "profile")
	testing.expect(t, ok && normal == `profile\PlyPilot\last_project.txt`)
	marker := fmt.tprintf("%s/portable.ini", dir)
	if !testing.expect(t, os.write_entire_file(marker, nil) == nil) { return }
	defer os.remove(marker)
	portable, valid := last_project_path(dir, "")
	expected, join_err := filepath.join({dir, "settings", "last_project.txt"}, context.temp_allocator)
	testing.expect(t, valid && join_err == nil && portable == expected)
}

expect_instruction_action :: proc(s: ^Scenario,action: Instr_Action,loc := #caller_location) {
	for item in app_build_palette_items(&s.app) {
		if c,ok := item.cmd.(Cmd_Instr); ok && c.action == action { return }
	}
	testing.expect(s.t,false,fmt.tprintf("Missing palette action %v",action),loc=loc)
}

expect_property_inspector :: proc(s: ^Scenario) {
	pid,_,ok := panel_find_view(s.app.panels,.Inspector)
	if !testing.expect(s.t,ok) { return }
	root := ui_box_lookup_or_create(&s.app.ui,fnv64a_str(fmt.tprintf("insp_sc_%d",pid)))
	if !testing.expect(s.t,root.first != nil,"Inspector must show properties") { return }
	check :: proc(t: ^testing.T,b: ^UI_Box) {
		for child := b.first; child != nil; child = child.next {
			switch child.label {
			case "ALIGN","COMBINE PATHS","Send Flat","Detect Tabs, Slots and Notches","Hide","Isolate",
			     "Add Effect","Clear exclusions","Warp Group","Remove artwork","Select Flat Side",
			     "Bind to component","Unbind","Select all","Delete":
				testing.expect(t,false,child.label)
			}
			check(t,child)
		}
	}
	check(s.t,root)
}

Scenario :: struct {
	t:   ^testing.T,
	app: App_State,
}

scenario_begin :: proc(s: ^Scenario, t: ^testing.T, dir: string, http := false) -> bool {
	s.t = t
	if !testing.expect(t, os.make_directory_all(dir) == nil, dir) { return false }
	// Port zero requests a real listener. Other scenarios need no networking.
	return testing.expect(t, app_init(&s.app, true, http ? 0 : 1, out_dir = dir))
}

scenario_end :: proc(s: ^Scenario, path: string, items, bodies, faces: int) {
	defer free_all(context.temp_allocator)
	defer app_destroy(&s.app)
	if testing.failed(s.t) { return }
	testing.expect(s.t, dump_state_json(&s.app, path))
	testing.expect_value(s.t, vector_space_total_count(&s.app.vector_space), items)
	snap := app_get_snapshot(&s.app)
	testing.expect_value(s.t, snap == nil ? 0 : len(snap.model.bodies), bodies)
	testing.expect_value(s.t, snap == nil ? 0 : len(snap.model.faces), faces)
}

step :: proc(s: ^Scenario, cmd: Command, loc := #caller_location) {
	if testing.failed(s.t) { return }
	defer free_all(context.temp_allocator)
	if testing.expect(s.t, app_execute_command(&s.app, cmd), "Command failed", loc = loc) {
		testing.expect(s.t, verify_invariants(&s.app), "Invariant failed", loc = loc)
	}
}

// Exercise the public CLI for compound gestures, HTTP ingest and its built-in checks.
cli :: proc(s: ^Scenario, line: string, loc := #caller_location) {
	if testing.failed(s.t) { return }
	defer free_all(context.temp_allocator)
	if testing.expect(s.t, headless_exec_line(&s.app, int(loc.line), line), line, loc = loc) {
		testing.expect(s.t, verify_invariants(&s.app), "Invariant failed", loc = loc)
	}
}

@(test)
integration_context_controls :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/context") { return }
	defer scenario_end(&s,".build/context.json",2,0,0)
	app := &s.app
	app.ui.has_vector_rect,app.ui.vector_rect = true,{0,0,500,500}
	key :: proc(app: ^App_State,ev: UI_Key_Event) {
		app_process_keyboard(app,{mouse_pos={50,50},key_count=1,keys={0=ev}})
		_ = app_drain_commands(app)
	}
	key(app,{vk='2',shift=true})
	testing.expect_value(t,app.draw.tool,Draw_Tool.Nodes)
	key(app,{vk='3'})
	testing.expect_value(t,app.draw.mode,3)
	key(app,{vk='3',shift=true})
	testing.expect(t,app.draw.parts_only && app.draw.tool == .Off)
	key(app,{vk='1',shift=true})
	testing.expect(t,!app.draw.parts_only && app.draw.tool == .Off)
	key(app,{vk='Q'})
	key(app,{vk=VK_ESCAPE})
	testing.expect(t,!app.draw_pending && app.draw.tool == .Off)
	key(app,{vk=VK_TAB})
	key(app,{vk='Q'})
	key(app,{vk=VK_ESCAPE})
	testing.expect(t,!app.draw_pending && app.draw.tool == .Nodes)
	key(app,{vk=VK_TAB})
	key(app,{vk='Q'})
	key(app,{vk='F'})
	testing.expect_value(t,app.draw.tool,Draw_Tool.Profile)
	step(&s,Cmd_Draw{action=.Tool,tool=.Offset})
	app.offset_edit.active = true
	ui_text_input_set(&app.offset_edit.input,"1in/2")
	key(app,{vk=VK_RETURN})
	testing.expect(t,math.abs(app.draw.distance_mm-12.7) < 1e-8)
	app.offset_edit.active,app.offset_edit.original = true,app.draw.distance_mm
	ui_text_input_set(&app.offset_edit.input,"-1")
	key(app,{vk=VK_RETURN})
	testing.expect(t,app.offset_edit.active && math.abs(app.draw.distance_mm-12.7) < 1e-8)
	key(app,{vk=VK_ESCAPE})
	step(&s,Cmd_Draw{action=.Tool,tool=.Off})
	step(&s,Cmd_Open_Palette{kind=.Command})
	for item in app_build_palette_items(app) {
		testing.expect(t,!strings.contains(item.title,"Combine Paths") && !strings.contains(item.title,"Diff Mode"))
		if item.title == "New Tab" { palette_choose(app,item.cmd) }
	}
	_ = app_drain_commands(app)
	testing.expect_value(t,app.palette.kind,Palette_Kind.Add_Tab)
	key(app,{vk=VK_SPACE,ctrl=true,shift=true})
	testing.expect(t,app.kb_insert.active)
	key(app,{vk='D'})
	testing.expect(t,!app.kb_insert.active && verify_invariants(app))
	step(&s,Cmd_Switch_Studio{.Instructions})
	step(&s,Cmd_Open_Palette{kind=.Command})
	key(app,{char_rune='a',scan=30})
	testing.expect_value(t,ui_text_input_str(&app.palette.input),"a")
	key(app,{vk=VK_BACK,scan=14})
	key(app,{vk=VK_DOWN,scan=80})
	testing.expect(t,app.palette.input.len == 0 && app.palette.sel_idx == 1)
	key(app,{vk=VK_ESCAPE,scan=1})
	testing.expect(t,app.palette.kind == .None)
	step(&s,Cmd_Toggle_Pane_Search{panel_id=app.panels.focused})
	pane := &app.panels.nodes[app.panels.focused]
	key(app,{char_rune='b',scan=48})
	testing.expect_value(t,ui_text_input_str(&pane.search_input),"b")
	key(app,{vk=VK_BACK,scan=14})
	testing.expect_value(t,pane.search_input.len,0)
	key(app,{vk=VK_ESCAPE,scan=1})
	testing.expect(t,!pane.search_open)
	d := Effects{sets=make([dynamic]Effect,context.temp_allocator)}
	append(&d.sets,Effect{radius=1},Effect{radius=2})
	g := Effect_Group{members=make([dynamic]int,context.temp_allocator)}
	append(&g.members,0,1)
	testing.expect(t,effect_apply_edit(&d,g,{field=2,expressions={"$*2+1cm","",""}}))
	testing.expect(t,d.sets[0].radius == 12 && d.sets[1].radius == 14)
	testing.expect(t,!effect_apply_edit(&d,g,{field=2,expressions={"$/0","",""}}))
}

expect_curve :: proc(s: ^Scenario, index: int, a, b: Vec2_f64, loc := #caller_location) {
	if testing.failed(s.t) { return }
	if !testing.expect(s.t, index >= 0 && index < len(s.app.vector_space.curves), "Missing curve", loc = loc) { return }
	c := art_to_draw(&s.app.vector_space,&s.app.vector_space.curves[index])
	testing.expect(s.t, math.abs(c.a.x-a.x) <= 1e-6 && math.abs(c.a.y-a.y) <= 1e-6 &&
	                   math.abs(c.b.x-b.x) <= 1e-6 && math.abs(c.b.y-b.y) <= 1e-6, "Curve endpoints", loc = loc)
}

expect_plate_export :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	svg, svg_err := os.read_entire_file(".build/out/smoke/face_0.svg", context.temp_allocator)
	testing.expect(t, svg_err == nil && strings.contains(string(svg), `viewBox="0 0 120.000000 80.000000"`) &&
	                  strings.contains(string(svg), "A 15.000000 15.000000 0 0 0 120.000000 65.000000"))
	dxf, dxf_err := os.read_entire_file(".build/out/smoke/face_0.dxf", context.temp_allocator)
	data, _ := strings.replace_all(string(dxf), "\r\n", "\n", context.temp_allocator)
	testing.expect(t, dxf_err == nil && strings.contains(data, "40\n15.000000\n50\n270.000000\n51\n0.000000\n") &&
	                  strings.contains(data, "CIRCLE\n8\nINNER\n10\n60.000000\n20\n40.000000\n30\n0.0\n40\n14.000000\n"))
}

// Only the full build driver guarantees a freshly linked executable.
when #config(TEST_EXECUTABLE, false) {
	@(test)
	integration_portable_cli :: proc(t: ^testing.T) {
		defer free_all(context.temp_allocator)
		dir, err := os.make_directory_temp(".build", "cli-*", context.temp_allocator)
		if !testing.expect(t, err == nil) { return }
		defer os.remove_all(dir)
		exe := fmt.tprintf("%s\\PlyPilot.exe", dir)
		input := fmt.tprintf("%s/input.txt", dir)
		state := fmt.tprintf("%s/state.json", dir)
		if !testing.expect(t, os.copy_file(exe, "build/PlyPilot.exe") == nil) { return }
		if !testing.expect(t, os.write_entire_file(fmt.tprintf("%s/portable.ini", dir), nil) == nil) { return }
		replay := "load_sample plate_with_hole\nselect_face 0\noffset_face 0 4\n"
		if !testing.expect(t, os.write_entire_file(input, transmute([]u8)replay) == nil) { return }
		result, _, errors, run_err := os.process_exec({
			command = {exe, "--headless", input, "--dump-state", state, "--out-dir", dir},
		}, context.temp_allocator)
		if !testing.expect(t, run_err == nil && result.exit_code == 0, string(errors)) { return }
		data, read_err := os.read_entire_file(state, context.temp_allocator)
		testing.expect(t, read_err == nil && strings.contains(string(data), `"bbox_max_mm": [120.000000, 80.000000, 22.000000]`))
		testing.expect(t, os.is_dir(fmt.tprintf("%s/diagnostics/crashes", dir)))
	}
}

when #config(INTEGRATION, true) {
@(test)
integration_smoke :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s, t, ".build/out/smoke", true) { return }
	defer scenario_end(&s, ".build/state.json", 2, 1, 8)

	// Exercises: HTTP POST ingestion, BRP0 serialization, 2.5D thickness offset,
	// exact 2D SVG/DXF export, and offscreen D3D11 PNG rendering.

	// 1. Send serialized BRP0 design over HTTP POST to local ingest server
	cli(&s, "post_sample plate_with_hole")

	// 2. Save received BRP0 and verify zero-copy reload roundtrip
	step(&s, Cmd_Save_BRP0{"plate.brp0"})
	step(&s, Cmd_Load_File{".build/out/smoke/plate.brp0"})

	// 3. Select top planar face (Face #0), apply +4.0mm 2.5D thickness offset (18mm -> 22mm)
	step(&s, Cmd_Select_Face{face_id=0})
	step(&s, Cmd_Offset_Thickness{face_id = 0, delta_mm = 4.0})

	// 4. Export exact 2D SVG (Y-down sweep-flag inversion + cardinal viewBox) and DXF R12 (CCW arcs)
	step(&s, Cmd_Export_SVG{face_id = 0, out_path = "face_0.svg"})
	step(&s, Cmd_Export_DXF{face_id = 0, out_path = "face_0.dxf"})

	// 5. Position camera and render offscreen D3D11 PNG
	step(&s, Cmd_Set_Camera{40, 32, 400})
	step(&s, Cmd_Pan_Zoom_Vector{dpan_px = {0, 0}, wheel_delta = -5})
	step(&s, Cmd_Render_PNG{"preview.png", 800, 600, "tests/golden/preview.png"})
	step(&s, Cmd_Set_Font_Size{delta_px = 3})
	step(&s, Cmd_Render_PNG{"preview_large.png", 1920, 1080, "tests/golden/preview_large.png"})
	step(&s, Cmd_Set_Font_Size{delta_px = -3})

	// Check profiler command dispatch, partial batch flush and docked view rendering.
	step(&s, Cmd_Profiler{action=.Start})
	step(&s, Cmd_Open_View{panel_id = PANEL_NULL, view_kind = .Profiler})
	step(&s, Cmd_Render_PNG{"profiler.png", 1400, 900, ""})
	step(&s, Cmd_Profiler{action=.Stop})

	expect_plate_export(t)
}

@(test)
integration_workflow_update :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s, t, ".build/out/workflow_update") { return }
	defer scenario_end(&s, ".build/state_update.json", 4, 3, 24)

	// Exercises: Default 2-pane split (Design Space | Vector Space), multi-part selection,
	// Send Flat -> Vector Space, Panel Tree split/zoom/close invariants,

	// 1. Load unarranged 3-part cabinet assembly (v1)
	step(&s, Cmd_Load_Sample{"cabinet_v1"})

	// 2. Multi-select parts #0 (SidePanel_L) and #2 (BackBrace) and Send Flat -> Vector Space
	// (Arranged parts are hidden in Design Space; TopShelf remains visible in Design Space)
	step(&s, Cmd_Select_Part{0, false})
	step(&s, Cmd_Select_Part{2, true})
	step(&s, Cmd_Send_Flat{skip_non_flat = false})

	// 3. Verify Panel Tree split, zoom, unzoom, and collapse invariants
	step(&s, Cmd_Split_Panel{PANEL_NULL, .Down, .Versions})
	step(&s, Cmd_Toggle_Zoom_Panel{panel_id = PANEL_NULL})
	step(&s, Cmd_Toggle_Zoom_Panel{panel_id = PANEL_NULL})
	step(&s, Cmd_Close_Panel{panel_id = PANEL_NULL})

	// 4. Reload updated revision (cabinet_v2: SidePanel_L modified, TopShelf unchanged, BackBrace removed, MiddleDivider added)
	step(&s, Cmd_Load_Sample{"cabinet_v2"})
	step(&s, Cmd_Set_Camera{38, 30, 340})
	step(&s, Cmd_Render_PNG{"updated.png", 1280, 720, ""})

	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "vector_sheet.svg"})
	step(&s, Cmd_Export_DXF{face_id = max(u32), out_path = "vector_sheet.dxf"})
}

@(test)
integration_inspector :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/inspector") { return }
	a := &s.app
	defer free_all(context.temp_allocator)
	defer app_destroy(a)
	step(&s,Cmd_Load_Sample{"tab_slots"})
	step(&s,Cmd_Select_All_Parts{})
	step(&s,Cmd_Send_Flat{})
	step(&s,Cmd_Clear_Selection{})
	pid,tab,_ := panel_find_view(a.panels,.Joint_Features)
	below,_,_ := panel_find_view(a.panels,.BOM)
	step(&s,Cmd_Move_Tab{pid,tab,below,0})
	a.panels.nodes[pid].pct_of_parent = 0.36
	a.panels.nodes[below].pct_of_parent = 0.64
	cli(&s,"add_joint_set")
	cli(&s,"joint_filter 1 tabs")
	cli(&s,"joint_type 1 bump")
	cli(&s,"effect_name 1 Tab bumps")
	cli(&s,"fill_joints 1")
	cli(&s,"add_joint_set")
	cli(&s,"joint_filter 2 slots")
	cli(&s,"effect_name 2 Slot rounding")
	cli(&s,"fill_joints 2")
	a.fx.id = 1
	step(&s,Cmd_Select_Flat{3,false})
	step(&s,Cmd_Translate_Selected_Flats{delta_mm={-310.8,12}})
	a.notice = .Hidden
	step(&s,Cmd_Render_PNG{"panels.png",1340,624,""})
	if testing.failed(t) { return }
	input := UI_Input{viewport_w=1340,viewport_h=624,dt=0.016}
	info := fmt.tprintf("insp_pt_h_%d",pid)
	transform := fmt.tprintf("insp_tr_h_%d",pid)
	undo := a.undo_cursor
	test_click_box(a,input,info)
	testing.expect(t,ui_box_lookup_or_create(&a.ui,fnv64a_str(info)).collapsed)
	testing.expect(t,!ui_box_lookup_or_create(&a.ui,fnv64a_str(transform)).collapsed)
	test_click_box(a,input,fmt.tprintf("insp_pi_%d",pid))
	testing.expect(t,a.flat_face_select_active)
	step(&s,Cmd_Stop_Flat_Face_Select{cancel=true})
	testing.expect(t,!a.flat_face_select_active && a.undo_cursor==undo)
}

@(test)
integration_vector_space :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s, t, ".build/out/vector_space") { return }
	defer scenario_end(&s, ".build/state_vector.json", 9, 3, 23)

	// Exercises: Default Arrange workspace,
	// initial 12x12" Sheet A + Label A, Send Flat, Sheet duplication (B), Part duplication (AB1/AB2),
	// single-line stroke Part Label, Inspector selection, multi-color SVG/DXF export, and PNG render.

	// 1. Load 3-part cabinet assembly and Send Flat parts 0 and 2 onto Sheet A
	step(&s, Cmd_Load_Sample{"cabinet_v1"})
	step(&s, Cmd_Select_Part{0, false})
	step(&s, Cmd_Select_Part{2, true})
	step(&s, Cmd_Send_Flat{skip_non_flat = false})
	// New parts arrive outside sheets. Move them onto A explicitly.
	step(&s, Cmd_Select_Flat{3, false})
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "slot.svg"})
	step(&s, Cmd_Export_DXF{face_id = max(u32), out_path = "slot.dxf"})
	step(&s, Cmd_Select_Flat{3, false})
	step(&s, Cmd_Snap_Transform{origin = {0, 0}, target = {10, 20}})
	step(&s, Cmd_Snap_Transform{origin = {0, 0}, target = {0, 1}, reference = {1, 0}, rotate = true})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Select_Flat{3, false})
	step(&s, Cmd_Translate_Selected_Flats{delta_mm = {-310.8, 12}})
	step(&s, Cmd_Select_Flat{4, false})
	step(&s, Cmd_Translate_Selected_Flats{delta_mm = {-320.8, 12}})

	// Outside left edge and inside material.
	step(&s, Cmd_Clear_Selection{})
	step(&s, Cmd_Draw{action = .Auto_Select, filter = .Components})
	cli(&s, "draw expect_selected 2")
	step(&s, Cmd_Draw{action = .Auto_Select, filter = .Sheets})
	cli(&s, "draw expect_selected 0")
	step(&s, Cmd_Draw{action = .Auto_Select, filter = .Everything})
	cli(&s, "draw expect_selected 4")
	step(&s, Cmd_Draw{action = .Auto_Select, filter = .Text})
	cli(&s, "draw expect_selected 1")
	step(&s, Cmd_Clear_Selection{})
	step(&s, Cmd_Select_Flat{3, false})
	step(&s, Cmd_Draw{action = .Auto_Select, filter = .Everything})
	step(&s, Cmd_Draw{action = .Auto_Select, filter = .Components})
	cli(&s, "draw expect_selected 1")
	step(&s, Cmd_Clear_Selection{})
	step(&s, Cmd_Draw{action = .Auto_Select, filter = .Sheets})
	cli(&s, "draw expect_selected 1")
	step(&s, Cmd_Clear_Selection{})
	cli(&s, "expect_pick_mm 11 40 3")
	cli(&s, "expect_pick_mm 40 40 3")

	// Crossing inside hole, inside material, over hole edge, and over rounded corner.
	cli(&s, "box_select_mm 84 59 80 55 0")
	cli(&s, "box_select_mm 44 44 40 40 0")
	cli(&s, "box_select_mm 98 59 94 55 1")
	cli(&s, "box_select_mm 152 102 150 100 0")
	// Window must contain the entire profile. Crossing also includes enclosed profiles.
	cli(&s, "box_select_mm 10 10 151 104 0")
	cli(&s, "box_select_mm 10 10 154 104 1")
	cli(&s, "box_select_mm 154 104 10 10 1")

	// Three copies at offsets 0, 148, 598. Equal gaps move the middle
	// copy to 299. Grouping the close pair restores its original offset.
	step(&s, Cmd_Select_Flat{3, false})
	step(&s, Cmd_Duplicate_Selected_Flats{})
	step(&s, Cmd_Translate_Selected_Flats{delta_mm = {148, 0}})
	step(&s, Cmd_Duplicate_Selected_Flats{})
	step(&s, Cmd_Translate_Selected_Flats{delta_mm = {450, 0}})
	step(&s, Cmd_Select_Flat{3, false})
	step(&s, Cmd_Select_Flat{5, true})
	step(&s, Cmd_Select_Flat{6, true})
	cli(&s, "preview_spacing 1 x")
	step(&s, Cmd_Toggle_Spacing{})
	cli(&s, "expect_pick_mm 339 40 5")
	step(&s, Cmd_Toggle_Spacing{group = true})
	cli(&s, "expect_pick_mm 188 40 5")
	step(&s, Cmd_Toggle_Spacing{group = true})
	cli(&s, "expect_pick_mm 339 40 5")
	step(&s, Cmd_Cancel_Spacing{})
	cli(&s, "expect_pick_mm 188 40 5")
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Undo{})

	// Duplicate A with both parts and label. Verify history before export.
	step(&s, Cmd_Select_Flat{1, false})
	step(&s, Cmd_Duplicate_Selected_Flats{})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Redo{})

	// Inspect collapsed and expanded sheets, then preview X spacing and cancel.
	step(&s, Cmd_Select_Flat{1, false})
	step(&s, Cmd_Select_Flat{5, true})
	step(&s, Cmd_Edit_Selected{.Sheet_W, "$ + 2"})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Edit_Selected{.Sheet_W, "$ + 1\""})
	step(&s, Cmd_Render_PNG{"sheet_inspector.png", 1440, 820, ""})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Toggle_Vector_Branch{item_id = 1})
	step(&s, Cmd_Render_PNG{"sheet_collapsed.png", 1440, 820, ""})
	step(&s, Cmd_Toggle_Vector_Branch{item_id = 1})
	step(&s, Cmd_Select_Flat{3, false})
	step(&s, Cmd_Select_Flat{4, true})
	step(&s, Cmd_Render_PNG{"linked_parts.png", 1440, 820, ""})
	step(&s, Cmd_Select_Flat{4, true})
	step(&s, Cmd_Render_PNG{"linked_part.png", 1440, 820, ""})
	// The normal golden-image tolerance exceeds the contrast between these surfaces.
	// Sample near the top of each row, away from centered values and leaders.
	if !testing.failed(t) {
		r := &s.app.renderer
		pixels := make([]u8,int(r.width)*int(r.height)*3,context.temp_allocator)
		if !testing.expect(t,render_read_image(r,"","",pixels)) { return }
		pid,_,_ := panel_find_view(s.app.panels,.Inspector)
		sample :: proc(a: ^App_State,pixels: []u8,key: string) -> u32 {
			rect := ui_box_lookup_or_create(&a.ui,fnv64a_str(key)).rect
			if rect_width(rect)<3 || rect_height(rect)<3 { return 0 }
			p := rect_center(rect)
			p.y = rect.y0+1
			i := 3*(int(p.y)*int(a.renderer.width)+int(p.x))
			return pack_rgba8(pixels[i],pixels[i+1],pixels[i+2],255)
		}
		panel := sample(&s.app,pixels,fmt.tprintf("insp_sc_%d",pid))
		host := sample(&s.app,pixels,fmt.tprintf("insp_ph_%d",pid))
		x := sample(&s.app,pixels,fmt.tprintf("insp_r_%d_3_%d",pid,int(Inspector_Field.Pos_X)))
		testing.expect_value(t,panel,ui_theme_color(&s.app.ui,.Inspector))
		testing.expect_value(t,host,panel)
		testing.expect_value(t,x,pack_rgba8(0,0,0,255))
	}
	step(&s, Cmd_Select_Flat{4, true})
	step(&s, Cmd_Edit_Selected{.Pos_X, "$ + 1in"})
	step(&s, Cmd_Edit_Selected{.Rot_Deg, "$ + sqrt(pow(3,2)+16)"})
	step(&s, Cmd_Render_PNG{"bulk_inspector.png", 1440, 820, ""})
	expect_property_inspector(&s)
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Select_Flat{3, false})
	step(&s, Cmd_Select_Flat{4, true})
	cli(&s, "preview_spacing 1.3 x")
	step(&s, Cmd_Render_PNG{"spacing_preview.png", 1440, 820, ""})
	step(&s, Cmd_Cancel_Spacing{})

	// 4. Attach a single-line stroke label to Part 0 ("AB1") and select Part 0 for Inspector preview
	step(&s, Cmd_Add_Label{parent_id = 3, text_height_mm = 10.0, anchor = .Free})
	step(&s, Cmd_Select_Flat{3, false})

	// 4b. Verify Outliner section collapse toggles (leaves both expanded for PNG render)
	step(&s, Cmd_Toggle_Outliner_Section{section = .Design_Space})
	step(&s, Cmd_Toggle_Outliner_Section{section = .Design_Space})
	step(&s, Cmd_Toggle_Outliner_Section{section = .Vector_Space})
	step(&s, Cmd_Toggle_Outliner_Section{section = .Vector_Space})

	// 5. Export single-file multi-color SVG + DXF and render workspace PNG
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "vector_space_v2.svg"})
	step(&s, Cmd_Export_DXF{face_id = max(u32), out_path = "vector_space_v2.dxf"})
	cli(&s, "copy_sheet_svg vector_space_v2.svg")
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "vector_selection.svg", selection_only = true})
	step(&s, Cmd_Export_DXF{face_id = max(u32), out_path = "vector_selection.dxf", selection_only = true})
	cli(&s, "copy_selection_svg vector_selection.svg")
	step(&s, Cmd_Set_Camera{38, 30, 540})
	step(&s, Cmd_Pan_Zoom_Vector{dpan_px = {0, 0}, wheel_delta = -5})
	step(&s, Cmd_Render_PNG{"vector_space_4pane.png", 1440, 820, ""})
	step(&s, Cmd_Pan_Zoom_Vector{dpan_px = {100, -50}, wheel_delta = 18})
	cli(&s, "eagle arrange")
	step(&s, Cmd_Select_Flat{3, false})
	step(&s, Cmd_Render_PNG{"eagle_arrange.png", 1440, 820, ""})
	cli(&s, "eagle cancel")
	cli(&s, "eagle arrange")
	cli(&s, "eagle_release 850 320")
	cli(&s, "eagle design")
	cli(&s, "eagle cancel")
	cli(&s, "eagle design")
	cli(&s, "eagle_release 420 340")
}

@(test)
integration_vector_align_pattern :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s, t, ".build/out/vector_align_pattern") { return }
	defer scenario_end(&s, ".build/state_align_pattern.json", 14, 3, 23)

	// Exercises: pattern_flats (1D linear & 2D rectangular), align_flats (left/right/top/bottom/center_h/center_v),
	// Undo/Redo, SVG/DXF export, and PNG render.

	step(&s, Cmd_Load_Sample{"cabinet_v1"})
	step(&s, Cmd_Select_Part{0, false})
	step(&s, Cmd_Select_Part{2, true})
	step(&s, Cmd_Send_Flat{skip_non_flat = false})

	// 1. Select Part 0 (id=3) and create a 2x2 rectangular pattern (2 new rows x 2 cols)
	step(&s, Cmd_Select_Flat{3, false})
	step(&s, Cmd_Pattern_Selected_Flats{count_1 = 2, step_1_mm = {140, 0}, count_2 = 2, step_2_mm = {0, 110}, alternate_flip = false})

	// 2. Select Part 2 (id=4) and place it offset, then align with one patterned part using center_v and top
	step(&s, Cmd_Select_Flat{4, false})
	step(&s, Cmd_Translate_Selected_Flats{delta_mm = {60, 35}})
	step(&s, Cmd_Select_Flat{5, true})
	step(&s, Cmd_Align_Selected_Flats{mode = .Center_V})
	step(&s, Cmd_Align_Selected_Flats{mode = .Top})

	// 3. Verify Undo/Redo on align
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Redo{})

	// 4. Export SVG, DXF, and render PNG
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "align_pattern.svg"})
	// The golden includes the export path in the status bar.
	step(&s, Cmd_Export_DXF{face_id = max(u32), out_path = `build\out\align_pattern.dxf`})
	step(&s, Cmd_Reset_Camera{})
	step(&s, Cmd_Set_Camera{38, 30, 540})
	step(&s, Cmd_Pan_Zoom_Vector{dpan_px = {-320, 40}, wheel_delta = -1})
	step(&s, Cmd_Render_PNG{"align_pattern.png", 1440, 820, "tests/golden/align_pattern.png"})

	step(&s, Cmd_Select_Flat{4, false})
	step(&s, Cmd_Rotate_Selected_Flats{delta_deg = 180})
	step(&s, Cmd_Pattern_Selected_Flats{count_1 = 3, step_1_mm = {140, 0}, count_2 = 2, step_2_mm = {0, 110}, alternate_flip = true})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Redo{})
}

@(test)
integration_fusion_import :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s, t, ".build/out/fusion_import") { return }
	defer scenario_end(&s, ".build/state_fusion.json", 5, 8, 44)

	// Exercises: Component tree recursive selection (select_node), qty deduplication,
	// sheet-metal dual body, non-lay-flattable prompt & skip_non_flat proceed,
	// CUT + ENGRAVE (compound evenodd) + SCORE (deduplicated) export, Flip Side,
	// and persistent Component.entityToken matching across rename + reparent (Moved).

	// 1. Load Fusion assembly v1 (SubAsm:1 -> Panel_Engraved:1, Rib:1, Rib:2; BentBracket:1; BevelBlock:1)
	step(&s, Cmd_Load_Sample{"fusion_v1"})
	step(&s, Cmd_Render_PNG{"fusion_initial.png", 1440, 820, ""})
	step(&s, Cmd_Frame_Selection{all_geometry = true})
	step(&s, Cmd_Frame_Selection{})
	step(&s, Cmd_Render_PNG{"fusion_fit.png", 1440, 820, ""})
	step(&s, Cmd_Reset_Camera{})
	step(&s, Cmd_Set_Camera{38, 30, 340})
	step(&s, Cmd_Render_PNG{"fusion_scores.png", 1440, 820, ""})
	step(&s, Cmd_Select_Part{0, false})
	step(&s, Cmd_Render_PNG{"fusion_selection.png", 1440, 820, ""})
	step(&s, Cmd_Clear_Selection{})
	step(&s, Cmd_Frame_Selection{arrange = true})

	// 2. Select SubAsm:1 (node 0) and Send Flat -> lays flat Panel_Engraved (qty=1) & Rib (qty=2), hides all 3 in 3D
	step(&s, Cmd_Select_Node{node_idx = 0})
	step(&s, Cmd_Send_Flat{skip_non_flat = false})

	// 3. Select BentBracket (body 3) + BevelBlock (body 4) -> triggers non-flat prompt, then proceed with valid
	step(&s, Cmd_Select_Part{3, false})
	step(&s, Cmd_Select_Part{4, true})
	step(&s, Cmd_Send_Flat{skip_non_flat = false})
	step(&s, Cmd_Send_Flat{skip_non_flat = true})

	// 4. Flip Front/Back on Panel_Engraved (item 3) and flip back, then export multi-layer SVG + DXF
	step(&s, Cmd_Flip_Flat_Side{item_id = 3})
	step(&s, Cmd_Flip_Flat_Side{item_id = 3})
	step(&s, Cmd_Select_Flat{3, false})
	step(&s, Cmd_Select_Flat{4, true})
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "fusion_v1.svg"})
	step(&s, Cmd_Export_DXF{face_id = max(u32), out_path = "fusion_v1.dxf"})
	step(&s, Cmd_Split_Panel{PANEL_NULL, .Down, .BOM})
	step(&s, Cmd_Select_Component{2})
	step(&s, Cmd_Frame_Selection{arrange = true})
	step(&s, Cmd_Render_PNG{"parts_list_off_sheet.png", 1440, 820, ""})
	step(&s, Cmd_Translate_Selected_Flats{delta_mm = {-450, 30}})
	step(&s, Cmd_Duplicate_Selected_Flats{})
	cli(&s,"check_interference")
	step(&s, Cmd_Translate_Selected_Flats{delta_mm = {0, 60}})
	testing.expect_value(t,len(s.app.analysis.hits),2)
	step(&s, Cmd_Frame_Selection{arrange = true})
	step(&s, Cmd_Render_PNG{"parts_list.png", 1440, 820, ""})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Clear_Selection{})

	// 5. Reload Fusion assembly v2 (Panel_Engraved renamed + moved out of SubAsm -> Moved; Rib wider + Rib:2 hidden -> Modified)
	step(&s, Cmd_Load_Sample{"fusion_v2"})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Redo{})
	step(&s, Cmd_Set_Camera{38, 30, 340})
	step(&s, Cmd_Render_PNG{"fusion_update.png", 1440, 820, ""})
}

@(test)
integration_marking_occurrences :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	s: Scenario
	if !scenario_begin(&s,t,".build/out/score_sides") { return }
	defer app_destroy(&s.app)
	b: BRP0_Builder
	brep_builder_init(&b)
	brep_append_plate_body(&b,"Copy",{},100,60,3,10,{},4)
	second := b.nodes[0]
	start,indices := len(b.edges),len(b.mesh_indices)
	second.display_body_id = brep_append_plate_geom_only(&b,"Copy:2",{0,80,0},100,60,3,10,{},4,0,1,BRP0_BODY_FLAG_SOLID)
	// Reflect the second occurrence through its midplane. Its local front is now at Z=0.
	for &f in b.faces[b.bodies[1].face_start:] {
		f.origin.z = 3-f.origin.z
		f.normal.z *= -1
		f.u_axis.z *= -1
		f.v_axis.z *= -1
	}
	for &edge in b.edges[start:] {
		edge.p0.z = 3-edge.p0.z
		if Curve_Type(edge.curve_type) == .Line { edge.p1.z = 3-edge.p1.z }
	}
	for &v in b.mesh_verts {
		if v.body_id != 1 { continue }
		v.pos.z = 3-v.pos.z
		v.normal.z *= -1
	}
	for i := indices; i < len(b.mesh_indices); i += 3 {
		b.mesh_indices[i],b.mesh_indices[i+1] = b.mesh_indices[i+1],b.mesh_indices[i]
	}
	append(&b.nodes,second)
	b.components[0].visible_qty = 2
	b.components[0].score_body_start = brep_append_score_ribbon_body(&b,"Score",{-10,30,3},{110,30,3},-0.1,0)
	b.components[0].score_body_count = 1
	step(&s,Cmd_Ingest_Buffer{brep_builder_serialize(&b,context.temp_allocator),"copies"})
	snap := app_get_snapshot(&s.app)
	if !testing.expect(t,snap != nil) { return }
	// Both sides clip at the outline and split the score around the through-hole.
	x := [4]f32{0,40,60,100}
	for surface,side in snap.score_surfaces[:2] {
		lines := snap.edge_verts[surface.lines.first:surface.lines.end]
		if !testing.expect_value(t,len(lines),8) { return }
		for v,i in lines {
			testing.expect(t,v.flags == 0x80000000 | u32(i/4))
			testing.expect(t,math.abs(v.pos.x-x[i%4]) < 0.01)
			testing.expect(t,v.pos.y == 30+80*f32(i/4))
			testing.expect(t,v.pos.z == (i/4 == side ? 3 : 0))
		}
	}
	front := snap.model.bodies[1].face_start+snap.comp_analysis[0].default_front_face
	step(&s,Cmd_Select_Part{1,false})
	step(&s,Cmd_Begin_Flat_Face_Select{})
	step(&s,Cmd_Set_Flat_Face{FLAT_ITEM_NONE,front})
	step(&s,Cmd_Stop_Flat_Face_Select{})
	step(&s,Cmd_Show_All{})
	step(&s,Cmd_Clear_Selection{})
	if !testing.expect(t,len(s.app.vector_space.items) > 0 && render_init_headless(&s.app.renderer,128,128)) { return }
	id := s.app.vector_space.items[len(s.app.vector_space.items)-1].id
	for flipped,pass in ([3]bool{true,false,true}) {
		if pass == 1 { step(&s,Cmd_Flip_Flat_Side{item_id=id}) }
		if pass == 2 { step(&s,Cmd_Undo{}) }
		p := Render_Scene_Params{curr_snap=snap,design_rect={0,0,128,128},has_design_rect=true,draw_curr_3d=true,
		                         disable_ao=true,selected_face=max(u32),hovered_face=max(u32)}
		view_prepare(&s.app,&p)
		pixels := make([]u8,128*128*3,context.temp_allocator)
		for body in 0..<2 {
			for sign in ([2]f32{1,-1}) {
				p.cam = {target={20,30+80*f32(body),1.5},distance=24,has_basis=true,
				         basis_right={sign,0,0},basis_up={0,1,0},basis_fwd={0,0,-sign}}
				render_draw_frame(&s.app.renderer,&p)
				if !testing.expect(t,render_read_image(&s.app.renderer,"","",pixels)) { return }
				// Compare the score against the adjacent unmarked wood.
				ink := 0
				for col in 16..<112 {
					base := pixels[3*(56*128+col)]
					for row in 62..<66 {
						if int(pixels[3*(row*128+col)])+40 < int(base) { ink += 1; break }
					}
				}
				visible := (sign > 0) == ((body == 0) != flipped)
				testing.expectf(t,visible ? ink > 90 : ink == 0,"pass %d body %d side %v ink %d",pass,body,sign,ink)
			}
		}
	}
}

@(test)
integration_engraving_fill :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	rect :: proc(edges: ^[dynamic]Stroke_Edge, x0,y0,x1,y1: f64) {
		append(edges,Stroke_Edge{{x0,y0},{x1,y0}},Stroke_Edge{{x1,y0},{x1,y1}},
		       Stroke_Edge{{x1,y1},{x0,y1}},Stroke_Edge{{x0,y1},{x0,y0}})
	}
	area :: proc(verts: []Marking_Vertex) -> f64 {
		sum: f64
		for i := 0; i < len(verts); i += 3 {
			a,b,c := verts[i].p,verts[i+1].p,verts[i+2].p
			sum += length64(cross64(b-a,c-a))/2
		}
		return sum
	}
	patch := Fold_Patch{basis={u={1,0,0},v={0,1,0},n={0,0,1}}}
	cuts := make([dynamic]Stroke_Edge,context.temp_allocator)
	art := make([dynamic]Stroke_Edge,context.temp_allocator)
	fill := make([dynamic]Marking_Vertex,context.temp_allocator)
	rect(&cuts,0,0,20,20)
	rect(&cuts,2,2,4,4)
	rect(&art,-1,-1,21,21)
	rect(&art,5,5,15,15)
	rect(&art,8,8,12,12)
	marking_fill(&fill,patch,cuts[:],art[:])
	testing.expect(t,abs(area(fill[:])-(400-4-100+16)) < 1e-8)
	// A diagonal exits the outside edge between vertex rows.
	clear(&fill)
	clear(&art)
	resize(&cuts,4)
	append(&art,Stroke_Edge{{-5,0},{25,20}},Stroke_Edge{{25,20},{-5,20}},Stroke_Edge{{-5,20},{-5,0}})
	marking_fill(&fill,patch,cuts[:],art[:])
	testing.expectf(t,abs(area(fill[:])-200) < 1e-8,"clipped triangle area %v",area(fill[:]))
}

@(test)
integration_combined_engraving :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/combined_engraving") { return }
	defer free_all(context.temp_allocator)
	defer app_destroy(&s.app)
	step(&s,Cmd_Load_Sample{"fusion_v1"})
	step(&s,Cmd_Select_Part{0,false})
	step(&s,Cmd_Send_Flat{})
	step(&s,Cmd_Show_All{})
	step(&s,Cmd_Clear_Selection{})
	a := &s.app
	snap,vs := app_get_snapshot(a),&a.vector_space
	if !testing.expect(t,len(vs.items) > 0) { return }
	part := &vs.items[len(vs.items)-1]
	slot := proj_pool_slot(&vs.proj_pool,part.proj_id)
	if !testing.expect(t,slot >= 0) { return }
	// One circle per linked placement. Both toggle the same imported pocket.
	pos,angle := flat_item_world_pose(vs,part)
	uv := planar_project_point_ortho(vs.proj_pool.bases[slot],{25,45,18})
	center := flat_map_point_sheet_mm(pos,angle,vs.proj_pool.bboxes[slot],uv)
	step(&s,Cmd_Select_Flat{part.id,false})
	step(&s,Cmd_Duplicate_Selected_Flats{})
	step(&s,Cmd_Translate_Selected_Flats{delta_mm={180,0}})
	step(&s,Cmd_Clear_Selection{})
	step(&s,Cmd_Draw{action=.Layer,layer=.Engrave})
	step(&s,Cmd_Draw{action=.Tool,tool=.Circle})
	for radius,i in ([2]f64{4,1}) {
		at := center+Vec2_f64{180*f64(i),0}
		step(&s,Cmd_Draw{action=.Point,p=at,free=true})
		step(&s,Cmd_Draw{action=.Point,p=at+Vec2_f64{radius,0},free=true})
	}
	step(&s,Cmd_Draw{action=.Tool,tool=.Off})
	if !testing.expect(t,render_init_headless(&a.renderer,200,200)) { return }
	p := Render_Scene_Params{curr_snap=snap,design_rect={0,0,200,200},has_design_rect=true,draw_curr_3d=true,disable_ao=true,
	                        selected_face=max(u32),hovered_face=max(u32)}
	view_prepare(a,&p)
	p.cam = {target={25,45,18},distance=10/0.42,has_basis=true,basis_right={1,0,0},basis_up={0,1,0},basis_fwd={0,0,-1}}
	pixels := make([]u8,200*200*3,context.temp_allocator)
	for gpu in ([2]bool{false,true}) {
		if gpu {
			a.scores.gpu_mode = true
			lane_run_inline(score_worker,&a.scores)
			score_commit_live(&a.scores,snap.generation)
		}
		score_refresh(a,snap,&p)
		render_draw_frame(&a.renderer,&p)
		if !testing.expect(t,render_read_image(&a.renderer,"","",pixels)) { return }
		for x,i in ([4]int{100,125,145,170}) {
			pixel := pixels[(100*200+x)*3:][:3]
			ink := pixel[0] == 134 && pixel[1] == 84 && pixel[2] == 49
			testing.expectf(t,ink == (i%2 == 0),"GPU %v at x=%d got %v",gpu,x,pixel)
		}
	}
}

@(test)
integration_flat_artwork :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/flat_artwork") { return }
	defer free_all(context.temp_allocator)
	defer app_destroy(&s.app)
	step(&s,Cmd_Load_Sample{"fusion_v1"})
	snap := app_get_snapshot(&s.app)
	vs := &s.app.vector_space
	// Pick a face on the second occurrence before the component has a placement.
	step(&s,Cmd_Select_Part{2,false})
	step(&s,Cmd_Begin_Flat_Face_Select{})
	testing.expect(t,s.app.flat_face_select_active && s.app.flat_face_from_design)
	body := snap.model.bodies[2]
	owner := snap.model.bodies[1]
	ca := snap.comp_analysis[body.component_idx]
	front := body.face_start+(ca.default_front_face-owner.face_start)
	back := body.face_start+(ca.default_back_face-owner.face_start)
	before := len(vs.items)
	// Override the imported skin with a perpendicular face on the second copy.
	side := body.face_start
	for side < body.face_start+body.face_count && abs(dot64(snap.model.faces[side].normal,snap.model.faces[front].normal)) > 0.001 { side += 1 }
	if !testing.expect(t,side < body.face_start+body.face_count) { return }
	step(&s,Cmd_Set_Flat_Face{FLAT_ITEM_NONE,side})
	params := Render_Scene_Params{curr_snap=snap}
	view_prepare(&s.app,&params)
	for i in 1..=2 {
		plate := params.plates[i]
		normal := snap.model.faces[snap.model.bodies[i].face_start+(side-body.face_start)].normal
		testing.expect(t,plate.origin.w > 0 && abs(dot64(Vec3_f64(plate.axis.xyz),normal)) > 0.9999)
	}
	testing.expect(t,params.plate_key != snap.generation)
	step(&s,Cmd_Stop_Flat_Face_Select{cancel=true})
	view_prepare(&s.app,&params)
	testing.expect(t,params.plates[2] == snap.plate_frames[2] && params.plate_key == snap.generation)
	step(&s,Cmd_Select_Part{2,false})
	step(&s,Cmd_Begin_Flat_Face_Select{})
	step(&s,Cmd_Set_Flat_Face{FLAT_ITEM_NONE,front})
	testing.expect_value(t,len(vs.items),before+1)
	testing.expect(t,vs.items[before].flipped_side && vs.items[before].source_face_id == ca.default_front_face)
	step(&s,Cmd_Stop_Flat_Face_Select{cancel=true})
	testing.expect_value(t,len(vs.items),before)
	step(&s,Cmd_Select_Part{2,false})
	step(&s,Cmd_Begin_Flat_Face_Select{})
	step(&s,Cmd_Set_Flat_Face{FLAT_ITEM_NONE,back})
	step(&s,Cmd_Stop_Flat_Face_Select{})
	step(&s,Cmd_Clear_Selection{})
	part := vs.items[before]
	testing.expect(t,!part.flipped_side && part.source_face_id == ca.default_back_face)
	// Render both orientations with the same camera and no face selection.
	step(&s,Cmd_Set_Flat_Face{part.id,side})
	step(&s,Cmd_Clear_Selection{})
	step(&s,Cmd_Render_PNG{"side.png",1280,800,""})
	step(&s,Cmd_Undo{})
	step(&s,Cmd_Clear_Selection{})
	step(&s,Cmd_Render_PNG{"front.png",1280,800,""})
	testing.expect(t,vs.items[before].source_face_id == part.source_face_id)
	view_prepare(&s.app,&params)
	testing.expect(t,params.plates[2] == snap.plate_frames[2])
	step(&s,Cmd_Set_Flat_Transform{part.id,{30,30},0})
	step(&s,Cmd_Draw{action=.Tool,tool=.Line})
	step(&s,Cmd_Draw{action=.Mode,mode=3})
	step(&s,Cmd_Draw{action=.Point,p={20,45},free=true})
	step(&s,Cmd_Draw{action=.Point,p={155,45},free=true})
	step(&s,Cmd_Clear_Selection{})
	step(&s,Cmd_Draw{action=.Layer,layer=.Engrave})
	step(&s,Cmd_Draw{action=.Tool,tool=.Circle})
	step(&s,Cmd_Draw{action=.Point,p={90,55},free=true})
	step(&s,Cmd_Draw{action=.Point,p={97,55},free=true})
	rp := Render_Scene_Params{has_design_rect=true}
	score_refresh(&s.app,snap,&rp)
	testing.expect(t,rp.score_fill_count > 0 && rp.score_fill_count%3 == 0)
	scores,engraves: [3]int
	for v in rp.score_vertices {
		bid := v.flags & 0x7fffffff
		if !testing.expect(t,bid == 1 || bid == 2) { return }
		if v.edge_id == SCORE_3D { scores[bid] += 1 }
		if v.edge_id == ENGRAVE_3D { engraves[bid] += 1 }
		testing.expect(t,v.pos.x >= -0.001 && v.pos.x <= 110.001)
		testing.expect(t,abs(v.pos.z-12) < 0.001)
	}
	testing.expect(t,scores[1] == 2 && scores[2] == 2 && engraves[1] > 6 && engraves[1] == engraves[2])
	// Exercise the desktop projection path as well as the headless geometry.
	job := &s.app.scores
	job.gpu_mode = true
	lane_run_inline(score_worker,job)
	testing.expect(t,len(job.gpu_parts) > 0 && len(job.vertices) == 4)
	testing.expect(t,len(job.gpu_ids) == 0 && job.gpu_parts[0].fill_count == 1)
	testing.expect_value(t,int(rp.score_fill_count),len(rp.score_vertices)-4)
	for v in job.vertices { testing.expect(t,v.edge_id == SCORE_3D) }
	score_commit_live(job,snap.generation)
	step(&s,Cmd_Draw{action=.Tool,tool=.Off})
	step(&s,Cmd_Select_Part{1,false})
	step(&s,Cmd_Select_Part{2,true})
	step(&s,Cmd_Isolate_Selection{})
	step(&s,Cmd_Set_Camera{-90,72,400})
	step(&s,Cmd_Frame_Selection{})
	step(&s,Cmd_Clear_Selection{})
	step(&s,Cmd_Set_Camera{-90,72,420})
	step(&s,Cmd_Render_PNG{"flat.png",1440,860,""})
	step(&s,Cmd_Select_Part{1,false})
	step(&s,Cmd_Instr{action=.Engraving,text="B62F23"})
	step(&s,Cmd_Clear_Selection{})
	step(&s,Cmd_Switch_Studio{.Instructions})
	step(&s,Cmd_Instr{action=.New_Step})
	step(&s,Cmd_Render_PNG{"step.png",1440,860,""})
	step(&s,Cmd_Switch_Studio{.Arrange})
	// A fine concentric engraving must leave the gaps unpainted even at low zoom.
	step(&s,Cmd_Draw{action=.Layer,layer=.Engrave})
	step(&s,Cmd_Draw{action=.Tool,tool=.Circle})
	for i in 1 ..< 14 {
		step(&s,Cmd_Draw{action=.Point,p={90,55},free=true})
		step(&s,Cmd_Draw{action=.Point,p={97-f64(i)*0.5,55},free=true})
	}
	step(&s,Cmd_Draw{action=.Tool,tool=.Off})
	score_refresh(&s.app,snap,&rp)
	testing.expect_value(t,len(rp.score_vertices)-int(rp.score_fill_count),4)
	job.gpu_mode = true
	lane_run_inline(score_worker,job)
	testing.expect(t,len(job.gpu_ids) == 0 && len(job.gpu_parts) > 0 && job.gpu_parts[0].fill_count == 14)
	score_commit_live(job,snap.generation)
	step(&s,Cmd_Select_Part{1,false})
	step(&s,Cmd_Frame_Selection{})
	step(&s,Cmd_Set_Camera{-90,90,42})
	step(&s,Cmd_Clear_Selection{})
	step(&s,Cmd_Draw{action=.Select,index=1})
	step(&s,Cmd_Frame_Selection{arrange=true})
	step(&s,Cmd_Pan_Zoom_Vector{dpan_px={-130,-10}})
	step(&s,Cmd_Clear_Selection{})
	step(&s,Cmd_Render_PNG{"rings.png",1440,860,""})
	step(&s,Cmd_Select_Flat{part.id,false})
	step(&s,Cmd_Begin_Flat_Face_Select{})
	step(&s,Cmd_Set_Flat_Face{FLAT_ITEM_NONE,front})
	step(&s,Cmd_Stop_Flat_Face_Select{})
	step(&s,Cmd_Select_Part{1,false})
	step(&s,Cmd_Send_Flat{})
	testing.expect(t,vs.items[before].flipped_side)
	score_refresh(&s.app,snap,&rp)
	testing.expect(t,len(rp.score_vertices) > 0)
	for v in rp.score_vertices { testing.expect(t,abs(v.pos.z) < 0.001) }
}

@(test)
integration_arrange_score_surface :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	// Two sloping front triangles share a diagonal. A separate back skin
	// must not receive a second copy of the same line.
	mesh: [9]BRP0_Mesh_Vertex
	for p,i in ([9]Vec3{{0,0,0},{10,0,2},{0,10,0},{0,10,0},{10,0,2},{10,10,2},
	                   {0,0,-3},{10,0,-1},{0,10,-3}}) {
		mesh[i] = {pos=p,normal={0,0,i < 6 ? 1 : -1}}
	}
	j: Score_Job
	j.vertices = make([dynamic]Edge_Vertex,context.allocator)
	defer delete(j.vertices)
	j.parts = make([dynamic]Score_Part,context.temp_allocator)
	j.curves = make([dynamic]Draw_Curve,context.temp_allocator)
	j.paths = make([dynamic]Score_Path,context.temp_allocator)
	append(&j.paths,Score_Path{count=1})
	append(&j.parts,Score_Part{body=3,group=7,box={{0,0},{10,10}},
	        basis={u={1,0,0},v={0,1,0},n={0,0,1}},surface={mesh=mesh[:]}})
	append(&j.curves,Draw_Curve{kind=.Line,layer=.Score,a={-2,5},b={12,5}})
	lane_run_inline(score_worker,&j)
	if !testing.expect_value(t,len(j.vertices),4) { return }
	expected := [4]f32{0,5,5,10}
	for v,i in j.vertices {
		testing.expect(t,v.edge_id == SCORE_3D && v.flags == 0x80000003)
		testing.expect(t,abs(v.pos.x-expected[i]) < 1e-5 && abs(v.pos.z-v.pos.x/5) < 1e-5)
	}
	j.curves[0] = {kind=.Line,layer=.Score,group=7,a={-3,0},b={3,0}}
	j.parts[0].pos = {150,200}
	lane_run_inline(score_worker,&j)
	testing.expect_value(t,len(j.vertices),4)
	j.curves[0].group = 8
	lane_run_inline(score_worker,&j)
	testing.expect_value(t,len(j.vertices),0)
	j.curves[0].group = 7
	j.parts[0].surface.reverse_normal = true
	lane_run_inline(score_worker,&j)
	testing.expect_value(t,len(j.vertices),2)
	for v in j.vertices { testing.expect(t,abs(v.pos.z-v.pos.x/5+3) < 1e-5) }
}

@(test)
integration_meshless_flat_wall :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	// The upper quadratic runs in reverse with a different domain and an extra knot at its midpoint.
	components := [?]BRP0_Component{{flags = BRP0_COMP_FLAG_SHEET_METAL}}
	bodies := [?]BRP0_Body{{flags = BRP0_BODY_FLAG_SOLID | BRP0_BODY_FLAG_FLAT_ONLY, face_count = 3}}
	faces := [?]BRP0_Face{
		{normal = {0,0,-1}, area = 100, loop_count = 1, loop_start = 1},
		{normal = {0,0,1}, origin = {0,0,3}, area = 100, loop_count = 1, loop_start = 2},
		{surface_type = u32(Surface_Type.Nurbs), area = 31, loop_count = 1},
	}
	loops := [?]BRP0_Loop{
		{is_outer=1,coedge_count=4},
		{is_outer=1,coedge_start=4,coedge_count=2},
		{is_outer=1,coedge_start=6,coedge_count=2},
	}
	coedges := [?]BRP0_CoEdge{
		{edge_id=0},{edge_id=1},{edge_id=2},{edge_id=3},
		{edge_id=1},{edge_id=4},{edge_id=3},{edge_id=5},
	}
	edges := [?]BRP0_Edge{
		{p0 = {0,0,3}, p1 = {0,0,0}},
		{curve_type = u32(Curve_Type.Nurbs), nurbs_degree = 2, nurbs_ctrl_count = 3, nurbs_knot_count = 6},
		{p0 = {10,0,0}, p1 = {10,0,3}},
		{curve_type = u32(Curve_Type.Nurbs), nurbs_degree = 2, nurbs_ctrl_start = 3, nurbs_ctrl_count = 4, nurbs_knot_start = 6, nurbs_knot_count = 7},
		{p0={10,0,0},p1={0,0,0}},
		{p0={0,0,3},p1={10,0,3}},
	}
	ctrls := [?]BRP0_Nurbs_Ctrl{
		{{0,0,0},1}, {{5,2,0},1}, {{10,0,0},1},
		{{10,0,3},1}, {{7.5,1,3},1}, {{2.5,1,3},1}, {{0,0,3},1},
	}
	knots := [?]f64{0,0,0,1,1,1, 2,2,2,4,6,6,6}
	m := BRP0_Model{components = components[:], bodies = bodies[:], faces = faces[:], loops = loops[:],
	                coedges = coedges[:], edges = edges[:], nurbs_ctrls = ctrls[:], nurbs_knots = knots[:]}
	testing.expect(t,brep_analyze_component(&m,0).lay_flattable)
	faces[2].surface_type = u32(Surface_Type.Other)
	testing.expect(t,brep_analyze_component(&m,0).lay_flattable)
	ctrls[4].pos.y += 1
	testing.expect(t,!brep_analyze_component(&m,0).lay_flattable)
	ctrls[4].pos.y -= 1
	edges[2].p1.x += 1
	testing.expect(t,!brep_analyze_component(&m,0).lay_flattable)
	edges[2].p1.x -= 1
	bodies[0].flags = BRP0_BODY_FLAG_SOLID
	testing.expect(t,!brep_analyze_component(&m,0).lay_flattable)

	// A long display triangle cuts across the curvature.
	verts := [?]BRP0_Mesh_Vertex{{pos={0,0,0}},{pos={10,0,0}},{pos={5,1,3}},{pos={5,1,1.5}}}
	indices := [?]u32{0,1,2,0,2,3}
	m.mesh_verts,m.mesh_indices = verts[:],indices[:]
	faces[2].mesh_index_count = 6
	ca := brep_analyze_component(&m,0)
	for flip in ([2]bool{false,true}) {
		proj,err := project_component_flat(&m,0,ca,flip)
		if !testing.expect(t,err == .None && len(proj.loops)==1) { return }
		size := proj.bbox.max-proj.bbox.min
		testing.expect(t,math.abs(size.x-10)<0.001 && math.abs(size.y-1)<0.001)
		testing.expect(t,math.abs(flat_skin_area(&m,proj.face_id)-20.0/3)<0.001)
	}
	verts[3].pos.y += 0.1
	testing.expect(t,!brep_analyze_component(&m,0).lay_flattable)
	verts[3].pos.y = 1
	ctrls[4].pos.y += 0.2
	testing.expect(t,!brep_analyze_component(&m,0).lay_flattable)
}

@(test)
integration_multiple_bends :: proc(t: ^testing.T) {
	// A 60 mm strip turns down, then either reverses or turns around
	// the perpendicular edge of the middle panel. All seams share edge IDs.
	panel :: proc(b: ^BRP0_Builder, p,w,l,n: Vec3_f64) {
		id := u32(len(b.faces))
		joint_sample_loop(b,[]Vec3_f64{p,p+w,p+w+l,p+l},n)
		b.faces[id].mesh_index_start = u32(len(b.mesh_indices))
		brep_add_quad_mesh(b,p,p+w,p+w+l,p+l,n,id,0)
		b.faces[id].mesh_index_count = 6
	}
	bend :: proc(b: ^BRP0_Builder, center,w,u,v,flat,width,travel: Vec3_f64, radius: f64) {
		id := u32(len(b.faces))
		p,q := center+u*radius,center+v*radius
		n := cross64(u,v)
		joint_sample_loop(b,[]Vec3_f64{p,p+w,q+w,q},n)
		f := &b.faces[id]
		f.surface_type = u32(Surface_Type.Cylinder)
		f.origin = center
		f.mesh_index_start = u32(len(b.mesh_indices))
		first := b.loops[f.loop_start].coedge_start
		for j in ([2]u32{1,3}) {
			co := &b.coedges[first+j]
			co.is_opposed_to_edge = j == 3 ? 1 : 0
			b.edges[co.edge_id] = {curve_type=u32(Curve_Type.Arc),p0=j == 1 ? center+w : center,
			                       p1=n,p2=u,radius=radius,end_angle=math.PI/2}
		}
		prev := p
		for i in 1 ..= 64 {
			a := math.PI*f64(i)/128
			radial := u*math.cos(a)+v*math.sin(a)
			next := center+radial*radius
			brep_add_quad_mesh(b,prev,prev+w,next+w,next,radius == 12 ? radial : -radial,id,0)
			prev = next
		}
		f.mesh_index_count = 64*6
		append(&b.bends,Bend_Record{kind=.Cylinder,a=center,b=n,value=12},
		       Bend_Record{kind=.Cylinder,a=center,b=n,value=10},
		       Bend_Record{kind=.Extent,a=flat,b=flat+width},
		       Bend_Record{kind=.Extent,a=flat+travel+width,b=flat+travel},
		       Bend_Record{kind=radius == 12 ? .Bend_Down : .Bend_Up,
		                   a=flat+travel/2,b=flat+width+travel/2,value=math.PI/2})
	}
	for turn in ([2]bool{false,true}) {
		defer free_all(context.temp_allocator)
		b: BRP0_Builder
		brep_builder_init(&b)
		name,n := brep_builder_add_string(&b,"Double bend")
		append(&b.components,BRP0_Component{name_offset=name,name_len=n,token_offset=name,token_len=n,
		       flags=BRP0_COMP_FLAG_LEAF|BRP0_COMP_FLAG_SHEET_METAL,flat_body_id=1,visible_qty=1,score_body_start=2,score_body_count=1})
		append(&b.nodes,BRP0_Node{name_offset=name,name_len=n,parent_node=max(u32),flags=BRP0_NODE_FLAG_LEAF})
		append(&b.bodies,BRP0_Body{flags=BRP0_BODY_FLAG_SOLID|BRP0_BODY_FLAG_SHEET_METAL,
		       bbox_min={0,0,-52},bbox_max={72,62,0}})
		x,y,z := Vec3_f64{1,0,0},Vec3_f64{0,1,0},Vec3_f64{0,0,1}
		a := 11*math.PI/2
		append(&b.bends,Bend_Record{kind=.Top_Frame,b=z,u=x})
		panel(&b,{},60*x,20*y,z)
		bend(&b,{0,20,-12},60*x,z,y,20*y,60*x,a*y,12)
		panel(&b,{0,32,-12},60*x,-30*z,y)
		length := 70+2*a
		outer := []Vec3_f64{{0,0,0},{60,0,0},{60,length,0},{0,length,0}}
		end := Vec3_f64{15,length-3,0}
		expected := Vec3_f64{15,59,-52}
		if turn {
			bend(&b,{60,20,-12},-30*z,y,x,{60,20+a,0},30*y,a*x,12)
			panel(&b,{72,20,-12},-30*z,-20*y,x)
			outer = []Vec3_f64{{0,0,0},{60,0,0},{60,20+a,0},{80+a,20+a,0},{80+a,50+a,0},{0,50+a,0}}
			end,expected = {77+a,35+a,0},{72,3,-27}
		} else {
			bend(&b,{0,42,-42},60*x,-y,-z,{0,50+a,0},60*x,a*y,10)
			panel(&b,{0,42,-52},60*x,20*y,z)
		}
		b.bodies[0].face_count = 5
		append(&b.bodies,BRP0_Body{body_id=1,face_start=5,flags=BRP0_BODY_FLAG_FLAT_ONLY|BRP0_BODY_FLAG_SOLID,
		       node_idx=max(u32),bbox_min={0,0,-2},bbox_max={100,length,0}})
		joint_sample_loop(&b,outer,z)
		joint_sample_cap(&b,outer,-2*z,-z,true,false)
		joint_sample_sides(&b,outer,-2*z)
		h := -ENGRAVE_DEPTH_MM
		right := turn ? f64(90) : 52
		joint_sample_loop(&b,[]Vec3_f64{{24,6,h},{right,6,h},{right,length-6,h},{24,length-6,h}},z)
		joint_sample_loop(&b,[]Vec3_f64{{31,12,h},{31,46,h},{45,46,h},{45,12,h}},z,true)
		b.bodies[1].face_count = u32(len(b.faces))-5
		_ = brep_append_score_ribbon_body(&b,"Score",turn ? Vec3_f64{2,15,0} : Vec3_f64{8,3,0},end,-0.1,0)
		raw := brep_builder_serialize(&b,context.temp_allocator)
		snap,err := snapshot_create_from_bytes(raw,1,"double")
		if !testing.expect(t,err == .None && snap != nil) { return }
		defer snapshot_destroy(snap,context.allocator)
		if !testing.expectf(t,snap.comp_analysis[0].bend_registered && snap.fill_count > 30,
		                   "perpendicular=%v analysis=%v fill=%d",turn,snap.comp_analysis[0],snap.fill_count) { return }
		found := false
		for v in snap.edge_verts[len(snap.edge_verts)-int(snap.marking_count):] {
			pos := Vec3_f64{f64(v.pos.x),f64(v.pos.y),f64(v.pos.z)}
			if v.edge_id == SCORE_3D && length64(pos-expected) < 1e-4 { found = true }
		}
		testing.expect(t,found,"score reaches the final panel")
		// Reflect the occurrence across X. The front side and all asymmetric
		// stroke and fill locations must travel with the reflected component.
		mirror := snap.model
		mirror.bodies = make([]BRP0_Body,2,context.temp_allocator)
		mirror.faces = make([]BRP0_Face,10,context.temp_allocator)
		mirror.bodies[0],mirror.bodies[1] = snap.model.bodies[0],snap.model.bodies[0]
		mirror.bodies[1].face_start = 5
		for face,i in snap.model.faces[:5] {
			mirror.faces[i] = face
			copy_face := face
			copy_face.origin.x = 120-face.origin.x
			copy_face.normal.x *= -1
			copy_face.u_axis.x *= -1
			mirror.faces[5+i] = copy_face
		}
		frame, valid := marking_frame(&mirror,0,1)
		testing.expect(t,valid && length64(marking_transform(frame,expected)-Vec3_f64{120-expected.x,expected.y,expected.z}) < 1e-8)
		// A shifted centerline must not produce a partial map.
		b.bends[5].a.y += 1
		b.bends[5].b.y += 1
		mismatch := snap.model
		mismatch.bends = b.bends[:]
		testing.expect(t,len(fold_bands(&mismatch,0)) == 0)
		if !turn {
			s: Scenario
			if !scenario_begin(&s,t,".build/out/double_bend") { return }
			defer scenario_end(&s,".build/state_double_bend.json",2,3,len(b.faces))
			step(&s,Cmd_Ingest_Buffer{raw,"Double bend"})
			step(&s,Cmd_Set_Camera{58,34,230})
			step(&s,Cmd_Render_PNG{"double.png",1400,800,""})
		}
	}
}

@(test)
integration_bend_flange :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	// The native pattern lies in YZ, while the companion starts in XY.
	angle := f64(math.PI/2)
	allowance := 11*angle
	total := 5+allowance+7
	o := Vec3_f64{42,23,17}
	w := Vec3_f64{0,30,0}
	l := Vec3_f64{0,0,total}
	s := o+Vec3_f64{0,0,5}
	e := o+Vec3_f64{0,0,5+allowance}
	mid := (s+e)/2
	records := []Bend_Record{
		{kind=.Top_Frame,a=o,b={1,0,0},u={0,1,0}},
		{kind=.Outline,a=o,b=o+w},{kind=.Outline,a=o+w,b=o+w+l},
		{kind=.Outline,a=o+l,b=o+w+l},{kind=.Outline,a=o,b=o+l},
		{kind=.Bend_Up,a=mid+w,b=mid,value=angle},
		{kind=.Extent,a=s,b=s+w},{kind=.Extent,a=e+w,b=e},
		{kind=.Cylinder,a={0,5,0},b={1,0,0},value=12},
		{kind=.Cylinder,a={0,5,0},b={-1,0,0},value=10},
	}
	builder: BRP0_Builder
	brep_builder_init(&builder)
	append(&builder.bodies,BRP0_Body{})
	skins: [2]Single_Bend
	for &b,i in skins {
		r := 12-2*f64(i)
		b = {start={0,0,r},along={0,1,0},across={1,0,0},radial={0,0,r},
		     width=30,straight=5,developed=total-5,angle=angle}
		y := 5+r
		joint_sample_loop(&builder,[]Vec3_f64{{0,y,0},{30,y,0},{30,y,-7},{0,y,-7}},{0,1,0})
	}
	m := BRP0_Model{bends=records,faces=builder.faces[:],loops=builder.loops[:],
	                edges=builder.edges[:],coedges=builder.coedges[:]}
	missing := skins
	testing.expect(t,!fold_register(&m,0,&missing,m.faces[:1]))
	if !testing.expect(t,fold_register(&m,0,&skins,m.faces)) { return }
	for b,i in skins {
		basis := Planar_Basis{origin=b.start,u=b.across,v=b.along,n={0,0,1}}
		end, ok := fold_point(b,basis,{13,total})
		testing.expect(t,ok && length64(end-Vec3_f64{13,17-2*f64(i),-7}) < 1e-8)
		verts := make([dynamic]Marking_Vertex,context.temp_allocator)
		marking_span(&verts,basis,b,{13,total},{13,1},0)
		testing.expect(t,len(verts) > 6 && length64(verts[0].p-end) < 1e-8 && abs(verts[1].p.z) < 1e-8)
	}
}

@(test)
integration_3d_markings :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/markings") { return }
	defer scenario_end(&s,".build/state_markings.json",2,3,18)
	defer free_all(context.temp_allocator)
	raw, err := os.read_entire_file("tests/golden/layflat_valid.brp0",context.temp_allocator)
	if !testing.expect(t,err == nil) { return }
	m, load_err := brep_load_from_bytes(raw)
	if !testing.expect(t,load_err == .None) { return }
	b: BRP0_Builder
	brep_builder_init(&b)
	name, n := brep_builder_add_string(&b,"Component124")
	append(&b.components,BRP0_Component{name_offset=name,name_len=n,token_offset=name,token_len=n,
		flags=BRP0_COMP_FLAG_LEAF|BRP0_COMP_FLAG_SHEET_METAL,flat_body_id=1,visible_qty=1,score_body_start=2,score_body_count=1})
	append(&b.nodes,BRP0_Node{name_offset=name,name_len=n,parent_node=max(u32),flags=BRP0_NODE_FLAG_LEAF})
	edges := make([]u32,len(m.edges),context.temp_allocator)
	verts := make([]u32,len(m.mesh_verts),context.temp_allocator)
	_ = brep_copy_branch_body(&b,&m,140,0,0,edges,verts)
	_ = brep_copy_branch_body(&b,&m,585,0,max(u32),edges,verts)
	// A recessed rectangle and diagonal score cross the tangent on the outer skin.
	start := Vec3_f64{0,-83.12816,121.56153}
	along, _ := normalize64(Vec3_f64{0,-112.58222,103.65965}-start)
	axis := Vec3_f64{1,0,0}
	normal := cross64(along,axis)
	p := start + along*12 - normal*ENGRAVE_DEPTH_MM
	joint_sample_loop(&b,[]Vec3_f64{p,p+along*70,p+along*70+axis*40,p+axis*40},normal)
	b.bodies[1].face_count += 1
	_ = brep_append_score_ribbon_body(&b,"Score",start-axis*60+along*5,start-axis*10+along*100,-0.001,0)
	// Mirror the Fusion trailer on this real folded body. Wire order is arbitrary.
	lo,hi := 34.46764,104.05025
	first := start-axis*70
	width := axis*140
	last := first+along*hi
	append(&b.bends,Bend_Record{kind=.Top_Frame,a=start,b=normal,u=axis},
	       Bend_Record{kind=.Outline,a=first,b=first+width},
	       Bend_Record{kind=.Outline,a=first+width,b=last+width},
	       Bend_Record{kind=.Outline,a=last,b=last+width},
	       Bend_Record{kind=.Outline,a=first,b=last},
	       Bend_Record{kind=.Extent,a=last+width,b=last},
	       Bend_Record{kind=.Extent,a=first+along*lo,b=first+along*lo+width},
	       Bend_Record{kind=.Bend_Down,a=first+along*((lo+hi)/2),b=first+along*((lo+hi)/2)+width,value=2.17395621631557})
	for f in b.faces[:10] {
		if Surface_Type(f.surface_type) != .Cylinder { continue }
		radius := len(b.bends) == 8 ? 33.68736504554 : 30.68736504554
		append(&b.bends,Bend_Record{kind=.Cylinder,a=f.origin,b=f.normal,value=radius})
	}
	payload := brep_builder_serialize(&b,context.temp_allocator)
	model, decoded := brep_load_from_bytes(payload)
	if !testing.expect(t,decoded == .None && len(model.bends) == 10) { return }
	analysis := brep_analyze_component(&model,0)
	for flip in ([2]bool{false,true}) {
		fold, valid := fold_single_bend(&model,0,analysis,flip)
		testing.expect(t,valid && fold.registered && abs(fold.developed-(hi-lo)) < 1e-6)
	}
	model.bends[7].value += 0.1
	fallback, usable := fold_single_bend(&model,0,analysis,false)
	testing.expect(t,usable && !fallback.registered)
	model.bends[7].value = b.bends[7].value
	model.bends[0].component_idx = 1
	_, bad_index := brep_load_from_bytes(payload)
	testing.expect(t,bad_index == .Invalid_Topology_Index)
	model.bends[0].component_idx = 0
	stored := cast(^[2]u32)&payload[len(payload)-10*size_of(Bend_Record)-8]
	stored[1] += 1
	_, bad_count := brep_load_from_bytes(payload)
	testing.expect(t,bad_count == .Invalid_Section_Bounds)
	stored[1] -= 1
	stored[0] += 1
	_, bad_tag := brep_load_from_bytes(payload)
	testing.expect(t,bad_tag == .Unsupported_Version)
	stored[0] = BND1_MAGIC
	_, truncated := brep_load_from_bytes(payload[:len(payload)-1])
	testing.expect(t,truncated == .Invalid_Section_Bounds)
	step(&s,Cmd_Ingest_Buffer{payload,"marked bend"})
	snap := app_get_snapshot(&s.app)
	if !testing.expect(t,snap != nil && snap.marking_count > 40) { return }
	testing.expect(t,snap.comp_analysis[0].bend_registered)
	scores, engravings := 0,0
	for v in snap.edge_verts[len(snap.edge_verts)-int(snap.marking_count):] {
		testing.expect(t,v.flags == 0x80000000)
		if v.edge_id == pack_rgba8(0,0,0,255) { scores += 1 }
		if v.edge_id == pack_rgba8(134,84,49,255) { engravings += 1 }
	}
	testing.expect(t,scores > 20 && engravings > 40)
	step(&s,Cmd_Set_Camera{-56,18,320})
	step(&s,Cmd_Render_PNG{"bend.png",1280,800,""})
	step(&s,Cmd_Select_Part{0,false})
	step(&s,Cmd_Instr{action=.Begin_Engraving,text="#865431"})
	for ch in "#7228C4" { app_process_keyboard(&s.app,{key_count=1,keys={0={char_rune=ch}}}) }
	preview := app_build_render_params(&s.app,nil,nil)
	testing.expect(t,transmute(u32)preview.plates[0].axis.w == 0x017228c4 && s.app.instr.plates[0].axis.w == 0)
	app_process_keyboard(&s.app,{key_count=1,keys={0={vk=VK_RETURN}}})
	_ = app_drain_commands(&s.app)
	step(&s,Cmd_Clear_Selection{})
	step(&s,Cmd_Render_PNG{"custom.png",1280,800,""})
	step(&s,Cmd_Undo{})
	step(&s,Cmd_Redo{})
	instr_prepare(&s.app,snap)
	testing.expect(t,transmute(u32)s.app.instr.plates[0].axis.w == 0x017228c4)
	step(&s,Cmd_Undo{})
	for key in "VS" {
		app_process_keyboard(&s.app,{key_count=1,keys={0={vk=u32(key)}}})
		_ = app_drain_commands(&s.app)
	}
	testing.expect(t,s.app.hide_markings && !s.app.visual_mode)
	step(&s,Cmd_Render_PNG{"hidden.png",1280,800,""})
	cli(&s,"toggle_markings")
	testing.expect(t,!s.app.hide_markings && app_get_snapshot(&s.app) == snap)
	step(&s,Cmd_Set_Camera{90,-10,320})
	step(&s,Cmd_Render_PNG{"inside.png",1280,800,""})
	// Inspect the design viewport only. The opposite skin must occlude both strokes.
	for file,i in ([4]string{"bend.png","hidden.png","inside.png","custom.png"}) {
		data, read_err := os.read_entire_file(fmt.tprintf(".build/out/markings/%s",file),context.temp_allocator)
		if !testing.expect(t,read_err == nil) { return }
		w,h,channels: c.int
		image := stbi.load_from_memory(raw_data(data),c.int(len(data)),&w,&h,&channels,4)
		if !testing.expect(t,image != nil) { return }
		defer stbi.image_free(image)
		black, brown, purple := 0,0,0
		dr := s.app.ui.design_rect
		if !testing.expect(t,s.app.ui.has_design_rect && dr.x0 >= 0 && dr.y0 >= 0 &&
		                   dr.x1 <= f32(w) && dr.y1 <= f32(h)) { return }
		for y in int(dr.y0)+1 ..< int(dr.y1)-1 {
			for x in int(dr.x0)+1 ..< int(dr.x1)-1 {
				k := (y*int(w)+x)*4
				r,g,b := int(image[k]),int(image[k+1]),int(image[k+2])
				if r == 0 && g == 0 && b == 0 { black += 1 }
				if r == 134 && g == 84 && b == 49 { brown += 1 }
				if r == 114 && g == 40 && b == 196 { purple += 1 }
			}
		}
		if i == 3 { testing.expect(t,purple > 30 && brown == 0 && black > 0); continue }
		testing.expectf(t,i == 0 ? black > 0 && brown > 30 : black+brown == 0,
		                "%s has %d black score pixels and %d dark brown engraving pixels",file,black,brown)
	}
	// A free Arrange line crosses the developed bend in a rotated placement.
	step(&s,Cmd_Select_Part{0,false})
	step(&s,Cmd_Begin_Flat_Face_Select{})
	skins := [2]u32{max(u32),max(u32)}
	for fid in u32(0)..<snap.model.bodies[0].face_count {
		if Surface_Type(snap.model.faces[fid].surface_type) != .Cylinder { continue }
		if back,ok := flat_pick_side(snap,fid); ok { skins[int(back)] = fid }
	}
	if !testing.expect(t,skins[0] != max(u32) && skins[1] != max(u32)) { return }
	for i in 0..<2 {
		step(&s,Cmd_Set_Flat_Face{FLAT_ITEM_NONE,skins[i]})
		current := s.app.vector_space.items[len(s.app.vector_space.items)-1]
		testing.expect(t,current.flipped_side == (i == 0))
		ca := snap.comp_analysis[0]
		testing.expect_value(t,current.source_face_id,i == 0 ? ca.default_front_face : ca.default_back_face)
		testing.expect(t,snap.model.faces[current.source_face_id].body_id == 1)
		size := flat_item_local_size_mm(&s.app.vector_space,&current)
		testing.expect(t,abs(max(size.x,size.y)-140) < 0.001 && abs(min(size.x,size.y)-hi) < 0.001)
	}
	step(&s,Cmd_Stop_Flat_Face_Select{cancel=true})
	step(&s,Cmd_Select_Part{0,false})
	step(&s,Cmd_Send_Flat{})
	vs := &s.app.vector_space
	part := vs.items[len(vs.items)-1]
	step(&s,Cmd_Set_Flat_Transform{part.id,{20,30},37})
	pos,rot := flat_item_world_pose(vs,&vs.items[len(vs.items)-1])
	slot := proj_pool_slot(&vs.proj_pool,part.proj_id)
	if !testing.expect(t,slot >= 0) { return }
	basis := vs.proj_pool.bases[slot]
	step(&s,Cmd_Draw{action=.Tool,tool=.Line})
	step(&s,Cmd_Draw{action=.Mode,mode=3})
	for dist in ([2]f64{5,100}) {
		pt := planar_project_point_ortho(basis,start+axis*22+along*dist)
		step(&s,Cmd_Draw{action=.Point,p=flat_map_point_sheet_mm(pos,rot,vs.proj_pool.bboxes[slot],pt),free=true})
	}
	rp := Render_Scene_Params{has_design_rect=true}
	score_refresh(&s.app,snap,&rp)
	testing.expect(t,len(rp.score_vertices) > 20)
	for v in rp.score_vertices { testing.expect(t,abs(v.pos.x-22) < 0.001) }
	// Picking the outer cylinder as the support must move the existing score
	// onto the inner radius, including the curved portion beyond the tangent.
	step(&s,Cmd_Set_Flat_Face{part.id,skins[0]})
	score_refresh(&s.app,snap,&rp)
	center := Vec3_f64{0,-112.58222,103.65965}+cross64(axis,along)*33.68736504554
	inner := 0
	for v in rp.score_vertices {
		d := Vec3_f64{0,f64(v.pos.y)-center.y,f64(v.pos.z)-center.z}
		if dot64(d,along) <= 0.01 { continue }
		testing.expect(t,abs(length64(d)-30.68736504554) < 0.001)
		inner += 1
	}
	testing.expect(t,inner > 20)
	step(&s,Cmd_Undo{})
	id := vs.items[len(vs.items)-1].id
	step(&s,Cmd_Set_Flat_Transform{id,{1000,1000},0})
	score_refresh(&s.app,snap,&rp)
	testing.expect(t,len(rp.score_vertices) == 0)
	step(&s,Cmd_Undo{})
	score_refresh(&s.app,snap,&rp)
	testing.expect(t,len(rp.score_vertices) > 20)
	step(&s,Cmd_Undo{})
	score_refresh(&s.app,snap,&rp)
	testing.expect(t,len(rp.score_vertices) == 0)
	step(&s,Cmd_Undo{})
	step(&s,Cmd_Undo{})
}

@(test)
integration_single_bend :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	raw, err := os.read_entire_file("tests/golden/layflat_valid.brp0", context.temp_allocator)
	if !testing.expect(t, err == nil) { return }
	m, load_err := brep_load_from_bytes(raw)
	if !testing.expect(t, load_err == .None && len(m.bodies) > 585) { return }
	ci := int(m.bodies[140].component_idx)
	testing.expect(t, brep_component_name(&m, ci) == "Component124")
	ca := brep_analyze_component(&m, ci)
	_, flat_ok := fold_single_bend(&m, 585, ca, false)
	testing.expect(t, !flat_ok)
	bad := ca
	bad.default_back_face = ca.default_front_face
	_, same_side := fold_single_bend(&m, 140, bad, false)
	testing.expect(t, !same_side)

	for flip in ([2]bool{false, true}) {
		proj, perr := project_component_flat(&m, ci, ca, flip, context.temp_allocator)
		if !testing.expect(t, perr == .None) { return }
		b, ok := fold_single_bend(&m, 140, ca, flip)
		if !testing.expect(t, ok, "register folded and flat skins") { return }
		testing.expect(t, math.abs(b.width-140) < 1e-4 && math.abs(b.straight-34.46764) < 1e-4)
		testing.expect(t, math.abs(b.developed-69.58261) < 1e-4 && math.abs(b.angle-2.1739562163) < 1e-8)

		// Independent landmarks from the flat and folded end edges, in assembly mm.
		outer := proj.basis.n.z > 0
		start := Vec3_f64{0,-81.57002,118.99790}
		seam := Vec3_f64{0,-111.02407,101.09603}
		end := Vec3_f64{0,-107.64096,46.87100}
		radius := 30.68736504554
		if outer {
			start = {0,-83.12816,121.56153}
			seam = {0,-112.58222,103.65965}
			end = {0,-108.86837,44.13358}
			radius += 3
		}
		along, _ := normalize64(seam-start)
		axis := Vec3_f64{1,0,0}
		center := seam + cross64(axis, along)*radius
		sample := proc(t: ^testing.T, b: Single_Bend, basis: Planar_Basis, seam, along, center: Vec3_f64, radius, x, y: f64) -> Vec3_f64 {
			flat := seam + along*y + Vec3_f64{x,0,0}
			p, valid := fold_point(b, basis, planar_project_point_ortho(basis, flat))
			testing.expect(t, valid && math.abs(p.x-x) < 1e-4)
			if y <= 0 {
				testing.expect(t, length64(p-flat) < 1e-4)
			} else {
				d := p-center
				d.x = 0
				testing.expect(t, math.abs(length64(d)-radius) < 1e-4)
				testing.expect(t, math.abs(dot64(d,along)-radius*math.sin(y*b.angle/b.developed)) < 1e-4)
			}
			return p
		}
		// Longitudinal score, including both free ends and the tangent transition.
		for i in 0 ..= 64 {
			y := (b.straight+b.developed)*f64(i)/64-b.straight
			p := sample(t,b,proj.basis,seam,along,center,radius,17,y)
			if i == 64 { testing.expect(t, length64(p-end-axis*17) < 1e-4) }
		}
		left := sample(t,b,proj.basis,seam,along,center,radius,0,-0.0001)
		right := sample(t,b,proj.basis,seam,along,center,radius,0,0.0001)
		testing.expect(t, length64(left-right) < 0.001)
		// Circular score and the four sides of a rectangular engraving.
		corners := [4]Vec2_f64{{-20,-5},{20,-5},{20,5},{-20,5}}
		for i in 0 ..< 64 {
			a := 2*math.PI*f64(i)/64
			sample(t,b,proj.basis,seam,along,center,radius,10*math.cos(a),10*math.sin(a))
			j := i/16
			q := corners[j] + (corners[(j+1)%4]-corners[j])*(f64(i%16)/16)
			sample(t,b,proj.basis,seam,along,center,radius,q.x,q.y)
		}
		_, outside := fold_point(b, proj.basis, planar_project_point_ortho(proj.basis, seam+axis*71))
		testing.expect(t, !outside)
		_, beyond := fold_point(b, proj.basis, planar_project_point_ortho(proj.basis, seam+along*70))
		testing.expect(t, !beyond)
		wrong_side := proj.basis
		wrong_side.origin += proj.basis.n*ca.thickness_mm
		_, wrong := fold_point(b, wrong_side, planar_project_point_ortho(proj.basis, seam))
		testing.expect(t, !wrong)
	}
}

@(test)
integration_layflat_valid :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s, t, ".build/out/layflat_valid") { return }
	defer scenario_end(&s, ".build/state_layflat_valid.json", 81, 586, 6330)

	// Exercises: loading real Fusion 360 v2 assembly (92 components, 79 unique leaf parts,
	// 154 nodes, 586 bodies including sheet-metal flat-only companion & 444 score surfaces),
	// selecting all parts, sending all 79 unique parts flat without warnings, and exporting
	// PNG, SVG, and DXF.

	step(&s, Cmd_Load_File{"tests/golden/layflat_valid.brp0"})
	step(&s, Cmd_Select_All_Parts{})
	step(&s, Cmd_Send_Flat{skip_non_flat = false})
	step(&s, Cmd_Render_PNG{"layflat_valid.png", 1600, 900, ""})
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "layflat_valid.svg"})
	step(&s, Cmd_Export_DXF{face_id = max(u32), out_path = "layflat_valid.dxf"})
}

@(test)
integration_saved_joints :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/saved_joints") { return }
	defer app_destroy(&s.app)
	for sample in ([2]string{"tab_slots","notches"}) {
		step(&s,Cmd_New_Project{})
		step(&s,Cmd_Load_Sample{sample})
		step(&s,Cmd_Select_All_Parts{})
		step(&s,Cmd_Send_Flat{})
		if sample == "tab_slots" {
			step(&s,Cmd_Select_Flat{4,false})
			cli(&s,"slot_mode on")
			cli(&s,"expect_slot_count 0")
			cli(&s,"slot_box add -10000 -10000 10000 10000")
			step(&s,Cmd_Save_Project{path="manual.plyp"})
			step(&s,Cmd_Load_Project{path="manual.plyp"})
			cli(&s,"slot_mode on")
			cli(&s,"expect_slot_count 1")
			cli(&s,"reset_slots")
			cli(&s,"expect_slot_count 0")
			cli(&s,"slot_mode off")
		}
		step(&s,Cmd_Clear_Selection{})
		step(&s,Cmd_Detect_Tab_Slots{JOINT_DEFAULT_CLEARANCE})
		cli(&s,"tab_mode on")
		cli(&s,"expect_tab_count 1")
		cli(&s,"tab_box remove -10000 -10000 10000 10000")
		cli(&s,"tab_mode off")
		step(&s,Cmd_Save_Project{path="joints.plyp"})
		step(&s,Cmd_Load_Project{path="joints.plyp"})
		cli(&s,"tab_mode on")
		cli(&s,"expect_tab_count 0")
		cli(&s,"reset_tabs")
		cli(&s,"expect_tab_count 1")
		if sample == "tab_slots" {
			cli(&s,"slot_mode on")
			cli(&s,"expect_slot_count 1")
		} else {
			cli(&s,"notch_mode on")
			cli(&s,"expect_notch_count 1")
		}
	}
}

@(test)
integration_save_undo :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s, t, ".build/out/save_undo") { return }
	defer scenario_end(&s, ".build/state_save_undo.json", 2, 0, 0)

	// Headless Undo/Redo & .plyp Project Persistence Verification
	step(&s, Cmd_Load_Sample{"fusion_v1"})
	step(&s, Cmd_Select_Node{node_idx = 0})
	step(&s, Cmd_Send_Flat{skip_non_flat = false})
	step(&s, Cmd_Add_Sheet{size_mm = {304.8, 304.8}})
	step(&s, Cmd_Select_Flat{3, false})
	step(&s, Cmd_Translate_Selected_Flats{delta_mm = {35, 20}})
	step(&s, Cmd_Rotate_Selected_Flats{delta_deg = 90})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Redo{})
	step(&s, Cmd_Split_Panel{PANEL_NULL, .Down, .Profiler})
	step(&s, Cmd_Open_View{panel_id = PANEL_NULL, view_kind = .Versions})
	step(&s, Cmd_Save_Project{path = "save_undo.plyp"})
	step(&s, Cmd_Reset_Layout{})
	step(&s, Cmd_Load_Sample{"fusion_v2"})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Load_Project{path = "save_undo.plyp"})
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "save_undo.svg"})
	step(&s, Cmd_Render_PNG{"save_undo.png", 1280, 720, ""})
	step(&s, Cmd_New_Project{})
	step(&s, Cmd_Add_Sheet{size_mm = {100, 200}})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_New_Project{})
}

@(test)
integration_missing_parts :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s, t, ".build/out/missing_parts") { return }
	defer scenario_end(&s, ".build/state_missing_parts.json", 4, 3, 24)

	// 1. Load cabinet_v1 and lay SidePanel_L (0) and BackBrace (2) flat -> TopShelf (1) stays unlaid
	step(&s, Cmd_Load_Sample{"cabinet_v1"})
	step(&s, Cmd_Select_Part{0, false})
	step(&s, Cmd_Select_Part{2, true})
	step(&s, Cmd_Send_Flat{skip_non_flat = false})

	// 2. Verify visibility commands (show_all -> isolate_laid -> render PNG -> isolate_unlaid)
	step(&s, Cmd_Set_Flat_Transform{3,{30,30},0})
	step(&s, Cmd_Set_Flat_Transform{4,{30,160},0})
	step(&s, Cmd_Show_All{})
	step(&s, Cmd_Isolate_Laid{})
	step(&s, Cmd_Set_Camera{38, 30, 340})
	step(&s, Cmd_Render_PNG{"view_hybrid.png", 1280, 720, ""})
	step(&s, Cmd_Isolate_Unlaid{})
	step(&s, Cmd_Collapse_All_Child_Nodes{node_idx = max(u32)})

	step(&s, Cmd_Load_Sample{"cabinet_v2"})
	step(&s, Cmd_Render_PNG{"missing.png", 1280, 720, ""})
	step(&s, Cmd_Save_Project{path = "missing.plyp"})
	step(&s, Cmd_Load_Project{path = "missing.plyp"})
	vs := &s.app.vector_space
	brace := &vs.items[vector_space_find_by_id(vs,4)]
	testing.expect(t, brace.missing && brace.proj_id != PROJ_ID_NONE)
	testing.expect_value(t,brace.host_sheet_id,u32(1))
	testing.expect_value(t,brace.pos_mm,Vec2_f64{30,160})
	step(&s, Cmd_Render_PNG{"reopened.png", 1280, 720, ""})
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "updated.svg"})
	step(&s, Cmd_Export_DXF{face_id = max(u32), out_path = "updated.dxf"})
	svg,err := os.read_entire_file(".build/out/missing_parts/updated.svg",context.temp_allocator)
	testing.expect(t,err == nil && strings.contains(string(svg),"SidePanel_L") && !strings.contains(string(svg),"BackBrace"))
	vr := s.app.ui.vector_rect
	testing.expect_value(t,app_pick_vector_item(vs,vr,vector_mm_to_screen(vs,vr,{30,175})),brace.id)
	step(&s,Cmd_Select_Flat{brace.id,false})
	step(&s,Cmd_Delete_Selected_Flats{})
	testing.expect_value(t,vector_space_find_by_id(vs,4),-1)
	step(&s,Cmd_Undo{})
	testing.expect(t,vs.items[vector_space_find_by_id(vs,4)].missing)
}

@(test)
integration_mapped_resave :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/resave") { return }
	defer scenario_end(&s,".build/resave.json",2,9,51)
	step(&s,Cmd_Load_Sample{"fusion_v1"})
	step(&s,Cmd_Save_Project{path="original.plyp"})
	step(&s,Cmd_Load_Project{path="original.plyp"})
	app := &s.app
	blob := app_find_brep_blob(app,app.curr_blob_id)
	if !testing.expect(t,blob != nil) { return }
	expected := hash_bytes_simd(blob.bytes)
	before := len(app.versions.ids)
	app.headless = false
	for path in ([3]string{"original.plyp","original.plyp","copy.plyp"}) {
		if !testing.expect(t,app_execute_command(app,Cmd_Save_Project{path=path})) { break }
		app_wait_idle(app)
		testing.expect(t,app.async_save.result_ok)
		app_consume_async_save(app)
		testing.expect(t,verify_invariants(app))
	}
	app.headless = true
	step(&s,Cmd_Load_Project{path="copy.plyp"})
	testing.expect_value(t,len(app.versions.ids),before+3)
	testing.expect_value(t,hash_bytes_simd(app_find_brep_blob(app,app.curr_blob_id).bytes),expected)
}

@(test)
test_project_restore_shared_artwork :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,1)) { return }
	defer app_destroy(&app)
	path := ".build/restore-shared.plyp"
	defer _ = os.remove(path)
	vs := &app.vector_space
	if !testing.expect(t,app_execute_command(&app,Cmd_Load_Sample{"fusion_v1"})) { return }
	path_insert(vs,[]Draw_Curve{{a={0,0},b={10,0}},{a={10,0},b={10,5}}},false)
	id := vs.art_nodes[vs.curves[0].ends.y].id
	if !testing.expect(t,app_execute_command(&app,Cmd_Save_Project{path=path})) { return }
	version := app.versions.active_id
	if !testing.expect(t,app_execute_command(&app,Cmd_Load_Sample{"fusion_v2"})) { return }

	// Same number of curves, different connectivity. The previous table
	// cannot describe the restored model, even when its length matches.
	testing.expect(t,art_execute(vs,{op=.Break,edge=vs.curves[0].id,side=1}))
	contour_table_sync(vs)
	testing.expect_value(t,len(vs.art_nodes),4)
	app.headless = false
	if !testing.expect(t,app_execute_command(&app,Cmd_Restore_Version{version_id=version})) { return }
	testing.expect(t,app.async_load.in_flight)
	app_wait_idle(&app)
	app_consume_async_load(&app)
	testing.expect_value(t,app.versions.active_id,version)
	testing.expect_value(t,len(vs.art_nodes),3)
	testing.expect_value(t,len(vs.contours.paths),1)
	testing.expect(t,vs.curves[0].ends.y==vs.curves[1].ends.x)
	if !testing.expect(t,app_execute_command(&app,Cmd_Save_Project{path=path})) { return }
	app_wait_idle(&app)
	testing.expect(t,app.async_save.result_ok)
	app_consume_async_save(&app)
	app.headless = true
	if !testing.expect(t,app_execute_command(&app,Cmd_Load_Project{path=path})) { return }
	testing.expect_value(t,len(vs.art_nodes),3)
	testing.expect_value(t,vs.art_nodes[vs.curves[0].ends.y].id,id)
	testing.expect(t,vs.curves[0].ends.y==vs.curves[1].ends.x)
}

@(test)
test_project_expanded_endpoints :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,1)) { return }
	defer app_destroy(&app)
	vs := &app.vector_space
	path := ".build/expanded-endpoints.plyp"
	defer _ = os.remove(path)
	path_insert(vs,[]Draw_Curve{{a={0,0},b={10,0}},{a={10,0},b={10,5}}},false)
	if !testing.expect(t,app_execute_command(&app,Cmd_Save_Project{path=path})) { return }
	original,err := os.read_entire_file(path,context.temp_allocator)
	if !testing.expect(t,err==nil) { return }
	art := art_snapshot(vs,context.temp_allocator)
	art.nodes = []Art_Node{art.nodes[0],art.nodes[1],art.nodes[1],art.nodes[2]}
	art.edges[1].ends = {2,3}
	inp := PLYP2_Serialize_Input{str_pool=&vs.str_pool,proj_pool=&vs.proj_pool,versions=&app.versions,artwork=art}
	// Only existing files can be recovered. Refuse to publish this graph.
	testing.expect(t,project_write_atomic(path,nil,&inp)==os.General_Error.Invalid_File)
	after,read_err := os.read_entire_file(path,context.temp_allocator)
	testing.expect(t,read_err==nil && string(after)==string(original))

	// Reproduce the old on-disk representation without using the save guard.
	for conflict in ([2]bool{true,false}) {
		art.nodes[2].position.x = conflict ? 11 : 10
		f,open_err := os.create(path)
		if !testing.expect(t,open_err==nil) { return }
		testing.expect(t,project_stream(f,&inp)==nil)
		testing.expect(t,os.close(f)==nil)
		testing.expect_value(t,app_execute_command(&app,Cmd_Load_Project{path=path}),!conflict)
	}
	testing.expect_value(t,len(vs.art_nodes),3)
	testing.expect(t,vs.curves[0].ends.y==vs.curves[1].ends.x)
	testing.expect_value(t,vs.art_nodes[vs.curves[1].ends.x].position,Vec2_f64{10,0})
}

@(test)
test_project_model_integrity :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,1)) { return }
	defer app_destroy(&app)
	path := ".build/integrity-original.plyp"
	bad := ".build/integrity-corrupt.plyp"
	defer _ = os.remove(path)
	defer _ = os.remove(bad)
	for cmd in ([]Command{Cmd_Load_Sample{"fusion_v1"}, Cmd_Save_Project{path=path},
	                      Cmd_Load_Sample{"fusion_v2"}, Cmd_Save_Project{path=path},
	                      Cmd_Load_Project{path=path}}) {
		if !testing.expect(t,app_execute_command(&app,cmd)) { return }
	}
	version := app.versions.active_id
	current := app.curr_blob_id
	if !testing.expect(t,len(app.brep_blobs)==2) { return }
	original,err := os.read_entire_file(path,context.temp_allocator)
	if !testing.expect(t,err==nil) { return }
	hdr := (^PLYP2_Header)(raw_data(original))
	views := make([dynamic]BRep_Blob_Entry,context.temp_allocator)
	if !testing.expect(t,plyp2_blob_views(original,hdr^,&views)) { return }

	// A missing page can still be structurally valid. Check both the active
	// model and the one only referenced by an older version.
	for b in views {
		saved := b.bytes[len(b.bytes)/2]
		b.bytes[len(b.bytes)/2] ~= 1
		testing.expect(t,os.write_entire_file(bad,original)==nil)
		b.bytes[len(b.bytes)/2] = saved
		testing.expect(t,!app_execute_command(&app,Cmd_Load_Project{path=bad}))
		testing.expect(t,app.curr_blob_id==current && app.versions.active_id==version)
		previous := app_get_snapshot(&app)
		app.headless = false
		if !testing.expect(t,app_execute_command(&app,Cmd_Load_Project{path=bad})) { return }
		app_wait_idle(&app)
		testing.expect(t,!app.async_load.result_ok)
		if b.id != current {
			testing.expect(t,app.async_load.preview != nil && app.async_load.arrange_ready)
		}
		app_consume_async_load(&app)
		app_wait_idle(&app)
		app.headless = true
		testing.expect(t,app_get_snapshot(&app) == previous && app.versions.active_id == version)
	}

	// Simulate a lost page reaching the save worker. The good destination
	// must survive unchanged, and the failed save must roll back its version.
	history := &app.brep_blobs[0]
	if history.id == current { history = &app.brep_blobs[1] }
	n := min(len(history.bytes),4096)
	backup := make([]u8,n,context.temp_allocator)
	copy(backup,history.bytes[:n])
	for &v in history.bytes[:n] { v = 0 }
	app.headless = false
	testing.expect(t,app_execute_command(&app,Cmd_Save_Project{path=path}))
	app_wait_idle(&app)
	testing.expect(t,!app.async_save.result_ok)
	app_consume_async_save(&app)
	app.headless = true
	copy(history.bytes[:n],backup)
	testing.expect_value(t,app.versions.active_id,version)
	after,read_err := os.read_entire_file(path,context.temp_allocator)
	testing.expect(t,read_err==nil && string(after)==string(original))
	testing.expect(t,app_execute_command(&app,Cmd_Save_Project{path=path}))
	testing.expect(t,app_execute_command(&app,Cmd_Load_Project{path=path}))
}

@(test)
integration_versioning :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s, t, ".build/out/versioning") { return }
	defer scenario_end(&s, ".build/state_versioning.json", 5, 9, 51)

	// Headless Versioning, Pre-Update Checkpoint & Proj_Pool Verification
	step(&s, Cmd_Load_Sample{"fusion_v1"})
	step(&s, Cmd_Select_Node{node_idx = 0})
	step(&s, Cmd_Send_Flat{skip_non_flat = false})
	step(&s, Cmd_Select_Flat{3, false})
	step(&s, Cmd_Duplicate_Selected_Flats{})
	step(&s, Cmd_Create_Version{label = "Initial", trigger = .Manual_Checkpoint})
	step(&s, Cmd_Save_Project{path = "versioning_test.plyp"})
	step(&s, Cmd_Load_Sample{"fusion_v2"})
	step(&s, Cmd_Save_Project{path = "versioning_test.plyp"})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Redo{})
	step(&s, Cmd_Restore_Version{version_id = 3})
	step(&s, Cmd_Load_Project{path = "versioning_test.plyp"})
	step(&s, Cmd_Restore_Version{version_id = 3})
	step(&s, Cmd_Save_Project{path = "versioning_test.plyp"})
	step(&s, Cmd_Load_Project{path = "versioning_test.plyp"})
	step(&s, Cmd_Restore_Version{version_id = 3})
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "versioning_test.svg"})
}

@(test)
integration_shift_drawing :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/shift") { return }
	defer scenario_end(&s,".build/shift.json",7,0,0)
	app := &s.app
	vs := &app.vector_space
	for d in ([8]Vec2_f64{{10,0},{10,10},{0,10},{-10,10},{-10,0},{-10,-10},{0,-10},{10,-10}}) {
		testing.expect_value(t,draw_lock_delta(d+draw_perp(d)*0.1),d)
	}
	testing.expect_value(t,draw_lock_delta({}),Vec2_f64{})
	cli(&s,"draw qw")
	cli(&s,"draw free 50 50")
	cli(&s,"draw free 90 54 shift")
	expect_curve(&s,0,{50,50},{90,50})
	cli(&s,"draw free 81 61 shift")
	expect_curve(&s,1,{90,50},{80,60})
	cli(&s,"draw qc")
	cli(&s,"draw free 100 100")
	cli(&s,"draw free 102 120 shift")
	testing.expect_value(t,vs.art_nodes[vs.curves[2].ends[0]].position,Vec2_f64{100,120})
	cli(&s,"draw qa")
	cli(&s,"draw 2")
	cli(&s,"draw free 200 200")
	cli(&s,"draw free 220 201 shift")
	cli(&s,"draw free 203 250 shift")
	expect_curve(&s,3,{220,200},{200,220})
	for tool in ([2]Draw_Tool{.Arc,.Circle}) {
		state := Draw_State{tool=tool,mode=tool == .Arc ? 1 : 3,count=2,p={0,0},q={20,0}}
		p,_,origin,show := draw_placement(vs,&state,{21,12},{},true,true)
		testing.expect(t,show && origin == state.q && p == Vec2_f64{20,12})
		_,n := draw_construct(state,p,{})
		testing.expect_value(t,n,1)
	}
	state := Draw_State{tool=.Line,count=1,p={20,50}}
	snapped,_,_,_ := draw_placement(vs,&state,{49.9,50.1},{},true,false)
	testing.expect_value(t,snapped,Vec2_f64{50,50})
	state.p.y = 51
	locked,_,_,_ := draw_placement(vs,&state,{49.9,50.1},{},true,false)
	testing.expect_value(t,locked,Vec2_f64{49.9,51})
	state.tool = .Rectangle
	square,_,_,_ := draw_placement(vs,&state,{32,48},{},true,true)
	testing.expect_value(t,square,Vec2_f64{32,39})

	cli(&s,"draw qe")
	if !testing.expect(t,render_init_headless(&app.renderer,1280,720,&app.ui.font)) { return }
	input := UI_Input{viewport_w=1280,viewport_h=720,dt=0.016,ctrl=true}
	app_gui_frame(app,input)
	app_gui_frame(app,input)
	vr := app.ui.vector_rect
	a := rect_center(vr)
	input.mouse_pos = a
	input.mouse_left_dn,input.mouse_left = true,true
	app_gui_frame(app,input)
	input.mouse_left_dn,input.shift = false,true
	input.mouse_pos += {28,4}
	app_gui_frame(app,input)
	input.mouse_left_dn,input.mouse_left,input.mouse_left_up = false,false,true
	app_gui_frame(app,input)
	input.mouse_left_up,input.shift = false,true
	input.mouse_pos = a+{100,18}
	undo := app.undo_cursor
	app_gui_frame(app,input)
	testing.expect(t,render_save_png(&app.renderer,".build/out/shift/guides.png",""))
	testing.expect_value(t,app.undo_cursor,undo)
	input.mouse_left_dn,input.mouse_left = true,true
	app_gui_frame(app,input)
	input.mouse_left_dn,input.shift = false,false
	input.mouse_pos += {4,30}
	app_gui_frame(app,input)
	input.mouse_left,input.mouse_left_up = false,true
	app_gui_frame(app,input)
	if !testing.expect_value(t,len(vs.curves),5) { return }
	pen := art_to_draw(vs,&vs.curves[4])
	testing.expect(t,draw_len(pen.u-pen.a-Vec2_f64{28,0}/f64(vs.zoom))<1e-6)
	testing.expect(t,math.abs(pen.b.y-pen.a.y)<1e-8 && math.abs(pen.b.x-pen.a.x-100/f64(vs.zoom))<1e-6)
	testing.expect(t,draw_len(pen.b-pen.v-Vec2_f64{4,30}/f64(vs.zoom))<1e-6)
	input.mouse_left_up,input.shift = false,true
	input.mouse_pos = a+{60,-40}
	for tool in ([2]Draw_Tool{.Off,.Nodes}) {
		testing.expect(t,app_execute_command(app,Cmd_Draw{action=.Tool,tool=tool}))
		testing.expect(t,app_execute_command(app,Cmd_Draw{action=.Select,index=4}))
		app_begin_vector_transform(app,a)
		app_gui_frame(app,input)
		testing.expect(t,app.vec_transform_active)
		path := tool == .Off ? ".build/out/shift/normal.png" : ".build/out/shift/edit.png"
		testing.expect(t,render_save_png(&app.renderer,path,""))
		app_cancel_vector_transform(app)
		testing.expect_value(t,vs.art_nodes[vs.curves[4].ends[0]].position,pen.a)
	}
	testing.expect(t,verify_invariants(app))
}

@(test)
integration_offset_join_default :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/offset-default") { return }
	app := &s.app
	vs := &app.vector_space
	count := vector_space_total_count(vs)
	defer scenario_end(&s,".build/state_offset_default.json",count,0,0)
	step(&s,Cmd_Draw{action=.Tool,tool=.Rectangle})
	step(&s,Cmd_Draw{action=.Point,p={10,10},free=true})
	step(&s,Cmd_Draw{action=.Point,p={30,20},free=true})
	step(&s,Cmd_Draw{action=.Tool,tool=.Offset})
	testing.expect_value(t,app.draw.join,Draw_Join.Round)

	// The first pass uses the untouched default. Keep the public command
	// numbers independent from the order in which tools are initialized.
	for style,pass in ([4]Draw_Join{.Round,.Corner,.Round,.Bevel}) {
		if pass>0 {
			step(&s,Cmd_Draw{action=.Tool,tool=.Offset})
			step(&s,Cmd_Draw{action=.Select,index=0})
			step(&s,Cmd_Draw{action=.Join_Style,mode=pass-1})
			step(&s,Cmd_Draw{action=.Tool,tool=.Off})
			step(&s,Cmd_Draw{action=.Tool,tool=.Offset})
		}
		testing.expect_value(t,app.draw.join,style)
		testing.expect_value(t,len(draw_selected_source(vs)),4)
		step(&s,Cmd_Draw{action=.Offset_Distance,p={2,0}})
		step(&s,Cmd_Draw{action=.Point,p={20,5},free=true})
		out := draw_selected_source(vs)
		edges := style==.Corner ? 4 : 8
		testing.expect_value(t,len(out),edges)
		testing.expect_value(t,vector_space_total_count(vs),count+4+edges)
		arcs := 0
		for c in out { if c.kind==.Arc { arcs+=1 } }
		testing.expect_value(t,arcs,style==.Round ? 4 : 0)
		want := f64(24*14)
		if style==.Round { want-=4*(4-math.PI) }
		if style==.Bevel { want-=8 }
		testing.expect(t,math.abs(draw_area2(out)*0.5-want)<1e-6)
		step(&s,Cmd_Undo{})
		testing.expect_value(t,vector_space_total_count(vs),count+4)
		testing.expect_value(t,app.draw.join,style)
		step(&s,Cmd_Redo{})
		testing.expect_value(t,vector_space_total_count(vs),count+4+edges)
		testing.expect_value(t,app.draw.join,style)
		step(&s,Cmd_Undo{})
	}
	testing.expect_value(t,vector_space_total_count(vs),count+4)
	step(&s,Cmd_New_Project{})
	step(&s,Cmd_Draw{action=.Tool,tool=.Offset})
	testing.expect_value(t,app.draw.join,Draw_Join.Round)
}

@(test)
integration_wide_offset :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/wide-offset",true) { return }
	step(&s,Cmd_Draw{action=.Import,file=offset_files[1]})
	app := &s.app
	count := vector_space_total_count(&app.vector_space)
	defer scenario_end(&s,".build/state_wide_offset.json",count,0,0)
	app.headless=false
	defer app.headless=true
	step(&s,Cmd_Draw{action=.Tool,tool=.Offset})
	// A canceled pending click must not publish a partial Bevel or
	// insert a history entry before the subsequent Round operation.
	undo := app.undo_cursor
	step(&s,Cmd_Draw{action=.Join_Style,mode=2})
	step(&s,Cmd_Draw{action=.Offset_Distance,p={25,0}})
	step(&s,Cmd_Draw{action=.Point,p={-1,-1},free=true})
	testing.expect(t,app.draw.pending)
	step(&s,Cmd_Draw{action=.Tool,tool=.Off})
	draw_finish_solve(app)
	worker_pool_wait_idle(&app.pool)
	draw_finish_solve(app)
	_ = app_drain_commands(app)
	testing.expect(t,!app.draw.pending && app.draw.tool==.Off)
	testing.expect_value(t,app.undo_cursor,undo)
	testing.expect_value(t,vector_space_total_count(&app.vector_space),count)
	testing.expect_value(t,len(draw_selected_source(&app.vector_space)),1198)
	step(&s,Cmd_Draw{action=.Tool,tool=.Offset})
	step(&s,Cmd_Draw{action=.Join_Style,mode=1})
	step(&s,Cmd_Draw{action=.Offset_Distance,p={5,0}})
	_,_,_ = draw_solve(app,{-1,-1},draw_selected_source(&app.vector_space))
	step(&s,Cmd_Draw{action=.Offset_Distance,p={110,0}})
	step(&s,Cmd_Draw{action=.Point,p={-1,-1},free=true})
	for _ in 0 ..< 3 {
		worker_pool_wait_idle(&app.pool)
		if !app.draw.pending { break }
		draw_finish_solve(app)
		_ = app_drain_commands(app)
	}
	testing.expect(t,!app.draw.pending && app.draw.changed)
	result := draw_selected_source(&app.vector_space)
	verify_offset_invariants(t,result)
	testing.expect(t,math.abs(draw_area2(result)*0.5-124916.98)<5)
	after := vector_space_total_count(&app.vector_space)
	testing.expect(t,after>count)
	app.headless=true
	step(&s,Cmd_Export_SVG{face_id=max(u32),out_path="wide.svg",selection_only=true})
	step(&s,Cmd_Export_DXF{face_id=max(u32),out_path="wide.dxf",selection_only=true})
	step(&s,Cmd_Undo{})
	testing.expect_value(t,vector_space_total_count(&app.vector_space),count)
	step(&s,Cmd_Redo{})
	testing.expect_value(t,vector_space_total_count(&app.vector_space),after)
	step(&s,Cmd_Undo{})
}

@(test)
integration_svg_offset :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/offset") { return }
	defer scenario_end(&s,".build/state_offset.json",209,0,0)
	step(&s,Cmd_Draw{action=.Import,file=offset_files[0]})
	step(&s,Cmd_Draw{action=.Tool,tool=.Offset})
	step(&s,Cmd_Draw{action=.Join_Style,mode=1})
	step(&s,Cmd_Draw{action=.Offset_Distance,p={0.2,0}})
	step(&s,Cmd_Draw{action=.Point,p={-1,-1},free=true})
	original := vector_space_total_count(&s.app.vector_space)
	testing.expect(t,original>209)
	step(&s,Cmd_Export_SVG{face_id=max(u32),out_path="round.svg",selection_only=true})
	step(&s,Cmd_Export_DXF{face_id=max(u32),out_path="round.dxf",selection_only=true})
	step(&s,Cmd_Undo{})
	testing.expect_value(t,vector_space_total_count(&s.app.vector_space),209)
	step(&s,Cmd_Redo{})
	testing.expect_value(t,vector_space_total_count(&s.app.vector_space),original)
	step(&s,Cmd_Undo{})
}

@(test)
integration_drawing :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s, t, ".build/out/drawing") { return }
	defer scenario_end(&s, ".build/state_drawing.json", 3206, 0, 0)

	// Arrange tools. Geometry stays free until bound.
	step(&s, Cmd_Load_Sample{"cabinet_v1"})
	step(&s, Cmd_Draw{action = .Tool, tool = .Line})
	step(&s, Cmd_Draw{action = .Mode, mode = 3})
	step(&s, Cmd_Draw{action = .Point, p = {10, 40}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {110, 40}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {40, 10}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {40, 80}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {75, 10}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {75, 80}, free = true})
	testing.expect_value(t, len(s.app.vector_space.curves), 3)
	cli(&s,"draw part")
	cli(&s,"draw expect_selected 0")
	idx,_ := arrange_pick_artwork(&s.app,{40,40})
	testing.expect(t,idx < 0)
	cli(&s,"draw auto Everything")
	for &c in s.app.vector_space.curves {
		testing.expect(t, !art_selected(&c))
	}
	cli(&s,"draw hybrid")
	idx,_ = arrange_pick_artwork(&s.app,{40,40})
	testing.expect(t,idx >= 0)
	step(&s, Cmd_Clear_Selection{})
	step(&s, Cmd_Draw{action = .Auto_Select, filter = .Nodes})
	testing.expect(t, s.app.draw.tool != .Off)
	cli(&s, "draw expect_selected 3")
	step(&s, Cmd_Draw{action = .Auto_Select, filter = .Everything})
	cli(&s, "draw expect_selected 3")
	step(&s, Cmd_Clear_Selection{})
	step(&s, Cmd_Draw{action = .Tool, tool = .Trim})
	step(&s, Cmd_Draw{action = .Point, p = {60, 40}, free = true})
	testing.expect_value(t, len(s.app.vector_space.curves), 4)
	expect_curve(&s, 0, {10, 40}, {40, 40})
	step(&s, Cmd_Undo{})
	testing.expect_value(t, len(s.app.vector_space.curves), 3)
	step(&s, Cmd_Redo{})
	testing.expect_value(t, len(s.app.vector_space.curves), 4)
	step(&s, Cmd_Draw{action = .Tool, tool = .Extend})
	step(&s, Cmd_Draw{action = .Point, p = {39, 40}, free = true})
	expect_curve(&s, 0, {10, 40}, {75, 40})
	// Extension connects the right span. Undo to test offset on the original isolated span.
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Select, index = 0, additive = true})
	step(&s, Cmd_Draw{action = .Tool, tool = .Offset})
	step(&s, Cmd_Draw{action = .Mode, mode = 2})
	step(&s, Cmd_Draw{action = .Point, p = {20, 46}, free = true})
	testing.expect_value(t, len(s.app.vector_space.curves), 8)
	expect_curve(&s, 4, {10, 46}, {40, 46})
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "open_outline.svg", selection_only = true})
	step(&s, Cmd_Draw{action = .Tool, tool = .Mirror})
	step(&s, Cmd_Draw{action = .Mode, mode = 2})
	step(&s, Cmd_Draw{action = .Point, p = {95, 40}, free = true})
	testing.expect_value(t, len(s.app.vector_space.curves), 12)
	expect_curve(&s, 8, {180, 46}, {150, 46})
	step(&s, Cmd_Undo{})
	testing.expect_value(t, len(s.app.vector_space.curves), 8)
	step(&s, Cmd_Draw{action = .Tool, tool = .Rectangle})
	step(&s, Cmd_Draw{action = .Mode, mode = 3})
	step(&s, Cmd_Draw{action = .Point, p = {25, 110}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {80, 120}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {60, 155}, free = true})
	testing.expect_value(t, len(s.app.vector_space.curves), 12)
	step(&s, Cmd_Draw{action = .Tool, tool = .Circle})
	step(&s, Cmd_Draw{action = .Point, p = {155, 65}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {180, 65}, free = true})
	step(&s, Cmd_Draw{action = .Layer, layer = .Cut})
	step(&s, Cmd_Draw{action = .Tool, tool = .Arc})
	step(&s, Cmd_Draw{action = .Point, p = {110, 140}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {170, 140}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {140, 110}, free = true})
	expect_curve(&s, 13, {110, 140}, {170, 140})
	step(&s, Cmd_Draw{action = .Tool, tool = .Pen})
	step(&s, Cmd_Draw{action = .Point, p = {15, 200}, drag = {20, -30}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {85, 200}, drag = {20, 30}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {155, 200}, free = true})
	step(&s, Cmd_Draw{action = .Layer, layer = .Engrave})
	testing.expect_value(t, len(s.app.vector_space.curves), 16)
	step(&s, Cmd_Draw{action = .Tool, tool = .Nodes})
	step(&s, Cmd_Draw{action = .Mode, mode = 3})
	step(&s, Cmd_Draw{action = .Point, p = {35, 170}, drag = {0, -15}, free = true})
	step(&s, Cmd_Draw{action = .Mode, mode = 2})
	step(&s, Cmd_Draw{action = .Point, p = {85, 200}, drag = {5, -10}, free = true})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Tool, tool = .Line})
	step(&s, Cmd_Draw{action = .Point, p = {11, 40}})
	step(&s, Cmd_Draw{action = .Point, p = {10, 40.5}, free = true})
	testing.expect_value(t, len(s.app.vector_space.curves), 17)
	expect_curve(&s, 16, {10, 40}, {10, 40.5})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	step(&s, Cmd_Undo{})
	testing.expect_value(t, len(s.app.vector_space.curves), 16)
	step(&s, Cmd_Save_Project{path = "drawing.plyp"})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Select, index = 0, additive = true})
	step(&s, Cmd_Draw{action = .Delete})
	step(&s, Cmd_Load_Project{path = "drawing.plyp"})
	testing.expect_value(t, len(s.app.vector_space.curves), 16)
	expect_curve(&s, 14, {15, 200}, {90, 190})
	step(&s, Cmd_Render_PNG{"drawing.png", 1440, 820, ""})
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "drawing.svg"})
	step(&s, Cmd_Export_DXF{face_id = max(u32), out_path = "drawing.dxf"})

	// Keep the source whole. Clip only the copy and the part-only export.
	step(&s, Cmd_Select_Part{0, false})
	step(&s, Cmd_Send_Flat{skip_non_flat = false})
	step(&s, Cmd_Select_Flat{19, false})
	step(&s, Cmd_Draw{action = .Tool, tool = .Contours})
	step(&s, Cmd_Draw{action = .Point, p = {350, 30}, free = true})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	step(&s, Cmd_Draw{action = .Delete})
	testing.expect_value(t, len(s.app.vector_space.curves), 16)
	step(&s, Cmd_Draw{action = .Tool, tool = .Line})
	step(&s, Cmd_Draw{action = .Point, p = {310, 45}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {475, 45}, free = true})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	step(&s, Cmd_Draw{action = .Layer, layer = .Score})
	testing.expect_value(t, len(s.app.vector_space.curves), 17)
	cli(&s, "draw expect_projection 16 0")
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "free.svg"})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Select_Flat{19, false})
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "source_part_only.svg", selection_only = true})
	step(&s, Cmd_Duplicate_Selected_Flats{})
	step(&s, Cmd_Translate_Selected_Flats{delta_mm = {0, 110}})
	cli(&s, "draw expect_projection 16 2")
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "bound.svg"})
	step(&s, Cmd_Export_DXF{face_id = max(u32), out_path = "bound.dxf"})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Select, index = 16, additive = true})
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "bound_only.svg", selection_only = true})
	testing.expect_value(t, len(s.app.vector_space.curves), 17)
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Select_Flat{27, false})
	step(&s, Cmd_Rotate_Selected_Flats{delta_deg = 90})
	cli(&s, "draw expect_projection 16 2")
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "projected_rotated.svg", selection_only = true})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Render_PNG{"drawing_parts.png", 1440, 820, ""})

	// Retained preview with distant artwork. Both copies must keep the live projection.
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Select, index = 0, additive = true})
	step(&s, Cmd_Pattern_Selected_Flats{count_1 = 16, step_1_mm = {500, 0}, count_2 = 16, step_2_mm = {0, 500}, alternate_flip = false})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Select_Flat{19, false})
	step(&s, Cmd_Select_Flat{27, true})
	cli(&s, "preview_spacing 1.3 y")
	step(&s, Cmd_Render_PNG{"drawing_retained.png", 1440, 820, ""})
	step(&s, Cmd_Cancel_Spacing{})
	step(&s, Cmd_Render_PNG{"artwork_camera_start.png", 1440, 820, ""})
	step(&s, Cmd_Pan_Zoom_Vector{dpan_px = {140, 80}, wheel_delta = 2})
	step(&s, Cmd_Render_PNG{"artwork_camera_zoom.png", 1440, 820, ""})
	step(&s, Cmd_Pan_Zoom_Vector{dpan_px = {-140, -80}, wheel_delta = 0})
	step(&s, Cmd_Pan_Zoom_Vector{dpan_px = {0, 0}, wheel_delta = -2})
	step(&s, Cmd_Render_PNG{"artwork_camera_return.png", 1440, 820, ""})
	step(&s, Cmd_Undo{})
	testing.expect_value(t, len(s.app.vector_space.curves), 17)
	cli(&s, "draw expect_projection 16 2")

	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Tool, tool = .Rectangle})
	step(&s, Cmd_Draw{action = .Point, p = {10, 10}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {50, 50}, free = true})
	step(&s, Cmd_Draw{action = .Tool, tool = .Offset})
	step(&s, Cmd_Draw{action = .Join_Style, mode = 0})
	step(&s, Cmd_Draw{action = .Point, p = {25, 5}, free = true})
	expect_curve(&s, 21, {5, 5}, {55, 5})
	expect_curve(&s, 24, {5, 55}, {5, 5})

	// Midpoint, edge and intentional coincident strokes outside the sheet.
	step(&s, Cmd_Draw{action = .Tool, tool = .Line})
	step(&s, Cmd_Draw{action = .Mode, mode = 3})
	step(&s, Cmd_Draw{action = .Point, p = {-200, -100}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {-100, -100}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {-149, -99}})
	step(&s, Cmd_Draw{action = .Point, p = {-125, -99}})
	expect_curve(&s, 26, {-150, -100}, {-125, -100})
	step(&s, Cmd_Draw{action = .Point, p = {-200, -100}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {-100, -100}, free = true})
	expect_curve(&s, 27, {-200, -100}, {-100, -100})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Select, index = 25, additive = true})
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "coincident.svg", selection_only = true})
	step(&s, Cmd_Export_DXF{face_id = max(u32), out_path = "coincident.dxf", selection_only = true})

	// Chained lines are ordinary Arrange objects with shared edit points.
	step(&s, Cmd_Draw{action = .Tool, tool = .Line})
	step(&s, Cmd_Draw{action = .Point, p = {-300, 20}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {-260, 20}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {-260, 60}, free = true})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	testing.expect_value(t, len(s.app.vector_space.curves), 30)
	cli(&s, "box_select_mm -310 10 -250 70 2")
	step(&s, Cmd_Translate_Selected_Flats{delta_mm = {10, 10}})
	expect_curve(&s, 28, {-290, 30}, {-250, 30})
	step(&s, Cmd_Draw{action = .Connected, index = 29})
	step(&s, Cmd_Translate_Selected_Flats{delta_mm = {10, 0}})
	expect_curve(&s, 28, {-280, 30}, {-240, 30})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	step(&s, Cmd_Draw{action = .Point, p = {-240, 30}, drag = {5, 5}, free = true})
	expect_curve(&s, 28, {-280, 30}, {-235, 35})
	expect_curve(&s, 29, {-235, 35}, {-240, 70})
	cli(&s, "box_select_mm -300 15 -220 80 2")
	step(&s, Cmd_Translate_Selected_Flats{delta_mm = {5, 5}})
	expect_curve(&s, 29, {-230, 40}, {-235, 75})
	cli(&s, "draw scale 2")
	expect_curve(&s, 28, {-297.5, 15}, {-207.5, 25})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	step(&s, Cmd_Render_PNG{"editing.png", 1440, 820, ""})

	// A single selection transforms the entire path. Axis locks leave the other coordinate alone.
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Select, index = 29, additive = true})
	cli(&s, "draw scale 2 x")
	expect_curve(&s, 28, {-342.5, 15}, {-162.5, 25})
	step(&s, Cmd_Undo{})
	expect_curve(&s, 28, {-297.5, 15}, {-207.5, 25})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	cli(&s, "box_select_mm -310 0 -190 120 2")
	cli(&s, "draw scale 2 y")
	expect_curve(&s, 28, {-297.5, -25}, {-207.5, -5})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Import, file = "tests/golden/artwork.svg"})
	testing.expect_value(t, len(s.app.vector_space.curves), 38)
	expect_curve(&s, 30, {10, 5}, {30, 5})
	expect_curve(&s, 37, {60, 30}, {70, 30})
	step(&s, Cmd_Draw{action = .Import, file = "tests/golden/artwork.dxf"})
	testing.expect_value(t, len(s.app.vector_space.curves), 43)
	expect_curve(&s, 38, {120, 0}, {150, 0})
	step(&s, Cmd_Undo{})
	testing.expect_value(t, len(s.app.vector_space.curves), 38)
	step(&s, Cmd_Redo{})
	testing.expect_value(t, len(s.app.vector_space.curves), 43)
	step(&s, Cmd_Frame_Selection{arrange = true})
	step(&s, Cmd_Render_PNG{"imported.png", 1440, 820, ""})

	// Two intersecting closed paths, operand order follows the Outliner.
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Tool, tool = .Rectangle})
	step(&s, Cmd_Draw{action = .Point, p = {500, 10}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {550, 50}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {525, 30}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {575, 70}, free = true})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	step(&s, Cmd_Draw{action = .Select, index = 43, additive = true})
	step(&s, Cmd_Draw{action = .Combine, operation = .Intersect})
	testing.expect_value(t, len(s.app.vector_space.curves), 47)
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "intersection.svg", selection_only = true})
	step(&s, Cmd_Undo{})
	testing.expect_value(t, len(s.app.vector_space.curves), 51)
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Select, index = 43, additive = true})
	testing.expect(t,!selection_has_multiple_paths(&s.app))
	step(&s, Cmd_Draw{action = .Select, index = 47, additive = true})
	testing.expect(t,selection_has_multiple_paths(&s.app))
	step(&s,Cmd_Render_PNG{"combine_paths.png",1440,820,""})
	expect_property_inspector(&s)
	step(&s, Cmd_Draw{action = .Combine, operation = .Union})
	testing.expect_value(t, len(s.app.vector_space.curves), 51)
	step(&s, Cmd_Save_Project{path = "combined.plyp"})
	step(&s, Cmd_Load_Project{path = "combined.plyp"})
	testing.expect_value(t, len(s.app.vector_space.curves), 51)
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "union.svg", selection_only = true})
	step(&s, Cmd_Duplicate_Selected_Flats{})
	step(&s, Cmd_Translate_Selected_Flats{delta_mm = {125, 0}})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Select, index = 43, additive = true})
	step(&s, Cmd_Edit_Selected{.Pos_X, "600"})
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "moved_union.svg", selection_only = true})
	expect_curve(&s, 43, {600, 10}, {650, 10})
	expect_curve(&s, 51, {625, 10}, {675, 10})
	// Re-read the files produced by this run. Coincident strokes must remain separate.
	step(&s, Cmd_Draw{action = .Import, file = ".build/out/drawing/union.svg"})
	testing.expect_value(t, len(s.app.vector_space.curves), 67)
	step(&s, Cmd_Draw{action = .Import, file = ".build/out/drawing/coincident.dxf"})
	testing.expect_value(t, len(s.app.vector_space.curves), 69)
	expect_curve(&s, 68, {0, 0}, {100, 0})

	// A derived copy is read-only. Frame its source and snap to the copy after reload.
	step(&s, Cmd_Draw{action = .Select, index = -1})
	cli(&s, "box_select_mm 320 150 380 160 0")
	step(&s, Cmd_Draw{action = .Frame_Source, index = 16})
	step(&s, Cmd_Draw{action = .Tool, tool = .Line})
	step(&s, Cmd_Draw{action = .Point, p = {350.9, 155.1}})
	step(&s, Cmd_Draw{action = .Point, p = {350.8, 170}, free = true})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	expect_curve(&s, 69, {350.8, 155}, {350.8, 170})
	step(&s, Cmd_Undo{})
	testing.expect_value(t, len(s.app.vector_space.curves), 69)
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Tool, tool = .Rectangle})
	step(&s, Cmd_Draw{action = .Point, p = {310, 34}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {420, 56}, free = true})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	step(&s, Cmd_Draw{action = .Layer, layer = .Engrave})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Frame_Source, index = 16})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Render_PNG{"clipped_engrave.png", 1440, 820, ""})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	step(&s, Cmd_Render_PNG{"edit_nodes.png", 1440, 820, ""})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})

	// Separate Engrave paths alternate filled, clear, filled without a compound operation.
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Tool, tool = .Circle})
	step(&s, Cmd_Draw{action = .Point, p = {-500, -500}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {-420, -500}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {-500, -500}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {-455, -500}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {-500, -500}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {-485, -500}, free = true})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	testing.expect_value(t, len(s.app.vector_space.curves), 76)
	step(&s, Cmd_Draw{action = .Frame_Source, index = 73})
	step(&s, Cmd_Render_PNG{"engrave_parity.png", 1440, 820, ""})

	// Q enters Edit. Esc ends construction but only Tab leaves Edit.
	step(&s, Cmd_Draw{action = .Tool, tool = .Line})
	testing.expect(t, s.app.draw.tool != .Off)
	step(&s, Cmd_Draw{action = .Point, p = {-800, 0}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {-760, 20}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {-720, 20}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {-680, 0}, free = true})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Off : .Nodes})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Off : .Nodes})
	testing.expect(t, s.app.draw.tool != .Off)
	step(&s, Cmd_Draw{action = .Point, p = {-760, 20}, free = true})
	step(&s, Cmd_Draw{action = s.app.draw.tool == .Off ? .Delete : .Delete_Nodes})
	testing.expect_value(t, len(s.app.vector_space.curves), 78)
	expect_curve(&s, 76, {-800, 0}, {-720, 20})
	step(&s, Cmd_Undo{})
	testing.expect(t, s.app.draw.tool != .Off)
	testing.expect_value(t, len(s.app.vector_space.curves), 79)
	step(&s, Cmd_Redo{})
	testing.expect_value(t, len(s.app.vector_space.curves), 78)
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	testing.expect(t, s.app.draw.tool == .Off)
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Select, index = 76, additive = true})
	step(&s, Cmd_Draw{action = s.app.draw.tool == .Off ? .Delete : .Delete_Nodes})
	testing.expect_value(t, len(s.app.vector_space.curves), 76)
	// Clicking a hole boundary copies only the circle.
	step(&s, Cmd_Draw{action = .Tool, tool = .Contours})
	step(&s, Cmd_Draw{action = .Point, p = {378.8, 45}, free = true})
	testing.expect_value(t, len(s.app.vector_space.curves), 77)
	testing.expect(t, s.app.draw.tool != .Off)
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	step(&s, Cmd_Draw{action = s.app.draw.tool == .Off ? .Delete : .Delete_Nodes})
	testing.expect_value(t, len(s.app.vector_space.curves), 76)
	step(&s, Cmd_Draw{action = .Tool, tool = .Rectangle})
	step(&s, Cmd_Draw{action = .Point, p = {-900, 0}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {-850, 50}, free = true})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Off : .Nodes})
	step(&s, Cmd_Draw{action = .Point, p = {-850, 0}, free = true})
	step(&s, Cmd_Draw{action = s.app.draw.tool == .Off ? .Delete : .Delete_Nodes})
	testing.expect_value(t, len(s.app.vector_space.curves), 79)
	expect_curve(&s, 76, {-900, 0}, {-850, 50})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	testing.expect(t, s.app.draw.tool == .Off)
	step(&s, Cmd_Draw{action = .Frame_Source, index = 76})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	step(&s, Cmd_Render_PNG{"repaired_nodes.png", 1440, 820, ""})
	step(&s, Cmd_Draw{action = .Tool, tool = .Text})
	step(&s, Cmd_Draw{action = .Point, p = {35, 45}, free = true})
	testing.expect(t, s.app.draw.tool == .Off)
	step(&s, Cmd_Format_Text{content = "Pilot"})
	step(&s, Cmd_Edit_Selected{.Label_Height, "14"})
	step(&s, Cmd_Format_Text{mask = 15, value = 13})
	cli(&s, "draw expect_style 13")
	step(&s, Cmd_Undo{})
	cli(&s, "draw expect_style 0")
	step(&s, Cmd_Redo{})
	cli(&s, "draw expect_style 13")
	step(&s, Cmd_Frame_Selection{arrange = true})
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "styled_text.svg", selection_only = true})
	step(&s, Cmd_Export_DXF{face_id = max(u32), out_path = "styled_text.dxf", selection_only = true})
	step(&s, Cmd_Render_PNG{"styled_text.png", 1440, 820, ""})
	step(&s, Cmd_Format_Text{content = "日本語テスト"})
	step(&s, Cmd_Frame_Selection{arrange = true})
	step(&s, Cmd_Render_PNG{"japanese_fallback.png", 1440, 820, ""})
	step(&s, Cmd_Format_Text{family = "Yu Gothic"})
	step(&s, Cmd_Format_Text{mask = 15, value = 0})
	step(&s, Cmd_Frame_Selection{arrange = true})
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "japanese.svg", selection_only = true})
	step(&s, Cmd_Export_DXF{face_id = max(u32), out_path = "japanese.dxf", selection_only = true})
	step(&s, Cmd_Render_PNG{"japanese.png", 1440, 820, ""})
	step(&s, Cmd_Save_Project{path = "japanese.plyp"})
	step(&s, Cmd_Load_Project{path = "japanese.plyp"})
	cli(&s, "copy_selection_svg japanese.svg")
	step(&s, Cmd_Open_Font_Menu{query = "Yu"})
	step(&s, Cmd_Render_PNG{"font_picker.png", 1440, 820, ""})
	step(&s, Cmd_Format_Text{family = "Yu Gothic"})
	step(&s, Cmd_Format_Text{content = "Pilot\n日本語テスト"})
	step(&s, Cmd_Frame_Selection{arrange = true})
	step(&s, Cmd_Render_PNG{"multiline.png", 1440, 820, ""})
	cli(&s, "preview_spacing 1.5")
	step(&s, Cmd_Render_PNG{"multiline_scale.png", 1440, 820, ""})
	step(&s, Cmd_Cancel_Spacing{})
	cli(&s, "draw expect_height 14")
	cli(&s, "draw scale 2")
	cli(&s, "draw expect_height 28")
	step(&s, Cmd_Undo{})
	cli(&s, "draw expect_height 14")
	step(&s, Cmd_Redo{})
	cli(&s, "draw expect_height 28")
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "multiline.svg", selection_only = true})
	step(&s, Cmd_Export_DXF{face_id = max(u32), out_path = "multiline.dxf", selection_only = true})
	step(&s, Cmd_Save_Project{path = "multiline.plyp"})
	step(&s, Cmd_Load_Project{path = "multiline.plyp"})
	cli(&s, "copy_selection_svg multiline.svg")
	step(&s, Cmd_Format_Text{mask = TEXT_ALIGN_MASK, value = TEXT_CENTER})
	step(&s, Cmd_Frame_Selection{arrange = true})
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "center_text.svg", selection_only = true})
	step(&s, Cmd_Render_PNG{"center_text.png", 1440, 820, ""})
	step(&s, Cmd_Format_Text{mask = TEXT_ALIGN_MASK, value = TEXT_RIGHT})
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "right_text.svg", selection_only = true})
	step(&s, Cmd_Undo{})
	cli(&s, "copy_selection_svg center_text.svg")
	step(&s, Cmd_Redo{})
	cli(&s, "copy_selection_svg right_text.svg")
	step(&s, Cmd_Save_Project{path = "aligned_text.plyp"})
	step(&s, Cmd_Load_Project{path = "aligned_text.plyp"})
	cli(&s, "copy_selection_svg right_text.svg")
	step(&s, Cmd_Open_Font_Menu{query = ""})
	step(&s, Cmd_Render_PNG{"stroke_fonts.png", 1440, 820, ""})
	step(&s, Cmd_Format_Text{family = "Stroke Mono"})
	step(&s, Cmd_Format_Text{content = "Test\nWide text"})
	step(&s, Cmd_Frame_Selection{arrange = true})
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "stroke_right.svg", selection_only = true})
	step(&s, Cmd_Render_PNG{"stroke_right.png", 1440, 820, ""})
	step(&s, Cmd_Format_Text{mask = TEXT_ALIGN_MASK, value = 0})
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "stroke_left.svg", selection_only = true})
	step(&s, Cmd_Format_Text{family = "Stroke"})
	cli(&s, "draw expect_style 0")
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Frame_Source, index = 73})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Select, index = 75, additive = true})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	cli(&s, "draw pattern_preview")
	step(&s, Cmd_Render_PNG{"artwork_pattern.png", 1440, 820, ""})
	cli(&s, "draw pattern_cancel")
	testing.expect_value(t, len(s.app.vector_space.curves), 79)
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Tool, tool = .Rectangle})
	step(&s, Cmd_Draw{action = .Point, p = {-1500, 0}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {-1450, 40}, free = true})
	step(&s, Cmd_Draw{action = .Tool, tool = .Offset})
	step(&s, Cmd_Draw{action = .Join_Style, mode = 1})
	step(&s, Cmd_Draw{action = .Point, p = {-1480, -5}, free = true})
	testing.expect_value(t, len(s.app.vector_space.curves), 91)
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "round_offset.svg", selection_only = true})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Select, index = 79, additive = true})
	step(&s, Cmd_Draw{action = .Tool, tool = .Offset})
	step(&s, Cmd_Draw{action = .Join_Style, mode = 2})
	step(&s, Cmd_Draw{action = .Point, p = {-1480, -5}, free = true})
	testing.expect_value(t, len(s.app.vector_space.curves), 91)
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "bevel_offset.svg", selection_only = true})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Draw{action = .Tool, tool = .Line})
	step(&s, Cmd_Draw{action = .Point, p = {-1475, -10}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {-1475, 50}, free = true})
	step(&s, Cmd_Draw{action = .Tool, tool = .Profile})
	step(&s, Cmd_Draw{action = .Point, p = {-1490, 10}})
	testing.expect_value(t, len(s.app.vector_space.curves), 88)
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "profile.svg", selection_only = true})
	step(&s, Cmd_Undo{})
	testing.expect_value(t, len(s.app.vector_space.curves), 84)
	step(&s, Cmd_Redo{})
	testing.expect_value(t, len(s.app.vector_space.curves), 88)
	// The original imported cubic, SVG arc and DXF bulge remain editable.
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Select, index = 34, additive = true})
	step(&s, Cmd_Draw{action = .Tool, tool = .Offset})
	step(&s, Cmd_Draw{action = .Join_Style, mode = 1})
	step(&s, Cmd_Draw{action = .Point, p = {50, 3}, free = true})
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "offset_cubic.svg", selection_only = true})
	step(&s, Cmd_Undo{})
	testing.expect_value(t, len(s.app.vector_space.curves), 88)
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Select, index = 37, additive = true})
	step(&s, Cmd_Draw{action = .Tool, tool = .Offset})
	step(&s, Cmd_Draw{action = .Mode, mode = 2})
	step(&s, Cmd_Draw{action = .Point, p = {65, 23}, free = true})
	testing.expect_value(t, len(s.app.vector_space.curves), 92)
	step(&s, Cmd_Export_DXF{face_id = max(u32), out_path = "offset_arc.dxf", selection_only = true})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Select, index = 37, additive = true})
	step(&s, Cmd_Draw{action = .Tool, tool = .Offset})
	step(&s, Cmd_Draw{action = .Point, p = {65, 32}, free = true})
	testing.expect_value(t, len(s.app.vector_space.curves), 91)
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "offset_collapsed_arc.svg", selection_only = true})
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	step(&s, Cmd_Draw{action = .Select, index = 40, additive = true})
	step(&s, Cmd_Draw{action = .Tool, tool = .Offset})
	step(&s, Cmd_Draw{action = .Join_Style, mode = 1})
	step(&s, Cmd_Draw{action = .Point, p = {170, 18}, free = true})
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "offset_bulge.svg", selection_only = true})
	step(&s, Cmd_Undo{})
	testing.expect_value(t, len(s.app.vector_space.curves), 88)
	// Reusing the same edges must not confuse the profile walk.
	step(&s, Cmd_Draw{action = .Tool, tool = .Profile})
	step(&s, Cmd_Draw{action = .Point, p = {-1490, 10}, free = true})
	testing.expect_value(t, len(s.app.vector_space.curves), 92)
	step(&s, Cmd_Undo{})
	step(&s, Cmd_Draw{action = .Tool, tool = .Profile})
	step(&s, Cmd_Draw{action = .Point, p = {-440, -500}, free = true})
	testing.expect_value(t, len(s.app.vector_space.curves), 90)
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "annular_profile.svg", selection_only = true})
	step(&s, Cmd_Undo{})
	testing.expect_value(t, len(s.app.vector_space.curves), 88)

	// Auto window and connected selection act on the same path. Segment
	// dragging carries both shared anchors. Deleting it opens the outline.
	step(&s, Cmd_New_Project{})
	step(&s, Cmd_Load_Sample{"cabinet_v1"})
	step(&s, Cmd_Draw{action = .Tool, tool = .Rectangle})
	step(&s, Cmd_Draw{action = .Point, p = {10, 10}, free = true})
	step(&s, Cmd_Draw{action = .Point, p = {110, 80}, free = true})
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Off : .Nodes})
	step(&s, Cmd_Draw{action = .Frame_Source, index = 0})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	cli(&s, "box_select_mm 0 0 120 90 4")
	step(&s, Cmd_Translate_Selected_Flats{delta_mm = {10, 0}})
	expect_curve(&s, 0, {20, 10}, {120, 10})
	step(&s, Cmd_Draw{action = .Connected, index = 0})
	step(&s, Cmd_Rotate_Selected_Flats{delta_deg = 180})
	expect_curve(&s, 0, {120, 80}, {20, 80})
	step(&s, Cmd_Rotate_Selected_Flats{delta_deg = 180})
	step(&s, Cmd_Translate_Selected_Flats{delta_mm = {-10, 0}})
	expect_curve(&s, 0, {10, 10}, {110, 10})
	step(&s, Cmd_Draw{action = .Mode, mode = 4})
	step(&s, Cmd_Draw{action = .Point, p = {60, 10}, drag = {0, 5}, free = true})
	expect_curve(&s, 0, {10, 15}, {110, 15})
	expect_curve(&s, 1, {110, 15}, {110, 80})
	expect_curve(&s, 3, {10, 80}, {10, 15})
	step(&s, Cmd_Render_PNG{"edit_segment.png", 1440, 820, ""})
	step(&s, Cmd_Draw{action = s.app.draw.tool == .Off ? .Delete : .Delete_Nodes})
	testing.expect_value(t, len(s.app.vector_space.curves), 3)
	step(&s, Cmd_Undo{})
	testing.expect_value(t, len(s.app.vector_space.curves), 4)
	step(&s, Cmd_Draw{action = s.app.draw.tool == .Off ? .Delete : .Delete_Nodes})
	testing.expect_value(t, len(s.app.vector_space.curves), 3)
	step(&s, Cmd_Draw{action = .Mode, mode = 5})
	step(&s, Cmd_Draw{action = .All})
	step(&s, Cmd_Draw{action = s.app.draw.tool == .Off ? .Delete : .Delete_Nodes})
	testing.expect_value(t, len(s.app.vector_space.curves), 0)

	// Outline the entire branched drawing on A. B holds the LightBurn reference.
	step(&s, Cmd_Load_Project{path = "tests/golden/offset-objects.plyp"})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	testing.expect_value(t, len(s.app.vector_space.curves), 3202)
	step(&s, Cmd_Draw{action = .Tool, tool = .Profile})
	step(&s, Cmd_Draw{action = .Point, p = {174.37, 15}})
	testing.expect_value(t, len(s.app.vector_space.curves), 3208)
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "sample_profile.svg", selection_only = true})
	step(&s, Cmd_Undo{})
	testing.expect_value(t, len(s.app.vector_space.curves), 3202)
	step(&s, Cmd_Draw{action = .Tool, tool = s.app.draw.tool == .Off ? .Nodes : .Off})
	step(&s, Cmd_Draw{action = .Select, index = -1})
	cli(&s, "box_select_mm 137 9 196 77 538")
	step(&s, Cmd_Draw{action = .Tool, tool = .Offset})
	step(&s, Cmd_Draw{action = .Join_Style, mode = 1})
	step(&s, Cmd_Draw{action = .Offset_Distance, p = {0.2, 0}})
	step(&s,Cmd_Render_PNG{"offset_field.png",1440,820,""})
	step(&s, Cmd_Draw{action = .Point, p = {135, 30}})
	step(&s, Cmd_Export_SVG{face_id = max(u32), out_path = "sample_offset.svg", selection_only = true})
	step(&s, Cmd_Undo{})
	testing.expect_value(t, len(s.app.vector_space.curves), 3202)
}

@(test)
integration_instructions_controls :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s, t, ".build/out/instructions_controls") { return }
	defer scenario_end(&s, ".build/state_instructions_controls.json", 2, 9, 51)

	step(&s, Cmd_Load_Sample{"fusion_v1"})
	testing.expect(t, s.app.studio == .Arrange)
	step(&s, Cmd_Open_View{panel_id = PANEL_NULL, view_kind = .Profiler})
	step(&s, Cmd_Switch_Studio{.Instructions})
	cli(&s, "expect_view step_3d")
	cli(&s, "expect_view canvas")
	step(&s, Cmd_Split_Panel{PANEL_NULL, .Down, .BOM})
	step(&s, Cmd_Switch_Studio{.Arrange})
	cli(&s, "expect_view profiler")
	step(&s, Cmd_Switch_Studio{.Instructions})
	cli(&s, "expect_view bom")
	step(&s, Cmd_Save_Project{path = "studios.plyp"})
	step(&s, Cmd_Reset_Layout{})
	step(&s, Cmd_Switch_Studio{.Arrange})
	step(&s, Cmd_Reset_Layout{})
	step(&s, Cmd_Load_Project{path = "studios.plyp"})
	testing.expect(t, s.app.studio == .Instructions)
	cli(&s, "expect_view bom")
	cli(&s, "expect_view canvas")
	step(&s, Cmd_Render_PNG{"studios.png", 1280, 720, ""})
	step(&s, Cmd_Switch_Studio{.Arrange})
	cli(&s, "expect_view profiler")
	cli(&s, "expect_view design")
	step(&s, Cmd_Switch_Studio{.Instructions})
	step(&s, Cmd_Reset_Layout{})
	cli(&s, "expect_view step_3d")
}

@(test)
integration_instruction_move_sizes :: proc(t: ^testing.T) {
	a: App_State
	if !app_init(&a,true,1) { testing.expect(t,false); return }
	defer app_destroy(&a)
	defer free_all(context.temp_allocator)
	testing.expect(t,app_execute_command(&a,Cmd_Load_Sample{"cabinet_v1"}))
	doc := &a.instr
	for n in ([]int{1,127,129,10000,200000}) {
		resize(&doc.views,n)
		clear(&doc.selected)
		for &v,i in doc.views {
			v = {camera=a.camera,id=u32(i+1),step=1,pos={f64(i),0}}
			doc.selected[u64(v.id)] = true
		}
		doc.next_id = u32(n)
		doc.board.zoom = 1
		testing.expect(t,instr_edit_begin(&a,Cmd_Instr{canvas=true,mode=.Move}))
		instr_edit_input(&a,{mouse_pos={1,1}})
		start := timer_start()
		for j in 0 ..< 128 { instr_edit_input(&a,{mouse_pos={f32(j%8),3}}) }
		fmt.printf("Instructions %d selected views, move input %.1f ns\n",n,timer_elapsed_ms(start)*1e6/128)
		testing.expect(t,doc.views[n-1].pos+doc.edit.offset == Vec2_f64{f64(n+6),3} && doc.edit.overrides == nil)
		instr_edit_end(doc,false)
		testing.expect(t,doc.views[n-1].pos == Vec2_f64{f64(n-1),0})
	}
}

@(test)
integration_instruction_axes :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/instr_axes") { return }
	defer scenario_end(&s,".build/state_instr_axes.json",2,3,23)
	a := &s.app
	step(&s,Cmd_Load_Sample{"cabinet_v1"})
	step(&s,Cmd_Switch_Studio{.Instructions})
	step(&s,Cmd_Instr{action=.New_Step})
	step(&s,Cmd_Select_Part{0,false})
	a.ui.design_rect,a.ui.has_design_rect = {0,0,500,500},true
	key :: proc(a: ^App_State,ev: UI_Key_Event) {
		app_process_keyboard(a,{mouse_pos={100,100},key_count=1,keys={0=ev}})
		_ = app_drain_commands(a)
	}
	e := &a.instr.edit
	key(a,{vk='S',scan=31})
	testing.expect(t,e.mode == .Scale)
	for ev,i in ([]UI_Key_Event{{vk='X',scan=45},{vk='V',scan=47},{vk='Z',scan=44}}) {
		key(a,ev)
		testing.expect(t,e.axis == u32(i+1) && !e.local)
		key(a,ev)
		testing.expect(t,e.local)
		key(a,ev)
		testing.expect(t,e.axis == 0 && !e.local)
	}
	key(a,{vk='X',scan=45,shift=true})
	testing.expect(t,e.plane)
	key(a,{char_rune='2'})
	instr_edit_input(a,{mouse_pos={100,100},mouse_left_dn=true})
	pose := instr_tile(a,0,{}).poses[0]
	testing.expect(t,pose.sx.x == 0 && pose.sy.y == 1 && pose.sz.z == 1)
	step(&s,Cmd_Undo{})
	testing.expect(t,instr_tile(a,0,{}).poses[0].sy.y == 0)
	step(&s,Cmd_Redo{})
	cli(&s,"instr Transform 3d Move 1 12")
	cli(&s,"instr Transform 3d Rotate 3 90")
	key(a,{vk='G',scan=34,alt=true})
	pose = instr_tile(a,0,{}).poses[0]
	testing.expect(t,pose.offset.x == 0 && pose.rotation.z > 0.7 && pose.sy.y == 1)
	key(a,{vk='R',scan=19,alt=true})
	testing.expect(t,instr_tile(a,0,{}).poses[0].rotation.w == 1)
	key(a,{vk='G',scan=34})
	key(a,{vk='N',scan=49})
	testing.expect(t,e.picking_normal)
	key(a,{vk=VK_ESCAPE})
	key(a,{vk='S',scan=31,alt=true})
	testing.expect(t,instr_tile(a,0,{}).poses[0].sy.y == 0)
	step(&s,Cmd_Render_PNG{"before_pick.png",1280,720,""})
	dr := a.ui.design_rect
	p := Vec2{dr.x0+20,dr.y0+20}
	key(a,{vk='G',scan=34})
	key(a,{vk='N',scan=49})
	for p.y < dr.y1 && e.picking_normal {
		for p.x = dr.x0+20; p.x < dr.x1 && e.picking_normal; p.x += 24 {
			instr_edit_input(a,{mouse_pos=p,mouse_left_dn=true})
		}
		p.y += 24
	}
	testing.expect(t,e.face_lock && e.axis == 6 && abs(length64(e.direction)-1) < 1e-6)
	dir := e.direction
	key(a,{char_rune='7'})
	instr_edit_input(a,{mouse_pos=p})
	testing.expect(t,e.guide == dir)
	step(&s,Cmd_Render_PNG{"locked.png",1280,720,""})
	instr_edit_input(a,{mouse_pos=p,mouse_left_dn=true})
	pose = instr_tile(a,0,{}).poses[0]
	for x,i in dir { testing.expect(t,abs(f64(pose.offset[i])-7*x) < 1e-5) }
	step(&s,Cmd_Undo{})
	testing.expect(t,instr_tile(a,0,{}).poses[0].offset.x == 0)
}

@(test)
integration_instruction_layers :: proc(t: ^testing.T) {
	patch := Fold_Patch{basis={u={1,0,0},v={0,1,0},n={0,0,1}},
	                    bend={across={1,0,0},along={0,1,0},radial={0,0,10},width=20,angle=math.PI/2,developed=15}}
	for i in 0 ..< 16 {
		a := f64(i)*math.PI/32
		n := Vec3_f64{0,math.sin(a),math.cos(a)}
		for j in 0 ..< 3 {
			v := BRP0_Mesh_Vertex{pos=Vec3(Vec3_f64{5,0,-10}+n*f64(10-j)),normal={1,0,0}}
			uv := fold_material_vertex(v,{},([]Fold_Patch{patch}),2)
			testing.expect(t,uv.w == 1 && abs(uv.z-0.5*f32(j)) < 0.0001 && abs(uv.y-15*f32(i)/16) < 0.0001)
			v.normal = Vec3(n)
			testing.expect(t,fold_material_vertex(v,{},([]Fold_Patch{patch}),2).w == -1)
			rolled := rolled_material_vertex(v,([]Rolled_Skin{{origin={0,0,-10},axis={1,0,0},radial={0,0,1},inner=8,thickness=2,lo=-math.PI/2}}))
			testing.expect(t,rolled.w == -1 && abs(rolled.z+uv.z-1) < 0.0001)
		}
	}
}

@(test)
integration_instruction_snapshots :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/snapshots") { return }
	defer scenario_end(&s,".build/state_snapshots.json",2,3,23)
	a := &s.app
	doc := &a.instr
	step(&s,Cmd_Load_Sample{"cabinet_v1"})
	step(&s,Cmd_Switch_Studio{.Instructions})
	cli(&s,"expect_view outliner")
	cli(&s,"instr Visible")
	cli(&s,"instr Hide")
	cli(&s,"instr Deselect")
	cli(&s,"instr Duplicate")
	if !testing.expect(t,len(doc.views) == 1 && app_selected_part_count(a) == 0) { return }
	for flags in instr_tile(a,0,{}).flags { testing.expect(t,flags & BODY_FLAG_HIDDEN != 0) }
	cli(&s,"instr New_Step")
	cli(&s,"instr Tree_Toggle 0")
	testing.expect(t,app_selected_part_count(a) == 0 && doc.active == 0)
	testing.expect(t,instr_tile(a,1,{}).flags[0] & BODY_FLAG_HIDDEN != 0)
	testing.expect(t,instr_tile(a,0,{}).flags[0] & BODY_FLAG_HIDDEN == 0)
	cli(&s,"instr Tree_Select 0")
	testing.expect(t,a.selected_parts[0])
	step(&s,Cmd_Switch_Studio{.Arrange})
	testing.expect(t,!a.selected_parts[0])
	step(&s,Cmd_Switch_Studio{.Instructions})
	testing.expect(t,a.selected_parts[0] && doc.active == 0)
	cli(&s,"instr Assembly")
	for flags in instr_tile(a,-1,{}).flags { testing.expect(t,flags & BODY_FLAG_HIDDEN == 0) }
	cli(&s,"instr Isolate")
	cli(&s,"instr New_Step")
	testing.expect(t,instr_tile(a,0,{}).flags[1] & BODY_FLAG_HIDDEN != 0)
	for area in ([]Rect{{0,0,800,400},{0,0,400,800}}) {
		frame := instr_frame_rect(doc.views[0],area)
		testing.expect(t,rect_width(frame) == rect_height(frame) && rect_height(frame) == 368)
	}

	// INS5 stored a step assignment and offset separately from view overrides.
	meta := app_capture_version_meta(a)
	record: Instr_Record
	mem.copy(&record,&meta.selected_bits[8],size_of(record))
	record.magic,record.overrides = 0x35534e49,0
	record.objects = str_pool_intern(&a.vector_space.str_pool,string(mem.slice_to_bytes(doc.objects[:])))
	views := make([]Instr_View_V5,len(doc.views),context.temp_allocator)
	for v,i in doc.views {
		views[i] = {camera=v.camera,id=v.id,step=v.step,pos=v.pos,scale=0,roll=0.25}
	}
	legacy_camera := views[0].camera
	camera_free_orbit(&legacy_camera,0,0,0.25)
	record.views = str_pool_intern(&a.vector_space.str_pool,string(mem.slice_to_bytes(views)))
	old := []Instr_Part{{key=doc.keys[0],step=doc.views[1].step,offset={2,3,4}}}
	record.parts = str_pool_intern(&a.vector_space.str_pool,string(mem.slice_to_bytes(old)))
	mem.copy(&meta.selected_bits[8],&record,size_of(record))
	instr_restore(a,&meta)
	testing.expect(t,doc.views[0].camera == legacy_camera && instr_tile(a,0,{}).cam == legacy_camera)
	testing.expect(t,instr_size(doc.views[0]) == Vec2{180,84})
	testing.expect(t,instr_tile(a,0,{}).flags[0] & BODY_FLAG_HIDDEN != 0)
	testing.expect(t,instr_tile(a,1,{}).poses[0].offset.z == 4)
	testing.expect(t,instr_tile(a,2,{}).poses[0].offset.z == 0)
}

@(test)
integration_instructions_steps :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/steps") { return }
	defer scenario_end(&s,".build/state_steps.json",2,3,23)
	a := &s.app
	doc := &a.instr
	key :: proc(a: ^App_State,ev: UI_Key_Event) {
		app_process_keyboard(a,{mouse_pos={120,120},key_count=1,keys={0=ev}})
		_ = app_drain_commands(a)
	}
	step(&s,Cmd_Load_Sample{"tab_slots"})
	step(&s,Cmd_Switch_Studio{.Instructions})
	step(&s,Cmd_Select_Part{0,false})
	step(&s,Cmd_Instr{action=.Detect_Joints})
	if !testing.expect(t,len(doc.joints.items) == 1 && !a.tab_slots.valid) { return }
	j := doc.joints.items[0]
	step(&s,Cmd_Select_Part{j.tab,false})
	axes,d,conflict := instr_directions(a,app_get_snapshot(a))
	if !testing.expect(t,!conflict && len(axes)==1 && axes[0] == -j.axis && d >= 25) { return }
	step(&s,Cmd_Select_Part{j.slot,false})
	axes,_,_ = instr_directions(a,app_get_snapshot(a))
	testing.expect(t,len(axes)==1 && axes[0] == j.axis)
	step(&s,Cmd_Select_Part{j.tab,true})
	axes,_,_ = instr_directions(a,app_get_snapshot(a))
	testing.expect(t,len(axes)==0)
	step(&s,Cmd_Select_Part{j.tab,false})
	key(a,{vk='F',scan=33})
	testing.expect(t,doc.edit.mode == .None && len(doc.views) == 0)
	cli(&s,"instr New_Step")
	cli(&s,"instr Contacts")
	cli(&s,"instr Transform 3d Move 1 8")
	tile := instr_tile(a,0,{})
	testing.expect_value(t,len(tile.effects.patches),2*j.count)
	for d in doc.details {
		testing.expect(t,draw_len({length64(d.p[1]),length64(d.p[2])}) > 0)
		testing.expect(t,length64(d.p[2]) <= j.engagement+JOINT_EPS)
	}
	step(&s,Cmd_Render_PNG{"contacts.png",1280,720,""})
	cli(&s,"instr Features")
	for d in doc.details { testing.expect(t,d.p[1] == {} && d.p[2] == {}) }
	cli(&s,"instr Clear_Contacts")
	testing.expect(t,len(doc.details) == 0)
	step(&s,Cmd_New_Project{})
	step(&s,Cmd_Load_Sample{"cabinet_v1"})
	step(&s,Cmd_Switch_Studio{.Instructions})
	a.ui.design_rect,a.ui.has_design_rect = {0,0,500,500},true
	doc.board.rect,doc.board.zoom = {500,0,1000,500},1
	step(&s,Cmd_Select_Part{0,false})
	key(a,{vk='V',scan=47})
	key(a,{vk='E',scan=18})
	testing.expect(t,instr_tile(a,-1,{}).flags[1] & BODY_FLAG_HIDDEN != 0)
	key(a,{vk='A',scan=30,ctrl=true})
	testing.expect_value(t,app_selected_part_count(a),1)
	key(a,{vk='V',scan=47})
	key(a,{vk='A',scan=30})
	key(a,{vk='A',scan=30,ctrl=true,shift=true})
	testing.expect(t,!a.selected_parts[0] && app_selected_part_count(a)==2)
	key(a,{vk='A',scan=30,alt=true})
	testing.expect_value(t,app_selected_part_count(a),0)
	step(&s,Cmd_Select_Part{0,false})
	key(a,{vk='G',scan=34,shift=true})
	key(a,{vk='T',scan=20})
	testing.expect(t,app_selected_part_count(a)>=1 && doc.edit.mode == .None)
	step(&s,Cmd_Select_Part{0,false})
	cli(&s,"instr Transform 3d Rotate 1 90")
	step(&s,Cmd_Select_Part{1,true})
	cli(&s,"instr Normal 10 individual")
	o0,_ := instr_override(doc,0,doc.keys[0])
	o1,_ := instr_override(doc,0,doc.keys[1])
	testing.expect(t,math.abs(dot64(o0.move,o1.move))<0.001)
	cli(&s,"instr Reset_Pose")
	cli(&s,"instr Normal 10")
	o0,_ = instr_override(doc,0,doc.keys[0])
	o1,_ = instr_override(doc,0,doc.keys[1])
	testing.expect(t,o0.move == o1.move && math.abs(length64(o0.move)-10)<0.001)
	cli(&s,"instr Reset_Pose")
	step(&s,Cmd_Select_Part{0,false})
	app_process_keyboard(a,{mouse_pos={120,120},key_count=4,keys={0={vk='G',scan=34},1={char_rune='g'},2={vk='F',scan=33},3={char_rune='f'}}})
	_ = app_drain_commands(a)
	testing.expect(t,doc.edit.axis == 4)
	key(a,{char_rune='3'})
	key(a,{char_rune='0'})
	instr_edit_input(a,{mouse_pos={120,120}})
	if !testing.expect(t,len(doc.overrides)==0 && len(doc.edit.overrides)==1) { return }
	testing.expect(t,math.abs(length64(doc.edit.overrides[{doc.keys[0],0}].move)-30)<0.001)
	testing.expect(t,instr_tile(a,-1,{}).poses[0].offset.xyz == {})
	testing.expect(t,instr_tile(a,-1,{},true).poses[0].offset.xyz != {})
	key(a,{vk=VK_SPACE})
	instr_edit_input(a,{mouse_pos={120,120}})
	key(a,{vk='E',scan=18,shift=true})
	if !testing.expect(t,len(doc.views)==1 && !doc.assembly && doc.edit.mode == .None) { return }
	testing.expect(t,math.abs(length64(doc.overrides[len(doc.overrides)-1].move)-30)<0.001)
	step(&s,Cmd_Undo{})
	testing.expect(t,len(doc.views)==0 && len(doc.overrides)==1)
	step(&s,Cmd_Redo{})
	step(&s,Cmd_Select_Part{1,false})
	key(a,{vk='T',scan=20})
	testing.expect_value(t,len(doc.views),1)
	step(&s,Cmd_Instr{action=.Duplicate})
	testing.expect(t,len(doc.views)==2 && instr_number(doc,1).step == 2)
	step(&s,Cmd_Select_Part{2,false})
	pid,_,_ := panel_find_view(a.panels,.Instructions_Canvas)
	step(&s,Cmd_Focus_Panel{panel_id=pid})
	key(a,{vk='U',scan=18,shift=true})
	testing.expect(t,len(doc.views)==3)
	step(&s,Cmd_Instr{action=.New_Step})
	step(&s,Cmd_Instr{action=.Select,id=1})
	step(&s,Cmd_Select_Part{0,false})
	cli(&s,"instr Isolate")
	testing.expect(t,instr_tile(a,doc.active,{}).flags[1] & BODY_FLAG_HIDDEN != 0)
	step(&s,Cmd_Render_PNG{"inspection.png",1280,720,""})
	cli(&s,"instr Show_All")
	cli(&s,"instr Reverse_Normal 8 individual")
	testing.expect(t,!win32_touch_scroll(.Auto,2) && !win32_touch_scroll(.Auto,0))
	testing.expect(t,win32_touch_scroll(.Auto,0x10))
	cli(&s,"scroll_mode Touchpad")
	testing.expect(t,win32_touch_scroll(a.scroll_mode,2))
	cli(&s,"scroll_mode Mouse")
	testing.expect(t,!win32_touch_scroll(a.scroll_mode,0x10))
	win: Win32_Platform
	test_instruction_touch_input(&win)
	testing.expect(t,win.touch_scroll == Vec2{8,-12} && win.touch_pan.y == -8 && win.touch_zoom == 0.125)
	cam := doc.views[doc.active].camera
	view_touch_camera(a,{touch_scroll=win.touch_scroll,touch_routed=true,ctrl=true},a.ui.design_rect)
	new_cam := instr_work_view(a).camera
	testing.expect(t,new_cam.distance == cam.distance && new_cam.target == cam.target && new_cam != cam)
	view_touch_camera(a,{touch_pan=win.touch_pan,touch_routed=true},a.ui.design_rect)
	testing.expect(t,instr_work_view(a).camera.target != cam.target)
	view_touch_camera(a,{touch_zoom=win.touch_zoom,touch_routed=true},a.ui.design_rect)
	testing.expect(t,instr_work_view(a).camera.distance < cam.distance)
	step(&s,Cmd_Instr{action=.Finish})
	cli(&s,"instr Commit_Camera")
	cli(&s,"scroll_mode Auto")
	win.app,win.mouse_pos = a,{100,100}
	a.ui.has_design_rect,a.ui.design_rect = true,{0,0,500,500}
	testing.expect(t,trackpad_over_view(&win))
	win.mouse_pos = {600,100}
	testing.expect(t,!trackpad_over_view(&win))
	win.touch_pan,win.raw_pad.pixels = {},{1,1}
	raw_pad_frame(&win,{down=3,ids=7,sum={300,600}})
	raw_pad_frame(&win,{down=3,ids=7,sum={330,585}})
	before_pan := doc.views[doc.active].camera
	view_touch_camera(a,{touch_pan=win.touch_pan,touch_routed=true},a.ui.design_rect)
	after_pan := instr_work_view(a).camera
	testing.expect(t,after_pan.target != before_pan.target && after_pan.distance == before_pan.distance &&
	                 after_pan.basis_fwd == before_pan.basis_fwd)
	raw_pad_end(&win)
	step(&s,Cmd_Instr{action=.Finish})
	cli(&s,"instr Commit_Camera")
	step(&s,Cmd_Undo{})
	testing.expect(t,doc.views[doc.active].camera == before_pan)
	testing.expect(t,instr_work_view(a).camera == after_pan)
}

@(test)
integration_canvas_three_finger_pan :: proc(t: ^testing.T) {
	app: App_State
	if !testing.expect(t,app_init(&app,true,0,nil,nil)) { return }
	defer app_destroy(&app)
	win := Win32_Platform{app=&app,mouse_pos={100,100}}
	win.raw_pad.pixels = {1,1}
	app.ui.has_vector_rect,app.ui.vector_rect = true,{0,0,400,400}
	app.vector_space.zoom,app.vector_space.pan_mm = 2,{}
	testing.expect(t,raw_pad_over_view(&win) && !trackpad_over_view(&win))
	raw_pad_frame(&win,{down=3,ids=7,sum={300,600}})
	raw_pad_frame(&win,{down=3,ids=7,sum={330,582}})
	input := UI_Input{mouse_pos=win.mouse_pos,touch_pan=win.touch_pan}
	app.ui.mouse_over_ui = true
	testing.expect(t,!raw_pad_over_view(&win))
	app_canvas_navigation(&app,input,false)
	testing.expect(t,app.vector_space.pan_mm == {})
	app.ui.mouse_over_ui = false
	app_canvas_navigation(&app,input,false)
	testing.expect(t,app.vector_space.pan_mm == Vec2_f64{50,-30} && app.vector_space.zoom == 2 && !app.vec_panning)
	testing.expect(t,app_execute_command(&app,Cmd_Switch_Studio{.Instructions}))
	app.instr.board.rect,app.instr.board.zoom,app.instr.board.pan = {500,0,900,400},0.5,{}
	testing.expect(t,!raw_pad_over_view(&win))
	win.mouse_pos = {600,100}
	testing.expect(t,raw_pad_over_view(&win))
	input.mouse_pos = win.mouse_pos
	app_canvas_navigation(&app,input,false)
	testing.expect(t,app.instr.board.pan == Vec2_f64{200,-120} && app.instr.board.zoom == 0.5)
}

@(test)
integration_three_finger_pan :: proc(t: ^testing.T) {
	when #config(TEST_SYNAPTICS_PAD,false) {
		// Decode synthetic parallel frames using the attached SYNA0001 descriptor.
		devices: [128]windows.RAWINPUTDEVICELIST
		n := u32(len(devices))
		n = windows.GetRawInputDeviceList(&devices[0],&n,size_of(devices[0]))
		if !testing.expect(t,n <= len(devices)) { return }
		host: Win32_Platform
		for d in devices[:n] {
			if d.dwType != windows.RIM_TYPEHID || !raw_pad_open(&host.raw_pad,d.hDevice,96) { continue }
			if host.raw_pad.report_size != 30 || host.raw_pad.report_id != 3 { continue }
			report: [30]u8
			report[0],report[28] = 3,3
			for i in 0..<3 {
				report[1+i*5],report[2+i*5],report[4+i*5] = u8(3+4*i),u8(50+i*60),120
			}
			raw_pad_report(&host,report[:])
			for i in 0..<3 { report[2+i*5] += 12 }
			raw_pad_report(&host,report[:])
			break
		}
		testing.expect(t,host.raw_pad.claimed && math.abs(host.touch_pan.x-7.55) < 0.1 && host.touch_pan.y == 0)
	}
	win: Win32_Platform
	p := &win.raw_pad
	p.pixels,p.count_index,p.slot_count = {2,3},5,1
	p.slots[0] = {tip=0,confidence=1,id=2,x=3,y=4,has_confidence=true}
	// Hybrid reports with reassigned slots and a moving centroid.
	packet :: proc(win: ^Win32_Platform,count,id,x,y: u32,confidence: u32 = 1) {
		values := [128]u32{0=1,1=confidence,2=id,3=x,4=y,5=count}
		raw_pad_values(win,&values)
	}
	win.touch_scroll,win.touch_zoom = {1,2},1
	packet(&win,3,1,100,100)
	packet(&win,0,2,200,100)
	testing.expect(t,!p.claimed)
	packet(&win,0,3,300,100)
	testing.expect(t,p.claimed && win.touch_pan == {} && win.touch_scroll == {} && win.touch_zoom == 0)
	packet(&win,3,3,310,97)
	packet(&win,0,1,110,97)
	packet(&win,0,2,210,97)
	testing.expect(t,win.touch_pan == Vec2{20,-9})
	packet(&win,3,1,20,30)
	packet(&win,0,2,30,40)
	packet(&win,0,4,40,50)
	testing.expect(t,win.touch_pan == Vec2{20,-9})
	packet(&win,2,1,110,97)
	packet(&win,0,2,210,97)
	testing.expect(t,p.claimed && p.ids == 0)
	packet(&win,1,1,110,97)
	testing.expect(t,!p.claimed && win.touch_end)
	packet(&win,3,1,20,30)
	packet(&win,0,2,30,40)
	packet(&win,0,4,40,50,0)
	testing.expect(t,!p.claimed)
}

@(test)
integration_trackpad :: proc(t: ^testing.T) {
	if #config(TEST_TRACKPAD_WINDOW,false) {
		defer free_all(context.temp_allocator)
		if !testing.expect(t,windows.CoInitializeEx() >= 0) { return }
		defer windows.CoUninitialize()
		class := windows.utf8_to_wstring("STATIC",context.temp_allocator)
		host: Win32_Platform
		host.hwnd = windows.CreateWindowExW(0,class,nil,0,0,0,320,200,nil,nil,nil,nil)
		if !testing.expect(t,host.hwnd != nil) { return }
		defer windows.DestroyWindow(host.hwnd)
		testing.expect(t,raw_pad_register(host.hwnd))
		defer {
			device := windows.RAWINPUTDEVICE{usUsagePage=13,usUsage=5,dwFlags=windows.RIDEV_REMOVE}
			_ = windows.RegisterRawInputDevices(&device,1,size_of(device))
		}
		if !testing.expect(t,trackpad_init(&host)) { return }
		defer trackpad_destroy(&host)
		status: u32
		m: [6]f32
		testing.expect(t,host.pad.updates->update(nil) >= 0)
		testing.expect(t,host.pad.view->status(&status) >= 0)
		testing.expect(t,host.pad.content->transform(&m,6) >= 0 && m[0] == 1)
	}
	win: Win32_Platform
	win.pad.scale,win.pad.dpi_factor = 1,0.5
	trackpad_sample(&win,{1,0,0,1,6,-4})
	trackpad_sample(&win,{1,0,0,1,7,-5})
	testing.expect(t,win.touch_scroll == Vec2{3.5,-2.5} && win.touch_zoom == 0)
	win.pad.shift = true
	trackpad_sample(&win,{1,0,0,1,10,2})
	testing.expect(t,win.touch_pan == Vec2{3,7})
	win.pad.ctrl = true
	trackpad_sample(&win,{1,0,0,1,10,-30})
	testing.expect(t,win.touch_zoom == 0.5)
	win.pad.ctrl,win.pad.shift = false,false
	trackpad_sample(&win,{1.2,0,0,1.2,-900,300})
	testing.expect(t,win.touch_zoom > 0.5)
	trackpad_sample(&win,{1,0,0,1,0,0})
	testing.expect(t,math.abs(win.touch_zoom-0.5) < 1e-5 && win.touch_scroll == Vec2{3.5,-2.5})
	cam := Orbit_Camera{pitch=0.8}
	_,_,before := camera_basis(cam)
	camera_turntable(&cam,0.9,0)
	_,_,after := camera_basis(cam)
	testing.expect(t,math.abs(before.z-after.z) < 1e-5 && before != after)
}

@(test)
integration_remaining_camera :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/remaining") { return }
	defer scenario_end(&s,".build/state_remaining.json",2,3,23)
	a := &s.app
	doc := &a.instr
	step(&s,Cmd_Load_Sample{"cabinet_v1"})
	step(&s,Cmd_Switch_Studio{.Instructions})
	arrange := a.camera
	cursor := a.undo_cursor
	step(&s,Cmd_Orbit_Camera{dyaw=0.4,dpitch=0.2})
	testing.expect(t,a.undo_cursor == cursor)
	first := instr_tile(a,-1,{}).cam
	testing.expect(t,first != arrange && a.camera == arrange)
	step(&s,Cmd_Select_Part{0,false})
	step(&s,Cmd_Instr{action=.Duplicate})
	saved := instr_tile(a,0,{})
	testing.expect(t,saved.cam == first && !doc.assembly && instr_size(doc.views[0]) == Vec2{84,84} && doc.views[0].page == 1)
	step(&s,Cmd_Instr{action=.Assembly})
	step(&s,Cmd_Instr{action=.Orbit,delta={0.4,0.2,0}})
	step(&s,Cmd_Instr{action=.Begin})
	step(&s,Cmd_Orbit_Camera{dyaw=0.8})
	step(&s,Cmd_Instr{action=.Cancel})
	testing.expect(t,instr_tile(a,-1,{}).cam == first)
	step(&s,Cmd_Instr{action=.Begin})
	step(&s,Cmd_Orbit_Camera{dyaw=0.1,turntable=true})
	step(&s,Cmd_Pan_Camera{dx_px=40,dy_px=7,vp_h=300})
	step(&s,Cmd_Zoom_Camera{wheel_delta=1})
	step(&s,Cmd_Instr{action=.Finish})
	second := instr_tile(a,-1,{}).cam
	testing.expect(t,second != first && instr_tile(a,0,{}).cam == first)
	step(&s,Cmd_Select_Part{1,false})
	step(&s,Cmd_Instr{action=.Color,text="33AACC"})
	testing.expect(t,instr_tile(a,0,{}).poses[1].offset.w == 0)
	step(&s,Cmd_Render_PNG{"draft.png",1280,720,""})
	step(&s,Cmd_Save_Project{path="draft.plyp"})
	step(&s,Cmd_New_Project{})
	step(&s,Cmd_Load_Project{path="draft.plyp"})
	testing.expect(t,doc.assembly && instr_tile(a,-1,{}).cam == second && doc.views[0].camera == first)
	step(&s,Cmd_Select_Part{2,false})
	step(&s,Cmd_Instr{action=.Hide})
	step(&s,Cmd_Select_Part{1,false})
	step(&s,Cmd_Instr{action=.Insert_After})
	testing.expect(t,doc.views[1].camera == second && doc.views[0].camera == first)
	testing.expect(t,instr_tile(a,1,{}).flags[2] & BODY_FLAG_HIDDEN != 0 && instr_tile(a,0,{}).flags[2] & BODY_FLAG_HIDDEN == 0)
	testing.expect(t,instr_tile(a,1,{}).poses[1].offset.w == 0x33AACC)
	step(&s,Cmd_Select_Part{2,false})
	step(&s,Cmd_Instr{action=.Show})
	step(&s,Cmd_Instr{action=.Activate_Step,id=1})
	step(&s,Cmd_Save_Project{path="review.plyp"})
	step(&s,Cmd_New_Project{})
	step(&s,Cmd_Load_Project{path="review.plyp"})
	testing.expect(t,doc.active == 0 && !doc.assembly && instr_tile(a,-1,{}).cam == first)
	step(&s,Cmd_Render_PNG{"review.png",1280,720,""})
	active := doc.views[doc.active]
	testing.expect(t,rect_contains(doc.board.rect,rect_center(instr_position(&doc.board,active.pos,instr_size(active)))))
	testing.expect(t,instr_tile(a,-1,{}).cam == first)
	step(&s,Cmd_Instr{action=.All})
	step(&s,Cmd_Instr{action=.Begin})
	step(&s,Cmd_Orbit_Camera{dyaw=0.2})
	step(&s,Cmd_Instr{action=.Finish})
	testing.expect(t,doc.views[1].camera == second && doc.views[0].camera == first)
	cli(&s,"instr Commit_Camera")
	testing.expect(t,doc.views[1].camera != second && doc.views[0].camera != first)
	step(&s,Cmd_Undo{})
	testing.expect(t,!doc.assembly && doc.views[1].camera == second && doc.views[0].camera == first)
	step(&s,Cmd_Instr{action=.Assembly})
	testing.expect(t,instr_tile(a,-1,{}).cam == a.camera)
	step(&s,Cmd_Instr{action=.Top})
	base := instr_tile(a,-1,{}).cam
	step(&s,Cmd_Instr{action=.Insert_After})
	testing.expect(t,doc.views[2].camera == base && doc.views[1].camera == second && doc.views[0].camera == first)
}

@(test)
integration_instruction_transforms :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/transform") { return }
	defer scenario_end(&s,".build/state_transform.json",2,3,23)
	a := &s.app
	doc := &a.instr
	step(&s,Cmd_Load_Sample{"cabinet_v1"})
	start := a.camera
	dr := Rect{0,0,500,500}
	view_touch_camera(a,{touch_scroll={1,1}},dr)
	testing.expect(t,a.camera.target == start.target && a.camera.has_basis && a.camera.distance == start.distance)
	view_touch_camera(a,{touch_scroll={1,1},shift=true},dr)
	testing.expect(t,a.camera.target != start.target)
	view_touch_camera(a,{touch_scroll={0,1},ctrl=true},dr)
	testing.expect(t,a.camera.distance < start.distance)
	step(&s,Cmd_Switch_Studio{.Instructions})
	step(&s,Cmd_Select_Part{0,false})
	cli(&s,"instr Transform 3d Move 1 12")
	step(&s,Cmd_Instr{action=.New_Step})
	testing.expect(t,instr_tile(a,0,{}).poses[0].offset.x == 12)
	step(&s,Cmd_Instr{action=.Duplicate})
	step(&s,Cmd_Instr{action=.All})
	step(&s,Cmd_Select_Part{0,false})
	step(&s,Cmd_Select_Part{1,true})
	cli(&s,"instr Transform 3d Rotate 3 90")
	cli(&s,"instr Transform 3d Align 2 0")
	cli(&s,"instr Transform 3d Spacing 1 1.5")
	testing.expect(t,instr_tile(a,0,{}).poses[0].rotation.z == 0)
	cli(&s,"instr Copy_Selected")
	cli(&s,"instr Activate_Step 1")
	tile := instr_tile(a,0,{})
	testing.expect(t,math.abs(tile.poses[0].rotation.z-0.707107)<0.001 && tile.poses[2].rotation.w == 1)
	testing.expect(t,tile.poses[0].offset == instr_tile(a,1,{}).poses[0].offset)
	step(&s,Cmd_Instr{action=.Select,id=1})
	doc.board.rect,doc.board.zoom = {500,0,1000,500},2
	a.ui.design_rect,a.ui.has_design_rect = dr,true
	key :: proc(a: ^App_State,pos: Vec2,ev: UI_Key_Event) {
		app_process_keyboard(a,{mouse_pos=pos,key_count=1,keys={0=ev}})
		_ = app_drain_commands(a)
	}
	p := Vec2{650,200}
	old := doc.views[0]
	key(a,p,{vk='G',scan=34})
	instr_edit_input(a,{mouse_pos=p+Vec2{40,10}})
	testing.expect(t,doc.views[0].pos == old.pos && doc.edit.offset == Vec2_f64{20,5})
	key(a,p,{vk=VK_ESCAPE})
	testing.expect(t,doc.views[0] == old)
	key(a,p,{vk='S',scan=31})
	key(a,p,{char_rune='2'})
	key(a,p,{vk=VK_SPACE,ctrl=true})
	instr_edit_input(a,{mouse_pos=p})
	testing.expect(t,doc.views[0].scale == old.scale*2)
	step(&s,Cmd_Undo{})
	testing.expect(t,doc.views[0] == old)
	key(a,p,{vk='R',scan=19})
	pivot := canvas_screen({500,0},doc.board.pan,doc.board.zoom,old.pos+instr_half(old))
	end := pivot+Vec2(rotate_vec2_cw_deg(Vec2_f64(p-pivot),17))
	instr_edit_input(a,{mouse_pos=end})
	preview_cam := instr_tile(a,0,{},true).cam
	testing.expect(t,doc.views[0] == old && preview_cam != instr_tile(a,0,{}).cam)
	instr_edit_input(a,{mouse_pos=end,mouse_left_dn=true})
	expected_camera := old.camera
	camera_free_orbit(&expected_camera,0,0,-math.PI/12)
	testing.expect(t,doc.views[0].camera == expected_camera && preview_cam == expected_camera && instr_tile(a,0,{}).cam == expected_camera)
	step(&s,Cmd_Instr{action=.All})
	key(a,p,{vk='A',scan=30})
	instr_edit_input(a,{mouse_pos=p+Vec2{0,30},mouse_left_dn=true})
	testing.expect(t,doc.views[0].pos.y == doc.views[1].pos.y)
	key(a,{100,100},{vk='G',scan=34})
	instr_edit_input(a,{mouse_pos={130,120},g_held=true})
	testing.expect(t,doc.edit.mode == .Move && !doc.edit.canvas)
	instr_edit_input(a,{focus_lost=true})
	testing.expect(t,doc.edit.mode == .None)
	key(a,{100,100},{vk='R',scan=19})
	instr_edit_input(a,{mouse_pos={130,100},r_held=true})
	instr_edit_input(a,{mouse_right_dn=true,r_held=true})
	testing.expect(t,doc.edit.mode == .Rotate)
	key(a,{100,100},{vk=VK_ESCAPE})
	testing.expect(t,doc.edit.mode == .None)
	key(a,{100,100},{vk='S',scan=31})
	instr_edit_input(a,{mouse_pos={120,100},s_held=true})
	key(a,{100,100},{vk=VK_ESCAPE})
	key(a,{100,100},{vk='A',scan=30})
	instr_edit_input(a,{mouse_pos={110,100},a_held=true})
	key(a,{100,100},{vk=VK_ESCAPE})
	before := doc.views[0].camera
	view_touch_camera(a,{touch_scroll={2,-1}},dr)
	view_touch_camera(a,{touch_scroll={0,1},ctrl=true},dr)
	testing.expect(t,doc.touching && doc.views[0].camera == before && instr_work_view(a).camera != before)
	step(&s,Cmd_Instr{action=.Finish})
	pending_camera := instr_work_view(a).camera
	key(a,{100,100},{vk=VK_ESCAPE})
	testing.expect(t,instr_work_view(a).camera == pending_camera && doc.views[0].camera == before)
	cli(&s,"instr Commit_Camera")
	step(&s,Cmd_Undo{})
	testing.expect(t,doc.views[0].camera == before)
	key(a,{100,100},{vk='Q',scan=16})
	testing.expect(t,a.palette.kind == .None)
	step(&s,Cmd_Instr{action=.Paginate})
	step(&s,Cmd_Instr{action=.Frame})
	cli(&s,"instr Material Plywood")
	cli(&s,"instr Color 2873BD")
	step(&s,Cmd_Instr{action=.Arrow,delta={40,125,0}})
	step(&s,Cmd_Instr{action=.Note,text="Part",delta={225,120,0}})
	cli(&s,"instr Select_Object 1")
	cli(&s,"instr Transform canvas Rotate 0 15")
	cli(&s,"instr Transform canvas Spacing 0 1.25")
	cli(&s,"instr Select_Object 2 add")
	cli(&s,"instr Transform canvas Align 2 0")
	testing.expect(t,doc.objects[1].pos.y+15 == doc.objects[2].pos.y+12)
	saved_camera := doc.views[0].camera
	step(&s,Cmd_Save_Project{path="transform.plyp"})
	step(&s,Cmd_New_Project{})
	step(&s,Cmd_Load_Project{path="transform.plyp"})
	testing.expect(t,doc.views[0].camera == saved_camera && instr_tile(a,0,{}).poses[0].rotation.z > 0.7)
	testing.expect(t,doc.objects[1].scale == 1.25 && doc.objects[1].angle > 0)
	step(&s,Cmd_Render_PNG{"transform.png",1280,720,""})
	step(&s,Cmd_Instr_PDF{path="transform.pdf",dpi=150})
}

@(test)
integration_instructions_sequence :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/sequence") { return }
	defer scenario_end(&s,".build/state_sequence.json",2,3,23)
	a := &s.app
	doc := &a.instr
	step(&s,Cmd_Load_Sample{"cabinet_v1"})
	step(&s,Cmd_Switch_Studio{.Instructions})
	step(&s,Cmd_Instr{action=.New_Step})
	cli(&s,"instr Reflow 1 Four")
	step(&s,Cmd_Select_Part{0,false})
	step(&s,Cmd_Instr{action=.Color,text="C23A42"})
	step(&s,Cmd_Instr{action=.Insert_After})
	step(&s,Cmd_Instr{action=.Activate_Step,id=1})
	expect_instruction_action(&s,.Insert_After)
	app_process_keyboard(a,{key_count=2,keys={0={vk='E',scan=18,alt=true,shift=true},1={vk='E',scan=18,alt=true,shift=true,repeated=true}}})
	_ = app_drain_commands(a)
	if !testing.expect(t,len(doc.views)==3 && doc.active==1 && doc.views[0].id==1 && doc.views[1].id==3 && doc.views[2].id==2) { return }
	step(&s,Cmd_Undo{})
	testing.expect(t,len(doc.views)==2)
	step(&s,Cmd_Instr{action=.Activate_Step,id=1})
	step(&s,Cmd_Instr{action=.Hide})
	step(&s,Cmd_Instr{action=.Activate_Step,id=2})
	testing.expect(t,len(doc.views) == 2 && len(doc.keys) == 3)
	testing.expect(t,instr_tile(a,0,{}).flags[0] & BODY_FLAG_HIDDEN != 0)
	testing.expect(t,instr_tile(a,1,{}).poses[0].offset.w == 0xc23a42)
	step(&s,Cmd_Instr{action=.Duplicate})
	step(&s,Cmd_Instr{action=.Paginate})
	original := doc.views[2]
	testing.expect(t,original.page == 1 && doc.pages == 1 && original.pos != doc.views[1].pos)
	doc.board.rect,doc.board.zoom,doc.board.pan = {0,0,800,500},1,{}
	step(&s,Cmd_Instr{action=.Start_Edit,canvas=true,mode=.Move})
	instr_edit_input(a,{mouse_pos={100,50},d_held=true})
	testing.expect(t,doc.edit.insert && doc.edit.before == 1 && doc.views[2] == original)
	instr_edit_input(a,{mouse_pos={100,50}})
	testing.expect(t,!doc.edit.insert)
	instr_edit_input(a,{mouse_pos={100,50},d_held=true,mouse_left_dn=true})
	testing.expect(t,doc.views[0].id == original.id && doc.views[0].pos == original.pos+Vec2_f64{100,50})
	step(&s,Cmd_Undo{})
	testing.expect(t,doc.views[2] == original)
	cli(&s,"instr Select 1")
	cli(&s,"instr Select 3 add")
	cli(&s,"instr Insert 0")
	testing.expect(t,doc.views[0].id == 2 && doc.views[1].id == 1 && doc.views[2].id == 3)
	testing.expect(t,instr_tile(a,1,{}).flags[0] & BODY_FLAG_HIDDEN != 0)
	cli(&s,"instr Delete")
	testing.expect(t,len(doc.views) == 1 && len(doc.overrides) == 1)
	step(&s,Cmd_Undo{})
	testing.expect(t,len(doc.views) == 3 && instr_override_count(doc) == 3)
	cli(&s,"instr Clear_Selection")
	testing.expect(t,len(doc.selected) == 0)
	cli(&s,"instr Select_Object 0")
	cli(&s,"instr Delete")
	testing.expect(t,doc.pages == 0 && doc.views[2].page == 0 && len(doc.views) == 3)
	step(&s,Cmd_Undo{})
	testing.expect(t,doc.pages == 1 && doc.views[2] == original)
	step(&s,Cmd_Save_Project{path="sequence.plyp"})
	step(&s,Cmd_New_Project{})
	step(&s,Cmd_Load_Project{path="sequence.plyp"})
	testing.expect(t,instr_number_text(instr_number(doc,2)) == "3")
	step(&s,Cmd_Render_PNG{"sequence.png",1280,720,""})
	step(&s,Cmd_Instr_PDF{path="sequence.pdf",dpi=150})
	// Three step images, but only the page number should have outlined text.
	pdf,err := os.read_entire_file(".build/out/sequence/sequence.pdf",context.temp_allocator)
	end := strings.index(string(pdf),"endstream")
	testing.expect(t,err == nil && end > 0 && strings.count(string(pdf[:end])," Do Q\n") == 3 && strings.count(string(pdf[:end]),"f*\n") == 1)
	// Every step needs its own transparency mask, even without a detail frame.
	testing.expect(t,strings.count(string(pdf),"/SMask ") == 3)
	// A note occupies the fourth cell. Leave the first three steps where they are.
	cli(&s,"instr Activate_Step 3")
	cli(&s,"instr Note Tip 265 135")
	cli(&s,"instr Duplicate")
	testing.expect(t,doc.pages == 2 && doc.views[3].page == 2 && doc.views[2] == original)
	step(&s,Cmd_Undo{})
	cli(&s,"instr Select 3")
	cli(&s,"instr Select_Object 1 add")
	cli(&s,"instr Move 10 20")
	testing.expect(t,doc.views[2].pos == original.pos+Vec2_f64{10,20} && doc.objects[1].pos == {275,155})
	step(&s,Cmd_Undo{})
	testing.expect(t,doc.views[2] == original && doc.objects[1].pos == {265,135})
}

@(test)
integration_instructions_appearance :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/appearance") { return }
	defer scenario_end(&s,".build/state_appearance.json",2,3,23)
	a := &s.app
	doc := &a.instr
	step(&s,Cmd_Load_Sample{"cabinet_v1"})
	step(&s,Cmd_Switch_Studio{.Instructions})
	step(&s,Cmd_Instr{action=.New_Step})
	step(&s,Cmd_Instr{action=.Duplicate})
	step(&s,Cmd_Instr{action=.Duplicate})
	step(&s,Cmd_Instr{action=.Select,id=1,add=true})
	step(&s,Cmd_Select_Part{0,false})
	step(&s,Cmd_Select_Part{1,true})
	cli(&s,"instr Color D24D32")
	cli(&s,"instr Material Metal")
	testing.expect_value(t,len(doc.overrides),2)
	testing.expect(t,!instr_apply(a,Cmd_Instr{action=.Color,text="bad hex"}))
	step(&s,Cmd_Instr{action=.Ghost})
	step(&s,Cmd_Instr{action=.Reset})
	for o in doc.overrides {
		testing.expect(t,o.view == 3 && o.color == 0x1d24d32 && o.material == .Metal && o.visibility == 0)
	}
	step(&s,Cmd_Instr{action=.Reset_Appearance})
	testing.expect_value(t,len(doc.overrides),0)
	step(&s,Cmd_Undo{})
	testing.expect_value(t,len(doc.overrides),2)
	key :: proc(a: ^App_State,ev: UI_Key_Event) {
		app_process_keyboard(a,{key_count=1,keys={0=ev}})
		_ = app_drain_commands(a)
	}
	old := doc.views[1].camera
	key(a,{vk='C',scan=46})
	key(a,{vk='3',scan=4})
	testing.expect(t,instr_work_view(a).camera != doc.views[0].camera)
	key(a,{vk='C',scan=46})
	key(a,{vk='C',scan=46})
	_,_,fwd := camera_basis(doc.views[0].camera)
	testing.expect(t,fwd.z < -0.999 && doc.views[1].camera == old && doc.views[0].camera == doc.views[2].camera)
	step(&s,Cmd_Instr{action=.Frame})
	step(&s,Cmd_Instr{action=.Paginate})
	step(&s,Cmd_Save_Project{path="appearance.plyp"})
	step(&s,Cmd_New_Project{})
	step(&s,Cmd_Load_Project{path="appearance.plyp"})
	testing.expect_value(t,len(doc.overrides),2)
	step(&s,Cmd_Select_Part{0,false})
	step(&s,Cmd_Instr{action=.Begin_Color,text="Auto"})
	for ch in "#000000" { key(a,{char_rune=ch}) }
	testing.expect(t,instr_tile(a,2,{},true).poses[0].offset.w == 0)
	testing.expect(t,instr_tile(a,2,{}).poses[0].offset.w == 0xd24d32)
	key(a,{vk=VK_ESCAPE})
	testing.expect(t,!doc.editing_color && len(doc.overrides) == 2)
	step(&s,Cmd_Instr{action=.Begin_Color,text="Auto"})
	for ch in "#3085B2" { key(a,{char_rune=ch}) }
	key(a,{vk=VK_SPACE,ctrl=true})
	tile := instr_tile(a,2,{})
	testing.expect(t,tile.poses[0].offset.w == 0x3085b2 && tile.poses[0].pivot.w == 11)
	testing.expect(t,instr_tile(a,1,{}).poses[0].pivot.w == 0)
	step(&s,Cmd_Render_PNG{"appearance.png",1600,900,""})
	testing.expect(t,rect_height(a.ui.design_rect) > 0 && rect_width(a.ui.design_rect) > 0)
	step(&s,Cmd_Instr{action=.Begin_Color,text="#3085B2"})
	step(&s,Cmd_Render_PNG{"picker.png",1280,720,""})
	key(a,{vk=VK_ESCAPE})
	step(&s,Cmd_Instr{action=.Begin_Engraving,text="#865431"})
	for ch in "#FD33FF" { key(a,{char_rune=ch}) }
	step(&s,Cmd_Render_PNG{"ink-picker.png",1280,720,""})
	testing.expect(t,instr_tile(a,2,{},true).poses[0].offset.w == 0x3085b2)
	key(a,{vk=VK_ESCAPE})
	testing.expect(t,!doc.editing_color && doc.plates[0].axis.w == 0)
	step(&s,Cmd_Instr_PDF{path="appearance.pdf",dpi=150})
}

@(test)
test_number_pages_with_loose_steps :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	doc := Instr_State{
		pages=5,objects=make([dynamic]Instr_Object,context.temp_allocator),
		views=make([dynamic]Instr_View,context.temp_allocator),labels=make(map[u32]Instr_Number,context.temp_allocator),
	}
	for i in 1 ..= doc.pages { append(&doc.objects,Instr_Object{kind=.Page,id=i,page=i}) }
	testing.expect(t,instr_number_pages(&doc) == 0)
	// Pages 1 and 4 have no steps. The three occupied pages form a cycle.
	for page,i in ([5]u32{0,5,5,2,3}) {
		append(&doc.views,Instr_View{page=page,id=u32(i+1),step=u32(i == 2 ? 2 : i+1)})
	}
	_ = instr_import_labels(&doc)
	testing.expect(t,instr_number_pages(&doc) == 3)
	for id,i in ([5]u32{1,5,2,4,3}) {
		testing.expect(t,doc.objects[i].id == id && doc.objects[i].page == u32(i+1))
	}
	for page,i in ([5]u32{0,2,2,3,5}) { testing.expect(t,doc.views[i].page == page) }
	testing.expect(t,instr_number_text(instr_number(&doc,1)) == "2a" && instr_number_text(instr_number(&doc,2)) == "2b")
	testing.expect(t,instr_number_pages(&doc) == 0)
}

@(test)
integration_number_pages :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/number_pages") { return }
	a,doc := &s.app,&s.app.instr
	defer free_all(context.temp_allocator)
	defer app_destroy(a)
	step(&s,Cmd_Load_Sample{"cabinet_v1"})
	step(&s,Cmd_Select_Part{0,false})
	step(&s,Cmd_Send_Flat{skip_non_flat=false})
	step(&s,Cmd_Select_Flat{3,false})
	step(&s,Cmd_Translate_Selected_Flats{delta_mm={-310.8,12}})
	step(&s,Cmd_Switch_Studio{.Instructions})
	cli(&s,"instr Deselect")
	cli(&s,"instr Frame")
	cli(&s,"instr New_Step")
	cli(&s,"instr Reflow 1 Pair")
	for _ in 0..<3 { cli(&s,"instr Duplicate") }
	if !testing.expect(t,doc.pages == 2 && len(doc.views) == 4) { return }
	// Page 2 becomes an illustrated divider. Move the last pair to page 3
	// and put it first in reading order, leaving page numbers untouched.
	cli(&s,"instr Note Divider 68 235")
	cli(&s,"instr Add_Page 950 0")
	cli(&s,"instr Page_Format 3 A4_Landscape")
	cli(&s,"instr Select 3")
	cli(&s,"instr Select 4 add")
	cli(&s,"instr Place 3")
	cli(&s,"instr Insert 1")
	cli(&s,"instr Layout_Lock 3 on")
	cli(&s,"instr Select_Map 3 1")
	cli(&s,"instr Map_Scale 75")
	first,divider,last := instr_page(doc,1)^,instr_page(doc,2)^,instr_page(doc,3)^
	before := doc.views[0]
	if !testing.expect(t,before.id == 3 && before.page == 3 && instr_preflight(a) == .Warnings) { return }
	testing.expect(t,strings.contains(app_get_status(a),"pages out of order"))
	m := instr_page_map(a,last)
	if !testing.expect(t,len(m.sheets) == 1 && len(m.fills) > 0) { return }
	key := m.sheets[0].key
	expect_instruction_action(&s,.Number_Pages)
	cli(&s,"instr Number_Pages")
	testing.expect(t,doc.changed && instr_preflight(a) == .Clean)
	first.page,last.page = 3,1
	before.pos -= last.pos
	last.pos,divider.pos,first.pos = {51.5,0},{0,215},{0,420}
	before.pos += last.pos
	testing.expect(t,instr_page(doc,1)^ == last && instr_page(doc,2)^ == divider && instr_page(doc,3)^ == first)
	testing.expect(t,doc.objects[2].kind == .Note && doc.objects[2].page == 2)
	before.page = 1
	testing.expect(t,doc.views[0] == before && doc.views[1].page == 1 && doc.views[2].page == 3 && doc.views[3].page == 3)
	testing.expect(t,doc.selected[key] && instr_map_style(doc,key).scale == 0.75)
	lines := make([dynamic]Instr_Stroke,context.temp_allocator)
	labels := make([dynamic]Instr_Map_Label,context.temp_allocator)
	fills := make([dynamic]Instr_Map_Fill,context.temp_allocator)
	instr_map(a,last,&lines,&labels,&fills)
	if !testing.expect(t,len(lines) >= 4 && len(labels) == 1 && len(fills) > 0) { return }
	testing.expect(t,lines[0].page == 1 && labels[0].page == 1 && fills[0].page == 1)
	cli(&s,"instr Number_Pages")
	testing.expect(t,!doc.changed)
	step(&s,Cmd_Undo{})
	testing.expect(t,doc.views[0].page == 3 && instr_page(doc,3).id == last.id)
	step(&s,Cmd_Redo{})
	testing.expect(t,doc.views[0] == before && instr_page(doc,1)^ == last)
	step(&s,Cmd_Save_Project{path="numbered.plyp"})
	step(&s,Cmd_New_Project{})
	step(&s,Cmd_Load_Project{path="numbered.plyp"})
	testing.expect(t,doc.views[0] == before && instr_page(doc,1)^ == last && instr_page(doc,2)^ == divider)
	cli(&s,"instr_pdf subset.pdf 150 3,1 strict")
	data,err := os.read_entire_file(".build/out/number_pages/subset.pdf",context.temp_allocator)
	if !testing.expect(t,err == nil) { return }
	a4 := strings.index(string(data),"/MediaBox [0 0 841.88")
	booklet := strings.index(string(data),"/MediaBox [0 0 1133.85")
	testing.expect(t,a4 >= 0 && booklet > a4 && strings.contains(string(data),"/Count 2"))
	// The first and fourth steps are now on the same page.
	cli(&s,"instr Select 4")
	cli(&s,"instr Insert 0")
	cli(&s,"instr Number_Pages")
	testing.expect(t,!doc.changed && doc.views[3].page == 1 && instr_preflight(a) == .Warnings)
	testing.expect(t,strings.contains(app_get_status(a),"split sequence between step 3 (page 3) and step 4 (page 1)"))
	cli(&s,"instr Preflight")
	cli(&s,"instr Select_Object 0")
	step(&s,Cmd_Instr_PDF{path="selected.pdf",dpi=150,selected=true})
	testing.expect(t,strings.contains(app_get_status(a),"Exported PDF with warnings"))
	testing.expect(t,!app_execute_command(a,Cmd_Instr_PDF{path="invalid.pdf",dpi=150,pages="4"}))
}

@(test)
integration_instructions_pages :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/pages") { return }
	defer scenario_end(&s,".build/state_pages.json",2,3,23)
	step(&s,Cmd_Load_Sample{"cabinet_v1"})
	step(&s,Cmd_Switch_Studio{.Instructions})
	doc := &s.app.instr
	step(&s,Cmd_Instr{action=.New_Step})
	cli(&s,"instr Reflow 1 Four")
	step(&s,Cmd_Instr{action=.Paginate})
	step(&s,Cmd_Instr{action=.Duplicate})
	cli(&s,"instr Place 1")
	testing.expect(t,doc.views[0].pos.x == 98.5 && doc.views[1].pos.x == 271.5)
	cli(&s,"instr Page_Format 1 A4_Portrait")
	cli(&s,"instr Reflow 1 Pair")
	testing.expect(t,doc.views[1].pos.y > doc.views[0].pos.y && instr_host(doc,{304,296}) == 1 && instr_host(doc,{306,1}) == 0)
	before := doc.views[0]
	testing.expect(t,!instr_apply(&s.app,{action=.Reflow,id=1,grid=.Hero}) && doc.views[0] == before)
	cli(&s,"instr Layout_Lock 1 on")
	cli(&s,"instr Duplicate")
	testing.expect(t,doc.pages == 2 && doc.views[2].page == 2 && doc.views[0] == before)
	step(&s,Cmd_Undo{})
	testing.expect(t,doc.pages == 1 && doc.objects[0].layout_locked && len(doc.views) == 2)
	testing.expect(t,!instr_apply(&s.app,{action=.Reflow,id=1,grid=.Four}))
	step(&s,Cmd_Undo{})
	testing.expect(t,!doc.objects[0].layout_locked)
	step(&s,Cmd_Redo{})
	cli(&s,"instr Add_Page 300 0")
	cli(&s,"instr Add_Page 760 0")
	cli(&s,"instr Page_Format 3 Letter_Landscape")
	cli(&s,"instr Note Tip 120 624")
	cli(&s,"instr Edit_Note 3 Revised")
	step(&s,Cmd_Save_Project{path="pages.plyp"})
	step(&s,Cmd_New_Project{})
	step(&s,Cmd_Load_Project{path="pages.plyp"})
	testing.expect(t,doc.objects[0].layout_locked && doc.objects[0].grid == .Pair && doc.objects[0].format == .A4_Portrait)
	cli(&s,"instr Select_Object 2")
	cli(&s,"instr Select_Object 0 add")
	mask,n := instr_print_selection(doc,{selected=true})
	testing.expect(t,n == 2 && mask[1] && mask[3] && !mask[2])
	for invalid in ([]string{"0","4","2-1","2-","1,4","1-2-3"}) {
		_,count := instr_print_selection(doc,{pages=invalid})
		testing.expect(t,count == 0,invalid)
	}
	cli(&s,"instr Preflight")
	cli(&s,"instr_pdf subset.pdf 150 3,1-1,3 strict")
	data,err := os.read_entire_file(".build/out/pages/subset.pdf",context.temp_allocator)
	testing.expect(t,err == nil && strings.contains(string(data),"/Count 2") && strings.contains(string(data),"/MediaBox [0 0 595.275") && strings.contains(string(data),"/MediaBox [0 0 792.000") && strings.contains(string(data),"f*\n"))
	testing.expect(t,string(doc.objects[3].text[:7]) == "Revised")
	step(&s,Cmd_Instr{action=.Fit})
	step(&s,Cmd_Render_PNG{"pages.png",1440,800,""})
	cli(&s,"instr Layout_Lock 1 off")
	cli(&s,"instr Page_Format 1 Booklet")
	cli(&s,"instr Select 2")
	cli(&s,"instr Place 2")
	cli(&s,"instr Reflow 1 Hero")
	cli(&s,"instr Note Assemble 16 165")
	cli(&s,"instr Arrow 133 160")
	cli(&s,"instr_pdf hero.pdf 150 1 strict")
	cli(&s,"instr_png page.png 150 1 strict")
	png,read_err := os.read_entire_file(".build/out/pages/page.png",context.temp_allocator)
	testing.expect(t,read_err == nil && len(png) > 24 && string(png[16:24]) == "\x00\x00\x09\x3a\x00\x00\x04\x9d")
	// Keep a pending publication at the commit boundary while the live page changes.
	job := &s.app.export_job
	job^ = {in_flight=true,path=".build/out/pages/page.png",print={page_count=1}}
	defer job^ = {}
	previous := doc.views[0].pos
	step(&s,Cmd_Instr{action=.Select,id=1})
	step(&s,Cmd_Instr{action=.Move,delta={5,0,0}})
	testing.expect(t,doc.views[0].pos.x == previous.x+5)
	step(&s,Cmd_Instr{action=.Cancel_Print})
	testing.expect(t,!instr_print_commit(job,nil))
	after,after_err := os.read_entire_file(job.path,context.temp_allocator)
	testing.expect(t,after_err == nil && string(after) == string(png))
}

@(test)
integration_instructions_bulk :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s, t, ".build/out/instructions_bulk") { return }
	defer scenario_end(&s, ".build/state_instructions_bulk.json", 2, 3, 23)

	step(&s, Cmd_Load_Sample{"cabinet_v1"})
	step(&s, Cmd_Switch_Studio{.Instructions})
	step(&s, Cmd_Instr{action = .Note, text = "Loose", delta = {-10, -15, 0}})
	step(&s, Cmd_Save_Project{path = "objects.plyp"})
	step(&s, Cmd_New_Project{})
	step(&s, Cmd_Load_Project{path = "objects.plyp"})
	step(&s, Cmd_Instr{action = .Move_Object, id = 0, delta = {25, 30, 0}})
	step(&s, Cmd_Instr{action = .Add_Page, delta = {0, 0, 0}})
	step(&s, Cmd_Instr{action = .Move_Object, id = 0, delta = {5, 5, 0}})
	step(&s, Cmd_Instr_PDF{path="notes.pdf",dpi=150})
	step(&s, Cmd_New_Project{})
	step(&s, Cmd_Load_Sample{"cabinet_v1"})
	step(&s, Cmd_Switch_Studio{.Instructions})
	step(&s, Cmd_Select_Part{0, false})
	step(&s, Cmd_Instr{action = .New_Step})
	cli(&s,"instr Reflow 1 Four")
	step(&s, Cmd_Instr{action = .Insert_After})
	step(&s, Cmd_Instr{action = .Insert_After})
	testing.expect_value(t, [4]int{len(s.app.instr.views), len(s.app.instr.keys), len(s.app.instr.overrides), int(s.app.instr.pages)}, [4]int{3, 3, 0, 1})
	step(&s, Cmd_Instr{action = .Activate_Step, id = 1})
	step(&s, Cmd_Instr{action = .Duplicate})
	step(&s, Cmd_Instr{action = .Select, id = 2, add = true})
	step(&s, Cmd_Instr{action = .Cycle, delta = {1, 0, 0}})
	step(&s, Cmd_Instr{action = .Cycle, delta = {-1, 0, 0}})
	testing.expect(t,len(s.app.instr.selected) == 2 && s.app.instr.selected[2] && s.app.instr.selected[4])
	step(&s, Cmd_Instr{action = .Select, id = 4, add = true})
	step(&s, Cmd_Instr{action = .Begin})
	step(&s, Cmd_Instr{action = .Orbit, delta = {0.1, 0.2, 0.3}})
	step(&s, Cmd_Instr{action = .Pan, delta = {0.04, -0.05, 0}})
	step(&s, Cmd_Instr{action = .Finish})
	step(&s, Cmd_Instr{action = .Begin})
	step(&s, Cmd_Instr{action = .Orbit, delta = {-1, 0, 0}})
	step(&s, Cmd_Instr{action = .Cancel})
	step(&s, Cmd_Select_Part{2, false})
	step(&s, Cmd_Instr{action = .Hide})
	testing.expect_value(t, [4]int{len(s.app.instr.views), len(s.app.instr.keys), len(s.app.instr.overrides), int(s.app.instr.pages)}, [4]int{4, 3, 1, 1})
	step(&s, Cmd_Undo{})
	testing.expect_value(t, [4]int{len(s.app.instr.views), len(s.app.instr.keys), len(s.app.instr.overrides), int(s.app.instr.pages)}, [4]int{4, 3, 0, 1})
	step(&s, Cmd_Redo{})
	testing.expect_value(t, [4]int{len(s.app.instr.views), len(s.app.instr.keys), len(s.app.instr.overrides), int(s.app.instr.pages)}, [4]int{4, 3, 1, 1})
	step(&s, Cmd_Instr{action = .Paginate})
	step(&s, Cmd_Save_Project{path = "instructions.plyp"})
	step(&s, Cmd_New_Project{})
	step(&s, Cmd_Load_Project{path = "instructions.plyp"})
	testing.expect_value(t, [4]int{len(s.app.instr.views), len(s.app.instr.keys), len(s.app.instr.overrides), int(s.app.instr.pages)}, [4]int{4, 3, 1, 1})
	step(&s, Cmd_Instr{action = .Activate_Step, id = 1})
	step(&s, Cmd_Render_PNG{"steps.png", 1280, 720, ""})
	step(&s, Cmd_Instr{action = .All})
	step(&s, Cmd_Select_Part{2, false})
	step(&s, Cmd_Instr{action = .Show})
	step(&s, Cmd_Render_PNG{"views.png", 1280, 720, ""})
	step(&s, Cmd_Instr_PDF{path="assembly.pdf",dpi=150})
	step(&s, Cmd_Instr{action = .Select, id = 4, add = false})
	step(&s, Cmd_Instr{action = .Move, delta = {207, -5, 0}})
	cli(&s, "expect_position 4 478.5 103")
	step(&s, Cmd_Undo{})
	cli(&s, "expect_position 4 271.5 108")
	step(&s, Cmd_Redo{})
	cli(&s, "expect_position 4 478.5 103")
	testing.expect(t,!app_execute_command(&s.app,Cmd_Instr{action = .Move_Object, id = 0, delta = {-80, -40, 0}}))
	cli(&s, "expect_position 4 478.5 103")
	cli(&s, "expect_position 3 98.5 108")
	step(&s, Cmd_Instr{action = .Note, text = "Check", delta = {345, -71, 0}})
	step(&s, Cmd_Instr{action = .Arrow, delta = {321, 88, 0}})
	step(&s, Cmd_Instr{action = .Move_Object, id = 2, delta = {35, 10, 0}})
	step(&s, Cmd_Save_Project{path = "freeform.plyp"})
	step(&s, Cmd_New_Project{})
	step(&s, Cmd_Load_Project{path = "freeform.plyp"})
	cli(&s, "expect_position 4 478.5 103")
	cli(&s, "expect_position 3 98.5 108")
	step(&s, Cmd_Instr{action = .Fit})
	step(&s, Cmd_Render_PNG{"freeform.png", 1600, 900, ""})
	step(&s, Cmd_Instr{action = .Add_Page, delta = {-100, -350, 0}})
	step(&s, Cmd_Instr{action = .Note, text = "Title", delta = {-80, -300, 0}})
	step(&s, Cmd_Instr_PDF{path="freeform.pdf",dpi=150})
	step(&s, Cmd_Instr{action = .Paginate})
	cli(&s, "expect_position 3 98.5 108")
	cli(&s, "expect_position 4 98.5 418")
}

@(test)
integration_diagnostics :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s, t, ".build/out/diagnostics") { return }
	defer scenario_end(&s, ".build/state_diagnostics.json", 3, 3, 23)

	step(&s, Cmd_Load_Sample{"cabinet_v1"})
	step(&s, Cmd_Select_Part{0, false})
	step(&s, Cmd_Send_Flat{skip_non_flat = false})
	cli(&s, "diag_dump .build/out/diagnostics/headless_diag minidump")

	rep, rep_err := os.read_entire_file(".build/out/diagnostics/headless_diag.txt", context.temp_allocator)
	testing.expect(t, rep_err == nil && strings.contains(string(rep), "Ply-Pilot Diagnostic / Crash Report") &&
	                  strings.contains(string(rep), "--- Stack Trace") &&
	                  strings.contains(string(rep), "Last Command:"))
	dmp, dmp_err := os.read_entire_file(".build/out/diagnostics/headless_diag.dmp", context.temp_allocator)
	testing.expect(t, dmp_err == nil && len(dmp) >= 32 && string(dmp[:4]) == "MDMP")
}

}

@(test)
integration_instruction_solid_without_flat :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/instruction_solid") { return }
	defer free_all(context.temp_allocator)
	defer app_destroy(&s.app)
	b: BRP0_Builder
	brep_builder_init(&b)
	off,n := brep_builder_add_string(&b,"Bent bracket")
	append(&b.components,BRP0_Component{token_offset=off,token_len=n,name_offset=off,name_len=n,visible_qty=1,
		flat_body_id=max(u32),flags=BRP0_COMP_FLAG_LEAF | BRP0_COMP_FLAG_SHEET_METAL})
	append(&b.nodes,BRP0_Node{parent_node=max(u32),name_offset=off,name_len=n,flags=BRP0_NODE_FLAG_LEAF})
	_ = brep_append_bent_bracket_geom(&b,"Bent bracket",{},0,0)
	raw := brep_builder_serialize(&b,context.temp_allocator)
	step(&s,Cmd_Ingest_Buffer{data=raw,source_label="Instructions"})
	snap := app_get_snapshot(&s.app)
	if !testing.expect(t,snap != nil && len(snap.model.bodies) == 1) { return }
	testing.expect(t,snap.comp_analysis[0].rejection == .No_Flat_Body)
	step(&s,Cmd_Switch_Studio{.Instructions})
	cli(&s,"instr New_Step")
	cli(&s,"instr Tree_Select 0")
	cli(&s,"instr Xray")
	testing.expect(t,instr_tile(&s.app,0,{}).flags[0] & 4096 != 0)
	testing.expect(t,instr_preflight(&s.app) == .Clean)
	step(&s,Cmd_Render_PNG{"bracket.png",1280,800,""})
}

@(test)
test_instruction_map_packing :: proc(t: ^testing.T) {
	for format in Instr_Format {
		paper := instr_paper(format)
		sheets := [4]Instr_Sheet{{size={150,300}},{size={30,150}},{size={300,300},rank=26},{size={360,180}}}
		scale := instr_measure_maps(paper,sheets[:])
		extent := instr_map_cells(paper,sheets[:],scale)
		testing.expect(t,extent.x < instr_strip(paper) && extent.y < paper.y)
		for sh in sheets {
			testing.expect(t,draw_len(sh.dim-sh.size*(sheets[0].dim.y/sheets[0].size.y)) < 1e-8)
			testing.expect(t,sh.dim.y > 0 && sh.tab.x > 0 && sh.tab.y > 0)
		}
		if format == .Booklet {
			a,b,c := sheets[0],sheets[1],sheets[2]
			testing.expect(t,a.corner.y == b.corner.y && a.corner.x+a.dim.x+a.tab.x < b.corner.x)
			testing.expect(t,c.corner.y > a.corner.y+a.dim.y && c.tab.x > a.tab.x)
		}
		// Equal stock heights stay equal when the narrow sheet needs its own row.
		maps := [5]Instr_Sheet{{size={360,180}},{size={360,180}},{size={360,180}},{size={70.6,180}},{size={360,180}}}
		k := instr_measure_maps(paper,maps[:])
		instr_map_cells(paper,maps[:],k)
		for sh,i in maps {
			testing.expect(t,sh.dim.y == maps[0].dim.y)
			if i > 0 { testing.expect(t,sh.corner.y > maps[i-1].corner.y+maps[i-1].dim.y) }
		}
		testing.expect(t,abs(maps[3].dim.x/maps[0].dim.x-70.6/360) < 1e-8)
	}
}

@(test)
integration_instruction_svg :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/instruction_svg") { return }
	a := &s.app
	defer free_all(context.temp_allocator)
	defer app_destroy(a)
	doc := &a.instr
	step(&s,Cmd_Load_Sample{"cabinet_v1"})
	step(&s,Cmd_Switch_Studio{.Instructions})
	cli(&s,"instr New_Step")
	src :: "tests/golden/instruction-symbol.svg"
	testing.expect(t,!app_execute_command(a,Cmd_Instr{action=.Import_SVG,text="tests/golden/artwork.dxf"}))
	testing.expect(t,len(doc.objects) == 1)
	testing.expect(t,app_dispatch_async_load(a,.Instruction_SVG,src))
	worker_pool_wait_idle(&a.pool)
	app_consume_async_load(a)
	if !testing.expect(t,len(doc.objects) == 2 && doc.objects[1].kind == .SVG) { return }
	testing.expect(t,doc.selected[instr_object_id(doc.objects[1])] && doc.objects[1].page == 1)
	step(&s,Cmd_Undo{})
	testing.expect(t,len(doc.objects) == 1)
	cli(&s,"instr Import_SVG tests/golden/instruction-symbol.svg 285 40")
	if !testing.expect(t,len(doc.objects) == 2) { return }
	o := doc.objects[1]
	testing.expect(t,len(a.vector_space.curves) == 0 && instr_object_half(o) == {13,13})
	cli(&s,"instr Move 14 12")
	testing.expect(t,doc.objects[1].pos == {299,52})
	step(&s,Cmd_Undo{})
	testing.expect(t,doc.objects[1] == o)
	step(&s,Cmd_Save_Project{path="symbol.plyp"})
	step(&s,Cmd_New_Project{})
	step(&s,Cmd_Load_Project{path="symbol.plyp"})
	if !testing.expect(t,len(doc.objects) == 2 && doc.objects[1] == o) { return }
	cli(&s,"instr Select_Object 1")
	step(&s,Cmd_Render_PNG{"canvas.png",1440,860,""})
	canvas_bytes,cerr := os.read_entire_file(".build/out/instruction_svg/canvas.png",context.temp_allocator)
	if !testing.expect(t,cerr == nil) { return }
	cw,ch,cc: c.int
	canvas_img := stbi.load_from_memory(raw_data(canvas_bytes),c.int(len(canvas_bytes)),&cw,&ch,&cc,4)
	if !testing.expect(t,canvas_img != nil) { return }
	defer stbi.image_free(canvas_img)
	board := &doc.board
	for p,i in ([3]Vec2_f64{{1.5,13},{13,13},{13,7}}) {
		sc := canvas_screen({board.rect.x0,board.rect.y0},board.pan,board.zoom,o.pos+p)
		k := (int(sc.y)*int(cw)+int(sc.x))*4
		if !testing.expect(t,k+3 < int(cw*ch)*4) { return }
		switch i {
		case 0: testing.expect(t,int(canvas_img[k]) > 200 && int(canvas_img[k+1]) < 95 && int(canvas_img[k+2]) < 110)
		case 1: testing.expect(t,int(canvas_img[k]) < 50 && int(canvas_img[k+1]) > 110 && int(canvas_img[k+2]) > 165)
		case 2: testing.expect(t,canvas_img[k] == 255 && canvas_img[k+1] == 255 && canvas_img[k+2] == 255)
		}
	}
	cli(&s,"instr_png symbol.png 150 1 strict")
	cli(&s,"instr_pdf symbol.pdf 150 all strict")
	pdf_bytes,perr := os.read_entire_file(".build/out/instruction_svg/symbol.pdf",context.temp_allocator)
	if testing.expect(t,perr == nil) {
		pdf_str := string(pdf_bytes)
		testing.expect(t,strings.contains(pdf_str,"f*\n") && strings.contains(pdf_str,"RG ") && strings.contains(pdf_str,"S Q\n"))
	}
	bytes,err := os.read_entire_file(".build/out/instruction_svg/symbol.png",context.temp_allocator)
	if !testing.expect(t,err == nil) { return }
	w,h,channels: c.int
	image := stbi.load_from_memory(raw_data(bytes),c.int(len(bytes)),&w,&h,&channels,4)
	if !testing.expect(t,image != nil) { return }
	defer stbi.image_free(image)
	for p,i in ([3]Vec2_f64{{1,13},{13,13},{13,7}}) {
		q := (o.pos+p)*(150.0/25.4)
		k := (int(q.y)*int(w)+int(q.x))*4
		if !testing.expect(t,k+3 < int(w*h)*4) { return }
		switch i {
		case 0: testing.expect(t,image[k] == 0xe4 && image[k+1] == 0x43 && image[k+2] == 0x52)
		case 1: testing.expect(t,image[k] == 0x15 && image[k+1] == 0x8b && image[k+2] == 0xc4)
		case 2: testing.expect(t,image[k+3] == 0)
		}
	}
	// Verify nonzero winding fill, curved Bezier/circle export, butt caps, and studio K3 transition.
	nz_path := ".build/out/instruction_svg/nonzero.svg"
	nz_svg := `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 26 26">` +
		`<path fill="#22aa44" d="M0 0H26V26H0Z M4 4H22V22H4Z"/>` +
		`<circle cx="13" cy="13" r="4" fill="#cc3322"/>` +
		`<line x1="8" y1="22" x2="18" y2="22" stroke="#1122aa" stroke-width="1MM" stroke-linecap="butt"/>` +
		`</svg>`
	if !testing.expect(t,os.write_entire_file(nz_path,transmute([]u8)nz_svg) == nil) { return }
	cli(&s,"instr Import_SVG .build/out/instruction_svg/nonzero.svg 330 40")
	if !testing.expect(t,len(doc.objects) == 3) { return }
	step(&s,Cmd_Render_PNG{"canvas-nz.png",1440,860,""})
	if nzc_bytes,nzc_err := os.read_entire_file(".build/out/instruction_svg/canvas-nz.png",context.temp_allocator); testing.expect(t,nzc_err == nil) {
		nw,nh,nc: c.int
		img := stbi.load_from_memory(raw_data(nzc_bytes),c.int(len(nzc_bytes)),&nw,&nh,&nc,4)
		if testing.expect(t,img != nil) {
			defer stbi.image_free(img)
			o2 := doc.objects[2]
			for p,i in ([4]Vec2_f64{{6,13},{13,13},{13,22},{6.5,22}}) {
				sc := canvas_screen({board.rect.x0,board.rect.y0},board.pan,board.zoom,o2.pos+p)
				k := (int(sc.y)*int(nw)+int(sc.x))*4
				if testing.expect(t,k+3 < int(nw*nh)*4) {
					switch i {
					case 0,3: testing.expect(t,int(img[k]) < 70 && int(img[k+1]) > 140 && int(img[k+2]) < 100)
					case 1: testing.expect(t,int(img[k]) > 170 && int(img[k+1]) < 80 && int(img[k+2]) < 65)
					case 2: testing.expect(t,int(img[k]) < 60 && int(img[k+1]) < 70 && int(img[k+2]) > 135)
					}
				}
			}
		}
	}
	cli(&s,"instr_png nonzero.png 150 1 strict")
	cli(&s,"instr_pdf nonzero.pdf 150 all strict")
	nz_png,nz_err := os.read_entire_file(".build/out/instruction_svg/nonzero.png",context.temp_allocator)
	if testing.expect(t,nz_err == nil) {
		nw,nh,nc: c.int
		img := stbi.load_from_memory(raw_data(nz_png),c.int(len(nz_png)),&nw,&nh,&nc,4)
		if testing.expect(t,img != nil) {
			defer stbi.image_free(img)
			o2 := doc.objects[2]
			// Same-winding inner square stays solid green under nonzero fill; center circle is red.
			for p,i in ([2]Vec2_f64{{6,13},{13,13}}) {
				q := (o2.pos+p)*(150.0/25.4)
				k := (int(q.y)*int(nw)+int(q.x))*4
				if testing.expect(t,k+3 < int(nw*nh)*4) {
					if i == 0 { testing.expect(t,img[k] == 0x22 && img[k+1] == 0xaa && img[k+2] == 0x44) }
					else { testing.expect(t,img[k] == 0xcc && img[k+1] == 0x33 && img[k+2] == 0x22) }
				}
			}
		}
	}
	nz_pdf,nz_perr := os.read_entire_file(".build/out/instruction_svg/nonzero.pdf",context.temp_allocator)
	if testing.expect(t,nz_perr == nil) {
		testing.expect(t,strings.contains(string(nz_pdf)," c "))
	}
	step(&s,Cmd_Switch_Studio{.Arrange})
	step(&s,Cmd_Render_PNG{"arrange.png",1440,860,""})
	step(&s,Cmd_Switch_Studio{.Instructions})
	step(&s,Cmd_Render_PNG{"canvas-back.png",1440,860,""})
}

@(test)
integration_instruction_art :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/instruction_art") { return }
	defer scenario_end(&s,".build/state_instruction_art.json",3,3,23)
	a := &s.app
	doc := &a.instr
	step(&s,Cmd_Load_Sample{"cabinet_v1"})
	step(&s,Cmd_Select_Part{0,false})
	step(&s,Cmd_Send_Flat{skip_non_flat=false})
	step(&s,Cmd_Select_Flat{3,false})
	step(&s,Cmd_Translate_Selected_Flats{delta_mm={-310.8,12}})
	step(&s,Cmd_Switch_Studio{.Instructions})
	cli(&s,"instr New_Step")
	step(&s,Cmd_Select_Part{0,false})
	cli(&s,"instr Used")
	step(&s,Cmd_Select_Part{1,false})
	cli(&s,"instr Xray")
	cli(&s,"instr Xray_Intensity 75")
	step(&s,Cmd_Select_Part{0,false})
	cli(&s,"instr Fade")
	cli(&s,"instr Engraving 134B8C")
	cli(&s,"instr Rope")
	cli(&s,"instr Rope_Color C84224")
	cli(&s,"instr Fade")
	cli(&s,"instr Xray")
	cli(&s,"instr Xray_Intensity 150")
	cli(&s,"instr Toggle_Rope 1")
	cli(&s,"instr Toggle_Rope 1")
	cli(&s,"instr Rope_Point 4 2 0 0")
	cli(&s,"instr Arrow 150 28")
	cli(&s,"instr Arrow_Point 1 1 30 43")
	cli(&s,"instr Arrow_Fade 1")
	step(&s,Cmd_Save_Project{path="art.plyp"})
	step(&s,Cmd_New_Project{})
	step(&s,Cmd_Load_Project{path="art.plyp"})
	if !testing.expect(t,len(doc.details) == 5 && len(doc.objects) == 2) { return }
	tile := instr_tile(a,0,{})
	testing.expect(t,tile.effects.xray && tile.effects.rope_xray && len(tile.effects.ropes) == 1)
	testing.expect(t,tile.flags[1] >> 16 == 7500 && u32(tile.effects.ropes[0][3].w) == (15000<<16 | 12288))
	testing.expect(t,tile.flags[0] & 8192 != 0 && transmute(u32)tile.effects.ropes[0][2].w == 0x01c84224)
	testing.expect(t,transmute(u32)doc.plates[0].axis.w == 0x01134b8c)
	testing.expect(t,instr_arrow(doc.objects[1]).points[1] == {30,43} && instr_arrow(doc.objects[1]).fade)
	lines := make([dynamic]Instr_Stroke,context.temp_allocator)
	instr_map(a,doc.objects[0],&lines)
	testing.expect(t,len(lines) >= 4 && len(instr_page_map(a,doc.objects[0]).fills) > 0)
	cli(&s,"instr Edit_Rope")
	// Put one end behind the stock to exercise depth testing in both views.
	line := tile.effects.ropes[0]
	_,_,f := camera_basis(doc.views[0].camera)
	q := line[0].xyz+f*camera_ortho_half_height(doc.views[0].camera)*1.3
	step(&s,Cmd_Instr{action=.Rope_Point,id=0,delta=q})
	step(&s,Cmd_Render_PNG{"rope-highlight.png",1280,840,""})
	cli(&s,"instr_png rope-highlight-print.png 150 1 strict")
	cli(&s,"instr Xray")
	step(&s,Cmd_Render_PNG{"rope-fade.png",1280,840,""})
	cli(&s,"instr Fade")
	step(&s,Cmd_Render_PNG{"canvas.png",1280,720,""})
	cli(&s,"instr_png art.png 150 1 strict")
	cli(&s,"instr_pdf art.pdf 150")
	cli(&s,"instr Add_Page 500 0")
	cli(&s,"instr Select 1")
	cli(&s,"instr Move 0 205")
	clear(&lines)
	instr_map(a,doc.objects[0],&lines)
	testing.expect(t,len(lines) == 0)
	instr_map(a,doc.objects[2],&lines)
	testing.expect(t,len(lines) >= 4 && len(instr_page_map(a,doc.objects[2]).fills) > 0)
	step(&s,Cmd_Undo{})
	step(&s,Cmd_Undo{})
	cli(&s,"instr Select 1")
	cli(&s,"instr Select_Object 1 add")
	cli(&s,"instr Delete")
	testing.expect(t,len(doc.views) == 0 && len(doc.details) == 1 && doc.details[0].kind == .Engraving && len(doc.objects) == 1)
	step(&s,Cmd_Undo{})
	testing.expect(t,len(doc.views) == 1 && len(doc.details) == 5 && len(doc.objects) == 2)
}

@(test)
integration_contact_band :: proc(t: ^testing.T) {
	r: D3D11_Renderer
	if !testing.expect(t,render_init_headless(&r,200,200)) { return }
	defer render_destroy(&r)
	snap := Render_Snapshot{generation=1}
	verts: [4]BRP0_Mesh_Vertex
	for p,i in ([4]Vec3{{-5,-2,0},{5,-2,0},{5,2,0},{-5,2,0}}) {
		verts[i] = {pos=p,normal={0,0,1},body_id=0,face_id=0}
	}
	indices := [6]u32{0,1,2,0,2,3}
	snap.model.mesh_verts,snap.model.mesh_indices = verts[:],indices[:]
	poses: [1]Instr_Pose_GPU
	poses[0].rotation.w = 1
	poses[0].sx.w = 1
	// Local x = -2 through +1 contacts the wall. Moving the tab shifts both boundaries.
	patch := [1][3]Vec4{{{-2,-2,0,0},{1.0/3,0,0,0},{0,0.25,0,0}}}
	p := Render_Scene_Params{curr_snap=&snap,design_rect={0,0,200,200},has_design_rect=true,draw_curr_3d=true,
		poses=poses[:],curr_body_flags=[]u32{0},plates=[]Instr_Plate_GPU{{origin={0,0,0,3},axis={0,0,1,0}}},
		selected_face=max(u32),hovered_face=max(u32),effects={patches=patch[:]},
		cam={distance=10/0.42,has_basis=true,basis_right={1,0,0},basis_up={0,1,0},basis_fwd={0,0,-1}}}
	pixels := make([]u8,200*200*3,context.temp_allocator)
	// The Arrange material path has no instruction pose buffer. Its base
	// pixels must match the Step 3D stock before any emphasis is applied.
	poses[0].sx.w = 0
	render_draw_frame(&r,&p)
	if !testing.expect(t,render_read_image(&r,"","",pixels)) { return }
	reference := pixels[(100*200+100)*3:][:3]
	expected := [3]u8{reference[0],reference[1],reference[2]}
	p.poses = nil
	render_draw_frame(&r,&p)
	if !testing.expect(t,render_read_image(&r,"","",pixels)) { return }
	testing.expect(t,expected == [3]u8{reference[0],reference[1],reference[2]} && expected[0] > expected[2])
	p.poses = poses[:]
	// A rope passes behind the plate. X-ray must tint the occluded section
	// while Fade alone must leave the foreground unchanged.
	line := [4]Vec4{{-8,0,-2,0.8},{-3,0,-2,2},{3,0,-2,transmute(f32)u32(0x01a02010)},{8,0,-2,0}}
	// A click must land on the visible tube, including its cap. The wall
	// wins at the center, and a near miss outside the diameter stays empty.
	for sample in ([][3]u32{{30,100,PICK_ROPE},{15,100,PICK_ROPE},{100,100,0},{30,110,max(u32)}}) {
		id,_ := render_pick_face(&r,&snap,p.cam,p.design_rect,i32(sample.x),i32(sample.y),p.curr_body_flags,false,p.poses,ropes=[][4]Vec4{line})
		testing.expect_value(t,id,sample.z)
	}
	front := line
	for &v in front { v.z = 2 }
	for order in 0..<2 {
		lines := [2][4]Vec4{line,front}
		if order == 1 { lines[0],lines[1] = front,line }
		id,_ := render_pick_face(&r,&snap,p.cam,p.design_rect,100,100,p.curr_body_flags,false,p.poses,ropes=lines[:])
		testing.expect_value(t,id,PICK_ROPE | u32(1-order))
	}
	// The selected span follows an unselected one in the editor buffer.
	for &v in front { v.y = 4 }
	p.effects.ropes = [][4]Vec4{line,front}
	render_draw_frame(&r,&p)
	plain := make([]u8,len(pixels),context.temp_allocator)
	if !testing.expect(t,render_read_image(&r,"","",plain)) { return }
	p.effects.selected_rope = {1,1}
	render_draw_frame(&r,&p)
	if !testing.expect(t,render_read_image(&r,"","",pixels)) { return }
	for y in ([]int{60,100}) {
		start,end := (y-14)*600,(y+14)*600
		testing.expect_value(t,hash_bytes_simd(plain[start:end]) != hash_bytes_simd(pixels[start:end]),y == 60)
	}
	p.effects.selected_rope = {}
	p.effects.ropes = [][4]Vec4{line}
	for style in ([]int{0,8192,4096}) {
		p.effects.ropes[0][3].w = f32(style)
		p.effects.rope_xray = style == 4096
		render_draw_frame(&r,&p)
		if !testing.expect(t,render_read_image(&r,"","",pixels)) { return }
		visible := pixels[(100*200+30)*3:][:3]
		if style == 0 {
			// Both rounded caps extend beyond the original endpoints.
			for x in ([]int{15,184}) {
				tip := pixels[(100*200+x)*3:][:3]
				testing.expect(t,tip[0] > 80 && tip[0] > tip[2])
			}
		}
		if style == 4096 {
			testing.expect(t,reference[0] < expected[0] && reference[2] > expected[2])
			testing.expect(t,visible[2] > visible[0])
		} else {
			testing.expect(t,expected == [3]u8{reference[0],reference[1],reference[2]})
			testing.expect(t,(visible[1] > 70) == (style == 8192))
		}
	}
	// A second wall behind the first leaves the foreground unchanged but
	// reduces the tint of the same rope pixel.
	one_wall := reference[2]
	for level in ([]u32{5000,15000}) {
		p.effects.ropes[0][3].w = f32(4096 | level<<16)
		render_draw_frame(&r,&p)
		if !testing.expect(t,render_read_image(&r,"","",pixels)) { return }
		testing.expect(t,reference[2] > expected[2] && (level < 10000 ? reference[2] < one_wall : reference[2] > one_wall))
	}
	p.effects.ropes[0][3].w = 4096
	double_verts: [8]BRP0_Mesh_Vertex
	for v,i in verts {
		double_verts[i],double_verts[i+4] = v,v
		double_verts[i+4].pos.z = -1
	}
	double_indices := [12]u32{0,1,2,0,2,3,4,5,6,4,6,7}
	snap.model.mesh_verts,snap.model.mesh_indices = double_verts[:],double_indices[:]
	snap.generation += 1
	render_draw_frame(&r,&p)
	if !testing.expect(t,render_read_image(&r,"","",pixels)) { return }
	testing.expect(t,reference[2] > expected[2] && reference[2] < one_wall)
	snap.model.mesh_verts,snap.model.mesh_indices = verts[:],indices[:]
	snap.generation += 1
	p.effects.ropes,p.effects.rope_xray = nil,false
	// A projected editor stroke and its selected handles cross the same plate.
	k3: K3_Frame_List
	o := &k3.overlays[1]
	o.clip,o.depth_test = p.design_rect,true
	z := transmute(f32)u32(0x68006800)
	stroke := K3_Curve_GPU{ab={30,100,120,100},uv={60,100,90,100},anchor_pad={z,z},
		kind_flags=(1<<31)|3|192|768,color=0xffffffff}
	overlay_add(&o.curves,stroke)
	overlay_add(&o.handles,stroke)
	o.filter = 2
	p.k3 = &k3
	render_draw_frame(&r,&p)
	if !testing.expect(t,render_read_image(&r,"","",pixels)) { return }
	for pair in ([][2]int{{30,120},{40,100}}) {
		front := pixels[(100*200+pair[0])*3]
		behind := pixels[(100*200+pair[1])*3]
		testing.expect(t,behind > 100 && behind < front)
	}
	p.k3 = nil
	poses[0].sx.w = 1
	for shift in 0 ..< 2 {
		poses[0].offset.x = f32(shift)*2
		render_draw_frame(&r,&p)
		if !testing.expect(t,render_read_image(&r,"","",pixels)) { return }
		for x in 52 ..< 148 {
			i := (200*100+x+shift*20)*3
			orange := pixels[i] > 190 && pixels[i+1] < 120 && pixels[i+2] < 55
			if !testing.expect(t,orange == (x >= 80 && x < 110)) { return }
		}
	}
	// The same draw carries a model edge on the left and a score on the right.
	poses[0] = {rotation={0,0,0,1}}
	snap.edge_verts = []Edge_Vertex{
		{pos={-3,-1,0}},{pos={-3,1,0}},
		{pos={3,-1,0},flags=0x80000000,edge_id=0xff000000},{pos={3,1,0},flags=0x80000000,edge_id=0xff000000},
	}
	snap.marking_count = 2
	snap.generation += 1
	for flags in ([]u32{0,8192,8192|2048}) {
		p.curr_body_flags[0] = flags
		render_draw_frame(&r,&p)
		if !testing.expect(t,render_read_image(&r,"","",pixels)) { return }
		row := pixels[100*200*3:]
		testing.expect_value(t,min(row[69*3],row[70*3]) < row[65*3]-20,flags == 0)
		testing.expect(t,min(row[129*3],row[130*3]) < row[125*3]-20)
	}
}

@(test)
test_instruction_xray_intensity :: proc(t: ^testing.T) {
	a: App_State
	if !app_init(&a,true,0,nil,nil) { testing.expect(t,false); return }
	defer app_destroy(&a)
	defer free_all(context.temp_allocator)
	s := &a.instr
	testing.expect(t,app_execute_command(&a,Cmd_Load_Sample{"cabinet_v1"}))
	testing.expect(t,app_execute_command(&a,Cmd_Switch_Studio{.Instructions}))
	for action in ([]Instr_Action{.New_Step,.Rope,.Xray}) {
		if !testing.expect(t,app_execute_command(&a,Cmd_Instr{action=action})) { return }
	}
	app_inspector_begin_edit(&a,.Xray_Intensity,0,"40")
	testing.expect(t,u32(instr_tile(&a,0,{},true).effects.ropes[0][3].w)>>16 == 4000 && xray_intensity(s.details[0]) == 100)
	app_process_keyboard(&a,{key_count=1,keys={0={vk=VK_RETURN}}})
	_ = app_drain_commands(&a)
	testing.expect(t,xray_intensity(s.details[0]) == 40)
	testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.Xray_Intensity,delta={0,0,0}}))
	testing.expect(t,!instr_tile(&a,0,{}).effects.rope_xray && s.details[0].face & ROPE_XRAY != 0)
	testing.expect(t,app_execute_command(&a,Cmd_Undo{}))
	testing.expect(t,xray_intensity(s.details[0]) == 40)
	testing.expect(t,!app_execute_command(&a,Cmd_Instr{action=.Xray_Intensity,delta={201,0,0}}))
	testing.expect(t,xray_intensity(s.details[0]) == 40)
}

@(test)
test_instruction_rope_controls :: proc(t: ^testing.T) {
	a: App_State
	if !app_init(&a,true,0,nil,nil) { testing.expect(t,false); return }
	defer app_destroy(&a)
	defer free_all(context.temp_allocator)
	s := &a.instr
	testing.expect(t,app_execute_command(&a,Cmd_Load_Sample{"cabinet_v1"}))
	testing.expect(t,app_execute_command(&a,Cmd_Switch_Studio{.Instructions}))
	for action in ([]Instr_Action{.New_Step,.Rope,.Rope,.Toggle_Rope_Edit}) {
		testing.expect(t,app_execute_command(&a,Cmd_Instr{action=action}))
	}
	testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.Transform,mode=.Move,delta={0,75,0}}))
	first,second := s.details[0],s.details[1]
	area := Rect{0,0,800,800}
	a.ui.design_rect = area
	cam := instr_viewport_camera(instr_work_view(&a),area)
	vp,_,_,_ := camera_view_proj(cam,1)
	saved := rope_cubic(rope_path(s,first),0)
	other := rope_cubic(rope_path(s,second),0)
	points := instr_rope_project(saved,vp,area)
	mid := (points[0]+3*points[1]+3*points[2]+points[3])/8
	if !testing.expect(t,render_init_headless(&a.renderer,800,800)) { return }
	a.ui.has_design_rect = true
	params := app_build_render_params(&a,nil,nil)
	render_draw_frame(&a.renderer,&params)
	app_pick_design(&a,app_get_snapshot(&a),{mouse_pos=mid,mouse_left_dn=true})
	_ = app_drain_commands(&a)
	testing.expect(t,s.rope_edit == 1 && len(s.controls) == 0)
	for mode in ([]Instr_Mode{.Move,.Rotate,.Scale}) {
		testing.expect(t,instr_edit_begin(&a,{mode=mode}))
		instr_edit_input(&a,{mouse_pos={60,0}})
		testing.expect(t,rope_cubic(s.edit.path[:],0) != saved && rope_cubic(rope_path(s,first),0) == saved)
		testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.Cancel_Edit}))
		testing.expect(t,s.details[0] == first && s.details[1] == second)
	}
	testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.Toggle_Rope_Edit}))
	testing.expect(t,instr_rope_input(&a,{mouse_pos=points[0],mouse_left_dn=true,mouse_left=true}))
	testing.expect(t,s.edit.mode == .None && s.rope_press.active)
	rope_drag(&a,{mouse_pos=points[0]+Vec2{24,30},mouse_left_up=true})
	instr_edit_input(&a,{mouse_pos=points[0]+Vec2{24,30},mouse_left_up=true})
	testing.expect(t,s.knots[0].p[0] != saved[0] && s.knots[0].p[1] != saved[1])
	testing.expect(t,s.knots[1].p[2] == saved[2] && s.details[1] == second && len(s.overrides) == 0)
	app_process_keyboard(&a,{key_count=1,keys={0={vk='Z',scan=44,ctrl=true}}})
	_ = app_drain_commands(&a)
	testing.expect(t,s.rope_nodes && s.rope_edit == 1 && s.controls[0] && s.knots[0].p[0] == saved[0])
	app_process_keyboard(&a,{key_count=1,keys={0={vk='Y',scan=21,ctrl=true}}})
	_ = app_drain_commands(&a)
	testing.expect(t,s.rope_nodes && s.knots[0].p[0] != saved[0])
	testing.expect(t,app_execute_command(&a,Cmd_Undo{}))
	testing.expect(t,s.details[0] == first && s.details[1] == second)
	slot,node := draw_edit_hit(rope_projection(&a,area,false),Vec2_f64((points[0]+points[1])*0.5),3)
	testing.expect(t,slot == 0 && node == 2)
	insp_begin_color(&a,.Rope_Color,1,"#CE8A42")
	ui_text_input_set(&s.note,"#102030")
	testing.expect(t,transmute(u32)instr_tile(&a,0,{},true).effects.ropes[0][2].w == 0x01102030)
	testing.expect(t,s.details[0] == first && s.details[1] == second)
	app_process_keyboard(&a,{key_count=1,keys={0={vk=VK_ESCAPE}}})
	testing.expect(t,!s.editing_color && s.details[0] == first)
	insp_begin_color(&a,.Rope_Color,1,"#102030")
	app_process_keyboard(&a,{key_count=1,keys={0={vk=VK_RETURN}}})
	_ = app_drain_commands(&a)
	testing.expect(t,transmute(u32)instr_tile(&a,0,{}).effects.ropes[0][2].w == 0x01102030)
	testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.Toggle_Rope,id=1}))
	testing.expect(t,len(instr_tile(&a,0,{}).effects.ropes) == 1 && rope_verify(s))
	testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.Toggle_Rope,id=1}))
	testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.Select_Rope,id=1}))
	app_inspector_begin_edit(&a,.Rope_Diameter,1,"3")
	app_process_keyboard(&a,{key_count=1,keys={0={vk=VK_RETURN}}})
	_ = app_drain_commands(&a)
	testing.expect(t,s.details[0].radius == 1.5 && s.details[1] == second)
	full := rope_cubic(rope_path(s,s.details[0]),0)
	app_inspector_begin_edit(&a,.Rope_Start,1,"50")
	cut := instr_tile(&a,0,{},true).effects.ropes[0]
	center := (full[0]+3*full[1]+3*full[2]+full[3])/8
	testing.expect(t,cut[0].xyz == Vec3(center) && instr_tile(&a,0,{}).effects.ropes[0][0].xyz == Vec3(full[0]))
	app_process_keyboard(&a,{key_count=1,keys={0={vk=VK_RETURN}}})
	_ = app_drain_commands(&a)
	testing.expect(t,instr_tile(&a,0,{}).effects.ropes[0] == cut)
	testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.Rope_Point,id=6,delta={50,0,0}}))
	testing.expect(t,len(instr_tile(&a,0,{}).effects.ropes) == 1 && rope_cubic(rope_path(s,s.details[0]),0) == full)
	testing.expect(t,app_execute_command(&a,Cmd_Zoom_Camera{wheel_delta=1}))
	camera := instr_work_view(&a).camera
	testing.expect(t,app_execute_command(&a,Cmd_Undo{}))
	testing.expect(t,instr_work_view(&a).camera == camera && instr_tile(&a,0,{}).effects.ropes[0] == cut)
	testing.expect(t,app_execute_command(&a,Cmd_Undo{}))
	testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.Fade,keep=true,add=true}))
	testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.Xray,keep=true,add=true}))
	styled := instr_tile(&a,0,{})
	testing.expect(t,styled.effects.rope_xray && !styled.effects.xray && styled.effects.ropes[0][3].w == 12288)
	testing.expect(t,styled.effects.ropes[1][3].w == 0 && s.details[1] == second && rope_verify(s))
	testing.expect(t,app_execute_command(&a,Cmd_Undo{}))
	testing.expect(t,instr_tile(&a,0,{}).effects.ropes[0][3].w == 8192)
	testing.expect(t,app_execute_command(&a,Cmd_Redo{}))
	testing.expect(t,instr_tile(&a,0,{}).effects.rope_xray)
	testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.Remove_Rope}))
	testing.expect(t,len(s.details) == 1 && rope_cubic(rope_path(s,s.details[0]),0) == other && rope_verify(s))
}

@(test)
integration_layout_view_reuse :: proc(t: ^testing.T) {
	a: App_State
	if !app_init(&a,true,0,nil,nil) { testing.expect(t,false); return }
	defer app_destroy(&a)
	defer free_all(context.temp_allocator)
	r := &a.renderer
	if !testing.expect(t,render_init_headless(r,640,320)) { return }
	testing.expect(t,app_execute_command(&a,Cmd_Load_Sample{"cabinet_v1"}))
	testing.expect(t,app_execute_command(&a,Cmd_Switch_Studio{.Instructions}))
	testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.New_Step}))
	testing.expect(t,app_execute_command(&a,Cmd_Select_Part{body_id=0}))
	for action in ([]Instr_Action{.Xray,.Rope,.Duplicate}) {
		testing.expect(t,app_execute_command(&a,Cmd_Instr{action=action}))
	}
	a.ui.design_rect,a.ui.has_design_rect = {0,0,320,320},true
	b := &a.instr.board
	rects := [2]Rect{{330,32,460,162},{472,32,602,162}}
	b.rect,b.bounds,b.zoom,b.visible = {320,0,640,320},rects[:],1,[]int{0,1}
	testing.expect(t,instr_edit_begin(&a,{canvas=true,mode=.Move}))
	pixels := make([]u8,640*320*3,context.temp_allocator)
	ui: UI_Draw_List
	reference: u64
	for i in 0 ..< 4 {
		if i == 2 { rects[1] = {472,92,602,222} }
		if i == 3 { instr_edit_end(&a.instr,false); r.design_valid = false }
		p := app_build_render_params(&a,nil,&ui)
		if !testing.expect(t,len(p.tiles) == 2) { return }
		if i == 2 {
			testing.expect(t,len(p.poses) == 0 && len(p.curr_body_flags) == 0)
			for tile in p.tiles { testing.expect(t,len(tile.poses) == 0 && len(tile.flags) == 0) }
		}
		render_draw_frame(r,&p)
		testing.expect(t,render_read_image(r,"","",pixels))
		if i == 0 { reference = hash_bytes_simd(pixels) }
		if i == 2 {
			testing.expect(t,reference != hash_bytes_simd(pixels))
			reference = hash_bytes_simd(pixels)
		}
		if i == 3 { testing.expect(t,len(r.layout_views) == 0 && reference == hash_bytes_simd(pixels)) }
	}
	testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.Select_Rope,id=1}))
	testing.expect(t,instr_edit_begin(&a,{mode=.Move}))
	for i in 0 ..< 2 {
		a.instr.edit.path[0].p[0].x += 18
		p := app_build_render_params(&a,nil,&ui)
		if i == 1 {
			testing.expect(t,len(p.poses) == 0 && len(p.curr_body_flags) == 0 && len(p.tiles[1].poses) == 0)
			testing.expect(t,p.effects.ropes[0][0].x == f32(a.instr.edit.path[0].p[0].x))
		}
		render_draw_frame(r,&p)
		testing.expect(t,render_read_image(r,"","",pixels))
		testing.expect(t,hash_bytes_simd(pixels) != reference)
		reference = hash_bytes_simd(pixels)
	}
	instr_edit_end(&a.instr,false)
}

@(test)
test_instruction_snap_camera :: proc(t: ^testing.T) {
	a: App_State
	if !app_init(&a,true,0,nil,nil) { testing.expect(t,false); return }
	defer app_destroy(&a)
	defer free_all(context.temp_allocator)
	s := &a.instr
	testing.expect(t,app_execute_command(&a,Cmd_Load_Sample{"cabinet_v1"}))
	testing.expect(t,app_execute_command(&a,Cmd_Switch_Studio{.Instructions}))
	testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.New_Step}))
	testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.Reflow,id=1,grid=.Four}))
	testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.Duplicate}))
	s.board.rect,s.board.zoom,s.board.pan = {0,0,900,600},2,{}
	left,right := s.views[0],s.views[1]
	origin := right.pos
	dest := left.pos+2*instr_half(left)
	testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.Start_Edit,mode=.Move,canvas=true}))
	instr_edit_key(&a,{vk='C'})
	instr_edit_input(&a,{mouse_pos=Vec2(origin*2),mouse_left_dn=true})
	testing.expect(t,a.vec_snap.stage == .Target && s.views[1] == right)
	instr_edit_input(&a,{mouse_pos=Vec2(dest*2),mouse_left_dn=true})
	testing.expect(t,s.edit.mode == .None && s.views[1].pos == dest)
	testing.expect(t,app_execute_command(&a,Cmd_Undo{}))
	testing.expect(t,s.views[1] == right)
	testing.expect(t,app_execute_command(&a,Cmd_Zoom_Camera{wheel_delta=1}))
	testing.expect(t,instr_work_view(&a).camera != right.camera && instr_tile(&a,1,{}).cam == right.camera)
	testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.Activate_Step,id=1}))
	testing.expect(t,instr_work_view(&a).camera == left.camera)
	testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.Activate_Step,id=2}))
	testing.expect(t,instr_work_view(&a).camera == right.camera)
}

@(test)
integration_instruction_pointer_frame :: proc(t: ^testing.T) {
	a: App_State
	if !app_init(&a,true,0,nil,nil) { testing.expect(t,false); return }
	defer app_destroy(&a)
	defer free_all(context.temp_allocator)
	if !testing.expect(t,render_init_headless(&a.renderer,1280,720)) { return }
	testing.expect(t,app_execute_command(&a,Cmd_Load_Sample{"cabinet_v1"}))
	testing.expect(t,app_execute_command(&a,Cmd_Switch_Studio{.Instructions}))
	for action in ([]Instr_Action{.New_Step,.Rope,.Duplicate}) {
		testing.expect(t,app_execute_command(&a,Cmd_Instr{action=action}))
	}
	frame :: proc(app: ^App_State,mouse: Vec2,ev := UI_Input{}) {
		input := ev
		input.viewport_w,input.viewport_h,input.dt,input.mouse_pos = 1280,720,0.016,mouse
		app_gui_frame(app,input)
	}
	s := &a.instr
	frame(&a,{})
	frame(&a,{})
	if !testing.expect(t,len(s.board.bounds) == 2) { return }
	p := rect_center(s.board.bounds[0])
	start := s.views[0].pos
	frame(&a,p,{mouse_left_dn=true,mouse_left=true})
	testing.expect(t,s.active == 1 && !s.selected[1])
	frame(&a,p,{mouse_left_up=true})
	testing.expect(t,s.active == 1 && len(s.selected) == 1 && s.selected[1])
	frame(&a,p,{mouse_left_dbl=true,mouse_left=true})
	frame(&a,p+Vec2{24,12},{mouse_left=true})
	testing.expect(t,a.ui.box_select.active && s.active == 1 && s.edit.mode == .None && s.views[0].pos == start)
	frame(&a,p+Vec2{24,12},{mouse_left_up=true})
	testing.expect(t,s.views[0].pos == start && len(s.selected)==0)
	frame(&a,p,{mouse_left_dn=true,mouse_left=true})
	frame(&a,p,{mouse_left_up=true})
	frame(&a,p,{mouse_left_dbl=true,mouse_left=true})
	frame(&a,p,{mouse_left_up=true})
	testing.expect(t,s.active == 0)
	frame(&a,p,{key_count=1,keys={0={vk='G',scan=34}},g_held=true})
	frame(&a,p+Vec2{24,12},{g_held=true})
	testing.expect(t,s.edit.canvas && s.edit.mode == .Move && s.views[0].pos == start)
	frame(&a,p+Vec2{24,12},{mouse_left_dn=true,mouse_left=true})
	frame(&a,p+Vec2{24,12},{mouse_left_up=true})
	testing.expect(t,s.edit.mode == .None && s.views[0].pos != start)
	area := a.ui.design_rect
	view := instr_work_view(&a)
	vp,_,_,_ := camera_view_proj(instr_viewport_camera(view,area),rect_width(area)/rect_height(area))
	points := instr_rope_project(rope_cubic(rope_path(s,s.details[0]),0),vp,area)
	mid := (points[0]+3*points[1]+3*points[2]+points[3])/8
	frame(&a,mid,{mouse_left_dn=true,mouse_left=true})
	frame(&a,mid,{mouse_left_up=true})
	testing.expect(t,s.rope_edit == 1 && !s.rope_nodes)
	tab := UI_Input{key_count=1,keys={0={vk=VK_TAB,scan=15}}}
	frame(&a,mid,tab)
	testing.expect(t,s.rope_nodes && len(s.controls) == 0)
	frame(&a,mid,{key_count=1,keys={0={vk='G',scan=34}}})
	testing.expect(t,s.edit.mode == .None)
	b0,b1 := points[0]-Vec2{12,12},points[0]+Vec2{12,12}
	frame(&a,b0,{mouse_left_dn=true,mouse_left=true})
	frame(&a,b1,{mouse_left=true})
	frame(&a,b1,{mouse_left_up=true})
	testing.expect(t,rope_anchor(s) == 0 && app_selected_part_count(&a) == 0)
	frame(&a,mid,{key_count=1,keys={0={vk='X',scan=45}}})
	testing.expect(t,len(s.details) == 2)
	frame(&a,mid,tab)
	testing.expect(t,!s.rope_nodes && len(s.controls) == 0)
	frame(&a,mid,{key_count=1,keys={0={vk='G',scan=34}},g_held=true})
	frame(&a,mid+Vec2{30,0},{g_held=true})
	testing.expect(t,s.edit.rope && s.knots[0] != s.edit.path[0])
	frame(&a,mid+Vec2{30,0},{mouse_left_dn=true,mouse_left=true})
	testing.expect(t,s.edit.mode == .None && s.knots[0] != s.knots[2])
	frame(&a,mid,{mouse_left_up=true})
	frame(&a,mid,{mouse_wheel=1})
	testing.expect(t,s.views[0].camera == view.camera && instr_work_view(&a).camera != view.camera)
	for _ in 0 ..< 2 { frame(&a,mid,{key_count=1,keys={0={vk='C',scan=46}}}) }
	testing.expect(t,s.views[0].camera != view.camera && s.views[1].camera == view.camera)

	// Move the new rope through several retained frames. Only the active
	// step receives a copy, and the hidden first row keeps its ordinal.
	frame(&a,mid,{key_count=1,keys={0={vk='D',scan=32,shift=true}}})
	frame(&a,mid+Vec2{0,20})
	frame(&a,mid+Vec2{0,40})
	if !testing.expect(t,s.edit.rope && len(s.details) == 2) { return }
	frame(&a,mid+Vec2{0,40},{mouse_left_dn=true,mouse_left=true})
	frame(&a,mid+Vec2{0,40},{mouse_left_up=true})
	if !testing.expect(t,len(s.details) == 3 && s.rope_edit == 3 && len(s.rope_ids) == 1) { return }
	testing.expect(t,len(instr_tile(&a,1,{}).effects.ropes) == 1)
	testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.Toggle_Rope,id=1}))
	app_clear_part_selection(&a)
	vp,_,_,_ = camera_view_proj(instr_viewport_camera(instr_work_view(&a),area),rect_width(area)/rect_height(area))
	points = instr_rope_project(rope_cubic(rope_path(s,s.details[2]),0),vp,area)
	mid = (points[0]+3*points[1]+3*points[2]+points[3])/8
	frame(&a,mid,{mouse_left_dn=true,mouse_left=true})
	frame(&a,mid,{mouse_left_up=true})
	testing.expect(t,s.rope_edit == 3 && len(s.rope_ids) == 1)
}

test_cabinet_step :: proc(s: ^Scenario) {
	step(s,Cmd_Load_Sample{"cabinet_v1"})
	step(s,Cmd_Switch_Studio{.Instructions})
	cli(s,"instr New_Step")
}

test_close_up :: proc(s: ^Scenario,x,y: f64) {
	cli(s,"instr Insert_After")
	cli(s,"instr Property Numbered off")
	cli(s,"instr Property Scale 33.33333333333333")
	cli(s,fmt.tprintf("instr Property Position_X %.9f",x))
	cli(s,fmt.tprintf("instr Property Position_Y %.9f",y))
	cli(s,"instr Property Border_Width 0.45")
}

@(test)
integration_step_numbering :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/step-numbering") { return }
	defer free_all(context.temp_allocator)
	defer app_destroy(&s.app)
	a,d := &s.app,&s.app.instr
	test_cabinet_step(&s)
	cli(&s,"instr Insert_After")
	cli(&s,"instr Property Frame_Shape Rounded")
	cli(&s,"instr Property Badge Text")
	cli(&s,"instr Property Badge_Text 42")
	cli(&s,"instr Insert_After")
	cli(&s,"instr Property Frame_Shape Circle")
	cli(&s,"instr Property Numbered off step-1 step-2")
	instr_resolve_usage(a)
	if !testing.expect(t,len(d.views)==3 && len(d.usage.first)>0) { return }
	testing.expect(t,instr_number(d,0)=={} && instr_number(d,1)=={} && instr_number(d,2).step==1 && d.usage.first[0]==3)
	cli(&s,"instr Same_Type canvas")
	summary := property_summary(a,instr_marks(d))
	testing.expect(t,len(d.selected)==3 && summary.rows[.Numbered].mixed && summary.rows[.Frame_Shape].mixed)
	testing.expect(t,summary.rows[.Corner_Radius].count==1 && summary.rows[.Badge_Text].count==1)
	cursor := a.undo_cursor
	cli(&s,"instr Property Numbered on")
	instr_resolve_usage(a)
	testing.expect(t,a.undo_cursor==cursor+1 && instr_number(d,2).step==3 && d.usage.first[0]==1)
	step(&s,Cmd_Undo{})
	instr_resolve_usage(a)
	testing.expect(t,instr_number(d,2).step==1 && d.usage.first[0]==3)
	step(&s,Cmd_Redo{})
	testing.expect(t,instr_number(d,2).step==3 && len(d.labels)==0)
	sp := &a.vector_space.str_pool
	testing.expect(t,art_label(art_style(sp,step_paint(a,d.views[1])),true,sp)=="42")
}

@(test)
integration_step_frames :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/detail") { return }
	defer free_all(context.temp_allocator)
	defer app_destroy(&s.app)
	a := &s.app
	doc := &a.instr
	test_cabinet_step(&s)
	parent := doc.views[0]
	test_close_up(&s,220,36)
	if !testing.expect(t,len(doc.views) == 2 && len(doc.objects) == 1) { return }
	cli(&s,"instr Property Frame_Shape Rounded")
	cli(&s,"instr Property Corner_Radius 6")
	cli(&s,"instr Property Shadow on")
	cli(&s,"instr Property Border_Width 1.2")
	cli(&s,"instr Zoom 3")
	cli(&s,"instr Commit_Camera")
	test_close_up(&s,298,36)
	cli(&s,"instr Property Border_Width 0")
	cli(&s,"instr Property Shadow on")
	test_close_up(&s,260,115)
	cli(&s,"instr Property Frame_Shape Circle")
	cli(&s,"instr Property Shadow on")
	cli(&s,"instr Activate_Step 1")
	cli(&s,"instr Select 4")
	testing.expect(t,doc.active == 0)
	cli(&s,"instr Activate_Step 4")
	before := doc.views[3]
	cli(&s,"instr Orbit 0.4 0.15 0")
	testing.expect(t,instr_work_view(a).camera != before.camera && doc.views[3] == before)
	cli(&s,"instr Restore_Camera")
	testing.expect(t,instr_work_view(a).camera == before.camera)
	cli(&s,"instr Zoom 5")
	cli(&s,"instr Pan 0.1 0.08")
	preview := instr_work_view(a).camera
	for _ in 0..<2 { testing.expect(t,instr_key(a,{vk='C'},nil,{})) }
	_ = app_drain_commands(a)
	testing.expect(t,doc.views[3].camera == preview && doc.views[0] == parent)
	step(&s,Cmd_Undo{})
	testing.expect(t,doc.views[3] == before)
	step(&s,Cmd_Redo{})
	cli(&s,"instr Select 4")
	doc.property = {key=.Border_Width,stamp=property_stamp(a)}
	app_inspector_begin_edit(a,.Entity_Property,u32(Property_Key.Border_Width),"0.45")
	ui_text_input_set(&a.inspector_edit.input,"1.6")
	testing.expect(t,property_proposal(a).frames[4].style.width == f64(f32(1.6)))
	testing.expect(t,instr_inset(step_paint(a,doc.views[3])).width == 0.45)
	app_process_keyboard(a,{key_count=1,keys={0={vk=VK_RETURN}}})
	_ = app_drain_commands(a)
	testing.expect(t,instr_inset(step_paint(a,doc.views[3])).width == 1.6)
	cli(&s,"instr Transform canvas Scale 0 1.5")
	testing.expect(t,abs(instr_half(doc.views[3]).x-45) < 1e-5 && doc.views[0] == parent)
	step(&s,Cmd_Undo{})
	doc.board.rect = {880,40,1600,680}
	cli(&s,"instr Fit")
	cli(&s,"instr Clear_Selection")
	testing.expect(t,doc.active == 3)
	cli(&s,"instr Activate_Step 1")
	r := instr_position(&doc.board,doc.views[3].pos,{60,60})
	testing.expect(t,!instr_pick_canvas(a,{mouse_pos={r.x0+2,r.y0+2}}))
	testing.expect(t,instr_pick_canvas(a,{mouse_pos=rect_center(r)}))
	_ = app_drain_commands(a)
	testing.expect(t,doc.active == 0)
	testing.expect(t,instr_pick_canvas(a,{mouse_pos=rect_center(r),mouse_left_dbl=true}))
	_ = app_drain_commands(a)
	testing.expect(t,doc.active == 3)
	step(&s,Cmd_Render_PNG{"editor.png",1600,960,""})
	rounded,ok1 := a.k3.ink_slots[{2,2,0}]
	circle,ok2 := a.k3.ink_slots[{4,2,0}]
	testing.expect(t,ok1 && ok2 && rounded.span.first!=circle.span.first && rounded.hash!=circle.hash)
	step(&s,Cmd_Save_Project{path="detail.plyp"})
	step(&s,Cmd_New_Project{})
	step(&s,Cmd_Load_Project{path="detail.plyp"})
	if !testing.expect(t,len(doc.views) == 4 && len(doc.objects) == 1) { return }
	x := doc.views[3]
	testing.expect(t,x.camera == preview && x.shape == .Circle && x.shadow && instr_inset(step_paint(a,x)).width == 1.6)
	testing.expect(t,instr_inset(step_paint(a,doc.views[2])).width == 0 && step_crop(a,doc.views[1]).radius == 6)
	cli(&s,"instr_png detail.png 150 1 strict")
	cli(&s,"instr_pdf detail.pdf 150 all strict")
	bytes,err := os.read_entire_file(".build/out/detail/detail.png",context.temp_allocator)
	if !testing.expect(t,err == nil) { return }
	w,h,channels: c.int
	image := stbi.load_from_memory(raw_data(bytes),c.int(len(bytes)),&w,&h,&channels,4)
	if !testing.expect(t,image != nil) { return }
	defer stbi.image_free(image)
	// Sample in page millimeters so a misplaced or empty tile fails as well.
	for point,i in ([5]Vec2_f64{{300,38},{261,116},{290,115.8},{290,175.8},{290,145}}) {
		q := point*(150.0/25.4)
		k := 4*(int(q.y)*int(w)+int(q.x))
		if !testing.expect(t,k+3 < int(w*h)*4) { return }
		switch i {
		case 0: testing.expect(t,image[k+3] == 255 && image[k] == 255) // Square corner
		case 1: testing.expect(t,image[k+3] == 0) // Outside circle
		case 2: testing.expect(t,image[k+3] == 255 && image[k] == 78 && image[k+1] == 101 && image[k+2] == 116)
		case 3: testing.expect(t,image[k+3] > 0 && image[k+3] < 128) // Shadow
		case 4: testing.expect(t,image[k+3] == 255 && image[k] < 250) // Model
		}
	}
}

@(test)
instruction_reverse_grid :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/reverse_grid") { return }
	defer free_all(context.temp_allocator)
	defer app_destroy(&s.app)
	step(&s,Cmd_Load_Sample{"cabinet_v1"})
	step(&s,Cmd_Switch_Studio{.Instructions})
	doc := &s.app.instr
	positions: [6]Vec2_f64
	for i in 0 ..< 7 {
		cli(&s,"instr New_Step")
		if !testing.expect(t,len(doc.views) == i+1) { return }
		page := instr_page(doc,1)
		if !testing.expect(t,page != nil && page.grid == .Six) { return }
		v := doc.views[0]
		center := v.pos+instr_half(v)-page.pos
		testing.expect(t,v.page == 1 && doc.pages == (i == 6 ? 2 : 1))
		testing.expect(t,int(center.x*3/400) == 2-i%3 && int(center.y/100) == 1-(i/3)%2)
		for j in 0 ..< i {
			old := doc.views[i-j]
			testing.expect(t,old.pos == positions[j]+instr_page(doc,old.page).pos)
		}
		if i < 6 { positions[i] = v.pos }
	}
	step(&s,Cmd_Undo{})
	testing.expect(t,doc.pages == 1 && len(doc.views) == 6 && doc.views[0].pos == positions[5])
}

@(test)
integration_reverse_manual :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/reverse") { return }
	defer scenario_end(&s,".build/state_reverse.json",7,3,23)
	a := &s.app
	doc := &a.instr
	step(&s,Cmd_Load_Sample{"cabinet_v1"})
	step(&s,Cmd_Select_Part{0,false})
	step(&s,Cmd_Select_Part{2,true})
	step(&s,Cmd_Send_Flat{skip_non_flat=false})
	step(&s,Cmd_Select_Flat{3,false})
	step(&s,Cmd_Translate_Selected_Flats{delta_mm={-310.8,12}})
	step(&s,Cmd_Select_Flat{4,false})
	step(&s,Cmd_Translate_Selected_Flats{delta_mm={-320.8,12}})
	step(&s,Cmd_Select_Part{1,false})
	step(&s,Cmd_Send_Flat{skip_non_flat=false})
	step(&s,Cmd_Add_Sheet{size_mm={304.8,304.8},pos_mm={600,0},has_pos=true})
	step(&s,Cmd_Select_Flat{5,false})
	at := a.vector_space.items[vector_space_find_by_id(&a.vector_space,5)].pos_mm
	step(&s,Cmd_Translate_Selected_Flats{delta_mm=Vec2_f64{612,12}-at})
	step(&s,Cmd_Switch_Studio{.Instructions})
	cli(&s,"instr Deselect")
	cli(&s,"instr Frame")
	cli(&s,"instr New_Step")
	cli(&s,"instr Reflow 1 Pair")
	cli(&s,"instr New_Step")
	step(&s,Cmd_Select_Part{2,false})
	cli(&s,"instr Hide")
	if !testing.expect(t,len(doc.views) == 2) { return }
	testing.expect(t,doc.views[0].id == 2 && doc.views[0].pos.x < doc.views[1].pos.x)
	// Step 2 is printed first. Leave only the second sheet visible there.
	part := vector_space_find_by_id(&a.vector_space,5)
	host := a.vector_space.items[part].host_sheet_id
	sheet := vector_space_find_by_id(&a.vector_space,host)
	testing.expect(t,a.vector_space.items[sheet].computed_id == "B")
	step(&s,Cmd_Select_Part{0,false})
	cli(&s,"instr Hide")
	testing.expect(t,a.vector_space.items[sheet].computed_id == "A" && a.vector_space.items[part].computed_id[0] == 'A')
	cli(&s,"instr Select 1")
	cli(&s,"instr Insert 2")
	testing.expect(t,a.vector_space.items[sheet].computed_id == "B")
	step(&s,Cmd_Undo{})
	testing.expect(t,a.vector_space.items[sheet].computed_id == "A")
	step(&s,Cmd_Undo{})
	testing.expect(t,a.vector_space.items[sheet].computed_id == "B" && a.vector_space.items[part].computed_id[0] == 'B')
	cli(&s,"instr Select 2")
	step(&s,Cmd_Select_Part{2,false})
	before := doc.views[1]
	cli(&s,"instr New_Step")
	testing.expect(t,doc.pages == 2 && doc.views[2].page == 2 && doc.views[2].pos == before.pos+Vec2_f64{0,205})
	step(&s,Cmd_Undo{})
	testing.expect(t,doc.pages == 1 && doc.views[1] == before)
	step(&s,Cmd_Redo{})
	cli(&s,"instr Activate_Step 3")
	step(&s,Cmd_Select_Part{1,false})
	cli(&s,"instr Hide")
	cli(&s,"instr New_Step")
	if !testing.expect(t,len(doc.views) == 4 && doc.pages == 2) { return }
	for v,i in doc.views {
		testing.expect(t,v.id == u32(4-i) && instr_number(doc,i).step == i+1 && v.page == u32(1+i/2))
	}
	instr_resolve_maps(a)
	u := &doc.usage
	testing.expect(t,u.first[0] == 4 && u.first[1] == 2 && u.first[2] == 1)
	testing.expect(t,u.pages[1].needed[doc.keys[0]] && !u.pages[1].needed[doc.keys[2]])
	if !testing.expect(t,len(u.pages[2].sheets) == 2 && len(u.pages[1].sheets) == 1) { return }
	testing.expect(t,u.pages[2].sheets[0].rank == 1 && u.pages[2].sheets[1].rank == 0)
	m := instr_page_map(a,instr_page(doc,2)^)
	testing.expect(t,len(m.labels) == 2 && len(m.fills) > 0)
	if len(m.labels) == 2 {
		b,a := m.labels[0],m.labels[1]
		testing.expect(t,b.rank == 1 && a.rank == 0 && b.at.x == a.at.x)
		testing.expect(t,a.at.y-b.at.y > b.size.y && a.at.y+a.size.y < 100)
	}
	// Changing the manual's scale moves the second row with the first,
	// without moving a step or regenerating the source contours.
	old_lines := raw_data(m.lines)
	old_view := doc.views[0]
	cli(&s,"instr Map_Size 75")
	for page in 1 ..= 2 {
		for sh in u.pages[page].sheets {
			frame := instr_map_frame(doc,sh)
			testing.expect(t,frame.scale == 0.75 && frame.pos == sh.corner*0.75+{1,1})
		}
	}
	testing.expect(t,doc.views[0] == old_view && raw_data(instr_page_map(a,instr_page(doc,2)^).lines) == old_lines)
	step(&s,Cmd_Undo{})
	instr_resolve_maps(a)
	testing.expect(t,doc.map_percent == 100)
	testing.expect(t,u.pages[2].needed[doc.keys[2]] && !u.pages[2].needed[doc.keys[0]])
	testing.expect(t,instr_tile(a,3,{}).flags[0] & 8192 == 0 && instr_tile(a,3,{}).flags[2] & 8192 == 0)
	testing.expect(t,instr_tile(a,1,{}).flags[0] & 8192 == 0)
	cli(&s,"instr Activate_Step 2")
	step(&s,Cmd_Select_Part{0,false})
	cli(&s,"instr Hide")
	testing.expect(t,u.first[0] == 4)
	cli(&s,"instr Show")
	cli(&s,"instr Activate_Step 4")
	cli(&s,"instr Hide")
	testing.expect(t,u.first[0] == 3)
	cli(&s,"instr Ghost")
	testing.expect(t,u.first[0] == 4)
	cli(&s,"instr Show")
	cli(&s,"instr Activate_Step 1")
	step(&s,Cmd_Select_Part{2,false})
	cli(&s,"instr Transform 3d Move 3 50")
	cli(&s,"instr Deselect")
	cli(&s,"instr Frame")
	cli(&s,"instr Commit_Camera")
	step(&s,Cmd_Select_Part{2,false})
	cli(&s,"instr Ghost_Installed")
	cli(&s,"instr Select 1")
	cli(&s,"instr Transform canvas Scale 0 0.58")
	cli(&s,"instr Move -40 0")
	test_close_up(&s,330,132)
	cli(&s,"instr Zoom 3")
	test_close_up(&s,330,65)
	cli(&s,"instr Select 1")
	cli(&s,"instr Cross 316 64")
	cli(&s,"instr Activate_Step 4")
	step(&s,Cmd_Select_Part{0,false})
	cli(&s,"instr Transform 3d Rotate 3 25")
	cli(&s,"instr Activate_Step 1")
	cli(&s,"instr Rope")
	step(&s,Cmd_Select_Part{0,false})
	cli(&s,"instr Xray")
	cli(&s,"instr Edit_Rope")
	cli(&s,"instr Rope_Point 0 70 45 -25")
	cli(&s,"instr Rope_Point 1 70 45 -16")
	cli(&s,"instr Rope_Point 2 70 45 -8")
	cli(&s,"instr Rope_Point 3 70 45 0")
	cli(&s,"instr Rope_Point 4 2 0 0")
	cli(&s,"instr Knot 3")
	cli(&s,"instr Extrude 70 45 18")
	cli(&s,"instr Extrude 95 45 92")
	cli(&s,"instr Extrude 197 52.5 92")
	cli(&s,"instr Extrude 225 52.5 46")
	cli(&s,"instr Extrude 225 52.5 28")
	cli(&s,"instr Extrude 225 52.5 0")
	for id in ([]int{4,8,16,20}) {
		cli(&s,fmt.tprintf("instr Knot %d",id))
		cli(&s,"instr Handle_Type 3")
	}
	cli(&s,"instr Toggle_Rope_Edit")
	cli(&s,"instr Fit")
	cli(&s,"instr_pdf manual.pdf 150 all strict")
	cli(&s,"instr_pdf manual-300.pdf 300 all strict")
	cli(&s,"instr_pdf subset.pdf 150 2 strict")
	cli(&s,"instr_png page2.png 150 2 strict")
	// At 150 DPI the previously used part's 0.11 mm outline is subpixel.
	// Each column through its top edge should still have a neutral stroke.
	png,err := os.read_entire_file(".build/out/reverse/page2.png",context.temp_allocator)
	if !testing.expect(t,err == nil) { return }
	w,h,channels: c.int
	img := stbi.load_from_memory(raw_data(png),c.int(len(png)),&w,&h,&channels,4)
	if !testing.expect(t,img != nil && w > 140 && h > 300) { return }
	defer stbi.image_free(img)
	for x in 36 ..< 137 {
		found := false
		for y in 273 ..= 277 {
			at := 4*(y*int(w)+x)
			if img[at+3] == 255 && img[at] > 160 && img[at+2] < 235 { found = true }
		}
		if !testing.expect(t,found) { break }
	}
	cli(&s,"instr_png page1.png 300 1 strict")
	cli(&s,"instr_png page2-300.png 300 2 strict")
	step(&s,Cmd_Render_PNG{"canvas.png",1280,720,""})
	step(&s,Cmd_Save_Project{path="manual.plyp"})
	cli(&s,"instr Select 4")
	b := &doc.board
	from := rect_center(instr_position(b,doc.views[0].pos,instr_size(doc.views[0])))
	to := instr_position(b,doc.views[2].pos,instr_size(doc.views[2]))
	pointer := Vec2{to.x1,rect_center(to).y}
	step(&s,Cmd_Instr{action=.Start_Edit,canvas=true,mode=.Move,delta={from.x,from.y,0}})
	for name,i in ([]string{"move","insert","release","confirm","undo"}) {
		if i == 4 { step(&s,Cmd_Undo{}) }
		else { instr_edit_input(a,{mouse_pos=pointer,d_held=i==1 || i==3,mouse_left_dn=i==3}) }
		if i < 3 { testing.expect(t,doc.edit.insert == (i == 1) && doc.views[0].id == 4) }
		else { testing.expect(t,doc.views[i == 3 ? 2 : 0].id == 4) }
		step(&s,Cmd_Render_PNG{fmt.tprintf("order-%s.png",name),1280,720,""})
	}
	step(&s,Cmd_New_Project{})
	step(&s,Cmd_Load_Project{path="manual.plyp"})
	if !testing.expect(t,len(doc.views) == 6 && len(doc.objects) == 3 && !doc.manual_maps) { return }
	tile := instr_tile(a,3,{})
	testing.expect(t,tile.effects.motion && tile.effects.xray && tile.poses[2].sy.w == 1 && len(tile.effects.ropes) == 7)
	// Later effects on the original do not leak into either saved close-up.
	close_up := instr_tile(a,4,{},false)
	testing.expect(t,!close_up.effects.xray && len(close_up.effects.ropes)==0 && close_up.poses[2]==tile.poses[2])
	cli(&s,"instr Select 1")
	cli(&s,"instr Delete")
	testing.expect(t,len(doc.views) == 5 && len(doc.objects) == 3 && doc.views[3].unnumbered)
	step(&s,Cmd_Undo{})
	cli(&s,"instr Select 1")
	cli(&s,"instr Insert 4")
	instr_resolve_maps(a)
	testing.expect(t,u.first[2] == 1 && doc.views[0].id == 1 && u.first[0] == 1)
	step(&s,Cmd_Undo{})
	instr_resolve_maps(a)
	testing.expect(t,doc.views[0].id == 4 && u.first[0] == 4)
	cli(&s,"instr Select 4")
	cli(&s,"instr Move 0 205")
	instr_resolve_maps(a)
	testing.expect(t,u.first[0] == 4 && len(u.pages[1].sheets) == 0 && u.pages[2].needed[doc.keys[0]])
	step(&s,Cmd_Undo{})
	cli(&s,"instr Layout_Lock 1 on")
	cli(&s,"instr New_Step")
	testing.expect(t,doc.pages == 3 && doc.views[0].page == 1 && instr_page(doc,2).layout_locked)
	step(&s,Cmd_Undo{})
	step(&s,Cmd_Undo{})
	step(&s,Cmd_Switch_Studio{.Arrange})
	step(&s,Cmd_Select_Flat{3,false})
	step(&s,Cmd_Duplicate_Selected_Flats{})
	step(&s,Cmd_Switch_Studio{.Instructions})
	testing.expect(t,instr_preflight(a) == .Warnings && u.missing == 1 && !u.pages[1].needed[doc.keys[0]])
	step(&s,Cmd_Switch_Studio{.Arrange})
	step(&s,Cmd_Undo{})
	step(&s,Cmd_Switch_Studio{.Instructions})
	testing.expect(t,instr_preflight(a) == .Clean && u.missing == 0)
	cli(&s,"instr Activate_Step 4")
	step(&s,Cmd_Select_Part{0,false})
	cli(&s,"instr Used")
	cli(&s,"instr Preview_Maps")
	testing.expect(t,doc.manual_maps)
	cli(&s,"instr Automatic_Maps")
	testing.expect(t,!doc.manual_maps)
	step(&s,Cmd_Undo{})
	testing.expect(t,doc.manual_maps)
}

@(test)
integration_instruction_usage_sizes :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	a: App_State
	if !app_init(&a,true,1) { testing.expect(t,false); return }
	defer app_destroy(&a)
	s := &a.instr
	append(&s.views,Instr_View{id=2},Instr_View{id=1})
	for n in ([]int{1,10000,200000}) {
		resize(&s.keys,n)
		resize(&s.usage.first,n)
		for &key,i in s.keys {
			key = u64(i+1)
			s.usage.first[i] = 0
			if i%2 == 1 && !( [2]u64{key,2} in s.override_index) {
				instr_append_override(s,{key=key,view=2,visibility=BODY_FLAG_HIDDEN})
			}
		}
		start := timer_start()
		for i in 0 ..< n { instr_update_use(s,i) }
		full := timer_elapsed_ms(start)
		start = timer_start()
		for _ in 0 ..< 1000 { instr_update_use(s,n-1) }
		fmt.printf("First use %d occurrences: %.3f ms full, %.1f ns single update, %d owner bytes\n",n,full,timer_elapsed_ms(start)*1000,n*size_of(u32))
		for id,i in s.usage.first { testing.expect(t,id == (i%2 == 0 ? 2 : 1)) }
	}
}

@(test)
integration_ao_scale :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	a: App_State
	if !testing.expect(t,app_init(&a,true,0)) { return }
	defer app_destroy(&a)
	r := &a.renderer
	if !testing.expect(t,render_init_headless(r,900,600)) { return }
	off := make([]u8,900*600*4,context.temp_allocator)
	on := make([]u8,len(off),context.temp_allocator)
	// Fit the same assembly at three physical sizes. Contact shading should
	// cover a comparable area even at cabinet scale.
	reference := 0
	for scale in ([]f64{0.2,1,3}) {
		b: BRP0_Builder
		brep_builder_init(&b,context.temp_allocator)
		brep_append_plate_body(&b,"Base",{},400*scale,220*scale,12*scale,0,{},6*scale)
		brep_append_plate_body(&b,"Rail",Vec3_f64{60,70,12}*scale,280*scale,80*scale,18*scale,16*scale,{},6*scale)
		if !testing.expect(t,app_execute_command(&a,Cmd_Ingest_Buffer{brep_builder_serialize(&b,context.temp_allocator),"assembly"})) { return }
		p := Render_Scene_Params{curr_snap=app_get_snapshot(&a),design_rect={0,0,900,600},has_design_rect=true,draw_curr_3d=true,selected_face=max(u32),hovered_face=max(u32)}
		view_prepare(&a,&p)
		p.cam = camera_default()
		p.cam.yaw,p.cam.pitch = -1.12,0.78
		camera_fit_bbox(&p.cam,p.curr_snap.fit_bounds,p.design_rect)
		p.disable_stock = false
		p.disable_ao = true
		render_draw_frame(r,&p)
		if !testing.expect(t,render_read_image(r,"","",off)) { return }
		p.disable_ao = false
		render_draw_frame(r,&p)
		if !testing.expect(t,render_read_image(r,"","",on)) { return }
		dark := 0
		for i := 0; i<len(on); i+=4 {
			if int(off[i])-int(on[i]) >= 8 { dark += 1 }
		}
		if reference == 0 { reference = dark }
		testing.expect(t,dark > 1000 && abs(dark-reference) < reference/5,
		               fmt.tprintf("%.0f mm assembly shaded %d pixels, reference %d",400*scale,dark,reference))
	}
}

@(test)
integration_contact_illustration :: proc(t: ^testing.T) {
	a: App_State
	if !testing.expect(t,app_init(&a,true,0,nil,nil,".build/out",context.allocator)) { return }
	defer app_destroy(&a)
	defer free_all(context.temp_allocator)
	r := &a.renderer
	if !testing.expect(t,render_init_headless(r,900,600)) { return }
	if !testing.expect(t,app_execute_command(&a,Cmd_Load_Sample{"tab_contact"})) { return }
	testing.expect(t,app_execute_command(&a,Cmd_Switch_Studio{.Instructions}))
	testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.New_Step}))
	testing.expect(t,app_execute_command(&a,Cmd_Select_Part{body_id=0}))
	testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.Detect_Joints}))
	s := &a.instr
	if !testing.expect(t,len(s.joints.items) == 1) { return }
	j := s.joints.items[0]
	testing.expect(t,j.status == .confirmed && j.engagement == 3 && j.count == 4)
	snap := app_get_snapshot(&a)
	for face in snap.model.faces { testing.expect(t,face.mesh_index_count > 0) }
	draw :: proc(a: ^App_State,t: ^testing.T,cam: Orbit_Camera,name: string,off := false,offset := 0) -> []u8 {
		p := Render_Scene_Params{curr_snap=app_get_snapshot(a),design_rect={0,0,900,600},has_design_rect=true,draw_curr_3d=true,disable_ao=off,print_background=.Transparent}
		view_prepare(a,&p,0,false)
		p.cam = cam
		shift := f32(offset)
		p.design_rect = {-shift,-shift,900-shift,600-shift}
		render_draw_frame(&a.renderer,&p)
		data := make([]u8,900*600*4,context.temp_allocator)
		testing.expect(t,render_read_image(&a.renderer,"","",data))
		testing.expect(t,render_read_image(&a.renderer,fmt.tprintf(".build/out/%s.png",name),"",nil))
		return data
	}
	cam := Orbit_Camera{distance=34/0.42,has_basis=true,basis_right={1,0,0},basis_up={0,0,1},basis_fwd={0,1,0}}
	oblique := cam
	camera_free_orbit(&oblique,0.45,-0.65,0)
	off := draw(&a,t,oblique,"joint-off",true)
	on := draw(&a,t,oblique,"joint-on")
	changed := 0
	for i in 0 ..< 900*600 {
		if off[4*i] > on[4*i] { changed += 1 }
		if !testing.expect(t,off[4*i+3] == on[4*i+3]) { return }
	}
	testing.expect(t,changed > 100)
	// Center of the tilted vertical face, outside the contact footprint.
	flat := 0
	for y in 326 ..< 342 {
		for x in 310 ..< 350 {
			i := 4*(y*900+x)
			if off[i+3] != 255 || abs(int(off[i])-int(on[i])) > 1 { flat += 1 }
		}
	}
	testing.expect(t,flat==0,fmt.tprintf("Unexpected flat-face AO on %d pixels",flat))
	// A negative viewport origin reproduces a publication chunk. Compare the
	// same full-image pixels, excluding one AO footprint at the clipped edge.
	shifted := draw(&a,t,oblique,"joint-shift",false,97)
	diff,peak := 0,0
	for y in 150 ..< 540 {
		for x in 150 ..< 840 {
			i := 4*(y*900+x)
			d := abs(int(on[i])-int(shifted[i-4*97*901]))
			if d > 1 { diff += 1 }
			peak = max(d,peak)
		}
	}
	testing.expect(t,diff < 150,fmt.tprintf("Shifted AO %d pixels, peak %d",diff,peak))
	for zoom in ([]f32{0.5,2}) {
		cam_zoom := oblique
		cam_zoom.distance /= zoom
		_ = draw(&a,t,cam_zoom,zoom > 1 ? "joint-double" : "joint-half")
	}
	for lift in ([]int{1,6}) {
		testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.Transform,mode=.Move,axis=3,delta={-f32(lift),0,0}}))
		_ = draw(&a,t,oblique,fmt.tprintf("joint-lift-%d",lift))
		testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.Reset_Pose}))
	}
	testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.Contacts}))
	testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.Transform,mode=.Move,axis=3,delta={-18,0,0}}))
	testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.Transform,mode=.Rotate,axis=3,delta={12,0,0}}))
	_ = draw(&a,t,oblique,"joint-exploded")
	testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.Deselect}))
	testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.Frame}))
	testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.Commit_Camera}))
	testing.expect(t,app_execute_command(&a,Cmd_Save_Project{path="contact.plyp"}))
	testing.expect(t,app_execute_command(&a,Cmd_Instr_PDF{path="contact-600.pdf",dpi=600}))
	testing.expect(t,app_execute_command(&a,Cmd_Instr_PNG{path="contact-600.png",page=1,dpi=600}))
	testing.expect(t,app_execute_command(&a,Cmd_Select_Part{body_id=0}))
	cam.target.z = -15
	if !testing.expect(t,len(s.details)>0 && s.details[0].color!=0) { return }
	ink := s.details[0].color
	for mode in ([]Instr_Action{.Contacts,.Features,.Clear_Contacts}) {
		if mode != .Contacts { testing.expect(t,app_execute_command(&a,Cmd_Instr{action=mode})) }
		data := draw(&a,t,cam,fmt.tprintf("joint-%v",mode))
		for z in 0 ..< 10 {
			x := (int(300-(f64(z)+0.5-3)*600/68)*900+450)*4
			marked := true
			for channel in 0..<3 {
				expected := int(ink>>u32(16-8*channel)&255)
				if abs(int(data[x+channel])-expected)>30 { marked = false }
			}
			testing.expect(t,marked == (mode == .Features || mode == .Contacts && z < 3),fmt.tprintf("%v %d %v",mode,z,data[x:x+4]))
		}
	}
}

@(test)
integration_spline_edit :: proc(t: ^testing.T) {
	test: Scenario
	if !scenario_begin(&test,t,".build/out/spline_edit") { return }
	a := &test.app
	defer free_all(context.temp_allocator)
	defer app_destroy(a)
	frame :: proc(app: ^App_State,p: Vec2,ev := UI_Input{}) {
		input := ev
		input.viewport_w,input.viewport_h,input.dt,input.mouse_pos = 1440,860,0.016,p
		app_gui_frame(app,input)
	}
	key :: proc(app: ^App_State,p: Vec2,k: u32,ctrl := false,shift := false) {
		frame(app,p,{ctrl=ctrl,shift=shift,key_count=1,keys={0={vk=k,ctrl=ctrl,shift=shift}}})
	}
	save :: proc(a: ^App_State,t: ^testing.T,name: string) {
		testing.expect(t,render_save_png(&a.renderer,app_resolve_out_path(a,name),""))
	}
	step(&test,Cmd_Load_Sample{"cabinet_v1"})
	step(&test,Cmd_Switch_Studio{.Instructions})
	step(&test,Cmd_Instr{action=.New_Step})
	step(&test,Cmd_Instr{action=.New_Step})
	step(&test,Cmd_Instr{action=.Rope})
	step(&test,Cmd_Render_PNG{"edit.png",1440,860,""})
	s := &a.instr
	area := a.ui.design_rect
	p := rect_center(area)
	board := rect_center(s.board.rect)
	view := s.active
	vs := rope_projection(a,area,false)
	first,last := Vec2(vs.art_nodes[0].position),Vec2(vs.art_nodes[1].position)
	for i in 1 ..= 5 {
		key(a,p,u32('0'+i))
		testing.expect(t,a.draw.mode == i && s.active == view && rope_editing(a))
		key(a,p,'A',true)
		testing.expect(t,len(s.controls) == 2 && app_selected_part_count(a) == 0)
		if i == 3 { testing.expect(t,s.controls[1] && s.controls[5]) }
		else { testing.expect(t,s.controls[0] && s.controls[3]) }
		if i >= 4 { testing.expect(t,s.segments[0]) }
	}
	key(a,p,'2',shift=true)
	testing.expect(t,rope_editing(a) && s.active == view)
	key(a,p,'2')
	frame(a,first,{mouse_left_dn=true,mouse_left=true,ctrl=true})
	frame(a,first,{mouse_left_up=true,ctrl=true})
	testing.expect(t,!s.controls[0] && s.controls[3])
	frame(a,first,{mouse_left_dn=true,mouse_left=true,ctrl=true})
	frame(a,first,{mouse_left_up=true,ctrl=true})
	testing.expect(t,!s.controls[0] && s.controls[3])
	frame(a,first,{mouse_left_dn=true,mouse_left=true,shift=true})
	frame(a,first,{mouse_left_up=true,shift=true})
	testing.expect(t,s.controls[0] && s.controls[3])
	key(a,p,VK_ESCAPE)
	testing.expect(t,rope_editing(a) && len(s.controls) == 0)
	key(a,p,'G',shift=true)
	key(a,p,'V')
	testing.expect(t,!a.auto_select_pending && a.draw.mode == 2 && len(s.controls) == 2)
	before := s.knots[0]
	frame(a,first,{mouse_left_dn=true,mouse_left=true})
	frame(a,first+Vec2{2,2},{mouse_left=true})
	frame(a,first+Vec2{2,2},{mouse_left_up=true})
	testing.expect(t,s.knots[0] == before && !s.rope_press.active && s.edit.mode == .None)
	for k in ([]u32{'G','R','S'}) {
		key(a,p,k)
		frame(a,p+Vec2{54,45})
		testing.expect(t,s.edit.rope && s.edit.modified && s.knots[0] == before)
		if k == 'R' { save(a,t,"rotate.png") }
		if k == 'S' { save(a,t,"scale.png") }
		key(a,p,VK_ESCAPE)
		testing.expect(t,s.edit.mode == .None && s.knots[0] == before)
	}
	key(a,p,'G')
	key(a,p,'C')
	frame(a,first,{mouse_left_dn=true,mouse_left=true})
	frame(a,first,{mouse_left_up=true})
	testing.expect(t,a.vec_snap.stage == .Target)
	key(a,p,VK_ESCAPE)
	testing.expect(t,a.vec_snap.stage == .Off)
	key(a,p,VK_ESCAPE)
	frame(a,first,{mouse_left_dn=true,mouse_left=true})
	frame(a,first+Vec2{0,45},{mouse_left=true})
	frame(a,first+Vec2{0,45},{mouse_left_up=true})
	testing.expect(t,s.knots[0] != before)
	moved := s.knots[0]
	key(a,p,'2')
	key(a,p,'A',true)
	key(a,p,'A')
	frame(a,p+Vec2{0,54},{e_held=true})
	testing.expect(t,s.edit.align.mode == .Center_H && s.edit.modified && s.knots[0] == moved)
	save(a,t,"align.png")
	key(a,p,VK_RETURN)
	vs = rope_projection(a,area,false)
	testing.expect(t,math.abs(vs.art_nodes[0].position.y-vs.art_nodes[1].position.y) < 0.001)
	_,_,f := camera_basis(instr_work_view(a).camera)
	testing.expect(t,math.abs(dot64(s.knots[0].p[0]-moved.p[0],Vec3_f64(f))) < 0.001)
	step(&test,Cmd_Undo{})
	testing.expect_value(t,s.knots[0],moved)
	testing.expect(t,rope_editing(a))
	testing.expect_value(t,a.draw.mode,2)
	step(&test,Cmd_Undo{})
	testing.expect_value(t,s.knots[0],before)
	key(a,p,'1',shift=true)
	testing.expect(t,!s.rope_nodes && instr_has_rope(s))
	key(a,p,'2',shift=true)
	testing.expect(t,rope_editing(a) && s.active == view)
	key(a,p,'3',shift=true)
	testing.expect(t,!rope_editing(a) && a.draw.parts_only)
	frame(a,p)
	save(a,t,"layout.png")
	testing.expect(t,instr_tile(a,s.active,{}).effects.ropes[0][3].w == 0)
	key(a,p,'1',shift=true)
	step(&test,Cmd_Instr{action=.Arrow,keep=true,delta={235,63,0}})
	key(a,board,VK_TAB)
	testing.expect(t,a.draw.tool == .Nodes)
	arrow := s.objects[len(s.objects)-1]
	frame(a,first,{mouse_left_dn=true,mouse_left=true})
	frame(a,first,{mouse_left_up=true})
	testing.expect(t,instr_has_rope(s) && !s.rope_nodes && a.draw.tool == .Off)
	key(a,p,'G')
	frame(a,p+Vec2{30,10})
	testing.expect(t,s.edit.rope && !a.vec_transform_active && s.objects[len(s.objects)-1] == arrow)
	save(a,t,"focus.png")
	key(a,p,VK_ESCAPE)
	key(a,p,VK_TAB)
	testing.expect(t,rope_editing(a))
	key(a,p,'2')
	frame(a,first-Vec2{10,10},{mouse_left_dn=true,mouse_left=true})
	frame(a,last+Vec2{10,10},{mouse_left=true})
	frame(a,last+Vec2{10,10},{mouse_left_up=true})
	testing.expect(t,s.controls[0] && s.controls[3])
	// A control snapped to a knot gets the full 3D position. Undo restores
	// both control geometry and the Handles selection filter.
	key(a,p,'3')
	handle := Vec2(rope_projection(a,area,false).curves[0].u)
	frame(a,handle,{mouse_left_dn=true,mouse_left=true})
	frame(a,handle,{mouse_left_up=true})
	testing.expect(t,s.controls[1] && len(s.controls) == 1)
	key(a,handle,'G')
	key(a,handle,'C')
	frame(a,handle,{mouse_left_dn=true,mouse_left=true})
	frame(a,last,{mouse_left_up=true})
	testing.expect(t,a.vec_snap.stage == .Target && a.vec_snap.found)
	save(a,t,"snap.png")
	frame(a,last,{mouse_left_dn=true,mouse_left=true})
	frame(a,last,{mouse_left_up=true})
	testing.expect(t,length64(s.knots[0].p[1]-s.knots[1].p[0]) < 1e-7)
	step(&test,Cmd_Undo{})
	testing.expect(t,s.knots[0] == before && a.draw.mode == 3)
	frame(a,handle,{mouse_left_dn=true,mouse_left=true})
	frame(a,handle+Vec2{0,36},{mouse_left=true,ctrl=true})
	testing.expect(t,s.edit.modified && s.knots[0] == before)
	change := s.edit.path[0].p[1]-before.p[1]
	testing.expect(t,math.abs(dot64(change,Vec3_f64(f))) > length64(change)*0.999)
	frame(a,handle,{focus_lost=true})
	testing.expect(t,s.edit.mode == .None && s.knots[0] == before)

	// Adjacent spans share their knot. Selecting one segment does not
	// select the neighboring segment. Paths mode spans the full route.
	key(a,p,'1')
	step(&test,Cmd_Instr{action=.Insert_Knot,id=0,delta={0.5,0,0}})
	vs = rope_projection(a,area,false)
	testing.expect(t,len(vs.art_nodes) == 3 && vs.curves[0].ends[1] == vs.curves[1].ends[0])
	span := Vec2(draw_eval(art_to_draw(vs,&vs.curves[0]),0.5))
	key(a,p,'4')
	frame(a,span,{mouse_left_dn=true,mouse_left=true})
	frame(a,span,{mouse_left_up=true})
	testing.expect(t,s.segments[0] && !s.segments[1] && len(s.controls) == 2)
	key(a,p,'5')
	frame(a,span,{mouse_left_dn=true,mouse_left=true})
	frame(a,span,{mouse_left_up=true})
	testing.expect(t,len(s.segments) == 2 && len(s.controls) == 3)
	key(a,p,'1')
	frame(a,p)
	save(a,t,"path.png")

}

@(test)
integration_spline_route :: proc(t: ^testing.T) {
	a: App_State
	if !testing.expect(t,app_init(&a,true,0,nil,nil,".build/out",context.allocator)) { return }
	defer app_destroy(&a)
	defer free_all(context.temp_allocator)
	s := &a.instr
	testing.expect(t,app_execute_command(&a,Cmd_Load_Sample{"cabinet_v1"}))
	testing.expect(t,app_execute_command(&a,Cmd_Switch_Studio{.Instructions}))
	run :: proc(a: ^App_State,t: ^testing.T,c: Cmd_Instr) { testing.expect(t,app_execute_command(a,c),fmt.tprintf("%v",c.action)) }
	run(&a,t,{action=.New_Step})
	area := Rect{0,0,800,800}
	a.ui.design_rect = area
	run(&a,t,{action=.Draw_Rope})
	instr_edit_input(&a,{mouse_pos={200,400},mouse_left_dn=true})
	instr_edit_key(&a,{vk='E'})
	instr_edit_input(&a,{mouse_pos={350,400},mouse_left_dn=true})
	if !testing.expect(t,len(s.knots)==2 && rope_anchor(s)==1) { return }
	run(&a,t,{action=.Extrude,keep=true,delta={350,400,0}})
	instr_edit_input(&a,{mouse_pos={500,310}})
	testing.expect(t,len(s.edit.path)==3 && len(s.knots)==2)
	instr_edit_input(&a,{focus_lost=true})
	testing.expect(t,len(s.knots)==2 && rope_anchor(s)==1)
	run(&a,t,{action=.Extrude,keep=true,delta={350,400,0}})
	instr_edit_input(&a,{mouse_pos={500,310},mouse_left_dn=true})
	if !testing.expect(t,len(s.knots)==3 && rope_anchor(s)==2) { return }
	run(&a,t,{action=.Extrude,direction={140,50,40}})
	run(&a,t,{action=.Knot,id=0})
	run(&a,t,{action=.Extrude,direction={-80,0,0}})
	if !testing.expect(t,len(s.knots)==5 && rope_anchor(s)==0) { return }
	p := rope_cubic(s.knots[:],1)
	run(&a,t,{action=.Insert_Knot,id=1,delta={0.5,0,0}})
	if !testing.expect(t,len(s.knots)==6 && rope_anchor(s)==2) { return }
	testing.expect(t,length64(s.knots[2].p[0]-(p[0]+3*p[1]+3*p[2]+p[3])/8)<1e-9)
	run(&a,t,{action=.Dissolve,keep=true})
	testing.expect(t,len(s.knots)==6 && len(s.edit.path)==5)
	instr_edit_input(&a,{mouse_right_dn=true})
	testing.expect(t,s.edit.dissolving && len(s.edit.path)==5)
	instr_edit_key(&a,{vk=VK_ESCAPE})
	testing.expect(t,len(s.knots)==6 && rope_anchor(s)==2)
	run(&a,t,{action=.Dissolve,keep=true})
	instr_edit_key(&a,{vk=VK_RETURN})
	instr_edit_input(&a,{})
	q := rope_cubic(s.knots[:],1)
	for x,i in p { testing.expect(t,length64(q[i]-x)<1e-8) }
	run(&a,t,{action=.Toggle_Closed})
	testing.expect_value(t,len(instr_tile(&a,0,{}).effects.ropes),5)
	run(&a,t,{action=.Toggle_Closed})
	run(&a,t,{action=.Knot,id=6})
	run(&a,t,{action=.Handle_Type,id=3})
	run(&a,t,{action=.Delete_Knots})
	testing.expect(t,len(s.knots)==4)
	testing.expect(t,app_execute_command(&a,Cmd_Undo{}))
	testing.expect(t,len(s.knots)==5 && s.knots[2].mode[0] == .Vector)
	testing.expect(t,app_execute_command(&a,Cmd_Redo{}))
	run(&a,t,{action=.Duplicate})
	testing.expect(t,len(s.knots)==4 && len(s.details)==2 && s.details[0].key==s.details[1].key && rope_verify(s))
	testing.expect(t,app_execute_command(&a,Cmd_Save_Project{path="route.plyp"}))
	testing.expect(t,app_execute_command(&a,Cmd_Load_Project{path="route.plyp"}))
	testing.expect(t,len(s.knots)==4 && len(s.details)==2 && s.details[0].key==s.details[1].key && rope_verify(s))
	run(&a,t,{action=.Select_Rope,id=1})
	run(&a,t,{action=.Transform,mode=.Move,axis=1,delta={10,0,0}})
	testing.expect(t,s.knots[4].p[0].x == s.knots[0].p[0].x+10)
}

@(test)
integration_thread_pulley :: proc(t: ^testing.T) {
	a: App_State
	if !testing.expect(t,app_init(&a,true,0,nil,nil,".build/out",context.allocator)) { return }
	defer app_destroy(&a)
	defer free_all(context.temp_allocator)
	cmd :: proc(a: ^App_State,t: ^testing.T,c: Cmd_Instr) { testing.expect(t,app_execute_command(a,c),fmt.tprintf("%v",c.action)) }
	shot :: proc(a: ^App_State,t: ^testing.T,path: string) { testing.expect(t,app_execute_command(a,Cmd_Render_PNG{path,1440,960,""})) }
	testing.expect(t,app_execute_command(&a,Cmd_Load_Sample{"pulley"}))
	testing.expect(t,app_execute_command(&a,Cmd_Switch_Studio{.Instructions}))
	s := &a.instr
	cmd(&a,t,{action=.New_Step})
	testing.expect(t,app_execute_command(&a,Cmd_Select_Part{body_id=0}))
	cmd(&a,t,{action=.Transform,mode=.Rotate,axis=3,delta={10,0,0}})
	cmd(&a,t,{action=.Transform,mode=.Move,axis=3,delta={-3,0,0}})
	cmd(&a,t,{action=.Deselect})
	cmd(&a,t,{action=.Frame})
	cmd(&a,t,{action=.Commit_Camera})
	cmd(&a,t,{action=.Fit})
	cmd(&a,t,{action=.Rope})
	for i in 0 ..< 4 { cmd(&a,t,{action=.Rope_Point,id=u32(i),delta={-30,0,-24+7*f32(i)}}) }
	cmd(&a,t,{action=.Rope_Point,id=4,delta={2,0,0}})
	cmd(&a,t,{action=.Knot,id=3})
	shot(&a,t,"route-start.png")
	snap := app_get_snapshot(&a)
	area := a.ui.design_rect
	view := instr_work_view(&a)
	vp,_,_,_ := camera_view_proj(instr_viewport_camera(view,area),rect_width(area)/rect_height(area))
	id := snap.model.bodies[0].face_start
	o,_ := instr_override(s,view.id,s.keys[0])
	mouse := camera_project_point(vp,area,Vec3(Vec3_f64{-30,0,3}+instr_rotate(o,{6,0,0})))
	rim := rope_rim(s,snap,view,id,area,mouse)
	if !testing.expect(t,rim.found && length64(rim.center-Vec3_f64{-30,0,3}) < 1e-6) { return }
	start := camera_project_point(vp,area,{-30,0,-3})
	cmd(&a,t,{action=.Extrude,keep=true,delta={start.x,start.y,0}})
	a.ui.mouse_over_ui = false
	instr_edit_input(&a,{mouse_pos=mouse})
	if a.renderer.pick_pending { _,_ = render_read_pick(&a.renderer,false) }
	instr_edit_input(&a,{mouse_pos=mouse})
	testing.expect(t,s.edit.rim.found)
	instr_edit_input(&a,{mouse_pos=mouse+{0,1}})
	testing.expect(t,s.edit.rim.found && s.edit.rim.center == rim.center && s.edit.path[2].p[0] == rim.center)
	shot(&a,t,"route-snap.png")
	a.ui.mouse_over_ui = false
	instr_edit_input(&a,{mouse_pos=mouse,mouse_left_dn=true})
	if !testing.expect(t,len(s.knots)==3) { return }
	testing.expect(t,length64(s.knots[2].p[0]-rim.center)<1e-6,fmt.tprintf("snap %v",s.knots[2].p[0]))
	for point in ([]Vec3_f64{{-30,0,60},{-21.213,0,81.213},{0,0,90},{21.213,0,81.213},{30,0,60},{30,0,6},{30,0,0},{30,0,-24}}) {
		cmd(&a,t,{action=.Extrude,direction=point})
	}
	for i in ([]int{4,8,25,29}) {
		cmd(&a,t,{action=.Knot,id=u32(i)})
		cmd(&a,t,{action=.Handle_Type,id=3})
	}
	cmd(&a,t,{action=.Knot,id=12})
	shot(&a,t,"route-handles.png")
	path := s.knots[:]
	if !testing.expect(t,len(path)==11) { return }
	p := rope_cubic(path,2)
	mid := camera_project_point(vp,area,Vec3((p[0]+3*p[1]+3*p[2]+p[3])/8))
	wrap := rope_cubic(path,3)
	a.ui.mouse_over_ui = false
	testing.expect(t,instr_rope_input(&a,{mouse_pos=mid,mouse_left=true,mouse_left_dn=true}) && s.rope_press.sag)
	rope_drag(&a,{mouse_pos=mid+Vec2{-32,16},mouse_left=true})
	testing.expect(t,s.edit.sag)
	instr_edit_input(&a,{mouse_pos=mid+Vec2{-32,16},mouse_left_up=true})
	testing.expect(t,rope_cubic(path,2) != p && path[2].p[0] == p[0] && path[3].p[0] == p[3] && rope_cubic(path,3) == wrap)
	for i in ([]int{1,8}) {
		bore := rope_cubic(path,i)
		for q in bore { testing.expect(t,q.x == bore[0].x && q.y == bore[0].y) }
	}
	cmd(&a,t,{action=.Toggle_Rope_Edit})
	shot(&a,t,"route-sag.png")
	testing.expect(t,app_execute_command(&a,Cmd_Save_Project{path="pulley.plyp"}))
	testing.expect(t,app_execute_command(&a,Cmd_Load_Project{path="pulley.plyp"}))
	testing.expect_value(t,len(instr_tile(&a,0,{}).effects.ropes),10)
	shot(&a,t,"route-finished.png")
	cmd(&a,t,{action=.Orbit,delta={1.6,0.4,0}})
	shot(&a,t,"route-side.png")
	testing.expect(t,app_execute_command(&a,Cmd_Instr_PDF{path="pulley.pdf",dpi=300}))
	testing.expect(t,app_execute_command(&a,Cmd_Instr_PNG{path="pulley.png",page=1,dpi=300}))
}

@(test)
test_instruction_pdf_parallel_images :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	buf: [dynamic]u8
	defer delete(buf)
	offsets: [21]int
	q := Instr_PDF_Queue{buf=&buf,offsets=offsets[:]}
	defer instr_pdf_close(&q)
	// Reuse every slot with varying image sizes and verify the actual PDF
	// streams, including the unpremultiplied color of translucent pixels.
	for i in 0..<10 {
		e := instr_pdf_acquire(&q,1+2*i,1+i,1)
		if !testing.expect(t,e != nil) { return }
		for j in 0..=i {
			pixel := [4]u8{u8(i),u8(j),64,85}
			copy(e.rgba[4*j:][:4],pixel[:])
		}
		instr_pdf_submit(&q)
	}
	if !testing.expect(t,instr_pdf_drain(&q)) { return }
	for i in 0..<10 {
		for channel in 0..<2 {
			id := 1+2*i+channel
			body := string(buf[offsets[id]:])
			if !testing.expect(t,strings.has_prefix(body,fmt.tprintf("%d 0 obj\n",id))) { return }
			_,_,stream := strings.partition(body,"\nstream\n")
			data,_,_ := strings.partition(stream,"\nendstream")
			raw: [dynamic]u8
			defer delete(raw)
			if !testing.expect(t,deflate.inflate_zlib(&raw,transmute([]u8)data) == nil) { return }
			if !testing.expect(t,len(raw) == (i+1)*(channel == 0 ? 3 : 1)) { return }
			for j in 0..=i {
				if channel == 1 { testing.expect(t,raw[j] == 85); continue }
				testing.expect(t,raw[3*j] == u8(3*i) && raw[3*j+1] == u8(3*j) && raw[3*j+2] == 192)
			}
		}
	}
	// Cancel with an uncollected mask. Closing the queue must release it.
	mask := Arrow_Mask{w=1,h=1,pixels=make([]u8,1)}
	if !testing.expect(t,instr_pdf_acquire(&q,1,1,1,mask) != nil) { delete(mask.pixels); return }
	instr_pdf_submit(&q)
}

@(test)
test_instruction_map_and_arrow :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	lines := make([dynamic]Stroke_Edge,context.temp_allocator)
	for loop in ([][]Vec2_f64{{{0,0},{20,0},{20,8},{14,8},{14,20},{0,20}},{{6,6},{13,6},{13,13},{6,13}}}) {
		for p,i in loop { append(&lines,Stroke_Edge{p,loop[(i+1)%len(loop)]}) }
	}
	fills := make([dynamic]Instr_Map_Fill,context.temp_allocator)
	instr_fill_part(&fills,lines[:],{{0,0},{20,0},{20,20},{0,20}})
	area: f64
	for tri in fills {
		p := tri.points
		area += math.abs(draw_cross(p[1]-p[0],p[2]-p[0]))*0.5
	}
	testing.expect(t,area == 400-6*12-7*7)
	r: D3D11_Renderer
	if !testing.expect(t,render_init_headless(&r,512,128)) { return }
	defer render_destroy(&r)
	print := Instr_Print{dpi=300}
	gpu := Instr_Print_GPU{r=&r,print=&print}
	defer instr_gpu_release(&gpu)
	// A solid ribbon with half-pixel edges crosses two tile boundaries.
	// The edge samples should stay half covered, including at the joins.
	ribbon := []Arrow_Section{{{3,1.5},{3,4.5},255},{{1031,1.5},{1031,4.5},255}}
	mask,rendered := instr_arrow_mask(&gpu,ribbon,1,1100,8)
	defer delete(mask.pixels)
	if !testing.expect(t,rendered && mask.w == 1028 && mask.h == 4) { return }
	for x in 0..<mask.w {
		if !testing.expect(t,abs(int(mask.pixels[x])-128) <= 1 && mask.pixels[x+mask.w] == 255 &&
		                     abs(int(mask.pixels[x+3*mask.w])-128) <= 1) { return }
	}

	// Map paper, filled triangles and shadows share the same multisample target.
	defer delete(print.layers)
	defer delete(print.fills)
	unit := 25.4/f64(print.dpi)
	append(&print.layers,Instr_Map_Layer{frame={no_tab=true},face={{0,0},Vec2_f64{520.5,140}*unit},fill_end=1})
	append(&print.fills,Instr_Map_Fill{points={{0,0},Vec2_f64{520,0}*unit,Vec2_f64{520,130}*unit}})
	pixels := make([]u8,524*144*4,context.temp_allocator)
	if !testing.expect(t,instr_gpu_maps(&gpu,{end=1,w=524,h=144},pixels)) { return }
	// Filled on both sides of x=512 and y=128, white below the diagonal.
	for pt in ([][2]int{{511,100},{512,100},{518,127},{518,128}}) {
		at := (pt.y*524+pt.x)*4
		testing.expect(t,pixels[at] == u8(MAP_FILL & 255) && pixels[at+3] == 255)
	}
	testing.expect(t,pixels[4*(100*524+100)] == 255)
	edge := pixels[4*(100*524+520)+3]
	testing.expect(t,edge > 100 && edge < 200)
	for length in ([]f64{96,-96,2}) {
		o := Instr_Object{kind=.Arrow,pos={8,8}}
		a := instr_arrow(o)
		a.fade = true
		for &p,i in a.points { p.x = (length < 0 ? 96 : 0)+length*f64(i)/3 }
		instr_pack_arrow(&o,a)
		testing.expect(t,instr_arrow(o)==a)
		for scale in ([]f64{150/25.4,300/25.4}) {
			m,ok := instr_arrow_mask(&gpu,instr_arrow_sections(o,a),scale,1800,500)
			if !testing.expect(t,ok) { return }
			defer delete(m.pixels)
			if !testing.expect(t,m.w > 2 && m.h > 1) { return }
			last := u8(0)
			// The final subpixel tip can lie between two sample centers.
			for i in 1 ..< m.w-2 {
				x := length > 0 ? i : m.w-1-i
				v := m.pixels[(int(20*scale)-m.y)*m.w+x]
				if !testing.expect(t,v > 0 && v >= last,fmt.tprintf("Fade %v at %d, %d -> %d",length,i,last,v)) { return }
				last = v
			}
		}
	}
}

@(test)
test_legacy_inset_to_step :: proc(t: ^testing.T) {
	a: App_State
	if !testing.expect(t,app_init(&a,true,1)) { return }
	defer app_destroy(&a)
	defer free_all(context.temp_allocator)
	s,sp := &a.instr,&a.vector_space.str_pool
	for cmd in ([]Command{Cmd_Load_Sample{"cabinet_v1"},Cmd_Switch_Studio{.Instructions},
		Cmd_Instr{action=.New_Step},Cmd_Select_Part{body_id=0},Cmd_Instr{action=.Color,text="00FF00"},
		Cmd_Instr{action=.Xray},Cmd_Instr{action=.Rope}}) {
		if !testing.expect(t,app_execute_command(&a,cmd)) { return }
	}
	parent := s.views[0]
	style := Art_Style{version=1,height=7,diameter=14,color=0x1ee1122,badge=.Text,label=str_pool_intern(sp,"42")}
	o := Instr_Object{kind=.Inset,pos={30,85},page=1,scale=1.25,angle=0.4,id=2}
	instr_pack_inset(&o,{parent=parent.id,camera=parent.camera,shape=.Circle,shadow=true,
	                     styled=true,width=1.6,_reserved=art_intern(sp,style)})
	append(&s.objects,o)
	meta := app_capture_version_meta(&a)
	r: Instr_Record
	mem.copy(&r,&meta.selected_bits[8],size_of(r))
	r.finalized &~= 1
	mem.copy(&meta.selected_bits[8],&r,size_of(r))
	instr_restore(&a,&meta)
	if !testing.expect(t,len(s.objects)==1 && len(s.views)==2 && instr_verify(s)) { return }
	v := s.views[1]
	cam := parent.camera
	camera_free_orbit(&cam,0,0,f32(o.angle))
	testing.expect(t,s.views[0]==parent && v.camera==cam && v.pos==o.pos && v.page==1 && instr_half(v).x==37.5)
	testing.expect(t,v.unnumbered && v.shape==.Circle && v.shadow && instr_number(s,1)=={})
	ink := art_style(sp,step_paint(&a,v))
	testing.expect(t,ink.width==f64(f32(1.6)) && ink.color==style.color && art_label(ink,true,sp)=="42")
	if !testing.expect(t,len(s.details)==4) { return }
	testing.expect(t,s.details[2].view==v.id && s.details[2].kind==.Xray && s.details[3].kind==.Rope)
	before,_ := instr_override(s,v.id,s.keys[0])
	testing.expect(t,before.color==0x100ff00)
	changed := before
	changed.view,changed.color = parent.id,0x1ff0000
	instr_write_override(s,changed)
	after,_ := instr_override(s,v.id,s.keys[0])
	testing.expect(t,after.color==before.color)
	meta = app_capture_version_meta(&a)
	instr_restore(&a,&meta)
	testing.expect(t,len(s.views)==2 && s.views[1]==v && len(s.details)==4 && instr_verify(s))
}

@(test)
test_instruction_legacy_rope :: proc(t: ^testing.T) {
	a: App_State
	if !testing.expect(t,app_init(&a,true,0,nil,nil,".build/out",context.allocator)) { return }
	defer app_destroy(&a)
	defer free_all(context.temp_allocator)
	s := &a.instr
	testing.expect(t,app_execute_command(&a,Cmd_Load_Sample{"cabinet_v1"}))
	testing.expect(t,app_execute_command(&a,Cmd_Switch_Studio{.Instructions}))
	testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.New_Step}))
	meta := app_capture_version_meta(&a)
	r: Instr_Record
	mem.copy(&r,&meta.selected_bits[8],size_of(r))
	p := [4]Vec3_f64{{1,2,3},{10,11,12},{21,24,28},{32,40,44}}
	old := []Instr_Detail{{view=1,kind=.Rope,p=p,radius=1},{view=1,kind=.Patch},{view=1,kind=.Rope,p=p,radius=3}}
	r.magic,r.knots,r.overrides = 0x39534e49,0,0
	r.views = str_pool_intern(&a.vector_space.str_pool,string(mem.slice_to_bytes(s.views[:])))
	r.objects = str_pool_intern(&a.vector_space.str_pool,string(mem.slice_to_bytes(s.objects[:])))
	r.parts = str_pool_intern(&a.vector_space.str_pool,string(mem.slice_to_bytes(old)))
	mem.copy(&meta.selected_bits[8],&r,size_of(r))
	instr_restore(&a,&meta)
	if !testing.expect(t,len(s.knots)==4 && len(s.details)==3 && instr_verify(s)) { return }
	testing.expect(t,rope_cubic(s.knots[:],0)==p && s.details[0].radius==1)
	path := rope_split(rope_path(s,s.details[0]),0,0.3)
	rope_store(s,0,path)
	testing.expect(t,rope_verify(s) && s.details[2].key==3 && rope_cubic(rope_path(s,s.details[2]),0)==p)
	rope_store(s,0,nil)
	ordered_remove(&s.details,0)
	testing.expect(t,rope_verify(s) && s.details[0]==old[1] && s.details[1].key==0)
	meta = app_capture_version_meta(&a)
	instr_restore(&a,&meta)
	testing.expect(t,len(s.knots)==2 && rope_cubic(s.knots[:],0)==p && s.details[1].radius==3)
}

@(test)
test_shared_canvas_numeric_input :: proc(t: ^testing.T) {
	a: App_State
	if !testing.expect(t,app_init(&a,true,0,nil,nil,".build/out",context.allocator)) { return }
	defer app_destroy(&a)
	defer free_all(context.temp_allocator)
	testing.expect(t,app_execute_command(&a,Cmd_Load_Sample{"cabinet_v1"}))
	testing.expect(t,app_execute_command(&a,Cmd_Select_Part{body_id=0}))
	testing.expect(t,app_execute_command(&a,Cmd_Send_Flat{}))
	testing.expect(t,app_execute_command(&a,Cmd_Select_Flat{3,false}))
	s := &a.instr
	for board in ([]bool{false,true}) {
		if board {
			testing.expect(t,app_execute_command(&a,Cmd_Switch_Studio{.Instructions}))
			testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.New_Step}))
			s.board.rect,s.board.zoom = {0,0,800,600},1
		}
		pos :: proc(a: ^App_State,board: bool) -> Vec2_f64 {
			if board { return a.instr.views[0].pos }
			return a.vector_space.items[vector_space_find_by_id(&a.vector_space,3)].pos_mm
		}
		start := pos(&a,board)
		for i in 0 ..< 4 {
			if board { testing.expect(t,instr_edit_begin(&a,{mode=.Move,canvas=true})) }
			else { app_begin_vector_transform(&a,{}) }
			if i == 0 {
				_ = canvas_key(&a,{vk='C'})
				_ = canvas_key(&a,{vk=VK_ESCAPE})
			} else {
				_ = canvas_key(&a,{vk='X'})
				_ = canvas_key(&a,{char_rune='7'})
				if i == 3 { _ = canvas_key(&a,{vk=VK_RETURN}) }
				canvas_transform_input(&a,{mouse_pos={30,50},focus_lost=i==1,mouse_right_dn=i==2})
				if i == 2 {
					testing.expect(t,board ? s.edit.mode == .Move : a.vec_transform_active)
					testing.expect_value(t,ui_text_input_str(&a.gesture.entry),"7")
					_ = canvas_key(&a,{vk=VK_ESCAPE})
				}
			}
			_ = app_drain_commands(&a)
			testing.expect(t,!a.vec_transform_active && s.edit.mode == .None && a.gesture.vec_snap.stage == .Off)
			testing.expect_value(t,pos(&a,board),i == 3 ? start+Vec2_f64{7,0} : start)
		}
		testing.expect(t,app_execute_command(&a,Cmd_Undo{}))
		testing.expect_value(t,pos(&a,board),start)
	}
}

@(test)
integration_instruction_save_during_drag :: proc(t: ^testing.T) {
	a: App_State
	if !testing.expect(t,app_init(&a,true,0,nil,nil,".build/out",context.allocator)) { return }
	defer app_destroy(&a)
	defer free_all(context.temp_allocator)
	s := &a.instr
	testing.expect(t,app_execute_command(&a,Cmd_Load_Sample{"cabinet_v1"}))
	testing.expect(t,app_execute_command(&a,Cmd_Switch_Studio{.Instructions}))
	testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.New_Step}))
	testing.expect(t,app_execute_command(&a,Cmd_Select_Part{body_id=0}))
	a.ui.design_rect = {0,0,800,800}
	for rope in ([]bool{false,true}) {
		if rope {
			testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.Rope}))
			testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.Knot,id=1}))
		}
		name := rope ? "rope-drag.plyp" : "part-drag.plyp"
		original := rope ? s.knots[0] : Rope_Knot{}
		testing.expect(t,instr_edit_begin(&a,{mode=.Move}))
		instr_edit_input(&a,{mouse_pos={45,52}})
		if !testing.expect(t,s.edit.modified && len(s.overrides)==0) { return }
		if rope { testing.expect(t,s.knots[0]==original && s.edit.path[0]!=original) }
		else { testing.expect(t,len(s.edit.overrides)==1) }
		testing.expect(t,app_execute_command(&a,Cmd_Save_Project{path=name}))
		testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.Accept_Edit}))
		if rope { testing.expect(t,s.knots[0]!=original) }
		else { testing.expect(t,len(s.overrides)==1) }
		testing.expect(t,app_execute_command(&a,Cmd_Undo{}))
		testing.expect(t,len(s.overrides)==0 && (!rope || s.knots[0]==original))
		testing.expect(t,app_execute_command(&a,Cmd_Load_Project{path=name}))
		testing.expect(t,len(s.overrides)==0 && (!rope || s.knots[0]==original))
	}
}

@(test)
integration_step_live_move :: proc(t: ^testing.T) {
	a: App_State
	if !app_init(&a,true,0,nil,nil) { testing.expect(t,false); return }
	defer app_destroy(&a)
	defer free_all(context.temp_allocator)
	r,s := &a.renderer,&a.instr
	if !testing.expect(t,render_init_headless(r,640,320)) { return }
	testing.expect(t,app_execute_command(&a,Cmd_Load_Sample{"cabinet_v1"}))
	a.ui.design_rect,a.ui.has_design_rect = {0,0,320,320},true
	pixels := make([]u8,640*320*3,context.temp_allocator)
	frame :: proc(t: ^testing.T,a: ^App_State,pixels: []u8,match_camera := false) -> [2]u64 {
		p := app_build_render_params(a,nil,&a.ui.draw_list)
		if match_camera { p.cam = a.camera }
		render_draw_frame(&a.renderer,&p)
		testing.expect(t,render_read_image(&a.renderer,"","",pixels))
		hashes := [2]u64{FNV64_OFFSET_BASIS,FNV64_OFFSET_BASIS}
		for y in 0 ..< 320 {
			for &hash,i in hashes {
				row := pixels[(y*640+i*320)*3:][:320*3]
				hash = hash_bytes_simd(row,hash)
			}
		}
		return hashes
	}
	base := frame(t,&a,pixels,true)
	testing.expect(t,app_execute_command(&a,Cmd_Switch_Studio{.Instructions}))
	a.ui.design_rect,a.ui.has_design_rect = {0,0,320,320},true
	testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.New_Step}))
	testing.expect(t,frame(t,&a,pixels,true) == base)
	b := &s.board
	b.rect,b.bounds,b.zoom,b.visible = {320,0,640,320},[]Rect{{340,20,620,300}},1,[]int{0}
	app_process_keyboard(&a,{mouse_pos={400,20},key_count=3,keys={0={vk='Q'},1={vk='V'},2={vk='T'}}})
	_ = app_drain_commands(&a)
	testing.expect(t,s.pages == 1 && !s.assembly && s.views[s.active].id == 1)
	testing.expect(t,app_execute_command(&a,Cmd_Select_Part{body_id=0}))
	testing.expect(t,app_execute_command(&a,Cmd_Select_Part{body_id=1,additive=true}))
	before := frame(t,&a,pixels)
	for accept in ([]bool{false,true}) {
		testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.Start_Edit,mode=.Move}))
		prev := before
		for dx in ([]f32{14,28,42}) {
			instr_edit_input(&a,{mouse_pos={dx,0}})
			testing.expect(t,len(s.overrides) == 0 && len(s.edit.overrides) == 2)
			h := frame(t,&a,pixels)
			testing.expect(t,h[0] != prev[0] && h[1] != prev[1] && !r.profile.design_reused)
			prev = h
		}
		testing.expect(t,app_execute_command(&a,Cmd_Instr{action=accept ? .Accept_Edit : .Cancel_Edit}))
		testing.expect(t,frame(t,&a,pixels) == (accept ? prev : before))
	}
	testing.expect(t,app_execute_command(&a,Cmd_Undo{}))
	testing.expect(t,len(s.overrides) == 0)
	testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.New_Step}))
	testing.expect(t,app_execute_command(&a,Cmd_Select_Part{body_id=0}))
	for action in ([]Instr_Action{.Fade,.Xray}) {
		testing.expect(t,app_execute_command(&a,Cmd_Instr{action=action,keep=true,add=true}))
	}
	flags := instr_tile(&a,0,{}).flags
	testing.expect(t,flags[0] & 12288 == 12288 && flags[1] & 12288 == 0 && instr_tile(&a,1,{}).flags[0] & 12288 == 0)
	testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.Engraving,text="#551133"}))
	testing.expect(t,transmute(u32)s.plates[0].axis.w == 0x01551133 && s.plates[1].axis.w == 0)
	testing.expect(t,app_execute_command(&a,Cmd_Undo{}))
	instr_prepare(&a,app_get_snapshot(&a))
	testing.expect(t,s.plates[0].axis.w == 0)
}

@(test)
integration_canvas_layer_order :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/canvas_layers") { return }
	a := &s.app
	defer free_all(context.temp_allocator)
	defer app_destroy(a)
	step(&s,Cmd_Load_Sample{"cabinet_v1"})
	step(&s,Cmd_Render_PNG{"arrange.png",1440,860,""})
	read :: proc(a: ^App_State) -> []u8 {
		pixels := make([]u8,1440*860*3,context.temp_allocator)
		if !render_read_image(&a.renderer,"","",pixels) { return nil }
		return pixels
	}
	red :: proc(pixels: []u8,x,y: int) -> int { return int(pixels[(y*1440+x)*3]) }
	pixels := read(a)
	if !testing.expect(t,pixels != nil) { return }
	// The first grid column crosses the sheet's horizontal edge. The dot
	// remains visible in the empty interior but cannot darken the edge.
	g := vector_grid(&a.vector_space,a.ui.vector_rect)
	x,y := int(g.x+g.z)-1,int(g.y)-1
	testing.expect(t,red(pixels,x,y) >= red(pixels,x+4,y)-2 && red(pixels,x+4,y) > 100)
	testing.expect(t,red(pixels,x,int(g.y+g.z)-1) > red(pixels,x+4,int(g.y+g.z)-1)+10)

	step(&s,Cmd_Switch_Studio{.Instructions})
	cli(&s,"instr New_Step")
	cli(&s,"instr Arrow 274 121")
	cli(&s,"instr Toggle_Arrow_Edit")
	step(&s,Cmd_Render_PNG{"edit.png",1440,860,""})
	pixels = read(a)
	if !testing.expect(t,pixels != nil) { return }
	c := &a.instr.board
	o := a.instr.objects[1]
	for i in ([2]int{0,3}) {
		p := canvas_screen({c.rect.x0,c.rect.y0},c.pan,c.zoom,instr_arrow_world(o,instr_arrow(o).points[i]))
		testing.expect(t,rect_contains(c.bounds[0],p) == (i == 3))
		// Both endpoint interiors stay dark, including the one on the faded tile.
		dark := 0
		for dy in -2..<2 {
			for dx in -2..<2 {
				if red(pixels,int(p.x)+dx,int(p.y)+dy) < 50 { dark += 1 }
			}
		}
		testing.expect(t,dark >= 4)
	}
}

@(test)
integration_camera_arrow :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/camera_arrow") { return }
	a := &s.app
	defer free_all(context.temp_allocator)
	defer app_destroy(a)
	frame :: proc(app: ^App_State,p: Vec2,ev := UI_Input{}) {
		input := ev
		input.viewport_w,input.viewport_h,input.dt,input.mouse_pos = 1440,860,0.016,p
		app_gui_frame(app,input)
	}
	key :: proc(app: ^App_State,p: Vec2,vk,scan: u32) {
		frame(app,p,{key_count=1,keys={0={vk=vk,scan=scan}}})
	}
	step(&s,Cmd_Load_Sample{"cabinet_v1"})
	snap := app_get_snapshot(a)
	for studio in ([2]Studio_Kind{.Arrange,.Instructions}) {
		if studio == .Instructions {
			step(&s,Cmd_Switch_Studio{.Instructions})
			step(&s,Cmd_Instr{action=.New_Step})
		}
		frame(a,{})
		frame(a,{})
		p := rect_center(a.ui.design_rect)
		step(&s,Cmd_Select_Face{face_id=0})
		key(a,p,'C',46)
		key(a,p,'A',30)
		cam := studio == .Instructions ? instr_work_view(a).camera : a.camera
		_,_,dir := camera_basis(cam)
		n := snap.model.faces[0].normal
		testing.expect(t,dot64(n,Vec3_f64{f64(dir.x),f64(dir.y),f64(dir.z)}) < -0.9999)
		key(a,p,'C',46)
		key(a,p,'3',4)
		cam = studio == .Instructions ? instr_work_view(a).camera : a.camera
		_,_,dir = camera_basis(cam)
		testing.expect(t,dir.z < -0.999)
		key(a,p,'C',46)
		key(a,p,'R',19)
	}
	doc := &a.instr
	testing.expect(t,doc.preview_view == 0 && instr_work_view(a).camera == doc.views[0].camera)
	cli(&s,"instr Arrow 235 63")
	cli(&s,"instr Arrow_Point 1 1 28 59")
	cli(&s,"instr Arrow_Color 1 D24D32")
	cli(&s,"instr Arrow_Width 1 4.5")
	cli(&s,"instr Arrow_Fade 1")
	step(&s,Cmd_Save_Project{path="arrow.plyp"})
	step(&s,Cmd_New_Project{})
	step(&s,Cmd_Load_Project{path="arrow.plyp"})
	step(&s,Cmd_Instr{action=.Select_Object,id=1})
	frame(a,{})
	frame(a,{})
	o := doc.objects[1]
	shape := instr_arrow(o)
	testing.expect(t,shape.color == 0x1d24d32 && shape.width == 4.5 && shape.fade)
	step(&s,Cmd_Clear_Selection{})
	step(&s,Cmd_Instr{action=.Select_Object,id=1})
	step(&s,Cmd_Render_PNG{"arrow.png",1440,860,""})
	// Count the theme outline near the arrowhead in the actual canvas image.
	arrow_pixels :: proc(app: ^App_State,o: Instr_Object,file: string) -> int {
		board := &app.instr.board
		tip := canvas_screen({board.rect.x0,board.rect.y0},board.pan,board.zoom,instr_arrow_world(o,instr_arrow(o).points[3]))
		raw,err := os.read_entire_file(file,context.temp_allocator)
		if err != nil { return -1 }
		w,h,channels: c.int
		img := stbi.load_from_memory(raw_data(raw),c.int(len(raw)),&w,&h,&channels,4)
		if img == nil { return -1 }
		defer stbi.image_free(img)
		accent := ui_theme_color(&app.ui,.Selection_Outline)
		n := 0
		for y in max(0,int(tip.y)-20) ..< min(int(h),int(tip.y)+20) {
			for x in max(0,int(tip.x)-30) ..< min(int(w),int(tip.x)+10) {
				j := 4*(y*int(w)+x)
				if pack_rgba8(img[j],img[j+1],img[j+2],255) == accent { n += 1 }
			}
		}
		return n
	}
	testing.expect(t,arrow_pixels(a,o,".build/out/camera_arrow/arrow.png") > 12)
	step(&s,Cmd_Instr{action=.Clear_Selection})
	step(&s,Cmd_Render_PNG{"arrow-clear.png",1440,860,""})
	testing.expect(t,arrow_pixels(a,o,".build/out/camera_arrow/arrow-clear.png") == 0)
	step(&s,Cmd_Instr{action=.Select_Object,id=1})
	cli(&s,"instr_png print.png 150 1")
	cli(&s,"instr_pdf print.pdf 150")
	c := &doc.board
	p := canvas_screen({c.rect.x0,c.rect.y0},c.pan,c.zoom,instr_arrow_world(o,shape.points[0]))
	frame(a,p,{mouse_left_dn=true,mouse_left=true})
	frame(a,p+Vec2{15,5},{mouse_left=true})
	frame(a,p+Vec2{15,5},{mouse_left_up=true})
	testing.expect(t,doc.objects[1] == o && !a.vec_transform_active)
	key(a,p,VK_TAB,15)
	testing.expect(t,a.draw.tool == .Nodes)
	step(&s,Cmd_Render_PNG{"edit.png",1440,860,""})
	frame(a,p,{mouse_left_dn=true,mouse_left=true})
	frame(a,p+Vec2{15,5},{mouse_left=true})
	testing.expect(t,a.vec_transform_active && doc.objects[1] == o)
	frame(a,p+Vec2{15,5},{mouse_left_up=true})
	testing.expect(t,instr_arrow(doc.objects[1]).points[0] != shape.points[0])
	key(a,p,VK_TAB,15)
	testing.expect(t,a.draw.tool == .Off)
	step(&s,Cmd_Undo{})
	testing.expect(t,doc.objects[1] == o)
	// The same Edit commands operate on page-space curves without touching Arrange.
	mode :: proc(app: ^App_State,p: Vec2,num: u32) {
		frame(app,p,{key_count=1,keys={0={vk='0'+num,scan=1+num,shift=true}}})
	}
	focused := a.panels.focused
	key(a,rect_center(a.ui.design_rect),VK_TAB,15)
	testing.expect(t,a.panels.focused == focused)
	mode(a,p,3)
	testing.expect(t,a.draw.parts_only && a.draw.tool == .Off)
	frame(a,p,{mouse_left_dn=true,mouse_left=true})
	frame(a,p,{mouse_left_up=true})
	testing.expect(t,!doc.selected[instr_object_id(o)])
	mode(a,p,2)
	testing.expect(t,a.draw.tool == .Nodes && !a.draw.parts_only)
	for i in 1 ..= 5 {
		key(a,p,u32('0'+i),u32(1+i))
		testing.expect(t,a.draw.mode == i)
	}
	// Edit owns the keyboard even when the pointer passes over Step 3D.
	outside := rect_center(a.ui.design_rect)
	frame(a,outside,{key_count=1,keys={0={vk='G',scan=34,shift=true}}})
	testing.expect(t,a.auto_select_pending)
	key(a,outside,VK_ESCAPE,1)
	testing.expect(t,!a.auto_select_pending && a.draw.tool == .Nodes)
	frame(a,outside,{key_count=1,keys={0={vk='G',scan=34,shift=true}}})
	key(a,outside,'V',47)
	testing.expect(t,!a.auto_select_pending && a.draw.mode == 2 && c.art.curves[0].nodes == 3)
	key(a,outside,'G',34)
	testing.expect(t,a.vec_transform_active)
	key(a,outside,VK_ESCAPE,1)
	key(a,outside,VK_ESCAPE,1)
	testing.expect(t,a.draw.tool == .Nodes && c.art.curves[0].nodes == 0)
	key(a,outside,VK_TAB,15)
	testing.expect(t,a.draw.tool == .Off && focused == a.panels.focused)
	mode(a,p,2)
	zoom := c.zoom
	c.zoom *= 0.5
	frame(a,outside,{key_count=1,keys={0={vk='F',scan=33,shift=true}}})
	testing.expect(t,c.zoom == zoom)
	key(a,p,'3',4)
	frame(a,p,{key_count=1,keys={0={vk='A',scan=30,ctrl=true}}})
	testing.expect(t,c.art.curves[0].nodes == 12)
	for k in ([3]u32{'G','R','S'}) {
		key(a,p,k,0)
		frame(a,p+Vec2{14,28})
		if k == 'S' { key(a,p+Vec2{14,28},'X',45) }
		if k != 'G' {
			name := k == 'R' ? "rotate.png" : "scale.png"
			testing.expect(t,render_save_png(&a.renderer,app_resolve_out_path(a,name),""))
		}
		testing.expect(t,a.vec_transform_active && doc.objects[1] == o)
		key(a,p,VK_ESCAPE,1)
		testing.expect(t,!a.vec_transform_active && doc.objects[1] == o)
	}
	key(a,p,'A',30)
	frame(a,p+Vec2{0,40})
	testing.expect(t,a.vec_align.active && doc.objects[1] == o)
	testing.expect(t,render_save_png(&a.renderer,app_resolve_out_path(a,"align.png"),""))
	key(a,p,VK_RETURN,0)
	aligned := instr_arrow(doc.objects[1])
	testing.expect(t,aligned.points[1].y == aligned.points[2].y && aligned.points[0] == shape.points[0])
	step(&s,Cmd_Undo{})
	testing.expect(t,doc.objects[1] == o)
	mode(a,p,1)
	testing.expect(t,a.draw.tool == .Off && !a.draw.parts_only)
	cli(&s,"instr Arrow 235 128")
	mode(a,p,2)
	key(a,p,'2',3)
	lo,hi := p-Vec2{10,10},p+Vec2{10,115}
	frame(a,lo,{mouse_left_dn=true,mouse_left=true})
	frame(a,hi,{mouse_left=true})
	frame(a,hi,{mouse_left_up=true})
	testing.expect(t,len(doc.selected) == 2 && c.art.curves[0].nodes == 1 && c.art.curves[1].nodes == 1)
	first,second := doc.objects[1],doc.objects[2]
	key(a,p,'G',34)
	frame(a,p+Vec2{18,12})
	frame(a,p+Vec2{18,12},{mouse_left_dn=true,mouse_left=true})
	frame(a,p+Vec2{18,12},{mouse_left_up=true})
	for original,i in ([2]Instr_Object{first,second}) {
		left,right := instr_arrow(original),instr_arrow(doc.objects[i+1])
		testing.expect(t,left.points[0] != right.points[0] && left.points[3] == right.points[3])
	}
	step(&s,Cmd_Undo{})
	testing.expect(t,doc.objects[1] == first && doc.objects[2] == second)
	// Pick an anchor, then snap it to a layout target while the move is live.
	key(a,p,'2',3)
	frame(a,p,{key_count=1,keys={0={vk='A',scan=30,ctrl=true}}})
	key(a,p,'G',34)
	key(a,p,'C',46)
	frame(a,p,{mouse_left_dn=true,mouse_left=true})
	testing.expect(t,a.vec_snap.stage == .Target)
	target := doc.views[0].pos
	dest := canvas_screen({c.rect.x0,c.rect.y0},c.pan,c.zoom,target)
	frame(a,dest,{mouse_left_up=true})
	testing.expect(t,a.vec_snap.found && a.vec_snap.hit == target)
	testing.expect(t,render_save_png(&a.renderer,app_resolve_out_path(a,"snap.png"),""))
	frame(a,dest,{mouse_left_dn=true,mouse_left=true})
	frame(a,dest,{mouse_left_up=true})
	updated := doc.objects[1]
	testing.expect(t,draw_len(instr_arrow_world(updated,instr_arrow(updated).points[0])-target) < 1e-4)
	step(&s,Cmd_Undo{})
	testing.expect(t,doc.objects[1] == first && doc.objects[2] == second)
	mode(a,outside,1)
	step(&s,Cmd_Instr{action=.Note,text="Check",delta={200,135,0}})
	step(&s,Cmd_Instr{action=.Checkmark,delta={180,125,0}})
	step(&s,Cmd_Instr{action=.Cross,delta={180,150,0}})
	step(&s,Cmd_Instr{action=.Select_Object,id=3})
	mode(a,p,3)
	testing.expect(t,a.draw.parts_only && !doc.selected[instr_object_id(doc.objects[3])])
	for obj in doc.objects {
		if !instr_annotation(obj.kind) || obj.kind == .Arrow { continue }
		pos := canvas_screen({c.rect.x0,c.rect.y0},c.pan,c.zoom,obj.pos+instr_object_half(obj))
		frame(a,pos,{mouse_left_dn=true,mouse_left=true})
		frame(a,pos,{mouse_left_up=true})
		testing.expect(t,!doc.selected[instr_object_id(obj)])
	}
	frame(a,p)
	testing.expect(t,render_save_png(&a.renderer,app_resolve_out_path(a,"layout.png"),""))
	step(&s,Cmd_Instr{action=.Box,area=c.rect,span=true})
	for obj in doc.objects {
		if instr_annotation(obj.kind) { testing.expect(t,!doc.selected[instr_object_id(obj)]) }
	}
	mode(a,p,2)
	testing.expect(t,c.art != nil)
	frame(a,outside)
	testing.expect(t,render_save_png(&a.renderer,app_resolve_out_path(a,"annotations.png"),""))
	step(&s,Cmd_Load_Project{path="arrow.plyp"})
	testing.expect(t,c.art == nil && a.draw.tool == .Off)

}

@(test)
integration_step_geometry :: proc(t: ^testing.T) {
	a: App_State
	if !testing.expect(t,app_init(&a,true,1)) { return }
	defer app_destroy(&a)
	defer free_all(context.temp_allocator)
	run :: proc(a: ^App_State,t: ^testing.T,c: Command) { testing.expect(t,app_execute_command(a,c)) }
	run(&a,t,Cmd_Load_Sample{"pulley"})
	run(&a,t,Cmd_Switch_Studio{.Instructions})
	run(&a,t,Cmd_Instr{action=.New_Step})
	run(&a,t,Cmd_Instr{action=.Top})
	run(&a,t,Cmd_Select_Part{1,false})
	testing.expect(t,headless_exec_line(&a,1,"instr Transform 3d Move world 0 0 12.125"))
	run(&a,t,Cmd_Select_Part{0,false})
	run(&a,t,Cmd_Select_Part{2,true})
	run(&a,t,Cmd_Render_PNG{"geometry-start.png",1440,960,""})
	s := &a.instr
	e := &s.edit
	view,area := instr_work_view(&a),a.ui.design_rect
	vp,_,_,_ := camera_view_proj(instr_viewport_camera(view,area),rect_width(area)/rect_height(area))
	origin := camera_project_point(vp,area,{-48,-21,6})
	dest := camera_project_point(vp,area,{48,21,18.125})
	hinge := camera_project_point(vp,area,{30,-21,18.125})
	rim := camera_project_point(vp,area,{36,0,18.125})
	center := camera_project_point(vp,area,{30,0,18.125})
	point :: proc(a: ^App_State,p: Vec2,click := false) {
		a.ui.mouse_over_ui = false
		instr_edit_input(a,{mouse_pos=p,mouse_left_dn=click})
		if !click && a.renderer.pick_pending {
			_,_ = render_read_pick(&a.renderer,false)
			instr_edit_input(a,{mouse_pos=p})
		}
	}
	start :: proc(a: ^App_State,p: Vec2,rotate: bool) {
		app_process_keyboard(a,{mouse_pos=p,key_count=4,keys={0={vk=rotate ? 'R' : 'G',scan=rotate ? 19 : 34},1={char_rune=rotate ? 'r' : 'g'},2={vk='C',scan=46},3={char_rune='c'}}})
	}
	cursor := a.undo_cursor
	// Finish GPU work between frames without consuming the pending pick.
	// The pointer never stops on the pixel that submitted it.
	pixels := make([]u8,1440*960*4)
	defer delete(pixels)
	run(&a,t,Cmd_Instr{action=.Start_Edit,mode=.Move})
	instr_edit_key(&a,{vk='D'})
	a.ui.mouse_over_ui = false
	face_pt := camera_project_point(vp,area,{30,-12,18.125})
	instr_edit_input(&a,{mouse_pos=face_pt})
	testing.expect(t,render_read_image(&a.renderer,"","",pixels))
	instr_edit_input(&a,{mouse_pos=face_pt+{1,0}})
	testing.expect(t,e.face != max(u32) && e.picking_normal)
	instr_edit_input(&a,{mouse_pos=center,mouse_left_dn=true})
	testing.expect(t,e.face == max(u32) && e.picking_normal)
	instr_edit_input(&a,{mouse_right_dn=true})
	testing.expect(t,e.picking_normal)
	instr_edit_key(&a,{vk=VK_ESCAPE})
	run(&a,t,Cmd_Instr{action=.Start_Edit,mode=.Move,keep=true})
	instr_edit_input(&a,{mouse_pos=origin,g_held=true})
	testing.expect(t,e.modified)
	instr_edit_key(&a,{vk='C'})
	testing.expect(t,len(e.overrides)==0 && !e.modified && !e.hold)
	instr_edit_key(&a,{vk=VK_ESCAPE})
	testing.expect(t,a.undo_cursor == cursor)
	start(&a,origin,false)
	instr_edit_key(&a,{vk=VK_RETURN})
	point(&a,dest,true)
	testing.expect(t,e.pick == .Origin && !e.hold)
	point(&a,origin,true)
	if !testing.expect(t,e.pick == .Destination,fmt.tprintf("origin %v area %v stage %v",origin,area,e.pick)) { return }
	point(&a,camera_project_point(vp,area,{-48,21,6}))
	testing.expect(t,e.modified && e.feature.point == Vec3_f64{-48,21,6})
	point(&a,dest)
	testing.expect(t,e.modified && len(e.overrides)==2)
	instr_edit_input(&a,{mouse_pos=dest+{1,0}})
	testing.expect(t,e.feature.found && e.marker_count > 0 && e.modified && len(e.overrides)==2)
	testing.expect(t,render_read_image(&a.renderer,"","",pixels))
	instr_edit_input(&a,{mouse_pos=dest+{2,0}})
	testing.expect(t,e.feature.found && e.feature.point == Vec3_f64{48,21,18.125} && e.modified)
	run(&a,t,Cmd_Render_PNG{"geometry-move.png",1440,960,""})
	a.ui.mouse_over_ui = false
	instr_edit_input(&a,{mouse_pos=center})
	testing.expect(t,e.feature.found && e.modified && a.needs_redraw)
	testing.expect(t,render_read_image(&a.renderer,"","",pixels))
	instr_edit_input(&a,{mouse_pos=dest})
	testing.expect(t,!e.feature.found && !e.modified && len(e.overrides)==0 && e.pick == .Destination)
	// Clicking empty space supersedes the new pending destination.
	point(&a,center,true)
	testing.expect(t,len(e.overrides)==0 && e.pick == .Destination)
	point(&a,dest,true)
	testing.expect(t,a.undo_cursor == cursor+1)
	pose :: proc(s: ^Instr_State,i: int) -> Instr_Override {
		o,_ := instr_override(s,s.views[s.active].id,s.keys[i])
		return o
	}
	testing.expect(t,pose(s,0).move == Vec3_f64{96,42,12.125} && pose(s,2).move == pose(s,0).move,fmt.tprintf("%v",pose(s,0).move))
	run(&a,t,Cmd_Undo{})
	testing.expect(t,pose(s,0).move == {})
	run(&a,t,Cmd_Redo{})
	testing.expect(t,pose(s,2).move == Vec3_f64{96,42,12.125})
	run(&a,t,Cmd_Undo{})
	run(&a,t,Cmd_Select_Part{0,false})
	run(&a,t,Cmd_Select_Part{2,true})
	start(&a,origin,false)
	point(&a,origin,true)
	point(&a,origin,true)
	testing.expect(t,e.mode == .None && a.undo_cursor == cursor)
	start(&a,rim,true)
	point(&a,hinge)
	instr_edit_input(&a,{mouse_pos=hinge+{1,0}})
	testing.expect(t,e.feature.found && e.feature.dir == Vec3_f64{1,0,0})
	point(&a,hinge,true)
	point(&a,hinge,true)
	testing.expect(t,e.mode == .None && a.undo_cursor == cursor)
	start(&a,rim,true)
	point(&a,rim)
	if !testing.expect(t,e.feature.curve,fmt.tprintf("rim %v %v",rim,e.feature)) { return }
	run(&a,t,Cmd_Render_PNG{"geometry-rim.png",1440,960,""})
	point(&a,(center+rim)*0.5)
	testing.expect(t,e.feature.curve)
	point(&a,center,true)
	testing.expect(t,e.pick == .Locked && e.pivot == Vec3_f64{30,0,18.125} && !e.modified)
	instr_edit_input(&a,{focus_lost=true})
	start(&a,hinge,true)
	point(&a,hinge,true)
	if !testing.expect(t,e.pick == .Locked && e.feature.dir == Vec3_f64{1,0,0},fmt.tprintf("%v",e.feature)) { return }
	instr_edit_input(&a,{mouse_pos=hinge+{56,0},shift=true})
	testing.expect(t,e.preview_mm == 30)
	run(&a,t,Cmd_Render_PNG{"geometry-axis.png",1440,960,""})
	for ch in "-90" { instr_edit_key(&a,{char_rune=ch}) }
	instr_edit_key(&a,{vk=VK_RETURN})
	point(&a,hinge)
	rotated := pose(s,0)
	testing.expect(t,a.undo_cursor == cursor+1 && rotated.rotation.x < 0)
	for i in ([]int{0,2}) {
		box := app_get_snapshot(&a).body_fit[i].fit
		for p in ([]Vec3_f64{{12,-21,18.125},{44,-21,18.125}}) {
			testing.expect(t,length64(instr_reference_point(pose(s,i),(box.min+box.max)*0.5,p)-p)<1e-9)
		}
	}
	testing.expect(t,pose(s,1).move == Vec3_f64{0,0,12.125} && pose(s,1).rotation == 0)
	run(&a,t,Cmd_Undo{})
	run(&a,t,Cmd_Select_Part{0,false})
	run(&a,t,Cmd_Select_Part{2,true})
	testing.expect(t,headless_exec_line(&a,1,"instr Transform 3d Rotate axis 12 -21 18.125 2 0 0 -90"))
	testing.expect(t,pose(s,0) == rotated)
	run(&a,t,Cmd_Select_Part{1,false})
	run(&a,t,Cmd_Instr{action=.Transform,mode=.Scale,axis=1,delta={1.5,0,0}})
	run(&a,t,Cmd_Instr{action=.Transform,mode=.Rotate,axis=1,delta={30,0,0}})
	run(&a,t,Cmd_Select_Part{0,false})
	snap := app_get_snapshot(&a)
	ref := pose(s,1)
	face := snap.model.faces[snap.model.bodies[1].face_start]
	loop := snap.model.loops[face.loop_start]
	arc := snap.model.edges[snap.model.coedges[loop.coedge_start+1].edge_id]
	testing.expect(t,Curve_Type(arc.curve_type) == .Arc)
	mid := instr_reference_point(ref,{30,0,3},brep_eval_edge(&snap.model,arc,0.5))
	px := camera_project_point(vp,area,Vec3(mid))
	start(&a,px,true)
	point(&a,px,true)
	testing.expect(t,e.pick == .Locked)
	f := e.feature
	testing.expect(t,f.curve && length64(f.point-Vec3_f64{51,-17*math.sqrt(0.75)-1.5,15.125-8.5+3*math.sqrt(0.75)})<1e-9)
	testing.expect(t,length64(f.dir-Vec3_f64{0,-0.5,math.sqrt(0.75)})<1e-9)
	instr_edit_key(&a,{vk=VK_ESCAPE})
	testing.expect(t,e.mode == .None)
	start(&a,origin,false)
	instr_edit_input(&a,{mouse_right_dn=true})
	testing.expect(t,e.pick == .Origin)
	instr_edit_key(&a,{vk=VK_ESCAPE})
	testing.expect(t,e.mode == .None)
}

@(test)
integration_step_linked_geometry :: proc(t: ^testing.T) {
	a: App_State
	if !testing.expect(t,app_init(&a,true,1)) { return }
	defer app_destroy(&a)
	defer free_all(context.temp_allocator)
	testing.expect(t,app_execute_command(&a,Cmd_Ingest_Buffer{instance_move_sample(3,0),"linked"}))
	testing.expect(t,app_execute_command(&a,Cmd_Switch_Studio{.Instructions}))
	testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.New_Step}))
	testing.expect(t,app_execute_command(&a,Cmd_Select_Part{0,false}))
	testing.expect(t,app_execute_command(&a,Cmd_Select_Part{2,true}))
	s := &a.instr
	cursor := a.undo_cursor
	testing.expect(t,headless_exec_line(&a,1,"instr Transform 3d Rotate axis 0 160 3 1 0 0 37"))
	testing.expect(t,headless_exec_line(&a,2,"instr Transform 3d Move world 13.0123456789 -10 22"))
	testing.expect(t,a.undo_cursor == cursor+2)
	first,_ := instr_override(s,s.views[0].id,s.keys[0])
	second,_ := instr_override(s,s.views[0].id,s.keys[2])
	untouched,slot := instr_override(s,s.views[0].id,s.keys[1])
	testing.expect(t,slot < 0 && untouched.move == {} && untouched.rotation == 0)
	testing.expect(t,first.rotation == second.rotation && first.move.x == 13.0123456789)
	testing.expect(t,math.abs(length64(second.move-first.move+Vec3_f64{0,60,0})-60)<1e-9)
	testing.expect(t,app_execute_command(&a,Cmd_Undo{}))
	testing.expect(t,app_execute_command(&a,Cmd_Undo{}))
	testing.expect(t,len(s.overrides)==0)
	testing.expect(t,app_execute_command(&a,Cmd_Redo{}))
	testing.expect(t,app_execute_command(&a,Cmd_Redo{}))
	restored,_ := instr_override(s,s.views[0].id,s.keys[2])
	testing.expect(t,restored == second && len(s.overrides)==2)
}
