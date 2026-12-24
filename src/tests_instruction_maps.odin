package main

import "core:testing"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:c"
import stbi "vendor:stb/image"

@(test)
integration_linked_sheet_extraction :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/linked_maps") { return }
	a := &s.app
	defer free_all(context.temp_allocator)
	defer app_destroy(a)
	doc,vs := &a.instr,&a.vector_space
	step(&s,Cmd_Ingest_Buffer{instance_move_sample(3,0),"three leaves"})
	step(&s,Cmd_Select_All_Parts{})
	step(&s,Cmd_Send_Flat{})
	// One source body, three physical cuts, all with the same label.
	ids: [3]u32
	for &id,i in ids {
		if i > 0 { step(&s,Cmd_Duplicate_Selected_Flats{}) }
		id = vs.items[len(vs.items)-1].id
		step(&s,Cmd_Select_Flat{id,false})
		p := vs.items[vector_space_find_by_id(vs,id)].pos_mm
		step(&s,Cmd_Translate_Selected_Flats{delta_mm=Vec2_f64{12+90*f64(i),12}-p})
	}
	step(&s,Cmd_Switch_Studio{.Instructions})
	cli(&s,"instr Deselect")
	cli(&s,"instr Frame")
	cli(&s,"instr New_Step")
	for body in 0..<2 {
		cli(&s,"instr Layout_Lock 1 on")
		cli(&s,"instr New_Step")
		step(&s,Cmd_Select_Part{u32(body),false})
		cli(&s,"instr Hide")
	}
	step(&s,Cmd_Select_Part{2,false})
	cli(&s,"instr Ghost")
	cli(&s,"instr Deselect")
	if !testing.expect_value(t,doc.pages,u32(3)) { return }
	check :: proc(t: ^testing.T,a: ^App_State,ids: [3]u32) {
		instr_resolve_maps(a)
		d,u := &a.instr,&a.instr.usage
		testing.expect(t,u.missing == 0 && len(u.removed) == 3)
		for id,i in ids {
			slot := vector_space_find_by_id(&a.vector_space,id)
			testing.expect(t,u.placement[d.keys[2-i]] == slot)
			for page in 1..=3 {
				expected := page == i+1 ? Map_Ink.Needed : page > i+1 ? Map_Ink.Removed : Map_Ink.Other
				testing.expect_value(t,instr_map_ink(d,&u.pages[page],slot),expected)
			}
		}
	}
	check(t,a,ids)
	// Export the middle page alone. Only the middle rectangle should be blue.
	cli(&s,"instr_png middle.png 150 2 strict")
	data,err := os.read_entire_file(".build/out/linked_maps/middle.png",context.temp_allocator)
	if !testing.expect(t,err == nil) { return }
	w,h,n: c.int
	img := stbi.load_from_memory(raw_data(data),c.int(len(data)),&w,&h,&n,4)
	if !testing.expect(t,img != nil) { return }
	defer stbi.image_free(img)
	sh := doc.usage.pages[2].sheets[0]
	frame := instr_map_frame(doc,sh)
	for id,i in ids {
		center := flat_item_world_center_mm(vs,&vs.items[vector_space_find_by_id(vs,id)])
		p := (frame.pos+center*(sh.dim.x*frame.scale/sh.size.x))*(150/25.4)
		at := 4*(int(p.y)*int(w)+int(p.x))
		// The center hole exposes opaque white sheet paper.
		testing.expect(t,img[at] == 255 && img[at+1] == 255 && img[at+2] == 255 && img[at+3] == 255)
		at += 4*9
		testing.expect_value(t,img[at+3] > 200 && img[at] < 100 && img[at+2] > 190,i == 1)
	}
	cli(&s,"instr_pdf linked.pdf 150 all strict")
	step(&s,Cmd_Save_Project{path="linked.plyp"})
	step(&s,Cmd_New_Project{})
	step(&s,Cmd_Load_Project{path="linked.plyp"})
	check(t,a,ids)
	step(&s,Cmd_Switch_Studio{.Arrange})
	step(&s,Cmd_Select_Flat{ids[1],false})
	step(&s,Cmd_Delete_Selected_Flats{})
	step(&s,Cmd_Switch_Studio{.Instructions})
	instr_resolve_maps(a)
	u := &doc.usage
	testing.expect(t,u.missing == 1 && u.problem_step == 3 && len(u.pages[3].sheets) == 0)
	step(&s,Cmd_Switch_Studio{.Arrange})
	step(&s,Cmd_Undo{})
	step(&s,Cmd_Switch_Studio{.Instructions})
	check(t,a,ids)
	// Move only the first cut to another sheet. Its new host must rank
	// first, even though all three Arrange items share a source body.
	step(&s,Cmd_Switch_Studio{.Arrange})
	step(&s,Cmd_Add_Sheet{size_mm={152.4,304.8},pos_mm={600,0},has_pos=true})
	step(&s,Cmd_Select_Flat{ids[0],false})
	step(&s,Cmd_Translate_Selected_Flats{delta_mm={600,0}})
	step(&s,Cmd_Switch_Studio{.Instructions})
	instr_resolve_maps(a)
	first := vs.items[vector_space_find_by_id(vs,ids[0])].host_sheet_id
	for page in 1..=3 {
		if !testing.expect_value(t,len(u.pages[page].sheets),1) { return }
		sheet := u.pages[page].sheets[0]
		testing.expect(t,(sheet.id == first) == (page == 1) && sheet.rank == (page == 1 ? 0 : 1))
	}
	// Page 1 only contains the half-width sheet. Its printed frame must
	// still match the height of the full sheet on the next page.
	frames := make([dynamic]Instr_Stroke,context.temp_allocator)
	printed: [2]Vec2_f64
	for &size,i in printed {
		clear(&frames)
		instr_map(a,instr_page(doc,u32(i+1))^,&frames)
		if !testing.expect(t,len(frames) >= 4) { return }
		size = frames[1].b-frames[0].a
	}
	testing.expect(t,printed[0].y == printed[1].y && abs(2*printed[0].x-printed[1].x) < 1e-8)
	step(&s,Cmd_Switch_Studio{.Arrange})
	step(&s,Cmd_Resize_Sheet{item_id=first,size_mm={304.8,304.8}})
	step(&s,Cmd_Switch_Studio{.Instructions})
	cli(&s,"instr Activate_Step 3")
	step(&s,Cmd_Select_Part{1,false})
	cli(&s,"instr Show")
	instr_resolve_maps(a)
	testing.expect(t,len(u.pages[1].sheets) == 2 && len(u.pages[2].sheets) == 0)
	step(&s,Cmd_Undo{})
	check(t,a,ids)
	step(&s,Cmd_Redo{})
	cli(&s,"instr Select_Map 1 2")
	cli(&s,"instr Move 0 -28")
	instr_resolve_maps(a)
	if !testing.expect(t,len(u.pages[1].sheets) == 2 && instr_preflight(a) == .Clean) { return }
	// The lower sheet's first blue cut lies about 17 mm below the top
	// edge of the upper sheet. Pick and paint through the same stack.
	board := &doc.board
	board.rect,board.zoom,board.pan = {0,0,800,600},8,-instr_page(doc,1).pos
	testing.expect(t,instr_pick_canvas(a,{mouse_pos={152,168}}))
	_ = app_drain_commands(a)
	testing.expect(t,doc.selected[u.pages[1].sheets[0].key])
	cli(&s,"instr_png stack.png 300 1 strict")
	cli(&s,"instr_pdf stack.pdf 300 1 strict")
	png,e := os.read_entire_file(".build/out/linked_maps/stack.png",context.temp_allocator)
	if !testing.expect(t,e == nil) { return }
	stack := stbi.load_from_memory(raw_data(png),c.int(len(png)),&w,&h,&n,4)
	if !testing.expect(t,stack != nil) { return }
	defer stbi.image_free(stack)
	pixel :: proc(img: [^]u8,width: c.int,x,y: f64) -> [4]u8 {
		k := 4*(int(y*300/25.4)*int(width)+int(x*300/25.4))
		return {img[k],img[k+1],img[k+2],img[k+3]}
	}
	testing.expect(t,pixel(stack,w,19,20) == {255,255,255,255})
	// Same side shadow outside one sheet and outside the overlapping pair.
	single := pixel(stack,w,43.75,10)
	testing.expect(t,single.a > 0 && single.a < 100 && pixel(stack,w,43.75,26) == single)
	testing.expect(t,pixel(stack,w,46,32).a == 0 && pixel(stack,w,46,38).a == 255)
	// Removing the maps removes only the bitmap invocation from page art.
	cli(&s,"instr Disable_Maps")
	cli(&s,"instr_pdf plain.pdf 300 1 strict")
	pdf,pdf_err := os.read_entire_file(".build/out/linked_maps/stack.pdf",context.temp_allocator)
	if !testing.expect(t,pdf_err == nil) { return }
	testing.expect(t,strings.count(string(pdf),"/Maps Do") == 1 && strings.contains(string(pdf),"/SMask "))
	plain,plain_err := os.read_entire_file(".build/out/linked_maps/plain.pdf",context.temp_allocator)
	if !testing.expect(t,plain_err == nil) { return }
	art :: proc(data: []u8) -> string {
		_,_,body := strings.partition(string(data),"\n5 0 obj\n")
		_,_,stream := strings.partition(body,"\nstream\n")
		page,_,_ := strings.partition(stream,"\nendstream")
		return page
	}
	with_map,without := art(pdf),art(plain)
	before,found,after := strings.partition(with_map,"/Maps Do Q\n")
	if !testing.expect(t,found != "" && len(without) > 0) { return }
	at := strings.last_index(before,"q ")
	testing.expect(t,at >= 0 && at <= len(without) && before[:at] == without[:at] && after == without[at:])
}

