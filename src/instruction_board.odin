package main

import "core:mem"
import d3d11 "vendor:directx/d3d11"

// A frame borrows model data only until submission. A miss is published after
// resolve, so a dropped frame cannot leave a key pointing at stale pixels.
Board_Frame :: struct {
	enabled: bool,
	app: ^App_State,
	requests: []Board_Request,
	jobs: []Board_Job,
	scratch_inside: bool,
	dims: [][3]Vec4,
	poses,effects: map[u32]u64,
	ink: u64,
}

Board_Job :: struct {
	slot: int,
	key: Board_Key,
	tile: View_3D,
}

Board_Key :: struct {
	model,plates,poses,effects,score,markings: u64,
	camera: Orbit_Camera,
	tier: int,
	width,height: int,
	wide,hide: bool,
}

Board_Cell :: struct {
	key: Board_Key,
	used: u64,
}

Board_Atlas :: struct {
	vs: ^d3d11.IVertexShader,
	ps,resolve,erase,dim: ^d3d11.IPixelShader,
	srv,source: ^d3d11.IShaderResourceView,
	rtv: ^d3d11.IRenderTargetView,
	quads,paper: Scene_Buffer,
	surface: ^d3d11.ITexture2D,
	target: ^d3d11.IRenderTargetView,
	cells: []Board_Cell,
	index: map[Board_Key]int,
	frame,editor,score_generation,ink: u64,
	retained,inputs_valid: bool,
	poses,effects: map[u32]u64,
	selection: u64,
}

board_destroy :: proc(a: ^Board_Atlas) {
	safe_release(&a.vs)
	safe_release(&a.ps)
	safe_release(&a.dim)
	safe_release(&a.resolve)
	safe_release(&a.erase)
	safe_release(&a.srv)
	safe_release(&a.source)
	safe_release(&a.rtv)
	safe_release(&a.target)
	safe_release(&a.surface)
	safe_release(&a.paper.srv)
	safe_release(&a.paper.buf)
	safe_release(&a.quads.srv)
	safe_release(&a.quads.buf)
	delete(a.poses)
	delete(a.effects)
	delete(a.cells)
	delete(a.index)
	a^ = {}
}

// 48 MiB, with independent replacement for coverage and refinement.
board_range :: proc(tier: int) -> (int,int) {
	if tier == 64 { return 1,1025 }
	if tier == 128 { return 1065,1321 }
	if tier == 256 { return 1025,1057 }
	return 1057,1065
}

board_region :: proc(slot: int,key: Board_Key) -> Rect {
	start,_ := board_range(key.tier)
	n := slot-start
	x,y := 0,0
	if key.tier > 64 { x = 2048 }
	if key.tier == 512 { y = 1024 }
	if key.tier == 128 { x,y = 0,2048 }
	w := key.tier
	columns := (key.tier == 128 ? 4096 : 2048)/w
	x += n%columns*w
	y += n/columns*w
	h := key.wide ? (w*84+90)/180 : w
	if key.width > 0 { w,h = key.width,key.height }
	return {f32(x),f32(y),f32(x+w),f32(y+h)}
}

board_vertex_shader :: proc(r: ^D3D11_Renderer) -> bool {
	vs :: #load("../.build/shaders/board_vs.cso")
	return r.atlas.vs != nil || r.device->CreateVertexShader(raw_data(vs),len(vs),nil,&r.atlas.vs) >= 0
}

board_init :: proc(r: ^D3D11_Renderer) -> bool {
	a := &r.atlas
	if a.source == nil && r.device->CreateShaderResourceView(r.msaa_color_tex,nil,&a.source) < 0 { return false }
	if a.srv != nil { return true }
	ok := false
	defer if !ok { board_destroy(a) }
	ps :: #load("../.build/shaders/board_ps.cso")
	erase :: #load("../.build/shaders/board_erase.cso")
	resolve :: #load("../.build/shaders/board_resolve.cso")
	if !board_vertex_shader(r) ||
	   r.device->CreatePixelShader(raw_data(ps),len(ps),nil,&a.ps) < 0 ||
	   r.device->CreatePixelShader(raw_data(erase),len(erase),nil,&a.erase) < 0 ||
	   r.device->CreatePixelShader(raw_data(resolve),len(resolve),nil,&a.resolve) < 0 { return false }
	desc := d3d11.TEXTURE2D_DESC{Width=4096,Height=3072,MipLevels=1,ArraySize=1,Format=.R8G8B8A8_UNORM,
	                             SampleDesc={Count=1},Usage=.DEFAULT,BindFlags={.RENDER_TARGET,.SHADER_RESOURCE}}
	tex: ^d3d11.ITexture2D
	if r.device->CreateTexture2D(&desc,nil,&tex) < 0 { return false }
	defer tex->Release()
	if r.device->CreateRenderTargetView(tex,nil,&a.rtv) < 0 || r.device->CreateShaderResourceView(tex,nil,&a.srv) < 0 { return false }
	a.cells = make([]Board_Cell,1321)
	a.index = make(map[Board_Key]int)
	ok = true
	return true
}

