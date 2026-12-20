package main

import "core:fmt"
import "core:math"
import "core:mem"
import "core:slice"
import "core:strings"

// --- SoA String Pool, Deduplicated SoA Projection Pool & Pure-POD Flat_Item ---

STR_ID_NONE  :: u32(0)
PROJ_ID_NONE :: u32(0)

String_Pool :: struct {
	allocator: mem.Allocator,
	hashes:    [dynamic]u64,
	offsets:   [dynamic]u32,
	lengths:   [dynamic]u32,
	bytes:     [dynamic]u8,
	buckets:   [dynamic]u32, // Power-of-two open-addressed index (1-based string ID, 0 = empty)
}

str_pool_init :: proc(sp: ^String_Pool, allocator := context.allocator) {
	sp^ = String_Pool{
		allocator = allocator,
		hashes    = make([dynamic]u64, 0, 32, allocator),
		offsets   = make([dynamic]u32, 0, 32, allocator),
		lengths   = make([dynamic]u32, 0, 32, allocator),
		bytes     = make([dynamic]u8, 0, 512, allocator),
		buckets   = make([dynamic]u32, 64, 64, allocator),
	}
}

str_pool_destroy :: proc(sp: ^String_Pool) {
	delete(sp.hashes)
	delete(sp.offsets)
	delete(sp.lengths)
	delete(sp.bytes)
	delete(sp.buckets)
	sp^ = String_Pool{}
}

str_pool_clear :: proc(sp: ^String_Pool) {
	clear(&sp.hashes)
	clear(&sp.offsets)
	clear(&sp.lengths)
	clear(&sp.bytes)
	for &b in sp.buckets { b = 0 }
}

str_pool_rebuild_index :: proc(sp: ^String_Pool) {
	n := len(sp.hashes)
	cap_b := 64
	for cap_b * 7 < max(n, 1) * 10 {
		cap_b <<= 1
	}
	if sp.buckets.allocator.procedure == nil {
		sp.buckets = make([dynamic]u32, cap_b, cap_b, sp.allocator)
	} else {
		resize(&sp.buckets, cap_b)
		for &b in sp.buckets { b = 0 }
	}
	mask := u64(cap_b - 1)
	for i in 0 ..< n {
		if sp.lengths[i] == 0 { continue }
		pos := int(sp.hashes[i] & mask)
		for sp.buckets[pos] != 0 {
			pos = int(u64(pos + 1) & mask)
		}
		sp.buckets[pos] = u32(i + 1)
	}
}

// Compacts unused buckets via rebuild when loading serialized string pools.
str_pool_clone :: proc(src: ^String_Pool, allocator := context.allocator) -> String_Pool {
	dst: String_Pool
	str_pool_init(&dst, allocator)
	if len(src.hashes) > 0 {
		resize(&dst.hashes, len(src.hashes))
		copy(dst.hashes[:], src.hashes[:])
		resize(&dst.offsets, len(src.offsets))
		copy(dst.offsets[:], src.offsets[:])
		resize(&dst.lengths, len(src.lengths))
		copy(dst.lengths[:], src.lengths[:])
	}
	if len(src.bytes) > 0 {
		resize(&dst.bytes, len(src.bytes))
		copy(dst.bytes[:], src.bytes[:])
	}
	if len(src.buckets) > 0 {
		resize(&dst.buckets, len(src.buckets))
		copy(dst.buckets[:], src.buckets[:])
	} else if len(src.hashes) > 0 {
		str_pool_rebuild_index(&dst)
	}
	return dst
}

str_pool_get :: proc(sp: ^String_Pool, id: u32) -> string {
	if sp == nil || id == STR_ID_NONE {
		return ""
	}
	idx := int(id) - 1
	if idx < 0 || idx >= len(sp.offsets) {
		return ""
	}
	off := int(sp.offsets[idx])
	ln := int(sp.lengths[idx])
	if off < 0 || ln <= 0 || off + ln > len(sp.bytes) {
		return ""
	}
	return string(sp.bytes[off : off + ln])
}

str_pool_intern :: proc(sp: ^String_Pool, s: string) -> u32 {
	if len(s) == 0 {
		return STR_ID_NONE
	}
	if len(sp.buckets) == 0 || (len(sp.hashes) + 1) * 10 >= len(sp.buckets) * 7 {
		str_pool_rebuild_index(sp)
	}
	h := hash_bytes_simd(transmute([]u8)s)
	mask := u64(len(sp.buckets) - 1)
	pos := int(h & mask)
	for {
		bid := sp.buckets[pos]
		if bid == 0 {
			break
		}
		hit := int(bid) - 1
		if sp.hashes[hit] == h && int(sp.lengths[hit]) == len(s) {
			off := int(sp.offsets[hit])
			if off + len(s) <= len(sp.bytes) && mem.compare(sp.bytes[off : off + len(s)], transmute([]u8)s) == 0 {
				return bid
			}
		}
		pos = int(u64(pos + 1) & mask)
	}
	off := u32(len(sp.bytes))
	ln := u32(len(s))
	old_len := len(sp.bytes)
	resize(&sp.bytes, old_len + int(ln))
	mem.copy(&sp.bytes[old_len], raw_data(s), int(ln))
	append(&sp.hashes, h)
	append(&sp.offsets, off)
	append(&sp.lengths, ln)
	new_id := u32(len(sp.hashes))
	sp.buckets[pos] = new_id
	return new_id
}

// Bit 0 is the displayed classification. Bit 1 pins a manual choice.
// Bit 2 remembers the automatic result for reset without a new CAD scan.
SLOT_OVERRIDE :: u8(2)

Packed_Proj_Loop :: struct {
	seg_start: u32,
	seg_count: u32,
	group_id:  u32,
	is_outer:  u8,
	is_open:   u8,
	layer:     u8,
	is_slot:   u8,
}
#assert(size_of(Packed_Proj_Loop) == 16)

Packed_Proj_Seg :: struct {
	p0:          Vec2_f64,
	p1:          Vec2_f64,
	c1:          Vec2_f64,
	c2:          Vec2_f64,
	center:      Vec2_f64,
	radius:      f64,
	start_angle: f64,
	end_angle:   f64,
	pt_start:    u32,
	pt_count:    u32,
	kind:        u8, // Proj_Seg_Kind
	is_ccw:      u8,
	is_tab:      u8, // Outer tip edge, same override encoding as is_slot.
	is_notch:    u8, // Closed end on an outer loop.
	_pad:        [4]u8,
}
#assert(size_of(Packed_Proj_Seg) == 120)

Proj_Pool :: struct {
	allocator:  mem.Allocator,
	next_id:    u32,
	// Per-projection SoA (indexed by slot)
	ids:        [dynamic]u32,
	hashes:     [dynamic]u64,
	face_ids:   [dynamic]u32,
	bases:      [dynamic]Planar_Basis,
	bboxes:     [dynamic]BBox2_f64,
	loop_start: [dynamic]u32,
	loop_count: [dynamic]u32,
	// O(1) stable proj_id -> slot mapping (0 unused, -1 if freed)
	id_to_slot: [dynamic]i32,
	// Contiguous flattened immutable geometry
	loops:      [dynamic]Packed_Proj_Loop,
	segs:       [dynamic]Packed_Proj_Seg,
	pts_x:      [dynamic]f64,
	pts_y:      [dynamic]f64,
}

proj_pool_init :: proc(pp: ^Proj_Pool, allocator := context.allocator) {
	pp^ = Proj_Pool{
		allocator  = allocator,
		ids        = make([dynamic]u32, 0, 32, allocator),
		hashes     = make([dynamic]u64, 0, 32, allocator),
		face_ids   = make([dynamic]u32, 0, 32, allocator),
		bases      = make([dynamic]Planar_Basis, 0, 32, allocator),
		bboxes     = make([dynamic]BBox2_f64, 0, 32, allocator),
		loop_start = make([dynamic]u32, 0, 32, allocator),
		loop_count = make([dynamic]u32, 0, 32, allocator),
		id_to_slot = make([dynamic]i32, 1, 64, allocator),
		loops      = make([dynamic]Packed_Proj_Loop, 0, 64, allocator),
		segs       = make([dynamic]Packed_Proj_Seg, 0, 256, allocator),
		pts_x      = make([dynamic]f64, 0, 256, allocator),
		pts_y      = make([dynamic]f64, 0, 256, allocator),
	}
	pp.id_to_slot[0] = -1
}

proj_pool_destroy :: proc(pp: ^Proj_Pool) {
	delete(pp.ids)
	delete(pp.hashes)
	delete(pp.face_ids)
	delete(pp.bases)
	delete(pp.bboxes)
	delete(pp.loop_start)
	delete(pp.loop_count)
	delete(pp.id_to_slot)
	delete(pp.loops)
	delete(pp.segs)
	delete(pp.pts_x)
	delete(pp.pts_y)
	pp^ = Proj_Pool{}
}

proj_pool_clear :: proc(pp: ^Proj_Pool) {
	pp.next_id = 0
	clear(&pp.ids)
	clear(&pp.hashes)
	clear(&pp.face_ids)
	clear(&pp.bases)
	clear(&pp.bboxes)
	clear(&pp.loop_start)
	clear(&pp.loop_count)
	resize(&pp.id_to_slot, 1)
	pp.id_to_slot[0] = -1
	clear(&pp.loops)
	clear(&pp.segs)
	clear(&pp.pts_x)
	clear(&pp.pts_y)
}

proj_pool_clone :: proc(src: ^Proj_Pool, allocator := context.allocator) -> Proj_Pool {
	dst: Proj_Pool
	proj_pool_init(&dst, allocator)
	dst.next_id = src.next_id
	if len(src.ids) > 0 {
		resize(&dst.ids, len(src.ids)); copy(dst.ids[:], src.ids[:])
		resize(&dst.hashes, len(src.hashes)); copy(dst.hashes[:], src.hashes[:])
		resize(&dst.face_ids, len(src.face_ids)); copy(dst.face_ids[:], src.face_ids[:])
		resize(&dst.bases, len(src.bases)); copy(dst.bases[:], src.bases[:])
		resize(&dst.bboxes, len(src.bboxes)); copy(dst.bboxes[:], src.bboxes[:])
		resize(&dst.loop_start, len(src.loop_start)); copy(dst.loop_start[:], src.loop_start[:])
		resize(&dst.loop_count, len(src.loop_count)); copy(dst.loop_count[:], src.loop_count[:])
	}
	if len(src.id_to_slot) > 0 {
		resize(&dst.id_to_slot, len(src.id_to_slot))
		copy(dst.id_to_slot[:], src.id_to_slot[:])
	}
	if len(src.loops) > 0 {
		resize(&dst.loops, len(src.loops)); copy(dst.loops[:], src.loops[:])
	}
	if len(src.segs) > 0 {
		resize(&dst.segs, len(src.segs)); copy(dst.segs[:], src.segs[:])
	}
	if len(src.pts_x) > 0 {
		resize(&dst.pts_x, len(src.pts_x)); copy(dst.pts_x[:], src.pts_x[:])
		resize(&dst.pts_y, len(src.pts_y)); copy(dst.pts_y[:], src.pts_y[:])
	}
	return dst
}

proj_pool_rebuild_id_map :: proc(pp: ^Proj_Pool) {
	max_id := pp.next_id
	for id in pp.ids {
		if id > max_id { max_id = id }
	}
	pp.next_id = max_id
	resize(&pp.id_to_slot, int(max_id) + 1)
	for i in 0 ..< len(pp.id_to_slot) {
		pp.id_to_slot[i] = -1
	}
	for id, slot in pp.ids {
		if id > 0 && int(id) < len(pp.id_to_slot) {
			pp.id_to_slot[id] = i32(slot)
		}
	}
}

proj_pool_slot :: proc(pp: ^Proj_Pool, id: u32) -> int {
	if pp == nil || id == PROJ_ID_NONE || int(id) >= len(pp.id_to_slot) {
		return -1
	}
	slot := int(pp.id_to_slot[id])
	if slot < 0 || slot >= len(pp.ids) {
		return -1
	}
	return slot
}

proj_pool_bbox :: proc(pp: ^Proj_Pool, id: u32) -> (b: BBox2_f64, ok: bool) {
	slot := proj_pool_slot(pp, id)
	if slot < 0 {
		return {}, false
	}
	return pp.bboxes[slot], true
}

proj_pool_intern :: proc(pp: ^Proj_Pool, p: Proj_Face_2D, snap: ^Render_Snapshot = nil) -> u32 {
	if len(p.loops) == 0 {
		return PROJ_ID_NONE
	}
	tmp_loops := make([dynamic]Packed_Proj_Loop, 0, len(p.loops), context.temp_allocator)
	tmp_segs := make([dynamic]Packed_Proj_Seg, 0, len(p.loops) * 4, context.temp_allocator)
	tmp_px := make([dynamic]f64, 0, 32, context.temp_allocator)
	tmp_py := make([dynamic]f64, 0, 32, context.temp_allocator)

	rel_seg := u32(0)
	rel_pt := u32(0)
	for lp in p.loops {
		append(&tmp_loops, Packed_Proj_Loop{
			seg_start = rel_seg,
			seg_count = u32(len(lp.segments)),
			group_id  = lp.group_id,
			is_outer  = lp.is_outer ? 1 : 0,
			is_open   = lp.is_open ? 1 : 0,
			layer     = u8(lp.layer),
			is_slot   = lp.is_slot ? 1 : 0,
		})
		for seg in lp.segments {
			pc := u32(len(seg.points))
			append(&tmp_segs, Packed_Proj_Seg{
				p0          = seg.p0,
				p1          = seg.p1,
				c1          = seg.c1,
				c2          = seg.c2,
				center      = seg.center,
				radius      = seg.radius,
				start_angle = seg.start_angle,
				end_angle   = seg.end_angle,
				pt_start    = rel_pt,
				pt_count    = pc,
				kind        = u8(seg.kind),
				is_ccw      = seg.is_ccw ? 1 : 0,
			})
			for pt in seg.points {
				append(&tmp_px, pt.x)
				append(&tmp_py, pt.y)
			}
			rel_pt += pc
		}
		rel_seg += u32(len(lp.segments))
	}

	if snap != nil {
		for lp in tmp_loops {
			if !tab_outer(lp) { continue }
			segs := tmp_segs[lp.seg_start:][:lp.seg_count]
			for idx,flag in tab_classify(snap,p.face_id,p.basis,segs) { edge_set_flag(&segs[idx & ~EDGE_REF],idx,flag) }
		}
	}
	return proj_pool_intern_packed(pp,p.face_id,p.basis,p.bbox,tmp_loops[:],tmp_segs[:],tmp_px[:],tmp_py[:])
}


// Copies and patterns share a persistent part group. Ungrouped legacy parts
// have no reliable component identity and must not all share group zero.
component_key :: proc(it: ^Flat_Item) -> u32 {
	return it.part_group_id!=0 ? it.part_group_id : (it.id | 0x80000000)
}

component_set_projection :: proc(vs: ^Vector_Space_State,it: ^Flat_Item,id: u32) {
	group := component_key(it)
	for &copy_item in vs.items {
		if copy_item.kind==.Part && component_key(&copy_item)==group { copy_item.proj_id = id }
	}
}

// Saved projections may carry legacy manual flags. Only replace the layer
// bytes for a linked face. The original pool entry can still belong to history.
vector_refresh_holes :: proc(vs: ^Vector_Space_State, snap: ^Render_Snapshot, scoped := false, target_ids: []u32 = nil, model: ^BRP0_Model = nil, changed: ^bool = nil, tab_tips: []u32 = nil) {
	if snap == nil { return }
	m := model != nil ? model : &snap.model
	pp := &vs.proj_pool
	target_set: map[u32]bool
	if scoped && len(target_ids) > 0 {
		target_set = make(map[u32]bool, len(target_ids), context.temp_allocator)
		for id in target_ids { target_set[id] = true }
	}
	updated := make(map[[2]u32]u32, context.temp_allocator)
	for &it in vs.items {
		if scoped && !target_set[it.id] { continue }
		if it.kind != .Part || it.detached || it.stale || flat_item_has_pending_proj(&it) { continue }
		slot := proj_pool_slot(pp,it.proj_id)
		if slot<0 { continue }
		fid := it.source_face_id
		// Face indices can shift when an unrelated component is regenerated.
		// Recover the cut side of a linked component using its persistent token.
		// A reused index can also land on a side wall of the same body.
		if int(it.source_comp_idx)<len(snap.comp_analysis) && snap.comp_analysis[it.source_comp_idx].lay_flattable {
			ci := it.source_comp_idx
			ca := snap.comp_analysis[ci]
			cut := it.flipped_side ? ca.default_front_face : ca.default_back_face
			if fid!=cut {
				token := flat_item_token(vs,&it)
				if len(token)==0 || brep_component_token(m,int(ci))!=token { continue }
				fid = cut
			}
			// An older layout may use a different face pair. Resolve its back
			// face along the saved projection normal, without changing the pose.
			basis := pp.bases[slot]
			if int(fid)<len(m.faces) && abs(dot64(m.faces[fid].normal,basis.n))<JOINT_COS {
				body := m.bodies[m.faces[fid].body_id]
				best := f64(0)
				for other,j in m.faces[body.face_start:][:body.face_count] {
					if other.surface_type!=0 || dot64(other.normal,basis.n) > -JOINT_COS ||
					   dot64(other.origin-basis.origin,basis.n) >= -JOINT_EPS { continue }
					if other.area>best { best=other.area; fid=body.face_start+u32(j) }
				}
			}
		}
		if int(fid) >= len(m.faces) { continue }
		f := m.faces[fid]
		if int(f.body_id) >= len(m.bodies) || m.bodies[f.body_id].component_idx != it.source_comp_idx { continue }
		key := [2]u32{it.proj_id,fid}
		if id,ok := updated[key]; ok { it.proj_id = id; continue }
		if f.loop_count > pp.loop_count[slot] { continue }
		ls := pp.loop_start[slot]
		if u64(ls)+u64(pp.loop_count[slot]) > u64(len(pp.loops)) { continue }
		src := pp.loops[ls:][:pp.loop_count[slot]]
		loops: []Packed_Proj_Loop
		for lp,i in src[:f.loop_count] {
			lid := f.loop_start+u32(i)
			if Proj_Layer(lp.layer) != .Cut || lp.is_outer != u8(m.loops[lid].is_outer) { loops = nil; break }
			flag := u8(int(lid) < len(m.slot_loops) && m.slot_loops[lid])
			// An explicit scan refills missing detected slots. Passive refreshes
			// preserve exclusions, and manual additions survive either path.
			refill := model != nil && flag == 1 && lp.is_slot & 1 == 0
			if !refill && lp.is_slot & SLOT_OVERRIDE != 0 { flag = (lp.is_slot & 3) | (flag << 2) }
			if lp.is_slot == flag { continue }
			if loops == nil { loops = make([]Packed_Proj_Loop,len(src),context.temp_allocator); copy(loops,src) }
			loops[i].is_slot = flag
		}
		tabs := make(map[u32]u8,context.temp_allocator)
		for lp in src {
			if !tab_outer(lp) { continue }
			segs := pp.segs[lp.seg_start:][:lp.seg_count]
			for idx,flag in tab_classify(snap,fid,pp.bases[slot],segs,model!=nil,m.notch_edges,tab_tips) {
				tabs[lp.seg_start+idx] = flag
			}
		}
		if len(tabs)>0 && loops==nil { loops = make([]Packed_Proj_Loop,len(src),context.temp_allocator); copy(loops,src) }
		if loops != nil { it.proj_id = proj_pool_relayer(pp,slot,it.proj_id,loops,tabs) }
		if changed != nil && it.proj_id != key[0] { changed^ = true }
		updated[key] = it.proj_id
	}
}

// Match the complete local contour, allowing a different starting coedge.
// A changed frame or ambiguous correspondence leaves the new automatic result.
slot_same_loop :: proc(pp: ^Proj_Pool, a,b: Packed_Proj_Loop) -> bool {
	if !slot_eligible(b) || a.seg_count != b.seg_count { return false }
	for offset in 0..<a.seg_count {
		match := true
		for k in 0..<a.seg_count {
			x := pp.segs[a.seg_start+k]
			y := pp.segs[b.seg_start+(k+offset)%a.seg_count]
			px,py := x.pt_start,y.pt_start
			x.pt_start,y.pt_start = 0,0
			if x != y { match = false; break }
			for j in 0..<x.pt_count {
				if pp.pts_x[px+j] != pp.pts_x[py+j] || pp.pts_y[px+j] != pp.pts_y[py+j] { match = false; break }
			}
			if !match { break }
		}
		if match { return true }
	}
	return false
}

slot_transfer :: proc(pp: ^Proj_Pool, before,after: u32) -> u32 {
	a,b := proj_pool_slot(pp,before),proj_pool_slot(pp,after)
	if a < 0 || b < 0 || a == b { return after }
	old := pp.loops[pp.loop_start[a]:][:pp.loop_count[a]]
	src := pp.loops[pp.loop_start[b]:][:pp.loop_count[b]]
	loops: []Packed_Proj_Loop
	flags := make(map[u32]u8,context.temp_allocator)
	for lp in old {
		if tab_outer(lp) {
			for s in pp.segs[lp.seg_start:][:lp.seg_count] {
				if (s.is_tab | s.is_notch) & SLOT_OVERRIDE == 0 { continue }
				// Keep only unambiguous overrides on an unchanged local tip.
				match := -1
				for dst in src {
					if !tab_outer(dst) { continue }
					for y,j in pp.segs[dst.seg_start:][:dst.seg_count] {
						if y.kind!=0 || !((s.p0==y.p0 && s.p1==y.p1) || (s.p0==y.p1 && s.p1==y.p0)) { continue }
						if match!=-1 { match = -2; break }
						match = int(dst.seg_start)+j
					}
					if match == -2 { break }
				}
				if match>=0 {
					for kind in ([2]u32{0,NOTCH_REF}) {
						old := edge_flag(s,kind)
						if old & SLOT_OVERRIDE!=0 { flags[u32(match)|kind] = (slot_auto(edge_flag(pp.segs[match],kind))<<2) | (old & 3) }
					}
				}
			}
			continue
		}
		if !slot_eligible(lp) || lp.is_slot & SLOT_OVERRIDE == 0 { continue }
		match := -1
		for dst,i in src {
			if !slot_same_loop(pp,lp,dst) { continue }
			if match >= 0 { match = -1; break }
			match = i
		}
		if match < 0 { continue }
		for other in old {
			if other.seg_start != lp.seg_start && slot_same_loop(pp,lp,other) { match = -1; break }
		}
		if match < 0 { continue }
		if loops == nil { loops = make([]Packed_Proj_Loop,len(src),context.temp_allocator); copy(loops,src) }
		loops[match].is_slot = (slot_auto(src[match].is_slot) << 2) | (lp.is_slot & 3)
	}
	if loops==nil && len(flags)==0 { return after }
	if loops==nil { loops = make([]Packed_Proj_Loop,len(src),context.temp_allocator); copy(loops,src) }
	return proj_pool_relayer(pp,b,after,loops,flags)
}

proj_pool_relayer :: proc(pp: ^Proj_Pool, slot: int, id: u32, loops: []Packed_Proj_Loop, tabs: map[u32]u8 = nil) -> u32 {
	ss := loops[0].seg_start
	last := loops[len(loops)-1]
	if last.seg_start < ss || u64(last.seg_start)+u64(last.seg_count) > u64(len(pp.segs)) { return id }
	segs := make([]Packed_Proj_Seg,last.seg_start+last.seg_count-ss,context.temp_allocator)
	if len(segs) == 0 { return id }
	copy(segs,pp.segs[ss:ss+u32(len(segs))])
	for idx,flag in tabs { edge_set_flag(&segs[(idx & ~EDGE_REF)-ss],idx,flag) }
	ps := segs[0].pt_start
	tail := segs[len(segs)-1]
	if tail.pt_start < ps || u64(tail.pt_start)+u64(tail.pt_count) > u64(min(len(pp.pts_x),len(pp.pts_y))) { return id }
	end := tail.pt_start+tail.pt_count
	for &l in loops { l.seg_start -= ss }
	for &seg in segs { seg.pt_start -= ps }
	// The pool may grow while interning, so keep the input independent of it.
	x := make([]f64,end-ps,context.temp_allocator)
	y := make([]f64,end-ps,context.temp_allocator)
	copy(x,pp.pts_x[ps:end])
	copy(y,pp.pts_y[ps:end])
	return proj_pool_intern_packed(pp,pp.face_ids[slot],pp.bases[slot],pp.bboxes[slot],loops,segs,x,y)
}

