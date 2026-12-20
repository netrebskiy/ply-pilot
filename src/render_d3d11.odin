package main

import "core:c"
import "core:math"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sys/windows"
import d3d11 "vendor:directx/d3d11"
import dxgi "vendor:directx/dxgi"
import stbi "vendor:stb/image"

BODY_FLAG_SELECTED    :: u32(1 << 0)
BODY_FLAG_HOVERED     :: u32(1 << 1)
BODY_FLAG_SENT        :: u32(1 << 2)
BODY_FLAG_DIFF_ADDED  :: u32(1 << 3)
BODY_FLAG_DIFF_MOD    :: u32(1 << 4)
BODY_FLAG_DIFF_REM    :: u32(1 << 5)
BODY_FLAG_DIFF_MUTED  :: u32(1 << 6)
BODY_FLAG_HIDDEN      :: u32(1 << 7)
BODY_FLAG_DIFF_ACTIVE :: u32(1 << 8)
BODY_FLAG_WARN        :: u32(1 << 9)

VEC2D_MAX_VERTS :: 524288
MSAA_SAMPLE_COUNT :: u32(4)

Scene_Globals_CB :: struct #align(16) {
	view_proj:        Mat4,
	eye_pos:          Vec3,
	selected_face:    u32,
	light_dir:        Vec3,
	hovered_face:     u32,
	ghost_pass:       u32,
	score_link_count: u32,
	illustration:     u32,
	_pad1:            u32,
}

Score_Part_GPU :: struct #align(16) {
	origin_flags:      [4]f32,
	u_tol:             [4]f32,
	v_width:           [4]f32,
	n_straight:        [4]f32,
	bend_start_dev:    [4]f32,
	bend_across_ang:   [4]f32,
	bend_along_flange: [4]f32,
	bend_radial_rad:   [4]f32,
	grid_min:          [2]f32,
	grid_inv_cell:     [2]f32,
	grid_dims:         [2]u32,
	grid_offset:       u32,
	fill_start:        u32,
	fill_count:        u32,
	_pad:              [3]u32,
	fill_box:          [4]f32,
}

Score_Body_Link_GPU :: struct #align(16) {
	row0:      [4]f32,
	row1:      [4]f32,
	row2:      [4]f32,
	part_idx:  u32,
	next_link: u32,
	has_xform: u32,
	_pad:      u32,
}

Score_Curve_GPU :: struct #align(16) {
	ab:     [4]f32,
	uv:     [4]f32,
	bbox:   [4]f32,
	kind:   u32,
	color:  u32,
	radius: f32,
	extra:  u32,
}

Score_GPU_Data :: struct {
	generation: u64,
	parts:      []Score_Part_GPU,
	links:      []Score_Body_Link_GPU,
	curves:     []Score_Curve_GPU,
	grid_cells: [][2]u32,
	grid_ids:   []u32,
}

#assert(size_of(Score_Part_GPU) == 192)
#assert(size_of(Score_Body_Link_GPU) == 64)
#assert(size_of(Score_Curve_GPU) == 64)

UI_Globals_CB :: struct #align(16) {
	viewport_size: Vec2,
	pan:           Vec2,
	pivot, delta:  Vec2,
	rotation, spacing: Vec2,
	hover:         u32,
	zoom_delta:    f32,
	dim_artwork:   [2]u32,
	stroke_start, stroke_count: u32,
	_pad1:         [2]u32,
	projected_clip: Rect,
}

SSAO_Globals_CB :: struct #align(16) {
	vp_rect:     [4]f32,
	z_near:      f32,
	z_far:       f32,
	mm_per_px:   f32,
	ao_strength: f32,
}

Outline_Globals_CB :: struct #align(16) {
	vp_rect:       [4]f32,
	outline_color: [4]f32,
}

Vector_2D_Vertex :: struct {
	pos:       [2]f32,
	color:     u32,
	dash_dist: f32,
	dash_mode: u32,
}

Vector_Run :: struct {
	first, count, instance, copies: u32,
}

Vector_Instance :: struct {
	pose: [4]f32,
	flags, id: u32,
}

VECTOR_BATCH_VERTS :: 64
Vector_Block :: struct {
	instance: Vector_Instance,
	first, count: u32,
}
#assert(size_of(Vector_Block) == 32)
#assert(size_of(Vector_2D_Vertex) == 20)

Vector_2D_Draw_List :: struct {
	constants: UI_Globals_CB,
	retained, reuse, culled: bool,
	base_count, base_runs: int,
	instance_flags, hover_id: u32,
	pattern_active: bool,
	uses: []u32,
	meshes: map[[6]u32][2]u32,
	ghost_meshes: [][2]u32,
	instances: [dynamic]Vector_Instance,
	runs: [dynamic]Vector_Run,
	raw_start: int,
	verts: []Vector_2D_Vertex,
	storage: ^[dynamic]Vector_2D_Vertex,
	count: int,
}

#assert(size_of(Scene_Globals_CB) == 112)
#assert(size_of(UI_Globals_CB) == 96)
#assert(offset_of(UI_Globals_CB, projected_clip) == 80)
#assert(size_of(SSAO_Globals_CB) == 32)
#assert(size_of(Outline_Globals_CB) == 32)
#assert(size_of(Vector_2D_Vertex) == 20)

K3_CURVE_STEPS :: u32(48)

K3_Curve_GPU :: struct #align(16) {
	ab:         [4]f32, // (a.x, a.y, b.x, b.y) mm relative to base_mm
	uv:         [4]f32, // Arc/Circle: (cx, cy, sweep_rad, 0); Cubic: (u.x, u.y, v.x, v.y)
	anchor_pad: [2]f32, // Fill: (anchor.x, anchor.y) mm; Stroke: (half_width_px, 0)
	color:      u32,    // RGBA8
	kind_flags: u32,    // bits 0..1: kind, bit 2: in_transform, bit 3: selected, bits 8..11: edit nodes
}

K3_Globals_CB :: struct #align(16) {
	viewport_size:  [2]f32,
	screen_origin:  [2]f32,
	clip_rect:      [4]f32,
	cover_rect:     [4]f32,
	fill_color:     [4]f32,
	preview_delta:  [2]f32,
	preview_pivot:  [2]f32,
	preview_rot_cs: [2]f32,
	preview_scale:  [2]f32,
	zoom:           f32,
	dim_alpha:      f32,
	step_count:     u32,
	preview_mode:   u32,
	first_curve:    u32,
	_pad:           [3]u32,
}

#assert(size_of(K3_Curve_GPU) == 48)
#assert(size_of(K3_Globals_CB) == 128)

K3_Fill_Batch :: struct {
	line_first, line_count:   u32,
	curve_first, curve_count: u32,
	mask_idx:                 i32, // -1 if unmasked; >= 0 index in fill_batches
	color:                    u32,
	cover_rect:               Rect,
}

K3_Stroke_Key :: struct {
	revision:      u64,
	curves_ptr:    rawptr,
	curve_count:   int,
	tool:          Draw_Tool,
	mode:          int,
	tx_active:     bool,
	tx_mode:       Vec_Transform_Mode,
	edit_tx:       bool,
	selected_item: u32,
	sel_color:     u32,
}

K3_Frame_List :: struct {
	allocator:          mem.Allocator,
	// Per-frame fill stream (Part fills + free & masked Engrave fills)
	fill_curves:        [dynamic]K3_Curve_GPU,
	fill_batches:       [dynamic]K3_Fill_Batch,
	fill_base_mm:       Vec2_f64,
	fill_screen_origin: [2]f32,
	edit_tint_color:    u32,

	// Retained GPU stroke stream (zero re-upload on pan/zoom/GPU preview/edit drag)
	stroke_key:       K3_Stroke_Key,
	stroke_valid:     bool,
	stroke_lines:     [dynamic]K3_Curve_GPU,
	stroke_curves:    [dynamic]K3_Curve_GPU,
	stroke_base_mm:   Vec2_f64,
	stroke_gen:       u64,
	edit_node_curves: [dynamic]int, // K curves with active edit nodes (for O(K) node marker/ghost overlay)
	edit_cpu_curves:  [dynamic]int, // K curves needing CPU fallback (e.g. partial Arc/Circle node drag)

	// Per-frame uniforms & cache hash
	cb:               K3_Globals_CB,
	active:           bool,
	has_strokes:      bool,
	frame_hash:       u64,
}

k3_frame_destroy :: proc(k3: ^K3_Frame_List) {
	delete(k3.fill_curves)
	delete(k3.fill_batches)
	delete(k3.stroke_lines)
	delete(k3.stroke_curves)
	delete(k3.edit_node_curves)
	delete(k3.edit_cpu_curves)
	k3^ = {}
}

k3_frame_begin :: proc(k3: ^K3_Frame_List, allocator: mem.Allocator) {
	if k3.allocator.procedure == nil {
		k3.allocator = allocator
		k3.fill_curves = make([dynamic]K3_Curve_GPU, 0, 0, allocator)
		k3.fill_batches = make([dynamic]K3_Fill_Batch, 0, 0, allocator)
		k3.stroke_lines = make([dynamic]K3_Curve_GPU, 0, 0, allocator)
		k3.stroke_curves = make([dynamic]K3_Curve_GPU, 0, 0, allocator)
		k3.edit_node_curves = make([dynamic]int, 0, 0, allocator)
		k3.edit_cpu_curves = make([dynamic]int, 0, 0, allocator)
	}
	clear(&k3.fill_curves)
	clear(&k3.fill_batches)
	k3.edit_tint_color = 0
	k3.cb.dim_alpha = 1.0
	k3.active = false
	k3.has_strokes = false
	k3.frame_hash = 0
}

k3_finalize_frame_hash :: proc(k3: ^K3_Frame_List, vr: Rect) {
	if !k3.active {
		k3.frame_hash = 0
		return
	}
	Header :: struct {
		stroke_gen:         u64,
		fill_batches:       int,
		fill_curves:        int,
		edit_tint:          u32,
		has_strokes:        bool,
		fill_screen_origin: [2]f32,
		vr:                 Rect,
		cb:                 K3_Globals_CB,
	}
	hdr := Header{
		stroke_gen         = k3.stroke_gen,
		fill_batches       = len(k3.fill_batches),
		fill_curves        = len(k3.fill_curves),
		edit_tint          = k3.edit_tint_color,
		has_strokes        = k3.has_strokes,
		fill_screen_origin = k3.fill_screen_origin,
		vr                 = vr,
		cb                 = k3.cb,
	}
	h := hash_bytes_simd(mem.ptr_to_bytes(&hdr))
	if len(k3.fill_batches) > 0 {
		h = hash_bytes_simd(mem.slice_to_bytes(k3.fill_batches[:]), h)
	}
	if len(k3.fill_curves) > 0 {
		h = hash_bytes_simd(mem.slice_to_bytes(k3.fill_curves[:]), h)
	}
	k3.frame_hash = h == 0 ? 1 : h
}

Render_Scene_Params :: struct {
	print_background: enum { Studio, Paper, Transparent },
	tiles: []Instr_Tile,
	canvas: Rect,
	paper: []Rect,
	grid: Vec3,
	poses: []Instr_Pose_GPU,
	plates: []Instr_Plate_GPU,
	curr_snap:         ^Render_Snapshot,
	prev_snap:         ^Render_Snapshot,
	cam:               Orbit_Camera,
	design_rect:       Rect,
	has_design_rect:   bool,
	vector_rect:       Rect,
	has_vector_rect:   bool,
	selected_face:     u32,
	hovered_face:      u32,
	curr_body_flags:   []u32,
	prev_body_flags:   []u32,
	draw_curr_3d:      bool,
	hide_markings:     bool,
	score_generation: u64,
	score_vertices: []Edge_Vertex,
	score_fill_count: u32,
	score_gpu:        Score_GPU_Data,
	draw_prev_ghost:   bool,
	prev_solid_mode:   bool,
	outline_color:     [4]f32,
	vec2d_list:        ^Vector_2D_Draw_List,
	k3:                ^K3_Frame_List,
	ui_draw_list:      ^UI_Draw_List,
}

Pick_Key :: struct {
	generation, visibility: u64,
	camera: Orbit_Camera,
	rect: Rect,
	x, y: i32,
}

GPU_Timer :: struct {
	frame: u64,
	queries: [3]^d3d11.IQuery,
	pending: bool,
}

Frame_Profile :: struct {
	frame, gpu_frame: u64,
	design_reused: bool,
	gpu_ms, present_ms, ui_ms, submit_ms: f64,
	design_submit_ms, vector_submit_ms: f64,
	vector_bytes, vector_draws: int,
	stroke_bytes, ui_bytes: int,
	stroke_instances: int,
}

// Sample completed frames only. Never flush or spin waiting for a timestamp.
gpu_timer_begin :: proc(r: ^D3D11_Renderer) -> ^GPU_Timer {
	q := &r.timers[r.timer_index]
	r.timer_index = (r.timer_index+1)%len(r.timers)
	if q.queries[2] == nil { return nil }
	if q.pending {
		info: d3d11.QUERY_DATA_TIMESTAMP_DISJOINT
		start, end: u64
		if r.ctx->GetData(cast(^d3d11.IAsynchronous)q.queries[0], &info, size_of(info), 1) != 0 ||
		   r.ctx->GetData(cast(^d3d11.IAsynchronous)q.queries[1], &start, size_of(start), 1) != 0 ||
		   r.ctx->GetData(cast(^d3d11.IAsynchronous)q.queries[2], &end, size_of(end), 1) != 0 { return nil }
		if !info.Disjoint && info.Frequency > 0 && end >= start {
			r.profile.gpu_frame = q.frame
			r.profile.gpu_ms = f64(end-start)*1000/f64(info.Frequency)
		}
	}
	q.frame = r.profile.frame
	r.ctx->Begin(cast(^d3d11.IAsynchronous)q.queries[0])
	r.ctx->End(cast(^d3d11.IAsynchronous)q.queries[1])
	return q
}

Design_Key :: struct {
	current, previous, flags, ghost_flags: u64,
	camera: Orbit_Camera,
	design, vector: Rect,
	selected, hovered: u32,
	outline: [4]f32,
	draw, ghost, solid, has_design, has_vector: bool,
	hide_markings: bool,
}

