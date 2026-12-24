package main

import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "core:strconv"

// Enum order is the standard Inspector order. Counts only change the group.
Property_Key :: enum u8 {
	None, Part_ID, Pointer_X, Pointer_Y, Page_Number, Format, Layout_Lock, Position_X, Position_Y, Rotation, Scale,
	Box_Width, Box_Height, Height, Size, Symbol, Tint, Border_Width, Border_Color, Edge_Fade,
	Show_Arrow, Arrow_Head, Arrow_Width, Arrow_Color, Motion_Fade, Chevron_Ink, Chevron_Fade,
	Divider_Width, Divider_Ink, Dashed, Dash, Gap, Numbered, Frame_Shape, Corner_Radius, Shadow, Badge,
	Badge_Position, Badge_Size, Badge_Color, Badge_Width, Box_Type, Corner, Repeat_Label, Badge_Text, Text_Fade, Note, Font, Bold, Italic, Alignment,
	Text_Height, Paper, Targets, Sheet_Width, Sheet_Height, Part_Side, Part_Host, Label_Parent, Anchor, Label_Content, Step, Map_Sheet, Map_Source, Map_Scale, Tab, Outlines, Map_X, Map_Y, Part_Color, Engraving, Fade, Xray, Material, Rope_Diameter, Rope_Start, Rope_End, Rope_Color, Intensity,
	Page_Width, Page_Color, Inset, Radius, Number, Number_Corner, Number_Inset, Gradient, Background, Foreground,
}

Property_Set :: bit_set[Property_Key;u128]
Property_Value :: struct { n: f64, text: string }
Property_Row :: struct { count,locked: int, mixed: bool, first: Property_Value }
Property_Summary :: struct {
	rows: [Property_Key]Property_Row,
	keys: [len(Property_Key)]Property_Key,
	count,total: int,
}
Property_Request :: struct {
	key: Property_Key,
	targets: []u64, // Same stable object, view and map keys as Instr_State.selected.
	text: string,
	stamp: u64,
}
Property_Edit :: struct {
	key,menu,hover: Property_Key,
	stamp: u64,
	delta: f64,
	scrubbing: bool,
}
Property_Change :: struct { object: Instr_Object, style: Art_Style, content: string, dots: []Instr_Dot }
Property_Preview :: struct {
	objects: map[u32]Property_Change,
	arrows: [dynamic]Instr_Object,
	frames: map[u32]Property_Change,
	views: map[u32]Instr_View,
	maps: map[u64]Instr_Map_Style,
	details: map[int]Instr_Detail,
	page: Instr_Page_Style,
	valid: bool,
}

property_keys :: proc(o: Instr_Object,a: Art_Style) -> Property_Set {
	keys := Property_Set{.Position_X,.Position_Y,.Rotation,.Scale}
	if o.kind==.Text || o.kind==.SVG || o.kind==.Callout { keys += {.Show_Arrow} }
	if symbol_has_pointer(o) { keys += {.Arrow_Head} }
	typography := Property_Set{.Font,.Text_Height,.Bold,.Italic,.Alignment}
	switch o.kind {
	case .Page: return {.Page_Number,.Format,.Layout_Lock}
	case .Note: keys += typography+{.Note}
	case .Text: keys += typography+{.Badge_Text,.Text_Fade,.Badge_Size,.Badge_Width,.Badge_Color}
	case .Callout:
		keys += {.Part_ID,.Paper,.Targets}
		if !o.arrow_hidden { keys += {.Pointer_X,.Pointer_Y} }
	case .Arrow: keys += {.Arrow_Head,.Arrow_Width,.Arrow_Color,.Motion_Fade}
	case .Check,.Cross: keys += {.Size}
	case .SVG:
		keys += {.Size,.Symbol}
		if a.color!=0 { keys += {.Tint} }
	case .Chevron: keys += {.Chevron_Ink,.Chevron_Fade,.Height}
	case .Divider:
		keys += {.Divider_Width,.Divider_Ink,.Dashed}
		if a.dashed { keys += {.Dash,.Gap} }
	case .Frame:
		keys += {.Box_Width,.Box_Height,.Border_Width,.Border_Color,.Box_Type}
		if a.box != .Plain { keys += {.Corner,.Edge_Fade} }
		if a.box == .Repeat { keys += typography+{.Repeat_Label} }
	case .Inset:
		keys -= {.Rotation}
		keys += {.Numbered,.Border_Width,.Border_Color,.Frame_Shape,.Shadow,.Badge}
		if instr_inset(o).shape == .Rounded { keys += {.Corner_Radius} }
		if a.badge != .None { keys += {.Badge_Position,.Badge_Size} }
		if a.badge == .Text { keys += typography+{.Badge_Text,.Text_Fade,.Badge_Color,.Badge_Width} }
	}
	return keys
}

property_style :: proc(sp: ^String_Pool,o: Instr_Object) -> Art_Style {
	if o.kind >= .Frame || o.kind == .Inset || o.kind == .Note { return art_style(sp,o) }
	if o.kind == .SVG { return {color=svg_single_color(sp,instr_svg(o).id)} }
	return {}
}

