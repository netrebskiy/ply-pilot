package main

import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"

// --- Exact 2D Planar Projection (Strict Right-Handed Basis + Coplanarity Check) ---

Planar_Basis :: struct {
	origin: Vec3_f64,
	u:      Vec3_f64,
	v:      Vec3_f64,
	n:      Vec3_f64,
}

Proj_Seg_Kind :: enum {
	Line,
	Arc,
	Circle,
	Polyline,
	Cubic_Bezier,
}

Proj_Segment :: struct {
	kind:        Proj_Seg_Kind,
	p0:          Vec2_f64,
	p1:          Vec2_f64,
	c1:          Vec2_f64, // for Cubic_Bezier
	c2:          Vec2_f64, // for Cubic_Bezier
	center:      Vec2_f64,
	radius:      f64,
	start_angle: f64, // radians in planar (u, v) frame
	end_angle:   f64,
	is_ccw:      bool,
	points:      []Vec2_f64, // for Polyline (Ellipse / fallback)
}

Cubic_Bezier_2D :: struct {
	p0: Vec2_f64,
	c1: Vec2_f64,
	c2: Vec2_f64,
	p1: Vec2_f64,
}

Proj_Layer :: enum u8 {
	Cut     = 0,
	Engrave = 1,
	Score   = 2,
}

Proj_Loop :: struct {
	is_slot: bool,
	is_outer: bool,
	is_open:  bool,
	layer:    Proj_Layer,
	group_id: u32,
	segments: [dynamic]Proj_Segment,
}

Proj_Face_2D :: struct {
	face_id: u32,
	basis:   Planar_Basis,
	bbox:    BBox2_f64,
	loops:   [dynamic]Proj_Loop,
}

Project_Error :: enum {
	None,
	Invalid_Face_ID,
	Face_Not_Planar,
	Degenerate_Face_Normal,
	Non_Coplanar_Point,
	Empty_Face,
}

planar_basis_from_face :: proc(face: BRP0_Face) -> (basis: Planar_Basis, ok: bool) {
	n, ok_n := normalize64(face.normal)
	if !ok_n {
		return {}, false
	}
	// Construct strict right-handed planar basis: NEVER trust upstream v_axis blindly!
	u_proj := face.u_axis - n * dot64(face.u_axis, n)
	u, ok_u := normalize64(u_proj)
	if !ok_u {
		fallback := Vec3_f64{1, 0, 0}
		if math.abs(dot64(fallback, n)) > 0.9 {
			fallback = Vec3_f64{0, 1, 0}
		}
		u, _ = normalize64(fallback - n * dot64(fallback, n))
	}
	v := cross64(n, u)
	return Planar_Basis{
		origin = face.origin,
		u      = u,
		v      = v,
		n      = n,
	}, true
}

bbox2_expand_point :: proc(b: ^BBox2_f64, p: Vec2_f64, initialized: ^bool) {
	if !initialized^ {
		b.min = p
		b.max = p
		initialized^ = true
		return
	}
	b.min = {min(b.min.x,p.x), min(b.min.y,p.y)}
	b.max = {max(b.max.x,p.x), max(b.max.y,p.y)}
}

normalize_angle_2pi :: proc(a: f64) -> f64 {
	two_pi := 2.0 * math.PI
	r := math.mod(a, two_pi)
	if r < 0 {
		r += two_pi
	}
	return r
}

// Check if cardinal angle `card` lies strictly within the swept arc from `a0` to `a1`
angle_in_arc_sweep :: proc(a0, a1, card: f64, is_ccw: bool) -> bool {
	span := normalize_angle_2pi(is_ccw ? a1-a0 : a0-a1)
	if span <= 1e-12 { span = 2*math.PI }
	rel := normalize_angle_2pi(is_ccw ? card-a0 : a0-card)
	return rel > 1e-12 && rel < span - 1e-12
}

bbox2_expand_arc :: proc(b: ^BBox2_f64, center: Vec2_f64, radius: f64, a0, a1: f64, is_ccw: bool, initialized: ^bool) {
	p0 := Vec2_f64{center.x + radius * math.cos(a0), center.y + radius * math.sin(a0)}
	p1 := Vec2_f64{center.x + radius * math.cos(a1), center.y + radius * math.sin(a1)}
	bbox2_expand_point(b, p0, initialized)
	bbox2_expand_point(b, p1, initialized)

	// Exact cardinal extrema: 0, pi/2, pi, 3*pi/2
	cardinals := [4]f64{0.0, 0.5 * math.PI, math.PI, 1.5 * math.PI}
	for c in cardinals {
		if angle_in_arc_sweep(a0, a1, c, is_ccw) {
			cp := Vec2_f64{center.x + radius * math.cos(c), center.y + radius * math.sin(c)}
			bbox2_expand_point(b, cp, initialized)
		}
	}
}

cubic_bezier_eval :: proc(p0, c1, c2, p1: Vec2_f64, t: f64) -> Vec2_f64 {
	u := 1.0 - t
	return p0 * (u * u * u) + c1 * (3.0 * u * u * t) + c2 * (3.0 * u * t * t) + p1 * (t * t * t)
}

bbox2_expand_cubic_bezier :: proc(b: ^BBox2_f64, p0, c1, c2, p1: Vec2_f64, initialized: ^bool) {
	bbox2_expand_point(b, p0, initialized)
	bbox2_expand_point(b, p1, initialized)

	// Exact extrema along each coordinate axis: solve B'(t) = 0 (3*(a*t^2 + 2*b*t + c) = 0)
	expand_axis_extrema :: proc(bbox: ^BBox2_f64, p0, c1, c2, p1: Vec2_f64, q0, q1, q2, q3: f64, init: ^bool) {
		a := -q0 + 3.0 * q1 - 3.0 * q2 + q3
		b2 := 2.0 * (q0 - 2.0 * q1 + q2)
		c := q1 - q0
		if math.abs(a) <= 1e-12 {
			if math.abs(b2) > 1e-12 {
				t := -c / b2
				if t > 1e-9 && t < 1.0 - 1e-9 {
					bbox2_expand_point(bbox, cubic_bezier_eval(p0, c1, c2, p1, t), init)
				}
			}
			return
		}
		disc := b2 * b2 - 4.0 * a * c
		if disc < 0.0 {
			return
		}
		sq := math.sqrt(disc)
		for s in ([2]f64{-1.0, 1.0}) {
			t := (-b2 + s * sq) / (2.0 * a)
			if t > 1e-9 && t < 1.0 - 1e-9 {
				bbox2_expand_point(bbox, cubic_bezier_eval(p0, c1, c2, p1, t), init)
			}
		}
	}

	expand_axis_extrema(b, p0, c1, c2, p1, p0.x, c1.x, c2.x, p1.x, initialized)
	expand_axis_extrema(b, p0, c1, c2, p1, p0.y, c1.y, c2.y, p1.y, initialized)
}

cubic_bezier_flatten :: proc(p0, c1, c2, p1: Vec2_f64, tol: f64, out: ^[dynamic]Vec2_f64, depth: int = 0) {
	if depth < 10 && max(point_to_segment_dist2d(c1, p0, p1), point_to_segment_dist2d(c2, p0, p1)) > tol {
		p01 := (p0 + c1) * 0.5
		p12 := (c1 + c2) * 0.5
		p23 := (c2 + p1) * 0.5
		p012 := (p01 + p12) * 0.5
		p123 := (p12 + p23) * 0.5
		mid := (p012 + p123) * 0.5
		cubic_bezier_flatten(p0, p01, p012, mid, tol, out, depth + 1)
		cubic_bezier_flatten(mid, p123, p23, p1, tol, out, depth + 1)
		return
	}
	append(out, p1)
}

// --- Strict Plate Eligibility & Front/Back Analysis ---

