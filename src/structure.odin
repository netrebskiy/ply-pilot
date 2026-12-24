package main

import "core:mem"
import "core:strings"
import "core:fmt"
import "core:slice"

Structural_Role :: enum {Tab, Slot, Notch, Seat, Guide, Bore}
Structural_Part :: struct {
	flat_id, body: u32,
	features, incident: []int,
}
Structural_Endpoint :: struct {
	owner: int,
	role: Structural_Role,
	feature: u32,
}
Structural_Connection :: struct {
	a,b,result,pair: int,
	directed: bool,
}
Structural_Pair :: struct { a,b: int, fits: []int }
Structure :: struct {
	parts: [dynamic]Structural_Part,
	endpoints: [dynamic]Structural_Endpoint,
	connections: [dynamic]Structural_Connection,
	pairs: [dynamic]Structural_Pair,
	unresolved: int,
}

assembly_results :: proc(app: ^App_State,snap: ^Render_Snapshot) -> ^Joint_Results {
	r := &app.instr.joints
	if !r.completed || snap!=nil && r.generation!=snap.generation { r = &app.tab_slots }
	if snap==nil || !r.completed || r.scoped || r.generation!=snap.generation || r.clearance!=JOINT_DEFAULT_CLEARANCE { return nil }
	return r
}

structure_other :: proc(s: ^Structure,fit,owner: int) -> Structural_Endpoint {
	c := s.connections[fit]
	return s.endpoints[s.endpoints[c.a].owner==owner ? c.b : c.a]
}

// All slices belong to the caller's arena. No pointers into detector or layout storage.
structure_build :: proc(vs: ^Vector_Space_State,snap: ^Render_Snapshot,r: ^Joint_Results,a: mem.Allocator) -> (s: Structure) {
	tmp := context.temp_allocator
	s.parts = make([dynamic]Structural_Part,a)
	s.endpoints = make([dynamic]Structural_Endpoint,a)
	s.connections = make([dynamic]Structural_Connection,a)
	s.pairs = make([dynamic]Structural_Pair,a)
	groups := make(map[u32]^Flat_Item,tmp)
	for &it in vs.items {
		if it.kind!=.Part || it.ephemeral { continue }
		key := component_key(&it)
		if old := groups[key]; old==nil || it.id<old.id { groups[key] = &it }
	}
	by_body := make(map[u32]^Flat_Item,tmp)
	by_comp := make(map[u32]^Flat_Item,tmp)
	used := make(map[u32]bool,tmp)
	owners := make(map[u32]int,tmp)
	if snap!=nil {
		m := &snap.model
		for _,it in groups {
			b,ci := it.source_body_id,it.source_comp_idx
			if it.stale || it.missing || it.detached || int(b)>=len(m.bodies) || (ci!=max(u32) && int(ci)>=len(m.components)) ||
			   m.bodies[b].component_idx!=ci || int(it.source_face_id)>=len(m.faces) ||
			   m.faces[it.source_face_id].body_id!=b && (ci==max(u32) || m.components[ci].flat_body_id!=m.faces[it.source_face_id].body_id) || proj_pool_slot(&vs.proj_pool,it.proj_id)<0 { continue }
			token := flat_item_token(vs,it)
			if token!="" && ci!=max(u32) && token!=brep_component_token(m,int(ci)) { continue }
			if b in by_body { by_body[b] = nil } else { by_body[b] = it }
			if token!="" && ci!=max(u32) {
				if ci in by_comp { by_comp[ci] = nil } else { by_comp[ci] = it }
			}
		}
		for body,i in m.bodies {
			id := u32(i)
			if brep_body_is_flat_only(m,id) { continue }
			it,exact := by_body[id]
			if !exact {
				it = by_comp[body.component_idx]
				if it==nil { continue }
				if !brep_body_is_flat_only(m,it.source_body_id) {
					if _,ok := marking_frame(m,id,it.source_body_id); !ok { continue }
				}
			}
			if it==nil { continue }
			used[it.id] = true
			owners[id] = len(s.parts)
			append(&s.parts,Structural_Part{flat_id=it.id,body=id})
		}
	}
	for &it in vs.items {
		if it.kind==.Part && !it.ephemeral && groups[component_key(&it)]==&it && !used[it.id] {
			append(&s.parts,Structural_Part{flat_id=it.id,body=max(u32)})
		}
	}
	if r==nil { return }
	end_ids := make(map[Structural_Endpoint]int,tmp)
	pair_ids := make(map[[2]int]int,tmp)
	for j,i in r.items {
		if j.status!=.confirmed || len(r.issues)>i && r.issues[i]!="" { continue }
		x,xok := owners[j.tab]
		y,yok := owners[j.slot]
		if !xok || !yok { s.unresolved += 1; continue }
		e := [2]Structural_Endpoint{{x,.Tab,j.tip},{y,.Slot,j.mouth}}
		#partial switch j.kind {
		case .open_slot: e[1].role = .Notch
		case .cross_lap: e[0].role,e[1].role = .Seat,.Seat
		case .guide: e[0].role,e[1].role = .Guide,.Guide
		case .bore: e[0].role,e[1].role = .Bore,.Bore
		}
		for end in e {
			if end not_in end_ids { end_ids[end] = len(s.endpoints); append(&s.endpoints,end) }
		}
		key := [2]int{min(x,y),max(x,y)}
		if key not_in pair_ids {
			pair_ids[key] = len(s.pairs)
			append(&s.pairs,Structural_Pair{a=key.x,b=key.y})
		}
		append(&s.connections,Structural_Connection{end_ids[e[0]],end_ids[e[1]],i,pair_ids[key],j.kind!=.cross_lap})
	}
	counts := make([]int,2*len(s.parts)+len(s.pairs),tmp)
	for e in s.endpoints { counts[2*e.owner] += 1 }
	for c in s.connections {
		counts[2*s.endpoints[c.a].owner+1] += 1
		counts[2*s.endpoints[c.b].owner+1] += 1
		counts[2*len(s.parts)+c.pair] += 1
	}
	ids := make([]int,len(s.endpoints)+3*len(s.connections),a)
	for &n,i in counts {
		row := ids[:n]
		ids = ids[n:]
		if i>=2*len(s.parts) { s.pairs[i-2*len(s.parts)].fits = row }
		else if i%2==0 { s.parts[i/2].features = row }
		else { s.parts[i/2].incident = row }
		n = 0
	}
	for e,i in s.endpoints { s.parts[e.owner].features[counts[2*e.owner]] = i; counts[2*e.owner] += 1 }
	for c,i in s.connections {
		for k in ([2]int{c.a,c.b}) {
			id := s.endpoints[k].owner
			s.parts[id].incident[counts[2*id+1]] = i
			counts[2*id+1] += 1
		}
		idx := 2*len(s.parts)+c.pair
		s.pairs[c.pair].fits[counts[idx]] = i
		counts[idx] += 1
	}
	return
}