property_value :: proc(sp: ^String_Pool,o: Instr_Object,a: Art_Style,k: Property_Key) -> (v: Property_Value) {
	scale := art_scale(o)
	#partial switch k {
	case .Page_Number: v.n = f64(o.page)
	case .Format: v.n = f64(o.format)
	case .Layout_Lock: v.n = o.layout_locked ? 1 : 0
	case .Position_X: v.n = o.pos.x
	case .Position_Y: v.n = o.pos.y
	case .Pointer_X: v.n = instr_callout(o).offset.x
	case .Pointer_Y: v.n = instr_callout(o).offset.y
	case .Rotation: v.n = o.angle*180/math.PI
	case .Scale: v.n = scale*100
	case .Symbol: v.text = fmt.tprintf("SVG %d",instr_svg(o).id)
	case .Tint: v.n = f64(instr_svg(o).tint)
	case .Size: h := instr_object_half(o); v.n = 2*max(h.x,h.y)
	case .Box_Width: v.n = a.size.x*scale
	case .Box_Height,.Height: v.n = a.size.y*scale
	case .Border_Width,.Divider_Width: v.n = o.kind == .Inset ? a.width : a.width*scale
	case .Border_Color,.Divider_Ink,.Chevron_Ink: v.n = f64(a.color)
	case .Edge_Fade,.Chevron_Fade: v.n = a.fade*scale
	case .Dashed: v.n = a.dashed ? 1 : 0
	case .Dash: v.n = a.dash*scale
	case .Gap: v.n = a.gap*scale
	case .Show_Arrow: v.n = (o.kind==.Arrow || o.kind==.Callout) && !o.arrow_hidden ? 1 : 0
	case .Arrow_Head: v.n = f64(instr_arrow(o).head)
	case .Arrow_Width: v.n = instr_arrow(o).width*scale
	case .Arrow_Color: v.n = f64(instr_arrow(o).color)
	case .Motion_Fade: v.n = instr_arrow(o).fade ? 1 : 0
	case .Corner_Radius: v.n = f64(instr_inset(o).radius)
	case .Frame_Shape: v.n = f64(instr_inset(o).shape)
	case .Shadow: v.n = instr_inset(o).shadow ? 1 : 0
	case .Badge: v.n = f64(a.badge)
	case .Badge_Size: v.n = o.kind==.Text ? a.diameter*scale : a.diameter
	case .Badge_Color: v.n = f64(art_badge_style(o,a).color)
	case .Badge_Width: v.n = o.kind==.Text ? a.width*scale : art_badge_style(o,a).width
	case .Text_Fade: v.n = a.fade*100
	case .Badge_Position,.Corner: v.n = f64(a.corner)
	case .Box_Type: v.n = f64(a.box)
	case .Repeat_Label,.Badge_Text: v.text = art_label(a,o.kind != .Frame,sp)
	case .Note:
		n := 0
		for n<len(o.text) && o.text[n]!=0 { n += 1 }
		buf := o.text
		v.text = strings.clone(string(buf[:n]),context.temp_allocator)
	case .Font:
		if o.kind == .Note && o.note_style == 0 { return {text="Arial"} }
		v.text = str_pool_get(sp,a.family)
		if v.text == "" { fonts := TEXT_FONTS; v.text = fonts[a.style&TEXT_FONT_MASK] }
	case .Text_Height: v.n = o.kind == .Inset ? a.height : a.height*scale
	case .Bold: v.n = a.style&TEXT_BOLD != 0 ? 1 : 0
	case .Italic: v.n = a.style&TEXT_ITALIC != 0 ? 1 : 0
	case .Alignment: v.n = text_alignment(a.style)*2
	case .Paper: v.n = o.callout_paper ? 1 : 0
	case .Targets: v.n = f64(instr_dot_count(sp,instr_callout(o)))
	}
	return
}

property_offer :: proc(summary: ^Property_Summary,key: Property_Key,v: Property_Value) {
	r := &summary.rows[key]
	if r.count == 0 { r.first = v }
	else if r.first != v { r.mixed = true }
	r.count += 1
}

property_sort :: proc(summary: ^Property_Summary) {
	summary.count = 0
	for k in Property_Key {
		n := summary.rows[k].count
		if n == 0 { continue }
		i := summary.count
		for i>0 && summary.rows[summary.keys[i-1]].count<n {
			summary.keys[i] = summary.keys[i-1]
			i -= 1
		}
		summary.keys[i] = k
		summary.count += 1
	}
}

property_summary :: proc(app: ^App_State,marks: []int) -> (summary: Property_Summary) {
	sp := &app.vector_space.str_pool
	summary.total = len(app.instr.selected)
	for i in marks {
		o := app.instr.objects[i]
		a := property_style(sp,o)
		for k in property_keys(o,a) {
			source := o
			if (k==.Arrow_Head || k==.Show_Arrow) && symbol_has_pointer(o) {
				slot := symbol_pointer_slot(&app.instr,o)
				if slot<0 { continue }
				source = app.instr.objects[slot]
			}
			v := property_value(sp,source,a,k)
			if k==.Pointer_X || k==.Pointer_Y {
				axis := k==.Pointer_X ? 0 : 1
				x := instr_callout(o)
				if app.instr.leader>0 && summary.total==1 {
					member,ok := instr_leader_at(sp,x,app.instr.leader)
					if !ok { continue }
					v.n = member.offset[axis]+app.instr.edit.leader_delta[axis]
				} else if x.extra!=0 {
					it := instr_callout_dots(sp,x)
					for instr_next_dot(&it,&x) {
						if x.offset[axis]!=v.n { summary.rows[k].mixed = true; break }
					}
				}
			}
			if k==.Part_ID { v.text = instr_callout_text(app,instr_callout(o)) }
			property_offer(&summary,k,v)
			if k==.Format && o.layout_locked { summary.rows[k].locked += 1 }
		}
	}
	for id in app.instr.selected {
		if instr_is_map(id) {
			m := instr_map_style(&app.instr,id)
			idx := vector_space_find_by_id(&app.vector_space,u32(id))
			if idx>=0 {
				buf: [2]u8
				sheet := sheet_rank_to_str(app.vector_space.items[idx].sheet_rank,&buf)
				property_offer(&summary,.Map_Sheet,{text=strings.clone(sheet,context.temp_allocator)})
			}
			property_offer(&summary,.Map_Source,{text=app.instr.manual_maps ? "Manual" : "Automatic"})
			for k in MAP_PROPERTIES { property_offer(&summary,k,{n=property_map(&m,k)}) }
		} else if id>>32 == 0 {
			if i := property_slot(&app.instr,id); i>=0 {
				v := app.instr.views[i]
				property_offer(&summary,.Step,{text=instr_number_text(instr_number(&app.instr,i))})
				for k in VIEW_PLACEMENT { property_offer(&summary,k,{n=property_view(&v,k)}) }
				o := step_frame_object(sp,v)
				a := art_style(sp,o)
				for k in property_keys(o,a)-VIEW_PLACEMENT { property_offer(&summary,k,property_value(sp,o,a,k)) }
			}
		}
	}
	property_sort(&summary)
	return
}

property_choices :: proc(k: Property_Key) -> []string {
	#partial switch k {
	case .Arrow_Head: @(static) names := []string{"Arrow","Bullet","Square"}; return names
	case .Box_Type: @(static) names := []string{"Plain","Repeat","Completed"}; return names
	case .Badge: @(static) names := []string{"None","Bang","Cross","Checkmark","Text"}; return names
	case .Frame_Shape: @(static) names := []string{"Rectangle","Rounded","Circle"}; return names
	case .Corner,.Badge_Position,.Number_Corner: @(static) names := []string{"Bottom right","Bottom left","Top left","Top right"}; return names
	case .Alignment: @(static) names := []string{"Left","Center","Right"}; return names
	case .Format: @(static) names := []string{"Booklet","A4 landscape","A4 portrait","Letter landscape","Letter portrait"}; return names
	}
	return nil
}

property_bool :: proc(k: Property_Key) -> bool {
	return k in Property_Set{.Show_Arrow,.Tab,.Outlines,.Layout_Lock,.Motion_Fade,.Dashed,.Numbered,.Shadow,.Bold,.Italic,.Paper,.Number,.Gradient}
}

property_color :: proc(k: Property_Key) -> bool {
	return k in Property_Set{.Rope_Color,.Tint,.Arrow_Color,.Badge_Color,.Border_Color,.Divider_Ink,.Chevron_Ink,.Page_Color,.Background,.Foreground}
}

