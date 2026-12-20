package main

import "core:math"
import "core:slice"
import "core:strings"

// --- Visual Git-Diff Engine (Rigid-Motion-Invariant Structural + Geometric Delta) ---

Diff_Kind :: enum u8 {
	Unchanged = 0,
	Added     = 1,
	Modified  = 2,
	Removed   = 3,
	Moved     = 4,
}

Diff_Mode :: enum u8 {
	Overlay      = 0, // Old (red ghost/dashed) + New (green solid) superimposed
	New_Only     = 1, // Show new geometry only
	Old_Only     = 2, // Show previous baseline only
	Changes_Only = 3, // Isolate added/modified/removed geometry
}

Diff_Conflict_Kind :: enum u8 {
	Missing_Part     = 0, // Laid Flat_Item missing from new 3D model
	Became_Non_Flat  = 1, // Laid Flat_Item matched a 3D part that is no longer lay-flattable
	Geometry_Changed = 2, // Intrinsic topology or geometry changed (rigid-motion invariant)
	Qty_Changed      = 3, // Matched laid part geometry unchanged, visible_qty changed
	Added_Part       = 4, // New 3D part in new snapshot
	Removed_Unlaid   = 5, // Unlaid 3D part deleted
}

Diff_Resolution :: enum u8 {
	Pending        = 0,
	Accepted       = 1,
	Kept_Old       = 2,
	Deleted_Vector = 3,
	Relinked       = 4,
	Kept_Detached  = 5,
	Sent_Flat      = 6,
}

Diff_Change_Reason :: enum u8 {
	Topology,
	Dimensions,
	Features,
	Engrave,
	Score,
	Non_Flat,
	Quantity,
}

Diff_Change_Reasons :: bit_set[Diff_Change_Reason; u16]

Diff_Change_Item :: struct {
	id:                u32,
	kind:              Diff_Kind,
	conflict:          Diff_Conflict_Kind,
	resolution:        Diff_Resolution,
	reasons:           Diff_Change_Reasons,
	curr_comp_idx:     u32, // max(u32) when Missing_Part / Removed_Unlaid
	prev_comp_idx:     u32, // max(u32) when Added_Part
	curr_body_id:      u32, // max(u32) when Removed
	prev_body_id:      u32, // max(u32) when Added
	part_group_id:     u32, // >0 if laid in Vector Space, 0 if unlaid
	component_token:   string,
	name:              string,
	old_qty:           u32,
	new_qty:           u32,
	delta_w_mm:        f64,
	delta_h_mm:        f64,
	delta_t_mm:        f64,
	bbox:              BBox_f64,
	relinked_comp_idx: u32, // max(u32) unless resolved via re-link
}

Model_Diff :: struct {
	active:            bool,
	mode:              Diff_Mode,
	curr_body_diff:    [dynamic]Diff_Kind,
	prev_body_diff:    [dynamic]Diff_Kind,
	curr_to_prev:      [dynamic]u32, // prev body_id matched to curr body_id (or max(u32))
	changes:           [dynamic]Diff_Change_Item,
	active_change:     int,
	added_count:       int,
	modified_count:    int,
	removed_count:     int,
	moved_count:       int,
	qty_changed_count: int,
	missing_count:     int,
	unresolved_count:  int,
	relink_active:     bool,
	relink_pick_3d:    bool,
	relink_change_idx: int,
	candidates: [10]Relink_Cand,
	candidate_count,candidate_change: int,
	candidate_generation: u64,
	candidates_valid: bool,
	relink_hover_comp: u32,
	relink_hover_body: u32,
	bar_collapsed:     bool,
}

// Index by current occurrence. Removed leaves inherit their nearest surviving ancestor.
Diff_Tree :: struct {
	change, pending, removed_parent: []int,
}

diff_tree :: proc(app: ^App_State) -> Diff_Tree {
	snap := app_get_snapshot(app)
	if snap == nil || !app.diff.active { return {} }
	m := &snap.model
	a := context.temp_allocator
	t := Diff_Tree{make([]int, len(m.nodes), a), make([]int, len(m.nodes), a), make([]int, len(app.diff.changes), a)}
	by_comp := make(map[u32]int, a)
	parents := make(map[string]int, a)
	for n, i in m.nodes {
		if n.flags & BRP0_NODE_FLAG_LEAF != 0 { continue }
		if tok := brep_component_token(m, int(n.component_idx)); tok != "" {
			if tok in parents { parents[tok] = -1 } else { parents[tok] = i }
		}
	}
	for ch, ci in app.diff.changes {
		t.removed_parent[ci] = -1
		if ch.resolution != .Pending { continue }
		if ch.kind != .Removed {
			by_comp[ch.curr_comp_idx] = ci + 1
			continue
		}
		if app.prev_snapshot == nil { continue }
		old := &app.prev_snapshot.model
		for n in old.nodes {
			if n.component_idx != ch.prev_comp_idx { continue }
			for p := n.parent_node; int(p) < len(old.nodes); p = old.nodes[p].parent_node {
				tok := brep_component_token(old, int(old.nodes[p].component_idx))
				if idx, ok := parents[tok]; ok && idx >= 0 {
					t.removed_parent[ci] = idx
					t.pending[idx] += 1
					break
				}
			}
			break
		}
	}
	for i := len(m.nodes)-1; i >= 0; i -= 1 {
		n := m.nodes[i]
		if v := by_comp[n.component_idx]; v > 0 {
			t.change[i] = v
			t.pending[i] += 1
		}
		if int(n.parent_node) < len(m.nodes) { t.pending[n.parent_node] += t.pending[i] }
	}
	return t
}

diff_destroy :: proc(d: ^Model_Diff) {
	ch_alloc := d.changes.allocator
	delete(d.curr_body_diff)
	delete(d.prev_body_diff)
	delete(d.curr_to_prev)
	for ch in d.changes {
		if len(ch.name) > 0 {
			delete(ch.name, ch_alloc)
		}
		if len(ch.component_token) > 0 {
			delete(ch.component_token, ch_alloc)
		}
	}
	delete(d.changes)
	d^ = Model_Diff{}
}

diff_recompute_counts :: proc(d: ^Model_Diff) {
	d.candidates_valid = false
	d.added_count = 0
	d.modified_count = 0
	d.removed_count = 0
	d.moved_count = 0
	d.qty_changed_count = 0
	d.missing_count = 0
	d.unresolved_count = 0
	for ch in d.changes {
		switch ch.conflict {
		case .Missing_Part:
			d.removed_count += 1
			d.missing_count += 1
		case .Removed_Unlaid:
			d.removed_count += 1
		case .Became_Non_Flat, .Geometry_Changed:
			d.modified_count += 1
		case .Qty_Changed:
			d.qty_changed_count += 1
		case .Added_Part:
			d.added_count += 1
		}
		if ch.resolution == .Pending {
			d.unresolved_count += 1
		}
	}
}

diff_find_next_unresolved :: proc(d: ^Model_Diff, start_after: int, delta: int = 1) -> int {
	n := len(d.changes)
	if n == 0 { return -1 }
	for step in 1 ..= n {
		idx := (start_after + step * delta + n * 4) % n
		if d.changes[idx].resolution == .Pending {
			return idx
		}
	}
	return -1
}

diff_conflict_priority :: proc(ch: Diff_Change_Item) -> int {
	switch ch.conflict {
	case .Missing_Part:     return 0
	case .Became_Non_Flat:  return 1
	case .Geometry_Changed: return (ch.part_group_id != 0) ? 2 : 4
	case .Qty_Changed:      return 3
	case .Added_Part:       return 5
	case .Removed_Unlaid:   return 6
	}
	return 7
}

DIFF_DIST_TOL_MM :: f64(0.05)

