package main

import "core:math"
import "core:fmt"
import "core:slice"
import "core:mem"

// All geometry is local to the object's center, with Y increasing down the page.
// A run is a filled path, a sequence of strokes, or a variable-opacity strip.
Ink_Slot :: struct { hash: u64, span: K3_Range, capacity: int }
Ink_Run :: struct { start,end: int, color: u32, width: f64, ribbon: bool }
Page_Ink :: struct {
	edges: [dynamic]Draw_Curve,
	runs: [dynamic]Ink_Run,
	strips: [dynamic]Arrow_Section,
}

ink_new :: proc() -> Page_Ink {
	a := context.temp_allocator
	return {make([dynamic]Draw_Curve,a),make([dynamic]Ink_Run,a),make([dynamic]Arrow_Section,a)}
}

ink_copy :: proc(d: Page_Ink,a: mem.Allocator) -> Page_Ink {
	copy_array :: proc(src: [dynamic]$T,a: mem.Allocator) -> [dynamic]T {
		out := make([dynamic]T,len(src),a)
		copy(out[:],src[:])
		return out
	}
	return {copy_array(d.edges,a),copy_array(d.runs,a),copy_array(d.strips,a)}
}

ink_line :: proc(d: ^Page_Ink,a,b: Vec2_f64) {
	if a != b { append(&d.edges,Draw_Curve{kind=.Line,a=a,b=b}) }
}

ink_path :: proc(d: ^Page_Ink,start: int,color: u32,width: f64 = 0) {
	if start < len(d.edges) { append(&d.runs,Ink_Run{start,len(d.edges),color,width,false}) }
}

ink_fade :: proc(d: ^Page_Ink,a,b,n: Vec2_f64,color: u32,from_alpha: u8 = 255,to_alpha: u8 = 0) {
	i := len(d.strips)
	append(&d.strips,Arrow_Section{a-n,a+n,from_alpha},Arrow_Section{b-n,b+n,to_alpha})
	append(&d.runs,Ink_Run{i,i+2,color,0,true})
}

ink_round :: proc(d: ^Page_Ink,c,h: Vec2_f64,r: f64,color: u32,width: f64 = 0) {
	start := len(d.edges)
	radius := min(r,h.x,h.y)
	for q in ([4]Vec2_f64{{1,-1},{1,1},{-1,1},{-1,-1}}) {
		x := q.x == q.y
		u := x ? Vec2_f64{0,q.y} : Vec2_f64{q.x,0}
		v := draw_perp(u)
		p := c+q*(h-Vec2_f64{radius,radius})
		// Round the turn from the preceding side's outward normal to u.
		normal := -v
		a := p+normal*radius
		ink_line(d,a-u*(2*((x ? h.y : h.x)-radius)),a)
		if radius > 0 {
			end := p+u*radius
			k := radius*0.55228474983
			append(&d.edges,Draw_Curve{kind=.Cubic,a=a,b=end,u=a+u*k,v=end+normal*k})
		}
	}
	ink_path(d,start,color,width)
}

ink_text :: proc(d: ^Page_Ink,p: ^Proj_Face_2D,at: Vec2_f64,color: u32,stroke: bool) {
	start := len(d.edges)
	origin := (p.bbox.min+p.bbox.max)*0.5
	for lp in p.loops {
		for s in lp.segments {
			x := Draw_Curve{kind=s.kind == .Cubic_Bezier ? .Cubic : .Line,a=s.p0,b=s.p1,u=s.c1,v=s.c2}
			for q in ([4]^Vec2_f64{&x.a,&x.b,&x.u,&x.v}) { q^ = at+(q^-origin)*Vec2_f64{1,-1} }
			append(&d.edges,x)
		}
	}
	ink_path(d,start,color,stroke ? 0.25 : 0)
}

ink_check :: proc(d: ^Page_Ink,c: Vec2_f64,size: f64,color: u32,cross := false) {
	o := Instr_Object{kind=cross ? .Cross : .Check,pos=c-Vec2_f64{size,size}*0.5,scale=size/12}
	for l in instr_symbol_strokes(o) {
		i := len(d.edges)
		ink_line(d,l.a,l.b)
		ink_path(d,i,color,l.width)
	}
}

