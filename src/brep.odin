package main

import "core:fmt"
import "core:math"
import "core:mem"
import "core:mem/virtual"
import "core:slice"
import "core:strings"

BRP0_MAGIC :: u32(0x30505242) // "BRP0" little-endian
BRP0_VERSION :: u32(2)
BRP0_HAS_BENDS :: u32(1)
BND1_MAGIC :: u32(0x31444e42)

// Optional BND1 trailer following the aligned v2 string table. Coordinates
// are in the first occurrence's frame. Wire endpoints retain Fusion's order.
Bend_Kind :: enum u32 { Top_Frame, Outline, Bend_Up, Bend_Down, Extent, Cylinder }
Bend_Record :: struct #align(8) {
	a, b, u: Vec3_f64, // origin/normal/U, wire endpoints, or cylinder origin/axis
	value: f64,        // angle (radians) or cylinder radius (mm)
	component_idx: u32,
	kind: Bend_Kind,
}
#assert(size_of(Bend_Record) == 88)
COPLANAR_TOL_MM :: f64(2e-2)
NURBS_CHORD_TOL_MM :: f64(0.02)
NURBS_MAX_SUBDIV_DEPTH :: 10
ENGRAVE_DEPTH_MM :: f64(0.1)
ENGRAVE_DEPTH_TOL_MM :: f64(0.02)

BRP0_COMP_FLAG_LEAF        :: u32(1 << 0)
BRP0_COMP_FLAG_SHEET_METAL :: u32(1 << 1)

BRP0_NODE_FLAG_ROOT :: u32(1 << 0)
BRP0_NODE_FLAG_LEAF :: u32(1 << 1)

BRP0_BODY_FLAG_SOLID       :: u32(1 << 0)
BRP0_BODY_FLAG_SHEET_METAL :: u32(1 << 1)
BRP0_BODY_FLAG_SURFACE     :: u32(1 << 2)
BRP0_BODY_FLAG_FLAT_ONLY   :: u32(1 << 3)

Surface_Type :: enum u32 {
	Plane    = 0,
	Cylinder = 1,
	Cone     = 2,
	Sphere   = 3,
	Torus    = 4,
	Nurbs    = 5,
	Other    = 6,
}

Curve_Type :: enum u32 {
	Line    = 0,
	Arc     = 1,
	Circle  = 2,
	Ellipse = 3,
	Nurbs   = 4,
}

// --- Zero-Copy Binary BRP0 v2 Layout (8-byte aligned, f64 grouped first) ---

BRP0_Header :: struct #align(8) {
	magic:             u32,
	version:           u32,
	total_bytes:       u64,
	components_offset: u64,
	nodes_offset:      u64,
	bodies_offset:     u64,
	faces_offset:      u64,
	loops_offset:      u64,
	coedges_offset:    u64,
	edges_offset:      u64,
	nurbs_ctrl_offset: u64,
	nurbs_knot_offset: u64,
	mesh_verts_offset: u64,
	mesh_idxs_offset:  u64,
	strings_offset:    u64,
	flags:             u32,
	component_count:   u32,
	node_count:        u32,
	body_count:        u32,
	face_count:        u32,
	loop_count:        u32,
	coedge_count:      u32,
	edge_count:        u32,
	nurbs_ctrl_count:  u32,
	nurbs_knot_count:  u32,
	mesh_vert_count:   u32,
	mesh_index_count:  u32,
	strings_bytes:     u32,
	_pad0:             u32,
}

BRP0_Component :: struct #align(8) {
	token_offset:     u32,
	token_len:        u32,
	name_offset:      u32,
	name_len:         u32,
	flat_body_id:     u32,
	score_body_start: u32,
	score_body_count: u32,
	visible_qty:      u32,
	flags:            u32,
	_pad0:            u32,
}

BRP0_Node :: struct #align(8) {
	parent_node:     u32,
	component_idx:   u32,
	display_body_id: u32,
	name_offset:     u32,
	name_len:        u32,
	depth:           u32,
	flags:           u32,
	_pad0:           u32,
}

BRP0_Body :: struct #align(8) {
	bbox_min:      [3]f64,
	bbox_max:      [3]f64,
	face_start:    u32,
	face_count:    u32,
	name_offset:   u32,
	name_len:      u32,
	body_id:       u32,
	component_idx: u32,
	node_idx:      u32,
	flags:         u32,
}

BRP0_Face :: struct #align(8) {
	origin:           [3]f64,
	normal:           [3]f64,
	u_axis:           [3]f64,
	v_axis:           [3]f64,
	area:             f64,
	body_id:          u32,
	loop_start:       u32,
	loop_count:       u32,
	surface_type:     u32,
	mesh_index_start: u32,
	mesh_index_count: u32,
	flags:            u32,
	_pad0:            u32,
}

BRP0_Loop :: struct #align(8) {
	face_id:      u32,
	coedge_start: u32,
	coedge_count: u32,
	is_outer:     u32,
}

BRP0_CoEdge :: struct #align(8) {
	edge_id:            u32,
	loop_id:            u32,
	is_opposed_to_edge: u32,
	_pad0:              u32,
}

BRP0_Edge :: struct #align(8) {
	p0:               [3]f64,
	p1:               [3]f64,
	p2:               [3]f64,
	radius:           f64,
	minor_radius:     f64,
	start_angle:      f64,
	end_angle:        f64,
	curve_type:       u32,
	nurbs_degree:     u32,
	nurbs_ctrl_start: u32,
	nurbs_ctrl_count: u32,
	nurbs_knot_start: u32,
	nurbs_knot_count: u32,
	flags:            u32,
	_pad0:            u32,
}

BRP0_Nurbs_Ctrl :: struct #align(8) {
	pos:    [3]f64,
	weight: f64,
}

BRP0_Mesh_Vertex :: struct #align(8) {
	pos:     [3]f32,
	normal:  [3]f32,
	face_id: u32,
	body_id: u32,
}

#assert(size_of(BRP0_Header) == 168)
#assert(size_of(BRP0_Component) == 40)
#assert(size_of(BRP0_Node) == 32)
#assert(size_of(BRP0_Body) == 80)
#assert(size_of(BRP0_Face) == 136)
#assert(size_of(BRP0_Loop) == 16)
#assert(size_of(BRP0_CoEdge) == 16)
#assert(size_of(BRP0_Edge) == 136)
#assert(size_of(BRP0_Nurbs_Ctrl) == 32)
#assert(size_of(BRP0_Mesh_Vertex) == 32)

// Zero-copy view into a single BRP0 byte buffer
BRP0_Model :: struct {
	raw:          []u8,
	header:       ^BRP0_Header,
	components:   []BRP0_Component,
	nodes:        []BRP0_Node,
	bodies:       []BRP0_Body,
	faces:        []BRP0_Face,
	loops:        []BRP0_Loop,
	slot_loops:   []bool, // Derived from assembly contacts, never serialized in BRP0.
	notch_edges:  []bool, // Closed ends with two verified wall contacts.
	coedges:      []BRP0_CoEdge,
	edges:        []BRP0_Edge,
	nurbs_ctrls:  []BRP0_Nurbs_Ctrl,
	nurbs_knots:  []f64,
	mesh_verts:   []BRP0_Mesh_Vertex,
	mesh_indices: []u32,
	strings:      []u8,
	bends:        []Bend_Record,
	bbox:         BBox_f64,
}

BRP0_Load_Error :: enum {
	None,
	Buffer_Too_Small,
	Bad_Alignment,
	Bad_Magic,
	Unsupported_Version,
	Invalid_Section_Bounds,
	Invalid_Topology_Index,
	Model_Checksum_Mismatch,
}

// GPU edge line vertex (2 vertices per line segment)
Edge_Vertex :: struct {
	pos:     [3]f32,
	edge_id: u32,
	face_id: u32,
	flags:   u32,
}

Plate_Rejection_Reason :: enum u8 {
	None,
	No_Flat_Body,
	No_Parallel_Pair,
	Angled_Or_Curved_Faces,
	Zero_Thickness,
}

Component_Analysis :: struct {
	lay_flattable:      bool,
	rejection:          Plate_Rejection_Reason,
	default_front_face: u32,
	default_back_face:  u32,
	front_normal:       Vec3_f64,
	thickness_mm:       f64,
	has_engrave:        bool,
	has_score:          bool,
	engrave_face_count: u32,
	bend_registered:    bool,
}

// Immutable snapshot published atomically from worker/ingest to UI/renderer
Render_Snapshot :: struct {
	generation:    u64,
	arena:         virtual.Arena,
	model:         BRP0_Model,
	edge_verts:    []Edge_Vertex,
	marking_count: u32, // Trailing marking vertices, including fill_count triangle vertices.
	back_line_count: u32, // Alternate score lines between the front lines and fills.
	material_coords: []Vec4, // Developed UV, thickness fraction, cut (+1) or skin (-1).
	plate_frames: []Instr_Plate_GPU,
	fill_count:    u32,
	comp_analysis: []Component_Analysis,
	score_surfaces: []Score_Surface,
	body_fit:      []struct { fit, full: BBox_f64, valid: bool },
	fit_bounds:    BBox_f64,
	full_bounds:   BBox_f64,
	source_label:  string,
}

// --- Zero-copy BRP0 Validation & Loading ---

brep_section_slice :: proc($T: typeid, raw: []u8, offset: u64, count: u32) -> ([]T, bool) {
	if count == 0 {
		return nil, true
	}
	elem_size := u64(size_of(T))
	byte_len := elem_size * u64(count)
	if offset > u64(len(raw)) || byte_len > u64(len(raw)) - offset {
		return nil, false
	}
	if offset % u64(align_of(T)) != 0 {
		return nil, false
	}
	ptr := cast([^]T)&raw[offset]
	return ptr[:count], true
}

brep_load_from_bytes :: proc(raw: []u8) -> (model: BRP0_Model, err: BRP0_Load_Error) {
	if len(raw) < size_of(BRP0_Header) {
		return {}, .Buffer_Too_Small
	}
	if uintptr(raw_data(raw)) % 8 != 0 {
		return {}, .Bad_Alignment
	}

	hdr := cast(^BRP0_Header)raw_data(raw)
	if hdr.magic != BRP0_MAGIC {
		return {}, .Bad_Magic
	}
	if hdr.version != BRP0_VERSION {
		return {}, .Unsupported_Version
	}
	if hdr.total_bytes > u64(len(raw)) || hdr.total_bytes < u64(size_of(BRP0_Header)) {
		return {}, .Invalid_Section_Bounds
	}

	m := BRP0_Model{
		raw    = raw[:hdr.total_bytes],
		header = hdr,
	}

	ok: bool
	m.components, ok = brep_section_slice(BRP0_Component, m.raw, hdr.components_offset, hdr.component_count)
	if !ok {
		return {}, .Invalid_Section_Bounds
	}
	m.nodes, ok = brep_section_slice(BRP0_Node, m.raw, hdr.nodes_offset, hdr.node_count)
	if !ok {
		return {}, .Invalid_Section_Bounds
	}
	m.bodies, ok = brep_section_slice(BRP0_Body, m.raw, hdr.bodies_offset, hdr.body_count)
	if !ok {
		return {}, .Invalid_Section_Bounds
	}
	m.faces, ok = brep_section_slice(BRP0_Face, m.raw, hdr.faces_offset, hdr.face_count)
	if !ok {
		return {}, .Invalid_Section_Bounds
	}
	m.loops, ok = brep_section_slice(BRP0_Loop, m.raw, hdr.loops_offset, hdr.loop_count)
	if !ok {
		return {}, .Invalid_Section_Bounds
	}
	m.coedges, ok = brep_section_slice(BRP0_CoEdge, m.raw, hdr.coedges_offset, hdr.coedge_count)
	if !ok {
		return {}, .Invalid_Section_Bounds
	}
	m.edges, ok = brep_section_slice(BRP0_Edge, m.raw, hdr.edges_offset, hdr.edge_count)
	if !ok {
		return {}, .Invalid_Section_Bounds
	}
	m.nurbs_ctrls, ok = brep_section_slice(BRP0_Nurbs_Ctrl, m.raw, hdr.nurbs_ctrl_offset, hdr.nurbs_ctrl_count)
	if !ok {
		return {}, .Invalid_Section_Bounds
	}
	m.nurbs_knots, ok = brep_section_slice(f64, m.raw, hdr.nurbs_knot_offset, hdr.nurbs_knot_count)
	if !ok {
		return {}, .Invalid_Section_Bounds
	}
	m.mesh_verts, ok = brep_section_slice(BRP0_Mesh_Vertex, m.raw, hdr.mesh_verts_offset, hdr.mesh_vert_count)
	if !ok {
		return {}, .Invalid_Section_Bounds
	}
	m.mesh_indices, ok = brep_section_slice(u32, m.raw, hdr.mesh_idxs_offset, hdr.mesh_index_count)
	if !ok {
		return {}, .Invalid_Section_Bounds
	}
	m.strings, ok = brep_section_slice(u8, m.raw, hdr.strings_offset, hdr.strings_bytes)
	if !ok {
		return {}, .Invalid_Section_Bounds
	}
	if hdr.flags & BRP0_HAS_BENDS != 0 {
		if hdr.strings_offset > hdr.total_bytes { return {}, .Invalid_Section_Bounds }
		offset := align_up_u64(hdr.strings_offset+u64(hdr.strings_bytes),8)
		tag, valid := brep_section_slice(u32,m.raw,offset,2)
		if !valid || tag[1] == 0 || offset+8+u64(tag[1])*size_of(Bend_Record) != hdr.total_bytes {
			return {}, .Invalid_Section_Bounds
		}
		if tag[0] != BND1_MAGIC { return {}, .Unsupported_Version }
		m.bends, ok = brep_section_slice(Bend_Record,m.raw,offset+8,tag[1])
		if !ok { return {}, .Invalid_Section_Bounds }
		for r in m.bends {
			if int(r.component_idx) >= len(m.components) ||
			   m.components[r.component_idx].flags & BRP0_COMP_FLAG_SHEET_METAL == 0 ||
			   u32(r.kind) > u32(Bend_Kind.Cylinder) || !fit_point_valid(r.a) ||
			   !fit_point_valid(r.b) || !fit_point_valid(r.u) || !(abs(r.value) < 1e30) {
				return {}, .Invalid_Topology_Index
			}
			switch r.kind {
			case .Top_Frame:
				if abs(length64(r.b)-1) > 1e-4 || abs(length64(r.u)-1) > 1e-4 ||
				   abs(dot64(r.b,r.u)) > 1e-4 { return {}, .Invalid_Topology_Index }
			case .Cylinder:
				if abs(length64(r.b)-1) > 1e-4 || r.value <= 0 { return {}, .Invalid_Topology_Index }
			case .Bend_Up, .Bend_Down, .Extent, .Outline:
				if length64(r.b-r.a) < 1e-9 { return {}, .Invalid_Topology_Index }
				if (r.kind == .Bend_Up || r.kind == .Bend_Down) &&
				   !(abs(r.value) > 0 && abs(r.value) <= 2*math.PI) { return {}, .Invalid_Topology_Index }
			}
		}
	}

	// Validate topology indices
	for comp in m.components {
		if u64(comp.token_offset) + u64(comp.token_len) > u64(len(m.strings)) {
			return {}, .Invalid_Topology_Index
		}
		if u64(comp.name_offset) + u64(comp.name_len) > u64(len(m.strings)) {
			return {}, .Invalid_Topology_Index
		}
		if comp.flat_body_id != max(u32) && int(comp.flat_body_id) >= len(m.bodies) {
			return {}, .Invalid_Topology_Index
		}
		if u64(comp.score_body_start) + u64(comp.score_body_count) > u64(len(m.bodies)) {
			return {}, .Invalid_Topology_Index
		}
	}
	for node, ni in m.nodes {
		if u64(node.name_offset) + u64(node.name_len) > u64(len(m.strings)) {
			return {}, .Invalid_Topology_Index
		}
		if node.parent_node != max(u32) && int(node.parent_node) >= ni {
			return {}, .Invalid_Topology_Index
		}
		if node.component_idx != max(u32) && int(node.component_idx) >= len(m.components) {
			return {}, .Invalid_Topology_Index
		}
		if node.display_body_id != max(u32) && int(node.display_body_id) >= len(m.bodies) {
			return {}, .Invalid_Topology_Index
		}
	}
	for body in m.bodies {
		if u64(body.face_start) + u64(body.face_count) > u64(len(m.faces)) {
			return {}, .Invalid_Topology_Index
		}
		if u64(body.name_offset) + u64(body.name_len) > u64(len(m.strings)) {
			return {}, .Invalid_Topology_Index
		}
		if body.component_idx != max(u32) && int(body.component_idx) >= len(m.components) {
			return {}, .Invalid_Topology_Index
		}
		if body.node_idx != max(u32) && int(body.node_idx) >= len(m.nodes) {
			return {}, .Invalid_Topology_Index
		}
	}
	mesh_refs: u64
	for face in m.faces {
		mesh_refs += u64(face.mesh_index_count)
		if face.mesh_index_count%3 != 0 || mesh_refs > u64(len(m.mesh_indices)) {
			return {}, .Invalid_Topology_Index
		}
		if u64(face.loop_start) + u64(face.loop_count) > u64(len(m.loops)) {
			return {}, .Invalid_Topology_Index
		}
		if u64(face.mesh_index_start) + u64(face.mesh_index_count) > u64(len(m.mesh_indices)) {
			return {}, .Invalid_Topology_Index
		}
	}
	for lp in m.loops {
		if lp.face_id >= u32(len(m.faces)) && len(m.faces) > 0 {
			return {}, .Invalid_Topology_Index
		}
		if u64(lp.coedge_start) + u64(lp.coedge_count) > u64(len(m.coedges)) {
			return {}, .Invalid_Topology_Index
		}
	}
	for ce in m.coedges {
		if ce.edge_id >= u32(len(m.edges)) {
			return {}, .Invalid_Topology_Index
		}
		if ce.loop_id >= u32(len(m.loops)) {
			return {}, .Invalid_Topology_Index
		}
	}
	for edge in m.edges {
		if edge.curve_type == u32(Curve_Type.Nurbs) {
			if u64(edge.nurbs_ctrl_start) + u64(edge.nurbs_ctrl_count) > u64(len(m.nurbs_ctrls)) {
				return {}, .Invalid_Topology_Index
			}
			if u64(edge.nurbs_knot_start) + u64(edge.nurbs_knot_count) > u64(len(m.nurbs_knots)) {
				return {}, .Invalid_Topology_Index
			}
		}
	}
	for idx in m.mesh_indices {
		if idx >= u32(len(m.mesh_verts)) {
			return {}, .Invalid_Topology_Index
		}
	}

	// Compute overall bbox from 3D display bodies (fallback to all bodies if none)
	bbox_init := false
	for b in m.bodies {
		if (b.flags & BRP0_BODY_FLAG_FLAT_ONLY) != 0 {
			continue
		}
		if !bbox_init {
			m.bbox = BBox_f64{min = b.bbox_min, max = b.bbox_max}
			bbox_init = true
		} else {
			for k in 0 ..< 3 {
				if b.bbox_min[k] < m.bbox.min[k] { m.bbox.min[k] = b.bbox_min[k] }
				if b.bbox_max[k] > m.bbox.max[k] { m.bbox.max[k] = b.bbox_max[k] }
			}
		}
	}
	if !bbox_init {
		if len(m.bodies) > 0 {
			m.bbox = BBox_f64{min = m.bodies[0].bbox_min, max = m.bodies[0].bbox_max}
			for b in m.bodies[1:] {
				for k in 0 ..< 3 {
					if b.bbox_min[k] < m.bbox.min[k] { m.bbox.min[k] = b.bbox_min[k] }
					if b.bbox_max[k] > m.bbox.max[k] { m.bbox.max[k] = b.bbox_max[k] }
				}
			}
		} else {
			m.bbox = BBox_f64{min = {-50, -50, -50}, max = {50, 50, 50}}
		}
	}

	return m, .None
}

