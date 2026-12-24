package main

import "core:testing"
import "core:fmt"
import "core:os"
import "core:c"
import stbi "vendor:stb/image"

@(test)
integration_badge_properties :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/badge-properties") { return }
	a,d := &s.app,&s.app.instr
	defer free_all(context.temp_allocator)
	defer app_destroy(a)
	test_cabinet_step(&s)
	test_close_up(&s,110,70)
	cli(&s,"instr Property Badge Text")
	cli(&s,"instr Property Badge_Text 1")
	cli(&s,"instr Property Border_Color 224466")
	cli(&s,"instr Artwork Text 85 50")
	cli(&s,"instr Select 2 add")
	summary := property_summary(a,instr_marks(d))
	testing.expect(t,summary.rows[.Badge_Color].count==2 && summary.rows[.Badge_Width].count==2 && summary.rows[.Show_Arrow].count==1)
	cli(&s,"instr Property Badge_Color 008844")
	cli(&s,"instr Property Badge_Width 1.25")
	cli(&s,"instr Property Badge_Size 16")
	cli(&s,"instr Property Text_Height 7")
	cli(&s,"instr Property Text_Fade 0")
	check :: proc(t: ^testing.T,a: ^App_State) {
		d := &a.instr
		badge := ink_geometry(&a.vector_space,step_paint(a,d.views[1]))
		symbol := ink_geometry(&a.vector_space,d.objects[1])
		if !testing.expect(t,len(badge.runs)==len(symbol.runs)+1 && len(symbol.runs)>=3) { return }
		testing.expect(t,badge.runs[0].color==0x1224466 && abs(badge.runs[0].width-0.45)<1e-6)
		testing.expect(t,badge.runs[2].width==1.25 && badge.runs[2].color==0x1008844)
		for run,i in symbol.runs {
			other := badge.runs[i+1]
			testing.expect(t,run.width==other.width && run.color==other.color && run.end-run.start==other.end-other.start)
		}
	}
	check(t,a)
	cli(&s,"instr Property Badge_Width 0")
	testing.expect(t,len(ink_geometry(&a.vector_space,d.objects[1]).runs)==2)
	step(&s,Cmd_Undo{})
	check(t,a)
	cli(&s,"instr Artwork Warning 150 50 172 45")
	cli(&s,"instr Select_Object 2")
	cli(&s,"instr Property Arrow_Head Square")
	cli(&s,"instr Arrow_Point 3 1 55 5")
	old := d.objects[3]
	cli(&s,"instr Select_Object 1 add")
	summary = property_summary(a,instr_marks(d))
	testing.expect(t,summary.rows[.Show_Arrow].mixed)
	cursor := a.undo_cursor
	cli(&s,"instr Property Show_Arrow on")
	if !testing.expect(t,len(d.objects)==5 && d.objects[1].pointer_id==d.objects[4].id && a.undo_cursor==cursor+1) { return }
	created := d.objects[4]
	step(&s,Cmd_Undo{})
	testing.expect(t,len(d.objects)==4 && d.objects[1].pointer_id==0 && d.objects[3]==old)
	step(&s,Cmd_Redo{})
	cli(&s,"instr Select_Object 1")
	cli(&s,"instr Select_Object 2 add")
	cli(&s,"instr Property Show_Arrow off")
	testing.expect(t,len(instr_art_space(a).curves)==0 && d.objects[3].arrow_hidden && d.objects[4].arrow_hidden)
	cli(&s,"instr_png hidden.png 150 1")
	step(&s,Cmd_Save_Project{path="hidden.plyp"})
	step(&s,Cmd_New_Project{})
	step(&s,Cmd_Load_Project{path="hidden.plyp"})
	if !testing.expect(t,len(d.views)==2 && len(d.objects)==5 && len(instr_art_space(a).curves)==0) { return }
	check(t,a)
	cli(&s,"instr Select_Object 1")
	cli(&s,"instr Select_Object 2 add")
	cli(&s,"instr Property Show_Arrow on")
	testing.expect(t,len(instr_art_space(a).curves)==2 && d.objects[3]==old && d.objects[4]==created)
	cli(&s,"instr_png visible.png 150 1")
	cli(&s,"instr_pdf visible.pdf 150 1")
}

