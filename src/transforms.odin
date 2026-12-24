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

apply_item_rigid_transform :: proc(vs: ^Vector_Space_State,it: ^Flat_Item,base: Vec2_f64,base_angle: f64,p: Preview_Delta) {
	if p.kind == .Move {
		apply_item_delta(vs,it,base,p.delta_mm)
	} else if parent := flat_item_geometric_parent_idx(vs,it); parent >= 0 {
		par := &vs.items[parent]
		pos,angle := flat_item_world_pose(vs,par)
		center := pos+flat_item_local_size_mm(vs,par)*0.5
		world := center+rotate_vec2_cw_deg(base,angle)
		dest := canvas_rotate(world,p.pivot_mm,p.angle_deg)
		it.pos_mm = rotate_vec2_cw_deg(dest-center,-angle)
		it.rot_deg = normalize_deg_180(base_angle+p.angle_deg)
	} else {
		flat_apply_rotation_around_pivot(vs,it,base,base_angle,p.pivot_mm,p.angle_deg)
	}
}

// Mouse, snap and command transforms use the same captured poses and pivot.
apply_rigid_transform :: proc(vs: ^Vector_Space_State,p: Preview_Delta) {
	for tx in vs.item_tx {
		it := &vs.items[tx.index]
		apply_item_rigid_transform(vs,it,tx.base,tx.base_angle,p)
	}
	for &tx in vs.curve_tx {
		e := &vs.curves[tx.curve_idx]
		if p.kind == .Move { art_curve_set_from_origin_translate(vs,e,&tx,p.delta_mm) }
		else { art_curve_set_from_origin_rotate(vs,e,&tx,p.pivot_mm,p.angle_deg) }
	}
}

