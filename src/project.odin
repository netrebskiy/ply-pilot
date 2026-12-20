package main

import "base:intrinsics"
import "core:fmt"
import "core:io"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:time"
import "core:sys/windows"

// A project owns a single immutable view. Allow atomic replacement while
// readers still refer to the original file, but never allow in-place writes.
Project_View :: struct {
	data: []u8,
	mapping: windows.HANDLE,
}

project_map :: proc(path: string) -> (view: Project_View) {
	name := windows.utf8_to_wstring(path, context.temp_allocator)
	f := windows.CreateFileW(name, windows.GENERIC_READ, windows.FILE_SHARE_READ | windows.FILE_SHARE_DELETE,
	                        nil, windows.OPEN_EXISTING, windows.FILE_ATTRIBUTE_NORMAL, nil)
	if f == windows.INVALID_HANDLE_VALUE { return {} }
	defer windows.CloseHandle(f)
	size: windows.LARGE_INTEGER
	if !windows.GetFileSizeEx(f, &size) || size <= 0 { return {} }
	m := windows.CreateFileMappingW(f, nil, windows.PAGE_READONLY, 0, 0, nil)
	if m == nil { return {} }
	defer { if view.mapping == nil { windows.CloseHandle(m) } }
	data := ([^]u8)(windows.MapViewOfFile(m, windows.FILE_MAP_READ, 0, 0, 0))
	if data == nil { return {} }
	view = {data[:int(size)], m}
	return
}

project_unmap :: proc(view: Project_View) {
	if view.data != nil { windows.UnmapViewOfFile(raw_data(view.data)) }
	if view.mapping != nil { windows.CloseHandle(view.mapping) }
}

portable_directory :: proc(exe_dir: string) -> bool {
	if len(exe_dir) == 0 { return false }
	marker, err := filepath.join({exe_dir, "portable.ini"}, context.temp_allocator)
	return err == nil && os.is_file(marker)
}

app_last_project_config_path :: proc(allocator := context.temp_allocator) -> (path: string, ok: bool) {
	exe_dir, _ := os.get_executable_directory(context.temp_allocator)
	return last_project_path(exe_dir, os.get_env("APPDATA", context.temp_allocator), allocator)
}

last_project_path :: proc(exe_dir, appdata: string, allocator := context.temp_allocator) -> (path: string, ok: bool) {
	base, folder := appdata, "PlyPilot"
	if portable_directory(exe_dir) { base, folder = exe_dir, "settings" }
	if len(base) == 0 { return "", false }
	out, err := filepath.join({base, folder, "last_project.txt"}, allocator)
	return out, err == nil
}

app_save_last_project_path :: proc(path: string) {
	if len(path) == 0 { return }
	cfg_path, ok := app_last_project_config_path(context.temp_allocator)
	if !ok { return }
	if dir := filepath.dir(cfg_path); len(dir) > 0 {
		_ = os.make_directory_all(dir)
	}
	_ = os.write_entire_file(cfg_path, transmute([]u8)path)
}

app_load_last_project_path :: proc(allocator := context.temp_allocator) -> (path: string, ok: bool) {
	cfg_path, ok_cfg := app_last_project_config_path(context.temp_allocator)
	if !ok_cfg || !os.is_file(cfg_path) {
		return "", false
	}
	raw, rerr := os.read_entire_file(cfg_path, context.temp_allocator)
	if rerr != nil || len(raw) == 0 {
		return "", false
	}
	trimmed := strings.trim_space(string(raw))
	if len(trimmed) == 0 || !os.is_file(trimmed) {
		return "", false
	}
	f, oerr := os.open(trimmed)
	if oerr != nil {
		return "", false
	}
	defer os.close(f)
	hdr: [4]u8
	n, _ := os.read(f, hdr[:])
	if n != 4 || (cast(^u32)&hdr[0])^ != PLYP_MAGIC {
		return "", false
	}
	return strings.clone(trimmed, allocator), true
}

app_set_project_path :: proc(app: ^App_State, path: string) {
	n := min(len(path), len(app.project_path))
	if n > 0 { mem.copy(&app.project_path[0], raw_data(path), n) }
	app.project_path_len = n
	diag_set_active_project(path)
}

app_get_project_path :: proc(app: ^App_State) -> string {
	return string(app.project_path[:app.project_path_len])
}

app_project_is_dirty :: proc(app: ^App_State) -> bool {
	if app.undo_cursor < 0 || app.undo_cursor >= len(app.undo_stack) { return false }
	return app.undo_stack[app.undo_cursor].gen != app.saved_entry_gen
}

app_find_brep_blob :: proc(app: ^App_State, id: u32) -> ^BRep_Blob_Entry {
	if id == 0 { return nil }
	for &b in app.brep_blobs {
		if b.id == id { return &b }
	}
	return nil
}

app_register_brep_blob :: proc(app: ^App_State, raw: []u8, label: string) -> u32 {
	if len(raw) == 0 { return 0 }
	h := hash_bytes_simd(raw)
	for b in app.brep_blobs {
		if b.hash == h && len(b.bytes) == len(raw) && mem.compare(b.bytes, raw) == 0 {
			return b.id
		}
	}
	buf, aerr := mem.alloc_bytes(len(raw), 8, app.allocator)
	if aerr != .None { return 0 }
	mem.copy(raw_data(buf), raw_data(raw), len(raw))
	app.next_blob_id += 1
	id := app.next_blob_id
	append(&app.brep_blobs, BRep_Blob_Entry{
		id    = id,
		hash  = h,
		label = strings.clone(label, app.allocator),
		bytes = buf,
	})
	return id
}

app_prune_unused_resources :: proc(app: ^App_State, compact_proj_always := false) {
	// Never free blobs or compact pools while an async worker reads zero-copy blob slices
	if app.async_save.in_flight || app.async_load.in_flight || app.export_job.in_flight {
		return
	}

	// 1. Prune unused B-rep blobs (referenced by live state, Undo_Stack, or Version_Store)
	for i := len(app.brep_blobs) - 1; i >= 0; i -= 1 {
		id := app.brep_blobs[i].id
		used := (id == app.curr_blob_id || id == app.prev_blob_id) || version_store_uses_blob(&app.versions, id)
		if !used {
			for u in app.undo_stack {
				if u.curr_blob_id == id || u.prev_blob_id == id {
					used = true
					break
				}
			}
		}
		if !used {
			if len(app.brep_blobs[i].label) > 0 { delete(app.brep_blobs[i].label, app.allocator) }
			if !app.brep_blobs[i].mapped && len(app.brep_blobs[i].bytes) > 0 { mem.free(raw_data(app.brep_blobs[i].bytes), app.allocator) }
			ordered_remove(&app.brep_blobs, i)
		}
	}

	// 2. Prune unreferenced projections in Proj_Pool (SIMD scan over live, undo, and Version_Store refs)
	pp := &app.vector_space.proj_pool
	n_proj := len(pp.ids)
	if n_proj > 0 {
		marks := make([]u8, n_proj, context.temp_allocator)
		mark_id :: proc(pp: ^Proj_Pool, marks: []u8, pid: u32) {
			if pid == PROJ_ID_NONE || int(pid) >= len(pp.id_to_slot) { return }
			slot := int(pp.id_to_slot[pid])
			if slot >= 0 && slot < len(marks) {
				marks[slot] = 1
			}
		}

		for it in app.vector_space.items {
			if it.kind == .Part {
				mark_id(pp, marks, it.proj_id)
				mark_id(pp, marks, it.prev_proj_id)
				mark_id(pp, marks, it.pending_proj_id)
			}
		}
		for u in app.undo_stack {
			for it in u.items {
				mark_id(pp, marks, it.proj_id)
				mark_id(pp, marks, it.prev_proj_id)
				mark_id(pp, marks, it.pending_proj_id)
			}
			for d in u.deltas {
				mark_id(pp, marks, d.before.proj_id)
				mark_id(pp, marks, d.before.prev_proj_id)
				mark_id(pp, marks, d.before.pending_proj_id)
				mark_id(pp, marks, d.after.proj_id)
				mark_id(pp, marks, d.after.prev_proj_id)
				mark_id(pp, marks, d.after.pending_proj_id)
			}
		}
		version_store_mark_proj_refs(&app.versions, pp.id_to_slot[:], marks)
		effect_mark_sources(app,marks)

		dead_cnt := 0
		for m in marks {
			if m == 0 { dead_cnt += 1 }
		}
		if dead_cnt > 0 && (compact_proj_always || dead_cnt >= 32 || dead_cnt * 2 >= n_proj) {
			proj_pool_compact(pp, marks)
		}
	}
}

app_clear_undo_history :: proc(app: ^App_State) {
	for &u in app.undo_stack {
		undo_entry_destroy(&u, app.allocator)
	}
	clear(&app.undo_stack)
	clear(&app.pending_undo_deltas)
	app.undo_cursor = -1
	app.saved_entry_gen = 0
	for b in app.brep_blobs {
		if len(b.label) > 0 { delete(b.label, app.allocator) }
		if !b.mapped && len(b.bytes) > 0 { mem.free(raw_data(b.bytes), app.allocator) }
	}
	clear(&app.brep_blobs)
	project_unmap(app.project_view)
	app.project_view = {}
	app.next_blob_id = 0
	app.curr_blob_id = 0
	app.prev_blob_id = 0
}

app_capture_version_meta :: proc(app: ^App_State) -> Version_Meta {
	last_str := string(app.last_file_path[:app.last_file_len])
	meta := Version_Meta{
		pan_mm             = app.vector_space.pan_mm,
		camera             = pack_orbit_camera(app.camera),
		selected_face      = app.selected_face,
		next_item_id       = app.vector_space.next_item_id,
		next_part_group_id = app.vector_space.next_part_group_id,
		selected_item      = app.vector_space.selected_item,
		last_file_str_id   = str_pool_intern(&app.vector_space.str_pool, last_str),
		zoom               = app.vector_space.zoom,
		diff_active        = app.diff.active ? 1 : 0,
		diff_mode          = u8(app.diff.mode),
		flags              = {.Has_Hidden},
	}
	if app.show_all_joints { meta.flags += {.Show_All_Joints} }
	// PLYP2 keeps small masks inline. Large masks use the existing length-prefixed byte pool.
	stride := (len(app.selected_parts) + 7) / 8
	masks: []u8
	sel, hidden := meta.selected_bits[:], meta.hidden_bits[:]
	if stride > len(sel) || app.vector_space.effect_id != 0 || app.instr.next_id != 0 || len(app.instr.objects) != 0 || len(app.instr.overrides) != 0 || app.instr.draft_camera.distance > 0 {
		masks = make([]u8, 2*stride, context.temp_allocator)
		sel, hidden = masks[:stride], masks[stride:]
		meta.external_masks = 1
	}
	for i in 0 ..< len(app.selected_parts) {
		if app.selected_parts[i] { sel[i >> 3] |= u8(1) << u8(i & 7) }
		if app.hidden_parts[i] { hidden[i >> 3] |= u8(1) << u8(i & 7) }
	}
	if meta.external_masks != 0 {
		id := str_pool_intern(&app.vector_space.str_pool, string(masks))
		mem.copy(&meta.selected_bits[0], &id, size_of(id))
		// External masks leave the remaining inline bytes free for extensions.
		if app.vector_space.effect_id != 0 {
			meta.external_masks = 2
			mem.copy(&meta.selected_bits[4],&app.vector_space.effect_id,4)
		}
	}
	instr_capture(app,&meta)
	return meta
}