board_render :: proc(r: ^D3D11_Renderer,p: ^Render_Scene_Params,b: ^Board_Job) {
	a := &r.atlas
	dst := board_region(b.slot,b.key)
	// Use a region the paper pass will overwrite. This keeps the editor
	// untouched during refinement. render_tiles resets just this depth rect.
	src := b.tile.rect
	scratch := d3d11.VIEWPORT{TopLeftX=src.x0,TopLeftY=src.y0,Width=rect_width(src),Height=rect_height(src),MaxDepth=1}
	r.ctx->RSSetViewports(1,&scratch)
	r.ctx->RSSetState(nil)
	r.ctx->OMSetDepthStencilState(r.ds_ui,0)
	r.ctx->OMSetBlendState(r.bs_opaque,nil,0xffffffff)
	r.ctx->IASetInputLayout(nil)
	r.ctx->IASetPrimitiveTopology(.TRIANGLELIST)
	r.ctx->VSSetShader(r.ssao_vs,nil,0)
	r.ctx->PSSetShader(a.erase,nil,0)
	r.ctx->Draw(3,0)
	// Camera and visibility changes can use the model vertices directly.
	// Any per-body style, patch or motion still requires the pose buffer.
	tile := b.tile
	identity := len(tile.poses)>0 && tile.content==nil && len(tile.effects.ropes)==0 && !tile.effects.xray
	if identity {
		for pose in tile.poses {
			if pose != (Instr_Pose_GPU{rotation={0,0,0,1}}) { identity = false; break }
		}
	}
	if identity { tile.poses = nil }
	render_tiles(r,p,([]View_3D{tile}),tile.rect,identity)
	r.ctx->OMSetRenderTargets(1,&a.rtv,nil)
	board_resolve(r,dst,src)
	r.ctx->OMSetRenderTargets(1,&r.msaa_rtv,r.msaa_dsv)
	r.ctx->PSSetConstantBuffers(0,1,&r.scene_cb)

	delete_key(&a.index,a.cells[b.slot].key)
	a.cells[b.slot] = {b.key,a.frame}
	a.index[b.key] = b.slot
}

board_clip_space :: proc(c,area: Rect) -> Vec4 {
	return {2*(c.x0-area.x0)/rect_width(area)-1,1-2*(c.y0-area.y0)/rect_height(area),
	        2*(c.x1-area.x0)/rect_width(area)-1,1-2*(c.y1-area.y0)/rect_height(area)}
}

// Keep local coordinates relative to the full tile when the canvas clips a rounded inset.
// Positive opacity blends toward paper, negative toward the studio background.
board_dim_quad :: proc(canvas,dst,clip: Rect,page: u32,radius: f32 = 0) -> [3]Vec4 {
	center := rect_center(dst)
	alpha := f32(1-CANVAS_EDIT_ALPHA)
	return {
		board_clip_space(clip,canvas),
		{clip.x0-center.x,clip.y0-center.y,clip.x1-center.x,clip.y1-center.y},
		{0.5*rect_width(dst),0.5*rect_height(dst),radius,page == 0 ? -alpha : alpha},
	}
}

board_dim :: proc(r: ^D3D11_Renderer,canvas: Rect,dims: [][3]Vec4) {
	a := &r.atlas
	ps :: #load("../.build/shaders/board_dim.cso")
	if !board_vertex_shader(r) { return }
	if a.dim == nil && r.device->CreatePixelShader(raw_data(ps),len(ps),nil,&a.dim) < 0 { return }
	board_batch(r,canvas,dims,a.dim)
}

