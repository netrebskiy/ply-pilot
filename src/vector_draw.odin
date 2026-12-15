package main

import "core:math"

// --- 2D Vector Space Curve & Git-Diff Emitter (Zero Grid, Zero Labels!) ---

app_vector_vertices :: proc(app: ^App_State) -> []Vector_2D_Vertex {
	if app.vector_vertices == nil {
		app.vector_vertices = make([]Vector_2D_Vertex, VEC2D_MAX_VERTS, arena_allocator(&app.ui.persist_arena))
	}
	return app.vector_vertices
}

vector_mm_to_screen :: proc(vs: ^Vector_Space_State, vr: Rect, p_mm: Vec2_f64) -> Vec2 {
	pad := f32(28.0)
	z := f64(vs.zoom)
	return Vec2{
		f32(f64(vr.x0 + pad) + (p_mm.x + vs.pan_mm.x) * z),
		f32(f64(vr.y0 + pad) + (p_mm.y + vs.pan_mm.y) * z),
	}
}

vector_screen_to_mm :: proc(vs: ^Vector_Space_State, vr: Rect, screen_pos: Vec2) -> Vec2_f64 {
	pad := f64(28.0)
	inv_z := 1.0 / max(f64(vs.zoom), 0.01)
	return Vec2_f64{
		(f64(screen_pos.x) - f64(vr.x0) - pad) * inv_z - vs.pan_mm.x,
		(f64(screen_pos.y) - f64(vr.y0) - pad) * inv_z - vs.pan_mm.y,
	}
}

vector_emit_proj_face :: proc(
	dl: ^Vector_2D_Draw_List,
	vs: ^Vector_Space_State,
	vr: Rect,
	offset_mm: Vec2_f64,
	rotation_deg: f64,
	proj: ^Proj_Face_2D,
	outer_col: u32,
	inner_col: u32,
	dash_mode: u32,
	score_col: u32 = 0,
	engrave_col: u32 = 0,
) {
	b := proj.bbox
	map_pt :: proc(vs: ^Vector_Space_State, vr: Rect, offset_mm: Vec2_f64, rotation_deg: f64, b: BBox2_f64, p: Vec2_f64) -> Vec2 {
		local := flat_map_point_sheet_mm(offset_mm, rotation_deg, b, p)
		return vector_mm_to_screen(vs, vr, local)
	}

	for lp in proj.loops {
		col := lp.is_outer ? outer_col : inner_col
		switch lp.layer {
		case .Cut:
		case .Score:
			if score_col != 0 { col = score_col }
		case .Engrave:
			if engrave_col != 0 { col = engrave_col }
		}
		dist: f32 = 0
		for seg in lp.segments {
			switch seg.kind {
			case .Line:
				dist = vec2d_push_line(dl, map_pt(vs, vr, offset_mm, rotation_deg, b, seg.p0), map_pt(vs, vr, offset_mm, rotation_deg, b, seg.p1), col, dash_mode, dist)
			case .Arc:
				span := seg.is_ccw \
					? normalize_angle_2pi(seg.end_angle - seg.start_angle) \
					: normalize_angle_2pi(seg.start_angle - seg.end_angle)
				if span <= 1e-9 { span = 2.0 * math.PI }
				r_px := seg.radius * f64(vs.zoom)
				cos_v := clamp_f64(1.0 - 0.35 / max(r_px, 1.0), -1.0, 1.0)
				dth := max(f64(1e-3), 2.0 * math.acos(cos_v))
				steps := clamp(int(math.ceil(span / dth)), 8, 256)
				prev_p := Vec2_f64{seg.center.x + seg.radius * math.cos(seg.start_angle), seg.center.y + seg.radius * math.sin(seg.start_angle)}
				for s in 1 ..= steps {
					t := f64(s) / f64(steps)
					ang := seg.is_ccw ? (seg.start_angle + span * t) : (seg.start_angle - span * t)
					cur_p := Vec2_f64{seg.center.x + seg.radius * math.cos(ang), seg.center.y + seg.radius * math.sin(ang)}
					dist = vec2d_push_line(dl, map_pt(vs, vr, offset_mm, rotation_deg, b, prev_p), map_pt(vs, vr, offset_mm, rotation_deg, b, cur_p), col, dash_mode, dist)
					prev_p = cur_p
				}
			case .Circle:
				r_px := seg.radius * f64(vs.zoom)
				cos_v := clamp_f64(1.0 - 0.35 / max(r_px, 1.0), -1.0, 1.0)
				dth := max(f64(1e-3), 2.0 * math.acos(cos_v))
				steps := clamp(int(math.ceil(2.0 * math.PI / dth)), 24, 256)
				prev_p := Vec2_f64{seg.center.x + seg.radius, seg.center.y}
				for s in 1 ..= steps {
					ang := 2.0 * math.PI * f64(s) / f64(steps)
					cur_p := Vec2_f64{seg.center.x + seg.radius * math.cos(ang), seg.center.y + seg.radius * math.sin(ang)}
					dist = vec2d_push_line(dl, map_pt(vs, vr, offset_mm, rotation_deg, b, prev_p), map_pt(vs, vr, offset_mm, rotation_deg, b, cur_p), col, dash_mode, dist)
					prev_p = cur_p
				}
			case .Polyline:
				for i := 1; i < len(seg.points); i += 1 {
					dist = vec2d_push_line(dl, map_pt(vs, vr, offset_mm, rotation_deg, b, seg.points[i - 1]), map_pt(vs, vr, offset_mm, rotation_deg, b, seg.points[i]), col, dash_mode, dist)
				}
			case .Cubic_Bezier:
				sp0 := map_pt(vs, vr, offset_mm, rotation_deg, b, seg.p0)
				sc1 := map_pt(vs, vr, offset_mm, rotation_deg, b, seg.c1)
				sc2 := map_pt(vs, vr, offset_mm, rotation_deg, b, seg.c2)
				sp1 := map_pt(vs, vr, offset_mm, rotation_deg, b, seg.p1)
				pts := make([dynamic]Vec2_f64, 0, 16, context.temp_allocator)
				append(&pts, Vec2_f64{f64(sp0.x), f64(sp0.y)})
				cubic_bezier_flatten(
					{f64(sp0.x), f64(sp0.y)},
					{f64(sc1.x), f64(sc1.y)},
					{f64(sc2.x), f64(sc2.y)},
					{f64(sp1.x), f64(sp1.y)},
					0.35,
					&pts,
				)
				for i := 1; i < len(pts); i += 1 {
					dist = vec2d_push_line(
						dl,
						Vec2{f32(pts[i - 1].x), f32(pts[i - 1].y)},
						Vec2{f32(pts[i].x), f32(pts[i].y)},
						col, dash_mode, dist,
					)
				}
			}
		}
	}
}