D3D11_Renderer :: struct {
	design_key: Design_Key,
	design_valid: bool,
	clear_vector_ps: ^d3d11.IPixelShader,
	paper_ps: ^d3d11.IPixelShader,
	timers: [6]GPU_Timer,
	timer_index: int,
	profile: Frame_Profile,
	pick_key: Pick_Key,
	pick_pending, pick_valid: bool,
	pick_id: u32,
	pick_normal: Vec3,
	initialized:           bool,
	rebuild_pending:       bool,
	software:              bool,
	headless:              bool,
	width:                 u32,
	height:                u32,

	device:                ^d3d11.IDevice,
	ctx:                   ^d3d11.IDeviceContext,
	swapchain:             ^dxgi.ISwapChain,

	// Resolved backbuffer / headless RGBA8 target
	color_tex:             ^d3d11.ITexture2D,
	rtv:                   ^d3d11.IRenderTargetView,

	// 4x MSAA scene color + selection mask + depth (R32_TYPELESS -> DSV + SRV for GPU SSAO)
	msaa_color_tex:        ^d3d11.ITexture2D,
	msaa_rtv:              ^d3d11.IRenderTargetView,
	msaa_sel_mask_tex:     ^d3d11.ITexture2D,
	msaa_sel_mask_rtv:     ^d3d11.IRenderTargetView,
	msaa_sel_mask_srv:     ^d3d11.IShaderResourceView,
	msaa_depth_tex:        ^d3d11.ITexture2D,
	msaa_dsv:              ^d3d11.IDepthStencilView,
	msaa_depth_srv:        ^d3d11.IShaderResourceView,

	// Non-MSAA depth + Face-ID picking target (R32_UINT) + 1x1 staging readback
	pick_depth_tex:        ^d3d11.ITexture2D,
	pick_dsv:              ^d3d11.IDepthStencilView,
	pick_tex:              ^d3d11.ITexture2D,
	pick_rtv:              ^d3d11.IRenderTargetView,
	pick_staging:          ^d3d11.ITexture2D,

	// UI Pipeline
	ui_vs:                 ^d3d11.IVertexShader,
	ui_ps:                 ^d3d11.IPixelShader,
	ui_cb:                 ^d3d11.IBuffer,
	warp_cb:               ^d3d11.IBuffer,
	ui_quad_buf:           ^d3d11.IBuffer,
	ui_quad_capacity:      int,
	stroke_buf: ^d3d11.IBuffer,
	stroke_srv: ^d3d11.IShaderResourceView,
	stroke_generation: u64,
	ui_quad_srv:           ^d3d11.IShaderResourceView,
	font_tex:              ^d3d11.ITexture2D,
	font_srv:              ^d3d11.IShaderResourceView,
	font_samp:             ^d3d11.ISamplerState,

	// GPU SSAO Pipeline
	ssao_vs:               ^d3d11.IVertexShader,
	ssao_ps:               ^d3d11.IPixelShader,
	ssao_cb:               ^d3d11.IBuffer,

	// GPU Selection Outline Pipeline
	outline_vs:            ^d3d11.IVertexShader,
	outline_ps:            ^d3d11.IPixelShader,
	outline_cb:            ^d3d11.IBuffer,

	// 2D Vector Space Pipeline
	vec2d_vs:              ^d3d11.IVertexShader,
	vec2d_ps:              ^d3d11.IPixelShader,
	vec2d_layout:          ^d3d11.IInputLayout,
	vec2d_vb:              ^d3d11.IBuffer,
	vec2d_capacity:        int,
	batch_vs:              ^d3d11.IVertexShader,
	batch_layout:          ^d3d11.IInputLayout,
	line_words:            ^d3d11.IShaderResourceView,
	block_count:           int,
	block_verts:           u32,
	guide_vb:              ^d3d11.IBuffer,
	vectors_valid:         bool,
	vector_pixels_valid:   bool,
	vector_constants:      UI_Globals_CB,
	vector_guides_hash:    u64,
	vec2d_instances:       ^d3d11.IBuffer,
	instance_capacity:     int,

	// 3D B-Rep Pipelines
	mesh_vs:               ^d3d11.IVertexShader,
	mesh_ps:               ^d3d11.IPixelShader,
	mesh_layout:           ^d3d11.IInputLayout,
	pick_vs:               ^d3d11.IVertexShader,
	pick_ps:               ^d3d11.IPixelShader,
	edge_vs:               ^d3d11.IVertexShader,
	edge_ps:               ^d3d11.IPixelShader,
	edge_layout:           ^d3d11.IInputLayout,
	scene_cb:              ^d3d11.IBuffer,
	material_coords: Scene_Buffer,
	material_generation: u64,
	flags, poses, plates: Scene_Buffer,
	illustration: bool,

	// Fixed-function states
	rs_mesh_biased:        ^d3d11.IRasterizerState,
	rs_tile_mesh,rs_tile_edges: ^d3d11.IRasterizerState,
	canvas_ps: ^d3d11.IPixelShader,
	rs_mesh_ghost:         ^d3d11.IRasterizerState,
	rs_edges:              ^d3d11.IRasterizerState,
	rs_ui:                 ^d3d11.IRasterizerState,
	rs_vec2d_scissor:      ^d3d11.IRasterizerState,
	ds_3d:                 ^d3d11.IDepthStencilState,
	ds_3d_ro:              ^d3d11.IDepthStencilState,
	ds_ui:                 ^d3d11.IDepthStencilState,
	ds_paper:              ^d3d11.IDepthStencilState,
	bs_ui_alpha:           ^d3d11.IBlendState,
	bs_opaque:             ^d3d11.IBlendState,

	// Current B-rep GPU geometry
	uploaded_gen:          u64,
	mesh_vb:               ^d3d11.IBuffer,
	mesh_ib:               ^d3d11.IBuffer,
	mesh_index_count:      u32,
	edge_vb:               ^d3d11.IBuffer,
	score_vb:              ^d3d11.IBuffer,
	score_generation:      u64,
	score_gpu_gen:         u64,
	score_link_count:      u32,
	score_parts_buf:       Scene_Buffer,
	score_links_buf:       Scene_Buffer,
	score_curves_buf:      Scene_Buffer,
	score_cells_buf:       Scene_Buffer,
	score_ids_buf:         Scene_Buffer,
	edge_vert_count:       u32,

	// Previous B-rep GPU geometry for git-diff ghost overlay
	prev_uploaded_gen:     u64,
	prev_mesh_vb:          ^d3d11.IBuffer,
	prev_mesh_ib:          ^d3d11.IBuffer,
	prev_mesh_index_count: u32,
	prev_edge_vb:          ^d3d11.IBuffer,
	prev_edge_vert_count:  u32,

	// Phase 4 (K3 Flavor 2): Lazy GPU VS-Fan + Stencil-Invert + Analytic Curves
	k3_initialized:        bool,
	k3_fill_vs:            ^d3d11.IVertexShader,
	k3_cover_vs:           ^d3d11.IVertexShader,
	k3_cover_ps:           ^d3d11.IPixelShader,
	k3_stroke_vs:          ^d3d11.IVertexShader,
	k3_stroke_ps:          ^d3d11.IPixelShader,
	k3_cb:                 ^d3d11.IBuffer,
	k3_bs_no_color:        ^d3d11.IBlendState,
	k3_ds_invert_bit0:     ^d3d11.IDepthStencilState,
	k3_ds_invert_bit1:     ^d3d11.IDepthStencilState,
	k3_ds_cover_bit0:      ^d3d11.IDepthStencilState,
	k3_ds_cover_masked:    ^d3d11.IDepthStencilState,
	k3_ds_clear_bit1:      ^d3d11.IDepthStencilState,
	k3_stencil_tex:        ^d3d11.ITexture2D,
	k3_dsv:                ^d3d11.IDepthStencilView,
	k3_fill_buf:           ^d3d11.IBuffer,
	k3_fill_srv:           ^d3d11.IShaderResourceView,
	k3_fill_cap:           int,
	k3_stroke_buf:         ^d3d11.IBuffer,
	k3_stroke_srv:         ^d3d11.IShaderResourceView,
	k3_stroke_cap:         int,
	k3_stroke_gen:         u64,
	k3_last_hash:          u64,
}

safe_release :: proc(com: ^^$T) {
	if com^ != nil {
		com^^->Release()
		com^ = nil
	}
}

vec2d_flush_raw :: proc(dl: ^Vector_2D_Draw_List) {
	if dl.count == dl.raw_start { return }
	instance := u32(0)
	if dl.instance_flags & 4 != 0 {
		instance = u32(len(dl.instances))
		append(&dl.instances, Vector_Instance{pose = {0,0,1,0}, flags = dl.instance_flags})
	}
	append(&dl.runs, Vector_Run{u32(dl.raw_start), u32(dl.count - dl.raw_start), instance, 1})
	dl.raw_start = dl.count
}

vec2d_push_line :: proc(dl: ^Vector_2D_Draw_List, p0, p1: Vec2, color: u32, dash_mode: u32 = 0, start_dist: f32 = 0) -> f32 {
	if dl == nil { return start_dist }
	if dl.count + 2 > len(dl.verts) {
		if dl.storage == nil || dl.count+2 > VEC2D_MAX_VERTS { return start_dist }
		resize(dl.storage, min(VEC2D_MAX_VERTS, max(dl.count+2, 2*len(dl.verts))))
		dl.verts = dl.storage^[:]
	}
	dx := p1.x - p0.x
	dy := p1.y - p0.y
	seg_len := f32(0)
	if dash_mode != 0 {
		seg_len = length32(Vec3{dx, dy, 0})
	}
	dl.verts[dl.count] = Vector_2D_Vertex{pos = p0, color = color, dash_dist = start_dist, dash_mode = dash_mode}
	dl.verts[dl.count + 1] = Vector_2D_Vertex{pos = p1, color = color, dash_dist = start_dist + seg_len, dash_mode = dash_mode}
	dl.count += 2
	return start_dist + seg_len
}

render_release_size_targets :: proc(r: ^D3D11_Renderer) {
	safe_release(&r.rtv)
	safe_release(&r.color_tex)
	r.design_valid = false
	safe_release(&r.msaa_rtv)
	safe_release(&r.msaa_color_tex)
	safe_release(&r.msaa_sel_mask_srv)
	safe_release(&r.msaa_sel_mask_rtv)
	safe_release(&r.msaa_sel_mask_tex)
	safe_release(&r.msaa_depth_srv)
	safe_release(&r.msaa_dsv)
	safe_release(&r.msaa_depth_tex)
	safe_release(&r.k3_dsv)
	safe_release(&r.k3_stencil_tex)
	r.k3_last_hash = 0
	r.pick_pending, r.pick_valid = false, false
}

render_create_size_targets :: proc(r: ^D3D11_Renderer, w, h: u32) -> bool {
	r.width = max(w, 1)
	r.height = max(h, 1)

	if r.headless {
		cdesc := d3d11.TEXTURE2D_DESC{
			Width      = r.width,
			Height     = r.height,
			MipLevels  = 1,
			ArraySize  = 1,
			Format     = .R8G8B8A8_UNORM,
			SampleDesc = {Count = 1, Quality = 0},
			Usage      = .DEFAULT,
			BindFlags  = {.RENDER_TARGET},
		}
		if r.device->CreateTexture2D(&cdesc, nil, &r.color_tex) < 0 { return false }
		if r.device->CreateRenderTargetView(r.color_tex, nil, &r.rtv) < 0 { return false }
	} else {
		back_buf: ^d3d11.ITexture2D
		if r.swapchain->GetBuffer(0, d3d11.ITexture2D_UUID, (^rawptr)(&back_buf)) < 0 { return false }
		defer back_buf->Release()
		if r.device->CreateRenderTargetView(back_buf, nil, &r.rtv) < 0 { return false }
	}

	// 4x MSAA Color Target (GPU anti-aliasing for 3D B-rep + 2D Vector Space)
	mc_desc := d3d11.TEXTURE2D_DESC{
		Width      = r.width,
		Height     = r.height,
		MipLevels  = 1,
		ArraySize  = 1,
		Format     = .R8G8B8A8_UNORM,
		SampleDesc = {Count = MSAA_SAMPLE_COUNT, Quality = 0},
		Usage      = .DEFAULT,
		BindFlags  = {.RENDER_TARGET},
	}
	if r.device->CreateTexture2D(&mc_desc, nil, &r.msaa_color_tex) < 0 { return false }
	if r.device->CreateRenderTargetView(r.msaa_color_tex, nil, &r.msaa_rtv) < 0 { return false }

	return true
}

render_create_design_targets :: proc(r: ^D3D11_Renderer) -> bool {
	// The solid pass writes coverage for the translucent selection overlay.
	ms_desc := d3d11.TEXTURE2D_DESC{
		Width      = r.width,
		Height     = r.height,
		MipLevels  = 1,
		ArraySize  = 1,
		Format     = .R8_UNORM,
		SampleDesc = {Count = MSAA_SAMPLE_COUNT, Quality = 0},
		Usage      = .DEFAULT,
		BindFlags  = {.RENDER_TARGET, .SHADER_RESOURCE},
	}
	if r.device->CreateTexture2D(&ms_desc, nil, &r.msaa_sel_mask_tex) < 0 { return false }
	if r.device->CreateRenderTargetView(r.msaa_sel_mask_tex, nil, &r.msaa_sel_mask_rtv) < 0 { return false }
	ms_srv_desc := d3d11.SHADER_RESOURCE_VIEW_DESC{
		Format        = .R8_UNORM,
		ViewDimension = .TEXTURE2DMS,
	}
	if r.device->CreateShaderResourceView(r.msaa_sel_mask_tex, &ms_srv_desc, &r.msaa_sel_mask_srv) < 0 { return false }

	// 4x MSAA Typeless Depth Target (bound as D32_FLOAT DSV + R32_FLOAT Texture2DMS SRV for SSAO)
	md_desc := d3d11.TEXTURE2D_DESC{
		Width      = r.width,
		Height     = r.height,
		MipLevels  = 1,
		ArraySize  = 1,
		Format     = .R32_TYPELESS,
		SampleDesc = {Count = MSAA_SAMPLE_COUNT, Quality = 0},
		Usage      = .DEFAULT,
		BindFlags  = {.DEPTH_STENCIL, .SHADER_RESOURCE},
	}
	if r.device->CreateTexture2D(&md_desc, nil, &r.msaa_depth_tex) < 0 { return false }

	dsv_desc := d3d11.DEPTH_STENCIL_VIEW_DESC{
		Format        = .D32_FLOAT,
		ViewDimension = .TEXTURE2DMS,
	}
	if r.device->CreateDepthStencilView(r.msaa_depth_tex, &dsv_desc, &r.msaa_dsv) < 0 { return false }

	srv_desc := d3d11.SHADER_RESOURCE_VIEW_DESC{
		Format        = .R32_FLOAT,
		ViewDimension = .TEXTURE2DMS,
	}
	if r.device->CreateShaderResourceView(r.msaa_depth_tex, &srv_desc, &r.msaa_depth_srv) < 0 { return false }

	return true
}

render_create_pick_targets :: proc(r: ^D3D11_Renderer) -> bool {
	// 1x Depth + Face-ID picking target (R32_UINT)
	pd_desc := d3d11.TEXTURE2D_DESC{
		Width      = 1,
		Height     = 1,
		MipLevels  = 1,
		ArraySize  = 1,
		Format     = .D32_FLOAT,
		SampleDesc = {Count = 1, Quality = 0},
		Usage      = .DEFAULT,
		BindFlags  = {.DEPTH_STENCIL},
	}
	if r.device->CreateTexture2D(&pd_desc, nil, &r.pick_depth_tex) < 0 { return false }
	if r.device->CreateDepthStencilView(r.pick_depth_tex, nil, &r.pick_dsv) < 0 { return false }

	pdesc := d3d11.TEXTURE2D_DESC{
		Width      = 1,
		Height     = 1,
		MipLevels  = 1,
		ArraySize  = 1,
		Format     = .R32G32B32A32_UINT,
		SampleDesc = {Count = 1, Quality = 0},
		Usage      = .DEFAULT,
		BindFlags  = {.RENDER_TARGET},
	}
	if r.device->CreateTexture2D(&pdesc, nil, &r.pick_tex) < 0 { return false }
	if r.device->CreateRenderTargetView(r.pick_tex, nil, &r.pick_rtv) < 0 { return false }

	return true
}

render_upload_font_atlas :: proc(r: ^D3D11_Renderer, font: ^UI_Font) -> bool {
	if r.device == nil {
		return false
	}
	if font == nil || len(font.atlas_pixels) == 0 {
		return true
	}
	safe_release(&r.font_srv)
	safe_release(&r.font_tex)

	fdesc := d3d11.TEXTURE2D_DESC{
		Width      = u32(font.atlas_w),
		Height     = u32(font.atlas_h),
		MipLevels  = 1,
		ArraySize  = 1,
		Format     = .R8_UNORM,
		SampleDesc = {Count = 1, Quality = 0},
		Usage      = .IMMUTABLE,
		BindFlags  = {.SHADER_RESOURCE},
	}
	finit := d3d11.SUBRESOURCE_DATA{
		pSysMem     = raw_data(font.atlas_pixels),
		SysMemPitch = u32(font.atlas_w),
	}
	if r.device->CreateTexture2D(&fdesc, &finit, &r.font_tex) < 0 { return false }
	if r.device->CreateShaderResourceView(r.font_tex, nil, &r.font_srv) < 0 { return false }
	return true
}

render_reserve_quads :: proc(r: ^D3D11_Renderer, needed: int, initial: []UI_Quad = nil) -> bool {
	retained := len(initial) > 0
	if !retained && needed <= r.ui_quad_capacity { return true }
	if needed > 1<<24 { return false }
	count := retained ? needed : min(1<<24,max(needed,2*r.ui_quad_capacity))
	buf: ^d3d11.IBuffer
	srv: ^d3d11.IShaderResourceView
	quad_buf_desc := d3d11.BUFFER_DESC{
		ByteWidth           = u32(count * size_of(UI_Quad)),
		Usage               = .DYNAMIC,
		BindFlags           = {.SHADER_RESOURCE},
		CPUAccessFlags      = {.WRITE},
		MiscFlags           = {.BUFFER_STRUCTURED},
		StructureByteStride = size_of(UI_Quad),
	}
	if retained {
		assert(len(initial) == needed)
		quad_buf_desc.Usage,quad_buf_desc.CPUAccessFlags = .DEFAULT,{}
	}
	if r.device->CreateBuffer(&quad_buf_desc, nil, &buf) < 0 { return false }
	quad_srv_desc := d3d11.SHADER_RESOURCE_VIEW_DESC{Format = .UNKNOWN, ViewDimension = .BUFFER}
	quad_srv_desc.Buffer.NumElements = u32(count)
	if r.device->CreateShaderResourceView(buf, &quad_srv_desc, &srv) < 0 { buf->Release(); return false }
	if retained {
		r.ctx->UpdateSubresource(buf,0,nil,raw_data(initial),0,0)
		safe_release(&r.stroke_srv)
		safe_release(&r.stroke_buf)
		r.stroke_buf,r.stroke_srv = buf,srv
	} else {
		safe_release(&r.ui_quad_srv)
		safe_release(&r.ui_quad_buf)
		r.ui_quad_buf,r.ui_quad_srv,r.ui_quad_capacity = buf,srv,count
	}
	return true
}

