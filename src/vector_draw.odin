package main

import "core:math"

// --- 2D Vector Space Curve & Git-Diff Emitter (Zero Grid, Zero Labels!) ---

app_vector_vertices :: proc(app: ^App_State) -> []Vector_2D_Vertex {
	if app.vector_vertices == nil {
		app.vector_vertices = make([dynamic]Vector_2D_Vertex, 256, app.allocator)
	}
	return app.vector_vertices[:]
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

// Conservative under rotation. Reject before tessellation, instance upload and draw submission.
vector_offscreen :: proc(vr: Rect, center: Vec2, size: Vec2_f64, zoom: f32) -> bool {
	r := f32(size.x + size.y) * zoom * 0.5 + 130
	return center.x+r < vr.x0 || center.x-r > vr.x1 || center.y+r < vr.y0 || center.y-r > vr.y1
}

// Retained meshes allow several wheel ticks of magnification while keeping
// the same maximum 0.35 pixel chord error.
VECTOR_ZOOM_HEADROOM :: 1.6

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
	size := b.max - b.min
	if dl.instance_flags & 6 == 0 && vector_offscreen(vr, vector_mm_to_screen(vs, vr, offset_mm + size*0.5), size, vs.zoom) { dl.culled = true; return }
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
				r_px := seg.radius * f64(vs.zoom) * (dl.retained ? VECTOR_ZOOM_HEADROOM : 1.0)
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
				r_px := seg.radius * f64(vs.zoom) * (dl.retained ? VECTOR_ZOOM_HEADROOM : 1.0)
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
					0.35 / (dl.retained ? VECTOR_ZOOM_HEADROOM : 1.0),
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
	only_loop: int = -1,
) {
	pp := &vs.proj_pool
	slot := proj_pool_slot(pp, proj_id)
	if slot < 0 { return }
	b := pp.bboxes[slot]
	center := vector_mm_to_screen(vs, vr, offset_mm + (b.max - b.min) * 0.5)
	if dl.instance_flags & 6 == 0 && vector_offscreen(vr, center, b.max-b.min, vs.zoom) { dl.culled = true; return }
	c, s := f32(1), f32(0)
	if rotation_deg != 0 {
		angle := rotation_deg * (math.PI / 180.0)
		c, s = f32(math.cos(angle)), f32(math.sin(angle))
	}
	if only_loop >= 0 || (!dl.retained && dl.uses[slot] <= 1 && !dl.pattern_active) {
		// Keep unique parts in the same draw as adjacent uninstanced lines.
		first := dl.count
		vector_emit_local_mesh(dl, vs, slot, outer_col, inner_col, dash_mode, score_col, engrave_col,only_loop)
		for &v in dl.verts[first:dl.count] {
			v.pos = center + Vec2{v.pos.x*c - v.pos.y*s, v.pos.x*s + v.pos.y*c}
		}
		return
	}

	key := [6]u32{proj_id, outer_col, inner_col, dash_mode, score_col, engrave_col}
	vec2d_flush_raw(dl)
	// Every cell in this pattern uses the same ghost colors and dash mode.
	ghost := dl.pattern_active && dash_mode == 1 && len(dl.ghost_meshes) > 0
	mesh: [2]u32
	cached := false
	if ghost {
		mesh = dl.ghost_meshes[slot]
		cached = mesh[1] != 0
	} else {
		mesh, cached = dl.meshes[key]
	}
	if !cached {
		first := dl.count
		vector_emit_local_mesh(dl, vs, slot, outer_col, inner_col, dash_mode, score_col, engrave_col)
		mesh = {u32(first), u32(dl.count - first)}
		if ghost { dl.ghost_meshes[slot] = mesh } else { dl.meshes[key] = mesh }
		dl.raw_start = dl.count
	}
	if mesh[1] == 0 { return }
	n := len(dl.runs)
	if n > 0 && dl.runs[n-1].first == mesh[0] && dl.runs[n-1].instance != 0 {
		dl.runs[n-1].copies += 1
	} else {
		append(&dl.runs, Vector_Run{mesh[0], mesh[1], u32(len(dl.instances)), 1})
	}
	append(&dl.instances, Vector_Instance{{center.x, center.y, c, s}, dl.instance_flags, dl.hover_id})
}

