package main

import "core:math"
import "core:mem"

// Geometry shared by the canvas and both publication backends, in page millimeters.
Instr_Stroke :: struct {
	a,b: Vec2_f64,
	width: f64,
	color: u32,
	page: u32,
}

Instr_Arrow :: struct {
	points: [4]Vec2_f64,
	width: f64,
	fade: bool,
	_reserved: [7]u8, // Keep the original 80-byte payload intact.
	color: u32,
}
#assert(size_of(Instr_Arrow) <= 96)

// An arrow uses the fixed object payload formerly reserved for note text.
instr_arrow :: proc(o: Instr_Object) -> Instr_Arrow {
	shape: Instr_Arrow
	payload := o.text
	mem.copy(&shape,&payload[0],size_of(shape))
	if shape.width == 0 { shape = {points={{0,12},{32,12},{64,12},{96,12}},width=3.5} }
	if shape.color == 0 { shape.color = 0x1269fd6 }
	return shape
}

instr_pack_arrow :: proc(o: ^Instr_Object,a: Instr_Arrow) {
	shape := a
	mem.copy(&o.text[0],&shape,size_of(shape))
}

instr_arrow_set_point :: proc(a: ^Instr_Arrow,i: int,p: Vec2_f64) {
	if i == 0 || i == 3 { a.points[i == 0 ? 1 : 2] += p-a.points[i] }
	a.points[i] = p
}

instr_arrow_world :: proc(o: Instr_Object,p: Vec2_f64) -> Vec2_f64 {
	k := o.scale == 0 ? 1 : o.scale
	return o.pos+instr_object_half(o)+rotate_vec2_cw_deg((p-Vec2_f64{48,12})*k,o.angle*180/math.PI)
}

instr_arrow_local :: proc(o: Instr_Object,p: Vec2_f64) -> Vec2_f64 {
	k := o.scale == 0 ? 1 : o.scale
	return Vec2_f64{48,12}+rotate_vec2_cw_deg(p-o.pos-instr_object_half(o),-o.angle*180/math.PI)/k
}

instr_arrow_curve :: proc(shape: Instr_Arrow) -> Draw_Curve {
	return {a=shape.points[0],u=shape.points[1],v=shape.points[2],b=shape.points[3],kind=.Cubic}
}

// Shared cross-sections. The last (collapsed) section is the tip.
Arrow_Section :: struct { a,b: Vec2_f64, alpha: u8 }

instr_arrow_sections :: proc(o: Instr_Object,shape: Instr_Arrow) -> []Arrow_Section {
	c := instr_arrow_curve(shape)
	w := shape.width*(o.scale == 0 ? 1 : o.scale)
	p: [49]Vec2_f64
	dist: [49]f64
	for &pt,i in p {
		pt = instr_arrow_world(o,draw_eval(c,f64(i)/48))
		if i > 0 { dist[i] = dist[i-1]+draw_len(pt-p[i-1]) }
	}
	total := dist[48]
	if total < 1e-6 { return nil }
	w = min(w,total/4)
	length := total-2.5*w
	out := make([dynamic]Arrow_Section,0,52,context.temp_allocator)
	for i in 0 ..< 48 {
		d := p[i+1]-p[max(0,i-1)]
		if draw_len(d) < 1e-9 { continue }
		n := draw_perp(d)*(0.5*w/draw_len(d))
		alpha := shape.fade ? u8(32+223*dist[i]/length) : u8(255)
		append(&out,Arrow_Section{p[i]-n,p[i]+n,alpha})
		if dist[i+1] < length { continue }
		base := p[i]+(p[i+1]-p[i])*((length-dist[i])/(dist[i+1]-dist[i]))
		dir := p[48]-base
		if draw_len(dir) < 1e-9 { break }
		n = draw_perp(dir)*(0.5*w/draw_len(dir))
		append(&out,Arrow_Section{base-n,base+n,255},Arrow_Section{base-3*n,base+3*n,255},Arrow_Section{p[48],p[48],255})
		break
	}
	return out[:]
}