app_apply_version_meta :: proc(app: ^App_State, saved: Version_Meta, has_prev_snap: bool, restore_camera: bool = true,prepared_layer: ^Proj_Layer = nil) {
	editing := app.restoring_undo && app.draw.tool != .Off
	app.draw = {layer = .Score, mode = 1,join=app.draw.join,tool=editing ? .Nodes : .Off}
	app.vector_space.warp = {}
	if prepared_layer != nil { app.draw.layer = prepared_layer^ }
	else { for &c in app.vector_space.curves { app.draw.layer = c.layer } }
	meta := saved
	instr_restore(app,&meta)
	app.vector_space.effect_id = effect_meta_id(saved)
	app.show_all_joints = .Show_All_Joints in meta.flags
	app.fx = {}
	app.selected_face = meta.selected_face
	sel, hidden := meta.selected_bits[:], meta.hidden_bits[:]
	if meta.external_masks != 0 {
		id: u32
		mem.copy(&id, &meta.selected_bits[0], size_of(id))
		masks := transmute([]u8)str_pool_get(&app.vector_space.str_pool, id)
		sel, hidden = masks[:len(masks)/2], masks[len(masks)/2:]
	}
	for i in 0 ..< len(app.selected_parts) {
		app.selected_parts[i] = i >> 3 < len(sel) && (sel[i >> 3] & (u8(1) << u8(i & 7))) != 0
		if .Has_Hidden in meta.flags {
			app.hidden_parts[i] = i >> 3 < len(hidden) && (hidden[i >> 3] & (u8(1) << u8(i & 7))) != 0
		}
	}
	if restore_camera {
		app.camera = unpack_orbit_camera(meta.camera)
		app.vector_space.pan_mm = meta.pan_mm
		app.vector_space.zoom = meta.zoom
	}
	app_set_last_file(app, str_pool_get(&app.vector_space.str_pool, meta.last_file_str_id))
	app.vector_space.next_item_id = meta.next_item_id
	// Earlier drawing records were numbered outside the item allocator.
	if prepared_layer == nil {
		for it in app.vector_space.items { app.vector_space.next_item_id = max(app.vector_space.next_item_id,it.id) }
		for &c in app.vector_space.curves { app.vector_space.next_item_id = max(app.vector_space.next_item_id,c.id) }
	}
	app.vector_space.next_part_group_id = meta.next_part_group_id
	app.vector_space.selected_item = meta.selected_item
	app.vector_space.hovered_item = FLAT_ITEM_NONE
	app.diff.mode = Diff_Mode(meta.diff_mode)
	app.diff.active = has_prev_snap ? (meta.diff_active != 0) : false
	if .Has_Hidden not_in meta.flags {
		app_sync_hidden_to_laid(app)
	}
}

app_create_version_entry :: proc(app: ^App_State, trigger: Version_Trigger, label: string) -> u32 {
	meta := app_capture_version_meta(app)
	ts := app.headless ? i64(0) : time.time_to_unix(time.now())
	return version_store_append(
		&app.versions,
		&app.vector_space,
		meta,
		app.curr_blob_id,
		app.prev_blob_id,
		trigger,
		label,
		ts,
	)
}

app_pack_live_items :: proc(vs: ^Vector_Space_State, allocator := context.allocator) -> []Packed_Flat_Item {
	n := len(vs.items)
	if n == 0 {
		return nil
	}
	out := make([]Packed_Flat_Item, n, allocator)
	for i in 0 ..< n {
		out[i] = pack_workspace_item(vs, i)
	}
	return out
}

// General changes use up to two runs. A node gesture also knows the
// exact slots, even when several selected endpoints are far apart.
// Hot pose/property edits store O(K) bidirectional deltas.
undo_apply_patch :: proc(dst: []Packed_Flat_Item, change: ^Undo_Entry) {
	if len(change.deltas) != 0 {
		for d in change.deltas { dst[d.slot] = d.after }
		return
	}
	if len(change.slots) != 0 {
		for slot,i in change.slots {
			if len(change.art.edges) != 0 { art_patch_item(&dst[slot],&change.art,i) }
			else { dst[slot] = change.items[i] }
		}
		return
	}
	copy(dst[change.first:], change.items[:change.split])
	copy(dst[change.first+change.split+change.gap:], change.items[change.split:])
}

apply_packed_item_in_place :: proc(vs: ^Vector_Space_State, slot: int, p: Packed_Flat_Item) -> bool {
	if p.kind == PACKED_ART {
		ci := slot - len(vs.items)
		if ci < 0 || ci >= len(vs.curves) { return false }
		item := p
		item.flags &= 1
		if !draw_record_valid(item) { return false }
		parent := item.parent_id != 0 ? item.parent_id : FLAT_ITEM_NONE
		vs.curves[ci] = art_from_draw(vs,draw_unpack(item), item.id, parent,{item.source_comp_idx,item.token_str_id})
		return true
	}
	if p.kind == PACKED_OVERLAY || slot < 0 || slot >= len(vs.items) { return false }
	// Local edits preserve topology, numbering and the current spatial host.
	it := &vs.items[slot]
	restored := unpack_flat_item(p)
	restored.computed_id,restored.host_sheet_id = it.computed_id,it.host_sheet_id
	restored.overhang_warn,restored.arrival_t = it.overhang_warn,it.arrival_t
	restored.warp_first = it.warp_first
	it^ = restored
	return true
}

app_undo_items :: proc(app: ^App_State, index: int) -> []Packed_Flat_Item {
	base := index
	for app.undo_stack[base].patch { base -= 1 }
	items := app.undo_stack[base].items
	if base == index { return items }
	out := make([]Packed_Flat_Item, app.undo_stack[index].item_count, context.temp_allocator)
	copy(out, items)
	for &change in app.undo_stack[base+1:index+1] {
		undo_apply_patch(out, &change)
	}
	return out
}

UNDO_DELTA_MAX_SLOTS :: 4096

app_undo_delta_limit :: proc(total: int) -> int {
	if total <= 1 { return 0 }
	if total <= 64 { return total - 1 }
	return min(UNDO_DELTA_MAX_SLOTS, total / 2)
}

// Keep transient edit targets in undo records only. Project files use bit 0.
pack_undo_item :: proc(vs: ^Vector_Space_State,i: int) -> Packed_Flat_Item {
	p := pack_workspace_item(vs,i)
	if p.kind == PACKED_ART { p.flags |= vs.curves[i - len(vs.items)].targets << 1 }
	return p
}

app_push_undo_snapshot :: proc(app: ^App_State, set_as_clean_baseline := false,baseline: []Packed_Flat_Item = nil,pose: [2]int = {},node_edit := false) {
	defer clear(&app.pending_undo_deltas)
	// Discard redo tail if branching from an earlier history point
	prune := len(app.undo_stack) >= MAX_UNDO_ENTRIES && len(app.undo_stack[1].slots) == 0 && len(app.undo_stack[1].deltas) == 0
	if app.undo_cursor + 1 < len(app.undo_stack) {
		for i := app.undo_cursor + 1; i < len(app.undo_stack); i += 1 {
			if len(app.undo_stack[i].slots) == 0 && len(app.undo_stack[i].deltas) == 0 { prune = true }
			undo_entry_destroy(&app.undo_stack[i], app.allocator)
		}
		resize(&app.undo_stack, app.undo_cursor + 1)
	}

	meta := app_capture_version_meta(app)
	app.next_undo_gen += 1
	n := vector_space_total_count(&app.vector_space)
	first, end := 0, n
	gap_start, gap_end := 0, 0
	// O(K) bidirectional delta fast path for hot pose/property edits.
	use_deltas := len(app.pending_undo_deltas) > 0 && !set_as_clean_baseline && baseline == nil &&
	              app.undo_synced && app.undo_cursor >= 0 && app.undo_stack[app.undo_cursor].item_count == n &&
	              app.vector_space.undo_selection.y == 0 && len(app.vector_space.undo_slots) == 0 &&
	              app.next_undo_gen % 16 != 0 && len(app.pending_undo_deltas) < n
	if use_deltas {
		for d in app.pending_undo_deltas {
			if d.slot < 0 || d.slot >= n { use_deltas = false; break }
		}
	}
	// A selection made since the previous edit has no undo entry of its own.
	// Save just those slots plus the transaction, without scanning the gap.
	vs := &app.vector_space
	sparse := !use_deltas && len(app.pending_undo_deltas) > 0 && app.undo_synced &&
	          !set_as_clean_baseline && baseline == nil && app.undo_cursor >= 0 &&
	          app.undo_stack[app.undo_cursor].item_count == n && app.next_undo_gen % 16 != 0 &&
	          len(vs.undo_slots) > 0 && vs.undo_selection.y <= n
	if sparse {
		for d in app.pending_undo_deltas { vector_note_selection(vs,d.slot) }
	}
	// Pose commands know their complete write range. The bounded history
	// already folds deltas into the oldest checkpoint when it evicts one.
	local := !use_deltas && pose.y > pose.x && app.undo_synced && app.undo_revision+1 == app.vector_space.revision &&
	         app.undo_cursor >= 0 && app.undo_stack[app.undo_cursor].item_count == n
	slots: []int
	deltas: []Undo_Delta_Slot
	if use_deltas {
		deltas = make([]Undo_Delta_Slot, len(app.pending_undo_deltas), app.allocator)
		copy(deltas, app.pending_undo_deltas[:])
		first, end = 0, 0
	} else if sparse || local && node_edit && len(app.vector_space.undo_slots) != 0 {
		// Node edits record each changed curve alongside pending selection changes.
		changed := draw_unique_slots(vs.undo_slots[:])
		if changed[len(changed)-1] < n {
			slots = make([]int,len(changed),app.allocator)
			copy(slots,changed)
			first,end = slots[0],slots[len(slots)-1]+1
		}
	} else if local {
		first,end = pose.x,pose.y
		// Selection has no separate undo entry. Include it in the next edit,
		// without packing a large untouched gap between selection and pose.
		if s := app.vector_space.undo_selection; s.y > 0 && s.y <= n {
			if s.y < first { gap_start,gap_end = s.y,first }
			if end < s.x { gap_start,gap_end = end,s.x }
			first,end = min(first,s.x),max(end,s.y)
		}
	} else if app.undo_cursor >= 0 && n > 0 && app.next_undo_gen % 16 != 0 {
		prev := app_undo_items(app, app.undo_cursor)
		if len(prev) <= n {
			for first < len(prev) && pack_undo_item(&app.vector_space, first) == prev[first] { first += 1 }
			for end > first && len(prev) == n && pack_undo_item(&app.vector_space, end-1) == prev[end-1] { end -= 1 }
			// Probe the midpoint only for large spans. Dense edits pay one
			// comparison, distant edits skip packing the intervening run.
			if len(prev) == n && end-first >= 64 {
				gap_start = first + (end-first)/2
				gap_end = gap_start
				for gap_end < end && pack_undo_item(&app.vector_space, gap_end) == prev[gap_end] { gap_end += 1 }
				if gap_end > gap_start {
					for gap_start > first && pack_undo_item(&app.vector_space, gap_start-1) == prev[gap_start-1] { gap_start -= 1 }
				}
			}
		}
	}
	gap := gap_end-gap_start
	split := gap > 0 ? gap_start-first : end-first
	art: Art_History
	if !sparse && len(slots) > 0 && app.draw.position_edit { art = art_history_capture(app,slots) }
	packed_items := baseline
	if baseline != nil {
		assert(set_as_clean_baseline && app.undo_cursor == -1 && len(baseline) == n)
	} else if len(deltas) != 0 || len(art.edges) != 0 {
		packed_items = nil
	} else if len(slots) != 0 {
		packed_items = make([]Packed_Flat_Item,len(slots),app.allocator)
		for slot,i in slots { packed_items[i] = pack_undo_item(&app.vector_space,slot) }
	} else if end > first {
		packed_items = make([]Packed_Flat_Item, end-first-gap, app.allocator)
		for i in 0 ..< split { packed_items[i] = pack_undo_item(&app.vector_space, first+i) }
		for i in split ..< len(packed_items) { packed_items[i] = pack_undo_item(&app.vector_space, first+gap+i) }
	}
	entry := Undo_Entry{
		gen               = app.next_undo_gen,
		meta              = meta,
		curr_blob_id      = app.curr_blob_id,
		prev_blob_id      = app.prev_blob_id,
		active_version_id = app.versions.active_id,
		items             = packed_items,
		slots             = slots,
		art               = art,
		deltas            = deltas,
		patch             = len(slots) > 0 || len(deltas) > 0 || len(packed_items) < n,
		split             = split,
		gap               = gap,
		item_count        = n,
		first             = first,
	}
	append(&app.undo_stack, entry)

	if len(app.undo_stack) > MAX_UNDO_ENTRIES {
		excess := len(app.undo_stack) - MAX_UNDO_ENTRIES
		// Transfer the evicted base allocation to its successor.
		if app.undo_stack[1].patch {
			next := &app.undo_stack[1]
			base := app.undo_stack[0].items
			if next.item_count > len(base) {
				grown := make([]Packed_Flat_Item, next.item_count, app.allocator)
				copy(grown, base)
				if len(base) > 0 { delete(base, app.allocator) }
				base = grown
			}
			undo_apply_patch(base, next)
			undo_entry_destroy(next, app.allocator)
			next.items, next.patch, next.first = base, false, 0
			app.undo_stack[0].items = nil
		}
		for i in 0 ..< excess {
			undo_entry_destroy(&app.undo_stack[i], app.allocator)
		}
		for i in excess ..< len(app.undo_stack) {
			app.undo_stack[i - excess] = app.undo_stack[i]
		}
		resize(&app.undo_stack, MAX_UNDO_ENTRIES)
	}

	app.undo_cursor = len(app.undo_stack) - 1
	app.undo_synced,app.undo_revision = true,app.vector_space.revision
	app.vector_space.undo_selection = {}
	clear(&app.vector_space.undo_slots)
	if set_as_clean_baseline {
		app.saved_entry_gen = entry.gen
	}
	// A pose cannot orphan a projection or a model blob. Branching and
	// eviction still need the ordinary resource liveness pass.
	if (!local && !use_deltas && !sparse) || prune { app_prune_unused_resources(app) }
}

