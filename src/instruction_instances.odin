package main

import "core:mem"

// Members of a component are contiguous, led by its first selected body.
// The frames stay fixed while the preview changes.
Instr_Instance :: struct {
	body,first: int,
	axes: [3]Vec3_f64,
}

instr_instances :: proc(app: ^App_State,snap: ^Render_Snapshot,bodies: []int,allocator: mem.Allocator) -> [dynamic]Instr_Instance {
	s := &app.instr
	list := make([dynamic]Instr_Instance,0,len(bodies),allocator)
	seen := make(map[u32]bool,context.temp_allocator)
	view := instr_work_view(app).id
	for selected in bodies {
		if brep_body_is_flat_only(&snap.model,u32(selected)) { continue }
		ci := snap.model.bodies[selected].component_idx
		if int(ci) < len(snap.model.components) {
			if seen[ci] { continue }
			seen[ci] = true
		}
		first := len(list)
		i := selected
		for {
			o,_ := instr_override(s,view,s.keys[i])
			axes := instr_local_axes(snap,i,true)
			for &v in axes { v = instr_rotate(o,v) }
			append(&list,Instr_Instance{i,first,axes})
			i = int(s.next_instance[i])
			if i == selected { break }
		}
	}
	return list
}

instr_store_pose :: proc(s: ^Instr_State,o: Instr_Override,slot: int) {
	if s.edit.bodies != nil { s.edit.overrides[{o.key,u64(o.view)}] = o }
	else if slot < 0 { instr_append_override(s,o) }
	else { s.overrides[slot] = o }
	s.changed = true
}

instr_move_instances :: proc(s: ^Instr_State,view: u32,list: []Instr_Instance,c: Cmd_Instr,shift: Vec3_f64) {
	if shift == {} { return }
	// A picked face or snap origin takes precedence within its own family.
	picked := -1
	if c.reference != 0 {
		for member,i in list {
			if member.body == int(c.reference-1) { picked = i; break }
		}
	}
	local: Vec3_f64
	ref := 0
	for member,i in list {
		if i == member.first {
			ref = i
			if picked >= 0 && list[picked].first == i { ref = picked }
			for v,k in list[ref].axes { local[k] = dot64(shift,v) }
		}
		o,slot := instr_override(s,view,s.keys[member.body])
		delta := shift
		if i != ref {
			delta = member.axes[0]*local.x+member.axes[1]*local.y+member.axes[2]*local.z
		}
		if c.individual && (c.axis == 4 || c.axis == 5) {
			n := s.plates[member.body].axis
			delta = instr_normal(o,Vec3_f64(n.xyz))*f64(c.delta.x)*(c.axis == 5 ? -1 : 1)
		}
		if o.move+delta == o.move { continue }
		o.move += delta
		instr_store_pose(s,o,slot)
	}
}
