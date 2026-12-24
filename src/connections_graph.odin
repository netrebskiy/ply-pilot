package main

import "core:mem"
import "core:mem/virtual"
import "core:math"
import "core:slice"

Graph_Node :: struct {
	shape: ^Graph_Shape,
	unit: f64,
	first: int,
	visible: bool,
	drawn_at: Vec2_f64,
	drawn_selection: bool,
	dirty: bool,
	pos,home: Vec2_f64,
	group,color: u32,
	selected,local: bool,
}
Graph_View :: struct {
	arena: virtual.Arena,
	next: ^Graph_View,
	gpu: Scene_Buffer,
	quads: [dynamic]UI_Quad,
	ranges: [dynamic][2]int,
	generation: u64,
	painted_clip: [4]f32,
	painted_scale: f64,
	painted_center: Vec2_f64,
	uploaded,count: int,
	expanded: map[int]bool,
	touched: []bool,
	changed: [dynamic]int,
	pair_visits: int,
	key: u64,
	s: Structure,
	nodes: []Graph_Node,
	marks: [][2]Graph_Mark,
	extent,pan,start,origin: Vec2_f64,
	zoom: f64,
	drag: int, // -1 camera, 0 idle, otherwise node + 1
	hover: int,
	pending_pick: bool,
	rebuilt,visited,bytes: int,
	lanes: [MAX_LANES]virtual.Arena,
	lane_count: int,
	rect: Rect,
	scale: f64,
	center: Vec2_f64,
	clip: [4]f32,
}

graph_free :: proc(app: ^App_State,g: ^Graph_View) {
	for &lane in g.lanes[:g.lane_count] { arena_destroy(&lane) }
	safe_release(&g.gpu.srv)
	safe_release(&g.gpu.buf)
	delete(g.quads)
	delete(g.ranges)
	arena_destroy(&g.arena)
	free(g,app.allocator)
}

graph_prune :: proc(app: ^App_State) {
	if app.studio!=.Arrange { return }
	for id,g in app.graphs {
		found := false
		for &n in app.panels.nodes {
			if !n.alive { continue }
			for tab in n.tabs[:n.tab_count] { if tab.kind==.Connections_Graph && tab.view_id==id { found=true } }
		}
		if !found { graph_free(app,g); delete_key(&app.graphs,id) }
	}
}

graph_destroy :: proc(app: ^App_State) {
	for _,g in app.graphs { graph_free(app,g) }
	delete(app.graphs)
	app.graphs = nil
}

graph_key :: proc(app: ^App_State,key: u32) -> bool {
	if app.studio!=.Arrange || !panel_is_leaf(app.panels,app.panels.focused) { return false }
	n := &app.panels.nodes[app.panels.focused]
	if n.tab_count==0 || n.tabs[n.selected_tab].kind!=.Connections_Graph { return false }
	g := app.graphs[n.tabs[n.selected_tab].view_id]
	if g==nil { return false }
	switch key {
	case VK_ESCAPE:
		if g.drag>0 { g.nodes[g.drag-1].pos = g.origin }
		else if g.drag<0 { g.pan = g.origin }
		else { app_push_command(app,Cmd_Clear_Selection{}) }
		g.drag = 0
	case 'F':
		g.zoom,g.pan,g.drag = 1,{},0
		for &node in g.nodes { node.pos = node.home }
	case: return false
	}
	return true
}

graph_layout :: proc(g: ^Graph_View) {
	s := &g.s
	tmp := context.temp_allocator
	Root :: struct { id,degree: int }
	order := make([]Root,len(s.parts),tmp)
	for p,i in s.parts { order[i] = {i,len(p.incident)} }
	slice.sort_by(order,proc(a,b: Root)->bool { return a.degree>b.degree || a.degree==b.degree && a.id<b.id })
	seen := make([]bool,len(order),tmp)
	queue := make([dynamic]int,tmp)
	cell := Vec2_f64{1,1}
	for n in g.nodes {
		cell.x,cell.y = max(cell.x,n.shape.size.x*n.unit),max(cell.y,n.shape.size.y*n.unit)
	}
	gap := max(cell.x,cell.y)*0.23
	cell += gap
	cols := max(1,int(math.ceil(math.sqrt(f64(len(order))*1.65*cell.y/cell.x))))
	if len(order)>1 { cols = max(2,cols) }
	cols = min(cols,max(1,len(order)))
	rows := (len(order)+cols-1)/cols
	g.extent = Vec2_f64{f64(cols),f64(rows)}*cell
	positions := make([]Vec2_f64,cols*rows,tmp)
	for &p,k in positions { p = (Vec2_f64{f64(k%cols),f64(k/cols)}+0.5)*cell-g.extent*0.5 }
	slice.sort_by(positions,proc(a,b: Vec2_f64)->bool {
		x,y := draw_dot(a,a),draw_dot(b,b)
		return x<y || x==y && (a.y<b.y || a.y==b.y && a.x<b.x)
	})
	for root in order {
		if seen[root.id] { continue }
		start := len(queue)
		append(&queue,root.id)
		seen[root.id] = true
		for k:=start; k<len(queue); k+=1 {
			i := queue[k]
			node := &g.nodes[i]
			node.home = positions[k]
			node.pos = node.home
			for fit in s.parts[i].incident {
				id := structure_other(s,fit,i).owner
				if !seen[id] { seen[id] = true; append(&queue,id) }
			}
		}
	}
}