proj_pool_intern_packed :: proc(pp: ^Proj_Pool, face_id: u32, basis: Planar_Basis, bounds: BBox2_f64, tmp_loops: []Packed_Proj_Loop, tmp_segs: []Packed_Proj_Seg, tmp_px,tmp_py: []f64) -> u32 {
	bb := bounds
	// Deterministic 64-bit SIMD content hash over normalized geometry + bbox
	h := hash_bytes_simd((^[size_of(BBox2_f64)]u8)(&bb)[:])
	if len(tmp_loops) > 0 {
		h = hash_bytes_simd(slice.bytes_from_ptr(raw_data(tmp_loops), len(tmp_loops) * size_of(Packed_Proj_Loop)), h)
	}
	if len(tmp_segs) > 0 {
		h = hash_bytes_simd(slice.bytes_from_ptr(raw_data(tmp_segs), len(tmp_segs) * size_of(Packed_Proj_Seg)), h)
	}
	if len(tmp_px) > 0 {
		h = hash_bytes_simd(slice.bytes_from_ptr(raw_data(tmp_px), len(tmp_px) * size_of(f64)), h)
		h = hash_bytes_simd(slice.bytes_from_ptr(raw_data(tmp_py), len(tmp_py) * size_of(f64)), h)
	}

	// SIMD scan existing hashes and verify structural equality on match
	search_from := 0
	for {
		slot := simd_find_u64(pp.hashes[:], h, search_from)
		if slot < 0 {
			break
		}
		if int(pp.loop_count[slot]) == len(tmp_loops) &&
		   mem.compare(slice.bytes_from_ptr(&pp.bboxes[slot], size_of(BBox2_f64)), slice.bytes_from_ptr(&bb, size_of(BBox2_f64))) == 0 {
			ls := int(pp.loop_start[slot])
			lc := int(pp.loop_count[slot])
			ss := (lc > 0) ? int(pp.loops[ls].seg_start) : 0
			sc := len(tmp_segs)
			match := true
			if ls + lc > len(pp.loops) || ss + sc > len(pp.segs) {
				match = false
			}
			if match {
				for li in 0 ..< lc {
					a := pp.loops[ls + li]
					b := tmp_loops[li]
					if (a.seg_start - u32(ss)) != b.seg_start || a.seg_count != b.seg_count ||
					   a.group_id != b.group_id || a.is_outer != b.is_outer || a.is_open != b.is_open || a.layer != b.layer || a.is_slot != b.is_slot {
						match = false
						break
					}
				}
			}
			if match && sc > 0 {
				ps := int(pp.segs[ss].pt_start)
				pc := len(tmp_px)
				if ps + pc > len(pp.pts_x) {
					match = false
				} else {
					for si in 0 ..< sc {
						a := pp.segs[ss + si]
						b := tmp_segs[si]
						if (a.pt_start - u32(ps)) != b.pt_start || a.pt_count != b.pt_count ||
						   a.kind != b.kind || a.is_ccw != b.is_ccw || a.is_tab != b.is_tab || a.is_notch != b.is_notch ||
						   a.p0 != b.p0 || a.p1 != b.p1 || a.c1 != b.c1 || a.c2 != b.c2 ||
						   a.center != b.center || a.radius != b.radius ||
						   a.start_angle != b.start_angle || a.end_angle != b.end_angle {
							match = false
							break
						}
					}
					if match && pc > 0 {
						if mem.compare(slice.bytes_from_ptr(&pp.pts_x[ps], pc * size_of(f64)), slice.bytes_from_ptr(raw_data(tmp_px), pc * size_of(f64))) != 0 ||
						   mem.compare(slice.bytes_from_ptr(&pp.pts_y[ps], pc * size_of(f64)), slice.bytes_from_ptr(raw_data(tmp_py), pc * size_of(f64))) != 0 {
							match = false
						}
					}
				}
			}
			if match {
				return pp.ids[slot]
			}
		}
		search_from = slot + 1
	}

	// Insert new unique projection
	pp.next_id += 1
	new_id := pp.next_id
	new_slot := len(pp.ids)

	base_loop := u32(len(pp.loops))
	base_seg := u32(len(pp.segs))
	base_pt := u32(len(pp.pts_x))

	append(&pp.ids, new_id)
	append(&pp.hashes, h)
	append(&pp.face_ids, face_id)
	append(&pp.bases, basis)
	append(&pp.bboxes, bb)
	append(&pp.loop_start, base_loop)
	append(&pp.loop_count, u32(len(tmp_loops)))

	for &lp in tmp_loops {
		lp.seg_start += base_seg
		append(&pp.loops, lp)
	}
	for &seg in tmp_segs {
		seg.pt_start += base_pt
		append(&pp.segs, seg)
	}
	for k in 0 ..< len(tmp_px) {
		append(&pp.pts_x, tmp_px[k])
		append(&pp.pts_y, tmp_py[k])
	}

	for len(pp.id_to_slot) <= int(new_id) {
		append(&pp.id_to_slot, -1)
	}
	pp.id_to_slot[new_id] = i32(new_slot)
	return new_id
}

proj_pool_compact :: proc(pp: ^Proj_Pool, keep_marks: []u8) {
	n := len(pp.ids)
	if n == 0 || len(keep_marks) < n {
		return
	}
	dead := 0
	for i in 0 ..< n {
		if keep_marks[i] == 0 { dead += 1 }
	}
	if dead == 0 {
		return
	}

	new_ids := make([dynamic]u32, 0, n - dead, pp.allocator)
	new_hashes := make([dynamic]u64, 0, n - dead, pp.allocator)
	new_face_ids := make([dynamic]u32, 0, n - dead, pp.allocator)
	new_bases := make([dynamic]Planar_Basis, 0, n - dead, pp.allocator)
	new_bboxes := make([dynamic]BBox2_f64, 0, n - dead, pp.allocator)
	new_lstart := make([dynamic]u32, 0, n - dead, pp.allocator)
	new_lcount := make([dynamic]u32, 0, n - dead, pp.allocator)
	new_loops := make([dynamic]Packed_Proj_Loop, 0, len(pp.loops), pp.allocator)
	new_segs := make([dynamic]Packed_Proj_Seg, 0, len(pp.segs), pp.allocator)
	new_px := make([dynamic]f64, 0, len(pp.pts_x), pp.allocator)
	new_py := make([dynamic]f64, 0, len(pp.pts_y), pp.allocator)

	for i in 0 ..< len(pp.id_to_slot) {
		pp.id_to_slot[i] = -1
	}

	for s in 0 ..< n {
		if keep_marks[s] == 0 { continue }
		id := pp.ids[s]
		new_slot := len(new_ids)
		ls_out := u32(len(new_loops))
		lc := pp.loop_count[s]
		ls_in := pp.loop_start[s]

		append(&new_ids, id)
		append(&new_hashes, pp.hashes[s])
		append(&new_face_ids, pp.face_ids[s])
		append(&new_bases, pp.bases[s])
		append(&new_bboxes, pp.bboxes[s])
		append(&new_lstart, ls_out)
		append(&new_lcount, lc)
		if int(id) < len(pp.id_to_slot) {
			pp.id_to_slot[id] = i32(new_slot)
		}

		for li in 0 ..< int(lc) {
			lp := pp.loops[int(ls_in) + li]
			ss_out := u32(len(new_segs))
			ss_in := lp.seg_start
			sc := lp.seg_count
			lp.seg_start = ss_out
			append(&new_loops, lp)
			for si in 0 ..< int(sc) {
				seg := pp.segs[int(ss_in) + si]
				ps_out := u32(len(new_px))
				ps_in := seg.pt_start
				pc := seg.pt_count
				seg.pt_start = ps_out
				append(&new_segs, seg)
				for pi in 0 ..< int(pc) {
					append(&new_px, pp.pts_x[int(ps_in) + pi])
					append(&new_py, pp.pts_y[int(ps_in) + pi])
				}
			}
		}
	}

	delete(pp.ids); pp.ids = new_ids
	delete(pp.hashes); pp.hashes = new_hashes
	delete(pp.face_ids); pp.face_ids = new_face_ids
	delete(pp.bases); pp.bases = new_bases
	delete(pp.bboxes); pp.bboxes = new_bboxes
	delete(pp.loop_start); pp.loop_start = new_lstart
	delete(pp.loop_count); pp.loop_count = new_lcount
	delete(pp.loops); pp.loops = new_loops
	delete(pp.segs); pp.segs = new_segs
	delete(pp.pts_x); pp.pts_x = new_px
	delete(pp.pts_y); pp.pts_y = new_py
}

proj_pool_equals_proj :: proc(pp: ^Proj_Pool, id: u32, b: ^Proj_Face_2D) -> bool {
	slot := proj_pool_slot(pp, id)
	if slot < 0 {
		return len(b.loops) == 0
	}
	ab := pp.bboxes[slot]
	aw := ab.max.x - ab.min.x
	ah := ab.max.y - ab.min.y
	bw := b.bbox.max.x - b.bbox.min.x
	bh := b.bbox.max.y - b.bbox.min.y
	if math.abs(aw - bw) > DIFF_DIST_TOL_MM || math.abs(ah - bh) > DIFF_DIST_TOL_MM {
		return false
	}
	lc := int(pp.loop_count[slot])
	if lc != len(b.loops) {
		return false
	}
	ls := int(pp.loop_start[slot])
	for i in 0 ..< lc {
		la := &pp.loops[ls + i]
		lb := &b.loops[i]
		if (la.is_outer != 0) != lb.is_outer || Proj_Layer(la.layer) != lb.layer || int(la.seg_count) != len(lb.segments) {
			return false
		}
		ss := int(la.seg_start)
		for s in 0 ..< int(la.seg_count) {
			sa := &pp.segs[ss + s]
			sb := &lb.segments[s]
			if Proj_Seg_Kind(sa.kind) != sb.kind { return false }
			if math.abs(sa.radius - sb.radius) > DIFF_DIST_TOL_MM { return false }
		}
	}
	return true
}

// Derived single-line label stroke cache (never serialized into undo, versions, or .plyp)
TEXT_FONTS :: [4]string{"Stroke", "Stroke Mono", "Stroke Condensed", "Stroke Extended"}
TEXT_FONT_MASK :: u8(3)
TEXT_BOLD :: u8(4)
TEXT_ITALIC :: u8(8)
TEXT_ALIGN_MASK :: u8(0x30)
TEXT_CENTER :: u8(0x10)
TEXT_RIGHT :: u8(0x20)

text_alignment :: proc(style: u8) -> f64 {
	return f64((style & TEXT_ALIGN_MASK) >> 4)*0.5
}

stroke_font_index :: proc(name: string) -> int {
	for family,i in TEXT_FONTS {
		if name == family { return i }
	}
	return -1
}

Label_Cache_Entry :: struct {
	style: u8,
	next: u32,
	hash:      u64,
	height_mm: f64,
	text:      [UI_TEXT_INPUT_CAP]u8,
	family_id: u32,
	text_len:  u8,
	proj:      Proj_Face_2D,
}

// --- Exact 2D Vector Space Single-Primitive Storage (Flat_Item: Sheet / Part / Label) ---

FLAT_ITEM_NONE  :: max(u32)
MAX_SHEET_COUNT :: 702 // 26 ('A'..'Z') + 26*26 ('Aa'..'Zz')
DEFAULT_SHEET_MM :: f64(304.8) // 12" x 12"

Flat_Item_Kind :: enum u8 {
	Sheet,
	Part,
	Label,
	Group,
}

ART_SELECTED     :: u8(1 << 0)
ART_WARP_OUTPUT  :: u8(1 << 1)
ART_IN_TRANSFORM :: u8(1 << 2)
ART_EPHEMERAL    :: u8(1 << 3)
ART_PREV_SEL     :: u8(1 << 4)

// Segment endpoints index the document node array.
Art_Curve :: struct {
	ends:        [2]u32,
	u, v:        Vec2_f64,
	rot_deg:     f64,
	id:          u32,
	parent_id:   u32,
	group:       u32,
	compound:    u32,
	island:      u32,
	kind:        Draw_Kind,
	layer:       Proj_Layer,
	nodes:       u8,
	targets:     u8,
	flags:       u8,
	_pad:        [3]u8,
}


// Transient transform origin stored only while an interactive transform is active.
Art_Node_Tx :: struct {
	original,base: Vec2_f64,
}

Art_Curve_Tx :: struct {
	ends: [2]u32,
	curve_idx:     int,
	orig_u:        Vec2_f64,
	orig_v:        Vec2_f64,
	orig_rot_deg:  f64,
	sub_u:         Vec2_f64,
	sub_v:         Vec2_f64,
	sub_rot_deg:   f64,
}

Contour_Table :: struct {
	valid: bool,
	geometry: u64,
	generation: u64,
	path_ids: [dynamic]int,
	spatial: [dynamic]Draw_Extent,
	spatial_slot: [dynamic]int,
	offsets, incident, order, selected: [dynamic]int,
	paths: [dynamic]Art_Path,
	markers: [dynamic]u8,
}

art_selected :: #force_inline proc(c: ^Art_Curve) -> bool { return (c.flags & ART_SELECTED) != 0 }
art_set_selected :: #force_inline proc(c: ^Art_Curve, on: bool) { if on { c.flags |= ART_SELECTED } else { c.flags &~= ART_SELECTED } }
art_warp_output :: #force_inline proc(c: ^Art_Curve) -> bool { return (c.flags & ART_WARP_OUTPUT) != 0 }
art_set_warp_output :: #force_inline proc(c: ^Art_Curve, on: bool) { if on { c.flags |= ART_WARP_OUTPUT } else { c.flags &~= ART_WARP_OUTPUT } }
art_in_transform :: #force_inline proc(c: ^Art_Curve) -> bool { return (c.flags & ART_IN_TRANSFORM) != 0 }
art_set_in_transform :: #force_inline proc(c: ^Art_Curve, on: bool) { if on { c.flags |= ART_IN_TRANSFORM } else { c.flags &~= ART_IN_TRANSFORM } }
art_ephemeral :: #force_inline proc(c: ^Art_Curve) -> bool { return (c.flags & ART_EPHEMERAL) != 0 }
art_set_ephemeral :: #force_inline proc(c: ^Art_Curve, on: bool) { if on { c.flags |= ART_EPHEMERAL } else { c.flags &~= ART_EPHEMERAL } }
art_prev_selected :: #force_inline proc(c: ^Art_Curve) -> bool { return (c.flags & ART_PREV_SEL) != 0 }
art_set_prev_selected :: #force_inline proc(c: ^Art_Curve, on: bool) { if on { c.flags |= ART_PREV_SEL } else { c.flags &~= ART_PREV_SEL } }

art_from_draw :: proc(vs: ^Vector_Space_State,c: Draw_Curve, id: u32, parent_id: u32 = FLAT_ITEM_NONE, ids := [2]u32{}) -> Art_Curve {
	fl: u8 = 0
	if c.selected { fl |= ART_SELECTED }
	if c.warp_output { fl |= ART_WARP_OUTPUT }
	return Art_Curve{
		ends        = art_add_nodes(vs,c.a,c.b,ids),
		u           = c.u,
		v           = c.v,
		id          = id,
		parent_id   = parent_id,
		group       = c.group,
		compound    = c.compound,
		island      = c.island,
		kind        = c.kind,
		layer       = c.layer,
		nodes       = c.nodes,
		targets     = c.targets,
		flags       = fl,
	}
}

art_to_draw :: #force_inline proc(vs: ^Vector_Space_State,c: ^Art_Curve) -> Draw_Curve {
	return Draw_Curve{
		a           = vs.art_nodes[c.ends[0]].position,
		b           = vs.art_nodes[c.ends[1]].position,
		u           = c.u,
		v           = c.v,
		group       = c.group,
		compound    = c.compound,
		island      = c.island,
		kind        = c.kind,
		layer       = c.layer,
		selected    = (c.flags & ART_SELECTED) != 0,
		nodes       = c.nodes,
		targets     = c.targets,
		warp_output = (c.flags & ART_WARP_OUTPUT) != 0,
	}
}

art_curve_translate :: proc(vs: ^Vector_Space_State,edge: ^Art_Curve, delta: Vec2_f64) {
	c := art_to_draw(vs,edge)
	apply_curve_delta(&c,{kind=.Move,delta_mm=delta})
	art_set_geometry(vs,edge,c)
}

art_curve_rotate_around :: proc(vs: ^Vector_Space_State,edge: ^Art_Curve, pivot: Vec2_f64, delta_deg: f64) {
	c := art_to_draw(vs,edge)
	apply_curve_delta(&c,{kind=.Rotate,pivot_mm=pivot,angle_deg=delta_deg})
	edge.rot_deg = normalize_deg_180(edge.rot_deg + delta_deg)
	art_set_geometry(vs,edge,c)
}

art_capture_transform :: proc(vs: ^Vector_Space_State,slots: []int) {
	if vs.curve_tx.allocator.procedure == nil {
		vs.curve_tx = make([dynamic]Art_Curve_Tx,vs.allocator)
		vs.node_tx = make([dynamic]Art_Node_Tx,vs.allocator)
	}
	clear(&vs.curve_tx)
	clear(&vs.node_tx)
	origins := make(map[u32]u32,context.temp_allocator)
	for i in slots {
		c := &vs.curves[i]
		tx := Art_Curve_Tx{curve_idx=i,orig_u=c.u,orig_v=c.v,orig_rot_deg=c.rot_deg,
		                   sub_u=c.u,sub_v=c.v,sub_rot_deg=c.rot_deg}
		for ref,j in c.ends {
			if ref not_in origins {
				p := vs.art_nodes[ref].position
				origins[ref] = u32(len(vs.node_tx))
				append(&vs.node_tx,Art_Node_Tx{p,p})
			}
			tx.ends[j] = origins[ref]
		}
		append(&vs.curve_tx,tx)
	}
}

art_transform_changed :: proc(vs: ^Vector_Space_State,tx: ^Art_Curve_Tx) -> bool {
	e := &vs.curves[tx.curve_idx]
	return vs.art_nodes[e.ends.x].position != vs.node_tx[tx.ends.x].original ||
	       vs.art_nodes[e.ends.y].position != vs.node_tx[tx.ends.y].original ||
	       e.u != tx.orig_u || e.v != tx.orig_v || e.rot_deg != tx.orig_rot_deg
}

// Interactive transforms preserve adjacency. Keep the picking bounds current
// even when the gesture is cancelled or rebased before the next command.
art_refit_curve :: proc(vs: ^Vector_Space_State,i: int) {
	ct := &vs.contours
	ct.geometry += 1
	if !ct.valid || len(ct.spatial) != len(vs.curves) { return }
	j := ct.spatial_slot[i]
	ct.spatial[j].box = draw_edit_bounds(art_to_draw(vs,&vs.curves[i]))
	draw_extent_refit(ct.spatial[:],j)
}

art_restore_origin :: proc(vs: ^Vector_Space_State,tx: ^Art_Curve_Tx,base := false) {
	c := &vs.curves[tx.curve_idx]
	for ref,j in c.ends {
		n := &vs.node_tx[tx.ends[j]]
		vs.art_nodes[ref].position = base ? n.base : n.original
	}
	if base { c.u,c.v,c.rot_deg = tx.sub_u,tx.sub_v,tx.sub_rot_deg }
	else { c.u,c.v,c.rot_deg = tx.orig_u,tx.orig_v,tx.orig_rot_deg }
	art_refit_curve(vs,tx.curve_idx)
}

art_rebase_transform :: proc(vs: ^Vector_Space_State,tx: ^Art_Curve_Tx) {
	c := &vs.curves[tx.curve_idx]
	for ref,j in c.ends { vs.node_tx[tx.ends[j]].base = vs.art_nodes[ref].position }
	tx.sub_u,tx.sub_v,tx.sub_rot_deg = c.u,c.v,c.rot_deg
}

art_curve_set_from_origin_translate :: proc(vs: ^Vector_Space_State,edge: ^Art_Curve, tx: ^Art_Curve_Tx, delta: Vec2_f64) {
	c := art_to_draw(vs,edge)
	c.a = vs.node_tx[tx.ends.x].base + delta
	c.b = vs.node_tx[tx.ends.y].base + delta
	c.u = c.kind != .Line ? tx.sub_u + delta : tx.sub_u
	c.v = c.kind == .Cubic ? tx.sub_v + delta : tx.sub_v
	edge.rot_deg = tx.sub_rot_deg
	vs.art_nodes[edge.ends[0]].position = c.a
	vs.art_nodes[edge.ends[1]].position = c.b
	edge.u,edge.v = c.u,c.v
	art_refit_curve(vs,tx.curve_idx)
}

art_curve_set_from_origin_rotate :: proc(vs: ^Vector_Space_State,edge: ^Art_Curve, tx: ^Art_Curve_Tx, pivot: Vec2_f64, delta_deg: f64) {
	c := art_to_draw(vs,edge)
	c.a = pivot + rotate_vec2_cw_deg(vs.node_tx[tx.ends.x].base - pivot, delta_deg)
	c.b = pivot + rotate_vec2_cw_deg(vs.node_tx[tx.ends.y].base - pivot, delta_deg)
	c.u = c.kind != .Line ? pivot + rotate_vec2_cw_deg(tx.sub_u - pivot, delta_deg) : tx.sub_u
	c.v = c.kind == .Cubic ? pivot + rotate_vec2_cw_deg(tx.sub_v - pivot, delta_deg) : tx.sub_v
	edge.rot_deg = normalize_deg_180(tx.sub_rot_deg + delta_deg)
	vs.art_nodes[edge.ends[0]].position = c.a
	vs.art_nodes[edge.ends[1]].position = c.b
	edge.u,edge.v = c.u,c.v
	art_refit_curve(vs,tx.curve_idx)
}

art_curve_world_bounds :: proc(vs: ^Vector_Space_State, c: ^Art_Curve) -> (b: BBox2_f64, ok: bool) {
	dc := art_to_draw(vs,c)
	if dc.group == 0 { return draw_bounds(dc), true }
	for &part in vs.items {
		if !draw_match(&part, dc.group) { continue }
		box := draw_bounds(draw_pose(vs, &part, dc))
		bbox2_expand_point(&b, box.min, &ok)
		bbox2_expand_point(&b, box.max, &ok)
	}
	return
}

contour_table_destroy :: proc(ct: ^Contour_Table) {
	delete(ct.spatial)
	delete(ct.spatial_slot)
	delete(ct.offsets)
	delete(ct.incident)
	delete(ct.order)
	delete(ct.paths)
	delete(ct.selected)
	delete(ct.markers)
	delete(ct.path_ids)
	ct^ = {}
}

contour_table_clear :: proc(ct: ^Contour_Table) {
	clear(&ct.spatial)
	clear(&ct.spatial_slot)
	clear(&ct.offsets)
	clear(&ct.incident)
	clear(&ct.order)
	clear(&ct.paths)
	clear(&ct.selected)
	clear(&ct.markers)
	clear(&ct.path_ids)
	ct.valid = false
}

contour_table_sync :: proc(vs: ^Vector_Space_State) {
	ct := &vs.contours
	if ct.valid && len(ct.path_ids) == len(vs.curves) { return }
	art_index_nodes(vs)
	contour_table_build(ct,vs.curves[:],len(vs.art_nodes),vs.allocator)
	ct.valid = true
}

Label_Anchor :: enum u8 {
	Free,
	Bottom_Right,
}

// Stored only for participants, with the original pose kept across rebases.
Item_Tx :: struct {
	index: int,
	original, base, spacing_shift, spacing_rate: Vec2_f64,
	angle, base_angle: f64,
	anchor: Label_Anchor,
}

