package main

import "core:math"
import "core:mem/virtual"
import "core:slice"

// Packed RGBA for the model viewport only. Arrange and file layers keep
// their editing colors.
SCORE_3D :: u32(0xff000000)
ENGRAVE_3D :: u32(0xff315486) // #865431

// Arrange artwork is mutable. Capture only placed sheet poses, score curves
// and display triangles. A worker never borrows editable items or a BRP0 blob.
Score_Part :: struct {
	body, group, proj: u32,
	pos: Vec2_f64,
	angle: f64,
	box: BBox2_f64,
	basis: Planar_Basis,
	surface: Score_Surface,
	contour_start, contour_end: int,
}

// Half-open ranges in the immutable snapshot edge buffer.
Score_Range :: struct { first, end: u32 }
Score_Line_Swap :: struct { front, back: Score_Range }

Score_Occurrence :: struct {
	fill: Score_Range,
	body: u32,
	frame: Marking_Frame,
}

Score_Surface :: struct {
	basis: Planar_Basis,
	patches: []Fold_Patch,
	cuts, engraving: []Stroke_Edge,
	mesh: []BRP0_Mesh_Vertex,
	reverse_normal: bool,
	lines: Score_Range, // Snapshot only. Includes all linked occurrences.
	projection: Proj_Face_2D, // Snapshot only. Picking never tessellates a sheet on the UI thread.
	occurrences: []Score_Occurrence, // First occurrence owns the flat coordinate system.
}

score_surface_copy :: proc(src: Score_Surface, arena: ^virtual.Arena, keep_projection := false) -> Score_Surface {
	a := arena_allocator(arena)
	dst := Score_Surface{basis=src.basis,patches=slice.clone(src.patches,a),cuts=slice.clone(src.cuts,a),
	                     engraving=slice.clone(src.engraving,a),
	                     mesh=slice.clone(src.mesh,a),reverse_normal=src.reverse_normal,occurrences=slice.clone(src.occurrences,a)}
	for &patch in dst.patches { patch.boundary = slice.clone(patch.boundary,a) }
	if keep_projection {
		dst.projection = src.projection
		dst.projection.loops = slice.clone_to_dynamic(src.projection.loops[:],a)
		for &lp in dst.projection.loops {
			lp.segments = slice.clone_to_dynamic(lp.segments[:],a)
			for &seg in lp.segments { seg.points = slice.clone(seg.points,a) }
		}
	}
	return dst
}

// For rolled stock the flat product's +normal is independent of which skin
// is convex. Use the broadest cylindrical face, ignoring hole walls.
rolled_reverse_normal :: proc(m: ^BRP0_Model, body: BRP0_Body, normal: Vec3_f64) -> bool {
	best: f64
	reverse := false
	for f in m.faces[body.face_start:][:body.face_count] {
		if Surface_Type(f.surface_type) != .Cylinder || f.mesh_index_count == 0 || f.area <= best { continue }
		v := m.mesh_verts[m.mesh_indices[f.mesh_index_start]]
		p := Vec3_f64{f64(v.pos.x),f64(v.pos.y),f64(v.pos.z)}
		n := Vec3_f64{f64(v.normal.x),f64(v.normal.y),f64(v.normal.z)}
		if abs(dot64(n,normal)) < 0.5 { continue }
		best = f.area
		reverse = dot64(n,p-f.origin)*dot64(n,normal) < 0
	}
	return reverse
}

flat_owner_face :: proc(snap: ^Render_Snapshot, fid: u32) -> u32 {
	m := &snap.model
	if int(fid) >= len(m.faces) || int(m.faces[fid].body_id) >= len(m.bodies) { return fid }
	body := m.bodies[m.faces[fid].body_id]
	ci := int(body.component_idx)
	if 2*ci >= len(snap.score_surfaces) { return fid }
	copies := snap.score_surfaces[2*ci].occurrences
	for copy,i in copies {
		if i != 0 && copy.body == body.body_id && fid >= body.face_start && fid-body.face_start < body.face_count {
			return m.bodies[copies[0].body].face_start+(fid-body.face_start)
		}
	}
	return fid
}

// Resolve a display face to a complete manufacturing side. The curved
// face's normal field is the cylinder axis, never its skin normal.
flat_pick_side :: proc(snap: ^Render_Snapshot, picked: u32) -> (back, valid: bool) {
	m := &snap.model
	fid := flat_owner_face(snap,picked)
	if int(fid) >= len(m.faces) { return }
	f := m.faces[fid]
	if int(f.body_id) >= len(m.bodies) { return }
	body := m.bodies[f.body_id]
	ci := int(body.component_idx)
	plane := Surface_Type(f.surface_type) == .Plane
	if ci >= len(snap.comp_analysis) { return false,plane }
	ca := snap.comp_analysis[ci]
	if fid == ca.default_front_face { return false,true }
	if fid == ca.default_back_face { return true,true }
	if m.components[ci].flags & BRP0_COMP_FLAG_SHEET_METAL == 0 { return false,plane }
	if !ca.lay_flattable || 2*ci+1 >= len(snap.score_surfaces) { return }
	sides := snap.score_surfaces[2*ci:][:2]
	if len(sides[0].patches) > 0 {
		for side,i in sides {
			for patch in side.patches {
				b := patch.bend
				if plane {
					if dot64(f.normal,patch.basis.n) > 0.99999 &&
					   abs(dot64(f.origin-patch.basis.origin,f.normal)) < COPLANAR_TOL_MM { return i == 1,true }
					if b.flange > 0 {
						exit := fold_exit(patch.basis,b)
						if dot64(f.normal,exit.n) > 0.99999 &&
						   abs(dot64(f.origin-exit.origin,f.normal)) < COPLANAR_TOL_MM { return i == 1,true }
					}
				} else if b.angle > 0 && Surface_Type(f.surface_type) == .Cylinder {
					if _,ok := fold_match_rims(m,f,b); ok { return i == 1,true }
				}
			}
		}
		if len(sides[1].patches) > 0 { return }
	}
	n := f.normal
	if !plane {
		if Surface_Type(f.surface_type) != .Cylinder || f.mesh_index_count == 0 { return }
		v := m.mesh_verts[m.mesh_indices[f.mesh_index_start]]
		n = {f64(v.normal.x),f64(v.normal.y),f64(v.normal.z)}
	}
	dp := dot64(n,ca.front_normal)
	return (dp < 0) != sides[0].reverse_normal,abs(dp) >= 0.5
}

Score_Key :: struct {
	model, revision: u64,
	items: rawptr,
	count: int,
}

Score_GPU_Link_Rec :: struct {
	body: u32,
	link: Score_Body_Link_GPU,
}

Score_GPU_Lane :: struct {
	replaced: [dynamic]Score_Range,
	parts:  [dynamic]Score_Part_GPU,
	links:  [dynamic]Score_GPU_Link_Rec,
	curves: [dynamic]Score_Curve_GPU,
	cells:  [dynamic][2]u32,
	ids:    [dynamic]u32,
}

Score_Output :: struct {
	replaced: [dynamic]Score_Range,
	fill_count: u32,
	vertices:   [dynamic]Edge_Vertex,
	gpu_parts:  [dynamic]Score_Part_GPU,
	gpu_links:  [dynamic]Score_Body_Link_GPU,
	gpu_curves: [dynamic]Score_Curve_GPU,
	gpu_cells:  [dynamic][2]u32,
	gpu_ids:    [dynamic]u32,
}

// Copy the same contour boundaries that Arrange uses, before projecting to a part.
// A closed path is queried as a unit, even when some edges lie outside the part.
Score_Path :: struct {
	first,count: int,
	filled: bool,
}

Score_Job :: struct {
	key: Score_Key,
	pending, ready, gpu_mode: bool,
	cursor, path_cursor, body_count: int,
	paths: [dynamic]Score_Path,
	parts: [dynamic]Score_Part,
	curves: [dynamic]Draw_Curve,
	contours: [dynamic]Draw_Curve,
	arena: virtual.Arena,
	surfaces: []Score_Surface,
	ranges: []Draw_Extent,
	receivers, next: []int,
	replaced: [dynamic]Score_Range,
	lanes: [MAX_LANES][]Edge_Vertex,
	fills: [MAX_LANES][]Edge_Vertex,
	lane_gpu: [MAX_LANES]Score_GPU_Lane,
	fill_count: u32,
	vertices: [dynamic]Edge_Vertex,
	gpu_parts: [dynamic]Score_Part_GPU,
	gpu_links: [dynamic]Score_Body_Link_GPU,
	gpu_curves: [dynamic]Score_Curve_GPU,
	gpu_cells: [dynamic][2]u32,
	gpu_ids: [dynamic]u32,
	live: Score_Output,
	live_model: u64,
	generation: u64,
}

score_publish_live :: proc(j: ^Score_Job, snap: ^Render_Snapshot, p: ^Render_Scene_Params) {
	if j.live_model != snap.generation { return }
	p.score_fill_count = j.live.fill_count
	p.score_generation = j.generation
	p.score_vertices = j.live.vertices[:]
	p.score_gpu = {
		generation = j.generation,
		replaced = j.live.replaced[:],
		parts      = j.live.gpu_parts[:],
		links      = j.live.gpu_links[:],
		curves     = j.live.gpu_curves[:],
		grid_cells = j.live.gpu_cells[:],
		grid_ids   = j.live.gpu_ids[:],
	}
}

score_commit_live :: proc(j: ^Score_Job, model_gen: u64) {
	j.live.replaced, j.replaced = j.replaced, j.live.replaced
	j.live.fill_count, j.fill_count = j.fill_count, j.live.fill_count
	j.live.vertices, j.vertices = j.vertices, j.live.vertices
	j.live.gpu_parts, j.gpu_parts = j.gpu_parts, j.live.gpu_parts
	j.live.gpu_links, j.gpu_links = j.gpu_links, j.live.gpu_links
	j.live.gpu_curves, j.gpu_curves = j.gpu_curves, j.live.gpu_curves
	j.live.gpu_cells, j.gpu_cells = j.gpu_cells, j.live.gpu_cells
	j.live.gpu_ids, j.gpu_ids = j.gpu_ids, j.live.gpu_ids
	j.live_model = model_gen
	j.generation += 1
}

score_inv_frame_link :: proc(frame: Marking_Frame, part_idx: u32) -> Score_Body_Link_GPU {
	src, dst := frame.src, frame.dst
	row :: proc(su, sv, sn: f64, orig: f64, du, dv, dn, dorig: Vec3_f64) -> [4]f32 {
		m := du * su + dv * sv + dn * sn
		t := orig - dot64(m, dorig)
		return {f32(m.x), f32(m.y), f32(m.z), f32(t)}
	}
	return Score_Body_Link_GPU{
		row0      = row(src.u.x, src.v.x, src.n.x, src.origin.x, dst.u, dst.v, dst.n, dst.origin),
		row1      = row(src.u.y, src.v.y, src.n.y, src.origin.y, dst.u, dst.v, dst.n, dst.origin),
		row2      = row(src.u.z, src.v.z, src.n.z, src.origin.z, dst.u, dst.v, dst.n, dst.origin),
		part_idx  = part_idx,
		next_link = max(u32),
		has_xform = 1,
	}
}

