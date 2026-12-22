package main

import "core:math"
import "core:mem"
import "core:os"
import "core:strings"

// Instructions keep the painted shapes in document order. Arrange consumes
// only the analytic curves from the same reader.
SVG_Paint :: struct { fill,stroke: u32, width: f64, round_caps,even_odd: bool }
SVG_Shape :: struct { begin,end: int, paint: SVG_Paint }

svg_solid :: proc(value: string) -> (u32,bool) {
	s := strings.to_lower(strings.trim_space(value),context.temp_allocator)
	switch s {
	case "none","transparent": return 0,true
	case "black","currentcolor": s = "#000000"
	case "white": s = "#ffffff"
	case "red": s = "#ff0000"
	case "orange": s = "#ffa500"
	case "yellow": s = "#ffff00"
	case "green": s = "#008000"
	case "blue": s = "#0000ff"
	case "purple": s = "#800080"
	case "gray","grey": s = "#808080"
	}
	if strings.has_prefix(s,"rgb(") && strings.has_suffix(s,")") {
		args := s[4:len(s)-1]
		rgb: [3]u8
		for &x in rgb {
			v,ok := svg_number(&args)
			if !ok { return 0,false }
			if strings.has_prefix(args,"%") { args = args[1:]; v *= 2.55 }
			x = u8(math.round(clamp(v,0,255)))
		}
		return pack_rgba8(rgb[0],rgb[1],rgb[2],255),true
	}
	short: [6]u8
	if len(s) == 4 && s[0] == '#' {
		for &x,i in short { x = s[1+i/2] }
		s = string(short[:])
	}
	rgb,ok := instr_color(s)
	return pack_rgba8(u8(rgb>>16),u8(rgb>>8),u8(rgb),255),ok && rgb != 0
}

svg_paint_set :: proc(p: ^SVG_Paint,key,value: string) -> bool {
	if value == "inherit" { return true }
	switch key {
	case "fill","stroke":
		color,ok := svg_solid(value)
		if !ok { return false }
		if key == "fill" { p.fill = color } else { p.stroke = color }
	case "stroke-width":
		w,ok := svg_parse_length(value)
		if !ok || w < 0 { return false }
		p.width = w
	case "stroke-linecap": p.round_caps = value == "round"
	case "fill-rule": p.even_odd = value == "evenodd"
	case "clip-path","mask","filter","stroke-dasharray": return value == "none"
	case "opacity","fill-opacity","stroke-opacity":
		s := value
		v,ok := svg_number(&s)
		return ok && (v == 1 && s == "" || v == 100 && s == "%")
	}
	return true
}

// Compact analytic SVG blob interned once in the project's byte pool.
// Stored packed so unaligned pool slices are read directly without copying.
SVG_BLOB_MAGIC :: u32(0x31475653)
SVG_FLAG_ROUND_CAPS :: u32(1)
SVG_FLAG_EVEN_ODD :: u32(2)

SVG_Blob_Header :: struct #packed {
	magic,shape_count,curve_count: u32,
}

SVG_Blob_Shape :: struct #packed {
	begin,end,fill,stroke: u32,
	width: f64,
	flags: u32,
}

SVG_Blob_Curve :: struct #packed {
	a,b,u,v: Vec2_f64,
	kind: Draw_Kind,
}

Instr_SVG_Data :: struct { bytes: []u8, size: Vec2_f64 }
Instr_SVG :: struct { size: Vec2_f64, id: u32 }
#assert(size_of(Instr_SVG) <= 96)
SVG_IMPORT_ERROR :: "Cannot import SVG. Use solid fills and strokes, convert text to paths and expand effects."

instr_svg :: proc(o: Instr_Object) -> (g: Instr_SVG) {
	payload := o.text
	mem.copy(&g,&payload[0],size_of(g))
	return
}

instr_svg_valid :: proc(o: Instr_Object) -> bool {
	g := instr_svg(o)
	return g.id != 0 && min(g.size.x,g.size.y) > 0 && max(g.size.x,g.size.y) <= 1e6
}

instr_svg_curve :: proc(c: SVG_Blob_Curve) -> Draw_Curve {
	return {a=c.a,b=c.b,u=c.u,v=c.v,kind=c.kind}
}

