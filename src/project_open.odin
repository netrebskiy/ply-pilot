package main

import "base:intrinsics"
import "base:runtime"
import "core:mem"
import "core:mem/virtual"
import "core:strings"
import "core:slice"
import "core:math"

// Registry entries own the mapping. The registry moves as a whole and
// pruning is suspended while any job borrows its contents.
Project_Source :: struct {
	view: Project_View,
	refs: int,
}

Project_Preview :: struct {
	arena: virtual.Arena,
	snap: Render_Snapshot,
	scene: Render_Scene_Params,
	studio: Studio_Kind,
	panels: ^Panel_Tree,
	view: Instr_View,
	camera: Orbit_Camera,
	navigated: bool,
	selection: []bool,
}

project_open_active :: proc(st: ^Async_Load_State,path: string) -> BRP0_Load_Error {
	st.mapping = project_map(path)
	raw := st.mapping.data
	if len(raw) < 8 { return .Buffer_Too_Small }
	if (^u32)(raw_data(raw))^ != PLYP_MAGIC { return .Bad_Magic }
	ver := (^u32)(&raw[4])^
	if ver == PLYP_VERSION_V1 {
		project_unmap(st.mapping)
		st.mapping = {}
		res,err := project_read(path,&st.result_vs,&st.result_versions,st.allocator)
		if err != .None { return err }
		st.result_meta,st.owned_blobs,st.result_curr_blob_id = res.meta,res.blobs,res.curr_blob_id
		if len(res.blobs) > 0 {
			b := res.blobs[0]
			st.result_snap,err = snapshot_alloc_raw_only(b.bytes,st.generation,b.label,st.allocator,true)
		}
		return err
	}
	failure := BRP0_Load_Error.Invalid_Project_Data
	res: PLYP_Unpack_Result
	h,ok := project_directory(raw,ver,&res,&failure)
	if !ok { return failure }
	st.result_layout,st.result_studios,st.result_curr_blob_id = res.layout,res.studios,h.curr_blob_id
	blobs := make([dynamic]BRep_Blob_Entry,context.temp_allocator)
	if !plyp2_blob_views(raw,h,&blobs) { return .Invalid_Model_Table }
	if h.curr_blob_id == 0 { return .None }
	// The full decoder checks the rest of the table before commit.
	active: ^BRep_Blob_Entry
	for &b in blobs {
		if b.id != h.curr_blob_id { continue }
		if active != nil { return .Invalid_Model_Table }
		active = &b
	}
	if active == nil { return .Invalid_Model_Table }
	if hash_bytes_simd(active.bytes) != active.hash { return .Model_Checksum_Mismatch }
	st.result_snap,failure = snapshot_alloc_raw_only(active.bytes,st.generation,active.label,st.allocator,true)
	return failure
}

// Read-only columns used only during preview preparation.
project_view_column :: proc(r: ^Bin_Reader,dst: ^[dynamic]$T,n: u32) -> bool {
	values: []T
	if !bin_read_view(r,&values,int(n)) { return false }
	dst^ = transmute([dynamic]T)runtime.Raw_Dynamic_Array{data=raw_data(values),len=len(values),cap=len(values)}
	return true
}