vector_emit_local_mesh :: proc(
	dl: ^Vector_2D_Draw_List, vs: ^Vector_Space_State, slot: int,
	outer_col, inner_col, dash_mode, score_col, engrave_col: u32,
	only_loop: int = -1,
) {
	pp := &vs.proj_pool
	b := pp.bboxes[slot]
	map_pt :: proc(vs: ^Vector_Space_State, b: BBox2_f64, p: Vec2_f64) -> Vec2 {
		local := (p - (b.min + b.max) * 0.5) * f64(vs.zoom)
		return {f32(local.x), -f32(local.y)}
	}

	ls := int(pp.loop_start[slot])
	lc := int(pp.loop_count[slot])
	if only_loop >= lc { return }
	for li in max(0,only_loop) ..< (only_loop < 0 ? lc : only_loop+1) {
		lp := pp.loops[ls + li]
		col := (lp.is_outer != 0) ? outer_col : inner_col
		if lp.is_outer == 0 && Proj_Layer(lp.layer) == .Cut && dash_mode == 0 && outer_col != inner_col {
			col = lp.is_slot & 1 != 0 ? pack_rgba8(255,214,0,255) : pack_rgba8(255,128,0,255)
		}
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
				r_px := seg.radius * f64(vs.zoom) * (dl.retained ? VECTOR_ZOOM_HEADROOM : 1.0)
				cos_v := clamp_f64(1.0 - 0.35 / max(r_px, 1.0), -1.0, 1.0)
				dth := max(f64(1e-3), 2.0 * math.acos(cos_v))
				// At overview scale the existing 0.35 px chord tolerance is enough.
				steps := clamp(int(math.ceil(span / dth)), r_px < 2 ? 1 : 8, 256)
				prev_p := Vec2_f64{seg.center.x + seg.radius * math.cos(seg.start_angle), seg.center.y + seg.radius * math.sin(seg.start_angle)}
				for s in 1 ..= steps {
					t := f64(s) / f64(steps)
					ang := is_ccw ? (seg.start_angle + span * t) : (seg.start_angle - span * t)
					cur_p := Vec2_f64{seg.center.x + seg.radius * math.cos(ang), seg.center.y + seg.radius * math.sin(ang)}
					dist = vec2d_push_line(dl, map_pt(vs, b, prev_p), map_pt(vs, b, cur_p), col, dash_mode, dist)
					prev_p = cur_p
				}
			case .Circle:
				r_px := seg.radius * f64(vs.zoom) * (dl.retained ? VECTOR_ZOOM_HEADROOM : 1.0)
				cos_v := clamp_f64(1.0 - 0.35 / max(r_px, 1.0), -1.0, 1.0)
				dth := max(f64(1e-3), 2.0 * math.acos(cos_v))
				steps := clamp(int(math.ceil(2.0 * math.PI / dth)), r_px < 2 ? 4 : 24, 256)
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
					0.35 / (dl.retained ? VECTOR_ZOOM_HEADROOM : 1.0),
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

Vector_Cache_Key :: struct {
	revision: u64,
	count: int,
	zoom: f32,
	rect: Rect,
	selection_color: u32,
	preview: bool,
	design_selection: u64,
	bom_hover: u32,
	pattern: Vec_Pattern_State,
	aligning: bool,
	nodes, slot_mode, tab_mode: bool,
}

Inspector_Summary :: struct {
	valid, details_ready, has_parts, has_sheet, parented_art: bool,
	item_slots, curve_slots, receivers, sheets: [dynamic]int,
	frames: [dynamic]Path_Frame,
	partial_paths: bool,
	scope: Slot_Scope,
	revision: u64,
	items, curves, snapshot: rawptr,
	count, curve_count, first, first_curve, sel_cnt, members, instances: int,
	free_art, bound_art, parts: int,
	paths_checked, multiple_paths: bool,
	same_kind, same_group, has_group, mixed_parent, mixed_anchor: bool,
	mixed_host, mixed_side, mixed_size: bool,
	numbers: [Inspector_Field]struct { ready, mixed: bool, value: f64 },
}

Vector_Cache :: struct {
	solve: Draw_Solve,
	inspector: Inspector_Summary,
	links_revision: u64,
	links_items: rawptr,
	links_count: int,
	links: [dynamic]bool,
	links_valid: bool,
	links_generation: u64,
	culled: bool,
	tree: [dynamic]Vector_Tree_Row,
	tree_filtered: bool,
	search: struct {
		query: string,
		revision: u64,
		items: rawptr,
		count: int,
		matches: [dynamic]int,
	},
	tree_revision: u64,
	tree_items: rawptr,
	pick: [dynamic]Pick_Block,
	align_items: [dynamic]int,
	pick_revision: u64,
	pick_items: rawptr,
	pick_count: int,
	key: Vector_Cache_Key,
	pan: Vec2_f64,
	count: int,
	runs: [dynamic]Vector_Run,
}

vector_cache_destroy :: proc(cache: ^Vector_Cache) {
	delete(cache.inspector.item_slots)
	delete(cache.inspector.curve_slots)
	delete(cache.inspector.frames)
	delete(cache.inspector.receivers)
	delete(cache.inspector.sheets)
	delete(cache.links)
	delete(cache.runs)
	if len(cache.search.query) > 0 { delete(cache.search.query,cache.search.matches.allocator) }
	delete(cache.search.matches)
	delete(cache.tree)
	delete(cache.pick)
	delete(cache.align_items)
	draw_solve_destroy(&cache.solve)
	cache^ = {}
}

app_emit_vector_space_geometry :: proc(app: ^App_State, vr: Rect, dl: ^Vector_2D_Draw_List) {
	if dl == nil || rect_width(vr) < 8 || rect_height(vr) < 8 { return }
	if app.vector_vertices != nil && raw_data(dl.verts) == raw_data(app.vector_vertices) {
		dl.storage = &app.vector_vertices
	}
	begin := timer_start()
	defer { app.profiler.sample.geometry += timer_elapsed_ms(begin) }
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
	col_part := arrange_layer_color(.Cut)
	col_score := arrange_layer_color(.Score)
	col_engrave := arrange_layer_color(.Engrave)
	col_label := pack_rgba8(196, 196, 196, 255)
	col_dim := pack_rgba8(72, 72, 80, 255)

	vs_search, vs_search_sel := app_active_pane_search(app, .Vector_Space)
	mouse_in_vec := rect_contains(vr, ui.input.mouse_pos) && app.palette.kind == .None && !ui.drag_tab.active
	vec_modal_active := app.vec_transform_active || app.vec_align.active || app.vec_pattern.active
	if !app.slot_mode && !app.fx.picking && app.draw.tool == .Off && mouse_in_vec && !vec_modal_active && !ui.input.mouse_middle && ui.input.mouse_wheel == 0 {
		vs.hovered_item = app_pick_vector_item(vs, vr, ui.input.mouse_pos, app.diff.active, app.diff.mode, &app.vector_cache)
	} else {
		vs.hovered_item = FLAT_ITEM_NONE
	}

	// Cache the base layer. Cursor guides remain a separate, small dynamic stream.
	cache := &app.vector_cache
	nodes := app.draw.tool == .Nodes
	aligning := app.vec_rot_align.active && app.vec_transform_active && !nodes
	ghost := aligning && app.vec_rot_align.has_edge
	dl.retained = vs.preview_items == nil && vs.preview_label == nil && (app.draw.tool == .Off || nodes) && app.renderer.initialized &&
	              !app.diff.active && len(vs_search) == 0 &&
	              (!app.vec_transform_active || app.preview.gpu_active || nodes || aligning)
	miss := &app.profiler.sample.cache_miss
	miss^ = "disabled"
	if app.vec_transform_active && !app.preview.gpu_active && !nodes { miss^ = "cpu_transform" }
	if app.draw.tool != .Off && !nodes { miss^ = "draw_tool" }
	if len(vs_search) > 0 { miss^ = "search" }
	if app.diff.active { miss^ = "diff" }
	if !dl.retained && app.preview.gpu_active { app_materialize_preview(app) }
	if dl.retained {
		dl.constants.hover = vs.hovered_item
		key := Vector_Cache_Key{vs.revision, vector_space_total_count(vs), vs.zoom, vr, col_selected, app.preview.gpu_active,
			hash_bytes_simd(transmute([]u8)app.selected_parts), app.bom_hover, app.vec_pattern, aligning,nodes,app.slot_mode,app.tab_mode}
		if pat := &app.vec_pattern; pat.active && vector_pattern_dynamic(app) {
			// Only cell counts and overlap color affect retained geometry.
			key.pattern = Vec_Pattern_State{active = true, count_1 = pat.count_1, count_2 = pat.count_2,
			                                alternate_flip = pat.alternate_flip, base_center_mm = pat.base_center_mm}
			if vector_pattern_overlap(pat) { key.pattern.gap_1_mm = -1 }
			dl.constants.pivot = {f32(pat.step_1_mm.x)*vs.zoom, f32(pat.step_1_mm.y)*vs.zoom}
			dl.constants.delta = {f32(pat.step_2_mm.x)*vs.zoom, f32(pat.step_2_mm.y)*vs.zoom}
		}
		// Reproject the previous pixel coordinates around the viewport origin.
		// The expanded viewport must cover every newly visible pixel.
		ratio := vs.zoom / max(cache.key.zoom, f32(0.001))
		shift := (vs.pan_mm-cache.pan)*f64(vs.zoom)
		origin := Vec2{vr.x0+28, vr.y0+28}
		translation := Vec2{f32(shift.x), f32(shift.y)} + origin*(1-ratio)
		covered := max(math.abs(shift.x), math.abs(shift.y)) < 4096
		if cache.culled {
			covered = (vr.x0-128)*ratio+translation.x <= vr.x0 && (vr.x1+128)*ratio+translation.x >= vr.x1 &&
			          (vr.y0-128)*ratio+translation.y <= vr.y0 && (vr.y1+128)*ratio+translation.y >= vr.y1
		}
		base := key
		base.zoom = cache.key.zoom
		dl.reuse = app.renderer.vectors_valid && cache.key == base && ratio >= 0.5 && ratio <= VECTOR_ZOOM_HEADROOM && covered &&
		           (!app.vec_pattern.active || ratio == 1)
		if dl.reuse {
			miss^ = "none"
			dl.constants.pan = translation
			dl.constants.zoom_delta = ratio-1
			dl.count, dl.raw_start = cache.count, cache.count
			dl.runs = cache.runs
		} else {
			miss^ = "camera"
			if cache.key != base { miss^ = "key" }
			if cache.key.revision != base.revision { miss^ = "revision" }
			if !app.renderer.vectors_valid { miss^ = "invalidated" }
			app.renderer.vectors_valid = false
			cache.key, cache.pan = key, vs.pan_mm
		}
		if aligning && !ghost {
			// Collapse the ghost offscreen without rebuilding meshes on every edge crossing.
			dl.constants.pivot = {-1,-1}
			dl.constants.rotation = {}
		} else if app.preview.gpu_active || ghost {
			cb := &dl.constants
			cb.pivot = vector_mm_to_screen(vs,vr,app.preview.pivot_mm)
			cb.rotation = {1,0}
			switch app.vec_transform_mode {
			case .Move:
				cb.pivot = {}
				cb.delta = {f32(app.preview.delta_mm.x)*vs.zoom,f32(app.preview.delta_mm.y)*vs.zoom}
			case .Rotate:
				a := (ghost ? app.vec_rot_align.delta_deg : app.preview.angle_deg)*math.PI/180
				cb.rotation = {f32(math.cos(a)),f32(math.sin(a))}
			case .Spacing:
				d := f32(app.preview.scale-1)
				cb.spacing = {app.preview.axis == .Y ? 0 : d, app.preview.axis == .X ? 0 : d}
			}
		}
	}
	if !dl.reuse {
		if app.k3.allocator.procedure == nil { k3_frame_begin(&app.k3,app.allocator) }
		resize(&app.k3.styles,len(vs.items))
		for &style in app.k3.styles { style = {} }
		design := app_get_snapshot(app)
		selected_comp := []bool{}
		if design != nil {
			selected_comp = make([]bool, len(design.model.components), context.temp_allocator)
			for body, i in design.model.bodies {
				if i < len(app.selected_parts) && app.selected_parts[i] && int(body.component_idx) < len(selected_comp) {
					selected_comp[body.component_idx] = true
				}
			}
		}
		dl.pattern_active = app.vec_pattern.active
		if !dl.retained {
			dl.uses = make([]u32, len(app.vector_space.proj_pool.ids), context.temp_allocator)
			for &item in app.vector_space.items {
				if item.kind != .Part { continue }
				if slot := proj_pool_slot(&app.vector_space.proj_pool, item.proj_id); slot >= 0 { dl.uses[slot] += 1 }
			}
		}
		dl.meshes = make(map[[6]u32][2]u32, context.temp_allocator)
		dl.instances = make([dynamic]Vector_Instance, 0, len(app.vector_space.items) + 2, context.temp_allocator)
		dl.runs = make([dynamic]Vector_Run, 0, len(app.vector_space.items) + 1, context.temp_allocator)
		append(&dl.instances, Vector_Instance{pose = {0, 0, 1, 0}})
		if dl.retained {
			dl.instances[0].flags = 1
			append(&dl.instances, Vector_Instance{pose = {0,0,1,0}})
		}
		matches := vector_search_matches(vs,cache,vs_search)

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
		bom: []bool
		if snap != nil { bom = bom_members(&snap.model, app.bom_hover) }

		draw_order := [3]Flat_Item_Kind{.Sheet, .Part, .Label}
		scope := app.slot_mode ? slot_scope(app) : Slot_Scope.None
		for kind in draw_order {
			match := 0
			for &source, idx in vs.items {
				if source.kind != kind { continue }
				it := vector_view_item(vs,idx)
				if it.kind == .Part && app.diff.active && app.diff.mode == .Changes_Only && it.diff_kind == .Unchanged { continue }

				if it.arrival_t > 0.005 {
					dt := clamp_f32(ui.input.dt, 0.001, 0.05)
					nxt, anim := exp_smooth_f32(it.arrival_t, 0.0, 6.0, dt)
					it.arrival_t = nxt
					if anim { ui.animating = true }
				}

				is_sel := it.selected || flat_item_has_selected_group_ancestor(vs, it)
				if it.kind == .Part && !it.detached && it.diff_kind != .Removed {
					is_sel = is_sel || (int(it.source_body_id) < len(app.selected_parts) && app.selected_parts[it.source_body_id]) ||
					         (int(it.source_comp_idx) < len(selected_comp) && selected_comp[it.source_comp_idx])
				}
				is_hov := vs.hovered_item == it.id
				if dl.retained {
					dl.instance_flags = 1
					if app.preview.gpu_active && preview_moves(app,it) { dl.instance_flags |= 2 }
					dl.hover_id = is_sel ? 0 : it.id
					is_hov = false
				}
				if len(bom) > 0 {
					id := bom_component_id(vs, it, &snap.model)
					is_hov = is_hov || (int(id) < len(bom) && bom[id])
				}
				for match < len(matches) && matches[match] < idx { match += 1 }
				matched := match < len(matches) && matches[match] == idx
				search_dim := len(vs_search) > 0 && !matched
				search_hit := matched && match == vs_search_sel
				if app.draw.tool != .Off { is_sel,is_hov,search_hit = false,false,false }
				w_pos, w_rot := flat_item_world_pose(vs, it)

				// Sheets and labels are emitted in screen coordinates. Give moving
				// strokes their own instance, relative to the spacing participant.
				owner := -1
				if app.preview.gpu_active && it.kind != .Part {
					owner = preview_moves(app,it) ? idx : flat_item_geometric_parent_idx(vs, it)
					if owner >= 0 && preview_moves(app,&vs.items[owner]) {
						vec2d_flush_raw(dl)
						dl.instance_flags = 3
					} else {
						owner = -1
						dl.instance_flags = 1
					}
				}
				defer {
					if dl.retained && it.kind != .Part && dl.count > dl.raw_start {
						center: Vec2
						if owner >= 0 {
							center = vector_mm_to_screen(vs, vr, flat_item_world_center_mm(vs, &vs.items[owner]))
							for &v in dl.verts[dl.raw_start:dl.count] { v.pos -= center }
						}
						append(&dl.runs, Vector_Run{u32(dl.raw_start), u32(dl.count-dl.raw_start), u32(len(dl.instances)), 1})
						append(&dl.instances, Vector_Instance{pose = {center.x, center.y, 1, 0}, flags = dl.instance_flags, id = dl.hover_id})
						dl.raw_start = dl.count
					}
				}
				if it.kind == .Sheet {
					if owner < 0 && vector_offscreen(vr, vector_mm_to_screen(vs, vr, w_pos+it.size_mm*0.5), it.size_mm, vs.zoom) { dl.culled = true; continue }
					col := col_sheet
					if search_dim {
						col = col_dim
					} else if is_sel {
						col = col_selected
					} else if is_hov || search_hit {
						col = col_sheet_hov
					}
					if app.slot_mode { col = ui_apply_alpha(col_sheet,0.75) }
					corners := flat_item_world_corners_mm(vs, it)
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
					if app.slot_mode { col = ui_apply_alpha(col_label,0.85) }
					if lp_proj := vector_space_get_label_proj(vs, it); lp_proj != nil {
						vector_emit_proj_face(dl, vs, vr, w_pos, w_rot, lp_proj, col, col, 0)
					}
					continue
				}

				// .Part (with non-destructive old/new git-diff overlay, focus halo, and live re-link preview)
				old, current := flat_visible_projections(it, app.diff.active, app.diff.mode)
				if app.slot_mode {
					faint := ui_apply_alpha(col_part,0.85)
					if old != PROJ_ID_NONE { vector_emit_proj_pool_entry(dl,vs,vr,w_pos,w_rot,old,faint,faint,1) }
					if current != PROJ_ID_NONE {
						outer,inner := faint,faint
						if !app.tab_mode && slot_receiver(app,it,scope) {
							outer,inner = ui_apply_alpha(col_part,0.65),pack_rgba8(255,128,0,255)
						}
						app.k3.styles[idx] = {outer,inner,ui_apply_alpha(col_score,0.85),ui_apply_alpha(col_engrave,0.85)}
					}
					continue
				}
				if old != PROJ_ID_NONE {
					vector_emit_proj_pool_entry(dl, vs, vr, w_pos, w_rot, old, col_removed, col_removed, 1)
				}
				if current != PROJ_ID_NONE {
					if flat_item_has_pending_proj(it) {
						nc := is_sel ? col_selected : (is_hov ? col_white : col_added)
						app.k3.styles[idx] = {nc,nc,nc,nc}
					} else {
						oc := col_part
						ic := pack_rgba8(255,128,0,255)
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
							if app.diff.active { ic = col_selected }
							sc_col = col_selected
							eg_col = col_selected
						} else if is_hov || search_hit {
							oc = col_white
							ic = col_white
						}
						app.k3.styles[idx] = {oc,ic,sc_col,eg_col}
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
					corners := flat_item_world_corners_mm(vs, it)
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

		// The original stays fixed while A is held. Only the ghost instances rotate.
		if ghost || (aligning && dl.retained) {
			ghost_col := pack_rgba8(80, 224, 240, 165)
			vec2d_flush_raw(dl)
			if dl.retained { dl.instance_flags, dl.hover_id = 3, 0 }
			for idx in cache.align_items {
				it := &vs.items[idx]
				if it.kind != .Part { continue }
				pos, rot := flat_item_world_pose(vs, it)
				if !dl.retained {
					half := flat_item_local_size_mm(vs, it)*0.5
					pivot := app.vec_rot_pivot_mm
					pos = pivot + rotate_vec2_cw_deg(pos+half-pivot, app.vec_rot_align.delta_deg) - half
					rot = normalize_deg_180(rot+app.vec_rot_align.delta_deg)
				}
				vector_emit_proj_pool_entry(dl, vs, vr, pos, rot, it.proj_id, ghost_col, ghost_col, 1, ghost_col, ghost_col)
			}
		}
		if dl.retained {
			if app.vec_pattern.active {
				dl.instance_flags, dl.hover_id = 1, 0
				vector_emit_pattern(app, vr, dl, col_warn)
			}
			vec2d_flush_raw(dl)
			if cache.runs.allocator.procedure == nil { cache.runs = make([dynamic]Vector_Run, app.allocator) }
			clear(&cache.runs)
			append(&cache.runs, ..dl.runs[:])
			cache.count, cache.culled = dl.count, dl.culled
		}
	}
	if dl.retained {
		dl.base_count, dl.base_runs = dl.count, len(dl.runs)
	} else {
		app.renderer.vectors_valid = false
	}
	defer { if !dl.retained { vec2d_flush_raw(dl) } }

	// Draw the hovered contour as a screen-space guide, outside cached instances.
	if app.fx.picking || app.fx.hover.group != 0 { effect_markers(app,vr,dl) }
	if app.tab_mode {
		for t in app.slot_targets {
			col := t.marked ? pack_rgba8(255,214,0,255) : pack_rgba8(255,128,0,255)
			_ = vec2d_push_line(dl,vector_mm_to_screen(vs,vr,t.a),vector_mm_to_screen(vs,vr,t.b),col)
		}
	}
	if ref := app.hovered_slot; ref.flat_id != FLAT_ITEM_NONE {
		if idx := vector_space_find_by_id(vs,ref.flat_id); idx >= 0 {
			group := component_key(&vs.items[idx])
			scope := slot_scope(app)
			first := dl.count
			pp := &vs.proj_pool
			guide: [4]Vec2_f64
			guide_count := 0
			if ref.loop_index & EDGE_REF != 0 {
				slot := proj_pool_slot(pp,effect_source(vs,vs.items[idx].proj_id))
				if slot>=0 {
					idx := tab_segment(pp,slot,ref.loop_index)
					if ref.loop_index & NOTCH_REF!=0 {
						for lp in pp.loops[pp.loop_start[slot]:][:pp.loop_count[slot]] {
							if idx<lp.seg_start || idx>=lp.seg_start+lp.seg_count { continue }
							segs := pp.segs[lp.seg_start:][:lp.seg_count]
							ok: bool
							guide,ok = notch_profile(segs,int(idx-lp.seg_start),tab_winding(segs))
							if ok { guide_count = 3 }
							break
						}
					} else { guide[0],guide[1],guide_count = pp.segs[idx].p0,pp.segs[idx].p1,1 }
				}
			}
			for &it in vs.items {
				if it.kind!=.Part || component_key(&it)!=group || !slot_receiver(app,&it,scope) { continue }
				pos,rot := flat_item_world_pose(vs,&it)
				if ref.loop_index & EDGE_REF != 0 {
					b,_ := proj_pool_bbox(pp,it.proj_id)
					for k in 0..<guide_count {
						a := flat_map_point_sheet_mm(pos,rot,b,guide[k])
						end := flat_map_point_sheet_mm(pos,rot,b,guide[k+1])
						_ = vec2d_push_line(dl,vector_mm_to_screen(vs,vr,a),vector_mm_to_screen(vs,vr,end),col_white)
					}
				} else {
					vector_emit_proj_pool_entry(dl,vs,vr,pos,rot,it.proj_id,col_white,col_white,0,only_loop=int(ref.loop_index))
				}
			}
			last := dl.count
			for i := first; i+1 < last; i += 2 {
				a,b := dl.verts[i].pos,dl.verts[i+1].pos
				d := b-a
				n := Vec2{-d.y,d.x}/max(f32(0.001),math.sqrt(d.x*d.x+d.y*d.y))
				_ = vec2d_push_line(dl,a+n,b+n,col_white)
				_ = vec2d_push_line(dl,a-n,b-n,col_white)
			}
		}
	}

	// Spacing moves centers while retaining each profile's size.
	if s := app.vec_snap; app.vec_transform_active && s.stage != .Off {
		p := s.found ? vector_mm_to_screen(vs,vr,s.hit) : ui.input.mouse_pos
		col := pack_rgba8(66,240,210,255)
		if s.stage != .Origin {
			_ = vec2d_push_line(dl,vector_mm_to_screen(vs,vr,s.origin),p,col,1,0)
		}
		if s.found {
			for j in 0 ..< 4 {
				d := [4]Vec2{{-6,0},{0,-6},{6,0},{0,6}}
				_ = vec2d_push_line(dl,p+d[j],p+d[(j+1)%4],col,0,0)
			}
		}
	}
	if app.vec_transform_active && app.vec_transform_mode == .Spacing {
		pivot := vector_mm_to_screen(vs, vr, app.vec_rot_pivot_mm)
		guide := pack_rgba8(105, 204, 245, 185)
		marker := pack_rgba8(113, 225, 252, 255)
		if app.vec_axis_lock == .X {
			_ = vec2d_push_line(dl, {vr.x0, pivot.y}, {vr.x1, pivot.y}, guide, 1)
		} else if app.vec_axis_lock == .Y {
			_ = vec2d_push_line(dl, {pivot.x, vr.y0}, {pivot.x, vr.y1}, guide, 1)
		}
		guides := 0
		for &it in vs.items {
			if !it.in_transform { continue }
			if guides == 128 { break }
			origin := it
			origin.pos_mm = vs.item_tx[it.tx].original
			origin.label_anchor = vs.item_tx[it.tx].anchor
			a := vector_mm_to_screen(vs, vr, flat_item_world_center_mm(vs, &origin))
			b := vector_mm_to_screen(vs, vr, flat_item_world_center_mm(vs, &it))
			if app.preview.gpu_active { b = a+(a-pivot)*dl.constants.spacing }
			if !rect_contains(vr,a) && !rect_contains(vr,b) { continue }
			guides += 1
			_ = vec2d_push_line(dl, pivot, a, pack_rgba8(155, 164, 177, 140), 1)
			_ = vec2d_push_line(dl, a, b, guide)
			_ = vec2d_push_line(dl, a - Vec2{3, 3}, a + Vec2{3, 3}, guide)
			_ = vec2d_push_line(dl, a - Vec2{3, -3}, a + Vec2{3, -3}, guide)
			_ = vec2d_push_line(dl, b - Vec2{5, 0}, b + Vec2{5, 0}, marker)
			_ = vec2d_push_line(dl, b - Vec2{0, 5}, b + Vec2{0, 5}, marker)
		}
		_ = vec2d_push_line(dl, pivot - Vec2{7, 0}, pivot + Vec2{7, 0}, col_white)
		_ = vec2d_push_line(dl, pivot - Vec2{0, 7}, pivot + Vec2{0, 7}, col_white)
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

	if app.vec_pattern.active && !dl.retained {
		vector_emit_pattern(app, vr, dl, col_warn)
	}
	vector_emit_pattern_axes(app, vr, dl)
}

// Keep CPU culling for exceptionally large previews to bound retained uploads.
vector_pattern_dynamic :: proc(app: ^App_State) -> bool {
	pat := &app.vec_pattern
	return !app.preview.gpu_active && len(app.vector_space.items)*pat.count_1*pat.count_2 <= 262144
}

vector_pattern_overlap :: proc(pat: ^Vec_Pattern_State) -> bool {
	return pat.gap_1_mm < -1e-3 || (pat.rectangular && pat.gap_2_mm < -1e-3)
}

vector_emit_pattern :: proc(app: ^App_State, vr: Rect, dl: ^Vector_2D_Draw_List, col_warn: u32) {
	vs := &app.vector_space
	pat := &app.vec_pattern
	include, any_sel := vector_space_collect_include_mask(vs, context.temp_allocator)
	if any_sel {
		dl.ghost_meshes = make([][2]u32, len(vs.proj_pool.ids), context.temp_allocator)
		// Avoid growing temporary streams repeatedly for large rectangular arrays.
		selected := 0
		for yes in include { if yes { selected += 1 } }
		extra := min(selected*(pat.count_1*pat.count_2-1), 65536)
		reserve(&dl.instances, len(dl.instances)+extra)
		reserve(&dl.runs, len(dl.runs)+extra)
		overlap := vector_pattern_overlap(pat)
		dynamic_cells := dl.retained && vector_pattern_dynamic(app)
		if dynamic_cells { vec2d_flush_raw(dl) }
		ghost_col := overlap ? col_warn : pack_rgba8(80, 224, 240, 210)
		ghost_inner := overlap ? col_warn : pack_rgba8(80, 224, 240, 155)
		for j in 0 ..< pat.count_2 {
			for i in 0 ..< pat.count_1 {
				if i == 0 && j == 0 { continue }
				flip := pat.alternate_flip && (j*pat.count_1+i)%2 == 1
				cell_off := pat.step_1_mm * f64(i) + pat.step_2_mm * f64(j)
				if dynamic_cells {
					dl.instance_flags = 5 | (u32(i)<<8) | (u32(j)<<16)
					cell_off = {}
				}
				for &it, idx in vs.items {
					if !include[idx] { continue }
					w_pos, w_rot := flat_item_world_pose(vs, &it)
					if flip {
						w_pos = pat.base_center_mm*2 - w_pos - flat_item_local_size_mm(vs, &it)
						w_rot += 180
					}
					if it.kind == .Sheet {
						corners := flat_item_world_corners_mm(vs, &it)
						if flip { for &pt in corners { pt = pat.base_center_mm*2 - pt } }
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
				if dynamic_cells { vec2d_flush_raw(dl) }
			}
		}
		if dynamic_cells { dl.instance_flags = 1 }
	}
}

vector_emit_pattern_axes :: proc(app: ^App_State, vr: Rect, dl: ^Vector_2D_Draw_List) {
	vs := &app.vector_space
	if pat := &app.vec_pattern; pat.active {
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