instr_svg_unpack :: proc(raw: []u8) -> (shapes: []SVG_Blob_Shape,curves: []SVG_Blob_Curve,ok: bool) {
	if len(raw) < size_of(SVG_Blob_Header) { return }
	hdr: SVG_Blob_Header
	mem.copy(&hdr,raw_data(raw),size_of(hdr))
	if hdr.magic != SVG_BLOB_MAGIC || hdr.shape_count == 0 || hdr.curve_count == 0 { return }
	sbytes := int(hdr.shape_count)*size_of(SVG_Blob_Shape)
	cbytes := int(hdr.curve_count)*size_of(SVG_Blob_Curve)
	if len(raw) != size_of(SVG_Blob_Header)+sbytes+cbytes { return }
	base := raw_data(raw)
	shapes = (cast([^]SVG_Blob_Shape)(&base[size_of(SVG_Blob_Header)]))[:hdr.shape_count]
	curves = (cast([^]SVG_Blob_Curve)(&base[size_of(SVG_Blob_Header)+sbytes]))[:hdr.curve_count]
	return shapes,curves,true
}

instr_svg_blob_valid :: proc(sp: ^String_Pool,o: Instr_Object) -> bool {
	if !instr_svg_valid(o) { return false }
	shapes,curves,ok := instr_svg_unpack(transmute([]u8)str_pool_get(sp,instr_svg(o).id))
	if !ok { return false }
	for sh in shapes {
		if sh.begin >= sh.end || int(sh.end) > len(curves) || !(sh.width >= 0 && sh.width < 1e9) { return false }
	}
	for c in curves {
		if c.kind > .Circle || !draw_valid(instr_svg_curve(c)) { return false }
	}
	return true
}

instr_svg_subpath_end :: proc(curves: []SVG_Blob_Curve,start: int) -> (stop: int,closed: bool) {
	stop = start+1
	if curves[start].kind == .Circle { return stop,true }
	for stop < len(curves) && curves[stop].kind != .Circle &&
	    draw_len(curves[stop-1].b-curves[stop].a) < 1e-5 {
		stop += 1
	}
	return stop,draw_len(curves[start].a-curves[stop-1].b) < 1e-5
}

instr_read_svg :: proc(path: string,allocator: mem.Allocator) -> Instr_SVG_Data {
	data,err := os.read_entire_file(path,context.temp_allocator)
	if err != nil || len(data) == 0 { return {} }
	curves := make([dynamic]Draw_Curve,context.temp_allocator)
	shapes := make([dynamic]SVG_Shape,context.temp_allocator)
	if !svg_read(data,.Cut,&curves,&shapes) || len(shapes) == 0 { return {} }
	box: BBox2_f64
	init := false
	shape_count,curve_count := 0,0
	for sh in shapes {
		p := sh.paint
		if p.fill == 0 && (p.stroke == 0 || p.width <= 0) { continue }
		if sh.begin >= sh.end { continue }
		shape_count += 1
		curve_count += sh.end-sh.begin
		for c in curves[sh.begin:sh.end] {
			if !draw_valid(c) { return {} }
			b := draw_bounds(c)
			if p.stroke != 0 && p.width > 0 {
				r := p.width*0.5
				pad := Vec2_f64{r,r}
				if !p.round_caps && c.kind == .Line && draw_len(c.b-c.a) > 1e-10 {
					n := draw_perp(c.b-c.a)*(r/draw_len(c.b-c.a))
					pad = {math.abs(n.x),math.abs(n.y)}
				}
				b.min -= pad
				b.max += pad
			}
			bbox2_expand_point(&box,b.min,&init)
			bbox2_expand_point(&box,b.max,&init)
		}
	}
	if shape_count == 0 || curve_count == 0 { return {} }
	size := box.max-box.min
	if !(min(size.x,size.y) > 0 && max(size.x,size.y) < 1e9) { return {} }
	// Normalize once to 26 mm on the longest side, keeping exact analytic curves.
	center := (box.min+box.max)*0.5
	k := 26/max(size.x,size.y)
	total := size_of(SVG_Blob_Header)+shape_count*size_of(SVG_Blob_Shape)+curve_count*size_of(SVG_Blob_Curve)
	out := make([]u8,total,allocator)
	hdr := SVG_Blob_Header{magic=SVG_BLOB_MAGIC,shape_count=u32(shape_count),curve_count=u32(curve_count)}
	mem.copy(raw_data(out),&hdr,size_of(hdr))
	s_dst := (cast([^]SVG_Blob_Shape)(&out[size_of(SVG_Blob_Header)]))[:shape_count]
	c_dst := (cast([^]SVG_Blob_Curve)(&out[size_of(SVG_Blob_Header)+shape_count*size_of(SVG_Blob_Shape)]))[:curve_count]
	si,ci := 0,0
	for sh in shapes {
		p := sh.paint
		if (p.fill == 0 && (p.stroke == 0 || p.width <= 0)) || sh.begin >= sh.end { continue }
		begin := u32(ci)
		for src in curves[sh.begin:sh.end] {
			c := SVG_Blob_Curve{a=(src.a-center)*k,b=(src.b-center)*k,u=src.u,v=src.v,kind=src.kind}
			if c.kind != .Line { c.u = (src.u-center)*k }
			if c.kind == .Cubic { c.v = (src.v-center)*k }
			if !draw_valid(instr_svg_curve(c)) { delete(out,allocator); return {} }
			c_dst[ci] = c
			ci += 1
		}
		flags := (p.round_caps ? SVG_FLAG_ROUND_CAPS : 0) | (p.even_odd ? SVG_FLAG_EVEN_ODD : 0)
		s_dst[si] = {begin=begin,end=u32(ci),fill=p.fill,stroke=p.stroke,width=p.width*k,flags=flags}
		si += 1
	}
	return {out,size*k}
}

