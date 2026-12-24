package main

import "core:fmt"
import "core:math"
import "core:mem"
import "core:strconv"

Box_Type :: enum u8 { Plain, Repeat, Completed }
Badge_Type :: enum u8 { None, Bang, Cross, Checkmark, Text }
Art_Corner :: enum u8 { Bottom_Right, Bottom_Left, Top_Left, Top_Right }

Instr_Page_Style :: struct {
	width,inset,radius,number_inset: f64,
	color,background,foreground: u32,
	corner: Art_Corner,
	hidden,gradient: bool,
	version: u8,
}

framed_page :: proc() -> Instr_Page_Style {
	return {width=0.25,inset=5,radius=1,number_inset=2,color=0x1aaaaaa,background=0x1262626,foreground=0x1ffffff,gradient=true,version=1}
}

page_style_valid :: proc(s: ^Instr_State,p: Instr_Page_Style) -> bool {
	if p == {} { return true }
	if p.color>>24!=1 || p.background>>24!=1 || p.foreground>>24!=1 { return false }
	if p.version != 1 || p.corner > .Top_Right || !(p.width >= 0 && p.width <= 20 && p.inset >= 0 && p.radius >= 0 && p.number_inset >= 0) { return false }
	limit := f64(1000)
	for o in s.objects {
		if o.kind != .Page { continue }
		size := instr_paper(o.format)
		limit = min(limit,min(size.x,size.y))
	}
	return p.inset+p.radius+p.width/2 < limit/2 && p.number_inset+20 < limit
}

page_style_set :: proc(s: ^Instr_State,p: Instr_Page_Style) {
	s.changed,s.page_style = s.page_style != p,p
}

// Inline for new objects. Details use an immutable pool reference at offset 76.
Art_Style :: struct {
	size: Vec2_f64,
	width,fade: f64,
	// A step never uses divider dashes. Keep the saved layout unchanged.
	using pattern: struct #raw_union {
		using divider: struct { dash,gap: f64 },
		using detail: struct {
			badge_width: f64,
			badge_color: u32,
			custom_width: bool,
		},
	},
	height,diameter: f64,
	color,path,label,family: u32,
	version,style: u8,
	box: Box_Type,
	badge: Badge_Type,
	corner: Art_Corner,
	dashed: bool,
}
#assert(size_of(Art_Style)==88 && offset_of(Art_Style,color)==64)

art_intern :: proc(sp: ^String_Pool,x: $T) -> u32 {
	value := x
	return str_pool_intern(sp,string((cast([^]u8)&value)[:size_of(T)]))
}

art_read :: proc(sp: ^String_Pool,id: u32,dst: ^$T) -> bool {
	raw := str_pool_get(sp,id)
	if len(raw) != size_of(T) { return false }
	mem.copy(dst,raw_data(raw),len(raw))
	return true
}

art_scale :: proc(o: Instr_Object) -> f64 { return o.scale == 0 ? 1 : o.scale }

art_payload :: proc(o: Instr_Object) -> (a: Art_Style) {
	buf := o.text
	mem.copy(&a,&buf[0],size_of(a))
	return
}

art_style :: proc(sp: ^String_Pool,o: Instr_Object) -> Art_Style {
	if o.kind == .Note {
		a := Art_Style{version=1,color=0x11a1a1a,height=12*25.4/72,style=TEXT_BOLD,diameter=1}
		if o.note_style != 0 && !art_read(sp,o.note_style,&a) { return {} }
		return a
	}
	if o.kind != .Inset { return art_payload(o) }
	x := instr_inset(o)
	a := Art_Style{version=1,color=0x14e6574,diameter=12,height=8,corner=.Top_Left}
	if x.step && x._reserved != 0 {
		ink: Step_Ink
		if !art_read(sp,x._reserved,&ink) { return {} }
		return ink.art
	}
	if x._reserved != 0 && !art_read(sp,x._reserved,&a) { return {} }
	a.width = f64(x.width)
	return a
}

art_pack :: proc(sp: ^String_Pool,o: ^Instr_Object,value: Art_Style) {
	a := value
	if o.kind == .Inset {
		x := instr_inset(o^)
		x.width,x.styled = f32(a.width),true
		x._reserved = art_intern(sp,Step_Ink{a,x.radius})
		instr_pack_inset(o,x)
	} else {
		mem.copy(&o.text[0],&a,size_of(a))
	}
}

art_points :: proc(sp: ^String_Pool,id: u32) -> []Vec2_f64 {
	raw := str_pool_get(sp,id)
	if len(raw)%16 != 0 || len(raw)<32 || len(raw)>65536*16 { return nil }
	out := make([]Vec2_f64,len(raw)/16,context.temp_allocator)
	mem.copy(raw_data(out),raw_data(raw),len(raw))
	return out
}

art_valid :: proc(sp: ^String_Pool,o: Instr_Object) -> bool {
	if o.kind < .Frame && o.kind != .Inset && o.kind != .Note { return true }
	return art_style_valid(sp,o.kind,art_style(sp,o))
}

art_style_valid :: proc(sp: ^String_Pool,kind: Instr_Kind,a: Art_Style) -> bool {
	if int(a.style&TEXT_FONT_MASK)>=len(TEXT_FONTS) || a.style&TEXT_ALIGN_MASK==TEXT_ALIGN_MASK { return false }
	if a.version != 1 || a.corner > .Top_Right || a.box > .Completed || a.badge > .Text || a.color>>24 != 1 ||
	   !(a.width >= 0 && a.width <= 100 && a.fade >= 0 && a.fade <= 1e6 && a.height >= 1 && a.height <= 1000 &&
	     a.diameter >= 1 && a.diameter <= 1000) { return false }
	for id in ([2]u32{a.label,a.family}) {
		if id == 0 { continue }
		n := len(str_pool_get(sp,id))
		if n == 0 || n > UI_TEXT_INPUT_CAP { return false }
	}
	if kind == .Note { return a.path == 0 && a.label == 0 }
	if kind == .Inset {
		return a.path==0 && (a.badge_color==0 || a.badge_color>>24==1) &&
		       (!a.custom_width || a.badge_width>=0 && a.badge_width<=100)
	}
	if kind == .Text && (a.badge!=.Text || a.fade>1 || a.size.x!=a.size.y) { return false }
	if !(a.size.x >= 0 && a.size.y >= 0 && max(a.size.x,a.size.y) <= 1e6) { return false }
	if kind != .Divider { return min(a.size.x,a.size.y) > 0 && a.path == 0 }
	if !(a.width > 0 && a.dash >= 0.1 && a.gap >= 0.1 && a.dash <= 1e5 && a.gap <= 1e5) { return false }
	return art_path_valid(art_points(sp,a.path),a.dash+a.gap)
}