score_encode_curve_gpu :: proc(c: Draw_Curve, box: BBox2_f64, color: u32) -> Score_Curve_GPU {
	q := Score_Curve_GPU{
		ab    = {f32(c.a.x), f32(c.a.y), f32(c.b.x), f32(c.b.y)},
		uv    = {f32(c.u.x), f32(c.u.y), f32(c.v.x), f32(c.v.y)},
		bbox  = {f32(box.min.x), f32(box.min.y), f32(box.max.x), f32(box.max.y)},
		kind  = u32(c.kind),
		color = color,
	}
	if c.kind == .Arc || c.kind == .Circle {
		q.uv.z = f32(draw_angle(c.a - c.u) + min(c.v.x, 0.0))
		q.uv.w = f32(math.abs(c.v.x))
		q.radius = f32(draw_len(c.a - c.u))
	}
	return q
}

score_build_gpu_part :: proc(lane: ^Score_GPU_Lane, part: Score_Part, strokes,closed: []Draw_Curve) {
	surface := part.surface
	stroke_start := len(lane.curves)
	grid_box := BBox2_f64{}
	grid_init := false
	for c in strokes {
		box := draw_bounds(c)
		color := c.layer == .Engrave ? ENGRAVE_3D : SCORE_3D
		append(&lane.curves, score_encode_curve_gpu(c, box, color))
		bbox2_expand_point(&grid_box, box.min, &grid_init)
		bbox2_expand_point(&grid_box, box.max, &grid_init)
	}
	stroke_count := len(lane.curves) - stroke_start
	grid_offset := u32(len(lane.cells))
	nx,ny: int
	inv_cw,inv_ch: f64
	if stroke_count > 0 {
		gw := max(grid_box.max.x - grid_box.min.x, 1e-3)
		gh := max(grid_box.max.y - grid_box.min.y, 1e-3)
		aspect := clamp_f64(gw / gh, 0.125, 8.0)
		target_cells := f64(clamp(stroke_count / 2, 1, 1024))
		nx = clamp(int(math.round(math.sqrt(target_cells * aspect))), 1, 32)
		ny = clamp(int(math.round(math.sqrt(target_cells / aspect))), 1, 32)
		cell_w := gw / f64(nx)
		cell_h := gh / f64(ny)
		inv_cw = 1.0 / cell_w
		inv_ch = 1.0 / cell_h
		pad_x := cell_w * 0.15 + 0.5
		pad_y := cell_h * 0.15 + 0.5
		total_cells := nx * ny
		counts := make([]u32, total_cells, context.temp_allocator)
		for ci in stroke_start ..< len(lane.curves) {
			b := lane.curves[ci].bbox
			x0 := clamp(int(math.floor((f64(b.x) - pad_x - grid_box.min.x) * inv_cw)), 0, nx - 1)
			y0 := clamp(int(math.floor((f64(b.y) - pad_y - grid_box.min.y) * inv_ch)), 0, ny - 1)
			x1 := clamp(int(math.floor((f64(b.z) + pad_x - grid_box.min.x) * inv_cw)), 0, nx - 1)
			y1 := clamp(int(math.floor((f64(b.w) + pad_y - grid_box.min.y) * inv_ch)), 0, ny - 1)
			for cy in y0 ..= y1 {
				row_off := cy * nx
				for cx in x0 ..= x1 { counts[row_off + cx] += 1 }
			}
		}
		ids_base := u32(len(lane.ids))
		running := ids_base
		cursors := make([]u32, total_cells, context.temp_allocator)
		reserve(&lane.cells, len(lane.cells) + total_cells)
		for cnt, i in counts {
			append(&lane.cells, [2]u32{running, cnt})
			cursors[i] = running
			running += cnt
		}
		resize(&lane.ids, int(running))
		for ci in stroke_start ..< len(lane.curves) {
			b := lane.curves[ci].bbox
			x0 := clamp(int(math.floor((f64(b.x) - pad_x - grid_box.min.x) * inv_cw)), 0, nx - 1)
			y0 := clamp(int(math.floor((f64(b.y) - pad_y - grid_box.min.y) * inv_ch)), 0, ny - 1)
			x1 := clamp(int(math.floor((f64(b.z) + pad_x - grid_box.min.x) * inv_cw)), 0, nx - 1)
			y1 := clamp(int(math.floor((f64(b.w) + pad_y - grid_box.min.y) * inv_ch)), 0, ny - 1)
			for cy in y0 ..= y1 {
				row_off := cy * nx
				for cx in x0 ..= x1 {
					slot := cursors[row_off + cx]
					lane.ids[slot] = u32(ci)
					cursors[row_off + cx] = slot + 1
				}
			}
		}
	}

	// Encode closed engrave contours with Y-sorted binary skip-tree for GPU even-odd fill
	fill_start := u32(len(lane.curves))
	fill_count := u32(0)
	fill_box := [4]f32{1e30, 1e30, -1e30, -1e30}
	if len(closed) > 0 {
		for c in closed {
			box := draw_bounds(c)
			e := score_encode_curve_gpu(c, box, 0)
			e.bbox = {f32(box.min.y), f32(box.max.y), f32(box.max.x), 0}
			e.extra = transmute(u32)f32(box.min.x)
			fill_box.x = min(fill_box.x, f32(box.min.x))
			fill_box.y = min(fill_box.y, f32(box.min.y))
			fill_box.z = max(fill_box.z, f32(box.max.x))
			fill_box.w = max(fill_box.w, f32(box.max.y))
			append(&lane.curves, e)
		}
		fill_count = u32(len(lane.curves)) - fill_start
		span := lane.curves[fill_start:]
		if len(span) >= 64 {
			slice.sort_by(span, proc(a, b: Score_Curve_GPU) -> bool { return a.bbox.x < b.bbox.x })
			for width := 2; width <= len(span); width *= 2 {
				for j := 0; j + width <= len(span); j += width {
					a, b := &span[j], &span[j + width / 2]
					y0, y1 := a.bbox.x, a.bbox.y
					if width == 2 {
						y0, y1 = min(y0, b.bbox.x), max(y1, b.bbox.y)
					} else {
						y0 = min(transmute(f32)a.color, transmute(f32)b.color)
						y1 = max(a.bbox.w, b.bbox.w)
					}
					a.color, a.bbox.w = transmute(u32)y0, y1
					a.kind = (a.kind & 3) | (u32(width) << 2)
				}
			}
		}
	}

	basis := part.basis
	flags: u32 = 1 // planar
	bend: Single_Bend
	if part.contour_end == part.contour_start {
		if len(surface.patches) == 1 {
			basis = surface.patches[0].basis
			bend = surface.patches[0].bend
			if bend.angle != 0 { flags = 4 } // single bend
		} else if len(surface.patches) == 0 {
			flags = 2 // rolled stock
			if surface.reverse_normal { flags |= 8 }
		}
	}
	// Imported pockets lower the receiving skin below the nominal flat plane.
	tol: f32 = 0.05
	if len(surface.engraving) > 0 && part.contour_start == part.contour_end {
		tol = f32(ENGRAVE_DEPTH_MM + ENGRAVE_DEPTH_TOL_MM)
	}
	part_idx := u32(len(lane.parts))
	append(&lane.parts, Score_Part_GPU{
		origin_flags      = {f32(basis.origin.x), f32(basis.origin.y), f32(basis.origin.z), transmute(f32)flags},
		u_tol             = {f32(basis.u.x), f32(basis.u.y), f32(basis.u.z), tol},
		v_width           = {f32(basis.v.x), f32(basis.v.y), f32(basis.v.z), f32(bend.width)},
		n_straight        = {f32(basis.n.x), f32(basis.n.y), f32(basis.n.z), f32(bend.straight)},
		bend_start_dev    = {f32(bend.start.x), f32(bend.start.y), f32(bend.start.z), f32(bend.developed)},
		bend_across_ang   = {f32(bend.across.x), f32(bend.across.y), f32(bend.across.z), f32(bend.angle)},
		bend_along_flange = {f32(bend.along.x), f32(bend.along.y), f32(bend.along.z), f32(bend.flange)},
		bend_radial_rad   = {f32(bend.radial.x), f32(bend.radial.y), f32(bend.radial.z), f32(length64(bend.radial))},
		grid_min          = {f32(grid_box.min.x), f32(grid_box.min.y)},
		grid_inv_cell     = {f32(inv_cw), f32(inv_ch)},
		grid_dims         = {u32(nx), u32(ny)},
		grid_offset       = grid_offset,
		fill_start        = fill_start,
		fill_count        = fill_count,
		fill_box          = fill_box,
	})
	append(&lane.links, Score_GPU_Link_Rec{
		body = part.body,
		link = Score_Body_Link_GPU{part_idx = part_idx, next_link = max(u32)},
	})
	if len(surface.occurrences) > 1 {
		for copy in surface.occurrences[1:] {
			append(&lane.links, Score_GPU_Link_Rec{
				body = copy.body,
				link = score_inv_frame_link(copy.frame, part_idx),
			})
		}
	}
}

// Clip a stroke in barycentric coordinates. Interpolation uses the same
// triangle as the shaded pass, including the exact boundary of mesh holes.
score_triangle :: proc(out: ^[dynamic]Edge_Vertex, body: u32, xyz: [3]Vec3_f64, uv: [3]Vec2_f64, a,b: Vec2_f64, color: u32) {
	u,v := uv[1]-uv[0],uv[2]-uv[0]
	det := draw_cross(u,v)
	if abs(det) < 1e-12 { return }
	x := Vec2_f64{draw_cross(a-uv[0],v),draw_cross(u,a-uv[0])}/det
	y := Vec2_f64{draw_cross(b-uv[0],v),draw_cross(u,b-uv[0])}/det
	lo,hi: f64 = 0,1
	for s,i in ([3]f64{x.x,x.y,1-x.x-x.y}) {
		e := ([3]f64{y.x,y.y,1-y.x-y.y})[i]
		if s < 0 && e < 0 { return }
		if s < 0 { lo = max(lo,s/(s-e)) }
		if e < 0 { hi = min(hi,s/(s-e)) }
	}
	if hi-lo < 1e-9 { return }
	for t in ([2]f64{lo,hi}) {
		w := x+(y-x)*t
		p := xyz[0]+(xyz[1]-xyz[0])*w.x+(xyz[2]-xyz[0])*w.y
		append(out,Edge_Vertex{pos={f32(p.x),f32(p.y),f32(p.z)},edge_id=color,
		                       face_id=max(u32),flags=body | 0x80000000})
	}
}

score_path :: proc(c: Draw_Curve, path: ^[dynamic]Vec2_f64) {
	clear(path)
	append(path,c.a)
	switch c.kind {
	case .Line: append(path,c.b)
	case .Cubic: cubic_bezier_flatten(c.a,c.u,c.v,c.b,0.005,path)
	case .Arc,.Circle:
		steps := max(4,marking_steps(draw_len(c.a-c.u),c.v.x))
		for k in 1..=steps { append(path,draw_eval(c,f64(k)/f64(steps))) }
	}
}

