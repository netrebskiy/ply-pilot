package main

import "core:mem"
import "core:slice"

// Owners are always direct. Moving ownership keeps a draft or an older
// illustration independently editable even after its descendants are saved.
instr_owner :: proc(s: ^Instr_State,id: u32) -> u32 {
	if owner,ok := s.owners[id]; ok { return owner }
	return id
}

// A child stores only differences, including an explicit empty value when
// it clears a nonempty inherited record. No lookup follows a chain.
instr_inherit_base :: proc(s: ^Instr_State,id,source: u32) -> (copy_deltas: bool) {
	if len(s.overrides) == 0 { return false }
	owner := instr_owner(s,source)
	s.owners[id] = owner
	return source != owner && s.override_counts[source] > 0
}

instr_inherit :: proc(s: ^Instr_State,id,source: u32) {
	if !instr_inherit_base(s,id,source) { return }
	for i in 0..<len(s.overrides) {
		o := s.overrides[i]
		if o.view == source { o.view = id; instr_append_override(s,o) }
	}
}

// On removal of an owner, materialize only survivors that depend on it.
instr_unshare :: proc(s: ^Instr_State,id: u32) {
	if len(s.owners) == 0 { return }
	if id in s.owners { delete_key(&s.owners,id); return }
	children := make([dynamic]u32,context.temp_allocator)
	for child,parent in s.owners { if parent == id { append(&children,child) } }
	if len(children) == 0 { return }
	// Prefer transferring the base to an unchanged survivor. This also
	// handles clearing a dense draft after a long series of captures.
	for child in children {
		if s.override_counts[child] != 0 || s.selected[u64(child)] { continue }
		for other in children { s.owners[other] = child }
		delete_key(&s.owners,child)
		s.override_counts[child],s.override_counts[id] = s.override_counts[id],0
		for &o,i in s.overrides {
			if o.view != id { continue }
			delete_key(&s.override_index,{o.key,u64(id)})
			o.view = child
			s.override_index[{o.key,u64(child)}] = i
		}
		return
	}
	for child in children { delete_key(&s.owners,child) }
	for i in 0..<len(s.overrides) {
		o := s.overrides[i]
		if o.view != id { continue }
		for child in children {
			if ([2]u64{o.key,u64(child)}) in s.override_index { continue }
			o.view = child
			instr_append_override(s,o)
		}
	}
	for i := len(s.overrides)-1; i >= 0; i -= 1 {
		o := s.overrides[i]
		if instr_empty_override(o) && o.view not_in s.owners { instr_drop_override(s,i) }
	}
}

instr_write_override :: proc(s: ^Instr_State,o: Instr_Override) {
	old,_ := instr_override(s,o.view,o.key)
	// Children retain their previous effective pose even when their owner
	// changes. Material, tint and ghosting do not change the silhouette.
	if o.view != 0 && instr_bounds_changed(old,o) { instr_invalidate_bounds(s,o.view) }
	remove := instr_empty_override(o)
	if parent,shared := s.owners[o.view]; shared {
		base,_ := instr_override(s,parent,o.key)
		base.view = o.view
		remove = o == base
	} else if len(s.owners) > 0 {
		// Preserve the old value for every child still inheriting this key.
		for child,owner in s.owners {
			if owner != o.view || ([2]u64{o.key,u64(child)}) in s.override_index { continue }
			old.view = child
			instr_append_override(s,old)
		}
	}
	if i,ok := s.override_index[{o.key,u64(o.view)}]; ok {
		if remove { instr_drop_override(s,i) }
		else { s.overrides[i] = o }
	} else if !remove { instr_append_override(s,o) }
}

// Store prepend-heavy arrays from the back with page numbers relative to
// the last page. Adding a cover then leaves existing blocks byte-identical.
INSTR_DIRECTORY :: u32(1<<8)
INSTR_GROUP :: 8

instr_pack_blocks :: proc(sp: ^String_Pool,items: []$T,pages: u32 = 0,previous: u32 = 0,dirty: []bool = nil) -> u32 {
	ids := make([]u32,(len(items)+INSTR_GROUP-1)/INSTR_GROUP,context.temp_allocator)
	if previous!=0 && len(dirty)==len(ids) {
		dir := str_pool_get(sp,previous)
		if len(dir)==len(ids)*4 && len(ids)>0 { mem.copy(raw_data(ids),raw_data(dir),len(dir)) }
	}
	for &id,i in ids {
		if id!=0 && !dirty[i] { continue }
		start := i*INSTR_GROUP
		block := items[start:min(len(items),start+INSTR_GROUP)]
		when T == Instr_View || T == Instr_Object {
			temp: [INSTR_GROUP]T
			for &x,j in temp[:len(block)] {
				x = items[len(items)-1-start-j]
				if x.page != 0 { x.page = pages+1-x.page }
			}
			id = str_pool_intern(sp,string(mem.slice_to_bytes(temp[:len(block)])))
		} else {
			id = str_pool_intern(sp,string(mem.slice_to_bytes(block)))
		}
	}
	return str_pool_intern(sp,string(mem.slice_to_bytes(ids)))
}