// Fusion may omit display meshes for hidden flat solids. Recognize a swept
// side only when both spline rails agree through the entire sheet thickness.
flat_spline_wall :: proc(m: ^BRP0_Model, f: BRP0_Face, axis: Vec3_f64, lo, hi: f64) -> bool {
	if f.loop_count != 1 { return false }
	l := m.loops[f.loop_start]
	if l.is_outer == 0 || l.coedge_count != 4 { return false }
	edges: [4]BRP0_Edge
	for i in 0..<4 { edges[i] = m.edges[m.coedges[int(l.coedge_start)+i].edge_id] }
	start := Curve_Type(edges[0].curve_type) == .Line ? 1 : 0
	a, b := edges[start], edges[start+2]
	if Curve_Type(a.curve_type) != .Nurbs || b.curve_type != a.curve_type { return false }
	// Bound subdivision independently of knot spacing. Walk both polylines at
	// shared distances along the curve, including every vertex of either rail.
	basis, ok := planar_basis_from_face(BRP0_Face{normal=axis})
	if !ok { return false }
	first, last := lo, hi
	if a.nurbs_ctrl_count == 0 { return false }
	if dot64(m.nurbs_ctrls[a.nurbs_ctrl_start].pos,axis) > (hi+lo)*0.5 { first,last = hi,lo }
	offset := axis*(last-first)
	rails: [2][]Vec2_f64
	for e,i in ([2]BRP0_Edge{a,b}) {
		n,p := int(e.nurbs_ctrl_count),int(e.nurbs_degree)
		if p < 1 || p >= n || p > 16 || n > 512 || int(e.nurbs_knot_count) != n+p+1 { return false }
		k := m.nurbs_knots[e.nurbs_knot_start:][:n+p+1]
		if k[n] <= k[p] { return false }
		for v,j in k {
			if j > 0 && v < k[j-1] || j < p && v != k[p] || j > n && v != k[n] { return false }
		}
		for c in m.nurbs_ctrls[e.nurbs_ctrl_start:][:n] {
			if c.weight <= 0 || math.abs(dot64(c.pos,axis)-(i == 0 ? first : last)) > COPLANAR_TOL_MM { return false }
		}
		reverse := i == 1 && length64(brep_eval_edge(m,a,0)+offset-brep_eval_edge(m,b,0)) > COPLANAR_TOL_MM
		pts, valid := brep_tessellate_curve_2d(m,e,basis,{},false,reverse,COPLANAR_TOL_MM/10,context.temp_allocator,2048)
		if !valid { return false }
		rails[i] = pts
	}
	left,right := rails[0],rails[1]
	xp,yp := left[0],right[0]
	for {
		if draw_len(xp-yp) > COPLANAR_TOL_MM*0.8 { return false }
		if len(left)==1 && len(right)==1 { break }
		if len(left)==1 { right=right[1:]; yp=right[0]; continue }
		if len(right)==1 { left=left[1:]; xp=left[0]; continue }
		dx,dy := left[1]-xp,right[1]-yp
		lx,ly := draw_len(dx),draw_len(dy)
		if lx <= ly { left=left[1:]; xp=left[0] } else { xp += dx*(ly/lx) }
		if ly <= lx { right=right[1:]; yp=right[0] } else { yp += dy*(lx/ly) }
	}
	// A stretched triangle can tilt even though all its samples are on the
	// extrusion. Check actual wall samples, including interior rows.
	if int(f.mesh_index_count)*len(rails[0]) > 2_000_000 { return false }
	for idx in m.mesh_indices[f.mesh_index_start:][:f.mesh_index_count] {
		v := m.mesh_verts[idx]
		q := Vec3_f64(v.pos)
		d := dot64(q,axis)
		if d < lo-COPLANAR_TOL_MM || d > hi+COPLANAR_TOL_MM { return false }
		pt := planar_project_point_ortho(basis,q)
		found := false
		for r,j in rails[0][1:] {
			if point_to_segment_dist2d(pt,rails[0][j],r) <= COPLANAR_TOL_MM { found=true; break }
		}
		if !found { return false }
	}
	n := int(a.nurbs_ctrl_count)
	x := m.nurbs_ctrls[a.nurbs_ctrl_start:][:n]
	ends: [2]bool
	for i in 0..<2 {
		e := edges[1-start+2*i]
		if Curve_Type(e.curve_type) != .Line { return false }
		from, to := e.p0, e.p1
		if dot64(to-from,offset) < 0 { from, to = to, from }
		j := length64(from-x[0].pos) <= COPLANAR_TOL_MM ? 0 : 1
		if length64(from-x[j*(n-1)].pos) > COPLANAR_TOL_MM ||
		   length64(to-from-offset) > COPLANAR_TOL_MM { return false }
		ends[j] = true
	}
	return ends[0] && ends[1]
}

// Legacy Fusion coedge directions can disagree with the serialized curves.
// Integrate the same connected loops that Send Flat cuts, independent of winding.
flat_skin_area :: proc(m: ^BRP0_Model, id: u32) -> f64 {
	proj, err := project_planar_face(m,id)
	if err != .None { return m.faces[id].area }
	area: f64
	for loop in proj.loops {
		a: f64
		for e,i in loop.segments {
			next := loop.segments[(i+1)%len(loop.segments)]
			if !score_pt_near(e.p1,next.p0) { return m.faces[id].area }
			switch e.kind {
			case .Line: a += draw_cross(e.p0,e.p1)/2
			case .Arc:
				sweep := normalize_angle_2pi(e.is_ccw ? e.end_angle-e.start_angle : e.start_angle-e.end_angle)
				segment := e.radius*e.radius*(sweep-math.sin(sweep))/2
				a += draw_cross(e.p0,e.p1)/2 + (e.is_ccw ? segment : -segment)
			case .Circle: a += math.PI*e.radius*e.radius
			case .Polyline: a += math.PI*math.abs(draw_cross(e.c1,e.c2)) // ellipse
			case .Cubic_Bezier:
				// Integral of (x dy - y dx)/2 in the Bernstein basis.
				a += (6*draw_cross(e.p0,e.c1)+3*draw_cross(e.p0,e.c2)+draw_cross(e.p0,e.p1)+
				      3*draw_cross(e.c1,e.c2)+3*draw_cross(e.c1,e.p1)+6*draw_cross(e.c2,e.p1))/20
			}
		}
		area += loop.is_outer ? math.abs(a) : -math.abs(a)
	}
	return area > 0 ? area : m.faces[id].area
}

// Pair opposed through walls belonging to the same inner contour. Measure
// their separation at both skins, without running assembly joint detection.
flat_slot_issue :: proc(m: ^BRP0_Model, body: BRP0_Body, skin: u32, axis: Vec3_f64, lo: f64) -> Component_Analysis {
	Wall :: struct { face: u32, previous: int, normal,top,bottom: Vec3_f64 }
	walls := make([dynamic]Wall,context.temp_allocator)
	inner := make(map[u32]u32,context.temp_allocator)
	f := m.faces[skin]
	if f.loop_count < 2 { return {} }
	heads := make([]int,f.loop_count,context.temp_allocator)
	for li in f.loop_start..<f.loop_start+f.loop_count {
		l := m.loops[li]
		if l.is_outer != 0 { continue }
		for c in m.coedges[l.coedge_start:][:l.coedge_count] { inner[c.edge_id] = li-f.loop_start }
	}
	for fi in body.face_start..<body.face_start+body.face_count {
		side := m.faces[fi]
		if Surface_Type(side.surface_type) != .Plane || side.loop_count != 1 { continue }
		n,ok := normalize64(side.normal-axis*dot64(side.normal,axis))
		if !ok { continue }
		l := m.loops[side.loop_start]
		w := Wall{face=fi,normal=n}
		loop: u32
		top,bottom := false,false
		for c in m.coedges[l.coedge_start:][:l.coedge_count] {
			e := m.edges[c.edge_id]
			if Curve_Type(e.curve_type) != .Line { continue }
			if li,shared := inner[c.edge_id]; shared {
				loop,w.top,top = li,(e.p0+e.p1)/2,true
			} else if math.abs(dot64(e.p0,axis)-lo) <= COPLANAR_TOL_MM && math.abs(dot64(e.p1,axis)-lo) <= COPLANAR_TOL_MM {
				w.bottom,bottom = (e.p0+e.p1)/2,true
			}
		}
		if !top || !bottom { continue }
		w.previous = heads[loop]
		for index := w.previous; index != 0; index = walls[index-1].previous {
			other := walls[index-1]
			if dot64(n,other.normal) > -0.999999 { continue }
			a,b := dot64(n,other.top-w.top),dot64(n,other.bottom-w.bottom)
			if min(a,b)>0 && math.abs(a-b)>COPLANAR_TOL_MM {
				return {rejection=.Tapered_Slot,issue_faces={other.face,fi},opening_mm={min(a,b),max(a,b)}}
			}
		}
		append(&walls,w)
		heads[loop] = len(walls)
	}
	return {}
}

