package main

import "core:fmt"
import "core:net"
import "core:thread"
import win "core:sys/windows"
import "core:os"
import "core:strings"
import "core:testing"

test_id_projection :: proc(vs: ^Vector_Space_State,tabs,engraved: bool) -> u32 {
	// A narrow tip and a 12 x 3 mm tip along the lower edge in Arrange.
	pts := [?]Vec2_f64{{0,3},{2,3},{2,0},{4,0},{4,3},{12,3},{12,0},{24,0},{24,3},{30,3},{30,24},{0,24}}
	segs: [len(pts)+3]Packed_Proj_Seg
	for p,i in pts { segs[i].p0,segs[i].p1 = p,pts[(i+1)%len(pts)] }
	if tabs { segs[2].is_tab,segs[6].is_tab = 3,1 }
	loops := [?]Packed_Proj_Loop{{is_outer=1,seg_count=len(pts)},
		{seg_start=len(pts),seg_count=1,is_slot=1},{seg_start=len(pts)+1,seg_count=1},
		{seg_start=len(pts)+2,seg_count=1,layer=u8(Proj_Layer.Engrave)}}
	for j in 0..<3 {
		segs[len(pts)+j] = {kind=u8(Proj_Seg_Kind.Circle),center={5+f64(j)*10,12},radius=2}
	}
	n := 2+int(engraved)
	return proj_pool_intern_packed(&vs.proj_pool,1,{},{max={30,24}},loops[:n+1],segs[:len(pts)+n],nil,nil)
}

test_id_copy :: proc(vs: ^Vector_Space_State,proj,group: u32,pos: Vec2_f64,rot := 0.0) {
	vs.next_item_id += 1
	append(&vs.items,Flat_Item{kind=.Part,id=vs.next_item_id,parent_id=FLAT_ITEM_NONE,part_group_id=group,
	                           proj_id=proj,pos_mm=pos,rot_deg=rot,host_sheet_id=FLAT_ITEM_NONE})
}

@(test)
test_attached_label_transform_preview :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,1)) { return }
	defer app_destroy(&app)
	vs := &app.vector_space
	test_id_copy(vs,test_id_projection(vs,true,false),1,{80,60},90)
	vector_space_recompute_ids(vs)
	app_push_undo_snapshot(&app,true)
	if !testing.expect(t,app_execute_command(&app,Cmd_Place_IDs{}) && len(vs.items)==4) { return }
	testing.expect(t,app_execute_command(&app,Cmd_Select_Flat{flat_id=vs.items[3].id}))
	center := flat_item_world_center_mm(vs,&vs.items[3])
	input := UI_Input{key_count=1,mouse_pos={900,350}}
	input.keys[0] = {vk='S'}
	app_process_keyboard(&app,input)
	if !testing.expect(t,app.scaling_text && app.vec_transform_active) { return }
	app_cancel_vector_transform(&app)
	vr := app_vector_rect_or_default(&app)
	testing.expect(t,app_execute_command(&app,Cmd_Preview_Spacing{
		start_px=vector_mm_to_screen(vs,vr,center+Vec2_f64{100,0}),
		end_px=vector_mm_to_screen(vs,vr,center+Vec2_f64{200,0}),
	}))
	app_confirm_vector_transform(&app)
	testing.expect(t,abs(vs.items[3].text_height_mm-5)<1e-4)
	testing.expect(t,draw_len(flat_item_world_center_mm(vs,&vs.items[3])-center)<1e-6)
	testing.expect(t,app_execute_command(&app,Cmd_Undo{}) && vs.items[3].text_height_mm==2.5)
	testing.expect(t,app_execute_command(&app,Cmd_Redo{}))
	for mode in ([]Vec_Transform_Mode{.Move,.Rotate}) {
		it := &vs.items[3]
		base := flat_item_world_center_mm(vs,it)
		first := artwork_sources(vs,&app)[1].art_nodes[0].position
		app_begin_vector_transform(&app,{},mode=mode)
		app.vec_rot_pivot_mm = base+Vec2_f64{10,5}
		app.preview = {gpu_active=true,kind=.Move,delta_mm={11,-5}}
		expected := base+app.preview.delta_mm
		if mode==.Rotate {
			app.preview = {gpu_active=true,kind=.Rotate,pivot_mm=app.vec_rot_pivot_mm,angle_deg=30}
			expected = canvas_rotate(base,app.preview.pivot_mm,app.preview.angle_deg)
		}
		pos,angle := flat_item_world_pose(vs,it,preview=&app)
		point := artwork_sources(vs,&app)[1].art_nodes[0].position
		testing.expect(t,draw_len(point-expected-rotate_vec2_cw_deg(first-base,app.preview.angle_deg))<1e-6)
		testing.expect(t,draw_len(pos+flat_item_local_size_mm(vs,it)*0.5-expected)<1e-6)
		testing.expect(t,draw_len(flat_item_world_center_mm(vs,it)-base)<1e-6)
		app_confirm_vector_transform(&app)
		final_pos,final_angle := flat_item_world_pose(vs,&vs.items[3])
		testing.expect(t,draw_len(artwork_sources(vs,&app)[1].art_nodes[0].position-point)<1e-6)
		testing.expect(t,draw_len(final_pos-pos)<1e-6 && abs(final_angle-angle)<1e-6)
	}
}

