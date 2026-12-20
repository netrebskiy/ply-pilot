package main

import "core:mem"

// --- SoA + SIMD Versioning System ---

Version_Trigger :: enum u8 {
	Manual_Save       = 0,
	Pre_Fusion_Update = 1,
	Manual_Checkpoint = 2,
}

INLINE_BODY_FLAGS :: 1024

Version_Meta :: struct #align(8) {
	pan_mm:             Vec2_f64,
	camera:             Packed_Orbit_Camera,
	selected_face:      u32,
	next_item_id:       u32,
	next_part_group_id: u32,
	selected_item:      u32,
	last_file_str_id:   u32,
	zoom:               f32,
	diff_active:        u8,
	diff_mode:          u8,
	flags:              bit_set[enum { Has_Hidden, Show_All_Joints }; u8], // Bit 0 was has_hidden.
	external_masks:     u8,
	selected_bits:      [INLINE_BODY_FLAGS / 8]u8,
	hidden_bits:        [INLINE_BODY_FLAGS / 8]u8,
}
#assert(size_of(Version_Meta) % 8 == 0)

Version_Items_SoA :: struct {
	id:              [dynamic]u32,
	parent_id:       [dynamic]u32,
	proj_id:         [dynamic]u32,
	prev_proj_id:    [dynamic]u32,
	pending_proj_id: [dynamic]u32,
	token_str_id:    [dynamic]u32,
	name_str_id:     [dynamic]u32,
	source_body_id:  [dynamic]u32,
	source_face_id:  [dynamic]u32,
	source_comp_idx: [dynamic]u32,
	qty:             [dynamic]u32,
	part_group_id:   [dynamic]u32,
	sheet_rank:      [dynamic]u16,
	kind:            [dynamic]u8,
	flags:           [dynamic]u8,
	diff_kind:       [dynamic]u8,
	label_anchor:    [dynamic]u8,
	pos_x:           [dynamic]f64,
	pos_y:           [dynamic]f64,
	rot_deg:         [dynamic]f64,
	size_x:          [dynamic]f64,
	size_y:          [dynamic]f64,
	delta_w_mm:      [dynamic]f64,
	delta_h_mm:      [dynamic]f64,
	text_height_mm:  [dynamic]f64,
}

Version_Store :: struct {
	allocator:       mem.Allocator,
	next_version_id: u32,
	active_id:       u32,
	// Per-version metadata SoA
	ids:             [dynamic]u32,
	parent_ids:      [dynamic]u32,
	timestamps_unix: [dynamic]i64,
	triggers:        [dynamic]Version_Trigger,
	label_str_ids:   [dynamic]u32,
	content_hashes:  [dynamic]u64,
	curr_blob_ids:   [dynamic]u32,
	prev_blob_ids:   [dynamic]u32,
	metas:           [dynamic]Version_Meta,
	item_starts:     [dynamic]u32,
	item_counts:     [dynamic]u32,
	// Contiguous shared SoA item columns across all versions
	items:           Version_Items_SoA,
}

version_items_soa_init :: proc(it: ^Version_Items_SoA, allocator: mem.Allocator) {
	it^ = Version_Items_SoA{
		id              = make([dynamic]u32, 0, 32, allocator),
		parent_id       = make([dynamic]u32, 0, 32, allocator),
		proj_id         = make([dynamic]u32, 0, 32, allocator),
		prev_proj_id    = make([dynamic]u32, 0, 32, allocator),
		pending_proj_id = make([dynamic]u32, 0, 32, allocator),
		token_str_id    = make([dynamic]u32, 0, 32, allocator),
		name_str_id     = make([dynamic]u32, 0, 32, allocator),
		source_body_id  = make([dynamic]u32, 0, 32, allocator),
		source_face_id  = make([dynamic]u32, 0, 32, allocator),
		source_comp_idx = make([dynamic]u32, 0, 32, allocator),
		qty             = make([dynamic]u32, 0, 32, allocator),
		part_group_id   = make([dynamic]u32, 0, 32, allocator),
		sheet_rank      = make([dynamic]u16, 0, 32, allocator),
		kind            = make([dynamic]u8, 0, 32, allocator),
		flags           = make([dynamic]u8, 0, 32, allocator),
		diff_kind       = make([dynamic]u8, 0, 32, allocator),
		label_anchor    = make([dynamic]u8, 0, 32, allocator),
		pos_x           = make([dynamic]f64, 0, 32, allocator),
		pos_y           = make([dynamic]f64, 0, 32, allocator),
		rot_deg         = make([dynamic]f64, 0, 32, allocator),
		size_x          = make([dynamic]f64, 0, 32, allocator),
		size_y          = make([dynamic]f64, 0, 32, allocator),
		delta_w_mm      = make([dynamic]f64, 0, 32, allocator),
		delta_h_mm      = make([dynamic]f64, 0, 32, allocator),
		text_height_mm  = make([dynamic]f64, 0, 32, allocator),
	}
}

version_items_soa_destroy :: proc(it: ^Version_Items_SoA) {
	delete(it.id); delete(it.parent_id); delete(it.proj_id); delete(it.prev_proj_id)
	delete(it.pending_proj_id); delete(it.token_str_id); delete(it.name_str_id)
	delete(it.source_body_id); delete(it.source_face_id); delete(it.source_comp_idx)
	delete(it.qty); delete(it.part_group_id); delete(it.sheet_rank)
	delete(it.kind); delete(it.flags); delete(it.diff_kind); delete(it.label_anchor)
	delete(it.pos_x); delete(it.pos_y); delete(it.rot_deg)
	delete(it.size_x); delete(it.size_y); delete(it.delta_w_mm); delete(it.delta_h_mm); delete(it.text_height_mm)
	it^ = Version_Items_SoA{}
}

version_items_soa_clear :: proc(it: ^Version_Items_SoA) {
	clear(&it.id); clear(&it.parent_id); clear(&it.proj_id); clear(&it.prev_proj_id)
	clear(&it.pending_proj_id); clear(&it.token_str_id); clear(&it.name_str_id)
	clear(&it.source_body_id); clear(&it.source_face_id); clear(&it.source_comp_idx)
	clear(&it.qty); clear(&it.part_group_id); clear(&it.sheet_rank)
	clear(&it.kind); clear(&it.flags); clear(&it.diff_kind); clear(&it.label_anchor)
	clear(&it.pos_x); clear(&it.pos_y); clear(&it.rot_deg)
	clear(&it.size_x); clear(&it.size_y); clear(&it.delta_w_mm); clear(&it.delta_h_mm); clear(&it.text_height_mm)
}

soa_clone_dyn :: proc(dst, src: ^[dynamic]$T) {
	if len(src^) > 0 {
		resize(dst, len(src^))
		copy(dst^[:], src^[:])
	}
}

soa_erase_range :: proc(arr: ^[dynamic]$T, start, count: int) {
	if count <= 0 || start < 0 || start + count > len(arr^) { return }
	tail := len(arr^) - (start + count)
	if tail > 0 {
		mem.copy(&arr^[start], &arr^[start + count], tail * size_of(T))
	}
	resize(arr, len(arr^) - count)
}

version_store_init :: proc(vstore: ^Version_Store, allocator := context.allocator) {
	vstore^ = Version_Store{
		allocator       = allocator,
		ids             = make([dynamic]u32, 0, 16, allocator),
		parent_ids      = make([dynamic]u32, 0, 16, allocator),
		timestamps_unix = make([dynamic]i64, 0, 16, allocator),
		triggers        = make([dynamic]Version_Trigger, 0, 16, allocator),
		label_str_ids   = make([dynamic]u32, 0, 16, allocator),
		content_hashes  = make([dynamic]u64, 0, 16, allocator),
		curr_blob_ids   = make([dynamic]u32, 0, 16, allocator),
		prev_blob_ids   = make([dynamic]u32, 0, 16, allocator),
		metas           = make([dynamic]Version_Meta, 0, 16, allocator),
		item_starts     = make([dynamic]u32, 0, 16, allocator),
		item_counts     = make([dynamic]u32, 0, 16, allocator),
	}
	version_items_soa_init(&vstore.items, allocator)
}

version_store_destroy :: proc(vstore: ^Version_Store) {
	delete(vstore.ids)
	delete(vstore.parent_ids)
	delete(vstore.timestamps_unix)
	delete(vstore.triggers)
	delete(vstore.label_str_ids)
	delete(vstore.content_hashes)
	delete(vstore.curr_blob_ids)
	delete(vstore.prev_blob_ids)
	delete(vstore.metas)
	delete(vstore.item_starts)
	delete(vstore.item_counts)
	version_items_soa_destroy(&vstore.items)
	vstore^ = Version_Store{}
}

version_store_clear :: proc(vstore: ^Version_Store) {
	vstore.next_version_id = 0
	vstore.active_id = 0
	clear(&vstore.ids)
	clear(&vstore.parent_ids)
	clear(&vstore.timestamps_unix)
	clear(&vstore.triggers)
	clear(&vstore.label_str_ids)
	clear(&vstore.content_hashes)
	clear(&vstore.curr_blob_ids)
	clear(&vstore.prev_blob_ids)
	clear(&vstore.metas)
	clear(&vstore.item_starts)
	clear(&vstore.item_counts)
	version_items_soa_clear(&vstore.items)
}

