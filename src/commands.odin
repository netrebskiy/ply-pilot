package main

import "core:fmt"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:reflect"
import "core:strings"
import "core:sys/windows"

// Nodes are stored in preorder. Include child definitions for assembly rows.
bom_members :: proc(model: ^BRP0_Model, row: u32) -> []bool {
	if row == 0 || int(row) > len(model.components) { return nil }
	members := make([]bool, len(model.components), context.temp_allocator)
	members[row-1] = true
	depth := max(u32)
	for node in model.nodes {
		if node.depth <= depth { depth = max(u32) }
		if node.component_idx == row-1 { depth = min(depth, node.depth) }
		if depth != max(u32) && int(node.component_idx) < len(members) { members[node.component_idx] = true }
	}
	return members
}

bom_component_id :: proc(vs: ^Vector_Space_State, it: ^Flat_Item, model: ^BRP0_Model) -> u32 {
	if it.kind != .Part || it.detached || it.diff_kind == .Removed { return max(u32) }
	id := it.source_comp_idx
	token := flat_item_token(vs, it)
	if int(id) < len(model.components) && brep_component_token(model, int(id)) == token { return id }
	if len(token) > 0 {
		if ci := brep_find_component_by_token(model, token); ci >= 0 { return u32(ci) }
	}
	return max(u32)
}

app_branch_changes :: proc(app: ^App_State, node: int) -> []bool {
	t := diff_tree(app)
	if node < 0 || node >= len(t.pending) || t.pending[node] == 0 { return nil }
	nodes := app_get_snapshot(app).model.nodes
	end := node + 1
	for end < len(nodes) && nodes[end].depth > nodes[node].depth { end += 1 }
	chosen := make([]bool, len(app.diff.changes), context.temp_allocator)
	for v in t.change[node:end] { if v > 0 { chosen[v-1] = true } }
	for p, i in t.removed_parent { if p >= node && p < end { chosen[i] = true } }
	return chosen
}

app_update_checkpoint :: proc(app: ^App_State) -> u32 {
	if app.prev_snapshot == nil || app.prev_blob_id == 0 { return 0 }
	for i := len(app.versions.ids) - 1; i >= 0; i -= 1 {
		if app.versions.triggers[i] == .Pre_Fusion_Update && app.versions.curr_blob_ids[i] == app.prev_blob_id {
			return app.versions.ids[i]
		}
	}
	return 0
}

// --- Command Execution ---

app_execute_command :: proc(app: ^App_State, cmd: Command) -> bool {
	if cmd_tid := reflect.union_variant_typeid(cmd); cmd_tid != nil {
		cmd_name_buf: [96]u8
		diag_set_last_command(fmt.bprintf(cmd_name_buf[:], "%v", cmd_tid))
	}
	if j := app.warp_job; j != nil && (j.pending || !j.preview) {
		#partial switch c in cmd {
		case Cmd_Warp: if c.action != .Publish { return false }
		case Cmd_Pan_Zoom_Vector,Cmd_Frame_Selection,Cmd_Resize_Split,Cmd_Focus_Panel,Cmd_Profiler,Cmd_Diag_Dump,Cmd_Commit_Transform:
		case:
			app_set_status(app,"Finishing Warp. Try again when the curves are ready.")
			return false
		}
	}
	// The merge worker borrows the current snapshot until it publishes its result.
	if app.async_load.reject_source != nil {
		app_set_status(app, "Restoring components")
		return false
	}
	if app.async_load.branch_base != nil || app.pending_update != nil {
		#partial switch _ in cmd {
		case Cmd_Undo, Cmd_Redo, Cmd_Reject_Changes, Cmd_Restore_Version, Cmd_Reject_Update, Cmd_New_Project, Cmd_Load_Project,
		     Cmd_Load_Sample, Cmd_Load_File, Cmd_Offset_Thickness, Cmd_Ingest_Buffer:
			app_set_status(app, "Finish the pending branch update first")
			return false
		}
	}
	// Save borrows immutable arrays. Detach on any potentially mutating command.
	if app.async_save.in_flight && !app.async_save.owns_pools {
		#partial switch _ in cmd {
		case Cmd_Set_Camera, Cmd_Orbit_Camera, Cmd_Pan_Camera, Cmd_Zoom_Camera, Cmd_Reset_Camera,
		     Cmd_Frame_Selection, Cmd_End_Eagle, Cmd_Pan_Zoom_Vector, Cmd_Scroll_Mode,
		     Cmd_Set_Font_Size, Cmd_Open_Palette, Cmd_Begin_KB_Insert, Cmd_Dismiss_Flat_Prompt,
		     Cmd_Toggle_Outliner_Section, Cmd_Toggle_Vector_Branch, Cmd_Collapse_All_Child_Nodes,
		     Cmd_Toggle_Hide_Selected, Cmd_Toggle_Markings, Cmd_Isolate_Selection, Cmd_Show_All,
		     Cmd_Isolate_Laid, Cmd_Isolate_Unlaid, Cmd_Resize_Split, Cmd_Resize_Part_List,
		     Cmd_Select_Tab, Cmd_Move_Tab, Cmd_Dock_Tab_Split, Cmd_Close_Tab, Cmd_Split_Panel,
		     Cmd_Close_Panel, Cmd_Focus_Panel, Cmd_Focus_Panel_Cycle, Cmd_Focus_Panel_Dir,
		     Cmd_Toggle_Zoom_Panel, Cmd_Open_View, Cmd_Toggle_Tab_Bar_Side, Cmd_Toggle_Pane_Search,
		     Cmd_Reset_Layout, Cmd_Switch_Studio, Cmd_Open_Font_Menu, Cmd_Slot_Mode,
		     Cmd_Begin_Flat_Face_Select, Cmd_Begin_Relink_Picker, Cmd_Cancel_Relink_Picker,
		     Cmd_Set_Diff_Mode, Cmd_Select_Diff_Change, Cmd_Next_Diff_Change, Cmd_Prev_Diff_Change,
		     Cmd_Preview_Spacing, Cmd_Cancel_Spacing, Cmd_Toggle_Spacing,
		     Cmd_Select_Face, Cmd_Select_Part, Cmd_Clear_Selection, Cmd_Select_All_Parts,
		     Cmd_Select_Component, Cmd_Select_Flat, Cmd_Select_Node, Cmd_Box_Select,
		     Cmd_Hierarchy_Select_Step, Cmd_Enter_Radius_Select, Cmd_Select_Radius,
		     Cmd_Profiler, Cmd_Diag_Dump, Cmd_Render_PNG, Cmd_Save_Project, Cmd_Save_BRP0,
		     Cmd_Export_SVG, Cmd_Export_DXF, Cmd_Copy_SVG, Cmd_Instr_PDF, Cmd_Instr_PNG:
		case:
			app.vector_space.proj_pool = proj_pool_clone(&app.vector_space.proj_pool, app.allocator)
			app.versions = version_store_clone(&app.versions, app.allocator)
			app.async_save.owns_pools = true
		}
	}
	if app.flat_job.snap != nil || app.export_job.in_flight || app.joint_job.model != nil {
		#partial switch c in cmd {
		case Cmd_Instr:
			if app.export_job.print.page_count == 0 && c.action != .Cancel_Edit && c.action != .Cancel && c.action != .Finish {
				app_set_status(app,"Waiting for the background operation")
				return false
			}
		case Cmd_Select_Part, Cmd_Select_Node, Cmd_Select_Component, Cmd_Select_All_Parts, Cmd_Clear_Selection, Cmd_Box_Select:
			// The print worker owns copies of its cameras, body flags and poses.
			if app.export_job.print.page_count == 0 || app.studio != .Instructions { return false }
		case Cmd_Orbit_Camera, Cmd_Pan_Camera, Cmd_Zoom_Camera, Cmd_Pan_Zoom_Vector,
		     Cmd_Reset_Camera, Cmd_Frame_Selection, Cmd_End_Eagle, Cmd_Set_Camera, Cmd_Set_Font_Size, Cmd_Toggle_Markings,
		     Cmd_Resize_Split, Cmd_Toggle_Zoom_Panel, Cmd_Select_Tab, Cmd_Focus_Panel,
		     Cmd_Toggle_Outliner_Section, Cmd_Toggle_Vector_Branch, Cmd_Toggle_Pane_Search, Cmd_Open_Palette, Cmd_Profiler, Cmd_Diag_Dump, Cmd_Commit_Transform:
		case:
			app_set_status(app, "Background operation in progress")
			return false
		}
	}
	if app.slot_mode {
		#partial switch _ in cmd {
		case Cmd_Slot_Mode, Cmd_Edit_Slots, Cmd_Remove_Slot, Cmd_Resize_Part_List, Cmd_Pan_Zoom_Vector,
		     Cmd_Focus_Panel, Cmd_Render_PNG, Cmd_Save_Project, Cmd_Undo, Cmd_Redo, Cmd_Resize_Split, Cmd_Profiler, Cmd_Diag_Dump:
		case Cmd_Select_Part, Cmd_Select_Flat, Cmd_Select_Face, Cmd_Select_Node, Cmd_Select_Component,
		     Cmd_Select_All_Parts, Cmd_Clear_Selection, Cmd_Box_Select, Cmd_Select_Radius, Cmd_Hierarchy_Select_Step:
			return false
		case:
			slot_set_mode(app,false)
		}
	}
	app.command_count += 1
	app.vector_space.pose_range = {}
	if _, is_commit_tx := cmd.(Cmd_Commit_Transform); !is_commit_tx {
		clear(&app.pending_undo_deltas)
	}
	// Undo can restore a snapshot from before the receiver was selected.
	// Keep the editing scope while the same assembly and flat items exist.
	frozen: []bool
	bodies: []bool
	face,selected := app.selected_face,app.vector_space.selected_item
	snapshot := app_get_snapshot(app)
	if app.slot_mode {
		#partial switch _ in cmd {
		case Cmd_Undo, Cmd_Redo:
			frozen = make([]bool,len(app.vector_space.items),context.temp_allocator)
			for it,i in app.vector_space.items { frozen[i] = it.selected }
			bodies = make([]bool,len(app.selected_parts),context.temp_allocator)
			copy(bodies,app.selected_parts[:])
		}
	}
	if app.studio == .Instructions && app_get_snapshot(app) != nil {
		#partial switch c in cmd {
		case Cmd_Pan_Camera:
			return app_execute_command(app,Cmd_Instr{action=.Pan,delta={c.dx_px/max(c.vp_h,1),c.dy_px/max(c.vp_h,1),0}})
		case Cmd_Orbit_Camera:
			return app_execute_command(app,Cmd_Instr{action=c.turntable ? .Turntable : .Orbit,delta={c.dyaw,c.dpitch,c.droll}})
		case Cmd_Zoom_Camera:
			return app_execute_command(app,Cmd_Instr{action=.Zoom,delta={c.wheel_delta,0,0}})
		}
	}
	old_tool,old_owner := app.draw.tool,app.vector_space.warp.owner
	ok := app_execute_command_inner(app, cmd)
	if ok && app.draw.parts_only {
		#partial switch _ in cmd {
		case Cmd_Undo, Cmd_Redo, Cmd_Hierarchy_Select_Step, Cmd_Select_Radius:
			draw_clear_artwork_selection(&app.vector_space)
		}
	}
	if ok && app.vector_space.effect_id != 0 {
		#partial switch _ in cmd {
		case Cmd_Flip_Flat_Side, Cmd_Set_Flat_Face, Cmd_Remove_Slot, Cmd_Edit_Slots, Cmd_Resolve_Diff_Accept,
		     Cmd_Sync_Updated_Flats, Cmd_Accept_Diff, Cmd_Review_Branch, Cmd_Resolve_Diff_Send_Flat, Cmd_Resolve_Diff_Relink,
		     Cmd_Duplicate_Selected_Flats, Cmd_Pattern_Selected_Flats, Cmd_Remove_Flat,
		     Cmd_Delete_Selected_Flats, Cmd_Resolve_Diff_Delete_Vector:
			_ = effect_refresh(app)
		}
	}
	if ok && app.tab_mode {
		#partial switch _ in cmd {
		case Cmd_Edit_Slots, Cmd_Remove_Slot: slot_set_mode(app,true,true,app.notch_mode)
		}
	}
	if ok && frozen != nil {
		keep := !app.async_load.in_flight && snapshot == app_get_snapshot(app) && len(frozen) == len(app.vector_space.items)
		for t in app.slot_targets {
			if !keep || app.vector_space.items[t.item].id != t.ref.flat_id { keep = false; break }
		}
		if keep {
			for &it,i in app.vector_space.items { it.selected = frozen[i] }
			copy(app.selected_parts[:],bodies)
			app.selected_face,app.vector_space.selected_item = face,selected
		}
		slot_set_mode(app,keep,app.tab_mode,app.notch_mode)
	}
	pose: [2]int
	tracked_selection := false
	presentation := false
	if ok {
		#partial switch event in cmd {
		case Cmd_Undo: app.profiler.sample.event = "Undo"
		case Cmd_Redo: app.profiler.sample.event = "Redo"
		case Cmd_Draw:
			#partial switch event.action {
			case .Tool: app.profiler.sample.event = "Tool"
			case .Mode: app.profiler.sample.event = "Filter"
			case .Point: app.profiler.sample.event = "Pick"
			case .Transform: app.profiler.sample.event = "Commit"
			}
		}
		#partial switch c in cmd {
		case Cmd_Undo, Cmd_Redo:
			pose = app.vector_space.pose_range
		case Cmd_Set_Flat_Transform:
			vs := &app.vector_space
			if ci := vector_space_find_curve_by_id(vs, c.item_id); ci >= 0 {
				slot := len(vs.items) + ci
				pose = {slot, slot + 1}
			}
		case Cmd_Select_Flat, Cmd_Clear_Selection:
			tracked_selection = true
		case Cmd_Translate_Selected_Flats, Cmd_Rotate_Selected_Flats, Cmd_Snap_Transform, Cmd_Align_Selected_Flats, Cmd_Commit_Transform:
			pose = app.vector_space.pose_range
		case Cmd_Draw:
			presentation = !app.draw.changed && old_owner == 0 && app.vector_space.warp.owner == 0 &&
			               (c.action == .Mode && old_tool == .Nodes ||
			                c.action == .Tool && (old_tool == .Off || old_tool == .Nodes) && (c.tool == .Nodes || c.tool == .Off))
			tracked_selection = presentation || !app.draw.changed && (c.action in bit_set[Draw_Action]{.Auto_Select,.Select,.Frame_Source,.Connected,.All,.Box} ||
			                    c.action == .Point && app.draw.tool == .Nodes)
			if c.action == .Transform {
				pose = app.vector_space.pose_range
			}
		}
	}
	if app.tab_slots.valid {
		snap := app_get_snapshot(app)
		if snap == nil || snap.generation != app.tab_slots.generation { joint_clear(&app.tab_slots) }
	}
	_,opening_project := cmd.(Cmd_Load_Project)
	if ok && !(opening_project && app.async_load.in_flight) {
		#partial switch _ in cmd {
		case Cmd_Pan_Zoom_Vector, Cmd_Profiler, Cmd_Diag_Dump, Cmd_Orbit_Camera, Cmd_Pan_Camera, Cmd_Zoom_Camera,
		     Cmd_Reset_Camera, Cmd_End_Eagle, Cmd_Set_Camera, Cmd_Focus_Panel, Cmd_Focus_Panel_Cycle, Cmd_Focus_Panel_Dir,
		     Cmd_Resize_Split, Cmd_Resize_Part_List, Cmd_Open_Palette, Cmd_Select_Tab, Cmd_Toggle_Zoom_Panel, Cmd_Toggle_Markings:
			// No edit to the vector layer. Its cache key covers viewport changes.
		case:
			// Restore determines whether the new history cursor is exact.
			if pose.y == 0 && !tracked_selection {
				#partial switch _ in cmd {
				case Cmd_Undo, Cmd_Redo:
				case: app.undo_synced = false
				}
			}
			app.renderer.vectors_valid = false
			app.vector_cache.inspector.valid = false
			clear(&app.vector_cache.edit_paths)
			app.vector_cache.links_valid = false
		}
	}
	if ok && !app.restoring_undo && app_command_should_record_undo(app, cmd) {
		is_initial := len(app.undo_stack) == 0 && (app_is_model_load_command(cmd) || len(app.vector_space.items) == 0)
		draw,is_draw := cmd.(Cmd_Draw)
		app_push_undo_snapshot(app,is_initial,pose=pose,node_edit=is_draw && draw.action == .Transform && app.draw.tool == .Nodes)
	}
	if app.flat_face_select_active && (app.flat_face_from_design ? app_selected_part_count(app) == 0 : !app_has_selected_flat_part(app)) {
		_, is_del := cmd.(Cmd_Delete_Selected_Flats)
		_, is_rem := cmd.(Cmd_Remove_Flat)
		if is_del || is_rem {
			app.flat_face_select_active = false
			app.flat_face_select_dirty = false
			app.hovered_face = max(u32)
			app_set_status(app, "Cancelled flat face selection")
		} else {
			_ = app_execute_command_inner(app, Cmd_Stop_Flat_Face_Select{cancel = true})
		}
	}
	return ok
}