item_capture :: proc(vs: ^Vector_Space_State,i: int) {
	it := &vs.items[i]
	it.tx = u32(len(vs.item_tx))
	append(&vs.item_tx,Item_Tx{index=i,original=it.pos_mm,base=it.pos_mm,
	                          angle=it.rot_deg,base_angle=it.rot_deg,anchor=it.label_anchor})
}

// Component strings and 2D projections live in Vector_Space_State pools.
Flat_Item :: struct {
	// Identity & explicit hierarchy
	id:               u32,
	parent_id:        u32,
	kind:             Flat_Item_Kind,
	selected:         bool,
	hovered:          bool,
	in_transform:     bool,
	ephemeral:        bool,
	prev_selected:    bool,

	// Unified transform (f64 mm, Y-down Vector Space / SVG frame)
	// For roots (parent_id == FLAT_ITEM_NONE): top-left of unrotated local box
	// For parented children: center offset in parent's unrotated frame (when anchor == .Free)
	pos_mm:           Vec2_f64,
	rot_deg:          f64,
	tx: u32,
	warp_first:       u32, // First generated child slot + 1, rebuilt with item_slots.

	// Sheets store their rank. Overhanging parts store host rank + 1 for undo and project reload.
	size_mm:          Vec2_f64,
	sheet_rank:       u16,

	// Part payload (kind == .Part)
	source_body_id:   u32,
	source_face_id:   u32,
	source_comp_idx:  u32,
	qty:              u32,
	flipped_side:     bool,
	part_group_id:    u32,
	token_str_id:     u32,
	name_str_id:      u32,
	proj_id:          u32,
	prev_proj_id:     u32,
	pending_proj_id:  u32,
	detached:         bool,
	diff_kind:        Diff_Kind,
	stale:            bool,
	delta_w_mm:       f64,
	delta_h_mm:       f64,

	// Label payload (kind == .Label)
	label_anchor:     Label_Anchor,
	text_style:       u8,
	text_height_mm:   f64,
	geom_text:        [64]u8,
	geom_text_len:    u8,
	geom_height_mm:   f64,

	// Derived / live recomputed state (zero-alloc)
	host_sheet_id:    u32,
	computed_id:      [UI_TEXT_INPUT_CAP]u8,
	computed_id_len:  u8,
	overhang_warn:    bool,
	arrival_t:        f32,
	// Translation-independent, excluded from Packed_Flat_Item.
	bounds_proj_id:   u32,
	bounds_rot_deg:   f64,
	bounds_local:     BBox2_f64,
}

PACKED_FLAG_SELECTED :: u8(1 << 0)
PACKED_FLAG_FLIPPED  :: u8(1 << 1)
PACKED_FLAG_STALE    :: u8(1 << 2)
PACKED_FLAG_DETACHED :: u8(1 << 3)

Packed_Flat_Item :: struct #align(8) {
	pos_mm:          Vec2_f64,
	rot_deg:         f64,
	size_mm:         Vec2_f64,
	delta_w_mm:      f64,
	delta_h_mm:      f64,
	text_height_mm:  f64,
	id:              u32,
	parent_id:       u32,
	proj_id:         u32,
	prev_proj_id:    u32,
	pending_proj_id: u32,
	token_str_id:    u32,
	name_str_id:     u32,
	source_body_id:  u32,
	source_face_id:  u32,
	source_comp_idx: u32,
	qty:             u32,
	part_group_id:   u32,
	sheet_rank:      u16,
	kind:            u8,
	flags:           u8,
	diff_kind:       u8,
	label_anchor:    u8,
	_pad:            [10]u8,
}
#assert(size_of(Packed_Flat_Item) == 128)

pack_flat_item :: proc(it: Flat_Item) -> Packed_Flat_Item {
	fl: u8 = 0
	if it.selected     { fl |= PACKED_FLAG_SELECTED }
	if it.flipped_side { fl |= PACKED_FLAG_FLIPPED }
	if it.stale        { fl |= PACKED_FLAG_STALE }
	if it.detached     { fl |= PACKED_FLAG_DETACHED }
	return Packed_Flat_Item{
		pos_mm          = it.pos_mm,
		rot_deg         = it.rot_deg,
		size_mm         = it.size_mm,
		delta_w_mm      = it.delta_w_mm,
		delta_h_mm      = it.delta_h_mm,
		text_height_mm  = it.text_height_mm,
		id              = it.id,
		parent_id       = it.parent_id,
		proj_id         = it.proj_id,
		prev_proj_id    = it.prev_proj_id,
		pending_proj_id = it.pending_proj_id,
		token_str_id    = it.token_str_id,
		name_str_id     = it.name_str_id,
		source_body_id  = it.source_body_id,
		source_face_id  = it.source_face_id,
		source_comp_idx = it.source_comp_idx,
		qty             = it.qty,
		part_group_id   = it.part_group_id,
		sheet_rank      = it.sheet_rank,
		kind            = u8(it.kind),
		flags           = fl | (it.text_style << 4),
		diff_kind       = u8(it.diff_kind),
		// The anchor byte's upper nibble was zero in older projects (left aligned).
		label_anchor    = u8(it.label_anchor) | (it.text_style & TEXT_ALIGN_MASK),
	}
}

unpack_flat_item :: proc(p: Packed_Flat_Item) -> Flat_Item {
	return Flat_Item{
		id              = p.id,
		parent_id       = p.parent_id,
		kind            = Flat_Item_Kind(p.kind),
		selected        = (p.flags & PACKED_FLAG_SELECTED) != 0,
		pos_mm          = p.pos_mm,
		rot_deg         = p.rot_deg,
		size_mm         = p.size_mm,
		sheet_rank      = p.sheet_rank,
		source_body_id  = p.source_body_id,
		source_face_id  = p.source_face_id,
		source_comp_idx = p.source_comp_idx,
		qty             = p.qty,
		flipped_side    = (p.flags & PACKED_FLAG_FLIPPED) != 0,
		part_group_id   = p.part_group_id,
		token_str_id    = p.token_str_id,
		name_str_id     = p.name_str_id,
		proj_id         = p.proj_id,
		prev_proj_id    = p.prev_proj_id,
		pending_proj_id = p.pending_proj_id,
		detached        = (p.flags & PACKED_FLAG_DETACHED) != 0,
		diff_kind       = Diff_Kind(p.diff_kind),
		stale           = (p.flags & PACKED_FLAG_STALE) != 0,
		delta_w_mm      = p.delta_w_mm,
		delta_h_mm      = p.delta_h_mm,
		label_anchor    = Label_Anchor(p.label_anchor &~ TEXT_ALIGN_MASK),
		text_style      = (p.flags >> 4) | (p.label_anchor & TEXT_ALIGN_MASK),
		text_height_mm  = p.text_height_mm,
		host_sheet_id   = FLAT_ITEM_NONE,
		arrival_t       = 1.0,
	}
}

Vector_Space_State :: struct {
	warp: Warp_Edit,
	effect_id: u32, // Immutable effect definitions and projection links in str_pool.
	undo_selection,pose_range: [2]int, // half-open item ranges
	undo_slots: [dynamic]int, // Selection changes since the last history entry.
	item_slots: map[u32]int,
	curve_slots: map[u32]int,
	curves_sorted_by_id: bool,
	label_count: int,
	warp_group_count: int,
	warp_suspended_count: int,
	warp_groups: [dynamic]int,
	preview_items: map[int]^Flat_Item,
	preview_label: ^Proj_Face_2D, // Scoped to the selected item's canvas draw.
	label_heads: [256]u32, // One-based indices survive label_cache reallocations.
	revision: u64,
	path_revision: u64,
	pieces: [dynamic]Path_Piece,
	artifacts: Artifact_Cache,
	contours: Contour_Table,
	item_tx: [dynamic]Item_Tx,
	curve_tx: [dynamic]Art_Curve_Tx,
	node_tx: [dynamic]Art_Node_Tx,
	allocator:           mem.Allocator,
	items:               [dynamic]Flat_Item,
	curves:              [dynamic]Art_Curve,
	art_nodes:           [dynamic]Art_Node,
	next_node_id:        u32,
	str_pool:            String_Pool,
	proj_pool:           Proj_Pool,
	label_cache:         [dynamic]Label_Cache_Entry,
	next_item_id:        u32,
	next_part_group_id:  u32,
	selected_item:       u32,
	hovered_item:        u32,
	pan_mm:              Vec2_f64,
	zoom:                f32, // pixels per mm
}

flat_item_token :: proc(vs: ^Vector_Space_State, it: ^Flat_Item) -> string {
	return str_pool_get(&vs.str_pool, it.token_str_id)
}

flat_item_name :: proc(vs: ^Vector_Space_State, it: ^Flat_Item) -> string {
	return str_pool_get(&vs.str_pool, it.name_str_id)
}

flat_item_has_prev_proj :: proc(it: ^Flat_Item) -> bool {
	return it.prev_proj_id != PROJ_ID_NONE
}

flat_item_has_pending_proj :: proc(it: ^Flat_Item) -> bool {
	return it.pending_proj_id != PROJ_ID_NONE
}

// Drawing and selection share the same old/new projection IDs.
flat_visible_projections :: proc(it: ^Flat_Item, active: bool, mode: Diff_Mode) -> (old, current: u32) {
	if active && mode == .Changes_Only && it.diff_kind == .Unchanged { return 0, 0 }
	if active ? mode != .New_Only : flat_item_has_prev_proj(it) {
		old = (it.diff_kind == .Removed || flat_item_has_pending_proj(it)) ? it.proj_id : it.prev_proj_id
	}
	if it.diff_kind != .Removed && (!active || mode != .Old_Only) {
		current = flat_item_has_pending_proj(it) ? it.pending_proj_id : it.proj_id
	}
	return
}

flat_item_computed_id :: proc(it: ^Flat_Item) -> string {
	n := clamp(int(it.computed_id_len), 0, len(it.computed_id))
	return string(it.computed_id[:n])
}

flat_item_set_computed_id :: proc(it: ^Flat_Item, s: string) {
	n := min(len(s), len(it.computed_id))
	if n > 0 { mem.copy(&it.computed_id[0], raw_data(s), n) }
	it.computed_id_len = u8(n)
}

flat_item_geom_text :: proc(it: ^Flat_Item) -> string {
	n := clamp(int(it.geom_text_len), 0, len(it.geom_text))
	return string(it.geom_text[:n])
}

flat_item_set_geom_text :: proc(it: ^Flat_Item, s: string) {
	n := min(len(s), len(it.geom_text))
	if n > 0 { mem.copy(&it.geom_text[0], raw_data(s), n) }
	it.geom_text_len = u8(n)
}

normalize_deg_180 :: proc(deg: f64) -> f64 {
	r := math.mod(deg, 360.0)
	if r > 180.0 { r -= 360.0 }
	if r <= -180.0 { r += 360.0 }
	return r
}

// Sheet ID sequence: 0..25 -> 'A'..'Z'; 26..701 -> 'Aa'..'Za', 'Ab'..'Zb', ..., 'Az'..'Zz'
sheet_rank_to_str :: proc(rank: u16, buf: ^[2]u8) -> string {
	if int(rank) >= MAX_SHEET_COUNT {
		buf[0] = '?'
		return string(buf[:1])
	}
	if rank < 26 {
		buf[0] = u8('A') + u8(rank)
		return string(buf[:1])
	}
	off := int(rank) - 26
	buf[0] = u8('A') + u8(off % 26)
	buf[1] = u8('a') + u8(off / 26)
	return string(buf[:2])
}

sheet_str_to_rank :: proc(s: string) -> (rank: u16, ok: bool) {
	t := strings.trim_space(s)
	if len(t) == 1 {
		if t[0] >= 'A' && t[0] <= 'Z' {
			return u16(t[0] - 'A'), true
		}
		return 0, false
	}
	if len(t) == 2 {
		if t[0] >= 'A' && t[0] <= 'Z' && t[1] >= 'a' && t[1] <= 'z' {
			return u16(26 + int(t[1] - 'a') * 26 + int(t[0] - 'A')), true
		}
	}
	return 0, false
}

// Built-in single-line stroke font (6x10 grid in Y-up, descenders to -2)
stroke_glyph_strokes :: proc(ch: u8) -> (strokes: string, advance_units: f64) {
	// Format: strokes separated by ';', points as pairs of base-36/signed chars? Simpler: space-separated x,y pairs!
	// Even cleaner: compact ASCII digit pairs where x in '0'..'6', y in '0'..'9' or 'a'=-1, 'b'=-2.
	switch ch {
	case 'A': return "00 39 60;13 53", 7.8
	case 'B': return "00 09 49 58 56 45 05;45 54 51 40 00", 7.8
	case 'C': return "68 49 29 07 02 20 40 61", 7.8
	case 'D': return "00 09 39 57 52 30 00", 7.8
	case 'E': return "59 09 00 50;05 45", 7.5
	case 'F': return "59 09 00;05 45", 7.3
	case 'G': return "68 49 29 07 02 20 50 62 64 34", 7.8
	case 'H': return "00 09;60 69;05 65", 7.8
	case 'I': return "19 59;39 30;10 50", 7.2
	case 'J': return "29 69;59 52 30 10 02", 7.6
	case 'K': return "00 09;69 04;26 60", 7.8
	case 'L': return "09 00 50", 7.3
	case 'M': return "00 09 34 69 60", 8.0
	case 'N': return "00 09 60 69", 7.8
	case 'O': return "29 49 67 62 40 20 02 07 29", 7.8
	case 'P': return "00 09 49 67 65 44 04", 7.8
	case 'Q': return "29 49 67 62 40 20 02 07 29;42 60", 7.8
	case 'R': return "00 09 49 67 65 44 04;34 60", 7.8
	case 'S': return "68 49 29 08 06 25 44 63 61 40 20 01", 7.8
	case 'T': return "09 69;39 30", 7.6
	case 'U': return "09 02 20 40 62 69", 7.8
	case 'V': return "09 30 69", 7.8
	case 'W': return "09 10 35 50 69", 8.0
	case 'X': return "09 60;69 00", 7.8
	case 'Y': return "09 35 69;35 30", 7.8
	case 'Z': return "09 69 00 60", 7.8

	case 'a': return "15 45 54 50;53 13 02 01 10 40 51", 6.8
	case 'b': return "09 00 40 51 54 45 05", 6.8
	case 'c': return "54 45 15 04 01 10 40 51", 6.6
	case 'd': return "59 50 10 01 04 15 55", 6.8
	case 'e': return "03 53 54 45 15 04 01 10 40 51", 6.8
	case 'f': return "58 49 39 28 20;05 45", 6.2
	case 'g': return "55 15 04 01 10 40 51;55 5a 4b 1b 0a", 6.8
	case 'h': return "09 00;04 15 45 54 50", 6.8
	case 'i': return "25 20;28 27", 4.6
	case 'j': return "35 3a 2b 1b 0a;38 37", 5.2
	case 'k': return "09 00;55 02;23 50", 6.6
	case 'l': return "29 21 30", 4.6
	case 'm': return "05 00;04 15 25 34 30;34 45 55 64 60", 7.8
	case 'n': return "05 00;04 15 45 54 50", 6.8
	case 'o': return "15 45 54 51 40 10 01 04 15", 6.8
	case 'p': return "05 0b;04 15 45 54 51 40 10 01", 6.8
	case 'q': return "55 5b;54 45 15 04 01 10 40 51", 6.8
	case 'r': return "05 00;04 25 45 54", 6.0
	case 's': return "54 45 15 04 13 42 51 40 10 01", 6.6
	case 't': return "28 21 30 50;05 45", 6.0
	case 'u': return "05 01 10 40 51 55", 6.8
	case 'v': return "05 30 55", 6.8
	case 'w': return "05 10 33 50 65", 7.8
	case 'x': return "05 50;55 00", 6.8
	case 'y': return "05 30;55 2a 1b 0b", 6.8
	case 'z': return "05 55 00 50", 6.6

	case '0': return "29 49 67 62 40 20 02 07 29;12 57", 7.8
	case '1': return "17 39 30;10 50", 7.2
	case '2': return "07 29 49 67 65 00 60", 7.8
	case '3': return "08 29 49 67 66 45 25;45 64 61 40 20 01", 7.8
	case '4': return "50 59 03 63", 7.8
	case '5': return "69 19 05 45 63 61 40 10 01", 7.8
	case '6': return "58 49 29 07 01 20 40 61 64 45 05", 7.8
	case '7': return "09 69 20", 7.8
	case '8': return "25 06 08 29 49 68 66 45 25 04 01 20 40 61 64 45", 7.8
	case '9': return "64 44 24 05 08 29 49 67 61 40 20 11", 7.8

	case '?': return "07 29 49 67 65 34 32;31 30", 7.8
	case '-': return "14 54", 7.2
	case '_': return "00 60", 7.4
	case ' ': return "", 5.0
	}
	return "00 60 69 09 00", 7.6
}

build_stroke_label_proj :: proc(text: string, height_mm: f64, allocator := context.allocator, style: u8 = 0) -> Proj_Face_2D {
	h := max(f64(1.0), height_mm)
	scale := h / 9.0
	font := style & TEXT_FONT_MASK
	widths := [4]f64{1, 1, 0.72, 1.25}
	width := widths[font]
	slant: f64 = (style & TEXT_ITALIC) != 0 ? 0.22 : 0
	proj := Proj_Face_2D{
		loops = make([dynamic]Proj_Loop, 0, 16, allocator),
	}
	bbox_init := false
	cursor_x: f64 = 0.0

	decode_y :: proc(c: u8) -> f64 {
		if c >= '0' && c <= '9' { return f64(c - '0') }
		if c == 'a' { return -1.0 }
		if c == 'b' { return -2.0 }
		return 0.0
	}

	for i in 0 ..< len(text) {
		ch := text[i]
		strokes, adv := stroke_glyph_strokes(ch)
		offset: f64
		if font == 1 {
			offset = (9-adv)*0.5
			adv = 9
		}
		if len(strokes) > 0 {
			si := 0
			for si < len(strokes) {
				// Parse one stroke up to ';' or end
				lp := Proj_Loop{
					is_outer = true,
					is_open  = true,
					segments = make([dynamic]Proj_Segment, 0, 8, allocator),
				}
				has_prev := false
				prev_pt: Vec2_f64
				for si < len(strokes) {
					if strokes[si] == ';' {
						si += 1
						break
					}
					if strokes[si] == ' ' {
						si += 1
						continue
					}
					if si + 1 < len(strokes) {
						gx := f64(strokes[si] - '0')
						gy := decode_y(strokes[si + 1])
						pt := Vec2_f64{cursor_x + (offset + gx*width + gy*slant)*scale, gy*scale}
						bbox2_expand_point(&proj.bbox, pt, &bbox_init)
						if has_prev {
							append(&lp.segments, Proj_Segment{
								kind = .Line,
								p0   = prev_pt,
								p1   = pt,
							})
						}
						prev_pt = pt
						has_prev = true
						si += 2
					} else {
						si += 1
					}
				}
				if len(lp.segments) > 0 {
					append(&proj.loops, lp)
					if style & TEXT_BOLD != 0 {
						// A second pen pass carries the weight into single-line exports.
						pass := Proj_Loop{is_outer=true, is_open=true, segments=make([dynamic]Proj_Segment,0,len(lp.segments),allocator)}
						for seg in lp.segments {
							line := seg
							line.p0.x += 0.55*scale
							line.p1.x += 0.55*scale
							bbox2_expand_point(&proj.bbox,line.p0,&bbox_init)
							bbox2_expand_point(&proj.bbox,line.p1,&bbox_init)
							append(&pass.segments,line)
						}
						append(&proj.loops,pass)
					}
				} else {
					delete(lp.segments)
				}
			}
		}
		cursor_x += adv * scale * width
	}

	if !bbox_init {
		proj.bbox = BBox2_f64{min = {0, 0}, max = {max(f64(1.0), h * 0.6), h}}
	}
	return proj
}

proj_face_destroy :: proc(p: ^Proj_Face_2D, allocator: mem.Allocator) {
	for &lp in p.loops {
		for seg in lp.segments {
			if len(seg.points) > 0 {
				delete(seg.points, allocator)
			}
		}
		delete(lp.segments)
	}
	delete(p.loops)
	p^ = Proj_Face_2D{}
}

label_line_proj :: proc(line,family: string,h: f64,style: u8,allocator: mem.Allocator) -> Proj_Face_2D {
	if family != "" { return windows_text_proj(line,family,h,style,allocator) }
	for ch in line {
		if ch > 127 { return windows_text_proj(line,"Segoe UI",h,style,allocator) }
	}
	return build_stroke_label_proj(line,h,allocator,style)
}

// Align the actual contours, including italic overhang, relative to the widest line.
label_text_proj :: proc(text,family: string,h: f64,style: u8,allocator: mem.Allocator) -> Proj_Face_2D {
	if strings.index_byte(text,'\n') < 0 { return label_line_proj(text,family,h,style,allocator) }
	lines := strings.split(text,"\n",context.temp_allocator)
	rows := make([]Proj_Face_2D,len(lines),context.temp_allocator)
	width: f64
	loop_count := 0
	for line,i in lines {
		if strings.trim_space(line) == "" { continue }
		rows[i] = label_line_proj(line,family,h,style,allocator)
		b := rows[i].bbox
		width = max(width,b.max.x-b.min.x)
		loop_count += len(rows[i].loops)
	}
	result := Proj_Face_2D{loops=make([dynamic]Proj_Loop,0,loop_count,allocator)}
	init := false
	for row,i in rows {
		if len(row.loops) > 0 {
			b := row.bbox
			delta := Vec2_f64{(width-(b.max.x-b.min.x))*text_alignment(style)-b.min.x,-1.25*h*f64(i)}
			bbox2_expand_point(&result.bbox,b.min+delta,&init)
			bbox2_expand_point(&result.bbox,b.max+delta,&init)
			for lp in row.loops {
				for &seg in lp.segments {
					seg.p0 += delta
					seg.p1 += delta
					if seg.kind == .Cubic_Bezier { seg.c1 += delta; seg.c2 += delta }
				}
				append(&result.loops,lp)
			}
		}
		// The result now owns each loop's segment array.
		if row.loops != nil { delete(row.loops) }
	}
	return result
}

vector_space_ensure_label_proj :: proc(vs: ^Vector_Space_State, text: string, height_mm: f64, style: u8 = 0, family_id: u32 = 0) -> ^Proj_Face_2D {
	h := max(f64(1.0), height_mm)
	n := min(len(text), UI_TEXT_INPUT_CAP)
	tstr := text[:n]
	key_h := fnv64a_str(tstr) ~ u64(style) ~ (u64(family_id) << 8)
	bucket := key_h % len(vs.label_heads)
	for link := vs.label_heads[bucket]; link != 0; {
		e := &vs.label_cache[link-1]
		link = e.next
		if e.family_id == family_id && e.style == style && e.hash == key_h && int(e.text_len) == n && math.abs(e.height_mm - h) <= 1e-6 && string(e.text[:n]) == tstr {
			return &e.proj
		}
	}
	// Keep at least one working set of sheet labels across redraws.
	if len(vs.label_cache) >= max(256, 2*vs.label_count) {
		for &e in vs.label_cache {
			proj_face_destroy(&e.proj, vs.allocator)
		}
		clear(&vs.label_cache)
		vs.label_heads = {}
	}
	entry := Label_Cache_Entry{
		next      = vs.label_heads[bucket],
		hash      = key_h,
		style     = style,
		height_mm = h,
		text_len  = u8(n),
		family_id = family_id,
	}
	if n > 0 {
		mem.copy(&entry.text[0], raw_data(tstr), n)
		family := str_pool_get(&vs.str_pool,family_id)
		entry.proj = label_text_proj(tstr,family,h,style,vs.allocator)
	}
	append(&vs.label_cache, entry)
	vs.label_heads[bucket] = u32(len(vs.label_cache))
	return &vs.label_cache[len(vs.label_cache) - 1].proj
}

