package main

import "core:fmt"
import "core:math"
import "core:mem"
import "core:mem/virtual"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"

JOINT_EPS :: 0.001
JOINT_DEFAULT_CLEARANCE :: 0.25
JOINT_COS :: 0.9999984769132877 // cos(0.1 degrees)

Joint_Contact :: struct {
	tab, slot: u32,
	gap, area: f64,
}

Joint :: struct {
	tab, slot, tip, mouth: u32,
	center, axis: Vec3_f64,
	size, opening: [2]f64,
	engagement: f64,
	contacts: [4]Joint_Contact,
	count: int,
	kind: enum {through_slot, blind_slot, open_slot},
	status: enum {confirmed, ambiguous, interference},
}

Joint_Results :: struct {
	scoped: bool,
	valid: bool,
	generation: u64,
	clearance: f64,
	arena: virtual.Arena,
	items: []Joint,
	counts: [3]int,
}

joint_clear :: proc(r: ^Joint_Results) {
	if r.valid { arena_destroy(&r.arena) }
	r^ = {}
}

Joint_Pair :: struct { tab, slot: u32 }
Joint_Job :: struct {
	snap: ^Render_Snapshot,
	view: BRP0_Model,
	receivers, mates: []bool,
	flat_ids: []u32,
	has_flat_scope: bool,
	slot_count: int,
	classify: bool,
	model: ^BRP0_Model,
	result: ^Joint_Results,
	adjacent: [][2]u32,
	tips: [][dynamic]Joint_Tip,
	pairs: [dynamic]Joint_Pair,
	local: [MAX_LANES][dynamic]Joint,
}

joint_other :: proc(job: ^Joint_Job, edge, face: u32) -> (u32, bool) {
	a := job.adjacent[edge]
	if a[0] == 0 || a[1] == 0 || a[0] == a[1] { return 0, false }
	other := (a[0] == face+1 ? a[1] : a[0])-1
	f := job.model.faces[other]
	return other, f.body_id == job.model.faces[face].body_id && f.surface_type == u32(Surface_Type.Plane)
}

Joint_Tip :: struct {
	id: u32,
	center, axis: Vec3_f64,
	wall: [4]u32,
	setback: [4]f64,
	half: [4]f64,
	length: f64,
}

// A rectangular end cap with at least one step back to a parallel shoulder.
// Each wall is keyed by its outward direction, independent of coedge order.
joint_tip :: proc(job: ^Joint_Job, id: u32) -> (t: Joint_Tip, ok: bool) {
	m := job.model
	f := m.faces[id]
	if f.surface_type != 0 || f.loop_count != 1 { return }
	lp := m.loops[f.loop_start]
	if lp.coedge_count < 4 { return }
	t.id, t.axis = id, f.normal
	n := 0
	for ce in m.coedges[lp.coedge_start:][:lp.coedge_count] {
		e := m.edges[ce.edge_id]
		if Curve_Type(e.curve_type) != .Line { return }
		side, found := joint_other(job, ce.edge_id, id)
		if !found { return }
		w := m.faces[side]
		setback := f64(0)
		if abs(dot64(w.normal, t.axis)) > 0.001746 {
			// A bevel at the tip can end above the straight mating wall.
			if dot64(w.normal,t.axis) <= 0 || w.loop_count != 1 { return }
			dir, valid := normalize64(e.p1-e.p0)
			if !valid { return }
			bevel := m.loops[w.loop_start]
			for bc in m.coedges[bevel.coedge_start:][:bevel.coedge_count] {
				be := m.edges[bc.edge_id]
				if be.curve_type != 0 { continue }
				d := dot64(e.p0-be.p0,t.axis)
				if d <= JOINT_EPS { continue }
				along, good := normalize64(be.p1-be.p0)
				if !good || abs(dot64(dir,along)) < JOINT_COS { continue }
				next, planar := joint_other(job,bc.edge_id,side)
				if !planar || abs(dot64(m.faces[next].normal,t.axis)) > 0.001746 { continue }
				side, w, setback = next, m.faces[next], d
				break
			}
			if setback == 0 { return }
		}
		duplicate := false
		for i in 0 ..< n {
			prev := m.faces[t.wall[i]]
			if dot64(prev.normal, w.normal) > JOINT_COS {
				if abs(dot64(prev.origin-w.origin, w.normal)) > JOINT_EPS { return }
				duplicate = true
			}
		}
		if duplicate { continue }
		if n == 4 { return }
		t.wall[n] = side
		t.setback[n] = setback
		n += 1
	}
	if n != 4 { return }
	t.center = f.origin
	for i in 0 ..< 2 {
		w := m.faces[t.wall[2*i]]
		if i == 1 && abs(dot64(w.normal, m.faces[t.wall[0]].normal)) > 0.001746 { return }
		for k in 2*i+1 ..< 4 {
			if dot64(w.normal, m.faces[t.wall[k]].normal) < -JOINT_COS {
				t.wall[2*i+1], t.wall[k] = t.wall[k], t.wall[2*i+1]
				t.setback[2*i+1], t.setback[k] = t.setback[k], t.setback[2*i+1]
				break
			}
		}
		v := m.faces[t.wall[2*i+1]]
		if dot64(w.normal, v.normal) > -JOINT_COS { return }
		h := dot64(w.origin-v.origin, w.normal)*0.5
		if h <= JOINT_EPS { return }
		t.half[2*i], t.half[2*i+1] = h, h
		t.center += w.normal*(dot64(w.origin-t.center, w.normal)-h)
	}
	for side in t.wall {
		w := m.faces[side]
		for loop in m.loops[w.loop_start:][:w.loop_count] {
			if loop.is_outer == 0 { continue }
			for ce in m.coedges[loop.coedge_start:][:loop.coedge_count] {
				adj, found := joint_other(job, ce.edge_id, side)
				if !found || adj == id || dot64(m.faces[adj].normal, t.axis) < JOINT_COS { continue }
				e := m.edges[ce.edge_id]
				if e.curve_type != 0 { continue }
				depth := dot64(t.center-e.p0, t.axis)
				if depth <= JOINT_EPS || abs(dot64(e.p1-e.p0, t.axis)) > JOINT_EPS { continue }
				u := cross64(t.axis, w.normal)
				a, b := dot64(e.p0-t.center, u), dot64(e.p1-t.center, u)
				if min(a,b) > JOINT_EPS || max(a,b) < -JOINT_EPS { continue }
				if t.length == 0 || depth < t.length { t.length = depth }
			}
		}
	}
	ok = t.length > JOINT_EPS
	return
}

// Trace from a straight mouth edge down its planar wall to the opposite
// boundary. A floor faces back towards the tab, an exit faces away.
joint_wall :: proc(job: ^Joint_Job, side: u32, edge: BRP0_Edge, axis, u, center: Vec3_f64, half: f64) -> (depth, left, right: f64, blind: bool) {
	m := job.model
	w := m.faces[side]
	if w.loop_count != 1 { return }
	lp := m.loops[w.loop_start]
	a, b := dot64(edge.p0-center,u), dot64(edge.p1-center,u)
	for ce in m.coedges[lp.coedge_start:][:lp.coedge_count] {
		e := m.edges[ce.edge_id]
		if e.curve_type != 0 { continue }
		d := dot64(e.p0-edge.p0, axis)
		if d <= JOINT_EPS || abs(dot64(e.p1-e.p0, axis)) > JOINT_EPS { continue }
		c, v := dot64(e.p0-center,u), dot64(e.p1-center,u)
		lo, hi := max(-half,min(a,b),min(c,v)), min(half,max(a,b),max(c,v))
		if hi-lo <= JOINT_EPS || (depth > 0 && depth <= d) { continue }
		adj, ok := joint_other(job, ce.edge_id, side)
		if !ok { continue }
		s := dot64(m.faces[adj].normal, axis)
		if abs(s) < JOINT_COS { continue }
		depth, left, right, blind = d, lo, hi, s < 0
	}
	return
}

// A single clamped, equal-weight cubic span is a Bezier. With monotone y
// and x inside the strip, only the two horizontal clip planes can cut it.
joint_cubic_area :: proc(m: ^BRP0_Model, e: BRP0_Edge, origin, u, axis: Vec3_f64, width, height: f64) -> (f64,bool) {
	if e.nurbs_degree != 3 || e.nurbs_ctrl_count != 4 || e.nurbs_knot_count != 8 { return 0,false }
	k := m.nurbs_knots[e.nurbs_knot_start:][:8]
	if k[3] >= k[4] { return 0,false }
	ctrl := m.nurbs_ctrls[e.nurbs_ctrl_start:][:4]
	p: [4]Vec2_f64
	for c,i in ctrl {
		if k[i] != k[0] || k[i+4] != k[4] || c.weight != ctrl[0].weight { return 0,false }
		d := c.pos-origin
		p[i] = {dot64(d,u),dot64(d,axis)}
		if p[i].x < -1e-9 || p[i].x > width+1e-9 { return 0,false }
	}
	curve := Draw_Curve{kind=.Cubic,a=p[0],u=p[1],v=p[2],b=p[3]}
	sign := f64(1)
	if curve.a.y > curve.b.y { curve = draw_reverse(curve); sign = -1 }
	if curve.a.y > curve.u.y || curve.u.y > curve.v.y || curve.v.y > curve.b.y { return 0,false }
	ts := [2]f64{0,1}
	for y,i in ([2]f64{0,height}) {
		if y <= curve.a.y || y >= curve.b.y { continue }
		lo,hi := 0.0,1.0
		for _ in 0 ..< 52 {
			mid := (lo+hi)*0.5
			if draw_eval(curve,mid).y < y { lo = mid } else { hi = mid }
		}
		ts[i] = (lo+hi)*0.5
	}
	c := draw_sub(curve,ts[0],ts[1])
	// Chord trapezoid plus the signed area between the chord and curve.
	return sign*0.5*((c.a.x+c.b.x)*(c.b.y-c.a.y)+draw_area2([]Draw_Curve{c})),true
}

// Integrate x dy around the tab boundary clipped to the wall rectangle.
// Clip y first. The mean of clamp(x,0,width) along a line is the area
// under a ramp plus its constant tail, divided by the x interval.
joint_patch_area :: proc(m: ^BRP0_Model, face: u32, origin, u, axis: Vec3_f64, width, height: f64) -> (area: f64, exact: bool) {
	f := m.faces[face]
	for lp in m.loops[f.loop_start:][:f.loop_count] {
		sum := f64(0)
		for ce in m.coedges[lp.coedge_start:][:lp.coedge_count] {
			e := m.edges[ce.edge_id]
			a, b := e.p0-origin,e.p1-origin
			if e.curve_type != 0 {
				// A remote curve wholly outside one clip plane contributes
				// exactly the same integral as its chord.
				box: BBox2_f64
				init := false
				if Curve_Type(e.curve_type) == .Nurbs {
					// Positive rational weights keep the curve in the control hull.
					if e.nurbs_ctrl_count == 0 { return 0,false }
					for c in m.nurbs_ctrls[e.nurbs_ctrl_start:][:e.nurbs_ctrl_count] {
						if !(c.weight > 0) { return 0,false }
						p := c.pos-origin
						bbox2_expand_point(&box,{dot64(p,u),dot64(p,axis)},&init)
					}
				} else {
					r := max(e.radius,e.minor_radius)
					x,y := dot64(a,u),dot64(a,axis)
					if y+r <= 0 || y-r >= height || x+r <= 0 { continue }
					box.min,box.max = {x-r,y-r},{x+r,y+r}
					if Curve_Type(e.curve_type) == .Arc && x-r < width {
						// Cardinal extrema require a circular projection in this frame.
						if abs(dot64(u,u)-1) > 1e-12 || abs(dot64(e.p1,u)) > 1e-10 || abs(dot64(e.p1,axis)) > 1e-10 { return 0,false }
						start := brep_eval_edge(m,e,0)-e.p0
						end := brep_eval_edge(m,e,1)-e.p0
						a0 := math.atan2(dot64(start,axis),dot64(start,u))
						a1 := math.atan2(dot64(end,axis),dot64(end,u))
						ccw := dot64(e.p1,cross64(u,axis))*(e.end_angle-e.start_angle) > 0
						bbox2_expand_arc(&box,{x,y},e.radius,a0,a1,ccw,&init)
					}
				}
				if box.max.y <= 0 || box.min.y >= height || box.max.x <= 0 { continue }
				if box.min.x < width {
					if Curve_Type(e.curve_type) != .Nurbs { return 0,false }
					part,ok := joint_cubic_area(m,e,origin,u,axis,width,height)
					if !ok { return 0,false }
					sum += ce.is_opposed_to_edge != 0 ? -part : part
					continue
				}
				a,b = brep_eval_edge(m,e,0)-origin,brep_eval_edge(m,e,1)-origin
			}
			if ce.is_opposed_to_edge != 0 { a,b = b,a }
			y0,y1 := dot64(a,axis),dot64(b,axis)
			lo,hi := max(0,min(y0,y1)),min(height,max(y0,y1))
			if hi <= lo { continue }
			x := dot64(a,u)
			slope := dot64(b-a,u)/(y1-y0)
			l,r := x+slope*(lo-y0),x+slope*(hi-y0)
			if r < l { l,r = r,l }
			mean := clamp(l,0,width)
			if r-l > 1e-10 {
				p,q := clamp(l,0,width),clamp(r,0,width)
				mean = ((q-p)*(q+p)*0.5+width*max(0,r-max(width,l)))/(r-l)
			}
			sum += mean*(y1 > y0 ? hi-lo : lo-hi)
		}
		area += lp.is_outer != 0 ? abs(sum) : -abs(sum)
	}
	return area,true
}