instr_import_svg :: proc(app: ^App_State,c: Cmd_Instr) -> bool {
	s := &app.instr
	data: Instr_SVG_Data
	if c.graphic != nil { data = c.graphic^ }
	else if app.headless {
		data = instr_read_svg(c.text,context.temp_allocator)
		if len(data.bytes) == 0 { app_set_status(app,SVG_IMPORT_ERROR); return false }
	} else {
		path,ok := platform_dialog_file(app.dialog_ctx,false,"",context.temp_allocator,"svg")
		if !ok { return false }
		return app_dispatch_async_load(app,.Instruction_SVG,path)
	}
	if app.draw.tool == .Nodes || app.draw.parts_only { _ = instr_art_command(app,{action=.Tool,tool=.Off}) }
	g := Instr_SVG{size=data.size,id=str_pool_intern(&app.vector_space.str_pool,string(data.bytes))}
	o := Instr_Object{kind=.SVG,pos=Vec2_f64(c.delta.xy)}
	mem.copy(&o.text[0],&g,size_of(g))
	if c.keep {
		// Prefer the current viewport, falling back to the active step when
		// the canvas has not opened yet or its center lies between pages.
		board := &s.board
		center := Vec2_f64{}
		if board.zoom > 0 { center = Vec2_f64(instr_center(s,{}).xy) }
		if board.zoom <= 0 || instr_host(s,center) == 0 {
			if !instr_draft(s) {
				v := s.views[s.active]
				center = v.pos+instr_half(v)
			} else if page := instr_page(s,s.pages); page != nil {
				center = page.pos+instr_paper(page.format)*0.5
			}
		}
		if page := instr_page(s,instr_host(s,center)); page != nil {
			size := instr_paper(page.format)
			left := s.manual_maps || s.maps_disabled ? f64(4) : instr_strip(size,s.map_percent)
			center.x = clamp(center.x,page.pos.x+left+g.size.x/2,page.pos.x+size.x-4-g.size.x/2)
			center.y = clamp(center.y,page.pos.y+4+g.size.y/2,page.pos.y+size.y-4-g.size.y/2)
		}
		o.pos = center-g.size*0.5
		if board.zoom > 0 {
			p := canvas_screen({board.rect.x0,board.rect.y0},board.pan,board.zoom,center)
			if !rect_contains(board.rect,p) { canvas_navigate(&board.pan,&board.zoom,rect_center(board.rect)-p,0,{}) }
		}
	}
	o.page = instr_host(s,o.pos+g.size*0.5)
	s.next_object += 1
	o.id = s.next_object
	append(&s.objects,o)
	clear(&s.selected)
	s.selected[instr_object_id(o)] = true
	s.rope_edit,s.rope_nodes = 0,false
	rope_only(s,-1)
	s.changed = true
	app_set_status(app,"SVG added · G move · R rotate · S scale")
	return true
}

instr_svg_frame :: proc(o: Instr_Object) -> SVG_Frame {
	k := o.scale == 0 ? f64(1) : o.scale
	x := Vec2_f64{math.cos(o.angle),math.sin(o.angle)}*k
	return {x=x,y=draw_perp(x),p=o.pos+instr_object_half(o)}
}

