package main

import "core:fmt"
import "core:mem"
import "core:os"
import "core:sys/windows"

DEV_RELOAD :: #config(DEV_RELOAD,false)

// Only the private sidecar is tied to this revision. The adjacent .plyp is
// independently readable even when another build cannot restore the UI.
DEV_SESSION_VERSION :: u64(0x5050595300000002)
Dev_Session :: struct {
	version: u64,
	window: windows.WINDOWPLACEMENT,
	path: [260]u8,
	path_len: int,
	port: u16,
	studio: Studio_Kind,
	camera,preview_camera: Orbit_Camera,
	preview_view: u64,
	active_step: u32,
	dirty,helpers_hidden,wrapped,step_scope,manual_scope: bool,
	pan,saved_pan: Vec2_f64,
	zoom,saved_zoom: f32,
	anchor: int,
	steps,objects,items,curves,parts,versions,selection: int,
}

dev_session_path :: proc(token: u64) -> string {
	dir,_ := os.get_executable_directory(context.temp_allocator)
	return fmt.tprintf("%s/dev-sessions/%d.plyp",dir,token)
}

dev_capture_session :: proc(a: ^App_State,window: windows.WINDOWPLACEMENT) -> Dev_Session {
	d,b := &a.instr,&a.instr.board
	path: [260]u8
	copy(path[:],a.project_path[:a.project_path_len])
	return {
		version=DEV_SESSION_VERSION,window=window,path=path,path_len=a.project_path_len,
		studio=a.studio,camera=a.camera,preview_camera=d.preview_camera,preview_view=d.preview_view,
		active_step=len(d.views)>0 ? d.views[d.active].id : 0,
		port=a.server.port,dirty=app_project_is_dirty(a),helpers_hidden=a.hide_canvas_helpers,
		pan=b.pan,zoom=b.zoom,saved_pan=b.saved_pan,saved_zoom=b.saved_zoom,wrapped=b.wrapped,
		step_scope=d.step_scope,manual_scope=d.manual_scope,anchor=d.anchor,
		steps=len(d.views),objects=len(d.objects),items=len(a.vector_space.items),
		curves=len(a.vector_space.curves),parts=len(a.selected_parts),versions=len(a.versions.ids),selection=len(d.selected),
	}
}

// During this I/O job the old session is frozen at a frame boundary.
// No manual save, history entry, project path or recent-file preference changes.
dev_write_session :: proc(a: ^App_State,h: Dev_Session,path: string) -> bool {
	alloc := context.temp_allocator
	vs := &a.vector_space
	contour_table_sync(vs)
	blobs := make([dynamic]BRep_Blob_Entry,alloc)
	for b in a.brep_blobs {
		if len(b.bytes)>0 && (b.id==a.curr_blob_id || version_store_uses_blob(&a.versions,b.id)) { append(&blobs,b) }
	}
	input := PLYP2_Serialize_Input{
		layout=plyp_pack_layout(&a.studio_panels[.Arrange]),studios=studio_pack(a),
		meta=app_capture_version_meta(a),str_pool=&vs.str_pool,proj_pool=&vs.proj_pool,
		versions=&a.versions,items=app_pack_live_items(vs,alloc),artwork=art_snapshot(vs,alloc),
		curr_blob_id=a.curr_blob_id,blobs=blobs[:],
	}
	detail: BRP0_Load_Error
	if err := project_write_atomic(path,nil,&input,&detail); err!=nil {
		log_msg(.Error,"Development snapshot failed (%v, %v)",err,detail)
		return false
	}
	bytes := make([]u8,size_of(h)+h.selection*8,alloc)
	header := h
	mem.copy(raw_data(bytes),&header,size_of(header))
	at := size_of(header)
	for id in a.instr.selected {
		key := id
		mem.copy(&bytes[at],&key,8)
		at += 8
	}
	return os.write_entire_file(fmt.tprintf("%s.session",path),bytes)==nil
}

dev_read_session :: proc(path: string,alloc: mem.Allocator) -> (h: Dev_Session,selection: []u64,ok: bool) {
	bytes,err := os.read_entire_file(fmt.tprintf("%s.session",path),context.temp_allocator)
	if err!=nil || len(bytes)<size_of(h) { return }
	mem.copy(&h,raw_data(bytes),size_of(h))
	if h.version!=DEV_SESSION_VERSION || h.path_len<0 || h.path_len>len(h.path) ||
	   h.selection!=(len(bytes)-size_of(h))/8 || (len(bytes)-size_of(h))%8!=0 { return }
	if h.selection>0 {
		selection = make([]u64,h.selection,alloc)
		mem.copy(raw_data(selection),&bytes[size_of(h)],h.selection*8)
	}
	ok = true
	return
}

dev_restore_session :: proc(a: ^App_State,h: Dev_Session,selection: []u64) -> bool {
	d,b := &a.instr,&a.instr.board
	if h.steps!=len(d.views) || h.objects!=len(d.objects) || h.items!=len(a.vector_space.items) ||
	   h.curves!=len(a.vector_space.curves) || h.parts!=len(a.selected_parts) || h.versions!=len(a.versions.ids) ||
	   a.undo_cursor<0 || a.studio!=h.studio || !instr_verify(d) { return false }
	if len(d.views)>0 && d.views[d.active].id!=h.active_step { return false }
	for id in selection {
		if !instr_is_map(id) && property_slot(d,id)<0 { return false }
	}
	clear(&d.selected)
	for id in selection { d.selected[id] = true }
	a.camera,d.preview_camera,d.preview_view = h.camera,h.preview_camera,h.preview_view
	d.step_scope,d.manual_scope = h.step_scope,h.manual_scope
	d.anchor = clamp(h.anchor,0,max(0,len(d.views)-1))
	b.pan,b.zoom,b.saved_pan,b.saved_zoom,b.wrapped = h.pan,h.zoom,h.saved_pan,h.saved_zoom,h.wrapped
	a.hide_canvas_helpers = h.helpers_hidden
	path := h.path
	app_set_project_path(a,string(path[:h.path_len]))
	a.saved_entry_gen = h.dirty ? 0 : a.undo_stack[a.undo_cursor].gen
	a.needs_redraw = true
	return true
}