score_replicate :: proc(dst: ^[dynamic]Edge_Vertex, start: int, copies: []Score_Occurrence) {
	if len(copies) < 2 || start == len(dst^) { return }
	end := len(dst^)
	reserve(dst,start+(end-start)*len(copies))
	for copy in copies[1:] {
		for v in dst^[start:end] {
			p := marking_transform(copy.frame,{f64(v.pos.x),f64(v.pos.y),f64(v.pos.z)})
			append(dst,Edge_Vertex{{f32(p.x),f32(p.y),f32(p.z)},v.edge_id,v.face_id,copy.body|0x80000000})
		}
	}
}

score_worker :: proc(data: rawptr) {
	j := cast(^Score_Job)data
	if lane_idx() == 0 {
		ranges := make([dynamic]Draw_Extent,0,len(j.paths),context.temp_allocator)
		for path,i in j.paths {
			if j.curves[path.first].group != 0 { continue }
			box := draw_bounds(j.curves[path.first])
			valid := true
			for c in j.curves[path.first+1:path.first+path.count] {
				b := draw_bounds(c)
				bbox2_expand_point(&box,b.min,&valid)
				bbox2_expand_point(&box,b.max,&valid)
			}
			append(&ranges,Draw_Extent{box=box,slot=i})
		}
		draw_extent_order(ranges[:])
		if len(ranges) > 0 { draw_extent_build(ranges[:]) }
		j.ranges = ranges[:]

		// Gather placements of the same projected face before resolving parity.
		// Bound paths belong to the face, free paths to individual sheet placements.
		heads := make(map[[2]u32]int,context.temp_allocator)
		receivers := make([dynamic]int,context.temp_allocator)
		j.next = make([]int,len(j.parts),context.temp_allocator)
		for part,i in j.parts {
			key := [2]u32{part.body,part.proj}
			if head,ok := heads[key]; ok {
				j.next[i],j.next[head] = j.next[head],i
			} else {
				heads[key],j.next[i] = i,-1
				append(&receivers,i)
			}
		}
		j.receivers = receivers[:]
	}
	lane_sync()
	out := make([dynamic]Edge_Vertex,context.temp_allocator)
	fill := make([dynamic]Edge_Vertex,context.temp_allocator)
	gpu_lane := Score_GPU_Lane{
		replaced = make([dynamic]Score_Range,context.temp_allocator),
		parts  = make([dynamic]Score_Part_GPU,context.temp_allocator),
		links  = make([dynamic]Score_GPU_Link_Rec,context.temp_allocator),
		curves = make([dynamic]Score_Curve_GPU,context.temp_allocator),
		cells  = make([dynamic][2]u32,context.temp_allocator),
		ids    = make([dynamic]u32,context.temp_allocator),
	}
	strokes := make([dynamic]Draw_Curve,context.temp_allocator)
	projected := make([dynamic]Draw_Curve,context.temp_allocator)
	engrave := make([dynamic]Draw_Curve,context.temp_allocator)
	edges := make([dynamic]Stroke_Edge,context.temp_allocator)
	custom := make([dynamic]Stroke_Edge,context.temp_allocator)
	hits := make([dynamic]int,context.temp_allocator)
	path := make([dynamic]Vec2_f64,context.temp_allocator)
	lines := make([dynamic]Marking_Vertex,context.temp_allocator)
	crossings := make([dynamic]f64,context.temp_allocator)
	limits := make([dynamic]f64,context.temp_allocator)
	first,last := lane_range(len(j.receivers))
	for head in j.receivers[first:last] {
		part := j.parts[head]
		line_start,fill_start := len(out),len(fill)
		clear(&engrave)
		surface := part.surface
		clear(&strokes)
		clear(&projected)
		gpu := j.gpu_mode && len(surface.patches) <= 1
		for index := head; index >= 0; index = j.next[index] {
			placement := &j.parts[index]
			center := placement.pos+(part.box.max-part.box.min)*0.5
			clear(&hits)
			extent := BBox2_f64{}
			valid := false
			for p in ([4]Vec2_f64{part.box.min,part.box.max,{part.box.min.x,part.box.max.y},{part.box.max.x,part.box.min.y}}) {
				bbox2_expand_point(&extent,flat_map_point_sheet_mm(placement.pos,placement.angle,part.box,p),&valid)
			}
			draw_extent_query(j.ranges,extent,&hits)
			if index == head && len(j.ranges) != len(j.paths) {
				for contour,i in j.paths {
					group := j.curves[contour.first].group
					if group != 0 && group == part.group { append(&hits,i) }
				}
			}
			if len(hits) == 0 { continue }
			for idx in hits {
				contour := j.paths[idx]
				for source in j.curves[contour.first:contour.first+contour.count] {
					c := source
					for p,i in ([4]^Vec2_f64{&c.a,&c.b,&c.u,&c.v}) {
						if i == 2 && c.kind == .Line || i == 3 && c.kind != .Cubic { break }
						if c.group == 0 { p^ = rotate_vec2_cw_deg(p^-center,-placement.angle) }
						p.y = -p.y
						p^ += (part.box.min+part.box.max)*0.5
					}
					if c.kind == .Circle || c.kind == .Arc { c.v.x = -c.v.x }
					if contour.filled && (len(surface.patches) > 0 || gpu) {
						append(&engrave,c)
					} else if draw_overlaps(draw_bounds(c),part.box) {
						if gpu && (c.layer == .Engrave || len(surface.patches) == 0) { append(&projected,c) }
						else { append(&strokes,c) }
					}
				}
			}
		}
		// Match Arrange's receiver mask. The imported boundary and all artwork
		// toggle one fill. Leave unedited faces on their immutable triangles.
		if len(engrave) > 0 && part.contour_start == part.contour_end && len(surface.engraving) > 0 {
			for edge in surface.engraving {
				append(&engrave,Draw_Curve{kind=.Line,layer=.Engrave,a=edge.a,b=edge.b})
			}
			for copy in surface.occurrences {
				if copy.fill.end > copy.fill.first { append(&gpu_lane.replaced,copy.fill) }
			}
		}
		if gpu {
			if len(projected)+len(engrave) > 0 { score_build_gpu_part(&gpu_lane,part,projected[:],engrave[:]) }
			clear(&engrave)
			if len(strokes) == 0 { continue }
		}
		// A manually picked plane can differ from both default plate sides.
		// Use its saved cut contours, including holes, in its own basis.
		plane := [1]Fold_Patch{{basis=part.basis}}
		if part.contour_end > part.contour_start {
			clear(&custom)
			for c in j.contours[part.contour_start:part.contour_end] {
				score_path(c,&path)
				for &pt in path { pt.y = -pt.y }
				for h in 1..<len(path) { append(&custom,Stroke_Edge{path[h-1],path[h]}) }
			}
			surface.cuts,surface.patches = custom[:],plane[:]
		}
		for c in strokes {
			color := c.layer == .Engrave ? ENGRAVE_3D : SCORE_3D
			box := draw_bounds(c)
			score_path(c,&path)
			if len(surface.patches) > 0 {
				clear(&lines)
				marking_path(&lines,path[:],surface.cuts,surface.patches,color,&crossings,&limits)
				for v in lines {
					append(&out,Edge_Vertex{pos={f32(v.p.x),f32(v.p.y),f32(v.p.z)},edge_id=v.color,
					                        face_id=max(u32),flags=part.body | 0x80000000})
				}
				continue
			}
			// Shallow rolled stock without a registered fold network. Cast
			// along the saved flat normal onto the corresponding outer skin.
			for k := 0; k+2 < len(surface.mesh); k += 3 {
				xyz: [3]Vec3_f64
				uv: [3]Vec2_f64
				tri: BBox2_f64
				init := false
				for v,h in surface.mesh[k:k+3] {
					xyz[h] = {f64(v.pos.x),f64(v.pos.y),f64(v.pos.z)}
					uv[h] = planar_project_point_ortho(part.basis,xyz[h])
					bbox2_expand_point(&tri,uv[h],&init)
				}
				if !draw_overlaps(box,tri) { continue }
				n := surface.mesh[k].normal
				dir := surface.reverse_normal ? -part.basis.n : part.basis.n
				if dot64(dir,{f64(n.x),f64(n.y),f64(n.z)}) < 0.5 { continue }
				for h in 1..<len(path) { score_triangle(&out,part.body,xyz,uv,path[h-1],path[h],color) }
			}
		}
		score_replicate(&out,line_start,surface.occurrences)
		if len(engrave) == 0 { continue }
		clear(&edges)
		for c in engrave {
			score_path(c,&path)
			for i in 1..<len(path) { append(&edges,Stroke_Edge{path[i-1],path[i]}) }
		}
		clear(&lines)
		for patch in surface.patches { marking_fill(&lines,patch,surface.cuts,edges[:]) }
		for v in lines {
			append(&fill,Edge_Vertex{pos={f32(v.p.x),f32(v.p.y),f32(v.p.z)},edge_id=v.color,
			                         face_id=max(u32),flags=part.body | 0x80000000})
		}
		score_replicate(&fill,fill_start,surface.occurrences)
	}
	j.lanes[lane_idx()] = out[:]
	j.fills[lane_idx()] = fill[:]
	j.lane_gpu[lane_idx()] = gpu_lane
	lane_sync()
	if lane_idx() == 0 {
		clear(&j.vertices)
		for verts in j.lanes[:lane_count()] { append(&j.vertices,..verts) }
		line_count := len(j.vertices)
		for verts in j.fills[:lane_count()] { append(&j.vertices,..verts) }
		j.fill_count = u32(len(j.vertices)-line_count)

		clear(&j.gpu_parts)
		clear(&j.gpu_links)
		clear(&j.gpu_curves)
		clear(&j.gpu_cells)
		clear(&j.gpu_ids)
		clear(&j.replaced)
		for lg in j.lane_gpu[:lane_count()] { append(&j.replaced,..lg.replaced[:]) }
		slice.sort_by(j.replaced[:],proc(a,b: Score_Range) -> bool { return a.first < b.first })
		j.receivers,j.next = nil,nil
		total_gpu_parts := 0
		for lg in j.lane_gpu[:lane_count()] { total_gpu_parts += len(lg.parts) }
		if total_gpu_parts > 0 && j.body_count > 0 {
			resize(&j.gpu_links, j.body_count)
			for &lnk in j.gpu_links { lnk = Score_Body_Link_GPU{part_idx = max(u32), next_link = max(u32)} }
			for lg in j.lane_gpu[:lane_count()] {
				p_off := u32(len(j.gpu_parts))
				c_off := u32(len(j.gpu_curves))
				cell_off := u32(len(j.gpu_cells))
				id_off := u32(len(j.gpu_ids))
				for p in lg.parts {
					gp := p
					gp.grid_offset += cell_off
					gp.fill_start += c_off
					append(&j.gpu_parts, gp)
				}
				append(&j.gpu_curves, ..lg.curves[:])
				for cell in lg.cells {
					append(&j.gpu_cells, [2]u32{cell.x + id_off, cell.y})
				}
				for id in lg.ids {
					append(&j.gpu_ids, id + c_off)
				}
				for rec in lg.links {
					if int(rec.body) >= j.body_count { continue }
					lnk := rec.link
					lnk.part_idx += p_off
					head := &j.gpu_links[rec.body]
					if head.part_idx == max(u32) {
						head^ = lnk
					} else {
						lnk.next_link = head.next_link
						head.next_link = u32(len(j.gpu_links))
						append(&j.gpu_links, lnk)
					}
				}
			}
		}
		j.ranges,j.lanes,j.fills,j.lane_gpu = nil,{},{},{}
	}
	lane_sync()
}

