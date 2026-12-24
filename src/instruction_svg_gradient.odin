package main

import "core:encoding/xml"
import "core:math"
import "core:strings"

// The frame maps the unit gradient into artwork coordinates. Linear t is
// local x. Radial t is the circle through the sample, expanding from focus
// (radius zero) to the unit circle at the origin.
SVG_Stop :: struct #packed { offset: f32, color: u32 }
SVG_Gradient_Frame :: struct #packed {
	p,x,y,focus: Vec2_f64,
	radial: u32,
	count: u32,
}
SVG_Gradient :: struct { frame: SVG_Gradient_Frame, stops: []SVG_Stop }
SVG_Gradient_Def :: struct {
	radial,user: bool,
	coords: [5]string,
	transform: string,
	stops: []SVG_Stop,
}
SVG_Gradients :: struct {
	elements: []xml.Element,
	ids: map[string]int,
	child,prev: []int,
	defs: map[int]SVG_Gradient_Def,
}

svg_stop :: proc(el: ^xml.Element) -> (SVG_Stop,bool) {
	color,opacity := svg_attr(el,"stop-color"),svg_attr(el,"stop-opacity")
	for style in strings.split(svg_attr(el,"style"),";",context.temp_allocator) {
		if k := strings.index(style,":"); k >= 0 {
			value := strings.trim_space(style[k+1:])
			switch strings.trim_space(style[:k]) {
			case "stop-color": color = value
			case "stop-opacity": opacity = value
			}
		}
	}
	if color == "" { color = "black" }
	c,ok := svg_solid(color)
	if !ok { return {},false }
	fraction :: proc(text: string,fallback: f64) -> (f64,bool) {
		s := text
		if s == "" { return fallback,true }
		v,valid := svg_number(&s)
		s = strings.trim_space(s)
		if s == "%" { v /= 100 }
		return clamp(v,0,1),valid && (s == "" || s == "%")
	}
	a,alpha_ok := fraction(opacity,1)
	t,offset_ok := fraction(svg_attr(el,"offset"),0)
	return {f32(t),(c&0xffffff) | u32(math.round(f64(c>>24)*a))<<24},alpha_ok && offset_ok
}

svg_gradient_def :: proc(src: ^SVG_Gradients,index,depth: int) -> (SVG_Gradient_Def,bool) {
	if cached,ok := src.defs[index]; ok { return cached,true }
	el := &src.elements[index]
	if depth >= 64 || (el.ident != "linearGradient" && el.ident != "radialGradient") { return {},false }
	d: SVG_Gradient_Def
	ref := svg_attr(el,"href")
	if ref == "" { ref = svg_attr(el,"xlink:href") }
	if ref != "" {
		if len(ref) < 2 || ref[0] != '#' { return {},false }
		parent,found := src.ids[ref[1:]]
		if !found { return {},false }
		base,ok := svg_gradient_def(src,parent,depth+1)
		if !ok { return {},false }
		d = base
	}
	radial := el.ident == "radialGradient"
	if radial != d.radial { d.coords = {} }
	d.radial = radial
	switch svg_attr(el,"gradientUnits") {
	case "":
	case "userSpaceOnUse": d.user = true
	case "objectBoundingBox": d.user = false
	case: return {},false
	}
	spread := svg_attr(el,"spreadMethod")
	if spread != "" && spread != "pad" { return {},false }
	if transform := svg_attr(el,"gradientTransform"); transform != "" { d.transform = transform }
	keys := [5]string{"x1","y1","x2","y2",""}
	if radial {
		keys = {"cx","cy","r","fx","fy"}
		if fr := svg_attr(el,"fr"); fr != "" && fr != "0" && fr != "0%" { return {},false }
	}
	for key,i in keys {
		if key == "" { continue }
		if v := svg_attr(el,key); v != "" { d.coords[i] = v }
	}
	stops := make([dynamic]SVG_Stop,context.temp_allocator)
	for j := src.child[index]; j != 0; j = src.prev[j] {
		if src.elements[j].ident != "stop" { continue }
		stop,ok := svg_stop(&src.elements[j])
		if !ok { return {},false }
		append(&stops,stop)
	}
	if len(stops) > 0 {
		// The XML reader links siblings in reverse order.
		for i in 0..<len(stops)/2 {
			j := len(stops)-1-i
			stops[i],stops[j] = stops[j],stops[i]
		}
		for i in 1..<len(stops) { stops[i].offset = max(stops[i].offset,stops[i-1].offset) }
		d.stops = stops[:]
	}
	src.defs[index] = d
	return d,true
}