property_text :: proc(k: Property_Key) -> bool {
	return k in Property_Set{.Symbol,.Badge_Text,.Repeat_Label,.Note,.Font}
}

property_parse :: proc(k: Property_Key,text: string,old: Property_Value) -> (v: Property_Value,ok: bool) {
	if (k==.Pointer_X || k==.Pointer_Y) && text=="reset" { return {text=text},true }
	if property_text(k) { return {text=text},len(text)>0 && len(text)<=UI_TEXT_INPUT_CAP }
	if property_color(k) {
		rgb,valid := instr_color(text)
		return {n=f64(rgb)},valid && (rgb!=0 || k == .Tint || k == .Rope_Color)
	}
	if property_bool(k) {
		if text=="true" || text=="on" || text=="1" { return {n=1},true }
		return {},text=="false" || text=="off" || text=="0"
	}
	if choices := property_choices(k); len(choices)>0 {
		for name,i in choices { if name == text { return {n=f64(i)},true } }
		n,valid := strconv.parse_int(text)
		return {n=f64(n)},valid && n>=0 && n<len(choices)
	}
	v.n,ok = parse_length_mm(text,old.n)
	return v,ok && abs(v.n)<1e7
}

property_manual :: proc(p: Instr_Page_Style) -> Instr_Page_Style {
	if p.version != 0 { return p }
	x := framed_page()
	x.width,x.gradient,x.number_inset = 0,false,0
	return x
}

property_global :: proc(p: ^Instr_Page_Style,k: Property_Key,v: ^f64 = nil) -> f64 {
	#partial switch k {
	case .Page_Width: if v != nil { p.width = v^ }; return p.width
	case .Page_Color: if v != nil { p.color = u32(v^) }; return f64(p.color)
	case .Inset: if v != nil { p.inset = v^ }; return p.inset
	case .Radius: if v != nil { p.radius = v^ }; return p.radius
	case .Number: if v != nil { p.hidden = v^ == 0 }; return p.hidden ? 0 : 1
	case .Number_Corner: if v != nil { p.corner = Art_Corner(v^) }; return f64(p.corner)
	case .Number_Inset: if v != nil { p.number_inset = v^ }; return p.number_inset
	case .Gradient: if v != nil { p.gradient = v^ != 0 }; return p.gradient ? 1 : 0
	case .Background: if v != nil { p.background = u32(v^) }; return f64(p.background)
	case .Foreground: if v != nil { p.foreground = u32(v^) }; return f64(p.foreground)
	}
	return 0
}

property_plan :: proc(app: ^App_State,base: Instr_Object,style: Art_Style,k: Property_Key,v: Property_Value,preview: bool) -> (change: Property_Change,ok: bool) {
	sp := &app.vector_space.str_pool
	o,a := base,style
	n,scale := v.n,art_scale(o)
	center := o.pos+instr_object_half(o)
	#partial switch k {
	case .Position_X: o.pos.x = n
	case .Position_Y: o.pos.y = n
	case .Pointer_X,.Pointer_Y:
		x := instr_callout(o)
		if !property_set_pointer(app,o,&x,k,v) { return }
		instr_set_callout(&o,x)
		return {object=o},true
	case .Rotation: o.angle = n*math.PI/180
	case .Scale: o.scale = n/100
	case .Symbol,.Tint:
		g := instr_svg(o)
		if k == .Tint { g.tint = u32(v.n) }
		else {
			replacement := property_symbol(app,v.text)
			if replacement.kind!=.SVG { return }
			next := instr_svg(replacement)
			if svg_single_color(sp,next.id)!=0 { next.tint = g.tint }
			g = next
		}
		o.text = art_stamp(g).text
	case .Size: h := instr_object_half(o); o.scale = scale*n/(2*max(h.x,h.y))
	case .Layout_Lock: o.layout_locked = n!=0
	case .Format:
		if o.layout_locked || !page_style_fits(app.instr.page_style,Instr_Format(n)) { return }
		o.format = Instr_Format(n)
	case .Box_Width: a.size.x = n/scale
	case .Box_Height: a.size.y = n/scale
	case .Height: a.size = {n*0.2/scale,n/scale}
	case .Border_Width,.Divider_Width: a.width = o.kind == .Inset ? f64(f32(n)) : n/scale
	case .Border_Color,.Divider_Ink,.Chevron_Ink: a.color = u32(n)
	case .Edge_Fade,.Chevron_Fade: a.fade = n/scale
	case .Dash: a.dash = n/scale
	case .Gap: a.gap = n/scale
	case .Dashed: a.dashed = n!=0
	case .Show_Arrow: o.arrow_hidden = n==0
	case .Arrow_Head,.Arrow_Width,.Arrow_Color,.Motion_Fade:
		x := instr_arrow(o)
		if k == .Arrow_Head { x.head = Arrow_Head(n) }
		if k == .Arrow_Width { x.width = n/scale }
		if k == .Arrow_Color { x.color = u32(n) }
		if k == .Motion_Fade { x.fade = n!=0 }
		if !(x.width>0 && x.width<1e6) { return }
		instr_pack_arrow(&o,x)
	case .Corner_Radius:
		x := instr_inset(o)
		if !(n >= 0 && n <= instr_object_half(o).y) { return }
		x.radius = f32(n)
		instr_pack_inset(&o,x)
	case .Frame_Shape,.Shadow:
		x := instr_inset(o)
		if k == .Frame_Shape { x.shape = Step_Shape(n) } else { x.shadow = n!=0 }
		x.styled = true
		instr_pack_inset(&o,x)
	case .Badge:
		if Badge_Type(n)==.Text && a.badge!=.Text && a.label==0 && a.family==0 && a.height==8 && a.style==0 && a.fade==0 {
			art_text_defaults(sp,&a)
		}
		a.badge = Badge_Type(n)
	case .Badge_Size: a.diameter = o.kind==.Text ? n/scale : n
	case .Badge_Color:
		if o.kind==.Text { a.color = u32(n) } else { a.badge_color = u32(n) }
	case .Badge_Width:
		if o.kind==.Text { a.width = n/scale } else { a.badge_width,a.custom_width = n,true }
	case .Text_Fade:
		if !(n>=0 && n<=100) { return }
		a.fade = n/100
	case .Badge_Position,.Corner: a.corner = Art_Corner(n)
	case .Box_Type: a.box = Box_Type(n)
	case .Text_Height: a.height = o.kind == .Inset ? n : n/scale
	case .Bold,.Italic:
		flag := k == .Bold ? TEXT_BOLD : TEXT_ITALIC
		a.style = (a.style &~ flag) | (n == 0 ? 0 : flag)
	case .Alignment: a.style = (a.style &~ TEXT_ALIGN_MASK) | u8(n)<<4
	case .Repeat_Label,.Badge_Text:
		if preview { change.content = v.text }
		else { a.label = str_pool_intern(sp,v.text) }
	case .Font:
		a.style &~= TEXT_FONT_MASK
		if idx := stroke_font_index(v.text); idx>=0 { a.family = 0; a.style |= u8(idx) }
		else { a.family = str_pool_intern(sp,v.text) }
	case .Note:
		if len(v.text)>len(o.text) { return }
		o.text = {}
		copy(o.text[:],transmute([]u8)v.text)
	case .Paper: o.callout_paper = n!=0
	case: return
	}
	if (k == .Scale || k == .Size) && !(o.scale>0 && o.scale<=1e6) { return }
	if o.kind == .Note && (k in Property_Set{.Font,.Bold,.Italic,.Alignment,.Text_Height}) {
		if !(a.height>=1 && a.height<=1000) { return }
		if o.note_style==0 && k!=.Font { a.family = str_pool_intern(sp,"Arial") }
		if !preview { o.note_style = art_intern(sp,a) }
	}
	if o.kind >= .Frame || o.kind == .Inset {
		if o.kind==.Text && (k in Property_Set{.Badge_Text,.Badge_Size,.Badge_Width,.Border_Width,.Font,.Bold,.Italic,.Alignment,.Text_Height}) {
			if !(a.height>=1 && a.height<=1000) { return }
			art_text_size(&app.vector_space,&a,change.content)
		}
		if !art_style_valid(sp,o.kind,a) || !art_fits(&app.vector_space,o,a,change.content) { return }
		if o.kind != .Inset || !preview { art_pack(sp,&o,a) }
	}
	if k != .Position_X && k != .Position_Y && o.kind != .Page {
		o.pos = center-instr_object_half(o)
	}
	if k == .Position_X || k == .Position_Y { o.page = instr_host(&app.instr,instr_object_center(o)) }
	change.object,change.style = o,a
	return change,true
}