brep_str_slice :: proc(model: ^BRP0_Model, off, length: u32, fallback: string) -> string {
	if length == 0 || u64(off) + u64(length) > u64(len(model.strings)) {
		return fallback
	}
	return string(model.strings[off : off + length])
}

brep_body_name :: proc(model: ^BRP0_Model, body_idx: int) -> string {
	if body_idx < 0 || body_idx >= len(model.bodies) {
		return ""
	}
	b := model.bodies[body_idx]
	return brep_str_slice(model, b.name_offset, b.name_len, "Body")
}

brep_component_token :: proc(model: ^BRP0_Model, comp_idx: int) -> string {
	if comp_idx < 0 || comp_idx >= len(model.components) {
		return ""
	}
	c := model.components[comp_idx]
	return brep_str_slice(model, c.token_offset, c.token_len, "")
}

brep_component_name :: proc(model: ^BRP0_Model, comp_idx: int) -> string {
	if comp_idx < 0 || comp_idx >= len(model.components) {
		return ""
	}
	c := model.components[comp_idx]
	return brep_str_slice(model, c.name_offset, c.name_len, "Component")
}

brep_node_name :: proc(model: ^BRP0_Model, node_idx: int) -> string {
	if node_idx < 0 || node_idx >= len(model.nodes) {
		return ""
	}
	n := model.nodes[node_idx]
	return brep_str_slice(model, n.name_offset, n.name_len, "Occurrence")
}

brep_find_component_by_token :: proc(model: ^BRP0_Model, token: string) -> int {
	if len(token) == 0 {
		return -1
	}
	for _, ci in model.components {
		if brep_component_token(model, ci) == token {
			return ci
		}
	}
	return -1
}

brep_body_is_flat_only :: proc(model: ^BRP0_Model, body_id: u32) -> bool {
	if int(body_id) >= len(model.bodies) {
		return false
	}
	return (model.bodies[body_id].flags & BRP0_BODY_FLAG_FLAT_ONLY) != 0
}

// --- BRP0 Builder & Serialization (8-byte aligned output buffer) ---

BRP0_Builder :: struct {
	components:   [dynamic]BRP0_Component,
	nodes:        [dynamic]BRP0_Node,
	bodies:       [dynamic]BRP0_Body,
	faces:        [dynamic]BRP0_Face,
	loops:        [dynamic]BRP0_Loop,
	coedges:      [dynamic]BRP0_CoEdge,
	edges:        [dynamic]BRP0_Edge,
	nurbs_ctrls:  [dynamic]BRP0_Nurbs_Ctrl,
	nurbs_knots:  [dynamic]f64,
	mesh_verts:   [dynamic]BRP0_Mesh_Vertex,
	mesh_indices: [dynamic]u32,
	strings:      [dynamic]u8,
	bends:        [dynamic]Bend_Record,
}

brep_builder_init :: proc(b: ^BRP0_Builder, allocator := context.temp_allocator) {
	b.components = make([dynamic]BRP0_Component, allocator)
	b.nodes = make([dynamic]BRP0_Node, allocator)
	b.bodies = make([dynamic]BRP0_Body, allocator)
	b.faces = make([dynamic]BRP0_Face, allocator)
	b.loops = make([dynamic]BRP0_Loop, allocator)
	b.coedges = make([dynamic]BRP0_CoEdge, allocator)
	b.edges = make([dynamic]BRP0_Edge, allocator)
	b.nurbs_ctrls = make([dynamic]BRP0_Nurbs_Ctrl, allocator)
	b.nurbs_knots = make([dynamic]f64, allocator)
	b.mesh_verts = make([dynamic]BRP0_Mesh_Vertex, allocator)
	b.mesh_indices = make([dynamic]u32, allocator)
	b.strings = make([dynamic]u8, allocator)
	b.bends = make([dynamic]Bend_Record, allocator)
}

brep_builder_add_string :: proc(b: ^BRP0_Builder, s: string) -> (offset: u32, length: u32) {
	offset = u32(len(b.strings))
	length = u32(len(s))
	append(&b.strings, ..transmute([]u8)s)
	return offset, length
}

// Copy only reachable geometry so repeated revisions never accumulate obsolete bodies.
brep_copy_branch_body :: proc(b: ^BRP0_Builder, m: ^BRP0_Model, bi, ci, ni: u32, edges, verts: []u32) -> u32 {
	body := m.bodies[bi]
	body.body_id = u32(len(b.bodies))
	body.component_idx = ci
	body.node_idx = ni
	body.name_offset, body.name_len = brep_builder_add_string(b, brep_body_name(m, int(bi)))
	start := body.face_start
	body.face_start = u32(len(b.faces))
	append(&b.bodies, body)
	for face in m.faces[start : start + body.face_count] {
		f := face
		f.body_id = body.body_id
		f.loop_start = u32(len(b.loops))
		f.mesh_index_start = u32(len(b.mesh_indices))
		for lp in m.loops[face.loop_start : face.loop_start + face.loop_count] {
			l := lp
			l.face_id = u32(len(b.faces))
			l.coedge_start = u32(len(b.coedges))
			for co in m.coedges[lp.coedge_start : lp.coedge_start + lp.coedge_count] {
				if edges[co.edge_id] == 0 {
					e := m.edges[co.edge_id]
					if e.curve_type == u32(Curve_Type.Nurbs) {
						c, k := e.nurbs_ctrl_start, e.nurbs_knot_start
						e.nurbs_ctrl_start = u32(len(b.nurbs_ctrls))
						e.nurbs_knot_start = u32(len(b.nurbs_knots))
						append(&b.nurbs_ctrls, ..m.nurbs_ctrls[c : c + e.nurbs_ctrl_count])
						append(&b.nurbs_knots, ..m.nurbs_knots[k : k + e.nurbs_knot_count])
					}
					append(&b.edges, e)
					edges[co.edge_id] = u32(len(b.edges))
				}
				ce := co
				ce.loop_id = u32(len(b.loops))
				ce.edge_id = edges[co.edge_id] - 1
				append(&b.coedges, ce)
			}
			append(&b.loops, l)
		}
		for vi in m.mesh_indices[face.mesh_index_start : face.mesh_index_start + face.mesh_index_count] {
			if verts[vi] == 0 {
				v := m.mesh_verts[vi]
				v.body_id = body.body_id
				v.face_id = u32(len(b.faces))
				append(&b.mesh_verts, v)
				verts[vi] = u32(len(b.mesh_verts))
			}
			append(&b.mesh_indices, verts[vi] - 1)
		}
		append(&b.faces, f)
	}
	return body.body_id
}

// Fusion emits occurrences in preorder. Replace one contiguous subtree, retaining its parent.
brep_replace_branch :: proc(base, incoming: ^BRP0_Model, node_idx: int) -> []u8 {
	target := node_idx
	if target < 0 || target >= len(base.nodes) || len(incoming.nodes) == 0 { return nil }
	root := base.nodes[target]
	end := target + 1
	for end < len(base.nodes) && base.nodes[end].depth > root.depth { end += 1 }
	// An unwrapped assembly export supplies the children of the chosen folder.
	for n in incoming.nodes[1:] {
		if n.parent_node != max(u32) { continue }
		if (root.flags & BRP0_NODE_FLAG_LEAF) != 0 { return nil }
		root.parent_node = u32(target)
		root.depth += 1
		target += 1
		break
	}
	return brep_combine_nodes(base, incoming, target, end, root)
}

brep_combine_nodes :: proc(base, incoming: ^BRP0_Model, target,end: int, root: BRP0_Node) -> []u8 {
	b: BRP0_Builder
	brep_builder_init(&b)
	resize(&b.nodes, len(base.nodes) - (end - target) + len(incoming.nodes))
	a := context.temp_allocator
	for m, source in ([2]^BRP0_Model{base, incoming}) {
		node_map := make([]u32, len(m.nodes), a)
		comp_map := make([]u32, len(m.components), a)
		body_map := make([]u32, len(m.bodies), a)
		edges := make([]u32, len(m.edges), a)
		verts := make([]u32, len(m.mesh_verts), a)
		for node, ni in m.nodes {
			if source == 0 && ni >= target && ni < end { continue }
			if node.component_idx == max(u32) { return nil }
			ci := node.component_idx
			if comp_map[ci] == 0 {
				c := m.components[ci]
				tok := brep_component_token(m, int(ci))
				// A component shared across the boundary needs a full export to update every instance.
				if source == 0 && brep_find_component_by_token(incoming, tok) >= 0 { return nil }
				c.token_offset, c.token_len = brep_builder_add_string(&b, tok)
				c.name_offset, c.name_len = brep_builder_add_string(&b, brep_component_name(m, int(ci)))
				c.visible_qty = 0
				append(&b.components, c)
				comp_map[ci] = u32(len(b.components))
			}
			n := node
			n.component_idx = comp_map[ci] - 1
			b.components[n.component_idx].visible_qty += 1
			n.name_offset, n.name_len = brep_builder_add_string(&b, brep_node_name(m, ni))
			idx := ni
			if source == 1 {
				idx += target
				n.depth += root.depth
				n.parent_node = node.parent_node == max(u32) ? root.parent_node : node.parent_node + u32(target)
			} else {
				if ni >= end { idx += len(incoming.nodes) - (end - target) }
				if node.parent_node != max(u32) {
					if node_map[node.parent_node] == 0 { return nil }
					n.parent_node = node_map[node.parent_node] - 1
				}
			}
			node_map[ni] = u32(idx + 1)
			if node.display_body_id != max(u32) {
				n.display_body_id = brep_copy_branch_body(&b, m, node.display_body_id, n.component_idx, u32(idx), edges, verts)
				body_map[node.display_body_id] = n.display_body_id + 1
			}
			b.nodes[idx] = n
		}
		for src, ci in m.components {
			if comp_map[ci] == 0 { continue }
			dest := comp_map[ci] - 1
			c := &b.components[dest]
			if src.flat_body_id != max(u32) {
				if body_map[src.flat_body_id] != 0 {
					c.flat_body_id = body_map[src.flat_body_id] - 1
				} else if brep_body_is_flat_only(m, src.flat_body_id) {
					c.flat_body_id = brep_copy_branch_body(&b, m, src.flat_body_id, dest, max(u32), edges, verts)
				} else {
					for n in b.nodes {
						if n.name_len > 0 && n.component_idx == dest && n.display_body_id != max(u32) {
							c.flat_body_id = n.display_body_id
							break
						}
					}
				}
			}
			c.score_body_start = u32(len(b.bodies))
			for bi in src.score_body_start ..< src.score_body_start + src.score_body_count {
				_ = brep_copy_branch_body(&b, m, bi, dest, max(u32), edges, verts)
			}
		}
		for r in m.bends {
			if comp_map[r.component_idx] == 0 { continue }
			record := r
			record.component_idx = comp_map[r.component_idx]-1
			append(&b.bends,record)
		}
	}
	return brep_builder_serialize(&b, a)
}

brep_builder_serialize :: proc(b: ^BRP0_Builder, allocator := context.allocator) -> []u8 {
	cursor: u64 = align_up_u64(u64(size_of(BRP0_Header)), 8)

	components_off := cursor
	cursor = align_up_u64(cursor + u64(len(b.components) * size_of(BRP0_Component)), 8)

	nodes_off := cursor
	cursor = align_up_u64(cursor + u64(len(b.nodes) * size_of(BRP0_Node)), 8)

	bodies_off := cursor
	cursor = align_up_u64(cursor + u64(len(b.bodies) * size_of(BRP0_Body)), 8)

	faces_off := cursor
	cursor = align_up_u64(cursor + u64(len(b.faces) * size_of(BRP0_Face)), 8)

	loops_off := cursor
	cursor = align_up_u64(cursor + u64(len(b.loops) * size_of(BRP0_Loop)), 8)

	coedges_off := cursor
	cursor = align_up_u64(cursor + u64(len(b.coedges) * size_of(BRP0_CoEdge)), 8)

	edges_off := cursor
	cursor = align_up_u64(cursor + u64(len(b.edges) * size_of(BRP0_Edge)), 8)

	nurbs_ctrl_off := cursor
	cursor = align_up_u64(cursor + u64(len(b.nurbs_ctrls) * size_of(BRP0_Nurbs_Ctrl)), 8)

	nurbs_knot_off := cursor
	cursor = align_up_u64(cursor + u64(len(b.nurbs_knots) * size_of(f64)), 8)

	mesh_verts_off := cursor
	cursor = align_up_u64(cursor + u64(len(b.mesh_verts) * size_of(BRP0_Mesh_Vertex)), 8)

	mesh_idxs_off := cursor
	cursor = align_up_u64(cursor + u64(len(b.mesh_indices) * size_of(u32)), 8)

	strings_off := cursor
	cursor = align_up_u64(cursor + u64(len(b.strings)), 8)
	bends_off := cursor
	if len(b.bends) > 0 { cursor += 8+u64(len(b.bends))*size_of(Bend_Record) }

	total_bytes := cursor
	// Allocate with explicit 8-byte alignment
	raw, alloc_err := mem.alloc_bytes(int(total_bytes), 8, allocator)
	assert(alloc_err == .None)
	mem.zero_slice(raw)

	hdr := cast(^BRP0_Header)raw_data(raw)
	hdr^ = BRP0_Header{
		magic             = BRP0_MAGIC,
		version           = BRP0_VERSION,
		total_bytes       = total_bytes,
		components_offset = components_off,
		nodes_offset      = nodes_off,
		bodies_offset     = bodies_off,
		faces_offset      = faces_off,
		loops_offset      = loops_off,
		coedges_offset    = coedges_off,
		edges_offset      = edges_off,
		nurbs_ctrl_offset = nurbs_ctrl_off,
		nurbs_knot_offset = nurbs_knot_off,
		mesh_verts_offset = mesh_verts_off,
		mesh_idxs_offset  = mesh_idxs_off,
		strings_offset    = strings_off,
		flags             = 0,
		component_count   = u32(len(b.components)),
		node_count        = u32(len(b.nodes)),
		body_count        = u32(len(b.bodies)),
		face_count        = u32(len(b.faces)),
		loop_count        = u32(len(b.loops)),
		coedge_count      = u32(len(b.coedges)),
		edge_count        = u32(len(b.edges)),
		nurbs_ctrl_count  = u32(len(b.nurbs_ctrls)),
		nurbs_knot_count  = u32(len(b.nurbs_knots)),
		mesh_vert_count   = u32(len(b.mesh_verts)),
		mesh_index_count  = u32(len(b.mesh_indices)),
		strings_bytes     = u32(len(b.strings)),
	}

	if len(b.components) > 0 {
		mem.copy(&raw[components_off], raw_data(b.components), len(b.components) * size_of(BRP0_Component))
	}
	if len(b.nodes) > 0 {
		mem.copy(&raw[nodes_off], raw_data(b.nodes), len(b.nodes) * size_of(BRP0_Node))
	}
	if len(b.bodies) > 0 {
		mem.copy(&raw[bodies_off], raw_data(b.bodies), len(b.bodies) * size_of(BRP0_Body))
	}
	if len(b.faces) > 0 {
		mem.copy(&raw[faces_off], raw_data(b.faces), len(b.faces) * size_of(BRP0_Face))
	}
	if len(b.loops) > 0 {
		mem.copy(&raw[loops_off], raw_data(b.loops), len(b.loops) * size_of(BRP0_Loop))
	}
	if len(b.coedges) > 0 {
		mem.copy(&raw[coedges_off], raw_data(b.coedges), len(b.coedges) * size_of(BRP0_CoEdge))
	}
	if len(b.edges) > 0 {
		mem.copy(&raw[edges_off], raw_data(b.edges), len(b.edges) * size_of(BRP0_Edge))
	}
	if len(b.nurbs_ctrls) > 0 {
		mem.copy(&raw[nurbs_ctrl_off], raw_data(b.nurbs_ctrls), len(b.nurbs_ctrls) * size_of(BRP0_Nurbs_Ctrl))
	}
	if len(b.nurbs_knots) > 0 {
		mem.copy(&raw[nurbs_knot_off], raw_data(b.nurbs_knots), len(b.nurbs_knots) * size_of(f64))
	}
	if len(b.mesh_verts) > 0 {
		mem.copy(&raw[mesh_verts_off], raw_data(b.mesh_verts), len(b.mesh_verts) * size_of(BRP0_Mesh_Vertex))
	}
	if len(b.mesh_indices) > 0 {
		mem.copy(&raw[mesh_idxs_off], raw_data(b.mesh_indices), len(b.mesh_indices) * size_of(u32))
	}
	if len(b.strings) > 0 {
		mem.copy(&raw[strings_off], raw_data(b.strings), len(b.strings))
	}
	if len(b.bends) > 0 {
		hdr.flags |= BRP0_HAS_BENDS
		tag := [2]u32{BND1_MAGIC,u32(len(b.bends))}
		mem.copy(&raw[bends_off],&tag,size_of(tag))
		mem.copy(&raw[bends_off+8],raw_data(b.bends),len(b.bends)*size_of(Bend_Record))
	}

	return raw
}

// --- Analytic Curve Evaluation in f64 ---