@(test)
integration_auto_callouts :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/auto_callouts") { return }
	a := &s.app
	defer free_all(context.temp_allocator)
	defer app_destroy(a)
	doc := &a.instr
	step(&s,Cmd_Load_Sample{"cabinet_v1"})
	// Leave body 1 without a sheet. Bodies 0 and 2 first appear in different steps.
	step(&s,Cmd_Select_Part{0,false})
	step(&s,Cmd_Select_Part{2,true})
	step(&s,Cmd_Send_Flat{skip_non_flat=false})
	step(&s,Cmd_Select_Flat{3,false})
	step(&s,Cmd_Translate_Selected_Flats{delta_mm={-310.8,12}})
	step(&s,Cmd_Select_Flat{4,false})
	step(&s,Cmd_Translate_Selected_Flats{delta_mm={-320.8,12}})
	step(&s,Cmd_Switch_Studio{.Instructions})
	cli(&s,"instr Deselect")
	cli(&s,"instr Frame")
	cli(&s,"instr New_Step")
	cli(&s,"instr New_Step")
	step(&s,Cmd_Select_Part{2,false})
	cli(&s,"instr Hide")
	cli(&s,"instr Deselect")
	cli(&s,"instr Disable_Maps")
	expect_instruction_action(&s,.Auto_Callouts)
	base,active := len(doc.objects),doc.active
	cli(&s,"instr Auto_Callouts")
	if !testing.expect(t,len(doc.objects) == base+2) { return }
	testing.expect(t,doc.active == active && doc.selected[2] && app_selected_part_count(a) == 0)
	for body,i in ([2]int{0,2}) {
		o := doc.objects[base+i]
		x := instr_callout(o)
		testing.expect(t,o.kind == .Callout && x.key == doc.keys[body] && x.parent == doc.views[i].id)
		testing.expect(t,o.page == doc.views[i].page && instr_part_label(a,x.key) != "?")
	}
	cli(&s,"instr Auto_Callouts")
	testing.expect(t,!doc.changed && len(doc.objects) == base+2)
	step(&s,Cmd_Undo{})
	testing.expect(t,len(doc.objects) == base)
	step(&s,Cmd_Redo{})
	if !testing.expect(t,len(doc.objects) == base+2) { return }

	// Reordering introduces body 0 in step ID 1. Its old label stays in step ID 2.
	cli(&s,"instr Select 1")
	cli(&s,"instr Insert 2")
	cli(&s,"instr Auto_Callouts")
	if !testing.expect(t,len(doc.objects) == base+3) { return }
	link := instr_callout(doc.objects[base+2])
	testing.expect(t,link.parent == 1 && link.key == doc.keys[0] && instr_callout(doc.objects[base]).parent == 2)
	step(&s,Cmd_Undo{})
	// A manually placed label in the new first step also satisfies the command.
	cli(&s,"instr Activate_Step 1")
	step(&s,Cmd_Select_Part{0,false})
	cli(&s,"instr Callout")
	cli(&s,"instr Move 4 5")
	if !testing.expect(t,len(doc.objects) == base+3) { return }
	manual := doc.objects[base+2]
	cli(&s,"instr Auto_Callouts")
	testing.expect(t,!doc.changed && len(doc.objects) == base+3 && doc.objects[base+2] == manual)
}