mesh_depth_range :: proc(m: ^BRP0_Model, indices: []u32, axis: Vec3_f64) -> (lo,hi: f64) {
	lo,hi = max(f64),-max(f64)
	for idx in indices {
		d := dot64(Vec3_f64(m.mesh_verts[idx].pos),axis)
		lo,hi = min(lo,d),max(hi,d)
	}
	return
}

flat_mesh_wall :: proc(m: ^BRP0_Model, f: BRP0_Face, axis: Vec3_f64, lo, hi: f64) -> bool {
	indices := m.mesh_indices[f.mesh_index_start:][:f.mesh_index_count]
	// The loader validates all indices and requires complete triangles.
	tilt := f64(-1)
	for i := 0; i < len(indices); i += 3 {
		a := Vec3_f64(m.mesh_verts[indices[i]].pos)
		b := Vec3_f64(m.mesh_verts[indices[i+1]].pos)
		c := Vec3_f64(m.mesh_verts[indices[i+2]].pos)
		n := cross64(b-a,c-a)
		if size := length64(n); size > 1e-10 {
			tilt = max(tilt,math.abs(dot64(n/size,axis)))
		}
	}
	if tilt < 0 {
		// Degenerate triangles can still carry usable vertex normals.
		for idx in indices {
			n,ok := normalize64(Vec3_f64(m.mesh_verts[idx].normal))
			if !ok { return false }
			tilt = max(tilt,math.abs(dot64(n,axis)))
		}
	}
	if tilt <= 0.025 { return true }
	if tilt <= 0.15 {
		low,high := mesh_depth_range(m,indices,axis)
		if (high-low)*(tilt/math.sqrt(1-tilt*tilt)) <= 0.05 { return true }
	}
	return flat_spline_wall(m,f,axis,lo,hi)
}

brep_analyze_component :: proc(model: ^BRP0_Model, comp_idx: int) -> Component_Analysis {
	comp := model.components[comp_idx]
	res := Component_Analysis{
		default_front_face = max(u32),
		default_back_face  = max(u32),
		has_score          = comp.score_body_count > 0,
	}
	if comp.flat_body_id == max(u32) {
		res.rejection = .No_Flat_Body
		return res
	}

	body := model.bodies[comp.flat_body_id]
	cand_axes := make([dynamic]Vec3_f64, 0, 8, context.temp_allocator)
	for fi in body.face_start ..< body.face_start + body.face_count {
		f := model.faces[fi]
		if Surface_Type(f.surface_type) != .Plane || f.loop_count == 0 { continue }
		fn, ok := normalize64(f.normal)
		if !ok { continue }
		dup := false
		for ax in cand_axes {
			if math.abs(dot64(fn, ax)) > 0.9999 {
				dup = true
				break
			}
		}
		if !dup {
			append(&cand_axes, fn)
		}
	}

	best_area: f64 = -1.0
	best_recessed := false
	any_parallel_pair := false
	issue: Component_Analysis
	issue_area: f64

	for axis in cand_axes {
		d_max, d_min := -max(f64), max(f64)
		for fi in body.face_start ..< body.face_start + body.face_count {
			f := model.faces[fi]
			if Surface_Type(f.surface_type) != .Plane || f.loop_count == 0 { continue }
			fn, ok := normalize64(f.normal)
			if !ok { continue }
			dp := dot64(fn, axis)
			d := dot64(f.origin, axis)
			if dp > 0.9999 {
				d_max = max(d_max,d)
			} else if dp < -0.9999 {
				d_min = min(d_min,d)
			}
		}
		if d_max <= d_min { continue }
		thickness := d_max - d_min
		if thickness <= 0.2 { continue }
		any_parallel_pair = true

		pos_fid := max(u32)
		neg_fid := max(u32)
		pos_best_area: f64 = -1.0
		neg_best_area: f64 = -1.0
		pos_area_sum: f64 = 0
		neg_area_sum: f64 = 0
		pos_engr, neg_engr: u32

		for fi in body.face_start ..< body.face_start + body.face_count {
			f := model.faces[fi]
			if Surface_Type(f.surface_type) != .Plane || f.loop_count == 0 { continue }
			fn, ok := normalize64(f.normal)
			if !ok { continue }
			dp := dot64(fn, axis)
			d := dot64(f.origin, axis)
			if dp > 0.9999 && math.abs(d - d_max) <= 1e-2 {
				pos_area_sum += f.area
				if f.area > pos_best_area {
					pos_best_area = f.area
					pos_fid = fi
				}
			} else if dp < -0.9999 && math.abs(d - d_min) <= 1e-2 {
				neg_area_sum += f.area
				if f.area > neg_best_area {
					neg_best_area = f.area
					neg_fid = fi
				}
			}
		}

		if pos_fid == max(u32) || neg_fid == max(u32) { continue }

		// Strict validation of EVERY face on flat_body (tolerant of CAD slivers and tiny joinery bevels)
		plate_area := max(pos_area_sum, neg_area_sum)
		sliver_area_tol := min(f64(0.05), plate_area * 1e-3)
		recessed := false
		total_side_area: f64 = 0.0
		minor_angled_area: f64 = 0.0
		steep_angled_area: f64 = 0.0
		axis_ok := true
		for fi in body.face_start ..< body.face_start + body.face_count {
			f := model.faces[fi]
			is_sliver := f.area <= sliver_area_tol
			switch Surface_Type(f.surface_type) {
			case .Plane:
				fn, ok := normalize64(f.normal)
				if !ok {
					if is_sliver { continue }
					axis_ok = false
					break
				}
				dp := dot64(fn, axis)
				adp := math.abs(dp)
				if adp > 0.999 {
					d := dot64(f.origin, axis)
					axis_ok = is_sliver || (d >= d_min - 1e-2 && d <= d_max + 1e-2)
					// Tab tips can bound a wide wall while the rest of that
					// side sits inside the slab. Engraving floors are expected.
					depth := dp > 0 ? d_max-d : d-d_min
					if f.loop_count > 0 && math.abs(depth-ENGRAVE_DEPTH_MM) <= ENGRAVE_DEPTH_TOL_MM {
						if dp > 0 { pos_engr += 1 } else { neg_engr += 1 }
					} else if !is_sliver && depth > COPLANAR_TOL_MM {
						recessed = true
					}
				} else if adp <= 1e-3 {
					total_side_area += f.area
				} else {
					if is_sliver { continue }
					total_side_area += f.area
					if adp <= 0.10 && thickness * (adp / math.sqrt(1 - adp*adp)) <= 0.35 {
						minor_angled_area += f.area
					} else if adp <= 0.55 {
						steep_angled_area += f.area
					} else {
						axis_ok = false
					}
				}
			case .Cylinder:
				if is_sliver { continue }
				fn, ok := normalize64(f.normal)
				if !ok || math.abs(dot64(fn, axis)) <= 0.999 {
					if plate_area > issue_area && f.mesh_index_count >= 3 {
						low,high := mesh_depth_range(model,model.mesh_indices[f.mesh_index_start:][:f.mesh_index_count],axis)
						on_min := math.abs(low-d_min) <= COPLANAR_TOL_MM
						on_max := math.abs(high-d_max) <= COPLANAR_TOL_MM
						if on_min != on_max && high-low > COPLANAR_TOL_MM && high-low < thickness-COPLANAR_TOL_MM {
							issue = {rejection=.Partial_Curved_Cut,issue_faces={fi,fi}}
							issue_area = plate_area
						}
					}
					axis_ok = false
				} else {
					total_side_area += f.area
				}
			case .Nurbs, .Other:
				if f.mesh_index_count == 0 {
					axis_ok = comp.flags & BRP0_COMP_FLAG_SHEET_METAL != 0 &&
					          body.flags & BRP0_BODY_FLAG_FLAT_ONLY != 0 && flat_spline_wall(model,f,axis,d_min,d_max)
				} else {
					axis_ok = flat_mesh_wall(model,f,axis,d_min,d_max)
				}
				total_side_area += f.area
			case .Cone, .Sphere, .Torus:
				axis_ok = false
			}
			if !axis_ok { break }
		}
		if !axis_ok { continue }
		angled_area := minor_angled_area + steep_angled_area
		if angled_area > 0 {
			// Only angled candidates need an area balance check.
			pos_area_sum += flat_skin_area(model,pos_fid)-pos_best_area
			neg_area_sum += flat_skin_area(model,neg_fid)-neg_best_area
			plate_area = max(pos_area_sum,neg_area_sum)
			if slot := flat_slot_issue(model,body,pos_fid,axis,d_min); slot.rejection != .None {
				if plate_area > issue_area { issue,issue_area = slot,plate_area }
				continue
			}
			face_area_diff_frac := math.abs(pos_area_sum - neg_area_sum) / max(plate_area, 1e-9)
			if face_area_diff_frac > 0.02 ||
			   angled_area > 0.25 * total_side_area ||
			   steep_angled_area > 0.03 * total_side_area ||
			   steep_angled_area > 0.02 * plate_area {
				continue
			}
		}

		has_engr := pos_engr + neg_engr > 0
		better_pair := recessed != best_recessed ? !recessed : plate_area > best_area
		if !res.lay_flattable || (has_engr != res.has_engrave ? has_engr : better_pair) {
			best_area = plate_area
			best_recessed = recessed
			// Prefer the engraved side. Break ties by world +Z, then +Y, then +X.
			use_pos_front := pos_engr > 0
			if (pos_engr > 0) == (neg_engr > 0) {
				facing := axis.z
				if math.abs(facing) <= 1e-6 { facing = axis.y }
				if math.abs(facing) <= 1e-6 { facing = axis.x }
				use_pos_front = facing > 0
			}
			res.lay_flattable = true
			res.thickness_mm = thickness
			res.default_front_face = use_pos_front ? pos_fid : neg_fid
			res.default_back_face = use_pos_front ? neg_fid : pos_fid
			res.front_normal = use_pos_front ? axis : -axis
			res.engrave_face_count = use_pos_front ? pos_engr : neg_engr
			res.has_engrave = has_engr
		}
	}

	// A smaller pair of end faces cannot rescue a damaged broad skin.
	if issue.rejection != .None && issue_area > best_area {
		issue.default_front_face,issue.default_back_face = max(u32),max(u32)
		issue.has_score = res.has_score
		return issue
	}
	if !res.lay_flattable {
		res.rejection = any_parallel_pair ? .Angled_Or_Curved_Faces : .No_Parallel_Pair
	}
	return res
}

