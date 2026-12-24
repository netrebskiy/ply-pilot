package main

import "core:mem"

// IDs stay stable even inside opaque records. Empty directory slots do not
// participate in interning. The live undo pool never changes during packing.
Pool_Trace :: struct {
	sp: ^String_Pool,
	marks: []bool,
	warps: map[u32]bool,
	pending: [dynamic]u32,
	projections: ^Proj_Pool,
	keep: []u8,
	effects: map[u32]bool,
	objects: map[u32]bool,
	directories: map[[7]u32]bool,
	valid: bool,
}

pool_mark :: proc(t: ^Pool_Trace,id: u32) {
	if id == 0 { return }
	if int(id) > len(t.marks) || t.sp.lengths[id-1] == 0 {
		if t.valid { log_msg(.Error,"Missing pool record %d (directory size %d)",id,len(t.marks)) }
		t.valid = false
		return
	}
	t.marks[id-1] = true
}

pool_projection :: proc(t: ^Pool_Trace,id: u32) {
	if i := proj_pool_slot(t.projections,id); i >= 0 { t.keep[i] = 1 }
}

pool_item :: proc(t: ^Pool_Trace,p: Packed_Flat_Item) {
	if t.projections != nil && p.kind == u8(Flat_Item_Kind.Part) {
		pool_projection(t,p.proj_id)
		pool_projection(t,p.prev_proj_id)
		pool_projection(t,p.pending_proj_id)
	}
	if p.kind == PACKED_ART || p.kind == PACKED_OVERLAY { return }
	pool_mark(t,p.name_str_id)
	id := p.token_str_id
	pool_mark(t,id)
	if p.kind != u8(Flat_Item_Kind.Group) || id == 0 || t.warps[id] { return }
	t.warps[id] = true
	append(&t.pending,id)
}

pool_warp :: proc(t: ^Pool_Trace,id: u32) {
	data := str_pool_get(t.sp,id)
	if len(data) < 4+size_of(Warp_Header) || data[:4] != "WRP1" { return }
	h: Warp_Header
	mem.copy(&h,raw_data(data[4:]),size_of(h))
	for key in ([2]u32{h.source,h.originals}) {
		pool_mark(t,key)
		r := Bin_Reader{data=transmute([]u8)str_pool_get(t.sp,key)}
		for r.pos < len(r.data) {
			item,ok := bin_read_val(&r,Packed_Flat_Item)
			if !ok { t.valid = false; return }
			pool_item(t,item)
		}
	}
}

pool_meta :: proc(t: ^Pool_Trace,m: Version_Meta) {
	pool_mark(t,m.last_file_str_id)
	if m.external_masks == 0 { return }
	bits := m.selected_bits
	ids: [2]u32
	mem.copy(&ids,&bits[0],8)
	pool_mark(t,ids[0])
	if m.external_masks == 2 {
		pool_mark(t,ids[1])
		if t.projections != nil && !t.effects[ids[1]] {
			t.effects[ids[1]] = true
			vs := Vector_Space_State{str_pool=t.sp^}
			for link in effect_read(&vs,ids[1],true).links {
				pool_projection(t,link.source)
				pool_projection(t,link.result)
			}
		}
	}
	rec: Instr_Record
	mem.copy(&rec,&bits[8],size_of(rec))
	if rec.magic == 0 { return }
	if rec.magic & INSTR_DIRECTORY != 0 {
		format := rec.magic &~ (INSTR_DIRECTORY | INSTR_BLOCKS)
		if rec.magic & INSTR_BLOCKS == 0 || (format != 0x43534e49 && format != 0x44534e49 &&
		   format != 0x45534e49 && format != 0x46534e49) { t.valid = false; return }
		if rec.finalized & 8 != 0 { pool_mark(t,rec.finalized>>4) }
		key := [7]u32{rec.views,rec.objects,rec.parts,rec.knots,rec.map_styles,rec.overrides,rec.pages}
		if t.directories[key] { return }
		t.directories[key] = true
		a := context.temp_allocator
		s := Instr_State{views=make([dynamic]Instr_View,a),objects=make([dynamic]Instr_Object,a),
			details=make([dynamic]Instr_Detail,a),knots=make([dynamic]Rope_Knot,a),
			map_styles=make([dynamic]Instr_Map_Style,a),owners=make(map[u32]u32,a)}
		pool_mark(t,rec.overrides)
		if !instr_unpack_blocks(t.sp,rec.views,&s.views,rec.pages,t.marks) ||
		   !instr_unpack_blocks(t.sp,rec.objects,&s.objects,rec.pages,t.marks) ||
		   !instr_unpack_blocks(t.sp,rec.parts,&s.details,rec.pages,t.marks) ||
		   !instr_unpack_blocks(t.sp,rec.knots,&s.knots,rec.pages,t.marks) ||
		   !instr_unpack_blocks(t.sp,rec.map_styles,&s.map_styles,rec.pages,t.marks) ||
		   !instr_read_owners(t.sp,rec.overrides,&s,t.marks) || !rope_verify(&s) {
			t.valid = false
			return
		}
		if rec.finalized & 9 == 9 {
			for v in s.views {
				if !step_style_valid(t.sp,v) { t.valid = false; return }
				if v.frame_style == 0 { continue }
				pool_mark(t,v.frame_style)
				a := art_style(t.sp,step_frame_object(t.sp,v))
				pool_mark(t,a.label)
				pool_mark(t,a.family)
			}
		}
		for o in s.objects {
			if rec.finalized & 8 != 0 && (o.kind >= .Frame || o.kind == .Inset || o.kind == .Note && o.note_style!=0) {
				if !art_valid(t.sp,o) { t.valid = false; return }
				a := art_style(t.sp,o)
				if o.kind == .Inset { pool_mark(t,instr_inset(o)._reserved) }
				if o.kind == .Note { pool_mark(t,o.note_style) }
				for id in ([3]u32{a.path,a.label,a.family}) { pool_mark(t,id) }
			}
			pool_instruction_object(t,o)
		}
		return
	}
	magic := rec.magic &~ INSTR_BLOCKS
	if magic >= 0x43534e49 && (len(str_pool_get(t.sp,rec.views))%size_of(Instr_View) != 0 ||
	   len(str_pool_get(t.sp,rec.parts))%size_of(Instr_Detail) != 0 ||
	   len(str_pool_get(t.sp,rec.knots))%size_of(Rope_Knot) != 0 ||
	   (magic >= 0x45534e49 && len(str_pool_get(t.sp,rec.map_styles))%size_of(Instr_Map_Style) != 0) ||
	   (rec.magic == magic && len(str_pool_get(t.sp,rec.overrides))%size_of(Instr_Override) != 0)) {
		t.valid = false
		return
	}
	for id in ([4]u32{rec.views,rec.parts,rec.overrides,rec.objects}) { pool_mark(t,id) }
	if rec.magic & INSTR_BLOCKS != 0 {
		if !instr_override_blocks(t.sp,rec.overrides,nil,t.marks) { t.valid = false }
		rec.magic &~= INSTR_BLOCKS
	}
	if rec.magic >= 0x41534e49 { pool_mark(t,rec.knots) }
	if rec.magic >= 0x45534e49 { pool_mark(t,rec.map_styles) }
	if rec.magic < 0x34534e49 || t.objects[rec.objects] { return }
	t.objects[rec.objects] = true
	r := Bin_Reader{data=transmute([]u8)str_pool_get(t.sp,rec.objects)}
	for r.pos < len(r.data) {
		o,ok := bin_read_val(&r,Instr_Object)
		if !ok { t.valid = false; return }
		pool_instruction_object(t,o)
	}
}