@(test)
integration_attached_pointers :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/attached-pointers") { return }
	defer free_all(context.temp_allocator)
	defer app_destroy(&s.app)
	a,d := &s.app,&s.app.instr
	test_cabinet_step(&s)
	cli(&s,"instr Artwork Fragile 75 50 90 55")
	if !testing.expect(t,len(d.objects)==3 && d.objects[1].pointer_id==d.objects[2].id) { return }
	old := d.objects[2]
	legacy,pointer := d.objects[1],old
	legacy.pointer_id = 0
	pointer.pos.x += 1
	symbol_restore_pointer(&a.vector_space.str_pool,&legacy,&pointer)
	testing.expect(t,legacy.pointer_id==0)
	pointer = old
	symbol_restore_pointer(&a.vector_space.str_pool,&legacy,&pointer)
	testing.expect(t,legacy==d.objects[1] && pointer==old)
	tip := Vec2_f64{75,50}
	check :: proc(t: ^testing.T,symbol,pointer: Instr_Object,tip: Vec2_f64) {
		a := instr_arrow(pointer)
		tail := instr_arrow_world(pointer,a.points[0])
		testing.expect(t,draw_len(instr_arrow_world(pointer,a.points[3])-tip)<1e-7)
		testing.expect(t,draw_len(tail-instr_object_center(symbol))>6 && draw_len(tail-instr_object_center(symbol))<7)
		testing.expect(t,abs(draw_cross(tail-tip,instr_object_center(symbol)-tip))<1e-6)
	}
	cli(&s,"instr Select_Object 1")
	cursor := a.undo_cursor
	cli(&s,"instr Move 0 10")
	check(t,d.objects[1],d.objects[2],tip)
	testing.expect(t,a.undo_cursor==cursor+1 && d.objects[2]!=old)
	step(&s,Cmd_Undo{})
	testing.expect(t,d.objects[2]==old)
	step(&s,Cmd_Redo{})
	cli(&s,"instr Select_Object 1")
	req := Property_Request{key=.Position_Y,text="$-5"}
	preview := property_resolve(a,&req,true)
	testing.expect(t,preview.valid && len(preview.objects)==2)
	expected := preview.objects[old.id].object
	step(&s,Cmd_Instr{action=.Property,property=&req})
	check(t,d.objects[1],d.objects[2],tip)
	testing.expect(t,d.objects[2]==expected)
	cli(&s,"instr Property Arrow_Head Bullet")
	testing.expect(t,instr_arrow(d.objects[2]).head==.Bullet)
	cli(&s,"instr Duplicate_Objects canvas 32 0")
	if !testing.expect(t,len(d.objects)==5 && d.objects[3].pointer_id==d.objects[4].id) { return }
	cli(&s,"instr Select_Object 3")
	cli(&s,"instr Move 0 2")
	check(t,d.objects[3],d.objects[4],tip+{32,0})
	check(t,d.objects[1],d.objects[2],tip)
	cli(&s,"instr Select_Object 4")
	cli(&s,"instr Property Arrow_Head Square")
	cli(&s,"instr Artwork Text 139 50 154 60")
	step(&s,Cmd_Save_Project{path="arrows.plyp"})
	step(&s,Cmd_New_Project{})
	step(&s,Cmd_Load_Project{path="arrows.plyp"})
	if !testing.expect(t,len(d.objects)==7) { return }
	for head,i in ([3]Arrow_Head{.Bullet,.Square,.Arrow}) {
		o := d.objects[2+2*i]
		testing.expect(t,instr_arrow(o).head==head && d.objects[1+2*i].pointer_id==o.id)
	}
	cli(&s,"instr Clear_Selection")
	step(&s,Cmd_Render_PNG{"initial.png",1800,900,""})
	d.board.zoom,d.board.pan = 8,{-64,-24}
	step(&s,Cmd_Render_PNG{"heads.png",1800,900,""})
	cli(&s,"instr_png heads-print.png 150 1")
	cli(&s,"instr_pdf heads.pdf 150 all")
	cli(&s,"instr Select_Object 1")
	from := canvas_screen({d.board.rect.x0,d.board.rect.y0},d.board.pan,d.board.zoom,instr_object_center(d.objects[1]))
	before := d.objects[2]
	step(&s,Cmd_Instr{action=.Start_Edit,canvas=true,mode=.Move,delta={from.x,from.y,0}})
	instr_edit_input(a,{mouse_pos=from+{0,80}})
	anchors: map[u32]Instr_Object
	_ = art_candidates(a,&anchors)
	moved,present := anchors[before.id]
	testing.expect(t,present && moved.pos!=d.objects[1].pos && before==d.objects[2])
	step(&s,Cmd_Instr{action=.Cancel_Edit})
	testing.expect(t,d.objects[2]==before)
	cli(&s,"instr Move -15 -10")
	testing.expect(t,instr_arrow(d.objects[2]).covered)
	cli(&s,"instr Move 15 10")
	testing.expect(t,!instr_arrow(d.objects[2]).covered)
	check(t,d.objects[1],d.objects[2],tip)
	cli(&s,"instr Delete")
	testing.expect(t,len(d.objects)==5)
	cli(&s,"instr Select_Object 2")
	cli(&s,"instr Delete")
	testing.expect(t,len(d.objects)==4 && d.objects[1].pointer_id==0)
}

artwork_test_frame :: proc(a: ^App_State,pos: Vec2,event := UI_Input{}) {
	input := event
	input.viewport_w,input.viewport_h,input.dt,input.mouse_pos = 1440,900,0.016,pos
	app_gui_frame(a,input)
}

@(test)
integration_symbol_pointer :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/symbol-pointer") { return }
	defer free_all(context.temp_allocator)
	defer app_destroy(&s.app)
	a,d := &s.app,&s.app.instr
	test_cabinet_step(&s)
	step(&s,Cmd_Render_PNG{"initial.png",1440,900,""})
	b := &d.board
	b.zoom,b.pan = 12,{-60,-40}
	artwork_test_frame(a,{})
	origin := Vec2{b.rect.x0,b.rect.y0}
	tip,center := Vec2_f64{73,51},Vec2_f64{86,63}
	start := canvas_screen(origin,b.pan,b.zoom,tip)
	end := canvas_screen(origin,b.pan,b.zoom,center)
	cli(&s,"instr Pick_Asset E")
	before := a.undo_cursor
	artwork_test_frame(a,start,{mouse_left_dn=true,mouse_left=true})
	artwork_test_frame(a,end,{mouse_left=true})
	testing.expect(t,render_save_png(&a.renderer,app_resolve_out_path(a,"preview.png"),""))
	testing.expect(t,d.place.pressed && len(d.objects)==1 && a.undo_cursor==before)
	artwork_test_frame(a,end,{mouse_left_up=true})
	if !testing.expect(t,len(d.objects)==3 && d.objects[1].kind==.SVG && d.objects[2].kind==.Arrow) { return }
	symbol,pointer := d.objects[1],d.objects[2]
	arrow := instr_arrow(pointer)
	testing.expect(t,a.undo_cursor==before+1 && d.place.persistent && d.selected[instr_object_id(pointer)])
	testing.expect(t,instr_object_center(symbol)==center && pointer.page==symbol.page && pointer.page==1)
	testing.expect(t,draw_len(instr_arrow_world(pointer,arrow.points[3])-tip)<1e-6)
	tail := instr_arrow_world(pointer,arrow.points[0])
	testing.expect(t,draw_len(tail-center)>6 && draw_len(tail-center)<7 && !arrow.fade && arrow.color==0x1ff233d)
	artwork_test_frame(a,end,{key_count=1,keys={0={vk=VK_ESCAPE}}})
	testing.expect(t,d.place.preset==.None && d.selected[instr_object_id(pointer)])
	artwork_test_frame(a,start,{key_count=1,keys={0={vk=VK_TAB}}})
	testing.expect(t,a.draw.tool==.Nodes && len(canvas_space(a).curves)==1 && art_selected(&canvas_space(a).curves[0]))
	testing.expect(t,render_save_png(&a.renderer,app_resolve_out_path(a,"handles.png"),""))
	artwork_test_frame(a,start,{key_count=1,keys={0={vk=VK_TAB}}})
	cli(&s,"instr Pick_Asset E")
	step(&s,Cmd_Undo{})
	testing.expect(t,len(d.objects)==1 && d.place.persistent)
	step(&s,Cmd_Redo{})
	if !testing.expect(t,len(d.objects)==3 && d.objects[2]==pointer) { return }
	artwork_test_frame(a,end,{key_count=1,keys={0={vk=VK_ESCAPE}}})
	cli(&s,"instr Clear_Selection")
	step(&s,Cmd_Render_PNG{"placed.png",1440,900,""})
	cli(&s,"instr Select_Object 2")
	cli(&s,"instr Arrow_Point 2 1 55 5")
	cli(&s,"instr Property Arrow_Width 1.25")
	testing.expect(t,d.objects[1]==symbol && instr_arrow(d.objects[2]).points[1]==Vec2_f64{55,5} && instr_arrow(d.objects[2]).width==1.25)

	// Cancel, release outside, and a same-frame drag must each leave the
	// numbering and history consistent with the objects actually committed.
	cli(&s,"instr Assign_Asset B Text")
	cli(&s,"instr Pick_Asset B")
	artwork_test_frame(a,start,{mouse_left_dn=true,mouse_left=true})
	artwork_test_frame(a,end,{mouse_left=true})
	artwork_test_frame(a,end,{key_count=1,keys={0={vk=VK_ESCAPE}}})
	artwork_test_frame(a,end,{mouse_left_up=true})
	testing.expect(t,d.place.preset==.None && len(d.objects)==3)
	cli(&s,"instr Pick_Asset B")
	artwork_test_frame(a,start,{mouse_left_dn=true,mouse_left=true})
	artwork_test_frame(a,{0,0},{mouse_left_up=true})
	testing.expect(t,!d.place.pressed && d.place.count==1 && len(d.objects)==3)
	artwork_test_frame(a,end,{mouse_left_dn=true,mouse_left_up=true,mouse_left_travel=end-start})
	if !testing.expect(t,len(d.objects)==5 && d.place.count==2 && d.objects[3].kind==.Text) { return }
	testing.expect(t,draw_len(instr_arrow_world(d.objects[4],instr_arrow(d.objects[4]).points[3])-tip)<1e-6)
	_ = artwork_key(a,VK_ESCAPE,true)
	cli(&s,"instr Artwork Warning 110 60 120 70")
	testing.expect(t,len(d.objects)==7)
	step(&s,Cmd_Save_Project{path="pointers.plyp"})
	step(&s,Cmd_New_Project{})
	step(&s,Cmd_Load_Project{path="pointers.plyp"})
	if !testing.expect(t,len(d.objects)==7 && instr_arrow(d.objects[2]).points[1]==Vec2_f64{55,5}) { return }
}