// Validate the entire directory before allocating or changing the destination.
// The pool format uses 32-bit byte lengths. Bound expansion even for repeated IDs.
instr_decode_blocks :: proc(sp: ^String_Pool,id: u32,dst: ^[dynamic]$T,group: int,marks: []bool) -> bool {
	dir := str_pool_get(sp,id)
	if len(dir)%4 != 0 || id != 0 && len(dir) == 0 { return false }
	total := 0
	for i := 0; i < len(dir); i += 4 {
		key: u32
		mem.copy(&key,raw_data(dir[i:]),4)
		data := str_pool_get(sp,key)
		n := len(data)/size_of(T)
		if n == 0 || n > group || len(data)%size_of(T) != 0 || i+4 < len(dir) && n != group ||
		   n > int(max(u32))/size_of(T)-total { return false }
		if marks != nil { marks[key-1] = true }
		total += n
	}
	if dst == nil { return true }
	if err := resize(dst,total); err != nil { return false }
	for i := 0; i < len(dir); i += 4 {
		key: u32
		mem.copy(&key,raw_data(dir[i:]),4)
		data := str_pool_get(sp,key)
		mem.copy(&dst^[i/4*group],raw_data(data),len(data))
	}
	return true
}

instr_unpack_blocks :: proc(sp: ^String_Pool,id: u32,dst: ^[dynamic]$T,pages: u32,marks: []bool = nil) -> bool {
	if !instr_decode_blocks(sp,id,dst,INSTR_GROUP,marks) { return false }
	if marks != nil && id != 0 { marks[id-1] = true }
	when T == Instr_View || T == Instr_Object {
		slice.reverse(dst^[:])
		for &x in dst^ {
			if x.page > pages { return false }
			if x.page != 0 { x.page = pages+1-x.page }
		}
	}
	return true
}

Instr_Owner :: struct { child,parent: u32 }

// A captured step has the next view ID, so its owner is the last
// sorted link. Only the open tail block needs a new payload.
instr_append_owner :: proc(sp: ^String_Pool,id: u32,link: Instr_Owner,n: int) -> u32 {
	ids := make([]u32,(n+INSTR_GROUP-1)/INSTR_GROUP,context.temp_allocator)
	dir := str_pool_get(sp,id)
	if len(dir) != ((n-1+INSTR_GROUP-1)/INSTR_GROUP)*4 { return 0 }
	if len(dir) > 0 { mem.copy(raw_data(ids),raw_data(dir),len(dir)) }
	tail: [INSTR_GROUP]Instr_Owner
	k := (n-1)%INSTR_GROUP
	if k > 0 {
		prev := str_pool_get(sp,ids[len(ids)-1])
		if len(prev) != k*size_of(link) { return 0 }
		mem.copy(&tail,raw_data(prev),len(prev))
	}
	tail[k] = link
	ids[len(ids)-1] = str_pool_intern(sp,string(mem.slice_to_bytes(tail[:k+1])))
	return str_pool_intern(sp,string(mem.slice_to_bytes(ids)))
}

instr_pack_owners :: proc(sp: ^String_Pool,s: ^Instr_State,prior,previous: u32) -> u32 {
	if prior != 0 && len(s.owners) > 0 {
		data := str_pool_get(sp,prior)
		if parent,ok := s.owners[s.next_id]; ok && len(data) == 8 {
			prev: [2]u32
			mem.copy(&prev,raw_data(data),8)
			prev[1] = instr_append_owner(sp,prev[1],{s.next_id,parent},len(s.owners))
			if prev[1] != 0 { return str_pool_intern(sp,string(mem.slice_to_bytes(prev[:]))) }
		}
	}
	links := make([dynamic]Instr_Owner,0,len(s.owners),context.temp_allocator)
	for child,parent in s.owners { append(&links,Instr_Owner{child,parent}) }
	slice.sort_by(links[:],proc(a,b: Instr_Owner) -> bool { return a.child < b.child })
	roots := [2]u32{instr_pack_overrides(sp,s.overrides[:],previous),instr_pack_blocks(sp,links[:])}
	return str_pool_intern(sp,string(mem.slice_to_bytes(roots[:])))
}

instr_read_owners :: proc(sp: ^String_Pool,id: u32,s: ^Instr_State,marks: []bool = nil,keep := false) -> bool {
	roots: [2]u32
	data := str_pool_get(sp,id)
	if len(data) != size_of(roots) { return false }
	mem.copy(&roots,raw_data(data),len(data))
	if marks != nil && roots[0] != 0 {
		if len(str_pool_get(sp,roots[0])) == 0 { return false }
		marks[roots[0]-1] = true
	}
	links := make([dynamic]Instr_Owner,context.temp_allocator)
	if !instr_unpack_blocks(sp,roots[1],&links,0,marks) { return false }
	seen := make(map[u32]bool,context.temp_allocator)
	seen[0] = true
	for v in s.views { seen[v.id] = true }
	for x in links {
		if !seen[x.child] || x.child == 0 || !seen[x.parent] || x.child in s.owners { return false }
		s.owners[x.child] = x.parent
	}
	for x in links { if x.parent in s.owners { return false } }
	if marks != nil { return instr_override_blocks(sp,roots[0],nil,marks) }
	return keep || instr_override_blocks(sp,roots[0],&s.overrides,nil)
}