app_execute_command_inner :: proc(app: ^App_State, cmd: Command) -> bool {
	switch c in cmd {
	case Cmd_Instr: return instr_apply(app,c)
	case Cmd_Instr_PDF: return instr_export(app,c)
	case Cmd_Instr_PNG:
		if c.page == 0 { return false }
		return instr_export(app,{path=c.path,dpi=c.dpi,pages=fmt.tprintf("%d",c.page),strict=c.strict},true)
	case Cmd_Load_Sample:
		if !app.headless {
			return app_dispatch_async_load(app, .Sample, c.name)
		}
		raw := app_build_sample_bytes(c.name, context.temp_allocator)
		app.next_gen += 1
		snap, err := snapshot_create_from_bytes(raw, app.next_gen, c.name, &app.pool, app.allocator)
		if err != .None {
			app_set_status(app, "Sample build failed: %v", err)
			return false
		}
		is_update := app_is_same_design_update(app_get_snapshot(app), snap)
		app_publish_snapshot(app, snap, is_update, is_update)
		if !is_update { camera_fit_bbox(&app.camera, snap.fit_bounds, app.ui.design_rect) }
		app_clear_part_selection(app)
		app.hovered_face = max(u32)
		app.hovered_body = max(u32)
		if app.diff.active {
			app_set_status(app, "Updated '%s' (+%d ~%d -%d)", c.name, app.diff.added_count, app.diff.modified_count, app.diff.removed_count)
		} else {
			app_set_status(app, "Loaded '%s' (%d parts)", c.name, len(snap.model.bodies))
		}
		return true

	case Cmd_Load_File:
		if !app.headless {
			return app_dispatch_async_load(app, .File, c.path)
		}
		raw, rerr := os.read_entire_file(c.path, context.temp_allocator)
		if rerr != nil {
			app_set_status(app, "Failed to read '%s': %v", c.path, rerr)
			return false
		}
		app.next_gen += 1
		snap, err := snapshot_create_from_bytes(raw, app.next_gen, c.path, &app.pool, app.allocator)
		if err != .None {
			app_set_status(app, "Invalid BRP0 '%s': %v", c.path, err)
			return false
		}
		is_update := app_is_same_design_update(app_get_snapshot(app), snap)
		app_set_last_file(app, c.path)
		app_publish_snapshot(app, snap, is_update, is_update)
		if !is_update { camera_fit_bbox(&app.camera, snap.fit_bounds, app.ui.design_rect) }
		app_clear_part_selection(app)
		app.hovered_face = max(u32)
		app.hovered_body = max(u32)
		app_set_status(app, "Loaded '%s' (%d parts)", c.path, len(snap.model.bodies))
		return true

	case Cmd_Ingest_Buffer:
		snap, err := snapshot_alloc_raw_only(c.data, app.next_gen + 1, c.source_label, app.allocator)
		if err != .None {
			app_set_status(app, "Ingest failed: %v", err)
			return false
		}
		return app_ingest_snapshot(app, snap, fusion_update_target(app_get_snapshot(app), snap))

	case Cmd_Target_Update:
		incoming := app.pending_update
		if incoming == nil || app_is_loading(app) || c.node_idx < FUSION_CHOOSE_TARGET || c.node_idx >= len(app_get_snapshot(app).model.nodes) { return false }
		app.pending_update = nil
		if c.node_idx == FUSION_CHOOSE_TARGET {
			snapshot_destroy(incoming, app.allocator)
			app_set_status(app, "Cancelled incoming update")
			return true
		}
		return app_ingest_snapshot(app, incoming, c.node_idx)

	case Cmd_Save_BRP0:
		snap := app_get_snapshot(app)
		if snap == nil { return false }
		full_path := app_resolve_out_path(app, c.path)
		if dir := filepath.dir(full_path); len(dir) > 0 && dir != "." { _ = os.make_directory_all(dir) }
		if werr := os.write_entire_file(full_path, snap.model.raw); werr != nil { return false }
		app_set_last_export(app, full_path)
		app_set_status(app, "Saved BRP0 -> %s", full_path)
		return true

	case Cmd_Select_Face:
		snap := app_get_snapshot(app)
		if c.face_id == max(u32) {
			app_clear_part_selection(app)
			return true
		}
		if snap == nil || int(c.face_id) >= len(snap.model.faces) { return false }
		f := snap.model.faces[c.face_id]
		app_clear_part_selection(app)
		app.selected_face = c.face_id
		if int(f.body_id) < len(app.selected_parts) {
			app.selected_parts[f.body_id] = true
		}
		app_set_status(app, "Selected Face #%d", c.face_id)
		return true

	case Cmd_Select_Part:
		snap := app_get_snapshot(app)
		if snap == nil || int(c.body_id) >= len(snap.model.bodies) || int(c.body_id) >= len(app.selected_parts) {
			return false
		}
		if app.studio != .Instructions && app_is_body_hidden_in_design(app, c.body_id) {
			return true
		}
		app.last_part_in_design = true
		// Single selection by default; Ctrl-held persistent toggle when additive=true
		if !c.additive {
			app_clear_part_selection(app)
			app.selected_parts[c.body_id] = true
		} else {
			app.selected_parts[c.body_id] = !app.selected_parts[c.body_id]
		}
		if app.selected_parts[c.body_id] {
			if fid, ok_f := brep_best_planar_face_for_body(&snap.model, c.body_id); ok_f {
				app.selected_face = fid
			}
		} else if app.selected_face != max(u32) && int(app.selected_face) < len(snap.model.faces) && snap.model.faces[app.selected_face].body_id == c.body_id {
			app.selected_face = max(u32)
		}
		app_set_status(app, "Selected %d part(s)", app_selected_part_count(app))
		return true

	case Cmd_Slot_Mode:
		app.fx.picking = false
		slot_set_mode(app,c.active,c.tabs,c.notches)
		return app.slot_mode == c.active
	case Cmd_Edit_Slots:
		return slot_edit(app,c)
	case Cmd_Effect:
		return effect_execute(app,c)
	case Cmd_Remove_Slot:
		vs := &app.vector_space
		idx := vector_space_find_by_id(vs,c.flat_id)
		if idx < 0 || vs.items[idx].kind != .Part { return false }
		it := &vs.items[idx]
		pp := &vs.proj_pool
		base := effect_source(vs,it.proj_id)
		slot := proj_pool_slot(pp,base)
		if c.loop_index & EDGE_REF != 0 { return tab_remove(vs,it,slot,base,c.loop_index) }
		if slot < 0 || c.loop_index >= pp.loop_count[slot] { return false }
		src := pp.loops[pp.loop_start[slot]:][:pp.loop_count[slot]]
		if src[c.loop_index].is_slot & 1 == 0 { return false }
		loops := make([]Packed_Proj_Loop,len(src),context.temp_allocator)
		copy(loops,src)
		loops[c.loop_index].is_slot = SLOT_OVERRIDE | (slot_auto(src[c.loop_index].is_slot) << 2)
		id := proj_pool_relayer(pp,slot,base,loops)
		if id == base { return false }
		component_set_projection(vs,it,id)
		vs.revision += 1
		app_set_status(app,"Slot marked as a hole")
		return true
	case Cmd_Resize_Part_List:
		if app.list_heights_em == nil { app.list_heights_em = make(map[u64]f32,app.allocator) }
		app.list_heights_em[c.field_id] = clamp_f32(c.height_em, 2, 40)
		return true
	case Cmd_Detect_Tab_Slots:
		return joint_detect(app, c.clearance_mm)
	case Cmd_Clear_Selection:
		app_clear_part_selection(app)
		if app.vector_space.warp.owner != 0 { return draw_execute(app,{action=.Select,index=-1}) }
		if app.draw.tool == .Nodes { _ = draw_execute(app,{action=.Select,index=-1}) }
		vector_space_clear_selection(&app.vector_space)
		app.inspector_edit.field = .None
		app_set_status(app, "Selection cleared")
		return true

	case Cmd_Select_All_Parts:
		snap := app_get_snapshot(app)
		if snap == nil { return false }
		app_clear_part_selection(app)
		limit := len(snap.model.bodies)
		for bi in 0 ..< limit {
			if !app_is_body_hidden_in_design(app, u32(bi)) {
				app.selected_parts[bi] = true
			}
		}
		app.selected_face = max(u32)
		app_set_status(app, "Selected %d part(s)", app_selected_part_count(app))
		return true

	case Cmd_Warp:
		return warp_execute(app,c)
	case Cmd_Draw:
		return draw_execute(app,c)
	case Cmd_Send_Flat:
		return app_send_flat(app, c)

	case Cmd_Dismiss_Flat_Prompt:
		app.flat_prompt = Flat_Prompt_State{}
		app_set_status(app, "Send Flat cancelled")
		return true

	case Cmd_Select_Node:
		snap := app_get_snapshot(app)
		if snap == nil || int(c.node_idx) >= len(snap.model.nodes) { return false }
		model := &snap.model
		target_bodies := make([dynamic]u32, 0, 16, context.temp_allocator)
		app_collect_node_subtree_bodies(app, model, c.node_idx, true, &target_bodies)
		if len(target_bodies) == 0 {
			app_collect_node_subtree_bodies(app, model, c.node_idx, false, &target_bodies)
		}
		if !c.additive {
			app_clear_part_selection(app)
			for bid in target_bodies { app.selected_parts[bid] = true }
		} else if len(target_bodies) > 0 {
			all_sel := true
			for bid in target_bodies {
				if !app.selected_parts[bid] { all_sel = false; break }
			}
			new_val := !all_sel
			for bid in target_bodies { app.selected_parts[bid] = new_val }
		}
		app_update_selected_face_from_parts(app)
		app_set_status(app, "Selected %d part(s)", app_selected_part_count(app))
		return true

	case Cmd_Toggle_Vector_Branch:
		if c.item_id != 0 && vector_space_find_by_id(&app.vector_space, c.item_id) < 0 { return false }
		app_vec_outliner_toggle_collapsed(app, c.item_id)
		return true

	case Cmd_Preview_Spacing:
		if app.vec_transform_active { return false }
		app_begin_vector_transform(app, c.start_px, false, .Spacing)
		if !app.vec_transform_active { return false }
		app.vec_axis_lock = c.axis
		if c.end_px != c.start_px { app_update_vector_transform(app, c.end_px, false, false) }
		return true

	case Cmd_Toggle_Spacing:
		if !app.vec_transform_active || app.vec_transform_mode != .Spacing || app.scaling_text || app.draw.tool == .Nodes || path_scale_active(&app.vector_space) { return false }
		if c.group { app.spacing_group = !app.spacing_group } else { app.spacing_equal = !app.spacing_equal }
		app_prepare_spacing(app)
		return true

	case Cmd_Cancel_Spacing:
		if !app.vec_transform_active || app.vec_transform_mode != .Spacing { return false }
		app_cancel_vector_transform(app)
		return true

	case Cmd_Toggle_Outliner_Section:
		switch c.section {
		case .Design_Space:
			app.outliner_design_collapsed = !app.outliner_design_collapsed
		case .Vector_Space:
			app.outliner_vector_collapsed = !app.outliner_vector_collapsed
		}
		return true

	case Cmd_Collapse_All_Child_Nodes:
		app_collapse_all_outliner_nodes(app, c.node_idx)
		app_set_status(app, "Collapsed all child nodes")
		return true

	case Cmd_Toggle_Markings:
		app.hide_markings = !app.hide_markings
		app_set_status(app, app.hide_markings ? "3D scores and engravings hidden" : "3D scores and engravings visible")
		return true

	case Cmd_Toggle_Hide_Selected:
		snap := app_get_snapshot(app)
		if snap == nil { return false }
		limit := len(snap.model.bodies)
		sel_cnt := app_selected_part_count(app)
		if sel_cnt > 0 {
			any_visible := false
			for bi in 0 ..< limit {
				if app.selected_parts[bi] && !app.hidden_parts[bi] {
					any_visible = true
					break
				}
			}
			changed := 0
			if any_visible {
				for bi in 0 ..< limit {
					if app.selected_parts[bi] {
						app.hidden_parts[bi] = true
						app.selected_parts[bi] = false
						changed += 1
					}
				}
				app_update_selected_face_from_parts(app)
				app_set_status(app, "Hid %d part(s)", changed)
			} else {
				for bi in 0 ..< limit {
					if app.selected_parts[bi] {
						app.hidden_parts[bi] = false
						changed += 1
					}
				}
				app_update_selected_face_from_parts(app)
				app_set_status(app, "Showed %d part(s)", changed)
			}
			return true
		}
		for bi in 0 ..< limit {
			if !brep_body_is_flat_only(&snap.model, u32(bi)) && app.hidden_parts[bi] {
				app.hidden_parts[bi] = false
			}
		}
		app_set_status(app, "Showed all parts")
		return true

	case Cmd_Isolate_Selection:
		snap := app_get_snapshot(app)
		if snap == nil { return false }
		sel_cnt := app_selected_part_count(app)
		if sel_cnt == 0 {
			app_set_status(app, "Select part(s) to isolate")
			return false
		}
		limit := len(snap.model.bodies)
		for bi in 0 ..< limit {
			app.hidden_parts[bi] = !app.selected_parts[bi]
		}
		app_update_selected_face_from_parts(app)
		app_set_status(app, "Isolated %d selected part(s)", sel_cnt)
		return true

	case Cmd_Show_All:
		for i in 0 ..< len(app.selected_parts) {
			app.hidden_parts[i] = false
		}
		app_set_status(app, "Showing all parts")
		return true

	case Cmd_Isolate_Laid:
		snap := app_get_snapshot(app)
		if snap == nil { return false }
		limit := len(snap.model.bodies)
		laid_cnt := 0
		for bi in 0 ..< limit {
			laid := !brep_body_is_flat_only(&snap.model, u32(bi)) && app_is_body_laid(app, u32(bi))
			app.hidden_parts[bi] = !laid
			if !laid { app.selected_parts[bi] = false } else { laid_cnt += 1 }
		}
		app_update_selected_face_from_parts(app)
		app_set_status(app, "Showing %d laid (flat) part(s)", laid_cnt)
		return true

	case Cmd_Isolate_Unlaid:
		snap := app_get_snapshot(app)
		if snap == nil { return false }
		limit := len(snap.model.bodies)
		unlaid_cnt := 0
		for bi in 0 ..< limit {
			if brep_body_is_flat_only(&snap.model, u32(bi)) { continue }
			laid := app_is_body_laid(app, u32(bi))
			app.hidden_parts[bi] = laid
			if laid { app.selected_parts[bi] = false } else { unlaid_cnt += 1 }
		}
		app_update_selected_face_from_parts(app)
		app_set_status(app, "Isolated %d unlaid part(s)", unlaid_cnt)
		return true

	case Cmd_Hierarchy_Select_Step:
		return app_hierarchy_select_step(app, c)

	case Cmd_Enter_Radius_Select:
		if c.in_vector || (app.w_select.active && app.w_select.in_vector) {
			if !app.w_select.active || !app.w_select.in_vector {
				app_w_select_begin_vector(app)
			}
			if vector_space_selected_count(&app.vector_space) == 0 {
				app_set_status(app, "Select flat item(s) first for radius selection")
				return false
			}
			app.w_select.radius_mode = true
			cnt := app_apply_vector_radius_selection(app, app.w_select.vec_origin_mm, app.w_select.radius_mm)
			app_frame_linked_parts(app)
			app_set_status(app, "Radius select (%.1f mm): %d flat item(s)", app.w_select.radius_mm, cnt)
			return true
		}
		snap := app_get_snapshot(app)
		if snap == nil { return false }
		if !app.w_select.active {
			app_w_select_begin(app)
		}
		has_base := false
		for b in app.w_select.base_selected {
			if b { has_base = true; break }
		}
		if !has_base {
			app_set_status(app, "Select part(s) first for radius selection")
			return false
		}
		app.w_select.radius_mode = true
		cnt := app_apply_radius_selection(app, app.w_select.origin_mm, app.w_select.radius_mm)
		app_set_status(app, "Radius select (%.1f mm): %d part(s)", app.w_select.radius_mm, cnt)
		return true

	case Cmd_Select_Radius:
		if c.in_vector || (app.w_select.active && app.w_select.in_vector) {
			r := max(f64(1.0), c.radius_mm)
			app.w_select.vec_origin_mm = c.origin_2d_mm
			app.w_select.radius_mm = r
			cnt := app_apply_vector_radius_selection(app, c.origin_2d_mm, r)
			app_frame_linked_parts(app)
			app_set_status(app, "Radius select (%.1f mm): %d flat item(s)", r, cnt)
			return true
		}
		snap := app_get_snapshot(app)
		if snap == nil { return false }
		r := max(f64(1.0), c.radius_mm)
		app.w_select.origin_mm = c.origin_mm
		app.w_select.radius_mm = r
		cnt := app_apply_radius_selection(app, c.origin_mm, r)
		app_set_status(app, "Radius select (%.1f mm): %d part(s)", r, cnt)
		return true

	case Cmd_Flip_Flat_Side:
		snap := app_get_snapshot(app)
		if snap == nil { return false }
		model := &snap.model
		target_id := c.item_id
		if target_id == FLAT_ITEM_NONE {
			target_id = app.vector_space.selected_item
		}
		if target_id == FLAT_ITEM_NONE {
			for &it in app.vector_space.items {
				if it.kind == .Part && it.selected { target_id = it.id; break }
			}
		}
		idx := vector_space_find_by_id(&app.vector_space, target_id)
		if idx < 0 || app.vector_space.items[idx].kind != .Part { return false }
		src := app.vector_space.items[idx]
		src_tok := flat_item_token(&app.vector_space, &src)
		src_name := flat_item_name(&app.vector_space, &src)
		comp_idx := -1
		if len(src_tok) > 0 {
			comp_idx = brep_find_component_by_token(model, src_tok)
		}
		if comp_idx < 0 && src.source_comp_idx != max(u32) && int(src.source_comp_idx) < len(model.components) {
			comp_idx = int(src.source_comp_idx)
		}
		if comp_idx < 0 || comp_idx >= len(snap.comp_analysis) || !snap.comp_analysis[comp_idx].lay_flattable {
			return false
		}
		new_flipped := !src.flipped_side
		side := 2*comp_idx+int(new_flipped)
		if side >= len(snap.score_surfaces) { return false }
		new_proj := snap.score_surfaces[side].projection
		if len(new_proj.loops) == 0 { return false }
		new_proj_id := proj_pool_intern(&app.vector_space.proj_pool, new_proj,snap)
		grp := src.part_group_id
		for &it in app.vector_space.items {
			if it.kind != .Part || it.part_group_id != grp { continue }
			it.proj_id = new_proj_id
			it.source_face_id = new_proj.face_id
			it.flipped_side = new_flipped
			it.arrival_t = 1.0
		}
		vector_space_recompute_ids(&app.vector_space)
		app_set_status(app, "Flipped '%s' to %s", src_name, new_flipped ? "Flipped Back" : "Front")
		return true

	case Cmd_Begin_Flat_Face_Select:
		snap := app_get_snapshot(app)
		has_flat := app_has_selected_flat_part(app)
		from_design := app_selected_part_count(app) > 0 && (app.last_part_in_design || !has_flat)
		if snap == nil || (!has_flat && !from_design) {
			app_set_status(app, "Select a part in 3D or Arrange first")
			return false
		}
		app.flat_face_from_design = from_design
		app.flat_face_select_active = true
		app.flat_face_select_dirty = false
		app.flat_face_select_undo_cursor = app.undo_cursor
		app.hovered_face = max(u32)

		primary: ^Flat_Item = nil
		if app.vector_space.selected_item != FLAT_ITEM_NONE {
			if si := vector_space_find_by_id(&app.vector_space, app.vector_space.selected_item); si >= 0 {
				it := &app.vector_space.items[si]
				if it.kind == .Part && it.selected {
					primary = it
				}
			}
		}
		if primary == nil {
			for &it in app.vector_space.items {
				if it.kind == .Part && it.selected {
					primary = &it
					break
				}
			}
		}
		if !from_design && primary != nil && primary.source_face_id != max(u32) && int(primary.source_face_id) < len(snap.model.faces) {
			app.selected_face = primary.source_face_id
		}

		sel_bodies := make([]bool, len(snap.model.bodies), context.temp_allocator)
		app_fill_selected_flat_targets(app, &snap.model, sel_bodies)
		// A sheet's stored source face belongs to its hidden flat solid.
		// Highlight the corresponding visible skin when entering the picker.
		for selected,bi in sel_bodies {
			if !selected { continue }
			body := snap.model.bodies[bi]
			if body.flags & BRP0_BODY_FLAG_SHEET_METAL == 0 { continue }
			marking_back := false
			for &it in app.vector_space.items {
				if it.kind == .Part && !it.detached && it.source_comp_idx == body.component_idx {
					marking_back = it.flipped_side
					break
				}
			}
			best: f64
			app.selected_face = max(u32)
			for fid in body.face_start..<body.face_start+body.face_count {
				f := snap.model.faces[fid]
				if f.area <= best { continue }
				if picked_back,valid := flat_pick_side(snap,fid); valid && picked_back != marking_back {
					app.selected_face,best = fid,f.area
				}
			}
			break
		}
		if b, ok := snapshot_selected_bounds(snap, sel_bodies); ok {
			camera_fit_bbox(&app.camera, b, app.ui.design_rect)
		}
		app_set_status(app, "Pick the face to lay down · Scores go on the opposite side · Enter to finish · Esc to cancel")
		return true

	case Cmd_Stop_Flat_Face_Select:
		if c.cancel && app.flat_face_select_dirty && app.undo_cursor > app.flat_face_select_undo_cursor && app.flat_face_select_undo_cursor >= 0 {
			sel_ids := make([dynamic]u32, 0, 8, context.temp_allocator)
			for &it in app.vector_space.items {
				if it.selected { append(&sel_ids, it.id) }
			}
			prev_sel_item := app.vector_space.selected_item
			if app_restore_undo_entry(app, app.flat_face_select_undo_cursor) {
				for &it in app.vector_space.items {
					sel := false
					for sid in sel_ids {
						if it.id == sid { sel = true; break }
					}
					it.selected = sel
				}
				app.vector_space.selected_item = (vector_space_find_by_id(&app.vector_space, prev_sel_item) >= 0) ? prev_sel_item : FLAT_ITEM_NONE
			}
		}
		app.flat_face_select_active = false
		app.flat_face_select_dirty = false
		app.hovered_face = max(u32)
		app_set_status(app, c.cancel ? "Cancelled flat face selection" : "Completed flat face selection")
		return true

	case Cmd_Set_Flat_Face:
		return app_set_flat_face(app, c)

	case Cmd_Remove_Flat:
		if !vector_space_remove_item(&app.vector_space, c.flat_id) { return false }
		if app.inspector_edit.item_id == c.flat_id { app.inspector_edit.field = .None }
		app_unhide_unlaid_bodies(app)
		app_set_status(app, "Removed item #%d", c.flat_id)
		return true

	case Cmd_Select_Component:
		snap := app_get_snapshot(app)
		if snap == nil || int(c.id) >= len(snap.model.components) { return false }
		app_clear_part_selection(app)
		members := bom_members(&snap.model, c.id+1)
		for body, bi in snap.model.bodies {
			if int(body.component_idx) < len(members) && members[body.component_idx] && !brep_body_is_flat_only(&snap.model, u32(bi)) {
				app.selected_parts[bi] = true
			}
		}
		vs := &app.vector_space
		vector_space_clear_selection(vs)
		app.inspector_edit.field = .None
		for &it in vs.items {
			if id := bom_component_id(vs, &it, &snap.model); int(id) < len(members) && members[id] {
				it.selected = true
				vs.selected_item = it.id
			}
		}
		app_update_selected_face_from_parts(app)
		return true

	case Cmd_Select_Flat:
		if cidx := vector_space_find_curve_by_id(&app.vector_space, c.flat_id); cidx >= 0 {
			if app.draw.parts_only { return false }
			return draw_execute(app, {action = .Select, index = cidx, additive = c.additive})
		}
		idx := vector_space_find_by_id(&app.vector_space, c.flat_id)
		if idx < 0 { return false }
		vector_note_selection(&app.vector_space,idx)
		it := &app.vector_space.items[idx]
		if app.draw.parts_only && (it.kind == .Group && it.token_str_id != 0) { return false }
		if it.kind == .Group && it.token_str_id != 0 && app.draw.tool == .Off {
			m: Warp_Mesh
			if warp_read(&app.vector_space,it,&m) && m.suspended == 0 {
				if !c.additive { vector_space_clear_selection(&app.vector_space) }
				warp_select_children(&app.vector_space,it.id,true)
				return true
			}
		}
		if app.draw.tool == .Nodes {
			app_set_status(app,"Press Tab to select arranged items")
			return false
		}
		if !c.additive {
			vector_space_clear_selection(&app.vector_space)
			it.selected = true
		} else {
			it.selected = !it.selected
		}
		if it.selected {
			app.vector_space.selected_item = it.id
		} else if app.vector_space.selected_item == it.id {
			app.vector_space.selected_item = FLAT_ITEM_NONE
			for &cand in app.vector_space.items {
				if cand.selected {
					app.vector_space.selected_item = cand.id
					break
				}
			}
		}
		if !it.selected || app.inspector_edit.item_id != it.id {
			app.inspector_edit.field = .None
		}
		app.last_part_in_design = false
		app_frame_linked_parts(app)
		return true

	case Cmd_Commit_Transform:
		vs := &app.vector_space
		if c.whole_move || c.pose.y > 0 {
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
		app_set_status(app, "Confirmed transform")
		return true

	case Cmd_Translate_Selected_Flats:
		if app.draw.tool == .Nodes { return draw_execute(app,{action=.Transform,drag=c.delta_mm,scale=1}) }
		if app_compute_transform_participants(&app.vector_space) == 0 { return true }
		vs := &app.vector_space
		art_only := true
		sheet_moved := false
		delta_limit := app_undo_delta_limit(vector_space_total_count(vs))
		record_delta := delta_limit > 0
		for &it,i in vs.items {
			if !it.in_transform { continue }
			if it.kind == .Sheet { sheet_moved = true; record_delta = false; clear(&app.pending_undo_deltas) }
			if record_delta {
				if len(app.pending_undo_deltas) < delta_limit {
					append(&app.pending_undo_deltas, Undo_Delta_Slot{slot = i, before = pack_undo_item(vs, i)})
				} else {
					record_delta = false
					clear(&app.pending_undo_deltas)
				}
			}
			it.in_transform = false
			art_only = false
			vector_include_slot(&vs.pose_range,i)
			if pidx := flat_item_geometric_parent_idx(vs, &it); pidx >= 0 {
				_, p_rot := flat_item_world_pose(vs, &vs.items[pidx])
				it.pos_mm += rotate_vec2_cw_deg(c.delta_mm, -p_rot)
			} else {
				it.pos_mm += c.delta_mm
			}
		}
		base := len(vs.items)
		for &ac, ci in vs.curves {
			if !art_in_transform(&ac) { continue }
			slot := base + ci
			if record_delta {
				if len(app.pending_undo_deltas) < delta_limit {
					append(&app.pending_undo_deltas, Undo_Delta_Slot{slot = slot, before = pack_undo_item(vs, slot)})
				} else {
					record_delta = false
					clear(&app.pending_undo_deltas)
				}
			}
			art_set_in_transform(&ac, false)
			vector_include_slot(&vs.pose_range, slot)
			art_curve_translate(&ac, c.delta_mm)
		}
		if art_only {
			vs.revision += 1
			for &d in app.pending_undo_deltas { d.after = pack_undo_item(vs, d.slot) }
		} else {
			vs.pose_range = {}
			vector_space_recompute_ids(vs)
			if sheet_moved {
				clear(&app.pending_undo_deltas)
			} else {
				valid := true
				for &d in app.pending_undo_deltas {
					d.after = pack_undo_item(vs, d.slot)
					if d.before.kind != PACKED_ART && d.after.parent_id != d.before.parent_id { valid = false; break }
				}
				if !valid { clear(&app.pending_undo_deltas) }
			}
		}
		return true

	case Cmd_Rotate_Selected_Flats:
		if app.draw.tool == .Nodes {
			_,b,ok := draw_node_bounds(&app.vector_space)
			return ok && draw_execute(app,{action=.Transform,p=c.custom ? c.pivot : (b.min+b.max)*0.5,angle=c.delta_deg,scale=1})
		}
		if app_compute_transform_participants(&app.vector_space) == 0 { return true }
		vs := &app.vector_space
		if pivot, ok := vector_space_selected_midpoint_mm(vs); ok {
			if c.custom { pivot = c.pivot }
			art_only := true
			sheet_moved := false
			delta_limit := app_undo_delta_limit(vector_space_total_count(vs))
			record_delta := delta_limit > 0
			for &it,i in vs.items {
				if !it.in_transform { continue }
				if it.kind == .Sheet { sheet_moved = true; record_delta = false; clear(&app.pending_undo_deltas) }
				if record_delta {
					if len(app.pending_undo_deltas) < delta_limit {
						append(&app.pending_undo_deltas, Undo_Delta_Slot{slot = i, before = pack_undo_item(vs, i)})
					} else {
						record_delta = false
						clear(&app.pending_undo_deltas)
					}
				}
				it.in_transform = false
				art_only = false
				vector_include_slot(&vs.pose_range,i)
				if pidx := flat_item_geometric_parent_idx(vs, &it); pidx >= 0 {
					p_pos, p_rot := flat_item_world_pose(vs, &vs.items[pidx])
					p_center := p_pos + flat_item_local_size_mm(vs, &vs.items[pidx]) * 0.5
					base_wc := p_center + rotate_vec2_cw_deg(it.pos_mm, p_rot)
					rot_wc := pivot + rotate_vec2_cw_deg(base_wc - pivot, c.delta_deg)
					it.pos_mm = rotate_vec2_cw_deg(rot_wc - p_center, -p_rot)
					it.rot_deg = normalize_deg_180(it.rot_deg + c.delta_deg)
				} else {
					flat_apply_rotation_around_pivot(vs, &it, it.pos_mm, it.rot_deg, pivot, c.delta_deg)
				}
			}
			base := len(vs.items)
			for &ac, ci in vs.curves {
				if !art_in_transform(&ac) { continue }
				slot := base + ci
				if record_delta {
					if len(app.pending_undo_deltas) < delta_limit {
						append(&app.pending_undo_deltas, Undo_Delta_Slot{slot = slot, before = pack_undo_item(vs, slot)})
					} else {
						record_delta = false
						clear(&app.pending_undo_deltas)
					}
				}
				art_set_in_transform(&ac, false)
				vector_include_slot(&vs.pose_range, slot)
				art_curve_rotate_around(&ac, pivot, c.delta_deg)
			}
			if art_only {
				vs.revision += 1
				for &d in app.pending_undo_deltas { d.after = pack_undo_item(vs, d.slot) }
			} else {
				vs.pose_range = {}
				vector_space_recompute_ids(vs)
				if sheet_moved {
					clear(&app.pending_undo_deltas)
				} else {
					valid := true
					for &d in app.pending_undo_deltas {
						d.after = pack_undo_item(vs, d.slot)
						if d.before.kind != PACKED_ART && d.after.parent_id != d.before.parent_id { valid = false; break }
					}
					if !valid { clear(&app.pending_undo_deltas) }
				}
			}
		}
		return true

	case Cmd_Add_Sheet:
		sid, ok := vector_space_add_sheet(&app.vector_space, c.size_mm, c.pos_mm, c.has_pos, true)
		if !ok {
			app_set_status(app, "Sheet limit reached (max %d: A..Zz)", MAX_SHEET_COUNT)
			return false
		}
		vector_space_clear_selection(&app.vector_space)
		if sidx := vector_space_find_by_id(&app.vector_space, sid); sidx >= 0 {
			app.vector_space.items[sidx].selected = true
			app.vector_space.selected_item = sid
			app_set_status(app, "Added Sheet %s", flat_item_computed_id(&app.vector_space.items[sidx]))
		}
		return true

	case Cmd_Resize_Sheet:
		idx := vector_space_find_by_id(&app.vector_space, c.item_id)
		if idx < 0 || app.vector_space.items[idx].kind != .Sheet { return false }
		app.vector_space.items[idx].size_mm = {max(f64(10.0), c.size_mm.x), max(f64(10.0), c.size_mm.y)}
		vector_space_recompute_ids(&app.vector_space)
		app_set_status(app, "Resized Sheet %s to %.1f x %.1f mm", flat_item_computed_id(&app.vector_space.items[idx]), app.vector_space.items[idx].size_mm.x, app.vector_space.items[idx].size_mm.y)
		return true

	case Cmd_Set_Sheet_Rank:
		idx := vector_space_find_by_id(&app.vector_space, c.item_id)
		if idx < 0 || app.vector_space.items[idx].kind != .Sheet || int(c.rank) >= MAX_SHEET_COUNT { return false }
		if vector_space_sheet_rank_in_use(&app.vector_space, c.rank, c.item_id) {
			buf: [2]u8
			app_set_status(app, "Sheet ID '%s' already in use", sheet_rank_to_str(c.rank, &buf))
			return false
		}
		app.vector_space.items[idx].sheet_rank = c.rank
		vector_space_recompute_ids(&app.vector_space)
		app_set_status(app, "Sheet ID set to %s", flat_item_computed_id(&app.vector_space.items[idx]))
		return true

	case Cmd_Add_Label:
		pid := c.parent_id
		if pid == FLAT_ITEM_NONE {
			pid = app.vector_space.selected_item
		}
		if vector_space_find_by_id(&app.vector_space, pid) < 0 {
			app_set_status(app, "Add Label: select a Sheet or Part first")
			return false
		}
		th := (c.text_height_mm > 0) ? c.text_height_mm : 8.0
		lid, ok := vector_space_add_label(&app.vector_space, pid, th, c.anchor, {0, 0}, c.ephemeral)
		if !ok { return false }
		for &it in app.vector_space.items {
			it.prev_selected = it.selected
			it.selected = (it.id == lid)
		}
		app.vector_space.selected_item = lid
		app_set_status(app, "Added Label #%d", lid)
		return true

	case Cmd_Open_Font_Menu:
		vs := &app.vector_space
		idx := vector_space_find_by_id(vs,vs.selected_item)
		if idx < 0 || vs.items[idx].kind != .Label { return false }
		catalog := &app.font_catalog
		font_catalog_open(catalog,app.allocator,app.headless)
		ui_text_input_set(&catalog.search,c.query)
		catalog.cursor,catalog.reveal = 0,true
		app.font_menu_item = vs.selected_item
		return true

	case Cmd_Format_Text:
		if c.family != "" { app.font_menu_item = 0 }
		vs := &app.vector_space
		if len(c.content) > UI_TEXT_INPUT_CAP || (c.mask > 15 && c.mask != TEXT_ALIGN_MASK) ||
		   (c.value & TEXT_ALIGN_MASK) > TEXT_RIGHT { return false }
		found := false
		for &it in vs.items {
			if !it.selected || it.kind != .Label { continue }
			if c.content != "" {
				if flat_item_name(vs,&it) == "" { continue }
				it.name_str_id = str_pool_intern(&vs.str_pool,c.content)
			}
			it.text_style = (it.text_style &~ c.mask) | (c.value & c.mask)
			if c.family != "" {
				it.text_style &~= TEXT_FONT_MASK
				if idx := stroke_font_index(c.family); idx >= 0 {
					it.token_str_id = STR_ID_NONE
					it.text_style |= u8(idx)
				} else {
					it.token_str_id = str_pool_intern(&vs.str_pool,c.family)
				}
			}
			found = true
		}
		if found {
			if c.content != "" && app.inspector_edit.field == .Label_Text {
				app.inspector_edit.field = .None
			}
			vector_space_recompute_ids(vs)
		}
		return found

	case Cmd_Set_Label_Height:
		idx := vector_space_find_by_id(&app.vector_space, c.item_id)
		if idx < 0 || app.vector_space.items[idx].kind != .Label { return false }
		it := &app.vector_space.items[idx]
		height := max(f64(1.0),c.text_height_mm)
		if c.centered && flat_item_geometric_parent_idx(&app.vector_space,it) < 0 {
			it.pos_mm += flat_item_local_size_mm(&app.vector_space,it)*(0.5*(1-height/it.text_height_mm))
		}
		it.text_height_mm = height
		vector_space_recompute_ids(&app.vector_space)
		return true

	case Cmd_Set_Label_Anchor:
		vs := &app.vector_space
		bulk := c.item_id == FLAT_ITEM_NONE
		found := false
		for &it in vs.items {
			if !(bulk ? it.selected : it.id == c.item_id) { continue }
			if it.kind != .Label { return false }
			found = true
		}
		if !found { return false }
		for &it in vs.items {
			if !(bulk ? it.selected : it.id == c.item_id) { continue }
			if it.label_anchor == .Bottom_Right && c.anchor == .Free && it.parent_id != FLAT_ITEM_NONE {
				if pidx := vector_space_find_by_id(vs, it.parent_id); pidx >= 0 {
					p_size := flat_item_local_size_mm(vs, &vs.items[pidx])
					c_size := flat_item_local_size_mm(vs, &it)
					margin := min(f64(8.0), min(p_size.x, p_size.y) * 0.15)
					it.pos_mm = Vec2_f64{
						p_size.x * 0.5 - margin - c_size.x * 0.5,
						p_size.y * 0.5 - margin - c_size.y * 0.5,
					}
				}
			}
			it.label_anchor = c.anchor
		}
		vector_space_recompute_ids(vs)
		return true

	case Cmd_Set_Flat_Parent:
		vs := &app.vector_space
		bulk := c.item_id == FLAT_ITEM_NONE
		if c.parent_id != FLAT_ITEM_NONE {
			idx := vector_space_find_by_id(vs, c.parent_id)
			if idx < 0 || (bulk && vs.items[idx].kind == .Label) { return false }
		}
		found := false
		for &it in vs.items {
			if !(bulk ? it.selected : it.id == c.item_id) { continue }
			if (bulk && it.kind != .Label) || it.id == c.parent_id ||
			   (c.parent_id != FLAT_ITEM_NONE && flat_item_is_descendant_of(vs, c.parent_id, it.id)) { return false }
			found = true
		}
		if !found { return false }
		for &it in vs.items {
			if !(bulk ? it.selected : it.id == c.item_id) { continue }
			w_pos, w_rot := flat_item_world_pose(vs, &it)
			w_center := w_pos + flat_item_local_size_mm(vs, &it) * 0.5
			it.parent_id = c.parent_id
			if pidx := flat_item_geometric_parent_idx(vs, &it); pidx < 0 {
				it.pos_mm = w_pos
				it.rot_deg = w_rot
				if it.kind == .Label { it.label_anchor = .Free }
			} else {
				p_pos, p_rot := flat_item_world_pose(vs, &vs.items[pidx])
				p_center := p_pos + flat_item_local_size_mm(vs, &vs.items[pidx]) * 0.5
				it.pos_mm = rotate_vec2_cw_deg(w_center - p_center, -p_rot)
				it.rot_deg = normalize_deg_180(w_rot - p_rot)
				if it.kind == .Label { it.label_anchor = .Free }
			}
		}
		vector_space_recompute_ids(vs)
		return true

	case Cmd_Set_Flat_Transform:
		vs := &app.vector_space
		if cidx := vector_space_find_curve_by_id(vs, c.item_id); cidx >= 0 {
			slot := len(vs.items) + cidx
			before := pack_undo_item(vs, slot)
			ac := &vs.curves[cidx]
			b := draw_bounds(art_to_draw(ac))
			delta := c.pos_mm - b.min
			if delta != {} { art_curve_translate(ac, delta) }
			drot := normalize_deg_180(c.rot_deg - ac.rot_deg)
			if math.abs(drot) > 1e-12 {
				nb := draw_bounds(art_to_draw(ac))
				art_curve_rotate_around(ac, (nb.min + nb.max) * 0.5, drot)
			}
			ac.rot_deg = normalize_deg_180(c.rot_deg)
			vs.revision += 1
			append(&app.pending_undo_deltas, Undo_Delta_Slot{slot = slot, before = before, after = pack_undo_item(vs, slot)})
			return true
		}
		idx := vector_space_find_by_id(vs, c.item_id)
		if idx < 0 { return false }
		it := &vs.items[idx]
		is_sheet := it.kind == .Sheet
		before := pack_undo_item(vs, idx)
		it.pos_mm = c.pos_mm
		it.rot_deg = normalize_deg_180(c.rot_deg)
		if it.kind == .Label && it.label_anchor == .Bottom_Right {
			it.label_anchor = .Free
		}
		vector_space_recompute_ids(vs)
		if !is_sheet {
			after := pack_undo_item(vs, idx)
			if after.parent_id == before.parent_id {
				append(&app.pending_undo_deltas, Undo_Delta_Slot{slot = idx, before = before, after = after})
			}
		}
		return true

	case Cmd_Duplicate_Selected_Flats:
		cnt, ok := vector_space_duplicate_selected(&app.vector_space, c.ephemeral)
		if !ok {
			app_set_status(app, "Duplicate failed (select item(s) or sheet limit reached)")
			return false
		}
		draw_adopt_strokes(app)
		app_set_status(app, "Duplicated %d item(s)", cnt)
		return true

	case Cmd_Delete_Selected_Flats:
		if app.draw.tool == .Nodes { return draw_execute(app,{action=.Delete_Nodes}) }
		cnt := vector_space_delete_selected(&app.vector_space)
		if cnt == 0 { return false }
		app.inspector_edit.field = .None
		app_unhide_unlaid_bodies(app)
		app_set_status(app, "Deleted %d item(s)", cnt)
		return true

	case Cmd_Align_Selected_Flats:
		if app.draw.tool == .Nodes {
			_,b,ok := draw_node_bounds(&app.vector_space)
			return ok && draw_execute(app,{action=.Transform,p=b.min,drag=b.max,align=c.mode})
		}
		moved, _, ok := vector_space_align_selected(&app.vector_space, c.mode, &app.pool)
		if !ok {
			app_set_status(app, "Align: select 2+ items or a Part/Label inside a parent/Sheet")
			return false
		}
		app_set_status(app, "Aligned %d item(s) (%s)", moved, align_mode_label(c.mode))
		return true

	case Cmd_Pattern_Selected_Flats:
		created, ok := vector_space_pattern_selected(&app.vector_space, c.count_1, c.step_1_mm, c.count_2, c.step_2_mm, c.alternate_flip)
		if !ok {
			app_set_status(app, "Pattern failed (select item(s), check count <= %d, or sheet limit)", PATTERN_MAX_TOTAL_CELLS)
			return false
		}
		draw_adopt_strokes(app)
		app_set_status(app, "Patterned %d new item(s) (%dx%d)", created, c.count_1, max(c.count_2, 1))
		return true

	case Cmd_Box_Select:
		return app_box_select(app, c)

	case Cmd_Offset_Thickness:
		snap := app_get_snapshot(app)
		if snap == nil { return false }
		new_raw, ok := brep_apply_thickness_offset(&snap.model, c.face_id, c.delta_mm, context.temp_allocator)
		if !ok { return false }
		app.next_gen += 1
		new_snap, err := snapshot_create_from_bytes(new_raw, app.next_gen, snap.source_label, &app.pool, app.allocator)
		if err != .None { return false }
		app_publish_snapshot(app, new_snap, true)
		app_set_status(app, "Offset Face #%d by %+.2f mm", c.face_id, c.delta_mm)
		return true

	case Cmd_Export_SVG:
		return app_start_export(app, c.face_id, c.out_path, true, c.selection_only)
	case Cmd_Export_DXF:
		return app_start_export(app, c.face_id, c.out_path, false, c.selection_only)
	case Cmd_Copy_SVG:
		return app_start_export(app, max(u32), "", true, c.selection_only, true)

	case Cmd_Set_Diff_Mode:
		app.diff.mode = c.mode
		app_set_status(app, "Diff mode: %v", c.mode)
		return true

	case Cmd_Select_Diff_Change:
		if !app.diff.active || c.index < 0 || c.index >= len(app.diff.changes) { return false }
		app_focus_diff_change(app, c.index)
		ch := app.diff.changes[c.index]
		app_set_status(app, "Conflict [%d/%d]: %v %s", c.index + 1, len(app.diff.changes), ch.conflict, ch.name)
		return true

	case Cmd_Next_Diff_Change:
		if !app.diff.active || len(app.diff.changes) == 0 { return true }
		nxt := (app.diff.active_change + 1) % len(app.diff.changes)
		if c.unresolved_only {
			if u_idx := diff_find_next_unresolved(&app.diff, app.diff.active_change, 1); u_idx >= 0 {
				nxt = u_idx
			}
		}
		app_focus_diff_change(app, nxt)
		ch := app.diff.changes[nxt]
		app_set_status(app, "Diff [%d/%d]: %v %s", nxt + 1, len(app.diff.changes), ch.conflict, ch.name)
		return true

	case Cmd_Prev_Diff_Change:
		if !app.diff.active || len(app.diff.changes) == 0 { return true }
		prv := (app.diff.active_change - 1 + len(app.diff.changes)) % len(app.diff.changes)
		if c.unresolved_only {
			if u_idx := diff_find_next_unresolved(&app.diff, app.diff.active_change, -1); u_idx >= 0 {
				prv = u_idx
			}
		}
		app_focus_diff_change(app, prv)
		ch := app.diff.changes[prv]
		app_set_status(app, "Diff [%d/%d]: %v %s", prv + 1, len(app.diff.changes), ch.conflict, ch.name)
		return true

	case Cmd_Sync_Updated_Flats:
		vector_space_sync_updated(&app.vector_space)
		if app.diff.active {
			for &ch in app.diff.changes {
				if ch.resolution != .Pending { continue }
				switch ch.conflict {
				case .Missing_Part:
					ch.resolution = .Deleted_Vector
					app_diff_clear_body_flags_for_change(app, ch)
				case .Geometry_Changed:
					if ch.part_group_id != 0 {
						for &it in app.vector_space.items {
							if it.kind == .Part && it.part_group_id == ch.part_group_id && ch.new_qty > 0 {
								it.qty = ch.new_qty
							}
						}
					}
					ch.resolution = .Accepted
					app_diff_clear_body_flags_for_change(app, ch)
				case .Qty_Changed:
					if ch.part_group_id != 0 {
						for &it in app.vector_space.items {
							if it.kind == .Part && it.part_group_id == ch.part_group_id && ch.new_qty > 0 {
								it.qty = ch.new_qty
							}
						}
					}
					ch.resolution = .Accepted
					app_diff_clear_body_flags_for_change(app, ch)
				case .Became_Non_Flat, .Added_Part, .Removed_Unlaid:
				}
			}
			diff_recompute_counts(&app.diff)
		}
		app_set_status(app, "Synced parts (%d)", vector_space_count_kind(&app.vector_space, .Part))
		return true

	case Cmd_Edit_Selected:
		vs := &app.vector_space
		frames := path_frames(vs)
		values := make([]f64, len(vs.items), context.temp_allocator)
		curve_values := make([]f64, len(vs.curves), context.temp_allocator)
		expr := strings.to_lower(c.expression, context.temp_allocator)
		// Validate the entire selection before changing any item.
		changed := false
		for &it, i in vs.items {
			if !it.selected { continue }
			old, compatible := inspector_number(&it, c.field)
			if !compatible { return false }
			e := Number_Expr{expr, old}
			v, ok := expr_value(&e, 0, 0)
			if !ok || len(e.rest) != 0 || math.abs(v) > 1e9 ||
			   ((c.field == .Sheet_W || c.field == .Sheet_H) && v < 10) ||
			   (c.field == .Label_Height && v < 1) {
				app_set_status(app, "Invalid expression or value outside field limits")
				return false
			}
			values[i] = v
			changed = changed || v != old
		}
		for &ac, ci in vs.curves {
			if !art_selected(&ac) { continue }
			if c.field != .Pos_X && c.field != .Pos_Y && c.field != .Rot_Deg { return false }
			old := path_number(frames[ci], c.field)
			e := Number_Expr{expr, old}
			v, ok := expr_value(&e, 0, 0)
			if !ok || len(e.rest) != 0 || math.abs(v) > 1e9 {
				app_set_status(app, "Invalid expression or value outside field limits")
				return false
			}
			curve_values[ci] = v
			changed = changed || v != old
		}
		if !changed { return true }
		delta_limit := app_undo_delta_limit(vector_space_total_count(vs))
		record_delta := !app.inspector_edit.previewing && delta_limit > 0
		art_only := true
		has_sheet := false
		for &it, i in vs.items {
			if !it.selected { continue }
			art_only = false
			if it.kind == .Sheet { has_sheet = true; record_delta = false; clear(&app.pending_undo_deltas) }
			if record_delta {
				if len(app.pending_undo_deltas) < delta_limit {
					append(&app.pending_undo_deltas, Undo_Delta_Slot{slot = i, before = pack_undo_item(vs, i)})
				} else {
					record_delta = false
					clear(&app.pending_undo_deltas)
				}
			}
			v := values[i]
			#partial switch c.field {
			case .Pos_X: it.pos_mm.x = v
			case .Pos_Y: it.pos_mm.y = v
			case .Rot_Deg: it.rot_deg = normalize_deg_180(v)
			case .Sheet_W: it.size_mm.x = v
			case .Sheet_H: it.size_mm.y = v
			case .Label_Height: it.text_height_mm = v
			}
			if it.kind == .Label && c.field != .Label_Height { it.label_anchor = .Free }
		}
		base := len(vs.items)
		for &ac, ci in vs.curves {
			if !art_selected(&ac) { continue }
			if record_delta {
				if len(app.pending_undo_deltas) < delta_limit {
					append(&app.pending_undo_deltas, Undo_Delta_Slot{slot = base + ci, before = pack_undo_item(vs, base + ci)})
				} else {
					record_delta = false
					clear(&app.pending_undo_deltas)
				}
			}
			v := curve_values[ci]
			frame := frames[ci]
			delta := v - path_number(frame, c.field)
			if c.field == .Pos_X { art_curve_translate(&ac, {delta, 0}) }
			if c.field == .Pos_Y { art_curve_translate(&ac, {0, delta}) }
			if c.field == .Rot_Deg { art_curve_rotate_around(&ac, (frame.box.min + frame.box.max) * 0.5, delta) }
		}
		if art_only {
			vs.revision += 1
			if record_delta {
				for &d in app.pending_undo_deltas { d.after = pack_undo_item(vs, d.slot) }
			}
		} else {
			vector_space_recompute_ids(vs)
			if record_delta {
				if has_sheet {
					clear(&app.pending_undo_deltas)
				} else {
					valid := true
					for &d in app.pending_undo_deltas {
						d.after = pack_undo_item(vs, d.slot)
						if d.before.kind != PACKED_ART && d.after.parent_id != d.before.parent_id { valid = false; break }
					}
					if !valid { clear(&app.pending_undo_deltas) }
				}
			}
		}
		return true
	case Cmd_Snap_Transform:
		if !c.rotate {
			return app_execute_command_inner(app, Cmd_Translate_Selected_Flats{delta_mm = c.target-c.origin})
		}
		a, b := c.reference-c.origin, c.target-c.origin
		if math.hypot(a.x,a.y) < 1e-7 || math.hypot(b.x,b.y) < 1e-7 { return false }
		angle := normalize_deg_180((math.atan2(b.y,b.x)-math.atan2(a.y,a.x))*180/math.PI)
		return app_execute_command_inner(app, Cmd_Rotate_Selected_Flats{delta_deg = angle, pivot = c.origin, custom = true})
	case Cmd_Reject_Changes:
		if !app.diff.active || app.prev_snapshot == nil || app_is_loading(app) || app.async_save.in_flight { return false }
		tokens := make([dynamic]string,context.temp_allocator)
		if c.node >= 0 {
			for yes,i in app_branch_changes(app,c.node) {
				if yes { append(&tokens,app.diff.changes[i].component_token) }
			}
		} else {
			if c.change < 0 || c.change >= len(app.diff.changes) || app.diff.changes[c.change].resolution != .Pending { return false }
			append(&tokens,app.diff.changes[c.change].component_token)
		}
		if len(tokens) == 0 { return false }
		for tok in tokens { if tok == "" { return false } }
		return app_reject_components(app,tokens[:])
	case Cmd_Review_Branch:
		chosen := app_branch_changes(app,c.node)
		count := 0
		for yes, i in chosen {
			if !yes { continue }
			ch := app.diff.changes[i]
			decision: Command = Cmd_Resolve_Diff_Accept{change_idx = i}
			if ch.conflict == .Missing_Part || ch.conflict == .Became_Non_Flat {
				if !c.keep { continue }
				decision = Cmd_Resolve_Diff_Keep_Detached{change_idx = i}
			} else if c.keep {
				if ch.part_group_id == 0 { continue }
				decision = Cmd_Resolve_Diff_Keep_Old{change_idx = i}
			}
			if app_execute_command_inner(app, decision) { count += 1 }
		}
		app_set_status(app, "Resolved %d changes, %d pending", count, app.diff.unresolved_count)
		return count > 0
	case Cmd_Reject_Update:
		id := app_update_checkpoint(app)
		if id == 0 {
			app_set_status(app, "No matching pre-update checkpoint")
			return false
		}
		return app_restore_version(app, Cmd_Restore_Version{version_id = id})

	case Cmd_Accept_Diff:
		app.prev_blob_id = 0
		if app.prev_snapshot != nil {
			snapshot_destroy(app.prev_snapshot, app.allocator)
			app.prev_snapshot = nil
		}
		diff_destroy(&app.diff)
		vector_space_sync_updated(&app.vector_space)
		app_close_auto_diff_solver(app)
		app_set_status(app, "Accepted update baseline")
		return true

	case Cmd_Resolve_Diff_Accept:
		// Resolve the focused change.
		if !app.diff.active { return false }
		idx := (c.change_idx >= 0) ? c.change_idx : app.diff.active_change
		if idx < 0 || idx >= len(app.diff.changes) { return false }
		ch := &app.diff.changes[idx]
		if ch.conflict == .Missing_Part || ch.conflict == .Became_Non_Flat { return false }

		if ch.part_group_id != 0 {
			for &it in app.vector_space.items {
				if it.kind != .Part || it.part_group_id != ch.part_group_id { continue }
				if it.pending_proj_id != PROJ_ID_NONE {
					it.proj_id = it.pending_proj_id
					it.pending_proj_id = PROJ_ID_NONE
				}
				it.prev_proj_id = PROJ_ID_NONE
				if ch.new_qty > 0 {
					it.qty = ch.new_qty
				}
				it.stale = false
				it.diff_kind = .Unchanged
				it.delta_w_mm = 0
				it.delta_h_mm = 0
				it.arrival_t = 1.0
			}
			vector_space_recompute_ids(&app.vector_space)
		}
		ch.resolution = .Accepted
		app_diff_clear_body_flags_for_change(app, ch^)
		diff_recompute_counts(&app.diff)
		app_set_status(app, "Accepted '%s' (%d unresolved left)", ch.name, app.diff.unresolved_count)
		if nxt := diff_find_next_unresolved(&app.diff, idx, 1); nxt >= 0 {
			app_focus_diff_change(app, nxt)
		}
		return true

	case Cmd_Resolve_Diff_Keep_Old:
		if !app.diff.active { return false }
		idx := (c.change_idx >= 0) ? c.change_idx : app.diff.active_change
		if idx < 0 || idx >= len(app.diff.changes) { return false }
		ch := &app.diff.changes[idx]
		if ch.part_group_id != 0 {
			for &it in app.vector_space.items {
				if it.kind != .Part || it.part_group_id != ch.part_group_id { continue }
				it.pending_proj_id = PROJ_ID_NONE
				it.prev_proj_id = PROJ_ID_NONE
				it.stale = false
				it.diff_kind = .Unchanged
				it.delta_w_mm = 0
				it.delta_h_mm = 0
			}
			vector_space_recompute_ids(&app.vector_space)
		}
		ch.resolution = .Kept_Old
		app_diff_clear_body_flags_for_change(app, ch^)
		diff_recompute_counts(&app.diff)
		app_set_status(app, "Kept old vector for '%s' (%d unresolved left)", ch.name, app.diff.unresolved_count)
		if nxt := diff_find_next_unresolved(&app.diff, idx, 1); nxt >= 0 {
			app_focus_diff_change(app, nxt)
		}
		return true

	case Cmd_Resolve_Diff_Delete_Vector:
		if !app.diff.active { return false }
		idx := (c.change_idx >= 0) ? c.change_idx : app.diff.active_change
		if idx < 0 || idx >= len(app.diff.changes) { return false }
		ch := &app.diff.changes[idx]
		if ch.part_group_id == 0 { return false }
		rem_ids := make([dynamic]u32, 0, 8, context.temp_allocator)
		for &it in app.vector_space.items {
			if it.kind == .Part && it.part_group_id == ch.part_group_id {
				append(&rem_ids, it.id)
			}
		}
		for rid in rem_ids {
			_ = vector_space_remove_item(&app.vector_space, rid)
		}
		ch.resolution = .Deleted_Vector
		app_diff_clear_body_flags_for_change(app, ch^)
		app_unhide_unlaid_bodies(app)
		diff_recompute_counts(&app.diff)
		app_set_status(app, "Deleted vector '%s' (%d unresolved left)", ch.name, app.diff.unresolved_count)
		if nxt := diff_find_next_unresolved(&app.diff, idx, 1); nxt >= 0 {
			app_focus_diff_change(app, nxt)
		}
		return true

	case Cmd_Resolve_Diff_Keep_Detached:
		if !app.diff.active { return false }
		idx := (c.change_idx >= 0) ? c.change_idx : app.diff.active_change
		if idx < 0 || idx >= len(app.diff.changes) { return false }
		ch := &app.diff.changes[idx]
		if ch.part_group_id == 0 { return false }
		for &it in app.vector_space.items {
			if it.kind == .Part && it.part_group_id == ch.part_group_id {
				it.pending_proj_id = PROJ_ID_NONE
				it.token_str_id = STR_ID_NONE
				it.detached = true
				it.source_comp_idx = max(u32)
				it.source_body_id = max(u32)
				it.diff_kind = .Unchanged
				it.stale = false
			}
		}
		vector_space_recompute_ids(&app.vector_space)
		ch.resolution = .Kept_Detached
		app_diff_clear_body_flags_for_change(app, ch^)
		diff_recompute_counts(&app.diff)
		app_set_status(app, "Kept '%s' detached (%d unresolved left)", ch.name, app.diff.unresolved_count)
		if nxt := diff_find_next_unresolved(&app.diff, idx, 1); nxt >= 0 {
			app_focus_diff_change(app, nxt)
		}
		return true

	case Cmd_Resolve_Diff_Relink:
		return app_resolve_diff_relink(app, c)

	case Cmd_Resolve_Diff_Send_Flat:
		snap := app_get_snapshot(app)
		if !app.diff.active || snap == nil { return false }
		idx := (c.change_idx >= 0) ? c.change_idx : app.diff.active_change
		if idx < 0 || idx >= len(app.diff.changes) { return false }
		ch := &app.diff.changes[idx]
		model := &snap.model
		proj: Proj_Face_2D
		perr := Project_Error.Face_Not_Planar
		pname := ch.name
		tok := ch.component_token
		qty := max(ch.new_qty, u32(1))
		bid := ch.curr_body_id
		cidx := ch.curr_comp_idx
		if cidx != max(u32) && int(cidx) < len(snap.comp_analysis) && snap.comp_analysis[cidx].lay_flattable {
			proj, perr = project_component_flat(model, int(cidx), snap.comp_analysis[cidx], false, context.temp_allocator)
			pname = brep_component_name(model, int(cidx))
			tok = brep_component_token(model, int(cidx))
			qty = max(model.components[cidx].visible_qty, u32(1))
			if bid == max(u32) {
				if dbi := brep_component_first_display_body(model, int(cidx)); dbi >= 0 { bid = u32(dbi) }
			}
		} else if bid != max(u32) && int(bid) < len(model.bodies) {
			if fid, ok_f := brep_best_planar_face_for_body(model, bid); ok_f {
				proj, perr = project_planar_face(model, fid, context.temp_allocator)
			}
		}
		if perr != .None {
			app_set_status(app, "Cannot send '%s' flat: non-planar", ch.name)
			return false
		}
		_ = vector_space_upsert_flat(&app.vector_space, bid, proj.face_id, pname, proj, false, cidx, tok, qty, false,snap=snap)
		for b, bi in model.bodies {
			if bi >= len(app.selected_parts) { break }
			if (cidx != max(u32) && b.component_idx == cidx) || u32(bi) == bid {
				app.selected_parts[bi] = false
				app.hidden_parts[bi] = true
			}
		}
		ch.resolution = .Sent_Flat
		app_diff_clear_body_flags_for_change(app, ch^)
		diff_recompute_counts(&app.diff)
		app_set_status(app, "Sent '%s' flat (%d unresolved left)", pname, app.diff.unresolved_count)
		if nxt := diff_find_next_unresolved(&app.diff, idx, 1); nxt >= 0 {
			app_focus_diff_change(app, nxt)
		}
		return true

	case Cmd_Begin_Relink_Picker:
		if !app.diff.active { return false }
		idx := (c.change_idx >= 0) ? c.change_idx : app.diff.active_change
		if idx < 0 || idx >= len(app.diff.changes) { return false }
		app.diff.relink_active = true
		app.diff.relink_pick_3d = c.pick_3d
		app.diff.relink_change_idx = idx
		app.diff.relink_hover_comp = max(u32)
		app.diff.relink_hover_body = max(u32)
		app_focus_diff_change(app, idx)
		if c.pick_3d {
			app_set_status(app, "Click a part in 3D to re-link '%s' (Esc to cancel)", app.diff.changes[idx].name)
		}
		return true

	case Cmd_Cancel_Relink_Picker:
		app.diff.relink_active = false
		app.diff.relink_pick_3d = false
		app.diff.relink_change_idx = -1
		app.diff.relink_hover_comp = max(u32)
		app.diff.relink_hover_body = max(u32)
		return true

	case Cmd_Split_Panel:
		if !studio_allows_view(app.studio, c.view_kind) { return false }
		target := (c.panel_id == PANEL_NULL) ? app.panels.focused : c.panel_id
		_, ok := panel_split(app.panels, target, c.dir, c.view_kind)
		return ok

	case Cmd_Close_Panel:
		target := (c.panel_id == PANEL_NULL) ? app.panels.focused : c.panel_id
		return panel_close(app.panels, target)

	case Cmd_Resize_Split:
		return panel_resize_pair(app.panels, c.min_child, c.max_child, c.min_pct, c.max_pct)

	case Cmd_Select_Tab:
		if !panel_is_leaf(app.panels, c.panel_id) { return false }
		n := &app.panels.nodes[c.panel_id]
		if c.tab_idx < 0 || c.tab_idx >= n.tab_count { return false }
		n.selected_tab = c.tab_idx
		app.panels.focused = c.panel_id
		return true

	case Cmd_Move_Tab:
		return panel_move_tab(app.panels, c.src_panel, c.src_tab, c.dst_panel, c.dst_idx)

	case Cmd_Dock_Tab_Split:
		if !panel_is_leaf(app.panels, c.src_panel) || !panel_is_valid(app.panels, c.dst_panel) { return false }
		sn := &app.panels.nodes[c.src_panel]
		if c.src_tab < 0 || c.src_tab >= sn.tab_count { return false }
		if c.src_panel == c.dst_panel && sn.tab_count <= 1 { return true }
		tab := sn.tabs[c.src_tab]
		if _, ok := panel_split(app.panels, c.dst_panel, c.dir, tab.kind, &tab); !ok { return false }
		_ = panel_close_tab(app.panels, c.src_panel, c.src_tab)
		return true

	case Cmd_Close_Tab:
		target := (c.panel_id == PANEL_NULL) ? app.panels.focused : c.panel_id
		idx := c.tab_idx
		if panel_is_leaf(app.panels, target) && idx < 0 { idx = app.panels.nodes[target].selected_tab }
		return panel_close_tab(app.panels, target, idx)

	case Cmd_Focus_Panel:
		if panel_is_leaf(app.panels, c.panel_id) {
			app.panels.focused = c.panel_id
			return true
		}
		return false

	case Cmd_Focus_Panel_Cycle:
		panel_focus_cycle(app.panels, c.delta)
		return true

	case Cmd_Focus_Panel_Dir:
		panel_focus_direction(app.panels, app.ui.content_rect, c.dir)
		return true

	case Cmd_Toggle_Zoom_Panel:
		target := (c.panel_id == PANEL_NULL) ? app.panels.focused : c.panel_id
		panel_toggle_zoom(app.panels, target)
		return true

	case Cmd_Open_View:
		if !studio_allows_view(app.studio, c.view_kind) { return false }
		target := (c.panel_id == PANEL_NULL) ? app.panels.focused : c.panel_id
		if !panel_is_leaf(app.panels, target) { target = panel_first_leaf(app.panels, app.panels.root) }
		n := &app.panels.nodes[target]
		for ti in 0 ..< n.tab_count {
			if n.tabs[ti].kind == c.view_kind {
				n.selected_tab = ti
				app.panels.focused = target
				return true
			}
		}
		tab := Panel_Tab{view_id = panel_next_view_id(app.panels), kind = c.view_kind}
		if !panel_add_tab(app.panels, target, tab, true) { return false }
		app.panels.focused = target
		return true

	case Cmd_Toggle_Tab_Bar_Side:
		target := (c.panel_id == PANEL_NULL) ? app.panels.focused : c.panel_id
		if !panel_is_leaf(app.panels, target) { return false }
		n := &app.panels.nodes[target]
		n.tab_side = (n.tab_side == .Top) ? .Bottom : .Top
		return true

	case Cmd_Toggle_Pane_Search:
		target := (c.panel_id == PANEL_NULL) ? app.panels.focused : c.panel_id
		if !panel_is_leaf(app.panels, target) { return false }
		n := &app.panels.nodes[target]
		n.search_open = !n.search_open
		n.search_sel_idx = 0
		if !n.search_open { ui_text_input_clear(&n.search_input) }
		return true

	case Cmd_Scroll_Mode:
		app.scroll_mode = c.mode
		app_set_status(app,"3D scrolling · %v",c.mode)
		return true
	case Cmd_Switch_Studio:
		if app.studio == c.studio { return true }
		if app.vec_transform_active { app_cancel_vector_transform(app) }
		if app.vec_align.active { app_cancel_vector_align(app, true) }
		if app.vec_pattern.active { app_cancel_vector_pattern(app) }
		if app.eagle.active { _ = app_execute_command(app, Cmd_End_Eagle{}) }
		if snap := app_get_snapshot(app); snap != nil {
			s := &app.instr
			resize(&s.inactive_selection,len(app.selected_parts))
			if s.selection_generation != snap.generation {
				s.selection_generation = snap.generation
				s.inactive_face = max(u32)
				for &selected in s.inactive_selection { selected = false }
				clear(&s.collapsed)
			}
			for &selected,i in app.selected_parts {
				selected,s.inactive_selection[i] = s.inactive_selection[i],selected
			}
			app.selected_face,s.inactive_face = s.inactive_face,app.selected_face
		}
		studio_activate(app, c.studio)
		return true

	case Cmd_Reset_Layout:
		panel_tree_init_default(app.panels, app.studio)
		return true

	case Cmd_Set_Camera:
		app.camera.yaw = c.yaw_deg * math.PI / 180.0
		app.camera.pitch = c.pitch_deg * math.PI / 180.0
		app.camera.distance = max(f32(1.0), c.distance)
		app.camera.has_basis = false
		return true

	case Cmd_Orbit_Camera:
		if c.turntable { camera_turntable(&app.camera,c.dyaw,c.dpitch) }
		else { camera_free_orbit(&app.camera, c.dyaw, c.dpitch, c.droll) }
		return true

	case Cmd_Pan_Camera:
		right, up, _ := camera_basis(app.camera)
		mm_per_px := (2.0 * camera_ortho_half_height(app.camera)) / max(c.vp_h, 1.0)
		app.camera.target -= right * (c.dx_px * mm_per_px)
		app.camera.target += up * (c.dy_px * mm_per_px)
		return true

	case Cmd_Zoom_Camera:
		factor := math.pow(f32(0.88), c.wheel_delta)
		app.camera.distance = clamp_f32(app.camera.distance * factor, 1.0, 50000.0)
		return true

	case Cmd_Reset_Camera:
		snap := app_get_snapshot(app)
		app.camera = camera_default()
		if snap != nil { camera_fit_bbox(&app.camera, snap.fit_bounds, app.ui.design_rect) }
		return true

	case Cmd_End_Eagle:
		e := app.eagle
		if !e.active { return true }
		app.eagle = {}
		if e.arrange {
			vs, vr := &app.vector_space, app_vector_rect_or_default(app)
			point := vector_screen_to_mm(vs, vr, c.cursor)
			vs.zoom, vs.pan_mm = e.zoom, e.pan
			if !c.cancel { vs.pan_mm += vector_screen_to_mm(vs, vr, c.cursor) - point }
		} else if c.cancel {
			app.camera.target, app.camera.distance = e.camera.target, e.camera.distance
		} else {
			dr := app.ui.design_rect
			right, up, _ := camera_basis(app.camera)
			scale := 2*(camera_ortho_half_height(app.camera)-camera_ortho_half_height(e.camera))/max(rect_height(dr), 1)
			app.camera.distance = e.camera.distance
			app.camera.target += (right*(c.cursor.x-(dr.x0+dr.x1)*0.5) - up*(c.cursor.y-(dr.y0+dr.y1)*0.5))*scale
		}
		return true

	case Cmd_Frame_Selection:
		if app.eagle.active { return true }
		if c.arrange {
			vs := &app.vector_space
			bounds: BBox2_f64
			found := false
			rotated := make(map[[2]u64]BBox2_f64, context.temp_allocator)
			for &it in vs.items {
				if c.eagle ? it.kind == .Group : !it.selected { continue }
				if box, ok := flat_item_world_bbox_mm(vs, &it, &rotated); ok {
					bbox2_expand_point(&bounds, box.min, &found)
					bbox2_expand_point(&bounds, box.max, &found)
				}
			}
			for &cv in vs.curves {
				if !c.eagle && !art_selected(&cv) { continue }
				if box, ok := art_curve_world_bounds(vs, &cv); ok {
					bbox2_expand_point(&bounds, box.min, &found)
					bbox2_expand_point(&bounds, box.max, &found)
				}
			}
			if !found { return true }
			vr := app_vector_rect_or_default(app)
			w, h := rect_width(vr), rect_height(vr)
			if w <= 0 || h <= 0 { return true }
			size := bounds.max - bounds.min
			fit := min(f64(w)/max(size.x, 0.001), f64(h)/max(size.y, 0.001))
			if c.eagle {
				app.eagle = {active = true, arrange = true, pan = vs.pan_mm, zoom = vs.zoom}
				vs.zoom = clamp_f32(f32(fit * 0.70), 0.01, vs.zoom)
			} else {
				vs.zoom = clamp_f32(f32(fit * 0.88), 0.035, 250)
			}
			center := Vec2{vr.x0 + w*0.5, vr.y0 + h*0.5}
			vs.pan_mm += vector_screen_to_mm(vs, vr, center) - (bounds.min + bounds.max)*0.5
			return true
		}
		snap := app_get_snapshot(app)
		if snap == nil { return true }
		if c.eagle {
			dr := app.ui.design_rect
			if rect_width(dr) <= 0 || rect_height(dr) <= 0 { return true }
			app.eagle = {active = true, camera = app.camera}
			camera_fit_bbox(&app.camera, snap.fit_bounds, dr)
			app.camera.distance = max(app.eagle.camera.distance, app.camera.distance*(0.90/0.70))
			return true
		}
		b := snap.full_bounds
		if !c.all_geometry {
			b, _ = snapshot_selected_bounds(snap, app.selected_parts[:])
		}
		camera_fit_bbox(&app.camera, b, app.ui.design_rect)
		return true

	case Cmd_Pan_Zoom_Vector:
		if c.wheel_delta != 0 {
			vr := app_vector_rect_or_default(app)
			world_before: Vec2_f64
			if c.has_zoom_pos {
				world_before = vector_screen_to_mm(&app.vector_space, vr, c.zoom_pos)
			}
			app.vector_space.zoom = clamp_f32(app.vector_space.zoom * math.pow(f32(1.12), c.wheel_delta), 0.035, 250.0)
			if c.has_zoom_pos {
				world_after := vector_screen_to_mm(&app.vector_space, vr, c.zoom_pos)
				app.vector_space.pan_mm += world_after - world_before
			}
		}
		if c.dpan_px.x != 0 || c.dpan_px.y != 0 {
			inv_z := f64(1.0 / max(app.vector_space.zoom, 0.01))
			app.vector_space.pan_mm.x += f64(c.dpan_px.x) * inv_z
			app.vector_space.pan_mm.y += f64(c.dpan_px.y) * inv_z
		}
		return true

	case Cmd_Set_Font_Size:
		ui_set_font_size(&app.ui, app.ui.font_size + c.delta_px)
		return true

	case Cmd_Open_Palette:
		if c.kind == .None || (app.palette.kind == c.kind && c.kind == .Command) {
			app.palette.kind = .None
		} else {
			app.kb_insert.active = false
			app.palette.kind = c.kind
			app.palette.target_panel = (c.target_panel == PANEL_NULL) ? app.panels.focused : c.target_panel
			ui_text_input_clear(&app.palette.input)
			app.palette.sel_idx = 0
		}
		return true

	case Cmd_Begin_KB_Insert:
		target := (c.target_panel == PANEL_NULL) ? app.panels.focused : c.target_panel
		if !panel_is_leaf(app.panels, target) { target = panel_first_leaf(app.panels, app.panels.root) }
		app.palette.kind = .None
		app.kb_insert = KB_Insert_State{
			active       = true,
			view_kind    = c.view_kind,
			target_panel = target,
		}
		app_set_status(app, "Insert %s: h/Left j/Down k/Up l/Right | Enter: Tab | Esc: Cancel", view_kind_title(c.view_kind))
		return true

	case Cmd_Profiler:
		return profile_control(app, c)
	case Cmd_Diag_Dump:
		res := diag_write_manual_dump(c.out_path, c.include_minidump)
		if !res.ok {
			app_set_status(app, "Failed to write diagnostic dump")
			return false
		}
		rp := string(res.report_path[:res.report_path_len])
		app_set_last_export(app, rp)
		if res.minidump_written {
			app_set_status(app, "Diagnostic dump written: %s (+ .dmp)", filepath.base(rp))
		} else {
			app_set_status(app, "Diagnostic report written: %s", filepath.base(rp))
		}
		return true
	case Cmd_Render_PNG:
		frame := timer_start()
		profile_begin(&app.profiler, frame)
		w := c.width > 0 ? c.width : 1280
		h := c.height > 0 ? c.height : 720
		if !app.renderer.initialized {
			if !render_init_headless(&app.renderer, w, h, &app.ui.font) { return false }
			app.ui.font_dirty = false
		} else if app.renderer.width != w || app.renderer.height != h {
			render_resize(&app.renderer, w, h)
		}
		if app.ui.font_dirty {
			if !render_upload_font_atlas(&app.renderer, &app.ui.font) { return false }
			app.ui.font_dirty = false
		}
		vec_buf := app_vector_vertices(app)
		vec_dl := Vector_2D_Draw_List{verts = vec_buf, count = 0}
		headless_in := UI_Input{viewport_w = f32(w), viewport_h = f32(h), dt = 0.016}
		prev_snap_anim := app.ui.ui_anim_snap
		app.ui.ui_anim_snap = true
		defer app.ui.ui_anim_snap = prev_snap_anim
		k3_frame_begin(&app.k3, app.allocator)
		app_build_ui(app, headless_in, &vec_dl)
		vec_dl = Vector_2D_Draw_List{verts = app_vector_vertices(app)}
		k3_frame_begin(&app.k3, app.allocator)
		app_build_ui(app, headless_in, &vec_dl)

		if app.ui.font.unicode_dirty {
			if !render_upload_font_atlas(&app.renderer,&app.ui.font) { return false }
			app.ui.font.unicode_dirty = false
		}
		rp := app_build_render_params(app, &vec_dl, &app.ui.draw_list)
		app.renderer.profile.ui_ms = timer_elapsed_ms(frame)
		render_draw_frame(&app.renderer, &rp)
		if app.profiler.recording {
			app.last_frame_ms = timer_elapsed_ms(frame)
			profile_record(app, headless_in, vec_dl.reuse)
		}

		full_path := app_resolve_out_path(app, c.out_path)
		if dir := filepath.dir(full_path); len(dir) > 0 && dir != "." { _ = os.make_directory_all(dir) }
		if !render_save_png(&app.renderer, full_path, c.golden) { return false }
		app_set_last_export(app, full_path)
		app_set_status(app, "Rendered %dx%d PNG -> %s", w, h, full_path)
		return true

	case Cmd_Undo:
		if app.undo_cursor <= 0 || app.undo_cursor >= len(app.undo_stack) {
			app_set_status(app, "Nothing to undo")
			return false
		}
		if !app_restore_undo_entry(app, app.undo_cursor - 1) {
			app_set_status(app, "Undo failed")
			return false
		}
		app_set_status(app, "Undo (%d/%d)", app.undo_cursor + 1, len(app.undo_stack))
		return true

	case Cmd_Redo:
		if app.undo_cursor + 1 >= len(app.undo_stack) {
			app_set_status(app, "Nothing to redo")
			return false
		}
		if !app_restore_undo_entry(app, app.undo_cursor + 1) {
			app_set_status(app, "Redo failed")
			return false
		}
		app_set_status(app, "Redo (%d/%d)", app.undo_cursor + 1, len(app.undo_stack))
		return true

	case Cmd_New_Project:
		if app_is_loading(app) {
			app_set_status(app, "Background operation in progress")
			return false
		}
		if !app.headless && app_project_is_dirty(app) {
			if windows.MessageBoxW(windows.HWND(app.dialog_ctx),
				windows.L("Discard unsaved changes and start a new project?"),
				windows.L("New Project"), windows.MB_YESNO | windows.MB_DEFBUTTON2 | windows.MB_ICONWARNING) != windows.IDYES {
				return false
			}
		}
		app_publish_snapshot(app, nil, false)
		app_close_auto_diff_solver(app)
		app_clear_undo_history(app)
		vector_space_destroy(&app.vector_space)
		vector_space_init(&app.vector_space, app.allocator)
		version_store_destroy(&app.versions)
		version_store_init(&app.versions, app.allocator)
		app_set_project_path(app, "")
		app_set_last_file(app, "")
		app.last_export_len = 0
		app.camera = camera_default()
		app.eagle = {}
		app.selected_face = max(u32)
		app.hovered_face = max(u32)
		app.hovered_body = max(u32)
		app.outliner_vec_collapsed_len = 0
		app.draw = {layer = .Score, mode = 1, join = .Round}
		app.inspector_edit = {}
		app.font_menu_item = 0
		app.vec_transform_active = false
		app.vec_transform_rotating = false
		app.vec_transform_standalone_rot = false
		app.vec_transform_ephemeral = false
		app.vec_transform_mode = .Move
		app.vec_axis_lock = .None
		app.vec_snap = {}
		app.vec_align = {}
		app.vec_rot_align = {}
		app.vec_pattern = {}
		app_push_undo_snapshot(app, true)
		app.needs_redraw = true
		if app.headless { app_release_workspace(app) } else { app.release_workspace = true }
		app_set_status(app, "New project")
		return true

	case Cmd_Save_Project:
		return app_save_project(app, c)

	case Cmd_Load_Project:
		return app_load_project(app, c)

	case Cmd_Create_Version:
		lbl := (len(c.label) > 0) ? c.label : "Checkpoint"
		vid := app_create_version_entry(app, c.trigger, lbl)
		app_set_status(app, "Created version v%d (%s)", vid, lbl)
		return true

	case Cmd_Restore_Version:
		return app_restore_version(app, c)

	case Cmd_Delete_Version:
		if !version_store_delete(&app.versions, c.version_id) {
			return false
		}
		app_prune_unused_resources(app, true)
		app_set_status(app, "Deleted version v%d", c.version_id)
		return true
	}
	return false
}