Face_Invariant :: struct {
	surface_type:      u32,
	loop_count:        u32,
	coedge_count:      u32,
	area:              f64,
	signed_plane_dist: f64,
	centroid_dist:     f64,
}

Edge_Invariant :: struct {
	curve_type:    u32,
	arc_len:       f64,
	radius:        f64,
	minor_radius:  f64,
	chord_len:     f64,
	centroid_dist: f64,
	end_dist_min:  f64,
	end_dist_max:  f64,
}

Loop_Invariant :: struct {
	is_outer:       u8,
	coedge_count:   u32,
	perimeter:      f64,
	dist_to_body_c: f64,
	dist_to_face_c: f64,
	min_loop_dist:  f64,
	max_loop_dist:  f64,
}

Body_Invariant_Sig :: struct {
	valid:            bool,
	face_count:       u32,
	surf_counts:      [7]u32,
	loop_count:       u32,
	outer_loop_count: u32,
	inner_loop_count: u32,
	coedge_count:     u32,
	curve_counts:     [5]u32,
	total_area:       f64,
	total_edge_len:   f64,
	centroid:         Vec3_f64,
	principal_radii:  [3]f64,
	faces:            []Face_Invariant,
	edges:            []Edge_Invariant,
	loops:            []Loop_Invariant,
}

edge_analytic_metrics :: proc(model: ^BRP0_Model, e: BRP0_Edge) -> (arc_len: f64, centroid: Vec3_f64, chord_len: f64, p_start: Vec3_f64, p_end: Vec3_f64) {
	switch Curve_Type(e.curve_type) {
	case .Line:
		p_start = e.p0
		p_end = e.p1
		arc_len = length64(p_end - p_start)
		chord_len = arc_len
		centroid = (p_start + p_end) * 0.5
	case .Circle:
		r := max(e.radius, 0.0)
		arc_len = 2.0 * math.PI * r
		chord_len = 0.0
		centroid = e.p0
		p_start = brep_eval_edge(model, e, 0.0)
		p_end = p_start
	case .Arc:
		r := max(e.radius, 0.0)
		span := math.abs(e.end_angle - e.start_angle)
		arc_len = r * span
		p_start = brep_eval_edge(model, e, 0.0)
		p_end = brep_eval_edge(model, e, 1.0)
		chord_len = length64(p_end - p_start)
		if span < 1e-8 || r < 1e-9 {
			centroid = (p_start + p_end) * 0.5
		} else {
			mid := brep_eval_edge(model, e, 0.5)
			mid_dir, ok_m := normalize64(mid - e.p0)
			if !ok_m {
				centroid = e.p0
			} else {
				offset := (2.0 * r * math.sin(span * 0.5)) / span
				centroid = e.p0 + mid_dir * offset
			}
		}
	case .Ellipse:
		a := max(e.radius, 0.0)
		b := max(e.minor_radius, 0.0)
		h_term := (3.0 * a + b) * (a + 3.0 * b)
		arc_len = math.PI * (3.0 * (a + b) - math.sqrt(max(0.0, h_term)))
		chord_len = 0.0
		centroid = e.p0
		p_start = brep_eval_edge(model, e, 0.0)
		p_end = p_start
	case .Nurbs:
		N :: 16
		p_start = brep_eval_edge(model, e, 0.0)
		p_end = brep_eval_edge(model, e, 1.0)
		chord_len = length64(p_end - p_start)
		prev := p_start
		sum_c := Vec3_f64{0, 0, 0}
		sum_l := f64(0)
		for i in 1 ..= N {
			pt := brep_eval_edge(model, e, f64(i) / f64(N))
			dl := length64(pt - prev)
			sum_c += (prev + pt) * (0.5 * dl)
			sum_l += dl
			prev = pt
		}
		arc_len = sum_l
		centroid = (sum_l > 1e-12) ? (sum_c / sum_l) : ((p_start + p_end) * 0.5)
	}
	return
}

jacobi_sym3_eigenvalues_desc :: proc(m_in: [3][3]f64) -> [3]f64 {
	a := m_in
	for _ in 0 ..< 15 {
		p, q := 0, 1
		best := math.abs(a[0][1])
		if math.abs(a[0][2]) > best { best = math.abs(a[0][2]); p = 0; q = 2 }
		if math.abs(a[1][2]) > best { best = math.abs(a[1][2]); p = 1; q = 2 }
		if best <= 1e-15 { break }

		app := a[p][p]
		aqq := a[q][q]
		apq := a[p][q]
		tau := (aqq - app) / (2.0 * apq)
		t := (tau >= 0) ? (1.0 / (tau + math.sqrt(1.0 + tau * tau))) : (-1.0 / (-tau + math.sqrt(1.0 + tau * tau)))
		c := 1.0 / math.sqrt(1.0 + t * t)
		s := t * c

		a[p][p] = app - t * apq
		a[q][q] = aqq + t * apq
		a[p][q] = 0
		a[q][p] = 0
		for r in 0 ..< 3 {
			if r == p || r == q { continue }
			arp := a[r][p]
			arq := a[r][q]
			a[r][p] = c * arp - s * arq
			a[p][r] = a[r][p]
			a[r][q] = s * arp + c * arq
			a[q][r] = a[r][q]
		}
	}
	ev := [3]f64{a[0][0], a[1][1], a[2][2]}
	if ev[0] < ev[1] { ev[0], ev[1] = ev[1], ev[0] }
	if ev[1] < ev[2] { ev[1], ev[2] = ev[2], ev[1] }
	if ev[0] < ev[1] { ev[0], ev[1] = ev[1], ev[0] }
	return ev
}

// Planar face areas are exact: the exporter integrates them from the analytic loops. Curved face areas
// are summed from Fusion's display mesh, whose resolution changes between exports of unchanged geometry,
// so geometry comparisons leave them out. Curved faces are still compared through their analytic edges
// and loops, which change whenever the surface itself does.
face_exact_area :: proc(f: BRP0_Face) -> f64 {
	return Surface_Type(f.surface_type) == .Plane ? f.area : 0.0
}