vector_space_get_label_proj :: proc(vs: ^Vector_Space_State, it: ^Flat_Item) -> ^Proj_Face_2D {
	if vs == nil || it == nil || it.kind != .Label {
		return nil
	}
	if vs.preview_label != nil && it.id == vs.selected_item { return vs.preview_label }
	t := flat_item_geom_text(it)
	if content := flat_item_name(vs,it); content != "" { t = content }
	if len(t) == 0 {
		t = flat_item_computed_id(it)
	}
	if len(t) == 0 {
		t = "?"
	}
	th := (it.geom_height_mm > 0) ? it.geom_height_mm : max(f64(1.0), it.text_height_mm)
	return vector_space_ensure_label_proj(vs, t, th, it.text_style,it.token_str_id)
}

flat_item_destroy :: proc(it: ^Flat_Item, allocator: mem.Allocator) {
	_ = allocator
	it^ = Flat_Item{}
}

vector_space_find_by_id :: proc(vs: ^Vector_Space_State, item_id: u32) -> int {
	if item_id == FLAT_ITEM_NONE { return -1 }
	// Append-only projects keep IDs in slot order. Check before falling back after deletions.
	if item_id > 0 && int(item_id) <= len(vs.items) && vs.items[item_id-1].id == item_id { return int(item_id)-1 }
	// Edits can move slots between rebuilds. Validate before using the index.
	if i, ok := vs.item_slots[item_id]; ok && i < len(vs.items) && vs.items[i].id == item_id { return i }
	for &it, idx in vs.items {
		if it.id == item_id { return idx }
	}
	return -1
}

vector_space_find_curve_by_id :: proc(vs: ^Vector_Space_State, item_id: u32) -> int {
	if item_id == FLAT_ITEM_NONE || len(vs.curves) == 0 { return -1 }
	if vs.curves_sorted_by_id {
		lo, hi := 0, len(vs.curves)
		for lo < hi {
			mid := lo + (hi - lo) / 2
			cid := vs.curves[mid].id
			if cid == item_id { return mid }
			if cid < item_id { lo = mid + 1 } else { hi = mid }
		}
	}
	if i, ok := vs.curve_slots[item_id]; ok && i < len(vs.curves) && vs.curves[i].id == item_id { return i }
	for &c, idx in vs.curves {
		if c.id == item_id { return idx }
	}
	return -1
}

vector_space_total_count :: proc(vs: ^Vector_Space_State) -> int {
	return len(vs.items) + len(vs.curves)
}

vector_space_find_by_body :: proc(vs: ^Vector_Space_State, body_id: u32) -> int {
	for it, idx in vs.items {
		if it.kind == .Part && it.source_body_id == body_id {
			return idx
		}
	}
	return -1
}

vector_space_has_active_part_for_body :: proc(vs: ^Vector_Space_State, body_id: u32) -> bool {
	for it in vs.items {
		if it.kind == .Part && !it.detached && it.source_body_id == body_id && it.diff_kind != .Removed {
			return true
		}
	}
	return false
}

vector_space_has_active_part_for_component :: proc(vs: ^Vector_Space_State, token: string, comp_idx: u32 = max(u32)) -> bool {
	for &it in vs.items {
		if it.kind != .Part || it.detached || it.diff_kind == .Removed { continue }
		it_tok := flat_item_token(vs, &it)
		if len(token) > 0 && it_tok == token {
			return true
		}
		if len(token) == 0 && comp_idx != max(u32) && it.source_comp_idx == comp_idx {
			return true
		}
	}
	return false
}

vector_space_find_by_token :: proc(vs: ^Vector_Space_State, token: string) -> int {
	if len(token) == 0 { return -1 }
	for &it, idx in vs.items {
		if it.kind == .Part && flat_item_token(vs, &it) == token {
			return idx
		}
	}
	return -1
}

vector_space_count_kind :: proc(vs: ^Vector_Space_State, kind: Flat_Item_Kind) -> int {
	cnt := 0
	for it in vs.items {
		if it.kind == kind { cnt += 1 }
	}
	return cnt
}

vector_space_sheet_rank_in_use :: proc(vs: ^Vector_Space_State, rank: u16, exclude_id: u32 = FLAT_ITEM_NONE) -> bool {
	for it in vs.items {
		if it.kind == .Sheet && it.id != exclude_id && it.sheet_rank == rank {
			return true
		}
	}
	return false
}

vector_space_next_free_sheet_rank :: proc(vs: ^Vector_Space_State) -> (rank: u16, ok: bool) {
	used: [MAX_SHEET_COUNT]bool
	for it in vs.items {
		if it.kind == .Sheet && int(it.sheet_rank) < MAX_SHEET_COUNT {
			used[it.sheet_rank] = true
		}
	}
	for r in 0 ..< MAX_SHEET_COUNT {
		if !used[r] {
			return u16(r), true
		}
	}
	return 0, false
}

flat_item_geometric_parent_idx :: proc(vs: ^Vector_Space_State, it: ^Flat_Item) -> int {
	if it.parent_id == FLAT_ITEM_NONE { return -1 }
	pidx := vector_space_find_by_id(vs, it.parent_id)
	if pidx < 0 || vs.items[pidx].kind == .Group { return -1 }
	return pidx
}

flat_item_local_size_mm :: proc(vs: ^Vector_Space_State, it: ^Flat_Item) -> Vec2_f64 {
	if it.kind == .Group {
		return {0, 0}
	}
	if it.kind == .Sheet {
		return {max(f64(1.0), it.size_mm.x), max(f64(1.0), it.size_mm.y)}
	}
	if it.kind == .Label {
		th := max(f64(1.0), it.text_height_mm)
		if lp := vector_space_get_label_proj(vs, it); lp != nil {
			w := lp.bbox.max.x - lp.bbox.min.x
			h := lp.bbox.max.y - lp.bbox.min.y
			return {max(th * 0.5, w), max(th, h)}
		}
		return {th * 0.6, th}
	}
	if bb, ok := proj_pool_bbox(&vs.proj_pool, it.proj_id); ok {
		return {max(f64(1.0), bb.max.x - bb.min.x), max(f64(1.0), bb.max.y - bb.min.y)}
	}
	return {1.0, 1.0}
}

rotate_vec2_cw_deg :: proc(v: Vec2_f64, deg: f64) -> Vec2_f64 {
	if math.abs(deg) < 1e-12 { return v }
	th := deg * (math.PI / 180.0)
	c := math.cos(th)
	s := math.sin(th)
	return Vec2_f64{v.x * c - v.y * s, v.x * s + v.y * c}
}

// Resolves world top-left of unrotated local box + world CW rotation (deg)
// Scoped to canvas emission. A label also reads its parent's preview pose.
vector_edit_item :: proc(vs: ^Vector_Space_State,i: int) -> ^Flat_Item {
	if vs.preview_items == nil { return &vs.items[i] }
	if it := vs.preview_items[i]; it != nil { return it }
	it := new(Flat_Item,context.temp_allocator)
	it^ = vs.items[i]
	vs.preview_items[i] = it
	return it
}

vector_view_item :: proc(vs: ^Vector_Space_State,i: int) -> ^Flat_Item {
	if vs.preview_items != nil {
		if it := vs.preview_items[i]; it != nil { return it }
	}
	return &vs.items[i]
}

flat_item_world_pose :: proc(vs: ^Vector_Space_State, it: ^Flat_Item, depth: int = 0) -> (pos_mm: Vec2_f64, rot_deg: f64) {
	if it.kind == .Group || depth >= 8 {
		return it.pos_mm, it.rot_deg
	}
	pidx := flat_item_geometric_parent_idx(vs, it)
	if pidx < 0 {
		return it.pos_mm, it.rot_deg
	}
	par := vector_view_item(vs,pidx)
	p_pos, p_rot := flat_item_world_pose(vs, par, depth + 1)
	p_size := flat_item_local_size_mm(vs, par)
	p_center := p_pos + p_size * 0.5
	c_size := flat_item_local_size_mm(vs, it)

	local_c := it.pos_mm
	if it.kind == .Label && it.label_anchor == .Bottom_Right {
		margin := min(f64(8.0), min(p_size.x, p_size.y) * 0.15)
		local_c = Vec2_f64{
			p_size.x * 0.5 - margin - c_size.x * 0.5,
			p_size.y * 0.5 - margin - c_size.y * 0.5,
		}
	}
	world_c := p_center + rotate_vec2_cw_deg(local_c, p_rot)
	return world_c - c_size * 0.5, normalize_deg_180(p_rot + it.rot_deg)
}

flat_item_world_center_mm :: proc(vs: ^Vector_Space_State, it: ^Flat_Item) -> Vec2_f64 {
	pos, _ := flat_item_world_pose(vs, it)
	sz := flat_item_local_size_mm(vs, it)
	return pos + sz * 0.5
}

flat_item_world_corners_mm :: proc(vs: ^Vector_Space_State, it: ^Flat_Item) -> [4]Vec2_f64 {
	pos, rot := flat_item_world_pose(vs, it)
	sz := flat_item_local_size_mm(vs, it)
	c := pos + sz * 0.5
	hw := sz.x * 0.5
	hh := sz.y * 0.5
	return [4]Vec2_f64{
		c + rotate_vec2_cw_deg({-hw, -hh}, rot),
		c + rotate_vec2_cw_deg({+hw, -hh}, rot),
		c + rotate_vec2_cw_deg({+hw, +hh}, rot),
		c + rotate_vec2_cw_deg({-hw, +hh}, rot),
	}
}

// Exact rotated world-mm bounding box (including exact arc cardinal extrema)
flat_item_world_bbox_mm :: proc(vs: ^Vector_Space_State, it: ^Flat_Item, rotated: ^map[[2]u64]BBox2_f64 = nil) -> (b: BBox2_f64, ok: bool) {
	if it.kind == .Group {
		init := false
		for &ch in vs.items {
			if ch.kind == .Group { continue }
			if flat_item_is_descendant_of(vs, ch.id, it.id) {
				if cb, has_cb := flat_item_world_bbox_mm(vs, &ch, rotated); has_cb {
					bbox2_expand_point(&b, cb.min, &init)
					bbox2_expand_point(&b, cb.max, &init)
				}
			}
		}
		for &c in vs.curves {
			if c.parent_id == it.id || (c.parent_id != FLAT_ITEM_NONE && flat_item_is_descendant_of(vs, c.parent_id, it.id)) {
				if cb, has_cb := art_curve_world_bounds(vs, &c); has_cb {
					bbox2_expand_point(&b, cb.min, &init)
					bbox2_expand_point(&b, cb.max, &init)
				}
			}
		}
		return b, init
	}
	pos, rot := flat_item_world_pose(vs, it)
	if it.kind == .Sheet {
		if math.abs(rot) < 1e-12 {
			return BBox2_f64{min = pos, max = pos + flat_item_local_size_mm(vs, it)}, true
		}
		init := false
		for corner in flat_item_world_corners_mm(vs, it) {
			bbox2_expand_point(&b, corner, &init)
		}
		return b, init
	}
	if it.kind == .Label {
		lp_proj := vector_space_get_label_proj(vs, it)
		if lp_proj == nil || len(lp_proj.loops) == 0 {
			sz := flat_item_local_size_mm(vs, it)
			return BBox2_f64{min = pos, max = pos + sz}, true
		}
		if math.abs(rot) < 1e-12 {
			w := lp_proj.bbox.max.x - lp_proj.bbox.min.x
			h := lp_proj.bbox.max.y - lp_proj.bbox.min.y
			return BBox2_f64{min = pos, max = pos + Vec2_f64{w, h}}, true
		}
		init := false
		pb := lp_proj.bbox
		for lp in lp_proj.loops {
			for seg in lp.segments {
				if seg.kind == .Line {
					bbox2_expand_point(&b, flat_map_point_sheet_mm(pos, rot, pb, seg.p0), &init)
					bbox2_expand_point(&b, flat_map_point_sheet_mm(pos, rot, pb, seg.p1), &init)
				}
			}
		}
		if !init {
			sz := flat_item_local_size_mm(vs, it)
			return BBox2_f64{min = pos, max = pos + sz}, true
		}
		return b, true
	}
	pp := &vs.proj_pool
	slot := proj_pool_slot(pp, it.proj_id)
	if slot < 0 || pp.loop_count[slot] == 0 {
		sz := flat_item_local_size_mm(vs, it)
		return BBox2_f64{min = pos, max = pos + sz}, true
	}
	pb := pp.bboxes[slot]
	if math.abs(rot) < 1e-12 {
		w := pb.max.x - pb.min.x
		h := pb.max.y - pb.min.y
		return BBox2_f64{min = pos, max = pos + Vec2_f64{w, h}}, true
	}
	if it.bounds_proj_id != it.proj_id || it.bounds_rot_deg != rot {
		// Identical projections at the same world angle differ only by translation.
		key := [2]u64{u64(it.proj_id), transmute(u64)rot}
		shared: BBox2_f64
		found := false
		if rotated != nil { shared, found = rotated^[key] }
		if found {
			it.bounds_local = shared
		} else {
			it.bounds_local = flat_part_rotated_bounds(vs, it, slot, rot)
			if rotated != nil { rotated^[key] = it.bounds_local }
		}
		it.bounds_proj_id = it.proj_id
		it.bounds_rot_deg = rot
	}
	return {pos + it.bounds_local.min, pos + it.bounds_local.max}, true
}

flat_part_rotated_bounds :: proc(vs: ^Vector_Space_State, it: ^Flat_Item, slot: int, rot: f64, only_loop := -1) -> (b: BBox2_f64) {
	pp := &vs.proj_pool
	pb := pp.bboxes[slot]
	pos := Vec2_f64{}
	theta := rot * (math.PI / 180.0)
	init := false
	ls := int(pp.loop_start[slot])
	lc := int(pp.loop_count[slot])
	for li in max(0,only_loop) ..< (only_loop < 0 ? lc : only_loop+1) {
		lp := pp.loops[ls + li]
		ss := int(lp.seg_start)
		for si in 0 ..< int(lp.seg_count) {
			seg := pp.segs[ss + si]
			switch Proj_Seg_Kind(seg.kind) {
			case .Line:
				bbox2_expand_point(&b, flat_map_point_sheet_mm(pos, rot, pb, seg.p0), &init)
				bbox2_expand_point(&b, flat_map_point_sheet_mm(pos, rot, pb, seg.p1), &init)
			case .Circle:
				c := flat_map_point_sheet_mm(pos, rot, pb, seg.center)
				bbox2_expand_point(&b, Vec2_f64{c.x - seg.radius, c.y - seg.radius}, &init)
				bbox2_expand_point(&b, Vec2_f64{c.x + seg.radius, c.y + seg.radius}, &init)
			case .Arc:
				c := flat_map_point_sheet_mm(pos, rot, pb, seg.center)
				a0_yd := normalize_angle_2pi(-seg.start_angle + theta)
				a1_yd := normalize_angle_2pi(-seg.end_angle + theta)
				bbox2_expand_arc(&b, c, seg.radius, a0_yd, a1_yd, seg.is_ccw == 0, &init)
			case .Polyline:
				if (seg.c1 != Vec2_f64{} && seg.c2 != Vec2_f64{}) {
					c := flat_map_point_sheet_mm(pos, rot, pb, seg.center)
					a := flat_map_point_sheet_mm(pos, rot, pb, seg.center + seg.c1) - c
					axis_b := flat_map_point_sheet_mm(pos, rot, pb, seg.center + seg.c2) - c
					bbox2_expand_ellipse(&b, c, a, axis_b, &init)
					continue
				}
				ps := int(seg.pt_start)
				for pi in 0 ..< int(seg.pt_count) {
					pt := Vec2_f64{pp.pts_x[ps + pi], pp.pts_y[ps + pi]}
					bbox2_expand_point(&b, flat_map_point_sheet_mm(pos, rot, pb, pt), &init)
				}
			case .Cubic_Bezier:
				mp0 := flat_map_point_sheet_mm(pos, rot, pb, seg.p0)
				mc1 := flat_map_point_sheet_mm(pos, rot, pb, seg.c1)
				mc2 := flat_map_point_sheet_mm(pos, rot, pb, seg.c2)
				mp1 := flat_map_point_sheet_mm(pos, rot, pb, seg.p1)
				bbox2_expand_cubic_bezier(&b, mp0, mc1, mc2, mp1, &init)
			}
		}
	}
	if !init {
		sz := flat_item_local_size_mm(vs, it)
		return {max = sz}
	}
	return b
}

bbox_inside_mm :: proc(b, box: BBox2_f64) -> bool {
	return b.min.x >= box.min.x && b.min.y >= box.min.y && b.max.x <= box.max.x && b.max.y <= box.max.y
}

// A point query accumulates even-odd parity. A crossing query stops at the first contour hit.
Contour_Query :: struct {
	box: BBox2_f64,
	point, inside: bool,
	nearest: ^f64,
}

contour_line :: proc(q: ^Contour_Query, a, b: Vec2_f64) -> bool {
	if !q.point { return segment_intersects_rect(a, b, q.box) }
	p := q.box.min
	if q.nearest != nil { q.nearest^ = min(q.nearest^, point_to_segment_dist2d(p, a, b)) }
	if (a.y > p.y) != (b.y > p.y) && p.x < a.x + (p.y - a.y) * (b.x - a.x) / (b.y - a.y) {
		q.inside = !q.inside
	}
	return false
}

// Transform the query corners to unit-circle coordinates, preserving tangencies.
contour_ellipse :: proc(q: ^Contour_Query, c, u, v: Vec2_f64) -> bool {
	det := u.x * v.y - u.y * v.x
	if math.abs(det) < 1e-14 { return false }
	lo, hi := q.box.min, q.box.max
	corners := [4]Vec2_f64{lo, {hi.x, lo.y}, hi, {lo.x, hi.y}}
	outside := false
	for &p in corners {
		d := p - c
		p = Vec2_f64{d.x * v.y - d.y * v.x, u.x * d.y - u.y * d.x} / det
		inside := p.x * p.x + p.y * p.y <= 1
		if q.point {
			if q.nearest != nil {
				// Work in the ellipse's orthogonal axes. Circles need no iteration.
				rx, ry := math.hypot(u.x, u.y), math.hypot(v.x, v.y)
				if rx == ry {
					q.nearest^ = min(q.nearest^, math.abs(math.hypot(d.x, d.y) - rx))
				} else {
					x, y := math.abs(p.x)*rx, math.abs(p.y)*ry
					if rx < ry { rx, ry, x, y = ry, rx, y, x }
					// Closest point satisfies X = x*rx²/(rx²+t), likewise Y.
					a, b := rx*rx, ry*ry
					left, right := -b, rx*x + ry*y
					for _ in 0 ..< 48 {
						t := (left+right)*0.5
						if t == left || t == right { break }
						s, h := x*rx/(a+t), y*ry/(b+t)
						if s*s+h*h > 1 { left = t } else { right = t }
					}
					px := min(rx, x*a/(a+right))
					py := y*b/(b+right)
					if y == 0 { py = ry*math.sqrt(max(0.0, 1-px*px/a)) }
					q.nearest^ = min(q.nearest^, math.hypot(px-x, py-y))
				}
			}
			if inside { q.inside = !q.inside }
			return false
		}
		if !inside { outside = true }
	}
	if !outside { return false }
	if bbox_inside_mm({c, c}, q.box) { return true }
	for p, i in corners {
		if point_to_segment_dist2d({}, p, corners[(i + 1) % 4]) <= 1 { return true }
	}
	return false
}

contour_arc :: proc(q: ^Contour_Query, c, a, b: Vec2_f64, r, a0, a1: f64, ccw: bool) -> bool {
	if q.point {
		p := q.box.min
		d := p - c
		// Replace the arc by its chord, then XOR the circular segment between them.
		chord := q^
		chord.nearest = nil
		_ = contour_line(&chord, a, b)
		q.inside = chord.inside
		if q.nearest != nil {
			dist := math.abs(math.hypot(d.x, d.y)-r)
			if !angle_in_arc_sweep(a0, a1, math.atan2(d.y, d.x), ccw) {
				dist = min(math.hypot(p.x-a.x, p.y-a.y), math.hypot(p.x-b.x, p.y-b.y))
			}
			q.nearest^ = min(q.nearest^, dist)
		}
		if d.x*d.x + d.y*d.y <= r*r {
			side := (b.x-a.x)*(p.y-a.y) - (b.y-a.y)*(p.x-a.x)
			if (ccw ? side < 0 : side > 0) { q.inside = !q.inside }
		}
		return false
	}
	if bbox_inside_mm({a, a}, q.box) || bbox_inside_mm({b, b}, q.box) { return true }
	for axis in 0 ..< 2 {
		j := 1 - axis
		for edge in ([2]f64{q.box.min[axis], q.box.max[axis]}) {
			d := edge - c[axis]
			if math.abs(d) > r { continue }
			h := math.sqrt(max(0.0, r*r - d*d))
			for offset in ([2]f64{-h, h}) {
				if c[j]+offset < q.box.min[j] || c[j]+offset > q.box.max[j] { continue }
				angle := axis == 0 ? math.atan2(offset, d) : math.atan2(d, offset)
				if angle_in_arc_sweep(a0, a1, angle, ccw) { return true }
			}
		}
	}
	return false
}

// Prune the control hull before splitting. No per-hover point buffers.
contour_cubic :: proc(q: ^Contour_Query, a, u, v, b: Vec2_f64, depth := 0) -> bool {
	pad := q.nearest != nil ? q.nearest^ : 0.0
	if max(a.y, u.y, v.y, b.y) < q.box.min.y-pad || min(a.y, u.y, v.y, b.y) > q.box.max.y+pad ||
	   max(a.x, u.x, v.x, b.x) < q.box.min.x-pad || (!q.point && min(a.x, u.x, v.x, b.x) > q.box.max.x) { return false }
	if depth >= 20 || (q.point && min(a.x, u.x, v.x, b.x) > q.box.min.x+pad) ||
	   max(point_to_segment_dist2d(u, a, b), point_to_segment_dist2d(v, a, b)) < 1e-6 {
		return contour_line(q, a, b)
	}
	au, uv, vb := (a+u)*0.5, (u+v)*0.5, (v+b)*0.5
	l, h := (au+uv)*0.5, (uv+vb)*0.5
	mid := (l+h)*0.5
	return contour_cubic(q, a, au, l, mid, depth+1) || contour_cubic(q, mid, h, vb, b, depth+1)
}

part_contour_hit :: proc(vs: ^Vector_Space_State, it: ^Flat_Item, box: BBox2_f64, point: bool, cuts_only := false, nearest: ^f64 = nil, only_loop := -1) -> bool {
	pp := &vs.proj_pool
	slot := proj_pool_slot(pp, it.proj_id)
	if slot < 0 { return false }
	pos, rot := flat_item_world_pose(vs, it)
	pb := pp.bboxes[slot]
	theta := rot * (math.PI / 180.0)
	q := Contour_Query{box = box, point = point, nearest = nearest}
	start := pp.loop_start[slot]
	count := pp.loop_count[slot]
	if only_loop >= 0 { start += u32(only_loop); count = 1 }
	for lp in pp.loops[start : start + count] {
		if (point || cuts_only) && (lp.is_open != 0 || Proj_Layer(lp.layer) != .Cut) { continue }
		for seg in pp.segs[lp.seg_start : lp.seg_start + lp.seg_count] {
			kind := Proj_Seg_Kind(seg.kind)
			switch kind {
			case .Line:
				if contour_line(&q, flat_map_point_sheet_mm(pos, rot, pb, seg.p0), flat_map_point_sheet_mm(pos, rot, pb, seg.p1)) { return true }
			case .Arc:
				c := flat_map_point_sheet_mm(pos, rot, pb, seg.center)
				a := flat_map_point_sheet_mm(pos, rot, pb, seg.p0)
				b := flat_map_point_sheet_mm(pos, rot, pb, seg.p1)
				if contour_arc(&q, c, a, b, seg.radius, theta - seg.start_angle, theta - seg.end_angle, seg.is_ccw == 0) { return true }
			case .Circle:
				c := flat_map_point_sheet_mm(pos, rot, pb, seg.center)
				if contour_ellipse(&q, c, {seg.radius, 0}, {0, seg.radius}) { return true }
			case .Polyline:
				if (seg.c1 != Vec2_f64{} && seg.c2 != Vec2_f64{}) {
					c := flat_map_point_sheet_mm(pos, rot, pb, seg.center)
					u := flat_map_point_sheet_mm(pos, rot, pb, seg.center + seg.c1) - c
					v := flat_map_point_sheet_mm(pos, rot, pb, seg.center + seg.c2) - c
					if contour_ellipse(&q, c, u, v) { return true }
					continue
				}
				prev: Vec2_f64
				for i in seg.pt_start ..< seg.pt_start + seg.pt_count {
					p := flat_map_point_sheet_mm(pos, rot, pb, {pp.pts_x[i], pp.pts_y[i]})
					if i != seg.pt_start && contour_line(&q, prev, p) { return true }
					prev = p
				}
			case .Cubic_Bezier:
				if contour_cubic(&q, flat_map_point_sheet_mm(pos, rot, pb, seg.p0), flat_map_point_sheet_mm(pos, rot, pb, seg.c1),
				                 flat_map_point_sheet_mm(pos, rot, pb, seg.c2), flat_map_point_sheet_mm(pos, rot, pb, seg.p1)) { return true }
			}
		}
	}
	return q.inside
}