score_refresh :: proc(app: ^App_State, snap: ^Render_Snapshot, p: ^Render_Scene_Params) {
	j,vs := &app.scores,&app.vector_space
	if snap == nil || p.hide_markings || !p.has_design_rect && len(p.tiles) == 0 && !p.board.enabled || vector_space_total_count(vs) == 0 { return }
	key := Score_Key{snap.generation,vs.revision,raw_data(vs.items),vector_space_total_count(vs)}
	if j.pending {
		if worker_pool_active_job(&app.pool) != .None {
			score_publish_live(j, snap, p)
			return
		}
		j.pending,j.ready = false,true
		score_commit_live(j, snap.generation)
	}
	if j.key != key {
		if j.key.model != key.model || len(j.surfaces) != len(snap.score_surfaces) {
			if j.arena.curr_block != nil { arena_destroy(&j.arena) }
			j.surfaces = nil
			if arena_init(&j.arena,1024*1024) != nil { return }
			j.surfaces = make([]Score_Surface,len(snap.score_surfaces),arena_allocator(&j.arena))
			j.live_model = 0
		}
		j.key,j.ready,j.cursor,j.path_cursor = key,false,0,0
		clear(&j.paths)
		clear(&j.parts)
		clear(&j.curves)
		clear(&j.contours)
	}
	// Always publish the last valid 3D markings for this model so 3D scores/engravings
	// never flicker out while edits, drags, or background score rebuilds are in flight.
	score_publish_live(j, snap, p)
	if j.ready { return }
	if !app.headless && (app.vec_transform_active || app_is_loading(app)) { return }
	if j.parts.allocator.procedure == nil {
		j.replaced = make([dynamic]Score_Range,app.allocator)
		j.live.replaced = make([dynamic]Score_Range,app.allocator)
		j.parts = make([dynamic]Score_Part,app.allocator)
		j.curves = make([dynamic]Draw_Curve,app.allocator)
		j.paths = make([dynamic]Score_Path,app.allocator)
		j.contours = make([dynamic]Draw_Curve,app.allocator)
		j.vertices = make([dynamic]Edge_Vertex,app.allocator)
		j.gpu_parts = make([dynamic]Score_Part_GPU,app.allocator)
		j.gpu_links = make([dynamic]Score_Body_Link_GPU,app.allocator)
		j.gpu_curves = make([dynamic]Score_Curve_GPU,app.allocator)
		j.gpu_cells = make([dynamic][2]u32,app.allocator)
		j.gpu_ids = make([dynamic]u32,app.allocator)
		j.live.vertices = make([dynamic]Edge_Vertex,app.allocator)
		j.live.gpu_parts = make([dynamic]Score_Part_GPU,app.allocator)
		j.live.gpu_links = make([dynamic]Score_Body_Link_GPU,app.allocator)
		j.live.gpu_curves = make([dynamic]Score_Curve_GPU,app.allocator)
		j.live.gpu_cells = make([dynamic][2]u32,app.allocator)
		j.live.gpu_ids = make([dynamic]u32,app.allocator)
	}
	j.gpu_mode = !app.headless
	j.body_count = len(snap.model.bodies)
	m := &snap.model
	start := timer_start()
	sources := artwork_sources(vs)
	total_scan := len(vs.items)
	for src in sources { if src!=nil { total_scan+=len(src.curves) } }
	for j.cursor < total_scan {
		if !app.headless && j.cursor%256 == 0 && timer_elapsed_ms(start) > 0.6 {
			app.needs_redraw = true
			return
		}
		if j.cursor >= len(vs.items) {
			slot := j.cursor-len(vs.items)
			src := sources[0]
			if slot>=len(src.curves) { slot-=len(src.curves); src=sources[1] }
			ct := &src.contours
			if slot==0 { j.path_cursor=0 }
			path := ct.paths[j.path_cursor]
			ac := &src.curves[ct.order[slot]/2]
			if ac.layer == .Score || ac.layer == .Engrave {
				if slot == path.first {
					append(&j.paths,Score_Path{len(j.curves),path.count,path.closed && ac.layer == .Engrave})
				}
				append(&j.curves,art_to_draw(src,ac))
			}
			j.cursor += 1
			if slot+1 == path.first+path.count { j.path_cursor += 1 }
			continue
		}
		it := &vs.items[j.cursor]
		j.cursor += 1
		if it.kind != .Part || it.detached || it.missing || int(it.source_body_id) >= len(m.bodies) { continue }
		b := m.bodies[it.source_body_id]
		if b.component_idx != it.source_comp_idx { continue }
		slot := proj_pool_slot(&vs.proj_pool,it.proj_id)
		if slot < 0 { continue }
		pos,angle := flat_item_world_pose(vs,it)
		part := Score_Part{body=it.source_body_id,group=it.part_group_id,proj=it.proj_id,pos=pos,angle=angle,
		                   box=vs.proj_pool.bboxes[slot],basis=vs.proj_pool.bases[slot]}
		side := 2*int(b.component_idx)+int(it.flipped_side)
		if side < len(j.surfaces) {
			surface := &j.surfaces[side]
			if len(surface.occurrences) == 0 {
				surface^ = score_surface_copy(snap.score_surfaces[side],&j.arena)
			}
			if len(surface.occurrences) > 0 { part.body = surface.occurrences[0].body }
			part.surface = surface^
		}
		base := part.surface.basis
		if length64(base.origin-part.basis.origin) > FOLD_TOL_MM || length64(base.u-part.basis.u) > 1e-8 ||
		   length64(base.v-part.basis.v) > 1e-8 {
			if b.flags & BRP0_BODY_FLAG_SHEET_METAL != 0 { continue }
			local := it^
			local.parent_id,local.rot_deg = FLAT_ITEM_NONE,0
			local.pos_mm = {part.box.min.x,-part.box.max.y}
			part.contour_start = len(j.contours)
			draw_contours(vs,&local,&j.contours,true,.Cut)
			part.contour_end = len(j.contours)
			if part.contour_end == part.contour_start { continue }
		}
		append(&j.parts,part)
	}
	if len(j.parts) == 0 || len(j.curves) == 0 {
		clear(&j.replaced)
		clear(&j.vertices)
		clear(&j.gpu_parts)
		clear(&j.gpu_links)
		clear(&j.gpu_curves)
		clear(&j.gpu_cells)
		clear(&j.gpu_ids)
		j.fill_count = 0
	} else if app.headless {
		lane_run_inline(score_worker,j)
	} else {
		j.pending = worker_pool_dispatch(&app.pool,{kind=.Custom,proc_fn=score_worker,user_data=j})
		return
	}
	j.ready = true
	score_commit_live(j, snap.generation)
	score_publish_live(j, snap, p)
}

// One rectangular stationary panel, a cylindrical bend and an optional
// tangent flange. All coordinates are in the first occurrence's frame.
Single_Bend :: struct {
	start, across, along, radial: Vec3_f64,
	width, straight, developed, angle, flange: f64,
	registered: bool,
}

FOLD_TOL_MM :: 1e-3

Rolled_Skin :: struct {
	origin, axis, radial: Vec3_f64,
	inner, thickness, lo, hi: f64,
}

// A rolled body can contain several tangent cylinders and straight ends.
// Only an outer wall with an opposing coaxial inner wall defines stock.
rolled_skins :: proc(m: ^BRP0_Model, body: BRP0_Body, thickness: f64) -> []Rolled_Skin {
	faces := m.faces[body.face_start:][:body.face_count]
	result := make([dynamic]Rolled_Skin,context.temp_allocator)
	gauge := thickness
	for f in faces {
		if Surface_Type(f.surface_type) != .Cylinder || f.mesh_index_count == 0 { continue }
		axis,ok := normalize64(f.normal)
		if !ok { continue }
		v := m.mesh_verts[m.mesh_indices[f.mesh_index_start]]
		d := Vec3_f64(v.pos)-f.origin
		d -= axis*dot64(d,axis)
		r := length64(d)
		if r <= FOLD_TOL_MM || dot64(Vec3_f64(v.normal),d) < 0.9999*r { continue }
		for g in faces {
			if Surface_Type(g.surface_type) != .Cylinder || g.mesh_index_count == 0 || abs(dot64(axis,g.normal)) < 0.99999 { continue }
			if length64(cross64(g.origin-f.origin,axis)) > FOLD_TOL_MM { continue }
			w := m.mesh_verts[m.mesh_indices[g.mesh_index_start]]
			e := Vec3_f64(w.pos)-f.origin
			e -= axis*dot64(e,axis)
			inner := length64(e)
			if inner <= FOLD_TOL_MM || dot64(Vec3_f64(w.normal),e) > -0.9999*inner { continue }
			if r-inner <= FOLD_TOL_MM || gauge > 0 && abs(r-inner-gauge) > FOLD_TOL_MM { continue }
			if gauge == 0 { gauge = r-inner }
			skin := Rolled_Skin{origin=f.origin,axis=axis,radial=d/r,inner=inner,thickness=gauge}
			tangent := cross64(axis,skin.radial)
			for idx in m.mesh_indices[f.mesh_index_start:][:f.mesh_index_count] {
				p := Vec3_f64(m.mesh_verts[idx].pos)-f.origin
				a := math.atan2(dot64(p,tangent),dot64(p,skin.radial))
				skin.lo,skin.hi = min(skin.lo,a),max(skin.hi,a)
			}
			append(&result,skin)
			break
		}
	}
	return result[:]
}

rolled_material_vertex :: proc(v: BRP0_Mesh_Vertex, skins: []Rolled_Skin) -> Vec4 {
	best := f64(1e30)
	result: Vec4
	for skin in skins {
		d := Vec3_f64(v.pos)-skin.origin
		u := dot64(d,skin.axis)
		d -= skin.axis*u
		tangent := cross64(skin.axis,skin.radial)
		a := math.atan2(dot64(d,tangent),dot64(d,skin.radial))
		angle := clamp_f64(a,skin.lo,skin.hi)
		distance := abs(a-angle)*skin.inner
		if distance >= best { continue }
		normal := skin.radial*math.cos(angle)+tangent*math.sin(angle)
		depth := dot64(d,normal)-skin.inner
		// Exported display vertices can lie several microns off the analytic surface.
		mesh_tol := min(0.01,skin.thickness*0.01)
		if depth < -mesh_tol || depth > skin.thickness+mesh_tol { continue }
		best = distance
		y := angle*skin.inner+dot64(d,cross64(skin.axis,normal))
		skin_face := abs(dot64(Vec3_f64(v.normal),normal)) > 0.9999
		result = {f32(u),f32(y),f32(clamp_f64(depth/skin.thickness,0,1)),skin_face ? -1 : 1}
	}
	return result
}