planar_project_point_on_plane :: proc(basis: Planar_Basis, plane_origin: Vec3_f64, pt: Vec3_f64, tol: f64 = COPLANAR_TOL_MM) -> (p2: Vec2_f64, ok: bool) {
	if math.abs(dot64(pt - plane_origin, basis.n)) > tol {
		return {}, false
	}
	return planar_project_point_ortho(basis,pt), true
}

planar_project_point_ortho :: proc(basis: Planar_Basis, pt: Vec3_f64) -> Vec2_f64 {
	d := pt - basis.origin
	return Vec2_f64{dot64(d, basis.u), dot64(d, basis.v)}
}

point_to_segment_dist2d :: proc(p, a, b: Vec2_f64) -> f64 {
	ab := b - a
	len2 := ab.x * ab.x + ab.y * ab.y
	if len2 <= 1e-18 {
		return math.hypot(p.x - a.x, p.y - a.y)
	}
	t := clamp_f64(((p.x - a.x) * ab.x + (p.y - a.y) * ab.y) / len2, 0.0, 1.0)
	proj := Vec2_f64{a.x + ab.x * t, a.y + ab.y * t}
	return math.hypot(p.x - proj.x, p.y - proj.y)
}

Nurbs_Subdiv_Ctx :: struct {
	limit:          int,
	model:          ^BRP0_Model,
	edge:           BRP0_Edge,
	basis:          Planar_Basis,
	plane_origin:   Vec3_f64,
	check_coplanar: bool,
	tol_mm:         f64,
	out:            ^[dynamic]Vec2_f64,
}

proj_curve_pt_2d :: proc(ctx: ^Nurbs_Subdiv_Ctx, pt3: Vec3_f64) -> (Vec2_f64, bool) {
	if ctx.check_coplanar {
		return planar_project_point_on_plane(ctx.basis, ctx.plane_origin, pt3)
	}
	return planar_project_point_ortho(ctx.basis, pt3), true
}

nurbs_subdiv_span :: proc(ctx: ^Nurbs_Subdiv_Ctx, u0, u1: f64, p0, p1: Vec2_f64, depth: int) -> bool {
	du := u1 - u0
	q1 := u0 + 0.25 * du
	um := u0 + 0.50 * du
	q3 := u0 + 0.75 * du
	pq1, ok1 := proj_curve_pt_2d(ctx, brep_eval_nurbs_at_u(ctx.model, ctx.edge, q1))
	pm, okm := proj_curve_pt_2d(ctx, brep_eval_nurbs_at_u(ctx.model, ctx.edge, um))
	pq3, ok3 := proj_curve_pt_2d(ctx, brep_eval_nurbs_at_u(ctx.model, ctx.edge, q3))
	if !ok1 || !okm || !ok3 {
		return false
	}
	err := max(
		point_to_segment_dist2d(pq1, p0, p1),
		max(point_to_segment_dist2d(pm, p0, p1), point_to_segment_dist2d(pq3, p0, p1)),
	)
	v0 := pm - p0
	v1 := p1 - pm
	sharp_turn := (v0.x * v1.x + v0.y * v1.y) < 0.0
	if err > ctx.tol_mm && depth >= NURBS_MAX_SUBDIV_DEPTH { return false }
	if depth < NURBS_MAX_SUBDIV_DEPTH && (err > ctx.tol_mm || sharp_turn) {
		if !nurbs_subdiv_span(ctx, u0, um, p0, pm, depth + 1) { return false }
		if !nurbs_subdiv_span(ctx, um, u1, pm, p1, depth + 1) { return false }
		return true
	}
	if len(ctx.out^) >= ctx.limit { return false }
	append(ctx.out, p1)
	return true
}