version_store_clone :: proc(src: ^Version_Store, allocator := context.allocator) -> Version_Store {
	dst: Version_Store
	version_store_init(&dst, allocator)
	dst.next_version_id = src.next_version_id
	dst.active_id = src.active_id
	soa_clone_dyn(&dst.ids, &src.ids)
	soa_clone_dyn(&dst.parent_ids, &src.parent_ids)
	soa_clone_dyn(&dst.timestamps_unix, &src.timestamps_unix)
	soa_clone_dyn(&dst.triggers, &src.triggers)
	soa_clone_dyn(&dst.label_str_ids, &src.label_str_ids)
	soa_clone_dyn(&dst.content_hashes, &src.content_hashes)
	soa_clone_dyn(&dst.curr_blob_ids, &src.curr_blob_ids)
	soa_clone_dyn(&dst.prev_blob_ids, &src.prev_blob_ids)
	soa_clone_dyn(&dst.metas, &src.metas)
	soa_clone_dyn(&dst.item_starts, &src.item_starts)
	soa_clone_dyn(&dst.item_counts, &src.item_counts)

	soa_clone_dyn(&dst.items.id, &src.items.id)
	soa_clone_dyn(&dst.items.parent_id, &src.items.parent_id)
	soa_clone_dyn(&dst.items.proj_id, &src.items.proj_id)
	soa_clone_dyn(&dst.items.prev_proj_id, &src.items.prev_proj_id)
	soa_clone_dyn(&dst.items.pending_proj_id, &src.items.pending_proj_id)
	soa_clone_dyn(&dst.items.token_str_id, &src.items.token_str_id)
	soa_clone_dyn(&dst.items.name_str_id, &src.items.name_str_id)
	soa_clone_dyn(&dst.items.source_body_id, &src.items.source_body_id)
	soa_clone_dyn(&dst.items.source_face_id, &src.items.source_face_id)
	soa_clone_dyn(&dst.items.source_comp_idx, &src.items.source_comp_idx)
	soa_clone_dyn(&dst.items.qty, &src.items.qty)
	soa_clone_dyn(&dst.items.part_group_id, &src.items.part_group_id)
	soa_clone_dyn(&dst.items.sheet_rank, &src.items.sheet_rank)
	soa_clone_dyn(&dst.items.kind, &src.items.kind)
	soa_clone_dyn(&dst.items.flags, &src.items.flags)
	soa_clone_dyn(&dst.items.diff_kind, &src.items.diff_kind)
	soa_clone_dyn(&dst.items.label_anchor, &src.items.label_anchor)
	soa_clone_dyn(&dst.items.pos_x, &src.items.pos_x)
	soa_clone_dyn(&dst.items.pos_y, &src.items.pos_y)
	soa_clone_dyn(&dst.items.rot_deg, &src.items.rot_deg)
	soa_clone_dyn(&dst.items.size_x, &src.items.size_x)
	soa_clone_dyn(&dst.items.size_y, &src.items.size_y)
	soa_clone_dyn(&dst.items.delta_w_mm, &src.items.delta_w_mm)
	soa_clone_dyn(&dst.items.delta_h_mm, &src.items.delta_h_mm)
	soa_clone_dyn(&dst.items.text_height_mm, &src.items.text_height_mm)
	return dst
}

version_store_find :: proc(vstore: ^Version_Store, version_id: u32) -> int {
	if vstore == nil || version_id == 0 {
		return -1
	}
	return simd_find_u32(vstore.ids[:], version_id)
}

version_store_append :: proc(
	vstore: ^Version_Store,
	vs: ^Vector_Space_State,
	meta: Version_Meta,
	curr_blob_id: u32,
	prev_blob_id: u32,
	trigger: Version_Trigger,
	label: string,
	timestamp_unix: i64,
) -> u32 {
	vstore.next_version_id += 1
	new_id := vstore.next_version_id
	label_id := str_pool_intern(&vs.str_pool, label)
	start := u32(len(vstore.items.id))
	count := u32(vector_space_total_count(vs))

	m_copy := meta
	h := hash_bytes_simd((^[size_of(Version_Meta)]u8)(&m_copy)[:])
	pair := [2]u32{curr_blob_id, prev_blob_id}
	h = hash_bytes_simd((^[8]u8)(&pair)[:], h)

	for i in 0 ..< int(count) {
		p := pack_workspace_item(vs, i)
		h = hash_bytes_simd((^[size_of(Packed_Flat_Item)]u8)(&p)[:], h)
		append(&vstore.items.id, p.id)
		append(&vstore.items.parent_id, p.parent_id)
		append(&vstore.items.proj_id, p.proj_id)
		append(&vstore.items.prev_proj_id, p.prev_proj_id)
		append(&vstore.items.pending_proj_id, p.pending_proj_id)
		append(&vstore.items.token_str_id, p.token_str_id)
		append(&vstore.items.name_str_id, p.name_str_id)
		append(&vstore.items.source_body_id, p.source_body_id)
		append(&vstore.items.source_face_id, p.source_face_id)
		append(&vstore.items.source_comp_idx, p.source_comp_idx)
		append(&vstore.items.qty, p.qty)
		append(&vstore.items.part_group_id, p.part_group_id)
		append(&vstore.items.sheet_rank, p.sheet_rank)
		append(&vstore.items.kind, p.kind)
		append(&vstore.items.flags, p.flags)
		append(&vstore.items.diff_kind, p.diff_kind)
		append(&vstore.items.label_anchor, p.label_anchor)
		append(&vstore.items.pos_x, p.pos_mm.x)
		append(&vstore.items.pos_y, p.pos_mm.y)
		append(&vstore.items.rot_deg, p.rot_deg)
		append(&vstore.items.size_x, p.size_mm.x)
		append(&vstore.items.size_y, p.size_mm.y)
		append(&vstore.items.delta_w_mm, p.delta_w_mm)
		append(&vstore.items.delta_h_mm, p.delta_h_mm)
		append(&vstore.items.text_height_mm, p.text_height_mm)
	}

	append(&vstore.ids, new_id)
	append(&vstore.parent_ids, vstore.active_id)
	append(&vstore.timestamps_unix, timestamp_unix)
	append(&vstore.triggers, trigger)
	append(&vstore.label_str_ids, label_id)
	append(&vstore.content_hashes, h)
	append(&vstore.curr_blob_ids, curr_blob_id)
	append(&vstore.prev_blob_ids, prev_blob_id)
	append(&vstore.metas, meta)
	append(&vstore.item_starts, start)
	append(&vstore.item_counts, count)
	vstore.active_id = new_id
	return new_id
}

version_store_extract_items :: proc(vstore: ^Version_Store, slot: int, vs: ^Vector_Space_State) {
	clear(&vs.items)
	clear(&vs.curves)
	clear(&vs.art_nodes)
	contour_table_clear(&vs.contours)
	if slot < 0 || slot >= len(vstore.ids) {
		return
	}
	start := int(vstore.item_starts[slot])
	count := int(vstore.item_counts[slot])
	if start < 0 || count < 0 || start + count > len(vstore.items.id) {
		return
	}
	reserve(&vs.items, count)
	it_soa := &vstore.items
	for idx in start ..< start + count {
		p := Packed_Flat_Item{
			pos_mm          = {it_soa.pos_x[idx], it_soa.pos_y[idx]},
			rot_deg         = it_soa.rot_deg[idx],
			size_mm         = {it_soa.size_x[idx], it_soa.size_y[idx]},
			delta_w_mm      = it_soa.delta_w_mm[idx],
			delta_h_mm      = it_soa.delta_h_mm[idx],
			text_height_mm  = it_soa.text_height_mm[idx],
			id              = it_soa.id[idx],
			parent_id       = it_soa.parent_id[idx],
			proj_id         = it_soa.proj_id[idx],
			prev_proj_id    = it_soa.prev_proj_id[idx],
			pending_proj_id = it_soa.pending_proj_id[idx],
			token_str_id    = it_soa.token_str_id[idx],
			name_str_id     = it_soa.name_str_id[idx],
			source_body_id  = it_soa.source_body_id[idx],
			source_face_id  = it_soa.source_face_id[idx],
			source_comp_idx = it_soa.source_comp_idx[idx],
			qty             = it_soa.qty[idx],
			part_group_id   = it_soa.part_group_id[idx],
			sheet_rank      = it_soa.sheet_rank[idx],
			kind            = it_soa.kind[idx],
			flags           = it_soa.flags[idx],
			diff_kind       = it_soa.diff_kind[idx],
			label_anchor    = it_soa.label_anchor[idx],
		}
		restore_workspace_item(vs, p)
	}
}

