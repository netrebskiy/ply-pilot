package main

import "base:intrinsics"

import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strings"
import "core:math"
import "core:strconv"

Cmd_Instr_PNG :: struct {
	path: string,
	dpi: int,
	page: u32,
}

Cmd_Instr_PDF :: struct {
	path: string,
	dpi: int,
	pages: string,
	selected: bool,
}

Instr_Print :: struct {
	// Only one side may transition from running to canceled or committing.
	state: enum u32 { Running, Canceled, Committing },
	png, warnings: bool,
	tiles: []View_3D,
	plates: []Instr_Plate_GPU,
	score_swaps: []Score_Line_Swap,
	scores: []Edge_Vertex,
	fills_3d: u32,
	score_gpu: Score_GPU_Data,
	objects: []Instr_Object,
	graphics: map[u32][]u8,
	ink: map[u32]Page_Ink,
	style: Instr_Page_Style,
	maps,leaders: [dynamic]Instr_Stroke,
	layers: [dynamic]Instr_Map_Layer,
	fills: [dynamic]Instr_Map_Fill,
	pages: []u32,
	dpi: int,
	paper: []Instr_Object,
	page_count: u32,
}

instr_cancel_print :: proc(app: ^App_State) -> bool {
	job := &app.export_job
	if !job.in_flight || job.print.page_count == 0 { return false }
	_,ok := intrinsics.atomic_compare_exchange_strong(&job.print.state,.Running,.Canceled)
	if ok { app_set_status(app,"Canceling publication") }
	return ok
}

instr_print_commit :: proc(job: ^Export_Job, bytes: []u8) -> bool {
	_,ok := intrinsics.atomic_compare_exchange_strong(&job.print.state,.Running,.Committing)
	return ok && project_write_atomic(job.path,bytes) == nil
}

instr_print_destroy :: proc(p: ^Instr_Print, alloc: mem.Allocator) {
	for tile in p.tiles {
		delete(tile.effects.ropes,alloc)
		delete(tile.effects.patches,alloc)
		delete(tile.flags,alloc)
		delete(tile.poses,alloc)
	}
	for _,d in p.ink { delete(d.edges); delete(d.strips); delete(d.runs) }
	delete(p.ink)
	delete(p.tiles,alloc)
	delete(p.plates,alloc)
	delete(p.score_swaps,alloc)
	delete(p.scores,alloc)
	delete(p.score_gpu.replaced,alloc)
	delete(p.score_gpu.parts,alloc)
	delete(p.score_gpu.links,alloc)
	delete(p.score_gpu.curves,alloc)
	delete(p.score_gpu.grid_cells,alloc)
	delete(p.score_gpu.grid_ids,alloc)
	delete(p.fills)
	delete(p.layers)
	delete(p.maps)
	delete(p.leaders)
	for _,raw in p.graphics { delete(raw,alloc) }
	delete(p.graphics)
	delete(p.objects,alloc)
	delete(p.paper,alloc)
	delete(p.pages,alloc)
}

Instr_Preflight :: enum { Unavailable, Clean, Warnings }