app_record_undo_after_model_load :: proc(app: ^App_State) {
	if app.restoring_undo { return }
	is_initial := len(app.undo_stack) == 0
	app_push_undo_snapshot(app, is_initial)
}

// Both version checkout and cross-model undo can fault cold project pages.
// Borrow the immutable registry until the worker finishes. Pruning is suspended.
app_dispatch_history :: proc(app: ^App_State, cb,pb: ^BRep_Blob_Entry, slot: int) -> bool {
	st := &app.async_load
	if cb != nil && len(cb.bytes) > 0 {
		st.input_buf = cb.bytes
		n := min(len(cb.label), len(st.name_buf))
		if n > 0 { mem.copy(&st.name_buf[0], raw_data(cb.label), n) }
		st.name_len = n
	}
	if pb != nil && len(pb.bytes) > 0 {
		st.prev_input_buf = pb.bytes
		n := min(len(pb.label), len(st.prev_name_buf))
		if n > 0 { mem.copy(&st.prev_name_buf[0], raw_data(pb.label), n) }
		st.prev_name_len = n
	}
	vector_space_init(&st.result_vs, app.allocator)
	str_pool_destroy(&st.result_vs.str_pool)
	proj_pool_destroy(&st.result_vs.proj_pool)
	st.result_vs.str_pool = str_pool_clone(&app.vector_space.str_pool, app.allocator)
	st.result_vs.proj_pool = proj_pool_clone(&app.vector_space.proj_pool, app.allocator)
	st.has_result_vs = true
	if st.undo_target > 0 {
		clear(&st.result_vs.items)
		clear(&st.result_vs.curves)
		for item in app_undo_items(app, st.undo_target-1) { restore_workspace_item(&st.result_vs, item) }
	} else {
		version_store_extract_items(&app.versions, slot, &st.result_vs)
	}
	if !worker_pool_dispatch(&app.pool, Job_Request{kind = .Restore_Version, proc_fn = spmd_async_load_job, user_data = st}) {
		async_load_cleanup_unconsumed(st, app.allocator)
		return false
	}
	return true
}

app_restore_undo_entry :: proc(app: ^App_State, target_idx: int, prepared: ^Async_Load_State = nil) -> bool {
	if target_idx < 0 || target_idx >= len(app.undo_stack) {
		return false
	}
	entry := app.undo_stack[target_idx]
	was_diff_active := app.diff.active
	app.restoring_undo = true
	defer app.restoring_undo = false

	blobs_changed := (entry.curr_blob_id != app.curr_blob_id || entry.prev_blob_id != app.prev_blob_id)
	new_curr: ^Render_Snapshot = nil
	new_prev: ^Render_Snapshot = nil

	if blobs_changed && prepared != nil {
		new_curr, new_prev = prepared.result_snap, prepared.result_prev_snap
		prepared.result_snap, prepared.result_prev_snap = nil, nil
	} else if blobs_changed && !app.headless {
		if app_is_loading(app) { return false }
		cb := app_find_brep_blob(app, entry.curr_blob_id)
		pb := app_find_brep_blob(app, entry.prev_blob_id)
		if (entry.curr_blob_id != 0 && cb == nil) || (entry.prev_blob_id != 0 && pb == nil) { return false }
		app.next_gen += 2
		app.async_load = {
			kind = .Restore_Version, in_flight = true, generation = app.next_gen-1,
			allocator = app.allocator, undo_target = target_idx+1, undo_generation = app.next_undo_gen,
		}
		return app_dispatch_history(app, cb, pb, -1)
	} else if blobs_changed {
		if entry.curr_blob_id != 0 {
			cb := app_find_brep_blob(app, entry.curr_blob_id)
			if cb == nil { return false }
			app.next_gen += 1
			s, err := snapshot_create_from_bytes(cb.bytes, app.next_gen, cb.label, &app.pool, app.allocator, borrow = true)
			if err != .None { return false }
			new_curr = s
		}
		if entry.prev_blob_id != 0 {
			pb := app_find_brep_blob(app, entry.prev_blob_id)
			if pb == nil {
				if new_curr != nil { snapshot_destroy(new_curr, app.allocator) }
				return false
			}
			app.next_gen += 1
			s, err := snapshot_create_from_bytes(pb.bytes, app.next_gen, pb.label, &app.pool, app.allocator, borrow = true)
			if err != .None {
				if new_curr != nil { snapshot_destroy(new_curr, app.allocator) }
				return false
			}
			new_prev = s
		}
	}

	// O(K) in-place bidirectional delta Undo/Redo fast path (skips full scene rebuild).
	is_step_undo := target_idx == app.undo_cursor - 1
	is_step_redo := target_idx == app.undo_cursor + 1
	delta_entry: ^Undo_Entry = nil
	if is_step_undo && app.undo_cursor >= 0 && app.undo_cursor < len(app.undo_stack) {
		delta_entry = &app.undo_stack[app.undo_cursor]
	} else if is_step_redo {
		delta_entry = &app.undo_stack[target_idx]
	}
	if delta_entry != nil && len(delta_entry.art.edges) > 0 && !blobs_changed && !was_diff_active && app.undo_synced &&
	   app.draw.tool == .Nodes && !app.vec_transform_active && len(app.vector_space.undo_slots) == 0 &&
	   vector_space_total_count(&app.vector_space) == delta_entry.item_count && art_history_restore(app,delta_entry,is_step_redo) {
		layer := app.draw.layer
		app_apply_version_meta(app,entry.meta,app.prev_snapshot != nil,false,&layer)
		app.undo_cursor,app.undo_revision = target_idx,app.vector_space.revision
		app.versions.active_id = entry.active_version_id
		app_preview_clear(app)
		return true
	}
	if delta_entry != nil && len(delta_entry.deltas) > 0 &&
	   !blobs_changed && !was_diff_active && !app.diff.active && app.undo_synced &&
	   app.vector_space.undo_selection.y == 0 && len(app.vector_space.undo_slots) == 0 &&
	   vector_space_total_count(&app.vector_space) == delta_entry.item_count &&
	   app.draw.tool == .Off && !app.slot_mode && !app.draw.parts_only && !app.vec_transform_active {
		vs := &app.vector_space
		valid_fast := true
		touched_items := make([dynamic]int,context.temp_allocator)
		for d in delta_entry.deltas {
			p := is_step_undo ? d.before : d.after
			if p.kind == PACKED_ART {
				ci := d.slot - len(vs.items)
				if ci < 0 || ci >= len(vs.curves) { valid_fast = false; break }
			} else {
				if d.slot < 0 || d.slot >= len(vs.items) { valid_fast = false; break }
				append(&touched_items,d.slot)
			}
		}
		if valid_fast {
			pose_range: [2]int
			for d in delta_entry.deltas {
				p := is_step_undo ? d.before : d.after
				if !apply_packed_item_in_place(vs, d.slot, p) {
					valid_fast = false
					break
				}
				vector_include_slot(&pose_range, d.slot)
			}
			if valid_fast {
				vs.pose_range = pose_range
				cur_layer := app.draw.layer
				app_apply_version_meta(app, entry.meta, app.prev_snapshot != nil, false, &cur_layer)
				vs.revision += 1
				if len(touched_items) > 0 && vector_update_hosts(vs,false,touched_items[:]) {
					vector_update_part_ids(vs)
				}
				vs.undo_selection = {}
				clear(&vs.undo_slots)
				if entry.active_version_id == 0 || version_store_find(&app.versions, entry.active_version_id) >= 0 {
					app.versions.active_id = entry.active_version_id
				}
				app.undo_cursor = target_idx
				app.undo_synced = true
				app.undo_revision = vs.revision
				app_preview_clear(app)
				app.flat_prompt = Flat_Prompt_State{}
				app.flat_face_select_active = false
				app.flat_face_select_dirty = false
				app_reset_transform(app)
				app.vec_align = Vec_Align_State{}
				app.vec_rot_align = Vec_Rot_Align_State{}
				app.vec_pattern = Vec_Pattern_State{}
				app.hovered_face = max(u32)
				app.hovered_body = max(u32)
				app.needs_redraw = true
				return true
			}
		}
	}

	// Fast POD item restore (zero serialization / deserialization)
	clear(&app.vector_space.items)
	clear(&app.vector_space.curves)
	clear(&app.vector_space.art_nodes)
	contour_table_clear(&app.vector_space.contours)
	restored := app_undo_items(app, target_idx)
	// Plain artwork round-trips directly through draw_unpack. A subsequent
	// pose edit can branch from this checkpoint without scanning it again.
	// Edit targets, parents and model changes require full reconciliation.
	exact_art := !blobs_changed && !was_diff_active && app.draw.tool == .Off &&
	             !app.slot_mode && !app.draw.parts_only && !app.vec_transform_active
	prefix := 0
	for p,i in restored {
		if p.kind != PACKED_ART && i == prefix && i < 128 {
			prefix += 1
		} else if p.kind != PACKED_ART || p.flags > 1 || p.parent_id != FLAT_ITEM_NONE || p.part_group_id != 0 {
			exact_art = false
		}
		item := p
		if p.kind == PACKED_ART { item.flags &= 1 }
		restore_workspace_item(&app.vector_space, item)
		if p.kind == PACKED_ART && app.draw.tool != .Off && len(app.vector_space.curves) > 0 {
			curve := &app.vector_space.curves[len(app.vector_space.curves)-1]
			curve.targets = p.flags >> 1
			if item.flags != 0 { curve.targets |= EDIT_STROKE }
		}
	}

	if app.draw.tool != .Off {
		art := draw_collect(&app.vector_space)
		draw_resolve_edit(&app.vector_space,art[:])
		draw_commit(&app.vector_space,art[:])
	}

	if blobs_changed {
		old_curr := intrinsics.atomic_exchange_explicit(&app.snapshot, new_curr, .Acq_Rel)
		app_resize_body_state(app, new_curr)
		if old_curr != nil { snapshot_destroy(old_curr, app.allocator) }
		if app.prev_snapshot != nil { snapshot_destroy(app.prev_snapshot, app.allocator) }
		app.prev_snapshot = new_prev
		diff_destroy(&app.diff)
		if prepared != nil {
			app.diff, prepared.result_diff = prepared.result_diff, {}
		} else if new_curr != nil && new_prev != nil {
			app.diff = diff_compute(new_prev, new_curr, &app.vector_space, app.allocator)
		}
		app.curr_blob_id = entry.curr_blob_id
		app.prev_blob_id = entry.prev_blob_id
		app_collapse_all_outliner_nodes(app)
	}

	app_apply_version_meta(app, entry.meta, app.prev_snapshot != nil, false)
	vector_space_recompute_ids(&app.vector_space)
	app.vector_space.undo_selection = {}
	clear(&app.vector_space.undo_slots)
	if app.draw.tool == .Nodes { _ = warp_enter(app,warp_selected(&app.vector_space)) }
	return app_finish_undo(app,target_idx,was_diff_active,exact_art,restored,prefix)
}