brep_tessellate_curve_2d :: proc(
	model: ^BRP0_Model,
	edge: BRP0_Edge,
	basis: Planar_Basis,
	plane_origin: Vec3_f64,
	check_coplanar: bool,
	opposed: bool,
	tol_mm: f64 = NURBS_CHORD_TOL_MM,
	allocator := context.temp_allocator,
	limit := max(int),
) -> (pts: []Vec2_f64, ok: bool) {
	out := make([dynamic]Vec2_f64, 0, 32, context.temp_allocator)
	ctx := Nurbs_Subdiv_Ctx{
		limit = limit,
		model          = model,
		edge           = edge,
		basis          = basis,
		plane_origin   = plane_origin,
		check_coplanar = check_coplanar,
		tol_mm         = max(tol_mm, 1e-4),
		out            = &out,
	}

	switch Curve_Type(edge.curve_type) {
	case .Ellipse:
		max_r := max(edge.radius, edge.minor_radius)
		cos_v := clamp_f64(1.0 - ctx.tol_mm / max(max_r, 0.1), -1.0, 1.0)
		dth := 2.0 * math.acos(cos_v)
		if dth <= 0 { return nil, false }
		// Quarter samples also provide the exact axes used by the SVG emitter.
		segs := 4 * max(8, int(math.ceil(0.5 * math.PI / dth)))
		for s in 0 ..= segs {
			t := f64(s) / f64(segs)
			p2, okp := proj_curve_pt_2d(&ctx, brep_eval_edge(model, edge, t))
			if !okp { return nil, false }
			append(&out, p2)
		}

	case .Nurbs:
		n := int(edge.nurbs_ctrl_count)
		p := int(edge.nurbs_degree)
		if n == 0 {
			return nil, false
		}
		ctrls := model.nurbs_ctrls[edge.nurbs_ctrl_start : edge.nurbs_ctrl_start + edge.nurbs_ctrl_count]
		knots := model.nurbs_knots[edge.nurbs_knot_start : edge.nurbs_knot_start + edge.nurbs_knot_count]
		if len(knots) < n + p + 1 || p <= 0 {
			p0, ok0 := proj_curve_pt_2d(&ctx, ctrls[0].pos)
			p1, ok1 := proj_curve_pt_2d(&ctx, ctrls[n - 1].pos)
			if !ok0 || !ok1 { return nil, false }
			append(&out, p0, p1)
		} else {
			reserve(&out, max(16, (n - p) * 4))
			p_start, ok_s := proj_curve_pt_2d(&ctx, brep_eval_nurbs_at_u(model, edge, knots[p]))
			if !ok_s { return nil, false }
			append(&out, p_start)
			for k in p ..< n {
				u0 := knots[k]
				u1 := knots[k + 1]
				if u1 - u0 <= 1e-12 {
					continue
				}
				p1, ok1 := proj_curve_pt_2d(&ctx, brep_eval_nurbs_at_u(model, edge, u1))
				if !ok1 { return nil, false }
				p0 := out[len(out) - 1]
				if !nurbs_subdiv_span(&ctx, u0, u1, p0, p1, 0) {
					return nil, false
				}
			}
		}

	case .Line, .Arc, .Circle:
		return nil, false
	}

	if len(out) < 2 {
		return nil, false
	}
	if opposed {
		slice.reverse(out[:])
	}
	if allocator == context.temp_allocator { return out[:], true }
	return slice.clone(out[:],allocator), true
}

Nurbs_Hermite_Ctx :: struct {
	model:          ^BRP0_Model,
	edge:           BRP0_Edge,
	basis:          Planar_Basis,
	plane_origin:   Vec3_f64,
	check_coplanar: bool,
	u_span_total:   f64,
	out:            ^[dynamic]Cubic_Bezier_2D,
}

nurbs_hermite_proj :: proc(ctx: ^Nurbs_Hermite_Ctx, u: f64) -> (Vec2_f64, bool) {
	pt3 := brep_eval_nurbs_at_u(ctx.model, ctx.edge, u)
	if ctx.check_coplanar {
		return planar_project_point_on_plane(ctx.basis, ctx.plane_origin, pt3)
	}
	return planar_project_point_ortho(ctx.basis, pt3), true
}

nurbs_hermite_subdiv :: proc(ctx: ^Nurbs_Hermite_Ctx, u0, u1: f64, p0, p1: Vec2_f64, depth: int) -> bool {
	du := u1 - u0
	h := min(1e-4 * du, 1e-5 * max(ctx.u_span_total, 1.0))
	if h <= 1e-12 {
		append(ctx.out, Cubic_Bezier_2D{p0 = p0, c1 = p0, c2 = p1, p1 = p1})
		return true
	}
	p0_h1, ok01 := nurbs_hermite_proj(ctx, u0 + h)
	p0_h2, ok02 := nurbs_hermite_proj(ctx, u0 + 2.0 * h)
	p1_h1, ok11 := nurbs_hermite_proj(ctx, u1 - h)
	p1_h2, ok12 := nurbs_hermite_proj(ctx, u1 - 2.0 * h)
	if !ok01 || !ok02 || !ok11 || !ok12 {
		return false
	}
	t0 := (p0 * -3.0 + p0_h1 * 4.0 - p0_h2) / (2.0 * h)
	t1 := (p1 * 3.0 - p1_h1 * 4.0 + p1_h2) / (2.0 * h)
	c1 := p0 + t0 * (du / 3.0)
	c2 := p1 - t1 * (du / 3.0)

	max_err: f64 = 0.0
	pm := Vec2_f64{}
	for f in ([3]f64{0.25, 0.5, 0.75}) {
		ref, ok_r := nurbs_hermite_proj(ctx, u0 + f * du)
		if !ok_r { return false }
		if f == 0.5 { pm = ref }
		est := cubic_bezier_eval(p0, c1, c2, p1, f)
		d := math.hypot(ref.x - est.x, ref.y - est.y)
		if d > max_err { max_err = d }
	}
	if max_err > 0.01 {
		if depth >= NURBS_MAX_SUBDIV_DEPTH { return false }
		um := 0.5 * (u0 + u1)
		if !nurbs_hermite_subdiv(ctx, u0, um, p0, pm, depth + 1) { return false }
		if !nurbs_hermite_subdiv(ctx, um, u1, pm, p1, depth + 1) { return false }
		return true
	}
	append(ctx.out, Cubic_Bezier_2D{p0 = p0, c1 = c1, c2 = c2, p1 = p1})
	return true
}

