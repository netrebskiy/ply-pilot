package main

import "core:math"
import "core:strings"


apply_item_delta :: proc(vs: ^Vector_Space_State,it: ^Flat_Item,base,delta: Vec2_f64) {
	d := delta
	if parent := flat_item_geometric_parent_idx(vs,it); parent >= 0 {
		_,angle := flat_item_world_pose(vs,&vs.items[parent])
		d = rotate_vec2_cw_deg(d,-angle)
	}
	it.pos_mm = base+d
}

// Mouse, snap and command transforms use the same captured poses and pivot.
apply_rigid_transform :: proc(vs: ^Vector_Space_State,p: Preview_Delta) {
	for tx in vs.item_tx {
		it := &vs.items[tx.index]
		if p.kind == .Move {
			apply_item_delta(vs,it,tx.base,p.delta_mm)
		} else if parent := flat_item_geometric_parent_idx(vs,it); parent >= 0 {
			par := &vs.items[parent]
			pos,angle := flat_item_world_pose(vs,par)
			center := pos+flat_item_local_size_mm(vs,par)*0.5
			world := center+rotate_vec2_cw_deg(tx.base,angle)
			dest := p.pivot_mm+rotate_vec2_cw_deg(world-p.pivot_mm,p.angle_deg)
			it.pos_mm = rotate_vec2_cw_deg(dest-center,-angle)
			it.rot_deg = normalize_deg_180(tx.base_angle+p.angle_deg)
		} else {
			flat_apply_rotation_around_pivot(vs,it,tx.base,tx.base_angle,p.pivot_mm,p.angle_deg)
		}
	}
	for &tx in vs.curve_tx {
		e := &vs.curves[tx.curve_idx]
		if p.kind == .Move { art_curve_set_from_origin_translate(vs,e,&tx,p.delta_mm) }
		else { art_curve_set_from_origin_rotate(vs,e,&tx,p.pivot_mm,p.angle_deg) }
	}
}

execute_rigid_transform :: proc(app: ^App_State,p: Preview_Delta) -> bool {
	vs := &app.vector_space
	if app_compute_transform_participants(app) == 0 { return true }
	apply_rigid_transform(vs,p)
	c,changed := capture_transform(app,false)
	if changed { finish_transform(app,c) }
	return true
}

// Sheets can reparent other items. A checkpoint also covers structural
// operations and gestures too large to benefit from sparse undo.
capture_transform :: proc(app: ^App_State,ephemeral: bool) -> (c: Cmd_Commit_Transform,changed: bool) {
	vs := &app.vector_space
	clear(&app.pending_undo_deltas)
	limit := ephemeral ? 0 : app_undo_delta_limit(vector_space_total_count(vs))
	changed = ephemeral
	c.art_only = !ephemeral && len(vs.item_tx) == 0
	for tx in vs.item_tx {
		it := &vs.items[tx.index]
		it.in_transform = false
		if it.kind == .Sheet { limit = 0 }
		if it.pos_mm == tx.original && it.rot_deg == tx.angle && it.label_anchor == tx.anchor { continue }
		changed = true
		if len(app.pending_undo_deltas) >= limit { limit = 0; continue }
		orig := it^
		orig.pos_mm,orig.rot_deg,orig.label_anchor = tx.original,tx.angle,tx.anchor
		orig.ephemeral,orig.prev_selected = false,false
		append(&app.pending_undo_deltas,Undo_Delta_Slot{slot=tx.index,before=pack_flat_item(orig)})
	}
	for &tx in vs.curve_tx {
		art_set_in_transform(&vs.curves[tx.curve_idx],false)
		slot := len(vs.items)+tx.curve_idx
		if c.art_only { vector_include_slot(&c.pose,slot) }
		if !art_transform_changed(vs,&tx) { continue }
		changed = true
		if len(app.pending_undo_deltas) >= limit { limit = 0; continue }
		before := pack_undo_item(vs,slot)
		before.pos_mm,before.size_mm = vs.node_tx[tx.ends.x].original,vs.node_tx[tx.ends.y].original
		before.rot_deg,before.delta_w_mm = tx.orig_u.x,tx.orig_u.y
		before.delta_h_mm,before.text_height_mm = tx.orig_v.x,tx.orig_v.y
		append(&app.pending_undo_deltas,Undo_Delta_Slot{slot=slot,before=before})
	}
	if limit == 0 { clear(&app.pending_undo_deltas) }
	if ephemeral {
		for &it in vs.items { it.ephemeral,it.prev_selected = false,false }
		for &e in vs.curves { art_set_ephemeral(&e,false); art_set_prev_selected(&e,false) }
	}
	clear(&vs.item_tx)
	clear(&vs.curve_tx)
	clear(&vs.node_tx)
	return
}

