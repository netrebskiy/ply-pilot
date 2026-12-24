package main

import "base:intrinsics"
import "core:fmt"
import "core:mem"
import "core:net"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"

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
	when DEV_RELOAD {
		if dev.paused {
			sync.mutex_unlock(&srv.handoff_mu)
			snapshot_destroy(snap,srv.allocator)
			http_send_response(client,"503 Service Unavailable","application/json","{\"error\":\"reloading\"}")
			return
		}
	}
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

// Fusion sends visible occurrences, without a flag distinguishing a partial export.
FUSION_WHOLE_DESIGN :: -1
FUSION_CHOOSE_TARGET :: -2

fusion_update_target :: proc(base, incoming: ^Render_Snapshot) -> int {
	if base == nil || len(base.model.nodes) < 2 || len(incoming.model.nodes) == 0 { return FUSION_WHOLE_DESIGN }
	old_roots, new_roots := 0, 0
	for n in base.model.nodes {
		if n.parent_node == max(u32) { old_roots += 1 }
	}
	for n in incoming.model.nodes {
		if n.parent_node == max(u32) { new_roots += 1 }
	}
	if new_roots > 1 {
		// A full revision of this design can have fewer top-level parts.
		if base.source_label != incoming.source_label && (new_roots < old_roots || len(incoming.model.nodes) < len(base.model.nodes)) {
			return FUSION_CHOOSE_TARGET
		}
		return FUSION_WHOLE_DESIGN
	}
	first := incoming.model.nodes[0]
	tok := brep_component_token(&incoming.model, int(first.component_idx))
	target := -1
	for n, i in base.model.nodes {
		if tok == "" || brep_component_token(&base.model, int(n.component_idx)) != tok { continue }
		if target >= 0 { return FUSION_CHOOSE_TARGET }
		target = i
	}
	if target == 0 && old_roots == 1 { return FUSION_WHOLE_DESIGN }
	if target < 0 { return FUSION_CHOOSE_TARGET }
	return target
}

app_ingest_snapshot :: proc(app: ^App_State, incoming: ^Render_Snapshot, target: int) -> bool {
	base := app_get_snapshot(app)
	if target == FUSION_CHOOSE_TARGET {
		app.pending_update = incoming
		app.outliner_design_collapsed = false
		app_set_status(app, "Choose the branch to replace in the design tree")
		return true
	}
	if !app.headless { return app_dispatch_async_load_snapshot(app, incoming, target) }
	defer snapshot_destroy(incoming, app.allocator)
	raw := incoming.model.raw
	label := incoming.source_label
	if target >= 0 {
		raw = brep_replace_branch(&base.model, &incoming.model, target)
		label = base.source_label
		if len(raw) == 0 {
			app_set_status(app, "Cannot isolate shared components. Send the full assembly.")
			return false
		}
	}
	app.next_gen += 1
	snap, err := snapshot_create_from_bytes(raw, app.next_gen, label, &app.pool, app.allocator)
	if err != .None { return false }
	is_update := target >= 0 || app_is_same_design_update(base, snap)
	app_publish_snapshot(app, snap, is_update, is_update)
	if !is_update { camera_fit_bbox(&app.camera, snap.fit_bounds, app.ui.design_rect) }
	app_clear_part_selection(app)
	app.hovered_face = max(u32)
	app.hovered_body = max(u32)
	app_set_status(app, "Ingested '%s' (%d parts)", snap.source_label, len(snap.model.bodies))
	return true
}

app_consume_server_ingest :: proc(app: ^App_State) {
	if app.pending_update != nil || app_is_loading(app) || app.flat_job.snap != nil { return }
	if snap, ok := ingest_server_take_pending(&app.server); ok {
		target := fusion_update_target(app_get_snapshot(app), snap)
		if app_ingest_snapshot(app, snap, target) && app.headless && target != FUSION_CHOOSE_TARGET {
			app.command_count += 1
			app_record_undo_after_model_load(app)
		}
	}
}