instr_same_record :: proc(a,b: ^Version_Meta) -> bool {
	if a.external_masks == 0 || b.external_masks == 0 { return a.external_masks == b.external_masks }
	return mem.compare(a.selected_bits[8:8+size_of(Instr_Record)],b.selected_bits[8:8+size_of(Instr_Record)]) == 0
}

instr_override_count :: proc(s: ^Instr_State) -> int {
	if len(s.owners) == 0 { return len(s.overrides) }
	counts := make(map[u32]int,context.temp_allocator)
	total := 0
	for o in s.overrides {
		if !instr_empty_override(o) { total += 1; counts[o.view] += 1 }
		if owner,ok := s.owners[o.view]; ok {
			if _,exists := s.override_index[{o.key,u64(owner)}]; exists { total -= 1 }
		}
	}
	for _,owner in s.owners { total += counts[owner] }
	return total
}

// Undo roots are in the same immutable pool. Drop old keys before adding
// new ones so a swap across two changed blocks cannot erase a moved key.
instr_patch_overrides :: proc(s: ^Instr_State,sp: ^String_Pool,old,new_id: u32) -> bool {
	if old == new_id { return true }
	read :: proc(sp: ^String_Pool,id: u32) -> []u32 {
		data := str_pool_get(sp,id)
		keys := make([]u32,len(data)/4,context.temp_allocator)
		if len(keys) > 0 { mem.copy(raw_data(keys),raw_data(data),len(keys)*4) }
		return keys
	}
	a,b := read(sp,old),read(sp,new_id)
	if len(a) != (len(s.overrides)+OVERRIDES_PER_BLOCK-1)/OVERRIDES_PER_BLOCK { return false }
	n := 0
	if len(b) > 0 {
		n = (len(b)-1)*OVERRIDES_PER_BLOCK + len(str_pool_get(sp,b[len(b)-1]))/size_of(Instr_Override)
	}
	for key,i in a {
		if i < len(b) && key == b[i] { continue }
		start := i*OVERRIDES_PER_BLOCK
		for o in s.overrides[start:min(start+OVERRIDES_PER_BLOCK,len(s.overrides))] {
			delete_key(&s.override_index,{o.key,u64(o.view)})
			s.override_counts[o.view] -= 1
		}
	}
	resize(&s.overrides,n)
	for key,i in b {
		if i < len(a) && key == a[i] { continue }
		start := i*OVERRIDES_PER_BLOCK
		data := str_pool_get(sp,key)
		mem.copy(&s.overrides[start],raw_data(data),len(data))
		for o,j in s.overrides[start:min(start+OVERRIDES_PER_BLOCK,n)] {
			s.override_index[{o.key,u64(o.view)}] = start+j
			s.override_counts[o.view] += 1
		}
	}
	return true
}

// Non-structural edits mark individual blocks. History stores
// blocks in reverse order, while the canvas uses forward, larger blocks.
art_changed_slot :: proc(s: ^Instr_State,slot: int) {
	if len(s.object_edits)>0 { s.object_edits[(len(s.objects)-1-slot)/INSTR_GROUP] = true }
	if s.art_index.count==len(s.objects) { s.art_index.blocks[slot/INSTR_BLOCK].dirty = true }
}

instr_restore_art :: proc(s: ^Instr_State,sp: ^String_Pool,before,after: Instr_Record) -> bool {
	same := before
	same.objects = after.objects
	if same!=after || before.finalized&8==0 || s.place.preset!=.None || s.edit.mode!=.None { return false }
	old,next := str_pool_get(sp,before.objects),str_pool_get(sp,after.objects)
	if len(old)!=len(next) || len(old)!=4*((len(s.objects)+INSTR_GROUP-1)/INSTR_GROUP) { return false }
	// Both directories belong to in-memory undo entries. On any structural
	// mismatch the caller will restore the entire snapshot through the decoder.
	for i := 0; i<len(next); i+=4 {
		if next[i:i+4]==old[i:i+4] { continue }
		id: u32
		mem.copy(&id,raw_data(next[i:]),4)
		raw := str_pool_get(sp,id)
		end := len(s.objects)-i/4*INSTR_GROUP
		n := min(end,INSTR_GROUP)
		if len(raw)!=n*size_of(Instr_Object) { return false }
		group: [INSTR_GROUP]Instr_Object
		mem.copy(&group,raw_data(raw),len(raw))
		for &o,j in group[:n] {
			slot := end-j-1
			if o.id!=s.objects[slot].id || o.kind!=s.objects[slot].kind { return false }
			if o.page!=0 { o.page = after.pages+1-o.page }
			s.objects[slot] = o
			art_changed_slot(s,slot)
		}
	}
	s.board.dirty,s.usage.mapped = true,false
	return true
}