art_path_valid :: proc(pts: []Vec2_f64,period: f64) -> bool {
	if len(pts)<2 || len(pts)>65536 { return false }
	length: f64
	for p,i in pts {
		if i == 0 { continue }
		d := draw_len(p-pts[i-1])
		if !(d > 1e-6 && d <= 1e6) { return false }
		length += d
	}
	return length/period < 100000
}

art_label :: proc(a: Art_Style,detail: bool,sp: ^String_Pool) -> string {
	if a.label != 0 { return str_pool_get(sp,a.label) }
	return detail ? "2" : "×4"
}

art_projection :: proc(vs: ^Vector_Space_State,a: Art_Style,detail: bool) -> ^Proj_Face_2D {
	return vector_space_ensure_label_proj(vs,art_label(a,detail,&vs.str_pool),a.height,a.style,a.family)
}

// The standalone symbol and a detail badge share the same label and ink.
art_text_defaults :: proc(sp: ^String_Pool,a: ^Art_Style) {
	a.style,a.family,a.height = TEXT_BOLD|TEXT_CENTER,str_pool_intern(sp,"Arial"),10
	a.fade = 0.70
}

// Existing detail badges inherit the step border until individually styled.
art_badge_style :: proc(o: Instr_Object,a: Art_Style,r := f64(0)) -> Art_Style {
	if o.kind==.Text { return a }
	b := a
	b.width = clamp(a.width,0.25,(r>0 ? r : a.diameter/2)/4)
	if a.badge==.Text {
		if a.badge_color!=0 { b.color = a.badge_color }
		if a.custom_width { b.width = a.badge_width }
	}
	return b
}

art_text_size :: proc(vs: ^Vector_Space_State,a: ^Art_Style,content := "") {
	text := content!="" ? content : art_label(a^,true,&vs.str_pool)
	p := vector_space_ensure_label_proj(vs,text,a.height,a.style,a.family)
	r := ink_text_radius(a^,p)
	a.size = {2*r,2*r}
}

art_box_minimum :: proc(vs: ^Vector_Space_State,a: Art_Style,content := "") -> Vec2_f64 {
	if a.box==.Plain { return {0.01,0.01} }
	d := Vec2_f64{8,8}
	if a.box == .Repeat {
		b := art_projection(vs,a,false).bbox
		if content != "" { b = vector_space_ensure_label_proj(vs,content,a.height,a.style,a.family).bbox }
		d = b.max-b.min
	}
	return d/2+Vec2_f64{2+a.width,2+a.width}
}

art_fits :: proc(vs: ^Vector_Space_State,o: Instr_Object,a: Art_Style,content := "") -> bool {
	if o.kind != .Frame || a.box == .Plain { return true }
	minimum := art_box_minimum(vs,a,content)
	return a.size.x>minimum.x && a.size.y>minimum.y
}

art_corner :: proc(c: Art_Corner) -> Vec2_f64 {
	return {c == .Top_Left || c == .Bottom_Left ? -1 : 1,c == .Top_Left || c == .Top_Right ? -1 : 1}
}

Artwork_Preset :: enum { None, Step, Motion, Divider, Plain, Repeat, Completed, Fragile, Warning, Rotate, Symbol, Import, Text }

artwork_icon :: proc(ui: ^UI_State,preset: Artwork_Preset,box_color: u32) -> (UI_Icon,u32) {
	#partial switch preset {
	case .Step: return .Chevron_Right,ui_theme_color(ui,.Text)
	case .Motion: return .Arrow_Right,0xffe5b428
	case .Divider: return .Minus,ui_theme_color(ui,.Text_Muted)
	case .Repeat: return .Tag,box_color
	case .Completed: return .Check,box_color
	}
	return .Maximize,box_color
}

Artwork_Pending :: struct {
	preset: Artwork_Preset,
	points: [dynamic]Vec2_f64,
	mouse,press_point: Vec2_f64,
	stamp: Instr_Object,
	layout,fit,pressed,persistent: bool,
	slot: int,
	count: uint,
	number_start: u64, // Last undo generation before this placement run.
	edit: u32,
	handle: int,
	guides: [2][2]Vec2_f64,
	snapped: bool,
}

art_stamp :: proc(g: Instr_SVG) -> (o: Instr_Object) {
	x := g
	o.kind,o.scale = .SVG,12/max(g.size.x,g.size.y)
	mem.copy(&o.text[0],&x,size_of(x))
	return
}

art_symbol_data :: proc(preset: Artwork_Preset) -> Instr_SVG_Data {
	path := "M6 3 H18 L17 10 L16 12 L13 14 V19 H17 V21 H7 V19 H11 V14 L8 12 L7 10 Z M12 3 L10 8 H13 L11 12 L15 7 H12 L14 3 Z"
	if preset == .Text { path = "M10.5 20 V9 L7 11 V8 C9 7 10.5 5.5 11 4 H14 V20 Z" }
	if preset == .Warning { path = "M10 4 H14 L13 14 H11 Z M10.5 16 H13.5 V19 H10.5 Z" }
	if preset == .Rotate { path = "M11 3 H13 V7 H11 Z M11 9 H13 V13 H11 Z M11 15 H13 V21 H11 Z M6 10 C-4 18 28 18 18 10 L18 12 L15 9 L20 8 L19 9 C32 20 -8 20 5 9 Z" }
	return instr_parse_svg(transmute([]u8)fmt.tprintf(`<svg width="24" height="24" viewBox="0 0 24 24"><circle cx="12" cy="12" r="11" fill="none" stroke="#ff233d" stroke-width="1"/><path fill="#ff233d" fill-rule="evenodd" d="%s"/></svg>`,path),context.temp_allocator)
}