instr_preflight :: proc(app: ^App_State) -> Instr_Preflight {
	s := &app.instr
	if s.pages == 0 || s.dragging || s.edit.mode != .None || app.vec_transform_active || app.vec_align.active {
		app_set_status(app,"Add a page and finish active edits before publishing")
		return .Unavailable
	}
	snap := app_get_snapshot(app)
	if snap == nil { return .Unavailable }
	instr_resolve_maps(app)
	bindings := make(map[u64]int,context.temp_allocator)
	for key,i in s.keys {
		if !brep_body_is_flat_only(&snap.model,u32(i)) { bindings[key] += 1 }
	}
	// Reimports can leave stale references. Publish the current assembly as shown on the canvas.
	unbound := make(map[u64]bool,context.temp_allocator)
	first_unbound: u32
	draft_child: u32
	for child,parent in s.owners { if parent == 0 { draft_child = child; break } }
	for o in s.overrides {
		view := o.view == 0 ? draft_child : o.view
		if view == 0 || bindings[o.key] == 1 { continue }
		if first_unbound == 0 { first_unbound = view }
		unbound[o.key] = true
	}
	first_highlight: u32
	highlights := 0
	for d in s.details {
		if d.kind != .Used && d.kind != .Rope && bindings[d.key] != 1 {
			if highlights == 0 { first_highlight = d.view }
			highlights += 1
		}
	}
	missing := s.usage.missing
	unresolved := 0
	loose,clipped := 0,0
	paper := make([]^Instr_Object,int(s.pages)+1,context.temp_allocator)
	for &o in s.objects { if o.kind == .Page { paper[o.page] = &o } }
	first: u32
	for o in s.objects {
		if o.kind == .Page || o.kind==.Arrow && o.arrow_hidden { continue }
		if o.page == 0 { loose += 1; continue }
		page := paper[o.page]
		b := ink_bounds(&app.vector_space,o)
		end := page.pos+instr_paper(page.format)
		if b.min.x < page.pos.x || b.min.y < page.pos.y || b.max.x > end.x || b.max.y > end.y {
			if first == 0 { first = page.page }
			clipped += 1
		}
		if o.kind != .Callout { continue }
		x := instr_callout(o)
		i,ok := s.usage.order[x.parent]
		if !ok || instr_callout_text(app,x) == "?" { unresolved += 1; continue }
		it := instr_callout_dots(&app.vector_space.str_pool,x)
		for {
			visible := true
			if !o.arrow_hidden { _,visible = instr_callout_anchor(app,s.views[i],x,instr_object_center(o),false) }
			if !visible || bindings[x.key] != 1 { unresolved += 1; break }
			if !instr_next_dot(&it,&x) { break }
		}
	}
	conflict := instr_map_conflict(app)
	prev := -1
	jump := ""
	for v,i in s.views {
		if v.page == 0 { loose += 1; continue }
		if v.unnumbered { continue }
		if prev >= 0 && s.views[prev].page > v.page && jump == "" {
			issue := s.usage.pages[v.page].first < i ? "split sequence" : "pages out of order"
			jump = fmt.tprintf(" · %s between step %s (page %d) and step %s (page %d)",issue,
			                   instr_number_text(instr_number(s,prev)),s.views[prev].page,instr_number_text(instr_number(s,i)),v.page)
		}
		prev = i
		page := paper[v.page]
		d := v.pos-page.pos
		end := d+2*instr_half(v)
		size := instr_paper(page.format)
		if d.x < 0 || d.y < 0 || end.x > size.x || end.y > size.y {
			if first == 0 { first = page.page }
			clipped += 1
		}
	}
	warning := loose+clipped+missing+unresolved+len(unbound)+highlights > 0 || conflict != 0 || jump != ""
	suffix := clipped > 0 ? fmt.tprintf(" (first on page %d)",first) : ""
	if jump != "" { suffix = fmt.tprintf("%s%s",suffix,jump) }
	if len(unbound) > 0 { suffix = fmt.tprintf("%s · %d missing or ambiguous parts (view %d)",suffix,len(unbound),first_unbound) }
	if highlights > 0 { suffix = fmt.tprintf("%s · %d unresolved highlight targets (step %d)",suffix,highlights,first_highlight) }
	if conflict != 0 { suffix = fmt.tprintf("%s · page %d needs more sheet map space",suffix,conflict) }
	if missing > 0 { suffix = fmt.tprintf("%s · %d unresolved map placements (step %d, body %d)",suffix,missing,s.usage.problem_step,s.usage.problem_body) }
	if unresolved > 0 { suffix = fmt.tprintf("%s · %d unresolved part callouts",suffix,unresolved) }
	app_set_status(app,"%d pages · %d loose items · %d clipped%s",s.pages,loose,clipped,suffix)
	return warning ? .Warnings : .Clean
}

// Parse once before dispatch. A bitmap de-duplicates overlapping ranges without changing print order.
instr_print_selection :: proc(s: ^Instr_State, cmd: Cmd_Instr_PDF) -> ([]bool,int) {
	if cmd.selected {
		if cmd.pages != "" { return nil,0 }
		mask := instr_selected_pages(s)
		return mask,slice.count(mask,true)
	}
	mask := make([]bool,int(s.pages)+1,context.temp_allocator)
	if cmd.pages == "" {
		for &b in mask[1:] { b = true }
	} else {
		for token in strings.split(cmd.pages,",",context.temp_allocator) {
			ends := strings.split(token,"-",context.temp_allocator)
			if len(ends) < 1 || len(ends) > 2 { return nil,0 }
			a,ok := strconv.parse_int(ends[0],10)
			b,valid := strconv.parse_int(ends[len(ends)-1],10)
			if !ok || !valid || a < 1 || b < a || b > int(s.pages) { return nil,0 }
			for &bit in mask[a:b+1] { bit = true }
		}
	}
	return mask,slice.count(mask,true)
}