brep_eval_nurbs_at_u :: proc(model: ^BRP0_Model, edge: BRP0_Edge, u_in: f64) -> Vec3_f64 {
	n := int(edge.nurbs_ctrl_count)
	p := int(edge.nurbs_degree)
	if n == 0 {
		return {}
	}
	ctrls := model.nurbs_ctrls[edge.nurbs_ctrl_start : edge.nurbs_ctrl_start + edge.nurbs_ctrl_count]
	knots := model.nurbs_knots[edge.nurbs_knot_start : edge.nurbs_knot_start + edge.nurbs_knot_count]
	if len(knots) < n + p + 1 || p <= 0 {
		return ctrls[0].pos
	}

	u_min := knots[p]
	u_max := knots[n]
	u := clamp_f64(u_in, u_min, u_max)

	// Find knot span
	span := p
	if u >= u_max {
		span = n - 1
	} else {
		lo := p
		hi := n
		mid := (lo + hi) / 2
		for u < knots[mid] || u >= knots[mid + 1] {
			if u < knots[mid] {
				hi = mid
			} else {
				lo = mid
			}
			mid = (lo + hi) / 2
			if hi - lo <= 1 {
				break
			}
		}
		span = mid
	}

	// Cox-de Boor basis evaluation (degree <= 16)
	MAX_DEG :: 16
	deg := min(p, MAX_DEG)
	basis: [MAX_DEG + 1]f64
	left: [MAX_DEG + 1]f64
	right: [MAX_DEG + 1]f64
	basis[0] = 1.0

	for j in 1 ..= deg {
		left[j] = u - knots[span + 1 - j]
		right[j] = knots[span + j] - u
		saved: f64 = 0.0
		for r in 0 ..< j {
			denom := right[r + 1] + left[j - r]
			temp: f64 = 0.0
			if math.abs(denom) > 1e-14 {
				temp = basis[r] / denom
			}
			basis[r] = saved + right[r + 1] * temp
			saved = left[j - r] * temp
		}
		basis[j] = saved
	}

	num := Vec3_f64{0, 0, 0}
	den: f64 = 0.0
	for j in 0 ..= deg {
		ci := span - deg + j
		if ci < 0 || ci >= n {
			continue
		}
		w := basis[j] * ctrls[ci].weight
		num += ctrls[ci].pos * w
		den += w
	}
	if math.abs(den) <= 1e-14 {
		return ctrls[0].pos
	}
	return num / den
}

brep_eval_nurbs :: proc(model: ^BRP0_Model, edge: BRP0_Edge, t: f64) -> Vec3_f64 {
	n := int(edge.nurbs_ctrl_count)
	p := int(edge.nurbs_degree)
	if n == 0 {
		return {}
	}
	ctrls := model.nurbs_ctrls[edge.nurbs_ctrl_start : edge.nurbs_ctrl_start + edge.nurbs_ctrl_count]
	knots := model.nurbs_knots[edge.nurbs_knot_start : edge.nurbs_knot_start + edge.nurbs_knot_count]
	if len(knots) < n + p + 1 || p <= 0 {
		return ctrls[0].pos
	}
	u_min := knots[p]
	u_max := knots[n]
	return brep_eval_nurbs_at_u(model, edge, u_min + clamp_f64(t, 0, 1) * (u_max - u_min))
}

brep_eval_edge :: proc(model: ^BRP0_Model, edge: BRP0_Edge, t: f64) -> Vec3_f64 {
	switch Curve_Type(edge.curve_type) {
	case .Line:
		return edge.p0 + (edge.p1 - edge.p0) * t
	case .Arc:
		n, ok_n := normalize64(edge.p1)
		if !ok_n {
			n = Vec3_f64{0, 0, 1}
		}
		u_raw := edge.p2 - n * dot64(edge.p2, n)
		u, ok_u := normalize64(u_raw)
		if !ok_u {
			u = Vec3_f64{1, 0, 0}
		}
		v := cross64(n, u)
		ang := edge.start_angle + (edge.end_angle - edge.start_angle) * t
		return edge.p0 + (u * math.cos(ang) + v * math.sin(ang)) * edge.radius
	case .Circle:
		n, ok_n := normalize64(edge.p1)
		if !ok_n {
			n = Vec3_f64{0, 0, 1}
		}
		ref := Vec3_f64{1, 0, 0}
		if math.abs(dot64(ref, n)) > 0.9 {
			ref = Vec3_f64{0, 1, 0}
		}
		u, _ := normalize64(ref - n * dot64(ref, n))
		v := cross64(n, u)
		ang := t * 2.0 * math.PI
		return edge.p0 + (u * math.cos(ang) + v * math.sin(ang)) * edge.radius
	case .Ellipse:
		n, ok_n := normalize64(edge.p1)
		if !ok_n {
			n = Vec3_f64{0, 0, 1}
		}
		u, ok_u := normalize64(edge.p2 - n * dot64(edge.p2, n))
		if !ok_u {
			u = Vec3_f64{1, 0, 0}
		}
		v := cross64(n, u)
		ang := t * 2.0 * math.PI
		return edge.p0 + u * (edge.radius * math.cos(ang)) + v * (edge.minor_radius * math.sin(ang))
	case .Nurbs:
		return brep_eval_nurbs(model, edge, t)
	}
	return edge.p0
}

brep_edge_segment_count :: proc(edge: BRP0_Edge) -> int {
	switch Curve_Type(edge.curve_type) {
	case .Line:
		return 1
	case .Arc:
		span := math.abs(edge.end_angle - edge.start_angle)
		segs := int(math.ceil(span / (math.PI / 18.0)))
		return clamp(segs, 4, 64)
	case .Circle:
		return 48
	case .Ellipse:
		max_r := max(edge.radius, edge.minor_radius)
		if max_r <= 0.1 { return 32 }
		cos_v := clamp_f64(1.0 - 0.05 / max_r, -1.0, 1.0)
		dth := max(f64(1e-3), 2.0 * math.acos(cos_v))
		return clamp(int(math.ceil(2.0 * math.PI / dth)), 32, 256)
	case .Nurbs:
		spans := max(1, int(edge.nurbs_ctrl_count) - int(edge.nurbs_degree))
		return clamp(spans * 8, 24, 512)
	}
	return 1
}

// --- SPMD Snapshot Builder (Multi-Core By Default, Zero Mutexes/Per-Item Atomics) ---

Tessellate_Job_Data :: struct {
	snapshot:     ^Render_Snapshot,
	edge_counts:  []u32,
	edge_offsets: []u32,
	edge_faces:   []u32,
	score_owners: []u32,
	markings:     []Marking_Geometry,
	back_marks: []Marking_Geometry,
	fill_offsets: []u32,
	mark_offsets: [][2]u32,
	rolled: [][]Rolled_Skin,
	mark_frames:  []Marking_Frame,
	edge_bounds:  []BBox_f64,
	total_verts:  u64,
}

spmd_tessellate_edges_job :: proc(user_data: rawptr) {
	jd := cast(^Tessellate_Job_Data)user_data
	snap := jd.snapshot
	model := &snap.model
	edge_count := len(model.edges)
	if edge_count == 0 {
		return
	}

	if lane_idx() == 0 {
		lane_progress_set_total(u64(edge_count))
		alloc := arena_allocator(&snap.arena)
		jd.edge_counts = make([]u32, edge_count, context.temp_allocator)
		snap.plate_frames = make([]Instr_Plate_GPU,len(model.bodies),arena_allocator(&snap.arena))
		for c in model.components {
			if c.flags & BRP0_COMP_FLAG_SHEET_METAL != 0 {
				snap.material_coords = make([]Vec4,len(model.mesh_verts),arena_allocator(&snap.arena))
				break
			}
		}
		jd.edge_bounds = make([]BBox_f64, lane_count(), context.temp_allocator)
		jd.edge_offsets = make([]u32, edge_count, context.temp_allocator)
		jd.edge_faces = make([]u32, edge_count, context.temp_allocator)
		// Fusion places free faces in the first display occurrence's frame.
		jd.score_owners = make([]u32, len(model.components), context.temp_allocator)
		jd.markings = make([]Marking_Geometry, len(model.components), context.temp_allocator)
		jd.back_marks = make([]Marking_Geometry, len(model.components), context.temp_allocator)
		jd.fill_offsets = make([]u32, len(model.bodies), context.temp_allocator)
		jd.mark_offsets = make([][2]u32, len(model.bodies), context.temp_allocator)
		if len(snap.material_coords) > 0 { jd.rolled = make([][]Rolled_Skin,len(model.bodies),context.temp_allocator) }
		jd.mark_frames = make([]Marking_Frame, len(model.bodies), context.temp_allocator)
		for &owner in jd.score_owners { owner = max(u32) }
		for b, bi in model.bodies {
			if int(b.component_idx) < len(jd.score_owners) && b.flags & BRP0_BODY_FLAG_FLAT_ONLY == 0 &&
			   jd.score_owners[b.component_idx] == max(u32) {
				jd.score_owners[b.component_idx] = u32(bi)
			}
		}
		for i in 0 ..< edge_count {
			jd.edge_faces[i] = max(u32)
		}
		// Associate each edge with a primary face for edge highlight coloring
		for lp in model.loops {
			for ci in lp.coedge_start ..< lp.coedge_start + lp.coedge_count {
				ce := model.coedges[ci]
				if ce.edge_id < u32(edge_count) && jd.edge_faces[ce.edge_id] == max(u32) {
					jd.edge_faces[ce.edge_id] = lp.face_id
				}
			}
		}
		_ = alloc
	}

	// Broadcast slice headers via lane_sync (jd is shared; Lane 0 initialized it before barrier)
	lane_sync()

	// Phase 1: Parallel per-edge segment count into disjoint slice
	first, last := lane_range(len(snap.comp_analysis))
	for ci in first ..< last {
		jd.markings[ci] = component_markings(snap, ci, jd.score_owners[ci])
		jd.back_marks[ci] = component_markings(snap,ci,jd.score_owners[ci],true)
		if model.components[ci].flags & BRP0_COMP_FLAG_SHEET_METAL == 0 ||
		   int(jd.score_owners[ci]) >= len(model.bodies) { continue }
		front,back := &jd.markings[ci].surface,&jd.back_marks[ci].surface
		if len(front.patches) > 0 && len(back.patches) > 0 { continue }
		body := model.bodies[jd.score_owners[ci]]
		reverse := len(front.patches) == 0 && rolled_reverse_normal(model,body,snap.comp_analysis[ci].front_normal)
		mesh := make([dynamic]BRP0_Mesh_Vertex,context.temp_allocator)
		for f in model.faces[body.face_start:][:body.face_count] {
			if f.mesh_index_count%3 != 0 { continue }
			for idx in model.mesh_indices[f.mesh_index_start:][:f.mesh_index_count] { append(&mesh,model.mesh_verts[idx]) }
		}
		front.mesh,front.reverse_normal = mesh[:],reverse
		back.reverse_normal = reverse
	}
	lane_sync()
	bs, be := lane_range(len(model.bodies))
	for bi in bs ..< be {
		b := model.bodies[bi]
		ci := b.component_idx
		if b.flags & BRP0_BODY_FLAG_FLAT_ONLY != 0 || int(ci) >= len(jd.markings) { continue }
		marks := jd.markings[ci]
		snap.plate_frames[bi] = instr_plate_frame(model,b,snap.comp_analysis[ci])
		if len(jd.rolled) > 0 && model.components[ci].flags & BRP0_COMP_FLAG_SHEET_METAL != 0 && len(marks.surface.patches) == 0 {
			jd.rolled[bi] = rolled_skins(model,b,snap.comp_analysis[ci].thickness_mm)
		}
		if !snap.comp_analysis[ci].lay_flattable { continue }
		frame, ok := marking_frame(model, jd.score_owners[ci], u32(bi))
		if ok {
			jd.mark_frames[bi] = frame
			jd.fill_offsets[bi] = u32(len(marks.fill))
		}
	}
	s0, e0 := lane_range(edge_count)
	for ei in s0 ..< e0 {
		face_id := jd.edge_faces[ei]
		if face_id != max(u32) && int(face_id) < len(model.faces) {
			body_id := model.faces[face_id].body_id
			if int(body_id) >= len(model.bodies) {
				jd.edge_counts[ei] = 0
				continue
			}
			b := model.bodies[body_id]
			if b.flags & BRP0_BODY_FLAG_FLAT_ONLY != 0 {
				jd.edge_counts[ei] = 0
				continue
			}
		}
		segs := brep_edge_segment_count(model.edges[ei])
		jd.edge_counts[ei] = u32(segs * 2)
	}

	lane_sync()

	// Phase 2: Lane 0 prefix sum & output allocation on snapshot arena
	verts_ptr_u64: u64 = 0
	total_verts_u64: u64 = 0
	if lane_idx() == 0 {
		snap.score_surfaces = make([]Score_Surface,2*len(model.components),arena_allocator(&snap.arena))
		copies := make([][dynamic]Score_Occurrence,len(model.components),context.temp_allocator)
		for body,bi in model.bodies {
			ci := body.component_idx
			if int(ci) >= len(copies) || body.flags & BRP0_BODY_FLAG_FLAT_ONLY != 0 || !snap.comp_analysis[ci].lay_flattable { continue }
			if u32(bi) != jd.score_owners[ci] && jd.mark_frames[bi].src.n == {} { continue }
			if len(copies[ci]) == 0 { copies[ci] = make([dynamic]Score_Occurrence,0,1,context.temp_allocator) }
			append(&copies[ci],Score_Occurrence{body=u32(bi),frame=jd.mark_frames[bi]})
		}
		for marks,ci in jd.markings {
			if !snap.comp_analysis[ci].lay_flattable { continue }
			snap.score_surfaces[2*ci] = score_surface_copy(marks.surface,&snap.arena,true)
			snap.score_surfaces[2*ci+1] = score_surface_copy(jd.back_marks[ci].surface,&snap.arena,true)
			snap.score_surfaces[2*ci+1].mesh = snap.score_surfaces[2*ci].mesh
			instances := slice.clone(copies[ci][:],arena_allocator(&snap.arena))
			snap.score_surfaces[2*ci].occurrences = instances
			snap.score_surfaces[2*ci+1].occurrences = instances
		}
		running: u32 = 0
		for ei in 0 ..< edge_count {
			jd.edge_offsets[ei] = running
			running += jd.edge_counts[ei]
		}
		plain := running
		// Group linked occurrences together so changing the face only
		// switches a draw range. The two sides can clip differently.
		for sides,side in ([2][]Marking_Geometry{jd.markings,jd.back_marks}) {
			start := running
			for marks,ci in sides {
				surface := &snap.score_surfaces[2*ci+side]
				surface.lines.first = running
				for instance in surface.occurrences {
					jd.mark_offsets[instance.body][side] = running
					running += u32(len(marks.lines))
				}
				surface.lines.end = running
			}
			if side == 1 { snap.back_line_count = running-start }
		}
		first_fill := running
		for &offset in jd.fill_offsets {
			count := offset
			offset = running
			running += count
		}
		for marks,ci in jd.markings {
			if len(marks.fill) == 0 { continue }
			for &instance in snap.score_surfaces[2*ci].occurrences {
				first := jd.fill_offsets[instance.body]
				instance.fill = {first,first+u32(len(marks.fill))}
			}
		}
		snap.fill_count = running-first_fill
		snap.marking_count = running-plain
		total_verts_u64 = u64(running)
		jd.total_verts = total_verts_u64
		if running > 0 {
			snap.edge_verts = make([]Edge_Vertex, int(running), arena_allocator(&snap.arena))
			verts_ptr_u64 = u64(uintptr(raw_data(snap.edge_verts)))
		}
	}

	lane_sync_u64(&verts_ptr_u64, 0)
	lane_sync_u64(&total_verts_u64, 0)
	if len(snap.material_coords) > 0 {
		lo,hi := lane_range(len(model.mesh_verts))
		for i in lo ..< hi {
			v := model.mesh_verts[i]
			if int(v.body_id) >= len(model.bodies) { continue }
			body := model.bodies[v.body_id]
			ci := body.component_idx
			if int(ci) >= len(model.components) || model.components[ci].flags & BRP0_COMP_FLAG_SHEET_METAL == 0 { continue }
			if skins := jd.rolled[v.body_id]; len(skins) > 0 {
				snap.material_coords[i] = rolled_material_vertex(v,skins)
				continue
			}
			frame := jd.mark_frames[v.body_id]
			if v.body_id != jd.score_owners[ci] && frame.src.n == {} { continue }
			snap.material_coords[i] = fold_material_vertex(v,frame,snap.score_surfaces[2*ci].patches,snap.comp_analysis[ci].thickness_mm)
		}
	}

	if total_verts_u64 == 0 {
		return
	}

	out_verts := (cast([^]Edge_Vertex)uintptr(verts_ptr_u64))[:int(total_verts_u64)]
	for bi in bs ..< be {
		if model.bodies[bi].flags & BRP0_BODY_FLAG_FLAT_ONLY != 0 { continue }
		ci := model.bodies[bi].component_idx
		if int(ci) >= len(jd.markings) || u32(bi) != jd.score_owners[ci] && jd.mark_frames[bi].src.n == {} { continue }
		marks := jd.markings[ci]
		offsets := [3]u32{jd.mark_offsets[bi][0],jd.mark_offsets[bi][1],jd.fill_offsets[bi]}
		for vertices,group in ([3][]Marking_Vertex{marks.lines[:],jd.back_marks[ci].lines[:],marks.fill[:]}) {
			dst := out_verts[offsets[group]:]
			for v,i in vertices {
				p := v.p
				if u32(bi) != jd.score_owners[ci] { p = marking_transform(jd.mark_frames[bi],p) }
				dst[i] = Edge_Vertex{pos = {f32(p.x),f32(p.y),f32(p.z)}, edge_id = v.color,
				                     face_id = max(u32), flags = u32(bi) | 0x80000000}
			}
		}
	}

	// Phase 3: Parallel edge tessellation into disjoint output slices
	full := snap.full_bounds
	lane_sync()
	batch_done: u64 = 0
	for ei in s0 ..< e0 {
		if jd.edge_counts[ei] == 0 {
			batch_done += 1
			if batch_done >= 64 {
				lane_progress_add(batch_done)
				batch_done = 0
			}
			continue
		}
		edge := model.edges[ei]
		segs := brep_edge_segment_count(edge)
		base_out := int(jd.edge_offsets[ei])
			face_id := jd.edge_faces[ei]
			body_id: u32 = 0
			if face_id != max(u32) && int(face_id) < len(model.faces) {
				body_id = model.faces[face_id].body_id
			}

			prev_pt := brep_eval_edge(model, edge, 0.0)
			if fit_point_valid(prev_pt) { full = bbox_union(full, {min = prev_pt, max = prev_pt}) }
			for s in 1 ..= segs {
				t := f64(s) / f64(segs)
				next_pt := brep_eval_edge(model, edge, t)
				if fit_point_valid(next_pt) { full = bbox_union(full, {min = next_pt, max = next_pt}) }
				out_verts[base_out + (s - 1) * 2 + 0] = Edge_Vertex{
					pos     = {f32(prev_pt.x), f32(prev_pt.y), f32(prev_pt.z)},
					edge_id = u32(ei),
					face_id = face_id,
					flags   = body_id,
				}
				out_verts[base_out + (s - 1) * 2 + 1] = Edge_Vertex{
					pos     = {f32(next_pt.x), f32(next_pt.y), f32(next_pt.z)},
					edge_id = u32(ei),
					face_id = face_id,
					flags   = body_id,
				}
				prev_pt = next_pt
			}

		batch_done += 1
		if batch_done >= 64 {
			lane_progress_add(batch_done)
			batch_done = 0
		}
	}
	if batch_done > 0 {
		lane_progress_add(batch_done)
	}
	jd.edge_bounds[lane_idx()] = full
	lane_sync()
	if lane_idx() == 0 {
		for box in jd.edge_bounds { snap.full_bounds = bbox_union(snap.full_bounds, box) }
	}
	lane_sync()
}