instr_arrow_edit :: proc(s: ^Instr_State,c: Cmd_Instr) -> bool {
	if int(c.id) >= len(s.objects) || s.objects[c.id].kind != .Arrow { return false }
	o := &s.objects[c.id]
	a := instr_arrow(o^)
	#partial switch c.action {
	case .Arrow_Fade: a.fade = !a.fade
	case .Arrow_Color:
		color,ok := instr_color(c.text)
		if !ok { return false }
		a.color = color
	case .Arrow_Width:
		if !(c.delta.x > 0 && c.delta.x < 1e6) { return false }
		a.width = f64(c.delta.x)
	case .Arrow_Point:
		if c.axis > 3 || !(math.abs(c.delta.x) < 1e6 && math.abs(c.delta.y) < 1e6) { return false }
		instr_arrow_set_point(&a,int(c.axis),{f64(c.delta.x),f64(c.delta.y)})
	}
	instr_pack_arrow(o,a)
	s.changed = true
	return true
}

// Keep one outline in em units per distinct string and type style. Pan,
// zoom and object transforms only change its placement and cover.
instr_canvas_text :: proc(app: ^App_State,baseline: Vec2,em: f32,angle: f64,text: string,ink: u32,clip: Rect,centered := false) {
	if !app.renderer.initialized || len(text) == 0 || em <= 0 || rect_width(clip) <= 0 || rect_height(clip) <= 0 { return }
	k := &app.k3
	key := hash_bytes_simd(transmute([]u8)text,u64(centered)+1)
	span,found := k.lettering[key]
	if !found {
		curves := make([dynamic]Draw_Curve,context.temp_allocator)
		for lp in instr_print_glyphs({text=text,size=1,callout=centered}) {
			for seg in lp.segments {
				c := Draw_Curve{a=seg.p0,b=seg.p1,u=seg.c1,v=seg.c2,kind=seg.kind == .Line ? .Line : .Cubic}
				c.a.y,c.b.y,c.u.y,c.v.y = -c.a.y,-c.b.y,-c.u.y,-c.v.y
				append(&curves,c)
			}
		}
		span = k3_pack_edges(k,curves[:])
		k.lettering[key] = span
	}
	if span.lines+span.curves == 0 { return }
	scale := em/k.cb.zoom
	pose := K3_Placement{baseline,{f32(math.cos(angle))*scale,f32(math.sin(angle))*scale}}
	append(&k.draws,K3_Draw{op=.Fill,pose=pose,span=span,cover=clip})
	k3_cover(k,clip,ink)
}

instr_label :: proc(app: ^App_State,o: Instr_Object,text: string) {
	c := &app.instr.board
	art := instr_annotation_art(o,{},text,paper=false)
	center := canvas_screen({c.rect.x0,c.rect.y0},c.pan,c.zoom,o.pos+instr_object_half(o))
	k := c.zoom*f32(25.4/72)
	b := instr_object_bounds(o)
	r := instr_position(c,b.min,Vec2(b.max-b.min))
	pad := max(2,k)
	clip := rect_intersect(c.rect,{r.x0-pad,r.y0-pad,r.x1+pad,r.y1+pad})
	ink := art.ink | 0xff000000
	if art.callout && text == "?" { ink = pack_rgba8(163,59,34,255) }
	if !art.callout && app.renderer.initialized {
		if app.k3.note_box.lines == 0 {
			corners := instr_note_corners()
			edges: [4]Draw_Curve
			for &edge,i in edges { edge = {kind=.Line,a=corners[i],b=corners[(i+1)%4]} }
			app.k3.note_box = k3_pack_edges(&app.k3,edges[:])
		}
		pose := instr_canvas_pose(c,o.pos+instr_object_half(o),o.angle,(o.scale == 0 ? 1 : o.scale)*(25.4/72))
		append(&app.k3.draws,K3_Draw{op=.Fill,span=app.k3.note_box,pose=pose,cover=clip})
		k3_cover(&app.k3,clip,art.fill | 0xff000000)
	}
	instr_canvas_text(app,center+Vec2{f32(art.baseline.x),-f32(art.baseline.y)}*k,f32(art.size)*k,o.angle,text,ink,clip,art.callout)
	if app.instr.selected[instr_object_id(o)] && !app.draw.parts_only && app.draw.tool != .Nodes {
		h := Vec2(instr_object_half(o))*c.zoom
		prev := center+Vec2(rotate_vec2_cw_deg({-f64(h.x),f64(h.y)},o.angle*180/math.PI))
		for q in ([4]Vec2{-h,{h.x,-h.y},h,{-h.x,h.y}}) {
			next := center+Vec2(rotate_vec2_cw_deg(Vec2_f64(q),o.angle*180/math.PI))
			overlay_line(app,c.rect,prev,next,ui_theme_color(&app.ui,.Selection_Outline),2)
			prev = next
		}
	}
}