app_finish_undo :: proc(app: ^App_State,target_idx: int,was_diff_active,exact_art: bool,restored: []Packed_Flat_Item,prefix: int) -> bool {
	entry := &app.undo_stack[target_idx]
	if entry.active_version_id == 0 || version_store_find(&app.versions, entry.active_version_id) >= 0 {
		app.versions.active_id = entry.active_version_id
	}

	app_reconcile_diff_after_restore(app)
	if !was_diff_active && app.diff.active && len(app.diff.changes) > 0 {
		app_open_and_focus_diff_solver(app)
	} else if was_diff_active && !app.diff.active {
		app_close_auto_diff_solver(app)
	}

	// Clamp selection against active snapshot
	if snap := app_get_snapshot(app); snap != nil {
		if app.selected_face != max(u32) && int(app.selected_face) >= len(snap.model.faces) {
			app.selected_face = max(u32)
		}
		for i in len(snap.model.bodies) ..< len(app.selected_parts) {
			app.selected_parts[i] = false
		}
	} else {
		app_clear_part_selection(app)
	}

	app.undo_cursor = target_idx
	app.undo_synced = exact_art && !app.diff.active && len(restored) == vector_space_total_count(&app.vector_space)
	// Sheets and other setup records can change during ID reconciliation.
	if app.undo_synced {
		for p,i in restored[:prefix] {
			if pack_undo_item(&app.vector_space,i) != p { app.undo_synced = false; break }
		}
	}
	app.undo_revision = app.vector_space.revision
	app_preview_clear(app)
	app.flat_prompt = Flat_Prompt_State{}
	app.flat_face_select_active = false
	app.flat_face_select_dirty = false
	app_reset_transform(app)
	app.vec_align = Vec_Align_State{}
	app.vec_rot_align = Vec_Rot_Align_State{}
	app.vec_pattern = Vec_Pattern_State{}
	app.hovered_face = max(u32)
	app.hovered_body = max(u32)
	app.needs_redraw = true
	return true
}

app_build_sample_bytes :: proc(name: string, allocator := context.temp_allocator) -> []u8 {
	if name == "notches" { return joint_sample(allocator,open=true) }
	if name == "tab_slots" { return joint_sample(allocator) }
	if name == "cabinet_v1" || name == "cabinet" {
		return brep_build_sample_assembly(1, allocator)
	} else if name == "cabinet_v2" {
		return brep_build_sample_assembly(2, allocator)
	} else if name == "fusion_v1" {
		return brep_build_sample_fusion_design(1, allocator)
	} else if name == "fusion_v2" {
		return brep_build_sample_fusion_design(2, allocator)
	}
	w, h, t, hr, fr := f64(120.0), f64(80.0), f64(18.0), f64(14.0), f64(15.0)
	if name == "thin_bracket" { w, h, t, hr, fr = 160.0, 60.0, 6.0, 10.0, 12.0 }
	return brep_build_sample_plate(w, h, t, hr, fr, allocator)
}

snapshot_alloc_raw_only :: proc(
	raw: []u8,
	gen: u64,
	label: string,
	allocator := context.allocator,
	borrow := false,
) -> (snap: ^Render_Snapshot, err: BRP0_Load_Error) {
	if len(raw) == 0 {
		return nil, .Buffer_Too_Small
	}
	snap = new(Render_Snapshot, allocator)
	snap.generation = gen
	snap_reserve := max(uint(64 * mem.Megabyte), uint(len(raw)) * 4)
	if arena_init(&snap.arena, snap_reserve) != .None {
		free(snap, allocator)
		return nil, .Buffer_Too_Small
	}
	snap_alloc := arena_allocator(&snap.arena)
	// Project blobs outlive their snapshots. Legacy unaligned sections still
	// need aligned storage, as do transient import and edit buffers.
	data := raw
	if !borrow || uintptr(raw_data(raw))%8 != 0 {
		buf, aerr := mem.alloc_bytes(len(raw), 8, snap_alloc)
		if aerr != .None {
			snapshot_destroy(snap, allocator)
			return nil, .Buffer_Too_Small
		}
		mem.copy(raw_data(buf), raw_data(raw), len(raw))
		data = buf
	}
	model, lerr := brep_load_from_bytes(data)
	if lerr != .None {
		arena_destroy(&snap.arena)
		free(snap, allocator)
		return nil, lerr
	}
	snap.model = model
	snap.source_label = strings.clone(label, snap_alloc)
	return snap, .None
}

spmd_async_load_job :: proc(user_data: rawptr) {
	st := cast(^Async_Load_State)user_data
	snap_u64: u64 = 0
	prev_u64: u64 = 0

	if lane_idx() == 0 {
		if st.kind == .Project && st.name_len == 0 {
			path, ok := app_load_last_project_path(context.temp_allocator)
			if ok && len(path) <= len(st.name_buf) {
				st.name_len = copy(st.name_buf[:], transmute([]u8)path)
			} else {
				st.kind = .None
			}
		}
		label := string(st.name_buf[:st.name_len])
		switch st.kind {
		case .Artwork:
			curves: []Draw_Curve
			valid: bool
			if st.operands != nil { curves,valid = path_result(st.operands,st.operation,st.art_tag) }
			else { curves,valid = vector_read_artwork(label,st.art_layer) }
			if valid {
				st.artwork = make([]Draw_Curve,len(curves),st.allocator)
				copy(st.artwork,curves)
			}
			st.result_ok = valid
		case .Snapshot:
			if st.reject_source != nil {
				base := st.branch_base
				raw := brep_reject_components(&base.model, &st.reject_source.model, st.reject_tokens)
				if len(raw) > 0 {
					st.result_snap, st.result_err = snapshot_alloc_raw_only(raw, st.generation, base.source_label, st.allocator)
				}
			} else if st.branch_base != nil {
				base, incoming := st.branch_base, st.result_snap
				raw := brep_replace_branch(&base.model, &incoming.model, st.branch_target)
				snapshot_destroy(incoming, st.allocator)
				st.result_snap, st.result_err = snapshot_alloc_raw_only(raw, st.generation, base.source_label, st.allocator)
			}
			if st.result_snap != nil {
				st.result_snap.generation = st.generation
				st.result_err = .None
				st.result_ok = true
				st.tess_jd = Tessellate_Job_Data{snapshot = st.result_snap}
				snap_u64 = u64(uintptr(st.result_snap))
			} else {
				st.result_err = .Buffer_Too_Small
				st.result_ok = false
			}

		case .Sample, .File, .Buffer:
			raw: []u8
			ok_raw := false
			switch st.kind {
			case .Sample:
				raw = app_build_sample_bytes(label, context.temp_allocator)
				ok_raw = len(raw) > 0
			case .File:
				data, rerr := os.read_entire_file(label, context.temp_allocator)
				if rerr == nil && len(data) > 0 {
					raw = data
					ok_raw = true
				}
			case .Buffer:
				raw = st.input_buf
				ok_raw = len(raw) > 0
			case .None, .Snapshot, .Project, .Restore_Version, .Artwork:
			}
			if ok_raw {
				snap, lerr := snapshot_alloc_raw_only(raw, st.generation, label, st.allocator)
				if lerr == .None {
					st.result_snap = snap
					st.result_err = .None
					st.result_ok = true
					st.tess_jd = Tessellate_Job_Data{snapshot = snap}
					snap_u64 = u64(uintptr(snap))
				} else {
					st.result_err = lerr
					st.result_ok = false
				}
			} else {
				st.result_err = .Buffer_Too_Small
				st.result_ok = false
			}

		case .Project:
			raw := project_map(label)
			if raw.data == nil {
				st.result_err = .Buffer_Too_Small
				st.result_ok = false
			} else {
				st.result_file_raw = raw
				vector_space_init(&st.result_vs, st.allocator)
				st.has_result_vs = true
				version_store_init(&st.result_versions, st.allocator)
				st.has_result_versions = true
				unpack_res, ok_p := plyp_parse_and_unpack(raw.data, &st.result_vs, &st.result_versions, st.allocator)
				if !ok_p {
					st.result_err = .Bad_Magic
					st.result_ok = false
				} else {
					st.result_meta = unpack_res.meta
					st.result_layout = unpack_res.layout
					st.result_studios = unpack_res.studios
					st.result_curr_blob_id = unpack_res.curr_blob_id
					st.result_prev_blob_id = unpack_res.prev_blob_id
					st.result_blobs = unpack_res.blobs
					ok_snaps := true
					for b in st.result_blobs {
						if b.id == st.result_curr_blob_id && len(b.bytes) > 0 {
							s, lerr := snapshot_alloc_raw_only(b.bytes, st.generation, b.label, st.allocator, borrow = true)
							if lerr != .None {
								st.result_err = lerr
								ok_snaps = false
								break
							}
							st.result_snap = s
							st.tess_jd = Tessellate_Job_Data{snapshot = s}
							snap_u64 = u64(uintptr(s))
						}
						if b.id == st.result_prev_blob_id && len(b.bytes) > 0 {
							s, lerr := snapshot_alloc_raw_only(b.bytes, st.generation + 1, b.label, st.allocator, borrow = true)
							if lerr != .None {
								st.result_err = lerr
								ok_snaps = false
								break
							}
							st.result_prev_snap = s
							st.prev_tess_jd = Tessellate_Job_Data{snapshot = s}
							prev_u64 = u64(uintptr(s))
						}
					}
					if ok_snaps {
						st.result_ok = true
						st.result_err = .None
					} else {
						st.result_ok = false
						snap_u64 = 0
						prev_u64 = 0
					}
				}
			}

		case .Restore_Version:
			ok_snaps := true
			if len(st.input_buf) > 0 {
				s, lerr := snapshot_alloc_raw_only(st.input_buf, st.generation, label, st.allocator, borrow = true)
				if lerr != .None {
					st.result_err = lerr
					ok_snaps = false
				} else {
					st.result_snap = s
					st.tess_jd = Tessellate_Job_Data{snapshot = s}
					snap_u64 = u64(uintptr(s))
				}
			}
			if ok_snaps && len(st.prev_input_buf) > 0 {
				prev_lbl := string(st.prev_name_buf[:st.prev_name_len])
				s, lerr := snapshot_alloc_raw_only(st.prev_input_buf, st.generation + 1, prev_lbl, st.allocator, borrow = true)
				if lerr != .None {
					st.result_err = lerr
					ok_snaps = false
				} else {
					st.result_prev_snap = s
					st.prev_tess_jd = Tessellate_Job_Data{snapshot = s}
					prev_u64 = u64(uintptr(s))
				}
			}
			if ok_snaps {
				st.result_ok = true
				st.result_err = .None
			} else {
				st.result_ok = false
				snap_u64 = 0
				prev_u64 = 0
			}

		case .None:
		}
	}

	lane_sync_u64(&snap_u64, 0)
	if snap_u64 != 0 {
		snap_ptr := cast(^Render_Snapshot)uintptr(snap_u64)
		spmd_analyze_components_job(snap_ptr)
		spmd_tessellate_edges_job(&st.tess_jd)
	}
	lane_sync_u64(&prev_u64, 0)
	if prev_u64 != 0 {
		prev_ptr := cast(^Render_Snapshot)uintptr(prev_u64)
		spmd_analyze_components_job(prev_ptr)
		spmd_tessellate_edges_job(&st.prev_tess_jd)
	}
	lane_sync()
	if lane_idx() == 0 {
		if st.result_ok && st.kind == .Project && st.has_result_vs {
			project_refresh_targets(&st.result_vs,st.result_snap,&st.result_meta)
		}
		if st.result_ok && st.kind == .Project && st.remember_path {
			app_save_last_project_path(string(st.name_buf[:st.name_len]))
		}
		if st.result_ok && (st.kind == .Project || st.kind == .Restore_Version) &&
		   st.result_snap != nil && st.result_prev_snap != nil && st.has_result_vs {
			st.result_diff = diff_compute(st.result_prev_snap, st.result_snap, &st.result_vs, st.allocator)
		}
	}
	lane_sync()
	if st.result_ok && st.kind == .Project && st.has_result_vs &&
	   (st.result_prev_snap == nil || st.result_meta.diff_active == 0) {
		vs,cache := &st.result_vs,&st.result_cache
		total := vector_space_total_count(vs)
		if lane_idx() == 0 {
			vs.pan_mm,vs.zoom = st.result_meta.pan_mm,st.result_meta.zoom
			vector_space_recompute_ids(vs)
			contour_table_sync(vs)
			st.art_layer = .Score
			for &it in vs.items {
				st.result_meta.next_item_id = max(st.result_meta.next_item_id,it.id)
			}
			for &c in vs.curves {
				st.art_layer = c.layer
				st.result_meta.next_item_id = max(st.result_meta.next_item_id,c.id)
			}
			st.result_baseline = make([]Packed_Flat_Item,total,st.allocator)
			st.owned_blobs = make([dynamic]BRep_Blob_Entry,0,len(st.result_blobs),st.allocator)
			project_copy_blobs(&st.owned_blobs,st.result_blobs[:],st.allocator)
		}
		lane_sync()
		lo,hi := lane_range(total)
		for i in lo ..< hi { st.result_baseline[i] = pack_undo_item(vs,i) }
		if lane_idx() == 1 || lane_count() == 1 {
			vector_prepare_pick_blocks(vs,cache)
			draw_prepare_spatial(vs)
		}
		if lane_idx() == 2 || lane_count() < 3 && lane_idx() == 0 {
			_ = vector_tree_rows(vs,cache,"")
		}
	}
	lane_sync()
	if lane_idx() == 0 {
		intrinsics.atomic_store_explicit(&st.done, true, .Release)
	}
}