@(test)
test_part_id_placement :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,1)) { return }
	defer app_destroy(&app)
	vs := &app.vector_space
	proj := test_id_projection(vs,true,true)
	for i in 0..<4 { test_id_copy(vs,proj,u32(i+1),{20+60*f64(i),25},90*f64(i)) }
	test_id_copy(vs,test_id_projection(vs,false,false),5,{20,100})
	test_id_copy(vs,test_id_projection(vs,false,true),6,{80,100})
	test_id_copy(vs,test_id_projection(vs,false,false),7,{205,100})
	test_id_copy(vs,proj,1,{140,100})
	// Engraved lettering on the material makes this a lower-left placement.
	vs.next_item_id += 1
	append(&vs.items,Flat_Item{kind=.Label,id=vs.next_item_id,parent_id=FLAT_ITEM_NONE,
	                           name_str_id=str_pool_intern(&vs.str_pool,"B"),pos_mm={210,105},
	                           text_height_mm=3,label_operation=u8(Proj_Layer.Engrave)+1})
	vector_space_recompute_ids(vs)
	app_push_undo_snapshot(&app,true)
	n := len(vs.items)
	_ = parts_list_rows(&app,nil)
	testing.expect_value(t,len(app.parts_list.unlabeled),7)
	if !testing.expect(t,headless_exec_line(&app,1,"place_part_ids") && len(vs.items)==n+7) { return }
	_ = parts_list_rows(&app,nil)
	testing.expect_value(t,len(app.parts_list.unlabeled),0)
	for &it,j in vs.items[n:] {
		parent := &vs.items[j+2]
		testing.expect_value(t,it.parent_id,parent.id)
		testing.expect_value(t,it.text_height_mm,f64(2.5))
		testing.expect(t,label_layer(&it)==.Score && it.computed_id==parent.computed_id)
		if j<4 {
			testing.expect(t,draw_len(it.pos_mm-Vec2_f64{3,10.5})<1e-6 && abs(it.rot_deg)<1e-6)
			_,angle := flat_item_world_pose(vs,&it)
			testing.expect(t,abs(normalize_deg_180(angle-90*f64(j)))<1e-6)
		} else if j==4 {
			p := flat_item_world_center_mm(vs,&it)
			testing.expect(t,part_contour_hit(vs,parent,{p,p},true))
		} else { testing.expect(t,it.pos_mm.y>13 && it.pos_mm.x< -8) }
	}
	cursor := app.undo_cursor
	testing.expect(t,app_execute_command(&app,Cmd_Place_IDs{}) && len(vs.items)==n+7 && app.undo_cursor==cursor)
	testing.expect(t,app_execute_command(&app,Cmd_Undo{}) && len(vs.items)==n)
	_ = parts_list_rows(&app,nil)
	testing.expect_value(t,len(app.parts_list.unlabeled),7)
	testing.expect(t,app_execute_command(&app,Cmd_Redo{}) && len(vs.items)==n+7)
}

@(test)
test_part_id_center_fallback :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,1)) { return }
	defer app_destroy(&app)
	vs := &app.vector_space
	// No usable tab, engraving on the face, and no waste around the part.
	vs.items[0].size_mm = {30,24}
	test_id_copy(vs,test_id_projection(vs,false,true),1,{})
	vector_space_recompute_ids(vs)
	app_push_undo_snapshot(&app,true)
	n := len(vs.items)
	if !testing.expect(t,app_execute_command(&app,Cmd_Place_IDs{}) && len(vs.items)==n+1) { return }
	label := &vs.items[n]
	testing.expect(t,label.parent_id==vs.items[n-1].id && label.pos_mm=={} && label.text_height_mm==2.5)
	testing.expect(t,app_execute_command(&app,Cmd_Place_IDs{}) && len(vs.items)==n+1)
	testing.expect(t,app_execute_command(&app,Cmd_Undo{}) && len(vs.items)==n)
	testing.expect(t,app_execute_command(&app,Cmd_Redo{}) && len(vs.items)==n+1)
}