app_send_flat :: proc(app: ^App_State, c: Cmd_Send_Flat) -> bool {
	snap := app_get_snapshot(app)
	if snap == nil { return false }
	model := &snap.model

	// Gather selected unique components (or fallback body tasks when no components exist)
	seen := make([]bool, len(model.components), context.temp_allocator)
	selected_comps := make([dynamic]u32, 0, 16, context.temp_allocator)
	fallback_tasks := make([dynamic]Send_Flat_Task, 0, 16, context.temp_allocator)
	has_comp_model := len(model.components) > 0 && len(snap.comp_analysis) == len(model.components)

	add_selected_body :: proc(
		model: ^BRP0_Model,
		has_comp_model: bool,
		bi: u32,
		pref_face: u32,
		seen: []bool,
		selected_comps: ^[dynamic]u32,
		fallback_tasks: ^[dynamic]Send_Flat_Task,
	) {
		if has_comp_model && int(bi) < len(model.bodies) {
			cidx := model.bodies[bi].component_idx
			if cidx != max(u32) && int(cidx) < len(model.components) {
				if seen[cidx] { return }
				seen[cidx] = true
				append(selected_comps, cidx)
				return
			}
		}
		fid := max(u32)
		if pref_face != max(u32) && int(pref_face) < len(model.faces) &&
			model.faces[pref_face].body_id == bi &&
			Surface_Type(model.faces[pref_face].surface_type) == .Plane {
			fid = pref_face
		} else if bf, ok_f := brep_best_planar_face_for_body(model, bi); ok_f {
			fid = bf
		}
		if fid != max(u32) {
			append(fallback_tasks, Send_Flat_Task{comp_idx = max(u32), body_id = bi, face_id = fid})
		}
	}

	limit := len(model.bodies)
	for bi in 0 ..< limit {
		if !app.selected_parts[bi] { continue }
		add_selected_body(model, has_comp_model, u32(bi), app.selected_face, seen, &selected_comps, &fallback_tasks)
	}
	if len(selected_comps) == 0 && len(fallback_tasks) == 0 && app.selected_face != max(u32) && int(app.selected_face) < len(model.faces) {
		f := model.faces[app.selected_face]
		if Surface_Type(f.surface_type) == .Plane {
			add_selected_body(model, has_comp_model, f.body_id, app.selected_face, seen, &selected_comps, &fallback_tasks)
		}
	}
	if len(selected_comps) == 0 && len(fallback_tasks) == 0 {
		app_set_status(app, "Send Flat: select part(s) first")
		return false
	}

	tasks := make([dynamic]Send_Flat_Task, 0, 16, context.temp_allocator)
	invalid_count := 0

	if len(selected_comps) > 0 {
		display := make([]u32, len(model.components), context.temp_allocator)
		// Sending a placed part again must keep the user's picked side.
		flipped := make([]bool,len(model.components),context.temp_allocator)
		for &it in app.vector_space.items {
			if it.kind != .Part || !it.flipped_side { continue }
			if ci := bom_component_id(&app.vector_space,&it,model); int(ci) < len(flipped) { flipped[ci] = true }
		}
		for ci in selected_comps { display[ci] = model.components[ci].flat_body_id }
		for ni := len(model.nodes)-1; ni >= 0; ni -= 1 {
			node := model.nodes[ni]
			if int(node.component_idx) < len(display) && node.display_body_id != max(u32) {
				display[node.component_idx] = node.display_body_id
			}
		}
		for ci in selected_comps {
			ca := snap.comp_analysis[ci]
			if !ca.lay_flattable {
				invalid_count += 1
				continue
			}
			seen[ci] = false
			append(&tasks, Send_Flat_Task{
				comp_idx = ci,
				body_id  = display[ci],
				face_id  = flipped[ci] ? ca.default_front_face : ca.default_back_face,
				flipped  = flipped[ci],
			})
		}
		if invalid_count > 0 && !c.skip_non_flat {
			app.flat_prompt = Flat_Prompt_State{
				marked_bodies = app.body_state[2*limit:3*limit],
				active        = true,
				valid_count   = len(tasks),
				invalid_count = invalid_count,
			}
			for b, bi in model.bodies {
				app.flat_prompt.marked_bodies[bi] = int(b.component_idx) < len(seen) && seen[b.component_idx] && !brep_body_is_flat_only(model, u32(bi))
			}
			app_set_status(app, "%d non-lay-flattable part(s) marked — proceed with %d valid?", invalid_count, len(tasks))
			return true
		}
	}
	for ft in fallback_tasks {
		append(&tasks, ft)
	}

	app.flat_prompt = Flat_Prompt_State{}
	if len(tasks) == 0 {
		app_set_status(app, "No lay-flattable parts in selection")
		return false
	}

	return app_dispatch_projection(app, snap, tasks[:])
}

