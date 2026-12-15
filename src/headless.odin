package main

import "base:intrinsics"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"

verify_invariants :: proc(app: ^App_State) -> bool {
	// 1. Panel Tree invariants (UI_GUIDELINES.md §8)
	if pt_ok, pt_reason := panel_tree_verify_invariants(&app.panels); !pt_ok {
		log_msg(.Error, "Invariant violation (Panel_Tree): %s", pt_reason)
		return false
	}

	// 2. Vector Space v2 invariants (Flat_Item: unique IDs, unique sheet_rank, valid acyclic parent_id, no NaNs)
	for it, i in app.vector_space.overlays {
		if it.id == 0 || proj_pool_slot(&app.vector_space.proj_pool, it.proj_id) < 0 ||
		   math.is_nan(it.pos_mm.x) || math.is_nan(it.pos_mm.y) || math.is_nan(it.rot_deg) { return false }
		for prev in app.vector_space.overlays[:i] {
			if prev.id == it.id { return false }
			if !it.stale && !prev.stale && it.source_comp_idx == prev.source_comp_idx &&
			   (it.source_comp_idx != max(u32) || it.source_body_id == prev.source_body_id) { return false }
		}
	}
	for l in app.vector_space.art {
		if l.id == 0 || !overlay_valid_line(l.a,l.b) || l.layer > .Score { return false }
	}
	for l in app.vector_space.fragments { if !overlay_valid_line(l.a,l.b) { return false } }
	sheet_ranks_used: [MAX_SHEET_COUNT]bool
	for it, i in app.vector_space.items {
		if it.id == FLAT_ITEM_NONE {
			log_msg(.Error, "Invariant violation: Arrange item at %d has FLAT_ITEM_NONE id", i)
			return false
		}
		for j in i + 1 ..< len(app.vector_space.items) {
			if app.vector_space.items[j].id == it.id {
				log_msg(.Error, "Invariant violation: duplicate Flat_Item id #%d", it.id)
				return false
			}
		}
		if math.is_nan(it.pos_mm.x) || math.is_nan(it.pos_mm.y) || math.is_nan(it.rot_deg) {
			log_msg(.Error, "Invariant violation: Arrange item #%d has NaN pos or rotation", it.id)
			return false
		}
		if it.kind == .Sheet {
			if math.is_nan(it.size_mm.x) || math.is_nan(it.size_mm.y) || it.size_mm.x <= 0 || it.size_mm.y <= 0 {
				log_msg(.Error, "Invariant violation: Sheet #%d invalid size", it.id)
				return false
			}
			if int(it.sheet_rank) >= MAX_SHEET_COUNT {
				log_msg(.Error, "Invariant violation: Sheet #%d rank %d out of range", it.id, it.sheet_rank)
				return false
			}
			if sheet_ranks_used[it.sheet_rank] {
				log_msg(.Error, "Invariant violation: duplicate sheet_rank %d", it.sheet_rank)
				return false
			}
			sheet_ranks_used[it.sheet_rank] = true
		} else if it.kind == .Part {
			if it.proj_id != PROJ_ID_NONE {
				pb, ok_pb := proj_pool_bbox(&app.vector_space.proj_pool, it.proj_id)
				if !ok_pb {
					log_msg(.Error, "Invariant violation: Arrange item #%d dangling proj_id #%d", it.id, it.proj_id)
					return false
				}
				if pb.min.x > pb.max.x + 1e-6 || pb.min.y > pb.max.y + 1e-6 {
					log_msg(.Error, "Invariant violation: Arrange item #%d inverted bbox", it.id)
					return false
				}
			}
			if it.prev_proj_id != PROJ_ID_NONE && proj_pool_slot(&app.vector_space.proj_pool, it.prev_proj_id) < 0 {
				log_msg(.Error, "Invariant violation: Arrange item #%d dangling prev_proj_id #%d", it.id, it.prev_proj_id)
				return false
			}
			if it.pending_proj_id != PROJ_ID_NONE {
				pb, ok_pb := proj_pool_bbox(&app.vector_space.proj_pool, it.pending_proj_id)
				if !ok_pb {
					log_msg(.Error, "Invariant violation: Arrange item #%d dangling pending_proj_id #%d", it.id, it.pending_proj_id)
					return false
				}
				if pb.min.x > pb.max.x + 1e-6 || pb.min.y > pb.max.y + 1e-6 {
					log_msg(.Error, "Invariant violation: Arrange item #%d inverted pending_proj bbox", it.id)
					return false
				}
			}
		}
		if it.parent_id != FLAT_ITEM_NONE {
			if vector_space_find_by_id(&app.vector_space, it.parent_id) < 0 {
				log_msg(.Error, "Invariant violation: item #%d dangling parent_id #%d", it.id, it.parent_id)
				return false
			}
			if flat_item_is_descendant_of(&app.vector_space, it.id, it.id) {
				log_msg(.Error, "Invariant violation: cycle in parent_id at item #%d", it.id)
				return false
			}
		}
	}

	// 3. Git-Diff invariants
	if app.diff.active {
		if app.diff.added_count + app.diff.modified_count + app.diff.removed_count + app.diff.qty_changed_count + app.diff.moved_count != len(app.diff.changes) {
			log_msg(.Error, "Invariant violation: diff summary counts mismatch changes len")
			return false
		}
		pend_cnt := 0
		for ch in app.diff.changes {
			if ch.resolution == .Pending { pend_cnt += 1 }
		}
		if pend_cnt != app.diff.unresolved_count {
			log_msg(.Error, "Invariant violation: diff unresolved_count %d != actual pending %d", app.diff.unresolved_count, pend_cnt)
			return false
		}
		if len(app.diff.changes) > 0 && (app.diff.active_change < 0 || app.diff.active_change >= len(app.diff.changes)) {
			log_msg(.Error, "Invariant violation: diff active_change %d out of range [0..%d)", app.diff.active_change, len(app.diff.changes))
			return false
		}
	}

	// 3b. Undo/Redo & B-rep blob deduplication invariants
	if len(app.undo_stack) == 0 {
		if app.undo_cursor != -1 {
			log_msg(.Error, "Invariant violation: empty undo_stack with undo_cursor=%d", app.undo_cursor)
			return false
		}
	} else {
		if app.undo_cursor < 0 || app.undo_cursor >= len(app.undo_stack) {
			log_msg(.Error, "Invariant violation: undo_cursor=%d out of range [0..%d)", app.undo_cursor, len(app.undo_stack))
			return false
		}
	}
	for u, ui in app.undo_stack {
		if u.curr_blob_id != 0 && app_find_brep_blob(app, u.curr_blob_id) == nil {
			log_msg(.Error, "Invariant violation: undo entry %d dangling curr_blob_id=%d", ui, u.curr_blob_id)
			return false
		}
		if u.prev_blob_id != 0 && app_find_brep_blob(app, u.prev_blob_id) == nil {
			log_msg(.Error, "Invariant violation: undo entry %d dangling prev_blob_id=%d", ui, u.prev_blob_id)
			return false
		}
		for pit in u.items {
			if pit.kind == u8(Flat_Item_Kind.Part) || pit.kind == PACKED_OVERLAY {
				if pit.proj_id != PROJ_ID_NONE && proj_pool_slot(&app.vector_space.proj_pool, pit.proj_id) < 0 {
					log_msg(.Error, "Invariant violation: undo entry %d dangling proj_id=%d", ui, pit.proj_id)
					return false
				}
				if pit.prev_proj_id != PROJ_ID_NONE && proj_pool_slot(&app.vector_space.proj_pool, pit.prev_proj_id) < 0 {
					log_msg(.Error, "Invariant violation: undo entry %d dangling prev_proj_id=%d", ui, pit.prev_proj_id)
					return false
				}
				if pit.pending_proj_id != PROJ_ID_NONE && proj_pool_slot(&app.vector_space.proj_pool, pit.pending_proj_id) < 0 {
					log_msg(.Error, "Invariant violation: undo entry %d dangling pending_proj_id=%d", ui, pit.pending_proj_id)
					return false
				}
			}
		}
	}

	// 3c. Version_Store SoA invariants
	vc := len(app.versions.ids)
	if len(app.versions.parent_ids) != vc || len(app.versions.timestamps_unix) != vc ||
	   len(app.versions.triggers) != vc || len(app.versions.label_str_ids) != vc ||
	   len(app.versions.content_hashes) != vc || len(app.versions.curr_blob_ids) != vc ||
	   len(app.versions.prev_blob_ids) != vc || len(app.versions.metas) != vc ||
	   len(app.versions.item_starts) != vc || len(app.versions.item_counts) != vc {
		log_msg(.Error, "Invariant violation: Version_Store SoA column length mismatch")
		return false
	}
	if app.versions.active_id != 0 && version_store_find(&app.versions, app.versions.active_id) < 0 {
		log_msg(.Error, "Invariant violation: Version_Store dangling active_id=%d", app.versions.active_id)
		return false
	}
	total_vi := len(app.versions.items.id)
	for vi in 0 ..< vc {
		if app.versions.curr_blob_ids[vi] != 0 && app_find_brep_blob(app, app.versions.curr_blob_ids[vi]) == nil {
			log_msg(.Error, "Invariant violation: version v%d dangling curr_blob_id=%d", app.versions.ids[vi], app.versions.curr_blob_ids[vi])
			return false
		}
		if app.versions.prev_blob_ids[vi] != 0 && app_find_brep_blob(app, app.versions.prev_blob_ids[vi]) == nil {
			log_msg(.Error, "Invariant violation: version v%d dangling prev_blob_id=%d", app.versions.ids[vi], app.versions.prev_blob_ids[vi])
			return false
		}
		st := int(app.versions.item_starts[vi])
		cnt := int(app.versions.item_counts[vi])
		if st < 0 || cnt < 0 || st + cnt > total_vi {
			log_msg(.Error, "Invariant violation: version v%d item slice [%d..%d) out of bounds (%d)", app.versions.ids[vi], st, st + cnt, total_vi)
			return false
		}
		for k in st ..< st + cnt {
			if app.versions.items.kind[k] == u8(Flat_Item_Kind.Part) || app.versions.items.kind[k] == PACKED_OVERLAY {
				pid := app.versions.items.proj_id[k]
				if pid != PROJ_ID_NONE && proj_pool_slot(&app.vector_space.proj_pool, pid) < 0 {
					log_msg(.Error, "Invariant violation: version v%d dangling proj_id=%d", app.versions.ids[vi], pid)
					return false
				}
				ppid := app.versions.items.prev_proj_id[k]
				if ppid != PROJ_ID_NONE && proj_pool_slot(&app.vector_space.proj_pool, ppid) < 0 {
					log_msg(.Error, "Invariant violation: version v%d dangling prev_proj_id=%d", app.versions.ids[vi], ppid)
					return false
				}
				pend := app.versions.items.pending_proj_id[k]
				if pend != PROJ_ID_NONE && proj_pool_slot(&app.vector_space.proj_pool, pend) < 0 {
					log_msg(.Error, "Invariant violation: version v%d dangling pending_proj_id=%d", app.versions.ids[vi], pend)
					return false
				}
			}
		}
	}
	if app.curr_blob_id != 0 && app_find_brep_blob(app, app.curr_blob_id) == nil {
		log_msg(.Error, "Invariant violation: dangling app.curr_blob_id=%d", app.curr_blob_id)
		return false
	}
	if app.prev_blob_id != 0 && app_find_brep_blob(app, app.prev_blob_id) == nil {
		log_msg(.Error, "Invariant violation: dangling app.prev_blob_id=%d", app.prev_blob_id)
		return false
	}

	// 4. Snapshot & Camera invariants
	snap := app_get_snapshot(app)
	if snap == nil {
		if app.selected_face != max(u32) {
			log_msg(.Error, "Invariant violation: selected_face=%d while snapshot is nil", app.selected_face)
			return false
		}
		return true
	}

	model := &snap.model
	if model.header == nil || model.header.magic != BRP0_MAGIC || model.header.version != BRP0_VERSION {
		log_msg(.Error, "Invariant violation: corrupted BRP0 header")
		return false
	}
	if len(snap.comp_analysis) != len(model.components) {
		log_msg(.Error, "Invariant violation: comp_analysis len %d != component_count %d", len(snap.comp_analysis), len(model.components))
		return false
	}
	if app.selected_face != max(u32) && int(app.selected_face) >= len(model.faces) {
		log_msg(.Error, "Invariant violation: selected_face=%d >= face_count=%d", app.selected_face, len(model.faces))
		return false
	}
	if len(snap.edge_verts) % 2 != 0 {
		log_msg(.Error, "Invariant violation: edge_verts count %d is not even", len(snap.edge_verts))
		return false
	}
	for b in model.bodies {
		for k in 0 ..< 3 {
			if b.bbox_min[k] > b.bbox_max[k] + 1e-6 {
				log_msg(.Error, "Invariant violation: body %d inverted bbox on axis %d", b.body_id, k)
				return false
			}
			if math.is_nan(b.bbox_min[k]) || math.is_nan(b.bbox_max[k]) {
				log_msg(.Error, "Invariant violation: body %d NaN bbox", b.body_id)
				return false
			}
		}
	}
	if math.is_nan(app.camera.distance) || app.camera.distance <= 0 {
		log_msg(.Error, "Invariant violation: invalid camera distance %f", app.camera.distance)
		return false
	}
	return true
}