svg_local :: proc(p,x,y: Vec2_f64) -> Vec2_f64 {
	return Vec2_f64{draw_cross(p,y),draw_cross(x,p)}/draw_cross(x,y)
}

// Object bounds precede the element transform and exclude the stroke.
svg_object_bounds :: proc(curves: []Draw_Curve,f: SVG_Frame) -> BBox2_f64 {
	box: BBox2_f64
	init := false
	for src in curves {
		c := src
		c.a,c.b = svg_local(c.a-f.p,f.x,f.y),svg_local(c.b-f.p,f.x,f.y)
		if c.kind != .Line { c.u = svg_local(c.u-f.p,f.x,f.y) }
		if c.kind == .Cubic { c.v = svg_local(c.v-f.p,f.x,f.y) }
		else if draw_cross(f.x,f.y) < 0 { c.v.x = -c.v.x }
		b := draw_bounds(c)
		bbox2_expand_point(&box,b.min,&init)
		bbox2_expand_point(&box,b.max,&init)
	}
	return box
}

svg_resolve_gradient :: proc(src: ^SVG_Gradients,ref: string,f: SVG_Frame,curves: []Draw_Curve) -> (^SVG_Gradient,bool) {
	index,found := src.ids[ref]
	if !found { return nil,false }
	d,ok := svg_gradient_def(src,index,0)
	if !ok || len(d.stops) == 0 { return nil,false }
	frame := f
	extent := f.viewport
	if !d.user {
		b := svg_object_bounds(curves,f)
		size := b.max-b.min
		if min(size.x,size.y) <= 1e-12 { return nil,true }
		frame.p += svg_vector(f,b.min)
		frame.x *= size.x
		frame.y *= size.y
		extent = {1,1}
	}
	if !svg_transform(&frame,d.transform) { return nil,false }
	values := [5]f64{0,0,extent.x,0,0}
	radius := draw_len(extent)/math.sqrt(2.0)
	if d.radial { values = {extent.x/2,extent.y/2,radius/2,0,0} }
	for s,i in d.coords {
		if s == "" {
			if d.radial && i >= 3 { values[i] = values[i-3] }
			continue
		}
		v := strings.trim_space(s)
		if strings.has_suffix(v,"%") {
			v = v[:len(v)-1]
			n,valid := svg_number(&v)
			if !valid || v != "" { return nil,false }
			axis := d.radial && i == 2 ? radius : extent[i >= 3 && d.radial ? i-3 : i%2]
			values[i] = n*axis/100
		} else {
			n,valid := svg_parse_length(v)
			if !valid { return nil,false }
			values[i] = n
		}
	}
	origin := Vec2_f64{values[0],values[1]}
	axis := Vec2_f64{values[2],values[3]}-origin
	focus: Vec2_f64
	if d.radial {
		if values[2] < 0 { return nil,false }
		axis = {values[2],0}
		if values[2] > 0 {
			focus = (Vec2_f64{values[3],values[4]}-origin)/values[2]
			if length := draw_len(focus); length >= 1 { focus *= 0.99999/length }
		}
	}
	stops := d.stops
	if axis == {} {
		// A zero-length or zero-radius gradient paints the final stop.
		stops = stops[len(stops)-1:]
		axis = {1,0}
	}
	g := new(SVG_Gradient,context.temp_allocator)
	g.stops = stops
	g.frame = {p=frame.p+svg_vector(frame,origin),x=svg_vector(frame,axis),y=svg_vector(frame,draw_perp(axis)),
	           focus=focus,radial=u32(d.radial),count=u32(len(stops))}
	return g,svg_gradient_valid(g^)
}

svg_gradient_valid :: proc(g: SVG_Gradient) -> bool {
	f := g.frame
	if f.radial > 1 || !(draw_len(f.focus) < 1) || !(math.abs(draw_cross(f.x,f.y)) > 1e-30) { return false }
	for v in ([3]Vec2_f64{f.p,f.x,f.y}) {
		if !(math.abs(v.x) < 1e20 && math.abs(v.y) < 1e20) { return false }
	}
	return len(g.stops) > 0
}