instr_export :: proc(app: ^App_State, cmd: Cmd_Instr_PDF, png := false) -> bool {
	s := &app.instr
	if app_is_loading(app) { return false }
	check := instr_preflight(app)
	if check == .Unavailable { return false }
	if cmd.dpi != 150 && cmd.dpi != 300 && cmd.dpi != 600 { return false }
	mask,page_count := instr_print_selection(s,cmd)
	if page_count == 0 { return false }
	count := 0
	for v in s.views { if mask[v.page] { count += 1 } }
	frames := 0
	for v in s.views { if mask[v.page] && step_styled(v) { frames += 1 } }

	path := cmd.path
	if path == "" {
		if app.headless { return false }
		ok: bool
		ext := png ? "png" : "pdf"
		path,ok = platform_dialog_file(app.dialog_ctx,true,png ? "instructions.png" : "instructions.pdf",context.temp_allocator,ext)
		if !ok { return false }
	}
	snap := app_get_snapshot(app)
	scene := Render_Scene_Params{has_design_rect=true}
	score_refresh(app,snap,&scene)
	if vector_space_total_count(&app.vector_space) > 0 && !app.scores.ready {
		app_set_status(app,"Updating projected artwork. Export once it is visible.")
		return false
	}
	alloc := app.allocator
	p := Instr_Print{
		style=s.page_style,ink=make(map[u32]Page_Ink,alloc),
		png=png,warnings=check == .Warnings,
		fills=make([dynamic]Instr_Map_Fill,alloc),maps=make([dynamic]Instr_Stroke,alloc),leaders=make([dynamic]Instr_Stroke,alloc),
		layers=make([dynamic]Instr_Map_Layer,alloc),
		tiles=make([]View_3D,count,alloc), pages=make([]u32,count,alloc),
		objects=make([]Instr_Object,frames+len(s.objects),alloc),
		dpi=cmd.dpi,
		paper=make([]Instr_Object,page_count,alloc),page_count=u32(page_count),
		plates=make([]Instr_Plate_GPU,len(s.plates),alloc),
		score_swaps=slice.clone(s.score_swaps[:],alloc),
		scores=slice.clone(scene.score_vertices,alloc),fills_3d=scene.score_fill_count,
		score_gpu={generation=scene.score_gpu.generation,replaced=slice.clone(scene.score_gpu.replaced,alloc),parts=slice.clone(scene.score_gpu.parts,alloc),
			links=slice.clone(scene.score_gpu.links,alloc),curves=slice.clone(scene.score_gpu.curves,alloc),
			grid_cells=slice.clone(scene.score_gpu.grid_cells,alloc),grid_ids=slice.clone(scene.score_gpu.grid_ids,alloc)},
	}
	copy(p.plates,s.plates[:])
	copy(p.objects[frames:],s.objects[:])
	idx := 0
	for v in s.views {
		if !mask[v.page] || !step_styled(v) { continue }
		o := step_frame_object(&app.vector_space.str_pool,v)
		o.id = s.next_object+u32(idx)+1
		p.objects[idx] = o
		idx += 1
	}
	for &o in p.objects {
		if !mask[o.page] { continue }
		if o.kind >= .Frame || o.kind == .Inset || o.kind == .Note && o.note_style!=0 { p.ink[o.id] = ink_copy(ink_geometry(&app.vector_space,o),alloc) }
		if o.kind == .Callout {
			x := instr_callout(o)
			text := "?"
			if i,ok := s.usage.order[x.parent]; ok {
				text = instr_callout_text(app,x)
				it := instr_callout_dots(&app.vector_space.str_pool,x)
				for !o.arrow_hidden {
					if target,visible := instr_callout_anchor(app,s.views[i],x,instr_object_center(o),false); visible {
						append(&p.leaders,instr_callout_leader(o,target))
					} else { text = "?" }
					if !instr_next_dot(&it,&x) { break }
				}
			}
			// Freeze the current Arrange ID before the worker takes ownership.
			o.text = {}
			copy(o.text[:],transmute([]u8)text)
			continue
		}
		if o.kind != .SVG { continue }
		id := instr_svg(o).id
		if p.graphics == nil { p.graphics = make(map[u32][]u8,alloc) }
		if id not_in p.graphics { p.graphics[id] = slice.clone(transmute([]u8)str_pool_get(&app.vector_space.str_pool,id),alloc) }
	}
	n,k := 0,0
	for &page in s.objects {
		if page.kind != .Page || !mask[page.page] { continue }
		p.paper[k] = page
		instr_map(app,page,&p.maps,fills=&p.fills,layers=&p.layers)
		k += 1
		paper := instr_paper(page.format)
		for v,j in s.views {
			if v.page != page.page { continue }
			tile,pos,size := instr_tile(app,j,{}),v.pos,instr_size(v)
			tile.frame = step_crop(app,v)
			p.pages[n] = page.page
			if tile.frame.size > 0 {
				margin := 3*tile.frame.shadow
				pos -= Vec2_f64{f64(margin),f64(margin)}
				size += Vec2{2*margin,2*margin}
			}
			p.tiles[n] = {cam=tile.cam,frame=tile.frame,flags=make([]u32,len(tile.flags),alloc),poses=make([]Instr_Pose_GPU,len(tile.poses),alloc)}
			p.tiles[n].rect = {f32((pos.x-page.pos.x)*72/25.4),f32((paper.y-pos.y+page.pos.y-f64(size.y))*72/25.4),size.x*72/25.4,size.y*72/25.4}
			p.tiles[n].effects = {xray=tile.effects.xray,rope_xray=tile.effects.rope_xray,motion=tile.effects.motion,
				patches=make([][3]Vec4,len(tile.effects.patches),alloc),ropes=make([][4]Vec4,len(tile.effects.ropes),alloc)}
			copy(p.tiles[n].effects.patches,tile.effects.patches)
			copy(p.tiles[n].effects.ropes,tile.effects.ropes)
			copy(p.tiles[n].flags,tile.flags)
			copy(p.tiles[n].poses,tile.poses)
			n += 1
		}
	}
	if n != count { instr_print_destroy(&p,alloc); return false }
	job := &app.export_job
	job^ = {in_flight=true,snap=snap,path=strings.clone(app_resolve_out_path(app,path),alloc),print=p}
	if app.headless { lane_run_inline(instr_pdf_job,job) }
	else if io_worker_dispatch(&app.io,{kind=.Custom,proc_fn=instr_pdf_job,user_data=job}) {
		app_set_status(app,"Exporting %d illustrations",count)
		return true
	}
	return app_finish_export(app)
}