ink_text_radius :: proc(a: Art_Style,p: ^Proj_Face_2D) -> f64 {
	return max(a.diameter/2,draw_len(p.bbox.max-p.bbox.min)*0.5+max(1,a.width/2+0.5))
}

// A narrow stem with an overhang (such as 1) looks off-center when only
// its extremes are centered. Blend toward the horizontal ink centroid.
// Sample curves only for this estimate, never for drawing or export.
ink_balance :: proc(p: ^Proj_Face_2D,stroke: bool) -> f64 {
	center := (p.bbox.min+p.bbox.max)*0.5
	weight,moment: f64
	for loop in p.loops {
		for s in loop.segments {
			a := s.p0-center
			n := s.kind==.Cubic_Bezier ? 6 : 1
			for i in 1..=n {
				b := s.p1-center
				if i<n {
					b = cubic_bezier_eval(s.p0,s.c1,s.c2,s.p1,f64(i)/f64(n))-center
				}
				w := stroke ? draw_len(b-a) : draw_cross(a,b)
				weight += w
				moment += (a.x+b.x)*w
				a = b
			}
		}
	}
	if abs(weight)<1e-9 { return 0 }
	limit := (p.bbox.max.y-p.bbox.min.y)*0.09
	return clamp(0.75*moment/(weight*(stroke ? 2 : 3)),-limit,limit)
}

ink_badge_text :: proc(d: ^Page_Ink,p: ^Proj_Face_2D,at: Vec2_f64,r,border: f64,a: Art_Style,stroke: bool) {
	if len(p.loops)==0 { return }
	half := (p.bbox.max-p.bbox.min)*0.5
	pad := stroke ? 0.13 : 0.01
	// Keep the entire fade inside the white disc, including on rotated badges.
	inner := r-border/2
	space := max(0,math.sqrt(max(0,inner*inner-(half.y+pad)*(half.y+pad)))-half.x-pad)
	pos := at-Vec2_f64{clamp(ink_balance(p,stroke),-space,space),0}
	ink_text(d,p,pos,a.color,stroke)
	if a.fade>0 && half.y>0 {
		ink_fade(d,pos-{0,half.y*0.75},pos+{0,half.y+pad},{half.x+pad,0},0x1ffffff,0,u8(math.round(255*min(1,a.fade))))
	}
}

ink_badge :: proc(o: Instr_Object,a: Art_Style,p: ^Proj_Face_2D) -> (at: Vec2_f64,r: f64) {
	if o.kind==.Text { return {},a.size.x/2 }
	h := instr_object_half(o)
	d := f64(step_frame_geometry(o).radius)*(1-math.sqrt(0.5))
	at = art_corner(a.corner)*(h-Vec2_f64{d,d})
	r = a.diameter/2
	if p != nil { r = ink_text_radius(a.custom_width ? art_badge_style(o,a) : a,p) }
	return
}

ink_divider :: proc(d: ^Page_Ink,a: Art_Style,pts: []Vec2_f64) {
	phase := f64(0)
	for p,i in pts {
		if i == 0 { continue }
		prev := pts[i-1]
		if !a.dashed { ink_line(d,prev,p); continue }
		length := draw_len(p-prev)
		dir := (p-prev)/length
		period := a.dash+a.gap
		for x := -phase; x < length; x += period {
			if x+a.dash > 0 { ink_line(d,prev+dir*max(0,x),prev+dir*min(length,x+a.dash)) }
		}
		phase = math.mod(phase+length,period)
	}
	ink_path(d,0,a.color,a.width)
}

