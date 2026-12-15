package main

import "base:intrinsics"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:net"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

DEFAULT_SERVER_PORT :: u16(18490)
MAX_INGEST_BYTES :: 128 * mem.Megabyte
MAX_SELECTED_PARTS :: MAX_BODY_FLAGS
MAX_LOG_ENTRIES :: 64

// Virtual key constants
VK_BACK      :: u32(0x08)
VK_TAB       :: u32(0x09)
VK_RETURN    :: u32(0x0D)
VK_MENU      :: u32(0x12)
VK_ESCAPE    :: u32(0x1B)
VK_SPACE     :: u32(0x20)
VK_END       :: u32(0x23)
VK_HOME      :: u32(0x24)
VK_LEFT      :: u32(0x25)
VK_UP        :: u32(0x26)
VK_RIGHT     :: u32(0x27)
VK_DOWN      :: u32(0x28)
VK_DELETE    :: u32(0x2E)
VK_F7        :: u32(0x76)
VK_OEM_PLUS  :: u32(0xBB)
VK_OEM_COMMA :: u32(0xBC)
VK_OEM_MINUS :: u32(0xBD)

// --- Everything-Is-a-Command Tagged Union ---

Cmd_Load_Sample :: struct { name: string }
Cmd_Load_File :: struct { path: string }
Cmd_Ingest_Buffer :: struct { data: []u8, source_label: string }
Cmd_Save_BRP0 :: struct { path: string }
Cmd_Reload_Model :: struct {}

Cmd_Select_Face :: struct { face_id: u32 }
Cmd_Select_Part :: struct { body_id: u32, additive: bool }
Cmd_Clear_Selection :: struct {}
Cmd_Select_All_Parts :: struct {}

Cmd_Send_Flat :: struct { skip_non_flat: bool }
Cmd_Dismiss_Flat_Prompt :: struct {}
Cmd_Select_Node :: struct { node_idx: u32, additive: bool }
Outliner_Section :: enum u8 {
	Design_Space,
	Vector_Space,
}
Cmd_Toggle_Outliner_Section :: struct { section: Outliner_Section }
Cmd_Collapse_All_Child_Nodes :: struct { node_idx: u32 }
Cmd_Toggle_Hide_Selected :: struct {}
Cmd_Isolate_Selection :: struct {}
Cmd_Show_All :: struct {}
Cmd_Isolate_Laid :: struct {}
Cmd_Isolate_Unlaid :: struct {}
Cmd_Hierarchy_Select_Step :: struct { expand: bool, in_vector: bool }
Cmd_Enter_Radius_Select :: struct { in_vector: bool }
Cmd_Select_Radius :: struct { origin_mm: Vec3_f64, radius_mm: f64, in_vector: bool, origin_2d_mm: Vec2_f64 }
Cmd_Flip_Flat_Side :: struct { item_id: u32 }
Cmd_Begin_Flat_Face_Select :: struct {}
Cmd_Stop_Flat_Face_Select :: struct { cancel: bool }
Cmd_Set_Flat_Face :: struct { item_id: u32, face_id: u32 }
Cmd_Remove_Flat :: struct { flat_id: u32 }
Cmd_Select_Flat :: struct { flat_id: u32, additive: bool }
Cmd_Translate_Selected_Flats :: struct { delta_mm: Vec2_f64 }
Cmd_Rotate_Selected_Flats :: struct { delta_deg: f64 }
Cmd_Add_Sheet :: struct { size_mm: Vec2_f64, pos_mm: Vec2_f64, has_pos: bool }
Cmd_Resize_Sheet :: struct { item_id: u32, size_mm: Vec2_f64 }
Cmd_Set_Sheet_Rank :: struct { item_id: u32, rank: u16 }
Cmd_Add_Label :: struct { parent_id: u32, text_height_mm: f64, anchor: Label_Anchor, ephemeral: bool }
Cmd_Set_Label_Height :: struct { item_id: u32, text_height_mm: f64 }
Cmd_Set_Label_Anchor :: struct { item_id: u32, anchor: Label_Anchor }
Cmd_Set_Flat_Parent :: struct { item_id: u32, parent_id: u32 }
Cmd_Set_Flat_Transform :: struct { item_id: u32, pos_mm: Vec2_f64, rot_deg: f64 }
Cmd_Duplicate_Selected_Flats :: struct { ephemeral: bool }
Cmd_Delete_Selected_Flats :: struct {}
Cmd_Align_Selected_Flats :: struct { mode: Align_Mode }
Cmd_Pattern_Selected_Flats :: struct {
	count_1:   int,
	step_1_mm: Vec2_f64,
	count_2:   int,
	step_2_mm: Vec2_f64,
}

Cmd_Box_Select :: struct {
	in_vector: bool,
	start_pos: Vec2,
	end_pos:   Vec2,
	additive:  bool,
	deselect:  bool,
}

Cmd_Offset_Thickness :: struct { face_id: u32, delta_mm: f64 }
Cmd_Export_SVG :: struct { face_id: u32, out_path: string }
Cmd_Export_DXF :: struct { face_id: u32, out_path: string }

Cmd_Set_Diff_Mode :: struct { mode: Diff_Mode }
Cmd_Select_Diff_Change :: struct { index: int }
Cmd_Next_Diff_Change :: struct { unresolved_only: bool }
Cmd_Prev_Diff_Change :: struct { unresolved_only: bool }
Cmd_Sync_Updated_Flats :: struct {}
Cmd_Accept_Diff :: struct {}
Cmd_Resolve_Diff_Accept :: struct { change_idx: int }
Cmd_Resolve_Diff_Keep_Old :: struct { change_idx: int }
Cmd_Resolve_Diff_Delete_Vector :: struct { change_idx: int }
Cmd_Resolve_Diff_Keep_Detached :: struct { change_idx: int }
Cmd_Resolve_Diff_Relink :: struct { change_idx: int, target_comp_idx: u32, target_body_id: u32 }
Cmd_Resolve_Diff_Send_Flat :: struct { change_idx: int }
Cmd_Begin_Relink_Picker :: struct { change_idx: int, pick_3d: bool }
Cmd_Cancel_Relink_Picker :: struct {}

Cmd_Split_Panel :: struct { panel_id: u32, dir: Panel_Split_Dir, view_kind: View_Kind }
Cmd_Close_Panel :: struct { panel_id: u32 }
Cmd_Resize_Split :: struct { min_child: u32, max_child: u32, min_pct: f32, max_pct: f32 }
Cmd_Select_Tab :: struct { panel_id: u32, tab_idx: int }
Cmd_Move_Tab :: struct { src_panel: u32, src_tab: int, dst_panel: u32, dst_idx: int }
Cmd_Dock_Tab_Split :: struct { src_panel: u32, src_tab: int, dst_panel: u32, dir: Panel_Split_Dir }
Cmd_Close_Tab :: struct { panel_id: u32, tab_idx: int }
Cmd_Focus_Panel :: struct { panel_id: u32 }
Cmd_Focus_Panel_Cycle :: struct { delta: int }
Cmd_Focus_Panel_Dir :: struct { dir: Panel_Split_Dir }
Cmd_Toggle_Zoom_Panel :: struct { panel_id: u32 }
Cmd_Open_View :: struct { panel_id: u32, view_kind: View_Kind }
Cmd_Toggle_Tab_Bar_Side :: struct { panel_id: u32 }
Cmd_Toggle_Pane_Search :: struct { panel_id: u32 }
Cmd_Reset_Layout :: struct {}

Cmd_Set_Camera :: struct { yaw_deg: f32, pitch_deg: f32, distance: f32 }
Cmd_Orbit_Camera :: struct { dyaw: f32, dpitch: f32, droll: f32 }
Cmd_Pan_Camera :: struct { dx_px: f32, dy_px: f32, vp_h: f32 }
Cmd_Zoom_Camera :: struct { wheel_delta: f32 }
Cmd_Reset_Camera :: struct {}
Cmd_Frame_Selection :: struct {}
Cmd_Pan_Zoom_Vector :: struct { dpan_px: Vec2, wheel_delta: f32, has_zoom_pos: bool, zoom_pos: Vec2 }
Cmd_Set_Font_Size :: struct { delta_px: f32 }

Palette_Kind :: enum u8 {
	None,
	Command,
	Add_Tab,
}

Cmd_Open_Palette :: struct {
	kind:         Palette_Kind,
	target_panel: u32,
}

Cmd_Begin_KB_Insert :: struct {
	view_kind:    View_Kind,
	target_panel: u32,
}

KB_Insert_State :: struct {
	active:       bool,
	view_kind:    View_Kind,
	target_panel: u32,
}

Cmd_Undo :: struct {}
Cmd_Redo :: struct {}
Cmd_Save_Project :: struct { path: string, force_dialog: bool }
Cmd_Load_Project :: struct { path: string }
Cmd_Create_Version :: struct { label: string, trigger: Version_Trigger }
Cmd_Restore_Version :: struct { version_id: u32 }
Cmd_Delete_Version :: struct { version_id: u32 }
Cmd_Render_PNG :: struct { out_path: string, width: u32, height: u32 }

Command :: union {
	Cmd_Load_Sample,
	Cmd_Load_File,
	Cmd_Ingest_Buffer,
	Cmd_Save_BRP0,
	Cmd_Reload_Model,
	Cmd_Select_Face,
	Cmd_Select_Part,
	Cmd_Clear_Selection,
	Cmd_Select_All_Parts,
	Cmd_Send_Flat,
	Cmd_Remove_Flat,
	Cmd_Select_Flat,
	Cmd_Translate_Selected_Flats,
	Cmd_Rotate_Selected_Flats,
	Cmd_Add_Sheet,
	Cmd_Resize_Sheet,
	Cmd_Set_Sheet_Rank,
	Cmd_Add_Label,
	Cmd_Set_Label_Height,
	Cmd_Set_Label_Anchor,
	Cmd_Set_Flat_Parent,
	Cmd_Set_Flat_Transform,
	Cmd_Duplicate_Selected_Flats,
	Cmd_Delete_Selected_Flats,
	Cmd_Align_Selected_Flats,
	Cmd_Pattern_Selected_Flats,
	Cmd_Box_Select,
	Cmd_Offset_Thickness,
	Cmd_Export_SVG,
	Cmd_Export_DXF,
	Cmd_Set_Diff_Mode,
	Cmd_Select_Diff_Change,
	Cmd_Next_Diff_Change,
	Cmd_Prev_Diff_Change,
	Cmd_Sync_Updated_Flats,
	Cmd_Accept_Diff,
	Cmd_Resolve_Diff_Accept,
	Cmd_Resolve_Diff_Keep_Old,
	Cmd_Resolve_Diff_Delete_Vector,
	Cmd_Resolve_Diff_Keep_Detached,
	Cmd_Resolve_Diff_Relink,
	Cmd_Resolve_Diff_Send_Flat,
	Cmd_Begin_Relink_Picker,
	Cmd_Cancel_Relink_Picker,
	Cmd_Split_Panel,
	Cmd_Close_Panel,
	Cmd_Resize_Split,
	Cmd_Select_Tab,
	Cmd_Move_Tab,
	Cmd_Dock_Tab_Split,
	Cmd_Close_Tab,
	Cmd_Focus_Panel,
	Cmd_Focus_Panel_Cycle,
	Cmd_Focus_Panel_Dir,
	Cmd_Toggle_Zoom_Panel,
	Cmd_Open_View,
	Cmd_Toggle_Tab_Bar_Side,
	Cmd_Toggle_Pane_Search,
	Cmd_Reset_Layout,
	Cmd_Set_Camera,
	Cmd_Orbit_Camera,
	Cmd_Pan_Camera,
	Cmd_Zoom_Camera,
	Cmd_Reset_Camera,
	Cmd_Frame_Selection,
	Cmd_Pan_Zoom_Vector,
	Cmd_Set_Font_Size,
	Cmd_Open_Palette,
	Cmd_Begin_KB_Insert,
	Cmd_Dismiss_Flat_Prompt,
	Cmd_Select_Node,
	Cmd_Toggle_Outliner_Section,
	Cmd_Collapse_All_Child_Nodes,
	Cmd_Toggle_Hide_Selected,
	Cmd_Isolate_Selection,
	Cmd_Show_All,
	Cmd_Isolate_Laid,
	Cmd_Isolate_Unlaid,
	Cmd_Hierarchy_Select_Step,
	Cmd_Enter_Radius_Select,
	Cmd_Select_Radius,
	Cmd_Flip_Flat_Side,
	Cmd_Begin_Flat_Face_Select,
	Cmd_Stop_Flat_Face_Select,
	Cmd_Set_Flat_Face,
	Cmd_Undo,
	Cmd_Redo,
	Cmd_Save_Project,
	Cmd_Load_Project,
	Cmd_Create_Version,
	Cmd_Restore_Version,
	Cmd_Delete_Version,
	Cmd_Render_PNG,
}

// --- Embedded Local HTTP Ingest Server (Receives POST /api/design from Fusion 360) ---

Ingest_Server :: struct {
	running:      bool,
	stop:         bool,
	port:         u16,
	listen_sock:  net.TCP_Socket,
	thread_ptr:   ^thread.Thread,
	allocator:    mem.Allocator,

	wake_ui_proc: Wake_UI_Proc,
	wake_ui_ctx:  rawptr,

	handoff_mu:   sync.Mutex,
	pending_snap: ^Render_Snapshot,
	has_pending:  bool,
	ingest_count: u64,
}

ingest_server_has_pending :: proc(srv: ^Ingest_Server) -> bool {
	return intrinsics.atomic_load_explicit(&srv.has_pending, .Acquire)
}

ingest_server_take_pending :: proc(srv: ^Ingest_Server) -> (snap: ^Render_Snapshot, ok: bool) {
	if !ingest_server_has_pending(srv) { return nil, false }
	sync.mutex_lock(&srv.handoff_mu)
	defer sync.mutex_unlock(&srv.handoff_mu)
	if !srv.has_pending { return nil, false }
	snap = srv.pending_snap
	srv.pending_snap = nil
	intrinsics.atomic_store_explicit(&srv.has_pending, false, .Release)
	return snap, snap != nil
}

http_send_response :: proc(sock: net.TCP_Socket, status_line, content_type, body: string) {
	resp := fmt.tprintf(
		"HTTP/1.1 %s\r\nContent-Type: %s\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s",
		status_line, content_type, len(body), body,
	)
	raw := transmute([]u8)resp
	sent := 0
	for sent < len(raw) {
		n, err := net.send_tcp(sock, raw[sent:])
		if err != nil || n <= 0 { break }
		sent += n
	}
}

ingest_handle_client :: proc(srv: ^Ingest_Server, client: net.TCP_Socket) {
	defer net.close(client)
	defer free_all(context.temp_allocator)

	header_buf := make([dynamic]u8, 0, 4096, context.temp_allocator)
	tmp: [4096]u8
	header_end := -1

	for len(header_buf) < 16384 {
		n, err := net.recv_tcp(client, tmp[:])
		if err != nil || n <= 0 { break }
		append(&header_buf, ..tmp[:n])
		if idx := strings.index(string(header_buf[:]), "\r\n\r\n"); idx >= 0 {
			header_end = idx
			break
		}
	}

	if header_end < 0 {
		http_send_response(client, "400 Bad Request", "application/json", "{\"error\":\"malformed_http_header\"}")
		return
	}

	header_text := string(header_buf[:header_end])
	body_already := header_buf[header_end + 4:]
	lines := strings.split(header_text, "\r\n", context.temp_allocator)
	if len(lines) == 0 {
		http_send_response(client, "400 Bad Request", "application/json", "{\"error\":\"empty_request\"}")
		return
	}

	req_parts := strings.fields(lines[0], context.temp_allocator)
	if len(req_parts) < 2 {
		http_send_response(client, "400 Bad Request", "application/json", "{\"error\":\"invalid_request_line\"}")
		return
	}
	method := req_parts[0]
	path := req_parts[1]

	if method == "GET" && (path == "/health" || path == "/") {
		body := fmt.tprintf(
			"{{\"status\":\"ok\",\"app\":\"ply-pilot\",\"format\":\"BRP0\",\"version\":%d,\"ingests\":%d}}",
			BRP0_VERSION, intrinsics.atomic_load_explicit(&srv.ingest_count, .Relaxed),
		)
		http_send_response(client, "200 OK", "application/json", body)
		return
	}

	if method != "POST" || (path != "/api/design" && path != "/api/brp0") {
		http_send_response(client, "404 Not Found", "application/json", "{\"error\":\"not_found\"}")
		return
	}

	content_length := -1
	design_name := "Fusion360_POST"
	for line in lines[1:] {
		colon := strings.index_byte(line, ':')
		if colon <= 0 { continue }
		k := strings.to_lower(strings.trim_space(line[:colon]), context.temp_allocator)
		v := strings.trim_space(line[colon + 1:])
		if k == "content-length" {
			if cl, ok := strconv.parse_int(v); ok { content_length = cl }
		} else if k == "x-design-name" && len(v) > 0 {
			design_name = v
		}
	}

	if content_length <= 0 {
		http_send_response(client, "411 Length Required", "application/json", "{\"error\":\"missing_content_length\"}")
		return
	}
	if content_length > MAX_INGEST_BYTES {
		http_send_response(client, "413 Payload Too Large", "application/json", "{\"error\":\"payload_too_large\"}")
		return
	}

	snap := new(Render_Snapshot, srv.allocator)
	snap_reserve := max(uint(64 * mem.Megabyte), uint(content_length) * 4)
	if arena_init(&snap.arena, snap_reserve) != .None {
		free(snap, srv.allocator)
		http_send_response(client, "500 Internal Server Error", "application/json", "{\"error\":\"oom\"}")
		return
	}
	snap_alloc := arena_allocator(&snap.arena)
	payload, aerr := mem.alloc_bytes(content_length, 8, snap_alloc)
	if aerr != .None {
		snapshot_destroy(snap, srv.allocator)
		http_send_response(client, "500 Internal Server Error", "application/json", "{\"error\":\"oom\"}")
		return
	}

	copied := min(len(body_already), content_length)
	if copied > 0 { mem.copy(raw_data(payload), raw_data(body_already), copied) }
	for copied < content_length {
		n, err := net.recv_tcp(client, payload[copied:])
		if err != nil || n <= 0 {
			snapshot_destroy(snap, srv.allocator)
			http_send_response(client, "400 Bad Request", "application/json", "{\"error\":\"truncated_body\"}")
			return
		}
		copied += n
	}

	model, lerr := brep_load_from_bytes(payload)
	if lerr != .None {
		snapshot_destroy(snap, srv.allocator)
		http_send_response(client, "400 Bad Request", "application/json", fmt.tprintf("{{\"error\":\"invalid_brp0\",\"reason\":\"%v\"}}", lerr))
		return
	}

	bodies := len(model.bodies)
	faces := len(model.faces)
	edges := len(model.edges)
	snap.model = model
	snap.source_label = strings.clone(design_name, snap_alloc)

	sync.mutex_lock(&srv.handoff_mu)
	if srv.pending_snap != nil { snapshot_destroy(srv.pending_snap, srv.allocator) }
	srv.pending_snap = snap
	intrinsics.atomic_store_explicit(&srv.has_pending, true, .Release)
	sync.mutex_unlock(&srv.handoff_mu)

	intrinsics.atomic_add_explicit(&srv.ingest_count, 1, .Relaxed)
	if srv.wake_ui_proc != nil { srv.wake_ui_proc(srv.wake_ui_ctx) }

	ok_json := fmt.tprintf("{{\"status\":\"ok\",\"bodies\":%d,\"faces\":%d,\"edges\":%d,\"bytes\":%d}}", bodies, faces, edges, content_length)
	http_send_response(client, "200 OK", "application/json", ok_json)
}

ingest_server_thread_entry :: proc(t: ^thread.Thread) {
	srv := cast(^Ingest_Server)t.data
	context.allocator = srv.allocator
	for !intrinsics.atomic_load_explicit(&srv.stop, .Acquire) {
		client, _, err := net.accept_tcp(srv.listen_sock)
		if err != nil {
			if intrinsics.atomic_load_explicit(&srv.stop, .Acquire) { break }
			continue
		}
		ingest_handle_client(srv, client)
	}
}

ingest_server_start :: proc(
	srv: ^Ingest_Server,
	port: u16,
	wake_proc: Wake_UI_Proc = nil,
	wake_ctx: rawptr = nil,
	allocator := context.allocator,
) -> bool {
	srv^ = Ingest_Server{allocator = allocator, wake_ui_proc = wake_proc, wake_ui_ctx = wake_ctx}
	ep := net.Endpoint{address = net.IP4_Loopback, port = int(port)}
	sock, err := net.listen_tcp(ep)
	if err != nil {
		log_msg(.Warn, "HTTP ingest server failed to bind 127.0.0.1:%d (%v)", port, err)
		return false
	}
	bound, berr := net.bound_endpoint(sock)
	srv.port = (berr == nil) ? u16(bound.port) : port
	srv.listen_sock = sock
	srv.running = true

	t := thread.create(ingest_server_thread_entry)
	if t == nil {
		net.close(sock)
		srv.running = false
		return false
	}
	t.data = srv
	srv.thread_ptr = t
	thread.start(t)
	log_msg(.Info, "HTTP ingest server listening on http://127.0.0.1:%d/api/design", srv.port)
	return true
}

ingest_server_stop :: proc(srv: ^Ingest_Server) {
	if !srv.running { return }
	intrinsics.atomic_store_explicit(&srv.stop, true, .Release)
	net.close(srv.listen_sock)
	if srv.thread_ptr != nil {
		thread.join(srv.thread_ptr)
		thread.destroy(srv.thread_ptr)
		srv.thread_ptr = nil
	}
	sync.mutex_lock(&srv.handoff_mu)
	if srv.pending_snap != nil { snapshot_destroy(srv.pending_snap, srv.allocator); srv.pending_snap = nil }
	intrinsics.atomic_store_explicit(&srv.has_pending, false, .Release)
	sync.mutex_unlock(&srv.handoff_mu)
	srv.running = false
}

http_post_brp0 :: proc(
	port: u16,
	payload: []u8,
	design_name: string = "TestDesign",
	allocator := context.temp_allocator,
) -> (status_code: int, resp_body: string, ok: bool) {
	ep := net.Endpoint{address = net.IP4_Loopback, port = int(port)}
	sock, err := net.dial_tcp(ep)
	if err != nil { return 0, "", false }
	defer net.close(sock)

	req_hdr := fmt.tprintf(
		"POST /api/design HTTP/1.1\r\nHost: 127.0.0.1:%d\r\nContent-Type: application/octet-stream\r\nX-Design-Name: %s\r\nContent-Length: %d\r\nConnection: close\r\n\r\n",
		port, design_name, len(payload),
	)
	send_all :: proc(s: net.TCP_Socket, data: []u8) -> bool {
		off := 0
		for off < len(data) {
			n, serr := net.send_tcp(s, data[off:])
			if serr != nil || n <= 0 { return false }
			off += n
		}
		return true
	}
	if !send_all(sock, transmute([]u8)req_hdr) || !send_all(sock, payload) { return 0, "", false }

	buf := make([dynamic]u8, 0, 1024, context.temp_allocator)
	tmp: [1024]u8
	for {
		n, rerr := net.recv_tcp(sock, tmp[:])
		if n > 0 { append(&buf, ..tmp[:n]) }
		if rerr != nil || n <= 0 { break }
	}
	resp_str := string(buf[:])
	sep := strings.index(resp_str, "\r\n\r\n")
	if sep < 0 { return 0, "", false }
	first_line := resp_str[:strings.index(resp_str, "\r\n")]
	parts := strings.fields(first_line, context.temp_allocator)
	if len(parts) < 2 { return 0, "", false }
	code, ok_code := strconv.parse_int(parts[1])
	if !ok_code { return 0, "", false }
	return code, strings.clone(resp_str[sep + 4:], allocator), true
}

// --- Unified Reusable Palette & Log Types ---

Log_Entry :: struct {
	text: [160]u8,
	len:  int,
}

Palette_State :: struct {
	kind:         Palette_Kind,
	target_panel: u32,
	input:        UI_Text_Input,
	sel_idx:      int,
}

Palette_Item :: struct {
	title: string,
	badge: string,
	cmd:   Command,
}

Inspector_Field :: enum u8 {
	None,
	Pos_X,
	Pos_Y,
	Rot_Deg,
	Sheet_W,
	Sheet_H,
	Sheet_ID,
	Label_Height,
	Label_Parent,
}

Inspector_Edit_State :: struct {
	field:   Inspector_Field,
	item_id: u32,
	input:   UI_Text_Input,
}

// --- Async Non-Blocking Model Load Job (SPMD Worker Pool) ---

Async_Load_Kind :: enum u8 {
	None,
	Sample,
	File,
	Buffer,
	Snapshot,
	Project,
	Restore_Version,
}

Async_Load_State :: struct {
	kind:                Async_Load_Kind,
	in_flight:           bool,
	done:                bool,
	name_buf:            [260]u8,
	name_len:            int,
	input_buf:           []u8,
	prev_input_buf:      []u8,
	prev_name_buf:       [260]u8,
	prev_name_len:       int,
	generation:          u64,
	allocator:           mem.Allocator,
	result_snap:         ^Render_Snapshot,
	result_prev_snap:    ^Render_Snapshot,
	result_err:          BRP0_Load_Error,
	result_ok:           bool,
	tess_jd:             Tessellate_Job_Data,
	prev_tess_jd:        Tessellate_Job_Data,
	// Project / Restore_Version async outputs
	result_file_raw:     []u8,
	result_vs:           Vector_Space_State,
	result_versions:     Version_Store,
	result_meta:         Version_Meta,
	result_diff:         Model_Diff,
	result_blobs:        [dynamic]PLYP2_Parsed_Blob,
	result_curr_blob_id: u32,
	result_prev_blob_id: u32,
	result_version_id:   u32,
	has_result_vs:       bool,
	has_result_versions: bool,
}

Async_Save_State :: struct {
	in_flight:        bool,
	done:             bool,
	path_buf:         [260]u8,
	path_len:         int,
	saved_gen:        u64,
	saved_version_id: u32,
	result_ok:        bool,
	err_msg_buf:      [128]u8,
	err_msg_len:      int,
	str_pool:         String_Pool,
	proj_pool:        Proj_Pool,
	versions:         Version_Store,
	items:            []Packed_Flat_Item,
	blobs:            [dynamic]PLYP2_Blob_Input,
	spmd_job:         PLYP2_SPMD_Job,
	ser_input:        PLYP2_Serialize_Input,
}

MAX_UNDO_ENTRIES :: 128

File_Dialog_Proc :: #type proc(ctx: rawptr, default_path: string, allocator: mem.Allocator) -> (path: string, ok: bool)

BRep_Blob_Entry :: struct {
	id:    u32,
	hash:  u64,
	label: string,
	bytes: []u8,
}

Undo_Entry :: struct {
	gen:               u64,
	meta:              Version_Meta,
	curr_blob_id:      u32,
	prev_blob_id:      u32,
	active_version_id: u32,
	items:             []Packed_Flat_Item,
}

Flat_Prompt_State :: struct {
	active:        bool,
	valid_count:   int,
	invalid_count: int,
	marked_bodies: [MAX_SELECTED_PARTS]bool,
}

MAX_HIER_SEL_STACK :: 16
MAX_VEC_W_SEL_IDS  :: 256

Hier_Sel_Step :: struct {
	selected: [MAX_SELECTED_PARTS]bool,
	node_idx: u32,
}

Vec_Hier_Sel_Step :: struct {
	ids:           [MAX_VEC_W_SEL_IDS]u32,
	count:         int,
	cur_parent_id: u32,
}

W_Select_State :: struct {
	active:            bool,
	in_vector:         bool,
	radius_mode:       bool,
	base_selected:     [MAX_SELECTED_PARTS]bool,
	cur_node:          u32,
	stack:             [MAX_HIER_SEL_STACK]Hier_Sel_Step,
	stack_len:         int,
	origin_mm:         Vec3_f64,
	radius_mm:         f64,
	vec_cur_parent_id: u32,
	vec_origin_mm:     Vec2_f64,
	vec_base_kinds:    [4]bool,
	vec_stack:         [MAX_HIER_SEL_STACK]Vec_Hier_Sel_Step,
	vec_stack_len:     int,
}

// --- Application State ---

App_State :: struct {
	allocator:            mem.Allocator,
	headless:             bool,
	out_dir:              string,

	pool:                 Worker_Pool,
	server:               Ingest_Server,
	ui:                   UI_State,
	renderer:             D3D11_Renderer,
	panels:               Panel_Tree,
	vector_space:         Vector_Space_State,

	snapshot:             ^Render_Snapshot,
	prev_snapshot:        ^Render_Snapshot,
	diff:                 Model_Diff,
	async_load:           Async_Load_State,
	async_save:           Async_Save_State,
	next_gen:             u64,
	last_file_path:       [260]u8,
	last_file_len:        int,

	// RAM-backed Undo/Redo history, Version_Store, and deduplicated B-rep blobs
	brep_blobs:           [dynamic]BRep_Blob_Entry,
	next_blob_id:         u32,
	curr_blob_id:         u32,
	prev_blob_id:         u32,
	versions:             Version_Store,
	undo_stack:           [dynamic]Undo_Entry,
	undo_cursor:          int,
	next_undo_gen:        u64,
	saved_entry_gen:      u64,
	restoring_undo:       bool,

	// Saved .plyp project state & Win32 dialog hooks
	project_path:         [260]u8,
	project_path_len:     int,
	dialog_ctx:           rawptr,
	save_dialog_fn:       File_Dialog_Proc,
	open_dialog_fn:       File_Dialog_Proc,

	// Design Space orthographic camera & selection (single by default, Ctrl for persistent multi-selection)
	camera:               Orbit_Camera,
	selected_parts:       [MAX_SELECTED_PARTS]bool,
	hidden_parts:         [MAX_SELECTED_PARTS]bool,
	visual_mode:          bool,
	w_select:             W_Select_State,
	selected_face:        u32,
	hovered_face:           u32,
	hovered_body:           u32,
	flat_prompt:                 Flat_Prompt_State,
	flat_face_select_active:     bool,
	flat_face_select_dirty:      bool,
	flat_face_select_undo_cursor: int,
	outliner_collapsed:        [1024]bool,
	outliner_vec_collapsed:    [1024]u32,
	outliner_vec_collapsed_len: int,
	outliner_design_collapsed: bool,
	outliner_vector_collapsed: bool,
	diff_panel_auto_opened: bool,

	// Unified reusable palette (Command Palette, Add Tab Palette, etc.) & keyboard pane insertion
	palette:              Palette_State,
	kb_insert:            KB_Insert_State,

	command_count:        u64,
	last_frame_ms:        f64,
	last_status:          [256]u8,
	last_status_len:      int,
	last_export:          [256]u8,
	last_export_len:      int,
	log_entries:          [MAX_LOG_ENTRIES]Log_Entry,
	log_count:            int,

	cmd_queue:            [dynamic]Command,
	needs_redraw:         bool,

	// Transient pointer & Blender 'G' transform state (Move + Alt Rotate sub-mode)
	design_orbiting:         bool,
	design_panning:          bool,
	design_lmb_down:         bool,
	design_lmb_pos:          Vec2,
	vec_panning:             bool,
	vec_lmb_down:            bool,
	vec_lmb_pos:             Vec2,
	vec_transform_active:         bool,
	vec_transform_rotating:       bool,
	vec_transform_standalone_rot: bool,
	vec_transform_mode:           Vec_Transform_Mode,
	vec_axis_lock:           Vec_Axis_Lock,
	vec_transform_ephemeral: bool,
	vec_transform_start_mm:  Vec2_f64,
	vec_spacing_start_dist:  f64,
	vec_spacing_scale:       f64,
	vec_rot_pivot_mm:        Vec2_f64,
	vec_rot_prev_angle:      f64,
	vec_rot_accum_rad:       f64,
	vec_rot_snapped_deg:     f64,
	vec_rot_angle_init:      bool,
	vec_align:               Vec_Align_State,
	vec_rot_align:           Vec_Rot_Align_State,
	vec_pattern:             Vec_Pattern_State,
	inspector_edit:          Inspector_Edit_State,
}

Vec_Transform_Mode :: enum u8 {
	Move,
	Rotate,
	Spacing,
}

Vec_Axis_Lock :: enum u8 {
	None,
	X,
	Y,
}

Vec_Rot_Align_State :: struct {
	active:       bool,
	has_edge:     bool,
	orig_p0_mm:   Vec2_f64,
	orig_p1_mm:   Vec2_f64,
	edge_p0_mm:   Vec2_f64,
	edge_p1_mm:   Vec2_f64,
	target_horiz: bool,
	delta_deg:    f64,
}

Vec_Align_State :: struct {
	active:              bool,
	suppressed_until_up: bool,
	center_mode:         bool,
	mode:                Align_Mode,
	start_px:            Vec2,
	start_mm:            Vec2_f64,
	ref_bbox_mm:         BBox2_f64,
	has_ref_bbox:        bool,
	moved_any:           bool,
}

Vec_Pattern_State :: struct {
	active:          bool,
	rectangular:     bool,       // false = Stage 1 (1D Linear), true = Stage 2 (2D Rect)
	active_axis:     u8,         // 0 = Axis 1, 1 = Axis 2
	distribute_mode: bool,       // false = Step (pitch/gap), true = Distribute (total span)
	axis_start_mm:   Vec2_f64,
	base_bbox_mm:    BBox2_f64,
	base_center_mm:  Vec2_f64,
	count_1:         int,
	step_1_mm:       Vec2_f64,
	dir_1:           Vec2_f64,
	dir_1_locked:    bool,
	count_2:         int,
	step_2_mm:       Vec2_f64,
	dir_2:           Vec2_f64,
	dir_2_locked:    bool,
	gap_1_mm:        f64,
	gap_2_mm:        f64,
	has_typed_1:     bool,
	typed_val_1_mm:  f64,
	has_typed_2:     bool,
	typed_val_2_mm:  f64,
	num_buf:         [32]u8,
	num_len:         int,
	num_is_count:    bool,
}

app_push_log :: proc(app: ^App_State, msg: string) {
	if app.log_count >= MAX_LOG_ENTRIES {
		for i in 1 ..< MAX_LOG_ENTRIES { app.log_entries[i - 1] = app.log_entries[i] }
		app.log_count = MAX_LOG_ENTRIES - 1
	}
	e := &app.log_entries[app.log_count]
	n := min(len(msg), len(e.text))
	if n > 0 { mem.copy(&e.text[0], raw_data(msg), n) }
	e.len = n
	app.log_count += 1
}

app_set_status :: proc(app: ^App_State, format: string, args: ..any) {
	s := fmt.tprintf(format, ..args)
	n := min(len(s), len(app.last_status))
	if n > 0 { mem.copy(&app.last_status[0], raw_data(s), n) }
	app.last_status_len = n
	app_push_log(app, s)
}

app_get_status :: proc(app: ^App_State) -> string { return string(app.last_status[:app.last_status_len]) }

app_set_last_export :: proc(app: ^App_State, path: string) {
	n := min(len(path), len(app.last_export))
	if n > 0 { mem.copy(&app.last_export[0], raw_data(path), n) }
	app.last_export_len = n
}

app_get_last_export :: proc(app: ^App_State) -> string { return string(app.last_export[:app.last_export_len]) }

app_set_last_file :: proc(app: ^App_State, path: string) {
	n := min(len(path), len(app.last_file_path))
	if n > 0 { mem.copy(&app.last_file_path[0], raw_data(path), n) }
	app.last_file_len = n
}

app_get_snapshot :: proc(app: ^App_State) -> ^Render_Snapshot {
	return intrinsics.atomic_load_explicit(&app.snapshot, .Acquire)
}

app_is_body_laid :: proc(app: ^App_State, body_id: u32) -> bool {
	snap := app_get_snapshot(app)
	if snap != nil && int(body_id) < len(snap.model.bodies) {
		if brep_body_is_flat_only(&snap.model, body_id) {
			return false
		}
		b := snap.model.bodies[body_id]
		if b.component_idx != max(u32) && int(b.component_idx) < len(snap.model.components) {
			tok := brep_component_token(&snap.model, int(b.component_idx))
			if vector_space_has_active_part_for_component(&app.vector_space, tok, b.component_idx) {
				return true
			}
		}
	}
	return vector_space_has_active_part_for_body(&app.vector_space, body_id)
}

app_is_body_diff_forced_visible :: proc(app: ^App_State, body_id: u32) -> bool {
	if !app.diff.active { return false }
	snap := app_get_snapshot(app)
	if snap == nil || int(body_id) >= len(snap.model.bodies) { return false }
	comp_idx := snap.model.bodies[body_id].component_idx

	if app.diff.relink_active && (comp_idx == app.diff.relink_hover_comp || body_id == app.diff.relink_hover_body) {
		return true
	}
	for ch, ci in app.diff.changes {
		matches := (ch.curr_body_id == body_id) ||
		           (comp_idx != max(u32) && ch.curr_comp_idx == comp_idx)
		if !matches { continue }
		if ci == app.diff.active_change { return true }
		if ch.resolution == .Pending && (ch.conflict == .Geometry_Changed || ch.conflict == .Became_Non_Flat || ch.conflict == .Qty_Changed || ch.conflict == .Added_Part) {
			return true
		}
	}
	return false
}

app_is_body_hidden_in_design :: proc(app: ^App_State, body_id: u32) -> bool {
	snap := app_get_snapshot(app)
	if snap != nil && int(body_id) < len(snap.model.bodies) {
		if brep_body_is_flat_only(&snap.model, body_id) {
			return true
		}
	}
	if app.diff.active && app.diff.mode == .Changes_Only && int(body_id) < len(app.diff.curr_body_diff) {
		if app.diff.curr_body_diff[body_id] == .Unchanged {
			return true
		}
	}
	// Always keep active or unresolved conflict bodies visible in 3D so changes are visible in both spaces
	if app_is_body_diff_forced_visible(app, body_id) {
		return false
	}
	if int(body_id) < MAX_SELECTED_PARTS {
		return app.hidden_parts[body_id]
	}
	return false
}

app_collapse_all_outliner_nodes :: proc(app: ^App_State, root_node: u32 = max(u32)) {
	snap := app_get_snapshot(app)
	if snap == nil {
		for i in 0 ..< len(app.outliner_collapsed) {
			app.outliner_collapsed[i] = false
		}
		return
	}
	nodes := snap.model.nodes
	limit := min(len(nodes), len(app.outliner_collapsed))
	if root_node == max(u32) {
		for ni in 0 ..< limit {
			app.outliner_collapsed[ni] = (nodes[ni].flags & BRP0_NODE_FLAG_LEAF) == 0
		}
		return
	}
	for ni in 0 ..< limit {
		if (nodes[ni].flags & BRP0_NODE_FLAG_LEAF) != 0 { continue }
		in_sub := (u32(ni) == root_node)
		if !in_sub {
			cur := nodes[ni].parent_node
			for cur != max(u32) && int(cur) < len(nodes) {
				if cur == root_node {
					in_sub = true
					break
				}
				cur = nodes[cur].parent_node
			}
		}
		if in_sub {
			app.outliner_collapsed[ni] = true
		}
	}
}

app_sync_hidden_to_laid :: proc(app: ^App_State) {
	snap := app_get_snapshot(app)
	for i in 0 ..< MAX_SELECTED_PARTS {
		app.hidden_parts[i] = false
	}
	if snap == nil { return }
	limit := min(len(snap.model.bodies), MAX_SELECTED_PARTS)
	for bi in 0 ..< limit {
		app.hidden_parts[bi] = app_is_body_laid(app, u32(bi))
	}
}

app_unhide_unlaid_bodies :: proc(app: ^App_State) {
	snap := app_get_snapshot(app)
	if snap == nil { return }
	limit := min(len(snap.model.bodies), MAX_SELECTED_PARTS)
	for bi in 0 ..< limit {
		if app.hidden_parts[bi] && !app_is_body_laid(app, u32(bi)) {
			app.hidden_parts[bi] = false
		}
	}
}

app_update_selected_face_from_parts :: proc(app: ^App_State) {
	app.selected_face = max(u32)
	snap := app_get_snapshot(app)
	if snap == nil { return }
	limit := min(len(snap.model.bodies), MAX_SELECTED_PARTS)
	for bi in 0 ..< limit {
		if app.selected_parts[bi] && !app_is_body_hidden_in_design(app, u32(bi)) {
			if fid, ok_f := brep_best_planar_face_for_body(&snap.model, u32(bi)); ok_f {
				app.selected_face = fid
				return
			}
		}
	}
}

app_collect_node_subtree_bodies :: proc(
	app: ^App_State,
	model: ^BRP0_Model,
	node_idx: u32,
	skip_hidden: bool,
	out: ^[dynamic]u32,
) {
	for ni in 0 ..< len(model.nodes) {
		in_subtree := (u32(ni) == node_idx)
		if !in_subtree {
			cur := model.nodes[ni].parent_node
			for cur != max(u32) && int(cur) < len(model.nodes) {
				if cur == node_idx {
					in_subtree = true
					break
				}
				cur = model.nodes[cur].parent_node
			}
		}
		if !in_subtree { continue }
		nd := model.nodes[ni]
		if (nd.flags & BRP0_NODE_FLAG_LEAF) != 0 && nd.display_body_id != max(u32) && int(nd.display_body_id) < MAX_SELECTED_PARTS {
			if !skip_hidden || !app_is_body_hidden_in_design(app, nd.display_body_id) {
				append(out, nd.display_body_id)
			}
		}
	}
}

app_node_covers_selected_bodies :: proc(model: ^BRP0_Model, node_idx: u32, selected: ^[MAX_SELECTED_PARTS]bool) -> bool {
	limit := min(len(model.bodies), MAX_SELECTED_PARTS)
	for bi in 0 ..< limit {
		if !selected[bi] { continue }
		covered := false
		for nd in model.nodes {
			if (nd.flags & BRP0_NODE_FLAG_LEAF) == 0 || nd.display_body_id != u32(bi) { continue }
			cur := nd.parent_node
			hit := false
			for cur != max(u32) && int(cur) < len(model.nodes) {
				if cur == node_idx {
					hit = true
					break
				}
				cur = model.nodes[cur].parent_node
			}
			if hit {
				covered = true
				break
			}
		}
		if !covered { return false }
	}
	return true
}

app_w_select_begin :: proc(app: ^App_State) {
	app.w_select = W_Select_State{
		active        = true,
		base_selected = app.selected_parts,
		cur_node      = max(u32),
		radius_mm     = 50.0,
	}
	snap := app_get_snapshot(app)
	if snap == nil { return }
	model := &snap.model
	limit := min(len(model.bodies), MAX_SELECTED_PARTS)

	has_b := false
	bmin, bmax: Vec3_f64
	for bi in 0 ..< limit {
		if !app.selected_parts[bi] { continue }
		b := model.bodies[bi]
		if !has_b {
			bmin = b.bbox_min
			bmax = b.bbox_max
			has_b = true
		} else {
			for k in 0 ..< 3 {
				bmin[k] = min(bmin[k], b.bbox_min[k])
				bmax[k] = max(bmax[k], b.bbox_max[k])
			}
		}
	}
	if has_b {
		app.w_select.origin_mm = (bmin + bmax) * 0.5
		d := bmax - bmin
		diag := math.sqrt(d.x * d.x + d.y * d.y + d.z * d.z)
		app.w_select.radius_mm = max(f64(10.0), diag * 0.5)
	}

	if len(model.nodes) > 0 {
		sel_cnt := 0
		first_leaf := max(u32)
		for nd, ni in model.nodes {
			if (nd.flags & BRP0_NODE_FLAG_LEAF) != 0 && nd.display_body_id != max(u32) && int(nd.display_body_id) < MAX_SELECTED_PARTS {
				if app.selected_parts[nd.display_body_id] {
					if sel_cnt == 0 { first_leaf = u32(ni) }
					sel_cnt += 1
				}
			}
		}
		if sel_cnt == 1 {
			app.w_select.cur_node = first_leaf
		} else if sel_cnt > 1 && first_leaf != max(u32) {
			cur := model.nodes[first_leaf].parent_node
			for cur != max(u32) && int(cur) < len(model.nodes) {
				if app_node_covers_selected_bodies(model, cur, &app.selected_parts) {
					app.w_select.cur_node = cur
					break
				}
				cur = model.nodes[cur].parent_node
			}
		}
	}
}

app_w_select_begin_vector :: proc(app: ^App_State) {
	app.w_select = W_Select_State{
		active            = true,
		in_vector         = true,
		cur_node          = max(u32),
		radius_mm         = 50.0,
		vec_cur_parent_id = FLAT_ITEM_NONE,
	}
	vs := &app.vector_space
	b: BBox2_f64
	init := false
	sel_cnt := 0
	first_sel_id := FLAT_ITEM_NONE
	common_parent := FLAT_ITEM_NONE
	common_init := false

	for &it in vs.items {
		if !it.selected { continue }
		sel_cnt += 1
		if first_sel_id == FLAT_ITEM_NONE { first_sel_id = it.id }
		if it.kind == .Group {
			app.w_select.vec_base_kinds[int(Flat_Item_Kind.Part)] = true
		} else {
			app.w_select.vec_base_kinds[int(it.kind)] = true
		}
		if fb, has_fb := flat_item_world_bbox_mm(vs, &it); has_fb {
			bbox2_expand_point(&b, fb.min, &init)
			bbox2_expand_point(&b, fb.max, &init)
		}
		if !common_init {
			common_parent = it.parent_id
			common_init = true
		} else if it.parent_id != common_parent {
			common_parent = FLAT_ITEM_NONE
		}
	}
	if init {
		app.w_select.vec_origin_mm = (b.min + b.max) * 0.5
		d := b.max - b.min
		app.w_select.radius_mm = max(f64(10.0), math.hypot(d.x, d.y) * 0.5)
	}
	if sel_cnt == 1 {
		app.w_select.vec_cur_parent_id = first_sel_id
	} else if common_parent != FLAT_ITEM_NONE {
		app.w_select.vec_cur_parent_id = common_parent
	}
}

app_apply_vector_radius_selection :: proc(app: ^App_State, origin_mm: Vec2_f64, radius_mm: f64) -> int {
	vs := &app.vector_space
	any_kind := false
	for k in 0 ..< 4 {
		if app.w_select.vec_base_kinds[k] { any_kind = true; break }
	}
	r2 := radius_mm * radius_mm
	vs.selected_item = FLAT_ITEM_NONE
	sel_cnt := 0
	for &it in vs.items {
		it.selected = false
		if it.kind == .Group { continue }
		if any_kind ? !app.w_select.vec_base_kinds[int(it.kind)] : (it.kind != .Part) {
			continue
		}
		fb, has_fb := flat_item_world_bbox_mm(vs, &it)
		if !has_fb { continue }
		dx := max(f64(0), max(fb.min.x - origin_mm.x, origin_mm.x - fb.max.x))
		dy := max(f64(0), max(fb.min.y - origin_mm.y, origin_mm.y - fb.max.y))
		if dx * dx + dy * dy <= r2 {
			it.selected = true
			if vs.selected_item == FLAT_ITEM_NONE { vs.selected_item = it.id }
			sel_cnt += 1
		}
	}
	return sel_cnt
}

app_apply_radius_selection :: proc(app: ^App_State, origin_mm: Vec3_f64, radius_mm: f64) -> int {
	snap := app_get_snapshot(app)
	if snap == nil { return 0 }
	r2 := radius_mm * radius_mm
	limit := min(len(snap.model.bodies), MAX_SELECTED_PARTS)
	for bi in 0 ..< limit {
		if app_is_body_hidden_in_design(app, u32(bi)) {
			app.selected_parts[bi] = false
			continue
		}
		b := snap.model.bodies[bi]
		d2: f64 = 0
		for k in 0 ..< 3 {
			v := origin_mm[k]
			if v < b.bbox_min[k] {
				diff := b.bbox_min[k] - v
				d2 += diff * diff
			} else if v > b.bbox_max[k] {
				diff := v - b.bbox_max[k]
				d2 += diff * diff
			}
		}
		app.selected_parts[bi] = (d2 <= r2)
	}
	app_update_selected_face_from_parts(app)
	return app_selected_part_count(app)
}

app_has_selected_flat_part :: proc(app: ^App_State) -> bool {
	for &it in app.vector_space.items {
		if it.kind == .Part && it.selected {
			return true
		}
	}
	return false
}

app_fill_selected_flat_targets :: proc(app: ^App_State, model: ^BRP0_Model, sel_bodies: []bool) {
	seen_comp := make([]bool, len(model.components), context.temp_allocator)
	for &it in app.vector_space.items {
		if it.kind != .Part || !it.selected { continue }
		tok := flat_item_token(&app.vector_space, &it)
		ci := -1
		if len(tok) > 0 {
			ci = brep_find_component_by_token(model, tok)
		}
		if ci < 0 && it.source_comp_idx != max(u32) && int(it.source_comp_idx) < len(model.components) {
			ci = int(it.source_comp_idx)
		}
		if ci >= 0 && ci < len(model.components) {
			if seen_comp[ci] { continue }
			seen_comp[ci] = true
			if it.source_body_id != max(u32) && int(it.source_body_id) < len(sel_bodies) &&
			   !brep_body_is_flat_only(model, it.source_body_id) && model.bodies[it.source_body_id].component_idx == u32(ci) {
				sel_bodies[it.source_body_id] = true
			} else {
				for bi in 0 ..< len(sel_bodies) {
					if !brep_body_is_flat_only(model, u32(bi)) && model.bodies[bi].component_idx == u32(ci) {
						sel_bodies[bi] = true
						break
					}
				}
			}
		} else if it.source_body_id != max(u32) && int(it.source_body_id) < len(sel_bodies) && !brep_body_is_flat_only(model, it.source_body_id) {
			sel_bodies[it.source_body_id] = true
		}
	}
}

app_selected_part_count :: proc(app: ^App_State) -> int {
	snap := app_get_snapshot(app)
	if snap == nil { return 0 }
	cnt := 0
	limit := min(len(snap.model.bodies), MAX_SELECTED_PARTS)
	for i in 0 ..< limit {
		if app.selected_parts[i] { cnt += 1 }
	}
	return cnt
}

app_clear_part_selection :: proc(app: ^App_State) {
	for i in 0 ..< MAX_SELECTED_PARTS { app.selected_parts[i] = false }
	app.selected_face = max(u32)
}

app_is_same_design_update :: proc(old_snap, new_snap: ^Render_Snapshot) -> bool {
	if old_snap == nil || new_snap == nil { return false }
	a := old_snap.source_label
	b := new_snap.source_label
	if a == b { return true }
	if (a == "cabinet_v1" && b == "cabinet_v2") || (a == "cabinet_v2" && b == "cabinet_v1") { return true }
	if (a == "fusion_v1" && b == "fusion_v2") || (a == "fusion_v2" && b == "fusion_v1") { return true }
	// Recognize Fusion/BRP0 revisions sharing at least one persistent Component.entityToken
	if len(old_snap.model.components) > 0 && len(new_snap.model.components) > 0 {
		for ci in 0 ..< len(new_snap.model.components) {
			tok := brep_component_token(&new_snap.model, ci)
			if len(tok) > 0 && brep_find_component_by_token(&old_snap.model, tok) >= 0 {
				return true
			}
		}
	}
	return false
}

app_publish_snapshot :: proc(
	app: ^App_State,
	new_snap: ^Render_Snapshot,
	keep_prev_for_diff: bool = true,
	record_pre_update_version: bool = false,
) {
	if record_pre_update_version && keep_prev_for_diff && new_snap != nil && app_get_snapshot(app) != nil {
		lbl := fmt.tprintf("Before update: %s", new_snap.source_label)
		_ = app_create_version_entry(app, .Pre_Fusion_Update, lbl)
	}
	app.flat_prompt = Flat_Prompt_State{}
	app.flat_face_select_active = false
	app.flat_face_select_dirty = false
	app.visual_mode = false
	app.w_select = W_Select_State{}
	old := intrinsics.atomic_exchange_explicit(&app.snapshot, new_snap, .Acq_Rel)
	if new_snap == nil {
		app.curr_blob_id = 0
		app.prev_blob_id = 0
		for i in 0 ..< MAX_SELECTED_PARTS { app.hidden_parts[i] = false }
		app_collapse_all_outliner_nodes(app)
		if old != nil { snapshot_destroy(old, app.allocator) }
		if app.prev_snapshot != nil { snapshot_destroy(app.prev_snapshot, app.allocator); app.prev_snapshot = nil }
		diff_destroy(&app.diff)
		return
	}
	app_collapse_all_outliner_nodes(app)
	new_blob_id := app_register_brep_blob(app, new_snap.model.raw, new_snap.source_label)
	if keep_prev_for_diff && old != nil {
		app.prev_blob_id = app.curr_blob_id
		app.curr_blob_id = new_blob_id
		if app.prev_snapshot != nil { snapshot_destroy(app.prev_snapshot, app.allocator) }
		app.prev_snapshot = old
		diff_destroy(&app.diff)
		app.diff = diff_compute(app.prev_snapshot, new_snap, &app.vector_space, app.allocator)
		vector_space_apply_model_diff(&app.vector_space, new_snap, &app.diff)
		app_sync_hidden_to_laid(app)
		if app.diff.active && app.diff.active_change >= 0 && app.diff.active_change < len(app.diff.changes) {
			app_focus_diff_change(app, app.diff.active_change)
		}
		if app.diff.active && len(app.diff.changes) > 0 {
			app_open_and_focus_diff_solver(app)
		}
	} else {
		app.prev_blob_id = 0
		app.curr_blob_id = new_blob_id
		for i in 0 ..< MAX_SELECTED_PARTS { app.hidden_parts[i] = false }
		if old != nil { snapshot_destroy(old, app.allocator) }
		if app.prev_snapshot != nil { snapshot_destroy(app.prev_snapshot, app.allocator); app.prev_snapshot = nil }
		diff_destroy(&app.diff)
		vector_space_clear(&app.vector_space)
		version_store_clear(&app.versions)
		app_close_auto_diff_solver(app)
	}
}

app_open_and_focus_diff_solver :: proc(app: ^App_State) {
	if pid, ti, ok := panel_find_view(&app.panels, .Diff_Inspector); ok {
		if pid != PANEL_NULL && int(pid) < PANEL_POOL_MAX {
			app.panels.nodes[pid].selected_tab = ti
			app.panels.focused = pid
		}
		return
	}
	target := PANEL_NULL
	if ipid, _, ok_i := panel_find_view(&app.panels, .Inspector); ok_i {
		target = ipid
	} else if panel_is_leaf(&app.panels, app.panels.focused) {
		target = app.panels.focused
	} else {
		target = panel_first_leaf(&app.panels, app.panels.root)
	}
	if target != PANEL_NULL {
		tab := Panel_Tab{view_id = panel_next_view_id(&app.panels), kind = .Diff_Inspector}
		if panel_add_tab(&app.panels, target, tab, true) {
			app.panels.focused = target
			app.diff_panel_auto_opened = true
		}
	}
}

app_close_auto_diff_solver :: proc(app: ^App_State) {
	if !app.diff_panel_auto_opened { return }
	defer app.diff_panel_auto_opened = false
	pid, ti, ok := panel_find_view(&app.panels, .Diff_Inspector)
	if !ok || !panel_is_leaf(&app.panels, pid) { return }
	n := &app.panels.nodes[pid]
	if n.tab_count > 1 {
		_ = panel_close_tab(&app.panels, pid, ti)
		if ipid, iti, ok_i := panel_find_view(&app.panels, .Inspector); ok_i && ipid == pid {
			app.panels.nodes[pid].selected_tab = iti
		}
	}
}

app_last_project_config_path :: proc(allocator := context.temp_allocator) -> (path: string, ok: bool) {
	appdata := os.get_env("APPDATA", context.temp_allocator)
	if len(appdata) == 0 {
		return "", false
	}
	dir, derr := filepath.join({appdata, "PlyPilot"}, context.temp_allocator)
	if derr != nil { return "", false }
	out_p, perr := filepath.join({dir, "last_project.txt"}, allocator)
	return out_p, perr == nil
}

app_save_last_project_path :: proc(path: string) {
	if len(path) == 0 { return }
	cfg_path, ok := app_last_project_config_path(context.temp_allocator)
	if !ok { return }
	if dir := filepath.dir(cfg_path); len(dir) > 0 {
		_ = os.make_directory_all(dir)
	}
	_ = os.write_entire_file(cfg_path, transmute([]u8)path)
}

app_load_last_project_path :: proc(allocator := context.temp_allocator) -> (path: string, ok: bool) {
	cfg_path, ok_cfg := app_last_project_config_path(context.temp_allocator)
	if !ok_cfg || !os.is_file(cfg_path) {
		return "", false
	}
	raw, rerr := os.read_entire_file(cfg_path, context.temp_allocator)
	if rerr != nil || len(raw) == 0 {
		return "", false
	}
	trimmed := strings.trim_space(string(raw))
	if len(trimmed) == 0 || !os.is_file(trimmed) {
		return "", false
	}
	f, oerr := os.open(trimmed)
	if oerr != nil {
		return "", false
	}
	defer os.close(f)
	hdr: [4]u8
	n, _ := os.read(f, hdr[:])
	if n != 4 || (cast(^u32)&hdr[0])^ != PLYP_MAGIC {
		return "", false
	}
	return strings.clone(trimmed, allocator), true
}

app_set_project_path :: proc(app: ^App_State, path: string) {
	n := min(len(path), len(app.project_path))
	if n > 0 { mem.copy(&app.project_path[0], raw_data(path), n) }
	app.project_path_len = n
	if !app.headless && n > 0 {
		app_save_last_project_path(string(app.project_path[:n]))
	}
}

app_get_project_path :: proc(app: ^App_State) -> string {
	return string(app.project_path[:app.project_path_len])
}

app_project_is_dirty :: proc(app: ^App_State) -> bool {
	if app.undo_cursor < 0 || app.undo_cursor >= len(app.undo_stack) { return false }
	return app.undo_stack[app.undo_cursor].gen != app.saved_entry_gen
}

app_find_brep_blob :: proc(app: ^App_State, id: u32) -> ^BRep_Blob_Entry {
	if id == 0 { return nil }
	for &b in app.brep_blobs {
		if b.id == id { return &b }
	}
	return nil
}

app_register_brep_blob :: proc(app: ^App_State, raw: []u8, label: string) -> u32 {
	if len(raw) == 0 { return 0 }
	h := hash_bytes_simd(raw)
	for b in app.brep_blobs {
		if b.hash == h && len(b.bytes) == len(raw) && mem.compare(b.bytes, raw) == 0 {
			return b.id
		}
	}
	buf, aerr := mem.alloc_bytes(len(raw), 8, app.allocator)
	if aerr != .None { return 0 }
	mem.copy(raw_data(buf), raw_data(raw), len(raw))
	app.next_blob_id += 1
	id := app.next_blob_id
	append(&app.brep_blobs, BRep_Blob_Entry{
		id    = id,
		hash  = h,
		label = strings.clone(label, app.allocator),
		bytes = buf,
	})
	return id
}

app_prune_unused_resources :: proc(app: ^App_State, compact_proj_always := false) {
	// Never free blobs or compact pools while an async worker reads zero-copy blob slices
	if app.async_save.in_flight || app.async_load.in_flight {
		return
	}

	// 1. Prune unused B-rep blobs (referenced by live state, Undo_Stack, or Version_Store)
	for i := len(app.brep_blobs) - 1; i >= 0; i -= 1 {
		id := app.brep_blobs[i].id
		used := (id == app.curr_blob_id || id == app.prev_blob_id) || version_store_uses_blob(&app.versions, id)
		if !used {
			for u in app.undo_stack {
				if u.curr_blob_id == id || u.prev_blob_id == id {
					used = true
					break
				}
			}
		}
		if !used {
			if len(app.brep_blobs[i].label) > 0 { delete(app.brep_blobs[i].label, app.allocator) }
			if len(app.brep_blobs[i].bytes) > 0 { mem.free(raw_data(app.brep_blobs[i].bytes), app.allocator) }
			ordered_remove(&app.brep_blobs, i)
		}
	}

	// 2. Prune unreferenced projections in Proj_Pool (SIMD scan over live, undo, and Version_Store refs)
	pp := &app.vector_space.proj_pool
	n_proj := len(pp.ids)
	if n_proj > 0 {
		marks := make([]u8, n_proj, context.temp_allocator)
		mark_id :: proc(pp: ^Proj_Pool, marks: []u8, pid: u32) {
			if pid == PROJ_ID_NONE || int(pid) >= len(pp.id_to_slot) { return }
			slot := int(pp.id_to_slot[pid])
			if slot >= 0 && slot < len(marks) {
				marks[slot] = 1
			}
		}
		for it in app.vector_space.items {
			if it.kind == .Part {
				mark_id(pp, marks, it.proj_id)
				mark_id(pp, marks, it.prev_proj_id)
				mark_id(pp, marks, it.pending_proj_id)
			}
		}
		for u in app.undo_stack {
			for it in u.items {
				mark_id(pp, marks, it.proj_id)
				mark_id(pp, marks, it.prev_proj_id)
				mark_id(pp, marks, it.pending_proj_id)
			}
		}
		version_store_mark_proj_refs(&app.versions, pp.id_to_slot[:], marks)

		dead_cnt := 0
		for m in marks {
			if m == 0 { dead_cnt += 1 }
		}
		if dead_cnt > 0 && (compact_proj_always || dead_cnt >= 32 || dead_cnt * 2 >= n_proj) {
			proj_pool_compact(pp, marks)
		}
	}
}

app_clear_undo_history :: proc(app: ^App_State) {
	for u in app.undo_stack {
		if len(u.items) > 0 { delete(u.items, app.allocator) }
	}
	clear(&app.undo_stack)
	app.undo_cursor = -1
	app.saved_entry_gen = 0
	for b in app.brep_blobs {
		if len(b.label) > 0 { delete(b.label, app.allocator) }
		if len(b.bytes) > 0 { mem.free(raw_data(b.bytes), app.allocator) }
	}
	clear(&app.brep_blobs)
	app.next_blob_id = 0
	app.curr_blob_id = 0
	app.prev_blob_id = 0
}

app_capture_version_meta :: proc(app: ^App_State) -> Version_Meta {
	last_str := string(app.last_file_path[:app.last_file_len])
	meta := Version_Meta{
		pan_mm             = app.vector_space.pan_mm,
		camera             = pack_orbit_camera(app.camera),
		selected_face      = app.selected_face,
		next_item_id       = app.vector_space.next_item_id,
		next_part_group_id = app.vector_space.next_part_group_id,
		selected_item      = app.vector_space.selected_item,
		last_file_str_id   = str_pool_intern(&app.vector_space.str_pool, last_str),
		zoom               = app.vector_space.zoom,
		diff_active        = app.diff.active ? 1 : 0,
		diff_mode          = u8(app.diff.mode),
		has_hidden         = 1,
	}
	#assert(MAX_BODY_FLAGS % 8 == 0)
	for i in 0 ..< MAX_BODY_FLAGS {
		if app.selected_parts[i] { meta.selected_bits[i >> 3] |= u8(1) << u8(i & 7) }
		if app.hidden_parts[i]   { meta.hidden_bits[i >> 3]   |= u8(1) << u8(i & 7) }
	}
	return meta
}

app_apply_version_meta :: proc(app: ^App_State, meta: Version_Meta, has_prev_snap: bool, restore_camera: bool = true) {
	app.selected_face = meta.selected_face
	for i in 0 ..< MAX_BODY_FLAGS {
		app.selected_parts[i] = (meta.selected_bits[i >> 3] & (u8(1) << u8(i & 7))) != 0
		if meta.has_hidden != 0 {
			app.hidden_parts[i] = (meta.hidden_bits[i >> 3] & (u8(1) << u8(i & 7))) != 0
		}
	}
	if restore_camera {
		app.camera = unpack_orbit_camera(meta.camera)
		app.vector_space.pan_mm = meta.pan_mm
		app.vector_space.zoom = meta.zoom
	}
	app_set_last_file(app, str_pool_get(&app.vector_space.str_pool, meta.last_file_str_id))
	app.vector_space.next_item_id = meta.next_item_id
	app.vector_space.next_part_group_id = meta.next_part_group_id
	app.vector_space.selected_item = meta.selected_item
	app.vector_space.hovered_item = FLAT_ITEM_NONE
	app.diff.mode = Diff_Mode(meta.diff_mode)
	app.diff.active = has_prev_snap ? (meta.diff_active != 0) : false
	if meta.has_hidden == 0 {
		app_sync_hidden_to_laid(app)
	}
}

app_create_version_entry :: proc(app: ^App_State, trigger: Version_Trigger, label: string) -> u32 {
	meta := app_capture_version_meta(app)
	ts := app.headless ? i64(0) : time.time_to_unix(time.now())
	return version_store_append(
		&app.versions,
		&app.vector_space,
		meta,
		app.curr_blob_id,
		app.prev_blob_id,
		trigger,
		label,
		ts,
	)
}

app_pack_live_items :: proc(vs: ^Vector_Space_State, allocator := context.allocator) -> []Packed_Flat_Item {
	n := len(vs.items)
	if n == 0 {
		return nil
	}
	out := make([]Packed_Flat_Item, n, allocator)
	for it, i in vs.items {
		out[i] = pack_flat_item(it)
	}
	return out
}

app_push_undo_snapshot :: proc(app: ^App_State, set_as_clean_baseline := false) {
	// Discard redo tail if branching from an earlier history point
	if app.undo_cursor + 1 < len(app.undo_stack) {
		for i := app.undo_cursor + 1; i < len(app.undo_stack); i += 1 {
			if len(app.undo_stack[i].items) > 0 {
				delete(app.undo_stack[i].items, app.allocator)
			}
		}
		resize(&app.undo_stack, app.undo_cursor + 1)
	}

	meta := app_capture_version_meta(app)
	packed_items := app_pack_live_items(&app.vector_space, app.allocator)
	app.next_undo_gen += 1
	entry := Undo_Entry{
		gen               = app.next_undo_gen,
		meta              = meta,
		curr_blob_id      = app.curr_blob_id,
		prev_blob_id      = app.prev_blob_id,
		active_version_id = app.versions.active_id,
		items             = packed_items,
	}
	append(&app.undo_stack, entry)

	if len(app.undo_stack) > MAX_UNDO_ENTRIES {
		excess := len(app.undo_stack) - MAX_UNDO_ENTRIES
		for i in 0 ..< excess {
			if len(app.undo_stack[i].items) > 0 {
				delete(app.undo_stack[i].items, app.allocator)
			}
		}
		for i in excess ..< len(app.undo_stack) {
			app.undo_stack[i - excess] = app.undo_stack[i]
		}
		resize(&app.undo_stack, MAX_UNDO_ENTRIES)
	}

	app.undo_cursor = len(app.undo_stack) - 1
	if set_as_clean_baseline {
		app.saved_entry_gen = entry.gen
	}
	app_prune_unused_resources(app)
}

app_record_undo_after_model_load :: proc(app: ^App_State) {
	if app.restoring_undo { return }
	is_initial := len(app.undo_stack) == 0
	app_push_undo_snapshot(app, is_initial)
}

app_restore_undo_entry :: proc(app: ^App_State, target_idx: int) -> bool {
	if target_idx < 0 || target_idx >= len(app.undo_stack) {
		return false
	}
	entry := app.undo_stack[target_idx]
	was_diff_active := app.diff.active
	app.restoring_undo = true
	defer app.restoring_undo = false

	blobs_changed := (entry.curr_blob_id != app.curr_blob_id || entry.prev_blob_id != app.prev_blob_id)
	new_curr: ^Render_Snapshot = nil
	new_prev: ^Render_Snapshot = nil

	if blobs_changed {
		if entry.curr_blob_id != 0 {
			cb := app_find_brep_blob(app, entry.curr_blob_id)
			if cb == nil { return false }
			app.next_gen += 1
			s, err := snapshot_create_from_bytes(cb.bytes, app.next_gen, cb.label, &app.pool, app.allocator)
			if err != .None { return false }
			new_curr = s
		}
		if entry.prev_blob_id != 0 {
			pb := app_find_brep_blob(app, entry.prev_blob_id)
			if pb == nil {
				if new_curr != nil { snapshot_destroy(new_curr, app.allocator) }
				return false
			}
			app.next_gen += 1
			s, err := snapshot_create_from_bytes(pb.bytes, app.next_gen, pb.label, &app.pool, app.allocator)
			if err != .None {
				if new_curr != nil { snapshot_destroy(new_curr, app.allocator) }
				return false
			}
			new_prev = s
		}
	}

	// Fast POD item restore (zero serialization / deserialization)
	clear(&app.vector_space.items)
	reserve(&app.vector_space.items, len(entry.items))
	for p in entry.items {
		append(&app.vector_space.items, unpack_flat_item(p))
	}

	if blobs_changed {
		old_curr := intrinsics.atomic_exchange_explicit(&app.snapshot, new_curr, .Acq_Rel)
		if old_curr != nil { snapshot_destroy(old_curr, app.allocator) }
		if app.prev_snapshot != nil { snapshot_destroy(app.prev_snapshot, app.allocator) }
		app.prev_snapshot = new_prev
		diff_destroy(&app.diff)
		if new_curr != nil && new_prev != nil {
			app.diff = diff_compute(new_prev, new_curr, &app.vector_space, app.allocator)
		}
		app.curr_blob_id = entry.curr_blob_id
		app.prev_blob_id = entry.prev_blob_id
		app_collapse_all_outliner_nodes(app)
	}

	app_apply_version_meta(app, entry.meta, app.prev_snapshot != nil, false)
	vector_space_recompute_ids(&app.vector_space)
	if entry.active_version_id == 0 || version_store_find(&app.versions, entry.active_version_id) >= 0 {
		app.versions.active_id = entry.active_version_id
	}

	app_reconcile_diff_after_restore(app)
	if !was_diff_active && app.diff.active && len(app.diff.changes) > 0 {
		app_open_and_focus_diff_solver(app)
	} else if was_diff_active && !app.diff.active {
		app_close_auto_diff_solver(app)
	}

	// Clamp selection against active snapshot
	if snap := app_get_snapshot(app); snap != nil {
		if app.selected_face != max(u32) && int(app.selected_face) >= len(snap.model.faces) {
			app.selected_face = max(u32)
		}
		for i in len(snap.model.bodies) ..< MAX_SELECTED_PARTS {
			app.selected_parts[i] = false
		}
	} else {
		app_clear_part_selection(app)
	}

	app.undo_cursor = target_idx
	app.flat_prompt = Flat_Prompt_State{}
	app.flat_face_select_active = false
	app.flat_face_select_dirty = false
	app.vec_transform_active = false
	app.vec_transform_rotating = false
	app.vec_transform_standalone_rot = false
	app.vec_transform_mode = .Move
	app.vec_axis_lock = .None
	app.vec_transform_ephemeral = false
	app.vec_align = Vec_Align_State{}
	app.vec_rot_align = Vec_Rot_Align_State{}
	app.vec_pattern = Vec_Pattern_State{}
	app.hovered_face = max(u32)
	app.hovered_body = max(u32)
	app.needs_redraw = true
	return true
}

app_is_model_load_command :: proc(cmd: Command) -> bool {
	#partial switch _ in cmd {
	case Cmd_Load_Sample, Cmd_Load_File, Cmd_Ingest_Buffer:
		return true
	}
	return false
}

app_command_should_record_undo :: proc(app: ^App_State, cmd: Command) -> bool {
	switch c in cmd {
	case Cmd_Load_Sample, Cmd_Load_File:
		return app.headless
	case Cmd_Ingest_Buffer, Cmd_Accept_Diff, Cmd_Sync_Updated_Flats, Cmd_Offset_Thickness,
	     Cmd_Resolve_Diff_Accept, Cmd_Resolve_Diff_Keep_Old, Cmd_Resolve_Diff_Delete_Vector,
	     Cmd_Resolve_Diff_Keep_Detached, Cmd_Resolve_Diff_Relink, Cmd_Resolve_Diff_Send_Flat:
		return true
	case Cmd_Restore_Version:
		return app.headless
	case Cmd_Send_Flat:
		return !app.flat_prompt.active
	case Cmd_Duplicate_Selected_Flats:
		return !c.ephemeral
	case Cmd_Add_Label:
		return !c.ephemeral
	case Cmd_Remove_Flat, Cmd_Translate_Selected_Flats, Cmd_Rotate_Selected_Flats,
	     Cmd_Add_Sheet, Cmd_Resize_Sheet, Cmd_Set_Sheet_Rank,
	     Cmd_Set_Label_Height, Cmd_Set_Label_Anchor, Cmd_Set_Flat_Parent,
	     Cmd_Set_Flat_Transform, Cmd_Delete_Selected_Flats, Cmd_Flip_Flat_Side, Cmd_Set_Flat_Face,
	     Cmd_Align_Selected_Flats, Cmd_Pattern_Selected_Flats,
	     Cmd_Toggle_Hide_Selected, Cmd_Isolate_Selection,
	     Cmd_Show_All, Cmd_Isolate_Laid, Cmd_Isolate_Unlaid:
		return true
	case Cmd_Undo, Cmd_Redo, Cmd_Save_Project, Cmd_Load_Project, Cmd_Create_Version, Cmd_Delete_Version, Cmd_Reload_Model,
	     Cmd_Save_BRP0, Cmd_Export_SVG, Cmd_Export_DXF, Cmd_Select_Face, Cmd_Select_Part, Cmd_Clear_Selection,
	     Cmd_Select_All_Parts, Cmd_Select_Flat, Cmd_Box_Select,
	     Cmd_Set_Diff_Mode, Cmd_Select_Diff_Change, Cmd_Next_Diff_Change, Cmd_Prev_Diff_Change,
	     Cmd_Begin_Relink_Picker, Cmd_Cancel_Relink_Picker,
	     Cmd_Split_Panel, Cmd_Close_Panel, Cmd_Resize_Split, Cmd_Select_Tab,
	     Cmd_Move_Tab, Cmd_Dock_Tab_Split, Cmd_Close_Tab, Cmd_Focus_Panel,
	     Cmd_Focus_Panel_Cycle, Cmd_Focus_Panel_Dir, Cmd_Toggle_Zoom_Panel,
	     Cmd_Open_View, Cmd_Toggle_Tab_Bar_Side, Cmd_Toggle_Pane_Search,
	     Cmd_Reset_Layout, Cmd_Set_Camera, Cmd_Orbit_Camera, Cmd_Pan_Camera,
	     Cmd_Zoom_Camera, Cmd_Reset_Camera, Cmd_Frame_Selection, Cmd_Pan_Zoom_Vector,
	     Cmd_Set_Font_Size, Cmd_Open_Palette, Cmd_Begin_KB_Insert,
	     Cmd_Dismiss_Flat_Prompt, Cmd_Select_Node, Cmd_Toggle_Outliner_Section,
	     Cmd_Collapse_All_Child_Nodes,
	     Cmd_Hierarchy_Select_Step, Cmd_Enter_Radius_Select, Cmd_Select_Radius,
	     Cmd_Begin_Flat_Face_Select, Cmd_Stop_Flat_Face_Select,
	     Cmd_Render_PNG:
		return false
	}
	return false
}

app_init :: proc(
	app: ^App_State,
	headless: bool,
	server_port: u16,
	wake_proc: Wake_UI_Proc = nil,
	wake_ctx: rawptr = nil,
	out_dir: string = "build/out",
	allocator := context.allocator,
) -> bool {
	app^ = App_State{
		allocator     = allocator,
		headless      = headless,
		out_dir       = out_dir,
		camera        = camera_default(),
		selected_face = max(u32),
		hovered_face  = max(u32),
		hovered_body  = max(u32),
		cmd_queue     = make([dynamic]Command, 0, 32, allocator),
		brep_blobs    = make([dynamic]BRep_Blob_Entry, 0, 4, allocator),
		undo_stack    = make([dynamic]Undo_Entry, 0, 32, allocator),
		undo_cursor   = -1,
	}

	panel_tree_init_default(&app.panels)
	vector_space_init(&app.vector_space, allocator)
	version_store_init(&app.versions, allocator)

	lane_cnt := headless ? 2 : 0
	if !worker_pool_init(&app.pool, lane_cnt, wake_proc, wake_ctx, allocator) {
		version_store_destroy(&app.versions)
		vector_space_destroy(&app.vector_space)
		delete(app.undo_stack)
		delete(app.brep_blobs)
		delete(app.cmd_queue)
		return false
	}
	if !ui_init(&app.ui) {
		worker_pool_destroy(&app.pool)
		version_store_destroy(&app.versions)
		vector_space_destroy(&app.vector_space)
		delete(app.undo_stack)
		delete(app.brep_blobs)
		delete(app.cmd_queue)
		return false
	}
	if !headless || server_port == 0 {
		_ = ingest_server_start(&app.server, server_port, wake_proc, wake_ctx, allocator)
	}

	app_set_status(app, "Ready")
	return true
}

async_load_cleanup_unconsumed :: proc(st: ^Async_Load_State, alloc: mem.Allocator) {
	if st.result_snap != nil {
		snapshot_destroy(st.result_snap, alloc)
		st.result_snap = nil
	}
	if st.result_prev_snap != nil {
		snapshot_destroy(st.result_prev_snap, alloc)
		st.result_prev_snap = nil
	}
	if st.input_buf != nil {
		delete(st.input_buf, alloc)
		st.input_buf = nil
	}
	if st.prev_input_buf != nil {
		delete(st.prev_input_buf, alloc)
		st.prev_input_buf = nil
	}
	if st.result_file_raw != nil {
		delete(st.result_file_raw, alloc)
		st.result_file_raw = nil
	}
	if st.result_blobs != nil {
		delete(st.result_blobs)
		st.result_blobs = nil
	}
	if st.has_result_vs {
		vector_space_destroy(&st.result_vs)
		st.has_result_vs = false
	}
	if st.has_result_versions {
		version_store_destroy(&st.result_versions)
		st.has_result_versions = false
	}
	diff_destroy(&st.result_diff)
	st^ = Async_Load_State{}
}

async_save_cleanup_unconsumed :: proc(st: ^Async_Save_State, alloc: mem.Allocator) {
	if len(st.spmd_job.out_buf) > 0 {
		delete(st.spmd_job.out_buf, alloc)
		st.spmd_job.out_buf = nil
	}
	if len(st.items) > 0 {
		delete(st.items, alloc)
		st.items = nil
	}
	if st.blobs != nil {
		delete(st.blobs)
		st.blobs = nil
	}
	if st.str_pool.allocator.procedure != nil {
		str_pool_destroy(&st.str_pool)
	}
	if st.proj_pool.allocator.procedure != nil {
		proj_pool_destroy(&st.proj_pool)
	}
	if st.versions.allocator.procedure != nil {
		version_store_destroy(&st.versions)
	}
	st^ = Async_Save_State{}
}

app_destroy :: proc(app: ^App_State) {
	ingest_server_stop(&app.server)
	worker_pool_destroy(&app.pool)
	async_load_cleanup_unconsumed(&app.async_load, app.allocator)
	async_save_cleanup_unconsumed(&app.async_save, app.allocator)
	render_destroy(&app.renderer)
	app_publish_snapshot(app, nil, false)
	app_clear_undo_history(app)
	delete(app.undo_stack)
	delete(app.brep_blobs)
	version_store_destroy(&app.versions)
	vector_space_destroy(&app.vector_space)
	ui_destroy(&app.ui)
	delete(app.cmd_queue)
}

app_is_loading :: proc(app: ^App_State) -> bool {
	return app.async_load.in_flight || app.async_save.in_flight || worker_pool_active_job(&app.pool) != .None
}

app_has_completed_async_load :: proc(app: ^App_State) -> bool {
	return intrinsics.atomic_load_explicit(&app.async_load.done, .Acquire)
}

app_has_completed_async_save :: proc(app: ^App_State) -> bool {
	return intrinsics.atomic_load_explicit(&app.async_save.done, .Acquire)
}

app_build_sample_bytes :: proc(name: string, allocator := context.temp_allocator) -> []u8 {
	if name == "cabinet_v1" || name == "cabinet" {
		return brep_build_sample_assembly(1, allocator)
	} else if name == "cabinet_v2" {
		return brep_build_sample_assembly(2, allocator)
	} else if name == "fusion_v1" {
		return brep_build_sample_fusion_design(1, allocator)
	} else if name == "fusion_v2" {
		return brep_build_sample_fusion_design(2, allocator)
	}
	w, h, t, hr, fr := f64(120.0), f64(80.0), f64(18.0), f64(14.0), f64(15.0)
	if name == "thin_bracket" { w, h, t, hr, fr = 160.0, 60.0, 6.0, 10.0, 12.0 }
	return brep_build_sample_plate(w, h, t, hr, fr, allocator)
}

snapshot_alloc_raw_only :: proc(
	raw: []u8,
	gen: u64,
	label: string,
	allocator := context.allocator,
) -> (snap: ^Render_Snapshot, err: BRP0_Load_Error) {
	if len(raw) == 0 {
		return nil, .Buffer_Too_Small
	}
	snap = new(Render_Snapshot, allocator)
	snap.generation = gen
	snap_reserve := max(uint(64 * mem.Megabyte), uint(len(raw)) * 4)
	if arena_init(&snap.arena, snap_reserve) != .None {
		free(snap, allocator)
		return nil, .Buffer_Too_Small
	}
	snap_alloc := arena_allocator(&snap.arena)
	raw_copy, aerr := mem.alloc_bytes(len(raw), 8, snap_alloc)
	if aerr != .None {
		arena_destroy(&snap.arena)
		free(snap, allocator)
		return nil, .Buffer_Too_Small
	}
	mem.copy(raw_data(raw_copy), raw_data(raw), len(raw))
	model, lerr := brep_load_from_bytes(raw_copy)
	if lerr != .None {
		arena_destroy(&snap.arena)
		free(snap, allocator)
		return nil, lerr
	}
	snap.model = model
	snap.source_label = strings.clone(label, snap_alloc)
	return snap, .None
}

spmd_async_load_job :: proc(user_data: rawptr) {
	st := cast(^Async_Load_State)user_data
	snap_u64: u64 = 0
	prev_u64: u64 = 0

	if lane_idx() == 0 {
		label := string(st.name_buf[:st.name_len])
		switch st.kind {
		case .Snapshot:
			if st.result_snap != nil {
				st.result_snap.generation = st.generation
				st.result_err = .None
				st.result_ok = true
				st.tess_jd = Tessellate_Job_Data{snapshot = st.result_snap}
				snap_u64 = u64(uintptr(st.result_snap))
			} else {
				st.result_err = .Buffer_Too_Small
				st.result_ok = false
			}

		case .Sample, .File, .Buffer:
			raw: []u8
			ok_raw := false
			switch st.kind {
			case .Sample:
				raw = app_build_sample_bytes(label, context.temp_allocator)
				ok_raw = len(raw) > 0
			case .File:
				data, rerr := os.read_entire_file(label, context.temp_allocator)
				if rerr == nil && len(data) > 0 {
					raw = data
					ok_raw = true
				}
			case .Buffer:
				raw = st.input_buf
				ok_raw = len(raw) > 0
			case .None, .Snapshot, .Project, .Restore_Version:
			}
			if ok_raw {
				snap, lerr := snapshot_alloc_raw_only(raw, st.generation, label, st.allocator)
				if lerr == .None {
					st.result_snap = snap
					st.result_err = .None
					st.result_ok = true
					st.tess_jd = Tessellate_Job_Data{snapshot = snap}
					snap_u64 = u64(uintptr(snap))
				} else {
					st.result_err = lerr
					st.result_ok = false
				}
			} else {
				st.result_err = .Buffer_Too_Small
				st.result_ok = false
			}

		case .Project:
			raw, rerr := os.read_entire_file(label, st.allocator)
			if rerr != nil || len(raw) == 0 {
				if raw != nil { delete(raw, st.allocator) }
				st.result_err = .Buffer_Too_Small
				st.result_ok = false
			} else {
				st.result_file_raw = raw
				vector_space_init(&st.result_vs, st.allocator)
				st.has_result_vs = true
				version_store_init(&st.result_versions, st.allocator)
				st.has_result_versions = true
				unpack_res, ok_p := plyp_parse_and_unpack(raw, &st.result_vs, &st.result_versions, st.allocator)
				if !ok_p {
					st.result_err = .Bad_Magic
					st.result_ok = false
				} else {
					st.result_meta = unpack_res.meta
					st.result_curr_blob_id = unpack_res.curr_blob_id
					st.result_prev_blob_id = unpack_res.prev_blob_id
					st.result_blobs = unpack_res.blobs
					ok_snaps := true
					for b in st.result_blobs {
						if b.id == st.result_curr_blob_id && len(b.bytes) > 0 {
							s, lerr := snapshot_alloc_raw_only(b.bytes, st.generation, b.label, st.allocator)
							if lerr != .None {
								st.result_err = lerr
								ok_snaps = false
								break
							}
							st.result_snap = s
							st.tess_jd = Tessellate_Job_Data{snapshot = s}
							snap_u64 = u64(uintptr(s))
						}
						if b.id == st.result_prev_blob_id && len(b.bytes) > 0 {
							s, lerr := snapshot_alloc_raw_only(b.bytes, st.generation + 1, b.label, st.allocator)
							if lerr != .None {
								st.result_err = lerr
								ok_snaps = false
								break
							}
							st.result_prev_snap = s
							st.prev_tess_jd = Tessellate_Job_Data{snapshot = s}
							prev_u64 = u64(uintptr(s))
						}
					}
					if ok_snaps {
						st.result_ok = true
						st.result_err = .None
					} else {
						st.result_ok = false
						snap_u64 = 0
						prev_u64 = 0
					}
				}
			}

		case .Restore_Version:
			ok_snaps := true
			if len(st.input_buf) > 0 {
				s, lerr := snapshot_alloc_raw_only(st.input_buf, st.generation, label, st.allocator)
				if lerr != .None {
					st.result_err = lerr
					ok_snaps = false
				} else {
					st.result_snap = s
					st.tess_jd = Tessellate_Job_Data{snapshot = s}
					snap_u64 = u64(uintptr(s))
				}
			}
			if ok_snaps && len(st.prev_input_buf) > 0 {
				prev_lbl := string(st.prev_name_buf[:st.prev_name_len])
				s, lerr := snapshot_alloc_raw_only(st.prev_input_buf, st.generation + 1, prev_lbl, st.allocator)
				if lerr != .None {
					st.result_err = lerr
					ok_snaps = false
				} else {
					st.result_prev_snap = s
					st.prev_tess_jd = Tessellate_Job_Data{snapshot = s}
					prev_u64 = u64(uintptr(s))
				}
			}
			if ok_snaps {
				st.result_ok = true
				st.result_err = .None
			} else {
				st.result_ok = false
				snap_u64 = 0
				prev_u64 = 0
			}

		case .None:
		}
	}

	lane_sync_u64(&snap_u64, 0)
	if snap_u64 != 0 {
		snap_ptr := cast(^Render_Snapshot)uintptr(snap_u64)
		spmd_analyze_components_job(snap_ptr)
		spmd_tessellate_edges_job(&st.tess_jd)
	}
	lane_sync_u64(&prev_u64, 0)
	if prev_u64 != 0 {
		prev_ptr := cast(^Render_Snapshot)uintptr(prev_u64)
		spmd_analyze_components_job(prev_ptr)
		spmd_tessellate_edges_job(&st.prev_tess_jd)
	}
	lane_sync()
	if lane_idx() == 0 {
		if st.result_ok && (st.kind == .Project || st.kind == .Restore_Version) &&
		   st.result_snap != nil && st.result_prev_snap != nil && st.has_result_vs {
			st.result_diff = diff_compute(st.result_prev_snap, st.result_snap, &st.result_vs, st.allocator)
		}
		intrinsics.atomic_store_explicit(&st.done, true, .Release)
	}
}

spmd_async_save_project_job :: proc(user_data: rawptr) {
	st := cast(^Async_Save_State)user_data
	plyp2_serialize_spmd_proc(&st.spmd_job)
	if lane_idx() == 0 {
		path := string(st.path_buf[:st.path_len])
		if len(st.spmd_job.out_buf) > 0 {
			werr := os.write_entire_file(path, st.spmd_job.out_buf)
			if werr == nil {
				st.result_ok = true
			} else {
				st.result_ok = false
				msg := fmt.tprintf("%v", werr)
				n := min(len(msg), len(st.err_msg_buf))
				if n > 0 { mem.copy(&st.err_msg_buf[0], raw_data(msg), n) }
				st.err_msg_len = n
			}
			delete(st.spmd_job.out_buf, st.spmd_job.out_alloc)
			st.spmd_job.out_buf = nil
		} else {
			st.result_ok = false
		}
		intrinsics.atomic_store_explicit(&st.done, true, .Release)
	}
}

app_consume_async_save :: proc(app: ^App_State) {
	if !app_has_completed_async_save(app) { return }
	st := &app.async_save
	path := strings.clone(string(st.path_buf[:st.path_len]), context.temp_allocator)
	ok := st.result_ok
	saved_gen := st.saved_gen
	saved_ver := st.saved_version_id
	err_msg := strings.clone(string(st.err_msg_buf[:st.err_msg_len]), context.temp_allocator)

	async_save_cleanup_unconsumed(st, app.allocator)

	if ok {
		app_set_project_path(app, path)
		if saved_gen != 0 {
			app.saved_entry_gen = saved_gen
		}
		app_set_last_export(app, path)
		app_set_status(app, "Saved project v%d -> %s", saved_ver, path)
	} else {
		app_set_status(app, "Failed to save '%s': %s", path, err_msg)
	}
	app_prune_unused_resources(app)
	app.needs_redraw = true
}

app_dispatch_async_load_snapshot :: proc(app: ^App_State, snap: ^Render_Snapshot) -> bool {
	if snap == nil { return false }
	if app.async_load.in_flight || worker_pool_active_job(&app.pool) != .None {
		snapshot_destroy(snap, app.allocator)
		return false
	}
	app.next_gen += 1
	snap.generation = app.next_gen
	label := snap.source_label
	st := &app.async_load
	st^ = Async_Load_State{
		kind        = .Snapshot,
		in_flight   = true,
		generation  = app.next_gen,
		allocator   = app.allocator,
		result_snap = snap,
		result_ok   = true,
		tess_jd     = Tessellate_Job_Data{snapshot = snap},
	}
	n := min(len(label), len(st.name_buf))
	if n > 0 { mem.copy(&st.name_buf[0], raw_data(label), n) }
	st.name_len = n

	if !worker_pool_dispatch(&app.pool, Job_Request{kind = .Ingest_BRP0_Buf, proc_fn = spmd_async_load_job, user_data = st}) {
		snapshot_destroy(snap, app.allocator)
		st^ = Async_Load_State{}
		return false
	}
	app_set_status(app, "Loading %s...", label)
	return true
}

app_dispatch_async_load :: proc(app: ^App_State, kind: Async_Load_Kind, label: string, owned_buf: []u8 = nil) -> bool {
	if app.async_load.in_flight || worker_pool_active_job(&app.pool) != .None {
		if owned_buf != nil { delete(owned_buf, app.allocator) }
		return false
	}
	app.next_gen += 1
	st := &app.async_load
	st^ = Async_Load_State{
		kind       = kind,
		in_flight  = true,
		input_buf  = owned_buf,
		generation = app.next_gen,
		allocator  = app.allocator,
	}
	if kind == .Project {
		app.next_gen += 1
	}
	n := min(len(label), len(st.name_buf))
	if n > 0 { mem.copy(&st.name_buf[0], raw_data(label), n) }
	st.name_len = n

	job_kind: Job_Kind = .Ingest_BRP0_Buf
	#partial switch kind {
	case .File:    job_kind = .Load_BRP0_File
	case .Project: job_kind = .Load_Project
	}
	if !worker_pool_dispatch(&app.pool, Job_Request{kind = job_kind, proc_fn = spmd_async_load_job, user_data = st}) {
		if owned_buf != nil { delete(owned_buf, app.allocator) }
		st^ = Async_Load_State{}
		return false
	}
	app_set_status(app, "Loading %s...", label)
	return true
}

app_commit_loaded_project :: proc(
	app: ^App_State,
	full_path: string,
	new_curr: ^Render_Snapshot,
	new_prev: ^Render_Snapshot,
	vs: ^Vector_Space_State,
	vstore: ^Version_Store,
	meta: Version_Meta,
	curr_blob_id: u32,
	prev_blob_id: u32,
	blobs: []PLYP2_Parsed_Blob,
	diff_computed: Model_Diff,
) {
	app_clear_undo_history(app)
	old_curr := intrinsics.atomic_exchange_explicit(&app.snapshot, new_curr, .Acq_Rel)
	if old_curr != nil { snapshot_destroy(old_curr, app.allocator) }
	if app.prev_snapshot != nil { snapshot_destroy(app.prev_snapshot, app.allocator) }
	app.prev_snapshot = new_prev
	diff_destroy(&app.diff)
	app.diff = diff_computed

	max_bid := u32(0)
	for b in blobs {
		if len(b.bytes) == 0 { continue }
		buf, aerr := mem.alloc_bytes(len(b.bytes), 8, app.allocator)
		if aerr != .None { continue }
		mem.copy(raw_data(buf), raw_data(b.bytes), len(b.bytes))
		append(&app.brep_blobs, BRep_Blob_Entry{
			id    = b.id,
			hash  = b.hash,
			label = strings.clone(b.label, app.allocator),
			bytes = buf,
		})
		if b.id > max_bid { max_bid = b.id }
	}
	app.next_blob_id = max_bid
	app.curr_blob_id = curr_blob_id
	app.prev_blob_id = prev_blob_id

	vector_space_destroy(&app.vector_space)
	app.vector_space = vs^
	vs^ = Vector_Space_State{}

	version_store_destroy(&app.versions)
	app.versions = vstore^
	vstore^ = Version_Store{}

	app_apply_version_meta(app, meta, new_prev != nil)
	vector_space_recompute_ids(&app.vector_space)
	app_collapse_all_outliner_nodes(app)
	app_reconcile_diff_after_restore(app)
	if app.diff.active && len(app.diff.changes) > 0 {
		app_open_and_focus_diff_solver(app)
	} else {
		app_close_auto_diff_solver(app)
	}
	if new_curr != nil {
		if app.selected_face != max(u32) && int(app.selected_face) >= len(new_curr.model.faces) {
			app.selected_face = max(u32)
		}
		for i in len(new_curr.model.bodies) ..< MAX_SELECTED_PARTS {
			app.selected_parts[i] = false
		}
	} else {
		app_clear_part_selection(app)
	}

	app.flat_prompt = Flat_Prompt_State{}
	app.vec_transform_active = false
	app.vec_transform_rotating = false
	app.vec_transform_standalone_rot = false
	app.vec_transform_mode = .Move
	app.vec_axis_lock = .None
	app.vec_transform_ephemeral = false
	app.vec_align = Vec_Align_State{}
	app.vec_rot_align = Vec_Rot_Align_State{}
	app.vec_pattern = Vec_Pattern_State{}
	app.hovered_face = max(u32)
	app.hovered_body = max(u32)
	app_set_project_path(app, full_path)
	app_push_undo_snapshot(app, true)
	app.needs_redraw = true
	app_set_status(app, "Opened project (%d versions) -> %s", len(app.versions.ids), full_path)
}

app_consume_async_load :: proc(app: ^App_State) {
	if !app_has_completed_async_load(app) { return }
	st := &app.async_load
	label := strings.clone(string(st.name_buf[:st.name_len]), context.temp_allocator)
	snap := st.result_snap
	prev_snap := st.result_prev_snap
	ok := st.result_ok
	err := st.result_err
	kind := st.kind

	if kind == .Project {
		if ok {
			st.result_snap = nil
			st.result_prev_snap = nil
			st.has_result_vs = false
			st.has_result_versions = false
			diff_tmp := st.result_diff
			st.result_diff = Model_Diff{}
			app_commit_loaded_project(
				app,
				label,
				snap,
				prev_snap,
				&st.result_vs,
				&st.result_versions,
				st.result_meta,
				st.result_curr_blob_id,
				st.result_prev_blob_id,
				st.result_blobs[:],
				diff_tmp,
			)
		} else {
			app_set_status(app, "Open failed '%s': %v", label, err)
		}
		async_load_cleanup_unconsumed(st, app.allocator)
		app_prune_unused_resources(app)
		return
	}

	if kind == .Restore_Version {
		if ok {
			ver_id := st.result_version_id
			curr_bid := st.result_curr_blob_id
			prev_bid := st.result_prev_blob_id
			meta := st.result_meta
			diff_tmp := st.result_diff
			st.result_diff = Model_Diff{}
			st.result_snap = nil
			st.result_prev_snap = nil

			was_diff_active := app.diff.active
			old_curr := intrinsics.atomic_exchange_explicit(&app.snapshot, snap, .Acq_Rel)
			if old_curr != nil { snapshot_destroy(old_curr, app.allocator) }
			if app.prev_snapshot != nil { snapshot_destroy(app.prev_snapshot, app.allocator) }
			app.prev_snapshot = prev_snap
			diff_destroy(&app.diff)
			app.diff = diff_tmp
			app.curr_blob_id = curr_bid
			app.prev_blob_id = prev_bid

			clear(&app.vector_space.items)
			for it in st.result_vs.items {
				append(&app.vector_space.items, it)
			}
			app.versions.active_id = ver_id
			app_apply_version_meta(app, meta, app.prev_snapshot != nil)
			vector_space_recompute_ids(&app.vector_space)
			app_collapse_all_outliner_nodes(app)
			app_reconcile_diff_after_restore(app)
			if !was_diff_active && app.diff.active && len(app.diff.changes) > 0 {
				app_open_and_focus_diff_solver(app)
			} else if was_diff_active && !app.diff.active {
				app_close_auto_diff_solver(app)
			}
			app.flat_prompt = Flat_Prompt_State{}
			app.hovered_face = max(u32)
			app.hovered_body = max(u32)
			app.needs_redraw = true
			app_push_undo_snapshot(app)
			app_set_status(app, "Restored version v%d", ver_id)
		} else {
			app_set_status(app, "Restore version failed: %v", err)
		}
		async_load_cleanup_unconsumed(st, app.allocator)
		app_prune_unused_resources(app)
		return
	}

	st.result_snap = nil
	async_load_cleanup_unconsumed(st, app.allocator)

	if !ok || snap == nil {
		app_set_status(app, "Load failed '%s': %v", label, err)
		return
	}
	is_update := app_is_same_design_update(app_get_snapshot(app), snap)
	if kind == .File { app_set_last_file(app, label) }
	app_publish_snapshot(app, snap, is_update, is_update)
	if !is_update { camera_fit_bbox(&app.camera, snap.model.bbox) }
	app_clear_part_selection(app)
	app.hovered_face = max(u32)
	app.hovered_body = max(u32)
	if app.diff.active {
		app_set_status(app, "Updated '%s' (+%d ~%d -%d)", label, app.diff.added_count, app.diff.modified_count, app.diff.removed_count)
	} else {
		app_set_status(app, "Loaded '%s' (%d parts)", label, len(snap.model.bodies))
	}
	app_record_undo_after_model_load(app)
}

app_push_command :: proc(app: ^App_State, cmd: Command) { append(&app.cmd_queue, cmd) }

app_resolve_out_path :: proc(app: ^App_State, path: string) -> string {
	if filepath.is_abs(path) || strings.contains(path, "/") || strings.contains(path, "\\") { return path }
	if len(app.out_dir) > 0 {
		_ = os.make_directory_all(app.out_dir)
		joined, _ := filepath.join({app.out_dir, path}, context.temp_allocator)
		return joined
	}
	return path
}

// --- SPMD Multi-Part Projection Job for Cmd_Send_Flat ---

Send_Flat_Task :: struct {
	comp_idx: u32,
	body_id:  u32,
	face_id:  u32,
	err:      Project_Error,
}

Send_Flat_Job_Data :: struct {
	snap:  ^Render_Snapshot,
	tasks: []Send_Flat_Task,
}

spmd_project_parts_job :: proc(user_data: rawptr) {
	jd := cast(^Send_Flat_Job_Data)user_data
	model := &jd.snap.model
	s, e := lane_range(len(jd.tasks))
	for i in s ..< e {
		t := &jd.tasks[i]
		if t.comp_idx != max(u32) && int(t.comp_idx) < len(jd.snap.comp_analysis) {
			_, perr := project_component_flat(model, int(t.comp_idx), jd.snap.comp_analysis[t.comp_idx], false, context.temp_allocator)
			t.err = perr
		} else {
			_, perr := project_planar_face(model, t.face_id, context.temp_allocator)
			t.err = perr
		}
	}
}

// --- Shared Fusion-Style Box-Select Evaluation (Reused for 3D Design Space & 2D Vector Space) ---

box_select_matches :: proc(sel_box, item_rect: Rect, crossing: bool) -> bool {
	if crossing {
		return rect_overlaps(sel_box, item_rect)
	}
	return rect_contains_rect(sel_box, item_rect)
}

segment_intersects_rect :: proc(a, b: Vec2, r: Rect) -> bool {
	if rect_contains(r, a) || rect_contains(r, b) { return true }
	// Liang-Barsky parametric clip against [r.x0..r.x1, r.y0..r.y1]
	dx := b.x - a.x
	dy := b.y - a.y
	t0: f32 = 0.0
	t1: f32 = 1.0
	p := [4]f32{-dx, dx, -dy, dy}
	q := [4]f32{a.x - r.x0, r.x1 - a.x, a.y - r.y0, r.y1 - a.y}
	for i in 0 ..< 4 {
		if math.abs(p[i]) < 1e-6 {
			if q[i] < 0 { return false }
		} else {
			t := q[i] / p[i]
			if p[i] < 0 {
				if t > t1 { return false }
				if t > t0 { t0 = t }
			} else {
				if t < t0 { return false }
				if t < t1 { t1 = t }
			}
		}
	}
	return t0 <= t1
}

app_flat_item_screen_rect :: proc(vs: ^Vector_Space_State, vr: Rect, it: ^Flat_Item) -> Rect {
	b, ok := flat_item_world_bbox_mm(vs, it)
	if !ok { return {} }
	p0 := vector_mm_to_screen(vs, vr, b.min)
	p1 := vector_mm_to_screen(vs, vr, b.max)
	return rect_round(Rect{p0.x, p0.y, p1.x, p1.y})
}

app_flat_item_search_text :: proc(vs: ^Vector_Space_State, it: ^Flat_Item, allocator := context.temp_allocator) -> string {
	_ = allocator
	cid := flat_item_computed_id(it)
	switch it.kind {
	case .Sheet: return fmt.tprintf("Sheet %s", cid)
	case .Part:  return fmt.tprintf("%s %s", cid, flat_item_name(vs, it))
	case .Label: return fmt.tprintf("Label %s", cid)
	case .Group: return flat_item_name(vs, it)
	}
	return ""
}

flat_item_has_selected_group_ancestor :: proc(vs: ^Vector_Space_State, it: ^Flat_Item) -> bool {
	cur := it.parent_id
	for depth := 0; cur != FLAT_ITEM_NONE && depth < 16; depth += 1 {
		pidx := vector_space_find_by_id(vs, cur)
		if pidx < 0 { break }
		p := &vs.items[pidx]
		if p.kind == .Group && p.selected { return true }
		cur = p.parent_id
	}
	return false
}

app_flat_item_point_hit :: proc(vs: ^Vector_Space_State, it: ^Flat_Item, pt_mm: Vec2_f64, pad_mm: f64) -> bool {
	pos, rot := flat_item_world_pose(vs, it)
	sz := flat_item_local_size_mm(vs, it)
	center := pos + sz * 0.5
	local := rotate_vec2_cw_deg(pt_mm - center, -rot)
	hw := sz.x * 0.5
	hh := sz.y * 0.5
	if it.kind == .Sheet {
		// Sheets only hover/select along their perimeter edges, never inside the interior
		edge_tol := pad_mm * 1.5
		in_outer := math.abs(local.x) <= hw + edge_tol && math.abs(local.y) <= hh + edge_tol
		in_inner := math.abs(local.x) < max(0.0, hw - edge_tol) && math.abs(local.y) < max(0.0, hh - edge_tol)
		return in_outer && !in_inner
	}
	return math.abs(local.x) <= hw + pad_mm && math.abs(local.y) <= hh + pad_mm
}

// Top-to-bottom priority pick: Label -> Part -> Sheet
app_pick_vector_item :: proc(vs: ^Vector_Space_State, vr: Rect, mouse_pos: Vec2, diff_active: bool, diff_mode: Diff_Mode) -> u32 {
	if !rect_contains(vr, mouse_pos) { return FLAT_ITEM_NONE }
	pt_mm := vector_screen_to_mm(vs, vr, mouse_pos)
	pad_mm := 4.0 / max(f64(vs.zoom), 0.01)

	kinds := [3]Flat_Item_Kind{.Label, .Part, .Sheet}
	for k in kinds {
		for i := len(vs.items) - 1; i >= 0; i -= 1 {
			it := &vs.items[i]
			if it.kind != k { continue }
			if it.kind == .Part && diff_active && diff_mode == .Changes_Only && it.diff_kind == .Unchanged {
				continue
			}
			if app_flat_item_point_hit(vs, it, pt_mm, pad_mm) {
				return it.id
			}
		}
	}
	return FLAT_ITEM_NONE
}

// Deduplicated transform set: Sheet carries its contained Parts + attached Labels without double-moving
app_compute_transform_participants :: proc(vs: ^Vector_Space_State) -> int {
	eff_sel := make([]bool, len(vs.items), context.temp_allocator)
	for &it, i in vs.items {
		it.in_transform = false
		if it.kind != .Group {
			eff_sel[i] = it.selected || flat_item_has_selected_group_ancestor(vs, &it)
		}
	}

	// 1. Mark directly selected root-most items (skip children whose geometric ancestor is selected, and Parts whose host Sheet is selected)
	for &it, i in vs.items {
		if !eff_sel[i] { continue }
		skip := false
		gp := flat_item_geometric_parent_idx(vs, &it)
		for depth := 0; gp >= 0 && depth < 8; depth += 1 {
			if eff_sel[gp] {
				skip = true
				break
			}
			gp = flat_item_geometric_parent_idx(vs, &vs.items[gp])
		}
		if !skip && it.kind == .Part && it.host_sheet_id != FLAT_ITEM_NONE {
			if sidx := vector_space_find_by_id(vs, it.host_sheet_id); sidx >= 0 && eff_sel[sidx] {
				skip = true
			}
		}
		if !skip {
			it.in_transform = true
		}
	}

	// 2. Any Sheet in transform carries all Parts spatially inside it
	for &sh in vs.items {
		if sh.kind != .Sheet || !sh.in_transform { continue }
		for &pt in vs.items {
			if pt.kind == .Part && pt.host_sheet_id == sh.id {
				pt.in_transform = true
			}
		}
	}

	// 3. Bake Bottom_Right anchor when a Label itself is directly transformed without its parent
	cnt := 0
	for &it in vs.items {
		if !it.in_transform { continue }
		cnt += 1
		it.tx_origin_anchor = it.label_anchor
		if it.kind == .Label && it.label_anchor == .Bottom_Right && it.parent_id != FLAT_ITEM_NONE {
			if pidx := vector_space_find_by_id(vs, it.parent_id); pidx >= 0 {
				par := &vs.items[pidx]
				p_size := flat_item_local_size_mm(vs, par)
				c_size := flat_item_local_size_mm(vs, &it)
				margin := min(f64(8.0), min(p_size.x, p_size.y) * 0.15)
				it.pos_mm = Vec2_f64{
					p_size.x * 0.5 - margin - c_size.x * 0.5,
					p_size.y * 0.5 - margin - c_size.y * 0.5,
				}
				it.label_anchor = .Free
			}
		}
	}
	return cnt
}

app_body_screen_rect :: proc(vp: Mat4, dr: Rect, body: BRP0_Body) -> Rect {
	mn := Vec3{f32(body.bbox_min[0]), f32(body.bbox_min[1]), f32(body.bbox_min[2])}
	mx := Vec3{f32(body.bbox_max[0]), f32(body.bbox_max[1]), f32(body.bbox_max[2])}
	corners := [8]Vec3{
		{mn.x, mn.y, mn.z}, {mx.x, mn.y, mn.z}, {mn.x, mx.y, mn.z}, {mx.x, mx.y, mn.z},
		{mn.x, mn.y, mx.z}, {mx.x, mn.y, mx.z}, {mn.x, mx.y, mx.z}, {mx.x, mx.y, mx.z},
	}
	r := Rect{1e30, 1e30, -1e30, -1e30}
	for c in corners {
		sp := camera_project_point(vp, dr, c)
		r.x0 = min(r.x0, sp.x)
		r.y0 = min(r.y0, sp.y)
		r.x1 = max(r.x1, sp.x)
		r.y1 = max(r.y1, sp.y)
	}
	return r
}

// --- Render Scene Parameter Builder ---

app_active_pane_search :: proc(app: ^App_State, kind: View_Kind) -> (query: string, sel_idx: int) {
	pid, _, found := panel_find_view(&app.panels, kind)
	if !found || !panel_is_leaf(&app.panels, pid) {
		return "", -1
	}
	n := &app.panels.nodes[pid]
	if !n.search_open || n.search_input.len <= 0 {
		return "", -1
	}
	return ui_text_input_str(&n.search_input), n.search_sel_idx
}

// Unified match counter + highlighter across all pane types for Ctrl+F Up/Down navigation
app_pane_search_match_count :: proc(app: ^App_State, kind: View_Kind, q: string) -> int {
	if len(q) == 0 { return 0 }
	snap := app_get_snapshot(app)
	cnt := 0
	switch kind {
	case .Design_Space:
		if snap != nil {
			for bi in 0 ..< len(snap.model.bodies) {
				if !app_is_body_hidden_in_design(app, u32(bi)) && fuzzy_match_ci(brep_body_name(&snap.model, bi), q) { cnt += 1 }
			}
		}
	case .Vector_Space:
		for &it in app.vector_space.items {
			if fuzzy_match_ci(app_flat_item_search_text(&app.vector_space, &it), q) { cnt += 1 }
		}
	case .Outliner:
		if snap != nil {
			if len(snap.model.nodes) > 0 {
				for ni in 0 ..< len(snap.model.nodes) {
					if fuzzy_match_ci(brep_node_name(&snap.model, ni), q) { cnt += 1 }
				}
			} else {
				for bi in 0 ..< len(snap.model.bodies) {
					if !brep_body_is_flat_only(&snap.model, u32(bi)) && fuzzy_match_ci(brep_body_name(&snap.model, bi), q) { cnt += 1 }
				}
			}
		}
		for &it in app.vector_space.items {
			if fuzzy_match_ci(app_flat_item_search_text(&app.vector_space, &it), q) { cnt += 1 }
		}
	case .Diff_Inspector:
		if app.diff.active {
			for ch in app.diff.changes {
				if fuzzy_match_ci(ch.name, q) { cnt += 1 }
			}
		}
	case .Export_Log:
		for i := app.log_count - 1; i >= 0; i -= 1 {
			if fuzzy_match_ci(string(app.log_entries[i].text[:app.log_entries[i].len]), q) { cnt += 1 }
		}
	case .Versions:
		for id, i in app.versions.ids {
			lbl := str_pool_get(&app.vector_space.str_pool, app.versions.label_str_ids[i])
			s := fmt.tprintf("v%d %s", id, lbl)
			if fuzzy_match_ci(s, q) { cnt += 1 }
		}
	case .Inspector:
		cnt = 1
	}
	return cnt
}

app_pane_search_activate :: proc(app: ^App_State, kind: View_Kind, q: string, sel_idx: int, commit: bool, additive: bool = false) {
	if len(q) == 0 { return }
	snap := app_get_snapshot(app)
	mi := 0
	switch kind {
	case .Design_Space, .Outliner:
		if snap != nil {
			if kind == .Outliner && len(snap.model.nodes) > 0 {
				for ni in 0 ..< len(snap.model.nodes) {
					if !fuzzy_match_ci(brep_node_name(&snap.model, ni), q) { continue }
					if mi == sel_idx {
						bid := snap.model.nodes[ni].display_body_id
						if bid != max(u32) && int(bid) < len(snap.model.bodies) {
							app.hovered_body = bid
							body := snap.model.bodies[bid]
							camera_fit_bbox(&app.camera, BBox_f64{min = body.bbox_min, max = body.bbox_max})
						}
						if commit {
							app_push_command(app, Cmd_Select_Node{node_idx = u32(ni), additive = additive})
						}
						return
					}
					mi += 1
				}
			} else {
				for bi in 0 ..< len(snap.model.bodies) {
					if kind == .Design_Space && app_is_body_hidden_in_design(app, u32(bi)) { continue }
					if !fuzzy_match_ci(brep_body_name(&snap.model, bi), q) { continue }
					if mi == sel_idx {
						app.hovered_body = u32(bi)
						body := snap.model.bodies[bi]
						camera_fit_bbox(&app.camera, BBox_f64{min = body.bbox_min, max = body.bbox_max})
						if commit {
							app_push_command(app, Cmd_Select_Part{body_id = u32(bi), additive = additive})
						}
						return
					}
					mi += 1
				}
			}
		}
		if kind == .Outliner {
			for &it in app.vector_space.items {
				if !fuzzy_match_ci(app_flat_item_search_text(&app.vector_space, &it), q) { continue }
				if mi == sel_idx {
					app.vector_space.hovered_item = it.id
					if commit {
						app_push_command(app, Cmd_Select_Flat{flat_id = it.id, additive = additive})
					}
					return
				}
				mi += 1
			}
		}
	case .Vector_Space:
		for &it in app.vector_space.items {
			if !fuzzy_match_ci(app_flat_item_search_text(&app.vector_space, &it), q) { continue }
			if mi == sel_idx {
				app.vector_space.hovered_item = it.id
				if commit {
					app_push_command(app, Cmd_Select_Flat{flat_id = it.id, additive = additive})
				}
				return
			}
			mi += 1
		}
	case .Diff_Inspector:
		if !app.diff.active { return }
		for ch, ci in app.diff.changes {
			if !fuzzy_match_ci(ch.name, q) { continue }
			if mi == sel_idx {
				app.diff.active_change = ci
				camera_fit_bbox(&app.camera, ch.bbox)
				return
			}
			mi += 1
		}
	case .Versions:
		for i := len(app.versions.ids) - 1; i >= 0; i -= 1 {
			id := app.versions.ids[i]
			lbl := str_pool_get(&app.vector_space.str_pool, app.versions.label_str_ids[i])
			if !fuzzy_match_ci(fmt.tprintf("v%d %s", id, lbl), q) { continue }
			if mi == sel_idx {
				if commit {
					app_push_command(app, Cmd_Restore_Version{version_id = id})
				}
				return
			}
			mi += 1
		}
	case .Inspector, .Export_Log:
	}
}

app_focus_diff_change :: proc(app: ^App_State, idx: int) {
	if !app.diff.active || idx < 0 || idx >= len(app.diff.changes) { return }
	app.diff.active_change = idx
	ch := app.diff.changes[idx]
	camera_fit_bbox(&app.camera, ch.bbox)

	// Center Vector Space viewport on the affected laid part(s) if present
	if ch.part_group_id != 0 && app.ui.has_vector_rect {
		vr := app.ui.vector_rect
		vw := rect_width(vr)
		vh := rect_height(vr)
		if vw > 40 && vh > 40 {
			b: BBox2_f64
			has_b := false
			for &it in app.vector_space.items {
				if it.kind == .Part && it.part_group_id == ch.part_group_id {
					if fb, ok := flat_item_world_bbox_mm(&app.vector_space, &it); ok {
						bbox2_expand_point(&b, fb.min, &has_b)
						bbox2_expand_point(&b, fb.max, &has_b)
					}
				}
			}
			if has_b {
				pad := f64(28.0)
				z := max(f64(app.vector_space.zoom), 0.01)
				center_mm := Vec2_f64{(b.min.x + b.max.x) * 0.5, (b.min.y + b.max.y) * 0.5}
				app.vector_space.pan_mm.x = ((f64(vw) * 0.5 - pad) / z) - center_mm.x
				app.vector_space.pan_mm.y = ((f64(vh) * 0.5 - pad) / z) - center_mm.y
			}
		}
	}
}

app_diff_clear_body_flags_for_change :: proc(app: ^App_State, ch: Diff_Change_Item) {
	snap := app_get_snapshot(app)
	if snap != nil {
		for b, bi in snap.model.bodies {
			if bi >= len(app.diff.curr_body_diff) { break }
			if (ch.curr_comp_idx != max(u32) && b.component_idx == ch.curr_comp_idx) ||
			   (ch.curr_comp_idx == max(u32) && u32(bi) == ch.curr_body_id) {
				app.diff.curr_body_diff[bi] = .Unchanged
			}
		}
	}
	if app.prev_snapshot != nil {
		for b, pi in app.prev_snapshot.model.bodies {
			if pi >= len(app.diff.prev_body_diff) { break }
			if (ch.prev_comp_idx != max(u32) && b.component_idx == ch.prev_comp_idx) ||
			   (ch.prev_comp_idx == max(u32) && u32(pi) == ch.prev_body_id) {
				app.diff.prev_body_diff[pi] = .Unchanged
			}
		}
	}
}

app_diff_restore_body_flags_for_change :: proc(app: ^App_State, ch: Diff_Change_Item) {
	dk: Diff_Kind = .Modified
	switch ch.kind {
	case .Added:     dk = .Added
	case .Removed:   dk = .Removed
	case .Modified, .Moved, .Unchanged: dk = .Modified
	}
	snap := app_get_snapshot(app)
	if snap != nil && ch.kind != .Removed {
		for b, bi in snap.model.bodies {
			if bi >= len(app.diff.curr_body_diff) { break }
			if (ch.curr_comp_idx != max(u32) && b.component_idx == ch.curr_comp_idx) ||
			   (ch.curr_comp_idx == max(u32) && u32(bi) == ch.curr_body_id) {
				app.diff.curr_body_diff[bi] = dk
			}
		}
	}
	if app.prev_snapshot != nil && ch.kind != .Added {
		for b, pi in app.prev_snapshot.model.bodies {
			if pi >= len(app.diff.prev_body_diff) { break }
			if (ch.prev_comp_idx != max(u32) && b.component_idx == ch.prev_comp_idx) ||
			   (ch.prev_comp_idx == max(u32) && u32(pi) == ch.prev_body_id) {
				app.diff.prev_body_diff[pi] = dk
			}
		}
	}
}

app_reconcile_diff_after_restore :: proc(app: ^App_State) {
	if !app.diff.active { return }

	// If a Relink was undone/redone across vector items, recompute diff baseline first so
	// Missing_Part / Added_Part / Geometry_Changed entries match the restored vector items.
	need_recompute := false
	for &ch in app.diff.changes {
		if ch.part_group_id != 0 {
			for &it in app.vector_space.items {
				if it.kind == .Part && it.part_group_id == ch.part_group_id {
					if ch.conflict == .Geometry_Changed && it.diff_kind == .Removed {
						need_recompute = true
						break
					}
					it_tok := flat_item_token(&app.vector_space, &it)
					if ch.conflict == .Missing_Part && ch.resolution == .Pending &&
					   len(it_tok) > 0 && it_tok != ch.component_token {
						need_recompute = true
						break
					}
				}
			}
		}
		if need_recompute { break }
	}
	if need_recompute {
		if snap := app_get_snapshot(app); snap != nil && app.prev_snapshot != nil {
			diff_destroy(&app.diff)
			app.diff = diff_compute(app.prev_snapshot, snap, &app.vector_space, app.allocator)
		}
	}

	for &ch in app.diff.changes {
		switch ch.conflict {
		case .Geometry_Changed, .Became_Non_Flat, .Qty_Changed:
			if ch.part_group_id != 0 {
				found := false
				any_detached := false
				any_stale := false
				cur_qty := u32(0)
				for &it in app.vector_space.items {
					if it.kind == .Part && it.part_group_id == ch.part_group_id {
						found = true
						if it.detached { any_detached = true }
						if it.stale || flat_item_has_pending_proj(&it) { any_stale = true }
						cur_qty = it.qty
					}
				}
				if !found {
					ch.resolution = .Deleted_Vector
					app_diff_clear_body_flags_for_change(app, ch)
				} else if any_detached {
					ch.resolution = .Kept_Detached
					app_diff_clear_body_flags_for_change(app, ch)
				} else if !any_stale {
					if ch.conflict == .Qty_Changed && cur_qty == ch.old_qty {
						ch.resolution = .Kept_Old
					} else if ch.resolution != .Kept_Old {
						ch.resolution = .Accepted
					}
					app_diff_clear_body_flags_for_change(app, ch)
				} else {
					ch.resolution = .Pending
					app_diff_restore_body_flags_for_change(app, ch)
				}
			}
		case .Missing_Part:
			if ch.part_group_id != 0 {
				found := false
				any_detached := false
				relinked_tok := ""
				for &it in app.vector_space.items {
					if it.kind == .Part && it.part_group_id == ch.part_group_id {
						found = true
						if it.detached { any_detached = true }
						relinked_tok = flat_item_token(&app.vector_space, &it)
					}
				}
				if !found {
					ch.resolution = .Deleted_Vector
					app_diff_clear_body_flags_for_change(app, ch)
				} else if any_detached {
					ch.resolution = .Kept_Detached
					app_diff_clear_body_flags_for_change(app, ch)
				} else if len(relinked_tok) > 0 && relinked_tok != ch.component_token {
					ch.resolution = .Relinked
					app_diff_clear_body_flags_for_change(app, ch)
				} else {
					ch.resolution = .Pending
					app_diff_restore_body_flags_for_change(app, ch)
				}
			}
		case .Added_Part:
			laid := false
			if len(ch.component_token) > 0 {
				laid = vector_space_has_active_part_for_component(&app.vector_space, ch.component_token, ch.curr_comp_idx)
			} else if ch.curr_body_id != max(u32) {
				laid = vector_space_has_active_part_for_body(&app.vector_space, ch.curr_body_id)
			}
			if laid {
				if ch.resolution != .Relinked {
					ch.resolution = .Sent_Flat
				}
				app_diff_clear_body_flags_for_change(app, ch)
			} else {
				ch.resolution = .Pending
				app_diff_restore_body_flags_for_change(app, ch)
			}
		case .Removed_Unlaid:
		}
	}
	diff_recompute_counts(&app.diff)
}

app_build_render_params :: proc(
	app: ^App_State,
	vec2d_list: ^Vector_2D_Draw_List,
	draw_list: ^UI_Draw_List,
) -> Render_Scene_Params {
	snap := app_get_snapshot(app)
	p := Render_Scene_Params{
		curr_snap       = snap,
		prev_snap       = app.prev_snapshot,
		cam             = app.camera,
		design_rect     = app.ui.design_rect,
		has_design_rect = app.ui.has_design_rect,
		vector_rect     = app.ui.vector_rect,
		has_vector_rect = app.ui.has_vector_rect,
		selected_face   = app.selected_face,
		hovered_face    = app.hovered_face,
		diff_active     = app.diff.active,
		diff_mode       = app.diff.mode,
		draw_curr_3d    = true,
		draw_prev_ghost = false,
		prev_solid_mode = false,
		outline_color   = {0.25, 0.61, 1.0, 1.0},
		vec2d_list      = vec2d_list,
		ui_draw_list    = draw_list,
	}

	active_hunk_curr := max(u32)
	active_hunk_prev := max(u32)
	active_hunk_comp := max(u32)
	active_hunk_prev_comp := max(u32)
	if app.diff.active && app.diff.active_change >= 0 && app.diff.active_change < len(app.diff.changes) {
		ch := app.diff.changes[app.diff.active_change]
		active_hunk_curr = ch.curr_body_id
		active_hunk_prev = ch.prev_body_id
		active_hunk_comp = ch.curr_comp_idx
		active_hunk_prev_comp = ch.prev_comp_idx
	}

	ds_search, ds_search_sel := app_active_pane_search(app, .Design_Space)
	has_manual_sel := app.selected_face != max(u32) || app_selected_part_count(app) > 0
	has_active_diff_outline := false

	if snap != nil {
		limit := min(len(snap.model.bodies), MAX_BODY_FLAGS)
		sel_bodies: []bool
		if app.flat_face_select_active {
			sel_bodies = make([]bool, limit, context.temp_allocator)
			app_fill_selected_flat_targets(app, &snap.model, sel_bodies)
		}
		ds_match_idx := 0
		for bi in 0 ..< limit {
			flags: u32 = 0
			comp_idx := snap.model.bodies[bi].component_idx
			is_flat_only := brep_body_is_flat_only(&snap.model, u32(bi))
			is_laid := !is_flat_only && app_is_body_laid(app, u32(bi))
			is_hidden := app_is_body_hidden_in_design(app, u32(bi))

			if app.flat_face_select_active {
				if is_flat_only || !sel_bodies[bi] {
					p.curr_body_flags[bi] = BODY_FLAG_HIDDEN
					continue
				}
			} else if is_hidden {
				p.curr_body_flags[bi] = BODY_FLAG_HIDDEN
				continue
			}
			if is_laid {
				flags |= BODY_FLAG_SENT
			}
			if app.selected_parts[bi] {
				flags |= BODY_FLAG_SELECTED
			}
			if u32(bi) == app.hovered_body {
				flags |= BODY_FLAG_HOVERED
			}
			if len(ds_search) > 0 {
				if fuzzy_match_ci(brep_body_name(&snap.model, bi), ds_search) {
					if ds_match_idx == ds_search_sel {
						flags |= BODY_FLAG_HOVERED
					}
					ds_match_idx += 1
				} else {
					flags |= BODY_FLAG_DIFF_MUTED
				}
			}
			if app.flat_prompt.active && app.flat_prompt.marked_bodies[bi] {
				flags |= BODY_FLAG_WARN
			}
			if app.diff.active && bi < len(app.diff.curr_body_diff) {
				switch app.diff.curr_body_diff[bi] {
				case .Added:
					flags |= BODY_FLAG_DIFF_ADDED
				case .Modified, .Moved:
					flags |= BODY_FLAG_DIFF_MOD
				case .Unchanged:
					flags |= BODY_FLAG_DIFF_MUTED
				case .Removed:
				}
				// Highlight Became_Non_Flat warning
				for ch in app.diff.changes {
					if ch.resolution == .Pending && ch.conflict == .Became_Non_Flat &&
					   ((ch.curr_comp_idx != max(u32) && ch.curr_comp_idx == comp_idx) || ch.curr_body_id == u32(bi)) {
						flags |= BODY_FLAG_WARN
						break
					}
				}
				is_active_hunk := (u32(bi) == active_hunk_curr) ||
				                  (active_hunk_comp != max(u32) && comp_idx == active_hunk_comp)
				if is_active_hunk {
					flags |= BODY_FLAG_DIFF_ACTIVE
					has_active_diff_outline = true
				}
			}
			if app.diff.relink_active && ((app.diff.relink_hover_comp != max(u32) && comp_idx == app.diff.relink_hover_comp) ||
			   (app.diff.relink_hover_body != max(u32) && u32(bi) == app.diff.relink_hover_body)) {
				flags |= BODY_FLAG_DIFF_ACTIVE | BODY_FLAG_HOVERED
				has_active_diff_outline = true
			}
			p.curr_body_flags[bi] = flags
		}
	}

	if !has_manual_sel && has_active_diff_outline {
		p.outline_color = {1.0, 0.84, 0.28, 1.0}
	}

	if app.diff.active && app.prev_snapshot != nil {
		limit := min(len(app.prev_snapshot.model.bodies), MAX_BODY_FLAGS)
		switch app.diff.mode {
		case .Overlay, .Changes_Only:
			p.draw_curr_3d = true
			p.draw_prev_ghost = true
			p.prev_solid_mode = false
			for bi in 0 ..< limit {
				dk := (bi < len(app.diff.prev_body_diff)) ? app.diff.prev_body_diff[bi] : Diff_Kind.Unchanged
				pcomp := app.prev_snapshot.model.bodies[bi].component_idx
				if dk == .Removed || dk == .Modified {
					flags := BODY_FLAG_DIFF_REM
					if u32(bi) == active_hunk_prev || (active_hunk_prev_comp != max(u32) && pcomp == active_hunk_prev_comp) {
						flags |= BODY_FLAG_DIFF_ACTIVE
					}
					p.prev_body_flags[bi] = flags
				} else {
					p.prev_body_flags[bi] = BODY_FLAG_HIDDEN
				}
			}
		case .New_Only:
			p.draw_curr_3d = true
			p.draw_prev_ghost = false
		case .Old_Only:
			p.draw_curr_3d = false
			p.draw_prev_ghost = true
			p.prev_solid_mode = true
			for bi in 0 ..< limit {
				dk := (bi < len(app.diff.prev_body_diff)) ? app.diff.prev_body_diff[bi] : Diff_Kind.Unchanged
				pcomp := app.prev_snapshot.model.bodies[bi].component_idx
				flags: u32 = (dk == .Removed || dk == .Modified) ? BODY_FLAG_DIFF_REM : BODY_FLAG_DIFF_MUTED
				if u32(bi) == active_hunk_prev || (active_hunk_prev_comp != max(u32) && pcomp == active_hunk_prev_comp) {
					flags |= BODY_FLAG_DIFF_ACTIVE
				}
				p.prev_body_flags[bi] = flags
			}
		}
	}

	return p
}

// --- Command Execution ---

app_execute_command :: proc(app: ^App_State, cmd: Command) -> bool {
	app.command_count += 1
	ok := app_execute_command_inner(app, cmd)
	if ok && !app.restoring_undo && app_command_should_record_undo(app, cmd) {
		is_initial := len(app.undo_stack) == 0 && (app_is_model_load_command(cmd) || len(app.vector_space.items) == 0)
		app_push_undo_snapshot(app, is_initial)
	}
	if app.flat_face_select_active && !app_has_selected_flat_part(app) {
		_, is_del := cmd.(Cmd_Delete_Selected_Flats)
		_, is_rem := cmd.(Cmd_Remove_Flat)
		if is_del || is_rem {
			app.flat_face_select_active = false
			app.flat_face_select_dirty = false
			app.hovered_face = max(u32)
			app_set_status(app, "Cancelled flat face selection")
		} else {
			_ = app_execute_command_inner(app, Cmd_Stop_Flat_Face_Select{cancel = true})
		}
	}
	return ok
}

app_execute_command_inner :: proc(app: ^App_State, cmd: Command) -> bool {
	switch c in cmd {
	case Cmd_Load_Sample:
		if !app.headless {
			return app_dispatch_async_load(app, .Sample, c.name)
		}
		raw := app_build_sample_bytes(c.name, context.temp_allocator)
		app.next_gen += 1
		snap, err := snapshot_create_from_bytes(raw, app.next_gen, c.name, &app.pool, app.allocator)
		if err != .None {
			app_set_status(app, "Sample build failed: %v", err)
			return false
		}
		is_update := app_is_same_design_update(app_get_snapshot(app), snap)
		app_publish_snapshot(app, snap, is_update, is_update)
		if !is_update { camera_fit_bbox(&app.camera, snap.model.bbox) }
		app_clear_part_selection(app)
		app.hovered_face = max(u32)
		app.hovered_body = max(u32)
		if app.diff.active {
			app_set_status(app, "Updated '%s' (+%d ~%d -%d)", c.name, app.diff.added_count, app.diff.modified_count, app.diff.removed_count)
		} else {
			app_set_status(app, "Loaded '%s' (%d parts)", c.name, len(snap.model.bodies))
		}
		return true

	case Cmd_Load_File:
		if !app.headless {
			return app_dispatch_async_load(app, .File, c.path)
		}
		raw, rerr := os.read_entire_file(c.path, context.temp_allocator)
		if rerr != nil {
			app_set_status(app, "Failed to read '%s': %v", c.path, rerr)
			return false
		}
		app.next_gen += 1
		snap, err := snapshot_create_from_bytes(raw, app.next_gen, c.path, &app.pool, app.allocator)
		if err != .None {
			app_set_status(app, "Invalid BRP0 '%s': %v", c.path, err)
			return false
		}
		is_update := app_is_same_design_update(app_get_snapshot(app), snap)
		app_set_last_file(app, c.path)
		app_publish_snapshot(app, snap, is_update, is_update)
		if !is_update { camera_fit_bbox(&app.camera, snap.model.bbox) }
		app_clear_part_selection(app)
		app.hovered_face = max(u32)
		app.hovered_body = max(u32)
		app_set_status(app, "Loaded '%s' (%d parts)", c.path, len(snap.model.bodies))
		return true

	case Cmd_Reload_Model:
		if app.last_file_len > 0 {
			path := strings.clone(string(app.last_file_path[:app.last_file_len]), context.temp_allocator)
			return app_execute_command(app, Cmd_Load_File{path = path})
		}
		snap := app_get_snapshot(app)
		next_sample := (snap != nil && snap.source_label == "cabinet_v1") ? "cabinet_v2" : "cabinet_v1"
		return app_execute_command(app, Cmd_Load_Sample{name = next_sample})

	case Cmd_Ingest_Buffer:
		app.next_gen += 1
		snap, err := snapshot_create_from_bytes(c.data, app.next_gen, c.source_label, &app.pool, app.allocator)
		if err != .None {
			app_set_status(app, "Ingest failed: %v", err)
			return false
		}
		is_update := app_is_same_design_update(app_get_snapshot(app), snap)
		app_publish_snapshot(app, snap, is_update, is_update)
		if !is_update { camera_fit_bbox(&app.camera, snap.model.bbox) }
		app_clear_part_selection(app)
		app.hovered_face = max(u32)
		app.hovered_body = max(u32)
		app_set_status(app, "Ingested '%s' (%d parts)", c.source_label, len(snap.model.bodies))
		return true

	case Cmd_Save_BRP0:
		snap := app_get_snapshot(app)
		if snap == nil { return false }
		full_path := app_resolve_out_path(app, c.path)
		if dir := filepath.dir(full_path); len(dir) > 0 && dir != "." { _ = os.make_directory_all(dir) }
		if werr := os.write_entire_file(full_path, snap.model.raw); werr != nil { return false }
		app_set_last_export(app, full_path)
		app_set_status(app, "Saved BRP0 -> %s", full_path)
		return true

	case Cmd_Select_Face:
		snap := app_get_snapshot(app)
		if c.face_id == max(u32) {
			app_clear_part_selection(app)
			return true
		}
		if snap == nil || int(c.face_id) >= len(snap.model.faces) { return false }
		f := snap.model.faces[c.face_id]
		app_clear_part_selection(app)
		app.selected_face = c.face_id
		if int(f.body_id) < MAX_SELECTED_PARTS {
			app.selected_parts[f.body_id] = true
		}
		app_set_status(app, "Selected Face #%d", c.face_id)
		return true

	case Cmd_Select_Part:
		snap := app_get_snapshot(app)
		if snap == nil || int(c.body_id) >= len(snap.model.bodies) || int(c.body_id) >= MAX_SELECTED_PARTS {
			return false
		}
		if app_is_body_hidden_in_design(app, c.body_id) {
			return true
		}
		// Single selection by default; Ctrl-held persistent toggle when additive=true
		if !c.additive {
			app_clear_part_selection(app)
			app.selected_parts[c.body_id] = true
		} else {
			app.selected_parts[c.body_id] = !app.selected_parts[c.body_id]
		}
		if app.selected_parts[c.body_id] {
			if fid, ok_f := brep_best_planar_face_for_body(&snap.model, c.body_id); ok_f {
				app.selected_face = fid
			}
		} else if app.selected_face != max(u32) && int(app.selected_face) < len(snap.model.faces) && snap.model.faces[app.selected_face].body_id == c.body_id {
			app.selected_face = max(u32)
		}
		app_set_status(app, "Selected %d part(s)", app_selected_part_count(app))
		return true

	case Cmd_Clear_Selection:
		app_clear_part_selection(app)
		vector_space_clear_selection(&app.vector_space)
		app.inspector_edit.field = .None
		app_set_status(app, "Selection cleared")
		return true

	case Cmd_Select_All_Parts:
		snap := app_get_snapshot(app)
		if snap == nil { return false }
		app_clear_part_selection(app)
		limit := min(len(snap.model.bodies), MAX_SELECTED_PARTS)
		for bi in 0 ..< limit {
			if !app_is_body_hidden_in_design(app, u32(bi)) {
				app.selected_parts[bi] = true
			}
		}
		app.selected_face = max(u32)
		app_set_status(app, "Selected %d part(s)", app_selected_part_count(app))
		return true

	case Cmd_Send_Flat:
		snap := app_get_snapshot(app)
		if snap == nil { return false }
		model := &snap.model

		// Gather selected unique components (or fallback body tasks when no components exist)
		selected_comps := make([dynamic]u32, 0, 16, context.temp_allocator)
		fallback_tasks := make([dynamic]Send_Flat_Task, 0, 16, context.temp_allocator)
		has_comp_model := len(model.components) > 0 && len(snap.comp_analysis) == len(model.components)

		add_selected_body :: proc(
			model: ^BRP0_Model,
			has_comp_model: bool,
			bi: u32,
			pref_face: u32,
			selected_comps: ^[dynamic]u32,
			fallback_tasks: ^[dynamic]Send_Flat_Task,
		) {
			if has_comp_model && int(bi) < len(model.bodies) {
				cidx := model.bodies[bi].component_idx
				if cidx != max(u32) && int(cidx) < len(model.components) {
					for ex in selected_comps^ {
						if ex == cidx { return }
					}
					append(selected_comps, cidx)
					return
				}
			}
			fid := max(u32)
			if pref_face != max(u32) && int(pref_face) < len(model.faces) &&
				model.faces[pref_face].body_id == bi &&
				Surface_Type(model.faces[pref_face].surface_type) == .Plane {
				fid = pref_face
			} else if bf, ok_f := brep_best_planar_face_for_body(model, bi); ok_f {
				fid = bf
			}
			if fid != max(u32) {
				append(fallback_tasks, Send_Flat_Task{comp_idx = max(u32), body_id = bi, face_id = fid})
			}
		}

		limit := min(len(model.bodies), MAX_SELECTED_PARTS)
		for bi in 0 ..< limit {
			if !app.selected_parts[bi] { continue }
			add_selected_body(model, has_comp_model, u32(bi), app.selected_face, &selected_comps, &fallback_tasks)
		}
		if len(selected_comps) == 0 && len(fallback_tasks) == 0 && app.selected_face != max(u32) && int(app.selected_face) < len(model.faces) {
			f := model.faces[app.selected_face]
			if Surface_Type(f.surface_type) == .Plane {
				add_selected_body(model, has_comp_model, f.body_id, app.selected_face, &selected_comps, &fallback_tasks)
			}
		}
		if len(selected_comps) == 0 && len(fallback_tasks) == 0 {
			app_set_status(app, "Send Flat: select part(s) first")
			return false
		}

		tasks := make([dynamic]Send_Flat_Task, 0, 16, context.temp_allocator)
		invalid_comps := make([dynamic]u32, 0, 8, context.temp_allocator)

		if len(selected_comps) > 0 {
			for ci in selected_comps {
				ca := snap.comp_analysis[ci]
				if !ca.lay_flattable {
					append(&invalid_comps, ci)
					continue
				}
				disp_bid := model.components[ci].flat_body_id
				for node in model.nodes {
					if node.component_idx == ci && node.display_body_id != max(u32) {
						disp_bid = node.display_body_id
						break
					}
				}
				append(&tasks, Send_Flat_Task{
					comp_idx = ci,
					body_id  = disp_bid,
					face_id  = ca.default_back_face,
				})
			}
			if len(invalid_comps) > 0 && !c.skip_non_flat {
				app.flat_prompt = Flat_Prompt_State{
					active        = true,
					valid_count   = len(tasks),
					invalid_count = len(invalid_comps),
				}
				for b, bi in model.bodies {
					if bi >= MAX_SELECTED_PARTS || brep_body_is_flat_only(model, u32(bi)) { continue }
					for inv_ci in invalid_comps {
						if b.component_idx == inv_ci {
							app.flat_prompt.marked_bodies[bi] = true
							break
						}
					}
				}
				app_set_status(app, "%d non-lay-flattable part(s) marked — proceed with %d valid?", len(invalid_comps), len(tasks))
				return true
			}
		}
		for ft in fallback_tasks {
			append(&tasks, ft)
		}

		app.flat_prompt = Flat_Prompt_State{}
		if len(tasks) == 0 {
			app_set_status(app, "No lay-flattable parts in selection")
			return false
		}

		jd := Send_Flat_Job_Data{snap = snap, tasks = tasks[:]}
		if app.pool.lane_count > 1 && worker_pool_active_job(&app.pool) == .None && len(tasks) > 1 {
			worker_pool_dispatch_and_wait(&app.pool, Job_Request{kind = .Custom, proc_fn = spmd_project_parts_job, user_data = &jd})
		} else {
			lane_run_inline(spmd_project_parts_job, &jd)
		}

		sent_count := 0
		for t in tasks {
			if t.err != .None { continue }
			proj: Proj_Face_2D
			perr: Project_Error
			pname: string
			tok := ""
			qty := u32(1)
			if t.comp_idx != max(u32) && int(t.comp_idx) < len(model.components) {
				proj, perr = project_component_flat(model, int(t.comp_idx), snap.comp_analysis[t.comp_idx], false, context.temp_allocator)
				pname = brep_component_name(model, int(t.comp_idx))
				tok = brep_component_token(model, int(t.comp_idx))
				qty = max(model.components[t.comp_idx].visible_qty, u32(1))
			} else {
				proj, perr = project_planar_face(model, t.face_id, context.temp_allocator)
				pname = brep_body_name(model, int(t.body_id))
			}
			if perr != .None { continue }
			already_laid := false
			if t.comp_idx != max(u32) && int(t.comp_idx) < len(model.components) {
				already_laid = vector_space_has_active_part_for_component(&app.vector_space, tok, t.comp_idx)
			} else {
				already_laid = vector_space_has_active_part_for_body(&app.vector_space, t.body_id)
			}
			_ = vector_space_upsert_flat(&app.vector_space, t.body_id, proj.face_id, pname, proj, false, t.comp_idx, tok, qty, false)
			// Deselect and hide newly laid parts (do not hide parts that were already laid)
			if !already_laid {
				for b, bi in model.bodies {
					if bi >= MAX_SELECTED_PARTS { break }
					if (t.comp_idx != max(u32) && b.component_idx == t.comp_idx) || u32(bi) == t.body_id {
						app.selected_parts[bi] = false
						app.hidden_parts[bi] = true
					}
				}
			}
			sent_count += 1
		}
		if sent_count == 0 { return false }
		app.selected_face = max(u32)
		app_set_status(app, "Sent %d part(s) flat (%d parts in Vector Space)", sent_count, vector_space_count_kind(&app.vector_space, .Part))
		return true

	case Cmd_Dismiss_Flat_Prompt:
		app.flat_prompt = Flat_Prompt_State{}
		app_set_status(app, "Send Flat cancelled")
		return true

	case Cmd_Select_Node:
		snap := app_get_snapshot(app)
		if snap == nil || int(c.node_idx) >= len(snap.model.nodes) { return false }
		model := &snap.model
		target_bodies := make([dynamic]u32, 0, 16, context.temp_allocator)
		app_collect_node_subtree_bodies(app, model, c.node_idx, true, &target_bodies)
		if len(target_bodies) == 0 {
			app_collect_node_subtree_bodies(app, model, c.node_idx, false, &target_bodies)
		}
		if !c.additive {
			app_clear_part_selection(app)
			for bid in target_bodies { app.selected_parts[bid] = true }
		} else if len(target_bodies) > 0 {
			all_sel := true
			for bid in target_bodies {
				if !app.selected_parts[bid] { all_sel = false; break }
			}
			new_val := !all_sel
			for bid in target_bodies { app.selected_parts[bid] = new_val }
		}
		app_update_selected_face_from_parts(app)
		app_set_status(app, "Selected %d part(s)", app_selected_part_count(app))
		return true

	case Cmd_Toggle_Outliner_Section:
		switch c.section {
		case .Design_Space:
			app.outliner_design_collapsed = !app.outliner_design_collapsed
		case .Vector_Space:
			app.outliner_vector_collapsed = !app.outliner_vector_collapsed
		}
		return true

	case Cmd_Collapse_All_Child_Nodes:
		app_collapse_all_outliner_nodes(app, c.node_idx)
		app_set_status(app, "Collapsed all child nodes")
		return true

	case Cmd_Toggle_Hide_Selected:
		snap := app_get_snapshot(app)
		if snap == nil { return false }
		limit := min(len(snap.model.bodies), MAX_SELECTED_PARTS)
		sel_cnt := app_selected_part_count(app)
		if sel_cnt > 0 {
			any_visible := false
			for bi in 0 ..< limit {
				if app.selected_parts[bi] && !app.hidden_parts[bi] {
					any_visible = true
					break
				}
			}
			changed := 0
			if any_visible {
				for bi in 0 ..< limit {
					if app.selected_parts[bi] {
						app.hidden_parts[bi] = true
						app.selected_parts[bi] = false
						changed += 1
					}
				}
				app_update_selected_face_from_parts(app)
				app_set_status(app, "Hid %d part(s)", changed)
			} else {
				for bi in 0 ..< limit {
					if app.selected_parts[bi] {
						app.hidden_parts[bi] = false
						changed += 1
					}
				}
				app_update_selected_face_from_parts(app)
				app_set_status(app, "Showed %d part(s)", changed)
			}
			return true
		}
		for bi in 0 ..< limit {
			if !brep_body_is_flat_only(&snap.model, u32(bi)) && app.hidden_parts[bi] {
				app.hidden_parts[bi] = false
			}
		}
		app_set_status(app, "Showed all parts")
		return true

	case Cmd_Isolate_Selection:
		snap := app_get_snapshot(app)
		if snap == nil { return false }
		sel_cnt := app_selected_part_count(app)
		if sel_cnt == 0 {
			app_set_status(app, "Select part(s) to isolate")
			return false
		}
		limit := min(len(snap.model.bodies), MAX_SELECTED_PARTS)
		for bi in 0 ..< limit {
			app.hidden_parts[bi] = !app.selected_parts[bi]
		}
		app_update_selected_face_from_parts(app)
		app_set_status(app, "Isolated %d selected part(s)", sel_cnt)
		return true

	case Cmd_Show_All:
		for i in 0 ..< MAX_SELECTED_PARTS {
			app.hidden_parts[i] = false
		}
		app_set_status(app, "Showing all parts")
		return true

	case Cmd_Isolate_Laid:
		snap := app_get_snapshot(app)
		if snap == nil { return false }
		limit := min(len(snap.model.bodies), MAX_SELECTED_PARTS)
		laid_cnt := 0
		for bi in 0 ..< limit {
			laid := !brep_body_is_flat_only(&snap.model, u32(bi)) && app_is_body_laid(app, u32(bi))
			app.hidden_parts[bi] = !laid
			if !laid { app.selected_parts[bi] = false } else { laid_cnt += 1 }
		}
		app_update_selected_face_from_parts(app)
		app_set_status(app, "Showing %d laid (flat) part(s)", laid_cnt)
		return true

	case Cmd_Isolate_Unlaid:
		snap := app_get_snapshot(app)
		if snap == nil { return false }
		limit := min(len(snap.model.bodies), MAX_SELECTED_PARTS)
		unlaid_cnt := 0
		for bi in 0 ..< limit {
			if brep_body_is_flat_only(&snap.model, u32(bi)) { continue }
			laid := app_is_body_laid(app, u32(bi))
			app.hidden_parts[bi] = laid
			if laid { app.selected_parts[bi] = false } else { unlaid_cnt += 1 }
		}
		app_update_selected_face_from_parts(app)
		app_set_status(app, "Isolated %d unlaid part(s)", unlaid_cnt)
		return true

	case Cmd_Hierarchy_Select_Step:
		if c.in_vector || (app.w_select.active && app.w_select.in_vector) {
			vs := &app.vector_space
			if !app.w_select.active || !app.w_select.in_vector {
				app_w_select_begin_vector(app)
			}
			if c.expand {
				if vector_space_selected_count(vs) == 0 { return false }
				cur_step := Vec_Hier_Sel_Step{cur_parent_id = app.w_select.vec_cur_parent_id}
				for &it in vs.items {
					if it.selected && cur_step.count < MAX_VEC_W_SEL_IDS {
						cur_step.ids[cur_step.count] = it.id
						cur_step.count += 1
					}
				}

				expanded := false
				cur_idx := (app.w_select.vec_cur_parent_id != FLAT_ITEM_NONE) ? vector_space_find_by_id(vs, app.w_select.vec_cur_parent_id) : -1
				if cur_idx >= 0 && vs.items[cur_idx].parent_id != FLAT_ITEM_NONE {
					par_id := vs.items[cur_idx].parent_id
					if app.w_select.vec_stack_len < MAX_HIER_SEL_STACK {
						app.w_select.vec_stack[app.w_select.vec_stack_len] = cur_step
						app.w_select.vec_stack_len += 1
					}
					vector_space_clear_selection(vs)
					if pidx := vector_space_find_by_id(vs, par_id); pidx >= 0 && vs.items[pidx].kind != .Group {
						vs.items[pidx].selected = true
						vs.selected_item = par_id
					}
					for &it in vs.items {
						if it.kind != .Group && flat_item_is_descendant_of(vs, it.id, par_id) {
							it.selected = true
							if vs.selected_item == FLAT_ITEM_NONE { vs.selected_item = it.id }
						}
					}
					app.w_select.vec_cur_parent_id = par_id
					expanded = true
				} else {
					// Check if all selected Parts share one host_sheet_id and there are unselected Parts on it
					shared_sheet := FLAT_ITEM_NONE
					sheet_ok := false
					for &it in vs.items {
						if !it.selected { continue }
						if it.kind != .Part || it.host_sheet_id == FLAT_ITEM_NONE {
							sheet_ok = false
							break
						}
						if !sheet_ok {
							shared_sheet = it.host_sheet_id
							sheet_ok = true
						} else if it.host_sheet_id != shared_sheet {
							sheet_ok = false
							break
						}
					}
					if sheet_ok && shared_sheet != FLAT_ITEM_NONE {
						has_unselected_on_sheet := false
						for &it in vs.items {
							if it.kind == .Part && it.host_sheet_id == shared_sheet && !it.selected {
								has_unselected_on_sheet = true
								break
							}
						}
						if has_unselected_on_sheet {
							if app.w_select.vec_stack_len < MAX_HIER_SEL_STACK {
								app.w_select.vec_stack[app.w_select.vec_stack_len] = cur_step
								app.w_select.vec_stack_len += 1
							}
							vector_space_clear_selection(vs)
							for &it in vs.items {
								if it.kind == .Part && it.host_sheet_id == shared_sheet {
									it.selected = true
									if vs.selected_item == FLAT_ITEM_NONE { vs.selected_item = it.id }
								}
							}
							app.w_select.vec_cur_parent_id = FLAT_ITEM_NONE
							expanded = true
						}
					}
				}
				if !expanded {
					// Expand to all matching base kinds (or all Parts) if not already all selected
					any_kind := false
					for k in 0 ..< 4 {
						if app.w_select.vec_base_kinds[k] { any_kind = true; break }
					}
					all_sel := true
					for &it in vs.items {
						if it.kind == .Group { continue }
						if any_kind ? !app.w_select.vec_base_kinds[int(it.kind)] : (it.kind != .Part) { continue }
						if !it.selected {
							all_sel = false
							break
						}
					}
					if !all_sel {
						if app.w_select.vec_stack_len < MAX_HIER_SEL_STACK {
							app.w_select.vec_stack[app.w_select.vec_stack_len] = cur_step
							app.w_select.vec_stack_len += 1
						}
						vector_space_clear_selection(vs)
						for &it in vs.items {
							if it.kind == .Group { continue }
							if any_kind ? !app.w_select.vec_base_kinds[int(it.kind)] : (it.kind != .Part) { continue }
							it.selected = true
							if vs.selected_item == FLAT_ITEM_NONE { vs.selected_item = it.id }
						}
						app.w_select.vec_cur_parent_id = FLAT_ITEM_NONE
					}
				}
			} else {
				if app.w_select.vec_stack_len > 0 {
					app.w_select.vec_stack_len -= 1
					step := app.w_select.vec_stack[app.w_select.vec_stack_len]
					vector_space_clear_selection(vs)
					for si in 0 ..< step.count {
						if idx := vector_space_find_by_id(vs, step.ids[si]); idx >= 0 {
							vs.items[idx].selected = true
							if vs.selected_item == FLAT_ITEM_NONE { vs.selected_item = vs.items[idx].id }
						}
					}
					app.w_select.vec_cur_parent_id = step.cur_parent_id
				}
			}
			app_set_status(app, "Hierarchy select: %d flat item(s)", vector_space_selected_count(vs))
			return true
		}

		snap := app_get_snapshot(app)
		if snap == nil { return false }
		model := &snap.model
		if !app.w_select.active {
			app_w_select_begin(app)
		}
		if c.expand {
			if app_selected_part_count(app) == 0 { return false }
			if len(model.nodes) > 0 && app.w_select.cur_node != max(u32) && int(app.w_select.cur_node) < len(model.nodes) {
				if app.w_select.stack_len < MAX_HIER_SEL_STACK {
					app.w_select.stack[app.w_select.stack_len] = Hier_Sel_Step{
						selected = app.selected_parts,
						node_idx = app.w_select.cur_node,
					}
					app.w_select.stack_len += 1
				}
				parent := model.nodes[app.w_select.cur_node].parent_node
				if parent != max(u32) && int(parent) < len(model.nodes) {
					bodies := make([dynamic]u32, 0, 16, context.temp_allocator)
					app_collect_node_subtree_bodies(app, model, parent, true, &bodies)
					app_clear_part_selection(app)
					for bid in bodies { app.selected_parts[bid] = true }
					app.w_select.cur_node = parent
				} else {
					limit := min(len(model.bodies), MAX_SELECTED_PARTS)
					for bi in 0 ..< limit {
						app.selected_parts[bi] = !app_is_body_hidden_in_design(app, u32(bi))
					}
					app.w_select.cur_node = max(u32)
				}
			} else {
				limit := min(len(model.bodies), MAX_SELECTED_PARTS)
				all_vis_sel := true
				for bi in 0 ..< limit {
					if !app_is_body_hidden_in_design(app, u32(bi)) && !app.selected_parts[bi] {
						all_vis_sel = false
						break
					}
				}
				if !all_vis_sel {
					if app.w_select.stack_len < MAX_HIER_SEL_STACK {
						app.w_select.stack[app.w_select.stack_len] = Hier_Sel_Step{
							selected = app.selected_parts,
							node_idx = app.w_select.cur_node,
						}
						app.w_select.stack_len += 1
					}
					for bi in 0 ..< limit {
						app.selected_parts[bi] = !app_is_body_hidden_in_design(app, u32(bi))
					}
					app.w_select.cur_node = max(u32)
				}
			}
		} else {
			if app.w_select.stack_len > 0 {
				app.w_select.stack_len -= 1
				step := app.w_select.stack[app.w_select.stack_len]
				app.selected_parts = step.selected
				app.w_select.cur_node = step.node_idx
			}
		}
		app_update_selected_face_from_parts(app)
		app_set_status(app, "Hierarchy select: %d part(s)", app_selected_part_count(app))
		return true

	case Cmd_Enter_Radius_Select:
		if c.in_vector || (app.w_select.active && app.w_select.in_vector) {
			if !app.w_select.active || !app.w_select.in_vector {
				app_w_select_begin_vector(app)
			}
			if vector_space_selected_count(&app.vector_space) == 0 {
				app_set_status(app, "Select flat item(s) first for radius selection")
				return false
			}
			app.w_select.radius_mode = true
			cnt := app_apply_vector_radius_selection(app, app.w_select.vec_origin_mm, app.w_select.radius_mm)
			app_set_status(app, "Radius select (%.1f mm): %d flat item(s)", app.w_select.radius_mm, cnt)
			return true
		}
		snap := app_get_snapshot(app)
		if snap == nil { return false }
		if !app.w_select.active {
			app_w_select_begin(app)
		}
		has_base := false
		for b in app.w_select.base_selected {
			if b { has_base = true; break }
		}
		if !has_base {
			app_set_status(app, "Select part(s) first for radius selection")
			return false
		}
		app.w_select.radius_mode = true
		cnt := app_apply_radius_selection(app, app.w_select.origin_mm, app.w_select.radius_mm)
		app_set_status(app, "Radius select (%.1f mm): %d part(s)", app.w_select.radius_mm, cnt)
		return true

	case Cmd_Select_Radius:
		if c.in_vector || (app.w_select.active && app.w_select.in_vector) {
			r := max(f64(1.0), c.radius_mm)
			app.w_select.vec_origin_mm = c.origin_2d_mm
			app.w_select.radius_mm = r
			cnt := app_apply_vector_radius_selection(app, c.origin_2d_mm, r)
			app_set_status(app, "Radius select (%.1f mm): %d flat item(s)", r, cnt)
			return true
		}
		snap := app_get_snapshot(app)
		if snap == nil { return false }
		r := max(f64(1.0), c.radius_mm)
		app.w_select.origin_mm = c.origin_mm
		app.w_select.radius_mm = r
		cnt := app_apply_radius_selection(app, c.origin_mm, r)
		app_set_status(app, "Radius select (%.1f mm): %d part(s)", r, cnt)
		return true

	case Cmd_Flip_Flat_Side:
		snap := app_get_snapshot(app)
		if snap == nil { return false }
		model := &snap.model
		target_id := c.item_id
		if target_id == FLAT_ITEM_NONE {
			target_id = app.vector_space.selected_item
		}
		if target_id == FLAT_ITEM_NONE {
			for &it in app.vector_space.items {
				if it.kind == .Part && it.selected { target_id = it.id; break }
			}
		}
		idx := vector_space_find_by_id(&app.vector_space, target_id)
		if idx < 0 || app.vector_space.items[idx].kind != .Part { return false }
		src := app.vector_space.items[idx]
		src_tok := flat_item_token(&app.vector_space, &src)
		src_name := flat_item_name(&app.vector_space, &src)
		comp_idx := -1
		if len(src_tok) > 0 {
			comp_idx = brep_find_component_by_token(model, src_tok)
		}
		if comp_idx < 0 && src.source_comp_idx != max(u32) && int(src.source_comp_idx) < len(model.components) {
			comp_idx = int(src.source_comp_idx)
		}
		if comp_idx < 0 || comp_idx >= len(snap.comp_analysis) || !snap.comp_analysis[comp_idx].lay_flattable {
			return false
		}
		new_flipped := !src.flipped_side
		new_proj, perr := project_component_flat(model, comp_idx, snap.comp_analysis[comp_idx], new_flipped, context.temp_allocator)
		if perr != .None { return false }
		new_proj_id := proj_pool_intern(&app.vector_space.proj_pool, new_proj)
		grp := src.part_group_id
		for &it in app.vector_space.items {
			if it.kind != .Part || it.part_group_id != grp { continue }
			it.proj_id = new_proj_id
			it.source_face_id = new_proj.face_id
			it.flipped_side = new_flipped
			it.arrival_t = 1.0
		}
		vector_space_recompute_ids(&app.vector_space)
		app_set_status(app, "Flipped '%s' to %s", src_name, new_flipped ? "Flipped Back" : "Front")
		return true

	case Cmd_Begin_Flat_Face_Select:
		snap := app_get_snapshot(app)
		if snap == nil || !app_has_selected_flat_part(app) {
			app_set_status(app, "Select a flat part first")
			return false
		}
		app.flat_face_select_active = true
		app.flat_face_select_dirty = false
		app.flat_face_select_undo_cursor = app.undo_cursor
		app.hovered_face = max(u32)

		primary: ^Flat_Item = nil
		if app.vector_space.selected_item != FLAT_ITEM_NONE {
			if si := vector_space_find_by_id(&app.vector_space, app.vector_space.selected_item); si >= 0 {
				it := &app.vector_space.items[si]
				if it.kind == .Part && it.selected {
					primary = it
				}
			}
		}
		if primary == nil {
			for &it in app.vector_space.items {
				if it.kind == .Part && it.selected {
					primary = &it
					break
				}
			}
		}
		if primary != nil && primary.source_face_id != max(u32) && int(primary.source_face_id) < len(snap.model.faces) {
			app.selected_face = primary.source_face_id
		}

		sel_bodies := make([]bool, len(snap.model.bodies), context.temp_allocator)
		app_fill_selected_flat_targets(app, &snap.model, sel_bodies)
		framed := false
		b: BBox_f64
		for bi in 0 ..< len(snap.model.bodies) {
			if brep_body_is_flat_only(&snap.model, u32(bi)) || !sel_bodies[bi] { continue }
			body := snap.model.bodies[bi]
			if !framed {
				b = BBox_f64{min = body.bbox_min, max = body.bbox_max}
				framed = true
			} else {
				for k in 0 ..< 3 {
					b.min[k] = min(b.min[k], body.bbox_min[k])
					b.max[k] = max(b.max[k], body.bbox_max[k])
				}
			}
		}
		if framed {
			camera_fit_bbox(&app.camera, b)
		}
		app_set_status(app, "Flat face selection: click a planar face (Enter: Complete, Esc: Cancel)")
		return true

	case Cmd_Stop_Flat_Face_Select:
		if c.cancel && app.flat_face_select_dirty && app.undo_cursor > app.flat_face_select_undo_cursor && app.flat_face_select_undo_cursor >= 0 {
			sel_ids := make([dynamic]u32, 0, 8, context.temp_allocator)
			for &it in app.vector_space.items {
				if it.selected { append(&sel_ids, it.id) }
			}
			prev_sel_item := app.vector_space.selected_item
			if app_restore_undo_entry(app, app.flat_face_select_undo_cursor) {
				for &it in app.vector_space.items {
					sel := false
					for sid in sel_ids {
						if it.id == sid { sel = true; break }
					}
					it.selected = sel
				}
				app.vector_space.selected_item = (vector_space_find_by_id(&app.vector_space, prev_sel_item) >= 0) ? prev_sel_item : FLAT_ITEM_NONE
			}
		}
		app.flat_face_select_active = false
		app.flat_face_select_dirty = false
		app.hovered_face = max(u32)
		app_set_status(app, c.cancel ? "Cancelled flat face selection" : "Completed flat face selection")
		return true

	case Cmd_Set_Flat_Face:
		snap := app_get_snapshot(app)
		if snap == nil { return false }
		model := &snap.model
		if int(c.face_id) >= len(model.faces) { return false }
		face := model.faces[c.face_id]
		if Surface_Type(face.surface_type) != .Plane {
			app_set_status(app, "Select a planar face")
			return false
		}
		face_body_id := face.body_id
		face_comp_idx := (int(face_body_id) < len(model.bodies)) ? model.bodies[face_body_id].component_idx : max(u32)

		idx := -1
		if c.item_id != FLAT_ITEM_NONE {
			idx = vector_space_find_by_id(&app.vector_space, c.item_id)
		} else {
			for &it, i in app.vector_space.items {
				if it.kind != .Part || !it.selected { continue }
				if it.source_body_id == face_body_id {
					idx = i
					break
				}
				if face_comp_idx != max(u32) && int(face_comp_idx) < len(model.components) {
					tok := flat_item_token(&app.vector_space, &it)
					ci := -1
					if len(tok) > 0 {
						ci = brep_find_component_by_token(model, tok)
					}
					if ci < 0 && it.source_comp_idx != max(u32) && int(it.source_comp_idx) < len(model.components) {
						ci = int(it.source_comp_idx)
					}
					if ci == int(face_comp_idx) {
						idx = i
						break
					}
				}
			}
			if idx < 0 && app.vector_space.selected_item != FLAT_ITEM_NONE {
				si := vector_space_find_by_id(&app.vector_space, app.vector_space.selected_item)
				if si >= 0 && app.vector_space.items[si].kind == .Part {
					idx = si
				}
			}
			if idx < 0 {
				for &it, i in app.vector_space.items {
					if it.kind == .Part && it.selected {
						idx = i
						break
					}
				}
			}
		}
		if idx < 0 || app.vector_space.items[idx].kind != .Part { return false }
		src := app.vector_space.items[idx]
		src_tok := flat_item_token(&app.vector_space, &src)
		src_name := flat_item_name(&app.vector_space, &src)
		comp_idx := -1
		if len(src_tok) > 0 {
			comp_idx = brep_find_component_by_token(model, src_tok)
		}
		if comp_idx < 0 && src.source_comp_idx != max(u32) && int(src.source_comp_idx) < len(model.components) {
			comp_idx = int(src.source_comp_idx)
		}

		new_flipped := false
		new_proj: Proj_Face_2D
		perr: Project_Error
		if comp_idx >= 0 && comp_idx < len(snap.comp_analysis) && snap.comp_analysis[comp_idx].lay_flattable {
			ca := snap.comp_analysis[comp_idx]
			if c.face_id == ca.default_front_face {
				new_flipped = false
				new_proj, perr = project_component_flat(model, comp_idx, ca, false, context.temp_allocator)
			} else if c.face_id == ca.default_back_face {
				new_flipped = true
				new_proj, perr = project_component_flat(model, comp_idx, ca, true, context.temp_allocator)
			} else {
				new_proj, perr = project_planar_face(model, c.face_id, context.temp_allocator)
			}
		} else {
			new_proj, perr = project_planar_face(model, c.face_id, context.temp_allocator)
		}
		if perr != .None { return false }
		new_proj_id := proj_pool_intern(&app.vector_space.proj_pool, new_proj)
		grp := src.part_group_id
		for &it in app.vector_space.items {
			if it.kind != .Part || it.part_group_id != grp { continue }
			it.proj_id = new_proj_id
			it.source_face_id = c.face_id
			it.flipped_side = new_flipped
			it.arrival_t = 1.0
		}
		vector_space_recompute_ids(&app.vector_space)
		app.selected_face = c.face_id
		if app.flat_face_select_active {
			app.flat_face_select_dirty = true
		}
		app_set_status(app, "Set flat face #%d on '%s'", c.face_id, src_name)
		return true

	case Cmd_Remove_Flat:
		if !vector_space_remove_item(&app.vector_space, c.flat_id) { return false }
		if app.inspector_edit.item_id == c.flat_id { app.inspector_edit.field = .None }
		app_unhide_unlaid_bodies(app)
		app_set_status(app, "Removed item #%d", c.flat_id)
		return true

	case Cmd_Select_Flat:
		idx := vector_space_find_by_id(&app.vector_space, c.flat_id)
		if idx < 0 { return false }
		it := &app.vector_space.items[idx]
		if !c.additive {
			vector_space_clear_selection(&app.vector_space)
			it.selected = true
		} else {
			it.selected = !it.selected
		}
		if it.selected {
			app.vector_space.selected_item = it.id
		} else if app.vector_space.selected_item == it.id {
			app.vector_space.selected_item = FLAT_ITEM_NONE
			for &cand in app.vector_space.items {
				if cand.selected {
					app.vector_space.selected_item = cand.id
					break
				}
			}
		}
		if !it.selected || app.inspector_edit.item_id != it.id {
			app.inspector_edit.field = .None
		}
		return true

	case Cmd_Translate_Selected_Flats:
		if app_compute_transform_participants(&app.vector_space) == 0 { return true }
		for &it in app.vector_space.items {
			if !it.in_transform { continue }
			if pidx := flat_item_geometric_parent_idx(&app.vector_space, &it); pidx >= 0 {
				_, p_rot := flat_item_world_pose(&app.vector_space, &app.vector_space.items[pidx])
				it.pos_mm += rotate_vec2_cw_deg(c.delta_mm, -p_rot)
			} else {
				it.pos_mm += c.delta_mm
			}
		}
		vector_space_recompute_ids(&app.vector_space)
		return true

	case Cmd_Rotate_Selected_Flats:
		if app_compute_transform_participants(&app.vector_space) == 0 { return true }
		if pivot, ok := vector_space_selected_midpoint_mm(&app.vector_space); ok {
			for &it in app.vector_space.items {
				if !it.in_transform { continue }
				if pidx := flat_item_geometric_parent_idx(&app.vector_space, &it); pidx >= 0 {
					p_pos, p_rot := flat_item_world_pose(&app.vector_space, &app.vector_space.items[pidx])
					p_center := p_pos + flat_item_local_size_mm(&app.vector_space, &app.vector_space.items[pidx]) * 0.5
					base_wc := p_center + rotate_vec2_cw_deg(it.pos_mm, p_rot)
					rot_wc := pivot + rotate_vec2_cw_deg(base_wc - pivot, c.delta_deg)
					it.pos_mm = rotate_vec2_cw_deg(rot_wc - p_center, -p_rot)
					it.rot_deg = normalize_deg_180(it.rot_deg + c.delta_deg)
				} else {
					flat_apply_rotation_around_pivot(&app.vector_space, &it, it.pos_mm, it.rot_deg, pivot, c.delta_deg)
				}
			}
			vector_space_recompute_ids(&app.vector_space)
		}
		return true

	case Cmd_Add_Sheet:
		sid, ok := vector_space_add_sheet(&app.vector_space, c.size_mm, c.pos_mm, c.has_pos, true)
		if !ok {
			app_set_status(app, "Sheet limit reached (max %d: A..Zz)", MAX_SHEET_COUNT)
			return false
		}
		vector_space_clear_selection(&app.vector_space)
		if sidx := vector_space_find_by_id(&app.vector_space, sid); sidx >= 0 {
			app.vector_space.items[sidx].selected = true
			app.vector_space.selected_item = sid
			app_set_status(app, "Added Sheet %s", flat_item_computed_id(&app.vector_space.items[sidx]))
		}
		return true

	case Cmd_Resize_Sheet:
		idx := vector_space_find_by_id(&app.vector_space, c.item_id)
		if idx < 0 || app.vector_space.items[idx].kind != .Sheet { return false }
		app.vector_space.items[idx].size_mm = {max(f64(10.0), c.size_mm.x), max(f64(10.0), c.size_mm.y)}
		vector_space_recompute_ids(&app.vector_space)
		app_set_status(app, "Resized Sheet %s to %.1f x %.1f mm", flat_item_computed_id(&app.vector_space.items[idx]), app.vector_space.items[idx].size_mm.x, app.vector_space.items[idx].size_mm.y)
		return true

	case Cmd_Set_Sheet_Rank:
		idx := vector_space_find_by_id(&app.vector_space, c.item_id)
		if idx < 0 || app.vector_space.items[idx].kind != .Sheet || int(c.rank) >= MAX_SHEET_COUNT { return false }
		if vector_space_sheet_rank_in_use(&app.vector_space, c.rank, c.item_id) {
			buf: [2]u8
			app_set_status(app, "Sheet ID '%s' already in use", sheet_rank_to_str(c.rank, &buf))
			return false
		}
		app.vector_space.items[idx].sheet_rank = c.rank
		vector_space_recompute_ids(&app.vector_space)
		app_set_status(app, "Sheet ID set to %s", flat_item_computed_id(&app.vector_space.items[idx]))
		return true

	case Cmd_Add_Label:
		pid := c.parent_id
		if pid == FLAT_ITEM_NONE {
			pid = app.vector_space.selected_item
		}
		if vector_space_find_by_id(&app.vector_space, pid) < 0 {
			app_set_status(app, "Add Label: select a Sheet or Part first")
			return false
		}
		th := (c.text_height_mm > 0) ? c.text_height_mm : 8.0
		lid, ok := vector_space_add_label(&app.vector_space, pid, th, c.anchor, {0, 0}, c.ephemeral)
		if !ok { return false }
		for &it in app.vector_space.items {
			it.prev_selected = it.selected
			it.selected = (it.id == lid)
		}
		app.vector_space.selected_item = lid
		app_set_status(app, "Added Label #%d", lid)
		return true

	case Cmd_Set_Label_Height:
		idx := vector_space_find_by_id(&app.vector_space, c.item_id)
		if idx < 0 || app.vector_space.items[idx].kind != .Label { return false }
		app.vector_space.items[idx].text_height_mm = max(f64(1.0), c.text_height_mm)
		vector_space_recompute_ids(&app.vector_space)
		return true

	case Cmd_Set_Label_Anchor:
		idx := vector_space_find_by_id(&app.vector_space, c.item_id)
		if idx < 0 || app.vector_space.items[idx].kind != .Label { return false }
		it := &app.vector_space.items[idx]
		if it.label_anchor == .Bottom_Right && c.anchor == .Free && it.parent_id != FLAT_ITEM_NONE {
			if pidx := vector_space_find_by_id(&app.vector_space, it.parent_id); pidx >= 0 {
				p_size := flat_item_local_size_mm(&app.vector_space, &app.vector_space.items[pidx])
				c_size := flat_item_local_size_mm(&app.vector_space, it)
				margin := min(f64(8.0), min(p_size.x, p_size.y) * 0.15)
				it.pos_mm = Vec2_f64{
					p_size.x * 0.5 - margin - c_size.x * 0.5,
					p_size.y * 0.5 - margin - c_size.y * 0.5,
				}
			}
		}
		it.label_anchor = c.anchor
		vector_space_recompute_ids(&app.vector_space)
		return true

	case Cmd_Set_Flat_Parent:
		idx := vector_space_find_by_id(&app.vector_space, c.item_id)
		if idx < 0 || c.item_id == c.parent_id { return false }
		if c.parent_id != FLAT_ITEM_NONE {
			if vector_space_find_by_id(&app.vector_space, c.parent_id) < 0 { return false }
			if flat_item_is_descendant_of(&app.vector_space, c.parent_id, c.item_id) { return false }
		}
		// Preserve current world position/rotation when re-parenting
		it := &app.vector_space.items[idx]
		w_pos, w_rot := flat_item_world_pose(&app.vector_space, it)
		w_center := w_pos + flat_item_local_size_mm(&app.vector_space, it) * 0.5
		it.parent_id = c.parent_id
		if pidx := flat_item_geometric_parent_idx(&app.vector_space, it); pidx < 0 {
			it.pos_mm = w_pos
			it.rot_deg = w_rot
			if it.kind == .Label { it.label_anchor = .Free }
		} else {
			p_pos, p_rot := flat_item_world_pose(&app.vector_space, &app.vector_space.items[pidx])
			p_center := p_pos + flat_item_local_size_mm(&app.vector_space, &app.vector_space.items[pidx]) * 0.5
			it.pos_mm = rotate_vec2_cw_deg(w_center - p_center, -p_rot)
			it.rot_deg = normalize_deg_180(w_rot - p_rot)
			if it.kind == .Label { it.label_anchor = .Free }
		}
		vector_space_recompute_ids(&app.vector_space)
		return true

	case Cmd_Set_Flat_Transform:
		idx := vector_space_find_by_id(&app.vector_space, c.item_id)
		if idx < 0 { return false }
		it := &app.vector_space.items[idx]
		it.pos_mm = c.pos_mm
		it.rot_deg = normalize_deg_180(c.rot_deg)
		if it.kind == .Label && it.label_anchor == .Bottom_Right {
			it.label_anchor = .Free
		}
		vector_space_recompute_ids(&app.vector_space)
		return true

	case Cmd_Duplicate_Selected_Flats:
		cnt, ok := vector_space_duplicate_selected(&app.vector_space, c.ephemeral)
		if !ok {
			app_set_status(app, "Duplicate failed (select item(s) or sheet limit reached)")
			return false
		}
		app_set_status(app, "Duplicated %d item(s)", cnt)
		return true

	case Cmd_Delete_Selected_Flats:
		cnt := vector_space_delete_selected(&app.vector_space)
		if cnt == 0 { return false }
		app.inspector_edit.field = .None
		app_unhide_unlaid_bodies(app)
		app_set_status(app, "Deleted %d item(s)", cnt)
		return true

	case Cmd_Align_Selected_Flats:
		moved, _, ok := vector_space_align_selected(&app.vector_space, c.mode)
		if !ok {
			app_set_status(app, "Align: select 2+ items or a Part/Label inside a parent/Sheet")
			return false
		}
		app_set_status(app, "Aligned %d item(s) (%s)", moved, align_mode_label(c.mode))
		return true

	case Cmd_Pattern_Selected_Flats:
		created, ok := vector_space_pattern_selected(&app.vector_space, c.count_1, c.step_1_mm, c.count_2, c.step_2_mm)
		if !ok {
			app_set_status(app, "Pattern failed (select item(s), check count <= %d, or sheet limit)", PATTERN_MAX_TOTAL_CELLS)
			return false
		}
		app_set_status(app, "Patterned %d new item(s) (%dx%d)", created, c.count_1, max(c.count_2, 1))
		return true

	case Cmd_Box_Select:
		sel_box := rect_from_points(c.start_pos, c.end_pos)
		// Fusion style: Right->Left = crossing (intersecting); Left->Right = window (covered)
		crossing := c.end_pos.x < c.start_pos.x
		if c.in_vector {
			if !app.ui.has_vector_rect { return true }
			if !c.additive && !c.deselect {
				vector_space_clear_selection(&app.vector_space)
				app.inspector_edit.field = .None
			}
			vr := app.ui.vector_rect
			for &it in app.vector_space.items {
				if it.kind == .Group { continue }
				if it.kind == .Part && app.diff.active && app.diff.mode == .Changes_Only && it.diff_kind == .Unchanged { continue }
				fr := app_flat_item_screen_rect(&app.vector_space, vr, &it)
				matched := false
				if it.kind == .Sheet && crossing {
					// Crossing box select tests Sheet perimeter edges only (never interior fill)
					corners := flat_item_world_corners_mm(&app.vector_space, &it)
					for k in 0 ..< 4 {
						a := vector_mm_to_screen(&app.vector_space, vr, corners[k])
						b := vector_mm_to_screen(&app.vector_space, vr, corners[(k + 1) % 4])
						if segment_intersects_rect(a, b, sel_box) {
							matched = true
							break
						}
					}
				} else {
					matched = box_select_matches(sel_box, fr, crossing)
				}
				if matched {
					if c.deselect {
						it.selected = false
					} else {
						it.selected = true
						app.vector_space.selected_item = it.id
					}
				}
			}
			if c.deselect {
				sel_still_valid := false
				fallback_id := FLAT_ITEM_NONE
				for &it in app.vector_space.items {
					if !it.selected { continue }
					if it.id == app.vector_space.selected_item { sel_still_valid = true }
					fallback_id = it.id
				}
				if !sel_still_valid {
					app.vector_space.selected_item = fallback_id
				}
			}
			app_set_status(app, "Selected %d item(s)", vector_space_selected_count(&app.vector_space))
		} else {
			snap := app_get_snapshot(app)
			if snap == nil || !app.ui.has_design_rect { return true }
			if !c.additive && !c.deselect {
				app_clear_part_selection(app)
			}
			dr := app.ui.design_rect
			vp, _, _, _ := camera_view_proj(app.camera, max(f32(1), rect_width(dr)) / max(f32(1), rect_height(dr)))
			limit := min(len(snap.model.bodies), MAX_SELECTED_PARTS)
			for bi in 0 ..< limit {
				if app_is_body_hidden_in_design(app, u32(bi)) { continue }
				br := app_body_screen_rect(vp, dr, snap.model.bodies[bi])
				if box_select_matches(sel_box, br, crossing) {
					app.selected_parts[bi] = !c.deselect
				}
			}
			app_set_status(app, "Selected %d part(s)", app_selected_part_count(app))
		}
		return true

	case Cmd_Offset_Thickness:
		snap := app_get_snapshot(app)
		if snap == nil { return false }
		new_raw, ok := brep_apply_thickness_offset(&snap.model, c.face_id, c.delta_mm, context.temp_allocator)
		if !ok { return false }
		app.next_gen += 1
		new_snap, err := snapshot_create_from_bytes(new_raw, app.next_gen, snap.source_label, &app.pool, app.allocator)
		if err != .None { return false }
		app_publish_snapshot(app, new_snap, true)
		app_set_status(app, "Offset Face #%d by %+.2f mm", c.face_id, c.delta_mm)
		return true

	case Cmd_Export_SVG:
		full_path := app_resolve_out_path(app, c.out_path)
		if dir := filepath.dir(full_path); len(dir) > 0 && dir != "." { _ = os.make_directory_all(dir) }
		svg: string
		if c.face_id == max(u32) {
			ok_s: bool
			svg, ok_s = export_vector_space_svg(&app.vector_space, context.temp_allocator)
			if !ok_s { return false }
		} else {
			snap := app_get_snapshot(app)
			if snap == nil { return false }
			perr: Project_Error
			svg, perr = export_face_svg(&snap.model, c.face_id, context.temp_allocator)
			if perr != .None { return false }
		}
		if werr := os.write_entire_file(full_path, transmute([]u8)svg); werr != nil { return false }
		app_set_last_export(app, full_path)
		app_set_status(app, "Exported SVG -> %s", full_path)
		return true

	case Cmd_Export_DXF:
		full_path := app_resolve_out_path(app, c.out_path)
		if dir := filepath.dir(full_path); len(dir) > 0 && dir != "." { _ = os.make_directory_all(dir) }
		dxf: string
		if c.face_id == max(u32) {
			ok_d: bool
			dxf, ok_d = export_vector_space_dxf(&app.vector_space, context.temp_allocator)
			if !ok_d { return false }
		} else {
			snap := app_get_snapshot(app)
			if snap == nil { return false }
			perr: Project_Error
			dxf, perr = export_face_dxf(&snap.model, c.face_id, context.temp_allocator)
			if perr != .None { return false }
		}
		if werr := os.write_entire_file(full_path, transmute([]u8)dxf); werr != nil { return false }
		app_set_last_export(app, full_path)
		app_set_status(app, "Exported DXF -> %s", full_path)
		return true

	case Cmd_Set_Diff_Mode:
		app.diff.mode = c.mode
		app_set_status(app, "Diff mode: %v", c.mode)
		return true

	case Cmd_Select_Diff_Change:
		if !app.diff.active || c.index < 0 || c.index >= len(app.diff.changes) { return false }
		app_focus_diff_change(app, c.index)
		ch := app.diff.changes[c.index]
		app_set_status(app, "Conflict [%d/%d]: %v %s", c.index + 1, len(app.diff.changes), ch.conflict, ch.name)
		return true

	case Cmd_Next_Diff_Change:
		if !app.diff.active || len(app.diff.changes) == 0 { return true }
		nxt := (app.diff.active_change + 1) % len(app.diff.changes)
		if c.unresolved_only {
			if u_idx := diff_find_next_unresolved(&app.diff, app.diff.active_change, 1); u_idx >= 0 {
				nxt = u_idx
			}
		}
		app_focus_diff_change(app, nxt)
		ch := app.diff.changes[nxt]
		app_set_status(app, "Diff [%d/%d]: %v %s", nxt + 1, len(app.diff.changes), ch.conflict, ch.name)
		return true

	case Cmd_Prev_Diff_Change:
		if !app.diff.active || len(app.diff.changes) == 0 { return true }
		prv := (app.diff.active_change - 1 + len(app.diff.changes)) % len(app.diff.changes)
		if c.unresolved_only {
			if u_idx := diff_find_next_unresolved(&app.diff, app.diff.active_change, -1); u_idx >= 0 {
				prv = u_idx
			}
		}
		app_focus_diff_change(app, prv)
		ch := app.diff.changes[prv]
		app_set_status(app, "Diff [%d/%d]: %v %s", prv + 1, len(app.diff.changes), ch.conflict, ch.name)
		return true

	case Cmd_Sync_Updated_Flats:
		vector_space_sync_updated(&app.vector_space)
		if app.diff.active {
			for &ch in app.diff.changes {
				if ch.resolution != .Pending { continue }
				switch ch.conflict {
				case .Missing_Part:
					ch.resolution = .Deleted_Vector
					app_diff_clear_body_flags_for_change(app, ch)
				case .Geometry_Changed:
					if ch.part_group_id != 0 {
						for &it in app.vector_space.items {
							if it.kind == .Part && it.part_group_id == ch.part_group_id && ch.new_qty > 0 {
								it.qty = ch.new_qty
							}
						}
					}
					ch.resolution = .Accepted
					app_diff_clear_body_flags_for_change(app, ch)
				case .Qty_Changed:
					if ch.part_group_id != 0 {
						for &it in app.vector_space.items {
							if it.kind == .Part && it.part_group_id == ch.part_group_id && ch.new_qty > 0 {
								it.qty = ch.new_qty
							}
						}
					}
					ch.resolution = .Accepted
					app_diff_clear_body_flags_for_change(app, ch)
				case .Became_Non_Flat, .Added_Part, .Removed_Unlaid:
				}
			}
			diff_recompute_counts(&app.diff)
		}
		app_set_status(app, "Synced parts (%d)", vector_space_count_kind(&app.vector_space, .Part))
		return true

	case Cmd_Accept_Diff:
		if app.prev_snapshot != nil {
			snapshot_destroy(app.prev_snapshot, app.allocator)
			app.prev_snapshot = nil
		}
		diff_destroy(&app.diff)
		vector_space_sync_updated(&app.vector_space)
		app_close_auto_diff_solver(app)
		app_set_status(app, "Accepted update baseline")
		return true

	case Cmd_Resolve_Diff_Accept:
		if !app.diff.active { return false }
		idx := (c.change_idx >= 0) ? c.change_idx : app.diff.active_change
		if idx < 0 || idx >= len(app.diff.changes) { return false }
		ch := &app.diff.changes[idx]
		if ch.conflict == .Missing_Part || ch.conflict == .Became_Non_Flat { return false }

		if ch.part_group_id != 0 {
			for &it in app.vector_space.items {
				if it.kind != .Part || it.part_group_id != ch.part_group_id { continue }
				if it.pending_proj_id != PROJ_ID_NONE {
					it.proj_id = it.pending_proj_id
					it.pending_proj_id = PROJ_ID_NONE
				}
				it.prev_proj_id = PROJ_ID_NONE
				if ch.new_qty > 0 {
					it.qty = ch.new_qty
				}
				it.stale = false
				it.diff_kind = .Unchanged
				it.delta_w_mm = 0
				it.delta_h_mm = 0
				it.arrival_t = 1.0
			}
			vector_space_recompute_ids(&app.vector_space)
		}
		ch.resolution = .Accepted
		app_diff_clear_body_flags_for_change(app, ch^)
		diff_recompute_counts(&app.diff)
		app_set_status(app, "Accepted '%s' (%d unresolved left)", ch.name, app.diff.unresolved_count)
		if nxt := diff_find_next_unresolved(&app.diff, idx, 1); nxt >= 0 {
			app_focus_diff_change(app, nxt)
		}
		return true

	case Cmd_Resolve_Diff_Keep_Old:
		if !app.diff.active { return false }
		idx := (c.change_idx >= 0) ? c.change_idx : app.diff.active_change
		if idx < 0 || idx >= len(app.diff.changes) { return false }
		ch := &app.diff.changes[idx]
		if ch.part_group_id != 0 {
			for &it in app.vector_space.items {
				if it.kind != .Part || it.part_group_id != ch.part_group_id { continue }
				it.pending_proj_id = PROJ_ID_NONE
				it.prev_proj_id = PROJ_ID_NONE
				it.stale = false
				it.diff_kind = .Unchanged
				it.delta_w_mm = 0
				it.delta_h_mm = 0
			}
			vector_space_recompute_ids(&app.vector_space)
		}
		ch.resolution = .Kept_Old
		app_diff_clear_body_flags_for_change(app, ch^)
		diff_recompute_counts(&app.diff)
		app_set_status(app, "Kept old vector for '%s' (%d unresolved left)", ch.name, app.diff.unresolved_count)
		if nxt := diff_find_next_unresolved(&app.diff, idx, 1); nxt >= 0 {
			app_focus_diff_change(app, nxt)
		}
		return true

	case Cmd_Resolve_Diff_Delete_Vector:
		if !app.diff.active { return false }
		idx := (c.change_idx >= 0) ? c.change_idx : app.diff.active_change
		if idx < 0 || idx >= len(app.diff.changes) { return false }
		ch := &app.diff.changes[idx]
		if ch.part_group_id == 0 { return false }
		rem_ids := make([dynamic]u32, 0, 8, context.temp_allocator)
		for &it in app.vector_space.items {
			if it.kind == .Part && it.part_group_id == ch.part_group_id {
				append(&rem_ids, it.id)
			}
		}
		for rid in rem_ids {
			_ = vector_space_remove_item(&app.vector_space, rid)
		}
		ch.resolution = .Deleted_Vector
		app_diff_clear_body_flags_for_change(app, ch^)
		app_unhide_unlaid_bodies(app)
		diff_recompute_counts(&app.diff)
		app_set_status(app, "Deleted vector '%s' (%d unresolved left)", ch.name, app.diff.unresolved_count)
		if nxt := diff_find_next_unresolved(&app.diff, idx, 1); nxt >= 0 {
			app_focus_diff_change(app, nxt)
		}
		return true

	case Cmd_Resolve_Diff_Keep_Detached:
		if !app.diff.active { return false }
		idx := (c.change_idx >= 0) ? c.change_idx : app.diff.active_change
		if idx < 0 || idx >= len(app.diff.changes) { return false }
		ch := &app.diff.changes[idx]
		if ch.part_group_id == 0 { return false }
		for &it in app.vector_space.items {
			if it.kind == .Part && it.part_group_id == ch.part_group_id {
				it.pending_proj_id = PROJ_ID_NONE
				it.token_str_id = STR_ID_NONE
				it.detached = true
				it.source_comp_idx = max(u32)
				it.source_body_id = max(u32)
				it.diff_kind = .Unchanged
				it.stale = false
			}
		}
		vector_space_recompute_ids(&app.vector_space)
		ch.resolution = .Kept_Detached
		app_diff_clear_body_flags_for_change(app, ch^)
		diff_recompute_counts(&app.diff)
		app_set_status(app, "Kept '%s' detached (%d unresolved left)", ch.name, app.diff.unresolved_count)
		if nxt := diff_find_next_unresolved(&app.diff, idx, 1); nxt >= 0 {
			app_focus_diff_change(app, nxt)
		}
		return true

	case Cmd_Resolve_Diff_Relink:
		snap := app_get_snapshot(app)
		if !app.diff.active || snap == nil { return false }
		idx := (c.change_idx >= 0) ? c.change_idx : app.diff.active_change
		if idx < 0 || idx >= len(app.diff.changes) { return false }
		ch := &app.diff.changes[idx]
		if ch.part_group_id == 0 { return false }

		model := &snap.model
		t_comp := c.target_comp_idx
		t_body := c.target_body_id
		if t_comp != max(u32) {
			if int(t_comp) >= len(model.components) { return false }
			if int(t_comp) < len(snap.comp_analysis) && !snap.comp_analysis[t_comp].lay_flattable {
				app_set_status(app, "Target part is not lay-flattable")
				return false
			}
			if t_body == max(u32) {
				if dbi := brep_component_first_display_body(model, int(t_comp)); dbi >= 0 {
					t_body = u32(dbi)
				}
			}
		} else if t_body != max(u32) {
			if int(t_body) >= len(model.bodies) || brep_body_is_flat_only(model, t_body) { return false }
			if model.bodies[t_body].component_idx != max(u32) {
				t_comp = model.bodies[t_body].component_idx
				if int(t_comp) < len(snap.comp_analysis) && !snap.comp_analysis[t_comp].lay_flattable {
					app_set_status(app, "Target part is not lay-flattable")
					return false
				}
			}
		} else {
			return false
		}

		// Project target flat using first instance's flipped_side preference
		flipped := false
		for &it in app.vector_space.items {
			if it.kind == .Part && it.part_group_id == ch.part_group_id {
				flipped = it.flipped_side
				break
			}
		}
		new_proj: Proj_Face_2D
		perr := Project_Error.Face_Not_Planar
		t_name := ""
		t_tok := ""
		t_qty := u32(1)
		t_bbox := model.bbox
		if t_comp != max(u32) && int(t_comp) < len(snap.comp_analysis) && snap.comp_analysis[t_comp].lay_flattable {
			new_proj, perr = project_component_flat(model, int(t_comp), snap.comp_analysis[t_comp], flipped, context.temp_allocator)
			t_name = brep_component_name(model, int(t_comp))
			t_tok = brep_component_token(model, int(t_comp))
			t_qty = max(model.components[t_comp].visible_qty, u32(1))
			if t_body != max(u32) && int(t_body) < len(model.bodies) {
				t_bbox = {min = model.bodies[t_body].bbox_min, max = model.bodies[t_body].bbox_max}
			}
		} else if t_body != max(u32) {
			if fid, ok_f := brep_best_planar_face_for_body(model, t_body); ok_f {
				new_proj, perr = project_planar_face(model, fid, context.temp_allocator)
			}
			t_name = brep_body_name(model, int(t_body))
			t_bbox = {min = model.bodies[t_body].bbox_min, max = model.bodies[t_body].bbox_max}
		}
		if perr != .None { return false }

		// Check geometric equivalence against existing vector (preserving placement!)
		geom_identical := false
		old_w, old_h := f64(0), f64(0)
		for &it in app.vector_space.items {
			if it.kind == .Part && it.part_group_id == ch.part_group_id {
				osz := flat_item_local_size_mm(&app.vector_space, &it)
				old_w = osz.x
				old_h = osz.y
				geom_identical = proj_pool_equals_proj(&app.vector_space.proj_pool, it.proj_id, &new_proj)
				break
			}
		}
		new_w := new_proj.bbox.max.x - new_proj.bbox.min.x
		new_h := new_proj.bbox.max.y - new_proj.bbox.min.y
		if !geom_identical && math.abs(new_w - new_h) > 1.0 &&
		   math.abs(new_w - old_h) + math.abs(new_h - old_w) + 1.0 < math.abs(new_w - old_w) + math.abs(new_h - old_h) {
			proj_face_rotate_90_cw_2d(&new_proj)
			new_w = new_proj.bbox.max.x - new_proj.bbox.min.x
			new_h = new_proj.bbox.max.y - new_proj.bbox.min.y
			for &it in app.vector_space.items {
				if it.kind == .Part && it.part_group_id == ch.part_group_id {
					geom_identical = proj_pool_equals_proj(&app.vector_space.proj_pool, it.proj_id, &new_proj)
					break
				}
			}
		}

		t_tok_id := str_pool_intern(&app.vector_space.str_pool, t_tok)
		t_name_id := str_pool_intern(&app.vector_space.str_pool, t_name)
		pend_pid := geom_identical ? PROJ_ID_NONE : proj_pool_intern(&app.vector_space.proj_pool, new_proj)
		for &it in app.vector_space.items {
			if it.kind != .Part || it.part_group_id != ch.part_group_id { continue }
			it.token_str_id = t_tok_id
			it.name_str_id = t_name_id
			it.source_comp_idx = t_comp
			it.source_body_id = t_body
			it.source_face_id = new_proj.face_id
			it.detached = false
			if geom_identical {
				it.pending_proj_id = PROJ_ID_NONE
				it.qty = t_qty
				it.diff_kind = .Unchanged
				it.stale = false
				it.delta_w_mm = 0
				it.delta_h_mm = 0
			} else {
				it.pending_proj_id = pend_pid
				it.diff_kind = .Modified
				it.stale = true
				it.delta_w_mm = new_w - old_w
				it.delta_h_mm = new_h - old_h
			}
		}
		vector_space_recompute_ids(&app.vector_space)

		// Auto-resolve any matching Added_Part entry so the user isn't prompted twice
		for &ach, ai in app.diff.changes {
			if ai == idx { continue }
			if ach.conflict == .Added_Part &&
			   ((t_comp != max(u32) && ach.curr_comp_idx == t_comp) || (t_comp == max(u32) && ach.curr_body_id == t_body)) {
				ach.resolution = .Relinked
				app_diff_clear_body_flags_for_change(app, ach)
			}
		}

		app.diff.relink_active = false
		app.diff.relink_pick_3d = false
		app.diff.relink_change_idx = -1
		app.diff.relink_hover_comp = max(u32)
		app.diff.relink_hover_body = max(u32)

		if geom_identical {
			ch.resolution = .Relinked
			ch.relinked_comp_idx = t_comp
			app_diff_clear_body_flags_for_change(app, ch^)
			diff_recompute_counts(&app.diff)
			app_set_status(app, "Re-linked '%s' -> '%s' (identical shape)", ch.name, t_name)
			if nxt := diff_find_next_unresolved(&app.diff, idx, 1); nxt >= 0 {
				app_focus_diff_change(app, nxt)
			}
		} else {
			ch_alloc := app.diff.changes.allocator
			if len(ch.name) > 0 { delete(ch.name, ch_alloc) }
			if len(ch.component_token) > 0 { delete(ch.component_token, ch_alloc) }
			ch.name = strings.clone(t_name, ch_alloc)
			ch.component_token = len(t_tok) > 0 ? strings.clone(t_tok, ch_alloc) : ""
			ch.kind = .Modified
			ch.conflict = .Geometry_Changed
			ch.resolution = .Pending
			ch.reasons = {.Dimensions, .Features}
			ch.curr_comp_idx = t_comp
			ch.curr_body_id = t_body
			ch.relinked_comp_idx = t_comp
			ch.new_qty = t_qty
			ch.delta_w_mm = new_w - old_w
			ch.delta_h_mm = new_h - old_h
			ch.bbox = bbox_union(ch.bbox, t_bbox)
			if t_body != max(u32) && int(t_body) < len(app.diff.curr_body_diff) {
				app.diff.curr_body_diff[t_body] = .Modified
			}
			diff_recompute_counts(&app.diff)
			app_focus_diff_change(app, idx)
			app_set_status(app, "Re-linked to '%s' — review geometry diff", t_name)
		}
		return true

	case Cmd_Resolve_Diff_Send_Flat:
		snap := app_get_snapshot(app)
		if !app.diff.active || snap == nil { return false }
		idx := (c.change_idx >= 0) ? c.change_idx : app.diff.active_change
		if idx < 0 || idx >= len(app.diff.changes) { return false }
		ch := &app.diff.changes[idx]
		model := &snap.model
		proj: Proj_Face_2D
		perr := Project_Error.Face_Not_Planar
		pname := ch.name
		tok := ch.component_token
		qty := max(ch.new_qty, u32(1))
		bid := ch.curr_body_id
		cidx := ch.curr_comp_idx
		if cidx != max(u32) && int(cidx) < len(snap.comp_analysis) && snap.comp_analysis[cidx].lay_flattable {
			proj, perr = project_component_flat(model, int(cidx), snap.comp_analysis[cidx], false, context.temp_allocator)
			pname = brep_component_name(model, int(cidx))
			tok = brep_component_token(model, int(cidx))
			qty = max(model.components[cidx].visible_qty, u32(1))
			if bid == max(u32) {
				if dbi := brep_component_first_display_body(model, int(cidx)); dbi >= 0 { bid = u32(dbi) }
			}
		} else if bid != max(u32) && int(bid) < len(model.bodies) {
			if fid, ok_f := brep_best_planar_face_for_body(model, bid); ok_f {
				proj, perr = project_planar_face(model, fid, context.temp_allocator)
			}
		}
		if perr != .None {
			app_set_status(app, "Cannot send '%s' flat: non-planar", ch.name)
			return false
		}
		_ = vector_space_upsert_flat(&app.vector_space, bid, proj.face_id, pname, proj, false, cidx, tok, qty, false)
		for b, bi in model.bodies {
			if bi >= MAX_SELECTED_PARTS { break }
			if (cidx != max(u32) && b.component_idx == cidx) || u32(bi) == bid {
				app.selected_parts[bi] = false
				app.hidden_parts[bi] = true
			}
		}
		ch.resolution = .Sent_Flat
		app_diff_clear_body_flags_for_change(app, ch^)
		diff_recompute_counts(&app.diff)
		app_set_status(app, "Sent '%s' flat (%d unresolved left)", pname, app.diff.unresolved_count)
		if nxt := diff_find_next_unresolved(&app.diff, idx, 1); nxt >= 0 {
			app_focus_diff_change(app, nxt)
		}
		return true

	case Cmd_Begin_Relink_Picker:
		if !app.diff.active { return false }
		idx := (c.change_idx >= 0) ? c.change_idx : app.diff.active_change
		if idx < 0 || idx >= len(app.diff.changes) { return false }
		app.diff.relink_active = true
		app.diff.relink_pick_3d = c.pick_3d
		app.diff.relink_change_idx = idx
		app.diff.relink_hover_comp = max(u32)
		app.diff.relink_hover_body = max(u32)
		app_focus_diff_change(app, idx)
		if c.pick_3d {
			app_set_status(app, "Click a 3D part in Design Space to re-link '%s' (Esc to cancel)", app.diff.changes[idx].name)
		}
		return true

	case Cmd_Cancel_Relink_Picker:
		app.diff.relink_active = false
		app.diff.relink_pick_3d = false
		app.diff.relink_change_idx = -1
		app.diff.relink_hover_comp = max(u32)
		app.diff.relink_hover_body = max(u32)
		return true

	case Cmd_Split_Panel:
		target := (c.panel_id == PANEL_NULL) ? app.panels.focused : c.panel_id
		_, ok := panel_split(&app.panels, target, c.dir, c.view_kind)
		return ok

	case Cmd_Close_Panel:
		target := (c.panel_id == PANEL_NULL) ? app.panels.focused : c.panel_id
		return panel_close(&app.panels, target)

	case Cmd_Resize_Split:
		return panel_resize_pair(&app.panels, c.min_child, c.max_child, c.min_pct, c.max_pct)

	case Cmd_Select_Tab:
		if !panel_is_leaf(&app.panels, c.panel_id) { return false }
		n := &app.panels.nodes[c.panel_id]
		if c.tab_idx < 0 || c.tab_idx >= n.tab_count { return false }
		n.selected_tab = c.tab_idx
		app.panels.focused = c.panel_id
		return true

	case Cmd_Move_Tab:
		return panel_move_tab(&app.panels, c.src_panel, c.src_tab, c.dst_panel, c.dst_idx)

	case Cmd_Dock_Tab_Split:
		if !panel_is_leaf(&app.panels, c.src_panel) || !panel_is_valid(&app.panels, c.dst_panel) { return false }
		sn := &app.panels.nodes[c.src_panel]
		if c.src_tab < 0 || c.src_tab >= sn.tab_count { return false }
		if c.src_panel == c.dst_panel && sn.tab_count <= 1 { return true }
		tab := sn.tabs[c.src_tab]
		if _, ok := panel_split(&app.panels, c.dst_panel, c.dir, tab.kind, &tab); !ok { return false }
		_ = panel_close_tab(&app.panels, c.src_panel, c.src_tab)
		return true

	case Cmd_Close_Tab:
		target := (c.panel_id == PANEL_NULL) ? app.panels.focused : c.panel_id
		idx := c.tab_idx
		if panel_is_leaf(&app.panels, target) && idx < 0 { idx = app.panels.nodes[target].selected_tab }
		return panel_close_tab(&app.panels, target, idx)

	case Cmd_Focus_Panel:
		if panel_is_leaf(&app.panels, c.panel_id) {
			app.panels.focused = c.panel_id
			return true
		}
		return false

	case Cmd_Focus_Panel_Cycle:
		panel_focus_cycle(&app.panels, c.delta)
		return true

	case Cmd_Focus_Panel_Dir:
		panel_focus_direction(&app.panels, app.ui.content_rect, c.dir)
		return true

	case Cmd_Toggle_Zoom_Panel:
		target := (c.panel_id == PANEL_NULL) ? app.panels.focused : c.panel_id
		panel_toggle_zoom(&app.panels, target)
		return true

	case Cmd_Open_View:
		target := (c.panel_id == PANEL_NULL) ? app.panels.focused : c.panel_id
		if !panel_is_leaf(&app.panels, target) { target = panel_first_leaf(&app.panels, app.panels.root) }
		n := &app.panels.nodes[target]
		for ti in 0 ..< n.tab_count {
			if n.tabs[ti].kind == c.view_kind {
				n.selected_tab = ti
				app.panels.focused = target
				return true
			}
		}
		tab := Panel_Tab{view_id = panel_next_view_id(&app.panels), kind = c.view_kind}
		if !panel_add_tab(&app.panels, target, tab, true) { return false }
		app.panels.focused = target
		return true

	case Cmd_Toggle_Tab_Bar_Side:
		target := (c.panel_id == PANEL_NULL) ? app.panels.focused : c.panel_id
		if !panel_is_leaf(&app.panels, target) { return false }
		n := &app.panels.nodes[target]
		n.tab_side = (n.tab_side == .Top) ? .Bottom : .Top
		return true

	case Cmd_Toggle_Pane_Search:
		target := (c.panel_id == PANEL_NULL) ? app.panels.focused : c.panel_id
		if !panel_is_leaf(&app.panels, target) { return false }
		n := &app.panels.nodes[target]
		n.search_open = !n.search_open
		n.search_sel_idx = 0
		if !n.search_open { ui_text_input_clear(&n.search_input) }
		return true

	case Cmd_Reset_Layout:
		panel_tree_init_default(&app.panels)
		return true

	case Cmd_Set_Camera:
		app.camera.yaw = c.yaw_deg * math.PI / 180.0
		app.camera.pitch = c.pitch_deg * math.PI / 180.0
		app.camera.distance = max(f32(1.0), c.distance)
		app.camera.has_basis = false
		return true

	case Cmd_Orbit_Camera:
		camera_free_orbit(&app.camera, c.dyaw, c.dpitch, c.droll)
		return true

	case Cmd_Pan_Camera:
		right, up, _ := camera_basis(app.camera)
		mm_per_px := (2.0 * camera_ortho_half_height(app.camera)) / max(c.vp_h, 1.0)
		app.camera.target -= right * (c.dx_px * mm_per_px)
		app.camera.target += up * (c.dy_px * mm_per_px)
		return true

	case Cmd_Zoom_Camera:
		factor := math.pow(f32(0.88), c.wheel_delta)
		app.camera.distance = clamp_f32(app.camera.distance * factor, 1.0, 50000.0)
		return true

	case Cmd_Reset_Camera:
		snap := app_get_snapshot(app)
		app.camera = camera_default()
		if snap != nil { camera_fit_bbox(&app.camera, snap.model.bbox) }
		return true

	case Cmd_Frame_Selection:
		snap := app_get_snapshot(app)
		if snap == nil { return true }
		framed := false
		b: BBox_f64
		limit := min(len(snap.model.bodies), MAX_SELECTED_PARTS)
		for bi in 0 ..< limit {
			if !app.selected_parts[bi] { continue }
			body := snap.model.bodies[bi]
			if !framed {
				b = BBox_f64{min = body.bbox_min, max = body.bbox_max}
				framed = true
			} else {
				for k in 0 ..< 3 {
					b.min[k] = min(b.min[k], body.bbox_min[k])
					b.max[k] = max(b.max[k], body.bbox_max[k])
				}
			}
		}
		camera_fit_bbox(&app.camera, framed ? b : snap.model.bbox)
		return true

	case Cmd_Pan_Zoom_Vector:
		if c.wheel_delta != 0 {
			vr := app_vector_rect_or_default(app)
			world_before: Vec2_f64
			if c.has_zoom_pos {
				world_before = vector_screen_to_mm(&app.vector_space, vr, c.zoom_pos)
			}
			app.vector_space.zoom = clamp_f32(app.vector_space.zoom * math.pow(f32(1.12), c.wheel_delta), 0.035, 250.0)
			if c.has_zoom_pos {
				world_after := vector_screen_to_mm(&app.vector_space, vr, c.zoom_pos)
				app.vector_space.pan_mm += world_after - world_before
			}
		}
		if c.dpan_px.x != 0 || c.dpan_px.y != 0 {
			inv_z := f64(1.0 / max(app.vector_space.zoom, 0.01))
			app.vector_space.pan_mm.x += f64(c.dpan_px.x) * inv_z
			app.vector_space.pan_mm.y += f64(c.dpan_px.y) * inv_z
		}
		return true

	case Cmd_Set_Font_Size:
		ui_set_font_size(&app.ui, app.ui.font_size + c.delta_px)
		return true

	case Cmd_Open_Palette:
		if c.kind == .None || (app.palette.kind == c.kind && c.kind == .Command) {
			app.palette.kind = .None
		} else {
			app.kb_insert.active = false
			app.palette.kind = c.kind
			app.palette.target_panel = (c.target_panel == PANEL_NULL) ? app.panels.focused : c.target_panel
			ui_text_input_clear(&app.palette.input)
			app.palette.sel_idx = 0
		}
		return true

	case Cmd_Begin_KB_Insert:
		target := (c.target_panel == PANEL_NULL) ? app.panels.focused : c.target_panel
		if !panel_is_leaf(&app.panels, target) { target = panel_first_leaf(&app.panels, app.panels.root) }
		app.palette.kind = .None
		app.kb_insert = KB_Insert_State{
			active       = true,
			view_kind    = c.view_kind,
			target_panel = target,
		}
		app_set_status(app, "Insert %s: h/Left j/Down k/Up l/Right | Enter: Tab | Esc: Cancel", view_kind_title(c.view_kind))
		return true

	case Cmd_Render_PNG:
		w := c.width > 0 ? c.width : 1280
		h := c.height > 0 ? c.height : 720
		if !app.renderer.initialized {
			if !render_init_headless(&app.renderer, w, h, &app.ui.font) { return false }
		} else if app.renderer.width != w || app.renderer.height != h {
			render_resize(&app.renderer, w, h)
		}
		vec_buf := make([]Vector_2D_Vertex, VEC2D_MAX_VERTS, context.temp_allocator)
		vec_dl := Vector_2D_Draw_List{verts = vec_buf, count = 0}
		headless_in := UI_Input{viewport_w = f32(w), viewport_h = f32(h), dt = 0.016}
		prev_snap_anim := app.ui.ui_anim_snap
		app.ui.ui_anim_snap = true
		defer app.ui.ui_anim_snap = prev_snap_anim
		app_build_ui(app, headless_in, &vec_dl)
		vec_dl.count = 0
		app_build_ui(app, headless_in, &vec_dl)

		rp := app_build_render_params(app, &vec_dl, &app.ui.draw_list)
		render_draw_frame(&app.renderer, &rp)

		full_path := app_resolve_out_path(app, c.out_path)
		if dir := filepath.dir(full_path); len(dir) > 0 && dir != "." { _ = os.make_directory_all(dir) }
		if !render_save_png(&app.renderer, full_path) { return false }
		app_set_last_export(app, full_path)
		app_set_status(app, "Rendered %dx%d PNG -> %s", w, h, full_path)
		return true

	case Cmd_Undo:
		if app.undo_cursor <= 0 || app.undo_cursor >= len(app.undo_stack) {
			app_set_status(app, "Nothing to undo")
			return false
		}
		if !app_restore_undo_entry(app, app.undo_cursor - 1) {
			app_set_status(app, "Undo failed")
			return false
		}
		app_set_status(app, "Undo (%d/%d)", app.undo_cursor + 1, len(app.undo_stack))
		return true

	case Cmd_Redo:
		if app.undo_cursor + 1 >= len(app.undo_stack) {
			app_set_status(app, "Nothing to redo")
			return false
		}
		if !app_restore_undo_entry(app, app.undo_cursor + 1) {
			app_set_status(app, "Redo failed")
			return false
		}
		app_set_status(app, "Redo (%d/%d)", app.undo_cursor + 1, len(app.undo_stack))
		return true

	case Cmd_Save_Project:
		if !app.headless && (app.async_save.in_flight || app.async_load.in_flight || worker_pool_active_job(&app.pool) != .None) {
			app_set_status(app, "Busy: background save/load in progress")
			return false
		}
		target_path := c.path
		if len(target_path) == 0 && !c.force_dialog && app.project_path_len > 0 {
			target_path = app_get_project_path(app)
		}
		if len(target_path) == 0 || c.force_dialog {
			if app.save_dialog_fn != nil {
				def := app.project_path_len > 0 ? app_get_project_path(app) : "project.plyp"
				if dlg_path, ok_dlg := app.save_dialog_fn(app.dialog_ctx, def, context.temp_allocator); ok_dlg && len(dlg_path) > 0 {
					target_path = dlg_path
				} else {
					app_set_status(app, "Save project cancelled")
					return false
				}
			} else if len(target_path) == 0 {
				target_path = "project.plyp"
			}
		}

		full_path := app_resolve_out_path(app, target_path)
		if dir := filepath.dir(full_path); len(dir) > 0 && dir != "." { _ = os.make_directory_all(dir) }

		// Create a new .Manual_Save version entry before packing
		ver_id := app_create_version_entry(app, .Manual_Save, "Saved project")
		if len(app.undo_stack) == 0 || app.undo_cursor < 0 {
			app_push_undo_snapshot(app, true)
		}
		saved_gen := app.undo_stack[app.undo_cursor].gen

		// Collect all deduplicated B-rep blobs referenced by live state OR any packed version
		blob_list := make([dynamic]PLYP2_Blob_Input, 0, len(app.brep_blobs), app.allocator)
		for b in app.brep_blobs {
			if len(b.bytes) == 0 { continue }
			needed := (b.id == app.curr_blob_id || b.id == app.prev_blob_id || version_store_uses_blob(&app.versions, b.id))
			if needed {
				append(&blob_list, PLYP2_Blob_Input{id = b.id, hash = b.hash, label = b.label, bytes = b.bytes})
			}
		}
		meta := app_capture_version_meta(app)

		if !app.headless {
			st := &app.async_save
			st^ = Async_Save_State{
				in_flight        = true,
				saved_gen        = saved_gen,
				saved_version_id = ver_id,
				str_pool         = str_pool_clone(&app.vector_space.str_pool, app.allocator),
				proj_pool        = proj_pool_clone(&app.vector_space.proj_pool, app.allocator),
				versions         = version_store_clone(&app.versions, app.allocator),
				items            = app_pack_live_items(&app.vector_space, app.allocator),
				blobs            = blob_list,
			}
			pn := min(len(full_path), len(st.path_buf))
			if pn > 0 { mem.copy(&st.path_buf[0], raw_data(full_path), pn) }
			st.path_len = pn
			st.ser_input = PLYP2_Serialize_Input{
				str_pool     = &st.str_pool,
				proj_pool    = &st.proj_pool,
				versions     = &st.versions,
				meta         = meta,
				items        = st.items,
				curr_blob_id = app.curr_blob_id,
				prev_blob_id = app.prev_blob_id,
				blobs        = st.blobs[:],
			}
			st.spmd_job = PLYP2_SPMD_Job{
				input     = &st.ser_input,
				out_alloc = app.allocator,
			}
			if !worker_pool_dispatch(&app.pool, Job_Request{kind = .Save_Project, proc_fn = spmd_async_save_project_job, user_data = st}) {
				async_save_cleanup_unconsumed(st, app.allocator)
				app_set_status(app, "Failed to dispatch project save")
				return false
			}
			app_set_status(app, "Saving project v%d -> %s...", ver_id, full_path)
			return true
		}

		// Headless deterministic synchronous save (using SPMD pool)
		defer delete(blob_list)
		packed_items := app_pack_live_items(&app.vector_space, context.temp_allocator)
		ser_in := PLYP2_Serialize_Input{
			str_pool     = &app.vector_space.str_pool,
			proj_pool    = &app.vector_space.proj_pool,
			versions     = &app.versions,
			meta         = meta,
			items        = packed_items,
			curr_blob_id = app.curr_blob_id,
			prev_blob_id = app.prev_blob_id,
			blobs        = blob_list[:],
		}
		job := PLYP2_SPMD_Job{input = &ser_in, out_alloc = app.allocator}
		if app.pool.lane_count > 1 && worker_pool_active_job(&app.pool) == .None {
			worker_pool_dispatch_and_wait(&app.pool, Job_Request{kind = .Save_Project, proc_fn = plyp2_serialize_spmd_proc, user_data = &job})
		} else {
			lane_run_inline(plyp2_serialize_spmd_proc, &job)
		}
		defer if len(job.out_buf) > 0 { delete(job.out_buf, app.allocator) }

		if werr := os.write_entire_file(full_path, job.out_buf); werr != nil {
			app_set_status(app, "Failed to save '%s': %v", full_path, werr)
			return false
		}
		app_set_project_path(app, full_path)
		app.saved_entry_gen = saved_gen
		app_set_last_export(app, full_path)
		app_set_status(app, "Saved project v%d -> %s", ver_id, full_path)
		return true

	case Cmd_Load_Project:
		if !app.headless && (app.async_save.in_flight || app.async_load.in_flight || worker_pool_active_job(&app.pool) != .None) {
			app_set_status(app, "Busy: background save/load in progress")
			return false
		}
		target_path := c.path
		if len(target_path) == 0 {
			if app.open_dialog_fn != nil {
				def := app.project_path_len > 0 ? app_get_project_path(app) : ""
				if dlg_path, ok_dlg := app.open_dialog_fn(app.dialog_ctx, def, context.temp_allocator); ok_dlg && len(dlg_path) > 0 {
					target_path = dlg_path
				} else {
					app_set_status(app, "Open project cancelled")
					return false
				}
			} else {
				app_set_status(app, "Open project: path required")
				return false
			}
		}

		full_path := app_resolve_out_path(app, target_path)
		if !app.headless {
			return app_dispatch_async_load(app, .Project, full_path)
		}

		raw, rerr := os.read_entire_file(full_path, app.allocator)
		if rerr != nil {
			app_set_status(app, "Failed to open '%s': %v", full_path, rerr)
			return false
		}
		defer delete(raw, app.allocator)

		tmp_vs: Vector_Space_State
		vector_space_init(&tmp_vs, app.vector_space.allocator)
		tmp_versions: Version_Store
		version_store_init(&tmp_versions, app.allocator)
		unpack_res, ok_p := plyp_parse_and_unpack(raw, &tmp_vs, &tmp_versions, app.allocator)
		if !ok_p {
			version_store_destroy(&tmp_versions)
			vector_space_destroy(&tmp_vs)
			app_set_status(app, "Invalid project file '%s'", full_path)
			return false
		}
		defer delete(unpack_res.blobs)

		new_curr: ^Render_Snapshot = nil
		new_prev: ^Render_Snapshot = nil
		for b in unpack_res.blobs {
			if b.id == unpack_res.curr_blob_id && len(b.bytes) > 0 {
				app.next_gen += 1
				s, err := snapshot_create_from_bytes(b.bytes, app.next_gen, b.label, &app.pool, app.allocator)
				if err != .None {
					if new_prev != nil { snapshot_destroy(new_prev, app.allocator) }
					version_store_destroy(&tmp_versions)
					vector_space_destroy(&tmp_vs)
					app_set_status(app, "Invalid project BRP0 '%s': %v", full_path, err)
					return false
				}
				new_curr = s
			}
			if b.id == unpack_res.prev_blob_id && len(b.bytes) > 0 {
				app.next_gen += 1
				s, err := snapshot_create_from_bytes(b.bytes, app.next_gen, b.label, &app.pool, app.allocator)
				if err != .None {
					if new_curr != nil { snapshot_destroy(new_curr, app.allocator) }
					version_store_destroy(&tmp_versions)
					vector_space_destroy(&tmp_vs)
					app_set_status(app, "Invalid project prev BRP0 '%s': %v", full_path, err)
					return false
				}
				new_prev = s
			}
		}

		diff_computed: Model_Diff
		if new_curr != nil && new_prev != nil {
			diff_computed = diff_compute(new_prev, new_curr, &tmp_vs, app.allocator)
		}
		app_commit_loaded_project(
			app,
			full_path,
			new_curr,
			new_prev,
			&tmp_vs,
			&tmp_versions,
			unpack_res.meta,
			unpack_res.curr_blob_id,
			unpack_res.prev_blob_id,
			unpack_res.blobs[:],
			diff_computed,
		)
		return true

	case Cmd_Create_Version:
		lbl := (len(c.label) > 0) ? c.label : "Checkpoint"
		vid := app_create_version_entry(app, c.trigger, lbl)
		app_set_status(app, "Created version v%d (%s)", vid, lbl)
		return true

	case Cmd_Restore_Version:
		slot := version_store_find(&app.versions, c.version_id)
		if slot < 0 {
			app_set_status(app, "Version v%d not found", c.version_id)
			return false
		}
		target_curr := app.versions.curr_blob_ids[slot]
		target_prev := app.versions.prev_blob_ids[slot]
		target_meta := app.versions.metas[slot]

		if target_curr == app.curr_blob_id && target_prev == app.prev_blob_id {
			version_store_extract_items(&app.versions, slot, &app.vector_space.items)
			app.versions.active_id = c.version_id
			app_apply_version_meta(app, target_meta, app.prev_snapshot != nil)
			vector_space_recompute_ids(&app.vector_space)
			app_reconcile_diff_after_restore(app)
			if app.diff.active && len(app.diff.changes) > 0 {
				app_open_and_focus_diff_solver(app)
			} else {
				app_close_auto_diff_solver(app)
			}
			app.flat_prompt = Flat_Prompt_State{}
			app.hovered_face = max(u32)
			app.hovered_body = max(u32)
			app.needs_redraw = true
			if !app.headless {
				app_push_undo_snapshot(app)
			}
			app_set_status(app, "Restored version v%d", c.version_id)
			return true
		}

		cb := (target_curr != 0) ? app_find_brep_blob(app, target_curr) : nil
		pb := (target_prev != 0) ? app_find_brep_blob(app, target_prev) : nil
		if (target_curr != 0 && cb == nil) || (target_prev != 0 && pb == nil) {
			app_set_status(app, "Version v%d missing B-rep blob", c.version_id)
			return false
		}

		if !app.headless {
			if app.async_load.in_flight || app.async_save.in_flight || worker_pool_active_job(&app.pool) != .None {
				app_set_status(app, "Busy: background job in progress")
				return false
			}
			app.next_gen += 2
			st := &app.async_load
			st^ = Async_Load_State{
				kind                = .Restore_Version,
				in_flight           = true,
				generation          = app.next_gen - 1,
				allocator           = app.allocator,
				result_meta         = target_meta,
				result_curr_blob_id = target_curr,
				result_prev_blob_id = target_prev,
				result_version_id   = c.version_id,
			}
			if cb != nil && len(cb.bytes) > 0 {
				buf, _ := mem.alloc_bytes(len(cb.bytes), 8, app.allocator)
				mem.copy(raw_data(buf), raw_data(cb.bytes), len(cb.bytes))
				st.input_buf = buf
				n := min(len(cb.label), len(st.name_buf))
				if n > 0 { mem.copy(&st.name_buf[0], raw_data(cb.label), n) }
				st.name_len = n
			}
			if pb != nil && len(pb.bytes) > 0 {
				buf, _ := mem.alloc_bytes(len(pb.bytes), 8, app.allocator)
				mem.copy(raw_data(buf), raw_data(pb.bytes), len(pb.bytes))
				st.prev_input_buf = buf
				n := min(len(pb.label), len(st.prev_name_buf))
				if n > 0 { mem.copy(&st.prev_name_buf[0], raw_data(pb.label), n) }
				st.prev_name_len = n
			}
			vector_space_init(&st.result_vs, app.allocator)
			str_pool_destroy(&st.result_vs.str_pool)
			proj_pool_destroy(&st.result_vs.proj_pool)
			st.result_vs.str_pool = str_pool_clone(&app.vector_space.str_pool, app.allocator)
			st.result_vs.proj_pool = proj_pool_clone(&app.vector_space.proj_pool, app.allocator)
			st.has_result_vs = true
			version_store_extract_items(&app.versions, slot, &st.result_vs.items)
			if !worker_pool_dispatch(&app.pool, Job_Request{kind = .Restore_Version, proc_fn = spmd_async_load_job, user_data = st}) {
				async_load_cleanup_unconsumed(st, app.allocator)
				return false
			}
			app_set_status(app, "Restoring version v%d...", c.version_id)
			return true
		}

		// Headless synchronous restore across blobs
		new_curr: ^Render_Snapshot = nil
		new_prev: ^Render_Snapshot = nil
		if cb != nil {
			app.next_gen += 1
			s, err := snapshot_create_from_bytes(cb.bytes, app.next_gen, cb.label, &app.pool, app.allocator)
			if err != .None { return false }
			new_curr = s
		}
		if pb != nil {
			app.next_gen += 1
			s, err := snapshot_create_from_bytes(pb.bytes, app.next_gen, pb.label, &app.pool, app.allocator)
			if err != .None {
				if new_curr != nil { snapshot_destroy(new_curr, app.allocator) }
				return false
			}
			new_prev = s
		}

		was_diff_active := app.diff.active
		old_curr := intrinsics.atomic_exchange_explicit(&app.snapshot, new_curr, .Acq_Rel)
		if old_curr != nil { snapshot_destroy(old_curr, app.allocator) }
		if app.prev_snapshot != nil { snapshot_destroy(app.prev_snapshot, app.allocator) }
		app.prev_snapshot = new_prev
		app.curr_blob_id = target_curr
		app.prev_blob_id = target_prev

		version_store_extract_items(&app.versions, slot, &app.vector_space.items)
		app.versions.active_id = c.version_id
		diff_destroy(&app.diff)
		if new_curr != nil && new_prev != nil {
			app.diff = diff_compute(new_prev, new_curr, &app.vector_space, app.allocator)
		}
		app_apply_version_meta(app, target_meta, new_prev != nil)
		vector_space_recompute_ids(&app.vector_space)
		app_collapse_all_outliner_nodes(app)
		app_reconcile_diff_after_restore(app)
		if !was_diff_active && app.diff.active && len(app.diff.changes) > 0 {
			app_open_and_focus_diff_solver(app)
		} else if was_diff_active && !app.diff.active {
			app_close_auto_diff_solver(app)
		}
		app.flat_prompt = Flat_Prompt_State{}
		app.hovered_face = max(u32)
		app.hovered_body = max(u32)
		app.needs_redraw = true
		app_set_status(app, "Restored version v%d", c.version_id)
		return true

	case Cmd_Delete_Version:
		if !version_store_delete(&app.versions, c.version_id) {
			return false
		}
		app_prune_unused_resources(app, true)
		app_set_status(app, "Deleted version v%d", c.version_id)
		return true
	}
	return false
}

app_consume_server_ingest :: proc(app: ^App_State) {
	if snap, ok := ingest_server_take_pending(&app.server); ok {
		if !app.headless && !app.async_load.in_flight && worker_pool_active_job(&app.pool) == .None {
			// Transfer pre-parsed snapshot directly to SPMD worker lanes (zero copy, zero double parse)
			_ = app_dispatch_async_load_snapshot(app, snap)
		} else {
			app.command_count += 1
			app.next_gen += 1
			snap.generation = app.next_gen
			pd := Snapshot_Prep_Job_Data{snap = snap}
			if app.pool.lane_count > 1 && worker_pool_active_job(&app.pool) == .None {
				worker_pool_dispatch_and_wait(&app.pool, Job_Request{kind = .Ingest_BRP0_Buf, proc_fn = spmd_prepare_snapshot_job, user_data = &pd})
			} else {
				lane_run_inline(spmd_prepare_snapshot_job, &pd)
			}
			is_update := app_is_same_design_update(app_get_snapshot(app), snap)
			app_publish_snapshot(app, snap, is_update, is_update)
			if !is_update { camera_fit_bbox(&app.camera, snap.model.bbox) }
			app_clear_part_selection(app)
			app.hovered_face = max(u32)
			app.hovered_body = max(u32)
			app_set_status(app, "Ingested '%s' (%d parts)", snap.source_label, len(snap.model.bodies))
			app_record_undo_after_model_load(app)
		}
	}
}

app_drain_commands :: proc(app: ^App_State) -> int {
	n := len(app.cmd_queue)
	for i := 0; i < len(app.cmd_queue); i += 1 {
		_ = app_execute_command(app, app.cmd_queue[i])
	}
	clear(&app.cmd_queue)
	return n
}

// --- 2D Vector Space Curve & Git-Diff Emitter (Zero Grid, Zero Labels!) ---

vector_mm_to_screen :: proc(vs: ^Vector_Space_State, vr: Rect, p_mm: Vec2_f64) -> Vec2 {
	pad := f32(28.0)
	z := f64(vs.zoom)
	return Vec2{
		f32(f64(vr.x0 + pad) + (p_mm.x + vs.pan_mm.x) * z),
		f32(f64(vr.y0 + pad) + (p_mm.y + vs.pan_mm.y) * z),
	}
}

vector_screen_to_mm :: proc(vs: ^Vector_Space_State, vr: Rect, screen_pos: Vec2) -> Vec2_f64 {
	pad := f64(28.0)
	inv_z := 1.0 / max(f64(vs.zoom), 0.01)
	return Vec2_f64{
		(f64(screen_pos.x) - f64(vr.x0) - pad) * inv_z - vs.pan_mm.x,
		(f64(screen_pos.y) - f64(vr.y0) - pad) * inv_z - vs.pan_mm.y,
	}
}

vector_emit_proj_face :: proc(
	dl: ^Vector_2D_Draw_List,
	vs: ^Vector_Space_State,
	vr: Rect,
	offset_mm: Vec2_f64,
	rotation_deg: f64,
	proj: ^Proj_Face_2D,
	outer_col: u32,
	inner_col: u32,
	dash_mode: u32,
	score_col: u32 = 0,
	engrave_col: u32 = 0,
) {
	b := proj.bbox
	map_pt :: proc(vs: ^Vector_Space_State, vr: Rect, offset_mm: Vec2_f64, rotation_deg: f64, b: BBox2_f64, p: Vec2_f64) -> Vec2 {
		local := flat_map_point_sheet_mm(offset_mm, rotation_deg, b, p)
		return vector_mm_to_screen(vs, vr, local)
	}

	for lp in proj.loops {
		col := lp.is_outer ? outer_col : inner_col
		switch lp.layer {
		case .Cut:
		case .Score:
			if score_col != 0 { col = score_col }
		case .Engrave:
			if engrave_col != 0 { col = engrave_col }
		}
		dist: f32 = 0
		for seg in lp.segments {
			switch seg.kind {
			case .Line:
				dist = vec2d_push_line(dl, map_pt(vs, vr, offset_mm, rotation_deg, b, seg.p0), map_pt(vs, vr, offset_mm, rotation_deg, b, seg.p1), col, dash_mode, dist)
			case .Arc:
				span := seg.is_ccw \
					? normalize_angle_2pi(seg.end_angle - seg.start_angle) \
					: normalize_angle_2pi(seg.start_angle - seg.end_angle)
				if span <= 1e-9 { span = 2.0 * math.PI }
				r_px := seg.radius * f64(vs.zoom)
				cos_v := clamp_f64(1.0 - 0.35 / max(r_px, 1.0), -1.0, 1.0)
				dth := max(f64(1e-3), 2.0 * math.acos(cos_v))
				steps := clamp(int(math.ceil(span / dth)), 8, 256)
				prev_p := Vec2_f64{seg.center.x + seg.radius * math.cos(seg.start_angle), seg.center.y + seg.radius * math.sin(seg.start_angle)}
				for s in 1 ..= steps {
					t := f64(s) / f64(steps)
					ang := seg.is_ccw ? (seg.start_angle + span * t) : (seg.start_angle - span * t)
					cur_p := Vec2_f64{seg.center.x + seg.radius * math.cos(ang), seg.center.y + seg.radius * math.sin(ang)}
					dist = vec2d_push_line(dl, map_pt(vs, vr, offset_mm, rotation_deg, b, prev_p), map_pt(vs, vr, offset_mm, rotation_deg, b, cur_p), col, dash_mode, dist)
					prev_p = cur_p
				}
			case .Circle:
				r_px := seg.radius * f64(vs.zoom)
				cos_v := clamp_f64(1.0 - 0.35 / max(r_px, 1.0), -1.0, 1.0)
				dth := max(f64(1e-3), 2.0 * math.acos(cos_v))
				steps := clamp(int(math.ceil(2.0 * math.PI / dth)), 24, 256)
				prev_p := Vec2_f64{seg.center.x + seg.radius, seg.center.y}
				for s in 1 ..= steps {
					ang := 2.0 * math.PI * f64(s) / f64(steps)
					cur_p := Vec2_f64{seg.center.x + seg.radius * math.cos(ang), seg.center.y + seg.radius * math.sin(ang)}
					dist = vec2d_push_line(dl, map_pt(vs, vr, offset_mm, rotation_deg, b, prev_p), map_pt(vs, vr, offset_mm, rotation_deg, b, cur_p), col, dash_mode, dist)
					prev_p = cur_p
				}
			case .Polyline:
				for i := 1; i < len(seg.points); i += 1 {
					dist = vec2d_push_line(dl, map_pt(vs, vr, offset_mm, rotation_deg, b, seg.points[i - 1]), map_pt(vs, vr, offset_mm, rotation_deg, b, seg.points[i]), col, dash_mode, dist)
				}
			case .Cubic_Bezier:
				sp0 := map_pt(vs, vr, offset_mm, rotation_deg, b, seg.p0)
				sc1 := map_pt(vs, vr, offset_mm, rotation_deg, b, seg.c1)
				sc2 := map_pt(vs, vr, offset_mm, rotation_deg, b, seg.c2)
				sp1 := map_pt(vs, vr, offset_mm, rotation_deg, b, seg.p1)
				pts := make([dynamic]Vec2_f64, 0, 16, context.temp_allocator)
				append(&pts, Vec2_f64{f64(sp0.x), f64(sp0.y)})
				cubic_bezier_flatten(
					{f64(sp0.x), f64(sp0.y)},
					{f64(sc1.x), f64(sc1.y)},
					{f64(sc2.x), f64(sc2.y)},
					{f64(sp1.x), f64(sp1.y)},
					0.35,
					&pts,
				)
				for i := 1; i < len(pts); i += 1 {
					dist = vec2d_push_line(
						dl,
						Vec2{f32(pts[i - 1].x), f32(pts[i - 1].y)},
						Vec2{f32(pts[i].x), f32(pts[i].y)},
						col, dash_mode, dist,
					)
				}
			}
		}
	}
}

vector_emit_proj_pool_entry :: proc(
	dl: ^Vector_2D_Draw_List,
	vs: ^Vector_Space_State,
	vr: Rect,
	offset_mm: Vec2_f64,
	rotation_deg: f64,
	proj_id: u32,
	outer_col: u32,
	inner_col: u32,
	dash_mode: u32,
	score_col: u32 = 0,
	engrave_col: u32 = 0,
) {
	pp := &vs.proj_pool
	slot := proj_pool_slot(pp, proj_id)
	if slot < 0 { return }
	b := pp.bboxes[slot]
	map_pt :: proc(vs: ^Vector_Space_State, vr: Rect, offset_mm: Vec2_f64, rotation_deg: f64, b: BBox2_f64, p: Vec2_f64) -> Vec2 {
		local := flat_map_point_sheet_mm(offset_mm, rotation_deg, b, p)
		return vector_mm_to_screen(vs, vr, local)
	}

	ls := int(pp.loop_start[slot])
	lc := int(pp.loop_count[slot])
	for li in 0 ..< lc {
		lp := pp.loops[ls + li]
		col := (lp.is_outer != 0) ? outer_col : inner_col
		switch Proj_Layer(lp.layer) {
		case .Cut:
		case .Score:
			if score_col != 0 { col = score_col }
		case .Engrave:
			if engrave_col != 0 { col = engrave_col }
		}
		dist: f32 = 0
		ss := int(lp.seg_start)
		for si in 0 ..< int(lp.seg_count) {
			seg := pp.segs[ss + si]
			switch Proj_Seg_Kind(seg.kind) {
			case .Line:
				dist = vec2d_push_line(dl, map_pt(vs, vr, offset_mm, rotation_deg, b, seg.p0), map_pt(vs, vr, offset_mm, rotation_deg, b, seg.p1), col, dash_mode, dist)
			case .Arc:
				is_ccw := seg.is_ccw != 0
				span := is_ccw \
					? normalize_angle_2pi(seg.end_angle - seg.start_angle) \
					: normalize_angle_2pi(seg.start_angle - seg.end_angle)
				if span <= 1e-9 { span = 2.0 * math.PI }
				r_px := seg.radius * f64(vs.zoom)
				cos_v := clamp_f64(1.0 - 0.35 / max(r_px, 1.0), -1.0, 1.0)
				dth := max(f64(1e-3), 2.0 * math.acos(cos_v))
				steps := clamp(int(math.ceil(span / dth)), 8, 256)
				prev_p := Vec2_f64{seg.center.x + seg.radius * math.cos(seg.start_angle), seg.center.y + seg.radius * math.sin(seg.start_angle)}
				for s in 1 ..= steps {
					t := f64(s) / f64(steps)
					ang := is_ccw ? (seg.start_angle + span * t) : (seg.start_angle - span * t)
					cur_p := Vec2_f64{seg.center.x + seg.radius * math.cos(ang), seg.center.y + seg.radius * math.sin(ang)}
					dist = vec2d_push_line(dl, map_pt(vs, vr, offset_mm, rotation_deg, b, prev_p), map_pt(vs, vr, offset_mm, rotation_deg, b, cur_p), col, dash_mode, dist)
					prev_p = cur_p
				}
			case .Circle:
				r_px := seg.radius * f64(vs.zoom)
				cos_v := clamp_f64(1.0 - 0.35 / max(r_px, 1.0), -1.0, 1.0)
				dth := max(f64(1e-3), 2.0 * math.acos(cos_v))
				steps := clamp(int(math.ceil(2.0 * math.PI / dth)), 24, 256)
				prev_p := Vec2_f64{seg.center.x + seg.radius, seg.center.y}
				for s in 1 ..= steps {
					ang := 2.0 * math.PI * f64(s) / f64(steps)
					cur_p := Vec2_f64{seg.center.x + seg.radius * math.cos(ang), seg.center.y + seg.radius * math.sin(ang)}
					dist = vec2d_push_line(dl, map_pt(vs, vr, offset_mm, rotation_deg, b, prev_p), map_pt(vs, vr, offset_mm, rotation_deg, b, cur_p), col, dash_mode, dist)
					prev_p = cur_p
				}
			case .Polyline:
				ps := int(seg.pt_start)
				for i := 1; i < int(seg.pt_count); i += 1 {
					p0 := Vec2_f64{pp.pts_x[ps + i - 1], pp.pts_y[ps + i - 1]}
					p1 := Vec2_f64{pp.pts_x[ps + i], pp.pts_y[ps + i]}
					dist = vec2d_push_line(dl, map_pt(vs, vr, offset_mm, rotation_deg, b, p0), map_pt(vs, vr, offset_mm, rotation_deg, b, p1), col, dash_mode, dist)
				}
			case .Cubic_Bezier:
				sp0 := map_pt(vs, vr, offset_mm, rotation_deg, b, seg.p0)
				sc1 := map_pt(vs, vr, offset_mm, rotation_deg, b, seg.c1)
				sc2 := map_pt(vs, vr, offset_mm, rotation_deg, b, seg.c2)
				sp1 := map_pt(vs, vr, offset_mm, rotation_deg, b, seg.p1)
				pts := make([dynamic]Vec2_f64, 0, 16, context.temp_allocator)
				append(&pts, Vec2_f64{f64(sp0.x), f64(sp0.y)})
				cubic_bezier_flatten(
					{f64(sp0.x), f64(sp0.y)},
					{f64(sc1.x), f64(sc1.y)},
					{f64(sc2.x), f64(sc2.y)},
					{f64(sp1.x), f64(sp1.y)},
					0.35,
					&pts,
				)
				for i := 1; i < len(pts); i += 1 {
					dist = vec2d_push_line(
						dl,
						Vec2{f32(pts[i - 1].x), f32(pts[i - 1].y)},
						Vec2{f32(pts[i].x), f32(pts[i].y)},
						col, dash_mode, dist,
					)
				}
			}
		}
	}
}

app_emit_vector_space_geometry :: proc(app: ^App_State, vr: Rect, dl: ^Vector_2D_Draw_List) {
	if dl == nil || rect_width(vr) < 8 || rect_height(vr) < 8 { return }
	vs := &app.vector_space
	ui := &app.ui

	col_added := ui_theme_color(ui, .Diff_Added)
	col_removed := ui_theme_color(ui, .Diff_Removed)
	col_unchanged := ui_theme_color(ui, .Diff_Unchanged)
	col_selected := ui_theme_color(ui, .Selection_Outline)
	col_warn := ui_theme_color(ui, .Diff_Modified)
	col_white := pack_rgba8(248, 248, 252, 255)
	col_sheet := pack_rgba8(216, 216, 216, 255)
	col_sheet_hov := col_white
	col_part := pack_rgba8(196, 196, 206, 255)
	col_score := pack_rgba8(52, 211, 153, 255)
	col_engrave := pack_rgba8(192, 132, 252, 255)
	col_label := pack_rgba8(196, 196, 196, 255)
	col_dim := pack_rgba8(72, 72, 80, 255)

	vs_search, vs_search_sel := app_active_pane_search(app, .Vector_Space)
	mouse_in_vec := rect_contains(vr, ui.input.mouse_pos) && app.palette.kind == .None && !ui.drag_tab.active
	vec_modal_active := app.vec_transform_active || app.vec_align.active || app.vec_pattern.active
	if mouse_in_vec && !vec_modal_active {
		vs.hovered_item = app_pick_vector_item(vs, vr, ui.input.mouse_pos, app.diff.active, app.diff.mode)
	} else {
		vs.hovered_item = FLAT_ITEM_NONE
	}

	// Build search match state per item index in deterministic array order
	vs_match_idx := 0
	is_search_hit := make([]bool, len(vs.items), context.temp_allocator)
	is_search_dim := make([]bool, len(vs.items), context.temp_allocator)
	if len(vs_search) > 0 {
		for &it, idx in vs.items {
			if fuzzy_match_ci(app_flat_item_search_text(vs, &it), vs_search) {
				is_search_hit[idx] = (vs_match_idx == vs_search_sel)
				vs_match_idx += 1
			} else {
				is_search_dim[idx] = true
			}
		}
	}

	// Draw in semantic Z-order: Sheet -> Part -> Label
	active_diff_pg := u32(0)
	if app.diff.active && app.diff.active_change >= 0 && app.diff.active_change < len(app.diff.changes) {
		active_diff_pg = app.diff.changes[app.diff.active_change].part_group_id
	}
	relink_pg := u32(0)
	if app.diff.relink_active && app.diff.relink_change_idx >= 0 && app.diff.relink_change_idx < len(app.diff.changes) {
		relink_pg = app.diff.changes[app.diff.relink_change_idx].part_group_id
	}
	snap := app_get_snapshot(app)

	draw_order := [3]Flat_Item_Kind{.Sheet, .Part, .Label}
	for kind in draw_order {
		for &it, idx in vs.items {
			if it.kind != kind { continue }
			if it.kind == .Part && app.diff.active && app.diff.mode == .Changes_Only && it.diff_kind == .Unchanged { continue }

			if it.arrival_t > 0.005 {
				dt := clamp_f32(ui.input.dt, 0.001, 0.05)
				nxt, anim := exp_smooth_f32(it.arrival_t, 0.0, 6.0, dt)
				it.arrival_t = nxt
				if anim { ui.animating = true }
			}

			is_sel := it.selected || flat_item_has_selected_group_ancestor(vs, &it)
			is_hov := vs.hovered_item == it.id
			search_dim := is_search_dim[idx]
			search_hit := is_search_hit[idx]
			w_pos, w_rot := flat_item_world_pose(vs, &it)

			if it.kind == .Sheet {
				col := col_sheet
				if search_dim {
					col = col_dim
				} else if is_sel {
					col = col_selected
				} else if is_hov || search_hit {
					col = col_sheet_hov
				}
				corners := flat_item_world_corners_mm(vs, &it)
				dist: f32 = 0
				for k in 0 ..< 4 {
					p0 := vector_mm_to_screen(vs, vr, corners[k])
					p1 := vector_mm_to_screen(vs, vr, corners[(k + 1) % 4])
					dist = vec2d_push_line(dl, p0, p1, col, 0, dist)
				}
				continue
			}

			if it.kind == .Label {
				col := col_label
				if search_dim {
					col = col_dim
				} else if is_sel {
					col = col_selected
				} else if is_hov || search_hit {
					col = col_white
				}
				if lp_proj := vector_space_get_label_proj(vs, &it); lp_proj != nil {
					vector_emit_proj_face(dl, vs, vr, w_pos, w_rot, lp_proj, col, col, 0)
				}
				continue
			}

			// .Part (with non-destructive old/new git-diff overlay, focus halo, and live re-link preview)
			has_prev := flat_item_has_prev_proj(&it)
			has_pend := flat_item_has_pending_proj(&it)
			show_old := (!app.diff.active && has_prev) || (app.diff.active && app.diff.mode != .New_Only)
			show_new := !app.diff.active || app.diff.mode != .Old_Only

			if it.diff_kind == .Removed {
				if show_old {
					vector_emit_proj_pool_entry(dl, vs, vr, w_pos, w_rot, it.proj_id, col_removed, col_removed, 1)
				}
			} else if has_pend {
				if show_old {
					vector_emit_proj_pool_entry(dl, vs, vr, w_pos, w_rot, it.proj_id, col_removed, col_removed, 1)
				}
				if show_new {
					nc := is_sel ? col_selected : (is_hov ? col_white : col_added)
					vector_emit_proj_pool_entry(dl, vs, vr, w_pos, w_rot, it.pending_proj_id, nc, nc, 0, nc, nc)
				}
			} else {
				if has_prev && show_old {
					vector_emit_proj_pool_entry(dl, vs, vr, w_pos, w_rot, it.prev_proj_id, col_removed, col_removed, 1)
				}
				if show_new {
					oc := col_part
					ic := col_part
					sc_col := col_score
					eg_col := col_engrave
					if search_dim {
						oc = col_dim
						ic = col_dim
						sc_col = col_dim
						eg_col = col_dim
					} else if app.diff.active {
						if it.stale {
							oc = col_warn
							ic = col_warn
						} else {
							switch it.diff_kind {
							case .Added, .Modified, .Moved:
								oc = col_added
								ic = col_added
							case .Unchanged:
								oc = col_unchanged
								ic = col_unchanged
							case .Removed:
								oc = col_removed
								ic = col_removed
							}
						}
						sc_col = oc
						eg_col = oc
					} else if it.overhang_warn {
						oc = col_warn
						ic = col_warn
					}
					if is_sel {
						oc = col_selected
						ic = col_selected
						sc_col = col_selected
						eg_col = col_selected
					} else if is_hov || search_hit {
						oc = col_white
						ic = col_white
					}
					vector_emit_proj_pool_entry(dl, vs, vr, w_pos, w_rot, it.proj_id, oc, ic, 0, sc_col, eg_col)
				}
			}

			// Live Re-link candidate preview over missing part
			if snap != nil && relink_pg != 0 && it.part_group_id == relink_pg &&
			   (app.diff.relink_hover_comp != max(u32) || app.diff.relink_hover_body != max(u32)) {
				cand_proj: Proj_Face_2D
				perr := Project_Error.Face_Not_Planar
				if app.diff.relink_hover_comp != max(u32) && int(app.diff.relink_hover_comp) < len(snap.comp_analysis) &&
				   snap.comp_analysis[app.diff.relink_hover_comp].lay_flattable {
					cand_proj, perr = project_component_flat(&snap.model, int(app.diff.relink_hover_comp), snap.comp_analysis[app.diff.relink_hover_comp], it.flipped_side, context.temp_allocator)
				} else if app.diff.relink_hover_body != max(u32) && int(app.diff.relink_hover_body) < len(snap.model.bodies) {
					if fid, ok_f := brep_best_planar_face_for_body(&snap.model, app.diff.relink_hover_body); ok_f {
						cand_proj, perr = project_planar_face(&snap.model, fid, context.temp_allocator)
					}
				}
				if perr == .None {
					col_relink := pack_rgba8(80, 224, 240, 235)
					vector_emit_proj_face(dl, vs, vr, w_pos, w_rot, &cand_proj, col_relink, col_relink, 1)
				}
			}

			// Crisp corner-bracket focus halo around active conflict in Vector Space
			if app.diff.active && active_diff_pg != 0 && it.part_group_id == active_diff_pg {
				corners := flat_item_world_corners_mm(vs, &it)
				sc_c: [4]Vec2
				for k in 0 ..< 4 { sc_c[k] = vector_mm_to_screen(vs, vr, corners[k]) }
				halo_col := pack_rgba8(255, 224, 96, 235)
				arm := f32(8.0)
				for k in 0 ..< 4 {
					p := sc_c[k]
					n_next := sc_c[(k + 1) % 4] - p
					n_prev := sc_c[(k + 3) % 4] - p
					ln := max(length32({n_next.x, n_next.y, 0}), 1.0)
					lp := max(length32({n_prev.x, n_prev.y, 0}), 1.0)
					_ = vec2d_push_line(dl, p, p + n_next * (min(arm, ln * 0.4) / ln), halo_col, 0, 0)
					_ = vec2d_push_line(dl, p, p + n_prev * (min(arm, lp * 0.4) / lp), halo_col, 0, 0)
				}
			}
		}
	}

	// Minimalist midpoint origin crosshair + dashed lever line (or R+A edge-align highlight/guide)
	if app.vec_transform_active && app.vec_transform_rotating {
		piv_px := vector_mm_to_screen(vs, vr, app.vec_rot_pivot_mm)
		guide_col := pack_rgba8(240, 240, 248, 220)
		arm := f32(6.0)
		_ = vec2d_push_line(dl, {piv_px.x - arm, piv_px.y}, {piv_px.x + arm, piv_px.y}, guide_col, 0, 0)
		_ = vec2d_push_line(dl, {piv_px.x, piv_px.y - arm}, {piv_px.x, piv_px.y + arm}, guide_col, 0, 0)
		if app.vec_rot_align.active {
			if app.vec_rot_align.has_edge {
				ghost_col := pack_rgba8(80, 224, 240, 165)
				for &it in vs.items {
					if !it.in_transform || it.kind != .Part { continue }
					w_pos, w_rot := flat_item_world_pose(vs, &it)
					sz := flat_item_local_size_mm(vs, &it)
					w_center := w_pos + sz * 0.5
					g_center := app.vec_rot_pivot_mm + rotate_vec2_cw_deg(w_center - app.vec_rot_pivot_mm, app.vec_rot_align.delta_deg)
					g_pos := g_center - sz * 0.5
					g_rot := normalize_deg_180(w_rot + app.vec_rot_align.delta_deg)
					vector_emit_proj_pool_entry(dl, vs, vr, g_pos, g_rot, it.proj_id, ghost_col, ghost_col, 1, ghost_col, ghost_col)
				}

				op0 := vector_mm_to_screen(vs, vr, app.vec_rot_align.orig_p0_mm)
				op1 := vector_mm_to_screen(vs, vr, app.vec_rot_align.orig_p1_mm)
				ep0 := vector_mm_to_screen(vs, vr, app.vec_rot_align.edge_p0_mm)
				ep1 := vector_mm_to_screen(vs, vr, app.vec_rot_align.edge_p1_mm)
				edge_col := pack_rgba8(80, 224, 240, 255)
				ref_col := pack_rgba8(80, 224, 240, 140)

				// Dashed H/V reference guide along aligned preview edge
				if app.vec_rot_align.target_horiz {
					y_ref := (ep0.y + ep1.y) * 0.5
					x_lo := min(ep0.x, ep1.x) - 40.0
					x_hi := max(ep0.x, ep1.x) + 40.0
					_ = vec2d_push_line(dl, {x_lo, y_ref}, {x_hi, y_ref}, ref_col, 1, 0)
				} else {
					x_ref := (ep0.x + ep1.x) * 0.5
					y_lo := min(ep0.y, ep1.y) - 40.0
					y_hi := max(ep0.y, ep1.y) + 40.0
					_ = vec2d_push_line(dl, {x_ref, y_lo}, {x_ref, y_hi}, ref_col, 1, 0)
				}

				// Highlighted reference edge on original item + perpendicular endpoint ticks
				_ = vec2d_push_line(dl, op0, op1, edge_col, 0, 0)
				dv := op1 - op0
				ln := math.hypot(dv.x, dv.y)
				if ln > 1e-3 {
					perp := Vec2{-dv.y / ln, dv.x / ln} * 4.0
					_ = vec2d_push_line(dl, op0 - perp, op0 + perp, edge_col, 0, 0)
					_ = vec2d_push_line(dl, op1 - perp, op1 + perp, edge_col, 0, 0)
				}
			}
		} else {
			_ = vec2d_push_line(dl, piv_px, ui.input.mouse_pos, pack_rgba8(180, 180, 192, 180), 1, 0)
		}
	}

	// Vector Space 'W+R' 2D radius selection circle guide
	if app.w_select.active && app.w_select.in_vector && app.w_select.radius_mode {
		r_col := pack_rgba8(96, 175, 255, 200)
		segs :: 48
		dist_r: f32 = 0
		prev_p := vector_mm_to_screen(vs, vr, app.w_select.vec_origin_mm + Vec2_f64{app.w_select.radius_mm, 0})
		for s in 1 ..= segs {
			ang := 2.0 * math.PI * f64(s) / f64(segs)
			cur_p := vector_mm_to_screen(vs, vr, app.w_select.vec_origin_mm + Vec2_f64{
				app.w_select.radius_mm * math.cos(ang),
				app.w_select.radius_mm * math.sin(ang),
			})
			dist_r = vec2d_push_line(dl, prev_p, cur_p, r_col, 1, dist_r)
			prev_p = cur_p
		}
	}

	// Interactive Align ('A' / 'A+E') guides: initiation crosshair, deadzone ticks, dashed lever, and target alignment line
	if app.vec_align.active {
		sp := app.vec_align.start_px
		cross_col := pack_rgba8(240, 240, 248, 220)
		dz := ALIGN_DEADZONE_PX
		_ = vec2d_push_line(dl, {sp.x - 5, sp.y}, {sp.x + 5, sp.y}, cross_col, 0, 0)
		_ = vec2d_push_line(dl, {sp.x, sp.y - 5}, {sp.x, sp.y + 5}, cross_col, 0, 0)
		dz_col := pack_rgba8(140, 148, 164, 150)
		_ = vec2d_push_line(dl, {sp.x, sp.y - dz}, {sp.x + dz, sp.y}, dz_col, 1, 0)
		_ = vec2d_push_line(dl, {sp.x + dz, sp.y}, {sp.x, sp.y + dz}, dz_col, 1, 0)
		_ = vec2d_push_line(dl, {sp.x, sp.y + dz}, {sp.x - dz, sp.y}, dz_col, 1, 0)
		_ = vec2d_push_line(dl, {sp.x - dz, sp.y}, {sp.x, sp.y - dz}, dz_col, 1, 0)
		_ = vec2d_push_line(dl, sp, ui.input.mouse_pos, pack_rgba8(180, 180, 192, 180), 1, 0)

		if app.vec_align.has_ref_bbox {
			rb := app.vec_align.ref_bbox_mm
			r00 := vector_mm_to_screen(vs, vr, {rb.min.x, rb.min.y})
			r10 := vector_mm_to_screen(vs, vr, {rb.max.x, rb.min.y})
			r11 := vector_mm_to_screen(vs, vr, {rb.max.x, rb.max.y})
			r01 := vector_mm_to_screen(vs, vr, {rb.min.x, rb.max.y})
			box_col := pack_rgba8(140, 156, 184, 120)
			d: f32 = 0
			d = vec2d_push_line(dl, r00, r10, box_col, 1, d)
			d = vec2d_push_line(dl, r10, r11, box_col, 1, d)
			d = vec2d_push_line(dl, r11, r01, box_col, 1, d)
			_ = vec2d_push_line(dl, r01, r00, box_col, 1, d)

			if app.vec_align.mode != .None {
				align_col := app.vec_align.center_mode ? pack_rgba8(80, 224, 240, 240) : col_selected
				ext :: f32(16.0)
				cx_mm := (rb.min.x + rb.max.x) * 0.5
				cy_mm := (rb.min.y + rb.max.y) * 0.5
				switch app.vec_align.mode {
				case .None:
				case .Left:
					a := vector_mm_to_screen(vs, vr, {rb.min.x, rb.min.y})
					b := vector_mm_to_screen(vs, vr, {rb.min.x, rb.max.y})
					_ = vec2d_push_line(dl, {a.x, a.y - ext}, {b.x, b.y + ext}, align_col, 0, 0)
				case .Right:
					a := vector_mm_to_screen(vs, vr, {rb.max.x, rb.min.y})
					b := vector_mm_to_screen(vs, vr, {rb.max.x, rb.max.y})
					_ = vec2d_push_line(dl, {a.x, a.y - ext}, {b.x, b.y + ext}, align_col, 0, 0)
				case .Top:
					a := vector_mm_to_screen(vs, vr, {rb.min.x, rb.min.y})
					b := vector_mm_to_screen(vs, vr, {rb.max.x, rb.min.y})
					_ = vec2d_push_line(dl, {a.x - ext, a.y}, {b.x + ext, b.y}, align_col, 0, 0)
				case .Bottom:
					a := vector_mm_to_screen(vs, vr, {rb.min.x, rb.max.y})
					b := vector_mm_to_screen(vs, vr, {rb.max.x, rb.max.y})
					_ = vec2d_push_line(dl, {a.x - ext, a.y}, {b.x + ext, b.y}, align_col, 0, 0)
				case .Center_H:
					a := vector_mm_to_screen(vs, vr, {rb.min.x, cy_mm})
					b := vector_mm_to_screen(vs, vr, {rb.max.x, cy_mm})
					_ = vec2d_push_line(dl, {a.x - ext, a.y}, {b.x + ext, b.y}, align_col, 0, 0)
				case .Center_V:
					a := vector_mm_to_screen(vs, vr, {cx_mm, rb.min.y})
					b := vector_mm_to_screen(vs, vr, {cx_mm, rb.max.y})
					_ = vec2d_push_line(dl, {a.x, a.y - ext}, {b.x, b.y + ext}, align_col, 0, 0)
				}
			}
		}
	}

	// Zero-alloc Pattern ('T') ghost previews + Axis 1 / Axis 2 guides
	if app.vec_pattern.active {
		pat := &app.vec_pattern
		include, any_sel := vector_space_collect_include_mask(vs, context.temp_allocator)
		if any_sel {
			overlap := pat.gap_1_mm < -1e-3 || (pat.rectangular && pat.gap_2_mm < -1e-3)
			ghost_col := overlap ? col_warn : pack_rgba8(80, 224, 240, 210)
			ghost_inner := overlap ? col_warn : pack_rgba8(80, 224, 240, 155)
			for j in 0 ..< pat.count_2 {
				for i in 0 ..< pat.count_1 {
					if i == 0 && j == 0 { continue }
					cell_off := pat.step_1_mm * f64(i) + pat.step_2_mm * f64(j)
					for &it, idx in vs.items {
						if !include[idx] { continue }
						w_pos, w_rot := flat_item_world_pose(vs, &it)
						if it.kind == .Sheet {
							corners := flat_item_world_corners_mm(vs, &it)
							dist: f32 = 0
							for k in 0 ..< 4 {
								p0 := vector_mm_to_screen(vs, vr, corners[k] + cell_off)
								p1 := vector_mm_to_screen(vs, vr, corners[(k + 1) % 4] + cell_off)
								dist = vec2d_push_line(dl, p0, p1, ghost_col, 1, dist)
							}
						} else if it.kind == .Label {
							if lp_proj := vector_space_get_label_proj(vs, &it); lp_proj != nil {
								vector_emit_proj_face(dl, vs, vr, w_pos + cell_off, w_rot, lp_proj, ghost_col, ghost_inner, 0)
							}
						} else {
							vector_emit_proj_pool_entry(dl, vs, vr, w_pos + cell_off, w_rot, it.proj_id, ghost_col, ghost_inner, 0)
						}
					}
					cp := vector_mm_to_screen(vs, vr, pat.base_center_mm + cell_off)
					_ = vec2d_push_line(dl, {cp.x - 3, cp.y}, {cp.x + 3, cp.y}, ghost_col, 0, 0)
					_ = vec2d_push_line(dl, {cp.x, cp.y - 3}, {cp.x, cp.y + 3}, ghost_col, 0, 0)
				}
			}

			c0_px := vector_mm_to_screen(vs, vr, pat.base_center_mm)
			c1_px := vector_mm_to_screen(vs, vr, pat.base_center_mm + pat.step_1_mm * f64(max(pat.count_1 - 1, 1)))
			ax1_col := (pat.active_axis == 0) ? pack_rgba8(80, 224, 240, 240) : pack_rgba8(160, 176, 196, 170)
			_ = vec2d_push_line(dl, c0_px, c1_px, ax1_col, 1, 0)
			if pat.rectangular && pat.count_2 >= 2 {
				c2_px := vector_mm_to_screen(vs, vr, pat.base_center_mm + pat.step_2_mm * f64(max(pat.count_2 - 1, 1)))
				ax2_col := (pat.active_axis == 1) ? pack_rgba8(80, 224, 240, 240) : pack_rgba8(160, 176, 196, 170)
				_ = vec2d_push_line(dl, c0_px, c2_px, ax2_col, 1, 0)
			}
		}
	}
}

// --- Unified Reusable Palette Catalog (Command Palette + Add Tab Palette) ---

app_build_palette_items :: proc(app: ^App_State, allocator := context.temp_allocator) -> []Palette_Item {
	items := make([dynamic]Palette_Item, 0, 40, allocator)
	target := (app.palette.target_panel == PANEL_NULL) ? app.panels.focused : app.palette.target_panel

	if app.palette.kind == .Add_Tab {
		for kind in View_Kind {
			append(&items, Palette_Item{
				title = view_kind_title(kind),
				badge = "+",
				cmd   = Cmd_Open_View{panel_id = target, view_kind = kind},
			})
		}
		return items[:]
	}

	append(&items,
		Palette_Item{"Undo", "Ctrl+Z", Cmd_Undo{}},
		Palette_Item{"Redo", "Ctrl+Y", Cmd_Redo{}},
		Palette_Item{"Save Project (.plyp)", "Ctrl+S", Cmd_Save_Project{}},
		Palette_Item{"Save Project As... (.plyp)", "Ctrl+Shift+S", Cmd_Save_Project{force_dialog = true}},
		Palette_Item{"Open Project... (.plyp)", "Ctrl+O", Cmd_Load_Project{}},
		Palette_Item{"Create Version Checkpoint", "", Cmd_Create_Version{label = "Checkpoint", trigger = .Manual_Checkpoint}},
		Palette_Item{"New Tab", "Ctrl+T", Cmd_Open_Palette{kind = .Add_Tab, target_panel = target}},
		Palette_Item{"Send Flat (Selected Parts -> Vector Space)", "F", Cmd_Send_Flat{}},
		Palette_Item{"Select Flat Face", "", Cmd_Begin_Flat_Face_Select{}},
		Palette_Item{"Flip Front/Back Side (Selected Flat)", "", Cmd_Flip_Flat_Side{item_id = FLAT_ITEM_NONE}},
		Palette_Item{"Duplicate Selected Items", "Shift+D", Cmd_Duplicate_Selected_Flats{ephemeral = false}},
		Palette_Item{"Align Selected: Left", "A", Cmd_Align_Selected_Flats{mode = .Left}},
		Palette_Item{"Align Selected: Right", "A", Cmd_Align_Selected_Flats{mode = .Right}},
		Palette_Item{"Align Selected: Top", "A", Cmd_Align_Selected_Flats{mode = .Top}},
		Palette_Item{"Align Selected: Bottom", "A", Cmd_Align_Selected_Flats{mode = .Bottom}},
		Palette_Item{"Align Selected: Center Horizontally", "A+E", Cmd_Align_Selected_Flats{mode = .Center_H}},
		Palette_Item{"Align Selected: Center Vertically", "A+E", Cmd_Align_Selected_Flats{mode = .Center_V}},
		Palette_Item{"Add Label to Selected Item", "L", Cmd_Add_Label{parent_id = FLAT_ITEM_NONE, text_height_mm = 8.0, anchor = .Free, ephemeral = false}},
		Palette_Item{"Add Sheet (12x12\")", "", Cmd_Add_Sheet{size_mm = {DEFAULT_SHEET_MM, DEFAULT_SHEET_MM}}},
		Palette_Item{"Delete Selected Vector Items", "Del", Cmd_Delete_Selected_Flats{}},
		Palette_Item{"Select All Parts", "", Cmd_Select_All_Parts{}},
		Palette_Item{"Deselect All", "Esc", Cmd_Clear_Selection{}},
		Palette_Item{"Export Vector Space SVG", "", Cmd_Export_SVG{face_id = max(u32), out_path = "vector_sheet.svg"}},
		Palette_Item{"Export Vector Space DXF", "", Cmd_Export_DXF{face_id = max(u32), out_path = "vector_sheet.dxf"}},
		Palette_Item{"Reload / Toggle Revision", "", Cmd_Reload_Model{}},
		Palette_Item{"Diff Mode: Overlay", "", Cmd_Set_Diff_Mode{mode = .Overlay}},
		Palette_Item{"Diff Mode: New Only", "", Cmd_Set_Diff_Mode{mode = .New_Only}},
		Palette_Item{"Diff Mode: Old Only", "", Cmd_Set_Diff_Mode{mode = .Old_Only}},
		Palette_Item{"Diff Mode: Changes Only", "", Cmd_Set_Diff_Mode{mode = .Changes_Only}},
		Palette_Item{"Hide / Show Selected Parts", "Y", Cmd_Toggle_Hide_Selected{}},
		Palette_Item{"Isolate Selection", "ve", Cmd_Isolate_Selection{}},
		Palette_Item{"Show All", "va", Cmd_Show_All{}},
		Palette_Item{"Isolate Laid (Show Flat Only)", "vd", Cmd_Isolate_Laid{}},
		Palette_Item{"Isolate Unlaid", "vf", Cmd_Isolate_Unlaid{}},
		Palette_Item{"Outliner: Collapse All Child Nodes", "", Cmd_Collapse_All_Child_Nodes{node_idx = max(u32)}},
		Palette_Item{"Next Diff Conflict", "F7", Cmd_Next_Diff_Change{unresolved_only = true}},
		Palette_Item{"Previous Diff Conflict", "Shift+F7", Cmd_Prev_Diff_Change{unresolved_only = true}},
		Palette_Item{"Resolve Diff: Accept Active", "", Cmd_Resolve_Diff_Accept{change_idx = -1}},
		Palette_Item{"Resolve Diff: Keep Old Vector", "", Cmd_Resolve_Diff_Keep_Old{change_idx = -1}},
		Palette_Item{"Resolve Diff: Delete Vector", "", Cmd_Resolve_Diff_Delete_Vector{change_idx = -1}},
		Palette_Item{"Resolve Diff: Re-link Missing Part", "", Cmd_Begin_Relink_Picker{change_idx = -1, pick_3d = false}},
		Palette_Item{"Sync Updated Flats", "", Cmd_Sync_Updated_Flats{}},
		Palette_Item{"Accept Diff Baseline", "", Cmd_Accept_Diff{}},
		Palette_Item{"Open View: Design Space", "+", Cmd_Open_View{panel_id = target, view_kind = .Design_Space}},
		Palette_Item{"Open View: Vector Space", "+", Cmd_Open_View{panel_id = target, view_kind = .Vector_Space}},
		Palette_Item{"Open View: Outliner", "+", Cmd_Open_View{panel_id = target, view_kind = .Outliner}},
		Palette_Item{"Open View: Inspector", "+", Cmd_Open_View{panel_id = target, view_kind = .Inspector}},
		Palette_Item{"Open View: Diff Solver", "+", Cmd_Open_View{panel_id = target, view_kind = .Diff_Inspector}},
		Palette_Item{"Open View: Export Log", "+", Cmd_Open_View{panel_id = target, view_kind = .Export_Log}},
		Palette_Item{"Open View: Versions", "+", Cmd_Open_View{panel_id = target, view_kind = .Versions}},
		Palette_Item{"Toggle Tab Bar Top/Bottom", "", Cmd_Toggle_Tab_Bar_Side{panel_id = target}},
		Palette_Item{"Search Active Pane", "Ctrl+F", Cmd_Toggle_Pane_Search{panel_id = target}},
		Palette_Item{"Toggle Maximize Pane", "Ctrl+Shift+F", Cmd_Toggle_Zoom_Panel{panel_id = target}},
		Palette_Item{"Close Active Tab", "Ctrl+W", Cmd_Close_Tab{panel_id = target, tab_idx = -1}},
		Palette_Item{"Reset Layout (4-Pane Default)", "", Cmd_Reset_Layout{}},
		Palette_Item{"Frame Selection", "Shift+F", Cmd_Frame_Selection{}},
		Palette_Item{"Reset 3D Camera", "", Cmd_Reset_Camera{}},
		Palette_Item{"Increase UI Font Size", "Ctrl+=", Cmd_Set_Font_Size{delta_px = 1.0}},
		Palette_Item{"Decrease UI Font Size", "Ctrl+-", Cmd_Set_Font_Size{delta_px = -1.0}},
	)
	return items[:]
}

fuzzy_match_ci :: proc(haystack, needle: string) -> bool {
	if len(needle) == 0 { return true }
	lh := strings.to_lower(haystack, context.temp_allocator)
	ln := strings.to_lower(needle, context.temp_allocator)
	return strings.contains(lh, ln)
}

parse_length_mm :: proc(s: string) -> (mm: f64, ok: bool) {
	t := strings.trim_space(s)
	if len(t) == 0 { return 0, false }
	mult := f64(1.0)
	if strings.has_suffix(t, "\"") {
		mult = 25.4
		t = strings.trim_space(t[:len(t) - 1])
	} else {
		low := strings.to_lower(t, context.temp_allocator)
		if strings.has_suffix(low, "in") {
			mult = 25.4
			t = strings.trim_space(t[:len(t) - 2])
		} else if strings.has_suffix(low, "mm") {
			t = strings.trim_space(t[:len(t) - 2])
		}
	}
	v, ok_v := strconv.parse_f64(t)
	if !ok_v { return 0, false }
	return v * mult, true
}

// --- Keyboard Router & Unified Vector Transform (Move + Alt Rotate + Ctrl+D / L Ephemeral Cancel) ---

app_vector_rect_or_default :: proc(app: ^App_State) -> Rect {
	return app.ui.has_vector_rect ? app.ui.vector_rect : Rect{0, 0, 1000, 600}
}

app_vector_pane_active :: proc(app: ^App_State, mouse_pos: Vec2) -> bool {
	if app.ui.has_vector_rect && rect_contains(app.ui.vector_rect, mouse_pos) { return true }
	if panel_is_leaf(&app.panels, app.panels.focused) {
		fn := &app.panels.nodes[app.panels.focused]
		if fn.tab_count > 0 && fn.tabs[fn.selected_tab].kind == .Vector_Space { return true }
	}
	return false
}

app_begin_vector_transform :: proc(app: ^App_State, mouse_pos: Vec2, ephemeral: bool = false, mode: Vec_Transform_Mode = .Move) {
	count := app_compute_transform_participants(&app.vector_space)
	if count == 0 || (mode == .Spacing && count < 2) {
		return
	}
	vr := app_vector_rect_or_default(app)
	cur_mm := vector_screen_to_mm(&app.vector_space, vr, mouse_pos)
	pivot := Vec2_f64{}
	if mode == .Rotate || mode == .Spacing {
		ok: bool
		pivot, ok = vector_space_selected_midpoint_mm(&app.vector_space)
		if !ok { return }
	}
	for &it in app.vector_space.items {
		if it.in_transform {
			it.tx_origin_mm = it.pos_mm
			it.tx_origin_deg = it.rot_deg
			it.sub_origin_mm = it.pos_mm
			it.sub_origin_deg = it.rot_deg
		}
	}
	app.vec_transform_active = true
	app.vec_transform_mode = mode
	app.vec_transform_rotating = (mode == .Rotate)
	app.vec_transform_standalone_rot = (mode == .Rotate)
	app.vec_axis_lock = .None
	app.vec_transform_ephemeral = ephemeral
	app.vec_transform_start_mm = cur_mm
	app.vec_rot_accum_rad = 0
	app.vec_rot_snapped_deg = 0
	app.vec_rot_angle_init = false
	app.vec_rot_align = Vec_Rot_Align_State{}
	app.vec_spacing_scale = 1.0
	app.vec_spacing_start_dist = 0
	if mode == .Rotate {
		app.vec_rot_pivot_mm = pivot
		d := cur_mm - pivot
		if math.hypot(d.x, d.y) > 1e-3 {
			app.vec_rot_prev_angle = math.atan2(d.y, d.x)
			app.vec_rot_angle_init = true
		}
	} else if mode == .Spacing {
		app.vec_rot_pivot_mm = pivot
		d := cur_mm - pivot
		app.vec_spacing_start_dist = math.hypot(d.x, d.y)
	}
}

app_set_vector_rotation :: proc(app: ^App_State, want_rotating: bool, mouse_pos: Vec2) {
	if !app.vec_transform_active || app.vec_transform_rotating == want_rotating { return }
	if !want_rotating && app.vec_rot_align.active {
		app_end_rot_edge_align(app)
	}
	for &it in app.vector_space.items {
		if it.in_transform {
			it.sub_origin_mm = it.pos_mm
			it.sub_origin_deg = it.rot_deg
		}
	}
	vr := app_vector_rect_or_default(app)
	cur_mm := vector_screen_to_mm(&app.vector_space, vr, mouse_pos)
	app.vec_axis_lock = .None

	if want_rotating {
		pivot, ok := vector_space_selected_midpoint_mm(&app.vector_space)
		if !ok { return }
		app.vec_transform_mode = .Rotate
		app.vec_transform_rotating = true
		app.vec_rot_pivot_mm = pivot
		d := cur_mm - pivot
		if math.hypot(d.x, d.y) > 1e-3 {
			app.vec_rot_prev_angle = math.atan2(d.y, d.x)
			app.vec_rot_angle_init = true
		} else {
			app.vec_rot_prev_angle = 0
			app.vec_rot_angle_init = false
		}
		app.vec_rot_accum_rad = 0
		app.vec_rot_snapped_deg = 0
	} else {
		app.vec_transform_mode = .Move
		app.vec_transform_rotating = false
		app.vec_transform_start_mm = cur_mm
	}
}

app_apply_vector_rotation_delta :: proc(app: ^App_State, applied_deg: f64) {
	app.vec_rot_snapped_deg = applied_deg
	for &it in app.vector_space.items {
		if !it.in_transform { continue }
		if pidx := flat_item_geometric_parent_idx(&app.vector_space, &it); pidx >= 0 {
			p_pos, p_rot := flat_item_world_pose(&app.vector_space, &app.vector_space.items[pidx])
			p_center := p_pos + flat_item_local_size_mm(&app.vector_space, &app.vector_space.items[pidx]) * 0.5
			base_wc := p_center + rotate_vec2_cw_deg(it.sub_origin_mm, p_rot)
			rot_wc := app.vec_rot_pivot_mm + rotate_vec2_cw_deg(base_wc - app.vec_rot_pivot_mm, applied_deg)
			it.pos_mm = rotate_vec2_cw_deg(rot_wc - p_center, -p_rot)
			it.rot_deg = normalize_deg_180(it.sub_origin_deg + applied_deg)
		} else {
			flat_apply_rotation_around_pivot(&app.vector_space, &it, it.sub_origin_mm, it.sub_origin_deg, app.vec_rot_pivot_mm, applied_deg)
		}
	}
	vector_space_recompute_ids(&app.vector_space)
}

app_begin_rot_edge_align :: proc(app: ^App_State) {
	if !app.vec_transform_active || app.vec_transform_mode != .Rotate { return }
	for &it in app.vector_space.items {
		if it.in_transform {
			it.sub_origin_mm = it.pos_mm
			it.sub_origin_deg = it.rot_deg
		}
	}
	app.vec_rot_accum_rad = 0
	app.vec_rot_angle_init = false
	app.vec_rot_snapped_deg = 0
	app.vec_rot_align = Vec_Rot_Align_State{active = true}
	app.vec_align.suppressed_until_up = true
}

app_update_rot_edge_align :: proc(app: ^App_State, mouse_pos: Vec2) {
	if !app.vec_transform_active || app.vec_transform_mode != .Rotate || !app.vec_rot_align.active { return }
	vr := app_vector_rect_or_default(app)
	cur_mm := vector_screen_to_mm(&app.vector_space, vr, mouse_pos)
	hit_tol_mm := f64(14.0 / max(app.vector_space.zoom, 0.01))

	pp := &app.vector_space.proj_pool
	best_dist := hit_tol_mm + 1.0
	best_p0, best_p1: Vec2_f64
	found := false

	for &it in app.vector_space.items {
		if !it.in_transform || it.kind != .Part { continue }
		slot := proj_pool_slot(pp, it.proj_id)
		if slot < 0 { continue }
		pb := pp.bboxes[slot]
		base_pos, base_rot := flat_item_world_pose(&app.vector_space, &it)
		ls := int(pp.loop_start[slot])
		lc := int(pp.loop_count[slot])
		for li in 0 ..< lc {
			lp := pp.loops[ls + li]
			ss := int(lp.seg_start)
			for si in 0 ..< int(lp.seg_count) {
				seg := pp.segs[ss + si]
				if Proj_Seg_Kind(seg.kind) != .Line { continue }
				p0 := flat_map_point_sheet_mm(base_pos, base_rot, pb, seg.p0)
				p1 := flat_map_point_sheet_mm(base_pos, base_rot, pb, seg.p1)
				if math.hypot(p1.x - p0.x, p1.y - p0.y) < 1e-3 { continue }
				d := point_to_segment_dist2d(cur_mm, p0, p1)
				if d <= hit_tol_mm && d < best_dist {
					best_dist = d
					best_p0 = p0
					best_p1 = p1
					found = true
				}
			}
		}
	}

	if found {
		dv := best_p1 - best_p0
		ang_deg := math.atan2(dv.y, dv.x) * (180.0 / math.PI)
		quad := int(math.round(ang_deg / 90.0))
		target_deg := f64(quad) * 90.0
		delta_deg := normalize_deg_180(target_deg - ang_deg)
		app.vec_rot_align.has_edge = true
		app.vec_rot_align.target_horiz = (quad % 2 == 0)
		app.vec_rot_align.delta_deg = delta_deg
		app.vec_rot_align.orig_p0_mm = best_p0
		app.vec_rot_align.orig_p1_mm = best_p1
		app.vec_rot_align.edge_p0_mm = app.vec_rot_pivot_mm + rotate_vec2_cw_deg(best_p0 - app.vec_rot_pivot_mm, delta_deg)
		app.vec_rot_align.edge_p1_mm = app.vec_rot_pivot_mm + rotate_vec2_cw_deg(best_p1 - app.vec_rot_pivot_mm, delta_deg)
	} else {
		app.vec_rot_align.has_edge = false
		app.vec_rot_align.delta_deg = 0
	}
}

app_end_rot_edge_align :: proc(app: ^App_State) {
	if !app.vec_rot_align.active { return }
	if app.vec_rot_align.has_edge {
		app_apply_vector_rotation_delta(app, app.vec_rot_align.delta_deg)
	}
	for &it in app.vector_space.items {
		if it.in_transform {
			it.sub_origin_mm = it.pos_mm
			it.sub_origin_deg = it.rot_deg
		}
	}
	app.vec_rot_accum_rad = 0
	app.vec_rot_angle_init = false
	app.vec_rot_snapped_deg = 0
	app.vec_rot_align = Vec_Rot_Align_State{}
}

app_update_vector_transform :: proc(app: ^App_State, mouse_pos: Vec2, shift_held: bool, freeze_rot_angle: bool) {
	if !app.vec_transform_active { return }
	vr := app_vector_rect_or_default(app)
	cur_mm := vector_screen_to_mm(&app.vector_space, vr, mouse_pos)

	switch app.vec_transform_mode {
	case .Rotate:
		d := cur_mm - app.vec_rot_pivot_mm
		if math.hypot(d.x, d.y) > 1e-3 {
			ang := math.atan2(d.y, d.x)
			if !app.vec_rot_angle_init || freeze_rot_angle {
				app.vec_rot_prev_angle = ang
				app.vec_rot_angle_init = true
			} else {
				step := ang - app.vec_rot_prev_angle
				if step > math.PI  { step -= 2.0 * math.PI }
				if step < -math.PI { step += 2.0 * math.PI }
				app.vec_rot_accum_rad += step
				app.vec_rot_prev_angle = ang
			}
		}
		raw_deg := app.vec_rot_accum_rad * (180.0 / math.PI)
		inc :: f64(15.0)
		applied_deg := shift_held ? raw_deg : (math.round(raw_deg / inc) * inc)
		app_apply_vector_rotation_delta(app, applied_deg)
		return
	case .Move:
		delta_mm := cur_mm - app.vec_transform_start_mm
		if app.vec_axis_lock == .X { delta_mm.y = 0 }
		if app.vec_axis_lock == .Y { delta_mm.x = 0 }
		for &it in app.vector_space.items {
			if !it.in_transform { continue }
			if pidx := flat_item_geometric_parent_idx(&app.vector_space, &it); pidx >= 0 {
				_, p_rot := flat_item_world_pose(&app.vector_space, &app.vector_space.items[pidx])
				it.pos_mm = it.sub_origin_mm + rotate_vec2_cw_deg(delta_mm, -p_rot)
			} else {
				it.pos_mm = it.sub_origin_mm + delta_mm
			}
		}
	case .Spacing:
		scale := f64(1.0)
		if app.vec_spacing_start_dist > 1.0 {
			cur_dist := math.hypot(cur_mm.x - app.vec_rot_pivot_mm.x, cur_mm.y - app.vec_rot_pivot_mm.y)
			scale = cur_dist / app.vec_spacing_start_dist
		} else {
			scale = max(0.0, 1.0 + (cur_mm.x - app.vec_transform_start_mm.x) / 100.0)
		}
		app.vec_spacing_scale = scale
		for &it in app.vector_space.items {
			if !it.in_transform { continue }
			if pidx := flat_item_geometric_parent_idx(&app.vector_space, &it); pidx >= 0 {
				p_pos, p_rot := flat_item_world_pose(&app.vector_space, &app.vector_space.items[pidx])
				p_center := p_pos + flat_item_local_size_mm(&app.vector_space, &app.vector_space.items[pidx]) * 0.5
				base_wc := p_center + rotate_vec2_cw_deg(it.sub_origin_mm, p_rot)
				offset := (base_wc - app.vec_rot_pivot_mm) * (scale - 1.0)
				if app.vec_axis_lock == .X { offset.y = 0 }
				if app.vec_axis_lock == .Y { offset.x = 0 }
				it.pos_mm = it.sub_origin_mm + rotate_vec2_cw_deg(offset, -p_rot)
			} else {
				base_wc := it.sub_origin_mm + flat_item_local_size_mm(&app.vector_space, &it) * 0.5
				offset := (base_wc - app.vec_rot_pivot_mm) * (scale - 1.0)
				if app.vec_axis_lock == .X { offset.y = 0 }
				if app.vec_axis_lock == .Y { offset.x = 0 }
				it.pos_mm = it.sub_origin_mm + offset
			}
		}
	}
	vector_space_recompute_ids(&app.vector_space)
}

app_confirm_vector_transform :: proc(app: ^App_State) {
	if !app.vec_transform_active { return }
	if app.vec_rot_align.active {
		app_end_rot_edge_align(app)
	}
	for &it in app.vector_space.items {
		it.in_transform = false
		it.ephemeral = false
		it.prev_selected = false
	}
	app.vec_transform_active = false
	app.vec_transform_rotating = false
	app.vec_transform_standalone_rot = false
	app.vec_transform_mode = .Move
	app.vec_axis_lock = .None
	app.vec_transform_ephemeral = false
	app.vec_rot_align = Vec_Rot_Align_State{}
	vector_space_recompute_ids(&app.vector_space)
	app_push_undo_snapshot(app)
	app_set_status(app, "Confirmed transform")
}

app_cancel_vector_transform :: proc(app: ^App_State) {
	if !app.vec_transform_active { return }
	if app.vec_transform_ephemeral {
		for i := len(app.vector_space.items) - 1; i >= 0; i -= 1 {
			if app.vector_space.items[i].ephemeral {
				flat_item_destroy(&app.vector_space.items[i], app.vector_space.allocator)
				ordered_remove(&app.vector_space.items, i)
			}
		}
		app.vector_space.selected_item = FLAT_ITEM_NONE
		for &it in app.vector_space.items {
			it.selected = it.prev_selected
			it.prev_selected = false
			it.in_transform = false
			it.ephemeral = false
			if it.selected {
				app.vector_space.selected_item = it.id
			}
		}
		app_set_status(app, "Cancelled")
	} else {
		for &it in app.vector_space.items {
			if it.in_transform {
				it.pos_mm = it.tx_origin_mm
				it.rot_deg = it.tx_origin_deg
				it.label_anchor = it.tx_origin_anchor
			}
			it.in_transform = false
		}
	}
	app.vec_transform_active = false
	app.vec_transform_rotating = false
	app.vec_transform_standalone_rot = false
	app.vec_transform_mode = .Move
	app.vec_axis_lock = .None
	app.vec_transform_ephemeral = false
	app.vec_rot_align = Vec_Rot_Align_State{}
	vector_space_recompute_ids(&app.vector_space)
}

ALIGN_DEADZONE_PX :: f32(12.0)

align_mode_label :: proc(m: Align_Mode) -> string {
	switch m {
	case .None:     return "None"
	case .Left:     return "Left"
	case .Right:    return "Right"
	case .Top:      return "Top"
	case .Bottom:   return "Bottom"
	case .Center_H: return "Center Horizontally"
	case .Center_V: return "Center Vertically"
	}
	return "None"
}

app_restore_vector_align_origins :: proc(app: ^App_State) {
	for &it in app.vector_space.items {
		it.pos_mm = it.tx_origin_mm
		it.rot_deg = it.tx_origin_deg
		it.label_anchor = it.tx_origin_anchor
	}
	vector_space_recompute_ids(&app.vector_space)
}

app_begin_vector_align :: proc(app: ^App_State, mouse_pos: Vec2, center_mode: bool) {
	_, ref_b, ok := vector_space_align_target_info(&app.vector_space)
	if !ok {
		app_set_status(app, "Align: select 2+ items or a Part/Label inside a parent/Sheet")
		return
	}
	for &it in app.vector_space.items {
		it.tx_origin_mm = it.pos_mm
		it.tx_origin_deg = it.rot_deg
		it.tx_origin_anchor = it.label_anchor
	}
	vr := app_vector_rect_or_default(app)
	app.vec_lmb_down = false
	app.design_lmb_down = false
	app.vec_align = Vec_Align_State{
		active       = true,
		center_mode  = center_mode,
		mode         = .None,
		start_px     = mouse_pos,
		start_mm     = vector_screen_to_mm(&app.vector_space, vr, mouse_pos),
		ref_bbox_mm  = ref_b,
		has_ref_bbox = true,
	}
}

app_update_vector_align :: proc(app: ^App_State, mouse_pos: Vec2, center_mode: bool) {
	if !app.vec_align.active { return }
	d_px := mouse_pos - app.vec_align.start_px
	new_mode := Align_Mode.None
	if math.hypot(f64(d_px.x), f64(d_px.y)) >= f64(ALIGN_DEADZONE_PX) {
		if math.abs(d_px.x) >= math.abs(d_px.y) {
			if center_mode {
				new_mode = .Center_V
			} else {
				new_mode = (d_px.x < 0) ? .Left : .Right
			}
		} else {
			if center_mode {
				new_mode = .Center_H
			} else {
				new_mode = (d_px.y < 0) ? .Top : .Bottom
			}
		}
	}
	if new_mode != app.vec_align.mode || center_mode != app.vec_align.center_mode {
		app_restore_vector_align_origins(app)
		app.vec_align.center_mode = center_mode
		app.vec_align.mode = new_mode
		if new_mode != .None {
			moved, ref_b, ok := vector_space_align_selected(&app.vector_space, new_mode)
			app.vec_align.moved_any = ok && moved > 0
			if ok {
				app.vec_align.ref_bbox_mm = ref_b
				app.vec_align.has_ref_bbox = true
			}
		} else {
			app.vec_align.moved_any = false
		}
	}
}

app_confirm_vector_align :: proc(app: ^App_State, suppress_until_up: bool) {
	if !app.vec_align.active { return }
	if app.vec_align.mode != .None && app.vec_align.moved_any {
		mode := app.vec_align.mode
		vector_space_recompute_ids(&app.vector_space)
		app_push_undo_snapshot(app)
		app_set_status(app, "Aligned %s", align_mode_label(mode))
	} else {
		app_restore_vector_align_origins(app)
	}
	app.vec_align = Vec_Align_State{suppressed_until_up = suppress_until_up}
}

app_cancel_vector_align :: proc(app: ^App_State, suppress_until_up: bool) {
	if !app.vec_align.active { return }
	app_restore_vector_align_origins(app)
	app.vec_align = Vec_Align_State{suppressed_until_up = suppress_until_up}
	app_set_status(app, "Align cancelled")
}

pattern_axis_extent_mm :: proc(bbox: BBox2_f64, unit_dir: Vec2_f64) -> f64 {
	w := max(f64(0.0), bbox.max.x - bbox.min.x)
	h := max(f64(0.0), bbox.max.y - bbox.min.y)
	return w * math.abs(unit_dir.x) + h * math.abs(unit_dir.y)
}

pattern_max_count_for_axis :: proc(app: ^App_State, other_count: int) -> int {
	oc := max(other_count, 1)
	max_c := min(PATTERN_MAX_AXIS_COUNT, PATTERN_MAX_TOTAL_CELLS / oc)
	include, any_sel := vector_space_collect_include_mask(&app.vector_space, context.temp_allocator)
	if !any_sel { return 1 }

	sheet_cnt := 0
	for it, i in app.vector_space.items {
		if include[i] && it.kind == .Sheet { sheet_cnt += 1 }
	}
	if sheet_cnt > 0 {
		used_cnt := 0
		for it in app.vector_space.items {
			if it.kind == .Sheet && int(it.sheet_rank) < MAX_SHEET_COUNT { used_cnt += 1 }
		}
		free_cnt := max(0, MAX_SHEET_COUNT - used_cnt)
		max_cells := 1 + free_cnt / sheet_cnt
		max_c = min(max_c, max_cells / oc)
	}
	return max(1, max_c)
}

app_pattern_recalc_axis_step :: proc(app: ^App_State, axis: u8) {
	p := &app.vec_pattern
	if axis == 0 {
		ext := pattern_axis_extent_mm(p.base_bbox_mm, p.dir_1)
		if p.has_typed_1 {
			step_mag := p.distribute_mode \
				? (p.typed_val_1_mm / f64(max(p.count_1 - 1, 1))) \
				: (ext + p.typed_val_1_mm)
			p.step_1_mm = p.dir_1 * step_mag
			p.gap_1_mm = step_mag - ext
		} else {
			p.gap_1_mm = math.hypot(p.step_1_mm.x, p.step_1_mm.y) - ext
		}
	} else {
		ext := pattern_axis_extent_mm(p.base_bbox_mm, p.dir_2)
		if p.has_typed_2 {
			step_mag := p.distribute_mode \
				? (p.typed_val_2_mm / f64(max(p.count_2 - 1, 1))) \
				: (ext + p.typed_val_2_mm)
			p.step_2_mm = p.dir_2 * step_mag
			p.gap_2_mm = step_mag - ext
		} else {
			p.gap_2_mm = math.hypot(p.step_2_mm.x, p.step_2_mm.y) - ext
		}
	}
}

app_begin_vector_pattern :: proc(app: ^App_State, mouse_pos: Vec2) {
	include, any_sel := vector_space_collect_include_mask(&app.vector_space, context.temp_allocator)
	if !any_sel {
		app_set_status(app, "Pattern: select item(s) in Vector Space first")
		return
	}
	if pattern_max_count_for_axis(app, 1) < 2 {
		app_set_status(app, "Pattern failed: sheet limit reached")
		return
	}
	base_bbox: BBox2_f64
	init := false
	for &it, i in app.vector_space.items {
		if !include[i] { continue }
		if fb, has := flat_item_world_bbox_mm(&app.vector_space, &it); has {
			bbox2_expand_point(&base_bbox, fb.min, &init)
			bbox2_expand_point(&base_bbox, fb.max, &init)
		}
	}
	if !init { return }

	vr := app_vector_rect_or_default(app)
	start_mm := vector_screen_to_mm(&app.vector_space, vr, mouse_pos)
	ext1 := pattern_axis_extent_mm(base_bbox, {1, 0})
	ext2 := pattern_axis_extent_mm(base_bbox, {0, 1})
	app.vec_lmb_down = false
	app.design_lmb_down = false
	app.vec_pattern = Vec_Pattern_State{
		active         = true,
		rectangular    = false,
		active_axis    = 0,
		axis_start_mm  = start_mm,
		base_bbox_mm   = base_bbox,
		base_center_mm = (base_bbox.min + base_bbox.max) * 0.5,
		count_1        = 2,
		dir_1          = {1, 0},
		gap_1_mm       = 5.0,
		step_1_mm      = {ext1 + 5.0, 0},
		count_2        = 1,
		dir_2          = {0, 1},
		gap_2_mm       = 5.0,
		step_2_mm      = {0, ext2 + 5.0},
	}
}

app_update_vector_pattern :: proc(app: ^App_State, mouse_pos: Vec2, alt_held: bool) {
	if !app.vec_pattern.active { return }
	p := &app.vec_pattern
	vr := app_vector_rect_or_default(app)
	cur_mm := vector_screen_to_mm(&app.vector_space, vr, mouse_pos)
	raw := cur_mm - p.axis_start_mm
	zoom := max(f64(app.vector_space.zoom), 0.01)
	dist_px := math.hypot(raw.x, raw.y) * zoom

	if p.active_axis == 0 {
		dir := p.dir_1
		step_mag := math.hypot(p.step_1_mm.x, p.step_1_mm.y)
		if dist_px >= 6.0 {
			if alt_held {
				ang := math.atan2(raw.y, raw.x)
				step_rad := 15.0 * (math.PI / 180.0)
				snapped := math.round(ang / step_rad) * step_rad
				dir = {math.cos(snapped), math.sin(snapped)}
				p.dir_1_locked = true
			} else if !p.dir_1_locked {
				if math.abs(raw.x) >= math.abs(raw.y) {
					dir = {(raw.x >= 0) ? 1.0 : -1.0, 0.0}
				} else {
					dir = {0.0, (raw.y >= 0) ? 1.0 : -1.0}
				}
			}
			ext := pattern_axis_extent_mm(p.base_bbox_mm, dir)
			if !p.has_typed_1 {
				mag_mm := max(0.0, raw.x * dir.x + raw.y * dir.y)
				if p.distribute_mode {
					step_mag = mag_mm / f64(max(p.count_1 - 1, 1))
				} else {
					step_mag = mag_mm
					if math.abs(step_mag - ext) * zoom <= 6.0 {
						step_mag = ext
					}
				}
			}
		}
		p.dir_1 = dir
		if p.has_typed_1 {
			app_pattern_recalc_axis_step(app, 0)
		} else {
			ext := pattern_axis_extent_mm(p.base_bbox_mm, p.dir_1)
			p.step_1_mm = p.dir_1 * step_mag
			p.gap_1_mm = step_mag - ext
		}
		if !p.dir_2_locked {
			perp := Vec2_f64{-p.dir_1.y, p.dir_1.x}
			if p.dir_2.x * perp.x + p.dir_2.y * perp.y < 0 {
				perp = -perp
			}
			p.dir_2 = perp
			if p.rectangular {
				sm2 := math.hypot(p.step_2_mm.x, p.step_2_mm.y)
				p.step_2_mm = p.dir_2 * sm2
				p.gap_2_mm = sm2 - pattern_axis_extent_mm(p.base_bbox_mm, p.dir_2)
			}
		}
	} else {
		dir := p.dir_2
		step_mag := math.hypot(p.step_2_mm.x, p.step_2_mm.y)
		if alt_held && dist_px >= 6.0 {
			ang := math.atan2(raw.y, raw.x)
			step_rad := 15.0 * (math.PI / 180.0)
			snapped := math.round(ang / step_rad) * step_rad
			dir = {math.cos(snapped), math.sin(snapped)}
			p.dir_2_locked = true
			ext := pattern_axis_extent_mm(p.base_bbox_mm, dir)
			if !p.has_typed_2 {
				mag_mm := max(0.0, raw.x * dir.x + raw.y * dir.y)
				if p.distribute_mode {
					step_mag = mag_mm / f64(max(p.count_2 - 1, 1))
				} else {
					step_mag = mag_mm
					if math.abs(step_mag - ext) * zoom <= 6.0 {
						step_mag = ext
					}
				}
			}
		} else if p.dir_2_locked {
			if dist_px >= 6.0 && !p.has_typed_2 {
				ext := pattern_axis_extent_mm(p.base_bbox_mm, dir)
				mag_mm := max(0.0, raw.x * dir.x + raw.y * dir.y)
				if p.distribute_mode {
					step_mag = mag_mm / f64(max(p.count_2 - 1, 1))
				} else {
					step_mag = mag_mm
					if math.abs(step_mag - ext) * zoom <= 6.0 {
						step_mag = ext
					}
				}
			}
		} else {
			perp := Vec2_f64{-p.dir_1.y, p.dir_1.x}
			proj := raw.x * perp.x + raw.y * perp.y
			if math.abs(proj) * zoom >= 6.0 {
				dir = (proj >= 0) ? perp : -perp
				ext := pattern_axis_extent_mm(p.base_bbox_mm, dir)
				if !p.has_typed_2 {
					mag_mm := math.abs(proj)
					if p.distribute_mode {
						step_mag = mag_mm / f64(max(p.count_2 - 1, 1))
					} else {
						step_mag = mag_mm
						if math.abs(step_mag - ext) * zoom <= 6.0 {
							step_mag = ext
						}
					}
				}
			}
		}
		p.dir_2 = dir
		if p.has_typed_2 {
			app_pattern_recalc_axis_step(app, 1)
		} else {
			ext := pattern_axis_extent_mm(p.base_bbox_mm, p.dir_2)
			p.step_2_mm = p.dir_2 * step_mag
			p.gap_2_mm = step_mag - ext
		}
	}
}

app_pattern_enter_or_toggle_rect :: proc(app: ^App_State, mouse_pos: Vec2) {
	if !app.vec_pattern.active { return }
	p := &app.vec_pattern
	vr := app_vector_rect_or_default(app)
	if !p.rectangular {
		if pattern_max_count_for_axis(app, p.count_1) < 2 {
			app_set_status(app, "Rectangular pattern unavailable (count/sheet limit)")
			return
		}
		p.rectangular = true
		p.active_axis = 1
		p.count_2 = 2
		p.dir_2 = Vec2_f64{-p.dir_1.y, p.dir_1.x}
		p.dir_2_locked = false
		ext2 := pattern_axis_extent_mm(p.base_bbox_mm, p.dir_2)
		p.gap_2_mm = 5.0
		p.step_2_mm = p.dir_2 * (ext2 + 5.0)
		p.has_typed_2 = false
		p.typed_val_2_mm = 0
	} else {
		p.active_axis = (p.active_axis == 0) ? 1 : 0
	}
	p.axis_start_mm = vector_screen_to_mm(&app.vector_space, vr, mouse_pos)
	p.num_len = 0
	p.num_is_count = false
}

app_pattern_adjust_count :: proc(app: ^App_State, delta: int) {
	if !app.vec_pattern.active || delta == 0 { return }
	p := &app.vec_pattern
	if p.active_axis == 0 {
		mx := pattern_max_count_for_axis(app, max(p.count_2, 1))
		p.count_1 = clamp(p.count_1 + delta, 2, max(mx, 2))
		app_pattern_recalc_axis_step(app, 0)
	} else {
		mx := pattern_max_count_for_axis(app, max(p.count_1, 1))
		p.count_2 = clamp(p.count_2 + delta, 1, max(mx, 1))
		if p.count_2 == 1 {
			p.rectangular = false
			p.active_axis = 0
			p.has_typed_2 = false
		} else {
			app_pattern_recalc_axis_step(app, 1)
		}
	}
}

app_pattern_toggle_distribute :: proc(app: ^App_State) {
	if !app.vec_pattern.active { return }
	p := &app.vec_pattern
	was_dist := p.distribute_mode
	p.distribute_mode = !was_dist
	if p.has_typed_1 {
		ext1 := pattern_axis_extent_mm(p.base_bbox_mm, p.dir_1)
		if p.distribute_mode {
			p.typed_val_1_mm = (ext1 + p.typed_val_1_mm) * f64(max(p.count_1 - 1, 1))
		} else {
			p.typed_val_1_mm = (p.typed_val_1_mm / f64(max(p.count_1 - 1, 1))) - ext1
		}
		app_pattern_recalc_axis_step(app, 0)
	}
	if p.has_typed_2 {
		ext2 := pattern_axis_extent_mm(p.base_bbox_mm, p.dir_2)
		if p.distribute_mode {
			p.typed_val_2_mm = (ext2 + p.typed_val_2_mm) * f64(max(p.count_2 - 1, 1))
		} else {
			p.typed_val_2_mm = (p.typed_val_2_mm / f64(max(p.count_2 - 1, 1))) - ext2
		}
		app_pattern_recalc_axis_step(app, 1)
	}
}

app_pattern_apply_typed_buffer :: proc(app: ^App_State) {
	if !app.vec_pattern.active { return }
	p := &app.vec_pattern
	if p.num_len == 0 {
		if p.active_axis == 0 {
			p.has_typed_1 = false
		} else {
			p.has_typed_2 = false
		}
		return
	}
	txt := string(p.num_buf[:p.num_len])
	if p.num_is_count {
		if n, ok := strconv.parse_int(strings.trim_space(txt)); ok && n >= 1 {
			if p.active_axis == 0 {
				mx := pattern_max_count_for_axis(app, max(p.count_2, 1))
				p.count_1 = clamp(n, 2, max(mx, 2))
				app_pattern_recalc_axis_step(app, 0)
			} else {
				mx := pattern_max_count_for_axis(app, max(p.count_1, 1))
				p.count_2 = clamp(n, 1, max(mx, 1))
				if p.count_2 == 1 {
					p.rectangular = false
					p.active_axis = 0
				} else {
					app_pattern_recalc_axis_step(app, 1)
				}
			}
		}
		return
	}
	if mm, ok := parse_length_mm(txt); ok {
		if p.active_axis == 0 {
			p.has_typed_1 = true
			p.typed_val_1_mm = mm
			app_pattern_recalc_axis_step(app, 0)
		} else {
			p.has_typed_2 = true
			p.typed_val_2_mm = mm
			app_pattern_recalc_axis_step(app, 1)
		}
	}
}

app_confirm_vector_pattern :: proc(app: ^App_State) {
	if !app.vec_pattern.active { return }
	c1 := app.vec_pattern.count_1
	s1 := app.vec_pattern.step_1_mm
	c2 := app.vec_pattern.rectangular ? app.vec_pattern.count_2 : 1
	s2 := app.vec_pattern.rectangular ? app.vec_pattern.step_2_mm : Vec2_f64{0, 0}
	app.vec_pattern = Vec_Pattern_State{}
	_ = app_execute_command(app, Cmd_Pattern_Selected_Flats{
		count_1   = c1,
		step_1_mm = s1,
		count_2   = c2,
		step_2_mm = s2,
	})
}

app_cancel_vector_pattern :: proc(app: ^App_State) {
	if !app.vec_pattern.active { return }
	app.vec_pattern = Vec_Pattern_State{}
	app_set_status(app, "Pattern cancelled")
}

app_inspector_begin_edit :: proc(app: ^App_State, field: Inspector_Field, item_id: u32, initial: string) {
	app.inspector_edit.field = field
	app.inspector_edit.item_id = item_id
	ui_text_input_set(&app.inspector_edit.input, initial)
	app.inspector_edit.input.mark = 0
	app.inspector_edit.input.cursor = app.inspector_edit.input.len
}

app_inspector_commit_edit :: proc(app: ^App_State) {
	ed := &app.inspector_edit
	if ed.field == .None { return }
	defer { ed.field = .None }

	idx := vector_space_find_by_id(&app.vector_space, ed.item_id)
	if idx < 0 { return }
	it := &app.vector_space.items[idx]
	txt := ui_text_input_str(&ed.input)

	switch ed.field {
	case .None:
	case .Pos_X:
		if v, ok := parse_length_mm(txt); ok {
			_ = app_execute_command(app, Cmd_Set_Flat_Transform{item_id = it.id, pos_mm = {v, it.pos_mm.y}, rot_deg = it.rot_deg})
		}
	case .Pos_Y:
		if v, ok := parse_length_mm(txt); ok {
			_ = app_execute_command(app, Cmd_Set_Flat_Transform{item_id = it.id, pos_mm = {it.pos_mm.x, v}, rot_deg = it.rot_deg})
		}
	case .Rot_Deg:
		if v, ok := strconv.parse_f64(strings.trim_space(txt)); ok {
			_ = app_execute_command(app, Cmd_Set_Flat_Transform{item_id = it.id, pos_mm = it.pos_mm, rot_deg = v})
		}
	case .Sheet_W:
		if v, ok := parse_length_mm(txt); ok {
			_ = app_execute_command(app, Cmd_Resize_Sheet{item_id = it.id, size_mm = {v, it.size_mm.y}})
		}
	case .Sheet_H:
		if v, ok := parse_length_mm(txt); ok {
			_ = app_execute_command(app, Cmd_Resize_Sheet{item_id = it.id, size_mm = {it.size_mm.x, v}})
		}
	case .Sheet_ID:
		if r, ok := sheet_str_to_rank(txt); ok {
			_ = app_execute_command(app, Cmd_Set_Sheet_Rank{item_id = it.id, rank = r})
		}
	case .Label_Height:
		if v, ok := parse_length_mm(txt); ok {
			_ = app_execute_command(app, Cmd_Set_Label_Height{item_id = it.id, text_height_mm = v})
		}
	case .Label_Parent:
		t := strings.trim_space(txt)
		if t == "-" || t == "none" || t == "NONE" {
			_ = app_execute_command(app, Cmd_Set_Flat_Parent{item_id = it.id, parent_id = FLAT_ITEM_NONE})
		} else if pid_num, ok_n := strconv.parse_int(t); ok_n && pid_num >= 0 {
			_ = app_execute_command(app, Cmd_Set_Flat_Parent{item_id = it.id, parent_id = u32(pid_num)})
		} else {
			for &cand in app.vector_space.items {
				if cand.id != it.id && cand.kind != .Label && flat_item_computed_id(&cand) == t {
					_ = app_execute_command(app, Cmd_Set_Flat_Parent{item_id = it.id, parent_id = cand.id})
					break
				}
			}
		}
	}
}

app_process_keyboard :: proc(app: ^App_State, input: UI_Input) {
	focused_node: ^Panel_Node = panel_is_leaf(&app.panels, app.panels.focused) ? &app.panels.nodes[app.panels.focused] : nil

	for ki in 0 ..< input.key_count {
		ev := input.keys[ki]

		// 1. Unified Palette captures input when open (reuses shared UI_Text_Input schema)
		if app.palette.kind != .None {
			if ev.vk == VK_ESCAPE {
				app_push_command(app, Cmd_Open_Palette{kind = .None})
			} else if ev.vk == VK_UP {
				app.palette.sel_idx = max(0, app.palette.sel_idx - 1)
			} else if ev.vk == VK_DOWN {
				app.palette.sel_idx += 1
			} else if ev.vk == VK_RETURN {
				items := app_build_palette_items(app)
				q := ui_text_input_str(&app.palette.input)
				matched_idx := 0
				for item in items {
					if fuzzy_match_ci(item.title, q) {
						if matched_idx == app.palette.sel_idx {
							if ev.ctrl {
								if open_cmd, is_open := item.cmd.(Cmd_Open_View); is_open {
									app_push_command(app, Cmd_Begin_KB_Insert{
										view_kind    = open_cmd.view_kind,
										target_panel = open_cmd.panel_id,
									})
									break
								}
							}
							app_push_command(app, item.cmd)
							app_push_command(app, Cmd_Open_Palette{kind = .None})
							break
						}
						matched_idx += 1
					}
				}
			} else {
				_, changed := ui_text_input_handle_key(&app.palette.input, ev)
				if changed {
					app.palette.sel_idx = 0
				}
			}
			continue
		}

		// 1b. Non-lay-flattable confirmation prompt captures Enter / Esc when active
		if app.flat_prompt.active {
			if ev.vk == VK_RETURN && app.flat_prompt.valid_count > 0 {
				app_push_command(app, Cmd_Send_Flat{skip_non_flat = true})
			} else if ev.vk == VK_ESCAPE || ev.vk == VK_SPACE {
				app_push_command(app, Cmd_Dismiss_Flat_Prompt{})
			}
			continue
		}

		// 1c. Keyboard-based pane insertion mode (triggered via Ctrl+Enter in palette: hjkl or arrow keys)
		if app.kb_insert.active {
			if ev.vk != 0 {
				target := app.kb_insert.target_panel
				vk := app.kb_insert.view_kind
				switch ev.vk {
				case 'H', VK_LEFT:
					app_push_command(app, Cmd_Split_Panel{panel_id = target, dir = .Left, view_kind = vk})
					app.kb_insert.active = false
				case 'J', VK_DOWN:
					app_push_command(app, Cmd_Split_Panel{panel_id = target, dir = .Down, view_kind = vk})
					app.kb_insert.active = false
				case 'K', VK_UP:
					app_push_command(app, Cmd_Split_Panel{panel_id = target, dir = .Up, view_kind = vk})
					app.kb_insert.active = false
				case 'L', VK_RIGHT:
					app_push_command(app, Cmd_Split_Panel{panel_id = target, dir = .Right, view_kind = vk})
					app.kb_insert.active = false
				case VK_RETURN:
					app_push_command(app, Cmd_Open_View{panel_id = target, view_kind = vk})
					app.kb_insert.active = false
				case VK_ESCAPE, VK_SPACE:
					app.kb_insert.active = false
					app_set_status(app, "Cancelled pane insert")
				}
			}
			continue
		}

		// 2. Per-pane Ctrl+F search captures text input + Up/Down arrow navigation (reuses shared UI_Text_Input schema)
		if focused_node != nil && focused_node.search_open {
			vk := (focused_node.tab_count > 0) ? focused_node.tabs[focused_node.selected_tab].kind : View_Kind.Design_Space
			if ev.ctrl && ev.vk == 'F' {
				if ev.shift {
					app_push_command(app, Cmd_Toggle_Zoom_Panel{panel_id = app.panels.focused})
				} else {
					app_push_command(app, Cmd_Toggle_Pane_Search{panel_id = app.panels.focused})
				}
				continue
			}
			if ev.vk == VK_ESCAPE {
				app_push_command(app, Cmd_Toggle_Pane_Search{panel_id = app.panels.focused})
				continue
			}
			if ev.vk == VK_UP || ev.vk == VK_DOWN {
				q := ui_text_input_str(&focused_node.search_input)
				mcnt := app_pane_search_match_count(app, vk, q)
				if mcnt > 0 {
					delta := (ev.vk == VK_DOWN) ? 1 : -1
					focused_node.search_sel_idx = (focused_node.search_sel_idx + delta + mcnt) % mcnt
					app_pane_search_activate(app, vk, q, focused_node.search_sel_idx, false)
				}
				continue
			}
			if ev.vk == VK_RETURN {
				q := ui_text_input_str(&focused_node.search_input)
				mcnt := app_pane_search_match_count(app, vk, q)
				if mcnt > 0 {
					idx := clamp(focused_node.search_sel_idx, 0, mcnt - 1)
					app_pane_search_activate(app, vk, q, idx, true, ev.ctrl)
				}
				continue
			}
			if consumed, changed := ui_text_input_handle_key(&focused_node.search_input, ev); consumed {
				if changed {
					focused_node.search_sel_idx = 0
				}
				continue
			}
			// Never let non-Ctrl/non-Alt keys leak from an input textbox into global hotkeys
			if !ev.ctrl && !ev.alt {
				continue
			}
		}

		// 2a. Inspector inline edit field captures keys when active
		if app.inspector_edit.field != .None {
			if ev.vk == VK_ESCAPE {
				app.inspector_edit.field = .None
				continue
			}
			if ev.vk == VK_RETURN {
				app_inspector_commit_edit(app)
				continue
			}
			if consumed, _ := ui_text_input_handle_key(&app.inspector_edit.input, ev); consumed {
				continue
			}
			if !ev.ctrl && !ev.alt {
				continue
			}
		}

		// 2a1. Pattern Mode ('T') direct numeric / count rune typing (before vk == 0 skip)
		if app.vec_pattern.active && ev.char_rune != 0 && !ev.ctrl && !ev.alt {
			r := ev.char_rune
			p := &app.vec_pattern
			if r == 'x' || r == 'X' || r == '*' {
				p.num_is_count = true
				p.num_len = 0
				continue
			}
			is_num_ch := (r >= '0' && r <= '9') || r == '.' || r == '-' || r == '"' || r == 'i' || r == 'n' || r == 'm'
			if is_num_ch {
				if p.num_len < len(p.num_buf) {
					p.num_buf[p.num_len] = u8(r)
					p.num_len += 1
					app_pattern_apply_typed_buffer(app)
				}
				continue
			}
		}

		if ev.vk == 0 { continue }

		// 2a2. Visual mode chord ('v' -> 'e'/'a'/'f'/'d')
		if app.visual_mode {
			if ev.vk == 0x10 || ev.vk == 0x11 || ev.vk == 0x12 { continue } // ignore standalone Shift/Ctrl/Alt
			app.visual_mode = false
			switch ev.vk {
			case 'E':
				app_push_command(app, Cmd_Isolate_Selection{})
			case 'A':
				app_push_command(app, Cmd_Show_All{})
			case 'F':
				app_push_command(app, Cmd_Isolate_Unlaid{})
			case 'D':
				app_push_command(app, Cmd_Isolate_Laid{})
			case VK_ESCAPE, VK_SPACE:
				app_set_status(app, "Visual mode cancelled")
			}
			continue
		}

		// 2b. Blender-style Vector Transform Mode keys (G=Move + Hold R=Rotate, R=Rotate, S=Spacing, X/Y=Axis Lock, Enter=Confirm, Esc/Space=Cancel)
		if app.vec_transform_active {
			switch ev.vk {
			case VK_RETURN:
				app_confirm_vector_transform(app)
			case VK_ESCAPE, VK_SPACE:
				app_cancel_vector_transform(app)
			case 'X':
				if !ev.ctrl && !ev.alt && app.vec_transform_mode != .Rotate {
					app.vec_axis_lock = (app.vec_axis_lock == .X) ? .None : .X
				}
			case 'Y':
				if !ev.ctrl && !ev.alt && app.vec_transform_mode != .Rotate {
					app.vec_axis_lock = (app.vec_axis_lock == .Y) ? .None : .Y
				}
			}
			continue
		}

		// 2c. Hold-'A' Align Mode keys (Enter = Confirm, Esc/Space = Cancel; swallow repeat keys)
		if app.vec_align.active {
			switch ev.vk {
			case VK_RETURN:
				app_confirm_vector_align(app, true)
			case VK_ESCAPE, VK_SPACE:
				app_cancel_vector_align(app, true)
			}
			continue
		}

		// 2d. 'T' Pattern Mode keys (T/Tab = 1D<->2D / toggle axis, D = Step/Distribute, Up/Down/+ = count, Enter = Confirm, Esc/Space = Cancel)
		if app.vec_pattern.active {
			switch ev.vk {
			case VK_RETURN:
				app_confirm_vector_pattern(app)
			case VK_ESCAPE, VK_SPACE:
				app_cancel_vector_pattern(app)
			case VK_TAB:
				if ev.shift && app.vec_pattern.rectangular {
					app.vec_pattern.rectangular = false
					app.vec_pattern.active_axis = 0
					app.vec_pattern.count_2 = 1
					app.vec_pattern.has_typed_2 = false
					app.vec_pattern.num_len = 0
					app.vec_pattern.num_is_count = false
				} else {
					app_pattern_enter_or_toggle_rect(app, input.mouse_pos)
				}
			case 'T':
				if !ev.ctrl && !ev.alt {
					app_pattern_enter_or_toggle_rect(app, input.mouse_pos)
				}
			case 'D':
				if !ev.ctrl && !ev.alt {
					app_pattern_toggle_distribute(app)
				}
			case VK_UP, VK_OEM_PLUS:
				app_pattern_adjust_count(app, 1)
			case VK_DOWN:
				app_pattern_adjust_count(app, -1)
			case VK_BACK:
				p := &app.vec_pattern
				if p.num_len > 0 {
					p.num_len -= 1
					app_pattern_apply_typed_buffer(app)
				} else if p.num_is_count {
					p.num_is_count = false
				}
			}
			continue
		}

		// 3. Global & Pane Shortcuts (Space = Command Palette, F = Send Flat, Esc = Deselect)
		if ev.ctrl && ev.alt {
			switch ev.vk {
			case VK_LEFT:  app_push_command(app, Cmd_Focus_Panel_Dir{dir = .Left})
			case VK_RIGHT: app_push_command(app, Cmd_Focus_Panel_Dir{dir = .Right})
			case VK_UP:    app_push_command(app, Cmd_Focus_Panel_Dir{dir = .Up})
			case VK_DOWN:  app_push_command(app, Cmd_Focus_Panel_Dir{dir = .Down})
			}
			continue
		}

		if ev.ctrl {
			switch ev.vk {
			case 'Z':
				if ev.shift {
					app_push_command(app, Cmd_Redo{})
				} else {
					app_push_command(app, Cmd_Undo{})
				}
			case 'Y':
				app_push_command(app, Cmd_Redo{})
			case 'S':
				app_push_command(app, Cmd_Save_Project{force_dialog = ev.shift})
			case 'O':
				app_push_command(app, Cmd_Load_Project{})
			case 'T':
				app_push_command(app, Cmd_Open_Palette{kind = .Add_Tab, target_panel = app.panels.focused})
			case 'F':
				if ev.shift {
					app_push_command(app, Cmd_Toggle_Zoom_Panel{panel_id = app.panels.focused})
				} else {
					app_push_command(app, Cmd_Toggle_Pane_Search{panel_id = app.panels.focused})
				}
			case VK_OEM_COMMA:
				app_push_command(app, Cmd_Focus_Panel_Cycle{delta = ev.shift ? -1 : 1})
			case VK_TAB:
				if focused_node != nil && focused_node.tab_count > 1 {
					nxt := (focused_node.selected_tab + (ev.shift ? -1 : 1) + focused_node.tab_count) % focused_node.tab_count
					app_push_command(app, Cmd_Select_Tab{panel_id = app.panels.focused, tab_idx = nxt})
				}
			case 'W':
				app_push_command(app, Cmd_Close_Tab{panel_id = app.panels.focused, tab_idx = -1})
			case VK_OEM_PLUS:
				app_push_command(app, Cmd_Set_Font_Size{delta_px = 1.0})
			case VK_OEM_MINUS:
				app_push_command(app, Cmd_Set_Font_Size{delta_px = -1.0})
			}
			continue
		}

		switch ev.vk {
		case 'D':
			if ev.shift && !ev.alt {
				if (app_vector_pane_active(app, input.mouse_pos) || vector_space_selected_count(&app.vector_space) > 0) &&
					vector_space_selected_count(&app.vector_space) > 0 {
					if app_execute_command(app, Cmd_Duplicate_Selected_Flats{ephemeral = true}) {
						app_begin_vector_transform(app, input.mouse_pos, true)
					}
				}
			}
		case 'S':
			if app_vector_pane_active(app, input.mouse_pos) && vector_space_selected_count(&app.vector_space) >= 2 {
				app_begin_vector_transform(app, input.mouse_pos, false, .Spacing)
			}
		case 'F':
			if ev.shift {
				app_push_command(app, Cmd_Frame_Selection{})
			} else {
				app_push_command(app, Cmd_Send_Flat{})
			}
		case 'Y':
			app_push_command(app, Cmd_Toggle_Hide_Selected{})
		case 'V':
			app.visual_mode = true
			app_set_status(app, "Visual mode: e=Isolate Selection | a=Show All | f=Isolate Unlaid | d=Isolate Laid")
		case 'R':
			if input.w_held {
				in_design := app.ui.has_design_rect && rect_contains(app.ui.design_rect, input.mouse_pos) && !app.ui.mouse_over_ui
				in_vec := app.ui.has_vector_rect && rect_contains(app.ui.vector_rect, input.mouse_pos) && !app.ui.mouse_over_ui
				if (app.w_select.active && app.w_select.in_vector) || (in_vec && !in_design) {
					app_push_command(app, Cmd_Enter_Radius_Select{in_vector = true})
				} else if in_design || app.w_select.active {
					app_push_command(app, Cmd_Enter_Radius_Select{})
				}
			} else if app_vector_pane_active(app, input.mouse_pos) {
				app_begin_vector_transform(app, input.mouse_pos, false, .Rotate)
			}
		case 'L':
			if app_vector_pane_active(app, input.mouse_pos) {
				pid := app.vector_space.selected_item
				if pid == FLAT_ITEM_NONE {
					for &it in app.vector_space.items {
						if it.selected { pid = it.id; break }
					}
				}
				if pid == FLAT_ITEM_NONE { pid = app.vector_space.hovered_item }
				if pid != FLAT_ITEM_NONE {
					if app_execute_command(app, Cmd_Add_Label{parent_id = pid, text_height_mm = 8.0, anchor = .Free, ephemeral = true}) {
						app_begin_vector_transform(app, input.mouse_pos, true)
					}
				}
			}
		case VK_DELETE, VK_BACK:
			if app_vector_pane_active(app, input.mouse_pos) && vector_space_selected_count(&app.vector_space) > 0 {
				app_push_command(app, Cmd_Delete_Selected_Flats{})
			}
		case VK_SPACE:
			if app.vec_transform_active {
				app_cancel_vector_transform(app)
			} else if app.vec_align.active {
				app_cancel_vector_align(app, true)
			} else if app.vec_pattern.active {
				app_cancel_vector_pattern(app)
			} else {
				app_push_command(app, Cmd_Open_Palette{kind = .Command, target_panel = app.panels.focused})
			}
		case VK_F7:
			app_push_command(app, ev.shift ? Command(Cmd_Prev_Diff_Change{unresolved_only = true}) : Command(Cmd_Next_Diff_Change{unresolved_only = true}))
		case 'G':
			if app_vector_pane_active(app, input.mouse_pos) {
				app_begin_vector_transform(app, input.mouse_pos, false)
			}
		case 'T':
			if app_vector_pane_active(app, input.mouse_pos) {
				app_begin_vector_pattern(app, input.mouse_pos)
			}
		case VK_RETURN:
			if app.flat_face_select_active {
				app_push_command(app, Cmd_Stop_Flat_Face_Select{cancel = false})
			}
		case VK_ESCAPE:
			app.visual_mode = false
			app.w_select = W_Select_State{}
			if app.diff.relink_active {
				app_push_command(app, Cmd_Cancel_Relink_Picker{})
			} else if app.flat_face_select_active {
				app_push_command(app, Cmd_Stop_Flat_Face_Select{cancel = true})
			} else if app.vec_transform_active {
				app_cancel_vector_transform(app)
			} else if app.vec_align.active {
				app_cancel_vector_align(app, true)
			} else if app.vec_pattern.active {
				app_cancel_vector_pattern(app)
			} else if app.ui.drag_tab.active {
				app.ui.drag_tab.active = false
			} else {
				closed_search := false
				for i in 0 ..< PANEL_POOL_MAX {
					if app.panels.nodes[i].alive && app.panels.nodes[i].search_open {
						app.panels.nodes[i].search_open = false
						ui_text_input_clear(&app.panels.nodes[i].search_input)
						app.panels.nodes[i].search_sel_idx = 0
						closed_search = true
					}
				}
				if !closed_search {
					app_push_command(app, Cmd_Clear_Selection{})
				}
			}
		}
	}
}

// --- Diff Conflict UI Helpers ---

app_diff_conflict_visuals :: proc(ui: ^UI_State, ch: Diff_Change_Item) -> (badge: string, bg: u32, fg: u32, icon: UI_Icon) {
	if ch.resolution != .Pending {
		switch ch.resolution {
		case .Accepted:       return "OK", ui_theme_color(ui, .Diff_Added_Bg), ui_theme_color(ui, .Diff_Added), .Check
		case .Kept_Old:       return "OLD", ui_theme_color(ui, .Weak), ui_theme_color(ui, .Text_Muted), .Check
		case .Deleted_Vector: return "DEL", ui_theme_color(ui, .Diff_Removed_Bg), ui_theme_color(ui, .Diff_Removed), .Minus
		case .Relinked:       return "LINK", ui_theme_color(ui, .Diff_Added_Bg), ui_theme_color(ui, .Diff_Added), .Link
		case .Kept_Detached:  return "DETACH", ui_theme_color(ui, .Weak), ui_theme_color(ui, .Text_Muted), .Check
		case .Sent_Flat:      return "SENT", ui_theme_color(ui, .Diff_Added_Bg), ui_theme_color(ui, .Diff_Added), .Flat_Part
		case .Pending:
		}
	}
	switch ch.conflict {
	case .Missing_Part:
		return "MISSING", ui_theme_color(ui, .Diff_Removed_Bg), ui_theme_color(ui, .Diff_Removed), .Missing
	case .Became_Non_Flat:
		return "NON-FLAT", ui_theme_color(ui, .Diff_Modified_Bg), ui_theme_color(ui, .Diff_Modified), .Warning
	case .Geometry_Changed:
		return "CHANGED", ui_theme_color(ui, .Diff_Modified_Bg), ui_theme_color(ui, .Diff_Modified), .Diff
	case .Qty_Changed:
		return "QTY", ui_theme_color(ui, .Diff_Modified_Bg), ui_theme_color(ui, .Diff_Modified), .Warning
	case .Added_Part:
		return "ADDED", ui_theme_color(ui, .Diff_Added_Bg), ui_theme_color(ui, .Diff_Added), .Plus
	case .Removed_Unlaid:
		return "REMOVED", ui_theme_color(ui, .Diff_Removed_Bg), ui_theme_color(ui, .Diff_Removed), .Minus
	}
	return "DIFF", ui_theme_color(ui, .Weak), ui_theme_color(ui, .Text), .Diff
}

app_diff_conflict_detail_lines :: proc(app: ^App_State, ch: Diff_Change_Item) -> (detail: string, sheet_tag: string) {
	if ch.part_group_id != 0 {
		for &it in app.vector_space.items {
			if it.kind == .Part && it.part_group_id == ch.part_group_id {
				cid := flat_item_computed_id(&it)
				if len(cid) > 0 {
					sheet_tag = fmt.tprintf("Laid at %s", cid)
				}
				break
			}
		}
	}
	switch ch.conflict {
	case .Missing_Part:
		return "Missing in updated 3D model", sheet_tag
	case .Became_Non_Flat:
		return "No longer lay-flattable", sheet_tag
	case .Qty_Changed:
		return fmt.tprintf("Quantity %d -> %d", ch.old_qty, ch.new_qty), sheet_tag
	case .Added_Part:
		return fmt.tprintf("New part  %.0f x %.0f x %.0f mm", ch.delta_w_mm, ch.delta_h_mm, ch.delta_t_mm), ""
	case .Removed_Unlaid:
		return "Removed from 3D (not laid flat)", ""
	case .Geometry_Changed:
		parts := make([dynamic]string, 0, 5, context.temp_allocator)
		if math.abs(ch.delta_w_mm) > 0.05 { append(&parts, fmt.tprintf("W %+.1f", ch.delta_w_mm)) }
		if math.abs(ch.delta_h_mm) > 0.05 { append(&parts, fmt.tprintf("H %+.1f", ch.delta_h_mm)) }
		if math.abs(ch.delta_t_mm) > 0.05 { append(&parts, fmt.tprintf("T %+.1f", ch.delta_t_mm)) }
		if .Topology in ch.reasons { append(&parts, "topology") } else if .Features in ch.reasons { append(&parts, "features") }
		if .Engrave in ch.reasons { append(&parts, "engrave") }
		if .Score in ch.reasons { append(&parts, "score") }
		if .Quantity in ch.reasons && ch.old_qty != ch.new_qty {
			append(&parts, fmt.tprintf("qty %d->%d", ch.old_qty, ch.new_qty))
		}
		detail = (len(parts) > 0) ? strings.join(parts[:], ", ", context.temp_allocator) : "Geometry changed"
		return detail, sheet_tag
	}
	return "", sheet_tag
}

app_build_diff_solver_actions :: proc(app: ^App_State, ci: int, ch: Diff_Change_Item, panel_id: u32) {
	ui := &app.ui
	scope := fmt.tprintf("ds_%d_%d", panel_id, ci)
	if ch.resolution != .Pending {
		lbl := ui_label(ui, fmt.tprintf("Resolved (%v)###dres_%s", ch.resolution, scope), true, 1.3)
		lbl.text_color = ui_theme_color(ui, .Diff_Added)
		return
	}

	make_sec_row :: proc(ui: ^UI_State, key: string) -> ^UI_Box {
		r := ui_make_box(ui, key, {})
		r.pref_size = {ui_pct(1.0, 0.0), ui_children_sum(1.0)}
		r.child_layout_axis = .X
		r.gap = 4
		ui_push_parent(ui, r)
		return r
	}

	switch ch.conflict {
	case .Missing_Part:
		if ui_icon_button(ui, fmt.tprintf("Re-link...###d_lnk_%s", scope), .Link, true, false, true).clicked {
			app_push_command(app, Cmd_Begin_Relink_Picker{change_idx = ci, pick_3d = false})
		}
		_ = make_sec_row(ui, fmt.tprintf("###d_sec_%s", scope))
		b_del := ui_icon_button(ui, fmt.tprintf("Delete###d_del_%s", scope), .Minus, false, true, false)
		b_del.box.pref_size[0] = ui_pct(0.5, 0.0)
		if b_del.clicked { app_push_command(app, Cmd_Resolve_Diff_Delete_Vector{change_idx = ci}) }
		b_det := ui_icon_button(ui, fmt.tprintf("Detach###d_det_%s", scope), .Tag, false, false, false)
		b_det.box.pref_size[0] = ui_pct(0.5, 0.0)
		if b_det.clicked { app_push_command(app, Cmd_Resolve_Diff_Keep_Detached{change_idx = ci}) }
		ui_pop_parent(ui)

	case .Became_Non_Flat:
		if ui_icon_button(ui, fmt.tprintf("Re-link...###d_lnk_%s", scope), .Link, true, false, true).clicked {
			app_push_command(app, Cmd_Begin_Relink_Picker{change_idx = ci, pick_3d = false})
		}
		_ = make_sec_row(ui, fmt.tprintf("###d_sec_%s", scope))
		b_old := ui_icon_button(ui, fmt.tprintf("Keep Old###d_old_%s", scope), .Check, false, false, false)
		b_old.box.pref_size[0] = ui_pct(0.5, 0.0)
		if b_old.clicked { app_push_command(app, Cmd_Resolve_Diff_Keep_Old{change_idx = ci}) }
		b_del := ui_icon_button(ui, fmt.tprintf("Delete###d_del_%s", scope), .Minus, false, true, false)
		b_del.box.pref_size[0] = ui_pct(0.5, 0.0)
		if b_del.clicked { app_push_command(app, Cmd_Resolve_Diff_Delete_Vector{change_idx = ci}) }
		ui_pop_parent(ui)

	case .Geometry_Changed:
		if ch.part_group_id != 0 {
			if ui_icon_button(ui, fmt.tprintf("Accept Update###d_acc_%s", scope), .Check, true, false, true).clicked {
				app_push_command(app, Cmd_Resolve_Diff_Accept{change_idx = ci})
			}
			_ = make_sec_row(ui, fmt.tprintf("###d_sec_%s", scope))
			b_old := ui_icon_button(ui, fmt.tprintf("Keep Old###d_old_%s", scope), .None, false, false, false)
			b_old.box.pref_size[0] = ui_pct(0.5, 0.0)
			if b_old.clicked { app_push_command(app, Cmd_Resolve_Diff_Keep_Old{change_idx = ci}) }
			b_del := ui_icon_button(ui, fmt.tprintf("Delete###d_del_%s", scope), .Minus, false, true, false)
			b_del.box.pref_size[0] = ui_pct(0.5, 0.0)
			if b_del.clicked { app_push_command(app, Cmd_Resolve_Diff_Delete_Vector{change_idx = ci}) }
			ui_pop_parent(ui)
		} else {
			if ui_icon_button(ui, fmt.tprintf("Send Flat###d_sf_%s", scope), .Flat_Part, true, false, true).clicked {
				app_push_command(app, Cmd_Resolve_Diff_Send_Flat{change_idx = ci})
			}
			if ui_icon_button(ui, fmt.tprintf("Acknowledge###d_acc_%s", scope), .Check, false, false, true).clicked {
				app_push_command(app, Cmd_Resolve_Diff_Accept{change_idx = ci})
			}
		}

	case .Qty_Changed:
		if ui_icon_button(ui, fmt.tprintf("Update Qty -> %d###d_acc_%s", ch.new_qty, scope), .Check, true, false, true).clicked {
			app_push_command(app, Cmd_Resolve_Diff_Accept{change_idx = ci})
		}
		if ui_icon_button(ui, fmt.tprintf("Keep Qty (%d)###d_old_%s", ch.old_qty, scope), .None, false, false, true).clicked {
			app_push_command(app, Cmd_Resolve_Diff_Keep_Old{change_idx = ci})
		}

	case .Added_Part:
		if ui_icon_button(ui, fmt.tprintf("Send Flat###d_sf_%s", scope), .Flat_Part, true, false, true).clicked {
			app_push_command(app, Cmd_Resolve_Diff_Send_Flat{change_idx = ci})
		}
		if ui_icon_button(ui, fmt.tprintf("Acknowledge###d_acc_%s", scope), .Check, false, false, true).clicked {
			app_push_command(app, Cmd_Resolve_Diff_Accept{change_idx = ci})
		}

	case .Removed_Unlaid:
		if ui_icon_button(ui, fmt.tprintf("Acknowledge###d_acc_%s", scope), .Check, true, false, true).clicked {
			app_push_command(app, Cmd_Resolve_Diff_Accept{change_idx = ci})
		}
	}
}

// --- Typed View Builders ---

app_vec_outliner_is_collapsed :: proc(app: ^App_State, item_id: u32) -> bool {
	for i in 0 ..< app.outliner_vec_collapsed_len {
		if app.outliner_vec_collapsed[i] == item_id { return true }
	}
	return false
}

app_vec_outliner_toggle_collapsed :: proc(app: ^App_State, item_id: u32) {
	for i in 0 ..< app.outliner_vec_collapsed_len {
		if app.outliner_vec_collapsed[i] == item_id {
			app.outliner_vec_collapsed_len -= 1
			app.outliner_vec_collapsed[i] = app.outliner_vec_collapsed[app.outliner_vec_collapsed_len]
			return
		}
	}
	if app.outliner_vec_collapsed_len < len(app.outliner_vec_collapsed) {
		app.outliner_vec_collapsed[app.outliner_vec_collapsed_len] = item_id
		app.outliner_vec_collapsed_len += 1
	}
}

app_vec_outliner_subtree_matches :: proc(app: ^App_State, item_id: u32, search_query: string) -> bool {
	if len(search_query) == 0 { return true }
	for &it in app.vector_space.items {
		if it.id == item_id || flat_item_is_descendant_of(&app.vector_space, it.id, item_id) {
			if fuzzy_match_ci(app_flat_item_search_text(&app.vector_space, &it), search_query) {
				return true
			}
		}
	}
	return false
}

app_emit_vec_outliner_children :: proc(
	app: ^App_State,
	panel_id: u32,
	parent_id: u32,
	depth: int,
	search_query: string,
	item_hit: ^bool,
) {
	if depth > 12 { return }
	vs := &app.vector_space
	ui := &app.ui

	// Collect direct children of parent_id (at root, also include items whose parent_id is missing)
	sheet_idxs := make([dynamic]int, 0, len(vs.items), context.temp_allocator)
	other_idxs := make([dynamic]int, 0, len(vs.items), context.temp_allocator)
	for &it, idx in vs.items {
		is_child := (it.parent_id == parent_id)
		if !is_child && parent_id == FLAT_ITEM_NONE && it.parent_id != FLAT_ITEM_NONE {
			if vector_space_find_by_id(vs, it.parent_id) < 0 {
				is_child = true
			}
		}
		if !is_child { continue }
		if it.kind == .Sheet {
			append(&sheet_idxs, idx)
		} else {
			append(&other_idxs, idx)
		}
	}

	// Order all Sheets first (sorted by sheet_rank), then all other items in stable order
	for i in 1 ..< len(sheet_idxs) {
		key := sheet_idxs[i]
		j := i - 1
		for j >= 0 && vs.items[sheet_idxs[j]].sheet_rank > vs.items[key].sheet_rank {
			sheet_idxs[j + 1] = sheet_idxs[j]
			j -= 1
		}
		sheet_idxs[j + 1] = key
	}

	ordered := make([dynamic]int, 0, len(sheet_idxs) + len(other_idxs), context.temp_allocator)
	for idx in sheet_idxs { append(&ordered, idx) }
	for idx in other_idxs { append(&ordered, idx) }

	for idx in ordered {
		it := &vs.items[idx]
		if !app_vec_outliner_subtree_matches(app, it.id, search_query) { continue }

		has_children := false
		for &ch in vs.items {
			if ch.parent_id == it.id {
				has_children = true
				break
			}
		}

		cid := flat_item_computed_id(it)
		v_icon := UI_Icon.Flat_Part
		v_ic_col := ui_theme_color(ui, .Text)
		v_name := flat_item_name(vs, it)
		switch it.kind {
		case .Sheet:
			v_icon = .Sheet
			v_name = (len(cid) > 0) ? fmt.tprintf("Sheet %s (%.0fx%.0f)", cid, it.size_mm.x, it.size_mm.y) : fmt.tprintf("Sheet %.0fx%.0f", it.size_mm.x, it.size_mm.y)
		case .Group:
			v_icon = .Assembly
			if len(v_name) == 0 { v_name = "Group" }
		case .Part:
			v_icon = .Flat_Part
			v_ic_col = flat_item_has_pending_proj(it) ? ui_theme_color(ui, .Diff_Modified) : ui_theme_color(ui, .Text)
			if it.diff_kind == .Removed { v_ic_col = ui_theme_color(ui, .Diff_Removed) }
		case .Label:
			v_icon = .Tag
			v_ic_col = it.selected ? ui_theme_color(ui, .Text) : ui_theme_color(ui, .Text_Muted)
			v_name = fmt.tprintf("\"%s\" Label", cid)
		}

		row := ui_make_box(ui, fmt.tprintf("###out_v_%d_%d", panel_id, it.id), {
			.Clickable, .Draw_Background, .Draw_Hot_Effects, .Draw_Active_Effects, .Clip,
		})
		row.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.62, 1.0)}
		row.child_layout_axis = .X
		row.padding = {math.round(ui.font_size * (0.4 + f32(depth) * 0.95)), 2}
		row.gap = math.round(ui.font_size * 0.3)
		row.bg_color = it.selected ? ui_theme_color(ui, .Selected) : 0
		row.hot_bg_color = it.selected ? ui_theme_color(ui, .Selected) : ui_theme_color(ui, .Button_Hot)
		row.active_bg_color = ui_theme_color(ui, .Button_Active)
		row.corner_radius = 2.0
		row.hover_cursor = .Hand
		sig := ui_signal_from_box(ui, row)
		if it.selected {
			bar := ui_make_box(ui, fmt.tprintf("###out_vb_%d_%d", panel_id, it.id), {.Floating_X, .Floating_Y, .Draw_Background})
			bar.fixed_pos = {0, 2}
			bar.pref_size = {ui_px(2.0, 1.0), ui_px(max(f32(4), rect_height(row.rect) - 4), 1.0)}
			bar.bg_color = ui_theme_color(ui, .Border_Focused)
		}

		collapsed := app_vec_outliner_is_collapsed(app, it.id)
		ui_push_parent(ui, row)
		if has_children {
			_ = ui_icon_box(ui, fmt.tprintf("###out_vchv_%d_%d", panel_id, it.id), collapsed ? .Chevron_Right : .Chevron_Down, ui_theme_color(ui, .Text_Muted), math.round(ui.font_size * 0.85), math.round(ui.font_size * 0.68))
		} else if depth > 0 {
			sp_in := ui_make_box(ui, "", {})
			sp_in.pref_size = {ui_px(math.round(ui.font_size * 0.45), 1.0), ui_pct(1.0, 0.0)}
		}
		_ = ui_icon_box(ui, fmt.tprintf("###out_vic_%d_%d", panel_id, it.id), v_icon, v_ic_col, math.round(ui.font_size * 1.0), math.round(ui.font_size * 0.80))
		nlbl := ui_make_box(ui, fmt.tprintf("%s###out_vt_%d_%d", v_name, panel_id, it.id), {.Draw_Text})
		nlbl.pref_size = {ui_text_dim(0, 0.2), ui_pct(1.0, 0.0)}
		nlbl.text_color = it.selected ? ui_theme_color(ui, .Text) : ((it.kind == .Label) ? ui_theme_color(ui, .Text_Muted) : ui_theme_color(ui, .Text))
		ui_pop_parent(ui)

		if sig.hovering {
			vs.hovered_item = it.id
			item_hit^ = true
		}
		if sig.clicked {
			item_hit^ = true
			if has_children && ui.input.mouse_pos.x < sig.box.rect.x0 + sig.box.padding[0] + ui.font_size * 1.35 {
				app_vec_outliner_toggle_collapsed(app, it.id)
			} else {
				app_push_command(app, Cmd_Select_Flat{flat_id = it.id, additive = ui.input.ctrl || ui.input.shift})
			}
		}

		if has_children && (!collapsed || len(search_query) > 0) {
			app_emit_vec_outliner_children(app, panel_id, it.id, depth + 1, search_query, item_hit)
		}
	}
}

app_build_view_contents :: proc(
	app: ^App_State,
	kind: View_Kind,
	panel_id: u32,
	view_rect: Rect,
	search_query: string,
	search_sel_idx: int,
	vec2d_list: ^Vector_2D_Draw_List,
) {
	ui := &app.ui
	snap := app_get_snapshot(app)
	uninit_or_loading := (snap == nil) || app_is_loading(app)

	switch kind {
	case .Design_Space:
		if uninit_or_loading {
			if app_is_loading(app) {
				ui_emit_loading_bar(ui, view_rect)
			}
			return
		}
		ui.design_rect = view_rect
		ui.has_design_rect = true

	case .Vector_Space:
		// Always render Vector Space immediately (initial 12x12" Sheet A + Label A visible on Frame 1)
		ui.vector_rect = view_rect
		ui.has_vector_rect = true
		vs := &app.vector_space
		step_mm: f32 = 20.0
		for step_mm * vs.zoom < 18.0 { step_mm *= 2.0 }
		for step_mm * vs.zoom > 44.0 && step_mm > 2.5 { step_mm *= 0.5 }
		origin_px := vector_mm_to_screen(vs, view_rect, {0, 0})
		ui_push_bullet_grid(ui, view_rect, origin_px, step_mm * vs.zoom, 1.2, pack_rgba8(72, 72, 82, 190))
		app_emit_vector_space_geometry(app, view_rect, vec2d_list)

	case .Outliner:
		if app_is_loading(app) {
			ui_emit_loading_bar(ui, view_rect)
			return
		}
		sc := ui_make_box(ui, fmt.tprintf("###outliner_sc_%d", panel_id), {.Clickable, .Clip, .Scroll_Y, .Allow_Overflow_Y})
		sc.pref_size = {ui_pct(1.0, 0.0), ui_pct(1.0, 0.0)}
		sc.child_layout_axis = .Y
		sc.padding = {math.round(ui.font_size * 0.45), math.round(ui.font_size * 0.35)}
		sc.gap = 2
		sc_sig := ui_signal_from_box(ui, sc)
		item_hit := false
		ui_push_parent(ui, sc)
		ds_sig := ui_collapsible_section_header(ui, fmt.tprintf("out_3d_hdr_%d", panel_id), "DESIGN SPACE", app.outliner_design_collapsed, .Cube)
		if ds_sig.hovering { item_hit = true }
		if ds_sig.clicked {
			item_hit = true
			app_push_command(app, Cmd_Toggle_Outliner_Section{section = .Design_Space})
		}

		if !app.outliner_design_collapsed || len(search_query) > 0 {
			if snap != nil {
				if len(snap.model.nodes) > 0 {
					match_idx := 0
					for ni in 0 ..< len(snap.model.nodes) {
						node := snap.model.nodes[ni]
						nname := brep_node_name(&snap.model, ni)
						if len(search_query) > 0 {
							if !fuzzy_match_ci(nname, search_query) { continue }
						} else {
							ancestor_collapsed := false
							p := node.parent_node
							for p != max(u32) && int(p) < len(snap.model.nodes) {
								if int(p) < len(app.outliner_collapsed) && app.outliner_collapsed[p] {
									ancestor_collapsed = true
									break
								}
								p = snap.model.nodes[p].parent_node
							}
							if ancestor_collapsed { continue }
						}

						is_find_cur := len(search_query) > 0 && match_idx == search_sel_idx
						match_idx += 1
						is_leaf := (node.flags & BRP0_NODE_FLAG_LEAF) != 0
						cidx := int(node.component_idx)
						lay_ok := (cidx >= 0 && cidx < len(snap.comp_analysis)) ? snap.comp_analysis[cidx].lay_flattable : true

						is_sel := is_find_cur
						is_hidden := false
						is_marked_warn := false
						has_diff_accent := false
						row_icon := is_leaf ? UI_Icon.Cube : UI_Icon.Assembly
						accent_bar_col := ui_theme_color(ui, .Border_Focused)
						icon_col := ui_theme_color(ui, .Text_Muted)
						txt_col := ui_theme_color(ui, .Text)

						if is_leaf && node.display_body_id != max(u32) && int(node.display_body_id) < len(snap.model.bodies) {
							bid := node.display_body_id
							is_sel = is_sel || (int(bid) < MAX_SELECTED_PARTS && app.selected_parts[bid])
							is_hidden = app_is_body_hidden_in_design(app, bid)
							is_marked_warn = app.flat_prompt.active && int(bid) < MAX_SELECTED_PARTS && app.flat_prompt.marked_bodies[bid]
							if is_hidden {
								txt_col = ui_theme_color(ui, .Text_Muted)
								icon_col = ui_theme_color(ui, .Text_Muted)
							} else {
								icon_col = ui_theme_color(ui, .Text)
							}
							if app.diff.active && int(bid) < len(app.diff.curr_body_diff) {
								switch app.diff.curr_body_diff[bid] {
								case .Added:
									row_icon = .Plus
									has_diff_accent = true
									accent_bar_col = ui_theme_color(ui, .Diff_Added)
									icon_col = ui_theme_color(ui, .Diff_Added)
									txt_col = ui_theme_color(ui, .Diff_Added)
								case .Modified, .Moved:
									row_icon = .Warning
									has_diff_accent = true
									accent_bar_col = ui_theme_color(ui, .Diff_Modified)
									icon_col = ui_theme_color(ui, .Diff_Modified)
									txt_col = ui_theme_color(ui, .Diff_Modified)
								case .Removed:
									row_icon = .Minus
									has_diff_accent = true
									accent_bar_col = ui_theme_color(ui, .Diff_Removed)
									icon_col = ui_theme_color(ui, .Diff_Removed)
									txt_col = ui_theme_color(ui, .Diff_Removed)
								case .Unchanged:
								}
							}
						} else if !is_leaf {
							any_leaf := false
							all_leaf_sel := true
							for ci_n in 0 ..< len(snap.model.nodes) {
								cnd := snap.model.nodes[ci_n]
								if (cnd.flags & BRP0_NODE_FLAG_LEAF) == 0 || cnd.display_body_id == max(u32) { continue }
								in_sub := false
								p := cnd.parent_node
								for p != max(u32) && int(p) < len(snap.model.nodes) {
									if int(p) == ni { in_sub = true; break }
									p = snap.model.nodes[p].parent_node
								}
								if in_sub && !app_is_body_hidden_in_design(app, cnd.display_body_id) {
									any_leaf = true
									if int(cnd.display_body_id) >= MAX_SELECTED_PARTS || !app.selected_parts[cnd.display_body_id] {
										all_leaf_sel = false
										break
									}
								}
							}
							if any_leaf && all_leaf_sel { is_sel = true }
						}

						if is_marked_warn && !has_diff_accent {
							has_diff_accent = true
							accent_bar_col = ui_theme_color(ui, .Diff_Modified)
						}
						if is_leaf && !lay_ok {
							txt_col = is_marked_warn ? ui_theme_color(ui, .Diff_Modified) : ui_theme_color(ui, .Text_Muted)
							icon_col = txt_col
						}
						if is_sel {
							txt_col = ui_theme_color(ui, .Text)
						}

						row := ui_make_box(ui, fmt.tprintf("###out_n_%d_%d", panel_id, ni), {
							.Clickable, .Draw_Background, .Draw_Hot_Effects, .Draw_Active_Effects, .Clip,
						})
						row.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.65, 1.0)}
						row.child_layout_axis = .X
						row.padding = {math.round(ui.font_size * (0.4 + f32(node.depth) * 0.95)), 2}
						row.gap = math.round(ui.font_size * 0.3)
						row.bg_color = is_sel ? ui_theme_color(ui, .Selected) : 0
						row.hot_bg_color = is_sel ? ui_theme_color(ui, .Selected) : ui_theme_color(ui, .Button_Hot)
						row.active_bg_color = ui_theme_color(ui, .Button_Active)
						row.corner_radius = 2.0
						row.hover_cursor = .Hand
						sig := ui_signal_from_box(ui, row)

						sel_t := ui_anim(ui, fmt.tprintf("osel_%d_%d", panel_id, ni), is_sel ? 1.0 : 0.0, is_sel ? 1.0 : 0.0, 24.0)
						if sel_t > 0.05 || has_diff_accent {
							bar := ui_make_box(ui, fmt.tprintf("###out_bar_%d_%d", panel_id, ni), {.Floating_X, .Floating_Y, .Draw_Background})
							bar.fixed_pos = {0, 2}
							bar.pref_size = {ui_px(2.0, 1.0), ui_px(max(f32(4), rect_height(row.rect) - 4), 1.0)}
							bar.bg_color = ui_apply_alpha(accent_bar_col, is_sel ? (1.0 - sel_t) : 0.15)
						}

						ui_push_parent(ui, row)
						if !is_leaf {
							collapsed := ni < len(app.outliner_collapsed) && app.outliner_collapsed[ni]
							_ = ui_icon_box(ui, fmt.tprintf("###out_chv_%d_%d", panel_id, ni), collapsed ? .Chevron_Right : .Chevron_Down, ui_theme_color(ui, .Text_Muted), math.round(ui.font_size * 0.85), math.round(ui.font_size * 0.68))
						} else if node.depth > 0 {
							sp_in := ui_make_box(ui, "", {})
							sp_in.pref_size = {ui_px(math.round(ui.font_size * 0.45), 1.0), ui_pct(1.0, 0.0)}
						}
						_ = ui_icon_box(ui, fmt.tprintf("###out_ic_%d_%d", panel_id, ni), row_icon, icon_col, math.round(ui.font_size * 1.05), math.round(ui.font_size * 0.82))
						nlbl := ui_make_box(ui, fmt.tprintf("%s###out_nt_%d_%d", nname, panel_id, ni), {.Draw_Text})
						nlbl.pref_size = {ui_text_dim(0, 0.2), ui_pct(1.0, 0.0)}
						nlbl.text_color = txt_col
						ui_pop_parent(ui)

						if sig.hovering {
							if is_leaf && node.display_body_id != max(u32) {
								app.hovered_body = node.display_body_id
							}
							item_hit = true
						}
						if sig.clicked {
							item_hit = true
							if !is_leaf && ni < len(app.outliner_collapsed) && ui.input.mouse_pos.x < sig.box.rect.x0 + sig.box.padding[0] + ui.font_size * 1.35 {
								app.outliner_collapsed[ni] = !app.outliner_collapsed[ni]
							} else {
								app_push_command(app, Cmd_Select_Node{node_idx = u32(ni), additive = ui.input.ctrl || ui.input.shift})
							}
						}
					}
				} else {
					match_idx := 0
					for bi in 0 ..< len(snap.model.bodies) {
						name := brep_body_name(&snap.model, bi)
						if !fuzzy_match_ci(name, search_query) { continue }
						is_find_cur := len(search_query) > 0 && match_idx == search_sel_idx
						match_idx += 1
						is_sel := (bi < MAX_SELECTED_PARTS && app.selected_parts[bi]) || is_find_cur
						is_hidden := app_is_body_hidden_in_design(app, u32(bi))

						row_icon := UI_Icon.Cube
						has_diff_accent := false
						accent_bar_col := ui_theme_color(ui, .Border_Focused)
						txt_col := is_hidden ? ui_theme_color(ui, .Text_Muted) : ui_theme_color(ui, .Text)
						icon_col := txt_col
						if app.diff.active && bi < len(app.diff.curr_body_diff) {
							switch app.diff.curr_body_diff[bi] {
							case .Added:
								row_icon = .Plus
								has_diff_accent = true
								accent_bar_col = ui_theme_color(ui, .Diff_Added)
								icon_col = ui_theme_color(ui, .Diff_Added)
								txt_col = ui_theme_color(ui, .Diff_Added)
							case .Modified, .Moved:
								row_icon = .Warning
								has_diff_accent = true
								accent_bar_col = ui_theme_color(ui, .Diff_Modified)
								icon_col = ui_theme_color(ui, .Diff_Modified)
								txt_col = ui_theme_color(ui, .Diff_Modified)
							case .Removed:
								row_icon = .Minus
								has_diff_accent = true
								accent_bar_col = ui_theme_color(ui, .Diff_Removed)
								icon_col = ui_theme_color(ui, .Diff_Removed)
								txt_col = ui_theme_color(ui, .Diff_Removed)
							case .Unchanged:
							}
						}
						if is_sel { txt_col = ui_theme_color(ui, .Text) }

						row := ui_make_box(ui, fmt.tprintf("###out_b_%d_%d", panel_id, bi), {
							.Clickable, .Draw_Background, .Draw_Hot_Effects, .Draw_Active_Effects, .Clip,
						})
						row.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.65, 1.0)}
						row.child_layout_axis = .X
						row.padding = {math.round(ui.font_size * 0.45), 2}
						row.gap = math.round(ui.font_size * 0.35)
						row.bg_color = is_sel ? ui_theme_color(ui, .Selected) : 0
						row.hot_bg_color = is_sel ? ui_theme_color(ui, .Selected) : ui_theme_color(ui, .Button_Hot)
						row.active_bg_color = ui_theme_color(ui, .Button_Active)
						row.corner_radius = 2.0
						row.hover_cursor = .Hand
						sig := ui_signal_from_box(ui, row)

						if is_sel || has_diff_accent {
							bar := ui_make_box(ui, fmt.tprintf("###out_bbar_%d_%d", panel_id, bi), {.Floating_X, .Floating_Y, .Draw_Background})
							bar.fixed_pos = {0, 2}
							bar.pref_size = {ui_px(2.0, 1.0), ui_px(max(f32(4), rect_height(row.rect) - 4), 1.0)}
							bar.bg_color = accent_bar_col
						}
						ui_push_parent(ui, row)
						_ = ui_icon_box(ui, fmt.tprintf("###out_bic_%d_%d", panel_id, bi), row_icon, icon_col, math.round(ui.font_size * 1.05), math.round(ui.font_size * 0.82))
						nlbl := ui_make_box(ui, fmt.tprintf("%s###out_bt_%d_%d", name, panel_id, bi), {.Draw_Text})
						nlbl.pref_size = {ui_text_dim(0, 0.2), ui_pct(1.0, 0.0)}
						nlbl.text_color = txt_col
						ui_pop_parent(ui)
						if sig.hovering {
							app.hovered_body = u32(bi)
							item_hit = true
						}
						if sig.clicked {
							item_hit = true
							app_push_command(app, Cmd_Select_Part{body_id = u32(bi), additive = ui.input.ctrl || ui.input.shift})
						}
					}
				}
				if app.diff.active {
					for ch, ci in app.diff.changes {
						if ch.kind != .Removed || !fuzzy_match_ci(ch.name, search_query) { continue }
						row := ui_make_box(ui, fmt.tprintf("###out_rem_%d_%d", panel_id, ci), {.Clickable, .Draw_Background, .Draw_Hot_Effects, .Clip})
						row.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.60, 1.0)}
						row.child_layout_axis = .X
						row.padding = {math.round(ui.font_size * 0.45), 2}
						row.gap = math.round(ui.font_size * 0.35)
						row.bg_color = 0
						row.hot_bg_color = ui_theme_color(ui, .Button_Hot)
						row.corner_radius = 2.0
						row.hover_cursor = .Hand
						sig := ui_signal_from_box(ui, row)
						ui_push_parent(ui, row)
						_ = ui_icon_box(ui, fmt.tprintf("###out_ric_%d_%d", panel_id, ci), .Minus, ui_theme_color(ui, .Diff_Removed), math.round(ui.font_size * 1.0), math.round(ui.font_size * 0.78))
						nlbl := ui_make_box(ui, fmt.tprintf("%s###out_rt_%d_%d", ch.name, panel_id, ci), {.Draw_Text})
						nlbl.pref_size = {ui_text_dim(0, 0.2), ui_pct(1.0, 0.0)}
						nlbl.text_color = ui_theme_color(ui, .Diff_Removed)
						ui_pop_parent(ui)
						if sig.hovering { item_hit = true }
						if sig.clicked {
							item_hit = true
							app_push_command(app, Cmd_Select_Diff_Change{index = ci})
						}
					}
				}
			} else {
				_ = ui_label(ui, "No model loaded###out_empty_3d", true, 1.3)
			}
		}

		ui_divider(ui, fmt.tprintf("###out_div_%d", panel_id))
		vs_sig := ui_collapsible_section_header(ui, fmt.tprintf("out_vs_hdr_%d", panel_id), "VECTOR SPACE", app.outliner_vector_collapsed, .Sheet)
		if vs_sig.hovering { item_hit = true }
		if vs_sig.clicked {
			item_hit = true
			app_push_command(app, Cmd_Toggle_Outliner_Section{section = .Vector_Space})
		}

		if !app.outliner_vector_collapsed || len(search_query) > 0 {
			app_emit_vec_outliner_children(app, panel_id, FLAT_ITEM_NONE, 0, search_query, &item_hit)
		}
		ui_pop_parent(ui)
		if sc_sig.clicked && !item_hit && !ui.input.ctrl && app.palette.kind == .None && !ui.drag_tab.active && !app.kb_insert.active {
			app_push_command(app, Cmd_Clear_Selection{})
		}

	case .Inspector:
		sc := ui_make_box(ui, fmt.tprintf("###insp_sc_%d", panel_id), {.Clip, .Scroll_Y, .Allow_Overflow_Y})
		sc.pref_size = {ui_pct(1.0, 0.0), ui_pct(1.0, 0.0)}
		sc.child_layout_axis = .Y
		sc.padding = {math.round(ui.font_size * 0.55), math.round(ui.font_size * 0.45)}
		sc.gap = 6
		_ = ui_signal_from_box(ui, sc)
		ui_push_parent(ui, sc)

		insp_field_row :: proc(app: ^App_State, panel_id: u32, item_id: u32, field: Inspector_Field, label, val_str: string, unit: string = "") {
			ui := &app.ui
			editing := (app.inspector_edit.field == field && app.inspector_edit.item_id == item_id)
			if editing {
				_ = ui_text_input_box(ui, fmt.tprintf("insp_ed_%d_%d", panel_id, int(field)), &app.inspector_edit.input, fmt.tprintf("%s: ", label), "", "Enter", true, ui_em(ui, 1.65, 1.0), 2.0)
				return
			}
			row := ui_make_box(ui, fmt.tprintf("###insp_r_%d_%d_%d", panel_id, item_id, int(field)), {
				.Clickable, .Draw_Background, .Draw_Hot_Effects, .Clip,
			})
			row.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.55, 1.0)}
			row.child_layout_axis = .X
			row.padding = {math.round(ui.font_size * 0.35), 2}
			row.gap = 6
			row.bg_color = 0
			row.hot_bg_color = ui_theme_color(ui, .Button_Hot)
			row.corner_radius = 2.0
			row.hover_cursor = .Hand
			sig := ui_signal_from_box(ui, row)
			ui_push_parent(ui, row)
			k_lbl := ui_make_box(ui, fmt.tprintf("%s###insp_rk_%d_%d_%d", label, panel_id, item_id, int(field)), {.Draw_Text})
			k_lbl.pref_size = {ui_text_dim(0, 0.4), ui_pct(1.0, 0.0)}
			k_lbl.text_color = ui_theme_color(ui, .Text_Muted)
			ui_spacer(ui)
			v_txt := (len(unit) > 0) ? fmt.tprintf("%s %s", val_str, unit) : val_str
			v_lbl := ui_make_box(ui, fmt.tprintf("%s###insp_rv_%d_%d_%d", v_txt, panel_id, item_id, int(field)), {.Draw_Text})
			v_lbl.pref_size = {ui_text_dim(0, 1.0), ui_pct(1.0, 0.0)}
			v_lbl.text_color = ui_theme_color(ui, .Text)
			ui_pop_parent(ui)
			if sig.clicked {
				app_inspector_begin_edit(app, field, item_id, val_str)
			}
		}

		insp_kv_row :: proc(ui: ^UI_State, key, label, val: string, val_col: u32 = 0) {
			row := ui_make_box(ui, key, {})
			row.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.32, 1.0)}
			row.child_layout_axis = .X
			row.gap = 6
			ui_push_parent(ui, row)
			kl := ui_make_box(ui, fmt.tprintf("%s###%s_k", label, key), {.Draw_Text})
			kl.pref_size = {ui_text_dim(0, 0.4), ui_pct(1.0, 0.0)}
			kl.text_color = ui_theme_color(ui, .Text_Muted)
			ui_spacer(ui)
			vl := ui_make_box(ui, fmt.tprintf("%s###%s_v", val, key), {.Draw_Text})
			vl.pref_size = {ui_text_dim(0, 1.0), ui_pct(1.0, 0.0)}
			vl.text_color = (val_col != 0) ? val_col : ui_theme_color(ui, .Text)
			ui_pop_parent(ui)
		}

		sel_cnt := vector_space_selected_count(&app.vector_space)
		if sel_cnt == 1 {
			sel_it: ^Flat_Item = nil
			for &it in app.vector_space.items {
				if it.selected { sel_it = &it; break }
			}
			if sel_it != nil {
				cid := flat_item_computed_id(sel_it)
				h_icon := UI_Icon.Flat_Part
				h_ic_col := ui_theme_color(ui, .Text)
				h_title := flat_item_name(&app.vector_space, sel_it)
				switch sel_it.kind {
				case .Sheet: h_icon = .Sheet; h_title = "Sheet"
				case .Part:  h_icon = .Flat_Part
				case .Label: h_icon = .Tag; h_title = "Label"
				case .Group: h_icon = .Assembly
				}

				badge_txt := cid
				if sel_it.kind == .Group {
					mcnt := 0
					for &ch in app.vector_space.items {
						if ch.kind != .Group && flat_item_is_descendant_of(&app.vector_space, ch.id, sel_it.id) {
							mcnt += 1
						}
					}
					badge_txt = fmt.tprintf("%d items", mcnt)
				}

				_ = ui_card_begin(ui, fmt.tprintf("###insp_hdr_card_%d", panel_id))
				{
					hrow := ui_make_box(ui, fmt.tprintf("###insp_hrow_%d", panel_id), {})
					hrow.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.5, 1.0)}
					hrow.child_layout_axis = .X
					hrow.gap = 6
					ui_push_parent(ui, hrow)
					_ = ui_icon_box(ui, fmt.tprintf("###insp_hic_%d", panel_id), h_icon, h_ic_col, math.round(ui.font_size * 1.15), math.round(ui.font_size * 0.92))
					hlbl := ui_make_box(ui, fmt.tprintf("%s###insp_hdr_%d", h_title, panel_id), {.Draw_Text})
					hlbl.pref_size = {ui_text_dim(0, 0.2), ui_pct(1.0, 0.0)}
					hlbl.text_color = ui_theme_color(ui, .Text)
					ui_spacer(ui)
					_ = ui_badge(ui, fmt.tprintf("%s###insp_hid_%d", badge_txt, panel_id), pack_rgba8(26, 26, 33, 255), ui_theme_color(ui, .Text), pack_rgba8(48, 48, 58, 255))
					ui_pop_parent(ui)
				}
				ui_pop_parent(ui)

				if sel_it.kind != .Group {
					ui_section_header(ui, fmt.tprintf("insp_tr_h_%d", panel_id), "TRANSFORM", fmt.tprintf("#%d", sel_it.id))
					_ = ui_card_begin(ui, fmt.tprintf("###insp_tr_card_%d", panel_id))
					{
						insp_field_row(app, panel_id, sel_it.id, .Pos_X, "X", fmt.tprintf("%.2f", sel_it.pos_mm.x), "mm")
						insp_field_row(app, panel_id, sel_it.id, .Pos_Y, "Y", fmt.tprintf("%.2f", sel_it.pos_mm.y), "mm")
						insp_field_row(app, panel_id, sel_it.id, .Rot_Deg, "Rotation", fmt.tprintf("%.1f", sel_it.rot_deg), "deg")
					}
					ui_pop_parent(ui)
				}

				switch sel_it.kind {
				case .Group:
				case .Sheet:
					ui_section_header(ui, fmt.tprintf("insp_sh_h_%d", panel_id), "SHEET", "", .Sheet)
					_ = ui_card_begin(ui, fmt.tprintf("###insp_sh_card_%d", panel_id))
					{
						insp_field_row(app, panel_id, sel_it.id, .Sheet_ID, "Sheet ID", cid)
						insp_field_row(app, panel_id, sel_it.id, .Sheet_W, "Width", fmt.tprintf("%.2f", sel_it.size_mm.x), "mm")
						insp_field_row(app, panel_id, sel_it.id, .Sheet_H, "Height", fmt.tprintf("%.2f", sel_it.size_mm.y), "mm")
						insp_kv_row(ui, fmt.tprintf("###insp_sin_%d", panel_id), "Inches", fmt.tprintf("%.2f\" x %.2f\"", sel_it.size_mm.x / 25.4, sel_it.size_mm.y / 25.4), ui_theme_color(ui, .Text_Muted))

						pr_row := ui_make_box(ui, fmt.tprintf("###insp_presets_%d", panel_id), {})
						pr_row.pref_size = {ui_pct(1.0, 0.0), ui_children_sum(1.0)}
						pr_row.child_layout_axis = .X
						pr_row.gap = 4
						ui_push_parent(ui, pr_row)
						b1 := ui_button(ui, fmt.tprintf("12x12\"###pr_12_%d", panel_id)); b1.box.pref_size[0] = ui_pct(0.33, 0.0)
						if b1.clicked { app_push_command(app, Cmd_Resize_Sheet{item_id = sel_it.id, size_mm = {304.8, 304.8}}) }
						b2 := ui_button(ui, fmt.tprintf("24x12\"###pr_24_%d", panel_id)); b2.box.pref_size[0] = ui_pct(0.34, 0.0)
						if b2.clicked { app_push_command(app, Cmd_Resize_Sheet{item_id = sel_it.id, size_mm = {609.6, 304.8}}) }
						b3 := ui_button(ui, fmt.tprintf("24x24\"###pr_24b_%d", panel_id)); b3.box.pref_size[0] = ui_pct(0.33, 0.0)
						if b3.clicked { app_push_command(app, Cmd_Resize_Sheet{item_id = sel_it.id, size_mm = {609.6, 609.6}}) }
						ui_pop_parent(ui)
					}
					ui_pop_parent(ui)

				case .Part:
					host_str := "Off-Sheet (?)"
					if sel_it.host_sheet_id != FLAT_ITEM_NONE {
						if sidx := vector_space_find_by_id(&app.vector_space, sel_it.host_sheet_id); sidx >= 0 {
							host_str = fmt.tprintf("Sheet %s", flat_item_computed_id(&app.vector_space.items[sidx]))
						}
					}
					inst_cnt := 0
					for it2 in app.vector_space.items {
						if it2.kind == .Part && it2.part_group_id == sel_it.part_group_id { inst_cnt += 1 }
					}
					sz := flat_item_local_size_mm(&app.vector_space, sel_it)
					score_cnt := 0
					engr_cnt := 0
					if pslot := proj_pool_slot(&app.vector_space.proj_pool, sel_it.proj_id); pslot >= 0 {
						ls := int(app.vector_space.proj_pool.loop_start[pslot])
						lc := int(app.vector_space.proj_pool.loop_count[pslot])
						for li in 0 ..< lc {
							layer := Proj_Layer(app.vector_space.proj_pool.loops[ls + li].layer)
							if layer == .Score { score_cnt += 1 } else if layer == .Engrave { engr_cnt += 1 }
						}
					}

					ui_section_header(ui, fmt.tprintf("insp_pt_h_%d", panel_id), "PART", fmt.tprintf("x%d", max(sel_it.qty, u32(1))), .Flat_Part)
					_ = ui_card_begin(ui, fmt.tprintf("###insp_pt_card_%d", panel_id))
					{
						insp_kv_row(ui, fmt.tprintf("###insp_ph_%d", panel_id), "Host", host_str)
						insp_kv_row(ui, fmt.tprintf("###insp_pi_%d", panel_id), "Side", sel_it.flipped_side ? "Flipped (Back)" : "Front")
						insp_kv_row(ui, fmt.tprintf("###insp_pb_%d", panel_id), "Size", fmt.tprintf("%.1f x %.1f mm", sz.x, sz.y))
						insp_kv_row(ui, fmt.tprintf("###insp_pl_%d", panel_id), "Layers", fmt.tprintf("Cut, Engr:%d, Score:%d", engr_cnt, score_cnt), ui_theme_color(ui, .Text_Muted))
						if inst_cnt > 1 {
							insp_kv_row(ui, fmt.tprintf("###insp_pins_%d", panel_id), "Instances", fmt.tprintf("%d sheets", inst_cnt), ui_theme_color(ui, .Text_Muted))
						}
						btn_lbl := app.flat_face_select_active ? fmt.tprintf("Select Flat Side (Active)###insp_flat_face_%d", panel_id) : fmt.tprintf("Select Flat Side###insp_flat_face_%d", panel_id)
						if ui_icon_button(ui, btn_lbl, .Flip, app.flat_face_select_active, false, true).clicked {
							if app.flat_face_select_active {
								app_push_command(app, Cmd_Stop_Flat_Face_Select{})
							} else {
								app_push_command(app, Cmd_Begin_Flat_Face_Select{})
							}
						}
					}
					ui_pop_parent(ui)

					if sel_it.overhang_warn {
						_ = ui_card_begin(ui, fmt.tprintf("###insp_ov_card_%d", panel_id), ui_theme_color(ui, .Diff_Modified_Bg), ui_theme_color(ui, .Diff_Modified))
						wrow := ui_make_box(ui, fmt.tprintf("###insp_ovr_%d", panel_id), {})
						wrow.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.35, 1.0)}
						wrow.child_layout_axis = .X
						wrow.gap = 5
						ui_push_parent(ui, wrow)
						_ = ui_icon_box(ui, fmt.tprintf("###insp_ovic_%d", panel_id), .Warning, ui_theme_color(ui, .Diff_Modified), math.round(ui.font_size * 0.95), math.round(ui.font_size * 0.80))
						wl := ui_label(ui, fmt.tprintf("Overhang outside sheet###insp_ov_%d", panel_id), false, 1.25)
						wl.text_color = ui_theme_color(ui, .Diff_Modified)
						ui_pop_parent(ui)
						ui_pop_parent(ui)
					}

				case .Label:
					par_disp := "None"
					if sel_it.parent_id != FLAT_ITEM_NONE {
						if pidx := vector_space_find_by_id(&app.vector_space, sel_it.parent_id); pidx >= 0 {
							par_disp = fmt.tprintf("%s (#%d)", flat_item_computed_id(&app.vector_space.items[pidx]), sel_it.parent_id)
						}
					}
					ui_section_header(ui, fmt.tprintf("insp_lb_h_%d", panel_id), "LABEL", "", .Tag)
					_ = ui_card_begin(ui, fmt.tprintf("###insp_lb_card_%d", panel_id))
					{
						insp_field_row(app, panel_id, sel_it.id, .Label_Parent, "Parent", par_disp)
						insp_field_row(app, panel_id, sel_it.id, .Label_Height, "Height", fmt.tprintf("%.1f", sel_it.text_height_mm), "mm")
						anc_str := (sel_it.label_anchor == .Bottom_Right) ? "Bottom-Right" : "Free"
						if ui_icon_button(ui, fmt.tprintf("Anchor: %s###insp_anc_%d", anc_str, panel_id), .Tag, false, false, true).clicked {
							nxt_anc: Label_Anchor = (sel_it.label_anchor == .Bottom_Right) ? .Free : .Bottom_Right
							app_push_command(app, Cmd_Set_Label_Anchor{item_id = sel_it.id, anchor = nxt_anc})
						}
					}
					ui_pop_parent(ui)
				}

				ui_divider(ui, fmt.tprintf("###insp_fx_div_%d", panel_id))
				ui_section_header(ui, fmt.tprintf("insp_fx_hdr_%d", panel_id), "EFFECTS", "0")
				_ = ui_label(ui, "No effects applied###insp_fx_empty", true, 1.25)
			}
		} else if sel_cnt > 1 {
			ui_section_header(ui, fmt.tprintf("insp_ms_%d", panel_id), "SELECTION", fmt.tprintf("%d items", sel_cnt), .Assembly)
		} else {
			ui_section_header(ui, fmt.tprintf("insp_ws_hdr_%d", panel_id), "VECTOR SPACE", "", .Sheet)
			stat_row := ui_make_box(ui, fmt.tprintf("###insp_stats_%d", panel_id), {})
			stat_row.pref_size = {ui_pct(1.0, 0.0), ui_children_sum(1.0)}
			stat_row.child_layout_axis = .X
			stat_row.gap = 4
			ui_push_parent(ui, stat_row)
			{
				make_stat :: proc(ui: ^UI_State, key: string, cnt: int, name: string, icon: UI_Icon, pct: f32) {
					c := ui_card_begin(ui, key)
					c.pref_size[0] = ui_pct(pct, 0.0)
					c.padding = {6, 5}
					c.gap = 2
					top := ui_make_box(ui, fmt.tprintf("%s_t", key), {})
					top.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.25, 1.0)}
					top.child_layout_axis = .X
					top.gap = 4
					ui_push_parent(ui, top)
					_ = ui_icon_box(ui, fmt.tprintf("%s_ic", key), icon, ui_theme_color(ui, .Text_Muted), math.round(ui.font_size * 0.85), math.round(ui.font_size * 0.72))
					vl := ui_make_box(ui, fmt.tprintf("%d###%s_v", cnt, key), {.Draw_Text})
					vl.pref_size = {ui_text_dim(0, 1.0), ui_pct(1.0, 0.0)}
					vl.text_color = ui_theme_color(ui, .Text)
					ui_pop_parent(ui)
					nl := ui_make_box(ui, fmt.tprintf("%s###%s_n", name, key), {.Draw_Text})
					nl.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.15, 1.0)}
					nl.text_color = ui_theme_color(ui, .Text_Muted)
					ui_pop_parent(ui)
				}
				make_stat(ui, fmt.tprintf("###st_sh_%d", panel_id), vector_space_count_kind(&app.vector_space, .Sheet), "Sheets", .Sheet, 0.33)
				make_stat(ui, fmt.tprintf("###st_pt_%d", panel_id), vector_space_count_kind(&app.vector_space, .Part), "Parts", .Flat_Part, 0.34)
				make_stat(ui, fmt.tprintf("###st_lb_%d", panel_id), vector_space_count_kind(&app.vector_space, .Label), "Labels", .Tag, 0.33)
			}
			ui_pop_parent(ui)

			if ui_icon_button(ui, fmt.tprintf("Add Sheet (12x12\")###insp_adds_%d", panel_id), .Plus, true, false, true).clicked {
				app_push_command(app, Cmd_Add_Sheet{size_mm = {DEFAULT_SHEET_MM, DEFAULT_SHEET_MM}})
			}

			if snap != nil {
				ui_divider(ui, fmt.tprintf("###insp_3d_div_%d", panel_id))
				ui_section_header(ui, fmt.tprintf("insp_3d_hdr_%d", panel_id), "3D DESIGN", fmt.tprintf("%d", len(snap.model.bodies)), .Cube)
				_ = ui_card_begin(ui, fmt.tprintf("###insp_3d_card_%d", panel_id))
				insp_kv_row(ui, fmt.tprintf("###insp_3ds_%d", panel_id), "Source", snap.source_label)
				insp_kv_row(ui, fmt.tprintf("###insp_3d_sel_%d", panel_id), "Selected", fmt.tprintf("%d bodies", app_selected_part_count(app)))
				ui_pop_parent(ui)
			}

			ui_divider(ui, fmt.tprintf("###insp_sc_div_%d", panel_id))
			ui_section_header(ui, fmt.tprintf("insp_sc_hdr_%d", panel_id), "SHORTCUTS", "")
			_ = ui_card_begin(ui, fmt.tprintf("###insp_sc_card_%d", panel_id))
			insp_kv_row(ui, fmt.tprintf("###sc_f_%d", panel_id), "Send Flat", "F", ui_theme_color(ui, .Text_Muted))
			insp_kv_row(ui, fmt.tprintf("###sc_sf_%d", panel_id), "Fit Camera", "Shift+F", ui_theme_color(ui, .Text_Muted))
			insp_kv_row(ui, fmt.tprintf("###sc_y_%d", panel_id), "Hide / Show", "Y", ui_theme_color(ui, .Text_Muted))
			insp_kv_row(ui, fmt.tprintf("###sc_v_%d", panel_id), "Visual Mode", "ve / va / vf / vd", ui_theme_color(ui, .Text_Muted))
			insp_kv_row(ui, fmt.tprintf("###sc_g_%d", panel_id), "Move / Rotate", "G / Alt", ui_theme_color(ui, .Text_Muted))
			insp_kv_row(ui, fmt.tprintf("###sc_a_%d", panel_id), "Align / Center", "A / A+E", ui_theme_color(ui, .Text_Muted))
			insp_kv_row(ui, fmt.tprintf("###sc_t_%d", panel_id), "Pattern (1D/2D)", "T", ui_theme_color(ui, .Text_Muted))
			insp_kv_row(ui, fmt.tprintf("###sc_d_%d", panel_id), "Duplicate", "Shift+D", ui_theme_color(ui, .Text_Muted))
			insp_kv_row(ui, fmt.tprintf("###sc_l_%d", panel_id), "Add Label", "L", ui_theme_color(ui, .Text_Muted))
			ui_pop_parent(ui)
		}
		ui_pop_parent(ui)

	case .Diff_Inspector:
		if uninit_or_loading {
			if app_is_loading(app) {
				ui_emit_loading_bar(ui, view_rect)
			}
			return
		}
		sc := ui_make_box(ui, fmt.tprintf("###diff_sc_%d", panel_id), {.Clip, .Scroll_Y, .Allow_Overflow_Y})
		sc.pref_size = {ui_pct(1.0, 0.0), ui_pct(1.0, 0.0)}
		sc.child_layout_axis = .Y
		sc.padding = {math.round(ui.font_size * 0.55), math.round(ui.font_size * 0.45)}
		sc.gap = 6
		_ = ui_signal_from_box(ui, sc)
		ui_push_parent(ui, sc)
		if app.diff.active && len(app.diff.changes) > 0 {
			if app.diff.active_change < 0 || app.diff.active_change >= len(app.diff.changes) {
				app.diff.active_change = 0
			}
			total_c := len(app.diff.changes)
			resolved_c := total_c - app.diff.unresolved_count
			prog := f32(resolved_c) / max(f32(total_c), 1.0)
			anim_prog := ui_anim(ui, fmt.tprintf("ds_prog_%d", panel_id), prog, prog, 18.0)

			// 1. Summary Header + Progress Bar + Diff Mode Strip
			_ = ui_card_begin(ui, fmt.tprintf("###ds_sum_card_%d", panel_id))
			{
				srow := ui_make_box(ui, fmt.tprintf("###ds_srow_%d", panel_id), {})
				srow.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.35, 1.0)}
				srow.child_layout_axis = .X
				srow.gap = 4
				ui_push_parent(ui, srow)
				if app.diff.added_count > 0 {
					_ = ui_badge(ui, fmt.tprintf("+%d###ds_sa_%d", app.diff.added_count, panel_id), ui_theme_color(ui, .Diff_Added_Bg), ui_theme_color(ui, .Diff_Added))
				}
				if app.diff.modified_count > 0 {
					_ = ui_badge(ui, fmt.tprintf("~%d###ds_sm_%d", app.diff.modified_count, panel_id), ui_theme_color(ui, .Diff_Modified_Bg), ui_theme_color(ui, .Diff_Modified))
				}
				if app.diff.removed_count > 0 {
					_ = ui_badge(ui, fmt.tprintf("-%d###ds_sr_%d", app.diff.removed_count, panel_id), ui_theme_color(ui, .Diff_Removed_Bg), ui_theme_color(ui, .Diff_Removed))
				}
				ui_spacer(ui)
				left_txt := (app.diff.unresolved_count == 0) ? "All resolved" : fmt.tprintf("%d left", app.diff.unresolved_count)
				ll := ui_label(ui, fmt.tprintf("%s###ds_left_%d", left_txt, panel_id), false, 1.25)
				ll.text_color = (app.diff.unresolved_count == 0) ? ui_theme_color(ui, .Diff_Added) : ui_theme_color(ui, .Text_Muted)
				ui_pop_parent(ui)

				// Animated progress track
				trk := ui_make_box(ui, fmt.tprintf("###ds_trk_%d", panel_id), {.Draw_Background, .Clip})
				trk.pref_size = {ui_pct(1.0, 0.0), ui_px(3.0, 1.0)}
				trk.bg_color = pack_rgba8(24, 24, 30, 255)
				trk.corner_radius = 1.0
				ui_push_parent(ui, trk)
				fill_w := max(f32(0), math.round(rect_width(trk.rect) * clamp_f32(anim_prog, 0, 1)))
				bar := ui_make_box(ui, fmt.tprintf("###ds_tfill_%d", panel_id), {.Floating_X, .Floating_Y, .Draw_Background})
				bar.fixed_pos = {0, 0}
				bar.pref_size = {ui_px(fill_w, 1.0), ui_px(3.0, 1.0)}
				bar.bg_color = (app.diff.unresolved_count == 0) ? ui_theme_color(ui, .Diff_Added) : ui_theme_color(ui, .Diff_Modified)
				bar.corner_radius = 1.0
				ui_pop_parent(ui)

				// Compact 4-way Diff Display Mode selector inside Diff Solver pane
				mrow := ui_make_box(ui, fmt.tprintf("###ds_mrow_%d", panel_id), {})
				mrow.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.45, 1.0)}
				mrow.child_layout_axis = .X
				mrow.gap = 3
				ui_push_parent(ui, mrow)
				d_modes := [4]Diff_Mode{.Overlay, .New_Only, .Old_Only, .Changes_Only}
				d_lbls := [4]string{"Ovl", "New", "Old", "Chg"}
				for mi in 0 ..< 4 {
					is_dm := app.diff.mode == d_modes[mi]
					mb := ui_make_box(ui, fmt.tprintf("%s###ds_dm_%d_%d", d_lbls[mi], panel_id, mi), {
						.Clickable, .Draw_Background, .Draw_Text, .Draw_Hot_Effects,
					})
					mb.pref_size = {ui_pct(0.25, 0.0), ui_pct(1.0, 0.0)}
					mb.padding = {2, 1}
					mb.bg_color = 0
					mb.hot_bg_color = ui_theme_color(ui, .Button_Hot)
					mb.border_px = 0.0
					mb.text_color = is_dm ? ui_theme_color(ui, .Text) : ui_theme_color(ui, .Text_Muted)
					mb.text_align_center = true
					mb.corner_radius = 2.0
					mb.hover_cursor = .Hand
					if is_dm {
						ui_push_parent(ui, mb)
						ind := ui_make_box(ui, fmt.tprintf("###ds_dm_ind_%d_%d", panel_id, mi), {.Floating_X, .Floating_Y, .Draw_Background})
						ind.fixed_pos = {0, max(f32(0), rect_height(mb.rect) - 1.5)}
						ind.pref_size = {ui_pct(1.0, 0.0), ui_px(1.5, 1.0)}
						ind.bg_color = ui_theme_color(ui, .Border_Focused)
						ui_pop_parent(ui)
					}
					if ui_signal_from_box(ui, mb).clicked {
						app_push_command(app, Cmd_Set_Diff_Mode{mode = d_modes[mi]})
					}
				}
				ui_pop_parent(ui)
			}
			ui_pop_parent(ui)

			// 2. Active Conflict Solver Card (navigator + details + stacked full-width action buttons)
			act_idx := app.diff.active_change
			ach := app.diff.changes[act_idx]
			abadge, abbg, abfg, aicon := app_diff_conflict_visuals(ui, ach)
			adetail, asheet := app_diff_conflict_detail_lines(app, ach)

			_ = ui_card_begin(ui, fmt.tprintf("###ds_act_card_%d", panel_id), pack_rgba8(15, 15, 19, 255), abfg)
			{
				nav := ui_make_box(ui, fmt.tprintf("###ds_nav_%d", panel_id), {})
				nav.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.55, 1.0)}
				nav.child_layout_axis = .X
				nav.gap = 3
				ui_push_parent(ui, nav)
				ps := ui_icon_button(ui, fmt.tprintf("###ds_prev_%d", panel_id), .Arrow_Left, false, false, false)
				ps.box.padding = {4, 2}
				if ps.clicked {
					app_push_command(app, Cmd_Prev_Diff_Change{unresolved_only = false})
				}
				cn := ui_make_box(ui, fmt.tprintf("%d/%d###ds_idx_%d", act_idx + 1, total_c, panel_id), {.Draw_Text})
				cn.pref_size = {ui_text_dim(2, 1.0), ui_pct(1.0, 0.0)}
				cn.text_color = ui_theme_color(ui, .Text_Muted)
				cn.text_align_center = true
				ns := ui_icon_button(ui, fmt.tprintf("###ds_next_%d", panel_id), .Arrow_Right, false, false, false)
				ns.box.padding = {4, 2}
				if ns.clicked {
					app_push_command(app, Cmd_Next_Diff_Change{unresolved_only = false})
				}
				ui_spacer(ui)
				bdg := ui_badge(ui, fmt.tprintf("%s###ds_abdg_%d", abadge, panel_id), abbg, abfg, abfg)
				bdg.padding = {4, 1}
				ui_pop_parent(ui)

				// Part title row with icon
				prow := ui_make_box(ui, fmt.tprintf("###ds_prow_%d", panel_id), {})
				prow.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.45, 1.0)}
				prow.child_layout_axis = .X
				prow.gap = 5
				ui_push_parent(ui, prow)
				_ = ui_icon_box(ui, fmt.tprintf("###ds_pic_%d", panel_id), aicon, abfg, math.round(ui.font_size * 1.05), math.round(ui.font_size * 0.85))
				pl := ui_make_box(ui, fmt.tprintf("%s###ds_pnm_%d", ach.name, panel_id), {.Draw_Text})
				pl.pref_size = {ui_text_dim(0, 0.2), ui_pct(1.0, 0.0)}
				pl.text_color = ui_theme_color(ui, .Text)
				ui_pop_parent(ui)

				if len(adetail) > 0 {
					dl := ui_label(ui, fmt.tprintf("%s###ds_det_%d", adetail, panel_id), true, 1.2)
					dl.text_color = ui_theme_color(ui, .Text_Muted)
				}
				if len(asheet) > 0 {
					sl := ui_label(ui, fmt.tprintf("%s###ds_sht_%d", asheet, panel_id), true, 1.2)
					sl.text_color = pack_rgba8(130, 175, 225, 255)
				}

				app_build_diff_solver_actions(app, act_idx, ach, panel_id)
			}
			ui_pop_parent(ui)

			// 3. Conflict Queue (Unresolved + Resolved)
			if app.diff.unresolved_count > 0 {
				ui_section_header(ui, fmt.tprintf("df_uhdr_%d", panel_id), "CONFLICTS", fmt.tprintf("%d", app.diff.unresolved_count), .Warning)
				match_idx := 0
				for ch, ci in app.diff.changes {
					if ch.resolution != .Pending || !fuzzy_match_ci(ch.name, search_query) { continue }
					is_act := (ci == app.diff.active_change) || (len(search_query) > 0 && match_idx == search_sel_idx)
					match_idx += 1
					badge, bg, fg, cicon := app_diff_conflict_visuals(ui, ch)

					row := ui_make_box(ui, fmt.tprintf("###df_ch_%d_%d", panel_id, ci), {
						.Clickable, .Draw_Background, .Draw_Hot_Effects, .Draw_Active_Effects, .Clip,
					})
					row.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.65, 1.0)}
					row.child_layout_axis = .X
					row.padding = {math.round(ui.font_size * 0.45), 2}
					row.gap = 5
					row.bg_color = is_act ? ui_theme_color(ui, .Selected) : 0
					row.hot_bg_color = ui_theme_color(ui, .Button_Hot)
					row.active_bg_color = ui_theme_color(ui, .Button_Active)
					row.corner_radius = 2.0
					row.hover_cursor = .Hand
					if is_act {
						bar := ui_make_box(ui, fmt.tprintf("###df_bar_%d_%d", panel_id, ci), {.Floating_X, .Floating_Y, .Draw_Background})
						bar.fixed_pos = {0, 2}
						bar.pref_size = {ui_px(2.0, 1.0), ui_px(max(f32(4), rect_height(row.rect) - 4), 1.0)}
						bar.bg_color = fg
					}
					sig := ui_signal_from_box(ui, row)
					ui_push_parent(ui, row)
					_ = ui_icon_box(ui, fmt.tprintf("###df_ic_%d_%d", panel_id, ci), cicon, fg, math.round(ui.font_size * 0.95), math.round(ui.font_size * 0.78))
					nl := ui_make_box(ui, fmt.tprintf("%s###df_nm_%d_%d", ch.name, panel_id, ci), {.Draw_Text})
					nl.pref_size = {ui_text_dim(0, 0.2), ui_pct(1.0, 0.0)}
					nl.text_color = is_act ? ui_theme_color(ui, .Text) : fg
					ui_spacer(ui)
					_ = ui_badge(ui, fmt.tprintf("%s###df_bg_%d_%d", badge, panel_id, ci), bg, fg)
					ui_pop_parent(ui)
					if sig.clicked {
						app_push_command(app, Cmd_Select_Diff_Change{index = ci})
					}
				}
			}

			if resolved_c > 0 {
				ui_section_header(ui, fmt.tprintf("df_rhdr_%d", panel_id), "RESOLVED", fmt.tprintf("%d", resolved_c), .Check)
				for ch, ci in app.diff.changes {
					if ch.resolution == .Pending || !fuzzy_match_ci(ch.name, search_query) { continue }
					is_act := (ci == app.diff.active_change)
					badge, bg, fg, cicon := app_diff_conflict_visuals(ui, ch)
					row := ui_make_box(ui, fmt.tprintf("###df_rch_%d_%d", panel_id, ci), {
						.Clickable, .Draw_Background, .Draw_Hot_Effects, .Clip,
					})
					row.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.55, 1.0)}
					row.child_layout_axis = .X
					row.padding = {math.round(ui.font_size * 0.45), 2}
					row.gap = 5
					row.bg_color = is_act ? ui_theme_color(ui, .Selected) : 0
					row.hot_bg_color = ui_theme_color(ui, .Button_Hot)
					row.corner_radius = 2.0
					row.hover_cursor = .Hand
					sig := ui_signal_from_box(ui, row)
					ui_push_parent(ui, row)
					_ = ui_icon_box(ui, fmt.tprintf("###df_ric_%d_%d", panel_id, ci), cicon, fg, math.round(ui.font_size * 0.90), math.round(ui.font_size * 0.74))
					nl := ui_make_box(ui, fmt.tprintf("%s###df_rnm_%d_%d", ch.name, panel_id, ci), {.Draw_Text})
					nl.pref_size = {ui_text_dim(0, 0.2), ui_pct(1.0, 0.0)}
					nl.text_color = is_act ? ui_theme_color(ui, .Text) : ui_theme_color(ui, .Text_Muted)
					ui_spacer(ui)
					_ = ui_badge(ui, fmt.tprintf("%s###df_rbg_%d_%d", badge, panel_id, ci), bg, fg)
					ui_pop_parent(ui)
					if sig.clicked {
						app_push_command(app, Cmd_Select_Diff_Change{index = ci})
					}
				}
			}

			ui_divider(ui, fmt.tprintf("###ds_ftr_div_%d", panel_id))
			if app.diff.unresolved_count > 0 {
				has_safe := false
				for dch in app.diff.changes {
					if dch.resolution == .Pending &&
					   (dch.conflict == .Geometry_Changed || dch.conflict == .Qty_Changed || dch.conflict == .Removed_Unlaid) {
						has_safe = true
						break
					}
				}
				if has_safe {
					if ui_icon_button(ui, fmt.tprintf("Accept Safe###ds_safe_%d", panel_id), .Check, false, false, true).clicked {
						for dch, dci in app.diff.changes {
							if dch.resolution == .Pending &&
							   (dch.conflict == .Geometry_Changed || dch.conflict == .Qty_Changed || dch.conflict == .Removed_Unlaid) {
								app_push_command(app, Cmd_Resolve_Diff_Accept{change_idx = dci})
							}
						}
					}
				}
			}
			done_accent := (app.diff.unresolved_count == 0)
			if ui_icon_button(ui, fmt.tprintf("%s###ds_done_%d", done_accent ? "Done" : "Accept All", panel_id), .Check, done_accent, false, true).clicked {
				app_push_command(app, Cmd_Accept_Diff{})
			}
		} else {
			_ = ui_card_begin(ui, fmt.tprintf("###df_none_card_%d", panel_id))
			_ = ui_icon_box(ui, fmt.tprintf("###df_none_ic_%d", panel_id), .Check, ui_theme_color(ui, .Text_Muted), math.round(ui.font_size * 1.4), math.round(ui.font_size * 1.1))
			_ = ui_label(ui, "No active changes###df_none", true, 1.35)
			ui_pop_parent(ui)
		}
		ui_pop_parent(ui)

	case .Export_Log:
		sc := ui_make_box(ui, fmt.tprintf("###log_sc_%d", panel_id), {.Clip, .Scroll_Y, .Allow_Overflow_Y})
		sc.pref_size = {ui_pct(1.0, 0.0), ui_pct(1.0, 0.0)}
		sc.child_layout_axis = .Y
		sc.padding = {math.round(ui.font_size * 0.55), math.round(ui.font_size * 0.45)}
		sc.gap = 2
		_ = ui_signal_from_box(ui, sc)
		ui_push_parent(ui, sc)
		match_idx := 0
		for i := app.log_count - 1; i >= 0; i -= 1 {
			e := &app.log_entries[i]
			s := string(e.text[:e.len])
			if fuzzy_match_ci(s, search_query) {
				is_cur := len(search_query) > 0 && match_idx == search_sel_idx
				match_idx += 1
				lbl := ui_label(ui, fmt.tprintf("%s###lg_%d_%d", s, panel_id, i), !is_cur && i != app.log_count - 1, 1.25)
				if is_cur { lbl.text_color = ui_theme_color(ui, .Text_Accent) }
			}
		}
		ui_pop_parent(ui)

	case .Versions:
		sc := ui_make_box(ui, fmt.tprintf("###ver_sc_%d", panel_id), {.Clip, .Scroll_Y, .Allow_Overflow_Y})
		sc.pref_size = {ui_pct(1.0, 0.0), ui_pct(1.0, 0.0)}
		sc.child_layout_axis = .Y
		sc.padding = {math.round(ui.font_size * 0.4), math.round(ui.font_size * 0.35)}
		sc.gap = 4
		_ = ui_signal_from_box(ui, sc)
		ui_push_parent(ui, sc)

		// Summary & quick actions header
		_ = ui_card_begin(ui, fmt.tprintf("###ver_sum_%d", panel_id))
		{
			srow := ui_make_box(ui, fmt.tprintf("###ver_srow_%d", panel_id), {})
			srow.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.35, 1.0)}
			srow.child_layout_axis = .X
			srow.gap = 4
			ui_push_parent(ui, srow)
			_ = ui_badge(ui, fmt.tprintf("%d ver###ver_cnt_%d", len(app.versions.ids), panel_id), pack_rgba8(28, 32, 42, 255), ui_theme_color(ui, .Text))
			act_str := (app.versions.active_id != 0) ? fmt.tprintf("v%d", app.versions.active_id) : "none"
			_ = ui_badge(ui, fmt.tprintf("cur: %s###ver_act_%d", act_str, panel_id), pack_rgba8(24, 42, 34, 255), ui_theme_color(ui, .Diff_Added))
			ui_spacer(ui)
			_ = ui_label(ui, fmt.tprintf("%d vec / %d brep###ver_pools_%d", len(app.vector_space.proj_pool.ids), len(app.brep_blobs), panel_id), true, 1.2)
			ui_pop_parent(ui)

			arow := ui_make_box(ui, fmt.tprintf("###ver_arow_%d", panel_id), {})
			arow.pref_size = {ui_pct(1.0, 0.0), ui_children_sum(1.0)}
			arow.child_layout_axis = .X
			arow.gap = 4
			ui_push_parent(ui, arow)
			b_chk := ui_icon_button(ui, fmt.tprintf("+ Checkpoint###ver_chk_%d", panel_id), .Plus, false, false, false)
			b_chk.box.pref_size[0] = ui_pct(0.55, 0.0)
			if b_chk.clicked {
				app_push_command(app, Cmd_Create_Version{label = "Checkpoint", trigger = .Manual_Checkpoint})
			}
			b_sav := ui_icon_button(ui, fmt.tprintf("Save###ver_sav_%d", panel_id), .Check, true, false, false)
			b_sav.box.pref_size[0] = ui_pct(0.45, 0.0)
			if b_sav.clicked {
				app_push_command(app, Cmd_Save_Project{})
			}
			ui_pop_parent(ui)
		}
		ui_pop_parent(ui)

		if len(app.versions.ids) == 0 {
			_ = ui_card_begin(ui, fmt.tprintf("###ver_empty_%d", panel_id))
			_ = ui_label(ui, "No versions yet. Save (.plyp) or update Fusion model to record versions.###ver_emp_lbl", true, 1.3)
			ui_pop_parent(ui)
		} else {
			vlist := ui_make_box(ui, fmt.tprintf("###ver_list_%d", panel_id), {})
			vlist.pref_size = {ui_pct(1.0, 0.0), ui_children_sum(1.0)}
			vlist.child_layout_axis = .Y
			vlist.gap = 0
			ui_push_parent(ui, vlist)

			match_idx := 0
			for i := len(app.versions.ids) - 1; i >= 0; i -= 1 {
				vid := app.versions.ids[i]
				lbl := str_pool_get(&app.vector_space.str_pool, app.versions.label_str_ids[i])
				if !fuzzy_match_ci(fmt.tprintf("v%d %s", vid, lbl), search_query) { continue }
				row_idx := match_idx
				is_find := len(search_query) > 0 && match_idx == search_sel_idx
				match_idx += 1
				is_cur := (vid == app.versions.active_id)

				trig_lbl := "CHK"
				trig_fg := ui_theme_color(ui, .Text_Muted)
				switch app.versions.triggers[i] {
				case .Manual_Save:
					trig_lbl = "SAVE"
					trig_fg = ui_theme_color(ui, .Diff_Added)
				case .Pre_Fusion_Update:
					trig_lbl = "PRE"
					trig_fg = ui_theme_color(ui, .Diff_Modified)
				case .Manual_Checkpoint:
				}

				row := ui_make_box(ui, fmt.tprintf("###ver_row_%d_%d", panel_id, vid), {.Draw_Background, .Clip})
				row.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.75, 1.0)}
				row.child_layout_axis = .X
				row.padding = {6, 1}
				row.gap = 5
				row.corner_radius = 2.0
				row_hovered := rect_contains(row.rect, ui.input.mouse_pos)
				if is_cur {
					row.bg_color = ui_theme_color(ui, .Selected)
				} else if is_find {
					row.bg_color = pack_rgba8(28, 34, 46, 255)
				} else if row_hovered {
					row.bg_color = pack_rgba8(26, 26, 31, 255)
				} else {
					row.bg_color = ((row_idx & 1) == 1) ? pack_rgba8(19, 19, 23, 255) : pack_rgba8(13, 13, 15, 255)
				}

				if is_cur {
					bar := ui_make_box(ui, fmt.tprintf("###ver_bar_%d_%d", panel_id, vid), {.Floating_X, .Floating_Y, .Draw_Background})
					bar.fixed_pos = {0, 2}
					bar.pref_size = {ui_px(2.0, 1.0), ui_px(max(f32(4), rect_height(row.rect) - 4), 1.0)}
					bar.bg_color = ui_theme_color(ui, .Border_Focused)
				}

				ui_push_parent(ui, row)
				{
					id_box := ui_make_box(ui, fmt.tprintf("v%d###ver_id_%d_%d", vid, panel_id, vid), {.Draw_Text})
					id_box.pref_size = {ui_text_dim(0, 1.0), ui_pct(1.0, 0.0)}
					id_box.text_color = is_cur ? ui_theme_color(ui, .Diff_Added) : ui_theme_color(ui, .Text)

					tr_box := ui_make_box(ui, fmt.tprintf("%s###ver_tr_%d_%d", trig_lbl, panel_id, vid), {.Draw_Text})
					tr_box.pref_size = {ui_text_dim(0, 1.0), ui_pct(1.0, 0.0)}
					tr_box.text_color = trig_fg

					icnt := app.versions.item_counts[i]
					desc := (len(lbl) > 0) ? fmt.tprintf("%s (%d)", lbl, icnt) : fmt.tprintf("%d items", icnt)
					nm_box := ui_make_box(ui, fmt.tprintf("%s###ver_nm_%d_%d", desc, panel_id, vid), {.Draw_Text, .Clip})
					nm_box.pref_size = {ui_fill(), ui_pct(1.0, 0.0)}
					nm_box.text_color = is_cur ? ui_theme_color(ui, .Text) : ui_theme_color(ui, .Text_Muted)

					b_res := ui_mini_icon_button(ui, fmt.tprintf("###ver_rs_%d_%d", panel_id, vid), .Checkout, is_cur ? ui_theme_color(ui, .Diff_Added) : ui_theme_color(ui, .Text_Muted), false)
					if b_res.hovering && !is_cur {
						b_res.box.text_color = ui_theme_color(ui, .Text)
					}
					if b_res.clicked {
						app_push_command(app, Cmd_Restore_Version{version_id = vid})
					}

					b_del := ui_mini_icon_button(ui, fmt.tprintf("###ver_dl_%d_%d", panel_id, vid), .Trash, ui_theme_color(ui, .Text_Muted), true)
					if b_del.clicked {
						app_push_command(app, Cmd_Delete_Version{version_id = vid})
					}
				}
				ui_pop_parent(ui)
			}
			ui_pop_parent(ui)
		}
		ui_pop_parent(ui)
	}
}

// --- Reusable Mini-Icon Helpers (Zoom Rect/Double-Rect & Image-1 Split Docking Icons) ---

ui_emit_mini_rect_icon :: proc(ui: ^UI_State, key: string, pos, size: Vec2, border_col: u32, fill_col: u32 = 0) {
	b := ui_make_box(ui, key, {.Floating_X, .Floating_Y, .Draw_Background, .Draw_Border})
	b.fixed_pos = {math.round(pos.x), math.round(pos.y)}
	b.pref_size = {ui_px(math.round(size.x), 1.0), ui_px(math.round(size.y), 1.0)}
	b.bg_color = fill_col
	b.border_color = border_col
	b.border_px = 1.0
	b.corner_radius = 0
}

// Draws a compact RAD-Debugger-style split/dock icon box (reused by tab drag-docking AND keyboard pane insert)
app_build_dock_icon_site :: proc(
	app: ^App_State,
	key: string,
	pos: Vec2,
	size: Vec2,
	axis_hint: int, // 0 = center tab-group, 1 = vertical split (top/bot), 2 = horizontal split (left/right)
	highlight_half: int, // 0 = full, -1 = min half, +1 = max half
	preview: Rect,
	hint: string = "",
) -> (dropped: bool) {
	ui := &app.ui
	flags := UI_Box_Flags{.Floating_X, .Floating_Y, .Drop_Site, .Draw_Background, .Draw_Border}
	if len(hint) > 0 { flags |= {.Clickable} }
	box := ui_make_box(ui, key, flags)
	box.fixed_pos = {math.round(pos.x), math.round(pos.y)}
	box.pref_size = {ui_px(math.round(size.x), 1.0), ui_px(math.round(size.y), 1.0)}
	box.bg_color = pack_rgba8(14, 14, 16, 232)
	box.border_color = pack_rgba8(64, 64, 72, 255)
	box.border_px = 1.0
	box.corner_radius = 2.0
	if len(hint) > 0 { box.hover_cursor = .Hand }
	sig := ui_signal_from_box(ui, box)

	if sig.hovering {
		box.border_color = ui_theme_color(ui, .Border_Focused)
		box.bg_color = pack_rgba8(32, 32, 38, 245)
		ui.drag_tab.has_preview = true
		ui.drag_tab.preview_rect = preview
		if (len(hint) > 0 && sig.clicked) || (len(hint) == 0 && ui.input.mouse_left_up) {
			dropped = true
		}
	}

	// Draw inner geometric diagram rects matching Image 1 (bold & legible)
	ui_push_parent(ui, box)
	pad := f32(6.0)
	iw := max(f32(8), size.x - pad * 2)
	ih := max(f32(8), size.y - pad * 2)
	hi_col := sig.hovering ? ui_theme_color(ui, .Border_Focused) : pack_rgba8(152, 152, 166, 255)
	lo_col := pack_rgba8(64, 64, 74, 255)
	hi_fill := sig.hovering ? pack_rgba8(245, 245, 252, 68) : pack_rgba8(240, 240, 248, 22)

	if axis_hint == 0 {
		ui_emit_mini_rect_icon(ui, fmt.tprintf("%s_c", key), {pad, pad}, {iw, ih}, hi_col, hi_fill)
	} else if axis_hint == 1 {
		hh := math.floor((ih - 3.0) * 0.5)
		c0 := (highlight_half <= 0) ? hi_col : lo_col
		c1 := (highlight_half >= 0) ? hi_col : lo_col
		f0 := (highlight_half < 0) ? hi_fill : 0
		f1 := (highlight_half > 0) ? hi_fill : 0
		ui_emit_mini_rect_icon(ui, fmt.tprintf("%s_t", key), {pad, pad}, {iw, hh}, c0, f0)
		ui_emit_mini_rect_icon(ui, fmt.tprintf("%s_b", key), {pad, pad + hh + 3.0}, {iw, hh}, c1, f1)
	} else {
		hw := math.floor((iw - 3.0) * 0.5)
		c0 := (highlight_half <= 0) ? hi_col : lo_col
		c1 := (highlight_half >= 0) ? hi_col : lo_col
		f0 := (highlight_half < 0) ? hi_fill : 0
		f1 := (highlight_half > 0) ? hi_fill : 0
		ui_emit_mini_rect_icon(ui, fmt.tprintf("%s_l", key), {pad, pad}, {hw, ih}, c0, f0)
		ui_emit_mini_rect_icon(ui, fmt.tprintf("%s_r", key), {pad + hw + 3.0, pad}, {hw, ih}, c1, f1)
	}

	if len(hint) > 0 {
		hl := ui_make_box(ui, fmt.tprintf("%s###%s_hl", hint, key), {.Floating_X, .Floating_Y, .Draw_Text})
		hl.fixed_pos = {0, 0}
		hl.pref_size = {ui_px(math.round(size.x), 1.0), ui_px(math.round(size.y), 1.0)}
		hl.text_color = sig.hovering ? ui_theme_color(ui, .Border_Focused) : ui_theme_color(ui, .Text)
		hl.text_align_center = true
	}
	ui_pop_parent(ui)
	return dropped
}

// --- Tiled Panel Tree UI (Image-1 Docking, Borderless Tabs, Single/Double Rect Zoom, Ctrl+F Search) ---

app_build_panel_splitters_and_boundaries :: proc(app: ^App_State, root_id, panel_id: u32, content_rect: Rect) {
	pt := &app.panels
	ui := &app.ui
	if !panel_is_valid(pt, panel_id) || panel_is_leaf(pt, panel_id) { return }

	n := &pt.nodes[panel_id]
	panel_rect := (panel_id == root_id) ? content_rect : panel_target_rect(pt, content_rect, root_id, panel_id)
	hit_half := max(f32(4.0), math.round(ui.font_size / 3.0))

	for cid := n.first; cid != PANEL_NULL && pt.nodes[cid].next != PANEL_NULL; cid = pt.nodes[cid].next {
		min_child := cid
		max_child := pt.nodes[cid].next
		r_min := panel_target_rect_child(pt, panel_rect, panel_id, min_child)
		r_max := panel_target_rect_child(pt, panel_rect, panel_id, max_child)

		b_rect: Rect
		if n.split_axis == .X {
			b_rect = Rect{r_min.x1 - hit_half, panel_rect.y0, r_max.x0 + hit_half, panel_rect.y1}
		} else {
			b_rect = Rect{panel_rect.x0, r_min.y1 - hit_half, panel_rect.x1, r_max.y0 + hit_half}
		}

		// Draggable splitter handle
		ui_set_next_cursor(ui, (n.split_axis == .X) ? .Size_WE : .Size_NS)
		sbox := ui_make_box(ui, fmt.tprintf("###split_%d_%d", min_child, max_child), {.Floating_X, .Floating_Y, .Clickable})
		sbox.fixed_pos = {b_rect.x0 - content_rect.x0, b_rect.y0 - content_rect.y0}
		sbox.pref_size = {ui_px(rect_width(b_rect), 1.0), ui_px(rect_height(b_rect), 1.0)}
		sig := ui_signal_from_box(ui, sbox)

		line := ui_make_box(ui, fmt.tprintf("###split_ln_%d_%d", min_child, max_child), {.Floating_X, .Floating_Y, .Draw_Background})
		if n.split_axis == .X {
			lx := math.round((r_min.x1 + r_max.x0) * 0.5) - content_rect.x0
			line.fixed_pos = {lx, panel_rect.y0 - content_rect.y0}
			line.pref_size = {ui_px(1.0, 1.0), ui_px(rect_height(panel_rect), 1.0)}
		} else {
			ly := math.round((r_min.y1 + r_max.y0) * 0.5) - content_rect.y0
			line.fixed_pos = {panel_rect.x0 - content_rect.x0, ly}
			line.pref_size = {ui_px(rect_width(panel_rect), 1.0), ui_px(1.0, 1.0)}
		}
		line.bg_color = (sig.hovering || sig.dragging) ? ui_theme_color(ui, .Border) : pack_rgba8(22, 22, 26, 255)

		if sig.double_clicked {
			comb := pt.nodes[min_child].pct_of_parent + pt.nodes[max_child].pct_of_parent
			app_push_command(app, Cmd_Resize_Split{min_child = min_child, max_child = max_child, min_pct = comb * 0.5, max_pct = comb * 0.5})
		} else if sig.pressed {
			ui.drag_store[0] = pt.nodes[min_child].pct_of_parent
			ui.drag_store[1] = pt.nodes[max_child].pct_of_parent
		} else if sig.dragging {
			total_px := (n.split_axis == .X) ? rect_width(panel_rect) : rect_height(panel_rect)
			if total_px > 100.0 {
				delta_px := (n.split_axis == .X) ? sig.drag_delta.x : sig.drag_delta.y
				comb := ui.drag_store[0] + ui.drag_store[1]
				new_min := max(f32(50.0), ui.drag_store[0] * total_px + delta_px) / total_px
				new_max := comb - new_min
				if new_max * total_px < 50.0 {
					new_max = 50.0 / total_px
					new_min = comb - new_max
				}
				app_push_command(app, Cmd_Resize_Split{min_child = min_child, max_child = max_child, min_pct = new_min, max_pct = new_max})
			}
		}

		// Much larger Image-1 "insert in between panes" boundary drop icons when dragging a tab
		if ui.drag_tab.active {
			ui_push_parent(ui, ui.floating_root)
			bc := rect_center(b_rect)
			if n.split_axis == .X {
				sz := Vec2{36, 68}
				pw := min(f32(220), rect_width(panel_rect) * 0.28)
				pv := Rect{bc.x - pw * 0.5, panel_rect.y0, bc.x + pw * 0.5, panel_rect.y1}
				if app_build_dock_icon_site(app, fmt.tprintf("###bd_%d_%d", min_child, max_child), bc - sz * 0.5, sz, 2, 0, pv) {
					app_push_command(app, Cmd_Dock_Tab_Split{src_panel = ui.drag_tab.src_panel, src_tab = ui.drag_tab.src_tab_idx, dst_panel = min_child, dir = .Right})
					ui.drag_tab.active = false
				}
			} else {
				sz := Vec2{68, 36}
				ph := min(f32(180), rect_height(panel_rect) * 0.28)
				pv := Rect{panel_rect.x0, bc.y - ph * 0.5, panel_rect.x1, bc.y + ph * 0.5}
				if app_build_dock_icon_site(app, fmt.tprintf("###bd_%d_%d", min_child, max_child), bc - sz * 0.5, sz, 1, 0, pv) {
					app_push_command(app, Cmd_Dock_Tab_Split{src_panel = ui.drag_tab.src_panel, src_tab = ui.drag_tab.src_tab_idx, dst_panel = min_child, dir = .Down})
					ui.drag_tab.active = false
				}
			}
			ui_pop_parent(ui)
		}
	}

	for cid := n.first; cid != PANEL_NULL; cid = pt.nodes[cid].next {
		app_build_panel_splitters_and_boundaries(app, root_id, cid, content_rect)
	}
}

app_build_panel_tree_ui :: proc(app: ^App_State, content_box: ^UI_Box, vec2d_list: ^Vector_2D_Draw_List) {
	ui := &app.ui
	pt := &app.panels
	content_rect := content_box.rect
	if rect_width(content_rect) < 8 || rect_height(content_rect) < 8 {
		content_rect = Rect{0, ui.titlebar_h, ui.input.viewport_w, ui.input.viewport_h - math.round(ui.font_size * 1.65)}
	}
	ui.content_rect = content_rect

	active_root := (pt.zoom_root != PANEL_NULL && panel_is_valid(pt, pt.zoom_root)) ? pt.zoom_root : pt.root
	overlay_open := app.palette.kind != .None || app.kb_insert.active || app.flat_prompt.active || (app.diff.relink_active && !app.diff.relink_pick_3d)

	ui_push_parent(ui, content_box)
	defer ui_pop_parent(ui)

	// Pass 1: Non-leaf splitter handles + Image-1 between-pane boundary drop sites
	app_build_panel_splitters_and_boundaries(app, active_root, active_root, content_rect)

	// Pass 2: Leaf panels
	leaves := make([dynamic]u32, 0, 16, context.temp_allocator)
	panel_collect_leaves_recursive(pt, active_root, &leaves)

	cw := max(f32(1), rect_width(content_rect))
	ch := max(f32(1), rect_height(content_rect))
	gutter := f32(0)
	tab_bar_h := math.round(ui.font_size * 1.9)
	search_bar_h := math.round(ui.font_size * 1.85)

	for pid in leaves {
		n := &pt.nodes[pid]
		target_px := panel_target_rect(pt, content_rect, active_root, pid)

		tx0 := (target_px.x0 - content_rect.x0) / cw
		ty0 := (target_px.y0 - content_rect.y0) / ch
		tx1 := (target_px.x1 - content_rect.x0) / cw
		ty1 := (target_px.y1 - content_rect.y0) / ch

		ax0 := ui_anim(ui, fmt.tprintf("p_%d_x0", pid), tx0, tx0, 22.0)
		ay0 := ui_anim(ui, fmt.tprintf("p_%d_y0", pid), ty0, ty0, 22.0)
		ax1 := ui_anim(ui, fmt.tprintf("p_%d_x1", pid), tx1, tx1, 22.0)
		ay1 := ui_anim(ui, fmt.tprintf("p_%d_y1", pid), ty1, ty1, 22.0)

		panel_rect := rect_round(rect_pad(Rect{
			content_rect.x0 + ax0 * cw,
			content_rect.y0 + ay0 * ch,
			content_rect.x0 + ax1 * cw,
			content_rect.y0 + ay1 * ch,
		}, -gutter))

		if rect_width(panel_rect) < 24 || rect_height(panel_rect) < 24 { continue }

		is_focused := !overlay_open && pt.focused == pid
		if !overlay_open && (ui.input.mouse_left_dn || ui.input.mouse_right_dn || ui.input.mouse_middle_dn) &&
			rect_contains(panel_rect, ui.input.mouse_pos) && pt.focused != pid {
			app_push_command(app, Cmd_Focus_Panel{panel_id = pid})
		}

		ui_push_focus_active(ui, is_focused ? .On : .Off)
		defer ui_pop_focus_active(ui)

		active_kind := (n.tab_count > 0 && n.selected_tab >= 0 && n.selected_tab < n.tab_count) ? n.tabs[n.selected_tab].kind : View_Kind.Design_Space
		is_viewport_view := (active_kind == .Design_Space || active_kind == .Vector_Space)

		pbox_flags := UI_Box_Flags{.Floating_X, .Floating_Y, .Clip}
		pbox := ui_make_box(ui, fmt.tprintf("###panel_leaf_%d", pid), pbox_flags)
		pbox.fixed_pos = {panel_rect.x0 - content_rect.x0, panel_rect.y0 - content_rect.y0}
		pbox.pref_size = {ui_px(rect_width(panel_rect), 1.0), ui_px(rect_height(panel_rect), 1.0)}
		pbox.padding = {0, 0}
		pbox.child_layout_axis = .Y
		pbox.border_px = 0.0

		extra_top := n.search_open ? search_bar_h : 0
		view_rect := Rect{
			panel_rect.x0,
			(n.tab_side == .Top) ? (panel_rect.y0 + tab_bar_h + extra_top) : (panel_rect.y0 + extra_top),
			panel_rect.x1,
			(n.tab_side == .Top) ? panel_rect.y1 : (panel_rect.y1 - tab_bar_h),
		}

		build_tab_bar :: proc(app: ^App_State, pid: u32, n: ^Panel_Node, tab_bar_h: f32, is_focused: bool, is_viewport: bool) {
			_ = is_viewport
			ui := &app.ui
			// Strictly borderless tab bar: no background fill, no container border
			tbar := ui_make_box(ui, fmt.tprintf("###tbar_%d", pid), {.Clip})
			tbar.pref_size = {ui_pct(1.0, 0.0), ui_px(tab_bar_h, 1.0)}
			tbar.child_layout_axis = .X
			tbar.padding = {math.round(ui.font_size * 0.45), math.round(ui.font_size * 0.15)}
			tbar.gap = math.round(ui.font_size * 0.65)

			ui_push_parent(ui, tbar)
			can_close := n.tab_count > 1 || panel_leaf_count(&app.panels) > 1
			active_tab_btn: ^UI_Box = nil
			for ti in 0 ..< n.tab_count {
				tab := n.tabs[ti]
				is_sel := ti == n.selected_tab
				title := view_kind_title(tab.kind)
				if tab.kind == .Diff_Inspector && app.diff.active && app.diff.unresolved_count > 0 {
					title = fmt.tprintf("%s (%d)", title, app.diff.unresolved_count)
				}

				// Zero visual containers for tabs; combined inline tab name + close cross
				tab_lbl := can_close ? fmt.tprintf("%s  x###tab_%d_%d", title, pid, tab.view_id) : fmt.tprintf("%s###tab_%d_%d", title, pid, tab.view_id)
				tbtn := ui_make_box(ui, tab_lbl, {.Clickable, .Drop_Site, .Draw_Text})
				tbtn.padding = {math.round(ui.font_size * 0.2), math.round(ui.font_size * 0.15)}
				tbtn.pref_size = {ui_text_dim(0, 1.0), ui_pct(1.0, 0.0)}
				tbtn.text_color = is_sel ? (is_focused ? ui_theme_color(ui, .Text_Accent) : ui_theme_color(ui, .Text)) : ui_theme_color(ui, .Text_Muted)
				if tab.kind == .Diff_Inspector && app.diff.active && app.diff.unresolved_count > 0 && !is_sel {
					tbtn.text_color = ui_theme_color(ui, .Diff_Modified)
				}
				tbtn.hover_cursor = .Hand

				tsig := ui_signal_from_box(ui, tbtn)
				if tsig.hovering && !is_sel {
					tbtn.text_color = ui_theme_color(ui, .Text)
				}
				if is_sel {
					active_tab_btn = tbtn
				}

				if tsig.clicked {
					// Check if click landed on the trailing inline 'x' region
					x_zone := ui.font_size * 1.15
					if can_close && ui.input.mouse_pos.x >= tbtn.rect.x1 - x_zone {
						app_push_command(app, Cmd_Close_Tab{panel_id = pid, tab_idx = ti})
					} else {
						app_push_command(app, Cmd_Select_Tab{panel_id = pid, tab_idx = ti})
					}
				} else if tsig.middle_clicked && can_close {
					app_push_command(app, Cmd_Close_Tab{panel_id = pid, tab_idx = ti})
				} else if tsig.dragging && (math.abs(tsig.drag_delta.x) > 8 || math.abs(tsig.drag_delta.y) > 8) && !ui.drag_tab.active {
					ui.drag_tab = UI_Drag_Tab_State{
						active      = true,
						src_panel   = pid,
						src_tab_idx = ti,
						view_id     = tab.view_id,
						kind        = tab.kind,
						start_pos   = ui.input.mouse_pos,
					}
				}

				if ui.drag_tab.active && tsig.hovering {
					no_op := ui.drag_tab.src_panel == pid && ui.drag_tab.src_tab_idx == ti
					if !no_op {
						ui.drag_tab.has_preview = true
						ui.drag_tab.preview_rect = tbtn.rect
						if ui.input.mouse_left_up {
							app_push_command(app, Cmd_Move_Tab{src_panel = ui.drag_tab.src_panel, src_tab = ui.drag_tab.src_tab_idx, dst_panel = pid, dst_idx = ti})
							ui.drag_tab.active = false
						}
					}
				}
			}

			// Smoothly sliding active tab underline (no visual box around tabs!)
			if active_tab_btn != nil && rect_width(tbar.rect) > 1 {
				tx := active_tab_btn.rect.x0 - tbar.rect.x0
				tw := max(f32(1), rect_width(active_tab_btn.rect))
				ul_x := ui_anim(ui, fmt.tprintf("tul_x_%d", pid), tx, tx, 24.0)
				ul_w := ui_anim(ui, fmt.tprintf("tul_w_%d", pid), tw, tw, 24.0)
				ul := ui_make_box(ui, fmt.tprintf("###tab_ul_%d", pid), {.Floating_X, .Floating_Y, .Draw_Background})
				ul.fixed_pos = {math.round(ul_x), tab_bar_h - 2.0}
				ul.pref_size = {ui_px(math.round(ul_w), 1.0), ui_px(1.5, 1.0)}
				ul.bg_color = is_focused ? ui_theme_color(ui, .Border_Focused) : ui_theme_color(ui, .Text_Muted)
			}

			// Borderless '+' button directly after the last tab -> opens unified Palette in Add_Tab mode
			plus := ui_make_box(ui, fmt.tprintf("+###tadd_%d", pid), {.Clickable, .Draw_Text})
			plus.pref_size = {ui_em(ui, 1.35, 1.0), ui_pct(1.0, 0.0)}
			plus.text_color = ui_theme_color(ui, .Text_Muted)
			plus.text_align_center = true
			plus.hover_cursor = .Hand
			psig := ui_signal_from_box(ui, plus)
			if psig.hovering { plus.text_color = ui_theme_color(ui, .Text) }
			if psig.clicked {
				app_push_command(app, Cmd_Open_Palette{kind = .Add_Tab, target_panel = pid})
			}

			// Spacer (also acts as tab-bar append drop zone)
			sp := ui_spacer(ui)
			sp.flags |= {.Drop_Site}
			if ui.drag_tab.active && rect_contains(sp.rect, ui.input.mouse_pos) && ui.drag_tab.src_panel != pid {
				ui.drag_tab.has_preview = true
				ui.drag_tab.preview_rect = tbar.rect
				if ui.input.mouse_left_up {
					app_push_command(app, Cmd_Move_Tab{src_panel = ui.drag_tab.src_panel, src_tab = ui.drag_tab.src_tab_idx, dst_panel = pid, dst_idx = n.tab_count})
					ui.drag_tab.active = false
				}
			}

			// Borderless Zoom button: small single rectangle (or double overlapping rectangle when zoomed)
			zbtn := ui_make_box(ui, fmt.tprintf("###tzoom_%d", pid), {.Clickable})
			zbtn.pref_size = {ui_em(ui, 1.6, 1.0), ui_pct(1.0, 0.0)}
			zbtn.hover_cursor = .Hand
			zsig := ui_signal_from_box(ui, zbtn)
			is_zoomed := app.panels.zoom_root == pid
			zcol := (is_zoomed || zsig.hovering) ? ui_theme_color(ui, .Text) : ui_theme_color(ui, .Text_Muted)
			zcut := ui_theme_color(ui, .Root)

			ui_push_parent(ui, zbtn)
			rw := math.round(ui.font_size * 0.65)
			rh := math.round(ui.font_size * 0.52)
			cx := math.round((rect_width(zbtn.rect) - rw) * 0.5)
			cy := math.round((rect_height(zbtn.rect) - rh) * 0.5)
			if is_zoomed {
				ui_emit_mini_rect_icon(ui, fmt.tprintf("###zr1_%d", pid), {cx + 2, cy - 2}, {rw, rh}, zcol)
				ui_emit_mini_rect_icon(ui, fmt.tprintf("###zr2_%d", pid), {cx - 2, cy + 2}, {rw, rh}, zcol, zcut)
			} else {
				ui_emit_mini_rect_icon(ui, fmt.tprintf("###zr0_%d", pid), {cx, cy}, {rw, rh}, zcol)
			}
			ui_pop_parent(ui)

			if zsig.clicked {
				app_push_command(app, Cmd_Toggle_Zoom_Panel{panel_id = pid})
			}

			ui_pop_parent(ui)
		}

		ui_push_parent(ui, pbox)
		if n.tab_side == .Top {
			build_tab_bar(app, pid, n, tab_bar_h, is_focused, is_viewport_view)
		}

		// Per-pane Ctrl+F search bar (reuses unified ui_text_input_box widget)
		if n.search_open {
			sq := ui_text_input_str(&n.search_input)
			vk := (n.tab_count > 0) ? n.tabs[n.selected_tab].kind : View_Kind.Design_Space
			mcnt := app_pane_search_match_count(app, vk, sq)
			if mcnt > 0 && n.search_sel_idx >= mcnt { n.search_sel_idx = 0 }
			placeholder := fmt.tprintf("Find in %s... (Up/Down to step, Esc to close)", view_kind_title(vk))
			suffix := (len(sq) > 0) ? fmt.tprintf("[%d/%d]", (mcnt > 0 ? n.search_sel_idx + 1 : 0), mcnt) : ""
			_ = ui_text_input_box(ui, fmt.tprintf("psearch_%d", pid), &n.search_input, "Find: ", placeholder, suffix, is_focused, ui_px(search_bar_h, 1.0), 0.0)
		}

		vbody := ui_make_box(ui, fmt.tprintf("###vbody_%d", pid), {.Clip})
		vbody.pref_size = {ui_pct(1.0, 0.0), ui_fill()}
		vbody.child_layout_axis = .Y
		ui_push_parent(ui, vbody)
		if n.tab_count > 0 && n.selected_tab >= 0 && n.selected_tab < n.tab_count {
			sq := n.search_open ? ui_text_input_str(&n.search_input) : ""
			app_build_view_contents(app, n.tabs[n.selected_tab].kind, pid, view_rect, sq, n.search_sel_idx, vec2d_list)
		}
		ui_pop_parent(ui)

		if n.tab_side == .Bottom {
			build_tab_bar(app, pid, n, tab_bar_h, is_focused, is_viewport_view)
		}
		ui_pop_parent(ui)

		// Image 1: Much bigger in-pane docking cluster (ONLY appears when cursor is inside this pane!)
		if ui.drag_tab.active && rect_contains(panel_rect, ui.input.mouse_pos) {
			same_single := (pid == ui.drag_tab.src_panel && n.tab_count <= 1)
			if !same_single {
				ui_push_parent(ui, ui.floating_root)
				pc := rect_center(panel_rect)
				sz := Vec2{56, 56}
				gap := f32(6.0)
				cx := (panel_rect.x0 + panel_rect.x1) * 0.5
				cy := (panel_rect.y0 + panel_rect.y1) * 0.5

				if app_build_dock_icon_site(app, fmt.tprintf("###in_u_%d", pid), {pc.x - sz.x * 0.5, pc.y - sz.y * 1.5 - gap}, sz, 1, -1, {panel_rect.x0, panel_rect.y0, panel_rect.x1, cy}) {
					app_push_command(app, Cmd_Dock_Tab_Split{src_panel = ui.drag_tab.src_panel, src_tab = ui.drag_tab.src_tab_idx, dst_panel = pid, dir = .Up})
					ui.drag_tab.active = false
				}
				if pid != ui.drag_tab.src_panel {
					if app_build_dock_icon_site(app, fmt.tprintf("###in_c_%d", pid), {pc.x - sz.x * 0.5, pc.y - sz.y * 0.5}, sz, 0, 0, panel_rect) {
						app_push_command(app, Cmd_Move_Tab{src_panel = ui.drag_tab.src_panel, src_tab = ui.drag_tab.src_tab_idx, dst_panel = pid, dst_idx = n.tab_count})
						ui.drag_tab.active = false
					}
				}
				if app_build_dock_icon_site(app, fmt.tprintf("###in_d_%d", pid), {pc.x - sz.x * 0.5, pc.y + sz.y * 0.5 + gap}, sz, 1, +1, {panel_rect.x0, cy, panel_rect.x1, panel_rect.y1}) {
					app_push_command(app, Cmd_Dock_Tab_Split{src_panel = ui.drag_tab.src_panel, src_tab = ui.drag_tab.src_tab_idx, dst_panel = pid, dir = .Down})
					ui.drag_tab.active = false
				}
				if app_build_dock_icon_site(app, fmt.tprintf("###in_l_%d", pid), {pc.x - sz.x * 1.5 - gap, pc.y - sz.y * 0.5}, sz, 2, -1, {panel_rect.x0, panel_rect.y0, cx, panel_rect.y1}) {
					app_push_command(app, Cmd_Dock_Tab_Split{src_panel = ui.drag_tab.src_panel, src_tab = ui.drag_tab.src_tab_idx, dst_panel = pid, dir = .Left})
					ui.drag_tab.active = false
				}
				if app_build_dock_icon_site(app, fmt.tprintf("###in_r_%d", pid), {pc.x + sz.x * 0.5 + gap, pc.y - sz.y * 0.5}, sz, 2, +1, {cx, panel_rect.y0, panel_rect.x1, panel_rect.y1}) {
					app_push_command(app, Cmd_Dock_Tab_Split{src_panel = ui.drag_tab.src_panel, src_tab = ui.drag_tab.src_tab_idx, dst_panel = pid, dir = .Right})
					ui.drag_tab.active = false
				}
				ui_pop_parent(ui)
			}
		}

		// Keyboard pane insertion mode overlay (reuses Image-1 docking icon sites with h/j/k/l hints!)
		if app.kb_insert.active && pid == app.kb_insert.target_panel {
			ui_push_parent(ui, ui.floating_root)
			pc := rect_center(panel_rect)
			sz := Vec2{56, 56}
			gap := f32(6.0)
			cx := (panel_rect.x0 + panel_rect.x1) * 0.5
			cy := (panel_rect.y0 + panel_rect.y1) * 0.5
			vk := app.kb_insert.view_kind

			if app_build_dock_icon_site(app, fmt.tprintf("###kbi_u_%d", pid), {pc.x - sz.x * 0.5, pc.y - sz.y * 1.5 - gap}, sz, 1, -1, {panel_rect.x0, panel_rect.y0, panel_rect.x1, cy}, "k") {
				app_push_command(app, Cmd_Split_Panel{panel_id = pid, dir = .Up, view_kind = vk})
				app.kb_insert.active = false
			}
			if app_build_dock_icon_site(app, fmt.tprintf("###kbi_c_%d", pid), {pc.x - sz.x * 0.5, pc.y - sz.y * 0.5}, sz, 0, 0, panel_rect, "Tab") {
				app_push_command(app, Cmd_Open_View{panel_id = pid, view_kind = vk})
				app.kb_insert.active = false
			}
			if app_build_dock_icon_site(app, fmt.tprintf("###kbi_d_%d", pid), {pc.x - sz.x * 0.5, pc.y + sz.y * 0.5 + gap}, sz, 1, +1, {panel_rect.x0, cy, panel_rect.x1, panel_rect.y1}, "j") {
				app_push_command(app, Cmd_Split_Panel{panel_id = pid, dir = .Down, view_kind = vk})
				app.kb_insert.active = false
			}
			if app_build_dock_icon_site(app, fmt.tprintf("###kbi_l_%d", pid), {pc.x - sz.x * 1.5 - gap, pc.y - sz.y * 0.5}, sz, 2, -1, {panel_rect.x0, panel_rect.y0, cx, panel_rect.y1}, "h") {
				app_push_command(app, Cmd_Split_Panel{panel_id = pid, dir = .Left, view_kind = vk})
				app.kb_insert.active = false
			}
			if app_build_dock_icon_site(app, fmt.tprintf("###kbi_r_%d", pid), {pc.x + sz.x * 0.5 + gap, pc.y - sz.y * 0.5}, sz, 2, +1, {cx, panel_rect.y0, panel_rect.x1, panel_rect.y1}, "l") {
				app_push_command(app, Cmd_Split_Panel{panel_id = pid, dir = .Right, view_kind = vk})
				app.kb_insert.active = false
			}
			ui_pop_parent(ui)
		}
	}

	// Outer root boundary split sites when dragging a tab
	if ui.drag_tab.active {
		ui_push_parent(ui, ui.floating_root)
		rc := rect_center(content_rect)
		ew := min(f32(240), cw * 0.25)
		eh := min(f32(180), ch * 0.25)
		if app_build_dock_icon_site(app, "###root_e_l", {content_rect.x0 + 8, rc.y - 34}, {36, 68}, 2, -1, {content_rect.x0, content_rect.y0, content_rect.x0 + ew, content_rect.y1}) {
			app_push_command(app, Cmd_Dock_Tab_Split{src_panel = ui.drag_tab.src_panel, src_tab = ui.drag_tab.src_tab_idx, dst_panel = active_root, dir = .Left})
			ui.drag_tab.active = false
		}
		if app_build_dock_icon_site(app, "###root_e_r", {content_rect.x1 - 44, rc.y - 34}, {36, 68}, 2, +1, {content_rect.x1 - ew, content_rect.y0, content_rect.x1, content_rect.y1}) {
			app_push_command(app, Cmd_Dock_Tab_Split{src_panel = ui.drag_tab.src_panel, src_tab = ui.drag_tab.src_tab_idx, dst_panel = active_root, dir = .Right})
			ui.drag_tab.active = false
		}
		if app_build_dock_icon_site(app, "###root_e_u", {rc.x - 34, content_rect.y0 + 8}, {68, 36}, 1, -1, {content_rect.x0, content_rect.y0, content_rect.x1, content_rect.y0 + eh}) {
			app_push_command(app, Cmd_Dock_Tab_Split{src_panel = ui.drag_tab.src_panel, src_tab = ui.drag_tab.src_tab_idx, dst_panel = active_root, dir = .Up})
			ui.drag_tab.active = false
		}
		if app_build_dock_icon_site(app, "###root_e_d", {rc.x - 34, content_rect.y1 - 44}, {68, 36}, 1, +1, {content_rect.x0, content_rect.y1 - eh, content_rect.x1, content_rect.y1}) {
			app_push_command(app, Cmd_Dock_Tab_Split{src_panel = ui.drag_tab.src_panel, src_tab = ui.drag_tab.src_tab_idx, dst_panel = active_root, dir = .Down})
			ui.drag_tab.active = false
		}
		ui_pop_parent(ui)
	}

	// Image 1: Live Drop Preview Highlight (shared by tab drag AND keyboard pane insertion hover)
	if (ui.drag_tab.active || app.kb_insert.active) && ui.drag_tab.has_preview {
		ui_push_parent(ui, ui.floating_root)
		pr := ui.drag_tab.preview_rect
		pv := ui_make_box(ui, "###drop_preview", {.Floating_X, .Floating_Y, .Draw_Background, .Draw_Border})
		pv.fixed_pos = {pr.x0, pr.y0}
		pv.pref_size = {ui_px(rect_width(pr), 1.0), ui_px(rect_height(pr), 1.0)}
		pv.bg_color = pack_rgba8(255, 255, 255, 24)
		pv.border_color = ui_theme_color(ui, .Border_Focused)
		pv.border_px = 1.5
		ui_pop_parent(ui)
	}

	// Image 1: Floating Preview Card while dragging a tab
	if ui.drag_tab.active {
		ui_push_parent(ui, ui.floating_root)

		// Floating mini-pane preview following cursor (Image 1)
		fw := f32(210)
		fh := f32(130)
		fp := ui_make_box(ui, "###drag_preview_card", {
			.Floating_X, .Floating_Y, .Draw_Background, .Draw_Border, .Draw_Drop_Shadow, .Clip,
		})
		fp.fixed_pos = {math.round(ui.input.mouse_pos.x + 14), math.round(ui.input.mouse_pos.y + 12)}
		fp.pref_size = {ui_px(fw, 1.0), ui_px(fh, 1.0)}
		fp.child_layout_axis = .Y
		fp.bg_color = pack_rgba8(14, 14, 16, 228)
		fp.border_color = pack_rgba8(160, 160, 172, 230)
		fp.border_px = 1.0
		fp.corner_radius = 2.0
		ui_push_parent(ui, fp)
		{
			hdr := ui_make_box(ui, fmt.tprintf("%s###drag_prev_hdr", view_kind_title(ui.drag_tab.kind)), {.Draw_Background, .Draw_Border, .Draw_Text})
			hdr.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.5, 1.0)}
			hdr.padding = {6, 2}
			hdr.bg_color = ui_theme_color(ui, .Toolbar)
			hdr.border_color = ui_theme_color(ui, .Border)
			hdr.border_px = 1.0
			hdr.text_color = ui_theme_color(ui, .Text)
		}
		ui_pop_parent(ui)
		ui_pop_parent(ui)

		if ui.input.mouse_left_up {
			ui.drag_tab.active = false
		}
	}
}

// --- Shared Fusion-Style Box-Select Overlay + Unified Reusable Palette (Image 2) ---

app_build_floating_overlays :: proc(app: ^App_State) {
	ui := &app.ui

	// Shared Fusion-style box-select rectangle (Left->Right = solid covered; Right->Left = crossing)
	if ui.box_select.active {
		r := rect_round(rect_from_points(ui.box_select.start_pos, ui.box_select.end_pos))
		crossing := ui.box_select.end_pos.x < ui.box_select.start_pos.x
		ui_push_parent(ui, ui.floating_root)
		bx := ui_make_box(ui, "###box_sel_rect", {.Floating_X, .Floating_Y, .Draw_Background, .Draw_Border})
		bx.fixed_pos = {r.x0, r.y0}
		bx.pref_size = {ui_px(rect_width(r), 1.0), ui_px(rect_height(r), 1.0)}
		bx.bg_color = crossing ? pack_rgba8(244, 184, 64, 24) : pack_rgba8(255, 255, 255, 22)
		bx.border_color = crossing ? ui_theme_color(ui, .Diff_Modified) : ui_theme_color(ui, .Border_Focused)
		bx.border_px = 1.0
		bx.corner_radius = 0
		ui_pop_parent(ui)
	}

	// Minimalist Vector Space Mode HUD Pill (Align 'A'/'A+E', Pattern 'T', and Rotate 'R'/'R+A')
	show_rot_hud := app.vec_transform_active && app.vec_transform_mode == .Rotate
	if app.palette.kind == .None && app.ui.has_vector_rect && (app.vec_align.active || app.vec_pattern.active || show_rot_hud) {
		vr := app.ui.vector_rect
		hud_txt := ""
		hud_border := ui_theme_color(ui, .Selection_Outline)
		if app.vec_align.active {
			if app.vec_align.mode == .None {
				hud_txt = app.vec_align.center_mode \
					? "ALIGN CENTER: Flick Up/Down (Horiz) or Left/Right (Vert)" \
					: "ALIGN: Flick Left / Right / Up / Down   |   Hold E: Center"
			} else if app.vec_align.center_mode {
				hud_txt = fmt.tprintf("ALIGN CENTER: %s   |   Release A: Apply", align_mode_label(app.vec_align.mode))
			} else {
				hud_txt = fmt.tprintf("ALIGN: %s   |   Hold E: Center   |   Release A: Apply", align_mode_label(app.vec_align.mode))
			}
		} else if app.vec_pattern.active {
			p := &app.vec_pattern
			mode_tag := p.distribute_mode ? "Dist" : "Step"
			act_gap := (p.active_axis == 0) ? p.gap_1_mm : p.gap_2_mm
			if act_gap < -1e-3 {
				hud_border = ui_theme_color(ui, .Diff_Modified)
			}
			buf_str := ""
			if p.num_len > 0 || p.num_is_count {
				raw_b := string(p.num_buf[:p.num_len])
				buf_str = p.num_is_count ? fmt.tprintf("  [*%s_]", raw_b) : fmt.tprintf("  [%s_]", raw_b)
			}
			if !p.rectangular {
				pitch1 := math.hypot(p.step_1_mm.x, p.step_1_mm.y)
				hud_txt = fmt.tprintf("PATTERN 1D  x%d  |  Gap: %.1f mm (Pitch %.1f)%s  |  T/Tab: Rect  |  D: %s",
					p.count_1, p.gap_1_mm, pitch1, buf_str, mode_tag)
			} else {
				ax_lbl := (p.active_axis == 0) ? "Axis 1" : "Axis 2"
				hud_txt = fmt.tprintf("PATTERN 2D  %dx%d (%d)  |  %s Gap: %.1f mm%s  |  Tab: Axis  |  D: %s",
					p.count_1, p.count_2, p.count_1 * p.count_2, ax_lbl, act_gap, buf_str, mode_tag)
			}
		} else if show_rot_hud {
			if app.vec_rot_align.active {
				if app.vec_rot_align.has_edge {
					dir_lbl := app.vec_rot_align.target_horiz ? "Horizontal" : "Vertical"
					hud_txt = fmt.tprintf("ALIGN EDGE  |  %s (%+.1f deg)  |  Release A: Keep", dir_lbl, app.vec_rot_align.delta_deg)
				} else {
					hud_txt = "ALIGN EDGE  |  Hover a straight edge to align H/V  |  Release A: Keep"
				}
			} else {
				hud_txt = fmt.tprintf("ROTATE: %.1f deg   |   Shift: Free   |   Hold A: Align Edge", app.vec_rot_snapped_deg)
			}
		}
		if len(hud_txt) > 0 {
			ui_push_parent(ui, ui.floating_root)
			hud := ui_make_box(ui, "###vec_mode_hud", {.Floating_X, .Floating_Y, .Draw_Background, .Draw_Border, .Draw_Drop_Shadow})
			prev_w := rect_width(hud.rect)
			if prev_w < 10 { prev_w = 340 }
			hx := clamp(math.round((vr.x0 + vr.x1 - prev_w) * 0.5), vr.x0 + 8, max(vr.x0 + 8, vr.x1 - prev_w - 8))
			hud.fixed_pos = {hx, math.round(vr.y0 + 10)}
			hud.pref_size = {ui_children_sum(1.0), ui_children_sum(1.0)}
			hud.child_layout_axis = .X
			hud.padding = {10, 4}
			hud.bg_color = ui_theme_color(ui, .Floating)
			hud.border_color = hud_border
			hud.border_px = 1.0
			hud.corner_radius = 2.0
			ui_push_parent(ui, hud)
			hl := ui_label(ui, fmt.tprintf("%s###vec_mode_hud_lbl", hud_txt), false, 1.3)
			hl.pref_size[0] = ui_text_dim(0, 1.0)
			ui_pop_parent(ui)
			ui_pop_parent(ui)
		}
	}

	// Floating Cancel / Complete buttons in upper-right corner of Design Space
	if app.flat_face_select_active && ui.has_design_rect {
		dr := ui.design_rect
		ui_push_parent(ui, ui.floating_root)
		hud := ui_make_box(ui, "###ds_flat_face_hud", {.Floating_X, .Floating_Y, .Draw_Background, .Draw_Border, .Draw_Drop_Shadow})
		prev_w := rect_width(hud.rect)
		if prev_w < 10 { prev_w = 240 }
		hx := clamp(math.round(dr.x1 - prev_w - 10), dr.x0 + 8, max(dr.x0 + 8, dr.x1 - prev_w - 8))
		hud.fixed_pos = {hx, math.round(dr.y0 + 10)}
		hud.pref_size = {ui_children_sum(1.0), ui_children_sum(1.0)}
		hud.child_layout_axis = .X
		hud.padding = {4, 4}
		hud.gap = 6
		hud.bg_color = ui_theme_color(ui, .Floating)
		hud.border_color = ui_theme_color(ui, .Selection_Outline)
		hud.border_px = 1.0
		hud.corner_radius = 2.0
		ui_push_parent(ui, hud)
		if ui_button(ui, "Cancel (Esc)###ds_cancel_flat_face", 0, false).clicked {
			app_push_command(app, Cmd_Stop_Flat_Face_Select{cancel = true})
		}
		if ui_button(ui, "Complete (Enter)###ds_complete_flat_face", 0, true).clicked {
			app_push_command(app, Cmd_Stop_Flat_Face_Select{cancel = false})
		}
		ui_pop_parent(ui)
		ui_pop_parent(ui)
	}

	// Non-lay-flattable confirmation prompt modal
	if app.flat_prompt.active {
		ui_push_parent(ui, ui.floating_root)
		mw := min(ui.input.viewport_w - 48, math.round(ui.font_size * 34.0))
		mx := math.round((ui.input.viewport_w - mw) * 0.5)
		my := math.round(ui.titlebar_h + ui.font_size * 2.5)
		mdl := ui_make_box(ui, "###flat_prompt_modal", {
			.Floating_X, .Floating_Y, .Draw_Background, .Draw_Border, .Draw_Drop_Shadow, .Clip,
		})
		mdl.fixed_pos = {mx, my}
		mdl.pref_size = {ui_px(mw, 1.0), ui_children_sum(1.0)}
		mdl.child_layout_axis = .Y
		mdl.padding = {12, 10}
		mdl.gap = 8
		mdl.bg_color = ui_theme_color(ui, .Floating)
		mdl.border_color = ui_theme_color(ui, .Diff_Modified)
		mdl.border_px = 1.0
		mdl.corner_radius = 2.0

		ui_push_parent(ui, mdl)
		hdr := ui_label(ui, fmt.tprintf("Non-Lay-Flattable Parts Marked (%d)###fp_hdr", app.flat_prompt.invalid_count), false, 1.45)
		hdr.text_color = ui_theme_color(ui, .Diff_Modified)
		_ = ui_label(ui, fmt.tprintf("%d non-planar/beveled component(s) cannot be laid flat (highlighted in Outliner & 3D).###fp_msg", app.flat_prompt.invalid_count), true, 1.3)

		btn_row := ui_make_box(ui, "###fp_btns", {})
		btn_row.pref_size = {ui_pct(1.0, 0.0), ui_children_sum(1.0)}
		btn_row.child_layout_axis = .X
		btn_row.gap = 8
		ui_push_parent(ui, btn_row)
		ui_spacer(ui)
		if ui_button(ui, "Cancel (Esc)###fp_cancel").clicked {
			app_push_command(app, Cmd_Dismiss_Flat_Prompt{})
		}
		if app.flat_prompt.valid_count > 0 {
			if ui_button(ui, fmt.tprintf("Proceed with %d Valid (Enter)###fp_ok", app.flat_prompt.valid_count), 0, true).clicked {
				app_push_command(app, Cmd_Send_Flat{skip_non_flat = true})
			}
		}
		ui_pop_parent(ui)
		ui_pop_parent(ui)
		ui_pop_parent(ui)
	}

	// Pick-in-3D banner or Re-link Candidate Picker modal
	if app.diff.relink_active && app.diff.relink_change_idx >= 0 && app.diff.relink_change_idx < len(app.diff.changes) {
		rch := app.diff.changes[app.diff.relink_change_idx]
		snap := app_get_snapshot(app)
		if app.diff.relink_pick_3d {
			ui_push_parent(ui, ui.floating_root)
			bw := min(ui.input.viewport_w - 48, math.round(ui.font_size * 34.0))
			bx := math.round((ui.input.viewport_w - bw) * 0.5)
			by := math.round(ui.titlebar_h + ui.font_size * 3.0)
			bn := ui_make_box(ui, "###relink_3d_banner", {
				.Floating_X, .Floating_Y, .Draw_Background, .Draw_Border, .Draw_Drop_Shadow,
			})
			bn.fixed_pos = {bx, by}
			bn.pref_size = {ui_px(bw, 1.0), ui_children_sum(1.0)}
			bn.child_layout_axis = .X
			bn.padding = {10, 6}
			bn.gap = 8
			bn.bg_color = ui_theme_color(ui, .Floating)
			bn.border_color = ui_theme_color(ui, .Selection_Outline)
			bn.border_px = 1.0
			bn.corner_radius = 2.0
			ui_push_parent(ui, bn)
			_ = ui_label(ui, fmt.tprintf("Click a 3D part in Design Space to re-link '%s'###r3d_msg", rch.name), false, 1.35)
			ui_spacer(ui)
			if ui_button(ui, "Cancel (Esc)###r3d_can").clicked {
				app_push_command(app, Cmd_Cancel_Relink_Picker{})
			}
			ui_pop_parent(ui)
			ui_pop_parent(ui)
		} else if snap != nil {
			ui_push_parent(ui, ui.floating_root)
			mw := min(ui.input.viewport_w - 48, math.round(ui.font_size * 38.0))
			mx := math.round((ui.input.viewport_w - mw) * 0.5)
			my := math.round(ui.titlebar_h + ui.font_size * 3.2)

			mdl := ui_make_box(ui, "###relink_modal", {
				.Floating_X, .Floating_Y, .Draw_Background, .Draw_Border, .Draw_Drop_Shadow, .Clip,
			})
			mdl.fixed_pos = {mx, my}
			mdl.pref_size = {ui_px(mw, 1.0), ui_children_sum(1.0)}
			mdl.child_layout_axis = .Y
			mdl.padding = {10, 8}
			mdl.gap = 5
			mdl.bg_color = ui_theme_color(ui, .Floating)
			mdl.border_color = ui_theme_color(ui, .Border_Focused)
			mdl.border_px = 1.0
			mdl.corner_radius = 2.0

			ui_push_parent(ui, mdl)
			hdr := ui_make_box(ui, "###rl_hdr_row", {})
			hdr.pref_size = {ui_pct(1.0, 0.0), ui_children_sum(1.0)}
			hdr.child_layout_axis = .X
			hdr.gap = 6
			ui_push_parent(ui, hdr)
			_ = ui_label(ui, fmt.tprintf("Re-link Missing Part '%s'###rl_hdr", rch.name), false, 1.4)
			ui_spacer(ui)
			if ui_button(ui, "Pick in 3D###rl_pick3d", 0, true).clicked {
				app_push_command(app, Cmd_Begin_Relink_Picker{change_idx = app.diff.relink_change_idx, pick_3d = true})
			}
			if ui_button(ui, "Cancel###rl_can").clicked {
				app_push_command(app, Cmd_Cancel_Relink_Picker{})
			}
			ui_pop_parent(ui)

			Relink_Cand :: struct {
				comp_idx: u32,
				body_id:  u32,
				name:     string,
				is_added: bool,
				w, h, t:  f64,
				score:    f64,
			}
			cands := make([dynamic]Relink_Cand, 0, 16, context.temp_allocator)
			ref_w := math.abs(rch.delta_w_mm)
			ref_h := math.abs(rch.delta_h_mm)
			model := &snap.model
			if len(model.components) > 0 {
				for ci in 0 ..< len(model.components) {
					if ci < len(snap.comp_analysis) && !snap.comp_analysis[ci].lay_flattable { continue }
					dbi := brep_component_first_display_body(model, ci)
					if dbi < 0 { continue }
					p_bi := brep_component_primary_body(model, ci)
					csig := (p_bi >= 0) ? brep_body_extract_invariants(model, p_bi, context.temp_allocator) : Body_Invariant_Sig{}
					cw, ch_d, ct_d := f64(0), f64(0), f64(0)
					if p_bi >= 0 { cw, ch_d, ct_d = brep_component_local_dims(snap, ci, p_bi, csig) }
					is_add := false
					for dch in app.diff.changes {
						if dch.conflict == .Added_Part && dch.resolution == .Pending && dch.curr_comp_idx == u32(ci) {
							is_add = true
							break
						}
					}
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
					is_add := false
					for dch in app.diff.changes {
						if dch.conflict == .Added_Part && dch.resolution == .Pending && dch.curr_body_id == u32(bi) {
							is_add = true
							break
						}
					}
					dim_diff := min(math.abs(cw - ref_w) + math.abs(ch_d - ref_h), math.abs(cw - ref_h) + math.abs(ch_d - ref_w))
					sc := (is_add ? 0.0 : 1000.0) + dim_diff
					append(&cands, Relink_Cand{max(u32), u32(bi), brep_body_name(model, bi), is_add, cw, ch_d, ct_d, sc})
				}
			}
			slice.sort_by(cands[:], proc(a, b: Relink_Cand) -> bool { return a.score < b.score })

			app.diff.relink_hover_comp = max(u32)
			app.diff.relink_hover_body = max(u32)
			limit_c := min(len(cands), 10)
			if limit_c == 0 {
				_ = ui_label(ui, "No lay-flattable candidate parts available###rl_none", true, 1.3)
			}
			for ci_c in 0 ..< limit_c {
				cand := cands[ci_c]
				tag := cand.is_added ? " [New]" : ""
				txt := fmt.tprintf("%s%s   %.1f x %.1f x %.1f mm###rl_c_%d", cand.name, tag, cand.w, cand.h, cand.t, ci_c)
				bg := u32(0)
				sig := ui_list_item(ui, txt, false, bg)
				if cand.is_added { sig.box.text_color = ui_theme_color(ui, .Diff_Added) }
				if sig.hovering {
					app.diff.relink_hover_comp = cand.comp_idx
					app.diff.relink_hover_body = cand.body_id
				}
				if sig.clicked {
					app_push_command(app, Cmd_Resolve_Diff_Relink{
						change_idx      = app.diff.relink_change_idx,
						target_comp_idx = cand.comp_idx,
						target_body_id  = cand.body_id,
					})
				}
			}
			ui_pop_parent(ui)
			ui_pop_parent(ui)
		}
	}

	// Unified Reusable Palette Widget (Image 2: Command Palette, Add Tab Palette, etc.)
	if app.palette.kind == .None { return }

	ui_push_parent(ui, ui.floating_root)
	pal_w := min(ui.input.viewport_w - 48, math.round(ui.font_size * 40.0))
	pal_x := math.round((ui.input.viewport_w - pal_w) * 0.5)
	pal_y := math.round(ui.titlebar_h + ui.font_size * 1.5)

	pal := ui_make_box(ui, "###unified_palette", {
		.Floating_X, .Floating_Y, .Draw_Background, .Draw_Border, .Draw_Drop_Shadow, .Clip,
	})
	pal.fixed_pos = {pal_x, pal_y}
	pal.pref_size = {ui_px(pal_w, 1.0), ui_children_sum(1.0)}
	pal.child_layout_axis = .Y
	pal.padding = {6, 6}
	pal.gap = 3
	pal.bg_color = ui_theme_color(ui, .Floating)
	pal.border_color = ui_theme_color(ui, .Border_Focused)
	pal.border_px = 1.0
	pal.corner_radius = 2.0

	ui_push_parent(ui, pal)
	{
		q := ui_text_input_str(&app.palette.input)
		placeholder := (app.palette.kind == .Add_Tab) ? "Add tab view..." : "Search commands..."
		_ = ui_text_input_box(ui, "pal_in", &app.palette.input, "> ", placeholder, "", true, ui_em(ui, 1.9, 1.0), 2.0)

		items := app_build_palette_items(app)
		shown := 0
		for item, idx in items {
			if !fuzzy_match_ci(item.title, q) { continue }
			if shown >= 16 { break }
			is_sel := shown == app.palette.sel_idx

			row := ui_make_box(ui, fmt.tprintf("###pal_row_%d", idx), {.Clickable, .Draw_Background, .Draw_Hot_Effects})
			row.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.65, 1.0)}
			row.child_layout_axis = .X
			row.padding = {8, 2}
			row.bg_color = is_sel ? ui_theme_color(ui, .Selected) : 0
			row.hot_bg_color = ui_theme_color(ui, .Button_Hot)
			row.border_color = 0
			row.border_px = 0.0
			row.corner_radius = 2.0
			row.hover_cursor = .Hand
			rsig := ui_signal_from_box(ui, row)

			ui_push_parent(ui, row)
			lbl := ui_label(ui, fmt.tprintf("%s###pal_t_%d", item.title, idx), false, 1.35)
			lbl.text_color = is_sel ? ui_theme_color(ui, .Text_Accent) : ui_theme_color(ui, .Text)
			ui_spacer(ui)
			if len(item.badge) > 0 {
				b := ui_make_box(ui, fmt.tprintf("%s###pal_b_%d", item.badge, idx), {.Draw_Text})
				b.padding = {5, 1}
				b.pref_size = {ui_text_dim(0, 1.0), ui_em(ui, 1.25, 1.0)}
				b.border_px = 0.0
				b.text_color = ui_theme_color(ui, .Text_Muted)
			}
			ui_pop_parent(ui)

			if rsig.clicked {
				app_push_command(app, item.cmd)
				app_push_command(app, Cmd_Open_Palette{kind = .None})
			}
			shown += 1
		}
		if shown > 0 && app.palette.sel_idx >= shown {
			app.palette.sel_idx = shown - 1
		}

		// Image 2 footer hint bar
		ftr := ui_make_box(ui, "###pal_ftr", {})
		ftr.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.55, 1.0)}
		ftr.child_layout_axis = .X
		ftr.padding = {8, 2}
		ftr.border_px = 0.0
		ui_push_parent(ui, ftr)
		ui_spacer(ui)
		ui_label(ui, "Up/Down: navigate   Return: tab   Ctrl+Return: split (hjkl/arrows)   Esc: cancel###pal_hint", true, 1.25)
		ui_spacer(ui)
		ui_pop_parent(ui)
	}
	ui_pop_parent(ui)
	ui_pop_parent(ui)
}

// --- Top-Level Immediate-Mode UI Frame Builder (Custom Title Bar + Zero Top Action Buttons) ---

app_build_ui :: proc(app: ^App_State, input: UI_Input, vec2d_list: ^Vector_2D_Draw_List) {
	ui := &app.ui
	ui_begin_frame(ui, input)

	// 1. Custom Borderless Top Bar (NO native OS titlebar, NO action buttons, uniform window buttons)
	ui.titlebar_h = math.round(ui.font_size * 2.05)
	btn_h := ui.titlebar_h - 1.0
	btn_w := math.round(ui.font_size * 3.0)

	titlebar := ui_make_box(ui, "###titlebar", {})
	titlebar.pref_size = {ui_pct(1.0, 1.0), ui_px(ui.titlebar_h, 1.0)}
	titlebar.child_layout_axis = .X
	titlebar.padding = {0, 0}
	titlebar.gap = 0
	ui_push_parent(ui, titlebar)
	{
		tb_left := ui_make_box(ui, "###tb_left", {})
		tb_left.pref_size = {ui_children_sum(1.0), ui_px(btn_h, 1.0)}
		tb_left.child_layout_axis = .X
		tb_left.padding = {math.round(ui.font_size * 0.65), 3}
		tb_left.gap = math.round(ui.font_size * 0.6)
		ui_push_parent(ui, tb_left)
		{
			t_lbl := ui_label(ui, "PLY-PILOT###tb_title", false, 1.45)
			t_lbl.padding = {0, 0}
			t_lbl.pref_size[1] = ui_pct(1.0, 0.0)
			t_lbl.text_color = ui_theme_color(ui, .Text_Muted)

			if app.project_path_len > 0 || app_project_is_dirty(app) {
				proj_base := app.project_path_len > 0 ? filepath.base(app_get_project_path(app)) : "untitled.plyp"
				dirty_suffix := app_project_is_dirty(app) ? "*" : ""
				proj_lbl_str := fmt.tprintf("%s%s###tb_project", proj_base, dirty_suffix)
				p_lbl := ui_label(ui, proj_lbl_str, true, 1.2)
				p_lbl.padding = {6, 0}
				p_lbl.pref_size[1] = ui_pct(1.0, 0.0)
				p_lbl.text_color = app_project_is_dirty(app) ? ui_theme_color(ui, .Accent) : ui_theme_color(ui, .Text_Muted)
			}
		}
		ui_pop_parent(ui)

		ui_spacer(ui)

		// Uniform flush window control buttons (Minimize / Maximize / Close) — strictly identical size always
		win_ctrls := ui_make_box(ui, "###win_ctrls", {})
		win_ctrls.pref_size = {ui_px(btn_w * 3.0, 1.0), ui_px(btn_h, 1.0)}
		win_ctrls.min_size = {btn_w * 3.0, btn_h}
		win_ctrls.child_layout_axis = .X
		win_ctrls.padding = {0, 0}
		win_ctrls.gap = 0
		ui_push_parent(ui, win_ctrls)
		{
			win_btn :: proc(ui: ^UI_State, spec: string, w, h: f32, close_red: bool) -> UI_Signal {
				b := ui_make_box(ui, spec, {.Clickable, .Draw_Background, .Draw_Text, .Draw_Hot_Effects, .Draw_Active_Effects})
				b.pref_size = {ui_px(w, 1.0), ui_px(h, 1.0)}
				b.min_size = {w, h}
				b.padding = {0, 0}
				b.corner_radius = 0
				b.bg_color = 0
				b.hot_bg_color = close_red ? ui_theme_color(ui, .Diff_Removed_Bg) : ui_theme_color(ui, .Button_Hot)
				b.active_bg_color = close_red ? pack_rgba8(140, 28, 36, 255) : ui_theme_color(ui, .Button_Active)
				b.text_color = ui_theme_color(ui, .Text_Muted)
				b.text_align_center = true
				b.hover_cursor = .Hand
				ui_register_titlebar_hit(ui, b.rect)
				s := ui_signal_from_box(ui, b)
				if s.hovering { b.text_color = ui_theme_color(ui, .Text) }
				return s
			}
			if win_btn(ui, "-###win_min", btn_w, btn_h, false).clicked { ui.window_action = .Minimize }
			max_lbl := ui.window_maximized ? "=###win_max" : "[]###win_max"
			if win_btn(ui, max_lbl, btn_w, btn_h, false).clicked { ui.window_action = .Toggle_Maximize }
			if win_btn(ui, "x###win_cls", btn_w, btn_h, true).clicked { ui.window_action = .Close }
		}
		ui_pop_parent(ui)
	}
	ui_pop_parent(ui)

	// 2. Main Tiled Panel Content Area
	content_box := ui_make_box(ui, "###panel_content", {.Clip})
	content_box.pref_size = {ui_pct(1.0, 0.0), ui_fill()}
	app_build_panel_tree_ui(app, content_box, vec2d_list)

	// 3. Minimal Dark Bottom Status Bar
	status_bar := ui_make_box(ui, "###status_bar", {})
	status_bar.pref_size = {ui_pct(1.0, 1.0), ui_em(ui, 1.55, 1.0)}
	status_bar.child_layout_axis = .X
	status_bar.padding = {math.round(ui.font_size * 0.6), math.round(ui.font_size * 0.15)}
	status_bar.gap = math.round(ui.font_size * 0.8)
	status_bar.border_px = 0.0
	ui_push_parent(ui, status_bar)
	{
		st_txt: string
		if app.kb_insert.active {
			st_txt = fmt.tprintf("Insert %s: h/Left j/Down k/Up l/Right | Enter: Tab | Esc: Cancel###st_msg", view_kind_title(app.kb_insert.view_kind))
		} else if app.visual_mode {
			st_txt = "Visual mode: e=Isolate Selection | a=Show All | f=Isolate Unlaid | d=Isolate Laid | Esc=Cancel###st_msg"
		} else if app.w_select.active {
			if app.w_select.radius_mode {
				st_txt = fmt.tprintf("Radius Select (%.1f mm): Wheel adjusts radius | Release W to finish###st_msg", app.w_select.radius_mm)
			} else {
				st_txt = "Hierarchy Select: Wheel Up=Expand Parent | Wheel Down=Shrink | R=Radius Mode | Release W to finish###st_msg"
			}
		} else if app.vec_transform_active {
			axis_tag := ""
			if app.vec_axis_lock == .X { axis_tag = " [X]" }
			if app.vec_axis_lock == .Y { axis_tag = " [Y]" }
			switch app.vec_transform_mode {
			case .Rotate:
				snap_lbl := input.shift ? "free" : "15 deg step, Shift=Free"
				if app.vec_transform_standalone_rot {
					st_txt = fmt.tprintf("Rotate (%+.1f deg, %s): MMB Pan | Wheel Zoom | LMB Confirm | RMB/Esc Cancel###st_msg", app.vec_rot_snapped_deg, snap_lbl)
				} else {
					st_txt = fmt.tprintf("Rotate (%+.1f deg, %s): Release R=Move | MMB Pan | Wheel Zoom | LMB Confirm | RMB/Esc Cancel###st_msg", app.vec_rot_snapped_deg, snap_lbl)
				}
			case .Spacing:
				st_txt = fmt.tprintf("Spacing (%.2fx%s): X/Y=Lock | MMB Pan | Wheel Zoom | LMB Confirm | RMB/Esc Cancel###st_msg", app.vec_spacing_scale, axis_tag)
			case .Move:
				st_txt = fmt.tprintf("Move%s: X/Y=Lock | Hold R=Rotate | MMB Pan | Wheel Zoom | LMB Confirm | RMB/Esc Cancel###st_msg", axis_tag)
			}
		} else if app.vec_align.active {
			st_txt = fmt.tprintf("Align (%s): Flick Mouse | Hold E=Center | Release A or LMB Confirm | RMB/Esc Cancel###st_msg", align_mode_label(app.vec_align.mode))
		} else if app.vec_pattern.active {
			st_txt = "Pattern: Move=Space | Wheel/Up/Down=Count | Type Gap or *Count | T/Tab=Rect/Axis | D=Step/Dist | LMB/Enter=Apply | RMB/Esc=Cancel###st_msg"
		} else {
			st_txt = fmt.tprintf("%s###st_msg", app_get_status(app))
		}
		ui_label(ui, st_txt, true, 1.2)
		ui_spacer(ui)
		ui_label(ui, fmt.tprintf("%.2f ms###st_fps", app.last_frame_ms), true, 1.2)
	}
	ui_pop_parent(ui)

	// 4. Floating Overlays (Box-Select Rect + Unified Palette)
	app_build_floating_overlays(app)

	ui_end_frame(ui)
}

app_gui_frame :: proc(app: ^App_State, input: UI_Input) {
	frame_timer := timer_start()
	app.needs_redraw = false

	app_consume_async_save(app)
	app_consume_async_load(app)
	app_consume_server_ingest(app)
	app_process_keyboard(app, input)
	// Drain keyboard & queued commands BEFORE building UI so Esc / S / Ctrl+F / A take effect on the exact same frame (0 delay!)
	_ = app_drain_commands(app)

	overlay_open := app.palette.kind != .None || app.ui.drag_tab.active || app.kb_insert.active || app.flat_prompt.active || (app.diff.relink_active && !app.diff.relink_pick_3d)
	focused_node: ^Panel_Node = panel_is_leaf(&app.panels, app.panels.focused) ? &app.panels.nodes[app.panels.focused] : nil
	text_editing := (focused_node != nil && focused_node.search_open) || app.inspector_edit.field != .None
	if !input.a_held {
		app.vec_align.suppressed_until_up = false
	}

	if app.vec_transform_active && !app.vec_transform_standalone_rot && app.vec_transform_mode != .Spacing {
		app_set_vector_rotation(app, input.r_held, input.mouse_pos)
	}

	vec_modal_consumed_click := false
	// Hold-'A' Align Mode lifecycle (before app_build_ui for 0-frame guide/HUD latency)
	if app.vec_align.active {
		if overlay_open || text_editing || app.vec_transform_active || app.vec_pattern.active {
			app_cancel_vector_align(app, false)
		} else if input.mouse_right_dn {
			app_cancel_vector_align(app, true)
			vec_modal_consumed_click = true
		} else if input.mouse_left_dn {
			app_confirm_vector_align(app, true)
			vec_modal_consumed_click = true
		} else if !input.a_held {
			app_confirm_vector_align(app, false)
		} else {
			app_update_vector_align(app, input.mouse_pos, input.e_held)
		}
	} else if input.a_held && !app.vec_align.suppressed_until_up && !input.ctrl && !input.alt &&
	          !overlay_open && !text_editing && !app.visual_mode && !app.vec_transform_active && !app.vec_pattern.active &&
	          app_vector_pane_active(app, input.mouse_pos) {
		app_begin_vector_align(app, input.mouse_pos, input.e_held)
		if app.vec_align.active {
			app_update_vector_align(app, input.mouse_pos, input.e_held)
		}
	}

	// 'T' Pattern Mode lifecycle (before app_build_ui for 0-frame ghost/HUD latency)
	if app.vec_pattern.active {
		if overlay_open || text_editing || app.vec_transform_active || app.vec_align.active {
			app_cancel_vector_pattern(app)
		} else if input.mouse_right_dn {
			app_cancel_vector_pattern(app)
			vec_modal_consumed_click = true
		} else if input.mouse_left_dn {
			app_confirm_vector_pattern(app)
			vec_modal_consumed_click = true
		} else {
			if input.mouse_wheel != 0 && !input.ctrl {
				step_cnt := (input.mouse_wheel > 0) ? 1 : -1
				app_pattern_adjust_count(app, step_cnt)
			}
			app_update_vector_pattern(app, input.mouse_pos, input.alt)
		}
	}

	vec_buf := make([]Vector_2D_Vertex, VEC2D_MAX_VERTS, context.temp_allocator)
	vec2d_list := Vector_2D_Draw_List{verts = vec_buf, count = 0}

	app.hovered_body = max(u32)
	app_build_ui(app, input, &vec2d_list)

	if app.ui.font_dirty {
		_ = render_upload_font_atlas(&app.renderer, &app.ui.font)
		app.ui.font_dirty = false
	}

	snap := app_get_snapshot(app)
	overlay_open = app.palette.kind != .None || app.ui.drag_tab.active || app.kb_insert.active || app.flat_prompt.active || (app.diff.relink_active && !app.diff.relink_pick_3d)
	focused_node = panel_is_leaf(&app.panels, app.panels.focused) ? &app.panels.nodes[app.panels.focused] : nil
	text_editing = (focused_node != nil && focused_node.search_open) || app.inspector_edit.field != .None
	vec_modal_active := app.vec_transform_active || app.vec_align.active || app.vec_pattern.active
	if !input.w_held || overlay_open || text_editing || vec_modal_active {
		app.w_select.active = false
		app.w_select.radius_mode = false
	}

	// --- Vector Space Pan & Zoom + 'W' Hierarchy/Radius Selection ---
	if !overlay_open && app.ui.has_vector_rect {
		vr := app.ui.vector_rect
		in_vec := rect_contains(vr, input.mouse_pos) && !app.ui.mouse_over_ui

		if input.w_held && in_vec && !text_editing && !vec_modal_active {
			if (!app.w_select.active || !app.w_select.in_vector) && vector_space_selected_count(&app.vector_space) > 0 {
				app_w_select_begin_vector(app)
			}
			if input.mouse_wheel != 0 && app.w_select.active && app.w_select.in_vector {
				if app.w_select.radius_mode {
					app.w_select.radius_mm = clamp(app.w_select.radius_mm * math.pow(f64(1.18), f64(input.mouse_wheel)), 1.0, 50000.0)
					app_push_command(app, Cmd_Select_Radius{
						in_vector    = true,
						origin_2d_mm = app.w_select.vec_origin_mm,
						radius_mm    = app.w_select.radius_mm,
					})
				} else {
					app_push_command(app, Cmd_Hierarchy_Select_Step{in_vector = true, expand = input.mouse_wheel > 0})
				}
			}
		} else if in_vec && input.mouse_wheel != 0 && (!app.vec_pattern.active || input.ctrl) {
			_ = app_execute_command(app, Cmd_Pan_Zoom_Vector{wheel_delta = input.mouse_wheel, has_zoom_pos = true, zoom_pos = input.mouse_pos})
		}
		if in_vec && input.mouse_middle_dn { app.vec_panning = true }
		if app.vec_panning {
			if input.mouse_middle {
				if input.mouse_delta.x != 0 || input.mouse_delta.y != 0 {
					_ = app_execute_command(app, Cmd_Pan_Zoom_Vector{dpan_px = input.mouse_delta})
				}
			} else {
				app.vec_panning = false
			}
		}
	}

	// --- Blender-style 'G' / 'R' / 'S' Transform Mode in Vector Space ---
	if app.vec_transform_active {
		if input.mouse_right_dn {
			app_cancel_vector_transform(app)
		} else if input.mouse_left_dn {
			app_confirm_vector_transform(app)
		} else if app.vec_transform_mode == .Rotate && input.a_held && !input.ctrl && !input.alt {
			if !app.vec_rot_align.active {
				app_begin_rot_edge_align(app)
			}
			app_update_rot_edge_align(app, input.mouse_pos)
		} else {
			if app.vec_rot_align.active {
				app_end_rot_edge_align(app)
			}
			app_update_vector_transform(app, input.mouse_pos, input.shift, app.vec_panning || input.mouse_wheel != 0)
		}
	}

	// --- 3D Design Space Controls (RMB = Free Orbit, MMB = Pan, LMB = Pick / Box-Select, Ctrl/Shift+LMB = Additive, Ctrl+Box = Deselect) ---
	if !overlay_open && !vec_modal_active && !vec_modal_consumed_click && app.ui.has_design_rect {
		dr := app.ui.design_rect
		in_design := rect_contains(dr, input.mouse_pos) && !app.ui.mouse_over_ui

		if app.flat_face_select_active && in_design && snap != nil && app.renderer.initialized && !app.design_orbiting && !app.design_panning {
			rp_hov := app_build_render_params(app, nil, nil)
			new_hov := max(u32)
			if fid, hit := render_pick_face(&app.renderer, snap, app.camera, dr, i32(input.mouse_pos.x), i32(input.mouse_pos.y), &rp_hov.curr_body_flags); hit {
				if int(fid) < len(snap.model.faces) && Surface_Type(snap.model.faces[fid].surface_type) == .Plane {
					new_hov = fid
				}
			}
			if new_hov != app.hovered_face {
				app.hovered_face = new_hov
				app.needs_redraw = true
			}
		} else if app.hovered_face != max(u32) {
			app.hovered_face = max(u32)
			app.needs_redraw = true
		}

		if input.w_held && in_design && !text_editing {
			if !app.w_select.active && app_selected_part_count(app) > 0 {
				app_w_select_begin(app)
			}
		}
		if in_design && input.mouse_wheel != 0 {
			if input.w_held && !text_editing {
				if !app.w_select.active && app_selected_part_count(app) > 0 {
					app_w_select_begin(app)
				}
				if app.w_select.active {
					if app.w_select.radius_mode {
						app.w_select.radius_mm = clamp(app.w_select.radius_mm * math.pow(f64(1.18), f64(input.mouse_wheel)), 1.0, 50000.0)
						app_push_command(app, Cmd_Select_Radius{origin_mm = app.w_select.origin_mm, radius_mm = app.w_select.radius_mm})
					} else {
						app_push_command(app, Cmd_Hierarchy_Select_Step{expand = input.mouse_wheel > 0})
					}
				}
			} else {
				app_push_command(app, Cmd_Zoom_Camera{wheel_delta = input.mouse_wheel})
			}
		}
		if in_design && (input.mouse_right_dn || (input.mouse_middle_dn && input.shift)) { app.design_orbiting = true }
		if app.design_orbiting {
			if input.mouse_right || (input.mouse_middle && input.shift) {
				if input.mouse_delta.x != 0 || input.mouse_delta.y != 0 {
					c := rect_center(dr)
					r_lim := f32(0.42) * min(rect_width(dr), rect_height(dr))
					prev := input.mouse_pos - input.mouse_delta
					if math.hypot(prev.x - c.x, prev.y - c.y) > r_lim {
						a_prev := math.atan2(prev.y - c.y, prev.x - c.x)
						a_cur := math.atan2(input.mouse_pos.y - c.y, input.mouse_pos.x - c.x)
						droll := a_cur - a_prev
						if droll > math.PI  { droll -= 2.0 * math.PI }
						if droll < -math.PI { droll += 2.0 * math.PI }
						app_push_command(app, Cmd_Orbit_Camera{droll = droll})
					} else {
						app_push_command(app, Cmd_Orbit_Camera{dyaw = -input.mouse_delta.x * 0.008, dpitch = input.mouse_delta.y * 0.008})
					}
				}
			} else {
				app.design_orbiting = false
			}
		}
		if in_design && input.mouse_middle_dn && !input.shift { app.design_panning = true }
		if app.design_panning {
			if input.mouse_middle {
				if input.mouse_delta.x != 0 || input.mouse_delta.y != 0 {
					app_push_command(app, Cmd_Pan_Camera{dx_px = input.mouse_delta.x, dy_px = input.mouse_delta.y, vp_h = rect_height(dr)})
				}
			} else {
				app.design_panning = false
			}
		}
		if in_design && input.mouse_left_dn {
			app.design_lmb_down = true
			app.design_lmb_pos = input.mouse_pos
		}
		if app.design_lmb_down {
			delta := input.mouse_pos - app.design_lmb_pos
			moved := math.abs(delta.x) > 4 || math.abs(delta.y) > 4
			if input.mouse_left && moved && !app.flat_face_select_active {
				app.ui.box_select = UI_Box_Select{active = true, in_vector = false, start_pos = app.design_lmb_pos, end_pos = input.mouse_pos}
			}
			if input.mouse_left_up {
				if app.ui.box_select.active && !app.ui.box_select.in_vector {
					app_push_command(app, Cmd_Box_Select{
						in_vector = false,
						start_pos = app.ui.box_select.start_pos,
						end_pos   = input.mouse_pos,
						additive  = input.shift && !input.ctrl,
						deselect  = input.ctrl,
					})
					app.ui.box_select.active = false
				} else if app.flat_face_select_active {
					if snap != nil {
						rp_tmp := app_build_render_params(app, nil, nil)
						if fid, hit := render_pick_face(&app.renderer, snap, app.camera, dr, i32(input.mouse_pos.x), i32(input.mouse_pos.y), &rp_tmp.curr_body_flags); hit {
							app_push_command(app, Cmd_Set_Flat_Face{item_id = FLAT_ITEM_NONE, face_id = fid})
						}
					}
				} else if snap != nil {
					rp_tmp := app_build_render_params(app, nil, nil)
					if fid, hit := render_pick_face(&app.renderer, snap, app.camera, dr, i32(input.mouse_pos.x), i32(input.mouse_pos.y), &rp_tmp.curr_body_flags); hit {
						if int(fid) < len(snap.model.faces) {
							picked_bid := snap.model.faces[fid].body_id
							if app.diff.relink_active && app.diff.relink_pick_3d {
								picked_ci := (int(picked_bid) < len(snap.model.bodies)) ? snap.model.bodies[picked_bid].component_idx : max(u32)
								app_push_command(app, Cmd_Resolve_Diff_Relink{
									change_idx      = app.diff.relink_change_idx,
									target_comp_idx = picked_ci,
									target_body_id  = picked_bid,
								})
							} else {
								app_push_command(app, Cmd_Select_Part{body_id = picked_bid, additive = input.ctrl || input.shift})
							}
						}
					} else if !input.ctrl && !input.shift && !(app.diff.relink_active && app.diff.relink_pick_3d) {
						app_push_command(app, Cmd_Clear_Selection{})
					}
				}
				app.design_lmb_down = false
			}
		}
	} else if app.hovered_face != max(u32) {
		app.hovered_face = max(u32)
		app.needs_redraw = true
	}

	// --- 2D Vector Space Selection Controls (LMB = Pick / Box-Select, Ctrl/Shift+LMB = Additive, Ctrl+Box = Deselect) ---
	if !overlay_open && !vec_modal_active && !vec_modal_consumed_click && app.ui.has_vector_rect {
		vr := app.ui.vector_rect
		in_vec := rect_contains(vr, input.mouse_pos) && !app.ui.mouse_over_ui

		if in_vec && input.mouse_left_dn {
			app.vec_lmb_down = true
			app.vec_lmb_pos = input.mouse_pos
		}
		if app.vec_lmb_down {
			delta := input.mouse_pos - app.vec_lmb_pos
			moved := math.abs(delta.x) > 4 || math.abs(delta.y) > 4
			if input.mouse_left && moved {
				app.ui.box_select = UI_Box_Select{active = true, in_vector = true, start_pos = app.vec_lmb_pos, end_pos = input.mouse_pos}
			}
			if input.mouse_left_up {
				if app.ui.box_select.active && app.ui.box_select.in_vector {
					app_push_command(app, Cmd_Box_Select{
						in_vector = true,
						start_pos = app.ui.box_select.start_pos,
						end_pos   = input.mouse_pos,
						additive  = input.shift && !input.ctrl,
						deselect  = input.ctrl,
					})
					app.ui.box_select.active = false
				} else if app.vector_space.hovered_item != FLAT_ITEM_NONE {
					app_push_command(app, Cmd_Select_Flat{flat_id = app.vector_space.hovered_item, additive = input.ctrl || input.shift})
				} else if !input.ctrl && !input.shift {
					app_push_command(app, Cmd_Clear_Selection{})
				}
				app.vec_lmb_down = false
			}
		}
	}

	// Drain commands emitted during UI widgets / mouse picking and request an immediate redraw if anything mutated
	if app_drain_commands(app) > 0 {
		app.needs_redraw = true
	}

	rp := app_build_render_params(app, &vec2d_list, &app.ui.draw_list)
	render_draw_frame(&app.renderer, &rp)

	app.last_frame_ms = timer_elapsed_ms(frame_timer)
}

// --- CLI Entry Point ---

main :: proc() {
	args := os.args
	headless_script := ""
	dump_state_path := ""
	out_dir := "build/out"
	port := DEFAULT_SERVER_PORT
	serve_only := false
	initial_project_path := ""

	for i := 1; i < len(args); i += 1 {
		arg := args[i]
		if arg == "--headless" && i + 1 < len(args) {
			i += 1
			headless_script = args[i]
		} else if arg == "--dump-state" && i + 1 < len(args) {
			i += 1
			dump_state_path = args[i]
		} else if arg == "--out-dir" && i + 1 < len(args) {
			i += 1
			out_dir = args[i]
		} else if arg == "--port" && i + 1 < len(args) {
			i += 1
			if p, ok := strconv.parse_int(args[i]); ok && p >= 0 && p <= 65535 { port = u16(p) }
		} else if arg == "--serve-only" {
			serve_only = true
		} else if arg == "--help" || arg == "-h" {
			fmt.println("Usage: app.exe [PROJECT.plyp] [--port PORT] [--headless SCRIPT.cmd --dump-state STATE.json --out-dir DIR]")
			os.exit(0)
		} else if !strings.has_prefix(arg, "-") && strings.has_suffix(strings.to_lower(arg, context.temp_allocator), ".plyp") {
			initial_project_path = arg
		}
	}

	if len(headless_script) > 0 {
		code := run_headless_cli(headless_script, dump_state_path, out_dir)
		os.exit(code)
	}

	if serve_only {
		srv: Ingest_Server
		if !ingest_server_start(&srv, port) { os.exit(1) }
		for {
			if snap, ok := ingest_server_take_pending(&srv); ok {
				snapshot_destroy(snap, srv.allocator)
			}
			sync.cpu_relax()
		}
	}

	when ODIN_OS == .Windows {
		code := run_gui_app(port, initial_project_path)
		os.exit(code)
	} else {
		fmt.eprintln("GUI mode is Windows-only; use --headless.")
		os.exit(1)
	}
}

// --- Unit Tests ---

@(test)
test_fnv64a_and_alignment :: proc(t: ^testing.T) {
	h1 := fnv64a_str("ply-pilot")
	h2 := fnv64a_str("ply-pilot")
	h3 := fnv64a_str("ply-pilot-2")
	testing.expect(t, h1 == h2 && h1 != h3, "FNV-64a determinism")
	testing.expect_value(t, align_up_u64(13, 8), u64(16))
	testing.expect_value(t, align_up_u64(16, 8), u64(16))
}

@(test)
test_spmd_worker_pool_prefix_sum :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	context.allocator = mem.tracking_allocator(&track)

	pool: Worker_Pool
	testing.expect(t, worker_pool_init(&pool, 4), "init 4-lane pool")
	defer worker_pool_destroy(&pool)

	SPMD_Sum_Data :: struct { values: []u64, out: []u64, total: u64 }
	N :: 256
	vals := make([]u64, N); defer delete(vals)
	out := make([]u64, N); defer delete(out)
	for i in 0 ..< N { vals[i] = u64(i + 1) }

	jd := SPMD_Sum_Data{values = vals, out = out}
	spmd_fn :: proc(ud: rawptr) {
		d := cast(^SPMD_Sum_Data)ud
		s, e := lane_range(len(d.values))
		for i in s ..< e { d.out[i] = d.values[i] * 2 }
		lane_sync()
		sum: u64 = 0
		if lane_idx() == 0 {
			for v in d.out { sum += v }
		}
		lane_sync_u64(&sum, 0)
		if lane_idx() == 1 { d.total = sum }
	}
	testing.expect(t, worker_pool_dispatch_and_wait(&pool, Job_Request{kind = .Custom, proc_fn = spmd_fn, user_data = &jd}), "SPMD dispatch")
	testing.expect_value(t, jd.total, u64(N * (N + 1)))
}

@(test)
test_brp0_zero_copy_projection_and_exports :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	context.allocator = mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)

	raw := brep_build_sample_plate(120.0, 80.0, 18.0, 14.0, 15.0)
	defer delete(raw)
	model, err := brep_load_from_bytes(raw)
	testing.expect_value(t, err, BRP0_Load_Error.None)

	proj, perr := project_planar_face(&model, 0, context.temp_allocator)
	testing.expect_value(t, perr, Project_Error.None)
	testing.expect(t, math.abs(proj.bbox.max.x - 120.0) < 1e-6 && math.abs(proj.bbox.max.y - 80.0) < 1e-6, "exact bbox")

	svg, serr := export_face_svg(&model, 0, context.temp_allocator)
	testing.expect_value(t, serr, Project_Error.None)
	testing.expect(t, strings.contains(svg, "A 15.000000 15.000000 0 0 0 "), "CCW arc sweep-flag = 0")

	dxf, derr := export_face_dxf(&model, 0, context.temp_allocator)
	testing.expect_value(t, derr, Project_Error.None)
	testing.expect(t, strings.contains(dxf, "50\n270.000000\n51\n0.000000\n"), "DXF ARC CCW 270->0")
}

@(test)
test_arc_cardinal_extrema_bbox :: proc(t: ^testing.T) {
	b: BBox2_f64
	init := false
	bbox2_expand_arc(&b, {10, 10}, 5.0, 0.25 * math.PI, 1.25 * math.PI, true, &init)
	testing.expect(t, init && math.abs(b.min.x - 5.0) < 1e-9 && math.abs(b.max.y - 15.0) < 1e-9, "cardinal extrema")
}

@(test)
test_http_post_ingest_roundtrip :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	context.allocator = mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	g_log_quiet = true; defer g_log_quiet = false

	srv: Ingest_Server
	testing.expect(t, ingest_server_start(&srv, 0), "start HTTP server")
	defer ingest_server_stop(&srv)

	raw := brep_build_sample_plate(100.0, 50.0, 12.0, 8.0, 10.0)
	defer delete(raw)
	status, _, ok := http_post_brp0(srv.port, raw, "FusionTestPart", context.temp_allocator)
	testing.expect(t, ok && status == 200, "HTTP POST 200")
	rx_snap, has := ingest_server_take_pending(&srv)
	testing.expect(t, has && rx_snap != nil && rx_snap.source_label == "FusionTestPart", "queued snapshot")
	snapshot_destroy(rx_snap, srv.allocator)
}

@(test)
test_ui_layout_and_2px_max_rounding :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	context.allocator = mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)

	ui: UI_State
	testing.expect(t, ui_init(&ui), "ui_init")
	defer ui_destroy(&ui)

	ui_begin_frame(&ui, UI_Input{viewport_w = 1000, viewport_h = 600, dt = 0.016})
	b := ui_button(&ui, "Test###t1", 8.0).box
	b.corner_radius = 12.0 // Must be clamped to <= 2.0 on quad emit!
	ui_end_frame(&ui)

	testing.expect_value(t, b.rect.x0, math.round(b.rect.x0))
	for i in 0 ..< ui.draw_list.count {
		q := ui.draw_list.quads[i]
		if (q.flags_border & 3) == 0 {
			testing.expect(t, q.corner_radius <= 2.0, "max 2px corner rounding enforced")
		}
	}
}

@(test)
test_panel_tree_and_box_select_and_hide_arranged :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	context.allocator = mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	g_log_quiet = true; defer g_log_quiet = false

	// Box-select window (covered) vs crossing (intersecting)
	outer := Rect{10, 10, 100, 100}
	inside := Rect{20, 20, 80, 80}
	partial := Rect{80, 20, 140, 80}
	testing.expect(t, box_select_matches(outer, inside, false), "window covers inside")
	testing.expect(t, !box_select_matches(outer, partial, false), "window excludes partial")
	testing.expect(t, box_select_matches(outer, partial, true), "crossing includes partial")

	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, "build/out", context.allocator), "app_init")
	defer app_destroy(&app)

	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "cabinet_v1"}), "load cabinet_v1")
	testing.expect(t, !app_is_body_hidden_in_design(&app, 0), "part 0 visible before Send_Flat")

	// Ctrl-additive selection + Send_Flat hides arranged part in Design Space
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0, additive = true}), "select 0")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 2, additive = true}), "select 2 persistently")
	testing.expect_value(t, app_selected_part_count(&app), 2)
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "send_flat")
	testing.expect(t, app_is_body_hidden_in_design(&app, 0), "part 0 hidden in Design Space after Send_Flat")
	testing.expect(t, !app_is_body_hidden_in_design(&app, 1), "unarranged part 1 remains visible in Design Space")

	// Update to cabinet_v2 -> git-diff (+1 ~1 -1)
	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "cabinet_v2"}), "load cabinet_v2")
	testing.expect(t, app.diff.active && app.diff.added_count == 1 && app.diff.modified_count == 1 && app.diff.removed_count == 1, "git-diff counts")

	// Verify Blender G transform & cancel
	pidx := vector_space_find_by_body(&app.vector_space, 0)
	testing.expect(t, pidx >= 0, "part 0 in vector space")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = app.vector_space.items[pidx].id, additive = true}), "select flat")
	orig := app.vector_space.items[pidx].pos_mm
	app_begin_vector_transform(&app, {100, 100})
	app.vector_space.items[pidx].pos_mm += {25, 15}
	app_cancel_vector_transform(&app)
	testing.expect(t, math.abs(app.vector_space.items[pidx].pos_mm.x - orig.x) < 1e-6, "RMB/Esc restores original position")
}

@(test)
test_async_load_loading_bar_keybinds_and_find_nav :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	context.allocator = mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	g_log_quiet = true; defer g_log_quiet = false

	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, "build/out", context.allocator), "app_init")
	defer app_destroy(&app)

	// Idle empty state (snap == nil && !app_is_loading) -> stays idle without spinning loading bar
	app_build_ui(&app, UI_Input{viewport_w = 1000, viewport_h = 600, dt = 0.016}, nil)
	testing.expect(t, !app.ui.animating, "empty idle state does not spin loading bar")
	testing.expect(t, !app.ui.has_design_rect, "design space stays empty until loaded")

	// Async non-blocking load on worker pool -> emits cycling loading bar while loading, then consumes cleanly with 0 leaks
	testing.expect(t, app_dispatch_async_load(&app, .Sample, "cabinet_v1"), "dispatch async load")
	app_build_ui(&app, UI_Input{viewport_w = 1000, viewport_h = 600, dt = 0.016}, nil)
	testing.expect(t, app.ui.animating, "cycling loading bar animates while loading")
	worker_pool_wait_idle(&app.pool)
	testing.expect(t, app_has_completed_async_load(&app), "async load completed")
	app_consume_async_load(&app)
	testing.expect(t, app_get_snapshot(&app) != nil, "snapshot published from worker pool")

	// Keybind 'Space' -> opens Command Palette (and 'S' does not); Space does not deselect
	_ = app_execute_command(&app, Cmd_Select_Part{body_id = 0, additive = true})
	testing.expect_value(t, app_selected_part_count(&app), 1)
	in_s := UI_Input{key_count = 1}
	in_s.keys[0] = UI_Key_Event{vk = 'S'}
	app_process_keyboard(&app, in_s)
	app_drain_commands(&app)
	testing.expect_value(t, app.palette.kind, Palette_Kind.None)

	in_sp := UI_Input{key_count = 1}
	in_sp.keys[0] = UI_Key_Event{vk = VK_SPACE}
	app_process_keyboard(&app, in_sp)
	app_drain_commands(&app)
	testing.expect_value(t, app.palette.kind, Palette_Kind.Command)
	testing.expect_value(t, app_selected_part_count(&app), 1)

	// Close palette with Esc, then Esc deselects
	in_esc := UI_Input{key_count = 1}
	in_esc.keys[0] = UI_Key_Event{vk = VK_ESCAPE}
	app_process_keyboard(&app, in_esc)
	app_drain_commands(&app)
	testing.expect_value(t, app.palette.kind, Palette_Kind.None)
	app_process_keyboard(&app, in_esc)
	app_drain_commands(&app)
	testing.expect_value(t, app_selected_part_count(&app), 0)

	// Select part 0: pressing 'A' must NOT send flat, pressing 'F' sends flat to Vector Space
	_ = app_execute_command(&app, Cmd_Select_Part{body_id = 0, additive = true})
	in_a := UI_Input{key_count = 1}
	in_a.keys[0] = UI_Key_Event{vk = 'A'}
	app_process_keyboard(&app, in_a)
	app_drain_commands(&app)
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Part), 0)

	in_f := UI_Input{key_count = 1}
	in_f.keys[0] = UI_Key_Event{vk = 'F'}
	app_process_keyboard(&app, in_f)
	app_drain_commands(&app)
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Part), 1)

	// Shift+F frames selection (changes camera distance/target to frame selected part)
	_ = app_execute_command(&app, Cmd_Select_Part{body_id = 1, additive = false})
	_ = app_execute_command(&app, Cmd_Set_Camera{yaw_deg = 40, pitch_deg = 32, distance = 900.0})
	in_sf := UI_Input{key_count = 1}
	in_sf.keys[0] = UI_Key_Event{vk = 'F', shift = true}
	app_process_keyboard(&app, in_sf)
	app_drain_commands(&app)
	testing.expect(t, app.camera.distance < 850.0, "Shift+F fits camera to selection")

	// Ctrl+F find mode: type "e" (matches TopShelf & BackBrace) -> Down/Up navigates search_sel_idx
	_ = app_execute_command(&app, Cmd_Toggle_Pane_Search{panel_id = app.panels.focused})
	pn := &app.panels.nodes[app.panels.focused]
	ui_text_input_set(&pn.search_input, "e")
	in_dn := UI_Input{key_count = 1}
	in_dn.keys[0] = UI_Key_Event{vk = VK_DOWN}
	app_process_keyboard(&app, in_dn)
	testing.expect_value(t, pn.search_sel_idx, 1)
	in_up := UI_Input{key_count = 1}
	in_up.keys[0] = UI_Key_Event{vk = VK_UP}
	app_process_keyboard(&app, in_up)
	testing.expect_value(t, pn.search_sel_idx, 0)
	// Close find bar
	_ = app_execute_command(&app, Cmd_Toggle_Pane_Search{panel_id = app.panels.focused})

	// Top bar window control buttons must always have strictly equal width and height
	for max_state in ([2]bool{false, true}) {
		app.ui.window_maximized = max_state
		app_build_ui(&app, UI_Input{viewport_w = 1000, viewport_h = 600, dt = 0.016}, nil)
		b_min := ui_box_lookup_or_create(&app.ui, fnv64a_str("win_min"))
		b_max := ui_box_lookup_or_create(&app.ui, fnv64a_str("win_max"))
		b_cls := ui_box_lookup_or_create(&app.ui, fnv64a_str("win_cls"))
		testing.expect_value(t, rect_width(b_min.rect), rect_width(b_max.rect))
		testing.expect_value(t, rect_width(b_max.rect), rect_width(b_cls.rect))
		testing.expect_value(t, rect_height(b_min.rect), rect_height(b_max.rect))
		testing.expect_value(t, rect_height(b_max.rect), rect_height(b_cls.rect))
		testing.expect_value(t, b_min.rect.x1, b_max.rect.x0)
		testing.expect_value(t, b_max.rect.x1, b_cls.rect.x0)
	}

	// Ctrl+T opens Add_Tab palette with no "Split ..." entries; Enter inserts into tab group
	in_ct := UI_Input{key_count = 1}
	in_ct.keys[0] = UI_Key_Event{vk = 'T', ctrl = true}
	app_process_keyboard(&app, in_ct)
	app_drain_commands(&app)
	testing.expect_value(t, app.palette.kind, Palette_Kind.Add_Tab)
	add_items := app_build_palette_items(&app)
	for it in add_items {
		testing.expect(t, !strings.contains(it.title, "Split"), "Add_Tab palette must not contain Split options")
	}
	// Select Outliner (index 2) and press Enter -> inserts into focused pane's tab group
	app.palette.sel_idx = 2
	in_ret := UI_Input{key_count = 1}
	in_ret.keys[0] = UI_Key_Event{vk = VK_RETURN}
	app_process_keyboard(&app, in_ret)
	app_drain_commands(&app)
	testing.expect_value(t, app.palette.kind, Palette_Kind.None)
	testing.expect_value(t, app.panels.nodes[app.panels.focused].tab_count, 2)

	// Ctrl+T -> select Inspector (index 3) -> Ctrl+Enter enters keyboard pane insertion mode -> 'L' splits right
	app_process_keyboard(&app, in_ct)
	app_drain_commands(&app)
	app.palette.sel_idx = 3
	in_cret := UI_Input{key_count = 1}
	in_cret.keys[0] = UI_Key_Event{vk = VK_RETURN, ctrl = true}
	app_process_keyboard(&app, in_cret)
	app_drain_commands(&app)
	testing.expect_value(t, app.palette.kind, Palette_Kind.None)
	testing.expect(t, app.kb_insert.active, "Ctrl+Enter enters keyboard pane insertion mode")
	testing.expect_value(t, app.kb_insert.view_kind, View_Kind.Inspector)

	// 'L' inserts right; verify panel tree grows and invariants hold
	in_l := UI_Input{key_count = 1}
	in_l.keys[0] = UI_Key_Event{vk = 'L'}
	app_process_keyboard(&app, in_l)
	app_drain_commands(&app)
	testing.expect(t, !app.kb_insert.active, "kb_insert finishes after directional key")
	ok_inv, _ := panel_tree_verify_invariants(&app.panels)
	testing.expect(t, ok_inv, "panel tree invariants hold after L split")

	// Arrow Up ('k' / VK_UP) also works in keyboard pane insertion mode
	app_process_keyboard(&app, in_ct)
	app_drain_commands(&app)
	app.palette.sel_idx = 4 // Diff Inspector
	app_process_keyboard(&app, in_cret)
	app_drain_commands(&app)
	testing.expect(t, app.kb_insert.active, "kb_insert active for arrow test")
	app_process_keyboard(&app, in_up)
	app_drain_commands(&app)
	testing.expect(t, !app.kb_insert.active, "kb_insert finishes after VK_UP")
	ok_inv2, _ := panel_tree_verify_invariants(&app.panels)
	testing.expect(t, ok_inv2, "panel tree invariants hold after Up split")

	// Ctrl+Shift+F toggles maximize (zoom) on the focused pane
	in_csf := UI_Input{key_count = 1}
	in_csf.keys[0] = UI_Key_Event{vk = 'F', ctrl = true, shift = true}
	app_process_keyboard(&app, in_csf)
	app_drain_commands(&app)
	testing.expect_value(t, app.panels.zoom_root, app.panels.focused)
	app_process_keyboard(&app, in_csf)
	app_drain_commands(&app)
	testing.expect_value(t, app.panels.zoom_root, PANEL_NULL)
}

@(test)
test_vector_transform_pan_zoom_and_alt_rotation :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	context.allocator = mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	g_log_quiet = true; defer g_log_quiet = false

	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, "build/out", context.allocator), "app_init")
	defer app_destroy(&app)

	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "plate_with_hole"}), "load plate_with_hole")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0, additive = true}), "select plate")
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "send flat")
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Part), 1)

	// Build UI once so vector_rect is populated
	app_build_ui(&app, UI_Input{viewport_w = 1200, viewport_h = 700, dt = 0.016}, nil)
	testing.expect(t, app.ui.has_vector_rect, "has vector_rect")
	vr := app.ui.vector_rect

	// Select the flat and begin 'G' transform mode
	pidx := vector_space_find_by_body(&app.vector_space, 0)
	testing.expect(t, pidx >= 0, "plate in vector space")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = app.vector_space.items[pidx].id, additive = true}), "select flat")
	orig_off := app.vector_space.items[pidx].pos_mm
	orig_zoom := app.vector_space.zoom
	orig_pan := app.vector_space.pan_mm

	piv_mm := flat_item_world_center_mm(&app.vector_space, &app.vector_space.items[pidx])
	start_px := vector_mm_to_screen(&app.vector_space, vr, piv_mm + Vec2_f64{80, 0})
	app_begin_vector_transform(&app, start_px)
	testing.expect(t, app.vec_transform_active && !app.vec_transform_rotating, "G transform starts in move sub-mode")

	// Zoom originates from mouse position: world point under cursor stays pinned to the same screen pixel
	zoom_anchor_px := Vec2{vr.x0 + 320, vr.y0 + 210}
	world_under_cursor := vector_screen_to_mm(&app.vector_space, vr, zoom_anchor_px)
	_ = app_execute_command(&app, Cmd_Pan_Zoom_Vector{wheel_delta = 3.0, has_zoom_pos = true, zoom_pos = zoom_anchor_px})
	world_after_zoom := vector_screen_to_mm(&app.vector_space, vr, zoom_anchor_px)
	testing.expect(t, math.abs(world_after_zoom.x - world_under_cursor.x) < 1e-4 && math.abs(world_after_zoom.y - world_under_cursor.y) < 1e-4, "zoom anchored at mouse position")

	// Pan & zoom during 'G' transform mode must work normally without cancelling transform
	_ = app_execute_command(&app, Cmd_Pan_Zoom_Vector{wheel_delta = 1.0, dpan_px = {20, -10}, has_zoom_pos = true, zoom_pos = start_px})
	testing.expect(t, app.vec_transform_active, "transform stays active during pan/zoom")
	testing.expect(t, app.vector_space.zoom > orig_zoom, "zoom works during G transform")
	testing.expect(t, math.abs(app.vector_space.pan_mm.x - orig_pan.x) > 1e-3, "pan works during G transform")

	// Pressing R toggles rotation sub-mode with midpoint origin; pressing R again returns to move mode
	piv_px := vector_mm_to_screen(&app.vector_space, vr, piv_mm)
	right_px := Vec2{piv_px.x + 100, piv_px.y}
	app_set_vector_rotation(&app, true, right_px)
	testing.expect(t, app.vec_transform_active && app.vec_transform_rotating, "R enters rotation sub-mode")
	testing.expect(t, math.abs(app.vec_rot_pivot_mm.x - piv_mm.x) < 1e-6 && math.abs(app.vec_rot_pivot_mm.y - piv_mm.y) < 1e-6, "midpoint origin")

	// Rotate cursor by ~32 deg without Shift -> snaps to 30 deg (15 deg increments)
	a32 := 32.0 * math.PI / 180.0
	pos32 := Vec2{piv_px.x + f32(100.0 * math.cos(a32)), piv_px.y + f32(100.0 * math.sin(a32))}
	app_update_vector_transform(&app, pos32, false, false)
	testing.expect(t, math.abs(app.vector_space.items[pidx].rot_deg - 30.0) < 1e-6, "15 deg snap (32 -> 30)")

	// Continue cursor to ~70 deg without Shift -> always 15 deg increments (70 -> 75)
	a70 := 70.0 * math.PI / 180.0
	pos70 := Vec2{piv_px.x + f32(100.0 * math.cos(a70)), piv_px.y + f32(100.0 * math.sin(a70))}
	app_update_vector_transform(&app, pos70, false, false)
	testing.expect(t, math.abs(app.vector_space.items[pidx].rot_deg - 75.0) < 1e-6, "15 deg snap (70 -> 75)")
	// Single-part midpoint rotation preserves pos_mm (center stays fixed)
	testing.expect(t, math.abs(app.vector_space.items[pidx].pos_mm.x - orig_off.x) < 1e-6, "pos_mm stable around own midpoint")

	// Holding Shift disables 15 deg step lock (free rotation)
	app_update_vector_transform(&app, pos70, true, false)
	testing.expect(t, math.abs(app.vector_space.items[pidx].rot_deg - 70.0) < 0.8, "Shift disables 15 deg angle snap")

	// Pressing R again exits rotation sub-mode back to Move while preserving the rotated angle
	app_set_vector_rotation(&app, false, pos70)
	testing.expect(t, app.vec_transform_active && !app.vec_transform_rotating, "R exits rotation sub-mode")
	testing.expect(t, math.abs(app.vector_space.items[pidx].rot_deg - 70.0) < 0.8, "rotation preserved on R exit")

	// Cancel restores both pos_mm and rot_deg
	app_cancel_vector_transform(&app)
	testing.expect(t, !app.vec_transform_active && !app.vec_transform_rotating, "cancel clears transform state")
	testing.expect(t, math.abs(app.vector_space.items[pidx].rot_deg) < 1e-6, "cancel restores rot_deg = 0")

	// Multi-color SVG/DXF export with Sheet A + Part + Label A present
	svg_all, ok_all := export_vector_space_svg(&app.vector_space, context.temp_allocator)
	testing.expect(t, ok_all && strings.contains(svg_all, "stroke=\"#2563EB\"") && strings.contains(svg_all, "stroke=\"#DC2626\""), "multi-color SVG export")

	// Remove initial Sheet A (cascades Label A) so we can verify exact rotated part bbox (120x80 -> 80x120) & DXF arc
	sheet_id := app.vector_space.items[0].id
	testing.expect(t, app_execute_command(&app, Cmd_Remove_Flat{flat_id = sheet_id}), "remove Sheet A")
	pidx = vector_space_find_by_body(&app.vector_space, 0)
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = app.vector_space.items[pidx].id, additive = false}), "reselect plate")
	testing.expect(t, app_execute_command(&app, Cmd_Rotate_Selected_Flats{delta_deg = 90.0}), "Cmd_Rotate_Selected_Flats")
	rb, has_rb := flat_item_world_bbox_mm(&app.vector_space, &app.vector_space.items[pidx])
	testing.expect(t, has_rb, "rotated bbox")
	testing.expect(t, math.abs((rb.max.x - rb.min.x) - 80.0) < 1e-5, "rotated width = 80")
	testing.expect(t, math.abs((rb.max.y - rb.min.y) - 120.0) < 1e-5, "rotated height = 120")

	svg, ok_s := export_vector_space_svg(&app.vector_space, context.temp_allocator)
	testing.expect(t, ok_s && strings.contains(svg, "width=\"80.000000mm\" height=\"120.000000mm\""), "rotated SVG viewBox")
	dxf, ok_d := export_vector_space_dxf(&app.vector_space, context.temp_allocator)
	testing.expect(t, ok_d && strings.contains(dxf, "50\n180.000000\n51\n270.000000\n"), "rotated DXF ARC 180->270")
}

@(test)
test_duplicate_body_names_find_textbox_isolation_and_instant_esc :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	context.allocator = mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	g_log_quiet = true; defer g_log_quiet = false

	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, "build/out", context.allocator), "app_init")
	defer app_destroy(&app)

	// 1. Loaded Fusion-style model where 3 distinct bodies all share the default name "Body1"
	b: BRP0_Builder
	brep_builder_init(&b, context.temp_allocator)
	brep_append_plate_body(&b, "Body1", {0, 0, 0}, 100, 60, 18, 0, {0, 0}, 6)
	brep_append_plate_body(&b, "Body1", {130, 0, 0}, 90, 50, 18, 0, {0, 0}, 6)
	brep_append_plate_body(&b, "Body1", {250, 0, 0}, 80, 40, 18, 0, {0, 0}, 6)
	raw := brep_builder_serialize(&b, context.temp_allocator)

	testing.expect(t, app_execute_command(&app, Cmd_Ingest_Buffer{data = raw, source_label = "FusionShelf"}), "ingest FusionShelf")
	testing.expect(t, !app.diff.active, "fresh unrelated model must not trigger bogus diff")

	// Select only body 0 and press 'a' -> body 0 sent, bodies 1 & 2 remain visible in Design Space
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0, additive = true}), "select body 0")
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "send body 0")
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Part), 1)
	testing.expect(t, app_is_body_hidden_in_design(&app, 0), "body 0 hidden after send")
	testing.expect(t, !app_is_body_hidden_in_design(&app, 1), "body 1 remains visible")
	testing.expect(t, !app_is_body_hidden_in_design(&app, 2), "body 2 remains visible")

	// Move part 0 manually, then send body 1 (also named "Body1") -> MUST NOT overwrite part 0 or reset its position!
	p0_idx := vector_space_find_by_body(&app.vector_space, 0)
	app.vector_space.items[p0_idx].pos_mm = {42.0, 17.0}
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 1, additive = true}), "select body 1")
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "send body 1")
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Part), 2)
	p0_idx = vector_space_find_by_body(&app.vector_space, 0)
	testing.expect(t, math.abs(app.vector_space.items[p0_idx].pos_mm.x - 42.0) < 1e-6, "existing flat position preserved")
	testing.expect(t, !app_is_body_hidden_in_design(&app, 2), "body 2 still visible")

	// 2. Typing 's', 'a', 'g' inside Find textbox must NOT trigger hotkeys (Command Palette, Send Flat, Transform)
	_ = app_execute_command(&app, Cmd_Toggle_Pane_Search{panel_id = app.panels.focused})
	in_type := UI_Input{key_count = 4}
	in_type.keys[0] = UI_Key_Event{vk = 'S'}
	in_type.keys[1] = UI_Key_Event{char_rune = 's'}
	in_type.keys[2] = UI_Key_Event{vk = 'A'}
	in_type.keys[3] = UI_Key_Event{char_rune = 'a'}
	app_process_keyboard(&app, in_type)
	_ = app_drain_commands(&app)
	testing.expect_value(t, app.palette.kind, Palette_Kind.None)
	pn := &app.panels.nodes[app.panels.focused]
	testing.expect_value(t, ui_text_input_str(&pn.search_input), "sa")

	// 3. Pressing Esc closes find bar immediately when drained before UI build
	in_esc := UI_Input{key_count = 1}
	in_esc.keys[0] = UI_Key_Event{vk = VK_ESCAPE}
	app_process_keyboard(&app, in_esc)
	_ = app_drain_commands(&app)
	testing.expect(t, !pn.search_open, "Esc closes find bar immediately")

	// 4. Empty space click in Outliner deselects selected objects
	_ = app_execute_command(&app, Cmd_Open_View{panel_id = app.panels.focused, view_kind = .Outliner})
	_ = app_execute_command(&app, Cmd_Select_Part{body_id = 2, additive = true})
	testing.expect_value(t, app_selected_part_count(&app), 1)
	// First frame computes Outliner rect inside focused pane (35% column: [150..500]); click empty bottom region
	app_build_ui(&app, UI_Input{viewport_w = 1000, viewport_h = 600, dt = 0.016}, nil)
	empty_pt := Vec2{300, 520}
	app_build_ui(&app, UI_Input{viewport_w = 1000, viewport_h = 600, dt = 0.016, mouse_pos = empty_pt, mouse_left = true, mouse_left_dn = true}, nil)
	app_build_ui(&app, UI_Input{viewport_w = 1000, viewport_h = 600, dt = 0.016, mouse_pos = empty_pt, mouse_left_up = true}, nil)
	_ = app_drain_commands(&app)
	testing.expect_value(t, app_selected_part_count(&app), 0)
}

@(test)
test_unified_text_input_navigation_and_editing :: proc(t: ^testing.T) {
	ti: UI_Text_Input
	ui_text_input_set(&ti, "hello world_two three")
	testing.expect_value(t, ti.cursor, 21)
	testing.expect_value(t, ti.mark, 21)

	// Home / End
	_, _ = ui_text_input_handle_key(&ti, UI_Key_Event{vk = VK_HOME})
	testing.expect_value(t, ti.cursor, 0)
	testing.expect_value(t, ti.mark, 0)
	_, _ = ui_text_input_handle_key(&ti, UI_Key_Event{vk = VK_END})
	testing.expect_value(t, ti.cursor, 21)

	// Ctrl+Left jumps by word ("three" -> "world_two")
	_, _ = ui_text_input_handle_key(&ti, UI_Key_Event{vk = VK_LEFT, ctrl = true})
	testing.expect_value(t, ti.cursor, 16)
	_, _ = ui_text_input_handle_key(&ti, UI_Key_Event{vk = VK_LEFT, ctrl = true})
	testing.expect_value(t, ti.cursor, 6)

	// Ctrl+Right jumps forward past word + trailing space -> "three" (16)
	_, _ = ui_text_input_handle_key(&ti, UI_Key_Event{vk = VK_RIGHT, ctrl = true})
	testing.expect_value(t, ti.cursor, 16)

	// Shift+End selects "three" [16..21], typing '4' replaces selection -> "hello world_two 4"
	_, _ = ui_text_input_handle_key(&ti, UI_Key_Event{vk = VK_END, shift = true})
	testing.expect_value(t, ti.mark, 16)
	testing.expect_value(t, ti.cursor, 21)
	_, ch := ui_text_input_handle_key(&ti, UI_Key_Event{char_rune = '4'})
	testing.expect(t, ch, "replace selection marks changed")
	testing.expect_value(t, ui_text_input_str(&ti), "hello world_two 4")

	// Ctrl+Backspace deletes previous word ("4", then "world_two ")
	_, _ = ui_text_input_handle_key(&ti, UI_Key_Event{vk = VK_BACK, ctrl = true})
	testing.expect_value(t, ui_text_input_str(&ti), "hello world_two ")
	_, _ = ui_text_input_handle_key(&ti, UI_Key_Event{vk = VK_BACK, ctrl = true})
	testing.expect_value(t, ui_text_input_str(&ti), "hello ")

	// Home + Ctrl+Delete deletes forward word ("hello ")
	_, _ = ui_text_input_handle_key(&ti, UI_Key_Event{vk = VK_HOME})
	_, _ = ui_text_input_handle_key(&ti, UI_Key_Event{vk = VK_DELETE, ctrl = true})
	testing.expect_value(t, ui_text_input_str(&ti), "")

	// Shift+Left selection + Left without Shift collapses to selection start
	ui_text_input_set(&ti, "abcdef")
	_, _ = ui_text_input_handle_key(&ti, UI_Key_Event{vk = VK_LEFT, shift = true})
	_, _ = ui_text_input_handle_key(&ti, UI_Key_Event{vk = VK_LEFT, shift = true})
	testing.expect_value(t, ti.mark, 6)
	testing.expect_value(t, ti.cursor, 4)
	_, _ = ui_text_input_handle_key(&ti, UI_Key_Event{vk = VK_LEFT})
	testing.expect_value(t, ti.cursor, 4)
	testing.expect_value(t, ti.mark, 4)

	// Ctrl+A selects all, Backspace clears
	_, _ = ui_text_input_handle_key(&ti, UI_Key_Event{vk = 'A', ctrl = true})
	testing.expect_value(t, ti.mark, 0)
	testing.expect_value(t, ti.cursor, 6)
	_, _ = ui_text_input_handle_key(&ti, UI_Key_Event{vk = VK_BACK})
	testing.expect_value(t, ui_text_input_str(&ti), "")
}

@(test)
test_vector_space_sheet_ids_and_part_groups :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	context.allocator = mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	g_log_quiet = true; defer g_log_quiet = false

	// 1. Sheet ID sequence: A..Z, Aa..Za, Ab..Zz (capped at 702)
	b: [2]u8
	testing.expect_value(t, sheet_rank_to_str(0, &b), "A")
	testing.expect_value(t, sheet_rank_to_str(25, &b), "Z")
	testing.expect_value(t, sheet_rank_to_str(26, &b), "Aa")
	testing.expect_value(t, sheet_rank_to_str(27, &b), "Ba")
	testing.expect_value(t, sheet_rank_to_str(51, &b), "Za")
	testing.expect_value(t, sheet_rank_to_str(52, &b), "Ab")
	testing.expect_value(t, sheet_rank_to_str(701, &b), "Zz")
	r_aa, ok_aa := sheet_str_to_rank("Aa")
	testing.expect(t, ok_aa && r_aa == 26, "parse Aa")
	r_zz, ok_zz := sheet_str_to_rank("Zz")
	testing.expect(t, ok_zz && r_zz == 701, "parse Zz")

	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, "build/out", context.allocator), "app_init")
	defer app_destroy(&app)

	// 2. Initial state: 12x12" Sheet A + Label A
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Sheet), 1)
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Label), 1)
	testing.expect_value(t, flat_item_computed_id(&app.vector_space.items[0]), "A")
	testing.expect_value(t, flat_item_computed_id(&app.vector_space.items[1]), "A")
	testing.expect(t, math.abs(app.vector_space.items[0].size_mm.x - 304.8) < 1e-6 && math.abs(app.vector_space.items[0].size_mm.y - 304.8) < 1e-6, "12x12 inch default sheet")
	testing.expect_value(t, app.vector_space.items[1].parent_id, app.vector_space.items[0].id)

	// Load cabinet_v1 first (initializes 3D model & resets Vector Space to Sheet A + Label A)
	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "cabinet_v1"}), "load cabinet_v1")
	sh_a_id := app.vector_space.items[0].id

	// 3. Duplicate Sheet A -> Sheet B + Label B; delete B and duplicate A -> reuses B
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = sh_a_id, additive = false}), "select A")
	testing.expect(t, app_execute_command(&app, Cmd_Duplicate_Selected_Flats{ephemeral = false}), "dup A -> B")
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Sheet), 2)
	sh_b_id := app.vector_space.selected_item
	b_idx := vector_space_find_by_id(&app.vector_space, sh_b_id)
	testing.expect_value(t, flat_item_computed_id(&app.vector_space.items[b_idx]), "B")
	testing.expect(t, app_execute_command(&app, Cmd_Add_Sheet{size_mm = {304.8, 304.8}}), "add C")
	sh_c_id := app.vector_space.selected_item
	c_idx := vector_space_find_by_id(&app.vector_space, sh_c_id)
	testing.expect_value(t, flat_item_computed_id(&app.vector_space.items[c_idx]), "C")
	testing.expect(t, app_execute_command(&app, Cmd_Remove_Flat{flat_id = sh_b_id}), "delete B")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = sh_a_id, additive = false}), "select A")
	testing.expect(t, app_execute_command(&app, Cmd_Duplicate_Selected_Flats{ephemeral = false}), "dup A reuses B")
	b2_idx := vector_space_find_by_id(&app.vector_space, app.vector_space.selected_item)
	testing.expect_value(t, flat_item_computed_id(&app.vector_space.items[b2_idx]), "B")

	// Move Sheet B to {400, 0} and Sheet C to {800, 0}
	app.vector_space.items[b2_idx].pos_mm = {400, 0}
	c_idx = vector_space_find_by_id(&app.vector_space, sh_c_id)
	app.vector_space.items[c_idx].pos_mm = {800, 0}
	vector_space_recompute_ids(&app.vector_space)

	// 4. Send parts 0 and 2 onto Sheet A -> A1 and A2
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0, additive = true}), "select 0")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 2, additive = true}), "select 2")
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "send 0 & 2")
	p0_idx := vector_space_find_by_body(&app.vector_space, 0)
	p2_idx := vector_space_find_by_body(&app.vector_space, 2)
	p0_id := app.vector_space.items[p0_idx].id
	p2_id := app.vector_space.items[p2_idx].id
	testing.expect_value(t, flat_item_computed_id(&app.vector_space.items[p0_idx]), "A1")
	testing.expect_value(t, flat_item_computed_id(&app.vector_space.items[p2_idx]), "A2")

	// 5. Duplicate part 0 and move clone onto Sheet B -> both instances become AB1; duplicate part 2 onto B -> AB2
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = p0_id, additive = false}), "select p0")
	testing.expect(t, app_execute_command(&app, Cmd_Duplicate_Selected_Flats{ephemeral = false}), "dup p0")
	p0_clone_id := app.vector_space.selected_item
	testing.expect(t, app_execute_command(&app, Cmd_Translate_Selected_Flats{delta_mm = {400, 0}}), "move p0 clone to Sheet B")
	testing.expect_value(t, flat_item_computed_id(&app.vector_space.items[vector_space_find_by_id(&app.vector_space, p0_id)]), "AB1")
	testing.expect_value(t, flat_item_computed_id(&app.vector_space.items[vector_space_find_by_id(&app.vector_space, p0_clone_id)]), "AB1")

	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = p2_id, additive = false}), "select p2")
	testing.expect(t, app_execute_command(&app, Cmd_Duplicate_Selected_Flats{ephemeral = false}), "dup p2")
	testing.expect(t, app_execute_command(&app, Cmd_Translate_Selected_Flats{delta_mm = {400, 0}}), "move p2 clone to Sheet B")
	testing.expect_value(t, flat_item_computed_id(&app.vector_space.items[vector_space_find_by_id(&app.vector_space, p2_id)]), "AB2")

	// Add Label to part 0 -> mirrors "AB1" with single-line open stroke paths (SVG has no trailing Z on label path)
	testing.expect(t, app_execute_command(&app, Cmd_Add_Label{parent_id = p0_id, text_height_mm = 8.0, anchor = .Free}), "add label to p0")
	plbl_idx := vector_space_find_by_id(&app.vector_space, app.vector_space.selected_item)
	testing.expect_value(t, flat_item_computed_id(&app.vector_space.items[plbl_idx]), "AB1")
	plbl_proj := vector_space_get_label_proj(&app.vector_space, &app.vector_space.items[plbl_idx])
	testing.expect(t, plbl_proj != nil && len(plbl_proj.loops) > 0 && plbl_proj.loops[0].is_open, "label uses open stroke loops")

	// Move p0 off all sheets -> "?1" fallback; move back -> "AB1"
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = p0_id, additive = false}), "select p0")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = p0_clone_id, additive = true}), "select p0 clone")
	testing.expect(t, app_execute_command(&app, Cmd_Translate_Selected_Flats{delta_mm = {0, 1000}}), "move off sheets")
	testing.expect_value(t, flat_item_computed_id(&app.vector_space.items[vector_space_find_by_id(&app.vector_space, p0_id)]), "?1")
	testing.expect_value(t, flat_item_computed_id(&app.vector_space.items[vector_space_find_by_id(&app.vector_space, app.vector_space.items[plbl_idx].id)]), "?1")
	testing.expect(t, app_execute_command(&app, Cmd_Translate_Selected_Flats{delta_mm = {0, -1000}}), "move back")
	testing.expect_value(t, flat_item_computed_id(&app.vector_space.items[vector_space_find_by_id(&app.vector_space, p0_id)]), "AB1")

	svg, ok_svg := export_vector_space_svg(&app.vector_space, context.temp_allocator)
	testing.expect(t, ok_svg && strings.contains(svg, "id=\"sheets\"") && strings.contains(svg, "id=\"parts\"") && strings.contains(svg, "id=\"labels\""), "single-file multi-group SVG")
	dxf, ok_dxf := export_vector_space_dxf(&app.vector_space, context.temp_allocator)
	testing.expect(t, ok_dxf && strings.contains(dxf, "SHEET\n62\n5\n") && strings.contains(dxf, "LABEL\n62\n1\n"), "single-file multi-color DXF")
}

@(test)
test_vector_space_sheet_move_duplicate_cancel_and_parenting :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	context.allocator = mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	g_log_quiet = true; defer g_log_quiet = false

	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, "build/out", context.allocator), "app_init")
	defer app_destroy(&app)

	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "cabinet_v1"}), "load cabinet_v1")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0, additive = true}), "select 0")
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "send 0")

	sh_a_id := app.vector_space.items[0].id
	lbl_a_id := app.vector_space.items[1].id
	p0_idx := vector_space_find_by_body(&app.vector_space, 0)
	p0_id := app.vector_space.items[p0_idx].id
	p0_orig := app.vector_space.items[p0_idx].pos_mm

	// 1. Selecting Sheet A + Part 0 together and translating must NOT double-move Part 0
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = sh_a_id, additive = false}), "select Sheet A")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = p0_id, additive = true}), "also select Part 0")
	testing.expect(t, app_execute_command(&app, Cmd_Translate_Selected_Flats{delta_mm = {100, 50}}), "translate both")
	p0_after := app.vector_space.items[vector_space_find_by_body(&app.vector_space, 0)].pos_mm
	testing.expect(t, math.abs((p0_after.x - p0_orig.x) - 100.0) < 1e-6 && math.abs((p0_after.y - p0_orig.y) - 50.0) < 1e-6, "no double-move when sheet + part both selected")

	// Moving only Sheet A moves Part 0 and Label A along with it
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = sh_a_id, additive = false}), "select Sheet A only")
	testing.expect(t, app_execute_command(&app, Cmd_Translate_Selected_Flats{delta_mm = {25, -10}}), "translate Sheet A")
	p0_after2 := app.vector_space.items[vector_space_find_by_body(&app.vector_space, 0)].pos_mm
	testing.expect(t, math.abs((p0_after2.x - p0_after.x) - 25.0) < 1e-6, "Sheet A carries contained Part 0")

	// 2. Ctrl+D on Sheet A alone duplicates ONLY Sheet + Label (not Part 0)
	testing.expect(t, app_execute_command(&app, Cmd_Duplicate_Selected_Flats{ephemeral = false}), "dup Sheet A alone")
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Sheet), 2)
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Label), 2)
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Part), 1)
	// Delete Sheet B (cascades Label B)
	testing.expect(t, app_execute_command(&app, Cmd_Delete_Selected_Flats{}), "delete Sheet B")
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Sheet), 1)
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Label), 1)

	// 3. Box-select crossing inside Sheet A selects ONLY Part 0 (sheet crossing tests perimeter only!)
	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016}, nil)
	vr := app.ui.vector_rect
	p0_r := app_flat_item_screen_rect(&app.vector_space, vr, &app.vector_space.items[vector_space_find_by_id(&app.vector_space, p0_id)])
	testing.expect(t, app_execute_command(&app, Cmd_Clear_Selection{}), "clear")
	// Drag Right->Left (crossing) strictly inside Sheet A over Part 0
	testing.expect(t, app_execute_command(&app, Cmd_Box_Select{in_vector = true, start_pos = {p0_r.x1 + 2, p0_r.y1 + 2}, end_pos = {p0_r.x0 - 2, p0_r.y0 - 2}}), "crossing box inside sheet")
	testing.expect(t, app.vector_space.items[vector_space_find_by_id(&app.vector_space, p0_id)].selected, "part 0 selected")
	testing.expect(t, !app.vector_space.items[vector_space_find_by_id(&app.vector_space, sh_a_id)].selected, "sheet A NOT grabbed by interior crossing box")

	// 4. Ctrl+D ephemeral cancel deletes duplicates and restores previous selection
	testing.expect(t, app_execute_command(&app, Cmd_Duplicate_Selected_Flats{ephemeral = true}), "ephemeral dup")
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Part), 2)
	app_begin_vector_transform(&app, {200, 200}, true)
	app_cancel_vector_transform(&app)
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Part), 1)
	testing.expect(t, app.vector_space.items[vector_space_find_by_id(&app.vector_space, p0_id)].selected, "prior selection restored")

	// 5. Dragging Label A far outside Sheet A preserves its explicit parent_id = Sheet A
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = lbl_a_id, additive = false}), "select Label A")
	testing.expect(t, app_execute_command(&app, Cmd_Translate_Selected_Flats{delta_mm = {900, 900}}), "drag Label A far away")
	l_idx := vector_space_find_by_id(&app.vector_space, lbl_a_id)
	testing.expect_value(t, app.vector_space.items[l_idx].parent_id, sh_a_id)
	testing.expect_value(t, flat_item_computed_id(&app.vector_space.items[l_idx]), "A")

	// 6. Duplicating Part 0 and reloading cabinet_v2 updates BOTH Part 0 instances in lockstep
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = p0_id, additive = false}), "select Part 0")
	testing.expect(t, app_execute_command(&app, Cmd_Duplicate_Selected_Flats{ephemeral = false}), "dup Part 0")
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Part), 2)
	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "cabinet_v2"}), "reload cabinet_v2")
	for &it in app.vector_space.items {
		if it.kind == .Part {
			testing.expect_value(t, it.diff_kind, Diff_Kind.Modified)
			testing.expect(t, math.abs(it.delta_w_mm - 18.0) < 1e-4, "both instances updated width +18mm")
		}
	}

	// 7. Sheet edge-only hover/pick & transform requires existing selection
	testing.expect(t, app_execute_command(&app, Cmd_Clear_Selection{}), "clear selection")
	sh_a := &app.vector_space.items[vector_space_find_by_id(&app.vector_space, sh_a_id)]
	sh_center_px := vector_mm_to_screen(&app.vector_space, vr, flat_item_world_center_mm(&app.vector_space, sh_a))
	sh_edge_px := vector_mm_to_screen(&app.vector_space, vr, sh_a.pos_mm + Vec2_f64{sh_a.size_mm.x * 0.5, 0})
	testing.expect_value(t, app_pick_vector_item(&app.vector_space, vr, sh_center_px, false, .Overlay), FLAT_ITEM_NONE)
	testing.expect_value(t, app_pick_vector_item(&app.vector_space, vr, sh_edge_px, false, .Overlay), sh_a_id)
	app.vector_space.hovered_item = sh_a_id
	app_begin_vector_transform(&app, sh_edge_px, false)
	testing.expect(t, !app.vec_transform_active, "transform must not start without selection")
}

@(test)
test_fusion_component_tree_layers_sheet_metal_and_token_diff :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	context.allocator = mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	g_log_quiet = true; defer g_log_quiet = false

	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, "build/out", context.allocator), "app_init")
	defer app_destroy(&app)

	// 1. Load fusion_v1 and verify component eligibility analysis
	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "fusion_v1"}), "load fusion_v1")
	snap := app_get_snapshot(&app)
	testing.expect(t, snap != nil, "snap loaded")
	testing.expect_value(t, len(snap.model.components), 5)
	testing.expect_value(t, len(snap.model.nodes), 6)

	// Panel_Engraved (1), Rib (2), BentBracket (3) are lay-flattable; BevelBlock (4) is NOT
	testing.expect(t, snap.comp_analysis[1].lay_flattable && snap.comp_analysis[1].has_engrave && snap.comp_analysis[1].has_score, "panel_eng eligible with engrave+score")
	testing.expect(t, snap.comp_analysis[2].lay_flattable, "rib eligible")
	testing.expect(t, snap.comp_analysis[3].lay_flattable && snap.comp_analysis[3].has_score, "bent bracket eligible via flat solid")
	testing.expect(t, !snap.comp_analysis[4].lay_flattable, "bevel block rejected")
	testing.expect_value(t, snap.comp_analysis[4].rejection, Plate_Rejection_Reason.Angled_Or_Curved_Faces)

	// Companion flat solid (body 5) and score surfaces (6,7,8) are FLAT_ONLY and hidden in 3D
	testing.expect(t, brep_body_is_flat_only(&snap.model, 5), "bent flat solid is flat-only")
	testing.expect(t, app_is_body_hidden_in_design(&app, 5), "bent flat solid hidden in 3D")
	testing.expect(t, !app_is_body_hidden_in_design(&app, 3), "bent sheet metal body visible in 3D")

	// 2. Select SubAsm:1 (node 0) -> recursively selects Panel_Engraved:1 (0), Rib:1 (1), Rib:2 (2)
	testing.expect(t, app_execute_command(&app, Cmd_Select_Node{node_idx = 0, additive = true}), "select SubAsm:1")
	testing.expect_value(t, app_selected_part_count(&app), 3)
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "send SubAsm flat")
	testing.expect(t, !app.flat_prompt.active, "no prompt for valid subtree")
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Part), 2) // Panel_Engraved (qty=1) + Rib (qty=2)

	// Both Rib:1 (body 1) and Rib:2 (body 2) must now be hidden in 3D Design Space!
	testing.expect(t, app_is_body_hidden_in_design(&app, 1), "Rib:1 hidden in 3D")
	testing.expect(t, app_is_body_hidden_in_design(&app, 2), "Rib:2 hidden in 3D")

	// Verify Panel_Engraved layers: 2 Cut (outer+hole), 2 Engrave (outer+island), 2 Score (1 front + 1 back, deduplicated!)
	p_eng_idx := vector_space_find_by_token(&app.vector_space, "tok:panel_eng")
	p_rib_idx := vector_space_find_by_token(&app.vector_space, "tok:rib")
	testing.expect(t, p_eng_idx >= 0 && p_rib_idx >= 0, "parts keyed by token")
	testing.expect_value(t, app.vector_space.items[p_rib_idx].qty, u32(2))
	cut_cnt, engr_cnt, score_cnt := 0, 0, 0
	p_eng_slot := proj_pool_slot(&app.vector_space.proj_pool, app.vector_space.items[p_eng_idx].proj_id)
	testing.expect(t, p_eng_slot >= 0, "Panel_Engraved in Proj_Pool")
	for li in 0 ..< int(app.vector_space.proj_pool.loop_count[p_eng_slot]) {
		lp := app.vector_space.proj_pool.loops[int(app.vector_space.proj_pool.loop_start[p_eng_slot]) + li]
		switch Proj_Layer(lp.layer) {
		case .Cut:     cut_cnt += 1
		case .Engrave: engr_cnt += 1
		case .Score:   score_cnt += 1
		}
	}
	testing.expect_value(t, cut_cnt, 2)
	testing.expect_value(t, engr_cnt, 2)
	testing.expect_value(t, score_cnt, 2)

	// 3. Select BentBracket (body 3) + BevelBlock (body 4) -> Send_Flat triggers confirmation prompt
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 3, additive = true}), "select BentBracket")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 4, additive = true}), "select BevelBlock")
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "trigger prompt")
	testing.expect(t, app.flat_prompt.active && app.flat_prompt.invalid_count == 1 && app.flat_prompt.valid_count == 1, "prompt active with 1 invalid, 1 valid")
	testing.expect(t, app.flat_prompt.marked_bodies[4], "BevelBlock marked")

	// Proceed with valid parts only -> adds BentBracket (100x50 flat solid + 1 bend score line)
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{skip_non_flat = true}), "proceed valid only")
	testing.expect(t, !app.flat_prompt.active, "prompt cleared")
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Part), 3)
	p_bent_idx := vector_space_find_by_token(&app.vector_space, "tok:bent")
	testing.expect(t, p_bent_idx >= 0, "BentBracket in vector space")
	bent_sz := flat_item_local_size_mm(&app.vector_space, &app.vector_space.items[p_bent_idx])
	testing.expect(t, math.abs(bent_sz.x - 100.0) < 1e-4 && math.abs(bent_sz.y - 50.0) < 1e-4, "BentBracket uses 100x50 companion flat solid")

	// 4. Flip Front/Back on Panel_Engraved -> flips side cleanly
	p_eng_id := app.vector_space.items[p_eng_idx].id
	testing.expect(t, app_execute_command(&app, Cmd_Flip_Flat_Side{item_id = p_eng_id}), "flip side")
	testing.expect(t, app.vector_space.items[vector_space_find_by_id(&app.vector_space, p_eng_id)].flipped_side, "flipped_side = true")
	testing.expect(t, app_execute_command(&app, Cmd_Flip_Flat_Side{item_id = p_eng_id}), "flip back")
	testing.expect(t, !app.vector_space.items[vector_space_find_by_id(&app.vector_space, p_eng_id)].flipped_side, "flipped_side = false")

	// Move Panel_Engraved manually before diff to verify placement preservation across rename + reparent
	p_eng_idx = vector_space_find_by_id(&app.vector_space, p_eng_id)
	app.vector_space.items[p_eng_idx].pos_mm = {55.0, 66.0}

	// 5. Verify multi-layer SVG & DXF export (even-odd compound engrave + score + cut)
	svg, ok_svg := export_vector_space_svg(&app.vector_space, context.temp_allocator)
	testing.expect(t, ok_svg && strings.contains(svg, "id=\"score\"") && strings.contains(svg, "id=\"engrave\"") && strings.contains(svg, "fill-rule=\"evenodd\""), "multi-layer SVG")
	dxf, ok_dxf := export_vector_space_dxf(&app.vector_space, context.temp_allocator)
	testing.expect(t, ok_dxf && strings.contains(dxf, "SCORE\n62\n3\n") && strings.contains(dxf, "ENGRAVE\n62\n6\n"), "multi-layer DXF")

	// 6. Load fusion_v2 -> Panel_Engraved renamed + moved out produces ZERO false diff;
	//    Rib wider (+15mm) + qty 2->1 produces 1 Geometry_Changed conflict (with Quantity reason).
	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "fusion_v2"}), "load fusion_v2")
	testing.expect(t, app.diff.active, "diff active")
	testing.expect_value(t, app.diff.moved_count, 0)
	testing.expect_value(t, app.diff.modified_count, 1)
	testing.expect_value(t, app.diff.removed_count, 0)
	testing.expect_value(t, len(app.diff.changes), 1)
	testing.expect_value(t, app.diff.changes[0].conflict, Diff_Conflict_Kind.Geometry_Changed)
	testing.expect_value(t, app.diff.changes[0].old_qty, u32(2))
	testing.expect_value(t, app.diff.changes[0].new_qty, u32(1))
	testing.expect(t, .Quantity in app.diff.changes[0].reasons, "Quantity reason flagged on Rib")

	p_eng_after := &app.vector_space.items[vector_space_find_by_id(&app.vector_space, p_eng_id)]
	testing.expect_value(t, p_eng_after.diff_kind, Diff_Kind.Unchanged)
	testing.expect_value(t, flat_item_name(&app.vector_space, p_eng_after), "Panel_Engraved_Renamed")
	testing.expect(t, math.abs(p_eng_after.pos_mm.x - 55.0) < 1e-6 && math.abs(p_eng_after.pos_mm.y - 66.0) < 1e-6, "placement preserved across rename + reparent")

	p_rib_after := &app.vector_space.items[vector_space_find_by_token(&app.vector_space, "tok:rib")]
	testing.expect_value(t, p_rib_after.diff_kind, Diff_Kind.Modified)
	testing.expect(t, flat_item_has_pending_proj(p_rib_after), "Rib update staged in pending_proj")
	testing.expect_value(t, p_rib_after.qty, u32(2))
	testing.expect(t, math.abs(p_rib_after.delta_w_mm - 15.0) < 1e-4, "Rib width +15mm staged")

	// Resolve Rib update -> swaps pending_proj -> proj and updates qty 2 -> 1
	testing.expect(t, app_execute_command(&app, Cmd_Resolve_Diff_Accept{change_idx = 0}), "resolve accept Rib update")
	p_rib_resolved := &app.vector_space.items[vector_space_find_by_token(&app.vector_space, "tok:rib")]
	testing.expect_value(t, p_rib_resolved.qty, u32(1))
	testing.expect(t, !flat_item_has_pending_proj(p_rib_resolved), "pending_proj cleared on accept")
	testing.expect_value(t, p_rib_resolved.diff_kind, Diff_Kind.Unchanged)
	testing.expect_value(t, app.diff.unresolved_count, 0)
}

@(test)
test_golden_layflat_valid_brp0 :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	context.allocator = mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	g_log_quiet = true; defer g_log_quiet = false

	// 1. Direct snapshot analysis + per-component 2D projection on real Fusion export
	raw, rerr := os.read_entire_file("tests/golden/layflat_valid.brp0", context.temp_allocator)
	testing.expect(t, rerr == nil && len(raw) > 0, "read tests/golden/layflat_valid.brp0")
	snap, lerr := snapshot_create_from_bytes(raw, 1, "layflat_valid", nil, context.allocator)
	testing.expect(t, lerr == .None && snap != nil, "snapshot_create_from_bytes")
	defer snapshot_destroy(snap, context.allocator)

	testing.expect_value(t, len(snap.model.components), 92)
	testing.expect_value(t, len(snap.model.nodes), 154)
	testing.expect_value(t, len(snap.model.bodies), 586)

	leaf_count := 0
	engrave_comp_count := 0
	found_sm := false
	for ci in 0 ..< len(snap.model.components) {
		comp := snap.model.components[ci]
		if (comp.flags & BRP0_COMP_FLAG_LEAF) == 0 { continue }
		leaf_count += 1
		ca := snap.comp_analysis[ci]
		cname := brep_component_name(&snap.model, ci)
		testing.expectf(t, ca.lay_flattable && ca.rejection == .None, "leaf '%s' (ci=%d) rejected: %v", cname, ci, ca.rejection)
		if ca.has_engrave { engrave_comp_count += 1 }
		if (comp.flags & BRP0_COMP_FLAG_SHEET_METAL) != 0 && cname == "Component124" {
			found_sm = true
			testing.expect_value(t, comp.flat_body_id, u32(585))
			testing.expect(t, brep_body_is_flat_only(&snap.model, 585), "Component124_Flat is flat-only")
		}

		for flip in ([2]bool{false, true}) {
			proj, perr := project_component_flat(&snap.model, ci, ca, flip, context.temp_allocator)
			testing.expectf(t, perr == .None, "project_component_flat '%s' flip=%v err=%v", cname, flip, perr)
			testing.expectf(t, proj.bbox.max.x > proj.bbox.min.x && proj.bbox.max.y > proj.bbox.min.y, "valid bbox '%s' flip=%v", cname, flip)
			cut_cnt, engr_cnt, score_cnt := 0, 0, 0
			for lp in proj.loops {
				if !lp.is_open && len(lp.segments) >= 2 {
					for si in 0 ..< len(lp.segments) {
						next_si := (si + 1) % len(lp.segments)
						gap := math.hypot(lp.segments[si].p1.x - lp.segments[next_si].p0.x, lp.segments[si].p1.y - lp.segments[next_si].p0.y)
						testing.expectf(t, gap <= 1e-2, "watertight loop gap %.4f on '%s' flip=%v layer=%v", gap, cname, flip, lp.layer)
					}
				}
				switch lp.layer {
				case .Cut:     cut_cnt += 1
				case .Engrave: engr_cnt += 1
				case .Score:   score_cnt += 1
				}
			}
			testing.expectf(t, cut_cnt >= 1, "Cut loops >= 1 on '%s' flip=%v", cname, flip)
			if !flip {
				if ca.has_engrave { testing.expectf(t, engr_cnt >= 1, "Engrave loops >= 1 on '%s'", cname) }
				if ca.has_score { testing.expectf(t, score_cnt >= 1, "Score loops >= 1 on '%s'", cname) }
			}
		}
	}
	testing.expect_value(t, leaf_count, 79)
	testing.expect_value(t, engrave_comp_count, 8)
	testing.expect(t, found_sm, "Component124 sheet metal verified")

	// 2. Synthetic 3 mm plate with a 5-deg drafted NURBS wall (lateral excursion ~0.26 mm > 0.05 mm) must reject
	{
		b: BRP0_Builder
		brep_builder_init(&b, context.temp_allocator)
		brep_append_box_faces(&b, 0, 0, 0, 0, 100.0, 50.0, 3.0)
		draft_fid := u32(len(b.faces))
		draft_idx_start := u32(len(b.mesh_indices))
		brep_add_quad_mesh(&b, {0, 0, 0}, {0, 50, 0}, {0.2625, 50, 3}, {0.2625, 0, 3}, {-0.9962, 0, 0.0872}, draft_fid, 0)
		draft_idx_count := u32(len(b.mesh_indices)) - draft_idx_start
		append(&b.faces, BRP0_Face{
			origin           = {0, 0, 0},
			normal           = {-0.9962, 0, 0.0872},
			u_axis           = {0, 1, 0},
			v_axis           = {0.0872, 0, 0.9962},
			area             = 150.0,
			body_id          = 0,
			surface_type     = u32(Surface_Type.Nurbs),
			mesh_index_start = draft_idx_start,
			mesh_index_count = draft_idx_count,
		})
		draft_y_fid := u32(len(b.faces))
		draft_y_idx_start := u32(len(b.mesh_indices))
		brep_add_quad_mesh(&b, {100, 0, 0}, {0, 0, 0}, {0, 0.2625, 3}, {100, 0.2625, 3}, {0, -0.9962, 0.0872}, draft_y_fid, 0)
		draft_y_idx_count := u32(len(b.mesh_indices)) - draft_y_idx_start
		append(&b.faces, BRP0_Face{
			origin           = {0, 0, 0},
			normal           = {0, -0.9962, 0.0872},
			u_axis           = {-1, 0, 0},
			v_axis           = {0, 0.0872, 0.9962},
			area             = 300.0,
			body_id          = 0,
			surface_type     = u32(Surface_Type.Nurbs),
			mesh_index_start = draft_y_idx_start,
			mesh_index_count = draft_y_idx_count,
		})
		noff, nlen := brep_builder_add_string(&b, "DraftPlate")
		toff, tlen := brep_builder_add_string(&b, "tok:draft_plate")
		append(&b.bodies, BRP0_Body{
			bbox_min = {0, 0, 0}, bbox_max = {100, 50, 3},
			face_start = 0, face_count = u32(len(b.faces)),
			name_offset = noff, name_len = nlen, body_id = 0, component_idx = 0, node_idx = 0,
			flags = BRP0_BODY_FLAG_SOLID,
		})
		append(&b.components, BRP0_Component{
			token_offset = toff, token_len = tlen,
			name_offset = noff, name_len = nlen,
			flat_body_id = 0, visible_qty = 1, flags = BRP0_COMP_FLAG_LEAF,
		})
		append(&b.nodes, BRP0_Node{
			parent_node = max(u32), component_idx = 0, display_body_id = 0,
			name_offset = noff, name_len = nlen, depth = 0, flags = BRP0_NODE_FLAG_LEAF,
		})
		draft_raw := brep_builder_serialize(&b, context.temp_allocator)
		draft_snap, d_err := snapshot_create_from_bytes(draft_raw, 2, "draft_plate", nil, context.allocator)
		testing.expect(t, d_err == .None && draft_snap != nil, "draft snapshot created")
		defer snapshot_destroy(draft_snap, context.allocator)
		testing.expect(t, !draft_snap.comp_analysis[0].lay_flattable, "5-deg NURBS draft rejected")
		testing.expect_value(t, draft_snap.comp_analysis[0].rejection, Plate_Rejection_Reason.Angled_Or_Curved_Faces)
	}

	// 3. Full App_State headless command pipeline: Load -> Select All -> Send Flat -> Export SVG & DXF
	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, "build/out", context.allocator), "app_init")
	defer app_destroy(&app)

	testing.expect(t, app_execute_command(&app, Cmd_Load_File{path = "tests/golden/layflat_valid.brp0"}), "load layflat_valid")
	testing.expect(t, app_execute_command(&app, Cmd_Select_All_Parts{}), "select_all_parts")
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{skip_non_flat = false}), "send_flat all")
	testing.expect(t, !app.flat_prompt.active, "no invalid prompt on layflat_valid")
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Part), 79)

	app_snap := app_get_snapshot(&app)
	testing.expect(t, app_snap != nil, "app snap non-nil")
	for bi in 0 ..< len(app_snap.model.bodies) {
		testing.expectf(t, app_is_body_hidden_in_design(&app, u32(bi)), "body %d hidden in Design Space after Send Flat", bi)
	}

	svg, ok_svg := export_vector_space_svg(&app.vector_space, context.temp_allocator)
	testing.expect(t, ok_svg && strings.contains(svg, "id=\"parts\"") && strings.contains(svg, "id=\"score\"") && strings.contains(svg, "id=\"engrave\""), "golden SVG export")
	testing.expect(t, strings.contains(svg, " C "), "golden SVG contains native cubic Bezier C commands")
	dxf, ok_dxf := export_vector_space_dxf(&app.vector_space, context.temp_allocator)
	testing.expect(t, ok_dxf && strings.contains(dxf, "OUTER") && strings.contains(dxf, "SCORE\n62\n3\n") && strings.contains(dxf, "ENGRAVE\n62\n6\n"), "golden DXF export")
	testing.expect(t, strings.contains(dxf, "POLYLINE") && !strings.contains(dxf, "\nSPLINE\n"), "golden DXF remains R12 POLYLINE without SPLINE")
}

@(test)
test_adaptive_nurbs_subdivision :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	context.allocator = mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)

	b: BRP0_Builder
	brep_builder_init(&b, context.temp_allocator)

	// Edge 0: Multi-turn degree-3 B-spline spiral (20 ctrl pts, clamped knots)
	DEG :: 3
	SP_N :: 20
	sp_ctrl_start := u32(len(b.nurbs_ctrls))
	for i in 0 ..< SP_N {
		theta := f64(i) * 0.72
		rad := 4.0 + f64(i) * 1.4
		append(&b.nurbs_ctrls, BRP0_Nurbs_Ctrl{
			pos    = {rad * math.cos(theta), rad * math.sin(theta), 0.0},
			weight = 1.0,
		})
	}
	sp_knot_start := u32(len(b.nurbs_knots))
	for _ in 0 ..= DEG { append(&b.nurbs_knots, 0.0) }
	for k in 1 ..< (SP_N - DEG) { append(&b.nurbs_knots, f64(k)) }
	max_u_sp := f64(SP_N - DEG)
	for _ in 0 ..= DEG { append(&b.nurbs_knots, max_u_sp) }
	sp_knot_count := u32(len(b.nurbs_knots)) - sp_knot_start
	append(&b.edges, BRP0_Edge{
		curve_type       = u32(Curve_Type.Nurbs),
		nurbs_degree     = DEG,
		nurbs_ctrl_start = sp_ctrl_start,
		nurbs_ctrl_count = SP_N,
		nurbs_knot_start = sp_knot_start,
		nurbs_knot_count = sp_knot_count,
	})

	// Edge 1: Collinear straight degree-3 B-spline (6 ctrl pts across 3 spans)
	ST_N :: 6
	st_ctrl_start := u32(len(b.nurbs_ctrls))
	for i in 0 ..< ST_N {
		append(&b.nurbs_ctrls, BRP0_Nurbs_Ctrl{pos = {f64(i) * 20.0, 0.0, 0.0}, weight = 1.0})
	}
	st_knot_start := u32(len(b.nurbs_knots))
	for _ in 0 ..= DEG { append(&b.nurbs_knots, 0.0) }
	for k in 1 ..< (ST_N - DEG) { append(&b.nurbs_knots, f64(k)) }
	max_u_st := f64(ST_N - DEG)
	for _ in 0 ..= DEG { append(&b.nurbs_knots, max_u_st) }
	st_knot_count := u32(len(b.nurbs_knots)) - st_knot_start
	append(&b.edges, BRP0_Edge{
		curve_type       = u32(Curve_Type.Nurbs),
		nurbs_degree     = DEG,
		nurbs_ctrl_start = st_ctrl_start,
		nurbs_ctrl_count = ST_N,
		nurbs_knot_start = st_knot_start,
		nurbs_knot_count = st_knot_count,
	})

	raw := brep_builder_serialize(&b, context.temp_allocator)
	model, lerr := brep_load_from_bytes(raw)
	testing.expect(t, lerr == .None, "load synthetic nurbs model")

	basis := Planar_Basis{origin = {0, 0, 0}, u = {1, 0, 0}, v = {0, 1, 0}, n = {0, 0, 1}}
	pts_sp, ok_sp := brep_tessellate_curve_2d(&model, model.edges[0], basis, {}, true, false, NURBS_CHORD_TOL_MM, context.temp_allocator)
	testing.expect(t, ok_sp, "spiral tessellated")
	testing.expectf(t, len(pts_sp) > 80, "spiral point count %d > 80", len(pts_sp))

	// Check max deviation of dense reference samples against adaptive polyline <= 0.025 mm
	max_dev: f64 = 0.0
	for s in 0 ..= 600 {
		u := max_u_sp * f64(s) / 600.0
		p3 := brep_eval_nurbs_at_u(&model, model.edges[0], u)
		p2 := Vec2_f64{p3.x, p3.y}
		best_d := f64(1e30)
		for i in 0 ..< len(pts_sp) - 1 {
			d := point_to_segment_dist2d(p2, pts_sp[i], pts_sp[i + 1])
			if d < best_d { best_d = d }
		}
		if best_d > max_dev { max_dev = best_d }
	}
	testing.expectf(t, max_dev <= 0.025, "spiral max deviation %.4f mm <= 0.025 mm", max_dev)

	// Reversed direction must yield exact reverse array
	pts_rev, ok_rev := brep_tessellate_curve_2d(&model, model.edges[0], basis, {}, true, true, NURBS_CHORD_TOL_MM, context.temp_allocator)
	testing.expect(t, ok_rev && len(pts_rev) == len(pts_sp), "reversed spiral same length")
	for i in 0 ..< len(pts_sp) {
		a := pts_sp[i]
		bpt := pts_rev[len(pts_rev) - 1 - i]
		testing.expect(t, math.hypot(a.x - bpt.x, a.y - bpt.y) <= 1e-9, "reversed matches forward")
	}

	// Straight spline stays compact (<= 8 pts across 3 knot spans)
	pts_st, ok_st := brep_tessellate_curve_2d(&model, model.edges[1], basis, {}, true, false, NURBS_CHORD_TOL_MM, context.temp_allocator)
	testing.expect(t, ok_st, "straight spline tessellated")
	testing.expectf(t, len(pts_st) <= 8, "straight spline compact (%d <= 8 pts)", len(pts_st))
}

@(test)
test_nurbs_to_cubic_beziers_svg :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	context.allocator = mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)

	b: BRP0_Builder
	brep_builder_init(&b, context.temp_allocator)

	// Edge 0: Degree-3 clamped spiral (20 ctrl pts -> exact 17 cubic Bezier spans via Boehm)
	SP_N :: 20
	DEG3 :: 3
	c0 := u32(len(b.nurbs_ctrls))
	for i in 0 ..< SP_N {
		theta := f64(i) * 0.72
		rad := 4.0 + f64(i) * 1.4
		append(&b.nurbs_ctrls, BRP0_Nurbs_Ctrl{pos = {rad * math.cos(theta), rad * math.sin(theta), 0}, weight = 1.0})
	}
	k0 := u32(len(b.nurbs_knots))
	for _ in 0 ..= DEG3 { append(&b.nurbs_knots, 0.0) }
	for k in 1 ..< (SP_N - DEG3) { append(&b.nurbs_knots, f64(k)) }
	u_max3 := f64(SP_N - DEG3)
	for _ in 0 ..= DEG3 { append(&b.nurbs_knots, u_max3) }
	append(&b.edges, BRP0_Edge{
		curve_type       = u32(Curve_Type.Nurbs),
		nurbs_degree     = DEG3,
		nurbs_ctrl_start = c0, nurbs_ctrl_count = SP_N,
		nurbs_knot_start = k0, nurbs_knot_count = u32(len(b.nurbs_knots)) - k0,
	})

	// Edge 1: Degree-2 clamped spline (5 ctrl pts -> exact 3 degree-elevated cubic Bezier spans)
	Q2_N :: 5
	DEG2 :: 2
	c1 := u32(len(b.nurbs_ctrls))
	q2_pts := [5]Vec3_f64{{0, 0, 0}, {10, 22, 0}, {25, -14, 0}, {40, 18, 0}, {55, 0, 0}}
	for p in q2_pts { append(&b.nurbs_ctrls, BRP0_Nurbs_Ctrl{pos = p, weight = 1.0}) }
	k1 := u32(len(b.nurbs_knots))
	for _ in 0 ..= DEG2 { append(&b.nurbs_knots, 0.0) }
	for k in 1 ..< (Q2_N - DEG2) { append(&b.nurbs_knots, f64(k)) }
	u_max2 := f64(Q2_N - DEG2)
	for _ in 0 ..= DEG2 { append(&b.nurbs_knots, u_max2) }
	append(&b.edges, BRP0_Edge{
		curve_type       = u32(Curve_Type.Nurbs),
		nurbs_degree     = DEG2,
		nurbs_ctrl_start = c1, nurbs_ctrl_count = Q2_N,
		nurbs_knot_start = k1, nurbs_knot_count = u32(len(b.nurbs_knots)) - k1,
	})

	// Edge 2: Degree-5 clamped spline (8 ctrl pts -> Hermite cubic fit within 0.015 mm)
	D5_N :: 8
	DEG5 :: 5
	c2 := u32(len(b.nurbs_ctrls))
	for i in 0 ..< D5_N {
		append(&b.nurbs_ctrls, BRP0_Nurbs_Ctrl{
			pos    = {f64(i) * 8.0, 12.0 * math.sin(f64(i) * 0.8), 0},
			weight = 1.0,
		})
	}
	k2 := u32(len(b.nurbs_knots))
	for _ in 0 ..= DEG5 { append(&b.nurbs_knots, 0.0) }
	for k in 1 ..< (D5_N - DEG5) { append(&b.nurbs_knots, f64(k)) }
	u_max5 := f64(D5_N - DEG5)
	for _ in 0 ..= DEG5 { append(&b.nurbs_knots, u_max5) }
	append(&b.edges, BRP0_Edge{
		curve_type       = u32(Curve_Type.Nurbs),
		nurbs_degree     = DEG5,
		nurbs_ctrl_start = c2, nurbs_ctrl_count = D5_N,
		nurbs_knot_start = k2, nurbs_knot_count = u32(len(b.nurbs_knots)) - k2,
	})

	raw := brep_builder_serialize(&b, context.temp_allocator)
	model, lerr := brep_load_from_bytes(raw)
	testing.expect(t, lerr == .None, "load bezier conversion model")
	basis := Planar_Basis{origin = {0, 0, 0}, u = {1, 0, 0}, v = {0, 1, 0}, n = {0, 0, 1}}

	measure_max_bz_dev :: proc(model: ^BRP0_Model, edge: BRP0_Edge, u_max: f64, bzs: []Cubic_Bezier_2D) -> f64 {
		max_d: f64 = 0.0
		for s in 0 ..= 600 {
			p3 := brep_eval_nurbs_at_u(model, edge, u_max * f64(s) / 600.0)
			ref := Vec2_f64{p3.x, p3.y}
			best_d := f64(1e30)
			for bz in bzs {
				prev := bz.p0
				for ti in 1 ..= 64 {
					cur := cubic_bezier_eval(bz.p0, bz.c1, bz.c2, bz.p1, f64(ti) / 64.0)
					d := point_to_segment_dist2d(ref, prev, cur)
					if d < best_d { best_d = d }
					prev = cur
				}
			}
			if best_d > max_d { max_d = best_d }
		}
		return max_d
	}

	// 1. Degree-3 Boehm: exact 17 spans and <= 1e-6 mm deviation
	bz3, ok3 := brep_nurbs_to_cubic_beziers_2d(&model, model.edges[0], basis, {}, true, false, context.temp_allocator)
	testing.expect(t, ok3, "deg3 beziers ok")
	testing.expect_value(t, len(bz3), SP_N - DEG3)
	dev3 := measure_max_bz_dev(&model, model.edges[0], u_max3, bz3)
	testing.expectf(t, dev3 <= 0.005, "deg3 spiral dense sample distance %.6f mm", dev3)
	// Exact endpoint/span continuity check for Boehm
	for i in 0 ..< len(bz3) {
		p3_end := brep_eval_nurbs_at_u(&model, model.edges[0], f64(i + 1))
		testing.expectf(t, math.hypot(bz3[i].p1.x - p3_end.x, bz3[i].p1.y - p3_end.y) <= 1e-9, "deg3 span %d knot point exact", i)
		bz_mid := cubic_bezier_eval(bz3[i].p0, bz3[i].c1, bz3[i].c2, bz3[i].p1, 0.5)
		n_mid := brep_eval_nurbs_at_u(&model, model.edges[0], f64(i) + 0.5)
		testing.expectf(t, math.hypot(bz_mid.x - n_mid.x, bz_mid.y - n_mid.y) <= 1e-9, "deg3 span %d midpoint exact", i)
	}

	bz3_rev, ok3_rev := brep_nurbs_to_cubic_beziers_2d(&model, model.edges[0], basis, {}, true, true, context.temp_allocator)
	testing.expect(t, ok3_rev && len(bz3_rev) == len(bz3), "deg3 rev length matches")
	for i in 0 ..< len(bz3) {
		fwd := bz3[i]
		rev := bz3_rev[len(bz3) - 1 - i]
		testing.expect(t, math.hypot(fwd.p0.x - rev.p1.x, fwd.p0.y - rev.p1.y) <= 1e-9, "deg3 rev p0/p1")
		testing.expect(t, math.hypot(fwd.c1.x - rev.c2.x, fwd.c1.y - rev.c2.y) <= 1e-9, "deg3 rev c1/c2")
	}

	// 2. Degree-2 Boehm + exact elevation: exact 3 spans and <= 1e-9 midpoint error
	bz2, ok2 := brep_nurbs_to_cubic_beziers_2d(&model, model.edges[1], basis, {}, true, false, context.temp_allocator)
	testing.expect(t, ok2, "deg2 beziers ok")
	testing.expect_value(t, len(bz2), Q2_N - DEG2)
	for i in 0 ..< len(bz2) {
		bz_mid := cubic_bezier_eval(bz2[i].p0, bz2[i].c1, bz2[i].c2, bz2[i].p1, 0.5)
		n_mid := brep_eval_nurbs_at_u(&model, model.edges[1], f64(i) + 0.5)
		testing.expectf(t, math.hypot(bz_mid.x - n_mid.x, bz_mid.y - n_mid.y) <= 1e-9, "deg2 span %d midpoint exact", i)
	}

	// 3. Degree-5 Hermite cubic fit: <= 0.015 mm
	bz5, ok5 := brep_nurbs_to_cubic_beziers_2d(&model, model.edges[2], basis, {}, true, false, context.temp_allocator)
	testing.expect(t, ok5 && len(bz5) >= 3, "deg5 hermite beziers ok")
	dev5 := measure_max_bz_dev(&model, model.edges[2], u_max5, bz5)
	testing.expectf(t, dev5 <= 0.015, "deg5 max dev %.5f mm <= 0.015 mm", dev5)

	// 4. Exact cubic Bezier bbox extrema + SVG 'C' emission
	vs: Vector_Space_State
	vector_space_init(&vs, context.allocator)
	defer vector_space_destroy(&vs)
	proj := Proj_Face_2D{
		basis = basis,
		loops = make([dynamic]Proj_Loop, context.temp_allocator),
	}
	bbox_init := false
	lp := Proj_Loop{is_outer = true, is_open = true, layer = .Cut, segments = make([dynamic]Proj_Segment, context.temp_allocator)}
	for bz in bz3 {
		bbox2_expand_cubic_bezier(&proj.bbox, bz.p0, bz.c1, bz.c2, bz.p1, &bbox_init)
		append(&lp.segments, Proj_Segment{kind = .Cubic_Bezier, p0 = bz.p0, c1 = bz.c1, c2 = bz.c2, p1 = bz.p1})
	}
	append(&proj.loops, lp)
	// Verify bbox covers all sampled points tightly (exact extrema match sampled extrema within tolerance)
	samp_b: BBox2_f64
	samp_init := false
	for bz in bz3 {
		for s in 0 ..= 200 {
			bbox2_expand_point(&samp_b, cubic_bezier_eval(bz.p0, bz.c1, bz.c2, bz.p1, f64(s) / 200.0), &samp_init)
		}
	}
	testing.expect(t, math.abs(proj.bbox.min.x - samp_b.min.x) <= 1e-3 && math.abs(proj.bbox.max.x - samp_b.max.x) <= 1e-3, "bezier bbox exact x extrema")
	testing.expect(t, math.abs(proj.bbox.min.y - samp_b.min.y) <= 1e-3 && math.abs(proj.bbox.max.y - samp_b.max.y) <= 1e-3, "bezier bbox exact y extrema")

	_ = vector_space_upsert_flat(&vs, 0, 0, "SpiralTest", proj)
	svg, ok_svg := export_vector_space_svg(&vs, context.temp_allocator)
	testing.expect(t, ok_svg && strings.contains(svg, " C "), "svg emits native C cubic bezier commands")
}

@(test)
test_selection_non_persistent_and_ctrl_additive :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	context.allocator = mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	g_log_quiet = true; defer g_log_quiet = false

	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, "build/out", context.allocator), "app_init")
	defer app_destroy(&app)

	// 1. Cmd_Select_Part / Cmd_Select_Face replace by default; additive=true persists & toggles
	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "cabinet_v1"}), "load cabinet_v1")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0, additive = false}), "select part 0")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 1, additive = false}), "select part 1 replaces 0")
	testing.expect(t, !app.selected_parts[0] && app.selected_parts[1], "part 0 replaced by part 1")
	testing.expect_value(t, app_selected_part_count(&app), 1)

	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 2, additive = true}), "ctrl-add part 2")
	testing.expect(t, app.selected_parts[1] && app.selected_parts[2], "parts 1 and 2 both selected")
	testing.expect_value(t, app_selected_part_count(&app), 2)

	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 1, additive = true}), "ctrl-toggle part 1 off")
	testing.expect(t, !app.selected_parts[1] && app.selected_parts[2], "only part 2 remains")
	testing.expect_value(t, app_selected_part_count(&app), 1)

	// Cmd_Select_Face replaces existing part selection
	testing.expect(t, app_execute_command(&app, Cmd_Select_Face{face_id = 0}), "select face 0")
	testing.expect(t, app.selected_parts[0] && !app.selected_parts[2], "select_face clears prior part 2")
	testing.expect_value(t, app_selected_part_count(&app), 1)

	// 2. Cmd_Select_Flat: replace by default, additive=true toggles & keeps selected_item valid
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0, additive = false}), "select 0")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 2, additive = true}), "ctrl-add 2")
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "send 0 & 2")
	sh_a_id := app.vector_space.items[0].id
	p0_id := app.vector_space.items[vector_space_find_by_body(&app.vector_space, 0)].id
	p2_id := app.vector_space.items[vector_space_find_by_body(&app.vector_space, 2)].id

	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = p0_id, additive = false}), "select flat p0")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = p2_id, additive = false}), "select flat p2 replaces p0")
	testing.expect_value(t, vector_space_selected_count(&app.vector_space), 1)
	testing.expect(t, app.vector_space.items[vector_space_find_by_id(&app.vector_space, p2_id)].selected, "p2 selected")
	testing.expect_value(t, app.vector_space.selected_item, p2_id)

	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = p0_id, additive = true}), "ctrl-add p0")
	testing.expect_value(t, vector_space_selected_count(&app.vector_space), 2)
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = p0_id, additive = true}), "ctrl-deselect p0")
	testing.expect_value(t, vector_space_selected_count(&app.vector_space), 1)
	testing.expect_value(t, app.vector_space.selected_item, p2_id)

	// 3. Cmd_Box_Select: replaces/clears when additive=false, preserves & adds when additive=true
	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016}, nil)
	vr := app.ui.vector_rect
	p0_r := app_flat_item_screen_rect(&app.vector_space, vr, &app.vector_space.items[vector_space_find_by_id(&app.vector_space, p0_id)])

	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = sh_a_id, additive = false}), "select Sheet A")
	// Non-additive crossing box over p0 clears Sheet A and selects p0
	testing.expect(t, app_execute_command(&app, Cmd_Box_Select{in_vector = true, start_pos = {p0_r.x1 + 2, p0_r.y1 + 2}, end_pos = {p0_r.x0 - 2, p0_r.y0 - 2}, additive = false}), "box replace")
	testing.expect(t, !app.vector_space.items[vector_space_find_by_id(&app.vector_space, sh_a_id)].selected, "Sheet A cleared by non-additive box")
	testing.expect(t, app.vector_space.items[vector_space_find_by_id(&app.vector_space, p0_id)].selected, "p0 selected")

	// Empty non-additive box clears selection
	testing.expect(t, app_execute_command(&app, Cmd_Box_Select{in_vector = true, start_pos = {vr.x0 + 2, vr.y0 + 2}, end_pos = {vr.x0 + 4, vr.y0 + 4}, additive = false}), "empty box clears")
	testing.expect_value(t, vector_space_selected_count(&app.vector_space), 0)

	// Ctrl-additive box preserves prior selection
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = sh_a_id, additive = false}), "select Sheet A")
	testing.expect(t, app_execute_command(&app, Cmd_Box_Select{in_vector = true, start_pos = {p0_r.x1 + 2, p0_r.y1 + 2}, end_pos = {p0_r.x0 - 2, p0_r.y0 - 2}, additive = true}), "ctrl box add")
	testing.expect(t, app.vector_space.items[vector_space_find_by_id(&app.vector_space, sh_a_id)].selected, "Sheet A preserved with additive=true")
	testing.expect(t, app.vector_space.items[vector_space_find_by_id(&app.vector_space, p0_id)].selected, "p0 added")

	// Design Space Cmd_Box_Select: additive=false clears prior selection, additive=true preserves it
	dr := app.ui.design_rect
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 1, additive = false}), "select unarranged body 1")
	testing.expect_value(t, app_selected_part_count(&app), 1)
	testing.expect(t, app_execute_command(&app, Cmd_Box_Select{in_vector = false, start_pos = {dr.x0 + 2, dr.y0 + 2}, end_pos = {dr.x0 + 4, dr.y0 + 4}, additive = false}), "empty 3D box clears")
	testing.expect_value(t, app_selected_part_count(&app), 0)
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 1, additive = false}), "reselect body 1")
	testing.expect(t, app_execute_command(&app, Cmd_Box_Select{in_vector = false, start_pos = {dr.x0 + 2, dr.y0 + 2}, end_pos = {dr.x0 + 4, dr.y0 + 4}, additive = true}), "ctrl empty 3D box keeps selection")
	testing.expect_value(t, app_selected_part_count(&app), 1)

	// 4. Outliner UI clicks: plain click replaces, Ctrl+click adds/toggles, Ctrl+click empty space preserves
	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "plate_with_hole"}), "reset design")
	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "cabinet_v1"}), "reload fresh cabinet_v1")
	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016}, nil)
	out_pid, _, found_out := panel_find_view(&app.panels, .Outliner)
	testing.expect(t, found_out, "Outliner panel exists")

	click_pt :: proc(app: ^App_State, pt: Vec2, ctrl: bool) {
		app_build_ui(app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = pt, ctrl = ctrl, mouse_left = true, mouse_left_dn = true}, nil)
		app_build_ui(app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = pt, ctrl = ctrl, mouse_left_up = true}, nil)
		_ = app_drain_commands(app)
	}

	b0_box := ui_box_lookup_or_create(&app.ui, fnv64a_str(fmt.tprintf("out_n_%d_0", out_pid)))
	b1_box := ui_box_lookup_or_create(&app.ui, fnv64a_str(fmt.tprintf("out_n_%d_1", out_pid)))
	sc_box := ui_box_lookup_or_create(&app.ui, fnv64a_str(fmt.tprintf("outliner_sc_%d", out_pid)))
	b0_pt := rect_center(b0_box.rect)
	b1_pt := rect_center(b1_box.rect)
	empty_pt := Vec2{(sc_box.rect.x0 + sc_box.rect.x1) * 0.5, sc_box.rect.y1 - 20.0}

	click_pt(&app, b0_pt, false)
	testing.expect(t, app.selected_parts[0] && !app.selected_parts[1], "plain Outliner click selects body 0")
	click_pt(&app, b1_pt, false)
	testing.expect(t, !app.selected_parts[0] && app.selected_parts[1], "plain Outliner click replaces body 0 with body 1")
	click_pt(&app, b0_pt, true)
	testing.expect(t, app.selected_parts[0] && app.selected_parts[1], "Ctrl+click in Outliner adds body 0")
	click_pt(&app, empty_pt, true)
	testing.expect(t, app.selected_parts[0] && app.selected_parts[1], "Ctrl+click empty Outliner space preserves selection")
	click_pt(&app, empty_pt, false)
	testing.expect_value(t, app_selected_part_count(&app), 0)

	// 5. Per-pane Ctrl+F search Enter vs Ctrl+Enter
	_ = app_execute_command(&app, Cmd_Focus_Panel{panel_id = out_pid})
	_ = app_execute_command(&app, Cmd_Toggle_Pane_Search{panel_id = out_pid})
	pn := &app.panels.nodes[out_pid]
	ui_text_input_set(&pn.search_input, "SidePanel_L")
	in_ret := UI_Input{key_count = 1}
	in_ret.keys[0] = UI_Key_Event{vk = VK_RETURN, ctrl = false}
	app_process_keyboard(&app, in_ret)
	_ = app_drain_commands(&app)
	testing.expect(t, app.selected_parts[0] && !app.selected_parts[1], "search Enter selects SidePanel_L")

	ui_text_input_set(&pn.search_input, "TopShelf")
	pn.search_sel_idx = 0
	in_cret := UI_Input{key_count = 1}
	in_cret.keys[0] = UI_Key_Event{vk = VK_RETURN, ctrl = true}
	app_process_keyboard(&app, in_cret)
	_ = app_drain_commands(&app)
	testing.expect(t, app.selected_parts[0] && app.selected_parts[1], "search Ctrl+Enter adds TopShelf persistently")

	ui_text_input_set(&pn.search_input, "BackBrace")
	pn.search_sel_idx = 0
	app_process_keyboard(&app, in_ret)
	_ = app_drain_commands(&app)
	testing.expect(t, !app.selected_parts[0] && !app.selected_parts[1] && app.selected_parts[2], "search plain Enter replaces with BackBrace")

	// 6. Cmd_Select_Node: replace vs additive
	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "fusion_v1"}), "load fusion_v1")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 3, additive = false}), "select BentBracket")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Node{node_idx = 0, additive = false}), "select SubAsm replaces BentBracket")
	testing.expect(t, !app.selected_parts[3] && app_selected_part_count(&app) == 3, "only SubAsm children selected")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 3, additive = true}), "ctrl-add BentBracket")
	testing.expect_value(t, app_selected_part_count(&app), 4)
}

@(test)
test_undo_redo_and_plyp_project_save_load :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	alloc := mem.tracking_allocator(&track)

	{
		app: App_State
		testing.expect(t, app_init(&app, true, 0, nil, nil, "build/out", alloc), "init headless app")
		defer app_destroy(&app)

		// 1. Load fusion_v1 -> baseline undo entry (1 B-rep blob, clean state)
		testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "fusion_v1"}), "load fusion_v1")
		testing.expect_value(t, len(app.undo_stack), 1)
		testing.expect_value(t, app.undo_cursor, 0)
		testing.expect_value(t, len(app.brep_blobs), 1)
		testing.expect(t, !app_project_is_dirty(&app), "fresh baseline is clean")
		gen_initial := app_get_snapshot(&app).generation

		// 2. Vector Space edits share the SAME B-rep blob (zero B-rep re-serialization!)
		testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0, additive = false}), "select part 0")
		testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "send flat 0")
		testing.expect(t, app_execute_command(&app, Cmd_Add_Sheet{size_mm = {304.8, 304.8}}), "add sheet")
		testing.expect_value(t, len(app.undo_stack), 3)
		testing.expect_value(t, len(app.brep_blobs), 1)
		testing.expect(t, app_project_is_dirty(&app), "project dirty after edits")

		part_id := FLAT_ITEM_NONE
		for it in app.vector_space.items {
			if it.kind == .Part { part_id = it.id; break }
		}
		testing.expect(t, part_id != FLAT_ITEM_NONE, "part item exists")
		testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = part_id}), "select flat part")
		testing.expect(t, app_execute_command(&app, Cmd_Translate_Selected_Flats{delta_mm = {42.0, 18.0}}), "translate flat")
		testing.expect(t, app_execute_command(&app, Cmd_Rotate_Selected_Flats{delta_deg = 90.0}), "rotate flat")
		testing.expect_value(t, len(app.undo_stack), 5)
		testing.expect_value(t, app.undo_cursor, 4)
		testing.expect_value(t, len(app.brep_blobs), 1)

		// Capture SVG right before undo/redo & project save
		pre_svg, ok_svg1 := export_vector_space_svg(&app.vector_space, alloc)
		testing.expect(t, ok_svg1, "export vector space svg")
		defer delete(pre_svg, alloc)

		// 3. Undo & Redo within same B-rep snapshot keeps snapshot.generation unchanged!
		pidx := vector_space_find_by_id(&app.vector_space, part_id)
		rot_before := app.vector_space.items[pidx].rot_deg
		testing.expect(t, math.abs(rot_before - 90.0) < 1e-6, "part rotated to 90 deg")

		testing.expect(t, app_execute_command(&app, Cmd_Undo{}), "undo rotate")
		testing.expect_value(t, app.undo_cursor, 3)
		testing.expect_value(t, app_get_snapshot(&app).generation, gen_initial)
		pidx = vector_space_find_by_id(&app.vector_space, part_id)
		testing.expect(t, math.abs(app.vector_space.items[pidx].rot_deg) < 1e-6, "rotation undone to 0 deg")

		// Branching after Undo truncates Redo tail
		testing.expect(t, app_execute_command(&app, Cmd_Flip_Flat_Side{item_id = part_id}), "flip side branches history")
		testing.expect_value(t, len(app.undo_stack), 5)
		testing.expect(t, !app_execute_command(&app, Cmd_Redo{}), "redo unavailable after branching")

		testing.expect(t, app_execute_command(&app, Cmd_Undo{}), "undo flip")
		testing.expect(t, app_execute_command(&app, Cmd_Rotate_Selected_Flats{delta_deg = 90.0}), "re-apply 90 deg")

		// 4. Revision update fusion_v1 -> fusion_v2 adds 2nd blob, diff active; Undo restores fusion_v1 + clears diff!
		testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "fusion_v2"}), "update to fusion_v2")
		testing.expect_value(t, len(app.brep_blobs), 2)
		testing.expect(t, app.diff.active, "diff active on fusion_v2")

		testing.expect(t, app_execute_command(&app, Cmd_Undo{}), "undo revision update back to fusion_v1")
		testing.expect(t, !app.diff.active, "diff inactive after undoing fusion_v2")
		testing.expect(t, app_get_snapshot(&app).source_label == "fusion_v1", "snapshot restored to fusion_v1")

		testing.expect(t, app_execute_command(&app, Cmd_Redo{}), "redo revision update to fusion_v2")
		testing.expect(t, app.diff.active, "diff active again after redo fusion_v2")
		testing.expect(t, app_get_snapshot(&app).source_label == "fusion_v2", "snapshot restored to fusion_v2")

		// Undo back to fusion_v1 so pre_svg matches saved state cleanly, then Save + Reload .plyp
		testing.expect(t, app_execute_command(&app, Cmd_Undo{}), "undo back to fusion_v1 state")
		plyp_path := "test_save_undo.plyp"
		testing.expect(t, app_execute_command(&app, Cmd_Save_Project{path = plyp_path}), "save .plyp project")
		testing.expect(t, !app_project_is_dirty(&app), "clean immediately after save")

		// Undo makes project dirty; Redo makes it clean again
		testing.expect(t, app_execute_command(&app, Cmd_Undo{}), "undo after save marks dirty")
		testing.expect(t, app_project_is_dirty(&app), "dirty after undo")
		testing.expect(t, app_execute_command(&app, Cmd_Redo{}), "redo back to saved checkpoint")
		testing.expect(t, !app_project_is_dirty(&app), "clean again at saved checkpoint")

		// 5. Open .plyp into a brand-new App_State and verify exact parity
		app2: App_State
		testing.expect(t, app_init(&app2, true, 0, nil, nil, "build/out", alloc), "init second app")
		defer app_destroy(&app2)
		testing.expect(t, app_execute_command(&app2, Cmd_Load_Project{path = plyp_path}), "load saved .plyp")
		testing.expect(t, !app_project_is_dirty(&app2), "newly opened project is clean")
		testing.expect_value(t, len(app2.undo_stack), 1)
		testing.expect_value(t, len(app2.brep_blobs), 1)
		testing.expect(t, app_get_snapshot(&app2).source_label == "fusion_v1", "loaded project snapshot label")

		post_svg, ok_svg2 := export_vector_space_svg(&app2.vector_space, alloc)
		testing.expect(t, ok_svg2, "export svg from loaded .plyp")
		defer delete(post_svg, alloc)
		testing.expect(t, post_svg == pre_svg, "loaded .plyp produces byte-identical SVG")

		// 6. Corrupt .plyp bytes rejected cleanly with zero leaks
		bad_buf := [?]u8{'B', 'A', 'D', '!', 0, 0, 0, 0}
		bad_vs: Vector_Space_State
		vector_space_init(&bad_vs, alloc)
		defer vector_space_destroy(&bad_vs)
		bad_ver: Version_Store
		version_store_init(&bad_ver, alloc)
		defer version_store_destroy(&bad_ver)
		_, ok_bad := plyp_parse_and_unpack(bad_buf[:], &bad_vs, &bad_ver, alloc)
		testing.expect(t, !ok_bad, "reject corrupt plyp")
		_ = os.remove(app_resolve_out_path(&app, plyp_path))
	}
	free_all(context.temp_allocator)
}

@(test)
test_golden_lay_flattable_parts_plyp :: proc(t: ^testing.T) {
	plyp_path := "tests/golden/lay-flattable-parts.plyp"
	if !os.exists(plyp_path) {
		return
	}

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	alloc := mem.tracking_allocator(&track)

	{
		app: App_State
		testing.expect(t, app_init(&app, true, 0, nil, nil, "build/out", alloc), "init headless app")
		defer app_destroy(&app)

		testing.expect(t, app_execute_command(&app, Cmd_Load_Project{path = plyp_path}), "load lay-flattable-parts.plyp")
		testing.expect(t, app_execute_command(&app, Cmd_Isolate_Unlaid{}), "isolate unlaid parts")
		testing.expect(t, app_execute_command(&app, Cmd_Select_All_Parts{}), "select all visible 3D parts")
		if app_selected_part_count(&app) > 0 {
			testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "send flat remaining parts without rejection")
			testing.expect(t, !app.flat_prompt.active, "no non-flat confirmation prompt")
			testing.expect_value(t, app.flat_prompt.invalid_count, 0)
			testing.expect(t, app_execute_command(&app, Cmd_Select_All_Parts{}), "re-check visible 3D parts")
		}
		testing.expect(t, vector_space_count_kind(&app.vector_space, .Part) >= 164, "at least 164 laid flat parts")
		testing.expect_value(t, app_selected_part_count(&app), 0)

		svg_txt, ok_svg := export_vector_space_svg(&app.vector_space, alloc)
		testing.expect(t, ok_svg && len(svg_txt) > 0, "export valid SVG after laying flat")
		if ok_svg {
			testing.expect(t, strings.contains(svg_txt, "<svg") && strings.contains(svg_txt, "</svg>"), "valid SVG tags")
			delete(svg_txt, alloc)
		}
	}
	free_all(context.temp_allocator)
}

test_build_single_comp_plate :: proc(
	tok, name: string,
	w, h, t, hole_r: f64,
	hole_off: Vec2_f64,
	qty: u32,
	alloc: mem.Allocator,
) -> []u8 {
	b: BRP0_Builder
	brep_builder_init(&b, context.temp_allocator)
	to, tl := brep_builder_add_string(&b, tok)
	no, nl := brep_builder_add_string(&b, name)
	append(&b.components, BRP0_Component{
		token_offset = to, token_len = tl,
		name_offset = no, name_len = nl,
		flat_body_id = max(u32),
		visible_qty = qty,
		flags = BRP0_COMP_FLAG_LEAF,
	})
	nno, nnl := brep_builder_add_string(&b, fmt.tprintf("%s:1", name))
	append(&b.nodes, BRP0_Node{
		parent_node = max(u32),
		component_idx = 0,
		display_body_id = 0,
		name_offset = nno,
		name_len = nnl,
		depth = 0,
		flags = BRP0_NODE_FLAG_LEAF,
	})
	bid := brep_append_plate_geom_only(&b, name, {0, 0, 0}, w, h, t, hole_r, hole_off, 10.0, 0, 0, BRP0_BODY_FLAG_SOLID)
	b.components[0].flat_body_id = bid
	return brep_builder_serialize(&b, alloc)
}

test_rigid_transform_brp0 :: proc(raw_src: []u8, axis_in: Vec3_f64, angle_rad: f64, translate: Vec3_f64, alloc: mem.Allocator) -> []u8 {
	out := slice.clone(raw_src, alloc)
	m, err := brep_load_from_bytes(out)
	if err != .None { return out }

	ax, ok_ax := normalize64(axis_in)
	if !ok_ax { ax = {0, 0, 1} }
	c := math.cos(angle_rad)
	s := math.sin(angle_rad)
	rot_dir :: proc(v, k: Vec3_f64, c, s: f64) -> Vec3_f64 {
		return v * c + cross64(k, v) * s + k * (dot64(k, v) * (1.0 - c))
	}
	rot_pt :: proc(p, k: Vec3_f64, c, s: f64, tr: Vec3_f64) -> Vec3_f64 {
		return rot_dir(p, k, c, s) + tr
	}

	for &f in m.faces {
		f.origin = rot_pt(f.origin, ax, c, s, translate)
		f.normal = rot_dir(f.normal, ax, c, s)
		f.u_axis = rot_dir(f.u_axis, ax, c, s)
		f.v_axis = rot_dir(f.v_axis, ax, c, s)
	}
	for &e in m.edges {
		switch Curve_Type(e.curve_type) {
		case .Line:
			e.p0 = rot_pt(e.p0, ax, c, s, translate)
			e.p1 = rot_pt(e.p1, ax, c, s, translate)
		case .Circle, .Arc, .Ellipse:
			e.p0 = rot_pt(e.p0, ax, c, s, translate)
			e.p1 = rot_dir(e.p1, ax, c, s)
			e.p2 = rot_dir(e.p2, ax, c, s)
		case .Nurbs:
		}
	}
	for &nc in m.nurbs_ctrls {
		nc.pos = rot_pt(nc.pos, ax, c, s, translate)
	}
	for &v in m.mesh_verts {
		p := rot_pt({f64(v.pos[0]), f64(v.pos[1]), f64(v.pos[2])}, ax, c, s, translate)
		n := rot_dir({f64(v.normal[0]), f64(v.normal[1]), f64(v.normal[2])}, ax, c, s)
		v.pos = {f32(p.x), f32(p.y), f32(p.z)}
		v.normal = {f32(n.x), f32(n.y), f32(n.z)}
	}
	for &b in m.bodies {
		corners := [8]Vec3_f64{
			{b.bbox_min[0], b.bbox_min[1], b.bbox_min[2]},
			{b.bbox_max[0], b.bbox_min[1], b.bbox_min[2]},
			{b.bbox_min[0], b.bbox_max[1], b.bbox_min[2]},
			{b.bbox_max[0], b.bbox_max[1], b.bbox_min[2]},
			{b.bbox_min[0], b.bbox_min[1], b.bbox_max[2]},
			{b.bbox_max[0], b.bbox_min[1], b.bbox_max[2]},
			{b.bbox_min[0], b.bbox_max[1], b.bbox_max[2]},
			{b.bbox_max[0], b.bbox_max[1], b.bbox_max[2]},
		}
		mn := Vec3_f64{1e30, 1e30, 1e30}
		mx := Vec3_f64{-1e30, -1e30, -1e30}
		for pt in corners {
			rp := rot_pt(pt, ax, c, s, translate)
			mn = {min(mn.x, rp.x), min(mn.y, rp.y), min(mn.z, rp.z)}
			mx = {max(mx.x, rp.x), max(mx.y, rp.y), max(mx.z, rp.z)}
		}
		b.bbox_min = mn
		b.bbox_max = mx
	}
	return out
}

@(test)
test_rigid_invariant_diff_move_rotate_vs_geometry :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	alloc := mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)

	base_raw := test_build_single_comp_plate("tok:plate", "TestPlate", 140.0, 90.0, 18.0, 14.0, {0, 0}, 1, alloc); defer delete(base_raw, alloc)
	moved_raw := test_rigid_transform_brp0(base_raw, {0, 0, 1}, 0.0, {500.0, -230.0, 85.0}, alloc); defer delete(moved_raw, alloc)
	rot_raw := test_rigid_transform_brp0(base_raw, {1, 2, 3}, 37.0 * math.PI / 180.0, {120.0, 45.0, -60.0}, alloc); defer delete(rot_raw, alloc)
	hole_raw := test_build_single_comp_plate("tok:plate", "TestPlate", 140.0, 90.0, 18.0, 14.0, {20.0, 0.0}, 1, alloc); defer delete(hole_raw, alloc)
	thick_raw := test_build_single_comp_plate("tok:plate", "TestPlate", 155.0, 90.0, 12.0, 14.0, {0, 0}, 1, alloc); defer delete(thick_raw, alloc)

	s_base, e1 := snapshot_create_from_bytes(base_raw, 1, "base", nil, alloc); testing.expect(t, e1 == .None, "base snap"); defer snapshot_destroy(s_base, alloc)
	s_moved, e2 := snapshot_create_from_bytes(moved_raw, 2, "moved", nil, alloc); testing.expect(t, e2 == .None, "moved snap"); defer snapshot_destroy(s_moved, alloc)
	s_rot, e3 := snapshot_create_from_bytes(rot_raw, 3, "rot", nil, alloc); testing.expect(t, e3 == .None, "rot snap"); defer snapshot_destroy(s_rot, alloc)
	s_hole, e4 := snapshot_create_from_bytes(hole_raw, 4, "hole", nil, alloc); testing.expect(t, e4 == .None, "hole snap"); defer snapshot_destroy(s_hole, alloc)
	s_thick, e5 := snapshot_create_from_bytes(thick_raw, 5, "thick", nil, alloc); testing.expect(t, e5 == .None, "thick snap"); defer snapshot_destroy(s_thick, alloc)

	// 1. Pure 3D translation -> ZERO diff
	d_move := diff_compute(s_base, s_moved, nil, alloc); defer diff_destroy(&d_move)
	testing.expect(t, !d_move.active && len(d_move.changes) == 0, "pure 3D translation produces zero diff")

	// 2. Arbitrary 3D rotation + translation -> ZERO diff
	d_rot := diff_compute(s_base, s_rot, nil, alloc); defer diff_destroy(&d_rot)
	testing.expect(t, !d_rot.active && len(d_rot.changes) == 0, "3D rotation + translation produces zero diff")

	// 3. Shifted hole inside identical outer plate -> detected via feature centroid invariant!
	d_hole := diff_compute(s_base, s_hole, nil, alloc); defer diff_destroy(&d_hole)
	testing.expect(t, d_hole.active && len(d_hole.changes) == 1, "shifted hole triggers Geometry_Changed")
	testing.expect_value(t, d_hole.changes[0].conflict, Diff_Conflict_Kind.Geometry_Changed)
	testing.expect(t, .Features in d_hole.changes[0].reasons, "shifted hole flags Features")

	// 4. Thickness & width change -> detected with accurate local deltas
	d_thick := diff_compute(s_base, s_thick, nil, alloc); defer diff_destroy(&d_thick)
	testing.expect(t, d_thick.active && len(d_thick.changes) == 1, "thickness+width triggers Geometry_Changed")
	testing.expect_value(t, d_thick.changes[0].conflict, Diff_Conflict_Kind.Geometry_Changed)
	testing.expect(t, .Dimensions in d_thick.changes[0].reasons, "flags Dimensions")
	testing.expect(t, math.abs(d_thick.changes[0].delta_w_mm - 15.0) < 1e-3, "delta_w_mm == +15")
	testing.expect(t, math.abs(d_thick.changes[0].delta_t_mm + 6.0) < 1e-3, "delta_t_mm == -6")
}

@(test)
test_diff_ignores_curved_face_mesh_area :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	alloc := mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)

	base_raw := test_build_single_comp_plate("tok:plate", "TestPlate", 140.0, 90.0, 18.0, 14.0, {0, 0}, 1, alloc); defer delete(base_raw, alloc)

	// Same B-rep re-sent with a different Fusion display-mesh resolution: curved face areas (summed from
	// the mesh by the exporter) shift by a few percent while every analytic edge and loop is identical.
	remesh_raw := slice.clone(base_raw, alloc); defer delete(remesh_raw, alloc)
	m, lerr := brep_load_from_bytes(remesh_raw)
	testing.expect(t, lerr == .None, "load remeshed copy")
	curved := 0
	for &f in m.faces {
		if Surface_Type(f.surface_type) != .Plane {
			f.area *= 1.03
			curved += 1
		}
	}
	testing.expect(t, curved > 0, "sample plate has curved faces")

	s_base, e1 := snapshot_create_from_bytes(base_raw, 1, "base", nil, alloc); testing.expect(t, e1 == .None, "base snap"); defer snapshot_destroy(s_base, alloc)
	s_remesh, e2 := snapshot_create_from_bytes(remesh_raw, 2, "remesh", nil, alloc); testing.expect(t, e2 == .None, "remesh snap"); defer snapshot_destroy(s_remesh, alloc)

	d := diff_compute(s_base, s_remesh, nil, alloc); defer diff_destroy(&d)
	testing.expect(t, !d.active && len(d.changes) == 0, "re-meshed curved faces on unchanged geometry produce zero diff")
}

@(test)
test_diff_conflict_resolution_relink_qty_and_undo :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	alloc := mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)

	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, "build/out", alloc), "app_init")
	defer app_destroy(&app)

	// 1. cabinet_v1 -> lay flat SidePanel_L (0) + BackBrace (2) + label on BackBrace -> reload cabinet_v2
	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "cabinet_v1"}), "load cabinet_v1")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0, additive = false}), "select 0")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 2, additive = true}), "select 2")
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "send flat 0 & 2")

	bb_idx := vector_space_find_by_body(&app.vector_space, 2)
	sp_idx := vector_space_find_by_body(&app.vector_space, 0)
	bb_id := app.vector_space.items[bb_idx].id
	sp_id := app.vector_space.items[sp_idx].id
	bb_pos := Vec2_f64{180.0, 210.0}
	app.vector_space.items[bb_idx].pos_mm = bb_pos
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = bb_id}), "select BackBrace flat")
	testing.expect(t, app_execute_command(&app, Cmd_Add_Label{parent_id = bb_id, text_height_mm = 8.0}), "add label to BackBrace")
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Label), 2)

	insp_pid_before, _, has_insp_before := panel_find_view(&app.panels, .Inspector)
	testing.expect(t, has_insp_before, "Inspector pane present before diff")

	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "cabinet_v2"}), "load cabinet_v2")
	testing.expect(t, app.diff.active, "diff active")

	// Diff Solver auto-opens inside Inspector pane, selects it, and focuses that pane
	ds_pid, ds_ti, has_ds := panel_find_view(&app.panels, .Diff_Inspector)
	testing.expect(t, has_ds, "Diff Solver tab auto-opened")
	testing.expect_value(t, ds_pid, insp_pid_before)
	testing.expect_value(t, app.panels.focused, ds_pid)
	testing.expect_value(t, app.panels.nodes[ds_pid].selected_tab, ds_ti)
	testing.expect_value(t, app.diff.missing_count, 1)
	testing.expect_value(t, app.diff.modified_count, 1)
	testing.expect_value(t, app.diff.added_count, 1)
	// Sorted by priority: [0]=Missing_Part(BackBrace), [1]=Geometry_Changed(SidePanel_L), [2]=Added_Part(MiddleDivider)
	testing.expect_value(t, app.diff.changes[0].conflict, Diff_Conflict_Kind.Missing_Part)
	testing.expect_value(t, app.diff.changes[1].conflict, Diff_Conflict_Kind.Geometry_Changed)
	testing.expect_value(t, app.diff.changes[2].conflict, Diff_Conflict_Kind.Added_Part)

	// SidePanel_L keeps original geometry until resolved & stages new geometry in pending_proj
	sp_cur := &app.vector_space.items[vector_space_find_by_id(&app.vector_space, sp_id)]
	testing.expect(t, flat_item_has_pending_proj(sp_cur), "SidePanel_L has pending_proj")
	sp_old_w := flat_item_local_size_mm(&app.vector_space, sp_cur).x
	testing.expect(t, math.abs(sp_old_w - 140.0) < 1e-3, "old SidePanel_L proj stays 140mm until accepted")

	// 1a. Delete_Vector on Missing_Part cascades its attached label, Undo restores both
	testing.expect(t, app_execute_command(&app, Cmd_Resolve_Diff_Delete_Vector{change_idx = 0}), "delete BackBrace vector")
	testing.expect(t, vector_space_find_by_id(&app.vector_space, bb_id) < 0, "BackBrace removed")
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Label), 1)
	testing.expect(t, app_execute_command(&app, Cmd_Undo{}), "undo delete vector")
	testing.expect(t, vector_space_find_by_id(&app.vector_space, bb_id) >= 0, "BackBrace restored by undo")
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Label), 2)
	testing.expect_value(t, app.diff.changes[0].resolution, Diff_Resolution.Pending)

	// 1b. Keep_Detached marks item detached, Undo restores Pending
	testing.expect(t, app_execute_command(&app, Cmd_Resolve_Diff_Keep_Detached{change_idx = 0}), "keep detached")
	testing.expect(t, app.vector_space.items[vector_space_find_by_id(&app.vector_space, bb_id)].detached, "detached flag set")
	testing.expect(t, app_execute_command(&app, Cmd_Undo{}), "undo detach")
	testing.expect(t, !app.vector_space.items[vector_space_find_by_id(&app.vector_space, bb_id)].detached, "detached cleared by undo")

	// 1c. Re-link BackBrace -> MiddleDivider (body 2 in v2): preserves placement & labels, auto-resolves Added_Part
	testing.expect(t, app_execute_command(&app, Cmd_Resolve_Diff_Relink{change_idx = 0, target_comp_idx = max(u32), target_body_id = 2}), "relink BackBrace -> MiddleDivider")
	testing.expect_value(t, app.diff.changes[2].resolution, Diff_Resolution.Relinked)
	testing.expect_value(t, app.diff.changes[0].conflict, Diff_Conflict_Kind.Geometry_Changed)
	testing.expect_value(t, app.diff.changes[0].resolution, Diff_Resolution.Pending)
	relinked_it := &app.vector_space.items[vector_space_find_by_id(&app.vector_space, bb_id)]
	testing.expect_value(t, flat_item_name(&app.vector_space, relinked_it), "MiddleDivider")
	testing.expect(t, flat_item_has_pending_proj(relinked_it), "relinked item stages MiddleDivider shape")
	testing.expect(t, math.abs(relinked_it.pos_mm.x - bb_pos.x) < 1e-6 && math.abs(relinked_it.pos_mm.y - bb_pos.y) < 1e-6, "placement preserved across relink")
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Label), 2)
	testing.expect(t, app_execute_command(&app, Cmd_Resolve_Diff_Accept{change_idx = 0}), "accept relinked shape")
	testing.expect(t, !flat_item_has_pending_proj(&app.vector_space.items[vector_space_find_by_id(&app.vector_space, bb_id)]), "pending swapped on accept")

	// 1d. Keep_Old on SidePanel_L keeps 140mm vector; Undo brings pending back; Accept updates to 158mm
	testing.expect(t, app_execute_command(&app, Cmd_Resolve_Diff_Keep_Old{change_idx = 1}), "keep old SidePanel_L")
	sp_kept := &app.vector_space.items[vector_space_find_by_id(&app.vector_space, sp_id)]
	testing.expect(t, !flat_item_has_pending_proj(sp_kept) && math.abs(flat_item_local_size_mm(&app.vector_space, sp_kept).x - 140.0) < 1e-3, "kept old 140mm")
	testing.expect(t, app_execute_command(&app, Cmd_Undo{}), "undo keep_old")
	testing.expect(t, app_execute_command(&app, Cmd_Resolve_Diff_Accept{change_idx = 1}), "accept SidePanel_L")
	sp_acc := &app.vector_space.items[vector_space_find_by_id(&app.vector_space, sp_id)]
	testing.expect(t, !flat_item_has_pending_proj(sp_acc) && math.abs(flat_item_local_size_mm(&app.vector_space, sp_acc).x - 158.0) < 1e-3, "accepted new 158mm")
	testing.expect_value(t, app.diff.unresolved_count, 0)

	// Undo & Redo replay cleanly
	testing.expect(t, app_execute_command(&app, Cmd_Undo{}), "undo accept SidePanel_L")
	testing.expect_value(t, app.diff.unresolved_count, 1)
	testing.expect(t, app_execute_command(&app, Cmd_Redo{}), "redo accept SidePanel_L")
	testing.expect_value(t, app.diff.unresolved_count, 0)

	// Accept Diff closes auto-opened Diff Solver tab and returns pane to Inspector
	testing.expect(t, app_execute_command(&app, Cmd_Accept_Diff{}), "accept diff closes auto Diff Solver")
	_, _, still_ds := panel_find_view(&app.panels, .Diff_Inspector)
	testing.expect(t, !still_ds, "auto-opened Diff Solver closed after Accept Diff")
	testing.expect_value(t, app.panels.nodes[insp_pid_before].tabs[app.panels.nodes[insp_pid_before].selected_tab].kind, View_Kind.Inspector)

	// 2. Quantity changed conflict (identical geometry, qty 2 -> 3) must prompt in conflict queue!
	q1_raw := test_build_single_comp_plate("tok:qtypart", "QtyPlate", 120.0, 80.0, 18.0, 8.0, {0, 0}, 2, context.temp_allocator)
	q2_raw := test_build_single_comp_plate("tok:qtypart", "QtyPlate", 120.0, 80.0, 18.0, 8.0, {0, 0}, 3, context.temp_allocator)

	app_q: App_State
	testing.expect(t, app_init(&app_q, true, 0, nil, nil, "build/out", alloc), "app_q init")
	defer app_destroy(&app_q)
	testing.expect(t, app_execute_command(&app_q, Cmd_Ingest_Buffer{data = q1_raw, source_label = "design"}), "ingest q1")
	testing.expect(t, app_execute_command(&app_q, Cmd_Select_Part{body_id = 0}), "select q1")
	testing.expect(t, app_execute_command(&app_q, Cmd_Send_Flat{}), "send q1 flat")
	q_item_idx := vector_space_find_by_token(&app_q.vector_space, "tok:qtypart")
	testing.expect_value(t, app_q.vector_space.items[q_item_idx].qty, u32(2))

	testing.expect(t, app_execute_command(&app_q, Cmd_Ingest_Buffer{data = q2_raw, source_label = "design"}), "ingest q2")
	testing.expect(t, app_q.diff.active, "qty diff active")
	testing.expect_value(t, app_q.diff.qty_changed_count, 1)
	testing.expect_value(t, len(app_q.diff.changes), 1)
	testing.expect_value(t, app_q.diff.changes[0].conflict, Diff_Conflict_Kind.Qty_Changed)
	testing.expect_value(t, app_q.diff.changes[0].old_qty, u32(2))
	testing.expect_value(t, app_q.diff.changes[0].new_qty, u32(3))
	// Quantity NOT silently overwritten before user resolution
	testing.expect_value(t, app_q.vector_space.items[vector_space_find_by_token(&app_q.vector_space, "tok:qtypart")].qty, u32(2))

	// Keep old qty vs Undo + Accept new qty
	testing.expect(t, app_execute_command(&app_q, Cmd_Resolve_Diff_Keep_Old{change_idx = 0}), "keep qty 2")
	testing.expect_value(t, app_q.vector_space.items[vector_space_find_by_token(&app_q.vector_space, "tok:qtypart")].qty, u32(2))
	testing.expect(t, app_execute_command(&app_q, Cmd_Undo{}), "undo keep qty")
	testing.expect(t, app_execute_command(&app_q, Cmd_Resolve_Diff_Accept{change_idx = 0}), "accept qty 3")
	testing.expect_value(t, app_q.vector_space.items[vector_space_find_by_token(&app_q.vector_space, "tok:qtypart")].qty, u32(3))
	testing.expect_value(t, app_q.diff.unresolved_count, 0)
}

@(test)
test_visibility_hide_show_visual_mode_and_shortcuts :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	alloc := mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	g_log_quiet = true; defer g_log_quiet = false

	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, "build/out", alloc), "app_init")
	defer app_destroy(&app)

	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "cabinet_v1"}), "load cabinet_v1")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0}), "select SidePanel_L")
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "send flat 0")

	// 1. Sent flat body 0 is hidden; body 1 & 2 remain visible
	testing.expect(t, app_is_body_hidden_in_design(&app, 0), "laid body 0 hidden after send")
	testing.expect(t, !app_is_body_hidden_in_design(&app, 1), "body 1 visible")
	testing.expect(t, !app_is_body_hidden_in_design(&app, 2), "body 2 visible")

	// 2. Press 'Y' on selected body 1 -> hides body 1; press 'Y' with nothing selected -> shows all
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 1}), "select body 1")
	in_y := UI_Input{key_count = 1}
	in_y.keys[0] = UI_Key_Event{vk = 'Y'}
	app_process_keyboard(&app, in_y)
	_ = app_drain_commands(&app)
	testing.expect(t, app_is_body_hidden_in_design(&app, 1), "Y hides selected body 1")
	testing.expect_value(t, app_selected_part_count(&app), 0)

	app_process_keyboard(&app, in_y)
	_ = app_drain_commands(&app)
	testing.expect(t, !app_is_body_hidden_in_design(&app, 0) && !app_is_body_hidden_in_design(&app, 1) && !app_is_body_hidden_in_design(&app, 2), "Y with empty selection shows all")

	// 3. Visual mode chords: 've' isolate selection, 'vd' isolate laid, 'vf' isolate unlaid, 'va' show all
	send_key :: proc(app: ^App_State, vk: u32) {
		inp := UI_Input{key_count = 1}
		inp.keys[0] = UI_Key_Event{vk = vk}
		app_process_keyboard(app, inp)
		_ = app_drain_commands(app)
	}

	_ = app_execute_command(&app, Cmd_Select_Part{body_id = 2})
	send_key(&app, 'V')
	testing.expect(t, app.visual_mode, "V enters visual mode")
	send_key(&app, 'E')
	testing.expect(t, !app.visual_mode, "ve exits visual mode")
	testing.expect(t, app_is_body_hidden_in_design(&app, 0) && app_is_body_hidden_in_design(&app, 1) && !app_is_body_hidden_in_design(&app, 2), "ve isolates body 2")

	send_key(&app, 'V')
	send_key(&app, 'D')
	testing.expect(t, !app_is_body_hidden_in_design(&app, 0) && app_is_body_hidden_in_design(&app, 1) && app_is_body_hidden_in_design(&app, 2), "vd isolates laid body 0")

	send_key(&app, 'V')
	send_key(&app, 'F')
	testing.expect(t, app_is_body_hidden_in_design(&app, 0) && !app_is_body_hidden_in_design(&app, 1) && !app_is_body_hidden_in_design(&app, 2), "vf isolates unlaid bodies")

	send_key(&app, 'V')
	send_key(&app, 'A')
	testing.expect(t, !app_is_body_hidden_in_design(&app, 0) && !app_is_body_hidden_in_design(&app, 1) && !app_is_body_hidden_in_design(&app, 2), "va shows all bodies")

	// Already-laid body 0 sent flat again must NOT become hidden
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0}), "select already-laid body 0")
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "re-send flat body 0")
	testing.expect(t, !app_is_body_hidden_in_design(&app, 0), "already-laid body 0 stays visible after Send_Flat")

	// 4. PLYS v3 roundtrip preserves hidden_parts
	_ = app_execute_command(&app, Cmd_Isolate_Unlaid{})
	plyp_path := "test_v3_hidden.plyp"
	testing.expect(t, app_execute_command(&app, Cmd_Save_Project{path = plyp_path}), "save plyp v3")
	app2: App_State
	testing.expect(t, app_init(&app2, true, 0, nil, nil, "build/out", alloc), "app2 init")
	defer app_destroy(&app2)
	testing.expect(t, app_execute_command(&app2, Cmd_Load_Project{path = plyp_path}), "load plyp v3")
	testing.expect(t, app_is_body_hidden_in_design(&app2, 0) && !app_is_body_hidden_in_design(&app2, 1), "hidden_parts preserved across PLYS v3 save/load")
	_ = os.remove(app_resolve_out_path(&app, plyp_path))
}

@(test)
test_outliner_default_collapsed_and_collapse_all :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	alloc := mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	g_log_quiet = true; defer g_log_quiet = false

	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, "build/out", alloc), "app_init")
	defer app_destroy(&app)

	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "fusion_v1"}), "load fusion_v1")
	// Node 0 is SubAsm:1 (non-leaf) -> collapsed by default; node 1 is Panel_Engraved:1 (leaf) -> not collapsed
	testing.expect(t, app.outliner_collapsed[0], "non-leaf assembly collapsed by default")
	testing.expect(t, !app.outliner_collapsed[1], "leaf node not collapsed")

	// Expand node 0, then run Cmd_Collapse_All_Child_Nodes -> re-collapses node 0
	app.outliner_collapsed[0] = false
	testing.expect(t, app_execute_command(&app, Cmd_Collapse_All_Child_Nodes{node_idx = max(u32)}), "collapse all child nodes")
	testing.expect(t, app.outliner_collapsed[0], "non-leaf assembly collapsed after Cmd_Collapse_All_Child_Nodes")
}

@(test)
test_hierarchy_and_radius_selection :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	alloc := mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	g_log_quiet = true; defer g_log_quiet = false

	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, "build/out", alloc), "app_init")
	defer app_destroy(&app)

	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "fusion_v1"}), "load fusion_v1")
	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016}, nil)
	testing.expect(t, app.ui.has_design_rect, "design rect ready")

	// 1. Select Rib:1 (body 1, inside SubAsm:1) and hold W + scroll in Design Space
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 1}), "select Rib:1")
	dr_center := rect_center(app.ui.design_rect)
	cam_dist_before := app.camera.distance

	// Wheel up inside Design Space with W held -> expands to SubAsm:1 (bodies 0, 1, 2) without zooming camera
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = dr_center, mouse_wheel = 1.0, w_held = true})
	testing.expect_value(t, app_selected_part_count(&app), 3)
	testing.expect(t, app.selected_parts[0] && app.selected_parts[1] && app.selected_parts[2] && !app.selected_parts[3], "expanded to SubAsm:1")
	testing.expect(t, math.abs(app.camera.distance - cam_dist_before) < 1e-4, "W+wheel did not zoom camera")

	// Wheel up again -> expands to root (all 5 bodies)
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = dr_center, mouse_wheel = 1.0, w_held = true})
	testing.expect_value(t, app_selected_part_count(&app), 5)

	// Wheel down -> shrinks back to SubAsm:1 (3 bodies), then back to Rib:1 (1 body)
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = dr_center, mouse_wheel = -1.0, w_held = true})
	testing.expect_value(t, app_selected_part_count(&app), 3)
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = dr_center, mouse_wheel = -1.0, w_held = true})
	testing.expect_value(t, app_selected_part_count(&app), 1)
	testing.expect(t, app.selected_parts[1], "shrunk back to original Rib:1")

	// 2. Outside Design Space (Vector Space), W + wheel must NOT trigger hierarchy select
	vr_center := rect_center(app.ui.vector_rect)
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, mouse_wheel = 1.0, w_held = true})
	testing.expect_value(t, app_selected_part_count(&app), 1)

	// Release W -> clears w_select
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = dr_center, w_held = false})
	testing.expect(t, !app.w_select.active, "releasing W exits w_select")

	// 3. W + R enters radius selection mode around center of original selection; wheel adjusts radius
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0}), "select body 0")
	in_r := UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = dr_center, w_held = true, key_count = 1}
	in_r.keys[0] = UI_Key_Event{vk = 'R'}
	app_gui_frame(&app, in_r)
	testing.expect(t, app.w_select.active && app.w_select.radius_mode, "W+R activates radius mode")
	r_init := app.w_select.radius_mm

	for _ in 0 ..< 8 {
		app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = dr_center, mouse_wheel = 1.0, w_held = true})
	}
	testing.expect(t, app.w_select.radius_mm > r_init, "wheel up grows selection radius")
	testing.expect(t, app_selected_part_count(&app) > 1, "large radius selects nearby parts")

	for _ in 0 ..< 16 {
		app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = dr_center, mouse_wheel = -1.0, w_held = true})
	}
	testing.expect(t, app.selected_parts[0], "origin body stays inside small radius")
}

@(test)
test_outliner_collapsible_sections_and_clean_ui :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	alloc := mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	g_log_quiet = true; defer g_log_quiet = false

	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, "build/out", alloc), "app_init")
	defer app_destroy(&app)

	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "cabinet_v1"}), "load cabinet_v1")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0, additive = false}), "select part 0")
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "send flat 0")

	click_pt :: proc(app: ^App_State, pt: Vec2) {
		app_build_ui(app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = pt, mouse_left = true, mouse_left_dn = true}, nil)
		app_build_ui(app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = pt, mouse_left_up = true}, nil)
		_ = app_drain_commands(app)
	}

	has_active_box :: proc(ui: ^UI_State, key_str: string) -> bool {
		key := fnv64a_str(key_str)
		slot := key & (UI_BOX_TABLE_SIZE - 1)
		for cur := ui.box_table[slot]; cur != nil; cur = cur.hash_next {
			if cur.key == key {
				return cur.last_frame_index == ui.frame_index
			}
		}
		return false
	}

	out_pid, _, found_out := panel_find_view(&app.panels, .Outliner)
	testing.expect(t, found_out, "Outliner panel exists")

	n0_key := fmt.tprintf("out_n_%d_0", out_pid)
	v1_key := fmt.tprintf("out_v_%d_1", out_pid)

	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016}, nil)
	testing.expect(t, has_active_box(&app.ui, n0_key), "Design Space node 0 visible initially")
	testing.expect(t, has_active_box(&app.ui, v1_key), "Vector Space item 1 visible initially")

	// Right-side badge keys must NOT be emitted
	testing.expect(t, !has_active_box(&app.ui, fmt.tprintf("out_fl_%d_0", out_pid)), "out_fl badge removed")
	testing.expect(t, !has_active_box(&app.ui, fmt.tprintf("out_vbg_%d_1", out_pid)), "out_vbg badge removed")

	// Select part 1, click DESIGN SPACE header -> collapses Design Space WITHOUT clearing selection
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 1, additive = false}), "select part 1")
	testing.expect_value(t, app_selected_part_count(&app), 1)
	ds_hdr := ui_box_lookup_or_create(&app.ui, fnv64a_str(fmt.tprintf("out_3d_hdr_%d", out_pid)))
	click_pt(&app, rect_center(ds_hdr.rect))
	testing.expect(t, app.outliner_design_collapsed, "Design Space collapsed on header click")
	testing.expect_value(t, app_selected_part_count(&app), 1)

	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016}, nil)
	testing.expect(t, !has_active_box(&app.ui, n0_key), "Design Space nodes hidden when collapsed")
	testing.expect(t, has_active_box(&app.ui, v1_key), "Vector Space items remain visible")

	// Click VECTOR SPACE header -> collapses Vector Space
	vs_hdr := ui_box_lookup_or_create(&app.ui, fnv64a_str(fmt.tprintf("out_vs_hdr_%d", out_pid)))
	click_pt(&app, rect_center(vs_hdr.rect))
	testing.expect(t, app.outliner_vector_collapsed, "Vector Space collapsed on header click")

	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016}, nil)
	testing.expect(t, !has_active_box(&app.ui, v1_key), "Vector Space items hidden when collapsed")

	// Pane search matches still show even while sections are collapsed
	_ = app_execute_command(&app, Cmd_Toggle_Pane_Search{panel_id = out_pid})
	ui_text_input_set(&app.panels.nodes[out_pid].search_input, "SidePanel_L")
	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016}, nil)
	testing.expect(t, has_active_box(&app.ui, n0_key), "search matches show while Design Space collapsed")
	_ = app_execute_command(&app, Cmd_Toggle_Pane_Search{panel_id = out_pid})

	// Click both headers again -> both expand
	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016}, nil)
	ds_hdr = ui_box_lookup_or_create(&app.ui, fnv64a_str(fmt.tprintf("out_3d_hdr_%d", out_pid)))
	click_pt(&app, rect_center(ds_hdr.rect))
	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016}, nil)
	vs_hdr = ui_box_lookup_or_create(&app.ui, fnv64a_str(fmt.tprintf("out_vs_hdr_%d", out_pid)))
	click_pt(&app, rect_center(vs_hdr.rect))
	testing.expect(t, !app.outliner_design_collapsed && !app.outliner_vector_collapsed, "both sections expanded again")

	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016}, nil)
	testing.expect(t, has_active_box(&app.ui, n0_key), "Design Space node 0 visible after expand")
	testing.expect(t, has_active_box(&app.ui, v1_key), "Vector Space item 1 visible after expand")
}

@(test)
test_vector_align_mode_and_center_submode :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	alloc := mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	g_log_quiet = true; defer g_log_quiet = false

	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, "build/out", alloc), "app_init")
	defer app_destroy(&app)

	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "cabinet_v1"}), "load cabinet_v1")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0, additive = false}), "select part 0")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 1, additive = true}), "select part 1")
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "send flat")

	p0 := vector_space_find_by_body(&app.vector_space, 0)
	p1 := vector_space_find_by_body(&app.vector_space, 1)
	testing.expect(t, p0 >= 0 && p1 >= 0, "both parts in vector space")
	id0 := app.vector_space.items[p0].id
	id1 := app.vector_space.items[p1].id

	// Position parts distinctly and rotate part 1 by 90 deg to test exact rotated bbox alignment
	testing.expect(t, app_execute_command(&app, Cmd_Set_Flat_Transform{item_id = id0, pos_mm = {20, 30}, rot_deg = 0}), "set p0")
	testing.expect(t, app_execute_command(&app, Cmd_Set_Flat_Transform{item_id = id1, pos_mm = {150, 90}, rot_deg = 90}), "set p1")

	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = id0, additive = false}), "select flat 0")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = id1, additive = true}), "select flat 1")

	_, ref_before, ok_ref := vector_space_align_target_info(&app.vector_space)
	testing.expect(t, ok_ref, "has multi-item align target")

	// Verify all 6 Align_Mode variants via Cmd_Align_Selected_Flats
	testing.expect(t, app_execute_command(&app, Cmd_Align_Selected_Flats{mode = .Left}), "align left")
	b0, _ := flat_item_world_bbox_mm(&app.vector_space, &app.vector_space.items[vector_space_find_by_id(&app.vector_space, id0)])
	b1, _ := flat_item_world_bbox_mm(&app.vector_space, &app.vector_space.items[vector_space_find_by_id(&app.vector_space, id1)])
	testing.expect(t, math.abs(b0.min.x - ref_before.min.x) < 1e-5 && math.abs(b1.min.x - ref_before.min.x) < 1e-5, "Left edges match ref min.x")

	testing.expect(t, app_execute_command(&app, Cmd_Align_Selected_Flats{mode = .Right}), "align right")
	b0, _ = flat_item_world_bbox_mm(&app.vector_space, &app.vector_space.items[vector_space_find_by_id(&app.vector_space, id0)])
	b1, _ = flat_item_world_bbox_mm(&app.vector_space, &app.vector_space.items[vector_space_find_by_id(&app.vector_space, id1)])
	testing.expect(t, math.abs(b0.max.x - b1.max.x) < 1e-5, "Right edges match")

	testing.expect(t, app_execute_command(&app, Cmd_Align_Selected_Flats{mode = .Top}), "align top")
	b0, _ = flat_item_world_bbox_mm(&app.vector_space, &app.vector_space.items[vector_space_find_by_id(&app.vector_space, id0)])
	b1, _ = flat_item_world_bbox_mm(&app.vector_space, &app.vector_space.items[vector_space_find_by_id(&app.vector_space, id1)])
	testing.expect(t, math.abs(b0.min.y - b1.min.y) < 1e-5, "Top edges match")

	testing.expect(t, app_execute_command(&app, Cmd_Align_Selected_Flats{mode = .Bottom}), "align bottom")
	b0, _ = flat_item_world_bbox_mm(&app.vector_space, &app.vector_space.items[vector_space_find_by_id(&app.vector_space, id0)])
	b1, _ = flat_item_world_bbox_mm(&app.vector_space, &app.vector_space.items[vector_space_find_by_id(&app.vector_space, id1)])
	testing.expect(t, math.abs(b0.max.y - b1.max.y) < 1e-5, "Bottom edges match")

	testing.expect(t, app_execute_command(&app, Cmd_Align_Selected_Flats{mode = .Center_H}), "align center_h")
	b0, _ = flat_item_world_bbox_mm(&app.vector_space, &app.vector_space.items[vector_space_find_by_id(&app.vector_space, id0)])
	b1, _ = flat_item_world_bbox_mm(&app.vector_space, &app.vector_space.items[vector_space_find_by_id(&app.vector_space, id1)])
	testing.expect(t, math.abs((b0.min.y + b0.max.y) * 0.5 - (b1.min.y + b1.max.y) * 0.5) < 1e-5, "Center_H Y centers match")

	testing.expect(t, app_execute_command(&app, Cmd_Align_Selected_Flats{mode = .Center_V}), "align center_v")
	b0, _ = flat_item_world_bbox_mm(&app.vector_space, &app.vector_space.items[vector_space_find_by_id(&app.vector_space, id0)])
	b1, _ = flat_item_world_bbox_mm(&app.vector_space, &app.vector_space.items[vector_space_find_by_id(&app.vector_space, id1)])
	testing.expect(t, math.abs((b0.min.x + b0.max.x) * 0.5 - (b1.min.x + b1.max.x) * 0.5) < 1e-5, "Center_V X centers match")

	// Single-Part alignment against host Sheet A
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = id0, additive = false}), "select single part 0")
	testing.expect(t, app_execute_command(&app, Cmd_Align_Selected_Flats{mode = .Left}), "align single part left to sheet")
	sb, _ := flat_item_world_bbox_mm(&app.vector_space, &app.vector_space.items[0])
	b0, _ = flat_item_world_bbox_mm(&app.vector_space, &app.vector_space.items[vector_space_find_by_id(&app.vector_space, id0)])
	testing.expect(t, math.abs(b0.min.x - sb.min.x) < 1e-5, "single part aligned to Sheet A left edge")

	// Interactive Hold-'A' / 'A+E' test via app_gui_frame
	testing.expect(t, app_execute_command(&app, Cmd_Set_Flat_Transform{item_id = id0, pos_mm = {35, 40}, rot_deg = 0}), "reset p0")
	testing.expect(t, app_execute_command(&app, Cmd_Set_Flat_Transform{item_id = id1, pos_mm = {160, 120}, rot_deg = 0}), "reset p1")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = id0, additive = false}), "sel p0")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = id1, additive = true}), "sel p1")

	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016}, nil)
	vr_center := rect_center(app.ui.vector_rect)

	// Press and hold A at initiation point -> inside deadzone -> Align_Mode.None
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, a_held = true})
	testing.expect(t, app.vec_align.active && app.vec_align.mode == .None, "A enters align inside deadzone")

	// Flick left (-30 px) while holding A -> Left edge align
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = {vr_center.x - 30, vr_center.y}, a_held = true})
	testing.expect_value(t, app.vec_align.mode, Align_Mode.Left)

	// Also hold E while flicked left -> Center Vertically (vertical centerline, X matches)
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = {vr_center.x - 30, vr_center.y}, a_held = true, e_held = true})
	testing.expect_value(t, app.vec_align.mode, Align_Mode.Center_V)

	// Flick down (+30 px) with A+E -> Center Horizontally (horizontal centerline, Y matches)
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = {vr_center.x, vr_center.y + 30}, a_held = true, e_held = true})
	testing.expect_value(t, app.vec_align.mode, Align_Mode.Center_H)

	// Release A -> confirms Center_H & pushes undo snapshot
	undo_before := len(app.undo_stack)
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = {vr_center.x, vr_center.y + 30}, a_held = false, e_held = false})
	testing.expect(t, !app.vec_align.active, "releasing A exits align")
	testing.expect_value(t, len(app.undo_stack), undo_before + 1)
	b0, _ = flat_item_world_bbox_mm(&app.vector_space, &app.vector_space.items[vector_space_find_by_id(&app.vector_space, id0)])
	b1, _ = flat_item_world_bbox_mm(&app.vector_space, &app.vector_space.items[vector_space_find_by_id(&app.vector_space, id1)])
	testing.expect(t, math.abs((b0.min.y + b0.max.y) * 0.5 - (b1.min.y + b1.max.y) * 0.5) < 1e-5, "Center_H committed")

	// Undo restores pre-align pos_mm
	testing.expect(t, app_execute_command(&app, Cmd_Undo{}), "undo align")
	testing.expect(t, math.abs(app.vector_space.items[vector_space_find_by_id(&app.vector_space, id0)].pos_mm.y - 40.0) < 1e-5, "undo restored p0.y")
	testing.expect(t, math.abs(app.vector_space.items[vector_space_find_by_id(&app.vector_space, id1)].pos_mm.y - 120.0) < 1e-5, "undo restored p1.y")

	// RMB cancel while holding A restores origins and suppresses until A is released
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, a_held = true})
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = {vr_center.x + 30, vr_center.y}, a_held = true})
	testing.expect_value(t, app.vec_align.mode, Align_Mode.Right)
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = {vr_center.x + 30, vr_center.y}, a_held = true, mouse_right_dn = true})
	testing.expect(t, !app.vec_align.active && app.vec_align.suppressed_until_up, "RMB cancels & suppresses while A held")
	testing.expect(t, math.abs(app.vector_space.items[vector_space_find_by_id(&app.vector_space, id0)].pos_mm.x - 35.0) < 1e-5, "cancel restored p0.x")
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, a_held = false})
	testing.expect(t, !app.vec_align.suppressed_until_up, "releasing A clears suppression")
}

@(test)
test_vector_pattern_linear_and_rectangular_ux :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	alloc := mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	g_log_quiet = true; defer g_log_quiet = false

	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, "build/out", alloc), "app_init")
	defer app_destroy(&app)

	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "plate_with_hole"}), "load plate_with_hole")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0, additive = false}), "select plate")
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "send flat")

	pidx := vector_space_find_by_body(&app.vector_space, 0)
	testing.expect(t, pidx >= 0, "plate in vector space")
	pid := app.vector_space.items[pidx].id
	testing.expect(t, app_execute_command(&app, Cmd_Set_Flat_Transform{item_id = pid, pos_mm = {20, 20}, rot_deg = 0}), "place plate at (20,20)")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = pid, additive = false}), "select plate flat")

	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016}, nil)
	vr_center := rect_center(app.ui.vector_rect)

	// 1. Press 'T' -> enters 1D Linear Pattern (count_1 = 2, default gap = 5 mm)
	in_t := UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, key_count = 1}
	in_t.keys[0] = UI_Key_Event{vk = 'T'}
	app_gui_frame(&app, in_t)
	testing.expect(t, app.vec_pattern.active && !app.vec_pattern.rectangular, "T enters 1D pattern")
	testing.expect_value(t, app.vec_pattern.count_1, 2)
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Part), 1) // zero mutation during preview

	// Scroll wheel up twice -> count_1 = 4 without zooming canvas
	z_before := app.vector_space.zoom
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, mouse_wheel = 1.0})
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, mouse_wheel = 1.0})
	testing.expect_value(t, app.vec_pattern.count_1, 4)
	testing.expect(t, math.abs(app.vector_space.zoom - z_before) < 1e-6, "wheel adjusts count without zooming")

	// Direct numeric gap typing ('5') + direct count ('*3')
	in_num := UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, key_count = 1}
	in_num.keys[0] = UI_Key_Event{char_rune = '5'}
	app_gui_frame(&app, in_num)
	testing.expect(t, app.vec_pattern.has_typed_1 && math.abs(app.vec_pattern.step_1_mm.x - 125.0) < 1e-6, "typed 5 mm gap -> pitch 125 mm")

	in_cnt := UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, key_count = 2}
	in_cnt.keys[0] = UI_Key_Event{char_rune = '*'}
	in_cnt.keys[1] = UI_Key_Event{char_rune = '3'}
	app_gui_frame(&app, in_cnt)
	testing.expect_value(t, app.vec_pattern.count_1, 3)

	// Toggle D (Distribute) -> typed 5 -> span 250 -> Distribute span 250 / (3-1) = 125 mm
	in_d := UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, key_count = 1}
	in_d.keys[0] = UI_Key_Event{vk = 'D'}
	app_gui_frame(&app, in_d)
	testing.expect(t, app.vec_pattern.distribute_mode && math.abs(app.vec_pattern.step_1_mm.x - 125.0) < 1e-6, "D toggles distribute preserving step")
	app_gui_frame(&app, in_d) // back to Step mode

	// 2. Press Tab -> transitions to 2D Rectangular Pattern (count_2 = 2, active_axis = 1)
	in_tab := UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, key_count = 1}
	in_tab.keys[0] = UI_Key_Event{vk = VK_TAB}
	app_gui_frame(&app, in_tab)
	testing.expect(t, app.vec_pattern.rectangular && app.vec_pattern.active_axis == 1 && app.vec_pattern.count_2 == 2, "Tab enters 2D rect")

	// Type '10' for Axis 2 gap -> 80 + 10 = 90 mm step_2.y
	in_10 := UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, key_count = 2}
	in_10.keys[0] = UI_Key_Event{char_rune = '1'}
	in_10.keys[1] = UI_Key_Event{char_rune = '0'}
	app_gui_frame(&app, in_10)
	testing.expect(t, app.vec_pattern.has_typed_2 && math.abs(app.vec_pattern.step_2_mm.y - 90.0) < 1e-6, "typed 10 mm Y gap -> pitch 90 mm")

	// 3. LMB confirm -> commits 3x2 = 6 total parts (5 new) in 1 undo step
	undo_before := len(app.undo_stack)
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, mouse_left_dn = true})
	testing.expect(t, !app.vec_pattern.active, "LMB confirms pattern")
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Part), 6)
	testing.expect_value(t, len(app.undo_stack), undo_before + 1)

	// Verify last cell (i=2, j=1) position = (20 + 250, 20 + 90) = (270, 110)
	last_part := &app.vector_space.items[len(app.vector_space.items) - 1]
	testing.expect(t, math.abs(last_part.pos_mm.x - 270.0) < 1e-5 && math.abs(last_part.pos_mm.y - 110.0) < 1e-5, "3x2 last cell pos")

	// Undo & Redo
	testing.expect(t, app_execute_command(&app, Cmd_Undo{}), "undo pattern")
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Part), 1)
	testing.expect(t, app_execute_command(&app, Cmd_Redo{}), "redo pattern")
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Part), 6)

	// 4. Alt direction persists after Alt release, and T/Tab defaults Axis 2 perpendicular to Axis 1
	app_gui_frame(&app, in_t)
	testing.expect(t, app.vec_pattern.active, "re-enter pattern")
	a30 := 30.0 * math.PI / 180.0
	pos30 := Vec2{vr_center.x + f32(100.0 * math.cos(a30)), vr_center.y + f32(100.0 * math.sin(a30))}
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = pos30, alt = true})
	testing.expect(t, app.vec_pattern.dir_1_locked, "Alt locks custom direction")
	testing.expect(t, math.abs(app.vec_pattern.dir_1.x - math.cos(a30)) < 1e-5 && math.abs(app.vec_pattern.dir_1.y - math.sin(a30)) < 1e-5, "Alt snapped dir_1 to 30 deg")
	// Release Alt and move mouse -> dir_1 remains at 30 deg
	pos_after := Vec2{vr_center.x + 120, vr_center.y + 10}
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = pos_after, alt = false})
	testing.expect(t, math.abs(app.vec_pattern.dir_1.x - math.cos(a30)) < 1e-5 && math.abs(app.vec_pattern.dir_1.y - math.sin(a30)) < 1e-5, "dir_1 persists after Alt release")
	// Press Tab -> Axis 2 defaults perpendicular to Axis 1 (dot == 0)
	app_gui_frame(&app, in_tab)
	dot12 := app.vec_pattern.dir_1.x * app.vec_pattern.dir_2.x + app.vec_pattern.dir_1.y * app.vec_pattern.dir_2.y
	testing.expect(t, app.vec_pattern.rectangular && !app.vec_pattern.dir_2_locked && math.abs(dot12) < 1e-5, "Tab defaults Axis 2 perpendicular to Axis 1")

	in_esc := UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, key_count = 1}
	in_esc.keys[0] = UI_Key_Event{vk = VK_ESCAPE}
	app_gui_frame(&app, in_esc)
	testing.expect(t, !app.vec_pattern.active, "Esc cancels pattern")
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Part), 6)

	// 5. Pattern Sheet A + Label A via Cmd_Pattern_Selected_Flats -> unique sheet ranks (A, B, C) & Label IDs
	sheet_id := app.vector_space.items[0].id
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = sheet_id, additive = false}), "select Sheet A")
	testing.expect(t, app_execute_command(&app, Cmd_Pattern_Selected_Flats{
		count_1 = 3, step_1_mm = {330, 0}, count_2 = 1, step_2_mm = {0, 0},
	}), "pattern Sheet A x3")
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Sheet), 3)
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Label), 3)
	testing.expect(t, verify_invariants(&app), "invariants valid after sheet pattern")
}

@(test)
test_proj_pool_dedup_and_simd_helpers :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	alloc := mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	g_log_quiet = true; defer g_log_quiet = false

	// 1. SIMD hash & search helpers
	buf: [129]u8
	for i in 0 ..< len(buf) {
		buf[i] = u8((i * 37 + 11) & 0xFF)
	}
	testing.expect_value(t, hash_bytes_simd(nil), FNV64_OFFSET_BASIS)
	h_small1 := hash_bytes_simd(buf[:13])
	h_small2 := hash_bytes_simd(buf[:13])
	testing.expect_value(t, h_small1, h_small2)
	h_32 := hash_bytes_simd(buf[:32])
	h_full1 := hash_bytes_simd(buf[:])
	h_full2 := hash_bytes_simd(buf[:])
	testing.expect_value(t, h_full1, h_full2)
	testing.expect(t, h_32 != h_full1, "distinct lengths produce distinct hashes")

	buf[0] ~= 1
	testing.expect(t, hash_bytes_simd(buf[:]) != h_full1, "start byte mutation changes simd hash")
	buf[0] ~= 1
	buf[64] ~= 1
	testing.expect(t, hash_bytes_simd(buf[:]) != h_full1, "middle byte mutation changes simd hash")
	buf[64] ~= 1
	buf[128] ~= 1
	testing.expect(t, hash_bytes_simd(buf[:]) != h_full1, "tail byte mutation changes simd hash")
	buf[128] ~= 1

	u64s := [11]u64{10, 20, 30, 40, 50, 60, 70, 80, 90, 50, 100}
	testing.expect_value(t, simd_find_u64(u64s[:], 999), -1)
	testing.expect_value(t, simd_find_u64(u64s[:], 10), 0)
	testing.expect_value(t, simd_find_u64(u64s[:], 40), 3)
	testing.expect_value(t, simd_find_u64(u64s[:], 50), 4)
	testing.expect_value(t, simd_find_u64(u64s[:], 50, 5), 9)
	testing.expect_value(t, simd_find_u64(u64s[:], 100), 10)

	u32s := [19]u32{1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 5, 14, 15, 16, 17, 18, 19}
	testing.expect_value(t, simd_find_u32(u32s[:], 42), -1)
	testing.expect_value(t, simd_find_u32(u32s[:], 1), 0)
	testing.expect_value(t, simd_find_u32(u32s[:], 8), 7)
	testing.expect_value(t, simd_find_u32(u32s[:], 9), 8)
	testing.expect_value(t, simd_find_u32(u32s[:], 5, 5), 12)
	testing.expect_value(t, simd_find_u32(u32s[:], 19), 18)

	empty_b, empty_ok := simd_bbox_pts_f64(nil, nil)
	_ = empty_b
	testing.expect(t, !empty_ok, "empty point slice has no bbox")
	xs := [9]f64{5.0, -3.5, 12.25, 0.0, 8.0, 1.5, -3.5, 4.0, 22.5}
	ys := [9]f64{2.0, 14.0, -7.25, 0.0, 3.0, -1.0, 14.0, 5.5, -2.0}
	bb, bb_ok := simd_bbox_pts_f64(xs[:], ys[:])
	testing.expect(t, bb_ok, "simd bbox ok")
	testing.expect(t, math.abs(bb.min.x - (-3.5)) < 1e-12 && math.abs(bb.max.x - 22.5) < 1e-12, "simd bbox X bounds")
	testing.expect(t, math.abs(bb.min.y - (-7.25)) < 1e-12 && math.abs(bb.max.y - 14.0) < 1e-12, "simd bbox Y bounds")

	// 2. Proj_Pool deduplication across 10 patterned part instances
	{
		app: App_State
		testing.expect(t, app_init(&app, true, 0, nil, nil, "build/out", alloc), "app_init")
		defer app_destroy(&app)

		testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "plate_with_hole"}), "load plate_with_hole")
		testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0, additive = false}), "select part 0")
		testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "send flat")

		pidx := vector_space_find_by_body(&app.vector_space, 0)
		testing.expect(t, pidx >= 0, "part placed")
		pid := app.vector_space.items[pidx].id
		testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = pid, additive = false}), "select flat")
		testing.expect(t, app_execute_command(&app, Cmd_Pattern_Selected_Flats{
			count_1 = 10, step_1_mm = {130, 0}, count_2 = 1, step_2_mm = {0, 0},
		}), "pattern 10 parts")

		testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Part), 10)
		testing.expect_value(t, len(app.vector_space.proj_pool.ids), 1)
		ref_proj_id := app.vector_space.items[vector_space_find_by_id(&app.vector_space, pid)].proj_id
		testing.expect(t, ref_proj_id != PROJ_ID_NONE, "valid proj_id")
		for it in app.vector_space.items {
			if it.kind == .Part {
				testing.expect_value(t, it.proj_id, ref_proj_id)
			}
		}

		svg, ok_svg := export_vector_space_svg(&app.vector_space, alloc)
		testing.expect(t, ok_svg, "export svg with pooled proj")
		defer delete(svg, alloc)
		testing.expect(t, strings.contains(svg, "<svg ") && strings.contains(svg, "<path "), "svg has valid header and paths")
		testing.expect(t, verify_invariants(&app), "invariants valid")
	}
}

@(test)
test_versioning_save_fusion_update_and_restore :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	alloc := mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	g_log_quiet = true; defer g_log_quiet = false

	plyp_rel := "test_versioning_sys.plyp"
	{
		app: App_State
		testing.expect(t, app_init(&app, true, 0, nil, nil, "build/out", alloc), "app_init")
		defer app_destroy(&app)
		full_plyp := app_resolve_out_path(&app, plyp_rel)
		defer _ = os.remove(full_plyp)

		// 1. Load fusion_v1, place & duplicate a flat part, then Save (.Manual_Save -> v1)
		testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "fusion_v1"}), "load fusion_v1")
		testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0, additive = false}), "select body 0")
		testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "send flat")
		part_id := FLAT_ITEM_NONE
		for it in app.vector_space.items {
			if it.kind == .Part { part_id = it.id; break }
		}
		testing.expect(t, part_id != FLAT_ITEM_NONE, "part item exists")
		testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = part_id, additive = false}), "select flat")
		testing.expect(t, app_execute_command(&app, Cmd_Duplicate_Selected_Flats{}), "duplicate flat")
		testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Part), 2)

		svg_v1, ok_svg1 := export_vector_space_svg(&app.vector_space, alloc)
		testing.expect(t, ok_svg1, "export svg_v1")
		defer delete(svg_v1, alloc)

		testing.expect(t, app_execute_command(&app, Cmd_Save_Project{path = plyp_rel}), "save v1 project")
		testing.expect_value(t, len(app.versions.ids), 1)
		testing.expect_value(t, app.versions.triggers[0], Version_Trigger.Manual_Save)
		testing.expect_value(t, app.versions.active_id, app.versions.ids[0])
		v1_id := app.versions.ids[0]

		// 2. Apply Fusion update fusion_v2 -> auto-creates .Pre_Fusion_Update (v2) before updating
		testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "fusion_v2"}), "update to fusion_v2")
		testing.expect_value(t, len(app.versions.ids), 2)
		testing.expect_value(t, app.versions.triggers[1], Version_Trigger.Pre_Fusion_Update)
		testing.expect(t, app.diff.active, "diff active after fusion_v2")
		v2_pre_id := app.versions.ids[1]

		// Save again (.Manual_Save -> v3) so v1, v2, v3 are all packed into the .plyp project
		testing.expect(t, app_execute_command(&app, Cmd_Save_Project{path = plyp_rel}), "save v3 project")
		testing.expect_value(t, len(app.versions.ids), 3)
		testing.expect_value(t, app.versions.triggers[2], Version_Trigger.Manual_Save)
		testing.expect_value(t, app.versions.active_id, app.versions.ids[2])

		// 3. Re-open .plyp into fresh App_State -> verifies all 3 versions + blobs + deduplicated Proj_Pool
		app2: App_State
		testing.expect(t, app_init(&app2, true, 0, nil, nil, "build/out", alloc), "init app2")
		defer app_destroy(&app2)
		testing.expect(t, app_execute_command(&app2, Cmd_Load_Project{path = plyp_rel}), "open saved plyp")
		testing.expect_value(t, len(app2.versions.ids), 3)
		testing.expect_value(t, len(app2.brep_blobs), 2)
		testing.expect(t, app2.diff.active, "app2 starts on v3 (fusion_v2 diff)")
		testing.expect(t, app_get_snapshot(&app2).source_label == "fusion_v2", "app2 snapshot is fusion_v2")
		testing.expect(t, len(app2.vector_space.proj_pool.ids) <= 2, "Proj_Pool deduplicates shared vectors")

		// 4. Restore v2 (pre-fusion-update) -> reverts to fusion_v1 and matches svg_v1; Cmd_Undo goes back to fusion_v2
		testing.expect(t, app_execute_command(&app2, Cmd_Restore_Version{version_id = v2_pre_id}), "restore pre-update v2")
		testing.expect_value(t, app2.versions.active_id, v2_pre_id)
		testing.expect(t, !app2.diff.active, "diff cleared on restored fusion_v1")
		testing.expect(t, app_get_snapshot(&app2).source_label == "fusion_v1", "restored snapshot is fusion_v1")

		svg_restored, ok_svg_res := export_vector_space_svg(&app2.vector_space, alloc)
		testing.expect(t, ok_svg_res, "export restored svg")
		defer delete(svg_restored, alloc)
		testing.expect(t, svg_restored == svg_v1, "restored v2 matches pre-update SVG byte-for-byte")

		testing.expect(t, app_execute_command(&app2, Cmd_Undo{}), "undo version restore")
		testing.expect(t, app2.diff.active && app_get_snapshot(&app2).source_label == "fusion_v2", "undo brings back fusion_v2")

		// 5. Delete versions and verify pruning/invariants
		v3_id := app2.versions.ids[2]
		testing.expect(t, app_execute_command(&app2, Cmd_Delete_Version{version_id = v1_id}), "delete v1")
		testing.expect(t, app_execute_command(&app2, Cmd_Delete_Version{version_id = v2_pre_id}), "delete v2")
		testing.expect_value(t, len(app2.versions.ids), 1)
		testing.expect_value(t, app2.versions.ids[0], v3_id)
		testing.expect(t, verify_invariants(&app2), "invariants valid after version deletes")
	}
}

@(test)
test_async_save_and_load_plyp_on_worker_pool :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	alloc := mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	g_log_quiet = true; defer g_log_quiet = false

	plyp_rel := "test_async_pool.plyp"
	{
		app: App_State
		testing.expect(t, app_init(&app, false, 0, nil, nil, "build/out", alloc), "init GUI/async app")
		defer app_destroy(&app)
		full_plyp := app_resolve_out_path(&app, plyp_rel)
		defer _ = os.remove(full_plyp)

		// Async sample load on Worker_Pool
		testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "plate_with_hole"}), "dispatch async sample load")
		worker_pool_wait_idle(&app.pool)
		testing.expect(t, app_has_completed_async_load(&app), "async sample load completed")
		app_consume_async_load(&app)
		testing.expect(t, app_get_snapshot(&app) != nil && app_get_snapshot(&app).source_label == "plate_with_hole", "sample committed")

		testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0, additive = false}), "select part")
		testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "send flat")
		svg_orig, ok_svg1 := export_vector_space_svg(&app.vector_space, alloc)
		testing.expect(t, ok_svg1, "export svg_orig")
		defer delete(svg_orig, alloc)

		// Async PLYP2 save on SPMD Worker_Pool
		testing.expect(t, app_execute_command(&app, Cmd_Save_Project{path = plyp_rel}), "dispatch async project save")
		testing.expect_value(t, len(app.versions.ids), 1)
		worker_pool_wait_idle(&app.pool)
		testing.expect(t, app_has_completed_async_save(&app), "async save completed")
		app_consume_async_save(&app)
		testing.expect(t, !app_project_is_dirty(&app), "clean after async save consume")

		// Async PLYP2 load into fresh App_State
		app2: App_State
		testing.expect(t, app_init(&app2, false, 0, nil, nil, "build/out", alloc), "init second async app")
		defer app_destroy(&app2)
		testing.expect(t, app_execute_command(&app2, Cmd_Load_Project{path = plyp_rel}), "dispatch async project load")
		worker_pool_wait_idle(&app2.pool)
		testing.expect(t, app_has_completed_async_load(&app2), "async load completed")
		app_consume_async_load(&app2)

		testing.expect_value(t, len(app2.versions.ids), 1)
		testing.expect_value(t, len(app2.vector_space.proj_pool.ids), len(app.vector_space.proj_pool.ids))
		svg_loaded, ok_svg2 := export_vector_space_svg(&app2.vector_space, alloc)
		testing.expect(t, ok_svg2, "export svg_loaded")
		defer delete(svg_loaded, alloc)
		testing.expect(t, svg_loaded == svg_orig, "async roundtrip preserves SVG byte-for-byte")
		testing.expect(t, verify_invariants(&app2), "app2 invariants valid")
	}
}

@(test)
test_vector_grouping_w_select_and_outliner :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	alloc := mem.tracking_allocator(&track)
	defer free_all(context.temp_allocator)
	g_log_quiet = true; defer g_log_quiet = false

	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, "build/out", alloc), "app_init")
	defer app_destroy(&app)

	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "plate_with_hole"}), "load plate_with_hole")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0, additive = false}), "select plate")
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "send flat")

	pidx := vector_space_find_by_body(&app.vector_space, 0)
	testing.expect(t, pidx >= 0, "plate in vector space")
	id0 := app.vector_space.items[pidx].id
	testing.expect(t, app_execute_command(&app, Cmd_Set_Flat_Transform{item_id = id0, pos_mm = {20, 20}, rot_deg = 0}), "place at (20,20)")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = id0, additive = false}), "select part")

	// 1. Pattern 2x2 -> wraps original + 3 clones under a .Group ("Array 2x2")
	testing.expect(t, app_execute_command(&app, Cmd_Pattern_Selected_Flats{
		count_1 = 2, step_1_mm = {140, 0}, count_2 = 2, step_2_mm = {0, 100},
	}), "pattern 2x2")
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Group), 1)
	testing.expect_value(t, vector_space_count_kind(&app.vector_space, .Part), 4)

	grp_id := FLAT_ITEM_NONE
	for &it in app.vector_space.items {
		if it.kind == .Group {
			grp_id = it.id
			testing.expect(t, flat_item_name(&app.vector_space, &it) == "Array 2x2", "group name Array 2x2")
		}
	}
	testing.expect(t, grp_id != FLAT_ITEM_NONE, "group exists")
	for &it in app.vector_space.items {
		if it.kind == .Part {
			testing.expect_value(t, it.parent_id, grp_id)
		}
	}

	// 2. Selecting & moving 1 child Part moves ONLY that Part (grouping does not lock or offset it)
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = id0, additive = false}), "select single child part")
	testing.expect(t, app_execute_command(&app, Cmd_Translate_Selected_Flats{delta_mm = {10, 5}}), "translate child part")
	p0_after := &app.vector_space.items[vector_space_find_by_id(&app.vector_space, id0)]
	testing.expect(t, math.abs(p0_after.pos_mm.x - 30.0) < 1e-5 && math.abs(p0_after.pos_mm.y - 25.0) < 1e-5, "child moved independently")
	// Check another array sibling stayed at (160, 20)
	sibling_untouched := false
	for &it in app.vector_space.items {
		if it.kind == .Part && it.id != id0 && math.abs(it.pos_mm.x - 160.0) < 1e-5 && math.abs(it.pos_mm.y - 20.0) < 1e-5 {
			sibling_untouched = true
		}
	}
	testing.expect(t, sibling_untouched, "array sibling unaffected")

	// 3. Box-select in Vector Space never selects .Group
	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016}, nil)
	vr := app.ui.vector_rect
	vr_center := rect_center(vr)
	testing.expect(t, app_execute_command(&app, Cmd_Box_Select{in_vector = true, start_pos = {vr.x0 + 2, vr.y0 + 2}, end_pos = {vr.x1 - 2, vr.y1 - 2}}), "box select all")
	grp_idx := vector_space_find_by_id(&app.vector_space, grp_id)
	testing.expect(t, grp_idx >= 0 && !app.vector_space.items[grp_idx].selected, "box select skips Group")
	testing.expect_value(t, vector_space_selected_count(&app.vector_space), 6)

	// 4. 'W' hierarchy & 'W+R' radius selection on flat items in Vector Space
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = id0, additive = false}), "select id0 for W")
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, mouse_wheel = 1.0, w_held = true})
	testing.expect(t, app.w_select.active && app.w_select.in_vector, "W select active in Vector Space")
	testing.expect_value(t, vector_space_selected_count(&app.vector_space), 4)

	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, mouse_wheel = -1.0, w_held = true})
	testing.expect_value(t, vector_space_selected_count(&app.vector_space), 1)

	in_wr := UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, w_held = true, key_count = 1}
	in_wr.keys[0] = UI_Key_Event{vk = 'R'}
	app_gui_frame(&app, in_wr)
	testing.expect(t, app.w_select.active && app.w_select.in_vector && app.w_select.radius_mode, "W+R radius mode in Vector Space")
	for _ in 0 ..< 8 {
		app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, mouse_wheel = 1.0, w_held = true})
	}
	testing.expect(t, vector_space_selected_count(&app.vector_space) == 4, "W+R radius grows to select nearby array parts")
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, w_held = false})
	testing.expect(t, !app.w_select.active, "releasing W ends vector W select")

	// 5. Outliner orders all Sheets first (even newly added Sheet B) & supports collapsing Group nodes
	testing.expect(t, app_execute_command(&app, Cmd_Add_Sheet{size_mm = {304.8, 304.8}}), "add Sheet B")
	sheet_b_id := app.vector_space.selected_item
	out_pid, _, found_out := panel_find_view(&app.panels, .Outliner)
	testing.expect(t, found_out, "Outliner panel exists")

	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016}, nil)
	sb_box := ui_box_lookup_or_create(&app.ui, fnv64a_str(fmt.tprintf("out_v_%d_%d", out_pid, sheet_b_id)))
	grp_box := ui_box_lookup_or_create(&app.ui, fnv64a_str(fmt.tprintf("out_v_%d_%d", out_pid, grp_id)))
	id0_box := ui_box_lookup_or_create(&app.ui, fnv64a_str(fmt.tprintf("out_v_%d_%d", out_pid, id0)))
	testing.expect(t, sb_box.rect.y0 < grp_box.rect.y0, "Sheet B ordered before Group in Outliner")
	testing.expect(t, id0_box.last_frame_index == app.ui.frame_index, "Group child visible while expanded")

	// Click Group chevron to collapse -> child hides; click again -> child re-appears
	chv_pt := Vec2{grp_box.rect.x0 + 4, (grp_box.rect.y0 + grp_box.rect.y1) * 0.5}
	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = chv_pt, mouse_left = true, mouse_left_dn = true}, nil)
	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = chv_pt, mouse_left_up = true}, nil)
	_ = app_drain_commands(&app)
	testing.expect(t, app_vec_outliner_is_collapsed(&app, grp_id), "Group collapsed via chevron click")

	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016}, nil)
	id0_box = ui_box_lookup_or_create(&app.ui, fnv64a_str(fmt.tprintf("out_v_%d_%d", out_pid, id0)))
	testing.expect(t, id0_box.last_frame_index < app.ui.frame_index, "Group child hidden when collapsed")

	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = chv_pt, mouse_left = true, mouse_left_dn = true}, nil)
	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = chv_pt, mouse_left_up = true}, nil)
	_ = app_drain_commands(&app)
	testing.expect(t, !app_vec_outliner_is_collapsed(&app, grp_id), "Group expanded on second click")
	testing.expect(t, verify_invariants(&app), "invariants valid")
}

@(test)
test_selection_deselect_visibility_undo_and_vector_modes :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
	}

	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, "build/out", alloc), "init app")
	defer app_destroy(&app)

	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "cabinet_v1"}), "load cabinet_v1")
	app_build_ui(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016}, nil)
	vr := app.ui.vector_rect
	dr := app.ui.design_rect

	// 1. Visibility changes are undoable
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0, additive = false}), "select part 0")
	testing.expect(t, app_execute_command(&app, Cmd_Toggle_Hide_Selected{}), "hide part 0")
	testing.expect(t, app.hidden_parts[0], "part 0 hidden")
	testing.expect(t, app_execute_command(&app, Cmd_Undo{}), "undo hide")
	testing.expect(t, !app.hidden_parts[0], "part 0 visible after undo")
	testing.expect(t, app_execute_command(&app, Cmd_Redo{}), "redo hide")
	testing.expect(t, app.hidden_parts[0], "part 0 hidden after redo")
	testing.expect(t, app_execute_command(&app, Cmd_Show_All{}), "show all")
	testing.expect(t, !app.hidden_parts[0], "part 0 visible after show all")
	testing.expect(t, app_execute_command(&app, Cmd_Undo{}), "undo show all")
	testing.expect(t, app.hidden_parts[0], "part 0 hidden again after undo show all")
	testing.expect(t, app_execute_command(&app, Cmd_Show_All{}), "restore all visible")

	// 2. Ctrl+Box Select deselects in 3D Design Space & Vector Space
	testing.expect(t, app_execute_command(&app, Cmd_Select_All_Parts{}), "select all 3D parts")
	testing.expect(t, app_selected_part_count(&app) >= 2, "multiple 3D parts selected")
	snap := app_get_snapshot(&app)
	vp, _, _, _ := camera_view_proj(app.camera, max(f32(1), rect_width(dr)) / max(f32(1), rect_height(dr)))
	b0_r := app_body_screen_rect(vp, dr, snap.model.bodies[0])
	testing.expect(t, app_execute_command(&app, Cmd_Box_Select{
		in_vector = false,
		start_pos = {b0_r.x0 - 4, b0_r.y0 - 4},
		end_pos   = {b0_r.x1 + 4, b0_r.y1 + 4},
		deselect  = true,
	}), "ctrl box deselect 3D part 0")
	testing.expect(t, !app.selected_parts[0], "part 0 deselected by box")
	testing.expect(t, app_selected_part_count(&app) >= 1, "other 3D parts kept selected")

	// Send a flat and duplicate it into Vector Space for Spacing / Lock / Rotate tests
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0, additive = false}), "select part 0")
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "send part 0")
	id0 := FLAT_ITEM_NONE
	for it in app.vector_space.items {
		if it.kind == .Part { id0 = it.id; break }
	}
	testing.expect(t, id0 != FLAT_ITEM_NONE, "part 0 in vector space")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = id0, additive = false}), "select id0")
	testing.expect(t, app_execute_command(&app, Cmd_Duplicate_Selected_Flats{}), "duplicate id0")
	id1 := app.vector_space.selected_item
	testing.expect(t, id0 != id1 && id1 != FLAT_ITEM_NONE, "two flat parts created")

	i0 := vector_space_find_by_id(&app.vector_space, id0)
	i1 := vector_space_find_by_id(&app.vector_space, id1)
	app.vector_space.items[i0].pos_mm = {100, 100}
	app.vector_space.items[i1].pos_mm = {300, 200}
	vector_space_recompute_ids(&app.vector_space)

	// Select both flats, then Ctrl+Box Select deselects id0 while keeping id1
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = id0, additive = false}), "select id0")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = id1, additive = true}), "add id1")
	testing.expect_value(t, vector_space_selected_count(&app.vector_space), 2)
	r0 := app_flat_item_screen_rect(&app.vector_space, vr, &app.vector_space.items[i0])
	testing.expect(t, app_execute_command(&app, Cmd_Box_Select{
		in_vector = true,
		start_pos = {r0.x0 - 2, r0.y0 - 2},
		end_pos   = {r0.x1 + 2, r0.y1 + 2},
		deselect  = true,
	}), "ctrl box deselect id0")
	testing.expect(t, !app.vector_space.items[i0].selected && app.vector_space.items[i1].selected, "only id1 remains selected")

	// Reselect both for Vector Space G (X/Y lock + R toggle), standalone R (+ Shift free angle), and S (spacing + X/Y lock)
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = id0, additive = true}), "reselect id0")
	testing.expect_value(t, vector_space_selected_count(&app.vector_space), 2)
	vr_center := rect_center(vr)

	// 3. 'G' mode + 'X' lock & 'Y' lock
	in_g := UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, key_count = 1}
	in_g.keys[0] = UI_Key_Event{vk = 'G'}
	app_gui_frame(&app, in_g)
	testing.expect(t, app.vec_transform_active && app.vec_transform_mode == .Move, "G starts Move mode")

	in_x := UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, key_count = 1}
	in_x.keys[0] = UI_Key_Event{vk = 'X'}
	app_gui_frame(&app, in_x)
	testing.expect(t, app.vec_axis_lock == .X, "X locks horizontal")
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center + Vec2{40, 60}})
	testing.expect(t, math.abs(app.vector_space.items[i0].pos_mm.x - 100.0) > 1.0, "X moves horizontally")
	testing.expect(t, math.abs(app.vector_space.items[i0].pos_mm.y - 100.0) < 1e-6, "X lock keeps Y fixed")

	in_y := UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center + Vec2{40, 60}, key_count = 1}
	in_y.keys[0] = UI_Key_Event{vk = 'Y'}
	app_gui_frame(&app, in_y)
	testing.expect(t, app.vec_axis_lock == .Y, "Y locks vertical")
	testing.expect(t, math.abs(app.vector_space.items[i0].pos_mm.x - 100.0) < 1e-6, "Y lock restores X")
	testing.expect(t, math.abs(app.vector_space.items[i0].pos_mm.y - 100.0) > 1.0, "Y moves vertically")

	// Hold R inside G mode -> Rotate while held, return to Move on release, then cancel
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center + Vec2{40, 60}, r_held = true})
	testing.expect(t, app.vec_transform_active && app.vec_transform_mode == .Rotate && app.vec_transform_rotating, "Holding R enters rotation inside G mode")
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center + Vec2{40, 60}, r_held = false})
	testing.expect(t, app.vec_transform_active && app.vec_transform_mode == .Move && !app.vec_transform_rotating, "Releasing R returns to Move inside G mode")
	app_cancel_vector_transform(&app)

	// 4. Standalone 'R' mode + Shift free angle (stays active without holding R)
	mid_r_mm, ok_rmid := vector_space_selected_midpoint_mm(&app.vector_space)
	testing.expect(t, ok_rmid, "rot midpoint valid")
	piv_px := vector_mm_to_screen(&app.vector_space, vr, mid_r_mm)
	start_r_px := Vec2{piv_px.x + 100, piv_px.y}
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = start_r_px, key_count = 1, keys = {0 = UI_Key_Event{vk = 'R'}}})
	testing.expect(t, app.vec_transform_active && app.vec_transform_mode == .Rotate && app.vec_transform_rotating, "Standalone R enters Rotate mode")
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = start_r_px, r_held = false})
	testing.expect(t, app.vec_transform_active && app.vec_transform_mode == .Rotate && app.vec_transform_rotating, "Standalone R stays in Rotate mode when R released")
	a_free := 22.0 * math.PI / 180.0
	pos_free := Vec2{piv_px.x + f32(100.0 * math.cos(a_free)), piv_px.y + f32(100.0 * math.sin(a_free))}
	app_update_vector_transform(&app, pos_free, false, false)
	testing.expect(t, math.abs(app.vec_rot_snapped_deg - 15.0) < 1e-6, "Rotate snaps to 15 deg without Shift")
	app_update_vector_transform(&app, pos_free, true, false)
	testing.expect(t, math.abs(app.vec_rot_snapped_deg - 22.0) < 0.8, "Shift unlocks free angle in standalone R")
	app_cancel_vector_transform(&app)

	// 5. 'S' Spacing mode in Vector Space + X/Y lock
	app.vector_space.items[i0].pos_mm = {100, 100}
	app.vector_space.items[i1].pos_mm = {300, 200}
	vector_space_recompute_ids(&app.vector_space)
	c0_before := flat_item_world_center_mm(&app.vector_space, &app.vector_space.items[i0])
	c1_before := flat_item_world_center_mm(&app.vector_space, &app.vector_space.items[i1])
	mid_mm, ok_mid := vector_space_selected_midpoint_mm(&app.vector_space)
	testing.expect(t, ok_mid, "midpoint valid")
	start_sp_px := vector_mm_to_screen(&app.vector_space, vr, mid_mm + Vec2_f64{50, 0})
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = start_sp_px, key_count = 1, keys = {0 = UI_Key_Event{vk = 'S'}}})
	testing.expect(t, app.vec_transform_active && app.vec_transform_mode == .Spacing, "S enters Spacing mode")

	// Move mouse to 2x distance from midpoint -> spacing doubles
	double_sp_px := vector_mm_to_screen(&app.vector_space, vr, mid_mm + Vec2_f64{100, 0})
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = double_sp_px})
	c0_2x := flat_item_world_center_mm(&app.vector_space, &app.vector_space.items[i0])
	c1_2x := flat_item_world_center_mm(&app.vector_space, &app.vector_space.items[i1])
	testing.expect(t, math.abs((c1_2x.x - c0_2x.x) - 2.0 * (c1_before.x - c0_before.x)) < 1.0, "2x X spacing")
	testing.expect(t, math.abs((c1_2x.y - c0_2x.y) - 2.0 * (c1_before.y - c0_before.y)) < 1.0, "2x Y spacing")

	// Lock X in Spacing mode -> Y spacing stays 1x while X spacing stays 2x
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = double_sp_px, key_count = 1, keys = {0 = UI_Key_Event{vk = 'X'}}})
	c0_xlock := flat_item_world_center_mm(&app.vector_space, &app.vector_space.items[i0])
	c1_xlock := flat_item_world_center_mm(&app.vector_space, &app.vector_space.items[i1])
	testing.expect(t, math.abs((c1_xlock.x - c0_xlock.x) - 2.0 * (c1_before.x - c0_before.x)) < 1.0, "X-locked spacing expands X")
	testing.expect(t, math.abs((c1_xlock.y - c0_xlock.y) - (c1_before.y - c0_before.y)) < 1e-5, "X-locked spacing preserves Y")
	app_confirm_vector_transform(&app)

	// 6. Undo preserves 3D camera & 2D vector pan/zoom, and 10x zoom limits work
	testing.expect(t, app_execute_command(&app, Cmd_Orbit_Camera{dyaw = 0.45, dpitch = -0.25}), "orbit camera")
	testing.expect(t, app_execute_command(&app, Cmd_Pan_Camera{dx_px = 40, dy_px = -20, vp_h = 600}), "pan camera")
	testing.expect(t, app_execute_command(&app, Cmd_Zoom_Camera{wheel_delta = 60.0}), "zoom in 3D to 10x closer min")
	testing.expect(t, math.abs(app.camera.distance - 1.0) < 1e-4, "3D zoom in reaches 1.0")
	testing.expect(t, app_execute_command(&app, Cmd_Zoom_Camera{wheel_delta = -100.0}), "zoom out 3D to 10x farther max")
	testing.expect(t, math.abs(app.camera.distance - 50000.0) < 1e-2, "3D zoom out reaches 50000.0")
	testing.expect(t, app_execute_command(&app, Cmd_Pan_Zoom_Vector{wheel_delta = -35.0}), "zoom out 2D to 10x")
	testing.expect(t, math.abs(app.vector_space.zoom - 0.035) < 1e-5, "2D zoom out reaches 0.035")
	testing.expect(t, app_execute_command(&app, Cmd_Pan_Zoom_Vector{wheel_delta = 100.0}), "zoom in 2D to 10x")
	testing.expect(t, math.abs(app.vector_space.zoom - 250.0) < 1e-3, "2D zoom in reaches 250.0")

	cam_before_undo := app.camera
	vec_pan_before_undo := app.vector_space.pan_mm
	vec_zoom_before_undo := app.vector_space.zoom
	testing.expect(t, app_execute_command(&app, Cmd_Undo{}), "undo after camera moves")
	testing.expect(t, math.abs(app.camera.yaw - cam_before_undo.yaw) < 1e-6 && math.abs(app.camera.pitch - cam_before_undo.pitch) < 1e-6, "undo preserves camera angle")
	testing.expect(t, math.abs(app.camera.distance - cam_before_undo.distance) < 1e-4 && math.abs(app.camera.target.x - cam_before_undo.target.x) < 1e-4, "undo preserves camera position")
	testing.expect(t, math.abs(app.vector_space.zoom - vec_zoom_before_undo) < 1e-6 && math.abs(app.vector_space.pan_mm.x - vec_pan_before_undo.x) < 1e-6, "undo preserves 2D vector pan/zoom")
	testing.expect(t, verify_invariants(&app), "invariants valid")
}

@(test)
test_flat_face_selection_mode :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
	}

	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, "build/out", alloc), "init app")
	defer app_destroy(&app)

	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "cabinet_v1"}), "load cabinet_v1")
	snap := app_get_snapshot(&app)
	testing.expect(t, snap != nil && len(snap.model.components) >= 2, "multi-component model")

	testing.expect(t, app_execute_command(&app, Cmd_Select_All_Parts{}), "select all")
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{skip_non_flat = true}), "send flat")

	// Find two laid-out parts belonging to distinct components
	part0_id := FLAT_ITEM_NONE
	part1_id := FLAT_ITEM_NONE
	comp0 := max(u32)
	comp1 := max(u32)
	for &it in app.vector_space.items {
		if it.kind != .Part { continue }
		if part0_id == FLAT_ITEM_NONE {
			part0_id = it.id
			comp0 = it.source_comp_idx
		} else if it.source_comp_idx != comp0 {
			part1_id = it.id
			comp1 = it.source_comp_idx
			break
		}
	}
	testing.expect(t, part0_id != FLAT_ITEM_NONE && part1_id != FLAT_ITEM_NONE, "two distinct flat parts")

	// Palette contains "Select Flat Face"
	app.palette.kind = .Command
	pal := app_build_palette_items(&app, context.temp_allocator)
	app.palette.kind = .None
	has_pal := false
	has_sample := false
	for pi in pal {
		if pi.title == "Select Flat Face" { has_pal = true }
		if _, is_sample := pi.cmd.(Cmd_Load_Sample); is_sample { has_sample = true }
	}
	testing.expect(t, has_pal, "palette has Select Flat Face")
	testing.expect(t, !has_sample, "palette has no sample commands")

	// Entering with no parts selected fails
	testing.expect(t, app_execute_command(&app, Cmd_Clear_Selection{}), "clear selection")
	testing.expect(t, !app_execute_command(&app, Cmd_Begin_Flat_Face_Select{}), "cannot enter flat face select with no parts")

	// Select only first part in Vector Space and enter flat face selection mode
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = part0_id, additive = false}), "select part0")
	p0_idx := vector_space_find_by_id(&app.vector_space, part0_id)
	orig_face := app.vector_space.items[p0_idx].source_face_id
	cam_before := app.camera
	app.camera.distance = 9999.0
	testing.expect(t, app_execute_command(&app, Cmd_Begin_Flat_Face_Select{}), "begin flat face select")
	testing.expect(t, app.flat_face_select_active, "flat_face_select_active true")
	testing.expect_value(t, app.selected_face, orig_face)
	testing.expect(t, math.abs(app.camera.distance - 9999.0) > 1.0, "camera fit on enter")
	_ = cam_before

	rp1 := app_build_render_params(&app, nil, nil)
	vis_c0 := 0
	vis_c1 := 0
	for bi in 0 ..< len(snap.model.bodies) {
		if brep_body_is_flat_only(&snap.model, u32(bi)) { continue }
		hidden := (rp1.curr_body_flags[bi] & BODY_FLAG_HIDDEN) != 0
		if snap.model.bodies[bi].component_idx == comp0 && !hidden { vis_c0 += 1 }
		if snap.model.bodies[bi].component_idx == comp1 && !hidden { vis_c1 += 1 }
	}
	testing.expect(t, vis_c0 == 1, "exactly one instance of selected component visible")
	testing.expect(t, vis_c1 == 0, "unselected component hidden in flat face selection mode")

	// Additively select second part -> both components show 1 instance each
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = part1_id, additive = true}), "additive select part1")
	rp2 := app_build_render_params(&app, nil, nil)
	vis_c1_after := 0
	for bi in 0 ..< len(snap.model.bodies) {
		if brep_body_is_flat_only(&snap.model, u32(bi)) { continue }
		if snap.model.bodies[bi].component_idx == comp1 && (rp2.curr_body_flags[bi] & BODY_FLAG_HIDDEN) == 0 {
			vis_c1_after += 1
		}
	}
	testing.expect(t, vis_c1_after == 1, "newly selected component shows single instance")

	// Pick opposite face on part0, then Esc cancels & reverts to orig_face
	ca0 := snap.comp_analysis[comp0]
	target_face := (orig_face == ca0.default_front_face) ? ca0.default_back_face : ca0.default_front_face
	testing.expect(t, app_execute_command(&app, Cmd_Set_Flat_Face{item_id = FLAT_ITEM_NONE, face_id = target_face}), "set flat face")
	p0_idx = vector_space_find_by_id(&app.vector_space, part0_id)
	testing.expect_value(t, app.vector_space.items[p0_idx].source_face_id, target_face)

	in_esc := UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, key_count = 1}
	in_esc.keys[0] = UI_Key_Event{vk = VK_ESCAPE}
	app_gui_frame(&app, in_esc)
	testing.expect(t, !app.flat_face_select_active, "Escape cancels flat face selection mode")
	p0_idx = vector_space_find_by_id(&app.vector_space, part0_id)
	testing.expect_value(t, app.vector_space.items[p0_idx].source_face_id, orig_face)

	// Re-enter, pick opposite face, Enter completes & keeps target_face
	testing.expect(t, app_execute_command(&app, Cmd_Begin_Flat_Face_Select{}), "re-enter flat face select")
	testing.expect(t, app_execute_command(&app, Cmd_Set_Flat_Face{item_id = FLAT_ITEM_NONE, face_id = target_face}), "set flat face again")
	in_ret := UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, key_count = 1}
	in_ret.keys[0] = UI_Key_Event{vk = VK_RETURN}
	app_gui_frame(&app, in_ret)
	testing.expect(t, !app.flat_face_select_active, "Enter completes flat face selection mode")
	p0_idx = vector_space_find_by_id(&app.vector_space, part0_id)
	testing.expect_value(t, app.vector_space.items[p0_idx].source_face_id, target_face)

	// Clearing selection while active auto-cancels
	testing.expect(t, app_execute_command(&app, Cmd_Begin_Flat_Face_Select{}), "enter before clear")
	testing.expect(t, app.flat_face_select_active, "active before clear")
	testing.expect(t, app_execute_command(&app, Cmd_Clear_Selection{}), "clear selection")
	testing.expect(t, !app.flat_face_select_active, "auto-cancels when no parts selected")
	testing.expect(t, verify_invariants(&app), "invariants valid")
}

@(test)
test_rotate_edge_align_submode :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	defer {
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
	}

	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, "build/out", alloc), "init app")
	defer app_destroy(&app)

	testing.expect(t, app_execute_command(&app, Cmd_Load_Sample{name = "cabinet_v1"}), "load cabinet_v1")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Part{body_id = 0, additive = false}), "select part 0")
	testing.expect(t, app_execute_command(&app, Cmd_Send_Flat{}), "send flat")

	part_id := FLAT_ITEM_NONE
	for &it in app.vector_space.items {
		if it.kind == .Part { part_id = it.id; break }
	}
	testing.expect(t, part_id != FLAT_ITEM_NONE, "part exists")
	testing.expect(t, app_execute_command(&app, Cmd_Select_Flat{flat_id = part_id, additive = false}), "select part")
	pidx := vector_space_find_by_id(&app.vector_space, part_id)
	app.vector_space.items[pidx].pos_mm = {120, 120}
	app.vector_space.items[pidx].rot_deg = 20.0
	vector_space_recompute_ids(&app.vector_space)

	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016})
	vr := app.ui.vector_rect
	vr_center := rect_center(vr)

	// Find a horizontal-at-0-deg edge on the part (currently tilted by 20 deg)
	pidx = vector_space_find_by_id(&app.vector_space, part_id)
	it := &app.vector_space.items[pidx]
	pp := &app.vector_space.proj_pool
	slot := proj_pool_slot(pp, it.proj_id)
	testing.expect(t, slot >= 0, "valid proj slot")
	pb := pp.bboxes[slot]
	base_pos, base_rot := flat_item_world_pose(&app.vector_space, it)
	horiz_mid_px := Vec2{}
	found_h := false
	ls := int(pp.loop_start[slot])
	lp := pp.loops[ls]
	for si in 0 ..< int(lp.seg_count) {
		seg := pp.segs[int(lp.seg_start) + si]
		if Proj_Seg_Kind(seg.kind) != .Line { continue }
		if math.abs(seg.p1.y - seg.p0.y) < 1e-4 && math.abs(seg.p1.x - seg.p0.x) > 5.0 {
			wp0 := flat_map_point_sheet_mm(base_pos, base_rot, pb, seg.p0)
			wp1 := flat_map_point_sheet_mm(base_pos, base_rot, pb, seg.p1)
			horiz_mid_px = vector_mm_to_screen(&app.vector_space, vr, (wp0 + wp1) * 0.5)
			found_h = true
			break
		}
	}
	testing.expect(t, found_h, "found straight edge")

	// Enter R mode
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, key_count = 1, keys = {0 = UI_Key_Event{vk = 'R'}}})
	testing.expect(t, app.vec_transform_active && app.vec_transform_mode == .Rotate, "entered R mode")

	// Hold A over empty space -> no edge highlighted, rotation unchanged (20 deg)
	far_px := Vec2{vr.x0 + 12, vr.y0 + 12}
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = far_px, a_held = true})
	testing.expect(t, app.vec_rot_align.active && !app.vec_rot_align.has_edge, "no edge highlighted in empty space")
	pidx = vector_space_find_by_id(&app.vector_space, part_id)
	testing.expect(t, math.abs(app.vector_space.items[pidx].rot_deg - 20.0) < 1e-6, "rotation unchanged when nothing highlighted")

	// Hover tilted horizontal edge while holding A -> original stays at 20 deg, ghost preview computes -20 deg alignment
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = horiz_mid_px, a_held = true})
	testing.expect(t, app.vec_rot_align.has_edge && app.vec_rot_align.target_horiz, "edge highlighted and aligned horizontally")
	testing.expect(t, math.abs(app.vec_rot_align.delta_deg - (-20.0)) < 1e-6, "preview delta is -20 deg")
	pidx = vector_space_find_by_id(&app.vector_space, part_id)
	testing.expect(t, math.abs(app.vector_space.items[pidx].rot_deg - 20.0) < 1e-6, "original remains unrotated during A preview")

	// Release A (at same mouse pos) -> applies alignment and maintains 0 deg
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = horiz_mid_px, a_held = false})
	testing.expect(t, !app.vec_rot_align.active, "exited A sub-mode on release")
	pidx = vector_space_find_by_id(&app.vector_space, part_id)
	testing.expect(t, math.abs(app.vector_space.items[pidx].rot_deg) < 1e-6, "alignment applied and maintained after releasing A")

	// Confirm R mode
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = horiz_mid_px, mouse_left_dn = true})
	testing.expect(t, !app.vec_transform_active, "confirmed R mode")
	pidx = vector_space_find_by_id(&app.vector_space, part_id)
	testing.expect(t, math.abs(app.vector_space.items[pidx].rot_deg) < 1e-6, "confirmed alignment")

	// Test vertical-closest alignment (75 deg -> 90 deg)
	app.vector_space.items[pidx].rot_deg = 75.0
	vector_space_recompute_ids(&app.vector_space)
	base_pos, base_rot = flat_item_world_pose(&app.vector_space, &app.vector_space.items[pidx])
	edge75_px := Vec2{}
	for si in 0 ..< int(lp.seg_count) {
		seg := pp.segs[int(lp.seg_start) + si]
		if Proj_Seg_Kind(seg.kind) != .Line { continue }
		if math.abs(seg.p1.y - seg.p0.y) < 1e-4 && math.abs(seg.p1.x - seg.p0.x) > 5.0 {
			wp0 := flat_map_point_sheet_mm(base_pos, base_rot, pb, seg.p0)
			wp1 := flat_map_point_sheet_mm(base_pos, base_rot, pb, seg.p1)
			edge75_px = vector_mm_to_screen(&app.vector_space, vr, (wp0 + wp1) * 0.5)
			break
		}
	}
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = vr_center, key_count = 1, keys = {0 = UI_Key_Event{vk = 'R'}}})
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = edge75_px, a_held = true})
	testing.expect(t, app.vec_rot_align.has_edge && !app.vec_rot_align.target_horiz, "75 deg edge aligns vertically")
	testing.expect(t, math.abs(app.vec_rot_align.delta_deg - 15.0) < 1e-6, "preview delta is +15 deg")
	pidx = vector_space_find_by_id(&app.vector_space, part_id)
	testing.expect(t, math.abs(app.vector_space.items[pidx].rot_deg - 75.0) < 1e-6, "original stays at 75 deg during preview")
	app_gui_frame(&app, UI_Input{viewport_w = 1400, viewport_h = 800, dt = 0.016, mouse_pos = edge75_px, a_held = false})
	pidx = vector_space_find_by_id(&app.vector_space, part_id)
	testing.expect(t, math.abs(app.vector_space.items[pidx].rot_deg - 90.0) < 1e-6, "rot_deg snaps to 90 deg on release A")
	app_cancel_vector_transform(&app)
	testing.expect(t, verify_invariants(&app), "invariants valid")
}

@(test)
test_free_orbit_camera :: proc(t: ^testing.T) {
	cam := camera_default()
	// Multi-axis 3-DOF free orbit past +-90 deg pitch + roll
	for _ in 0 ..< 12 {
		camera_free_orbit(&cam, 0.25, 0.35, 0.18)
	}
	testing.expect(t, cam.has_basis, "free orbit uses orthonormal basis")
	r, u, f := camera_basis(cam)
	testing.expect(t, math.abs(length32(r) - 1.0) < 1e-4, "right unit length")
	testing.expect(t, math.abs(length32(u) - 1.0) < 1e-4, "up unit length")
	testing.expect(t, math.abs(length32(f) - 1.0) < 1e-4, "fwd unit length")
	testing.expect(t, math.abs(dot32(r, u)) < 1e-4, "right perp up")
	testing.expect(t, math.abs(dot32(r, f)) < 1e-4, "right perp fwd")
	testing.expect(t, math.abs(dot32(u, f)) < 1e-4, "up perp fwd")

	app: App_State
	testing.expect(t, app_init(&app, true, 0, nil, nil, "build/out", context.allocator), "init app")
	defer app_destroy(&app)
	testing.expect(t, app_execute_command(&app, Cmd_Orbit_Camera{dyaw = 0.2, dpitch = 0.4, droll = 0.3}), "orbit with roll")
	testing.expect(t, app.camera.has_basis, "basis enabled after Cmd_Orbit_Camera")
	testing.expect(t, app_execute_command(&app, Cmd_Set_Camera{yaw_deg = 45, pitch_deg = 30, distance = 200}), "set camera")
	testing.expect(t, !app.camera.has_basis, "Cmd_Set_Camera resets has_basis")
	testing.expect(t, app_execute_command(&app, Cmd_Orbit_Camera{droll = 0.5}), "roll only")
	testing.expect(t, app.camera.has_basis, "basis enabled after roll")
	testing.expect(t, app_execute_command(&app, Cmd_Reset_Camera{}), "reset camera")
	testing.expect(t, !app.camera.has_basis, "Cmd_Reset_Camera resets has_basis")
}