instr_pdf_job :: proc(data: rawptr) {
	if lane_idx() != 0 { return }
	job := cast(^Export_Job)data
	defer intrinsics.atomic_store_explicit(&job.done, true, .Release)
	job.ok = instr_write_pdf(job)
}

// Absolute page points, bottom-left origin. Both publication backends use the same artwork.
Instr_Print_Vector :: struct {
	gradients: [2]^SVG_Gradient,
	subpaths: []Proj_Loop,
	fill,stroke: u32,
	width: f64,
	round_caps,even_odd: bool,
}

Instr_Print_Art :: struct {
	path: []Vec2_f64,
	vector: Instr_Print_Vector,
	arrow: []Arrow_Section,
	fill,ink: u32,
	baseline: Vec2_f64,
	size,angle: f64,
	callout: bool,
	text: string,
}

instr_print_rule :: proc(sheet: Instr_Object,style: Instr_Page_Style) -> []Instr_Print_Art {
	out := make([dynamic]Instr_Print_Art,context.temp_allocator)
	paper := sheet
	paper.pos = {}
	ink_print(&out,page_ink(sheet,style,false),paper,instr_paper(sheet.format)*(72.0/25.4))
	return out[:]
}

CALLOUT_DOT_POINTS :: 16

instr_print_stroke :: proc(out: ^[dynamic]Instr_Print_Art,l: Instr_Stroke,height: f64,pad := 0.0) {
	d := l.b-l.a
	if draw_len(d)<1e-8 { return }
	u := d/draw_len(d)
	n := draw_perp(u)*(l.width*0.5+pad)
	extend := u*(min(l.width*0.12,0.08)+pad)
	path := make([]Vec2_f64,4,context.temp_allocator)
	path[0],path[1],path[2],path[3] = l.a+n-extend,l.b+n+extend,l.b-n+extend,l.a-n-extend
	for &pnt in path { pnt *= 72.0/25.4; pnt.y = height-pnt.y }
	append(out,Instr_Print_Art{path=path,fill=l.color&0xffffff})
}

instr_print_art :: proc(p: ^Instr_Print, sheet: Instr_Object) -> []Instr_Print_Art {
	out := make([dynamic]Instr_Print_Art,context.temp_allocator)
	dim := instr_paper(sheet.format)*(72.0/25.4)
	paper := sheet
	paper.pos = {}

	for leader in p.leaders {
		if leader.page != sheet.page { continue }
		l := leader
		l.a -= sheet.pos
		l.b -= sheet.pos
		for pad in ([2]f64{CALLOUT_OUTLINE,0}) {
			l.color = pad>0 ? 0xffffffff : leader.color
			instr_print_stroke(&out,l,dim.y,pad)
			dot := make([]Vec2_f64,CALLOUT_DOT_POINTS,context.temp_allocator)
			for &v,i in dot {
				a := f64(i)*2*math.PI/f64(len(dot))
				v = (l.a+Vec2_f64{math.cos(a),math.sin(a)}*(CALLOUT_RADIUS+pad))*(72.0/25.4)
				v.y = dim.y-v.y
			}
			append(&out,Instr_Print_Art{path=dot,fill=l.color&0xffffff})
		}
	}
	for &o in p.objects {
		if o.page != sheet.page { continue }
		if o.kind == .Check || o.kind == .Cross {
			symbol := o
			symbol.pos -= sheet.pos
			for l in instr_symbol_strokes(symbol) { instr_print_stroke(&out,l,dim.y) }
		}
	}
	for &o in p.objects {
		if o.page != sheet.page { continue }
		if o.kind >= .Frame || o.kind == .Inset || o.kind == .Note && o.note_style!=0 {
			local := o
			local.pos -= sheet.pos
			ink_print(&out,p.ink[o.id],local,dim)
			continue
		}
		if o.kind == .SVG || o.kind == .Arrow {
			local := o
			local.pos -= sheet.pos
			if o.kind == .SVG {
				instr_print_svg(&out,local,p.graphics[instr_svg(o).id],dim)
			} else {
				shape := instr_arrow(o)
				if !o.arrow_hidden && !shape.covered { append(&out,Instr_Print_Art{arrow=instr_arrow_sections(local,shape),fill=instr_arrow_fill(shape)}) }
			}
			continue
		}
		if o.kind != .Note && o.kind != .Callout { continue }
		h := instr_object_half(o)
		center := (o.pos-sheet.pos+h)*(72.0/25.4)
		center.y = dim.y-center.y
		n := 0
		for n < len(o.text) && o.text[n] != 0 { n += 1 }
		art := instr_annotation_art(o,center,string(o.text[:n]))
		append(&out,art)
	}
	ink_print(&out,page_ink(sheet,p.style,true),paper,dim)
	return out[:]
}