brep_nurbs_to_cubic_beziers_2d :: proc(
	model: ^BRP0_Model,
	edge: BRP0_Edge,
	basis: Planar_Basis,
	plane_origin: Vec3_f64,
	check_coplanar: bool,
	opposed: bool,
	allocator := context.temp_allocator,
) -> (beziers: []Cubic_Bezier_2D, ok: bool) {
	n := int(edge.nurbs_ctrl_count)
	p := int(edge.nurbs_degree)
	if n == 0 {
		return nil, false
	}
	ctrls := model.nurbs_ctrls[edge.nurbs_ctrl_start : edge.nurbs_ctrl_start + edge.nurbs_ctrl_count]
	knots := model.nurbs_knots[edge.nurbs_knot_start : edge.nurbs_knot_start + edge.nurbs_knot_count]

	out := make([dynamic]Cubic_Bezier_2D, 0, max(8, n), context.temp_allocator)
	sub_ctx := Nurbs_Hermite_Ctx{
		model          = model,
		edge           = edge,
		basis          = basis,
		plane_origin   = plane_origin,
		check_coplanar = check_coplanar,
		out            = &out,
	}

	if len(knots) < n + p + 1 || p <= 0 {
		// Fallback straight cubic when knot vector is invalid
		c0 := check_coplanar ? Vec2_f64{} : planar_project_point_ortho(basis, ctrls[0].pos)
		c1 := check_coplanar ? Vec2_f64{} : planar_project_point_ortho(basis, ctrls[n - 1].pos)
		if check_coplanar {
			ok_a, ok_b: bool
			c0, ok_a = planar_project_point_on_plane(basis, plane_origin, ctrls[0].pos)
			c1, ok_b = planar_project_point_on_plane(basis, plane_origin, ctrls[n - 1].pos)
			if !ok_a || !ok_b { return nil, false }
		}
		append(&out, Cubic_Bezier_2D{p0 = c0, c1 = c0, c2 = c1, p1 = c1})
	} else {
		u_min := knots[p]
		u_max := knots[n]
		sub_ctx.u_span_total = u_max - u_min

		is_clamped := math.abs(knots[0] - u_min) <= 1e-12 && math.abs(knots[n + p] - u_max) <= 1e-12
		is_non_rational := true
		for c in ctrls {
			if math.abs(c.weight - 1.0) > 1e-6 {
				is_non_rational = false
				break
			}
		}

		if is_clamped && is_non_rational && (p == 2 || p == 3) {
			// Exact Boehm knot insertion -> piecewise Bezier segments (degree 2 or 3)
			ctrl2d := make([dynamic]Vec2_f64, n, context.temp_allocator)
			for i in 0 ..< n {
				if check_coplanar {
					pt, okp := planar_project_point_on_plane(basis, plane_origin, ctrls[i].pos)
					if !okp { return nil, false }
					ctrl2d[i] = pt
				} else {
					ctrl2d[i] = planar_project_point_ortho(basis, ctrls[i].pos)
				}
			}
			U := make([dynamic]f64, len(knots), context.temp_allocator)
			copy(U[:], knots)

			interior_vals := make([dynamic]f64, 0, n, context.temp_allocator)
			for ki in p + 1 ..< n {
				uv := knots[ki]
				if uv <= u_min + 1e-12 || uv >= u_max - 1e-12 { continue }
				if len(interior_vals) == 0 || math.abs(uv - interior_vals[len(interior_vals) - 1]) > 1e-12 {
					append(&interior_vals, uv)
				}
			}

			new_q := make([dynamic]Vec2_f64, 0, n * p, context.temp_allocator)
			for uv_raw in interior_vals {
				uv := uv_raw
				mult := 0
				for ui in p ..< len(U) - p {
					if math.abs(U[ui] - uv) <= 1e-12 {
						if mult == 0 { uv = U[ui] }
						mult += 1
					}
				}
				for mult < p {
					k := p
					for ui in p ..< len(ctrl2d) {
						if U[ui] <= uv + 1e-12 {
							k = ui
						}
					}
					clear(&new_q)
					resize(&new_q, len(ctrl2d) + 1)
					for i in 0 ..= k - p {
						new_q[i] = ctrl2d[i]
					}
					for i in k - p + 1 ..= k {
						denom := U[i + p] - U[i]
						alpha := (denom > 1e-14) ? ((uv - U[i]) / denom) : 0.0
						new_q[i] = ctrl2d[i - 1] * (1.0 - alpha) + ctrl2d[i] * alpha
					}
					for i in k + 1 ..< len(new_q) {
						new_q[i] = ctrl2d[i - 1]
					}
					resize(&ctrl2d, len(new_q))
					copy(ctrl2d[:], new_q[:])
					inject_at(&U, k + 1, uv)
					mult += 1
				}
			}

			span_count := (len(ctrl2d) - 1) / p
			for s in 0 ..< span_count {
				base := s * p
				if p == 3 {
					append(&out, Cubic_Bezier_2D{
						p0 = ctrl2d[base + 0],
						c1 = ctrl2d[base + 1],
						c2 = ctrl2d[base + 2],
						p1 = ctrl2d[base + 3],
					})
				} else {
					q0 := ctrl2d[base + 0]
					q1 := ctrl2d[base + 1]
					q2 := ctrl2d[base + 2]
					append(&out, Cubic_Bezier_2D{
						p0 = q0,
						c1 = q0 + (q1 - q0) * (2.0 / 3.0),
						c2 = q2 + (q1 - q2) * (2.0 / 3.0),
						p1 = q2,
					})
				}
			}
		} else {
			// Adaptive Hermite cubic fit for degree >= 4 (e.g. degree-5), rational, or unclamped
			for k in p ..< n {
				u0 := knots[k]
				u1 := knots[k + 1]
				if u1 - u0 <= 1e-12 { continue }
				p0, ok0 := nurbs_hermite_proj(&sub_ctx, u0)
				p1, ok1 := nurbs_hermite_proj(&sub_ctx, u1)
				if !ok0 || !ok1 { return nil, false }
				if !nurbs_hermite_subdiv(&sub_ctx, u0, u1, p0, p1, 0) {
					return nil, false
				}
			}
		}
	}

	if len(out) == 0 {
		return nil, false
	}
	if opposed {
		slice.reverse(out[:])
		for &bz in out {
			bz.p0, bz.p1 = bz.p1, bz.p0
			bz.c1, bz.c2 = bz.c2, bz.c1
		}
	}
	if allocator == context.temp_allocator { return out[:], true }
	return slice.clone(out[:],allocator), true
}

proj_segment_reverse :: proc(s: ^Proj_Segment) {
	s.p0, s.p1 = s.p1, s.p0
	switch s.kind {
	case .Line:
	case .Arc, .Circle:
		s.start_angle, s.end_angle = s.end_angle, s.start_angle
		s.is_ccw = !s.is_ccw
	case .Polyline:
		s.c2 = -s.c2
		slice.reverse(s.points)
	case .Cubic_Bezier:
		s.c1, s.c2 = s.c2, s.c1
	}
}

proj_loop_chain_segments :: proc(segs: []Proj_Segment) {
	n := len(segs)
	if n < 2 {
		return
	}
	for s in segs {
		if s.kind == .Circle {
			return
		}
	}

	pt_near :: proc(a, b: Vec2_f64) -> bool {
		return math.hypot(a.x - b.x, a.y - b.y) <= 1e-2
	}

	already_ok := true
	for i in 0 ..< n {
		if !pt_near(segs[i].p1, segs[(i + 1) % n].p0) {
			already_ok = false
			break
		}
	}
	if already_ok {
		return
	}

	// Pass 1: Keep cyclic coedge order intact, orienting any edge whose parameterization opposes its coedge
	flips := make([]bool, n, context.temp_allocator)
	for start_flip in ([2]bool{false, true}) {
		flips[0] = start_flip
		first_p0 := start_flip ? segs[0].p1 : segs[0].p0
		cur_p1 := start_flip ? segs[0].p0 : segs[0].p1
		ok := true
		for j in 1 ..< n {
			if pt_near(cur_p1, segs[j].p0) {
				flips[j] = false
				cur_p1 = segs[j].p1
			} else if pt_near(cur_p1, segs[j].p1) {
				flips[j] = true
				cur_p1 = segs[j].p0
			} else {
				ok = false
				break
			}
		}
		if ok && pt_near(cur_p1, first_p0) {
			for j in 0 ..< n {
				if flips[j] {
					proj_segment_reverse(&segs[j])
				}
			}
			return
		}
	}

	// Pass 2: Fallback greedy endpoint chaining for out-of-order coedges
	ordered := make([dynamic]Proj_Segment, 0, n, context.temp_allocator)
	used := make([]bool, n, context.temp_allocator)
	for start_flip in ([2]bool{false, true}) {
		clear(&ordered)
		for j in 0 ..< n {
			used[j] = false
		}
		first := segs[0]
		if start_flip {
			proj_segment_reverse(&first)
		}
		append(&ordered, first)
		used[0] = true
		first_p0 := first.p0
		cur_p1 := first.p1
		ok := true
		for step := 1; step < n; step += 1 {
			found := -1
			need_rev := false
			for j in 1 ..< n {
				if used[j] { continue }
				if pt_near(cur_p1, segs[j].p0) {
					found = j
					need_rev = false
					break
				} else if pt_near(cur_p1, segs[j].p1) {
					found = j
					need_rev = true
					break
				}
			}
			if found < 0 {
				ok = false
				break
			}
			used[found] = true
			cand := segs[found]
			if need_rev {
				proj_segment_reverse(&cand)
			}
			append(&ordered, cand)
			cur_p1 = cand.p1
		}
		if ok && pt_near(cur_p1, first_p0) {
			copy(segs, ordered[:])
			return
		}
	}
}