board_draw :: proc(r: ^D3D11_Renderer,tiles: []View_3D,canvas: Rect,paper: []Rect = nil) {
	a := &r.atlas
	quads := make([][3]Vec4,len(tiles)+len(paper),context.temp_allocator)
	for c,i in paper { quads[i][0] = board_clip_space(c,canvas) }
	n := len(paper)
	for tile in tiles {
		if tile.image < 1 { continue }
		dst := tile.rect
		c := rect_intersect(dst,canvas)
		src := board_region(tile.image,a.cells[tile.image].key)
		dx,dy := rect_width(src)/rect_width(dst),rect_height(src)/rect_height(dst)
		quads[n] = {
			board_clip_space(c,canvas),
			{src.x0+(c.x0-dst.x0)*dx,src.y0+(c.y0-dst.y0)*dy,src.x1+(c.x1-dst.x1)*dx,src.y1+(c.y1-dst.y1)*dy},
			{src.x0,src.y0,src.x1-1,src.y1-1},
		}
		n += 1
	}
	if n > 0 { board_batch(r,canvas,quads[:n],len(paper)>0 ? r.paper_ps : a.ps) }
}

board_batch :: proc(r: ^D3D11_Renderer,canvas: Rect,quads: [][3]Vec4,ps: ^d3d11.IPixelShader) {
	a := &r.atlas
	srv := render_scene_buffer(r,ps == r.paper_ps ? &a.paper : &a.quads,quads)
	if srv == nil { return }
	vp := d3d11.VIEWPORT{TopLeftX=canvas.x0,TopLeftY=canvas.y0,Width=rect_width(canvas),Height=rect_height(canvas),MaxDepth=1}
	r.ctx->RSSetViewports(1,&vp)
	r.ctx->RSSetState(nil)
	r.ctx->OMSetDepthStencilState(r.ds_ui,0)
	r.ctx->OMSetBlendState(ps == r.paper_ps ? r.bs_opaque : r.bs_ui_alpha,nil,0xffffffff)
	r.ctx->IASetInputLayout(nil)
	r.ctx->IASetPrimitiveTopology(.TRIANGLESTRIP)
	r.ctx->VSSetShader(a.vs,nil,0)
	r.ctx->PSSetShader(ps,nil,0)
	r.ctx->VSSetShaderResources(0,1,&srv)
	r.ctx->PSSetSamplers(0,1,&r.font_samp)
	r.ctx->PSSetShaderResources(1,1,&a.srv)
	r.ctx->DrawInstanced(4,u32(len(quads)),0,0)
	empty: ^d3d11.IShaderResourceView
	r.ctx->PSSetShaderResources(1,1,&empty)
	r.ctx->VSSetShaderResources(0,1,&empty)
}

// Hash sparse authored records after commands, independent of the
// number of placements sharing them. Storage addresses and view IDs are
// deliberately absent from the image identity.
board_inputs :: proc(app: ^App_State,p: ^Render_Scene_Params) {
	b := &p.board
	a := &app.renderer.atlas
	if a.score_generation != p.score_generation {
		a.score_generation = p.score_generation
		g := p.score_gpu
		h := hash_bytes_simd(mem.slice_to_bytes(p.score_vertices))
		h = hash_bytes_simd(mem.slice_to_bytes(g.replaced),h)
		h = hash_bytes_simd(mem.slice_to_bytes(g.parts),h)
		h = hash_bytes_simd(mem.slice_to_bytes(g.links),h)
		a.ink = hash_bytes_simd(mem.slice_to_bytes(g.curves),h)
	}
	b.ink = hash_bytes_simd(mem.slice_to_bytes(p.score_swaps),a.ink)
}