Snapshot_Prep_Job_Data :: struct {
	snap:    ^Render_Snapshot,
	tess_jd: Tessellate_Job_Data,
}

// Reject invalid points as a unit. A partial point can distort the other axes.
fit_point_valid :: proc(p: [3]f64) -> bool {
	for x in p {
		if !(x >= -1e30 && x <= 1e30) { return false }
	}
	return true
}

brep_body_fit :: proc(m: ^BRP0_Model, body: BRP0_Body) -> (fit, full: BBox_f64, ok: bool) {
	declared := BBox_f64{min = body.bbox_min, max = body.bbox_max}
	valid := fit_point_valid(declared.min) && fit_point_valid(declared.max)
	for k in 0 ..< 3 { valid = valid && declared.min[k] <= declared.max[k] }
	faces := m.faces[body.face_start:body.face_start+body.face_count]
	total := 0
	for f in faces { total += int(f.mesh_index_count) }
	// Bound scratch and sort cost even on dense curved parts.
	samples: [3][512]f64
	stride := max(1, (total+511)/512)
	n, index := 0, 0
	for f in faces {
		for vi in m.mesh_indices[f.mesh_index_start:f.mesh_index_start+f.mesh_index_count] {
			v := m.mesh_verts[vi].pos
			p := [3]f64{f64(v.x), f64(v.y), f64(v.z)}
			index += 1
			if !fit_point_valid(p) { continue }
			if !ok { fit = {min = p, max = p} }
			ok = true
			for k in 0 ..< 3 {
				fit.min[k] = min(fit.min[k], p[k])
				fit.max[k] = max(fit.max[k], p[k])
			}
			if (index-1)%stride == 0 {
				for k in 0 ..< 3 { samples[k][n] = p[k] }
				n += 1
			}
		}
	}
	if !ok { return declared, declared, valid }
	full = valid ? bbox_union(fit, declared) : fit
	// Percentiles only detect large gaps. Keep exact extrema on ordinary parts.
	core := fit
	if n >= 12 {
		trim := max(1, n/20)
		for k in 0 ..< 3 {
			slice.sort(samples[k][:n])
			core.min[k], core.max[k] = samples[k][trim], samples[k][n-1-trim]
		}
	}
	span := f64(0)
	for k in 0 ..< 3 { span = max(span, core.max[k]-core.min[k]) }
	if span <= 0 { return full, full, true }
	for k in 0 ..< 3 {
		lo, hi := core.min[k]-8*span, core.max[k]+8*span
		if fit.min[k] < lo || fit.max[k] > hi {
			// Recover legitimate extrema between the percentiles and the gap.
			fit.min[k], fit.max[k] = core.min[k], core.max[k]
			for f in faces {
				for vi in m.mesh_indices[f.mesh_index_start:f.mesh_index_start+f.mesh_index_count] {
					v := m.mesh_verts[vi].pos
					x := f64(v[k])
					if x >= lo && x <= hi && fit_point_valid({f64(v.x), f64(v.y), f64(v.z)}) {
						fit.min[k] = min(fit.min[k], x)
						fit.max[k] = max(fit.max[k], x)
					}
				}
			}
		}
		// Allow for mesh chord error without trusting a loose imported box.
		margin := max(0.1, span*0.02)
		if valid && declared.min[k] >= fit.min[k]-margin { fit.min[k] = min(fit.min[k], declared.min[k]) }
		if valid && declared.max[k] <= fit.max[k]+margin { fit.max[k] = max(fit.max[k], declared.max[k]) }
	}
	return
}

snapshot_selected_bounds :: proc(snap: ^Render_Snapshot, selected: []bool) -> (bounds: BBox_f64, found: bool) {
	bounds = snap.fit_bounds
	for b, i in snap.body_fit {
		if !b.valid || i >= len(selected) || !selected[i] { continue }
		bounds = found ? bbox_union(bounds, b.fit) : b.fit
		found = true
	}
	return
}

// A damaged index can still be in range. Mixing owners applies different
// poses to one triangle and can even make hidden parts appear in a view.
// Keep shared model bytes intact and only allocate for damaged meshes.
snapshot_check_mesh :: proc(snap: ^Render_Snapshot) {
	m := &snap.model
	indices := m.mesh_indices
	faces := m.faces
	written := 0
	filtering := false
	for f,fi in faces {
		src := indices[f.mesh_index_start:][:f.mesh_index_count]
		start := written
		for i := 0; i < len(src); i += 3 {
			tri := src[i:][:3]
			valid := true
			for k in tri {
				v := &m.mesh_verts[k]
				if v.face_id != u32(fi) || v.body_id != f.body_id || int(v.body_id) >= len(m.bodies) {
					valid = false
					break
				}
			}
			if !filtering && (!valid || int(f.mesh_index_start)+i != written) {
				alloc := arena_allocator(&snap.arena)
				m.faces = slice.clone(faces,alloc)
				m.mesh_indices = make([]u32,len(indices),alloc)
				copy(m.mesh_indices[:written],indices[:written])
				filtering = true
			}
			if !valid { continue }
			if filtering { copy(m.mesh_indices[written:][:3],tri) }
			written += 3
		}
		if filtering {
			m.faces[fi].mesh_index_start = u32(start)
			m.faces[fi].mesh_index_count = u32(written-start)
		}
	}
	if written < len(indices) {
		log_warn("Discarded %d invalid display mesh indices",len(indices)-written)
		m.mesh_indices = m.mesh_indices[:written]
	}
}

spmd_analyze_components_job :: proc(snap: ^Render_Snapshot) {
	if snap == nil { return }
	bodies := snap.model.bodies
	if lane_idx() == 0 {
		snapshot_check_mesh(snap)
		snap.body_fit = make(type_of(snap.body_fit), len(bodies), arena_allocator(&snap.arena))
	}
	lane_sync()
	first, end := lane_range(len(bodies))
	for bi in first ..< end {
		if bodies[bi].flags & BRP0_BODY_FLAG_FLAT_ONLY != 0 { continue }
		fit, full, ok := brep_body_fit(&snap.model, bodies[bi])
		snap.body_fit[bi] = {fit, full, ok}
	}
	lane_sync()
	if lane_idx() == 0 {
		found := false
		for b in snap.body_fit {
			if !b.valid { continue }
			if !found {
				snap.fit_bounds, snap.full_bounds = b.fit, b.full
				found = true
			} else {
				snap.fit_bounds = bbox_union(snap.fit_bounds, b.fit)
				snap.full_bounds = bbox_union(snap.full_bounds, b.full)
			}
		}
	}
	lane_sync()
	n := len(snap.model.components)
	if n == 0 {
		if lane_idx() == 0 {
			snap.comp_analysis = nil
		}
		lane_sync()
		return
	}
	if lane_idx() == 0 {
		snap.comp_analysis = make([]Component_Analysis, n, arena_allocator(&snap.arena))
	}
	lane_sync()

	s, e := lane_range(n)
	for ci in s ..< e {
		snap.comp_analysis[ci] = brep_analyze_component(&snap.model, ci)
		if lc := lane_ctx(); lc != nil && lc.pool != nil {
			free_all(context.temp_allocator)
		}
	}
	lane_sync()
}

spmd_prepare_snapshot_job :: proc(user_data: rawptr) {
	pd := cast(^Snapshot_Prep_Job_Data)user_data
	if pd == nil || pd.snap == nil { return }
	spmd_analyze_components_job(pd.snap)
	if lane_idx() == 0 {
		pd.tess_jd = Tessellate_Job_Data{snapshot = pd.snap}
	}
	lane_sync()
	spmd_tessellate_edges_job(&pd.tess_jd)
}

snapshot_create_from_bytes :: proc(
	raw_input: []u8,
	generation: u64,
	source_label: string,
	pool: ^Worker_Pool = nil,
	allocator := context.allocator,
	borrow := false,
) -> (snap: ^Render_Snapshot, err: BRP0_Load_Error) {
	snap, err = snapshot_alloc_raw_only(raw_input, generation, source_label, allocator, borrow)
	if err != .None { return nil, err }

	pd := Snapshot_Prep_Job_Data{snap = snap}
	if pool != nil && pool.lane_count > 1 && worker_pool_active_job(pool) == .None {
		worker_pool_dispatch_and_wait(pool, Job_Request{
			kind      = .Tessellate_Model,
			proc_fn   = spmd_prepare_snapshot_job,
			user_data = &pd,
		})
	} else {
		lane_run_inline(spmd_prepare_snapshot_job, &pd)
	}

	return snap, .None
}

snapshot_destroy :: proc(snap: ^Render_Snapshot, allocator := context.allocator) {
	if snap == nil {
		return
	}
	arena_destroy(&snap.arena)
	free(snap, allocator)
}

// --- Exact 2D SVG Export (Y-down flip, exact sweep-flag inversion, exact cardinal viewBox) ---

export_face_svg :: proc(
	model: ^BRP0_Model,
	face_id: u32,
	allocator := context.temp_allocator,
) -> (svg: string, err: Project_Error) {
	proj := project_planar_face(model, face_id, context.temp_allocator) or_return

	w := proj.bbox.max.x - proj.bbox.min.x
	h := proj.bbox.max.y - proj.bbox.min.y
	if w <= 0 {
		w = 1.0
	}
	if h <= 0 {
		h = 1.0
	}

	sx :: proc(p: Vec2_f64, b: BBox2_f64) -> f64 {
		return p.x - b.min.x
	}
	sy :: proc(p: Vec2_f64, b: BBox2_f64) -> f64 {
		return b.max.y - p.y
	}

	sb := strings.builder_make(allocator)
	fmt.sbprintf(
		&sb,
		"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" +
		"<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"%.6fmm\" height=\"%.6fmm\" viewBox=\"0 0 %.6f %.6f\">\n" +
		"  <g fill=\"none\" stroke=\"#000000\" stroke-width=\"0.2\" stroke-linecap=\"round\" stroke-linejoin=\"round\">\n",
		w, h, w, h,
	)

	for lp in proj.loops {
		if len(lp.segments) == 0 {
			continue
		}
		if len(lp.segments) == 1 && lp.segments[0].kind == .Circle {
			seg := lp.segments[0]
			cx := sx(seg.center, proj.bbox)
			cy := sy(seg.center, proj.bbox)
			// Emit circle as exact two-arc closed path (preserving sweep-flag inversion)
			sweep := seg.is_ccw ? 0 : 1
			fmt.sbprintf(
				&sb,
				"    <path data-loop=\"%s\" d=\"M %.6f %.6f A %.6f %.6f 0 1 %d %.6f %.6f A %.6f %.6f 0 1 %d %.6f %.6f Z\" />\n",
				lp.is_outer ? "outer" : "inner",
				cx + seg.radius, cy,
				seg.radius, seg.radius, sweep, cx - seg.radius, cy,
				seg.radius, seg.radius, sweep, cx + seg.radius, cy,
			)
			continue
		}

		fmt.sbprintf(&sb, "    <path data-loop=\"%s\" d=\"", lp.is_outer ? "outer" : "inner")
		started := false
		cur_pt: Vec2_f64
		for seg in lp.segments {
			switch seg.kind {
			case .Line:
				p0 := Vec2_f64{sx(seg.p0, proj.bbox), sy(seg.p0, proj.bbox)}
				p1 := Vec2_f64{sx(seg.p1, proj.bbox), sy(seg.p1, proj.bbox)}
				if !started || math.hypot(p0.x - cur_pt.x, p0.y - cur_pt.y) > 1e-2 {
					fmt.sbprintf(&sb, "M %.6f %.6f ", p0.x, p0.y)
					started = true
				}
				fmt.sbprintf(&sb, "L %.6f %.6f ", p1.x, p1.y)
				cur_pt = p1
			case .Arc:
				p0 := Vec2_f64{sx(seg.p0, proj.bbox), sy(seg.p0, proj.bbox)}
				p1 := Vec2_f64{sx(seg.p1, proj.bbox), sy(seg.p1, proj.bbox)}
				if !started || math.hypot(p0.x - cur_pt.x, p0.y - cur_pt.y) > 1e-2 {
					fmt.sbprintf(&sb, "M %.6f %.6f ", p0.x, p0.y)
					started = true
				}
				// SVG Y-down sweep-flag inversion: CCW in Y-up -> sweep-flag = 0
				sweep_flag := seg.is_ccw ? 0 : 1
				delta := seg.is_ccw ? normalize_angle_2pi(seg.end_angle - seg.start_angle) : normalize_angle_2pi(seg.start_angle - seg.end_angle)
				large_arc := delta > math.PI ? 1 : 0
				fmt.sbprintf(
					&sb,
					"A %.6f %.6f 0 %d %d %.6f %.6f ",
					seg.radius, seg.radius, large_arc, sweep_flag,
					p1.x, p1.y,
				)
				cur_pt = p1
			case .Circle:
				cx := sx(seg.center, proj.bbox)
				cy := sy(seg.center, proj.bbox)
				sweep := seg.is_ccw ? 0 : 1
				fmt.sbprintf(
					&sb,
					"M %.6f %.6f A %.6f %.6f 0 1 %d %.6f %.6f A %.6f %.6f 0 1 %d %.6f %.6f ",
					cx + seg.radius, cy,
					seg.radius, seg.radius, sweep, cx - seg.radius, cy,
					seg.radius, seg.radius, sweep, cx + seg.radius, cy,
				)
				cur_pt = {cx + seg.radius, cy}
				started = true
			case .Polyline:
				if (seg.c1 != Vec2_f64{} && seg.c2 != Vec2_f64{}) {
					c := Vec2_f64{sx(seg.center, proj.bbox), sy(seg.center, proj.bbox)}
					cur_pt = svg_ellipse_path(&sb, c, {seg.c1.x, -seg.c1.y}, {seg.c2.x, -seg.c2.y})
					started = true
					continue
				}
				for pt, idx in seg.points {
					mp := Vec2_f64{sx(pt, proj.bbox), sy(pt, proj.bbox)}
					if idx == 0 {
						if !started || math.hypot(mp.x - cur_pt.x, mp.y - cur_pt.y) > 1e-2 {
							fmt.sbprintf(&sb, "M %.6f %.6f ", mp.x, mp.y)
							started = true
						}
					} else {
						fmt.sbprintf(&sb, "L %.6f %.6f ", mp.x, mp.y)
					}
					cur_pt = mp
				}
			case .Cubic_Bezier:
				p0 := Vec2_f64{sx(seg.p0, proj.bbox), sy(seg.p0, proj.bbox)}
				c1 := Vec2_f64{sx(seg.c1, proj.bbox), sy(seg.c1, proj.bbox)}
				c2 := Vec2_f64{sx(seg.c2, proj.bbox), sy(seg.c2, proj.bbox)}
				p1 := Vec2_f64{sx(seg.p1, proj.bbox), sy(seg.p1, proj.bbox)}
				if !started || math.hypot(p0.x - cur_pt.x, p0.y - cur_pt.y) > 1e-2 {
					fmt.sbprintf(&sb, "M %.6f %.6f ", p0.x, p0.y)
					started = true
				}
				fmt.sbprintf(&sb, "C %.6f %.6f %.6f %.6f %.6f %.6f ", c1.x, c1.y, c2.x, c2.y, p1.x, p1.y)
				cur_pt = p1
			}
		}
		fmt.sbprint(&sb, "Z\" />\n")
	}

	fmt.sbprint(&sb, "  </g>\n</svg>\n")
	return strings.to_string(sb), .None
}

// --- Exact 2D DXF R12 ASCII Export (CCW-only ARC 50/51 ordering) ---

export_face_dxf :: proc(
	model: ^BRP0_Model,
	face_id: u32,
	allocator := context.temp_allocator,
) -> (dxf: string, err: Project_Error) {
	proj := project_planar_face(model, face_id, context.temp_allocator) or_return

	sb := strings.builder_make(allocator)
	fmt.sbprint(&sb,
		"0\nSECTION\n2\nHEADER\n" +
		"9\n$ACADVER\n1\nAC1009\n" +
		"9\n$INSUNITS\n70\n4\n" +
		"0\nENDSEC\n" +
		"0\nSECTION\n2\nENTITIES\n",
	)

	RAD_TO_DEG :: 180.0 / math.PI

	for lp in proj.loops {
		layer := lp.is_outer ? "OUTER" : "INNER"
		for seg in lp.segments {
			switch seg.kind {
			case .Line:
				fmt.sbprintf(&sb,
					"0\nLINE\n8\n%s\n10\n%.6f\n20\n%.6f\n30\n0.0\n11\n%.6f\n21\n%.6f\n31\n0.0\n",
					layer, seg.p0.x, seg.p0.y, seg.p1.x, seg.p1.y,
				)
			case .Circle:
				fmt.sbprintf(&sb,
					"0\nCIRCLE\n8\n%s\n10\n%.6f\n20\n%.6f\n30\n0.0\n40\n%.6f\n",
					layer, seg.center.x, seg.center.y, seg.radius,
				)
			case .Arc:
				// DXF R12 ARC is strictly CCW from group 50 (start_deg) to group 51 (end_deg).
				// If the projected coedge sweeps CW, swap start & end angles!
				a_start := seg.is_ccw ? seg.start_angle : seg.end_angle
				a_end := seg.is_ccw ? seg.end_angle : seg.start_angle
				deg_start := normalize_angle_2pi(a_start) * RAD_TO_DEG
				deg_end := normalize_angle_2pi(a_end) * RAD_TO_DEG
				fmt.sbprintf(&sb,
					"0\nARC\n8\n%s\n10\n%.6f\n20\n%.6f\n30\n0.0\n40\n%.6f\n50\n%.6f\n51\n%.6f\n",
					layer, seg.center.x, seg.center.y, seg.radius, deg_start, deg_end,
				)
			case .Polyline:
				fmt.sbprintf(&sb, "0\nPOLYLINE\n8\n%s\n66\n1\n70\n0\n", layer)
				for pt in seg.points {
					fmt.sbprintf(&sb, "0\nVERTEX\n8\n%s\n10\n%.6f\n20\n%.6f\n30\n0.0\n", layer, pt.x, pt.y)
				}
				fmt.sbprint(&sb, "0\nSEQEND\n")
			case .Cubic_Bezier:
				pts := make([dynamic]Vec2_f64, 0, 16, context.temp_allocator)
				append(&pts, seg.p0)
				cubic_bezier_flatten(seg.p0, seg.c1, seg.c2, seg.p1, NURBS_CHORD_TOL_MM, &pts)
				fmt.sbprintf(&sb, "0\nPOLYLINE\n8\n%s\n66\n1\n70\n0\n", layer)
				for pt in pts {
					fmt.sbprintf(&sb, "0\nVERTEX\n8\n%s\n10\n%.6f\n20\n%.6f\n30\n0.0\n", layer, pt.x, pt.y)
				}
				fmt.sbprint(&sb, "0\nSEQEND\n")
			}
		}
	}

	fmt.sbprint(&sb, "0\nENDSEC\n0\nEOF\n")
	return strings.to_string(sb), .None
}