Graph_Job :: struct {
	g: ^Graph_View,
	vs: ^Vector_Space_State,
	snap: ^Render_Snapshot,
	r: ^Joint_Results,
	key: u64,
}

graph_worker :: proc(data: rawptr) {
	job := cast(^Graph_Job)data
	g,vs,snap,r,key := job.g,job.vs,job.snap,job.r,job.key
	if lane_idx()==0 {
		graph_prepare(g,vs,snap,r,key)
	}
	lane_sync()
	lane := &g.lanes[lane_idx()]
	arena_reset(lane)
	a := arena_allocator(lane)
	pp := &vs.proj_pool
	for i:=lane_idx(); i<len(g.nodes); i+=lane_count() {
		node := &g.nodes[i]
		if node.unit==0 { continue }
		p := g.s.parts[i]
		it := &vs.items[vector_space_find_by_id(vs,p.flat_id)]
		slot := proj_pool_slot(pp,it.proj_id)
		if slot>=0 { node.shape^ = graph_shape(pp,slot,a) }
	}
	lane_sync()
	for i:=lane_idx(); i<len(g.nodes); i+=lane_count() {
		node := &g.nodes[i]
		p := g.s.parts[i]
		it := &vs.items[vector_space_find_by_id(vs,p.flat_id)]
		slot := proj_pool_slot(pp,it.proj_id)
		node.unit = 100/max(0.01,node.shape.size.x,node.shape.size.y)
		for fit in p.incident {
			c := g.s.connections[fit]
			j := &r.items[c.result]
			g.marks[fit][int(p.body==j.slot)] = graph_mark(&snap.model,j,p.body,snap.model.faces[it.source_face_id].body_id,pp.bases[slot],node.shape,a)
		}
	}
	lane_sync()
	if lane_idx()==0 { graph_layout(g) }
}

graph_prepare :: proc(g: ^Graph_View,vs: ^Vector_Space_State,snap: ^Render_Snapshot,r: ^Joint_Results,key: u64) {
	arena_reset(&g.arena)
	a := arena_allocator(&g.arena)
	g.painted_scale = 0
	g.s = structure_build(vs,snap,r,a)
	g.key,g.zoom,g.pan,g.drag,g.hover = key,1,{},0,-1
	g.nodes = make([]Graph_Node,len(g.s.parts),a)
	g.expanded = make(map[int]bool,a)
	g.touched = make([]bool,len(g.s.pairs),a)
	g.changed = make([dynamic]int,0,len(g.s.pairs),a)
	g.marks = make([][2]Graph_Mark,len(g.s.connections),a)
	shapes := make(map[u32]^Graph_Shape,context.temp_allocator)
	inks := [?]u32{0xff51bafa,0xff9adb52,0xfff7af70,0xff9981f4,0xffd693d4,0xffc9cc42,0xff719bfb,0xff83d8db}
	// Prefer unused colors among the inserters feeding each receiver.
	used := make([]u8,len(g.nodes),context.temp_allocator)
	for p,i in g.s.parts {
		it := &vs.items[vector_space_find_by_id(vs,p.flat_id)]
		shape := shapes[it.proj_id]
		first := shape==nil
		if first {
			shape = new(Graph_Shape,a)
			shapes[it.proj_id] = shape
		}
		avoid := u8(0)
		for k in p.incident {
			c := g.s.connections[k]
			if g.s.endpoints[c.a].owner==i { avoid |= used[g.s.endpoints[c.b].owner] }
		}
		idx := i%len(inks)
		for _ in 0..<len(inks) {
			if avoid & (1<<uint(idx))==0 { break }
			idx = (idx+1)%len(inks)
		}
		for k in p.incident {
			c := g.s.connections[k]
			if g.s.endpoints[c.a].owner==i { used[g.s.endpoints[c.b].owner] |= 1<<uint(idx) }
		}
		g.nodes[i] = {unit=f64(int(first)),shape=shape,group=component_key(it),color=inks[idx]}
	}
}

