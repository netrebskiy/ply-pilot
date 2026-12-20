package main

import "core:fmt"
import "core:math"
import "core:mem"
import "core:math/linalg"

studio_allows_view :: proc(studio: Studio_Kind, kind: View_Kind) -> bool {
	#partial switch kind {
	case .Step_3D, .Instructions_Canvas: return studio == .Instructions
	case .Design_Space, .Vector_Space: return studio == .Arrange
	}
	return true
}

studio_activate :: proc(app: ^App_State, studio: Studio_Kind) {
	instr_edit_end(&app.instr,false)
	app.instr.board.moving = .None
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
	app.design_lmb_down = false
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
	case scan == 15: return VK_TAB
	case scan >= 16 && scan <= 20: return u32(keys[scan-11])
	case scan >= 30 && scan <= 34: return u32(keys[scan-20])
	case scan >= 44 && scan <= 47: return u32(keys[scan-29])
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
	scale, roll: f64,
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
	if i,ok := s.override_index[{key,u64(view)}]; ok { return s.overrides[i],i }
	return Instr_Override{key=key,view=view},-1
}
instr_append_override :: proc(s: ^Instr_State,o: Instr_Override) {
	s.override_index[{o.key,u64(o.view)}] = len(s.overrides)
	append(&s.overrides,o)
}

instr_drop_override :: proc(s: ^Instr_State,i: int) {
	o := s.overrides[i]
	delete_key(&s.override_index,{o.key,u64(o.view)})
	unordered_remove(&s.overrides,i)
	if i < len(s.overrides) {
		moved := s.overrides[i]
		s.override_index[{moved.key,u64(moved.view)}] = i
	}
}

Instr_Tile :: struct {
	rect: Rect,
	cam: Orbit_Camera,
	poses: []Instr_Pose_GPU,
	flags: []u32,
}

Instr_State :: struct {
	joints: Joint_Results,
	collapsed: [dynamic]bool,
	inactive_selection: [dynamic]bool,
	inactive_face: u32,
	selection_generation: u64,
	edit: Instr_Edit,
	touching: bool,
	note: UI_Text_Input,
	note_target: int,
	editing_note, editing_color, material_open: bool,
	board: Instr_Canvas,
	objects: [dynamic]Instr_Object,
	marks: [dynamic]int,

	views: [dynamic]Instr_View,
	steps: map[u32]Instr_Step_Range,
	override_index: map[[2]u64]int,
	overrides: [dynamic]Instr_Override,
	selected: [dynamic]bool,
	before: [dynamic]Orbit_Camera,
	plates: [dynamic]Instr_Plate_GPU,
	keys: [dynamic]u64,
	generation: u64,
	active, anchor: int,
	next_id, pages, prefix: u32,
	assembly: bool,
	draft_camera, draft_before: Orbit_Camera,
	changed, dragging: bool,
}

// Coordinates are millimeters in a shared, unbounded workspace. Page ownership
// affects publishing only. Moving an illustration never reorders construction.
Instr_Kind :: enum u32 {Page, Note, Arrow}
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
	grid: Instr_Grid,
	layout_locked: bool,
	_pad: [7]u8,
	pos: Vec2_f64,
	scale, angle: f64,
	kind: Instr_Kind,
	page: u32,
	text: [96]u8,
}

Instr_Canvas :: struct {
	rect: Rect,
	zoom: f32,
	pan: Vec2,
	start, delta: Vec2,
	moving: enum {None, Views, Object, Pan, Box},
	object: int,
	bounds: []Rect,
}