@(test)
integration_text_symbol :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/text-symbol") { return }
	defer free_all(context.temp_allocator)
	defer app_destroy(&s.app)
	a,d := &s.app,&s.app.instr
	vs := &a.vector_space
	sp := &vs.str_pool
	test_cabinet_step(&s)
	cli(&s,"instr Assign_Asset B Text")
	cli(&s,"instr Pick_Asset B")
	if !testing.expect(t,d.place.persistent && d.place.preset==.Text) { return }
	d.board.rect,d.board.zoom,d.board.pan = {0,0,900,500},2,{}
	testing.expect(t,d.place.count==1)
	artwork_pointer(a,{mouse_pos={160,120},mouse_left_dn=true,mouse_left=true,ctrl=true})
	testing.expect(t,d.place.count==1 && len(d.objects)==1)
	artwork_pointer(a,{mouse_pos={160,120},mouse_left_up=true,ctrl=true})
	testing.expect(t,d.place.count==2)
	artwork_pointer(a,{mouse_pos={190,120},mouse_left_dn=true,mouse_left_up=true,ctrl=true})
	if !testing.expect(t,len(d.objects)==3 && d.objects[1].kind==.Text && d.place.count==3) { return }
	testing.expect(t,art_label(art_payload(d.objects[1]),true,sp)=="1")
	testing.expect(t,art_label(art_payload(d.objects[2]),true,sp)=="2")
	step(&s,Cmd_Undo{})
	testing.expect(t,d.place.persistent && d.place.count==2)
	step(&s,Cmd_Redo{})
	testing.expect(t,d.place.persistent && d.place.count==3)
	_ = artwork_key(a,VK_ESCAPE,true)
	cli(&s,"instr Pick_Asset B")
	testing.expect(t,d.place.count==1)
	step(&s,Cmd_Undo{})
	step(&s,Cmd_Redo{})
	testing.expect(t,d.place.count==1)
	artwork_pointer(a,{mouse_pos={230,120},mouse_left_dn=true,mouse_left_up=true,ctrl=true})
	testing.expect(t,d.place.count==2 && art_label(art_payload(d.objects[3]),true,sp)=="1")
	step(&s,Cmd_Undo{})
	testing.expect(t,d.place.count==1 && len(d.objects)==3)
	_ = artwork_key(a,VK_ESCAPE,true)
	cli(&s,"instr Select_Object 1")
	first := d.objects[1]
	style := art_style(sp,first)
	testing.expect(t,style.height==10 && style.style==TEXT_BOLD|TEXT_CENTER && str_pool_get(sp,style.family)=="Arial")
	testing.expect(t,style.fade==0.7 && style.color==0x1ff0000)
	testing.expect(t,ink_balance(art_projection(vs,style,true),false)>0.1)
	cli(&s,"instr Artwork Text 111 60")
	if !testing.expect(t,len(d.objects)==4 && art_label(art_payload(d.objects[3]),true,sp)=="1") { return }
	cli(&s,"instr Select_Object 1 add")
	cursor := a.undo_cursor
	cli(&s,"instr Property Text_Fade 0")
	testing.expect(t,a.undo_cursor==cursor+1 && len(ink_geometry(vs,d.objects[1]).strips)==0 && art_payload(d.objects[3]).fade==0)
	step(&s,Cmd_Undo{})
	if !testing.expect(t,len(d.objects)==4 && d.objects[1]==first) { return }
	cli(&s,"instr Select_Object 3")
	cli(&s,"instr Property Badge_Text 123")
	testing.expect(t,instr_object_center(d.objects[3])==Vec2_f64{111,60})
	step(&s,Cmd_Save_Project{path="symbols.plyp"})
	step(&s,Cmd_New_Project{})
	step(&s,Cmd_Load_Project{path="symbols.plyp"})
	if !testing.expect(t,len(d.objects)==4 && art_label(art_payload(d.objects[3]),true,sp)=="123") { return }
	step(&s,Cmd_Render_PNG{"initial.png",1560,1000,""})
	d.board.zoom,d.board.pan = 13,{-70,-44}
	cli(&s,"instr Select_Object 2")
	step(&s,Cmd_Render_PNG{"canvas.png",1560,1000,""})
	cli(&s,"instr_png page.png 150 1")
	cli(&s,"instr_pdf page.pdf 150 all")
	// A fresh placement never continues a saved or manually edited number.
	cli(&s,"instr Artwork Text 140 60 A")
	cli(&s,"instr Pick_Asset B")
	testing.expect(t,d.place.count==1)
	_ = artwork_key(a,VK_ESCAPE,true)
	// Sample the stem of 1. White increases toward its base while the ring stays red.
	bytes,err := os.read_entire_file(".build/out/text-symbol/page.png",context.temp_allocator)
	if !testing.expect(t,err==nil) { return }
	w,h,channels: c.int
	image := stbi.load_from_memory(raw_data(bytes),c.int(len(bytes)),&w,&h,&channels,4)
	if !testing.expect(t,image!=nil && w>480 && h>390) { return }
	defer stbi.image_free(image)
	previous := -1
	for y in ([3]int{340,354,370}) {
		i := 4*(y*int(w)+475)
		testing.expect(t,image[i]==255 && int(image[i+1])>previous && image[i+1]==image[i+2])
		previous = int(image[i+1])
	}
	testing.expect(t,previous>120 && image[4*(386*int(w)+475)+1]<30)
}