pool_instruction_object :: proc(t: ^Pool_Trace,o: Instr_Object) {
	if o.kind == .Callout {
		x := instr_callout(o)
		pool_mark(t,x.extra)
		if !instr_callout_valid(t.sp,x) { t.valid = false }
	}
	if o.kind == .SVG {
		pool_mark(t,instr_svg(o).id)
		if !instr_svg_blob_valid(t.sp,o) { t.valid = false }
	}
}

project_trace_pool :: proc(sp: ^String_Pool,v: ^Version_Store,m: Version_Meta,items: []Packed_Flat_Item,vs: ^Vector_Space_State,marks: []bool,pp: ^Proj_Pool = nil,keep: []u8 = nil) -> bool {
	t := Pool_Trace{sp=sp,marks=marks,valid=true,warps=make(map[u32]bool,context.temp_allocator),objects=make(map[u32]bool,context.temp_allocator)}
	t.pending = make([dynamic]u32,context.temp_allocator)
	t.directories = make(map[[7]u32]bool,context.temp_allocator)
	t.projections,t.keep,t.effects = pp,keep,make(map[u32]bool,context.temp_allocator)
	pool_meta(&t,m)
	for p in items { pool_item(&t,p) }
	if vs != nil { for &item in vs.items { pool_item(&t,pack_flat_item(item)) } }
	for id,i in v.label_str_ids {
		pool_mark(&t,id)
		pool_meta(&t,v.metas[i])
	}
	for &row in v.rows { pool_item(&t,row) }
	for len(t.pending) > 0 { pool_warp(&t,pop(&t.pending)) }
	return t.valid
}

project_save_pools :: proc(input: ^PLYP2_Serialize_Input,a: mem.Allocator) -> (String_Pool,Proj_Pool,bool) {
	src := input.str_pool
	n := len(src.hashes)
	marks := make([]bool,n,a)
	pp := input.proj_pool^
	keep := make([]u8,len(pp.ids),a)
	if !project_trace_pool(src,input.versions,input.meta,input.items,nil,marks,&pp,keep) { return {},{},false }
	for used in keep {
		if used == 0 {
			pp = proj_pool_clone(input.proj_pool,a)
			proj_pool_compact(&pp,keep)
			break
		}
	}
	out: String_Pool
	str_pool_init(&out,a)
	resize(&out.hashes,n)
	resize(&out.offsets,n)
	resize(&out.lengths,n)
	size := 0
	for keep,i in marks { if keep { size += int(src.lengths[i]) } }
	if size > int(max(u32)) { return {},{},false }
	reserve(&out.bytes,size)
	for keep,i in marks {
		if !keep { continue }
		out.hashes[i] = src.hashes[i]
		out.offsets[i] = u32(len(out.bytes))
		out.lengths[i] = src.lengths[i]
		append(&out.bytes,..transmute([]u8)str_pool_get(src,u32(i+1)))
	}
	return out,pp,true
}