export_job_run :: proc(data: rawptr) {
	if lane_idx() != 0 { return }
	job := cast(^Export_Job)data
	defer intrinsics.atomic_store_explicit(&job.done, true, .Release)
	result: string
	if job.face_id == max(u32) {
		// Generate snapshot-owned IDs before reading any borrowed label data.
		vector_update_part_ids(&job.vs)
		// Resolve world poses before dropping unselected parents from the snapshot.
		all := job.vs.items
		all_curves := job.vs.curves
		defer {
			job.vs.items = all
			job.vs.curves = all_curves
		}
		if job.selection_only || len(all_curves) > 0 {
			selected := make([dynamic]Flat_Item,0,len(all),context.temp_allocator)
			for &it in all {
				if job.selection_only && !it.selected { continue }
				item := it
				item.pos_mm,item.rot_deg = flat_item_world_pose(&job.vs,&it)
				item.parent_id = FLAT_ITEM_NONE
				append(&selected,item)
			}
			selected_curves := make([dynamic]Art_Curve,0,len(all_curves),context.temp_allocator)
			contour_table_sync(&job.vs)
			for end in job.vs.contours.order {
				e := &all_curves[end/2]
				if e.group != 0 || job.selection_only && !art_selected(e) { continue }
				// Export in path order, preserving each analytic stroke's direction.
				append(&selected_curves,e^)
			}
			for piece in path_project(&job.vs,selection_export=job.selection_only,include_originals=false,svg=job.svg) {
				if job.selection_only && !art_selected(&all_curves[piece.source]) && (piece.target < 0 || !all[piece.target].selected) { continue }
				curve := piece.curve
				// Never weld neighboring placements that touch at a sheet edge.
				curve.island = u32(piece.target+1)
				append(&selected_curves, art_from_draw(&job.vs,curve, all_curves[piece.source].id))
			}
			job.vs.items = selected
			job.vs.curves = selected_curves
			job.vs.contours.valid = false
		}
		ok: bool
		if job.svg {
			result, ok = export_vector_space_svg(&job.vs, context.temp_allocator)
		} else {
			result, ok = export_vector_space_dxf(&job.vs, context.temp_allocator)
		}
		if !ok { return }
	} else {
		err: Project_Error
		if job.svg {
			result, err = export_face_svg(&job.snap.model, job.face_id, context.temp_allocator)
		} else {
			result, err = export_face_dxf(&job.snap.model, job.face_id, context.temp_allocator)
		}
		if err != .None { return }
	}
	if job.clipboard {
		job.markup = strings.clone(result, job.vs.items.allocator)
		job.ok = true
	} else {
		job.ok = project_write_atomic(job.path, transmute([]u8)result) == nil
	}
}

app_finish_export :: proc(app: ^App_State) -> bool {
	job := &app.export_job
	ok := job.ok
	if job.clipboard {
		if ok && app.headless {
			delete(app.headless_clipboard, app.allocator)
			app.headless_clipboard = job.markup
		} else if ok {
			ok = platform_clipboard_set(job.markup)
			delete(job.markup, app.allocator)
		}
		app_set_status(app, ok ? "Copied SVG" : "Copy SVG failed")
	} else if ok {
		app_set_last_export(app, job.path)
		app_set_status(app, "Exported %s -> %s", job.print.png ? "PNG" : job.print.page_count > 0 ? "PDF" : job.svg ? "SVG" : "DXF", job.path)
	} else {
		if job.print.state == .Canceled { app_set_status(app,"Publication canceled") }
		else { app_set_status(app, "Export failed: %s", job.path) }
	}
	if job.print.page_count > 0 { instr_print_destroy(&job.print,app.allocator) }
	if job.vs.items != nil { delete(job.vs.items) }
	delete(job.vs.art_nodes)
	if job.vs.curves != nil { delete(job.vs.curves) }
	delete(job.vs.item_slots)
	members_destroy(&job.vs.members)
	numbering_destroy(&job.vs)
	delete(job.vs.sheet_slots)
	delete(job.vs.curve_slots)
	delete(job.vs.warp_groups)
	contour_table_destroy(&job.vs.contours)
	label_cache_clear(&job.vs)
	if job.vs.label_cache != nil { delete(job.vs.label_cache) }
	if job.vs.str_pool.allocator.procedure != nil { str_pool_destroy(&job.vs.str_pool) }
	delete(job.path, app.allocator)
	job^ = {}
	return ok
}

app_start_export :: proc(app: ^App_State, face_id: u32, out_path: string, svg, selection_only: bool, clipboard := false) -> bool {
	if app_is_loading(app) { return false }
	if selection_only && app_selection(app).sel_cnt == 0 {
		app_set_status(app, "Select vector items first")
		return false
	}
	path := out_path
	if !clipboard && path == "" {
		if app.headless { return false }
		ext := svg ? "svg" : "dxf"
		name := selection_only ? "vector_selection" : "vector_sheet"
		ok: bool
		path, ok = platform_dialog_file(app.dialog_ctx, true, fmt.tprintf("%s.%s", name, ext), context.temp_allocator, ext)
		if !ok {
			app_set_status(app, "Export cancelled")
			return false
		}
	}
	snap := app_get_snapshot(app)
	if face_id != max(u32) && snap == nil { return false }
	job := &app.export_job
	job^ = Export_Job{in_flight = true, snap = snap, face_id = face_id, svg = svg, selection_only = selection_only, clipboard = clipboard}
	if !clipboard { job.path = strings.clone(app_resolve_out_path(app, path), app.allocator) }
	if face_id == max(u32) {
		job.vs = app.vector_space
		job.vs.item_slots = nil
		job.vs.members = {}
		job.vs.hidden = nil
		job.vs.numbering = nil
		job.vs.preview_items,job.vs.preview_label = nil,nil
		job.vs.sheet_slots = nil
		job.vs.curve_slots = nil
		job.vs.warp_groups = nil
		job.vs.label_heads = {}
		job.vs.artifacts = {}
		job.vs.contours = {}
		job.vs.item_tx = nil
		job.vs.curve_tx = nil
		job.vs.node_tx = nil
		job.vs.items = make([dynamic]Flat_Item, len(app.vector_space.items), app.allocator)
		copy(job.vs.items[:], app.vector_space.items[:])
		job.vs.art_nodes = make([dynamic]Art_Node,len(app.vector_space.art_nodes),app.allocator)
		copy(job.vs.art_nodes[:],app.vector_space.art_nodes[:])
		job.vs.curves = make([dynamic]Art_Curve, len(app.vector_space.curves), app.allocator)
		copy(job.vs.curves[:], app.vector_space.curves[:])
		vector_index_items(&job.vs)
		job.vs.label_cache = make([dynamic]Label_Cache_Entry, app.allocator)
		job.vs.str_pool = str_pool_clone(&app.vector_space.str_pool, app.allocator)
	}
	if app.headless {
		lane_run_inline(export_job_run, job)
	} else {
		kind := svg ? Job_Kind.Export_SVG : Job_Kind.Export_DXF
		if io_worker_dispatch(&app.io, Job_Request{kind = kind, proc_fn = export_job_run, user_data = job}) {
			app_set_status(app, "%s", clipboard ? "Copying SVG" : fmt.tprintf("Exporting %s", path))
			return true
		}
	}
	return app_finish_export(app)
}

project_write_bytes :: proc(f: ^os.File, data: []u8) -> os.Error {
	for pos := 0; pos < len(data); {
		end := min(pos+(1<<20),len(data))
		n, err := os.write(f, data[pos:end])
		if err != nil { return err }
		if n != end-pos { return io.Error.Short_Write }
		pos = end
	}
	return nil
}

// The copy plan is in file order. Preserve its exact zero padding and read
// cold blobs through a bounded buffer so saving never faults all history in.
project_stream :: proc(f: ^os.File, input: ^PLYP2_Serialize_Input, source: Project_View) -> os.Error {
	hdr, total, tasks := plyp2_build_copy_plan(input)
	if err := project_write_bytes(f, (^[size_of(hdr)]u8)(&hdr)[:]); err != nil { return err }
	pos := size_of(hdr)
	zeros: [8]u8
	base := uintptr(raw_data(source.data))
	scratch: []u8
	for t in tasks {
		if t.dst_offset > pos {
			if err := project_write_bytes(f, zeros[:t.dst_offset-pos]); err != nil { return err }
		}
		data := ([^]u8)(t.src)[:t.size]
		if uintptr(t.src) >= base && uintptr(t.src)-base < uintptr(len(source.data)) {
			// After atomic replacement the original file can be delete-pending.
			// Never pass its mapped pages to WriteFile. Stage bounded chunks
			// through private memory and release cold pages after each copy.
			offset := int(uintptr(t.src)-base)
			if t.size > len(source.data)-offset { return io.Error.Unexpected_EOF }
			if scratch == nil { scratch = make([]u8,1<<20,context.temp_allocator) }
			for done := 0; done < t.size; {
				n := min(len(scratch),t.size-done)
				skip := (offset+done)%65536
				start := u64(offset+done-skip)
				ptr: rawptr
				if source.mapping != nil {
					ptr = windows.MapViewOfFile(source.mapping, windows.FILE_MAP_READ, u32(start>>32), u32(start), windows.SIZE_T(skip+n))
				}
				if ptr != nil {
					copy(scratch[:n],([^]u8)(ptr)[skip:skip+n])
					windows.UnmapViewOfFile(ptr)
				} else {
					// The immutable lifetime view still covers this checked range.
					copy(scratch[:n],data[done:done+n])
				}
				if err := project_write_bytes(f, scratch[:n]); err != nil {
					log_msg(.Error,"Project history write at byte %d failed: %v",t.dst_offset+done,err)
					return err
				}
				done += n
			}
		} else if err := project_write_bytes(f, data); err != nil { return err }
		pos = t.dst_offset + t.size
	}
	if pos < total { return project_write_bytes(f, zeros[:total-pos]) }
	return nil
}