// Pack each SVG's analytic curves once into K3's retained GPU buffer.
// Moving, rotating, scaling or duplicating only updates per-draw placement.
// Map contours and SVG artwork share the Instructions curve buffer.
instr_vector_begin :: proc(app: ^App_State) {
	k,sp := &app.k3,&app.vector_space.str_pool
	if k.allocator.procedure == nil { k3_frame_begin(k,app.allocator) }
	if !k.instructions_mode || k.topology != app.instr.generation || len(sp.hashes) < k.svg_pool_len {
		k.instructions_mode,k.topology = true,app.instr.generation
		k.source_ptr = nil
		clear(&k.parts)
		clear(&k.records)
		clear(&k.svg_shapes)
		clear(&k.svg_entries)
		clear(&k.ribbons)
		clear(&k.lettering)
		k.note_box,k.callout_box = {},{}
		clear(&k.dirty)
		instr_reset_map_refs(k)
		k.full_upload = true
		k.generation += 1
	}
	k.svg_pool_len = len(sp.hashes)
	k.cb.zoom = app.instr.board.zoom
	k.cb.dim_alpha = app.draw.tool == .Nodes ? (1-CANVAS_EDIT_ALPHA) : (app.draw.parts_only ? CANVAS_PARTS_ALPHA : 1)
	k.cb.copy_alpha = app.draw.tool == .Nodes ? (1-CANVAS_EDIT_ALPHA) : 1
}

instr_svg_k3_cache :: proc(k: ^K3_Frame_List,sp: ^String_Pool,id: u32) -> ([]K3_SVG_Shape,bool) {
	if id == 0 || int(id) > len(sp.hashes) { return nil,false }
	hash := sp.hashes[id-1]
	if entry,ok := k.svg_entries[id]; ok {
		if entry.hash == hash { return k.svg_shapes[entry.first:entry.first+entry.count],true }
	}
	shapes,curves,ok := instr_svg_unpack(transmute([]u8)str_pool_get(sp,id))
	if !ok { return nil,false }
	first_shape := u32(len(k.svg_shapes))
	anchors := make([dynamic][2]f32,context.temp_allocator)
	caps := make([dynamic]u32,context.temp_allocator)
	for sh in shapes {
		slice_curves := curves[sh.begin:sh.end]
		round_caps := sh.flags & SVG_FLAG_ROUND_CAPS != 0
		even_odd := sh.flags & SVG_FLAG_EVEN_ODD != 0
		resize(&anchors,len(slice_curves))
		resize(&caps,len(slice_curves))
		for start := 0; start < len(slice_curves); {
			stop,closed := instr_svg_subpath_end(slice_curves,start)
			anchor := [2]f32{f32(slice_curves[start].a.x),f32(slice_curves[start].a.y)}
			for j in start ..< stop {
				anchors[j] = anchor
				caps[j] = 0
			}
			if !closed && !round_caps {
				caps[start] |= 4096
				caps[stop-1] |= 8192
			}
			start = stop
		}
		span := K3_Range{first=u32(len(k.records))}
		for lines in ([2]bool{true,false}) {
			for bc,j in slice_curves {
				if (bc.kind == .Line) != lines { continue }
				append(&k.records,k3_pack_curve_gpu(instr_svg_curve(bc),{},anchors[j],sh.stroke,16|caps[j]))
				if lines { span.lines += 1 } else { span.curves += 1 }
			}
		}
		append(&k.svg_shapes,K3_SVG_Shape{span=span,fill=sh.fill,stroke=sh.stroke,width=sh.width,even_odd=even_odd})
	}
	count := u32(len(k.svg_shapes))-first_shape
	k.svg_entries[id] = {hash=hash,first=first_shape,count=count}
	k.full_upload = true
	k.generation += 1
	return k.svg_shapes[first_shape:first_shape+count],true
}