// Invert the registered skin in the owner's frame. The angle is measured
// around the bend cylinder, so a cut keeps the same layer across both seams.
fold_material_vertex :: proc(v: BRP0_Mesh_Vertex, frame: Marking_Frame, patches: []Fold_Patch, thickness: f64) -> Vec4 {
	if thickness <= 0 { return {} }
	p := Vec3_f64{f64(v.pos.x),f64(v.pos.y),f64(v.pos.z)}
	n := Vec3_f64{f64(v.normal.x),f64(v.normal.y),f64(v.normal.z)}
	if frame.src.n != {} {
		inv := Marking_Frame{frame.dst,frame.src}
		n = marking_transform(inv,p+n)-marking_transform(inv,p)
		p = marking_transform(inv,p)
	}
	best := f64(1e30)
	result: Vec4
	for patch in patches {
		b := patch.bend
		normal := patch.basis.n
		flat := p
		depth := dot64(patch.basis.origin-p,normal)
		if b.angle > 0 {
			r := length64(b.radial)
			if r <= FOLD_TOL_MM { continue }
			d := p-b.start
			x := dot64(d,b.across)
			if x < -FOLD_TOL_MM || x > b.width+FOLD_TOL_MM { continue }
			seam := b.start+b.across*x+b.along*b.straight
			radial := p-seam+b.radial
			angle := math.atan2(dot64(radial,b.along),dot64(radial,b.radial)/r)
			if angle < 0 && b.angle > math.PI && angle < -math.PI/2 { angle += 2*math.PI }
			if angle >= 0 && angle <= b.angle {
				sign := dot64(normal,b.radial) < 0 ? f64(-1) : f64(1)
				normal = (b.radial*(math.cos(angle)/r)+b.along*math.sin(angle))*sign
				depth = (r-length64(radial))*sign
				flat = seam+b.along*(angle/b.angle*b.developed)
			} else if dot64(d,b.along) < b.straight && angle < 0 {
				if dot64(d,b.along) < -FOLD_TOL_MM { continue }
			} else {
				exit := fold_exit(patch.basis,b)
				normal = exit.n
				depth = dot64(exit.origin-p,normal)
				uv := planar_project_point_ortho(exit,p)
				flat = patch.basis.origin+patch.basis.u*uv.x+patch.basis.v*uv.y
				tail := dot64(flat-b.start,b.along)-b.straight-b.developed
				if tail < -FOLD_TOL_MM || tail > b.flange+FOLD_TOL_MM { continue }
			}
		}
		if depth < -FOLD_TOL_MM || depth > thickness+FOLD_TOL_MM { continue }
		error := min(math.abs(depth),math.abs(depth-thickness))
		if error >= best { continue }
		best = error
		uv := planar_project_point_ortho(patch.basis,flat)
		result = {f32(uv.x),f32(uv.y),f32(clamp_f64(depth/thickness,0,1)),math.abs(dot64(n,normal)) > 0.9999 ? -1 : 1}
	}
	return result
}

fold_point :: proc(b: Single_Bend, basis: Planar_Basis, p: Vec2_f64) -> (Vec3_f64, bool) {
	d := basis.origin + basis.u*p.x + basis.v*p.y - b.start
	x, y := dot64(d, b.across), dot64(d, b.along)
	total := b.straight + b.developed + b.flange
	if !(b.developed > 0 && x >= -FOLD_TOL_MM && x <= b.width+FOLD_TOL_MM &&
	     y >= -FOLD_TOL_MM && y <= total+FOLD_TOL_MM &&
	     math.abs(dot64(d, cross64(b.across, b.along))) <= FOLD_TOL_MM) {
		return {}, false
	}
	base := b.start + b.across*clamp_f64(x, 0, b.width)
	if y <= b.straight { return base + b.along*max(y, 0), true }
	// Use the actual developed allowance, independent of which skin is marked.
	return fold_profile(b,base,min(y,total)-b.straight), true
}

fold_profile :: proc(b: Single_Bend, base: Vec3_f64, travel: f64) -> Vec3_f64 {
	a := b.angle * min(travel/b.developed,1)
	r := length64(b.radial)
	tail := max(0,travel-b.developed)
	return base + b.along*(b.straight+r*math.sin(a)+tail*math.cos(a)) +
	       b.radial*(math.cos(a)-1-tail*math.sin(a)/r)
}

fold_rectangle :: proc(m: ^BRP0_Model, f: BRP0_Face, outer_only := false) -> (q: [4]Vec3_f64, ok: bool) {
	if Surface_Type(f.surface_type) != .Plane || f.loop_count == 0 { return }
	lp := m.loops[f.loop_start]
	if f.loop_count > 1 {
		if !outer_only { return }
		count := 0
		for loop in m.loops[f.loop_start:][:f.loop_count] {
			if loop.is_outer != 0 { lp = loop; count += 1 }
		}
		if count != 1 { return }
	}
	if lp.coedge_count != 4 { return }
	for i in u32(0) ..< 4 {
		ce := m.coedges[lp.coedge_start+i]
		e := m.edges[ce.edge_id]
		if Curve_Type(e.curve_type) != .Line { return }
		q[i] = ce.is_opposed_to_edge != 0 ? e.p1 : e.p0
	}
	u, v := q[1]-q[0], q[3]-q[0]
	if length64(q[2]-q[1]-v) > FOLD_TOL_MM || length64(u) <= FOLD_TOL_MM ||
	   length64(v) <= FOLD_TOL_MM || math.abs(dot64(u,v)) > FOLD_TOL_MM*min(length64(u),length64(v)) {
		return
	}
	return q, true
}

// Match both rim arcs at the tangent line. Their traversal may be reversed.
fold_match_rims :: proc(m: ^BRP0_Model, f: BRP0_Face, panel: Single_Bend) -> (Single_Bend, bool) {
	if f.loop_count != 1 { return {}, false }
	lp := m.loops[f.loop_start]
	if lp.coedge_count != 4 { return {}, false }
	b := panel
	seen: [2]bool
	for i in u32(0) ..< 4 {
		e := m.edges[m.coedges[lp.coedge_start+i].edge_id]
		if Curve_Type(e.curve_type) == .Line { continue }
		if Curve_Type(e.curve_type) != .Arc || e.radius <= FOLD_TOL_MM { return {}, false }
		angle := math.abs(e.end_angle-e.start_angle)
		if angle <= 0 || angle >= 2*math.PI { return {}, false }
		side := dot64(e.p0-b.start, b.across) > b.width*0.5 ? 1 : 0
		if seen[side] { return {}, false }
		seam := b.start + b.along*b.straight + b.across*(f64(side)*b.width)
		radial := seam-e.p0
		if length64(brep_eval_edge(m,e,0)-seam) > FOLD_TOL_MM &&
		   length64(brep_eval_edge(m,e,1)-seam) > FOLD_TOL_MM { return {}, false }
		mid := e.p0 + radial*math.cos(angle/2) + b.along*(e.radius*math.sin(angle/2))
		if length64(brep_eval_edge(m,e,0.5)-mid) > FOLD_TOL_MM ||
		   math.abs(dot64(radial,b.along)) > FOLD_TOL_MM ||
		   math.abs(dot64(radial,b.across)) > FOLD_TOL_MM { return {}, false }
		if (seen[0] || seen[1]) && (length64(radial-b.radial) > FOLD_TOL_MM ||
		   math.abs(angle-b.angle)*e.radius > FOLD_TOL_MM) { return {}, false }
		seen[side] = true
		b.radial, b.angle = radial, angle
	}
	return b, seen[0] && seen[1]
}

fold_match_skin :: proc(m: ^BRP0_Model, flat: BRP0_Face, faces: []BRP0_Face) -> (Single_Bend, bool) {
	q, ok := fold_rectangle(m, flat, true)
	if !ok { return {}, false }
	result: Single_Bend
	for f in faces {
		panel, rectangular := fold_rectangle(m, f)
		if !rectangular { continue }
		// Find the unchanged free edge and the opposite, shorter-travel tangent line.
		for i in 0 ..< 4 {
			start, finish := q[i], q[(i+1)%4]
			w, l := finish-start, q[(i+3)%4]-start
			for j in 0 ..< 4 {
				if length64(panel[j]-start) > FOLD_TOL_MM { continue }
				adj, opposite := panel[(j+1)%4], panel[(j+3)%4]
				if length64(opposite-finish) <= FOLD_TOL_MM { adj, opposite = opposite, adj }
				if length64(adj-finish) > FOLD_TOL_MM { continue }
				b := Single_Bend{start = start, width = length64(w), straight = length64(opposite-start)}
				b.developed = length64(l)-b.straight
				b.across, b.along = w/b.width, l/length64(l)
				if b.developed <= FOLD_TOL_MM || length64(start+b.along*b.straight-opposite) > FOLD_TOL_MM { continue }
				for cyl in faces {
					if Surface_Type(cyl.surface_type) != .Cylinder { continue }
					match, found := fold_match_rims(m, cyl, b)
					if !found { continue }
					if result.angle != 0 { return {}, false }
					result = match
				}
			}
		}
	}
	return result, result.angle != 0
}

// Require all four undirected boundary edges, independent of Fusion's loop order.
fold_outline_matches :: proc(outline: [4]Bend_Record, q: [4]Vec3_f64) -> bool {
	seen: [4]bool
	for side in outline {
		for i in 0 ..< 4 {
			a,b := q[i],q[(i+1)%4]
			if (length64(side.a-a) <= FOLD_TOL_MM && length64(side.b-b) <= FOLD_TOL_MM) ||
			   (length64(side.a-b) <= FOLD_TOL_MM && length64(side.b-a) <= FOLD_TOL_MM) {
				seen[i] = true
			}
		}
	}
	return seen[0] && seen[1] && seen[2] && seen[3]
}