// Empty panes already draw vector guides. Only 3D and picking can wait.
render_init_geometry :: proc(r: ^D3D11_Renderer) -> bool {
	sdesc := d3d11.TEXTURE2D_DESC{
		Width          = 1,
		Height         = 1,
		MipLevels      = 1,
		ArraySize      = 1,
		Format         = .R32G32B32A32_UINT,
		SampleDesc     = {Count = 1, Quality = 0},
		Usage          = .STAGING,
		CPUAccessFlags = {.READ},
	}
	if r.device->CreateTexture2D(&sdesc, nil, &r.pick_staging) < 0 { return false }

	ssao_ps_blob :: #load("../.build/shaders/ssao_ps_blob.cso")
	if r.device->CreatePixelShader(raw_data(ssao_ps_blob), len(ssao_ps_blob), nil, &r.ssao_ps) < 0 { return false }

	// GPU Selection Outline shaders
	out_vs_blob :: #load("../.build/shaders/out_vs_blob.cso")
	if r.device->CreateVertexShader(raw_data(out_vs_blob), len(out_vs_blob), nil, &r.outline_vs) < 0 { return false }
	out_ps_blob :: #load("../.build/shaders/out_ps_blob.cso")
	if r.device->CreatePixelShader(raw_data(out_ps_blob), len(out_ps_blob), nil, &r.outline_ps) < 0 { return false }

	// B-rep mesh shaders
	mesh_vs_blob :: #load("../.build/shaders/mesh_vs_blob.cso")
	if r.device->CreateVertexShader(raw_data(mesh_vs_blob), len(mesh_vs_blob), nil, &r.mesh_vs) < 0 { return false }
	mesh_elems := [4]d3d11.INPUT_ELEMENT_DESC{
		{SemanticName = "POSITION", Format = .R32G32B32_FLOAT, AlignedByteOffset = 0, InputSlotClass = .VERTEX_DATA},
		{SemanticName = "NORMAL", Format = .R32G32B32_FLOAT, AlignedByteOffset = 12, InputSlotClass = .VERTEX_DATA},
		{SemanticName = "TEXCOORD", SemanticIndex = 0, Format = .R32_UINT, AlignedByteOffset = 24, InputSlotClass = .VERTEX_DATA},
		{SemanticName = "TEXCOORD", SemanticIndex = 1, Format = .R32_UINT, AlignedByteOffset = 28, InputSlotClass = .VERTEX_DATA},
	}
	if r.device->CreateInputLayout(&mesh_elems[0], u32(len(mesh_elems)), raw_data(mesh_vs_blob), len(mesh_vs_blob), &r.mesh_layout) < 0 { return false }
	mesh_ps_blob :: #load("../.build/shaders/mesh_ps_blob.cso")
	if r.device->CreatePixelShader(raw_data(mesh_ps_blob), len(mesh_ps_blob), nil, &r.mesh_ps) < 0 { return false }

	// Face-ID picking shaders
	pick_vs_blob :: #load("../.build/shaders/pick_vs_blob.cso")
	if r.device->CreateVertexShader(raw_data(pick_vs_blob), len(pick_vs_blob), nil, &r.pick_vs) < 0 { return false }
	pick_ps_blob :: #load("../.build/shaders/pick_ps_blob.cso")
	if r.device->CreatePixelShader(raw_data(pick_ps_blob), len(pick_ps_blob), nil, &r.pick_ps) < 0 { return false }

	// Edge shaders
	edge_vs_blob :: #load("../.build/shaders/edge_vs_blob.cso")
	if r.device->CreateVertexShader(raw_data(edge_vs_blob), len(edge_vs_blob), nil, &r.edge_vs) < 0 { return false }
	edge_elems := [4]d3d11.INPUT_ELEMENT_DESC{
		{SemanticName = "POSITION", Format = .R32G32B32_FLOAT, AlignedByteOffset = 0, InputSlotClass = .VERTEX_DATA},
		{SemanticName = "TEXCOORD", SemanticIndex = 0, Format = .R32_UINT, AlignedByteOffset = 12, InputSlotClass = .VERTEX_DATA},
		{SemanticName = "TEXCOORD", SemanticIndex = 1, Format = .R32_UINT, AlignedByteOffset = 16, InputSlotClass = .VERTEX_DATA},
		{SemanticName = "TEXCOORD", SemanticIndex = 2, Format = .R32_UINT, AlignedByteOffset = 20, InputSlotClass = .VERTEX_DATA},
	}
	if r.device->CreateInputLayout(&edge_elems[0], u32(len(edge_elems)), raw_data(edge_vs_blob), len(edge_vs_blob), &r.edge_layout) < 0 { return false }
	edge_ps_blob :: #load("../.build/shaders/edge_ps_blob.cso")
	if r.device->CreatePixelShader(raw_data(edge_ps_blob), len(edge_ps_blob), nil, &r.edge_ps) < 0 { return false }
	return true
}

render_init_common :: proc(r: ^D3D11_Renderer, font: ^UI_Font) -> bool {

	startup_mark("targets")
	// UI shaders
	ui_vs_blob :: #load("../.build/shaders/ui_vs_blob.cso")
	if r.device->CreateVertexShader(raw_data(ui_vs_blob), len(ui_vs_blob), nil, &r.ui_vs) < 0 { return false }
	ui_ps_blob :: #load("../.build/shaders/ui_ps_blob.cso")
	if r.device->CreatePixelShader(raw_data(ui_ps_blob), len(ui_ps_blob), nil, &r.ui_ps) < 0 { return false }

	// GPU SSAO shaders
	paper_blob :: #load("../.build/shaders/paper_blob.cso")
	if r.device->CreatePixelShader(raw_data(paper_blob), len(paper_blob), nil, &r.paper_ps) < 0 { return false }
	clear_blob :: #load("../.build/shaders/clear_blob.cso")
	if r.device->CreatePixelShader(raw_data(clear_blob), len(clear_blob), nil, &r.clear_vector_ps) < 0 { return false }
	ssao_vs_blob :: #load("../.build/shaders/ssao_vs_blob.cso")
	if r.device->CreateVertexShader(raw_data(ssao_vs_blob), len(ssao_vs_blob), nil, &r.ssao_vs) < 0 { return false }

	// 2D Vector Space shaders
	v2_vs_blob :: #load("../.build/shaders/v2_vs_blob.cso")
	if r.device->CreateVertexShader(raw_data(v2_vs_blob), len(v2_vs_blob), nil, &r.vec2d_vs) < 0 { return false }
	v2_elems := [6]d3d11.INPUT_ELEMENT_DESC{
		{SemanticName = "POSITION", Format = .R32G32_FLOAT, AlignedByteOffset = 0, InputSlotClass = .VERTEX_DATA},
		{SemanticName = "COLOR", SemanticIndex = 0, Format = .R32_UINT, AlignedByteOffset = 8, InputSlotClass = .VERTEX_DATA},
		{SemanticName = "TEXCOORD", SemanticIndex = 0, Format = .R32_FLOAT, AlignedByteOffset = 12, InputSlotClass = .VERTEX_DATA},
		{SemanticName = "TEXCOORD", SemanticIndex = 1, Format = .R32_UINT, AlignedByteOffset = 16, InputSlotClass = .VERTEX_DATA},
		{SemanticName = "TEXCOORD", SemanticIndex = 2, Format = .R32G32B32A32_FLOAT, InputSlot = 1, InputSlotClass = .INSTANCE_DATA, InstanceDataStepRate = 1},
		{SemanticName = "TEXCOORD", SemanticIndex = 3, Format = .R32G32_UINT, InputSlot = 1, AlignedByteOffset = 16, InputSlotClass = .INSTANCE_DATA, InstanceDataStepRate = 1},
	}
	if r.device->CreateInputLayout(&v2_elems[0], u32(len(v2_elems)), raw_data(v2_vs_blob), len(v2_vs_blob), &r.vec2d_layout) < 0 { return false }
	batch :: #load("../.build/shaders/batch.cso")
	if r.device->CreateVertexShader(raw_data(batch), len(batch), nil, &r.batch_vs) < 0 { return false }
	elems := [3]d3d11.INPUT_ELEMENT_DESC{v2_elems[4], v2_elems[5], v2_elems[5]}
	elems[2].SemanticIndex = 4
	elems[2].AlignedByteOffset = 24
	if r.device->CreateInputLayout(&elems[0], 3, raw_data(batch), len(batch), &r.batch_layout) < 0 { return false }
	v2_ps_blob :: #load("../.build/shaders/v2_ps_blob.cso")
	if r.device->CreatePixelShader(raw_data(v2_ps_blob), len(v2_ps_blob), nil, &r.vec2d_ps) < 0 { return false }

	// Constant buffers
	cb_desc :: proc(bytes: u32) -> d3d11.BUFFER_DESC {
		return d3d11.BUFFER_DESC{
			ByteWidth      = bytes,
			Usage          = .DYNAMIC,
			BindFlags      = {.CONSTANT_BUFFER},
			CPUAccessFlags = {.WRITE},
		}
	}
	scb := cb_desc(size_of(Scene_Globals_CB))
	if r.device->CreateBuffer(&scb, nil, &r.scene_cb) < 0 { return false }
	ucb := cb_desc(size_of(UI_Globals_CB))
	if r.device->CreateBuffer(&ucb, nil, &r.ui_cb) < 0 { return false }
	warp_desc := cb_desc(size_of(Warp_Constants))
	if r.device->CreateBuffer(&warp_desc,nil,&r.warp_cb) < 0 { return false }
	acb := cb_desc(size_of(SSAO_Globals_CB))
	if r.device->CreateBuffer(&acb, nil, &r.ssao_cb) < 0 { return false }
	ocb := cb_desc(size_of(Outline_Globals_CB))
	if r.device->CreateBuffer(&ocb, nil, &r.outline_cb) < 0 { return false }

	v2_vb_desc := d3d11.BUFFER_DESC{
		ByteWidth      = 4096 * size_of(Vector_2D_Vertex),
		Usage          = .DYNAMIC,
		BindFlags      = {.VERTEX_BUFFER},
		CPUAccessFlags = {.WRITE},
	}
	if r.device->CreateBuffer(&v2_vb_desc, nil, &r.guide_vb) < 0 { return false }
	startup_mark("pipelines")
	if !render_upload_font_atlas(r, font) { return false }

	samp_desc := d3d11.SAMPLER_DESC{
		Filter         = .MIN_MAG_MIP_LINEAR,
		AddressU       = .CLAMP,
		AddressV       = .CLAMP,
		AddressW       = .CLAMP,
		ComparisonFunc = .NEVER,
		MaxLOD         = 1e9,
	}
	if r.device->CreateSamplerState(&samp_desc, &r.font_samp) < 0 { return false }

	// Rasterizer states (MultisampleEnable = true for hardware 4x MSAA!)
	rs_mesh_desc := d3d11.RASTERIZER_DESC{
		FillMode              = .SOLID,
		CullMode              = .NONE,
		FrontCounterClockwise = true,
		DepthBias             = 64,
		DepthBiasClamp        = 0.0,
		SlopeScaledDepthBias  = 1.5,
		DepthClipEnable       = true,
		MultisampleEnable     = true,
	}
	if r.device->CreateRasterizerState(&rs_mesh_desc, &r.rs_mesh_biased) < 0 { return false }
	rs_mesh_desc.ScissorEnable = true
	if r.device->CreateRasterizerState(&rs_mesh_desc, &r.rs_tile_mesh) < 0 { return false }

	rs_ghost_desc := d3d11.RASTERIZER_DESC{
		FillMode              = .SOLID,
		CullMode              = .NONE,
		FrontCounterClockwise = true,
		DepthBias             = 256,
		DepthBiasClamp        = 0.0,
		SlopeScaledDepthBias  = 3.5,
		DepthClipEnable       = true,
		MultisampleEnable     = true,
	}
	if r.device->CreateRasterizerState(&rs_ghost_desc, &r.rs_mesh_ghost) < 0 { return false }

	rs_edge_desc := d3d11.RASTERIZER_DESC{
		FillMode              = .SOLID,
		CullMode              = .NONE,
		DepthClipEnable       = true,
		MultisampleEnable     = true,
		AntialiasedLineEnable = true,
	}
	if r.device->CreateRasterizerState(&rs_edge_desc, &r.rs_edges) < 0 { return false }
	rs_edge_desc.ScissorEnable = true
	if r.device->CreateRasterizerState(&rs_edge_desc, &r.rs_tile_edges) < 0 { return false }
	canvas_blob :: #load("../.build/shaders/canvas_blob.cso")
	if r.device->CreatePixelShader(raw_data(canvas_blob), len(canvas_blob), nil, &r.canvas_ps) < 0 { return false }

	rs_ui_desc := d3d11.RASTERIZER_DESC{
		FillMode        = .SOLID,
		CullMode        = .NONE,
		DepthClipEnable = false,
	}
	if r.device->CreateRasterizerState(&rs_ui_desc, &r.rs_ui) < 0 { return false }

	rs_v2_desc := d3d11.RASTERIZER_DESC{
		FillMode              = .SOLID,
		CullMode              = .NONE,
		DepthClipEnable       = false,
		ScissorEnable         = true,
		MultisampleEnable     = true,
		AntialiasedLineEnable = true,
	}
	if r.device->CreateRasterizerState(&rs_v2_desc, &r.rs_vec2d_scissor) < 0 { return false }

	ds_3d_desc := d3d11.DEPTH_STENCIL_DESC{DepthEnable = true, DepthWriteMask = .ALL, DepthFunc = .LESS_EQUAL}
	if r.device->CreateDepthStencilState(&ds_3d_desc, &r.ds_3d) < 0 { return false }

	ds_3d_ro_desc := d3d11.DEPTH_STENCIL_DESC{DepthEnable = true, DepthWriteMask = .ZERO, DepthFunc = .LESS_EQUAL}
	if r.device->CreateDepthStencilState(&ds_3d_ro_desc, &r.ds_3d_ro) < 0 { return false }

	ds_ui_desc := d3d11.DEPTH_STENCIL_DESC{DepthEnable = false, DepthWriteMask = .ZERO, DepthFunc = .ALWAYS}
	if r.device->CreateDepthStencilState(&ds_ui_desc, &r.ds_ui) < 0 { return false }
	ds_3d_desc.DepthFunc = .ALWAYS
	if r.device->CreateDepthStencilState(&ds_3d_desc, &r.ds_paper) < 0 { return false }

	bs_alpha_desc := d3d11.BLEND_DESC{}
	bs_alpha_desc.RenderTarget[0] = d3d11.RENDER_TARGET_BLEND_DESC{
		BlendEnable           = true,
		SrcBlend              = .SRC_ALPHA,
		DestBlend             = .INV_SRC_ALPHA,
		BlendOp               = .ADD,
		SrcBlendAlpha         = .ONE,
		DestBlendAlpha        = .INV_SRC_ALPHA,
		BlendOpAlpha          = .ADD,
		RenderTargetWriteMask = u8(d3d11.COLOR_WRITE_ENABLE_ALL),
	}
	if r.device->CreateBlendState(&bs_alpha_desc, &r.bs_ui_alpha) < 0 { return false }

	bs_opaque_desc := d3d11.BLEND_DESC{}
	bs_opaque_desc.RenderTarget[0] = d3d11.RENDER_TARGET_BLEND_DESC{
		BlendEnable           = false,
		RenderTargetWriteMask = u8(d3d11.COLOR_WRITE_ENABLE_ALL),
	}
	if r.device->CreateBlendState(&bs_opaque_desc, &r.bs_opaque) < 0 { return false }

	for &q in r.timers {
		for &query, i in q.queries {
			desc := d3d11.QUERY_DESC{Query = i == 0 ? .TIMESTAMP_DISJOINT : .TIMESTAMP}
			if r.device->CreateQuery(&desc, &query) < 0 { break }
		}
	}
	r.initialized = true
	return true
}

