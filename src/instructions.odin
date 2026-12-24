package main

import "core:fmt"
import "core:math"
import "core:mem"
import "core:math/linalg"
import "core:slice"

studio_allows_view :: proc(studio: Studio_Kind, kind: View_Kind) -> bool {
	#partial switch kind {
	case .Step_3D, .Instructions_Canvas: return studio == .Instructions
	case .Design_Space, .Vector_Space, .Connections_Graph, .Joint_Features: return studio == .Arrange
	}
	return true
}

studio_activate :: proc(app: ^App_State, studio: Studio_Kind) {
	if app.instr.edit.rope || app.instr.edit.canvas { app.gesture = {} }
	app.scratch.open = false
	artwork_cancel(app)
	instr_cancel_page_insert(&app.instr)
	property_cancel(app)
	app.instr.rope_press = {}
	instr_edit_end(&app.instr,false)
	app.instr.highlight_mode,app.instr.highlight_hover = .Off,0
	if app.studio != studio {
		app.draw,app.instr.board.inactive_draw = app.instr.board.inactive_draw,app.draw
	}
	app.inspector_edit.field = .None
	app.instr.prefix = 0
	app.draw_pending = false
	app.offset_edit = {}
	app.instr.editing_note,app.instr.editing_color,app.instr.material_open = false,false,false
	if app.instr.dragging { _ = instr_apply(app,Cmd_Instr{action=.Cancel}) }
	app.studio = studio
	app.panels = &app.studio_panels[studio]
	app.ui.drag_tab = {}
	app.ui.active_key = 0
	app.ui.has_design_rect, app.ui.has_vector_rect = false, false
	app.design_orbiting, app.design_panning, app.vec_panning = false, false, false
	app.design_lmb_down,app.vec_lmb_down = false,false
	app.ui.box_select = {}
	app.visual_mode, app.auto_select_pending = false, false
	app.w_select = {}
	app.palette.kind = .None
	app.kb_insert.active = false
	app.renderer.vectors_valid = false
}

studio_pack :: proc(app: ^App_State) -> PLYP_Studios {
	return {
		magic = 0x54534c50,
		version = 1,
		size = size_of(PLYP_Studios),
		active = app.studio,
		instructions = plyp_pack_layout(&app.studio_panels[.Instructions]),
	}
}

studio_validate :: proc(s: ^PLYP_Studios) -> bool {
	if s.magic != 0x54534c50 || s.version != 1 || s.size != size_of(PLYP_Studios) || u32(s.active) > 1 { return false }
	pt: Panel_Tree
	if !plyp_restore_layout(&s.instructions, &pt) { return false }
	for &node in pt.nodes {
		if !node.alive { continue }
		for tab in node.tabs[:node.tab_count] {
			if !studio_allows_view(.Instructions, tab.kind) { return false }
		}
	}
	return true
}

// Physical positions stay fixed when the active text input language changes.
studio_key :: proc(scan: u32) -> u32 {
	keys := "12345QWERTASDFGZXCV"
	switch {
	case scan == 1: return VK_ESCAPE
	case scan >= 2 && scan <= 6: return u32(keys[scan-2])
	case scan == 14: return VK_BACK
	case scan == 83: return VK_DELETE
	case scan == 15: return VK_TAB
	case scan >= 16 && scan <= 20: return u32(keys[scan-11])
	case scan >= 30 && scan <= 34: return u32(keys[scan-20])
	case scan >= 44 && scan <= 47: return u32(keys[scan-29])
	case scan == 21: return 'Y'
	case scan == 38: return 'L'
	case scan == 41: return VK_OEM_3
	case scan == 48: return 'B'
	case scan == 49: return 'N'
	case scan == 57: return VK_SPACE
	}
	return 0
}

Instr_Pose_GPU :: struct { rotation, offset, pivot, sx, sy, sz: [4]f32 }
Instr_Plate_GPU :: struct { origin, axis: [4]f32 }
#assert(size_of(Instr_Pose_GPU) == 96)
#assert(size_of(Instr_Plate_GPU) == 32)

Instr_View_V2 :: struct #align(8) { camera: Orbit_Camera, id, step, page: u32, pos: Vec2_f64 }
Instr_View_V5 :: struct #align(8) {
	camera: Orbit_Camera,
	id, step, page: u32,
	pos: Vec2_f64,
	scale, roll: f64,
}
Instr_View :: struct #align(8) {
	camera: Orbit_Camera,
	id, step, page, square: u32,
	pos: Vec2_f64,
	scale: f64,
	// Reuse the legacy roll slot. Bit zero of finalized identifies this layout.
	frame_style: u32,
	shape: Step_Shape,
	shadow, unnumbered: bool,
	_pad: u8,
}
Instr_Part :: struct #align(8) {
	offset: Vec3_f64,
	key: u64,
	step, _pad: u32,
}
Instr_Material :: enum u32 { Auto, Plywood, Matte, Metal }
Instr_Override_V1 :: struct #align(8) { key: u64, view, visibility: u32 }
Instr_Override_V2 :: struct #align(8) { key: u64, view, visibility, color: u32, material: Instr_Material }
Instr_Override_V6 :: struct #align(8) {
	move: Vec3_f64,
	rotation: quaternion256,
	key: u64,
	view, visibility, color: u32,
	material: Instr_Material,
}

Instr_Override :: struct #align(8) {
	// Columns of the local linear transform minus identity. Zero is unscaled.
	stretch: [3]Vec3_f64,
	move: Vec3_f64,
	rotation: quaternion256,
	key: u64,
	view, visibility: u32,
	color: u32, // 0 inherits the material, otherwise 0x01RRGGBB
	material: Instr_Material,
}

instr_color :: proc(text: string) -> (u32,bool) {
	if text == "Auto" || text == "auto" { return 0,true }
	str := text
	if len(str) == 7 && str[0] == '#' { str = str[1:] }
	if len(str) != 6 { return 0,false }
	value := u32(1)
	for ch in str {
		value <<= 4
		switch {
		case ch >= '0' && ch <= '9': value |= u32(ch-'0')
		case ch >= 'a' && ch <= 'f': value |= u32(ch-'a'+10)
		case ch >= 'A' && ch <= 'F': value |= u32(ch-'A'+10)
		case: return 0,false
		}
	}
	return value,true
}

instr_override :: proc(s: ^Instr_State, view: u32, key: u64) -> (Instr_Override,int) {
	owner := instr_owner(s,view)
	if owner != view {
		if i,ok := s.override_index[{key,u64(view)}]; ok {
			if instr_empty_override(s.overrides[i]) { return s.overrides[i],-1 }
			return s.overrides[i],i
		}
	}
	if i,ok := s.override_index[{key,u64(owner)}]; ok {
		o := s.overrides[i]
		o.view = view
		return o,i
	}
	return Instr_Override{key=key,view=view},-1
}
instr_append_override :: proc(s: ^Instr_State,o: Instr_Override) {
	s.override_index[{o.key,u64(o.view)}] = len(s.overrides)
	append(&s.overrides,o)
	s.override_counts[o.view] += 1
}

instr_drop_override :: proc(s: ^Instr_State,i: int) {
	o := s.overrides[i]
	s.override_counts[o.view] -= 1
	delete_key(&s.override_index,{o.key,u64(o.view)})
	unordered_remove(&s.overrides,i)
	if i < len(s.overrides) {
		moved := s.overrides[i]
		s.override_index[{moved.key,u64(moved.view)}] = i
	}
}

Instr_State :: struct {
	page_style: Instr_Page_Style,
	place: Artwork_Pending,
	property: Property_Edit,
	property_slots: map[u64]int,
	art_index: Art_Index,
	thumbnails: []Art_Thumbnail,
	object_edits: []bool, // Borrowed only during a non-structural command.
	proposal: Property_Preview,
	manual_scope, step_scope: bool,
	leader: int,
	joints: Joint_Results,
	highlight_mode: Highlight_Mode,
	highlight_color,highlight_hover: u32,
	mating_preview: []int, // Negative entries indicate authored steps.
	inactive_selection: [dynamic]bool,
	inactive_face: u32,
	selection_generation: u64,
	edit: Instr_Edit,
	touching: bool,
	note: UI_Text_Input,
	note_target: int,
	editing_note, editing_color, material_open: bool,
	color_action: Instr_Action,
	color_id: u32,
	board: Instr_Canvas,
	inserting_page: bool,
	insert_overview: bool,
	insert_zoom: f32,
	insert_pan: Vec2_f64,
	objects: [dynamic]Instr_Object,
	next_object: u32,
	details: [dynamic]Instr_Detail,
	rope_edit: int,
	rope_ids: map[u64]bool,
	next_rope: u64,
	copy_visibility: bool,
	controls,segments: map[int]bool,
	rope_press: Rope_Press,
	knots: [dynamic]Rope_Knot,
	blocks: [dynamic]Instr_Block,
	indexed: int,
	frame_bounds: [dynamic]Rect,
	part_bounds: map[u32]Step_Bounds,
	callout_edges: map[[2]u32]Callout_Edge,
	changed_bounds: map[u32]bool,
	rope_nodes: bool,
	manual_maps,maps_disabled: bool,
	map_percent: f32,
	map_styles: [dynamic]Instr_Map_Style,
	usage: Instr_Usage,

	views: [dynamic]Instr_View,
	labels: map[u32]Instr_Number,
	owners: map[u32]u32,
	override_counts: map[u32]int,
	override_index: map[[2]u64]int,
	overrides: [dynamic]Instr_Override,
	selected: map[u64]bool,
	preview_camera: Orbit_Camera,
	preview_view: u64,
	plates: [dynamic]Instr_Plate_GPU,
	score_swaps: [dynamic]Score_Line_Swap,
	plate_key,plate_base,plate_revision: u64,
	plate_items: rawptr,
	keys: [dynamic]u64,
	body_index: map[u64]int,
	next_instance: [dynamic]u32,
	generation: u64,
	active, anchor: int,
	next_id, pages, prefix: u32,
	assembly: bool,
	draft_camera, draft_before: Orbit_Camera,
	changed, dragging: bool,
}

// Coordinates are millimeters in a shared, unbounded workspace. Page ownership
// affects publishing only. Moving an illustration never reorders construction.
Instr_Kind :: enum u32 {Page, Note, Arrow, Check, Cross, Inset, SVG, Callout, Frame, Divider, Chevron, Text}
Instr_Object_V2 :: struct #align(8) { pos: Vec2_f64, kind: Instr_Kind, page: u32, text: [96]u8 }
Instr_Object_V3 :: struct #align(8) {
	pos: Vec2_f64,
	scale, angle: f64,
	kind: Instr_Kind,
	page: u32,
	text: [96]u8,
}

Instr_Format :: enum u32 { Booklet, A4_Landscape, A4_Portrait, Letter_Landscape, Letter_Portrait }
Instr_Grid :: enum u32 { Four, Pair, Hero, Six }

Instr_Object :: struct #align(8) {
	format: Instr_Format,
	// Notes reuse the page-only grid word, preserving the full legacy text buffer.
	using extra: struct #raw_union {
		grid: Instr_Grid,
		note_style: u32,
		pointer_id: u32, // SVG and Text only. Stable ID of the attached arrow.
	},
	layout_locked: bool,
	callout_paper: bool, // formerly reserved, zero for existing annotations
	arrow_hidden: bool, // Reserved byte in older records. Keep linked geometry when switched off.
	_pad: u8,
	id: u32,
	pos: Vec2_f64,
	scale, angle: f64,
	kind: Instr_Kind,
	page: u32,
	text: [96]u8,
}

Instr_Canvas :: struct {
	wrapped: bool,
	saved_zoom: f32,
	saved_pan: Vec2_f64,
	rect: Rect,
	zoom: f32,
	pan: Vec2_f64,
	art: ^Vector_Space_State,
	dirty: bool,
	inactive_draw: Draw_State,
	bounds: []Rect,
	visible: []int,
}

instr_position :: proc(c: ^Instr_Canvas, pt: Vec2_f64, size: Vec2) -> Rect {
	p := canvas_screen({c.rect.x0,c.rect.y0},c.pan,c.zoom,pt)
	x,y := math.round(p.x),math.round(p.y)
	return {x,y,x+math.round(size.x*c.zoom),y+math.round(size.y*c.zoom)}
}

instr_page :: proc(s: ^Instr_State, id: u32) -> ^Instr_Object {
	for &o in s.objects { if o.kind == .Page && o.page == id { return &o } }
	return nil
}

instr_paper :: proc(format: Instr_Format) -> Vec2_f64 {
	switch format {
	case .Booklet: return {400,200}
	case .A4_Landscape: return {297,210}
	case .A4_Portrait: return {210,297}
	case .Letter_Landscape: return {279.4,215.9}
	case .Letter_Portrait: return {215.9,279.4}
	}
	return {}
}

instr_grid :: proc(grid: Instr_Grid, size: Vec2_f64) -> (cols,rows: int) {
	switch grid {
	case .Four: return 2,2
	case .Hero: return 1,1
	case .Pair: return size.x >= size.y ? 2 : 1,size.x >= size.y ? 1 : 2
	case .Six: return size.x >= size.y ? 3 : 2,size.x >= size.y ? 2 : 3
	}
	return 0,0
}

instr_cell :: proc(s: ^Instr_State,page: Instr_Object, grid: Instr_Grid, slot: int, v: ^Instr_View) {
	size := instr_paper(page.format)
	cols,rows := instr_grid(grid,size)
	left := s.manual_maps || s.maps_disabled ? f64(0) : instr_strip(size,s.map_percent)
	size.x -= left
	cell := size/Vec2_f64{f64(cols),f64(rows)}
	scale := min((cell.x-20)/180,(cell.y-16)/(v.square != 0 ? 180 : 84))
	v.scale = scale == 1 ? 0 : scale
	v.pos = page.pos+Vec2_f64{left,0}+cell*Vec2_f64{f64(slot%cols)+0.5,f64(slot/cols)+0.5}-instr_half(v^)
	v.page = page.page
}

// Validate the entire page before changing any placement. Manual artwork stays put.
instr_layout :: proc(app: ^App_State, c: Cmd_Instr) -> bool {
	s := &app.instr
	page := instr_page(s,c.id)
	if page == nil { return false }
	if c.action == .Layout_Lock {
		s.changed = page.layout_locked != c.keep
		page.layout_locked = c.keep
		return true
	}
	if page.layout_locked { app_set_status(app,"Page %d layout is locked",c.id); return false }
	if c.action == .Page_Format {
		if c.format > .Letter_Portrait || !page_style_fits(s.page_style,c.format) { return false }
		s.changed = page.format != c.format
		page.format = c.format
		return true
	}
	grid := c.action == .Reflow ? c.grid : page.grid
	if grid > .Six { return false }
	size := instr_paper(page.format)
	cols,rows := instr_grid(grid,size)
	cells := cols*rows
	used: [6]bool
	if c.action == .Place {
		for v,i in s.views {
			if v.page != page.page || s.selected[u64(s.views[i].id)] { continue }
			h := instr_half(v)
			for j in 0 ..< cells {
				candidate: Instr_View
				instr_cell(s,page^,grid,j,&candidate)
				k := instr_half(candidate)
				d := v.pos+h-candidate.pos-k
				if math.abs(d.x) < h.x+k.x && math.abs(d.y) < h.y+k.y { used[j] = true }
			}
		}
	}
	free := 0
	for j in 0 ..< cells { if !used[j] { free += 1 } }
	count := 0
	for v,i in s.views {
		if c.action == .Place ? s.selected[u64(s.views[i].id)] : v.page == page.page { count += 1 }
	}
	if count > free {
		app_set_status(app,"Page %d has %d available cells for %d views",page.page,free,count)
		return false
	}
	s.changed = page.grid != grid
	page.grid = grid
	slot := 0
	for &v,i in s.views {
		if c.action == .Place ? !s.selected[u64(s.views[i].id)] : v.page != page.page { continue }
		for used[slot] { slot += 1 }
		old := v
		instr_cell(s,page^,grid,slot,&v)
		if v != old { s.changed = true }
		slot += 1
	}
	return true
}

instr_add_page :: proc(s: ^Instr_State,format := Instr_Format.Booklet,grid := Instr_Grid.Four) {
	pos := Vec2_f64{PAGE_AXIS_MM-instr_paper(format).x/2,0}
	for i := len(s.objects)-1; i >= 0; i -= 1 {
		prev := s.objects[i]
		if prev.kind != .Page { continue }
		pos.y = prev.pos.y+instr_paper(prev.format).y+PAGE_GAP_MM
		break
	}
	s.pages += 1
	s.next_object += 1
	append(&s.objects,Instr_Object{kind=.Page,page=s.pages,id=s.next_object,pos=pos,format=format,extra={grid=grid}})
	s.changed = true
}

instr_host :: proc(s: ^Instr_State, pos: Vec2_f64) -> u32 {
	indexed := s.art_index.count==len(s.objects)
	n := indexed ? len(s.art_index.pages) : len(s.objects)
	for j := n-1; j >= 0; j -= 1 {
		i := indexed ? s.art_index.pages[j] : j
		o := s.objects[i]
		if o.kind != .Page { continue }
		d := pos-o.pos
		size := instr_paper(o.format)
		if d.x >= 0 && d.y >= 0 && d.x < size.x && d.y < size.y { return o.page }
	}
	return 0
}

instr_canvas_fit :: proc(s: ^Instr_State) {
	c := &s.board
	if rect_width(c.rect) < 64 || rect_height(c.rect) < 90 { c.zoom = 0; return }
	proj := instr_projection(s)
	lo,hi := Vec2_f64{1e30,1e30},Vec2_f64{-1e30,-1e30}
	for v,i in s.views {
		pt := v.pos+instr_shift(proj.views,i)
		end := pt+Vec2_f64(instr_size(v))
		for k in 0 ..< 2 { lo[k],hi[k] = min(lo[k],pt[k]),max(hi[k],end[k]) }
	}
	for o,i in s.objects {
		if o.kind==.Arrow && o.arrow_hidden { continue }
		box := instr_object_bounds(o)
		d := instr_shift(proj.objects,i)
		for k in 0 ..< 2 { lo[k],hi[k] = min(lo[k],box.min[k]+d[k]),max(hi[k],box.max[k]+d[k]) }
	}
	if hi.x <= lo.x || hi.y <= lo.y { return }
	size := Vec2_f64{f64(rect_width(c.rect)),f64(rect_height(c.rect))}
	c.zoom = f32(clamp(min((size.x-48)/(hi.x-lo.x),(size.y-72)/(hi.y-lo.y)),1e-12,12))
	c.pan = (size/f64(c.zoom)-(hi+lo))*0.5
}

instr_annotation :: proc(kind: Instr_Kind) -> bool {
	return kind != .Page
}

instr_fade :: proc(ui: ^UI_State,first: int,opacity: f32) {
	for &q in ui.draw_list.quads[first:ui.draw_list.count] {
		q.color = ui_apply_alpha(q.color,1-opacity)
		q.border_color = ui_apply_alpha(q.border_color,1-opacity)
	}
}