// Measure exact curve extrema along the sheet axes. Only an existing owner survives partial overlap.
Sheet_Bounds :: struct {
	item: ^Flat_Item,
	center, half, extent: Vec2_f64,
	rot: f64,
}

part_sheet_relation :: proc(vs: ^Vector_Space_State, it: ^Flat_Item, sheet: Sheet_Bounds, pos: Vec2_f64, rot: f64, half: Vec2_f64) -> (contained, overlaps: bool) {
	sh_rot, sh_half := sheet.rot, sheet.half
	center := rotate_vec2_cw_deg((pos + half) - sheet.center, -sh_rot)
	if math.abs(rot-sh_rot) < 1e-12 {
		if math.abs(center.x)+half.x <= sh_half.x+1e-3 && math.abs(center.y)+half.y <= sh_half.y+1e-3 { return true, true }
		if math.abs(center.x) >= sh_half.x+half.x || math.abs(center.y) >= sh_half.y+half.y { return false, false }
	}
	reach := half.x + half.y
	if math.abs(center.x) > sh_half.x + reach || math.abs(center.y) > sh_half.y + reach { return false, false }

	// A part well inside the sheet needs no curve walk, even while rotating.
	if math.abs(center.x) + reach <= sh_half.x && math.abs(center.y) + reach <= sh_half.y { return true, true }
	local := it^
	local.parent_id = FLAT_ITEM_NONE
	local.pos_mm = center - half
	local.rot_deg = rot - sh_rot
	b, ok := flat_item_world_bbox_mm(vs, &local)
	if !ok { return false, false }
	box := BBox2_f64{-sh_half, sh_half}
	tol := Vec2_f64{1e-3, 1e-3}
	if bbox_inside_mm(b, {-sh_half - tol, sh_half + tol}) { return true, true }
	if b.max.x <= box.min.x || b.max.y <= box.min.y || b.min.x >= box.max.x || b.min.y >= box.max.y { return false, false }
	return false, part_contour_hit(vs, &local, box, false) || part_contour_hit(vs, &local, {}, true)
}

flat_item_is_descendant_of :: proc(vs: ^Vector_Space_State, item_id, ancestor_id: u32) -> bool {
	cur := item_id
	for depth in 0 ..< 8 {
		_ = depth
		idx := vector_space_find_by_id(vs, cur)
		if idx < 0 { return false }
		pid := vs.items[idx].parent_id
		if pid == FLAT_ITEM_NONE { return false }
		if pid == ancestor_id { return true }
		cur = pid
	}
	return false
}

// Recomputes all Sheet IDs, Part host_sheet_id + overhang + group IDs (e.g. AB1), and Label vector strokes
vector_index_items :: proc(vs: ^Vector_Space_State) {
	clear(&vs.item_slots)
	clear(&vs.curve_slots)
	clear(&vs.warp_groups)
	vs.label_count,vs.warp_group_count,vs.warp_suspended_count = 0,0,0
	for &it, i in vs.items {
		if it.kind == .Label { vs.label_count += 1 }
		if it.kind == .Group {
			it.warp_first = 0
			if it.token_str_id != 0 {
				vs.warp_group_count += 1
				if vs.warp_groups.allocator.procedure == nil { vs.warp_groups = make([dynamic]int, vs.allocator) }
				append(&vs.warp_groups, i)
				if warp_is_suspended(vs, &it) { vs.warp_suspended_count += 1 }
			}
		}
		if it.id == u32(i+1) { continue }
		if vs.item_slots == nil { vs.item_slots = make(map[u32]int, len(vs.items), vs.allocator) }
		vs.item_slots[it.id] = i
	}
	vs.curves_sorted_by_id = true
	prev_id: u32 = 0
	for &c in vs.curves {
		art_set_warp_output(&c, false)
		if c.id <= prev_id { vs.curves_sorted_by_id = false }
		prev_id = c.id
	}
	if !vs.curves_sorted_by_id && len(vs.curves) > 0 {
		if vs.curve_slots == nil {
			vs.curve_slots = make(map[u32]int, len(vs.curves), vs.allocator)
		}
		for &c, i in vs.curves {
			vs.curve_slots[c.id] = i
		}
	}
	if vs.warp_group_count == 0 { return }
	for &c, i in vs.curves {
		if parent := warp_parent_curve(vs, &c); parent >= 0 {
			art_set_warp_output(&c, true)
			c.nodes, c.targets = 0, 0
			if vs.items[parent].warp_first == 0 { vs.items[parent].warp_first = u32(i+1) }
		}
	}
}

vector_space_recompute_ids :: proc(vs: ^Vector_Space_State) {
	vs.revision += 1
	vector_index_items(vs)
	// 1. Sheet & Group IDs & reset sheet-derived fields
	for &it in vs.items {
		if it.kind == .Sheet {
			buf: [2]u8
			flat_item_set_computed_id(&it, sheet_rank_to_str(it.sheet_rank, &buf))
			it.host_sheet_id = FLAT_ITEM_NONE
			it.overhang_warn = false
		} else if it.kind == .Group {
			gn := flat_item_name(vs, &it)
			flat_item_set_computed_id(&it, (len(gn) > 0) ? gn : "Group")
			it.host_sheet_id = FLAT_ITEM_NONE
			it.overhang_warn = false
		}
	}

	vector_update_hosts(vs, false)
	vector_update_part_ids(vs)
}

// Preview only moving parts. Commit reconciles stationary parts and label IDs once.
vector_update_hosts :: proc(vs: ^Vector_Space_State, preview: bool,selection: ^Inspector_Summary = nil) -> (changed: bool) {
	count := selection != nil ? len(selection.sheets) : len(vs.items)
	sheets := make([dynamic]Sheet_Bounds, 0, min(count, MAX_SHEET_COUNT), context.temp_allocator)
	for k := count-1; k >= 0; k -= 1 {
		si := selection != nil ? selection.sheets[k] : k
		sh := vector_view_item(vs,si)
		if sh.kind != .Sheet { continue }
		pos, rot := flat_item_world_pose(vs, sh)
		half := flat_item_local_size_mm(vs, sh)*0.5
		extent := half
		if math.abs(rot) >= 1e-12 {
			extent = {half.x+half.y, half.x+half.y}
		}
		append(&sheets, Sheet_Bounds{sh, pos+half, half, extent, rot})
	}
	// Bound adjacent sheets without changing overlap priority.
	BLOCK :: 16
	blocks := make([]BBox2_f64, (len(sheets)+BLOCK-1)/BLOCK, context.temp_allocator)
	for sheet, i in sheets {
		init := i%BLOCK != 0
		bbox2_expand_point(&blocks[i/BLOCK], sheet.center-sheet.extent, &init)
		bbox2_expand_point(&blocks[i/BLOCK], sheet.center+sheet.extent, &init)
	}
	// A resized sheet can affect stationary parts. A local part edit cannot.
	local := selection != nil && !selection.has_sheet
	count = local ? len(selection.item_slots) : len(vs.items)
	for k in 0 ..< count {
		idx := local ? selection.item_slots[k] : k
		it := vector_view_item(vs,idx)
		if it.kind != .Part || (preview && !it.in_transform) { continue }
		if it.diff_kind == .Removed {
			if selection == nil { it.host_sheet_id,it.sheet_rank,it.overhang_warn = FLAT_ITEM_NONE,0,false }
			continue
		}
		pos, rot := flat_item_world_pose(vs,it)
		half := flat_item_local_size_mm(vs,it) * 0.5
		host_id := FLAT_ITEM_NONE
		rank,overhang := u16(0),false
		center := pos + half
		reach := half.x + half.y + 1e-3
		for i := 0; i < len(sheets); i += 1 {
			if i%BLOCK == 0 {
				b := blocks[i/BLOCK]
				if center.x+reach < b.min.x || center.y+reach < b.min.y ||
				   center.x-reach > b.max.x || center.y-reach > b.max.y {
					i += BLOCK-1
					continue
				}
			}
			sheet := &sheets[i]
			if math.abs(center.x-sheet.center.x) > sheet.extent.x+reach ||
			   math.abs(center.y-sheet.center.y) > sheet.extent.y+reach { continue }
			sh := sheet.item
			if sh.ephemeral && !it.ephemeral { continue }
			contained, overlaps := part_sheet_relation(vs, it, sheet^, pos, rot, half)
			if contained {
				host_id,rank,overhang = sh.id,0,false
				break
			}
			if overlaps {
				overhang = true
				if it.host_sheet_id == sh.id || (it.host_sheet_id == FLAT_ITEM_NONE && it.sheet_rank == sh.sheet_rank + 1) {
					host_id,rank = sh.id,sh.sheet_rank+1
				}
			}
		}
		if it.host_sheet_id != host_id {
			changed = true
			if preview { vs.revision += 1 }
		}
		if it.host_sheet_id != host_id || it.sheet_rank != rank || it.overhang_warn != overhang {
			it = vector_edit_item(vs,idx)
			it.host_sheet_id,it.sheet_rank,it.overhang_warn = host_id,rank,overhang
		}
	}
	return changed
}

// Alignment preserves group membership and sheet ranks. Only host changes affect numbering.
vector_commit_alignment :: proc(vs: ^Vector_Space_State) {
	vs.revision += 1
	if vector_update_hosts(vs, false) { vector_update_part_ids(vs) }
}

vector_update_part_ids :: proc(vs: ^Vector_Space_State) {
	// 3. Part sheet_group_id + stable creation-order numbering per group
	part_count := 0
	for &it in vs.items {
		if it.kind == .Part && it.diff_kind != .Removed { part_count += 1 }
	}
	if part_count > 0 {
		Group_Entry :: struct {
			min_item_id:   u32,
			group_str:     string,
			first:         int,
		}
		cap_hint := min(part_count, 256)
		groups := make([dynamic]Group_Entry, 0, cap_hint, context.temp_allocator)
		by_id := make(map[u32]int, cap_hint, context.temp_allocator)
		next := make([]int, len(vs.items), context.temp_allocator)
		for &it, i in vs.items {
			if it.kind != .Part || it.diff_kind == .Removed { continue }
			gi, found := by_id[it.part_group_id]
			if !found {
				gi = len(groups)
				by_id[it.part_group_id] = gi
				append(&groups, Group_Entry{min_item_id = it.id, first = -1})
			}
			g := &groups[gi]
			g.min_item_id = min(g.min_item_id, it.id)
			next[i] = g.first
			g.first = i
		}

		for &g in groups {
			ranks: [MAX_SHEET_COUNT]bool
			any_sheet := false
			for i := g.first; i >= 0; i = next[i] {
				it := vector_view_item(vs,i)
				if it.host_sheet_id != FLAT_ITEM_NONE {
					if sidx := vector_space_find_by_id(vs, it.host_sheet_id); sidx >= 0 {
						r := vector_view_item(vs,sidx).sheet_rank
						if int(r) < MAX_SHEET_COUNT {
							ranks[r] = true
							any_sheet = true
						}
					}
				}
			}
			if !any_sheet {
				g.group_str = "?"
			} else {
				sb := strings.builder_make(context.temp_allocator)
				for r in 0 ..< MAX_SHEET_COUNT {
					if ranks[r] {
						buf: [2]u8
						strings.write_string(&sb, sheet_rank_to_str(u16(r), &buf))
					}
				}
				g.group_str = strings.to_string(sb)
			}
		}

		// Sort groups by (group_str, min_item_id) so identical sheet groups get stable 1, 2, 3...
		slice.sort_by(groups[:], proc(a, b: Group_Entry) -> bool {
			if a.group_str == b.group_str { return a.min_item_id < b.min_item_id }
			return a.group_str < b.group_str
		})

		prev_group := ""
		seq_num := 0
		for g in groups {
			if g.group_str != prev_group {
				prev_group = g.group_str
				seq_num = 1
			} else {
				seq_num += 1
			}
			full_id := fmt.tprintf("%s%d", g.group_str, seq_num)
			for i := g.first; i >= 0; i = next[i] {
				if flat_item_computed_id(&vs.items[i]) != full_id { flat_item_set_computed_id(vector_edit_item(vs,i),full_id) }
			}
		}
	}

	if vs.label_count == 0 { return }
	// 4. Labels mirror explicit parent_id computed_id and warm derived single-line stroke geometry in label_cache
	for &it,i in vs.items {
		if it.kind != .Label { continue }
		target_id := "?"
		if pidx := vector_space_find_by_id(vs, it.parent_id); pidx >= 0 {
			s := flat_item_computed_id(vector_view_item(vs,pidx))
			if len(s) > 0 { target_id = s }
		}
		if name := flat_item_name(vs,&it); name != "" { target_id = name }
		// Keep tree rows and Inspector headings single-line.
		title := target_id
		if end := strings.index_byte(title,'\n'); end >= 0 { title = title[:end] }
		if vs.preview_items != nil && target_id == flat_item_geom_text(&it) { continue }
		label := vector_edit_item(vs,i)
		flat_item_set_computed_id(label, title)
		th := max(f64(1.0), it.text_height_mm)
		flat_item_set_geom_text(label, target_id)
		label.geom_height_mm = th
		_ = vector_space_ensure_label_proj(vs, target_id, th, it.text_style,it.token_str_id)
	}
}

vector_space_add_sheet :: proc(
	vs: ^Vector_Space_State,
	size_mm: Vec2_f64 = {DEFAULT_SHEET_MM, DEFAULT_SHEET_MM},
	pos_mm: Vec2_f64 = {0, 0},
	has_pos: bool = false,
	with_label: bool = true,
) -> (sheet_id: u32, ok: bool) {
	rank, has_rank := vector_space_next_free_sheet_rank(vs)
	if !has_rank {
		return FLAT_ITEM_NONE, false
	}
	place := pos_mm
	if !has_pos {
		if b, has_b := vector_space_bbox_mm(vs); has_b {
			place = Vec2_f64{b.max.x + 24.0, b.min.y}
		} else {
			place = Vec2_f64{0, 0}
		}
	}
	vs.next_item_id += 1
	sid := vs.next_item_id
	sh := Flat_Item{
		id            = sid,
		parent_id     = FLAT_ITEM_NONE,
		kind          = .Sheet,
		pos_mm        = place,
		size_mm       = {max(f64(10.0), size_mm.x), max(f64(10.0), size_mm.y)},
		sheet_rank    = rank,
		host_sheet_id = FLAT_ITEM_NONE,
		arrival_t     = 1.0,
	}
	append(&vs.items, sh)

	if with_label {
		vs.next_item_id += 1
		lid := vs.next_item_id
		lbl := Flat_Item{
			id             = lid,
			parent_id      = sid,
			kind           = .Label,
			label_anchor   = .Bottom_Right,
			text_height_mm = 12.0,
			host_sheet_id  = FLAT_ITEM_NONE,
			arrival_t      = 1.0,
		}
		append(&vs.items, lbl)
	}

	vector_space_recompute_ids(vs)
	return sid, true
}

vector_space_add_label :: proc(
	vs: ^Vector_Space_State,
	parent_id: u32,
	text_height_mm: f64 = 8.0,
	anchor: Label_Anchor = .Free,
	local_pos_mm: Vec2_f64 = {0, 0},
	ephemeral: bool = false,
) -> (label_id: u32, ok: bool) {
	pidx := vector_space_find_by_id(vs, parent_id)
	if pidx < 0 {
		return FLAT_ITEM_NONE, false
	}
	vs.next_item_id += 1
	lid := vs.next_item_id
	lbl := Flat_Item{
		id             = lid,
		parent_id      = parent_id,
		kind           = .Label,
		pos_mm         = local_pos_mm,
		label_anchor   = anchor,
		text_height_mm = max(f64(1.0), text_height_mm),
		ephemeral      = ephemeral,
		host_sheet_id  = FLAT_ITEM_NONE,
		arrival_t      = 1.0,
	}
	append(&vs.items, lbl)
	vector_space_recompute_ids(vs)
	return lid, true
}

vector_space_seed_initial_sheet :: proc(vs: ^Vector_Space_State) {
	_, _ = vector_space_add_sheet(vs, {DEFAULT_SHEET_MM, DEFAULT_SHEET_MM}, {0, 0}, true, true)
	// Clear initial arrival flash so Frame 1 starts calm
	for &it in vs.items {
		it.arrival_t = 0.0
	}
}

vector_space_init :: proc(vs: ^Vector_Space_State, allocator := context.allocator) {
	vs^ = Vector_Space_State{
		allocator     = allocator,
		items         = make([dynamic]Flat_Item, 0, 32, allocator),
		item_tx       = make([dynamic]Item_Tx, allocator),
		art_nodes     = make([dynamic]Art_Node, allocator),
		curves        = make([dynamic]Art_Curve, 0, 32, allocator),
		label_cache   = make([dynamic]Label_Cache_Entry, 0, 16, allocator),
		selected_item = FLAT_ITEM_NONE,
		hovered_item  = FLAT_ITEM_NONE,
		zoom          = 1.15,
	}
	str_pool_init(&vs.str_pool, allocator)
	proj_pool_init(&vs.proj_pool, allocator)
	vector_space_seed_initial_sheet(vs)
}

vector_space_destroy :: proc(vs: ^Vector_Space_State) {
	// Flat items and Art_Curves own no allocations. Their projections and strings live in the pools.
	delete(vs.items)
	delete(vs.curves)
	delete(vs.art_nodes)
	delete(vs.item_tx)
	delete(vs.curve_tx)
	delete(vs.node_tx)
	contour_table_destroy(&vs.contours)
	delete(vs.undo_slots)
	delete(vs.pieces)
	ac_destroy(&vs.artifacts)
	for &e in vs.label_cache {
		proj_face_destroy(&e.proj, vs.allocator)
	}
	delete(vs.label_cache)
	delete(vs.item_slots)
	delete(vs.curve_slots)
	delete(vs.warp_groups)
	proj_pool_destroy(&vs.proj_pool)
	str_pool_destroy(&vs.str_pool)
	vs^ = Vector_Space_State{}
}

vector_space_clear :: proc(vs: ^Vector_Space_State, keep_history_pools := false) {
	vs.effect_id = 0
	vs.warp = {}
	vs.warp_group_count,vs.warp_suspended_count = 0,0
	clear(&vs.warp_groups)
	vs.revision += 1
	for &it in vs.items {
		flat_item_destroy(&it, vs.allocator)
	}
	clear(&vs.items)
	clear(&vs.curves)
	clear(&vs.item_tx)
	clear(&vs.art_nodes)
	clear(&vs.curve_tx)
	clear(&vs.node_tx)
	contour_table_clear(&vs.contours)
	for &e in vs.label_cache {
		proj_face_destroy(&e.proj, vs.allocator)
	}
	clear(&vs.label_cache)
	vs.label_heads = {}
	ac_clear(&vs.artifacts)
	if !keep_history_pools {
		proj_pool_clear(&vs.proj_pool)
		str_pool_clear(&vs.str_pool)
	}
	vs.next_item_id = 0
	vs.next_part_group_id = 0
	vs.selected_item = FLAT_ITEM_NONE
	vs.hovered_item = FLAT_ITEM_NONE
	vs.pan_mm = {0, 0}
	vs.zoom = 1.15
	vector_space_seed_initial_sheet(vs)
}

vector_space_upsert_flat :: proc(
	vs: ^Vector_Space_State,
	body_id: u32,
	face_id: u32,
	part_name: string,
	proj: Proj_Face_2D,
	keep_prev_for_diff: bool = false,
	comp_idx: u32 = max(u32),
	component_token: string = "",
	qty: u32 = 1,
	flipped_side: bool = false,
	batch_cursor: ^Vec2_f64 = nil,
	snap: ^Render_Snapshot = nil,
) -> u32 {
	new_proj_id := proj_pool_intern(&vs.proj_pool, proj,snap)
	tok_id := str_pool_intern(&vs.str_pool, component_token)
	name_id := str_pool_intern(&vs.str_pool, part_name)
	// Update ALL existing Part instances sharing component_token (or source_body_id when tokenless)
	first_id := FLAT_ITEM_NONE
	new_w := proj.bbox.max.x - proj.bbox.min.x
	new_h := proj.bbox.max.y - proj.bbox.min.y
	for &it in vs.items {
		if it.kind != .Part || it.detached { continue }
		match := (len(component_token) > 0) ? (flat_item_token(vs, &it) == component_token) : (it.source_body_id == body_id)
		if !match { continue }
		old_sz := flat_item_local_size_mm(vs, &it)
		old_w := old_sz.x
		old_h := old_sz.y
		it.pending_proj_id = PROJ_ID_NONE
		if keep_prev_for_diff {
			it.prev_proj_id = it.proj_id
			it.diff_kind = .Modified
		} else {
			it.prev_proj_id = PROJ_ID_NONE
			it.diff_kind = .Unchanged
		}
		it.proj_id = new_proj_id
		it.source_body_id = body_id
		it.source_face_id = face_id
		it.source_comp_idx = comp_idx
		it.qty = max(qty, u32(1))
		it.flipped_side = flipped_side
		it.name_str_id = name_id
		if tok_id != STR_ID_NONE {
			it.token_str_id = tok_id
		}
		it.stale = false
		it.delta_w_mm = new_w - old_w
		it.delta_h_mm = new_h - old_h
		it.arrival_t = 1.0
		if first_id == FLAT_ITEM_NONE { first_id = it.id }
	}
	if first_id != FLAT_ITEM_NONE {
		if batch_cursor == nil { vector_space_recompute_ids(vs) }
		return first_id
	}

	placement := Vec2_f64{}
	if batch_cursor != nil {
		placement = batch_cursor^
		batch_cursor.x += new_w + 18.0
	} else if bounds, ok := vector_space_bbox_mm(vs); ok {
		placement = {bounds.max.x + 18.0, bounds.min.y}
	}
	vs.next_item_id += 1
	vs.next_part_group_id += 1
	it := Flat_Item{
		id              = vs.next_item_id,
		parent_id       = FLAT_ITEM_NONE,
		kind            = .Part,
		pos_mm          = placement,
		source_body_id  = body_id,
		source_face_id  = face_id,
		source_comp_idx = comp_idx,
		qty             = max(qty, u32(1)),
		flipped_side    = flipped_side,
		part_group_id   = vs.next_part_group_id,
		token_str_id    = tok_id,
		name_str_id     = name_id,
		proj_id         = new_proj_id,
		diff_kind       = .Added,
		stale           = false,
		host_sheet_id   = FLAT_ITEM_NONE,
		arrival_t       = 1.0,
	}
	append(&vs.items, it)
	if batch_cursor == nil { vector_space_recompute_ids(vs) }
	return it.id
}

vector_space_prune_empty_groups :: proc(vs: ^Vector_Space_State) {
	for {
		removed_any := false
		for i := len(vs.items) - 1; i >= 0; i -= 1 {
			if vs.items[i].kind != .Group { continue }
			gid := vs.items[i].id
			has_child := false
			for &ch in vs.items {
				if ch.parent_id == gid {
					has_child = true
					break
				}
			}
			if !has_child {
				for &c in vs.curves {
					if c.parent_id == gid {
						has_child = true
						break
					}
				}
			}
			if !has_child {
				flat_item_destroy(&vs.items[i], vs.allocator)
				ordered_remove(&vs.items, i)
				if vs.selected_item == gid { vs.selected_item = FLAT_ITEM_NONE }
				if vs.hovered_item == gid { vs.hovered_item = FLAT_ITEM_NONE }
				removed_any = true
			}
		}
		if !removed_any { break }
	}
}