app_dispatch_projection :: proc(app: ^App_State, snap: ^Render_Snapshot, tasks: []Send_Flat_Task) -> bool {
	if app_is_loading(app) || app.flat_job.snap != nil { return false }
	jd := &app.flat_job
	jd.snap = snap
	jd.tasks = make([]Send_Flat_Task, len(tasks), app.allocator)
	copy(jd.tasks, tasks)
	if !app.headless {
		app_set_status(app, "Projecting %d part(s)", len(tasks))
		if worker_pool_dispatch(&app.pool, Job_Request{kind = .Custom, proc_fn = spmd_project_parts_job, user_data = jd}) {
			return true
		}
		app_clear_flat_job(app)
		return false
	}
	defer app_clear_flat_job(app)
	lane_run_inline(spmd_project_parts_job, jd)
	return app_commit_flat_job(app)
}

app_hierarchy_select_step :: proc(app: ^App_State, c: Cmd_Hierarchy_Select_Step) -> bool {
	if c.in_vector || (app.w_select.active && app.w_select.in_vector) {
		vs := &app.vector_space
		if !app.w_select.active || !app.w_select.in_vector {
			app_w_select_begin_vector(app)
		}
		if c.expand {
			if vector_space_selected_count(vs) == 0 { return false }
			cur_step := Vec_Hier_Sel_Step{cur_parent_id = app.w_select.vec_cur_parent_id}
			for &it in vs.items {
				if it.selected && cur_step.count < MAX_VEC_W_SEL_IDS {
					cur_step.ids[cur_step.count] = it.id
					cur_step.count += 1
				}
			}

			expanded := false
			cur_idx := (app.w_select.vec_cur_parent_id != FLAT_ITEM_NONE) ? vector_space_find_by_id(vs, app.w_select.vec_cur_parent_id) : -1
			if cur_idx >= 0 && vs.items[cur_idx].parent_id != FLAT_ITEM_NONE {
				par_id := vs.items[cur_idx].parent_id
				if app.w_select.vec_stack_len < MAX_HIER_SEL_STACK {
					app.w_select.vec_stack[app.w_select.vec_stack_len] = cur_step
					app.w_select.vec_stack_len += 1
				}
				vector_space_clear_selection(vs)
				if pidx := vector_space_find_by_id(vs, par_id); pidx >= 0 && vs.items[pidx].kind != .Group {
					vs.items[pidx].selected = true
					vs.selected_item = par_id
				}
				for &it in vs.items {
					if it.kind != .Group && flat_item_is_descendant_of(vs, it.id, par_id) {
						it.selected = true
						if vs.selected_item == FLAT_ITEM_NONE { vs.selected_item = it.id }
					}
				}
				app.w_select.vec_cur_parent_id = par_id
				expanded = true
			} else {
				// Check if all selected Parts share one host_sheet_id and there are unselected Parts on it
				shared_sheet := FLAT_ITEM_NONE
				sheet_ok := false
				for &it in vs.items {
					if !it.selected { continue }
					if it.kind != .Part || it.host_sheet_id == FLAT_ITEM_NONE {
						sheet_ok = false
						break
					}
					if !sheet_ok {
						shared_sheet = it.host_sheet_id
						sheet_ok = true
					} else if it.host_sheet_id != shared_sheet {
						sheet_ok = false
						break
					}
				}
				if sheet_ok && shared_sheet != FLAT_ITEM_NONE {
					has_unselected_on_sheet := false
					for &it in vs.items {
						if it.kind == .Part && it.host_sheet_id == shared_sheet && !it.selected {
							has_unselected_on_sheet = true
							break
						}
					}
					if has_unselected_on_sheet {
						if app.w_select.vec_stack_len < MAX_HIER_SEL_STACK {
							app.w_select.vec_stack[app.w_select.vec_stack_len] = cur_step
							app.w_select.vec_stack_len += 1
						}
						vector_space_clear_selection(vs)
						for &it in vs.items {
							if it.kind == .Part && it.host_sheet_id == shared_sheet {
								it.selected = true
								if vs.selected_item == FLAT_ITEM_NONE { vs.selected_item = it.id }
							}
						}
						app.w_select.vec_cur_parent_id = FLAT_ITEM_NONE
						expanded = true
					}
				}
			}
			if !expanded {
				// Expand to all matching base kinds (or all Parts) if not already all selected
				any_kind := false
				for k in 0 ..< len(app.w_select.vec_base_kinds) {
					if app.w_select.vec_base_kinds[k] { any_kind = true; break }
				}
				all_sel := true
				for &it in vs.items {
					if it.kind == .Group { continue }
					if any_kind ? !app.w_select.vec_base_kinds[int(it.kind)] : (it.kind != .Part) { continue }
					if !it.selected {
						all_sel = false
						break
					}
				}
				if !all_sel {
					if app.w_select.vec_stack_len < MAX_HIER_SEL_STACK {
						app.w_select.vec_stack[app.w_select.vec_stack_len] = cur_step
						app.w_select.vec_stack_len += 1
					}
					vector_space_clear_selection(vs)
					for &it in vs.items {
						if it.kind == .Group { continue }
						if any_kind ? !app.w_select.vec_base_kinds[int(it.kind)] : (it.kind != .Part) { continue }
						it.selected = true
						if vs.selected_item == FLAT_ITEM_NONE { vs.selected_item = it.id }
					}
					app.w_select.vec_cur_parent_id = FLAT_ITEM_NONE
				}
			}
		} else {
			if app.w_select.vec_stack_len > 0 {
				app.w_select.vec_stack_len -= 1
				step := app.w_select.vec_stack[app.w_select.vec_stack_len]
				vector_space_clear_selection(vs)
				for si in 0 ..< step.count {
					if idx := vector_space_find_by_id(vs, step.ids[si]); idx >= 0 {
						vs.items[idx].selected = true
						if vs.selected_item == FLAT_ITEM_NONE { vs.selected_item = vs.items[idx].id }
					}
				}
				app.w_select.vec_cur_parent_id = step.cur_parent_id
			}
		}
		app_set_status(app, "Hierarchy select: %d flat item(s)", vector_space_selected_count(vs))
		return true
	}

	snap := app_get_snapshot(app)
	if snap == nil { return false }
	model := &snap.model
	if !app.w_select.active {
		app_w_select_begin(app)
	}
	if c.expand {
		if app_selected_part_count(app) == 0 { return false }
		if len(model.nodes) > 0 && app.w_select.cur_node != max(u32) && int(app.w_select.cur_node) < len(model.nodes) {
			if app.w_select.stack_len < MAX_HIER_SEL_STACK {
				app.w_select.stack[app.w_select.stack_len] = Hier_Sel_Step{
					selected = app_save_selection_row(app, 4 + app.w_select.stack_len),
					node_idx = app.w_select.cur_node,
				}
				app.w_select.stack_len += 1
			}
			parent := model.nodes[app.w_select.cur_node].parent_node
			if parent != max(u32) && int(parent) < len(model.nodes) {
				bodies := make([dynamic]u32, 0, 16, context.temp_allocator)
				app_collect_node_subtree_bodies(app, model, parent, true, &bodies)
				app_clear_part_selection(app)
				for bid in bodies { app.selected_parts[bid] = true }
				app.w_select.cur_node = parent
			} else {
				limit := len(model.bodies)
				for bi in 0 ..< limit {
					app.selected_parts[bi] = !app_is_body_hidden_in_design(app, u32(bi))
				}
				app.w_select.cur_node = max(u32)
			}
		} else {
			limit := len(model.bodies)
			all_vis_sel := true
			for bi in 0 ..< limit {
				if !app_is_body_hidden_in_design(app, u32(bi)) && !app.selected_parts[bi] {
					all_vis_sel = false
					break
				}
			}
			if !all_vis_sel {
				if app.w_select.stack_len < MAX_HIER_SEL_STACK {
					app.w_select.stack[app.w_select.stack_len] = Hier_Sel_Step{
						selected = app_save_selection_row(app, 4 + app.w_select.stack_len),
						node_idx = app.w_select.cur_node,
					}
					app.w_select.stack_len += 1
				}
				for bi in 0 ..< limit {
					app.selected_parts[bi] = !app_is_body_hidden_in_design(app, u32(bi))
				}
				app.w_select.cur_node = max(u32)
			}
		}
	} else {
		if app.w_select.stack_len > 0 {
			app.w_select.stack_len -= 1
			step := app.w_select.stack[app.w_select.stack_len]
			copy(app.selected_parts, step.selected)
			app.w_select.cur_node = step.node_idx
		}
	}
	app_update_selected_face_from_parts(app)
	app_set_status(app, "Hierarchy select: %d part(s)", app_selected_part_count(app))
	return true
}