instr_canvas :: proc(app: ^App_State, panel: u32, area: Rect) {
	ui,s := &app.ui,&app.instr
	c := &s.board
	c.rect = area
	if rect_width(area) < 8 || rect_height(area) < 8 { return }
	if c.zoom == 0 {
		c.zoom,c.pan = 1,{24,48}
		if len(s.views)+len(s.objects) > 0 { instr_canvas_fit(s) }
	}
	app_canvas_pointer(app,ui.input,panel)
	s.proposal = property_proposal(app)
	defer s.proposal = {}
	if app.renderer.initialized { instr_vector_begin(app) }
	preview := s.edit.offset
	border :: proc(ui: ^UI_State, clip,r: Rect, col: u32, w: u32, radius: f32 = 0) {
		flags := w<<20
		if radius == 0 && w > 0 {
			ui.draw_list.hollow_frames = true
			flags |= 16384
		}
		ui_push_quad(&ui.draw_list,{rect={r.x0,r.y0,r.x1,r.y1},clip_rect={clip.x0,clip.y0,clip.x1,clip.y1},border_color=col,flags_border=flags,corner_radius=radius})
	}
	muted := ui_theme_color(ui,.Text_Muted)
	accent := ui_theme_color(ui,.Selection_Outline)
	editing := app.draw.tool == .Nodes
	helpers := !app.hide_canvas_helpers
	labels := ui.draw_list.count
	strips := make([dynamic]Rect,context.temp_allocator)
	map_percent := s.map_percent
	if app.inspector_edit.scrub_field == .Map_Size {
		map_percent += f32(app.inspector_edit.scrub_delta)
	} else if app.inspector_edit.field == .Map_Size {
		if cmd,ok := app_inspector_command(app).(Cmd_Instr); ok { map_percent = cmd.delta.x }
	}
	proj := instr_projection(s)
	for object_index in art_index(app).pages {
		o := property_preview(app,s.objects[object_index])
		pt := o.pos+instr_shift(proj.objects,object_index)
		size := instr_paper(o.format)
		r := instr_position(c,pt,{f32(size.x),f32(size.y)})
		if !instr_box_hit(area,{r.x0-3,r.y0-24,max(r.x1+3,r.x0+210),r.y1+3}) { continue }
		paper := o
		paper.pos = pt
		if app.renderer.initialized && property_page(app).width>0 { ink_canvas(app,paper,page_ink(o,property_page(app),false)) }
		if !s.maps_disabled && instr_box_hit(area,r) && app_get_snapshot(app) != nil {
			instr_resolve_maps(app)
			m := &s.usage.pages[o.page]
			stack := instr_map_stack(s,m,map_percent,preview,c.zoom)
			shadow := make([dynamic]BBox2_f64,context.temp_allocator)
			for layer,j in stack {
				box := instr_map_rect(c,layer.frame,pt)
				if !instr_box_hit(area,box) { continue }
				if helpers { append(&strips,box) }
				instr_map_shadow(stack,j,&shadow)
				instr_draw_map(app,m,layer,pt,shadow[:])
				if s.selected[m.sheets[layer.index].key] && !editing && !app.draw.parts_only {
					border(ui,area,{box.x0-3,box.y0-3,box.x1+3,box.y1+3},s.property.hover in MAP_PROPERTIES ? 0xff12b8ff : accent,2)
				}
				if layer.frame.no_tab { continue }
				buf: [2]u8
				text := sheet_rank_to_str(layer.rank,&buf)
				tab := instr_map_box(c,layer.tab,pt)
				if app.renderer.initialized {
					append(&app.k3.draws,K3_Draw{op=.Tint,cover=tab,color=ui_apply_alpha(MAP_TAB,1-app.k3.cb.copy_alpha)})
					if rect_height(tab) < 5 { continue }
					em := rect_height(tab)*0.82
					base := instr_tab_baseline(len(text),f64(em))
					instr_canvas_text(app,rect_center(tab)+Vec2{f32(base.x),-f32(base.y)},em,0,text,0xffffffff,tab)
				}
			}
		}
		if helpers {
			if rect_width(r) >= 90 {
				title,heading := instr_page_heading(app,o,r)
				ui_emit_text(ui,title,{heading.x0,heading.y0},muted,area)
			}
			border(ui,area,r,pack_rgba8(145,147,154,255),1)
		}
		if s.selected[instr_object_id(o)] { border(ui,area,r,s.property.hover in property_keys(o,{}) ? 0xff12b8ff : accent,2) }
	}
	if editing { instr_fade(ui,labels,CANVAS_EDIT_ALPHA) }
	resize(&s.frame_bounds,len(s.views)+len(s.edit.step_copies))
	c.bounds = s.frame_bounds[:]
	c.visible = instr_candidates(s,area,helpers)
	for slot in 0..<len(c.visible)+len(s.edit.step_copies) {
		v,i,bounds,moving := instr_canvas_view(s,slot)
		pt := v.pos+instr_shift(proj.views,i)
		if moving { pt += preview }
		r := instr_position(c,pt,instr_size(v))
		c.bounds[bounds] = r
		if !instr_box_hit(area,r) { continue }
		if step_styled(v) || s.proposal.valid && v.id in s.proposal.frames {
			v.pos = pt
			o := step_paint(app,v)
			proposal: Property_Change
			if s.proposal.valid { proposal = s.proposal.frames[v.id] }
			// Step and paper object IDs are independent namespaces.
			ink_canvas(app,o,ink_geometry(&app.vector_space,o,proposal=proposal),layer=2)
		}
		if helpers && !editing {
			active := len(s.selected) > 0 && !instr_draft(s) && i == s.active
			color := active ? u32(0xff289cef) : ui_apply_alpha(muted,rect_contains(r,ui.input.mouse_pos) ? 0.32 : 0.8)
			instr_step_guide(app,area,r,color)
		}
		if !editing && moving {
			hover := s.property.hover
			highlight := hover == .Step || hover in VIEW_PLACEMENT
			if !highlight && hover in VIEW_PROPERTIES {
				o := step_paint(app,v)
				highlight = hover in property_keys(o,art_style(&app.vector_space.str_pool,o))
			}
			border(ui,area,instr_step_pick_rect(app,v,r),highlight ? 0xff12b8ff : accent,2)
		}
		if i < len(s.mating_preview) {
			n := s.mating_preview[i]
			text := n < 0 ? "Authored" : fmt.tprintf("%d joints",n)
			instr_canvas_text(app,{r.x0+5,r.y1-6},14,0,text,0xff903500,rect_intersect(area,r))
		}
	}
	if helpers { instr_links(app,strips[:]) }
	arrow_slot := 0
	anchors: map[u32]Instr_Object
	for i in art_candidates(app,&anchors) {
		base,index := instr_preview_object(s,i)
		if base.kind == .Page || s.place.handle!=0 && s.place.edit==base.id { continue }
		o := property_preview(app,base)
		if o.kind==.Arrow && o.arrow_hidden { continue }
		o.pos += instr_shift(proj.objects,index)
		moves := s.selected[instr_object_id(o)] || len(s.edit.copies)>0 && o.id in anchors
		if instr_preview_placement(&s.edit) && moves && !instr_scale_with_parent(s,o) { instr_place_object(s.edit.placement,&o) }
		pt := o.pos
		if moves { pt += preview }
		if s.property.hover != .None && s.selected[instr_object_id(o)] && s.property.hover in property_keys(o,property_style(&app.vector_space.str_pool,o)) {
			b := ink_bounds(&app.vector_space,o)
			r := instr_position(c,b.min+pt-o.pos,Vec2(b.max-b.min))
			border(ui,area,{r.x0-6,r.y0-6,r.x1+6,r.y1+6},0xff12b8ff,2)
		}
		if o.kind == .Arrow {
			arrow := o
			arrow.pos = pt
			if symbol,linked := anchors[o.id]; linked { symbol_follow(symbol,&arrow) }
			instr_draw_arrow(app,arrow,index,arrow_slot)
			arrow_slot += 1
			continue
		}
		if o.kind != .Callout {
			o.pos = pt
			if o.kind == .Frame {
				b := ink_bounds(&app.vector_space,o)
				if !instr_box_hit(area,instr_position(c,b.min,Vec2(b.max-b.min))) { continue }
			} else if !instr_object_visible(c,o) { continue }
		}
		first := ui.draw_list.count
		defer {
			if editing { instr_fade(ui,first,CANVAS_EDIT_ALPHA) }
			else if app.draw.parts_only && instr_annotation(o.kind) { instr_fade(ui,first,CANVAS_PARTS_ALPHA) }
		}
		if o.kind == .Callout {
			if s.selected[instr_object_id(o)] { o.pos = pt }
			instr_draw_callout(app,o,proj.views,i<instr_stationary_count(s))
			continue
		}
		if o.kind == .SVG {
			o.pos = pt
			instr_draw_svg(app,o)
			continue
		}
		styled_note := o.kind == .Note && (o.note_style!=0 || s.proposal.valid && o.id in s.proposal.objects && s.property.key==.Text_Height)
		if o.kind >= .Frame || styled_note {
			change: Property_Change
			if s.proposal.valid { change = s.proposal.objects[o.id] }
			opacity := app.k3.cb.dim_alpha
			ink_canvas(app,o,ink_geometry(&app.vector_space,o,proposal=change),opacity)
			if s.selected[instr_object_id(o)] && !app.draw.parts_only && !(s.place.edit==o.id && o.kind==.Frame) {
				b := instr_object_bounds(o)
				r := instr_position(c,b.min,Vec2(b.max-b.min))
				border(ui,area,{r.x0-3,r.y0-3,r.x1+3,r.y1+3},accent,1)
			}
			continue
		}
		if o.kind == .Check || o.kind == .Cross {
			o.pos = pt
			for l in instr_symbol_strokes(o) {
				a := canvas_screen({area.x0,area.y0},c.pan,c.zoom,l.a)
				b := canvas_screen({area.x0,area.y0},c.pan,c.zoom,l.b)
				overlay_line(app,area,a,b,ui_apply_alpha(l.color,1-app.k3.cb.dim_alpha),max(1.2,f32(l.width)*c.zoom))
			}
			if s.selected[instr_object_id(o)] { border(ui,area,instr_position(c,pt,Vec2(2*instr_object_half(o))),accent,2) }
			continue
		}
		if o.kind == .Note {
			n := 0
			for n < len(o.text) && o.text[n] != 0 { n += 1 }
			instr_label(app,o,string(o.text[:n]))
		}
	}
	if app.renderer.initialized {
		for i in art_index(app).pages {
			o := property_preview(app,s.objects[i])
			o.pos += instr_shift(proj.objects,i)
			if instr_object_visible(c,o) { ink_canvas(app,o,page_ink(o,property_page(app),true,&app.vector_space),layer=1) }
		}
		artwork_preview(app)
	}
	if app.renderer.initialized && len(app.k3.draws) > 0 { k3_finalize_frame_hash(&app.k3,area) }
	if s.inserting_page { instr_page_preview(app) }
	if editing { draw_edit_overlay(app,area) }
	if editing || s.edit.canvas { instr_edit_guides(app,area) }
	if len(s.views)+len(s.objects) == 0 {
		ui_emit_text(ui,"Create a step from the current view",{area.x0+22,area.y0+28},muted,area)
	}
}

Instr_Action :: enum {
	Ghost_Installed, Ghost_Moved, Clear_Ghosts, Checkmark, Cross, Automatic_Maps, Preview_Maps, Draw_Rope, Toggle_Rope_Edit, Rope_Controls, Knot, Extrude, Insert_Knot, Delete_Knots, Dissolve, Toggle_Closed, Handle_Type, Insert_After, Used, Xray, Contacts, Features, Clear_Contacts, Rope, Rope_Point, Select_Rope, Edit_Rope, Remove_Rope,
	New_Step, Duplicate, Select, All, Hide, Show, Ghost, Ghost_Unchanged, Reset, Match, Frame,
	Orbit, Turntable, Pan, Zoom, Begin, Finish, Cancel, Add_Page, Begin_Insert_Page, Insert_Page, Place, Paginate,
	Move, Move_Object, Fit, Overview, Box, Note, Arrow, Arrow_Point, Arrow_Fade, Assembly, Cycle,
	Color, Material, Reset_Appearance, Begin_Note, Begin_Color, Begin_Engraving,
	Commit_Camera, Match_Framing, Match_Camera, Reset_Roll, Front, Right, Top, Isometric, Reverse,
	Select_Only, Delete, Insert, Clear_Selection, Renumber, Number_Pages,
	Select_Object, Page_Format, Reflow, Layout_Lock, Edit_Note, Preflight, Cancel_Print,
	Transform, Start_Edit, Accept_Edit, Cancel_Edit, Reset_Pose,
	Detect_Joints, Normal, Reverse_Normal, Joint_Offset, Tree_Select, Tree_Toggle,
	Isolate, Show_All, Reset_Position, Reset_Rotation, Reset_Scale, Visible, Invert, Deselect, Same_Component, Same_Thickness, Same_Sheet, Same_Type,
	Fade, Toggle_Rope, Rope_Color, Engraving, Restore_Camera, Align_Face, Toggle_Arrow_Edit, Transform_Arrows, Begin_Arrow_Color, Arrow_Color, Arrow_Width,
	Activate_Step, Copy_Selected, Copy_Backward, Copy_Forward, Toggle_Copy_Visibility,
	Import_SVG, Callout, Select_Map, Map_Scale, Map_Tab, Map_Outlines, Reset_Map, Restore_Maps, Disable_Maps, Enable_Maps, Delete_Maps, Xray_Intensity, Auto_Callouts, Map_Size, Preview_Contacts, All_Contacts, Selected_Contacts, Combine_Callouts,
	Highlight_Faces, Paint_Highlights, End_Highlights, Highlight_Color, Toggle_Highlight, Paint_Highlight, Remove_Highlight, Recolor_Highlights,
	Ungroup_Callouts, Select_Leader, Offset_Leader, Reset_Leader, Remove_Leader,
	Duplicate_Objects, Artwork, Begin_Artwork, Property, Page_Style, Fit_Box, Toggle_Helpers, Scratch, Assign_Asset, Pick_Asset, Move_Asset,
}

Cmd_Instr :: struct {
	relative: bool,
	reference: u32, // picked occurrence + 1, zero uses the selection
	world: bool,
	displacement,axis_point: Vec3_f64,
	degrees: f64,
	preset: Artwork_Preset,
	points: []Vec2_f64,
	property: ^Property_Request,
	graphic: ^Instr_SVG_Data,
	curve_edit: ^Cmd_Draw,
	action: Instr_Action,
	id: u32,
	add, span: bool,
	delta: Vec3,
	keep: bool,
	area: Rect,
	text: string,
	mode: Instr_Mode,
	canvas: bool,
	axis: u32,
	format: Instr_Format,
	local, plane, trackball, pointer_move, snap_move: bool,
	grid: Instr_Grid,
	individual: bool,
	direction: Vec3_f64,
}

instr_init :: proc(app: ^App_State) {
	s := &app.instr
	s.map_percent = 100
	instr_usage_init(&s.usage,app.allocator)
	s.inactive_selection = make([dynamic]bool,app.allocator)
	s.owners = make(map[u32]u32,app.allocator)
	s.override_counts = make(map[u32]int,app.allocator)
	s.override_index = make(map[[2]u64]int,app.allocator)
	s.selected = make(map[u64]bool,app.allocator)
	s.rope_ids = make(map[u64]bool,app.allocator)
	s.details = make([dynamic]Instr_Detail,app.allocator)
	s.map_styles = make([dynamic]Instr_Map_Style,app.allocator)
	s.knots = make([dynamic]Rope_Knot,app.allocator)
	s.controls = make(map[int]bool,app.allocator)
	s.segments = make(map[int]bool,app.allocator)
	s.blocks = make([dynamic]Instr_Block,app.allocator)
	s.frame_bounds = make([dynamic]Rect,app.allocator)
	s.part_bounds = make(map[u32]Step_Bounds,app.allocator)
	s.callout_edges = make(map[[2]u32]Callout_Edge,app.allocator)
	s.changed_bounds = make(map[u32]bool,app.allocator)
	s.objects = make([dynamic]Instr_Object,app.allocator)
	s.views = make([dynamic]Instr_View, app.allocator)
	s.labels = make(map[u32]Instr_Number,app.allocator)
	s.overrides = make([dynamic]Instr_Override, app.allocator)
	s.keys = make([dynamic]u64, app.allocator)
	s.next_instance = make([dynamic]u32,app.allocator)
	s.body_index = make(map[u64]int,app.allocator)
	s.plates = make([dynamic]Instr_Plate_GPU, app.allocator)
	s.score_swaps = make([dynamic]Score_Line_Swap, app.allocator)
}

instr_reset_board :: proc(s: ^Instr_State) {
	if s.board.art != nil {
		vector_space_destroy(s.board.art)
		free(s.board.art,s.objects.allocator)
	}
	s.board = {}
}

instr_destroy :: proc(s: ^Instr_State) {
	delete(s.place.points)
	delete(s.property_slots)
	delete(s.thumbnails)
	delete(s.art_index.blocks)
	delete(s.art_index.pages)
	instr_edit_end(s,false)
	instr_reset_board(s)
	instr_usage_destroy(&s.usage)
	delete(s.inactive_selection)
	delete(s.owners)
	delete(s.override_counts)
	delete(s.override_index)
	delete(s.details)
	delete(s.map_styles)
	delete(s.knots)
	delete(s.controls)
	delete(s.segments)
	delete(s.blocks)
	delete(s.frame_bounds)
	delete(s.part_bounds)
	delete(s.callout_edges)
	delete(s.changed_bounds)
	delete(s.objects)
	delete(s.views)
	delete(s.labels)
	delete(s.overrides)
	delete(s.selected)
	delete(s.rope_ids)
	delete(s.plates)
	delete(s.score_swaps)
	delete(s.keys)
	delete(s.next_instance)
	delete(s.body_index)
	delete(s.mating_preview)
	joint_clear(&s.joints)
}

instr_clear :: proc(s: ^Instr_State,keep_overrides := false,keep_owners := false,keep_bounds := false) {
	s.inserting_page,s.insert_overview = false,false
	if !keep_bounds { clear(&s.part_bounds) }
	clear(&s.callout_edges)
	clear(&s.changed_bounds)
	delete(s.place.points)
	s.art_index.count = -1
	s.place,s.property,s.page_style,s.manual_scope,s.step_scope = {},{},{},false,false
	s.leader = 0
	instr_end_mating_preview(s)
	instr_edit_end(s,false)
	instr_clear_maps(&s.usage)
	s.touching = false
	if !keep_owners { clear(&s.owners) }
	if !keep_overrides { clear(&s.override_index); clear(&s.override_counts) }
	clear(&s.details)
	clear(&s.map_styles)
	s.map_percent = 100
	clear(&s.knots)
	s.indexed = -1
	s.manual_maps,s.maps_disabled,s.rope_nodes,s.usage.valid,s.usage.mapped = false,false,false,false,false
	rope_clear_selection(s)
	s.next_rope = 0
	clear(&s.objects)
	s.assembly, s.editing_note, s.editing_color, s.material_open = false,false,false,false
	s.highlight_mode,s.highlight_hover = .Off,0
	s.board.dirty = true
	clear(&s.views)
	clear(&s.labels)
	s.next_object = 0
	if !keep_overrides { clear(&s.overrides) }
	clear(&s.selected)
	s.active, s.anchor, s.pages, s.prefix, s.next_id = 0, 0, 0, 0, 0
	s.changed, s.dragging = false, false
	s.draft_camera,s.draft_before = {},{}
	s.preview_view = 0
	s.generation = 0
}

instr_prepare :: proc(app: ^App_State, snap: ^Render_Snapshot) {
	s := &app.instr
	if snap == nil { return }
	vs := &app.vector_space
	if s.generation == snap.generation {
		if s.plate_revision != vs.parts_revision || s.plate_items != raw_data(vs.items) {
			instr_plate_faces(s,snap,vs)
		}
		return
	}
	m := &snap.model
	occurrences := make(map[u64]u64,context.temp_allocator)
	clear(&s.body_index)
	resize(&s.keys, len(m.bodies))
	resize(&s.next_instance,len(m.bodies))
	first := make([]u32,len(m.components),context.temp_allocator)
	resize(&s.plates, len(m.bodies))
	for b, i in m.bodies {
		// Circular chains let any selected occurrence enumerate just its family.
		s.next_instance[i] = u32(i)
		if ci := b.component_idx; int(ci) < len(first) && !brep_body_is_flat_only(m,u32(i)) {
			if first[ci] == 0 { first[ci] = u32(i+1) }
			else {
				head := first[ci]-1
				s.next_instance[i],s.next_instance[head] = s.next_instance[head],u32(i)
			}
		}
		key := hash_bytes_simd(transmute([]u8)brep_body_name(m,i))
		node := b.node_idx
		for depth := 0; int(node) < len(m.nodes) && depth < len(m.nodes); depth += 1 {
			key = hash_bytes_simd(transmute([]u8)brep_node_name(m,int(node)),key)
			node = m.nodes[node].parent_node
		}
		if int(b.component_idx) < len(m.components) {
			key = hash_bytes_simd(transmute([]u8)brep_component_token(m,int(b.component_idx)), key)
		}
		// Identically named bodies can share a node and component. Keep the
		// original key for the first, then disambiguate in occurrence order.
		ordinal := occurrences[key]
		occurrences[key] += 1
		if ordinal != 0 { key = hash_bytes_simd(mem.slice_to_bytes(([]u64{ordinal})),key) }
		s.keys[i] = key
		s.body_index[key] = i
	}
	s.usage.valid,s.usage.mapped = false,false
	s.generation = snap.generation
	instr_plate_faces(s,snap,vs,true)
}