joint_match :: proc(job: ^Joint_Job, pair: Joint_Pair, t: Joint_Tip, lid: u32) -> (j: Joint, ok: bool) {
	m := job.model
	lp := m.loops[lid]
	f := m.faces[lp.face_id]
	entry := dot64(t.center-f.origin,t.axis)
	if entry <= JOINT_EPS || entry > t.length+JOINT_EPS { return }
	j.tab, j.slot, j.tip, j.mouth = pair.tab, pair.slot, t.id, lid
	j.axis, j.engagement = t.axis, entry
	j.size = {2*t.half[0],2*t.half[2]}
	j.opening = j.size
	hit: [4]bool
	bounded: [4]bool
	offsets := [4]f64{max(f64),max(f64),max(f64),max(f64)}
	gaps: [4]f64
	areas: [4]f64
	ids: [4]u32
	blind_count := 0
	interference, uncertain := false, false
	for ce in m.coedges[lp.coedge_start:][:lp.coedge_count] {
		e := m.edges[ce.edge_id]
		if e.curve_type != 0 { continue }
		side, found := joint_other(job, ce.edge_id, lp.face_id)
		if !found { continue }
		w := m.faces[side]
		for tab, i in t.wall {
			n := m.faces[tab].normal
			if dot64(n,w.normal) > -JOINT_COS { continue }
			gap := dot64(e.p0-t.center,n)-t.half[i]
			// A wall deep inside the tab is not a near-contact candidate.
			if gap < -min(t.half[i],max(JOINT_EPS,job.result.clearance))-1e-9 { continue }
			u := cross64(t.axis,n)
			depth, left, right, blind := joint_wall(job, side, e, t.axis, u, t.center, t.half[i ~ 2])
			if depth == 0 { continue }
			bounded[i] = true
			offsets[i] = min(offsets[i],gap)
			engaged := min(entry-t.setback[i],depth)
			if engaged <= JOINT_EPS { continue }
			// Bound separation at both ends and across the engaged depth.
			dg := dot64(e.p1-e.p0,n)
			dz := -dot64(w.normal,t.axis)*engaged/dot64(w.normal,n)
			if gap+max(dg,0)+max(dz,0) > job.result.clearance+1e-9 { continue }
			origin := t.center-t.axis*entry+u*left
			area, exact := joint_patch_area(m,tab,origin,u,t.axis,right-left,engaged)
			if !exact { uncertain = true; continue }
			if area <= JOINT_EPS*JOINT_EPS { continue }
			if gap+min(dg,0)+min(dz,0) < -JOINT_EPS || (blind && entry > depth+JOINT_EPS) { interference = true }
			if hit[i] {
				if abs(gaps[i]-gap) > JOINT_EPS { uncertain = true; continue }
			} else {
				hit[i], gaps[i], ids[i] = true, gap, side
				if blind { blind_count += 1 }
			}
			areas[i] += area
			j.engagement = min(j.engagement,depth)
		}
	}
	for matched, i in hit {
		if bounded[i] { j.opening[i/2] += offsets[i] }
		if !matched { continue }
		j.contacts[j.count] = {t.wall[i],ids[i],gaps[i],areas[i]}
		j.count += 1
	}
	if j.count < 2 { return }
	for i in 0 ..< 2 {
		if !bounded[2*i] || !bounded[2*i+1] { j.opening[i] = 0 }
	}
	if lp.is_outer != 0 {
		j.kind = .open_slot
		// An outer boundary must turn back around the tab.
		if !(hit[0] && hit[1] || hit[2] && hit[3]) { return }
		if bounded[0] && bounded[1] {
			if bounded[2] == bounded[3] { uncertain = true }
			j.opening[1] = 0
		} else {
			if bounded[0] == bounded[1] { uncertain = true }
			j.opening[0] = 0
		}
	} else if blind_count > 0 {
		j.kind = .blind_slot
	}
	if blind_count != 0 && blind_count != j.count { uncertain = true }
	if lp.is_outer == 0 {
		for bound in bounded { if !bound { uncertain = true } }
	}
	if uncertain { j.status = .ambiguous }
	if interference { j.status = .interference }
	j.center = t.center-t.axis*(entry-j.engagement*0.5)
	if j.size[1] > j.size[0] {
		j.size[0], j.size[1] = j.size[1], j.size[0]
		j.opening[0], j.opening[1] = j.opening[1], j.opening[0]
	}
	ok = true
	return
}

// A long tab can neck down or step sideways before it passes through a
// panel. Recover its actual cross-section only when both contacting faces
// share the same two side walls throughout the entire engagement.
joint_section :: proc(job: ^Joint_Job, tip: Joint_Tip, j: Joint) -> (t: Joint_Tip, ok: bool) {
	m := job.model
	if j.count != 2 || j.kind != .open_slot || j.status != .ambiguous { return }
	if dot64(tip.center-j.center,tip.axis) <= j.engagement*0.5+JOINT_EPS { return }
	matched := j.contacts[0].tab == tip.wall[0] ? 0 : 2
	if j.contacts[0].tab != tip.wall[matched] || j.contacts[1].tab != tip.wall[matched+1] { return }
	base := 2-matched
	n := m.faces[tip.wall[base]].normal
	t = tip
	for k in 0 ..< 2 {
		id := j.contacts[k].tab
		f := m.faces[id]
		sides: [2]u32
		for lp in m.loops[f.loop_start:][:f.loop_count] {
			if lp.is_outer == 0 { continue }
			for ce in m.coedges[lp.coedge_start:][:lp.coedge_count] {
				e := m.edges[ce.edge_id]
				if e.curve_type != 0 { continue }
				a,b := dot64(e.p0-j.center,t.axis),dot64(e.p1-j.center,t.axis)
				if min(a,b) > -j.engagement*0.5+JOINT_EPS || max(a,b) < j.engagement*0.5-JOINT_EPS { continue }
				adj, planar := joint_other(job,ce.edge_id,id)
				if !planar { continue }
				dir := dot64(m.faces[adj].normal,n)
				if abs(dir) < JOINT_COS || abs(dot64(e.p1-e.p0,n)) > JOINT_EPS { continue }
				i := dir > 0 ? 0 : 1
				if sides[i] != 0 && sides[i] != adj+1 { return }
				sides[i] = adj+1
			}
		}
		for side,i in sides {
			if side == 0 || (k == 1 && t.wall[base+i] != side-1) { return }
			t.wall[base+i],t.setback[base+i] = side-1,0
		}
	}
	hi := dot64(m.faces[t.wall[base]].origin-tip.center,n)
	lo := dot64(m.faces[t.wall[base+1]].origin-tip.center,n)
	if min(hi,tip.half[base])-max(lo,-tip.half[base]) <= JOINT_EPS { return }
	if t.wall == tip.wall { return }
	t.center += n*((lo+hi)*0.5)
	t.half[base],t.half[base+1] = (hi-lo)*0.5,(hi-lo)*0.5
	return t,true
}

joint_worker :: proc(data: rawptr) {
	job := cast(^Joint_Job)data
	m := job.model
	idx := lane_idx()
	// Build each body's candidate caps once, even on panels with many neighbors.
	first, last := lane_range(len(m.bodies))
	for bi in first ..< last {
		if job.mates != nil && !job.mates[bi] { continue }
		b := m.bodies[bi]
		if b.flags & BRP0_BODY_FLAG_SOLID == 0 || b.flags & (BRP0_BODY_FLAG_FLAT_ONLY|BRP0_BODY_FLAG_SURFACE) != 0 { continue }
		job.tips[bi] = make([dynamic]Joint_Tip, context.temp_allocator)
		for id in b.face_start ..< b.face_start+b.face_count {
			if t, ok := joint_tip(job,id); ok { append(&job.tips[bi],t) }
		}
	}
	lane_sync()
	out := &job.local[idx]
	out^ = make([dynamic]Joint, context.temp_allocator)
	start, end := lane_range(len(job.pairs))
	for pair in job.pairs[start:end] {
		b := m.bodies[pair.slot]
		for t in job.tips[pair.tab] {
			for f in m.faces[b.face_start:][:b.face_count] {
				if f.surface_type != 0 || dot64(f.normal,t.axis) > -JOINT_COS { continue }
				for lid in f.loop_start ..< f.loop_start+f.loop_count {
					if j, ok := joint_match(job,pair,t,lid); ok {
						if j.status == .ambiguous {
							if local, found := joint_section(job,t,j); found {
								if fit, valid := joint_match(job,pair,local,lid); valid && fit.count == 3 { j = fit }
							}
						}
						append(out,j)
					}
				}
			}
		}
	}
	lane_sync()
	if idx == 0 {
		total := 0
		for list in job.local { total += len(list) }
		alloc := job.classify ? context.temp_allocator : arena_allocator(&job.result.arena)
		job.result.items = make([]Joint,total,alloc)
	}
	lane_sync()
	offset := 0
	for i in 0 ..< idx { offset += len(job.local[i]) }
	copy(job.result.items[offset:],out[:])
	lane_sync()
	if idx == 0 {
		for j in job.result.items { job.result.counts[int(j.status)] += 1 }
	}
}

joint_prepare :: proc(job: ^Joint_Job) {
	m := job.model
	job.adjacent = make([][2]u32,len(m.edges),context.temp_allocator)
	job.tips = make([][dynamic]Joint_Tip,len(m.bodies),context.temp_allocator)
	for lp in m.loops {
		for ce in m.coedges[lp.coedge_start:][:lp.coedge_count] {
			a := &job.adjacent[ce.edge_id]
			if a[0] == 0 { a[0] = lp.face_id+1 }
			else if a[1] == 0 { a[1] = lp.face_id+1 }
			else { a[1] = a[0] }
		}
	}
	Entry :: struct { id: u32, x: f64 }
	order := make([dynamic]Entry,0,len(m.bodies),context.temp_allocator)
	for b, i in m.bodies {
		if b.flags & BRP0_BODY_FLAG_SOLID == 0 || b.flags & (BRP0_BODY_FLAG_FLAT_ONLY|BRP0_BODY_FLAG_SURFACE) != 0 { continue }
		append(&order,Entry{u32(i),b.bbox_min.x})
	}
	slice.sort_by(order[:],proc(a,b: Entry) -> bool { return a.x < b.x || a.x == b.x && a.id < b.id })
	job.pairs = make([dynamic]Joint_Pair,context.temp_allocator)
	for a, i in order {
		box := m.bodies[a.id]
		for b in order[i+1:] {
			if b.x > box.bbox_max.x+JOINT_EPS { break }
			other := m.bodies[b.id]
			if other.bbox_min.y > box.bbox_max.y+JOINT_EPS || other.bbox_max.y < box.bbox_min.y-JOINT_EPS ||
			   other.bbox_min.z > box.bbox_max.z+JOINT_EPS || other.bbox_max.z < box.bbox_min.z-JOINT_EPS { continue }
			if job.receivers == nil || job.receivers[b.id] {
				append(&job.pairs,Joint_Pair{a.id,b.id})
				if job.mates != nil { job.mates[a.id] = true }
			}
			if job.receivers == nil || job.receivers[a.id] {
				append(&job.pairs,Joint_Pair{b.id,a.id})
				if job.mates != nil { job.mates[b.id] = true }
			}
		}
	}
}

// The cut projection may use either side of the receiver. Follow the
// confirmed walls to the exit instead of comparing projected dimensions.
joint_mark_loop :: proc(m: ^BRP0_Model, lid: u32) {
	lp := m.loops[lid]
	if lp.is_outer != 0 { return }
	m.slot_loops[lid] = true
	f := m.faces[lp.face_id]
	b := m.bodies[f.body_id]
	if int(b.component_idx) >= len(m.components) { return }
	flat := m.components[b.component_idx].flat_body_id
	if flat == f.body_id || int(flat) >= len(m.bodies) { return }
	// Repeated occurrences of one component share a single flat projection.
	dst := m.bodies[flat]
	if dst.flags & BRP0_BODY_FLAG_FLAT_ONLY != 0 || dst.face_count != b.face_count || lp.face_id < b.face_start || lp.face_id-b.face_start >= b.face_count { return }
	df := m.faces[dst.face_start+(lp.face_id-b.face_start)]
	if df.loop_count != f.loop_count || lid < f.loop_start || lid-f.loop_start >= f.loop_count { return }
	other := df.loop_start+(lid-f.loop_start)
	if m.loops[other].is_outer == 0 && m.loops[other].coedge_count == lp.coedge_count { m.slot_loops[other] = true }
}

// A bent or stepped part may have no rectangular tip. Check the section of
// a single neighboring solid for overlapping wall spans or four connected corners.
joint_fills_opening :: proc(job: ^Joint_Job, tab: BRP0_Body, o,u,v,z: Vec3_f64, half: Vec2_f64, curved: bool) -> bool {
	m := job.model
	tol := job.result.clearance+1e-8
	for i in 0..<3 {
		r := abs(u[i])*half.x+abs(v[i])*half.y+tol
		if o[i] < tab.bbox_min[i]-r || o[i] > tab.bbox_max[i]+r { return false }
	}
	// A short tab may occupy only one end of a long opening. Track the
	// spans on opposing walls separately from the four-corner test.
	lo := [4]f64{max(f64),max(f64),max(f64),max(f64)}
	hi := -lo
	gaps := [4]f64{max(f64),max(f64),max(f64),max(f64)}
	duplicate := false
	corners: [4][2]u32
	contacts := u32(0)
	for f in m.faces[tab.face_start:][:tab.face_count] {
		for lp in m.loops[f.loop_start:][:f.loop_count] {
			for ce in m.coedges[lp.coedge_start:][:lp.coedge_count] {
				if ce.is_opposed_to_edge != 0 { continue }
				e := m.edges[ce.edge_id]
				if Curve_Type(e.curve_type) == .Circle { continue }
				a,b := brep_eval_edge(m,e,0)-o,brep_eval_edge(m,e,1)-o
				da,db := dot64(a,z),dot64(b,z)
				if min(da,db) >= -JOINT_EPS || max(da,db) <= JOINT_EPS { continue }
				p := a+(b-a)*(da/(da-db))
				if Curve_Type(e.curve_type) != .Line {
					t0,t1 := 0.0,1.0
					for _ in 0..<40 {
						t := (t0+t1)*0.5
						p = brep_eval_edge(m,e,t)-o
						if (dot64(p,z) < 0) == (da < 0) { t0 = t } else { t1 = t }
					}
				}
				x,y := dot64(p,u),dot64(p,v)
				dx,dy := half.x-abs(x),half.y-abs(y)
				faces := job.adjacent[ce.edge_id]
				if faces[0] == 0 || faces[1] == 0 || faces[0] == faces[1] { continue }
				for k in 0..<2 {
					d := k==0 ? dx : dy
					q := k==0 ? y : x
					h := k==0 ? half.y : half.x
					if abs(d) > tol || abs(q)>h*2 { continue }
					side := 2*k+((k==0 ? x : y)>0 ? 1 : 0)
					gaps[side] = min(gaps[side],d)
					lo[side] = min(lo[side],q)
					hi[side] = max(hi[side],q)
				}
				// A curved wall's midpoint can lie inside its end corners.
				if min(dx,dy) < -(curved ? tol : JOINT_EPS) || abs(x) < half.x*0.5 || abs(y) < half.y*0.5 { continue }
				side := (x > 0 ? 1 : 0) + (y > 0 ? 2 : 0)
				if corners[side][0] != 0 { duplicate = true }
				corners[side] = faces
				if abs(dx) <= tol { contacts |= x > 0 ? 1 : 2 }
				if abs(dy) <= tol { contacts |= y > 0 ? 4 : 8 }
			}
		}
	}
	for k in 0..<2 {
		i := 2*k
		// A shifted tab can overhang one wall, but must still fit the width.
		if gaps[i]+gaps[i+1] < -JOINT_EPS { continue }
		h := k==0 ? half.y : half.x
		span := min(h,hi[i],hi[i+1])-max(-h,lo[i],lo[i+1])
		if span >= max(JOINT_EPS,h*0.5) && (min(lo[i],lo[i+1]) >= -h-tol || max(hi[i],hi[i+1]) <= h+tol) { return true }
	}
	if duplicate || contacts == 0 || contacts & (contacts-1) == 0 { return false }
	for c,i in corners {
		if c[0] == 0 { return false }
		for axis in ([2]int{1,2}) {
			d := corners[i~axis]
			if c[0]!=d[0] && c[0]!=d[1] && c[1]!=d[0] && c[1]!=d[1] { return false }
		}
	}
	return true
}