version_store_delete :: proc(vstore: ^Version_Store, version_id: u32) -> bool {
	slot := version_store_find(vstore, version_id)
	if slot < 0 {
		return false
	}
	start := int(vstore.item_starts[slot])
	count := int(vstore.item_counts[slot])

	soa_erase_range(&vstore.items.id, start, count)
	soa_erase_range(&vstore.items.parent_id, start, count)
	soa_erase_range(&vstore.items.proj_id, start, count)
	soa_erase_range(&vstore.items.prev_proj_id, start, count)
	soa_erase_range(&vstore.items.pending_proj_id, start, count)
	soa_erase_range(&vstore.items.token_str_id, start, count)
	soa_erase_range(&vstore.items.name_str_id, start, count)
	soa_erase_range(&vstore.items.source_body_id, start, count)
	soa_erase_range(&vstore.items.source_face_id, start, count)
	soa_erase_range(&vstore.items.source_comp_idx, start, count)
	soa_erase_range(&vstore.items.qty, start, count)
	soa_erase_range(&vstore.items.part_group_id, start, count)
	soa_erase_range(&vstore.items.sheet_rank, start, count)
	soa_erase_range(&vstore.items.kind, start, count)
	soa_erase_range(&vstore.items.flags, start, count)
	soa_erase_range(&vstore.items.diff_kind, start, count)
	soa_erase_range(&vstore.items.label_anchor, start, count)
	soa_erase_range(&vstore.items.pos_x, start, count)
	soa_erase_range(&vstore.items.pos_y, start, count)
	soa_erase_range(&vstore.items.rot_deg, start, count)
	soa_erase_range(&vstore.items.size_x, start, count)
	soa_erase_range(&vstore.items.size_y, start, count)
	soa_erase_range(&vstore.items.delta_w_mm, start, count)
	soa_erase_range(&vstore.items.delta_h_mm, start, count)
	soa_erase_range(&vstore.items.text_height_mm, start, count)

	ordered_remove(&vstore.ids, slot)
	ordered_remove(&vstore.parent_ids, slot)
	ordered_remove(&vstore.timestamps_unix, slot)
	ordered_remove(&vstore.triggers, slot)
	ordered_remove(&vstore.label_str_ids, slot)
	ordered_remove(&vstore.content_hashes, slot)
	ordered_remove(&vstore.curr_blob_ids, slot)
	ordered_remove(&vstore.prev_blob_ids, slot)
	ordered_remove(&vstore.metas, slot)
	ordered_remove(&vstore.item_starts, slot)
	ordered_remove(&vstore.item_counts, slot)

	for i in slot ..< len(vstore.item_starts) {
		vstore.item_starts[i] -= u32(count)
	}
	if vstore.active_id == version_id {
		vstore.active_id = (len(vstore.ids) > 0) ? vstore.ids[len(vstore.ids) - 1] : 0
	}
	return true
}

version_store_mark_proj_refs :: proc(vstore: ^Version_Store, id_to_slot: []i32, marks: []u8) {
	if vstore == nil || len(marks) == 0 {
		return
	}
	simd_mark_u32_refs(vstore.items.proj_id[:], id_to_slot, marks)
	simd_mark_u32_refs(vstore.items.prev_proj_id[:], id_to_slot, marks)
	simd_mark_u32_refs(vstore.items.pending_proj_id[:], id_to_slot, marks)
}

version_store_uses_blob :: proc(vstore: ^Version_Store, blob_id: u32) -> bool {
	if vstore == nil || blob_id == 0 {
		return false
	}
	return simd_find_u32(vstore.curr_blob_ids[:], blob_id) >= 0 || simd_find_u32(vstore.prev_blob_ids[:], blob_id) >= 0
}

// --- Binary Scene Snapshot (Legacy PLYS v1..v3) & Project Container (PLYP v1 + v2 Bulk SoA) ---

PLYS_MAGIC      :: u32(0x53594C50) // "PLYS"
PLYS_VERSION    :: u32(3)
PLYP_MAGIC      :: u32(0x50594C50) // "PLYP"
PLYP_VERSION_V1 :: u32(1)
PLYP_VERSION    :: u32(3)

PLYP_FLAG_HAS_CURR_BRP0 :: u32(1 << 0)
PLYP_FLAG_HAS_PREV_BRP0 :: u32(1 << 1)

PLYP_Header :: struct #align(8) {
	magic:          u32,
	version:        u32,
	flags:          u32,
	_pad0:          u32,
	scene_size:     u64,
	curr_brp0_size: u64,
	prev_brp0_size: u64,
	curr_label_len: u32,
	prev_label_len: u32,
}
#assert(size_of(PLYP_Header) == 48)

PLYP2_Header :: struct #align(8) {
	magic:              u32,
	version:            u32,
	flags:              u32,
	active_version_id:  u32,
	curr_blob_id:       u32,
	prev_blob_id:       u32,
	blob_count:         u32,
	version_count:      u32,
	string_pool_offset: u64,
	string_pool_size:   u64,
	proj_pool_offset:   u64,
	proj_pool_size:     u64,
	scene_offset:       u64,
	scene_size:         u64,
	versions_offset:    u64,
	versions_size:      u64,
	blobs_offset:       u64,
	blobs_size:         u64,
}
#assert(size_of(PLYP2_Header) == 112)

PLYP2_String_Pool_Hdr :: struct #align(8) {
	str_count: u32,
	bytes_len: u32,
}
#assert(size_of(PLYP2_String_Pool_Hdr) == 8)

PLYP2_Proj_Pool_Hdr :: struct #align(8) {
	next_id:    u32,
	proj_count: u32,
	loop_count: u32,
	seg_count:  u32,
	pt_count:   u32,
	_pad:       u32,
}
#assert(size_of(PLYP2_Proj_Pool_Hdr) == 24)

PLYP2_Scene_Hdr :: struct #align(8) {
	meta:       Version_Meta,
	item_count: u32,
	art_count:  u32,
}
#assert(size_of(PLYP2_Scene_Hdr) % 8 == 0)

PLYP2_Versions_Hdr :: struct #align(8) {
	next_version_id: u32,
	active_id:       u32,
	version_count:   u32,
	total_items:     u32,
}
#assert(size_of(PLYP2_Versions_Hdr) == 16)

PLYP2_Blob_Desc :: struct #align(8) {
	id:           u32,
	label_len:    u32,
	hash:         u64,
	label_offset: u64, // relative to blobs_offset
	data_offset:  u64, // relative to blobs_offset
	data_size:    u64,
}
#assert(size_of(PLYP2_Blob_Desc) == 40)

PLYP2_Blob_Input :: struct {
	id:    u32,
	hash:  u64,
	label: string,
	bytes: []u8,
}

PLYP2_Parsed_Blob :: struct {
	id:    u32,
	hash:  u64,
	label: string,
	bytes: []u8,
}

Scene_Meta :: struct {
	selected_face:  u32,
	selected_parts: [INLINE_BODY_FLAGS]bool,
	hidden_parts:   [INLINE_BODY_FLAGS]bool,
	has_hidden:     bool,
	camera:         Packed_Orbit_Camera,
	diff_active:    bool,
	diff_mode:      Diff_Mode,
	last_file_path: string,
}

PLYP_Project_Data :: struct {
	scene_bytes: []u8,
	has_curr:    bool,
	curr_label:  string,
	curr_brp0:   []u8,
	has_prev:    bool,
	prev_label:  string,
	prev_brp0:   []u8,
}

Bin_Reader :: struct {
	data: []u8,
	pos:  int,
}

bin_read_bytes :: proc(r: ^Bin_Reader, dst: rawptr, n: int) -> bool {
	if n < 0 || r.pos < 0 || r.pos > len(r.data) || n > len(r.data) - r.pos {
		return false
	}
	if n > 0 {
		mem.copy(dst, &r.data[r.pos], n)
		r.pos += n
	}
	return true
}

bin_read_val :: proc(r: ^Bin_Reader, $T: typeid) -> (v: T, ok: bool) {
	if !bin_read_bytes(r, &v, size_of(T)) {
		return {}, false
	}
	return v, true
}

bin_read_align8 :: proc(r: ^Bin_Reader) {
	r.pos = align_up_int(r.pos, 8)
}

bin_read_dyn_slice :: proc(r: ^Bin_Reader, dst: ^[dynamic]$T, count: int) -> bool {
	if count < 0 { return false }
	byte_len := count * size_of(T)
	if r.pos < 0 || r.pos > len(r.data) || byte_len > len(r.data) - r.pos {
		return false
	}
	resize(dst, count)
	if byte_len > 0 {
		mem.copy(raw_data(dst^), &r.data[r.pos], byte_len)
		r.pos += byte_len
	}
	bin_read_align8(r)
	return true
}

bin_read_string :: proc(r: ^Bin_Reader, allocator: mem.Allocator, max_len: u32 = 4 * 1024 * 1024) -> (s: string, ok: bool) {
	n, ok_n := bin_read_val(r, u32)
	if !ok_n || n > max_len || r.pos < 0 || r.pos > len(r.data) || int(n) > len(r.data) - r.pos {
		return "", false
	}
	if n == 0 {
		return "", true
	}
	buf, aerr := make([]u8, int(n), allocator)
	if aerr != .None {
		return "", false
	}
	if !bin_read_bytes(r, raw_data(buf), int(n)) {
		delete(buf, allocator)
		return "", false
	}
	return string(buf), true
}