// A manual flat face belongs to the component. Resolve its opposite skin
// once, then use the same face offsets in each occurrence's local frame.
instr_plate_faces :: proc(s: ^Instr_State,snap: ^Render_Snapshot,vs: ^Vector_Space_State,fresh := false) {
	m := &snap.model
	s.plate_revision,s.plate_items = vs.parts_revision,raw_data(vs.items)
	pairs := make(map[u32]Component_Analysis,context.temp_allocator)
	flipped := make([dynamic]u32,context.temp_allocator)
	for &it in vs.items {
		if it.kind != .Part || it.detached || it.stale || it.missing { continue }
		ci,fid := it.source_comp_idx,it.source_face_id
		if int(ci) >= len(snap.comp_analysis) || int(ci) >= len(m.components) || int(fid) >= len(m.faces) { continue }
		ca := snap.comp_analysis[ci]
		if it.flipped_side && m.components[ci].score_body_count > 0 && 2*int(ci)+1 < len(snap.score_surfaces) {
			append(&flipped,ci)
		}
		if fid == ca.default_front_face || fid == ca.default_back_face || ci in pairs ||
		   m.components[ci].flags & BRP0_COMP_FLAG_SHEET_METAL != 0 { continue }
		f := m.faces[fid]
		if f.surface_type != 0 || int(f.body_id) >= len(m.bodies) { continue }
		// A saved face index can point at a cut wall after reimport. Only
		// orient the veneer from a face parallel to the actual projection.
		slot := proj_pool_slot(&vs.proj_pool,it.proj_id)
		if slot < 0 || abs(dot64(f.normal,vs.proj_pool.bases[slot].n)) < 0.99999 { continue }
		b := m.bodies[f.body_id]
		if b.component_idx != ci { continue }
		pair := Component_Analysis{default_front_face=fid}
		for g,j in m.faces[b.face_start:][:b.face_count] {
			if g.surface_type != 0 || dot64(f.normal,g.normal) > -0.99999 { continue }
			d := abs(dot64(g.origin-f.origin,f.normal))
			if d > pair.thickness_mm {
				pair.thickness_mm,pair.default_back_face = d,b.face_start+u32(j)
			}
		}
		if pair.thickness_mm > COPLANAR_TOL_MM {
			pair.lay_flattable = true
			pairs[ci] = pair
		}
	}
	// Snapshot lines are in component order. Collapse linked placements and
	// adjacent runs so a whole assembly can switch sides in one draw.
	clear(&s.score_swaps)
	slice.sort(flipped[:])
	for ci,i in flipped {
		if i > 0 && ci == flipped[i-1] { continue }
		front,back := snap.score_surfaces[2*ci].lines,snap.score_surfaces[2*ci+1].lines
		if front.first == front.end && back.first == back.end { continue }
		if n := len(s.score_swaps); n > 0 {
			last := &s.score_swaps[n-1]
			if last.front.end == front.first && last.back.end == back.first {
				last.front.end,last.back.end = front.end,back.end
				continue
			}
		}
		append(&s.score_swaps,Score_Line_Swap{front,back})
	}
	if !fresh && len(pairs) == 0 && s.plate_base == snap.generation { return }
	s.plate_base = snap.generation
	for b,i in m.bodies {
		if pair,ok := pairs[b.component_idx]; ok {
			s.plates[i] = instr_plate_frame(m,b,pair)
		} else if i < len(snap.plate_frames) { s.plates[i] = snap.plate_frames[i] }
		else if int(b.component_idx) < len(snap.comp_analysis) { s.plates[i] = instr_plate_frame(m,b,snap.comp_analysis[b.component_idx]) }
		else { s.plates[i] = {} }
	}
	if len(pairs) > 0 { s.plate_base = hash_bytes_simd(mem.slice_to_bytes(s.plates[:]),snap.generation) }
	instr_plate_inks(s)
}

// The fourth lane of the plate normal is unused by geometry. Both studios
// and print consume the same occurrence color with the same material data.
instr_plate_inks :: proc(s: ^Instr_State) {
	s.plate_key = s.plate_base
	for &p in s.plates { p.axis.w = 0 }
	for d in s.details {
		if d.kind != .Engraving { continue }
		if i,ok := s.body_index[d.key]; ok {
			s.plates[i].axis.w = transmute(f32)d.color
			s.plate_key = fnv64a_bytes(mem.slice_to_bytes(([]u64{d.key,u64(d.color)})),s.plate_key)
		}
	}
}

instr_plate_frame :: proc(m: ^BRP0_Model, b: BRP0_Body, ca: Component_Analysis) -> (plate: Instr_Plate_GPU) {
	if !ca.lay_flattable || ca.thickness_mm <= 0 { return }
	// A narrow plate can have larger cut walls than either veneer. Use the
	// analyzed face pair in this occurrence, checking the baked separation.
	if int(ca.default_front_face) < len(m.faces) && int(ca.default_back_face) < len(m.faces) {
		src := m.faces[ca.default_front_face].body_id
		if int(src) < len(m.bodies) && m.faces[ca.default_back_face].body_id == src {
			owner := m.bodies[src]
			f,g := ca.default_front_face-owner.face_start,ca.default_back_face-owner.face_start
			if owner.face_count == b.face_count && f < b.face_count && g < b.face_count {
				front,back := m.faces[b.face_start+f],m.faces[b.face_start+g]
				n := front.normal
				d := dot64(back.origin-front.origin,n)
				if front.surface_type == 0 && back.surface_type == 0 && dot64(n,back.normal) < -0.99999 &&
				   math.abs(math.abs(d)-ca.thickness_mm) <= FOLD_TOL_MM {
					if d < 0 { n = -n }
					plate.origin = {f32(front.origin.x),f32(front.origin.y),f32(front.origin.z),f32(ca.thickness_mm)}
					plate.axis = {f32(n.x),f32(n.y),f32(n.z),0}
					return
				}
			}
		}
	}
	// Flat pattern and display bodies can have different topology.
	faces := m.faces[b.face_start:b.face_start+b.face_count]
	best: ^BRP0_Face
	for &face in faces {
		if face.surface_type == 0 && (best == nil || face.area > best.area) { best = &face }
	}
	if best == nil { return }
	for &face in faces {
		if face.surface_type != 0 || dot64(face.normal,best.normal) > -0.99999 { continue }
		d := dot64(face.origin-best.origin,best.normal)
		if math.abs(math.abs(d)-ca.thickness_mm) > 0.001 { continue }
		for j in 0 ..< 3 {
			plate.origin[j] = f32(best.origin[j])
			plate.axis[j] = f32(best.normal[j] * (d < 0 ? -1 : 1))
		}
		plate.origin.w = f32(ca.thickness_mm)
		break
	}
	return
}

// Reading order follows the view array. Imported captions may have suffixes.
Instr_Number :: struct { step, suffix: int }

instr_number :: proc(s: ^Instr_State, i: int) -> Instr_Number {
	if len(s.labels) != 0 {
		if n,ok := s.labels[s.views[i].id]; ok { return n }
	}
	return {i+1,0}
}

instr_number_text :: proc(n: Instr_Number) -> string {
	if n.step == 0 { return "—" }
	buf: [16]u8
	start := len(buf)
	for k := n.suffix; k > 0; k = (k-1)/26 {
		start -= 1
		buf[start] = u8('a'+(k-1)%26)
	}
	return fmt.tprintf("%d%s",n.step,string(buf[start:]))
}

instr_select :: proc(s: ^Instr_State, index: int, add, span: bool) {
	if index < 0 || index >= len(s.views) { return }
	if !add { clear(&s.selected) }
	if span {
		for i in min(index,s.anchor) ..= max(index,s.anchor) { s.selected[u64(s.views[i].id)] = true }
	} else {
		s.anchor = index
		id := u64(s.views[index].id)
		if add && s.selected[id] {
			delete_key(&s.selected,id)
			return
		}
		s.selected[id] = true
	}
}

instr_tiles :: proc(app: ^App_State, p: ^Render_Scene_Params) {
	s := &app.instr
	c := &s.board
	s.proposal = property_proposal(app)
	defer s.proposal = {}
	if c.zoom <= 0 || rect_width(c.rect) <= 0 || rect_height(c.rect) <= 0 { return }
	p.canvas = c.rect
	origin := canvas_screen({c.rect.x0,c.rect.y0},c.pan,c.zoom,{})
	p.grid = {origin.x,origin.y,canvas_dot_step(c.zoom)}
	paper := make([dynamic]Rect,context.temp_allocator)
	proj := instr_projection(s)
	for object_index in art_index(app).pages {
		o := property_preview(app,s.objects[object_index])
		pt := o.pos+instr_shift(proj.objects,object_index)
		size := instr_paper(o.format)
		r := rect_intersect(c.rect,instr_position(c,pt,{f32(size.x),f32(size.y)}))
		if rect_width(r) > 0 && rect_height(r) > 0 { append(&paper,r) }
	}
	p.paper = paper[:]
	if len(c.bounds) != len(s.views)+len(s.edit.step_copies) { return }
	count := len(c.visible)+len(s.edit.step_copies)
	out := make([dynamic]View_3D,0,count,context.temp_allocator)
	requests := make([]Board_Request,p.board.enabled ? count : 0,context.temp_allocator)
	dims := make([dynamic][3]Vec4,context.temp_allocator)
	editing := app.draw.tool == .Nodes
	live := board_preview(app)
	layout := p.content != nil && !app.renderer.atlas.retained
	for slot in 0..<count {
		v,i,bounds,moving := instr_canvas_view(s,slot)
		area := c.bounds[bounds]
		clip := rect_intersect(c.rect,area)
		if rect_width(clip) < 1 || rect_height(clip) < 1 { continue }
		if rect_width(area) <= 0 || rect_height(area) <= 0 { continue }

		frame := step_crop(app,v)
		if editing { append(&dims,board_dim_quad(c.rect,area,clip,v.page,frame.radius*c.zoom)) }
		if p.board.enabled && !(live && i == s.active) && !(s.edit.canvas && moving && s.edit.placement.delta.angle_deg != 0) {
			k := board_key(s,p,v)
			board_size(&k,&app.renderer,area)
			requests[len(out)] = {k,i}
			append(&out,View_3D{rect=area})
		} else {
			append(&out,instr_tile(app,i,area,moving || len(s.edit.step_copies)==0,layout))
		}
		out[len(out)-1].frame = frame
	}
	p.board.dims = dims[:]
	p.tiles = out[:]
	if p.board.enabled { board_schedule(app,p,requests[:len(out)]) }
}

instr_tile :: proc(app: ^App_State, index: int, area: Rect, preview := false,layout := false) -> View_3D {
	p := Render_Scene_Params{curr_snap=app_get_snapshot(app)}
	view_prepare(app,&p,index,preview,layout)
	return {area,p.cam,p.poses,p.curr_body_flags,p.effects,p.content,{},0}
}

instr_draft :: proc(s: ^Instr_State) -> bool {
	return s.assembly || len(s.views) == 0
}

// ID zero owns the unpublished pose and camera. Canvas selection is retained
// independently of the assembly camera.
instr_work_view :: proc(app: ^App_State) -> Instr_View {
	s := &app.instr
	if !instr_draft(s) {
		v := s.views[s.active]
		id := u64(v.id)
		if s.preview_view == id { v.camera = s.preview_camera }
		return v
	}
	return {camera=s.draft_camera.distance > 0 ? s.draft_camera : app.camera}
}

instr_frame_rect :: proc(view: Instr_View, area: Rect) -> Rect {
	size := instr_size(view)
	half := size*(0.46*min(rect_width(area)/size.x,rect_height(area)/size.y))
	center := rect_center(area)
	return {math.round(center.x-half.x),math.round(center.y-half.y),math.round(center.x+half.x),math.round(center.y+half.y)}
}

instr_viewport_camera :: proc(view: Instr_View, area: Rect) -> Orbit_Camera {
	cam := view.camera
	if view.id != 0 && rect_width(area) > 1 && rect_height(area) > 1 {
		height := max(f32(1),rect_height(instr_frame_rect(view,area)))
		cam.distance = camera_ortho_half_height(cam)*rect_height(area)/(0.42*height)
	}
	return cam
}

instr_view_camera :: proc(app: ^App_State,p: ^Render_Scene_Params,index: int,preview: bool,base: Instr_View) {
	s := &app.instr
	view := base
	if preview && index>=0 { view = property_step(s,view) }
	if preview && s.edit.canvas && s.edit.modified && s.edit.placement.delta.angle_deg != 0 && s.selected[u64(view.id)] {
		instr_canvas_rotate_camera(&view.camera,s.edit.placement)
	}
	p.cam = instr_viewport_camera(view,index < 0 ? p.design_rect : Rect{})
	p.selected_face, p.hovered_face = max(u32), max(u32)
	if index<0 && preview && s.highlight_mode!=.Off && s.highlight_hover!=0 { p.hovered_face = s.highlight_hover-1 }
	if index < 0 && s.edit.picking_normal { p.hovered_face = s.edit.face }
}

instr_display_pose :: proc(s: ^Instr_State,view: u32,key: u64,preview: bool) -> Instr_Override {
	if preview && s.edit.bodies != nil {
		if pending,ok := s.edit.overrides[{key,u64(view)}]; ok { return pending }
	}
	o,_ := instr_override(s,view,key)
	return o
}

instr_gpu_pose :: proc(o: Instr_Override,b: BBox_f64) -> (pose: Instr_Pose_GPU) {
	pose.rotation.w = 1
	if o.rotation != 0 || o.move != {} || o.stretch != {} {
		pose.pivot.xyz = Vec3((b.min+b.max)*0.5)
		pose.offset.xyz = Vec3(o.move)
		if q := o.rotation; q != 0 { pose.rotation = {f32(q.x),f32(q.y),f32(q.z),f32(q.w)} }
		if o.stretch != {} {
			pose.sx.xyz,pose.sy.xyz,pose.sz.xyz = Vec3(o.stretch[0]),Vec3(o.stretch[1]),Vec3(o.stretch[2])
		}
	}
	pose.offset.w = f32(o.color & 0xffffff)
	pose.pivot.w = f32(u32(o.material) | (o.color != 0 ? u32(8) : 0))
	return
}

instr_appearance :: proc(app: ^App_State,p: ^Render_Scene_Params,index: int,preview: bool,view: Instr_View) {
	s := &app.instr
	p.poses = make([]Instr_Pose_GPU,len(s.keys),context.temp_allocator)
	// Only the live editor may bypass vertex transforms. Publication and
	// picking continue to consume the complete pose array.
	p.identity_poses = index < 0 && preview && len(s.keys) > 0
	tint: u32
	live := false
	if preview && s.editing_color && s.color_action == .Color && (index < 0 || !instr_draft(s) && index == s.active) {
		tint,live = instr_color(ui_text_input_str(&s.note))
	}
	for key, i in s.keys {
		if brep_body_is_flat_only(&p.curr_snap.model,u32(i)) {
			p.curr_body_flags[i] = BODY_FLAG_HIDDEN
			continue
		}
		o := instr_display_pose(s,view.id,key,preview)
		if live && app.selected_parts[i] { o.color = tint }
		p.curr_body_flags[i] = o.visibility & (BODY_FLAG_HIDDEN | 1024)
		p.poses[i] = instr_gpu_pose(o,p.curr_snap.body_fit[i].fit)
		if p.identity_poses && p.poses[i] != (Instr_Pose_GPU{rotation={0,0,0,1}}) { p.identity_poses = false }
		// Separate edge selection from Arrange's full-surface selection mask.
		if index < 0 && app.selected_parts[i] { p.curr_body_flags[i] |= 2048 }
	}
	// Outline affected copies without changing the selection or saved visibility.
	if index < 0 && preview {
		for member in s.edit.instances { p.curr_body_flags[member.body] |= 2048 }
	}
	instr_effects(app,p,view.id,preview,index < 0 && preview)
	e := &p.effects
	p.identity_poses = p.identity_poses && !e.motion && !e.xray && !e.rope_xray && len(e.ropes)==0 && len(e.patches)==0
}

instr_frame :: proc(app: ^App_State, snap: ^Render_Snapshot, view: ^Instr_View) {
	s := &app.instr
	bounds: BBox_f64
	best := 0
	for key,i in s.keys {
		if brep_body_is_flat_only(&snap.model,u32(i)) { continue }
		if i >= len(snap.body_fit) || !snap.body_fit[i].valid { continue }
		o,_ := instr_override(s,view.id,key)
		if o.visibility == BODY_FLAG_HIDDEN { continue }
		b := snap.body_fit[i].fit
		priority := app.selected_parts[i] ? 3 : 1
		if priority < best { continue }
		b = instr_pose_bounds(b,o)
		bounds = priority > best ? b : bbox_union(bounds,b)
		best = priority
	}
	if best > 0 { camera_fit_bbox(&view.camera,bounds,{0,0,180,view.square != 0 || view.id == 0 ? 180 : 84}) }
}

instr_visible :: proc(s: ^Instr_State, snap: ^Render_Snapshot, i: int) -> bool {
	if brep_body_is_flat_only(&snap.model,u32(i)) { return false }
	id := instr_draft(s) ? u32(0) : s.views[s.active].id
	return instr_shown(s,id,s.keys[i])
}

instr_selection :: proc(app: ^App_State, snap: ^Render_Snapshot, action: Instr_Action) -> bool {
	s := &app.instr
	if action == .Deselect { app_clear_part_selection(app); return true }
	vs := &app.vector_space
	groups := make(map[u32]bool,context.temp_allocator)
	hosts := make(map[u32]u32,context.temp_allocator)
	if action == .Same_Sheet {
		for &it in vs.items {
			if it.kind != .Part || it.host_sheet_id == FLAT_ITEM_NONE || it.overhang_warn || int(it.source_body_id) >= len(s.keys) { continue }
			if snap.model.bodies[it.source_body_id].component_idx != it.source_comp_idx { continue }
			old,ok := hosts[it.source_body_id]
			hosts[it.source_body_id] = ok && old != it.host_sheet_id ? FLAT_ITEM_NONE : it.host_sheet_id
		}
	}
	group :: proc(s: ^Instr_State, snap: ^Render_Snapshot, action: Instr_Action, hosts: map[u32]u32, i: int) -> u32 {
		if action == .Same_Component {
			id := snap.model.bodies[i].component_idx
			if int(id) < len(snap.model.components) { return id }
		} else if action == .Same_Thickness {
			if th := s.plates[i].origin.w; th > 0 { return u32(math.round(th*1000)) }
		} else if id,ok := hosts[u32(i)]; ok { return id }
		return FLAT_ITEM_NONE
	}
	related := action != .Visible && action != .Invert && action != .Same_Type
	parts := action != .Same_Type || app_selected_part_count(app) != 0
	ropes := action != .Same_Type || len(s.rope_ids) != 0
	if !parts && !ropes { return true }
	if related {
		for i in 0 ..< len(s.keys) {
			if !app.selected_parts[i] || !instr_visible(s,snap,i) { continue }
			if id := group(s,snap,action,hosts,i); id != FLAT_ITEM_NONE { groups[id] = true }
		}
		if len(groups) == 0 { app_set_status(app,"No matching %v data for selected parts",action); return false }
	}
	app.selected_face = max(u32)
	for i in 0 ..< len(s.keys) {
		yes := parts && instr_visible(s,snap,i)
		if action == .Invert { yes = yes && !app.selected_parts[i] }
		if related { yes = yes && (app.selected_parts[i] || groups[group(s,snap,action,hosts,i)]) }
		app.selected_parts[i] = yes
	}
	if ropes && !related && !instr_draft(s) && !app.draw.parts_only {
		for d in s.details {
			if d.kind != .Rope || d.view != s.views[s.active].id { continue }
			id := rope_id(d)
			if rope_hidden(d) || action == .Invert && s.rope_ids[id] { delete_key(&s.rope_ids,id) }
			else { s.rope_ids[id] = true }
		}
		rope_rebind(s,rope_focus_id(s))
	}
	app_set_status(app,"Selected %d objects",app_selected_part_count(app)+len(s.rope_ids))
	return true
}

// A joint axis points into its receiver. Pulling the receiver off a stationary
// tab reverses the extraction direction. Internal contacts impose no constraint.
instr_directions :: proc(app: ^App_State, snap: ^Render_Snapshot) -> (axes: []Vec3_f64, distance: f64, conflict: bool) {
	s := &app.instr
	r := &s.joints
	if app.joint_job.model != nil { return }
	if app.tab_slots.valid && !app.tab_slots.scoped && app.tab_slots.generation == snap.generation { r = &app.tab_slots }
	distance = 25
	if !r.valid || r.scoped || r.generation != snap.generation { return }
	choices := make([dynamic]Vec3_f64,context.temp_allocator)
	for &j in r.items {
		tab,slot := app.selected_parts[j.tab],app.selected_parts[j.slot]
		if tab == slot { continue }
		if !instr_visible(s,snap,int(j.tab)) || !instr_visible(s,snap,int(j.slot)) { continue }
		if j.status != .confirmed { conflict = true; continue }
		axis := tab ? -j.axis : j.axis
		distance = max(distance,1.5*j.engagement)
		duplicate := false
		for v in choices { if dot64(v,axis) >= JOINT_COS { duplicate = true; break } }
		if !duplicate { append(&choices,axis) }
	}
	axes = choices[:]
	return
}