// Recover a frame from the longest straight edge. This also handles
// collinear edge splits and the narrow stem of a T-shaped opening.
joint_frame :: proc(m: ^BRP0_Model, lp: BRP0_Loop) -> (o,u,v: Vec3_f64, half: Vec2_f64, ok: bool) {
	if lp.coedge_count < 4 || lp.coedge_count > 8 { return }
	es := m.coedges[lp.coedge_start:][:lp.coedge_count]
	longest := 0.0
	for ce in es {
		e := m.edges[ce.edge_id]
		if e.curve_type != 0 { return }
		if d := length64(e.p1-e.p0); d > longest {
			longest = d
			o,u = e.p0,(e.p1-e.p0)/d
		}
	}
	if longest <= JOINT_EPS { return }
	v = cross64(-m.faces[lp.face_id].normal,u)
	for ce in es {
		e := m.edges[ce.edge_id]
		p,q := e.p0-o,e.p1-o
		if abs(dot64(p-q,v)) > JOINT_EPS { continue }
		y := dot64(p,v)
		if abs(y) <= JOINT_EPS { continue }
		x0,x1 := dot64(p,u),dot64(q,u)
		a,b := max(0,min(x0,x1)),min(longest,max(x0,x1))
		if b-a < longest-JOINT_EPS { continue }
		o += u*((a+b)*0.5)+v*(y*0.5)
		half = {(b-a)*0.5,abs(y)*0.5}
		return o,u,v,half,true
	}
	return
}

joint_section_occupied :: proc(job: ^Joint_Job, bid: u32, o,u,v,z: Vec3_f64, half: Vec2_f64, depth: f64, curved: bool) -> bool {
	for pair in job.pairs {
		if pair.slot != bid { continue }
		b := job.model.bodies[pair.tab]
		for fraction in ([3]f64{0.5,0.05,0.95}) {
			if joint_fills_opening(job,b,o+z*(depth*fraction),u,v,z,half,curved) { return true }
		}
	}
	return false
}

// Intersect the trimmed CAD face with a line at a fixed height through the
// panel. Crossing pairs delimit material, including holes in the mating face.
notch_sections :: proc(m: ^BRP0_Model, face: BRP0_Face, p,y,z: Vec3_f64, hits: ^[dynamic]f64) {
	clear(hits)
	for lp in m.loops[face.loop_start:][:face.loop_count] {
		for ce in m.coedges[lp.coedge_start:][:lp.coedge_count] {
			e := m.edges[ce.edge_id]
			steps := e.curve_type==0 ? 1 : 16
			a := brep_eval_edge(m,e,0)-p
			for k in 1..=steps {
				b := brep_eval_edge(m,e,f64(k)/f64(steps))-p
				az,bz := dot64(a,z),dot64(b,z)
				if (az>0)!=(bz>0) {
					q := a+(b-a)*(az/(az-bz))
					if steps>1 {
						lo,hi := f64(k-1)/f64(steps),f64(k)/f64(steps)
						for _ in 0..<36 {
							t := (lo+hi)*0.5
							q = brep_eval_edge(m,e,t)-p
							if (dot64(q,z)>0)==(az>0) { lo=t } else { hi=t }
						}
					}
					append(hits,dot64(q,y))
				}
				a = b
			}
		}
	}
	// An odd crossing count means the export has a broken trim loop. Only
	// then use the planar face triangles for coverage. The fit planes and
	// clearances remain analytic. Interior triangle edges cancel in pairs.
	if len(hits)%2!=0 {
		clear(hits)
		indices := m.mesh_indices[face.mesh_index_start:][:face.mesh_index_count]
		for i:=0; i+2<len(indices); i+=3 {
			v := m.mesh_verts[indices[i+2]].pos
			a := Vec3_f64{f64(v.x),f64(v.y),f64(v.z)}-p
			for idx in indices[i:][:3] {
				w := m.mesh_verts[idx].pos
				b := Vec3_f64{f64(w.x),f64(w.y),f64(w.z)}-p
				az,bz := dot64(a,z),dot64(b,z)
				if (az>0)!=(bz>0) { append(hits,dot64(a+(b-a)*(az/(az-bz)),y)) }
				a = b
			}
		}
	}
	slice.sort(hits[:])
}

// Evaluate every bearing face at the same section. Independent contact
// areas can describe two fingers that never overlap, or just touch at a line.
notch_overlap :: proc(m: ^BRP0_Model, faces: []BRP0_Face, p,y,z: Vec3_f64, depth,thickness: f64, max_setback := max(f64)) -> bool {
	levels := make([dynamic]f64,context.temp_allocator)
	append(&levels,0,thickness)
	for f in faces {
		for lp in m.loops[f.loop_start:][:f.loop_count] {
			for ce in m.coedges[lp.coedge_start:][:lp.coedge_count] {
				e := m.edges[ce.edge_id]
				for t in ([2]f64{0,1}) {
					h := dot64(brep_eval_edge(m,e,t)-p,z)
					if h>0 && h<thickness { append(&levels,h) }
				}
			}
		}
	}
	slice.sort(levels[:])
	hits := make([dynamic]f64,context.temp_allocator)
	spans := make([dynamic]f64,context.temp_allocator)
	next := make([dynamic]f64,context.temp_allocator)
	for h,i in levels[1:] {
		if h-levels[i]<=JOINT_EPS { continue }
		o := p+z*((h+levels[i])*0.5)
		clear(&spans)
		append(&spans,0,depth)
		for f in faces {
			notch_sections(m,f,o,y,z,&hits)
			clear(&next)
			for j,k:=0,0; j+1<len(spans) && k+1<len(hits); {
				lo,hi := max(spans[j],hits[k]),min(spans[j+1],hits[k+1])
				if hi-lo>JOINT_EPS { append(&next,lo,hi) }
				if spans[j+1]<hits[k+1] { j+=2 } else { k+=2 }
			}
			spans,next = next,spans
			if len(spans)==0 { break }
		}
		if len(spans)==0 || spans[0]>max_setback+JOINT_EPS { continue }
		if max_setback==max(f64) { return true }
		// As for through slots, a broad end contact must cover at least
		// a quarter of the shared wall length to count as engagement.
		engaged := f64(0)
		for j:=0; j+1<len(spans); j+=2 { engaged += spans[j+1]-spans[j] }
		if engaged>=0.25*depth { return true }
	}
	return false
}

// A laminated insert can have two separate solids. Require an actual shared
// seam, with both outer walls and both seam faces overlapping in one patch.
notch_laminated :: proc(job: ^Joint_Job, receiver,mate: u32, left: BRP0_Face, a,b,x,y,z: Vec3_f64, depth,height,max_setback: f64) -> bool {
	m := job.model
	body := m.bodies[mate]
	for inner in m.faces[body.face_start:][:body.face_count] {
		if inner.surface_type!=0 || dot64(inner.normal,x)<JOINT_COS { continue }
		seam := dot64(inner.origin-a,x)
		if min(seam,length64(b-a)-seam)<=job.result.clearance+JOINT_EPS { continue }
		for pair in job.pairs {
			if pair.slot!=receiver || pair.tab==mate { continue }
			other := m.bodies[pair.tab]
			fs := m.faces[other.face_start:][:other.face_count]
			for join in fs {
				if join.surface_type!=0 || dot64(join.normal,x) > -JOINT_COS ||
				   abs(dot64(join.origin-inner.origin,x))>JOINT_EPS { continue }
				for right in fs {
					if right.surface_type!=0 || dot64(right.normal,x)<JOINT_COS { continue }
					gap := dot64(b-right.origin,x)
					if gap < -JOINT_EPS || gap>job.result.clearance+1e-9 { continue }
					if notch_overlap(m,[]BRP0_Face{left,inner,join,right},a,y,z,depth,height,max_setback) { return true }
				}
			}
		}
	}
	return false
}

// A crossing panel need not have a rectangular tab tip. Test the two
// receiver walls against finite contact patches on a solid or a bonded pair.
joint_check_notches :: proc(job: ^Joint_Job, lp: BRP0_Loop, thickness: f64, snap: ^Render_Snapshot = nil) {
	m := job.model
	f := m.faces[lp.face_id]
	es := m.coedges[lp.coedge_start:][:lp.coedge_count]
	n := len(es)
	if n<6 { return }
	// Face parameter normals may be reversed on mirrored components.
	area := f64(0)
	// Resolve direction from the shared vertex. On mirrored exports the
	// coedge flag alone can disagree with the loop's actual traversal.
	starts := make([]Vec3_f64,n,context.temp_allocator)
	for ce,i in es {
		e := m.edges[ce.edge_id]
		prev := m.edges[es[(i+n-1)%n].edge_id]
		a,b := brep_eval_edge(m,e,0),brep_eval_edge(m,e,1)
		c,d := brep_eval_edge(m,prev,0),brep_eval_edge(m,prev,1)
		if min(length64(a-c),length64(a-d))>min(length64(b-c),length64(b-d)) { a,b = b,a }
		starts[i] = a
		area += dot64(cross64(a-f.origin,b-f.origin),f.normal)
	}
	z := -f.normal
	if snap!=nil && thickness>0 {
		ci := m.bodies[f.body_id].component_idx
		if int(ci)<len(snap.comp_analysis) {
			ca := snap.comp_analysis[ci]
			opposite := lp.face_id==ca.default_front_face ? ca.default_back_face : ca.default_front_face
			if dot64(m.faces[opposite].origin-f.origin,z)<0 { z = -z }
		}
	}
	for ce,i in es {
		e := m.edges[ce.edge_id]
		if e.curve_type!=0 { continue }
		floor,ok := joint_other(job,ce.edge_id,lp.face_id)
		if !ok { continue }
		out := m.faces[floor].normal
		if abs(dot64(out,f.normal))>JOINT_EPS { continue }
		a,b := starts[i],e.p1
		if length64(a-e.p1)<length64(a-e.p0) { b = e.p0 }
		across,valid := normalize64(b-a)
		if !valid || length64(b-a)<=JOINT_EPS { continue }
		if dot64(cross64(across,out),f.normal)*area>0 { out = -out }
		lengths: [2]f64
		for step,k in ([2]int{-1,1}) {
			for h in 1..<n {
				j := (i+n+step*h)%n
				id := es[j].edge_id
				w := m.edges[id]
				if w.curve_type!=0 { break }
				side,found := joint_other(job,id,lp.face_id)
				if !found || abs(dot64(m.faces[side].normal,across))<JOINT_COS { break }
				v := w.p1-w.p0
				if length64(starts[j]-w.p1)<length64(starts[j]-w.p0) { v = -v }
				along := dot64(v,out)*f64(step)
				if along<=0 { break }
				lengths[k] += along
			}
		}
		depth := min(lengths[0],lengths[1])
		if depth<=JOINT_EPS { continue }
		actual := thickness
		if actual==0 {
			d,_,_,blind := joint_wall(job,floor,e,-f.normal,across,a,length64(b-a))
			if blind || d<=JOINT_EPS { continue }
			actual = d
		}
		for pair in job.pairs {
			if pair.slot!=f.body_id { continue }
			mate := m.bodies[pair.tab]
			faces := m.faces[mate.face_start:][:mate.face_count]
			max_setback := max(f64)
			// A crossing sheet bears against both walls on its broad sides.
			// A gap between neighbouring teeth instead matches their end faces.
			if snap!=nil && int(mate.component_idx)<len(snap.comp_analysis) {
				ca := snap.comp_analysis[mate.component_idx]
				if ca.lay_flattable {
					width := length64(b-a)
					// A shallow shoulder between two tabs also has two contacts.
					// A wider mate must engage beyond the receiver's panel depth.
					// Exclude short relief cuts at the ends of fingers.
					if depth<actual*0.25 { continue }
					l,r := m.faces[ca.default_back_face],m.faces[ca.default_front_face]
					// Side faces of a shallow crossing finger can match both
					// walls even when the sheet itself runs along the cut.
					if abs(dot64(l.normal,across))<0.95 && depth<=actual+JOINT_EPS &&
					   abs(lengths[0]-lengths[1])>JOINT_EPS && width>ca.thickness_mm+JOINT_EPS && width<=2*actual { continue }
					if abs(width-ca.thickness_mm)>2*job.result.clearance+JOINT_EPS {
						if depth<=actual+JOINT_EPS {
							// Full round ends or a short step opposite a full
							// wall distinguish a seat from repeated finger gaps.
							rounded := m.edges[es[(i+n-2)%n].edge_id].curve_type==1 && m.edges[es[(i+2)%n].edge_id].curve_type==1 &&
							           abs(dot64(starts[(i+n-1)%n]-starts[(i+n-2)%n],out))<=JOINT_EPS &&
							           abs(dot64(starts[(i+3)%n]-starts[(i+2)%n],out))<=JOINT_EPS
							stepped := depth<actual*0.5 && abs(max(lengths[0],lengths[1])-actual)<=JOINT_EPS
							if stepped {
								// Equal returns are the two walls of a single U.
								j := lengths[0]>lengths[1] ? (i+n-2)%n : (i+2)%n
								stepped = dot64(starts[j]-starts[(j+1)%n],across)>width+JOINT_EPS
							}
							if width<=2*actual || !(rounded || stepped) { continue }
						}
						// A broad end face merely crossing the mouth is not seated.
						max_setback = job.result.clearance
					}
					if l.body_id==pair.tab && r.body_id==pair.tab && abs(dot64(l.normal,across))>=0.95 {
						c := abs(dot64(l.normal,across))
						mid := (a+b+out*depth+z*actual)*0.5
						offset := abs(dot64(mid-(l.origin+r.origin)*0.5,l.normal))
						spread := (depth*abs(dot64(l.normal,out))+actual*abs(dot64(l.normal,z)))*0.5
						gap := (length64(b-a)*c-ca.thickness_mm)*0.5
						if gap-offset-spread >= -JOINT_EPS && gap+offset+spread<=job.result.clearance+1e-9 &&
						   notch_overlap(m,[]BRP0_Face{l,r},a,out,z,depth,actual) { m.notch_edges[ce.edge_id] = true; break }
					}
				}
			}
			for left in faces {
				if left.surface_type!=0 || dot64(left.normal,across) > -JOINT_COS { continue }
				gap := dot64(left.origin-a,left.normal)/dot64(left.normal,across)
				// A displaced panel in a deep, stepped seat must still
				// match the exact width and reach the closed end.
				displaced := abs(gap)>JOINT_EPS && abs(gap)<=actual/3 && depth>actual &&
				             abs(lengths[0]-lengths[1])>JOINT_EPS && abs(length64(b-a)-actual)<=JOINT_EPS &&
				             job.result.clearance>0 && snap!=nil
				outside := gap < -JOINT_EPS || gap>job.result.clearance+1e-9
				if outside && !displaced { continue }
				for right in faces {
					if right.surface_type!=0 || dot64(right.normal,across)<JOINT_COS { continue }
					other := dot64(b-right.origin,right.normal)/dot64(right.normal,across)
					if displaced && abs(gap+other)<=JOINT_EPS &&
					   notch_overlap(m,[]BRP0_Face{left,right},a,out,z,depth,actual,job.result.clearance) { m.notch_edges[ce.edge_id] = true; break }
					if outside { continue }
					if other < -JOINT_EPS || other>job.result.clearance+1e-9 { continue }
					if notch_overlap(m,[]BRP0_Face{left,right},a,out,z,depth,actual,max_setback) { m.notch_edges[ce.edge_id] = true; break }
				}
				if !m.notch_edges[ce.edge_id] && length64(b-a)>actual+JOINT_EPS {
					m.notch_edges[ce.edge_id] = notch_laminated(job,f.body_id,pair.tab,left,a,b,across,out,z,depth,actual,max_setback)
				}
				if m.notch_edges[ce.edge_id] { break }
			}
			if m.notch_edges[ce.edge_id] { break }
		}
	}
}