@(test)
test_instruction_font_controls :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/font-controls") { return }
	defer free_all(context.temp_allocator)
	defer app_destroy(&s.app)
	a := &s.app
	test_cabinet_step(&s)
	cli(&s,"instr Note Example 100 30")
	cli(&s,"instr Artwork Repeat 90 90 180 172 4")
	test_close_up(&s,307,83)
	cli(&s,"instr Property Badge Text")
	cli(&s,"instr Select_Object 1")
	cli(&s,"instr Select_Object 2 add")
	cli(&s,fmt.tprintf("instr Select %d add",a.instr.views[len(a.instr.views)-1].id))
	panel,_,found := panel_find_view(a.panels,.Inspector)
	if !testing.expect(t,found) { return }
	input := UI_Input{viewport_w=1800,viewport_h=1800,dt=0.016}
	app_build_ui(a,input,nil)
	test_click_box(a,input,fmt.tprintf("font_%d",panel))
	if !testing.expect(t,a.font_menu_item==PROPERTY_FONT) { return }
	ui_text_input_set(&a.font_catalog.search,"Arial")
	app_process_keyboard(a,{key_count=1,keys={0={vk=VK_RETURN}}})
	_ = app_drain_commands(a)
	app_build_ui(a,input,nil)
	test_click_box(a,input,fmt.tprintf("style_%d_0",panel))
	test_click_box(a,input,fmt.tprintf("text_align_%d_2",panel))
	cli(&s,"instr Property Text_Height 6")
	step(&s,Cmd_Save_Project{path="fonts.plyp"})
	step(&s,Cmd_New_Project{})
	step(&s,Cmd_Load_Project{path="fonts.plyp"})
	if !testing.expect(t,len(a.instr.objects)==3 && len(a.instr.views)==2) { return }
	for o in ([]Instr_Object{a.instr.objects[1],a.instr.objects[2],step_paint(a,a.instr.views[1])}) {
		style := art_style(&a.vector_space.str_pool,o)
		testing.expect(t,str_pool_get(&a.vector_space.str_pool,style.family)=="Arial")
		testing.expect(t,style.style&TEXT_BOLD!=0 && style.style&TEXT_ALIGN_MASK==TEXT_RIGHT && style.height==6)
	}
	testing.expect(t,len(ink_geometry(&a.vector_space,a.instr.objects[1]).runs)==2)
}

@(test)
integration_select_same_type :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/select-type") { return }
	defer free_all(context.temp_allocator)
	defer app_destroy(&s.app)
	a,doc := &s.app,&s.app.instr
	test_cabinet_step(&s)
	cli(&s,"instr Artwork Repeat 90 90 180 172 4")
	cli(&s,"instr Artwork Completed 198 90 278 170")
	cli(&s,"instr Artwork Step 189 131")
	cli(&s,"instr Artwork Step 289 131")
	cli(&s,"instr Artwork Repeat 290 90 380 172 2")
	cli(&s,"instr Select_Object 1")
	cli(&s,"instr Select_Object 3 add")
	doc.board.rect = {0,0,200,200}
	input := UI_Input{mouse_pos={50,50},key_count=2,keys={0={vk='G',shift=true},1={vk='E',shift=true}}}
	app_process_keyboard(a,input)
	_ = app_drain_commands(a)
	testing.expect(t,len(doc.views)==1 && len(doc.selected)==4)
	for o,i in doc.objects {
		testing.expect(t,doc.selected[instr_object_id(o)] == (i==1 || i>=3))
	}
	cli(&s,"instr Clear_Selection")
	cli(&s,"instr Same_Type canvas")
	testing.expect(t,len(doc.selected)==0)
	cli(&s,"instr Visible")
	visible := app_selected_part_count(a)
	cli(&s,"instr Deselect")
	cli(&s,"instr Same_Type 3d")
	testing.expect(t,app_selected_part_count(a)==0)
	for _,i in doc.keys {
		if instr_visible(doc,app_get_snapshot(a),i) { a.selected_parts[i] = true; break }
	}
	a.ui.has_design_rect,a.ui.design_rect = true,{210,0,410,200}
	input.mouse_pos,input.keys[1].shift = {250,50},false
	app_process_keyboard(a,input)
	_ = app_drain_commands(a)
	testing.expect(t,visible>1 && app_selected_part_count(a)==visible)
}