@(test)
test_label_flat_projection :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,1)) { return }
	defer app_destroy(&app)
	vs,k := &app.vector_space,&app.k3
	proj := test_id_projection(vs,true,false)
	test_id_copy(vs,proj,1,{20,20})
	test_id_copy(vs,proj,1,{90,20},90)
	vector_space_recompute_ids(vs)
	app_push_undo_snapshot(&app,true)
	if !testing.expect(t,app_execute_command(&app,Cmd_Place_IDs{}) && len(vs.items)==5) { return }
	vs.zoom = 2
	prepare :: proc(a: ^App_State) {
		k3_frame_begin(&a.k3,a.allocator)
		k3_prepare(a,{0,0,1200,800})
	}
	prepare(&app)
	if !testing.expect(t,len(k.refs)>0 && len(k.ranges)==2) { return }
	testing.expect(t,k.ranges[0].own[0].lines>0 && k.ranges[1].own[0].lines==0)
	testing.expect(t,k.ranges[1].all[0].lines==k.ranges[0].own[0].lines)
	testing.expect(t,len(k.handles)==0)
	projected := 0
	for piece in path_display(vs) {
		if piece.target!=3 { continue }
		projected+=1
		if projected>1 { continue }
		point := draw_eval(piece.curve,0.5)
		idx,target := arrange_pick_artwork(&app,point)
		if !testing.expect(t,idx>=0 && target==3) { return }
		testing.expect(t,draw_len(draw_snap(vs,point)-point)<1e-6)
		testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Frame_Source,index=idx}))
		testing.expect(t,vs.items[4].selected && vs.selected_item==vs.items[4].id)
	}
	if !testing.expect(t,projected>0) { return }
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Layer,layer=.Engrave}))
	testing.expect(t,app_execute_command(&app,Cmd_Format_Text{family="Segoe UI"}))
	prepare(&app)
	testing.expect(t,len(k.refs)>0 && k.paths[0].filled)
	testing.expect(t,app_execute_command(&app,Cmd_Translate_Selected_Flats{delta_mm={0,60}}))
	prepare(&app)
	testing.expect(t,len(k.refs)==0 && len(k.paths)>0)
	testing.expect(t,app_execute_command(&app,Cmd_Undo{}))
	prepare(&app)
	testing.expect(t,len(k.refs)>0 && len(vs.items)==5)
	testing.expect(t,app_execute_command(&app,Cmd_Select_Flat{flat_id=vs.items[2].id}))
	testing.expect(t,app_execute_command(&app,Cmd_Duplicate_Selected_Flats{}))
	testing.expect(t,len(vs.items)==6 && vs.label_count==2)
}

@(test)
test_text_as_artwork :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,1)) { return }
	defer app_destroy(&app)
	vs := &app.vector_space
	for cmd in ([]Command{Cmd_Draw{action=.Layer,layer=.Engrave},Cmd_Draw{action=.Tool,tool=.Text},
	                      Cmd_Draw{action=.Point,p={20,20},free=true},Cmd_Format_Text{content="O",family="Stroke"}}) {
		if !testing.expect(t,app_execute_command(&app,cmd)) { return }
	}
	source := artwork_sources(vs)[1]
	if !testing.expect(t,source!=nil && len(source.contours.paths)==1) { return }
	testing.expect(t,source.curves[0].layer==.Engrave && !source.contours.paths[0].closed)
	testing.expect(t,app_execute_command(&app,Cmd_Format_Text{family="Segoe UI"}))
	source = artwork_sources(vs)[1]
	testing.expect(t,len(source.contours.paths)==2)
	for path in source.contours.paths { testing.expect(t,path.closed) }
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Auto_Select,filter=.Nodes}))
	testing.expect(t,vector_space_selected_count(vs)==0 && len(vs.curves)==0)
}

