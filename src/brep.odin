package main

import "core:fmt"
import "core:math"
import "core:mem"
import "core:mem/virtual"
import "core:slice"
import "core:strings"

BRP0_MAGIC :: u32(0x30505242) // "BRP0" little-endian
BRP0_VERSION :: u32(2)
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
	coedges:      []BRP0_CoEdge,
	edges:        []BRP0_Edge,
	nurbs_ctrls:  []BRP0_Nurbs_Ctrl,
	nurbs_knots:  []f64,
	mesh_verts:   []BRP0_Mesh_Vertex,
	mesh_indices: []u32,
	strings:      []u8,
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
}

// Immutable snapshot published atomically from worker/ingest to UI/renderer
Render_Snapshot :: struct {
	generation:    u64,
	arena:         virtual.Arena,
	model:         BRP0_Model,
	edge_verts:    []Edge_Vertex,
	comp_analysis: []Component_Analysis,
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
	for face in m.faces {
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

brep_node_parent_token :: proc(model: ^BRP0_Model, node_idx: int) -> string {
	if node_idx < 0 || node_idx >= len(model.nodes) {
		return ""
	}
	pidx := model.nodes[node_idx].parent_node
	if pidx == max(u32) || int(pidx) >= len(model.nodes) {
		return ""
	}
	return brep_component_token(model, int(model.nodes[pidx].component_idx))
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
}

brep_builder_add_string :: proc(b: ^BRP0_Builder, s: string) -> (offset: u32, length: u32) {
	offset = u32(len(b.strings))
	length = u32(len(s))
	append(&b.strings, ..transmute([]u8)s)
	return offset, length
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
		jd.edge_offsets = make([]u32, edge_count, context.temp_allocator)
		jd.edge_faces = make([]u32, edge_count, context.temp_allocator)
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
	s0, e0 := lane_range(edge_count)
	for ei in s0 ..< e0 {
		face_id := jd.edge_faces[ei]
		if face_id != max(u32) && int(face_id) < len(model.faces) {
			if brep_body_is_flat_only(model, model.faces[face_id].body_id) {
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
		running: u32 = 0
		for ei in 0 ..< edge_count {
			jd.edge_offsets[ei] = running
			running += jd.edge_counts[ei]
		}
		total_verts_u64 = u64(running)
		jd.total_verts = total_verts_u64
		if running > 0 {
			snap.edge_verts = make([]Edge_Vertex, int(running), arena_allocator(&snap.arena))
			verts_ptr_u64 = u64(uintptr(raw_data(snap.edge_verts)))
		}
	}

	lane_sync_u64(&verts_ptr_u64, 0)
	lane_sync_u64(&total_verts_u64, 0)

	if total_verts_u64 == 0 {
		return
	}

	out_verts := (cast([^]Edge_Vertex)uintptr(verts_ptr_u64))[:int(total_verts_u64)]

	// Phase 3: Parallel edge tessellation into disjoint output slices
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
			edge_flags := (edge.curve_type & 0xFFFF) | ((body_id & 0xFFFF) << 16)

			prev_pt := brep_eval_edge(model, edge, 0.0)
			for s in 1 ..= segs {
				t := f64(s) / f64(segs)
				next_pt := brep_eval_edge(model, edge, t)
				out_verts[base_out + (s - 1) * 2 + 0] = Edge_Vertex{
					pos     = {f32(prev_pt.x), f32(prev_pt.y), f32(prev_pt.z)},
					edge_id = u32(ei),
					face_id = face_id,
					flags   = edge_flags,
				}
				out_verts[base_out + (s - 1) * 2 + 1] = Edge_Vertex{
					pos     = {f32(next_pt.x), f32(next_pt.y), f32(next_pt.z)},
					edge_id = u32(ei),
					face_id = face_id,
					flags   = edge_flags,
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
}

Snapshot_Prep_Job_Data :: struct {
	snap:    ^Render_Snapshot,
	tess_jd: Tessellate_Job_Data,
}

spmd_analyze_components_job :: proc(snap: ^Render_Snapshot) {
	if snap == nil { return }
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
) -> (snap: ^Render_Snapshot, err: BRP0_Load_Error) {
	snap = new(Render_Snapshot, allocator)
	snap.generation = generation

	snap_reserve := max(uint(64 * mem.Megabyte), uint(len(raw_input)) * 4)
	if arena_err := arena_init(&snap.arena, snap_reserve); arena_err != .None {
		free(snap, allocator)
		return nil, .Buffer_Too_Small
	}

	snap_alloc := arena_allocator(&snap.arena)
	// Copy raw buffer into an 8-byte aligned slice owned by the snapshot's arena
	raw_copy, aerr := mem.alloc_bytes(len(raw_input), 8, snap_alloc)
	if aerr != .None {
		arena_destroy(&snap.arena)
		free(snap, allocator)
		return nil, .Buffer_Too_Small
	}
	mem.copy(raw_data(raw_copy), raw_data(raw_input), len(raw_input))

	model, load_err := brep_load_from_bytes(raw_copy)
	if load_err != .None {
		arena_destroy(&snap.arena)
		free(snap, allocator)
		return nil, load_err
	}
	snap.model = model
	snap.source_label = strings.clone(source_label, snap_alloc)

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

planar_project_point :: proc(basis: Planar_Basis, pt: Vec3_f64, tol: f64 = COPLANAR_TOL_MM) -> (p2: Vec2_f64, ok: bool) {
	d := pt - basis.origin
	dist := math.abs(dot64(d, basis.n))
	if dist > tol {
		return {}, false
	}
	return Vec2_f64{dot64(d, basis.u), dot64(d, basis.v)}, true
}

bbox2_expand_point :: proc(b: ^BBox2_f64, p: Vec2_f64, initialized: ^bool) {
	if !initialized^ {
		b.min = p
		b.max = p
		initialized^ = true
		return
	}
	if p.x < b.min.x {
		b.min.x = p.x
	}
	if p.y < b.min.y {
		b.min.y = p.y
	}
	if p.x > b.max.x {
		b.max.x = p.x
	}
	if p.y > b.max.y {
		b.max.y = p.y
	}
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
	two_pi := 2.0 * math.PI
	if is_ccw {
		span := normalize_angle_2pi(a1 - a0)
		if span <= 1e-12 {
			span = two_pi
		}
		rel := normalize_angle_2pi(card - a0)
		return rel > 1e-12 && rel < span - 1e-12
	}
	span := normalize_angle_2pi(a0 - a1)
	if span <= 1e-12 {
		span = two_pi
	}
	rel := normalize_angle_2pi(a0 - card)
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

brep_analyze_component :: proc(model: ^BRP0_Model, comp_idx: int) -> Component_Analysis {
	if comp_idx < 0 || comp_idx >= len(model.components) {
		return {}
	}
	comp := model.components[comp_idx]
	res := Component_Analysis{
		default_front_face = max(u32),
		default_back_face  = max(u32),
		has_score          = comp.score_body_count > 0,
	}
	if comp.flat_body_id == max(u32) || int(comp.flat_body_id) >= len(model.bodies) {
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

	if len(cand_axes) == 0 {
		res.rejection = .No_Parallel_Pair
		return res
	}

	best_valid := false
	best_has_engr := false
	best_area: f64 = -1.0
	any_parallel_pair := false

	for axis in cand_axes {
		has_pos := false
		has_neg := false
		d_max := f64(-1e30)
		d_min := f64(1e30)
		for fi in body.face_start ..< body.face_start + body.face_count {
			f := model.faces[fi]
			if Surface_Type(f.surface_type) != .Plane || f.loop_count == 0 { continue }
			fn, ok := normalize64(f.normal)
			if !ok { continue }
			dp := dot64(fn, axis)
			d := dot64(f.origin, axis)
			if dp > 0.9999 {
				if !has_pos || d > d_max { d_max = d }
				has_pos = true
			} else if dp < -0.9999 {
				if !has_neg || d < d_min { d_min = d }
				has_neg = true
			}
		}
		if !has_pos || !has_neg { continue }
		thickness := d_max - d_min
		if thickness <= 0.2 { continue }
		any_parallel_pair = true

		pos_fid := max(u32)
		neg_fid := max(u32)
		pos_best_area: f64 = -1.0
		neg_best_area: f64 = -1.0
		pos_area_sum: f64 = 0
		neg_area_sum: f64 = 0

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
					if !is_sliver {
						d := dot64(f.origin, axis)
						if d < d_min - 1e-2 || d > d_max + 1e-2 {
							axis_ok = false
						}
					}
				} else if adp <= 1e-3 {
					total_side_area += f.area
				} else {
					if is_sliver { continue }
					total_side_area += f.area
					if adp <= 0.10 {
						lat := thickness * (adp / math.sqrt(max(f64(1e-12), 1.0 - adp * adp)))
						if lat <= 0.35 {
							minor_angled_area += f.area
						} else {
							steep_angled_area += f.area
						}
					} else if adp <= 0.55 {
						steep_angled_area += f.area
					} else {
						// Heavy chamfer / bevel -> NOT lay-flattable
						axis_ok = false
					}
				}
			case .Cylinder:
				if is_sliver { continue }
				fn, ok := normalize64(f.normal)
				if !ok || math.abs(dot64(fn, axis)) <= 0.999 {
					axis_ok = false
				} else {
					total_side_area += f.area
				}
			case .Nurbs, .Other:
				if f.mesh_index_count < 3 {
					axis_ok = false
					break
				}
				d_lo := f64(1e30)
				d_hi := f64(-1e30)
				for ii in f.mesh_index_start ..< f.mesh_index_start + f.mesh_index_count {
					mv := model.mesh_verts[model.mesh_indices[ii]]
					pos := Vec3_f64{f64(mv.pos[0]), f64(mv.pos[1]), f64(mv.pos[2])}
					d := dot64(pos, axis)
					if d < d_lo { d_lo = d }
					if d > d_hi { d_hi = d }
				}
				max_tri_dp: f64 = 0.0
				has_valid_tri := false
				for ti := f.mesh_index_start; ti + 2 < f.mesh_index_start + f.mesh_index_count; ti += 3 {
					mv0 := model.mesh_verts[model.mesh_indices[ti + 0]]
					mv1 := model.mesh_verts[model.mesh_indices[ti + 1]]
					mv2 := model.mesh_verts[model.mesh_indices[ti + 2]]
					p0 := Vec3_f64{f64(mv0.pos[0]), f64(mv0.pos[1]), f64(mv0.pos[2])}
					p1 := Vec3_f64{f64(mv1.pos[0]), f64(mv1.pos[1]), f64(mv1.pos[2])}
					p2 := Vec3_f64{f64(mv2.pos[0]), f64(mv2.pos[1]), f64(mv2.pos[2])}
					cr := cross64(p1 - p0, p2 - p0)
					cr_len := length64(cr)
					if cr_len > 1e-10 {
						has_valid_tri = true
						tn := cr / cr_len
						dp := math.abs(dot64(tn, axis))
						if dp > max_tri_dp {
							max_tri_dp = dp
						}
					}
				}
				if !has_valid_tri {
					for ii in f.mesh_index_start ..< f.mesh_index_start + f.mesh_index_count {
						mv := model.mesh_verts[model.mesh_indices[ii]]
						vn, ok_v := normalize64({f64(mv.normal[0]), f64(mv.normal[1]), f64(mv.normal[2])})
						if !ok_v {
							axis_ok = false
							break
						}
						dp := math.abs(dot64(vn, axis))
						if dp > max_tri_dp {
							max_tri_dp = dp
						}
					}
				}
				if axis_ok && max_tri_dp > 0.025 {
					if max_tri_dp <= 0.15 {
						dh := max(f64(0), d_hi - d_lo)
						lat_excursion := dh * (max_tri_dp / math.sqrt(max(f64(1e-12), 1.0 - max_tri_dp * max_tri_dp)))
						if lat_excursion > 0.05 {
							axis_ok = false
						}
					} else {
						axis_ok = false
					}
				}
				if axis_ok {
					total_side_area += f.area
				}
			case .Cone, .Sphere, .Torus:
				axis_ok = false
			}
			if !axis_ok { break }
		}
		if axis_ok && (minor_angled_area + steep_angled_area) > 0 {
			face_area_diff_frac := math.abs(pos_area_sum - neg_area_sum) / max(plate_area, 1e-9)
			if face_area_diff_frac > 0.02 ||
			   total_side_area <= 0 ||
			   (minor_angled_area + steep_angled_area) > 0.25 * total_side_area ||
			   steep_angled_area > 0.03 * total_side_area ||
			   steep_angled_area > 0.02 * plate_area {
				axis_ok = false
			}
		}
		if !axis_ok { continue }

		// Count -0.1mm engraving faces on +axis and -axis sides
		pos_engr: u32 = 0
		neg_engr: u32 = 0
		for fi in body.face_start ..< body.face_start + body.face_count {
			f := model.faces[fi]
			if Surface_Type(f.surface_type) != .Plane || f.loop_count == 0 { continue }
			fn, ok := normalize64(f.normal)
			if !ok { continue }
			dp := dot64(fn, axis)
			d := dot64(f.origin, axis)
			if dp > 0.999 && math.abs((d_max - d) - ENGRAVE_DEPTH_MM) <= ENGRAVE_DEPTH_TOL_MM {
				pos_engr += 1
			} else if dp < -0.999 && math.abs((d - d_min) - ENGRAVE_DEPTH_MM) <= ENGRAVE_DEPTH_TOL_MM {
				neg_engr += 1
			}
		}

		total_engr := pos_engr + neg_engr
		cand_has_engr := total_engr > 0
		cand_area := max(pos_area_sum, neg_area_sum)
		better := !best_valid || (cand_has_engr && !best_has_engr) || (cand_has_engr == best_has_engr && cand_area > best_area)
		if better {
			best_valid = true
			best_has_engr = cand_has_engr
			best_area = cand_area

			use_pos_front := false
			if pos_engr > 0 && neg_engr == 0 {
				use_pos_front = true
			} else if neg_engr > 0 && pos_engr == 0 {
				use_pos_front = false
			} else {
				// World +Z wins (deterministic tie-break +Y, +X)
				if math.abs(axis.z) > 1e-6 {
					use_pos_front = axis.z > 0
				} else if math.abs(axis.y) > 1e-6 {
					use_pos_front = axis.y > 0
				} else {
					use_pos_front = axis.x >= 0
				}
			}

			res.lay_flattable = true
			res.rejection = .None
			res.thickness_mm = thickness
			res.default_front_face = use_pos_front ? pos_fid : neg_fid
			res.default_back_face = use_pos_front ? neg_fid : pos_fid
			res.front_normal = use_pos_front ? axis : -axis
			res.engrave_face_count = use_pos_front ? pos_engr : neg_engr
			res.has_engrave = res.engrave_face_count > 0
		}
	}

	if !best_valid {
		res.rejection = any_parallel_pair ? .Angled_Or_Curved_Faces : .No_Parallel_Pair
	}
	return res
}

brep_analyze_all_components :: proc(snap: ^Render_Snapshot) {
	if snap == nil { return }
	n := len(snap.model.components)
	if n == 0 {
		snap.comp_analysis = nil
		return
	}
	snap.comp_analysis = make([]Component_Analysis, n, arena_allocator(&snap.arena))
	for ci in 0 ..< n {
		snap.comp_analysis[ci] = brep_analyze_component(&snap.model, ci)
	}
}

planar_project_point_on_plane :: proc(basis: Planar_Basis, plane_origin: Vec3_f64, pt: Vec3_f64, tol: f64 = COPLANAR_TOL_MM) -> (p2: Vec2_f64, ok: bool) {
	if math.abs(dot64(pt - plane_origin, basis.n)) > tol {
		return {}, false
	}
	d := pt - basis.origin
	return Vec2_f64{dot64(d, basis.u), dot64(d, basis.v)}, true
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
	if depth < NURBS_MAX_SUBDIV_DEPTH && (err > ctx.tol_mm || sharp_turn) {
		if !nurbs_subdiv_span(ctx, u0, um, p0, pm, depth + 1) { return false }
		if !nurbs_subdiv_span(ctx, um, u1, pm, p1, depth + 1) { return false }
		return true
	}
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
) -> (pts: []Vec2_f64, ok: bool) {
	out := make([dynamic]Vec2_f64, 0, 32, context.temp_allocator)
	ctx := Nurbs_Subdiv_Ctx{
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
		dth := max(f64(1e-3), 2.0 * math.acos(cos_v))
		segs := clamp(int(math.ceil(2.0 * math.PI / dth)), 32, 1024)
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
		cnt := len(out)
		for i := 0; i < cnt / 2; i += 1 {
			out[i], out[cnt - 1 - i] = out[cnt - 1 - i], out[i]
		}
	}
	res := make([]Vec2_f64, len(out), allocator)
	copy(res, out[:])
	return res, true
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
	if depth < 8 && max_err > 0.01 {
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
		cnt := len(out)
		for i := 0; i < cnt / 2; i += 1 {
			out[i], out[cnt - 1 - i] = out[cnt - 1 - i], out[i]
		}
		for &bz in out {
			bz.p0, bz.p1 = bz.p1, bz.p0
			bz.c1, bz.c2 = bz.c2, bz.c1
		}
	}
	res := make([]Cubic_Bezier_2D, len(out), allocator)
	copy(res, out[:])
	return res, true
}

proj_segment_reverse :: proc(s: ^Proj_Segment) {
	switch s.kind {
	case .Line:
		s.p0, s.p1 = s.p1, s.p0
	case .Arc:
		s.p0, s.p1 = s.p1, s.p0
		s.start_angle, s.end_angle = s.end_angle, s.start_angle
		s.is_ccw = !s.is_ccw
	case .Polyline:
		s.p0, s.p1 = s.p1, s.p0
		n := len(s.points)
		for i := 0; i < n / 2; i += 1 {
			s.points[i], s.points[n - 1 - i] = s.points[n - 1 - i], s.points[i]
		}
	case .Cubic_Bezier:
		s.p0, s.p1 = s.p1, s.p0
		s.c1, s.c2 = s.c2, s.c1
	case .Circle:
		s.is_ccw = !s.is_ccw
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
	if int(face_id) >= len(model.faces) {
		return .Invalid_Face_ID
	}
	face := model.faces[face_id]
	if Surface_Type(face.surface_type) != .Plane {
		return .Face_Not_Planar
	}
	plane_origin := face.origin

	for li in face.loop_start ..< face.loop_start + face.loop_count {
		lp := model.loops[li]
		pl := Proj_Loop{
			is_outer = lp.is_outer != 0,
			layer    = layer,
			group_id = group_id,
			segments = make([dynamic]Proj_Segment, allocator),
		}

		for ci in lp.coedge_start ..< lp.coedge_start + lp.coedge_count {
			ce := model.coedges[ci]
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
				append(&pl.segments, Proj_Segment{
					kind = .Line,
					p0   = p0,
					p1   = p1,
				})

			case .Arc:
				c2, okc := planar_project_point_on_plane(basis, plane_origin, edge.p0)
				if !okc {
					return .Non_Coplanar_Point
				}
				arc_n, ok_an := normalize64(edge.p1)
				if !ok_an || math.abs(math.abs(dot64(arc_n, basis.n)) - 1.0) > 1e-4 {
					return .Non_Coplanar_Point
				}
				same_normal := dot64(arc_n, basis.n) >= 0.0

				sp3 := brep_eval_edge(model, edge, opposed ? 1.0 : 0.0)
				ep3 := brep_eval_edge(model, edge, opposed ? 0.0 : 1.0)
				p0, ok0 := planar_project_point_on_plane(basis, plane_origin, sp3)
				p1, ok1 := planar_project_point_on_plane(basis, plane_origin, ep3)
				if !ok0 || !ok1 {
					return .Non_Coplanar_Point
				}

				a0 := normalize_angle_2pi(math.atan2(p0.y - c2.y, p0.x - c2.x))
				a1 := normalize_angle_2pi(math.atan2(p1.y - c2.y, p1.x - c2.x))
				is_ccw := same_normal != opposed

				bbox2_expand_arc(&proj.bbox, c2, edge.radius, a0, a1, is_ccw, bbox_init)
				append(&pl.segments, Proj_Segment{
					kind        = .Arc,
					p0          = p0,
					p1          = p1,
					center      = c2,
					radius      = edge.radius,
					start_angle = a0,
					end_angle   = a1,
					is_ccw      = is_ccw,
				})

			case .Circle:
				c2, okc := planar_project_point_on_plane(basis, plane_origin, edge.p0)
				if !okc {
					return .Non_Coplanar_Point
				}
				circ_n, ok_cn := normalize64(edge.p1)
				if !ok_cn || math.abs(math.abs(dot64(circ_n, basis.n)) - 1.0) > 1e-4 {
					return .Non_Coplanar_Point
				}
				same_normal := dot64(circ_n, basis.n) >= 0.0
				is_ccw := same_normal != opposed

				bbox2_expand_point(&proj.bbox, Vec2_f64{c2.x - edge.radius, c2.y - edge.radius}, bbox_init)
				bbox2_expand_point(&proj.bbox, Vec2_f64{c2.x + edge.radius, c2.y + edge.radius}, bbox_init)
				append(&pl.segments, Proj_Segment{
					kind   = .Circle,
					center = c2,
					radius = edge.radius,
					is_ccw = is_ccw,
				})

			case .Ellipse:
				pts, okp := brep_tessellate_curve_2d(model, edge, basis, plane_origin, true, opposed, NURBS_CHORD_TOL_MM, allocator)
				if !okp {
					return .Non_Coplanar_Point
				}
				for pt in pts {
					bbox2_expand_point(&proj.bbox, pt, bbox_init)
				}
				append(&pl.segments, Proj_Segment{
					kind   = .Polyline,
					p0     = pts[0],
					p1     = pts[len(pts) - 1],
					points = pts,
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

score_segment_duplicate :: proc(loops: []Proj_Loop, cand: Proj_Segment, cand_mid: Vec2_f64) -> bool {
	for lp in loops {
		if lp.layer != .Score || len(lp.segments) == 0 { continue }
		ex := lp.segments[0]
		if ex.kind != cand.kind { continue }
		switch cand.kind {
		case .Line:
			if (score_pt_near(ex.p0, cand.p0) && score_pt_near(ex.p1, cand.p1)) ||
			   (score_pt_near(ex.p0, cand.p1) && score_pt_near(ex.p1, cand.p0)) {
				return true
			}
		case .Circle:
			if score_pt_near(ex.center, cand.center) && math.abs(ex.radius - cand.radius) <= 1e-2 {
				return true
			}
		case .Arc:
			if score_pt_near(ex.center, cand.center) && math.abs(ex.radius - cand.radius) <= 1e-2 {
				span := ex.is_ccw ? normalize_angle_2pi(ex.end_angle - ex.start_angle) : normalize_angle_2pi(ex.start_angle - ex.end_angle)
				mid_a := ex.is_ccw ? (ex.start_angle + 0.5 * span) : (ex.start_angle - 0.5 * span)
				ex_mid := Vec2_f64{ex.center.x + ex.radius * math.cos(mid_a), ex.center.y + ex.radius * math.sin(mid_a)}
				if score_pt_near(ex_mid, cand_mid) &&
				   ((score_pt_near(ex.p0, cand.p0) && score_pt_near(ex.p1, cand.p1)) ||
				    (score_pt_near(ex.p0, cand.p1) && score_pt_near(ex.p1, cand.p0))) {
					return true
				}
			}
		case .Polyline:
			if len(ex.points) == len(cand.points) && len(ex.points) >= 2 {
				ex_mid := ex.points[len(ex.points) / 2]
				if score_pt_near(ex_mid, cand_mid) &&
				   ((score_pt_near(ex.p0, cand.p0) && score_pt_near(ex.p1, cand.p1)) ||
				    (score_pt_near(ex.p0, cand.p1) && score_pt_near(ex.p1, cand.p0))) {
					return true
				}
			}
		case .Cubic_Bezier:
			if (score_pt_near(ex.p0, cand.p0) && score_pt_near(ex.c1, cand.c1) &&
			    score_pt_near(ex.c2, cand.c2) && score_pt_near(ex.p1, cand.p1)) ||
			   (score_pt_near(ex.p0, cand.p1) && score_pt_near(ex.c1, cand.c2) &&
			    score_pt_near(ex.c2, cand.c1) && score_pt_near(ex.p1, cand.p0)) {
				return true
			}
		}
	}
	return false
}

project_component_flat :: proc(
	model: ^BRP0_Model,
	comp_idx: int,
	analysis: Component_Analysis,
	flipped_side: bool,
	allocator := context.temp_allocator,
) -> (proj: Proj_Face_2D, err: Project_Error) {
	if comp_idx < 0 || comp_idx >= len(model.components) || !analysis.lay_flattable {
		return {}, .Face_Not_Planar
	}
	comp := model.components[comp_idx]
	if comp.flat_body_id == max(u32) || int(comp.flat_body_id) >= len(model.bodies) {
		return {}, .Invalid_Face_ID
	}

	front_fid := flipped_side ? analysis.default_back_face : analysis.default_front_face
	back_fid := flipped_side ? analysis.default_front_face : analysis.default_back_face
	front_n := flipped_side ? -analysis.front_normal : analysis.front_normal

	if int(front_fid) >= len(model.faces) || int(back_fid) >= len(model.faces) {
		return {}, .Invalid_Face_ID
	}

	front_face := model.faces[front_fid]
	basis, ok_basis := planar_basis_from_face(front_face)
	if !ok_basis {
		return {}, .Degenerate_Face_Normal
	}
	// Ensure basis.n strictly matches front_n
	if dot64(basis.n, front_n) < 0 {
		basis.n = -basis.n
		basis.v = cross64(basis.n, basis.u)
	}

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
	for sbi in comp.score_body_start ..< comp.score_body_start + comp.score_body_count {
		sb := model.bodies[sbi]
		seen_edges := make([dynamic]u32, 0, 32, context.temp_allocator)
		for fi in sb.face_start ..< sb.face_start + sb.face_count {
			f := model.faces[fi]
			for li in f.loop_start ..< f.loop_start + f.loop_count {
				lp := model.loops[li]
				for ci in lp.coedge_start ..< lp.coedge_start + lp.coedge_count {
					eid := model.coedges[ci].edge_id
					already := false
					for se in seen_edges {
						if se == eid { already = true; break }
					}
					if already { continue }
					append(&seen_edges, eid)

					edge := model.edges[eid]
					switch Curve_Type(edge.curve_type) {
					case .Line:
						p0 := planar_project_point_ortho(basis, edge.p0)
						p1 := planar_project_point_ortho(basis, edge.p1)
						if math.hypot(p1.x - p0.x, p1.y - p0.y) <= 1e-3 { continue }
						seg := Proj_Segment{kind = .Line, p0 = p0, p1 = p1}
						if score_segment_duplicate(proj.loops[:], seg, (p0 + p1) * 0.5) { continue }
						bbox2_expand_point(&proj.bbox, p0, &bbox_init)
						bbox2_expand_point(&proj.bbox, p1, &bbox_init)
						slp := Proj_Loop{is_outer = true, is_open = true, layer = .Score, group_id = sbi, segments = make([dynamic]Proj_Segment, 0, 1, allocator)}
						append(&slp.segments, seg)
						append(&proj.loops, slp)

					case .Arc:
						arc_n, ok_an := normalize64(edge.p1)
						if ok_an && math.abs(math.abs(dot64(arc_n, basis.n)) - 1.0) <= 1e-4 {
							c2 := planar_project_point_ortho(basis, edge.p0)
							p0 := planar_project_point_ortho(basis, brep_eval_edge(model, edge, 0.0))
							p1 := planar_project_point_ortho(basis, brep_eval_edge(model, edge, 1.0))
							mid := planar_project_point_ortho(basis, brep_eval_edge(model, edge, 0.5))
							a0 := normalize_angle_2pi(math.atan2(p0.y - c2.y, p0.x - c2.x))
							a1 := normalize_angle_2pi(math.atan2(p1.y - c2.y, p1.x - c2.x))
							is_ccw := dot64(arc_n, basis.n) >= 0.0
							seg := Proj_Segment{kind = .Arc, p0 = p0, p1 = p1, center = c2, radius = edge.radius, start_angle = a0, end_angle = a1, is_ccw = is_ccw}
							if score_segment_duplicate(proj.loops[:], seg, mid) { continue }
							bbox2_expand_arc(&proj.bbox, c2, edge.radius, a0, a1, is_ccw, &bbox_init)
							slp := Proj_Loop{is_outer = true, is_open = true, layer = .Score, group_id = sbi, segments = make([dynamic]Proj_Segment, 0, 1, allocator)}
							append(&slp.segments, seg)
							append(&proj.loops, slp)
						} else {
							segs := brep_edge_segment_count(edge)
							pts := make([]Vec2_f64, segs + 1, context.temp_allocator)
							collapsed := true
							for s in 0 ..= segs {
								pts[s] = planar_project_point_ortho(basis, brep_eval_edge(model, edge, f64(s) / f64(segs)))
								if s > 0 && math.hypot(pts[s].x - pts[0].x, pts[s].y - pts[0].y) > 1e-3 { collapsed = false }
							}
							if collapsed { continue }
							cand := Proj_Segment{kind = .Polyline, p0 = pts[0], p1 = pts[len(pts) - 1], points = pts}
							if score_segment_duplicate(proj.loops[:], cand, pts[len(pts) / 2]) { continue }
							owned_pts := make([]Vec2_f64, len(pts), allocator)
							copy(owned_pts, pts)
							cand.points = owned_pts
							for pt in owned_pts { bbox2_expand_point(&proj.bbox, pt, &bbox_init) }
							slp := Proj_Loop{is_outer = true, is_open = true, layer = .Score, group_id = sbi, segments = make([dynamic]Proj_Segment, 0, 1, allocator)}
							append(&slp.segments, cand)
							append(&proj.loops, slp)
						}

					case .Circle:
						circ_n, ok_cn := normalize64(edge.p1)
						if ok_cn && math.abs(math.abs(dot64(circ_n, basis.n)) - 1.0) <= 1e-4 {
							c2 := planar_project_point_ortho(basis, edge.p0)
							is_ccw := dot64(circ_n, basis.n) >= 0.0
							seg := Proj_Segment{kind = .Circle, center = c2, radius = edge.radius, is_ccw = is_ccw}
							if score_segment_duplicate(proj.loops[:], seg, c2) { continue }
							bbox2_expand_point(&proj.bbox, Vec2_f64{c2.x - edge.radius, c2.y - edge.radius}, &bbox_init)
							bbox2_expand_point(&proj.bbox, Vec2_f64{c2.x + edge.radius, c2.y + edge.radius}, &bbox_init)
							slp := Proj_Loop{is_outer = true, is_open = false, layer = .Score, group_id = sbi, segments = make([dynamic]Proj_Segment, 0, 1, allocator)}
							append(&slp.segments, seg)
							append(&proj.loops, slp)
						} else {
							segs := brep_edge_segment_count(edge)
							pts := make([]Vec2_f64, segs + 1, context.temp_allocator)
							collapsed := true
							for s in 0 ..= segs {
								pts[s] = planar_project_point_ortho(basis, brep_eval_edge(model, edge, f64(s) / f64(segs)))
								if s > 0 && math.hypot(pts[s].x - pts[0].x, pts[s].y - pts[0].y) > 1e-3 { collapsed = false }
							}
							if collapsed { continue }
							cand := Proj_Segment{kind = .Polyline, p0 = pts[0], p1 = pts[len(pts) - 1], points = pts}
							if score_segment_duplicate(proj.loops[:], cand, pts[len(pts) / 2]) { continue }
							owned_pts := make([]Vec2_f64, len(pts), allocator)
							copy(owned_pts, pts)
							cand.points = owned_pts
							for pt in owned_pts { bbox2_expand_point(&proj.bbox, pt, &bbox_init) }
							slp := Proj_Loop{is_outer = true, is_open = true, layer = .Score, group_id = sbi, segments = make([dynamic]Proj_Segment, 0, 1, allocator)}
							append(&slp.segments, cand)
							append(&proj.loops, slp)
						}

					case .Ellipse:
						pts, okp := brep_tessellate_curve_2d(model, edge, basis, {}, false, false, NURBS_CHORD_TOL_MM, context.temp_allocator)
						if !okp { continue }
						collapsed := true
						for i in 1 ..< len(pts) {
							if math.hypot(pts[i].x - pts[0].x, pts[i].y - pts[0].y) > 1e-3 { collapsed = false; break }
						}
						if collapsed { continue }
						cand := Proj_Segment{kind = .Polyline, p0 = pts[0], p1 = pts[len(pts) - 1], points = pts}
						if score_segment_duplicate(proj.loops[:], cand, pts[len(pts) / 2]) { continue }
						owned_pts := make([]Vec2_f64, len(pts), allocator)
						copy(owned_pts, pts)
						cand.points = owned_pts
						for pt in owned_pts { bbox2_expand_point(&proj.bbox, pt, &bbox_init) }
						slp := Proj_Loop{is_outer = true, is_open = true, layer = .Score, group_id = sbi, segments = make([dynamic]Proj_Segment, 0, 1, allocator)}
						append(&slp.segments, cand)
						append(&proj.loops, slp)

					case .Nurbs:
						bzs, okb := brep_nurbs_to_cubic_beziers_2d(model, edge, basis, {}, false, false, context.temp_allocator)
						if !okb { continue }
						for bz in bzs {
							span_max := max(
								math.hypot(bz.p1.x - bz.p0.x, bz.p1.y - bz.p0.y),
								max(math.hypot(bz.c1.x - bz.p0.x, bz.c1.y - bz.p0.y), math.hypot(bz.c2.x - bz.p0.x, bz.c2.y - bz.p0.y)),
							)
							if span_max <= 1e-3 { continue }
							cand := Proj_Segment{kind = .Cubic_Bezier, p0 = bz.p0, c1 = bz.c1, c2 = bz.c2, p1 = bz.p1}
							mid := cubic_bezier_eval(bz.p0, bz.c1, bz.c2, bz.p1, 0.5)
							if score_segment_duplicate(proj.loops[:], cand, mid) { continue }
							bbox2_expand_cubic_bezier(&proj.bbox, bz.p0, bz.c1, bz.c2, bz.p1, &bbox_init)
							slp := Proj_Loop{is_outer = true, is_open = true, layer = .Score, group_id = sbi, segments = make([dynamic]Proj_Segment, 0, 1, allocator)}
							append(&slp.segments, cand)
							append(&proj.loops, slp)
						}
					}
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

	for li in face.loop_start ..< face.loop_start + face.loop_count {
		lp := model.loops[li]
		pl := Proj_Loop{
			is_outer = lp.is_outer != 0,
			segments = make([dynamic]Proj_Segment, allocator),
		}

		for ci in lp.coedge_start ..< lp.coedge_start + lp.coedge_count {
			ce := model.coedges[ci]
			edge := model.edges[ce.edge_id]
			opposed := ce.is_opposed_to_edge != 0

			switch Curve_Type(edge.curve_type) {
			case .Line:
				sp3 := opposed ? edge.p1 : edge.p0
				ep3 := opposed ? edge.p0 : edge.p1
				p0, ok0 := planar_project_point(basis, sp3)
				p1, ok1 := planar_project_point(basis, ep3)
				if !ok0 || !ok1 {
					return {}, .Non_Coplanar_Point
				}
				bbox2_expand_point(&proj.bbox, p0, &bbox_init)
				bbox2_expand_point(&proj.bbox, p1, &bbox_init)
				append(&pl.segments, Proj_Segment{
					kind = .Line,
					p0   = p0,
					p1   = p1,
				})

			case .Arc:
				c2, okc := planar_project_point(basis, edge.p0)
				if !okc {
					return {}, .Non_Coplanar_Point
				}
				arc_n, ok_an := normalize64(edge.p1)
				if !ok_an {
					return {}, .Non_Coplanar_Point
				}
				if math.abs(math.abs(dot64(arc_n, basis.n)) - 1.0) > 1e-4 {
					return {}, .Non_Coplanar_Point
				}
				same_normal := dot64(arc_n, basis.n) >= 0.0

				sp3 := brep_eval_edge(model, edge, opposed ? 1.0 : 0.0)
				ep3 := brep_eval_edge(model, edge, opposed ? 0.0 : 1.0)
				p0, ok0 := planar_project_point(basis, sp3)
				p1, ok1 := planar_project_point(basis, ep3)
				if !ok0 || !ok1 {
					return {}, .Non_Coplanar_Point
				}

				a0 := normalize_angle_2pi(math.atan2(p0.y - c2.y, p0.x - c2.x))
				a1 := normalize_angle_2pi(math.atan2(p1.y - c2.y, p1.x - c2.x))
				is_ccw := same_normal != opposed

				bbox2_expand_arc(&proj.bbox, c2, edge.radius, a0, a1, is_ccw, &bbox_init)
				append(&pl.segments, Proj_Segment{
					kind        = .Arc,
					p0          = p0,
					p1          = p1,
					center      = c2,
					radius      = edge.radius,
					start_angle = a0,
					end_angle   = a1,
					is_ccw      = is_ccw,
				})

			case .Circle:
				c2, okc := planar_project_point(basis, edge.p0)
				if !okc {
					return {}, .Non_Coplanar_Point
				}
				circ_n, ok_cn := normalize64(edge.p1)
				if !ok_cn || math.abs(math.abs(dot64(circ_n, basis.n)) - 1.0) > 1e-4 {
					return {}, .Non_Coplanar_Point
				}
				same_normal := dot64(circ_n, basis.n) >= 0.0
				is_ccw := same_normal != opposed

				// Exact circle bounds (all 4 cardinals)
				bbox2_expand_point(&proj.bbox, Vec2_f64{c2.x - edge.radius, c2.y - edge.radius}, &bbox_init)
				bbox2_expand_point(&proj.bbox, Vec2_f64{c2.x + edge.radius, c2.y + edge.radius}, &bbox_init)
				append(&pl.segments, Proj_Segment{
					kind   = .Circle,
					center = c2,
					radius = edge.radius,
					is_ccw = is_ccw,
				})

			case .Ellipse:
				pts, okp := brep_tessellate_curve_2d(model, edge, basis, basis.origin, true, opposed, NURBS_CHORD_TOL_MM, allocator)
				if !okp {
					return {}, .Non_Coplanar_Point
				}
				for p2 in pts {
					bbox2_expand_point(&proj.bbox, p2, &bbox_init)
				}
				append(&pl.segments, Proj_Segment{
					kind   = .Polyline,
					p0     = pts[0],
					p1     = pts[len(pts) - 1],
					points = pts,
				})

			case .Nurbs:
				bzs, okb := brep_nurbs_to_cubic_beziers_2d(model, edge, basis, basis.origin, true, opposed, context.temp_allocator)
				if !okb {
					return {}, .Non_Coplanar_Point
				}
				for bz in bzs {
					bbox2_expand_cubic_bezier(&proj.bbox, bz.p0, bz.c1, bz.c2, bz.p1, &bbox_init)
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

	if !bbox_init {
		return {}, .Empty_Face
	}
	return proj, .None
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

// --- Multi-Body Unarranged Assembly Sample & Git-Diff Revision Pairs ---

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

// Builds a multi-part unarranged cabinet assembly (revision 1 or 2 for git-diff demonstration)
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
	relink_hover_comp: u32,
	relink_hover_body: u32,
	bar_collapsed:     bool,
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

brep_component_local_dims :: proc(snap: ^Render_Snapshot, comp_idx: int, body_idx: int, sig: Body_Invariant_Sig) -> (w, h, t: f64) {
	if snap != nil && comp_idx >= 0 && comp_idx < len(snap.comp_analysis) && snap.comp_analysis[comp_idx].lay_flattable {
		ca := snap.comp_analysis[comp_idx]
		if proj, perr := project_component_flat(&snap.model, comp_idx, ca, false, context.temp_allocator); perr == .None {
			return proj.bbox.max.x - proj.bbox.min.x, proj.bbox.max.y - proj.bbox.min.y, ca.thickness_mm
		}
	}
	return brep_body_local_dims(&snap.model, body_idx, sig)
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

	pw, ph, pt := brep_component_local_dims(prev_snap, prev_ci, p_bi, psig)
	cw, ch, ct := brep_component_local_dims(curr_snap, curr_ci, c_bi, csig)
	// Align canonical 2D extents when aspect rotated 90 deg in plane
	if math.abs(cw - ph) + math.abs(ch - pw) + 1.0 < math.abs(cw - pw) + math.abs(ch - ph) {
		cw, ch = ch, cw
	}
	dw = cw - pw
	dh = ch - ph
	dt = ct - pt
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
			if matched_pi < 0 {
				for pi in 0 ..< len(pm.components) {
					if !prev_leaf[pi] || prev_matched[pi] { continue }
					if brep_component_name(pm, pi) == cname {
						matched_pi = pi
						break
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
				if c_pri >= 0 { cw, ch_dim, ct_dim = brep_component_local_dims(curr_snap, ci, c_pri, csig) }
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
			pg_id, is_laid := find_laid_group(vs, len(ctok) > 0 ? ctok : ptok, pname, u32(matched_pi), (p_disp_bi >= 0) ? u32(p_disp_bi) : max(u32))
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
			if p_pri >= 0 { pw, ph_dim, pt_dim = brep_component_local_dims(prev_snap, pi, p_pri, psig) }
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

// --- SoA String Pool, Deduplicated SoA Projection Pool & Pure-POD Flat_Item ---

STR_ID_NONE  :: u32(0)
PROJ_ID_NONE :: u32(0)

String_Pool :: struct {
	allocator: mem.Allocator,
	hashes:    [dynamic]u64,
	offsets:   [dynamic]u32,
	lengths:   [dynamic]u32,
	bytes:     [dynamic]u8,
}

str_pool_init :: proc(sp: ^String_Pool, allocator := context.allocator) {
	sp^ = String_Pool{
		allocator = allocator,
		hashes    = make([dynamic]u64, 0, 32, allocator),
		offsets   = make([dynamic]u32, 0, 32, allocator),
		lengths   = make([dynamic]u32, 0, 32, allocator),
		bytes     = make([dynamic]u8, 0, 512, allocator),
	}
}

str_pool_destroy :: proc(sp: ^String_Pool) {
	delete(sp.hashes)
	delete(sp.offsets)
	delete(sp.lengths)
	delete(sp.bytes)
	sp^ = String_Pool{}
}

str_pool_clear :: proc(sp: ^String_Pool) {
	clear(&sp.hashes)
	clear(&sp.offsets)
	clear(&sp.lengths)
	clear(&sp.bytes)
}

str_pool_clone :: proc(src: ^String_Pool, allocator := context.allocator) -> String_Pool {
	dst: String_Pool
	str_pool_init(&dst, allocator)
	if len(src.hashes) > 0 {
		resize(&dst.hashes, len(src.hashes))
		copy(dst.hashes[:], src.hashes[:])
		resize(&dst.offsets, len(src.offsets))
		copy(dst.offsets[:], src.offsets[:])
		resize(&dst.lengths, len(src.lengths))
		copy(dst.lengths[:], src.lengths[:])
	}
	if len(src.bytes) > 0 {
		resize(&dst.bytes, len(src.bytes))
		copy(dst.bytes[:], src.bytes[:])
	}
	return dst
}

str_pool_get :: proc(sp: ^String_Pool, id: u32) -> string {
	if sp == nil || id == STR_ID_NONE {
		return ""
	}
	idx := int(id) - 1
	if idx < 0 || idx >= len(sp.offsets) {
		return ""
	}
	off := int(sp.offsets[idx])
	ln := int(sp.lengths[idx])
	if off < 0 || ln <= 0 || off + ln > len(sp.bytes) {
		return ""
	}
	return string(sp.bytes[off : off + ln])
}

str_pool_intern :: proc(sp: ^String_Pool, s: string) -> u32 {
	if len(s) == 0 {
		return STR_ID_NONE
	}
	h := hash_bytes_simd(transmute([]u8)s)
	search_from := 0
	for {
		hit := simd_find_u64(sp.hashes[:], h, search_from)
		if hit < 0 {
			break
		}
		if int(sp.lengths[hit]) == len(s) {
			off := int(sp.offsets[hit])
			if off + len(s) <= len(sp.bytes) && mem.compare(sp.bytes[off : off + len(s)], transmute([]u8)s) == 0 {
				return u32(hit + 1)
			}
		}
		search_from = hit + 1
	}
	off := u32(len(sp.bytes))
	ln := u32(len(s))
	old_len := len(sp.bytes)
	resize(&sp.bytes, old_len + int(ln))
	mem.copy(&sp.bytes[old_len], raw_data(s), int(ln))
	append(&sp.hashes, h)
	append(&sp.offsets, off)
	append(&sp.lengths, ln)
	return u32(len(sp.hashes))
}

Packed_Proj_Loop :: struct {
	seg_start: u32,
	seg_count: u32,
	group_id:  u32,
	is_outer:  u8,
	is_open:   u8,
	layer:     u8,
	_pad:      u8,
}
#assert(size_of(Packed_Proj_Loop) == 16)

Packed_Proj_Seg :: struct {
	p0:          Vec2_f64,
	p1:          Vec2_f64,
	c1:          Vec2_f64,
	c2:          Vec2_f64,
	center:      Vec2_f64,
	radius:      f64,
	start_angle: f64,
	end_angle:   f64,
	pt_start:    u32,
	pt_count:    u32,
	kind:        u8, // Proj_Seg_Kind
	is_ccw:      u8,
	_pad:        [6]u8,
}
#assert(size_of(Packed_Proj_Seg) == 120)

Proj_Pool :: struct {
	allocator:  mem.Allocator,
	next_id:    u32,
	// Per-projection SoA (indexed by slot)
	ids:        [dynamic]u32,
	hashes:     [dynamic]u64,
	face_ids:   [dynamic]u32,
	bases:      [dynamic]Planar_Basis,
	bboxes:     [dynamic]BBox2_f64,
	loop_start: [dynamic]u32,
	loop_count: [dynamic]u32,
	// O(1) stable proj_id -> slot mapping (0 unused, -1 if freed)
	id_to_slot: [dynamic]i32,
	// Contiguous flattened immutable geometry
	loops:      [dynamic]Packed_Proj_Loop,
	segs:       [dynamic]Packed_Proj_Seg,
	pts_x:      [dynamic]f64,
	pts_y:      [dynamic]f64,
}

proj_pool_init :: proc(pp: ^Proj_Pool, allocator := context.allocator) {
	pp^ = Proj_Pool{
		allocator  = allocator,
		ids        = make([dynamic]u32, 0, 32, allocator),
		hashes     = make([dynamic]u64, 0, 32, allocator),
		face_ids   = make([dynamic]u32, 0, 32, allocator),
		bases      = make([dynamic]Planar_Basis, 0, 32, allocator),
		bboxes     = make([dynamic]BBox2_f64, 0, 32, allocator),
		loop_start = make([dynamic]u32, 0, 32, allocator),
		loop_count = make([dynamic]u32, 0, 32, allocator),
		id_to_slot = make([dynamic]i32, 1, 64, allocator),
		loops      = make([dynamic]Packed_Proj_Loop, 0, 64, allocator),
		segs       = make([dynamic]Packed_Proj_Seg, 0, 256, allocator),
		pts_x      = make([dynamic]f64, 0, 256, allocator),
		pts_y      = make([dynamic]f64, 0, 256, allocator),
	}
	pp.id_to_slot[0] = -1
}

proj_pool_destroy :: proc(pp: ^Proj_Pool) {
	delete(pp.ids)
	delete(pp.hashes)
	delete(pp.face_ids)
	delete(pp.bases)
	delete(pp.bboxes)
	delete(pp.loop_start)
	delete(pp.loop_count)
	delete(pp.id_to_slot)
	delete(pp.loops)
	delete(pp.segs)
	delete(pp.pts_x)
	delete(pp.pts_y)
	pp^ = Proj_Pool{}
}

proj_pool_clear :: proc(pp: ^Proj_Pool) {
	pp.next_id = 0
	clear(&pp.ids)
	clear(&pp.hashes)
	clear(&pp.face_ids)
	clear(&pp.bases)
	clear(&pp.bboxes)
	clear(&pp.loop_start)
	clear(&pp.loop_count)
	resize(&pp.id_to_slot, 1)
	pp.id_to_slot[0] = -1
	clear(&pp.loops)
	clear(&pp.segs)
	clear(&pp.pts_x)
	clear(&pp.pts_y)
}

proj_pool_clone :: proc(src: ^Proj_Pool, allocator := context.allocator) -> Proj_Pool {
	dst: Proj_Pool
	proj_pool_init(&dst, allocator)
	dst.next_id = src.next_id
	if len(src.ids) > 0 {
		resize(&dst.ids, len(src.ids)); copy(dst.ids[:], src.ids[:])
		resize(&dst.hashes, len(src.hashes)); copy(dst.hashes[:], src.hashes[:])
		resize(&dst.face_ids, len(src.face_ids)); copy(dst.face_ids[:], src.face_ids[:])
		resize(&dst.bases, len(src.bases)); copy(dst.bases[:], src.bases[:])
		resize(&dst.bboxes, len(src.bboxes)); copy(dst.bboxes[:], src.bboxes[:])
		resize(&dst.loop_start, len(src.loop_start)); copy(dst.loop_start[:], src.loop_start[:])
		resize(&dst.loop_count, len(src.loop_count)); copy(dst.loop_count[:], src.loop_count[:])
	}
	if len(src.id_to_slot) > 0 {
		resize(&dst.id_to_slot, len(src.id_to_slot))
		copy(dst.id_to_slot[:], src.id_to_slot[:])
	}
	if len(src.loops) > 0 {
		resize(&dst.loops, len(src.loops)); copy(dst.loops[:], src.loops[:])
	}
	if len(src.segs) > 0 {
		resize(&dst.segs, len(src.segs)); copy(dst.segs[:], src.segs[:])
	}
	if len(src.pts_x) > 0 {
		resize(&dst.pts_x, len(src.pts_x)); copy(dst.pts_x[:], src.pts_x[:])
		resize(&dst.pts_y, len(src.pts_y)); copy(dst.pts_y[:], src.pts_y[:])
	}
	return dst
}

proj_pool_rebuild_id_map :: proc(pp: ^Proj_Pool) {
	max_id := pp.next_id
	for id in pp.ids {
		if id > max_id { max_id = id }
	}
	pp.next_id = max_id
	resize(&pp.id_to_slot, int(max_id) + 1)
	for i in 0 ..< len(pp.id_to_slot) {
		pp.id_to_slot[i] = -1
	}
	for id, slot in pp.ids {
		if id > 0 && int(id) < len(pp.id_to_slot) {
			pp.id_to_slot[id] = i32(slot)
		}
	}
}

proj_pool_slot :: proc(pp: ^Proj_Pool, id: u32) -> int {
	if pp == nil || id == PROJ_ID_NONE || int(id) >= len(pp.id_to_slot) {
		return -1
	}
	slot := int(pp.id_to_slot[id])
	if slot < 0 || slot >= len(pp.ids) {
		return -1
	}
	return slot
}

proj_pool_bbox :: proc(pp: ^Proj_Pool, id: u32) -> (b: BBox2_f64, ok: bool) {
	slot := proj_pool_slot(pp, id)
	if slot < 0 {
		return {}, false
	}
	return pp.bboxes[slot], true
}

proj_pool_has_loops :: proc(pp: ^Proj_Pool, id: u32) -> bool {
	slot := proj_pool_slot(pp, id)
	if slot < 0 {
		return false
	}
	return pp.loop_count[slot] > 0
}

proj_pool_intern :: proc(pp: ^Proj_Pool, p: Proj_Face_2D) -> u32 {
	if len(p.loops) == 0 {
		return PROJ_ID_NONE
	}
	tmp_loops := make([dynamic]Packed_Proj_Loop, 0, len(p.loops), context.temp_allocator)
	tmp_segs := make([dynamic]Packed_Proj_Seg, 0, len(p.loops) * 4, context.temp_allocator)
	tmp_px := make([dynamic]f64, 0, 32, context.temp_allocator)
	tmp_py := make([dynamic]f64, 0, 32, context.temp_allocator)

	rel_seg := u32(0)
	rel_pt := u32(0)
	for lp in p.loops {
		append(&tmp_loops, Packed_Proj_Loop{
			seg_start = rel_seg,
			seg_count = u32(len(lp.segments)),
			group_id  = lp.group_id,
			is_outer  = lp.is_outer ? 1 : 0,
			is_open   = lp.is_open ? 1 : 0,
			layer     = u8(lp.layer),
		})
		for seg in lp.segments {
			pc := u32(len(seg.points))
			append(&tmp_segs, Packed_Proj_Seg{
				p0          = seg.p0,
				p1          = seg.p1,
				c1          = seg.c1,
				c2          = seg.c2,
				center      = seg.center,
				radius      = seg.radius,
				start_angle = seg.start_angle,
				end_angle   = seg.end_angle,
				pt_start    = rel_pt,
				pt_count    = pc,
				kind        = u8(seg.kind),
				is_ccw      = seg.is_ccw ? 1 : 0,
			})
			for pt in seg.points {
				append(&tmp_px, pt.x)
				append(&tmp_py, pt.y)
			}
			rel_pt += pc
		}
		rel_seg += u32(len(lp.segments))
	}

	// Deterministic 64-bit SIMD content hash over normalized geometry + bbox
	bb := p.bbox
	h := hash_bytes_simd((^[size_of(BBox2_f64)]u8)(&bb)[:])
	if len(tmp_loops) > 0 {
		h = hash_bytes_simd(slice.bytes_from_ptr(raw_data(tmp_loops), len(tmp_loops) * size_of(Packed_Proj_Loop)), h)
	}
	if len(tmp_segs) > 0 {
		h = hash_bytes_simd(slice.bytes_from_ptr(raw_data(tmp_segs), len(tmp_segs) * size_of(Packed_Proj_Seg)), h)
	}
	if len(tmp_px) > 0 {
		h = hash_bytes_simd(slice.bytes_from_ptr(raw_data(tmp_px), len(tmp_px) * size_of(f64)), h)
		h = hash_bytes_simd(slice.bytes_from_ptr(raw_data(tmp_py), len(tmp_py) * size_of(f64)), h)
	}

	// SIMD scan existing hashes and verify structural equality on match
	search_from := 0
	for {
		slot := simd_find_u64(pp.hashes[:], h, search_from)
		if slot < 0 {
			break
		}
		if int(pp.loop_count[slot]) == len(tmp_loops) &&
		   mem.compare(slice.bytes_from_ptr(&pp.bboxes[slot], size_of(BBox2_f64)), slice.bytes_from_ptr(&bb, size_of(BBox2_f64))) == 0 {
			ls := int(pp.loop_start[slot])
			lc := int(pp.loop_count[slot])
			ss := (lc > 0) ? int(pp.loops[ls].seg_start) : 0
			sc := len(tmp_segs)
			match := true
			if ls + lc > len(pp.loops) || ss + sc > len(pp.segs) {
				match = false
			}
			if match {
				for li in 0 ..< lc {
					a := pp.loops[ls + li]
					b := tmp_loops[li]
					if (a.seg_start - u32(ss)) != b.seg_start || a.seg_count != b.seg_count ||
					   a.group_id != b.group_id || a.is_outer != b.is_outer || a.is_open != b.is_open || a.layer != b.layer {
						match = false
						break
					}
				}
			}
			if match && sc > 0 {
				ps := int(pp.segs[ss].pt_start)
				pc := len(tmp_px)
				if ps + pc > len(pp.pts_x) {
					match = false
				} else {
					for si in 0 ..< sc {
						a := pp.segs[ss + si]
						b := tmp_segs[si]
						if (a.pt_start - u32(ps)) != b.pt_start || a.pt_count != b.pt_count ||
						   a.kind != b.kind || a.is_ccw != b.is_ccw ||
						   a.p0 != b.p0 || a.p1 != b.p1 || a.c1 != b.c1 || a.c2 != b.c2 ||
						   a.center != b.center || a.radius != b.radius ||
						   a.start_angle != b.start_angle || a.end_angle != b.end_angle {
							match = false
							break
						}
					}
					if match && pc > 0 {
						if mem.compare(slice.bytes_from_ptr(&pp.pts_x[ps], pc * size_of(f64)), slice.bytes_from_ptr(raw_data(tmp_px), pc * size_of(f64))) != 0 ||
						   mem.compare(slice.bytes_from_ptr(&pp.pts_y[ps], pc * size_of(f64)), slice.bytes_from_ptr(raw_data(tmp_py), pc * size_of(f64))) != 0 {
							match = false
						}
					}
				}
			}
			if match {
				return pp.ids[slot]
			}
		}
		search_from = slot + 1
	}

	// Insert new unique projection
	pp.next_id += 1
	new_id := pp.next_id
	new_slot := len(pp.ids)

	base_loop := u32(len(pp.loops))
	base_seg := u32(len(pp.segs))
	base_pt := u32(len(pp.pts_x))

	append(&pp.ids, new_id)
	append(&pp.hashes, h)
	append(&pp.face_ids, p.face_id)
	append(&pp.bases, p.basis)
	append(&pp.bboxes, p.bbox)
	append(&pp.loop_start, base_loop)
	append(&pp.loop_count, u32(len(tmp_loops)))

	for &lp in tmp_loops {
		lp.seg_start += base_seg
		append(&pp.loops, lp)
	}
	for &seg in tmp_segs {
		seg.pt_start += base_pt
		append(&pp.segs, seg)
	}
	for k in 0 ..< len(tmp_px) {
		append(&pp.pts_x, tmp_px[k])
		append(&pp.pts_y, tmp_py[k])
	}

	for len(pp.id_to_slot) <= int(new_id) {
		append(&pp.id_to_slot, -1)
	}
	pp.id_to_slot[new_id] = i32(new_slot)
	return new_id
}

proj_pool_compact :: proc(pp: ^Proj_Pool, keep_marks: []u8) {
	n := len(pp.ids)
	if n == 0 || len(keep_marks) < n {
		return
	}
	dead := 0
	for i in 0 ..< n {
		if keep_marks[i] == 0 { dead += 1 }
	}
	if dead == 0 {
		return
	}

	new_ids := make([dynamic]u32, 0, n - dead, pp.allocator)
	new_hashes := make([dynamic]u64, 0, n - dead, pp.allocator)
	new_face_ids := make([dynamic]u32, 0, n - dead, pp.allocator)
	new_bases := make([dynamic]Planar_Basis, 0, n - dead, pp.allocator)
	new_bboxes := make([dynamic]BBox2_f64, 0, n - dead, pp.allocator)
	new_lstart := make([dynamic]u32, 0, n - dead, pp.allocator)
	new_lcount := make([dynamic]u32, 0, n - dead, pp.allocator)
	new_loops := make([dynamic]Packed_Proj_Loop, 0, len(pp.loops), pp.allocator)
	new_segs := make([dynamic]Packed_Proj_Seg, 0, len(pp.segs), pp.allocator)
	new_px := make([dynamic]f64, 0, len(pp.pts_x), pp.allocator)
	new_py := make([dynamic]f64, 0, len(pp.pts_y), pp.allocator)

	for i in 0 ..< len(pp.id_to_slot) {
		pp.id_to_slot[i] = -1
	}

	for s in 0 ..< n {
		if keep_marks[s] == 0 { continue }
		id := pp.ids[s]
		new_slot := len(new_ids)
		ls_out := u32(len(new_loops))
		lc := pp.loop_count[s]
		ls_in := pp.loop_start[s]

		append(&new_ids, id)
		append(&new_hashes, pp.hashes[s])
		append(&new_face_ids, pp.face_ids[s])
		append(&new_bases, pp.bases[s])
		append(&new_bboxes, pp.bboxes[s])
		append(&new_lstart, ls_out)
		append(&new_lcount, lc)
		if int(id) < len(pp.id_to_slot) {
			pp.id_to_slot[id] = i32(new_slot)
		}

		for li in 0 ..< int(lc) {
			lp := pp.loops[int(ls_in) + li]
			ss_out := u32(len(new_segs))
			ss_in := lp.seg_start
			sc := lp.seg_count
			lp.seg_start = ss_out
			append(&new_loops, lp)
			for si in 0 ..< int(sc) {
				seg := pp.segs[int(ss_in) + si]
				ps_out := u32(len(new_px))
				ps_in := seg.pt_start
				pc := seg.pt_count
				seg.pt_start = ps_out
				append(&new_segs, seg)
				for pi in 0 ..< int(pc) {
					append(&new_px, pp.pts_x[int(ps_in) + pi])
					append(&new_py, pp.pts_y[int(ps_in) + pi])
				}
			}
		}
	}

	delete(pp.ids); pp.ids = new_ids
	delete(pp.hashes); pp.hashes = new_hashes
	delete(pp.face_ids); pp.face_ids = new_face_ids
	delete(pp.bases); pp.bases = new_bases
	delete(pp.bboxes); pp.bboxes = new_bboxes
	delete(pp.loop_start); pp.loop_start = new_lstart
	delete(pp.loop_count); pp.loop_count = new_lcount
	delete(pp.loops); pp.loops = new_loops
	delete(pp.segs); pp.segs = new_segs
	delete(pp.pts_x); pp.pts_x = new_px
	delete(pp.pts_y); pp.pts_y = new_py
}

proj_pool_equals_proj :: proc(pp: ^Proj_Pool, id: u32, b: ^Proj_Face_2D) -> bool {
	slot := proj_pool_slot(pp, id)
	if slot < 0 {
		return len(b.loops) == 0
	}
	ab := pp.bboxes[slot]
	aw := ab.max.x - ab.min.x
	ah := ab.max.y - ab.min.y
	bw := b.bbox.max.x - b.bbox.min.x
	bh := b.bbox.max.y - b.bbox.min.y
	if math.abs(aw - bw) > DIFF_DIST_TOL_MM || math.abs(ah - bh) > DIFF_DIST_TOL_MM {
		return false
	}
	lc := int(pp.loop_count[slot])
	if lc != len(b.loops) {
		return false
	}
	ls := int(pp.loop_start[slot])
	for i in 0 ..< lc {
		la := &pp.loops[ls + i]
		lb := &b.loops[i]
		if (la.is_outer != 0) != lb.is_outer || Proj_Layer(la.layer) != lb.layer || int(la.seg_count) != len(lb.segments) {
			return false
		}
		ss := int(la.seg_start)
		for s in 0 ..< int(la.seg_count) {
			sa := &pp.segs[ss + s]
			sb := &lb.segments[s]
			if Proj_Seg_Kind(sa.kind) != sb.kind { return false }
			if math.abs(sa.radius - sb.radius) > DIFF_DIST_TOL_MM { return false }
		}
	}
	return true
}

// Derived single-line label stroke cache (never serialized into undo, versions, or .plyp)
Label_Cache_Entry :: struct {
	hash:      u64,
	height_mm: f64,
	text:      [64]u8,
	text_len:  u8,
	proj:      Proj_Face_2D,
}

// --- Exact 2D Vector Space Single-Primitive Storage (Flat_Item: Sheet / Part / Label) ---

FLAT_ITEM_NONE  :: max(u32)
MAX_SHEET_COUNT :: 702 // 26 ('A'..'Z') + 26*26 ('Aa'..'Zz')
DEFAULT_SHEET_MM :: f64(304.8) // 12" x 12"

Flat_Item_Kind :: enum u8 {
	Sheet,
	Part,
	Label,
	Group,
}

Label_Anchor :: enum u8 {
	Free,
	Bottom_Right,
}

// Pure POD Flat_Item (zero heap pointers; component strings and 2D projections live in Vector_Space_State pools)
Flat_Item :: struct {
	// Identity & explicit hierarchy
	id:               u32,
	parent_id:        u32,
	kind:             Flat_Item_Kind,
	selected:         bool,
	hovered:          bool,
	in_transform:     bool,
	ephemeral:        bool,
	prev_selected:    bool,

	// Unified transform (f64 mm, Y-down Vector Space / SVG frame)
	// For roots (parent_id == FLAT_ITEM_NONE): top-left of unrotated local box
	// For parented children: center offset in parent's unrotated frame (when anchor == .Free)
	pos_mm:           Vec2_f64,
	rot_deg:          f64,
	tx_origin_mm:     Vec2_f64,
	tx_origin_deg:    f64,
	tx_origin_anchor: Label_Anchor,
	sub_origin_mm:    Vec2_f64,
	sub_origin_deg:   f64,

	// Sheet payload (kind == .Sheet)
	size_mm:          Vec2_f64,
	sheet_rank:       u16,

	// Part payload (kind == .Part)
	source_body_id:   u32,
	source_face_id:   u32,
	source_comp_idx:  u32,
	qty:              u32,
	flipped_side:     bool,
	part_group_id:    u32,
	token_str_id:     u32,
	name_str_id:      u32,
	proj_id:          u32,
	prev_proj_id:     u32,
	pending_proj_id:  u32,
	detached:         bool,
	diff_kind:        Diff_Kind,
	stale:            bool,
	delta_w_mm:       f64,
	delta_h_mm:       f64,

	// Label payload (kind == .Label)
	label_anchor:     Label_Anchor,
	text_height_mm:   f64,
	geom_text:        [64]u8,
	geom_text_len:    u8,
	geom_height_mm:   f64,

	// Derived / live recomputed state (zero-alloc)
	host_sheet_id:    u32,
	computed_id:      [64]u8,
	computed_id_len:  u8,
	overhang_warn:    bool,
	arrival_t:        f32,
}

PACKED_FLAG_SELECTED :: u8(1 << 0)
PACKED_FLAG_FLIPPED  :: u8(1 << 1)
PACKED_FLAG_STALE    :: u8(1 << 2)
PACKED_FLAG_DETACHED :: u8(1 << 3)

Packed_Flat_Item :: struct #align(8) {
	pos_mm:          Vec2_f64,
	rot_deg:         f64,
	size_mm:         Vec2_f64,
	delta_w_mm:      f64,
	delta_h_mm:      f64,
	text_height_mm:  f64,
	id:              u32,
	parent_id:       u32,
	proj_id:         u32,
	prev_proj_id:    u32,
	pending_proj_id: u32,
	token_str_id:    u32,
	name_str_id:     u32,
	source_body_id:  u32,
	source_face_id:  u32,
	source_comp_idx: u32,
	qty:             u32,
	part_group_id:   u32,
	sheet_rank:      u16,
	kind:            u8,
	flags:           u8,
	diff_kind:       u8,
	label_anchor:    u8,
	_pad:            [10]u8,
}
#assert(size_of(Packed_Flat_Item) == 128)

pack_flat_item :: proc(it: Flat_Item) -> Packed_Flat_Item {
	fl: u8 = 0
	if it.selected     { fl |= PACKED_FLAG_SELECTED }
	if it.flipped_side { fl |= PACKED_FLAG_FLIPPED }
	if it.stale        { fl |= PACKED_FLAG_STALE }
	if it.detached     { fl |= PACKED_FLAG_DETACHED }
	return Packed_Flat_Item{
		pos_mm          = it.pos_mm,
		rot_deg         = it.rot_deg,
		size_mm         = it.size_mm,
		delta_w_mm      = it.delta_w_mm,
		delta_h_mm      = it.delta_h_mm,
		text_height_mm  = it.text_height_mm,
		id              = it.id,
		parent_id       = it.parent_id,
		proj_id         = it.proj_id,
		prev_proj_id    = it.prev_proj_id,
		pending_proj_id = it.pending_proj_id,
		token_str_id    = it.token_str_id,
		name_str_id     = it.name_str_id,
		source_body_id  = it.source_body_id,
		source_face_id  = it.source_face_id,
		source_comp_idx = it.source_comp_idx,
		qty             = it.qty,
		part_group_id   = it.part_group_id,
		sheet_rank      = it.sheet_rank,
		kind            = u8(it.kind),
		flags           = fl,
		diff_kind       = u8(it.diff_kind),
		label_anchor    = u8(it.label_anchor),
	}
}

unpack_flat_item :: proc(p: Packed_Flat_Item) -> Flat_Item {
	return Flat_Item{
		id              = p.id,
		parent_id       = p.parent_id,
		kind            = Flat_Item_Kind(p.kind),
		selected        = (p.flags & PACKED_FLAG_SELECTED) != 0,
		pos_mm          = p.pos_mm,
		rot_deg         = p.rot_deg,
		size_mm         = p.size_mm,
		sheet_rank      = p.sheet_rank,
		source_body_id  = p.source_body_id,
		source_face_id  = p.source_face_id,
		source_comp_idx = p.source_comp_idx,
		qty             = p.qty,
		flipped_side    = (p.flags & PACKED_FLAG_FLIPPED) != 0,
		part_group_id   = p.part_group_id,
		token_str_id    = p.token_str_id,
		name_str_id     = p.name_str_id,
		proj_id         = p.proj_id,
		prev_proj_id    = p.prev_proj_id,
		pending_proj_id = p.pending_proj_id,
		detached        = (p.flags & PACKED_FLAG_DETACHED) != 0,
		diff_kind       = Diff_Kind(p.diff_kind),
		stale           = (p.flags & PACKED_FLAG_STALE) != 0,
		delta_w_mm      = p.delta_w_mm,
		delta_h_mm      = p.delta_h_mm,
		label_anchor    = Label_Anchor(p.label_anchor),
		text_height_mm  = p.text_height_mm,
		host_sheet_id   = FLAT_ITEM_NONE,
		arrival_t       = 1.0,
	}
}

Vector_Space_State :: struct {
	allocator:           mem.Allocator,
	items:               [dynamic]Flat_Item,
	str_pool:            String_Pool,
	proj_pool:           Proj_Pool,
	label_cache:         [dynamic]Label_Cache_Entry,
	next_item_id:        u32,
	next_part_group_id:  u32,
	selected_item:       u32,
	hovered_item:        u32,
	pan_mm:              Vec2_f64,
	zoom:                f32, // pixels per mm
}

flat_item_token :: proc(vs: ^Vector_Space_State, it: ^Flat_Item) -> string {
	return str_pool_get(&vs.str_pool, it.token_str_id)
}

flat_item_name :: proc(vs: ^Vector_Space_State, it: ^Flat_Item) -> string {
	return str_pool_get(&vs.str_pool, it.name_str_id)
}

flat_item_has_prev_proj :: proc(it: ^Flat_Item) -> bool {
	return it.prev_proj_id != PROJ_ID_NONE
}

flat_item_has_pending_proj :: proc(it: ^Flat_Item) -> bool {
	return it.pending_proj_id != PROJ_ID_NONE
}

flat_item_computed_id :: proc(it: ^Flat_Item) -> string {
	n := clamp(int(it.computed_id_len), 0, len(it.computed_id))
	return string(it.computed_id[:n])
}

flat_item_set_computed_id :: proc(it: ^Flat_Item, s: string) {
	n := min(len(s), len(it.computed_id))
	if n > 0 { mem.copy(&it.computed_id[0], raw_data(s), n) }
	it.computed_id_len = u8(n)
}

flat_item_geom_text :: proc(it: ^Flat_Item) -> string {
	n := clamp(int(it.geom_text_len), 0, len(it.geom_text))
	return string(it.geom_text[:n])
}

flat_item_set_geom_text :: proc(it: ^Flat_Item, s: string) {
	n := min(len(s), len(it.geom_text))
	if n > 0 { mem.copy(&it.geom_text[0], raw_data(s), n) }
	it.geom_text_len = u8(n)
}

normalize_deg_180 :: proc(deg: f64) -> f64 {
	r := math.mod(deg, 360.0)
	if r > 180.0 { r -= 360.0 }
	if r <= -180.0 { r += 360.0 }
	return r
}

// Sheet ID sequence: 0..25 -> 'A'..'Z'; 26..701 -> 'Aa'..'Za', 'Ab'..'Zb', ..., 'Az'..'Zz'
sheet_rank_to_str :: proc(rank: u16, buf: ^[2]u8) -> string {
	if int(rank) >= MAX_SHEET_COUNT {
		buf[0] = '?'
		return string(buf[:1])
	}
	if rank < 26 {
		buf[0] = u8('A') + u8(rank)
		return string(buf[:1])
	}
	off := int(rank) - 26
	buf[0] = u8('A') + u8(off % 26)
	buf[1] = u8('a') + u8(off / 26)
	return string(buf[:2])
}

sheet_str_to_rank :: proc(s: string) -> (rank: u16, ok: bool) {
	t := strings.trim_space(s)
	if len(t) == 1 {
		if t[0] >= 'A' && t[0] <= 'Z' {
			return u16(t[0] - 'A'), true
		}
		return 0, false
	}
	if len(t) == 2 {
		if t[0] >= 'A' && t[0] <= 'Z' && t[1] >= 'a' && t[1] <= 'z' {
			return u16(26 + int(t[1] - 'a') * 26 + int(t[0] - 'A')), true
		}
	}
	return 0, false
}

// Built-in single-line stroke font (6x10 grid in Y-up, descenders to -2)
stroke_glyph_strokes :: proc(ch: u8) -> (strokes: string, advance_units: f64) {
	// Format: strokes separated by ';', points as pairs of base-36/signed chars? Simpler: space-separated x,y pairs!
	// Even cleaner: compact ASCII digit pairs where x in '0'..'6', y in '0'..'9' or 'a'=-1, 'b'=-2.
	switch ch {
	case 'A': return "00 39 60;13 53", 7.8
	case 'B': return "00 09 49 58 56 45 05;45 54 51 40 00", 7.8
	case 'C': return "68 49 29 07 02 20 40 61", 7.8
	case 'D': return "00 09 39 57 52 30 00", 7.8
	case 'E': return "59 09 00 50;05 45", 7.5
	case 'F': return "59 09 00;05 45", 7.3
	case 'G': return "68 49 29 07 02 20 50 62 64 34", 7.8
	case 'H': return "00 09;60 69;05 65", 7.8
	case 'I': return "19 59;39 30;10 50", 7.2
	case 'J': return "29 69;59 52 30 10 02", 7.6
	case 'K': return "00 09;69 04;26 60", 7.8
	case 'L': return "09 00 50", 7.3
	case 'M': return "00 09 34 69 60", 8.0
	case 'N': return "00 09 60 69", 7.8
	case 'O': return "29 49 67 62 40 20 02 07 29", 7.8
	case 'P': return "00 09 49 67 65 44 04", 7.8
	case 'Q': return "29 49 67 62 40 20 02 07 29;42 60", 7.8
	case 'R': return "00 09 49 67 65 44 04;34 60", 7.8
	case 'S': return "68 49 29 08 06 25 44 63 61 40 20 01", 7.8
	case 'T': return "09 69;39 30", 7.6
	case 'U': return "09 02 20 40 62 69", 7.8
	case 'V': return "09 30 69", 7.8
	case 'W': return "09 10 35 50 69", 8.0
	case 'X': return "09 60;69 00", 7.8
	case 'Y': return "09 35 69;35 30", 7.8
	case 'Z': return "09 69 00 60", 7.8

	case 'a': return "15 45 54 50;53 13 02 01 10 40 51", 6.8
	case 'b': return "09 00 40 51 54 45 05", 6.8
	case 'c': return "54 45 15 04 01 10 40 51", 6.6
	case 'd': return "59 50 10 01 04 15 55", 6.8
	case 'e': return "03 53 54 45 15 04 01 10 40 51", 6.8
	case 'f': return "58 49 39 28 20;05 45", 6.2
	case 'g': return "55 15 04 01 10 40 51;55 5a 4b 1b 0a", 6.8
	case 'h': return "09 00;04 15 45 54 50", 6.8
	case 'i': return "25 20;28 27", 4.6
	case 'j': return "35 3a 2b 1b 0a;38 37", 5.2
	case 'k': return "09 00;55 02;23 50", 6.6
	case 'l': return "29 21 30", 4.6
	case 'm': return "05 00;04 15 25 34 30;34 45 55 64 60", 7.8
	case 'n': return "05 00;04 15 45 54 50", 6.8
	case 'o': return "15 45 54 51 40 10 01 04 15", 6.8
	case 'p': return "05 0b;04 15 45 54 51 40 10 01", 6.8
	case 'q': return "55 5b;54 45 15 04 01 10 40 51", 6.8
	case 'r': return "05 00;04 25 45 54", 6.0
	case 's': return "54 45 15 04 13 42 51 40 10 01", 6.6
	case 't': return "28 21 30 50;05 45", 6.0
	case 'u': return "05 01 10 40 51 55", 6.8
	case 'v': return "05 30 55", 6.8
	case 'w': return "05 10 33 50 65", 7.8
	case 'x': return "05 50;55 00", 6.8
	case 'y': return "05 30;55 2a 1b 0b", 6.8
	case 'z': return "05 55 00 50", 6.6

	case '0': return "29 49 67 62 40 20 02 07 29;12 57", 7.8
	case '1': return "17 39 30;10 50", 7.2
	case '2': return "07 29 49 67 65 00 60", 7.8
	case '3': return "08 29 49 67 66 45 25;45 64 61 40 20 01", 7.8
	case '4': return "50 59 03 63", 7.8
	case '5': return "69 19 05 45 63 61 40 10 01", 7.8
	case '6': return "58 49 29 07 01 20 40 61 64 45 05", 7.8
	case '7': return "09 69 20", 7.8
	case '8': return "25 06 08 29 49 68 66 45 25 04 01 20 40 61 64 45", 7.8
	case '9': return "64 44 24 05 08 29 49 67 61 40 20 11", 7.8

	case '?': return "07 29 49 67 65 34 32;31 30", 7.8
	case '-': return "14 54", 7.2
	case '_': return "00 60", 7.4
	case ' ': return "", 5.0
	}
	return "00 60 69 09 00", 7.6
}

build_stroke_label_proj :: proc(text: string, height_mm: f64, allocator := context.allocator) -> Proj_Face_2D {
	h := max(f64(1.0), height_mm)
	scale := h / 9.0
	proj := Proj_Face_2D{
		loops = make([dynamic]Proj_Loop, 0, 16, allocator),
	}
	bbox_init := false
	cursor_x: f64 = 0.0

	decode_y :: proc(c: u8) -> f64 {
		if c >= '0' && c <= '9' { return f64(c - '0') }
		if c == 'a' { return -1.0 }
		if c == 'b' { return -2.0 }
		return 0.0
	}

	for i in 0 ..< len(text) {
		ch := text[i]
		strokes, adv := stroke_glyph_strokes(ch)
		if len(strokes) > 0 {
			si := 0
			for si < len(strokes) {
				// Parse one stroke up to ';' or end
				lp := Proj_Loop{
					is_outer = true,
					is_open  = true,
					segments = make([dynamic]Proj_Segment, 0, 8, allocator),
				}
				has_prev := false
				prev_pt: Vec2_f64
				for si < len(strokes) {
					if strokes[si] == ';' {
						si += 1
						break
					}
					if strokes[si] == ' ' {
						si += 1
						continue
					}
					if si + 1 < len(strokes) {
						gx := f64(strokes[si] - '0')
						gy := decode_y(strokes[si + 1])
						pt := Vec2_f64{cursor_x + gx * scale, gy * scale}
						bbox2_expand_point(&proj.bbox, pt, &bbox_init)
						if has_prev {
							append(&lp.segments, Proj_Segment{
								kind = .Line,
								p0   = prev_pt,
								p1   = pt,
							})
						}
						prev_pt = pt
						has_prev = true
						si += 2
					} else {
						si += 1
					}
				}
				if len(lp.segments) > 0 {
					append(&proj.loops, lp)
				} else {
					delete(lp.segments)
				}
			}
		}
		cursor_x += adv * scale
	}

	if !bbox_init {
		proj.bbox = BBox2_f64{min = {0, 0}, max = {max(f64(1.0), h * 0.6), h}}
	}
	return proj
}

proj_face_destroy :: proc(p: ^Proj_Face_2D, allocator: mem.Allocator) {
	for &lp in p.loops {
		for seg in lp.segments {
			if len(seg.points) > 0 {
				delete(seg.points, allocator)
			}
		}
		delete(lp.segments)
	}
	delete(p.loops)
	p^ = Proj_Face_2D{}
}

proj_face_clone :: proc(src: Proj_Face_2D, allocator: mem.Allocator) -> Proj_Face_2D {
	dst := Proj_Face_2D{
		face_id = src.face_id,
		basis   = src.basis,
		bbox    = src.bbox,
		loops   = make([dynamic]Proj_Loop, 0, len(src.loops), allocator),
	}
	for lp in src.loops {
		nlp := Proj_Loop{
			is_outer = lp.is_outer,
			is_open  = lp.is_open,
			layer    = lp.layer,
			group_id = lp.group_id,
			segments = make([dynamic]Proj_Segment, 0, len(lp.segments), allocator),
		}
		for seg in lp.segments {
			nseg := seg
			if len(seg.points) > 0 {
				nseg.points = make([]Vec2_f64, len(seg.points), allocator)
				copy(nseg.points, seg.points)
			}
			append(&nlp.segments, nseg)
		}
		append(&dst.loops, nlp)
	}
	return dst
}

vector_space_ensure_label_proj :: proc(vs: ^Vector_Space_State, text: string, height_mm: f64) -> ^Proj_Face_2D {
	h := max(f64(1.0), height_mm)
	n := min(len(text), 64)
	tstr := text[:n]
	key_h := fnv64a_str(tstr)
	for &e in vs.label_cache {
		if e.hash == key_h && int(e.text_len) == n && math.abs(e.height_mm - h) <= 1e-6 && string(e.text[:n]) == tstr {
			return &e.proj
		}
	}
	if len(vs.label_cache) >= 256 {
		for &e in vs.label_cache {
			proj_face_destroy(&e.proj, vs.allocator)
		}
		clear(&vs.label_cache)
	}
	entry := Label_Cache_Entry{
		hash      = key_h,
		height_mm = h,
		text_len  = u8(n),
		proj      = build_stroke_label_proj(tstr, h, vs.allocator),
	}
	if n > 0 {
		mem.copy(&entry.text[0], raw_data(tstr), n)
	}
	append(&vs.label_cache, entry)
	return &vs.label_cache[len(vs.label_cache) - 1].proj
}

vector_space_get_label_proj :: proc(vs: ^Vector_Space_State, it: ^Flat_Item) -> ^Proj_Face_2D {
	if vs == nil || it == nil || it.kind != .Label {
		return nil
	}
	t := flat_item_geom_text(it)
	if len(t) == 0 {
		t = flat_item_computed_id(it)
	}
	if len(t) == 0 {
		t = "?"
	}
	th := (it.geom_height_mm > 0) ? it.geom_height_mm : max(f64(1.0), it.text_height_mm)
	return vector_space_ensure_label_proj(vs, t, th)
}

flat_item_destroy :: proc(it: ^Flat_Item, allocator: mem.Allocator) {
	_ = allocator
	it^ = Flat_Item{}
}

vector_space_find_by_id :: proc(vs: ^Vector_Space_State, item_id: u32) -> int {
	if item_id == FLAT_ITEM_NONE { return -1 }
	for it, idx in vs.items {
		if it.id == item_id { return idx }
	}
	return -1
}

vector_space_find_by_body :: proc(vs: ^Vector_Space_State, body_id: u32) -> int {
	for it, idx in vs.items {
		if it.kind == .Part && it.source_body_id == body_id {
			return idx
		}
	}
	return -1
}

vector_space_has_active_part_for_body :: proc(vs: ^Vector_Space_State, body_id: u32) -> bool {
	for it in vs.items {
		if it.kind == .Part && !it.detached && it.source_body_id == body_id && it.diff_kind != .Removed {
			return true
		}
	}
	return false
}

vector_space_has_active_part_for_component :: proc(vs: ^Vector_Space_State, token: string, comp_idx: u32 = max(u32)) -> bool {
	for &it in vs.items {
		if it.kind != .Part || it.detached || it.diff_kind == .Removed { continue }
		it_tok := flat_item_token(vs, &it)
		if len(token) > 0 && it_tok == token {
			return true
		}
		if len(token) == 0 && comp_idx != max(u32) && it.source_comp_idx == comp_idx {
			return true
		}
	}
	return false
}

vector_space_find_by_token :: proc(vs: ^Vector_Space_State, token: string) -> int {
	if len(token) == 0 { return -1 }
	for &it, idx in vs.items {
		if it.kind == .Part && flat_item_token(vs, &it) == token {
			return idx
		}
	}
	return -1
}

vector_space_find_by_name :: proc(vs: ^Vector_Space_State, name: string) -> int {
	for &it, idx in vs.items {
		if it.kind == .Part && flat_item_name(vs, &it) == name {
			return idx
		}
	}
	return -1
}

vector_space_count_kind :: proc(vs: ^Vector_Space_State, kind: Flat_Item_Kind) -> int {
	cnt := 0
	for it in vs.items {
		if it.kind == kind { cnt += 1 }
	}
	return cnt
}

vector_space_sheet_rank_in_use :: proc(vs: ^Vector_Space_State, rank: u16, exclude_id: u32 = FLAT_ITEM_NONE) -> bool {
	for it in vs.items {
		if it.kind == .Sheet && it.id != exclude_id && it.sheet_rank == rank {
			return true
		}
	}
	return false
}

vector_space_next_free_sheet_rank :: proc(vs: ^Vector_Space_State) -> (rank: u16, ok: bool) {
	used: [MAX_SHEET_COUNT]bool
	for it in vs.items {
		if it.kind == .Sheet && int(it.sheet_rank) < MAX_SHEET_COUNT {
			used[it.sheet_rank] = true
		}
	}
	for r in 0 ..< MAX_SHEET_COUNT {
		if !used[r] {
			return u16(r), true
		}
	}
	return 0, false
}

flat_item_geometric_parent_idx :: proc(vs: ^Vector_Space_State, it: ^Flat_Item) -> int {
	if it.parent_id == FLAT_ITEM_NONE { return -1 }
	pidx := vector_space_find_by_id(vs, it.parent_id)
	if pidx < 0 || vs.items[pidx].kind == .Group { return -1 }
	return pidx
}

flat_item_local_size_mm :: proc(vs: ^Vector_Space_State, it: ^Flat_Item) -> Vec2_f64 {
	if it.kind == .Group {
		return {0, 0}
	}
	if it.kind == .Sheet {
		return {max(f64(1.0), it.size_mm.x), max(f64(1.0), it.size_mm.y)}
	}
	if it.kind == .Label {
		th := max(f64(1.0), it.text_height_mm)
		if lp := vector_space_get_label_proj(vs, it); lp != nil {
			w := lp.bbox.max.x - lp.bbox.min.x
			h := lp.bbox.max.y - lp.bbox.min.y
			return {max(th * 0.5, w), max(th, h)}
		}
		return {th * 0.6, th}
	}
	if bb, ok := proj_pool_bbox(&vs.proj_pool, it.proj_id); ok {
		return {max(f64(1.0), bb.max.x - bb.min.x), max(f64(1.0), bb.max.y - bb.min.y)}
	}
	return {1.0, 1.0}
}

rotate_vec2_cw_deg :: proc(v: Vec2_f64, deg: f64) -> Vec2_f64 {
	if math.abs(deg) < 1e-12 { return v }
	th := deg * (math.PI / 180.0)
	c := math.cos(th)
	s := math.sin(th)
	return Vec2_f64{v.x * c - v.y * s, v.x * s + v.y * c}
}

// Resolves world top-left of unrotated local box + world CW rotation (deg)
flat_item_world_pose :: proc(vs: ^Vector_Space_State, it: ^Flat_Item, depth: int = 0) -> (pos_mm: Vec2_f64, rot_deg: f64) {
	if it.kind == .Group || depth >= 8 {
		return it.pos_mm, it.rot_deg
	}
	pidx := flat_item_geometric_parent_idx(vs, it)
	if pidx < 0 {
		return it.pos_mm, it.rot_deg
	}
	par := &vs.items[pidx]
	p_pos, p_rot := flat_item_world_pose(vs, par, depth + 1)
	p_size := flat_item_local_size_mm(vs, par)
	p_center := p_pos + p_size * 0.5
	c_size := flat_item_local_size_mm(vs, it)

	local_c := it.pos_mm
	if it.kind == .Label && it.label_anchor == .Bottom_Right {
		margin := min(f64(8.0), min(p_size.x, p_size.y) * 0.15)
		local_c = Vec2_f64{
			p_size.x * 0.5 - margin - c_size.x * 0.5,
			p_size.y * 0.5 - margin - c_size.y * 0.5,
		}
	}
	world_c := p_center + rotate_vec2_cw_deg(local_c, p_rot)
	return world_c - c_size * 0.5, normalize_deg_180(p_rot + it.rot_deg)
}

flat_item_world_center_mm :: proc(vs: ^Vector_Space_State, it: ^Flat_Item) -> Vec2_f64 {
	pos, _ := flat_item_world_pose(vs, it)
	sz := flat_item_local_size_mm(vs, it)
	return pos + sz * 0.5
}

flat_item_world_corners_mm :: proc(vs: ^Vector_Space_State, it: ^Flat_Item) -> [4]Vec2_f64 {
	pos, rot := flat_item_world_pose(vs, it)
	sz := flat_item_local_size_mm(vs, it)
	c := pos + sz * 0.5
	hw := sz.x * 0.5
	hh := sz.y * 0.5
	return [4]Vec2_f64{
		c + rotate_vec2_cw_deg({-hw, -hh}, rot),
		c + rotate_vec2_cw_deg({+hw, -hh}, rot),
		c + rotate_vec2_cw_deg({+hw, +hh}, rot),
		c + rotate_vec2_cw_deg({-hw, +hh}, rot),
	}
}

// Exact rotated world-mm bounding box (including exact arc cardinal extrema)
flat_item_world_bbox_mm :: proc(vs: ^Vector_Space_State, it: ^Flat_Item) -> (b: BBox2_f64, ok: bool) {
	if it.kind == .Group {
		init := false
		for &ch in vs.items {
			if ch.kind == .Group { continue }
			if flat_item_is_descendant_of(vs, ch.id, it.id) {
				if cb, has_cb := flat_item_world_bbox_mm(vs, &ch); has_cb {
					bbox2_expand_point(&b, cb.min, &init)
					bbox2_expand_point(&b, cb.max, &init)
				}
			}
		}
		return b, init
	}
	pos, rot := flat_item_world_pose(vs, it)
	if it.kind == .Sheet {
		if math.abs(rot) < 1e-12 {
			return BBox2_f64{min = pos, max = pos + flat_item_local_size_mm(vs, it)}, true
		}
		init := false
		for corner in flat_item_world_corners_mm(vs, it) {
			bbox2_expand_point(&b, corner, &init)
		}
		return b, init
	}
	if it.kind == .Label {
		lp_proj := vector_space_get_label_proj(vs, it)
		if lp_proj == nil || len(lp_proj.loops) == 0 {
			sz := flat_item_local_size_mm(vs, it)
			return BBox2_f64{min = pos, max = pos + sz}, true
		}
		if math.abs(rot) < 1e-12 {
			w := lp_proj.bbox.max.x - lp_proj.bbox.min.x
			h := lp_proj.bbox.max.y - lp_proj.bbox.min.y
			return BBox2_f64{min = pos, max = pos + Vec2_f64{w, h}}, true
		}
		init := false
		pb := lp_proj.bbox
		for lp in lp_proj.loops {
			for seg in lp.segments {
				if seg.kind == .Line {
					bbox2_expand_point(&b, flat_map_point_sheet_mm(pos, rot, pb, seg.p0), &init)
					bbox2_expand_point(&b, flat_map_point_sheet_mm(pos, rot, pb, seg.p1), &init)
				}
			}
		}
		if !init {
			sz := flat_item_local_size_mm(vs, it)
			return BBox2_f64{min = pos, max = pos + sz}, true
		}
		return b, true
	}
	pp := &vs.proj_pool
	slot := proj_pool_slot(pp, it.proj_id)
	if slot < 0 || pp.loop_count[slot] == 0 {
		sz := flat_item_local_size_mm(vs, it)
		return BBox2_f64{min = pos, max = pos + sz}, true
	}
	pb := pp.bboxes[slot]
	if math.abs(rot) < 1e-12 {
		w := pb.max.x - pb.min.x
		h := pb.max.y - pb.min.y
		return BBox2_f64{min = pos, max = pos + Vec2_f64{w, h}}, true
	}
	theta := rot * (math.PI / 180.0)
	init := false
	ls := int(pp.loop_start[slot])
	lc := int(pp.loop_count[slot])
	for li in 0 ..< lc {
		lp := pp.loops[ls + li]
		ss := int(lp.seg_start)
		for si in 0 ..< int(lp.seg_count) {
			seg := pp.segs[ss + si]
			switch Proj_Seg_Kind(seg.kind) {
			case .Line:
				bbox2_expand_point(&b, flat_map_point_sheet_mm(pos, rot, pb, seg.p0), &init)
				bbox2_expand_point(&b, flat_map_point_sheet_mm(pos, rot, pb, seg.p1), &init)
			case .Circle:
				c := flat_map_point_sheet_mm(pos, rot, pb, seg.center)
				bbox2_expand_point(&b, Vec2_f64{c.x - seg.radius, c.y - seg.radius}, &init)
				bbox2_expand_point(&b, Vec2_f64{c.x + seg.radius, c.y + seg.radius}, &init)
			case .Arc:
				c := flat_map_point_sheet_mm(pos, rot, pb, seg.center)
				a0_yd := normalize_angle_2pi(-seg.start_angle + theta)
				a1_yd := normalize_angle_2pi(-seg.end_angle + theta)
				bbox2_expand_arc(&b, c, seg.radius, a0_yd, a1_yd, seg.is_ccw == 0, &init)
			case .Polyline:
				ps := int(seg.pt_start)
				for pi in 0 ..< int(seg.pt_count) {
					pt := Vec2_f64{pp.pts_x[ps + pi], pp.pts_y[ps + pi]}
					bbox2_expand_point(&b, flat_map_point_sheet_mm(pos, rot, pb, pt), &init)
				}
			case .Cubic_Bezier:
				mp0 := flat_map_point_sheet_mm(pos, rot, pb, seg.p0)
				mc1 := flat_map_point_sheet_mm(pos, rot, pb, seg.c1)
				mc2 := flat_map_point_sheet_mm(pos, rot, pb, seg.c2)
				mp1 := flat_map_point_sheet_mm(pos, rot, pb, seg.p1)
				bbox2_expand_cubic_bezier(&b, mp0, mc1, mc2, mp1, &init)
			}
		}
	}
	if !init {
		sz := flat_item_local_size_mm(vs, it)
		return BBox2_f64{min = pos, max = pos + sz}, true
	}
	return b, true
}

sheet_contains_point_mm :: proc(vs: ^Vector_Space_State, sheet: ^Flat_Item, pt_mm: Vec2_f64, tol: f64 = 1e-4) -> bool {
	pos, rot := flat_item_world_pose(vs, sheet)
	sz := flat_item_local_size_mm(vs, sheet)
	center := pos + sz * 0.5
	local := rotate_vec2_cw_deg(pt_mm - center, -rot)
	return math.abs(local.x) <= sz.x * 0.5 + tol && math.abs(local.y) <= sz.y * 0.5 + tol
}

flat_item_is_descendant_of :: proc(vs: ^Vector_Space_State, item_id, ancestor_id: u32) -> bool {
	cur := item_id
	for depth in 0 ..< 8 {
		_ = depth
		idx := vector_space_find_by_id(vs, cur)
		if idx < 0 { return false }
		pid := vs.items[idx].parent_id
		if pid == FLAT_ITEM_NONE { return false }
		if pid == ancestor_id { return true }
		cur = pid
	}
	return false
}

// Recomputes all Sheet IDs, Part host_sheet_id + overhang + group IDs (e.g. AB1), and Label vector strokes
vector_space_recompute_ids :: proc(vs: ^Vector_Space_State) {
	// 1. Sheet & Group IDs & reset sheet-derived fields
	for &it in vs.items {
		if it.kind == .Sheet {
			buf: [2]u8
			flat_item_set_computed_id(&it, sheet_rank_to_str(it.sheet_rank, &buf))
			it.host_sheet_id = FLAT_ITEM_NONE
			it.overhang_warn = false
		} else if it.kind == .Group {
			gn := flat_item_name(vs, &it)
			flat_item_set_computed_id(&it, (len(gn) > 0) ? gn : "Group")
			it.host_sheet_id = FLAT_ITEM_NONE
			it.overhang_warn = false
		}
	}

	// 2. Host sheet membership (by Part center inside Sheet rect) & overhang check
	for &it in vs.items {
		if it.kind != .Part { continue }
		if it.diff_kind == .Removed {
			it.host_sheet_id = FLAT_ITEM_NONE
			it.overhang_warn = false
			continue
		}
		center := flat_item_world_center_mm(vs, &it)
		host_id := FLAT_ITEM_NONE
		for si := len(vs.items) - 1; si >= 0; si -= 1 {
			sh := &vs.items[si]
			if sh.kind != .Sheet { continue }
			if sheet_contains_point_mm(vs, sh, center) {
				host_id = sh.id
				break
			}
		}
		it.host_sheet_id = host_id
		it.overhang_warn = false
		if host_id != FLAT_ITEM_NONE {
			if sidx := vector_space_find_by_id(vs, host_id); sidx >= 0 {
				sh := &vs.items[sidx]
				for c in flat_item_world_corners_mm(vs, &it) {
					if !sheet_contains_point_mm(vs, sh, c, 1e-3) {
						it.overhang_warn = true
						break
					}
				}
			}
		}
	}

	// 3. Part sheet_group_id + stable creation-order numbering per group
	Group_Entry :: struct {
		part_group_id: u32,
		min_item_id:   u32,
		group_str:     string,
	}
	groups := make([dynamic]Group_Entry, 0, 16, context.temp_allocator)
	for it in vs.items {
		if it.kind != .Part || it.diff_kind == .Removed { continue }
		found := -1
		for g, gi in groups {
			if g.part_group_id == it.part_group_id {
				found = gi
				break
			}
		}
		if found < 0 {
			append(&groups, Group_Entry{part_group_id = it.part_group_id, min_item_id = it.id})
		} else if it.id < groups[found].min_item_id {
			groups[found].min_item_id = it.id
		}
	}

	for &g in groups {
		ranks: [MAX_SHEET_COUNT]bool
		any_sheet := false
		for it in vs.items {
			if it.kind != .Part || it.diff_kind == .Removed || it.part_group_id != g.part_group_id {
				continue
			}
			if it.host_sheet_id != FLAT_ITEM_NONE {
				if sidx := vector_space_find_by_id(vs, it.host_sheet_id); sidx >= 0 {
					r := vs.items[sidx].sheet_rank
					if int(r) < MAX_SHEET_COUNT {
						ranks[r] = true
						any_sheet = true
					}
				}
			}
		}
		if !any_sheet {
			g.group_str = "?"
		} else {
			sb := strings.builder_make(context.temp_allocator)
			for r in 0 ..< MAX_SHEET_COUNT {
				if ranks[r] {
					buf: [2]u8
					strings.write_string(&sb, sheet_rank_to_str(u16(r), &buf))
				}
			}
			g.group_str = strings.to_string(sb)
		}
	}

	// Sort groups by (group_str, min_item_id) so identical sheet groups get stable 1, 2, 3...
	for i in 1 ..< len(groups) {
		key := groups[i]
		j := i - 1
		for j >= 0 && (groups[j].group_str > key.group_str || (groups[j].group_str == key.group_str && groups[j].min_item_id > key.min_item_id)) {
			groups[j + 1] = groups[j]
			j -= 1
		}
		groups[j + 1] = key
	}

	prev_group := ""
	seq_num := 0
	for g in groups {
		if g.group_str != prev_group {
			prev_group = g.group_str
			seq_num = 1
		} else {
			seq_num += 1
		}
		full_id := fmt.tprintf("%s%d", g.group_str, seq_num)
		for &it in vs.items {
			if it.kind == .Part && it.diff_kind != .Removed && it.part_group_id == g.part_group_id {
				flat_item_set_computed_id(&it, full_id)
			}
		}
	}

	// 4. Labels mirror explicit parent_id computed_id and warm derived single-line stroke geometry in label_cache
	for &it in vs.items {
		if it.kind != .Label { continue }
		target_id := "?"
		if pidx := vector_space_find_by_id(vs, it.parent_id); pidx >= 0 {
			s := flat_item_computed_id(&vs.items[pidx])
			if len(s) > 0 { target_id = s }
		}
		flat_item_set_computed_id(&it, target_id)
		th := max(f64(1.0), it.text_height_mm)
		flat_item_set_geom_text(&it, target_id)
		it.geom_height_mm = th
		_ = vector_space_ensure_label_proj(vs, target_id, th)
	}
}

vector_space_add_sheet :: proc(
	vs: ^Vector_Space_State,
	size_mm: Vec2_f64 = {DEFAULT_SHEET_MM, DEFAULT_SHEET_MM},
	pos_mm: Vec2_f64 = {0, 0},
	has_pos: bool = false,
	with_label: bool = true,
) -> (sheet_id: u32, ok: bool) {
	rank, has_rank := vector_space_next_free_sheet_rank(vs)
	if !has_rank {
		return FLAT_ITEM_NONE, false
	}
	place := pos_mm
	if !has_pos {
		if b, has_b := vector_space_bbox_mm(vs); has_b {
			place = Vec2_f64{b.max.x + 24.0, b.min.y}
		} else {
			place = Vec2_f64{0, 0}
		}
	}
	vs.next_item_id += 1
	sid := vs.next_item_id
	sh := Flat_Item{
		id            = sid,
		parent_id     = FLAT_ITEM_NONE,
		kind          = .Sheet,
		pos_mm        = place,
		size_mm       = {max(f64(10.0), size_mm.x), max(f64(10.0), size_mm.y)},
		sheet_rank    = rank,
		host_sheet_id = FLAT_ITEM_NONE,
		arrival_t     = 1.0,
	}
	append(&vs.items, sh)

	if with_label {
		vs.next_item_id += 1
		lid := vs.next_item_id
		lbl := Flat_Item{
			id             = lid,
			parent_id      = sid,
			kind           = .Label,
			label_anchor   = .Bottom_Right,
			text_height_mm = 12.0,
			host_sheet_id  = FLAT_ITEM_NONE,
			arrival_t      = 1.0,
		}
		append(&vs.items, lbl)
	}

	vector_space_recompute_ids(vs)
	return sid, true
}

vector_space_add_label :: proc(
	vs: ^Vector_Space_State,
	parent_id: u32,
	text_height_mm: f64 = 8.0,
	anchor: Label_Anchor = .Free,
	local_pos_mm: Vec2_f64 = {0, 0},
	ephemeral: bool = false,
) -> (label_id: u32, ok: bool) {
	pidx := vector_space_find_by_id(vs, parent_id)
	if pidx < 0 {
		return FLAT_ITEM_NONE, false
	}
	vs.next_item_id += 1
	lid := vs.next_item_id
	lbl := Flat_Item{
		id             = lid,
		parent_id      = parent_id,
		kind           = .Label,
		pos_mm         = local_pos_mm,
		label_anchor   = anchor,
		text_height_mm = max(f64(1.0), text_height_mm),
		ephemeral      = ephemeral,
		host_sheet_id  = FLAT_ITEM_NONE,
		arrival_t      = 1.0,
	}
	append(&vs.items, lbl)
	vector_space_recompute_ids(vs)
	return lid, true
}

vector_space_seed_initial_sheet :: proc(vs: ^Vector_Space_State) {
	_, _ = vector_space_add_sheet(vs, {DEFAULT_SHEET_MM, DEFAULT_SHEET_MM}, {0, 0}, true, true)
	// Clear initial arrival flash so Frame 1 starts calm
	for &it in vs.items {
		it.arrival_t = 0.0
	}
}

vector_space_init :: proc(vs: ^Vector_Space_State, allocator := context.allocator) {
	vs^ = Vector_Space_State{
		allocator     = allocator,
		items         = make([dynamic]Flat_Item, 0, 32, allocator),
		label_cache   = make([dynamic]Label_Cache_Entry, 0, 16, allocator),
		selected_item = FLAT_ITEM_NONE,
		hovered_item  = FLAT_ITEM_NONE,
		zoom          = 1.15,
	}
	str_pool_init(&vs.str_pool, allocator)
	proj_pool_init(&vs.proj_pool, allocator)
	vector_space_seed_initial_sheet(vs)
}

vector_space_destroy :: proc(vs: ^Vector_Space_State) {
	for &it in vs.items {
		flat_item_destroy(&it, vs.allocator)
	}
	delete(vs.items)
	for &e in vs.label_cache {
		proj_face_destroy(&e.proj, vs.allocator)
	}
	delete(vs.label_cache)
	proj_pool_destroy(&vs.proj_pool)
	str_pool_destroy(&vs.str_pool)
	vs^ = Vector_Space_State{}
}

vector_space_clear :: proc(vs: ^Vector_Space_State) {
	for &it in vs.items {
		flat_item_destroy(&it, vs.allocator)
	}
	clear(&vs.items)
	for &e in vs.label_cache {
		proj_face_destroy(&e.proj, vs.allocator)
	}
	clear(&vs.label_cache)
	proj_pool_clear(&vs.proj_pool)
	str_pool_clear(&vs.str_pool)
	vs.next_item_id = 0
	vs.next_part_group_id = 0
	vs.selected_item = FLAT_ITEM_NONE
	vs.hovered_item = FLAT_ITEM_NONE
	vs.pan_mm = {0, 0}
	vs.zoom = 1.15
	vector_space_seed_initial_sheet(vs)
}

// Finds an open placement for a new Part inside the first Sheet (falling back right of existing items)
vector_space_next_part_placement_mm :: proc(vs: ^Vector_Space_State, part_w, part_h: f64) -> Vec2_f64 {
	gap :: f64(12.0)
	overlaps_parts :: proc(vs: ^Vector_Space_State, r: BBox2_f64) -> bool {
		for &it in vs.items {
			if it.kind != .Part || it.diff_kind == .Removed { continue }
			if pb, ok := flat_item_world_bbox_mm(vs, &it); ok {
				if r.min.x < pb.max.x + gap - 1e-3 && r.max.x + gap - 1e-3 > pb.min.x &&
				   r.min.y < pb.max.y + gap - 1e-3 && r.max.y + gap - 1e-3 > pb.min.y {
					return true
				}
			}
		}
		return false
	}

	for &sh in vs.items {
		if sh.kind != .Sheet { continue }
		spos, srot := flat_item_world_pose(vs, &sh)
		if math.abs(srot) > 1e-3 { continue }
		x0 := spos.x + gap
		y0 := spos.y + gap
		x1 := spos.x + sh.size_mm.x - gap
		y1 := spos.y + sh.size_mm.y - gap
		if part_w > (x1 - x0) || part_h > (y1 - y0) { continue }

		cand_y := y0
		for cand_y + part_h <= y1 + 1e-6 {
			cand_x := x0
			next_y := cand_y + 24.0
			for cand_x + part_w <= x1 + 1e-6 {
				cand_box := BBox2_f64{min = {cand_x, cand_y}, max = {cand_x + part_w, cand_y + part_h}}
				if !overlaps_parts(vs, cand_box) {
					return {cand_x, cand_y}
				}
				// Advance past the blocking part
				step_x := cand_x + 20.0
				for &it in vs.items {
					if it.kind != .Part || it.diff_kind == .Removed { continue }
					if pb, ok := flat_item_world_bbox_mm(vs, &it); ok {
						if cand_box.min.x < pb.max.x + gap - 1e-3 && cand_box.max.x + gap - 1e-3 > pb.min.x &&
						   cand_box.min.y < pb.max.y + gap - 1e-3 && cand_box.max.y + gap - 1e-3 > pb.min.y {
							step_x = max(step_x, pb.max.x + gap)
							next_y = max(next_y, pb.max.y + gap)
						}
					}
				}
				cand_x = step_x
			}
			cand_y = next_y
		}
	}

	if b, ok := vector_space_bbox_mm(vs); ok {
		return {b.max.x + 18.0, b.min.y}
	}
	return {gap, gap}
}

vector_space_upsert_flat :: proc(
	vs: ^Vector_Space_State,
	body_id: u32,
	face_id: u32,
	part_name: string,
	proj: Proj_Face_2D,
	keep_prev_for_diff: bool = false,
	comp_idx: u32 = max(u32),
	component_token: string = "",
	qty: u32 = 1,
	flipped_side: bool = false,
) -> u32 {
	new_proj_id := proj_pool_intern(&vs.proj_pool, proj)
	tok_id := str_pool_intern(&vs.str_pool, component_token)
	name_id := str_pool_intern(&vs.str_pool, part_name)
	// Update ALL existing Part instances sharing component_token (or source_body_id when tokenless)
	first_id := FLAT_ITEM_NONE
	new_w := proj.bbox.max.x - proj.bbox.min.x
	new_h := proj.bbox.max.y - proj.bbox.min.y
	for &it in vs.items {
		if it.kind != .Part || it.detached { continue }
		match := (len(component_token) > 0) ? (flat_item_token(vs, &it) == component_token) : (it.source_body_id == body_id)
		if !match { continue }
		old_sz := flat_item_local_size_mm(vs, &it)
		old_w := old_sz.x
		old_h := old_sz.y
		it.pending_proj_id = PROJ_ID_NONE
		if keep_prev_for_diff {
			it.prev_proj_id = it.proj_id
			it.diff_kind = .Modified
		} else {
			it.prev_proj_id = PROJ_ID_NONE
			it.diff_kind = .Unchanged
		}
		it.proj_id = new_proj_id
		it.source_body_id = body_id
		it.source_face_id = face_id
		it.source_comp_idx = comp_idx
		it.qty = max(qty, u32(1))
		it.flipped_side = flipped_side
		it.name_str_id = name_id
		if tok_id != STR_ID_NONE {
			it.token_str_id = tok_id
		}
		it.stale = false
		it.delta_w_mm = new_w - old_w
		it.delta_h_mm = new_h - old_h
		it.arrival_t = 1.0
		if first_id == FLAT_ITEM_NONE { first_id = it.id }
	}
	if first_id != FLAT_ITEM_NONE {
		vector_space_recompute_ids(vs)
		return first_id
	}

	placement := vector_space_next_part_placement_mm(vs, max(f64(1.0), new_w), max(f64(1.0), new_h))
	vs.next_item_id += 1
	vs.next_part_group_id += 1
	it := Flat_Item{
		id              = vs.next_item_id,
		parent_id       = FLAT_ITEM_NONE,
		kind            = .Part,
		pos_mm          = placement,
		source_body_id  = body_id,
		source_face_id  = face_id,
		source_comp_idx = comp_idx,
		qty             = max(qty, u32(1)),
		flipped_side    = flipped_side,
		part_group_id   = vs.next_part_group_id,
		token_str_id    = tok_id,
		name_str_id     = name_id,
		proj_id         = new_proj_id,
		diff_kind       = .Added,
		stale           = false,
		host_sheet_id   = FLAT_ITEM_NONE,
		arrival_t       = 1.0,
	}
	append(&vs.items, it)
	vector_space_recompute_ids(vs)
	return it.id
}

vector_space_prune_empty_groups :: proc(vs: ^Vector_Space_State) {
	for {
		removed_any := false
		for i := len(vs.items) - 1; i >= 0; i -= 1 {
			if vs.items[i].kind != .Group { continue }
			gid := vs.items[i].id
			has_child := false
			for &ch in vs.items {
				if ch.parent_id == gid {
					has_child = true
					break
				}
			}
			if !has_child {
				flat_item_destroy(&vs.items[i], vs.allocator)
				ordered_remove(&vs.items, i)
				if vs.selected_item == gid { vs.selected_item = FLAT_ITEM_NONE }
				if vs.hovered_item == gid { vs.hovered_item = FLAT_ITEM_NONE }
				removed_any = true
			}
		}
		if !removed_any { break }
	}
}

// Removes item_id and cascades to all descendants (parent_id chain)
vector_space_remove_item :: proc(vs: ^Vector_Space_State, item_id: u32) -> bool {
	if vector_space_find_by_id(vs, item_id) < 0 { return false }

	to_remove := make([]bool, len(vs.items), context.temp_allocator)
	for it, i in vs.items {
		if it.id == item_id || flat_item_is_descendant_of(vs, it.id, item_id) {
			to_remove[i] = true
		}
	}
	for i := len(vs.items) - 1; i >= 0; i -= 1 {
		if !to_remove[i] { continue }
		rid := vs.items[i].id
		flat_item_destroy(&vs.items[i], vs.allocator)
		ordered_remove(&vs.items, i)
		if vs.selected_item == rid { vs.selected_item = FLAT_ITEM_NONE }
		if vs.hovered_item == rid { vs.hovered_item = FLAT_ITEM_NONE }
	}
	vector_space_prune_empty_groups(vs)
	vector_space_recompute_ids(vs)
	return true
}

vector_space_delete_selected :: proc(vs: ^Vector_Space_State) -> int {
	to_remove := make([]bool, len(vs.items), context.temp_allocator)
	for it, i in vs.items {
		if it.selected {
			to_remove[i] = true
		}
	}
	// Cascade to any children whose ancestor is deleted
	for it, i in vs.items {
		if to_remove[i] { continue }
		for p, pi in vs.items {
			if to_remove[pi] && flat_item_is_descendant_of(vs, it.id, p.id) {
				to_remove[i] = true
				break
			}
		}
	}
	deleted := 0
	for i := len(vs.items) - 1; i >= 0; i -= 1 {
		if !to_remove[i] { continue }
		rid := vs.items[i].id
		flat_item_destroy(&vs.items[i], vs.allocator)
		ordered_remove(&vs.items, i)
		if vs.selected_item == rid { vs.selected_item = FLAT_ITEM_NONE }
		if vs.hovered_item == rid { vs.hovered_item = FLAT_ITEM_NONE }
		deleted += 1
	}
	if deleted > 0 {
		vector_space_prune_empty_groups(vs)
		vector_space_recompute_ids(vs)
	}
	return deleted
}

vector_space_collect_include_mask :: proc(vs: ^Vector_Space_State, allocator := context.temp_allocator) -> (include: []bool, any_sel: bool) {
	n := len(vs.items)
	include = make([]bool, n, allocator)
	for it, i in vs.items {
		if it.selected {
			include[i] = true
			any_sel = true
		}
	}
	if !any_sel { return include, false }

	// Include attached parent_id children (e.g. Sheet's Label, Part's Label), but NOT unselected Parts on a Sheet
	for it, i in vs.items {
		if include[i] { continue }
		for p, pi in vs.items {
			if include[pi] && flat_item_is_descendant_of(vs, it.id, p.id) {
				include[i] = true
				break
			}
		}
	}
	return include, true
}

vector_space_collect_free_sheet_ranks :: proc(vs: ^Vector_Space_State, needed: int, allocator := context.temp_allocator) -> (free_ranks: []u16, ok: bool) {
	if needed <= 0 { return nil, true }
	used_ranks: [MAX_SHEET_COUNT]bool
	for it in vs.items {
		if it.kind == .Sheet && int(it.sheet_rank) < MAX_SHEET_COUNT {
			used_ranks[it.sheet_rank] = true
		}
	}
	ranks := make([dynamic]u16, 0, needed, allocator)
	for r in 0 ..< MAX_SHEET_COUNT {
		if len(ranks) >= needed { break }
		if !used_ranks[r] { append(&ranks, u16(r)) }
	}
	if len(ranks) < needed {
		return nil, false
	}
	return ranks[:], true
}

flat_item_clone_for_vs :: proc(vs: ^Vector_Space_State, src: ^Flat_Item, new_id: u32, selected_flag: bool, ephemeral_flag: bool) -> Flat_Item {
	_ = vs
	clone := src^
	clone.id = new_id
	clone.selected = selected_flag
	clone.hovered = false
	clone.ephemeral = ephemeral_flag
	clone.prev_selected = false
	clone.in_transform = false
	clone.arrival_t = 1.0
	if clone.kind == .Label {
		// Clear cached geom_text so recompute_ids rebuilds stroke geometry for the new parent ID
		clone.geom_text_len = 0
	}
	return clone
}

flat_item_bake_bottom_right_anchor :: proc(vs: ^Vector_Space_State, it: ^Flat_Item) {
	if it.kind == .Label && it.label_anchor == .Bottom_Right && it.parent_id != FLAT_ITEM_NONE {
		if pidx := vector_space_find_by_id(vs, it.parent_id); pidx >= 0 {
			par := &vs.items[pidx]
			p_size := flat_item_local_size_mm(vs, par)
			c_size := flat_item_local_size_mm(vs, it)
			margin := min(f64(8.0), min(p_size.x, p_size.y) * 0.15)
			it.pos_mm = Vec2_f64{
				p_size.x * 0.5 - margin - c_size.x * 0.5,
				p_size.y * 0.5 - margin - c_size.y * 0.5,
			}
			it.label_anchor = .Free
		}
	}
}

vector_space_duplicate_selected :: proc(vs: ^Vector_Space_State, mark_ephemeral: bool = false) -> (new_count: int, ok: bool) {
	n_orig := len(vs.items)
	if n_orig == 0 { return 0, false }

	include, any_sel := vector_space_collect_include_mask(vs, context.temp_allocator)
	if !any_sel { return 0, false }

	// Pre-check available sheet ranks before mutating anything
	sheet_clone_cnt := 0
	for it, i in vs.items {
		if include[i] && it.kind == .Sheet { sheet_clone_cnt += 1 }
	}
	free_ranks, has_ranks := vector_space_collect_free_sheet_ranks(vs, sheet_clone_cnt, context.temp_allocator)
	if !has_ranks {
		return 0, false
	}

	// Save prior selection on original items and clear selection so only clones become selected
	id_map_old := make([dynamic]u32, 0, n_orig, context.temp_allocator)
	id_map_new := make([dynamic]u32, 0, n_orig, context.temp_allocator)

	for &it in vs.items {
		it.prev_selected = it.selected
		it.selected = false
		it.ephemeral = false
	}

	// When duplicating Sheets non-interactively (e.g. Inspector Duplicate / headless), place beside existing items
	next_sheet_x := f64(0)
	if !mark_ephemeral && sheet_clone_cnt > 0 {
		if b, has_b := vector_space_bbox_mm(vs); has_b {
			next_sheet_x = b.max.x + 24.0
		}
	}

	sheet_ri := 0
	clones := make([dynamic]Flat_Item, 0, n_orig, context.temp_allocator)
	for i in 0 ..< n_orig {
		if !include[i] { continue }
		src := &vs.items[i]
		vs.next_item_id += 1
		nid := vs.next_item_id
		append(&id_map_old, src.id)
		append(&id_map_new, nid)

		clone := flat_item_clone_for_vs(vs, src, nid, src.prev_selected, mark_ephemeral)
		if clone.kind == .Sheet {
			clone.sheet_rank = free_ranks[sheet_ri]
			sheet_ri += 1
			if !mark_ephemeral {
				clone.pos_mm.x = next_sheet_x
				next_sheet_x += clone.size_mm.x + 24.0
			}
		}
		append(&clones, clone)
	}

	// Remap parent_id when the parent was also cloned
	for &c in clones {
		if c.parent_id != FLAT_ITEM_NONE {
			for k in 0 ..< len(id_map_old) {
				if id_map_old[k] == c.parent_id {
					c.parent_id = id_map_new[k]
					break
				}
			}
		}
	}

	vs.selected_item = FLAT_ITEM_NONE
	for c in clones {
		append(&vs.items, c)
		if c.selected {
			vs.selected_item = c.id
		}
	}
	vector_space_recompute_ids(vs)
	return len(clones), true
}

Align_Mode :: enum u8 {
	None,
	Left,
	Right,
	Top,
	Bottom,
	Center_H, // Align vertical centers onto a horizontal centerline (adjusts Y: cy = ref_cy)
	Center_V, // Align horizontal centers onto a vertical centerline (adjusts X: cx = ref_cx)
}

PATTERN_MAX_AXIS_COUNT  :: 64
PATTERN_MAX_TOTAL_CELLS :: 256

vector_space_collect_align_top_indices :: proc(vs: ^Vector_Space_State, allocator := context.temp_allocator) -> []int {
	indices := make([dynamic]int, 0, len(vs.items), allocator)
	for &it, i in vs.items {
		if !it.selected { continue }
		skip := false
		if it.parent_id != FLAT_ITEM_NONE {
			for &anc in vs.items {
				if anc.selected && flat_item_is_descendant_of(vs, it.id, anc.id) {
					skip = true
					break
				}
			}
		}
		if !skip && it.kind == .Part && it.host_sheet_id != FLAT_ITEM_NONE {
			if sidx := vector_space_find_by_id(vs, it.host_sheet_id); sidx >= 0 && vs.items[sidx].selected {
				skip = true
			}
		}
		if !skip {
			append(&indices, i)
		}
	}
	return indices[:]
}

vector_space_align_target_info :: proc(vs: ^Vector_Space_State) -> (top_count: int, ref_bbox: BBox2_f64, ok: bool) {
	top := vector_space_collect_align_top_indices(vs, context.temp_allocator)
	top_count = len(top)
	if top_count >= 2 {
		init := false
		for idx in top {
			if fb, has := flat_item_world_bbox_mm(vs, &vs.items[idx]); has {
				bbox2_expand_point(&ref_bbox, fb.min, &init)
				bbox2_expand_point(&ref_bbox, fb.max, &init)
			}
		}
		return top_count, ref_bbox, init
	}
	if top_count == 1 {
		it := &vs.items[top[0]]
		if it.kind == .Part && it.host_sheet_id != FLAT_ITEM_NONE {
			if sidx := vector_space_find_by_id(vs, it.host_sheet_id); sidx >= 0 {
				if sb, has := flat_item_world_bbox_mm(vs, &vs.items[sidx]); has {
					return 1, sb, true
				}
			}
		}
		if it.parent_id != FLAT_ITEM_NONE {
			if pidx := flat_item_geometric_parent_idx(vs, it); pidx >= 0 {
				if pb, has := flat_item_world_bbox_mm(vs, &vs.items[pidx]); has {
					return 1, pb, true
				}
			}
		}
	}
	return top_count, {}, false
}

vector_space_align_selected :: proc(vs: ^Vector_Space_State, mode: Align_Mode) -> (moved_count: int, ref_bbox: BBox2_f64, ok: bool) {
	top := vector_space_collect_align_top_indices(vs, context.temp_allocator)
	_, ref_bbox, ok = vector_space_align_target_info(vs)
	if !ok { return 0, {}, false }
	if mode == .None { return 0, ref_bbox, true }

	ref_cx := (ref_bbox.min.x + ref_bbox.max.x) * 0.5
	ref_cy := (ref_bbox.min.y + ref_bbox.max.y) * 0.5

	apply_world_delta :: proc(vs: ^Vector_Space_State, it: ^Flat_Item, delta: Vec2_f64) {
		flat_item_bake_bottom_right_anchor(vs, it)
		if pidx := flat_item_geometric_parent_idx(vs, it); pidx >= 0 {
			_, p_rot := flat_item_world_pose(vs, &vs.items[pidx])
			it.pos_mm += rotate_vec2_cw_deg(delta, -p_rot)
		} else {
			it.pos_mm += delta
		}
	}

	for idx in top {
		ib, has_ib := flat_item_world_bbox_mm(vs, &vs.items[idx])
		if !has_ib { continue }
		delta := Vec2_f64{0, 0}
		switch mode {
		case .None:
		case .Left:     delta.x = ref_bbox.min.x - ib.min.x
		case .Right:    delta.x = ref_bbox.max.x - ib.max.x
		case .Top:      delta.y = ref_bbox.min.y - ib.min.y
		case .Bottom:   delta.y = ref_bbox.max.y - ib.max.y
		case .Center_H: delta.y = ref_cy - (ib.min.y + ib.max.y) * 0.5
		case .Center_V: delta.x = ref_cx - (ib.min.x + ib.max.x) * 0.5
		}
		if math.abs(delta.x) <= 1e-9 && math.abs(delta.y) <= 1e-9 { continue }

		it := &vs.items[idx]
		if it.kind == .Group {
			gid := it.id
			for &ch in vs.items {
				if ch.kind == .Group { continue }
				if flat_item_is_descendant_of(vs, ch.id, gid) {
					gp := flat_item_geometric_parent_idx(vs, &ch)
					if gp >= 0 && flat_item_is_descendant_of(vs, vs.items[gp].id, gid) { continue }
					apply_world_delta(vs, &ch, delta)
					if ch.kind == .Sheet {
						sheet_id := ch.id
						for &pt in vs.items {
							if pt.kind == .Part && pt.host_sheet_id == sheet_id {
								apply_world_delta(vs, &pt, delta)
							}
						}
					}
				}
			}
		} else {
			apply_world_delta(vs, it, delta)
			if it.kind == .Sheet {
				sheet_id := it.id
				for &pt in vs.items {
					if pt.kind == .Part && pt.host_sheet_id == sheet_id {
						apply_world_delta(vs, &pt, delta)
					}
				}
			}
		}
		moved_count += 1
	}

	vector_space_recompute_ids(vs)
	return moved_count, ref_bbox, true
}

vector_space_pattern_selected :: proc(
	vs: ^Vector_Space_State,
	count_1: int,
	step_1_mm: Vec2_f64,
	count_2: int,
	step_2_mm: Vec2_f64,
) -> (created_count: int, ok: bool) {
	n_orig := len(vs.items)
	if n_orig == 0 { return 0, false }
	if count_1 < 1 || count_2 < 1 || count_1 > PATTERN_MAX_AXIS_COUNT || count_2 > PATTERN_MAX_AXIS_COUNT {
		return 0, false
	}
	total_cells := count_1 * count_2
	if total_cells < 2 || total_cells > PATTERN_MAX_TOTAL_CELLS {
		return 0, false
	}
	if math.is_nan(step_1_mm.x) || math.is_nan(step_1_mm.y) || math.is_nan(step_2_mm.x) || math.is_nan(step_2_mm.y) {
		return 0, false
	}

	include, any_sel := vector_space_collect_include_mask(vs, context.temp_allocator)
	if !any_sel { return 0, false }

	// Pre-check available sheet ranks before mutating anything
	sheet_clone_cnt := 0
	for it, i in vs.items {
		if include[i] && it.kind == .Sheet { sheet_clone_cnt += 1 }
	}
	free_ranks, has_ranks := vector_space_collect_free_sheet_ranks(vs, sheet_clone_cnt * (total_cells - 1), context.temp_allocator)
	if !has_ranks {
		return 0, false
	}

	// Build parent-included flag per original item so children cloned alongside parents don't double-offset
	parent_included := make([]bool, n_orig, context.temp_allocator)
	for i in 0 ..< n_orig {
		if !include[i] || vs.items[i].parent_id == FLAT_ITEM_NONE { continue }
		if pidx := vector_space_find_by_id(vs, vs.items[i].parent_id); pidx >= 0 && include[pidx] {
			parent_included[i] = true
		}
	}

	// Create empty structural .Group parent wrapping the original top-level items and all generated copies
	top_reparent := make([]bool, n_orig, context.temp_allocator)
	common_parent := FLAT_ITEM_NONE
	common_parent_init := false
	for i in 0 ..< n_orig {
		if !include[i] || parent_included[i] { continue }
		if flat_item_geometric_parent_idx(vs, &vs.items[i]) >= 0 { continue }
		top_reparent[i] = true
		if !common_parent_init {
			common_parent = vs.items[i].parent_id
			common_parent_init = true
		} else if vs.items[i].parent_id != common_parent {
			common_parent = FLAT_ITEM_NONE
		}
	}

	grp_id := FLAT_ITEM_NONE
	if common_parent_init {
		vs.next_item_id += 1
		grp_id = vs.next_item_id
		grp_name := (count_2 > 1) \
			? fmt.tprintf("Array %dx%d", count_1, count_2) \
			: fmt.tprintf("Array %d", count_1)
		grp := Flat_Item{
			id          = grp_id,
			parent_id   = common_parent,
			kind        = .Group,
			name_str_id = str_pool_intern(&vs.str_pool, grp_name),
		}
		for i in 0 ..< n_orig {
			if top_reparent[i] {
				vs.items[i].parent_id = grp_id
			}
		}
		append(&vs.items, grp)
	}

	for &it in vs.items {
		it.prev_selected = false
		it.ephemeral = false
	}

	id_map_old := make([dynamic]u32, 0, n_orig, context.temp_allocator)
	id_map_new := make([dynamic]u32, 0, n_orig, context.temp_allocator)
	cell_clones := make([dynamic]Flat_Item, 0, n_orig, context.temp_allocator)
	sheet_ri := 0

	for j in 0 ..< count_2 {
		for i in 0 ..< count_1 {
			if i == 0 && j == 0 { continue }
			cell_off := step_1_mm * f64(i) + step_2_mm * f64(j)
			clear(&id_map_old)
			clear(&id_map_new)
			clear(&cell_clones)

			for idx in 0 ..< n_orig {
				if !include[idx] { continue }
				src := &vs.items[idx]
				vs.next_item_id += 1
				nid := vs.next_item_id
				append(&id_map_old, src.id)
				append(&id_map_new, nid)

				clone := flat_item_clone_for_vs(vs, src, nid, src.selected, false)
				if clone.kind == .Sheet {
					clone.sheet_rank = free_ranks[sheet_ri]
					sheet_ri += 1
				}
				geom_pidx := flat_item_geometric_parent_idx(vs, src)
				if top_reparent[idx] {
					clone.parent_id = grp_id
					clone.pos_mm += cell_off
				} else if geom_pidx < 0 {
					clone.pos_mm += cell_off
				} else if !parent_included[idx] {
					flat_item_bake_bottom_right_anchor(vs, &clone)
					_, p_rot := flat_item_world_pose(vs, &vs.items[geom_pidx])
					clone.pos_mm += rotate_vec2_cw_deg(cell_off, -p_rot)
				}
				append(&cell_clones, clone)
			}

			// Remap parent_id when the parent was cloned in this cell
			for &c in cell_clones {
				if c.parent_id != FLAT_ITEM_NONE {
					for k in 0 ..< len(id_map_old) {
						if id_map_old[k] == c.parent_id {
							c.parent_id = id_map_new[k]
							break
						}
					}
				}
			}

			for c in cell_clones {
				append(&vs.items, c)
				if c.selected {
					vs.selected_item = c.id
				}
				created_count += 1
			}
		}
	}

	vector_space_recompute_ids(vs)
	return created_count, true
}

proj_face_rotate_90_cw_2d :: proc(p: ^Proj_Face_2D) {
	rot_pt :: proc(v: Vec2_f64) -> Vec2_f64 { return {v.y, -v.x} }
	bbox_init := false
	p.bbox = BBox2_f64{}
	for &lp in p.loops {
		for &seg in lp.segments {
			switch seg.kind {
			case .Line:
				seg.p0 = rot_pt(seg.p0)
				seg.p1 = rot_pt(seg.p1)
				bbox2_expand_point(&p.bbox, seg.p0, &bbox_init)
				bbox2_expand_point(&p.bbox, seg.p1, &bbox_init)
			case .Arc:
				seg.center = rot_pt(seg.center)
				seg.start_angle -= 0.5 * math.PI
				seg.end_angle -= 0.5 * math.PI
				seg.p0 = {seg.center.x + seg.radius * math.cos(seg.start_angle), seg.center.y + seg.radius * math.sin(seg.start_angle)}
				seg.p1 = {seg.center.x + seg.radius * math.cos(seg.end_angle), seg.center.y + seg.radius * math.sin(seg.end_angle)}
				bbox2_expand_arc(&p.bbox, seg.center, seg.radius, seg.start_angle, seg.end_angle, seg.is_ccw, &bbox_init)
			case .Circle:
				seg.center = rot_pt(seg.center)
				seg.p0 = seg.center
				bbox2_expand_point(&p.bbox, {seg.center.x - seg.radius, seg.center.y - seg.radius}, &bbox_init)
				bbox2_expand_point(&p.bbox, {seg.center.x + seg.radius, seg.center.y + seg.radius}, &bbox_init)
			case .Polyline:
				for &pt in seg.points {
					pt = rot_pt(pt)
					bbox2_expand_point(&p.bbox, pt, &bbox_init)
				}
			case .Cubic_Bezier:
				seg.p0 = rot_pt(seg.p0)
				seg.c1 = rot_pt(seg.c1)
				seg.c2 = rot_pt(seg.c2)
				seg.p1 = rot_pt(seg.p1)
				bbox2_expand_cubic_bezier(&p.bbox, seg.p0, seg.c1, seg.c2, seg.p1, &bbox_init)
			}
		}
	}
}

proj_faces_geometrically_equal :: proc(a, b: ^Proj_Face_2D) -> bool {
	aw := a.bbox.max.x - a.bbox.min.x
	ah := a.bbox.max.y - a.bbox.min.y
	bw := b.bbox.max.x - b.bbox.min.x
	bh := b.bbox.max.y - b.bbox.min.y
	if math.abs(aw - bw) > DIFF_DIST_TOL_MM || math.abs(ah - bh) > DIFF_DIST_TOL_MM {
		return false
	}
	if len(a.loops) != len(b.loops) {
		return false
	}
	for i in 0 ..< len(a.loops) {
		la := &a.loops[i]
		lb := &b.loops[i]
		if la.is_outer != lb.is_outer || la.layer != lb.layer || len(la.segments) != len(lb.segments) {
			return false
		}
		for s in 0 ..< len(la.segments) {
			sa := &la.segments[s]
			sb := &lb.segments[s]
			if sa.kind != sb.kind { return false }
			if math.abs(sa.radius - sb.radius) > DIFF_DIST_TOL_MM { return false }
		}
	}
	return true
}

vector_space_apply_model_diff :: proc(vs: ^Vector_Space_State, curr_snap: ^Render_Snapshot, diff: ^Model_Diff) {
	if curr_snap == nil {
		return
	}
	cm := &curr_snap.model

	// Match each unique non-detached part_group_id by persistent component_token (fallback part_name)
	Group_Match :: struct {
		part_group_id:    u32,
		matched_comp_idx: int,
		matched_body_idx: int,
	}
	gmatches := make([dynamic]Group_Match, 0, 16, context.temp_allocator)
	used_comps := make([]bool, len(cm.components), context.temp_allocator)
	used_bodies := make([]bool, len(cm.bodies), context.temp_allocator)

	for &it in vs.items {
		if it.kind != .Part || it.detached { continue }
		it_tok := flat_item_token(vs, &it)
		it_name := flat_item_name(vs, &it)
		gi := -1
		for g, idx in gmatches {
			if g.part_group_id == it.part_group_id {
				gi = idx
				break
			}
		}
		if gi < 0 {
			matched_comp := -1
			matched_body := -1
			if len(it_tok) > 0 {
				for ci in 0 ..< len(cm.components) {
					if !used_comps[ci] && brep_component_token(cm, ci) == it_tok {
						matched_comp = ci
						used_comps[ci] = true
						break
					}
				}
				if matched_comp >= 0 {
					for node in cm.nodes {
						if node.component_idx == u32(matched_comp) && node.display_body_id != max(u32) {
							matched_body = int(node.display_body_id)
							break
						}
					}
					if matched_body < 0 && cm.components[matched_comp].flat_body_id != max(u32) {
						matched_body = int(cm.components[matched_comp].flat_body_id)
					}
				}
			} else {
				for bi in 0 ..< len(cm.bodies) {
					if !used_bodies[bi] && !brep_body_is_flat_only(cm, u32(bi)) && brep_body_name(cm, bi) == it_name {
						matched_body = bi
						used_bodies[bi] = true
						if cm.bodies[bi].component_idx != max(u32) {
							matched_comp = int(cm.bodies[bi].component_idx)
						}
						break
					}
				}
			}
			append(&gmatches, Group_Match{
				part_group_id    = it.part_group_id,
				matched_comp_idx = matched_comp,
				matched_body_idx = matched_body,
			})
			gi = len(gmatches) - 1
		}

		matched_comp := gmatches[gi].matched_comp_idx
		matched_body := gmatches[gi].matched_body_idx
		if matched_comp < 0 && matched_body < 0 {
			it.pending_proj_id = PROJ_ID_NONE
			it.diff_kind = .Removed
			it.stale = true
			it.source_body_id = max(u32)
			it.source_comp_idx = max(u32)
			continue
		}
		if matched_body >= 0 {
			it.source_body_id = u32(matched_body)
		}
		if matched_comp >= 0 {
			it.source_comp_idx = u32(matched_comp)
			new_cname := brep_component_name(cm, matched_comp)
			if len(new_cname) > 0 && it_name != new_cname {
				it.name_str_id = str_pool_intern(&vs.str_pool, new_cname)
			}
		}

		// Determine conflict state for this part group
		conflict := Diff_Conflict_Kind.Added_Part
		has_conflict := false
		if diff != nil && diff.active {
			for ch in diff.changes {
				if ch.resolution != .Pending { continue }
				if (it.part_group_id != 0 && ch.part_group_id == it.part_group_id) ||
				   (matched_comp >= 0 && ch.curr_comp_idx == u32(matched_comp)) ||
				   (matched_body >= 0 && ch.curr_body_id == u32(matched_body)) {
					conflict = ch.conflict
					has_conflict = true
					break
				}
			}
		}

		if !has_conflict {
			it.pending_proj_id = PROJ_ID_NONE
			it.diff_kind = .Unchanged
			it.stale = false
			it.delta_w_mm = 0
			it.delta_h_mm = 0
			continue
		}

		switch conflict {
		case .Geometry_Changed:
			new_proj: Proj_Face_2D
			perr := Project_Error.Face_Not_Planar
			if matched_comp >= 0 && matched_comp < len(curr_snap.comp_analysis) && curr_snap.comp_analysis[matched_comp].lay_flattable {
				new_proj, perr = project_component_flat(cm, matched_comp, curr_snap.comp_analysis[matched_comp], it.flipped_side, context.temp_allocator)
			} else if matched_body >= 0 {
				if fid, ok_f := brep_best_planar_face_for_body(cm, u32(matched_body)); ok_f {
					new_proj, perr = project_planar_face(cm, fid, context.temp_allocator)
				}
			}
			if perr == .None {
				old_sz := flat_item_local_size_mm(vs, &it)
				old_w := old_sz.x
				old_h := old_sz.y
				new_w := new_proj.bbox.max.x - new_proj.bbox.min.x
				new_h := new_proj.bbox.max.y - new_proj.bbox.min.y
				if math.abs(new_w - new_h) > 1.0 && math.abs(new_w - old_h) + math.abs(new_h - old_w) + 1.0 < math.abs(new_w - old_w) + math.abs(new_h - old_h) {
					proj_face_rotate_90_cw_2d(&new_proj)
					new_w = new_proj.bbox.max.x - new_proj.bbox.min.x
					new_h = new_proj.bbox.max.y - new_proj.bbox.min.y
				}
				// Non-destructive: keep accepted old geometry in it.proj_id, store proposed geometry in it.pending_proj_id
				it.pending_proj_id = proj_pool_intern(&vs.proj_pool, new_proj)
				it.source_face_id = new_proj.face_id
				it.diff_kind = .Modified
				it.stale = true
				it.delta_w_mm = new_w - old_w
				it.delta_h_mm = new_h - old_h
			}
		case .Became_Non_Flat, .Qty_Changed:
			it.pending_proj_id = PROJ_ID_NONE
			it.diff_kind = .Modified
			it.stale = true
		case .Missing_Part, .Removed_Unlaid:
			it.pending_proj_id = PROJ_ID_NONE
			it.diff_kind = .Removed
			it.stale = true
		case .Added_Part:
		}
	}
	vector_space_recompute_ids(vs)
}

vector_space_sync_updated :: proc(vs: ^Vector_Space_State) {
	// Remove .Removed non-detached parts (cascading to attached labels); accept pending geometry on remaining parts
	removed_ids := make([dynamic]u32, 0, 8, context.temp_allocator)
	for &it in vs.items {
		if it.kind == .Part && !it.detached && it.diff_kind == .Removed {
			append(&removed_ids, it.id)
		}
	}
	for rid in removed_ids {
		_ = vector_space_remove_item(vs, rid)
	}
	for &it in vs.items {
		if it.kind != .Part { continue }
		if it.pending_proj_id != PROJ_ID_NONE {
			it.proj_id = it.pending_proj_id
			it.pending_proj_id = PROJ_ID_NONE
		}
		it.prev_proj_id = PROJ_ID_NONE
		it.stale = false
		it.diff_kind = .Unchanged
		it.delta_w_mm = 0
		it.delta_h_mm = 0
		it.arrival_t = 1.0
	}
	vector_space_recompute_ids(vs)
}

vector_space_selected_count :: proc(vs: ^Vector_Space_State) -> int {
	cnt := 0
	for it in vs.items {
		if it.selected { cnt += 1 }
	}
	return cnt
}

vector_space_clear_selection :: proc(vs: ^Vector_Space_State) {
	for &it in vs.items {
		it.selected = false
	}
	vs.selected_item = FLAT_ITEM_NONE
}

// Maps a projected 2D face point (Y-up) into Vector Space / SVG sheet-mm (Y-down), rotated around the item's midpoint
flat_map_point_sheet_mm :: proc(offset_mm: Vec2_f64, rotation_deg: f64, b: BBox2_f64, p: Vec2_f64) -> Vec2_f64 {
	hw := (b.max.x - b.min.x) * 0.5
	hh := (b.max.y - b.min.y) * 0.5
	center := Vec2_f64{offset_mm.x + hw, offset_mm.y + hh}
	dx := (p.x - b.min.x) - hw
	dy := (b.max.y - p.y) - hh
	if math.abs(rotation_deg) < 1e-12 {
		return Vec2_f64{center.x + dx, center.y + dy}
	}
	theta := rotation_deg * (math.PI / 180.0)
	c := math.cos(theta)
	s := math.sin(theta)
	return Vec2_f64{
		center.x + dx * c - dy * s,
		center.y + dx * s + dy * c,
	}
}

flat_apply_rotation_around_pivot :: proc(
	vs: ^Vector_Space_State,
	it: ^Flat_Item,
	base_pos_mm: Vec2_f64,
	base_rot_deg: f64,
	pivot_mm: Vec2_f64,
	delta_deg: f64,
) {
	half := flat_item_local_size_mm(vs, it) * 0.5
	base_center := base_pos_mm + half
	rel := base_center - pivot_mm
	rot_center := pivot_mm + rotate_vec2_cw_deg(rel, delta_deg)
	it.pos_mm = rot_center - half
	it.rot_deg = normalize_deg_180(base_rot_deg + delta_deg)
}

vector_space_selected_midpoint_mm :: proc(vs: ^Vector_Space_State) -> (mid: Vec2_f64, ok: bool) {
	sel_count := 0
	last_idx := -1
	b: BBox2_f64
	init := false
	for &it, idx in vs.items {
		if !it.selected { continue }
		sel_count += 1
		last_idx = idx
		if fb, has := flat_item_world_bbox_mm(vs, &it); has {
			bbox2_expand_point(&b, fb.min, &init)
			bbox2_expand_point(&b, fb.max, &init)
		}
	}
	if sel_count == 0 {
		return {}, false
	}
	if sel_count == 1 {
		return flat_item_world_center_mm(vs, &vs.items[last_idx]), true
	}
	return Vec2_f64{(b.min.x + b.max.x) * 0.5, (b.min.y + b.max.y) * 0.5}, init
}

vector_space_bbox_mm :: proc(vs: ^Vector_Space_State) -> (b: BBox2_f64, ok: bool) {
	if len(vs.items) == 0 {
		return {}, false
	}
	init := false
	for &it in vs.items {
		if fb, has := flat_item_world_bbox_mm(vs, &it); has {
			bbox2_expand_point(&b, fb.min, &init)
			bbox2_expand_point(&b, fb.max, &init)
		}
	}
	return b, init
}

// Export all Vector Space Flat_Items into a single multi-color SVG (Sheets, Parts, Labels in distinct colors/groups)
export_vector_space_svg :: proc(vs: ^Vector_Space_State, allocator := context.temp_allocator) -> (svg: string, ok: bool) {
	sheet_box, has := vector_space_bbox_mm(vs)
	if !has {
		return "", false
	}
	sw := max(f64(1.0), sheet_box.max.x - sheet_box.min.x)
	sh := max(f64(1.0), sheet_box.max.y - sheet_box.min.y)

	sb := strings.builder_make(allocator)
	fmt.sbprintf(
		&sb,
		"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" +
		"<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"%.6fmm\" height=\"%.6fmm\" viewBox=\"0 0 %.6f %.6f\">\n",
		sw, sh, sw, sh,
	)

	map_svg :: proc(pos_mm: Vec2_f64, rot_deg: f64, pb, sheet_box: BBox2_f64, p: Vec2_f64) -> Vec2_f64 {
		q := flat_map_point_sheet_mm(pos_mm, rot_deg, pb, p)
		return Vec2_f64{q.x - sheet_box.min.x, q.y - sheet_box.min.y}
	}

	append_pool_loop_svg_d :: proc(sb: ^strings.Builder, pp: ^Proj_Pool, lp: Packed_Proj_Loop, pos: Vec2_f64, rot: f64, pb, sheet_box: BBox2_f64) {
		started := false
		cur_pt: Vec2_f64
		ss := int(lp.seg_start)
		for si in 0 ..< int(lp.seg_count) {
			seg := pp.segs[ss + si]
			switch Proj_Seg_Kind(seg.kind) {
			case .Line:
				p0 := map_svg(pos, rot, pb, sheet_box, seg.p0)
				p1 := map_svg(pos, rot, pb, sheet_box, seg.p1)
				if !started || math.hypot(p0.x - cur_pt.x, p0.y - cur_pt.y) > 1e-2 {
					fmt.sbprintf(sb, "M %.6f %.6f ", p0.x, p0.y)
					started = true
				}
				fmt.sbprintf(sb, "L %.6f %.6f ", p1.x, p1.y)
				cur_pt = p1
			case .Arc:
				p0 := map_svg(pos, rot, pb, sheet_box, seg.p0)
				p1 := map_svg(pos, rot, pb, sheet_box, seg.p1)
				if !started || math.hypot(p0.x - cur_pt.x, p0.y - cur_pt.y) > 1e-2 {
					fmt.sbprintf(sb, "M %.6f %.6f ", p0.x, p0.y)
					started = true
				}
				is_ccw := seg.is_ccw != 0
				sweep_flag := is_ccw ? 0 : 1
				delta := is_ccw ? normalize_angle_2pi(seg.end_angle - seg.start_angle) : normalize_angle_2pi(seg.start_angle - seg.end_angle)
				large_arc := delta > math.PI ? 1 : 0
				fmt.sbprintf(sb, "A %.6f %.6f 0 %d %d %.6f %.6f ", seg.radius, seg.radius, large_arc, sweep_flag, p1.x, p1.y)
				cur_pt = p1
			case .Circle:
				c := map_svg(pos, rot, pb, sheet_box, seg.center)
				sweep := (seg.is_ccw != 0) ? 0 : 1
				fmt.sbprintf(
					sb,
					"M %.6f %.6f A %.6f %.6f 0 1 %d %.6f %.6f A %.6f %.6f 0 1 %d %.6f %.6f ",
					c.x + seg.radius, c.y,
					seg.radius, seg.radius, sweep, c.x - seg.radius, c.y,
					seg.radius, seg.radius, sweep, c.x + seg.radius, c.y,
				)
				cur_pt = {c.x + seg.radius, c.y}
				started = true
			case .Polyline:
				ps := int(seg.pt_start)
				for idx in 0 ..< int(seg.pt_count) {
					pt := Vec2_f64{pp.pts_x[ps + idx], pp.pts_y[ps + idx]}
					mp := map_svg(pos, rot, pb, sheet_box, pt)
					if idx == 0 {
						if !started || math.hypot(mp.x - cur_pt.x, mp.y - cur_pt.y) > 1e-2 {
							fmt.sbprintf(sb, "M %.6f %.6f ", mp.x, mp.y)
							started = true
						}
					} else {
						fmt.sbprintf(sb, "L %.6f %.6f ", mp.x, mp.y)
					}
					cur_pt = mp
				}
			case .Cubic_Bezier:
				p0 := map_svg(pos, rot, pb, sheet_box, seg.p0)
				c1 := map_svg(pos, rot, pb, sheet_box, seg.c1)
				c2 := map_svg(pos, rot, pb, sheet_box, seg.c2)
				p1 := map_svg(pos, rot, pb, sheet_box, seg.p1)
				if !started || math.hypot(p0.x - cur_pt.x, p0.y - cur_pt.y) > 1e-2 {
					fmt.sbprintf(sb, "M %.6f %.6f ", p0.x, p0.y)
					started = true
				}
				fmt.sbprintf(sb, "C %.6f %.6f %.6f %.6f %.6f %.6f ", c1.x, c1.y, c2.x, c2.y, p1.x, p1.y)
				cur_pt = p1
			}
		}
		if lp.is_open == 0 {
			fmt.sbprint(sb, "Z ")
		}
	}

	pp := &vs.proj_pool

	// 1. Sheets (Blue reference boundary)
	fmt.sbprint(&sb, "  <g id=\"sheets\" fill=\"none\" stroke=\"#2563EB\" stroke-width=\"0.25\" stroke-linecap=\"round\" stroke-linejoin=\"round\">\n")
	for &it in vs.items {
		if it.kind != .Sheet { continue }
		corners := flat_item_world_corners_mm(vs, &it)
		cid := flat_item_computed_id(&it)
		fmt.sbprintf(
			&sb,
			"    <path data-kind=\"sheet\" data-id=\"%s\" d=\"M %.6f %.6f L %.6f %.6f L %.6f %.6f L %.6f %.6f Z\" />\n",
			cid,
			corners[0].x - sheet_box.min.x, corners[0].y - sheet_box.min.y,
			corners[1].x - sheet_box.min.x, corners[1].y - sheet_box.min.y,
			corners[2].x - sheet_box.min.x, corners[2].y - sheet_box.min.y,
			corners[3].x - sheet_box.min.x, corners[3].y - sheet_box.min.y,
		)
	}
	fmt.sbprint(&sb, "  </g>\n")

	// 2. Parts (Black cut contours)
	has_score := false
	has_engrave := false
	fmt.sbprint(&sb, "  <g id=\"parts\" fill=\"none\" stroke=\"#000000\" stroke-width=\"0.2\" stroke-linecap=\"round\" stroke-linejoin=\"round\">\n")
	for &it in vs.items {
		if it.kind != .Part || it.diff_kind == .Removed { continue }
		pos, rot := flat_item_world_pose(vs, &it)
		cid := flat_item_computed_id(&it)
		pname := flat_item_name(vs, &it)
		fmt.sbprintf(&sb, "    <g data-kind=\"part\" data-id=\"%s\" data-part=\"%s\">\n", cid, pname)
		slot := proj_pool_slot(pp, it.proj_id)
		if slot >= 0 {
			pb := pp.bboxes[slot]
			ls := int(pp.loop_start[slot])
			lc := int(pp.loop_count[slot])
			for li in 0 ..< lc {
				lp := pp.loops[ls + li]
				layer := Proj_Layer(lp.layer)
				if layer == .Score { has_score = true; continue }
				if layer == .Engrave { has_engrave = true; continue }
				if lp.seg_count == 0 { continue }
				fmt.sbprintf(&sb, "      <path data-loop=\"%s\" d=\"", lp.is_outer != 0 ? "outer" : "inner")
				append_pool_loop_svg_d(&sb, pp, lp, pos, rot, pb, sheet_box)
				fmt.sbprint(&sb, "\" />\n")
			}
		}
		fmt.sbprint(&sb, "    </g>\n")
	}
	fmt.sbprint(&sb, "  </g>\n")

	// 2b. Score detail (Green open/closed vector lines from surface bodies)
	if has_score {
		fmt.sbprint(&sb, "  <g id=\"score\" fill=\"none\" stroke=\"#16A34A\" stroke-width=\"0.2\" stroke-linecap=\"round\" stroke-linejoin=\"round\">\n")
		for &it in vs.items {
			if it.kind != .Part || it.diff_kind == .Removed { continue }
			slot := proj_pool_slot(pp, it.proj_id)
			if slot < 0 { continue }
			pos, rot := flat_item_world_pose(vs, &it)
			cid := flat_item_computed_id(&it)
			pb := pp.bboxes[slot]
			ls := int(pp.loop_start[slot])
			lc := int(pp.loop_count[slot])
			for li in 0 ..< lc {
				lp := pp.loops[ls + li]
				if Proj_Layer(lp.layer) != .Score || lp.seg_count == 0 { continue }
				fmt.sbprintf(&sb, "    <path data-kind=\"score\" data-id=\"%s\" d=\"", cid)
				append_pool_loop_svg_d(&sb, pp, lp, pos, rot, pb, sheet_box)
				fmt.sbprint(&sb, "\" />\n")
			}
		}
		fmt.sbprint(&sb, "  </g>\n")
	}

	// 2c. Engraving (Purple closed compound loops with evenodd island cutout support)
	if has_engrave {
		fmt.sbprint(&sb, "  <g id=\"engrave\" fill=\"#9333EA\" fill-opacity=\"0.35\" fill-rule=\"evenodd\" stroke=\"#9333EA\" stroke-width=\"0.15\" stroke-linecap=\"round\" stroke-linejoin=\"round\">\n")
		for &it in vs.items {
			if it.kind != .Part || it.diff_kind == .Removed { continue }
			slot := proj_pool_slot(pp, it.proj_id)
			if slot < 0 { continue }
			pos, rot := flat_item_world_pose(vs, &it)
			cid := flat_item_computed_id(&it)
			pb := pp.bboxes[slot]
			ls := int(pp.loop_start[slot])
			lc := int(pp.loop_count[slot])
			emitted_groups := make([dynamic]u32, 0, 8, context.temp_allocator)
			for li in 0 ..< lc {
				lp := pp.loops[ls + li]
				if Proj_Layer(lp.layer) != .Engrave || lp.seg_count == 0 { continue }
				seen_g := false
				for g in emitted_groups {
					if g == lp.group_id { seen_g = true; break }
				}
				if seen_g { continue }
				append(&emitted_groups, lp.group_id)
				fmt.sbprintf(&sb, "    <path data-kind=\"engrave\" data-id=\"%s\" d=\"", cid)
				for li2 in 0 ..< lc {
					lp2 := pp.loops[ls + li2]
					if Proj_Layer(lp2.layer) == .Engrave && lp2.group_id == lp.group_id && lp2.seg_count > 0 {
						append_pool_loop_svg_d(&sb, pp, lp2, pos, rot, pb, sheet_box)
					}
				}
				fmt.sbprint(&sb, "\" />\n")
			}
		}
		fmt.sbprint(&sb, "  </g>\n")
	}

	// 3. Labels (Red single-line open stroke paths — never closed with Z)
	fmt.sbprint(&sb, "  <g id=\"labels\" fill=\"none\" stroke=\"#DC2626\" stroke-width=\"0.2\" stroke-linecap=\"round\" stroke-linejoin=\"round\">\n")
	for &it in vs.items {
		if it.kind != .Label { continue }
		lp_proj := vector_space_get_label_proj(vs, &it)
		if lp_proj == nil { continue }
		pos, rot := flat_item_world_pose(vs, &it)
		cid := flat_item_computed_id(&it)
		fmt.sbprintf(&sb, "    <g data-kind=\"label\" data-id=\"%s\">\n", cid)
		for lp in lp_proj.loops {
			if len(lp.segments) == 0 { continue }
			fmt.sbprint(&sb, "      <path d=\"")
			started := false
			for seg in lp.segments {
				if seg.kind == .Line {
					p0 := map_svg(pos, rot, lp_proj.bbox, sheet_box, seg.p0)
					p1 := map_svg(pos, rot, lp_proj.bbox, sheet_box, seg.p1)
					if !started {
						fmt.sbprintf(&sb, "M %.6f %.6f ", p0.x, p0.y)
						started = true
					}
					fmt.sbprintf(&sb, "L %.6f %.6f ", p1.x, p1.y)
				}
			}
			fmt.sbprint(&sb, "\" />\n")
		}
		fmt.sbprint(&sb, "    </g>\n")
	}
	fmt.sbprint(&sb, "  </g>\n</svg>\n")
	return strings.to_string(sb), true
}

// Export all Vector Space Flat_Items into a single DXF R12 file with distinct layers & ACI colors
export_vector_space_dxf :: proc(vs: ^Vector_Space_State, allocator := context.temp_allocator) -> (dxf: string, ok: bool) {
	sheet_box, has := vector_space_bbox_mm(vs)
	if !has {
		return "", false
	}
	sb := strings.builder_make(allocator)
	fmt.sbprint(&sb,
		"0\nSECTION\n2\nHEADER\n" +
		"9\n$ACADVER\n1\nAC1009\n" +
		"9\n$INSUNITS\n70\n4\n" +
		"0\nENDSEC\n" +
		"0\nSECTION\n2\nENTITIES\n",
	)
	RAD_TO_DEG :: 180.0 / math.PI

	map_dxf :: proc(pos_mm: Vec2_f64, rot_deg: f64, pb, sheet_box: BBox2_f64, p: Vec2_f64) -> Vec2_f64 {
		q := flat_map_point_sheet_mm(pos_mm, rot_deg, pb, p)
		return Vec2_f64{q.x - sheet_box.min.x, sheet_box.max.y - q.y}
	}

	// 1. Sheets (Layer SHEET, ACI 5 = Blue)
	for &it in vs.items {
		if it.kind != .Sheet { continue }
		corners := flat_item_world_corners_mm(vs, &it)
		for k in 0 ..< 4 {
			c0 := corners[k]
			c1 := corners[(k + 1) % 4]
			p0 := Vec2_f64{c0.x - sheet_box.min.x, sheet_box.max.y - c0.y}
			p1 := Vec2_f64{c1.x - sheet_box.min.x, sheet_box.max.y - c1.y}
			fmt.sbprintf(&sb,
				"0\nLINE\n8\nSHEET\n62\n5\n10\n%.6f\n20\n%.6f\n30\n0.0\n11\n%.6f\n21\n%.6f\n31\n0.0\n",
				p0.x, p0.y, p1.x, p1.y,
			)
		}
	}

	// 2. Parts (Layers OUTER/INNER, ACI 7 = White/Black) & Labels (Layer LABEL, ACI 1 = Red)
	pp := &vs.proj_pool
	for &it in vs.items {
		if it.kind == .Sheet || it.kind == .Group || (it.kind == .Part && it.diff_kind == .Removed) {
			continue
		}
		pos, rot := flat_item_world_pose(vs, &it)
		theta := rot * (math.PI / 180.0)
		if it.kind == .Label {
			lp_proj := vector_space_get_label_proj(vs, &it)
			if lp_proj == nil { continue }
			for lp in lp_proj.loops {
				for seg in lp.segments {
					if seg.kind == .Line {
						p0 := map_dxf(pos, rot, lp_proj.bbox, sheet_box, seg.p0)
						p1 := map_dxf(pos, rot, lp_proj.bbox, sheet_box, seg.p1)
						fmt.sbprintf(&sb,
							"0\nLINE\n8\nLABEL\n62\n1\n10\n%.6f\n20\n%.6f\n30\n0.0\n11\n%.6f\n21\n%.6f\n31\n0.0\n",
							p0.x, p0.y, p1.x, p1.y,
						)
					}
				}
			}
			continue
		}
		slot := proj_pool_slot(pp, it.proj_id)
		if slot < 0 { continue }
		pb := pp.bboxes[slot]
		ls := int(pp.loop_start[slot])
		lc := int(pp.loop_count[slot])
		for li in 0 ..< lc {
			lp := pp.loops[ls + li]
			layer := "OUTER"
			aci := 7
			switch Proj_Layer(lp.layer) {
			case .Cut:
				layer = (lp.is_outer != 0) ? "OUTER" : "INNER"
				aci = 7
			case .Score:
				layer = "SCORE"
				aci = 3
			case .Engrave:
				layer = "ENGRAVE"
				aci = 6
			}
			ss := int(lp.seg_start)
			for si in 0 ..< int(lp.seg_count) {
				seg := pp.segs[ss + si]
				switch Proj_Seg_Kind(seg.kind) {
				case .Line:
					p0 := map_dxf(pos, rot, pb, sheet_box, seg.p0)
					p1 := map_dxf(pos, rot, pb, sheet_box, seg.p1)
					fmt.sbprintf(&sb,
						"0\nLINE\n8\n%s\n62\n%d\n10\n%.6f\n20\n%.6f\n30\n0.0\n11\n%.6f\n21\n%.6f\n31\n0.0\n",
						layer, aci, p0.x, p0.y, p1.x, p1.y,
					)
				case .Circle:
					c := map_dxf(pos, rot, pb, sheet_box, seg.center)
					fmt.sbprintf(&sb,
						"0\nCIRCLE\n8\n%s\n62\n%d\n10\n%.6f\n20\n%.6f\n30\n0.0\n40\n%.6f\n",
						layer, aci, c.x, c.y, seg.radius,
					)
				case .Arc:
					c := map_dxf(pos, rot, pb, sheet_box, seg.center)
					is_ccw := seg.is_ccw != 0
					a_start := (is_ccw ? seg.start_angle : seg.end_angle) - theta
					a_end := (is_ccw ? seg.end_angle : seg.start_angle) - theta
					fmt.sbprintf(&sb,
						"0\nARC\n8\n%s\n62\n%d\n10\n%.6f\n20\n%.6f\n30\n0.0\n40\n%.6f\n50\n%.6f\n51\n%.6f\n",
						layer, aci, c.x, c.y, seg.radius,
						normalize_angle_2pi(a_start) * RAD_TO_DEG, normalize_angle_2pi(a_end) * RAD_TO_DEG,
					)
				case .Polyline:
					fmt.sbprintf(&sb, "0\nPOLYLINE\n8\n%s\n62\n%d\n66\n1\n70\n0\n", layer, aci)
					ps := int(seg.pt_start)
					for pi in 0 ..< int(seg.pt_count) {
						pt := Vec2_f64{pp.pts_x[ps + pi], pp.pts_y[ps + pi]}
						mp := map_dxf(pos, rot, pb, sheet_box, pt)
						fmt.sbprintf(&sb, "0\nVERTEX\n8\n%s\n10\n%.6f\n20\n%.6f\n30\n0.0\n", layer, mp.x, mp.y)
					}
					fmt.sbprint(&sb, "0\nSEQEND\n")
				case .Cubic_Bezier:
					mp0 := map_dxf(pos, rot, pb, sheet_box, seg.p0)
					mc1 := map_dxf(pos, rot, pb, sheet_box, seg.c1)
					mc2 := map_dxf(pos, rot, pb, sheet_box, seg.c2)
					mp1 := map_dxf(pos, rot, pb, sheet_box, seg.p1)
					pts := make([dynamic]Vec2_f64, 0, 16, context.temp_allocator)
					append(&pts, mp0)
					cubic_bezier_flatten(mp0, mc1, mc2, mp1, NURBS_CHORD_TOL_MM, &pts)
					fmt.sbprintf(&sb, "0\nPOLYLINE\n8\n%s\n62\n%d\n66\n1\n70\n0\n", layer, aci)
					for mp in pts {
						fmt.sbprintf(&sb, "0\nVERTEX\n8\n%s\n10\n%.6f\n20\n%.6f\n30\n0.0\n", layer, mp.x, mp.y)
					}
					fmt.sbprint(&sb, "0\nSEQEND\n")
				}
			}
		}
	}
	fmt.sbprint(&sb, "0\nENDSEC\n0\nEOF\n")
	return strings.to_string(sb), true
}

// --- SoA + SIMD Versioning System ---

Version_Trigger :: enum u8 {
	Manual_Save       = 0,
	Pre_Fusion_Update = 1,
	Manual_Checkpoint = 2,
}

Version_Meta :: struct #align(8) {
	pan_mm:             Vec2_f64,
	camera:             Packed_Orbit_Camera,
	selected_face:      u32,
	next_item_id:       u32,
	next_part_group_id: u32,
	selected_item:      u32,
	last_file_str_id:   u32,
	zoom:               f32,
	diff_active:        u8,
	diff_mode:          u8,
	has_hidden:         u8,
	_pad:               u8,
	selected_bits:      [MAX_BODY_FLAGS / 8]u8,
	hidden_bits:        [MAX_BODY_FLAGS / 8]u8,
}
#assert(size_of(Version_Meta) % 8 == 0)

Version_Items_SoA :: struct {
	id:              [dynamic]u32,
	parent_id:       [dynamic]u32,
	proj_id:         [dynamic]u32,
	prev_proj_id:    [dynamic]u32,
	pending_proj_id: [dynamic]u32,
	token_str_id:    [dynamic]u32,
	name_str_id:     [dynamic]u32,
	source_body_id:  [dynamic]u32,
	source_face_id:  [dynamic]u32,
	source_comp_idx: [dynamic]u32,
	qty:             [dynamic]u32,
	part_group_id:   [dynamic]u32,
	sheet_rank:      [dynamic]u16,
	kind:            [dynamic]u8,
	flags:           [dynamic]u8,
	diff_kind:       [dynamic]u8,
	label_anchor:    [dynamic]u8,
	pos_x:           [dynamic]f64,
	pos_y:           [dynamic]f64,
	rot_deg:         [dynamic]f64,
	size_x:          [dynamic]f64,
	size_y:          [dynamic]f64,
	delta_w_mm:      [dynamic]f64,
	delta_h_mm:      [dynamic]f64,
	text_height_mm:  [dynamic]f64,
}

Version_Store :: struct {
	allocator:       mem.Allocator,
	next_version_id: u32,
	active_id:       u32,
	// Per-version metadata SoA
	ids:             [dynamic]u32,
	parent_ids:      [dynamic]u32,
	timestamps_unix: [dynamic]i64,
	triggers:        [dynamic]Version_Trigger,
	label_str_ids:   [dynamic]u32,
	content_hashes:  [dynamic]u64,
	curr_blob_ids:   [dynamic]u32,
	prev_blob_ids:   [dynamic]u32,
	metas:           [dynamic]Version_Meta,
	item_starts:     [dynamic]u32,
	item_counts:     [dynamic]u32,
	// Contiguous shared SoA item columns across all versions
	items:           Version_Items_SoA,
}

version_items_soa_init :: proc(it: ^Version_Items_SoA, allocator: mem.Allocator) {
	it^ = Version_Items_SoA{
		id              = make([dynamic]u32, 0, 32, allocator),
		parent_id       = make([dynamic]u32, 0, 32, allocator),
		proj_id         = make([dynamic]u32, 0, 32, allocator),
		prev_proj_id    = make([dynamic]u32, 0, 32, allocator),
		pending_proj_id = make([dynamic]u32, 0, 32, allocator),
		token_str_id    = make([dynamic]u32, 0, 32, allocator),
		name_str_id     = make([dynamic]u32, 0, 32, allocator),
		source_body_id  = make([dynamic]u32, 0, 32, allocator),
		source_face_id  = make([dynamic]u32, 0, 32, allocator),
		source_comp_idx = make([dynamic]u32, 0, 32, allocator),
		qty             = make([dynamic]u32, 0, 32, allocator),
		part_group_id   = make([dynamic]u32, 0, 32, allocator),
		sheet_rank      = make([dynamic]u16, 0, 32, allocator),
		kind            = make([dynamic]u8, 0, 32, allocator),
		flags           = make([dynamic]u8, 0, 32, allocator),
		diff_kind       = make([dynamic]u8, 0, 32, allocator),
		label_anchor    = make([dynamic]u8, 0, 32, allocator),
		pos_x           = make([dynamic]f64, 0, 32, allocator),
		pos_y           = make([dynamic]f64, 0, 32, allocator),
		rot_deg         = make([dynamic]f64, 0, 32, allocator),
		size_x          = make([dynamic]f64, 0, 32, allocator),
		size_y          = make([dynamic]f64, 0, 32, allocator),
		delta_w_mm      = make([dynamic]f64, 0, 32, allocator),
		delta_h_mm      = make([dynamic]f64, 0, 32, allocator),
		text_height_mm  = make([dynamic]f64, 0, 32, allocator),
	}
}

version_items_soa_destroy :: proc(it: ^Version_Items_SoA) {
	delete(it.id); delete(it.parent_id); delete(it.proj_id); delete(it.prev_proj_id)
	delete(it.pending_proj_id); delete(it.token_str_id); delete(it.name_str_id)
	delete(it.source_body_id); delete(it.source_face_id); delete(it.source_comp_idx)
	delete(it.qty); delete(it.part_group_id); delete(it.sheet_rank)
	delete(it.kind); delete(it.flags); delete(it.diff_kind); delete(it.label_anchor)
	delete(it.pos_x); delete(it.pos_y); delete(it.rot_deg)
	delete(it.size_x); delete(it.size_y); delete(it.delta_w_mm); delete(it.delta_h_mm); delete(it.text_height_mm)
	it^ = Version_Items_SoA{}
}

version_items_soa_clear :: proc(it: ^Version_Items_SoA) {
	clear(&it.id); clear(&it.parent_id); clear(&it.proj_id); clear(&it.prev_proj_id)
	clear(&it.pending_proj_id); clear(&it.token_str_id); clear(&it.name_str_id)
	clear(&it.source_body_id); clear(&it.source_face_id); clear(&it.source_comp_idx)
	clear(&it.qty); clear(&it.part_group_id); clear(&it.sheet_rank)
	clear(&it.kind); clear(&it.flags); clear(&it.diff_kind); clear(&it.label_anchor)
	clear(&it.pos_x); clear(&it.pos_y); clear(&it.rot_deg)
	clear(&it.size_x); clear(&it.size_y); clear(&it.delta_w_mm); clear(&it.delta_h_mm); clear(&it.text_height_mm)
}

soa_clone_dyn :: proc(dst, src: ^[dynamic]$T) {
	if len(src^) > 0 {
		resize(dst, len(src^))
		copy(dst^[:], src^[:])
	}
}

soa_erase_range :: proc(arr: ^[dynamic]$T, start, count: int) {
	if count <= 0 || start < 0 || start + count > len(arr^) { return }
	tail := len(arr^) - (start + count)
	if tail > 0 {
		mem.copy(&arr^[start], &arr^[start + count], tail * size_of(T))
	}
	resize(arr, len(arr^) - count)
}

version_store_init :: proc(vstore: ^Version_Store, allocator := context.allocator) {
	vstore^ = Version_Store{
		allocator       = allocator,
		ids             = make([dynamic]u32, 0, 16, allocator),
		parent_ids      = make([dynamic]u32, 0, 16, allocator),
		timestamps_unix = make([dynamic]i64, 0, 16, allocator),
		triggers        = make([dynamic]Version_Trigger, 0, 16, allocator),
		label_str_ids   = make([dynamic]u32, 0, 16, allocator),
		content_hashes  = make([dynamic]u64, 0, 16, allocator),
		curr_blob_ids   = make([dynamic]u32, 0, 16, allocator),
		prev_blob_ids   = make([dynamic]u32, 0, 16, allocator),
		metas           = make([dynamic]Version_Meta, 0, 16, allocator),
		item_starts     = make([dynamic]u32, 0, 16, allocator),
		item_counts     = make([dynamic]u32, 0, 16, allocator),
	}
	version_items_soa_init(&vstore.items, allocator)
}

version_store_destroy :: proc(vstore: ^Version_Store) {
	delete(vstore.ids)
	delete(vstore.parent_ids)
	delete(vstore.timestamps_unix)
	delete(vstore.triggers)
	delete(vstore.label_str_ids)
	delete(vstore.content_hashes)
	delete(vstore.curr_blob_ids)
	delete(vstore.prev_blob_ids)
	delete(vstore.metas)
	delete(vstore.item_starts)
	delete(vstore.item_counts)
	version_items_soa_destroy(&vstore.items)
	vstore^ = Version_Store{}
}

version_store_clear :: proc(vstore: ^Version_Store) {
	vstore.next_version_id = 0
	vstore.active_id = 0
	clear(&vstore.ids)
	clear(&vstore.parent_ids)
	clear(&vstore.timestamps_unix)
	clear(&vstore.triggers)
	clear(&vstore.label_str_ids)
	clear(&vstore.content_hashes)
	clear(&vstore.curr_blob_ids)
	clear(&vstore.prev_blob_ids)
	clear(&vstore.metas)
	clear(&vstore.item_starts)
	clear(&vstore.item_counts)
	version_items_soa_clear(&vstore.items)
}

version_store_clone :: proc(src: ^Version_Store, allocator := context.allocator) -> Version_Store {
	dst: Version_Store
	version_store_init(&dst, allocator)
	dst.next_version_id = src.next_version_id
	dst.active_id = src.active_id
	soa_clone_dyn(&dst.ids, &src.ids)
	soa_clone_dyn(&dst.parent_ids, &src.parent_ids)
	soa_clone_dyn(&dst.timestamps_unix, &src.timestamps_unix)
	soa_clone_dyn(&dst.triggers, &src.triggers)
	soa_clone_dyn(&dst.label_str_ids, &src.label_str_ids)
	soa_clone_dyn(&dst.content_hashes, &src.content_hashes)
	soa_clone_dyn(&dst.curr_blob_ids, &src.curr_blob_ids)
	soa_clone_dyn(&dst.prev_blob_ids, &src.prev_blob_ids)
	soa_clone_dyn(&dst.metas, &src.metas)
	soa_clone_dyn(&dst.item_starts, &src.item_starts)
	soa_clone_dyn(&dst.item_counts, &src.item_counts)

	soa_clone_dyn(&dst.items.id, &src.items.id)
	soa_clone_dyn(&dst.items.parent_id, &src.items.parent_id)
	soa_clone_dyn(&dst.items.proj_id, &src.items.proj_id)
	soa_clone_dyn(&dst.items.prev_proj_id, &src.items.prev_proj_id)
	soa_clone_dyn(&dst.items.pending_proj_id, &src.items.pending_proj_id)
	soa_clone_dyn(&dst.items.token_str_id, &src.items.token_str_id)
	soa_clone_dyn(&dst.items.name_str_id, &src.items.name_str_id)
	soa_clone_dyn(&dst.items.source_body_id, &src.items.source_body_id)
	soa_clone_dyn(&dst.items.source_face_id, &src.items.source_face_id)
	soa_clone_dyn(&dst.items.source_comp_idx, &src.items.source_comp_idx)
	soa_clone_dyn(&dst.items.qty, &src.items.qty)
	soa_clone_dyn(&dst.items.part_group_id, &src.items.part_group_id)
	soa_clone_dyn(&dst.items.sheet_rank, &src.items.sheet_rank)
	soa_clone_dyn(&dst.items.kind, &src.items.kind)
	soa_clone_dyn(&dst.items.flags, &src.items.flags)
	soa_clone_dyn(&dst.items.diff_kind, &src.items.diff_kind)
	soa_clone_dyn(&dst.items.label_anchor, &src.items.label_anchor)
	soa_clone_dyn(&dst.items.pos_x, &src.items.pos_x)
	soa_clone_dyn(&dst.items.pos_y, &src.items.pos_y)
	soa_clone_dyn(&dst.items.rot_deg, &src.items.rot_deg)
	soa_clone_dyn(&dst.items.size_x, &src.items.size_x)
	soa_clone_dyn(&dst.items.size_y, &src.items.size_y)
	soa_clone_dyn(&dst.items.delta_w_mm, &src.items.delta_w_mm)
	soa_clone_dyn(&dst.items.delta_h_mm, &src.items.delta_h_mm)
	soa_clone_dyn(&dst.items.text_height_mm, &src.items.text_height_mm)
	return dst
}

version_store_find :: proc(vstore: ^Version_Store, version_id: u32) -> int {
	if vstore == nil || version_id == 0 {
		return -1
	}
	return simd_find_u32(vstore.ids[:], version_id)
}

version_store_append :: proc(
	vstore: ^Version_Store,
	vs: ^Vector_Space_State,
	meta: Version_Meta,
	curr_blob_id: u32,
	prev_blob_id: u32,
	trigger: Version_Trigger,
	label: string,
	timestamp_unix: i64,
) -> u32 {
	vstore.next_version_id += 1
	new_id := vstore.next_version_id
	label_id := str_pool_intern(&vs.str_pool, label)
	start := u32(len(vstore.items.id))
	count := u32(len(vs.items))

	m_copy := meta
	h := hash_bytes_simd((^[size_of(Version_Meta)]u8)(&m_copy)[:])
	pair := [2]u32{curr_blob_id, prev_blob_id}
	h = hash_bytes_simd((^[8]u8)(&pair)[:], h)

	for it in vs.items {
		p := pack_flat_item(it)
		h = hash_bytes_simd((^[size_of(Packed_Flat_Item)]u8)(&p)[:], h)
		append(&vstore.items.id, p.id)
		append(&vstore.items.parent_id, p.parent_id)
		append(&vstore.items.proj_id, p.proj_id)
		append(&vstore.items.prev_proj_id, p.prev_proj_id)
		append(&vstore.items.pending_proj_id, p.pending_proj_id)
		append(&vstore.items.token_str_id, p.token_str_id)
		append(&vstore.items.name_str_id, p.name_str_id)
		append(&vstore.items.source_body_id, p.source_body_id)
		append(&vstore.items.source_face_id, p.source_face_id)
		append(&vstore.items.source_comp_idx, p.source_comp_idx)
		append(&vstore.items.qty, p.qty)
		append(&vstore.items.part_group_id, p.part_group_id)
		append(&vstore.items.sheet_rank, p.sheet_rank)
		append(&vstore.items.kind, p.kind)
		append(&vstore.items.flags, p.flags)
		append(&vstore.items.diff_kind, p.diff_kind)
		append(&vstore.items.label_anchor, p.label_anchor)
		append(&vstore.items.pos_x, p.pos_mm.x)
		append(&vstore.items.pos_y, p.pos_mm.y)
		append(&vstore.items.rot_deg, p.rot_deg)
		append(&vstore.items.size_x, p.size_mm.x)
		append(&vstore.items.size_y, p.size_mm.y)
		append(&vstore.items.delta_w_mm, p.delta_w_mm)
		append(&vstore.items.delta_h_mm, p.delta_h_mm)
		append(&vstore.items.text_height_mm, p.text_height_mm)
	}

	append(&vstore.ids, new_id)
	append(&vstore.parent_ids, vstore.active_id)
	append(&vstore.timestamps_unix, timestamp_unix)
	append(&vstore.triggers, trigger)
	append(&vstore.label_str_ids, label_id)
	append(&vstore.content_hashes, h)
	append(&vstore.curr_blob_ids, curr_blob_id)
	append(&vstore.prev_blob_ids, prev_blob_id)
	append(&vstore.metas, meta)
	append(&vstore.item_starts, start)
	append(&vstore.item_counts, count)
	vstore.active_id = new_id
	return new_id
}

version_store_extract_items :: proc(vstore: ^Version_Store, slot: int, out_items: ^[dynamic]Flat_Item) {
	clear(out_items)
	if slot < 0 || slot >= len(vstore.ids) {
		return
	}
	start := int(vstore.item_starts[slot])
	count := int(vstore.item_counts[slot])
	if start < 0 || count < 0 || start + count > len(vstore.items.id) {
		return
	}
	reserve(out_items, count)
	it_soa := &vstore.items
	for idx in start ..< start + count {
		p := Packed_Flat_Item{
			pos_mm          = {it_soa.pos_x[idx], it_soa.pos_y[idx]},
			rot_deg         = it_soa.rot_deg[idx],
			size_mm         = {it_soa.size_x[idx], it_soa.size_y[idx]},
			delta_w_mm      = it_soa.delta_w_mm[idx],
			delta_h_mm      = it_soa.delta_h_mm[idx],
			text_height_mm  = it_soa.text_height_mm[idx],
			id              = it_soa.id[idx],
			parent_id       = it_soa.parent_id[idx],
			proj_id         = it_soa.proj_id[idx],
			prev_proj_id    = it_soa.prev_proj_id[idx],
			pending_proj_id = it_soa.pending_proj_id[idx],
			token_str_id    = it_soa.token_str_id[idx],
			name_str_id     = it_soa.name_str_id[idx],
			source_body_id  = it_soa.source_body_id[idx],
			source_face_id  = it_soa.source_face_id[idx],
			source_comp_idx = it_soa.source_comp_idx[idx],
			qty             = it_soa.qty[idx],
			part_group_id   = it_soa.part_group_id[idx],
			sheet_rank      = it_soa.sheet_rank[idx],
			kind            = it_soa.kind[idx],
			flags           = it_soa.flags[idx],
			diff_kind       = it_soa.diff_kind[idx],
			label_anchor    = it_soa.label_anchor[idx],
		}
		append(out_items, unpack_flat_item(p))
	}
}

version_store_delete :: proc(vstore: ^Version_Store, version_id: u32) -> bool {
	slot := version_store_find(vstore, version_id)
	if slot < 0 {
		return false
	}
	start := int(vstore.item_starts[slot])
	count := int(vstore.item_counts[slot])

	soa_erase_range(&vstore.items.id, start, count)
	soa_erase_range(&vstore.items.parent_id, start, count)
	soa_erase_range(&vstore.items.proj_id, start, count)
	soa_erase_range(&vstore.items.prev_proj_id, start, count)
	soa_erase_range(&vstore.items.pending_proj_id, start, count)
	soa_erase_range(&vstore.items.token_str_id, start, count)
	soa_erase_range(&vstore.items.name_str_id, start, count)
	soa_erase_range(&vstore.items.source_body_id, start, count)
	soa_erase_range(&vstore.items.source_face_id, start, count)
	soa_erase_range(&vstore.items.source_comp_idx, start, count)
	soa_erase_range(&vstore.items.qty, start, count)
	soa_erase_range(&vstore.items.part_group_id, start, count)
	soa_erase_range(&vstore.items.sheet_rank, start, count)
	soa_erase_range(&vstore.items.kind, start, count)
	soa_erase_range(&vstore.items.flags, start, count)
	soa_erase_range(&vstore.items.diff_kind, start, count)
	soa_erase_range(&vstore.items.label_anchor, start, count)
	soa_erase_range(&vstore.items.pos_x, start, count)
	soa_erase_range(&vstore.items.pos_y, start, count)
	soa_erase_range(&vstore.items.rot_deg, start, count)
	soa_erase_range(&vstore.items.size_x, start, count)
	soa_erase_range(&vstore.items.size_y, start, count)
	soa_erase_range(&vstore.items.delta_w_mm, start, count)
	soa_erase_range(&vstore.items.delta_h_mm, start, count)
	soa_erase_range(&vstore.items.text_height_mm, start, count)

	ordered_remove(&vstore.ids, slot)
	ordered_remove(&vstore.parent_ids, slot)
	ordered_remove(&vstore.timestamps_unix, slot)
	ordered_remove(&vstore.triggers, slot)
	ordered_remove(&vstore.label_str_ids, slot)
	ordered_remove(&vstore.content_hashes, slot)
	ordered_remove(&vstore.curr_blob_ids, slot)
	ordered_remove(&vstore.prev_blob_ids, slot)
	ordered_remove(&vstore.metas, slot)
	ordered_remove(&vstore.item_starts, slot)
	ordered_remove(&vstore.item_counts, slot)

	for i in slot ..< len(vstore.item_starts) {
		vstore.item_starts[i] -= u32(count)
	}
	if vstore.active_id == version_id {
		vstore.active_id = (len(vstore.ids) > 0) ? vstore.ids[len(vstore.ids) - 1] : 0
	}
	return true
}

version_store_mark_proj_refs :: proc(vstore: ^Version_Store, id_to_slot: []i32, marks: []u8) {
	if vstore == nil || len(marks) == 0 {
		return
	}
	simd_mark_u32_refs(vstore.items.proj_id[:], id_to_slot, marks)
	simd_mark_u32_refs(vstore.items.prev_proj_id[:], id_to_slot, marks)
	simd_mark_u32_refs(vstore.items.pending_proj_id[:], id_to_slot, marks)
}

version_store_uses_blob :: proc(vstore: ^Version_Store, blob_id: u32) -> bool {
	if vstore == nil || blob_id == 0 {
		return false
	}
	return simd_find_u32(vstore.curr_blob_ids[:], blob_id) >= 0 || simd_find_u32(vstore.prev_blob_ids[:], blob_id) >= 0
}

// --- Binary Scene Snapshot (Legacy PLYS v1..v3) & Project Container (PLYP v1 + v2 Bulk SoA) ---

PLYS_MAGIC      :: u32(0x53594C50) // "PLYS"
PLYS_VERSION    :: u32(3)
PLYP_MAGIC      :: u32(0x50594C50) // "PLYP"
PLYP_VERSION_V1 :: u32(1)
PLYP_VERSION    :: u32(2)

PLYP_FLAG_HAS_CURR_BRP0 :: u32(1 << 0)
PLYP_FLAG_HAS_PREV_BRP0 :: u32(1 << 1)

PLYP_Header :: struct #align(8) {
	magic:          u32,
	version:        u32,
	flags:          u32,
	_pad0:          u32,
	scene_size:     u64,
	curr_brp0_size: u64,
	prev_brp0_size: u64,
	curr_label_len: u32,
	prev_label_len: u32,
}
#assert(size_of(PLYP_Header) == 48)

PLYP2_Header :: struct #align(8) {
	magic:              u32,
	version:            u32,
	flags:              u32,
	active_version_id:  u32,
	curr_blob_id:       u32,
	prev_blob_id:       u32,
	blob_count:         u32,
	version_count:      u32,
	string_pool_offset: u64,
	string_pool_size:   u64,
	proj_pool_offset:   u64,
	proj_pool_size:     u64,
	scene_offset:       u64,
	scene_size:         u64,
	versions_offset:    u64,
	versions_size:      u64,
	blobs_offset:       u64,
	blobs_size:         u64,
}
#assert(size_of(PLYP2_Header) == 112)

PLYP2_String_Pool_Hdr :: struct #align(8) {
	str_count: u32,
	bytes_len: u32,
}
#assert(size_of(PLYP2_String_Pool_Hdr) == 8)

PLYP2_Proj_Pool_Hdr :: struct #align(8) {
	next_id:    u32,
	proj_count: u32,
	loop_count: u32,
	seg_count:  u32,
	pt_count:   u32,
	_pad:       u32,
}
#assert(size_of(PLYP2_Proj_Pool_Hdr) == 24)

PLYP2_Scene_Hdr :: struct #align(8) {
	meta:       Version_Meta,
	item_count: u32,
	_pad:       u32,
}
#assert(size_of(PLYP2_Scene_Hdr) % 8 == 0)

PLYP2_Versions_Hdr :: struct #align(8) {
	next_version_id: u32,
	active_id:       u32,
	version_count:   u32,
	total_items:     u32,
}
#assert(size_of(PLYP2_Versions_Hdr) == 16)

PLYP2_Blob_Desc :: struct #align(8) {
	id:           u32,
	label_len:    u32,
	hash:         u64,
	label_offset: u64, // relative to blobs_offset
	data_offset:  u64, // relative to blobs_offset
	data_size:    u64,
}
#assert(size_of(PLYP2_Blob_Desc) == 40)

PLYP2_Blob_Input :: struct {
	id:    u32,
	hash:  u64,
	label: string,
	bytes: []u8,
}

PLYP2_Parsed_Blob :: struct {
	id:    u32,
	hash:  u64,
	label: string,
	bytes: []u8,
}

Scene_Meta :: struct {
	selected_face:  u32,
	selected_parts: [MAX_BODY_FLAGS]bool,
	hidden_parts:   [MAX_BODY_FLAGS]bool,
	has_hidden:     bool,
	camera:         Packed_Orbit_Camera,
	diff_active:    bool,
	diff_mode:      Diff_Mode,
	last_file_path: string,
}

PLYP_Project_Data :: struct {
	scene_bytes: []u8,
	has_curr:    bool,
	curr_label:  string,
	curr_brp0:   []u8,
	has_prev:    bool,
	prev_label:  string,
	prev_brp0:   []u8,
}

Bin_Writer :: struct {
	buf: [dynamic]u8,
}

bin_write_bytes :: proc(w: ^Bin_Writer, src: rawptr, n: int) {
	if n <= 0 { return }
	old_len := len(w.buf)
	resize(&w.buf, old_len + n)
	mem.copy(&w.buf[old_len], src, n)
}

bin_write_val :: proc(w: ^Bin_Writer, v: $T) {
	val := v
	bin_write_bytes(w, &val, size_of(T))
}

bin_write_string :: proc(w: ^Bin_Writer, s: string) {
	n := u32(len(s))
	bin_write_val(w, n)
	if n > 0 {
		bin_write_bytes(w, raw_data(s), int(n))
	}
}

Bin_Reader :: struct {
	data: []u8,
	pos:  int,
}

bin_read_bytes :: proc(r: ^Bin_Reader, dst: rawptr, n: int) -> bool {
	if n < 0 || r.pos < 0 || r.pos > len(r.data) || n > len(r.data) - r.pos {
		return false
	}
	if n > 0 {
		mem.copy(dst, &r.data[r.pos], n)
		r.pos += n
	}
	return true
}

bin_read_val :: proc(r: ^Bin_Reader, $T: typeid) -> (v: T, ok: bool) {
	if !bin_read_bytes(r, &v, size_of(T)) {
		return {}, false
	}
	return v, true
}

bin_read_align8 :: proc(r: ^Bin_Reader) {
	r.pos = align_up_int(r.pos, 8)
}

bin_read_dyn_slice :: proc(r: ^Bin_Reader, dst: ^[dynamic]$T, count: int) -> bool {
	if count < 0 { return false }
	byte_len := count * size_of(T)
	if r.pos < 0 || r.pos > len(r.data) || byte_len > len(r.data) - r.pos {
		return false
	}
	resize(dst, count)
	if byte_len > 0 {
		mem.copy(raw_data(dst^), &r.data[r.pos], byte_len)
		r.pos += byte_len
	}
	bin_read_align8(r)
	return true
}

bin_read_string :: proc(r: ^Bin_Reader, allocator: mem.Allocator, max_len: u32 = 4 * 1024 * 1024) -> (s: string, ok: bool) {
	n, ok_n := bin_read_val(r, u32)
	if !ok_n || n > max_len || r.pos < 0 || r.pos > len(r.data) || int(n) > len(r.data) - r.pos {
		return "", false
	}
	if n == 0 {
		return "", true
	}
	buf, aerr := make([]u8, int(n), allocator)
	if aerr != .None {
		return "", false
	}
	if !bin_read_bytes(r, raw_data(buf), int(n)) {
		delete(buf, allocator)
		return "", false
	}
	return string(buf), true
}

proj_face_write :: proc(w: ^Bin_Writer, p: Proj_Face_2D) {
	bin_write_val(w, p.face_id)
	bin_write_val(w, p.basis)
	bin_write_val(w, p.bbox)
	bin_write_val(w, u32(len(p.loops)))
	for lp in p.loops {
		bin_write_val(w, u8(lp.is_outer ? 1 : 0))
		bin_write_val(w, u8(lp.is_open ? 1 : 0))
		bin_write_val(w, u8(lp.layer))
		bin_write_val(w, lp.group_id)
		bin_write_val(w, u32(len(lp.segments)))
		for seg in lp.segments {
			bin_write_val(w, u8(seg.kind))
			bin_write_val(w, seg.p0)
			bin_write_val(w, seg.p1)
			bin_write_val(w, seg.c1)
			bin_write_val(w, seg.c2)
			bin_write_val(w, seg.center)
			bin_write_val(w, seg.radius)
			bin_write_val(w, seg.start_angle)
			bin_write_val(w, seg.end_angle)
			bin_write_val(w, u8(seg.is_ccw ? 1 : 0))
			pt_count := u32(len(seg.points))
			bin_write_val(w, pt_count)
			if pt_count > 0 {
				bin_write_bytes(w, raw_data(seg.points), int(pt_count) * size_of(Vec2_f64))
			}
		}
	}
}

proj_face_read :: proc(r: ^Bin_Reader, allocator: mem.Allocator) -> (p: Proj_Face_2D, ok: bool) {
	face_id, ok_fid := bin_read_val(r, u32)
	basis, ok_bas := bin_read_val(r, Planar_Basis)
	bbox, ok_bb := bin_read_val(r, BBox2_f64)
	loop_count, ok_lc := bin_read_val(r, u32)
	if !ok_fid || !ok_bas || !ok_bb || !ok_lc || loop_count > 65536 {
		return {}, false
	}

	p.face_id = face_id
	p.basis = basis
	p.bbox = bbox
	p.loops = make([dynamic]Proj_Loop, 0, int(loop_count), allocator)

	for _ in 0 ..< loop_count {
		is_outer_u8, ok1 := bin_read_val(r, u8)
		is_open_u8, ok2 := bin_read_val(r, u8)
		layer_u8, ok3 := bin_read_val(r, u8)
		group_id, ok4 := bin_read_val(r, u32)
		seg_count, ok5 := bin_read_val(r, u32)
		if !ok1 || !ok2 || !ok3 || !ok4 || !ok5 || layer_u8 > u8(Proj_Layer.Score) || seg_count > 262144 {
			proj_face_destroy(&p, allocator)
			return {}, false
		}
		lp := Proj_Loop{
			is_outer = is_outer_u8 != 0,
			is_open  = is_open_u8 != 0,
			layer    = Proj_Layer(layer_u8),
			group_id = group_id,
			segments = make([dynamic]Proj_Segment, 0, int(seg_count), allocator),
		}
		for _ in 0 ..< seg_count {
			kind_u8, okk := bin_read_val(r, u8)
			p0, okp0 := bin_read_val(r, Vec2_f64)
			p1, okp1 := bin_read_val(r, Vec2_f64)
			c1, okc1 := bin_read_val(r, Vec2_f64)
			c2, okc2 := bin_read_val(r, Vec2_f64)
			center, okce := bin_read_val(r, Vec2_f64)
			radius, okrad := bin_read_val(r, f64)
			sa, oksa := bin_read_val(r, f64)
			ea, okea := bin_read_val(r, f64)
			ccw_u8, okccw := bin_read_val(r, u8)
			pt_count, okpc := bin_read_val(r, u32)
			if !okk || !okp0 || !okp1 || !okc1 || !okc2 || !okce || !okrad || !oksa || !okea || !okccw || !okpc ||
			   kind_u8 > u8(Proj_Seg_Kind.Cubic_Bezier) || pt_count > 262144 {
				delete(lp.segments)
				proj_face_destroy(&p, allocator)
				return {}, false
			}
			pts: []Vec2_f64 = nil
			if pt_count > 0 {
				byte_len := int(pt_count) * size_of(Vec2_f64)
				if r.pos < 0 || r.pos > len(r.data) || byte_len > len(r.data) - r.pos {
					delete(lp.segments)
					proj_face_destroy(&p, allocator)
					return {}, false
				}
				pts_buf, aerr := make([]Vec2_f64, int(pt_count), allocator)
				if aerr != .None {
					delete(lp.segments)
					proj_face_destroy(&p, allocator)
					return {}, false
				}
				if !bin_read_bytes(r, raw_data(pts_buf), byte_len) {
					delete(pts_buf, allocator)
					delete(lp.segments)
					proj_face_destroy(&p, allocator)
					return {}, false
				}
				pts = pts_buf
			}
			append(&lp.segments, Proj_Segment{
				kind        = Proj_Seg_Kind(kind_u8),
				p0          = p0,
				p1          = p1,
				c1          = c1,
				c2          = c2,
				center      = center,
				radius      = radius,
				start_angle = sa,
				end_angle   = ea,
				is_ccw      = ccw_u8 != 0,
				points      = pts,
			})
		}
		append(&p.loops, lp)
	}
	return p, true
}

// Legacy PLYS v1..v3 deserializer (auto-interns projections & strings into vs pools for PLYP v1 backwards compatibility)
scene_deserialize_v1_v3 :: proc(
	data: []u8,
	vs: ^Vector_Space_State,
	meta_out: ^Scene_Meta,
	str_allocator := context.temp_allocator,
) -> bool {
	r := Bin_Reader{data = data}
	magic, ok_m := bin_read_val(&r, u32)
	version, ok_v := bin_read_val(&r, u32)
	if !ok_m || !ok_v || magic != PLYS_MAGIC || (version != 1 && version != 2 && version != PLYS_VERSION) {
		return false
	}

	meta: Scene_Meta
	ok_sf: bool
	meta.selected_face, ok_sf = bin_read_val(&r, u32)
	sel_bits: [MAX_BODY_FLAGS / 8]u8
	ok_sb := bin_read_bytes(&r, &sel_bits[0], len(sel_bits))
	ok_cam: bool
	meta.camera, ok_cam = bin_read_val(&r, Packed_Orbit_Camera)
	diff_active_u8, ok_da := bin_read_val(&r, u8)
	diff_mode_u8, ok_dm := bin_read_val(&r, u8)
	ok_dvm := true
	if version >= 2 {
		_, ok_dvm = bin_read_val(&r, u8) // legacy design_view_mode slot
	}
	hidden_bits: [MAX_BODY_FLAGS / 8]u8
	ok_hb := true
	if version >= 3 {
		ok_hb = bin_read_bytes(&r, &hidden_bits[0], len(hidden_bits))
		meta.has_hidden = ok_hb
	}
	last_file, ok_lf := bin_read_string(&r, str_allocator, 4096)
	if !ok_sf || !ok_sb || !ok_cam || !ok_da || !ok_dm || !ok_dvm || !ok_hb || !ok_lf ||
	   diff_mode_u8 > u8(max(Diff_Mode)) {
		return false
	}
	for i in 0 ..< MAX_BODY_FLAGS {
		meta.selected_parts[i] = (sel_bits[i >> 3] & (u8(1) << u8(i & 7))) != 0
		if version >= 3 {
			meta.hidden_parts[i] = (hidden_bits[i >> 3] & (u8(1) << u8(i & 7))) != 0
		}
	}
	meta.diff_active = diff_active_u8 != 0
	meta.diff_mode = Diff_Mode(diff_mode_u8)
	meta.last_file_path = last_file

	next_item_id, ok1 := bin_read_val(&r, u32)
	next_part_group_id, ok2 := bin_read_val(&r, u32)
	selected_item, ok3 := bin_read_val(&r, u32)
	pan_mm, ok4 := bin_read_val(&r, Vec2_f64)
	zoom, ok5 := bin_read_val(&r, f32)
	item_count, ok6 := bin_read_val(&r, u32)
	if !ok1 || !ok2 || !ok3 || !ok4 || !ok5 || !ok6 || item_count > 65536 {
		return false
	}

	new_items := make([dynamic]Flat_Item, 0, int(item_count), vs.allocator)
	for _ in 0 ..< item_count {
		id, o_id := bin_read_val(&r, u32)
		parent_id, o_pid := bin_read_val(&r, u32)
		kind_u8, o_k := bin_read_val(&r, u8)
		sel_u8, o_sel := bin_read_val(&r, u8)
		pos_mm, o_pos := bin_read_val(&r, Vec2_f64)
		rot_deg, o_rot := bin_read_val(&r, f64)
		size_mm, o_sz := bin_read_val(&r, Vec2_f64)
		sheet_rank, o_sr := bin_read_val(&r, u16)
		body_id, o_bid := bin_read_val(&r, u32)
		face_id, o_fid := bin_read_val(&r, u32)
		comp_idx, o_cid := bin_read_val(&r, u32)
		qty, o_qty := bin_read_val(&r, u32)
		flip_u8, o_fl := bin_read_val(&r, u8)
		pg_id, o_pg := bin_read_val(&r, u32)
		if !o_id || !o_pid || !o_k || !o_sel || !o_pos || !o_rot || !o_sz || !o_sr ||
		   !o_bid || !o_fid || !o_cid || !o_qty || !o_fl || !o_pg || kind_u8 > u8(Flat_Item_Kind.Group) {
			delete(new_items)
			return false
		}

		comp_tok, o_tok := bin_read_string(&r, context.temp_allocator)
		part_name, o_pn := bin_read_string(&r, context.temp_allocator)
		dk_u8, o_dk := bin_read_val(&r, u8)
		stale_u8, o_st := bin_read_val(&r, u8)
		dw, o_dw := bin_read_val(&r, f64)
		dh, o_dh := bin_read_val(&r, f64)
		la_u8, o_la := bin_read_val(&r, u8)
		th, o_th := bin_read_val(&r, f64)
		glen, o_gl := bin_read_val(&r, u8)
		if !o_tok || !o_pn || !o_dk || !o_st || !o_dw || !o_dh || !o_la || !o_th || !o_gl ||
		   dk_u8 > u8(Diff_Kind.Moved) || la_u8 > u8(Label_Anchor.Bottom_Right) || int(glen) > 64 {
			delete(new_items)
			return false
		}

		gtext: [64]u8
		if glen > 0 && !bin_read_bytes(&r, &gtext[0], int(glen)) {
			delete(new_items)
			return false
		}
		gh, o_gh := bin_read_val(&r, f64)
		if !o_gh {
			delete(new_items)
			return false
		}

		proj, o_proj := proj_face_read(&r, context.temp_allocator)
		has_prev_u8, o_hp := bin_read_val(&r, u8)
		if !o_proj || !o_hp {
			delete(new_items)
			return false
		}
		prev_proj: Proj_Face_2D
		if has_prev_u8 != 0 {
			o_pp: bool
			prev_proj, o_pp = proj_face_read(&r, context.temp_allocator)
			if !o_pp {
				delete(new_items)
				return false
			}
		}

		detached_u8: u8 = 0
		has_pend_u8: u8 = 0
		pending_proj: Proj_Face_2D
		if version >= 2 {
			o_det, o_hp2: bool
			detached_u8, o_det = bin_read_val(&r, u8)
			has_pend_u8, o_hp2 = bin_read_val(&r, u8)
			if !o_det || !o_hp2 {
				delete(new_items)
				return false
			}
			if has_pend_u8 != 0 {
				o_pproj: bool
				pending_proj, o_pproj = proj_face_read(&r, context.temp_allocator)
				if !o_pproj {
					delete(new_items)
					return false
				}
			}
		}

		kind := Flat_Item_Kind(kind_u8)
		proj_id := PROJ_ID_NONE
		prev_id := PROJ_ID_NONE
		pend_id := PROJ_ID_NONE
		if kind == .Part {
			proj_id = proj_pool_intern(&vs.proj_pool, proj)
			if has_prev_u8 != 0 { prev_id = proj_pool_intern(&vs.proj_pool, prev_proj) }
			if has_pend_u8 != 0 { pend_id = proj_pool_intern(&vs.proj_pool, pending_proj) }
		}
		tok_id := str_pool_intern(&vs.str_pool, comp_tok)
		name_id := str_pool_intern(&vs.str_pool, part_name)

		append(&new_items, Flat_Item{
			id              = id,
			parent_id       = parent_id,
			kind            = kind,
			selected        = sel_u8 != 0,
			pos_mm          = pos_mm,
			rot_deg         = rot_deg,
			size_mm         = size_mm,
			sheet_rank      = sheet_rank,
			source_body_id  = body_id,
			source_face_id  = face_id,
			source_comp_idx = comp_idx,
			qty             = qty,
			flipped_side    = flip_u8 != 0,
			part_group_id   = pg_id,
			token_str_id    = tok_id,
			name_str_id     = name_id,
			proj_id         = proj_id,
			prev_proj_id    = prev_id,
			pending_proj_id = pend_id,
			diff_kind       = Diff_Kind(dk_u8),
			stale           = stale_u8 != 0,
			delta_w_mm      = dw,
			delta_h_mm      = dh,
			label_anchor    = Label_Anchor(la_u8),
			text_height_mm  = th,
			geom_text       = gtext,
			geom_text_len   = glen,
			geom_height_mm  = gh,
			detached        = detached_u8 != 0,
			arrival_t       = 1.0,
		})
	}

	delete(vs.items)
	vs.items = new_items
	vs.next_item_id = next_item_id
	vs.next_part_group_id = next_part_group_id
	vs.selected_item = selected_item
	vs.hovered_item = FLAT_ITEM_NONE
	vs.pan_mm = pan_mm
	vs.zoom = zoom
	vector_space_recompute_ids(vs)

	if meta_out != nil {
		meta_out^ = meta
	}
	return true
}

plyp_parse_project_v1 :: proc(raw: []u8) -> (out: PLYP_Project_Data, ok: bool) {
	if len(raw) < size_of(PLYP_Header) {
		return {}, false
	}
	hdr: PLYP_Header
	mem.copy(&hdr, raw_data(raw), size_of(PLYP_Header))
	if hdr.magic != PLYP_MAGIC || hdr.version != PLYP_VERSION_V1 {
		return {}, false
	}
	if hdr.curr_label_len > 4096 || hdr.prev_label_len > 4096 {
		return {}, false
	}

	pos := u64(size_of(PLYP_Header))
	rem := u64(len(raw)) - pos
	need := hdr.scene_size + u64(hdr.curr_label_len) + hdr.curr_brp0_size + u64(hdr.prev_label_len) + hdr.prev_brp0_size
	if need > rem || hdr.scene_size < 8 {
		return {}, false
	}

	out.scene_bytes = raw[pos : pos + hdr.scene_size]
	pos += hdr.scene_size

	if (hdr.flags & PLYP_FLAG_HAS_CURR_BRP0) != 0 {
		if hdr.curr_brp0_size == 0 { return {}, false }
		out.has_curr = true
		if hdr.curr_label_len > 0 {
			out.curr_label = string(raw[pos : pos + u64(hdr.curr_label_len)])
			pos += u64(hdr.curr_label_len)
		}
		out.curr_brp0 = raw[pos : pos + hdr.curr_brp0_size]
		pos += hdr.curr_brp0_size
	}
	if (hdr.flags & PLYP_FLAG_HAS_PREV_BRP0) != 0 {
		if hdr.prev_brp0_size == 0 { return {}, false }
		out.has_prev = true
		if hdr.prev_label_len > 0 {
			out.prev_label = string(raw[pos : pos + u64(hdr.prev_label_len)])
			pos += u64(hdr.prev_label_len)
		}
		out.prev_brp0 = raw[pos : pos + hdr.prev_brp0_size]
		pos += hdr.prev_brp0_size
	}
	return out, true
}

// --- PLYP v2 Bulk SoA Project Serialization (SPMD Multi-Core) & Parsing ---

PLYP2_Serialize_Input :: struct {
	str_pool:     ^String_Pool,
	proj_pool:    ^Proj_Pool,
	versions:     ^Version_Store,
	meta:         Version_Meta,
	items:        []Packed_Flat_Item,
	curr_blob_id: u32,
	prev_blob_id: u32,
	blobs:        []PLYP2_Blob_Input,
}

PLYP2_Copy_Task :: struct {
	dst_offset: int,
	src:        rawptr,
	size:       int,
}

PLYP2_SPMD_Job :: struct {
	input:     ^PLYP2_Serialize_Input,
	out_alloc: mem.Allocator,
	out_buf:   []u8,
	tasks_ptr: uintptr,
	task_cnt:  int,
	buf_ptr:   uintptr,
}

plyp2_plan_slice :: proc(tasks: ^[dynamic]PLYP2_Copy_Task, cursor: ^int, s: []$T) {
	if len(s) == 0 { return }
	byte_len := len(s) * size_of(T)
	append(tasks, PLYP2_Copy_Task{
		dst_offset = cursor^,
		src        = raw_data(s),
		size       = byte_len,
	})
	cursor^ = align_up_int(cursor^ + byte_len, 8)
}

plyp2_build_copy_plan :: proc(
	inp: ^PLYP2_Serialize_Input,
	allocator := context.temp_allocator,
) -> (
	hdr: PLYP2_Header,
	total_bytes: int,
	tasks: []PLYP2_Copy_Task,
) {
	task_list := make([dynamic]PLYP2_Copy_Task, 0, 128, allocator)
	cursor := align_up_int(size_of(PLYP2_Header), 8)

	// 1. String_Pool section
	sp := inp.str_pool
	sp_off := cursor
	sp_hdr := new(PLYP2_String_Pool_Hdr, allocator)
	sp_hdr^ = PLYP2_String_Pool_Hdr{
		str_count = u32(len(sp.hashes)),
		bytes_len = u32(len(sp.bytes)),
	}
	append(&task_list, PLYP2_Copy_Task{dst_offset = cursor, src = sp_hdr, size = size_of(PLYP2_String_Pool_Hdr)})
	cursor += align_up_int(size_of(PLYP2_String_Pool_Hdr), 8)
	plyp2_plan_slice(&task_list, &cursor, sp.hashes[:])
	plyp2_plan_slice(&task_list, &cursor, sp.offsets[:])
	plyp2_plan_slice(&task_list, &cursor, sp.lengths[:])
	plyp2_plan_slice(&task_list, &cursor, sp.bytes[:])
	sp_size := cursor - sp_off

	// 2. Proj_Pool section (unique component projections serialized once)
	pp := inp.proj_pool
	pp_off := cursor
	pp_hdr := new(PLYP2_Proj_Pool_Hdr, allocator)
	pp_hdr^ = PLYP2_Proj_Pool_Hdr{
		next_id    = pp.next_id,
		proj_count = u32(len(pp.ids)),
		loop_count = u32(len(pp.loops)),
		seg_count  = u32(len(pp.segs)),
		pt_count   = u32(len(pp.pts_x)),
	}
	append(&task_list, PLYP2_Copy_Task{dst_offset = cursor, src = pp_hdr, size = size_of(PLYP2_Proj_Pool_Hdr)})
	cursor += align_up_int(size_of(PLYP2_Proj_Pool_Hdr), 8)
	plyp2_plan_slice(&task_list, &cursor, pp.ids[:])
	plyp2_plan_slice(&task_list, &cursor, pp.hashes[:])
	plyp2_plan_slice(&task_list, &cursor, pp.face_ids[:])
	plyp2_plan_slice(&task_list, &cursor, pp.bases[:])
	plyp2_plan_slice(&task_list, &cursor, pp.bboxes[:])
	plyp2_plan_slice(&task_list, &cursor, pp.loop_start[:])
	plyp2_plan_slice(&task_list, &cursor, pp.loop_count[:])
	plyp2_plan_slice(&task_list, &cursor, pp.loops[:])
	plyp2_plan_slice(&task_list, &cursor, pp.segs[:])
	plyp2_plan_slice(&task_list, &cursor, pp.pts_x[:])
	plyp2_plan_slice(&task_list, &cursor, pp.pts_y[:])
	pp_size := cursor - pp_off

	// 3. Current Scene (PLYS v4 POD Flat_Items)
	sc_off := cursor
	sc_hdr := new(PLYP2_Scene_Hdr, allocator)
	sc_hdr^ = PLYP2_Scene_Hdr{
		meta       = inp.meta,
		item_count = u32(len(inp.items)),
	}
	append(&task_list, PLYP2_Copy_Task{dst_offset = cursor, src = sc_hdr, size = size_of(PLYP2_Scene_Hdr)})
	cursor += align_up_int(size_of(PLYP2_Scene_Hdr), 8)
	plyp2_plan_slice(&task_list, &cursor, inp.items)
	sc_size := cursor - sc_off

	// 4. Version_Store SoA section
	vs := inp.versions
	ver_off := cursor
	ver_hdr := new(PLYP2_Versions_Hdr, allocator)
	ver_hdr^ = PLYP2_Versions_Hdr{
		next_version_id = vs.next_version_id,
		active_id       = vs.active_id,
		version_count   = u32(len(vs.ids)),
		total_items     = u32(len(vs.items.id)),
	}
	append(&task_list, PLYP2_Copy_Task{dst_offset = cursor, src = ver_hdr, size = size_of(PLYP2_Versions_Hdr)})
	cursor += align_up_int(size_of(PLYP2_Versions_Hdr), 8)
	plyp2_plan_slice(&task_list, &cursor, vs.ids[:])
	plyp2_plan_slice(&task_list, &cursor, vs.parent_ids[:])
	plyp2_plan_slice(&task_list, &cursor, vs.timestamps_unix[:])
	plyp2_plan_slice(&task_list, &cursor, vs.triggers[:])
	plyp2_plan_slice(&task_list, &cursor, vs.label_str_ids[:])
	plyp2_plan_slice(&task_list, &cursor, vs.content_hashes[:])
	plyp2_plan_slice(&task_list, &cursor, vs.curr_blob_ids[:])
	plyp2_plan_slice(&task_list, &cursor, vs.prev_blob_ids[:])
	plyp2_plan_slice(&task_list, &cursor, vs.metas[:])
	plyp2_plan_slice(&task_list, &cursor, vs.item_starts[:])
	plyp2_plan_slice(&task_list, &cursor, vs.item_counts[:])

	plyp2_plan_slice(&task_list, &cursor, vs.items.id[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.parent_id[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.proj_id[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.prev_proj_id[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.pending_proj_id[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.token_str_id[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.name_str_id[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.source_body_id[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.source_face_id[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.source_comp_idx[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.qty[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.part_group_id[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.sheet_rank[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.kind[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.flags[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.diff_kind[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.label_anchor[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.pos_x[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.pos_y[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.rot_deg[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.size_x[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.size_y[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.delta_w_mm[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.delta_h_mm[:])
	plyp2_plan_slice(&task_list, &cursor, vs.items.text_height_mm[:])
	ver_size := cursor - ver_off

	// 5. Deduplicated B-Rep Blobs section (chunked for parallel multi-core memcpy)
	blobs_off := cursor
	n_blobs := len(inp.blobs)
	descs: []PLYP2_Blob_Desc
	if n_blobs > 0 {
		descs = make([]PLYP2_Blob_Desc, n_blobs, allocator)
		desc_bytes := n_blobs * size_of(PLYP2_Blob_Desc)
		append(&task_list, PLYP2_Copy_Task{dst_offset = cursor, src = raw_data(descs), size = desc_bytes})
		cursor += align_up_int(desc_bytes, 8)

		CHUNK_BYTES :: 256 * 1024
		for b, bi in inp.blobs {
			lbl_rel := u64(cursor - blobs_off)
			if len(b.label) > 0 {
				append(&task_list, PLYP2_Copy_Task{dst_offset = cursor, src = raw_data(b.label), size = len(b.label)})
				cursor = align_up_int(cursor + len(b.label), 8)
			}
			dat_rel := u64(cursor - blobs_off)
			if len(b.bytes) > 0 {
				off := 0
				for off < len(b.bytes) {
					sz := min(CHUNK_BYTES, len(b.bytes) - off)
					append(&task_list, PLYP2_Copy_Task{
						dst_offset = cursor + off,
						src        = &b.bytes[off],
						size       = sz,
					})
					off += sz
				}
				cursor = align_up_int(cursor + len(b.bytes), 8)
			}
			descs[bi] = PLYP2_Blob_Desc{
				id           = b.id,
				label_len    = u32(len(b.label)),
				hash         = b.hash,
				label_offset = lbl_rel,
				data_offset  = dat_rel,
				data_size    = u64(len(b.bytes)),
			}
		}
	}
	blobs_size := cursor - blobs_off

	flags := u32(0)
	if inp.curr_blob_id != 0 { flags |= PLYP_FLAG_HAS_CURR_BRP0 }
	if inp.prev_blob_id != 0 { flags |= PLYP_FLAG_HAS_PREV_BRP0 }

	hdr = PLYP2_Header{
		magic              = PLYP_MAGIC,
		version            = PLYP_VERSION,
		flags              = flags,
		active_version_id  = vs.active_id,
		curr_blob_id       = inp.curr_blob_id,
		prev_blob_id       = inp.prev_blob_id,
		blob_count         = u32(n_blobs),
		version_count      = u32(len(vs.ids)),
		string_pool_offset = u64(sp_off),
		string_pool_size   = u64(sp_size),
		proj_pool_offset   = u64(pp_off),
		proj_pool_size     = u64(pp_size),
		scene_offset       = u64(sc_off),
		scene_size         = u64(sc_size),
		versions_offset    = u64(ver_off),
		versions_size      = u64(ver_size),
		blobs_offset       = u64(blobs_off),
		blobs_size         = u64(blobs_size),
	}
	return hdr, cursor, task_list[:]
}

plyp2_serialize_spmd_proc :: proc(user_data: rawptr) {
	job := cast(^PLYP2_SPMD_Job)user_data
	if lane_idx() == 0 {
		hdr, total_bytes, tasks := plyp2_build_copy_plan(job.input, context.temp_allocator)
		buf := make([]u8, total_bytes, job.out_alloc)
		mem.copy(raw_data(buf), &hdr, size_of(PLYP2_Header))
		job.out_buf = buf
		job.buf_ptr = uintptr(raw_data(buf))
		job.tasks_ptr = uintptr(raw_data(tasks))
		job.task_cnt = len(tasks)
	}
	lane_sync()
	if job.task_cnt > 0 && job.buf_ptr != 0 && job.tasks_ptr != 0 {
		out := ([^]u8)(job.buf_ptr)
		tasks := ([^]PLYP2_Copy_Task)(job.tasks_ptr)[:job.task_cnt]
		s, e := lane_range(job.task_cnt)
		for ti in s ..< e {
			t := tasks[ti]
			if t.size > 0 && t.src != nil {
				mem.copy(&out[t.dst_offset], t.src, t.size)
			}
		}
	}
	lane_sync()
}

plyp2_serialize_inline :: proc(inp: ^PLYP2_Serialize_Input, allocator := context.allocator) -> []u8 {
	job := PLYP2_SPMD_Job{
		input     = inp,
		out_alloc = allocator,
	}
	lane_run_inline(plyp2_serialize_spmd_proc, &job)
	return job.out_buf
}

PLYP_Unpack_Result :: struct {
	is_v1:           bool,
	meta:            Version_Meta,
	legacy_last_dir: string,
	curr_blob_id:    u32,
	prev_blob_id:    u32,
	blobs:           [dynamic]PLYP2_Parsed_Blob,
}

plyp_parse_and_unpack :: proc(
	raw: []u8,
	vs: ^Vector_Space_State,
	vstore: ^Version_Store,
	allocator := context.allocator,
) -> (res: PLYP_Unpack_Result, ok: bool) {
	if len(raw) < 8 {
		return {}, false
	}
	magic := (cast(^u32)raw_data(raw))^
	ver := (cast(^u32)(&raw[4]))^
	if magic != PLYP_MAGIC {
		return {}, false
	}

	res.blobs = make([dynamic]PLYP2_Parsed_Blob, 0, 4, allocator)

	if ver == PLYP_VERSION_V1 {
		v1, ok1 := plyp_parse_project_v1(raw)
		if !ok1 {
			delete(res.blobs)
			return {}, false
		}
		res.is_v1 = true
		legacy_meta: Scene_Meta
		if !scene_deserialize_v1_v3(v1.scene_bytes, vs, &legacy_meta, context.temp_allocator) {
			delete(res.blobs)
			return {}, false
		}
		res.meta = Version_Meta{
			pan_mm             = vs.pan_mm,
			camera             = legacy_meta.camera,
			selected_face      = legacy_meta.selected_face,
			next_item_id       = vs.next_item_id,
			next_part_group_id = vs.next_part_group_id,
			selected_item      = vs.selected_item,
			last_file_str_id   = str_pool_intern(&vs.str_pool, legacy_meta.last_file_path),
			zoom               = vs.zoom,
			diff_active        = legacy_meta.diff_active ? 1 : 0,
			diff_mode          = u8(legacy_meta.diff_mode),
			has_hidden         = legacy_meta.has_hidden ? 1 : 0,
		}
		for i in 0 ..< MAX_BODY_FLAGS {
			if legacy_meta.selected_parts[i] { res.meta.selected_bits[i >> 3] |= u8(1) << u8(i & 7) }
			if legacy_meta.hidden_parts[i] { res.meta.hidden_bits[i >> 3] |= u8(1) << u8(i & 7) }
		}
		next_bid: u32 = 0
		if v1.has_curr {
			next_bid += 1
			res.curr_blob_id = next_bid
			append(&res.blobs, PLYP2_Parsed_Blob{
				id    = next_bid,
				hash  = hash_bytes_simd(v1.curr_brp0),
				label = v1.curr_label,
				bytes = v1.curr_brp0,
			})
		}
		if v1.has_prev {
			next_bid += 1
			res.prev_blob_id = next_bid
			append(&res.blobs, PLYP2_Parsed_Blob{
				id    = next_bid,
				hash  = hash_bytes_simd(v1.prev_brp0),
				label = v1.prev_label,
				bytes = v1.prev_brp0,
			})
		}
		version_store_clear(vstore)
		return res, true
	}

	if ver != PLYP_VERSION || len(raw) < size_of(PLYP2_Header) {
		delete(res.blobs)
		return {}, false
	}

	hdr: PLYP2_Header
	mem.copy(&hdr, raw_data(raw), size_of(PLYP2_Header))
	check_range :: proc(total: int, off, sz: u64) -> bool {
		return off <= u64(total) && sz <= u64(total) - off
	}
	if !check_range(len(raw), hdr.string_pool_offset, hdr.string_pool_size) ||
	   !check_range(len(raw), hdr.proj_pool_offset, hdr.proj_pool_size) ||
	   !check_range(len(raw), hdr.scene_offset, hdr.scene_size) ||
	   !check_range(len(raw), hdr.versions_offset, hdr.versions_size) ||
	   !check_range(len(raw), hdr.blobs_offset, hdr.blobs_size) {
		delete(res.blobs)
		return {}, false
	}

	// 1. String_Pool
	{
		sr := Bin_Reader{data = raw[hdr.string_pool_offset : hdr.string_pool_offset + hdr.string_pool_size]}
		shdr, ok_sh := bin_read_val(&sr, PLYP2_String_Pool_Hdr)
		if !ok_sh || shdr.str_count > 1_000_000 || shdr.bytes_len > 64 * 1024 * 1024 {
			delete(res.blobs)
			return {}, false
		}
		bin_read_align8(&sr)
		str_pool_clear(&vs.str_pool)
		if !bin_read_dyn_slice(&sr, &vs.str_pool.hashes, int(shdr.str_count)) ||
		   !bin_read_dyn_slice(&sr, &vs.str_pool.offsets, int(shdr.str_count)) ||
		   !bin_read_dyn_slice(&sr, &vs.str_pool.lengths, int(shdr.str_count)) ||
		   !bin_read_dyn_slice(&sr, &vs.str_pool.bytes, int(shdr.bytes_len)) {
			delete(res.blobs)
			return {}, false
		}
	}

	// 2. Proj_Pool
	{
		pr := Bin_Reader{data = raw[hdr.proj_pool_offset : hdr.proj_pool_offset + hdr.proj_pool_size]}
		phdr, ok_ph := bin_read_val(&pr, PLYP2_Proj_Pool_Hdr)
		if !ok_ph || phdr.proj_count > 1_000_000 || phdr.loop_count > 4_000_000 || phdr.seg_count > 16_000_000 || phdr.pt_count > 32_000_000 {
			delete(res.blobs)
			return {}, false
		}
		bin_read_align8(&pr)
		proj_pool_clear(&vs.proj_pool)
		vs.proj_pool.next_id = phdr.next_id
		pc := int(phdr.proj_count)
		lc := int(phdr.loop_count)
		sc := int(phdr.seg_count)
		ptc := int(phdr.pt_count)
		if !bin_read_dyn_slice(&pr, &vs.proj_pool.ids, pc) ||
		   !bin_read_dyn_slice(&pr, &vs.proj_pool.hashes, pc) ||
		   !bin_read_dyn_slice(&pr, &vs.proj_pool.face_ids, pc) ||
		   !bin_read_dyn_slice(&pr, &vs.proj_pool.bases, pc) ||
		   !bin_read_dyn_slice(&pr, &vs.proj_pool.bboxes, pc) ||
		   !bin_read_dyn_slice(&pr, &vs.proj_pool.loop_start, pc) ||
		   !bin_read_dyn_slice(&pr, &vs.proj_pool.loop_count, pc) ||
		   !bin_read_dyn_slice(&pr, &vs.proj_pool.loops, lc) ||
		   !bin_read_dyn_slice(&pr, &vs.proj_pool.segs, sc) ||
		   !bin_read_dyn_slice(&pr, &vs.proj_pool.pts_x, ptc) ||
		   !bin_read_dyn_slice(&pr, &vs.proj_pool.pts_y, ptc) {
			delete(res.blobs)
			return {}, false
		}
		proj_pool_rebuild_id_map(&vs.proj_pool)
	}

	// 3. Current Scene
	{
		scr := Bin_Reader{data = raw[hdr.scene_offset : hdr.scene_offset + hdr.scene_size]}
		shdr, ok_sc := bin_read_val(&scr, PLYP2_Scene_Hdr)
		if !ok_sc || shdr.item_count > 262144 || int(shdr.meta.diff_mode) > int(max(Diff_Mode)) {
			delete(res.blobs)
			return {}, false
		}
		bin_read_align8(&scr)
		packed := make([dynamic]Packed_Flat_Item, 0, int(shdr.item_count), context.temp_allocator)
		if !bin_read_dyn_slice(&scr, &packed, int(shdr.item_count)) {
			delete(res.blobs)
			return {}, false
		}
		clear(&vs.items)
		reserve(&vs.items, len(packed))
		for p in packed {
			if p.kind > u8(Flat_Item_Kind.Group) || p.diff_kind > u8(Diff_Kind.Moved) || p.label_anchor > u8(Label_Anchor.Bottom_Right) {
				delete(res.blobs)
				return {}, false
			}
			append(&vs.items, unpack_flat_item(p))
		}
		vs.next_item_id = shdr.meta.next_item_id
		vs.next_part_group_id = shdr.meta.next_part_group_id
		vs.selected_item = shdr.meta.selected_item
		vs.hovered_item = FLAT_ITEM_NONE
		vs.pan_mm = shdr.meta.pan_mm
		vs.zoom = shdr.meta.zoom
		res.meta = shdr.meta
	}

	// 4. Version_Store
	{
		vr := Bin_Reader{data = raw[hdr.versions_offset : hdr.versions_offset + hdr.versions_size]}
		vhdr, ok_vh := bin_read_val(&vr, PLYP2_Versions_Hdr)
		if !ok_vh || vhdr.version_count > 65536 || vhdr.total_items > 4_000_000 {
			delete(res.blobs)
			return {}, false
		}
		bin_read_align8(&vr)
		version_store_clear(vstore)
		vstore.next_version_id = vhdr.next_version_id
		vstore.active_id = vhdr.active_id
		vc := int(vhdr.version_count)
		tc := int(vhdr.total_items)
		if !bin_read_dyn_slice(&vr, &vstore.ids, vc) ||
		   !bin_read_dyn_slice(&vr, &vstore.parent_ids, vc) ||
		   !bin_read_dyn_slice(&vr, &vstore.timestamps_unix, vc) ||
		   !bin_read_dyn_slice(&vr, &vstore.triggers, vc) ||
		   !bin_read_dyn_slice(&vr, &vstore.label_str_ids, vc) ||
		   !bin_read_dyn_slice(&vr, &vstore.content_hashes, vc) ||
		   !bin_read_dyn_slice(&vr, &vstore.curr_blob_ids, vc) ||
		   !bin_read_dyn_slice(&vr, &vstore.prev_blob_ids, vc) ||
		   !bin_read_dyn_slice(&vr, &vstore.metas, vc) ||
		   !bin_read_dyn_slice(&vr, &vstore.item_starts, vc) ||
		   !bin_read_dyn_slice(&vr, &vstore.item_counts, vc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.id, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.parent_id, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.proj_id, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.prev_proj_id, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.pending_proj_id, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.token_str_id, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.name_str_id, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.source_body_id, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.source_face_id, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.source_comp_idx, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.qty, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.part_group_id, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.sheet_rank, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.kind, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.flags, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.diff_kind, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.label_anchor, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.pos_x, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.pos_y, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.rot_deg, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.size_x, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.size_y, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.delta_w_mm, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.delta_h_mm, tc) ||
		   !bin_read_dyn_slice(&vr, &vstore.items.text_height_mm, tc) {
			delete(res.blobs)
			return {}, false
		}
	}

	// 5. B-Rep Blobs (zero-copy slice descriptors into raw)
	if hdr.blob_count > 0 {
		if hdr.blob_count > 4096 {
			delete(res.blobs)
			return {}, false
		}
		bsec := raw[hdr.blobs_offset : hdr.blobs_offset + hdr.blobs_size]
		desc_bytes := int(hdr.blob_count) * size_of(PLYP2_Blob_Desc)
		if len(bsec) < desc_bytes {
			delete(res.blobs)
			return {}, false
		}
		descs := make([]PLYP2_Blob_Desc, int(hdr.blob_count), context.temp_allocator)
		mem.copy(raw_data(descs), raw_data(bsec), desc_bytes)
		for d in descs {
			if d.label_len > 4096 ||
			   d.label_offset > u64(len(bsec)) || u64(d.label_len) > u64(len(bsec)) - d.label_offset ||
			   d.data_offset > u64(len(bsec)) || d.data_size > u64(len(bsec)) - d.data_offset {
				delete(res.blobs)
				return {}, false
			}
			lbl := (d.label_len > 0) ? string(bsec[d.label_offset : d.label_offset + u64(d.label_len)]) : ""
			dat := (d.data_size > 0) ? bsec[d.data_offset : d.data_offset + d.data_size] : nil
			append(&res.blobs, PLYP2_Parsed_Blob{
				id    = d.id,
				hash  = d.hash,
				label = lbl,
				bytes = dat,
			})
		}
	}

	res.curr_blob_id = hdr.curr_blob_id
	res.prev_blob_id = hdr.prev_blob_id
	vector_space_recompute_ids(vs)
	return res, true
}

