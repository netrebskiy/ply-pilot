package main

import "core:math"
import "core:mem"
import "core:os"
import "core:strings"

// Instructions keep the painted shapes in document order. Arrange consumes
// only the analytic curves from the same reader.
SVG_Paint :: struct { fill,stroke: u32, width: f64, round_caps,even_odd: bool, refs: [2]string }
SVG_Shape :: struct { begin,end: int, paint: SVG_Paint, gradients: [2]^SVG_Gradient }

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
		i := key == "fill" ? 0 : 1
		s := strings.trim_space(value)
		color := u32(0xffffffff)
		p.refs[i] = ""
		if strings.has_prefix(s,"url(") && strings.has_suffix(s,")") {
			ref := strings.trim(strings.trim_space(s[4:len(s)-1]),"\"'")
			if len(ref) < 2 || ref[0] != '#' { return false }
			p.refs[i] = ref[1:]
		} else {
			ok: bool
			color,ok = svg_solid(s)
			if !ok { return false }
		}
		if i == 0 { p.fill = color } else { p.stroke = color }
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
SVG_GRADIENT_MAGIC :: u32(0x32475653)
SVG_FLAG_FILL_GRADIENT :: u32(4)
SVG_FLAG_STROKE_GRADIENT :: u32(8)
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
Instr_SVG :: struct { size: Vec2_f64, id,tint: u32 }
#assert(size_of(Instr_SVG) <= 96)
SVG_IMPORT_ERROR :: "Cannot import SVG. Use solid colors or linear and radial gradients, convert text to paths and expand other effects."

instr_svg :: proc(o: Instr_Object) -> (g: Instr_SVG) {
	payload := o.text
	mem.copy(&g,&payload[0],size_of(g))
	return
}

instr_svg_valid :: proc(o: Instr_Object) -> bool {
	g := instr_svg(o)
	return g.id != 0 && (g.tint==0 || g.tint>>24==1) && min(g.size.x,g.size.y) > 0 && max(g.size.x,g.size.y) <= 1e6
}

instr_svg_curve :: proc(c: SVG_Blob_Curve) -> Draw_Curve {
	return {a=c.a,b=c.b,u=c.u,v=c.v,kind=c.kind}
}

instr_svg_unpack :: proc(raw: []u8) -> (shapes: []SVG_Blob_Shape,curves: []SVG_Blob_Curve,ok: bool) {
	if len(raw) < size_of(SVG_Blob_Header) { return }
	hdr: SVG_Blob_Header
	mem.copy(&hdr,raw_data(raw),size_of(hdr))
	if (hdr.magic != SVG_BLOB_MAGIC && hdr.magic != SVG_GRADIENT_MAGIC) || hdr.shape_count == 0 || hdr.curve_count == 0 { return }
	sbytes := int(hdr.shape_count)*size_of(SVG_Blob_Shape)
	cbytes := int(hdr.curve_count)*size_of(SVG_Blob_Curve)
	end := size_of(SVG_Blob_Header)+sbytes+cbytes
	if len(raw) < end || (hdr.magic == SVG_BLOB_MAGIC && len(raw) != end) { return }
	base := raw_data(raw)
	shapes = (cast([^]SVG_Blob_Shape)(&base[size_of(SVG_Blob_Header)]))[:hdr.shape_count]
	curves = (cast([^]SVG_Blob_Curve)(&base[size_of(SVG_Blob_Header)+sbytes]))[:hdr.curve_count]
	return shapes,curves,true
}

// SVG2 appends a frame and its ordered stops for each flagged paint.
// The corresponding color field holds its byte offset into this blob.
svg_gradient_at :: proc(raw: []u8,offset: u32) -> SVG_Gradient {
	at := int(offset)
	if at+size_of(SVG_Gradient_Frame) > len(raw) { return {} }
	f := (cast(^SVG_Gradient_Frame)&raw[at])^
	at += size_of(f)
	if f.count == 0 || at+int(f.count)*size_of(SVG_Stop) > len(raw) { return {} }
	return {f,(cast([^]SVG_Stop)&raw[at])[:f.count]}
}

instr_svg_blob_valid :: proc(sp: ^String_Pool,o: Instr_Object) -> bool {
	if !instr_svg_valid(o) { return false }
	return instr_svg_data_valid(transmute([]u8)str_pool_get(sp,instr_svg(o).id))
}

instr_svg_data_valid :: proc(raw: []u8) -> bool {
	shapes,curves,ok := instr_svg_unpack(raw)
	if !ok { return false }
	at := size_of(SVG_Blob_Header)+len(shapes)*size_of(SVG_Blob_Shape)+len(curves)*size_of(SVG_Blob_Curve)
	for sh in shapes {
		for flag,i in ([2]u32{SVG_FLAG_FILL_GRADIENT,SVG_FLAG_STROKE_GRADIENT}) {
			if sh.flags & flag == 0 { continue }
			offset := i == 0 ? sh.fill : sh.stroke
			if int(offset) != at { return false }
			g := svg_gradient_at(raw,offset)
			if !svg_gradient_valid(g) { return false }
			last: f32
			for stop in g.stops {
				if !(stop.offset >= last && stop.offset <= 1) { return false }
				last = stop.offset
			}
			at += size_of(g.frame)+len(g.stops)*size_of(SVG_Stop)
		}
		if sh.begin >= sh.end || int(sh.end) > len(curves) || !(sh.width >= 0 && sh.width < 1e9) { return false }
	}
	if at != len(raw) { return false }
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
	if err != nil { return {} }
	return instr_parse_svg(data,allocator)
}

