package main

import "core:math"
import "core:testing"

@(test)
integration_canvas_item_guides :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/canvas_items") { return }
	a := &s.app
	defer free_all(context.temp_allocator)
	defer app_destroy(a)
	frame :: proc(a: ^App_State,p: Vec2,ev := UI_Input{}) {
		input := ev
		input.viewport_w,input.viewport_h,input.dt,input.mouse_pos = 1440,860,0.016,p
		app_gui_frame(a,input)
	}
	key :: proc(a: ^App_State,p: Vec2,k: u32) {
		frame(a,p,{key_count=1,keys={0={vk=k}}})
	}
	save :: proc(a: ^App_State,t: ^testing.T,name: string) {
		testing.expect(t,render_save_png(&a.renderer,app_resolve_out_path(a,name),""))
	}
	step(&s,Cmd_Load_Sample{"cabinet_v1"})
	step(&s,Cmd_Render_PNG{"arrange.png",1440,860,""})
	step(&s,Cmd_Switch_Studio{.Instructions})
	step(&s,Cmd_Instr{action=.New_Step})
	doc := &a.instr
	c := &doc.board
	frame(a,{})
	frame(a,{})
	// A displaced cubic whose local frame is well outside the visible curve.
	step(&s,Cmd_Instr{action=.Arrow,keep=true,delta={45,35,0}})
	if !testing.expect(t,len(doc.objects) == 2) { return }
	points := [4]Vec2{{180,5},{180,65},{275,-28},{275,22}}
	for i in ([4]u32{0,3,1,2}) {
		p := points[i]
		step(&s,Cmd_Instr{action=.Arrow_Point,id=1,axis=i,delta={p.x,p.y,0}})
	}
	frame(a,{})
	before := doc.objects[1]
	shape := instr_arrow(before)
	for &p in shape.points { p = instr_arrow_world(before,p) }
	b := draw_bounds(instr_arrow_curve(shape))
	center := (b.min+b.max)*0.5
	screen := canvas_screen({c.rect.x0,c.rect.y0},c.pan,c.zoom,center)
	start,end := screen+Vec2{68,0},screen+Vec2{0,68}
	frame(a,start)
	save(a,t,"selected.png")
	key(a,start,'R')
	frame(a,end)
	testing.expect(t,doc.edit.canvas && doc.edit.mode == .Rotate && doc.objects[1] == before)
	testing.expect(t,draw_len(a.vec_rot_pivot_mm-center) < 1e-7 && math.abs(doc.edit.placement.delta.angle_deg-90) < 0.01)
	save(a,t,"rotate.png")
	key(a,end,VK_RETURN)
	after := doc.objects[1]
	for p,i in shape.points {
		actual := instr_arrow_world(after,instr_arrow(after).points[i])
		testing.expect(t,draw_len(actual-canvas_rotate(p,center,90)) < 1e-5)
	}
	step(&s,Cmd_Undo{})
	testing.expect_value(t,doc.objects[1],before)
	step(&s,Cmd_Instr{action=.Select_Object,id=1})
	key(a,screen,'G')
	frame(a,screen+Vec2{47,49},{shift=true})
	testing.expect(t,doc.edit.mode == .Move && doc.edit.offset.x > 0 && math.abs(doc.edit.offset.x-doc.edit.offset.y) < 1e-5)
	save(a,t,"move.png")
	key(a,screen,VK_ESCAPE)
	testing.expect(t,doc.objects[1] == before)
	// R during G keeps the moved pivot still. Releasing R resumes G
	// without a jump, and one undo restores both changes.
	key(a,start,'G')
	delta := Vec2{19,17}
	frame(a,start+delta)
	frame(a,start+delta,{r_held=true})
	frame(a,end+delta,{r_held=true})
	testing.expect(t,doc.edit.turning && math.abs(doc.edit.placement.delta.angle_deg-90) < 0.01)
	frame(a,end+delta)
	testing.expect(t,!doc.edit.turning && doc.objects[1] == before)
	key(a,end+delta,VK_RETURN)
	combined := doc.objects[1]
	for p,i in shape.points {
		actual := instr_arrow_world(combined,instr_arrow(combined).points[i])
		testing.expect(t,draw_len(actual-canvas_rotate(p,center,90)-Vec2_f64(delta)/f64(c.zoom)) < 1e-5)
	}
	step(&s,Cmd_Undo{})
	testing.expect_value(t,doc.objects[1],before)
	step(&s,Cmd_Instr{action=.Select_Object,id=1})
	key(a,start,'R')
	mid := canvas_screen({c.rect.x0,c.rect.y0},c.pan,c.zoom,(shape.points[0]+shape.points[3])*0.5)
	frame(a,mid,{a_held=true})
	testing.expect(t,a.vec_rot_align.active && a.vec_rot_align.has_edge && a.vec_rot_align.target_horiz)
	save(a,t,"edge.png")
	frame(a,mid)
	testing.expect(t,!a.vec_rot_align.active)
	frame(a,mid,{mouse_left_dn=true,mouse_left=true})
	frame(a,mid,{mouse_left_up=true})
	aligned := doc.objects[1]
	pts := instr_arrow(aligned).points
	testing.expect(t,math.abs(instr_arrow_world(aligned,pts[0]).y-instr_arrow_world(aligned,pts[3]).y) < 1e-5)
	step(&s,Cmd_Undo{})
	testing.expect_value(t,doc.objects[1],before)
	step(&s,Cmd_Instr{action=.Select_Object,id=1})
	// The explicit pivot overrides the curve center until cancel.
	key(a,start,'R')
	key(a,start,'C')
	tail := canvas_screen({c.rect.x0,c.rect.y0},c.pan,c.zoom,shape.points[0])
	frame(a,tail,{mouse_left_dn=true,mouse_left=true})
	frame(a,tail+Vec2{40,0},{mouse_left_up=true})
	frame(a,tail+Vec2{0,40})
	testing.expect(t,a.vec_snap.stage == .Pivot && draw_len(a.vec_rot_pivot_mm-shape.points[0]) < 1e-5)
	pivoted := before
	instr_place_object(doc.edit.placement,&pivoted)
	testing.expect(t,draw_len(instr_arrow_world(pivoted,instr_arrow(pivoted).points[0])-shape.points[0]) < 1e-5)
	save(a,t,"pivot.png")
	key(a,tail,VK_ESCAPE)
	key(a,start,'G')
	key(a,start,'Q')
	testing.expect(t,math.abs(doc.edit.offset.x-68/f64(c.zoom)) < 1e-4)
	key(a,start,'F')
	testing.expect(t,doc.edit.placement.delta.angle_deg == 180)
	key(a,start,VK_ESCAPE)
	testing.expect(t,doc.objects[1] == before)
	step(&s,Cmd_Instr{action=.Select,id=doc.views[0].id,add=true})
	key(a,screen,'A')
	frame(a,end,{e_held=true})
	testing.expect(t,doc.edit.placement.align == .Center_H)
	save(a,t,"align.png")
	key(a,end,VK_RETURN)
	testing.expect(t,math.abs(instr_object_center(doc.objects[1]).y-(doc.views[0].pos+instr_half(doc.views[0])).y) < 1e-5)
	step(&s,Cmd_Undo{})
	testing.expect_value(t,doc.objects[1],before)
}
