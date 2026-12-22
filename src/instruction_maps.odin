package main

import "core:fmt"
import "core:math"
import "core:slice"

// A map belongs to a page and an Arrange sheet, independent of both display
// numbers. Only edits are saved. The contours and first-use list remain derived.
Instr_Map_Style :: struct {
	key: u64,
	offset: Vec2_f64,
	scale: f64,
	no_tab,no_outlines,hidden: bool,
}

instr_map_id :: proc(page_id,sheet: u32) -> u64 {
	return (u64(page_id)+1)<<32 | u64(sheet)
}

instr_map_parent :: proc(key: u64) -> u64 { return (1<<32) | ((key>>32)-1) }

instr_is_map :: proc(id: u64) -> bool { return id>>32 > 1 }

instr_map_valid :: proc(x: Instr_Map_Style) -> bool {
	return instr_is_map(x.key) && x.scale >= 0.1 && x.scale <= 5 &&
	       math.abs(x.offset.x) <= 1e7 && math.abs(x.offset.y) <= 1e7
}

instr_map_style :: proc(s: ^Instr_State,key: u64) -> Instr_Map_Style {
	if i,ok := s.usage.styles[key]; ok { return s.map_styles[i] }
	return {key=key,scale=1}
}

instr_set_map :: proc(s: ^Instr_State,x: Instr_Map_Style) {
	if !instr_map_valid(x) || x == instr_map_style(s,x.key) { return }
	if i,ok := s.usage.styles[x.key]; ok {
		if x == (Instr_Map_Style{key=x.key,scale=1}) {
			unordered_remove(&s.map_styles,i)
			delete_key(&s.usage.styles,x.key)
			if i < len(s.map_styles) { s.usage.styles[s.map_styles[i].key] = i }
		} else { s.map_styles[i] = x }
	} else {
		s.usage.styles[x.key] = len(s.map_styles)
		append(&s.map_styles,x)
	}
	s.changed = true
}

instr_map_report :: proc(app: ^App_State) {
	instr_resolve_maps(app)
	count := 0
	for p,i in app.instr.usage.pages {
		if i != 0 { count += len(p.sheets) }
	}
	app_set_status(app,"%d automatic sheet maps · %d unresolved placements",count,app.instr.usage.missing)
}

instr_clear_map_marks :: proc(s: ^Instr_State) {
	n := 0
	for d,i in s.details {
		if d.kind == .Used { continue }
		if s.rope_edit == i+1 { s.rope_edit = n+1 }
		s.details[n] = d
		n += 1
	}
	resize(&s.details,n)
	s.manual_maps = false
}

instr_set_maps :: proc(s: ^Instr_State,action: Instr_Action) {
	disabled := action != .Enable_Maps
	if action == .Delete_Maps {
		s.changed = s.manual_maps || len(s.map_styles) > 0 || s.map_percent != 100
		s.map_percent = 100
		if s.manual_maps { instr_clear_map_marks(s) }
		clear(&s.map_styles)
	}
	if s.maps_disabled == disabled && !s.changed { return }
	for id in s.selected { if instr_is_map(id) { delete_key(&s.selected,id) } }
	s.maps_disabled,s.changed = disabled,true
	s.usage.mapped,s.usage.valid = false,false
	instr_clear_maps(&s.usage)
}