graph_point :: proc(g: ^Graph_View,i: int,p: Vec2_f64) -> Vec2_f64 {
	n := &g.nodes[i]
	return g.center+(n.pos+(p-n.shape.center)*n.unit*Vec2_f64{1,-1})*g.scale
}

graph_line :: proc(dl: ^UI_Draw_List,g: ^Graph_View,a,b: Vec2_f64,col: u32,w: f32) {
	if dl.storage!=&g.quads && (max(a.x,b.x)<f64(g.rect.x0)-f64(w) || min(a.x,b.x)>f64(g.rect.x1)+f64(w) ||
	   max(a.y,b.y)<f64(g.rect.y0)-f64(w) || min(a.y,b.y)>f64(g.rect.y1)+f64(w)) { return }
	ui_push_quad(dl,{rect={f32(a.x),f32(a.y),f32(b.x),f32(b.y)},clip_rect=g.clip,color=col,corner_radius=w*0.5,flags_border=32})
}

graph_path :: proc(g: ^Graph_View,k: int) -> (a,b: Vec2_f64) {
	c := g.s.connections[k]
	src,dst := g.s.endpoints[c.a].owner,g.s.endpoints[c.b].owner
	a = graph_point(g,src,g.marks[k][0].anchor)
	b = graph_point(g,dst,g.marks[k][1].anchor)
	// Approach the closest engaged wall so the arrowhead stays outside the cut.
	for edge in g.marks[k][1].strokes {
		mid := graph_point(g,dst,(edge.a+edge.b)*0.5)
		if draw_dot(mid-a,mid-a)<draw_dot(b-a,b-a) { b=mid }
	}
	return
}

graph_pick :: proc(g: ^Graph_View,mouse: Vec2_f64) -> int {
	for i:=len(g.nodes)-1; i>=0; i-=1 {
		n := &g.nodes[i]
		p := ((mouse-g.center)/g.scale-n.pos)/n.unit*Vec2_f64{1,-1}
		s := n.shape
		if abs(p.x)>s.size.x*0.5 || abs(p.y)>s.size.y*0.5 { continue }
		p += s.center
		for f in s.fill {
			if p.y<f.lo.y || p.y>f.hi.y { continue }
			t := (p.y-f.lo.y)/(f.hi.y-f.lo.y)
			if p.x>=f.left.x+(f.left.y-f.left.x)*t && p.x<=f.right.x+(f.right.y-f.right.x)*t { return i }
		}
	}
	return -1
}

