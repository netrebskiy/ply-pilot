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
	reserved_review:    u8,
	reserved_mode:      u8,
	flags:              bit_set[enum { Has_Hidden, Show_All_Joints }; u8], // Bit 0 was has_hidden.
	external_masks:     u8,
	selected_bits:      [INLINE_BODY_FLAGS / 8]u8,
	hidden_bits:        [INLINE_BODY_FLAGS / 8]u8,
}
#assert(size_of(Version_Meta) % 8 == 0)

Legacy_Columns :: struct {
	id:              []u32,
	parent_id:       []u32,
	proj_id:         []u32,
	prev_proj_id:    []u32,
	pending_proj_id: []u32,
	token_str_id:    []u32,
	name_str_id:     []u32,
	source_body_id:  []u32,
	source_face_id:  []u32,
	source_comp_idx: []u32,
	qty:             []u32,
	part_group_id:   []u32,
	sheet_rank:      []u16,
	kind:            []u8,
	flags:           []u8,
	diff_kind:       []u8,
	label_anchor:    []u8,
	pos_x:           []f64,
	pos_y:           []f64,
	rot_deg:         []f64,
	size_x:          []f64,
	size_y:          []f64,
	delta_w_mm:      []f64,
	delta_h_mm:      []f64,
	text_height_mm:  []f64,
}

History_Block :: [64]u32

history_block_count :: proc(n: int) -> int { return (n+len(History_Block)-1)/len(History_Block) }

history_block :: proc(v: ^Version_Store,b: History_Block) -> u32 {
	if id,ok := v.block_index[b]; ok { return id }
	id := u32(len(v.blocks))
	append(&v.blocks,b)
	v.block_index[b] = id
	return id
}

history_row :: proc(v: ^Version_Store,start,i: int) -> u32 {
	return v.blocks[v.refs[start+i/len(History_Block)]][i%len(History_Block)]
}

Version_Store :: struct {
	blocks: [dynamic]History_Block,
	block_index: map[History_Block]u32,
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
	// Ordered references preserve each workspace, including artwork slots.
	refs: [dynamic]u32,
	rows: [dynamic]Packed_Flat_Item,
	index: map[u64]u32,
}

version_store_init :: proc(vstore: ^Version_Store, allocator := context.allocator,storage: mem.Allocator = {}) {
	columns := storage.procedure != nil ? storage : allocator
	vstore^ = Version_Store{
		allocator       = allocator,
		ids             = make([dynamic]u32, 0, 16, columns),
		parent_ids      = make([dynamic]u32, 0, 16, columns),
		timestamps_unix = make([dynamic]i64, 0, 16, columns),
		triggers        = make([dynamic]Version_Trigger, 0, 16, columns),
		label_str_ids   = make([dynamic]u32, 0, 16, columns),
		content_hashes  = make([dynamic]u64, 0, 16, columns),
		curr_blob_ids   = make([dynamic]u32, 0, 16, columns),
		prev_blob_ids   = make([dynamic]u32, 0, 16, columns),
		metas           = make([dynamic]Version_Meta, 0, 16, columns),
		item_starts     = make([dynamic]u32, 0, 16, columns),
		item_counts     = make([dynamic]u32, 0, 16, columns),
	}
	vstore.blocks = make([dynamic]History_Block,columns)
	vstore.block_index = make(map[History_Block]u32,allocator)
	vstore.refs = make([dynamic]u32,columns)
	vstore.rows = make([dynamic]Packed_Flat_Item,columns)
	vstore.index = make(map[u64]u32,allocator)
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
	delete(vstore.blocks)
	delete(vstore.block_index)
	delete(vstore.refs)
	delete(vstore.rows)
	delete(vstore.index)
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
	clear(&vstore.blocks)
	clear(&vstore.block_index)
	clear(&vstore.refs)
	clear(&vstore.rows)
	clear(&vstore.index)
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
	trigger: Version_Trigger,
	label: string,
	timestamp_unix: i64,
	base: int,dirty: []bool,
) -> u32 {
	if vstore.next_version_id == max(u32) || len(vstore.refs)+vector_space_total_count(vs) > int(max(u32)) {
		log_msg(.Error,"Cannot append version %d with %d references",vstore.next_version_id,len(vstore.refs))
		return 0
	}
	vstore.next_version_id += 1
	new_id := vstore.next_version_id
	label_id := str_pool_intern(&vs.str_pool, label)
	start := u32(len(vstore.refs))
	count := u32(vector_space_total_count(vs))

	m_copy := meta
	h := hash_bytes_simd((^[size_of(Version_Meta)]u8)(&m_copy)[:])
	pair := [2]u32{curr_blob_id, 0}
	h = hash_bytes_simd((^[8]u8)(&pair)[:], h)

	for i in 0..<history_block_count(int(count)) {
		if base >= 0 && !dirty[i] {
			ref := vstore.refs[int(vstore.item_starts[base])+i]
			append(&vstore.refs,ref)
			continue
		}
		block: History_Block
		first := i*len(block)
		for &id,j in block[:min(len(block),int(count)-first)] {
			id = history_intern(vstore,pack_workspace_item(vs,first+j))
		}
		append(&vstore.refs,history_block(vstore,block))
	}
	h = hash_bytes_simd(mem.slice_to_bytes(vstore.refs[start:]),h ~ u64(count))

	append(&vstore.ids, new_id)
	append(&vstore.parent_ids, vstore.active_id)
	append(&vstore.timestamps_unix, timestamp_unix)
	append(&vstore.triggers, trigger)
	append(&vstore.label_str_ids, label_id)
	append(&vstore.content_hashes, h)
	append(&vstore.curr_blob_ids, curr_blob_id)
	append(&vstore.prev_blob_ids, 0)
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
	start := int(vstore.item_starts[slot])
	count := int(vstore.item_counts[slot])
	reserve(&vs.items, count)
	for i in 0..<count { restore_workspace_item(vs,vstore.rows[history_row(vstore,start,i)]) }
}