render_create_device :: proc(r: ^D3D11_Renderer, software := false, probe := false) -> bool {
	levels := [2]d3d11.FEATURE_LEVEL{._11_1, ._11_0}
	out_level: d3d11.FEATURE_LEVEL

	hr := d3d11.CreateDevice(nil, software ? .WARP : .HARDWARE, nil, {}, &levels[0], u32(len(levels)), d3d11.SDK_VERSION, &r.device, &out_level, &r.ctx)
	if hr < 0 && probe { return false }
	if hr < 0 && !software {
		log_msg(.Warn, "D3D11 hardware unavailable (0x%x), using WARP", u32(hr))
		hr = d3d11.CreateDevice(nil, .WARP, nil, {}, &levels[0], u32(len(levels)), d3d11.SDK_VERSION, &r.device, &out_level, &r.ctx)
		r.software = true
	} else {
		r.software = software
	}
	if hr < 0 {
		log_msg(.Error, "D3D11 CreateDevice failed: 0x%x", u32(hr))
		return false
	}

	return true
}

render_init_windowed :: proc(r: ^D3D11_Renderer, hwnd: windows.HWND, w, h: u32) -> bool {
	sc_desc := dxgi.SWAP_CHAIN_DESC{
		BufferDesc   = {Width = max(w, 1), Height = max(h, 1), Format = .R8G8B8A8_UNORM},
		SampleDesc   = {Count = 1, Quality = 0},
		BufferUsage  = {.RENDER_TARGET_OUTPUT},
		BufferCount  = 3,
		OutputWindow = hwnd,
		Windowed     = true,
		SwapEffect   = .FLIP_DISCARD,
	}
	device: ^dxgi.IDevice
	if r.device->QueryInterface(dxgi.IDevice_UUID, (^rawptr)(&device)) < 0 { return false }
	defer device->Release()
	device1: ^dxgi.IDevice1
	if r.device->QueryInterface(dxgi.IDevice1_UUID, (^rawptr)(&device1)) >= 0 {
		_ = device1->SetMaximumFrameLatency(2)
		device1->Release()
	}
	adapter: ^dxgi.IAdapter
	if device->GetAdapter(&adapter) < 0 { return false }
	defer adapter->Release()
	factory: ^dxgi.IFactory
	if adapter->GetParent(dxgi.IFactory_UUID, (^rawptr)(&factory)) < 0 { return false }
	defer factory->Release()
	if factory->CreateSwapChain(cast(^dxgi.IUnknown)r.device, &sc_desc, &r.swapchain) < 0 {
		// Graceful fallback for legacy/WARP adapters that do not support FLIP_DISCARD
		sc_desc.BufferCount = 2
		sc_desc.SwapEffect = .DISCARD
		if factory->CreateSwapChain(cast(^dxgi.IUnknown)r.device, &sc_desc, &r.swapchain) < 0 { return false }
	}
	startup_mark("swapchain")
	if !render_create_size_targets(r, w, h) { return false }
	return render_init_common(r, nil)
}

render_init_headless :: proc(r: ^D3D11_Renderer, w, h: u32, font: ^UI_Font = nil) -> bool {
	r^ = D3D11_Renderer{headless = true}
	if !render_create_device(r) { return false }

	if !render_create_size_targets(r, w, h) { render_destroy(r); return false }
	if !render_init_common(r, font) || !render_init_geometry(r) { render_destroy(r); return false }
	return true
}

render_resize :: proc(r: ^D3D11_Renderer, w, h: u32) -> bool {
	if !r.initialized || w == 0 || h == 0 {
		return false
	}
	if r.width == w && r.height == h {
		return true
	}
	r.ctx->OMSetRenderTargets(0, nil, nil)
	render_release_size_targets(r)
	if !r.headless && r.swapchain != nil {
		if r.swapchain->ResizeBuffers(0, w, h, .UNKNOWN, {}) < 0 {
			return false
		}
	}
	return render_create_size_targets(r, w, h)
}

render_destroy :: proc(r: ^D3D11_Renderer) {
	for &q in r.timers { for &query in q.queries { safe_release(&query) } }
	safe_release(&r.prev_mesh_vb)
	safe_release(&r.prev_mesh_ib)
	safe_release(&r.prev_edge_vb)
	safe_release(&r.score_vb)

	safe_release(&r.mesh_vb)
	safe_release(&r.mesh_ib)
	safe_release(&r.edge_vb)

	safe_release(&r.bs_opaque)
	safe_release(&r.bs_ui_alpha)
	safe_release(&r.ds_ui)
	safe_release(&r.ds_paper)
	safe_release(&r.ds_3d_ro)
	safe_release(&r.ds_3d)
	safe_release(&r.rs_vec2d_scissor)
	safe_release(&r.rs_ui)
	safe_release(&r.canvas_ps)
	safe_release(&r.rs_tile_edges)
	safe_release(&r.rs_tile_mesh)
	safe_release(&r.rs_edges)
	safe_release(&r.rs_mesh_ghost)
	safe_release(&r.rs_mesh_biased)

	for gpu in ([]^Scene_Buffer{&r.material_coords, &r.flags, &r.poses, &r.plates, &r.score_parts_buf, &r.score_links_buf, &r.score_curves_buf, &r.score_cells_buf, &r.score_ids_buf}) {
		safe_release(&gpu.srv)
		safe_release(&gpu.buf)
	}

	safe_release(&r.scene_cb)
	safe_release(&r.edge_ps)
	safe_release(&r.edge_vs)
	safe_release(&r.edge_layout)
	safe_release(&r.pick_ps)
	safe_release(&r.pick_vs)
	safe_release(&r.mesh_ps)
	safe_release(&r.mesh_vs)
	safe_release(&r.mesh_layout)

	safe_release(&r.vec2d_instances)
	safe_release(&r.guide_vb)
	safe_release(&r.line_words)
	safe_release(&r.batch_layout)
	safe_release(&r.batch_vs)
	safe_release(&r.vec2d_vb)
	safe_release(&r.vec2d_layout)
	safe_release(&r.vec2d_ps)
	safe_release(&r.vec2d_vs)

	safe_release(&r.outline_cb)
	safe_release(&r.outline_ps)
	safe_release(&r.outline_vs)

	safe_release(&r.ssao_cb)
	safe_release(&r.ssao_ps)
	safe_release(&r.clear_vector_ps)
	safe_release(&r.paper_ps)
	safe_release(&r.ssao_vs)

	safe_release(&r.font_samp)
	safe_release(&r.font_srv)
	safe_release(&r.font_tex)
	safe_release(&r.ui_quad_srv)
	safe_release(&r.ui_quad_buf)
	safe_release(&r.stroke_srv)
	safe_release(&r.stroke_buf)
	safe_release(&r.ui_cb)
	safe_release(&r.warp_cb)
	safe_release(&r.ui_ps)
	safe_release(&r.ui_vs)

	safe_release(&r.pick_staging)
	safe_release(&r.pick_dsv)
	safe_release(&r.pick_depth_tex)
	safe_release(&r.pick_rtv)
	safe_release(&r.pick_tex)
	safe_release(&r.k3_stroke_srv)
	safe_release(&r.k3_stroke_buf)
	safe_release(&r.k3_fill_srv)
	safe_release(&r.k3_fill_buf)
	safe_release(&r.k3_ds_clear_bit1)
	safe_release(&r.k3_ds_cover_masked)
	safe_release(&r.k3_ds_cover_bit0)
	safe_release(&r.k3_ds_invert_bit1)
	safe_release(&r.k3_ds_invert_bit0)
	safe_release(&r.k3_bs_no_color)
	safe_release(&r.k3_cb)
	safe_release(&r.k3_stroke_ps)
	safe_release(&r.k3_stroke_vs)
	safe_release(&r.k3_cover_ps)
	safe_release(&r.k3_cover_vs)
	safe_release(&r.k3_fill_vs)
	render_release_size_targets(r)
	safe_release(&r.swapchain)
	safe_release(&r.ctx)
	safe_release(&r.device)
	r^ = D3D11_Renderer{}
}

render_upload_brep_buffers :: proc(
	r: ^D3D11_Renderer,
	snap: ^Render_Snapshot,
	out_gen: ^u64,
	mesh_vb: ^^d3d11.IBuffer,
	mesh_ib: ^^d3d11.IBuffer,
	mesh_idx_count: ^u32,
	edge_vb: ^^d3d11.IBuffer,
	edge_v_count: ^u32,
) {
	if !r.initialized { return }
	if snap == nil {
		if out_gen^ != 0 {
			safe_release(mesh_vb)
			safe_release(mesh_ib)
			safe_release(edge_vb)
			mesh_idx_count^ = 0
			edge_v_count^ = 0
			out_gen^ = 0
		}
		return
	}
	if out_gen^ == snap.generation { return }

	safe_release(mesh_vb)
	safe_release(mesh_ib)
	safe_release(edge_vb)
	mesh_idx_count^ = 0
	edge_v_count^ = 0

	model := &snap.model
	if len(model.mesh_verts) > 0 && len(model.mesh_indices) > 0 {
		vb_desc := d3d11.BUFFER_DESC{
			ByteWidth = u32(len(model.mesh_verts) * size_of(BRP0_Mesh_Vertex)),
			Usage     = .IMMUTABLE,
			BindFlags = {.VERTEX_BUFFER},
		}
		vb_data := d3d11.SUBRESOURCE_DATA{pSysMem = raw_data(model.mesh_verts)}
		_ = r.device->CreateBuffer(&vb_desc, &vb_data, mesh_vb)

		has_flat_only := false
		for b in model.bodies {
			if brep_body_is_flat_only(model, b.body_id) && b.face_count > 0 {
				has_flat_only = true
				break
			}
		}

		upload_indices := model.mesh_indices
		if has_flat_only {
			filtered_indices := make([dynamic]u32, 0, len(model.mesh_indices), context.temp_allocator)
			for f in model.faces {
				if f.mesh_index_count == 0 || brep_body_is_flat_only(model, f.body_id) {
					continue
				}
				append(&filtered_indices, ..model.mesh_indices[f.mesh_index_start : f.mesh_index_start + f.mesh_index_count])
			}
			upload_indices = filtered_indices[:]
		}

		if len(upload_indices) > 0 {
			ib_desc := d3d11.BUFFER_DESC{
				ByteWidth = u32(len(upload_indices) * size_of(u32)),
				Usage     = .IMMUTABLE,
				BindFlags = {.INDEX_BUFFER},
			}
			ib_data := d3d11.SUBRESOURCE_DATA{pSysMem = raw_data(upload_indices)}
			_ = r.device->CreateBuffer(&ib_desc, &ib_data, mesh_ib)
			mesh_idx_count^ = u32(len(upload_indices))
		}
	}

	if len(snap.edge_verts) > 0 {
		ev_desc := d3d11.BUFFER_DESC{
			ByteWidth = u32(len(snap.edge_verts) * size_of(Edge_Vertex)),
			Usage     = .IMMUTABLE,
			BindFlags = {.VERTEX_BUFFER},
		}
		ev_data := d3d11.SUBRESOURCE_DATA{pSysMem = raw_data(snap.edge_verts)}
		_ = r.device->CreateBuffer(&ev_desc, &ev_data, edge_vb)
		edge_v_count^ = u32(len(snap.edge_verts))
	}

	out_gen^ = snap.generation
}

Scene_Buffer :: struct {
	buf: ^d3d11.IBuffer,
	srv: ^d3d11.IShaderResourceView,
	capacity: int,
	key: u64,
}

render_scene_buffer :: proc(r: ^D3D11_Renderer, gpu: ^Scene_Buffer, data: []$T) -> ^d3d11.IShaderResourceView {
	count, stride := len(data), size_of(T)
	if count == 0 { return nil }
	key := hash_bytes_simd(mem.slice_to_bytes(data))
	if gpu.srv != nil && gpu.key == key { return gpu.srv }
	srv: ^d3d11.IShaderResourceView

	if count > gpu.capacity {
		cap_count := max(count, 2 * gpu.capacity)
		desc := d3d11.BUFFER_DESC{
			ByteWidth = u32(cap_count * stride), Usage = .DYNAMIC,
			BindFlags = {.SHADER_RESOURCE}, CPUAccessFlags = {.WRITE},
			MiscFlags = {.BUFFER_STRUCTURED}, StructureByteStride = u32(stride),
		}
		buf: ^d3d11.IBuffer
		if r.device->CreateBuffer(&desc, nil, &buf) < 0 { return nil }
		view := d3d11.SHADER_RESOURCE_VIEW_DESC{Format = .UNKNOWN, ViewDimension = .BUFFER}
		view.Buffer.NumElements = u32(cap_count)
		if r.device->CreateShaderResourceView(buf, &view, &srv) < 0 {
			safe_release(&buf)
			return nil
		}
		safe_release(&gpu.srv)
		safe_release(&gpu.buf)
		gpu.buf, gpu.srv, gpu.capacity = buf, srv, cap_count
	}
	mapped: d3d11.MAPPED_SUBRESOURCE
	if r.ctx->Map(gpu.buf, 0, .WRITE_DISCARD, {}, &mapped) >= 0 {
		mem.copy(mapped.pData, raw_data(data), count * stride)
		r.ctx->Unmap(gpu.buf, 0)
		gpu.key = key
		return gpu.srv
	}
	return nil
}

render_bind_poses :: proc(r: ^D3D11_Renderer, poses: []Instr_Pose_GPU, plates: []Instr_Plate_GPU) {
	pose := render_scene_buffer(r, &r.poses, poses)
	plate := render_scene_buffer(r, &r.plates, plates)
	r.ctx->VSSetShaderResources(4, 1, &pose)
	r.ctx->PSSetShaderResources(5, 1, &plate)
	r.illustration = pose != nil
}

render_update_scene_cb :: proc(
	r: ^D3D11_Renderer,
	cam: Orbit_Camera,
	aspect: f32,
	selected_face: u32,
	hovered_face: u32,
	ghost_mode: u32,
	body_flags: []u32,
) -> (z_near: f32, z_far: f32) {
	vp, eye, zn, zf := camera_view_proj(cam, aspect)
	mapped: d3d11.MAPPED_SUBRESOURCE
	flags := render_scene_buffer(r, &r.flags, body_flags)
	r.ctx->PSSetShaderResources(3, 1, &flags)
	if r.ctx->Map(r.scene_cb, 0, .WRITE_DISCARD, {}, &mapped) >= 0 {
		cb := cast(^Scene_Globals_CB)mapped.pData
		cb^ = Scene_Globals_CB{
			view_proj        = vp,
			eye_pos          = eye,
			selected_face    = selected_face,
			light_dir        = normalize32(Vec3{0.55, 0.35, 0.85}),
			hovered_face     = hovered_face,
			ghost_pass       = ghost_mode,
			score_link_count = (ghost_mode == 0 && !r.illustration) ? r.score_link_count : 0,
			illustration     = r.illustration ? 1 : 0,
		}
		r.ctx->Unmap(r.scene_cb, 0)
	}
	return zn, zf
}

render_draw_brep_meshes :: proc(
	r: ^D3D11_Renderer,
	mesh_vb, mesh_ib: ^d3d11.IBuffer,
	mesh_idx_count: u32,
	ghost_bias: bool = false,
	tile := false,
) {
	if mesh_idx_count > 0 && mesh_vb != nil && mesh_ib != nil {
		mvb := mesh_vb
		stride := u32(size_of(BRP0_Mesh_Vertex))
		offset := u32(0)
		r.ctx->RSSetState(tile ? r.rs_tile_mesh : ghost_bias ? r.rs_mesh_ghost : r.rs_mesh_biased)
		r.ctx->IASetInputLayout(r.mesh_layout)
		r.ctx->IASetPrimitiveTopology(.TRIANGLELIST)
		r.ctx->IASetVertexBuffers(0, 1, &mvb, &stride, &offset)
		r.ctx->IASetIndexBuffer(mesh_ib, .R32_UINT, 0)
		r.ctx->VSSetShader(r.mesh_vs, nil, 0)
		r.ctx->PSSetShader(r.mesh_ps, nil, 0)
		r.ctx->DrawIndexed(mesh_idx_count, 0, 0)
	}
}