art_symbol :: proc(sp: ^String_Pool,preset: Artwork_Preset) -> Instr_Object {
	data := art_symbol_data(preset)
	if len(data.bytes) == 0 { return {} }
	return art_stamp({size=data.size,id=str_pool_intern(sp,string(data.bytes))})
}

// Undo restores the tool while a placement run is active. Never borrow
// numbers from an earlier run, even if it ended with a numeric label.
art_resume_number :: proc(s: ^Instr_State,sp: ^String_Pool) -> uint {
	i := len(s.objects)-1
	if i>0 && s.objects[i].kind==.Arrow && s.objects[i-1].pointer_id==s.objects[i].id { i -= 1 }
	if i<0 || s.objects[i].kind!=.Text { return 1 }
	text := art_label(art_payload(s.objects[i]),true,sp)
	if n,ok := strconv.parse_uint(text); ok && n<max(uint) { return n+1 }
	return 1
}

art_is_symbol :: proc(p: Artwork_Preset) -> bool {
	return p in bit_set[Artwork_Preset]{.Fragile,.Warning,.Rotate,.Symbol,.Text}
}

art_arrow :: proc(tail,tip: Vec2_f64,style: Instr_Arrow) -> Instr_Object {
	o := Instr_Object{kind=.Arrow}
	o.pos = (tail+tip)/2-instr_object_half(o)
	a := style
	for &p,i in a.points { p = instr_arrow_local(o,tail+(tip-tail)*(f64(i)/3)) }
	instr_pack_arrow(&o,a)
	return o
}

art_candidate :: proc(app: ^App_State,c: Cmd_Instr,preview := false) -> (o: Instr_Object,slot: int,ok: bool) {
	s,sp := &app.instr,&app.vector_space.str_pool
	pts := c.points
	if len(pts) == 0 { return }
	for p in pts { if !(abs(p.x)<1e7 && abs(p.y)<1e7) { return } }
	a := Art_Style{version=1,height=8,diameter=12,width=0.6,color=0x11bb65b,fade=19,style=TEXT_ITALIC}
	base: Instr_Object
	if c.id != 0 {
		slot = property_slot(s,1<<32|u64(c.id))
		if slot<0 { return }
		base = s.objects[slot]
		if base.kind != .Divider && base.kind != .Frame && base.kind != .Chevron { return }
		pts = artwork_local_points(base,pts)
		a = art_payload(base)
	}
	center := pts[0]
	if art_is_symbol(c.preset) {
		if c.id!=0 || len(pts)>2 { return }
		center = pts[len(pts)-1]
	}
	switch c.preset {
	case .None,.Import: return
	case .Text:
		if len(c.text)>UI_TEXT_INPUT_CAP { return }
		o.kind = .Text
		a.badge,a.color,a.width,a.diameter = .Text,0x1ff0000,0.4,10.5
		art_text_defaults(sp,&a)
		label := c.text
		if label=="" { label = "1" }
		if !preview { a.label = str_pool_intern(sp,label) }
		art_text_size(&app.vector_space,&a,label)
	case .Fragile,.Warning,.Rotate,.Symbol:
		o = s.place.stamp
		if o.kind != .SVG || s.place.preset != c.preset {
			if c.preset == .Symbol { return }
			o = art_symbol(sp,c.preset)
		}
		if o.kind != .SVG { return }
	case .Step:
		o.kind = .Chevron
		if c.id==0 {
			if len(pts)!=1 { return }
			a.size,a.color,a.fade = {4.4,22},0x1121212,10
		} else {
			if len(pts)!=2 { return }
			height := abs(pts[1].y-pts[0].y)
			if height<0.1 { return }
			center = {0,(pts[0].y+pts[1].y)/2}
			a.size = {height*0.2,height}
		}
	case .Motion:
		if len(pts) != 2 || draw_len(pts[0]-pts[1]) < 0.01 { return }
		center = (pts[0]+pts[1])/2
		o = art_arrow(pts[0],pts[1],{fade=true,width=3.5,color=0x128b4e5})
	case .Plain,.Repeat,.Completed,.Divider:
		if len(pts)<2 { return }
		b: BBox2_f64
		init := false
		for p in pts { bbox2_expand_point(&b,p,&init) }
		center,a.size = (b.min+b.max)/2,b.max-b.min
		if c.preset == .Divider {
			if !art_path_valid(pts,3.5) { return }
			o.kind = .Divider
			if c.id == 0 { a.width,a.color,a.dash,a.gap,a.dashed = 0.45,0x1888888,2,1.5,true }
			if !preview {
				local := make([]Vec2_f64,len(pts),context.temp_allocator)
				for p,i in pts { local[i] = p-center }
				a.path = str_pool_intern(sp,string(mem.slice_to_bytes(local)))
			}
		} else {
			if len(pts) != 2 || min(a.size.x,a.size.y)<0.01 { return }
			o.kind = .Frame
			if c.preset == .Repeat && c.id==0 {
				a.box = .Repeat
				a.family = str_pool_intern(sp,"Arial")
				if c.text != "" {
					text := c.text
					if n,valid := strconv.parse_uint(text); valid && n>0 { text = fmt.tprintf("×%d",n) }
					a.label = str_pool_intern(sp,text)
				}
			}
			if c.preset == .Completed && c.id==0 { a.box = .Completed }
			if !art_fits(&app.vector_space,o,a) {
				if !preview {
					minimum := art_box_minimum(&app.vector_space,a)*art_scale(base)
					app_set_status(app,"Box needs at least %.2f mm width and %.2f mm height",minimum.x,minimum.y)
				}
				return
			}
		}
	}
	if c.id != 0 {
		if o.kind != base.kind { return }
		o.id,o.scale,o.angle = base.id,base.scale,base.angle
		center = artwork_world_point(base,center)
	}
	if o.kind >= .Frame { art_pack(sp,&o,a) }
	o.pos,o.page = center-instr_object_half(o),instr_host(s,center)
	return o,slot,true
}