instr_draw_svg :: proc(app: ^App_State,o: Instr_Object) {
	ui,c := &app.ui,&app.instr.board
	b := instr_object_bounds(o)
	r := instr_position(c,b.min,Vec2(b.max-b.min))
	if !instr_box_hit(c.rect,r) { return }
	f := instr_svg_frame(o)
	origin := Vec2{c.rect.x0,c.rect.y0}
	if app.renderer.initialized {
		k := &app.k3
		if shapes,ok := instr_svg_k3_cache(k,&app.vector_space.str_pool,instr_svg(o).id); ok {
			scale := o.scale == 0 ? f64(1) : o.scale
			pose := K3_Placement{origin=canvas_screen(origin,c.pan,c.zoom,f.p),rotation={f32(f.x.x),f32(f.x.y)}}
			cover := Rect{r.x0-2,r.y0-2,r.x1+2,r.y1+2}
			for sh in shapes {
				if sh.fill != 0 {
					append(&k.draws,
						K3_Draw{op=sh.even_odd ? .Fill : .Fill_Nonzero,span=sh.span,pose=pose,cover=cover},
						K3_Draw{op=sh.even_odd ? .Cover : .Cover_Nonzero,cover=cover,color=sh.fill},
					)
				}
				if sh.stroke != 0 && sh.width > 0 {
					hw := max(f32(0.5),f32(sh.width*scale*0.5)*c.zoom)
					append(&k.draws,K3_Draw{op=.Stroke,span=sh.span,pose=pose,stroke_hw=hw})
				}
			}
		}
	}
	if app.instr.selected[instr_object_id(o)] {
		h := instr_svg(o).size*0.5
		prev := canvas_screen(origin,c.pan,c.zoom,f.p+svg_vector(f,{-h.x,h.y}))
		for v in ([4]Vec2_f64{-h,{h.x,-h.y},h,{-h.x,h.y}}) {
			next := canvas_screen(origin,c.pan,c.zoom,f.p+svg_vector(f,v))
			overlay_line(app,c.rect,prev,next,ui_theme_color(ui,.Selection_Outline),2)
			prev = next
		}
	}
}

// Emit native Bezier & line subpaths for both PDF and Windows GDI export.
instr_print_svg :: proc(out: ^[dynamic]Instr_Print_Art,o: Instr_Object,raw: []u8,dim: Vec2_f64) {
	shapes,curves,ok := instr_svg_unpack(raw)
	if !ok { return }
	f := instr_svg_frame(o)
	scale := o.scale == 0 ? f64(1) : o.scale
	pt :: proc(f: SVG_Frame,dim,v: Vec2_f64) -> Vec2_f64 {
		p := (f.p+svg_vector(f,v))*(72.0/25.4)
		return {p.x,dim.y-p.y}
	}
	for sh in shapes {
		slice_curves := curves[sh.begin:sh.end]
		subpaths := make([dynamic]Proj_Loop,context.temp_allocator)
		for start := 0; start < len(slice_curves); {
			stop,closed := instr_svg_subpath_end(slice_curves,start)
			segs := make([dynamic]Proj_Segment,context.temp_allocator)
			for bc in slice_curves[start:stop] {
				switch bc.kind {
				case .Line:
					append(&segs,Proj_Segment{kind=.Line,p0=pt(f,dim,bc.a),p1=pt(f,dim,bc.b)})
				case .Cubic:
					append(&segs,Proj_Segment{kind=.Cubic_Bezier,p0=pt(f,dim,bc.a),c1=pt(f,dim,bc.u),c2=pt(f,dim,bc.v),p1=pt(f,dim,bc.b)})
				case .Arc,.Circle:
					rx := bc.a-bc.u
					ry := draw_perp(rx)
					sw := bc.kind == .Circle && bc.v.x == 0 ? 2*math.PI : bc.v.x
					n := max(1,int(math.ceil(math.abs(sw)/(math.PI/4))))
					step := sw/f64(n)
					k := 4.0/3*math.tan(step/4)
					for j in 0 ..< n {
						t0,t1 := f64(j)*step,f64(j+1)*step
						a := bc.u+rx*math.cos(t0)+ry*math.sin(t0)
						b := bc.u+rx*math.cos(t1)+ry*math.sin(t1)
						da := ry*math.cos(t0)-rx*math.sin(t0)
						db := ry*math.cos(t1)-rx*math.sin(t1)
						p0 := j == 0 ? pt(f,dim,bc.a) : pt(f,dim,a)
						p1 := j+1 == n ? pt(f,dim,bc.kind == .Circle ? bc.a : bc.b) : pt(f,dim,b)
						append(&segs,Proj_Segment{kind=.Cubic_Bezier,p0=p0,c1=pt(f,dim,a+da*k),c2=pt(f,dim,b-db*k),p1=p1})
					}
				}
			}
			append(&subpaths,Proj_Loop{segments=segs,is_outer=closed})
			start = stop
		}
		if len(subpaths) == 0 { continue }
		append(out,Instr_Print_Art{
			vector={
				subpaths=subpaths[:],
				fill=sh.fill,
				stroke=sh.stroke,
				width=sh.width*scale*(72.0/25.4),
				round_caps=sh.flags & SVG_FLAG_ROUND_CAPS != 0,
				even_odd=sh.flags & SVG_FLAG_EVEN_ODD != 0,
			},
		})
	}
}