// Publication and the canvas share point sizes, baselines and rotation.
// The caller supplies the center in points with Y increasing upwards.
instr_label_corners :: proc(callout: bool) -> [4]Vec2_f64 {
	if callout { return {{-16,-8},{16,-8},{16,8},{-16,8}} }
	return {{-136,-34},{136,-34},{136,34},{-136,34}}
}

instr_annotation_art :: proc(o: Instr_Object,center: Vec2_f64,text: string,paper := true) -> Instr_Print_Art {
	scale := o.scale == 0 ? f64(1) : o.scale
	cs,sn := math.cos(o.angle)*scale,math.sin(o.angle)*scale
	right,up := Vec2_f64{cs,-sn},Vec2_f64{sn,cs}
	art := Instr_Print_Art{baseline=center-right*128-up*4,size=12*scale,angle=o.angle,text=text,fill=0xfff5e3,ink=0x1a1a1a}
	if o.kind == .Callout {
		art = {callout=true,baseline=center,size=min(15,52/f64(max(1,len(text))))*scale,
		       angle=o.angle,text=text,ink=CALLOUT_INK & 0xffffff,fill=0xffffff}
		if !o.callout_paper { return art }
	}
	if !paper { return art }
	art.path = make([]Vec2_f64,4,context.temp_allocator)
	for pt,i in instr_label_corners(art.callout) { art.path[i] = center+right*pt.x+up*pt.y }
	return art
}

instr_tab_baseline :: proc(length: int,em: f64) -> Vec2_f64 {
	return -Vec2_f64{0.34*f64(length),0.35}*em
}

instr_print_glyphs :: proc(art: Instr_Print_Art) -> []Proj_Loop {
	p := windows_text_proj(art.text,"Arial",art.size,art.callout ? 0 : TEXT_BOLD,context.temp_allocator)
	origin := art.callout ? (p.bbox.min+p.bbox.max)*0.5 : Vec2_f64{}
	cs,sn := math.cos(art.angle),math.sin(art.angle)
	for &loop in p.loops {
		for &seg in loop.segments {
			for v in ([]^Vec2_f64{&seg.p0,&seg.p1,&seg.c1,&seg.c2}) {
				v^ -= origin
				v^ = art.baseline+Vec2_f64{cs*v.x+sn*v.y,cs*v.y-sn*v.x}
			}
		}
	}
	return p.loops[:]
}

// Native shading patterns work for both fills and strokes. A matching
// DeviceGray pattern drives the soft mask when stops have varying alpha.
instr_pdf_gradient :: proc(g: ^SVG_Gradient,alpha: bool) -> string {
	f := g.frame
	sb := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&sb,"<< /Type /Pattern /PatternType 2 /Matrix [%.9f %.9f %.9f %.9f %.9f %.9f] /Shading << ",
	             f.x.x,f.x.y,f.y.x,f.y.y,f.p.x,f.p.y)
	if f.radial != 0 {
		fmt.sbprintf(&sb,"/ShadingType 3 /Coords [%.9f %.9f 0 0 0 1] ",f.focus.x,f.focus.y)
	} else { fmt.sbprint(&sb,"/ShadingType 2 /Coords [0 0 1 0] ") }
	fmt.sbprintf(&sb,"/ColorSpace /%s /Extend [true true] /Function << /FunctionType 3 /Domain [0 1] /Functions [",
	             alpha ? "DeviceGray" : "DeviceRGB")
	component :: proc(c: u32,alpha: bool) -> string {
		if alpha { return fmt.tprintf("%.6f",f64(c>>24)/255) }
		return fmt.tprintf("%.6f %.6f %.6f",f64(c&255)/255,f64((c>>8)&255)/255,f64((c>>16)&255)/255)
	}
	left := g.stops[0]
	left.offset = 0
	bounds := strings.builder_make(context.temp_allocator)
	count := 0
	for i in 0..=len(g.stops) {
		right := g.stops[min(i,len(g.stops)-1)]
		if i == len(g.stops) { right.offset = 1 }
		if right.offset > left.offset {
			fmt.sbprintf(&sb,"<< /FunctionType 2 /Domain [0 1] /C0 [%s] /C1 [%s] /N 1 >> ",
			             component(left.color,alpha),component(right.color,alpha))
			if count > 0 { fmt.sbprintf(&bounds,"%.9f ",left.offset) }
			count += 1
		}
		left = right
	}
	fmt.sbprintf(&sb,"] /Bounds [%s] /Encode [",strings.to_string(bounds))
	for _ in 0..<count { fmt.sbprint(&sb,"0 1 ") }
	fmt.sbprint(&sb,"] >> >> >>")
	return strings.to_string(sb)
}