@(test)
integration_sheet_map_callouts :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/map_callouts") { return }
	a := &s.app
	defer free_all(context.temp_allocator)
	defer app_destroy(a)
	doc := &a.instr
	step(&s,Cmd_Load_Sample{"cabinet_v1"})
	step(&s,Cmd_Select_Part{0,false})
	step(&s,Cmd_Send_Flat{skip_non_flat=false})
	step(&s,Cmd_Select_Flat{3,false})
	step(&s,Cmd_Translate_Selected_Flats{delta_mm={-310.8,12}})
	step(&s,Cmd_Switch_Studio{.Instructions})
	cli(&s,"instr Deselect")
	cli(&s,"instr Frame")
	cli(&s,"instr New_Step")
	cli(&s,"instr Automatic_Maps")
	page := doc.objects[0]
	m := instr_page_map(a,page)
	if !testing.expect(t,len(m.sheets) == 1 && len(m.fills) > 0) { return }
	sh := m.sheets[0]
	step(&s,Cmd_Render_PNG{"before.png",1440,860,""})
	board := &doc.board
	point := canvas_screen({board.rect.x0,board.rect.y0},board.pan,board.zoom,page.pos+sh.corner+sh.dim*0.5)
	for j in 0 ..< 3 {
		app_gui_frame(a,{viewport_w=1440,viewport_h=860,dt=0.016,mouse_pos=point,mouse_left_dn=j==1,mouse_left=j==1,mouse_left_up=j==2})
	}
	testing.expect(t,len(doc.selected) == 1 && doc.selected[sh.key])
	cli(&s,"instr Select_Map 1 1")
	app_gui_frame(a,{viewport_w=1440,viewport_h=860,dt=0.016,mouse_pos=point,key_count=1,keys={0={vk='G'}}})
	app_gui_frame(a,{viewport_w=1440,viewport_h=860,dt=0.016,mouse_pos=point+{15,15}})
	testing.expect(t,doc.edit.mode == .Move && doc.edit.offset != {} && len(doc.map_styles) == 0)
	app_gui_frame(a,{viewport_w=1440,viewport_h=860,dt=0.016,mouse_pos=point,key_count=1,keys={0={vk=VK_ESCAPE}}})
	testing.expect(t,doc.edit.mode == .None && len(doc.map_styles) == 0)
	cli(&s,"instr Map_Scale 75")
	cli(&s,"instr Map_Tab")
	cli(&s,"instr Map_Outlines")
	cli(&s,"instr Move 2 40")
	cli(&s,"instr Automatic_Maps")
	lines := make([dynamic]Instr_Stroke,context.temp_allocator)
	labels := make([dynamic]Instr_Map_Label,context.temp_allocator)
	instr_map(a,page,&lines,&labels)
	if !testing.expect(t,len(lines) == 4 && len(labels) == 0) { return }
	testing.expect(t,lines[0].a == sh.corner+{2,40} && abs(draw_len(lines[0].b-lines[0].a)-sh.dim.x*0.75) < 1e-7)
	app_inspector_begin_edit(a,.Map_Size,0,"82.5")
	app_process_keyboard(a,{key_count=1,keys={0={vk=VK_RETURN}}})
	_ = app_drain_commands(a)
	clear(&lines)
	instr_map(a,page,&lines)
	if !testing.expect(t,len(lines) == 4 && doc.map_percent == 82.5) { return }
	testing.expect(t,lines[0].a == sh.corner+{2,40} && abs(draw_len(lines[0].b-lines[0].a)-sh.dim.x*0.75*0.825) < 1e-7)
	step(&s,Cmd_Undo{})
	testing.expect(t,doc.map_percent == 100)
	step(&s,Cmd_Redo{})
	testing.expect(t,doc.map_percent == 82.5)
	testing.expect(t,!app_execute_command(a,Cmd_Instr{action=.Map_Size,delta={0,0,0}}))
	instr_resolve_maps(a)
	testing.expect(t,doc.map_percent == 82.5 && instr_map_style(doc,sh.key).scale == 0.75)
	step(&s,Cmd_Render_PNG{"selected.png",1440,860,""})
	cli(&s,"instr Delete")
	clear(&lines)
	instr_map(a,page,&lines)
	testing.expect(t,len(lines) == 0 && len(doc.objects) == 1)
	step(&s,Cmd_Undo{})
	instr_map(a,page,&lines)
	testing.expect(t,len(lines) == 4 && lines[0].a == sh.corner+{2,40})
	cli(&s,"instr Select 1")
	step(&s,Cmd_Select_Part{0,false})
	cli(&s,"instr Callout")
	if !testing.expect(t,len(doc.objects) == 2 && doc.objects[1].kind == .Callout) { return }
	cli(&s,"instr Callout")
	testing.expect(t,len(doc.objects) == 2)
	o := doc.objects[1]
	cli(&s,"instr Move 4 5")
	testing.expect(t,doc.objects[1].pos == o.pos+{4,5})
	step(&s,Cmd_Undo{})
	testing.expect(t,doc.objects[1] == o)
	cli(&s,"instr Select 1")
	cli(&s,"instr Move 8 0")
	testing.expect(t,doc.objects[1].pos == o.pos+{8,0})
	step(&s,Cmd_Save_Project{path="linked.plyp"})
	step(&s,Cmd_New_Project{})
	testing.expect(t,doc.map_percent == 100)
	step(&s,Cmd_Load_Project{path="linked.plyp"})
	testing.expect(t,doc.map_percent == 82.5)
	instr_resolve_maps(a)
	if !testing.expect(t,len(doc.objects) == 2 && len(doc.map_styles) == 1) { return }
	testing.expect(t,instr_map_style(doc,sh.key).offset == {2,40})
	testing.expect(t,instr_part_label(a,instr_callout(doc.objects[1]).key) == "A1")
	cli(&s,"instr Select_Object 1")
	step(&s,Cmd_Render_PNG{"callout.png",1440,860,""})
	cli(&s,"instr_png print.png 150 1 strict")
	cli(&s,"instr_pdf print.pdf 150 all strict")
	data,err := os.read_entire_file(".build/out/map_callouts/print.png",context.temp_allocator)
	if !testing.expect(t,err == nil) { return }
	w,h,n: c.int
	img := stbi.load_from_memory(raw_data(data),c.int(len(data)),&w,&h,&n,4)
	if !testing.expect(t,img != nil) { return }
	defer stbi.image_free(img)
	// The callout is dark type on bare paper, with a separate dot on the part.
	label := doc.objects[1]
	p := (label.pos-page.pos)*(150/25.4)
	ink := 0
	for y in 0 ..< 41 {
		for x in 0 ..< 82 {
			at := 4*((int(p.y)+y)*int(w)+int(p.x)+x)
			if img[at+3] > 180 && img[at] < 70 && img[at+1] < 70 && img[at+2] < 70 { ink += 1 }
		}
	}
	testing.expect(t,ink > 70 && ink < 1200)
	target,valid := instr_callout_anchor(a,doc.views[0],instr_callout(label),instr_object_center(label),false)
	testing.expect(t,valid)
	p = (target-page.pos)*(150/25.4)
	at := 4*(int(p.y)*int(w)+int(p.x))
	testing.expect(t,img[at] < 70 && img[at+1] < 70 && img[at+2] < 70)
	// The PNG and PDF painters consume the same ordered, paper-space paths.
	print := Instr_Print{leaders=make([dynamic]Instr_Stroke,context.temp_allocator)}
	append(&print.leaders,instr_callout_leader(label,target))
	art := instr_print_art(&print,page)
	if !testing.expect(t,len(art)>=4) { return }
	for i in 0..<2 {
		outer,inner := art[i],art[i+2]
		testing.expect(t,outer.fill==0xffffff && inner.fill==0x111111)
		if !testing.expect(t,len(outer.path)==len(inner.path) && len(inner.path)>=4) { return }
		// Compare the width of the stem and the diameter of the dot.
		j := i==0 ? 1 : len(inner.path)/2
		growth := draw_len(outer.path[0]-outer.path[j])-draw_len(inner.path[0]-inner.path[j])
		testing.expect(t,abs(growth*25.4/72-0.36)<1e-6)
	}
	testing.expect(t,!app_execute_command(a,Cmd_Set_Sheet_Rank{item_id=sh.id,rank=6}))
	instr_resolve_maps(a)
	testing.expect(t,instr_part_label(a,instr_callout(label).key) == "A1")
	testing.expect(t,doc.usage.pages[1].sheets[0].rank == 0 && instr_map_style(doc,sh.key).no_tab)
	cli(&s,"instr Select 1")
	center := doc.views[0].pos+instr_half(doc.views[0])
	offset := instr_object_center(label)-center
	cli(&s,"instr Transform canvas Scale 0 1.5")
	scaled := doc.objects[1]
	testing.expect(t,draw_len(instr_object_center(scaled)-center-offset*1.5)<1e-6 && instr_object_half(scaled)==instr_object_half(label))
	step(&s,Cmd_Undo{})
	testing.expect(t,doc.objects[1]==label)
	cli(&s,"instr Select 1")
	cli(&s,"instr Duplicate")
	testing.expect(t,len(doc.objects) == 3 && instr_callout(doc.objects[2]).parent == doc.views[1].id)
	step(&s,Cmd_Undo{})
	cli(&s,"instr Select 1")
	cli(&s,"instr Hide")
	instr_resolve_maps(a)
	testing.expect(t,len(doc.usage.pages[1].sheets) == 0 && instr_preflight(a) == .Warnings)
	cli(&s,"instr Show")
	instr_resolve_maps(a)
	testing.expect(t,len(doc.usage.pages[1].sheets) == 1 && instr_preflight(a) == .Clean)
	cli(&s,"instr Delete")
	testing.expect(t,len(doc.objects) == 1)
	step(&s,Cmd_Undo{})
	testing.expect(t,len(doc.objects) == 2)
	// A reimport can remove an occurrence without deleting its saved pose or effects.
	instr_append_override(doc,{view=doc.views[0].id,key=max(u64),visibility=1})
	append(&doc.details,Instr_Detail{view=doc.views[0].id,key=max(u64),kind=.Fade})
	testing.expect(t,instr_preflight(a) == .Warnings)
	testing.expect(t,strings.contains(app_get_status(a),"unresolved highlight"))
	cli(&s,"instr_pdf warnings.pdf 150 all strict")
	testing.expect(t,strings.contains(app_get_status(a),"Exported PDF with warnings"))
	cli(&s,"instr_png warnings.png 150 1")
	testing.expect(t,strings.contains(app_get_status(a),"Exported PNG with warnings"))
	pdf,pdf_err := os.read_entire_file(".build/out/map_callouts/warnings.pdf",context.temp_allocator)
	testing.expect(t,pdf_err == nil && strings.has_prefix(string(pdf),"%PDF-") && strings.contains(string(pdf),"/Count 1"))
	png,png_err := os.read_entire_file(".build/out/map_callouts/warnings.png",context.temp_allocator)
	if !testing.expect(t,png_err == nil) { return }
	after := stbi.load_from_memory(raw_data(png),c.int(len(png)),&w,&h,&n,4)
	if !testing.expect(t,after != nil) { return }
	defer stbi.image_free(after)
	testing.expect(t,after[at] < 70 && after[at+1] < 70 && after[at+2] < 70)
}

