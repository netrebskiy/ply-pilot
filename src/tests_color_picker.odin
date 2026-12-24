package main

import "core:fmt"
import "core:testing"

@(test)
test_inspector_color_popup :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	a: App_State
	if !testing.expect(t,app_init(&a,true,1)) { return }
	defer app_destroy(&a)
	frame :: proc(app: ^App_State,input: UI_Input) {
		ev := input
		ev.viewport_w,ev.viewport_h,ev.dt = 1280,720,0.016
		app_gui_frame(app,ev)
	}
	open :: proc(app: ^App_State,name: string) {
		frame(app,{})
		frame(app,{})
		panel,_,_ := panel_find_view(app.panels,.Inspector)
		key := fnv64a_str(fmt.tprintf("appearance_%s_%d",name,panel))
		row := ui_box_lookup_or_create(&app.ui,key).rect
		pos := Vec2{row.x1-15,rect_center(row).y}
		frame(app,{mouse_pos=pos,mouse_left_dn=true,mouse_left=true})
		frame(app,{mouse_pos=pos,mouse_left_up=true})
	}
	testing.expect(t,app_execute_command(&a,Cmd_Load_Sample{"cabinet_v1"}))
	testing.expect(t,app_execute_command(&a,Cmd_Select_Part{0,false}))
	open(&a,"Engraving")
	if !testing.expect(t,a.instr.editing_color) { return }
	wheel_key := fnv64a_str("color_wheel")
	ink := rect_center(ui_box_lookup_or_create(&a.ui,wheel_key).rect)
	frame(&a,{mouse_pos=ink,mouse_left_dn=true,mouse_left=true})
	frame(&a,{mouse_pos=ink,mouse_left_up=true})
	testing.expect(t,a.instr.editing_color && a.color_picker.changed)
	frame(&a,{key_count=1,keys={0={vk=VK_ESCAPE}}})
	testing.expect(t,!a.instr.editing_color && a.instr.plates[0].axis.w==0)

	testing.expect(t,app_execute_command(&a,Cmd_Switch_Studio{.Instructions}))
	testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.New_Step}))
	testing.expect(t,app_execute_command(&a,Cmd_Select_Part{0,false}))
	testing.expect(t,app_execute_command(&a,Cmd_Instr{action=.Color,text="FF0000"}))
	open(&a,"Part color")
	if !testing.expect(t,a.instr.editing_color) { return }
	undo := a.undo_cursor
	wheel := ui_box_lookup_or_create(&a.ui,wheel_key).rect
	center := rect_center(wheel)
	r := rect_width(wheel)*0.46
	frame(&a,{mouse_pos=center-Vec2{0,r},mouse_left_dn=true,mouse_left=true})
	if !testing.expect(t,a.instr.editing_color,"Wheel press closed the popup") { return }
	green := center+Vec2{0.8660254,0.5}*r
	frame(&a,{mouse_pos=green,mouse_left=true})
	testing.expect_value(t,instr_tile(&a,0,{},true).poses[0].offset.w,f32(0x00ff00))
	testing.expect_value(t,instr_tile(&a,0,{}).poses[0].offset.w,f32(0xff0000))
	frame(&a,{mouse_pos=green,mouse_left_up=true})
	testing.expect_value(t,ui_text_input_str(&a.instr.note),"#00FF00")
	frame(&a,{mouse_pos=center,mouse_left_dn=true,mouse_left=true})
	frame(&a,{mouse_pos=center,mouse_left_up=true})
	testing.expect_value(t,ui_text_input_str(&a.instr.note),"#55AA55")
	// At magenta the black vertex is below center and the white vertex is top right.
	hue := center-Vec2{0.8660254,0.5}*r
	frame(&a,{mouse_pos=hue,mouse_left_dn=true,mouse_left=true})
	frame(&a,{mouse_pos=hue,mouse_left_up=true})
	magenta := center-Vec2{0.8660254,0.5}*(rect_width(wheel)*0.41)
	frame(&a,{mouse_pos=magenta,mouse_left_dn=true,mouse_left=true})
	testing.expect_value(t,ui_text_input_str(&a.instr.note),"#FF00FF")
	frame(&a,{mouse_pos=center+Vec2{0,r},mouse_left_up=true})
	testing.expect_value(t,ui_text_input_str(&a.instr.note),"#000000")
	frame(&a,{key_count=1,keys={0={vk=VK_ESCAPE}}})
	testing.expect(t,!a.instr.editing_color && a.undo_cursor == undo)
	testing.expect_value(t,instr_tile(&a,0,{}).poses[0].offset.w,f32(0xff0000))

	open(&a,"Part color")
	swatch := ui_box_lookup_or_create(&a.ui,fnv64a_str("swatch_3085B2")).rect
	hex := ui_box_lookup_or_create(&a.ui,fnv64a_str("color_field_6")).rect
	testing.expect(t,swatch.y0 > hex.y1)
	frame(&a,{mouse_pos=rect_center(swatch),mouse_left_dn=true,mouse_left=true})
	frame(&a,{mouse_pos=rect_center(swatch),mouse_left_up=true})
	testing.expect(t,!a.instr.editing_color && a.undo_cursor==undo+1)
	testing.expect_value(t,instr_tile(&a,0,{}).poses[0].offset.w,f32(0x3085b2))
	testing.expect(t,app_execute_command(&a,Cmd_Undo{}))
	testing.expect_value(t,instr_tile(&a,0,{}).poses[0].offset.w,f32(0xff0000))

	open(&a,"Engraving")
	if !testing.expect(t,a.instr.editing_color) { return }
	for ch in "#808080" { frame(&a,{key_count=1,keys={0={char_rune=ch}}}) }
	fields := [?]string{"color_field_2","color_field_3"}
	for field,i in fields {
		box := ui_box_lookup_or_create(&a.ui,fnv64a_str(field))
		pos := Vec2{box.rect.x0+4,box.rect.y0+4}
		frame(&a,{mouse_pos=pos,mouse_left_dn=true,mouse_left=true})
		frame(&a,{mouse_pos=pos,mouse_left=true})
		frame(&a,{mouse_pos=pos,mouse_left_up=true})
		for ch in (i==0 ? "100" : "0") { frame(&a,{key_count=1,keys={0={char_rune=ch}}}) }
	}
	testing.expect_value(t,ui_text_input_str(&a.instr.note),"#00FFFF")
	frame(&a,{mouse_pos={20,500},mouse_left_dn=true})
	testing.expect(t,!a.instr.editing_color && a.undo_cursor==undo+1)
	testing.expect_value(t,transmute(u32)a.instr.plates[0].axis.w,u32(0x100ffff))
	testing.expect(t,app_execute_command(&a,Cmd_Undo{}))
	testing.expect(t,a.instr.plates[0].axis.w==0)
}