instr_apply :: proc(app: ^App_State, c: Cmd_Instr) -> bool {
	if c.action != .Toggle_Helpers && !(c.action == .Property && c.property != nil && c.property.key in VIEW_PROPERTIES) {
		app.renderer.atlas.inputs_valid = false
	}
	if c.action == .Cancel { app.joint_job.resume_view = 0 }
	s := &app.instr
	s.changed = false
	snap := app_get_snapshot(app)
	if snap == nil { app_set_status(app,"Load an assembly first"); return false }
	if app.studio != .Instructions {
		#partial switch c.action {
		case .Restore_Camera: return app_execute_command_inner(app,Cmd_Reset_Camera{})
		case .Frame: return app_execute_command_inner(app,Cmd_Frame_Selection{})
		case .Front,.Right,.Top,.Isometric,.Reverse,.Align_Face,.Reset_Roll:
			return view_camera_preset(app,snap,&app.camera,c.action)
		}
	}
	instr_prepare(app,snap)
	if s.dragging && c.action != .Finish && c.action != .Cancel && c.action != .Orbit && c.action != .Turntable && c.action != .Pan && c.action != .Zoom { return false }
	if s.edit.mode != .None && c.action != .Cancel_Edit && c.action != .Accept_Edit && c.action != .Detect_Joints { return false }
	#partial switch c.action {
	case .Draw_Rope,.Rope,.Edit_Rope,.Select_Rope,.Toggle_Rope_Edit,.Rope_Controls:
		s.step_scope,s.manual_scope = true,false
		if !rope_editing(app) && (app.draw.tool == .Nodes || app.draw.parts_only) { _ = instr_art_command(app,{action=.Tool,tool=.Off}) }
	}
	#partial switch c.action {
	case .New_Step,.Insert_After,.Duplicate,.Select_Object,.Select,.Box,.All,.Clear_Selection,.Select_Only,.Select_Map,.Callout,.Combine_Callouts:
		property_cancel(app)
		s.manual_scope,s.step_scope = false,false
		s.leader = 0
	case .Start_Edit: s.leader = 0
	}
	defer if s.leader > 0 && instr_selected_callout(s) < 0 { s.leader = 0 }
	if c.action == .Begin_Insert_Page && !s.inserting_page {
		s.insert_overview,s.insert_pan,s.insert_zoom = s.board.wrapped,s.board.pan,s.board.zoom
	}
	if s.board.wrapped {
		#partial switch c.action {
		case .New_Step,.Insert_After,.Duplicate,.Duplicate_Objects,.Start_Edit,.Activate_Step,.Begin_Insert_Page,.Add_Page,.Insert_Page:
			instr_unwrap(s,app.ui.input.mouse_pos)
		}
	}
	layout_edit := s.edit.canvas && !s.edit.leader_drag
	focus := rope_focus_id(s)
	defer if s.changed && focus != 0 && s.rope_ids[focus] && rope_focus_id(s) != focus { rope_rebind(s,focus) }
	defer {
		if s.changed {
			if c.action == .Page_Format || c.action == .Number_Pages || c.action == .Delete ||
			   c.action == .Property && c.property != nil && c.property.key == .Format {
				instr_flow_pages(s)
			}
			if c.action==.Move_Object {
				symbol_follow_commit(s,s.objects[c.id])
			} else if c.action==.Move || c.action==.Insert || c.action==.Transform && c.canvas || c.action==.Accept_Edit && layout_edit {
				for key in s.selected {
					if key>>32!=1 { continue }
					if slot := property_slot(s,key); slot>=0 { symbol_follow_commit(s,s.objects[slot]) }
				}
			}
			if c.action != .Property && c.action != .Page_Style && !(c.action==.Artwork && c.id!=0) { s.art_index.count = -1 }
			if s.highlight_mode!=.Off { s.edit.pick_requested = false }
			instr_end_mating_preview(s)
			if c.action != .Number_Pages && c.action != .Transform_Arrows && c.action != .Map_Size && c.action != .Map_Scale && c.action != .Map_Tab &&
			   c.action != .Map_Outlines && c.action != .Reset_Map && c.action != .Restore_Maps { s.board.dirty = true }
			#partial switch c.action {
			case .New_Step,.Insert_After,.Duplicate,.Move,.Move_Object,.Insert,.Place,.Paginate,.Reflow,.Transform,.Accept_Edit:
				if (c.action != .Transform || c.canvas) && (c.action != .Accept_Edit || layout_edit) { instr_follow_callouts(s) }
			}
			#partial switch c.action {
			case .New_Step,.Insert_After,.Duplicate,.Delete,.Move,.Insert,.Place,.Paginate,.Reflow,.Page_Format,.Transform,.Accept_Edit:
				if (c.action != .Transform || c.canvas) && (c.action != .Accept_Edit || layout_edit) { s.indexed = -1 }
			}
			#partial switch c.action {
			case .New_Step,.Used,.Automatic_Maps,.Delete_Maps:
				s.usage.ranks_dirty = true
				s.usage.mapped = false
			case .Insert_After,.Duplicate,.Delete,.Insert:
				s.usage.valid,s.usage.mapped = false,false
			case .Place,.Paginate,.Reflow,.Page_Format,.Add_Page,.Insert_Page:
				s.usage.mapped = false
			}
		}
	}
	switch c.action {
	case .Scratch: return scratch_open(app,app.ui.input.mouse_pos,false)
	case .Assign_Asset,.Move_Asset: return scratch_assign(app,c)
	case .Pick_Asset: return scratch_pick(app,int(c.id)-1)
	case .Fit_Box: return artwork_fit_box(app)
	case .Artwork: return artwork_commit(app,c)
	case .Begin_Artwork: return artwork_begin(app,c)
	case .Property: return property_commit(app,c.property)
	case .Page_Style:
		s.manual_scope = true
		if !c.keep { page_style_set(s,c.id == 1 ? framed_page() : Instr_Page_Style{}) }
		return true
	case .Activate_Step:
		for v,i in s.views {
			if v.id == c.id || c.id == 0 && s.selected[u64(v.id)] { instr_activate(s,i); return true }
		}
		return false
	case .Toggle_Copy_Visibility:
		s.copy_visibility = !s.copy_visibility
		app_set_status(app,"Copy visibility · %s",s.copy_visibility ? "On" : "Off")
	case .Copy_Selected,.Copy_Backward,.Copy_Forward:
		return instr_propagate(app,c.action)
	case .Engraving:
		color,ok := instr_color(c.text)
		if !ok || app_selected_part_count(app) == 0 { return false }
		n := 0
		for d in s.details {
			if d.kind == .Engraving {
				if i,bound := s.body_index[d.key]; bound && app.selected_parts[i] { continue }
			}
			s.details[n] = d
			n += 1
		}
		resize(&s.details,n)
		if color != 0 {
			for key,i in s.keys {
				if app.selected_parts[i] { append(&s.details,Instr_Detail{kind=.Engraving,key=key,color=color}) }
			}
		}
		instr_plate_inks(s)
		s.changed = true
	case .Combine_Callouts: return instr_combine_callouts(app)
	case .Ungroup_Callouts: return instr_ungroup_callouts(app)
	case .Select_Leader: return instr_select_leader(app,c)
	case .Offset_Leader,.Reset_Leader,.Remove_Leader:
		return instr_edit_leader(app,c.action,{c.displacement.x,c.displacement.y})
	case .Callout,.Auto_Callouts: return instr_add_callouts(app,c.action == .Auto_Callouts)
	case .Disable_Maps,.Enable_Maps,.Delete_Maps:
		instr_set_maps(s,c.action)
	case .Select_Map,.Map_Size,.Map_Scale,.Map_Tab,.Map_Outlines,.Reset_Map,.Restore_Maps:
		return instr_map_command(app,c)
	case .Preview_Maps, .Automatic_Maps:
		if s.maps_disabled {
			if c.action == .Preview_Maps { return false }
			instr_set_maps(s,.Enable_Maps)
		}
		if !s.manual_maps {
			if c.action == .Preview_Maps { return false }
			s.usage.valid,s.usage.mapped = false,false
			instr_map_report(app)
			return true
		}
		s.manual_maps = false
		s.usage.valid,s.usage.mapped = false,false
		if c.action == .Preview_Maps {
			instr_preview_maps(app)
			s.manual_maps,s.usage.valid,s.usage.mapped = true,false,false
			return true
		}
		instr_clear_map_marks(s)
		s.changed = true
		instr_map_report(app)
	case .Draw_Rope:
		if instr_draft(s) { return false }
		s.edit = {drawing=true,mode=.Move,path=make([dynamic]Rope_Knot,2,app.allocator)}
		app_set_status(app,"Click the first rope anchor · hover a rim to snap")
	case .Knot,.Extrude,.Insert_Knot,.Delete_Knots,.Dissolve,.Toggle_Closed,.Handle_Type:
		return rope_action(app,c)
	case .Rope_Controls:
		if !instr_has_rope(s) || c.id > 15 { return false }
		s.rope_nodes = true
		app.draw.mode = max(app.draw.mode,1)
		rope_only(s,-1)
		for id,i in rope_controls(len(rope_path(s,s.details[s.rope_edit-1])),0) {
			if c.id & (1<<uint(i)) != 0 { s.controls[id] = true }
		}
	case .Toggle_Rope_Edit:
		if !instr_has_rope(s) || rope_hidden(s.details[s.rope_edit-1]) { return false }
		s.rope_nodes = !s.rope_nodes
		app.draw.mode = 1
		rope_only(s,-1)
	case .Tree_Select, .Tree_Toggle:
		ids := make([dynamic]u32,context.temp_allocator)
		if len(snap.model.nodes) > 0 {
			if int(c.id) >= len(snap.model.nodes) { return false }
			app_collect_node_subtree_bodies(app,&snap.model,c.id,false,&ids)
		} else if int(c.id) < len(s.keys) { append(&ids,c.id) }
		if len(ids) == 0 { return false }
		if c.action == .Tree_Select {
			if s.rope_nodes { s.rope_nodes = false; rope_only(s,-1) }
			if !c.add && !c.span { app_clear_part_selection(app) }
			select_all := !c.add
			for id in ids { if !app.selected_parts[id] { select_all = true } }
			for id in ids { app.selected_parts[id] = select_all }
			app_update_selected_face_from_parts(app)
			return true
		}
		// A body eye targets the row even while a rope is active.
		rope,selection := s.rope_edit,s.rope_ids
		s.rope_ids = nil
		defer s.rope_ids = selection
		s.rope_edit = 0
		defer s.rope_edit = rope
		old := make([]bool,len(app.selected_parts),context.temp_allocator)
		copy(old,app.selected_parts[:])
		defer copy(app.selected_parts[:],old)
		for &selected in app.selected_parts { selected = false }
		hide := true
		for id in ids {
			app.selected_parts[id] = true
			if !instr_visible(s,snap,int(id)) { hide = false }
		}
		return instr_apply(app,{action=hide ? .Hide : .Show})
	case .Same_Type:
		property_cancel(app)
		s.manual_scope,s.step_scope = false,!c.canvas
		if !c.canvas { return instr_selection(app,snap,c.action) }
		s.leader = 0
		instr_select_same_type(app)
		return true
	case .Visible, .Invert, .Deselect, .Same_Component, .Same_Thickness, .Same_Sheet:
		return instr_selection(app,snap,c.action)
	case .Ghost_Installed,.Ghost_Moved,.Clear_Ghosts,.Used,.Xray,.Xray_Intensity,.Fade,.Toggle_Rope,.Rope_Color,.Rope,.Rope_Point,.Select_Rope,.Edit_Rope,.Remove_Rope:
		return instr_detail_command(app,c)
	case .Highlight_Faces,.Paint_Highlights,.End_Highlights,.Highlight_Color,.Toggle_Highlight,.Paint_Highlight,.Remove_Highlight,.Recolor_Highlights:
		return instr_highlight_command(app,c)
	case .Contacts,.Features,.Clear_Contacts,.Preview_Contacts,.All_Contacts,.Selected_Contacts: return instr_mating(app,c.action)
	case .Detect_Joints: return joint_detect(app,JOINT_DEFAULT_CLEARANCE,true)
	case .Normal, .Reverse_Normal, .Joint_Offset:
		move := c
		move.action,move.mode = .Transform,.Move
		move.axis = c.action == .Normal ? 4 : c.action == .Reverse_Normal ? 5 : 6
		return instr_transform(app,move)
	case .Duplicate_Objects:
		if !instr_duplicate_begin(app,c) { return false }
		if c.keep { return true }
		// Headless placement uses the same move solver and commit as Shift+D.
		if !instr_transform(app,{mode=.Move,canvas=c.canvas,delta=c.delta}) {
			instr_edit_end(s,false)
			return false
		}
		return instr_apply(app,{action=.Accept_Edit})
	case .Start_Edit: return instr_edit_begin(app,c)
	case .Transform: return instr_transform(app,c)
	case .Accept_Edit, .Cancel_Edit:
		if s.edit.mode == .None { return false }
		if s.edit.leader_drag {
			delta := s.edit.leader_delta
			instr_edit_end(s,false)
			if c.action == .Cancel_Edit || delta == {} { return true }
			return instr_edit_leader(app,.Offset_Leader,delta)
		}
		s.changed = c.action == .Accept_Edit && s.edit.valid && (s.edit.modified || instr_copying(&s.edit))
		if s.changed && instr_copying(&s.edit) { instr_duplicate_commit(app) }
		if s.changed && s.edit.drawing {
			app_clear_part_selection(app)
			d := Instr_Detail{kind=.Rope,view=s.views[s.active].id,key=u64(len(s.knots)),face=2,radius=1}
			rope_assign_id(s,&d)
			s.rope_ids[rope_id(d)] = true
			append(&s.knots,..s.edit.path[:])
			append(&s.details,d)
			s.rope_edit,s.rope_nodes = len(s.details),true
			app.draw.mode = 1
			rope_only(s,3)
		}
		if s.changed && s.edit.rope && len(s.edit.copies) == 0 {
			if len(s.edit.touched) == 0 || s.edit.extruding { rope_store(s,s.rope_edit-1,s.edit.path[:]) }
			else {
				path := rope_private(s,s.rope_edit-1)
				for i in s.edit.touched { path[i] = s.edit.path[i] }
			}
			if s.edit.dissolving { rope_only(s,-1) }
			if s.edit.extruding { rope_only(s,s.edit.first ? 0 : 3*(len(s.edit.path)-1)) }
		}
		if s.changed && s.edit.canvas {
			if s.edit.insert { s.usage.valid,s.usage.mapped = false,false }
			s.changed = instr_copying(&s.edit)
			if s.edit.mode != .Move || s.edit.placement.delta.angle_deg != 0 { instr_place_commit(s,s.edit.placement) }
			if s.edit.mode == .Move && !instr_move_selection(s,s.edit.offset,s.edit.insert,s.edit.before) { return false }
		}
		if s.edit.canvas || s.edit.rope { app.gesture,app.vec_rot_align = {},{} }
		instr_edit_end(s,s.changed)
	case .Reset_Pose, .Reset_Position, .Reset_Rotation, .Reset_Scale:
		return instr_transform(app,Cmd_Instr{mode=.Reset,action=c.action})
	case .Assembly:
		clear(&s.selected)
		for o in s.overrides {
			if o.view == 0 { s.changed = true; instr_unshare(s,0); break }
		}
		for i := len(s.overrides)-1; i >= 0; i -= 1 {
			if s.overrides[i].view == 0 { instr_drop_override(s,i); s.changed = true }
		}
		rope_clear_selection(s)
		s.assembly = true
		s.highlight_mode = .Off
		s.preview_view = 0
		s.draft_camera = app.camera
	case .New_Step, .Insert_After, .Duplicate:
		v := instr_work_view(app)
		if c.action == .Duplicate && v.id != 0 { v = s.views[s.active] }
		at := c.action == .New_Step ? 0 : v.id == 0 ? len(s.views) : s.active+1
		source := v.id
		s.next_id += 1
		if c.action != .Duplicate { v.frame_style,v.shape,v.shadow,v.unnumbered = 0,.Rectangle,false,false }
		v.id,v.step,v.square = s.next_id,s.next_id,1
		instr_invalidate_bounds(s,v.id)
		if c.action == .New_Step { instr_prepend_page(app,&v,source) }
		else { instr_place_new(app,&v,c.action == .Insert_After) }
		for i in 0 ..< len(s.details) {
			d := s.details[i]
			if c.action == .Insert_After && d.kind == .Patch && d.radius == AUTO_MATING { continue }
			if source != 0 && d.view == source && (c.action == .Duplicate || d.kind == .Rope || c.action == .Insert_After && d.kind != .Used) {
				d.view = v.id
				append(&s.details,d)
			}
		}
		instr_inherit(s,v.id,source)
		if c.action == .Duplicate && source != 0 {
			for i in 0 ..< len(s.objects) {
				o := s.objects[i]
				if o.kind == .Callout {
					link := instr_callout(o)
					if link.parent != source { continue }
					link.parent = v.id
					mem.copy(&o.text[0],&link,size_of(link))
					s.next_object += 1
					o.id = s.next_object
					append(&s.objects,o)
					continue
				}
			}
		}
		append(&s.views,Instr_View{})
		copy(s.views[at+1:],s.views[at:len(s.views)-1])
		s.views[at] = v
		if c.action == .New_Step && s.usage.valid {
			front := len(s.views) > 1 && source == s.views[1].id && !s.views[1].unnumbered
			for &id,i in s.usage.first {
				if front {
					if id == source { id = v.id }
					continue
				}
				if brep_body_is_flat_only(&snap.model,u32(i)) || !instr_shown(s,v.id,s.keys[i]) { continue }
				id = v.id
			}
		}
		if len(s.labels) != 0 { _ = instr_import_labels(s) }
		instr_activate(s,at)
		instr_select(s,at,false,false)
		r := instr_position(&s.board,v.pos,instr_size(v))
		if s.board.zoom > 0 && !rect_contains(s.board.rect,rect_center(r)) {
			canvas_navigate(&s.board.pan,&s.board.zoom,rect_center(s.board.rect)-rect_center(r),0,{})
		}
		s.changed = true
	case .Cycle:
		if len(s.views) == 0 { return false }
		inc := c.delta.x < 0 ? -1 : 1
		instr_activate(s,clamp(s.active+inc,0,len(s.views)-1))
	case .Select_Object:
		if int(c.id) >= len(s.objects) || app.draw.parts_only && instr_annotation(s.objects[c.id].kind) { return false }
		id := instr_object_id(s.objects[c.id])
		if c.keep && s.selected[id] && !c.add { return true }
		if !c.add { clear(&s.selected) }
		if s.selected[id] { delete_key(&s.selected,id) }
		else { s.selected[id] = true }
	case .Select:
		for v,i in s.views {
			if v.id != c.id { continue }
			if c.keep && s.selected[u64(v.id)] && !c.add && !c.span {
				return true
			}
			instr_select(s,i,c.add,c.span)
			return true
		}
		return false
	case .All:
		clear(&s.selected)
		for v in s.views { s.selected[u64(v.id)] = true }
	case .Select_Only:
		if len(s.views) == 0 { return false }
		instr_select(s,s.active,false,false)
	case .Toggle_Helpers:
		app.hide_canvas_helpers = !app.hide_canvas_helpers
	case .Fit:
		s.board.wrapped = false
		instr_canvas_fit(s)
	case .Overview:
		b := &s.board
		if b.wrapped {
			b.wrapped,b.zoom,b.pan = false,b.saved_zoom,b.saved_pan
		} else {
			b.wrapped,b.saved_zoom,b.saved_pan = true,b.zoom,b.pan
			instr_canvas_fit(s)
		}
	case .Clear_Selection:
		clear(&s.selected)
	case .Delete:
		if s.leader > 0 { return instr_edit_leader(app,.Remove_Leader,{}) }
		maps := 0
		for key in s.selected {
			if !instr_is_map(key) { continue }
			x := instr_map_style(s,key)
			x.hidden = true
			instr_set_map(s,x)
			maps += 1
		}
		if maps > 0 && maps == len(s.selected) {
			clear(&s.selected)
			return true
		}
		for i := len(s.map_styles)-1; i >= 0; i -= 1 {
			key := s.map_styles[i].key
			if s.selected[instr_map_parent(key)] { instr_set_map(s,{key=key,scale=1}) }
		}
		return instr_delete_selection(s)
	case .Renumber:
		instr_renumber(s)
	case .Number_Pages:
		count := instr_number_pages(s)
		s.changed = count > 0
		if s.changed { app_set_status(app,"Renumbered %d pages by step order",count) }
		else { app_set_status(app,"No page numbers changed") }
	case .Box:
		proj := instr_projection(s)
		if !c.add && !c.keep { clear(&s.selected) }
		if !s.maps_disabled && !app.draw.parts_only {
			instr_resolve_maps(app)
			for page,object_index in s.objects {
				if page.kind != .Page { continue }
				for sh in s.usage.pages[page.page].sheets {
					f := instr_map_frame(s,sh)
					if f.hidden || !box_select_matches(c.area,instr_map_rect(&s.board,f,page.pos+instr_shift(proj.objects,object_index)),c.span) { continue }
					if c.keep { delete_key(&s.selected,sh.key) } else { s.selected[sh.key] = true }
				}
			}
		}
		for i in instr_candidates(s,c.area) {
			v := s.views[i]
			r := instr_position(&s.board,v.pos+instr_shift(proj.views,i),instr_size(v))
			if instr_box_hit(c.area,r) && box_select_matches(c.area,instr_step_pick_rect(app,v,r),c.span) {
				if c.keep { delete_key(&s.selected,u64(v.id)); continue }
				s.selected[u64(v.id)] = true
				s.anchor = i
			}
		}
		for o,object_index in s.objects {
			if o.kind == .Page || o.kind==.Arrow && o.arrow_hidden || app.draw.parts_only && instr_annotation(o.kind) { continue }
			b := ink_bounds(&app.vector_space,o)
			if c.span && (o.kind == .Frame || o.kind == .Divider) {
				board := &s.board
				origin := Vec2{board.rect.x0,board.rect.y0}
				shift := instr_shift(proj.objects,object_index)
				lo := canvas_world(origin,board.pan,board.zoom,{c.area.x0,c.area.y0})-shift
				hi := canvas_world(origin,board.pan,board.zoom,{c.area.x1,c.area.y1})-shift
				if !ink_intersection(&app.vector_space,o,{lo,hi}) { continue }
			}
			if box_select_matches(c.area,instr_position(&s.board,b.min+instr_shift(proj.objects,object_index),Vec2(b.max-b.min)),c.span) {
				if c.keep { delete_key(&s.selected,instr_object_id(o)) } else { s.selected[instr_object_id(o)] = true }
			}
		}
	case .Move, .Insert:
		return instr_move_selection(s,Vec2_f64{f64(c.delta.x),f64(c.delta.y)},c.action == .Insert,c.id)
	case .Move_Object:
		if int(c.id) >= len(s.objects) { return false }
		o := &s.objects[c.id]
		if o.kind == .Page { return false }
		d := Vec2_f64{f64(c.delta.x),f64(c.delta.y)}
		o.pos += d
		o.page = instr_host(s,instr_object_center(o^))
		s.changed = true
	case .Toggle_Arrow_Edit:
		return instr_art_command(app,{action=.Tool,tool=app.draw.tool == .Nodes || s.place.edit!=0 ? .Off : .Nodes})
	case .Transform_Arrows:
		if c.curve_edit == nil || app.draw.tool != .Nodes { return false }
		vs := canvas_space(app)
		edit := c.curve_edit^
		// Snapping may coincide with another arrow but the two stay independent.
		edit.join_endpoint = false
		app.draw.changed = false
		if !draw_transform_nodes(app,edit) { return false }
		if !app.draw.changed { return true }
		for slot in vs.contours.selected {
			e := &vs.curves[slot]
			o := &s.objects[e.parent_id]
			a := instr_arrow(o^)
			instr_arrow_from_curve(o^,&a,art_to_draw(vs,e))
			instr_pack_arrow(o,a)
		}
		s.changed = true
	case .Arrow_Point,.Arrow_Fade,.Arrow_Color,.Arrow_Width: return instr_arrow_edit(s,c)
	case .Checkmark,.Cross: return instr_add_symbol(app,c)
	case .Import_SVG: return instr_import_svg(app,c)
	case .Arrow, .Note:
		pt := Vec2_f64{f64(c.delta.x),f64(c.delta.y)}
		o := Instr_Object{pos=pt,kind=c.action == .Note ? .Note : .Arrow,page=instr_host(s,pt+Vec2_f64{48,12})}
		if len(c.text) > len(o.text) { return false }
		s.next_object += 1
		o.id = s.next_object
		copy(o.text[:],transmute([]u8)c.text)
		append(&s.objects,o)
		if o.kind == .Arrow && c.keep && !app.draw.parts_only {
			clear(&s.selected)
			s.selected[instr_object_id(o)] = true
		}
		s.changed = true
	case .Edit_Note:
		if int(c.id) >= len(s.objects) || s.objects[c.id].kind != .Note || len(c.text) == 0 || len(c.text) > 96 { return false }
		label: [96]u8
		copy(label[:],transmute([]u8)c.text)
		s.changed = label != s.objects[c.id].text
		s.objects[c.id].text = label
	case .Cancel_Print:
		return instr_cancel_print(app)
	case .Preflight:
		return instr_preflight(app) != .Unavailable
	case .Add_Page:
		return instr_blank_page(app,s.pages+1)
	case .Begin_Insert_Page:
		if s.pages == 0 { return instr_blank_page(app,1) }
		artwork_cancel(app)
		property_cancel(app)
		if app.draw.tool == .Nodes { _ = instr_art_command(app,{action=.Tool,tool=.Off}) }
		s.inserting_page,s.prefix = true,0
		app_set_status(app,"Click a gap to insert a page · Esc to cancel")
		return true
	case .Insert_Page:
		return instr_blank_page(app,c.id)
	case .Page_Format, .Layout_Lock, .Reflow:
		return instr_layout(app,c)
	case .Place:
		if s.assembly { app_set_status(app,"Select a saved view on Canvas first"); return false }
		if c.id != 0 { return instr_layout(app,c) }
		for &v,i in s.views {
			if s.selected[u64(s.views[i].id)] && v.page != 0 { v.page,s.changed = 0,true }
		}
	case .Paginate:
		slot := 0
		for &v in s.views {
			if v.page != 0 { continue }
			if slot%4 == 0 { instr_add_page(s) }
			instr_cell(s,s.objects[len(s.objects)-1],.Four,slot%4,&v)
			slot += 1
		}
		if slot > 0 { instr_canvas_fit(s) }
	case .Begin_Color, .Begin_Engraving, .Begin_Arrow_Color:
		action := c.action == .Begin_Engraving ? Instr_Action.Engraving : c.action == .Begin_Arrow_Color ? .Arrow_Color : .Color
		insp_begin_color(app,action,c.id,c.text)
	case .Begin_Note:
		s.editing_note,s.editing_color,s.material_open = true,false,false
		s.note_target = -1
		label := c.text
		if c.keep {
			if int(c.id) >= len(s.objects) || s.objects[c.id].kind != .Note { s.editing_note = false; return false }
			s.note_target = int(c.id)
			o := &s.objects[c.id]
			n := 0
			for n < len(o.text) && o.text[n] != 0 { n += 1 }
			label = string(o.text[:n])
		}
		ui_text_input_set(&s.note,label)
		s.note.mark = 0
	case .Hide, .Show, .Ghost, .Ghost_Unchanged, .Reset, .Color, .Material, .Reset_Appearance, .Isolate, .Show_All:
		previous := s.active-1
		if c.action == .Ghost_Unchanged {
			if instr_draft(s) { return true }
			for previous >= 0 && s.views[previous].unnumbered { previous -= 1 }
			if previous < 0 { return true }
		}
		if c.action == .Isolate && len(s.rope_ids) == 0 && app_selected_part_count(app) == 0 { return true }
		if !instr_draft(s) && (c.action == .Hide || c.action == .Show || c.action == .Show_All || c.action == .Isolate || c.action == .Reset) {
			hide := c.action == .Hide || c.action == .Isolate
			for &d,i in s.details {
				if d.kind != .Rope || d.view != s.views[s.active].id || rope_hidden(d) == hide { continue }
				if c.action != .Show_All && rope_selected(s,d) == (c.action == .Isolate) { continue }
				d.face ~= ROPE_HIDDEN
				s.changed = true
				if hide && i+1 == s.rope_edit { s.rope_nodes = false; rope_only(s,-1) }
			}
		}
		color,valid := instr_color(c.text)
		if c.action == .Color && !valid { return false }
		if c.action == .Material && c.id > u32(Instr_Material.Metal) { return false }
		draft := instr_draft(s)
		v := instr_work_view(app)
		for key,j in s.keys {
			if brep_body_is_flat_only(&snap.model,u32(j)) { continue }
			if c.action == .Isolate {
				if app.selected_parts[j] { continue }
			} else if c.action != .Show_All && c.action != .Ghost_Unchanged && !app.selected_parts[j] { continue }
			old,_ := instr_override(s,v.id,key)
			o := old
			#partial switch c.action {
			case .Hide, .Isolate: o.visibility = BODY_FLAG_HIDDEN
			case .Show_All: o.visibility = 0
			case .Show: o.visibility = 1
			case .Ghost, .Ghost_Unchanged:
				if c.action == .Ghost_Unchanged {
					if o.visibility == BODY_FLAG_HIDDEN || o.visibility == 1024 { continue }
					prev,_ := instr_override(s,s.views[previous].id,key)
					if prev.visibility == BODY_FLAG_HIDDEN || prev.move != o.move || prev.stretch != o.stretch ||
					   prev.rotation != o.rotation && prev.rotation != -o.rotation ||
					   prev.color != o.color || prev.material != o.material { continue }
				}
				o.visibility = 1024
			case .Reset: o.visibility = 0
			case .Color: o.color = color
			case .Material: o.material = Instr_Material(c.id)
			case .Reset_Appearance: o.color,o.material = 0,.Auto
			}
			if old == o { continue }
			instr_write_override(s,o)
			if !draft && (old.visibility == BODY_FLAG_HIDDEN) != (o.visibility == BODY_FLAG_HIDDEN) {
				s.usage.mapped = false
				if s.usage.valid { instr_update_use(s,j) }
			}
			s.changed = true
		}
	case .Begin:
		s.draft_before = instr_work_view(app).camera
		s.dragging = true
	case .Finish, .Cancel:
		if !s.dragging { return false }
		if c.action == .Cancel {
			app.design_orbiting,app.design_panning = false,false
			if instr_draft(s) { s.draft_camera = s.draft_before }
			else { s.preview_view,s.preview_camera = u64(s.views[s.active].id),s.draft_before }
		}
		s.dragging,s.touching = false,false
	case .Commit_Camera:
		if instr_draft(s) { return false }
		cam := instr_work_view(app).camera
		for &v,i in s.views {
			if instr_target(s,i) && v.camera != cam { v.camera,s.changed = cam,true }
		}
		s.preview_view = 0
		app_set_status(app,"Camera committed")
	case .Orbit, .Turntable, .Pan, .Zoom:
		return view_navigate(app,c.action,c.delta,true)
	case .Restore_Camera:
		if !instr_draft(s) { s.preview_view = 0; return true }
		s.draft_camera = camera_default()
		camera_fit_bbox(&s.draft_camera,snap.fit_bounds,app.ui.design_rect)
	case .Match, .Match_Framing, .Match_Camera, .Align_Face, .Reset_Roll, .Front, .Right, .Top, .Isometric, .Reverse, .Frame:
		draft := instr_draft(s)
		if draft && (c.action == .Match || c.action == .Match_Framing || c.action == .Match_Camera) {
			app_set_status(app,"Select saved views on Canvas to match cameras")
			return false
		}
		work := instr_work_view(app)
		ref := work.camera
		matching := c.action == .Match || c.action == .Match_Framing || c.action == .Match_Camera
		for i in 0 ..< (matching ? len(s.views) : 1) {
			v := &work
			if matching {
				if !instr_target(s,i) || i == s.active { continue }
				v = &s.views[i]
			}
			cam := &v.camera
			old := cam^
			#partial switch c.action {
			case .Match:
				cam^ = ref
				cam.target, cam.distance = old.target, old.distance
			case .Match_Framing: cam.target,cam.distance = ref.target,ref.distance
			case .Match_Camera: cam^ = ref
			case .Frame: instr_frame(app,snap,v)
			case:
				if !view_camera_preset(app,snap,cam,c.action) { return false }
			}
			if !draft && !matching {
				s.preview_view,s.preview_camera = u64(work.id),work.camera
			} else {
				if draft { s.draft_camera = cam^ }
				if matching && old != cam^ { s.changed = true }
			}
		}
	}
	return true
}