place_callout_parts :: proc(s: ^Scenario,extra: int) {
	vs := &s.app.vector_space
	step(s,Cmd_Ingest_Buffer{instance_move_sample(2,extra),"brackets"})
	step(s,Cmd_Select_All_Parts{})
	step(s,Cmd_Send_Flat{})
	for &it in vs.items {
		if it.kind == .Part { it.pos_mm = {12+55*f64(it.source_body_id),12} }
	}
	vector_space_recompute_ids(vs)
}

@(test)
integration_callout_instances :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/callout_instances") { return }
	a := &s.app
	defer free_all(context.temp_allocator)
	defer app_destroy(a)
	doc := &a.instr
	// Two linked brackets, a panel and a fourth part hidden throughout.
	place_callout_parts(&s,2)
	step(&s,Cmd_Switch_Studio{.Instructions})
	cli(&s,"instr Deselect")
	cli(&s,"instr Frame")
	cli(&s,"instr New_Step")
	step(&s,Cmd_Select_Part{3,false})
	cli(&s,"instr Hide")
	step(&s,Cmd_Select_Part{2,false})
	cli(&s,"instr Used")
	cli(&s,"instr New_Step")
	step(&s,Cmd_Select_Part{1,false})
	cli(&s,"instr Hide")
	step(&s,Cmd_Select_Part{0,false})
	cli(&s,"instr Ghost")
	cli(&s,"instr New_Step")
	cli(&s,"instr Hide")
	cli(&s,"instr Activate_Step 2")
	step(&s,Cmd_Select_Part{0,false})
	cli(&s,"instr Callout")
	cli(&s,"instr Move 4 5")
	cli(&s,"instr Deselect")
	cli(&s,"instr Select 2")
	base := len(doc.objects)
	manual,active := doc.objects[base-1],doc.active
	camera := doc.views[active].camera
	testing.expect(t,doc.manual_maps && app_selected_part_count(a) == 0 && doc.selected[2])
	cli(&s,"instr Auto_Callouts")
	testing.expect_value(t,string(a.last_status[:a.last_status_len]),"Part ID callouts · 2 added · 1 existing · 0 skipped")
	if !testing.expect_value(t,len(doc.objects),base+2) { return }
	testing.expect(t,doc.active == active && doc.views[active].camera == camera && doc.selected[2] && len(doc.selected) == 1 && app_selected_part_count(a) == 0)
	testing.expect(t,doc.objects[base-1] == manual && instr_part_label(a,doc.keys[0]) == instr_part_label(a,doc.keys[1]))
	for body,i in ([2]int{2,1}) {
		o := doc.objects[base+i]
		x := instr_callout(o)
		testing.expect(t,x.key == doc.keys[body] && x.parent == doc.views[2*i].id && o.page == doc.views[2*i].page)
	}
	cli(&s,"instr Auto_Callouts")
	step(&s,Cmd_Undo{})
	testing.expect(t,len(doc.objects) == base && doc.objects[base-1] == manual)
	step(&s,Cmd_Redo{})
	testing.expect(t,len(doc.objects) == base+2 && doc.objects[base-1] == manual)
	step(&s,Cmd_Save_Project{path="linked.plyp"})
	step(&s,Cmd_New_Project{})
	step(&s,Cmd_Load_Project{path="linked.plyp"})
	cli(&s,"instr Auto_Callouts")
	testing.expect_value(t,string(a.last_status[:a.last_status_len]),"Part ID callouts · 0 added · 3 existing · 0 skipped")
}