history_intern :: proc(v: ^Version_Store, item: Packed_Flat_Item) -> u32 {
	p := item
	data := (^[size_of(p)]u8)(&p)[:]
	h := hash_bytes_simd(data)
	for {
		id,found := v.index[h]
		if !found { break }
		if mem.compare(data,(^[size_of(p)]u8)(&v.rows[id])[:]) == 0 { return id }
		h += 1
	}
	id := u32(len(v.rows))
	append(&v.rows,p)
	v.index[h] = id
	return id
}

legacy_row :: proc(it_soa: ^Legacy_Columns,idx: int) -> Packed_Flat_Item {
	return Packed_Flat_Item{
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
}

version_store_delete :: proc(vstore: ^Version_Store, slot: int) {
	version_id := vstore.ids[slot]
	start := int(vstore.item_starts[slot])
	count := history_block_count(int(vstore.item_counts[slot]))

	copy(vstore.refs[start:],vstore.refs[start+count:])
	resize(&vstore.refs,len(vstore.refs)-count)
	old := vstore.rows
	vstore.rows = make([dynamic]Packed_Flat_Item,vstore.ids.allocator)
	clear(&vstore.index)
	remap := make([]u32,len(old),context.temp_allocator)
	blocks := vstore.blocks
	vstore.blocks = make([dynamic]History_Block,vstore.ids.allocator)
	clear(&vstore.block_index)
	for n,i in vstore.item_counts {
		if i == slot { continue }
		at := int(vstore.item_starts[i])
		if i > slot { at -= count }
		for &ref,j in vstore.refs[at:][:history_block_count(int(n))] {
			block := blocks[ref]
			for &id in block[:min(len(block),int(n)-j*len(block))] {
				if remap[id] == 0 { remap[id] = history_intern(vstore,old[id])+1 }
				id = remap[id]-1
			}
			ref = history_block(vstore,block)
		}
	}
	delete(blocks)
	delete(old)
	for &parent in vstore.parent_ids { if parent == version_id { parent = vstore.parent_ids[slot] } }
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
}

version_store_mark_proj_refs :: proc(vstore: ^Version_Store, id_to_slot: []i32, marks: []u8) {
	if vstore == nil || len(marks) == 0 {
		return
	}
	for &p in vstore.rows {
		if p.kind != u8(Flat_Item_Kind.Part) { continue }
		for id in ([3]u32{p.proj_id,p.prev_proj_id,p.pending_proj_id}) {
			if int(id) < len(id_to_slot) && id_to_slot[id] >= 0 { marks[id_to_slot[id]] = 1 }
		}
	}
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
PLYP_VERSION    :: u32(5)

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

Scene_Meta :: struct {
	selected_face:  u32,
	selected_parts: [INLINE_BODY_FLAGS]bool,
	hidden_parts:   [INLINE_BODY_FLAGS]bool,
	has_hidden:     bool,
	camera:         Packed_Orbit_Camera,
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

// Borrow a typed section of the mapped file for the duration of the import.
bin_read_view :: proc(r: ^Bin_Reader,dst: ^[]$T,count: int) -> bool {
	if count < 0 || r.pos > len(r.data) || count > (len(r.data)-r.pos)/size_of(T) { return false }
	ptr := raw_data(r.data[r.pos:])
	if uintptr(ptr)%align_of(T) != 0 { return false }
	dst^ = ([^]T)(ptr)[:count]
	r.pos += count*size_of(T)
	bin_read_align8(r)
	return true
}

bin_read_dyn_slice :: proc(r: ^Bin_Reader, dst: ^[dynamic]$T, count: int) -> bool {
	values: []T
	if !bin_read_view(r,&values,count) { return false }
	resize(dst,count)
	copy(dst^[:],values)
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
	_, ok_da := bin_read_val(&r, u8)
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
	   diff_mode_u8 > 3 {
		return false
	}
	for i in 0 ..< INLINE_BODY_FLAGS {
		meta.selected_parts[i] = (sel_bits[i >> 3] & (u8(1) << u8(i & 7))) != 0
		if version >= 3 {
			meta.hidden_parts[i] = (hidden_bits[i >> 3] & (u8(1) << u8(i & 7))) != 0
		}
	}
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
		_, o_dw := bin_read_val(&r, f64)
		_, o_dh := bin_read_val(&r, f64)
		la_u8, o_la := bin_read_val(&r, u8)
		th, o_th := bin_read_val(&r, f64)
		glen, o_gl := bin_read_val(&r, u8)
		if !o_tok || !o_pn || !o_dk || !o_st || !o_dw || !o_dh || !o_la || !o_th || !o_gl ||
		   dk_u8 > 4 || la_u8 > u8(Label_Anchor.Bottom_Right) || int(glen) > 64 {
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
		if has_prev_u8 != 0 {
			o_pp: bool
			_, o_pp = proj_face_read(&r, context.temp_allocator)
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
		pend_id := PROJ_ID_NONE
		if kind == .Part {
			proj_id = proj_pool_intern(&vs.proj_pool, proj)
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
			proj_id         = pend_id != PROJ_ID_NONE ? pend_id : proj_id,
			missing         = dk_u8 == PACKED_MISSING,
			stale           = stale_u8 != 0 && pend_id == PROJ_ID_NONE,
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
			selected_tab = int(rec.selected)}
		for k in 0 ..< int(rec.count) {
			kind := rec.kinds[k]
			if kind > u8(max(View_Kind)) { return false }
			// Drop retired review tabs, keeping the other tabs and their selection.
			if kind == 4 {
				if k <= int(rec.selected) { n.selected_tab = max(0,n.selected_tab-1) }
				continue
			}
			n.tabs[n.tab_count] = {panel_next_view_id(&pt), kind == 8 ? .Vector_Space : View_Kind(kind)}
			n.tab_count += 1
		}
		if rec.count > 0 && n.tab_count == 0 {
			n.tabs[0] = {panel_next_view_id(&pt), .Inspector}
			n.tab_count = 1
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
	blobs:        []BRep_Blob_Entry,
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
	sp,pp,valid := project_save_pools(inp,allocator)
	if !valid { return {},0,nil }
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
		total_items     = u32(len(vs.refs)),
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

	plyp2_plan_slice(&task_list,&cursor,vs.refs[:])
	block_count := new(u64,allocator)
	block_count^ = u64(len(vs.blocks))
	plyp2_plan_slice(&task_list,&cursor,([^]u64)(block_count)[:1])
	plyp2_plan_slice(&task_list,&cursor,vs.blocks[:])
	plyp2_plan_slice(&task_list,&cursor,vs.rows[:])
	ver_size := cursor - ver_off

	// 5. Deduplicated B-Rep blobs
	blobs_off := cursor
	n_blobs := len(inp.blobs)
	descs: []PLYP2_Blob_Desc
	if n_blobs > 0 {
		descs = make([]PLYP2_Blob_Desc, n_blobs, allocator)
		desc_bytes := n_blobs * size_of(PLYP2_Blob_Desc)
		append(&task_list, PLYP2_Copy_Task{dst_offset = cursor, src = raw_data(descs), size = desc_bytes})
		cursor += align_up_int(desc_bytes, 8)

		for b, bi in inp.blobs {
			lbl_rel := u64(cursor - blobs_off)
			if len(b.label) > 0 {
				append(&task_list, PLYP2_Copy_Task{dst_offset = cursor, src = raw_data(b.label), size = len(b.label)})
				cursor = align_up_int(cursor + len(b.label), 8)
			}
			dat_rel := u64(cursor - blobs_off)
			if len(b.bytes) > 0 {
				append(&task_list, PLYP2_Copy_Task{dst_offset=cursor, src=raw_data(b.bytes), size=len(b.bytes)})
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

	hdr = PLYP2_Header{
		magic              = PLYP_MAGIC,
		version            = PLYP_VERSION,
		flags              = flags,
		active_version_id  = vs.active_id,
		curr_blob_id       = inp.curr_blob_id,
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
	blobs:           [dynamic]BRep_Blob_Entry,
}

// The views borrow raw only while opening or verifying a project. Bound
// the total payload too, since each model gets its own storage on load.
plyp2_blob_views :: proc(raw: []u8, hdr: PLYP2_Header, out: ^[dynamic]BRep_Blob_Entry) -> bool {
	if hdr.blob_count > 4096 || hdr.blobs_offset > u64(len(raw)) || hdr.blobs_size > u64(len(raw))-hdr.blobs_offset { return false }
	bsec := raw[hdr.blobs_offset:][:hdr.blobs_size]
	desc_bytes := int(hdr.blob_count)*size_of(PLYP2_Blob_Desc)
	if len(bsec) < desc_bytes { return false }
	remaining := u64(len(bsec)-desc_bytes)
	for i in 0 ..< int(hdr.blob_count) {
		d: PLYP2_Blob_Desc
		mem.copy(&d,&bsec[i*size_of(d)],size_of(d))
		if d.label_offset < u64(desc_bytes) || d.data_offset < d.label_offset || d.data_offset-d.label_offset < u64(d.label_len) ||
		   d.label_len > 4096 || d.data_size == 0 || d.data_offset > hdr.blobs_size || d.data_size > hdr.blobs_size-d.data_offset || d.data_size > remaining { return false }
		remaining -= d.data_size
		append(out,BRep_Blob_Entry{id=d.id,hash=d.hash,label=string(bsec[d.label_offset:][:d.label_len]),bytes=bsec[d.data_offset:][:d.data_size]})
	}
	return true
}

project_directory :: proc(raw: []u8,ver: u32,res: ^PLYP_Unpack_Result,failure: ^BRP0_Load_Error) -> (hdr: PLYP2_Header,ok: bool) {
	if (ver != 2 && ver != 3 && ver != 4 && ver != PLYP_VERSION) || len(raw) < size_of(PLYP2_Header) {
		return {}, false
	}

	mem.copy(&hdr, raw_data(raw), size_of(PLYP2_Header))
	check_range :: proc(total: int, off, sz: u64) -> bool {
		return off <= u64(total) && sz <= u64(total) - off
	}
	end_offset := u64(size_of(hdr))
	sections := [?]struct {off,size: u64, err: BRP0_Load_Error}{
		{hdr.string_pool_offset,hdr.string_pool_size,.Invalid_String_Pool},
		{hdr.proj_pool_offset,hdr.proj_pool_size,.Invalid_Projection_Pool},
		{hdr.scene_offset,hdr.scene_size,.Invalid_Scene_Record},
		{hdr.versions_offset,hdr.versions_size,.Invalid_History},
		{hdr.blobs_offset,hdr.blobs_size,.Invalid_Model_Table},
	}
	for sec in sections {
		if !check_range(len(raw),sec.off,sec.size) || sec.off < end_offset || sec.off%8 != 0 {
			log_msg(.Error,"%v offset %d size %d outside project (%d bytes, previous end %d)",sec.err,sec.off,sec.size,len(raw),end_offset)
			if failure != nil { failure^ = sec.err }
			return {},false
		}
		end_offset = sec.off+sec.size
	}

	if failure != nil { failure^ = .Invalid_Project_Layout }
	if hdr.flags & PLYP_FLAG_LAYOUT != 0 {
		if !check_range(len(raw),end_offset,size_of(PLYP_Layout)) { return {},false }
		mem.copy(&res.layout,&raw[end_offset],size_of(PLYP_Layout))
		end_offset += size_of(PLYP_Layout)
	}
	if failure != nil { failure^ = .Invalid_Studio_Data }
	if hdr.flags & PLYP_FLAG_STUDIOS != 0 {
		offset := (end_offset + 7) & ~u64(7)
		if !check_range(len(raw),offset,size_of(PLYP_Studios)) { return {},false }
		mem.copy(&res.studios, &raw[offset], size_of(PLYP_Studios))
		if !studio_validate(&res.studios) {
			return {}, false
		}
	}

	return hdr,true
}

plyp_parse_and_unpack :: proc(
	raw: []u8,
	vs: ^Vector_Space_State,
	vstore: ^Version_Store,
	allocator := context.allocator,
	failure: ^BRP0_Load_Error = nil,
	strict := false,
) -> (res: PLYP_Unpack_Result, ok: bool) {
	if len(raw) < 8 {
		return {}, false
	}
	magic := (cast(^u32)raw_data(raw))^
	ver := (cast(^u32)(&raw[4]))^
	if magic != PLYP_MAGIC {
		if failure != nil { failure^ = .Bad_Magic }
		return {}, false
	}

	if ver == PLYP_VERSION_V1 {
		v1, ok1 := plyp_parse_project_v1(raw)
		if !ok1 {
			return {}, false
		}
		res.is_v1 = true
		legacy_meta: Scene_Meta
		if !scene_deserialize_v1_v3(v1.scene_bytes, vs, &legacy_meta, context.temp_allocator) {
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
		}
		if legacy_meta.has_hidden { res.meta.flags += {.Has_Hidden} }
		for i in 0 ..< INLINE_BODY_FLAGS {
			if legacy_meta.selected_parts[i] { res.meta.selected_bits[i >> 3] |= u8(1) << u8(i & 7) }
			if legacy_meta.hidden_parts[i] { res.meta.hidden_bits[i >> 3] |= u8(1) << u8(i & 7) }
		}
		res.blobs = make([dynamic]BRep_Blob_Entry,0,1,allocator)
		if v1.has_curr {
			res.curr_blob_id = 1
			append(&res.blobs, BRep_Blob_Entry{
				id    = res.curr_blob_id,
				hash  = hash_bytes_simd(v1.curr_brp0),
				label = v1.curr_label,
				bytes = v1.curr_brp0,
			})
		}
		version_store_clear(vstore)
		return res, true
	}

	hdr,directory_ok := project_directory(raw,ver,&res,failure)
	if !directory_ok { return {},false }

	if failure != nil { failure^ = .Invalid_String_Pool }
	// 1. String_Pool
	{
		sr := Bin_Reader{data = raw[hdr.string_pool_offset : hdr.string_pool_offset + hdr.string_pool_size]}
		shdr, ok_sh := bin_read_val(&sr, PLYP2_String_Pool_Hdr)
		if !ok_sh { return {},false }
		bin_read_align8(&sr)
		str_pool_clear(&vs.str_pool)
		if !bin_read_dyn_slice(&sr, &vs.str_pool.hashes, int(shdr.str_count)) ||
		   !bin_read_dyn_slice(&sr, &vs.str_pool.offsets, int(shdr.str_count)) ||
		   !bin_read_dyn_slice(&sr, &vs.str_pool.lengths, int(shdr.str_count)) ||
		   !bin_read_dyn_slice(&sr, &vs.str_pool.bytes, int(shdr.bytes_len)) {
			return {}, false
		}
		end := 0
		for off,i in vs.str_pool.offsets {
			n := int(vs.str_pool.lengths[i])
			if n == 0 { continue }
			if int(off) < end || int(off)+n > len(vs.str_pool.bytes) {
				log_msg(.Error,"String %d offset %d exceeds pool size %d",i+1,off,len(vs.str_pool.bytes))
				return {},false
			}
			end = int(off)+n
			if hash_bytes_simd(vs.str_pool.bytes[off:end]) != vs.str_pool.hashes[i] {
				log_msg(.Error,"Pool entry %d at %d failed checksum",i+1,off)
				return {},false
			}
		}
	}

	if failure != nil { failure^ = .Invalid_Projection_Pool }
	// 2. Proj_Pool
	{
		pr := Bin_Reader{data = raw[hdr.proj_pool_offset : hdr.proj_pool_offset + hdr.proj_pool_size]}
		phdr, ok_ph := bin_read_val(&pr, PLYP2_Proj_Pool_Hdr)
		if !ok_ph || phdr.proj_count > u32(max(i32)) { return {},false }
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
			return {}, false
		}
		pp := &vs.proj_pool
		if pp.next_id > 16_000_000 { return {},false }
		for id,i in pp.ids {
			if id == 0 || id > pp.next_id || int(pp.loop_start[i])+int(pp.loop_count[i]) > lc { return {},false }
		}
		for &l in pp.loops { if int(l.seg_start)+int(l.seg_count) > sc { return {},false } }
		for &seg in pp.segs { if int(seg.pt_start)+int(seg.pt_count) > ptc { return {},false } }
		proj_pool_rebuild_id_map(pp)
		for id,i in pp.ids { if pp.id_to_slot[id] != i32(i) { return {},false } }
	}

	if failure != nil { failure^ = .Invalid_Scene_Record }
	// 3. Current Scene
	{
		scr := Bin_Reader{data = raw[hdr.scene_offset : hdr.scene_offset + hdr.scene_size]}
		shdr, ok_sc := bin_read_val(&scr, PLYP2_Scene_Hdr)
		if !ok_sc || shdr.item_count > 4_000_000 || int(shdr.meta.reserved_mode) > 3 {
			return {}, false
		}
		bin_read_align8(&scr)
		items: []Packed_Flat_Item
		if !bin_read_view(&scr,&items,int(shdr.item_count)) { return {},false }
		clear(&vs.items)
		clear(&vs.curves)
		clear(&vs.art_nodes)
		contour_table_clear(&vs.contours)
		for &p in items {
			alignment := p.label_anchor & TEXT_ALIGN_MASK
			if (strict && p.kind == PACKED_OVERLAY) || !project_item_refs(&vs.proj_pool,p) || (ver >= 3 && p.kind == PACKED_ART) || !draw_record_valid(p) || p.diff_kind > 4 ||
			   (p.label_anchor & LABEL_OPERATION_MASK != 0 && p.kind != u8(Flat_Item_Kind.Label)) ||
			   (p.label_anchor &~ (TEXT_ALIGN_MASK | LABEL_OPERATION_MASK)) > u8(Label_Anchor.Bottom_Right) ||
			   alignment > TEXT_RIGHT || (alignment != 0 && p.kind != u8(Flat_Item_Kind.Label)) {
				return {}, false
			}
			restore_workspace_item(vs, p)
		}
		if ver >= 3 && shdr.art_count != 0 {
			if shdr.art_count > 4_000_000-shdr.item_count || !art_read_snapshot(vs,&scr,int(shdr.art_count),strict) {
				if failure != nil { failure^ = .Invalid_Artwork }
				return {}, false
			}
		}
		if scr.pos != len(scr.data) { return {},false }
		vs.next_item_id = shdr.meta.next_item_id
		vs.next_part_group_id = shdr.meta.next_part_group_id
		vs.selected_item = shdr.meta.selected_item
		vs.hovered_item = FLAT_ITEM_NONE
		vs.pan_mm = shdr.meta.pan_mm
		vs.zoom = shdr.meta.zoom
		res.meta = shdr.meta
	}

	if failure != nil { failure^ = .Invalid_History }
	// 4. Version_Store
	{
		vr := Bin_Reader{data = raw[hdr.versions_offset : hdr.versions_offset + hdr.versions_size]}
		vhdr, ok_vh := bin_read_val(&vr, PLYP2_Versions_Hdr)
		if !ok_vh || vhdr.version_count != hdr.version_count {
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
		   !bin_read_dyn_slice(&vr, &vstore.item_counts, vc) {
			return {},false
		}
		end := 0
		known := make(map[u32]bool,context.temp_allocator)
		known[0] = true
		for n,i in vstore.item_counts {
			id := vstore.ids[i]
			if known[id] || id > vhdr.next_version_id || (ver >= 4 && !known[vstore.parent_ids[i]]) {
				log_msg(.Error,"Invalid history ID %d or parent %d",id,vstore.parent_ids[i])
				return {},false
			}
			known[id] = true
			if int(vstore.item_starts[i]) != end || n > 4_000_000 || vstore.metas[i].reserved_mode > 3 {
				return {},false
			}
			end += ver >= 5 ? history_block_count(int(n)) : int(n)
		}
		if end != tc || !known[vhdr.active_id] || hdr.active_version_id != vhdr.active_id {
			log_msg(.Error,"History active %d, expected %d references, found %d",vhdr.active_id,tc,end)
			return {},false
		}
		if ver >= 4 {
			if !bin_read_dyn_slice(&vr,&vstore.refs,tc) { return {},false }
			if ver >= 5 {
				bc,valid := bin_read_val(&vr,u64)
				if !valid || bc > u64(tc) || !bin_read_dyn_slice(&vr,&vstore.blocks,int(bc)) { return {},false }
				for block,i in vstore.blocks {
					if block in vstore.block_index { return {},false }
					vstore.block_index[block] = u32(i)
				}
				for ref in vstore.refs { if int(ref) >= len(vstore.blocks) { return {},false } }
			}
			n := (len(vr.data)-vr.pos)/size_of(Packed_Flat_Item)
			rows: []Packed_Flat_Item
			if n > tc*(ver >= 5 ? len(History_Block) : 1) || !bin_read_view(&vr,&rows,n) || vr.pos != len(vr.data) { return {},false }
			if ver >= 5 {
				for block in vstore.blocks { for id in block { if int(id) >= n { return {},false } } }
			} else {
				for id in vstore.refs { if int(id) >= n { return {},false } }
			}
			reserve(&vstore.rows,n)
			for &row,i in rows {
				// Duplicate rows would change the meaning of subsequent references.
				if history_intern(vstore,row) != u32(i) { return {},false }
			}
		} else {
			cols: Legacy_Columns
			if !bin_read_view(&vr, &cols.id, tc) ||
			   !bin_read_view(&vr, &cols.parent_id, tc) ||
			   !bin_read_view(&vr, &cols.proj_id, tc) ||
			   !bin_read_view(&vr, &cols.prev_proj_id, tc) ||
			   !bin_read_view(&vr, &cols.pending_proj_id, tc) ||
			   !bin_read_view(&vr, &cols.token_str_id, tc) ||
			   !bin_read_view(&vr, &cols.name_str_id, tc) ||
			   !bin_read_view(&vr, &cols.source_body_id, tc) ||
			   !bin_read_view(&vr, &cols.source_face_id, tc) ||
			   !bin_read_view(&vr, &cols.source_comp_idx, tc) ||
			   !bin_read_view(&vr, &cols.qty, tc) ||
			   !bin_read_view(&vr, &cols.part_group_id, tc) ||
			   !bin_read_view(&vr, &cols.sheet_rank, tc) ||
			   !bin_read_view(&vr, &cols.kind, tc) ||
			   !bin_read_view(&vr, &cols.flags, tc) ||
			   !bin_read_view(&vr, &cols.diff_kind, tc) ||
			   !bin_read_view(&vr, &cols.label_anchor, tc) ||
			   !bin_read_view(&vr, &cols.pos_x, tc) ||
			   !bin_read_view(&vr, &cols.pos_y, tc) ||
			   !bin_read_view(&vr, &cols.rot_deg, tc) ||
			   !bin_read_view(&vr, &cols.size_x, tc) ||
			   !bin_read_view(&vr, &cols.size_y, tc) ||
			   !bin_read_view(&vr, &cols.delta_w_mm, tc) ||
			   !bin_read_view(&vr, &cols.delta_h_mm, tc) ||
			   !bin_read_view(&vr, &cols.text_height_mm, tc) {
				return {}, false
			}
			reserve(&vstore.refs,tc)
			for i in 0 ..< tc { append(&vstore.refs,history_intern(vstore,legacy_row(&cols,i))) }
		}
		if ver < 5 {
			old := vstore.refs
			vstore.refs = make([dynamic]u32,vstore.ids.allocator)
			for n,i in vstore.item_counts {
				at := int(vstore.item_starts[i])
				vstore.item_starts[i] = u32(len(vstore.refs))
				for j in 0..<history_block_count(int(n)) {
					block: History_Block
					first := j*len(block)
					copy(block[:],old[at+first:at+min(int(n),first+len(block))])
					append(&vstore.refs,history_block(vstore,block))
				}
			}
			delete(old)
		}
	}

	for &p,i in vstore.rows {
		if !draw_record_valid(p) || p.diff_kind > 4 || !project_item_refs(&vs.proj_pool,p) {
			log_msg(.Error,"Invalid historical item %d at row %d (kind %d)",p.id,i,p.kind)
			return {},false
		}
	}
	if failure != nil { failure^ = .Invalid_Model_Table }
	blobs := make([dynamic]BRep_Blob_Entry,0,4,allocator)
	defer if !ok { delete(blobs) }
	if !plyp2_blob_views(raw,hdr,&blobs) { return {},false }

	models := make(map[u32]bool,context.temp_allocator)
	models[0] = true
	for b in blobs {
		if models[b.id] { return {},false }
		models[b.id] = true
	}
	if !models[hdr.curr_blob_id] { return {},false }
	for id,i in vstore.ids {
		if !models[vstore.curr_blob_ids[i]] || !models[vstore.prev_blob_ids[i]] {
			log_msg(.Error,"Missing model for version %d",id)
			return {},false
		}
	}
	sp := &vs.str_pool
	marks := make([]bool,len(sp.hashes),context.temp_allocator)
	if !project_trace_pool(sp,vstore,res.meta,nil,vs,marks) {
		if failure != nil { failure^ = .Invalid_Pool_Reference }
		return {},false
	}
	// No undo entries exist yet. Drop abandoned legacy payloads before
	// the first UI snapshot, keeping IDs embedded in older records stable.
	cursor := 0
	for keep,i in marks {
		if !keep { sp.lengths[i],sp.hashes[i],sp.offsets[i] = 0,0,0; continue }
		n,off := int(sp.lengths[i]),int(sp.offsets[i])
		if cursor != off { copy(sp.bytes[cursor:cursor+n],sp.bytes[off:off+n]) }
		sp.offsets[i] = u32(cursor)
		cursor += n
	}
	resize(&sp.bytes,cursor)
	str_pool_rebuild_index(sp)
	res.blobs = blobs
	res.curr_blob_id = hdr.curr_blob_id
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

// Only the loader can recover older saves with an endpoint per curve end.
art_read_snapshot :: proc(vs: ^Vector_Space_State,r: ^Bin_Reader,n: int,strict: bool) -> bool {
	info,ok := bin_read_val(r,[2]u32)
	if !ok || info.x > 2*u32(n) || info.y == max(u32) { return false }
	nodes: []Art_Node
	edges: []Packed_Art_Edge
	if !bin_read_view(r,&nodes,int(info.x)) || !bin_read_view(r,&edges,n) { return false }

	// A cross-model version restore used to save expanded endpoints with
	// the previous path table. Recover only exact copies of the same ID.
	ids := make(map[u32]u32,len(nodes),context.temp_allocator)
	expanded := false
	for node,i in nodes {
		if node.id == 0 || node.id > info.y { return false }
		if first,found := ids[node.id]; found {
			if strict || len(nodes) != 2*n || nodes[first].position != node.position { return false }
			expanded = true
		} else {
			ids[node.id] = u32(i)
		}
	}
	vs.next_node_id = info.y
	resize(&vs.art_nodes,len(nodes))
	copy(vs.art_nodes[:],nodes)
	resize(&vs.curves,n)
	seen := make([]bool,n,context.temp_allocator)
	start,prev,path_id := u32(0),u32(0),u32(0)
	closed := false
	for &e,i in edges {
		if int(e.slot) >= n || seen[e.slot] || e.ends.x >= info.x || e.ends.y >= info.x ||
		   e.kind > u8(max(Draw_Kind)) || e.layer > u8(max(Proj_Layer)) || e.flags > 15 { return false }
		if expanded && e.ends != ([2]u32{2*e.slot,2*e.slot+1}) { return false }
		seen[e.slot] = true
		side := (e.flags>>1)&1
		a,b := nodes[e.ends[side]].id,nodes[e.ends[side~1]].id
		if e.flags&4 != 0 {
			if i > 0 && closed && prev != start { return false }
			start,path_id,closed = a,e.path_id,e.flags&8 != 0
		} else if i == 0 || path_id != e.path_id || prev != a || closed != (e.flags&8 != 0) { return false }
		prev = b
		curve := Draw_Curve{a=nodes[e.ends.x].position,b=nodes[e.ends.y].position,u=e.u,v=e.v,kind=Draw_Kind(e.kind)}
		if !draw_valid(curve,stored=true) { return false }
		vs.curves[e.slot] = {ends=e.ends,u=e.u,v=e.v,id=e.id,parent_id=e.parent,group=e.group,compound=e.compound,
		                     island=e.island,kind=curve.kind,layer=Proj_Layer(e.layer),flags=e.flags&1}
	}
	if closed && prev != start { return false }
	if expanded {
		contour_table_sync(vs)
		log_msg(.Info,"Restored %d shared artwork nodes from %d endpoints",len(vs.art_nodes),len(nodes))
	}
	return true
}

project_item_refs :: proc(pp: ^Proj_Pool,p: Packed_Flat_Item) -> bool {
	if p.kind != u8(Flat_Item_Kind.Part) { return true }
	for id in ([3]u32{p.proj_id,p.prev_proj_id,p.pending_proj_id}) {
		if id != 0 && proj_pool_slot(pp,id) < 0 { return false }
	}
	return true
}