// Removes item_id and cascades to all descendants (parent_id chain)
vector_space_remove_item :: proc(vs: ^Vector_Space_State, item_id: u32) -> bool {
	if cidx := vector_space_find_curve_by_id(vs, item_id); cidx >= 0 {
		ordered_remove(&vs.curves, cidx)
		if vs.selected_item == item_id { vs.selected_item = FLAT_ITEM_NONE }
		if vs.hovered_item == item_id { vs.hovered_item = FLAT_ITEM_NONE }
		vector_space_prune_empty_groups(vs)
		vector_space_recompute_ids(vs)
		return true
	}
	if vector_space_find_by_id(vs, item_id) < 0 { return false }

	to_remove := make([]bool, len(vs.items), context.temp_allocator)
	for it, i in vs.items {
		if it.id == item_id || flat_item_is_descendant_of(vs, it.id, item_id) {
			to_remove[i] = true
		}
	}
	for i := len(vs.curves) - 1; i >= 0; i -= 1 {
		pid := vs.curves[i].parent_id
		if pid == item_id || (pid != FLAT_ITEM_NONE && flat_item_is_descendant_of(vs, pid, item_id)) {
			rid := vs.curves[i].id
			ordered_remove(&vs.curves, i)
			if vs.selected_item == rid { vs.selected_item = FLAT_ITEM_NONE }
			if vs.hovered_item == rid { vs.hovered_item = FLAT_ITEM_NONE }
		}
	}
	for i := len(vs.items) - 1; i >= 0; i -= 1 {
		if !to_remove[i] { continue }
		rid := vs.items[i].id
		flat_item_destroy(&vs.items[i], vs.allocator)
		ordered_remove(&vs.items, i)
		if vs.selected_item == rid { vs.selected_item = FLAT_ITEM_NONE }
		if vs.hovered_item == rid { vs.hovered_item = FLAT_ITEM_NONE }
	}
	vector_space_prune_empty_groups(vs)
	vector_space_recompute_ids(vs)
	return true
}

vector_space_delete_selected :: proc(vs: ^Vector_Space_State) -> int {
	remove, remove_curves, any_sel := vector_space_collect_include_masks(vs)
	if !any_sel { return 0 }

	// Mark surviving group chains before moving any slots. A group survives
	// only if it still contains a non-group descendant (item or curve).
	live := make([]bool, len(vs.items), context.temp_allocator)
	mark_ancestors :: proc(vs: ^Vector_Space_State, live: []bool, start_parent: u32) {
		parent := start_parent
		for parent != FLAT_ITEM_NONE {
			pi := vector_space_find_by_id(vs, parent)
			if pi < 0 || live[pi] || vs.items[pi].kind != .Group { break }
			live[pi] = true
			parent = vs.items[pi].parent_id
		}
	}
	for &it, i in vs.items {
		if remove[i] || it.kind == .Group { continue }
		mark_ancestors(vs, live, it.parent_id)
	}
	for &c, i in vs.curves {
		if remove_curves[i] { continue }
		mark_ancestors(vs, live, c.parent_id)
	}

	kept, deleted := 0, 0
	for &it, i in vs.items {
		if remove[i] || (it.kind == .Group && !live[i]) {
			if remove[i] { deleted += 1 }
			if vs.selected_item == it.id { vs.selected_item = FLAT_ITEM_NONE }
			if vs.hovered_item == it.id { vs.hovered_item = FLAT_ITEM_NONE }
			flat_item_destroy(&it, vs.allocator)
			continue
		}
		if kept != i { vs.items[kept] = it }
		kept += 1
	}
	resize(&vs.items, kept)

	kept_c := 0
	for &c, i in vs.curves {
		if remove_curves[i] {
			deleted += 1
			if vs.selected_item == c.id { vs.selected_item = FLAT_ITEM_NONE }
			if vs.hovered_item == c.id { vs.hovered_item = FLAT_ITEM_NONE }
			continue
		}
		if kept_c != i { vs.curves[kept_c] = c }
		kept_c += 1
	}
	resize(&vs.curves, kept_c)
	vector_space_recompute_ids(vs)
	return deleted
}

vector_space_collect_include_masks :: proc(vs: ^Vector_Space_State, allocator := context.temp_allocator) -> (include: []bool, include_curves: []bool, any_sel: bool) {
	n := len(vs.items)
	nc := len(vs.curves)
	include = make([]bool, n, allocator)
	include_curves = make([]bool, nc, allocator)
	for it, i in vs.items {
		if it.selected {
			include[i] = true
			any_sel = true
		}
	}
	for &c, i in vs.curves {
		if art_selected(&c) {
			include_curves[i] = true
			any_sel = true
		}
	}
	if !any_sel { return include, include_curves, false }
	// Duplicate the modifier with its selected output curves.
	if vs.warp_group_count > 0 {
		for &c, i in vs.curves {
			if !include_curves[i] || c.parent_id == FLAT_ITEM_NONE { continue }
			if parent := warp_parent_curve(vs, &c); parent >= 0 { include[parent] = true }
		}
	}

	// Include attached parent_id children (e.g. Sheet's Label, Part's Label, Group's Curves), but NOT unselected Parts on a Sheet
	for it, i in vs.items {
		if include[i] { continue }
		parent := it.parent_id
		for depth := 0; parent != FLAT_ITEM_NONE && depth < 16; depth += 1 {
			pi := vector_space_find_by_id(vs, parent)
			if pi < 0 { break }
			if include[pi] { include[i] = true; break }
			parent = vs.items[pi].parent_id
		}
	}
	for &c, i in vs.curves {
		if include_curves[i] { continue }
		parent := c.parent_id
		for depth := 0; parent != FLAT_ITEM_NONE && depth < 16; depth += 1 {
			pi := vector_space_find_by_id(vs, parent)
			if pi < 0 { break }
			if include[pi] { include_curves[i] = true; break }
			parent = vs.items[pi].parent_id
		}
	}
	return include, include_curves, true
}

vector_space_collect_include_mask :: proc(vs: ^Vector_Space_State, allocator := context.temp_allocator) -> (include: []bool, any_sel: bool) {
	inc, _, sel := vector_space_collect_include_masks(vs, allocator)
	return inc, sel
}

vector_space_collect_free_sheet_ranks :: proc(vs: ^Vector_Space_State, needed: int, allocator := context.temp_allocator) -> (free_ranks: []u16, ok: bool) {
	if needed <= 0 { return nil, true }
	used_ranks: [MAX_SHEET_COUNT]bool
	for it in vs.items {
		if it.kind == .Sheet && int(it.sheet_rank) < MAX_SHEET_COUNT {
			used_ranks[it.sheet_rank] = true
		}
	}
	ranks := make([dynamic]u16, 0, needed, allocator)
	for r in 0 ..< MAX_SHEET_COUNT {
		if len(ranks) >= needed { break }
		if !used_ranks[r] { append(&ranks, u16(r)) }
	}
	if len(ranks) < needed {
		return nil, false
	}
	return ranks[:], true
}

flat_item_clone_for_vs :: proc(vs: ^Vector_Space_State, src: ^Flat_Item, new_id: u32, selected_flag: bool, ephemeral_flag: bool) -> Flat_Item {
	clone := src^
	clone.id = new_id
	clone.selected = selected_flag
	clone.hovered = false
	clone.ephemeral = ephemeral_flag
	clone.prev_selected = false
	clone.in_transform = false
	clone.arrival_t = 1.0
	if clone.kind == .Label {
		// Clear cached geom_text so recompute_ids rebuilds stroke geometry for the new parent ID
		clone.geom_text_len = 0
	}
	return clone
}

flat_item_bake_bottom_right_anchor :: proc(vs: ^Vector_Space_State, it: ^Flat_Item) {
	if it.kind == .Label && it.label_anchor == .Bottom_Right && it.parent_id != FLAT_ITEM_NONE {
		if pidx := vector_space_find_by_id(vs, it.parent_id); pidx >= 0 {
			par := &vs.items[pidx]
			p_size := flat_item_local_size_mm(vs, par)
			c_size := flat_item_local_size_mm(vs, it)
			margin := min(f64(8.0), min(p_size.x, p_size.y) * 0.15)
			it.pos_mm = Vec2_f64{
				p_size.x * 0.5 - margin - c_size.x * 0.5,
				p_size.y * 0.5 - margin - c_size.y * 0.5,
			}
			it.label_anchor = .Free
		}
	}
}

vector_space_duplicate_selected :: proc(vs: ^Vector_Space_State, mark_ephemeral: bool = false) -> (new_count: int, ok: bool) {
	n_orig := len(vs.items)
	nc_orig := len(vs.curves)
	if n_orig == 0 && nc_orig == 0 { return 0, false }

	include, include_curves, any_sel := vector_space_collect_include_masks(vs, context.temp_allocator)
	if !any_sel { return 0, false }
	// A bound path already appears on the new placement.
	for &c, i in vs.curves {
		if !include_curves[i] || c.group == 0 { continue }
		for &part, j in vs.items {
			if include[j] && draw_match(&part, c.group) { include_curves[i] = false; break }
		}
	}
	// Hosted parts use spatial ownership. Labels use explicit parents.
	for it, i in vs.items {
		if it.kind != .Part || it.host_sheet_id == FLAT_ITEM_NONE { continue }
		if si := vector_space_find_by_id(vs, it.host_sheet_id); si >= 0 && include[si] {
			include[i] = true
		}
	}
	for it, i in vs.items {
		if it.kind != .Label || include[i] { continue }
		if pi := vector_space_find_by_id(vs, it.parent_id); pi >= 0 { include[i] = include[pi] }
	}

	// Pre-check available sheet ranks before mutating anything
	clone_count := 0
	sheet_clone_cnt := 0
	for it, i in vs.items {
		if include[i] { clone_count += 1 }
		if include[i] && it.kind == .Sheet { sheet_clone_cnt += 1 }
	}
	curve_clone_count := 0
	for yes in include_curves { if yes { curve_clone_count += 1 } }
	free_ranks, has_ranks := vector_space_collect_free_sheet_ranks(vs, sheet_clone_cnt, context.temp_allocator)
	if !has_ranks {
		return 0, false
	}

	// Save prior selection on original items/curves and clear selection so only clones become selected
	clone_index := make(map[u32]int, clone_count, context.temp_allocator)

	for &it in vs.items {
		it.prev_selected = it.selected
		it.selected = false
		it.ephemeral = false
	}
	for &c in vs.curves {
		art_set_prev_selected(&c, art_selected(&c))
		art_set_selected(&c, false)
		art_set_ephemeral(&c, false)
	}

	// When duplicating Sheets non-interactively (e.g. Inspector Duplicate / headless), place beside existing items
	next_sheet_x := f64(0)
	if !mark_ephemeral && sheet_clone_cnt > 0 {
		if b, has_b := vector_space_bbox_mm(vs); has_b {
			next_sheet_x = b.max.x + 24.0
		}
	}

	sheet_ri := 0
	clones := make([dynamic]Flat_Item, 0, clone_count, context.temp_allocator)
	for i in 0 ..< n_orig {
		if !include[i] { continue }
		src := &vs.items[i]
		vs.next_item_id += 1
		nid := vs.next_item_id
		clone_index[src.id] = len(clones)

		clone := flat_item_clone_for_vs(vs, src, nid, src.prev_selected, mark_ephemeral)
		if clone.kind == .Sheet {
			clone.sheet_rank = free_ranks[sheet_ri]
			sheet_ri += 1
			if !mark_ephemeral {
				clone.pos_mm.x = next_sheet_x
				next_sheet_x += clone.size_mm.x + 24.0
			}
		}
		append(&clones, clone)
	}

	// Hosted parts store world coordinates, attached labels store local coordinates.
	for &c in clones {
		if c.kind == .Part && c.host_sheet_id != FLAT_ITEM_NONE {
			if k, found := clone_index[c.host_sheet_id]; found {
				c.pos_mm += clones[k].pos_mm - vs.items[vector_space_find_by_id(vs, c.host_sheet_id)].pos_mm
				c.host_sheet_id = clones[k].id
			}
		}
		if k, found := clone_index[c.parent_id]; found { c.parent_id = clones[k].id }
	}

	curve_clones := make([dynamic]Art_Curve, 0, curve_clone_count, context.temp_allocator)
	for i in 0 ..< nc_orig {
		if !include_curves[i] { continue }
		src := &vs.curves[i]
		vs.next_item_id += 1
		clone := src^
		clone.id = vs.next_item_id
		clone.flags = 0
		if art_prev_selected(src) { art_set_selected(&clone, true) }
		if mark_ephemeral { art_set_ephemeral(&clone, true) }
		if k, found := clone_index[src.parent_id]; found { clone.parent_id = clones[k].id }
		append(&curve_clones, clone)
	}
	path_retag_curves(curve_clones[:])
	art_detach_copy(vs,curve_clones[:])

	vs.selected_item = FLAT_ITEM_NONE
	for c in clones {
		append(&vs.items, c)
		if c.selected {
			vs.selected_item = c.id
		}
	}
	for c in curve_clones {
		append(&vs.curves, c)
		if (c.flags & ART_SELECTED) != 0 {
			vs.selected_item = c.id
		}
	}
	vector_space_recompute_ids(vs)
	return len(clones) + len(curve_clones), true
}

Align_Mode :: enum u8 {
	None,
	Left,
	Right,
	Top,
	Bottom,
	Center_H, // Align vertical centers onto a horizontal centerline (adjusts Y: cy = ref_cy)
	Center_V, // Align horizontal centers onto a vertical centerline (adjusts X: cx = ref_cx)
}

PATTERN_MAX_AXIS_COUNT  :: 64
PATTERN_MAX_TOTAL_CELLS :: 256

vector_space_collect_align_top_indices :: proc(vs: ^Vector_Space_State, allocator := context.temp_allocator) -> []int {
	indices := make([dynamic]int, 0, len(vs.items), allocator)
	for &it, i in vs.items {
		if !it.selected { continue }
		skip := false
		parent := it.parent_id
		for _ in 0 ..< 8 {
			if parent == FLAT_ITEM_NONE { break }
			pidx := vector_space_find_by_id(vs, parent)
			if pidx < 0 { break }
			if vs.items[pidx].selected {
				skip = true
				break
			}
			parent = vs.items[pidx].parent_id
		}
		if !skip && it.kind == .Part && it.host_sheet_id != FLAT_ITEM_NONE {
			if sidx := vector_space_find_by_id(vs, it.host_sheet_id); sidx >= 0 && vs.items[sidx].selected {
				skip = true
			}
		}
		if !skip {
			append(&indices, i)
		}
	}
	return indices[:]
}

vector_space_collect_align_top_curves :: proc(vs: ^Vector_Space_State, allocator := context.temp_allocator) -> []int {
	indices := make([dynamic]int, 0, len(vs.curves), allocator)
	for &c, i in vs.curves {
		if !art_selected(&c) { continue }
		skip := false
		parent := c.parent_id
		for _ in 0 ..< 8 {
			if parent == FLAT_ITEM_NONE { break }
			pidx := vector_space_find_by_id(vs, parent)
			if pidx < 0 { break }
			if vs.items[pidx].selected {
				skip = true
				break
			}
			parent = vs.items[pidx].parent_id
		}
		if !skip {
			append(&indices, i)
		}
	}
	return indices[:]
}

vector_space_align_target_info :: proc(vs: ^Vector_Space_State, indices: []int = nil, curve_indices: []int = nil) -> (top_count: int, ref_bbox: BBox2_f64, ok: bool) {
	top := indices
	if top == nil { top = vector_space_collect_align_top_indices(vs) }
	ctop := curve_indices
	if ctop == nil { ctop = vector_space_collect_align_top_curves(vs) }
	top_count = len(top) + len(ctop)
	if top_count >= 2 {
		init := false
		for idx in top {
			if fb, has := flat_item_world_bbox_mm(vs, &vs.items[idx]); has {
				bbox2_expand_point(&ref_bbox, fb.min, &init)
				bbox2_expand_point(&ref_bbox, fb.max, &init)
			}
		}
		for cidx in ctop {
			if fb, has := art_curve_world_bounds(vs, &vs.curves[cidx]); has {
				bbox2_expand_point(&ref_bbox, fb.min, &init)
				bbox2_expand_point(&ref_bbox, fb.max, &init)
			}
		}
		return top_count, ref_bbox, init
	}
	if len(top) == 1 && len(ctop) == 0 {
		it := &vs.items[top[0]]
		if it.kind == .Part && it.host_sheet_id != FLAT_ITEM_NONE {
			if sidx := vector_space_find_by_id(vs, it.host_sheet_id); sidx >= 0 {
				if sb, has := flat_item_world_bbox_mm(vs, &vs.items[sidx]); has {
					return 1, sb, true
				}
			}
		}
		if it.parent_id != FLAT_ITEM_NONE {
			if pidx := flat_item_geometric_parent_idx(vs, it); pidx >= 0 {
				if pb, has := flat_item_world_bbox_mm(vs, &vs.items[pidx]); has {
					return 1, pb, true
				}
			}
		}
	}
	return top_count, {}, false
}

align_delta :: proc(mode: Align_Mode, ref_bbox, ib: BBox2_f64) -> Vec2_f64 {
	ref_cx := (ref_bbox.min.x + ref_bbox.max.x) * 0.5
	ref_cy := (ref_bbox.min.y + ref_bbox.max.y) * 0.5

	delta := Vec2_f64{0, 0}
	switch mode {
	case .None:
	case .Left:     delta.x = ref_bbox.min.x - ib.min.x
	case .Right:    delta.x = ref_bbox.max.x - ib.max.x
	case .Top:      delta.y = ref_bbox.min.y - ib.min.y
	case .Bottom:   delta.y = ref_bbox.max.y - ib.max.y
	case .Center_H: delta.y = ref_cy - (ib.min.y + ib.max.y) * 0.5
	case .Center_V: delta.x = ref_cx - (ib.min.x + ib.max.x) * 0.5
	}
	return delta
}

Align_Parts_Job :: struct {
	vs: ^Vector_Space_State,
	top: []int,
	mode: Align_Mode,
	ref_bbox: BBox2_f64,
	moved: [MAX_LANES]int,
	bounds: [MAX_LANES]BBox2_f64,
	use_preview_ref: bool,
}

align_parts_job :: proc(data: rawptr) {
	job := cast(^Align_Parts_Job)data
	lo, hi := lane_range(len(job.top))
	if !job.use_preview_ref {
		// Each lane owns at least one part and warms only its own bounds.
		local: BBox2_f64
		init := false
		for idx in job.top[lo:hi] {
			b, _ := flat_item_world_bbox_mm(job.vs, &job.vs.items[idx])
			bbox2_expand_point(&local, b.min, &init)
			bbox2_expand_point(&local, b.max, &init)
		}
		job.bounds[lane_idx()] = local
		lane_sync()
		if lane_idx() == 0 {
			init = false
			for b in job.bounds[:lane_count()] {
				bbox2_expand_point(&job.ref_bbox, b.min, &init)
				bbox2_expand_point(&job.ref_bbox, b.max, &init)
			}
		}
		lane_sync()
	}
	if job.mode == .None { return }
	count := 0
	for idx in job.top[lo:hi] {
		it := &job.vs.items[idx]
		ib, _ := flat_item_world_bbox_mm(job.vs, it)
		delta := align_delta(job.mode, job.ref_bbox, ib)
		if math.abs(delta.x) <= 1e-9 && math.abs(delta.y) <= 1e-9 { continue }
		it.pos_mm += delta
		count += 1
	}
	job.moved[lane_idx()] = count
}

vector_space_align_selected :: proc(vs: ^Vector_Space_State, mode: Align_Mode, pool: ^Worker_Pool, preview_ref: ^BBox2_f64 = nil) -> (moved_count: int, ref_bbox: BBox2_f64, ok: bool) {
	top := vector_space_collect_align_top_indices(vs, context.temp_allocator)
	ctop := vector_space_collect_align_top_curves(vs, context.temp_allocator)
	if len(top) >= 1024 && len(ctop) == 0 {
		independent := true
		for idx in top {
			it := &vs.items[idx]
			if it.kind != .Part || it.parent_id != FLAT_ITEM_NONE {
				independent = false
				break
			}
		}
		if independent {
			job := Align_Parts_Job{vs = vs, top = top, mode = mode}
			if preview_ref != nil {
				job.use_preview_ref = true
				job.ref_bbox = preview_ref^
			}
			if !worker_pool_dispatch_and_wait(pool, {kind = .Custom, proc_fn = align_parts_job, user_data = &job}) {
				lane_run_inline(align_parts_job, &job)
			}
			for n in job.moved { moved_count += n }
			if preview_ref == nil && moved_count > 0 { vector_commit_alignment(vs) }
			return moved_count, job.ref_bbox, true
		}
	}

	if preview_ref != nil {
		ref_bbox, ok = preview_ref^, true
	} else {
		_, ref_bbox, ok = vector_space_align_target_info(vs, top, ctop)
	}
	if !ok { return 0, {}, false }
	if mode == .None { return 0, ref_bbox, true }

	apply_world_delta :: proc(vs: ^Vector_Space_State, it: ^Flat_Item, delta: Vec2_f64) {
		flat_item_bake_bottom_right_anchor(vs, it)
		if pidx := flat_item_geometric_parent_idx(vs, it); pidx >= 0 {
			_, p_rot := flat_item_world_pose(vs, &vs.items[pidx])
			it.pos_mm += rotate_vec2_cw_deg(delta, -p_rot)
		} else {
			it.pos_mm += delta
		}
	}

	art_only := len(top) == 0 && len(ctop) > 0
	for idx in top {
		ib, has_ib := flat_item_world_bbox_mm(vs, &vs.items[idx])
		if !has_ib { continue }
		delta := align_delta(mode, ref_bbox, ib)
		if math.abs(delta.x) <= 1e-9 && math.abs(delta.y) <= 1e-9 { continue }

		it := &vs.items[idx]
		if it.kind == .Group {
			gid := it.id
			for &ch in vs.items {
				if ch.kind == .Group { continue }
				if flat_item_is_descendant_of(vs, ch.id, gid) {
					gp := flat_item_geometric_parent_idx(vs, &ch)
					if gp >= 0 && flat_item_is_descendant_of(vs, vs.items[gp].id, gid) { continue }
					apply_world_delta(vs, &ch, delta)
					if ch.kind == .Sheet {
						sheet_id := ch.id
						for &pt in vs.items {
							if pt.kind == .Part && pt.host_sheet_id == sheet_id {
								apply_world_delta(vs, &pt, delta)
							}
						}
					}
				}
			}
			for &c in vs.curves {
				if c.parent_id == gid || (c.parent_id != FLAT_ITEM_NONE && flat_item_is_descendant_of(vs, c.parent_id, gid)) {
					art_curve_translate(vs,&c, delta)
				}
			}
		} else {
			apply_world_delta(vs, it, delta)
			if it.kind == .Sheet {
				sheet_id := it.id
				for &pt in vs.items {
					if pt.kind == .Part && pt.host_sheet_id == sheet_id {
						apply_world_delta(vs, &pt, delta)
					}
				}
			}
		}
		moved_count += 1
	}

	if len(ctop) > 0 {
		frames := path_frames(vs)
		base := len(vs.items)
		for cidx in ctop {
			ib, has_ib := art_curve_world_bounds(vs, &vs.curves[cidx])
			if len(frames) > cidx && frames[cidx].valid { ib = frames[cidx].box }
			if !has_ib { continue }
			delta := align_delta(mode, ref_bbox, ib)
			if math.abs(delta.x) <= 1e-9 && math.abs(delta.y) <= 1e-9 { continue }
			art_curve_translate(vs,&vs.curves[cidx], delta)
			if art_only { vector_include_slot(&vs.pose_range, base + cidx) }
			moved_count += 1
		}
	}

	if preview_ref == nil {
		if art_only && vs.pose_range.y > vs.pose_range.x {
			vs.revision += 1
		} else {
			vs.pose_range = {}
			vector_commit_alignment(vs)
		}
	}
	return moved_count, ref_bbox, true
}