symbol_pointer_tail :: proc(o: Instr_Object,tip: Vec2_f64,width: f64,box: bool) -> (Vec2_f64,bool) {
	center := instr_object_center(o)
	distance := draw_len(tip-center)
	if distance<0.01 { return center,false }
	dir := (tip-center)/distance
	h := instr_object_half(o)
	radius := h.x
	if o.kind==.Text {
		radius += art_payload(o).width*art_scale(o)/2
	} else if box {
		local := rotate_vec2_cw_deg(dir,-o.angle*180/math.PI)
		radius = 1/max(abs(local.x)/h.x,abs(local.y)/h.y)
	}
	if distance-radius<0.1 { return center,false }
	return center+dir*(radius+min(width*0.9,(distance-radius)*0.25)),true
}

symbol_has_pointer :: proc(o: Instr_Object) -> bool {
	return (o.kind==.SVG || o.kind==.Text) && o.pointer_id!=0
}

symbol_pointer_slot :: proc(s: ^Instr_State,o: Instr_Object) -> int {
	if !symbol_has_pointer(o) { return -1 }
	i := property_slot(s,1<<32|u64(o.pointer_id))
	if i<0 || s.objects[i].kind!=.Arrow { return -1 }
	return i
}

// Preserve the two handle offsets from a straight cubic. A straight pointer
// stays straight and a user-authored bend survives a change of direction.
symbol_follow :: proc(symbol: Instr_Object,pointer: ^Instr_Object) {
	a := instr_arrow(pointer^)
	tip := instr_arrow_world(pointer^,a.points[3])
	tail,visible := symbol_pointer_tail(symbol,tip,a.width*art_scale(pointer^),a.box_tail)
	a.covered = !visible
	delta := instr_arrow_local(pointer^,tail)-a.points[0]
	a.points[0] += delta
	a.points[1] += delta*(2.0/3.0)
	a.points[2] += delta*(1.0/3.0)
	instr_pack_arrow(pointer,a)
	pointer.page = symbol.page
}

symbol_follow_commit :: proc(s: ^Instr_State,o: Instr_Object) {
	if i := symbol_pointer_slot(s,o); i>=0 {
		symbol_follow(o,&s.objects[i])
		art_changed_slot(s,i)
	}
}

// Both preview and commit use [tip, symbol center]. Leave a small gap at
// the rim, and omit the arrow when the target lies under the symbol.
art_symbol_pointer :: proc(sp: ^String_Pool,c: Cmd_Instr,o: Instr_Object) -> (arrow: Instr_Object) {
	if !art_is_symbol(c.preset) || len(c.points)!=2 { return }
	tip := c.points[0]
	h := instr_object_half(o)
	width := clamp(min(h.x,h.y)*0.16,0.35,2.5)
	tail,visible := symbol_pointer_tail(o,tip,width,c.preset==.Symbol)
	if !visible { return }
	color := u32(0x1ff233d)
	if o.kind==.Text {
		color = art_payload(o).color
	} else if c.preset==.Symbol {
		g := instr_svg(o)
		if g.tint!=0 { color = g.tint }
		else if rgba := svg_single_color(sp,g.id); rgba!=0 {
			color = 0x1000000 | (rgba&255)<<16 | (rgba&0xff00) | (rgba>>16)&255
		}
	}
	arrow = art_arrow(tail,tip,{width=width,color=color,box_tail=c.preset==.Symbol})
	arrow.page = o.page
	return
}

// A click-placed symbol has no saved tip. Aim into its page, then let
// the ordinary arrow editor own the curve just like a drag-placed pointer.
symbol_default_pointer :: proc(app: ^App_State,o: Instr_Object) -> Instr_Object {
	center := instr_object_center(o)
	dir := Vec2_f64{1,1}
	index := art_index(app)
	if o.page>0 && int(o.page)<=len(index.pages) {
		mid := instr_object_center(app.instr.objects[index.pages[o.page-1]])
		for i in 0..<2 { if center[i]>mid[i] { dir[i] = -1 } }
	}
	h := instr_object_half(o)
	reach := max(h.x,h.y)+12
	if o.kind==.Text { reach += art_payload(o).width*art_scale(o)/2 }
	tip := center+dir*reach
	c := Cmd_Instr{preset=o.kind==.Text ? .Text : .Symbol,points=[]Vec2_f64{tip,center}}
	return art_symbol_pointer(&app.vector_space.str_pool,c,o)
}

// Older projects stored the two objects consecutively without an ID link.
// Only recover a pair if replaying placement reproduces the entire arrow.
symbol_restore_pointer :: proc(sp: ^String_Pool,symbol,pointer: ^Instr_Object) {
	if symbol.kind!=.SVG && symbol.kind!=.Text || symbol.pointer_id!=0 ||
	   symbol.id+1!=pointer.id || symbol.page!=pointer.page || pointer.angle!=0 || pointer.scale!=0 { return }
	a := instr_arrow(pointer^)
	if a.fade || a.head!=.Arrow || a.covered { return }
	tip := instr_arrow_world(pointer^,a.points[3])
	for preset in ([]Artwork_Preset{.Fragile,.Symbol}) {
		c := Cmd_Instr{preset=symbol.kind==.Text ? .Text : preset,points=[]Vec2_f64{tip,instr_object_center(symbol^)}}
		candidate := art_symbol_pointer(sp,c,symbol^)
		if candidate.kind!=.Arrow || draw_len(candidate.pos-pointer.pos)>1e-8 { continue }
		shape := instr_arrow(candidate)
		if shape.width!=a.width || shape.color!=a.color { continue }
		for p,i in shape.points { if draw_len(p-a.points[i])>1e-8 { return } }
		symbol.pointer_id = pointer.id
		a.box_tail = shape.box_tail
		instr_pack_arrow(pointer,a)
		return
	}
}