project_write_atomic :: proc(path: string, data: []u8, input: ^PLYP2_Serialize_Input = nil, source := Project_View{}) -> os.Error {
	dir := filepath.dir(path)
	if len(dir) == 0 { dir = "." }
	if dir != "." { _ = os.make_directory_all(dir) }
	f, err := os.create_temp_file(dir, ".plypilot-*.tmp")
	if err != nil { log_msg(.Error,"Cannot create temporary file in %s: %v",dir,err); return err }
	tmp := strings.clone(os.name(f), context.temp_allocator)
	stage := "write"
	werr: os.Error
	if input != nil { werr = project_stream(f, input, source) }
	else { werr = project_write_bytes(f, data) }
	if werr == nil { stage = "flush"; werr = os.flush(f) }
	cerr := os.close(f)
	if werr == nil { stage = "close"; werr = cerr }
	if werr == nil { stage = "replace"; werr = os.rename(tmp, path) }
	if werr != nil {
		log_msg(.Error,"Atomic %s failed for %s: %v",stage,path,werr)
		_ = os.remove(tmp)
	}
	return werr
}

spmd_async_save_project_job :: proc(user_data: rawptr) {
	st := cast(^Async_Save_State)user_data
	if lane_idx() != 0 { return }
	path := string(st.path_buf[:st.path_len])
	werr := project_write_atomic(path, nil, &st.ser_input, st.source)
	st.result_ok = werr == nil
	if st.result_ok {
		if st.remember_path { app_save_last_project_path(path) }
	} else {
		msg := fmt.tprintf("%v", werr)
		st.err_msg_len = copy(st.err_msg_buf[:], transmute([]u8)msg)
	}
	intrinsics.atomic_store_explicit(&st.done, true, .Release)
}

app_rollback_save :: proc(app: ^App_State, id, parent: u32) {
	was_active := app.versions.active_id == id
	for &p in app.versions.parent_ids {
		if p == id { p = parent }
	}
	for &entry in app.undo_stack {
		if entry.active_version_id == id { entry.active_version_id = parent }
	}
	_ = version_store_delete(&app.versions, id)
	if was_active { app.versions.active_id = parent }
}

app_consume_async_save :: proc(app: ^App_State) {
	if !app_has_completed_async_save(app) { return }
	st := &app.async_save
	path := strings.clone(string(st.path_buf[:st.path_len]), context.temp_allocator)
	ok := st.result_ok
	saved_gen := st.saved_gen
	saved_ver := st.saved_version_id
	parent := st.parent_version_id
	err_msg := strings.clone(string(st.err_msg_buf[:st.err_msg_len]), context.temp_allocator)

	async_save_cleanup_unconsumed(st, app.allocator)

	if ok {
		app_set_project_path(app, path)
		if saved_gen != 0 {
			app.saved_entry_gen = saved_gen
		}
		app_set_last_export(app, path)
		app_set_status(app, "Saved project v%d -> %s", saved_ver, path)
	} else {
		app_rollback_save(app, saved_ver, parent)
		app_set_status(app, "Failed to save '%s': %s", path, err_msg)
	}
	app_prune_unused_resources(app)
	app.needs_redraw = true
}

app_finish_rejection :: proc(app: ^App_State, snap: ^Render_Snapshot) {
	old := intrinsics.atomic_exchange_explicit(&app.snapshot, snap, .Acq_Rel)
	app.curr_blob_id = app_register_brep_blob(app,snap.model.raw,snap.source_label)
	app_resize_body_state(app,snap)
	app_clear_part_selection(app)
	app.hovered_body, app.hovered_face = max(u32), max(u32)
	d := diff_compute(app.prev_snapshot,snap,&app.vector_space,app.allocator)
	for &ch in d.changes {
		for prev in app.diff.changes {
			if prev.component_token == ch.component_token && prev.kind == ch.kind && prev.resolution != .Pending {
				ch.resolution = prev.resolution
				break
			}
		}
	}
	diff_destroy(&app.diff)
	app.diff = d
	for ch in app.diff.changes {
		if ch.resolution != .Pending { app_diff_clear_body_flags_for_change(app,ch) }
	}
	diff_recompute_counts(&app.diff)
	effect_restore_sources(&app.vector_space)
	vector_space_apply_model_diff(&app.vector_space,snap,&app.diff)
	_ = effect_refresh(app)
	app_sync_hidden_to_laid(app)
	snapshot_destroy(old,app.allocator)
	if i := diff_find_next_unresolved(&app.diff,-1); i >= 0 {
		app_focus_diff_change(app,i)
	} else {
		app_close_auto_diff_solver(app)
	}
	app_set_status(app,"Restored components (%d pending)",app.diff.unresolved_count)
}

app_reject_components :: proc(app: ^App_State, tokens: []string) -> bool {
	base := app_get_snapshot(app)
	app.next_gen += 1
	if app.headless {
		raw := brep_reject_components(&base.model,&app.prev_snapshot.model,tokens)
		if len(raw) == 0 { return false }
		snap, err := snapshot_create_from_bytes(raw,app.next_gen,base.source_label,&app.pool,app.allocator)
		if err != .None { return false }
		app_finish_rejection(app,snap)
		return true
	}
	st := &app.async_load
	st^ = Async_Load_State{
		kind = .Snapshot, generation = app.next_gen, allocator = app.allocator, in_flight = true,
		branch_base = base, reject_source = app.prev_snapshot, reject_tokens = make([]string,len(tokens),app.allocator),
	}
	copy(st.reject_tokens,tokens)
	if !worker_pool_dispatch(&app.pool,Job_Request{kind = .Ingest_BRP0_Buf, proc_fn = spmd_async_load_job, user_data = st}) {
		async_load_cleanup_unconsumed(st,app.allocator)
		return false
	}
	return true
}

app_dispatch_async_load_snapshot :: proc(app: ^App_State, snap: ^Render_Snapshot, target: int) -> bool {
	if snap == nil { return false }
	if app_is_loading(app) {
		snapshot_destroy(snap, app.allocator)
		return false
	}
	app.next_gen += 1
	snap.generation = app.next_gen
	label := snap.source_label
	st := &app.async_load
	st^ = Async_Load_State{
		kind        = .Snapshot,
		branch_target = target,
		branch_base = target >= 0 ? app_get_snapshot(app) : nil,
		in_flight   = true,
		generation  = app.next_gen,
		allocator   = app.allocator,
		result_snap = snap,
		result_ok   = true,
		tess_jd     = Tessellate_Job_Data{snapshot = snap},
	}
	n := min(len(label), len(st.name_buf))
	if n > 0 { mem.copy(&st.name_buf[0], raw_data(label), n) }
	st.name_len = n

	if !worker_pool_dispatch(&app.pool, Job_Request{kind = .Ingest_BRP0_Buf, proc_fn = spmd_async_load_job, user_data = st}) {
		snapshot_destroy(snap, app.allocator)
		st^ = Async_Load_State{}
		return false
	}
	app_set_status(app, "Loading %s...", label)
	return true
}

app_dispatch_async_load :: proc(app: ^App_State, kind: Async_Load_Kind, label: string, owned_buf: []u8 = nil,operands: []Draw_Curve = nil,operation := Path_Op.Union) -> bool {
	if app_is_loading(app) || len(label) > len(app.async_load.name_buf) {
		if owned_buf != nil { delete(owned_buf, app.allocator) }
		return false
	}
	app.next_gen += 1
	st := &app.async_load
	st^ = Async_Load_State{
		kind       = kind,
		art_layer  = app.draw.layer,
		in_flight  = true,
		input_buf  = owned_buf,
		generation = app.next_gen,
		allocator  = app.allocator,
	}
	if len(operands) > 0 {
		st.operands = make([]Draw_Curve,len(operands),app.allocator)
		copy(st.operands,operands)
		st.operation,st.art_tag = operation,app.vector_space.next_item_id+1
		st.art_revision = app.vector_space.revision
	}
	if kind == .Project {
		st.remember_path = app.dialog_ctx != nil
		app.next_gen += 1
	}
	n := min(len(label), len(st.name_buf))
	if n > 0 { mem.copy(&st.name_buf[0], raw_data(label), n) }
	st.name_len = n

	job_kind: Job_Kind = .Ingest_BRP0_Buf
	#partial switch kind {
	case .File:    job_kind = .Load_BRP0_File
	case .Project: job_kind = .Load_Project
	}
	if !worker_pool_dispatch(&app.pool, Job_Request{kind = job_kind, proc_fn = spmd_async_load_job, user_data = st}) {
		if owned_buf != nil { delete(owned_buf, app.allocator) }
		if st.operands != nil { delete(st.operands,app.allocator) }
		st^ = Async_Load_State{}
		return false
	}
	app_set_status(app, "Loading %s...", label)
	return true
}

project_copy_blobs :: proc(dst: ^[dynamic]BRep_Blob_Entry,blobs: []PLYP2_Parsed_Blob,allocator: mem.Allocator) {
	for b in blobs {
		if len(b.bytes) == 0 { continue }
		append(dst,BRep_Blob_Entry{id=b.id,hash=b.hash,label=strings.clone(b.label,allocator),bytes=b.bytes,mapped=true})
	}
}

app_commit_loaded_project :: proc(
	app: ^App_State,
	full_path: string,
	new_curr: ^Render_Snapshot,
	new_prev: ^Render_Snapshot,
	vs: ^Vector_Space_State,
	vstore: ^Version_Store,
	meta: Version_Meta,
	curr_blob_id: u32,
	prev_blob_id: u32,
	blobs: []PLYP2_Parsed_Blob,
	diff_computed: Model_Diff,
	layout: ^PLYP_Layout,
	studios: ^PLYP_Studios,
	view: ^Project_View,
	prepared: ^Async_Load_State = nil,
) {
	use_prepared := prepared != nil && len(prepared.result_baseline) == vector_space_total_count(vs)
	old_curr := intrinsics.atomic_exchange_explicit(&app.snapshot, new_curr, .Acq_Rel)
	app_resize_body_state(app, new_curr)
	if use_prepared {
		prepared.result_snap,prepared.result_prev_snap = old_curr,app.prev_snapshot
		prepared.result_diff = app.diff
		prepared.retired_undo,app.undo_stack = app.undo_stack,make([dynamic]Undo_Entry,0,1,app.allocator)
		app.undo_cursor,app.saved_entry_gen,app.next_blob_id = -1,0,0
		app.brep_blobs,prepared.owned_blobs = prepared.owned_blobs,app.brep_blobs
	} else {
		app_clear_undo_history(app)
		if old_curr != nil { snapshot_destroy(old_curr, app.allocator) }
		if app.prev_snapshot != nil { snapshot_destroy(app.prev_snapshot, app.allocator) }
		diff_destroy(&app.diff)
		project_copy_blobs(&app.brep_blobs,blobs,app.allocator)
	}
	app.project_view,view^ = view^,app.project_view
	app.prev_snapshot,app.diff = new_prev,diff_computed
	for b in app.brep_blobs { app.next_blob_id = max(app.next_blob_id,b.id) }
	app.curr_blob_id = curr_blob_id
	app.prev_blob_id = prev_blob_id

	app.vector_space,vs^ = vs^,app.vector_space
	clear(&app.outliner_vec_collapsed)
	outliner_destroy(&app.outliner)
	app.k3.temporary = true
	app.versions,vstore^ = vstore^,app.versions
	if use_prepared {
		prepared.has_result_vs,prepared.has_result_versions = true,true
	} else {
		vector_space_destroy(vs)
		version_store_destroy(vstore)
	}

	app_apply_version_meta(app, meta, new_prev != nil,prepared_layer=use_prepared ? &prepared.art_layer : nil)
	baseline: []Packed_Flat_Item
	if use_prepared {
		app.vector_cache,prepared.result_cache = prepared.result_cache,app.vector_cache
		baseline,prepared.result_baseline = prepared.result_baseline,nil
	} else {
		vector_space_recompute_ids(&app.vector_space)
		app.selection.valid = false
		app.vector_cache.links_valid = false
	}
	app.renderer.vectors_valid = false
	app_collapse_all_outliner_nodes(app)
	app_reconcile_diff_after_restore(app)
	studio_activate(app, .Arrange)
	if studios.version == 0 {
		panel_tree_init_default(&app.studio_panels[.Instructions], .Instructions)
	} else {
		_ = plyp_restore_layout(&studios.instructions, &app.studio_panels[.Instructions])
	}
	if plyp_restore_layout(layout, app.panels) {
		app.diff_panel_auto_opened = false
		app.ui.drag_tab = {}
	} else if app.diff.active && len(app.diff.changes) > 0 {
		app_open_and_focus_diff_solver(app)
	} else {
		app_close_auto_diff_solver(app)
	}
	studio_activate(app, studios.active)
	if new_curr != nil {
		if app.selected_face != max(u32) && int(app.selected_face) >= len(new_curr.model.faces) {
			app.selected_face = max(u32)
		}
		for i in len(new_curr.model.bodies) ..< len(app.selected_parts) {
			app.selected_parts[i] = false
		}
	} else {
		app_clear_part_selection(app)
	}

	app.flat_prompt = Flat_Prompt_State{}
	app_reset_transform(app)
	app.vec_align = Vec_Align_State{}
	app.vec_rot_align = Vec_Rot_Align_State{}
	app.vec_pattern = Vec_Pattern_State{}
	app.hovered_face = max(u32)
	app.hovered_body = max(u32)
	app_set_project_path(app, full_path)
	app_push_undo_snapshot(app, true,baseline)
	app.needs_redraw = true
	app_set_status(app, "Opened project (%d versions) -> %s", len(app.versions.ids), full_path)
}