app_set_flat_face :: proc(app: ^App_State, c: Cmd_Set_Flat_Face) -> bool {
	snap := app_get_snapshot(app)
	if snap == nil { return false }
	model,vs := &snap.model,&app.vector_space
	picked_back,valid := flat_pick_side(snap,c.face_id)
	if !valid {
		app_set_status(app,"Pick a broad face on either side of the sheet")
		return false
	}
	body := model.faces[c.face_id].body_id
	ci := int(model.bodies[body].component_idx)
	from_design := app.flat_face_select_active && app.flat_face_from_design
	if from_design && !app.selected_parts[body] { return false }
	idx := -1
	for &it,i in vs.items {
		if it.kind != .Part || it.detached || it.diff_kind == .Removed { continue }
		if c.item_id != FLAT_ITEM_NONE {
			if it.id != c.item_id { continue }
		} else if !from_design && !it.selected { continue }
		if it.source_body_id == body || (ci < len(model.components) && bom_component_id(vs,&it,model) == u32(ci)) {
			idx = i
			break
		}
	}
	if idx < 0 && (!from_design || c.item_id != FLAT_ITEM_NONE || ci >= len(model.components)) { return false }
	proj: Proj_Face_2D
	source := flat_owner_face(snap,c.face_id)
	flipped := false
	if ci < len(snap.comp_analysis) && snap.comp_analysis[ci].lay_flattable &&
	   (model.components[ci].flags & BRP0_COMP_FLAG_SHEET_METAL != 0 ||
	    source == snap.comp_analysis[ci].default_front_face || source == snap.comp_analysis[ci].default_back_face) {
		// The selected face supplies the cut contour. The projection basis
		// and Arrange markings belong to the opposite, upward-facing skin.
		flipped = !picked_back
		if 2*ci+int(flipped) >= len(snap.score_surfaces) { return false }
		proj = snap.score_surfaces[2*ci+int(flipped)].projection
		if len(proj.loops) == 0 { return false }
		source = proj.face_id
	} else {
		if idx < 0 { return false }
		err: Project_Error
		proj,err = project_planar_face(model,c.face_id,context.temp_allocator)
		if err != .None { return false }
	}
	if idx < 0 {
		// A 3D-only selection creates its first placement on the first valid pick.
		comp := model.components[ci]
		_ = vector_space_upsert_flat(vs,body,source,brep_component_name(model,ci),proj,false,
		                             u32(ci),brep_component_token(model,ci),comp.visible_qty,flipped,nil,snap)
	} else {
		id := proj_pool_intern(&vs.proj_pool,proj,snap)
		group := vs.items[idx].part_group_id
		for &it,i in vs.items {
			if it.kind != .Part || it.part_group_id != group || (group == 0 && i != idx) { continue }
			it.proj_id,it.source_face_id,it.flipped_side = id,source,flipped
			it.arrival_t = 1
		}
		vector_space_recompute_ids(vs)
	}
	app.selected_face = c.face_id
	if app.flat_face_select_active { app.flat_face_select_dirty = true }
	app_set_status(app,"Selected %s face down · Enter to finish · Esc to cancel",picked_back ? "back" : "front")
	return true
}