@(test)
test_part_id_surface_projection :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,1)) { return }
	defer app_destroy(&app)
	vs := &app.vector_space
	for cmd in ([]Command{Cmd_Load_Sample{"fusion_v1"},Cmd_Select_Part{2,false},Cmd_Send_Flat{},
	                      Cmd_Set_Flat_Transform{3,{30,30},0},Cmd_Place_IDs{}}) {
		if !testing.expect(t,app_execute_command(&app,cmd)) { return }
	}
	if !testing.expect(t,len(vs.items)==4 && len(vs.curves)==0) { return }
	snap := app_get_snapshot(&app)
	p := Render_Scene_Params{has_design_rect=true}
	score_refresh(&app,snap,&p)
	if !testing.expect(t,len(p.score_vertices)>0 && p.score_fill_count==0) { return }
	initial := make([]Edge_Vertex,len(p.score_vertices),context.temp_allocator)
	copy(initial,p.score_vertices)
	counts: [3]int
	for v in initial {
		bid := v.flags & 0x7fffffff
		if !testing.expect(t,bid==1 || bid==2) { return }
		counts[bid] += 1
		testing.expect(t,v.edge_id==SCORE_3D && abs(v.pos.z-12)<0.001)
	}
	testing.expect(t,counts[1]==counts[2])
	// A rigid move in Arrange must leave the ID at the same point on the model.
	testing.expect(t,app_execute_command(&app,Cmd_Set_Flat_Transform{3,{70,70},90}))
	p = {has_design_rect=true}
	score_refresh(&app,snap,&p)
	if !testing.expect_value(t,len(p.score_vertices),len(initial)) { return }
	for v,i in p.score_vertices {
		testing.expect(t,abs(v.pos.x-initial[i].pos.x)<0.001 && abs(v.pos.y-initial[i].pos.y)<0.001)
	}
	testing.expect(t,app_execute_command(&app,Cmd_Select_Flat{flat_id=vs.items[3].id}))
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Layer,layer=.Engrave}))
	p = {has_design_rect=true}
	score_refresh(&app,snap,&p)
	testing.expect(t,len(p.score_vertices)>0 && p.score_fill_count==0)
	for v in p.score_vertices { testing.expect(t,v.edge_id==ENGRAVE_3D) }
	testing.expect(t,app_execute_command(&app,Cmd_Format_Text{family="Segoe UI"}))
	p = {has_design_rect=true}
	score_refresh(&app,snap,&p)
	testing.expect(t,p.score_fill_count>0)
	job := &app.scores
	job.gpu_mode = true
	lane_run_inline(score_worker,job)
	testing.expect(t,len(job.gpu_parts)>0 && job.gpu_parts[0].fill_count>0)
	score_commit_live(job,snap.generation)
	// Text in sheet waste remains editable but must leave no surface marking.
	testing.expect(t,app_execute_command(&app,Cmd_Translate_Selected_Flats{delta_mm={150,0}}))
	p = {has_design_rect=true}
	score_refresh(&app,snap,&p)
	testing.expect(t,len(p.score_vertices)==0 && p.score_fill_count==0 && len(vs.items)==4)
}