finish_transform :: proc(app: ^App_State,c: Cmd_Commit_Transform) {
	vs := &app.vector_space
	if c.whole_move || c.art_only || c.pose.y > 0 {
		cache := &app.vector_cache
		if cache.tree_revision == vs.revision { cache.tree_revision += 1 }
		if cache.links_revision == vs.revision { cache.links_revision += 1 }
		vs.revision += 1
		vs.pose_range = c.pose
	} else {
		vector_space_recompute_ids(vs)
	}
	if len(app.pending_undo_deltas) > 0 {
		valid := true
		total := vector_space_total_count(vs)
		for &d in app.pending_undo_deltas {
			if d.slot < 0 || d.slot >= total { valid = false; break }
			d.after = pack_undo_item(vs, d.slot)
			if d.before.kind != PACKED_ART && d.after.parent_id != d.before.parent_id {
				valid = false
				break
			}
		}
		if !valid { clear(&app.pending_undo_deltas) }
	}
}

// One validation pass computes both the live view and the eventual command.
// Values are in selection order. A path expression uses its complete bounds.
Numeric_Edit :: struct {
	field: Inspector_Field,
	values: []f64,
	curves: []Draw_Curve,
	angles: []f64,
	changed: bool,
}

evaluate_numeric_edit :: proc(app: ^App_State,c: Cmd_Edit_Selected) -> (edit: Numeric_Edit,ok: bool) {
	vs,sel := &app.vector_space,app_selection(app)
	edit.field = c.field
	expr := strings.to_lower(c.expression,context.temp_allocator)
	edit.values = make([]f64,len(sel.item_slots),context.temp_allocator)
	frames: []Path_Frame
	if len(sel.curve_slots) > 0 {
		if c.field != .Pos_X && c.field != .Pos_Y && c.field != .Rot_Deg { return }
		frames = selected_path_frames(app)
		edit.curves = make([]Draw_Curve,len(sel.curve_slots),context.temp_allocator)
		edit.angles = make([]f64,len(sel.curve_slots),context.temp_allocator)
	}
	for j in 0 ..< sel.sel_cnt {
		k := j-len(edit.values)
		old: f64
		if k < 0 {
			valid: bool
			old,valid = inspector_number(&vs.items[sel.item_slots[j]],c.field)
			if !valid { return }
		} else { old = path_number(frames[k],c.field) }
		e := Number_Expr{expr,old}
		v,valid := expr_value(&e,0,0)
		if !valid || len(e.rest) != 0 || !(math.abs(v) <= 1e9) ||
		   (c.field == .Sheet_W || c.field == .Sheet_H) && v < 10 ||
		   c.field == .Label_Height && v < 1 { return }
		edit.changed = edit.changed || v != old
		if k < 0 { edit.values[j] = v; continue }
		idx := sel.curve_slots[k]
		frame := frames[k]
		p := Preview_Delta{kind=.Move}
		if c.field == .Rot_Deg {
			p.kind,p.pivot_mm,p.angle_deg = .Rotate,(frame.box.min+frame.box.max)*0.5,v-old
		} else { p.delta_mm[c.field == .Pos_X ? 0 : 1] = v-old }
		edge := &vs.curves[idx]
		edit.curves[k] = art_to_draw(vs,edge)
		apply_curve_delta(&edit.curves[k],p)
		edit.angles[k] = normalize_deg_180(edge.rot_deg+p.angle_deg)
	}
	return edit,true
}