Instr_Ribbon :: struct {
	shape: Instr_Arrow,
	span: K3_Range,
}

// Reserve once per arrow. Editing replaces its own range in the retained
// document. Position, rotation, color and selection only affect the draw.
instr_ribbon :: proc(k: ^K3_Frame_List,id: u32,shape: Instr_Arrow) -> K3_Range {
	a := shape
	a.color = 0
	entry,found := k.ribbons[id]
	if found && entry.shape == a { return entry.span }
	sections := instr_arrow_sections({kind=.Arrow},a)
	if len(sections) < 2 { return {} }
	if !found {
		entry.span.first = u32(len(k.records))
		resize(&k.records,len(k.records)+52)
	}
	entry.span.lines = u32(len(sections))
	entry.shape = a
	k.ribbons[id] = entry
	pts: [104]Vec2
	n := 2*len(sections)-1
	for section,i in sections {
		pts[i],pts[n-1-i] = Vec2(section.a),Vec2(section.b)
	}
	miter :: proc(p: []Vec2,i: int) -> Vec2 {
		a := p[i]-p[(i+len(p)-1)%len(p)]
		b := p[(i+1)%len(p)]-p[i]
		a /= max(1e-6,math.sqrt(a.x*a.x+a.y*a.y))
		b /= max(1e-6,math.sqrt(b.x*b.x+b.y*b.y))
		return Vec2{a.y+b.y,-a.x-b.x}/max(0.35,1+a.x*b.x+a.y*b.y)
	}
	for sec,i in sections {
		l,r := miter(pts[:n],i),miter(pts[:n],n-1-i)
		slot := int(entry.span.first)+i
		k.records[slot] = {ab={pts[i].x,pts[i].y,pts[n-1-i].x,pts[n-1-i].y},
			uv={l.x,l.y,r.x,r.y},anchor_pad={f32(sec.alpha)/255,0}}
		append(&k.dirty,slot)
	}
	k.generation += 1
	return entry.span
}

instr_draw_arrow :: proc(app: ^App_State,o: Instr_Object,index,slot: int) {
	s,ui,c := &app.instr,&app.ui,&app.instr.board
	a := instr_arrow(o)
	if s.selected[instr_object_id(o)] {
		ed := &app.inspector_edit
		if ed.scrub_field == .Arrow_Width && a.width+ed.scrub_delta > 0 { a.width += ed.scrub_delta }
		if ed.field == .Arrow_Width && ed.item_id == u32(index) {
			if cmd,ok := app_inspector_command(app).(Cmd_Instr); ok { a.width = f64(cmd.delta.x) }
		}
		if s.color_id == u32(index) && s.editing_color && s.color_action == .Arrow_Color {
			if rgb,ok := instr_color(ui_text_input_str(&s.note)); ok { a.color = rgb == 0 ? 0x1269fd6 : rgb }
		}
	}
	opacity := f32(1)
	if app.draw.tool == .Nodes {
		vs := canvas_space(app)
		e := &vs.curves[slot]
		if e.nodes != 0 && app.draw.preview.action == .Transform {
			instr_arrow_from_curve(o,&a,path_preview(art_to_draw(vs,e),app.draw.preview))
		}
		opacity = CANVAS_EDIT_ALPHA
	} else if app.draw.parts_only { opacity = CANVAS_PARTS_ALPHA }
	if !app.renderer.initialized { return }
	// Cull the effective shape, including live knot and width previews.
	local := o
	instr_pack_arrow(&local,a)
	if !instr_object_visible(c,local,12) { return }
	span := instr_ribbon(&app.k3,o.id,a)
	if span.lines == 0 { return }
	d := K3_Draw{op=.Ribbon,span=span,pose=instr_canvas_pose(c,instr_arrow_world(o,{}),o.angle,o.scale),
		color=instr_arrow_fill(a) | (u32(opacity*255)<<24)}
	if app.draw.tool != .Nodes && !app.draw.parts_only && s.selected[instr_object_id(o)] {
		d.palette = {0xffffffff,ui_theme_color(ui,.Selection_Outline),0,0}
	}
	append(&app.k3.draws,d)
}