instr_map_command :: proc(app: ^App_State,c: Cmd_Instr) -> bool {
	s := &app.instr
	if s.maps_disabled { return false }
	if c.action == .Map_Size {
		if !(c.delta.x >= 10 && c.delta.x <= 500) { return false }
		s.changed = s.map_percent != c.delta.x
		s.map_percent = c.delta.x
		return true
	}
	instr_resolve_maps(app)
	if c.action == .Select_Map {
		if c.id == 0 || c.id > s.pages || app.draw.parts_only { return false }
		m := &s.usage.pages[c.id]
		if c.axis == 0 || int(c.axis) > len(m.sheets) { return false }
		key := m.sheets[c.axis-1].key
		if instr_map_style(s,key).hidden { return false }
		if !c.add {
			if c.keep && s.selected[key] { return true }
			clear(&s.selected)
		}
		if s.selected[key] { delete_key(&s.selected,key) } else { s.selected[key] = true }
		return true
	}
	if c.action == .Restore_Maps {
		for i := len(s.map_styles)-1; i >= 0; i -= 1 {
			x := s.map_styles[i]
			if x.hidden { x.hidden = false; instr_set_map(s,x) }
		}
		return true
	}
	found := false
	for key in s.selected {
		if !instr_is_map(key) { continue }
		x := instr_map_style(s,key)
		#partial switch c.action {
		case .Map_Tab: x.no_tab = !x.no_tab
		case .Map_Outlines: x.no_outlines = !x.no_outlines
		case .Map_Scale: x.scale = f64(c.delta.x)/100
		case .Reset_Map: x = {key=key,scale=1}
		case: return false
		}
		if !instr_map_valid(x) { return false }
		instr_set_map(s,x)
		found = true
	}
	return found
}

instr_map_inspector :: proc(app: ^App_State,panel: u32) -> bool {
	s,ui := &app.instr,&app.ui
	if len(s.selected) != 1 { return false }
	for key in s.selected {
		if !instr_is_map(key) { return false }
		instr_resolve_maps(app)
		if !s.selected[key] { return false }
		x := instr_map_style(s,key)
		idx := vector_space_find_by_id(&app.vector_space,u32(key))
		if idx < 0 { return false }
		buf: [2]u8
		ui_section_header(ui,"sheet_map","SHEET MAP","")
		insp_kv_row(ui,"###map_sheet","Sheet",sheet_rank_to_str(app.vector_space.items[idx].sheet_rank,&buf))
		insp_kv_row(ui,"###map_source","Parts",s.manual_maps ? "Manual" : "Automatic")
		insp_field_row(app,panel,0,.Map_Size,"All maps (%)")
		_ = ui_label(ui,"Selected map",true)
		row := ui_make_box(ui,"###map_sizes",{})
		row.pref_size = {ui_pct(1,0),ui_children_sum(1)}
		row.child_layout_axis = .X
		ui_push_parent(ui,row)
		for pct in ([4]int{50,75,100,125}) {
			btn := ui_icon_button(ui,fmt.tprintf("%d%%###map_scale_%d",pct,pct),.None,x.scale*100 == f64(pct),false,false)
			if btn.clicked { app_push_command(app,Cmd_Instr{action=.Map_Scale,delta={f32(pct),0,0}}) }
		}
		ui_pop_parent(ui)
		if insp_checkbox(ui,"###map_tab",!x.no_tab,label="Sheet letter") { app_push_command(app,Cmd_Instr{action=.Map_Tab}) }
		if insp_checkbox(ui,"###map_outlines",!x.no_outlines,label="Other part outlines") { app_push_command(app,Cmd_Instr{action=.Map_Outlines}) }
		_ = ui_label(ui,"G · Move map    X · Hide",true)
		return true
	}
	return false
}

// Use the same local transform for picking, publication, and canvas previews.
// The first four lines are always the sheet frame.
Instr_Map_Frame :: struct {
	pos,size,translation: Vec2_f64,
	scale: f64,
	no_tab,no_outlines,hidden: bool,
}

instr_map_frame :: proc(s: ^Instr_State,sh: Instr_Sheet,preview_percent: f32 = 0) -> Instr_Map_Frame {
	x := instr_map_style(s,sh.key)
	size := sh.dim
	if !x.no_tab { size.x += sh.tab.x; size.y = max(size.y,sh.tab.y) }
	// Scale the packed group around the paper margin. Keep manual offsets
	// in page millimeters and reuse the original contours and GPU spans.
	percent := preview_percent > 0 ? preview_percent : s.map_percent
	group := min(f64(percent)/100,sh.max_scale)
	margin := Vec2_f64{4,4}
	pos := margin+(sh.corner-margin)*group+x.offset
	scale := group*x.scale
	return {pos,size*scale,pos-sh.corner*scale,scale,x.no_tab,x.no_outlines,x.hidden}
}