@(test)
test_combined_sheet_export :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,1)) { return }
	defer app_destroy(&app)
	vs := &app.vector_space
	_,_ = vector_space_add_sheet(vs,{150,120},{320,0},true)
	proj := test_id_projection(vs,true,true)
	test_id_copy(vs,proj,1,{20,20})
	test_id_copy(vs,proj,1,{340,20})
	test_id_copy(vs,proj,2,{500,0})
	vs.next_item_id += 1
	append(&vs.curves,art_from_draw(vs,{a={70,80},b={72,80},layer=.Cut},vs.next_item_id))
	vector_space_recompute_ids(vs)
	app_push_undo_snapshot(&app,true)
	for cmd in ([]string{"place_part_ids","export_config new My Laser","export_config map scores 09",
		"export_config map labels 07","export_config map artwork_cut T2","export_config map sheets 00","export_all_sheets ids_all.svg",
		"export_config layer 00 kerf -0.075","export_config layer 00 tabsEnabled 1",
		"export_config layer 00 limitMaxTabs 1","export_config layer 00 tabCountMax 6",
		"export_config layer 04 tabsEnabled 1","export_config layer 04 tabsUseSpacing 0",
		"export_config layer 04 tabCount 3","export_config layer 02 LPI 127",
		"export_config layer 02 crossHatch 1","export_lightburn ids_all.lbrn2"}) {
		if !testing.expect(t,headless_exec_line(&app,1,cmd),cmd) { return }
	}
	// An open cut mapped to Fill must leave the previous export intact.
	testing.expect(t,headless_exec_line(&app,1,"export_config map artwork_cut 02"))
	testing.expect(t,!app_execute_command(&app,Cmd_Export_Sheets{path="ids_all.lbrn2",format=.LightBurn}))
	native,e := os.read_entire_file(app_resolve_out_path(&app,"ids_all.lbrn2"),context.temp_allocator)
	if !testing.expect(t,e==nil) { return }
	xml := string(native)
	for token in ([]string{"<kerf Value=\"-0.075\"","<tabsUseSpacing Value=\"1\"","<tabCountMax Value=\"6\"",
		"<tabsUseSpacing Value=\"0\"","<tabCount Value=\"3\"","<interval Value=\"0.2\"","<crossHatch Value=\"1\"",
		"CutIndex=\"31\"","<doOutput Value=\"0\"","CutIndex=\"7\"","V35.138888889 261.050000000","V355.138888889 261.050000000"}) {
		testing.expect(t,strings.contains(xml,token),token)
	}
	testing.expect(t,strings.count(xml,"<index Value=\"0\"")==1)
	testing.expect(t,headless_exec_line(&app,1,"export_config map artwork_cut T2"))
	data,err := os.read_entire_file(app_resolve_out_path(&app,"ids_all.svg"),context.temp_allocator)
	if !testing.expect(t,err==nil) { return }
	svg := string(data)
	testing.expect(t,strings.count(svg,"data-kind=\"sheet\"")==2 && strings.count(svg,"data-kind=\"part\"")==2)
	// Both copies receive the same A stroke, translated by the sheet spacing.
	for x in ([]string{"35.138889","355.138889"}) {
		testing.expect(t,strings.count(svg,fmt.tprintf("M %s 43.750000",x))==1)
	}
	testing.expect(t,len(vs.curves)==1 && len(vs.items)==9)
	testing.expect(t,app_execute_command(&app,Cmd_Select_Flat{flat_id=vs.items[5].id}))
	testing.expect(t,headless_exec_line(&app,1,"export_selection_dxf ids-receiver.dxf"))
	receiver,receiver_error := os.read_entire_file(app_resolve_out_path(&app,"ids-receiver.dxf"),context.temp_allocator)
	testing.expect(t,receiver_error==nil && strings.contains(string(receiver),"\nSCORE\n62\n3\n"))
	for token in ([]string{"470.000000mm","stroke=\"#000000\"","stroke=\"#FF00FF\"","stroke=\"#0C96D9\"",
	                       "stroke=\"#D0D000\"","stroke=\"#FF8000\"","fill=\"#FF0000\""}) {
		testing.expect(t,strings.contains(svg,token),token)
	}
	label := len(vs.items)-2
	if !testing.expect(t,app_execute_command(&app,Cmd_Select_Flat{flat_id=vs.items[label].id})) { return }
	testing.expect(t,headless_exec_line(&app,1,"draw engrave") && label_layer(&vs.items[label])==.Engrave)
	testing.expect(t,app_execute_command(&app,Cmd_Undo{}) && label_layer(&vs.items[label])==.Score)
	testing.expect(t,app_execute_command(&app,Cmd_Redo{}) && label_layer(&vs.items[label])==.Engrave)
	testing.expect(t,headless_exec_line(&app,1,"save_project ids-layer.plyp"))
	testing.expect(t,headless_exec_line(&app,1,"load_project ids-layer.plyp"))
	testing.expect(t,label_layer(&vs.items[label]) == .Engrave)
	testing.expect(t,headless_exec_line(&app,1,"draw font Segoe UI"))
	testing.expect(t,headless_exec_line(&app,1,"export_all_sheets ids-engraved.svg"))
	engraved,read_error := os.read_entire_file(app_resolve_out_path(&app,"ids-engraved.svg"),context.temp_allocator)
	testing.expect(t,read_error==nil)
	left,right := 0,0
	for line in strings.split(string(engraved),"\n",context.temp_allocator) {
		if !strings.contains(line,"data-layer=\"ENGRAVE\"") || !strings.contains(line,"Z\"") { continue }
		if strings.contains(line,"d=\"M 35") { right+=1 } else { left+=1 }
	}
	testing.expect(t,left>0 && left==right)
	testing.expect(t,headless_exec_line(&app,1,"draw cut"))
	dxf,ok := export_vector_space_dxf(vs)
	testing.expect(t,ok && strings.contains(dxf,"\nARTWORK_CUT\n"))
	// Crossing a sheet edge must not replace the last valid file with a partial cut.
	vs.next_item_id += 1
	append(&vs.curves,art_from_draw(vs,{a={300,80},b={310,80},layer=.Cut},vs.next_item_id))
	vector_space_recompute_ids(vs)
	testing.expect(t,!app_execute_command(&app,Cmd_Export_Sheets{path="ids_all.svg"}))
	unchanged,_ := os.read_entire_file(app_resolve_out_path(&app,"ids_all.svg"),context.temp_allocator)
	testing.expect(t,string(unchanged)==svg)
	testing.expect(t,strings.contains(app_get_status(&app),"sheet boundaries"))
}