// Only detached state crosses this boundary. Shutdown drains the worker pool
// before destroying the live project or its allocator.
project_release_previous :: proc(data: rawptr) {
	if lane_idx() != 0 { return }
	old := cast(^Async_Load_State)data
	alloc := old.allocator
	async_load_cleanup_unconsumed(old,alloc)
	free(old,alloc)
}

app_consume_async_load :: proc(app: ^App_State) {
	if !app_has_completed_async_load(app) { return }
	if worker_pool_active_job(&app.pool) != .None { return }
	st := &app.async_load
	label := strings.clone(string(st.name_buf[:st.name_len]), context.temp_allocator)
	snap := st.result_snap
	prev_snap := st.result_prev_snap
	ok := st.result_ok
	err := st.result_err
	kind := st.kind

	if kind == .Artwork {
		clip := st.operation == .Clip
		replace := st.operands != nil && !clip
		if clip {
			vs := &app.vector_space
			sel := app_selection(app)
			ok = ok && st.art_revision == vs.revision && st.art_tag == vs.next_item_id+1 &&
			     len(sel.item_slots) == 0 && len(sel.curve_slots) < len(st.operands) && !st.operands[len(sel.curve_slots)].selected
			if ok {
				for slot,i in sel.curve_slots {
					if art_to_draw(vs,&vs.curves[slot]) != st.operands[i] { ok = false; break }
				}
			}
		} else if replace {
			n := 0
			for c in draw_collect(&app.vector_space) {
				if !c.selected { continue }
				if n >= len(st.operands) || st.operands[n] != c { ok = false; break }
				n += 1
			}
			ok = ok && n == len(st.operands) && st.art_tag == app.vector_space.next_item_id+1
		}
		if app.vec_transform_active || app.vec_align.active || app.vec_pattern.active {
			app_set_status(app,"Finish the current transform before applying artwork")
		} else if ok {
			path_insert(&app.vector_space,st.artwork,replace)
			draw_adopt_strokes(app)
			app_push_undo_snapshot(app)
			app_set_status(app,"%s  /  %d segments",label,len(st.artwork))
		} else if clip { app_set_status(app,"No clipped artwork or selection changed") }
		else if replace { app_set_status(app,"Could not combine the selected paths. Check the selection and open ends.") }
		else { app_set_status(app,"Could not read SVG or DXF artwork from %s",label) }
		async_load_cleanup_unconsumed(st,app.allocator)
		return
	}
	if kind == .None {
		async_load_cleanup_unconsumed(st, app.allocator)
		app_set_status(app, "Ready")
		app.notice = .Hidden
		return
	}
	if kind == .Project {
		if ok {
			st.result_snap = nil
			st.result_prev_snap = nil
			st.has_result_vs = false
			st.has_result_versions = false
			diff_tmp := st.result_diff
			st.result_diff = Model_Diff{}
			app_commit_loaded_project(
				app,
				label,
				snap,
				prev_snap,
				&st.result_vs,
				&st.result_versions,
				st.result_meta,
				st.result_curr_blob_id,
				st.result_prev_blob_id,
				st.result_blobs[:],
				diff_tmp,
				&st.result_layout,
				&st.result_studios,
				&st.result_file_raw,
				st,
			)
		} else {
			app_set_status(app, "Open failed '%s': %v", label, err)
		}
		if ok && st.has_result_vs {
			old := new(Async_Load_State,app.allocator)
			old^,st^ = st^,{}
			if !io_worker_dispatch(&app.io,{kind=.Custom,proc_fn=project_release_previous,user_data=old}) {
				async_load_cleanup_unconsumed(old,app.allocator)
				free(old,app.allocator)
			}
		} else { async_load_cleanup_unconsumed(st, app.allocator) }
		app_prune_unused_resources(app)
		return
	}

	if kind == .Restore_Version && st.undo_target > 0 {
		if ok && app.next_undo_gen == st.undo_generation && app_restore_undo_entry(app, st.undo_target-1, st) {
			app.renderer.vectors_valid = false
			app.selection.valid = false
			app.vector_cache.links_valid = false
			app_set_status(app, "History (%d/%d)", app.undo_cursor+1, len(app.undo_stack))
		} else {
			app_set_status(app, "History restore failed or superseded")
		}
		async_load_cleanup_unconsumed(st, app.allocator)
		return
	}

	if kind == .Restore_Version {
		if ok {
			ver_id := st.result_version_id
			curr_bid := st.result_curr_blob_id
			prev_bid := st.result_prev_blob_id
			meta := st.result_meta
			diff_tmp := st.result_diff
			st.result_diff = Model_Diff{}
			st.result_snap = nil
			st.result_prev_snap = nil

			was_diff_active := app.diff.active
			old_curr := intrinsics.atomic_exchange_explicit(&app.snapshot, snap, .Acq_Rel)
			app_resize_body_state(app, snap)
			if old_curr != nil { snapshot_destroy(old_curr, app.allocator) }
			if app.prev_snapshot != nil { snapshot_destroy(app.prev_snapshot, app.allocator) }
			app.prev_snapshot = prev_snap
			diff_destroy(&app.diff)
			app.diff = diff_tmp
			app.curr_blob_id = curr_bid
			app.prev_blob_id = prev_bid

			clear(&app.vector_space.items)
			clear(&app.vector_space.curves)

			for it in st.result_vs.items {
				append(&app.vector_space.items, it)
			}
			clear(&app.vector_space.art_nodes)
			append(&app.vector_space.art_nodes,..st.result_vs.art_nodes[:])
			for c in st.result_vs.curves {
				append(&app.vector_space.curves, c)
			}
			app.versions.active_id = ver_id
			project_refresh_targets(&app.vector_space,snap,&meta)
			app_apply_version_meta(app, meta, app.prev_snapshot != nil)
			vector_space_recompute_ids(&app.vector_space)
			app_collapse_all_outliner_nodes(app)
			app_reconcile_diff_after_restore(app)
			if !was_diff_active && app.diff.active && len(app.diff.changes) > 0 {
				app_open_and_focus_diff_solver(app)
			} else if was_diff_active && !app.diff.active {
				app_close_auto_diff_solver(app)
			}
			app.flat_prompt = Flat_Prompt_State{}
			app.hovered_face = max(u32)
			app.hovered_body = max(u32)
			app.needs_redraw = true
			app_push_undo_snapshot(app)
			app_set_status(app, "Restored version v%d", ver_id)
		} else {
			app_set_status(app, "Restore version failed: %v", err)
		}
		async_load_cleanup_unconsumed(st, app.allocator)
		app_prune_unused_resources(app)
		return
	}

	if st.reject_source != nil {
		if ok && snap != nil {
			st.result_snap = nil
			app_finish_rejection(app,snap)
			app_record_undo_after_model_load(app)
		} else {
			app_set_status(app,"Cannot restore an ambiguous or missing parent. Reject the full update instead.")
		}
		async_load_cleanup_unconsumed(st,app.allocator)
		return
	}
	branch := st.branch_base != nil
	st.result_snap = nil
	async_load_cleanup_unconsumed(st, app.allocator)

	if branch && !ok {
		app_set_status(app, "Branch update failed. Send the full assembly to update shared components.")
		return
	}
	if !ok || snap == nil {
		app_set_status(app, "Load failed '%s': %v", label, err)
		return
	}
	is_update := app_is_same_design_update(app_get_snapshot(app), snap)
	if kind == .File { app_set_last_file(app, label) }
	app_publish_snapshot(app, snap, is_update, is_update)
	if !is_update { camera_fit_bbox(&app.camera, snap.fit_bounds, app.ui.design_rect) }
	app_clear_part_selection(app)
	app.hovered_face = max(u32)
	app.hovered_body = max(u32)
	if app.diff.active {
		app_set_status(app, "Updated '%s' (+%d ~%d -%d)", label, app.diff.added_count, app.diff.modified_count, app.diff.removed_count)
	} else {
		app_set_status(app, "Loaded '%s' (%d parts)", label, len(snap.model.bodies))
	}
	app_record_undo_after_model_load(app)
}


app_save_project :: proc(app: ^App_State, c: Cmd_Save_Project) -> bool {
	if !app.headless && app_is_loading(app) {
		app_set_status(app, "Busy: background save/load in progress")
		return false
	}
	target_path := c.path
	if len(target_path) == 0 && !c.force_dialog && app.project_path_len > 0 {
		target_path = app_get_project_path(app)
	}
	if len(target_path) == 0 || c.force_dialog {
		if app.save_dialog_fn != nil {
			def := app.project_path_len > 0 ? app_get_project_path(app) : "project.plyp"
			if dlg_path, ok_dlg := app.save_dialog_fn(app.dialog_ctx, def, context.temp_allocator); ok_dlg && len(dlg_path) > 0 {
				target_path = dlg_path
			} else {
				app_set_status(app, "Save project cancelled")
				return false
			}
		} else if len(target_path) == 0 {
			target_path = "project.plyp"
		}
	}

	full_path := app_resolve_out_path(app, target_path)
	if len(full_path) > len(app.async_save.path_buf) {
		app_set_status(app, "Project path too long")
		return false
	}
	contour_table_sync(&app.vector_space)
	// Create a new .Manual_Save version entry before packing
	parent := app.versions.active_id
	ver_id := app_create_version_entry(app, .Manual_Save, "Saved project")
	if len(app.undo_stack) == 0 || app.undo_cursor < 0 {
		app_push_undo_snapshot(app, false)
	}
	saved_gen := app.undo_stack[app.undo_cursor].gen

	// Collect all deduplicated B-rep blobs referenced by live state OR any packed version
	blob_list := make([dynamic]PLYP2_Blob_Input, 0, len(app.brep_blobs), app.allocator)
	for b in app.brep_blobs {
		if len(b.bytes) == 0 { continue }
		needed := (b.id == app.curr_blob_id || b.id == app.prev_blob_id || version_store_uses_blob(&app.versions, b.id))
		if needed {
			append(&blob_list, PLYP2_Blob_Input{id = b.id, hash = b.hash, label = b.label, bytes = b.bytes})
		}
	}
	meta := app_capture_version_meta(app)

	if !app.headless {
		st := &app.async_save
		st^ = Async_Save_State{
			in_flight        = true,
			saved_gen        = saved_gen,
			saved_version_id = ver_id,
			parent_version_id = parent,
			remember_path = app.dialog_ctx != nil,
			str_pool         = str_pool_clone(&app.vector_space.str_pool, app.allocator),
			proj_pool        = app.vector_space.proj_pool,
			versions         = app.versions,
			items            = app_pack_live_items(&app.vector_space, app.allocator),
			blobs            = blob_list,
		}
		pn := min(len(full_path), len(st.path_buf))
		if pn > 0 { mem.copy(&st.path_buf[0], raw_data(full_path), pn) }
		st.path_len = pn
		st.ser_input = PLYP2_Serialize_Input{
			layout       = plyp_pack_layout(&app.studio_panels[.Arrange]),
			studios      = studio_pack(app),
			str_pool     = &st.str_pool,
			proj_pool    = &st.proj_pool,
			versions     = &st.versions,
			meta         = meta,
			items        = st.items,
			artwork      = art_snapshot(&app.vector_space,app.allocator),
			curr_blob_id = app.curr_blob_id,
			prev_blob_id = app.prev_blob_id,
			blobs        = st.blobs[:],
		}
		st.source = app.project_view
		if !io_worker_dispatch(&app.io, Job_Request{kind = .Save_Project, proc_fn = spmd_async_save_project_job, user_data = st}) {
			async_save_cleanup_unconsumed(st, app.allocator)
			app_rollback_save(app, ver_id, parent)
			app_set_status(app, "Failed to dispatch project save")
			return false
		}
		app_set_status(app, "Saving project v%d -> %s...", ver_id, full_path)
		return true
	}

	// Headless saves use the same ordered writer.
	defer delete(blob_list)
	packed_items := app_pack_live_items(&app.vector_space, context.temp_allocator)
	ser_in := PLYP2_Serialize_Input{
		layout       = plyp_pack_layout(&app.studio_panels[.Arrange]),
		studios      = studio_pack(app),
		str_pool     = &app.vector_space.str_pool,
		proj_pool    = &app.vector_space.proj_pool,
		versions     = &app.versions,
		meta         = meta,
		items        = packed_items,
		artwork      = art_snapshot(&app.vector_space,context.temp_allocator),
		curr_blob_id = app.curr_blob_id,
		prev_blob_id = app.prev_blob_id,
		blobs        = blob_list[:],
	}
	if werr := project_write_atomic(full_path, nil, &ser_in, app.project_view); werr != nil {
		app_rollback_save(app, ver_id, parent)
		app_set_status(app, "Failed to save '%s': %v", full_path, werr)
		return false
	}
	app_set_project_path(app, full_path)
	app.saved_entry_gen = saved_gen
	app_set_last_export(app, full_path)
	app_set_status(app, "Saved project v%d -> %s", ver_id, full_path)
	return true
}