@(test)
integration_callout_skips :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/callout_skips") { return }
	a := &s.app
	defer free_all(context.temp_allocator)
	defer app_destroy(a)
	doc := &a.instr
	place_callout_parts(&s,1)
	step(&s,Cmd_Select_Flat{3,false})
	step(&s,Cmd_Duplicate_Selected_Flats{})
	step(&s,Cmd_Switch_Studio{.Instructions})
	cli(&s,"instr Deselect")
	cli(&s,"instr Frame")
	cli(&s,"instr New_Step")
	cli(&s,"instr New_Step")
	step(&s,Cmd_Select_Part{2,false})
	base := len(doc.objects)
	first := doc.views[0]
	// Neither a cropped first view nor a tiny frame may defer the label.
	doc.views[0].camera.target.x += 10000
	cli(&s,"instr Auto_Callouts")
	testing.expect(t,!doc.changed && len(doc.objects) == base)
	doc.views[0] = first
	doc.views[0].scale = 0.05
	cli(&s,"instr Auto_Callouts")
	testing.expect(t,!doc.changed && len(doc.objects) == base)
	doc.views[0] = first
	cli(&s,"instr Auto_Callouts")
	testing.expect_value(t,string(a.last_status[:a.last_status_len]),"Part ID callouts · 1 added · 0 existing · 2 skipped")
	if !testing.expect_value(t,len(doc.objects),base+1) { return }
	testing.expect(t,app_selected_part_count(a) == 1 && a.selected_parts[2])
	x := instr_callout(doc.objects[base])
	testing.expect(t,x.key == doc.keys[2] && x.parent == first.id)
	// Resolve the duplicate and cover the first frame with a resized label.
	vs := &a.vector_space
	step(&s,Cmd_Switch_Studio{.Arrange})
	step(&s,Cmd_Select_Flat{vs.items[len(vs.items)-1].id,false})
	step(&s,Cmd_Delete_Selected_Flats{})
	step(&s,Cmd_Switch_Studio{.Instructions})
	o := &doc.objects[base]
	o.scale,o.angle = 40,0.6
	o.pos = first.pos+instr_half(first)-instr_object_half(o^)
	manual := o^
	cli(&s,"instr Auto_Callouts")
	testing.expect_value(t,string(a.last_status[:a.last_status_len]),"Part ID callouts · 0 added · 1 existing · 2 skipped")
	testing.expect(t,!doc.changed && doc.objects[base] == manual)
	cli(&s,"instr Activate_Step 2")
	step(&s,Cmd_Select_Part{1,false})
	cli(&s,"instr Hide")
	cli(&s,"instr Auto_Callouts")
	if !testing.expect_value(t,len(doc.objects),base+2) { return }
	link := instr_callout(doc.objects[base+1])
	testing.expect(t,link.key == doc.keys[1] && link.parent == doc.views[1].id && doc.objects[base] == manual)
}