// --- Procedural Sample Generator (Planar Plate with Filleted Corner Arc + Central Circular Hole) ---

brep_add_quad_mesh :: proc(
	b: ^BRP0_Builder,
	p0, p1, p2, p3: Vec3_f64,
	normal: Vec3_f64,
	face_id: u32,
	body_id: u32,
) {
	base := u32(len(b.mesh_verts))
	n32 := [3]f32{f32(normal.x), f32(normal.y), f32(normal.z)}
	pts := [4]Vec3_f64{p0, p1, p2, p3}
	for pt in pts {
		append(&b.mesh_verts, BRP0_Mesh_Vertex{
			pos     = {f32(pt.x), f32(pt.y), f32(pt.z)},
			normal  = n32,
			face_id = face_id,
			body_id = body_id,
		})
	}
	append(&b.mesh_indices, base + 0, base + 1, base + 2, base + 0, base + 2, base + 3)
}

brep_build_sample_plate :: proc(
	width_mm: f64 = 120.0,
	height_mm: f64 = 80.0,
	thickness_mm: f64 = 18.0,
	hole_radius_mm: f64 = 14.0,
	corner_fillet_mm: f64 = 15.0,
	allocator := context.allocator,
) -> []u8 {
	b: BRP0_Builder
	brep_builder_init(&b, context.temp_allocator)

	w := width_mm
	h := height_mm
	t := thickness_mm
	r := clamp_f64(corner_fillet_mm, 2.0, min(w, h) * 0.35)
	hr := clamp_f64(hole_radius_mm, 2.0, min(w, h) * 0.25)
	hc := Vec2_f64{w * 0.5, h * 0.5}

	// Top face outer profile (CCW around +Z):
	// (0,0) -> (w - r, 0) -> Arc around (w - r, r) from -pi/2 to 0 -> (w, h) -> (0, h) -> (0, 0)
	top_e0 := u32(len(b.edges))
	append(&b.edges, BRP0_Edge{p0 = {0, 0, t}, p1 = {w - r, 0, t}, curve_type = u32(Curve_Type.Line)})
	top_e1 := u32(len(b.edges))
	append(&b.edges, BRP0_Edge{
		p0          = {w - r, r, t},
		p1          = {0, 0, 1},
		p2          = {1, 0, 0},
		radius      = r,
		start_angle = -0.5 * math.PI,
		end_angle   = 0.0,
		curve_type  = u32(Curve_Type.Arc),
	})
	top_e2 := u32(len(b.edges))
	append(&b.edges, BRP0_Edge{p0 = {w, r, t}, p1 = {w, h, t}, curve_type = u32(Curve_Type.Line)})
	top_e3 := u32(len(b.edges))
	append(&b.edges, BRP0_Edge{p0 = {w, h, t}, p1 = {0, h, t}, curve_type = u32(Curve_Type.Line)})
	top_e4 := u32(len(b.edges))
	append(&b.edges, BRP0_Edge{p0 = {0, h, t}, p1 = {0, 0, t}, curve_type = u32(Curve_Type.Line)})
	// Central circular hole on top face (inner loop, CW via is_opposed_to_edge = 1)
	top_hole := u32(len(b.edges))
	append(&b.edges, BRP0_Edge{
		p0         = {hc.x, hc.y, t},
		p1         = {0, 0, 1},
		radius     = hr,
		curve_type = u32(Curve_Type.Circle),
	})

	// Bottom face edges (z = 0)
	bot_e0 := u32(len(b.edges))
	append(&b.edges, BRP0_Edge{p0 = {0, 0, 0}, p1 = {w - r, 0, 0}, curve_type = u32(Curve_Type.Line)})
	bot_e1 := u32(len(b.edges))
	append(&b.edges, BRP0_Edge{
		p0          = {w - r, r, 0},
		p1          = {0, 0, 1},
		p2          = {1, 0, 0},
		radius      = r,
		start_angle = -0.5 * math.PI,
		end_angle   = 0.0,
		curve_type  = u32(Curve_Type.Arc),
	})
	bot_e2 := u32(len(b.edges))
	append(&b.edges, BRP0_Edge{p0 = {w, r, 0}, p1 = {w, h, 0}, curve_type = u32(Curve_Type.Line)})
	bot_e3 := u32(len(b.edges))
	append(&b.edges, BRP0_Edge{p0 = {w, h, 0}, p1 = {0, h, 0}, curve_type = u32(Curve_Type.Line)})
	bot_e4 := u32(len(b.edges))
	append(&b.edges, BRP0_Edge{p0 = {0, h, 0}, p1 = {0, 0, 0}, curve_type = u32(Curve_Type.Line)})
	bot_hole := u32(len(b.edges))
	append(&b.edges, BRP0_Edge{
		p0         = {hc.x, hc.y, 0},
		p1         = {0, 0, 1},
		radius     = hr,
		curve_type = u32(Curve_Type.Circle),
	})

	// Vertical pillar edges
	v_e0 := u32(len(b.edges))
	append(&b.edges, BRP0_Edge{p0 = {0, 0, 0}, p1 = {0, 0, t}, curve_type = u32(Curve_Type.Line)})
	v_e1 := u32(len(b.edges))
	append(&b.edges, BRP0_Edge{p0 = {w - r, 0, 0}, p1 = {w - r, 0, t}, curve_type = u32(Curve_Type.Line)})
	v_e2 := u32(len(b.edges))
	append(&b.edges, BRP0_Edge{p0 = {w, r, 0}, p1 = {w, r, t}, curve_type = u32(Curve_Type.Line)})
	v_e3 := u32(len(b.edges))
	append(&b.edges, BRP0_Edge{p0 = {w, h, 0}, p1 = {w, h, t}, curve_type = u32(Curve_Type.Line)})
	v_e4 := u32(len(b.edges))
	append(&b.edges, BRP0_Edge{p0 = {0, h, 0}, p1 = {0, h, t}, curve_type = u32(Curve_Type.Line)})

	// Build exact perimeter polyline matching outer analytic edges (4 corners + fillet arc samples)
	N_FILLET :: 12
	perim_pts := make([dynamic]Vec2_f64, 0, 64, context.temp_allocator)
	append(&perim_pts, Vec2_f64{0, 0})
	// Subdivide bottom edge (0,0) -> (w-r, 0)
	for i in 1 ..< 6 {
		append(&perim_pts, Vec2_f64{(w - r) * f64(i) / 6.0, 0})
	}
	// Exact fillet arc vertices around (w-r, r) from -pi/2 to 0
	for i in 0 ..= N_FILLET {
		a := -0.5 * math.PI + 0.5 * math.PI * f64(i) / f64(N_FILLET)
		append(&perim_pts, Vec2_f64{w - r + r * math.cos(a), r + r * math.sin(a)})
	}
	// Right edge (w, r) -> (w, h)
	for i in 1 ..< 6 {
		append(&perim_pts, Vec2_f64{w, r + (h - r) * f64(i) / 6.0})
	}
	append(&perim_pts, Vec2_f64{w, h})
	// Top edge (w, h) -> (0, h)
	for i in 1 ..< 8 {
		append(&perim_pts, Vec2_f64{w * (1.0 - f64(i) / 8.0), h})
	}
	append(&perim_pts, Vec2_f64{0, h})
	// Left edge (0, h) -> (0, 0)
	for i in 1 ..< 6 {
		append(&perim_pts, Vec2_f64{0, h * (1.0 - f64(i) / 6.0)})
	}

	N_RING := len(perim_pts)
	ring_outer := perim_pts[:]
	ring_inner := make([]Vec2_f64, N_RING, context.temp_allocator)
	for i in 0 ..< N_RING {
		ang := math.atan2(ring_outer[i].y - hc.y, ring_outer[i].x - hc.x)
		ring_inner[i] = Vec2_f64{hc.x + hr * math.cos(ang), hc.y + hr * math.sin(ang)}
	}

	// Face 0: Top planar face (+Z)
	face0_idx_start := u32(len(b.mesh_indices))
	for i in 0 ..< N_RING {
		ni := (i + 1) % N_RING
		p0 := Vec3_f64{ring_inner[i].x, ring_inner[i].y, t}
		p1 := Vec3_f64{ring_outer[i].x, ring_outer[i].y, t}
		p2 := Vec3_f64{ring_outer[ni].x, ring_outer[ni].y, t}
		p3 := Vec3_f64{ring_inner[ni].x, ring_inner[ni].y, t}
		brep_add_quad_mesh(&b, p0, p1, p2, p3, {0, 0, 1}, 0, 0)
	}
	face0_idx_count := u32(len(b.mesh_indices)) - face0_idx_start

	f0_loop_start := u32(len(b.loops))
	lp0_id := u32(len(b.loops))
	lp0_ce_start := u32(len(b.coedges))
	append(&b.coedges,
		BRP0_CoEdge{edge_id = top_e0, loop_id = lp0_id, is_opposed_to_edge = 0},
		BRP0_CoEdge{edge_id = top_e1, loop_id = lp0_id, is_opposed_to_edge = 0},
		BRP0_CoEdge{edge_id = top_e2, loop_id = lp0_id, is_opposed_to_edge = 0},
		BRP0_CoEdge{edge_id = top_e3, loop_id = lp0_id, is_opposed_to_edge = 0},
		BRP0_CoEdge{edge_id = top_e4, loop_id = lp0_id, is_opposed_to_edge = 0},
	)
	append(&b.loops, BRP0_Loop{face_id = 0, coedge_start = lp0_ce_start, coedge_count = 5, is_outer = 1})

	lp1_id := u32(len(b.loops))
	lp1_ce_start := u32(len(b.coedges))
	append(&b.coedges, BRP0_CoEdge{edge_id = top_hole, loop_id = lp1_id, is_opposed_to_edge = 1})
	append(&b.loops, BRP0_Loop{face_id = 0, coedge_start = lp1_ce_start, coedge_count = 1, is_outer = 0})

	top_area := w * h - (1.0 - 0.25 * math.PI) * r * r - math.PI * hr * hr
	append(&b.faces, BRP0_Face{
		origin           = {0, 0, t},
		normal           = {0, 0, 1},
		u_axis           = {1, 0, 0},
		v_axis           = {0, 1, 0},
		area             = top_area,
		body_id          = 0,
		loop_start       = f0_loop_start,
		loop_count       = 2,
		surface_type     = u32(Surface_Type.Plane),
		mesh_index_start = face0_idx_start,
		mesh_index_count = face0_idx_count,
	})

	// Face 1: Bottom planar face (-Z)
	face1_idx_start := u32(len(b.mesh_indices))
	for i in 0 ..< N_RING {
		ni := (i + 1) % N_RING
		p0 := Vec3_f64{ring_inner[ni].x, ring_inner[ni].y, 0}
		p1 := Vec3_f64{ring_outer[ni].x, ring_outer[ni].y, 0}
		p2 := Vec3_f64{ring_outer[i].x, ring_outer[i].y, 0}
		p3 := Vec3_f64{ring_inner[i].x, ring_inner[i].y, 0}
		brep_add_quad_mesh(&b, p0, p1, p2, p3, {0, 0, -1}, 1, 0)
	}
	face1_idx_count := u32(len(b.mesh_indices)) - face1_idx_start

	f1_loop_start := u32(len(b.loops))
	lp2_id := u32(len(b.loops))
	lp2_ce_start := u32(len(b.coedges))
	append(&b.coedges,
		BRP0_CoEdge{edge_id = bot_e4, loop_id = lp2_id, is_opposed_to_edge = 1},
		BRP0_CoEdge{edge_id = bot_e3, loop_id = lp2_id, is_opposed_to_edge = 1},
		BRP0_CoEdge{edge_id = bot_e2, loop_id = lp2_id, is_opposed_to_edge = 1},
		BRP0_CoEdge{edge_id = bot_e1, loop_id = lp2_id, is_opposed_to_edge = 1},
		BRP0_CoEdge{edge_id = bot_e0, loop_id = lp2_id, is_opposed_to_edge = 1},
	)
	append(&b.loops, BRP0_Loop{face_id = 1, coedge_start = lp2_ce_start, coedge_count = 5, is_outer = 1})

	lp3_id := u32(len(b.loops))
	lp3_ce_start := u32(len(b.coedges))
	append(&b.coedges, BRP0_CoEdge{edge_id = bot_hole, loop_id = lp3_id, is_opposed_to_edge = 0})
	append(&b.loops, BRP0_Loop{face_id = 1, coedge_start = lp3_ce_start, coedge_count = 1, is_outer = 0})

	append(&b.faces, BRP0_Face{
		origin           = {0, 0, 0},
		normal           = {0, 0, -1},
		u_axis           = {1, 0, 0},
		v_axis           = {0, -1, 0},
		area             = top_area,
		body_id          = 0,
		loop_start       = f1_loop_start,
		loop_count       = 2,
		surface_type     = u32(Surface_Type.Plane),
		mesh_index_start = face1_idx_start,
		mesh_index_count = face1_idx_count,
	})

	// Helper for planar rectangular side faces
	add_side_plane :: proc(
		b: ^BRP0_Builder,
		p0, p1, p2, p3: Vec3_f64,
		normal, u_axis: Vec3_f64,
		e_bot, e_right, e_top, e_left: u32,
	) {
		fid := u32(len(b.faces))
		idx_start := u32(len(b.mesh_indices))
		brep_add_quad_mesh(b, p0, p1, p2, p3, normal, fid, 0)
		idx_count := u32(len(b.mesh_indices)) - idx_start
		lstart := u32(len(b.loops))
		lid := lstart
		cstart := u32(len(b.coedges))
		append(&b.coedges,
			BRP0_CoEdge{edge_id = e_bot, loop_id = lid, is_opposed_to_edge = 0},
			BRP0_CoEdge{edge_id = e_right, loop_id = lid, is_opposed_to_edge = 0},
			BRP0_CoEdge{edge_id = e_top, loop_id = lid, is_opposed_to_edge = 1},
			BRP0_CoEdge{edge_id = e_left, loop_id = lid, is_opposed_to_edge = 1},
		)
		append(&b.loops, BRP0_Loop{face_id = fid, coedge_start = cstart, coedge_count = 4, is_outer = 1})
		area := length64(p1 - p0) * length64(p3 - p0)
		append(&b.faces, BRP0_Face{
			origin           = p0,
			normal           = normal,
			u_axis           = u_axis,
			v_axis           = cross64(normal, u_axis),
			area             = area,
			body_id          = 0,
			loop_start       = lstart,
			loop_count       = 1,
			surface_type     = u32(Surface_Type.Plane),
			mesh_index_start = idx_start,
			mesh_index_count = idx_count,
		})
	}

	// Face 2: Front (-Y)
	add_side_plane(&b, {0, 0, 0}, {w - r, 0, 0}, {w - r, 0, t}, {0, 0, t}, {0, -1, 0}, {1, 0, 0}, bot_e0, v_e1, top_e0, v_e0)
	// Face 3: Right (+X)
	add_side_plane(&b, {w, r, 0}, {w, h, 0}, {w, h, t}, {w, r, t}, {1, 0, 0}, {0, 1, 0}, bot_e2, v_e3, top_e2, v_e2)
	// Face 4: Back (+Y)
	add_side_plane(&b, {w, h, 0}, {0, h, 0}, {0, h, t}, {w, h, t}, {0, 1, 0}, {-1, 0, 0}, bot_e3, v_e4, top_e3, v_e3)
	// Face 5: Left (-X)
	add_side_plane(&b, {0, h, 0}, {0, 0, 0}, {0, 0, t}, {0, h, t}, {-1, 0, 0}, {0, -1, 0}, bot_e4, v_e0, top_e4, v_e4)

	// Face 6: Cylindrical corner fillet
	fillet_fid := u32(len(b.faces))
	fillet_idx_start := u32(len(b.mesh_indices))
	for i in 0 ..< N_FILLET {
		a0 := -0.5 * math.PI + 0.5 * math.PI * f64(i) / f64(N_FILLET)
		a1 := -0.5 * math.PI + 0.5 * math.PI * f64(i + 1) / f64(N_FILLET)
		am := 0.5 * (a0 + a1)
		nrm := Vec3_f64{math.cos(am), math.sin(am), 0}
		q0 := Vec3_f64{w - r + r * math.cos(a0), r + r * math.sin(a0), 0}
		q1 := Vec3_f64{w - r + r * math.cos(a1), r + r * math.sin(a1), 0}
		q2 := Vec3_f64{q1.x, q1.y, t}
		q3 := Vec3_f64{q0.x, q0.y, t}
		brep_add_quad_mesh(&b, q0, q1, q2, q3, nrm, fillet_fid, 0)
	}
	fillet_idx_count := u32(len(b.mesh_indices)) - fillet_idx_start
	append(&b.faces, BRP0_Face{
		origin           = {w - r, r, 0},
		normal           = {0, 0, 1},
		u_axis           = {1, 0, 0},
		v_axis           = {0, 1, 0},
		area             = 0.5 * math.PI * r * t,
		body_id          = 0,
		loop_start       = 0,
		loop_count       = 0,
		surface_type     = u32(Surface_Type.Cylinder),
		mesh_index_start = fillet_idx_start,
		mesh_index_count = fillet_idx_count,
	})

	// Face 7: Cylindrical bore (inner hole wall)
	bore_fid := u32(len(b.faces))
	bore_idx_start := u32(len(b.mesh_indices))
	for i in 0 ..< N_RING {
		ni := (i + 1) % N_RING
		p0_2 := ring_inner[ni]
		p1_2 := ring_inner[i]
		mid_dir := Vec2_f64{0.5 * (p0_2.x + p1_2.x) - hc.x, 0.5 * (p0_2.y + p1_2.y) - hc.y}
		nrm, _ := normalize64({-mid_dir.x, -mid_dir.y, 0})
		q0 := Vec3_f64{p0_2.x, p0_2.y, 0}
		q1 := Vec3_f64{p1_2.x, p1_2.y, 0}
		q2 := Vec3_f64{q1.x, q1.y, t}
		q3 := Vec3_f64{q0.x, q0.y, t}
		brep_add_quad_mesh(&b, q0, q1, q2, q3, nrm, bore_fid, 0)
	}
	bore_idx_count := u32(len(b.mesh_indices)) - bore_idx_start
	append(&b.faces, BRP0_Face{
		origin           = {hc.x, hc.y, 0},
		normal           = {0, 0, 1},
		u_axis           = {1, 0, 0},
		v_axis           = {0, 1, 0},
		area             = 2.0 * math.PI * hr * t,
		body_id          = 0,
		loop_start       = 0,
		loop_count       = 0,
		surface_type     = u32(Surface_Type.Cylinder),
		mesh_index_start = bore_idx_start,
		mesh_index_count = bore_idx_count,
	})

	name_off, name_len := brep_builder_add_string(&b, "PlyPlate_120x80")
	tok_off, tok_len := brep_builder_add_string(&b, "sample:PlyPlate_120x80")
	append(&b.components, BRP0_Component{
		token_offset     = tok_off,
		token_len        = tok_len,
		name_offset      = name_off,
		name_len         = name_len,
		flat_body_id     = 0,
		score_body_start = 0,
		score_body_count = 0,
		visible_qty      = 1,
		flags            = BRP0_COMP_FLAG_LEAF,
	})
	append(&b.nodes, BRP0_Node{
		parent_node     = max(u32),
		component_idx   = 0,
		display_body_id = 0,
		name_offset     = name_off,
		name_len        = name_len,
		depth           = 0,
		flags           = BRP0_NODE_FLAG_LEAF,
	})
	append(&b.bodies, BRP0_Body{
		bbox_min      = {0, 0, 0},
		bbox_max      = {w, h, t},
		face_start    = 0,
		face_count    = u32(len(b.faces)),
		name_offset   = name_off,
		name_len      = name_len,
		body_id       = 0,
		component_idx = 0,
		node_idx      = 0,
		flags         = BRP0_BODY_FLAG_SOLID,
	})

	return brep_builder_serialize(&b, allocator)
}