app_frame_linked_parts :: proc(app: ^App_State) {
	snap := app_get_snapshot(app)
	if snap == nil { return }
	model := &snap.model
	linked := make([]bool, len(model.bodies), context.temp_allocator)
	components := make([]bool, len(model.components), context.temp_allocator)
	for &it in app.vector_space.items {
		if it.kind != .Part || it.detached || it.diff_kind == .Removed { continue }
		if !it.selected && !flat_item_has_selected_group_ancestor(&app.vector_space, &it) { continue }
		if int(it.source_body_id) < len(linked) { linked[it.source_body_id] = true }
		if int(it.source_comp_idx) < len(components) { components[it.source_comp_idx] = true }
	}
	bounds: BBox_f64
	found := false
	for &body, i in model.bodies {
		ci := body.component_idx
		if !linked[i] && !(int(ci) < len(components) && components[ci]) { continue }
		b := BBox_f64{min = body.bbox_min, max = body.bbox_max}
		bounds = found ? bbox_union(bounds, b) : b
		found = true
	}
	if !found { return }

	// Fit the projected box within the central 60% of the Design pane.
	cam := &app.camera
	cam.target = Vec3((bounds.min + bounds.max) * 0.5)
	half := Vec3((bounds.max - bounds.min) * 0.5)
	right, up, _ := camera_basis(cam^)
	w, h: f32
	for k in 0 ..< 3 {
		w += math.abs(right[k]) * half[k]
		h += math.abs(up[k]) * half[k]
	}
	dr := app.ui.design_rect
	aspect := app.ui.has_design_rect ? max(rect_width(dr), 1) / max(rect_height(dr), 1) : f32(1)
	cam.distance = max(f32(1), max(w / aspect, h) / (0.60 * 0.42))
}