structure_dump :: proc(sb: ^strings.Builder,s: Structure,r: ^Joint_Results) {
	strings.write_string(sb,"  \"structure\": {")
	fmt.sbprintf(sb,"\"unresolved\":%d,\"ambiguous\":%d,\"interference\":%d,\"parts\":[",s.unresolved,r.counts[1],r.counts[2])
	for p,i in s.parts {
		if i>0 { strings.write_byte(sb,',') }
		fmt.sbprintf(sb,"[%d,%d,%d]",p.body,p.flat_id,len(p.incident))
	}
	strings.write_string(sb,"],\"connections\":[")
	order := make([][5]u32,len(s.connections),context.temp_allocator)
	for c,i in s.connections {
		j := r.items[c.result]
		order[i] = {j.tab,j.tip,j.slot,j.mouth,u32(i)}
	}
	slice.sort_by(order,proc(a,b: [5]u32)->bool {
		for v,i in a { if v!=b[i] { return v<b[i] } }
		return false
	})
	for row,i in order {
		c := s.connections[row[4]]
		if i>0 { strings.write_byte(sb,',') }
		j := r.items[c.result]
		fmt.sbprintf(sb,"[%d,%d,%d,%d,\"%v\",%t]",j.tab,j.tip,j.slot,j.mouth,j.kind,c.directed)
	}
	strings.write_string(sb,"],\"excluded\":[")
	first := true
	for issue,i in r.issues {
		if issue=="" { continue }
		if !first { strings.write_byte(sb,',') }
		first = false
		j := r.items[i]
		fmt.sbprintf(sb,"[%d,%d,%d,%d,\"%s\"]",j.tab,j.tip,j.slot,j.mouth,issue)
	}
	strings.write_string(sb,"]},\n")
}