ink_geometry :: proc(vs: ^Vector_Space_State,o: Instr_Object,vertices: []Vec2_f64 = nil,proposal: Property_Change = {}) -> Page_Ink {
	d := ink_new()
	a := art_style(&vs.str_pool,o)
	if proposal.style.version != 0 { a = proposal.style }
	h := a.size/2
	w := a.width
	q := art_corner(a.corner)
	p: ^Proj_Face_2D
	stroke := false
	if o.kind == .Frame && a.box == .Repeat || o.kind == .Inset && a.badge == .Text || o.kind == .Text {
		content := proposal.content!="" ? proposal.content : art_label(a,o.kind!=.Frame,&vs.str_pool)
		p = vector_space_ensure_label_proj(vs,content,a.height,a.style,a.family)
		stroke = a.family==0 && art_is_stroke(content)
	}
	#partial switch o.kind {
	case .Note:
		content := property_value(&vs.str_pool,o,a,.Note).text
		p = vector_space_ensure_label_proj(vs,content,a.height,a.style,a.family)
		ink_round(&d,{},{48,12},0,0x1fff5e3)
		space := 90-(p.bbox.max.x-p.bbox.min.x)
		at := Vec2_f64{(text_alignment(a.style)-0.5)*space,0}
		ink_text(&d,p,at,a.color,a.family==0 && art_is_stroke(content))
	case .Divider:
		pts := vertices
		if pts == nil { pts = art_points(&vs.str_pool,a.path) }
		ink_divider(&d,a,pts)
	case .Chevron:
		// Keep the two wings in one alpha mask to avoid a hairline at the tip.
		start := h.y-min(h.y,a.fade)
		for sign in ([2]f64{-1,1}) {
			distant := Arrow_Section{{-h.x,sign*h.y},{-h.x,sign*h.y},0}
			near := Arrow_Section{{-h.x*start/h.y,sign*start},{h.x*(1-2*start/h.y),sign*start},255}
			if sign<0 && a.fade>0 { append(&d.strips,distant) }
			if start>0 { append(&d.strips,near) }
			if sign<0 { append(&d.strips,Arrow_Section{{0,0},{h.x,0},255}) }
			if sign>0 && a.fade>0 { append(&d.strips,distant) }
		}
		append(&d.runs,Ink_Run{0,len(d.strips),a.color,0,true})
	case .Frame:
		if a.box == .Plain {
			if w > 0 { ink_round(&d,{},h,0,a.color,w) }
			return d
		}
		c := h*q
		gap := Vec2_f64{4,4}
		if p != nil { gap = (p.bbox.max-p.bbox.min)/2 }
		if w > 0 {
			for j in 0..<2 {
				u := j == 0 ? Vec2_f64{q.x,0} : Vec2_f64{0,q.y}
				t := c-u*(2*h[j])
				end := c-u*(gap[j]+1+w/2)
				fade := min(a.fade,draw_len(end-t))
				i := len(d.edges)
				ink_line(&d,-c,t)
				ink_line(&d,t,end-u*fade)
				ink_path(&d,i,a.color,w)
				if fade > 0 { ink_fade(&d,end-u*fade,end,draw_perp(u)*(w/2),a.color) }
			}
		}
		if p != nil { ink_text(&d,p,c,a.color,stroke) }
		else { ink_check(&d,c,9,a.color) }
	case .Inset,.Text:
		w = min(w,instr_object_half(o).y)
		if o.kind==.Inset && w > 0 {
			ink_round(&d,{},instr_object_half(o)-Vec2_f64{w,w}/2,max(0,f64(step_frame_geometry(o).radius)-w/2),a.color,w)
		}
		if a.badge == .None { return d }
		at,r := ink_badge(o,a,p)
		ink_round(&d,at,{r,r},r,0x1ffffff)
		badge := art_badge_style(o,a,r)
		border := badge.width
		if border>0 { ink_round(&d,at,{r,r},r,badge.color,border) }
		#partial switch a.badge {
		case .Text: ink_badge_text(&d,p,at,r,border,badge,stroke)
		case .Bang:
			i := len(d.edges)
			ink_line(&d,at-{0,0.65*r},at+{0,0.2*r})
			ink_line(&d,at+{0,0.45*r},at+{0,0.62*r})
			ink_path(&d,i,a.color,r*0.23)
		case .Cross,.Checkmark: ink_check(&d,at,1.45*r,a.color,a.badge == .Cross)
		}
	}
	return d
}

ink_pose :: proc(o: Instr_Object) -> (center: Vec2_f64,angle,scale: f64) {
	return o.pos+instr_object_half(o),o.kind == .Inset ? 0 : o.angle,o.kind == .Inset ? 1 : art_scale(o)
}