proj_face_read :: proc(r: ^Bin_Reader, allocator: mem.Allocator) -> (p: Proj_Face_2D, ok: bool) {
	face_id, ok_fid := bin_read_val(r, u32)
	basis, ok_bas := bin_read_val(r, Planar_Basis)
	bbox, ok_bb := bin_read_val(r, BBox2_f64)
	loop_count, ok_lc := bin_read_val(r, u32)
	if !ok_fid || !ok_bas || !ok_bb || !ok_lc || loop_count > 65536 {
		return {}, false
	}

	p.face_id = face_id
	p.basis = basis
	p.bbox = bbox
	p.loops = make([dynamic]Proj_Loop, 0, int(loop_count), allocator)

	for _ in 0 ..< loop_count {
		is_outer_u8, ok1 := bin_read_val(r, u8)
		is_open_u8, ok2 := bin_read_val(r, u8)
		layer_u8, ok3 := bin_read_val(r, u8)
		group_id, ok4 := bin_read_val(r, u32)
		seg_count, ok5 := bin_read_val(r, u32)
		if !ok1 || !ok2 || !ok3 || !ok4 || !ok5 || layer_u8 > u8(Proj_Layer.Score) || seg_count > 262144 {
			proj_face_destroy(&p, allocator)
			return {}, false
		}
		lp := Proj_Loop{
			is_outer = is_outer_u8 != 0,
			is_open  = is_open_u8 != 0,
			layer    = Proj_Layer(layer_u8),
			group_id = group_id,
			segments = make([dynamic]Proj_Segment, 0, int(seg_count), allocator),
		}
		for _ in 0 ..< seg_count {
			kind_u8, okk := bin_read_val(r, u8)
			p0, okp0 := bin_read_val(r, Vec2_f64)
			p1, okp1 := bin_read_val(r, Vec2_f64)
			c1, okc1 := bin_read_val(r, Vec2_f64)
			c2, okc2 := bin_read_val(r, Vec2_f64)
			center, okce := bin_read_val(r, Vec2_f64)
			radius, okrad := bin_read_val(r, f64)
			sa, oksa := bin_read_val(r, f64)
			ea, okea := bin_read_val(r, f64)
			ccw_u8, okccw := bin_read_val(r, u8)
			pt_count, okpc := bin_read_val(r, u32)
			if !okk || !okp0 || !okp1 || !okc1 || !okc2 || !okce || !okrad || !oksa || !okea || !okccw || !okpc ||
			   kind_u8 > u8(Proj_Seg_Kind.Cubic_Bezier) || pt_count > 262144 {
				delete(lp.segments)
				proj_face_destroy(&p, allocator)
				return {}, false
			}
			pts: []Vec2_f64 = nil
			if pt_count > 0 {
				byte_len := int(pt_count) * size_of(Vec2_f64)
				if r.pos < 0 || r.pos > len(r.data) || byte_len > len(r.data) - r.pos {
					delete(lp.segments)
					proj_face_destroy(&p, allocator)
					return {}, false
				}
				pts_buf, aerr := make([]Vec2_f64, int(pt_count), allocator)
				if aerr != .None {
					delete(lp.segments)
					proj_face_destroy(&p, allocator)
					return {}, false
				}
				if !bin_read_bytes(r, raw_data(pts_buf), byte_len) {
					delete(pts_buf, allocator)
					delete(lp.segments)
					proj_face_destroy(&p, allocator)
					return {}, false
				}
				pts = pts_buf
			}
			append(&lp.segments, Proj_Segment{
				kind        = Proj_Seg_Kind(kind_u8),
				p0          = p0,
				p1          = p1,
				c1          = c1,
				c2          = c2,
				center      = center,
				radius      = radius,
				start_angle = sa,
				end_angle   = ea,
				is_ccw      = ccw_u8 != 0,
				points      = pts,
			})
		}
		append(&p.loops, lp)
	}
	return p, true
}

// Legacy PLYS v1..v3 deserializer (auto-interns projections & strings into vs pools for PLYP v1 backwards compatibility)
scene_deserialize_v1_v3 :: proc(
	data: []u8,
	vs: ^Vector_Space_State,
	meta_out: ^Scene_Meta,
	str_allocator := context.temp_allocator,
) -> bool {
	r := Bin_Reader{data = data}
	magic, ok_m := bin_read_val(&r, u32)
	version, ok_v := bin_read_val(&r, u32)
	if !ok_m || !ok_v || magic != PLYS_MAGIC || (version != 1 && version != 2 && version != PLYS_VERSION) {
		return false
	}

	meta: Scene_Meta
	ok_sf: bool
	meta.selected_face, ok_sf = bin_read_val(&r, u32)
	sel_bits: [INLINE_BODY_FLAGS / 8]u8
	ok_sb := bin_read_bytes(&r, &sel_bits[0], len(sel_bits))
	ok_cam: bool
	meta.camera, ok_cam = bin_read_val(&r, Packed_Orbit_Camera)
	diff_active_u8, ok_da := bin_read_val(&r, u8)
	diff_mode_u8, ok_dm := bin_read_val(&r, u8)
	ok_dvm := true
	if version >= 2 {
		_, ok_dvm = bin_read_val(&r, u8) // legacy design_view_mode slot
	}
	hidden_bits: [INLINE_BODY_FLAGS / 8]u8
	ok_hb := true
	if version >= 3 {
		ok_hb = bin_read_bytes(&r, &hidden_bits[0], len(hidden_bits))
		meta.has_hidden = ok_hb
	}
	last_file, ok_lf := bin_read_string(&r, str_allocator, 4096)
	if !ok_sf || !ok_sb || !ok_cam || !ok_da || !ok_dm || !ok_dvm || !ok_hb || !ok_lf ||
	   diff_mode_u8 > u8(max(Diff_Mode)) {
		return false
	}
	for i in 0 ..< INLINE_BODY_FLAGS {
		meta.selected_parts[i] = (sel_bits[i >> 3] & (u8(1) << u8(i & 7))) != 0
		if version >= 3 {
			meta.hidden_parts[i] = (hidden_bits[i >> 3] & (u8(1) << u8(i & 7))) != 0
		}
	}
	meta.diff_active = diff_active_u8 != 0
	meta.diff_mode = Diff_Mode(diff_mode_u8)
	meta.last_file_path = last_file

	next_item_id, ok1 := bin_read_val(&r, u32)
	next_part_group_id, ok2 := bin_read_val(&r, u32)
	selected_item, ok3 := bin_read_val(&r, u32)
	pan_mm, ok4 := bin_read_val(&r, Vec2_f64)
	zoom, ok5 := bin_read_val(&r, f32)
	item_count, ok6 := bin_read_val(&r, u32)
	if !ok1 || !ok2 || !ok3 || !ok4 || !ok5 || !ok6 || item_count > 65536 {
		return false
	}

	new_items := make([dynamic]Flat_Item, 0, int(item_count), vs.allocator)
	for _ in 0 ..< item_count {
		id, o_id := bin_read_val(&r, u32)
		parent_id, o_pid := bin_read_val(&r, u32)
		kind_u8, o_k := bin_read_val(&r, u8)
		sel_u8, o_sel := bin_read_val(&r, u8)
		pos_mm, o_pos := bin_read_val(&r, Vec2_f64)
		rot_deg, o_rot := bin_read_val(&r, f64)
		size_mm, o_sz := bin_read_val(&r, Vec2_f64)
		sheet_rank, o_sr := bin_read_val(&r, u16)
		body_id, o_bid := bin_read_val(&r, u32)
		face_id, o_fid := bin_read_val(&r, u32)
		comp_idx, o_cid := bin_read_val(&r, u32)
		qty, o_qty := bin_read_val(&r, u32)
		flip_u8, o_fl := bin_read_val(&r, u8)
		pg_id, o_pg := bin_read_val(&r, u32)
		if !o_id || !o_pid || !o_k || !o_sel || !o_pos || !o_rot || !o_sz || !o_sr ||
		   !o_bid || !o_fid || !o_cid || !o_qty || !o_fl || !o_pg || kind_u8 > u8(Flat_Item_Kind.Group) {
			delete(new_items)
			return false
		}

		comp_tok, o_tok := bin_read_string(&r, context.temp_allocator)
		part_name, o_pn := bin_read_string(&r, context.temp_allocator)
		dk_u8, o_dk := bin_read_val(&r, u8)
		stale_u8, o_st := bin_read_val(&r, u8)
		dw, o_dw := bin_read_val(&r, f64)
		dh, o_dh := bin_read_val(&r, f64)
		la_u8, o_la := bin_read_val(&r, u8)
		th, o_th := bin_read_val(&r, f64)
		glen, o_gl := bin_read_val(&r, u8)
		if !o_tok || !o_pn || !o_dk || !o_st || !o_dw || !o_dh || !o_la || !o_th || !o_gl ||
		   dk_u8 > u8(Diff_Kind.Moved) || la_u8 > u8(Label_Anchor.Bottom_Right) || int(glen) > 64 {
			delete(new_items)
			return false
		}

		// Legacy derived glyph text is consumed for alignment and rebuilt from the label or parent.
		gtext: [64]u8
		if glen > 0 && !bin_read_bytes(&r, &gtext[0], int(glen)) {
			delete(new_items)
			return false
		}
		gh, o_gh := bin_read_val(&r, f64)
		if !o_gh {
			delete(new_items)
			return false
		}

		proj, o_proj := proj_face_read(&r, context.temp_allocator)
		has_prev_u8, o_hp := bin_read_val(&r, u8)
		if !o_proj || !o_hp {
			delete(new_items)
			return false
		}
		prev_proj: Proj_Face_2D
		if has_prev_u8 != 0 {
			o_pp: bool
			prev_proj, o_pp = proj_face_read(&r, context.temp_allocator)
			if !o_pp {
				delete(new_items)
				return false
			}
		}

		detached_u8: u8 = 0
		has_pend_u8: u8 = 0
		pending_proj: Proj_Face_2D
		if version >= 2 {
			o_det, o_hp2: bool
			detached_u8, o_det = bin_read_val(&r, u8)
			has_pend_u8, o_hp2 = bin_read_val(&r, u8)
			if !o_det || !o_hp2 {
				delete(new_items)
				return false
			}
			if has_pend_u8 != 0 {
				o_pproj: bool
				pending_proj, o_pproj = proj_face_read(&r, context.temp_allocator)
				if !o_pproj {
					delete(new_items)
					return false
				}
			}
		}

		kind := Flat_Item_Kind(kind_u8)
		proj_id := PROJ_ID_NONE
		prev_id := PROJ_ID_NONE
		pend_id := PROJ_ID_NONE
		if kind == .Part {
			proj_id = proj_pool_intern(&vs.proj_pool, proj)
			if has_prev_u8 != 0 { prev_id = proj_pool_intern(&vs.proj_pool, prev_proj) }
			if has_pend_u8 != 0 { pend_id = proj_pool_intern(&vs.proj_pool, pending_proj) }
		}
		tok_id := str_pool_intern(&vs.str_pool, comp_tok)
		name_id := str_pool_intern(&vs.str_pool, part_name)

		append(&new_items, Flat_Item{
			id              = id,
			parent_id       = parent_id,
			kind            = kind,
			selected        = sel_u8 != 0,
			pos_mm          = pos_mm,
			rot_deg         = rot_deg,
			size_mm         = size_mm,
			sheet_rank      = sheet_rank,
			source_body_id  = body_id,
			source_face_id  = face_id,
			source_comp_idx = comp_idx,
			qty             = qty,
			flipped_side    = flip_u8 != 0,
			part_group_id   = pg_id,
			token_str_id    = tok_id,
			name_str_id     = name_id,
			proj_id         = proj_id,
			prev_proj_id    = prev_id,
			pending_proj_id = pend_id,
			diff_kind       = Diff_Kind(dk_u8),
			stale           = stale_u8 != 0,
			delta_w_mm      = dw,
			delta_h_mm      = dh,
			label_anchor    = Label_Anchor(la_u8),
			text_height_mm  = th,
			geom_height_mm  = gh,
			detached        = detached_u8 != 0,
			arrival_t       = 1.0,
		})
	}

	delete(vs.items)
	vs.items = new_items
	clear(&vs.curves)
	clear(&vs.art_nodes)
	contour_table_clear(&vs.contours)
	vs.next_item_id = next_item_id
	vs.next_part_group_id = next_part_group_id
	vs.selected_item = selected_item
	vs.hovered_item = FLAT_ITEM_NONE
	vs.pan_mm = pan_mm
	vs.zoom = zoom
	vector_space_recompute_ids(vs)

	if meta_out != nil {
		meta_out^ = meta
	}
	return true
}