vector_pattern_bounds :: proc(vs: ^Vector_Space_State, include: []bool, include_curves: []bool = nil) -> (BBox2_f64, bool) {
	base_bbox: BBox2_f64
	init := false
	for &it, i in vs.items {
		if !include[i] { continue }
		if fb, has := flat_item_world_bbox_mm(vs, &it); has {
			bbox2_expand_point(&base_bbox, fb.min, &init)
			bbox2_expand_point(&base_bbox, fb.max, &init)
		}
	}
	for &c, i in vs.curves {
		if i >= len(include_curves) || !include_curves[i] { continue }
		if fb, has := art_curve_world_bounds(vs, &c); has {
			bbox2_expand_point(&base_bbox, fb.min, &init)
			bbox2_expand_point(&base_bbox, fb.max, &init)
		}
	}
	return base_bbox, init
}

vector_space_pattern_selected :: proc(
	vs: ^Vector_Space_State,
	count_1: int,
	step_1_mm: Vec2_f64,
	count_2: int,
	step_2_mm: Vec2_f64,
	alternate_flip := false,
) -> (created_count: int, ok: bool) {
	n_orig := len(vs.items)
	nc_orig := len(vs.curves)
	if n_orig == 0 && nc_orig == 0 { return 0, false }
	if count_1 < 1 || count_2 < 1 || count_1 > PATTERN_MAX_AXIS_COUNT || count_2 > PATTERN_MAX_AXIS_COUNT {
		return 0, false
	}
	total_cells := count_1 * count_2
	if total_cells < 2 || total_cells > PATTERN_MAX_TOTAL_CELLS {
		return 0, false
	}
	if math.is_nan(step_1_mm.x) || math.is_nan(step_1_mm.y) || math.is_nan(step_2_mm.x) || math.is_nan(step_2_mm.y) {
		return 0, false
	}

	include, include_curves, any_sel := vector_space_collect_include_masks(vs, context.temp_allocator)
	if !any_sel { return 0, false }

	// Pre-check available sheet ranks before mutating anything
	sheet_clone_cnt := 0
	for it, i in vs.items {
		if include[i] && it.kind == .Sheet { sheet_clone_cnt += 1 }
	}
	free_ranks, has_ranks := vector_space_collect_free_sheet_ranks(vs, sheet_clone_cnt * (total_cells - 1), context.temp_allocator)
	if !has_ranks {
		return 0, false
	}

	pivot: Vec2_f64
	if alternate_flip {
		b, valid := vector_pattern_bounds(vs, include, include_curves)
		if !valid { return 0, false }
		pivot = (b.min + b.max)*0.5
	}

	// Each cell has identical clone order. Resolve parent slots once, including
	// parents that appear after a child in the source array.
	offsets := make([]int, n_orig, context.temp_allocator)
	per_cell := 0
	for yes, i in include {
		if yes { per_cell += 1; offsets[i] = per_cell }
	}
	curves_per_cell := 0
	for yes in include_curves { if yes { curves_per_cell += 1 } }
	parents := make([]int, n_orig, context.temp_allocator)
	for &it, i in vs.items {
		if !include[i] { continue }
		if p := vector_space_find_by_id(vs, it.parent_id); p >= 0 { parents[i] = offsets[p] }
	}
	curve_parents := make([]int, nc_orig, context.temp_allocator)
	for &c, i in vs.curves {
		if !include_curves[i] { continue }
		if p := vector_space_find_by_id(vs, c.parent_id); p >= 0 { curve_parents[i] = offsets[p] }
	}
	reserve(&vs.items, n_orig + 1 + per_cell*(total_cells-1))
	reserve(&vs.curves, nc_orig + curves_per_cell*(total_cells-1))

	// Create empty structural .Group parent wrapping the original top-level items/curves and all generated copies
	top_reparent := make([]bool, n_orig, context.temp_allocator)
	top_reparent_curves := make([]bool, nc_orig, context.temp_allocator)
	common_parent := FLAT_ITEM_NONE
	common_parent_init := false
	for i in 0 ..< n_orig {
		if !include[i] || parents[i] != 0 { continue }
		if flat_item_geometric_parent_idx(vs, &vs.items[i]) >= 0 { continue }
		top_reparent[i] = true
		if !common_parent_init {
			common_parent = vs.items[i].parent_id
			common_parent_init = true
		} else if vs.items[i].parent_id != common_parent {
			common_parent = FLAT_ITEM_NONE
		}
	}
	for i in 0 ..< nc_orig {
		if !include_curves[i] || curve_parents[i] != 0 { continue }
		top_reparent_curves[i] = true
		if !common_parent_init {
			common_parent = vs.curves[i].parent_id
			common_parent_init = true
		} else if vs.curves[i].parent_id != common_parent {
			common_parent = FLAT_ITEM_NONE
		}
	}

	grp_id := FLAT_ITEM_NONE
	if common_parent_init {
		vs.next_item_id += 1
		grp_id = vs.next_item_id
		grp_name := (count_2 > 1) \
			? fmt.tprintf("Array %dx%d", count_1, count_2) \
			: fmt.tprintf("Array %d", count_1)
		grp := Flat_Item{
			id          = grp_id,
			parent_id   = common_parent,
			kind        = .Group,
			name_str_id = str_pool_intern(&vs.str_pool, grp_name),
		}
		for i in 0 ..< n_orig {
			if top_reparent[i] {
				vs.items[i].parent_id = grp_id
			}
		}
		for i in 0 ..< nc_orig {
			if top_reparent_curves[i] {
				vs.curves[i].parent_id = grp_id
			}
		}
		append(&vs.items, grp)
	}

	for &it in vs.items {
		it.prev_selected = false
		it.ephemeral = false
	}
	for &c in vs.curves {
		art_set_prev_selected(&c, false)
		art_set_ephemeral(&c, false)
	}

	sheet_ri := 0
	for j in 0 ..< count_2 {
		for i in 0 ..< count_1 {
			if i == 0 && j == 0 { continue }
			cell_off := step_1_mm * f64(i) + step_2_mm * f64(j)
			flip := alternate_flip && (j*count_1+i)%2 == 1
			base := vs.next_item_id
			for idx in 0 ..< n_orig {
				if !include[idx] { continue }
				src := &vs.items[idx]
				vs.next_item_id += 1
				clone := flat_item_clone_for_vs(vs, src, vs.next_item_id, src.selected, false)
				if clone.kind == .Sheet {
					clone.sheet_rank = free_ranks[sheet_ri]
					sheet_ri += 1
				}
				if parents[idx] != 0 { clone.parent_id = base + u32(parents[idx]) }
				if flip && (parents[idx] == 0 || flat_item_geometric_parent_idx(vs, src) < 0) {
					delta := cell_off + (pivot-flat_item_world_center_mm(vs, src))*2
					if p := flat_item_geometric_parent_idx(vs, src); p >= 0 {
						flat_item_bake_bottom_right_anchor(vs, &clone)
						_, angle := flat_item_world_pose(vs, &vs.items[p])
						delta = rotate_vec2_cw_deg(delta, -angle)
					}
					clone.pos_mm += delta
					clone.rot_deg = normalize_deg_180(clone.rot_deg+180)
				} else if top_reparent[idx] {
					clone.pos_mm += cell_off
				} else if p := flat_item_geometric_parent_idx(vs, src); p < 0 {
					clone.pos_mm += cell_off
				} else if parents[idx] == 0 {
					flat_item_bake_bottom_right_anchor(vs, &clone)
					_, p_rot := flat_item_world_pose(vs, &vs.items[p])
					clone.pos_mm += rotate_vec2_cw_deg(cell_off, -p_rot)
				}
				append(&vs.items, clone)
				if clone.selected { vs.selected_item = clone.id }
				created_count += 1
			}
			first_c := len(vs.curves)
			for idx in 0 ..< nc_orig {
				if !include_curves[idx] { continue }
				src := &vs.curves[idx]
				vs.next_item_id += 1
				clone := src^
				clone.id = vs.next_item_id
				clone.flags = art_selected(src) ? ART_SELECTED : 0
				if curve_parents[idx] != 0 { clone.parent_id = base + u32(curve_parents[idx]) }
				if flip {
					art_curve_rotate_around(vs,&clone, pivot, 180)
				}
				art_curve_translate(vs,&clone, cell_off)
				append(&vs.curves, clone)
				if art_selected(&clone) { vs.selected_item = clone.id }
				created_count += 1
			}
			path_retag_curves(vs.curves[first_c:])
			art_detach_copy(vs,vs.curves[first_c:])
		}
	}

	vector_space_recompute_ids(vs)
	return created_count, true
}

proj_face_rotate_90_cw_2d :: proc(p: ^Proj_Face_2D) {
	p.basis.u,p.basis.v = p.basis.v,-p.basis.u
	rot_pt :: proc(v: Vec2_f64) -> Vec2_f64 { return {v.y, -v.x} }
	bbox_init := false
	p.bbox = BBox2_f64{}
	for &lp in p.loops {
		for &seg in lp.segments {
			switch seg.kind {
			case .Line:
				seg.p0 = rot_pt(seg.p0)
				seg.p1 = rot_pt(seg.p1)
				bbox2_expand_point(&p.bbox, seg.p0, &bbox_init)
				bbox2_expand_point(&p.bbox, seg.p1, &bbox_init)
			case .Arc:
				seg.center = rot_pt(seg.center)
				seg.start_angle -= 0.5 * math.PI
				seg.end_angle -= 0.5 * math.PI
				seg.p0 = {seg.center.x + seg.radius * math.cos(seg.start_angle), seg.center.y + seg.radius * math.sin(seg.start_angle)}
				seg.p1 = {seg.center.x + seg.radius * math.cos(seg.end_angle), seg.center.y + seg.radius * math.sin(seg.end_angle)}
				bbox2_expand_arc(&p.bbox, seg.center, seg.radius, seg.start_angle, seg.end_angle, seg.is_ccw, &bbox_init)
			case .Circle:
				seg.center = rot_pt(seg.center)
				seg.p0 = seg.center
				bbox2_expand_point(&p.bbox, {seg.center.x - seg.radius, seg.center.y - seg.radius}, &bbox_init)
				bbox2_expand_point(&p.bbox, {seg.center.x + seg.radius, seg.center.y + seg.radius}, &bbox_init)
			case .Polyline:
				seg.p0, seg.p1 = rot_pt(seg.p0), rot_pt(seg.p1)
				if (seg.c1 != Vec2_f64{} && seg.c2 != Vec2_f64{}) {
					seg.center, seg.c1, seg.c2 = rot_pt(seg.center), rot_pt(seg.c1), rot_pt(seg.c2)
					bbox2_expand_ellipse(&p.bbox, seg.center, seg.c1, seg.c2, &bbox_init)
				}
				for &pt in seg.points {
					pt = rot_pt(pt)
					bbox2_expand_point(&p.bbox, pt, &bbox_init)
				}
			case .Cubic_Bezier:
				seg.p0 = rot_pt(seg.p0)
				seg.c1 = rot_pt(seg.c1)
				seg.c2 = rot_pt(seg.c2)
				seg.p1 = rot_pt(seg.p1)
				bbox2_expand_cubic_bezier(&p.bbox, seg.p0, seg.c1, seg.c2, seg.p1, &bbox_init)
			}
		}
	}
}

vector_space_apply_model_diff :: proc(vs: ^Vector_Space_State, curr_snap: ^Render_Snapshot, diff: ^Model_Diff) {
	if curr_snap == nil {
		return
	}
	cm := &curr_snap.model

	// Match each unique non-detached part_group_id by persistent component_token (fallback part_name)
	Group_Match :: struct {
		part_group_id:    u32,
		matched_comp_idx: int,
		matched_body_idx: int,
	}
	gmatches := make([dynamic]Group_Match, 0, 16, context.temp_allocator)
	used_comps := make([]bool, len(cm.components), context.temp_allocator)
	used_bodies := make([]bool, len(cm.bodies), context.temp_allocator)

	for &it in vs.items {
		if it.kind != .Part || it.detached { continue }
		it_tok := flat_item_token(vs, &it)
		it_name := flat_item_name(vs, &it)
		gi := -1
		for g, idx in gmatches {
			if g.part_group_id == it.part_group_id {
				gi = idx
				break
			}
		}
		if gi < 0 {
			matched_comp := -1
			matched_body := -1
			if len(it_tok) > 0 {
				for ci in 0 ..< len(cm.components) {
					if !used_comps[ci] && brep_component_token(cm, ci) == it_tok {
						matched_comp = ci
						used_comps[ci] = true
						break
					}
				}
				if matched_comp < 0 && diff != nil && it.source_body_id != max(u32) {
					for prev_id, bi in diff.curr_to_prev {
						if prev_id != it.source_body_id { continue }
						ci := int(cm.bodies[bi].component_idx)
						if ci < len(used_comps) && !used_comps[ci] {
							matched_comp = ci
							used_comps[ci] = true
							break
						}
					}
				}
				if matched_comp >= 0 {
					for node in cm.nodes {
						if node.component_idx == u32(matched_comp) && node.display_body_id != max(u32) {
							matched_body = int(node.display_body_id)
							break
						}
					}
					if matched_body < 0 && cm.components[matched_comp].flat_body_id != max(u32) {
						matched_body = int(cm.components[matched_comp].flat_body_id)
					}
				}
			} else {
				for bi in 0 ..< len(cm.bodies) {
					if !used_bodies[bi] && !brep_body_is_flat_only(cm, u32(bi)) && brep_body_name(cm, bi) == it_name {
						matched_body = bi
						used_bodies[bi] = true
						if cm.bodies[bi].component_idx != max(u32) {
							matched_comp = int(cm.bodies[bi].component_idx)
						}
						break
					}
				}
			}
			append(&gmatches, Group_Match{
				part_group_id    = it.part_group_id,
				matched_comp_idx = matched_comp,
				matched_body_idx = matched_body,
			})
			gi = len(gmatches) - 1
		}

		matched_comp := gmatches[gi].matched_comp_idx
		matched_body := gmatches[gi].matched_body_idx
		same_component := matched_comp >= 0 && len(it_tok) > 0 && brep_component_token(cm,matched_comp) == it_tok
		if matched_comp < 0 && matched_body < 0 {
			it.pending_proj_id = PROJ_ID_NONE
			it.diff_kind = .Removed
			it.stale = true
			it.source_body_id = max(u32)
			it.source_comp_idx = max(u32)
			continue
		}
		if matched_body >= 0 {
			it.source_body_id = u32(matched_body)
		}
		if matched_comp >= 0 {
			it.source_comp_idx = u32(matched_comp)
			if tok := brep_component_token(cm, matched_comp); tok != it_tok {
				it.token_str_id = str_pool_intern(&vs.str_pool, tok)
			}
			new_cname := brep_component_name(cm, matched_comp)
			if len(new_cname) > 0 && it_name != new_cname {
				it.name_str_id = str_pool_intern(&vs.str_pool, new_cname)
			}
		}

		// Determine conflict state for this part group
		conflict := Diff_Conflict_Kind.Added_Part
		has_conflict := false
		if diff != nil && diff.active {
			for ch in diff.changes {
				if ch.resolution != .Pending { continue }
				if (it.part_group_id != 0 && ch.part_group_id == it.part_group_id) ||
				   (matched_comp >= 0 && ch.curr_comp_idx == u32(matched_comp)) ||
				   (matched_body >= 0 && ch.curr_body_id == u32(matched_body)) {
					conflict = ch.conflict
					has_conflict = true
					break
				}
			}
		}

		if !has_conflict {
			it.pending_proj_id = PROJ_ID_NONE
			it.diff_kind = .Unchanged
			it.stale = false
			it.delta_w_mm = 0
			it.delta_h_mm = 0
			continue
		}

		switch conflict {
		case .Geometry_Changed:
			new_proj: Proj_Face_2D
			perr := Project_Error.Face_Not_Planar
			if matched_comp >= 0 && matched_comp < len(curr_snap.comp_analysis) && curr_snap.comp_analysis[matched_comp].lay_flattable {
				new_proj, perr = project_component_flat(cm, matched_comp, curr_snap.comp_analysis[matched_comp], it.flipped_side, context.temp_allocator)
			} else if matched_body >= 0 {
				if fid, ok_f := brep_best_planar_face_for_body(cm, u32(matched_body)); ok_f {
					new_proj, perr = project_planar_face(cm, fid, context.temp_allocator)
				}
			}
			if perr == .None {
				old_sz := flat_item_local_size_mm(vs, &it)
				old_w := old_sz.x
				old_h := old_sz.y
				new_w := new_proj.bbox.max.x - new_proj.bbox.min.x
				new_h := new_proj.bbox.max.y - new_proj.bbox.min.y
				if math.abs(new_w - new_h) > 1.0 && math.abs(new_w - old_h) + math.abs(new_h - old_w) + 1.0 < math.abs(new_w - old_w) + math.abs(new_h - old_h) {
					proj_face_rotate_90_cw_2d(&new_proj)
					new_w = new_proj.bbox.max.x - new_proj.bbox.min.x
					new_h = new_proj.bbox.max.y - new_proj.bbox.min.y
				}
				// Non-destructive: keep accepted old geometry in it.proj_id, store proposed geometry in it.pending_proj_id
				it.pending_proj_id = proj_pool_intern(&vs.proj_pool, new_proj,curr_snap)
				if same_component { it.pending_proj_id = slot_transfer(&vs.proj_pool,it.proj_id,it.pending_proj_id) }
				it.source_face_id = new_proj.face_id
				it.diff_kind = .Modified
				it.stale = true
				it.delta_w_mm = new_w - old_w
				it.delta_h_mm = new_h - old_h
			}
		case .Became_Non_Flat, .Qty_Changed:
			it.pending_proj_id = PROJ_ID_NONE
			it.diff_kind = .Modified
			it.stale = true
		case .Missing_Part, .Removed_Unlaid:
			it.pending_proj_id = PROJ_ID_NONE
			it.diff_kind = .Removed
			it.stale = true
		case .Added_Part:
		}
	}
	vector_refresh_holes(vs,curr_snap)
	vector_space_recompute_ids(vs)
}

vector_space_sync_updated :: proc(vs: ^Vector_Space_State) {
	// Remove .Removed non-detached parts (cascading to attached labels); accept pending geometry on remaining parts
	removed_ids := make([dynamic]u32, 0, 8, context.temp_allocator)
	for &it in vs.items {
		if it.kind == .Part && !it.detached && it.diff_kind == .Removed {
			append(&removed_ids, it.id)
		}
	}
	for rid in removed_ids {
		_ = vector_space_remove_item(vs, rid)
	}
	for &it in vs.items {
		if it.kind != .Part { continue }
		if it.pending_proj_id != PROJ_ID_NONE {
			it.proj_id = it.pending_proj_id
			it.pending_proj_id = PROJ_ID_NONE
		}
		it.prev_proj_id = PROJ_ID_NONE
		it.stale = false
		it.diff_kind = .Unchanged
		it.delta_w_mm = 0
		it.delta_h_mm = 0
		it.arrival_t = 1.0
	}
	vector_space_recompute_ids(vs)
}

selected_text :: proc(vs: ^Vector_Space_State) -> ^Flat_Item {
	idx := vector_space_find_by_id(vs,vs.selected_item)
	if idx < 0 { return nil }
	it := &vs.items[idx]
	if it.kind != .Label || !it.selected || it.name_str_id == 0 || vector_space_selected_count(vs) != 1 { return nil }
	return it
}

// A drag scales the cached outlines in scratch memory. Only the final height
// needs a new persistent projection.
text_scale_preview :: proc(src: ^Proj_Face_2D, k: f64) -> Proj_Face_2D {
	dst := Proj_Face_2D{loops=make([dynamic]Proj_Loop,0,len(src.loops),context.temp_allocator)}
	dst.bbox = {min=src.bbox.min*k,max=src.bbox.max*k}
	for lp in src.loops {
		out := lp
		out.segments = make([dynamic]Proj_Segment,0,len(lp.segments),context.temp_allocator)
		for seg in lp.segments {
			s := seg
			s.p0 *= k
			s.p1 *= k
			s.c1 *= k
			s.c2 *= k
			append(&out.segments,s)
		}
		append(&dst.loops,out)
	}
	return dst
}

vector_space_selected_count :: proc(vs: ^Vector_Space_State) -> int {
	cnt := 0
	for it in vs.items {
		if it.selected { cnt += 1 }
	}
	for &c in vs.curves {
		if art_selected(&c) { cnt += 1 }
	}
	return cnt
}

vector_include_slot :: proc(span: ^[2]int,i: int) {
	span.x = span.y == 0 ? i : min(span.x,i)
	span.y = max(span.y,i+1)
}

vector_note_selection :: proc(vs: ^Vector_Space_State,i: int) {
	if vs.undo_slots.allocator.procedure == nil { vs.undo_slots = make([dynamic]int,vs.allocator) }
	vector_include_slot(&vs.undo_selection,i)
	// Repeated selection changes without a commit must stay bounded by
	// the touched set. Compact duplicates before growing the buffer.
	if len(vs.undo_slots) > 0 && len(vs.undo_slots) == cap(vs.undo_slots) {
		resize(&vs.undo_slots,len(draw_unique_slots(vs.undo_slots[:])))
	}
	append(&vs.undo_slots,i)
}

vector_note_curve_selection :: proc(vs: ^Vector_Space_State, ci: int) {
	vector_note_selection(vs, len(vs.items) + ci)
}

vector_space_clear_selection :: proc(vs: ^Vector_Space_State) {
	for &it, i in vs.items {
		if it.selected { vector_note_selection(vs, i) }
		it.selected = false
	}
	base := len(vs.items)
	for &c, i in vs.curves {
		if art_selected(&c) { vector_note_selection(vs, base + i) }
		art_set_selected(&c, false)
	}
	vs.selected_item = FLAT_ITEM_NONE
}

// Maps a projected 2D face point (Y-up) into Vector Space / SVG sheet-mm (Y-down), rotated around the item's midpoint
flat_map_point_sheet_mm :: proc(offset_mm: Vec2_f64, rotation_deg: f64, b: BBox2_f64, p: Vec2_f64) -> Vec2_f64 {
	hw := (b.max.x - b.min.x) * 0.5
	hh := (b.max.y - b.min.y) * 0.5
	center := Vec2_f64{offset_mm.x + hw, offset_mm.y + hh}
	dx := (p.x - b.min.x) - hw
	dy := (b.max.y - p.y) - hh
	if math.abs(rotation_deg) < 1e-12 {
		return Vec2_f64{center.x + dx, center.y + dy}
	}
	theta := rotation_deg * (math.PI / 180.0)
	c := math.cos(theta)
	s := math.sin(theta)
	return Vec2_f64{
		center.x + dx * c - dy * s,
		center.y + dx * s + dy * c,
	}
}

flat_apply_rotation_around_pivot :: proc(
	vs: ^Vector_Space_State,
	it: ^Flat_Item,
	base_pos_mm: Vec2_f64,
	base_rot_deg: f64,
	pivot_mm: Vec2_f64,
	delta_deg: f64,
) {
	half := flat_item_local_size_mm(vs, it) * 0.5
	base_center := base_pos_mm + half
	rel := base_center - pivot_mm
	rot_center := pivot_mm + rotate_vec2_cw_deg(rel, delta_deg)
	it.pos_mm = rot_center - half
	it.rot_deg = normalize_deg_180(base_rot_deg + delta_deg)
}