artwork_cancel :: proc(app: ^App_State) {
	p := &app.instr.place
	if p.preset != .None { app.draw.parts_only = p.layout }
	delete(p.points)
	p^ = {}
}

artwork_begin :: proc(app: ^App_State,c: Cmd_Instr) -> bool {
	s := &app.instr
	property_cancel(app)
	artwork_cancel(app)
	if s.board.wrapped { instr_unwrap(s,app.ui.input.mouse_pos) }
	if app.draw.tool == .Nodes { _ = instr_art_command(app,{action=.Tool,tool=.Off}) }
	p := &s.place
	p^ = {preset=c.preset,layout=app.draw.parts_only,points=make([dynamic]Vec2_f64,app.allocator)}
	app.draw.parts_only = false
	s.manual_scope,s.step_scope = false,false
	if c.preset == .Text { p.count,p.number_start = 1,app.next_undo_gen }
	if c.preset == .Symbol && c.id != 0 {
		for o in s.objects { if o.kind == .SVG && instr_svg(o).id == c.id { p.stamp = art_stamp(instr_svg(o)); break } }
	} else if c.preset >= .Fragile && c.preset <= .Rotate {
		p.stamp = art_symbol(&app.vector_space.str_pool,c.preset)
	}
	if c.preset >= .Plain && c.preset <= .Completed && len(s.selected)>0 {
		b := instr_reference(s)
		if b.max != b.min {
			p.fit = true
			append(&p.points,b.min-{3,3},b.max+{3,3})
		}
	}
	return true
}

artwork_commit :: proc(app: ^App_State,c: Cmd_Instr) -> bool {
	s := &app.instr
	o,slot,ok := art_candidate(app,c)
	if !ok || !art_valid(&app.vector_space.str_pool,o) {
		if c.preset != .Repeat { app_set_status(app,"Check the points and allow enough room for the corner label") }
		return false
	}
	if c.id != 0 {
		s.changed = o != s.objects[slot]
		s.objects[slot] = o
		art_changed_slot(s,slot)
		return true
	}
	s.next_object += 1
	o.id = s.next_object
	if pointer := art_symbol_pointer(&app.vector_space.str_pool,c,o); pointer.kind==.Arrow {
		s.next_object += 1
		pointer.id,o.pointer_id = s.next_object,s.next_object
		append(&s.objects,o,pointer)
	} else { append(&s.objects,o) }
	clear(&s.selected)
	s.selected[instr_object_id(s.objects[len(s.objects)-1])] = true
	s.changed,s.step_scope,s.manual_scope = true,false,false
	if o.page == 0 { app_set_status(app,"Off page · excluded from print") }
	return true
}

artwork_finish :: proc(app: ^App_State) {
	p := &app.instr.place
	c := Cmd_Instr{action=.Artwork,preset=p.preset,points=p.points[:],id=p.edit}
	if p.count > 0 { c.text = fmt.tprintf("%d",p.count) }
	if !app_execute_command(app,c) { return }
	if p.edit!=0 { return }
	if p.persistent {
		if p.preset==.Text && p.count<max(uint) { p.count += 1 }
		clear(&p.points)
		p.fit,p.pressed,p.snapped = false,false,false
		return
	}
	p.layout = false
	artwork_cancel(app)
}

artwork_edit_reset :: proc(app: ^App_State,o: Instr_Object) {
	p := &app.instr.place
	p.stamp,p.handle = o,0
	clear(&p.points)
	a := art_payload(o)
	if o.kind == .Chevron {
		append(&p.points,artwork_world_point(o,{-a.size.x/2,-a.size.y/2}),artwork_world_point(o,{-a.size.x/2,a.size.y/2}))
	} else if o.kind == .Divider {
		for v in art_points(&app.vector_space.str_pool,a.path) { append(&p.points,artwork_world_point(o,v)) }
	} else {
		append(&p.points,artwork_world_point(o,-a.size/2),artwork_world_point(o,a.size/2))
	}
}

artwork_edit_begin :: proc(app: ^App_State) -> bool {
	s,p := &app.instr,&app.instr.place
	if p.preset!=.None || len(s.selected)!=1 || app.draw.tool!=.Off || app.draw.parts_only { return false }
	for id in s.selected {
		if id>>32!=1 { return false }
		slot := property_slot(s,id)
		if slot<0 { return false }
		o := s.objects[slot]
		if o.kind != .Divider && o.kind != .Frame && o.kind != .Chevron { return false }
		if s.board.wrapped { instr_unwrap(s,app.ui.input.mouse_pos) }
		app.vec_lmb_down,app.ui.box_select.active = false,false
		p^ = {preset=o.kind==.Frame ? .Plain : o.kind==.Chevron ? .Step : .Divider,edit=o.id,points=make([dynamic]Vec2_f64,app.allocator)}
		artwork_edit_reset(app,o)
		return true
	}
	return false
}

artwork_key :: proc(app: ^App_State,key: u32,canvas: bool) -> bool {
	p := &app.instr.place
	if p.preset == .None { return canvas && key==VK_TAB && artwork_edit_begin(app) }
	if key==VK_ESCAPE && p.handle!=0 && p.stamp.kind==.Frame { artwork_edit_reset(app,p.stamp); return true }
	if key == VK_ESCAPE || key == VK_TAB && !p.persistent { artwork_cancel(app); return true }
	if art_is_symbol(p.preset) { return true }
	if key == VK_RETURN { if p.edit==0 { artwork_finish(app) } else { artwork_cancel(app) }; return true }
	if key == VK_BACK {
		if p.preset == .Repeat && p.count>0 { p.count /= 10 }
		else if len(p.points)>0 && !p.fit && p.edit == 0 { _ = pop(&p.points) }
	} else if key >= '0' && key <= '9' && p.preset == .Repeat && p.count<1000000 { p.count = 10*p.count+uint(key-'0') }
	return true
}