ink_print :: proc(out: ^[dynamic]Instr_Print_Art,d: Page_Ink,o: Instr_Object,dim: Vec2_f64) {
	c,angle,k := ink_pose(o)
	x := Vec2_f64{math.cos(angle),math.sin(angle)}*k
	y := draw_perp(x)
	for run in d.runs {
		rgba := instr_arrow_fill({color=run.color})|0xff000000
		if run.ribbon {
			sections := slice.clone(d.strips[run.start:run.end],context.temp_allocator)
			for &s in sections { s.a,s.b = c+x*s.a.x+y*s.a.y,c+x*s.b.x+y*s.b.y }
			append(out,Instr_Print_Art{arrow=sections,fill=rgba&0xffffff})
			continue
		}
		loops := make([dynamic]Proj_Loop,context.temp_allocator)
		prev: Vec2_f64
		for edge,i in d.edges[run.start:run.end] {
			if i == 0 || edge.a != prev { append(&loops,Proj_Loop{segments=make([dynamic]Proj_Segment,context.temp_allocator)}) }
			prev = edge.b
			s := Proj_Segment{kind=edge.kind == .Cubic ? .Cubic_Bezier : .Line,p0=edge.a,p1=edge.b,c1=edge.u,c2=edge.v}
			for pt in ([4]^Vec2_f64{&s.p0,&s.p1,&s.c1,&s.c2}) {
				pt^ = (c+x*pt.x+y*pt.y)*(72.0/25.4)
				pt.y = dim.y-pt.y
			}
			append(&loops[len(loops)-1].segments,s)
		}
		v := Instr_Print_Vector{subpaths=loops[:],width=run.width*k*(72.0/25.4),even_odd=!(o.kind == .Page && run.start == 0),round_caps=true}
		if run.width == 0 { v.fill = rgba } else { v.stroke = rgba }
		append(out,Instr_Print_Art{vector=v})
	}
}

ink_canvas :: proc(app: ^App_State,o: Instr_Object,d: Page_Ink,alpha: f32 = 1,layer: u32 = 0) {
	k,b := &app.k3,&app.instr.board
	if !app.renderer.initialized { return }
	c,angle,scale := ink_pose(o)
	pose := instr_canvas_pose(b,c,angle,scale)
	for run,ordinal in d.runs {
		color := instr_arrow_fill({color=run.color}) | (u32(alpha*255)<<24)
		edges := d.edges[:]
		key: u64
		if run.ribbon { key = hash_bytes_simd(mem.slice_to_bytes(d.strips[run.start:run.end]),7) }
		else {
			edges = edges[run.start:run.end]
			key = hash_bytes_simd(mem.slice_to_bytes(edges),run.width == 0 ? 8 : u64(color)+9)
		}
		id := [3]u32{o.id,layer,u32(ordinal)}
		slot,found := k.ink_slots[id]
		if !found || slot.hash != key {
			n := run.end-run.start
			if slot.capacity<n {
				slot.span.first = u32(len(k.records))
				slot.capacity = max(n,slot.capacity*2)
				resize(&k.records,len(k.records)+slot.capacity)
			}
			slot.hash = key
			span := &slot.span
			start := int(span.first)
			span.lines,span.curves = 0,0
			if run.ribbon {
				span.lines = u32(n)
				for section,i in d.strips[run.start:run.end] {
					k.records[start+i] = {ab={f32(section.a.x),f32(section.a.y),f32(section.b.x),f32(section.b.y)},anchor_pad={f32(section.alpha)/255,0}}
				}
			} else {
				for lines in ([2]bool{true,false}) {
					for edge in edges {
						if (edge.kind==.Line)!=lines { continue }
						k.records[start+int(span.lines+span.curves)] = k3_pack_curve_gpu(edge,{},{},run.width>0 ? color : 0,16)
						if lines { span.lines += 1 } else { span.curves += 1 }
					}
				}
			}
			for i in start..<start+n { append(&k.dirty,i) }
			k.generation += 1
			k.ink_slots[id] = slot
		}
		span := slot.span
		if run.ribbon { append(&k.draws,K3_Draw{op=.Ribbon,pose=pose,span=span,color=color}) }
		else if run.width > 0 {
			append(&k.draws,K3_Draw{op=.Stroke,pose=pose,span=span,stroke_hw=f32(run.width*scale)*b.zoom/2})
		} else {
			bounds: BBox2_f64
			init := false
			for edge in edges {
				for p in ([4]Vec2_f64{edge.a,edge.b,edge.u,edge.v}) {
					bbox2_expand_point(&bounds,c+rotate_vec2_cw_deg(p*scale,angle*180/math.PI),&init)
				}
			}
			r := instr_position(b,bounds.min,Vec2(bounds.max-bounds.min))
			r = rect_intersect(b.rect,{r.x0-2,r.y0-2,r.x1+2,r.y1+2})
			append(&k.draws,K3_Draw{op=.Fill,pose=pose,span=span,cover=r})
			k3_cover(k,r,color)
		}
	}
}