plyp_parse_project_v1 :: proc(raw: []u8) -> (out: PLYP_Project_Data, ok: bool) {
	if len(raw) < size_of(PLYP_Header) {
		return {}, false
	}
	hdr: PLYP_Header
	mem.copy(&hdr, raw_data(raw), size_of(PLYP_Header))
	if hdr.magic != PLYP_MAGIC || hdr.version != PLYP_VERSION_V1 {
		return {}, false
	}
	if hdr.curr_label_len > 4096 || hdr.prev_label_len > 4096 {
		return {}, false
	}

	pos := u64(size_of(PLYP_Header))
	rem := u64(len(raw)) - pos
	need := hdr.scene_size + u64(hdr.curr_label_len) + hdr.curr_brp0_size + u64(hdr.prev_label_len) + hdr.prev_brp0_size
	if need > rem || hdr.scene_size < 8 {
		return {}, false
	}

	out.scene_bytes = raw[pos : pos + hdr.scene_size]
	pos += hdr.scene_size

	if (hdr.flags & PLYP_FLAG_HAS_CURR_BRP0) != 0 {
		if hdr.curr_brp0_size == 0 { return {}, false }
		out.has_curr = true
		if hdr.curr_label_len > 0 {
			out.curr_label = string(raw[pos : pos + u64(hdr.curr_label_len)])
			pos += u64(hdr.curr_label_len)
		}
		out.curr_brp0 = raw[pos : pos + hdr.curr_brp0_size]
		pos += hdr.curr_brp0_size
	}
	if (hdr.flags & PLYP_FLAG_HAS_PREV_BRP0) != 0 {
		if hdr.prev_brp0_size == 0 { return {}, false }
		out.has_prev = true
		if hdr.prev_label_len > 0 {
			out.prev_label = string(raw[pos : pos + u64(hdr.prev_label_len)])
			pos += u64(hdr.prev_label_len)
		}
		out.prev_brp0 = raw[pos : pos + hdr.prev_brp0_size]
		pos += hdr.prev_brp0_size
	}
	return out, true
}

// --- PLYP v2 Bulk SoA Project Serialization (SPMD Multi-Core) & Parsing ---

// Optional trailer after the blob section. Parent-before-child records keep
// sibling order without serializing UI pointers, search buffers or transient IDs.
PLYP_FLAG_LAYOUT :: u32(1 << 2)
PLYP_FLAG_STUDIOS :: u32(1 << 3)
PLYP_Studios :: struct #align(8) {
	magic, version, size: u32,
	active: Studio_Kind,
	instructions: PLYP_Layout,
}
PLYP_Layout_Node :: struct {
	id, parent: u32,
	weight: f32,
	axis, side, count, selected: u8,
	kinds: [16]u8,
}
PLYP_Layout :: struct {
	version, count, focused, zoom: u32,
	nodes: [64]PLYP_Layout_Node,
}
#assert(size_of(PLYP_Layout) == 2064)

plyp_pack_layout :: proc(pt: ^Panel_Tree) -> (layout: PLYP_Layout) {
	layout.version, layout.focused, layout.zoom = 1, pt.focused, pt.zoom_root
	visit :: proc(pt: ^Panel_Tree, id: u32, dst: ^PLYP_Layout) {
		n := &pt.nodes[id]
		rec := &dst.nodes[dst.count]
		dst.count += 1
		rec.id, rec.parent, rec.weight = id, n.parent, n.pct_of_parent
		rec.axis, rec.side = u8(n.split_axis), u8(n.tab_side)
		if n.first == PANEL_NULL {
			rec.count, rec.selected = u8(n.tab_count), u8(n.selected_tab)
			for i in 0 ..< n.tab_count { rec.kinds[i] = u8(n.tabs[i].kind) }
		}
		for child := n.first; child != PANEL_NULL; child = pt.nodes[child].next {
			visit(pt, child, dst)
		}
	}
	visit(pt, pt.root, &layout)
	return
}

plyp_restore_layout :: proc(layout: ^PLYP_Layout, dest: ^Panel_Tree) -> bool {
	if layout.version != 1 || layout.count == 0 || layout.count > len(layout.nodes) { return false }
	pt := Panel_Tree{root = layout.nodes[0].id, focused = layout.focused, zoom_root = layout.zoom}
	for rec, i in layout.nodes[:layout.count] {
		if rec.id >= PANEL_POOL_MAX || pt.nodes[rec.id].alive || rec.axis > 1 || rec.side > 1 ||
		   !(rec.weight > 0 && rec.weight <= 1.001) || rec.count > PANEL_MAX_TABS { return false }
		if i == 0 {
			if rec.parent != PANEL_NULL { return false }
		} else if !panel_is_valid(&pt, rec.parent) || pt.nodes[rec.parent].tab_count != 0 { return false }
		n := &pt.nodes[rec.id]
		n^ = Panel_Node{alive = true, first = PANEL_NULL, last = PANEL_NULL, prev = PANEL_NULL,
			next = PANEL_NULL, parent = PANEL_NULL, split_axis = UI_Axis(rec.axis),
			pct_of_parent = rec.weight, tab_side = Panel_Tab_Side(rec.side),
			tab_count = int(rec.count), selected_tab = int(rec.selected)}
		for k in 0 ..< n.tab_count {
			if rec.kinds[k] > u8(max(View_Kind)) { return false }
			// Old Overlay tabs open in Arrange. Keep BOM at its original ID.
			n.tabs[k] = {panel_next_view_id(&pt), rec.kinds[k] == 8 ? .Vector_Space : View_Kind(rec.kinds[k])}
		}
		if i > 0 { panel_link_child_back(&pt, rec.parent, rec.id) }
	}
	if valid, _ := panel_tree_verify_invariants(&pt); !valid { return false }
	dest^ = pt
	return true
}

PLYP2_Serialize_Input :: struct {
	layout: PLYP_Layout,
	studios: PLYP_Studios,
	str_pool:     ^String_Pool,
	proj_pool:    ^Proj_Pool,
	versions:     ^Version_Store,
	meta:         Version_Meta,
	items:        []Packed_Flat_Item,
	artwork:      Packed_Artwork,
	curr_blob_id: u32,
	prev_blob_id: u32,
	blobs:        []PLYP2_Blob_Input,
}

PLYP2_Copy_Task :: struct {
	dst_offset: int,
	src:        rawptr,
	size:       int,
}