// --- 2.5D Prismatic/Planar Thickness Offset ---
// Translates a selected planar face (and all geometry coplanar with it) along its outward normal.

brep_apply_thickness_offset :: proc(
	model: ^BRP0_Model,
	face_id: u32,
	delta_mm: f64,
	allocator := context.allocator,
) -> (out_raw: []u8, ok: bool) {
	if int(face_id) >= len(model.faces) {
		return nil, false
	}
	target_face := model.faces[face_id]
	if Surface_Type(target_face.surface_type) != .Plane {
		return nil, false
	}
	n, ok_n := normalize64(target_face.normal)
	if !ok_n {
		return nil, false
	}

	shift := n * delta_mm
	plane_d := dot64(target_face.origin, n)
	tol := 1e-2

	// Copy raw buffer into a new 8-byte aligned buffer and update in-place
	raw, aerr := mem.alloc_bytes(len(model.raw), 8, allocator)
	if aerr != .None {
		return nil, false
	}
	mem.copy(raw_data(raw), raw_data(model.raw), len(model.raw))

	nm, lerr := brep_load_from_bytes(raw)
	if lerr != .None {
		delete(raw, allocator)
		return nil, false
	}

	on_plane :: proc(p: Vec3_f64, n: Vec3_f64, plane_d: f64, tol: f64) -> bool {
		return math.abs(dot64(p, n) - plane_d) <= tol
	}

	// Shift target face origin (and any coplanar face with matching normal)
	for &f in nm.faces {
		if Surface_Type(f.surface_type) == .Plane && on_plane(f.origin, n, plane_d, tol) {
			if math.abs(dot64(f.normal, n)) > 0.999 {
				f.origin += shift
			}
		}
	}

	// Shift analytic edge geometry lying on the offset plane
	for &e in nm.edges {
		switch Curve_Type(e.curve_type) {
		case .Line:
			if on_plane(e.p0, n, plane_d, tol) {
				e.p0 += shift
			}
			if on_plane(e.p1, n, plane_d, tol) {
				e.p1 += shift
			}
		case .Arc, .Circle, .Ellipse:
			if on_plane(e.p0, n, plane_d, tol) {
				e.p0 += shift
			}
		case .Nurbs:
			for ci in e.nurbs_ctrl_start ..< e.nurbs_ctrl_start + e.nurbs_ctrl_count {
				if on_plane(nm.nurbs_ctrls[ci].pos, n, plane_d, tol) {
					nm.nurbs_ctrls[ci].pos += shift
				}
			}
		}
	}

	// Shift display mesh vertices on that plane
	for &v in nm.mesh_verts {
		p := Vec3_f64{f64(v.pos.x), f64(v.pos.y), f64(v.pos.z)}
		if on_plane(p, n, plane_d, tol) {
			p += shift
			v.pos = {f32(p.x), f32(p.y), f32(p.z)}
		}
	}

	// Recompute body bounding boxes from updated mesh vertices
	for &body in nm.bodies {
		init := false
		for v in nm.mesh_verts {
			if v.body_id != body.body_id {
				continue
			}
			p := Vec3_f64{f64(v.pos.x), f64(v.pos.y), f64(v.pos.z)}
			if !init {
				body.bbox_min = p
				body.bbox_max = p
				init = true
			} else {
				for k in 0 ..< 3 {
					if p[k] < body.bbox_min[k] {
						body.bbox_min[k] = p[k]
					}
					if p[k] > body.bbox_max[k] {
						body.bbox_max[k] = p[k]
					}
				}
			}
		}
	}

	return raw, true
}

// --- Multi-Body Unarranged Assembly Sample & Revision Pairs ---

brep_append_plate_geom_only :: proc(
	b: ^BRP0_Builder,
	name: string,
	origin: Vec3_f64,
	w, h, t: f64,
	hole_r: f64,
	hole_offset: Vec2_f64,
	fillet_r: f64,
	comp_idx: u32,
	node_idx: u32,
	flags: u32,
) -> u32 {
	body_id := u32(len(b.bodies))
	face_start := u32(len(b.faces))
	ox, oy, oz := origin.x, origin.y, origin.z
	r := clamp_f64(fillet_r, 2.0, min(w, h) * 0.35)
	hr := clamp_f64(hole_r, 0.0, min(w, h) * 0.25)
	has_hole := hr >= 1.5
	hc := Vec2_f64{ox + w * 0.5 + hole_offset.x, oy + h * 0.5 + hole_offset.y}

	// Top face edges (z = oz + t)
	top_e0 := u32(len(b.edges))
	append(&b.edges, BRP0_Edge{p0 = {ox, oy, oz + t}, p1 = {ox + w - r, oy, oz + t}, curve_type = u32(Curve_Type.Line)})
	top_e1 := u32(len(b.edges))
	append(&b.edges, BRP0_Edge{
		p0          = {ox + w - r, oy + r, oz + t},
		p1          = {0, 0, 1},
		p2          = {1, 0, 0},
		radius      = r,
		start_angle = -0.5 * math.PI,
		end_angle   = 0.0,
		curve_type  = u32(Curve_Type.Arc),
	})
	top_e2 := u32(len(b.edges))
	append(&b.edges, BRP0_Edge{p0 = {ox + w, oy + r, oz + t}, p1 = {ox + w, oy + h, oz + t}, curve_type = u32(Curve_Type.Line)})
	top_e3 := u32(len(b.edges))
	append(&b.edges, BRP0_Edge{p0 = {ox + w, oy + h, oz + t}, p1 = {ox, oy + h, oz + t}, curve_type = u32(Curve_Type.Line)})
	top_e4 := u32(len(b.edges))
	append(&b.edges, BRP0_Edge{p0 = {ox, oy + h, oz + t}, p1 = {ox, oy, oz + t}, curve_type = u32(Curve_Type.Line)})

	top_hole: u32 = 0
	if has_hole {
		top_hole = u32(len(b.edges))
		append(&b.edges, BRP0_Edge{p0 = {hc.x, hc.y, oz + t}, p1 = {0, 0, 1}, radius = hr, curve_type = u32(Curve_Type.Circle)})
	}

	// Bottom face edges (z = oz)
	bot_e0 := u32(len(b.edges))
	append(&b.edges, BRP0_Edge{p0 = {ox, oy, oz}, p1 = {ox + w - r, oy, oz}, curve_type = u32(Curve_Type.Line)})
	bot_e1 := u32(len(b.edges))
	append(&b.edges, BRP0_Edge{
		p0          = {ox + w - r, oy + r, oz},
		p1          = {0, 0, 1},
		p2          = {1, 0, 0},
		radius      = r,
		start_angle = -0.5 * math.PI,
		end_angle   = 0.0,
		curve_type  = u32(Curve_Type.Arc),
	})
	bot_e2 := u32(len(b.edges))
	append(&b.edges, BRP0_Edge{p0 = {ox + w, oy + r, oz}, p1 = {ox + w, oy + h, oz}, curve_type = u32(Curve_Type.Line)})
	bot_e3 := u32(len(b.edges))
	append(&b.edges, BRP0_Edge{p0 = {ox + w, oy + h, oz}, p1 = {ox, oy + h, oz}, curve_type = u32(Curve_Type.Line)})
	bot_e4 := u32(len(b.edges))
	append(&b.edges, BRP0_Edge{p0 = {ox, oy + h, oz}, p1 = {ox, oy, oz}, curve_type = u32(Curve_Type.Line)})

	bot_hole: u32 = 0
	if has_hole {
		bot_hole = u32(len(b.edges))
		append(&b.edges, BRP0_Edge{p0 = {hc.x, hc.y, oz}, p1 = {0, 0, 1}, radius = hr, curve_type = u32(Curve_Type.Circle)})
	}

	// Vertical pillar edges
	v_e0 := u32(len(b.edges))
	append(&b.edges, BRP0_Edge{p0 = {ox, oy, oz}, p1 = {ox, oy, oz + t}, curve_type = u32(Curve_Type.Line)})
	v_e1 := u32(len(b.edges))
	append(&b.edges, BRP0_Edge{p0 = {ox + w - r, oy, oz}, p1 = {ox + w - r, oy, oz + t}, curve_type = u32(Curve_Type.Line)})
	v_e2 := u32(len(b.edges))
	append(&b.edges, BRP0_Edge{p0 = {ox + w, oy + r, oz}, p1 = {ox + w, oy + r, oz + t}, curve_type = u32(Curve_Type.Line)})
	v_e3 := u32(len(b.edges))
	append(&b.edges, BRP0_Edge{p0 = {ox + w, oy + h, oz}, p1 = {ox + w, oy + h, oz + t}, curve_type = u32(Curve_Type.Line)})
	v_e4 := u32(len(b.edges))
	append(&b.edges, BRP0_Edge{p0 = {ox, oy + h, oz}, p1 = {ox, oy + h, oz + t}, curve_type = u32(Curve_Type.Line)})

	// Perimeter polyline for display mesh
	N_FILLET :: 10
	perim_pts := make([dynamic]Vec2_f64, 0, 48, context.temp_allocator)
	append(&perim_pts, Vec2_f64{ox, oy})
	for i in 1 ..< 5 {
		append(&perim_pts, Vec2_f64{ox + (w - r) * f64(i) / 5.0, oy})
	}
	for i in 0 ..= N_FILLET {
		a := -0.5 * math.PI + 0.5 * math.PI * f64(i) / f64(N_FILLET)
		append(&perim_pts, Vec2_f64{ox + w - r + r * math.cos(a), oy + r + r * math.sin(a)})
	}
	for i in 1 ..< 5 {
		append(&perim_pts, Vec2_f64{ox + w, oy + r + (h - r) * f64(i) / 5.0})
	}
	append(&perim_pts, Vec2_f64{ox + w, oy + h})
	for i in 1 ..< 6 {
		append(&perim_pts, Vec2_f64{ox + w * (1.0 - f64(i) / 6.0), oy + h})
	}
	append(&perim_pts, Vec2_f64{ox, oy + h})
	for i in 1 ..< 5 {
		append(&perim_pts, Vec2_f64{ox, oy + h * (1.0 - f64(i) / 5.0)})
	}

	N_RING := len(perim_pts)
	ring_outer := perim_pts[:]
	ring_inner := make([]Vec2_f64, N_RING, context.temp_allocator)
	inner_r := has_hole ? hr : 0.0
	for i in 0 ..< N_RING {
		ang := math.atan2(ring_outer[i].y - hc.y, ring_outer[i].x - hc.x)
		ring_inner[i] = Vec2_f64{hc.x + inner_r * math.cos(ang), hc.y + inner_r * math.sin(ang)}
	}

	// Top planar face (+Z)
	top_fid := u32(len(b.faces))
	top_idx_start := u32(len(b.mesh_indices))
	for i in 0 ..< N_RING {
		ni := (i + 1) % N_RING
		p0 := Vec3_f64{ring_inner[i].x, ring_inner[i].y, oz + t}
		p1 := Vec3_f64{ring_outer[i].x, ring_outer[i].y, oz + t}
		p2 := Vec3_f64{ring_outer[ni].x, ring_outer[ni].y, oz + t}
		p3 := Vec3_f64{ring_inner[ni].x, ring_inner[ni].y, oz + t}
		brep_add_quad_mesh(b, p0, p1, p2, p3, {0, 0, 1}, top_fid, body_id)
	}
	top_idx_count := u32(len(b.mesh_indices)) - top_idx_start

	top_lp_start := u32(len(b.loops))
	lp0_id := u32(len(b.loops))
	lp0_ce := u32(len(b.coedges))
	append(&b.coedges,
		BRP0_CoEdge{edge_id = top_e0, loop_id = lp0_id, is_opposed_to_edge = 0},
		BRP0_CoEdge{edge_id = top_e1, loop_id = lp0_id, is_opposed_to_edge = 0},
		BRP0_CoEdge{edge_id = top_e2, loop_id = lp0_id, is_opposed_to_edge = 0},
		BRP0_CoEdge{edge_id = top_e3, loop_id = lp0_id, is_opposed_to_edge = 0},
		BRP0_CoEdge{edge_id = top_e4, loop_id = lp0_id, is_opposed_to_edge = 0},
	)
	append(&b.loops, BRP0_Loop{face_id = top_fid, coedge_start = lp0_ce, coedge_count = 5, is_outer = 1})
	top_lp_count: u32 = 1
	if has_hole {
		lp1_id := u32(len(b.loops))
		lp1_ce := u32(len(b.coedges))
		append(&b.coedges, BRP0_CoEdge{edge_id = top_hole, loop_id = lp1_id, is_opposed_to_edge = 1})
		append(&b.loops, BRP0_Loop{face_id = top_fid, coedge_start = lp1_ce, coedge_count = 1, is_outer = 0})
		top_lp_count = 2
	}

	top_area := w * h - (1.0 - 0.25 * math.PI) * r * r - (has_hole ? math.PI * hr * hr : 0.0)
	append(&b.faces, BRP0_Face{
		origin           = {ox, oy, oz + t},
		normal           = {0, 0, 1},
		u_axis           = {1, 0, 0},
		v_axis           = {0, 1, 0},
		area             = top_area,
		body_id          = body_id,
		loop_start       = top_lp_start,
		loop_count       = top_lp_count,
		surface_type     = u32(Surface_Type.Plane),
		mesh_index_start = top_idx_start,
		mesh_index_count = top_idx_count,
	})

	// Bottom planar face (-Z)
	bot_fid := u32(len(b.faces))
	bot_idx_start := u32(len(b.mesh_indices))
	for i in 0 ..< N_RING {
		ni := (i + 1) % N_RING
		p0 := Vec3_f64{ring_inner[ni].x, ring_inner[ni].y, oz}
		p1 := Vec3_f64{ring_outer[ni].x, ring_outer[ni].y, oz}
		p2 := Vec3_f64{ring_outer[i].x, ring_outer[i].y, oz}
		p3 := Vec3_f64{ring_inner[i].x, ring_inner[i].y, oz}
		brep_add_quad_mesh(b, p0, p1, p2, p3, {0, 0, -1}, bot_fid, body_id)
	}
	bot_idx_count := u32(len(b.mesh_indices)) - bot_idx_start

	bot_lp_start := u32(len(b.loops))
	blp0_id := u32(len(b.loops))
	blp0_ce := u32(len(b.coedges))
	append(&b.coedges,
		BRP0_CoEdge{edge_id = bot_e4, loop_id = blp0_id, is_opposed_to_edge = 1},
		BRP0_CoEdge{edge_id = bot_e3, loop_id = blp0_id, is_opposed_to_edge = 1},
		BRP0_CoEdge{edge_id = bot_e2, loop_id = blp0_id, is_opposed_to_edge = 1},
		BRP0_CoEdge{edge_id = bot_e1, loop_id = blp0_id, is_opposed_to_edge = 1},
		BRP0_CoEdge{edge_id = bot_e0, loop_id = blp0_id, is_opposed_to_edge = 1},
	)
	append(&b.loops, BRP0_Loop{face_id = bot_fid, coedge_start = blp0_ce, coedge_count = 5, is_outer = 1})
	bot_lp_count: u32 = 1
	if has_hole {
		blp1_id := u32(len(b.loops))
		blp1_ce := u32(len(b.coedges))
		append(&b.coedges, BRP0_CoEdge{edge_id = bot_hole, loop_id = blp1_id, is_opposed_to_edge = 0})
		append(&b.loops, BRP0_Loop{face_id = bot_fid, coedge_start = blp1_ce, coedge_count = 1, is_outer = 0})
		bot_lp_count = 2
	}

	append(&b.faces, BRP0_Face{
		origin           = {ox, oy, oz},
		normal           = {0, 0, -1},
		u_axis           = {1, 0, 0},
		v_axis           = {0, -1, 0},
		area             = top_area,
		body_id          = body_id,
		loop_start       = bot_lp_start,
		loop_count       = bot_lp_count,
		surface_type     = u32(Surface_Type.Plane),
		mesh_index_start = bot_idx_start,
		mesh_index_count = bot_idx_count,
	})

	// Side walls (4 planar + 1 fillet cylinder + optional bore cylinder)
	add_side :: proc(
		b: ^BRP0_Builder,
		body_id: u32,
		p0, p1, p2, p3: Vec3_f64,
		normal, u_axis: Vec3_f64,
		e_bot, e_right, e_top, e_left: u32,
	) {
		fid := u32(len(b.faces))
		idx_start := u32(len(b.mesh_indices))
		brep_add_quad_mesh(b, p0, p1, p2, p3, normal, fid, body_id)
		idx_count := u32(len(b.mesh_indices)) - idx_start
		lstart := u32(len(b.loops))
		cstart := u32(len(b.coedges))
		append(&b.coedges,
			BRP0_CoEdge{edge_id = e_bot, loop_id = lstart, is_opposed_to_edge = 0},
			BRP0_CoEdge{edge_id = e_right, loop_id = lstart, is_opposed_to_edge = 0},
			BRP0_CoEdge{edge_id = e_top, loop_id = lstart, is_opposed_to_edge = 1},
			BRP0_CoEdge{edge_id = e_left, loop_id = lstart, is_opposed_to_edge = 1},
		)
		append(&b.loops, BRP0_Loop{face_id = fid, coedge_start = cstart, coedge_count = 4, is_outer = 1})
		append(&b.faces, BRP0_Face{
			origin           = p0,
			normal           = normal,
			u_axis           = u_axis,
			v_axis           = cross64(normal, u_axis),
			area             = length64(p1 - p0) * length64(p3 - p0),
			body_id          = body_id,
			loop_start       = lstart,
			loop_count       = 1,
			surface_type     = u32(Surface_Type.Plane),
			mesh_index_start = idx_start,
			mesh_index_count = idx_count,
		})
	}

	add_side(b, body_id, {ox, oy, oz}, {ox + w - r, oy, oz}, {ox + w - r, oy, oz + t}, {ox, oy, oz + t}, {0, -1, 0}, {1, 0, 0}, bot_e0, v_e1, top_e0, v_e0)
	add_side(b, body_id, {ox + w, oy + r, oz}, {ox + w, oy + h, oz}, {ox + w, oy + h, oz + t}, {ox + w, oy + r, oz + t}, {1, 0, 0}, {0, 1, 0}, bot_e2, v_e3, top_e2, v_e2)
	add_side(b, body_id, {ox + w, oy + h, oz}, {ox, oy + h, oz}, {ox, oy + h, oz + t}, {ox + w, oy + h, oz + t}, {0, 1, 0}, {-1, 0, 0}, bot_e3, v_e4, top_e3, v_e3)
	add_side(b, body_id, {ox, oy + h, oz}, {ox, oy, oz}, {ox, oy, oz + t}, {ox, oy + h, oz + t}, {-1, 0, 0}, {0, -1, 0}, bot_e4, v_e0, top_e4, v_e4)

	fillet_fid := u32(len(b.faces))
	fillet_start := u32(len(b.mesh_indices))
	for i in 0 ..< N_FILLET {
		a0 := -0.5 * math.PI + 0.5 * math.PI * f64(i) / f64(N_FILLET)
		a1 := -0.5 * math.PI + 0.5 * math.PI * f64(i + 1) / f64(N_FILLET)
		am := 0.5 * (a0 + a1)
		nrm := Vec3_f64{math.cos(am), math.sin(am), 0}
		q0 := Vec3_f64{ox + w - r + r * math.cos(a0), oy + r + r * math.sin(a0), oz}
		q1 := Vec3_f64{ox + w - r + r * math.cos(a1), oy + r + r * math.sin(a1), oz}
		brep_add_quad_mesh(b, q0, q1, {q1.x, q1.y, oz + t}, {q0.x, q0.y, oz + t}, nrm, fillet_fid, body_id)
	}
	append(&b.faces, BRP0_Face{
		origin           = {ox + w - r, oy + r, oz},
		normal           = {0, 0, 1},
		u_axis           = {1, 0, 0},
		v_axis           = {0, 1, 0},
		area             = 0.5 * math.PI * r * t,
		body_id          = body_id,
		surface_type     = u32(Surface_Type.Cylinder),
		mesh_index_start = fillet_start,
		mesh_index_count = u32(len(b.mesh_indices)) - fillet_start,
	})

	if has_hole {
		bore_fid := u32(len(b.faces))
		bore_start := u32(len(b.mesh_indices))
		for i in 0 ..< N_RING {
			ni := (i + 1) % N_RING
			p0_2 := ring_inner[ni]
			p1_2 := ring_inner[i]
			mid_dir := Vec2_f64{0.5 * (p0_2.x + p1_2.x) - hc.x, 0.5 * (p0_2.y + p1_2.y) - hc.y}
			nrm, _ := normalize64({-mid_dir.x, -mid_dir.y, 0})
			brep_add_quad_mesh(b, {p0_2.x, p0_2.y, oz}, {p1_2.x, p1_2.y, oz}, {p1_2.x, p1_2.y, oz + t}, {p0_2.x, p0_2.y, oz + t}, nrm, bore_fid, body_id)
		}
		append(&b.faces, BRP0_Face{
			origin           = {hc.x, hc.y, oz},
			normal           = {0, 0, 1},
			u_axis           = {1, 0, 0},
			v_axis           = {0, 1, 0},
			area             = 2.0 * math.PI * hr * t,
			body_id          = body_id,
			surface_type     = u32(Surface_Type.Cylinder),
			mesh_index_start = bore_start,
			mesh_index_count = u32(len(b.mesh_indices)) - bore_start,
		})
	}

	name_off, name_len := brep_builder_add_string(b, name)
	append(&b.bodies, BRP0_Body{
		bbox_min      = {ox, oy, oz},
		bbox_max      = {ox + w, oy + h, oz + t},
		face_start    = face_start,
		face_count    = u32(len(b.faces)) - face_start,
		name_offset   = name_off,
		name_len      = name_len,
		body_id       = body_id,
		component_idx = comp_idx,
		node_idx      = node_idx,
		flags         = flags,
	})
	return body_id
}