apply_numeric_item :: proc(it: ^Flat_Item,field: Inspector_Field,v: f64) {
	#partial switch field {
	case .Pos_X: it.pos_mm.x = v
	case .Pos_Y: it.pos_mm.y = v
	case .Rot_Deg: it.rot_deg = normalize_deg_180(v)
	case .Sheet_W: it.size_mm.x = v
	case .Sheet_H: it.size_mm.y = v
	case .Label_Height: it.text_height_mm,it.geom_height_mm = v,v
	}
	if it.kind == .Label && field != .Label_Height { it.label_anchor = .Free }
}

commit_numeric_edit :: proc(app: ^App_State,c: Cmd_Edit_Selected) -> bool {
	edit,ok := evaluate_numeric_edit(app,c)
	if !ok { app_set_status(app,"Invalid expression or value outside field limits"); return false }
	if !edit.changed { return true }
	vs,sel := &app.vector_space,&app.vector_cache.inspector
	record := sel.sel_cnt <= app_undo_delta_limit(vector_space_total_count(vs))
	for i in sel.item_slots { if vs.items[i].kind == .Sheet { record = false; break } }
	for i,k in sel.item_slots {
		if record { append(&app.pending_undo_deltas,Undo_Delta_Slot{slot=i,before=pack_undo_item(vs,i)}) }
		apply_numeric_item(&vs.items[i],c.field,edit.values[k])
	}
	// Capture every endpoint before writing through shared node references.
	if record {
		for i in sel.curve_slots {
			slot := len(vs.items)+i
			append(&app.pending_undo_deltas,Undo_Delta_Slot{slot=slot,before=pack_undo_item(vs,slot)})
		}
	}
	for i,k in sel.curve_slots {
		edge := &vs.curves[i]
		edge.rot_deg = edit.angles[k]
		c := edit.curves[k]
		if sel.partial_paths {
			art_set_geometry(vs,edge,c)
		} else {
			vs.art_nodes[edge.ends.x].position,vs.art_nodes[edge.ends.y].position = c.a,c.b
			edge.u,edge.v = c.u,c.v
			art_refit_curve(vs,i)
		}
	}
	finish_transform(app,{art_only=len(sel.item_slots)==0})
	return true
}

// A common world delta can use the same instance constants as a drag.
// Parent-relative and heterogeneous assignments need individual view poses.
preview_numeric_items :: proc(app: ^App_State,edit: Numeric_Edit) {
	vs,sel := &app.vector_space,&app.vector_cache.inspector
	if len(sel.item_slots) == 0 { return }
	vs.preview_items = make(map[int]^Flat_Item,len(sel.item_slots),context.temp_allocator)
	for i,k in sel.item_slots { apply_numeric_item(vector_edit_item(vs,i),edit.field,edit.values[k]) }
	if sel.parts == 0 && !sel.has_sheet { return }
	if vector_update_hosts(vs,false,sel) {
		vector_update_part_ids(vs)
		return
	}
	query,_ := app_active_pane_search(app,.Vector_Space)
	rigid := app.renderer.initialized && !app.diff.active && query == "" && app.draw.tool == .Off &&
	         (edit.field == .Pos_X || edit.field == .Pos_Y || edit.field == .Rot_Deg && len(sel.item_slots) == 1)
	if rigid {
		first := &vs.items[sel.first]
		old,_ := inspector_number(first,edit.field)
		delta := edit.values[0]-old
		for i,k in sel.item_slots {
			it := &vs.items[i]
			v,_ := inspector_number(it,edit.field)
			if it.kind != .Part || it.overhang_warn != vector_view_item(vs,i).overhang_warn ||
			   flat_item_geometric_parent_idx(vs,it) >= 0 || math.abs(edit.values[k]-v-delta) > 1e-9 {
				rigid = false
				break
			}
		}
		if rigid {
			if edit.field == .Rot_Deg {
				app.vec_transform_mode = .Rotate
				app.preview = {kind=.Rotate,gpu_active=true,pivot_mm=flat_item_world_center_mm(vs,first),angle_deg=delta}
			} else {
				app.vec_transform_mode = .Move
				app.preview = {kind=.Move,gpu_active=true}
				app.preview.delta_mm[edit.field == .Pos_X ? 0 : 1] = delta
			}
			vs.preview_items = nil
		}
	}
}

preview_moves :: #force_inline proc(app: ^App_State,it: ^Flat_Item) -> bool {
	return app.inspector_edit.previewing ? it.selected : it.in_transform
}
