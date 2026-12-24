package main

import "core:fmt"
import "core:mem"

PAGE_GAP_MM :: 5.0
PAGE_AXIS_MM :: 200.0 // Keep the first booklet page at the canvas origin.

instr_page_heading :: proc(app: ^App_State,o: Instr_Object,r: Rect) -> (string,Rect) {
	title := fmt.tprintf("Page %d%s",o.page,o.layout_locked ? " · Layout locked" : "")
	w := ui_measure_text(&app.ui.font,title).x
	b := &app.instr.board
	if b.wrapped || o.page == 1 || b.zoom*PAGE_GAP_MM >= 22 {
		return title,{r.x0,r.y0-20,r.x0+w,r.y0}
	}
	if r.x0-w-6 < b.rect.x0 {
		title = fmt.tprintf("%d",o.page)
		w = ui_measure_text(&app.ui.font,title).x
	}
	return title,{r.x0-w-6,r.y0,r.x0,r.y0+20}
}

instr_cancel_page_insert :: proc(s: ^Instr_State) {
	if s.inserting_page && s.insert_overview {
		s.board.wrapped,s.board.pan,s.board.zoom = true,s.insert_pan,s.insert_zoom
	}
	s.inserting_page,s.insert_overview = false,false
}

// Page records are always in print order, interleaved with artwork.
// Shift each attached object once, including the stored leader reference.
instr_flow_pages :: proc(s: ^Instr_State) {
	if s.pages == 0 || int(s.pages) > len(s.objects) { return }
	delta: []Vec2_f64
	y := f64(0)
	for &o in s.objects {
		if o.kind != .Page { continue }
		if o.page == 0 || o.page > s.pages || o.format > .Letter_Portrait { return }
		size := instr_paper(o.format)
		pos := Vec2_f64{PAGE_AXIS_MM-size.x/2,y}
		y += size.y+PAGE_GAP_MM
		if o.pos == pos { continue }
		if delta == nil { delta = make([]Vec2_f64,int(s.pages)+1,context.temp_allocator) }
		delta[o.page],o.pos = pos-o.pos,pos
	}
	if delta == nil { return }
	for &v in s.views {
		if v.page > 0 && v.page <= s.pages { v.pos += delta[v.page] }
	}
	for &o in s.objects {
		if o.kind == .Page || o.page == 0 || o.page > s.pages { continue }
		d := delta[o.page]
		if d == {} { continue }
		o.pos += d
		if o.kind == .Callout {
			x := instr_callout(o)
			x.parent_center += d
			mem.copy(&o.text[0],&x,size_of(x))
		}
	}
	s.indexed,s.art_index.count = -1,-1
	s.object_edits = nil
}

instr_blank_page :: proc(app: ^App_State,number: u32) -> bool {
	s := &app.instr
	if number == 0 || number > s.pages+1 { return false }
	format,grid := Instr_Format.Booklet,Instr_Grid.Four
	if source := instr_page(s,max(1,number-1)); source != nil {
		format,grid = source.format,source.grid
	}
	if !page_style_fits(s.page_style,format) { return false }
	property_cancel(app)
	instr_insert_page(s,number,format,grid,false,nil)
	s.inserting_page,s.manual_scope,s.step_scope,s.leader = false,false,false,0
	clear(&s.selected)
	page := instr_page(s,number)
	s.selected[instr_object_id(page^)] = true
	b := &s.board
	if b.zoom > 0 && rect_width(b.rect)>0 {
		r := instr_position(b,page.pos,Vec2(instr_paper(format)))
		if !rect_contains(b.rect,rect_center(r)) {
			canvas_navigate(&b.pan,&b.zoom,rect_center(b.rect)-rect_center(r),0,{})
		}
	}
	app_set_status(app,"Inserted page %d of %d",number,s.pages)
	return true
}

// The upper and lower halves of each page target the adjacent gaps.
instr_page_gap :: proc(app: ^App_State,m: Vec2) -> (number: u32,line: Rect) {
	s := &app.instr
	b := &s.board
	pages := art_index(app).pages
	if len(pages)==0 { return 1,{} }
	y := canvas_world({b.rect.x0,b.rect.y0},b.pan,b.zoom,m).y
	lo,hi := 0,len(pages)
	for lo < hi {
		i := (lo+hi)/2
		p := s.objects[pages[i]]
		if y < p.pos.y+instr_paper(p.format).y/2 { hi = i } else { lo = i+1 }
	}
	p := s.objects[pages[max(0,lo-1)]]
	size := instr_paper(p.format)
	at := p.pos
	at.y += lo==0 ? -PAGE_GAP_MM/2 : size.y+PAGE_GAP_MM/2
	return u32(lo+1),instr_position(b,at,{f32(size.x),0})
}

instr_page_pointer :: proc(app: ^App_State,input: UI_Input) {
	s := &app.instr
	if input.focus_lost || input.mouse_right_dn {
		instr_cancel_page_insert(s)
		return
	}
	if !input.mouse_left_dn || app_is_overlay_modal(app) || app.ui.mouse_over_ui || !rect_contains(s.board.rect,input.mouse_pos) { return }
	n,_ := instr_page_gap(app,input.mouse_pos)
	_ = app_execute_command(app,Cmd_Instr{action=.Insert_Page,id=n})
}

instr_page_preview :: proc(app: ^App_State) {
	ui := &app.ui
	area := app.instr.board.rect
	m := ui.input.mouse_pos
	if !rect_contains(area,m) || ui.mouse_over_ui { return }
	n,r := instr_page_gap(app,m)
	color := ui_theme_color(ui,.Selection_Outline)
	overlay_line(app,area,{r.x0,r.y0},{r.x1,r.y0},color,3)
	y := clamp(r.y0-26,area.y0+2,area.y1-22)
	x := max(area.x0+2,min(m.x+10,area.x1-150))
	ui_push_quad(&ui.draw_list,{rect={x,y,x+146,y+21},clip_rect={area.x0,area.y0,area.x1,area.y1},color=0xff252525,corner_radius=3})
	ui_emit_text(ui,fmt.tprintf("+ Insert page %d",n),{x+6,y+2},0xffffffff,area)
}