execute_rigid_transform :: proc(app: ^App_State,p: Preview_Delta) -> bool {
	vs := &app.vector_space
	required := p.kind == .Move ? Item_Capability.Movable : Item_Capability.Rotatable
	if required not_in app_selection(app).all_capabilities { return false }
	if app_compute_transform_participants(app) == 0 { return false }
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
	items := make([dynamic]int,0,len(vs.item_tx),context.temp_allocator)
	all_items := false
	for tx in vs.item_tx {
		it := &vs.items[tx.index]
		if it.kind == .Sheet { all_items = true }
		if it.host_sheet_id != tx.host { c.renumber = true }
		append(&items,tx.index)
		it.in_transform = false
		if it.kind == .Sheet { limit = 0 }
		if it.pos_mm == tx.original && it.rot_deg == tx.angle && it.label_anchor == tx.anchor { continue }
		changed = true
		if len(app.pending_undo_deltas) >= limit { limit = 0; continue }
		orig := it^
		orig.pos_mm,orig.rot_deg,orig.label_anchor = tx.original,tx.angle,tx.anchor
		orig.sheet_rank = tx.rank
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
	if !all_items && !ephemeral { c.moved_items = items[:] }
	if limit == 0 { clear(&app.pending_undo_deltas) }
	if ephemeral {
		vs.parts_revision += 1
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
	renumber := c.renumber
	if !c.art_only && !c.whole_move {
		renumber = vector_update_hosts(vs,false,c.moved_items) || renumber
	}
	if renumber { vector_update_part_ids(vs) }
	else {
		cache := &app.vector_cache
		if cache.tree_revision == vs.revision { cache.tree_revision += 1 }
		if cache.search.revision == vs.revision { cache.search.revision += 1 }
		if cache.links_revision == vs.revision { cache.links_revision += 1 }
	}
	vs.revision += 1
	vs.pose_range = c.pose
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
	if len(sel.curve_slots) > 0 && (c.field == .Pos_X || c.field == .Pos_Y || c.field == .Rot_Deg) {
		frames = selected_path_frames(app)
		edit.curves = make([]Draw_Curve,len(sel.curve_slots),context.temp_allocator)
		edit.angles = make([]f64,len(sel.curve_slots),context.temp_allocator)
	}
	supported := false
	for j in 0 ..< len(edit.values)+len(frames) {
		k := j-len(edit.values)
		old: f64
		if k < 0 {
			valid: bool
			old,valid = inspector_number(&vs.items[sel.item_slots[j]],c.field)
			if !valid { continue }
		} else { old = path_number(frames[k],c.field) }
		supported = true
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
	return edit,supported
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
	vs,sel := &app.vector_space,&app.selection
	record := sel.sel_cnt <= app_undo_delta_limit(vector_space_total_count(vs))
	for i in sel.item_slots { if vs.items[i].kind == .Sheet { record = false; break } }
	for i,k in sel.item_slots {
		if old,valid := inspector_number(&vs.items[i],c.field); !valid || old==edit.values[k] { continue }
		if record { append(&app.pending_undo_deltas,Undo_Delta_Slot{slot=i,before=pack_undo_item(vs,i)}) }
		apply_numeric_item(&vs.items[i],c.field,edit.values[k])
	}
	// Capture every endpoint before writing through shared node references.
	if record && len(edit.curves)>0 {
		for i in sel.curve_slots {
			slot := len(vs.items)+i
			append(&app.pending_undo_deltas,Undo_Delta_Slot{slot=slot,before=pack_undo_item(vs,slot)})
		}
	}
	for i,k in sel.curve_slots[:len(edit.curves)] {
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
	finish_transform(app,{art_only=len(sel.item_slots)==0,moved_items=sel.has_sheet ? nil : sel.item_slots[:]})
	return true
}

// A common world delta can use the same instance constants as a drag.
// Parent-relative and heterogeneous assignments need individual view poses.
preview_numeric_items :: proc(app: ^App_State,edit: Numeric_Edit) {
	vs,sel := &app.vector_space,&app.selection
	if len(sel.item_slots) == 0 { return }
	query,_ := app_active_pane_search(app,.Vector_Space)
	rigid := app.renderer.initialized && query == "" && app.draw.tool == .Off &&
	         (edit.field == .Pos_X || edit.field == .Pos_Y || edit.field == .Rot_Deg && len(sel.item_slots) == 1)
	if rigid {
		first := &vs.items[sel.first]
		old,_ := inspector_number(first,edit.field)
		delta := edit.values[0]-old
		for i,k in sel.item_slots {
			it := &vs.items[i]
			v,_ := inspector_number(it,edit.field)
			if it.kind != .Part || it.missing ||
			   flat_item_geometric_parent_idx(vs,it) >= 0 || math.abs(edit.values[k]-v-delta) > 1e-9 {
				rigid = false
				break
			}
		}
		if rigid {
			p := Preview_Delta{kind=.Move,gpu_active=true}
			if edit.field == .Rot_Deg {
				p.kind,p.pivot_mm,p.angle_deg = .Rotate,flat_item_world_center_mm(vs,first),delta
			} else { p.delta_mm[edit.field == .Pos_X ? 0 : 1] = delta }
			if !vector_update_hosts(vs,false,sel.item_slots[:],&p) {
				app.vec_transform_mode = p.kind == .Rotate ? .Rotate : .Move
				app.preview = p
				return
			}
		}
	}
	vs.preview_items = make(map[int]^Flat_Item,len(sel.item_slots),context.temp_allocator)
	for i,k in sel.item_slots {
		if old,valid := inspector_number(&vs.items[i],edit.field); valid && old!=edit.values[k] {
			apply_numeric_item(vector_edit_item(vs,i),edit.field,edit.values[k])
		}
	}
	if (sel.parts > 0 || sel.has_sheet) && vector_update_hosts(vs,false,sel.has_sheet ? nil : sel.item_slots[:]) {
		vector_update_part_ids(vs)
	}
}

preview_moves :: #force_inline proc(app: ^App_State,it: ^Flat_Item) -> bool {
	return app.inspector_edit.previewing ? it.selected : it.in_transform
}

// The outermost selected group or sheet supplies a single world displacement
// for all of its participants, including parts hosted outside its hierarchy.
alignment_owner :: proc(vs: ^Vector_Space_State,slot: int) -> int {
	i := slot
	owner := -1
	for depth := 0; i >= 0 && depth < 16; depth += 1 {
		it := &vs.items[i]
		if it.selected { owner = i }
		if it.kind == .Part && it.host_sheet_id != FLAT_ITEM_NONE {
			if sh := vector_space_find_by_id(vs,it.host_sheet_id); sh >= 0 &&
			   (vs.items[sh].selected || flat_item_has_selected_group_ancestor(vs,&vs.items[sh])) {
				i = sh
				continue
			}
		}
		i = vector_space_find_by_id(vs,it.parent_id)
	}
	return owner
}

alignment_reference :: proc(app: ^App_State) -> (box: BBox2_f64,ok: bool) {
	vs,sel := &app.vector_space,app_selection(app)
	if !sel.can_align { return }
	count,single := 0,-1
	for i in sel.item_slots {
		if alignment_owner(vs,i) != i { continue }
		count += 1
		single = i
		if b,has := flat_item_world_bbox_mm(vs,&vs.items[i]); has {
			bbox2_expand_point(&box,b.min,&ok)
			bbox2_expand_point(&box,b.max,&ok)
		}
	}
	for i in sel.curve_slots {
		if alignment_owner(vs,vector_space_find_by_id(vs,vs.curves[i].parent_id)) >= 0 { continue }
		count += 1
		if b,has := art_curve_world_bounds(vs,&vs.curves[i]); has {
			bbox2_expand_point(&box,b.min,&ok)
			bbox2_expand_point(&box,b.max,&ok)
		}
	}
	if count >= 2 { return }
	if single >= 0 {
		it := &vs.items[single]
		if it.kind == .Part {
			if sh := vector_space_find_by_id(vs,it.host_sheet_id); sh >= 0 {
				if b,has := flat_item_world_bbox_mm(vs,&vs.items[sh]); has { return b,true }
			}
		}
		if parent := flat_item_geometric_parent_idx(vs,it); parent >= 0 {
			return flat_item_world_bbox_mm(vs,&vs.items[parent])
		}
	}
	return {},false
}

alignment_shift :: proc(vs: ^Vector_Space_State,root: int,mode: Align_Mode,ref: BBox2_f64,groups: ^map[int]Vec2_f64) -> (delta: Vec2_f64) {
	it := &vs.items[root]
	shared := it.kind == .Sheet || it.kind == .Group
	if shared {
		if d,found := groups^[root]; found { return d }
	}
	if b,ok := flat_item_world_bbox_mm(vs,it); ok { delta = align_delta(mode,ref,b) }
	if shared { groups^[root] = delta }
	return
}

alignment_offsets :: proc(app: ^App_State,mode: Align_Mode,ref: BBox2_f64) -> (moved: int) {
	vs := &app.vector_space
	groups := make(map[int]Vec2_f64,context.temp_allocator)
	for &tx in vs.item_tx {
		root := alignment_owner(vs,tx.index)
		if root < 0 { continue }
		tx.spacing_shift = alignment_shift(vs,root,mode,ref,&groups)
		if tx.spacing_shift != {} { moved += 1 }
	}
	frames := selected_path_frames(app)
	sel := app_selection(app)
	k := 0
	for &tx in vs.curve_tx {
		i := tx.curve_idx
		for k < len(sel.curve_slots) && sel.curve_slots[k] < i { k += 1 }
		parent := vector_space_find_by_id(vs,vs.curves[i].parent_id)
		root := alignment_owner(vs,parent)
		if root >= 0 {
			tx.offset = alignment_shift(vs,root,mode,ref,&groups)
		} else if k < len(frames) && sel.curve_slots[k] == i {
			tx.offset = align_delta(mode,ref,frames[k].box)
		}
		if tx.offset != {} { moved += 1 }
	}
	return
}

apply_alignment :: proc(vs: ^Vector_Space_State,preview: bool) {
	if preview {
		vs.preview_items = make(map[int]^Flat_Item,max(1,len(vs.item_tx)),context.temp_allocator)
		vs.preview_slots = make([]int,len(vs.curve_tx),context.temp_allocator)
		vs.preview_curves = make([]Draw_Curve,len(vs.curve_tx),context.temp_allocator)
	}
	for tx in vs.item_tx {
		if tx.spacing_shift == {} { continue }
		it := vector_edit_item(vs,tx.index)
		flat_item_bake_bottom_right_anchor(vs,it)
		apply_item_delta(vs,it,it.pos_mm,tx.spacing_shift)
	}
	for &tx,k in vs.curve_tx {
		e := &vs.curves[tx.curve_idx]
		if preview {
			vs.preview_slots[k] = tx.curve_idx
			vs.preview_curves[k] = art_to_draw(vs,e)
			apply_curve_delta(&vs.preview_curves[k],{kind=.Move,delta_mm=tx.offset})
		} else if tx.offset != {} {
			art_curve_set_from_origin_translate(vs,e,&tx,tx.offset)
		}
	}
}

align_selected :: proc(app: ^App_State,mode: Align_Mode) -> (moved: int,ok: bool) {
	if app.vec_align.active && mode == app.vec_align.mode {
		for tx in app.vector_space.item_tx { if tx.spacing_shift != {} { moved += 1 } }
		for tx in app.vector_space.curve_tx { if tx.offset != {} { moved += 1 } }
	} else {
		ref,valid := alignment_reference(app)
		if !valid { return }
		app_compute_transform_participants(app,true)
		moved = alignment_offsets(app,mode,ref)
	}
	apply_alignment(&app.vector_space,false)
	c,changed := capture_transform(app,false)
	if changed { finish_transform(app,c) }
	return moved,true
}

// Capture whole-path centers once. The scale changes on each pointer event.
prepare_spacing_origins :: proc(vs: ^Vector_Space_State) {
	for &tx in vs.item_tx {
		tx.spacing_rate = flat_item_world_center_mm(vs,&vs.items[tx.index])
		tx.spacing_shift = {}
	}
	if len(vs.curve_tx) == 0 { return }
	contour_table_sync(vs)
	centers := make(map[int]Vec2_f64,context.temp_allocator)
	for &tx in vs.curve_tx {
		root := vs.contours.path_ids[tx.curve_idx]
		if root not_in centers {
			frame,_ := path_frame(vs,root)
			centers[root] = (frame.box.min+frame.box.max)*0.5
		}
		tx.offset = centers[root]
	}
}

spacing_delta :: proc(p: Preview_Delta,center: Vec2_f64) -> Vec2_f64 {
	d := (center-p.pivot_mm)*(p.scale-1)
	if p.axis == .X { d.y = 0 }
	if p.axis == .Y { d.x = 0 }
	return d
}

apply_spacing :: proc(app: ^App_State) {
	vs,p := &app.vector_space,app.preview
	for tx in vs.item_tx {
		d := spacing_delta(p,tx.spacing_rate)
		if app.spacing_equal || app.spacing_group { d = tx.spacing_shift+tx.spacing_rate*(p.scale-1) }
		apply_item_delta(vs,&vs.items[tx.index],tx.base,d)
	}
	for &tx in vs.curve_tx {
		art_curve_set_from_origin_translate(vs,&vs.curves[tx.curve_idx],&tx,spacing_delta(p,tx.offset))
	}
}