brep_body_extract_invariants :: proc(model: ^BRP0_Model, body_idx: int, allocator := context.temp_allocator) -> Body_Invariant_Sig {
	if body_idx < 0 || body_idx >= len(model.bodies) {
		return {}
	}
	b := model.bodies[body_idx]
	sig := Body_Invariant_Sig{
		valid      = true,
		face_count = b.face_count,
	}

	raw_eids := make([dynamic]u32, 0, int(b.face_count) * 4 + 8, context.temp_allocator)
	loop_total := 0
	for fi in b.face_start ..< b.face_start + b.face_count {
		f := model.faces[fi]
		st := min(int(f.surface_type), 6)
		sig.surf_counts[st] += 1
		sig.total_area += face_exact_area(f)
		sig.loop_count += f.loop_count
		loop_total += int(f.loop_count)
		for li in f.loop_start ..< f.loop_start + f.loop_count {
			lp := model.loops[li]
			if lp.is_outer != 0 {
				sig.outer_loop_count += 1
			} else {
				sig.inner_loop_count += 1
			}
			sig.coedge_count += lp.coedge_count
			for ci in lp.coedge_start ..< lp.coedge_start + lp.coedge_count {
				append(&raw_eids, model.coedges[ci].edge_id)
			}
		}
	}

	slice.sort(raw_eids[:])
	uniq_eids := make([dynamic]u32, 0, len(raw_eids), context.temp_allocator)
	for eid in raw_eids {
		if len(uniq_eids) == 0 || uniq_eids[len(uniq_eids) - 1] != eid {
			append(&uniq_eids, eid)
		}
	}

	// 1. Analytic length-weighted centroid C across unique body edges
	c_sum := Vec3_f64{0, 0, 0}
	l_sum := f64(0)
	for eid in uniq_eids {
		e := model.edges[eid]
		ct := min(int(e.curve_type), 4)
		sig.curve_counts[ct] += 1
		elen, ec, _, _, _ := edge_analytic_metrics(model, e)
		c_sum += ec * elen
		l_sum += elen
	}
	sig.total_edge_len = l_sum
	if l_sum > 1e-12 {
		sig.centroid = c_sum / l_sum
	} else if b.face_count > 0 {
		sig.centroid = (b.bbox_min + b.bbox_max) * 0.5
	}

	// 2. 3D covariance matrix around centroid -> principal radii of gyration (100% rigid-motion invariant)
	cov: [3][3]f64
	accum_seg_cov :: proc(cov: ^[3][3]f64, a, b: Vec3_f64, len_w: f64) {
		if len_w <= 1e-15 { return }
		w := len_w / 6.0
		for r in 0 ..< 3 {
			for c in 0 ..< 3 {
				cov[r][c] += w * (2.0 * a[r] * a[c] + a[r] * b[c] + b[r] * a[c] + 2.0 * b[c] * b[r])
			}
		}
	}
	if l_sum > 1e-12 {
		for eid in uniq_eids {
			e := model.edges[eid]
			switch Curve_Type(e.curve_type) {
			case .Line:
				a := e.p0 - sig.centroid
				bpt := e.p1 - sig.centroid
				accum_seg_cov(&cov, a, bpt, length64(e.p1 - e.p0))
			case .Arc, .Circle, .Ellipse, .Nurbs:
				N :: 16
				prev := brep_eval_edge(model, e, 0.0)
				for s in 1 ..= N {
					cur := brep_eval_edge(model, e, f64(s) / f64(N))
					accum_seg_cov(&cov, prev - sig.centroid, cur - sig.centroid, length64(cur - prev))
					prev = cur
				}
			}
		}
		for r in 0 ..< 3 {
			for c in 0 ..< 3 {
				cov[r][c] /= l_sum
			}
		}
		ev := jacobi_sym3_eigenvalues_desc(cov)
		for k in 0 ..< 3 {
			sig.principal_radii[k] = math.sqrt(max(0.0, ev[k]))
		}
	}

	// 3. Sorted Edge Invariants
	edges_out := make([]Edge_Invariant, len(uniq_eids), allocator)
	for eid, idx in uniq_eids {
		e := model.edges[eid]
		elen, ec, chlen, ps, pe := edge_analytic_metrics(model, e)
		d0 := length64(ps - sig.centroid)
		d1 := length64(pe - sig.centroid)
		edges_out[idx] = Edge_Invariant{
			curve_type    = e.curve_type,
			arc_len       = elen,
			radius        = e.radius,
			minor_radius  = e.minor_radius,
			chord_len     = chlen,
			centroid_dist = length64(ec - sig.centroid),
			end_dist_min  = min(d0, d1),
			end_dist_max  = max(d0, d1),
		}
	}
	slice.sort_by(edges_out, proc(x, y: Edge_Invariant) -> bool {
		if x.curve_type != y.curve_type { return x.curve_type < y.curve_type }
		if math.abs(x.arc_len - y.arc_len) > 1e-6 { return x.arc_len < y.arc_len }
		if math.abs(x.centroid_dist - y.centroid_dist) > 1e-6 { return x.centroid_dist < y.centroid_dist }
		return x.end_dist_max < y.end_dist_max
	})
	sig.edges = edges_out

	// 4. Sorted Face & Loop Invariants
	faces_out := make([]Face_Invariant, int(b.face_count), allocator)
	loops_out := make([]Loop_Invariant, loop_total, allocator)
	loop_centroids := make([]Vec3_f64, loop_total, context.temp_allocator)
	loop_face_centroids := make([]Vec3_f64, loop_total, context.temp_allocator)
	lp_cursor := 0

	for fi in b.face_start ..< b.face_start + b.face_count {
		f := model.faces[fi]
		f_idx := int(fi - b.face_start)
		fc_sum := Vec3_f64{0, 0, 0}
		fl_sum := f64(0)
		f_coedges: u32 = 0
		lp_start_idx := lp_cursor

		for li in f.loop_start ..< f.loop_start + f.loop_count {
			lp := model.loops[li]
			f_coedges += lp.coedge_count
			lc_sum := Vec3_f64{0, 0, 0}
			ll_sum := f64(0)
			for ci in lp.coedge_start ..< lp.coedge_start + lp.coedge_count {
				e := model.edges[model.coedges[ci].edge_id]
				elen, ec, _, _, _ := edge_analytic_metrics(model, e)
				lc_sum += ec * elen
				ll_sum += elen
			}
			lc := (ll_sum > 1e-12) ? (lc_sum / ll_sum) : f.origin
			fc_sum += lc * ll_sum
			fl_sum += ll_sum
			loop_centroids[lp_cursor] = lc
			loops_out[lp_cursor] = Loop_Invariant{
				is_outer       = (lp.is_outer != 0) ? 1 : 0,
				coedge_count   = lp.coedge_count,
				perimeter      = ll_sum,
				dist_to_body_c = length64(lc - sig.centroid),
			}
			lp_cursor += 1
		}

		fc := (fl_sum > 1e-12) ? (fc_sum / fl_sum) : f.origin
		for k in lp_start_idx ..< lp_cursor {
			loop_face_centroids[k] = fc
		}
		signed_d := f64(0)
		if Surface_Type(f.surface_type) == .Plane {
			if n, ok_n := normalize64(f.normal); ok_n {
				signed_d = dot64(f.origin - sig.centroid, n)
			}
		} else if Surface_Type(f.surface_type) == .Cylinder {
			if n, ok_n := normalize64(f.normal); ok_n {
				signed_d = math.abs(dot64(f.origin - sig.centroid, n))
			}
		}
		faces_out[f_idx] = Face_Invariant{
			surface_type      = f.surface_type,
			loop_count        = f.loop_count,
			coedge_count      = f_coedges,
			area              = face_exact_area(f),
			signed_plane_dist = signed_d,
			centroid_dist     = length64(fc - sig.centroid),
		}
	}

	for i in 0 ..< loop_total {
		loops_out[i].dist_to_face_c = length64(loop_centroids[i] - loop_face_centroids[i])
		mn_d := f64(0)
		mx_d := f64(0)
		if loop_total > 1 {
			mn_d = 1e30
			for j in 0 ..< loop_total {
				if i == j { continue }
				d := length64(loop_centroids[i] - loop_centroids[j])
				if d < mn_d { mn_d = d }
				if d > mx_d { mx_d = d }
			}
		}
		loops_out[i].min_loop_dist = mn_d
		loops_out[i].max_loop_dist = mx_d
	}

	slice.sort_by(faces_out, proc(x, y: Face_Invariant) -> bool {
		if x.surface_type != y.surface_type { return x.surface_type < y.surface_type }
		if x.loop_count != y.loop_count { return x.loop_count < y.loop_count }
		if x.coedge_count != y.coedge_count { return x.coedge_count < y.coedge_count }
		if math.abs(x.area - y.area) > 1e-4 { return x.area < y.area }
		return x.centroid_dist < y.centroid_dist
	})
	slice.sort_by(loops_out, proc(x, y: Loop_Invariant) -> bool {
		if x.is_outer != y.is_outer { return x.is_outer < y.is_outer }
		if x.coedge_count != y.coedge_count { return x.coedge_count < y.coedge_count }
		if math.abs(x.perimeter - y.perimeter) > 1e-4 { return x.perimeter < y.perimeter }
		return x.dist_to_body_c < y.dist_to_body_c
	})
	sig.faces = faces_out
	sig.loops = loops_out
	return sig
}