instr_map_rect :: proc(c: ^Instr_Canvas,f: Instr_Map_Frame,page: Vec2_f64) -> Rect {
	return instr_position(c,page+f.pos,Vec2(f.size))
}

// Back to front. Keep the original index for selection and stored styles.
// Upper sheets cover lower ones so their bottom-right tabs remain exposed.
Instr_Map_Layer :: struct {
	index: int,
	frame: Instr_Map_Frame,
	face,tab: BBox2_f64,
	rank: u16,
	// Ranges in the immutable publication snapshot.
	page: u32,
	line_start,line_end,fill_start,fill_end: int,
}

instr_map_stack :: proc(s: ^Instr_State,m: ^Instr_Page_Map,percent: f32 = 0,delta: Vec2_f64 = {},zoom: f32 = 0) -> []Instr_Map_Layer {
	stack := make([dynamic]Instr_Map_Layer,0,len(m.sheets),context.temp_allocator)
	for sh,j in m.sheets {
		f := instr_map_frame(s,sh,percent)
		if f.hidden { continue }
		if s.selected[sh.key] { f.pos += delta; f.translation += delta }
		face := BBox2_f64{f.pos,f.pos+sh.dim*f.scale}
		tab: BBox2_f64
		if !f.no_tab {
			label := m.labels[j]
			extent := label.size*f.scale
			// Keep small letters legible without growing into a neighbor.
			if zoom > 0 && (j+1 == len(m.sheets) || m.sheets[j+1].corner.y > sh.corner.y) {
				extent *= max(1,min(sh.dim.y*f.scale,12/f64(zoom))/extent.y)
			}
			at := Vec2_f64{face.max.x,max(face.min.y,face.max.y-extent.y)}
			tab = {at,at+extent}
		}
		append(&stack,Instr_Map_Layer{index=j,frame=f,face=face,tab=tab,rank=sh.rank})
	}
	slice.sort_by(stack[:],proc(a,b: Instr_Map_Layer) -> bool {
		if a.face.min.y != b.face.min.y { return a.face.min.y > b.face.min.y }
		if a.face.min.x != b.face.min.x { return a.face.min.x > b.face.min.x }
		return a.index > b.index
	})
	return stack[:]
}

// Translate only the visible silhouette. Each offset covers a pixel at most
// once, including where two sheets or a letter tab cross. Paint it just
// before its owner so the shadow can fall on the sheet underneath.
MAP_SHADOW := [3]Vec2_f64{{0.35,0.55},{0.5,0.8},{0.65,1.05}}
MAP_SHADOW_ALPHA :: 16

instr_map_shadow :: proc(stack: []Instr_Map_Layer,i: int,pieces: ^[dynamic]BBox2_f64) {
	clear(pieces)
	append(pieces,stack[i].face)
	if !stack[i].frame.no_tab { append(pieces,stack[i].tab) }
	for upper in stack[i+1:] {
		for cut in ([2]BBox2_f64{upper.face,upper.tab}) {
			if cut == {} { continue }
			for j := len(pieces^)-1; j >= 0; j -= 1 {
				b := pieces^[j]
				x0,y0 := max(b.min.x,cut.min.x),max(b.min.y,cut.min.y)
				x1,y1 := min(b.max.x,cut.max.x),min(b.max.y,cut.max.y)
				if x0 >= x1 || y0 >= y1 { continue }
				unordered_remove(pieces,j)
				if b.min.y < y0 { append(pieces,BBox2_f64{b.min,{b.max.x,y0}}) }
				if b.max.y > y1 { append(pieces,BBox2_f64{{b.min.x,y1},b.max}) }
				if b.min.x < x0 { append(pieces,BBox2_f64{{b.min.x,y0},{x0,y1}}) }
				if b.max.x > x1 { append(pieces,BBox2_f64{{x1,y0},{b.max.x,y1}}) }
			}
		}
		if len(pieces^) == 0 { break }
	}
}