Instr_Map_Label :: struct { page: u32, at,size: Vec2_f64, rank: u16 }
Instr_Map_Fill :: struct { points: [3]Vec2_f64, page: u32 }
MAP_FILL :: 0xffdfb33a
MAP_TAB :: 0xff393633

// Pack in first-use order. Keep each thumbnail and its bottom-right tab
// together. A narrow offcut can share a row with the preceding sheet.
instr_map_cells :: proc(paper: Vec2_f64,sheets: []Instr_Sheet) -> (extent: Vec2_f64) {
	if len(sheets) == 0 { return }
	width := instr_strip(paper)-8
	pitch := (paper.y-8)/f64(len(sheets))
	gap := min(1.5,pitch*0.08)
	limit := min(width*1.1,pitch-gap)
	h := min(6.5,limit*0.4)
	for &sh in sheets { sh.tab = {sh.rank < 26 ? h : h*1.5,h} }
	y := f64(4)
	for first := 0; first < len(sheets); {
		stop := first
		ratio,fixed,height := f64(0),f64(0),limit
		for stop < len(sheets) {
			sh := sheets[stop]
			r := sh.size.x/sh.size.y
			w := fixed+sh.tab.x
			fit := min(limit,(width-w)/(ratio+r))
			// Allow a short row to shrink to accommodate a narrow neighbor.
			// A second full sheet starts a new row instead.
			if stop > first && fit < 0.55*min(limit,width) { break }
			ratio,fixed,height = ratio+r,w+gap,fit
			stop += 1
		}
		x := f64(4)
		for &sh in sheets[first:stop] {
			sh.corner = {x,y}
			sh.dim = sh.size*(height/sh.size.y)
			x += sh.dim.x+sh.tab.x+gap
		}
		extent.x = max(extent.x,x-gap)
		extent.y = y+max(height,h)
		y = extent.y+gap
		first = stop
	}
	return
}

instr_map :: proc(app: ^App_State,page: Instr_Object,out: ^[dynamic]Instr_Stroke,labels: ^[dynamic]Instr_Map_Label = nil,fills: ^[dynamic]Instr_Map_Fill = nil) {
	if app.instr.maps_disabled { return }
	m := instr_page_map(app,page)
	for sh,j in m.sheets {
		f := instr_map_frame(&app.instr,sh)
		if f.hidden { continue }
		end := f.no_outlines ? sh.line_start+4 : sh.line_end
		for l in m.lines[sh.line_start:end] {
			line := l
			line.a,line.b = l.a*f.scale+f.translation,l.b*f.scale+f.translation
			append(out,line)
		}
		if labels != nil && !f.no_tab { append(labels,instr_map_label(m.labels[j],f)) }
		if fills != nil {
			for t in m.fills[sh.fill_start:sh.fill_end] {
				tri := t
				for &v in tri.points { v = v*f.scale+f.translation }
				append(fills,tri)
			}
		}
	}
}

instr_fill_part :: proc(out: ^[dynamic]Instr_Map_Fill,edges: []Stroke_Edge,page: u32,frame: [4]Vec2_f64) {
	if len(edges) == 0 { return }
	vertices := make([dynamic]Marking_Vertex,context.temp_allocator)
	plane := Fold_Patch{basis={u={1,0,0},v={0,1,0}}}
	cuts: [4]Stroke_Edge
	for a,i in frame { cuts[i] = {a,frame[(i+1)%4]} }
	marking_fill(&vertices,plane,cuts[:],edges)
	for i := 0; i < len(vertices); i += 3 {
		append(out,Instr_Map_Fill{{vertices[i].p.xy,vertices[i+1].p.xy,vertices[i+2].p.xy},page})
	}
}