page_ink :: proc(o: Instr_Object,style: Instr_Page_Style,number: bool,vs: ^Vector_Space_State = nil) -> Page_Ink {
	d := ink_new()
	p := style
	legacy := p.version == 0
	if legacy { p.background,p.foreground = 0x1262626,0x1ffffff }
	h := instr_object_half(o)
	q := art_corner(p.corner)
	text := fmt.tprintf("%d",o.page)
	unit :: 25.4/72.0
	box := Vec2_f64{max(14,5+f64(len(text))*4),12}*unit
	at := (h-box-Vec2_f64{p.number_inset,p.number_inset})*q
	if !number {
		if p.width <= 0 { return d }
		ink_round(&d,{},h-Vec2_f64{p.inset,p.inset},p.radius,p.color,p.width)
		if !p.hidden {
			limit := at-box*q-q*(1+p.width/2)
			count := 0
			for edge in d.edges {
				x := edge
				inside_a := (x.a.x-limit.x)*q.x > 0 && (x.a.y-limit.y)*q.y > 0
				inside_b := (x.b.x-limit.x)*q.x > 0 && (x.b.y-limit.y)*q.y > 0
				if inside_a && inside_b { continue }
				if inside_a || inside_b {
					j := x.a.x == x.b.x ? 1 : 0
					if inside_a { x.a[j] = limit[j] } else { x.b[j] = limit[j] }
				}
				d.edges[count] = x
				count += 1
			}
			resize(&d.edges,count)
			d.runs[0].end = count
		}
		return d
	}
	if p.hidden { return d }
	ink_round(&d,at,box,0,p.background)
	if p.gradient { ink_fade(&d,at+{0,box.y},at-{0,box.y},{box.x,0},0x1ffffff,105) }
	proj: Proj_Face_2D
	if vs == nil { proj = windows_text_proj(text,"Arial",11*unit,TEXT_BOLD,context.temp_allocator) }
	else {
		family := str_pool_intern(&vs.str_pool,"Arial")
		proj = vector_space_ensure_label_proj(vs,text,11*unit,TEXT_BOLD,family)^
	}
	if legacy { at += Vec2_f64{-8,-4}*unit+((proj.bbox.min+proj.bbox.max)/2)*Vec2_f64{1,-1} }
	ink_text(&d,&proj,at,p.foreground,false)
	return d
}

art_hit :: proc(vs: ^Vector_Space_State,o: Instr_Object,mouse: Vec2_f64,tol: f64) -> bool {
	center,angle,k := ink_pose(o)
	pt := rotate_vec2_cw_deg(mouse-center,-angle*180/math.PI)/k
	a := art_style(&vs.str_pool,o)
	h := a.size/2
	pad := tol/k+a.width/2
	if o.kind==.Text { return draw_len(pt)<=h.x+pad }
	if o.kind == .Inset {
		if a.badge == .None { return false }
		p: ^Proj_Face_2D
		if a.badge == .Text { p = art_projection(vs,a,true) }
		at,r := ink_badge(o,a,p)
		return draw_len(pt-at) <= r+art_badge_style(o,a,r).width/2+tol
	}
	if o.kind == .Frame && a.box != .Plain {
		gap := Vec2_f64{4,4}
		if a.box == .Repeat { b := art_projection(vs,a,false).bbox; gap = (b.max-b.min)/2 }
		delta := pt-h*art_corner(a.corner)
		if abs(delta.x)<=gap.x+pad && abs(delta.y)<=gap.y+pad { return true }
	}
	if abs(pt.x)>h.x+pad || abs(pt.y)>h.y+pad { return false }
	if o.kind == .Frame { return abs(pt.x)>=h.x-pad || abs(pt.y)>=h.y-pad }
	if o.kind == .Divider {
		pts := art_points(&vs.str_pool,a.path)
		for p,i in pts {
			if i == 0 { continue }
			edge := Draw_Curve{kind=.Line,a=pts[i-1],b=p}
			if draw_len(draw_eval(edge,draw_near(edge,pt))-pt)<=pad { return true }
		}
		return false
	}
	return true
}