// Editor-only navigation shares the sparse pose keys without allocating
// the Canvas texture or preparing any published images.
board_pose_inputs :: proc(app: ^App_State,p: ^Render_Scene_Params) {
	s,b := &app.instr,&p.board
	a := &app.renderer.atlas
	if a.poses == nil {
		a.poses = make(map[u32]u64,app.allocator)
		a.effects = make(map[u32]u64,app.allocator)
	}
	if a.inputs_valid && app.renderer.uploaded_gen == p.curr_snap.generation {
		b.poses,b.effects = a.poses,a.effects
		return
	}
	a.inputs_valid = true
	a.selection = hash_bytes_simd(mem.slice_to_bytes(app.selected_parts))
	clear(&a.poses)
	clear(&a.effects)
	defer { b.poses,b.effects = a.poses,a.effects }
	// Hash the effective set, so an owner edit compensated by a child's
	// explicit old value leaves that child's key unchanged.
	contribution :: proc(saved: Instr_Override) -> u64 {
		if instr_empty_override(saved) { return 0 }
		o := saved
		o.view = 0
		return hash_bytes_simd(mem.slice_to_bytes(([]Instr_Override{o})))
	}
	for saved in s.overrides {
		h := contribution(saved)
		if parent,shared := s.owners[saved.view]; shared {
			base,_ := instr_override(s,parent,saved.key)
			h ~= contribution(base)
		}
		a.poses[saved.view] ~= h
	}
	for child,parent in s.owners { a.poses[child] ~= a.poses[parent] }
	for saved in s.details {
		if saved.kind == .Used || saved.kind == .Engraving { continue }
		d := saved
		d.view = 0
		h := a.effects[saved.view]
		if d.kind == .Rope {
			h = hash_bytes_simd(mem.slice_to_bytes(rope_path(s,d)),h)
			d.key = 0
		}
		a.effects[saved.view] = hash_bytes_simd(mem.slice_to_bytes(([]Instr_Detail{d})),h)
	}
}

board_preview :: proc(app: ^App_State) -> bool {
	s := &app.instr
	if s.edit.bodies != nil || s.edit.rope { return true }
	if s.editing_color { return s.color_action != .Property || s.property.key not_in VIEW_PROPERTIES }
	if s.property.key in VIEW_PROPERTIES && (app.inspector_edit.field == .Entity_Property || app.inspector_edit.scrub_field == .Entity_Property) {
		return false
	}
	return app.inspector_edit.field != .None || app.inspector_edit.scrub_field != .None
}

board_key :: proc(s: ^Instr_State,p: ^Render_Scene_Params,v: Instr_View) -> Board_Key {
	return {model=p.curr_snap.generation,plates=p.plate_key,poses=p.board.poses[v.id],
	        effects=p.board.effects[v.id],camera=instr_viewport_camera(v,{}),wide=v.square==0,
	        score=p.board.ink,markings=u64(p.score_fill_count),hide=p.hide_markings}
}

BOARD_NATIVE :: -1

Board_Request :: struct {
	key: Board_Key,
	index: int,
}

board_victim :: proc(a: ^Board_Atlas,tier: int) -> int {
	lo,hi := board_range(tier)
	slot := 0
	for i in lo..<hi {
		if a.cells[i].used < a.frame && (slot == 0 || a.cells[i].used < a.cells[slot].used) { slot = i }
	}
	return slot
}

// Pin every visible hit before selecting victims. Jobs borrow the current
// frame only. A zoom reversal or edit discards any remaining demand.
board_schedule :: proc(app: ^App_State,p: ^Render_Scene_Params,requests: []Board_Request) {
	a,b := &app.renderer.atlas,&p.board
	a.frame += 1
	b.app,b.requests = app,requests
	best,priority := -1,0
	for req,i in requests {
		k := req.key
		if k.tier <= 0 { continue }
		t := &p.tiles[i]
		if slot := a.index[k]; slot != 0 {
			t.image = slot
			a.cells[slot].used = a.frame
			continue
		}
		// A close-up without a slot draws at native resolution this frame.
		// At overview scale keep existing coverage while filling misses.
		if k.tier <= 128 {
			t.image = -1
			if k.tier == 128 {
				small := k
				small.tier = 64
				if slot := a.index[small]; slot != 0 {
					t.image = slot
					a.cells[slot].used = a.frame
				}
			}
		}
		rank := t.image < 0 ? 4 : 1
		if req.index == app.instr.active { rank += 1 }
		if rank > priority { best,priority = i,rank }
	}
	if best < 0 { return }
	start := timer_start()
	jobs := make([]Board_Job,4,context.temp_allocator)
	b.scratch_inside = true
	for n in 0..<len(requests) {
		j := (best+n)%len(requests)
		req := requests[j]
		k := req.key
		if k.tier <= 0 { continue }
		if id := p.tiles[j].image; id > 0 {
			if id == a.index[k] { continue }
			pending := false
			for job in b.jobs { if job.slot == id { pending = true; break } }
			if pending { continue }
		}
		slot := board_victim(a,k.tier)
		if slot == 0 && k.tier == 128 && p.tiles[j].image < 0 {
			k.tier = 64
			slot = board_victim(a,k.tier)
		}
		if slot == 0 { continue }
		a.cells[slot].used = a.frame
		dst := board_region(slot,k)
		x,y := f32(0),f32(0)
		if rect_width(p.canvas) >= rect_width(dst) && rect_height(p.canvas) >= rect_height(dst) {
			x,y = f32(int(p.canvas.x0)),f32(int(p.canvas.y0))
		}
		area := Rect{x,y,x+rect_width(dst),y+rect_height(dst)}
		b.scratch_inside = b.scratch_inside && rect_intersect(area,p.canvas) == area
		tile := instr_tile(app,req.index,area)
		tile.cam = k.camera
		jobs[len(b.jobs)] = {slot,k,tile}
		b.jobs = jobs[:len(b.jobs)+1]
		for other,i in requests {
			if other.key == req.key { p.tiles[i].image = slot }
		}
		app.needs_redraw = true
		if len(b.jobs) == len(jobs) || timer_elapsed_ms(start) >= 1.6 { return }
	}
}