brep_bodies_geometrically_equal :: proc(a, b: Body_Invariant_Sig) -> (equal: bool, reasons: Diff_Change_Reasons) {
	if !a.valid || !b.valid {
		return false, {.Topology}
	}
	if a.face_count != b.face_count || a.loop_count != b.loop_count ||
	   a.outer_loop_count != b.outer_loop_count || a.inner_loop_count != b.inner_loop_count ||
	   a.coedge_count != b.coedge_count || a.surf_counts != b.surf_counts || a.curve_counts != b.curve_counts {
		return false, {.Topology}
	}

	area_tol := max(0.1, 1e-4 * max(a.total_area, b.total_area))
	len_tol := max(DIFF_DIST_TOL_MM, 1e-4 * max(a.total_edge_len, b.total_edge_len))
	dims_diff := false
	for k in 0 ..< 3 {
		if math.abs(a.principal_radii[k] - b.principal_radii[k]) > DIFF_DIST_TOL_MM {
			dims_diff = true
			break
		}
	}
	if math.abs(a.total_area - b.total_area) > area_tol {
		reasons |= {.Dimensions}
	}
	if dims_diff || math.abs(a.total_edge_len - b.total_edge_len) > len_tol {
		reasons |= {.Dimensions}
	}

	// Tolerant greedy multiset matching (zero hash-boundary jitter across arbitrary 3D rotations)
	if len(a.faces) != len(b.faces) { return false, {.Topology} }
	used_f := make([]bool, len(b.faces), context.temp_allocator)
	for fa in a.faces {
		matched := false
		f_atol := max(0.1, 1e-4 * max(fa.area, 1.0))
		for fb, j in b.faces {
			if used_f[j] { continue }
			if fa.surface_type != fb.surface_type || fa.loop_count != fb.loop_count || fa.coedge_count != fb.coedge_count { continue }
			if math.abs(fa.area - fb.area) <= f_atol &&
			   math.abs(fa.signed_plane_dist - fb.signed_plane_dist) <= DIFF_DIST_TOL_MM &&
			   math.abs(fa.centroid_dist - fb.centroid_dist) <= DIFF_DIST_TOL_MM {
				used_f[j] = true
				matched = true
				break
			}
		}
		if !matched {
			reasons |= {.Features}
		}
	}

	if len(a.edges) != len(b.edges) { return false, {.Topology} }
	used_e := make([]bool, len(b.edges), context.temp_allocator)
	for ea in a.edges {
		matched := false
		for eb, j in b.edges {
			if used_e[j] { continue }
			if ea.curve_type != eb.curve_type { continue }
			if math.abs(ea.arc_len - eb.arc_len) <= DIFF_DIST_TOL_MM &&
			   math.abs(ea.radius - eb.radius) <= DIFF_DIST_TOL_MM &&
			   math.abs(ea.minor_radius - eb.minor_radius) <= DIFF_DIST_TOL_MM &&
			   math.abs(ea.chord_len - eb.chord_len) <= DIFF_DIST_TOL_MM &&
			   math.abs(ea.centroid_dist - eb.centroid_dist) <= DIFF_DIST_TOL_MM &&
			   math.abs(ea.end_dist_min - eb.end_dist_min) <= DIFF_DIST_TOL_MM &&
			   math.abs(ea.end_dist_max - eb.end_dist_max) <= DIFF_DIST_TOL_MM {
				used_e[j] = true
				matched = true
				break
			}
		}
		if !matched {
			reasons |= {.Features}
		}
	}

	if len(a.loops) != len(b.loops) { return false, {.Topology} }
	used_l := make([]bool, len(b.loops), context.temp_allocator)
	for la in a.loops {
		matched := false
		for lb, j in b.loops {
			if used_l[j] { continue }
			if la.is_outer != lb.is_outer || la.coedge_count != lb.coedge_count { continue }
			if math.abs(la.perimeter - lb.perimeter) <= DIFF_DIST_TOL_MM &&
			   math.abs(la.dist_to_body_c - lb.dist_to_body_c) <= DIFF_DIST_TOL_MM &&
			   math.abs(la.dist_to_face_c - lb.dist_to_face_c) <= DIFF_DIST_TOL_MM &&
			   math.abs(la.min_loop_dist - lb.min_loop_dist) <= DIFF_DIST_TOL_MM &&
			   math.abs(la.max_loop_dist - lb.max_loop_dist) <= DIFF_DIST_TOL_MM {
				used_l[j] = true
				matched = true
				break
			}
		}
		if !matched {
			reasons |= {.Features}
		}
	}

	return reasons == {}, reasons
}

brep_body_local_dims :: proc(model: ^BRP0_Model, body_idx: int, sig: Body_Invariant_Sig) -> (w, h, t: f64) {
	if fid, ok_f := brep_best_planar_face_for_body(model, u32(body_idx)); ok_f {
		if proj, perr := project_planar_face(model, fid, context.temp_allocator); perr == .None {
			w = proj.bbox.max.x - proj.bbox.min.x
			h = proj.bbox.max.y - proj.bbox.min.y
			f := model.faces[fid]
			if fn, ok_n := normalize64(f.normal); ok_n {
				d_min := f64(1e30)
				d_max := f64(-1e30)
				b := model.bodies[body_idx]
				for bi in b.face_start ..< b.face_start + b.face_count {
					bf := model.faces[bi]
					d := dot64(bf.origin, fn)
					if d < d_min { d_min = d }
					if d > d_max { d_max = d }
				}
				t = max(0.0, d_max - d_min)
			}
			return
		}
	}
	// Fallback: sorted principal extents (invariant to 3D rotation)
	w = sig.principal_radii[0] * 2.0
	h = sig.principal_radii[1] * 2.0
	t = sig.principal_radii[2] * 2.0
	return
}

brep_component_local_dims :: proc(snap: ^Render_Snapshot, comp_idx: int, body_idx: int, sig: ^Body_Invariant_Sig = nil) -> (w, h, t: f64) {
	if snap != nil && comp_idx >= 0 && comp_idx < len(snap.comp_analysis) && snap.comp_analysis[comp_idx].lay_flattable {
		ca := snap.comp_analysis[comp_idx]
		if proj, perr := project_component_flat(&snap.model, comp_idx, ca, false, context.temp_allocator); perr == .None {
			return proj.bbox.max.x - proj.bbox.min.x, proj.bbox.max.y - proj.bbox.min.y, ca.thickness_mm
		}
	}
	fallback := sig != nil ? sig^ : brep_body_extract_invariants(&snap.model,body_idx,context.temp_allocator)
	return brep_body_local_dims(&snap.model, body_idx, fallback)
}

Score_Ribbon_Inv :: struct {
	edge_count:   u32,
	total_len:    f64,
	dist_to_c:    f64,
	signed_off_n: f64,
}

brep_extract_score_invariants :: proc(
	model: ^BRP0_Model,
	comp_idx: int,
	body_centroid: Vec3_f64,
	front_n: Vec3_f64,
	has_front_n: bool,
) -> []Score_Ribbon_Inv {
	if comp_idx < 0 || comp_idx >= len(model.components) { return nil }
	comp := model.components[comp_idx]
	if comp.score_body_count == 0 { return nil }
	out := make([]Score_Ribbon_Inv, int(comp.score_body_count), context.temp_allocator)
	for i in 0 ..< int(comp.score_body_count) {
		sbi := int(comp.score_body_start) + i
		if sbi < 0 || sbi >= len(model.bodies) { continue }
		sb := model.bodies[sbi]
		raw_eids := make([dynamic]u32, 0, 8, context.temp_allocator)
		for fi in sb.face_start ..< sb.face_start + sb.face_count {
			f := model.faces[fi]
			for li in f.loop_start ..< f.loop_start + f.loop_count {
				lp := model.loops[li]
				for ci in lp.coedge_start ..< lp.coedge_start + lp.coedge_count {
					append(&raw_eids, model.coedges[ci].edge_id)
				}
			}
		}
		slice.sort(raw_eids[:])
		uniq := 0
		sum_c := Vec3_f64{0, 0, 0}
		sum_l := f64(0)
		prev_id := max(u32)
		for eid in raw_eids {
			if eid == prev_id { continue }
			prev_id = eid
			uniq += 1
			elen, ec, _, _, _ := edge_analytic_metrics(model, model.edges[eid])
			sum_c += ec * elen
			sum_l += elen
		}
		sc := (sum_l > 1e-12) ? (sum_c / sum_l) : ((sb.bbox_min + sb.bbox_max) * 0.5)
		out[i] = Score_Ribbon_Inv{
			edge_count   = u32(uniq),
			total_len    = sum_l,
			dist_to_c    = length64(sc - body_centroid),
			signed_off_n = has_front_n ? dot64(sc - body_centroid, front_n) : 0.0,
		}
	}
	return out
}