@(test)
integration_shared_callouts :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/shared_callouts") { return }
	a := &s.app
	defer free_all(context.temp_allocator)
	defer app_destroy(a)
	doc := &a.instr
	setup_callout_brackets(&s)
	base := len(doc.objects)
	check :: proc(t: ^testing.T,a: ^App_State,base: int) {
		instr_resolve_maps(a)
		d := &a.instr
		if !testing.expect_value(t,len(d.objects),base+1) { return }
		o := d.objects[base]
		x := instr_callout(o)
		testing.expect(t,x.parent == d.views[0].id && instr_callout_text(a,x) == "A1")
		it := instr_callout_dots(&a.vector_space.str_pool,x)
		seen := make(map[u64]bool,context.temp_allocator)
		for {
			_,ok := instr_callout_anchor(a,d.views[0],x,instr_object_center(o),false)
			testing.expect(t,ok && !seen[x.key])
			seen[x.key] = true
			if !instr_next_dot(&it,&x) { break }
		}
		for key in d.keys { testing.expect(t,seen[key]) }
	}
	cli(&s,"instr Auto_Callouts")
	check(t,a,base)
	if testing.failed(t) { return }
	testing.expect(t,doc.objects[base].callout_paper)
	center := instr_object_center(doc.objects[base])
	mask := new(Callout_Mask,context.temp_allocator)
	callout_background(a,0,mask,nil,0,nil)
	testing.expect(t,callout_coverage(mask,center,{6,3.2}) == 0)
	cli(&s,"instr Auto_Callouts")
	testing.expect_value(t,string(a.last_status[:a.last_status_len]),"Part ID callouts · 0 added · 1 existing · 0 skipped")
	step(&s,Cmd_Undo{})
	testing.expect_value(t,len(doc.objects),base)
	// A framed step blocks placement just like the original inset.
	cursor := a.undo_cursor
	test_close_up(&s,center.x-30,center.y-30)
	frame := step_paint(a,doc.views[doc.active])
	cli(&s,"instr Auto_Callouts")
	if !testing.expect_value(t,len(doc.objects),base+1) { return }
	testing.expect(t,!draw_overlaps(instr_object_bounds(frame),instr_object_bounds(doc.objects[base])))
	edits := a.undo_cursor-cursor
	for _ in 0..<edits { step(&s,Cmd_Undo{}) }
	if !testing.expect_value(t,a.undo_cursor,cursor) { return }
	step(&s,Cmd_Select_All_Parts{})
	cli(&s,"instr Callout")
	if !testing.expect(t,len(doc.objects)==base+3 && len(doc.selected)==3) { return }
	first := doc.objects[base]
	expect_instruction_action(&s,.Combine_Callouts)
	cli(&s,"instr Combine_Callouts")
	check(t,a,base)
	testing.expect(t,len(doc.selected)==1 && doc.objects[base].pos == first.pos)
	step(&s,Cmd_Undo{})
	testing.expect(t,len(doc.objects)==base+3 && doc.objects[base]==first)
	step(&s,Cmd_Redo{})
	check(t,a,base)
	step(&s,Cmd_Select_Part{1,false})
	cli(&s,"instr Callout")
	testing.expect(t,len(doc.objects) == base+1 && len(doc.selected) == 1)
	cli(&s,"instr Move 4 5")
	moved := doc.objects[base]
	testing.expect_value(t,moved.pos,first.pos+{4,5})
	step(&s,Cmd_Save_Project{path="shared.plyp"})
	step(&s,Cmd_New_Project{})
	step(&s,Cmd_Load_Project{path="shared.plyp"})
	cli(&s,"instr Auto_Callouts")
	check(t,a,base)
	testing.expect(t,!doc.changed && doc.objects[base].pos == moved.pos)
}

setup_callout_brackets :: proc(s: ^Scenario) {
	vs := &s.app.vector_space
	step(s,Cmd_Ingest_Buffer{instance_move_sample(3,0),"brackets"})
	step(s,Cmd_Select_All_Parts{})
	step(s,Cmd_Send_Flat{})
	// Two distinct cuts identify all three linked copies. The missing
	// physical cut is still a shortage for the sheet map.
	for i in 0..<2 {
		if i > 0 { step(s,Cmd_Duplicate_Selected_Flats{}) }
		id := vs.items[len(vs.items)-1].id
		step(s,Cmd_Select_Flat{id,false})
		p := vs.items[vector_space_find_by_id(vs,id)].pos_mm
		step(s,Cmd_Translate_Selected_Flats{delta_mm=Vec2_f64{12+90*f64(i),12}-p})
	}
	step(s,Cmd_Switch_Studio{.Instructions})
	cli(s,"instr Deselect")
	cli(s,"instr Frame")
	cli(s,"instr New_Step")
	cli(s,"instr Disable_Maps")
}

@(test)
integration_callout_edges :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/callout_edges") { return }
	a,d := &s.app,&s.app.instr
	defer free_all(context.temp_allocator)
	defer app_destroy(a)
	setup_callout_brackets(&s)
	// One paper mm per model mm, looking straight down on a 36 x 42 plate.
	v := &d.views[0]
	v.square,v.scale = 0,1
	v.camera = {target={18,21,3},distance=100,has_basis=true,basis_right={1,0,0},basis_up={0,1,0},basis_fwd={0,0,-1}}
	center := v.pos+instr_half(v^)
	step(&s,Cmd_Select_Part{0,false})
	cli(&s,"instr Callout")
	if !testing.expect(t,len(d.objects)==2) { return }
	delta := Vec2(center+Vec2_f64{-34,8}-instr_object_center(d.objects[1]))
	step(&s,Cmd_Instr{action=.Move,delta={delta.x,delta.y,0}})
	check :: proc(t: ^testing.T,a: ^App_State,expected: Vec2_f64,tolerance := 1e-4) {
		o,v := a.instr.objects[1],a.instr.views[0]
		p,ok := instr_callout_anchor(a,v,instr_callout(o),instr_object_center(o),false)
		testing.expect(t,ok && draw_len(p-v.pos-instr_half(v)-expected)<tolerance)
	}
	check(t,a,{-17,8})
	cli(&s,"instr Offset_Leader 2 -1")
	check(t,a,{-15,7})
	before := d.objects[1]
	rows := property_summary(a,instr_marks(d)).rows
	testing.expect(t,rows[.Pointer_X].first.n==2 && rows[.Pointer_Y].first.n == -1)
	// Drag across the plate without committing. Compare the rendered dot
	// with the paper position through navigation and cancellation.
	board := &d.board
	board.rect,board.zoom,board.pan = {0,0,640,320},4,Vec2_f64{80,40}-center
	frame :: proc(a: ^App_State,target: Vec2_f64) -> bool {
		c := &a.instr.board
		a.k3.overlays = {}
		a.k3.cb.dim_alpha = 1
		ui_begin_frame(&a.ui,{viewport_w=640,viewport_h=320})
		instr_canvas(a,0,c.rect)
		p := canvas_screen({},c.pan,c.zoom,target)
		lines := a.k3.overlays[0].lines[:]
		for line,i in lines {
			if i<3 || line.ab.xy!=line.ab.zw || draw_len(Vec2_f64(line.ab.xy-p))>=0.001 || line.color!=CALLOUT_INK { continue }
			outer,ring,inner := lines[i-3],lines[i-2],lines[i-1]
			return outer.ab==inner.ab && ring.ab==line.ab && outer.color==0xffffffff && ring.color==0xffffffff &&
			       inner.color==CALLOUT_INK && outer.anchor_pad.x>inner.anchor_pad.x && ring.anchor_pad.x>line.anchor_pad.x
		}
		return false
	}
	testing.expect(t,frame(a,center+{-15,7}))
	d.property = {key=.Pointer_X,stamp=property_stamp(a),scrubbing=true,delta=1.5}
	testing.expect(t,frame(a,center+{-13.5,7}) && d.objects[1]==before)
	d.property = {}
	testing.expect(t,frame(a,center+{-15,7}))
	cli(&s,"instr Select_Leader 1")
	cli(&s,"instr Property Show_Arrow off")
	testing.expect(t,d.leader==0 && !frame(a,center+{-15,7}) && d.objects[1].text==before.text)
	testing.expect(t,!app_execute_command(a,Cmd_Instr{action=.Select_Leader,id=1}))
	cli(&s,"instr Property Show_Arrow on")
	testing.expect(t,d.objects[1]==before && frame(a,center+{-15,7}))
	from := canvas_screen({},board.pan,board.zoom,instr_object_center(before))
	step(&s,Cmd_Instr{action=.Start_Edit,canvas=true,mode=.Move,delta={from.x,from.y,0}})
	instr_edit_input(a,{mouse_pos=from+{272,-56}})
	testing.expect(t,frame(a,center+{19,-7}) && d.objects[1]==before)
	board.pan,board.zoom = Vec2_f64{60,26}-center,5
	testing.expect(t,frame(a,center+{19,-7}))
	step(&s,Cmd_Instr{action=.Cancel_Edit})
	testing.expect(t,frame(a,center+{-15,7}) && d.objects[1]==before)
	cli(&s,"instr Move 68 -14")
	check(t,a,{19,-7})
	testing.expect(t,d.objects[1].text==before.text)
	step(&s,Cmd_Undo{})
	check(t,a,{-15,7})
	step(&s,Cmd_Redo{})
	check(t,a,{19,-7})
	cli(&s,"instr Reset_Leader")
	check(t,a,{17,-6})
	cli(&s,"instr Move -29 -27")
	check(t,a,{5,-20})
	// In the through hole the nearest edge is the curved inner rim.
	cli(&s,"instr Move -2 33")
	o := d.objects[1]
	rim,ok := instr_callout_anchor(a,d.views[0],instr_callout(o),instr_object_center(o),false)
	testing.expect(t,ok && abs(draw_len(rim-center)-7)<0.02 && abs(draw_len(rim-instr_object_center(o))-4)<0.02)
	// A label over solid material must inset toward the label, too.
	cli(&s,"instr Move 13 0")
	check(t,a,{17,0})
	// A 0.36 mm wide projection cannot fit the full inset.
	v = &d.views[0]
	v.scale = 0.01
	v.pos = center-instr_half(v^)
	check(t,a,{0.12,0},0.001)
}