render_draw_brep_edges :: proc(r: ^D3D11_Renderer, edge_vb: ^d3d11.IBuffer, edge_v_count: u32, tile := false, fills: u32 = 0) {
	if edge_v_count > 0 && edge_vb != nil {
		evb := edge_vb
		stride := u32(size_of(Edge_Vertex))
		offset := u32(0)
		r.ctx->RSSetState(tile ? r.rs_tile_edges : r.rs_edges)
		r.ctx->IASetInputLayout(r.edge_layout)
		r.ctx->IASetPrimitiveTopology(.LINELIST)
		r.ctx->IASetVertexBuffers(0, 1, &evb, &stride, &offset)
		r.ctx->VSSetShader(r.edge_vs, nil, 0)
		r.ctx->PSSetShader(r.edge_ps, nil, 0)
		if fills > 0 {
			r.ctx->IASetPrimitiveTopology(.TRIANGLELIST)
			r.ctx->Draw(fills,edge_v_count-fills)
			r.ctx->IASetPrimitiveTopology(.LINELIST)
		}
		r.ctx->Draw(edge_v_count-fills, 0)
	}
}

render_reserve_vectors :: proc(r: ^D3D11_Renderer, count: int) -> bool {
	if r.vec2d_vb != nil && count <= r.vec2d_capacity { return true }
	capacity := max(256, count, min(VEC2D_MAX_VERTS, 2*r.vec2d_capacity))
	desc := d3d11.BUFFER_DESC{
		ByteWidth = u32(capacity*size_of(Vector_2D_Vertex)),
		Usage = .DYNAMIC, BindFlags = {.VERTEX_BUFFER, .SHADER_RESOURCE}, CPUAccessFlags = {.WRITE},
	}
	buf: ^d3d11.IBuffer
	if r.device->CreateBuffer(&desc, nil, &buf) < 0 { return false }
	words := d3d11.SHADER_RESOURCE_VIEW_DESC{Format = .R32_UINT, ViewDimension = .BUFFER}
	words.Buffer.NumElements = desc.ByteWidth/4
	srv: ^d3d11.IShaderResourceView
	if r.device->CreateShaderResourceView(buf, &words, &srv) < 0 { buf->Release(); return false }
	safe_release(&r.line_words)
	safe_release(&r.vec2d_vb)
	r.vec2d_vb, r.line_words, r.vec2d_capacity = buf, srv, capacity
	return true
}

render_ambient :: proc(r: ^D3D11_Renderer, cam: Orbit_Camera, area,clip: Rect, zn,zf: f32, tile := false) {
	if r.msaa_depth_srv == nil || rect_width(clip) <= 0 || rect_height(clip) <= 0 { return }
	r.ctx->OMSetRenderTargets(1, &r.msaa_rtv, nil)
	mm_per_px := (2.0 * camera_ortho_half_height(cam)) / rect_height(area)
	mapped_ao: d3d11.MAPPED_SUBRESOURCE
	if r.ctx->Map(r.ssao_cb, 0, .WRITE_DISCARD, {}, &mapped_ao) >= 0 {
		acb := cast(^SSAO_Globals_CB)mapped_ao.pData
		acb^ = SSAO_Globals_CB{
			vp_rect     = {clip.x0, clip.y0, rect_width(clip), rect_height(clip)},
			z_near      = zn,
			z_far       = zf,
			mm_per_px   = mm_per_px,
			ao_strength = r.illustration ? 0.52 : 1.65,
		}
		r.ctx->Unmap(r.ssao_cb, 0)
	}
	r.ctx->RSSetState(tile ? r.rs_tile_edges : r.rs_ui)
	r.ctx->OMSetDepthStencilState(r.ds_ui, 0)
	r.ctx->OMSetBlendState(r.bs_ui_alpha, nil, 0xffffffff)
	r.ctx->IASetInputLayout(nil)
	r.ctx->IASetPrimitiveTopology(.TRIANGLELIST)
	r.ctx->VSSetShader(r.ssao_vs, nil, 0)
	r.ctx->PSSetShader(r.ssao_ps, nil, 0)
	r.ctx->PSSetConstantBuffers(0, 1, &r.ssao_cb)
	r.ctx->PSSetShaderResources(0, 1, &r.msaa_depth_srv)
	r.ctx->Draw(3, 0)

	null_srv: ^d3d11.IShaderResourceView = nil
	r.ctx->PSSetShaderResources(0, 1, &null_srv)
	r.ctx->OMSetRenderTargets(1, &r.msaa_rtv, r.msaa_dsv)
	r.ctx->VSSetConstantBuffers(0, 1, &r.scene_cb)
	r.ctx->PSSetConstantBuffers(0, 1, &r.scene_cb)
	r.ctx->OMSetDepthStencilState(r.ds_3d,0)
	r.ctx->OMSetBlendState(r.bs_opaque,nil,0xffffffff)
}

render_paper :: proc(r: ^D3D11_Renderer, grid := false, reset_depth := false) {
	r.ctx->RSSetState(nil)
	r.ctx->OMSetDepthStencilState(reset_depth ? r.ds_paper : r.ds_ui, 0)
	r.ctx->OMSetBlendState(r.bs_opaque, nil, 0xffffffff)
	r.ctx->IASetInputLayout(nil)
	r.ctx->IASetPrimitiveTopology(.TRIANGLELIST)
	r.ctx->VSSetShader(r.ssao_vs, nil, 0)
	if reset_depth { r.ctx->PSSetShader(nil,nil,0) }
	else { r.ctx->PSSetShader(grid ? r.canvas_ps : r.paper_ps, nil, 0) }
	r.ctx->Draw(3, 0)
}