@(test)
test_lightburn_settings :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	s,d := Export_Settings_IO{selected=2},Export_Settings_IO{}
	s.presets,d.presets = make([dynamic]Export_Preset,context.temp_allocator),make([dynamic]Export_Preset,context.temp_allocator)
	for i in 0..<32 {
		p := Export_Preset{colors=LIGHTBURN_DEFAULT}
		panel: Export_Panel
		p.layers[2] = lb_layer(&panel,2)
		p.layers[2][.kerf] = -0.075
		p.colors[.Labels] = u8(31-i)
		p.colors[.Scores] = u8(i)
		p.count = copy(p.name[:],transmute([]u8)fmt.tprintf("Laser %d",i))
		append(&s.presets,p)
	}
	if !testing.expect(t,export_settings_decode(&d,export_settings_encode(&s)) && len(d.presets)==32) { return }
	testing.expect_value(t,d.selected,s.selected)
	for p,i in d.presets { testing.expect(t,p == s.presets[i]) }
	clear(&d.presets)
	if !testing.expect(t,export_settings_decode(&d,"1T1000405090203\tLegacy\n") && len(d.presets)==1) { return }
	testing.expect(t,d.presets[0].colors[.Labels]==9 && export_name(&d.presets[0])=="Legacy")
}

// Opt in independently of correctness tests. Keep the geometry constant as
// copy count grows, then edit one scored label on the populated sheet.
when #config(ITEM_PROFILE,false) {
	@(test)
	test_profile_part_ids :: proc(t: ^testing.T) {
		for n in ([3]int{1,10000,200000}) {
			app: App_State
			if !app_init(&app,true,1) { return }
			defer app_destroy(&app)
			vs := &app.vector_space
			vs.items[0].size_mm = {20000,15000}
			proj := test_id_projection(vs,true,false)
			reserve(&vs.items,n+2)
			for i in 0..<n {
				test_id_copy(vs,proj,u32(1+i%100),{10+38*f64(i%500),10+32*f64(i/500)})
			}
			vector_space_recompute_ids(vs)
			app_push_undo_snapshot(&app,true)
			free_all(context.temp_allocator)
			start := timer_start()
			placed := app_execute_command(&app,Cmd_Place_IDs{})
			ms := timer_elapsed_ms(start)
			_ = app_execute_command(&app,Cmd_Select_Flat{flat_id=vs.items[len(vs.items)-1].id})
			start = timer_start()
			edited := app_execute_command(&app,Cmd_Draw{action=.Layer,layer=.Engrave})
			edit_ms := timer_elapsed_ms(start)
			last := &app.undo_stack[app.undo_cursor]
			free_all(context.temp_allocator)
			start = timer_start()
			saved := app_execute_command(&app,Cmd_Export_Sheets{path="ids-profile.svg"})
			fmt.println(n,"parts",vs.label_count-1,"IDs",placed,ms,"ms, layer",edited,edit_ms,
			            "ms, undo slots",len(last.slots),"deltas",len(last.deltas),"SVG",saved,timer_elapsed_ms(start),"ms")
			free_all(context.temp_allocator)
		}
	}
}

