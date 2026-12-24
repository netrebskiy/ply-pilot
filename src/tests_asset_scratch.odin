package main

import "core:testing"

@(test)
integration_asset_scratch :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/asset-scratch") { return }
	defer free_all(context.temp_allocator)
	defer app_destroy(&s.app)
	a,d := &s.app,&s.app.instr
	step(&s,Cmd_Load_Sample{"cabinet_v1"})
	step(&s,Cmd_Open_Palette{kind=.Command})
	step(&s,Cmd_Render_PNG{"arrange.png",1320,800,""})
	testing.expect(t,len(a.ui.draw_list.glass_starts)==1)
	step(&s,Cmd_Open_Palette{kind=.None})
	step(&s,Cmd_Switch_Studio{.Instructions})
	cli(&s,"instr New_Step")
	step(&s,Cmd_Render_PNG{"before.png",1320,800,""})
	b := d.board.rect
	mouse := Vec2{b.x0+15,b.y0+28}
	frame :: proc(a: ^App_State,input: UI_Input) {
		f := input
		f.viewport_w,f.viewport_h,f.dt = 1320,800,0.016
		app_gui_frame(a,f)
	}
	open := UI_Input{mouse_pos=mouse,shift=true,a_held=true,key_count=1,keys={0={vk='A',scan=30,shift=true}}}
	initial := a.undo_cursor
	frame(a,open)
	if !testing.expect(t,a.scratch.open && d.edit.mode==.None && !rect_contains(a.scratch.rect,mouse)) { return }
	a.scratch.timer = timer_start()
	frame(a,{mouse_pos=mouse})
	testing.expect(t,a.scratch.open && !a.scratch.held && a.undo_cursor==initial)
	step(&s,Cmd_Render_PNG{"scratch.png",1320,800,""})
	frame(a,{mouse_pos=mouse,key_count=1,keys={0={vk='Q',scan=16}}})
	if !testing.expect(t,!a.scratch.open && d.place.persistent && d.place.preset==.Warning && len(d.objects)==1) { return }
	for i in 0..<2 {
		pos := mouse+Vec2{120+80*f32(i),100}
		frame(a,{mouse_pos=pos,mouse_left_dn=true,mouse_left=true})
		frame(a,{mouse_pos=pos,mouse_left_up=true})
		testing.expect(t,d.place.persistent && len(d.objects)==2+i && a.undo_cursor==initial+1+i)
	}
	if !testing.expect(t,len(d.objects)==3) { return }
	testing.expect(t,d.objects[1].pos!=d.objects[2].pos && instr_svg(d.objects[1])==instr_svg(d.objects[2]))
	frame(a,{mouse_pos=mouse,focus_lost=true})
	testing.expect(t,d.place.persistent)
	frame(a,{mouse_pos=mouse,key_count=1,keys={0={vk='Z',ctrl=true}}})
	testing.expect(t,d.place.persistent && len(d.objects)==2)
	frame(a,{mouse_pos=mouse,key_count=1,keys={0={vk=VK_ESCAPE}}})
	testing.expect(t,d.place.preset==.None && len(d.objects)==2)
	frame(a,open)
	a.scratch.timer = {}
	r := a.scratch.rect
	side := (rect_width(r)-8)/5
	frame(a,{mouse_pos={r.x0+4+1.5*side,r.y0+4+0.5*side}})
	testing.expect(t,!a.scratch.open && d.place.preset==.Rotate && len(d.objects)==2)
	artwork_cancel(a)
	frame(a,open)
	a.scratch.timer = {}
	frame(a,{mouse_pos={r.x1-15,r.y1-15}})
	testing.expect(t,!a.scratch.open && a.palette.kind==.None && d.place.preset==.None)
	// Empty slots open the native picker. Returning to the grid must not place anything.
	frame(a,open)
	a.scratch.timer = timer_start()
	frame(a,{mouse_pos=mouse})
	frame(a,{mouse_pos={r.x1-12,r.y1-16},mouse_left_dn=true})
	if !testing.expect(t,a.palette.kind==.Scratch && a.scratch.edit==14 && !a.scratch.open) { return }
	step(&s,Cmd_Render_PNG{"dropdown.png",1320,800,""})
	testing.expect(t,len(a.ui.draw_list.glass_starts)==2)
	testing.expect(t,a.ui.floating_root.last.fixed_pos.y==r.y1 && a.ui.floating_root.last.fixed_pos.x<r.x1-side)
	frame(a,{mouse_pos=mouse,key_count=1,keys={0={vk=VK_ESCAPE}}})
	testing.expect(t,a.scratch.open && a.palette.kind==.None && len(d.objects)==2)
	frame(a,{mouse_pos={r.x0+side*1.5,r.y0+side*2.5},mouse_left_dn=true})
	if !testing.expect(t,a.palette.kind==.Scratch && a.scratch.edit==11) { return }
	step(&s,Cmd_Render_PNG{"corner.png",1320,800,""})
	testing.expect(t,a.ui.floating_root.last.fixed_pos==Vec2{r.x0+8+side*2,r.y1})
	frame(a,{mouse_pos=mouse,key_count=1,keys={0={vk=VK_ESCAPE}}})
	// Opening the dropdown with a slot key does not type that letter into search.
	frame(a,{mouse_pos=mouse,key_count=2,keys={0={vk='B',scan=48},1={char_rune='b'}}})
	testing.expect(t,a.palette.kind==.Scratch && a.palette.input.len==0)
	frame(a,{mouse_pos=mouse,key_count=3,keys={0={char_rune='r'},1={char_rune='o'},2={char_rune='t'}}})
	testing.expect(t,ui_text_input_str(&a.palette.input)=="rot" && a.scratch.rect==r)
	frame(a,{mouse_pos=mouse,key_count=1,keys={0={vk=VK_RETURN}}})
	testing.expect(t,a.scratch.open && a.scratch.slots[14].record.preset==.Rotate && a.scratch.hot==14)
	// Reassign an occupied slot by mouse while the grid stays visible.
	last := Vec2{r.x1-15,r.y1-15}
	frame(a,{mouse_pos=last,mouse_right_dn=true,mouse_right=true})
	testing.expect(t,a.scratch.open && a.palette.kind==.None)
	frame(a,{mouse_pos=last,mouse_right_up=true})
	if !testing.expect(t,a.palette.kind==.Scratch && a.ui.floating_root.last!=nil) { return }
	origin := a.ui.floating_root.last.fixed_pos
	frame(a,{mouse_pos=mouse,key_count=3,keys={0={char_rune='f'},1={char_rune='r'},2={char_rune='a'}}})
	popup := a.ui.floating_root.last
	if !testing.expect(t,popup!=nil && popup.fixed_pos==origin && popup.last.first!=nil) { return }
	option := rect_center(popup.last.first.rect)
	frame(a,{mouse_pos=option,mouse_left_dn=true,mouse_left=true})
	frame(a,{mouse_pos=option,mouse_left_up=true})
	testing.expect(t,a.scratch.open && a.scratch.slots[14].record.preset==.Fragile)
	// Move to an empty slot, swap with an occupied one, and cancel a drop.
	empty,first := last-Vec2{side,0},Vec2{r.x0+18,r.y0+18}
	before := a.undo_cursor
	frame(a,{mouse_pos=last,mouse_right_dn=true,mouse_right=true})
	frame(a,{mouse_pos=empty,mouse_right=true})
	testing.expect(t,a.scratch.dragging && a.scratch.slots[13].record.preset==.None)
	frame(a,{mouse_pos=empty,mouse_right_up=true})
	testing.expect(t,a.scratch.open && a.scratch.slots[13].record.preset==.Fragile && a.scratch.slots[14].record.preset==.None)
	frame(a,{mouse_pos=first,mouse_right_dn=true,mouse_right_up=true,mouse_right_travel=first-empty})
	testing.expect(t,a.scratch.slots[0].record.preset==.Fragile && a.scratch.slots[13].record.preset==.Warning)
	frame(a,{mouse_pos=first,mouse_right_dn=true,mouse_right=true})
	frame(a,{mouse_pos=mouse,mouse_right_up=true})
	testing.expect(t,a.scratch.open && a.palette.kind==.None && a.scratch.slots[0].record.preset==.Fragile)
	step(&s,Cmd_Instr{action=.Assign_Asset,reference=1,add=true})
	testing.expect(t,a.scratch.slots[0].record.preset==.Warning && a.scratch.slots[13].record.preset==.Fragile && a.undo_cursor==before)
	frame(a,{mouse_pos=mouse,mouse_left_dn=true})
	testing.expect(t,!a.scratch.open && len(d.objects)==2)
	cli(&s,"instr Assign_Asset B Motion")
	cli(&s,"instr Pick_Asset B")
	for i in 0..<2 {
		for p in ([2]Vec2{mouse+{60,70},mouse+{120,120}}) {
			artwork_pointer(a,{mouse_pos=p,mouse_left_dn=true,ctrl=true})
		}
		testing.expect(t,d.place.persistent && len(d.place.points)==0 && len(d.objects)==3+i)
	}
	_ = artwork_key(a,VK_ESCAPE,true)
	symbol := art_symbol_data(.Fragile)
	step(&s,Cmd_Instr{action=.Assign_Asset,reference=15,preset=.Import,graphic=&symbol})
	cli(&s,"instr Pick_Asset B")
	testing.expect(t,d.place.preset==.Symbol && instr_svg_blob_valid(&a.vector_space.str_pool,d.place.stamp))
	// Exercise the same storage as the I/O worker without touching personal settings.
	saved := a.scratch.slots[14]
	save := Scratch_Job{first=14,assets=[]Scratch_Asset{{record=saved.record,blob=saved.blob}}}
	defer delete(save.assets[0].pixels)
	scratch_files(&save,a.out_dir)
	load := Scratch_Job{first=14,load=true,assets=[]Scratch_Asset{{}}}
	defer scratch_free(&load.assets[0])
	scratch_files(&load,a.out_dir)
	record := saved.record
	record.magic = 0x31535050
	testing.expect(t,!save.failed && !load.failed && load.assets[0].record==record && string(load.assets[0].blob)==string(saved.blob))
	cli(&s,"instr Move_Asset B V")
	testing.expect(t,d.place.slot==13 && string(a.scratch.slots[13].blob)==string(saved.blob))
	swap := Scratch_Job{first=14,swap=14,pair={saved,a.scratch.slots[14]}}
	scratch_files(&swap,a.out_dir)
	reopen := Scratch_Job{first=13,load=true,assets=[]Scratch_Asset{{},{}}}
	defer for &asset in reopen.assets { scratch_free(&asset) }
	scratch_files(&reopen,a.out_dir)
	testing.expect(t,!swap.failed && !reopen.failed && string(reopen.assets[0].blob)==string(saved.blob) && reopen.assets[1].record.preset==.Fragile)
}