@(test)
integration_printable_artwork :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/printable") { return }
	defer free_all(context.temp_allocator)
	defer app_destroy(&s.app)
	a := &s.app
	doc := &a.instr
	sp := &a.vector_space.str_pool
	test_cabinet_step(&s)
	cli(&s,"instr Page_Style Framed")
	cli(&s,"instr Select 1")
	cli(&s,"instr Property Scale 32")
	cli(&s,"instr Property Position_X 100")
	cli(&s,"instr Property Position_Y 103")
	cli(&s,"instr Duplicate")
	cli(&s,"instr Property Scale 32")
	cli(&s,"instr Property Position_X 207")
	cli(&s,"instr Property Position_Y 103")
	cli(&s,"instr Transform canvas Rotate 0 -25")
	cli(&s,"instr Artwork Repeat 90 90 180 172 4")
	cli(&s,"instr Artwork Completed 198 90 278 170")
	test_close_up(&s,307,83)
	cli(&s,"instr Property Frame_Shape Circle")
	cli(&s,"instr Property Badge Text")
	cli(&s,"instr Property Badge_Text 2")
	if !testing.expect(t,len(doc.objects)==3 && len(doc.views)==3) { return }
	camera := doc.views[2].camera
	for o in doc.objects[1:3] { doc.selected[instr_object_id(o)] = true }
	summary := property_summary(a,instr_marks(doc))
	testing.expect(t,summary.rows[.Border_Width].count==3 && summary.rows[.Border_Width].mixed)
	testing.expect(t,summary.rows[.Edge_Fade].count==2 && summary.rows[.Font].count==2 && summary.rows[.Italic].mixed)
	for k,i in summary.keys[:summary.count] {
		if i==0 { continue }
		prev := summary.keys[i-1]
		testing.expect(t,summary.rows[k].count<summary.rows[prev].count || summary.rows[k].count==summary.rows[prev].count && k>prev)
	}
	req := Property_Request{key=.Border_Width,text="$-0.5"}
	cursor := a.undo_cursor
	testing.expect(t,!app_execute_command(a,Cmd_Instr{action=.Property,property=&req}) && a.undo_cursor==cursor)
	req.text = "$+0.1"
	preview := property_resolve(a,&req,true)
	testing.expect(t,preview.valid && len(preview.objects)==2 && len(preview.frames)==1 && art_payload(doc.objects[1]).width==0.6)
	step(&s,Cmd_Instr{action=.Property,property=&req})
	testing.expect(t,art_payload(doc.objects[1]).width==0.7 && instr_inset(step_paint(a,doc.views[2])).width==0.55 && a.undo_cursor==cursor+1)
	step(&s,Cmd_Undo{})
	testing.expect(t,len(doc.objects)==3 && len(doc.views)==3 && art_payload(doc.objects[1]).width==0.6)
	step(&s,Cmd_Redo{})
	if !testing.expect(t,len(doc.objects)==3 && len(doc.views)==3) { return }
	ids := [3]u32{doc.objects[1].id,doc.objects[2].id,doc.views[2].id}
	cli(&s,fmt.tprintf("instr Property Border_Color FF1616 step-%d",ids[2]))
	cli(&s,fmt.tprintf("instr Property Font Arial %d step-%d",ids[0],ids[2]))
	cli(&s,fmt.tprintf("instr Property Edge_Fade 22 %d %d",ids[0],ids[1]))
	testing.expect(t,art_style(sp,step_paint(a,doc.views[2])).fade==0.70 && art_payload(doc.objects[2]).family==0)
	testing.expect(t,doc.views[2].camera==camera && doc.page_style==framed_page())
	testing.expect(t,!art_hit(&a.vector_space,doc.objects[1],{130,130},1))
	testing.expect(t,art_hit(&a.vector_space,doc.objects[1],{180,172},1))
	cli(&s,"instr Artwork Divider 75 72 113 78 186 78 254 67 380 67")
	cli(&s,"instr Artwork Step 189 131")
	cli(&s,"instr Artwork Step 289 131")
	cli(&s,"instr Artwork Motion 265 26 279 57")
	cli(&s,"instr Artwork Fragile 305 42")
	cli(&s,"instr Artwork Rotate 327 42")
	cli(&s,"instr Artwork Warning 350 42")
	cli(&s,"instr Fit")
	step(&s,Cmd_Save_Project{path="sample.plyp"})
	step(&s,Cmd_New_Project{})
	step(&s,Cmd_Load_Project{path="sample.plyp"})
	if !testing.expect(t,len(doc.objects)==10 && doc.page_style==framed_page()) { return }
	testing.expect(t,art_style(sp,step_paint(a,doc.views[2])).color==0x1ff1616 && len(art_points(sp,art_payload(doc.objects[3]).path))==5)
	cli(&s,"instr Select_Object 1")
	cli(&s,"instr Select_Object 2 add")
	cli(&s,fmt.tprintf("instr Select %d add",a.instr.views[len(a.instr.views)-1].id))
	step(&s,Cmd_Render_PNG{"canvas.png",1600,960,""})
	cli(&s,"instr_png page.png 150 1")
	cli(&s,"instr_pdf page.pdf 150 all")
	step(&s,Cmd_Open_Palette{kind=.Command})
	ui_text_input_set(&a.palette.input,"symbol")
	step(&s,Cmd_Render_PNG{"symbols.png",1440,900,""})
	step(&s,Cmd_Open_Palette{kind=.None})
	if !testing.expect(t,len(doc.thumbnails)>0) { return }
	for dpi in ([2]int{150,300}) {
		path := dpi==150 ? "page.png" : "proof.png"
		if dpi==300 { cli(&s,"instr_png proof.png 300 1") }
		bytes,err := os.read_entire_file(fmt.tprintf(".build/out/printable/%s",path),context.temp_allocator)
		if !testing.expect(t,err==nil) { return }
		w,h,channels: c.int
		image := stbi.load_from_memory(raw_data(bytes),c.int(len(bytes)),&w,&h,&channels,4)
		if !testing.expect(t,image!=nil) { return }
		defer stbi.image_free(image)
		// Both adjacent edges must fade into the label, with the opposite edges opaque.
		for edge in 0..<2 {
			prev := 256
			for d in ([3]f64{36,15,9}) {
				pt := Vec2_f64{180,172}
				pt[edge] -= d
				q := pt*(f64(dpi)/25.4)
				k := 4*(int(q.y)*int(w)+int(q.x))
				if !testing.expect(t,k+3 < int(w*h)*4) { return }
				alpha := int(image[k+3])
				testing.expect(t,image[k+1]>image[k] && alpha>0 && alpha<prev)
				if d==36 { testing.expect(t,alpha==255) }
				prev = alpha
			}
		}
	}
	// Insert locked front pages. The same style follows page 1 to page 7.
	for _ in 0..<6 {
		cli(&s,"instr Layout_Lock 1 on")
		cli(&s,"instr New_Step")
	}
	testing.expect(t,doc.pages==7 && doc.page_style==framed_page())
	cli(&s,"instr_pdf page-seven.pdf 150 7")
	cli(&s,"instr_png page-seven.png 150 7")
	cli(&s,"instr_pdf page-range.pdf 150 6-7")
}