@(test)
integration_bulk_pointer_offsets :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/bulk_pointers") { return }
	a,d := &s.app,&s.app.instr
	defer free_all(context.temp_allocator)
	defer app_destroy(a)
	setup_callout_brackets(&s)
	cli(&s,"instr Auto_Callouts")
	cli(&s,"instr Select_Object 1")
	cli(&s,"instr Select_Leader 2")
	cli(&s,"instr Property Pointer_X 1")
	cli(&s,"instr Select_Leader 0")
	rows := property_summary(a,instr_marks(d)).rows
	testing.expect(t,rows[.Pointer_X].mixed && !rows[.Pointer_Y].mixed)
	group := d.objects[1]
	req := Property_Request{key=.Pointer_X,text="$+1"}
	plan := property_resolve(a,&req,true)
	change := plan.objects[group.id]
	if !testing.expect(t,plan.valid && len(change.dots)==2 && d.objects[1]==group) { return }
	testing.expect(t,instr_callout(change.object).offset.x==1 && change.dots[0].offset.x==2 && change.dots[1].offset.x==1)
	cli(&s,"instr Property Pointer_X $+1")
	cli(&s,"instr Ungroup_Callouts")
	if !testing.expect(t,len(d.selected)==3) { return }
	rows = property_summary(a,instr_marks(d)).rows
	testing.expect(t,rows[.Pointer_X].count==3 && rows[.Pointer_X].mixed && !rows[.Pointer_Y].mixed)
	cursor := a.undo_cursor
	req = {key=.Pointer_Y,text="1",targets=[]u64{instr_object_id(d.objects[1]),instr_object_id(d.objects[2]),u64(d.views[0].id)}}
	testing.expect(t,!app_execute_command(a,Cmd_Instr{action=.Property,property=&req}) && a.undo_cursor==cursor)
	cli(&s,"instr Property Pointer_Y 1")
	testing.expect(t,a.undo_cursor==cursor+1)
	for o,i in d.objects[1:] { testing.expect(t,instr_callout(o).offset==Vec2_f64{i==1 ? 2 : 1,1}) }
	// Reset through the actual mixed-value Inspector row.
	step(&s,Cmd_Render_PNG{"bulk.png",1440,860,""})
	panel,_,_ := panel_find_view(a.panels,.Inspector)
	row := ui_box_lookup_or_create(&a.ui,fnv64a_str(fmt.tprintf("property_%d_%d",panel,int(Property_Key.Pointer_X))))
	app_gui_frame(a,{viewport_w=1440,viewport_h=860,dt=0.016,mouse_pos=rect_center(row.rect),mouse_right_up=true})
	testing.expect(t,a.undo_cursor==cursor+2)
	for o in d.objects[1:] { testing.expect(t,instr_callout(o).offset=={}) }
	step(&s,Cmd_Undo{})
	for o,i in d.objects[1:] { testing.expect(t,instr_callout(o).offset==Vec2_f64{i==1 ? 2 : 1,1}) }
	step(&s,Cmd_Redo{})
	for o in d.objects[1:] { testing.expect(t,instr_callout(o).offset=={}) }
}