app_box_select :: proc(app: ^App_State, c: Cmd_Box_Select) -> bool {
	sel_box := rect_from_points(c.start_pos, c.end_pos)
	// Fusion style: Right->Left = crossing (intersecting); Left->Right = window (covered)
	crossing := c.end_pos.x < c.start_pos.x
	if c.in_vector {
		if !app.ui.has_vector_rect { return true }
		if app.draw.tool != .Nodes && !c.additive && !c.deselect {
			vector_space_clear_selection(&app.vector_space)
			app.inspector_edit.field = .None
		}
		vr := app.ui.vector_rect
		box := BBox2_f64{
			min = vector_screen_to_mm(&app.vector_space, vr, {sel_box.x0, sel_box.y0}),
			max = vector_screen_to_mm(&app.vector_space, vr, {sel_box.x1, sel_box.y1}),
		}
		if app.draw.tool == .Nodes {
			return draw_execute(app,{action=.Box,p=box.min,drag=box.max,additive=c.additive,subtract=c.deselect,crossing=crossing})
		}
		rotated := make(map[[2]u64]BBox2_f64, context.temp_allocator)
		hits := make([]bool, len(app.vector_space.items), context.temp_allocator)
		curve_hits := make([]bool, len(app.vector_space.curves), context.temp_allocator)
		// Only editable originals participate in box selection.
		if !app.draw.parts_only {
			for &ac, ci in app.vector_space.curves {
				if ac.group == 0 {
					curve_hits[ci] = draw_box_hit(art_to_draw(&ac), box, crossing)
				}
			}
		}
		warp_expand_hits(&app.vector_space, hits, curve_hits)
		for &it in app.vector_space.items {
			if it.kind == .Group { continue }
			matched := false
			if it.kind == .Part {
				old, current := flat_visible_projections(&it, app.diff.active, app.diff.mode)
				for id in ([2]u32{current, old}) {
					if id == PROJ_ID_NONE { continue }
					item := &it
					view: Flat_Item
					if id != it.proj_id {
						view = it
						view.proj_id = id
						item = &view
					}
					b, ok := flat_item_world_bbox_mm(&app.vector_space, item, &rotated)
					matched = ok && bbox_inside_mm(b, box)
					if crossing && !matched && ok && b.max.x >= box.min.x && b.max.y >= box.min.y && b.min.x <= box.max.x && b.min.y <= box.max.y {
						matched = part_contour_hit(&app.vector_space, item, box, false)
					}
					// Crossing needs any visible contour. Window needs every visible contour.
					if matched == crossing { break }
				}
			} else if it.kind == .Sheet && crossing {
				// Crossing box select tests Sheet perimeter edges only (never interior fill)
				corners := flat_item_world_corners_mm(&app.vector_space, &it)
				for k in 0 ..< 4 {
					if segment_intersects_rect(corners[k], corners[(k + 1) % 4], box) {
						matched = true
						break
					}
				}
			} else {
				matched = box_select_matches(sel_box, app_flat_item_screen_rect(&app.vector_space, vr, &it), crossing)
			}
			if matched {
				if c.deselect {
					it.selected = false
				} else {
					it.selected = true
					app.vector_space.selected_item = it.id
				}
			}
		}
		for &ac, ci in app.vector_space.curves {
			if !curve_hits[ci] { continue }
			if c.deselect {
				art_set_selected(&ac, false)
			} else {
				art_set_selected(&ac, true)
				app.vector_space.selected_item = ac.id
			}
		}
		if draw_selected(&app.vector_space) {
			art := draw_collect(&app.vector_space)
			path_expand(art[:],!c.deselect)
			draw_commit(&app.vector_space,art[:])
		}
		if c.deselect {
			sel_still_valid := false
			fallback_id := FLAT_ITEM_NONE
			for &it in app.vector_space.items {
				if !it.selected { continue }
				if it.id == app.vector_space.selected_item { sel_still_valid = true }
				fallback_id = it.id
			}
			for &ac in app.vector_space.curves {
				if !art_selected(&ac) { continue }
				if ac.id == app.vector_space.selected_item { sel_still_valid = true }
				fallback_id = ac.id
			}
			if !sel_still_valid {
				app.vector_space.selected_item = fallback_id
			}
		}
		app_set_status(app, "Selected %d item(s)", vector_space_selected_count(&app.vector_space))
		app_frame_linked_parts(app)
	} else {
		snap := app_get_snapshot(app)
		if snap == nil || !app.ui.has_design_rect { return true }
		dr := app.ui.design_rect
		if app.studio == .Instructions {
			r := &app.renderer
			if !r.initialized && (!app.headless || !render_init_headless(r,1,1)) { return false }
			p := app_build_render_params(app,nil,nil)
			hits := make([]u8,len(snap.model.bodies),context.temp_allocator)
			if !render_step_box(r,&p,sel_box,crossing,hits) {
				app_set_status(app,"Unable to read Step 3D selection")
				return false
			}
			if !c.additive && !c.deselect { app_clear_part_selection(app) }
			for mask,bi in hits {
				if mask == 1 || crossing && mask == 3 { app.selected_parts[bi] = !c.deselect }
			}
		} else {
			if !c.additive && !c.deselect { app_clear_part_selection(app) }
			vp, _, _, _ := camera_view_proj(app.camera, max(f32(1), rect_width(dr)) / max(f32(1), rect_height(dr)))
			for body,bi in snap.model.bodies {
				if app_is_body_hidden_in_design(app, u32(bi)) { continue }
				if box_select_matches(sel_box, app_body_screen_rect(vp, dr, body), crossing) {
					app.selected_parts[bi] = !c.deselect
				}
			}
		}
		app_set_status(app, "Selected %d part(s)", app_selected_part_count(app))
	}
	return true
}