when #config(ARTWORK_PROFILE,false) {
	@(test)
	profile_printable_artwork :: proc(t: ^testing.T) {
		a: App_State
		if !testing.expect(t,app_init(&a,true,0,nil,nil,".build/out",context.allocator)) { return }
		defer app_destroy(&a)
		defer free_all(context.temp_allocator)
		_ = app_execute_command(&a,Cmd_Load_Sample{"cabinet_v1"})
		_ = app_execute_command(&a,Cmd_Switch_Studio{.Instructions})
		if !testing.expect(t,render_init_headless(&a.renderer,1280,720,&a.ui.font)) { return }
		s := &a.instr
		s.board.zoom = 2
		s.maps_disabled = true
		o,_,_ := art_candidate(&a,{preset=.Completed,points={{20,20},{95,88}}})
		for n in ([3]int{1,10000,200000}) {
			s.board.zoom,s.board.pan = 2,{}
			clear(&s.selected)
			resize(&s.objects,n)
			s.next_object = u32(n)
			for &item,i in s.objects {
				item = o
				item.id = u32(i+1)
				item.pos += Vec2_f64{f64(i%500)*210,f64(i/500)*200}
				s.selected[instr_object_id(item)] = true
			}
			app_push_undo_snapshot(&a,false,instructions=true)
			start := timer_start()
			summary := property_summary(&a,instr_marks(s))
			elapsed := timer_elapsed_ms(start)
			start = timer_start()
			req := Property_Request{key=.Border_Width,text="$+0.1"}
			bulk := property_resolve(&a,&req,true)
			fmt.printf("n=%d summary %.4f ms (%d rows), plan %.4f ms (%d payload bytes)\n",n,elapsed,summary.count,timer_elapsed_ms(start),len(bulk.objects)*size_of(Property_Change))
			clear(&s.selected)
			s.selected[instr_object_id(s.objects[0])] = true
			s.property = {key=.Border_Width,stamp=property_stamp(&a),scrubbing=true}
			build,submit: f64
			for i in -3..<10 {
				free_all(context.temp_allocator)
				k3_frame_begin(&a.k3,a.allocator)
				ui_begin_frame(&a.ui,{viewport_w=1280,viewport_h=720})
				s.property.delta = f64(i)*0.01
				start = timer_start()
				area := Rect{0,0,1280,720}
				instr_canvas(&a,0,area)
				if i>=0 { build += timer_elapsed_ms(start) }
				scene := Render_Scene_Params{canvas=area,k3=&a.k3,ui_draw_list=&a.ui.draw_list}
				render_draw_frame(&a.renderer,&scene)
				if i>=0 { submit += timer_elapsed_ms(start) }
			}
			s.property = {}
			start = timer_start()
			ok := app_execute_command(&a,Cmd_Instr{action=.Property,property=&req})
			fmt.printf("one scrub mean build %.4f ms through submit %.4f ms, last upload %d B, commit %.4f ms ok=%v\n",build/10,submit/10,a.renderer.profile.vector_bytes+a.renderer.profile.stroke_bytes,timer_elapsed_ms(start),ok)
			start = timer_start()
			ok = app_execute_command(&a,Cmd_Undo{})
			fmt.printf("undo %.4f ms ok=%v\n",timer_elapsed_ms(start),ok)
			divider,_,_ := art_candidate(&a,{preset=.Divider,points={{20,20},{50,20},{95,60}}})
			divider.id = 1
			s.objects[0] = divider
			s.art_index.count = -1
			clear(&s.selected)
			s.selected[instr_object_id(divider)] = true
			s.board.zoom,s.board.pan = 2,{}
			_ = artwork_key(&a,VK_TAB,true)
			artwork_pointer(&a,{mouse_left_dn=true,mouse_pos={100,40}})
			build,submit = 0,0
			for i in -3..<10 {
				free_all(context.temp_allocator)
				k3_frame_begin(&a.k3,a.allocator)
				ui_begin_frame(&a.ui,{viewport_w=1280,viewport_h=720,mouse_pos={100,65+f32(i)},mouse_left=true})
				start = timer_start()
				area := Rect{0,0,1280,720}
				instr_canvas(&a,0,area)
				if i>=0 { build += timer_elapsed_ms(start) }
				scene := Render_Scene_Params{canvas=area,k3=&a.k3,ui_draw_list=&a.ui.draw_list}
				render_draw_frame(&a.renderer,&scene)
				if i>=0 { submit += timer_elapsed_ms(start) }
			}
			fmt.printf("bend build %.4f ms through submit %.4f ms, candidates %d, upload %d B, mesh views %d, bend y %.1f\n",build/10,submit/10,len(art_candidates(&a)),a.renderer.profile.vector_bytes+a.renderer.profile.stroke_bytes,a.renderer.profile.mesh_views,s.place.points[1].y)
			artwork_cancel(&a)
		}
	}
}