plyp2_plan_slice :: proc(tasks: ^[dynamic]PLYP2_Copy_Task, cursor: ^int, s: []$T) {
	if len(s) == 0 { return }
	byte_len := len(s) * size_of(T)
	append(tasks, PLYP2_Copy_Task{
		dst_offset = cursor^,
		src        = raw_data(s),
		size       = byte_len,
	})
	cursor^ = align_up_int(cursor^ + byte_len, 8)
}

plyp2_build_copy_plan :: proc(
	inp: ^PLYP2_Serialize_Input,
	allocator := context.temp_allocator,
) -> (
	hdr: PLYP2_Header,
	total_bytes: int,
	tasks: []PLYP2_Copy_Task,
) {
	task_list := make([dynamic]PLYP2_Copy_Task, 0, 128, allocator)
	cursor := align_up_int(size_of(PLYP2_Header), 8)

	// 1. String_Pool section
	sp := inp.str_pool
	sp_off := cursor
	sp_hdr := new(PLYP2_String_Pool_Hdr, allocator)
	sp_hdr^ = PLYP2_String_Pool_Hdr{
		str_count = u32(len(sp.hashes)),
		bytes_len = u32(len(sp.bytes)),
	}
	append(&task_list, PLYP2_Copy_Task{dst_offset = cursor, src = sp_hdr, size = size_of(PLYP2_String_Pool_Hdr)})
	cursor += align_up_int(size_of(PLYP2_String_Pool_Hdr), 8)
	plyp2_plan_slice(&task_list, &cursor, sp.hashes[:])
	plyp2_plan_slice(&task_list, &cursor, sp.offsets[:])
	plyp2_plan_slice(&task_list, &cursor, sp.lengths[:])
	plyp2_plan_slice(&task_list, &cursor, sp.bytes[:])
	sp_size := cursor - sp_off

	// 2. Proj_Pool section (unique component projections serialized once)
	pp := inp.proj_pool
	pp_off := cursor
	pp_hdr := new(PLYP2_Proj_Pool_Hdr, allocator)
	pp_hdr^ = PLYP2_Proj_Pool_Hdr{
		next_id    = pp.next_id,
		proj_count = u32(len(pp.ids)),
		loop_count = u32(len(pp.loops)),
		seg_count  = u32(len(pp.segs)),
		pt_count   = u32(len(pp.pts_x)),
	}
	append(&task_list, PLYP2_Copy_Task{dst_offset = cursor, src = pp_hdr, size = size_of(PLYP2_Proj_Pool_Hdr)})
	cursor += align_up_int(size_of(PLYP2_Proj_Pool_Hdr), 8)
	plyp2_plan_slice(&task_list, &cursor, pp.ids[:])
	plyp2_plan_slice(&task_list, &cursor, pp.hashes[:])
	plyp2_plan_slice(&task_list, &cursor, pp.face_ids[:])
	plyp2_plan_slice(&task_list, &cursor, pp.bases[:])
	plyp2_plan_slice(&task_list, &cursor, pp.bboxes[:])
	plyp2_plan_slice(&task_list, &cursor, pp.loop_start[:])
	plyp2_plan_slice(&task_list, &cursor, pp.loop_count[:])
	plyp2_plan_slice(&task_list, &cursor, pp.loops[:])
	plyp2_plan_slice(&task_list, &cursor, pp.segs[:])
	plyp2_plan_slice(&task_list, &cursor, pp.pts_x[:])
	plyp2_plan_slice(&task_list, &cursor, pp.pts_y[:])
	pp_size := cursor - pp_off

	// 3. Current Scene (PLYS v4 POD Flat_Items)
	sc_off := cursor
	sc_hdr := new(PLYP2_Scene_Hdr, allocator)
	sc_hdr^ = PLYP2_Scene_Hdr{
		meta       = inp.meta,
		item_count = u32(len(inp.items)),
		art_count = u32(len(inp.artwork.edges)),
	}
	append(&task_list, PLYP2_Copy_Task{dst_offset = cursor, src = sc_hdr, size = size_of(PLYP2_Scene_Hdr)})
	cursor += align_up_int(size_of(PLYP2_Scene_Hdr), 8)
	plyp2_plan_slice(&task_list, &cursor, inp.items)
	if len(inp.artwork.edges) != 0 {
		info := new([2]u32,allocator)
		info^ = {u32(len(inp.artwork.nodes)),inp.artwork.next_node_id}
		plyp2_plan_slice(&task_list,&cursor,info[:])
		plyp2_plan_slice(&task_list,&cursor,inp.artwork.nodes)
		plyp2_plan_slice(&task_list,&cursor,inp.artwork.edges)
	}
	sc_size := cursor - sc_off

	// 4. Version_Store SoA section
	vs := inp.versions
	ver_off := cursor
	ver_hdr := new(PLYP2_Versions_Hdr, allocator)
	ver_hdr^ = PLYP2_Versions_Hdr{
		next_version_id = vs.next_version_id,
		active_id       = vs.active_id,
		version_count   = u32(len(vs.ids)),
		total_items     = u32(len(vs.items.id)),
	}
	append(&task_list, PLYP2_Copy_Task{dst_offset = cursor, src = ver_hdr, size = size_of(PLYP2_Versions_Hdr)})
	cursor += align_up_int(size_of(PLYP2_Versions_Hdr), 8)
	plyp2_plan_slice(&task_list, &cursor, vs.ids[:])
	plyp2_plan_slice(&task_list, &cursor, vs.parent_ids[:])
	plyp2_plan_slice(&task_list, &cursor, vs.timestamps_unix[:])
	plyp2_plan_slice(&task_list, &cursor, vs.triggers[:])
	plyp2_plan_slice(&task_list, &cursor, vs.label_str_ids[:])
	plyp2_plan_slice(&task_list, &cursor, vs.content_hashes[:])
	plyp2_plan_slice(&task_list, &cursor, vs.curr_blob_ids[:])
	plyp2_plan_slice(&task_list, &cursor, vs.prev_blob_ids[:])
	plyp2_plan_slice(&task_list, &cursor, vs.metas[:])
	plyp2_plan_slice(&task_list, &cursor, vs.item_starts[:])
	plyp2_plan_slice(&task_list, &cursor, vs.item_counts[:])

	plyp2_plan_slice(&task_list, &cursor, vs.items.id[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.parent_id[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.proj_id[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.prev_proj_id[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.pending_proj_id[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.token_str_id[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.name_str_id[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.source_body_id[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.source_face_id[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.source_comp_idx[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.qty[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.part_group_id[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.sheet_rank[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.kind[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.flags[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.diff_kind[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.label_anchor[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.pos_x[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.pos_y[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.rot_deg[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.size_x[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.size_y[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.delta_w_mm[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.delta_h_mm[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.text_height_mm[:])
	ver_size := cursor - ver_off

	// 5. Deduplicated B-Rep Blobs section (bounded reads from the original project)
	blobs_off := cursor
	n_blobs := len(inp.blobs)
	descs: []PLYP2_Blob_Desc
	if n_blobs > 0 {
		descs = make([]PLYP2_Blob_Desc, n_blobs, allocator)
		desc_bytes := n_blobs * size_of(PLYP2_Blob_Desc)
		append(&task_list, PLYP2_Copy_Task{dst_offset = cursor, src = raw_data(descs), size = desc_bytes})
		cursor += align_up_int(desc_bytes, 8)

		CHUNK_BYTES :: 4 * 1024 * 1024
		for b, bi in inp.blobs {
			lbl_rel := u64(cursor - blobs_off)
			if len(b.label) > 0 {
				append(&task_list, PLYP2_Copy_Task{dst_offset = cursor, src = raw_data(b.label), size = len(b.label)})
				cursor = align_up_int(cursor + len(b.label), 8)
			}
			dat_rel := u64(cursor - blobs_off)
			if len(b.bytes) > 0 {
				off := 0
				for off < len(b.bytes) {
					sz := min(CHUNK_BYTES, len(b.bytes) - off)
					append(&task_list, PLYP2_Copy_Task{
						dst_offset = cursor + off,
						src        = &b.bytes[off],
						size       = sz,
					})
					off += sz
				}
				cursor = align_up_int(cursor + len(b.bytes), 8)
			}
			descs[bi] = PLYP2_Blob_Desc{
				id           = b.id,
				label_len    = u32(len(b.label)),
				hash         = b.hash,
				label_offset = lbl_rel,
				data_offset  = dat_rel,
				data_size    = u64(len(b.bytes)),
			}
		}
	}
	blobs_size := cursor - blobs_off

	flags := u32(0)
	if inp.layout.version != 0 {
		flags |= PLYP_FLAG_LAYOUT
		append(&task_list, PLYP2_Copy_Task{dst_offset = cursor, src = &inp.layout, size = size_of(PLYP_Layout)})
		cursor += size_of(PLYP_Layout)
	}
	if inp.studios.version != 0 {
		flags |= PLYP_FLAG_STUDIOS
		cursor = align_up_int(cursor, 8)
		append(&task_list, PLYP2_Copy_Task{dst_offset = cursor, src = &inp.studios, size = size_of(PLYP_Studios)})
		cursor += size_of(PLYP_Studios)
	}
	if inp.curr_blob_id != 0 { flags |= PLYP_FLAG_HAS_CURR_BRP0 }
	if inp.prev_blob_id != 0 { flags |= PLYP_FLAG_HAS_PREV_BRP0 }

	hdr = PLYP2_Header{
		magic              = PLYP_MAGIC,
		version            = PLYP_VERSION,
		flags              = flags,
		active_version_id  = vs.active_id,
		curr_blob_id       = inp.curr_blob_id,
		prev_blob_id       = inp.prev_blob_id,
		blob_count         = u32(n_blobs),
		version_count      = u32(len(vs.ids)),
		string_pool_offset = u64(sp_off),
		string_pool_size   = u64(sp_size),
		proj_pool_offset   = u64(pp_off),
		proj_pool_size     = u64(pp_size),
		scene_offset       = u64(sc_off),
		scene_size         = u64(sc_size),
		versions_offset    = u64(ver_off),
		versions_size      = u64(ver_size),
		blobs_offset       = u64(blobs_off),
		blobs_size         = u64(blobs_size),
	}
	return hdr, cursor, task_list[:]
}

PLYP_Unpack_Result :: struct {
	layout: PLYP_Layout,
	studios: PLYP_Studios,
	is_v1:           bool,
	meta:            Version_Meta,
	legacy_last_dir: string,
	curr_blob_id:    u32,
	prev_blob_id:    u32,
	blobs:           [dynamic]PLYP2_Parsed_Blob,
}

plyp_parse_and_unpack :: proc(
	raw: []u8,
	vs: ^Vector_Space_State,
	vstore: ^Version_Store,
	allocator := context.allocator,
) -> (res: PLYP_Unpack_Result, ok: bool) {
	if len(raw) < 8 {
		return {}, false
	}
	magic := (cast(^u32)raw_data(raw))^
	ver := (cast(^u32)(&raw[4]))^
	if magic != PLYP_MAGIC {
		return {}, false
	}

	res.blobs = make([dynamic]PLYP2_Parsed_Blob, 0, 4, allocator)

	if ver == PLYP_VERSION_V1 {
		v1, ok1 := plyp_parse_project_v1(raw)
		if !ok1 {
			delete(res.blobs)
			return {}, false
		}
		res.is_v1 = true
		legacy_meta: Scene_Meta
		if !scene_deserialize_v1_v3(v1.scene_bytes, vs, &legacy_meta, context.temp_allocator) {
			delete(res.blobs)
			return {}, false
		}
		res.meta = Version_Meta{
			pan_mm             = vs.pan_mm,
			camera             = legacy_meta.camera,
			selected_face      = legacy_meta.selected_face,
			next_item_id       = vs.next_item_id,
			next_part_group_id = vs.next_part_group_id,
			selected_item      = vs.selected_item,
			last_file_str_id   = str_pool_intern(&vs.str_pool, legacy_meta.last_file_path),
			zoom               = vs.zoom,
			diff_active        = legacy_meta.diff_active ? 1 : 0,
			diff_mode          = u8(legacy_meta.diff_mode),
		}
		if legacy_meta.has_hidden { res.meta.flags += {.Has_Hidden} }
		for i in 0 ..< INLINE_BODY_FLAGS {
			if legacy_meta.selected_parts[i] { res.meta.selected_bits[i >> 3] |= u8(1) << u8(i & 7) }
			if legacy_meta.hidden_parts[i] { res.meta.hidden_bits[i >> 3] |= u8(1) << u8(i & 7) }
		}
		next_bid: u32 = 0
		if v1.has_curr {
			next_bid += 1
			res.curr_blob_id = next_bid
			append(&res.blobs, PLYP2_Parsed_Blob{
				id    = next_bid,
				hash  = hash_bytes_simd(v1.curr_brp0),
				label = v1.curr_label,
				bytes = v1.curr_brp0,
			})
		}
		if v1.has_prev {
			next_bid += 1
			res.prev_blob_id = next_bid
			append(&res.blobs, PLYP2_Parsed_Blob{
				id    = next_bid,
				hash  = hash_bytes_simd(v1.prev_brp0),
				label = v1.prev_label,
				bytes = v1.prev_brp0,
			})
		}
		version_store_clear(vstore)
		return res, true
	}

	if (ver != 2 && ver != PLYP_VERSION) || len(raw) < size_of(PLYP2_Header) {
		delete(res.blobs)
		return {}, false
	}

	hdr: PLYP2_Header
	mem.copy(&hdr, raw_data(raw), size_of(PLYP2_Header))
	check_range :: proc(total: int, off, sz: u64) -> bool {
		return off <= u64(total) && sz <= u64(total) - off
	}
	if !check_range(len(raw), hdr.string_pool_offset, hdr.string_pool_size) ||
	   !check_range(len(raw), hdr.proj_pool_offset, hdr.proj_pool_size) ||
	   !check_range(len(raw), hdr.scene_offset, hdr.scene_size) ||
	   !check_range(len(raw), hdr.versions_offset, hdr.versions_size) ||
	   !check_range(len(raw), hdr.blobs_offset, hdr.blobs_size) {
		delete(res.blobs)
		return {}, false
	}

	if hdr.flags & PLYP_FLAG_LAYOUT != 0 {
		offset := hdr.blobs_offset + hdr.blobs_size
		if check_range(len(raw), offset, size_of(PLYP_Layout)) {
			mem.copy(&res.layout, &raw[offset], size_of(PLYP_Layout))
		}
	}
	if hdr.flags & PLYP_FLAG_STUDIOS != 0 {
		offset := hdr.blobs_offset + hdr.blobs_size
		if hdr.flags & PLYP_FLAG_LAYOUT != 0 { offset += size_of(PLYP_Layout) }
		offset = (offset + 7) & ~u64(7)
		if !check_range(len(raw), offset, size_of(PLYP_Studios)) {
			delete(res.blobs)
			return {}, false
		}
		mem.copy(&res.studios, &raw[offset], size_of(PLYP_Studios))
		if !studio_validate(&res.studios) {
			delete(res.blobs)
			return {}, false
		}
	}

	// 1. String_Pool
	{
		sr := Bin_Reader{data = raw[hdr.string_pool_offset : hdr.string_pool_offset + hdr.string_pool_size]}
		shdr, ok_sh := bin_read_val(&sr, PLYP2_String_Pool_Hdr)
		if !ok_sh || shdr.str_count > 1_000_000 || shdr.bytes_len > 64 * 1024 * 1024 {
			delete(res.blobs)
			return {}, false
		}
		bin_read_align8(&sr)
		str_pool_clear(&vs.str_pool)
		if !bin_read_dyn_slice(&sr, &vs.str_pool.hashes, int(shdr.str_count)) ||
		   !bin_read_dyn_slice(&sr, &vs.str_pool.offsets, int(shdr.str_count)) ||
		   !bin_read_dyn_slice(&sr, &vs.str_pool.lengths, int(shdr.str_count)) ||
		   !bin_read_dyn_slice(&sr, &vs.str_pool.bytes, int(shdr.bytes_len)) {
			delete(res.blobs)
			return {}, false
		}
		str_pool_rebuild_index(&vs.str_pool)
	}

	// 2. Proj_Pool
	{
		pr := Bin_Reader{data = raw[hdr.proj_pool_offset : hdr.proj_pool_offset + hdr.proj_pool_size]}
		phdr, ok_ph := bin_read_val(&pr, PLYP2_Proj_Pool_Hdr)
		if !ok_ph || phdr.proj_count > 1_000_000 || phdr.loop_count > 4_000_000 || phdr.seg_count > 16_000_000 || phdr.pt_count > 32_000_000 {
			delete(res.blobs)
			return {}, false
		}
		bin_read_align8(&pr)
		proj_pool_clear(&vs.proj_pool)
		vs.proj_pool.next_id = phdr.next_id
		pc := int(phdr.proj_count)
		lc := int(phdr.loop_count)
		sc := int(phdr.seg_count)
		ptc := int(phdr.pt_count)
		if !bin_read_dyn_slice(&pr, &vs.proj_pool.ids, pc) ||
		   !bin_read_dyn_slice(&pr, &vs.proj_pool.hashes, pc) ||
		   !bin_read_dyn_slice(&pr, &vs.proj_pool.face_ids, pc) ||
		   !bin_read_dyn_slice(&pr, &vs.proj_pool.bases, pc) ||
		   !bin_read_dyn_slice(&pr, &vs.proj_pool.bboxes, pc) ||
		   !bin_read_dyn_slice(&pr, &vs.proj_pool.loop_start, pc) ||
		   !bin_read_dyn_slice(&pr, &vs.proj_pool.loop_count, pc) ||
		   !bin_read_dyn_slice(&pr, &vs.proj_pool.loops, lc) ||
		   !bin_read_dyn_slice(&pr, &vs.proj_pool.segs, sc) ||
		   !bin_read_dyn_slice(&pr, &vs.proj_pool.pts_x, ptc) ||
		   !bin_read_dyn_slice(&pr, &vs.proj_pool.pts_y, ptc) {
			delete(res.blobs)
			return {}, false
		}
		proj_pool_rebuild_id_map(&vs.proj_pool)
	}

	// 3. Current Scene
	{
		scr := Bin_Reader{data = raw[hdr.scene_offset : hdr.scene_offset + hdr.scene_size]}
		shdr, ok_sc := bin_read_val(&scr, PLYP2_Scene_Hdr)
		if !ok_sc || shdr.item_count > 4_000_000 || int(shdr.meta.diff_mode) > int(max(Diff_Mode)) {
			delete(res.blobs)
			return {}, false
		}
		bin_read_align8(&scr)
		// Validate the complete section before reserving the expanded scene.
		// Decode directly from the file without another scene-sized scratch array.
		count := int(shdr.item_count)
		if scr.pos > len(scr.data) || count > (len(scr.data)-scr.pos)/size_of(Packed_Flat_Item) {
			delete(res.blobs)
			return {}, false
		}
		clear(&vs.items)
		clear(&vs.curves)
		clear(&vs.art_nodes)
		contour_table_clear(&vs.contours)
		for _ in 0 ..< count {
			p,ok_item := bin_read_val(&scr,Packed_Flat_Item)
			alignment := p.label_anchor & TEXT_ALIGN_MASK
			if !ok_item || (ver == 3 && p.kind == PACKED_ART) || !draw_record_valid(p) || p.diff_kind > u8(Diff_Kind.Moved) ||
			   (p.label_anchor &~ TEXT_ALIGN_MASK) > u8(Label_Anchor.Bottom_Right) ||
			   alignment > TEXT_RIGHT || (alignment != 0 && p.kind != u8(Flat_Item_Kind.Label)) {
				delete(res.blobs)
				return {}, false
			}
			restore_workspace_item(vs, p)
		}
		if ver == 3 && shdr.art_count != 0 {
			if shdr.art_count > 4_000_000-shdr.item_count || !art_read_snapshot(vs,&scr,int(shdr.art_count)) {
				delete(res.blobs)
				return {}, false
			}
		}
		vs.next_item_id = shdr.meta.next_item_id
		vs.next_part_group_id = shdr.meta.next_part_group_id
		vs.selected_item = shdr.meta.selected_item
		vs.hovered_item = FLAT_ITEM_NONE
		vs.pan_mm = shdr.meta.pan_mm
		vs.zoom = shdr.meta.zoom
		res.meta = shdr.meta
	}

	// 4. Version_Store
	{
		vr := Bin_Reader{data = raw[hdr.versions_offset : hdr.versions_offset + hdr.versions_size]}
		vhdr, ok_vh := bin_read_val(&vr, PLYP2_Versions_Hdr)
		if !ok_vh || vhdr.version_count > 65536 || vhdr.total_items > 4_000_000 {
			delete(res.blobs)
			return {}, false
		}
		bin_read_align8(&vr)
		version_store_clear(vstore)
		vstore.next_version_id = vhdr.next_version_id
		vstore.active_id = vhdr.active_id
		vc := int(vhdr.version_count)
		tc := int(vhdr.total_items)
		if !bin_read_dyn_slice(&vr, &vstore.ids, vc) ||
		   !bin_read_dyn_slice(&vr, &vstore.parent_ids, vc) ||
		   !bin_read_dyn_slice(&vr, &vstore.timestamps_unix, vc) ||
		   !bin_read_dyn_slice(&vr, &vstore.triggers, vc) ||
		   !bin_read_dyn_slice(&vr, &vstore.label_str_ids, vc) ||
		   !bin_read_dyn_slice(&vr, &vstore.content_hashes, vc) ||
		   !bin_read_dyn_slice(&vr, &vstore.curr_blob_ids, vc) ||
		   !bin_read_dyn_slice(&vr, &vstore.prev_blob_ids, vc) ||
		   !bin_read_dyn_slice(&vr, &vstore.metas, vc) ||
		   !bin_read_dyn_slice(&vr, &vstore.item_starts, vc) ||
		   !bin_read_dyn_slice(&vr, &vstore.item_counts, vc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.id, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.parent_id, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.proj_id, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.prev_proj_id, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.pending_proj_id, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.token_str_id, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.name_str_id, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.source_body_id, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.source_face_id, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.source_comp_idx, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.qty, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.part_group_id, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.sheet_rank, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.kind, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.flags, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.diff_kind, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.label_anchor, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.pos_x, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.pos_y, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.rot_deg, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.size_x, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.size_y, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.delta_w_mm, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.delta_h_mm, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.text_height_mm, tc) {
			delete(res.blobs)
			return {}, false
		}
	}

	// 5. B-Rep Blobs (zero-copy slice descriptors into raw)
	if hdr.blob_count > 0 {
		if hdr.blob_count > 4096 {
			delete(res.blobs)
			return {}, false
		}
		bsec := raw[hdr.blobs_offset : hdr.blobs_offset + hdr.blobs_size]
		desc_bytes := int(hdr.blob_count) * size_of(PLYP2_Blob_Desc)
		if len(bsec) < desc_bytes {
			delete(res.blobs)
			return {}, false
		}
		descs := make([]PLYP2_Blob_Desc, int(hdr.blob_count), context.temp_allocator)
		mem.copy(raw_data(descs), raw_data(bsec), desc_bytes)
		for d in descs {
			if d.label_len > 4096 ||
			   d.label_offset > u64(len(bsec)) || u64(d.label_len) > u64(len(bsec)) - d.label_offset ||
			   d.data_offset > u64(len(bsec)) || d.data_size > u64(len(bsec)) - d.data_offset {
				delete(res.blobs)
				return {}, false
			}
			lbl := (d.label_len > 0) ? string(bsec[d.label_offset : d.label_offset + u64(d.label_len)]) : ""
			dat := (d.data_size > 0) ? bsec[d.data_offset : d.data_offset + d.data_size] : nil
			append(&res.blobs, PLYP2_Parsed_Blob{
				id    = d.id,
				hash  = d.hash,
				label = lbl,
				bytes = dat,
			})
		}
	}

	res.curr_blob_id = hdr.curr_blob_id
	res.prev_blob_id = hdr.prev_blob_id
	vector_space_recompute_ids(vs)
	return res, true
}

// v3 keeps the existing flat-item and history sections. Current artwork
// has one position per node and one analytic record per segment, in path
// order. The original slot preserves picking order and branch pairing.
Packed_Artwork :: struct {
	nodes: []Art_Node,
	edges: []Packed_Art_Edge,
	next_node_id: u32,
}

Packed_Art_Edge :: struct {
	u,v: Vec2_f64,
	ends: [2]u32,
	slot,id,parent,group,compound,island: u32,
	kind,layer,flags,pad: u8,
	path_id: u32,
}

art_snapshot :: proc(vs: ^Vector_Space_State,allocator: mem.Allocator) -> Packed_Artwork {
	if len(vs.curves) == 0 { return {} }
	contour_table_sync(vs)
	ct := &vs.contours
	out := Packed_Artwork{nodes=make([]Art_Node,len(vs.art_nodes),allocator),
	                       edges=make([]Packed_Art_Edge,len(vs.curves),allocator),next_node_id=vs.next_node_id}
	copy(out.nodes,vs.art_nodes[:])
	for p in ct.paths {
		for end,j in ct.order[p.first:p.first+p.count] {
			e := &vs.curves[end/2]
			flags := u8(art_selected(e)) | u8(end%2)<<1 | u8(j == 0)<<2 | u8(p.closed)<<3
			out.edges[p.first+j] = {e.u,e.v,e.ends,u32(end/2),e.id,e.parent_id,e.group,e.compound,e.island,
			                        u8(e.kind),u8(e.layer),flags,0,p.id}
		}
	}
	return out
}

art_read_snapshot :: proc(vs: ^Vector_Space_State,r: ^Bin_Reader,n: int) -> bool {
	info,ok := bin_read_val(r,[2]u32)
	if !ok || info.x > 2*u32(n) || info.y == max(u32) || !bin_read_dyn_slice(r,&vs.art_nodes,int(info.x)) { return false }
	if n > (len(r.data)-r.pos)/size_of(Packed_Art_Edge) { return false }
	vs.next_node_id = info.y
	ids := make(map[u32]bool,len(vs.art_nodes),context.temp_allocator)
	for node in vs.art_nodes {
		if node.id == 0 || node.id > info.y || ids[node.id] { return false }
		ids[node.id] = true
	}
	resize(&vs.curves,n)
	seen := make([]bool,n,context.temp_allocator)
	start,prev,path_id := u32(0),u32(0),u32(0)
	closed := false
	for i in 0 ..< n {
		e,valid := bin_read_val(r,Packed_Art_Edge)
		if !valid || int(e.slot) >= n || seen[e.slot] || e.ends.x >= info.x || e.ends.y >= info.x ||
		   e.kind > u8(max(Draw_Kind)) || e.layer > u8(max(Proj_Layer)) || e.flags > 15 { return false }
		seen[e.slot] = true
		side := (e.flags>>1)&1
		if e.flags&4 != 0 {
			if i > 0 && closed && prev != start { return false }
			start,path_id,closed = e.ends[side],e.path_id,e.flags&8 != 0
		} else if i == 0 || path_id != e.path_id || prev != e.ends[side] || closed != (e.flags&8 != 0) { return false }
		prev = e.ends[side~1]
		edge := &vs.curves[e.slot]
		edge^ = {ends=e.ends,u=e.u,v=e.v,id=e.id,parent_id=e.parent,group=e.group,compound=e.compound,
		         island=e.island,kind=Draw_Kind(e.kind),layer=Proj_Layer(e.layer),flags=e.flags&1}
		if !draw_valid(art_to_draw(vs,edge),stored=true) { return false }
	}
	return !closed || prev == start
}
