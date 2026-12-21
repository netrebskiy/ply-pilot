package main

import "core:math"
import "core:mem"

// The saved link is an occurrence key and a step ID. Numbering and projected
// leader endpoints are resolved against the current document at display time.
Instr_Callout :: struct {
	key: u64,
	parent: u32,
	parent_center: Vec2_f64,
	anchor: Vec3_f64,
}
#assert(size_of(Instr_Callout) <= 96)

instr_callout :: proc(o: Instr_Object) -> (x: Instr_Callout) {
	payload := o.text
	mem.copy(&x,&payload[0],size_of(x))
	return
}

instr_part_label :: proc(app: ^App_State,key: u64) -> string {
	i,ok := app.instr.usage.placement[key]
	if !ok || i < 0 { return "?" }
	id := flat_item_computed_id(&app.vector_space.items[i])
	if id == "" || id[0] == '?' { return "?" }
	return id
}

// Pick once on the selected body. A projected box center can be in a cutout.
// Keep the triangle centroid relative to the same pivot used by the 3D tile.
instr_callout_surface :: proc(app: ^App_State,v: Instr_View,i: int) -> Vec3_f64 {
	snap := app_get_snapshot(app)
	m := &snap.model
	b := m.bodies[i]
	o,_ := instr_override(&app.instr,v.id,app.instr.keys[i])
	_,_,forward := camera_basis(instr_viewport_camera(v,{}))
	best := 0.0
	offset: Vec3_f64
	box := snap.body_fit[i].fit
	for face in m.faces[b.face_start:][:b.face_count] {
		idx := m.mesh_indices[face.mesh_index_start:][:face.mesh_index_count]
		for j := 0; j+2 < len(idx); j += 3 {
			a := Vec3_f64(m.mesh_verts[idx[j]].pos)
			u := Vec3_f64(m.mesh_verts[idx[j+1]].pos)-a
			w := Vec3_f64(m.mesh_verts[idx[j+2]].pos)-a
			n := cross64(instr_stretch(o,u),instr_stretch(o,w))
			area := math.abs(dot64(instr_rotate(o,n),Vec3_f64(forward)))
			if area > best {
				best = area
				offset = a+(u+w)/3-(box.min+box.max)*0.5
			}
		}
	}
	return offset
}

CALLOUT_INK :: 0xff111111
CALLOUT_RADIUS :: 0.5

// Leave clear space around the glyphs even when the label has been rotated.
instr_callout_leader :: proc(o: Instr_Object,target: Vec2_f64) -> Instr_Stroke {
	center := instr_object_center(o)
	d := target-center
	cs,sn := math.cos(o.angle),math.sin(o.angle)
	local := Vec2_f64{d.x*cs+d.y*sn,d.y*cs-d.x*sn}
	half := instr_object_half(o)
	k := max(math.abs(local.x)/(half.x*0.78),math.abs(local.y)/half.y)
	return {target,k > 1 ? center+d/k : target,0.28,CALLOUT_INK,o.page}
}

instr_callout_anchor :: proc(app: ^App_State,v: Instr_View,x: Instr_Callout,preview: bool) -> (Vec2_f64,bool) {
	key := x.key
	s := &app.instr
	snap := app_get_snapshot(app)
	i,ok := s.body_index[key]
	if !ok || snap == nil || i >= len(snap.body_fit) || !snap.body_fit[i].valid { return {},false }
	o,_ := instr_override(s,v.id,key)
	if preview && s.edit.bodies != nil {
		if pending,exists := s.edit.overrides[{key,u64(v.id)}]; exists { o = pending }
	}
	if o.visibility == BODY_FLAG_HIDDEN { return {},false }
	b := snap.body_fit[i].fit
	center := (b.min+b.max)*0.5+o.move+instr_rotate(o,instr_stretch(o,x.anchor))
	size := instr_size(v)
	vp,_,_,_ := camera_view_proj(instr_viewport_camera(v,{}),size.x/size.y)
	p := camera_project_point(vp,{0,0,size.x,size.y},Vec3(center))
	if p.x < 0 || p.y < 0 || p.x > size.x || p.y > size.y { return {},false }
	return v.pos+Vec2_f64(p),true
}