instr_write_pdf :: proc(job: ^Export_Job) -> bool {
	p := &job.print
	// Slide a bounded MSAA target across a full-size viewport to preserve projection and roll.
	Chunk :: struct { tile, x, y, w, h, full_w, full_h: int }
	chunks := make([dynamic]Chunk,context.temp_allocator)
	width,height,pad := 0,0,2
	for tile,i in p.tiles {
		w := max(4,int(math.round(tile.rect.x1*f32(p.dpi)/72)))
		h := max(4,int(math.round(tile.rect.y1*f32(p.dpi)/72)))
		if w > 32767 || h > 32767 { return false }
		radius,_ := ao_radius(job.snap.fit_bounds,tile.cam,f32(h))
		pad = max(pad,2+int(math.ceil(radius)))
		for y := 0; y < h; y += 1536 {
			for x := 0; x < w; x += 1536 {
				c := Chunk{i,x,y,min(1536,w-x),min(1536,h-y),w,h}
				append(&chunks,c)
				width,height = max(width,c.w),max(height,c.h)
			}
		}
	}
	arrows := 0
	if p.style.gradient && !p.style.hidden { arrows += len(p.paper) }
	for _,ink in p.ink {
		for run in ink.runs { if run.ribbon { arrows += 1 } }
	}
	for o in p.objects { if o.kind == .Arrow && !o.arrow_hidden && !instr_arrow(o).covered { arrows += 1 } }
	has_art := arrows > 0 || len(p.layers) > 0
	if has_art { width,height = max(width,512),max(height,512) }
	width += 2*pad
	height += 2*pad
	lane_progress_set_total(u64(len(chunks))+1)
	if intrinsics.atomic_load(&p.state) == .Canceled { return false }
	r: D3D11_Renderer
	if (has_art || len(chunks) > 0) && !render_init_headless(&r,u32(width),u32(height)) { return false }
	defer if r.initialized { render_destroy(&r) }
	gpu := Instr_Print_GPU{r=&r,print=p}
	defer instr_gpu_release(&gpu)
	pixels: []u8
	if p.png { pixels = non_zero_make([]u8,width*height*4) }
	defer delete(pixels)
	page_count := int(p.page_count)
	raster: Instr_Raster
	defer instr_raster_destroy(&raster)
	if p.png && !instr_raster_create(&raster,p) { return false }
	if p.png && !instr_raster_rule(&raster,&gpu,p) { return false }

	buf := make([dynamic]u8)
	defer delete(buf)
	// At most one indirect transparency group per gradient paint.
	masks := 0
	for o in p.objects {
		if p.png || o.kind != .SVG { continue }
		shapes,_,_ := instr_svg_unpack(p.graphics[instr_svg(o).id])
		for sh in shapes {
			if sh.flags & SVG_FLAG_FILL_GRADIENT != 0 { masks += 1 }
			if sh.flags & SVG_FLAG_STROKE_GRADIENT != 0 { masks += 1 }
		}
	}
	offsets := make([]int,4+4*page_count+2*len(chunks)+2*arrows+masks)
	defer delete(offsets)
	write :: proc(buf: ^[dynamic]u8, str: string) { append(buf,..transmute([]u8)str) }
	object :: proc(buf: ^[dynamic]u8, offsets: []int, id: int) {
		offsets[id] = len(buf^)
		write(buf,fmt.tprintf("%d 0 obj\n",id))
	}
	encoders := Instr_PDF_Queue{buf=&buf,offsets=offsets}
	defer instr_pdf_close(&encoders)
	write(&buf,"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")
	object(&buf,offsets,1)
	write(&buf,"<< /Type /Catalog /Pages 2 0 R >>\nendobj\n")
	object(&buf,offsets,2)
	write(&buf,fmt.tprintf("<< /Type /Pages /Count %d /Kids [",page_count))
	for i in 0 ..< page_count { write(&buf,fmt.tprintf("%d 0 R ",4+i*2)) }
	write(&buf,"] >>\nendobj\n")
	object(&buf,offsets,3)
	write(&buf,"[/PDF /ImageC]\nendobj\n")
	images := 4+2*page_count
	next_image := images+2*len(chunks)
	start,chunk := 0,0
	for sheet,page in p.paper {
		if p.png { break }
		if intrinsics.atomic_load(&p.state) == .Canceled { return false }
		number := sheet.page
		size := instr_paper(sheet.format)
		points := size*(72.0/25.4)
		stop := start
		for stop < len(p.pages) && p.pages[stop] == number { stop += 1 }
		id := 4+page*2
		// Acquiring an encoder can append a finished image to buf. Build the
		// page resources separately until all its images have been submitted.
		resources := make([dynamic]u8,context.temp_allocator)
		patterns := make([dynamic]u8,context.temp_allocator)
		states := make([dynamic]u8,context.temp_allocator)
		gradient_id := 0
		content := make([dynamic]u8,0,1024,context.temp_allocator)
		color :: proc(v: u32,op := "rg") -> string {
			return fmt.tprintf("%.4f %.4f %.4f %s ",f64(v&255)/255,f64((v>>8)&255)/255,f64((v>>16)&255)/255,op)
		}
		emit_loops :: proc(content: ^[dynamic]u8,loops: []Proj_Loop,close_all: bool) {
			for loop in loops {
				for seg,k in loop.segments {
					if k == 0 { write(content,fmt.tprintf("%.4f %.4f m ",seg.p0.x,seg.p0.y)) }
					if seg.kind == .Cubic_Bezier {
						write(content,fmt.tprintf("%.4f %.4f %.4f %.4f %.4f %.4f c ",seg.c1.x,seg.c1.y,seg.c2.x,seg.c2.y,seg.p1.x,seg.p1.y))
					} else { write(content,fmt.tprintf("%.4f %.4f l ",seg.p1.x,seg.p1.y)) }
				}
				if close_all || loop.is_outer { write(content,"h\n") }
				else { write(content,"\n") }
			}
		}
		for art in instr_print_rule(sheet,p.style) {
			v := art.vector
			write(&content,fmt.tprintf("q %.4f w 1 J 1 j ",v.width))
			write(&content,color(v.stroke,"RG"))
			emit_loops(&content,v.subpaths,false)
			write(&content,"S Q\n")
		}
		write(&content,"0.15 g\n")
		for i in start ..< stop {
			x,y := p.tiles[i].rect.x0,p.tiles[i].rect.y0
			w,h := p.tiles[i].rect.x1,p.tiles[i].rect.y1
			for chunk < len(chunks) && chunks[chunk].tile == i {
				c := chunks[chunk]
				sx,sy := w/f32(c.full_w),h/f32(c.full_h)
				left,bottom := x+f32(c.x)*sx,y+f32(c.full_h-c.y-c.h)*sy
				write(&resources,fmt.tprintf("/I%d %d 0 R ",chunk,images+2*chunk))
				write(&content,fmt.tprintf("q %.6f 0 0 %.6f %.6f %.6f cm /I%d Do Q\n",f32(c.w)*sx,f32(c.h)*sy,left,bottom,chunk))
				chunk += 1
			}
		}
		unit := 72/f64(p.dpi)
		if c := instr_map_crop(p,sheet); c.end != 0 {
			e := instr_pdf_acquire(&encoders,next_image,c.w,c.h)
			if e == nil || !instr_gpu_maps(&gpu,c,e.rgba[:]) { return false }
			instr_pdf_submit(&encoders)
			write(&resources,fmt.tprintf("/Maps %d 0 R ",next_image))
			next_image += 2
			write(&content,fmt.tprintf("q %.6f 0 0 %.6f %.6f %.6f cm /Maps Do Q\n",f64(c.w)*unit,f64(c.h)*unit,f64(c.x)*unit,points.y-f64(c.y+c.h)*unit))
		}
		for art in instr_print_art(p,sheet) {
			if len(art.arrow) != 0 {
				scale := f64(p.dpi)/25.4
				mask,ok := instr_arrow_mask(&gpu,art.arrow,scale,int(math.ceil(size.x*scale)),int(math.ceil(size.y*scale)))
				if !ok { return false }
				if len(mask.pixels) == 0 { continue }
				mask.color = art.fill
				k := next_image
				if instr_pdf_acquire(&encoders,k,mask.w,mask.h,mask) == nil { delete(mask.pixels); return false }
				instr_pdf_submit(&encoders)
				write(&resources,fmt.tprintf("/R%d %d 0 R ",k,k))
				next_image += 2
				write(&content,fmt.tprintf("q %.6f 0 0 %.6f %.6f %.6f cm /R%d Do Q\n",f64(mask.w)*unit,f64(mask.h)*unit,f64(mask.x)*unit,points.y-f64(mask.y+mask.h)*unit,k))
				continue
			}
			if v := art.vector; len(v.subpaths) > 0 {
				for ink,j in ([2]u32{v.fill,v.stroke}) {
					stroke := j == 1
					if ink == 0 || stroke && v.width <= 0 { continue }
					g := v.gradients[j]
					if stroke { write(&content,fmt.tprintf("q %.4f w %d J 1 j ",v.width,v.round_caps ? 1 : 0)) }
					else if g != nil { write(&content,"q ") }
					if g == nil {
						write(&content,color(ink,stroke ? "RG" : "rg"))
					} else {
						gradient_id += 1
						write(&patterns,fmt.tprintf("/G%d %s ",gradient_id,instr_pdf_gradient(g,false)))
						for stop in g.stops {
							if stop.color>>24 == 255 { continue }
							body := fmt.tprintf("/Pattern cs /A scn 0 0 %.6f %.6f re f",points.x,points.y)
							object(&buf,offsets,next_image)
							write(&buf,fmt.tprintf("<< /Type /XObject /Subtype /Form /BBox [0 0 %.6f %.6f] ",points.x,points.y))
							write(&buf,"/Group << /S /Transparency /CS /DeviceGray /I true >> /Resources << /Pattern << /A ")
							write(&buf,instr_pdf_gradient(g,true))
							write(&buf,fmt.tprintf(" >> >> /Length %d >>\nstream\n%s\nendstream\nendobj\n",len(body),body))
							write(&states,fmt.tprintf("/M%d << /SMask << /S /Luminosity /G %d 0 R >> >> ",gradient_id,next_image))
							write(&content,fmt.tprintf("/M%d gs ",gradient_id))
							next_image += 1
							break
						}
						write(&content,fmt.tprintf(stroke ? "/Pattern CS /G%d SCN " : "/Pattern cs /G%d scn ",gradient_id))
					}
					emit_loops(&content,v.subpaths,!stroke)
					if stroke { write(&content,"S Q\n") }
					else {
						write(&content,v.even_odd ? "f*\n" : "f\n")
						if g != nil { write(&content,"Q\n") }
					}
				}
				continue
			}
			if len(art.path) > 0 {
				write(&content,color(art.fill))
				for pt,k in art.path {
					write(&content,fmt.tprintf("%.4f %.4f %s ",pt.x,pt.y,k == 0 ? "m" : "l"))
				}
				write(&content,"h f\n")
			}
			if art.text == "" { continue }
			write(&content,color(art.ink))
			emit_loops(&content,instr_print_glyphs(art),true)
			write(&content,"f*\n")
		}
		object(&buf,offsets,id)
		write(&buf,fmt.tprintf("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 %.6f %.6f] /Contents %d 0 R /Resources << /ProcSet 3 0 R /XObject << ",points.x,points.y,id+1))
		append(&buf,..resources[:])
		if len(patterns) > 0 {
			write(&buf,">> /Pattern << ")
			append(&buf,..patterns[:])
		}
		if len(states) > 0 {
			write(&buf,">> /ExtGState << ")
			append(&buf,..states[:])
		}
		write(&buf,">> >> >>\nendobj\n")
		object(&buf,offsets,id+1)
		write(&buf,fmt.tprintf("<< /Length %d >>\nstream\n",len(content)))
		append(&buf,..content[:])
		write(&buf,"\nendstream\nendobj\n")
		start = stop
	}
	for n in 0..<len(chunks)+INSTR_READBACKS-1 {
		if intrinsics.atomic_load(&p.state) == .Canceled { return false }
		if n < len(chunks) {
			c := chunks[n]
			tile := p.tiles[c.tile]
			scene := Render_Scene_Params{
				print_background=.Transparent,
				score_vertices=p.scores,score_fill_count=p.fills_3d,score_gpu=p.score_gpu,score_generation=p.score_gpu.generation,
				curr_snap=job.snap, effects=tile.effects, cam=tile.cam, curr_body_flags=tile.flags, poses=tile.poses, plates=p.plates,score_swaps=p.score_swaps,
				design_rect={f32(pad-c.x),f32(pad-c.y),f32(c.full_w+pad-c.x),f32(c.full_h+pad-c.y)},has_design_rect=true,draw_curr_3d=true,
				selected_face=max(u32),hovered_face=max(u32),
			}
			// Use the canvas frame pass for print too, with the same crop across chunks.
			detail := [1]View_3D{tile}
			if tile.frame.size > 0 {
				margin := 3*tile.frame.shadow
				inset := f32(c.full_w)*margin/(tile.frame.size+2*margin)
				a := scene.design_rect
				detail[0].rect = {a.x0+inset,a.y0+inset,a.x1-inset,a.y1-inset}
				scene.has_design_rect,scene.draw_curr_3d = false,false
				scene.canvas = {0,0,f32(width),f32(height)}
				scene.tiles = detail[:]
			}
			render_draw_frame(&r,&scene)
			if !instr_gpu_copy(&gpu,n,pad,pad,c.w,c.h) { return false }
		}
		i := n-(INSTR_READBACKS-1)
		if i < 0 { continue }
		c := chunks[i]
		rgba := pixels
		if !p.png {
			e := instr_pdf_acquire(&encoders,images+2*i,c.w,c.h)
			if e == nil { return false }
			rgba = e.rgba[:]
		}
		if !instr_gpu_read(&gpu,i,c.w,c.h,rgba,c.w) { return false }
		if p.png {
			instr_raster_blit(&raster,p.tiles[c.tile].rect,c.x,c.y,c.w,c.h,rgba)
		} else {
			instr_pdf_submit(&encoders)
		}
		lane_progress_add(1)
	}
	if p.png {
		if intrinsics.atomic_load(&p.state) == .Canceled { return false }
		if c := instr_map_crop(p,p.paper[0]); c.end != 0 {
			surface := make([]u8,4*c.w*c.h)
			defer delete(surface)
			if !instr_gpu_maps(&gpu,c,surface) { return false }
			instr_raster_blit(&raster,{},c.x,c.y-raster.height,c.w,c.h,surface)
		}
		for art in instr_print_art(p,p.paper[0]) {
			if !instr_raster_art(&raster,&gpu,art) { return false }
		}
		return instr_raster_write(&raster,job)
	}
	if !instr_pdf_drain(&encoders) { return false }
	offsets = offsets[:next_image]
	xref := len(buf)
	write(&buf,fmt.tprintf("xref\n0 %d\n0000000000 65535 f \n",len(offsets)))
	for offset in offsets[1:] { write(&buf,fmt.tprintf("%010d 00000 n \n",offset)) }
	write(&buf,fmt.tprintf("trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n",len(offsets),xref))
	write(&buf,"%%EOF\n")
	return instr_print_commit(job,buf[:])
}
