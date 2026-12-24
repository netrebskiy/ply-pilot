package main

// The step owns the camera and placement. Only the optional print style is
// pooled. The paint descriptor is transient and never selectable on its own.
Step_Ink :: struct {
	art: Art_Style,
	radius: f32,
}

step_styled :: proc(v: Instr_View) -> bool {
	return v.frame_style != 0 || v.shadow || v.shape != .Rectangle
}

step_frame_object :: proc(sp: ^String_Pool,v: Instr_View) -> Instr_Object {
	o := Instr_Object{kind=.Inset,id=v.id,pos=v.pos,page=v.page,scale=3*(v.scale==0 ? 1 : v.scale)}
	x := Instr_Inset{step=true,wide=v.square==0,styled=true,shape=v.shape,shadow=v.shadow,_reserved=v.frame_style}
	ink: Step_Ink
	if v.frame_style != 0 && art_read(sp,v.frame_style,&ink) {
		x.width,x.radius = f32(ink.art.width),ink.radius
	} else { x.radius = f32(instr_half(v).y*0.24) }
	instr_pack_inset(&o,x)
	return o
}

step_style_valid :: proc(sp: ^String_Pool,v: Instr_View) -> bool {
	if v.shape > .Circle || v._pad != 0 { return false }
	if v.frame_style == 0 { return true }
	o := step_frame_object(sp,v)
	x := instr_inset(o)
	return x.radius >= 0 && x.radius <= 1e6 && art_valid(sp,o)
}

step_paint :: proc(app: ^App_State,v: Instr_View) -> Instr_Object {
	if app.instr.proposal.valid {
		if change,ok := app.instr.proposal.frames[v.id]; ok {
			o := change.object
			o.pos = v.pos
			return o
		}
	}
	return step_frame_object(&app.vector_space.str_pool,v)
}

step_crop :: proc(app: ^App_State,v: Instr_View) -> Step_Frame {
	if !step_framed(app,v) { return {} }
	frame := step_frame_geometry(step_paint(app,v))
	frame.width = 0 // The vector ink pass paints the colored border.
	return frame
}

step_framed :: proc(app: ^App_State,v: Instr_View) -> bool {
	if v.shape != .Rectangle || v.shadow { return true }
	if app.instr.proposal.valid {
		if ch,ok := app.instr.proposal.frames[v.id]; ok { return ch.style.width > 0 || ch.style.badge != .None }
	}
	if v.frame_style == 0 { return false }
	ink: Step_Ink
	return art_read(&app.vector_space.str_pool,v.frame_style,&ink) && (ink.art.width > 0 || ink.art.badge != .None)
}

step_hit :: proc(app: ^App_State,v: Instr_View,r: Rect,m: Vec2) -> bool {
	c := &app.instr.board
	if v.frame_style != 0 {
		o := step_paint(app,v)
		world := canvas_world({c.rect.x0,c.rect.y0},c.pan,c.zoom,m)
		if art_hit(&app.vector_space,o,world,5/f64(c.zoom)) { return true }
	}
	if !rect_contains(r,m) || !rect_contains(instr_step_pick_rect(app,v,r),m) { return false }
	if v.shape == .Rectangle { return true }
	radius := step_crop(app,v).radius*c.zoom
	d := m-rect_center(r)
	dx := max(0,abs(d.x)-rect_width(r)*0.5+radius)
	dy := max(0,abs(d.y)-rect_height(r)*0.5+radius)
	return dx*dx+dy*dy <= radius*radius
}

// Append in the old paint order. Sharing immutable pose records and rope
// paths uses the same copy-on-write rules as Duplicate Step.
step_import_insets :: proc(s: ^Instr_State,sp: ^String_Pool) -> bool {
	parents: map[u32]bool
	heads: map[u32]int
	next: []int
	n := 0
	for o in s.objects {
		if o.kind != .Inset {
			s.objects[n] = o
			n += 1
			continue
		}
		if parents == nil {
			parents = make(map[u32]bool,context.temp_allocator)
			for v in s.views { parents[v.id] = true }
			heads = make(map[u32]int,context.temp_allocator)
			next = make([]int,len(s.details),context.temp_allocator)
			for i := len(s.details)-1; i >= 0; i -= 1 {
				d := s.details[i]
				if d.kind == .Used { continue }
				next[i],heads[d.view] = heads[d.view],i+1
			}
		}
		x := instr_inset(o)
		if !parents[x.parent] || x.shape > .Circle || s.next_id == max(u32) { return false }
		s.next_id += 1
		v := Instr_View{id=s.next_id,step=s.next_id,camera=x.camera,page=o.page,pos=o.pos,
		                scale=art_scale(o)/3,square=1,shape=x.shape,shadow=x.shadow,unnumbered=true}
		if o.angle != 0 { camera_free_orbit(&v.camera,0,0,f32(o.angle)) }
		v.frame_style = art_intern(sp,Step_Ink{art_style(sp,o),f32(instr_half(v).y*0.24)})
		instr_inherit(s,v.id,x.parent)
		for i := heads[x.parent]; i != 0; i = next[i-1] {
			d := s.details[i-1]
			d.view = v.id
			append(&s.details,d)
		}
		append(&s.views,v)
	}
	if n != len(s.objects) {
		resize(&s.objects,n)
		_ = instr_import_labels(s)
	}
	return true
}