app_selection_midpoint :: proc(app: ^App_State) -> (mid: Vec2_f64, ok: bool) {
	vs,selection := &app.vector_space,app_selection(app)
	if selection.sel_cnt == 0 { return {},false }
	if selection.sel_cnt == 1 && selection.first >= 0 {
		return flat_item_world_center_mm(vs, &vs.items[selection.first]), true
	}
	has_groups := selection.has_group
	// Visit each leaf once, even when both it and several ancestors are selected.
	rotated := make(map[[2]u64]BBox2_f64, context.temp_allocator)
	b: BBox2_f64
	init := false
	count := has_groups ? len(vs.items) : len(selection.item_slots)
	for k in 0 ..< count {
		it := &vs.items[has_groups ? k : selection.item_slots[k]]
		if it.kind == .Group { continue }
		if !it.selected && !flat_item_has_selected_group_ancestor(vs,it,8) { continue }
		if fb, has := flat_item_world_bbox_mm(vs, it, &rotated); has {
			bbox2_expand_point(&b, fb.min, &init)
			bbox2_expand_point(&b, fb.max, &init)
		}
	}
	expand := has_groups && selection.parented_art
	count = expand ? len(vs.curves) : len(selection.curve_slots)
	for k in 0 ..< count {
		c := &vs.curves[expand ? k : selection.curve_slots[k]]
		sel := art_selected(c)
		if !sel && has_groups && c.parent_id != FLAT_ITEM_NONE {
			if pi := vector_space_find_by_id(vs, c.parent_id); pi >= 0 {
				sel = vs.items[pi].selected || flat_item_has_selected_group_ancestor(vs, &vs.items[pi], 8)
			}
		}
		if !sel { continue }
		if fb, has := art_curve_world_bounds(vs, c); has {
			bbox2_expand_point(&b, fb.min, &init)
			bbox2_expand_point(&b, fb.max, &init)
		}
	}
	return Vec2_f64{(b.min.x + b.max.x) * 0.5, (b.min.y + b.max.y) * 0.5}, init
}

vector_space_bbox_mm :: proc(vs: ^Vector_Space_State) -> (b: BBox2_f64, ok: bool) {
	if len(vs.items) == 0 && len(vs.curves) == 0 {
		return {}, false
	}
	init := false
	for &it in vs.items {
		if fb, has := flat_item_world_bbox_mm(vs, &it); has {
			bbox2_expand_point(&b, fb.min, &init)
			bbox2_expand_point(&b, fb.max, &init)
		}
	}
	for &c in vs.curves {
		if fb, has := art_curve_world_bounds(vs, &c); has {
			bbox2_expand_point(&b, fb.min, &init)
			bbox2_expand_point(&b, fb.max, &init)
		}
	}
	return b, init
}

// Export all Vector Space Flat_Items into a single multi-color SVG (Sheets, Parts, Labels in distinct colors/groups)
export_vector_space_svg :: proc(vs: ^Vector_Space_State, allocator := context.temp_allocator) -> (svg: string, ok: bool) {
	sheet_box, has := vector_space_bbox_mm(vs)
	if !has {
		return "", false
	}
	sw := max(f64(1.0), sheet_box.max.x - sheet_box.min.x)
	sh := max(f64(1.0), sheet_box.max.y - sheet_box.min.y)

	sb := strings.builder_make(allocator)
	fmt.sbprintf(
		&sb,
		"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" +
		"<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"%.6fmm\" height=\"%.6fmm\" viewBox=\"0 0 %.6f %.6f\">\n",
		sw, sh, sw, sh,
	)

	map_svg :: proc(pos_mm: Vec2_f64, rot_deg: f64, pb, sheet_box: BBox2_f64, p: Vec2_f64) -> Vec2_f64 {
		q := flat_map_point_sheet_mm(pos_mm, rot_deg, pb, p)
		return Vec2_f64{q.x - sheet_box.min.x, q.y - sheet_box.min.y}
	}

	append_pool_loop_svg_d :: proc(sb: ^strings.Builder, pp: ^Proj_Pool, lp: Packed_Proj_Loop, pos: Vec2_f64, rot: f64, pb, sheet_box: BBox2_f64) {
		started := false
		cur_pt: Vec2_f64
		ss := int(lp.seg_start)
		for si in 0 ..< int(lp.seg_count) {
			seg := pp.segs[ss + si]
			switch Proj_Seg_Kind(seg.kind) {
			case .Line:
				p0 := map_svg(pos, rot, pb, sheet_box, seg.p0)
				p1 := map_svg(pos, rot, pb, sheet_box, seg.p1)
				if !started || math.hypot(p0.x - cur_pt.x, p0.y - cur_pt.y) > 1e-2 {
					fmt.sbprintf(sb, "M %.6f %.6f ", p0.x, p0.y)
					started = true
				}
				fmt.sbprintf(sb, "L %.6f %.6f ", p1.x, p1.y)
				cur_pt = p1
			case .Arc:
				p0 := map_svg(pos, rot, pb, sheet_box, seg.p0)
				p1 := map_svg(pos, rot, pb, sheet_box, seg.p1)
				if !started || math.hypot(p0.x - cur_pt.x, p0.y - cur_pt.y) > 1e-2 {
					fmt.sbprintf(sb, "M %.6f %.6f ", p0.x, p0.y)
					started = true
				}
				is_ccw := seg.is_ccw != 0
				sweep_flag := is_ccw ? 0 : 1
				delta := is_ccw ? normalize_angle_2pi(seg.end_angle - seg.start_angle) : normalize_angle_2pi(seg.start_angle - seg.end_angle)
				large_arc := delta > math.PI ? 1 : 0
				fmt.sbprintf(sb, "A %.6f %.6f 0 %d %d %.6f %.6f ", seg.radius, seg.radius, large_arc, sweep_flag, p1.x, p1.y)
				cur_pt = p1
			case .Circle:
				c := map_svg(pos, rot, pb, sheet_box, seg.center)
				sweep := (seg.is_ccw != 0) ? 0 : 1
				fmt.sbprintf(
					sb,
					"M %.6f %.6f A %.6f %.6f 0 1 %d %.6f %.6f A %.6f %.6f 0 1 %d %.6f %.6f ",
					c.x + seg.radius, c.y,
					seg.radius, seg.radius, sweep, c.x - seg.radius, c.y,
					seg.radius, seg.radius, sweep, c.x + seg.radius, c.y,
				)
				cur_pt = {c.x + seg.radius, c.y}
				started = true
			case .Polyline:
				if (seg.c1 != Vec2_f64{} && seg.c2 != Vec2_f64{}) {
					c := map_svg(pos, rot, pb, sheet_box, seg.center)
					a := map_svg(pos, rot, pb, sheet_box, seg.center + seg.c1) - c
					b := map_svg(pos, rot, pb, sheet_box, seg.center + seg.c2) - c
					cur_pt = svg_ellipse_path(sb, c, a, b)
					started = true
					continue
				}
				ps := int(seg.pt_start)
				for idx in 0 ..< int(seg.pt_count) {
					pt := Vec2_f64{pp.pts_x[ps + idx], pp.pts_y[ps + idx]}
					mp := map_svg(pos, rot, pb, sheet_box, pt)
					if idx == 0 {
						if !started || math.hypot(mp.x - cur_pt.x, mp.y - cur_pt.y) > 1e-2 {
							fmt.sbprintf(sb, "M %.6f %.6f ", mp.x, mp.y)
							started = true
						}
					} else {
						fmt.sbprintf(sb, "L %.6f %.6f ", mp.x, mp.y)
					}
					cur_pt = mp
				}
			case .Cubic_Bezier:
				p0 := map_svg(pos, rot, pb, sheet_box, seg.p0)
				c1 := map_svg(pos, rot, pb, sheet_box, seg.c1)
				c2 := map_svg(pos, rot, pb, sheet_box, seg.c2)
				p1 := map_svg(pos, rot, pb, sheet_box, seg.p1)
				if !started || math.hypot(p0.x - cur_pt.x, p0.y - cur_pt.y) > 1e-2 {
					fmt.sbprintf(sb, "M %.6f %.6f ", p0.x, p0.y)
					started = true
				}
				fmt.sbprintf(sb, "C %.6f %.6f %.6f %.6f %.6f %.6f ", c1.x, c1.y, c2.x, c2.y, p1.x, p1.y)
				cur_pt = p1
			}
		}
		if lp.is_open == 0 {
			fmt.sbprint(sb, "Z ")
		}
	}

	pp := &vs.proj_pool

	// 1. Sheets (Blue reference boundary)
	fmt.sbprint(&sb, "  <g id=\"sheets\" fill=\"none\" stroke=\"#2563EB\" stroke-width=\"0.25\" stroke-linecap=\"round\" stroke-linejoin=\"round\">\n")
	for &it in vs.items {
		if it.kind != .Sheet { continue }
		corners := flat_item_world_corners_mm(vs, &it)
		cid := flat_item_computed_id(&it)
		fmt.sbprintf(
			&sb,
			"    <path data-kind=\"sheet\" data-id=\"%s\" d=\"M %.6f %.6f L %.6f %.6f L %.6f %.6f L %.6f %.6f Z\" />\n",
			cid,
			corners[0].x - sheet_box.min.x, corners[0].y - sheet_box.min.y,
			corners[1].x - sheet_box.min.x, corners[1].y - sheet_box.min.y,
			corners[2].x - sheet_box.min.x, corners[2].y - sheet_box.min.y,
			corners[3].x - sheet_box.min.x, corners[3].y - sheet_box.min.y,
		)
	}
	fmt.sbprint(&sb, "  </g>\n")

	// 2. Parts (Black cut contours)
	has_score := false
	has_engrave := false
	fmt.sbprint(&sb, "  <g id=\"parts\" fill=\"none\" stroke=\"#000000\" stroke-width=\"0.2\" stroke-linecap=\"round\" stroke-linejoin=\"round\">\n")
	for &it in vs.items {
		if it.kind != .Part || it.diff_kind == .Removed { continue }
		pos, rot := flat_item_world_pose(vs, &it)
		cid := flat_item_computed_id(&it)
		pname := flat_item_name(vs, &it)
		fmt.sbprintf(&sb, "    <g data-kind=\"part\" data-id=\"%s\" data-part=\"%s\">\n", cid, pname)
		slot := proj_pool_slot(pp, it.proj_id)
		if slot >= 0 {
			pb := pp.bboxes[slot]
			ls := int(pp.loop_start[slot])
			lc := int(pp.loop_count[slot])
			for li in 0 ..< lc {
				lp := pp.loops[ls + li]
				layer := Proj_Layer(lp.layer)
				if layer == .Score { has_score = true; continue }
				if layer == .Engrave { has_engrave = true; continue }
				if lp.seg_count == 0 { continue }
				if lp.is_outer != 0 {
					fmt.sbprint(&sb, "      <path data-loop=\"outer\" d=\"")
				} else {
					fmt.sbprintf(&sb, "      <path data-loop=\"inner\" data-layer=\"%s\" stroke=\"%s\" d=\"", lp.is_slot & 1 != 0 ? "SLOT" : "DECORATIVE", lp.is_slot & 1 != 0 ? "#FFD600" : "#FF8000")
				}
				append_pool_loop_svg_d(&sb, pp, lp, pos, rot, pb, sheet_box)
				fmt.sbprint(&sb, "\" />\n")
			}
		}
		fmt.sbprint(&sb, "    </g>\n")
	}
	fmt.sbprint(&sb, "  </g>\n")

	// 2b. Score detail (Green open/closed vector lines from surface bodies)
	if has_score {
		fmt.sbprint(&sb, "  <g id=\"score\" fill=\"none\" stroke=\"#16A34A\" stroke-width=\"0.2\" stroke-linecap=\"round\" stroke-linejoin=\"round\">\n")
		for &it in vs.items {
			if it.kind != .Part || it.diff_kind == .Removed { continue }
			slot := proj_pool_slot(pp, it.proj_id)
			if slot < 0 { continue }
			pos, rot := flat_item_world_pose(vs, &it)
			cid := flat_item_computed_id(&it)
			pb := pp.bboxes[slot]
			ls := int(pp.loop_start[slot])
			lc := int(pp.loop_count[slot])
			for li in 0 ..< lc {
				lp := pp.loops[ls + li]
				if Proj_Layer(lp.layer) != .Score || lp.seg_count == 0 { continue }
				fmt.sbprintf(&sb, "    <path data-kind=\"score\" data-id=\"%s\" d=\"", cid)
				append_pool_loop_svg_d(&sb, pp, lp, pos, rot, pb, sheet_box)
				fmt.sbprint(&sb, "\" />\n")
			}
		}
		fmt.sbprint(&sb, "  </g>\n")
	}

	// 2c. Engraving (Purple closed compound loops with evenodd island cutout support)
	if has_engrave {
		fmt.sbprint(&sb, "  <g id=\"engrave\" fill=\"#9333EA\" fill-opacity=\"0.35\" fill-rule=\"evenodd\" stroke=\"#9333EA\" stroke-width=\"0.15\" stroke-linecap=\"round\" stroke-linejoin=\"round\">\n")
		for &it in vs.items {
			if it.kind != .Part || it.diff_kind == .Removed { continue }
			slot := proj_pool_slot(pp, it.proj_id)
			if slot < 0 { continue }
			pos, rot := flat_item_world_pose(vs, &it)
			cid := flat_item_computed_id(&it)
			pb := pp.bboxes[slot]
			ls := int(pp.loop_start[slot])
			lc := int(pp.loop_count[slot])
			emitted_groups := make([dynamic]u32, 0, 8, context.temp_allocator)
			for li in 0 ..< lc {
				lp := pp.loops[ls + li]
				if Proj_Layer(lp.layer) != .Engrave || lp.seg_count == 0 { continue }
				seen_g := false
				for g in emitted_groups {
					if g == lp.group_id { seen_g = true; break }
				}
				if seen_g { continue }
				append(&emitted_groups, lp.group_id)
				fmt.sbprintf(&sb, "    <path data-kind=\"engrave\" data-id=\"%s\" d=\"", cid)
				for li2 in 0 ..< lc {
					lp2 := pp.loops[ls + li2]
					if Proj_Layer(lp2.layer) == .Engrave && lp2.group_id == lp.group_id && lp2.seg_count > 0 {
						append_pool_loop_svg_d(&sb, pp, lp2, pos, rot, pb, sheet_box)
					}
				}
				fmt.sbprint(&sb, "\" />\n")
			}
		}
		fmt.sbprint(&sb, "  </g>\n")
	}

	// 3. Open stroke labels and closed Windows font outlines.
	fmt.sbprint(&sb, "  <g id=\"labels\" fill=\"none\" stroke=\"#DC2626\" stroke-width=\"0.2\" stroke-linecap=\"round\" stroke-linejoin=\"round\">\n")
	for &it in vs.items {
		if it.kind != .Label { continue }
		lp_proj := vector_space_get_label_proj(vs, &it)
		if lp_proj == nil { continue }
		pos, rot := flat_item_world_pose(vs, &it)
		cid := flat_item_computed_id(&it)
		escaped,_ := strings.replace_all(cid,"&","&amp;",context.temp_allocator)
		escaped,_ = strings.replace_all(escaped,"\"","&quot;",context.temp_allocator)
		escaped,_ = strings.replace_all(escaped,"<","&lt;",context.temp_allocator)
		fmt.sbprintf(&sb, "    <g data-kind=\"label\" data-id=\"%s\">\n", escaped)
		for lp in lp_proj.loops {
			if len(lp.segments) == 0 { continue }
			fmt.sbprint(&sb, "      <path d=\"")
			started := false
			for seg in lp.segments {
				if seg.kind == .Line || seg.kind == .Cubic_Bezier {
					p0 := map_svg(pos, rot, lp_proj.bbox, sheet_box, seg.p0)
					p1 := map_svg(pos, rot, lp_proj.bbox, sheet_box, seg.p1)
					if !started {
						fmt.sbprintf(&sb, "M %.6f %.6f ", p0.x, p0.y)
						started = true
					}
					if seg.kind == .Cubic_Bezier {
						c1 := map_svg(pos,rot,lp_proj.bbox,sheet_box,seg.c1)
						c2 := map_svg(pos,rot,lp_proj.bbox,sheet_box,seg.c2)
						fmt.sbprintf(&sb,"C %.6f %.6f %.6f %.6f %.6f %.6f ",c1.x,c1.y,c2.x,c2.y,p1.x,p1.y)
					} else {
						fmt.sbprintf(&sb, "L %.6f %.6f ", p1.x, p1.y)
					}
				}
			}
			if !lp.is_open { fmt.sbprint(&sb,"Z") }
			fmt.sbprint(&sb, "\" />\n")
		}
		fmt.sbprint(&sb, "    </g>\n")
	}
	fmt.sbprint(&sb, "  </g>\n")
	draw_export(&sb,vs,sheet_box,true)
	fmt.sbprint(&sb, "</svg>\n")
	return strings.to_string(sb), true
}

// Export all Vector Space Flat_Items into a single DXF R12 file with distinct layers & ACI colors
export_vector_space_dxf :: proc(vs: ^Vector_Space_State, allocator := context.temp_allocator) -> (dxf: string, ok: bool) {
	sheet_box, has := vector_space_bbox_mm(vs)
	if !has {
		return "", false
	}
	sb := strings.builder_make(allocator)
	fmt.sbprint(&sb,
		"0\nSECTION\n2\nHEADER\n" +
		"9\n$ACADVER\n1\nAC1009\n" +
		"9\n$INSUNITS\n70\n4\n" +
		"0\nENDSEC\n" +
		"0\nSECTION\n2\nENTITIES\n",
	)
	RAD_TO_DEG :: 180.0 / math.PI

	map_dxf :: proc(pos_mm: Vec2_f64, rot_deg: f64, pb, sheet_box: BBox2_f64, p: Vec2_f64) -> Vec2_f64 {
		q := flat_map_point_sheet_mm(pos_mm, rot_deg, pb, p)
		return Vec2_f64{q.x - sheet_box.min.x, sheet_box.max.y - q.y}
	}

	// 1. Sheets (Layer SHEET, ACI 5 = Blue)
	for &it in vs.items {
		if it.kind != .Sheet { continue }
		corners := flat_item_world_corners_mm(vs, &it)
		for k in 0 ..< 4 {
			c0 := corners[k]
			c1 := corners[(k + 1) % 4]
			p0 := Vec2_f64{c0.x - sheet_box.min.x, sheet_box.max.y - c0.y}
			p1 := Vec2_f64{c1.x - sheet_box.min.x, sheet_box.max.y - c1.y}
			fmt.sbprintf(&sb,
				"0\nLINE\n8\nSHEET\n62\n5\n10\n%.6f\n20\n%.6f\n30\n0.0\n11\n%.6f\n21\n%.6f\n31\n0.0\n",
				p0.x, p0.y, p1.x, p1.y,
			)
		}
	}

	// 2. Parts (Layers OUTER/INNER, ACI 7 = White/Black) & Labels (Layer LABEL, ACI 1 = Red)
	pp := &vs.proj_pool
	for &it in vs.items {
		if it.kind == .Sheet || it.kind == .Group || (it.kind == .Part && it.diff_kind == .Removed) {
			continue
		}
		pos, rot := flat_item_world_pose(vs, &it)
		theta := rot * (math.PI / 180.0)
		if it.kind == .Label {
			lp_proj := vector_space_get_label_proj(vs, &it)
			if lp_proj == nil { continue }
			pts := make([dynamic]Vec2_f64,0,32,context.temp_allocator)
			for lp in lp_proj.loops {
				for seg in lp.segments {
					clear(&pts)
					if seg.kind == .Cubic_Bezier {
						cubic_bezier_flatten(seg.p0,seg.c1,seg.c2,seg.p1,NURBS_CHORD_TOL_MM,&pts)
					} else {
						append(&pts,seg.p1)
					}
					p0 := map_dxf(pos,rot,lp_proj.bbox,sheet_box,seg.p0)
					for pt in pts {
						p1 := map_dxf(pos,rot,lp_proj.bbox,sheet_box,pt)
						fmt.sbprintf(&sb,
							"0\nLINE\n8\nLABEL\n62\n1\n10\n%.6f\n20\n%.6f\n30\n0.0\n11\n%.6f\n21\n%.6f\n31\n0.0\n",
							p0.x, p0.y, p1.x, p1.y,
						)
						p0 = p1
					}
				}
			}
			continue
		}
		slot := proj_pool_slot(pp, it.proj_id)
		if slot < 0 { continue }
		pb := pp.bboxes[slot]
		ls := int(pp.loop_start[slot])
		lc := int(pp.loop_count[slot])
		for li in 0 ..< lc {
			lp := pp.loops[ls + li]
			layer := "OUTER"
			aci := 7
			switch Proj_Layer(lp.layer) {
			case .Cut:
				if lp.is_outer == 0 {
					layer = lp.is_slot & 1 != 0 ? "SLOT" : "DECORATIVE"
					aci = lp.is_slot & 1 != 0 ? 2 : 30
				}
			case .Score:
				layer = "SCORE"
				aci = 3
			case .Engrave:
				layer = "ENGRAVE"
				aci = 6
			}
			ss := int(lp.seg_start)
			for si in 0 ..< int(lp.seg_count) {
				seg := pp.segs[ss + si]
				switch Proj_Seg_Kind(seg.kind) {
				case .Line:
					p0 := map_dxf(pos, rot, pb, sheet_box, seg.p0)
					p1 := map_dxf(pos, rot, pb, sheet_box, seg.p1)
					fmt.sbprintf(&sb,
						"0\nLINE\n8\n%s\n62\n%d\n10\n%.6f\n20\n%.6f\n30\n0.0\n11\n%.6f\n21\n%.6f\n31\n0.0\n",
						layer, aci, p0.x, p0.y, p1.x, p1.y,
					)
				case .Circle:
					c := map_dxf(pos, rot, pb, sheet_box, seg.center)
					fmt.sbprintf(&sb,
						"0\nCIRCLE\n8\n%s\n62\n%d\n10\n%.6f\n20\n%.6f\n30\n0.0\n40\n%.6f\n",
						layer, aci, c.x, c.y, seg.radius,
					)
				case .Arc:
					c := map_dxf(pos, rot, pb, sheet_box, seg.center)
					is_ccw := seg.is_ccw != 0
					a_start := (is_ccw ? seg.start_angle : seg.end_angle) - theta
					a_end := (is_ccw ? seg.end_angle : seg.start_angle) - theta
					fmt.sbprintf(&sb,
						"0\nARC\n8\n%s\n62\n%d\n10\n%.6f\n20\n%.6f\n30\n0.0\n40\n%.6f\n50\n%.6f\n51\n%.6f\n",
						layer, aci, c.x, c.y, seg.radius,
						normalize_angle_2pi(a_start) * RAD_TO_DEG, normalize_angle_2pi(a_end) * RAD_TO_DEG,
					)
				case .Polyline:
					fmt.sbprintf(&sb, "0\nPOLYLINE\n8\n%s\n62\n%d\n66\n1\n70\n0\n", layer, aci)
					ps := int(seg.pt_start)
					for pi in 0 ..< int(seg.pt_count) {
						pt := Vec2_f64{pp.pts_x[ps + pi], pp.pts_y[ps + pi]}
						mp := map_dxf(pos, rot, pb, sheet_box, pt)
						fmt.sbprintf(&sb, "0\nVERTEX\n8\n%s\n10\n%.6f\n20\n%.6f\n30\n0.0\n", layer, mp.x, mp.y)
					}
					fmt.sbprint(&sb, "0\nSEQEND\n")
				case .Cubic_Bezier:
					mp0 := map_dxf(pos, rot, pb, sheet_box, seg.p0)
					mc1 := map_dxf(pos, rot, pb, sheet_box, seg.c1)
					mc2 := map_dxf(pos, rot, pb, sheet_box, seg.c2)
					mp1 := map_dxf(pos, rot, pb, sheet_box, seg.p1)
					pts := make([dynamic]Vec2_f64, 0, 16, context.temp_allocator)
					append(&pts, mp0)
					cubic_bezier_flatten(mp0, mc1, mc2, mp1, NURBS_CHORD_TOL_MM, &pts)
					fmt.sbprintf(&sb, "0\nPOLYLINE\n8\n%s\n62\n%d\n66\n1\n70\n0\n", layer, aci)
					for mp in pts {
						fmt.sbprintf(&sb, "0\nVERTEX\n8\n%s\n10\n%.6f\n20\n%.6f\n30\n0.0\n", layer, mp.x, mp.y)
					}
					fmt.sbprint(&sb, "0\nSEQEND\n")
				}
			}
		}
	}
	draw_export(&sb,vs,sheet_box,false)
	fmt.sbprint(&sb, "0\nENDSEC\n0\nEOF\n")
	return strings.to_string(sb), true
}