brep_component_primary_body :: proc(model: ^BRP0_Model, comp_idx: int) -> int {
	if comp_idx < 0 || comp_idx >= len(model.components) { return -1 }
	comp := model.components[comp_idx]
	if comp.flat_body_id != max(u32) && int(comp.flat_body_id) < len(model.bodies) {
		return int(comp.flat_body_id)
	}
	for b, bi in model.bodies {
		if int(b.component_idx) == comp_idx && !brep_body_is_flat_only(model, u32(bi)) {
			return bi
		}
	}
	return -1
}

brep_component_first_display_body :: proc(model: ^BRP0_Model, comp_idx: int) -> int {
	for node in model.nodes {
		if int(node.component_idx) == comp_idx && node.display_body_id != max(u32) && int(node.display_body_id) < len(model.bodies) {
			return int(node.display_body_id)
		}
	}
	for b, bi in model.bodies {
		if int(b.component_idx) == comp_idx && !brep_body_is_flat_only(model, u32(bi)) {
			return bi
		}
	}
	return -1
}

brep_components_geometrically_equal :: proc(
	prev_snap, curr_snap: ^Render_Snapshot,
	prev_ci, curr_ci: int,
) -> (equal: bool, reasons: Diff_Change_Reasons, dw, dh, dt: f64) {
	pm := &prev_snap.model
	cm := &curr_snap.model
	p_bi := brep_component_primary_body(pm, prev_ci)
	c_bi := brep_component_primary_body(cm, curr_ci)
	if p_bi < 0 || c_bi < 0 {
		return false, {.Topology}, 0, 0, 0
	}

	psig := brep_body_extract_invariants(pm, p_bi, context.temp_allocator)
	csig := brep_body_extract_invariants(cm, c_bi, context.temp_allocator)
	body_eq, body_reasons := brep_bodies_geometrically_equal(psig, csig)
	reasons |= body_reasons

	pw, ph, pt := brep_component_local_dims(prev_snap, prev_ci, p_bi, &psig)
	cw, ch, ct := brep_component_local_dims(curr_snap, curr_ci, c_bi, &csig)
	// Align canonical 2D extents when aspect rotated 90 deg in plane
	if math.abs(cw - ph) + math.abs(ch - pw) + 1.0 < math.abs(cw - pw) + math.abs(ch - ph) {
		cw, ch = ch, cw
	}
	dw = cw - pw
	dh = ch - ph
	dt = ct - pt
	// Fusion can rotate the planar UV frame without editing the body. Its
	// projected bounding box then changes even though the analytic edges match.
	if body_eq { dw, dh = 0, 0 }
	if math.abs(dw) > DIFF_DIST_TOL_MM || math.abs(dh) > DIFF_DIST_TOL_MM || math.abs(dt) > DIFF_DIST_TOL_MM {
		reasons |= {.Dimensions}
	}

	p_flat_ok := prev_ci < len(prev_snap.comp_analysis) ? prev_snap.comp_analysis[prev_ci].lay_flattable : true
	c_flat_ok := curr_ci < len(curr_snap.comp_analysis) ? curr_snap.comp_analysis[curr_ci].lay_flattable : true
	if p_flat_ok && !c_flat_ok {
		reasons |= {.Non_Flat}
	} else if p_flat_ok != c_flat_ok {
		reasons |= {.Features}
	}

	p_engr := prev_ci < len(prev_snap.comp_analysis) ? prev_snap.comp_analysis[prev_ci].engrave_face_count : 0
	c_engr := curr_ci < len(curr_snap.comp_analysis) ? curr_snap.comp_analysis[curr_ci].engrave_face_count : 0
	if p_engr != c_engr {
		reasons |= {.Engrave}
	}

	p_fn, p_has_fn := Vec3_f64{}, false
	if prev_ci < len(prev_snap.comp_analysis) && p_flat_ok {
		p_fn = prev_snap.comp_analysis[prev_ci].front_normal
		p_has_fn = true
	}
	c_fn, c_has_fn := Vec3_f64{}, false
	if curr_ci < len(curr_snap.comp_analysis) && c_flat_ok {
		c_fn = curr_snap.comp_analysis[curr_ci].front_normal
		c_has_fn = true
	}
	pscores := brep_extract_score_invariants(pm, prev_ci, psig.centroid, p_fn, p_has_fn)
	cscores := brep_extract_score_invariants(cm, curr_ci, csig.centroid, c_fn, c_has_fn)
	if len(pscores) != len(cscores) {
		reasons |= {.Score}
	} else if len(pscores) > 0 {
		used_s := make([]bool, len(cscores), context.temp_allocator)
		for ps in pscores {
			matched := false
			for cs, j in cscores {
				if used_s[j] || ps.edge_count != cs.edge_count { continue }
				if math.abs(ps.total_len - cs.total_len) <= DIFF_DIST_TOL_MM &&
				   math.abs(ps.dist_to_c - cs.dist_to_c) <= DIFF_DIST_TOL_MM &&
				   math.abs(ps.signed_off_n - cs.signed_off_n) <= DIFF_DIST_TOL_MM {
					used_s[j] = true
					matched = true
					break
				}
			}
			if !matched {
				reasons |= {.Score}
				break
			}
		}
	}

	return (body_eq && reasons == {}), reasons, dw, dh, dt
}

bbox_union :: proc(a, b: BBox_f64) -> BBox_f64 {
	return BBox_f64{
		min = {min(a.min.x, b.min.x), min(a.min.y, b.min.y), min(a.min.z, b.min.z)},
		max = {max(a.max.x, b.max.x), max(a.max.y, b.max.y), max(a.max.z, b.max.z)},
	}
}