dump_state_json :: proc(app: ^App_State, path: string) -> bool {
	if len(path) == 0 {
		return true
	}
	if dir := filepath.dir(path); len(dir) > 0 && dir != "." {
		_ = os.make_directory_all(dir)
	}

	snap := app_get_snapshot(app)
	gen: u64 = 0
	src_label := ""
	components := 0
	nodes := 0
	bodies := 0
	faces := 0
	edges := 0
	mesh_tris := 0
	edge_verts := 0
	bmin := Vec3_f64{0, 0, 0}
	bmax := Vec3_f64{0, 0, 0}

	if snap != nil {
		gen = snap.generation
		src_label = snap.source_label
		components = len(snap.model.components)
		nodes = len(snap.model.nodes)
		bodies = len(snap.model.bodies)
		faces = len(snap.model.faces)
		edges = len(snap.model.edges)
		mesh_tris = len(snap.model.mesh_indices) / 3
		edge_verts = len(snap.edge_verts)
		bmin = snap.model.bbox.min
		bmax = snap.model.bbox.max
	}

	sel_str := (app.selected_face == max(u32)) ? "null" : fmt.tprintf("%d", app.selected_face)
	ingests := intrinsics.atomic_load_explicit(&app.server.ingest_count, .Relaxed)

	esc_export, _ := strings.replace_all(app_get_last_export(app), "\\", "/", context.temp_allocator)
	esc_status, _ := strings.replace_all(app_get_status(app), "\\", "/", context.temp_allocator)
	esc_src, _ := strings.replace_all(src_label, "\\", "/", context.temp_allocator)

	hidden_cnt := 0
	if snap != nil {
		for bi in 0 ..< len(snap.model.bodies) {
			if app_is_body_hidden_in_design(app, u32(bi)) { hidden_cnt += 1 }
		}
	}
	sb := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(
		&sb,
		"{{\n" +
		"  \"art_count\": %d,\n" +
		"  \"fragment_count\": %d,\n" +
		"  \"overlay_count\": %d,\n" +
		"  \"command_count\": %d,\n" +
		"  \"snapshot_generation\": %d,\n" +
		"  \"source_label\": \"%s\",\n" +
		"  \"selected_face\": %s,\n" +
		"  \"selected_part_count\": %d,\n" +
		"  \"component_count\": %d,\n" +
		"  \"node_count\": %d,\n" +
		"  \"body_count\": %d,\n" +
		"  \"face_count\": %d,\n" +
		"  \"edge_count\": %d,\n" +
		"  \"mesh_triangles\": %d,\n" +
		"  \"edge_vertices\": %d,\n" +
		"  \"panel_leaf_count\": %d,\n" +
		"  \"vector_flat_count\": %d,\n" +
		"  \"vector_item_count\": %d,\n" +
		"  \"vector_sheet_count\": %d,\n" +
		"  \"vector_part_count\": %d,\n" +
		"  \"vector_label_count\": %d,\n" +
		"  \"diff_active\": %v,\n" +
		"  \"diff_added\": %d,\n" +
		"  \"diff_modified\": %d,\n" +
		"  \"diff_removed\": %d,\n" +
		"  \"diff_moved\": %d,\n" +
		"  \"diff_qty_changed\": %d,\n" +
		"  \"diff_missing\": %d,\n" +
		"  \"diff_unresolved\": %d,\n" +
		"  \"diff_mode\": \"%v\",\n" +
		"  \"hidden_part_count\": %d,\n" +
		"  \"outliner_design_collapsed\": %v,\n" +
		"  \"outliner_vector_collapsed\": %v,\n" +
		"  \"flat_prompt_active\": %v,\n" +
		"  \"flat_prompt_invalid_count\": %d,\n" +
		"  \"bbox_min_mm\": [%.6f, %.6f, %.6f],\n" +
		"  \"bbox_max_mm\": [%.6f, %.6f, %.6f],\n" +
		"  \"server_ingests\": %d,\n" +
		"  \"undo_count\": %d,\n" +
		"  \"undo_cursor\": %d,\n" +
		"  \"brep_blob_count\": %d,\n" +
		"  \"proj_pool_count\": %d,\n" +
		"  \"version_count\": %d,\n" +
		"  \"active_version_id\": %d,\n" +
		"  \"project_dirty\": %v,\n" +
		"  \"last_export\": \"%s\",\n" +
		"  \"status\": \"%s\"\n" +
		"}}\n",
		len(app.vector_space.art), len(app.vector_space.fragments),
		len(app.vector_space.overlays),
		app.command_count,
		gen,
		esc_src,
		sel_str,
		app_selected_part_count(app),
		components,
		nodes,
		bodies,
		faces,
		edges,
		mesh_tris,
		edge_verts,
		panel_leaf_count(&app.panels),
		vector_space_count_kind(&app.vector_space, .Part),
		len(app.vector_space.items),
		vector_space_count_kind(&app.vector_space, .Sheet),
		vector_space_count_kind(&app.vector_space, .Part),
		vector_space_count_kind(&app.vector_space, .Label),
		app.diff.active,
		app.diff.added_count,
		app.diff.modified_count,
		app.diff.removed_count,
		app.diff.moved_count,
		app.diff.qty_changed_count,
		app.diff.missing_count,
		app.diff.unresolved_count,
		app.diff.mode,
		hidden_cnt,
		app.outliner_design_collapsed,
		app.outliner_vector_collapsed,
		app.flat_prompt.active,
		app.flat_prompt.invalid_count,
		bmin.x, bmin.y, bmin.z,
		bmax.x, bmax.y, bmax.z,
		ingests,
		len(app.undo_stack),
		app.undo_cursor,
		len(app.brep_blobs),
		len(app.vector_space.proj_pool.ids),
		len(app.versions.ids),
		app.versions.active_id,
		app_project_is_dirty(app),
		esc_export,
		esc_status,
	)

	werr := os.write_entire_file(path, transmute([]u8)strings.to_string(sb))
	if werr != nil {
		log_msg(.Error, "Failed to write state dump '%s': %v", path, werr)
		return false
	}
	return true
}