property_stamp :: proc(app: ^App_State) -> u64 {
	s := &app.instr
	h := s.generation+u64(app.undo_cursor+1)*0x9e3779b9+1
	if s.leader!=0 { h = property_mix(h,u64(s.leader)) }
	if app.undo_cursor>=0 { h = property_mix(h,app.undo_stack[app.undo_cursor].gen) }
	if s.manual_scope { return property_mix(h,3) }
	if s.step_scope {
		h = property_mix(h,s.rope_nodes ? 2 : 1)
		if !instr_draft(s) { h = property_mix(h,u64(s.views[s.active].id)) }
		for id in s.rope_ids { h = property_mix(h,id) }
		for key,i in s.keys { if app.selected_parts[i] { h = property_mix(h,key) } }
	} else { for id in s.selected { h = property_mix(h,id) } }
	return h
}

property_resolve :: proc(app: ^App_State,req: ^Property_Request,preview := false) -> (plan: Property_Preview) {
	s,sp := &app.instr,&app.vector_space.str_pool
	if req == nil || req.key == .None || req.stamp != 0 && req.stamp != property_stamp(app) { return }
	k := req.key
	if k==.Page_Number || k==.Part_ID || k==.Targets || k==.Step || k==.Map_Sheet || k==.Map_Source { return }
	if k >= .Page_Width {
		if len(req.targets)>0 { return }
		p := property_manual(s.page_style)
		old := property_global(&p,k)
		v,ok := property_parse(k,req.text,{n=old})
		if !ok { return }
		_ = property_global(&p,k,&v.n)
		plan.page,plan.valid = old == v.n ? s.page_style : p,page_style_valid(s,p)
		return
	}
	if k in DETAIL_PROPERTIES { return property_details(app,req) }
	if k == .Position_X || k == .Position_Y || k == .Scale { _ = art_index(app) }
	targets := s.selected
	if len(req.targets)>0 {
		targets = make(map[u64]bool,len(req.targets),context.temp_allocator)
		for id in req.targets { targets[id] = true }
	}
	count,failures := 0,0
	first: u32
	slots := make([dynamic]int,0,len(targets),context.temp_allocator)
	for id in targets {
		if instr_is_map(id) {
			if k not_in MAP_PROPERTIES { continue }
			if len(req.targets)>0 {
				instr_resolve_maps(app)
				page := property_slot(s,instr_map_parent(id))
				if page<0 || s.objects[page].kind!=.Page || s.maps_disabled { return }
				found := false
				for sheet in s.usage.pages[s.objects[page].page].sheets { if sheet.key==id { found = true; break } }
				if !found { return }
			}
			count += 1
			m := instr_map_style(s,id)
			old := property_map(&m,k)
			v,ok := property_parse(k,req.text,{n=old})
			if !ok { return }
			if v.n==old { continue }
			_ = property_map(&m,k,&v.n)
			if !instr_map_valid(m) { return }
			if plan.maps==nil { plan.maps = make(map[u64]Instr_Map_Style,context.temp_allocator) }
			plan.maps[id] = m
			continue
		}
		i := property_slot(s,id)
		if i<0 { return }
		if id>>32==0 {
			if k not_in VIEW_PROPERTIES { continue }
			count += 1
			view := s.views[i]
			if k in VIEW_PLACEMENT {
				old := property_view(&view,k)
				v,ok := property_parse(k,req.text,{n=old})
				if !ok || k == .Scale && (v.n<5 || v.n>1000) { return }
				if v.n == old { continue }
				_ = property_view(&view,k,&v.n)
				if k != .Numbered { view.page = instr_host(s,view.pos+instr_half(view)) }
			} else {
				o := step_frame_object(sp,view)
				a := art_style(sp,o)
				if k not_in property_keys(o,a) { count -= 1; continue }
				old := property_value(sp,o,a,k)
				value,ok := property_parse(k,req.text,old)
				if !ok { return }
				if value == old { continue }
				change,valid := property_plan(app,o,a,k,value,preview)
				if !valid { return }
				x := instr_inset(change.object)
				view.shape,view.shadow,view.frame_style = x.shape,x.shadow,x._reserved
				if view.shape == .Circle && view.square == 0 {
					// Preserve the height and center of pre-square camera frames.
					h := instr_half(view)
					view.square,view.scale = 1,h.y/90
					view.pos.x += h.x-h.y
					change.object.pos,change.object.scale = view.pos,view.scale*3
					x.wide = false
					instr_pack_inset(&change.object,x)
				}
				if preview {
					if plan.frames == nil { plan.frames = make(map[u32]Property_Change,context.temp_allocator) }
					plan.frames[view.id] = change
				}
			}
			if plan.views==nil { plan.views = make(map[u32]Instr_View,context.temp_allocator) }
			plan.views[view.id] = view
		} else { append(&slots,i) }
	}
	plan.objects = make(map[u32]Property_Change,len(slots),context.temp_allocator)
	if k==.Show_Arrow { slice.sort(slots[:]) } // Assign new pointer IDs in canvas order.
	parsed,valid := false,false
	last,result: Property_Value
	for i in slots {
		o := s.objects[i]
		if k==.Show_Arrow && (o.kind==.Text || o.kind==.SVG) {
			value,ok := property_parse(k,req.text,{})
			if !ok { return }
			count += 1
			if slot := symbol_pointer_slot(s,o); slot>=0 {
				arrow := s.objects[slot]
				if arrow.arrow_hidden == (value.n==0) { continue }
				arrow.arrow_hidden = value.n==0
				plan.objects[arrow.id] = {object=arrow}
			} else if value.n!=0 {
				if len(plan.arrows)>=int(max(u32)-s.next_object) { return }
				arrow := symbol_default_pointer(app,o)
				if arrow.kind!=.Arrow { return }
				if plan.arrows==nil { plan.arrows = make([dynamic]Instr_Object,context.temp_allocator) }
				arrow.id = s.next_object+u32(len(plan.arrows))+1
				o.pointer_id = arrow.id
				append(&plan.arrows,arrow)
				plan.objects[o.id] = {object=o}
			}
			continue
		}
		if k==.Arrow_Head && symbol_has_pointer(o) {
			slot := symbol_pointer_slot(s,o)
			if slot<0 { continue }
			o = s.objects[slot]
		}
		a := property_style(sp,o)
		// Older scripts used the frame border names for standalone text.
		if k not_in property_keys(o,a) && !(req.stamp==0 && o.kind==.Text && (k==.Border_Width || k==.Border_Color)) { continue }
		count += 1
		if (k==.Pointer_X || k==.Pointer_Y) && instr_callout(o).extra!=0 {
			at := len(req.targets)==0 && len(targets)==1 ? s.leader : 0
			change,ok := property_pointer_plan(app,o,req,at)
			if ok {
				if change.object!=o || len(change.dots)>0 { plan.objects[o.id] = change }
			} else {
				if failures==0 { first = o.id }
				failures += 1
			}
			continue
		}
		old := property_value(sp,o,a,k)
		if !parsed || last.n!=old.n {
			result,valid = property_parse(k,req.text,old)
			parsed,last = true,old
		}
		v := result
		if valid && v == old { continue }
		if valid {
			change,ok := property_plan(app,o,a,k,v,preview)
			if ok {
				if preview || change.object != o { plan.objects[o.id] = change }
				continue
			}
		}
		if failures == 0 { first = o.id }
		failures += 1
	}
	// Include dependent arrows in the same proposal, history groups and commit.
	for slot in slots {
		o := s.objects[slot]
		if !symbol_has_pointer(o) { continue }
		change,changed := plan.objects[o.id]
		if !changed { continue }
		symbol := change.object
		if o.pos==symbol.pos && o.angle==symbol.angle && o.scale==symbol.scale && instr_object_half(o)==instr_object_half(symbol) { continue }
		i := symbol_pointer_slot(s,o)
		if i<0 { continue }
		pointer := s.objects[i]
		if next,ok := plan.objects[pointer.id]; ok { pointer = next.object }
		symbol_follow(symbol,&pointer)
		plan.objects[pointer.id] = {object=pointer}
	}
	if failures>0 && !preview { app_set_status(app,"Invalid %v on object %d · %d failed",k,first,failures) }
	plan.valid = failures==0 && count>0 && (len(req.targets)==0 || count==len(targets))
	return
}

