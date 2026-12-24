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

Arrow_Head :: enum u8 { Arrow, Bullet, Square }

Instr_Arrow :: struct {
	points: [4]Vec2_f64,
	width: f64,
	fade: bool,
	_reserved: [7]u8, // Keep the original 80-byte payload intact.
	color: u32,
	_pad: u32,
	head: Arrow_Head,
	box_tail: bool,
	covered: bool, // Target lies under its symbol. Retain the curve until it reappears.
}
#assert(offset_of(Instr_Arrow,head)==88 && size_of(Instr_Arrow)==96)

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

// All heads use the same strip on the canvas and in PNG/PDF. The last
// section collapses to close the selection outline.
BULLET_STEPS :: 20
ARROW_SECTIONS :: 48+1+BULLET_STEPS
Arrow_Section :: struct { a,b: Vec2_f64, alpha: u8 }

instr_arrow_sections :: proc(o: Instr_Object,shape: Instr_Arrow) -> []Arrow_Section {
	if o.arrow_hidden || shape.covered { return nil }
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
	// Keep the target at the arrow tip or at the center of the marker.
	head_len := 2.5*w
	if shape.head==.Square { head_len = w }
	if shape.head==.Bullet { head_len = math.sqrt(1.25*1.25-0.25)*w }
	length := total-head_len
	out := make([dynamic]Arrow_Section,0,ARROW_SECTIONS,context.temp_allocator)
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
		dir /= draw_len(dir)
		n = draw_perp(dir)*(0.5*w)
		if shape.head!=.Arrow { base = p[48]-dir*head_len }
		append(&out,Arrow_Section{base-n,base+n,255})
		switch shape.head {
		case .Arrow:
			append(&out,Arrow_Section{base-3*n,base+3*n,255},Arrow_Section{p[48],p[48],255})
		case .Square:
			end := p[48]+dir*w
			append(&out,Arrow_Section{base-2*n,base+2*n,255},Arrow_Section{end-2*n,end+2*n,255},Arrow_Section{end,end,255})
		case .Bullet:
			// Start where the two edges of the shaft meet the disc.
			arc := math.acos(-head_len/(1.25*w))
			for j in 1..<BULLET_STEPS {
				angle := arc*f64(BULLET_STEPS-j)/BULLET_STEPS
				mid := p[48]+dir*(1.25*w*math.cos(angle))
				half := n*(2.5*math.sin(angle))
				append(&out,Arrow_Section{mid-half,mid+half,255})
			}
			end := p[48]+dir*(1.25*w)
			append(&out,Arrow_Section{end,end,255})
		}
		break
	}
	return out[:]
}