instr_page_map :: proc(app: ^App_State,page: Instr_Object) -> ^Instr_Page_Map {
	instr_resolve_maps(app)
	s,vs := &app.instr,&app.vector_space
	u := &s.usage
	m := &u.pages[page.page]
	if m.ready || len(m.sheets) == 0 { return m }
	m.ready = true
	out := &m.lines
	curves := make([dynamic]Draw_Curve,context.temp_allocator)
	edges := make([dynamic]Stroke_Edge,context.temp_allocator)
	for &entry in m.sheets {
		entry.line_start,entry.fill_start = len(m.lines),len(m.fills)
		defer { entry.line_end,entry.fill_end = len(m.lines),len(m.fills) }
		id := entry.id
		sheet := &vs.items[vector_space_find_by_id(vs,id)]
		pos,angle := flat_item_world_pose(vs,sheet)
		size,corner := entry.size,entry.corner
		k := entry.dim.x/size.x
		frame := [4]Vec2_f64{corner,corner+Vec2_f64{size.x*k,0},corner+size*k,corner+Vec2_f64{0,size.y*k}}
		for a,i in frame { append(out,Instr_Stroke{a,frame[(i+1)%4],0.22,0xffb6aaa1,page.page}) }
		for slot := u.head[id]; slot != 0; slot = u.next[slot-1] {
			it := &vs.items[slot-1]
			ink := instr_map_ink(s,m,it.source_body_id)
			color,width := MAP_COLOR[ink],MAP_WIDTH[ink]
			clear(&curves)
			draw_contours(vs,it,&curves,true)
			clear(&edges)
			for c in curves {
				n := c.kind == .Line ? 1 : c.kind == .Circle ? 32 : 16
				prev: Vec2_f64
				for i in 0 ..= n {
					p := draw_eval(c,f64(i)/f64(n))
					q := corner+(rotate_vec2_cw_deg(p-pos-size*0.5,-angle)+size*0.5)*k
					if i > 0 {
						if ink == .Needed { append(&edges,Stroke_Edge{prev,q}) }
						else { append(out,Instr_Stroke{prev,q,width,color,page.page}) }
					}
					prev = q
				}
			}
			instr_fill_part(&m.fills,edges[:],page.page,frame)
		}
	}
	return m
}

// Unnumbered views borrow their parent's visibility and pose. The same canvas
// transform, selection and undo paths apply to every annotation.
Detail_Shape :: enum u8 { Square, Rounded, Circle }
Instr_Inset :: struct {
	camera: Orbit_Camera,
	parent: u32,
	_reserved: [4]u8, // Preserve the width and style offsets in existing projects.
	width: f32,
	shape: Detail_Shape,
	shadow,styled: bool,
}
#assert(size_of(Instr_Inset) <= 96)

instr_inset :: proc(o: Instr_Object) -> Instr_Inset {
	x: Instr_Inset
	payload := o.text
	mem.copy(&x,&payload[0],size_of(x))
	if !x.styled { x.width = 0.45 }
	return x
}

instr_pack_inset :: proc(o: ^Instr_Object,x: Instr_Inset) {
	inset := x
	mem.copy(&o.text[0],&inset,size_of(inset))
}

instr_selected_detail :: proc(s: ^Instr_State) -> ^Instr_Object {
	if len(s.selected) != 1 { return nil }
	for id in s.selected {
		if id >> 32 == 0 { return nil }
		for &o in s.objects {
			if instr_object_id(o) == id && o.kind == .Inset { return &o }
		}
	}
	return nil
}

instr_focus_detail :: proc(s: ^Instr_State) {
	if o := instr_selected_detail(s); o != nil {
		if s.preview_view != instr_object_id(o^) { s.preview_view = 0 }
		parent := instr_inset(o^).parent
		for v,i in s.views {
			if v.id == parent {
				s.active,s.anchor,s.assembly,s.rope_edit = i,i,false,0
				break
			}
		}
	}
	if s.preview_view >> 32 != 0 && (len(s.selected) != 1 || !s.selected[s.preview_view]) { s.preview_view = 0 }
}