headless_exec_line :: proc(app: ^App_State, line_num: int, raw_line: string) -> bool {
	trimmed := strings.trim_space(raw_line)
	if len(trimmed) == 0 || strings.has_prefix(trimmed, "#") {
		return true
	}

	toks := strings.fields(trimmed, context.temp_allocator)
	if len(toks) == 0 {
		return true
	}

	verb := toks[0]
	switch verb {
	case "load_sample":
		name := len(toks) >= 2 ? toks[1] : "plate_with_hole"
		return app_execute_command(app, Cmd_Load_Sample{name = name})

	case "load_brp0":
		if len(toks) < 2 {
			log_msg(.Error, "Line %d: load_brp0 requires <path>", line_num)
			return false
		}
		return app_execute_command(app, Cmd_Load_File{path = toks[1]})

	case "save_brp0":
		if len(toks) < 2 {
			log_msg(.Error, "Line %d: save_brp0 requires <path>", line_num)
			return false
		}
		return app_execute_command(app, Cmd_Save_BRP0{path = toks[1]})

	case "post_sample":
		if !app.server.running {
			log_msg(.Error, "Line %d: HTTP ingest server not running", line_num)
			return false
		}
		name := len(toks) >= 2 ? toks[1] : "plate_with_hole"
		raw := brep_build_sample_plate(120.0, 80.0, 18.0, 14.0, 15.0, context.temp_allocator)
		status, resp, ok := http_post_brp0(app.server.port, raw, name, context.temp_allocator)
		if !ok || status != 200 {
			log_msg(.Error, "Line %d: post_sample HTTP POST failed (status=%d, body=%s)", line_num, status, resp)
			return false
		}
		app_consume_server_ingest(app)
		return app_get_snapshot(app) != nil

	case "post_brp0":
		if len(toks) < 2 || !app.server.running {
			log_msg(.Error, "Line %d: post_brp0 requires <path> and running server", line_num)
			return false
		}
		raw, rerr := os.read_entire_file(toks[1], context.temp_allocator)
		if rerr != nil {
			log_msg(.Error, "Line %d: post_brp0 read failed: %v", line_num, rerr)
			return false
		}
		status, resp, ok := http_post_brp0(app.server.port, raw, filepath.base(toks[1]), context.temp_allocator)
		if !ok || status != 200 {
			log_msg(.Error, "Line %d: post_brp0 HTTP POST failed (status=%d, body=%s)", line_num, status, resp)
			return false
		}
		app_consume_server_ingest(app)
		return app_get_snapshot(app) != nil

	case "select_face":
		if len(toks) < 2 {
			log_msg(.Error, "Line %d: select_face requires <face_id>", line_num)
			return false
		}
		fid, ok := strconv.parse_int(toks[1])
		if !ok || fid < 0 {
			log_msg(.Error, "Line %d: invalid face_id '%s'", line_num, toks[1])
			return false
		}
		return app_execute_command(app, Cmd_Select_Face{face_id = u32(fid)})

	case "select_part":
		if len(toks) < 2 {
			log_msg(.Error, "Line %d: select_part requires <body_id> [add]", line_num)
			return false
		}
		bid, ok := strconv.parse_int(toks[1])
		if !ok || bid < 0 {
			log_msg(.Error, "Line %d: invalid body_id '%s'", line_num, toks[1])
			return false
		}
		additive := len(toks) >= 3 && (toks[2] == "add" || toks[2] == "true" || toks[2] == "1")
		return app_execute_command(app, Cmd_Select_Part{body_id = u32(bid), additive = additive})

	case "box_select_mm":
		if len(toks) != 6 { return false }
		coords: [4]f64
		for &v, i in coords {
			x, ok := strconv.parse_f64(toks[i + 1])
			if !ok { return false }
			v = x
		}
		expected, valid := strconv.parse_int(toks[5])
		if !valid { return false }
		if !app.ui.has_vector_rect { app_build_ui(app, UI_Input{viewport_w = 1440, viewport_h = 820, dt = 0.016}, nil) }
		vr := app.ui.vector_rect
		if !app.ui.has_vector_rect || !app_execute_command(app, Cmd_Box_Select{
			in_vector = true,
			start_pos = vector_mm_to_screen(&app.vector_space, vr, {coords[0], coords[1]}),
			end_pos   = vector_mm_to_screen(&app.vector_space, vr, {coords[2], coords[3]}),
		}) { return false }
		actual := vector_space_selected_count(&app.vector_space)
		if actual != expected { log_msg(.Error, "Line %d: expected %d selected, got %d", line_num, expected, actual) }
		return actual == expected

	case "edit_selected":
		if len(toks) < 3 { return false }
		field: Inspector_Field
		switch toks[1] {
		case "x": field = .Pos_X
		case "y": field = .Pos_Y
		case "rotation": field = .Rot_Deg
		case "width": field = .Sheet_W
		case "height": field = .Sheet_H
		case "label_height": field = .Label_Height
		case: return false
		}
		return app_execute_command(app, Cmd_Edit_Selected{field, strings.join(toks[2:], " ", context.temp_allocator)})
	case "frame_arrange":
		app_build_ui(app, UI_Input{viewport_w = 1440, viewport_h = 820, dt = 0.016}, nil)
		return app_execute_command(app, Cmd_Frame_Selection{arrange = true})
	case "select_component":
		if len(toks) != 2 { return false }
		id, ok := strconv.parse_int(toks[1])
		if !ok || id < 0 || id >= int(max(u32)) { return false }
		return app_execute_command(app, Cmd_Select_Component{u32(id)})
	case "select_flat":
		if len(toks) < 2 {
			log_msg(.Error, "Line %d: select_flat requires <flat_id> [add]", line_num)
			return false
		}
		fid, ok := strconv.parse_int(toks[1])
		if !ok || fid < 0 {
			log_msg(.Error, "Line %d: invalid flat_id '%s'", line_num, toks[1])
			return false
		}
		additive := len(toks) >= 3 && (toks[2] == "add" || toks[2] == "true" || toks[2] == "1")
		return app_execute_command(app, Cmd_Select_Flat{flat_id = u32(fid), additive = additive})

	case "clear_selection":
		return app_execute_command(app, Cmd_Clear_Selection{})

	case "select_all_parts":
		return app_execute_command(app, Cmd_Select_All_Parts{})

	case "select_node":
		if len(toks) < 2 {
			log_msg(.Error, "Line %d: select_node requires <node_idx> [add]", line_num)
			return false
		}
		nid, ok := strconv.parse_int(toks[1])
		if !ok || nid < 0 {
			log_msg(.Error, "Line %d: invalid node_idx '%s'", line_num, toks[1])
			return false
		}
		additive := len(toks) >= 3 && (toks[2] == "add" || toks[2] == "true" || toks[2] == "1")
		return app_execute_command(app, Cmd_Select_Node{node_idx = u32(nid), additive = additive})

	case "toggle_vector_branch":
		if len(toks) != 2 { return false }
		id, ok := strconv.parse_int(toks[1])
		return ok && id >= 0 && app_execute_command(app, Cmd_Toggle_Vector_Branch{item_id = u32(id)})

	case "preview_spacing":
		if len(toks) < 2 || len(toks) > 3 { return false }
		scale, valid := strconv.parse_f64(toks[1])
		center, ok := vector_space_selected_midpoint_mm(&app.vector_space)
		if !valid || scale < 0 || !ok { return false }
		axis := Vec_Axis_Lock.None
		if len(toks) == 3 {
			switch toks[2] {
			case "x": axis = .X
			case "y": axis = .Y
			case: return false
			}
		}
		vr := app_vector_rect_or_default(app)
		return app_execute_command(app, Cmd_Preview_Spacing{
			start_px = vector_mm_to_screen(&app.vector_space, vr, center + Vec2_f64{100, 0}),
			end_px   = vector_mm_to_screen(&app.vector_space, vr, center + Vec2_f64{100 * scale, 0}),
			axis     = axis,
		})

	case "cancel_spacing":
		return app_execute_command(app, Cmd_Cancel_Spacing{})

	case "toggle_outliner_section":
		if len(toks) < 2 {
			log_msg(.Error, "Line %d: toggle_outliner_section requires <3d|arrange>", line_num)
			return false
		}
		sec := Outliner_Section.Design_Space
		switch strings.to_lower(toks[1], context.temp_allocator) {
		case "3d", "design", "design_space":
			sec = .Design_Space
		case "arrange", "vector", "vector_space":
			sec = .Vector_Space
		case:
			log_msg(.Error, "Line %d: unknown outliner section '%s'", line_num, toks[1])
			return false
		}
		return app_execute_command(app, Cmd_Toggle_Outliner_Section{section = sec})

	case "overlay_line":
		if len(toks) != 5 { return false }
		v: [4]f64
		for &x,i in v {
			value,ok := strconv.parse_f64(toks[i+1])
			if !ok { return false }
			x = value
		}
		return app_execute_command(app,Cmd_Overlay_Line{a={v[0],v[1]},b={v[2],v[3]},layer=app.overlay_view.layer})
	case "overlay_layer":
		if len(toks) != 2 { return false }
		layer: Proj_Layer
		switch toks[1] {
		case "cut": layer = .Cut
		case "score": layer = .Score
		case "engrave": layer = .Engrave
		case: return false
		}
		return app_execute_command(app,Cmd_Overlay_Layer{layer})
	case "overlay_delete": return app_execute_command(app,Cmd_Overlay_Delete{})
	case "overlay_fit": return app_execute_command(app,Cmd_Overlay_View{fit=true})
	case "overlay_q": return app_execute_command(app,Cmd_Overlay_Tool{mode=.Prefix})
	case "overlay_w": return app.overlay_view.mode == .Prefix && app_execute_command(app,Cmd_Overlay_Tool{mode=.Line})
	case "overlay_escape": return app_execute_command(app,Cmd_Overlay_Tool{mode=.Off})
	case "overlay_click":
		if len(toks) < 3 { return false }
		x,xok := strconv.parse_f64(toks[1])
		y,yok := strconv.parse_f64(toks[2])
		if !xok || !yok { return false }
		return overlay_click(app,{x,y},len(toks)>3 && toks[3]=="ctrl",false)
	case "expect_art", "expect_fragments", "select_art":
		if len(toks) != 2 { return false }
		n,ok := strconv.parse_int(toks[1])
		if !ok || n < 0 { return false }
		if toks[0] == "expect_art" { return len(app.vector_space.art) == n }
		if toks[0] == "expect_fragments" { return len(app.vector_space.fragments) == n }
		return app_execute_command(app,Cmd_Select_Overlay{id=u32(n),line=true})
	case "begin_overlay_pick":
		return app_execute_command(app, Cmd_Send_Overlay{pick = true})
	case "expect_overlay_pos":
		if len(toks) != 4 { return false }
		id, valid := strconv.parse_int(toks[1])
		x, ok_x := strconv.parse_f64(toks[2])
		y, ok_y := strconv.parse_f64(toks[3])
		if !valid || !ok_x || !ok_y { return false }
		for it in app.vector_space.overlays {
			if int(it.id) == id { return math.abs(it.pos_mm.x-x) < 1e-6 && math.abs(it.pos_mm.y-y) < 1e-6 }
		}
		return false
	case "send_overlay":
		if len(toks) != 2 || (toks[1] != "3d" && toks[1] != "arrange") { return false }
		return app_execute_command(app, Cmd_Send_Overlay{arrange = toks[1] == "arrange"})
	case "overlay_face", "pick_overlay_face", "remove_overlay", "select_overlay", "relink_overlay", "expect_overlays", "expect_stale_overlays":
		if len(toks) != 2 { return false }
		n, ok := strconv.parse_int(toks[1])
		if !ok || n < 0 || n >= int(max(u32)) { return false }
		id := u32(n)
		switch toks[0] {
		case "overlay_face": return app_execute_command(app, Cmd_Send_Overlay{face = id, explicit = true})
		case "pick_overlay_face": return app_execute_command(app, Cmd_Overlay_Pick{face = id})
		case "remove_overlay": return app_execute_command(app, Cmd_Remove_Overlay{id = id})
		case "select_overlay": return app_execute_command(app, Cmd_Select_Overlay{id = id})
		case "relink_overlay": return app_execute_command(app, Cmd_Send_Overlay{relink = id})
		case "expect_overlays": return len(app.vector_space.overlays) == n
		case "expect_stale_overlays":
			count := 0
			for it in app.vector_space.overlays { if it.stale { count += 1 } }
			return count == n
		}
		return false
	case "cancel_overlay_pick":
		return app_execute_command(app, Cmd_Overlay_Pick{cancel = true})
	case "send_flat":
		skip := len(toks) >= 2 && (toks[1] == "skip_non_flat" || toks[1] == "force" || toks[1] == "true" || toks[1] == "1")
		return app_execute_command(app, Cmd_Send_Flat{skip_non_flat = skip})

	case "dismiss_flat_prompt":
		return app_execute_command(app, Cmd_Dismiss_Flat_Prompt{})

	case "flip_flat":
		fid := FLAT_ITEM_NONE
		if len(toks) >= 2 {
			parsed, ok := strconv.parse_int(toks[1])
			if !ok || parsed < 0 { return false }
			fid = u32(parsed)
		}
		return app_execute_command(app, Cmd_Flip_Flat_Side{item_id = fid})

	case "begin_flat_face_select":
		return app_execute_command(app, Cmd_Begin_Flat_Face_Select{})

	case "stop_flat_face_select":
		cancel := len(toks) >= 2 && (toks[1] == "cancel" || toks[1] == "true" || toks[1] == "1")
		return app_execute_command(app, Cmd_Stop_Flat_Face_Select{cancel = cancel})

	case "cancel_flat_face_select":
		return app_execute_command(app, Cmd_Stop_Flat_Face_Select{cancel = true})

	case "set_flat_face":
		if len(toks) < 3 {
			log_msg(.Error, "Line %d: set_flat_face requires <item_id> <face_id>", line_num)
			return false
		}
		iid, ok0 := strconv.parse_int(toks[1])
		fid, ok1 := strconv.parse_int(toks[2])
		if !ok0 || !ok1 || iid < 0 || fid < 0 { return false }
		return app_execute_command(app, Cmd_Set_Flat_Face{item_id = u32(iid), face_id = u32(fid)})

	case "remove_flat":
		if len(toks) < 2 {
			log_msg(.Error, "Line %d: remove_flat requires <flat_id>", line_num)
			return false
		}
		fid, ok := strconv.parse_int(toks[1])
		if !ok || fid < 0 {
			return false
		}
		return app_execute_command(app, Cmd_Remove_Flat{flat_id = u32(fid)})

	case "add_sheet":
		w := DEFAULT_SHEET_MM
		h := DEFAULT_SHEET_MM
		if len(toks) >= 3 {
			pw, ok1 := strconv.parse_f64(toks[1])
			ph, ok2 := strconv.parse_f64(toks[2])
			if !ok1 || !ok2 { return false }
			w, h = pw, ph
		}
		return app_execute_command(app, Cmd_Add_Sheet{size_mm = {w, h}})

	case "resize_sheet":
		if len(toks) < 4 { return false }
		iid, ok0 := strconv.parse_int(toks[1])
		w, ok1 := strconv.parse_f64(toks[2])
		h, ok2 := strconv.parse_f64(toks[3])
		if !ok0 || !ok1 || !ok2 || iid < 0 { return false }
		return app_execute_command(app, Cmd_Resize_Sheet{item_id = u32(iid), size_mm = {w, h}})

	case "set_sheet_rank":
		if len(toks) < 3 { return false }
		iid, ok0 := strconv.parse_int(toks[1])
		r, ok1 := strconv.parse_int(toks[2])
		if !ok0 || !ok1 || iid < 0 || r < 0 || r >= MAX_SHEET_COUNT { return false }
		return app_execute_command(app, Cmd_Set_Sheet_Rank{item_id = u32(iid), rank = u16(r)})

	case "add_label":
		if len(toks) < 2 { return false }
		pid, ok0 := strconv.parse_int(toks[1])
		if !ok0 || pid < 0 { return false }
		th := f64(8.0)
		if len(toks) >= 3 {
			if pth, ok1 := strconv.parse_f64(toks[2]); ok1 && pth > 0 { th = pth }
		}
		return app_execute_command(app, Cmd_Add_Label{parent_id = u32(pid), text_height_mm = th, anchor = .Free})

	case "duplicate_flats":
		return app_execute_command(app, Cmd_Duplicate_Selected_Flats{ephemeral = false})

	case "delete_flats":
		return app_execute_command(app, Cmd_Delete_Selected_Flats{})

	case "translate_flats":
		if len(toks) < 3 { return false }
		dx, ok1 := strconv.parse_f64(toks[1])
		dy, ok2 := strconv.parse_f64(toks[2])
		if !ok1 || !ok2 { return false }
		return app_execute_command(app, Cmd_Translate_Selected_Flats{delta_mm = {dx, dy}})

	case "rotate_flats":
		if len(toks) < 2 { return false }
		deg, ok1 := strconv.parse_f64(toks[1])
		if !ok1 { return false }
		return app_execute_command(app, Cmd_Rotate_Selected_Flats{delta_deg = deg})

	case "align_flats":
		if len(toks) < 2 { return false }
		m := Align_Mode.None
		switch strings.to_lower(toks[1], context.temp_allocator) {
		case "left":     m = .Left
		case "right":    m = .Right
		case "top":      m = .Top
		case "bottom":   m = .Bottom
		case "center_h": m = .Center_H
		case "center_v": m = .Center_V
		case:
			log_msg(.Error, "Line %d: unknown align_flats mode '%s'", line_num, toks[1])
			return false
		}
		return app_execute_command(app, Cmd_Align_Selected_Flats{mode = m})

	case "pattern_flats":
		if len(toks) < 4 { return false }
		c1, ok1 := strconv.parse_int(toks[1])
		sx1, ok2 := strconv.parse_f64(toks[2])
		sy1, ok3 := strconv.parse_f64(toks[3])
		if !ok1 || !ok2 || !ok3 { return false }
		c2 := 1
		sx2 := f64(0)
		sy2 := f64(0)
		if len(toks) >= 7 {
			p2, ok4 := strconv.parse_int(toks[4])
			px2, ok5 := strconv.parse_f64(toks[5])
			py2, ok6 := strconv.parse_f64(toks[6])
			if !ok4 || !ok5 || !ok6 { return false }
			c2, sx2, sy2 = p2, px2, py2
		}
		return app_execute_command(app, Cmd_Pattern_Selected_Flats{
			count_1   = c1,
			step_1_mm = {sx1, sy1},
			count_2   = c2,
			step_2_mm = {sx2, sy2},
		})

	case "set_flat_parent":
		if len(toks) < 3 { return false }
		iid, ok1 := strconv.parse_int(toks[1])
		pid, ok2 := strconv.parse_int(toks[2])
		if !ok1 || !ok2 || iid < 0 { return false }
		parent := (pid < 0) ? FLAT_ITEM_NONE : u32(pid)
		return app_execute_command(app, Cmd_Set_Flat_Parent{item_id = u32(iid), parent_id = parent})

	case "offset_face":
		if len(toks) < 3 {
			log_msg(.Error, "Line %d: offset_face requires <face_id> <delta_mm>", line_num)
			return false
		}
		fid, ok_f := strconv.parse_int(toks[1])
		delta, ok_d := strconv.parse_f64(toks[2])
		if !ok_f || !ok_d || fid < 0 {
			log_msg(.Error, "Line %d: invalid offset_face args", line_num)
			return false
		}
		return app_execute_command(app, Cmd_Offset_Thickness{face_id = u32(fid), delta_mm = delta})

	case "export_svg":
		if len(toks) < 3 {
			log_msg(.Error, "Line %d: export_svg requires <face_id> <out_path>", line_num)
			return false
		}
		fid, ok_f := strconv.parse_int(toks[1])
		if !ok_f || fid < 0 {
			log_msg(.Error, "Line %d: invalid face_id '%s'", line_num, toks[1])
			return false
		}
		return app_execute_command(app, Cmd_Export_SVG{face_id = u32(fid), out_path = toks[2]})

	case "export_dxf":
		if len(toks) < 3 {
			log_msg(.Error, "Line %d: export_dxf requires <face_id> <out_path>", line_num)
			return false
		}
		fid, ok_f := strconv.parse_int(toks[1])
		if !ok_f || fid < 0 {
			log_msg(.Error, "Line %d: invalid face_id '%s'", line_num, toks[1])
			return false
		}
		return app_execute_command(app, Cmd_Export_DXF{face_id = u32(fid), out_path = toks[2]})

	case "copy_sheet_svg", "copy_selection_svg":
		if !app_execute_command(app, Cmd_Copy_SVG{selection_only = verb == "copy_selection_svg"}) { return false }
		if len(toks) == 1 { return true }
		expected, err := os.read_entire_file(app_resolve_out_path(app, toks[1]), context.temp_allocator)
		return err == nil && string(expected) == app.headless_clipboard

	case "export_sheet_svg", "export_selection_svg":
		if len(toks) < 2 {
			log_msg(.Error, "Line %d: export_sheet_svg requires <out_path>", line_num)
			return false
		}
		return app_execute_command(app, Cmd_Export_SVG{face_id = max(u32), out_path = toks[1], selection_only = verb == "export_selection_svg"})

	case "export_sheet_dxf", "export_selection_dxf":
		if len(toks) < 2 {
			log_msg(.Error, "Line %d: export_sheet_dxf requires <out_path>", line_num)
			return false
		}
		return app_execute_command(app, Cmd_Export_DXF{face_id = max(u32), out_path = toks[1], selection_only = verb == "export_selection_dxf"})

	case "toggle_hide":
		return app_execute_command(app, Cmd_Toggle_Hide_Selected{})

	case "isolate_selection":
		return app_execute_command(app, Cmd_Isolate_Selection{})

	case "show_all":
		return app_execute_command(app, Cmd_Show_All{})

	case "isolate_laid":
		return app_execute_command(app, Cmd_Isolate_Laid{})

	case "isolate_unlaid":
		return app_execute_command(app, Cmd_Isolate_Unlaid{})

	case "collapse_all_nodes":
		return app_execute_command(app, Cmd_Collapse_All_Child_Nodes{node_idx = max(u32)})

	case "hier_select":
		expand := len(toks) < 2 || strings.to_lower(toks[1], context.temp_allocator) != "shrink"
		return app_execute_command(app, Cmd_Hierarchy_Select_Step{expand = expand})

	case "radius_select":
		if len(toks) < 2 { return false }
		rad, ok_r := strconv.parse_f64(toks[1])
		if !ok_r || rad <= 0 { return false }
		if !app.w_select.active {
			app_w_select_begin(app)
		}
		return app_execute_command(app, Cmd_Select_Radius{origin_mm = app.w_select.origin_mm, radius_mm = rad})

	case "set_diff_mode":
		if len(toks) < 2 {
			return false
		}
		m := Diff_Mode.Overlay
		switch strings.to_lower(toks[1], context.temp_allocator) {
		case "overlay":
			m = .Overlay
		case "new", "new_only":
			m = .New_Only
		case "old", "old_only":
			m = .Old_Only
		case "changes", "changes_only":
			m = .Changes_Only
		case:
			log_msg(.Error, "Line %d: unknown diff mode '%s'", line_num, toks[1])
			return false
		}
		return app_execute_command(app, Cmd_Set_Diff_Mode{mode = m})

	case "select_diff":
		if len(toks) < 2 { return false }
		idx, ok := strconv.parse_int(toks[1])
		if !ok || idx < 0 { return false }
		return app_execute_command(app, Cmd_Select_Diff_Change{index = idx})

	case "next_diff":
		unres := len(toks) >= 2 && (toks[1] == "unresolved" || toks[1] == "true" || toks[1] == "1")
		return app_execute_command(app, Cmd_Next_Diff_Change{unresolved_only = unres})

	case "prev_diff":
		unres := len(toks) >= 2 && (toks[1] == "unresolved" || toks[1] == "true" || toks[1] == "1")
		return app_execute_command(app, Cmd_Prev_Diff_Change{unresolved_only = unres})

	case "classify_selected":
		if len(toks) != 2 { return false }
		tol, ok := parse_length_mm(toks[1])
		return ok && app_execute_command(app, Cmd_Set_Hole{id = FLAT_ITEM_NONE, loop = -1, tolerance_mm = tol})
	case "classify_holes":
		if len(toks) != 3 { return false }
		id, ok := strconv.parse_int(toks[1])
		tol, valid := strconv.parse_f64(toks[2])
		return ok && valid && id > 0 && app_execute_command(app,Cmd_Set_Hole{id = u32(id),loop = -1,tolerance_mm = tol})
	case "set_hole":
		if len(toks) != 4 || (toks[3] != "slot" && toks[3] != "decorative") { return false }
		id, ok := strconv.parse_int(toks[1])
		loop, valid := strconv.parse_int(toks[2])
		return ok && valid && id > 0 && app_execute_command(app,Cmd_Set_Hole{id = u32(id), loop = loop, slot = toks[3] == "slot"})
	case "reject_branch", "reject_change":
		if len(toks) != 2 { return false }
		idx, ok := strconv.parse_int(toks[1])
		if !ok || idx < 0 { return false }
		return app_execute_command(app, Cmd_Reject_Changes{node = toks[0] == "reject_branch" ? idx : -1, change = idx})
	case "accept_branch", "keep_branch":
		if len(toks) != 2 { return false }
		idx, ok := strconv.parse_int(toks[1])
		return ok && app_execute_command(app, Cmd_Review_Branch{node = idx, keep = toks[0] == "keep_branch"})
	case "snap_move", "snap_rotate":
		rot := toks[0] == "snap_rotate"
		if len(toks) != (rot ? 7 : 5) { return false }
		v: [6]f64
		for token, i in toks[1:] {
			value, ok := strconv.parse_f64(token)
			if !ok { return false }
			v[i] = value
		}
		return app_execute_command(app, Cmd_Snap_Transform{origin = {v[0],v[1]}, target = {v[2],v[3]}, reference = {v[4],v[5]}, rotate = rot})
	case "resolve_accept":
		idx := -1
		if len(toks) >= 2 {
			if p, ok := strconv.parse_int(toks[1]); ok { idx = p }
		}
		return app_execute_command(app, Cmd_Resolve_Diff_Accept{change_idx = idx})

	case "resolve_keep_old":
		idx := -1
		if len(toks) >= 2 {
			if p, ok := strconv.parse_int(toks[1]); ok { idx = p }
		}
		return app_execute_command(app, Cmd_Resolve_Diff_Keep_Old{change_idx = idx})

	case "resolve_delete":
		idx := -1
		if len(toks) >= 2 {
			if p, ok := strconv.parse_int(toks[1]); ok { idx = p }
		}
		return app_execute_command(app, Cmd_Resolve_Diff_Delete_Vector{change_idx = idx})

	case "resolve_detach":
		idx := -1
		if len(toks) >= 2 {
			if p, ok := strconv.parse_int(toks[1]); ok { idx = p }
		}
		return app_execute_command(app, Cmd_Resolve_Diff_Keep_Detached{change_idx = idx})

	case "resolve_relink":
		if len(toks) < 3 { return false }
		idx, ok0 := strconv.parse_int(toks[1])
		tid, ok1 := strconv.parse_int(toks[2])
		if !ok0 || !ok1 || idx < 0 || tid < 0 { return false }
		snap := app_get_snapshot(app)
		t_comp := max(u32)
		t_body := max(u32)
		if snap != nil && len(snap.model.components) > 0 {
			t_comp = u32(tid)
		} else {
			t_body = u32(tid)
		}
		return app_execute_command(app, Cmd_Resolve_Diff_Relink{change_idx = idx, target_comp_idx = t_comp, target_body_id = t_body})

	case "resolve_send_flat":
		idx := -1
		if len(toks) >= 2 {
			if p, ok := strconv.parse_int(toks[1]); ok { idx = p }
		}
		return app_execute_command(app, Cmd_Resolve_Diff_Send_Flat{change_idx = idx})

	case "sync_flats":
		return app_execute_command(app, Cmd_Sync_Updated_Flats{})

	case "target_update":
		if len(toks) != 2 { return false }
		idx, ok := strconv.parse_int(toks[1])
		return ok && app_execute_command(app, Cmd_Target_Update{node_idx = idx})
	case "reject_update":
		return app_execute_command(app, Cmd_Reject_Update{})
	case "accept_diff":
		return app_execute_command(app, Cmd_Accept_Diff{})

	case "split_panel":
		if len(toks) < 3 {
			log_msg(.Error, "Line %d: split_panel requires <left|right|up|down> <view_kind>", line_num)
			return false
		}
		dir := Panel_Split_Dir.Right
		switch strings.to_lower(toks[1], context.temp_allocator) {
		case "left":
			dir = .Left
		case "right":
			dir = .Right
		case "up":
			dir = .Up
		case "down":
			dir = .Down
		case:
			return false
		}
		vk, ok_v := view_kind_from_name(toks[2])
		if !ok_v {
			return false
		}
		return app_execute_command(app, Cmd_Split_Panel{panel_id = PANEL_NULL, dir = dir, view_kind = vk})

	case "close_panel":
		return app_execute_command(app, Cmd_Close_Panel{panel_id = PANEL_NULL})

	case "open_view":
		if len(toks) < 2 {
			return false
		}
		vk, ok_v := view_kind_from_name(toks[1])
		if !ok_v {
			return false
		}
		return app_execute_command(app, Cmd_Open_View{panel_id = PANEL_NULL, view_kind = vk})

	case "toggle_zoom":
		return app_execute_command(app, Cmd_Toggle_Zoom_Panel{panel_id = PANEL_NULL})

	case "profile_start":
		return app_execute_command(app, Cmd_Profiler{.Start})
	case "profile_stop":
		return app_execute_command(app, Cmd_Profiler{.Stop})
	case "reset_layout":
		return app_execute_command(app, Cmd_Reset_Layout{})

	case "font_delta":
		if len(toks) != 2 { return false }
		delta, ok := strconv.parse_f32(toks[1])
		return ok && app_execute_command(app, Cmd_Set_Font_Size{delta_px = delta})

	case "vector_view", "overlay_view":
		if len(toks) != 4 { return false }
		x, x_ok := strconv.parse_f32(toks[1])
		y, y_ok := strconv.parse_f32(toks[2])
		wheel, wheel_ok := strconv.parse_f32(toks[3])
		if !x_ok || !y_ok || !wheel_ok { return false }
		if toks[0] == "overlay_view" { return app_execute_command(app,Cmd_Overlay_View{pan={x,y},wheel=wheel}) }
		return app_execute_command(app, Cmd_Pan_Zoom_Vector{dpan_px = {x, y}, wheel_delta = wheel})

	case "camera":
		if len(toks) < 4 {
			log_msg(.Error, "Line %d: camera requires <yaw_deg> <pitch_deg> <distance>", line_num)
			return false
		}
		yaw, ok1 := strconv.parse_f32(toks[1])
		pitch, ok2 := strconv.parse_f32(toks[2])
		dist, ok3 := strconv.parse_f32(toks[3])
		if !ok1 || !ok2 || !ok3 {
			log_msg(.Error, "Line %d: invalid camera args", line_num)
			return false
		}
		return app_execute_command(app, Cmd_Set_Camera{yaw_deg = yaw, pitch_deg = pitch, distance = dist})

	case "reset_camera":
		return app_execute_command(app, Cmd_Reset_Camera{})

	case "render_png":
		if len(toks) < 2 {
			log_msg(.Error, "Line %d: render_png requires <out_path> [w] [h]", line_num)
			return false
		}
		w := u32(1200)
		h := u32(720)
		if len(toks) >= 3 {
			if pw, ok := strconv.parse_int(toks[2]); ok && pw > 0 {
				w = u32(pw)
			}
		}
		if len(toks) >= 4 {
			if ph, ok := strconv.parse_int(toks[3]); ok && ph > 0 {
				h = u32(ph)
			}
		}
		return app_execute_command(app, Cmd_Render_PNG{out_path = toks[1], width = w, height = h, golden = len(toks) > 4 ? toks[4] : ""})

	case "undo":
		return app_execute_command(app, Cmd_Undo{})

	case "redo":
		return app_execute_command(app, Cmd_Redo{})

	case "save_project":
		path := len(toks) >= 2 ? toks[1] : ""
		return app_execute_command(app, Cmd_Save_Project{path = path})

	case "load_project":
		if len(toks) < 2 {
			log_msg(.Error, "Line %d: load_project requires <path.plyp>", line_num)
			return false
		}
		return app_execute_command(app, Cmd_Load_Project{path = toks[1]})

	case "create_version":
		lbl := len(toks) >= 2 ? strings.join(toks[1:], " ", context.temp_allocator) : "Checkpoint"
		return app_execute_command(app, Cmd_Create_Version{label = lbl, trigger = .Manual_Checkpoint})

	case "restore_version":
		if len(toks) < 2 {
			log_msg(.Error, "Line %d: restore_version requires <version_id>", line_num)
			return false
		}
		vid, ok := strconv.parse_int(toks[1])
		if !ok || vid <= 0 {
			log_msg(.Error, "Line %d: invalid version_id '%s'", line_num, toks[1])
			return false
		}
		return app_execute_command(app, Cmd_Restore_Version{version_id = u32(vid)})

	case "delete_version":
		if len(toks) < 2 {
			log_msg(.Error, "Line %d: delete_version requires <version_id>", line_num)
			return false
		}
		vid, ok := strconv.parse_int(toks[1])
		if !ok || vid <= 0 {
			log_msg(.Error, "Line %d: invalid version_id '%s'", line_num, toks[1])
			return false
		}
		return app_execute_command(app, Cmd_Delete_Version{version_id = u32(vid)})

	case:
		log_msg(.Error, "Line %d: unknown headless command '%s'", line_num, verb)
		return false
	}
}

