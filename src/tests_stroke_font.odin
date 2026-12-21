package main

import "core:math"
import "core:strings"
import "core:testing"

@(test)
test_stroke_round_geometry :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	for ch in "0235689BCDGJOPQRSUabcdefghjlmnopqrstuy" {
		letter := [1]u8{u8(ch)}
		proj := build_stroke_label_proj(string(letter[:]),9,context.temp_allocator)
		round := false
		for lp in proj.loops {
			testing.expect(t,lp.is_open)
			for seg,i in lp.segments {
				if i > 0 { testing.expect(t,seg.p0 == lp.segments[i-1].p1) }
				if seg.kind == .Line { continue }
				round = true
				testing.expect(t,seg.kind == .Arc || seg.kind == .Circle)
				testing.expect(t,math.abs(draw_len(seg.p1-seg.center)-seg.radius)<1e-10)
				c := label_sheet_curve(seg,{10,20},37,proj.bbox)
				testing.expect(t,draw_valid(c) && draw_len(draw_eval(c,1)-c.b)<1e-9)
			}
		}
		testing.expect(t,round)
	}
	for font in 1 ..= 3 {
		proj := build_stroke_label_proj("08Oo",9,context.temp_allocator,u8(font))
		for lp in proj.loops { for seg in lp.segments { testing.expect(t,seg.kind == .Line) } }
	}
}

@(test)
test_stroke_round_text_export :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,1)) { return }
	defer app_destroy(&app)
	vs := &app.vector_space
	for cmd in ([]Command{Cmd_Draw{action=.Layer,layer=.Engrave},Cmd_Draw{action=.Tool,tool=.Text},
	                      Cmd_Draw{action=.Point,p={20,20},free=true},Cmd_Format_Text{content="O8\no",family="Stroke"},
	                      Cmd_Edit_Selected{.Label_Height,"9"},Cmd_Format_Text{mask=TEXT_ALIGN_MASK,value=TEXT_CENTER}}) {
		if !testing.expect(t,app_execute_command(&app,cmd)) { return }
	}
	it := selected_text(&app)
	if !testing.expect(t,it!=nil) { return }
	proj := vector_space_get_label_proj(vs,it)
	preview := text_scale_preview(proj,2)
	last := preview.loops[len(preview.loops)-1].segments[0]
	testing.expect(t,last.kind == .Circle && last.radius == 5)
	testing.expect(t,math.abs(last.center.x-proj.bbox.max.x)<1e-9 && last.center.y == -17.5)
	testing.expect(t,app_execute_command(&app,Cmd_Set_Flat_Transform{it.id,{25,25},90}))
	g := artwork_sources(vs)[1]
	if !testing.expect(t,g!=nil && len(g.contours.paths)==4) { return }
	for path in g.contours.paths { testing.expect(t,!path.closed) }
	box,ok := flat_item_world_bbox_mm(vs,selected_text(&app))
	testing.expect(t,ok && math.abs(box.max.x-box.min.x-20.25)<1e-9 && math.abs(box.max.y-box.min.y-13.3)<1e-9)
	dxf,exported := export_vector_space_dxf(vs)
	testing.expect(t,exported && strings.count(dxf,"\nCIRCLE\n8\nENGRAVE\n")==3 && strings.count(dxf,"\nARC\n8\nENGRAVE\n")==2)
	testing.expect(t,app_execute_command(&app,Cmd_Copy_SVG{selection_only=true}))
	svg := app.headless_clipboard
	testing.expect(t,strings.count(svg," A ")==8 && !strings.contains(svg," Z"))
}