property_commit :: proc(app: ^App_State,req: ^Property_Request) -> bool {
	plan := property_resolve(app,req)
	if !plan.valid { return false }
	s := &app.instr
	if req.key >= .Page_Width { page_style_set(s,plan.page); return true }
	for id,change in plan.objects {
		slot := property_slot(s,1<<32|u64(id))
		s.objects[slot] = change.object
		if len(change.dots)>0 { instr_pack_callout(app,&s.objects[slot],instr_callout(change.object),change.dots) }
		art_changed_slot(s,slot)
		if change.object.arrow_hidden {
			if change.object.kind==.Callout { s.leader = 0 }
			if change.object.kind==.Arrow { delete_key(&s.selected,instr_object_id(change.object)) }
		}
	}
	if len(plan.arrows)>0 {
		s.object_edits = nil
		append(&s.objects,..plan.arrows[:])
		s.next_object += u32(len(plan.arrows))
	}
	s.changed = len(plan.objects)>0 || len(plan.views)>0 || len(plan.details)>0
	for i,d in plan.details { s.details[i] = d }
	resized := false
	ratios: map[u32]f64
	if req.key == .Scale && len(plan.views)>0 { ratios = make(map[u32]f64,context.temp_allocator) }
	for id,view in plan.views {
		slot := property_slot(s,u64(id))
		if ratios != nil { ratios[id] = instr_half(view).x/instr_half(s.views[slot]).x }
		resized = resized || s.views[slot].square != view.square
		s.views[slot] = view
	}
	for _,m in plan.maps { instr_set_map(s,m) }
	if len(plan.views)>0 && req.key == .Numbered {
		_ = instr_import_labels(s)
		s.usage.valid,s.usage.mapped = false,false
	} else if len(plan.views)>0 && (req.key in VIEW_PLACEMENT || resized) {
		s.indexed,s.usage.mapped = -1,false
		instr_follow_callouts(s,ratios)
	}
	if req.key == .Format && s.changed { s.usage.mapped = false }
	return true
}

property_page :: proc(app: ^App_State) -> Instr_Page_Style {
	if app.instr.proposal.valid && app.instr.proposal.objects == nil && app.instr.proposal.details == nil { return app.instr.proposal.page }
	return app.instr.page_style
}

property_preview :: proc(app: ^App_State,base: Instr_Object) -> Instr_Object {
	if app.instr.proposal.valid {
		if change,ok := app.instr.proposal.objects[base.id]; ok { return change.object }
	}
	return base
}

PROPERTY_FONT :: max(u32)-1

property_command :: proc(app: ^App_State,text: string) -> Command {
	e := &app.instr.property
	req := new(Property_Request,context.temp_allocator)
	req^ = {key=e.key,text=strings.clone(text,context.temp_allocator),stamp=e.stamp}
	return Cmd_Instr{action=.Property,property=req}
}

property_choose_font :: proc(app: ^App_State,name: string) {
	if app.font_menu_item == PROPERTY_FONT {
		app_push_command(app,property_command(app,name))
	} else if arrange_edit_current(app,app.font_stamp) { app_push_command(app,Cmd_Format_Text{family=name,mask=TEXT_FONT_MASK}) }
}