instr_parse_svg :: proc(data: []u8,allocator: mem.Allocator) -> Instr_SVG_Data {
	curves := make([dynamic]Draw_Curve,context.temp_allocator)
	shapes := make([dynamic]SVG_Shape,context.temp_allocator)
	if !svg_read(data,.Cut,&curves,&shapes) || len(shapes) == 0 { return {} }
	box: BBox2_f64
	init := false
	curve_count,extra := 0,0
	for sh in shapes {
		p := sh.paint
		for g in sh.gradients {
			if g != nil { extra += size_of(g.frame)+len(g.stops)*size_of(SVG_Stop) }
		}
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
	size := box.max-box.min
	if !(min(size.x,size.y) > 0 && max(size.x,size.y) < 1e9) { return {} }
	// Normalize once to 26 mm on the longest side, keeping exact analytic curves.
	center := (box.min+box.max)*0.5
	k := 26/max(size.x,size.y)
	total := size_of(SVG_Blob_Header)+len(shapes)*size_of(SVG_Blob_Shape)+curve_count*size_of(SVG_Blob_Curve)
	// Bound expansion from repeated references to large stop lists.
	if extra > 64*1024*1024 || total+extra > int(max(u32)) { return {} }
	out := make([]u8,total+extra,allocator)
	hdr := SVG_Blob_Header{magic=extra > 0 ? SVG_GRADIENT_MAGIC : SVG_BLOB_MAGIC,shape_count=u32(len(shapes)),curve_count=u32(curve_count)}
	mem.copy(raw_data(out),&hdr,size_of(hdr))
	s_dst := (cast([^]SVG_Blob_Shape)(&out[size_of(SVG_Blob_Header)]))[:len(shapes)]
	c_dst := (cast([^]SVG_Blob_Curve)(&out[size_of(SVG_Blob_Header)+len(shapes)*size_of(SVG_Blob_Shape)]))[:curve_count]
	ci := 0
	for sh,si in shapes {
		p := sh.paint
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
		for g,i in sh.gradients {
			if g == nil { continue }
			f := g.frame
			f.p,f.x,f.y = (f.p-center)*k,f.x*k,f.y*k
			if !svg_gradient_valid({f,g.stops}) { delete(out,allocator); return {} }
			if i == 0 { flags |= SVG_FLAG_FILL_GRADIENT; p.fill = u32(total) }
			else { flags |= SVG_FLAG_STROKE_GRADIENT; p.stroke = u32(total) }
			mem.copy(&out[total],&f,size_of(f))
			total += size_of(f)
			bytes := len(g.stops)*size_of(SVG_Stop)
			mem.copy(&out[total],raw_data(g.stops),bytes)
			total += bytes
		}
		s_dst[si] = {begin=begin,end=u32(ci),fill=p.fill,stroke=p.stroke,width=p.width*k,flags=flags}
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
		if !app_dispatch_async_load(app,.Instruction_SVG,path) { return false }
		app.async_load.place_svg = true
		artwork_cancel(app)
		s.place = {preset=.Import,layout=app.draw.parts_only}
		return true
	}
	g := Instr_SVG{size=data.size,id=str_pool_intern(&app.vector_space.str_pool,string(data.bytes))}
	if c.graphic != nil && s.place.preset == .Import {
		_ = artwork_begin(app,{preset=.Symbol})
		s.place.stamp = art_stamp(g)
		return true
	}
	if app.draw.tool == .Nodes || app.draw.parts_only { _ = instr_art_command(app,{action=.Tool,tool=.Off}) }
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
		clear(&k.ink_slots)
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

// Keep gradient data adjacent to the cached geometry. The one-based
// record index leaves zero for ordinary solid draws.
svg_pack_gradient :: proc(k: ^K3_Frame_List,g: SVG_Gradient) -> u32 {
	f := g.frame
	index := u32(len(k.records))+1
	det := draw_cross(f.x,f.y)
	append(&k.records,K3_Curve_GPU{
		ab={f32(f.p.x),f32(f.p.y),f32(f.focus.x),f32(f.focus.y)},
		uv={f32(f.y.y/det),f32(-f.y.x/det),f32(-f.x.y/det),f32(f.x.x/det)},
		kind_flags=f.radial,color=f.count,
	})
	for stop in g.stops { append(&k.records,K3_Curve_GPU{ab={stop.offset,0,0,0},color=stop.color}) }
	return index
}

instr_svg_k3_cache :: proc(k: ^K3_Frame_List,sp: ^String_Pool,g: Instr_SVG,owner: u32) -> ([]K3_SVG_Shape,bool) {
	id := g.id
	key := u64(id) | (g.tint==0 ? 0 : u64(owner)<<32)
	if id == 0 || int(id) > len(sp.hashes) { return nil,false }
	hash := sp.hashes[id-1]
	if entry,ok := k.svg_entries[key]; ok {
		if entry.hash == hash {
			cached := k.svg_shapes[entry.first:entry.first+entry.count]
			if entry.tint!=g.tint {
				color := instr_arrow_fill({color=g.tint})|0xff000000
				for &sh in cached {
					if sh.fill!=0 { sh.fill = color }
					if sh.stroke==0 { continue }
					sh.stroke = color
					for i in sh.span.first..<sh.span.first+sh.span.lines+sh.span.curves {
						k.records[i].color = color
						append(&k.dirty,int(i))
					}
				}
				k.generation += 1
				entry.tint = g.tint
				k.svg_entries[key] = entry
			}
			return cached,true
		}
	}
	raw := transmute([]u8)str_pool_get(sp,id)
	shapes,curves,ok := instr_svg_unpack(raw)
	if !ok { return nil,false }
	first_shape := u32(len(k.svg_shapes))
	anchors := make([dynamic][2]f32,context.temp_allocator)
	caps := make([dynamic]u32,context.temp_allocator)
	for original in shapes {
		sh := svg_tinted(original,g.tint)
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
		cached := K3_SVG_Shape{span=span,fill=sh.fill,stroke=sh.stroke,width=sh.width,even_odd=even_odd}
		if sh.flags & SVG_FLAG_FILL_GRADIENT != 0 { cached.fill_gradient = svg_pack_gradient(k,svg_gradient_at(raw,sh.fill)) }
		if sh.flags & SVG_FLAG_STROKE_GRADIENT != 0 { cached.stroke_gradient = svg_pack_gradient(k,svg_gradient_at(raw,sh.stroke)) }
		append(&k.svg_shapes,cached)
	}
	count := u32(len(k.svg_shapes))-first_shape
	k.svg_entries[key] = {hash=hash,first=first_shape,count=count,tint=g.tint}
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
		if shapes,ok := instr_svg_k3_cache(k,&app.vector_space.str_pool,instr_svg(o),o.id); ok {
			scale := o.scale == 0 ? f64(1) : o.scale
			pose := K3_Placement{origin=canvas_screen(origin,c.pan,c.zoom,f.p),rotation={f32(f.x.x),f32(f.x.y)}}
			cover := Rect{r.x0-2,r.y0-2,r.x1+2,r.y1+2}
			for sh in shapes {
				if sh.fill != 0 {
					append(&k.draws,
						K3_Draw{op=sh.even_odd ? .Fill : .Fill_Nonzero,span=sh.span,pose=pose,cover=cover},
						K3_Draw{op=sh.even_odd ? .Cover : .Cover_Nonzero,cover=cover,pose=pose,color=sh.fill,gradient=sh.fill_gradient},
					)
				}
				if sh.stroke != 0 && sh.width > 0 {
					hw := max(f32(0.5),f32(sh.width*scale*0.5)*c.zoom)
					append(&k.draws,K3_Draw{op=.Stroke,span=sh.span,pose=pose,stroke_hw=hw,gradient=sh.stroke_gradient})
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
	for original in shapes {
		sh := svg_tinted(original,instr_svg(o).tint)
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
		gradients: [2]^SVG_Gradient
		for flag,i in ([2]u32{SVG_FLAG_FILL_GRADIENT,SVG_FLAG_STROKE_GRADIENT}) {
			if sh.flags & flag == 0 { continue }
			g := new(SVG_Gradient,context.temp_allocator)
			g^ = svg_gradient_at(raw,i == 0 ? sh.fill : sh.stroke)
			g.frame.p = pt(f,dim,g.frame.p)
			scale_xy := Vec2_f64{72.0/25.4,-72.0/25.4}
			g.frame.x = svg_vector(f,g.frame.x)*scale_xy
			g.frame.y = svg_vector(f,g.frame.y)*scale_xy
			gradients[i] = g
		}
		append(out,Instr_Print_Art{
			vector={
				gradients=gradients,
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

svg_tinted :: proc(original: SVG_Blob_Shape,tint: u32) -> SVG_Blob_Shape {
	sh := original
	if tint != 0 {
		sh.flags &~= SVG_FLAG_FILL_GRADIENT | SVG_FLAG_STROKE_GRADIENT
		rgba := instr_arrow_fill({color=tint})|0xff000000
		if sh.fill != 0 { sh.fill = rgba }
		if sh.stroke != 0 { sh.stroke = rgba }
	}
	return sh
}

svg_single_color :: proc(sp: ^String_Pool,id: u32) -> u32 {
	shapes,_,ok := instr_svg_unpack(transmute([]u8)str_pool_get(sp,id))
	if !ok { return 0 }
	color: u32
	for sh in shapes {
		if sh.flags & (SVG_FLAG_FILL_GRADIENT | SVG_FLAG_STROKE_GRADIENT) != 0 { return 0 }
		for ink in ([2]u32{sh.fill,sh.stroke}) {
			if ink == 0 { continue }
			if color!=0 && ink!=color { return 0 }
			color = ink
		}
	}
	return color
}