instr_camera_id :: proc(s: ^Instr_State,v: Instr_View) -> u64 {
	if v.id != 0 {
		if o := instr_selected_detail(s); o != nil { return instr_object_id(o^) }
	}
	return u64(v.id)
}

instr_detail_edit :: proc(s: ^Instr_State,c: Cmd_Instr) -> bool {
	if int(c.id) >= len(s.objects) { return false }
	o := &s.objects[c.id]
	if o.kind != .Inset { return false }
	x := instr_inset(o^)
	before := x
	#partial switch c.action {
	case .Detail_Width:
		if !(c.delta.x >= 0 && c.delta.x <= 100) { return false }
		x.width = c.delta.x
	case .Detail_Shadow: x.shadow = !x.shadow
	case .Detail_Shape:
		if c.axis > u32(Detail_Shape.Circle) { return false }
		x.shape = Detail_Shape(c.axis)
	}
	if x != before {
		x.styled = true
		instr_pack_inset(o,x)
		s.changed = true
	}
	return true
}

instr_add_symbol :: proc(app: ^App_State,c: Cmd_Instr) -> bool {
	s := &app.instr
	kind := c.action == .Checkmark ? Instr_Kind.Check : c.action == .Cross ? Instr_Kind.Cross : Instr_Kind.Inset
	o := Instr_Object{kind=kind,pos=Vec2_f64{f64(c.delta.x),f64(c.delta.y)}}
	if kind == .Inset {
		if instr_draft(s) { return false }
		view := instr_work_view(app)
		x := Instr_Inset{camera=instr_viewport_camera(view,{}),parent=view.id}
		instr_pack_inset(&o,x)
		s.rope_edit,s.preview_view = 0,0
	}
	if c.keep && !instr_draft(s) {
		v := s.views[s.active]
		o.pos = v.pos+2*(instr_half(v)-instr_object_half(o))
	}
	o.page = instr_host(s,o.pos+instr_object_half(o))
	s.next_object += 1
	o.id = s.next_object
	append(&s.objects,o)
	if !app.draw.parts_only || !instr_annotation(kind) {
		clear(&s.selected)
		s.selected[instr_object_id(o)] = true
	}
	s.changed = true
	return true
}

instr_symbol_strokes :: proc(o: Instr_Object) -> [2]Instr_Stroke {
	h := instr_object_half(o)
	c := o.pos+h
	k := h.x
	color := pack_rgba8(16,144,91,255)
	p := [4]Vec2_f64{{-0.74,0},{-0.22,0.55},{-0.22,0.55},{0.74,-0.57}}
	if o.kind == .Cross {
		color = pack_rgba8(202,54,43,255)
		p = {{-0.6,-0.6},{0.6,0.6},{-0.6,0.6},{0.6,-0.6}}
	}
	for &q in p { q = c+rotate_vec2_cw_deg(q*k,o.angle*180/math.PI) }
	return {{p[0],p[1],0.27*k,color,o.page},{p[2],p[3],0.27*k,color,o.page}}
}

// Paper dimensions in millimeters. Radius is measured at the outside edge.
Detail_Frame :: struct { size, width, radius, shadow: f32 }

instr_detail_frame :: proc(o: Instr_Object) -> Detail_Frame {
	x := instr_inset(o)
	size := f32(2*instr_object_half(o).x)
	radius := x.shape == .Circle ? size*0.5 : x.shape == .Rounded ? size*0.12 : 0
	return {size,min(size*0.5,x.width),radius,x.shadow ? 1.5 : 0}
}

instr_inset_tile :: proc(app: ^App_State,o: Instr_Object,r: Rect,preview: bool,layout := false,index := -1) -> View_3D {
	x := instr_inset(o)
	for v,i in app.instr.views {
		if v.id != x.parent { continue }
		tile := instr_tile(app,i,r,preview,layout,o.id)
		tile.cam = x.camera
		tile.frame = instr_detail_frame(o)
		if preview && index >= 0 && app.instr.selected[instr_object_id(o)] {
			ed := &app.inspector_edit
			if ed.scrub_field == .Detail_Width {
				w := x.width+f32(ed.scrub_delta)
				if w >= 0 && w <= 100 { tile.frame.width = w }
			}
			if ed.field == .Detail_Width && ed.item_id == u32(index) {
				if c,ok := app_inspector_command(app).(Cmd_Instr); ok { tile.frame.width = c.delta.x }
			}
		}
		if o.angle != 0 { camera_free_orbit(&tile.cam,0,0,f32(o.angle)) }
		return tile
	}
	return {}
}