property_proposal :: proc(app: ^App_State) -> Property_Preview {
	s,e := &app.instr,&app.instr.property
	if e.key == .None { return {} }
	req := Property_Request{key=e.key,stamp=e.stamp}
	if app.inspector_edit.field == .Entity_Property { req.text = ui_text_input_str(&app.inspector_edit.input) }
	else if s.editing_color && s.color_action == .Property && app.color_picker.changed { req.text = ui_text_input_str(&s.note) }
	else if e.scrubbing { req.text = fmt.tprintf("$+(%.5f)",e.delta) }
	else { return {} }
	return property_resolve(app,&req,true)
}

property_row :: proc(app: ^App_State,panel: u32,k: Property_Key,row: Property_Row,alignment: f32 = 0) {
	s,ui,e,ed := &app.instr,&app.ui,&app.instr.property,&app.inspector_edit
	name,_ := strings.replace_all(fmt.tprintf("%v",k),"_"," ",context.temp_allocator)
	#partial switch k {
	case .Page_Width: name = "Page border width (mm)"
	case .Page_Color: name = "Page border color"
	case .Frame_Shape: name = "Frame shape"
	case .Corner_Radius: name = "Corner radius (mm)"
	case .Badge_Size: name = "Badge size (mm)"
	case .Badge_Color: name = "Badge color"
	case .Badge_Width: name = "Badge outline (mm)"
	case .Arrow_Head: name = "Arrow head"
	case .Show_Arrow: name = "Show arrow"
	case .Pointer_X: name = "Pointer offset X (mm)"
	case .Pointer_Y: name = "Pointer offset Y (mm)"
	case .Text_Fade: name = "Text fade (%)"
	case .Border_Width: name = "Border width (mm)"
	case .Border_Color: name = "Border color"
	case .Scale: name = "Scale (%)"
	case .Text_Height: name = "Height (mm)"
	case .Number: name = "Show number"
	case .Paper: name = "Callout paper"
	case .Targets: name = "Part targets"
	case .Rope_Start: name = "Geometry start (%)"
	case .Rope_End: name = "Geometry end (%)"
	case .Rope_Diameter: name = "Diameter (mm)"
	case .Intensity: name = "X-ray intensity (%)"
	case .Map_Scale: name = "Map scale (%)"
	}
	key := fmt.tprintf("###property_%d_%d",panel,int(k))
	n := row.first.n
	if property_bool(k) {
		hover: bool
		if insp_checkbox(ui,key,n!=0,row.mixed,name,&hover) {
			e^ = {key=k,stamp=property_stamp(app)}
			app_push_command(app,property_command(app,row.mixed || n==0 ? "on" : "off"))
		}
		if hover { e.hover = k }
		return
	}
	if property_color(k) {
		insp_color_picker(app,panel,name,.Property,u32(n),row.mixed,u32(k))
		return
	}
	choices := property_choices(k)
	is_text := property_text(k)
	value := is_text ? row.first.text : fmt.tprintf("%.2f",n)
	if len(choices)>0 { value = choices[int(n)] }
	if k == .Page_Number || k == .Targets { value = fmt.tprintf("%d",int(n)) }
	if (k in Property_Set{.Step,.Part_ID,.Map_Sheet,.Map_Source}) { value = row.first.text }
	if row.mixed { value = "Mixed" }
	if row.locked>0 {
		insp_kv_row(ui,key,name,value)
		_ = ui_label(ui,fmt.tprintf("Layout locked on %d pages",row.locked),true)
		return
	}
	if k == .Page_Number || k == .Targets || k == .Step || (k in Property_Set{.Part_ID,.Map_Sheet,.Map_Source}) {
		insp_kv_row(ui,key,name,value)
		return
	}
	if k == .Repeat_Label || k == .Badge_Text || k == .Note {
		_ = ui_label(ui,name,true)
		active := ed.field==.Entity_Property && e.key==k
		insp_multiline(app,key,.Entity_Property,u32(k),value,active,row.mixed,alignment,1)
		if active && !property_proposal(app).valid { _ = ui_label(ui,"Check text and available space",true) }
		return
	}
	if ed.field == .Entity_Property && e.key == k {
		ed.text_rect = insp_input(ui,key,name,&ed.input)
		if !property_proposal(app).valid { _ = ui_label(ui,"Invalid value for this selection",true) }
		return
	}
	menu := len(choices)>0 || k == .Symbol
	sig,label := insp_value(ui,key,name,value,numeric=!menu && !is_text,menu=menu)
	if sig.right_clicked && (k==.Pointer_X || k==.Pointer_Y) {
		e^ = {key=k,stamp=property_stamp(app)}
		app_push_command(app,property_command(app,"reset"))
		return
	}
	if sig.hovering { e.hover = k }
	if delta,scrub := insp_scrub(ui,sig,k == .Border_Width || k == .Badge_Width || k == .Page_Width ? 0.01 : 0.1,e.scrubbing && e.key==k); scrub && !menu && !is_text {
		if !e.scrubbing { e^ = {key=k,stamp=property_stamp(app)} }
		e.scrubbing,e.delta = true,delta
		label.label = row.mixed ? fmt.tprintf("%+.2f",delta) : fmt.tprintf("%.2f",n+delta)
		if sig.released {
			app_push_command(app,property_command(app,fmt.tprintf("$+(%.5f)",delta)))
			e.scrubbing = false
		}
	} else if sig.clicked {
		e^ = {key=k,stamp=property_stamp(app),menu=e.menu==k ? k : .None}
		if menu { e.menu = e.menu == k ? .None : k }
		else {
			ed.field,ed.item_id,ed.arrange_stamp = .Entity_Property,u32(k),0
			ed.input.multiline = false
			ui_text_input_set(&ed.input,is_text ? (row.mixed ? "" : value) : row.mixed ? "$" : fmt.tprintf("%v",n))
			ed.input.mark,ed.input.cursor = 0,ed.input.len
		}
	}
	if e.menu == k {
		if k == .Symbol {
			names := make([dynamic]string,context.temp_allocator)
			append(&names,"Fragile","Warning","Rotate")
			seen := make(map[u32]bool,context.temp_allocator)
			for o in s.objects {
				if o.kind != .SVG { continue }
				id := instr_svg(o).id
				if !seen[id] { append(&names,fmt.tprintf("SVG %d",id)); seen[id] = true }
			}
			choices = names[:]
		}
		for choice,i in choices {
			if ui_list_item(ui,fmt.tprintf("%s###property_option_%d_%d",choice,int(k),i),!row.mixed && n==f64(i)).clicked {
				e.key,e.menu = k,.None
				app_push_command(app,property_command(app,choice))
			}
		}
	}
}