project_preview_model :: proc(st: ^Async_Load_State) -> (preview: ^Project_Preview) {
	if intrinsics.atomic_load(&st.cancelled) { return }
	raw := st.mapping.data
	h := (^PLYP2_Header)(raw_data(raw))
	scene := Bin_Reader{data=raw[h.scene_offset:][:h.scene_size]}
	header,ok := bin_read_val(&scene,PLYP2_Scene_Hdr)
	if !ok || .Has_Hidden not_in header.meta.flags { return }
	// Old inset conversion interns frame styles. Leave those manuals to the
	// owned string pool in project_prepare_baseline, never the mapped columns.
	if header.meta.external_masks != 0 {
		rec: Instr_Record
		mem.copy(&rec,&header.meta.selected_bits[8],size_of(rec))
		if rec.magic != 0 && rec.objects != 0 && rec.finalized & 9 != 9 { return }
	}
	r := Bin_Reader{data=raw[h.string_pool_offset:][:h.string_pool_size]}
	info,valid := bin_read_val(&r,PLYP2_String_Pool_Hdr)
	if !valid { return }
	bin_read_align8(&r)
	sp: String_Pool
	if !project_view_column(&r,&sp.hashes,info.str_count) ||
	   !project_view_column(&r,&sp.offsets,info.str_count) ||
	   !project_view_column(&r,&sp.lengths,info.str_count) ||
	   !project_view_column(&r,&sp.bytes,info.bytes_len) { return }
	marks := make([]bool,len(sp.hashes),context.temp_allocator)
	empty: Version_Store
	if !project_trace_pool(&sp,&empty,header.meta,nil,nil,marks) { return }
	for used,i in marks {
		if !used { continue }
		data := str_pool_get(&sp,u32(i+1))
		if len(data) == 0 || hash_bytes_simd(transmute([]u8)data) != sp.hashes[i] { return }
	}
	p := new(Project_Preview,st.allocator)
	if arena_init(&p.arena) != .None { free(p,st.allocator); return }
	alloc := arena_allocator(&p.arena)
	snap := st.result_snap
	// Analysis and tessellation write only to the final snapshot.
	p.snap = {generation=st.generation,model=snap.model,body_fit=snap.body_fit,
	          fit_bounds=snap.fit_bounds,full_bounds=snap.full_bounds}
	p.studio = st.result_studios.active
	p.panels = new(Panel_Tree,alloc)
	layout := p.studio == .Instructions ? &st.result_studios.instructions : &st.result_layout
	if !plyp_restore_layout(layout,p.panels) { panel_tree_init_default(p.panels,p.studio) }
	a := new(App_State,context.temp_allocator)
	a.allocator,a.snapshot,a.panels,a.studio = st.allocator,&p.snap,p.panels,p.studio
	a.vector_space.str_pool = sp
	a.preview_plywood = true
	a.hovered_body,a.hovered_face = max(u32),max(u32)
	instr_init(a)
	app_resize_body_state(a,&p.snap)
	defer delete(a.body_state,st.allocator)
	app_apply_version_meta(a,header.meta)
	instr_prepare(a,&p.snap)
	p.selection = slice.clone(a.selected_parts,alloc)
	p.camera = a.camera
	if p.studio == .Instructions {
		p.view = instr_work_view(a)
		p.camera = p.view.camera
	}
	p.scene = {curr_snap=&p.snap,draw_curr_3d=true,selected_face=a.selected_face,hovered_face=max(u32),
	           outline_color={0.42,0.70,1,1}}
	context.temp_allocator = alloc
	view_prepare(a,&p.scene)
	plates := make([]Instr_Plate_GPU,len(p.scene.plates),alloc)
	copy(plates,p.scene.plates)
	p.scene.plates,p.scene.plate_key = plates,st.generation+1
	st.result_instr = a.instr
	return p
}

project_wake :: proc() {
	if ctx := lane_ctx(); ctx != nil && ctx.pool != nil && ctx.pool.wake_ui_proc != nil {
		ctx.pool.wake_ui_proc(ctx.pool.wake_ui_ctx)
	}
}

project_open_document :: proc(st: ^Async_Load_State) -> BRP0_Load_Error {
	failure := BRP0_Load_Error.Invalid_Project_Data
	res,ok := plyp_parse_and_unpack(st.mapping.data,&st.result_vs,&st.result_versions,st.allocator,&failure)
	if !ok { return failure }
	st.result_meta,st.owned_blobs = res.meta,res.blobs
	if len(res.blobs) > 0 {
		source := new(Project_Source,st.allocator)
		source^ = {st.mapping,len(res.blobs)}
		st.mapping = {}
		for &b in st.owned_blobs { b.source = source }
		// Legacy model sections may lack the alignment needed by BRP0.
		for &b in st.owned_blobs {
			if uintptr(raw_data(b.bytes))%8 == 0 { continue }
			data,err := mem.alloc_bytes(len(b.bytes),8,st.allocator)
			if err != nil { return .Buffer_Too_Small }
			copy(data,b.bytes)
			b.bytes,b.label,b.source = data,strings.clone(b.label,st.allocator),nil
			source.refs -= 1
		}
		if source.refs == 0 { project_unmap(source.view); free(source,st.allocator) }
	}
	return .None
}

project_open_finish :: proc(st: ^Async_Load_State) {
	intrinsics.atomic_store_explicit(&st.arrange_ready,true,.Release)
	project_wake()
	for b in st.owned_blobs {
		if intrinsics.atomic_load(&st.cancelled) { return }
		if b.id == st.result_curr_blob_id { continue }
		if hash_bytes_simd(b.bytes) != b.hash {
			st.result_ok,st.result_err = false,.Model_Checksum_Mismatch
			return
		}
		if _,err := brep_load_from_bytes(b.bytes); err != .None {
			st.result_ok,st.result_err = false,err
			return
		}
	}
}