// Overview cells are shareable across zoom levels. Larger images must
// match the exact screen footprint, including independently rounded axes.
board_size :: proc(k: ^Board_Key,r: ^D3D11_Renderer,area: Rect) {
	w,h := int(rect_width(area)),int(rect_height(area))
	k.tier = 64
	if max(w,h) <= 64 { return }
	if max(w,h)<=128 && min(r.width,r.height)>=128 { k.tier = 128; return }
	k.width,k.height = w,h
	k.tier = max(w,h) <= 256 ? 256 : 512
	if max(w,h)>512 || w>int(r.width) || h>int(r.height) { k.tier = BOARD_NATIVE }
}

// Only expand native views after the retained MSAA scene misses. No
// model or temporary pose slices survive submission.
board_native :: proc(p: ^Render_Scene_Params) {
	for req,i in p.board.requests {
		if req.key.tier == 0 || p.tiles[i].image != 0 { continue }
		t := &p.tiles[i]
		frame := t.frame
		t^ = instr_tile(p.board.app,req.index,t.rect)
		t.cam,t.frame = req.key.camera,frame
	}
}

board_resolve :: proc(r: ^D3D11_Renderer,dst,src: Rect) {
	a := &r.atlas
	vp := d3d11.VIEWPORT{TopLeftX=dst.x0,TopLeftY=dst.y0,Width=rect_width(dst),Height=rect_height(dst),MaxDepth=1}
	r.ctx->RSSetViewports(1,&vp)
	mapped: d3d11.MAPPED_SUBRESOURCE
	if r.ctx->Map(r.ssao_cb,0,.WRITE_DISCARD,{},&mapped) < 0 { r.rebuild_pending = true; return }
	(cast(^Vec4)mapped.pData)^ = {dst.x0-src.x0,dst.y0-src.y0,0,0}
	r.ctx->Unmap(r.ssao_cb,0)
	r.ctx->PSSetConstantBuffers(0,1,&r.ssao_cb)
	r.ctx->RSSetState(nil)
	r.ctx->OMSetDepthStencilState(r.ds_ui,0)
	r.ctx->OMSetBlendState(r.bs_opaque,nil,0xffffffff)
	r.ctx->IASetInputLayout(nil)
	r.ctx->IASetPrimitiveTopology(.TRIANGLELIST)
	r.ctx->VSSetShader(r.ssao_vs,nil,0)
	r.ctx->PSSetShader(a.resolve,nil,0)
	r.ctx->PSSetShaderResources(2,1,&a.source)
	r.ctx->Draw(3,0)
	empty: ^d3d11.IShaderResourceView
	r.ctx->PSSetShaderResources(2,1,&empty)
}

board_surface :: proc(r: ^D3D11_Renderer) -> bool {
	a := &r.atlas
	if a.target != nil { return true }
	desc := d3d11.TEXTURE2D_DESC{Width=r.width,Height=r.height,MipLevels=1,ArraySize=1,Format=.R8G8B8A8_UNORM,
	                             SampleDesc={Count=1},Usage=.DEFAULT,BindFlags={.RENDER_TARGET}}
	if r.device->CreateTexture2D(&desc,nil,&a.surface) < 0 { return false }
	if r.device->CreateRenderTargetView(a.surface,nil,&a.target) < 0 {
		safe_release(&a.surface)
		return false
	}
	return true
}