fold_register :: proc(m: ^BRP0_Model, ci: u32, skins: ^[2]Single_Bend, faces: []BRP0_Face) -> bool {
	frame, center: Bend_Record
	outline: [4]Bend_Record
	extents: [2]Bend_Record
	frames, sides, bends, limits := 0,0,0,0
	radii: [2]bool
	for r in m.bends {
		if r.component_idx != ci { continue }
		switch r.kind {
		case .Top_Frame: frame = r; frames += 1
		case .Outline:
			if sides == 4 { return false }
			outline[sides] = r
			sides += 1
		case .Extent:
			if limits == 2 { return false }
			extents[limits] = r
			limits += 1
		case .Bend_Up, .Bend_Down: center = r; bends += 1
		case .Cylinder:
			for b,i in skins^ {
				axis := b.start+b.along*b.straight-b.radial
				if abs(length64(b.radial)-r.value) <= FOLD_TOL_MM &&
				   length64(cross64(axis-r.a,r.b)) <= FOLD_TOL_MM &&
				   length64(cross64(b.across,r.b))*b.width <= FOLD_TOL_MM { radii[i] = true }
			}
		}
	}
	if frames != 1 || sides != 4 || bends != 1 || limits != 2 || !radii[0] || !radii[1] { return false }
	// The native pattern may have its own placement. Only transfer distances
	// along the developed length, never reflect or rotate the actual artwork.
	s := skins[0]
	across, valid := normalize64(center.b-center.a)
	if !valid || abs(dot64(center.b-center.a,frame.b)) > FOLD_TOL_MM { return false }
	along := cross64(frame.b,across)
	total := s.straight+s.developed
	origin := center.a-frame.b*dot64(center.a-frame.a,frame.b)
	start := origin
	for side in outline {
		for p in ([2]Vec3_f64{side.a,side.b}) {
			if dot64(p-start,along) < 0 { start = origin+along*dot64(p-origin,along) }
		}
	}
	w,l := across*s.width,along*total
	if !fold_outline_matches(outline,{start,start+w,start+w+l,start+l}) { return false }

	// Wires can lie on another thickness plane. The folded rims determine
	// the physical turn and the stationary panel identifies the starting end.
	stations: [3]f64
	for wire,i in ([3]Bend_Record{extents[0],extents[1],center}) {
		a,b := wire.a-start,wire.b-start
		x0,x1 := dot64(a,across),dot64(b,across)
		stations[i] = dot64(a,along)
		if abs(min(x0,x1)) > FOLD_TOL_MM || abs(max(x0,x1)-s.width) > FOLD_TOL_MM ||
		   abs(dot64(b,along)-stations[i]) > FOLD_TOL_MM ||
		   abs(dot64(b-a,frame.b)) > FOLD_TOL_MM { return false }
	}
	lo,hi := min(stations[0],stations[1]),max(stations[0],stations[1])
	if hi-lo <= FOLD_TOL_MM || abs(stations[2]-(lo+hi)/2) > FOLD_TOL_MM { return false }
	if abs(lo-s.straight) > FOLD_TOL_MM { lo,hi = total-hi,total-lo }
	if abs(lo-s.straight) > FOLD_TOL_MM { return false }
	tail := total-hi
	if tail < -FOLD_TOL_MM { return false }
	for &b in skins^ {
		if abs(abs(center.value)-b.angle)*length64(b.radial) > FOLD_TOL_MM { return false }
		b.developed = hi-lo
		b.registered = true
		if tail <= FOLD_TOL_MM { continue }
		b.flange = tail
		p := fold_profile(b,b.start,b.developed)
		q := fold_profile(b,b.start,b.developed+tail)
		width := b.across*b.width
		found := false
		for face in faces {
			corners, ok := fold_rectangle(m,face)
			if !ok { continue }
			if fold_outline_matches({{a=p,b=p+width},{a=p+width,b=q+width},{a=q+width,b=q},{a=q,b=p}},corners) {
				if found { return false }
				found = true
			}
		}
		if !found { return false }
	}
	return true
}

fold_single_bend :: proc(m: ^BRP0_Model, body_id: u32, ca: Component_Analysis, flipped: bool) -> (Single_Bend, bool) {
	if int(body_id) >= len(m.bodies) || !ca.lay_flattable || ca.thickness_mm <= 0 { return {}, false }
	body := m.bodies[body_id]
	if body.flags & BRP0_BODY_FLAG_SHEET_METAL == 0 || body.face_count < 8 ||
	   int(body.component_idx) >= len(m.components) { return {}, false }
	flat_id := m.components[body.component_idx].flat_body_id
	if int(flat_id) >= len(m.bodies) || m.bodies[flat_id].face_count < 6 { return {}, false }
	faces := m.faces[body.face_start:][:body.face_count]
	skins: [2]Single_Bend
	for id, i in ([2]u32{ca.default_front_face, ca.default_back_face}) {
		if int(id) >= len(m.faces) || m.faces[id].body_id != flat_id { return {}, false }
		b, ok := fold_match_skin(m, m.faces[id], faces)
		if !ok { return {}, false }
		skins[i] = b
	}
	if len(m.bends) > 0 {
		candidate := skins
		if fold_register(m,body.component_idx,&candidate,faces) { skins = candidate }
	}
	a, b := skins[0], skins[1]
	if !a.registered && body.face_count != 10 { return {},false }
	ra, rb := length64(a.radial), length64(b.radial)
	// Both mid-width sections must turn about the same center. Opposite flat
	// faces can traverse their common width in opposite directions.
	ca_mid := a.start + a.across*(a.width/2) + a.along*a.straight - a.radial
	cb_mid := b.start + b.across*(b.width/2) + b.along*b.straight - b.radial
	if length64(ca_mid-cb_mid) > FOLD_TOL_MM || length64(a.radial*(rb/ra)-b.radial) > FOLD_TOL_MM ||
	   math.abs(a.width-b.width) > FOLD_TOL_MM || math.abs(a.straight-b.straight) > FOLD_TOL_MM ||
	   length64(a.along-b.along)*a.straight > FOLD_TOL_MM ||
	   math.abs(math.abs(ra-rb)-ca.thickness_mm) > FOLD_TOL_MM ||
	   math.abs(a.angle-b.angle)*max(ra,rb) > FOLD_TOL_MM ||
	   math.abs(a.developed-b.developed) > FOLD_TOL_MM ||
	   a.developed < min(ra,rb)*a.angle-FOLD_TOL_MM || a.developed > max(ra,rb)*a.angle+FOLD_TOL_MM {
		return {}, false
	}
	return flipped ? b : a, true
}

// Temporary, component-local line list. Only the final GPU vertices survive ingest.
Marking_Vertex :: struct {
	p: Vec3_f64,
	color: u32,
}

marking_steps :: proc(radius, angle: f64) -> int {
	step := 2*math.acos(clamp_f64(1-0.005/max(radius,0.01),-1,1))
	return clamp(int(math.ceil(math.abs(angle)/max(step,1e-6))),1,65536)
}

marking_points :: proc(seg: Proj_Segment, pts: ^[dynamic]Vec2_f64) -> []Vec2_f64 {
	clear(pts)
	switch seg.kind {
	case .Line: append(pts, seg.p0, seg.p1)
	case .Polyline: return seg.points
	case .Cubic_Bezier:
		append(pts, seg.p0)
		cubic_bezier_flatten(seg.p0,seg.c1,seg.c2,seg.p1,0.005,pts)
	case .Circle, .Arc:
		sweep := 2.0*math.PI
		if seg.kind == .Arc {
			sweep = normalize_angle_2pi(seg.end_angle-seg.start_angle)
			if !seg.is_ccw { sweep -= 2*math.PI }
		}
		n := max(4,marking_steps(seg.radius,sweep))
		for i in 0 ..= n {
			a := seg.start_angle + sweep*f64(i)/f64(n)
			append(pts, seg.center + Vec2_f64{math.cos(a),math.sin(a)}*seg.radius)
		}
		if seg.kind == .Arc { pts^[0], pts^[n] = seg.p0, seg.p1 }
		else { pts^[n] = pts^[0] }
	}
	return pts^[:]
}

marking_span :: proc(out: ^[dynamic]Marking_Vertex, basis: Planar_Basis, bend: Single_Bend, a,b: Vec2_f64, color: u32) {
	p := basis.origin + basis.u*a.x + basis.v*a.y
	q := basis.origin + basis.u*b.x + basis.v*b.y
	if bend.angle == 0 {
		append(out, Marking_Vertex{p,color}, Marking_Vertex{q,color})
		return
	}
	y0 := dot64(p-bend.start,bend.along)-bend.straight
	y1 := dot64(q-bend.start,bend.along)-bend.straight
	// Split at both tangent lines before bounding cylindrical chord error.
	ts := [4]f64{0,1,1,1}
	if y1 != y0 {
		t0,t1 := -y0/(y1-y0),(bend.developed-y0)/(y1-y0)
		ts[1],ts[2] = clamp_f64(min(t0,t1),0,1),clamp_f64(max(t0,t1),0,1)
	}
	prev, ok := fold_point(bend,basis,a)
	if !ok { return }
	for i in 1 ..= 3 {
		lo, hi := ts[i-1], ts[i]
		if hi <= lo { continue }
		span := (y1-y0)*(hi-lo)*bend.angle/bend.developed
		mid := y0+(y1-y0)*((lo+hi)/2)
		n := mid > 0 && mid < bend.developed ? marking_steps(length64(bend.radial),span) : 1
		for j in 1 ..= n {
			t := lo+(hi-lo)*f64(j)/f64(n)
			next, valid := fold_point(bend,basis,a+(b-a)*t)
			if !valid { return }
			append(out, Marking_Vertex{prev,color}, Marking_Vertex{next,color})
			prev = next
		}
	}
}

Marking_Geometry :: struct {
	surface: Score_Surface,
	lines, fill: [dynamic]Marking_Vertex,
	valid: bool,
}

Fold_Patch :: struct {
	basis: Planar_Basis, // extrapolated panel frame in the original flat coordinates
	bend: Single_Bend,
	boundary: []Stroke_Edge,
}

patch_point :: proc(patch: Fold_Patch, p: Vec2_f64) -> (Vec3_f64,bool) {
	if patch.bend.angle != 0 { return fold_point(patch.bend,patch.basis,p) }
	return patch.basis.origin + patch.basis.u*p.x + patch.basis.v*p.y,true
}