brep_append_plate_body :: proc(
	b: ^BRP0_Builder,
	name: string,
	origin: Vec3_f64,
	w, h, t: f64,
	hole_r: f64,
	hole_offset: Vec2_f64,
	fillet_r: f64,
	token: string = "",
) {
	comp_idx := u32(len(b.components))
	node_idx := u32(len(b.nodes))
	body_id := brep_append_plate_geom_only(b, name, origin, w, h, t, hole_r, hole_offset, fillet_r, comp_idx, node_idx, BRP0_BODY_FLAG_SOLID)

	name_off, name_len := brep_builder_add_string(b, name)
	tok_str := len(token) > 0 ? token : fmt.tprintf("sample:%s#%d", name, body_id)
	tok_off, tok_len := brep_builder_add_string(b, tok_str)
	append(&b.components, BRP0_Component{
		token_offset     = tok_off,
		token_len        = tok_len,
		name_offset      = name_off,
		name_len         = name_len,
		flat_body_id     = body_id,
		score_body_start = 0,
		score_body_count = 0,
		visible_qty      = 1,
		flags            = BRP0_COMP_FLAG_LEAF,
	})
	append(&b.nodes, BRP0_Node{
		parent_node     = max(u32),
		component_idx   = comp_idx,
		display_body_id = body_id,
		name_offset     = name_off,
		name_len        = name_len,
		depth           = 0,
		flags           = BRP0_NODE_FLAG_LEAF,
	})
}

brep_append_rect_loop_to_face :: proc(
	b: ^BRP0_Builder,
	fid: u32,
	x0, y0, x1, y1, z: f64,
	is_outer: bool,
	ccw: bool,
) {
	p0 := Vec3_f64{x0, y0, z}
	p1 := ccw ? Vec3_f64{x1, y0, z} : Vec3_f64{x0, y1, z}
	p2 := Vec3_f64{x1, y1, z}
	p3 := ccw ? Vec3_f64{x0, y1, z} : Vec3_f64{x1, y0, z}
	e0 := u32(len(b.edges)); append(&b.edges, BRP0_Edge{p0 = p0, p1 = p1, curve_type = u32(Curve_Type.Line)})
	e1 := u32(len(b.edges)); append(&b.edges, BRP0_Edge{p0 = p1, p1 = p2, curve_type = u32(Curve_Type.Line)})
	e2 := u32(len(b.edges)); append(&b.edges, BRP0_Edge{p0 = p2, p1 = p3, curve_type = u32(Curve_Type.Line)})
	e3 := u32(len(b.edges)); append(&b.edges, BRP0_Edge{p0 = p3, p1 = p0, curve_type = u32(Curve_Type.Line)})
	lid := u32(len(b.loops))
	cstart := u32(len(b.coedges))
	append(&b.coedges,
		BRP0_CoEdge{edge_id = e0, loop_id = lid, is_opposed_to_edge = 0},
		BRP0_CoEdge{edge_id = e1, loop_id = lid, is_opposed_to_edge = 0},
		BRP0_CoEdge{edge_id = e2, loop_id = lid, is_opposed_to_edge = 0},
		BRP0_CoEdge{edge_id = e3, loop_id = lid, is_opposed_to_edge = 0},
	)
	append(&b.loops, BRP0_Loop{face_id = fid, coedge_start = cstart, coedge_count = 4, is_outer = is_outer ? 1 : 0})
}

brep_append_engrave_pocket_face :: proc(
	b: ^BRP0_Builder,
	body_id: u32,
	x0, y0, x1, y1: f64,
	ix0, iy0, ix1, iy1: f64,
	z_engr: f64,
) {
	fid := u32(len(b.faces))
	lstart := u32(len(b.loops))
	brep_append_rect_loop_to_face(b, fid, x0, y0, x1, y1, z_engr, true, true)
	brep_append_rect_loop_to_face(b, fid, ix0, iy0, ix1, iy1, z_engr, false, false)
	area := (x1 - x0) * (y1 - y0) - (ix1 - ix0) * (iy1 - iy0)
	append(&b.faces, BRP0_Face{
		origin       = {x0, y0, z_engr},
		normal       = {0, 0, 1},
		u_axis       = {1, 0, 0},
		v_axis       = {0, 1, 0},
		area         = area,
		body_id      = body_id,
		loop_start   = lstart,
		loop_count   = 2,
		surface_type = u32(Surface_Type.Plane),
	})
	b.bodies[body_id].face_count += 1
}

brep_append_score_ribbon_body :: proc(
	b: ^BRP0_Builder,
	name: string,
	a, c: Vec3_f64,
	dz: f64,
	comp_idx: u32,
) -> u32 {
	body_id := u32(len(b.bodies))
	face_start := u32(len(b.faces))
	a2 := Vec3_f64{a.x, a.y, a.z + dz}
	c2 := Vec3_f64{c.x, c.y, c.z + dz}

	e_top := u32(len(b.edges)); append(&b.edges, BRP0_Edge{p0 = a, p1 = c, curve_type = u32(Curve_Type.Line)})
	e_v1  := u32(len(b.edges)); append(&b.edges, BRP0_Edge{p0 = c, p1 = c2, curve_type = u32(Curve_Type.Line)})
	e_bot := u32(len(b.edges)); append(&b.edges, BRP0_Edge{p0 = c2, p1 = a2, curve_type = u32(Curve_Type.Line)})
	e_v0  := u32(len(b.edges)); append(&b.edges, BRP0_Edge{p0 = a2, p1 = a, curve_type = u32(Curve_Type.Line)})

	fid := u32(len(b.faces))
	lid := u32(len(b.loops))
	cstart := u32(len(b.coedges))
	append(&b.coedges,
		BRP0_CoEdge{edge_id = e_top, loop_id = lid, is_opposed_to_edge = 0},
		BRP0_CoEdge{edge_id = e_v1, loop_id = lid, is_opposed_to_edge = 0},
		BRP0_CoEdge{edge_id = e_bot, loop_id = lid, is_opposed_to_edge = 0},
		BRP0_CoEdge{edge_id = e_v0, loop_id = lid, is_opposed_to_edge = 0},
	)
	append(&b.loops, BRP0_Loop{face_id = fid, coedge_start = cstart, coedge_count = 4, is_outer = 1})

	u, ok_u := normalize64(c - a)
	if !ok_u { u = {1, 0, 0} }
	n, ok_n := normalize64(cross64(u, {0, 0, 1}))
	if !ok_n { n = {0, 1, 0} }
	append(&b.faces, BRP0_Face{
		origin       = a,
		normal       = n,
		u_axis       = u,
		v_axis       = cross64(n, u),
		area         = length64(c - a) * math.abs(dz),
		body_id      = body_id,
		loop_start   = lid,
		loop_count   = 1,
		surface_type = u32(Surface_Type.Plane),
	})

	bmin := Vec3_f64{min(a.x, c.x), min(a.y, c.y), min(a.z, a2.z)}
	bmax := Vec3_f64{max(a.x, c.x), max(a.y, c.y), max(a.z, a2.z)}
	name_off, name_len := brep_builder_add_string(b, name)
	append(&b.bodies, BRP0_Body{
		bbox_min      = bmin,
		bbox_max      = bmax,
		face_start    = face_start,
		face_count    = 1,
		name_offset   = name_off,
		name_len      = name_len,
		body_id       = body_id,
		component_idx = comp_idx,
		node_idx      = max(u32),
		flags         = BRP0_BODY_FLAG_SURFACE | BRP0_BODY_FLAG_FLAT_ONLY,
	})
	return body_id
}

brep_append_box_faces :: proc(
	b: ^BRP0_Builder,
	body_id: u32,
	ox, oy, oz, w, h, t: f64,
) {
	pts := [8]Vec3_f64{
		{ox, oy, oz}, {ox + w, oy, oz}, {ox + w, oy + h, oz}, {ox, oy + h, oz},
		{ox, oy, oz + t}, {ox + w, oy, oz + t}, {ox + w, oy + h, oz + t}, {ox, oy + h, oz + t},
	}
	quads := [6][4]int{
		{4, 5, 6, 7}, // +Z
		{3, 2, 1, 0}, // -Z
		{0, 1, 5, 4}, // -Y
		{1, 2, 6, 5}, // +X
		{2, 3, 7, 6}, // +Y
		{3, 0, 4, 7}, // -X
	}
	normals := [6]Vec3_f64{
		{0, 0, 1}, {0, 0, -1}, {0, -1, 0}, {1, 0, 0}, {0, 1, 0}, {-1, 0, 0},
	}
	u_axes := [6]Vec3_f64{
		{1, 0, 0}, {1, 0, 0}, {1, 0, 0}, {0, 1, 0}, {-1, 0, 0}, {0, -1, 0},
	}
	for qi in 0 ..< 6 {
		q := quads[qi]
		p0, p1, p2, p3 := pts[q[0]], pts[q[1]], pts[q[2]], pts[q[3]]
		fid := u32(len(b.faces))
		idx_start := u32(len(b.mesh_indices))
		brep_add_quad_mesh(b, p0, p1, p2, p3, normals[qi], fid, body_id)
		idx_count := u32(len(b.mesh_indices)) - idx_start

		e0 := u32(len(b.edges)); append(&b.edges, BRP0_Edge{p0 = p0, p1 = p1, curve_type = u32(Curve_Type.Line)})
		e1 := u32(len(b.edges)); append(&b.edges, BRP0_Edge{p0 = p1, p1 = p2, curve_type = u32(Curve_Type.Line)})
		e2 := u32(len(b.edges)); append(&b.edges, BRP0_Edge{p0 = p2, p1 = p3, curve_type = u32(Curve_Type.Line)})
		e3 := u32(len(b.edges)); append(&b.edges, BRP0_Edge{p0 = p3, p1 = p0, curve_type = u32(Curve_Type.Line)})
		lid := u32(len(b.loops))
		cstart := u32(len(b.coedges))
		append(&b.coedges,
			BRP0_CoEdge{edge_id = e0, loop_id = lid, is_opposed_to_edge = 0},
			BRP0_CoEdge{edge_id = e1, loop_id = lid, is_opposed_to_edge = 0},
			BRP0_CoEdge{edge_id = e2, loop_id = lid, is_opposed_to_edge = 0},
			BRP0_CoEdge{edge_id = e3, loop_id = lid, is_opposed_to_edge = 0},
		)
		append(&b.loops, BRP0_Loop{face_id = fid, coedge_start = cstart, coedge_count = 4, is_outer = 1})
		append(&b.faces, BRP0_Face{
			origin           = p0,
			normal           = normals[qi],
			u_axis           = u_axes[qi],
			v_axis           = cross64(normals[qi], u_axes[qi]),
			area             = length64(p1 - p0) * length64(p3 - p0),
			body_id          = body_id,
			loop_start       = lid,
			loop_count       = 1,
			surface_type     = u32(Surface_Type.Plane),
			mesh_index_start = idx_start,
			mesh_index_count = idx_count,
		})
	}
}

brep_append_bent_bracket_geom :: proc(
	b: ^BRP0_Builder,
	name: string,
	origin: Vec3_f64,
	comp_idx, node_idx: u32,
) -> u32 {
	body_id := u32(len(b.bodies))
	face_start := u32(len(b.faces))
	ox, oy, oz := origin.x, origin.y, origin.z
	// Horizontal base (60x50x3) + vertical flange (3x50x40) representing a bent sheet metal L-bracket
	brep_append_box_faces(b, body_id, ox, oy, oz, 60.0, 50.0, 3.0)
	brep_append_box_faces(b, body_id, ox + 57.0, oy, oz + 3.0, 3.0, 50.0, 40.0)
	name_off, name_len := brep_builder_add_string(b, name)
	append(&b.bodies, BRP0_Body{
		bbox_min      = {ox, oy, oz},
		bbox_max      = {ox + 60.0, oy + 50.0, oz + 43.0},
		face_start    = face_start,
		face_count    = u32(len(b.faces)) - face_start,
		name_offset   = name_off,
		name_len      = name_len,
		body_id       = body_id,
		component_idx = comp_idx,
		node_idx      = node_idx,
		flags         = BRP0_BODY_FLAG_SOLID | BRP0_BODY_FLAG_SHEET_METAL,
	})
	return body_id
}