art_is_stroke :: proc(text: string) -> bool {
	for ch in text { if ch > 127 { return false } }
	return true
}

// Use the printed strokes for hollow objects. The bounding box is only a
// broad-phase test, so a label or step may occupy the empty middle of a frame.
ink_bounds :: proc(vs: ^Vector_Space_State,o: Instr_Object) -> BBox2_f64 {
	b := instr_object_bounds(o)
	if o.kind != .Frame && o.kind != .Inset && o.kind != .Divider && o.kind != .Text { return b }
	a := art_style(&vs.str_pool,o)
	c,angle,k := ink_pose(o)
	r := a.width*k/2
	if o.kind != .Inset {
		b.min -= {r,r}
		b.max += {r,r}
	}
	if o.kind == .Frame && a.box != .Plain || o.kind == .Inset && a.badge != .None {
		d := Vec2_f64{5,5}
		at := a.size*art_corner(a.corner)/2
		p: ^Proj_Face_2D
		if o.kind == .Frame && a.box == .Repeat || o.kind == .Inset && a.badge == .Text {
			p = art_projection(vs,a,o.kind == .Inset)
			d = (p.bbox.max-p.bbox.min)/2
		}
		if o.kind == .Inset {
			at,r = ink_badge(o,a,p)
			r += art_badge_style(o,a,r).width/2
			d = {r,r}
		}
		init := true
		for q in Art_Corner { bbox2_expand_point(&b,c+rotate_vec2_cw_deg((at+d*art_corner(q))*k,angle*180/math.PI),&init) }
	}
	return b
}

ink_intersection :: proc(vs: ^Vector_Space_State,o: Instr_Object,box: BBox2_f64,mask: ^Callout_Mask = nil) -> bool {
	if o.kind==.Arrow && o.arrow_hidden { return false }
	if !draw_overlaps(box,ink_bounds(vs,o)) { return false }
	if o.kind != .Frame && o.kind != .Divider { return true }
	d := ink_geometry(vs,o)
	c,angle,k := ink_pose(o)
	x := Vec2_f64{math.cos(angle),math.sin(angle)}*k
	y := draw_perp(x)
	for run in d.runs {
		n := run.end-run.start
		if run.ribbon { n -= 1 }
		for i in run.start..<run.start+n {
			a,b: Vec2_f64
			r := run.width/2
			if run.ribbon {
				s,t := d.strips[i],d.strips[i+1]
				a,b,r = (s.a+s.b)/2,(t.a+t.b)/2,draw_len(s.a-s.b)/2
			} else { a,b = d.edges[i].a,d.edges[i].b }
			u,v := c+x*a.x+y*a.y,c+x*b.x+y*b.y
			w := Vec2_f64{r,r}*k
			if !draw_box_hit({kind=.Line,a=u,b=v},{box.min-w,box.max+w},true) { continue }
			if mask == nil { return true }
			dir := draw_perp(v-u)*(max(0.2,r*k)/max(1e-9,draw_len(v-u)))
			p,q := Vec2((u-dir-mask.origin)*mask.scale),Vec2((u+dir-mask.origin)*mask.scale)
			t,z := Vec2((v-dir-mask.origin)*mask.scale),Vec2((v+dir-mask.origin)*mask.scale)
			callout_triangle(mask,p,q,t)
			callout_triangle(mask,t,z,q)
		}
	}
	return false
}