vector_emit_proj_pool_entry :: proc(
	dl: ^Vector_2D_Draw_List,
	vs: ^Vector_Space_State,
	vr: Rect,
	offset_mm: Vec2_f64,
	rotation_deg: f64,
	proj_id: u32,
	outer_col: u32,
	inner_col: u32,
	dash_mode: u32,
	score_col: u32 = 0,
	engrave_col: u32 = 0,
) {
	pp := &vs.proj_pool
	slot := proj_pool_slot(pp, proj_id)
	if slot < 0 { return }
	b := pp.bboxes[slot]
	center := vector_mm_to_screen(vs, vr, offset_mm + (b.max - b.min) * 0.5)
	angle := rotation_deg * (math.PI / 180.0)
	c, s := f32(math.cos(angle)), f32(math.sin(angle))
	if dl.uses[slot] <= 1 && !dl.pattern_active {
		// Keep unique parts in the same draw as adjacent uninstanced lines.
		first := dl.count
		vector_emit_local_mesh(dl, vs, slot, outer_col, inner_col, dash_mode, score_col, engrave_col)
		for &v in dl.verts[first:dl.count] {
			v.pos = center + Vec2{v.pos.x*c - v.pos.y*s, v.pos.x*s + v.pos.y*c}
		}
		return
	}

	key := [6]u32{proj_id, outer_col, inner_col, dash_mode, score_col, engrave_col}
	vec2d_flush_raw(dl)
	mesh, cached := dl.meshes[key]
	if !cached {
		first := dl.count
		vector_emit_local_mesh(dl, vs, slot, outer_col, inner_col, dash_mode, score_col, engrave_col)
		mesh = {u32(first), u32(dl.count - first)}
		dl.meshes[key] = mesh
		dl.raw_start = dl.count
	}
	if mesh[1] == 0 { return }
	n := len(dl.runs)
	if n > 0 && dl.runs[n-1].first == mesh[0] && dl.runs[n-1].instance != 0 {
		dl.runs[n-1].copies += 1
	} else {
		append(&dl.runs, Vector_Run{mesh[0], mesh[1], u32(len(dl.instances)), 1})
	}
	append(&dl.instances, [4]f32{center.x, center.y, c, s})
}