artwork_pointer :: proc(app: ^App_State,input: UI_Input) {
	s,b,p := &app.instr,&app.instr.board,&app.instr.place
	if input.focus_lost && !p.persistent { artwork_cancel(app); return }
	if p.edit!=0 {
		id := 1<<32|u64(p.edit)
		slot := property_slot(s,id)
		if slot<0 || !s.selected[id] || len(s.selected)!=1 { artwork_cancel(app); return }
		if p.stamp!=s.objects[slot] { artwork_edit_reset(app,s.objects[slot]) }
	}
	symbol := art_is_symbol(p.preset)
	if input.focus_lost || app.scratch.open || p.preset == .Import || app_is_overlay_modal(app) ||
	   !rect_contains(b.rect,input.mouse_pos) || app.ui.mouse_over_ui {
		if p.handle!=0 && (input.mouse_left_up || !input.mouse_left) { artwork_edit_reset(app,p.stamp) }
		if input.focus_lost || app.scratch.open || symbol && (input.mouse_left_up || !input.mouse_left) {
			p.pressed = false
			if symbol { clear(&p.points) }
		}
		return
	}
	origin := Vec2{b.rect.x0,b.rect.y0}
	m := canvas_world(origin,b.pan,b.zoom,input.mouse_pos)
	if symbol {
		clear(&p.points)
		if input.mouse_left_dn || input.mouse_left_dbl {
			// Windows can deliver the press, movement and release in one frame.
			start := input.mouse_pos-input.mouse_left_travel
			p.pressed = rect_contains(b.rect,start)
			p.press_point = canvas_world(origin,b.pan,b.zoom,start)
		} else if !input.mouse_left && !input.mouse_left_up { p.pressed = false }
		if p.pressed && canvas_drag_started(Vec2((m-p.press_point)*f64(b.zoom))) {
			append(&p.points,p.press_point)
		}
	}
	if p.edit != 0 {
		base := p.stamp
		if input.mouse_left_dn || input.mouse_left_dbl {
			press := canvas_world(origin,b.pan,b.zoom,input.mouse_pos-input.mouse_left_travel)
			handles := artwork_handles(base,p.points[:])
			p.handle = artwork_hit_handle(handles,press,b.zoom)
			if p.handle!=0 { p.mouse,p.press_point = press,press-handles[p.handle-1] }
		}
		if p.handle>0 && (input.mouse_left || input.mouse_left_up) {
			if draw_len(m-p.mouse)*f64(b.zoom)<0.01 {
				handle := p.handle
				artwork_edit_reset(app,base)
				if !input.mouse_left_up { p.handle = handle }
				return
			}
			m -= p.press_point
			if base.kind==.Frame {
				artwork_resize_box(app,m)
			} else if base.kind==.Chevron {
				local := artwork_local_points(base,[]Vec2_f64{p.points[0],p.points[1],m})
				local[p.handle-1].y = local[2].y
				for i in 0..<2 {
					local[i].x = -abs(local[1].y-local[0].y)*0.1
					p.points[i] = artwork_world_point(base,local[i])
				}
			} else { p.points[p.handle-1] = m }
			if input.mouse_left_up {
				slot := property_slot(s,1<<32|u64(p.edit))
				artwork_finish(app)
				artwork_edit_reset(app,s.objects[slot])
			}
		}
		return
	}
	p.snapped = false
	if !input.ctrl && p.preset==.Step { m,p.guides,p.snapped = artwork_gutter(s,m) }
	// Pointer drags use the actual press and release positions, even near snap targets.
	pointer_drag := symbol && len(p.points)>0
	if !input.ctrl && !p.snapped && !pointer_drag {
		snap: Vector_Snap
		instr_snap(s,m,&snap)
		if snap.found { m = snap.hit }
	}
	n := len(p.points)
	if input.shift && n>0 && !p.fit && !pointer_drag {
		v := p.points[n-1]
		if abs(m.x-v.x)>abs(m.y-v.y) { m.y = v.y } else { m.x = v.x }
	}
	p.mouse = m
	if symbol {
		if p.pressed && input.mouse_left_up {
			append(&p.points,m)
			artwork_finish(app)
		}
		return
	}
	if p.fit {
		if input.mouse_left_dn {
			if input.ctrl { p.fit,p.pressed = false,true; clear(&p.points); append(&p.points,m) }
			else { artwork_finish(app) }
		}
		return
	}
	if p.preset == .Divider && input.mouse_left_dbl { artwork_finish(app); return }
	drag := p.pressed && input.mouse_left_up && n == 1 && draw_len(m-p.points[0])*f64(b.zoom)>4
	if input.mouse_left_up { p.pressed = false }
	if !input.mouse_left_dn && !drag && !(p.persistent && input.mouse_left_dbl) { return }
	if n>0 && draw_len(p.points[n-1]-m)<1e-5 { return }
	append(&p.points,m)
	if p.preset == .Divider { return }
	if p.preset == .Step || n>0 {
		artwork_finish(app)
		if len(p.points)>0 { _ = pop(&p.points) }
	} else { p.pressed = true }
}