instr_position :: proc(c: ^Instr_Canvas, pt: Vec2_f64, size: Vec2) -> Rect {
	x := math.round(c.rect.x0+c.pan.x+f32(pt.x)*c.zoom)
	y := math.round(c.rect.y0+c.pan.y+f32(pt.y)*c.zoom)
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

instr_cell :: proc(page: Instr_Object, grid: Instr_Grid, slot: int, v: ^Instr_View) {
	size := instr_paper(page.format)
	cols,rows := instr_grid(grid,size)
	cell := size/Vec2_f64{f64(cols),f64(rows)}
	scale := min((cell.x-20)/180,(cell.y-16)/(v.square != 0 ? 180 : 84))
	v.scale = scale == 1 ? 0 : scale
	v.pos = page.pos+cell*Vec2_f64{f64(slot%cols)+0.5,f64(slot/cols)+0.5}-instr_half(v^)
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
		if c.format > .Letter_Portrait { return false }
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
			if v.page != page.page || s.selected[i] { continue }
			h := instr_half(v)
			for j in 0 ..< cells {
				candidate: Instr_View
				instr_cell(page^,grid,j,&candidate)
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
		if c.action == .Place ? s.selected[i] : v.page == page.page { count += 1 }
	}
	if count > free {
		app_set_status(app,"Page %d has %d available cells for %d views",page.page,free,count)
		return false
	}
	s.changed = page.grid != grid
	page.grid = grid
	slot := 0
	for &v,i in s.views {
		if c.action == .Place ? !s.selected[i] : v.page != page.page { continue }
		for used[slot] { slot += 1 }
		old := v
		instr_cell(page^,grid,slot,&v)
		if v != old { s.changed = true }
		slot += 1
	}
	return true
}

instr_add_page :: proc(s: ^Instr_State, pos: Vec2_f64) {
	s.pages += 1
	append(&s.objects,Instr_Object{kind=.Page,page=s.pages,pos=pos})
	s.changed = true
}

instr_host :: proc(s: ^Instr_State, pos: Vec2_f64) -> u32 {
	for i := len(s.objects)-1; i >= 0; i -= 1 {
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
	lo, hi := Vec2{1e20,1e20}, Vec2{-1e20,-1e20}
	for v in s.views {
		p := Vec2{f32(v.pos.x),f32(v.pos.y)}
		lo.x,lo.y = min(lo.x,p.x),min(lo.y,p.y)
		size := instr_size(v)
		hi.x,hi.y = max(hi.x,p.x+size.x),max(hi.y,p.y+size.y)
	}
	for o in s.objects {
		p := Vec2{f32(o.pos.x),f32(o.pos.y)}
		lo.x,lo.y = min(lo.x,p.x),min(lo.y,p.y)
		h := instr_object_half(o)
		hi.x,hi.y = max(hi.x,p.x+2*f32(h.x)),max(hi.y,p.y+2*f32(h.y))
	}
	if hi.x <= lo.x { return }
	size := Vec2{rect_width(c.rect),rect_height(c.rect)}
	c.zoom = clamp_f32(min((size.x-48)/(hi.x-lo.x),(size.y-72)/(hi.y-lo.y)),0.04,12)
	c.pan = (size-(hi+lo)*c.zoom)*0.5
}

instr_canvas_input :: proc(app: ^App_State, panel: u32) {
	if app.instr.edit.mode != .None { return }
	s := &app.instr
	c := &s.board
	inp := app.ui.input
	if inp.focus_lost || app.palette.kind != .None || app.ui.drag_tab.active || inp.mouse_right_dn {
		c.moving = .None
		return
	}
	m := inp.mouse_pos
	if c.moving == .None {
		if c.zoom <= 0 { return }
		if !rect_contains(c.rect,m) { return }
		if inp.mouse_wheel != 0 {
			local := m-Vec2{c.rect.x0,c.rect.y0}
			z := clamp_f32(c.zoom*math.pow(f32(1.15),inp.mouse_wheel),0.04,12)
			c.pan = local-(local-c.pan)*(z/c.zoom)
			c.zoom = z
		}
		if inp.mouse_middle_dn { c.moving = .Pan }
		if !inp.mouse_left_dn { return }
		app_push_command(app,Cmd_Focus_Panel{panel_id=panel})
		c.start,c.delta = m,{}
		for layer in 0 ..< 3 {
			if layer == 1 {
				for i := len(s.views)-1; i >= 0; i -= 1 {
					v := s.views[i]
					if !rect_contains(instr_position(c,v.pos,instr_size(v)),m) { continue }
					app_push_command(app,Cmd_Instr{action=.Select,id=v.id,add=inp.ctrl,span=inp.shift,keep=true})
					if !inp.ctrl && !inp.shift { c.moving = .Views }
					return
				}
			} else {
				for i := len(s.objects)-1; i >= 0; i -= 1 {
					o := s.objects[i]
					if (o.kind == .Page) != (layer == 2) { continue }
					h := instr_object_half(o)
					r := instr_position(c,o.pos,{2*f32(h.x),2*f32(h.y)})
					center := rect_center(r)
					d := m-center
					cs,sn := f32(math.cos(o.angle)),f32(math.sin(o.angle))
					if o.kind == .Page { r.y0 -= 21 }
					if rect_contains(r,center+Vec2{cs*d.x+sn*d.y,cs*d.y-sn*d.x}) {
						app_push_command(app,Cmd_Instr{action=.Select_Object,id=u32(i),add=inp.ctrl})
						if !inp.ctrl { c.moving,c.object = .Object,i }
						return
					}
				}
			}
		}
		c.moving = .Box
	} else if c.moving == .Pan {
		if !inp.mouse_middle { c.moving = .None; return }
		c.pan += inp.mouse_delta
	} else {
		c.delta = (m-c.start)/c.zoom
		if inp.mouse_left_up || !inp.mouse_left {
			if math.abs(m.x-c.start.x)+math.abs(m.y-c.start.y) > 3 {
				cmd := Cmd_Instr{action=.Move,delta={c.delta.x,c.delta.y,0}}
				if c.moving == .Object { cmd.action,cmd.id = .Move_Object,u32(c.object) }
				if c.moving == .Box {
					cmd.action = .Box
					cmd.area = {min(m.x,c.start.x),min(m.y,c.start.y),max(m.x,c.start.x),max(m.y,c.start.y)}
				}
				app_push_command(app,cmd)
			} else if c.moving == .Box && !inp.ctrl && !inp.shift && !instr_draft(s) {
				app_push_command(app,Cmd_Instr{action=.Assembly})
			}
			c.moving = .None
		}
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
	instr_canvas_input(app,panel)
	preview := Vec2_f64{f64(c.delta.x),f64(c.delta.y)}
	page_drag: u32
	if c.moving == .Object && c.object < len(s.objects) && s.objects[c.object].kind == .Page {
		page_drag = s.objects[c.object].page
	}
	border :: proc(ui: ^UI_State, clip,r: Rect, col: u32, w: u32, fill: u32 = 0) {
		ui_push_quad(&ui.draw_list,{rect={r.x0,r.y0,r.x1,r.y1},clip_rect={clip.x0,clip.y0,clip.x1,clip.y1},color=fill,border_color=col,flags_border=w<<20})
	}
	muted := ui_theme_color(ui,.Text_Muted)
	accent := ui_theme_color(ui,.Selection_Outline)
	for o,i in s.objects {
		if o.kind != .Page { continue }
		pt := o.pos
		if c.moving == .Object && c.object == i { pt += preview }
		size := instr_paper(o.format)
		r := instr_position(c,pt,{f32(size.x),f32(size.y)})
		title := fmt.tprintf("Page %d%s",o.page,o.layout_locked ? " · Layout locked" : "")
		ui_emit_text(ui,title,{r.x0,r.y0-20},muted,area)
		border(ui,area,r,pack_rgba8(145,147,154,255),1)
		for mark in s.marks { if mark == i { border(ui,area,r,accent,2) } }
	}
	c.bounds = make([]Rect,len(s.views),context.temp_allocator)
	for v,i in s.views {
		pt := v.pos
		if (c.moving == .Views && s.selected[i]) || (page_drag != 0 && v.page == page_drag) { pt += preview }
		r := instr_position(c,pt,instr_size(v))
		c.bounds[i] = r
		if rect_width(rect_intersect(area,r)) <= 0 { continue }
		if !s.assembly && len(s.marks) == 0 && s.selected[i] {
			border(ui,area,r,accent,i == s.active ? 3 : 1)
		} else { border(ui,area,r,ui_apply_alpha(muted,rect_contains(r,ui.input.mouse_pos) ? 0.32 : 0.8),1) }
		if c.zoom > 0.44 {
			ink := v.page == 0 ? ui_theme_color(ui,.Text) : pack_rgba8(40,43,48,255)
			ui_emit_text(ui,instr_number_text(instr_number(s,i)),{r.x0+6,r.y0+4},ink,rect_intersect(area,r))
		}
	}
	for &o,i in s.objects {
		if o.kind == .Page { continue }
		pt := o.pos
		if (c.moving == .Object && c.object == i) || (page_drag != 0 && o.page == page_drag) { pt += preview }
		first := ui.draw_list.count
		r := instr_position(c,pt,{96,24})
		if o.kind == .Note {
			border(ui,area,r,accent,1,pack_rgba8(226,244,255,255))
			n := 0
			for n < len(o.text) && o.text[n] != 0 { n += 1 }
			ui_emit_text(ui,string(o.text[:n]),{r.x0+4,rect_center(r).y-ui.font_size/2},pack_rgba8(19,52,69,255),rect_intersect(area,r))
		} else {
			y := rect_center(r).y
			border(ui,area,{r.x0,y-2,r.x1-8,y+2},0,0,accent)
			for j in 0 ..< 9 {
				k := f32(j)
				border(ui,area,{r.x1-9+k,y-9+k,r.x1-8+k,y+9-k},0,0,accent)
			}
		}
		for mark in s.marks { if mark == i { border(ui,area,r,accent,2) } }
		if o.angle != 0 || o.scale != 0 {
			scale := f32(o.scale == 0 ? 1 : o.scale)
			cs,sn := f32(math.cos(o.angle)),f32(math.sin(o.angle))
			center := rect_center(r)
			origin := Vec2{r.x0,r.y0}+(center-Vec2{r.x0,r.y0})*scale
			for &q in ui.draw_list.quads[first:ui.draw_list.count] {
				d := Vec2{(q.rect.x+q.rect.z)/2,(q.rect.y+q.rect.w)/2}-center
				p := origin+Vec2{cs*d.x-sn*d.y,sn*d.x+cs*d.y}*scale
				h := Vec2{q.rect.z-q.rect.x,q.rect.w-q.rect.y}*(scale/2)
				q.rect = {p.x-h.x,p.y-h.y,p.x+h.x,p.y+h.y}
				q.clip_rect = {area.x0,area.y0,area.x1,area.y1}
				q.flags_border |= 8192
				q.corner_radius = f32(o.angle)
			}
		}
	}
	if c.moving == .Box {
		m := ui.input.mouse_pos
		border(ui,area,{min(c.start.x,m.x),min(c.start.y,m.y),max(c.start.x,m.x),max(c.start.y,m.y)},accent,1,pack_rgba8(77,183,255,30))
	}
	if len(s.views)+len(s.objects) == 0 {
		ui_emit_text(ui,"Create a step from the current view",{area.x0+22,area.y0+28},muted,area)
	}
}

Instr_Action :: enum {
	New_Step, Duplicate, Select, All, Hide, Show, Ghost, Reset, Match, Frame,
	Orbit, Turntable, Pan, Zoom, Begin, Finish, Cancel, Add_Page, Place, Paginate,
	Move, Move_Object, Fit, Box, Note, Arrow, Assembly, Cycle,
	Color, Material, Reset_Appearance, Begin_Note, Begin_Color,
	Match_Framing, Match_Camera, Reset_Roll, Front, Right, Top, Isometric, Reverse,
	Select_Only, Select_Siblings, Remove_View, Earlier, Later, Merge_Next,
	Select_Object, Page_Format, Reflow, Layout_Lock, Edit_Note, Preflight, Cancel_Print,
	Transform, Start_Edit, Accept_Edit, Cancel_Edit, Reset_Pose,
	Detect_Joints, Normal, Reverse_Normal, Joint_Offset, Tree_Select, Tree_Toggle,
	Isolate, Show_All, Reset_Position, Reset_Rotation, Reset_Scale, Visible, Invert, Deselect, Same_Component, Same_Thickness, Same_Sheet,
}

Cmd_Instr :: struct {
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
	s.collapsed = make([dynamic]bool,app.allocator)
	s.inactive_selection = make([dynamic]bool,app.allocator)
	s.override_index = make(map[[2]u64]int,app.allocator)
	s.marks = make([dynamic]int,app.allocator)
	s.objects = make([dynamic]Instr_Object,app.allocator)
	s.views = make([dynamic]Instr_View, app.allocator)
	s.steps = make(map[u32]Instr_Step_Range,app.allocator)
	s.overrides = make([dynamic]Instr_Override, app.allocator)
	s.selected = make([dynamic]bool, app.allocator)
	s.before = make([dynamic]Orbit_Camera, app.allocator)
	s.keys = make([dynamic]u64, app.allocator)
	s.plates = make([dynamic]Instr_Plate_GPU, app.allocator)
}

instr_destroy :: proc(s: ^Instr_State) {
	instr_edit_end(s,false)
	delete(s.collapsed)
	delete(s.inactive_selection)
	delete(s.override_index)
	delete(s.marks)
	delete(s.objects)
	delete(s.views)
	delete(s.steps)
	delete(s.overrides)
	delete(s.selected)
	delete(s.before)
	delete(s.plates)
	delete(s.keys)
	joint_clear(&s.joints)
}

instr_clear :: proc(s: ^Instr_State) {
	instr_edit_end(s,false)
	s.touching = false
	clear(&s.override_index)
	clear(&s.marks)
	clear(&s.objects)
	s.assembly, s.editing_note, s.editing_color, s.material_open = false,false,false,false
	s.board.moving = .None
	clear(&s.views)
	clear(&s.steps)
	clear(&s.overrides)
	clear(&s.selected)
	clear(&s.before)
	s.active, s.anchor, s.pages, s.prefix, s.next_id = 0, 0, 0, 0, 0
	s.changed, s.dragging = false, false
	s.draft_camera,s.draft_before = {},{}
	s.generation = 0
}

instr_prepare :: proc(app: ^App_State, snap: ^Render_Snapshot) {
	s := &app.instr
	if snap == nil || s.generation == snap.generation { return }
	m := &snap.model
	resize(&s.keys, len(m.bodies))
	resize(&s.plates, len(m.bodies))
	for b, i in m.bodies {
		s.plates[i] = {}
		key := hash_bytes_simd(transmute([]u8)brep_body_name(m,i))
		node := b.node_idx
		for depth := 0; int(node) < len(m.nodes) && depth < len(m.nodes); depth += 1 {
			key = hash_bytes_simd(transmute([]u8)brep_node_name(m,int(node)),key)
			node = m.nodes[node].parent_node
		}
		if int(b.component_idx) < len(m.components) {
			key = hash_bytes_simd(transmute([]u8)brep_component_token(m,int(b.component_idx)), key)
		}
		s.keys[i] = key
		if i < len(snap.plate_frames) { s.plates[i] = snap.plate_frames[i] }
		else if int(b.component_idx) < len(snap.comp_analysis) { s.plates[i] = instr_plate_frame(m,b,snap.comp_analysis[b.component_idx]) }
	}
	s.generation = snap.generation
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

// Construction order follows the contiguous groups in views. IDs and world positions stay stable.
Instr_Step_Range :: struct { first, count, order: int }
Instr_Number :: struct { step, suffix: int }

instr_index_steps :: proc(s: ^Instr_State) {
	clear(&s.steps)
	for &v,i in s.views {
		if group,ok := s.steps[v.step]; ok {
			group.count += 1
			s.steps[v.step] = group
		} else { s.steps[v.step] = {i,1,len(s.steps)+1} }
	}
}

instr_number :: proc(s: ^Instr_State, i: int) -> Instr_Number {
	g := s.steps[s.views[i].step]
	return {g.order,g.count > 1 ? i-g.first+1 : 0}
}

instr_number_text :: proc(n: Instr_Number) -> string {
	buf: [16]u8
	start := len(buf)
	for k := n.suffix; k > 0; k = (k-1)/26 {
		start -= 1
		buf[start] = u8('a'+(k-1)%26)
	}
	return fmt.tprintf("%d%s",n.step,string(buf[start:]))
}

instr_select :: proc(s: ^Instr_State, index: int, add, span: bool) {
	clear(&s.marks)
	if index < 0 || index >= len(s.views) { return }
	s.assembly = false
	resize(&s.selected, len(s.views))
	if span {
		for &v, i in s.selected { v = i >= min(index,s.anchor) && i <= max(index,s.anchor) }
	} else {
		s.anchor = index
		if add && s.selected[index] {
			for v, i in s.selected {
				if v && i != index {
					s.selected[index] = false
					if index == s.active { s.active = i }
					return
				}
			}
		}
		if !add { for &v in s.selected { v = false } }
		s.selected[index] = true
	}
	s.active = index
}

instr_tiles :: proc(app: ^App_State, p: ^Render_Scene_Params) {
	s := &app.instr
	c := &s.board
	if c.zoom <= 0 || rect_width(c.rect) <= 0 || rect_height(c.rect) <= 0 { return }
	p.canvas = c.rect
	p.grid = {c.rect.x0+c.pan.x,c.rect.y0+c.pan.y,20*c.zoom}
	for p.grid.z < 10 { p.grid.z *= 2 }
	for p.grid.z > 28 { p.grid.z *= 0.5 }
	p.paper = make([]Rect,len(s.objects),context.temp_allocator)
	n := 0
	for o,i in s.objects {
		if o.kind != .Page { continue }
		pt := o.pos
		if c.moving == .Object && c.object == i { pt += Vec2_f64{f64(c.delta.x),f64(c.delta.y)} }
		size := instr_paper(o.format)
		r := rect_intersect(c.rect,instr_position(c,pt,{f32(size.x),f32(size.y)}))
		if rect_width(r) > 0 && rect_height(r) > 0 { p.paper[n] = r; n += 1 }
	}
	p.paper = p.paper[:n]
	if len(c.bounds) != len(s.views) { return }
	out := make([]Instr_Tile,len(c.bounds),context.temp_allocator)
	count := 0
	for area,i in c.bounds {
		clip := rect_intersect(c.rect,area)
		if rect_width(clip) < 1 || rect_height(clip) < 1 { continue }
		if rect_width(area) <= 0 || rect_height(area) <= 0 { continue }

		out[count] = instr_tile(app,i,area,true)
		count += 1
	}
	p.tiles = out[:count]
}

instr_tile :: proc(app: ^App_State, index: int, area: Rect, preview := false) -> Instr_Tile {
	p := Render_Scene_Params{curr_snap=app_get_snapshot(app),curr_body_flags=make([]u32,len(app.instr.keys),context.temp_allocator)}
	instr_render(app,&p,index,preview)
	return {area,p.cam,p.poses,p.curr_body_flags}
}

instr_draft :: proc(s: ^Instr_State) -> bool {
	return s.assembly || len(s.views) == 0
}

// ID zero owns the unpublished pose and camera. Canvas selection is retained
// independently of the assembly camera.
instr_work_view :: proc(app: ^App_State) -> Instr_View {
	s := &app.instr
	if !instr_draft(s) && len(s.views) > 0 { return s.views[s.active] }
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
	if view.roll != 0 { camera_free_orbit(&cam,0,0,f32(view.roll)) }
	if view.id != 0 && rect_width(area) > 1 && rect_height(area) > 1 {
		height := max(f32(1),rect_height(instr_frame_rect(view,area)))
		cam.distance = camera_ortho_half_height(cam)*rect_height(area)/(0.42*height)
	}
	return cam
}

instr_render :: proc(app: ^App_State, p: ^Render_Scene_Params, index := -1, preview := true) {
	s := &app.instr
	instr_prepare(app, p.curr_snap)
	view := index < 0 ? instr_work_view(app) : s.views[index]
	p.cam,p.prev_snap = instr_viewport_camera(view,index < 0 ? p.design_rect : Rect{}),nil
	p.selected_face, p.hovered_face = max(u32), max(u32)
	if index < 0 && s.edit.picking_normal { p.hovered_face = s.edit.face }
	p.plates = s.plates[:]
	p.poses = make([]Instr_Pose_GPU,len(s.keys),context.temp_allocator)
	tint: u32
	live := false
	if preview && s.editing_color && (index < 0 || !instr_draft(s) && s.selected[index]) {
		tint,live = instr_color(ui_text_input_str(&s.note))
	}
	for key, i in s.keys {
		if brep_body_is_flat_only(&p.curr_snap.model,u32(i)) {
			p.curr_body_flags[i] = BODY_FLAG_HIDDEN
			continue
		}
		pose := &p.poses[i]
		pose.rotation.w = 1
		o,_ := instr_override(s,view.id,key)
		if o.rotation != 0 || o.move != {} || o.stretch != {} {
			b := p.curr_snap.body_fit[i].fit
			for j in 0 ..< 3 {
				pose.pivot[j] = f32((b.min[j]+b.max[j])*0.5)
				pose.offset[j] += f32(o.move[j])
			}
			if q := o.rotation; q != 0 { pose.rotation = {f32(q.x),f32(q.y),f32(q.z),f32(q.w)} }
		if o.stretch != {} {
			for j in 0 ..< 3 {
				pose.sx[j],pose.sy[j],pose.sz[j] = f32(o.stretch[0][j]),f32(o.stretch[1][j]),f32(o.stretch[2][j])
			}
		}
		}
		if live && app.selected_parts[i] { o.color = tint }
		p.curr_body_flags[i] = o.visibility & (BODY_FLAG_HIDDEN | 1024)
		// Both spare W lanes hold exact integers. Keep CPU and GPU pose stride unchanged.
		pose.offset.w = f32(o.color & 0xffffff)
		pose.pivot.w = f32(u32(o.material) | (o.color != 0 ? u32(8) : 0))
		// Separate edge selection from Arrange's full-surface selection mask.
		if index < 0 && app.selected_parts[i] { p.curr_body_flags[i] |= 2048 }
	}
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
	key := s.keys[i]
	if instr_draft(s) {
		o,_ := instr_override(s,0,key)
		return o.visibility != BODY_FLAG_HIDDEN
	}
	v := s.views[s.active]
	o,_ := instr_override(s,v.id,key)
	return o.visibility != BODY_FLAG_HIDDEN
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
	related := action != .Visible && action != .Invert
	if related {
		for i in 0 ..< len(s.keys) {
			if !app.selected_parts[i] || !instr_visible(s,snap,i) { continue }
			if id := group(s,snap,action,hosts,i); id != FLAT_ITEM_NONE { groups[id] = true }
		}
		if len(groups) == 0 { app_set_status(app,"No matching %v data for selected parts",action); return false }
	}
	app.selected_face = max(u32)
	for i in 0 ..< len(s.keys) {
		yes := instr_visible(s,snap,i)
		if action == .Invert { yes = yes && !app.selected_parts[i] }
		if related { yes = yes && (app.selected_parts[i] || groups[group(s,snap,action,hosts,i)]) }
		app.selected_parts[i] = yes
	}
	app_set_status(app,"Selected %d visible parts",app_selected_part_count(app))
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
	s := &app.instr
	s.changed = false
	snap := app_get_snapshot(app)
	if snap == nil { app_set_status(app,"Load an assembly first"); return false }
	instr_prepare(app,snap)
	if s.dragging && c.action != .Finish && c.action != .Cancel && c.action != .Orbit && c.action != .Turntable && c.action != .Pan && c.action != .Zoom { return false }
	if s.edit.mode != .None && c.action != .Cancel_Edit && c.action != .Accept_Edit && c.action != .Detect_Joints { return false }
	switch c.action {
	case .Tree_Select, .Tree_Toggle:
		ids := make([dynamic]u32,context.temp_allocator)
		if len(snap.model.nodes) > 0 {
			if int(c.id) >= len(snap.model.nodes) { return false }
			app_collect_node_subtree_bodies(app,&snap.model,c.id,false,&ids)
		} else if int(c.id) < len(s.keys) { append(&ids,c.id) }
		if len(ids) == 0 { return false }
		if c.action == .Tree_Select {
			if !c.add && !c.span { app_clear_part_selection(app) }
			select_all := !c.add
			for id in ids { if !app.selected_parts[id] { select_all = true } }
			for id in ids { app.selected_parts[id] = select_all }
			app_update_selected_face_from_parts(app)
			return true
		}
		// Eye clicks leave the occurrence selection untouched.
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
	case .Visible, .Invert, .Deselect, .Same_Component, .Same_Thickness, .Same_Sheet:
		return instr_selection(app,snap,c.action)
	case .Detect_Joints: return joint_detect(app,JOINT_DEFAULT_CLEARANCE,true)
	case .Normal, .Reverse_Normal, .Joint_Offset:
		move := c
		move.action,move.mode = .Transform,.Move
		move.axis = c.action == .Normal ? 4 : c.action == .Reverse_Normal ? 5 : 6
		return instr_transform(app,move)
	case .Start_Edit: return instr_edit_begin(app,c)
	case .Transform: return instr_transform(app,c)
	case .Accept_Edit, .Cancel_Edit:
		if s.edit.mode == .None { return false }
		s.changed = c.action == .Accept_Edit && s.edit.valid && s.edit.modified
		instr_edit_end(s,s.changed)
	case .Reset_Pose, .Reset_Position, .Reset_Rotation, .Reset_Scale:
		return instr_transform(app,Cmd_Instr{mode=.Reset,action=c.action})
	case .Assembly:
		clear(&s.marks)
		for i := len(s.overrides)-1; i >= 0; i -= 1 {
			if s.overrides[i].view == 0 { instr_drop_override(s,i); s.changed = true }
		}
		s.assembly = true
		s.draft_camera = app.camera
	case .New_Step, .Duplicate:
		v := instr_work_view(app)
		at := len(s.views)
		if v.id != 0 {
			group := s.steps[v.step]
			at = c.action == .Duplicate ? s.active+1 : group.first+group.count
		}
		s.next_id += 1
		source := v.id
		v.id,v.page,v.square = s.next_id,0,1
		if c.action == .New_Step || source == 0 { v.step = v.id }
		v.pos = instr_free_position(s,v)
		for i in 0 ..< len(s.overrides) {
			o := s.overrides[i]
			if o.view == source { o.view = v.id; instr_append_override(s,o) }
		}
		append(&s.views,Instr_View{})
		copy(s.views[at+1:],s.views[at:len(s.views)-1])
		s.views[at] = v
		instr_index_steps(s)
		instr_select(s,at,false,false)
		r := instr_position(&s.board,v.pos,instr_size(v))
		if s.board.zoom > 0 && !rect_contains(s.board.rect,rect_center(r)) {
			s.board.pan += rect_center(s.board.rect)-rect_center(r)
		}
		s.changed = true
	case .Cycle:
		if len(s.views) == 0 { return false }
		inc := c.delta.x < 0 ? -1 : 1
		for j in 1 ..< len(s.views) {
			i := (s.active+inc*j+len(s.views))%len(s.views)
			if s.selected[i] { s.active,s.assembly = i,false; return true }
		}
		instr_select(s,clamp(s.active+inc,0,len(s.views)-1),false,false)
	case .Select_Object:
		idx := int(c.id)
		if idx >= len(s.objects) { return false }
		if !c.add { clear(&s.marks) }
		for mark,i in s.marks {
			if mark == idx { unordered_remove(&s.marks,i); return true }
		}
		append(&s.marks,idx)
	case .Select:
		clear(&s.marks)
		for v,i in s.views {
			if v.id != c.id { continue }
			s.assembly = false
			if c.keep && s.selected[i] && !c.add && !c.span { s.active = i; return true }
			instr_select(s,i,c.add,c.span)
			return true
		}

		return false
	case .All:
		clear(&s.marks)
		s.assembly = false
		for &x in s.selected { x = true }
	case .Select_Only, .Select_Siblings, .Remove_View, .Earlier, .Later, .Merge_Next:
		if len(s.views) == 0 { return false }
		v := s.views[s.active]
		g := s.steps[v.step]
		end := g.first+g.count
		at := s.active
		#partial switch c.action {
		case .Select_Only, .Select_Siblings:
			instr_select(s,at,false,false)
			if c.action == .Select_Siblings { for i in g.first ..< end { s.selected[i] = true } }
			return true
		case .Remove_View:
			if g.count <= 1 { return false }
			for i := len(s.overrides)-1; i >= 0; i -= 1 {
				if s.overrides[i].view == v.id { instr_drop_override(s,i) }
			}
			ordered_remove(&s.views,at)
			at = min(at,end-2)
		case .Earlier, .Later:
			if (c.action == .Earlier && g.first == 0) || (c.action == .Later && end == len(s.views)) { return false }
			tmp := make([]Instr_View,g.count,context.temp_allocator)
			copy(tmp,s.views[g.first:end])
			if c.action == .Earlier {
				prev := s.steps[s.views[g.first-1].step]
				copy(s.views[prev.first+g.count:end],s.views[prev.first:g.first])
				copy(s.views[prev.first:],tmp)
				at -= prev.count
			} else {
				next := s.steps[s.views[end].step]
				copy(s.views[g.first:],s.views[end:end+next.count])
				copy(s.views[g.first+next.count:],tmp)
				at += next.count
			}
		case .Merge_Next:
			if end == len(s.views) { return false }
			other := s.views[end].step
			for &view in s.views { if view.step == other { view.step = v.step } }
		}
		instr_index_steps(s)
		instr_select(s,at,false,false)
		s.changed = true
	case .Fit: instr_canvas_fit(s)
	case .Box:
		found := false
		for v,i in s.views {
			r := rect_intersect(c.area,instr_position(&s.board,v.pos,instr_size(v)))
			if rect_width(r) > 0 && rect_height(r) > 0 {
				if !found { instr_select(s,i,false,false); found = true }
				s.selected[i] = true
			}
		}
	case .Move:
		for &v,i in s.views {
			if !s.selected[i] { continue }
			v.pos += Vec2_f64{f64(c.delta.x),f64(c.delta.y)}
			v.page = instr_host(s,v.pos+instr_half(v))
			s.changed = true
		}
	case .Move_Object:
		if int(c.id) >= len(s.objects) { return false }
		o := &s.objects[c.id]
		d := Vec2_f64{f64(c.delta.x),f64(c.delta.y)}
		o.pos += d
		if o.kind == .Page {
			for &v in s.views { if v.page == o.page { v.pos += d } }
			for &child in s.objects { if child.kind != .Page && child.page == o.page { child.pos += d } }
		} else { o.page = instr_host(s,o.pos+instr_object_half(o^)) }
		s.changed = true
	case .Arrow, .Note:
		pt := Vec2_f64{f64(c.delta.x),f64(c.delta.y)}
		o := Instr_Object{pos=pt,kind=c.action == .Note ? .Note : .Arrow,page=instr_host(s,pt+Vec2_f64{48,12})}
		if len(c.text) > len(o.text) { return false }
		copy(o.text[:],transmute([]u8)c.text)
		append(&s.objects,o)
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
		return instr_preflight(app,false)
	case .Add_Page:
		instr_add_page(s,{f64(c.delta.x),f64(c.delta.y)})
	case .Page_Format, .Layout_Lock, .Reflow:
		return instr_layout(app,c)
	case .Place:
		if s.assembly { app_set_status(app,"Select a saved view on Canvas first"); return false }
		if c.id != 0 { return instr_layout(app,c) }
		for &v,i in s.views {
			if s.selected[i] && v.page != 0 { v.page,s.changed = 0,true }
		}
	case .Paginate:
		slot := 0
		right := f64(0)
		for o in s.objects { if o.kind == .Page { right = max(right,o.pos.x+instr_paper(o.format).x+52) } }
		for &v in s.views {
			if v.page != 0 { continue }
			if slot%4 == 0 { instr_add_page(s,{right+f64((slot/4)%2)*452,f64(slot/8)*262}) }
			instr_cell(s.objects[len(s.objects)-1],.Four,slot%4,&v)
			slot += 1
		}
		if slot > 0 { instr_canvas_fit(s) }
	case .Begin_Note, .Begin_Color:
		s.editing_note,s.editing_color,s.material_open = c.action == .Begin_Note,c.action == .Begin_Color,false
		s.note_target = -1
		label := c.text
		if c.action == .Begin_Note && c.keep {
			if int(c.id) >= len(s.objects) || s.objects[c.id].kind != .Note { s.editing_note = false; return false }
			s.note_target = int(c.id)
			o := &s.objects[c.id]
			n := 0
			for n < len(o.text) && o.text[n] != 0 { n += 1 }
			label = string(o.text[:n])
		}
		ui_text_input_set(&s.note,label)
		s.note.mark = 0
	case .Hide, .Show, .Ghost, .Reset, .Color, .Material, .Reset_Appearance, .Isolate, .Show_All:
		if c.action == .Isolate && app_selected_part_count(app) == 0 { return true }
		color,valid := instr_color(c.text)
		if c.action == .Color && !valid { return false }
		if c.action == .Material && c.id > u32(Instr_Material.Metal) { return false }
		draft := instr_draft(s)
		for i in 0 ..< (draft ? 1 : len(s.views)) {
			if !draft && !s.selected[i] { continue }
			v := draft ? instr_work_view(app) : s.views[i]
			for key,j in s.keys {
				if brep_body_is_flat_only(&snap.model,u32(j)) { continue }
				if c.action == .Isolate {
					if app.selected_parts[j] { continue }
				} else if c.action != .Show_All && !app.selected_parts[j] { continue }
				old,k := instr_override(s,v.id,key)
				o := old
				#partial switch c.action {
				case .Hide, .Isolate: o.visibility = BODY_FLAG_HIDDEN
				case .Show_All: o.visibility = 0
				case .Show: o.visibility = 1
				case .Ghost: o.visibility = 1024
				case .Reset: o.visibility = 0
				case .Color: o.color = color
				case .Material: o.material = Instr_Material(c.id)
				case .Reset_Appearance: o.color,o.material = 0,.Auto
				}
				if old == o { continue }
				if k < 0 { instr_append_override(s,o) }
				else if instr_empty_override(o) { instr_drop_override(s,k) }
				else { s.overrides[k] = o }
				s.changed = true
			}
		}
	case .Begin:
		if instr_draft(s) {
			s.draft_before = instr_work_view(app).camera
			s.dragging = true
			return true
		}
		resize(&s.before,len(s.views))
		for v,i in s.views { s.before[i] = v.camera }
		s.dragging = true
	case .Finish, .Cancel:
		if !s.dragging { return false }
		if c.action == .Cancel { app.design_orbiting,app.design_panning = false,false }
		if instr_draft(s) {
			if c.action == .Cancel { s.draft_camera = s.draft_before }
			s.changed = instr_work_view(app).camera != s.draft_before
			s.dragging,s.touching = false,false
			return true
		}
		for &v,i in s.views {
			if c.action == .Cancel { v.camera = s.before[i] }
			if v.camera != s.before[i] { s.changed = true }
		}
		s.dragging,s.touching = false,false
	case .Match, .Match_Framing, .Match_Camera, .Reset_Roll, .Front, .Right, .Top, .Isometric, .Reverse,
	     .Frame, .Orbit, .Turntable, .Pan, .Zoom:
		draft := instr_draft(s)
		if draft && (c.action == .Match || c.action == .Match_Framing || c.action == .Match_Camera) {
			app_set_status(app,"Select saved views on Canvas to match cameras")
			return false
		}
		work := instr_work_view(app)
		ref := work.camera
		for i in 0 ..< (draft ? 1 : len(s.views)) {
			if !draft && !s.selected[i] { continue }
			v := draft ? &work : &s.views[i]
			cam := &v.camera
			old := cam^
			#partial switch c.action {
			case .Match:
				cam^ = ref
				cam.target, cam.distance = old.target, old.distance
			case .Match_Framing: cam.target,cam.distance = ref.target,ref.distance
			case .Match_Camera: cam^ = ref
			case .Frame: instr_frame(app,snap,v)
			case .Reverse: camera_free_orbit(cam,math.PI,0)
			case .Reset_Roll, .Front, .Right, .Top, .Isometric:
				_,_,fwd := camera_basis(old)
				cam.has_basis = false
				#partial switch c.action {
				case .Front: cam.yaw,cam.pitch = -math.PI/2,0
				case .Right: cam.yaw,cam.pitch = 0,0
				case .Top: cam.yaw,cam.pitch = -math.PI/2,math.PI/2
				case .Isometric: cam.yaw,cam.pitch = -math.PI/4,math.asin(f32(1/math.sqrt(f64(3))))
				case .Reset_Roll:
					cam.yaw = math.atan2(-fwd.y,-fwd.x)
					cam.pitch = math.asin(clamp_f32(-fwd.z,-1,1))
				}
			case .Orbit: camera_free_orbit(cam,c.delta.x,c.delta.y,c.delta.z)
			case .Turntable: camera_turntable(cam,c.delta.x,c.delta.y)
			case .Pan:
				display := instr_viewport_camera(v^,app.ui.design_rect)
				right,up,_ := camera_basis(display)
				cam.target += (up*c.delta.y-right*c.delta.x)*(2*camera_ortho_half_height(display))
			case .Zoom: cam.distance = clamp_f32(cam.distance*math.pow(f32(0.88),c.delta.x),1,50000)
			}
			if draft { s.draft_camera = cam^ }
			if !s.dragging && old != cam^ { s.changed = true }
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
}
#assert(8+size_of(Instr_Record) <= INLINE_BODY_FLAGS/8)

instr_verify :: proc(s: ^Instr_State) -> bool {
	valid_xy :: proc(p: Vec2_f64) -> bool {
		return math.abs(p.x) <= max(f64) && math.abs(p.y) <= max(f64)
	}
	pages: u32
	for &o in s.objects {
		if !valid_xy(o.pos) || o.page > s.pages { return false }
		if o.kind == .Page {
			pages += 1
			if o.page != pages || o.format > .Letter_Portrait || o.grid > .Six { return false }
		} else if o.kind != .Note && o.kind != .Arrow { return false }
	}
	if pages != s.pages || len(s.selected) != len(s.views) { return false }
	if len(s.views) > 0 && (s.active < 0 || s.active >= len(s.views) || !s.selected[s.active]) { return false }
	for &v,i in s.views {
		if v.square > 1 || !valid_xy(v.pos) || v.page > pages || v.id == 0 || v.id > s.next_id || v.step == 0 || v.step > s.next_id { return false }
		g := s.steps[v.step]
		if i < g.first || i >= g.first+g.count || g.order < 1 { return false }
		if !(v.camera.distance > 0 && v.camera.distance <= max(f32)) { return false }
		for x in v.camera.target { if !(math.abs(x) <= max(f32)) { return false } }
		for &other in s.views[:i] { if other.id == v.id { return false } }
	}
	for &o,i in s.overrides {
		if o.material > .Metal || (o.color != 0 && (o.color >> 24) != 1) { return false }
		if o.visibility != 0 && o.visibility != 1 && o.visibility != 1024 && o.visibility != BODY_FLAG_HIDDEN { return false }
		found := o.view == 0
		for x in o.move { if !(math.abs(x) <= max(f64)) { return false } }
		if !instr_valid_stretch(o) { return false }
		for &v in s.views { if v.id == o.view { found = true; break } }
		if !found { return false }
		if k,ok := s.override_index[{o.key,u64(o.view)}]; !ok || k != i { return false }
	}
	return true
}

instr_capture :: proc(app: ^App_State, meta: ^Version_Meta) {
	s := &app.instr
	if s.next_id == 0 && len(s.objects) == 0 && len(s.overrides) == 0 && s.draft_camera.distance == 0 { return }
	views,overrides := s.views[:],s.overrides[:]
	objects := s.objects[:]
	if s.edit.mode != .None { views,overrides,objects = s.edit.views,s.edit.overrides,s.edit.objects }
	sp := &app.vector_space.str_pool
	rec := Instr_Record{
		magic = 0x37534e49, next_id = s.next_id, pages = s.pages, finalized = s.assembly ? 2 : 0,
		draft_camera = s.draft_camera,
		objects = str_pool_intern(sp,string(mem.slice_to_bytes(objects))),
		views = str_pool_intern(sp,string(mem.slice_to_bytes(views))),
		overrides = str_pool_intern(sp,string(mem.slice_to_bytes(overrides))),
	}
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

instr_restore :: proc(app: ^App_State, meta: ^Version_Meta) {
	s := &app.instr
	was_assembly,old_count := s.assembly,len(s.views)
	active: u32
	ids: []u32
	if app.restoring_undo && len(s.views) > 0 {
		active = s.views[s.active].id
		ids = make([]u32,len(s.views),context.temp_allocator)
		for v,i in s.views { if s.selected[i] { ids[i] = v.id } }
	}
	instr_clear(s)

	// A previous project's canvas pan can leave the restored selection offscreen.
	if !app.restoring_undo {
		s.board = {}
		clear(&s.collapsed)
		s.selection_generation = 0
	}
	if meta.external_masks == 0 { return }
	rec: Instr_Record
	mem.copy(&rec,&meta.selected_bits[8],size_of(rec))
	if rec.magic != 0x31534e49 && rec.magic != 0x32534e49 && rec.magic != 0x33534e49 && rec.magic != 0x34534e49 && rec.magic != 0x35534e49 && rec.magic != 0x36534e49 && rec.magic != 0x37534e49 { return }
	sp := &app.vector_space.str_pool
	if rec.magic < 0x33534e49 {
		old := make([dynamic]Instr_View_V2,context.temp_allocator)
		if !instr_read_array(sp,rec.views,&old) { return }
		for v in old { append(&s.views,Instr_View{camera=v.camera,id=v.id,step=v.step,page=v.page,pos=v.pos}) }
	} else if rec.magic < 0x36534e49 {
		old := make([dynamic]Instr_View_V5,context.temp_allocator)
		if !instr_read_array(sp,rec.views,&old) { return }
		for v in old {
			append(&s.views,Instr_View{camera=v.camera,id=v.id,step=v.step,page=v.page,pos=v.pos,scale=v.scale,roll=v.roll})
		}
	} else if !instr_read_array(sp,rec.views,&s.views) { return }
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
	} else if !instr_read_array(sp,rec.overrides,&s.overrides) { instr_clear(s); return }
	if rec.magic >= 0x34534e49 {
		if !instr_read_array(sp,rec.objects,&s.objects) { instr_clear(s); return }
	} else if rec.magic == 0x33534e49 {
		old := make([dynamic]Instr_Object_V3,context.temp_allocator)
		if !instr_read_array(sp,rec.objects,&old) { instr_clear(s); return }
		for o in old { append(&s.objects,Instr_Object{pos=o.pos,kind=o.kind,page=o.page,text=o.text,scale=o.scale,angle=o.angle}) }
	} else {
		old := make([dynamic]Instr_Object_V2,context.temp_allocator)
		if !instr_read_array(sp,rec.objects,&old) { instr_clear(s); return }
		for o in old { append(&s.objects,Instr_Object{pos=o.pos,kind=o.kind,page=o.page,text=o.text}) }
	}
	for o,i in s.overrides { s.override_index[{o.key,u64(o.view)}] = i }
	s.next_id,s.pages = rec.next_id,rec.pages
	if rec.magic >= 0x35534e49 && rec.draft_camera.distance > 0 { s.draft_camera = rec.draft_camera }
	else if len(s.views) > 0 { s.draft_camera = s.views[0].camera }
	instr_index_steps(s)
	if rec.magic < 0x36534e49 {
		legacy := make([dynamic]Instr_Part,context.temp_allocator)
		if !instr_read_array(sp,rec.parts,&legacy) { instr_clear(s); return }
		for v in s.views {
			for part in legacy {
				o,k := instr_override(s,v.id,part.key)
				if s.steps[part.step].order > s.steps[v.step].order { o.visibility = BODY_FLAG_HIDDEN }
				if part.step == v.step { o.move += part.offset }
				if k >= 0 { s.overrides[k] = o }
				else if !instr_empty_override(o) { instr_append_override(s,o) }
			}
		}
	}
	if len(s.views) == 0 { return }
	resize(&s.selected,len(s.views))
	found := false
	for v,i in s.views {
		s.selected[i] = false
		for id in ids {
			if id == 0 || v.id != id { continue }
			s.selected[i] = true
			if !found || active == id { s.active,s.anchor = i,i }
			found = true
			break
		}
	}
	if !found {
		at := 0
		if rec.magic >= 0x35534e49 {
			for v,i in s.views { if v.id == rec.active_id { at = i; break } }
		}
		instr_select(s,at,false,false)
	}
	s.assembly = rec.finalized == 2
	// Camera undo must keep the user on the illustration they just edited.
	if found && old_count == len(s.views) { s.assembly = was_assembly }
}

instr_free_position :: proc(s: ^Instr_State, view: Instr_View) -> Vec2_f64 {
	half := instr_half(view)
	base := instr_center(s,instr_size(view))
	pt := Vec2_f64{f64(base.x),f64(base.y)}
	if s.board.zoom <= 0 { pt = {} }
	if len(s.views) > 0 {
		src := s.views[s.active]
		pt = src.pos+Vec2_f64{2*instr_half(src).x+24,0}
	}
	for v in s.views {
		h := instr_half(v)
		if pt.y < v.pos.y+2*h.y && pt.y+2*half.y > v.pos.y && pt.x < v.pos.x+2*h.x && pt.x+2*half.x > v.pos.x {
			pt.x = v.pos.x+2*h.x+24
		}
	}
	return pt
}

instr_center :: proc(s: ^Instr_State, size: Vec2) -> Vec3 {
	c := &s.board
	pt := (Vec2{rect_width(c.rect),rect_height(c.rect)}*0.5-c.pan)/max(c.zoom,0.04)-size*0.5
	return {pt.x,pt.y,0}
}

instr_panel :: proc(app: ^App_State, panel: u32) {
	ui, s := &app.ui, &app.instr
	box := ui_make_box(ui,fmt.tprintf("###instr_%d",panel),{.Clip,.Scroll_Y,.Allow_Overflow_Y})
	box.pref_size = {ui_pct(1,0),ui_pct(1,0)}
	box.padding, box.gap = {10,10}, 6
	box.child_layout_axis = .Y
	ui_push_parent(ui,box)
	defer ui_pop_parent(ui)
	defer _ = ui_signal_from_box(ui,box)
	if ui.input.focus_lost || (ui.input.mouse_left_dn && !rect_contains(box.rect,ui.input.mouse_pos)) {
		s.editing_color,s.material_open,s.editing_note = false,false,false
	}
	if s.editing_note {
		ui_section_header(ui,"note_prop","NOTE","",.Tag)
		_ = ui_text_input_box(ui,"instr_note",&s.note,"","Type text, Tab to confirm","",true,ui_em(ui,1.9,1))
		return
	}
	if len(s.marks) == 1 {
		o := s.objects[s.marks[0]]
		if o.kind == .Page {
			ui_section_header(ui,"instr_paper","PAGE","")
			size := instr_paper(o.format)
			_ = ui_label(ui,fmt.tprintf("Page %d · %.1f × %.1f mm",o.page,size.x,size.y))
			_ = ui_label(ui,o.layout_locked ? "Layout locked" : "Layout unlocked",true)
			return
		}
	}
	views,parts := 0,app_selected_part_count(app)
	for sel in s.selected { if sel { views += 1 } }
	draft := instr_draft(s)
	ui_section_header(ui,fmt.tprintf("instr_scope_%d",panel),"SELECTION","",.Cube)
	scope := draft ? "Assembly" : fmt.tprintf("%d %s",views,views == 1 ? "view" : "views")
	if draft { views = 1 }
	_ = ui_label(ui,fmt.tprintf("%s   ·   %d %s###summary_%d",scope,parts,parts == 1 ? "part" : "parts",panel))
	if views == 0 || parts == 0 {
		_ = ui_label(ui,views == 0 ? "Create a step to style parts" : "Select parts in Step 3D",true)
		return
	}
	instr_prepare(app,app_get_snapshot(app))
	first: Instr_Override
	mixed_color,mixed_material := false,false
	count := 0
	for key,i in s.keys {
		if !app.selected_parts[i] { continue }
		for j in 0 ..< (draft ? 1 : len(s.views)) {
			if !draft && !s.selected[j] { continue }
			v := draft ? instr_work_view(app) : s.views[j]
			o,_ := instr_override(s,v.id,key)
			if count == 0 { first = o }
			mixed_color = mixed_color || first.color != o.color
			mixed_material = mixed_material || first.material != o.material
			count += 1
		}
	}
	if count != views*parts {
		_ = ui_label(ui,fmt.tprintf("%d of %d applicable",count,views*parts),true)
	}
	if count == 0 { return }
	ui_section_header(ui,fmt.tprintf("instr_style_%d",panel),"APPEARANCE","")
	property :: proc(ui: ^UI_State, panel: u32, name,value: string, swatch: u32, menu: bool) -> bool {
		row := ui_make_box(ui,fmt.tprintf("###appearance_%s_%d",name,panel),{.Clickable,.Clip,.Draw_Background,.Draw_Hot_Effects})
		row.pref_size = {ui_pct(1,0),ui_em(ui,1.85)}
		row.child_layout_axis = .X
		row.hot_bg_color = ui_theme_color(ui,.Button_Hot)
		row.hover_cursor = .Hand
		row.gap = 4
		ui_push_parent(ui,row)
		label := ui_label(ui,name,true,1.85)
		label.pref_size[0] = ui_em(ui,5,0.5)
		if swatch != 0 {
			well := ui_make_box(ui,fmt.tprintf("###well_%d",panel),{})
			well.pref_size = {ui_em(ui,1.1),ui_em(ui,1.85)}
			well.padding = {0,math.round(ui.font_size*0.375)}
			ui_push_parent(ui,well)
			square := ui_make_box(ui,fmt.tprintf("###sample_%d",panel),{.Draw_Background,.Draw_Border})
			square.pref_size = {ui_em(ui,1.1),ui_em(ui,1.1)}
			square.bg_color = pack_rgba8(u8(swatch>>16),u8(swatch>>8),u8(swatch),255)
			square.corner_radius = 2
			ui_pop_parent(ui)
		}
		field := ui_label(ui,fmt.tprintf("%s###value_%s_%d",value,name,panel),false,1.85)
		field.pref_size[0] = ui_fill()
		if menu { _ = ui_icon_box(ui,fmt.tprintf("###menu_%d",panel),.Chevron_Down,ui_theme_color(ui,.Text_Muted)) }
		ui_pop_parent(ui)
		return ui_signal_from_box(ui,row).clicked
	}
	color := mixed_color ? "Mixed" : first.color == 0 ? "Auto" : fmt.tprintf("#%06X",first.color & 0xffffff)
	if s.editing_color {
		_ = ui_text_input_box(ui,"instr_color",&s.note,"Color  ","#RRGGBB or Auto","",true,ui_em(ui,1.85))
		// Publication inks are independent of the application theme.
		inks := [?]string{"272B36","F7F5EF","D24D32","E8A22E","329672","3085B2","7855A6"}
		strip := ui_make_box(ui,fmt.tprintf("###inks_%d",panel),{})
		strip.pref_size = {ui_pct(1,0),ui_em(ui,1.45)}
		strip.child_layout_axis,strip.gap = .X,4
		ui_push_parent(ui,strip)
		for ink,i in inks {
			chip := ui_make_box(ui,fmt.tprintf("###ink_%d_%d",panel,i),{.Clickable,.Draw_Background,.Draw_Border})
			chip.pref_size = {ui_pct(1.0/len(inks),0),ui_em(ui,1.45)}
			value,_ := instr_color(ink)
			chip.bg_color = pack_rgba8(u8(value>>16),u8(value>>8),u8(value),255)
			chip.corner_radius,chip.hover_cursor = 3,.Hand
			sig := ui_signal_from_box(ui,chip)
			if sig.hovering { chip.border_color = ui_theme_color(ui,.Text) }
			if sig.clicked {
				app_push_command(app,Cmd_Instr{action=.Color,text=ink})
				s.editing_color = false
			}
		}
		ui_pop_parent(ui)
		if ui_list_item(ui,"Use material color###auto_color",false).clicked {
			app_push_command(app,Cmd_Instr{action=.Color,text="Auto"})
			s.editing_color = false
		}
	} else if property(ui,panel,"Color",color,mixed_color ? 0 : first.color,false) {
		app_push_command(app,Cmd_Instr{action=.Begin_Color,text=mixed_color ? "" : color})
	}
	if property(ui,panel,"Material",mixed_material ? "Mixed" : fmt.tprintf("%v",first.material),0,true) {
		s.material_open = !s.material_open
		s.editing_color = false
	}
	if s.material_open {
		for m in Instr_Material {
			if ui_list_item(ui,fmt.tprintf("%v###material_%d_%d",m,panel,u32(m)),!mixed_material && m == first.material).clicked {
				app_push_command(app,Cmd_Instr{action=.Material,id=u32(m)})
				s.material_open = false
			}
		}
	}
}

instr_canvas_active :: proc(app: ^App_State, node: ^Panel_Node, mouse: Vec2) -> bool {
	if rect_contains(app.instr.board.rect,mouse) { return true }
	if app.ui.has_design_rect && rect_contains(app.ui.design_rect,mouse) { return false }
	return node != nil && node.tab_count > 0 && node.tabs[node.selected_tab].kind == .Instructions_Canvas
}

instr_key :: proc(app: ^App_State, ev: UI_Key_Event, node: ^Panel_Node, mouse: Vec2) -> bool {
	s := &app.instr
	if ev.vk == VK_ESCAPE {
		s.material_open = false
		s.board.moving = .None
		s.prefix = 0
		if s.dragging { app_push_command(app,Cmd_Instr{action=.Cancel}) }
		return true
	}
	cmd: Cmd_Instr
	canvas := instr_canvas_active(app,node,mouse)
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
	if ev.shift && !ev.ctrl && ev.vk == 'E' {
		s.prefix = 0
		app_push_command(app,Cmd_Instr{action=.New_Step})
		return true
	}
	if s.prefix != 0 {
		prefix := s.prefix
		s.prefix = 0
		if prefix == 'G' {
			switch ev.vk {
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
			case 'R': cmd.action = .Reset
			case 'T': cmd.action = .Assembly
			case: return true
			}
		} else {
			switch ev.vk {
			case 'A': cmd.action = .Match
			case 'S': cmd.action = .Match_Framing
			case 'D': cmd.action = .Match_Camera
			case 'R': cmd.action = .Reset_Roll
			case '1': cmd.action = .Front
			case '2': cmd.action = .Right
			case '3': cmd.action = .Top
			case '4': cmd.action = .Isometric
			case '5': cmd.action = .Reverse
			case 'F': cmd.action = .Frame
			case: return true
			}
		}
	} else if ev.ctrl {
		if ev.vk != 'A' { return false }
		cmd.action = ev.shift ? .Invert : canvas ? .All : .Visible
	} else {
		switch ev.vk {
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
			cmd.action = ev.shift ? .Select_Siblings : .Select_Only
		case 'Q':
			if !canvas {
				app_push_command(app,Cmd_Open_Palette{kind=.Command,target_panel=app.panels.focused})
				return true
			}
			cmd.action = ev.shift ? .Paginate : .Add_Page
			cmd.delta = instr_center(s,{400,200})
		case 'T':
			cmd.action = .Duplicate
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
	local, plane, trackball, picking_normal, face_lock: bool,
	face: u32,
	guide_axes: [3]Vec3_f64,
	pivot, guide: Vec3_f64,
	individual, awaiting_joint: bool,
	preview_mm: f32,
	distance: f64,
	direction: Vec3_f64,
	joint: int,
	mode: Instr_Mode,
	canvas, valid, modified, hold, confirm: bool,
	axis: u32,
	start: Vec2,
	timer: Timer,
	input: UI_Text_Input,
	objects: []Instr_Object,
	views: []Instr_View,
	overrides: []Instr_Override,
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
instr_local_axes :: proc(snap: ^Render_Snapshot, idx: int) -> [3]Vec3_f64 {
	m := &snap.model
	body := m.bodies[idx]
	if int(body.component_idx) < len(snap.comp_analysis) {
		fid := snap.comp_analysis[body.component_idx].default_front_face
		if int(fid) < len(m.faces) && int(m.faces[fid].body_id) < len(m.bodies) {
			owner := m.bodies[m.faces[fid].body_id]
			if owner.face_count == body.face_count && fid >= owner.face_start && fid-owner.face_start < body.face_count {
				f := m.faces[body.face_start+(fid-owner.face_start)]
				if basis,ok := planar_basis_from_face(f); ok && f.surface_type == 0 { return {basis.u,basis.v,basis.n} }
			}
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
	if o.kind == .Page { return instr_paper(o.format)*0.5 }
	return Vec2_f64{48,12}*(o.scale == 0 ? 1 : o.scale)
}

instr_edit_restore :: proc(s: ^Instr_State) {
	copy(s.objects[:],s.edit.objects)
	copy(s.views[:],s.edit.views)
	for len(s.overrides) > len(s.edit.overrides) { instr_drop_override(s,len(s.overrides)-1) }
	copy(s.overrides[:],s.edit.overrides)
}

instr_edit_end :: proc(s: ^Instr_State, commit: bool) {
	e := &s.edit
	if e.mode == .None { return }
	if !commit { instr_edit_restore(s) }
	delete(e.objects,e.allocator)
	delete(e.views,e.allocator)
	delete(e.overrides,e.allocator)
	e^ = {}
}

instr_edit_begin :: proc(app: ^App_State, c: Cmd_Instr) -> bool {
	s := &app.instr
	if c.mode == .None || c.mode == .Reset { return false }
	count := 0
	if c.canvas && len(s.marks) > 0 {
		count = len(s.marks)
		for i in s.marks {
			if s.objects[i].kind == .Page && (c.mode == .Rotate || c.mode == .Spacing && count == 1) { return false }
		}
	} else if c.canvas {
		if !s.assembly { for yes in s.selected { if yes { count += 1 } } }
	} else { count = app_selected_part_count(app) }
	if count == 0 || (count == 1 && (c.mode == .Align || (!c.canvas && c.mode == .Spacing))) {
		app_set_status(app,"Select %s to %v",c.canvas ? "illustrations" : "parts",c.mode)
		return false
	}
	e := &s.edit
	e^ = {mode=c.mode,axis=c.axis,canvas=c.canvas,start={c.delta.x,c.delta.y},timer=timer_start(),hold=c.keep,
	      allocator=app.allocator,valid=true}
	e.objects = make([]Instr_Object,len(s.objects),app.allocator)
	copy(e.objects,s.objects[:])
	e.views = make([]Instr_View,len(s.views),app.allocator)
	e.overrides = make([]Instr_Override,len(s.overrides),app.allocator)
	copy(e.views,s.views[:])
	copy(e.overrides,s.overrides[:])
	s.board.moving = .None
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
	Target :: struct { idx, slot: int, pos, half: Vec3_f64, o: Instr_Override }
	draft := len(s.views) == 0 || s.assembly
	joint_dir := c.direction
	if c.axis == 6 && joint_dir == {} {
		axes,_,_ := instr_directions(app,snap)
		if int(c.id) >= len(axes) { return false }
		joint_dir = axes[c.id]
	}
	if c.axis == 4 || c.axis == 5 {
		for _,i in s.keys {
			if app.selected_parts[i] && s.plates[i].origin.w <= 0 {
				app_set_status(app,"No plate normal for this selection · use X, V or Z")
				return false
			}
		}
	}
	marks := c.canvas && len(s.marks) > 0
	count := marks ? len(s.marks) : c.canvas ? len(s.views) : len(s.keys)
	if c.canvas && !marks && c.mode == .Move {
		delta := c.axis == 2 ? Vec2_f64{0,d} : Vec2_f64{d,c.axis == 1 ? 0 : f64(c.delta.y)}
		// Read original positions directly during drag. Avoid restoring every camera per frame.
		original := s.views[:]
		if s.edit.mode == .Move { original = s.edit.views }
		for &v,i in s.views {
			if !s.selected[i] { continue }
			v.pos = original[i].pos+delta
			if s.pages > 0 { v.page = delta == {} ? original[i].page : instr_host(s,v.pos+instr_half(v)) }
			s.changed = delta != {}
		}
		return true
	}
	targets := make([]Target,count,context.temp_allocator)
	for vi in 0 ..< (c.canvas || draft ? 1 : len(s.views)) {
		view := instr_work_view(app)
		if !c.canvas && !draft {
			if !s.selected[vi] { continue }
			view = s.views[vi]
		}
		if view.roll != 0 { camera_free_orbit(&view.camera,0,0,f32(view.roll)) }
		right,up,fwd := camera_basis(view.camera)
		x := Vec3_f64{f64(right.x),f64(right.y),f64(right.z)}
		y := -Vec3_f64{f64(up.x),f64(up.y),f64(up.z)}
		z := Vec3_f64{f64(fwd.x),f64(fwd.y),f64(fwd.z)}
		if c.canvas || c.axis != 0 { x,y,z = {1,0,0},{0,1,0},{0,0,1} }
		dir := c.axis == 2 ? y : c.axis == 3 ? z : x
		if c.mode == .Rotate && (c.canvas || c.axis == 0) { dir = z }
		shift := c.axis == 0 ? x*d+y*f64(c.delta.y) : dir*d
		center: Vec3_f64
		lo,hi := f64(1e30),f64(-1e30)
		n := 0
		for i in 0 ..< count {
			t := Target{idx=i}
			if marks {
				t.idx = s.marks[i]
				o := s.objects[t.idx]
				h := instr_object_half(o)
				t.pos = {o.pos.x+h.x,o.pos.y+h.y,0}
				cs,sn := math.abs(math.cos(o.angle)),math.abs(math.sin(o.angle))
				t.half = {h.x*cs+h.y*sn,h.x*sn+h.y*cs,0}
			} else if c.canvas {
				if !s.selected[i] { continue }
				v := s.views[i]
				h := instr_half(v)
				t.pos,t.half = {v.pos.x+h.x,v.pos.y+h.y,0},{h.x,h.y,0}
			} else {
				if !app.selected_parts[i] || i >= len(snap.body_fit) || !snap.body_fit[i].valid { continue }
				key := s.keys[i]
				t.o,t.slot = instr_override(s,view.id,key)
				if t.o.visibility == BODY_FLAG_HIDDEN && c.mode != .Reset { continue }
				b := instr_pose_bounds(snap.body_fit[i].fit,t.o)
				t.pos,t.half = (b.min+b.max)*0.5,(b.max-b.min)*0.5
			}
			center += t.pos
			axis := int(clamp(c.axis,1,3))-1
			lo,hi = min(lo,t.pos[axis]-t.half[axis]),max(hi,t.pos[axis]+t.half[axis])
			targets[n] = t
			n += 1
		}
		if n == 0 || n == 1 && (c.mode == .Align || c.mode == .Spacing && !c.canvas) { continue }
		center /= f64(n)
		axes := [3]Vec3_f64{{1,0,0},{0,1,0},{0,0,1}}
		if c.local && c.axis > 0 && c.axis <= 3 && !c.canvas {
			axes = instr_local_axes(snap,targets[0].idx)
			for &basis in axes { basis = instr_rotate(targets[0].o,basis) }
			dir = axes[c.axis-1]
		}
		if c.plane && c.axis > 0 && c.axis <= 3 && !c.canvas {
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
			if draft || vi == s.active { s.edit.preview_mm = f32(d) }
		}
		if s.edit.mode != .None && (draft || vi == s.active) {
			s.edit.pivot,s.edit.guide,s.edit.guide_axes = center,dir,axes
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
				k := int(max(c.axis,1))-1
				p[k] = d < 0 ? lo+t.half[k] : d > 0 ? hi-t.half[k] : (lo+hi)*0.5
			}
			if marks {
				o := &s.objects[t.idx]
				old := o^
				if o.kind == .Page {
					delta := Vec2_f64{p.x-t.pos.x,p.y-t.pos.y}
					for &v in s.views { if v.page == o.page { v.pos += delta } }
					for &child in s.objects { if child.kind != .Page && child.page == o.page { child.pos += delta } }
				} else {
					if c.mode == .Rotate { o.angle += angle }
					if c.mode == .Scale || c.mode == .Spacing && n == 1 { o.scale = clamp((o.scale == 0 ? 1 : o.scale)*d,0.05,10) }
					o.page = instr_host(s,{p.x,p.y})
				}
				o.pos = Vec2_f64{p.x,p.y}-instr_object_half(o^)
				if o^ != old { s.changed = true }
			} else if c.canvas {
				v := &s.views[t.idx]
				old := v^
				if c.mode == .Rotate { v.roll += angle }
				if c.mode == .Scale || c.mode == .Spacing && n == 1 { v.scale = clamp((v.scale == 0 ? 1 : v.scale)*d,0.05,10) }
				v.pos = Vec2_f64{p.x,p.y}-instr_half(v^)
				if v^ != old { v.page = instr_host(s,{p.x,p.y}); s.changed = true }
			} else {
				o := t.o
				o.move += p-t.pos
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
				if t.slot < 0 { instr_append_override(s,o) }
				else { s.overrides[t.slot] = o }
				s.changed = true
			}
		}
	}
	if c.mode == .Reset {
		for i := len(s.overrides)-1; i >= 0; i -= 1 {
			if instr_empty_override(s.overrides[i]) { instr_drop_override(s,i) }
		}
	}
	return true
}

instr_edit_key :: proc(app: ^App_State, ev: UI_Key_Event) {
	e := &app.instr.edit
	if ev.vk == VK_ESCAPE { _ = app_execute_command(app,Cmd_Instr{action=.Cancel_Edit}); return }
	if e.confirm { return }
	if ev.vk == VK_RETURN || ev.vk == VK_SPACE {
		e.confirm = true
		return
	}
	key := ev.scan == 0 ? ev.vk : studio_key(ev.scan)
	if ev.scan == 21 || key == 'Y' { key = 'V' }
	if key == 'X' || key == 'V' || key == 'W' || key == 'Z' { e.awaiting_joint = false }
	if key == 'F' && !e.canvas && e.mode == .Move && !ev.ctrl {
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
		if !e.canvas && e.mode == .Move && (key == 'N' || key == 'D') {
			instr_edit_restore(&app.instr)
			e.picking_normal,e.face,e.hold,e.axis,e.direction = true,max(u32),false,0,{}
			e.local,e.plane,e.face_lock,e.awaiting_joint = false,false,false,false
			return
		}
		if !e.canvas && key == 'R' && e.mode == .Rotate && !ev.repeated {
			e.trackball,e.axis,e.local = !e.trackball,0,false
			return
		}
		if key == 'X' || key == 'V' || key == 'W' || key == 'Z' && !e.canvas {
			if ev.repeated { return }
			axis := key == 'X' ? u32(1) : key == 'Z' ? u32(3) : u32(2)
			plane := !e.canvas && ev.shift && (e.mode == .Move || e.mode == .Scale)
			if axis == e.axis && e.plane == plane {
				if e.local || e.canvas { axis,e.local,plane = 0,false,false } else { e.local = true }
			} else { e.local = false }
			e.axis,e.plane,e.direction,e.trackball,e.picking_normal,e.face_lock = axis,plane,{},false,false,false
			return
		}
	}
	if ev.char_rune != 0 && e.input.len == 0 && (ev.char_rune < '0' || ev.char_rune > '9') {
		switch ev.char_rune {
		case '+','-','.','(','$':
		case: return
		}
	}
	_,_ = ui_text_input_handle_key(&e.input,ev)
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
	if input.focus_lost || input.mouse_right_dn {
		_ = app_execute_command(app,Cmd_Instr{action=.Cancel_Edit})
		return
	}
	if e.picking_normal {
		e.face = max(u32)
		dr := app.ui.design_rect
		if !rect_contains(dr,input.mouse_pos) || !app.renderer.initialized { return }
		rp := app_build_render_params(app,nil,nil)
		fid,hit := render_pick_face(&app.renderer,rp.curr_snap,rp.cam,dr,i32(input.mouse_pos.x),i32(input.mouse_pos.y),rp.curr_body_flags,!input.mouse_left_dn,rp.poses)
		if app.renderer.pick_pending { app.needs_redraw = true }
		if !hit { return }
		dir,ok := instr_face_direction(rp.curr_snap,s,instr_work_view(app),fid,app.renderer.pick_normal)
		if !ok { return }
		e.face = fid
		if !input.mouse_left_dn { return }
		e.picking_normal,e.face_lock,e.axis,e.direction,e.start = false,true,6,dir,input.mouse_pos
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
	if e.hold && !held {
		e.confirm = e.confirm || timer_elapsed_ms(e.timer) >= 250
		e.hold = false
	}
	delta := input.mouse_pos-e.start
	cmd := Cmd_Instr{action=.Transform,canvas=e.canvas,mode=e.mode,axis=e.axis,individual=e.individual,direction=e.direction,local=e.local,plane=e.plane,trackball=e.trackball}
	scale := max(s.board.zoom,0.04)
	if !e.canvas {
		cam := instr_viewport_camera(instr_work_view(app),app.ui.design_rect)
		scale = max(rect_height(app.ui.design_rect),1)/(2*camera_ortho_half_height(cam))
	}
	d := delta/scale
	#partial switch e.mode {
	case .Move:
		if input.shift { d = {math.round(d.x),math.round(d.y)} }
		cmd.delta = {d.x,d.y,0}
		if !e.plane && (e.axis == 2 || e.axis == 3) { cmd.delta.x = e.canvas ? d.y : -d.y }
		if e.axis >= 4 {
			cmd.delta.x = f32(e.distance)+d.x
			if input.shift { cmd.delta.x = math.round(cmd.delta.x) }
		}
	case .Rotate:
		if e.trackball { cmd.delta.y = delta.y*0.5 }
		cmd.delta.x = delta.x*0.5
		if input.shift { cmd.delta.x = math.round(cmd.delta.x/15)*15 }
	case .Spacing, .Scale:
		cmd.delta.x = clamp_f32(1+delta.x/150,0.01,100)
		if input.shift { cmd.delta.x = max(f32(0.1),math.round(cmd.delta.x*10)/10) }
	case .Align:
		if cmd.axis == 0 { cmd.axis = math.abs(delta.y) > math.abs(delta.x) ? 2 : 1 }
		dir := cmd.axis == 1 ? delta.x : e.canvas ? delta.y : -delta.y
		cmd.delta.x = input.shift || math.abs(dir) < 3 ? 0 : dir > 0 ? 1 : -1
	}
	if !e.canvas || e.mode != .Move || len(s.marks) != 0 { instr_edit_restore(s) }
	e.valid,e.modified = true,false
	if e.input.len != 0 {
		value,ok := parse_length_mm(ui_text_input_str(&e.input),f64(cmd.delta.x))
		e.valid = ok && math.abs(value) <= 1e7
		if e.valid { cmd.delta = {f32(value),0,0} }
	}
	if e.valid {
		e.preview_mm = cmd.delta.x
		if e.mode == .Move && e.axis > 0 && !e.canvas && !e.plane && e.input.len == 0 && (e.axis <= 3 || e.face_lock) {
			cmd.pointer_move,cmd.snap_move,cmd.delta = true,input.shift,{d.x,d.y,0}
		}
		e.valid = instr_transform(app,cmd)
		e.modified = s.changed
		s.changed = false
	}
	if !e.valid { instr_edit_restore(s) }
	if e.confirm || input.mouse_left_dn {
		e.confirm = false
		if e.valid { _ = app_execute_command(app,Cmd_Instr{action=.Accept_Edit}) }
	}
}

instr_touch_camera :: proc(app: ^App_State,input: UI_Input,dr: Rect) {
	d,pan,zoom := input.touch_scroll,input.touch_pan,input.touch_zoom
	if !input.touch_routed {
		if input.ctrl { zoom,d = d.y,{} }
		else if input.shift { pan,d = d,{} }
	}
	if d == {} && pan == {} && zoom == 0 { return }
	if app.studio == .Instructions && !app.instr.dragging {
		app.instr.touching = app_execute_command(app,Cmd_Instr{action=.Begin})
		if !app.instr.touching { return }
	}
	if d != {} {
		radians_per_pixel :: 0.4*math.PI/180
		_ = app_execute_command(app,Cmd_Orbit_Camera{dyaw=-d.x*radians_per_pixel,dpitch=d.y*radians_per_pixel,turntable=true})
	}
	if pan != {} { _ = app_execute_command(app,Cmd_Pan_Camera{dx_px=pan.x,dy_px=pan.y,vp_h=rect_height(dr)}) }
	if zoom != 0 { _ = app_execute_command(app,Cmd_Zoom_Camera{wheel_delta=zoom}) }
}