property_manual_panel :: proc(app: ^App_State,panel: u32) {
	ui := &app.ui
	ui_section_header(ui,"manual_style","MANUAL · ALL PAGES","")
	p := property_manual(app.instr.page_style)
	for k in Property_Key {
		if k < .Page_Width || p.hidden && k > .Number { continue }
		property_row(app,panel,k,{count=1,first={n=property_global(&p,k)}})
	}
	if !app.instr.maps_disabled { insp_field_row(app,panel,0,.Map_Size,"All maps (%)") }
}

property_panel :: proc(app: ^App_State,panel: u32) -> bool {
	s,ui := &app.instr,&app.ui
	s.property.hover = .None
	if app.inspector_edit.field==.Entity_Property || s.property.scrubbing || s.property.menu!=.None || app.font_menu_item==PROPERTY_FONT ||
	   s.editing_color && s.color_action==.Property { s.property.hover = s.property.key }
	if len(s.selected)==0 { property_manual_panel(app,panel); return true }
	selected := make([dynamic]int,context.temp_allocator)
	for id in s.selected {
		if id>>32==1 { if i := property_slot(s,id); i>=0 { append(&selected,i) } }
	}
	marks := selected[:]
	for id in s.selected { if instr_is_map(id) { instr_resolve_maps(app); break } }
	summary := property_summary(app,marks)
	align := summary.rows[.Alignment]
	last := 0
	for k in summary.keys[:summary.count] {
		r := summary.rows[k]
		if r.count != last && summary.total>1 {
			ui_section_header(ui,fmt.tprintf("coverage_%d",r.count),fmt.tprintf("%d of %d",r.count,summary.total),"")
		}
		last = r.count
		#partial switch k {
		case .Font: inspector_font_button(app,panel,PROPERTY_FONT,r.mixed ? "Mixed" : r.first.text)
		case .Bold: inspector_text_format(app,panel,r,summary.rows[.Italic],align,true)
		case .Italic,.Alignment:
		case: property_row(app,panel,k,r,align.mixed ? 0 : f32(align.first.n)*0.5)
		}
		if k==.Pointer_Y && (r.mixed || summary.rows[.Pointer_X].mixed || r.first.n!=0 || summary.rows[.Pointer_X].first.n!=0) {
			_ = ui_label(ui,"Right-click an offset to reset both",true)
		}
	}
	if summary.rows[.Page_Number].count>0 { property_manual_panel(app,panel) }
	else if summary.rows[.Map_Scale].count>0 {
		ui_section_header(ui,"manual_maps","MANUAL · ALL PAGES","")
		insp_field_row(app,panel,0,.Map_Size,"All maps (%)")
	}
	return true
}

MAP_PROPERTIES :: Property_Set{.Map_X,.Map_Y,.Map_Scale,.Tab,.Outlines}
VIEW_PLACEMENT :: Property_Set{.Position_X,.Position_Y,.Scale,.Numbered}
VIEW_PROPERTIES :: VIEW_PLACEMENT+Property_Set{.Step,.Frame_Shape,.Corner_Radius,.Border_Width,.Border_Color,.Shadow,.Badge,
                                              .Badge_Color,.Badge_Width,
                                              .Badge_Position,.Badge_Size,.Badge_Text,.Text_Fade,.Font,.Bold,.Italic,.Alignment,.Text_Height}

property_view :: proc(view: ^Instr_View,k: Property_Key,n: ^f64 = nil) -> f64 {
	#partial switch k {
	case .Numbered: if n != nil { view.unnumbered = n^ == 0 }; return view.unnumbered ? 0 : 1
	case .Position_X: if n != nil { view.pos.x = n^ }; return view.pos.x
	case .Position_Y: if n != nil { view.pos.y = n^ }; return view.pos.y
	case .Scale:
		if n != nil {
			center := view.pos+instr_half(view^)
			view.scale = n^/100
			view.pos = center-instr_half(view^)
		}
		return view.scale==0 ? 100 : view.scale*100
	}
	return 0
}

property_map :: proc(m: ^Instr_Map_Style,k: Property_Key,n: ^f64 = nil) -> f64 {
	#partial switch k {
	case .Map_X: if n!=nil { m.offset.x = n^ }; return m.offset.x
	case .Map_Y: if n!=nil { m.offset.y = n^ }; return m.offset.y
	case .Map_Scale: if n!=nil { m.scale = n^/100 }; return m.scale*100
	case .Tab: if n!=nil { m.no_tab = n^==0 }; return m.no_tab ? 0 : 1
	case .Outlines: if n!=nil { m.no_outlines = n^==0 }; return m.no_outlines ? 0 : 1
	}
	return 0
}

// Slots are hints only. Rebuild after insertion or reordering on the first miss.
property_slot :: proc(s: ^Instr_State,id: u64) -> int {
	if i,found := s.property_slots[id]; found {
		if id>>32==0 && i<len(s.views) && u64(s.views[i].id)==id { return i }
		if id>>32==1 && i<len(s.objects) && instr_object_id(s.objects[i])==id { return i }
	}
	if s.property_slots==nil { s.property_slots = make(map[u64]int,s.objects.allocator) }
	clear(&s.property_slots)
	for v,i in s.views { s.property_slots[u64(v.id)] = i }
	for o,i in s.objects { s.property_slots[instr_object_id(o)] = i }
	i,found := s.property_slots[id]
	return found ? i : -1
}

property_step :: proc(s: ^Instr_State,v: Instr_View) -> Instr_View {
	if s.proposal.valid { if proposed,ok := s.proposal.views[v.id]; ok { return proposed } }
	return v
}

page_style_fits :: proc(p: Instr_Page_Style,format: Instr_Format) -> bool {
	size := instr_paper(format)
	limit := min(size.x,size.y)
	return p.inset+p.radius+p.width/2 < limit/2 && p.number_inset+20 < limit
}

property_symbol :: proc(app: ^App_State,text: string) -> Instr_Object {
	for p in ([3]Artwork_Preset{.Fragile,.Warning,.Rotate}) {
		if text==fmt.tprintf("%v",p) { return art_symbol(&app.vector_space.str_pool,p) }
	}
	if strings.has_prefix(text,"SVG ") {
		id,valid := strconv.parse_uint(text[4:])
		if valid { for o in app.instr.objects { if o.kind==.SVG && uint(instr_svg(o).id)==id { return o } } }
	}
	return {}
}

property_mix :: proc(h,id: u64) -> u64 {
	x := id*0x9e3779b97f4a7c15
	return (h~(x~(x>>31)))*0x517cc1b727220a95
}

DETAIL_PROPERTIES :: Property_Set{.Rope_Diameter,.Rope_Start,.Rope_End,.Rope_Color,.Intensity}