artwork_preview :: proc(app: ^App_State) {
	p,b := &app.instr.place,&app.instr.board
	if p.preset == .None || p.preset == .Import || app.scratch.open || app.palette.kind == .Scratch { return }
	if p.edit!=0 {
		artwork_draw_handles(app)
		if p.handle==0 { return }
	}
	pts := make([dynamic]Vec2_f64,context.temp_allocator)
	append(&pts,..p.points[:])
	if !p.fit && p.edit == 0 && (len(pts)==0 || p.mouse!=pts[len(pts)-1]) { append(&pts,p.mouse) }
	c := Cmd_Instr{id=p.edit,preset=p.preset,points=pts[:]}
	if p.count>0 { c.text = fmt.tprintf("%d",p.count) }
	o,_,ok := art_candidate(app,c,true)
	hint := "Click to place"
	if art_is_symbol(p.preset) { hint = p.pressed ? "Drag away for a pointer" : "Click to place · Drag from pointer tip" }
	if p.preset == .Motion { hint = len(p.points)>0 ? "Click tip" : "Click tail" }
	if p.preset == .Divider { hint = "Click next bend · Enter finish" }
	if p.preset == .Repeat { hint = "Type count · Click to place" }
	if p.fit { hint = "Enter to fit · Ctrl+drag to draw" }
	if p.preset==.Repeat && p.count>0 { hint = fmt.tprintf("×%d · %s",p.count,hint) }
	if ok {
		first := len(app.k3.draws)
		if o.kind == .SVG { instr_draw_svg(app,o) }
		else if o.kind == .Arrow { instr_draw_arrow(app,o,-1,-1) }
		else {
			vertices: []Vec2_f64
			if o.kind == .Divider { vertices = artwork_local_points(o,pts[:]) }
			proposal: Property_Change
			if o.kind==.Text { proposal.content = c.text }
			ink_canvas(app,o,ink_geometry(&app.vector_space,o,vertices,proposal),0.65)
			first = len(app.k3.draws) // Ink already carries preview opacity.
		}
		if pointer := art_symbol_pointer(&app.vector_space.str_pool,c,o); pointer.kind==.Arrow {
			hint = "Release to place symbol and pointer"
			instr_draw_arrow(app,pointer,-1,-1)
		}
		for &draw in app.k3.draws[first:] { if draw.color != 0 { draw.color = ui_apply_alpha(draw.color,0.35) } }
		if p.snapped {
			for guide in p.guides {
				origin := Vec2{b.rect.x0,b.rect.y0}
				overlay_line(app,b.rect,canvas_screen(origin,b.pan,b.zoom,guide[0]),canvas_screen(origin,b.pan,b.zoom,guide[1]),0xff008aff,1)
			}
		}
		if o.page == 0 { hint = "Off page · excluded from print" } else { hint = fmt.tprintf("%s · Page %d",hint,o.page) }
	}
	if p.edit!=0 { return }
	pos := app.ui.input.mouse_pos+Vec2{14,16}
	if ok && art_is_symbol(p.preset) {
		box := instr_object_bounds(o)
		r := instr_position(b,box.min,Vec2(box.max-box.min))
		size := ui_measure_text(&app.ui.font,hint)
		pos.x = clamp(pos.x,b.rect.x0,max(b.rect.x0,b.rect.x1-size.x-4))
		pos.y = r.y1+8
		if pos.y+size.y>b.rect.y1 { pos.y = r.y0-size.y-8 }
	}
	ui_emit_text(&app.ui,hint,pos,0xff995522,b.rect)
}

artwork_palette :: proc(app: ^App_State,items: ^[dynamic]Palette_Item,assign := false) {
	action := assign ? Instr_Action.Assign_Asset : Instr_Action.Begin_Artwork
	for title,i in ([9]string{"Step arrow · next chevron gradient","Motion arrow · insertion direction","Divider · dashed separator","Box","Repeat box","Completed box","Fragile · SVG symbol","Warning · SVG symbol","Rotate · SVG symbol"}) {
		append(items,Palette_Item{title,"Add artwork",Cmd_Instr{action=action,preset=Artwork_Preset(i+1)}})
	}
	append(items,Palette_Item{"Text · number or label symbol","Add artwork",Cmd_Instr{action=action,preset=.Text}})
	seen := make(map[u32]bool,context.temp_allocator)
	for o in app.instr.objects {
		if o.kind != .SVG { continue }
		id := instr_svg(o).id
		if seen[id] { continue }
		seen[id] = true
		append(items,Palette_Item{fmt.tprintf("Symbol %d · Used in this project",id),"Add artwork",Cmd_Instr{action=action,preset=.Symbol,id=id}})
	}
	if assign { return }
	if len(app.instr.selected)>1 { append(items,Palette_Item{"Fit box to selection","Add artwork",Cmd_Instr{action=.Fit_Box}}) }
	append(items,Palette_Item{"Page style · All pages","",Cmd_Instr{action=.Page_Style,keep=true}},
		Palette_Item{"Page style · Framed border and gradient number","",Cmd_Instr{action=.Page_Style,id=1}},
		Palette_Item{"Page style · Original","",Cmd_Instr{action=.Page_Style}})
}

artwork_local_points :: proc(o: Instr_Object,pts: []Vec2_f64) -> []Vec2_f64 {
	out := make([]Vec2_f64,len(pts),context.temp_allocator)
	center := instr_object_center(o)
	for p,i in pts { out[i] = rotate_vec2_cw_deg(p-center,-o.angle*180/math.PI)/art_scale(o) }
	return out
}

artwork_world_point :: proc(o: Instr_Object,p: Vec2_f64) -> Vec2_f64 {
	return instr_object_center(o)+rotate_vec2_cw_deg(p*art_scale(o),o.angle*180/math.PI)
}

// Signs identify the moving sides in the box's own coordinates.
BOX_HANDLES := [8]Vec2_f64{{-1,-1},{1,-1},{1,1},{-1,1},{0,-1},{1,0},{0,1},{-1,0}}

artwork_handles :: proc(o: Instr_Object,pts: []Vec2_f64) -> []Vec2_f64 {
	if o.kind != .Frame || len(pts)!=2 { return pts }
	local := artwork_local_points(o,pts)
	center,half := (local[0]+local[1])/2,(local[1]-local[0])/2
	out := make([]Vec2_f64,len(BOX_HANDLES),context.temp_allocator)
	for dir,i in BOX_HANDLES { out[i] = artwork_world_point(o,center+half*dir) }
	return out
}