// Only the bottom and right strips can escape the opaque paper or tab.
instr_shadow_edges :: proc(b: BBox2_f64,d: Vec2_f64) -> [2]BBox2_f64 {
	lo,hi := b.min+d,b.max+d
	x,y := max(lo.x,b.max.x),max(lo.y,b.max.y)
	return {{{x,lo.y},hi},{{lo.x,y},{x,hi.y}}}
}

// Round shared edges, not widths, to keep adjacent shadow fragments disjoint.
instr_map_box :: proc(c: ^Instr_Canvas,b: BBox2_f64,origin: Vec2_f64) -> Rect {
	lo := instr_position(c,origin+b.min,{})
	hi := instr_position(c,origin+b.max,{})
	return {lo.x0,lo.y0,hi.x0,hi.y0}
}

instr_map_conflict :: proc(s: ^Instr_State) -> u32 {
	if s.maps_disabled || s.manual_maps { return 0 }
	boxes := make([][]BBox2_f64,int(s.pages)+1,context.temp_allocator)
	for page in s.objects {
		if page.kind != .Page { continue }
		m := &s.usage.pages[page.page]
		size := instr_paper(page.format)
		if len(m.sheets) == 0 { continue }
		list := make([dynamic]BBox2_f64,context.temp_allocator)
		for layer in instr_map_stack(s,m) {
			f := layer.frame
			end := f.pos+f.size
			if f.pos.x < 0 || f.pos.y < 0 || end.x > size.x || end.y > size.y { return page.page }
			for b in ([2]BBox2_f64{layer.face,layer.tab}) {
				if b != {} { append(&list,BBox2_f64{page.pos+b.min,page.pos+b.max}) }
			}
		}
		boxes[page.page] = list[:]
	}
	for v in s.views {
		for b in boxes[v.page] { if draw_overlaps(b,{v.pos,v.pos+2*instr_half(v)}) { return v.page } }
	}
	for o in s.objects {
		if o.kind == .Page { continue }
		for b in boxes[o.page] { if draw_overlaps(b,instr_object_bounds(o)) { return o.page } }
	}
	return 0
}

Map_Ink :: enum { Other, Removed, Needed }
MAP_COLOR := [Map_Ink]u32{.Other=0xffb6aea6,.Removed=0xffd4cfca,.Needed=MAP_FILL}
MAP_WIDTH := [Map_Ink]f64{.Other=0.13,.Removed=0.11,.Needed=0}

instr_map_ink :: proc(s: ^Instr_State,m: ^Instr_Page_Map,slot: int) -> Map_Ink {
	if owner := s.usage.owner[slot]; owner != 0 {
		key := s.keys[owner-1]
		if m.needed[key] { return .Needed }
		if first,ok := s.usage.removed[key]; !s.manual_maps && ok && first < m.first { return .Removed }
	}
	return .Other
}

instr_reset_map_refs :: proc(k: ^K3_Frame_List) {
	clear(&k.refs)
	clear(&k.inverse)
	k.map_epoch += 1
}

// Linear interpolation error is at most max |p''| / (8*n²).
// Store the bound once so zoom changes only the draw's segment count.
instr_curve_bound :: proc(c: K3_Curve_GPU) -> f32 {
	a,b,u,v := c.ab.xy,c.ab.zw,c.uv.xy,c.uv.zw
	length :: proc(p: Vec2) -> f32 { return math.sqrt(p.x*p.x+p.y*p.y) }
	if c.kind_flags & 3 == 3 { return 6*max(length(a-2*u+v),length(u-2*v+b)) }
	return length(a-u)*c.uv.z*c.uv.z
}