vector_emit_local_mesh :: proc(
	dl: ^Vector_2D_Draw_List, vs: ^Vector_Space_State, slot: int,
	outer_col, inner_col, dash_mode, score_col, engrave_col: u32,
) {
	pp := &vs.proj_pool
	b := pp.bboxes[slot]
	map_pt :: proc(vs: ^Vector_Space_State, b: BBox2_f64, p: Vec2_f64) -> Vec2 {
		local := (p - (b.min + b.max) * 0.5) * f64(vs.zoom)
		return {f32(local.x), -f32(local.y)}
	}

	ls := int(pp.loop_start[slot])
	lc := int(pp.loop_count[slot])
	for li in 0 ..< lc {
		lp := pp.loops[ls + li]
		col := (lp.is_outer != 0) ? outer_col : inner_col
		switch Proj_Layer(lp.layer) {
		case .Cut:
		case .Score:
			if score_col != 0 { col = score_col }
		case .Engrave:
			if engrave_col != 0 { col = engrave_col }
		}
		dist: f32 = 0
		ss := int(lp.seg_start)
		for si in 0 ..< int(lp.seg_count) {
			seg := pp.segs[ss + si]
			switch Proj_Seg_Kind(seg.kind) {
			case .Line:
				dist = vec2d_push_line(dl, map_pt(vs, b, seg.p0), map_pt(vs, b, seg.p1), col, dash_mode, dist)
			case .Arc:
				is_ccw := seg.is_ccw != 0
				span := is_ccw \
					? normalize_angle_2pi(seg.end_angle - seg.start_angle) \
					: normalize_angle_2pi(seg.start_angle - seg.end_angle)
				if span <= 1e-9 { span = 2.0 * math.PI }
				r_px := seg.radius * f64(vs.zoom)
				cos_v := clamp_f64(1.0 - 0.35 / max(r_px, 1.0), -1.0, 1.0)
				dth := max(f64(1e-3), 2.0 * math.acos(cos_v))
				steps := clamp(int(math.ceil(span / dth)), 8, 256)
				prev_p := Vec2_f64{seg.center.x + seg.radius * math.cos(seg.start_angle), seg.center.y + seg.radius * math.sin(seg.start_angle)}
				for s in 1 ..= steps {
					t := f64(s) / f64(steps)
					ang := is_ccw ? (seg.start_angle + span * t) : (seg.start_angle - span * t)
					cur_p := Vec2_f64{seg.center.x + seg.radius * math.cos(ang), seg.center.y + seg.radius * math.sin(ang)}
					dist = vec2d_push_line(dl, map_pt(vs, b, prev_p), map_pt(vs, b, cur_p), col, dash_mode, dist)
					prev_p = cur_p
				}
			case .Circle:
				r_px := seg.radius * f64(vs.zoom)
				cos_v := clamp_f64(1.0 - 0.35 / max(r_px, 1.0), -1.0, 1.0)
				dth := max(f64(1e-3), 2.0 * math.acos(cos_v))
				steps := clamp(int(math.ceil(2.0 * math.PI / dth)), 24, 256)
				prev_p := Vec2_f64{seg.center.x + seg.radius, seg.center.y}
				for s in 1 ..= steps {
					ang := 2.0 * math.PI * f64(s) / f64(steps)
					cur_p := Vec2_f64{seg.center.x + seg.radius * math.cos(ang), seg.center.y + seg.radius * math.sin(ang)}
					dist = vec2d_push_line(dl, map_pt(vs, b, prev_p), map_pt(vs, b, cur_p), col, dash_mode, dist)
					prev_p = cur_p
				}
			case .Polyline:
				ps := int(seg.pt_start)
				for i := 1; i < int(seg.pt_count); i += 1 {
					p0 := Vec2_f64{pp.pts_x[ps + i - 1], pp.pts_y[ps + i - 1]}
					p1 := Vec2_f64{pp.pts_x[ps + i], pp.pts_y[ps + i]}
					dist = vec2d_push_line(dl, map_pt(vs, b, p0), map_pt(vs, b, p1), col, dash_mode, dist)
				}
			case .Cubic_Bezier:
				sp0 := map_pt(vs, b, seg.p0)
				sc1 := map_pt(vs, b, seg.c1)
				sc2 := map_pt(vs, b, seg.c2)
				sp1 := map_pt(vs, b, seg.p1)
				pts := make([dynamic]Vec2_f64, 0, 16, context.temp_allocator)
				append(&pts, Vec2_f64{f64(sp0.x), f64(sp0.y)})
				cubic_bezier_flatten(
					{f64(sp0.x), f64(sp0.y)},
					{f64(sc1.x), f64(sc1.y)},
					{f64(sc2.x), f64(sc2.y)},
					{f64(sp1.x), f64(sp1.y)},
					0.35,
					&pts,
				)
				for i := 1; i < len(pts); i += 1 {
					dist = vec2d_push_line(
						dl,
						Vec2{f32(pts[i - 1].x), f32(pts[i - 1].y)},
						Vec2{f32(pts[i].x), f32(pts[i].y)},
						col, dash_mode, dist,
					)
				}
			}
		}
	}
}