@(test)
integration_callout_leaders :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/leader_edits") { return }
	a := &s.app
	defer free_all(context.temp_allocator)
	defer app_destroy(a)
	setup_callout_brackets(&s)
	doc,sp := &a.instr,&a.vector_space.str_pool
	base := len(doc.objects)
	cli(&s,"instr Auto_Callouts")
	if !testing.expect(t,base == 1 && len(doc.objects) == 2) { return }
	group := doc.objects[base]
	first := instr_callout(group)
	second,ok := instr_leader_at(sp,first,2)
	if !testing.expect(t,ok) { return }
	third,_ := instr_leader_at(sp,first,3)
	p,visible := instr_callout_anchor(a,doc.views[0],second,instr_object_center(group),false)
	if !testing.expect(t,visible) { return }
	cli(&s,"instr Select_Object 1")
	step(&s,Cmd_Render_PNG{"selected.png",1440,860,""})
	c := &doc.board
	point := canvas_screen({c.rect.x0,c.rect.y0},c.pan,c.zoom,p)
	end := point+{8,5}
	for cancel in ([2]bool{true,false}) {
		app_gui_frame(a,{viewport_w=1440,viewport_h=860,dt=0.016,mouse_pos=point,mouse_left_dn=true,mouse_left=true})
		app_gui_frame(a,{viewport_w=1440,viewport_h=860,dt=0.016,mouse_pos=end,mouse_left=true})
		if !testing.expect(t,doc.leader == 2 && doc.edit.leader_drag && doc.edit.leader_delta != {} && doc.objects[base] == group) { return }
		if cancel {
			app_gui_frame(a,{viewport_w=1440,viewport_h=860,dt=0.016,mouse_pos=end,key_count=1,keys={0={vk=VK_ESCAPE}}})
			testing.expect(t,doc.edit.mode == .None && doc.objects[base] == group)
		} else {
			app_gui_frame(a,{viewport_w=1440,viewport_h=860,dt=0.016,mouse_pos=end,mouse_left_up=true})
		}
	}
	shifted := doc.objects[base]
	moved,_ := instr_leader_at(sp,instr_callout(shifted),2)
	q,valid := instr_callout_anchor(a,doc.views[0],moved,instr_object_center(shifted),false)
	testing.expect(t,valid && draw_len(q-p-Vec2_f64(end-point)/f64(c.zoom)) < 1e-5)
	testing.expect(t,shifted.pos == group.pos && moved.key == second.key && moved.anchor == second.anchor)
	cli(&s,"instr_png shifted.png 150 1")
	step(&s,Cmd_Undo{})
	testing.expect(t,doc.objects[base] == group)
	step(&s,Cmd_Redo{})
	testing.expect(t,doc.objects[base] == shifted)
	cli(&s,"instr Select_Leader 2")
	step(&s,Cmd_Render_PNG{"offsets.png",1440,860,""})
	panel,_,_ := panel_find_view(a.panels,.Inspector)
	key := fnv64a_str(fmt.tprintf("property_%d_%d",panel,int(Property_Key.Pointer_X)))
	row := ui_box_lookup_or_create(&a.ui,key)
	if !testing.expect(t,row.last_frame_index==a.ui.frame_index && rect_width(row.rect)>0) { return }
	cursor := a.undo_cursor
	app_gui_frame(a,{viewport_w=1440,viewport_h=860,dt=0.016,mouse_pos=rect_center(row.rect),mouse_right_up=true})
	testing.expect(t,a.undo_cursor==cursor+1)
	testing.expect(t,doc.objects[base] == group)
	cli(&s,"instr Property Pointer_X 2.25")
	cli(&s,"instr Property Pointer_Y -1")
	rows := property_summary(a,instr_marks(doc)).rows
	testing.expect(t,rows[.Pointer_X].first.n==2.25 && rows[.Pointer_Y].first.n == -1)
	req := Property_Request{key=.Pointer_X,text="10000",stamp=property_stamp(a)}
	testing.expect(t,!property_resolve(a,&req,true).valid)
	req.text = "0"
	testing.expect(t,!app_execute_command(a,Cmd_Instr{action=.Offset_Leader,displacement={10000,0,0}}))
	cli(&s,"instr Select_Leader 1")
	testing.expect(t,!property_resolve(a,&req,true).valid)
	rows = property_summary(a,instr_marks(doc)).rows
	testing.expect(t,rows[.Pointer_X].count==1 && rows[.Pointer_X].first.n==0 && rows[.Pointer_Y].first.n==0)
	original_pool := instr_callout(doc.objects[base]).extra
	cli(&s,"instr Offset_Leader -1 1")
	inline := instr_callout(doc.objects[base])
	testing.expect(t,inline.offset == {-1,1} && inline.extra == original_pool)
	cli(&s,"instr Reset_Leader")
	_ = instr_key(a,{vk='X'},nil,point)
	_ = app_drain_commands(a)
	if !testing.expect(t,len(doc.objects)==base+1 && doc.leader == 0) { return }
	pair := instr_callout(doc.objects[base])
	testing.expect(t,pair.key == second.key && pair.offset == {2.25,-1} && instr_dot_count(sp,pair) == 2)
	cli(&s,"instr Select_Leader 2")
	cli(&s,"instr Remove_Leader")
	testing.expect(t,instr_callout(doc.objects[base]).extra == 0)
	testing.expect(t,!app_execute_command(a,Cmd_Instr{action=.Remove_Leader}))
	step(&s,Cmd_Undo{})
	step(&s,Cmd_Undo{})
	cli(&s,"instr Ungroup_Callouts")
	if !testing.expect(t,len(doc.objects)==base+3 && len(doc.selected)==3) { return }
	testing.expect(t,doc.objects[base].pos == group.pos)
	for expected,k in ([3]u64{first.key,second.key,third.key}) {
		o := doc.objects[base+k]
		x := instr_callout(o)
		testing.expect(t,x.key == expected && x.extra == 0 && x.parent == first.parent)
		if k == 1 { testing.expect(t,x.offset == {2.25,-1}) }
		for other in doc.objects[base:base+k] { testing.expect(t,!draw_overlaps(instr_object_bounds(o),instr_object_bounds(other))) }
	}
	step(&s,Cmd_Undo{})
	testing.expect_value(t,len(doc.objects),base+1)
	step(&s,Cmd_Redo{})
	cli(&s,"instr Clear_Selection")
	for i in 0..<3 { step(&s,Cmd_Instr{action=.Select_Object,id=u32(base+i),add=true}) }
	cli(&s,"instr Combine_Callouts")
	step(&s,Cmd_Save_Project{path="edited.plyp"})
	step(&s,Cmd_New_Project{})
	step(&s,Cmd_Load_Project{path="edited.plyp"})
	cli(&s,"instr Auto_Callouts")
	if !testing.expect(t,len(doc.objects) == base+1 && !doc.changed) { return }
	reopened,found := instr_leader_at(sp,instr_callout(doc.objects[base]),2)
	testing.expect(t,found && reopened.key == second.key && reopened.offset == {2.25,-1})
	cli(&s,"instr_pdf edited.pdf 150 1")
}