bbox2_expand_ellipse :: proc(box: ^BBox2_f64, center, a, b: Vec2_f64, init: ^bool) {
	extent := Vec2_f64{math.hypot(a.x, b.x), math.hypot(a.y, b.y)}
	bbox2_expand_point(box, center - extent, init)
	bbox2_expand_point(box, center + extent, init)
}

svg_ellipse_path :: proc(sb: ^strings.Builder, center, a, b: Vec2_f64) -> Vec2_f64 {
	rx, ry := math.hypot(a.x, a.y), math.hypot(b.x, b.y)
	angle := math.atan2(a.y, a.x) * (180.0 / math.PI)
	sweep := (a.x*b.y - a.y*b.x > 0) ? 1 : 0
	start, opposite := center + a, center - a
	fmt.sbprintf(sb, "M %.6f %.6f ", start.x, start.y)
	for endpoint in ([2]Vec2_f64{opposite, start}) {
		fmt.sbprintf(sb, "A %.6f %.6f %.6f 0 %d %.6f %.6f ", rx, ry, angle, sweep, endpoint.x, endpoint.y)
	}
	return start
}

project_face_loops_into_basis :: proc(
	model: ^BRP0_Model,
	face_id: u32,
	basis: Planar_Basis,
	layer: Proj_Layer,
	group_id: u32,
	proj: ^Proj_Face_2D,
	bbox_init: ^bool,
	allocator := context.temp_allocator,
) -> Project_Error {
	face := model.faces[face_id]
	plane_origin := face.origin

	for li in face.loop_start ..< face.loop_start + face.loop_count {
		lp := model.loops[li]
		pl := Proj_Loop{
			is_slot  = layer == .Cut && lp.is_outer == 0 && int(li) < len(model.slot_loops) && model.slot_loops[li],
			is_outer = lp.is_outer != 0,
			layer    = layer,
			group_id = group_id,
			segments = make([dynamic]Proj_Segment, allocator),
		}

		for ce in model.coedges[lp.coedge_start:][:lp.coedge_count] {
			edge := model.edges[ce.edge_id]
			opposed := ce.is_opposed_to_edge != 0

			switch Curve_Type(edge.curve_type) {
			case .Line:
				sp3 := opposed ? edge.p1 : edge.p0
				ep3 := opposed ? edge.p0 : edge.p1
				p0, ok0 := planar_project_point_on_plane(basis, plane_origin, sp3)
				p1, ok1 := planar_project_point_on_plane(basis, plane_origin, ep3)
				if !ok0 || !ok1 {
					return .Non_Coplanar_Point
				}
				bbox2_expand_point(&proj.bbox, p0, bbox_init)
				bbox2_expand_point(&proj.bbox, p1, bbox_init)
				append(&pl.segments, Proj_Segment{kind=.Line, p0=p0, p1=p1})

			case .Arc, .Circle:
				center, on_plane := planar_project_point_on_plane(basis, plane_origin, edge.p0)
				n, ok := normalize64(edge.p1)
				if !on_plane || !ok || math.abs(math.abs(dot64(n,basis.n))-1) > 1e-4 {
					return .Non_Coplanar_Point
				}
				ccw := (dot64(n,basis.n) >= 0) != opposed
				if Curve_Type(edge.curve_type) == .Circle {
					bbox2_expand_point(&proj.bbox,center-edge.radius,bbox_init)
					bbox2_expand_point(&proj.bbox,center+edge.radius,bbox_init)
					append(&pl.segments,Proj_Segment{kind=.Circle,center=center,radius=edge.radius,is_ccw=ccw})
					continue
				}

				start := brep_eval_edge(model,edge,opposed ? 1 : 0)
				end := brep_eval_edge(model,edge,opposed ? 0 : 1)
				p0, ok0 := planar_project_point_on_plane(basis,plane_origin,start)
				p1, ok1 := planar_project_point_on_plane(basis,plane_origin,end)
				if !ok0 || !ok1 { return .Non_Coplanar_Point }
				a0 := normalize_angle_2pi(draw_angle(p0-center))
				a1 := normalize_angle_2pi(draw_angle(p1-center))
				bbox2_expand_arc(&proj.bbox,center,edge.radius,a0,a1,ccw,bbox_init)
				append(&pl.segments,Proj_Segment{
					kind=.Arc, p0=p0, p1=p1, center=center, radius=edge.radius,
					start_angle=a0, end_angle=a1, is_ccw=ccw,
				})

			case .Ellipse:
				pts, okp := brep_tessellate_curve_2d(model, edge, basis, plane_origin, true, opposed, NURBS_CHORD_TOL_MM, allocator)
				if !okp {
					return .Non_Coplanar_Point
				}
				center := (pts[0] + pts[(len(pts)-1)/2]) * 0.5
				a := pts[0] - center
				b := pts[(len(pts)-1)/4] - center
				bbox2_expand_ellipse(&proj.bbox, center, a, b, bbox_init)
				// Retain axes for analytic SVG, plus samples for R12 and display.
				append(&pl.segments, Proj_Segment{
					kind = .Polyline, p0 = pts[0], p1 = pts[len(pts)-1], points = pts,
					center = center, c1 = a, c2 = b,
				})

			case .Nurbs:
				bzs, okb := brep_nurbs_to_cubic_beziers_2d(model, edge, basis, plane_origin, true, opposed, context.temp_allocator)
				if !okb {
					return .Non_Coplanar_Point
				}
				for bz in bzs {
					bbox2_expand_cubic_bezier(&proj.bbox, bz.p0, bz.c1, bz.c2, bz.p1, bbox_init)
					append(&pl.segments, Proj_Segment{
						kind = .Cubic_Bezier,
						p0   = bz.p0,
						c1   = bz.c1,
						c2   = bz.c2,
						p1   = bz.p1,
					})
				}
			}
		}

		proj_loop_chain_segments(pl.segments[:])
		append(&proj.loops, pl)
	}
	return .None
}

score_pt_near :: proc(a, b: Vec2_f64, tol: f64 = 1e-2) -> bool {
	return math.abs(a.x - b.x) <= tol && math.abs(a.y - b.y) <= tol
}

// Scores are appended last, one segment per loop. Compare only earlier
// scores, then copy accepted geometry out of scratch storage once.
append_score_segment :: proc(proj: ^Proj_Face_2D, init: ^bool, first: int, group: u32, seg: Proj_Segment, arc_mid := Vec2_f64{}) {
	for lp in proj.loops[first:] {
		ex := lp.segments[0]
		if ex.kind != seg.kind { continue }
		forward := score_pt_near(ex.p0,seg.p0) && score_pt_near(ex.p1,seg.p1)
		reverse := score_pt_near(ex.p0,seg.p1) && score_pt_near(ex.p1,seg.p0)
		if !forward && !reverse { continue }
		switch seg.kind {
		case .Line: return
		case .Circle, .Arc:
			if !score_pt_near(ex.center,seg.center) || math.abs(ex.radius-seg.radius) > 1e-2 { continue }
			if seg.kind == .Circle { return }
			// Complementary arcs share endpoints and a center.
			d := ex.end_angle-ex.start_angle
			sweep := ex.is_ccw ? normalize_angle_2pi(d) : -normalize_angle_2pi(-d)
			a := ex.start_angle + sweep/2
			if score_pt_near(ex.center + ex.radius*Vec2_f64{math.cos(a),math.sin(a)},arc_mid) { return }
		case .Polyline:
			mid := len(seg.points)/2
			if len(ex.points) == len(seg.points) && score_pt_near(ex.points[mid],seg.points[mid]) { return }
		case .Cubic_Bezier:
			if forward && score_pt_near(ex.c1,seg.c1) && score_pt_near(ex.c2,seg.c2) { return }
			if reverse && score_pt_near(ex.c1,seg.c2) && score_pt_near(ex.c2,seg.c1) { return }
		}
	}

	alloc := proj.loops.allocator
	loop := Proj_Loop{is_outer=true,is_open=seg.kind != .Circle,layer=.Score,group_id=group,
	                  segments=make([dynamic]Proj_Segment,1,alloc)}
	loop.segments[0] = seg
	switch seg.kind {
	case .Line:
		bbox2_expand_point(&proj.bbox,seg.p0,init)
		bbox2_expand_point(&proj.bbox,seg.p1,init)
	case .Circle:
		bbox2_expand_point(&proj.bbox,seg.center-seg.radius,init)
		bbox2_expand_point(&proj.bbox,seg.center+seg.radius,init)
	case .Arc:
		bbox2_expand_arc(&proj.bbox,seg.center,seg.radius,seg.start_angle,seg.end_angle,seg.is_ccw,init)
	case .Polyline:
		loop.segments[0].points = slice.clone(seg.points,alloc)
		for pt in seg.points { bbox2_expand_point(&proj.bbox,pt,init) }
	case .Cubic_Bezier:
		bbox2_expand_cubic_bezier(&proj.bbox,seg.p0,seg.c1,seg.c2,seg.p1,init)
	}
	append(&proj.loops,loop)
}