// Sweep parallel to the cylinder axis. Within each slab, material, patch
// and engraving edges are linear and their order is fixed. Even-odd parity
// keeps holes and nested islands without connecting separate contours.
marking_fill :: proc(out: ^[dynamic]Marking_Vertex, patch: Fold_Patch, cuts, artwork: []Stroke_Edge) {
	if len(artwork) == 0 { return }
	Edge :: struct { a,b: Vec2_f64, mask: u8 }
	Hit :: struct { lo,hi: f64, mask: u8 }
	y := Vec2_f64{0,1}
	b := patch.bend
	if b.angle != 0 { y = {dot64(patch.basis.u,b.along),dot64(patch.basis.v,b.along)} }
	x := Vec2_f64{y.y,-y.x}
	edges := make([dynamic]Edge,context.temp_allocator)
	rows := make([dynamic]f64,context.temp_allocator)
	for group,i in ([3][]Stroke_Edge{cuts,artwork,patch.boundary}) {
		for edge in group {
			p := Vec2_f64{draw_dot(edge.a,x),draw_dot(edge.a,y)}
			q := Vec2_f64{draw_dot(edge.b,x),draw_dot(edge.b,y)}
			if p.y > q.y { p,q = q,p }
			if q.y-p.y < 1e-10 { continue }
			append(&edges,Edge{p,q,u8(1)<<uint(i)})
			append(&rows,p.y,q.y)
		}
	}
	if b.angle != 0 {
		seam := dot64(b.start-patch.basis.origin,b.along)+b.straight
		n := marking_steps(length64(b.radial),b.angle)
		for i in 0 ..= n { append(&rows,seam+b.developed*f64(i)/f64(n)) }
	}
	slice.sort(rows[:])
	slice.sort_by(edges[:],proc(a,b: Edge) -> bool { return a.a.y < b.a.y })
	active := make([dynamic]Edge,context.temp_allocator)
	hits := make([dynamic]Hit,context.temp_allocator)
	want := len(patch.boundary) == 0 ? u8(3) : u8(7)
	color := ENGRAVE_3D
	next := 0
	for i in 1 ..< len(rows) {
		lo,hi := rows[i-1],rows[i]
		if hi-lo < 1e-10 { continue }
		for next < len(edges) && edges[next].a.y <= lo {
			append(&active,edges[next])
			next += 1
		}
		clear(&hits)
		for j := len(active)-1; j >= 0; j -= 1 {
			e := active[j]
			if e.b.y <= lo { unordered_remove(&active,j); continue }
			slope := (e.b.x-e.a.x)/(e.b.y-e.a.y)
			append(&hits,Hit{e.a.x+(lo-e.a.y)*slope,e.a.x+(hi-e.a.y)*slope,e.mask})
		}
		// Clip at the first crossing, then sort again for the rest of the slab.
		for hi-lo > 1e-10 {
			slice.sort_by(hits[:],proc(a,b: Hit) -> bool { return a.lo < b.lo })
			// Edges meeting at the last split can differ by a rounding bit.
			// Order coincident starts by their outgoing slopes.
			for start := 0; start < len(hits); {
				stop := start+1
				for stop < len(hits) && hits[stop].lo-hits[start].lo <= 1e-9 { stop += 1 }
				if stop > start+1 {
					slice.sort_by(hits[start:stop],proc(a,b: Hit) -> bool { return a.hi < b.hi })
				}
				start = stop
			}
			t := f64(1)
			for j in 1 ..< len(hits) {
				d0,d1 := hits[j].lo-hits[j-1].lo,hits[j].hi-hits[j-1].hi
				if d0 > 1e-9 && d1 < 0 { t = min(t,d0/(d0-d1)) }
			}
			end := lo+(hi-lo)*t
			mask: u8
			for j in 1 ..< len(hits) {
				left,right := hits[j-1],hits[j]
				mask ~= left.mask
				if mask != want { continue }
				a,ok0 := patch_point(patch,x*left.lo+y*lo)
				c,ok1 := patch_point(patch,x*right.lo+y*lo)
				d,ok2 := patch_point(patch,x*(right.lo+(right.hi-right.lo)*t)+y*end)
				e,ok3 := patch_point(patch,x*(left.lo+(left.hi-left.lo)*t)+y*end)
				if !(ok0 && ok1 && ok2 && ok3) { continue }
				if length64(a-c) > 1e-9 { append(out,Marking_Vertex{a,color},Marking_Vertex{c,color},Marking_Vertex{d,color}) }
				if length64(d-e) > 1e-9 { append(out,Marking_Vertex{a,color},Marking_Vertex{d,color},Marking_Vertex{e,color}) }
			}
			if t == 1 || end <= lo { break }
			for &hit in hits { hit.lo += (hit.hi-hit.lo)*t }
			lo = end
		}
	}
}

marking_intervals :: proc(hits: ^[dynamic]f64, edges: []Stroke_Edge, a,d: Vec2_f64) {
	clear(hits)
	c := d.x * a.y - d.y * a.x
	for edge in edges {
		u := d.x * edge.a.y - d.y * edge.a.x - c
		v := d.x * edge.b.y - d.y * edge.b.x - c
		if (u > 0) == (v > 0) { continue }
		append(hits, draw_cross(edge.a - a, edge.b - edge.a) / (v - u))
	}
	slice.sort(hits^[:])
}

marking_path :: proc(out: ^[dynamic]Marking_Vertex, path: []Vec2_f64, cuts: []Stroke_Edge, patches: []Fold_Patch,
                     color: u32, hits,limits: ^[dynamic]f64) {
	for i in 1 ..< len(path) {
		a, d := path[i-1], path[i]-path[i-1]
		if draw_dot(d,d) < 1e-18 { continue }
		// Intersect the infinite line with the material outline. Pair
		// crossings by parity, then restrict each interval to this stroke.
		marking_intervals(hits,cuts[:],a,d)
		for patch in patches {
			if len(patch.boundary) == 0 { clear(limits); append(limits,0,1) }
			else { marking_intervals(limits,patch.boundary,a,d) }
			for j := 1; j < len(hits^); j += 2 {
				for k := 1; k < len(limits^); k += 2 {
					lo,hi := max(0,hits^[j-1],limits^[k-1]),min(1,hits^[j],limits^[k])
					if hi-lo > 1e-10 { marking_span(out,patch.basis,patch.bend,a+d*lo,a+d*hi,color) }
				}
			}
		}
	}
}

projected_markings :: proc(proj: Proj_Face_2D, patches: []Fold_Patch, flipped := false) -> Marking_Geometry {
	pts := make([dynamic]Vec2_f64, context.temp_allocator)
	cuts := make([dynamic]Stroke_Edge, context.temp_allocator)
	art := make([dynamic]Stroke_Edge, context.temp_allocator)
	hits := make([dynamic]f64, context.temp_allocator)
	limits := make([dynamic]f64, context.temp_allocator)
	out := Marking_Geometry{lines=make([dynamic]Marking_Vertex,context.temp_allocator),
	                        fill=make([dynamic]Marking_Vertex,context.temp_allocator),valid=true}
	for lp in proj.loops {
		if lp.layer != .Cut && (flipped || lp.layer != .Engrave) || lp.is_open { continue }
		dst := lp.layer == .Cut ? &cuts : &art
		for seg in lp.segments {
			path := marking_points(seg,&pts)
			for i in 1 ..< len(path) { append(dst, Stroke_Edge{path[i-1],path[i]}) }
		}
	}
	if len(patches) > 1 {
		// A coplanar but displaced stationary face can match every native
		// bend distance. Require the unfolded panels to span the actual blank.
		blank,unfolded: BBox2_f64
		has_blank,has_panels := false,false
		for edge in cuts {
			bbox2_expand_point(&blank,edge.a,&has_blank)
			bbox2_expand_point(&blank,edge.b,&has_blank)
		}
		for patch in patches {
			for edge in patch.boundary {
				bbox2_expand_point(&unfolded,edge.a,&has_panels)
				bbox2_expand_point(&unfolded,edge.b,&has_panels)
			}
		}
		if !has_blank || !has_panels || draw_len(blank.min-unfolded.min) > COPLANAR_TOL_MM ||
		   draw_len(blank.max-unfolded.max) > COPLANAR_TOL_MM { return {} }
	}
	out.surface = {basis=proj.basis,patches=patches,cuts=cuts[:],projection=proj}
	// Native scores follow the upward skin. Recessed engraving stays on
	// its modeled face, even when the flat is flipped.
	out.surface.engraving = art[:]
	for patch in patches { marking_fill(&out.fill,patch,cuts[:],art[:]) }
	for lp in proj.loops {
		if lp.layer != .Score && (lp.layer != .Engrave || !lp.is_open) { continue }
		color := lp.layer == .Score ? SCORE_3D : ENGRAVE_3D
		for seg in lp.segments {
			path := marking_points(seg,&pts)
			marking_path(&out.lines,path,cuts[:],patches,color,&hits,&limits)
		}
	}
	return out
}

// Native flat pattern data is in an independent frame. Pair each centerline
// with the nearest parallel full-width extent on each side.
Fold_Band :: struct {
	center, axis: Vec2_f64,
	width, developed, angle: f64,
}

fold_bands :: proc(m: ^BRP0_Model, ci: u32) -> []Fold_Band {
	frame: Planar_Basis
	count,limits := 0,0
	for r in m.bends {
		if r.component_idx != ci { continue }
		#partial switch r.kind {
		case .Top_Frame:
			if frame.n != {} { return nil }
			frame = {r.a,r.u,cross64(r.b,r.u),r.b}
		case .Bend_Up,.Bend_Down: count += 1
		case .Extent: limits += 1
		}
	}
	if frame.n == {} || count < 2 || limits != 2*count { return nil }
	bands := make([dynamic]Fold_Band,0,count,context.temp_allocator)
	used := make([]bool,len(m.bends),context.temp_allocator)
	for r in m.bends {
		if r.component_idx != ci || (r.kind != .Bend_Up && r.kind != .Bend_Down) { continue }
		a,b := planar_project_point_ortho(frame,r.a),planar_project_point_ortho(frame,r.b)
		width := draw_len(b-a)
		if width <= FOLD_TOL_MM || abs(dot64(r.b-r.a,frame.n)) > FOLD_TOL_MM { return nil }
		axis := (b-a)/width
		ds := [2]f64{1e30,1e30}
		ids := [2]int{-1,-1}
		for e,i in m.bends {
			if e.component_idx != ci || e.kind != .Extent { continue }
			p,q := planar_project_point_ortho(frame,e.a)-a,planar_project_point_ortho(frame,e.b)-a
			x0,x1 := draw_dot(p,axis),draw_dot(q,axis)
			if abs(min(x0,x1)) > FOLD_TOL_MM || abs(max(x0,x1)-width) > FOLD_TOL_MM ||
			   abs(draw_cross(axis,p-q)) > FOLD_TOL_MM || abs(dot64(e.b-e.a,frame.n)) > FOLD_TOL_MM { continue }
			d := draw_cross(axis,p)
			k := d > 0 ? 1 : 0
			if abs(d) < ds[k] { ds[k],ids[k] = abs(d),i }
		}
		if ids[0] < 0 || ids[1] < 0 || used[ids[0]] || used[ids[1]] ||
		   abs(ds[0]-ds[1]) > FOLD_TOL_MM || min(ds[0],ds[1]) <= FOLD_TOL_MM { return nil }
		used[ids[0]],used[ids[1]] = true,true
		append(&bands,Fold_Band{(a+b)/2,axis,width,ds[0]+ds[1],abs(r.value)})
	}
	return bands[:]
}

Fold_Link :: struct {
	panel, cylinder, next: u32,
	bend: Single_Bend,
	other_radius: f64,
}