joint_check_openings :: proc(job: ^Joint_Job, snap: ^Render_Snapshot) {
	m := job.model
	// Older BRP0 exports lack component metadata. Recover the panel depth
	// from the opposite edge of the closed-end face in that case.
	if len(m.components)==0 {
		first,last := lane_range(len(m.bodies))
		for i in first..<last {
			if job.receivers!=nil && !job.receivers[i] { continue }
			b := m.bodies[i]
			for f in m.faces[b.face_start:][:b.face_count] {
				if f.surface_type!=0 { continue }
				for lp in m.loops[f.loop_start:][:f.loop_count] {
					if lp.is_outer!=0 { joint_check_notches(job,lp,0) }
				}
			}
		}
	}
	start,end := lane_range(len(m.components))
	for ci in start..<end {
		ca := snap.comp_analysis[ci]
		bid := m.components[ci].flat_body_id
		if !ca.lay_flattable || int(bid) >= len(m.bodies) || ca.thickness_mm <= JOINT_EPS { continue }
		if job.receivers != nil && !job.receivers[bid] { continue }
		folded := m.bodies[bid].flags & BRP0_BODY_FLAG_FLAT_ONLY != 0
		// Some saved cuts use an alternate planar face pair. Check those
		// surfaces in assembly space too, deriving depth from their end wall.
		if !folded {
			body := m.bodies[bid]
			for f,j in m.faces[body.face_start:][:body.face_count] {
				fid := body.face_start+u32(j)
				if fid==ca.default_front_face || fid==ca.default_back_face || f.surface_type!=0 { continue }
				for lp in m.loops[f.loop_start:][:f.loop_count] {
					if lp.is_outer!=0 && lp.coedge_count>=6 { joint_check_notches(job,lp,0,snap) }
				}
			}
		}
		for fid in ([2]u32{ca.default_front_face,ca.default_back_face}) {
			f := m.faces[fid]
			for lid in f.loop_start..<f.loop_start+f.loop_count {
				lp := m.loops[lid]
				if lp.is_outer != 0 {
					if !folded { joint_check_notches(job,lp,ca.thickness_mm,snap) }
					continue
				}
				if m.slot_loops[lid] { continue }
				center,x,y,size,rect := joint_frame(m,lp)
				if folded && rect {
					// The flat pattern lives outside assembly space. Require a
					// matching opening on the formed solid with actual engagement.
					unique := true
					for other in f.loop_start..<f.loop_start+f.loop_count {
						if other == lid || m.loops[other].is_outer != 0 { continue }
						_,_,_,h,valid := joint_frame(m,m.loops[other])
						if valid && abs(size.x-h.x)<=JOINT_EPS && abs(size.y-h.y)<=JOINT_EPS { unique = false; break }
					}
					if !unique { continue }
					for b in m.bodies {
						if b.component_idx != u32(ci) || b.flags & BRP0_BODY_FLAG_SHEET_METAL == 0 || b.body_id == bid { continue }
						for face in m.faces[b.face_start:][:b.face_count] {
							if face.surface_type != 0 { continue }
							for hole in m.loops[face.loop_start:][:face.loop_count] {
								if hole.is_outer != 0 { continue }
								p,a,d,h,valid := joint_frame(m,hole)
								if !valid || abs(size.x-h.x)>JOINT_EPS || abs(size.y-h.y)>JOINT_EPS { continue }
								if joint_section_occupied(job,b.body_id,p,a,d,-face.normal,h,ca.thickness_mm,false) { m.slot_loops[lid] = true }
							}
						}
					}
					continue
				}
				if rect {
					m.slot_loops[lid] = joint_section_occupied(job,bid,center,x,y,-f.normal,size,ca.thickness_mm,false)
					continue
				}
				if lp.coedge_count != 4 { continue }
				sides: [4]Vec3_f64
				lines := 0
				for ce,i in m.coedges[lp.coedge_start:][:4] {
					e := m.edges[ce.edge_id]
					if Curve_Type(e.curve_type) == .Line { lines += 1 }
					else if Curve_Type(e.curve_type) != .Arc { lines = 0; break }
					sides[i] = brep_eval_edge(m,e,0.5)
				}
				if lines < 2 { continue }
				z := -f.normal
				o := (sides[0]+sides[1]+sides[2]+sides[3])*0.25+z*(ca.thickness_mm*0.5)
				u,ok := normalize64(cross64(z,sides[0]-o))
				if !ok { continue }
				v := cross64(z,u)
				half := Vec2_f64{abs(dot64(sides[1]-o,u)),abs(dot64(sides[0]-o,v))}
				if min(half.x,half.y) <= JOINT_EPS { continue }
				m.slot_loops[lid] = joint_section_occupied(job,bid,o-z*(ca.thickness_mm*0.5),u,v,z,half,ca.thickness_mm,lines != 4)
			}
		}
	}
}

joint_classify_snapshot :: proc(snap: ^Render_Snapshot) {
	m := &snap.model
	if len(m.bodies) < 2 || len(m.loops) == 0 { return }
	result := Joint_Results{clearance=JOINT_DEFAULT_CLEARANCE}
	local := Joint_Job{model=m,result=&result,classify=true}
	ptr := u64(uintptr(&local))
	lane_sync_u64(&ptr,0)
	job := cast(^Joint_Job)uintptr(ptr)
	joint_run(job)
	if lane_idx() == 0 {
		tips := make([]u32,job.result.counts[0],arena_allocator(&snap.arena))
		n := 0
		for j in job.result.items {
			if j.status == .confirmed { tips[n] = j.tip; n += 1 }
		}
		snap.tab_tips = tips[:n]
	}
	joint_mark_openings(job,snap,arena_allocator(&snap.arena))
	lane_sync()
}

joint_mark_openings :: proc(job: ^Joint_Job, snap: ^Render_Snapshot, alloc: mem.Allocator) {
	m := job.model
	if lane_idx() == 0 {
		m.slot_loops = make([]bool,len(m.loops),alloc)
		m.notch_edges = make([]bool,len(m.edges),alloc)
		for &j in job.result.items {
			if j.status != .confirmed || j.kind == .open_slot { continue }
			joint_mark_loop(m,j.mouth)
			if j.kind != .through_slot { continue }
			body := m.bodies[j.slot]
			for f in m.faces[body.face_start:][:body.face_count] {
				if f.surface_type != 0 || dot64(f.normal,j.axis) < JOINT_COS { continue }
				for lid in f.loop_start ..< f.loop_start+f.loop_count {
					lp := m.loops[lid]
					if lp.is_outer != 0 { continue }
					hits := u32(0)
					for ce in m.coedges[lp.coedge_start:][:lp.coedge_count] {
						side,ok := joint_other(job,ce.edge_id,lp.face_id)
						if !ok { continue }
						for c,i in j.contacts[:j.count] { if c.slot == side { hits |= 1 << u32(i) } }
					}
					if hits != 0 && hits & (hits-1) != 0 { joint_mark_loop(m,lid) }
				}
			}
		}
	}
	lane_sync()
	joint_check_openings(job,snap)
	lane_sync()
}

joint_run :: proc(data: rawptr) {
	job := cast(^Joint_Job)data
	if lane_idx() == 0 { joint_prepare(job) }
	lane_sync()
	joint_worker(data)
	if job.snap != nil {
		joint_mark_openings(job,job.snap,arena_allocator(&job.result.arena))
		if lane_idx() == 0 {
			for ca,ci in job.snap.comp_analysis {
				if !ca.lay_flattable { continue }
				f := job.model.faces[ca.default_back_face]
				bid := job.model.components[ci].flat_body_id
				if job.receivers != nil && (int(bid)>=len(job.receivers) || !job.receivers[bid]) { continue }
				for marked in job.model.slot_loops[f.loop_start:][:f.loop_count] {
					if marked { job.slot_count += 1 }
				}
			}
		}
	}
}

joint_consume :: proc(app: ^App_State) {
	if app.joint_job.model == nil || worker_pool_active_job(&app.pool) != .None { return }
	job := &app.joint_job
	defer app.joint_job = {}
	if job.result == &app.instr.joints {
		s := &app.instr
		snap := app_get_snapshot(app)
		if snap == nil || snap.generation != s.joints.generation { joint_clear(&s.joints); return }
		app_set_status(app,"Detected %d assembly joints",len(s.joints.items))
		return
	}
	r := &app.tab_slots
	snap := app_get_snapshot(app)
	if snap == nil || snap.generation != r.generation { joint_clear(r); return }
	changed := false
	effect_restore_sources(&app.vector_space)
	vector_refresh_holes(&app.vector_space,snap,job.has_flat_scope,job.flat_ids,job.model,&changed)
	changed = effect_refresh(app) || changed
	if changed {
		app.vector_space.revision += 1
		app.renderer.vectors_valid = false
		app.vector_cache.inspector.valid = false
		app.undo_synced = false
		app_push_undo_snapshot(app)
	}
	counts := r.counts
	app_set_status(app,"Tabs and slots | %d confirmed, %d ambiguous, %d interferences, %d slot contours",counts[0],counts[1],counts[2],job.slot_count)
}

// Tab references use a segment offset from the source projection's first
// loop. Effects may insert arcs, so never index the rendered contour with it.
TAB_REF :: u32(1<<31)
NOTCH_REF :: u32(1<<30)
EDGE_REF :: TAB_REF | NOTCH_REF

edge_flag :: proc(s: Packed_Proj_Seg,ref: u32) -> u8 {
	return ref & NOTCH_REF!=0 ? s.is_notch : s.is_tab
}

edge_set_flag :: proc(s: ^Packed_Proj_Seg,ref: u32,flag: u8) {
	if ref & NOTCH_REF!=0 { s.is_notch = flag } else { s.is_tab = flag }
}

// The closed end is the stable reference. Trace each wall separately up to
// its first real change of direction, including steps near the entrance.
notch_profile :: proc(segs: []Packed_Proj_Seg,i: int,area: f64) -> (p: [4]Vec2_f64,ok: bool) {
	n := len(segs)
	t := segs[i]
	if n<6 || t.kind!=0 { return }
	base := t.p1-t.p0
	width := draw_len(base)
	if width<=JOINT_EPS { return }
	p[1],p[2] = t.p0,t.p1
	for step in ([2]int{-1,1}) {
		j := (i+n+step)%n
		w := segs[j]
		d := w.p1-w.p0
		length := draw_len(d)
		if w.kind!=0 || length<=JOINT_EPS || draw_cross(base,d)*area*f64(step)>=0 ||
		   abs(draw_dot(base,d))>0.001746*width*length { return }
		for k in 2..<n {
			next := segs[(i+n+step*k)%n]
			v := next.p1-next.p0
			if next.kind!=0 || draw_dot(d,v)<=0 || abs(draw_cross(d,v))>1e-7*length*draw_len(v) { break }
			w = next
		}
		if step<0 { p[0] = w.p0 } else { p[3] = w.p1 }
	}
	// Keep saved additions and exclusions reachable for Reset, even when
	// another arm of the part blocks the ray used for new manual picks.
	if t.is_notch!=0 { return p,true }
	if min(draw_len(p[0]-p[1]),draw_len(p[3]-p[2]))<0.25 { return }
	// Reject lateral reliefs that terminate against the opposite wall of
	// another notch. The centerline must have an exit through the outline.
	origin := (p[1]+p[2])*0.5
	axis := (p[0]-p[1])/draw_len(p[0]-p[1])
	for g,j in segs {
		if j==i { continue }
		v := g.p1-g.p0
		den := draw_cross(axis,v)
		if abs(den)<1e-10 { continue }
		t := draw_cross(g.p0-origin,axis)/den
		if t>0 && t<1 && draw_cross(g.p0-origin,v)/den>JOINT_EPS { return }
	}
	return p,true
}