@(test)
integration_box_controls :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/box-controls") { return }
	defer free_all(context.temp_allocator)
	defer app_destroy(&s.app)
	a,d := &s.app,&s.app.instr
	test_cabinet_step(&s)
	cli(&s,"instr Artwork Repeat 100 80 148 108 4")
	cli(&s,"instr Property Scale 125")
	cli(&s,"instr Transform canvas Rotate 0 25")
	if !testing.expect(t,len(d.objects)==2) { return }
	base := d.objects[1]
	id := instr_object_id(base)
	center := instr_object_center(base)
	for axis in 0..<3 {
		step(&s,Cmd_Instr{action=.Transform,canvas=true,mode=.Scale,axis=u32(axis),delta={1.5,0,0}})
		o := d.objects[1]
		style := art_payload(base)
		if axis!=2 { style.size.x *= 1.5 }
		if axis!=1 { style.size.y *= 1.5 }
		expected := base
		art_pack(&a.vector_space.str_pool,&expected,style)
		testing.expect(t,o.text==expected.text && o.scale==base.scale && draw_len(instr_object_center(o)-center)<1e-8)
		step(&s,Cmd_Undo{})
		testing.expect(t,d.objects[1]==base && d.selected[id])
	}
	step(&s,Cmd_Render_PNG{"initial.png",1440,900,""})
	b := &d.board
	b.zoom = 5
	b.pan = Vec2_f64{f64(rect_width(b.rect)),f64(rect_height(b.rect))}/(2*f64(b.zoom))-center
	origin := Vec2{b.rect.x0,b.rect.y0}
	at := canvas_screen(origin,b.pan,b.zoom,center)
	artwork_test_frame(a,at)
	tab := UI_Input{key_count=1,keys={0={vk=VK_TAB,scan=15}}}
	artwork_test_frame(a,at,tab)
	if !testing.expect(t,d.place.edit==base.id && d.selected[id]) { return }
	testing.expect(t,render_save_png(&a.renderer,app_resolve_out_path(a,"edit.png"),""))
	before := a.undo_cursor
	for dir,i in BOX_HANDLES {
		h := art_payload(base).size/2
		start := canvas_screen(origin,b.pan,b.zoom,artwork_world_point(base,h*dir))+Vec2{2,-1}
		delta := Vec2_f64{6,4}*dir
		end := canvas_screen(origin,b.pan,b.zoom,artwork_world_point(base,h*dir+delta))+Vec2{2,-1}
		artwork_test_frame(a,start,{mouse_left_dn=true,mouse_left=true})
		artwork_test_frame(a,end,{mouse_left=true})
		if !testing.expect(t,d.place.handle==i+1 && d.objects[1]==base && d.selected[id]) { return }
		artwork_test_frame(a,end,{mouse_left_up=true})
		o := d.objects[1]
		if !testing.expect(t,d.place.edit==base.id && d.place.handle==0 && d.selected[id] && a.undo_cursor==before+1) { return }
		testing.expect(t,draw_len(art_payload(o).size-2*h-delta*dir)<1e-4)
		testing.expect(t,draw_len(artwork_world_point(o,-art_payload(o).size/2*dir)-artwork_world_point(base,-h*dir))<1e-4)
		artwork_test_frame(a,end,{key_count=1,keys={0={vk='Z',ctrl=true}}})
		if !testing.expect(t,d.objects[1]==base && d.place.edit==base.id && d.selected[id]) { return }
	}
	artwork_test_frame(a,at,{mouse_wheel=1,touch_pan={1,1}})
	start := canvas_screen(origin,b.pan,b.zoom,artwork_world_point(base,art_payload(base).size/2))
	artwork_test_frame(a,start,{mouse_left_dn=true,mouse_left=true})
	artwork_test_frame(a,at,{mouse_left=true})
	artwork_test_frame(a,at,{key_count=1,keys={0={vk=VK_ESCAPE}}})
	testing.expect(t,d.place.handle==0 && d.place.edit==base.id && d.objects[1]==base && a.undo_cursor==before)
	artwork_test_frame(a,start,tab)
	testing.expect(t,d.place.edit==0 && d.selected[id] && a.ui.cursor_kind==.Arrow)
	artwork_test_frame(a,start,{key_count=1,keys={0={vk='2',scan=3,shift=true}}})
	testing.expect(t,d.place.edit==base.id && d.selected[id])
	artwork_test_frame(a,start,{mouse_left_dn=true,mouse_left_up=true,mouse_left_travel={}})
	testing.expect(t,d.objects[1]==base && a.undo_cursor==before)
	artwork_test_frame(a,start,{mouse_left_dn=true,mouse_left=true})
	artwork_test_frame(a,{0,0},{mouse_left_up=true})
	testing.expect(t,d.place.handle==0 && d.selected[id] && d.objects[1]==base)
}

@(test)
integration_artwork_gestures :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/artwork-gestures") { return }
	defer free_all(context.temp_allocator)
	defer app_destroy(&s.app)
	a,d := &s.app,&s.app.instr
	test_cabinet_step(&s)
	d.board.rect,d.board.zoom,d.board.pan = {0,0,900,500},2,{}
	initial := a.undo_cursor
	a.draw.parts_only = true
	step(&s,Cmd_Instr{action=.Begin_Artwork,preset=.Motion})
	artwork_pointer(a,{mouse_left_dn=true,mouse_pos={80,130},ctrl=true})
	testing.expect(t,len(d.place.points)==1 && !a.draw.parts_only)
	artwork_pointer(a,{focus_lost=true})
	testing.expect(t,a.draw.parts_only && d.place.preset==.None && a.undo_cursor==initial && len(d.objects)==1)
	step(&s,Cmd_Instr{action=.Begin_Artwork,preset=.Divider})
	for pt in ([3]Vec2{{80,130},{210,130},{320,210}}) {
		artwork_pointer(a,{mouse_left_dn=true,mouse_pos=pt,ctrl=true})
	}
	_ = artwork_key(a,VK_BACK,true)
	artwork_pointer(a,{mouse_left_dn=true,mouse_pos={320,210},ctrl=true,shift=true})
	if !testing.expect(t,len(d.place.points)==3 && d.place.points[2].y==65) { return }
	app_process_keyboard(a,{key_count=1,keys={0={vk=VK_RETURN,scan=28}}})
	if !testing.expect(t,len(d.objects)==2 && a.undo_cursor==initial+1 && !a.draw.parts_only) { return }
	divider := d.objects[1]
	testing.expect(t,d.selected[instr_object_id(divider)] && d.place.preset==.None)
	for cancel in ([2]bool{true,false}) {
		testing.expect(t,artwork_key(a,VK_TAB,true))
		artwork_pointer(a,{mouse_left_dn=true,mouse_pos={210,130}})
		artwork_pointer(a,{mouse_left=true,mouse_pos={210,200}})
		testing.expect(t,d.objects[1]==divider)
		if cancel {
			_ = artwork_key(a,VK_ESCAPE,true)
			testing.expect(t,d.objects[1]==divider && d.place.preset==.None && a.undo_cursor==initial+1)
		} else {
			artwork_pointer(a,{mouse_left_up=true,mouse_pos={210,200}})
			testing.expect(t,d.objects[1].id==divider.id && d.objects[1]!=divider && a.undo_cursor==initial+2)
		}
	}
	bent := d.objects[1]
	step(&s,Cmd_Undo{})
	testing.expect(t,d.objects[1]==divider)
	step(&s,Cmd_Redo{})
	testing.expect(t,d.objects[1]==bent)
	cli(&s,"instr Select_Object 1")
	d.property = {key=.Divider_Width,stamp=property_stamp(a)}
	req := Property_Request{key=.Divider_Width,stamp=d.property.stamp,text="2"}
	cli(&s,"instr Select_Object 0")
	testing.expect(t,d.property.key==.None && !property_resolve(a,&req).valid)
	cli(&s,"instr Property Layout_Lock on")
	summary := property_summary(a,instr_marks(d))
	testing.expect(t,summary.rows[.Format].locked==1)
	req = {key=.Format,text="A4 portrait"}
	testing.expect(t,!app_execute_command(a,Cmd_Instr{action=.Property,property=&req}))
	cli(&s,"instr Page_Style Framed")
	step(&s,Cmd_Undo{})
	testing.expect(t,d.page_style=={})
	step(&s,Cmd_Redo{})
	testing.expect(t,d.page_style==framed_page())
	cli(&s,"instr Clear_Selection")
	step(&s,Cmd_Instr{action=.Begin_Artwork,preset=.Repeat})
	_ = artwork_key(a,'1',true)
	_ = artwork_key(a,'2',true)
	artwork_pointer(a,{mouse_left_dn=true,mouse_pos={80,130},ctrl=true})
	artwork_pointer(a,{mouse_left_up=true,mouse_pos={310,280},ctrl=true})
	if !testing.expect(t,len(d.objects)==3) { return }
	cli(&s,"instr Property Box_Type Completed")
	cli(&s,"instr Property Box_Type Repeat")
	testing.expect(t,art_label(art_payload(d.objects[2]),false,&a.vector_space.str_pool)=="×12")
	cursor := a.undo_cursor
	cli(&s,"instr Property Border_Width 0.6")
	testing.expect(t,a.undo_cursor==cursor)
}