// A white quarter-plane exercises each axis of the backdrop independently.
// The red foreground and the sharp edges outside the popup must not blur.
@(test)
scratch_glass_pixels :: proc(t: ^testing.T) {
	r: D3D11_Renderer
	if !testing.expect(t,render_init_headless(&r,160,120)) { return }
	defer render_destroy(&r)
	full := [4]f32{0,0,160,120}
	quads := []UI_Quad{
		{rect=full,clip_rect=full,color=0xff000000},
		{rect={80,60,160,120},clip_rect=full,color=0xffffffff},
		{rect={20,20,140,100},clip_rect=full,color=0x80000000,corner_radius=2},
		{rect={32,32,36,36},clip_rect=full,color=0xff0000ff},
		{rect={-10,20,55,53},clip_rect=full,color=0x40000000},
	}
	dl := UI_Draw_List{quads=quads,count=4}
	dl.glass_starts = make([dynamic]int,context.temp_allocator)
	append(&dl.glass_starts,2)
	scene := Render_Scene_Params{ui_draw_list=&dl}
	pixels := make([]u8,160*120*3,context.temp_allocator)
	for i in 0..<3 {
		if i==1 { dl.count = 2; clear(&dl.glass_starts) }
		if i==2 { dl.count = 5; append(&dl.glass_starts,2,4) }
		render_draw_frame(&r,&scene)
		if !testing.expect(t,render_read_image(&r,"","",pixels)) { return }
		red :: proc(img: []u8,x,y: int) -> int { return int(img[3*(y*160+x)]) }
		testing.expect(t,red(pixels,78,110)==0 && red(pixels,81,110)==255)
		if i==1 {
			testing.expect(t,red(pixels,78,80)==0 && red(pixels,81,80)==255 && red(pixels,33,33)==0)
			continue
		}
		if i==0 {
			testing.expect(t,red(pixels,33,33)==255 && red(pixels,36,33)==0)
		} else {
			// A smaller, partly offscreen popup blurs the first popup's foreground.
			testing.expect(t,red(pixels,33,33)<80 && red(pixels,36,33)>0)
		}
		testing.expect(t,red(pixels,79,80)>30 && red(pixels,80,80)<100)
		testing.expect(t,red(pixels,110,59)>30 && red(pixels,110,60)<100)
	}
}