// Test the same strip as the renderer, including the marker beyond the endpoint.
instr_arrow_contains :: proc(sections: []Arrow_Section,p: Vec2_f64) -> bool {
	inside :: proc(a,b,c,p: Vec2_f64) -> bool {
		x,y,z := draw_cross(b-a,p-a),draw_cross(c-b,p-b),draw_cross(a-c,p-c)
		return min(x,y,z)>=0 && max(x,y,z)>0 || max(x,y,z)<=0 && min(x,y,z)<0
	}
	for i in 1..<len(sections) {
		a,b := sections[i-1],sections[i]
		if inside(a.a,a.b,b.a,p) || inside(a.b,b.a,b.b,p) { return true }
	}
	return false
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
	if (!art.callout || o.callout_paper) && app.renderer.initialized {
		span := art.callout ? &app.k3.callout_box : &app.k3.note_box
		if span.lines == 0 {
			corners := instr_label_corners(art.callout)
			edges: [4]Draw_Curve
			for &edge,i in edges { edge = {kind=.Line,a=corners[i],b=corners[(i+1)%4]} }
			span^ = k3_pack_edges(&app.k3,edges[:])
		}
		pose := instr_canvas_pose(c,o.pos+instr_object_half(o),o.angle,(o.scale == 0 ? 1 : o.scale)*(25.4/72))
		append(&app.k3.draws,K3_Draw{op=.Fill,span=span^,pose=pose,cover=clip})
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
		resize(&k.records,len(k.records)+ARROW_SECTIONS)
	}
	entry.span.lines = u32(len(sections))
	entry.shape = a
	k.ribbons[id] = entry
	pts: [2*ARROW_SECTIONS]Vec2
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

// Measure the sheet faces in Arrange millimeters. Tabs use page millimeters
// and reserve space beside the face without changing its proportions.
instr_measure_maps :: proc(paper: Vec2_f64,sheets: []Instr_Sheet) -> f64 {
	width := instr_strip(paper)-8
	scale := max(f64)
	for &sh in sheets {
		sh.tab = {sh.rank < 26 ? 6.5 : 9.75,6.5}
		scale = min(scale,(width-sh.tab.x)/sh.size.x,width*1.1/sh.size.y)
	}
	return scale
}

// Wrap in first-use order without resizing individual rows. The group
// transform applies the bottom margin limit uniformly to the whole page.
instr_map_cells :: proc(paper: Vec2_f64,sheets: []Instr_Sheet,scale: f64) -> (extent: Vec2_f64) {
	right := instr_strip(paper)-4
	gap :: 1.5
	x,y := f64(4),f64(4)
	for &sh in sheets {
		sh.dim = sh.size*scale
		w := sh.dim.x+sh.tab.x
		if x > 4 && x+w > right {
			x,y = 4,extent.y+gap
		}
		sh.corner = {x,y}
		extent.x = max(extent.x,x+w)
		extent.y = max(extent.y,y+max(sh.dim.y,sh.tab.y))
		x += w+gap
	}
	return
}

instr_map :: proc(app: ^App_State,page: Instr_Object,out: ^[dynamic]Instr_Stroke,labels: ^[dynamic]Instr_Map_Label = nil,fills: ^[dynamic]Instr_Map_Fill = nil,layers: ^[dynamic]Instr_Map_Layer = nil) {
	if app.instr.maps_disabled { return }
	m := instr_page_map(app,page)
	// Cached contours stay with their page when the manual is renumbered.
	// Stamp the current number only on the copies sent to the printer.
	for &layer in instr_map_stack(&app.instr,m) {
		sh,f := m.sheets[layer.index],layer.frame
		start := len(out^)
		end := f.no_outlines ? sh.line_start+4 : sh.line_end
		for l in m.lines[sh.line_start:end] {
			line := l
			line.page = page.page
			line.a,line.b = l.a*f.scale+f.translation,l.b*f.scale+f.translation
			append(out,line)
		}
		if labels != nil && !f.no_tab {
			append(labels,Instr_Map_Label{page.page,layer.tab.min,layer.tab.max-layer.tab.min,layer.rank})
		}
		if fills != nil {
			first := len(fills^)
			for t in m.fills[sh.fill_start:sh.fill_end] {
				tri := t
				tri.page = page.page
				for &v in tri.points { v = v*f.scale+f.translation }
				append(fills,tri)
			}
			if layers != nil {
				layer.page = page.page
				layer.line_start,layer.line_end = start,len(out^)
				layer.fill_start,layer.fill_end = first,len(fills^)
				append(layers,layer)
			}
		}
	}
}

instr_fill_part :: proc(out: ^[dynamic]Instr_Map_Fill,edges: []Stroke_Edge,frame: [4]Vec2_f64) {
	if len(edges) == 0 { return }
	vertices := make([dynamic]Marking_Vertex,context.temp_allocator)
	plane := Fold_Patch{basis={u={1,0,0},v={0,1,0}}}
	cuts: [4]Stroke_Edge
	for a,i in frame { cuts[i] = {a,frame[(i+1)%4]} }
	marking_fill(&vertices,plane,cuts[:],edges)
	for i := 0; i < len(vertices); i += 3 {
		append(out,Instr_Map_Fill{points={vertices[i].p.xy,vertices[i+1].p.xy,vertices[i+2].p.xy}})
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
		for a,i in frame { append(out,Instr_Stroke{a,frame[(i+1)%4],0.22,0xffb6aaa1,0}) }
		for slot := u.head[id]; slot != 0; slot = u.next[slot-1] {
			it := &vs.items[slot-1]
			ink := instr_map_ink(s,m,slot-1)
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
						else { append(out,Instr_Stroke{prev,q,width,color,0}) }
					}
					prev = q
				}
			}
			instr_fill_part(&m.fills,edges[:],frame)
		}
	}
	return m
}

// Historical inset payload. The trailing fields are only used for transient step ink.
Step_Shape :: enum u8 { Rectangle, Rounded, Circle }
Instr_Inset :: struct {
	camera: Orbit_Camera,
	parent: u32,
	_reserved: u32, // Preserve the width and style offsets in existing projects.
	width: f32,
	shape: Step_Shape,
	shadow,styled,step,wide: bool,
	radius: f32,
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

instr_add_symbol :: proc(app: ^App_State,c: Cmd_Instr) -> bool {
	s := &app.instr
	kind := c.action == .Checkmark ? Instr_Kind.Check : Instr_Kind.Cross
	o := Instr_Object{kind=kind,pos=Vec2_f64{f64(c.delta.x),f64(c.delta.y)}}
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
Step_Frame :: struct { size, width, radius, shadow: f32 }

step_frame_geometry :: proc(o: Instr_Object) -> Step_Frame {
	x := instr_inset(o)
	size := f32(2*instr_object_half(o).x)
	half := f32(instr_object_half(o).y)
	radius := x.shape == .Circle ? half : x.shape == .Rounded ? min(half,x.radius) : 0
	return {size,min(half,x.width),radius,x.shadow ? 1.5 : 0}
}

instr_arrow_fill :: proc(a: Instr_Arrow) -> u32 {
	return pack_rgba8(u8(a.color>>16),u8(a.color>>8),u8(a.color),0)
}

Arrow_Mask :: struct { x,y,w,h: int, pixels: []u8, color: u32 }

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
	vs.zoom = max(b.zoom,1e-12)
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
			if o.kind != .Arrow || o.arrow_hidden { continue }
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
			rope_clear_selection(s)
		}
		app.vec_lmb_down,app.ui.box_select.active = false,false
		if s.place.edit!=0 {
			if cmd.tool==.Nodes { return true }
			artwork_cancel(app)
		}
		if cmd.tool == .Nodes {
			if artwork_edit_begin(app) { return true }
			rope_clear_selection(s)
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
		if cmd.filter != .Nodes && cmd.filter != .Everything && cmd.filter != .Same_Type { return false }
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
