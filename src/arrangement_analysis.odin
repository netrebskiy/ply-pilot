package main

import "core:mem/virtual"
import "core:slice"

Analysis_Part :: struct {
	id, name_str_id: u32,
}

Interference_Part :: struct {
	row: Analysis_Part,
	proj_id, sheet_id: u32,
	pos: Vec2_f64,
	angle: f64,
}

Interference_Job :: struct {
	revision: u64,
	pool: Proj_Pool,
	parts: [dynamic]Interference_Part,
	results: [dynamic]Analysis_Part,
}

Arrangement_Analysis :: struct {
	missing_collapsed, labels_collapsed, interference_collapsed: bool,
	checked, pending: bool,
	revision: u64,
	hits: [dynamic]Analysis_Part,
	job: Interference_Job,
}

// Between consecutive crossings the material on each side of the boundary
// is constant. Check both sides so coincident parts count but shared edges
// and a plug that exactly fits a hole do not. Test both operands for enclosure.
interference_boundary :: proc(a,b: []Draw_Curve,box_b: BBox2_f64) -> bool {
	for c in a {
		if !draw_overlaps(draw_bounds(c),box_b) { continue }
		temp := virtual.arena_temp_begin(&lane_ctx().scratch[0])
		defer virtual.arena_temp_end(temp)
		ts := path_splits(c,b)
		for k in 1 ..< len(ts) {
			t := (ts[k-1]+ts[k])*0.5
			p := draw_eval(c,t)
			// Step past the contour query's 1e-6 mm cubic flatness tolerance.
			n := draw_normal(c,t)*2e-6
			for q in ([2]Vec2_f64{p+n,p-n}) {
				if path_inside(b,q) && path_inside(a,q) { return true }
			}
		}
	}
	return false
}

interference_item :: proc(p: Interference_Part) -> Flat_Item {
	return {kind=.Part,parent_id=FLAT_ITEM_NONE,proj_id=p.proj_id,pos_mm=p.pos,rot_deg=p.angle}
}

// Stop at the first interfering neighbor. Dense stacks of identical copies
// need one result per item, never a quadratic list of pairs.
interference_neighbor :: proc(vs: ^Vector_Space_State,parts: []Interference_Part,tree: []Draw_Extent,
                              target: Draw_Extent,a,b: ^[dynamic]Draw_Curve) -> int {
	m := len(tree)/2
	if !draw_overlaps(tree[m].subtree,target.box) { return -1 }
	batch := tree
	if len(tree) > 16 { batch = tree[m:m+1] }
	for &e in batch {
		if e.slot == target.slot || e.box.min.x >= target.box.max.x || e.box.max.x <= target.box.min.x ||
		   e.box.min.y >= target.box.max.y || e.box.max.y <= target.box.min.y { continue }
		if parts[e.slot].sheet_id != parts[target.slot].sheet_id { continue }
		if len(a^) == 0 {
			it := interference_item(parts[target.slot])
			draw_contours(vs,&it,a,true)
			if len(a^) == 0 { return -1 }
		}
		clear(b)
		it := interference_item(parts[e.slot])
		draw_contours(vs,&it,b,true)
		if interference_boundary(a^[:],b^[:],e.box) || interference_boundary(b^[:],a^[:],target.box) { return e.slot }
	}
	if len(tree) > 16 {
		if i := interference_neighbor(vs,parts,tree[:m],target,a,b); i >= 0 { return i }
		return interference_neighbor(vs,parts,tree[m+1:],target,a,b)
	}
	return -1
}

interference_worker :: proc(data: rawptr) {
	if lane_idx() != 0 { return }
	job := cast(^Interference_Job)data
	parts := job.parts[:]
	if len(parts) < 2 { return }
	vs := Vector_Space_State{proj_pool=job.pool}
	tree := make([]Draw_Extent,len(parts),context.temp_allocator)
	rotated := make(map[[2]u64]BBox2_f64,context.temp_allocator)
	for p,i in parts {
		it := interference_item(p)
		box,_ := flat_item_world_bbox_mm(&vs,&it,&rotated)
		tree[i] = {box=box,slot=i}
	}
	draw_extent_order(tree)
	draw_extent_build(tree)
	hit := make([]bool,len(parts),context.temp_allocator)
	a := make([dynamic]Draw_Curve,context.temp_allocator)
	b := make([dynamic]Draw_Curve,context.temp_allocator)
	for &e in tree {
		if hit[e.slot] { continue }
		clear(&a)
		if j := interference_neighbor(&vs,parts,tree,e,&a,&b); j >= 0 { hit[e.slot],hit[j] = true,true }
	}
	job.results = make([dynamic]Analysis_Part,0,slice.count(hit,true),job.parts.allocator)
	for p,i in parts { if hit[i] { append(&job.results,p.row) } }
}

interference_consume :: proc(app: ^App_State) {
	s := &app.analysis
	if !s.pending || worker_pool_active_job(&app.pool) != .None { return }
	delete(s.hits)
	s.hits = s.job.results
	delete(s.job.parts)
	s.revision = s.job.revision
	s.job = {}
	s.pending,s.checked = false,true
	app_set_status(app,"%d interfering parts",len(s.hits))
}

interference_check :: proc(app: ^App_State) -> bool {
	if app_is_loading(app) {
		app_set_status(app,"Wait for the background operation to finish")
		return false
	}
	// Capture committed poses. As with joint detection, edits are held while
	// the worker borrows the immutable projection arrays.
	vs,s := &app.vector_space,&app.analysis
	job := &s.job
	job.revision = vs.revision
	job.pool = vs.proj_pool
	job.parts = make([dynamic]Interference_Part,0,len(vs.items),app.allocator)
	for &it in vs.items {
		if it.kind != .Part || it.ephemeral || it.missing || it.host_sheet_id == FLAT_ITEM_NONE || it.overhang_warn { continue }
		pos,angle := flat_item_world_pose(vs,&it)
		append(&job.parts,Interference_Part{{it.id,it.name_str_id},it.proj_id,it.host_sheet_id,pos,angle})
	}
	if !worker_pool_dispatch(&app.pool,{kind=.Custom,proc_fn=interference_worker,user_data=job}) {
		delete(job.parts)
		job^ = {}
		return false
	}
	s.pending = true
	if app.headless {
		worker_pool_wait_idle(&app.pool)
		interference_consume(app)
	}
	return true
}