@(test)
test_export_panel_controls :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,1)) { return }
	defer app_destroy(&app)
	app.exports.loaded = true
	id,_,_ := panel_find_view(app.panels,.Inspector)
	testing.expect(t,app_execute_command(&app,Cmd_Open_View{panel_id=id,view_kind=.Export}))
	click :: proc(t: ^testing.T,app: ^App_State,key: string) {
		ev := UI_Input{viewport_w=1440,viewport_h=900,dt=0.016}
		app_build_ui(app,ev,nil)
		box := ui_box_lookup_or_create(&app.ui,fnv64a_str(key))
		if !testing.expect(t,box.last_frame_index==app.ui.frame_index && rect_width(box.rect)>0,key) { return }
		ev.mouse_pos = rect_center(box.rect)
		ev.mouse_left,ev.mouse_left_dn = true,true
		app_build_ui(app,ev,nil)
		ev.mouse_left,ev.mouse_left_dn,ev.mouse_left_up = false,false,true
		app_build_ui(app,ev,nil)
		_ = app_drain_commands(app)
	}
	click(t,&app,fmt.tprintf("new_cfg_%d",id))
	testing.expect(t,app_active_modal(&app)==.Text_Export_Name)
	ui_text_input_set(&app.exports.input,"My laser")
	app_process_keyboard(&app,{key_count=1,keys={0={vk=VK_RETURN}}})
	_ = app_drain_commands(&app)
	testing.expect_value(t,app.exports.selected,1)
	click(t,&app,fmt.tprintf("map_%d_5",id))
	testing.expect_value(t,app.exports.menu,5)
	click(t,&app,fmt.tprintf("chip_%d_5_31",id))
	testing.expect(t,export_colors(&app.exports)[.Scores]==31 && app.exports.menu==0)
	click(t,&app,fmt.tprintf("cfg_%d",id))
	click(t,&app,fmt.tprintf("preset_%d_0",id))
	testing.expect(t,export_colors(&app.exports)==LIGHTBURN_DEFAULT)
	click(t,&app,fmt.tprintf("layer_%d_0",id))
	click(t,&app,fmt.tprintf("lb_%d_0_kerf",id))
	ui_text_input_set(&app.exports.input,"-0.12")
	app_process_keyboard(&app,{key_count=1,keys={0={vk=VK_RETURN}}})
	_ = app_drain_commands(&app)
	testing.expect(t,app.exports.selected==2 && lb_layer(&app.exports,0)[.kerf]==-0.12)
	for cmd in ([]string{"export_config layer 00 fill 1","export_config map outlines 14",
		"export_config new Copy","export_config map outlines 00","export_config layer 00 fill 0"}) {
		testing.expect(t,headless_exec_line(&app,1,cmd),cmd)
	}
	layer := lb_layer(&app.exports,0)
	testing.expect(t,layer[.kerf]==-0.12 && layer[.fill]==0)
	testing.expect(t,app.exports.presets[1].layers[0][.fill]==1)
}

@(test)
test_artwork_placement_and_mixed_layer :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,1)) { return }
	defer app_destroy(&app)
	vs := &app.vector_space
	proj := test_id_projection(vs,false,false)
	test_id_copy(vs,proj,1,{20,20})
	test_id_copy(vs,proj,2,{75,20})
	for i in 0..<2 {
		vs.next_item_id += 1
		x := 30+55*f64(i)
		append(&vs.curves,art_from_draw(vs,{a={x,28},b={x+4,28},layer=i==0 ? .Engrave : .Score},vs.next_item_id))
	}
	vector_space_recompute_ids(vs)
	app_push_undo_snapshot(&app,true)
	n := len(vs.items)
	if !testing.expect(t,app_execute_command(&app,Cmd_Place_IDs{}) && len(vs.items)==n+2) { return }
	testing.expect(t,vs.items[n].pos_mm.y>13 && abs(vs.items[n+1].pos_mm.y)<10)
	testing.expect(t,app_execute_command(&app,Cmd_Select_Flat{flat_id=vs.items[n].id}))
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Select,index=1,additive=true}))
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Layer,layer=.Cut}))
	testing.expect(t,label_layer(&vs.items[n])==.Cut && label_layer(&vs.items[n+1])==.Score && vs.curves[1].layer==.Cut)
	testing.expect(t,app_execute_command(&app,Cmd_Undo{}))
	testing.expect(t,label_layer(&vs.items[n])==.Score && vs.curves[1].layer==.Score)
}