instr_add_callouts :: proc(app: ^App_State) -> bool {
	s := &app.instr
	if instr_draft(s) || app_selected_part_count(app) == 0 { return false }
	instr_resolve_maps(app)
	v := s.views[s.active]
	center := v.pos+instr_half(v)
	placed := make(map[u64]int,context.temp_allocator)
	occupied := make(map[[2]int]Vec2_f64,context.temp_allocator)
	cell :: proc(p: Vec2_f64) -> [2]int {
		return {int(math.floor(p.x/15)),int(math.floor(p.y/9))}
	}
	for o,i in s.objects {
		if o.kind != .Callout { continue }
		x := instr_callout(o)
		if x.parent != v.id { continue }
		placed[x.key] = i
		p := instr_object_center(o)
		occupied[cell(p)] = p
	}
	skipped,added := 0,0
	for key,i in s.keys {
		if !app.selected_parts[i] { continue }
		if instr_part_label(app,key) == "?" || !instr_shown(s,v.id,key) { skipped += 1; continue }
		x := Instr_Callout{key=key,parent=v.id,parent_center=center}
		if j,exists := placed[key]; exists { x = instr_callout(s.objects[j]) }
		else { x.anchor = instr_callout_surface(app,v,i) }
		target,ok := instr_callout_anchor(app,v,x,false)
		if !ok { skipped += 1; continue }
		j,exists := placed[key]
		pos: Vec2_f64
		if !exists {
			// Prefer the short diagonal below the part. Try the other side
			// and the row above when near a boundary or an existing ID.
			half := instr_half(v)
			room := Vec2_f64{max(0,half.x-8),max(0,half.y-5)}
			found := false
			for dy in ([6]f64{21,-21,12,-12,30,-30}) {
				for dx in ([6]f64{5,-5,20,-20,35,-35}) {
					p := target+Vec2_f64{dx,dy}
					p.x = clamp(p.x,center.x-room.x,center.x+room.x)
					p.y = clamp(p.y,center.y-room.y,center.y+room.y)
					if draw_len(p-target) < 9 { continue }
					slot := cell(p)
					busy := false
					for col in -1 ..= 1 {
						for row in -1 ..= 1 {
							q,used := occupied[slot+{col,row}]
							if used && math.abs(q.x-p.x) < 15 && math.abs(q.y-p.y) < 9 { busy = true }
						}
					}
					if busy { continue }
					occupied[slot],pos,found = p,p,true
					break
				}
				if found { break }
			}
			if !found { skipped += 1; continue }
		}
		if added == 0 {
			if app.draw.tool == .Nodes || app.draw.parts_only { _ = instr_art_command(app,{action=.Tool,tool=.Off}) }
			clear(&s.selected)
			s.rope_edit,s.preview_view = 0,0
		}
		if exists {
			s.selected[instr_object_id(s.objects[j])] = true
			added += 1
			continue
		}
		s.next_object += 1
		o := Instr_Object{kind=.Callout,id=s.next_object,page=v.page}
		o.pos = pos-instr_object_half(o)
		mem.copy(&o.text[0],&x,size_of(x))
		append(&s.objects,o)
		s.selected[instr_object_id(o)] = true
		s.changed = true
		added += 1
	}
	if skipped > 0 { app_set_status(app,"%d skipped · use visible parts with sheet IDs and leave room for labels",skipped) }
	return added > 0
}

// Carry labels through page layout and step moves. Explicitly moved labels
// already have their final coordinates. A step always owns its label's page.
instr_follow_callouts :: proc(s: ^Instr_State) {
	order: map[u32]int
	for &o in s.objects {
		if o.kind != .Callout { continue }
		if order == nil {
			order = make(map[u32]int,context.temp_allocator)
			for v,i in s.views { order[v.id] = i }
		}
		x := instr_callout(o)
		i,ok := order[x.parent]
		if !ok { continue }
		v := s.views[i]
		center := v.pos+instr_half(v)
		if !s.selected[instr_object_id(o)] { o.pos += center-x.parent_center }
		o.page = v.page
		x.parent_center = center
		mem.copy(&o.text[0],&x,size_of(x))
	}
}

instr_draw_callout :: proc(app: ^App_State,o: Instr_Object,carried: []bool) {
	s,c := &app.instr,&app.instr.board
	instr_resolve_maps(app)
	x := instr_callout(o)
	i,ok := s.usage.order[x.parent]
	if !ok { return }
	v := s.views[i]
	selected := s.selected[instr_object_id(o)]
	if s.edit.canvas && s.edit.valid && s.edit.modified && s.selected[u64(v.id)] {
		if s.edit.mode != .Move || s.edit.placement.delta.angle_deg != 0 { instr_place_view(s.edit.placement,&v) }
	}
	if s.selected[u64(v.id)] || instr_carried(carried,v.page) { v.pos += s.edit.offset }
	label := o
	if !selected { label.pos += v.pos+instr_half(v)-x.parent_center }
	h := instr_object_half(label)
	r := instr_position(c,label.pos,Vec2(h*2))
	target,visible := instr_callout_anchor(app,v,x,true)
	if visible {
		l := instr_callout_leader(label,target)
		origin := Vec2{c.rect.x0,c.rect.y0}
		a := canvas_screen(origin,c.pan,c.zoom,l.a)
		b := canvas_screen(origin,c.pan,c.zoom,l.b)
		color := ui_apply_alpha(l.color,1-app.k3.cb.dim_alpha)
		overlay_line(app,c.rect,a,b,color,max(1,c.zoom*f32(l.width)))
		overlay_line(app,c.rect,a,a,color,max(2.6,2*c.zoom*CALLOUT_RADIUS))
	}
	if !instr_box_hit(c.rect,r) && !instr_object_visible(c,label) { return }
	text := visible ? instr_part_label(app,x.key) : "?"
	instr_label(app,label,text)
}