// Reuse the version store's length-prefixed binary pool. Each checkpoint owns
// array IDs and the draft camera, so unchanged spans are shared across versions and undo.
Instr_Record :: struct {
	magic, views, parts, overrides, next_id, pages, finalized, objects: u32,
	draft_camera: Orbit_Camera,
	active_id: u32,
	knots, map_styles: u32,
	map_percent: f32, // Previously unused zero bytes in Version_Meta.
}
#assert(8+size_of(Instr_Record) <= INLINE_BODY_FLAGS/8)

instr_verify :: proc(s: ^Instr_State) -> bool {
	if !rope_verify(s) { return false }
	valid_xy :: proc(p: Vec2_f64) -> bool {
		return math.abs(p.x) <= max(f64) && math.abs(p.y) <= max(f64)
	}
	objects := make(map[u32]bool,context.temp_allocator)
	pages: u32
	for &o in s.objects {
		if o.id == 0 || objects[o.id] || !(o.scale >= 0 && o.scale <= 1e6 && math.abs(o.angle) <= max(f64)) { return false }
		objects[o.id] = true
		if o.kind == .Arrow {
			a := instr_arrow(o)
			if a.head > .Square || !(a.width > 0 && a.width < 1e6) { return false }
			for p in a.points { if !valid_xy(p) { return false } }
		}
		if !valid_xy(o.pos) || o.page > s.pages { return false }
		if o.kind == .Page {
			pages += 1
			if o.page != pages || o.format > .Letter_Portrait || o.grid > .Six { return false }
		} else if o.kind == .SVG {
			if !instr_svg_valid(o) { return false }
		} else if o.kind > .Text { return false }
	}
	if pages != s.pages { return false }
	for style in s.map_styles { if !instr_map_valid(style) { return false } }
	if len(s.views) > 0 && (s.active < 0 || s.active >= len(s.views)) { return false }
	seen := make(map[u32]bool,context.temp_allocator)
	for &v in s.views {
		if v.square > 1 || !valid_xy(v.pos) || v.page > pages || v.id == 0 || v.id > s.next_id || v.step == 0 || v.step > s.next_id { return false }
		if seen[v.id] { return false }
		seen[v.id] = true
		if !(v.camera.distance > 0 && v.camera.distance <= max(f32)) { return false }
		for x in v.camera.target { if !(math.abs(x) <= max(f32)) { return false } }
	}
	for o in s.objects {
		if o.kind == .Callout {
			x := instr_callout(o)
			if !seen[x.parent] || !valid_xy(x.parent_center) || !fit_point_valid(x.anchor) { return false }
		}
		if o.kind == .Inset { return false }
	}
	for d in s.details {
		if d.color != 0 && d.color >> 24 != 1 { return false }
		if d.kind == .Engraving {
			if d.view != 0 || d.color == 0 { return false }
			continue
		}
		if !seen[d.view] || d.kind > .Fade { return false }
		if d.kind == .Rope && !(d.radius > 0 && d.radius <= 1e7) { return false }
		for pt in d.p { for x in pt { if !(math.abs(x) < 1e12) { return false } } }
	}
	for &o,i in s.overrides {
		if o.material > .Metal || (o.color != 0 && (o.color >> 24) != 1) { return false }
		if o.visibility != 0 && o.visibility != 1 && o.visibility != 1024 && o.visibility != BODY_FLAG_HIDDEN { return false }
		found := o.view == 0
		for x in o.move { if !(math.abs(x) <= max(f64)) { return false } }
		if !instr_valid_stretch(o) { return false }
		found = found || seen[o.view]
		if !found { return false }
		if k,ok := s.override_index[{o.key,u64(o.view)}]; !ok || k != i { return false }
	}
	return true
}

instr_has_data :: proc(s: ^Instr_State) -> bool {
	return s.page_style != {} || s.maps_disabled || s.map_percent != 100 || s.next_id != 0 || len(s.details) != 0 || len(s.objects) != 0 || len(s.overrides) != 0 || s.draft_camera.distance > 0
}

instr_capture :: proc(app: ^App_State, meta: ^Version_Meta,step := false) {
	s := &app.instr
	if !instr_has_data(s) { return }
	views := s.views[:]
	objects := s.objects[:]
	sp := &app.vector_space.str_pool
	prior: Instr_Record
	previous_overrides,previous_objects: u32
	if app.undo_cursor >= 0 {
		prev := &app.undo_stack[app.undo_cursor].meta
		if prev.external_masks != 0 { mem.copy(&prior,&prev.selected_bits[8],size_of(prior)) }
		if prior.magic & INSTR_DIRECTORY != 0 {
			if prior.pages==s.pages && prior.finalized&8!=0 { previous_objects = prior.objects }
			if roots := str_pool_get(sp,prior.overrides); len(roots) == 8 { mem.copy(&previous_overrides,raw_data(roots),4) }
		}
		if !step || prior.magic & INSTR_DIRECTORY == 0 || prior.next_id+1 != s.next_id ||
		   s.override_counts[s.next_id] > 0 { prior = {} }
	}
	rec := Instr_Record{
		map_percent = s.map_percent,
		map_styles = instr_pack_blocks(sp,s.map_styles[:],s.pages),
		knots = instr_pack_blocks(sp,s.knots[:],s.pages),
		magic = s.manual_maps ? 0x43534e49 : 0x44534e49, next_id = s.next_id, pages = s.pages, finalized = (s.assembly ? 2 : 0) | (s.maps_disabled ? 4 : 0),
		draft_camera = s.draft_camera,
		parts = instr_pack_blocks(sp,s.details[:],s.pages),
		objects = instr_pack_blocks(sp,objects,s.pages,previous_objects,s.object_edits),
		views = instr_pack_blocks(sp,views,s.pages),
		overrides = instr_pack_owners(sp,s,prior.overrides,previous_overrides),
	}
	if len(s.map_styles) > 0 { rec.magic = s.manual_maps ? 0x45534e49 : 0x46534e49 }
	// Bits 0 and 3 gate step styles and artwork. The upper bits reference the manual style.
	rec.finalized |= 9
	if s.page_style != {} {
		id := art_intern(sp,s.page_style)
		assert(id < 1<<28)
		rec.finalized |= id<<4
	}
	rec.magic |= INSTR_BLOCKS | INSTR_DIRECTORY
	if len(views) > 0 { rec.active_id = views[s.active].id }
	mem.copy(&meta.selected_bits[8],&rec,size_of(rec))
}

instr_read_array :: proc(sp: ^String_Pool, id: u32, dst: ^[dynamic]$T) -> bool {
	bytes := str_pool_get(sp,id)
	if len(bytes)%size_of(T) != 0 || (id != 0 && len(bytes) == 0) { return false }
	resize(dst,len(bytes)/size_of(T))
	if len(bytes) > 0 { mem.copy(raw_data(dst^),raw_data(bytes),len(bytes)) }
	return true
}