brep_append_bevel_block_geom :: proc(
	b: ^BRP0_Builder,
	name: string,
	origin: Vec3_f64,
	comp_idx, node_idx: u32,
) -> u32 {
	body_id := u32(len(b.bodies))
	face_start := u32(len(b.faces))
	ox, oy, oz := origin.x, origin.y, origin.z
	w_bot := f64(60.0)
	h_bot := f64(50.0)
	t := f64(18.0)

	pts := [8]Vec3_f64{
		{ox, oy, oz}, {ox + w_bot, oy, oz}, {ox + w_bot, oy + h_bot, oz}, {ox, oy + h_bot, oz},
		{ox + 9.0, oy + 9.0, oz + t}, {ox + w_bot - 9.0, oy + 9.0, oz + t}, {ox + w_bot - 9.0, oy + h_bot - 9.0, oz + t}, {ox + 9.0, oy + h_bot - 9.0, oz + t},
	}
	quads := [6][4]int{
		{4, 5, 6, 7}, // +Z top
		{3, 2, 1, 0}, // -Z bottom
		{0, 1, 5, 4}, // -Y beveled
		{1, 2, 6, 5}, // +X beveled
		{2, 3, 7, 6}, // +Y beveled
		{3, 0, 4, 7}, // -X beveled
	}
	for qi in 0 ..< 6 {
		q := quads[qi]
		p0, p1, p2, p3 := pts[q[0]], pts[q[1]], pts[q[2]], pts[q[3]]
		nrm, _ := normalize64(cross64(p1 - p0, p3 - p0))
		fid := u32(len(b.faces))
		idx_start := u32(len(b.mesh_indices))
		brep_add_quad_mesh(b, p0, p1, p2, p3, nrm, fid, body_id)
		idx_count := u32(len(b.mesh_indices)) - idx_start

		e0 := u32(len(b.edges)); append(&b.edges, BRP0_Edge{p0 = p0, p1 = p1, curve_type = u32(Curve_Type.Line)})
		e1 := u32(len(b.edges)); append(&b.edges, BRP0_Edge{p0 = p1, p1 = p2, curve_type = u32(Curve_Type.Line)})
		e2 := u32(len(b.edges)); append(&b.edges, BRP0_Edge{p0 = p2, p1 = p3, curve_type = u32(Curve_Type.Line)})
		e3 := u32(len(b.edges)); append(&b.edges, BRP0_Edge{p0 = p3, p1 = p0, curve_type = u32(Curve_Type.Line)})
		lid := u32(len(b.loops))
		cstart := u32(len(b.coedges))
		append(&b.coedges,
			BRP0_CoEdge{edge_id = e0, loop_id = lid, is_opposed_to_edge = 0},
			BRP0_CoEdge{edge_id = e1, loop_id = lid, is_opposed_to_edge = 0},
			BRP0_CoEdge{edge_id = e2, loop_id = lid, is_opposed_to_edge = 0},
			BRP0_CoEdge{edge_id = e3, loop_id = lid, is_opposed_to_edge = 0},
		)
		append(&b.loops, BRP0_Loop{face_id = fid, coedge_start = cstart, coedge_count = 4, is_outer = 1})
		u_ax, _ := normalize64(p1 - p0)
		append(&b.faces, BRP0_Face{
			origin           = p0,
			normal           = nrm,
			u_axis           = u_ax,
			v_axis           = cross64(nrm, u_ax),
			area             = length64(p1 - p0) * length64(p3 - p0),
			body_id          = body_id,
			loop_start       = lid,
			loop_count       = 1,
			surface_type     = u32(Surface_Type.Plane),
			mesh_index_start = idx_start,
			mesh_index_count = idx_count,
		})
	}

	name_off, name_len := brep_builder_add_string(b, name)
	append(&b.bodies, BRP0_Body{
		bbox_min      = {ox, oy, oz},
		bbox_max      = {ox + w_bot, oy + h_bot, oz + t},
		face_start    = face_start,
		face_count    = 6,
		name_offset   = name_off,
		name_len      = name_len,
		body_id       = body_id,
		component_idx = comp_idx,
		node_idx      = node_idx,
		flags         = BRP0_BODY_FLAG_SOLID,
	})
	return body_id
}

brep_build_sample_fusion_design :: proc(revision: int = 1, allocator := context.allocator) -> []u8 {
	b: BRP0_Builder
	brep_builder_init(&b, context.temp_allocator)

	add_comp_rec :: proc(b: ^BRP0_Builder, tok, name: string, flat_bid, sc_start, sc_cnt, qty, flags: u32) -> u32 {
		ci := u32(len(b.components))
		to, tl := brep_builder_add_string(b, tok)
		no, nl := brep_builder_add_string(b, name)
		append(&b.components, BRP0_Component{
			token_offset     = to,
			token_len        = tl,
			name_offset      = no,
			name_len         = nl,
			flat_body_id     = flat_bid,
			score_body_start = sc_start,
			score_body_count = sc_cnt,
			visible_qty      = qty,
			flags            = flags,
		})
		return ci
	}
	add_node_rec :: proc(b: ^BRP0_Builder, parent_n, comp_idx, disp_bid: u32, name: string, depth, flags: u32) -> u32 {
		ni := u32(len(b.nodes))
		no, nl := brep_builder_add_string(b, name)
		append(&b.nodes, BRP0_Node{
			parent_node     = parent_n,
			component_idx   = comp_idx,
			display_body_id = disp_bid,
			name_offset     = no,
			name_len        = nl,
			depth           = depth,
			flags           = flags,
		})
		return ni
	}

	if revision <= 1 {
		// Component indices: 0=SubAsm, 1=Panel_Engraved, 2=Rib (qty=2), 3=BentBracket (sheet metal), 4=BevelBlock (3D only)
		// Node indices: 0=SubAsm:1, 1=Panel_Engraved:1, 2=Rib:1, 3=Rib:2, 4=BentBracket:1, 5=BevelBlock:1
		c_sub   := add_comp_rec(&b, "tok:subasm", "SubAsm", max(u32), 0, 0, 1, 0)
		c_panel := add_comp_rec(&b, "tok:panel_eng", "Panel_Engraved", max(u32), 0, 0, 1, BRP0_COMP_FLAG_LEAF)
		c_rib   := add_comp_rec(&b, "tok:rib", "Rib", max(u32), 0, 0, 2, BRP0_COMP_FLAG_LEAF)
		c_bent  := add_comp_rec(&b, "tok:bent", "BentBracket", max(u32), 0, 0, 1, BRP0_COMP_FLAG_LEAF | BRP0_COMP_FLAG_SHEET_METAL)
		c_bevel := add_comp_rec(&b, "tok:bevel", "BevelBlock", max(u32), 0, 0, 1, BRP0_COMP_FLAG_LEAF)

		n_sub   := add_node_rec(&b, max(u32), c_sub, max(u32), "SubAsm:1", 0, 0)
		n_panel := add_node_rec(&b, n_sub, c_panel, max(u32), "Panel_Engraved:1", 1, BRP0_NODE_FLAG_LEAF)
		n_rib1  := add_node_rec(&b, n_sub, c_rib, max(u32), "Rib:1", 1, BRP0_NODE_FLAG_LEAF)
		n_rib2  := add_node_rec(&b, n_sub, c_rib, max(u32), "Rib:2", 1, BRP0_NODE_FLAG_LEAF)
		n_bent  := add_node_rec(&b, max(u32), c_bent, max(u32), "BentBracket:1", 0, BRP0_NODE_FLAG_LEAF)
		n_bevel := add_node_rec(&b, max(u32), c_bevel, max(u32), "BevelBlock:1", 0, BRP0_NODE_FLAG_LEAF)

		// Pass 1: 3D display bodies
		b_panel := brep_append_plate_geom_only(&b, "PanelBody", {0, 0, 0}, 140.0, 90.0, 18.0, 10.0, {0, 0}, 14.0, c_panel, n_panel, BRP0_BODY_FLAG_SOLID)
		brep_append_engrave_pocket_face(&b, b_panel, 20.0, 25.0, 60.0, 65.0, 30.0, 35.0, 50.0, 55.0, 17.9)
		b_rib1  := brep_append_plate_geom_only(&b, "RibBody", {0, 110, 0}, 110.0, 40.0, 12.0, 0.0, {0, 0}, 6.0, c_rib, n_rib1, BRP0_BODY_FLAG_SOLID)
		b_rib2  := brep_append_plate_geom_only(&b, "RibBody", {0, 165, 0}, 110.0, 40.0, 12.0, 0.0, {0, 0}, 6.0, c_rib, n_rib2, BRP0_BODY_FLAG_SOLID)
		b_bent  := brep_append_bent_bracket_geom(&b, "BentSM", {200, 0, 0}, c_bent, n_bent)
		b_bevel := brep_append_bevel_block_geom(&b, "BevelBody", {200, 80, 0}, c_bevel, n_bevel)

		b.nodes[n_panel].display_body_id = b_panel
		b.nodes[n_rib1].display_body_id = b_rib1
		b.nodes[n_rib2].display_body_id = b_rib2
		b.nodes[n_bent].display_body_id = b_bent
		b.nodes[n_bevel].display_body_id = b_bevel

		// Pass 2: Flat-only solids & score surfaces
		b.components[c_panel].flat_body_id = b_panel
		b.components[c_panel].score_body_start = u32(len(b.bodies))
		_ = brep_append_score_ribbon_body(&b, "Score_Front", {80, 25, 18.0}, {120, 65, 18.0}, -0.1, c_panel)
		_ = brep_append_score_ribbon_body(&b, "Score_Back", {80, 65, 0.0}, {120, 25, 0.0}, 0.1, c_panel)
		b.components[c_panel].score_body_count = 2

		b.components[c_rib].flat_body_id = b_rib1
		b.components[c_bent].flat_body_id = brep_append_plate_geom_only(&b, "BentFlat", {200, 0, 0}, 100.0, 50.0, 3.0, 0.0, {0, 0}, 2.0, c_bent, max(u32), BRP0_BODY_FLAG_SOLID | BRP0_BODY_FLAG_FLAT_ONLY)
		b.components[c_bent].score_body_start = u32(len(b.bodies))
		_ = brep_append_score_ribbon_body(&b, "BendLine", {260, 0, 3.0}, {260, 50, 3.0}, -0.1, c_bent)
		b.components[c_bent].score_body_count = 1
		b.components[c_bevel].flat_body_id = b_bevel
	} else {
		// Rev 2:
		// - Panel_Engraved renamed to Panel_Engraved_Renamed & moved out of SubAsm to root (Moved!)
		// - Rib:1 modified wider (+15mm), Rib:2 hidden -> visible_qty = 1 (Modified + Removed!)
		// - BentBracket & BevelBlock unchanged
		c_panel := add_comp_rec(&b, "tok:panel_eng", "Panel_Engraved_Renamed", max(u32), 0, 0, 1, BRP0_COMP_FLAG_LEAF)
		c_sub   := add_comp_rec(&b, "tok:subasm", "SubAsm", max(u32), 0, 0, 1, 0)
		c_rib   := add_comp_rec(&b, "tok:rib", "Rib", max(u32), 0, 0, 1, BRP0_COMP_FLAG_LEAF)
		c_bent  := add_comp_rec(&b, "tok:bent", "BentBracket", max(u32), 0, 0, 1, BRP0_COMP_FLAG_LEAF | BRP0_COMP_FLAG_SHEET_METAL)
		c_bevel := add_comp_rec(&b, "tok:bevel", "BevelBlock", max(u32), 0, 0, 1, BRP0_COMP_FLAG_LEAF)

		n_panel := add_node_rec(&b, max(u32), c_panel, max(u32), "Panel_Engraved_Renamed:1", 0, BRP0_NODE_FLAG_LEAF)
		n_sub   := add_node_rec(&b, max(u32), c_sub, max(u32), "SubAsm:1", 0, 0)
		n_rib1  := add_node_rec(&b, n_sub, c_rib, max(u32), "Rib:1", 1, BRP0_NODE_FLAG_LEAF)
		n_bent  := add_node_rec(&b, max(u32), c_bent, max(u32), "BentBracket:1", 0, BRP0_NODE_FLAG_LEAF)
		n_bevel := add_node_rec(&b, max(u32), c_bevel, max(u32), "BevelBlock:1", 0, BRP0_NODE_FLAG_LEAF)

		b_panel := brep_append_plate_geom_only(&b, "PanelBody", {0, 0, 0}, 140.0, 90.0, 18.0, 10.0, {0, 0}, 14.0, c_panel, n_panel, BRP0_BODY_FLAG_SOLID)
		brep_append_engrave_pocket_face(&b, b_panel, 20.0, 25.0, 60.0, 65.0, 30.0, 35.0, 50.0, 55.0, 17.9)
		b_rib1  := brep_append_plate_geom_only(&b, "RibBody", {0, 110, 0}, 125.0, 40.0, 12.0, 0.0, {0, 0}, 6.0, c_rib, n_rib1, BRP0_BODY_FLAG_SOLID)
		b_bent  := brep_append_bent_bracket_geom(&b, "BentSM", {200, 0, 0}, c_bent, n_bent)
		b_bevel := brep_append_bevel_block_geom(&b, "BevelBody", {200, 80, 0}, c_bevel, n_bevel)

		b.nodes[n_panel].display_body_id = b_panel
		b.nodes[n_rib1].display_body_id = b_rib1
		b.nodes[n_bent].display_body_id = b_bent
		b.nodes[n_bevel].display_body_id = b_bevel

		b.components[c_panel].flat_body_id = b_panel
		b.components[c_panel].score_body_start = u32(len(b.bodies))
		_ = brep_append_score_ribbon_body(&b, "Score_Front", {80, 25, 18.0}, {120, 65, 18.0}, -0.1, c_panel)
		_ = brep_append_score_ribbon_body(&b, "Score_Back", {80, 65, 0.0}, {120, 25, 0.0}, 0.1, c_panel)
		b.components[c_panel].score_body_count = 2

		b.components[c_rib].flat_body_id = b_rib1
		b.components[c_bent].flat_body_id = brep_append_plate_geom_only(&b, "BentFlat", {200, 0, 0}, 100.0, 50.0, 3.0, 0.0, {0, 0}, 2.0, c_bent, max(u32), BRP0_BODY_FLAG_SOLID | BRP0_BODY_FLAG_FLAT_ONLY)
		b.components[c_bent].score_body_start = u32(len(b.bodies))
		_ = brep_append_score_ribbon_body(&b, "BendLine", {260, 0, 3.0}, {260, 50, 3.0}, -0.1, c_bent)
		b.components[c_bent].score_body_count = 1
		b.components[c_bevel].flat_body_id = b_bevel
	}

	return brep_builder_serialize(&b, allocator)
}

// Builds a multi-part unarranged cabinet assembly (revision 1 or 2 for update tests)
brep_build_sample_assembly :: proc(revision: int = 1, allocator := context.allocator) -> []u8 {
	b: BRP0_Builder
	brep_builder_init(&b, context.temp_allocator)

	if revision <= 1 {
		// Rev 1: SidePanel_L, TopShelf, BackBrace (unarranged 3D positions)
		brep_append_plate_body(&b, "SidePanel_L", {0, 0, 0}, 140.0, 90.0, 18.0, 14.0, {0, 0}, 14.0, "asm:SidePanel_L")
		brep_append_plate_body(&b, "TopShelf", {165, 15, 28}, 120.0, 75.0, 18.0, 10.0, {0, 0}, 10.0, "asm:TopShelf")
		brep_append_plate_body(&b, "BackBrace", {25, 115, 12}, 110.0, 48.0, 12.0, 0.0, {0, 0}, 6.0, "asm:BackBrace")
	} else {
		// Rev 2: SidePanel_L MODIFIED (wider +18mm, shifted hole), TopShelf UNCHANGED,
		// BackBrace REMOVED, MiddleDivider ADDED (+1 ~1 -1)
		brep_append_plate_body(&b, "SidePanel_L", {0, 0, 0}, 158.0, 90.0, 18.0, 16.0, {10, 4}, 14.0, "asm:SidePanel_L")
		brep_append_plate_body(&b, "TopShelf", {165, 15, 28}, 120.0, 75.0, 18.0, 10.0, {0, 0}, 10.0, "asm:TopShelf")
		brep_append_plate_body(&b, "MiddleDivider", {40, 115, 16}, 95.0, 68.0, 18.0, 11.0, {0, 0}, 10.0, "asm:MiddleDivider")
	}

	return brep_builder_serialize(&b, allocator)
}

brep_best_planar_face_for_body :: proc(model: ^BRP0_Model, body_id: u32) -> (face_id: u32, ok: bool) {
	if int(body_id) >= len(model.bodies) {
		return max(u32), false
	}
	body := model.bodies[body_id]
	best_fid := max(u32)
	best_area: f64 = -1.0
	for fi in body.face_start ..< body.face_start + body.face_count {
		f := model.faces[fi]
		if Surface_Type(f.surface_type) != .Plane || f.loop_count == 0 {
			continue
		}
		// Slight preference for +Z top faces when areas tie
		score := f.area + (f.normal[2] > 0.5 ? 1e-3 : 0.0)
		if score > best_area {
			best_area = score
			best_fid = fi
		}
	}
	return best_fid, best_fid != max(u32)
}

// Two bored guides and a 48-sided pulley, axis parallel to Y.
brep_rope_sample :: proc(allocator: mem.Allocator) -> []u8 {
	b: BRP0_Builder
	brep_builder_init(&b,context.temp_allocator)
	brep_append_plate_body(&b,"Left guide",{-48,-21,0},36,42,6,6,{},4)
	brep_append_plate_body(&b,"Right guide",{12,-21,0},36,42,6,6,{},4)
	off,n := brep_builder_add_string(&b,"Pulley")
	append(&b.components,BRP0_Component{token_offset=off,token_len=n,name_offset=off,name_len=n,flat_body_id=2,visible_qty=1,flags=BRP0_COMP_FLAG_LEAF})
	append(&b.nodes,BRP0_Node{parent_node=max(u32),component_idx=2,display_body_id=2,name_offset=off,name_len=n,flags=BRP0_NODE_FLAG_LEAF})
	append(&b.bodies,BRP0_Body{flags=BRP0_BODY_FLAG_SOLID,body_id=2,component_idx=2,node_idx=2,face_start=u32(len(b.faces)),
		face_count=50,bbox_min={-28,-6,32},bbox_max={28,6,88},name_offset=off,name_len=n})
	p: [48]Vec3_f64
	for &pt,i in p {
		a := f64(i)*2*math.PI/48
		pt = {28*math.cos(a),6,60+28*math.sin(a)}
	}
	d := Vec3_f64{0,-12,0}
	joint_sample_sides(&b,p[:],d)
	joint_sample_cap(&b,p[:],{},{0,1,0},true,false)
	joint_sample_cap(&b,p[:],d,{0,-1,0},false,false)
	for &face,i in b.faces[b.bodies[2].face_start:] {
		id := b.bodies[2].face_start+u32(i)
		face.mesh_index_start = u32(len(b.mesh_indices))
		if i < 48 {
			a,c := p[i],p[(i+1)%48]
			brep_add_quad_mesh(&b,a,c,c+d,a+d,face.normal,id,2)
		} else {
			for j in 0 ..< 24 {
				k := 2*j
				shift := i == 48 ? Vec3_f64{} : d
				a,c := p[k],p[(k+2)%48]
				if i == 48 { a,c = c,a }
				brep_add_quad_mesh(&b,Vec3_f64{0,6,60}+shift,a+shift,p[k+1]+shift,c+shift,face.normal,id,2)
			}
		}
		face.mesh_index_count = u32(len(b.mesh_indices))-face.mesh_index_start
	}
	return brep_builder_serialize(&b,allocator)
}

bbox_union :: proc(a, b: BBox_f64) -> BBox_f64 {
	return BBox_f64{
		min = {min(a.min.x, b.min.x), min(a.min.y, b.min.y), min(a.min.z, b.min.z)},
		max = {max(a.max.x, b.max.x), max(a.max.y, b.max.y), max(a.max.z, b.max.z)},
	}
}