instr_arrow_fill :: proc(a: Instr_Arrow) -> u32 {
	return pack_rgba8(u8(a.color>>16),u8(a.color>>8),u8(a.color),0)
}

Arrow_Mask :: struct { x,y,w,h: int, pixels: []u8, color: u32 }

instr_arrow_mask :: proc(sections: []Arrow_Section,scale: f64,width,height: int) -> (m: Arrow_Mask) {
	lo,hi := Vec2_f64{f64(width),f64(height)},Vec2_f64{}
	for s in sections {
		for k in 0 ..< 2 {
			lo[k] = min(lo[k],min(s.a[k],s.b[k])*scale)
			hi[k] = max(hi[k],max(s.a[k],s.b[k])*scale)
		}
	}
	m.x,m.y = max(0,int(lo.x)),max(0,int(lo.y))
	m.w,m.h = min(width,int(math.ceil(hi.x)))-m.x,min(height,int(math.ceil(hi.y)))-m.y
	if m.w <= 0 || m.h <= 0 { return {} }
	m.pixels = make([]u8,m.w*m.h)
	origin := Vec2_f64{f64(m.x),f64(m.y)}
	for i in 1 ..< len(sections) {
		l,r := sections[i-1],sections[i]
		for tri in 0 ..< 2 {
			a := (tri == 0 ? l.a : r.b)*scale-origin
			b,c := l.b*scale-origin,r.a*scale-origin
			u,v := b-a,c-a
			det := u.x*v.y-u.y*v.x
			if math.abs(det) < 1e-10 { continue }
			for y in max(0,int(min(a.y,b.y,c.y))) ..< min(m.h,int(max(a.y,b.y,c.y))+1) {
				for x in max(0,int(min(a.x,b.x,c.x))) ..< min(m.w,int(max(a.x,b.x,c.x))+1) {
					q := Vec2_f64{f64(x)+0.5,f64(y)+0.5}-a
					s,t := (q.x*v.y-q.y*v.x)/det,(u.x*q.y-u.y*q.x)/det
					if s < -1e-8 || t < -1e-8 || s+t > 1.00000001 { continue }
					alpha := f64(l.alpha)+f64(r.alpha-l.alpha)*clamp(tri == 0 ? t : 1-s,0,1)
					k := y*m.w+x
					m.pixels[k] = max(m.pixels[k],u8(math.round(alpha)))
				}
			}
		}
	}
	return
}

// Arrow payloads stay in object coordinates. Arrange edits their page-space
// cubic curves and only the resulting control points return to the document.
instr_arrow_from_curve :: proc(o: Instr_Object,a: ^Instr_Arrow,c: Draw_Curve) {
	for p,i in ([4]Vec2_f64{c.a,c.u,c.v,c.b}) { a.points[i] = instr_arrow_local(o,p) }
}

canvas_space :: proc(app: ^App_State) -> ^Vector_Space_State {
	if app.studio != .Instructions || app.draw.tool != .Nodes { return &app.vector_space }
	return instr_art_space(app)
}

// Layout guides need only the board transform. Build editable curves on demand.
instr_board_space :: proc(app: ^App_State) -> ^Vector_Space_State {
	b := &app.instr.board
	if b.art == nil {
		b.art = new(Vector_Space_State,app.allocator)
		b.art.allocator = app.allocator
		b.art.curves = make([dynamic]Art_Curve,app.allocator)
		b.art.art_nodes = make([dynamic]Art_Node,app.allocator)
		b.dirty = true
	}
	vs := b.art
	vs.zoom = max(b.zoom,0.01)
	vs.pan_mm = b.pan-Vec2_f64{28,28}/f64(vs.zoom)
	return vs
}