artwork_hit_handle :: proc(points: []Vec2_f64,m: Vec2_f64,zoom: f32) -> int {
	hit,best := 0,f64(9)
	for pt,i in points {
		d := draw_len(pt-m)*f64(zoom)
		if d<best { hit,best = i+1,d }
	}
	return hit
}

artwork_resize_box :: proc(app: ^App_State,m: Vec2_f64) {
	p := &app.instr.place
	o,dir := p.stamp,BOX_HANDLES[p.handle-1]
	a := art_payload(o)
	local := artwork_local_points(o,[]Vec2_f64{m})[0]
	minimum := art_box_minimum(&app.vector_space,a)
	half := a.size/2
	ends := [2]Vec2_f64{-half,half}
	for sign,axis in dir {
		if sign==0 { continue }
		length := clamp(half[axis]+sign*local[axis],minimum[axis]+1e-6,1e6)
		ends[sign>0 ? 1 : 0][axis] = sign*(length-half[axis])
	}
	for v,i in ends { p.points[i] = artwork_world_point(o,v) }
}

artwork_draw_handles :: proc(app: ^App_State) {
	ui,b,p := &app.ui,&app.instr.board,&app.instr.place
	o,r := p.stamp,b.rect
	origin := Vec2{r.x0,r.y0}
	handles := artwork_handles(o,p.points[:])
	hot := p.handle
	if hot==0 && canvas_under_pointer(app,ui.input.mouse_pos) && !app_is_overlay_modal(app) {
		hot = artwork_hit_handle(handles,canvas_world(origin,b.pan,b.zoom,ui.input.mouse_pos),b.zoom)
	}
	accent := ui_theme_color(ui,.Selection_Outline)
	for pt,i in handles {
		q := canvas_screen(origin,b.pan,b.zoom,pt)
		if o.kind==.Frame && i<4 {
			end := canvas_screen(origin,b.pan,b.zoom,handles[(i+1)%4])
			overlay_line(app,r,q,end,accent,1)
		}
		active := i+1==hot
		if active {
			ui.cursor_kind = .Hand
			if o.kind==.Frame {
				dir := BOX_HANDLES[i]
				angle := math.atan2(dir.y,dir.x)+o.angle
				index := int(math.round(angle*4/math.PI))&3
				cursors := [4]UI_Cursor_Kind{.Size_WE,.Size_NWSE,.Size_NS,.Size_NESW}
				ui.cursor_kind = cursors[index]
			}
		}
		x,y := math.round(q.x),math.round(q.y)
		side := o.kind==.Frame && i>=4
		h := side ? f32(4) : f32(5)
		if active { h += 1 }
		ui_push_quad(&ui.draw_list,{rect={x-h,y-h,x+h,y+h},clip_rect={r.x0,r.y0,r.x1,r.y1},
			color=active ? accent : 0xffffffff,border_color=active ? 0xffffffff : accent,
			flags_border=2<<20,corner_radius=side ? h : 1})
	}
}

artwork_gutter :: proc(s: ^Instr_State,m: Vec2_f64) -> (at: Vec2_f64,guides: [2][2]Vec2_f64,found: bool) {
	at = m
	for axis in 0..<2 {
		j := 1-axis
		lo,hi := m[axis]-50,m[axis]+50
		left,right: Instr_View
		for v in s.views {
			end := v.pos+2*instr_half(v)
			if v.pos[j]>m[j] || end[j]<m[j] { continue }
			if end[axis]<=m[axis] && end[axis]>lo { left,lo = v,end[axis] }
			if v.pos[axis]>=m[axis] && v.pos[axis]<hi { right,hi = v,v.pos[axis] }
		}
		if left.id==0 || right.id==0 || left.page!=right.page || hi-lo<4.4 || abs((hi+lo)/2-m[axis])*f64(s.board.zoom)>12 { continue }
		if found { return m,{},false }
		found = true
		at[axis] = (lo+hi)/2
		for x,i in ([2]f64{lo,hi}) {
			guides[i][0][axis],guides[i][1][axis] = x,x
			guides[i][0][j] = max(left.pos[j],right.pos[j])
			guides[i][1][j] = min((left.pos+2*instr_half(left))[j],(right.pos+2*instr_half(right))[j])
		}
	}
	return
}

artwork_fit_box :: proc(app: ^App_State) -> bool {
	s := &app.instr
	frame := -1
	bounds := make([dynamic]BBox2_f64,context.temp_allocator)
	for id in s.selected {
		if instr_is_map(id) {
			instr_resolve_maps(app)
			page := property_slot(s,instr_map_parent(id))
			if page<0 { return false }
			p := s.objects[page]
			for sheet in s.usage.pages[p.page].sheets {
				if sheet.key!=id { continue }
				x := instr_map_frame(s,sheet)
				append(&bounds,BBox2_f64{p.pos+x.pos,p.pos+x.pos+x.size})
			}
			continue
		}
		i := property_slot(s,id)
		if i<0 { return false }
		if id>>32==0 {
			v := s.views[i]
			append(&bounds,BBox2_f64{v.pos,v.pos+2*instr_half(v)})
			continue
		}
		o := s.objects[i]
		if o.kind==.Page { return false }
		if o.kind==.Frame {
			if frame>=0 { return false }
			frame = i
		} else { append(&bounds,ink_bounds(&app.vector_space,o)) }
	}
	if frame<0 || len(bounds)==0 { app_set_status(app,"Select one box and its contents"); return false }
	o := s.objects[frame]
	b: BBox2_f64
	init := false
	for x in bounds {
		for p in artwork_local_points(o,[]Vec2_f64{x.min,x.max,{x.min.x,x.max.y},{x.max.x,x.min.y}}) {
			bbox2_expand_point(&b,p,&init)
		}
	}
	pad := Vec2_f64{3,3}/art_scale(o)
	return artwork_commit(app,{preset=.Plain,id=o.id,points={artwork_world_point(o,b.min-pad),artwork_world_point(o,b.max+pad)}})
}