instr_restore :: proc(app: ^App_State, meta: ^Version_Meta,undo_target := -1) {
	property_cancel(app)
	app.renderer.atlas.inputs_valid = false
	s := &app.instr
	editing := s.rope_nodes
	brush := s.highlight_mode
	focus := rope_focus_id(s)
	selected_ropes := make([dynamic]u64,context.temp_allocator)
	if app.restoring_undo { for id in s.rope_ids { append(&selected_ropes,id) } }
	// Keep navigation independent of the document snapshots used for undo.
	keep_camera := app.restoring_undo && app.studio == .Instructions
	previous: Instr_View
	previous_id: u64
	if keep_camera {
		previous = instr_work_view(app)
		previous_id = u64(previous.id)
	}
	defer if keep_camera {
		if previous.id == 0 && instr_draft(s) { s.draft_camera = previous.camera }
		else if !instr_draft(s) && previous_id == u64(s.views[s.active].id) {
			s.preview_view,s.preview_camera = previous_id,previous.camera
			s.highlight_mode = brush
		}
	}
	segments := make([dynamic]int,context.temp_allocator)
	controls := make([dynamic]int,context.temp_allocator)
	was_assembly,old_count := s.assembly,len(s.views)
	active: u32
	ids := make(map[u64]bool,context.temp_allocator)
	if app.restoring_undo {
		if editing && instr_has_rope(s) {
			for id in s.controls { append(&controls,id) }
			for id in s.segments { append(&segments,id) }
		}
		if len(s.views) > 0 { active = s.views[s.active].id }
		for id in s.selected { ids[id] = true }
	}
	keep_overrides,keep_owners := false,false
	if app.restoring_undo && app.undo_cursor >= 0 && meta.external_masks != 0 {
		old := &app.undo_stack[app.undo_cursor]
		if old.curr_blob_id == app.curr_blob_id && old.meta.external_masks != 0 {
			a,b: Instr_Record
			mem.copy(&a,&old.meta.selected_bits[8],size_of(a))
			mem.copy(&b,&meta.selected_bits[8],size_of(b))
			if a.magic & b.magic & INSTR_DIRECTORY != 0 {
				if undo_target>=0 && abs(undo_target-app.undo_cursor)==1 && app.undo_stack[max(undo_target,app.undo_cursor)].art_patch &&
				   instr_restore_art(s,&app.vector_space.str_pool,a,b) { return }
				x := str_pool_get(&app.vector_space.str_pool,a.overrides)
				y := str_pool_get(&app.vector_space.str_pool,b.overrides)
				if len(x) == 8 && len(y) == 8 {
					before,after: u32
					mem.copy(&before,raw_data(x),4)
					mem.copy(&after,raw_data(y),4)
					keep_overrides = instr_patch_overrides(s,&app.vector_space.str_pool,before,after)
					keep_owners = x[4:] == y[4:]
					if !keep_owners && undo_target >= 0 && abs(undo_target-app.undo_cursor) == 1 {
						link := app.undo_stack[max(undo_target,app.undo_cursor)].step_link
						if link.child != 0 {
							if undo_target < app.undo_cursor { delete_key(&s.owners,link.child) }
							else { s.owners[link.child] = link.parent }
							keep_owners = true
						}
					}
				}
			}
		}
	}
	step_scope,manual := s.step_scope,s.manual_scope
	generation := s.generation
	// Adjacent instruction snapshots record exactly which effective poses
	// changed. Camera and frame shape are checked on lookup.
	keep_bounds := false
	if app.restoring_undo && undo_target >= 0 && app.undo_cursor >= 0 && abs(undo_target-app.undo_cursor)==1 {
		change := &app.undo_stack[max(undo_target,app.undo_cursor)]
		keep_bounds = change.workspace_unchanged
		if keep_bounds {
			for id in change.changed_bounds { delete_key(&s.part_bounds,id) }
		}
	}
	instr_clear(s,keep_overrides,keep_overrides && keep_owners,keep_bounds)
	if app.restoring_undo { s.generation,s.step_scope,s.manual_scope = generation,step_scope,manual }
	defer if app.restoring_undo && generation != 0 { instr_plate_inks(s) }

	// A previous project's canvas pan can leave the restored selection offscreen.
	if !app.restoring_undo {
		instr_reset_board(s)
		s.selection_generation = 0
		s.copy_visibility = false
	}
	if meta.external_masks == 0 { return }
	rec: Instr_Record
	mem.copy(&rec,&meta.selected_bits[8],size_of(rec))
	directory := rec.magic & INSTR_DIRECTORY != 0
	rec.magic &~= INSTR_DIRECTORY
	blocked := rec.magic & INSTR_BLOCKS != 0
	rec.magic &~= INSTR_BLOCKS
	if rec.magic != 0x31534e49 && rec.magic != 0x32534e49 && rec.magic != 0x33534e49 && rec.magic != 0x34534e49 && rec.magic != 0x35534e49 && rec.magic != 0x36534e49 && rec.magic != 0x37534e49 && rec.magic != 0x38534e49 && rec.magic != 0x39534e49 && rec.magic != 0x41534e49 && rec.magic != 0x42534e49 && rec.magic != 0x43534e49 && rec.magic != 0x44534e49 && rec.magic != 0x45534e49 && rec.magic != 0x46534e49 { return }
	s.manual_maps = rec.magic < 0x39534e49 || rec.magic == 0x41534e49 || rec.magic == 0x43534e49 || rec.magic == 0x45534e49
	sp := &app.vector_space.str_pool
	if rec.magic < 0x33534e49 {
		old := make([dynamic]Instr_View_V2,context.temp_allocator)
		if !instr_read_array(sp,rec.views,&old) { return }
		for v in old { append(&s.views,Instr_View{camera=v.camera,id=v.id,step=v.step,page=v.page,pos=v.pos}) }
	} else if rec.magic < 0x36534e49 {
		old := make([dynamic]Instr_View_V5,context.temp_allocator)
		if !instr_read_array(sp,rec.views,&old) { return }
		for v in old {
			cam := v.camera
			if v.roll != 0 { camera_free_orbit(&cam,0,0,f32(v.roll)) }
			append(&s.views,Instr_View{camera=cam,id=v.id,step=v.step,page=v.page,pos=v.pos,scale=v.scale})
		}
	} else if !instr_read_records(sp,rec.views,&s.views,directory,rec.pages) { return }
	if rec.finalized & 9 != 9 {
		for &v in s.views {
			roll: f64
			mem.copy(&roll,&v.frame_style,size_of(roll))
			v.frame_style,v.shape,v.shadow,v.unnumbered,v._pad = 0,.Rectangle,false,false,0
			if roll != 0 { camera_free_orbit(&v.camera,0,0,f32(roll)) }
		}
	} else {
		for v in s.views { if !step_style_valid(sp,v) { instr_clear(s); return } }
	}
	if rec.magic == 0x31534e49 {
		legacy := make([dynamic]Instr_Override_V1,context.temp_allocator)
		if !instr_read_array(sp,rec.overrides,&legacy) { return }
		for o in legacy {
			append(&s.overrides,Instr_Override{key=o.key,view=o.view,visibility=o.visibility == 0 ? 1 : o.visibility})
		}
	} else if rec.magic == 0x32534e49 {
		old := make([dynamic]Instr_Override_V2,context.temp_allocator)
		if !instr_read_array(sp,rec.overrides,&old) { instr_clear(s); return }
		for o in old { append(&s.overrides,Instr_Override{key=o.key,view=o.view,visibility=o.visibility,color=o.color,material=o.material}) }
	} else if rec.magic < 0x37534e49 {
		old := make([dynamic]Instr_Override_V6,context.temp_allocator)
		if !instr_read_array(sp,rec.overrides,&old) { instr_clear(s); return }
		for o in old {
			append(&s.overrides,Instr_Override{move=o.move,rotation=o.rotation,key=o.key,view=o.view,visibility=o.visibility,color=o.color,material=o.material})
		}
	} else if directory {
		if !(keep_overrides && keep_owners) && !instr_read_owners(sp,rec.overrides,s,keep=keep_overrides) { instr_clear(s); return }
	} else if blocked {
		if !instr_override_blocks(sp,rec.overrides,&s.overrides,nil) { instr_clear(s); return }
	} else if !instr_read_array(sp,rec.overrides,&s.overrides) { instr_clear(s); return }
	if rec.magic >= 0x34534e49 {
		if !instr_read_records(sp,rec.objects,&s.objects,directory,rec.pages) { instr_clear(s); return }
	} else if rec.magic == 0x33534e49 {
		old := make([dynamic]Instr_Object_V3,context.temp_allocator)
		if !instr_read_array(sp,rec.objects,&old) { instr_clear(s); return }
		for o in old { append(&s.objects,Instr_Object{pos=o.pos,kind=o.kind,page=o.page,text=o.text,scale=o.scale,angle=o.angle}) }
	} else {
		old := make([dynamic]Instr_Object_V2,context.temp_allocator)
		if !instr_read_array(sp,rec.objects,&old) { instr_clear(s); return }
		for o in old { append(&s.objects,Instr_Object{pos=o.pos,kind=o.kind,page=o.page,text=o.text}) }
	}
	if !keep_overrides {
		reserve(&s.override_index,len(s.overrides))
		for o,i in s.overrides {
			s.override_index[{o.key,u64(o.view)}] = i
			s.override_counts[o.view] += 1
		}
	}
	s.next_id,s.pages = rec.next_id,rec.pages
	if rec.finalized & 8 != 0 && rec.finalized>>4 != 0 {
		if !art_read(sp,rec.finalized>>4,&s.page_style) || !page_style_valid(s,s.page_style) { instr_clear(s); return }
	}
	if rec.magic >= 0x35534e49 && rec.draft_camera.distance > 0 { s.draft_camera = rec.draft_camera }
	else if len(s.views) > 0 { s.draft_camera = s.views[0].camera }
	for &o,i in s.objects {
		if o.kind == .Inset {
			if rec.finalized & 9 == 9 { instr_clear(s); return }
			x := instr_inset(o)
			x.step,x.wide,x.radius = false,false,0
			instr_pack_inset(&o,x)
		}
		if rec.finalized & 8 == 0 {
			if o.kind == .Note { o.note_style = 0 }
			if o.kind == .SVG { g := instr_svg(o); g.tint = 0; mem.copy(&o.text[0],&g,size_of(g)) }
			if o.kind == .Inset { x := instr_inset(o); x._reserved = 0; instr_pack_inset(&o,x) }
			if o.kind > .Callout { instr_clear(s); return }
		}
		if !art_valid(sp,o) { instr_clear(s); return }
		if o.kind == .Callout && !instr_callout_valid(sp,instr_callout(o)) { instr_clear(s); return }
		if o.kind == .SVG && !instr_svg_blob_valid(sp,o) { instr_clear(s); return }
		if rec.magic < 0x38534e49 {
			o.id = u32(i+1)
			if o.kind == .Arrow { o.text = {} }
		}
		if o.kind==.Arrow && i>0 && rec.magic>=0x38534e49 {
			symbol_restore_pointer(sp,&s.objects[i-1],&o)
		}
		s.next_object = max(s.next_object,o.id)
		if ids[instr_object_id(o)] { s.selected[instr_object_id(o)] = true }
	}
	if rec.magic >= 0x45534e49 {
		if !instr_read_records(sp,rec.map_styles,&s.map_styles,directory,rec.pages) { instr_clear(s); return }
		for style,i in s.map_styles {
			if !instr_map_valid(style) || style.key in s.usage.styles { instr_clear(s); return }
			s.usage.styles[style.key] = i
		}
	}
	for id in ids { if instr_is_map(id) { s.selected[id] = true } }
	if rec.magic >= 0x38534e49 && !instr_read_records(sp,rec.parts,&s.details,directory,rec.pages) { instr_clear(s); return }
	if rec.magic < 0x43534e49 { for &d in s.details { d.color = 0 } }
	if rec.magic >= 0x41534e49 {
		if !instr_read_records(sp,rec.knots,&s.knots,directory,rec.pages) || undo_target < 0 && !rope_verify(s) { instr_clear(s); return }
	} else {
		for &d in s.details { if d.kind == .Rope { rope_import(s,&d) } }
	}
	order: map[u32]int
	if undo_target >= 0 && directory {
		// In-memory snapshots already have logical rope IDs. Keep the
		// allocator high water marks even when the last object was deleted.
		entry := &app.undo_stack[undo_target]
		s.next_object,s.next_rope = entry.next_object,entry.next_rope
		if entry.has_suffixes { order = instr_import_labels(s) }
	} else {
		if !rope_migrate_ids(s) { instr_clear(s); return }
		order = instr_import_labels(s)
	}
	if rec.magic < 0x36534e49 {
		legacy := make([dynamic]Instr_Part,context.temp_allocator)
		if !instr_read_array(sp,rec.parts,&legacy) { instr_clear(s); return }
		for v in s.views {
			for part in legacy {
				o,k := instr_override(s,v.id,part.key)
				if order[part.step] > order[v.step] { o.visibility = BODY_FLAG_HIDDEN }
				if part.step == v.step { o.move += part.offset }
				if k >= 0 { s.overrides[k] = o }
				else if !instr_empty_override(o) { instr_append_override(s,o) }
			}
		}
	}
	if rec.finalized & 9 != 9 && !step_import_insets(s,sp) { instr_clear(s); return }
	s.maps_disabled = rec.finalized & 4 != 0
	instr_flow_pages(s)
	if rec.map_percent >= 10 && rec.map_percent <= 500 { s.map_percent = rec.map_percent }
	if len(s.views) == 0 { s.assembly = rec.finalized & 2 != 0; return }
	found := false
	for v,i in s.views {
		if ids[u64(v.id)] { s.selected[u64(v.id)] = true }
		if v.id == active { s.active,s.anchor,found = i,i,true }
	}
	if !found {
		for v,i in s.views { if v.id == rec.active_id { s.active,s.anchor = i,i; break } }
		if len(s.selected) == 0 { instr_select(s,s.active,false,false) }
	}
	s.assembly = rec.finalized & 2 != 0
	// Camera undo must keep the user on the illustration they just edited.
	if found {
		if old_count == len(s.views) { s.assembly = was_assembly }
		for id in selected_ropes { s.rope_ids[id] = true }
		rope_rebind(s,focus)
		if instr_has_rope(s) {
			d := s.details[s.rope_edit-1]
			s.rope_nodes = editing && !rope_hidden(d)
			for id in segments {
				if s.rope_nodes && id < rope_spans(rope_path(s,d),rope_closed(d)) { s.segments[id] = true }
			}
			for id in controls {
				if s.rope_nodes && id < 3*len(rope_path(s,d)) { s.controls[id] = true }
			}
		} else { s.rope_edit = 0 }
	}
}

instr_center :: proc(s: ^Instr_State, size: Vec2) -> Vec3 {
	c := &s.board
	pt := Vec2(canvas_world({c.rect.x0,c.rect.y0},c.pan,c.zoom,rect_center(c.rect)))-size*0.5
	return {pt.x,pt.y,0}
}

instr_ink_field :: proc(app: ^App_State,panel: u32) {
	s := &app.instr
	snap := app_get_snapshot(app)
	if snap == nil { return }
	instr_prepare(app,snap)
	value: u32
	for p,i in s.plates {
		if !app.selected_parts[i] { continue }
		color := transmute(u32)p.axis.w
		if color == 0 { color = 0x01865431 }
		if value != 0 && value != color { value = 0; break }
		value = color
	}
	insp_color_picker(app,panel,"Engraving",.Engraving,value,value == 0)
}

instr_panel :: proc(app: ^App_State, panel: u32) {
	ui, s := &app.ui, &app.instr
	if s.property.stamp!=0 && s.property.stamp!=property_stamp(app) { property_cancel(app) }
	if s.editing_note {
		ui_section_header(ui,"note_prop","NOTE","",.Tag)
		_ = ui_text_input_box(ui,"instr_note",&s.note,"","Type text, Tab to confirm","",true,ui_em(ui,1.9,1))
		return
	}
	if s.highlight_mode!=.Off && !instr_draft(s) {
		paint := s.highlight_mode==.Paint
		ui_section_header(ui,"highlight_prop",paint ? "PAINT HIGHLIGHTS" : "HIGHLIGHT FACES","")
		color := s.highlight_color==0 ? u32(0xff570a) : s.highlight_color
		insp_color_picker(app,panel,"Highlight color",.Highlight_Color,color,false)
		_ = ui_label(ui,paint ? "Click to paint or add" : "Click to add or remove",true)
		_ = ui_label(ui,"Ctrl+click removes · Esc finishes",true)
		return
	}
	if s.manual_scope || !s.step_scope && property_panel(app,panel) {
		if s.manual_scope { property_manual_panel(app,panel) }
		return
	}
	property_step_panel(app,panel)
}

instr_canvas_active :: proc(app: ^App_State, node: ^Panel_Node, mouse: Vec2) -> bool {
	if rope_editing(app) { return false }
	if app.draw.tool == .Nodes || rect_contains(app.instr.board.rect,mouse) { return true }
	if app.ui.has_design_rect && rect_contains(app.ui.design_rect,mouse) { return false }
	return node != nil && node.tab_count > 0 && node.tabs[node.selected_tab].kind == .Instructions_Canvas
}

instr_key :: proc(app: ^App_State, ev: UI_Key_Event, node: ^Panel_Node, mouse: Vec2) -> bool {
	s := &app.instr
	canvas := instr_canvas_active(app,node,mouse)
	if ev.vk == VK_ESCAPE {
		if s.prefix != 0 { s.prefix = 0; return true }
		if !canvas && s.leader != 0 { s.leader = 0; return true }

		if !s.dragging && instr_has_rope(s) && !canvas {
			if s.rope_nodes {
				rope_only(s,-1)
				app.draw.mode = 1
				app.design_lmb_down,app.ui.box_select.active = false,false
			} else { app_clear_part_selection(app) }
			return true
		}
		s.material_open = false
		app.vec_lmb_down = false
		app.ui.box_select = {}
		s.prefix = 0
		if s.dragging { app_push_command(app,Cmd_Instr{action=.Cancel}) }
		else if canvas { app_push_command(app,Cmd_Instr{action=.Clear_Selection}) }
		return true
	}
	cmd: Cmd_Instr
	if !canvas && instr_has_rope(s) && s.rope_nodes && !ev.shift {
		if s.prefix == 'H' {
			s.prefix = 0
			switch ev.vk {
			case 'F': cmd.id = 0
			case 'A': cmd.id = 1
			case 'L': cmd.id = 2
			case 'V': cmd.id = 3
			case: return true
			}
			cmd.action = .Handle_Type
			return app_execute_command(app,cmd)
		}
		if s.prefix == 0 && !ev.repeated {
			if ev.alt && ev.vk == 'C' { return app_execute_command(app,Cmd_Instr{action=.Toggle_Closed}) }
			if ev.ctrl && ev.vk == 'X' { return app_execute_command(app,Cmd_Instr{action=.Dissolve,keep=true}) }
			if !ev.alt && !ev.ctrl {
				switch ev.vk {
				case 'E': return app_execute_command(app,Cmd_Instr{action=.Extrude,keep=true,delta={mouse.x,mouse.y,0}})
				case 'V':
					s.prefix = 'H'
					app_set_status(app,"Handles · A Auto · L Aligned · F Free · V Vector")
					return true
				case 'F': return app_execute_command(app,Cmd_Instr{action=.Toggle_Closed,keep=true})
				case 'X',VK_DELETE,VK_BACK: return app_execute_command(app,Cmd_Instr{action=.Delete_Knots})
				}
			}
		}
	}
	if ev.shift && !ev.ctrl && ev.vk == 'E' && s.prefix == 0 {
		if !ev.repeated { app_push_command(app,Cmd_Instr{action=ev.alt ? .Insert_After : .New_Step}) }
		return true
	}
	if ev.alt {
		if !ev.ctrl && !ev.repeated {
			switch ev.vk {
			case 'A': app_push_command(app,Cmd_Instr{action=.Deselect})
			case 'G': app_push_command(app,Cmd_Instr{action=.Reset_Position})
			case 'R': app_push_command(app,Cmd_Instr{action=.Reset_Rotation})
			case 'S': app_push_command(app,Cmd_Instr{action=.Reset_Scale})
			}
		}
		return true
	}
	if !ev.ctrl && !ev.shift && s.prefix == 0 && ev.vk == 'D' {
		s.prefix = 'D'
		app_set_status(app,"Copy · S Selected · B Before · F After · V Visibility %s",s.copy_visibility ? "On" : "Off")
		return true
	}
	if ev.shift && !ev.ctrl && ev.vk == 'D' && s.prefix == 0 {
		if !ev.repeated {
			app_push_command(app,Cmd_Instr{action=.Duplicate_Objects,canvas=canvas,keep=true,delta={mouse.x,mouse.y,0}})
			_ = app_drain_commands(app)
		}
		return true
	}
	if s.prefix != 0 {
		prefix := s.prefix
		s.prefix = 0
		if prefix == 'D' {
			switch ev.vk {
			case 'S': cmd.action = .Copy_Selected
			case 'B': cmd.action = .Copy_Backward
			case 'F': cmd.action = .Copy_Forward
			case 'V': cmd.action = .Toggle_Copy_Visibility
			case: return true
			}
		} else if prefix == 'G' {
			switch ev.vk {
			case 'E': cmd.action,cmd.canvas = .Same_Type,canvas
			case 'C': cmd.action = .Same_Component
			case 'T': cmd.action = .Same_Thickness
			case 'S': cmd.action = .Same_Sheet
			case 'V': cmd.action = .Invert
			case 'A': cmd.action = .Visible
			case: return true
			}
		} else if prefix == 'V' {
			switch ev.vk {
			case 'E': cmd.action = .Isolate
			case 'A': cmd.action = .Show_All
			case 'D': cmd.action = .Hide
			case 'S': cmd.action = .Show
			case 'G': cmd.action = .Ghost
			case 'F': cmd.action = .Ghost_Unchanged
			case 'R': cmd.action = .Reset
			case: return true
			}
		} else {
			switch ev.vk {
			case 'C': cmd.action = .Commit_Camera
			case 'S': cmd.action = .Match_Framing
			case 'D': cmd.action = .Match_Camera
			case:
				action,ok := view_camera_key(ev.vk)
				if !ok { return true }
				cmd.action = action
			}
		}
	} else if ev.ctrl {
		if ev.vk != 'A' { return false }
		cmd.action = ev.shift ? .Invert : canvas ? .All : .Visible
	} else {
		switch ev.vk {
		case VK_TAB:
			if canvas || !instr_has_rope(s) { return false }
			cmd.action = .Toggle_Rope_Edit
		case VK_DELETE,VK_BACK,'X':
			if !canvas {
				if s.rope_edit == 0 || s.rope_nodes { return true }
				cmd.action = .Remove_Rope
			} else { cmd.action = s.leader > 0 ? .Remove_Leader : .Delete }
		case 'V','C':
			s.prefix = ev.vk
			return true
		case 'G','R','A','S':
			if ev.shift && ev.vk == 'G' { s.prefix = 'G'; return true }
			mode := ev.vk == 'G' ? Instr_Mode.Move : ev.vk == 'R' ? Instr_Mode.Rotate : ev.vk == 'A' ? Instr_Mode.Align : ev.shift ? Instr_Mode.Spacing : Instr_Mode.Scale
			cmd = {action=.Start_Edit,mode=mode,canvas=canvas,delta={mouse.x,mouse.y,0},keep=true}
			if ev.shift && ev.vk == 'R' && !canvas { cmd = {action=.Reset_Pose} }
		case '1','2':
			if len(s.views) == 0 { return true }
			index := clamp(s.active+(ev.vk == '1' ? -1 : 1),0,len(s.views)-1)
			if ev.shift { cmd = {action=.Select,id=s.views[index].id,span=true} }
			else { cmd = {action=.Cycle,delta={ev.vk == '1' ? -1 : 1,0,0}} }
		case '3':
			if !canvas || len(s.views) == 0 { return false }
			cmd.action = .Select_Only
		case 'Q':
			if !canvas || !ev.shift { return true }
			cmd.action = .Paginate
		case 'E':
			if canvas && s.pages > 0 { cmd = {action=.Place,id=s.pages} }
			else { return false }
		case 'F':
			if ev.shift { cmd.action = canvas ? .Fit : .Frame }
			else { return false }
		case: return false
		}
	}
	// A fast G F can arrive in one message batch. Install the transform before
	// processing the next key, keeping any earlier queued selection in order.
	app_push_command(app,cmd)
	if cmd.action == .Start_Edit { _ = app_drain_commands(app) }
	return true
}