diff_compute :: proc(prev_snap, curr_snap: ^Render_Snapshot, vs: ^Vector_Space_State = nil, allocator := context.allocator) -> Model_Diff {
	d := Model_Diff{
		mode              = .Overlay,
		curr_body_diff    = make([dynamic]Diff_Kind, allocator),
		prev_body_diff    = make([dynamic]Diff_Kind, allocator),
		curr_to_prev      = make([dynamic]u32, allocator),
		changes           = make([dynamic]Diff_Change_Item, allocator),
		active_change     = -1,
		relink_change_idx = -1,
		relink_hover_comp = max(u32),
		relink_hover_body = max(u32),
	}
	if prev_snap == nil || curr_snap == nil {
		return d
	}

	pm := &prev_snap.model
	cm := &curr_snap.model
	resize(&d.curr_body_diff, len(cm.bodies))
	resize(&d.curr_to_prev, len(cm.bodies))
	resize(&d.prev_body_diff, len(pm.bodies))
	for ci in 0 ..< len(cm.bodies) {
		d.curr_to_prev[ci] = max(u32)
	}

	find_laid_group :: proc(vs: ^Vector_Space_State, tok, name: string, prev_comp_idx, prev_body_id: u32) -> (pg_id: u32, laid: bool) {
		if vs == nil { return 0, false }
		for &it in vs.items {
			if it.kind != .Part || it.detached { continue }
			it_tok := flat_item_token(vs, &it)
			it_name := flat_item_name(vs, &it)
			if len(tok) > 0 && it_tok == tok {
				return it.part_group_id, true
			}
			if len(tok) == 0 && len(name) > 0 && it_name == name {
				return it.part_group_id, true
			}
			if prev_comp_idx != max(u32) && len(it_tok) == 0 && it.source_comp_idx == prev_comp_idx {
				return it.part_group_id, true
			}
			if prev_body_id != max(u32) && len(it_tok) == 0 && it.source_body_id == prev_body_id {
				return it.part_group_id, true
			}
		}
		return 0, false
	}

	// Track which laid Vector Space groups were matched to curr_snap
	matched_pgs := make([dynamic]u32, 0, 16, context.temp_allocator)
	mark_pg_matched :: proc(list: ^[dynamic]u32, pg: u32) {
		if pg == 0 { return }
		for v in list^ { if v == pg { return } }
		append(list, pg)
	}

	if len(cm.components) > 0 && len(pm.components) > 0 {
		// Component-centric matching (ignores 3D move, rotate, rename, reparent)
		prev_leaf := make([]bool, len(pm.components), context.temp_allocator)
		for ci in 0 ..< len(pm.components) {
			if (pm.components[ci].flags & BRP0_COMP_FLAG_LEAF) != 0 || brep_component_first_display_body(pm, ci) >= 0 {
				prev_leaf[ci] = true
			}
		}
		curr_leaf := make([]bool, len(cm.components), context.temp_allocator)
		for ci in 0 ..< len(cm.components) {
			if (cm.components[ci].flags & BRP0_COMP_FLAG_LEAF) != 0 || brep_component_first_display_body(cm, ci) >= 0 {
				curr_leaf[ci] = true
			}
		}

		prev_matched := make([]bool, len(pm.components), context.temp_allocator)
		for ci in 0 ..< len(cm.components) {
			if !curr_leaf[ci] { continue }
			ctok := brep_component_token(cm, ci)
			cname := brep_component_name(cm, ci)
			c_disp_bi := brep_component_first_display_body(cm, ci)
			c_bbox := (c_disp_bi >= 0) ? BBox_f64{min = cm.bodies[c_disp_bi].bbox_min, max = cm.bodies[c_disp_bi].bbox_max} : BBox_f64{}

			matched_pi := -1
			if len(ctok) > 0 {
				for pi in 0 ..< len(pm.components) {
					if !prev_leaf[pi] || prev_matched[pi] { continue }
					if brep_component_token(pm, pi) == ctok {
						matched_pi = pi
						break
					}
				}
			}
			if matched_pi < 0 && len(cname) > 0 {
				// A name fallback must be unique and cannot consume a later exact token match.
				for pi in 0 ..< len(pm.components) {
					if !prev_leaf[pi] || brep_component_name(pm, pi) != cname { continue }
					if matched_pi >= 0 || prev_matched[pi] || brep_find_component_by_token(cm, brep_component_token(pm, pi)) >= 0 {
						matched_pi = -1
						break
					}
					matched_pi = pi
				}
				if matched_pi >= 0 {
					for other in 0 ..< len(cm.components) {
						if other != ci && curr_leaf[other] && brep_component_name(cm, other) == cname {
							matched_pi = -1
							break
						}
					}
				}
			}

			if matched_pi < 0 {
				// Added component
				for b, bi in cm.bodies {
					if int(b.component_idx) == ci && !brep_body_is_flat_only(cm, u32(bi)) {
						d.curr_body_diff[bi] = .Added
					}
				}
				c_pri := brep_component_primary_body(cm, ci)
				csig := (c_pri >= 0) ? brep_body_extract_invariants(cm, c_pri, context.temp_allocator) : Body_Invariant_Sig{}
				cw, ch_dim, ct_dim := f64(0), f64(0), f64(0)
				if c_pri >= 0 { cw, ch_dim, ct_dim = brep_component_local_dims(curr_snap, ci, c_pri, &csig) }
				append(&d.changes, Diff_Change_Item{
					kind              = .Added,
					conflict          = .Added_Part,
					resolution        = .Pending,
					curr_comp_idx     = u32(ci),
					prev_comp_idx     = max(u32),
					curr_body_id      = (c_disp_bi >= 0) ? u32(c_disp_bi) : max(u32),
					prev_body_id      = max(u32),
					component_token   = len(ctok) > 0 ? strings.clone(ctok, allocator) : "",
					name              = strings.clone(cname, allocator),
					new_qty           = max(cm.components[ci].visible_qty, u32(1)),
					delta_w_mm        = cw,
					delta_h_mm        = ch_dim,
					delta_t_mm        = ct_dim,
					bbox              = c_bbox,
					relinked_comp_idx = max(u32),
				})
				continue
			}

			prev_matched[matched_pi] = true
			p_disp_bi := brep_component_first_display_body(pm, matched_pi)
			p_bbox := (p_disp_bi >= 0) ? BBox_f64{min = pm.bodies[p_disp_bi].bbox_min, max = pm.bodies[p_disp_bi].bbox_max} : c_bbox
			ptok := brep_component_token(pm, matched_pi)
			pname := brep_component_name(pm, matched_pi)
			pg_id, is_laid := find_laid_group(vs, ptok, pname, u32(matched_pi), (p_disp_bi >= 0) ? u32(p_disp_bi) : max(u32))
			if !is_laid && ctok != ptok && len(ctok) > 0 {
				pg_id, is_laid = find_laid_group(vs, ctok, cname, u32(ci), u32(c_disp_bi))
			}
			if is_laid { mark_pg_matched(&matched_pgs, pg_id) }

			// Map display bodies for ghost rendering
			if p_disp_bi >= 0 {
				for b, bi in cm.bodies {
					if int(b.component_idx) == ci && !brep_body_is_flat_only(cm, u32(bi)) {
						d.curr_to_prev[bi] = u32(p_disp_bi)
					}
				}
			}

			geom_eq, reasons, dw, dh, dt := brep_components_geometrically_equal(prev_snap, curr_snap, matched_pi, ci)
			pqty := max(pm.components[matched_pi].visible_qty, u32(1))
			cqty := max(cm.components[ci].visible_qty, u32(1))
			qty_changed := pqty != cqty

			if geom_eq {
				if is_laid && qty_changed {
					// Prompt Qty_Changed in conflict queue when laid part's quantity changed!
					for b, bi in cm.bodies {
						if int(b.component_idx) == ci && !brep_body_is_flat_only(cm, u32(bi)) {
							d.curr_body_diff[bi] = .Modified
						}
					}
					for b, pi_b in pm.bodies {
						if int(b.component_idx) == matched_pi && !brep_body_is_flat_only(pm, u32(pi_b)) {
							d.prev_body_diff[pi_b] = .Modified
						}
					}
					append(&d.changes, Diff_Change_Item{
						kind              = .Modified,
						conflict          = .Qty_Changed,
						resolution        = .Pending,
						reasons           = {.Quantity},
						curr_comp_idx     = u32(ci),
						prev_comp_idx     = u32(matched_pi),
						curr_body_id      = (c_disp_bi >= 0) ? u32(c_disp_bi) : max(u32),
						prev_body_id      = (p_disp_bi >= 0) ? u32(p_disp_bi) : max(u32),
						part_group_id     = pg_id,
						component_token   = len(ctok) > 0 ? strings.clone(ctok, allocator) : "",
						name              = strings.clone(cname, allocator),
						old_qty           = pqty,
						new_qty           = cqty,
						bbox              = bbox_union(p_bbox, c_bbox),
						relinked_comp_idx = max(u32),
					})
				} else {
					for b, bi in cm.bodies {
						if int(b.component_idx) == ci && !brep_body_is_flat_only(cm, u32(bi)) {
							d.curr_body_diff[bi] = .Unchanged
						}
					}
					for b, pi_b in pm.bodies {
						if int(b.component_idx) == matched_pi && !brep_body_is_flat_only(pm, u32(pi_b)) {
							d.prev_body_diff[pi_b] = .Unchanged
						}
					}
				}
			} else {
				if qty_changed { reasons |= {.Quantity} }
				for b, bi in cm.bodies {
					if int(b.component_idx) == ci && !brep_body_is_flat_only(cm, u32(bi)) {
						d.curr_body_diff[bi] = .Modified
					}
				}
				for b, pi_b in pm.bodies {
					if int(b.component_idx) == matched_pi && !brep_body_is_flat_only(pm, u32(pi_b)) {
						d.prev_body_diff[pi_b] = .Modified
					}
				}
				c_flat_ok := ci < len(curr_snap.comp_analysis) ? curr_snap.comp_analysis[ci].lay_flattable : true
				conflict := (is_laid && !c_flat_ok) ? Diff_Conflict_Kind.Became_Non_Flat : Diff_Conflict_Kind.Geometry_Changed
				append(&d.changes, Diff_Change_Item{
					kind              = .Modified,
					conflict          = conflict,
					resolution        = .Pending,
					reasons           = reasons,
					curr_comp_idx     = u32(ci),
					prev_comp_idx     = u32(matched_pi),
					curr_body_id      = (c_disp_bi >= 0) ? u32(c_disp_bi) : max(u32),
					prev_body_id      = (p_disp_bi >= 0) ? u32(p_disp_bi) : max(u32),
					part_group_id     = pg_id,
					component_token   = len(ctok) > 0 ? strings.clone(ctok, allocator) : "",
					name              = strings.clone(cname, allocator),
					old_qty           = pqty,
					new_qty           = cqty,
					delta_w_mm        = dw,
					delta_h_mm        = dh,
					delta_t_mm        = dt,
					bbox              = bbox_union(p_bbox, c_bbox),
					relinked_comp_idx = max(u32),
				})
			}
		}

		// Unmatched previous components -> Missing_Part (if laid) or Removed_Unlaid
		for pi in 0 ..< len(pm.components) {
			if !prev_leaf[pi] || prev_matched[pi] { continue }
			ptok := brep_component_token(pm, pi)
			pname := brep_component_name(pm, pi)
			p_disp_bi := brep_component_first_display_body(pm, pi)
			p_bbox := (p_disp_bi >= 0) ? BBox_f64{min = pm.bodies[p_disp_bi].bbox_min, max = pm.bodies[p_disp_bi].bbox_max} : BBox_f64{}
			for b, pi_b in pm.bodies {
				if int(b.component_idx) == pi && !brep_body_is_flat_only(pm, u32(pi_b)) {
					d.prev_body_diff[pi_b] = .Removed
				}
			}
			pg_id, is_laid := find_laid_group(vs, ptok, pname, u32(pi), (p_disp_bi >= 0) ? u32(p_disp_bi) : max(u32))
			if is_laid { mark_pg_matched(&matched_pgs, pg_id) }
			p_pri := brep_component_primary_body(pm, pi)
			psig := (p_pri >= 0) ? brep_body_extract_invariants(pm, p_pri, context.temp_allocator) : Body_Invariant_Sig{}
			pw, ph_dim, pt_dim := f64(0), f64(0), f64(0)
			if p_pri >= 0 { pw, ph_dim, pt_dim = brep_component_local_dims(prev_snap, pi, p_pri, &psig) }
			append(&d.changes, Diff_Change_Item{
				kind              = .Removed,
				conflict          = is_laid ? .Missing_Part : .Removed_Unlaid,
				resolution        = .Pending,
				curr_comp_idx     = max(u32),
				prev_comp_idx     = u32(pi),
				curr_body_id      = max(u32),
				prev_body_id      = (p_disp_bi >= 0) ? u32(p_disp_bi) : max(u32),
				part_group_id     = pg_id,
				component_token   = len(ptok) > 0 ? strings.clone(ptok, allocator) : "",
				name              = strings.clone(pname, allocator),
				old_qty           = max(pm.components[pi].visible_qty, u32(1)),
				delta_w_mm        = -pw,
				delta_h_mm        = -ph_dim,
				delta_t_mm        = -pt_dim,
				bbox              = p_bbox,
				relinked_comp_idx = max(u32),
			})
		}
	} else {
		// Legacy body-only .brp0 fallback (e.g. cabinet_v1 -> cabinet_v2), also rigid-motion invariant
		prev_matched := make([]bool, len(pm.bodies), context.temp_allocator)
		for ci in 0 ..< len(cm.bodies) {
			if brep_body_is_flat_only(cm, u32(ci)) {
				d.curr_body_diff[ci] = .Unchanged
				continue
			}
			cname := brep_body_name(cm, ci)
			matched_pi := -1
			for pi in 0 ..< len(pm.bodies) {
				if prev_matched[pi] || brep_body_is_flat_only(pm, u32(pi)) { continue }
				if brep_body_name(pm, pi) == cname {
					matched_pi = pi
					break
				}
			}

			cb := cm.bodies[ci]
			c_bbox := BBox_f64{min = cb.bbox_min, max = cb.bbox_max}
			csig := brep_body_extract_invariants(cm, ci, context.temp_allocator)
			cw, ch_dim, ct_dim := brep_body_local_dims(cm, ci, csig)

			if matched_pi < 0 {
				d.curr_body_diff[ci] = .Added
				append(&d.changes, Diff_Change_Item{
					kind              = .Added,
					conflict          = .Added_Part,
					resolution        = .Pending,
					curr_comp_idx     = max(u32),
					prev_comp_idx     = max(u32),
					curr_body_id      = u32(ci),
					prev_body_id      = max(u32),
					name              = strings.clone(cname, allocator),
					new_qty           = 1,
					delta_w_mm        = cw,
					delta_h_mm        = ch_dim,
					delta_t_mm        = ct_dim,
					bbox              = c_bbox,
					relinked_comp_idx = max(u32),
				})
				continue
			}

			prev_matched[matched_pi] = true
			d.curr_to_prev[ci] = u32(matched_pi)
			pb := pm.bodies[matched_pi]
			p_bbox := BBox_f64{min = pb.bbox_min, max = pb.bbox_max}
			psig := brep_body_extract_invariants(pm, matched_pi, context.temp_allocator)
			pw, ph_dim, pt_dim := brep_body_local_dims(pm, matched_pi, psig)
			if math.abs(cw - ph_dim) + math.abs(ch_dim - pw) + 1.0 < math.abs(cw - pw) + math.abs(ch_dim - ph_dim) {
				cw, ch_dim = ch_dim, cw
			}

			pg_id, is_laid := find_laid_group(vs, "", cname, max(u32), u32(matched_pi))
			if is_laid { mark_pg_matched(&matched_pgs, pg_id) }

			geom_eq, reasons := brep_bodies_geometrically_equal(psig, csig)
			if geom_eq {
				d.curr_body_diff[ci] = .Unchanged
				d.prev_body_diff[matched_pi] = .Unchanged
			} else {
				d.curr_body_diff[ci] = .Modified
				d.prev_body_diff[matched_pi] = .Modified
				_, can_proj := brep_best_planar_face_for_body(cm, u32(ci))
				conflict := (is_laid && !can_proj) ? Diff_Conflict_Kind.Became_Non_Flat : Diff_Conflict_Kind.Geometry_Changed
				if conflict == .Became_Non_Flat { reasons |= {.Non_Flat} }
				append(&d.changes, Diff_Change_Item{
					kind              = .Modified,
					conflict          = conflict,
					resolution        = .Pending,
					reasons           = reasons,
					curr_comp_idx     = max(u32),
					prev_comp_idx     = max(u32),
					curr_body_id      = u32(ci),
					prev_body_id      = u32(matched_pi),
					part_group_id     = pg_id,
					name              = strings.clone(cname, allocator),
					old_qty           = 1,
					new_qty           = 1,
					delta_w_mm        = cw - pw,
					delta_h_mm        = ch_dim - ph_dim,
					delta_t_mm        = ct_dim - pt_dim,
					bbox              = bbox_union(p_bbox, c_bbox),
					relinked_comp_idx = max(u32),
				})
			}
		}

		for pi in 0 ..< len(pm.bodies) {
			if brep_body_is_flat_only(pm, u32(pi)) || prev_matched[pi] { continue }
			d.prev_body_diff[pi] = .Removed
			pb := pm.bodies[pi]
			pname := brep_body_name(pm, pi)
			pg_id, is_laid := find_laid_group(vs, "", pname, max(u32), u32(pi))
			if is_laid { mark_pg_matched(&matched_pgs, pg_id) }
			psig := brep_body_extract_invariants(pm, pi, context.temp_allocator)
			pw, ph_dim, pt_dim := brep_body_local_dims(pm, pi, psig)
			append(&d.changes, Diff_Change_Item{
				kind              = .Removed,
				conflict          = is_laid ? .Missing_Part : .Removed_Unlaid,
				resolution        = .Pending,
				curr_comp_idx     = max(u32),
				prev_comp_idx     = max(u32),
				curr_body_id      = max(u32),
				prev_body_id      = u32(pi),
				part_group_id     = pg_id,
				name              = strings.clone(pname, allocator),
				old_qty           = 1,
				delta_w_mm        = -pw,
				delta_h_mm        = -ph_dim,
				delta_t_mm        = -pt_dim,
				bbox              = BBox_f64{min = pb.bbox_min, max = pb.bbox_max},
				relinked_comp_idx = max(u32),
			})
		}
	}

	// Check for any non-detached laid part group in Vector Space not yet matched to curr_snap or prev_snap
	if vs != nil {
		seen_orphan := make([dynamic]u32, 0, 8, context.temp_allocator)
		for &it in vs.items {
			if it.kind != .Part || it.detached || it.part_group_id == 0 { continue }
			already := false
			for m in matched_pgs { if m == it.part_group_id { already = true; break } }
			if !already {
				for m in seen_orphan { if m == it.part_group_id { already = true; break } }
			}
			if already { continue }

			// Check if it exists in curr_snap directly
			found_curr := false
			it_tok := flat_item_token(vs, &it)
			it_name := flat_item_name(vs, &it)
			if len(cm.components) > 0 && len(it_tok) > 0 {
				if brep_find_component_by_token(cm, it_tok) >= 0 { found_curr = true }
			} else {
				for bi in 0 ..< len(cm.bodies) {
					if !brep_body_is_flat_only(cm, u32(bi)) && brep_body_name(cm, bi) == it_name {
						found_curr = true
						break
					}
				}
			}
			if found_curr { continue }

			append(&seen_orphan, it.part_group_id)
			sz := flat_item_local_size_mm(vs, &it)
			tok := flat_item_token(vs, &it)
			pname := flat_item_name(vs, &it)
			append(&d.changes, Diff_Change_Item{
				kind              = .Removed,
				conflict          = .Missing_Part,
				resolution        = .Pending,
				curr_comp_idx     = max(u32),
				prev_comp_idx     = max(u32),
				curr_body_id      = max(u32),
				prev_body_id      = max(u32),
				part_group_id     = it.part_group_id,
				component_token   = len(tok) > 0 ? strings.clone(tok, allocator) : "",
				name              = strings.clone(pname, allocator),
				old_qty           = max(it.qty, u32(1)),
				delta_w_mm        = -sz.x,
				delta_h_mm        = -sz.y,
				bbox              = cm.bbox,
				relinked_comp_idx = max(u32),
			})
		}
	}

	slice.sort_by(d.changes[:], proc(a, b: Diff_Change_Item) -> bool {
		pa := diff_conflict_priority(a)
		pb := diff_conflict_priority(b)
		if pa != pb { return pa < pb }
		return a.name < b.name
	})

	for &ch, idx in d.changes {
		ch.id = u32(idx + 1)
	}
	diff_recompute_counts(&d)
	d.active = len(d.changes) > 0
	if d.active {
		d.active_change = 0
	}
	return d
}