project_cancel_open :: proc(app: ^App_State,path := "") {
	st := &app.async_load
	delete(st.replacement,app.allocator)
	st.replacement = strings.clone(path,app.allocator)
	intrinsics.atomic_store(&st.cancelled,true)
	app.needs_redraw = true
}

// Only the frame thread changes navigation. The worker retains ownership
// of every preview allocation until completion is consumed on this thread.
project_loading_frame :: proc(app: ^App_State,input: UI_Input) {
	st := &app.async_load
	p := intrinsics.atomic_load_explicit(&st.preview,.Acquire)
	if intrinsics.atomic_load(&st.cancelled) { p = nil }
	st.preview_visible = p != nil
	panels,studio := app.panels,app.studio
	defer { app.panels,app.studio = panels,studio }
	if p != nil { app.panels,app.studio = p.panels,p.studio }
	// Once the worker has released the prepared workspace it only visits
	// historical blobs. Let the ordinary vector emitter use its picking index.
	st.vector_visible = app.studio == .Arrange && intrinsics.atomic_load_explicit(&st.arrange_ready,.Acquire) &&
	                    !intrinsics.atomic_load(&st.cancelled)
	old_selection,old_slot := app.selected_parts,app.slot_mode
	if st.vector_visible {
		app.selected_parts,app.slot_mode = nil,false
		if p != nil { app.selected_parts = p.selection }
		app.vector_space,st.result_vs = st.result_vs,app.vector_space
		app.vector_cache,st.result_cache = st.result_cache,app.vector_cache
		if app.ui.has_vector_rect && rect_contains(app.ui.vector_rect,input.mouse_pos) {
			vs := &app.vector_space
			r := app.ui.vector_rect
			pan := input.mouse_middle ? input.mouse_delta : Vec2{}
			canvas_navigate(&vs.pan_mm,&vs.zoom,pan,input.mouse_wheel,input.mouse_pos-Vec2{r.x0+28,r.y0+28})
			st.result_meta.pan_mm,st.result_meta.zoom = vs.pan_mm,vs.zoom
		}
	}
	defer if st.vector_visible {
		st.vector_visible = false
		app.selected_parts,app.slot_mode = old_selection,old_slot
		app.vector_space,st.result_vs = st.result_vs,app.vector_space
		app.vector_cache,st.result_cache = st.result_cache,app.vector_cache
	}
	frame := UI_Input{viewport_w=input.viewport_w,viewport_h=input.viewport_h,dt=input.dt,mouse_pos=input.mouse_pos}
	if input.mouse_pos.y < app.ui.titlebar_h {
		frame.mouse_left,frame.mouse_left_dn,frame.mouse_left_up = input.mouse_left,input.mouse_left_dn,input.mouse_left_up
	}
	dl := Vector_2D_Draw_List{verts=app_vector_vertices(app)}
	k3_frame_begin(&app.k3,app.allocator)
	app_build_ui(app,frame,&dl,true)
	clear(&app.cmd_queue)
	rp: Render_Scene_Params
	if p != nil && app.ui.has_design_rect {
		r := app.ui.design_rect
		if rect_contains(r,input.mouse_pos) && !input.focus_lost {
			d := input.mouse_delta
			if input.mouse_right && d != {} {
				camera_free_orbit(&p.camera,-d.x*0.008,d.y*0.008,0)
				p.navigated = true
			}
			if input.mouse_wheel != 0 {
				p.camera.distance = clamp_f32(p.camera.distance*math.pow(f32(0.88),input.mouse_wheel),1,50000)
				p.navigated = true
			}
		}
		project_gpu_install(&app.renderer,&st.gpu,st.generation,false)
		rp = p.scene
		rp.design_rect,rp.has_design_rect,rp.cam = r,true,p.camera
		if p.studio == .Instructions {
			v := p.view
			v.camera = p.camera
			rp.cam = instr_viewport_camera(v,r)
		}
	}
	rp.vector_rect,rp.has_vector_rect = app.ui.vector_rect,app.ui.has_vector_rect
	if rp.has_vector_rect { rp.grid = vector_grid(&app.vector_space,rp.vector_rect) }
	rp.ui_draw_list,rp.vec2d_list,rp.k3 = &app.ui.draw_list,&dl,&app.k3
	if app.renderer.initialized { render_draw_frame(&app.renderer,&rp) }
}