Instr_Mode :: enum { None, Move, Rotate, Align, Spacing, Scale, Reset }

Instr_Edit :: struct {
	leader_drag: bool,
	leader_delta: Vec2_f64,
	instances: [dynamic]Instr_Instance,
	copies: []int, // Source indices in details (3D) or objects (canvas).
	step_copies: []int, // Source view indices in reading order.
	was_editing_rope: bool,
	reference: u32,
	pick: enum { None, Axis, Locked, Origin, Destination },
	feature: Instr_Feature,
	pick_mouse,request_mouse: Vec2,
	pick_requested: bool,
	markers: [32]Vec2,
	marker_count: int,
	rope, dragging_handle: bool,
	align: Vec_Align_State,
	snap_origin,snap_target: Vec3_f64,
	source,path: [dynamic]Rope_Knot,
	touched: [dynamic]int,
	dissolving: bool,
	extruding,first,sag,drawing: bool,
	phase: int,
	cursor: Vec3_f64,
	rim: Rope_Snap,
	span: int,
	param: f64,
	local, plane, trackball, picking_normal, face_lock: bool,
	face: u32,
	guide_axes: [3]Vec3_f64,
	pivot, guide: Vec3_f64,
	individual, awaiting_joint: bool,
	preview_mm: f32,
	preview_bounds: Step_Bounds,
	distance: f64,
	direction: Vec3_f64,
	joint: int,
	mode: Instr_Mode,
	canvas, valid, modified, hold, confirm: bool,
	offset: Vec2_f64,
	pop,insert,turning,map_selected: bool,
	turn_base: f64,
	before: u32,
	axis: u32,
	start: Vec2,
	timer: Timer,
	input: UI_Text_Input,
	placement: Instr_Placement,
	overrides: map[[2]u64]Instr_Override,
	bodies: [dynamic]int,
	allocator: mem.Allocator,
}

instr_size :: proc(v: Instr_View) -> Vec2 {
	return Vec2{180,v.square != 0 ? 180 : 84} * f32(v.scale == 0 ? 1 : v.scale)
}

instr_half :: proc(v: Instr_View) -> Vec2_f64 {
	return Vec2_f64{90,v.square != 0 ? 90 : 42} * (v.scale == 0 ? 1 : v.scale)
}

instr_empty_override :: proc(o: Instr_Override) -> bool {
	return o == Instr_Override{key=o.key,view=o.view}
}

instr_stretch :: proc(o: Instr_Override, v: Vec3_f64) -> Vec3_f64 {
	return v+o.stretch[0]*v.x+o.stretch[1]*v.y+o.stretch[2]*v.z
}

instr_valid_stretch :: proc(o: Instr_Override) -> bool {
	if o.stretch == {} { return true }
	x := instr_stretch(o,{1,0,0})
	y := instr_stretch(o,{0,1,0})
	z := instr_stretch(o,{0,0,1})
	det := dot64(x,cross64(y,z))
	return det > 1e-15 && max(length64(x),length64(y),length64(z)) <= 1e5 &&
	       max(length64(cross64(y,z)),length64(cross64(z,x)),length64(cross64(x,y))) <= det*1e5
}

// Occurrences have baked positions. Recover the corresponding front face's frame.
instr_local_axes :: proc(snap: ^Render_Snapshot, idx: int,display_fallback := false) -> [3]Vec3_f64 {
	m := &snap.model
	body := m.bodies[idx]
	if int(body.component_idx) < len(snap.comp_analysis) {
		fid := snap.comp_analysis[body.component_idx].default_front_face
		if int(fid) < len(m.faces) && int(m.faces[fid].body_id) < len(m.bodies) {
			owner := m.bodies[m.faces[fid].body_id]
			if (!display_fallback || owner.component_idx == body.component_idx) && owner.face_count == body.face_count && fid >= owner.face_start && fid-owner.face_start < body.face_count {
				f := m.faces[body.face_start+(fid-owner.face_start)]
				if basis,ok := planar_basis_from_face(f); ok && f.surface_type == 0 { return {basis.u,basis.v,basis.n} }
			}
		}
	}
	// A folded display can have different topology from its flat pattern.
	if display_fallback {
		for f in m.faces[body.face_start:][:body.face_count] {
			if f.surface_type != 0 { continue }
			if basis,ok := planar_basis_from_face(f); ok { return {basis.u,basis.v,basis.n} }
		}
	}
	return {{1,0,0},{0,1,0},{0,0,1}}
}

instr_rotate :: proc(o: Instr_Override, v: Vec3_f64) -> Vec3_f64 {
	return o.rotation == 0 ? v : linalg.quaternion_mul_vector3(o.rotation,v)
}

instr_normal :: proc(o: Instr_Override, v: Vec3_f64) -> Vec3_f64 {
	x := instr_stretch(o,{1,0,0})
	y := instr_stretch(o,{0,1,0})
	z := instr_stretch(o,{0,0,1})
	n,_ := normalize64(cross64(y,z)*v.x+cross64(z,x)*v.y+cross64(x,y)*v.z)
	return instr_rotate(o,n)
}

instr_scale_vector :: proc(v,dir: Vec3_f64, factor: f64, axis: u32, plane: bool) -> Vec3_f64 {
	if axis == 0 { return v*factor }
	part := dir*dot64(v,dir)
	return v+(plane ? v-part : part)*(factor-1)
}

instr_pose_bounds :: proc(b: BBox_f64, o: Instr_Override) -> BBox_f64 {
	center := (b.max+b.min)*0.5+o.move
	half := (b.max-b.min)*0.5
	if o.rotation != 0 || o.stretch != {} {
		ext: Vec3_f64
		for i in 0 ..< 3 {
			axis: Vec3_f64
			axis[i] = half[i]
			d := instr_rotate(o,instr_stretch(o,axis))
			for k in 0 ..< 3 { ext[k] += math.abs(d[k]) }
		}
		half = ext
	}
	return {center-half,center+half}
}

instr_object_half :: proc(o: Instr_Object) -> Vec2_f64 {
	if o.kind >= .Frame { return art_payload(o).size*0.5*art_scale(o) }
	if o.kind == .Callout { return Vec2_f64{7,3.5}*(o.scale == 0 ? 1 : o.scale) }
	if o.kind == .SVG { return instr_svg(o).size*0.5*(o.scale == 0 ? 1 : o.scale) }
	if o.kind == .Page { return instr_paper(o.format)*0.5 }
	if o.kind == .Inset { return Vec2_f64{30,instr_inset(o).wide ? 14 : 30}*(o.scale == 0 ? 1 : o.scale) }
	if o.kind == .Check || o.kind == .Cross { return Vec2_f64{6,6}*(o.scale == 0 ? 1 : o.scale) }
	return Vec2_f64{48,12}*(o.scale == 0 ? 1 : o.scale)
}

instr_edit_restore :: proc(s: ^Instr_State) {
	if s.edit.rope {
		e := &s.edit
		if len(e.copies) > 0 { rope_copy_move(s,{}); return }
		if e.dissolving { return }
		src := e.extruding ? e.source[:] : rope_path(s,s.details[s.rope_edit-1])
		if len(e.touched) == 0 { copy(e.path[:],src) }
		else { for i in e.touched { e.path[i] = src[i] } }
		return
	}
	if s.edit.canvas {
		s.edit.offset,s.edit.pop,s.edit.insert = {},false,false
		s.edit.placement.delta,s.edit.placement.align = {},.None
		return
	}
	if s.edit.bodies != nil {
		clear(&s.edit.overrides)
		s.edit.preview_bounds.id = 0
	}
}

instr_edit_end :: proc(s: ^Instr_State, commit: bool) {
	e := &s.edit
	if e.mode == .None { return }
	if !commit && e.was_editing_rope { s.rope_nodes = true }
	if len(e.copies) > 0 { delete(e.copies,e.allocator) }
	if len(e.step_copies) > 0 { delete(e.step_copies,e.allocator) }
	if !commit && e.canvas { instr_edit_restore(s) }
	if e.rope || e.drawing { delete(e.path); delete(e.source); delete(e.touched) }
	if e.bodies != nil {
		if commit {
			for _,o in e.overrides { instr_write_override(s,o) }
			// The last preview already projected exactly these poses.
			if b := e.preview_bounds; b.id != 0 { s.part_bounds[b.id] = b }
		}
		delete(e.overrides)
		delete(e.bodies)
		delete(e.instances)
	}
	e^ = {}
}

instr_edit_begin :: proc(app: ^App_State, c: Cmd_Instr) -> bool {
	app.instr.highlight_mode = .Off
	s := &app.instr
	if c.mode == .None || c.mode == .Reset { return false }
	count := 0
	map_selected := false
	if c.canvas {
		count = len(s.selected)
		for id in s.selected {
			if instr_is_map(id) { map_selected = true; break }
		}
		if map_selected && c.mode != .Move { app_set_status(app,"Use the Inspector to size sheet maps"); return false }
		if instr_selected_pages(s) != nil { app_set_status(app,"Pages are positioned automatically"); return false }
	} else if instr_has_rope(s) {
		if rope_hidden(s.details[s.rope_edit-1]) { return false }
		if s.rope_nodes && len(s.controls) == 0 && !c.span { app_set_status(app,"Select spline controls or press Tab for the whole rope"); return false }
		count = s.rope_nodes && !c.span ? len(s.controls) : 1
		if c.mode == .Align && count < 2 { app_set_status(app,"Select two or more points to align"); return false }
	} else { count = app_selected_part_count(app) }
	if count == 0 || (count == 1 && (c.mode == .Align || (!c.canvas && c.mode == .Spacing))) {
		app_set_status(app,"Select %s to %v",c.canvas ? "illustrations" : "parts",c.mode)
		return false
	}
	e := &s.edit
	e^ = {mode=c.mode,axis=c.axis,canvas=c.canvas,start={c.delta.x,c.delta.y},timer=timer_start(),hold=c.keep,
	      allocator=app.allocator,valid=true}
	if !c.canvas && instr_has_rope(s) {
		e.rope = true
		e.path = make([dynamic]Rope_Knot,app.allocator)
		e.source = make([dynamic]Rope_Knot,app.allocator)
		append(&e.path,..rope_path(s,s.details[s.rope_edit-1]))
		e.touched = make([dynamic]int,app.allocator)
		rope_touch(e,s)
		if s.rope_nodes {
			area := app.ui.design_rect
			vs := rope_projection(app,area,false)
			_,b,ok := draw_node_bounds(vs)
			pivot := (b.min+b.max)*0.5
			if len(s.controls) == 1 {
				// A lone handle rotates around its knot.
				for id in s.controls { pivot = vs.art_nodes[id/3].position }
			}
			e.align = {active=c.mode == .Align,start_px=e.start,has_ref_bbox=ok,ref_bbox_mm=b}
			canvas_gesture_begin(&app.gesture,Vec2_f64(e.start),pivot)
			if c.keep {
				app.vec_mode_timer = e.timer
				app.vec_mode_key = c.mode == .Move ? 'G' : c.mode == .Rotate ? 'R' : c.mode == .Align ? 'A' : 'S'
			}
		}
		return true
	}
	if c.canvas {
		e.map_selected = map_selected
		instr_mark_moving(s)
		if c.mode != .Move { e.placement.ref = instr_reference(s) }
		b := e.placement.ref
		canvas_gesture_begin(&app.gesture,canvas_world({s.board.rect.x0,s.board.rect.y0},s.board.pan,s.board.zoom,e.start),(b.min+b.max)*0.5)
		app.vec_axis_lock = Vec_Axis_Lock(c.axis)
		if c.keep {
			app.vec_mode_timer = e.timer
			app.vec_mode_key = c.mode == .Move ? 'G' : c.mode == .Rotate ? 'R' : c.mode == .Align ? 'A' : 'S'
		}
		return true
	}
	e.overrides = make(map[[2]u64]Instr_Override,app.allocator)
	e.bodies = make([dynamic]int,0,count,app.allocator)
	for selected,i in app.selected_parts { if selected { append(&e.bodies,i) } }
	return true
}

// Deltas are millimeters in the view plane, degrees for rotation and a ratio for spacing.
// Align uses -1/0/+1 for the low edge, center or high edge of the chosen axis.
instr_transform :: proc(app: ^App_State, c: Cmd_Instr) -> bool {
	s := &app.instr
	snap := app_get_snapshot(app)
	if snap == nil || c.mode == .None || c.axis > 6 || (c.canvas && c.axis >= 3) || c.axis > 3 && c.mode != .Move { return false }
	for x in c.delta { if !(math.abs(x) <= 1e7) { return false } }
	d := f64(c.delta.x)
	if (c.mode == .Spacing || c.mode == .Scale) && (d <= 0 || d > 1000) { return false }
	s.changed = false
	if c.relative && (int(c.reference) > len(s.keys) || c.mode != .Move || c.canvas || instr_has_rope(s) || instr_draft(s)) { return false }
	if c.world && c.canvas { return false }
	if c.canvas { return instr_canvas_transform(app,c,app.vec_snap) }
	Target :: struct { idx, slot: int, pos, half: Vec3_f64, o: Instr_Override }
	rope := instr_has_rope(s)
	if c.world {
		if rope || c.axis != 0 || c.trackball || (c.mode != .Move && c.mode != .Rotate) { return false }
		for v in ([3]Vec3_f64{c.displacement,c.axis_point,c.direction}) {
			for a in v { if !(math.abs(a) <= 1e15) { return false } }
		}
		if c.mode == .Rotate {
			if !(math.abs(c.degrees) <= 1e7) || c.direction == {} { return false }
			d = math.mod(c.degrees,360)
			if d == 0 { return true }
		}
	}
	if rope && (c.axis == 4 || c.axis == 5 || c.mode == .Reset) { return false }
	joint_dir := c.direction
	if c.axis == 6 && joint_dir == {} {
		axes,_,_ := instr_directions(app,snap)
		if int(c.id) >= len(axes) { return false }
		joint_dir = axes[c.id]
	}
	bodies := s.edit.bodies[:]
	if !rope && s.edit.mode == .None {
		ids := make([dynamic]int,context.temp_allocator)
		for selected,i in app.selected_parts { if selected { append(&ids,i) } }
		bodies = ids[:]
	}
	if c.axis == 4 || c.axis == 5 {
		for i in bodies {
			if s.plates[i].origin.w <= 0 {
				app_set_status(app,"No plate normal for this selection · use X, V or Z")
				return false
			}
		}
	}
	instances := s.edit.instances[:]
	if c.relative {
		if s.edit.mode == .None { instances = instr_instances(app,snap,bodies,context.temp_allocator)[:] }
		if len(instances) == 0 { return false }
		if c.individual && (c.axis == 4 || c.axis == 5) {
			for member in instances {
				if s.plates[member.body].origin.w <= 0 { return false }
			}
		}
		// Only the reference is needed to solve the ordinary move constraint.
		bodies = bodies[:1]
	}
	count := len(bodies)
	path,original: []Rope_Knot
	closed := false
	controls := make([dynamic]int,context.temp_allocator)
	if rope {
		if s.rope_nodes && len(s.controls) == 0 && !s.edit.sag { return false }
		detail := s.details[s.rope_edit-1]
		original,closed = rope_path(s,detail),rope_closed(detail)
		if s.edit.extruding { original = s.edit.source[:] }
		if len(s.edit.copies) > 0 { path = original }
		else if s.edit.rope { path = s.edit.path[:] }
		else {
			path = make([]Rope_Knot,len(original),context.temp_allocator)
			copy(path,original)
		}
		for index in 0 ..< (len(s.edit.touched) == 0 ? len(path) : len(s.edit.touched)) {
			i := len(s.edit.touched) == 0 ? index : s.edit.touched[index]
			base := 3*i
			if len(s.edit.copies) > 0 {
				// One anchor suffices to solve the common translation.
				append(&controls,0)
				break
			}
			if s.edit.sag {
				if i == s.edit.span { append(&controls,base+1) }
				if i == (s.edit.span+1)%len(path) { append(&controls,base+2) }
			} else if s.edit.extruding {
				if i == (s.edit.first ? 0 : len(path)-1) { append(&controls,base) }
			} else if !s.rope_nodes || s.controls[base] {
				append(&controls,base,base+1,base+2)
			} else {
				for j in 1 ..= 2 { if s.controls[base+j] { append(&controls,base+j) } }
			}
		}
		count = len(controls)
	}
	targets := make([]Target,count,context.temp_allocator)
	{
		view := instr_work_view(app)
		right,up,fwd := camera_basis(view.camera)
		x := Vec3_f64{f64(right.x),f64(right.y),f64(right.z)}
		y := -Vec3_f64{f64(up.x),f64(up.y),f64(up.z)}
		z := Vec3_f64{f64(fwd.x),f64(fwd.y),f64(fwd.z)}
		if c.axis != 0 { x,y,z = {1,0,0},{0,1,0},{0,0,1} }
		dir := c.axis == 2 ? y : c.axis == 3 ? z : x
		if c.mode == .Rotate && (c.axis == 0) { dir = z }
		shift := c.axis == 0 ? x*d+y*f64(c.delta.y) : dir*d
		center: Vec3_f64
		lo,hi := f64(1e30),f64(-1e30)
		n := 0
		for index in 0 ..< count {
			i := rope ? controls[index] : bodies[index]
			t := Target{idx=i}
			if rope {
				t.pos = path[i/3].p[i%3]
			} else {
				if !app.selected_parts[i] || i >= len(snap.body_fit) || !snap.body_fit[i].valid { continue }
				key := s.keys[i]
				t.o,t.slot = instr_override(s,view.id,key)
				if !c.relative && t.o.visibility == BODY_FLAG_HIDDEN && c.mode != .Reset { continue }
				b := instr_pose_bounds(snap.body_fit[i].fit,t.o)
				t.pos,t.half = (b.min+b.max)*0.5,(b.max-b.min)*0.5
			}
			center += t.pos
			axis := int(clamp(c.axis,1,3))-1
			if !rope || !s.rope_nodes || s.controls[i] {
				lo,hi = min(lo,t.pos[axis]-t.half[axis]),max(hi,t.pos[axis]+t.half[axis])
			}
			targets[n] = t
			n += 1
		}
		if n == 0 || n == 1 && (c.mode == .Align || c.mode == .Spacing) { return true }
		center /= f64(n)
		if rope {
			anchors := 0
			sum: Vec3_f64
			for t in targets[:n] {
				if t.idx%3 == 0 { sum += t.pos; anchors += 1 }
			}
			if anchors > 0 { center = sum/f64(anchors) }
			else if n == 1 { center = path[targets[0].idx/3].p[0] }
		}
		axes := [3]Vec3_f64{{1,0,0},{0,1,0},{0,0,1}}
		if c.local && c.axis > 0 && c.axis <= 3 && !rope {
			axes = instr_local_axes(snap,targets[0].idx,c.relative)
			for &basis in axes { basis = instr_rotate(targets[0].o,basis) }
			dir = axes[c.axis-1]
		}
		if c.plane && c.axis > 0 && c.axis <= 3 {
			shift = Vec3_f64{f64(right.x),f64(right.y),f64(right.z)}*d-Vec3_f64{f64(up.x),f64(up.y),f64(up.z)}*f64(c.delta.y)
			shift -= dir*dot64(shift,dir)
		} else if c.axis > 0 { shift = dir*d }
		if c.axis == 6 { dir = joint_dir }
		if c.axis == 4 || c.axis == 5 {
			v := s.plates[targets[0].idx].axis
			dir = instr_normal(targets[0].o,{f64(v.x),f64(v.y),f64(v.z)})
		}
		if c.pointer_move {
			dx := dot64(dir,Vec3_f64(right))
			dy := -dot64(dir,Vec3_f64(up))
			k := dx*dx+dy*dy
			d = k < 0.01 ? -f64(c.delta.y) : (dx*f64(c.delta.x)+dy*f64(c.delta.y))/k
			if c.snap_move { d = math.round(d) }
			shift = dir*d
			s.edit.preview_mm = f32(d)
		}
		// Screen edits move along camera right/down only. World-axis and
		// trackball transforms still use the full 3D basis.
		area := app.ui.design_rect
		projected := rope && s.rope_nodes && s.edit.rope
		vp: Mat4
		mm_per_px: f64
		if projected {
			cam := instr_viewport_camera(instr_work_view(app),area)
			vp,_,_,_ = camera_view_proj(cam,max(1,rect_width(area))/max(1,rect_height(area)))
			mm_per_px = f64(2*camera_ortho_half_height(cam)/max(1,rect_height(area)))
			if app.vec_snap.stage == .Pivot { center = s.edit.snap_origin }
			else if len(s.controls) > 1 && (c.mode == .Rotate || c.mode == .Scale || c.mode == .Spacing) {
				offset := (app.vec_rot_pivot_mm-Vec2_f64(camera_project_point(vp,area,Vec3(center))))*mm_per_px
				center += Vec3_f64(right)*offset.x-Vec3_f64(up)*offset.y
			}
		}
		if c.world {
			if c.mode == .Move { shift = c.displacement }
			else {
				unit,ok := normalize64(c.direction)
				if !ok { return false }
				dir,center = unit,c.axis_point
			}
		}
		if rope && s.edit.rim.found { shift = s.edit.rim.center-center }
		if projected && app.vec_snap.stage == .Target && app.vec_snap.found {
			shift = s.edit.snap_target-s.edit.snap_origin
		}
		if c.relative {
			// The ordinary move solver above owns mouse projection, snapping
			// and constraints. Transport its displacement between posed frames.
			if c.axis >= 4 { shift = dir*(c.axis == 5 ? -d : d) }
			if s.edit.mode != .None {
				center = targets[0].pos
				if c.reference != 0 {
					i := c.reference-1
					o,_ := instr_override(s,view.id,s.keys[i])
					b := snap.body_fit[i].fit
					center = (b.min+b.max)*0.5+o.move
				}
			}
		}
		if s.edit.mode != .None {
			s.edit.pivot,s.edit.guide,s.edit.guide_axes = center,dir,axes
		}
		if c.relative {
			instr_move_instances(s,view.id,instances,c,shift)
			return true
		}
		if rope && len(s.edit.copies) > 0 {
			rope_copy_move(s,shift)
			s.changed = true
			return rope_valid(s.edit.path[:])
		}
		angle := d*math.PI/180
		q := linalg.quaternion_angle_axis_f64(angle,dir)
		if c.trackball {
			q = linalg.quaternion_angle_axis_f64(f64(c.delta.y)*math.PI/180,x)*linalg.quaternion_angle_axis_f64(angle,-y)
		}
		for t in targets[:n] {
			p := t.pos
			#partial switch c.mode {
			case .Move:
				if c.axis == 6 { p += joint_dir*d }
				else if c.axis >= 4 {
					base := c.individual ? t : targets[0]
					v := s.plates[base.idx].axis
					normal := Vec3_f64{f64(v.x),f64(v.y),f64(v.z)}
					normal = instr_normal(base.o,normal)
					p += normal*(c.axis == 5 ? -d : d)
				} else { p += shift }
			case .Rotate: p = center+linalg.quaternion_mul_vector3(q,p-center)
			case .Scale:
				if !c.individual { p = center+instr_scale_vector(p-center,dir,d,c.axis,c.plane) }
			case .Spacing:
				if c.axis == 0 { p = center+(p-center)*d }
				else { p += dir*(dot64(p-center,dir)*(d-1)) }
			case .Align:
				ref := t.pos
				if rope && !s.controls[t.idx] { ref = original[t.idx/3].p[0] }
				if projected && c.axis == 0 {
					a := s.edit.align
					if a.mode != .None {
						q := Vec2_f64(camera_project_point(vp,area,Vec3(ref)))
						move := draw_transform_point(q,{align=a.mode,p=a.ref_bbox_mm.min,drag=a.ref_bbox_mm.max})-q
						p += (x*move.x+y*move.y)*mm_per_px
					}
				} else {
					k := int(max(c.axis,1))-1
					target := d < 0 ? lo+t.half[k] : d > 0 ? hi-t.half[k] : (lo+hi)*0.5
					p[k] += target-ref[k]
				}
			}
			if rope {
				if s.edit.sag {
					f := s.edit.param
					u,v := 3*f*(1-f)*(1-f),3*f*f*(1-f)
					p = t.pos+(p-t.pos)*((t.idx%3 == 1 ? u : v)/(u*u+v*v))
				}
				path[t.idx/3].p[t.idx%3] = p
			} else {
				o := t.o
				if c.world && c.mode == .Move { o.move += shift }
				else { o.move += p-t.pos }
				if c.mode == .Rotate && (d != 0 || c.trackball) {
					o.rotation = o.rotation == 0 ? q : linalg.normalize(q*o.rotation)
				}
				if c.mode == .Scale && d != 1 {
					local_dir := dir
					if o.rotation != 0 { local_dir = linalg.quaternion_mul_vector3(conj(o.rotation),dir) }
					for k in 0 ..< 3 {
						basis: Vec3_f64
						basis[k] = 1
						o.stretch[k] = instr_scale_vector(instr_stretch(t.o,basis),local_dir,d,c.axis,c.plane)-basis
					}
					if !instr_valid_stretch(o) { return false }
				}
				if c.mode == .Reset {
					#partial switch c.action {
					case .Reset_Position: o.move = {}
					case .Reset_Rotation: o.rotation = 0
					case .Reset_Scale: o.stretch = {}
					case: o.move,o.rotation,o.stretch = {},0,{}
					}
				}
				if o == t.o { continue }
				instr_store_pose(s,o,t.slot)
			}
		}
	}
	if rope {
		if s.edit.extruding {
			i,j := len(path)-1,len(path)-2
			if s.edit.first { i,j = 0,1 }
			if length64(path[i].p[0]-path[j].p[0]) < 1e-7 { return false }
		} else if s.rope_nodes {
			// A single selected anchor is the pivot of its own handles. Freeze
			// automatic tangents before re-evaluating the rest of the spline.
			if (c.mode == .Rotate && d != 0 || c.mode == .Scale && d != 1) && rope_anchor(s) >= 0 {
				k := &path[rope_anchor(s)]
				for &m in k.mode {
					if m == .Auto { m = .Aligned }
					else if m == .Vector { m = .Free }
				}
			}
			for id in controls {
				if path[id/3].p[id%3] == original[id/3].p[id%3] { continue }
				if s.edit.sag { path[id/3].mode[id%3-1] = .Free }
				else if id%3 != 0 && !s.controls[3*(id/3)] { rope_pull(&path[id/3],id%3) }
			}
		}
		for index in 0 ..< (len(s.edit.touched) == 0 ? len(path) : len(s.edit.touched)) {
			i := len(s.edit.touched) == 0 ? index : s.edit.touched[index]
			rope_smooth_knot(path,closed,i)
			if !rope_valid(path[i:i+1]) { return false }
			if path[i] != original[i] { s.changed = true }
		}
		if !s.edit.rope && s.changed { rope_store(s,s.rope_edit-1,path) }
	}
	return true
}