tab_outer :: proc(lp: Packed_Proj_Loop) -> bool {
	return lp.is_outer != 0 && lp.is_open == 0 && lp.seg_count >= 4 && Proj_Layer(lp.layer)==.Cut
}

tab_winding :: proc(segs: []Packed_Proj_Seg) -> f64 {
	area := f64(0)
	for s in segs { area += draw_cross(s.p0,s.p1) }
	return area
}

// A manually selectable tip needs two convex, square corners. Automatic
// fallback additionally requires shoulders and a sheet-depth projection.
// A flat crown between two quarter rounds is one manual tab target.
// The crown owns the flag, so either straight flank selects the same tab.
tab_rounded :: proc(segs: []Packed_Proj_Seg,i: int,area: f64) -> bool {
	n := len(segs)
	if n<8 || segs[i].kind!=0 { return false }
	v := segs[i].p1-segs[i].p0
	if draw_len(v)<=JOINT_EPS { return false }
	for step in ([2]int{-1,1}) {
		arc := segs[(i+n+step)%n]
		w := segs[(i+n+2*step)%n]
		base := segs[(i+n+3*step)%n]
		if arc.kind!=1 || w.kind!=0 || arc.radius<=JOINT_EPS { return false }
		d := w.p1-w.p0
		if draw_len(d)<=JOINT_EPS || abs(draw_dot(d,v))>1e-6*draw_len(d)*draw_len(v) ||
		   draw_cross(v,d)*area*f64(step)<=0 || draw_cross(d,base.p1-base.p0)*area*f64(step)>=0 { return false }
		if draw_len(arc.p1-arc.p0-(v/draw_len(v)+d/draw_len(d))*arc.radius)>JOINT_EPS { return false }
	}
	return true
}

tab_candidate :: proc(segs: []Packed_Proj_Seg,i: int,area,thickness: f64) -> (eligible,automatic: bool) {
	n := len(segs)
	a,t,b := segs[(i+n-1)%n],segs[i],segs[(i+1)%n]
	if a.kind==1 && b.kind==1 { return tab_rounded(segs,i,area),false }
	if a.kind!=0 || t.kind!=0 || b.kind!=0 { return }
	u,v,w := a.p1-a.p0,t.p1-t.p0,b.p1-b.p0
	lu,lv,lw := draw_len(u),draw_len(v),draw_len(w)
	if min(lu,lv,lw)<=JOINT_EPS || draw_cross(u,v)*area<=0 || draw_cross(v,w)*area<=0 { return }
	if abs(draw_dot(u,v))>1e-6*lu*lv || abs(draw_dot(v,w))>1e-6*lv*lw { return }
	if n<6 { return }
	left,right := segs[(i+n-2)%n],segs[(i+2)%n]
	if draw_cross(left.p1-left.p0,u)*area>=0 && draw_cross(w,right.p1-right.p0)*area>=0 { return }
	eligible = true
	if n<8 || thickness<=0 || abs(lu-lw)>JOINT_EPS || abs(lu-thickness)>JOINT_DEFAULT_CLEARANCE { return }
	if left.kind!=0 || right.kind!=0 { return }
	for d in ([2]Vec2_f64{left.p1-left.p0,right.p1-right.p0}) {
		if draw_dot(d,v)<=0 || abs(draw_cross(d,v))>1e-6*draw_len(d)*lv { return }
	}
	return true,true
}

tab_classify :: proc(snap: ^Render_Snapshot,fid: u32,basis: Planar_Basis,segs: []Packed_Proj_Seg,refill := false,notch_edges: []bool = nil) -> (changes: map[u32]u8) {
	m := &snap.model
	if int(fid)>=len(m.faces) { return }
	bid := m.faces[fid].body_id
	if int(bid)>=len(m.bodies) { return }
	thickness := f64(0)
	ci := m.bodies[bid].component_idx
	if int(ci)<len(snap.comp_analysis) { thickness = snap.comp_analysis[ci].thickness_mm }
	tips := make([dynamic][2]Vec2_f64,context.temp_allocator)
	for tip in snap.tab_tips {
		f := m.faces[tip]
		if f.body_id!=bid || abs(dot64(f.normal,basis.n))>JOINT_EPS { continue }
		lp := m.loops[f.loop_start]
		for ce in m.coedges[lp.coedge_start:][:lp.coedge_count] {
			edge := m.edges[ce.edge_id]
			a,ok := planar_project_point_on_plane(basis,basis.origin,edge.p0)
			b,ok2 := planar_project_point_on_plane(basis,basis.origin,edge.p1)
			if ok && ok2 { append(&tips,[2]Vec2_f64{a,b}) }
		}
	}
	// The cut face can be one thickness behind the display basis. Validate
	// its own plane before transferring the confirmed edge to that basis.
	marked := notch_edges!=nil ? notch_edges : m.notch_edges
	ends := make([dynamic][2]Vec2_f64,context.temp_allocator)
	f := m.faces[fid]
	for lp in m.loops[f.loop_start:][:f.loop_count] {
		if lp.is_outer==0 { continue }
		for ce in m.coedges[lp.coedge_start:][:lp.coedge_count] {
			if int(ce.edge_id)>=len(marked) || !marked[ce.edge_id] { continue }
			e := m.edges[ce.edge_id]
			a,ok := planar_project_point_on_plane(basis,f.origin,e.p0)
			b,ok2 := planar_project_point_on_plane(basis,f.origin,e.p1)
			if ok && ok2 { append(&ends,[2]Vec2_f64{a,b}) }
		}
	}
	area := tab_winding(segs)
	for s,i in segs {
		if s.kind==0 {
			mark := u8(0)
			for end in ends {
				if (draw_len(end[0]-s.p0)<JOINT_EPS && draw_len(end[1]-s.p1)<JOINT_EPS) ||
				   (draw_len(end[1]-s.p0)<JOINT_EPS && draw_len(end[0]-s.p1)<JOINT_EPS) { mark = 1; break }
			}
			// Explicit scans collapse duplicate wall picks on a confirmed U.
			// Leave single manual additions and passive loads untouched.
			if refill && mark==1 && len(segs)>=3 {
				n := len(segs)
				l,r := (i+n-1)%n,(i+1)%n
				left,right := segs[l],segs[r]
				if left.is_notch & 3==3 && right.is_notch & 3==3 &&
				   draw_len(left.p1-left.p0+right.p1-right.p0)<=JOINT_EPS &&
				   draw_len(left.p1-left.p0)>draw_len(s.p1-s.p0) {
					if changes==nil { changes = make(map[u32]u8,context.temp_allocator) }
					changes[u32(l)|NOTCH_REF],changes[u32(r)|NOTCH_REF] = 0,0
				}
			}
			if s.is_notch & SLOT_OVERRIDE!=0 && !(refill && mark==1) { mark = (mark<<2) | (s.is_notch & 3) }
			if s.is_notch!=mark {
				if changes==nil { changes = make(map[u32]u8,context.temp_allocator) }
				changes[u32(i)|NOTCH_REF] = mark
			}
		}
		_,detected := tab_candidate(segs,i,area,thickness)
		if !detected && s.kind==0 {
			for t in tips {
				if (draw_len(t[0]-s.p0)<JOINT_EPS && draw_len(t[1]-s.p1)<JOINT_EPS) ||
				   (draw_len(t[1]-s.p0)<JOINT_EPS && draw_len(t[0]-s.p1)<JOINT_EPS) { detected = true; break }
			}
		}
		flag := u8(detected)
		if s.is_tab & SLOT_OVERRIDE != 0 && !(refill && detected && s.is_tab & 1 == 0) {
			flag = (flag<<2) | (s.is_tab & 3)
		}
		if flag==s.is_tab { continue }
		if changes==nil { changes = make(map[u32]u8,context.temp_allocator) }
		changes[u32(i)] = flag
	}
	return
}

tab_segment :: proc(pp: ^Proj_Pool,slot: int,ref: u32) -> u32 {
	return pp.loops[pp.loop_start[slot]].seg_start+(ref & ~EDGE_REF)
}

tab_remove :: proc(vs: ^Vector_Space_State,it: ^Flat_Item,slot: int,base,ref: u32) -> bool {
	offset := ref & ~EDGE_REF
	pp := &vs.proj_pool
	if slot<0 || pp.loop_count[slot]==0 { return false }
	src := pp.loops[pp.loop_start[slot]:][:pp.loop_count[slot]]
	last := src[len(src)-1]
	if offset>=last.seg_start+last.seg_count-src[0].seg_start { return false }
	idx := src[0].seg_start+offset
	old := edge_flag(pp.segs[idx],ref)
	if old & 1 == 0 { return false }
	loops := make([]Packed_Proj_Loop,len(src),context.temp_allocator)
	copy(loops,src)
	flags := make(map[u32]u8,context.temp_allocator)
	flags[idx | (ref & NOTCH_REF)] = SLOT_OVERRIDE | (slot_auto(old)<<2)
	component_set_projection(vs,it,proj_pool_relayer(pp,slot,base,loops,flags))
	vs.revision += 1
	return true
}

Slot_Target :: struct {
	ref: Slot_Ref,
	item: int,
	bounds: BBox2_f64,
	a,b: Vec2_f64,
	marked: bool,
}

slot_eligible :: proc(lp: Packed_Proj_Loop) -> bool {
	return lp.is_outer == 0 && lp.is_open == 0 && lp.seg_count > 0 && Proj_Layer(lp.layer) == .Cut
}

Slot_Scope :: enum { None, Arrange, Design, All }

slot_scope :: proc(app: ^App_State) -> Slot_Scope {
	if app_has_selected_flat_part(app) { return .Arrange }
	if app_selected_part_count(app) > 0 { return .Design }
	// Publish the assembly list only after an unscoped scan finishes.
	if app.joint_job.model == nil && app.tab_slots.valid && !app.tab_slots.scoped { return .All }
	return .None
}

slot_design_selected :: proc(app: ^App_State, it: ^Flat_Item, components: []bool = nil) -> bool {
	snap := app_get_snapshot(app)
	if snap == nil { return false }
	m := &snap.model
	bi,ci := it.source_body_id,it.source_comp_idx
	if int(bi) < len(m.bodies) && !brep_body_is_flat_only(m,bi) && m.bodies[bi].component_idx == ci {
		return app.selected_parts[bi]
	}
	// Sheet-metal patterns may refer to the flat-only companion body.
	if int(ci) >= len(m.components) { return false }
	if components != nil { return components[ci] }
	for b,i in m.bodies {
		if b.component_idx == ci && app.selected_parts[i] { return true }
	}
	return false
}

slot_receiver :: proc(app: ^App_State, it: ^Flat_Item, scope: Slot_Scope) -> bool {
	if it.kind != .Part || it.stale || it.diff_kind == .Removed || flat_item_has_pending_proj(it) { return false }
	if app.diff.active && app.diff.mode == .Changes_Only && it.diff_kind == .Unchanged { return false }
	if scope == .Arrange { return it.selected }
	if scope == .Design { return slot_design_selected(app,it) }
	return scope == .All && !it.detached
}

slot_set_mode :: proc(app: ^App_State, active: bool, tabs := false, notches := false) {
	if app.slot_targets.allocator.procedure == nil {
		app.slot_targets = make([dynamic]Slot_Target,app.allocator)
	}
	clear(&app.slot_targets)
	app.slot_mode = false
	app.tab_mode = false
	app.notch_mode = false
	edges := tabs || notches
	app.hovered_slot = {flat_id=FLAT_ITEM_NONE}
	app.vec_lmb_down = false
	app.ui.box_select = {}
	app.renderer.vectors_valid = false
	if !active || app.draw.tool != .Off || app.vec_transform_active || app.vec_align.active || app.vec_pattern.active { return }
	vs := &app.vector_space
	pp := &vs.proj_pool
	scope := slot_scope(app)
	sources: map[u32]u32
	if edges { sources = effect_sources(vs) }
	for &it,i in vs.items {
		if !slot_receiver(app,&it,scope) { continue }
		slot := proj_pool_slot(pp,it.proj_id)
		if slot < 0 { continue }
		app.slot_mode = true
		app.tab_mode = edges
		app.notch_mode = notches
		pos,rot := flat_item_world_pose(vs,&it)
		if edges {
			bounds := pp.bboxes[slot]
			if base := sources[it.proj_id]; base!=0 { slot = proj_pool_slot(pp,base) }
			if slot<0 { continue }
			for lp in pp.loops[pp.loop_start[slot]:][:pp.loop_count[slot]] {
				if !tab_outer(lp) { continue }
				segs := pp.segs[lp.seg_start:][:lp.seg_count]
				area := tab_winding(segs)
				for s,j in segs {
					if notches {
						p,ok := notch_profile(segs,j,area)
						if !ok { continue }
						ref := NOTCH_REF | (lp.seg_start+u32(j)-pp.loops[pp.loop_start[slot]].seg_start)
						for k in 0..<3 {
							a := flat_map_point_sheet_mm(pos,rot,bounds,p[k])
							b := flat_map_point_sheet_mm(pos,rot,bounds,p[k+1])
							box := BBox2_f64{min={min(a.x,b.x),min(a.y,b.y)},max={max(a.x,b.x),max(a.y,b.y)}}
							append(&app.slot_targets,Slot_Target{{it.id,ref},i,box,a,b,s.is_notch & 1 != 0})
						}
						continue
					}
					eligible,_ := tab_candidate(segs,j,area,0)
					if !eligible && s.is_tab==0 { continue }
					ref := TAB_REF | (lp.seg_start+u32(j)-pp.loops[pp.loop_start[slot]].seg_start)
					span := tab_rounded(segs,j,area) ? 2 : 0
					for k:=-span; k<=span; k+=2 {
						edge := segs[(j+len(segs)+k)%len(segs)]
						a := flat_map_point_sheet_mm(pos,rot,bounds,edge.p0)
						b := flat_map_point_sheet_mm(pos,rot,bounds,edge.p1)
						box := BBox2_f64{min={min(a.x,b.x),min(a.y,b.y)},max={max(a.x,b.x),max(a.y,b.y)}}
						append(&app.slot_targets,Slot_Target{{it.id,ref},i,box,a,b,s.is_tab & 1 != 0})
					}
				}
			}
			continue
		}
		for lp,k in pp.loops[pp.loop_start[slot]:][:pp.loop_count[slot]] {
			if !slot_eligible(lp) { continue }
			b := flat_part_rotated_bounds(vs,&it,slot,rot,k)
			b.min += pos
			b.max += pos
			append(&app.slot_targets,Slot_Target{ref={it.id,u32(k)},item=i,bounds=b})
		}
	}
}