property_rope_value :: proc(d: Instr_Detail,k: Property_Key) -> f64 {
	#partial switch k {
	case .Rope_Diameter: return rope_property(d,.Rope_Diameter)
	case .Rope_Start: return rope_property(d,.Rope_Start)
	case .Rope_End: return rope_property(d,.Rope_End)
	case .Rope_Color: return f64(d.color)
	case .Intensity: return xray_intensity(d)
	}
	return 0
}

property_details :: proc(app: ^App_State,req: ^Property_Request) -> (plan: Property_Preview) {
	s,k := &app.instr,req.key
	if instr_draft(s) || len(req.targets)>0 { return }
	plan.details = make(map[int]Instr_Detail,context.temp_allocator)
	count := 0
	for saved,i in s.details {
		if k == .Intensity ? !xray_target(app,i) : !rope_selected(s,saved) { continue }
		d := saved
		count += 1
		old := property_rope_value(d,k)
		v,ok := property_parse(k,req.text,{n=old})
		if !ok { return }
		if v.n == old { continue }
		#partial switch k {
		case .Rope_Color: d.color = u32(v.n)
		case .Rope_Diameter:
			if v.n<=0 { return }
			d.radius = v.n/2
		case .Rope_Start,.Rope_End: if !rope_trim(&d,k==.Rope_Start,v.n) { return }
		case .Intensity:
			if v.n<0 || v.n>200 { return }
			d.p[0].z = math.round(v.n*100)/100-100
		}
		if d!=saved { plan.details[i] = d }
	}
	plan.valid = count>0
	return
}

property_cancel :: proc(app: ^App_State) {
	s := &app.instr
	s.property = {}
	if app.inspector_edit.field == .Entity_Property { app.inspector_edit.field = .None }
	if app.font_menu_item == PROPERTY_FONT { app.font_menu_item = 0 }
	if s.editing_color && s.color_action == .Property { s.editing_color = false }
}

property_step_panel :: proc(app: ^App_State,panel: u32) {
	ui,s := &app.ui,&app.instr
	parts := app_selected_part_count(app)
	total := parts+len(s.rope_ids)
	draft := instr_draft(s)
	scope := draft ? "Base view" : "Active step"
	_ = ui_label(ui,fmt.tprintf("%s   ·   %d selected###summary_%d",scope,total,panel))
	if total==0 {
		_ = ui_label(ui,"Select parts or ropes in Step 3D",true)
		return
	}
	instr_prepare(app,app_get_snapshot(app))
	view := instr_work_view(app)
	summary := Property_Summary{total=total}
	for key,i in s.keys {
		if !app.selected_parts[i] { continue }
		o,_ := instr_override(s,view.id,key)
		property_offer(&summary,.Part_Color,{n=f64(o.color)})
		property_offer(&summary,.Material,{n=f64(o.material)})
		property_offer(&summary,.Engraving,{})
	}
	if !draft {
		faded,xray := 0,0
		for d,i in s.details {
			if d.view != view.id { continue }
			if rope_selected(s,d) {
				for k in DETAIL_PROPERTIES {
					if k != .Intensity { property_offer(&summary,k,{n=property_rope_value(d,k)}) }
				}
				if d.face & ROPE_FADE != 0 { faded += 1 }
			} else if d.kind==.Fade {
				if slot,ok := s.body_index[d.key]; ok && app.selected_parts[slot] { faded += 1 }
			}
			if xray_target(app,i) {
				xray += 1
				property_offer(&summary,.Intensity,{n=xray_intensity(d)})
			}
		}
		summary.rows[.Fade] = {count=total,first={n=f64(faded)},mixed=faded>0 && faded<total}
		summary.rows[.Xray] = {count=total,first={n=f64(xray)},mixed=xray>0 && xray<total}
	}
	property_sort(&summary)
	last := 0
	for k in summary.keys[:summary.count] {
		r := summary.rows[k]
		if r.count!=last && total>1 {
			ui_section_header(ui,fmt.tprintf("step_group_%d",r.count),fmt.tprintf("%d of %d",r.count,total),"")
		}
		last = r.count
		#partial switch k {
		case .Part_Color: insp_color_picker(app,panel,"Part color",.Color,u32(r.first.n),r.mixed)
		case .Engraving: instr_ink_field(app,panel)
		case .Fade,.Xray:
			checked := int(r.first.n)==total
			if insp_checkbox(ui,fmt.tprintf("###part_option_%d_%d",panel,int(k)),checked,r.mixed,k==.Fade ? "Fade" : "X-ray highlight") {
				app_push_command(app,Cmd_Instr{action=k==.Fade ? .Fade : .Xray,keep=true,add=!checked})
			}
		case .Material:
			kind := Instr_Material(r.first.n)
			material,_ := insp_value(ui,fmt.tprintf("###material_%d",panel),"Material",r.mixed ? "Mixed" : fmt.tprintf("%v",kind),menu=true)
			if material.clicked {
				s.material_open = !s.material_open
				s.editing_color = false
			}
			if s.material_open {
				for m in Instr_Material {
					if ui_list_item(ui,fmt.tprintf("%v###material_%d_%d",m,panel,u32(m)),!r.mixed && m == kind).clicked {
						app_push_command(app,Cmd_Instr{action=.Material,id=u32(m)})
						s.material_open = false
					}
				}
			}
		case: property_row(app,panel,k,r)
		}
	}
}

property_breakdown :: proc(app: ^App_State,k: Property_Key) -> string {
	if k>=.Page_Width { return "Manual · All pages" }
	s := &app.instr
	counts: [Instr_Kind]int
	boxes: [Box_Type]int
	steps,maps := 0,0
	for id in s.selected {
		if instr_is_map(id) {
			if k in MAP_PROPERTIES || k==.Map_Sheet || k==.Map_Source { maps += 1 }
		} else if id>>32==0 {
			if i := property_slot(s,id); i >= 0 {
				o := step_frame_object(&app.vector_space.str_pool,s.views[i])
				if k == .Step || k in property_keys(o,art_style(&app.vector_space.str_pool,o)) { steps += 1 }
			}
		} else if i := property_slot(s,id); i>=0 {
			o := s.objects[i]
			a := property_style(&app.vector_space.str_pool,o)
			if k not_in property_keys(o,a) { continue }
			if o.kind==.Frame { boxes[a.box] += 1 }
			else { counts[o.kind] += 1 }
		}
	}
	parts := make([dynamic]string,context.temp_allocator)
	if steps>0 { append(&parts,fmt.tprintf("%d Step",steps)) }
	if maps>0 { append(&parts,fmt.tprintf("%d Sheet map",maps)) }
	for n,i in boxes { if n>0 { append(&parts,fmt.tprintf("%d %v box",n,i)) } }
	for n,i in counts {
		if n>0 { append(&parts,fmt.tprintf("%d %s",n,i)) }
	}
	return strings.join(parts[:]," · ",context.temp_allocator)
}