project_score_edge :: proc(m: ^BRP0_Model, e: BRP0_Edge, proj: ^Proj_Face_2D, init: ^bool, first: int, group: u32) {
	basis := proj.basis
	pts: []Vec2_f64
	switch Curve_Type(e.curve_type) {
	case .Line:
		a := planar_project_point_ortho(basis,e.p0)
		b := planar_project_point_ortho(basis,e.p1)
		if draw_len(b-a) > 1e-3 { append_score_segment(proj,init,first,group,{kind=.Line,p0=a,p1=b}) }
		return
	case .Nurbs:
		curves,ok := brep_nurbs_to_cubic_beziers_2d(m,e,basis,{},false,false)
		if !ok { return }
		for c in curves {
			if max(draw_len(c.p1-c.p0),draw_len(c.c1-c.p0),draw_len(c.c2-c.p0)) <= 1e-3 { continue }
			append_score_segment(proj,init,first,group,{kind=.Cubic_Bezier,p0=c.p0,c1=c.c1,c2=c.c2,p1=c.p1})
		}
		return
	case .Arc, .Circle:
		n,ok := normalize64(e.p1)
		if ok && math.abs(math.abs(dot64(n,basis.n))-1) <= 1e-4 {
			center := planar_project_point_ortho(basis,e.p0)
			seg := Proj_Segment{kind=.Circle,center=center,radius=e.radius,is_ccw=dot64(n,basis.n)>=0}
			mid: Vec2_f64
			if Curve_Type(e.curve_type) == .Arc {
				seg.kind = .Arc
				seg.p0 = planar_project_point_ortho(basis,brep_eval_edge(m,e,0))
				seg.p1 = planar_project_point_ortho(basis,brep_eval_edge(m,e,1))
				seg.start_angle = normalize_angle_2pi(draw_angle(seg.p0-center))
				seg.end_angle = normalize_angle_2pi(draw_angle(seg.p1-center))
				mid = planar_project_point_ortho(basis,brep_eval_edge(m,e,0.5))
			}
			append_score_segment(proj,init,first,group,seg,mid)
			return
		}
		count := brep_edge_segment_count(e)
		pts = make([]Vec2_f64,count+1,context.temp_allocator)
		for &pt,i in pts { pt = planar_project_point_ortho(basis,brep_eval_edge(m,e,f64(i)/f64(count))) }
	case .Ellipse:
		pts,_ = brep_tessellate_curve_2d(m,e,basis,{},false,false)
	}

	// Ellipses and oblique circles/arcs share the sampled projection path.
	for pt in pts {
		if draw_len(pt-pts[0]) > 1e-3 {
			append_score_segment(proj,init,first,group,{kind=.Polyline,p0=pts[0],p1=pts[len(pts)-1],points=pts})
			return
		}
	}
}

project_component_flat :: proc(
	model: ^BRP0_Model,
	comp_idx: int,
	analysis: Component_Analysis,
	flipped_side: bool,
	allocator := context.temp_allocator,
) -> (proj: Proj_Face_2D, err: Project_Error) {
	if !analysis.lay_flattable { return {}, .Face_Not_Planar }
	comp := model.components[comp_idx]

	front_fid := flipped_side ? analysis.default_back_face : analysis.default_front_face
	back_fid := flipped_side ? analysis.default_front_face : analysis.default_back_face
	front_n := flipped_side ? -analysis.front_normal : analysis.front_normal

	// Analysis selected both planes with their normals facing outwards.
	front_face := model.faces[front_fid]
	basis, _ := planar_basis_from_face(front_face)

	proj.face_id = back_fid
	proj.basis = basis
	proj.loops = make([dynamic]Proj_Loop, allocator)
	bbox_init := false

	// 1. CUT layer: extracted from the BACK face of the flat solid, projected into front-facing basis
	if cerr := project_face_loops_into_basis(model, back_fid, basis, .Cut, back_fid, &proj, &bbox_init, allocator); cerr != .None {
		return {}, cerr
	}

	// 2. ENGRAVE layer: all front-facing coplanar faces recessed by 0.1 mm from the front plane
	flat_body := model.bodies[comp.flat_body_id]
	front_d := dot64(front_face.origin, front_n)
	for fi in flat_body.face_start ..< flat_body.face_start + flat_body.face_count {
		f := model.faces[fi]
		if Surface_Type(f.surface_type) != .Plane || f.loop_count == 0 { continue }
		fn, ok_fn := normalize64(f.normal)
		if !ok_fn || dot64(fn, front_n) <= 0.999 { continue }
		depth := front_d - dot64(f.origin, front_n)
		if math.abs(depth - ENGRAVE_DEPTH_MM) <= ENGRAVE_DEPTH_TOL_MM {
			_ = project_face_loops_into_basis(model, fi, basis, .Engrave, fi, &proj, &bbox_init, allocator)
		}
	}

	// 3. SCORE layer: visible surface bodies anywhere on the component, deduplicated orthographically
	first_score := len(proj.loops)
	seen := make(map[u32]bool,context.temp_allocator)
	for sbi in comp.score_body_start ..< comp.score_body_start + comp.score_body_count {
		sb := model.bodies[sbi]
		for f in model.faces[sb.face_start:][:sb.face_count] {
			for loop in model.loops[f.loop_start:][:f.loop_count] {
				for ce in model.coedges[loop.coedge_start:][:loop.coedge_count] {
					if seen[ce.edge_id] { continue }
					seen[ce.edge_id] = true
					project_score_edge(model,model.edges[ce.edge_id],&proj,&bbox_init,first_score,sbi)
				}
			}
		}
	}

	if !bbox_init {
		return {}, .Empty_Face
	}
	return proj, .None
}

project_planar_face :: proc(
	model: ^BRP0_Model,
	face_id: u32,
	allocator := context.temp_allocator,
) -> (proj: Proj_Face_2D, err: Project_Error) {
	if int(face_id) >= len(model.faces) {
		return {}, .Invalid_Face_ID
	}
	face := model.faces[face_id]
	if Surface_Type(face.surface_type) != .Plane {
		return {}, .Face_Not_Planar
	}

	basis, ok_basis := planar_basis_from_face(face)
	if !ok_basis {
		return {}, .Degenerate_Face_Normal
	}

	proj.face_id = face_id
	proj.basis = basis
	proj.loops = make([dynamic]Proj_Loop, allocator)
	bbox_init := false

	if perr := project_face_loops_into_basis(model, face_id, basis, .Cut, 0, &proj, &bbox_init, allocator); perr != .None {
		return {}, perr
	}
	if !bbox_init {
		return {}, .Empty_Face
	}
	return proj, .None
}
