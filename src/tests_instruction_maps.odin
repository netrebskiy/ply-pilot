package main

import "core:testing"
import "core:os"
import "core:c"
import stbi "vendor:stb/image"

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
	step(&s,Cmd_Load_Project{path="linked.plyp"})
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
	target,valid := instr_callout_anchor(a,doc.views[0],instr_callout(label),false)
	testing.expect(t,valid)
	p = (target-page.pos)*(150/25.4)
	at := 4*(int(p.y)*int(w)+int(p.x))
	testing.expect(t,img[at] < 70 && img[at+1] < 70 && img[at+2] < 70)
	step(&s,Cmd_Set_Sheet_Rank{item_id=sh.id,rank=6})
	instr_resolve_maps(a)
	testing.expect(t,instr_part_label(a,instr_callout(label).key) == "G1")
	testing.expect(t,doc.usage.pages[1].sheets[0].rank == 6 && instr_map_style(doc,sh.key).no_tab)
	cli(&s,"instr Select 1")
	cli(&s,"instr Duplicate")
	testing.expect(t,len(doc.objects) == 3 && instr_callout(doc.objects[2]).parent == doc.views[1].id)
	step(&s,Cmd_Undo{})
	cli(&s,"instr Select 1")
	cli(&s,"instr Hide")
	instr_resolve_maps(a)
	testing.expect(t,len(doc.usage.pages[1].sheets) == 0 && !instr_preflight(a,true))
	cli(&s,"instr Show")
	instr_resolve_maps(a)
	testing.expect(t,len(doc.usage.pages[1].sheets) == 1 && instr_preflight(a,true))
	cli(&s,"instr Delete")
	testing.expect(t,len(doc.objects) == 1)
	step(&s,Cmd_Undo{})
	testing.expect(t,len(doc.objects) == 2 && instr_verify(doc))
}