instr_art_space :: proc(app: ^App_State) -> ^Vector_Space_State {
	s,b := &app.instr,&app.instr.board
	vs := instr_board_space(app)
	if b.dirty {
		b.dirty = false
		contour_table_clear(&vs.contours)
		clear(&vs.art_nodes)
		vs.next_node_id = 0
		n := 0
		for o,i in s.objects {
			if o.kind != .Arrow { continue }
			a := instr_arrow(o)
			for &p in a.points { p = instr_arrow_world(o,p) }
			c := instr_arrow_curve(a)
			c.layer = .Score
			if n < len(vs.curves) && vs.curves[n].id == o.id {
				prev := &vs.curves[n]
				c.targets,c.nodes,c.selected = prev.targets,prev.nodes,art_selected(prev)
			}
			e := art_from_draw(vs,c,o.id,u32(i))
			if n < len(vs.curves) { vs.curves[n] = e } else { append(&vs.curves,e) }
			n += 1
		}
		resize(&vs.curves,n)
		vs.revision += 1
		contour_table_sync(vs)
		art_selection(vs)
	}
	return vs
}

instr_art_command :: proc(app: ^App_State,cmd: Cmd_Draw,projection: ^Vector_Space_State = nil) -> bool {
	s,d := &app.instr,&app.draw
	spline := rope_editing(app)
	if cmd.action == .Tool {
		if cmd.tool != .Off && cmd.tool != .Nodes { return false }
		if spline {
			if cmd.tool == .Nodes { return true }
			if !app_execute_command(app,Cmd_Instr{action=.Toggle_Rope_Edit}) { return false }
			if !cmd.parts_only { return true }
			s.rope_edit = 0
		}
		app.vec_lmb_down,app.ui.box_select.active = false,false
		if cmd.tool == .Nodes {
			s.rope_nodes,s.rope_edit = false,0
			rope_only(s,-1)
			s.board.dirty = true
			vs := instr_art_space(app)
			for &e in vs.curves {
				e.nodes,e.targets = 0,0
				art_set_selected(&e,s.selected[instr_object_id(s.objects[e.parent_id])])
			}
			clear(&s.selected)
			if !draw_switch_tool(app,vs,cmd) { return false }
			instr_select_art(s,vs)
		} else {
			if d.tool == .Nodes { _ = draw_switch_tool(app,canvas_space(app),cmd) }
			d.tool,d.parts_only,d.mode = .Off,cmd.parts_only,1
			if d.parts_only {
				for key in s.selected { if instr_is_map(key) { delete_key(&s.selected,key) } }
				for o in s.objects { if instr_annotation(o.kind) { delete_key(&s.selected,instr_object_id(o)) } }
			}
			app_set_status(app,d.parts_only ? "Canvas  /  Layout" : "Canvas  /  Hybrid")
		}
		return true
	}
	if !spline && d.tool != .Nodes { return false }
	if spline && cmd.drag != {} && cmd.action != .Box { return false }
	if cmd.action == .Transform {
		if spline { return false }
		edit := cmd
		return app_execute_command(app,Cmd_Instr{action=.Transform_Arrows,curve_edit=&edit})
	}
	vs := projection
	if vs == nil { vs = spline ? rope_projection(app,app.ui.design_rect,false) : instr_art_space(app) }
	defer {
		if spline { rope_select_art(s,vs) }
		else { instr_select_art(s,vs) }
	}
	if cmd.action == .Auto_Select {
		if cmd.filter != .Nodes && cmd.filter != .Everything { return false }
		if cmd.filter == .Everything && len(vs.contours.selected) == 0 {
			return draw_pick_command(app,vs,{action=.All})
		}
		draw_auto_select(app,cmd.filter,vs)
		return true
	}
	if cmd.action == .Mode { return draw_edit_mode(app,vs,cmd) }
	if (cmd.action not_in bit_set[Draw_Action]{.Point,.Box,.All,.Connected,.Select}) { return false }
	return draw_pick_command(app,vs,cmd)
}

instr_select_art :: proc(s: ^Instr_State,vs: ^Vector_Space_State) {
	clear(&s.selected)
	for slot in vs.contours.selected { s.selected[instr_object_id(s.objects[vs.curves[slot].parent_id])] = true }
}