render_draw_frame :: proc(r: ^D3D11_Renderer, p: ^Render_Scene_Params) {
	if !r.initialized || p == nil {
		return
	}

	submit := timer_start()
	r.profile.frame += 1
	r.profile.gpu_frame = 0
	timer := gpu_timer_begin(r)
	r.profile.vector_bytes, r.profile.vector_draws = 0, 0
	r.profile.stroke_bytes, r.profile.ui_bytes, r.profile.stroke_instances = 0, 0, 0
	render_upload_brep_buffers(
		r, p.curr_snap, &r.uploaded_gen,
		&r.mesh_vb, &r.mesh_ib, &r.mesh_index_count,
		&r.edge_vb, &r.edge_vert_count,
	)
	render_upload_brep_buffers(
		r, p.prev_snap, &r.prev_uploaded_gen,
		&r.prev_mesh_vb, &r.prev_mesh_ib, &r.prev_mesh_index_count,
		&r.prev_edge_vb, &r.prev_edge_vert_count,
	)

	design := (p.has_design_rect || len(p.tiles) > 0) && (p.curr_snap != nil || p.prev_snap != nil)
	if design && r.msaa_dsv == nil && !render_create_design_targets(r) {
		r.rebuild_pending = true
		return
	}
	// Deep black canvas clear on 4x MSAA target
	clear_col := [4]f32{0.035, 0.035, 0.040, 1.0}
	if p.print_background == .Paper { clear_col = {1,1,1,1} }
	if p.print_background == .Transparent { clear_col = {} }

	r.ctx->OMSetRenderTargets(1, &r.msaa_rtv, r.msaa_dsv)
	// UI is composited after resolve. Keep the previous design pixels in the MSAA target.
	key := Design_Key{
		r.uploaded_gen, r.prev_uploaded_gen, hash_bytes_simd(mem.slice_to_bytes(p.curr_body_flags)) ~ hash_bytes_simd(mem.slice_to_bytes(p.poses)),
		hash_bytes_simd(mem.slice_to_bytes(p.prev_body_flags)), p.cam, p.design_rect, p.vector_rect,
		p.selected_face, p.hovered_face, p.outline_color, p.draw_curr_3d,
		p.draw_prev_ghost, p.prev_solid_mode, p.has_design_rect, p.has_vector_rect, p.hide_markings,
	}
	for tile in p.tiles {
		key.flags = hash_bytes_simd(mem.slice_to_bytes(tile.flags),key.flags)
		key.flags = hash_bytes_simd(mem.slice_to_bytes(tile.poses),key.flags)
		key.flags = hash_bytes_simd(mem.slice_to_bytes(([]Rect{tile.rect})),key.flags)
		key.flags = hash_bytes_simd(mem.slice_to_bytes(([]Orbit_Camera{tile.cam})),key.flags)
	}
	key.flags = hash_bytes_simd(mem.slice_to_bytes(p.paper),key.flags)
	if r.score_generation != p.score_generation {
		r.design_valid = false
		safe_release(&r.score_vb)
		if len(p.score_vertices) > 0 {
			desc := d3d11.BUFFER_DESC{ByteWidth=u32(len(p.score_vertices)*size_of(Edge_Vertex)),
			                          Usage=.IMMUTABLE,BindFlags={.VERTEX_BUFFER}}
			data := d3d11.SUBRESOURCE_DATA{pSysMem=raw_data(p.score_vertices)}
			_ = r.device->CreateBuffer(&desc,&data,&r.score_vb)
		}
		r.score_generation = p.score_generation
	}
	if r.score_gpu_gen != p.score_gpu.generation {
		r.design_valid = false
		r.score_gpu_gen = p.score_gpu.generation
		if len(p.score_gpu.links) > 0 && len(p.score_gpu.parts) > 0 && len(p.score_gpu.curves) > 0 {
			_ = render_scene_buffer(r, &r.score_parts_buf, p.score_gpu.parts)
			_ = render_scene_buffer(r, &r.score_links_buf, p.score_gpu.links)
			_ = render_scene_buffer(r, &r.score_curves_buf, p.score_gpu.curves)
			_ = render_scene_buffer(r, &r.score_cells_buf, p.score_gpu.grid_cells)
			_ = render_scene_buffer(r, &r.score_ids_buf, p.score_gpu.grid_ids)
		}
	}
	r.score_link_count = (!p.hide_markings && len(p.score_gpu.links) > 0 && r.score_parts_buf.srv != nil && r.score_links_buf.srv != nil && r.score_curves_buf.srv != nil) ? u32(len(p.score_gpu.links)) : 0
	key.flags = hash_bytes_simd(mem.slice_to_bytes(([]Rect{p.canvas})),key.flags)
	key.flags = hash_bytes_simd(mem.slice_to_bytes(([]Vec3{p.grid})),key.flags)
	reuse := r.design_valid && key == r.design_key
	r.profile.design_reused = reuse
	r.design_key, r.design_valid = key, true
	if !reuse {
		render_bind_poses(r, p.poses, p.plates)
		if p.curr_snap != nil && (len(p.poses) > 0 || len(p.tiles) > 0) {
			if r.material_generation != p.curr_snap.generation || r.material_coords.srv == nil {
				srv := render_scene_buffer(r,&r.material_coords,p.curr_snap.material_coords)
				if srv != nil { r.material_generation = p.curr_snap.generation }
				r.ctx->VSSetShaderResources(5,1,&srv)
			} else { r.ctx->VSSetShaderResources(5,1,&r.material_coords.srv) }
		}
		r.ctx->ClearRenderTargetView(r.msaa_rtv, &clear_col)
		if design { r.ctx->ClearDepthStencilView(r.msaa_dsv, {.DEPTH}, 1.0, 0) }
	}

	// --- Pass 1A: 3D Orthographic Design Space (4x MSAA + GPU SSAO + Analytic Edges + Ghost Pass) ---
	if !reuse && design && rect_width(p.design_rect) >= 4 && rect_height(p.design_rect) >= 4 {
		vw := max(f32(1), rect_width(p.design_rect))
		vh := max(f32(1), rect_height(p.design_rect))
		vp := d3d11.VIEWPORT{
			TopLeftX = p.design_rect.x0,
			TopLeftY = p.design_rect.y0,
			Width    = vw,
			Height   = vh,
			MinDepth = 0.0,
			MaxDepth = 1.0,
		}
		r.ctx->RSSetViewports(1, &vp)

		r.ctx->VSSetConstantBuffers(0, 1, &r.scene_cb)
		r.ctx->PSSetConstantBuffers(0, 1, &r.scene_cb)

		zn, zf: f32 = 1.0, 4000.0
		drew_solid := false
		has_3d_selection := p.selected_face != max(u32)
		if !has_3d_selection {
			for bf in p.curr_body_flags {
				if (bf & (BODY_FLAG_SELECTED | BODY_FLAG_DIFF_ACTIVE)) != 0 && (bf & BODY_FLAG_HIDDEN) == 0 {
					has_3d_selection = true
					break
				}
			}
		}
		if p.draw_curr_3d && p.curr_snap != nil && r.mesh_index_count > 0 {
			zn, zf = render_update_scene_cb(r, p.cam, vw / vh, p.selected_face, p.hovered_face, 0, p.curr_body_flags)
			if r.score_link_count > 0 {
				srvs := [5]^d3d11.IShaderResourceView{
					r.score_parts_buf.srv, r.score_links_buf.srv, r.score_curves_buf.srv,
					r.score_cells_buf.srv, r.score_ids_buf.srv,
				}
				r.ctx->PSSetShaderResources(6, 5, &srvs[0])
			}
			r.ctx->OMSetDepthStencilState(r.ds_3d, 0)
			r.ctx->OMSetBlendState(r.bs_opaque, nil, 0xffffffff)
			render_draw_brep_meshes(r, r.mesh_vb, r.mesh_ib, r.mesh_index_count, false)
			if r.score_link_count > 0 {
				nulls: [5]^d3d11.IShaderResourceView
				r.ctx->PSSetShaderResources(6, 5, &nulls[0])
			}
			r.ctx->OMSetRenderTargets(1, &r.msaa_rtv, r.msaa_dsv)
			drew_solid = true
		}

		// GPU Screen-Space Ambient Occlusion pass (reads 4x MSAA depth buffer directly)
		if drew_solid {
			clip := rect_intersect(p.design_rect,{0,0,f32(r.width),f32(r.height)})
			render_ambient(r,p.cam,p.design_rect,clip,zn,zf)
		}

		// Analytic B-rep edges on top of AO-shaded mesh
		if p.draw_curr_3d && p.curr_snap != nil && r.edge_vert_count > 0 {
			r.ctx->OMSetDepthStencilState(r.ds_3d, 0)
			r.ctx->OMSetBlendState(r.bs_opaque, nil, 0xffffffff)
			count := r.edge_vert_count
			if p.hide_markings { count -= p.curr_snap.marking_count }
			render_draw_brep_edges(r, r.edge_vb, count, fills = p.hide_markings ? 0 : p.curr_snap.fill_count)
			if !p.hide_markings { render_draw_brep_edges(r,r.score_vb,u32(len(p.score_vertices)),fills=p.score_fill_count) }
		}

		// Git-diff previous snapshot ghost / old-only pass
		if p.draw_prev_ghost && p.prev_snap != nil && (r.prev_mesh_index_count > 0 || r.prev_edge_vert_count > 0) {
			ghost := !p.prev_solid_mode
			_, _ = render_update_scene_cb(r, p.cam, vw / vh, max(u32), max(u32), ghost ? 1 : 0, p.prev_body_flags)
			if ghost {
				r.ctx->OMSetDepthStencilState(r.ds_3d_ro, 0)
				r.ctx->OMSetBlendState(r.bs_ui_alpha, nil, 0xffffffff)
			} else {
				r.ctx->OMSetDepthStencilState(r.ds_3d, 0)
				r.ctx->OMSetBlendState(r.bs_opaque, nil, 0xffffffff)
			}
			render_draw_brep_meshes(r, r.prev_mesh_vb, r.prev_mesh_ib, r.prev_mesh_index_count, ghost)
			count := r.prev_edge_vert_count
			if p.hide_markings { count -= p.prev_snap.marking_count }
			render_draw_brep_edges(r, r.prev_edge_vb, count, fills = p.hide_markings ? 0 : p.prev_snap.fill_count)
		}

		// Union selected triangles without scene depth so overlapping faces tint only once.
		if drew_solid && has_3d_selection && r.msaa_sel_mask_srv != nil {
			_, _ = render_update_scene_cb(r, p.cam, vw / vh, p.selected_face, p.hovered_face, 3, p.curr_body_flags)
			zero_mask := [4]f32{}
			r.ctx->ClearRenderTargetView(r.msaa_sel_mask_rtv, &zero_mask)
			r.ctx->OMSetRenderTargets(1, &r.msaa_sel_mask_rtv, nil)
			r.ctx->OMSetDepthStencilState(r.ds_ui, 0)
			r.ctx->OMSetBlendState(r.bs_opaque, nil, 0xffffffff)
			render_draw_brep_meshes(r, r.mesh_vb, r.mesh_ib, r.mesh_index_count)
			r.ctx->OMSetRenderTargets(1, &r.msaa_rtv, nil)
			out_col := p.outline_color
			if out_col[3] <= 0.01 {
				out_col = {0.25, 0.61, 1.0, 1.0}
			}
			mapped_out: d3d11.MAPPED_SUBRESOURCE
			if r.ctx->Map(r.outline_cb, 0, .WRITE_DISCARD, {}, &mapped_out) >= 0 {
				ocb := cast(^Outline_Globals_CB)mapped_out.pData
				ocb^ = Outline_Globals_CB{
					vp_rect       = {p.design_rect.x0, p.design_rect.y0, vw, vh},
					outline_color = out_col,
				}
				r.ctx->Unmap(r.outline_cb, 0)
			}
			r.ctx->RSSetState(r.rs_ui)
			r.ctx->OMSetDepthStencilState(r.ds_ui, 0)
			r.ctx->OMSetBlendState(r.bs_ui_alpha, nil, 0xffffffff)
			r.ctx->IASetInputLayout(nil)
			r.ctx->IASetPrimitiveTopology(.TRIANGLELIST)
			r.ctx->VSSetShader(r.outline_vs, nil, 0)
			r.ctx->PSSetShader(r.outline_ps, nil, 0)
			r.ctx->PSSetConstantBuffers(0, 1, &r.outline_cb)
			r.ctx->PSSetShaderResources(0, 1, &r.msaa_sel_mask_srv)
			r.ctx->Draw(3, 0)

			null_srv: ^d3d11.IShaderResourceView = nil
			r.ctx->PSSetShaderResources(0, 1, &null_srv)
			r.ctx->OMSetRenderTargets(1, &r.msaa_rtv, r.msaa_dsv)
			r.ctx->VSSetConstantBuffers(0, 1, &r.scene_cb)
			r.ctx->PSSetConstantBuffers(0, 1, &r.scene_cb)
			render_draw_brep_edges(r, r.edge_vb, r.edge_vert_count-p.curr_snap.marking_count)
		}
	}

	if !reuse && rect_width(p.canvas) > 0 {
		r.ctx->OMSetRenderTargets(1,&r.msaa_rtv,r.msaa_dsv)
		set_rect :: proc(r: ^D3D11_Renderer, area: Rect) {
			vp := d3d11.VIEWPORT{TopLeftX=area.x0,TopLeftY=area.y0,Width=rect_width(area),Height=rect_height(area),MaxDepth=1}
			r.ctx->RSSetViewports(1,&vp)
		}
		mapped: d3d11.MAPPED_SUBRESOURCE
		if r.ctx->Map(r.ssao_cb,0,.WRITE_DISCARD,{},&mapped) >= 0 {
			cb := cast(^SSAO_Globals_CB)mapped.pData
			cb^ = {vp_rect={p.grid.x,p.grid.y,p.grid.z,0}}
			r.ctx->Unmap(r.ssao_cb,0)
		}
		r.ctx->PSSetConstantBuffers(0,1,&r.ssao_cb)
		set_rect(r,p.canvas)
		render_paper(r,true)
		for paper in p.paper { set_rect(r,paper); render_paper(r) }
	}
	if !reuse && len(p.tiles) > 0 {
		r.ctx->OMSetRenderTargets(1, &r.msaa_rtv, r.msaa_dsv)
		r.ctx->VSSetConstantBuffers(0, 1, &r.scene_cb)
		r.ctx->PSSetConstantBuffers(0, 1, &r.scene_cb)
		for tile in p.tiles {
			clip := rect_intersect(tile.rect,p.canvas)
			sc := d3d11.RECT{left=i32(clip.x0),top=i32(clip.y0),right=i32(clip.x1),bottom=i32(clip.y1)}
			r.ctx->RSSetScissorRects(1,&sc)
			// Clear only this illustration's depth, including overlaps with earlier artwork.
			paper := d3d11.VIEWPORT{TopLeftX=clip.x0,TopLeftY=clip.y0,Width=rect_width(clip),Height=rect_height(clip),MinDepth=1,MaxDepth=1}
			r.ctx->RSSetViewports(1,&paper)
			render_paper(r,false,true)
			w,h := rect_width(tile.rect),rect_height(tile.rect)
			vp := d3d11.VIEWPORT{TopLeftX=tile.rect.x0,TopLeftY=tile.rect.y0,Width=w,Height=h,MaxDepth=1}
			r.ctx->RSSetViewports(1,&vp)

			render_bind_poses(r,tile.poses,p.plates)
			near_z,far_z := render_update_scene_cb(r,tile.cam,w/h,max(u32),max(u32),0,tile.flags)
			r.ctx->OMSetDepthStencilState(r.ds_3d,0)
			render_draw_brep_meshes(r,r.mesh_vb,r.mesh_ib,r.mesh_index_count,false,true)
			render_ambient(r,tile.cam,tile.rect,clip,near_z,far_z,true)
			if p.curr_snap != nil {
				render_draw_brep_edges(r,r.edge_vb,r.edge_vert_count,true,p.curr_snap.fill_count)
			}
		}
	}
	full_vp := d3d11.VIEWPORT{
		TopLeftX = 0,
		TopLeftY = 0,
		Width    = f32(r.width),
		Height   = f32(r.height),
		MinDepth = 0.0,
		MaxDepth = 1.0,
	}
	r.ctx->RSSetViewports(1, &full_vp)
	// The UI is composited after resolve. When neither viewport nor guides
	// changed, the previous MSAA vector pixels are already the desired result.
	list := p.vec2d_list
	// A stationary guide should not force a redraw of the full vector layer.
	stable := p.has_vector_rect && list != nil && list.retained && list.count-list.base_count <= 64
	guides: u64
	if stable && list.count > list.base_count {
		guides = hash_bytes_simd(transmute([]u8)list.verts[list.base_count:list.count])
	}
	keep_vectors := reuse && stable && list.reuse && r.vector_pixels_valid &&
	                list.constants == r.vector_constants && guides == r.vector_guides_hash &&
	                ((p.k3 == nil || !p.k3.active) ? r.k3_last_hash == 0 : (p.k3.frame_hash != 0 && p.k3.frame_hash == r.k3_last_hash))
	r.vector_pixels_valid = stable
	if stable {
		r.vector_constants, r.vector_guides_hash = list.constants, guides
		r.k3_last_hash = (p.k3 != nil && p.k3.active) ? p.k3.frame_hash : 0
	} else {
		r.k3_last_hash = 0
	}
	if reuse && p.has_vector_rect && !keep_vectors {
		sc := d3d11.RECT{left = i32(p.vector_rect.x0), top = i32(p.vector_rect.y0), right = i32(p.vector_rect.x1), bottom = i32(p.vector_rect.y1)}
		r.ctx->RSSetState(r.rs_vec2d_scissor)
		r.ctx->RSSetScissorRects(1, &sc)
		r.ctx->OMSetDepthStencilState(r.ds_ui, 0)
		r.ctx->OMSetBlendState(r.bs_opaque, nil, 0xffffffff)
		r.ctx->IASetInputLayout(nil)
		r.ctx->IASetPrimitiveTopology(.TRIANGLELIST)
		r.ctx->VSSetShader(r.ssao_vs, nil, 0)
		r.ctx->PSSetShader(r.clear_vector_ps, nil, 0)
		r.ctx->Draw(3, 0)
	}

	stroke_count := 0
	if dl := p.ui_draw_list; dl != nil && len(dl.strokes) > 0 {
		if r.stroke_generation != dl.stroke_generation && render_reserve_quads(r,len(dl.strokes),dl.strokes) {
			r.stroke_generation = dl.stroke_generation
			r.profile.stroke_bytes += len(dl.strokes)*size_of(UI_Quad)
		}
		if r.stroke_generation == dl.stroke_generation { stroke_count = len(dl.strokes) }
		if dl.warp != nil {
			mapped: d3d11.MAPPED_SUBRESOURCE
			if r.ctx->Map(r.warp_cb,0,.WRITE_DISCARD,{},&mapped) >= 0 {
				(cast(^Warp_Constants)mapped.pData)^ = dl.warp^
				r.ctx->Unmap(r.warp_cb,0)
				r.ctx->VSSetConstantBuffers(1,1,&r.warp_cb)
			} else { stroke_count = 0 }
		}
	}
	r.profile.stroke_instances = stroke_count
	mapped_cb: d3d11.MAPPED_SUBRESOURCE
	if r.ctx->Map(r.ui_cb, 0, .WRITE_DISCARD, {}, &mapped_cb) >= 0 {
		ucb := cast(^UI_Globals_CB)mapped_cb.pData
		ucb^ = {}
		if p.vec2d_list != nil { ucb^ = p.vec2d_list.constants }
		ucb.viewport_size = {f32(r.width), f32(r.height)}
		if stroke_count > 0 {
			dl := p.ui_draw_list
			ucb.stroke_start,ucb.stroke_count = u32(dl.stroke_start),u32(stroke_count)
			ucb.projected_clip = dl.projected_clip
		}
		r.ctx->Unmap(r.ui_cb, 0)
	}

	r.profile.design_submit_ms = timer_elapsed_ms(submit)
	// --- Pass 1B: 2D Exact Vector Space (4x MSAA Antialiased Curves + Dashed Git-Diff Overlay) ---
	if !keep_vectors && p.has_vector_rect && p.vec2d_list != nil && p.vec2d_list.count > 0 {
		dl := p.vec2d_list
		v_count := dl.retained ? dl.base_count : min(dl.count, VEC2D_MAX_VERTS)
		if !render_reserve_vectors(r, v_count) { r.rebuild_pending = true; return }
		mapped_v2: d3d11.MAPPED_SUBRESOURCE
		r.vectors_valid = dl.reuse
		if !dl.reuse && r.ctx->Map(r.vec2d_vb, 0, .WRITE_DISCARD, {}, &mapped_v2) >= 0 {
			r.profile.vector_bytes += v_count*size_of(Vector_2D_Vertex)
			mem.copy(mapped_v2.pData, raw_data(p.vec2d_list.verts), v_count * size_of(Vector_2D_Vertex))
			r.ctx->Unmap(r.vec2d_vb, 0)
			r.vectors_valid = dl.retained
		}
		sc := d3d11.RECT{
			left   = i32(clamp_f32(p.vector_rect.x0, 0, f32(r.width))),
			top    = i32(clamp_f32(p.vector_rect.y0, 0, f32(r.height))),
			right  = i32(clamp_f32(p.vector_rect.x1, 0, f32(r.width))),
			bottom = i32(clamp_f32(p.vector_rect.y1, 0, f32(r.height))),
		}
		strides := [2]u32{size_of(Vector_2D_Vertex), size_of(Vector_Instance)}
		offsets: [2]u32
		// Bound expansion for pathological high-detail geometry. Short draw lists
		// and overflow use ordinary instancing with no padding.
		run_count := dl.retained ? dl.base_runs : len(dl.runs)
		if !dl.reuse {
			r.block_count = 0
			if run_count >= 256 && len(dl.instances) >= 2 {
				// Allow 8 MiB or one block per instance, whichever is larger.
				// Increase block width before falling back to individual draws.
				budget := max(262144, len(dl.instances))
				for width := u32(VECTOR_BATCH_VERTS); width <= 512; width *= 2 {
					r.block_count = 0
					for run in dl.runs[:run_count] {
						r.block_count += int((run.count+width-1)/width)*int(run.copies)
						if r.block_count > budget { break }
					}
					r.block_verts = width
					if r.block_count <= budget { break }
					r.block_count = 0
				}
			}
		}
		// Keep the two identity instances at the start for dynamic guides.
		prefix := r.block_count > 0 ? 2 : len(dl.instances)
		instance_bytes := prefix*size_of(Vector_Instance) + r.block_count*size_of(Vector_Block)
		if instance_bytes > r.instance_capacity {
			capacity := max(256*size_of(Vector_Instance), instance_bytes * 2)
			desc := d3d11.BUFFER_DESC{
				ByteWidth = u32(capacity), Usage = .DYNAMIC,
				BindFlags = {.VERTEX_BUFFER}, CPUAccessFlags = {.WRITE},
			}
			buf: ^d3d11.IBuffer
			if r.device->CreateBuffer(&desc, nil, &buf) >= 0 {
				safe_release(&r.vec2d_instances)
				r.vec2d_instances = buf
				r.instance_capacity = capacity
			}
		}
		buffers := [2]^d3d11.IBuffer{r.vec2d_vb, r.vec2d_instances}
		r.ctx->RSSetState(r.rs_vec2d_scissor)
		r.ctx->RSSetScissorRects(1, &sc)
		r.ctx->OMSetDepthStencilState(r.ds_ui, 0)
		r.ctx->OMSetBlendState(r.bs_ui_alpha, nil, 0xffffffff)
		r.ctx->IASetInputLayout(r.vec2d_layout)
		r.ctx->IASetPrimitiveTopology(.LINELIST)
		r.ctx->IASetVertexBuffers(0, 2, &buffers[0], &strides[0], &offsets[0])
		r.ctx->VSSetShader(r.vec2d_vs, nil, 0)
		r.ctx->PSSetShader(r.vec2d_ps, nil, 0)
		r.ctx->VSSetConstantBuffers(0, 1, &r.ui_cb)
		if !dl.reuse {
			if instance_bytes > r.instance_capacity || r.ctx->Map(r.vec2d_instances, 0, .WRITE_DISCARD, {}, &mapped_v2) < 0 {
				r.vectors_valid = false
				return
			}
			r.profile.vector_bytes += instance_bytes
			mem.copy(mapped_v2.pData, raw_data(dl.instances), prefix*size_of(Vector_Instance))
			if r.block_count > 0 {
				blocks := cast([^]Vector_Block)(&(cast([^]u8)mapped_v2.pData)[2*size_of(Vector_Instance)])
				at := 0
				for run in dl.runs[:run_count] {
					for j in 0 ..< run.copies {
						instance := dl.instances[run.instance+j]
						for start := u32(0); start < run.count; start += r.block_verts {
							blocks[at] = {instance, run.first+start, min(run.count-start, r.block_verts)}
							at += 1
						}
					}
				}
			}
			r.ctx->Unmap(r.vec2d_instances, 0)
		}
		if r.block_count > 0 {
			stride, offset := u32(size_of(Vector_Block)), u32(2*size_of(Vector_Instance))
			r.ctx->IASetInputLayout(r.batch_layout)
			r.ctx->IASetVertexBuffers(1, 1, &r.vec2d_instances, &stride, &offset)
			r.ctx->VSSetShader(r.batch_vs, nil, 0)
			r.ctx->VSSetShaderResources(0, 1, &r.line_words)
			r.ctx->DrawInstanced(r.block_verts, u32(r.block_count), 0, 0)
			r.profile.vector_draws = 1
			empty: ^d3d11.IShaderResourceView
			r.ctx->VSSetShaderResources(0, 1, &empty)
			r.ctx->IASetInputLayout(r.vec2d_layout)
			r.ctx->IASetVertexBuffers(1, 1, &r.vec2d_instances, &strides[1], &offsets[1])
			r.ctx->VSSetShader(r.vec2d_vs, nil, 0)
		} else {
			r.profile.vector_draws = run_count
			for run in dl.runs[:run_count] {
				r.ctx->DrawInstanced(run.count, run.copies, run.first, run.instance)
			}
		}
		if dl.retained && dl.count > v_count && r.ctx->Map(r.guide_vb, 0, .WRITE_DISCARD, {}, &mapped_v2) >= 0 {
			n := min(dl.count-v_count, 4096)
			bytes := n*size_of(Vector_2D_Vertex)
			mem.copy(mapped_v2.pData, &dl.verts[v_count], bytes)
			r.ctx->Unmap(r.guide_vb, 0)
			r.ctx->IASetVertexBuffers(0, 1, &r.guide_vb, &strides[0], &offsets[0])
			r.ctx->DrawInstanced(u32(n), 1, 0, 1)
			r.profile.vector_bytes += bytes
			r.profile.vector_draws += 1
		}
	}

	// --- Pass 1C (K3 Flavor 2): 4x MSAA GPU VS-Fan Stencil-Invert Fills + GPU Analytic Curve Strokes ---
	if !keep_vectors && p.has_vector_rect && p.k3 != nil && p.k3.active {
		render_k3_pass(r, p.vector_rect, p.k3)
	}

	r.profile.vector_submit_ms = timer_elapsed_ms(submit)-r.profile.design_submit_ms
	// Resolve 4x MSAA scene -> final 1x RGBA8 target before crisp pixel-snapped UI pass
	r.ctx->OMSetRenderTargets(0, nil, nil)
	if r.headless {
		r.ctx->ResolveSubresource(r.color_tex, 0, r.msaa_color_tex, 0, .R8G8B8A8_UNORM)
	} else if r.swapchain != nil {
		back_buf: ^d3d11.ITexture2D
		if r.swapchain->GetBuffer(0, d3d11.ITexture2D_UUID, (^rawptr)(&back_buf)) >= 0 {
			r.ctx->ResolveSubresource(back_buf, 0, r.msaa_color_tex, 0, .R8G8B8A8_UNORM)
			back_buf->Release()
		}
	}

	// --- Pass 2: Single-Draw-Call Pixel-Snapped UI Overlay ---
	r.ctx->OMSetRenderTargets(1, &r.rtv, nil)
	if p.ui_draw_list != nil && p.ui_draw_list.count+stroke_count > 0 {
		dl := p.ui_draw_list
		first := 0
		if !render_reserve_quads(r,dl.count) {
			// Preserve controls even on GPU allocation failure.
			first = dl.chrome_start
		}
		q_count := min(dl.count-first,r.ui_quad_capacity)
		mapped_q: d3d11.MAPPED_SUBRESOURCE
		if q_count > 0 && r.ctx->Map(r.ui_quad_buf, 0, .WRITE_DISCARD, {}, &mapped_q) >= 0 {
			mem.copy(mapped_q.pData, raw_data(dl.quads[first:]), q_count * size_of(UI_Quad))
			r.profile.ui_bytes = q_count*size_of(UI_Quad)
			r.ctx->Unmap(r.ui_quad_buf, 0)
		}

		r.ctx->RSSetState(r.rs_ui)
		r.ctx->OMSetDepthStencilState(r.ds_ui, 0)
		r.ctx->OMSetBlendState(r.bs_ui_alpha, nil, 0xffffffff)
		r.ctx->IASetInputLayout(nil)
		r.ctx->IASetPrimitiveTopology(.TRIANGLESTRIP)
		r.ctx->VSSetShader(r.ui_vs, nil, 0)
		r.ctx->PSSetShader(r.ui_ps, nil, 0)
		r.ctx->VSSetConstantBuffers(0, 1, &r.ui_cb)
		r.ctx->PSSetConstantBuffers(0, 1, &r.ui_cb)
		r.ctx->VSSetShaderResources(0, 1, &r.ui_quad_srv)
		r.ctx->PSSetShaderResources(0, 1, &r.ui_quad_srv)
		if r.font_srv != nil {
			r.ctx->PSSetShaderResources(1, 1, &r.font_srv)
		}
		r.ctx->PSSetSamplers(0, 1, &r.font_samp)

		r.ctx->VSSetShaderResources(2, 1, &r.stroke_srv)
		r.ctx->DrawInstanced(4, u32(q_count+stroke_count), 0, 0)

		null_srv: ^d3d11.IShaderResourceView = nil
		r.ctx->VSSetShaderResources(0, 1, &null_srv)
		r.ctx->VSSetShaderResources(2, 1, &null_srv)
		r.ctx->PSSetShaderResources(0, 1, &null_srv)
	}

	if timer != nil {
		r.ctx->End(cast(^d3d11.IAsynchronous)timer.queries[2])
		r.ctx->End(cast(^d3d11.IAsynchronous)timer.queries[0])
		timer.pending = true
	}
	r.profile.submit_ms = timer_elapsed_ms(submit)
	r.profile.present_ms = 0
	if !r.headless && r.swapchain != nil {
		wait := timer_start()
		if r.profile.frame == 1 { startup_mark("submit") }
		if hr := r.swapchain->Present(1, {}); hr < 0 {
			log_msg(.Error, "Present failed 0x%x, device status 0x%x", u32(hr), u32(r.device->GetDeviceRemovedReason()))
			r.rebuild_pending = true
		}
		if r.profile.frame == 1 { startup_mark("present") }
		r.profile.present_ms = timer_elapsed_ms(wait)
	}
}