app_emit_vector_space_geometry :: proc(app: ^App_State, vr: Rect, dl: ^Vector_2D_Draw_List) {
	if dl == nil || rect_width(vr) < 8 || rect_height(vr) < 8 { return }
	dl.pattern_active = app.vec_pattern.active
	dl.uses = make([]u32, len(app.vector_space.proj_pool.ids), context.temp_allocator)
	for &item in app.vector_space.items {
		if item.kind != .Part { continue }
		if slot := proj_pool_slot(&app.vector_space.proj_pool, item.proj_id); slot >= 0 { dl.uses[slot] += 1 }
	}
	dl.meshes = make(map[[6]u32][2]u32, context.temp_allocator)
	dl.instances = make([dynamic][4]f32, 0, len(app.vector_space.items) + 1, context.temp_allocator)
	dl.runs = make([dynamic]Vector_Run, 0, len(app.vector_space.items) + 1, context.temp_allocator)
	append(&dl.instances, [4]f32{0, 0, 1, 0})
	defer vec2d_flush_raw(dl)
	vs := &app.vector_space
	ui := &app.ui

	col_added := ui_theme_color(ui, .Diff_Added)
	col_removed := ui_theme_color(ui, .Diff_Removed)
	col_unchanged := ui_theme_color(ui, .Diff_Unchanged)
	col_selected := ui_theme_color(ui, .Selection_Outline)
	col_warn := ui_theme_color(ui, .Diff_Modified)
	col_white := pack_rgba8(248, 248, 252, 255)
	col_sheet := pack_rgba8(216, 216, 216, 255)
	col_sheet_hov := col_white
	col_part := pack_rgba8(196, 196, 206, 255)
	col_score := pack_rgba8(52, 211, 153, 255)
	col_engrave := pack_rgba8(192, 132, 252, 255)
	col_label := pack_rgba8(196, 196, 196, 255)
	col_dim := pack_rgba8(72, 72, 80, 255)

	vs_search, vs_search_sel := app_active_pane_search(app, .Vector_Space)
	mouse_in_vec := rect_contains(vr, ui.input.mouse_pos) && app.palette.kind == .None && !ui.drag_tab.active
	vec_modal_active := app.vec_transform_active || app.vec_align.active || app.vec_pattern.active
	if mouse_in_vec && !vec_modal_active {
		vs.hovered_item = app_pick_vector_item(vs, vr, ui.input.mouse_pos, app.diff.active, app.diff.mode)
	} else {
		vs.hovered_item = FLAT_ITEM_NONE
	}

	// Build search match state per item index in deterministic array order
	vs_match_idx := 0
	is_search_hit := make([]bool, len(vs.items), context.temp_allocator)
	is_search_dim := make([]bool, len(vs.items), context.temp_allocator)
	if len(vs_search) > 0 {
		for &it, idx in vs.items {
			if fuzzy_match_ci(app_flat_item_search_text(vs, &it), vs_search) {
				is_search_hit[idx] = (vs_match_idx == vs_search_sel)
				vs_match_idx += 1
			} else {
				is_search_dim[idx] = true
			}
		}
	}

	// Draw in semantic Z-order: Sheet -> Part -> Label
	active_diff_pg := u32(0)
	if app.diff.active && app.diff.active_change >= 0 && app.diff.active_change < len(app.diff.changes) {
		active_diff_pg = app.diff.changes[app.diff.active_change].part_group_id
	}
	relink_pg := u32(0)
	if app.diff.relink_active && app.diff.relink_change_idx >= 0 && app.diff.relink_change_idx < len(app.diff.changes) {
		relink_pg = app.diff.changes[app.diff.relink_change_idx].part_group_id
	}
	snap := app_get_snapshot(app)

	draw_order := [3]Flat_Item_Kind{.Sheet, .Part, .Label}
	for kind in draw_order {
		for &it, idx in vs.items {
			if it.kind != kind { continue }
			if it.kind == .Part && app.diff.active && app.diff.mode == .Changes_Only && it.diff_kind == .Unchanged { continue }

			if it.arrival_t > 0.005 {
				dt := clamp_f32(ui.input.dt, 0.001, 0.05)
				nxt, anim := exp_smooth_f32(it.arrival_t, 0.0, 6.0, dt)
				it.arrival_t = nxt
				if anim { ui.animating = true }
			}

			is_sel := it.selected || flat_item_has_selected_group_ancestor(vs, &it)
			is_hov := vs.hovered_item == it.id
			search_dim := is_search_dim[idx]
			search_hit := is_search_hit[idx]
			w_pos, w_rot := flat_item_world_pose(vs, &it)

			if it.kind == .Sheet {
				col := col_sheet
				if search_dim {
					col = col_dim
				} else if is_sel {
					col = col_selected
				} else if is_hov || search_hit {
					col = col_sheet_hov
				}
				corners := flat_item_world_corners_mm(vs, &it)
				dist: f32 = 0
				for k in 0 ..< 4 {
					p0 := vector_mm_to_screen(vs, vr, corners[k])
					p1 := vector_mm_to_screen(vs, vr, corners[(k + 1) % 4])
					dist = vec2d_push_line(dl, p0, p1, col, 0, dist)
				}
				continue
			}

			if it.kind == .Label {
				col := col_label
				if search_dim {
					col = col_dim
				} else if is_sel {
					col = col_selected
				} else if is_hov || search_hit {
					col = col_white
				}
				if lp_proj := vector_space_get_label_proj(vs, &it); lp_proj != nil {
					vector_emit_proj_face(dl, vs, vr, w_pos, w_rot, lp_proj, col, col, 0)
				}
				continue
			}

			// .Part (with non-destructive old/new git-diff overlay, focus halo, and live re-link preview)
			has_prev := flat_item_has_prev_proj(&it)
			has_pend := flat_item_has_pending_proj(&it)
			show_old := (!app.diff.active && has_prev) || (app.diff.active && app.diff.mode != .New_Only)
			show_new := !app.diff.active || app.diff.mode != .Old_Only

			if it.diff_kind == .Removed {
				if show_old {
					vector_emit_proj_pool_entry(dl, vs, vr, w_pos, w_rot, it.proj_id, col_removed, col_removed, 1)
				}
			} else if has_pend {
				if show_old {
					vector_emit_proj_pool_entry(dl, vs, vr, w_pos, w_rot, it.proj_id, col_removed, col_removed, 1)
				}
				if show_new {
					nc := is_sel ? col_selected : (is_hov ? col_white : col_added)
					vector_emit_proj_pool_entry(dl, vs, vr, w_pos, w_rot, it.pending_proj_id, nc, nc, 0, nc, nc)
				}
			} else {
				if has_prev && show_old {
					vector_emit_proj_pool_entry(dl, vs, vr, w_pos, w_rot, it.prev_proj_id, col_removed, col_removed, 1)
				}
				if show_new {
					oc := col_part
					ic := col_part
					sc_col := col_score
					eg_col := col_engrave
					if search_dim {
						oc = col_dim
						ic = col_dim
						sc_col = col_dim
						eg_col = col_dim
					} else if app.diff.active {
						if it.stale {
							oc = col_warn
							ic = col_warn
						} else {
							switch it.diff_kind {
							case .Added, .Modified, .Moved:
								oc = col_added
								ic = col_added
							case .Unchanged:
								oc = col_unchanged
								ic = col_unchanged
							case .Removed:
								oc = col_removed
								ic = col_removed
							}
						}
						sc_col = oc
						eg_col = oc
					} else if it.overhang_warn {
						oc = col_warn
						ic = col_warn
					}
					if is_sel {
						oc = col_selected
						ic = col_selected
						sc_col = col_selected
						eg_col = col_selected
					} else if is_hov || search_hit {
						oc = col_white
						ic = col_white
					}
					vector_emit_proj_pool_entry(dl, vs, vr, w_pos, w_rot, it.proj_id, oc, ic, 0, sc_col, eg_col)
				}
			}

			// Live Re-link candidate preview over missing part
			if snap != nil && relink_pg != 0 && it.part_group_id == relink_pg &&
			   (app.diff.relink_hover_comp != max(u32) || app.diff.relink_hover_body != max(u32)) {
				cand_proj: Proj_Face_2D
				perr := Project_Error.Face_Not_Planar
				if app.diff.relink_hover_comp != max(u32) && int(app.diff.relink_hover_comp) < len(snap.comp_analysis) &&
				   snap.comp_analysis[app.diff.relink_hover_comp].lay_flattable {
					cand_proj, perr = project_component_flat(&snap.model, int(app.diff.relink_hover_comp), snap.comp_analysis[app.diff.relink_hover_comp], it.flipped_side, context.temp_allocator)
				} else if app.diff.relink_hover_body != max(u32) && int(app.diff.relink_hover_body) < len(snap.model.bodies) {
					if fid, ok_f := brep_best_planar_face_for_body(&snap.model, app.diff.relink_hover_body); ok_f {
						cand_proj, perr = project_planar_face(&snap.model, fid, context.temp_allocator)
					}
				}
				if perr == .None {
					col_relink := pack_rgba8(80, 224, 240, 235)
					vector_emit_proj_face(dl, vs, vr, w_pos, w_rot, &cand_proj, col_relink, col_relink, 1)
				}
			}

			// Crisp corner-bracket focus halo around active conflict in Vector Space
			if app.diff.active && active_diff_pg != 0 && it.part_group_id == active_diff_pg {
				corners := flat_item_world_corners_mm(vs, &it)
				sc_c: [4]Vec2
				for k in 0 ..< 4 { sc_c[k] = vector_mm_to_screen(vs, vr, corners[k]) }
				halo_col := pack_rgba8(255, 224, 96, 235)
				arm := f32(8.0)
				for k in 0 ..< 4 {
					p := sc_c[k]
					n_next := sc_c[(k + 1) % 4] - p
					n_prev := sc_c[(k + 3) % 4] - p
					ln := max(length32({n_next.x, n_next.y, 0}), 1.0)
					lp := max(length32({n_prev.x, n_prev.y, 0}), 1.0)
					_ = vec2d_push_line(dl, p, p + n_next * (min(arm, ln * 0.4) / ln), halo_col, 0, 0)
					_ = vec2d_push_line(dl, p, p + n_prev * (min(arm, lp * 0.4) / lp), halo_col, 0, 0)
				}
			}
		}
	}

	// Minimalist midpoint origin crosshair + dashed lever line (or R+A edge-align highlight/guide)
	if app.vec_transform_active && app.vec_transform_rotating {
		piv_px := vector_mm_to_screen(vs, vr, app.vec_rot_pivot_mm)
		guide_col := pack_rgba8(240, 240, 248, 220)
		arm := f32(6.0)
		_ = vec2d_push_line(dl, {piv_px.x - arm, piv_px.y}, {piv_px.x + arm, piv_px.y}, guide_col, 0, 0)
		_ = vec2d_push_line(dl, {piv_px.x, piv_px.y - arm}, {piv_px.x, piv_px.y + arm}, guide_col, 0, 0)
		if app.vec_rot_align.active {
			if app.vec_rot_align.has_edge {
				ghost_col := pack_rgba8(80, 224, 240, 165)
				for &it in vs.items {
					if !it.in_transform || it.kind != .Part { continue }
					w_pos, w_rot := flat_item_world_pose(vs, &it)
					sz := flat_item_local_size_mm(vs, &it)
					w_center := w_pos + sz * 0.5
					g_center := app.vec_rot_pivot_mm + rotate_vec2_cw_deg(w_center - app.vec_rot_pivot_mm, app.vec_rot_align.delta_deg)
					g_pos := g_center - sz * 0.5
					g_rot := normalize_deg_180(w_rot + app.vec_rot_align.delta_deg)
					vector_emit_proj_pool_entry(dl, vs, vr, g_pos, g_rot, it.proj_id, ghost_col, ghost_col, 1, ghost_col, ghost_col)
				}

				op0 := vector_mm_to_screen(vs, vr, app.vec_rot_align.orig_p0_mm)
				op1 := vector_mm_to_screen(vs, vr, app.vec_rot_align.orig_p1_mm)
				ep0 := vector_mm_to_screen(vs, vr, app.vec_rot_align.edge_p0_mm)
				ep1 := vector_mm_to_screen(vs, vr, app.vec_rot_align.edge_p1_mm)
				edge_col := pack_rgba8(80, 224, 240, 255)
				ref_col := pack_rgba8(80, 224, 240, 140)

				// Dashed H/V reference guide along aligned preview edge
				if app.vec_rot_align.target_horiz {
					y_ref := (ep0.y + ep1.y) * 0.5
					x_lo := min(ep0.x, ep1.x) - 40.0
					x_hi := max(ep0.x, ep1.x) + 40.0
					_ = vec2d_push_line(dl, {x_lo, y_ref}, {x_hi, y_ref}, ref_col, 1, 0)
				} else {
					x_ref := (ep0.x + ep1.x) * 0.5
					y_lo := min(ep0.y, ep1.y) - 40.0
					y_hi := max(ep0.y, ep1.y) + 40.0
					_ = vec2d_push_line(dl, {x_ref, y_lo}, {x_ref, y_hi}, ref_col, 1, 0)
				}

				// Highlighted reference edge on original item + perpendicular endpoint ticks
				_ = vec2d_push_line(dl, op0, op1, edge_col, 0, 0)
				dv := op1 - op0
				ln := math.hypot(dv.x, dv.y)
				if ln > 1e-3 {
					perp := Vec2{-dv.y / ln, dv.x / ln} * 4.0
					_ = vec2d_push_line(dl, op0 - perp, op0 + perp, edge_col, 0, 0)
					_ = vec2d_push_line(dl, op1 - perp, op1 + perp, edge_col, 0, 0)
				}
			}
		} else {
			_ = vec2d_push_line(dl, piv_px, ui.input.mouse_pos, pack_rgba8(180, 180, 192, 180), 1, 0)
		}
	}

	// Vector Space 'W+R' 2D radius selection circle guide
	if app.w_select.active && app.w_select.in_vector && app.w_select.radius_mode {
		r_col := pack_rgba8(96, 175, 255, 200)
		segs :: 48
		dist_r: f32 = 0
		prev_p := vector_mm_to_screen(vs, vr, app.w_select.vec_origin_mm + Vec2_f64{app.w_select.radius_mm, 0})
		for s in 1 ..= segs {
			ang := 2.0 * math.PI * f64(s) / f64(segs)
			cur_p := vector_mm_to_screen(vs, vr, app.w_select.vec_origin_mm + Vec2_f64{
				app.w_select.radius_mm * math.cos(ang),
				app.w_select.radius_mm * math.sin(ang),
			})
			dist_r = vec2d_push_line(dl, prev_p, cur_p, r_col, 1, dist_r)
			prev_p = cur_p
		}
	}

	// Interactive Align ('A' / 'A+E') guides: initiation crosshair, deadzone ticks, dashed lever, and target alignment line
	if app.vec_align.active {
		sp := app.vec_align.start_px
		cross_col := pack_rgba8(240, 240, 248, 220)
		dz := ALIGN_DEADZONE_PX
		_ = vec2d_push_line(dl, {sp.x - 5, sp.y}, {sp.x + 5, sp.y}, cross_col, 0, 0)
		_ = vec2d_push_line(dl, {sp.x, sp.y - 5}, {sp.x, sp.y + 5}, cross_col, 0, 0)
		dz_col := pack_rgba8(140, 148, 164, 150)
		_ = vec2d_push_line(dl, {sp.x, sp.y - dz}, {sp.x + dz, sp.y}, dz_col, 1, 0)
		_ = vec2d_push_line(dl, {sp.x + dz, sp.y}, {sp.x, sp.y + dz}, dz_col, 1, 0)
		_ = vec2d_push_line(dl, {sp.x, sp.y + dz}, {sp.x - dz, sp.y}, dz_col, 1, 0)
		_ = vec2d_push_line(dl, {sp.x - dz, sp.y}, {sp.x, sp.y - dz}, dz_col, 1, 0)
		_ = vec2d_push_line(dl, sp, ui.input.mouse_pos, pack_rgba8(180, 180, 192, 180), 1, 0)

		if app.vec_align.has_ref_bbox {
			rb := app.vec_align.ref_bbox_mm
			r00 := vector_mm_to_screen(vs, vr, {rb.min.x, rb.min.y})
			r10 := vector_mm_to_screen(vs, vr, {rb.max.x, rb.min.y})
			r11 := vector_mm_to_screen(vs, vr, {rb.max.x, rb.max.y})
			r01 := vector_mm_to_screen(vs, vr, {rb.min.x, rb.max.y})
			box_col := pack_rgba8(140, 156, 184, 120)
			d: f32 = 0
			d = vec2d_push_line(dl, r00, r10, box_col, 1, d)
			d = vec2d_push_line(dl, r10, r11, box_col, 1, d)
			d = vec2d_push_line(dl, r11, r01, box_col, 1, d)
			_ = vec2d_push_line(dl, r01, r00, box_col, 1, d)

			if app.vec_align.mode != .None {
				align_col := app.vec_align.center_mode ? pack_rgba8(80, 224, 240, 240) : col_selected
				ext :: f32(16.0)
				cx_mm := (rb.min.x + rb.max.x) * 0.5
				cy_mm := (rb.min.y + rb.max.y) * 0.5
				switch app.vec_align.mode {
				case .None:
				case .Left:
					a := vector_mm_to_screen(vs, vr, {rb.min.x, rb.min.y})
					b := vector_mm_to_screen(vs, vr, {rb.min.x, rb.max.y})
					_ = vec2d_push_line(dl, {a.x, a.y - ext}, {b.x, b.y + ext}, align_col, 0, 0)
				case .Right:
					a := vector_mm_to_screen(vs, vr, {rb.max.x, rb.min.y})
					b := vector_mm_to_screen(vs, vr, {rb.max.x, rb.max.y})
					_ = vec2d_push_line(dl, {a.x, a.y - ext}, {b.x, b.y + ext}, align_col, 0, 0)
				case .Top:
					a := vector_mm_to_screen(vs, vr, {rb.min.x, rb.min.y})
					b := vector_mm_to_screen(vs, vr, {rb.max.x, rb.min.y})
					_ = vec2d_push_line(dl, {a.x - ext, a.y}, {b.x + ext, b.y}, align_col, 0, 0)
				case .Bottom:
					a := vector_mm_to_screen(vs, vr, {rb.min.x, rb.max.y})
					b := vector_mm_to_screen(vs, vr, {rb.max.x, rb.max.y})
					_ = vec2d_push_line(dl, {a.x - ext, a.y}, {b.x + ext, b.y}, align_col, 0, 0)
				case .Center_H:
					a := vector_mm_to_screen(vs, vr, {rb.min.x, cy_mm})
					b := vector_mm_to_screen(vs, vr, {rb.max.x, cy_mm})
					_ = vec2d_push_line(dl, {a.x - ext, a.y}, {b.x + ext, b.y}, align_col, 0, 0)
				case .Center_V:
					a := vector_mm_to_screen(vs, vr, {cx_mm, rb.min.y})
					b := vector_mm_to_screen(vs, vr, {cx_mm, rb.max.y})
					_ = vec2d_push_line(dl, {a.x, a.y - ext}, {b.x, b.y + ext}, align_col, 0, 0)
				}
			}
		}
	}

	// Zero-alloc Pattern ('T') ghost previews + Axis 1 / Axis 2 guides
	if app.vec_pattern.active {
		pat := &app.vec_pattern
		include, any_sel := vector_space_collect_include_mask(vs, context.temp_allocator)
		if any_sel {
			overlap := pat.gap_1_mm < -1e-3 || (pat.rectangular && pat.gap_2_mm < -1e-3)
			ghost_col := overlap ? col_warn : pack_rgba8(80, 224, 240, 210)
			ghost_inner := overlap ? col_warn : pack_rgba8(80, 224, 240, 155)
			for j in 0 ..< pat.count_2 {
				for i in 0 ..< pat.count_1 {
					if i == 0 && j == 0 { continue }
					cell_off := pat.step_1_mm * f64(i) + pat.step_2_mm * f64(j)
					for &it, idx in vs.items {
						if !include[idx] { continue }
						w_pos, w_rot := flat_item_world_pose(vs, &it)
						if it.kind == .Sheet {
							corners := flat_item_world_corners_mm(vs, &it)
							dist: f32 = 0
							for k in 0 ..< 4 {
								p0 := vector_mm_to_screen(vs, vr, corners[k] + cell_off)
								p1 := vector_mm_to_screen(vs, vr, corners[(k + 1) % 4] + cell_off)
								dist = vec2d_push_line(dl, p0, p1, ghost_col, 1, dist)
							}
						} else if it.kind == .Label {
							if lp_proj := vector_space_get_label_proj(vs, &it); lp_proj != nil {
								vector_emit_proj_face(dl, vs, vr, w_pos + cell_off, w_rot, lp_proj, ghost_col, ghost_inner, 0)
							}
						} else {
							vector_emit_proj_pool_entry(dl, vs, vr, w_pos + cell_off, w_rot, it.proj_id, ghost_col, ghost_inner, 0)
						}
					}
					cp := vector_mm_to_screen(vs, vr, pat.base_center_mm + cell_off)
					_ = vec2d_push_line(dl, {cp.x - 3, cp.y}, {cp.x + 3, cp.y}, ghost_col, 0, 0)
					_ = vec2d_push_line(dl, {cp.x, cp.y - 3}, {cp.x, cp.y + 3}, ghost_col, 0, 0)
				}
			}

			c0_px := vector_mm_to_screen(vs, vr, pat.base_center_mm)
			c1_px := vector_mm_to_screen(vs, vr, pat.base_center_mm + pat.step_1_mm * f64(max(pat.count_1 - 1, 1)))
			ax1_col := (pat.active_axis == 0) ? pack_rgba8(80, 224, 240, 240) : pack_rgba8(160, 176, 196, 170)
			_ = vec2d_push_line(dl, c0_px, c1_px, ax1_col, 1, 0)
			if pat.rectangular && pat.count_2 >= 2 {
				c2_px := vector_mm_to_screen(vs, vr, pat.base_center_mm + pat.step_2_mm * f64(max(pat.count_2 - 1, 1)))
				ax2_col := (pat.active_axis == 1) ? pack_rgba8(80, 224, 240, 240) : pack_rgba8(160, 176, 196, 170)
				_ = vec2d_push_line(dl, c0_px, c2_px, ax2_col, 1, 0)
			}
		}
	}
}
