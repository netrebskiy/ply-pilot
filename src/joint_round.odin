package main

import "core:math"

// A foot on the edge of a panel can have just one rounded corner.
// Follow its quarter cylinder to the straight bearing wall. The opposite
// edge of the flat tip may continue all the way up an open arch.
joint_fillet_wall :: proc(job: ^Joint_Job, cap,edge: u32) -> (wall: u32, radius: f64, ok: bool) {
	m := job.model
	id,cylinder := joint_other(job,edge,cap,.Cylinder)
	if !cylinder { return }
	f := m.faces[id]
	if f.loop_count!=1 { return }
	lp := m.loops[f.loop_start]
	if lp.coedge_count!=4 { return }
	axis := m.faces[cap].normal
	line := m.edges[edge]
	arcs := 0
	delta: Vec3_f64
	for ce in m.coedges[lp.coedge_start:][:lp.coedge_count] {
		if ce.edge_id==edge { continue }
		e := m.edges[ce.edge_id]
		if Curve_Type(e.curve_type)==.Arc {
			if e.radius<=JOINT_EPS || abs(abs(e.end_angle-e.start_angle)-math.PI/2)>1e-6 { return }
			if arcs>0 && abs(e.radius-radius)>JOINT_EPS { return }
			radius = e.radius
			arcs += 1
			continue
		}
		if e.curve_type!=0 { return }
		delta = (e.p0+e.p1-line.p0-line.p1)*0.5
		valid: bool
		wall,valid = joint_other(job,ce.edge_id,id)
		if !valid || abs(dot64(m.faces[wall].normal,axis))>0.001746 { return }
	}
	if arcs!=2 { return }
	n := m.faces[wall].normal
	offset := n*radius-axis*radius
	return wall,radius,length64(delta-offset)<=JOINT_EPS
}

// The end of the straight shank is the line between the two tangencies.
// Beyond it the nose may be a semicircle or two fillets with a flat between
// them. Only the straight shank can bear against all four through-hole walls.
joint_arc_run :: proc(m: ^BRP0_Model,edges: []BRP0_CoEdge,start: int) -> (end: int,sweep: f64) {
	n := len(edges)
	first := m.edges[edges[start%n].edge_id]
	end = start
	for ; end<start+n; end+=1 {
		arc := m.edges[edges[end%n].edge_id]
		if Curve_Type(arc.curve_type)!=.Arc || length64(arc.p0-first.p0)>JOINT_EPS || abs(arc.radius-first.radius)>JOINT_EPS { break }
		sweep += abs(arc.end_angle-arc.start_angle)
	}
	return
}

joint_round_tips :: proc(job: ^Joint_Job,id: u32,out: ^[dynamic]Joint_Tip) {
	m := job.model
	f := m.faces[id]
	if f.surface_type!=0 { return }
	for lp in m.loops[f.loop_start:][:f.loop_count] {
		if lp.is_outer==0 || lp.coedge_count<6 { continue }
		edges := m.coedges[lp.coedge_start:][:lp.coedge_count]
		n := len(edges)
		for ce,i in edges {
			e := m.edges[ce.edge_id]
			if Curve_Type(e.curve_type)!=.Arc || e.radius<=JOINT_EPS { continue }
			if m.edges[edges[(i+n-1)%n].edge_id].curve_type!=0 { continue }
			end,sweep := joint_arc_run(m,edges,i)
			flat := -1
			if abs(sweep-math.PI/2)<=1e-6 {
				flat = end
				if m.edges[edges[flat%n].edge_id].curve_type!=0 { continue }
				end,sweep = joint_arc_run(m,edges,flat+1)
				if abs(sweep-math.PI/2)>1e-6 { continue }
			} else if abs(sweep-math.PI)>1e-6 { continue }
			if end-i+4>n { continue }
			if t,ok := joint_round_shank(job,id,edges,i,end,flat); ok { append(out,t) }
		}
	}
}

joint_round_shank :: proc(job: ^Joint_Job,id: u32,edges: []BRP0_CoEdge,i,end,flat: int) -> (t: Joint_Tip,ok: bool) {
	m := job.model
	f := m.faces[id]
	n := len(edges)
	first,last := m.edges[edges[i].edge_id],m.edges[edges[(end-1)%n].edge_id]
	if abs(first.radius-last.radius)>JOINT_EPS { return }
	mid := (first.p0+last.p0)*0.5
	half := first.radius+length64(first.p0-last.p0)*0.5
	t.id,t.rounded = id,true
	t.wall[2] = id
	for j,k in ([2]int{i+n-1,end}) {
		ce := edges[j%n]
		e := m.edges[ce.edge_id]
		side,valid := joint_other(job,ce.edge_id,id)
		if !valid || e.curve_type!=0 { return }
		w := m.faces[side]
		t.wall[k] = side
		t.half[k] = half
		tangent,root := e.p0,e.p1
		if ce.is_opposed_to_edge!=0 { tangent,root = root,tangent }
		if k==0 { tangent,root = root,tangent }
		if length64(tangent-mid-w.normal*half)>JOINT_EPS { return }
		axis,good := normalize64(tangent-root)
		if !good || abs(dot64(axis,w.normal))>JOINT_EPS { return }
		if k==0 {
			t.axis,t.length = axis,length64(tangent-root)
		} else if length64(tangent-root-t.axis*t.length)>JOINT_EPS ||
		          dot64(w.normal,m.faces[t.wall[0]].normal)>-JOINT_COS { return }
		shoulder := k==0 ? (i+n-2)%n : (end+1)%n
		back,found := joint_other(job,edges[shoulder].edge_id,id)
		if !found || dot64(m.faces[back].normal,t.axis)<JOINT_COS { return }
		// Follow both straight sides to the same opposite skin. Process
		// the lower face index once to avoid counting the reverse outline.
		opposite := id
		if w.loop_count!=1 { return }
		lp := m.loops[w.loop_start]
		for co in m.coedges[lp.coedge_start:][:lp.coedge_count] {
			adj,planar := joint_other(job,co.edge_id,side)
			if planar && dot64(m.faces[adj].normal,f.normal)<-JOINT_COS { opposite = adj; break }
		}
		if opposite<=id || k==1 && t.wall[3]!=opposite { return }
		t.wall[3] = opposite
	}
	// Reject inward arcs and a bridge that is not tangent to both fillets.
	for arc in ([2]BRP0_Edge{first,last}) {
		if dot64(brep_eval_edge(m,arc,0.5)-arc.p0,t.axis)<=0 { return }
	}
	if flat>=0 {
		ce := edges[flat%n]
		e := m.edges[ce.edge_id]
		a,b := e.p0,e.p1
		if ce.is_opposed_to_edge!=0 { a,b = b,a }
		if length64(a-first.p0-t.axis*first.radius)>JOINT_EPS ||
		   length64(b-last.p0-t.axis*last.radius)>JOINT_EPS { return }
		// Transfer the confirmed crown to the cut projection just like a
		// square tip. The broad skin can contain several distinct tabs.
		if crown,planar := joint_other(job,ce.edge_id,id); planar { t.id = crown }
	}
	h := dot64(mid-m.faces[t.wall[3]].origin,f.normal)*0.5
	if h<=JOINT_EPS { return }
	t.half[2],t.half[3] = h,h
	t.center = mid-f.normal*h
	return t,true
}
