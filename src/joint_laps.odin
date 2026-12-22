package main

import "core:slice"

// A notch has two facing cheeks. A rib seated against the end of
// that notch can have just one bearing shoulder. Both have two skins.
Lap_Seat :: struct {
	face: u32,
	center: Vec3_f64,
	cheek, skin: [2]u32,
	cheeks: int,
}

lap_seat :: proc(job: ^Joint_Job, id: u32) -> (s: Lap_Seat, ok: bool) {
	m := job.model
	f := m.faces[id]
	if f.surface_type != 0 || f.loop_count != 1 { return }
	lp := m.loops[f.loop_start]
	if lp.coedge_count != 4 { return }
	edges := m.coedges[lp.coedge_start:][:4]
	s.face = id
	for ce in edges {
		e := m.edges[ce.edge_id]
		if e.curve_type != 0 { return }
		s.center += (e.p0+e.p1)*0.125
	}
	outer := 0
	for ce in edges {
		adj,valid := joint_other(job,ce.edge_id,id)
		if !valid { return }
		n := m.faces[adj].normal
		// The free side of a shouldered rib may slope away just beyond
		// the plate. It is not a bearing face.
		tilt := dot64(n,f.normal)
		if tilt>JOINT_EPS { continue }
		if tilt< -JOINT_EPS { return }
		e := m.edges[ce.edge_id]
		d := dot64(e.p0-s.center,n)
		if d < -JOINT_EPS && s.cheeks < 2 {
			s.cheek[s.cheeks] = adj
			s.cheeks += 1
		} else if d > JOINT_EPS && outer < 2 {
			s.skin[outer] = adj
			outer += 1
		} else { return }
	}
	ok = outer==2 && s.cheeks>0 &&
	     (s.cheeks==1 || dot64(m.faces[s.cheek[0]].normal,m.faces[s.cheek[1]].normal) < -JOINT_COS) &&
	     dot64(m.faces[s.skin[0]].normal,m.faces[s.skin[1]].normal) < -JOINT_COS &&
	     abs(dot64(m.faces[s.cheek[0]].normal,m.faces[s.skin[0]].normal)) < JOINT_EPS
	return
}

// Split at trim vertices so even a narrow cutout interrupts the contact.
// Use the shortest continuous run from the seat across each strip.
lap_depth :: proc(m: ^BRP0_Model,face: BRP0_Face,start,across,along: Vec3_f64,width: f64,
                  levels,hits: ^[dynamic]f64) -> f64 {
	clear(levels)
	append(levels,0,width)
	for lp in m.loops[face.loop_start:][:face.loop_count] {
		for ce in m.coedges[lp.coedge_start:][:lp.coedge_count] {
			e := m.edges[ce.edge_id]
			steps := e.curve_type==0 ? 1 : 16
			for k in 0..=steps {
				h := dot64(brep_eval_edge(m,e,f64(k)/f64(steps))-start,across)
				if h>0 && h<width { append(levels,h) }
			}
		}
	}
	slice.sort(levels[:])
	depth := max(f64)
	for hi,i in levels[1:] {
		lo := levels[i]
		if hi-lo <= JOINT_EPS { continue }
		inset := min(JOINT_EPS*0.1,(hi-lo)*0.25)
		for h in ([3]f64{lo+inset,(hi+lo)*0.5,hi-inset}) {
			notch_sections(m,face,start+across*h,along,across,hits)
			end := f64(0)
			for k:=0; k+1<len(hits); k+=2 {
				if hits[k]<=JOINT_EPS && hits[k+1]>JOINT_EPS { end = hits[k+1]; break }
			}
			if end==0 { return 0 }
			depth = min(depth,end)
		}
	}
	return depth==max(f64) ? 0 : depth
}

// The common seat is the intersection of the two stock thicknesses. On
// either side, the cheek bears against only the material of the other sheet
// connected to that seat, even if the slot extends considerably farther.
lap_match :: proc(job: ^Joint_Job,pair: Joint_Pair,a,b: Lap_Seat) -> (j: Joint,ok: bool) {
	m := job.model
	// At least one side must capture the other between opposed walls.
	if a.cheeks+b.cheeks < 3 { return }
	axis := m.faces[a.face].normal
	delta := b.center-a.center
	if dot64(axis,m.faces[b.face].normal) > -JOINT_COS || abs(dot64(delta,axis)) > JOINT_EPS ||
	   length64(delta) > job.result.clearance+JOINT_EPS { return }
	u := m.faces[a.skin[0]].normal
	v := cross64(axis,u)
	if abs(dot64(v,m.faces[b.skin[0]].normal)) < JOINT_COS { return }
	j = Joint{tab=pair.tab,slot=pair.slot,tip=a.face,mouth=m.faces[b.face].loop_start,
	          kind=.cross_lap,axis=axis,center=a.center}
	for s,k in ([2]Lap_Seat{a,b}) {
		front,back := m.faces[s.skin[0]],m.faces[s.skin[1]]
		j.size[k] = dot64(front.origin-back.origin,front.normal)
		if j.size[k] <= JOINT_EPS { return }
		j.center += front.normal*dot64((front.origin+back.origin)*0.5-j.center,front.normal)
	}
	j.opening = j.size
	levels := make([dynamic]f64,context.temp_allocator)
	hits := make([dynamic]f64,context.temp_allocator)
	for s,k in ([2]Lap_Seat{a,b}) {
		other := k==0 ? b : a
		along := k==0 ? axis : -axis
		across := k==0 ? u : v
		width := j.size[k]
		for i in 0..<s.cheeks {
			wall := s.cheek[i]
			w := m.faces[wall]
			skin := other.skin[0]
			if dot64(w.normal,m.faces[skin].normal)>0 { skin = other.skin[1] }
			f := m.faces[skin]
			if dot64(w.normal,f.normal) > -JOINT_COS { return }
			gap := dot64(f.origin-w.origin,w.normal)
			if gap < -JOINT_EPS || gap > job.result.clearance+1e-9 { return }
			j.opening[1-k] += gap
			mid := j.center + f.normal*dot64(f.origin-j.center,f.normal)
			start := mid-across*(width*0.5)
			depth := min(lap_depth(m,w,start,across,along,width,&levels,&hits),
			             lap_depth(m,f,start,across,along,width,&levels,&hits))
			if depth <= JOINT_EPS { return }
			ct := Joint_Contact{tab=wall,slot=skin,origin=start,across=across,width=width,depth=depth,area=width*depth,gap=gap}
			if k==1 {
				ct.tab,ct.slot = skin,wall
				ct.origin -= axis*depth
			}
			j.contacts[j.count] = ct
			j.count += 1
			j.engagement = max(j.engagement,depth)
		}
	}
	j.contacts[j.count] = Joint_Contact{tab=a.face,slot=b.face,origin=j.center-(u*j.size[0]+v*j.size[1])*0.5,
	                                    across=u,width=j.size[0],depth=j.size[1],area=j.size[0]*j.size[1]}
	j.count += 1
	return j,true
}