@(test)
test_arrange_property_subsets :: proc(t: ^testing.T) {
	app: App_State
	if !testing.expect(t,app_init(&app,true,0)) { return }
	defer app_destroy(&app)
	defer free_all(context.temp_allocator)
	vs := &app.vector_space
	sheet := vs.items[0].id
	width := vs.items[0].size_mm.x
	if !testing.expect(t,app_execute_command(&app,Cmd_Add_Label{parent_id=sheet,text_height_mm=6,anchor=.Free})) { return }
	label := vs.selected_item
	i := vector_space_find_by_id(vs,label)
	if !testing.expect(t,i>=0 && app_execute_command(&app,Cmd_Select_Flat{sheet,true})) { return }
	cursor := app.undo_cursor
	testing.expect(t,app_execute_command(&app,Cmd_Edit_Selected{.Label_Height,"$ + 2"}))
	testing.expect(t,vs.items[i].text_height_mm==8 && vs.items[0].size_mm.x==width && app.undo_cursor==cursor+1)
	testing.expect(t,app_execute_command(&app,Cmd_Edit_Selected{.Sheet_W,"$ + 16"}))
	testing.expect(t,vs.items[i].text_height_mm==8 && vs.items[0].size_mm.x==width+16)
	testing.expect(t,app_execute_command(&app,Cmd_Undo{}))
	testing.expect(t,vs.items[0].size_mm.x==width && vs.items[i].text_height_mm==8)
	testing.expect(t,app_execute_command(&app,Cmd_Undo{}))
	testing.expect(t,vs.items[i].text_height_mm==6)
}

@(test)
integration_artwork_subsets :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/artwork-subsets") { return }
	defer free_all(context.temp_allocator)
	defer app_destroy(&s.app)
	a,d := &s.app,&s.app.instr
	vs := &a.vector_space
	test_cabinet_step(&s)
	test_close_up(&s,35,65)
	cli(&s,"instr Property Border_Color FF1616")
	cli(&s,"instr Property Border_Width 0")
	cli(&s,"instr Property Badge Text")
	cli(&s,"instr Property Badge_Text 17")
	camera := d.views[1].camera
	for shape in Step_Shape {
		cli(&s,fmt.tprintf("instr Property Frame_Shape %d",int(shape)))
		for badge in Badge_Type {
			cli(&s,fmt.tprintf("instr Property Badge %v",badge))
			for corner in Art_Corner {
				if badge!=.None { cli(&s,fmt.tprintf("instr Property Badge_Position %d",int(corner))) }
				o := step_paint(a,d.views[1])
				style := art_style(&vs.str_pool,o)
				testing.expect(t,d.views[1].camera==camera && style.width==0 && style.badge==badge)
				testing.expect(t,art_label(style,true,&vs.str_pool)=="17")
				testing.expect(t,(.Badge_Text in property_keys(o,style))==(badge==.Text))
				ink := ink_geometry(vs,o)
				if badge==.None { testing.expect(t,len(ink.runs)==0); break }
				testing.expect(t,len(ink.runs)>=3 && ink.runs[0].color==0x1ffffff && ink.runs[1].color==0x1ff1616)
				at,_ := ink_badge(o,style,nil)
				testing.expect(t,art_hit(vs,o,instr_object_center(o)+at,0.1))
			}
		}
	}
	for i in 0..<19 { cli(&s,fmt.tprintf("instr Artwork Completed %d 60 %d 140",100+i*10,180+i*10)) }
	original := make([]Instr_Object,len(d.objects),context.allocator)
	defer delete(original)
	copy(original,d.objects[:])
	first,middle,last := d.objects[1].id,d.objects[9].id,d.objects[19].id
	cli(&s,fmt.tprintf("instr Property Border_Width 1.8 %d %d %d %d",last,middle,first,last))
	testing.expect(t,app_execute_command(a,Cmd_Undo{}))
	for o,i in d.objects { testing.expect(t,o==original[i]) }
	testing.expect(t,app_execute_command(a,Cmd_Redo{}))
	for o,i in d.objects {
		if o.id==first || o.id==middle || o.id==last { testing.expect(t,art_payload(o).width==1.8) }
		else { testing.expect(t,o==original[i]) }
	}
	cli(&s,"instr Property Scale 25 step-1")
	testing.expect(t,d.views[0].scale==0.25)
	cli(&s,"instr Select 1")
	cli(&s,"instr Select_Object 2 add")
	cli(&s,"instr Fit_Box")
	v := d.views[0]
	testing.expect(t,d.objects[2].pos==v.pos-Vec2_f64{3,3} && art_payload(d.objects[2]).size==2*instr_half(v)+Vec2_f64{6,6})
	cli(&s,"instr Property Edge_Fade 0")
	testing.expect(t,len(ink_geometry(vs,d.objects[2]).strips)==0)
	cli(&s,"instr Artwork Step 80 80")
	d.board.rect,d.board.pan,d.board.zoom = {0,0,900,500},{},2
	if !testing.expect(t,artwork_key(a,VK_TAB,true)) { return }
	artwork_pointer(a,{mouse_left_dn=true,mouse_pos={155.6,182}})
	artwork_pointer(a,{mouse_left_up=true,mouse_pos={155.6,202}})
	testing.expect(t,art_payload(d.objects[len(d.objects)-1]).size.y==32)
}