slot_pick :: proc(app: ^App_State, p: Vec2_f64, tolerance: f64) -> (ref: Slot_Ref) {
	ref.flat_id = FLAT_ITEM_NONE
	best := max(f64)
	for t in app.slot_targets {
		b := t.bounds
		if p.x < b.min.x-tolerance || p.y < b.min.y-tolerance || p.x > b.max.x+tolerance || p.y > b.max.y+tolerance { continue }
		if app.tab_mode {
			d := point_to_segment_dist2d(p,t.a,t.b)
			if d<=tolerance && d<=best { ref,best = t.ref,d }
			continue
		}
		d := max(f64)
		inside := part_contour_hit(&app.vector_space,&app.vector_space.items[t.item],{p,p},true,true,&d,int(t.ref.loop_index))
		if (inside || d <= tolerance) && d <= best { ref,best = t.ref,d }
	}
	return
}

slot_auto :: proc(flag: u8) -> u8 {
	return flag & SLOT_OVERRIDE == 0 ? flag : flag >> 2
}

// Hit-test in instance space, then merge each gesture in component space.
slot_edit :: proc(app: ^App_State, c: Cmd_Edit_Slots) -> bool {
	if !app.slot_mode { return false }
	vs := &app.vector_space
	pp := &vs.proj_pool
	hit: Slot_Ref
	if !c.box && c.action != .Reset {
		hit = slot_pick(app,c.point,c.tolerance)
		if hit.flat_id == FLAT_ITEM_NONE { return false }
	}
	box := BBox2_f64{min={min(c.point.x,c.end.x),min(c.point.y,c.end.y)},max={max(c.point.x,c.end.x),max(c.point.y,c.end.y)}}
	count := 0
	sources := effect_sources(vs)
	changed := make(map[u32]u32,context.temp_allocator)
	for start := 0; start < len(app.slot_targets); {
		idx := app.slot_targets[start].item
		last := start+1
		for last < len(app.slot_targets) && app.slot_targets[last].item == idx { last += 1 }
		it := &vs.items[idx]
		group := component_key(it)
		base := changed[group]
		if base==0 { base = sources[it.proj_id] }
		if base==0 { base = it.proj_id }
		slot := proj_pool_slot(pp,base)
		src := pp.loops[pp.loop_start[slot]:][:pp.loop_count[slot]]
		loops: []Packed_Proj_Loop
		flags := make(map[u32]u8,context.temp_allocator)
		for t in app.slot_targets[start:last] {
			if c.action != .Reset {
				if c.box {
					b := t.bounds
					if b.min.x > box.max.x || b.min.y > box.max.y || b.max.x < box.min.x || b.max.y < box.min.y { continue }
					if !bbox_inside_mm(b,box) {
						if c.end.x >= c.point.x { continue }
						if app.tab_mode {
							if !segment_intersects_rect(t.a,t.b,box) { continue }
						} else if !part_contour_hit(vs,it,box,false,true,nil,int(t.ref.loop_index)) { continue }
					}
				} else if t.ref != hit { continue }
			}
			k := t.ref.loop_index
			old: u8
			if app.tab_mode { old = edge_flag(pp.segs[tab_segment(pp,slot,k)],k) } else { old = src[k].is_slot }
			flag := slot_auto(old)
			if c.action != .Reset {
				add := c.action == .Add || (c.action == .Toggle && old & 1 == 0)
				flag = (flag << 2) | SLOT_OVERRIDE | u8(add)
			}
			if flag == old { continue }
			if loops == nil { loops = make([]Packed_Proj_Loop,len(src),context.temp_allocator); copy(loops,src) }
			if app.tab_mode { idx := tab_segment(pp,slot,k) | (k & NOTCH_REF); if idx in flags { continue }; flags[idx] = flag } else { loops[k].is_slot = flag }
			count += 1
		}
		if loops != nil { changed[group] = proj_pool_relayer(pp,slot,base,loops,flags) }
		start = last
	}
	if count == 0 { return false }
	for &it in vs.items {
		if it.kind==.Part { if id,ok := changed[component_key(&it)]; ok { it.proj_id = id } }
	}
	vs.revision += 1
	app_set_status(app,app.notch_mode ? "Updated %d notch(es)" : app.tab_mode ? "Updated %d tab(s)" : "Updated %d opening(s)",count)
	return true
}

joint_detect :: proc(app: ^App_State, clearance: f64, instructions := false) -> bool {
	snap := app_get_snapshot(app)
	if snap == nil { app_set_status(app,"Load a model to detect tabs and slots"); return false }
	if app_is_loading(app) { app_set_status(app,"Background operation in progress"); return false }
	if clearance < 0 || math.is_nan(clearance) || math.is_inf(clearance) { return false }
	r := &app.tab_slots
	if instructions { r = &app.instr.joints }
	joint_clear(r)
	if arena_init(&r.arena,mem.Megabyte) != .None { return false }
	r.valid, r.generation, r.clearance = true, snap.generation, clearance
	job := &app.joint_job
	job^ = Joint_Job{view=snap.model, snap=snap, result=r}
	if instructions { job.snap = nil } // Detection only. Leave Arrange slot layers untouched.
	job.model = &job.view
	// Freeze the selected components on dispatch, including all their copies.
	flat := app_has_selected_flat_part(app)
	if !instructions && (flat || app_selected_part_count(app) > 0) {
		r.scoped = true
		job.has_flat_scope = true
		alloc := arena_allocator(&r.arena)
		job.receivers = make([]bool,len(snap.model.bodies),alloc)
		job.mates = make([]bool,len(snap.model.bodies),alloc)
		components := make([]bool,len(snap.model.components),alloc)
		if !flat {
			for b,i in snap.model.bodies {
				if i >= len(app.selected_parts) || !app.selected_parts[i] { continue }
				job.receivers[i] = true
				if int(b.component_idx)<len(components) { components[b.component_idx] = true }
			}
		}
		selected := make(map[u32]bool,context.temp_allocator)
		if flat {
			for &it in app.vector_space.items {
				if it.kind==.Part && it.selected { selected[component_key(&it)] = true }
			}
		}
		target_ids := make([dynamic]u32,context.temp_allocator)
		for &it in app.vector_space.items {
			if it.kind != .Part { continue }
			ci,bi := it.source_comp_idx,it.source_body_id
			if flat {
				if !selected[component_key(&it)] { continue }
				if int(ci)<len(components) { components[ci] = true }
				else if int(bi)<len(job.receivers) { job.receivers[bi] = true }
			} else if !slot_design_selected(app,&it,components) { continue }
			append(&target_ids,it.id)
		}
		if len(target_ids) > 0 {
			job.flat_ids = make([]u32,len(target_ids),alloc)
			copy(job.flat_ids,target_ids[:])
		}
		for b,i in snap.model.bodies {
			if (flat || brep_body_is_flat_only(&snap.model,u32(i))) &&
			   int(b.component_idx)<len(components) && components[b.component_idx] { job.receivers[i] = true }
		}
	}
	if !worker_pool_dispatch(&app.pool,{kind = .Custom, proc_fn = joint_run,user_data = &app.joint_job}) {
		app.joint_job = {}
		joint_clear(r)
		return false
	}
	if app.headless {
		worker_pool_wait_idle(&app.pool)
		joint_consume(app)
	} else {
		app_set_status(app,"Detecting tabs and slots...")
	}
	return true
}

joint_verify :: proc(r: ^Joint_Results, snap: ^Render_Snapshot) -> bool {
	if !r.valid { return true }
	if snap == nil || snap.generation != r.generation { return false }
	m := &snap.model
	for &j in r.items {
		if j.tab == j.slot || int(j.tab) >= len(m.bodies) || int(j.slot) >= len(m.bodies) ||
		   j.count < 2 || j.count > 4 || !(j.engagement > 0) { return false }
		for c in j.contacts[:j.count] {
			if int(c.tab) >= len(m.faces) || int(c.slot) >= len(m.faces) ||
			   m.faces[c.tab].body_id != j.tab || m.faces[c.slot].body_id != j.slot ||
			   !(c.area > 0) || !(c.gap <= r.clearance+1e-9) { return false }
		}
	}
	return true
}

joint_dump :: proc(sb: ^strings.Builder,r: ^Joint_Results) {
	counts := r.counts
	fmt.sbprintf(sb,`  "tab_slots": {{"clearance_mm": %.9f, "confirmed": %d, "ambiguous": %d, "interferences": %d, "joints": [`,r.clearance,counts[0],counts[1],counts[2])
	for &j, i in r.items {
		if i > 0 { strings.write_string(sb,",") }
		lo, hi := j.contacts[0].gap,j.contacts[0].gap
		for c in j.contacts[:j.count] { lo, hi = min(lo,c.gap),max(hi,c.gap) }
		fmt.sbprintf(sb,`{{"kind":"%v","status":"%v","tab_body":%d,"slot_body":%d,"tip_face":%d,"mouth_loop":%d,`,j.kind,j.status,j.tab,j.slot,j.tip,j.mouth)
		fmt.sbprintf(sb,`"center":[%.9f,%.9f,%.9f],"insertion_axis":[%.9f,%.9f,%.9f],`,j.center.x,j.center.y,j.center.z,j.axis.x,j.axis.y,j.axis.z)
		fmt.sbprintf(sb,`"tab_width_mm":%.9f,"tab_thickness_mm":%.9f,"engagement_mm":%.9f,`,j.size.x,j.size.y,j.engagement)
		// An open or unresolved dimension has no measurable opposite wall.
		for dim, k in j.opening {
			strings.write_string(sb,k == 0 ? `"slot_width_mm":` : `"slot_height_mm":`)
			if dim > 0 { fmt.sbprintf(sb,"%.9f,",dim) } else { strings.write_string(sb,"null,") }
		}
		fmt.sbprintf(sb,`"min_gap_mm":%.9f,"max_gap_mm":%.9f,"contact_count":%d,"contacts":[`,lo,hi,j.count)
		for c, k in j.contacts[:j.count] {
			if k > 0 { strings.write_string(sb,",") }
			fmt.sbprintf(sb,`{{"tab_face":%d,"slot_face":%d,"gap_mm":%.9f,"overlap_mm2":%.9f}}`,c.tab,c.slot,c.gap,c.area)
		}
		strings.write_string(sb,"]}")
	}
	strings.write_string(sb,"]},\n")
}

// Small analytic test assembly. Share edges exactly as the Fusion writer does.
joint_sample_loop :: proc(b: ^BRP0_Builder, points: []Vec3_f64, normal: Vec3_f64, inner := false) {
	if !inner {
		u, _ := normalize64(points[1]-points[0])
		append(&b.faces,BRP0_Face{origin=points[0],normal=normal,u_axis=u,v_axis=cross64(normal,u),
			body_id=u32(len(b.bodies)-1),loop_start=u32(len(b.loops))})
	}
	fid := u32(len(b.faces)-1)
	b.faces[fid].loop_count += 1
	lid := u32(len(b.loops))
	append(&b.loops,BRP0_Loop{face_id=fid,coedge_start=u32(len(b.coedges)),coedge_count=u32(len(points)),is_outer=inner ? 0 : 1})
	for p, i in points {
		q := points[(i+1)%len(points)]
		id := u32(len(b.edges))
		opposed := u32(0)
		first := u32(len(b.edges))
		start := b.bodies[b.faces[fid].body_id].face_start
		offset := b.loops[b.faces[start].loop_start].coedge_start
		if int(offset) < len(b.coedges) { first = b.coedges[offset].edge_id }
		for e, k in b.edges {
			if u32(k) < first { continue }
			if e.p0 == q && e.p1 == p { id, opposed = u32(k),1; break }
			if e.p0 == p && e.p1 == q { id = u32(k); break }
		}
		if int(id) == len(b.edges) { append(&b.edges,BRP0_Edge{p0=p,p1=q}) }
		append(&b.coedges,BRP0_CoEdge{edge_id=id,loop_id=lid,is_opposed_to_edge=opposed})
		b.faces[fid].area += 0.5*dot64(cross64(p,q),b.faces[fid].normal)
	}
}

joint_sample_sides :: proc(b: ^BRP0_Builder, points: []Vec3_f64, delta: Vec3_f64) {
	for p, i in points {
		q := points[(i+1)%len(points)]
		n, _ := normalize64(cross64(q-p,delta))
		joint_sample_loop(b,[]Vec3_f64{p,q,q+delta,p+delta},n)
	}
}

joint_sample_cap :: proc(b: ^BRP0_Builder, points: []Vec3_f64, delta, normal: Vec3_f64, reverse, inner: bool) {
	p := make([]Vec3_f64,len(points),context.temp_allocator)
	for v, i in points { p[reverse ? len(p)-1-i : i] = v+delta }
	joint_sample_loop(b,p,normal,inner)
}