Relink_Cand :: struct {
	comp_idx: u32,
	body_id:  u32,
	name:     string,
	is_added: bool,
	w, h, t:  f64,
	score:    f64,
}

prepare_relink_candidates :: proc(app: ^App_State) {
	d := &app.diff
	snap := app_get_snapshot(app)
	if snap == nil { d.candidate_count,d.candidates_valid = 0,false; return }
	if d.candidates_valid && d.candidate_change == d.relink_change_idx && d.candidate_generation == snap.generation { return }
	d.candidate_change,d.candidate_generation,d.candidates_valid = d.relink_change_idx,snap.generation,true
	rch := &d.changes[d.relink_change_idx]
	cands := make([dynamic]Relink_Cand, 0, 16, context.temp_allocator)
	ref_w := math.abs(rch.delta_w_mm)
	ref_h := math.abs(rch.delta_h_mm)
	model := &snap.model
	added := make(map[u32]bool,context.temp_allocator)
	for ch in d.changes {
		if ch.conflict == .Added_Part && ch.resolution == .Pending {
			added[len(model.components)>0 ? ch.curr_comp_idx : ch.curr_body_id] = true
		}
	}
	if len(model.components) > 0 {
		for ci in 0 ..< len(model.components) {
			if ci < len(snap.comp_analysis) && !snap.comp_analysis[ci].lay_flattable { continue }
			dbi := brep_component_first_display_body(model, ci)
			if dbi < 0 { continue }
			p_bi := brep_component_primary_body(model, ci)
			cw, ch_d, ct_d := f64(0), f64(0), f64(0)
			if p_bi >= 0 { cw, ch_d, ct_d = brep_component_local_dims(snap, ci, p_bi) }
			is_add := added[u32(ci)]
			dim_diff := min(math.abs(cw - ref_w) + math.abs(ch_d - ref_h), math.abs(cw - ref_h) + math.abs(ch_d - ref_w))
			sc := (is_add ? 0.0 : 1000.0) + dim_diff
			append(&cands, Relink_Cand{u32(ci), u32(dbi), brep_component_name(model, ci), is_add, cw, ch_d, ct_d, sc})
		}
	} else {
		for bi in 0 ..< len(model.bodies) {
			if brep_body_is_flat_only(model, u32(bi)) { continue }
			if _, ok_f := brep_best_planar_face_for_body(model, u32(bi)); !ok_f { continue }
			bsig := brep_body_extract_invariants(model, bi, context.temp_allocator)
			cw, ch_d, ct_d := brep_body_local_dims(model, bi, bsig)
			is_add := added[u32(bi)]
			dim_diff := min(math.abs(cw - ref_w) + math.abs(ch_d - ref_h), math.abs(cw - ref_h) + math.abs(ch_d - ref_w))
			sc := (is_add ? 0.0 : 1000.0) + dim_diff
			append(&cands, Relink_Cand{max(u32), u32(bi), brep_body_name(model, bi), is_add, cw, ch_d, ct_d, sc})
		}
	}
	slice.sort_by(cands[:], proc(a, b: Relink_Cand) -> bool { return a.score < b.score })
	d.candidate_count = copy(d.candidates[:],cands[:])
}