graph_draw :: proc(g: ^Graph_View,overlay: ^UI_Draw_List,mouse: Vec2_f64) {
	g.rebuilt,g.visited,g.bytes = 0,0,0
	g.next,overlay.graphs = overlay.graphs,g
	repack := g.painted_scale!=g.scale || g.painted_clip!=g.clip
	g.painted_scale,g.painted_clip = g.scale,g.clip
	clear(&g.changed)
	for &n,i in g.nodes {
		p := g.center+n.pos*g.scale
		h := n.shape.size*(g.scale*n.unit*0.5)
		visible := p.x+h.x>=f64(g.rect.x0) && p.x-h.x<=f64(g.rect.x1) && p.y+h.y>=f64(g.rect.y0) && p.y-h.y<=f64(g.rect.y1)
		if visible!=n.visible { repack = true }
		if n.drawn_at!=n.pos || n.drawn_selection!=n.selected {
			for fit in g.s.parts[i].incident {
				k := g.s.connections[fit].pair
				if !g.touched[k] { g.touched[k]=true; append(&g.changed,k) }
			}
		}
		n.visible = visible
	}
	clear(&g.ranges)
	list := UI_Draw_List{storage=&g.quads,quads=g.quads[:]}
	dl := &list
	old := g.hover
	best := f64(7)
	g.hover = -1
	if repack {
		g.painted_center = g.center
		clear(&g.changed)
		for _,i in g.s.pairs { append(&g.changed,i) }
	}
	g.pair_visits = len(g.changed)
	for i in g.changed {
		g.touched[i] = false
		pair := g.s.pairs[i]
		x,y := &g.nodes[pair.a],&g.nodes[pair.b]
		dl.count = i
		if x.selected || y.selected {
			g.expanded[i] = true
			ui_push_quad(dl,{})
		} else {
			delete_key(&g.expanded,i)
			graph_line(dl,g,g.painted_center+x.pos*g.scale,g.painted_center+y.pos*g.scale,0x708c8176,1)
		}
		if !repack { append(&g.ranges,[2]int{i,i+1}) }
	}
	for i in g.expanded {
		pair := g.s.pairs[i]
		for k in pair.fits {
			a,b := graph_path(g,k)
			if d := point_to_segment_dist2d(mouse,a,b); d<best { best,g.hover = d,k }
		}
	}
	if old!=g.hover {
		for k in ([2]int{old,g.hover}) {
			if k<0 || k>=len(g.s.connections) { continue }
			c := g.s.connections[k]
			g.nodes[g.s.endpoints[c.a].owner].dirty = true
			g.nodes[g.s.endpoints[c.b].owner].dirty = true
		}
	}
	dl.count = len(g.s.pairs)
	// Keep geometry in the buffer's original screen frame during pan.
	camera := g.center
	g.center = g.painted_center
	for &n,i in g.nodes {
		p := n.pos
		if !n.visible {
			n.drawn_at,n.drawn_selection = p,n.selected
			continue
		}
		if !repack {
			if !n.dirty && n.drawn_at==p && n.drawn_selection==n.selected { continue }
			dl.count = n.first
		}
		g.rebuilt += 1
		g.visited += len(n.shape.edges)
		start := dl.count
		for f in n.shape.fill {
			a,b := graph_point(g,i,f.lo),graph_point(g,i,f.hi)
			ui_push_quad(dl,{rect={f32(a.x),f32(a.y),f32(a.x+(f.right.x-f.left.x)*g.scale*n.unit),f32(b.y)},
				uv_rect={f32(b.x-(f.right.y-f.left.y)*g.scale*n.unit),0,f32(b.x),0},clip_rect=g.clip,
				color=n.selected ? 0xff624432 : 0xff39322c,flags_border=64})
		}
		for e in n.shape.edges {
			sel := n.selected && e.outer
			graph_line(dl,g,graph_point(g,i,e.a),graph_point(g,i,e.b),sel ? 0xffffe6ad : 0xffae9d8d,sel ? 2.2 : 1.1)
		}
		for k in g.s.parts[i].incident {
			c := g.s.connections[k]
			src := g.s.endpoints[c.a].owner
			m := &g.marks[k][int(i!=src)]
			col := c.directed ? g.nodes[src].color : n.color
			if m.filled {
				q: [4]Vec2_f64
				for t,j in m.tab { q[j] = graph_point(g,i,t) }
				ui_push_quad(dl,{rect={f32(q[0].x),f32(q[0].y),f32(q[1].x),f32(q[1].y)},
					uv_rect={f32(q[2].x),f32(q[2].y),f32(q[3].x),f32(q[3].y)},clip_rect=g.clip,color=col,flags_border=128})
			}
			for e in m.strokes { graph_line(dl,g,graph_point(g,i,e.a),graph_point(g,i,e.b),col,k==g.hover ? 4 : 2.5) }
		}
		n.dirty,n.drawn_at,n.drawn_selection = false,p,n.selected
		n.first = start
		if !repack { append(&g.ranges,[2]int{start,dl.count}) }
	}
	if repack { append(&g.ranges,[2]int{0,dl.count}); g.count = dl.count }
	if len(g.ranges)>0 { g.generation += 1 }
	for span in g.ranges { g.bytes += (span[1]-span[0])*size_of(UI_Quad) }
	g.center = camera
	dl = overlay
	for i in g.expanded {
		pair := g.s.pairs[i]
		for k in pair.fits {
			c := g.s.connections[k]
			a,b := graph_path(g,k)
			if draw_len(b-a)<9 { continue }
			d := (b-a)/draw_len(b-a)
			n := Vec2_f64{-d.y,d.x}
			directed := c.directed && len(g.marks[k][0].strokes)>0 && len(g.marks[k][1].strokes)>0
			ink := directed ? g.nodes[g.s.endpoints[c.a].owner].color : u32(0xffac9f93)
			hot := k==g.hover
			fade := g.hover>=0 && !hot
			b -= 3*d
			graph_line(dl,g,a,b,ui_apply_alpha(ink,hot ? 0.05 : fade ? 0.84 : 0.49),hot ? 2 : 1)
			if directed {
				for sign in ([2]f64{-1,1}) {
					graph_line(dl,g,b,b-6*d+sign*3*n,ui_apply_alpha(ink,hot ? 0 : fade ? 0.7 : 0.28),1.5)
				}
			}
		}
	}
}

