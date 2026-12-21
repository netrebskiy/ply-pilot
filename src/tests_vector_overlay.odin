package main

import "core:testing"

@(test)
instruction_canvas_vectors :: proc(t: ^testing.T) {
	a: App_State
	if !testing.expect(t,app_init(&a,true,0,nil,nil,".build/out",context.allocator)) { return }
	defer app_destroy(&a)
	if !testing.expect(t,render_init_headless(&a.renderer,640,360,&a.ui.font)) { return }
	_ = app_execute_command(&a,Cmd_Switch_Studio{.Instructions})
	s := &a.instr
	s.board.zoom = 4
	area := Rect{0,0,640,360}
	arrow := Instr_Object{id=1,kind=.Arrow,pos={14,10}}
	note := Instr_Object{id=2,kind=.Note,pos={14,44}}
	copy(note.text[:],transmute([]u8)string("Check the fit"))
	append(&s.objects,arrow,note,Instr_Object{id=3,kind=.Check,pos={119,16}},Instr_Object{id=4,kind=.Cross,pos={119,50}})
	pixels := make([]u8,640*360*3,context.temp_allocator)
	for i in 0..<3 {
		k3_frame_begin(&a.k3,a.allocator)
		ui_begin_frame(&a.ui,{viewport_w=640,viewport_h=360})
		if i == 1 { s.selected[instr_object_id(arrow)] = true }
		if i == 2 { s.board.pan = {0,-500} }
		instr_canvas(&a,0,area)
		scene := Render_Scene_Params{canvas=area,k3=&a.k3,ui_draw_list=&a.ui.draw_list}
		render_draw_frame(&a.renderer,&scene)
		testing.expect(t,a.ui.draw_list.count == 0)
		if i == 2 {
			testing.expect(t,len(a.k3.draws) == 0 && len(a.k3.overlays[0].lines) == 0)
			continue
		}
		if !testing.expect(t,render_read_image(&a.renderer,"","",pixels)) { return }
		_ = render_read_image(&a.renderer,i == 0 ? ".build/out/overlay.png" : ".build/out/overlay-selected.png","",nil)
		blue,green,red,letters,paper,outline := 0,0,0,0,0,0
		for y in 0..<360 {
			for x in 0..<640 {
				p := pixels[(y*640+x)*3:][:3]
				if x < 450 && y < 160 {
					if p[2] > 180 && p[0] < 70 { blue += 1 }
					if p[0] > 230 && p[1] > 230 && p[2] > 230 { outline += 1 }
				}
				if x > 460 && p[1] > 100 && p[0] < 40 { green += 1 }
				if x > 460 && p[0] > 150 && p[1] < 90 { red += 1 }
				if x > 60 && x < 420 && y > 185 && y < 260 {
					if p[0] < 80 { letters += 1 }
					if p[0] > 200 { paper += 1 }
				}
			}
		}
		testing.expect(t,blue > 1000 && (outline > 0) == (i == 1))
		testing.expect(t,green > 40 && red > 40)
		testing.expect(t,letters > 50 && paper > 10000)
	}
}

// Moving a Warp control changes the shader constants. The underlying samples
// and the dash phase of the other view's guides stay unchanged.
@(test)
vector_overlay_views :: proc(t: ^testing.T) {
	r: D3D11_Renderer
	if !testing.expect(t,render_init_headless(&r,256,128)) { return }
	defer render_destroy(&r)
	k: K3_Frame_List
	mesh := Warp_Constants{grid={2,2},origin={8,20},x={104,0},y={0,60}}
	lines := [1]Warp_Line{{ab={0,0,1,0},color=pack_rgba8(255,30,20,255)}}
	guide := [2]Vector_2D_Vertex{
		{pos={104,64},color=pack_rgba8(30,255,20,255),dash_mode=1},
		{pos={248,64},color=pack_rgba8(30,255,20,255),dash_mode=1,dash_dist=144},
	}
	k.overlays[0] = {clip={0,0,128,128},warp=&mesh,samples=lines[:],generation=1}
	k.overlays[1] = {clip={128,0,256,128},guides=guide[:]}
	params := Render_Scene_Params{k3=&k,canvas={0,0,256,128}}
	pixels := make([]u8,256*128*3,context.temp_allocator)
	for pass in 0..<2 {
		mesh.offsets[1].y = f32(pass)*52
		render_draw_frame(&r,&params)
		if !testing.expect(t,render_read_image(&r,"","",pixels)) { return }
		red,shifted,green,outside := 0,0,0,0
		for y in 0..<128 {
			for x in 0..<256 {
				p := pixels[3*(y*256+x):][:3]
				if p[0] > 120 && p[1] < 70 {
					red += 1
					if y > 40 { shifted += 1 }
				}
				if p[1] > 120 && p[0] < 70 {
					if x < 128 { outside += 1 } else { green += 1 }
				}
			}
		}
		testing.expect(t,red > 60 && (shifted > 30) == (pass == 1))
		testing.expect(t,green > 60 && green < 200 && outside == 0)
	}
}