// Batch by sheet and ink. Linked copies and repeated maps reference the same
// projected curves. Only the sheet placement changes during a canvas gesture.
instr_map_spans :: proc(app: ^App_State,m: ^Instr_Page_Map,sh: ^Instr_Sheet) {
	s,vs,k := &app.instr,&app.vector_space,&app.k3
	sheet := &vs.items[vector_space_find_by_id(vs,sh.id)]
	pos,angle := flat_item_world_pose(vs,sheet)
	center := pos+sh.size*0.5
	Part :: struct { span: K3_Range, source: u32 }
	groups: [Map_Ink][dynamic]Part
	for &group in groups { group = make([dynamic]Part,context.temp_allocator) }
	for slot := s.usage.head[sh.id]; slot != 0; slot = s.usage.next[slot-1] {
		it := &vs.items[slot-1]
		ink := instr_map_ink(s,m,slot-1)
		span := k3_part_geometry(k,vs,it^).material
		if span.lines+span.curves == 0 { continue }
		p,deg := flat_item_world_pose(vs,it)
		at := rotate_vec2_cw_deg(p+flat_item_local_size_mm(vs,it)*0.5-center,-angle)
		rot := rotate_vec2_cw_deg({1,0},deg-angle)
		append(&groups[ink],Part{span,u32(len(k.inverse))})
		append(&k.inverse,K3_Placement{Vec2(at),Vec2(rot)})
	}
	for ink in Map_Ink {
		span := K3_Range{first=u32(len(k.refs))}
		for part in groups[ink] {
			for i in 0..<part.span.lines { append(&k.refs,K3_Ref{part.span.first+i,part.source}) }
			span.lines += part.span.lines
		}
		sh.curvature[ink] = 0
		for part in groups[ink] {
			for i in 0..<part.span.curves {
				record := part.span.first+part.span.lines+i
				sh.curvature[ink] = max(sh.curvature[ink],instr_curve_bound(k.records[record]))
				append(&k.refs,K3_Ref{record,part.source})
			}
			span.curves += part.span.curves
		}
		sh.spans[ink] = span
	}
	sh.gpu_epoch = k.map_epoch
	k.ref_generation += 1
	k.pose_generation += 1
}

instr_draw_map :: proc(app: ^App_State,m: ^Instr_Page_Map,layer: Instr_Map_Layer,origin: Vec2_f64,shadow: []BBox2_f64) {
	c,k := &app.instr.board,&app.k3
	if !app.renderer.initialized { return }
	sh,f := &m.sheets[layer.index],layer.frame
	box := instr_map_box(c,layer.face,origin)
	for b in shadow {
		for d in MAP_SHADOW {
			for edge in instr_shadow_edges(b,d) {
				r := instr_map_box(c,edge,origin)
				if rect_width(r) > 0 && rect_height(r) > 0 {
					append(&k.draws,K3_Draw{op=.Tint,cover=r,color=MAP_SHADOW_ALPHA<<24})
				}
			}
		}
	}
	// The border belongs in the same ordered draw list as the paper and ink.
	w := max(0.6,0.11*c.zoom)
	append(&k.draws,K3_Draw{op=.Tint,cover={box.x0-w,box.y0-w,box.x1+w,box.y1+w},color=0xffb6aaa1})
	if min(rect_width(box),rect_height(box)) <= 2*w { return }
	append(&k.draws,K3_Draw{op=.Tint,cover={box.x0+w,box.y0+w,box.x1-w,box.y1-w},color=0xffffffff})
	if sh.gpu_epoch != k.map_epoch { instr_map_spans(app,m,sh) }
	pose := K3_Placement{origin=rect_center(box),rotation={f32(sh.dim.x*f.scale/sh.size.x),0}}
	for ink in Map_Ink {
		span := sh.spans[ink]
		if span.lines+span.curves == 0 { continue }
		// Quarter-pixel tolerance, capped at the normal vector resolution.
		steps := math.sqrt(sh.curvature[ink]*pose.rotation.x*c.zoom*0.5)
		draw := K3_Draw{span=span,pose=pose,curve_steps=u32(clamp(math.ceil(steps),4,f32(K3_CURVE_STEPS))),cover=box,indexed=true}
		if ink == .Needed {
			draw.op = .Fill
			append(&k.draws,draw)
			k3_cover(k,box,MAP_FILL)
		} else if !f.no_outlines {
			draw.color = MAP_COLOR[ink]
			draw.op = .Hairline
			append(&k.draws,draw)
		}
	}
}