// Exact GPU Face-ID Picking at screen pixel (px, py) (skips hidden/arranged bodies)
render_pick_face :: proc(
	r: ^D3D11_Renderer,
	snap: ^Render_Snapshot,
	cam: Orbit_Camera,
	vp_rect: Rect,
	px: i32,
	py: i32,
	body_flags: []u32 = nil,
	hover: bool = false,
	poses: []Instr_Pose_GPU = nil,
) -> (face_id: u32, hit: bool) {
	if !r.initialized || snap == nil || r.mesh_index_count == 0 {
		return max(u32), false
	}
	if px < 0 || py < 0 || u32(px) >= r.width || u32(py) >= r.height {
		return max(u32), false
	}

	if r.pick_rtv == nil && !render_create_pick_targets(r) {
		r.rebuild_pending = true
		return max(u32), false
	}
	key := Pick_Key{snap.generation, hash_bytes_simd(mem.slice_to_bytes(body_flags)) ~ hash_bytes_simd(mem.slice_to_bytes(poses)), cam, vp_rect, px, py}
	if r.pick_key == key {
		if r.pick_valid { return r.pick_id, r.pick_id != max(u32) }
		if r.pick_pending { return render_read_pick(r, hover) }
	}
	r.pick_key = key
	r.pick_valid = false

	render_pick_draw(r,snap,cam,vp_rect,px,py,body_flags,poses,r.pick_rtv,r.pick_dsv)
	r.ctx->CopyResource(r.pick_staging, r.pick_tex)
	r.pick_pending = true
	if hover { return max(u32), false }
	return render_read_pick(r, false)
}

render_pick_draw :: proc(r: ^D3D11_Renderer, snap: ^Render_Snapshot, cam: Orbit_Camera, vp_rect: Rect,
	px, py: i32, body_flags: []u32, poses: []Instr_Pose_GPU, target: ^d3d11.IRenderTargetView, depth: ^d3d11.IDepthStencilView) {
	render_upload_brep_buffers(
		r, snap, &r.uploaded_gen,
		&r.mesh_vb, &r.mesh_ib, &r.mesh_index_count,
		&r.edge_vb, &r.edge_vert_count,
	)

	vw := max(f32(1), rect_width(vp_rect))
	vh := max(f32(1), rect_height(vp_rect))
	vp := d3d11.VIEWPORT{
		// Translate the queried pixel to the origin without changing projection.
		TopLeftX = vp_rect.x0 - f32(px),
		TopLeftY = vp_rect.y0 - f32(py),
		Width    = vw,
		Height   = vh,
		MinDepth = 0.0,
		MaxDepth = 1.0,
	}

	zero_col := [4]f32{0, 0, 0, 0}
	rt := target
	r.ctx->OMSetRenderTargets(1, &rt, depth)
	r.ctx->ClearRenderTargetView(target, &zero_col)
	r.ctx->ClearDepthStencilView(depth, {.DEPTH}, 1.0, 0)
	r.ctx->RSSetViewports(1, &vp)
	// Step picking needs true surface depth without the slope bias used for edge overlays.
	r.ctx->RSSetState(len(poses) > 0 ? r.rs_edges : r.rs_mesh_biased)
	r.ctx->OMSetDepthStencilState(r.ds_3d, 0)
	r.ctx->OMSetBlendState(r.bs_opaque, nil, 0xffffffff)

	render_bind_poses(r, poses, nil)
	_, _ = render_update_scene_cb(r, cam, vw / vh, max(u32), max(u32), 0, body_flags)
	r.ctx->VSSetConstantBuffers(0, 1, &r.scene_cb)
	r.ctx->PSSetConstantBuffers(0, 1, &r.scene_cb)

	mvb := r.mesh_vb
	stride := u32(size_of(BRP0_Mesh_Vertex))
	offset := u32(0)
	r.ctx->IASetInputLayout(r.mesh_layout)
	r.ctx->IASetPrimitiveTopology(.TRIANGLELIST)
	r.ctx->IASetVertexBuffers(0, 1, &mvb, &stride, &offset)
	r.ctx->IASetIndexBuffer(r.mesh_ib, .R32_UINT, 0)
	r.ctx->VSSetShader(r.pick_vs, nil, 0)
	r.ctx->PSSetShader(r.pick_ps, nil, 0)
	r.ctx->DrawIndexed(r.mesh_index_count, 0, 0)

}

// Crossing needs only the dragged region. Containment must also detect visible pixels outside it.
render_step_box :: proc(r: ^D3D11_Renderer, p: ^Render_Scene_Params, box: Rect, crossing: bool, hits: []u8) -> bool {
	dr := p.design_rect
	area := dr
	if crossing {
		area = {max(dr.x0,box.x0),max(dr.y0,box.y0),min(dr.x1,box.x1),min(dr.y1,box.y1)}
	}
	x0,y0 := i32(math.floor(area.x0)),i32(math.floor(area.y0))
	w,h := i32(math.ceil(area.x1))-x0,i32(math.ceil(area.y1))-y0
	if w <= 0 || h <= 0 { return true }
	desc := d3d11.TEXTURE2D_DESC{Width=u32(w),Height=u32(h),MipLevels=1,ArraySize=1,
		Format=.R32_UINT,SampleDesc={Count=1},Usage=.DEFAULT,BindFlags={.RENDER_TARGET}}
	color,depth,stage: ^d3d11.ITexture2D
	rtv: ^d3d11.IRenderTargetView
	dsv: ^d3d11.IDepthStencilView
	defer {
		safe_release(&rtv)
		safe_release(&dsv)
		safe_release(&color)
		safe_release(&depth)
		safe_release(&stage)
	}
	if r.device->CreateTexture2D(&desc,nil,&color) < 0 || r.device->CreateRenderTargetView(color,nil,&rtv) < 0 { return false }
	desc.Usage,desc.BindFlags,desc.CPUAccessFlags = .STAGING,{},{.READ}
	if r.device->CreateTexture2D(&desc,nil,&stage) < 0 { return false }
	desc.Usage,desc.BindFlags,desc.CPUAccessFlags,desc.Format = .DEFAULT,{.DEPTH_STENCIL},{},.D32_FLOAT
	if r.device->CreateTexture2D(&desc,nil,&depth) < 0 || r.device->CreateDepthStencilView(depth,nil,&dsv) < 0 { return false }
	render_pick_draw(r,p.curr_snap,p.cam,dr,x0,y0,p.curr_body_flags,p.poses,rtv,dsv)
	r.ctx->OMSetRenderTargets(0,nil,nil)
	r.ctx->CopyResource(stage,color)
	mapped: d3d11.MAPPED_SUBRESOURCE
	if r.ctx->Map(stage,0,.READ,{},&mapped) < 0 { return false }
	defer r.ctx->Unmap(stage,0)
	faces := p.curr_snap.model.faces
	for y in 0..<h {
		row := cast([^]u32)(uintptr(mapped.pData) + uintptr(y)*uintptr(mapped.RowPitch))
		for x in 0..<w {
			id := row[x]
			if id == 0 || int(id) > len(faces) { continue }
			bid := faces[id-1].body_id
			if int(bid) >= len(hits) { continue }
			if rect_contains(box,{f32(x+x0)+0.5,f32(y+y0)+0.5}) {
				hits[bid] |= 1
			} else {
				hits[bid] |= 2
			}
		}
	}
	return true
}

render_read_pick :: proc(r: ^D3D11_Renderer, hover: bool) -> (u32, bool) {
	mapped: d3d11.MAPPED_SUBRESOURCE
	flags: d3d11.MAP_FLAGS
	if hover { flags = {.DO_NOT_WAIT} }
	if r.ctx->Map(r.pick_staging, 0, .READ, flags, &mapped) < 0 {
		return max(u32), false
	}
	raw_id := (cast(^u32)mapped.pData)^
	sample := cast(^[4]f32)mapped.pData
	r.pick_normal = {sample[1],sample[2],sample[3]}
	r.ctx->Unmap(r.pick_staging, 0)
	r.pick_pending = false
	r.pick_valid = true
	r.pick_id = raw_id == 0 ? max(u32) : raw_id - 1
	return r.pick_id, raw_id != 0
}

render_save_png :: proc(r: ^D3D11_Renderer, path, golden: string) -> bool {
	return render_read_image(r,path,golden,nil)
}

render_read_image :: proc(r: ^D3D11_Renderer, path, golden: string, rgb: []u8) -> bool {
	if !r.initialized || r.color_tex == nil {
		return false
	}
	sdesc := d3d11.TEXTURE2D_DESC{
		Width          = r.width,
		Height         = r.height,
		MipLevels      = 1,
		ArraySize      = 1,
		Format         = .R8G8B8A8_UNORM,
		SampleDesc     = {Count = 1, Quality = 0},
		Usage          = .STAGING,
		CPUAccessFlags = {.READ},
	}
	staging: ^d3d11.ITexture2D
	if r.device->CreateTexture2D(&sdesc, nil, &staging) < 0 { return false }
	defer staging->Release()

	r.ctx->CopyResource(staging, r.color_tex)

	mapped: d3d11.MAPPED_SUBRESOURCE
	if r.ctx->Map(staging, 0, .READ, {}, &mapped) < 0 { return false }
	defer r.ctx->Unmap(staging, 0)

	if len(rgb) != 0 {
		rgba := len(rgb) == int(r.width)*int(r.height)*4
		if !rgba && len(rgb) != int(r.width)*int(r.height)*3 { return false }
		for y in 0 ..< int(r.height) {
			row := ([^]u8)(mapped.pData)[y*int(mapped.RowPitch):y*int(mapped.RowPitch)+int(r.width)*4]
			if rgba { copy(rgb[y*len(row):],row); continue }
			for x in 0 ..< int(r.width) {
				i := (y*int(r.width)+x)*3
				rgb[i],rgb[i+1],rgb[i+2] = row[4*x],row[4*x+1],row[4*x+2]
			}
		}
		return true
	}
	cpath := strings.clone_to_cstring(path, context.temp_allocator)
	res := stbi.write_png(cpath, c.int(r.width), c.int(r.height), 4, mapped.pData, c.int(mapped.RowPitch))
	if res == 0 { return false }
	if len(golden) == 0 { return true }
	data, err := os.read_entire_file(golden, context.temp_allocator)
	if err != nil || len(data) == 0 { return false }
	w, h, channels: c.int
	expected := stbi.load_from_memory(raw_data(data), c.int(len(data)), &w, &h, &channels, 4)
	if expected == nil { return false }
	defer stbi.image_free(expected)
	if w != c.int(r.width) || h != c.int(r.height) { return false }
	actual := cast([^]u8)mapped.pData
	changed := 0
	for y in 0 ..< int(h) {
		for x in 0 ..< int(w) {
			for channel in 0 ..< 3 {
				a := int(actual[y*int(mapped.RowPitch) + x*4 + channel])
				b := int(expected[(y*int(w) + x)*4 + channel])
				if abs(a-b) > 20 { changed += 1; break }
			}
		}
	}
	// Allow small rasterization differences between adapters.
	if changed > int(w)*int(h)/500 {
		log_msg(.Error, "%s differs from %s at %d pixels", path, golden, changed)
		return false
	}
	return true
}

// --- Phase 4 (K3 Flavor 2): GPU VS-Fan + Hardware Stencil-Invert + GPU Analytic Strokes ---