instr_edit_key :: proc(app: ^App_State, ev: UI_Key_Event) {
	e := &app.instr.edit
	if e.leader_drag {
		if ev.vk == VK_ESCAPE { _ = app_execute_command(app,Cmd_Instr{action=.Cancel_Edit}) }
		return
	}
	if e.canvas { _ = canvas_key(app,ev); return }
	if ev.vk == VK_ESCAPE { _ = app_execute_command(app,Cmd_Instr{action=.Cancel_Edit}); return }
	if e.confirm { return }
	if e.pick != .None && e.pick != .Locked { return }
	if e.drawing && ev.vk == 'E' && e.phase == 1 { e.phase = 2; return }
	if ev.vk == VK_RETURN || ev.vk == VK_SPACE {
		e.confirm = true
		return
	}
	if e.dissolving || e.drawing { return }
	key := ev.scan == 0 ? ev.vk : studio_key(ev.scan)
	if ev.scan == 21 || key == 'Y' { key = 'V' }
	if e.pick == .Locked { transform_number_key(&e.input,ev); return }
	if !e.rope && e.mode == .Move && key == 'G' && !ev.repeated && !ev.ctrl && !ev.alt && !ev.shift &&
	   e.input.len == 0 && ev.char_rune == 0 && e.instances == nil {
		if instr_draft(&app.instr) { app_set_status(app,"Open an instruction step to move linked instances"); return }
		e.instances = instr_instances(app,app_get_snapshot(app),e.bodies[:],e.allocator)
		e.hold = false
		return
	}
	if !e.rope && key == 'C' && !ev.ctrl && !ev.alt && !ev.repeated && e.input.len == 0 &&
	   (e.mode == .Move || e.mode == .Rotate) {
		instr_edit_restore(&app.instr)
		e.pick = e.mode == .Move ? .Origin : .Axis
		e.hold,e.modified,e.valid,e.axis,e.direction = false,false,true,0,{}
		e.local,e.plane,e.trackball,e.picking_normal,e.face_lock,e.individual,e.awaiting_joint = false,false,false,false,false,false,false
		return
	}
	if e.rope && app.instr.rope_nodes && key == 'C' && e.input.len == 0 && !ev.ctrl && !ev.repeated &&
	   (e.mode == .Move || e.mode == .Rotate) && !e.sag && !e.extruding {
		app.vec_snap,app.vec_mode_key = {stage=.Origin},0
		e.axis,e.plane,e.trackball,e.rim,e.confirm = 0,false,false,{},false
		instr_edit_restore(&app.instr)
		e.modified = false
		return
	}
	if key == 'X' || key == 'V' || key == 'W' || key == 'Z' { e.awaiting_joint = false }
	if key == 'F' && !e.rope && e.mode == .Move && !ev.ctrl {
		if ev.repeated { return }
		e.local,e.plane,e.face_lock,e.picking_normal = false,false,false,false
		if ev.shift {
			e.awaiting_joint = false
			e.individual = !e.individual
			if e.axis < 4 || e.axis > 5 { e.axis = 4 }
			return
		}
		if e.axis < 4 {
			e.axis = 4
		} else if e.axis == 4 {
			e.axis = 5
		} else {
			if e.axis == 5 {
				e.joint = 0
				if !app_execute_command(app,Cmd_Instr{action=.Detect_Joints}) { return }
				if app.joint_job.model != nil { e.awaiting_joint = true; return }
			} else { e.joint += 1 }
			axes,_,_ := instr_directions(app,app_get_snapshot(app))
			if e.joint < len(axes) { e.axis,e.direction = 6,axes[e.joint] }
			else { e.axis,e.direction = 0,{} }
		}
		return
	}
	if !ev.ctrl && e.input.len == 0 && ev.char_rune == 0 {
		if e.mode == .Move && !ev.repeated && (key == 'D' || key == 'N' && e.instances == nil) {
			instr_edit_restore(&app.instr)
			e.rim = {}
			e.picking_normal,e.face,e.hold,e.axis,e.direction = true,max(u32),false,0,{}
			e.local,e.plane,e.face_lock,e.awaiting_joint = false,false,false,false
			return
		}
		if key == 'R' && e.mode == .Rotate && !ev.repeated {
			e.trackball,e.axis,e.local = !e.trackball,0,false
			return
		}
		if key == 'X' || key == 'V' || key == 'W' || key == 'Z' {
			if ev.repeated { return }
			axis := key == 'X' ? u32(1) : key == 'Z' ? u32(3) : u32(2)
			plane := ev.shift && (e.mode == .Move || e.mode == .Scale)
			if axis == e.axis && e.plane == plane {
				if e.local || e.rope { axis,e.local,plane = 0,false,false } else { e.local = true }
			} else { e.local = false }
			e.axis,e.plane,e.direction,e.trackball,e.picking_normal,e.face_lock = axis,plane,{},false,false,false
			return
		}
	}
	transform_number_key(&e.input,ev)
}

instr_face_direction :: proc(snap: ^Render_Snapshot, s: ^Instr_State, view: Instr_View, face: u32, sample: Vec3) -> (Vec3_f64,bool) {
	if snap == nil || int(face) >= len(snap.model.faces) { return {},false }
	f := snap.model.faces[face]
	if int(f.body_id) >= len(s.keys) || !instr_visible(s,snap,int(f.body_id)) { return {},false }
	n := Vec3_f64{f64(sample.x),f64(sample.y),f64(sample.z)}
	#partial switch Surface_Type(f.surface_type) {
	case .Plane: n = f.normal
	case .Cylinder:
		axis,ok := normalize64(f.normal)
		if !ok { return {},false }
		n -= axis*dot64(n,axis)
	}
	o,_ := instr_override(s,view.id,s.keys[f.body_id])
	return normalize64(instr_normal(o,n))
}

instr_edit_input :: proc(app: ^App_State, event: UI_Input) {
	input := event
	s := &app.instr
	e := &s.edit
	if e.mode == .None { return }
	if e.canvas && !e.leader_drag { canvas_transform_input(app,input); return }
	if input.focus_lost {
		_ = app_execute_command(app,Cmd_Instr{action=.Cancel_Edit})
		return
	}
	if right_mouse_gesture(input) { return }
	if e.leader_drag {
		d := input.mouse_pos-e.start
		if e.modified || canvas_drag_started(d) {
			e.modified = true
			e.leader_delta = Vec2_f64(d)/f64(max(s.board.zoom,1e-12))
		}
		if input.mouse_left_up || !input.mouse_left && !input.mouse_left_dn {
			_ = app_execute_command(app,Cmd_Instr{action=.Accept_Edit})
		}
		return
	}
	if e.dissolving {
		if input.mouse_left_dn || e.confirm { _ = app_execute_command(app,Cmd_Instr{action=.Accept_Edit}) }
		return
	}
	if e.drawing || e.extruding {
		if input.mouse_middle {
			cam := instr_camera(s,instr_work_view(app))
			camera_free_orbit(cam,-input.mouse_delta.x*0.008,input.mouse_delta.y*0.008,0)
			return
		}
		if e.drawing { rope_place(app,input); return }
	}
	if e.pick != .None && e.pick != .Locked {
		instr_pick_input(app,input)
		return
	}
	if e.picking_normal {
		fid,_,waiting := instr_pick_surface(app,input.mouse_pos,.Normal,!input.mouse_left_dn)
		if waiting { return }
		e.face = max(u32)
		if fid == max(u32) { return }
		snap := app_get_snapshot(app)
		dir,ok := instr_face_direction(snap,s,instr_work_view(app),fid,app.renderer.pick_normal)
		if !ok { return }
		e.face = fid
		if !input.mouse_left_dn { return }
		e.picking_normal,e.face_lock,e.axis,e.direction,e.start = false,true,6,dir,input.mouse_pos
		e.reference = snap.model.faces[fid].body_id+1
		e.distance,e.confirm,e.awaiting_joint = 0,false,false
		input.mouse_left_dn = false
	}
	if e.awaiting_joint {
		if app.joint_job.model != nil { return }
		e.awaiting_joint = false
		axes,_,_ := instr_directions(app,app_get_snapshot(app))
		if len(axes) > 0 { e.axis,e.direction = 6,axes[0] }
		else { e.axis,e.direction = 0,{} }
	}
	held := e.mode == .Move && input.g_held || e.mode == .Rotate && input.r_held ||
	        (e.mode == .Spacing || e.mode == .Scale) && input.s_held || e.mode == .Align && input.a_held
	projected := e.rope && s.rope_nodes
	if projected {
		e.confirm = e.confirm || canvas_released(&app.gesture,input)
		if app.vec_snap.stage == .Origin || app.vec_snap.stage == .Target {
			if !rope_snap_input(app,input) { return }
		}
	} else if e.hold && !held {
		e.confirm = e.confirm || timer_elapsed_ms(e.timer) >= 250
		e.hold = false
	}
	delta := input.mouse_pos-e.start
	cmd := Cmd_Instr{action=.Transform,canvas=e.canvas,mode=e.mode,axis=e.axis,individual=e.individual,direction=e.direction,local=e.local,plane=e.plane,trackball=e.trackball}
	cmd.relative = e.instances != nil
	if e.face_lock { cmd.reference = e.reference }
	d: Vec2
	cam := instr_viewport_camera(instr_work_view(app),app.ui.design_rect)
	d = delta/(max(rect_height(app.ui.design_rect),1)/(2*camera_ortho_half_height(cam)))
	#partial switch e.mode {
	case .Move:
		if projected && e.axis == 0 && !e.sag && !input.ctrl {
			d = Vec2(canvas_translation(&app.gesture,Vec2_f64(input.mouse_pos),input.shift))*
			    (2*camera_ortho_half_height(cam)/max(1,rect_height(app.ui.design_rect)))
		} else if input.shift { d = {math.round(d.x),math.round(d.y)} }
		cmd.delta = {d.x,d.y,0}
		if !e.plane && (e.axis == 2 || e.axis == 3) { cmd.delta.x = -d.y }
		if e.axis >= 4 {
			cmd.delta.x = f32(e.distance)+d.x
			if input.shift { cmd.delta.x = math.round(cmd.delta.x) }
		}
	case .Rotate:
		if projected && !e.trackball && e.axis == 0 {
			cmd.delta.x = f32(canvas_angle(&app.gesture,Vec2_f64(input.mouse_pos),false,input.shift))
		} else {
			if e.trackball { cmd.delta.y = delta.y*0.5 }
			cmd.delta.x = delta.x*0.5
			if input.shift { cmd.delta.x = math.round(cmd.delta.x/15)*15 }
		}
	case .Spacing, .Scale:
		cmd.delta.x = projected ? clamp_f32(f32(canvas_ratio(&app.gesture,Vec2_f64(input.mouse_pos))),0.01,100) : clamp_f32(1+delta.x/150,0.01,100)
		if input.shift { cmd.delta.x = max(f32(0.1),math.round(cmd.delta.x*10)/10) }
	case .Align:
		if projected && cmd.axis == 0 {
			if !e.confirm || e.align.mode == .None {
				e.align.center_mode = input.e_held || input.shift
				e.align.mode = canvas_align_mode(delta,e.align.center_mode)
			}
		} else {
			if cmd.axis == 0 { cmd.axis = math.abs(delta.y) > math.abs(delta.x) ? 2 : 1 }
			dir := cmd.axis == 1 ? delta.x : -delta.y
			cmd.delta.x = input.shift || input.e_held || math.abs(dir) < 3 ? 0 : dir > 0 ? 1 : -1
		}
	}
	if e.rope && e.dragging_handle && input.ctrl {
		_,_,f := camera_basis(instr_work_view(app).camera)
		cmd.axis,cmd.direction,cmd.delta = 6,Vec3_f64(f),{cmd.delta.y,0,0}
	}
	if len(e.copies) == 0 { instr_edit_restore(s) }
	e.valid,e.modified = true,false
	cmd.degrees = f64(cmd.delta.x)
	if e.input.len != 0 {
		value,ok := parse_length_mm(ui_text_input_str(&e.input),cmd.degrees)
		cmd.degrees = value
		e.valid = ok && math.abs(value) <= 1e7
		if e.valid { cmd.delta = {f32(value),0,0} }
	}
	if e.pick == .Locked {
		cmd.world,cmd.axis_point,cmd.direction = true,e.feature.point,e.feature.dir
	}
	if e.valid {
		e.preview_mm = cmd.delta.x
		if e.mode == .Move && e.axis > 0 && !e.plane && e.input.len == 0 && (e.axis <= 3 || e.face_lock) {
			cmd.pointer_move,cmd.snap_move,cmd.delta = true,input.shift,{d.x,d.y,0}
		}
		if projected && app.vec_snap.stage == .Off && e.mode == .Move && !e.sag && cmd.axis == 0 && e.input.len == 0 && rope_anchor(s) >= 0 {
			e.rim = rope_pick(app,input)
		} else { e.rim,e.pick_requested = {},false }
		e.valid = instr_transform(app,cmd)
		e.modified = s.changed || e.insert
		s.changed = false
	}
	if !e.valid { instr_edit_restore(s) }
	if e.confirm || input.mouse_left_dn || e.dragging_handle && (input.mouse_left_up || !input.mouse_left) {
		e.confirm = false
		if e.valid { _ = app_execute_command(app,Cmd_Instr{action=.Accept_Edit}) }
	}
}

// A change to one override interns one block and a short directory.
INSTR_BLOCKS :: u32(1 << 31)
OVERRIDES_PER_BLOCK :: 32

instr_pack_overrides :: proc(sp: ^String_Pool,items: []Instr_Override,previous: u32) -> u32 {
	dir := str_pool_get(sp,previous)
	ids := make([]u32,(len(items)+OVERRIDES_PER_BLOCK-1)/OVERRIDES_PER_BLOCK,context.temp_allocator)
	for &id,i in ids {
		start := i*OVERRIDES_PER_BLOCK
		data := mem.slice_to_bytes(items[start:min(len(items),start+OVERRIDES_PER_BLOCK)])
		// The previous directory is immutable. Compare directly to avoid
		// hashing unchanged blocks and probing the intern table again.
		if i < len(dir)/4 {
			mem.copy(&id,raw_data(dir[4*i:]),4)
			if str_pool_get(sp,id) == string(data) { continue }
		}
		id = str_pool_intern(sp,string(data))
	}
	return str_pool_intern(sp,string(mem.slice_to_bytes(ids)))
}

instr_override_blocks :: proc(sp: ^String_Pool,id: u32,dst: ^[dynamic]Instr_Override,marks: []bool) -> bool {
	return instr_decode_blocks(sp,id,dst,OVERRIDES_PER_BLOCK,marks)
}

instr_read_records :: proc(sp: ^String_Pool,id: u32,dst: ^[dynamic]$T,directory: bool,pages: u32) -> bool {
	if directory { return instr_unpack_blocks(sp,id,dst,pages) }
	return instr_read_array(sp,id,dst)
}