app_resolve_diff_relink :: proc(app: ^App_State, c: Cmd_Resolve_Diff_Relink) -> bool {
	snap := app_get_snapshot(app)
	if !app.diff.active || snap == nil { return false }
	idx := (c.change_idx >= 0) ? c.change_idx : app.diff.active_change
	if idx < 0 || idx >= len(app.diff.changes) { return false }
	ch := &app.diff.changes[idx]
	if ch.part_group_id == 0 { return false }

	model := &snap.model
	t_comp := c.target_comp_idx
	t_body := c.target_body_id
	if t_comp != max(u32) {
		if int(t_comp) >= len(model.components) { return false }
		if int(t_comp) < len(snap.comp_analysis) && !snap.comp_analysis[t_comp].lay_flattable {
			app_set_status(app, "Target part is not lay-flattable")
			return false
		}
		if t_body == max(u32) {
			if dbi := brep_component_first_display_body(model, int(t_comp)); dbi >= 0 {
				t_body = u32(dbi)
			}
		}
	} else if t_body != max(u32) {
		if int(t_body) >= len(model.bodies) || brep_body_is_flat_only(model, t_body) { return false }
		if model.bodies[t_body].component_idx != max(u32) {
			t_comp = model.bodies[t_body].component_idx
			if int(t_comp) < len(snap.comp_analysis) && !snap.comp_analysis[t_comp].lay_flattable {
				app_set_status(app, "Target part is not lay-flattable")
				return false
			}
		}
	} else {
		return false
	}

	// Project target flat using first instance's flipped_side preference
	flipped := false
	for &it in app.vector_space.items {
		if it.kind == .Part && it.part_group_id == ch.part_group_id {
			flipped = it.flipped_side
			break
		}
	}
	new_proj: Proj_Face_2D
	perr := Project_Error.Face_Not_Planar
	t_name := ""
	t_tok := ""
	t_qty := u32(1)
	t_bbox := model.bbox
	if t_comp != max(u32) && int(t_comp) < len(snap.comp_analysis) && snap.comp_analysis[t_comp].lay_flattable {
		new_proj, perr = project_component_flat(model, int(t_comp), snap.comp_analysis[t_comp], flipped, context.temp_allocator)
		t_name = brep_component_name(model, int(t_comp))
		t_tok = brep_component_token(model, int(t_comp))
		t_qty = max(model.components[t_comp].visible_qty, u32(1))
		if t_body != max(u32) && int(t_body) < len(model.bodies) {
			t_bbox = {min = model.bodies[t_body].bbox_min, max = model.bodies[t_body].bbox_max}
		}
	} else if t_body != max(u32) {
		if fid, ok_f := brep_best_planar_face_for_body(model, t_body); ok_f {
			new_proj, perr = project_planar_face(model, fid, context.temp_allocator)
		}
		t_name = brep_body_name(model, int(t_body))
		t_bbox = {min = model.bodies[t_body].bbox_min, max = model.bodies[t_body].bbox_max}
	}
	if perr != .None { return false }

	// Check geometric equivalence against existing vector (preserving placement!)
	geom_identical := false
	old_w, old_h := f64(0), f64(0)
	for &it in app.vector_space.items {
		if it.kind == .Part && it.part_group_id == ch.part_group_id {
			osz := flat_item_local_size_mm(&app.vector_space, &it)
			old_w = osz.x
			old_h = osz.y
			geom_identical = proj_pool_equals_proj(&app.vector_space.proj_pool, effect_source(&app.vector_space,it.proj_id), &new_proj)
			break
		}
	}
	new_w := new_proj.bbox.max.x - new_proj.bbox.min.x
	new_h := new_proj.bbox.max.y - new_proj.bbox.min.y
	if !geom_identical && math.abs(new_w - new_h) > 1.0 &&
	   math.abs(new_w - old_h) + math.abs(new_h - old_w) + 1.0 < math.abs(new_w - old_w) + math.abs(new_h - old_h) {
		proj_face_rotate_90_cw_2d(&new_proj)
		new_w = new_proj.bbox.max.x - new_proj.bbox.min.x
		new_h = new_proj.bbox.max.y - new_proj.bbox.min.y
		for &it in app.vector_space.items {
			if it.kind == .Part && it.part_group_id == ch.part_group_id {
				geom_identical = proj_pool_equals_proj(&app.vector_space.proj_pool, effect_source(&app.vector_space,it.proj_id), &new_proj)
				break
			}
		}
	}

	t_tok_id := str_pool_intern(&app.vector_space.str_pool, t_tok)
	t_name_id := str_pool_intern(&app.vector_space.str_pool, t_name)
	pend_pid := geom_identical ? PROJ_ID_NONE : proj_pool_intern(&app.vector_space.proj_pool, new_proj,snap)
	for &it in app.vector_space.items {
		if it.kind != .Part || it.part_group_id != ch.part_group_id { continue }
		it.token_str_id = t_tok_id
		it.name_str_id = t_name_id
		it.source_comp_idx = t_comp
		it.source_body_id = t_body
		it.source_face_id = new_proj.face_id
		it.detached = false
		if geom_identical {
			it.pending_proj_id = PROJ_ID_NONE
			it.qty = t_qty
			it.diff_kind = .Unchanged
			it.stale = false
			it.delta_w_mm = 0
			it.delta_h_mm = 0
		} else {
			it.pending_proj_id = pend_pid
			it.diff_kind = .Modified
			it.stale = true
			it.delta_w_mm = new_w - old_w
			it.delta_h_mm = new_h - old_h
		}
	}
	vector_space_recompute_ids(&app.vector_space)

	// Auto-resolve any matching Added_Part entry so the user isn't prompted twice
	for &ach, ai in app.diff.changes {
		if ai == idx { continue }
		if ach.conflict == .Added_Part &&
		   ((t_comp != max(u32) && ach.curr_comp_idx == t_comp) || (t_comp == max(u32) && ach.curr_body_id == t_body)) {
			ach.resolution = .Relinked
			app_diff_clear_body_flags_for_change(app, ach)
		}
	}

	app.diff.relink_active = false
	app.diff.relink_pick_3d = false
	app.diff.relink_change_idx = -1
	app.diff.relink_hover_comp = max(u32)
	app.diff.relink_hover_body = max(u32)

	if geom_identical {
		ch.resolution = .Relinked
		ch.relinked_comp_idx = t_comp
		app_diff_clear_body_flags_for_change(app, ch^)
		diff_recompute_counts(&app.diff)
		app_set_status(app, "Re-linked '%s' -> '%s' (identical shape)", ch.name, t_name)
		if nxt := diff_find_next_unresolved(&app.diff, idx, 1); nxt >= 0 {
			app_focus_diff_change(app, nxt)
		}
	} else {
		ch_alloc := app.diff.changes.allocator
		if len(ch.name) > 0 { delete(ch.name, ch_alloc) }
		if len(ch.component_token) > 0 { delete(ch.component_token, ch_alloc) }
		ch.name = strings.clone(t_name, ch_alloc)
		ch.component_token = len(t_tok) > 0 ? strings.clone(t_tok, ch_alloc) : ""
		ch.kind = .Modified
		ch.conflict = .Geometry_Changed
		ch.resolution = .Pending
		ch.reasons = {.Dimensions, .Features}
		ch.curr_comp_idx = t_comp
		ch.curr_body_id = t_body
		ch.relinked_comp_idx = t_comp
		ch.new_qty = t_qty
		ch.delta_w_mm = new_w - old_w
		ch.delta_h_mm = new_h - old_h
		ch.bbox = bbox_union(ch.bbox, t_bbox)
		if t_body != max(u32) && int(t_body) < len(app.diff.curr_body_diff) {
			app.diff.curr_body_diff[t_body] = .Modified
		}
		diff_recompute_counts(&app.diff)
		app_focus_diff_change(app, idx)
		app_set_status(app, "Re-linked to '%s' — review geometry diff", t_name)
	}
	return true
}