joint_sample :: proc(allocator: mem.Allocator, gap := 0.2, blind := false, open := false, split := false, extra := 0.0, bevel := false) -> []u8 {
	b: BRP0_Builder
	brep_builder_init(&b)
	append(&b.bodies,BRP0_Body{flags=BRP0_BODY_FLAG_SOLID,bbox_min={-30,-9,-12},bbox_max={30,9,10},component_idx=max(u32),node_idx=max(u32)})
	tab := []Vec3_f64{{-30,9,-12},{30,9,-12},{30,9,0},{20,9,0},{20,9,10},{-20,9,10},{-20,9,0},{-30,9,0}}
	if bevel { tab = []Vec3_f64{{-30,9,-12},{30,9,-12},{30,9,0},{20,9,0},{20,9,9},{19,9,10},{-19,9,10},{-20,9,9},{-20,9,0},{-30,9,0}} }
	dy := Vec3_f64{0,-18,0}
	joint_sample_sides(&b,tab,dy)
	joint_sample_cap(&b,tab,{}, {0,1,0},true,false)
	joint_sample_cap(&b,tab,dy,{0,-1,0},false,false)
	b.bodies[0].face_count = u32(len(b.faces))
	append(&b.bodies,BRP0_Body{body_id=1,face_start=u32(len(b.faces)),flags=BRP0_BODY_FLAG_SOLID,
		bbox_min={-40,-25,0},bbox_max={40,25,14},component_idx=max(u32),node_idx=max(u32)})
	x,y := 20+gap,9+gap+extra
	outer := []Vec3_f64{{-40,-25,0},{40,-25,0},{40,25,0},{-40,25,0}}
	hole := []Vec3_f64{{-x,-y,0},{-x,y,0},{x,y,0},{x,-y,0}}
	if split { hole = []Vec3_f64{{-x,-y,0},{-x,0,0},{-x,y,0},{x,y,0},{x,-y,0}} }
	if open {
		// CAD seams less than a rib radius from its center on both walls.
		outer = []Vec3_f64{{-40,-25,0},{40,-25,0},{40,25,0},{x,25,0},{x,1.5-y,0},{x,-y,0},
		                   {-x,-y,0},{-x,1.5-y,0},{-x,25,0},{-40,25,0}}
	}
	dz := Vec3_f64{0,0,14}
	floor := blind ? Vec3_f64{0,0,11} : dz
	joint_sample_sides(&b,outer,dz)
	if !open { joint_sample_sides(&b,hole,floor) }
	joint_sample_cap(&b,outer,{}, {0,0,-1},true,false)
	if !open { joint_sample_cap(&b,hole,{}, {0,0,-1},true,true) }
	joint_sample_cap(&b,outer,dz,{0,0,1},false,false)
	if !open { joint_sample_cap(&b,hole,floor,{0,0,-1},false,!blind) }
	b.bodies[1].face_count = u32(len(b.faces))-b.bodies[1].face_start
	return brep_builder_serialize(&b,allocator)
}

@(test)
tab_inspector_test :: proc(t: ^testing.T) {
	app: App_State
	if !app_init(&app,true,0,nil,nil) { testing.expect(t,false); return }
	defer app_destroy(&app)
	testing.expect(t,app_execute_command(&app,Cmd_Load_Sample{name="tab_slots"}))
	testing.expect(t,app_execute_command(&app,Cmd_Select_All_Parts{}))
	testing.expect(t,app_execute_command(&app,Cmd_Send_Flat{}))
	testing.expect(t,app_execute_command(&app,Cmd_Select_Flat{flat_id=3}))
	find_tip :: proc(b: ^UI_Box) -> ^UI_Box {
		if b.label=="Tab 1" { return b }
		for child := b.first; child!=nil; child = child.next {
			if hit := find_tip(child); hit!=nil { return hit }
		}
		return nil
	}
	input := UI_Input{viewport_w=1440,viewport_h=900,dt=0.016}
	app_gui_frame(&app,input)
	row := find_tip(app.ui.root)
	if row==nil { testing.expect(t,false,"Missing tab row"); return }
	input.mouse_pos = {row.rect.x0+8,row.rect.y0+5}
	app_gui_frame(&app,input)
	ref := app.hovered_slot
	testing.expect(t,!app.slot_mode && ref.flat_id==3 && ref.loop_index & TAB_REF!=0)
	input.mouse_left_dn,input.mouse_left = true,true
	app_gui_frame(&app,input)
	input.mouse_left_dn,input.mouse_left,input.mouse_left_up = false,false,true
	app_gui_frame(&app,input)
	_ = app_drain_commands(&app)
	testing.expect(t,app.slot_mode && app.tab_mode)
	for target in app.slot_targets {
		if target.ref!=ref { continue }
		center := (target.a+target.b)*0.5
		testing.expect(t,slot_pick(&app,center,0.01)==ref)
		testing.expect(t,app_execute_command(&app,Cmd_Edit_Slots{point=center,tolerance=0.01}))
		app_gui_frame(&app,UI_Input{viewport_w=1440,viewport_h=900,dt=0.016})
		testing.expect(t,find_tip(app.ui.root)==nil)
		return
	}
	testing.expect(t,false,"Missing Arrange tab target")
}

@(test)
tab_shoulders_test :: proc(t: ^testing.T) {
	// Two 5 by 3 mm projections and a 3 mm inward notch, as on a rib.
	points := [?]Vec2_f64{{0,0},{18,0},{18,4},{21,4},{21,0},{40,0},{40,10},
		{37,10},{37,13},{32,13},{32,10},{8,10},{8,13},{3,13},{3,10},{0,10}}
	segs: [len(points)]Packed_Proj_Seg
	for reverse in ([2]bool{false,true}) {
		for &s,i in segs {
			s.p0,s.p1 = points[i],points[(i+1)%len(points)]
			if reverse { s.p0,s.p1 = points[len(points)-1-i],points[(2*len(points)-2-i)%len(points)] }
		}
		area := tab_winding(segs[:])
		count := 0
		for s,i in segs {
			_,automatic := tab_candidate(segs[:],i,area,3)
			if automatic {
				count += 1
				testing.expect(t,s.p0.y==13 && s.p1.y==13)
			}
			_,too_deep := tab_candidate(segs[:],i,area,2)
			testing.expect(t,!too_deep)
		}
		testing.expect(t,count==2)
	}
}

@(test)
joint_palette_test :: proc(t: ^testing.T) {
	app: App_State
	if !app_init(&app,true,0,nil,nil) { testing.expect(t,false); return }
	defer app_destroy(&app)
	testing.expect(t,app_execute_command(&app,Cmd_Load_Sample{"tab_slots"}))
	app.palette.kind = .Command
	for item in app_build_palette_items(&app) {
		if cmd,ok := item.cmd.(Cmd_Detect_Tab_Slots); ok {
			testing.expect(t,cmd.clearance_mm == 0.25)
			app.headless = false
			testing.expect(t,app_execute_command(&app,item.cmd))
			testing.expect(t,app.joint_job.model != nil)
			worker_pool_wait_idle(&app.pool)
			joint_consume(&app)
			app.headless = true
			testing.expect(t,app.joint_job.model == nil && len(app.tab_slots.items) == 1)
			testing.expect(t,strings.contains(app_get_status(&app),"1 confirmed"))
			return
		}
	}
	testing.expect(t,false,"Missing tab and slot palette command")
}

@(test)
joint_detection_test :: proc(t: ^testing.T) {
	for gap, i in ([]f64{0,0.25,0.2501,-0.1,0.2,0.2,0.2,0.2}) {
		raw := joint_sample(context.temp_allocator,gap,i==4,i==5,bevel=i==7)
		m, err := brep_load_from_bytes(raw)
		testing.expect(t,err == .None)
		r := Joint_Results{clearance=i==6 ? 0 : 0.25}
		if arena_init(&r.arena,mem.Megabyte) != .None { testing.expect(t,false); return }
		defer arena_destroy(&r.arena)
		job := Joint_Job{model=&m,result=&r}
		joint_prepare(&job)
		lane_run_inline(joint_worker,&job)
		if i==2 || i==6 { testing.expect(t,len(r.items)==0); continue }
		testing.expect(t,len(r.items)==1)
		if len(r.items)!=1 { continue }
		j := r.items[0]
		testing.expect(t,j.tab==0 && j.slot==1 && j.engagement==10)
		testing.expect(t,j.status == (i==3 ? .interference : .confirmed))
		testing.expect(t,j.kind == (i==4 ? .blind_slot : i==5 ? .open_slot : .through_slot))
		testing.expect(t,j.count == (i==5 ? 3 : 4))
		testing.expect(t,j.size == [2]f64{40,18})
		if i == 7 {
			area := f64(0)
			for c in j.contacts[:j.count] { area += c.area }
			testing.expect(t,abs(area-1122.0)<1e-9)
		}
		for c in j.contacts[:j.count] { testing.expect(t,abs(c.gap-gap)<1e-9) }
	}
}

@(test)
joint_update_test :: proc(t: ^testing.T) {
	rotate :: proc(p: Vec3_f64) -> Vec3_f64 {
		return {0.8*p.x-0.6*p.z,p.y,0.6*p.x+0.8*p.z}
	}
	for i in 0 ..< 6 {
		raw := joint_sample(context.temp_allocator,split=true,extra=i==1 ? 1.0 : 0.0)
		m, err := brep_load_from_bytes(raw)
		testing.expect(t,err == .None)
		shift := Vec3_f64{123,-87,61}
		for &e in m.edges {
			e.p0, e.p1 = rotate(e.p0)+shift, rotate(e.p1)+shift
		}
		for &f in m.faces {
			f.normal, f.origin = rotate(f.normal),rotate(f.origin)+shift
			f.u_axis, f.v_axis = rotate(f.u_axis),rotate(f.v_axis)
		}
		for &b in m.bodies {
			a, z := b.bbox_min,b.bbox_max
			b.bbox_min = shift+Vec3_f64{0.8*a.x-0.6*z.z,a.y,0.6*a.x+0.8*a.z}
			b.bbox_max = shift+Vec3_f64{0.8*z.x-0.6*a.z,z.y,0.6*z.x+0.8*z.z}
		}
		// Reindex every face within each occurrence, retaining edge connectivity.
		for b in m.bodies {
			slice.reverse(m.faces[b.face_start:][:b.face_count])
		}
		for f, id in m.faces {
			for &lp in m.loops[f.loop_start:][:f.loop_count] { lp.face_id = u32(id) }
		}
		if i == 2 { m.bodies[1].flags |= BRP0_BODY_FLAG_FLAT_ONLY }
		if i == 3 { m.bodies[1].flags = BRP0_BODY_FLAG_SURFACE }
		if i == 4 || i == 5 {
			// Separate the parts or reduce their engagement to edge contact.
			delta := rotate({0,0,i == 4 ? 100.0 : 10.0})
			b := &m.bodies[1]
			b.bbox_min += delta
			b.bbox_max += delta
			for &f in m.faces[b.face_start:] { f.origin += delta }
			first := m.coedges[m.loops[m.faces[len(m.faces)-1].loop_start].coedge_start].edge_id
			for &e in m.edges[first:] { e.p0 += delta; e.p1 += delta }
		}
		r := Joint_Results{clearance=0.25}
		if arena_init(&r.arena,mem.Megabyte) != .None { testing.expect(t,false); return }
		defer arena_destroy(&r.arena)
		job := Joint_Job{model=&m,result=&r}
		joint_prepare(&job)
		lane_run_inline(joint_worker,&job)
		if i >= 2 { testing.expect(t,len(r.items)==0); continue }
		testing.expect(t,len(r.items)==1)
		if len(r.items)!=1 { continue }
		j := r.items[0]
		testing.expect(t,j.status == .confirmed && j.count == (i==1 ? 2 : 4))
		testing.expect(t,length64(j.center-shift-rotate({0,0,5})) < 1e-9)
		area := f64(0)
		for c in j.contacts[:j.count] { area += c.area }
		testing.expect(t,abs(area-(i==1 ? 360.0 : 1160.0)) < 1e-8)
	}
}

@(test)
joint_section_fit_test :: proc(t: ^testing.T) {
	m,err := brep_load_from_bytes(joint_sample(context.temp_allocator))
	if err != .None { testing.expect(t,false); return }
	result := Joint_Results{clearance=0.25}
	job := Joint_Job{model=&m,result=&result}
	joint_prepare(&job)
	for gap in ([4]f64{0.2,0.25,0.26,-0.1}) {
		fit := joint_fills_opening(&job,m.bodies[0],{0,0,7},{1,0,0},{0,1,0},{0,0,1},{20+gap,9+gap},false)
		testing.expect(t,fit == (gap >= 0 && gap <= 0.25))
	}
	// The same footprint above the tip has no material crossing the opening.
	testing.expect(t,!joint_fills_opening(&job,m.bodies[0],{0,0,11},{1,0,0},{0,1,0},{0,0,1},{20,9},false))
	// A tab engaging only one end, shifted sideways but still the right width.
	for offset in ([3]f64{-0.1,0.1,0.3}) {
		fit := joint_fills_opening(&job,m.bodies[0],{10,offset,7},{1,0,0},{0,1,0},{0,0,1},{30,9},false)
		testing.expect(t,fit == (abs(offset)<=0.25))
	}
	// Only the near section of this receiver is occupied.
	testing.expect(t,joint_section_occupied(&job,1,{0,0,9},{1,0,0},{0,1,0},{0,0,1},{20,9},4,false))
}