render_init_k3 :: proc(r: ^D3D11_Renderer) -> bool {
	if r.k3_initialized { return true }
	if r.device == nil { return false }

	k3_fill_vs_blob :: #load("../.build/shaders/k3_fill_vs.cso")
	if r.device->CreateVertexShader(raw_data(k3_fill_vs_blob), len(k3_fill_vs_blob), nil, &r.k3_fill_vs) < 0 { return false }
	k3_cover_vs_blob :: #load("../.build/shaders/k3_cover_vs.cso")
	if r.device->CreateVertexShader(raw_data(k3_cover_vs_blob), len(k3_cover_vs_blob), nil, &r.k3_cover_vs) < 0 { return false }
	k3_cover_ps_blob :: #load("../.build/shaders/k3_cover_ps.cso")
	if r.device->CreatePixelShader(raw_data(k3_cover_ps_blob), len(k3_cover_ps_blob), nil, &r.k3_cover_ps) < 0 { return false }
	k3_stroke_vs_blob :: #load("../.build/shaders/k3_stroke_vs.cso")
	if r.device->CreateVertexShader(raw_data(k3_stroke_vs_blob), len(k3_stroke_vs_blob), nil, &r.k3_stroke_vs) < 0 { return false }
	k3_stroke_ps_blob :: #load("../.build/shaders/k3_stroke_ps.cso")
	if r.device->CreatePixelShader(raw_data(k3_stroke_ps_blob), len(k3_stroke_ps_blob), nil, &r.k3_stroke_ps) < 0 { return false }

	cb_desc := d3d11.BUFFER_DESC{
		ByteWidth      = size_of(K3_Globals_CB),
		Usage          = .DYNAMIC,
		BindFlags      = {.CONSTANT_BUFFER},
		CPUAccessFlags = {.WRITE},
	}
	if r.device->CreateBuffer(&cb_desc, nil, &r.k3_cb) < 0 { return false }

	bs_none := d3d11.BLEND_DESC{}
	bs_none.RenderTarget[0].RenderTargetWriteMask = 0
	if r.device->CreateBlendState(&bs_none, &r.k3_bs_no_color) < 0 { return false }

	make_stencil_ds :: proc(
		dev: ^d3d11.IDevice,
		read_mask, write_mask: u8,
		func: d3d11.COMPARISON_FUNC,
		pass_op, fail_op: d3d11.STENCIL_OP,
		out: ^^d3d11.IDepthStencilState,
	) -> bool {
		op := d3d11.DEPTH_STENCILOP_DESC{
			StencilFailOp      = fail_op,
			StencilDepthFailOp = .KEEP,
			StencilPassOp      = pass_op,
			StencilFunc        = func,
		}
		desc := d3d11.DEPTH_STENCIL_DESC{
			DepthEnable      = false,
			DepthWriteMask   = .ZERO,
			DepthFunc        = .ALWAYS,
			StencilEnable    = true,
			StencilReadMask  = read_mask,
			StencilWriteMask = write_mask,
			FrontFace        = op,
			BackFace         = op,
		}
		return dev->CreateDepthStencilState(&desc, out) >= 0
	}

	if !make_stencil_ds(r.device, 0xFF, 0x01, .ALWAYS, .INVERT, .KEEP, &r.k3_ds_invert_bit0) { return false }
	if !make_stencil_ds(r.device, 0xFF, 0x02, .ALWAYS, .INVERT, .KEEP, &r.k3_ds_invert_bit1) { return false }
	if !make_stencil_ds(r.device, 0x01, 0x01, .EQUAL, .ZERO, .KEEP, &r.k3_ds_cover_bit0) { return false }
	if !make_stencil_ds(r.device, 0x03, 0x01, .EQUAL, .ZERO, .ZERO, &r.k3_ds_cover_masked) { return false }
	if !make_stencil_ds(r.device, 0x02, 0x02, .EQUAL, .ZERO, .KEEP, &r.k3_ds_clear_bit1) { return false }

	r.k3_initialized = true
	return true
}

render_ensure_k3_stencil :: proc(r: ^D3D11_Renderer) -> bool {
	if r.k3_dsv != nil { return true }
	if r.device == nil || r.width == 0 || r.height == 0 { return false }
	desc := d3d11.TEXTURE2D_DESC{
		Width      = r.width,
		Height     = r.height,
		MipLevels  = 1,
		ArraySize  = 1,
		Format     = .D24_UNORM_S8_UINT,
		SampleDesc = {Count = MSAA_SAMPLE_COUNT, Quality = 0},
		Usage      = .DEFAULT,
		BindFlags  = {.DEPTH_STENCIL},
	}
	if r.device->CreateTexture2D(&desc, nil, &r.k3_stencil_tex) < 0 { return false }
	dsv_desc := d3d11.DEPTH_STENCIL_VIEW_DESC{
		Format        = .D24_UNORM_S8_UINT,
		ViewDimension = .TEXTURE2DMS,
	}
	if r.device->CreateDepthStencilView(r.k3_stencil_tex, &dsv_desc, &r.k3_dsv) < 0 {
		safe_release(&r.k3_stencil_tex)
		return false
	}
	return true
}

render_reserve_k3_buf :: proc(
	r: ^D3D11_Renderer,
	needed: int,
	buf: ^^d3d11.IBuffer,
	srv: ^^d3d11.IShaderResourceView,
	cap: ^int,
) -> bool {
	if needed <= cap^ && buf^ != nil && srv^ != nil { return true }
	if needed <= 0 || needed > (1 << 23) { return false }
	count := min(1 << 23, max(needed, max(256, cap^ * 2)))
	bdesc := d3d11.BUFFER_DESC{
		ByteWidth           = u32(count * size_of(K3_Curve_GPU)),
		Usage               = .DYNAMIC,
		BindFlags           = {.SHADER_RESOURCE},
		CPUAccessFlags      = {.WRITE},
		MiscFlags           = {.BUFFER_STRUCTURED},
		StructureByteStride = size_of(K3_Curve_GPU),
	}
	nbuf: ^d3d11.IBuffer
	if r.device->CreateBuffer(&bdesc, nil, &nbuf) < 0 { return false }
	sdesc := d3d11.SHADER_RESOURCE_VIEW_DESC{Format = .UNKNOWN, ViewDimension = .BUFFER}
	sdesc.Buffer.NumElements = u32(count)
	nsrv: ^d3d11.IShaderResourceView
	if r.device->CreateShaderResourceView(nbuf, &sdesc, &nsrv) < 0 {
		nbuf->Release()
		return false
	}
	safe_release(srv)
	safe_release(buf)
	buf^ = nbuf
	srv^ = nsrv
	cap^ = count
	return true
}

render_k3_write_cb :: proc(r: ^D3D11_Renderer, cb: ^K3_Globals_CB) {
	mapped: d3d11.MAPPED_SUBRESOURCE
	if r.ctx->Map(r.k3_cb, 0, .WRITE_DISCARD, {}, &mapped) >= 0 {
		(cast(^K3_Globals_CB)mapped.pData)^ = cb^
		r.ctx->Unmap(r.k3_cb, 0)
	}
}

k3_unpack_color_f4 :: proc(c: u32) -> [4]f32 {
	return {
		f32(c & 0xFF) / 255.0,
		f32((c >> 8) & 0xFF) / 255.0,
		f32((c >> 16) & 0xFF) / 255.0,
		f32((c >> 24) & 0xFF) / 255.0,
	}
}

render_k3_pass :: proc(r: ^D3D11_Renderer, vr: Rect, k3: ^K3_Frame_List) {
	has_fills := len(k3.fill_batches) > 0 && len(k3.fill_curves) > 0
	total_strokes := len(k3.stroke_lines) + len(k3.stroke_curves)
	has_strokes := k3.has_strokes && total_strokes > 0
	has_tint := k3.edit_tint_color != 0
	if !has_fills && !has_strokes && !has_tint { return }
	if !render_init_k3(r) { return }

	sc := d3d11.RECT{
		left   = i32(clamp_f32(vr.x0, 0, f32(r.width))),
		top    = i32(clamp_f32(vr.y0, 0, f32(r.height))),
		right  = i32(clamp_f32(vr.x1, 0, f32(r.width))),
		bottom = i32(clamp_f32(vr.y1, 0, f32(r.height))),
	}
	r.ctx->RSSetState(r.rs_vec2d_scissor)
	r.ctx->RSSetScissorRects(1, &sc)
	r.ctx->IASetInputLayout(nil)
	r.ctx->VSSetConstantBuffers(0, 1, &r.k3_cb)
	r.ctx->PSSetConstantBuffers(0, 1, &r.k3_cb)

	// Pass 1C-Fill: 4x MSAA VS-Fan + Hardware Stencil-Invert
	if has_fills && render_ensure_k3_stencil(r) && render_reserve_k3_buf(r, len(k3.fill_curves), &r.k3_fill_buf, &r.k3_fill_srv, &r.k3_fill_cap) {
		mapped: d3d11.MAPPED_SUBRESOURCE
		if r.ctx->Map(r.k3_fill_buf, 0, .WRITE_DISCARD, {}, &mapped) >= 0 {
			bytes := len(k3.fill_curves) * size_of(K3_Curve_GPU)
			mem.copy(mapped.pData, raw_data(k3.fill_curves), bytes)
			r.ctx->Unmap(r.k3_fill_buf, 0)
			r.profile.vector_bytes += bytes
		}
		r.ctx->OMSetRenderTargets(1, &r.msaa_rtv, r.k3_dsv)
		r.ctx->ClearDepthStencilView(r.k3_dsv, {.STENCIL}, 1.0, 0)
		r.ctx->VSSetShaderResources(0, 1, &r.k3_fill_srv)

		fcb := k3.cb
		fcb.viewport_size = {f32(r.width), f32(r.height)}
		fcb.screen_origin = k3.fill_screen_origin
		fcb.clip_rect = {vr.x0, vr.y0, vr.x1, vr.y1}
		fcb.preview_mode = 0
		if fcb.dim_alpha <= 0 { fcb.dim_alpha = 1.0 }

		draw_fan :: proc(r: ^D3D11_Renderer, fcb: ^K3_Globals_CB, b: K3_Fill_Batch) {
			if b.line_count > 0 {
				fcb.first_curve = b.line_first
				fcb.step_count = 1
				render_k3_write_cb(r, fcb)
				r.ctx->DrawInstanced(3, b.line_count, 0, 0)
				r.profile.vector_draws += 1
			}
			if b.curve_count > 0 {
				fcb.first_curve = b.curve_first
				fcb.step_count = K3_CURVE_STEPS
				render_k3_write_cb(r, fcb)
				r.ctx->DrawInstanced(3 * K3_CURVE_STEPS, b.curve_count, 0, 0)
				r.profile.vector_draws += 1
			}
		}

		draw_cover :: proc(r: ^D3D11_Renderer, fcb: ^K3_Globals_CB, cover: Rect, color: u32) {
			fcb.cover_rect = {cover.x0, cover.y0, cover.x1, cover.y1}
			col := k3_unpack_color_f4(color)
			col.w *= fcb.dim_alpha
			fcb.fill_color = col
			render_k3_write_cb(r, fcb)
			r.ctx->IASetPrimitiveTopology(.TRIANGLESTRIP)
			r.ctx->VSSetShader(r.k3_cover_vs, nil, 0)
			r.ctx->PSSetShader(r.k3_cover_ps, nil, 0)
			r.ctx->Draw(4, 0)
			r.profile.vector_draws += 1
		}

		for b in k3.fill_batches {
			if b.line_count == 0 && b.curve_count == 0 { continue }
			if b.mask_idx < 0 || int(b.mask_idx) >= len(k3.fill_batches) {
				// Unmasked even-odd fill using stencil bit 0
				r.ctx->OMSetBlendState(r.k3_bs_no_color, nil, 0xffffffff)
				r.ctx->OMSetDepthStencilState(r.k3_ds_invert_bit0, 0)
				r.ctx->IASetPrimitiveTopology(.TRIANGLELIST)
				r.ctx->VSSetShader(r.k3_fill_vs, nil, 0)
				r.ctx->PSSetShader(nil, nil, 0)
				draw_fan(r, &fcb, b)

				r.ctx->OMSetBlendState(r.bs_ui_alpha, nil, 0xffffffff)
				r.ctx->OMSetDepthStencilState(r.k3_ds_cover_bit0, 1)
				draw_cover(r, &fcb, b.cover_rect, b.color)
			} else {
				// Masked even-odd fill: mask silhouette -> bit 1, fill -> bit 0, shade (bit0 & bit1) + clear bit 0, clear bit 1
				mask := k3.fill_batches[b.mask_idx]
				r.ctx->OMSetBlendState(r.k3_bs_no_color, nil, 0xffffffff)
				r.ctx->OMSetDepthStencilState(r.k3_ds_invert_bit1, 0)
				r.ctx->IASetPrimitiveTopology(.TRIANGLELIST)
				r.ctx->VSSetShader(r.k3_fill_vs, nil, 0)
				r.ctx->PSSetShader(nil, nil, 0)
				draw_fan(r, &fcb, mask)

				r.ctx->OMSetDepthStencilState(r.k3_ds_invert_bit0, 0)
				draw_fan(r, &fcb, b)

				r.ctx->OMSetBlendState(r.bs_ui_alpha, nil, 0xffffffff)
				r.ctx->OMSetDepthStencilState(r.k3_ds_cover_masked, 3)
				draw_cover(r, &fcb, b.cover_rect, b.color)

				r.ctx->OMSetBlendState(r.k3_bs_no_color, nil, 0xffffffff)
				r.ctx->OMSetDepthStencilState(r.k3_ds_clear_bit1, 2)
				draw_cover(r, &fcb, mask.cover_rect, 0)
			}
		}
		r.ctx->OMSetRenderTargets(1, &r.msaa_rtv, nil)
	}

	// Pass 1C-Edit-Tint: Dim background parts & fills behind active Edit-mode artwork strokes
	if has_tint {
		r.ctx->OMSetRenderTargets(1, &r.msaa_rtv, nil)
		r.ctx->OMSetDepthStencilState(r.ds_ui, 0)
		r.ctx->OMSetBlendState(r.bs_ui_alpha, nil, 0xffffffff)
		tcb := K3_Globals_CB{
			viewport_size = {f32(r.width), f32(r.height)},
			clip_rect     = {vr.x0, vr.y0, vr.x1, vr.y1},
			cover_rect    = {vr.x0, vr.y0, vr.x1, vr.y1},
			fill_color    = k3_unpack_color_f4(k3.edit_tint_color),
		}
		render_k3_write_cb(r, &tcb)
		r.ctx->IASetPrimitiveTopology(.TRIANGLESTRIP)
		r.ctx->VSSetShader(r.k3_cover_vs, nil, 0)
		r.ctx->PSSetShader(r.k3_cover_ps, nil, 0)
		r.ctx->Draw(4, 0)
		r.profile.vector_draws += 1
	}

	// Pass 1C-Strokes: Retained 4x MSAA GPU Analytic Curve Strokes
	if has_strokes && render_reserve_k3_buf(r, total_strokes, &r.k3_stroke_buf, &r.k3_stroke_srv, &r.k3_stroke_cap) {
		if r.k3_stroke_gen != k3.stroke_gen {
			mapped: d3d11.MAPPED_SUBRESOURCE
			if r.ctx->Map(r.k3_stroke_buf, 0, .WRITE_DISCARD, {}, &mapped) >= 0 {
				dst := cast([^]K3_Curve_GPU)mapped.pData
				n_lines := len(k3.stroke_lines)
				if n_lines > 0 {
					mem.copy(dst, raw_data(k3.stroke_lines), n_lines * size_of(K3_Curve_GPU))
				}
				if len(k3.stroke_curves) > 0 {
					mem.copy(&dst[n_lines], raw_data(k3.stroke_curves), len(k3.stroke_curves) * size_of(K3_Curve_GPU))
				}
				r.ctx->Unmap(r.k3_stroke_buf, 0)
				r.k3_stroke_gen = k3.stroke_gen
				r.profile.stroke_bytes += total_strokes * size_of(K3_Curve_GPU)
			}
		}

		r.ctx->OMSetRenderTargets(1, &r.msaa_rtv, nil)
		r.ctx->OMSetDepthStencilState(r.ds_ui, 0)
		r.ctx->OMSetBlendState(r.bs_ui_alpha, nil, 0xffffffff)
		r.ctx->IASetPrimitiveTopology(.TRIANGLELIST)
		r.ctx->VSSetShader(r.k3_stroke_vs, nil, 0)
		r.ctx->PSSetShader(r.k3_stroke_ps, nil, 0)
		r.ctx->VSSetShaderResources(0, 1, &r.k3_stroke_srv)

		scb := k3.cb
		scb.viewport_size = {f32(r.width), f32(r.height)}
		scb.clip_rect = {vr.x0, vr.y0, vr.x1, vr.y1}
		if len(k3.stroke_lines) > 0 {
			scb.first_curve = 0
			scb.step_count = 1
			render_k3_write_cb(r, &scb)
			r.ctx->DrawInstanced(6, u32(len(k3.stroke_lines)), 0, 0)
			r.profile.vector_draws += 1
			r.profile.stroke_instances += len(k3.stroke_lines)
		}
		if len(k3.stroke_curves) > 0 {
			scb.first_curve = u32(len(k3.stroke_lines))
			scb.step_count = K3_CURVE_STEPS
			render_k3_write_cb(r, &scb)
			r.ctx->DrawInstanced(6 * K3_CURVE_STEPS, u32(len(k3.stroke_curves)), 0, 0)
			r.profile.vector_draws += 1
			r.profile.stroke_instances += len(k3.stroke_curves)
		}
	}

	null_srv: ^d3d11.IShaderResourceView = nil
	r.ctx->VSSetShaderResources(0, 1, &null_srv)
}