run_headless_cli :: proc(script_path: string, dump_state_path: string, out_dir: string) -> int {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	context.allocator = mem.tracking_allocator(&track)

	exit_code := 0
	{
		script_bytes, rerr := os.read_entire_file(script_path, context.allocator)
		if rerr != nil {
			log_msg(.Error, "Failed to read script '%s': %v", script_path, rerr)
			exit_code = 1
		} else {
			defer delete(script_bytes)

			app: App_State
			if !app_init(&app, true, 0, nil, nil, out_dir, context.allocator) {
				log_msg(.Error, "Failed to initialize headless App_State")
				exit_code = 1
			} else {
				defer app_destroy(&app)

				lines := strings.split_lines(string(script_bytes), context.allocator)
				defer delete(lines)

				for line, idx in lines {
					if !headless_exec_line(&app, idx + 1, line) {
						log_msg(.Error, "Headless command failed at line %d: %s", idx + 1, strings.trim_space(line))
						exit_code = 1
						break
					}
					if !verify_invariants(&app) {
						log_msg(.Error, "Invariant check failed after line %d", idx + 1)
						exit_code = 1
						break
					}
					free_all(context.temp_allocator)
				}

				if exit_code == 0 {
					if !dump_state_json(&app, dump_state_path) {
						exit_code = 1
					}
					free_all(context.temp_allocator)
				}
			}
		}
	}

	free_all(context.temp_allocator)

	if len(track.allocation_map) > 0 {
		log_msg(.Error, "LEAK FAILURE: %d unfreed allocation(s) detected in headless run!", len(track.allocation_map))
		for _, entry in track.allocation_map {
			log_msg(.Error, "  Leaked %d bytes at %v", entry.size, entry.location)
		}
		exit_code = 2
	}
	if len(track.bad_free_array) > 0 {
		log_msg(.Error, "BAD FREE FAILURE: %d bad free(s) detected in headless run!", len(track.bad_free_array))
		for entry in track.bad_free_array {
			log_msg(.Error, "  Bad free at %v", entry.location)
		}
		exit_code = 3
	}

	mem.tracking_allocator_destroy(&track)
	if exit_code == 0 {
		log_msg(.Info, "Headless run passed with 0 leaks and all invariants verified.")
	}
	return exit_code
}