@(test)
test_instruction_export_panel :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,1)) { return }
	defer app_destroy(&app)
	testing.expect(t,app_execute_command(&app,Cmd_Switch_Studio{.Instructions}))
	id,_,found := panel_find_view(app.panels,.Export)
	if !testing.expect(t,found) { return }
	testing.expect(t,app_execute_command(&app,Cmd_Open_View{panel_id=id,view_kind=.Export}))
	s := &app.instr
	instr_add_page(s)
	instr_add_page(s)
	instr_flow_pages(s)
	_,page := instr_export_pages(s)
	testing.expect_value(t,page,u32(0))
	s.selected[instr_object_id(s.objects[1])] = true
	ev := UI_Input{viewport_w=1440,viewport_h=900,dt=0.016}
	app_build_ui(&app,ev,nil)
	box := ui_box_lookup_or_create(&app.ui,fnv64a_str(fmt.tprintf("print_%d_2_600",id)))
	if !testing.expect(t,box.last_frame_index==app.ui.frame_index && rect_width(box.rect)>0) { return }
	ev.mouse_pos = rect_center(box.rect)
	ev.mouse_left,ev.mouse_left_dn = true,true
	app_build_ui(&app,ev,nil)
	ev.mouse_left,ev.mouse_left_dn,ev.mouse_left_up = false,false,true
	app_build_ui(&app,ev,nil)
	for cmd in app.cmd_queue {
		if png,ok := cmd.(Cmd_Instr_PNG); ok {
			testing.expect(t,png.page==2 && png.dpi==600)
			return
		}
	}
	testing.expect(t,false,"Expected a PNG export for the selected page")
}

@(test)
test_lightburn_udp :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	Stub :: struct { socket: net.UDP_Socket, reply: string, valid: bool }
	server :: proc(th: ^thread.Thread) {
		s := cast(^Stub)th.data
		for expected in ([2]string{"PING","LOADFILE:C:/Local path/Лист.lbrn2"}) {
			buf: [256]u8
			n,peer,e := net.recv_udp(s.socket,buf[:])
			if e!=nil || string(buf[:n])!=expected { return }
			reply := expected=="PING" ? "OK" : s.reply
			if reply!="" { _,_ = net.send_udp(s.socket,transmute([]u8)reply,peer) }
		}
		s.valid = true
	}
	socket,err := net.make_bound_udp_socket(net.IP4_Loopback,39840)
	if !testing.expect(t,err==nil) { return }
	defer net.close(socket)
	ms := i32(2000)
	if !testing.expect(t,win.setsockopt(win.SOCKET(socket),win.SOL_SOCKET,win.SO_RCVTIMEO,&ms,4)==0) { return }
	for reply in ([]string{"OK","!","?",""}) {
		s := Stub{socket=socket,reply=reply}
		th := thread.create(server)
		th.data = &s
		thread.start(th)
		result := lb_send("C:/Local path/Лист.lbrn2",39840,300)
		thread.join(th)
		thread.destroy(th)
		testing.expect(t,s.valid && (result=="")==(reply=="OK"),result)
	}
}

@(test)
test_lightburn_curves :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,1)) { return }
	defer app_destroy(&app)
	vs := &app.vector_space
	proj := test_id_projection(vs,true,true)
	test_id_copy(vs,proj,1,{20,20})
	test_id_copy(vs,proj,1,{120,20},90)
	// A bound fill extends past the left edge and covers a circular slot.
	outer,_ := draw_construct({count=1,tool=.Rectangle,mode=1,layer=.Engrave,p={-20,-6}},{-5,6},{})
	for &c in outer { c.group = 1 }
	path_insert(vs,outer[:],false)
	path_insert(vs,[]Draw_Curve{
		{kind=.Cubic,layer=.Score,a={60,60},u={61,57},v={66,59},b={68,64}},
		{kind=.Arc,layer=.Score,a={90,90},b={80,100},u={80,90},v={1.5707963267948966,0}},
	},false)
	vector_space_recompute_ids(vs)
	if !testing.expect(t,headless_exec_line(&app,1,"export_lightburn curves.lbrn2")) { return }
	data,e := os.read_entire_file(app_resolve_out_path(&app,"curves.lbrn2"),context.temp_allocator)
	xml := string(data)
	testing.expect(t,e==nil && strings.count(xml,"CutIndex=\"4\"")==2)
	testing.expect(t,strings.count(xml,"Type=\"Path\" CutIndex=\"2\"")==2)
	testing.expect(t,strings.count(xml,"Type=\"Ellipse\" CutIndex=\"2\"")==4)
	testing.expect(t,strings.contains(xml,"V20.000000000 278.800000000") && strings.contains(xml,"V141.000000000 287.800000000"))
	for token in ([]string{"V60.000000000 244.800000000c0x61.000000000c0y247.800000000",
		"c1x66.000000000c1y245.800000000","B0 1B1 2B2 3B3 4","V80.000000000 204.800000000",
		"135.000000000 282.800000000","<CutSetting type=\"Tool\">","<interval Value=\"0.1\""}) {
		testing.expect(t,strings.contains(xml,token),token)
	}
}