graph_panel :: proc(app: ^App_State,id: u32,rect: Rect) {
	if rect_width(rect)<2 || rect_height(rect)<2 { return }
	if app.graphs==nil { app.graphs = make(map[u32]^Graph_View,app.allocator) }
	g := app.graphs[id]
	if g==nil {
		g = new(Graph_View,app.allocator)
		if arena_init(&g.arena,mem.Megabyte)!=.None { free(g,app.allocator); return }
		g.quads = make([dynamic]UI_Quad,app.allocator)
		g.ranges = make([dynamic][2]int,app.allocator)
		app.graphs[id] = g
	}
	vs,snap := &app.vector_space,app_get_snapshot(app)
	r := assembly_results(app,snap)
	key := u64(1)
	if snap!=nil { key += snap.generation*17 }
	if r!=nil { key += r==&app.tab_slots ? 3 : 7 }
	selected := make(map[u32]u32,context.temp_allocator)
	for &it in vs.items {
		if it.kind!=.Part || it.ephemeral { continue }
		if it.selected { selected[component_key(&it)] = it.id }
		for v in ([8]u32{it.id,it.proj_id,it.source_body_id,it.source_face_id,it.source_comp_idx,component_key(&it),u32(it.flipped_side),u32(it.missing || it.detached || it.stale)}) {
			key = (key~u64(v))*1099511628211
		}
	}
	if g.key!=key {
		if worker_pool_active_job(&app.pool)!=.None { return }
		for g.lane_count<app.pool.lane_count {
			if arena_init(&g.lanes[g.lane_count],mem.Megabyte)!=.None { return }
			g.lane_count += 1
		}
		job := Graph_Job{g,vs,snap,r,key}
		if !worker_pool_dispatch_and_wait(&app.pool,{kind=.Custom,proc_fn=graph_worker,user_data=&job}) { return }
	}
	if len(g.nodes)==0 { return }
	g.rect,g.clip = rect,{rect.x0,rect.y0,rect.x1,rect.y1}
	input := app.ui.input
	mouse := Vec2_f64(input.mouse_pos)
	inside := rect_contains(rect,input.mouse_pos) && app.palette.kind==.None && !app.ui.drag_tab.active
	base := Vec2_f64{f64(rect.x0+rect.x1),f64(rect.y0+rect.y1)}*0.5
	fit := min(f64(rect_width(rect))/g.extent.x,f64(rect_height(rect))/g.extent.y)
	if inside && input.mouse_wheel!=0 && g.drag==0 {
		z := clamp(g.zoom*math.pow(1.15,f64(input.mouse_wheel)),0.05,5000)
		g.pan = mouse-base-(mouse-base-g.pan)*(z/g.zoom)
		g.zoom = z
	}
	g.scale,g.center = fit*g.zoom,base+g.pan
	if inside && (input.mouse_left_dn || input.mouse_middle_dn) {
		i := input.mouse_middle_dn ? -1 : graph_pick(g,mouse)
		g.start = mouse
		if i<0 {
			g.drag,g.origin = -1,g.pan
		} else {
			g.drag,g.origin = i+1,g.nodes[i].pos
			add := input.shift || input.ctrl
			group := g.nodes[i].group
			if !add { for &n in g.nodes { n.local = false } }
			if add && group in selected {
				// A shared flat remains selected until its final occurrence is removed.
				any := false
				for &n,j in g.nodes {
					if n.group!=group { continue }
					n.local = n.selected != (i==j)
					any = any || n.local
				}
				if !any { app_push_command(app,Cmd_Select_Flat{selected[group],true}) }
			} else {
				g.nodes[i].local,g.pending_pick = true,true
				app_push_command(app,Cmd_Select_Flat{g.s.parts[i].flat_id,add})
			}
		}
	}
	if g.drag!=0 {
		delta := mouse-g.start
		if input.focus_lost { delta = {} }
		if g.drag>0 { g.nodes[g.drag-1].pos = g.origin+delta/g.scale }
		else { g.pan = g.origin+delta; g.center = base+g.pan }
		if input.focus_lost || !input.mouse_left && !input.mouse_middle {
			if g.drag<0 && input.mouse_left_up && draw_len(delta)<3 { app_push_command(app,Cmd_Clear_Selection{}) }
			g.drag = 0
		}
	}
	local := make(map[u32]bool,context.temp_allocator)
	for &n in g.nodes {
		if n.local && n.group in selected { local[n.group] = true }
		else if !g.pending_pick { n.local = false }
	}
	for &n in g.nodes { n.selected = n.group in selected && (n.local || !local[n.group]) }
	graph_draw(g,&app.ui.draw_list,inside ? mouse : Vec2_f64{-1e10,-1e10})
}