@(test)
joint_selected_copy_test :: proc(t: ^testing.T) {
	app: App_State
	if !app_init(&app,true,0,nil,nil) { testing.expect(t,false); return }
	defer app_destroy(&app)
	testing.expect(t,app_execute_command(&app,Cmd_Load_Sample{name="tab_slots"}))
	snap := app_get_snapshot(&app)
	vs := &app.vector_space
	for lp in snap.model.loops {
		if lp.is_outer != 0 { continue }
		proj, err := project_planar_face(&snap.model,lp.face_id)
		testing.expect(t,err == .None)
		original := proj_pool_intern(&vs.proj_pool,proj)
		copies := len(vs.items)
		for id in 101..=102 {
			append(&vs.items,Flat_Item{id=u32(id),kind=.Part,proj_id=original,source_body_id=1,
				source_comp_idx=max(u32),source_face_id=lp.face_id})
		}
		testing.expect(t,app_execute_command(&app,Cmd_Select_Flat{flat_id=101}))
		testing.expect(t,app_execute_command(&app,Cmd_Detect_Tab_Slots{0}))
		testing.expect(t,vs.items[copies].proj_id != original && vs.items[copies+1].proj_id == original)
		testing.expect(t,app_execute_command(&app,Cmd_Detect_Tab_Slots{0.25}))
		testing.expect(t,vs.items[copies].proj_id == original && vs.items[copies+1].proj_id == original)
		find_row :: proc(b: ^UI_Box) -> ^UI_Box {
			if strings.contains(b.label,"Slot 1") { return b }
			for child := b.first; child != nil; child = child.next {
				if hit := find_row(child); hit != nil { return hit }
			}
			return nil
		}
		input := UI_Input{viewport_w=1440,viewport_h=820,dt=0.016}
		dl := Vector_2D_Draw_List{verts=app_vector_vertices(&app)}
		app_build_ui(&app,input,&dl)
		row := find_row(app.ui.root)
		if row == nil { testing.expect(t,false,"Missing slot row"); return }
		input.mouse_pos = {row.rect.x0+8,row.rect.y0+5}
		dl = Vector_2D_Draw_List{verts=app_vector_vertices(&app)}
		app_build_ui(&app,input,&dl)
		testing.expect_value(t,app.hovered_slot.flat_id,u32(101))
		testing.expect(t,dl.count >= dl.base_count+24)
		ref := app.hovered_slot
		input.mouse_pos = {}
		app_build_ui(&app,input,nil)
		testing.expect(t,app.hovered_slot.flat_id == FLAT_ITEM_NONE)
		testing.expect(t,app_execute_command(&app,Cmd_Remove_Slot(ref)))
		testing.expect(t,vs.items[copies].proj_id != original && vs.items[copies+1].proj_id == original)
		vector_refresh_holes(vs,snap)
		testing.expect(t,vs.items[copies].proj_id != original)
		testing.expect(t,app_execute_command(&app,Cmd_Undo{}))
		testing.expect(t,vs.items[copies].proj_id == original)
		// Activate by clicking a row, then exercise both box directions.
		input.mouse_pos = {row.rect.x0+8,row.rect.y0+5}
		input.mouse_left_dn,input.mouse_left = true,true
		app_build_ui(&app,input,nil)
		input.mouse_left_dn,input.mouse_left,input.mouse_left_up = false,false,true
		app_build_ui(&app,input,nil)
		_ = app_drain_commands(&app)
		if !app.slot_mode || len(app.slot_targets) != 1 { testing.expect(t,false,"Slot mode activation"); return }
		target := app.slot_targets[0]
		b := target.bounds
		center := (b.min+b.max)*0.5
		testing.expect(t,slot_pick(&app,center,0)==ref)
		testing.expect(t,!app_execute_command(&app,Cmd_Select_Flat{flat_id=102}))
		testing.expect(t,!slot_edit(&app,{box=true,point=b.min-{1,1},end=center,action=.Remove}))
		testing.expect(t,app_execute_command(&app,Cmd_Edit_Slots{box=true,point=center,end=b.min-{1,1},action=.Remove}))
		excluded := vs.items[copies].proj_id
		testing.expect(t,excluded != original && vs.items[copies+1].proj_id == original)
		// Use the same mouse path as the GUI, with an unselected copy beneath.
		vs.pan_mm = Vec2_f64{120,120}-center
		vs.zoom = 1
		input = UI_Input{viewport_w=1440,viewport_h=820,dt=0.016,mouse_pos=vector_mm_to_screen(vs,app.ui.vector_rect,center)}
		for shift in ([2]bool{true,false}) {
			input.shift,input.ctrl = shift,!shift
			input.mouse_left_dn,input.mouse_left,input.mouse_left_up = true,true,false
			app_gui_frame(&app,input)
			testing.expect(t,app.hovered_slot == ref)
			input.mouse_left_dn,input.mouse_left,input.mouse_left_up = false,false,true
			app_gui_frame(&app,input)
			testing.expect(t,(vs.items[copies].proj_id != excluded) == shift)
			testing.expect(t,app.slot_mode && vs.items[copies+1].proj_id == original)
		}
		testing.expect(t,app_execute_command(&app,Cmd_Edit_Slots{point=center,action=.Add}))
		testing.expect(t,app_execute_command(&app,Cmd_Edit_Slots{point=center}))
		testing.expect(t,vs.items[copies].proj_id == excluded)
		testing.expect(t,app_execute_command(&app,Cmd_Edit_Slots{action=.Reset}))
		testing.expect(t,vs.items[copies].proj_id == original)
		app_process_keyboard(&app,{key_count=1,keys={0={vk=VK_ESCAPE}}})
		_ = app_drain_commands(&app)
		testing.expect(t,!app.slot_mode && vs.items[copies].selected)
		testing.expect(t,app_execute_command(&app,Cmd_Remove_Slot(ref)))
		testing.expect(t,app_execute_command(&app,Cmd_Remove_Slot{102,ref.loop_index}))
		testing.expect(t,app_execute_command(&app,Cmd_Detect_Tab_Slots{0.25}))
		testing.expect(t,vs.items[copies].proj_id == original && vs.items[copies+1].proj_id == excluded)
		testing.expect(t,app_execute_command(&app,Cmd_Clear_Selection{}))
		testing.expect(t,slot_scope(&app) == .None)
		testing.expect(t,app_execute_command(&app,Cmd_Detect_Tab_Slots{0.25}))
		testing.expect(t,vs.items[copies+1].proj_id == original && slot_scope(&app) == .All)
		app_build_ui(&app,{viewport_w=1440,viewport_h=820,dt=0.016},nil)
		testing.expect(t,find_row(app.ui.root) != nil && !app.slot_mode)
		testing.expect(t,!vs.items[copies].selected && !vs.items[copies+1].selected)
		testing.expect(t,slot_transfer(&vs.proj_pool,excluded,original) == excluded)
		return
	}
	testing.expect(t,false)
}

@(test)
joint_projection_test :: proc(t: ^testing.T) {
	for paired in ([2]bool{true,false}) {
		raw := joint_sample(context.temp_allocator)
		m, err := brep_load_from_bytes(raw)
		testing.expect(t,err == .None)
		// Keep exactly the same opening but remove the mating part from detection.
		if !paired { m.bodies[0].flags |= BRP0_BODY_FLAG_FLAT_ONLY }
		snap, load_err := snapshot_create_from_bytes(raw,1,"slot projection")
		if load_err != .None { testing.expect(t,false); return }
		defer snapshot_destroy(snap,context.allocator)
		holes := 0
		for lp in snap.model.loops {
			if lp.is_outer != 0 { continue }
			proj, perr := project_planar_face(&snap.model,lp.face_id)
			testing.expect(t,perr == .None)
			for loop in proj.loops {
				testing.expect(t,loop.is_slot == (paired && !loop.is_outer))
				if !loop.is_outer { holes += 1 }
			}
		}
		testing.expect_value(t,holes,2)
	}
}

@(test)
joint_fusion_contacts_test :: proc(t: ^testing.T) {
	raw, read_err := os.read_entire_file("tests/golden/layflat_valid.brp0",context.temp_allocator)
	if read_err != nil { testing.expect(t,false); return }
	m, err := brep_load_from_bytes(raw)
	if err != .None { testing.expect(t,false); return }
	r := Joint_Results{clearance=0.25}
	if arena_init(&r.arena,mem.Megabyte) != .None { testing.expect(t,false); return }
	defer arena_destroy(&r.arena)
	job := Joint_Job{model=&m,result=&r}
	joint_prepare(&job)
	lane_run_inline(joint_worker,&job)

	// IDs identify the previously ambiguous cases in this specific golden dump.
	arc, cubic, stepped := 0,0,0
	testing.expect_value(t,len(r.items),103)
	for &j in r.items {
		testing.expect(t,j.status == .confirmed)
		switch j.tip {
		case 4970,4974,365,369,642,646,357,4435,634,4883,4925,4944,4948:
			testing.expect(t,j.kind == .through_slot && j.count == 4)
			arc += 1
		case 4985,4962:
			testing.expect(t,j.kind == .through_slot && j.count == 4)
			// The two fitted splines differ slightly on the mirrored parts.
			expected := j.tip == 4985 ? 8.696830075 : 8.696858820
			for c in j.contacts[:2] { testing.expect(t,abs(c.area-expected) < 1e-8) }
			cubic += 1
		case 2597,2573,2171,2147:
			testing.expect(t,j.kind == .open_slot && j.count == 3)
			testing.expect(t,abs(j.size.x-4.45) < 1e-8 && abs(j.center.y-57.775) < 1e-6)
			testing.expect(t,j.opening.x == 0 && abs(j.opening.y-3) < 1e-8)
			area := f64(0)
			for c in j.contacts[:j.count] { area += c.area }
			testing.expect(t,abs(area-35.7) < 1e-8)
			// Break one shared edge. One wall alone cannot establish the section.
			tip, _ := joint_tip(&job,j.tip)
			partial, _ := joint_match(&job,{j.tab,j.slot},tip,j.mouth)
			section, found := joint_section(&job,tip,partial)
			testing.expect(t,found && partial.status == .ambiguous)
			if found {
				id := partial.contacts[0].tab
				lp := m.loops[m.faces[id].loop_start]
				checked := false
				for ce in m.coedges[lp.coedge_start:][:lp.coedge_count] {
					adj, planar := joint_other(&job,ce.edge_id,id)
					if !planar || adj != j.contacts[0].tab && adj != j.contacts[2].tab { continue }
					if adj == partial.contacts[0].tab || adj == partial.contacts[1].tab { continue }
					saved := job.adjacent[ce.edge_id]
					job.adjacent[ce.edge_id] = {}
					_, still_found := joint_section(&job,tip,partial)
					job.adjacent[ce.edge_id] = saved
					testing.expect(t,!still_found)
					checked = true
					break
				}
				testing.expect(t,checked && section.wall != tip.wall)
			}
			stepped += 1
		}
	}
	testing.expect(t,arc == 13 && cubic == 2 && stepped == 4)
}

@(test)
joint_curve_limits_test :: proc(t: ^testing.T) {
	// x=t^3 and y=2t-0.5. The clipped integral is [t^4/2] from 1/4 to 3/4.
	m := BRP0_Model{
		nurbs_ctrls = []BRP0_Nurbs_Ctrl{{{0,-0.5,0},1},{{0,1.0/6,0},1},{{0,5.0/6,0},1},{{1,1.5,0},1}},
		nurbs_knots = []f64{0,0,0,0,1,1,1,1},
	}
	e := BRP0_Edge{curve_type=u32(Curve_Type.Nurbs),nurbs_degree=3,nurbs_ctrl_count=4,nurbs_knot_count=8}
	for i in 0 ..< 2 {
		area, ok := joint_cubic_area(&m,e,{},{1,0,0},{0,1,0},1,1)
		testing.expect(t,ok && abs(area-(i==0 ? 0.15625 : -0.15625)) < 1e-12)
		slice.reverse(m.nurbs_ctrls)
	}
	m.nurbs_ctrls[1].weight = 2
	_, rational := joint_cubic_area(&m,e,{},{1,0,0},{0,1,0},1,1)
	testing.expect(t,!rational)
	m.nurbs_ctrls[1].weight = 1
	_, crosses_side := joint_cubic_area(&m,e,{},{1,0,0},{0,1,0},0.5,1)
	testing.expect(t,!crosses_side)

	// Endpoints above the strip, but the lower semicircle enters it.
	m.faces = []BRP0_Face{{loop_count=1}}
	m.loops = []BRP0_Loop{{coedge_count=1,is_outer=1}}
	m.coedges = []BRP0_CoEdge{{}}
	m.edges = []BRP0_Edge{{curve_type=u32(Curve_Type.Arc),p0={0.5,1.25,0},p1={0,0,1},p2={1,0,0},radius=0.5,end_angle=math.PI}}
	_, remote := joint_patch_area(&m,0,{},{1,0,0},{0,1,0},1,1)
	m.edges[0].p1.z = -1
	_, cutting := joint_patch_area(&m,0,{},{1,0,0},{0,1,0},1,1)
	testing.expect(t,remote && !cutting)
}

@(test)
joint_occurrence_test :: proc(t: ^testing.T) {
	src, load_err := brep_load_from_bytes(joint_sample(context.temp_allocator))
	testing.expect(t,load_err == .None)
	b: BRP0_Builder
	brep_builder_init(&b)
	N :: 500
	for _ in 0 ..< N {
		edges := make([]u32,len(src.edges),context.temp_allocator)
		for bi in 0 ..< 2 { _ = brep_copy_branch_body(&b,&src,u32(bi),max(u32),max(u32),edges,nil) }
		for &body in src.bodies { body.bbox_min.x += 100; body.bbox_max.x += 100 }
		for &f in src.faces { f.origin.x += 100 }
		for &e in src.edges { e.p0.x += 100; e.p1.x += 100 }
	}
	m, err := brep_load_from_bytes(brep_builder_serialize(&b,context.temp_allocator))
	testing.expect(t,err == .None)
	pool: Worker_Pool
	if !worker_pool_init(&pool,2) { testing.expect(t,false); return }
	defer worker_pool_destroy(&pool)
	results: [2]Joint_Results
	defer arena_destroy(&results[0].arena)
	defer arena_destroy(&results[1].arena)
	for &r, i in results {
		if arena_init(&r.arena,mem.Megabyte) != .None { testing.expect(t,false); return }
		r.clearance = 0.25
		job := Joint_Job{model=&m,result=&r}
		timer := timer_start()
		joint_prepare(&job)
		prep := timer_elapsed_ms(timer)
		if i == 0 {
			lane_run_inline(joint_worker,&job)
		} else {
			testing.expect(t,worker_pool_dispatch_and_wait(&pool,{kind=.Custom,proc_fn=joint_worker,user_data=&job}))
		}
		fmt.printf("Tab slots bodies=%d lanes=%d prepare=%.3f ms total=%.3f ms\n",len(m.bodies),i+1,prep,timer_elapsed_ms(timer))
		testing.expect(t,len(job.pairs) == 2*N && len(r.items) == N)
		for j, k in r.items {
			testing.expect(t,j.tab == u32(2*k) && j.slot == u32(2*k+1) && j.status == .confirmed)
			if i == 1 && k < len(results[0].items) { testing.expect(t,j == results[0].items[k]) }
		}
	}
}