// Each directed link begins on a shared straight edge of a planar face
// and a cylinder. Require matching rim arcs and a concentric opposite skin.
fold_links :: proc(m: ^BRP0_Model, body: BRP0_Body, thickness: f64) -> []Fold_Link {
	panels := make(map[u32]u32,context.temp_allocator)
	end := body.face_start+body.face_count
	for i in body.face_start ..< end {
		f := m.faces[i]
		if Surface_Type(f.surface_type) != .Plane { continue }
		for lp in m.loops[f.loop_start:][:f.loop_count] {
			for co in m.coedges[lp.coedge_start:][:lp.coedge_count] { panels[co.edge_id] = i }
		}
	}
	links := make([dynamic]Fold_Link,context.temp_allocator)
	for i in body.face_start ..< end {
		f := m.faces[i]
		if Surface_Type(f.surface_type) != .Cylinder || f.loop_count != 1 { continue }
		lp := m.loops[f.loop_start]
		if lp.coedge_count != 4 { continue }
		seams: [2]u32
		n := 0
		for co in m.coedges[lp.coedge_start:][:4] {
			if Curve_Type(m.edges[co.edge_id].curve_type) == .Line {
				if n < 2 { seams[n] = co.edge_id }
				n += 1
			}
		}
		if n != 2 { continue }
		for eid,j in seams {
			panel,found := panels[eid]
			if !found { continue }
			edge := m.edges[eid]
			across,ok := normalize64(edge.p1-edge.p0)
			if !ok { continue }
			along,valid := normalize64(cross64(m.faces[panel].normal,across))
			if !valid { continue }
			base := Single_Bend{start=edge.p0,width=length64(edge.p1-edge.p0),across=across,along=along}
			b,matched := fold_match_rims(m,f,base)
			if !matched {
				base.along = -along
				b,matched = fold_match_rims(m,f,base)
			}
			if !matched { continue }
			radius := length64(b.radial)
			sign := dot64(m.faces[panel].normal,b.radial) > 0 ? f64(1) : -1
			other := radius-sign*thickness
			if other <= 0 { continue }
			rims: [2]bool
			for r in m.bends {
				if r.component_idx != body.component_idx || r.kind != .Cylinder ||
				   length64(cross64(b.start-b.radial-r.a,r.b)) > FOLD_TOL_MM ||
				   length64(cross64(across,r.b))*b.width > FOLD_TOL_MM { continue }
				if abs(radius-r.value) <= FOLD_TOL_MM { rims[0] = true }
				if abs(other-r.value) <= FOLD_TOL_MM { rims[1] = true }
			}
			if !rims[0] || !rims[1] { continue }
			next,attached := panels[seams[1-j]]
			exit_normal := (b.radial*(math.cos(b.angle)/radius)+b.along*math.sin(b.angle))*sign
			if !attached || dot64(exit_normal,m.faces[next].normal) < 0.999999 { next = max(u32) }
			append(&links,Fold_Link{panel,i,next,b,other})
		}
	}
	return links[:]
}

fold_exit :: proc(frame: Planar_Basis, b: Single_Bend) -> Planar_Basis {
	tangent := b.along*math.cos(b.angle)-b.radial*(math.sin(b.angle)/length64(b.radial))
	u := b.across*dot64(frame.u,b.across)+tangent*dot64(frame.u,b.along)
	v := b.across*dot64(frame.v,b.across)+tangent*dot64(frame.v,b.along)
	seam := planar_project_point_ortho(frame,b.start+b.along*b.developed)
	return {fold_profile(b,b.start,b.developed)-u*seam.x-v*seam.y,u,v,cross64(u,v)}
}

Fold_Panel :: struct { id: u32, basis: Planar_Basis }

// Try a rigid registration of the first tangent to one native band. Every
// later seam must land on a distinct wire in that same flat coordinate frame.
fold_walk :: proc(links: []Fold_Link, bands: []Fold_Band, seed: Fold_Band, sx,sy: f64,
                  panels: ^[dynamic]Fold_Panel, strips: ^[dynamic]Fold_Patch,
                  used: []bool, seen: ^map[u32]bool) -> bool {
	resize(panels,1)
	clear(strips)
	clear(seen)
	for &v in used { v = false }
	origin,tx,ty: Vec2_f64
	for k := 0; k < len(panels^); k += 1 {
		panel := panels^[k]
		for link in links {
			if link.panel != panel.id || seen^[link.cylinder] { continue }
			b := link.bend
			frame := panel.basis
			p := planar_project_point_ortho(frame,b.start)
			x := Vec2_f64{dot64(frame.u,b.across),dot64(frame.v,b.across)}
			y := Vec2_f64{dot64(frame.u,b.along),dot64(frame.v,b.along)}
			if len(strips^) == 0 {
				tx,ty = seed.axis*sx,draw_perp(seed.axis)*sy
				origin = seed.center-tx*(draw_dot(p,x)+b.width/2)-ty*(draw_dot(p,y)+seed.developed/2)
				tx,ty = tx*x.x+ty*y.x,tx*x.y+ty*y.y
			}
			match := -1
			r := length64(b.radial)
			for band,i in bands {
				if used[i] || abs(band.width-b.width) > FOLD_TOL_MM || abs(b.angle-band.angle)*r > FOLD_TOL_MM ||
				   band.developed < min(r,link.other_radius)*b.angle-FOLD_TOL_MM ||
				   band.developed > max(r,link.other_radius)*b.angle+FOLD_TOL_MM { continue }
				center := p+x*(b.width/2)+y*(band.developed/2)
				if draw_len(origin+tx*center.x+ty*center.y-band.center) > FOLD_TOL_MM ||
				   abs(draw_cross(tx*x.x+ty*x.y,band.axis))*b.width > FOLD_TOL_MM { continue }
				if match >= 0 { return false }
				match = i
			}
			if match < 0 { return false }
			used[match],seen^[link.cylinder] = true,true
			b.developed = bands[match].developed
			append(strips,Fold_Patch{basis=frame,bend=b})
			if link.next != max(u32) {
				for old in panels^ { if old.id == link.next { return false } }
				append(panels,Fold_Panel{link.next,fold_exit(frame,b)})
			}
		}
	}
	return len(strips^) == len(bands)
}

fold_network :: proc(m: ^BRP0_Model, body: BRP0_Body, basis: Planar_Basis, thickness: f64, bands: []Fold_Band) -> []Fold_Patch {
	links := fold_links(m,body,thickness)
	if len(links) < len(bands) { return nil }
	tmp := context.temp_allocator
	panels := make([dynamic]Fold_Panel,1,len(bands)+1,tmp)
	strips := make([dynamic]Fold_Patch,0,len(bands),tmp)
	seen := make(map[u32]bool,tmp)
	used := make([]bool,len(bands),tmp)
	result := make([dynamic]Fold_Patch,tmp)
	for link,i in links {
		f := m.faces[link.panel]
		if dot64(f.normal,basis.n) < 0.999999 || abs(dot64(f.origin-basis.origin,basis.n)) > FOLD_TOL_MM { continue }
		duplicate := false
		for prev in links[:i] { if prev.panel == link.panel { duplicate = true; break } }
		if duplicate { continue }
		panels[0] = {link.panel,basis}
		for seed in bands {
			if abs(seed.width-link.bend.width) > FOLD_TOL_MM { continue }
			for sign in ([4]Vec2_f64{{1,1},{1,-1},{-1,1},{-1,-1}}) {
				if !fold_walk(links,bands,seed,sign.x,sign.y,&panels,&strips,used,&seen) { continue }
				if len(result) > 0 {
					for patch,j in strips {
						if length64(result[j].bend.start-patch.bend.start) > FOLD_TOL_MM ||
						   abs(result[j].bend.developed-patch.bend.developed) > FOLD_TOL_MM { return nil }
					}
					continue
				}
				for patch in strips {
					b := patch.bend
					a := planar_project_point_ortho(patch.basis,b.start)
					w := planar_project_point_ortho(patch.basis,b.start+b.across*b.width)-a
					l := planar_project_point_ortho(patch.basis,b.start+b.along*b.developed)-a
					edges := make([]Stroke_Edge,4,tmp)
					edges[0],edges[1],edges[2],edges[3] = {a,a+w},{a+w,a+w+l},{a+w+l,a+l},{a+l,a}
					append(&result,Fold_Patch{patch.basis,b,edges})
				}
				for panel in panels {
					proj := Proj_Face_2D{loops=make([dynamic]Proj_Loop,tmp)}
					init := false
					if project_face_loops_into_basis(m,panel.id,panel.basis,.Cut,0,&proj,&init,tmp) != .None { return nil }
					edges := make([dynamic]Stroke_Edge,tmp)
					pts := make([dynamic]Vec2_f64,tmp)
					for lp in proj.loops {
						for seg in lp.segments {
							path := marking_points(seg,&pts)
							for j in 1 ..< len(path) { append(&edges,Stroke_Edge{path[j-1],path[j]}) }
						}
					}
					if len(edges) < 3 { return nil }
					append(&result,Fold_Patch{basis=panel.basis,boundary=edges[:]})
				}
			}
		}
	}
	return result[:]
}

component_markings :: proc(snap: ^Render_Snapshot, ci: int, owner: u32, flipped := false) -> Marking_Geometry {
	m := &snap.model
	ca := snap.comp_analysis[ci]
	if !ca.lay_flattable || int(owner) >= len(m.bodies) { return {} }
	proj, err := project_component_flat(m,ci,ca,flipped,context.temp_allocator)
	if err != .None { return {} }
	fallback := Marking_Geometry{surface={basis=proj.basis,projection=proj}}
	bend: Single_Bend
	if m.components[ci].flags & BRP0_COMP_FLAG_SHEET_METAL != 0 {
		count := 0
		for r in m.bends {
			if int(r.component_idx) == ci && (r.kind == .Bend_Up || r.kind == .Bend_Down) { count += 1 }
		}
		if count > 1 {
			bands := fold_bands(m,u32(ci))
			if len(bands) != count { return fallback }
			patches := fold_network(m,m.bodies[owner],proj.basis,ca.thickness_mm,bands)
			if len(patches) == 0 { return fallback }
			marks := projected_markings(proj,patches,flipped)
			if !marks.valid { return fallback }
			if !flipped { snap.comp_analysis[ci].bend_registered = true }
			return marks
		}
		ok: bool
		bend, ok = fold_single_bend(m,owner,ca,flipped)
		if !ok { return fallback }
		if !flipped { snap.comp_analysis[ci].bend_registered = bend.registered }
	}
	patches := make([]Fold_Patch,1,context.temp_allocator)
	patches[0] = {basis=proj.basis,bend=bend}
	return projected_markings(proj,patches,flipped)
}

// Cached Fusion occurrences have matching face order. Validate the transform
// against the other planes, including reflected occurrences, before using it.
Marking_Frame :: struct { src, dst: Planar_Basis }

marking_transform :: proc(frame: Marking_Frame, p: Vec3_f64) -> Vec3_f64 {
	d := p-frame.src.origin
	return frame.dst.origin + frame.dst.u*dot64(d,frame.src.u) +
	       frame.dst.v*dot64(d,frame.src.v) + frame.dst.n*dot64(d,frame.src.n)
}

marking_frame :: proc(m: ^BRP0_Model, owner, id: u32) -> (Marking_Frame,bool) {
	if owner == id { return {},true }
	a, b := m.bodies[owner], m.bodies[id]
	if a.face_count != b.face_count { return {},false }
	src := m.faces[a.face_start:][:a.face_count]
	dst := m.faces[b.face_start:][:b.face_count]
	for f,i in src {
		if Surface_Type(f.surface_type) != .Plane { continue }
		from, ok := planar_basis_from_face(f)
		to, valid := planar_basis_from_face(dst[i])
		if !ok || !valid { return {},false }
		match: Marking_Frame
		count := 0
		for sign in ([2]f64{1,-1}) {
			frame := Marking_Frame{from,to}
			frame.dst.v *= sign
			fits := true
			for face,j in src {
				if face.surface_type != dst[j].surface_type { fits = false; break }
				if Surface_Type(face.surface_type) != .Plane { continue }
				if length64(marking_transform(frame,face.origin)-dst[j].origin) > FOLD_TOL_MM ||
				   length64(marking_transform(frame,face.origin+face.normal)-dst[j].origin-dst[j].normal) > FOLD_TOL_MM {
					fits = false
					break
				}
			}
			if fits { match = frame; count += 1 }
		}
		return match,count == 1
	}
	return {},false
}