// Only legacy effects lack tip flags. Current projections already carry
// detected joints and overrides, including the values restored by Reset.
project_refresh_targets :: proc(vs: ^Vector_Space_State,snap: ^Render_Snapshot,meta: ^Version_Meta) {
	vs.effect_id = effect_meta_id(meta^)
	saved := make([]u32,len(vs.items),context.temp_allocator)
	for it,i in vs.items { saved[i] = it.proj_id }
	effect_restore_sources(vs)
	legacy := false
	if vs.effect_id!=0 {
		data := str_pool_get(&vs.str_pool,vs.effect_id)
		legacy = !strings.has_prefix(data,"PFX3")
	}
	changed := legacy
	// Merge compatible manual overrides on older copies before evaluating
	// the component. A conflict is resolved in favor of the earlier copy.
	shared := make(map[u32]u32,context.temp_allocator)
	for i:=len(vs.items)-1; i>=0; i-=1 {
		it := &vs.items[i]
		if it.kind!=.Part { continue }
		key := component_key(it)
		id := it.proj_id
		if other,ok := shared[key]; ok && other!=id {
			changed = true
			id = slot_transfer(&vs.proj_pool,id,other)
		}
		shared[key] = id
	}
	if changed {
		for &it in vs.items { if it.kind==.Part { it.proj_id = shared[component_key(&it)] } }
	}
	if legacy { vector_refresh_holes(vs,snap) }
	if vs.effect_id==0 { return }
	if changed {
		d := effect_read(vs,vs.effect_id)
		effect_collect(vs,&d)
		if effect_evaluate(vs,&d,recover_fit=true) {
			mem.copy(&meta.selected_bits[4],&vs.effect_id,4)
			return
		}
	}
	for &it,i in vs.items { it.proj_id = saved[i] }
}

app_load_project :: proc(app: ^App_State, c: Cmd_Load_Project) -> bool {
	if !app.headless && app_is_loading(app) {
		app_set_status(app, "Busy: background save/load in progress")
		return false
	}
	target_path := c.path
	if len(target_path) == 0 {
		if app.open_dialog_fn != nil {
			def := app.project_path_len > 0 ? app_get_project_path(app) : ""
			if dlg_path, ok_dlg := app.open_dialog_fn(app.dialog_ctx, def, context.temp_allocator); ok_dlg && len(dlg_path) > 0 {
				target_path = dlg_path
			} else {
				app_set_status(app, "Open project cancelled")
				return false
			}
		} else {
			app_set_status(app, "Open project: path required")
			return false
		}
	}

	full_path := app_resolve_out_path(app, target_path)
	if !app.headless {
		return app_dispatch_async_load(app, .Project, full_path)
	}

	raw := project_map(full_path)
	if raw.data == nil {
		app_set_status(app, "Failed to open '%s'", full_path)
		return false
	}
	defer { project_unmap(raw) }

	tmp_vs: Vector_Space_State
	vector_space_init(&tmp_vs, app.vector_space.allocator)
	tmp_versions: Version_Store
	version_store_init(&tmp_versions, app.allocator)
	unpack_res, ok_p := plyp_parse_and_unpack(raw.data, &tmp_vs, &tmp_versions, app.allocator)
	if !ok_p {
		version_store_destroy(&tmp_versions)
		vector_space_destroy(&tmp_vs)
		app_set_status(app, "Invalid project file '%s'", full_path)
		return false
	}
	defer delete(unpack_res.blobs)

	new_curr: ^Render_Snapshot = nil
	new_prev: ^Render_Snapshot = nil
	for b in unpack_res.blobs {
		if b.id == unpack_res.curr_blob_id && len(b.bytes) > 0 {
			app.next_gen += 1
			s, err := snapshot_create_from_bytes(b.bytes, app.next_gen, b.label, &app.pool, app.allocator, borrow = true)
			if err != .None {
				if new_prev != nil { snapshot_destroy(new_prev, app.allocator) }
				version_store_destroy(&tmp_versions)
				vector_space_destroy(&tmp_vs)
				app_set_status(app, "Invalid project BRP0 '%s': %v", full_path, err)
				return false
			}
			new_curr = s
		}
		if b.id == unpack_res.prev_blob_id && len(b.bytes) > 0 {
			app.next_gen += 1
			s, err := snapshot_create_from_bytes(b.bytes, app.next_gen, b.label, &app.pool, app.allocator, borrow = true)
			if err != .None {
				if new_curr != nil { snapshot_destroy(new_curr, app.allocator) }
				version_store_destroy(&tmp_versions)
				vector_space_destroy(&tmp_vs)
				app_set_status(app, "Invalid project prev BRP0 '%s': %v", full_path, err)
				return false
			}
			new_prev = s
		}
	}

	project_refresh_targets(&tmp_vs,new_curr,&unpack_res.meta)
	diff_computed: Model_Diff
	if new_curr != nil && new_prev != nil {
		diff_computed = diff_compute(new_prev, new_curr, &tmp_vs, app.allocator)
	}
	app_commit_loaded_project(
		app,
		full_path,
		new_curr,
		new_prev,
		&tmp_vs,
		&tmp_versions,
		unpack_res.meta,
		unpack_res.curr_blob_id,
		unpack_res.prev_blob_id,
		unpack_res.blobs[:],
		diff_computed,
		&unpack_res.layout,
		&unpack_res.studios,
		&raw,
	)
	return true
}

app_restore_version :: proc(app: ^App_State, c: Cmd_Restore_Version) -> bool {
	slot := version_store_find(&app.versions, c.version_id)
	if slot < 0 {
		app_set_status(app, "Version v%d not found", c.version_id)
		return false
	}
	target_curr := app.versions.curr_blob_ids[slot]
	target_prev := app.versions.prev_blob_ids[slot]
	target_meta := app.versions.metas[slot]

	if target_curr == app.curr_blob_id && target_prev == app.prev_blob_id {
		version_store_extract_items(&app.versions, slot, &app.vector_space)
		app.versions.active_id = c.version_id
		project_refresh_targets(&app.vector_space,app_get_snapshot(app),&target_meta)
		app_apply_version_meta(app, target_meta, app.prev_snapshot != nil)
		vector_space_recompute_ids(&app.vector_space)
		app_reconcile_diff_after_restore(app)
		if app.diff.active && len(app.diff.changes) > 0 {
			app_open_and_focus_diff_solver(app)
		} else {
			app_close_auto_diff_solver(app)
		}
		app.flat_prompt = Flat_Prompt_State{}
		app.hovered_face = max(u32)
		app.hovered_body = max(u32)
		app.needs_redraw = true
		if !app.headless {
			app_push_undo_snapshot(app)
		}
		app_set_status(app, "Restored version v%d", c.version_id)
		return true
	}

	cb := (target_curr != 0) ? app_find_brep_blob(app, target_curr) : nil
	pb := (target_prev != 0) ? app_find_brep_blob(app, target_prev) : nil
	if (target_curr != 0 && cb == nil) || (target_prev != 0 && pb == nil) {
		app_set_status(app, "Version v%d missing B-rep blob", c.version_id)
		return false
	}

	if !app.headless {
		if app.async_load.in_flight || app.async_save.in_flight || worker_pool_active_job(&app.pool) != .None {
			app_set_status(app, "Busy: background job in progress")
			return false
		}
		app.next_gen += 2
		st := &app.async_load
		st^ = Async_Load_State{
			kind                = .Restore_Version,
			in_flight           = true,
			generation          = app.next_gen - 1,
			allocator           = app.allocator,
			result_meta         = target_meta,
			result_curr_blob_id = target_curr,
			result_prev_blob_id = target_prev,
			result_version_id   = c.version_id,
		}
		if !app_dispatch_history(app, cb, pb, slot) { return false }
		app_set_status(app, "Restoring version v%d...", c.version_id)
		return true
	}

	// Headless synchronous restore across blobs
	new_curr: ^Render_Snapshot = nil
	new_prev: ^Render_Snapshot = nil
	if cb != nil {
		app.next_gen += 1
		s, err := snapshot_create_from_bytes(cb.bytes, app.next_gen, cb.label, &app.pool, app.allocator, borrow = true)
		if err != .None { return false }
		new_curr = s
	}
	if pb != nil {
		app.next_gen += 1
		s, err := snapshot_create_from_bytes(pb.bytes, app.next_gen, pb.label, &app.pool, app.allocator, borrow = true)
		if err != .None {
			if new_curr != nil { snapshot_destroy(new_curr, app.allocator) }
			return false
		}
		new_prev = s
	}

	was_diff_active := app.diff.active
	old_curr := intrinsics.atomic_exchange_explicit(&app.snapshot, new_curr, .Acq_Rel)
	app_resize_body_state(app, new_curr)
	if old_curr != nil { snapshot_destroy(old_curr, app.allocator) }
	if app.prev_snapshot != nil { snapshot_destroy(app.prev_snapshot, app.allocator) }
	app.prev_snapshot = new_prev
	app.curr_blob_id = target_curr
	app.prev_blob_id = target_prev

	version_store_extract_items(&app.versions, slot, &app.vector_space)
	app.versions.active_id = c.version_id
	diff_destroy(&app.diff)
	if new_curr != nil && new_prev != nil {
		app.diff = diff_compute(new_prev, new_curr, &app.vector_space, app.allocator)
	}
	project_refresh_targets(&app.vector_space,new_curr,&target_meta)
	app_apply_version_meta(app, target_meta, new_prev != nil)
	vector_space_recompute_ids(&app.vector_space)
	app_collapse_all_outliner_nodes(app)
	app_reconcile_diff_after_restore(app)
	if !was_diff_active && app.diff.active && len(app.diff.changes) > 0 {
		app_open_and_focus_diff_solver(app)
	} else if was_diff_active && !app.diff.active {
		app_close_auto_diff_solver(app)
	}
	app.flat_prompt = Flat_Prompt_State{}
	app.hovered_face = max(u32)
	app.hovered_body = max(u32)
	app.needs_redraw = true
	app_set_status(app, "Restored version v%d", c.version_id)
	return true
}
