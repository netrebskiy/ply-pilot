package main

import "base:intrinsics"
import "core:math"
import "core:slice"

// Grid coordinates stay below 2^39 so even the cubic products in a
// rational line intersection fit in a signed 128-bit accumulator.
Clip_Point :: [2]i64
Clip_Edge :: struct { a,b: Clip_Point, set: int }
Clip_Op :: enum { Union, Difference, Intersection, Xor }
Clip_Fill :: enum { NonZero, EvenOdd, Positive, Negative }
Clip_Frame :: struct { center: Vec2_f64, scale: f64 }

clip_cross :: proc(a,b: Clip_Point) -> i128 { return i128(a.x)*i128(b.y)-i128(a.y)*i128(b.x) }
clip_before :: proc(a,b: Clip_Point) -> bool { return a.y < b.y || a.y == b.y && a.x < b.x }
clip_stop :: proc(cancel: ^bool) -> bool { return cancel != nil && intrinsics.atomic_load_explicit(cancel,.Relaxed) }

clip_point :: proc(f: Clip_Frame,p: Vec2_f64) -> Clip_Point {
	q := (p-f.center)*f.scale
	return {i64(math.round(q.x)),i64(math.round(q.y))}
}

clip_world :: proc(f: Clip_Frame,p: Clip_Point) -> Vec2_f64 {
	return f.center+Vec2_f64{f64(p.x),f64(p.y)}/f.scale
}

clip_hit :: proc(a,b: Clip_Edge,sa,sb: ^[dynamic]Clip_Point) {
	u,v,q := a.b-a.a,b.b-b.a,b.a-a.a
	d,t,s := clip_cross(u,v),clip_cross(q,v),clip_cross(q,u)
	if d == 0 {
		if s != 0 { return }
		for p in ([2]Clip_Point{b.a,b.b}) {
			if clip_before(a.a,p) != clip_before(a.b,p) && p != a.a && p != a.b { append(sa,p) }
		}
		for p in ([2]Clip_Point{a.a,a.b}) {
			if clip_before(b.a,p) != clip_before(b.b,p) && p != b.a && p != b.b { append(sb,p) }
		}
		return
	}
	if d < 0 { d,t,s = -d,-t,-s }
	if t < 0 || s < 0 || t > d || s > d { return }
	if (t == 0 || t == d) && (s == 0 || s == d) { return }
	p: Clip_Point
	for &x,i in p {
		n := i128(a.a[i])*d+i128(u[i])*t
		x = i64((n+(n < 0 ? -d/2 : d/2))/d)
	}
	if p != a.a && p != a.b { append(sa,p) }
	if p != b.a && p != b.b { append(sb,p) }
}

// The active list contains all edges crossing the current scanline,
// including horizontals until every event at that height has been seen.
clip_split :: proc(edges: []Clip_Edge,cancel: ^bool) -> []Clip_Edge {
	Event :: struct { low,high,left,right: i64, id: int }
	order := make([]Event,len(edges),context.temp_allocator)
	cuts := make([][dynamic]Clip_Point,len(edges),context.temp_allocator)
	for e,i in edges {
		order[i] = {min(e.a.y,e.b.y),max(e.a.y,e.b.y),min(e.a.x,e.b.x),max(e.a.x,e.b.x),i}
		cuts[i].allocator = context.temp_allocator
	}
	slice.sort_by(order,proc(a,b: Event) -> bool { return a.low < b.low || a.low == b.low && a.left < b.left })
	active := make([dynamic]Event,context.temp_allocator)
	for e,i in order {
		if i%64 == 0 && clip_stop(cancel) { return nil }
		n := 0
		for f in active {
			if f.high < e.low { continue }
			active[n] = f
			n += 1
			if f.right < e.left || f.left > e.right { continue }
			clip_hit(edges[e.id],edges[f.id],&cuts[e.id],&cuts[f.id])
		}
		resize(&active,n)
		append(&active,e)
	}
	out := make([dynamic]Clip_Edge,0,len(edges),context.temp_allocator)
	for e,i in edges {
		ts := cuts[i][:]
		if len(ts) > 1 {
			slice.sort_by(ts,clip_before)
			if clip_before(e.b,e.a) { slice.reverse(ts) }
		}
		a := e.a
		for p in ts {
			if p != a { append(&out,Clip_Edge{a,p,e.set}); a = p }
		}
		if a != e.b { append(&out,Clip_Edge{a,e.b,e.set}) }
	}
	return out[:]
}

// Near-coincident crossings can migrate a grid unit per split along
// overlapping spans. Collapse only the resulting microscopic edges and
// move every incident edge to the same canonical endpoint.
clip_snap :: proc(edges: []Clip_Edge,threshold: i64) -> []Clip_Edge {
	parent := make(map[Clip_Point]Clip_Point,context.temp_allocator)
	root :: proc(m: map[Clip_Point]Clip_Point,p: Clip_Point)->Clip_Point {
		q := p
		for {
			next,ok := m[q]
			if !ok { return q }
			q = next
		}
	}
	for e in edges {
		if math.abs(e.a.x-e.b.x)>threshold || math.abs(e.a.y-e.b.y)>threshold { continue }
		a,b := root(parent,e.a),root(parent,e.b)
		if a==b { continue }
		if clip_before(a,b) { parent[b]=a } else { parent[a]=b }
	}
	if len(parent)==0 { return edges }
	n := 0
	for e in edges {
		a,b := root(parent,e.a),root(parent,e.b)
		if a!=b { edges[n]= {a,b,e.set}; n+=1 }
	}
	return edges[:n]
}

clip_inside :: proc(w: int,rule: Clip_Fill) -> bool {
	switch rule {
	case .NonZero: return w != 0
	case .EvenOdd: return w%2 != 0
	case .Positive: return w > 0
	case .Negative: return w < 0
	}
	return false
}

clip_keep :: proc(w: [2]int,op: Clip_Op,rule: Clip_Fill) -> bool {
	a,b := clip_inside(w.x,rule),clip_inside(w.y,rule)
	switch op {
	case .Union: return a || b
	case .Difference: return a && !b
	case .Intersection: return a && b
	case .Xor: return a != b
	}
	return false
}

// At each non-horizontal edge midpoint, count crossings strictly to its
// right and coincident crossings separately. This gives the two one-sided
// winding numbers exactly, without any epsilon probe. Rotate by 90 degrees
// for horizontal boundaries, using the same half-open crossing rule.
clip_boolean :: proc(input: []Clip_Edge,op: Clip_Op,rule: Clip_Fill,cancel: ^bool = nil,buried: []Clip_Edge = nil,failed: ^bool = nil) -> []Clip_Edge {
	edges := clip_split(input,cancel)
	for iteration:=0; len(edges)>0 && (iteration>0 || len(edges)>len(input)); iteration+=1 {
		// Every productive pass adds at least one new grid vertex.
		// Do not publish a partially noded graph on pathological input.
		if iteration>=12 {
			if failed!=nil { failed^ = true }
			return nil
		}
		if iteration>=2 { edges=clip_snap(edges,iteration<5 ? 2 : 12) }
		if clip_stop(cancel) { return nil }
		refined := clip_split(edges,cancel)
		if len(refined) == len(edges) { break }
		edges = refined
	}
	if len(edges) == 0 { return nil }
	// Buried edges still carry winding, but no part of them can be
	// emitted. They never need intersection events or midpoint tests.
	candidates := len(edges)
	if len(buried)>0 {
		all := make([]Clip_Edge,candidates+len(buried),context.temp_allocator)
		copy(all,edges)
		copy(all[candidates:],buried)
		edges = all
	}
	out := make([dynamic]Clip_Edge,0,candidates,context.temp_allocator)
	seen := make(map[[2]Clip_Point]bool,candidates,context.temp_allocator)
	for pass in 0 ..< 2 {
		lo,hi := max(i64),min(i64)
		count := 0
		for &e,i in edges {
			if pass == 1 { e.a,e.b = {-e.a.y,e.a.x},{-e.b.y,e.b.x} }
			lo,hi = min(lo,e.a.y,e.b.y),max(hi,e.a.y,e.b.y)
			if pass == 0 && i<candidates && e.a.y == e.b.y { count += 1 }
		}
		nb := clamp(int(math.sqrt(f64(len(edges))))*3,8,1024)
		scale := f64(nb-1)/f64(max(hi-lo,1))
		// Count complete band ranges with a difference array. One flat
		// index buffer avoids growing hundreds of lists for wide strokes.
		offsets := make([]int,nb+1,context.temp_allocator)
		for e in edges {
			if e.a.y == e.b.y { continue }
			offsets[int(f64(min(e.a.y,e.b.y)-lo)*scale)]+=1
			offsets[int(f64(max(e.a.y,e.b.y)-lo)*scale)+1]-=1
		}
		total,active := 0,0
		for &n in offsets {
			active+=n
			total+=active
			n=total
		}
		ids := make([]int,total,context.temp_allocator)
		for e,i in edges {
			if e.a.y == e.b.y { continue }
			l,h := int(f64(min(e.a.y,e.b.y)-lo)*scale),int(f64(max(e.a.y,e.b.y)-lo)*scale)
			for k in l ..= h { offsets[k]-=1; ids[offsets[k]]=i }
		}
		for e,i in edges[:candidates] {
			if i%64 == 0 && clip_stop(cancel) { return nil }
			if e.a.y == e.b.y || pass == 1 && e.a.x != e.b.x { continue }
			m := e.a+e.b
			w,delta: [2]int
			band := int(f64(m.y-2*lo)*0.5*scale)
			for j in ids[offsets[band]:offsets[band+1]] {
				f := edges[j]
				if (2*f.a.y > m.y) == (2*f.b.y > m.y) || 2*max(f.a.x,f.b.x) < m.x { continue }
				sign := f.b.y > f.a.y ? 1 : -1
				if 2*min(f.a.x,f.b.x)>m.x { w[f.set]+=sign; continue }
				cross := clip_cross(f.b-f.a,m-2*f.a)
				if cross == 0 { delta[f.set] += sign }
				else if (cross > 0) == (sign > 0) { w[f.set] += sign }
			}
			right,left := clip_keep(w,op,rule),clip_keep(w+delta,op,rule)
			if left == right { continue }
			a,b := e.a,e.b
			if (b.y > a.y) != left { a,b = b,a }
			if pass == 1 { a,b = {a.y,-a.x},{b.y,-b.x} }
			if !seen[{a,b}] { seen[{a,b}] = true; append(&out,Clip_Edge{a,b,0}) }
		}
		if count == 0 { break }
	}
	return out[:]
}

clip_frame :: proc(src: []Draw_Curve,r: f64) -> Clip_Frame {
	b: BBox2_f64
	init := false
	for c in src {
		box := draw_bounds(c)
		bbox2_expand_point(&b,box.min,&init)
		bbox2_expand_point(&b,box.max,&init)
	}
	return {(b.min+b.max)*0.5,min(1e6,5e11/(max(b.max.x-b.min.x,b.max.y-b.min.y)+16*r))}
}

// Only repair mutually nearest loose ends. Never fuse two intact loops
// that happen to approach one another more closely than the gap tolerance.
clip_close_gaps :: proc(src: []Draw_Curve) {
	Gap :: 0.00501
	links,_ := draw_links(src)
	heads := make(map[Clip_Point]int,context.temp_allocator)
	next := make([]int,len(links),context.temp_allocator)
	best := make([]f64,len(links),context.temp_allocator)
	mate := make([]int,len(links),context.temp_allocator)
	for link,i in links {
		if link >= 0 || src[i/2].kind == .Circle { continue }
		p := draw_points(src[i/2])[i%2]
		key := Clip_Point{i64(math.floor(p.x/Gap)),i64(math.floor(p.y/Gap))}
		best[i] = Gap
		for x in -1 ..= 1 {
			for y in -1 ..= 1 {
				for j := heads[key+{i64(x),i64(y)}]; j>0; j=next[j-1] {
					k := j-1
					if k/2 == i/2 { continue }
					d := draw_len(p-draw_points(src[k/2])[k%2])
					if d < best[i] { best[i],mate[i] = d,k+1 }
					if d < best[k] { best[k],mate[k] = d,i+1 }
				}
			}
		}
		next[i],heads[key] = heads[key],i+1
	}
	for m,i in mate {
		j := m-1
		if j <= i || mate[j] != i+1 { continue }
		p := (draw_points(src[i/2])[i%2]+draw_points(src[j/2])[j%2])*0.5
		for k in ([2]int{i,j}) {
			c := &src[k/2]
			if k%2 == 0 { c.a = p } else { c.b = p }
		}
	}
}

clip_flat :: proc(run: []Draw_Curve,tol: f64,pts: ^[dynamic]Vec2_f64) {
	clear(pts)
	append(pts,run[0].a)
	for c in run {
		switch c.kind {
		case .Line: append(pts,c.b)
		case .Cubic: cubic_bezier_flatten(c.a,c.u,c.v,c.b,tol,pts)
		case .Arc,.Circle:
			delta := 2*math.acos(clamp(1-tol/draw_len(c.a-c.u),-1.0,1.0))
			n := clamp(int(math.ceil(math.abs(c.v.x)/max(delta,1e-6))),c.kind == .Circle ? 8 : 2,65536)
			for i in 1 ..= n { append(pts,i == n ? c.b : draw_eval(c,f64(i)/f64(n))) }
		}
	}
}

clip_bounds :: proc(run: []Draw_Curve) -> BBox2_f64 {
	b: BBox2_f64
	init := false
	for c in run {
		box := draw_bounds(c)
		bbox2_expand_point(&b,box.min,&init)
		bbox2_expand_point(&b,box.max,&init)
	}
	return b
}

clip_nested :: proc(child,parent: []Draw_Curve) -> bool {
	for c in child {
		if !path_inside(parent,c.a) || !path_inside(parent,draw_eval(c,0.5)) { return false }
	}
	return true
}

// The round buffer of a segment is convex. A chord with both ends
// strictly inside the same capsule cannot be on the union boundary.
Clip_Span :: struct {
	a,d: Vec2_f64,
	inv: f64,
}

clip_covers :: proc(s: Clip_Span,e: Stroke_Edge,r2: f64) -> bool {
	for p in ([2]Vec2_f64{e.a,e.b}) {
		q := p-s.a
		t := draw_dot(q,s.d)*s.inv
		q -= s.d*clamp(t,0.0,1.0)
		if draw_dot(q,q)>=r2 { return false }
	}
	return true
}

clip_cover :: proc(tree: []Draw_Extent,spans: []Clip_Span,e: Stroke_Edge,box: BBox2_f64,r2: f64) -> int {
	if len(tree)==0 { return -1 }
	m := len(tree)/2
	if !draw_overlaps(tree[m].subtree,box) { return -1 }
	b := tree[m].subtree
	for p in ([2]Vec2_f64{e.a,e.b}) {
		d := Vec2_f64{max(b.min.x-p.x,p.x-b.max.x,0),max(b.min.y-p.y,p.y-b.max.y,0)}
		if draw_dot(d,d)>=r2 { return -1 }
	}
	if len(tree)<=16 {
		for &item in tree {
			if draw_overlaps(item.box,box) && clip_covers(spans[item.slot],e,r2) { return item.slot }
		}
		return -1
	}
	if clip_covers(spans[tree[m].slot],e,r2) { return tree[m].slot }
	if k := clip_cover(tree[:m],spans,e,box,r2); k>=0 { return k }
	return clip_cover(tree[m+1:],spans,e,box,r2)
}

// Clip centre lines to the exterior before constructing round ribbons.
// A disk centred inside the material is included in its dilation. At a
// crossing, the new cap is centred on the boundary and is included too.
clip_exterior :: proc(points: []Vec2_f64,tree: []Draw_Extent,boundary: []Draw_Curve,hits: ^[dynamic]int,cuts: ^[dynamic]f64,chain: ^[dynamic]Draw_Curve,paths: ^[dynamic]Draw_Curve,ends: ^[dynamic]int) {
	emit :: proc(run: ^[dynamic]Draw_Curve,dst: ^[dynamic]Draw_Curve,ends: ^[dynamic]int) {
		if len(run)>0 {
			append(dst,..run[:])
			append(ends,len(dst^))
			clear(run)
		}
	}
	for j in 1 ..< len(points) {
		a,b := points[j-1],points[j]
		d := b-a
		if draw_dot(d,d)<1e-18 { continue }
		clear(cuts)
		append(cuts,0,1)
		clear(hits)
		draw_extent_query(tree,draw_bounds({a=a,b=b}),nil,hits)
		for k in hits {
			c := boundary[k]
			v := c.b-c.a
			det := draw_cross(d,v)
			if det==0 {
				if draw_cross(c.a-a,d)==0 {
					for p in ([2]Vec2_f64{c.a,c.b}) { append(cuts,clamp(draw_dot(p-a,d)/draw_dot(d,d),0.0,1.0)) }
				}
				continue
			}
			t,u := draw_cross(c.a-a,v)/det,draw_cross(c.a-a,d)/det
			if t>0 && t<1 && u>=0 && u<=1 { append(cuts,t) }
		}
		slice.sort(cuts[:])
		for i in 1 ..< len(cuts) {
			lo,hi := cuts[i-1],cuts[i]
			if hi<=lo { continue }
			q := a+d*((lo+hi)*0.5)
			clear(hits)
			draw_extent_query(tree,{q,{tree[len(tree)/2].subtree.max.x,q.y}},nil,hits)
			inside := false
			for k in hits {
				c := boundary[k]
				if (c.a.y>q.y)!=(c.b.y>q.y) && (draw_cross(c.b-c.a,q-c.a)>0)==(c.b.y>c.a.y) { inside = !inside }
			}
			if inside { emit(chain,paths,ends) }
			else { append(chain,Draw_Curve{a=a+d*lo,b=a+d*hi}) }
		}
	}
	emit(chain,paths,ends)
}

// Lane zero owns the graph and publishes disjoint classification or
// union ranges. Other lanes retain their scratch until the final barrier.
Clip_Work :: struct {
	phase: enum { Done, Cover, Union, Merge, Expose },
	envelope: ^Clip_Envelope,
	cancel: ^bool,
	tree: []Draw_Extent,
	spans: []Clip_Span,
	edges: []Stroke_Edge,
	cover: []int,
	safe: f64,
	parts,results: [][]Clip_Edge,
	failures: []bool,
}

clip_work :: proc(w: ^Clip_Work,serial := false) {
	switch w.phase {
	case .Done: return
	case .Expose:
		// Distribute runs of expensive radial edges across the lanes.
		start,stride:=0,1
		if !serial { start,stride=lane_idx(),lane_count() }
		for i:=start; i<len(w.envelope.output); i+=stride {
			if clip_stop(w.cancel) { return }
			clip_expose(w.envelope,i,w.cancel)
		}
	case .Cover:
		lo,hi := lane_range(len(w.edges))
		if serial { lo,hi = 0,len(w.edges) }
		last := -1
		pad := Vec2_f64{w.safe,w.safe}
		for i in lo ..< hi {
			if i%64==0 && clip_stop(w.cancel) { return }
			e := w.edges[i]
			if last<0 || !clip_covers(w.spans[last],e,w.safe*w.safe) {
				box := draw_bounds({a=e.a,b=e.b})
				last = clip_cover(w.tree,w.spans,e,{box.max-pad,box.min+pad},w.safe*w.safe)
			}
			w.cover[i] = last+1
		}
	case .Union,.Merge:
		lo,hi := lane_range(len(w.results))
		if serial { lo,hi = 0,len(w.results) }
		for i in lo ..< hi {
			if clip_stop(w.cancel) { return }
			part := w.parts[i]
			if w.phase==.Merge {
				if i*2+1==len(w.parts) { w.results[i]=w.parts[i*2]; continue }
				x,y := w.parts[i*2],w.parts[i*2+1]
				part = make([]Clip_Edge,len(x)+len(y),context.temp_allocator)
				copy(part,x)
				copy(part[len(x):],y)
			}
			w.results[i]=clip_boolean(part,.Union,.Positive,w.cancel,failed=&w.failures[i])
		}
	}
}

clip_dispatch :: proc(shared: ^Clip_Work,work: Clip_Work) {
	local := work
	if shared==nil { clip_work(&local,true); return }
	shared^ = work
	lane_sync()
	clip_work(shared)
	lane_sync()
}

// A bevel does not contain a full disk at each corner. Union complete
// strips and wedges locally before intersecting neighbouring groups.
Clip_Bevel :: struct {
	frame: Clip_Frame,
	edges: [dynamic]Clip_Edge,
	parts: [dynamic][]Clip_Edge,
	cancel: ^bool,
}

clip_bevel_flush :: proc(b: ^Clip_Bevel) {
	if len(b.edges)==0 { return }
	part := make([]Clip_Edge,len(b.edges),context.temp_allocator)
	copy(part,b.edges[:])
	append(&b.parts,part)
	clear(&b.edges)
}

clip_bevel_run :: proc(b: ^Clip_Bevel,pts: []Vec2_f64,r,step: f64,closed: bool) {
	edge :: proc(b: ^Clip_Bevel,a,p: Vec2_f64) {
		u,v := clip_point(b.frame,a),clip_point(b.frame,p)
		if u!=v { append(&b.edges,Clip_Edge{u,v,0}) }
	}
	wedge :: proc(b: ^Clip_Bevel,p,left,right: Vec2_f64) {
		u,v := left,right
		if draw_cross(u,v)<0 { u,v = -v,-u }
		if u==v { return }
		edge(b,p,p+u)
		edge(b,p+u,p+v)
		edge(b,p+v,p)
	}
	first,prev: Vec2_f64
	for i in 1 ..< len(pts) {
		a,p := pts[i-1],pts[i]
		if draw_len(p-a)<1e-9 { continue }
		v := draw_perp(p-a)*(-r/draw_len(p-a))
		if prev=={} || len(b.edges)>=48 {
			if prev!={} {
				edge(b,a+prev,a)
				edge(b,a,a-prev)
				wedge(b,a,prev,v)
				clip_bevel_flush(b)
				if clip_stop(b.cancel) { return }
			} else { first=v }
			edge(b,a-v,a)
			edge(b,a,a+v)
		} else if draw_cross(prev,v)>0 {
			edge(b,a+prev,a+v)
			edge(b,a-v,a)
			edge(b,a,a-prev)
		} else if prev!=v {
			edge(b,a-v,a-prev)
			edge(b,a+prev,a)
			edge(b,a,a+v)
		}
		edge(b,a+v,p+v)
		edge(b,p-v,a-v)
		prev = v
	}
	if prev!={} {
		p := pts[len(pts)-1]
		edge(b,p+prev,p)
		edge(b,p,p-prev)
	}
	if prev=={} { return }
	if closed { wedge(b,pts[0],prev,first); return }
	caps := make([dynamic]Stroke_Edge,context.temp_allocator)
	for end,i in ([2]Vec2_f64{pts[0],pts[len(pts)-1]}) {
		u := i==0 ? -first : prev
		clear(&caps)
		stroke_join(&caps,end,u,-u,step)
		for e in caps { edge(b,e.a,e.b) }
		edge(b,end-u,end)
		edge(b,end,end+u)
	}
}

clip_bevel_finish :: proc(b: ^Clip_Bevel,work: ^Clip_Work) -> []Clip_Edge {
	clip_bevel_flush(b)
	if len(b.parts)==0 { return nil }
	parts := make([][]Clip_Edge,len(b.parts),context.temp_allocator)
	failures := make([]bool,len(parts),context.temp_allocator)
	clip_dispatch(work,{phase=.Union,cancel=b.cancel,parts=b.parts[:],results=parts,failures=failures})
	for failed in failures { if failed { return nil } }
	for len(parts)>1 {
		if clip_stop(b.cancel) { return nil }
		next := make([][]Clip_Edge,(len(parts)+1)/2,context.temp_allocator)
		clip_dispatch(work,{phase=.Merge,cancel=b.cancel,parts=parts,results=next,failures=failures})
		for failed in failures[:len(next)] { if failed { return nil } }
		parts=next
	}
	return parts[0]
}

// Each bevel ribbon is a union of convex segment strips, corner
// triangles and semicircular caps. Include inner radials where a
// neighbouring strip can be shorter than the reach of the join.
Clip_Primitive :: struct {
	box: BBox2_f64,
	first,count: int,
	center,normal: Vec2_f64,
	inner2,outer2: f64,
}

Clip_Candidate :: struct {
	edge: Stroke_Edge,
	owner: int,
}

Clip_Envelope :: struct {
	material: ^Clip_Material,
	inward: bool,
	style: Draw_Join,
	step: f64,
	join_edges: [dynamic]Stroke_Edge,
	masks: []Clip_Primitive,
	pieces: [dynamic]Clip_Primitive,
	planes: [dynamic]Stroke_Edge,
	candidates: [dynamic]Clip_Candidate,
	caps: [dynamic]int,
	tree: []Draw_Extent,
	output: [][]Clip_Edge,
	frame: Clip_Frame,
}

clip_envelope_run :: proc(g: ^Clip_Envelope,pts: []Vec2_f64,r,step: f64,closed: bool) -> bool {
	add :: proc(g: ^Clip_Envelope,a,b: Vec2_f64,visible: bool) {
		if a==b { return }
		append(&g.planes,Stroke_Edge{a,b-a})
		if visible { append(&g.candidates,Clip_Candidate{{a,b},len(g.pieces)}) }
	}
	finish :: proc(g: ^Clip_Envelope,first: int,center := Vec2_f64{},normal := Vec2_f64{},inner2 := f64(0),outer2 := f64(0)) {
		p := Clip_Primitive{first=first,count=len(g.planes)-first,center=center,normal=normal,inner2=inner2,outer2=outer2}
		valid := false
		for h in g.planes[first:] { bbox2_expand_point(&p.box,h.a,&valid) }
		append(&g.pieces,p)
	}
	join :: proc(g: ^Clip_Envelope,p,u,v: Vec2_f64,prev_id,next_id: int,prev_len,next_len,r: f64) -> bool {
		d := draw_cross(u,v)
		if d==0 { return draw_dot(u,v)>0 }
		left,right := u,v
		if d<0 { left,right = -v,-u }
		first := len(g.planes)
		add(g,p,p+left,false)
		if g.style==.Bevel {
			add(g,p+left,p+right,true)
		} else {
			clear(&g.join_edges)
			stroke_join(&g.join_edges,p,left,right,g.step,g.style)
			for e in g.join_edges { add(g,e.a,e.b,true) }
		}
		add(g,p+right,p,false)
		finish(g,first)
		// The inner radial sides can emerge again if the next segment
		// is shorter than the offset. Their owners are the two strips.
		reach:=math.abs(d)/r
		if reach>next_len {
			q:=u*(next_len/reach)
			append(&g.candidates,Clip_Candidate{d>0 ? Stroke_Edge{p-q,p-u} : Stroke_Edge{p+u,p+q},prev_id})
		}
		if reach>prev_len {
			q:=v*(prev_len/reach)
			append(&g.candidates,Clip_Candidate{d>0 ? Stroke_Edge{p-v,p-q} : Stroke_Edge{p+q,p+v},next_id})
		}
		return true
	}
	prev,start: Vec2_f64
	prev_len,start_len: f64
	first_id:=len(g.pieces)
	for i in 1 ..< len(pts) {
		a,b := pts[i-1],pts[i]
		d := b-a
		length:=draw_len(d)
		if length<1e-9 { continue }
		v := draw_perp(d)*(-r/length)
		if prev=={} { start,start_len=v,length } else if !join(g,a,prev,v,len(g.pieces)-1,len(g.pieces)+1,prev_len,length,r) { return false }
		prev_len=length
		first := len(g.planes)
		add(g,a+v,b+v,true)
		add(g,b+v,b-v,false)
		add(g,b-v,a-v,true)
		add(g,a-v,a+v,false)
		finish(g,first)
		prev=v
	}
	if prev=={} { return true }
	if closed { return join(g,pts[0],prev,start,len(g.pieces)-1,first_id,prev_len,start_len,r) }
	caps := make([dynamic]Stroke_Edge,context.temp_allocator)
	for p,i in ([2]Vec2_f64{pts[0],pts[len(pts)-1]}) {
		u := i==0 ? -start : prev
		clear(&caps)
		stroke_join(&caps,p,u,-u,step)
		first := len(g.planes)
		add(g,p-u,p+u,false)
		for e in caps { add(g,e.a,e.b,true) }
		inner := r*math.cos(math.PI/(2*f64(len(caps))))
		append(&g.caps,len(g.pieces))
		finish(g,first,p,draw_perp(u),inner*inner,r*r)
	}
	return true
}

// Use the inscribed half-disks as conservative occluders. They remove
// large portions of wide radial edges before querying the strip tree.
clip_cap_mask :: proc(g: ^Clip_Envelope,c: Clip_Candidate,visible: ^[dynamic]Vec2_f64) -> int {
	a,b := c.edge.a,c.edge.b
	d:=b-a
	l2:=draw_dot(d,d)
	for &p,i in g.masks {
		id:=g.caps[i]
		if id==c.owner { continue }
		if p.box.min.x>max(a.x,b.x) || p.box.max.x<min(a.x,b.x) || p.box.min.y>max(a.y,b.y) || p.box.max.y<min(a.y,b.y) { continue }
		u,v:=a-p.center,b-p.center
		x,y:=draw_dot(u,p.normal),draw_dot(v,p.normal)
		if max(x,y)<=0 { continue }
		if min(x,y)>0 && max(draw_dot(u,u),draw_dot(v,v))<p.inner2 {
			clear(visible)
			return id
		}
		t:=-draw_dot(u,d)/l2
		q:=u+d*t
		h2:=p.inner2-draw_dot(q,q)
		if h2<=0 { continue }
		h:=math.sqrt(h2/l2)
		lo,hi:=t-h,t+h
		if x<0 { lo=max(lo,x/(x-y)) }
		if y<0 { hi=min(hi,x/(x-y)) }
		if lo>=hi || lo>=1 || hi<=0 { continue }
		clip_subtract(visible,lo,hi)
		if len(visible)==0 { return id }
	}
	return -1
}

// Clip the exposed parameter intervals of one edge against a convex
// piece. Opposing coincident sides are interior. Equal-facing copies
// are emitted only by the first owner.
clip_hide :: proc(g: ^Clip_Envelope,c: Clip_Candidate,id: int,visible: ^[dynamic]Vec2_f64) -> bool {
	if id==c.owner { return false }
	p := &g.pieces[id]
	a,b := c.edge.a,c.edge.b
	if p.outer2>0 {
		u,v := a-p.center,b-p.center
		x,y := draw_dot(u,p.normal),draw_dot(v,p.normal)
		if max(x,y)<0 { return false }
		if min(x,y)>0 && max(draw_dot(u,u),draw_dot(v,v))<p.inner2 {
			clear(visible)
			return true
		}
		d := b-a
		q := u+d*clamp(-draw_dot(u,d)/draw_dot(d,d),0.0,1.0)
		if draw_dot(q,q)>p.outer2+1e-10 { return false }
	}
	lo,hi := f64(0),f64(1)
	for h in g.planes[p.first:p.first+p.count] {
		x,y := draw_cross(h.b,a-h.a),draw_cross(h.b,b-h.a)
		if x<0 && y<0 { return false }
		if x==0 && y==0 && c.owner<id && draw_dot(h.b,b-a)>0 { return false }
		if x<0 { lo=max(lo,x/(x-y)) }
		if y<0 { hi=min(hi,x/(x-y)) }
		if lo>=hi { return false }
	}
	clip_subtract(visible,lo,hi)
	return len(visible)==0
}

clip_subtract :: proc(visible: ^[dynamic]Vec2_f64,lo,hi: f64) {
	for i:=len(visible)-1; i>=0; i-=1 {
		v := visible[i]
		if v.y<=lo || v.x>=hi { continue }
		if lo>v.x {
			visible[i].y=lo
			if hi<v.y { append(visible,Vec2_f64{hi,v.y}) }
		} else if hi<v.y { visible[i].x=hi }
		else { unordered_remove(visible,i) }
	}
}

clip_hide_tree :: proc(g: ^Clip_Envelope,tree: []Draw_Extent,box: BBox2_f64,c: Clip_Candidate,visible: ^[dynamic]Vec2_f64) -> int {
	m := len(tree)/2
	if !draw_overlaps(tree[m].subtree,box) { return -1 }
	if len(tree)<=16 {
		for &e in tree {
			if draw_overlaps(e.box,box) && clip_hide(g,c,e.slot,visible) { return e.slot }
		}
		return -1
	}
	if draw_overlaps(tree[m].box,box) && clip_hide(g,c,tree[m].slot,visible) { return tree[m].slot }
	if k:=clip_hide_tree(g,tree[:m],box,c,visible); k>=0 { return k }
	return clip_hide_tree(g,tree[m+1:],box,c,visible)
}

CLIP_TILE :: 128

clip_expose :: proc(g: ^Clip_Envelope,tile: int,cancel: ^bool) {
	lo:=tile*CLIP_TILE
	hi:=min(lo+CLIP_TILE,len(g.candidates))
	out:=make([dynamic]Clip_Edge,context.temp_allocator)
	visible := make([dynamic]Vec2_f64,0,8,context.temp_allocator)
	prev := -1
	for i in lo ..< hi {
		if i%32==0 && clip_stop(cancel) { return }
		c := g.candidates[i]
		clear(&visible)
		append(&visible,Vec2_f64{0,1})
		if prev>=0 && clip_hide(g,c,prev,&visible) { continue }
		a,b := c.edge.a,c.edge.b
		box:=draw_bounds({a=a,b=b})
		if len(g.masks)>0 {
			if id:=clip_cap_mask(g,c,&visible); id>=0 { prev=id; continue }
			low,high:=f64(1),f64(0)
			for v in visible { low,high=min(low,v.x),max(high,v.y) }
			box=draw_bounds({a=a+(b-a)*low,b=a+(b-a)*high})
		}
		prev = clip_hide_tree(g,g.tree,box,c,&visible)
		if len(visible)==0 { continue }
		for v in visible {
			x,y := clip_point(g.frame,a+(b-a)*v.x),clip_point(g.frame,a+(b-a)*v.y)
			if x==y || clip_material_inside(g.material,x+y)!=g.inward { continue }
			if g.inward { x,y=y,x }
			append(&out,Clip_Edge{x,y,1})
		}
	}
	g.output[tile]=out[:]
}

// The ribbon covers the complete original boundary. An exposed edge
// therefore lies on just one side of the material. Index the normalized
// edges by height and test the exact doubled midpoint on the integer grid.
Clip_Material :: struct {
	edges: []Clip_Edge,
	rows: [256][dynamic]int,
	low,step: i64,
}

clip_material :: proc(edges: []Clip_Edge) -> ^Clip_Material {
	if len(edges)==0 { return nil }
	m:=new(Clip_Material,context.temp_allocator)
	m.edges=edges
	m.low=edges[0].a.y
	high:=m.low
	for e in edges { m.low=min(m.low,e.a.y); high=max(high,e.a.y) }
	m.step=(high-m.low)/len(m.rows)+1
	for &row in m.rows { row.allocator=context.temp_allocator }
	for e,i in edges {
		if e.a.y==e.b.y { continue }
		lo,hi:=min(e.a.y,e.b.y),max(e.a.y,e.b.y)
		for j in (lo-m.low)/m.step ..= (hi-m.low)/m.step { append(&m.rows[j],i) }
	}
	return m
}

clip_material_inside :: proc(m: ^Clip_Material,p: Clip_Point) -> bool {
	if m==nil || p.y<2*m.low { return false }
	j:=(p.y-2*m.low)/(2*m.step)
	if j>=len(m.rows) { return false }
	inside:=false
	for i in m.rows[j] {
		e:=m.edges[i]
		if (2*e.a.y>p.y)==(2*e.b.y>p.y) || 2*max(e.a.x,e.b.x)<p.x { continue }
		if (clip_cross(e.b-e.a,p-2*e.a)>0)==(e.b.y>e.a.y) { inside = !inside }
	}
	return inside
}

clip_envelope :: proc(runs: [][]Vec2_f64,closed: int,frame: Clip_Frame,r,step: f64,cancel: ^bool,work: ^Clip_Work,region: []Clip_Edge,inward: bool,style: Draw_Join) -> []Clip_Edge {
	g := new(Clip_Envelope,context.temp_allocator)
	g.style,g.step=style,step
	g.join_edges.allocator=context.temp_allocator
	g.frame=frame
	g.caps.allocator=context.temp_allocator
	size:=0
	for pts in runs { size+=len(pts) }
	caps:=2*(len(runs)-closed)*int(math.ceil(math.PI/step))
	g.pieces=non_zero_make([dynamic]Clip_Primitive,0,2*size,context.temp_allocator)
	g.planes=non_zero_make([dynamic]Stroke_Edge,0,9*size+caps,context.temp_allocator)
	g.candidates=non_zero_make([dynamic]Clip_Candidate,0,5*size+caps,context.temp_allocator)
	for pts,i in runs {
		if clip_stop(cancel) || !clip_envelope_run(g,pts,r,step,i<closed) { return nil }
	}
	if len(g.pieces)==0 { return nil }
	g.tree=non_zero_make([]Draw_Extent,len(g.pieces),context.temp_allocator)
	for &p,i in g.pieces { g.tree[i]={box=p.box,slot=i} }
	draw_extent_order(g.tree)
	draw_extent_build(g.tree)
	g.output=make([][]Clip_Edge,(len(g.candidates)+CLIP_TILE-1)/CLIP_TILE,context.temp_allocator)
	g.material,g.inward=clip_material(region),inward
	// Bound the optional linear prepass. The tree handles all caps even
	// when there are too many to scan for every candidate.
	if len(g.caps)<=512 && r>2 {
		g.masks=make([]Clip_Primitive,len(g.caps),context.temp_allocator)
		for id,i in g.caps { g.masks[i]=g.pieces[id] }
	}
	clip_dispatch(work,{phase=.Expose,cancel=cancel,envelope=g})
	if clip_stop(cancel) { return nil }
	count:=0
	for edges in g.output { count+=len(edges) }
	out:=non_zero_make([dynamic]Clip_Edge,0,count,context.temp_allocator)
	balance:=make(map[Clip_Point]int,count,context.temp_allocator)
	for edges in g.output {
		append(&out,..edges)
		for e in edges {
			balance[e.a]+=1
			balance[e.b]-=1
		}
	}
	for _,n in balance { if n!=0 { return nil } }
	return out[:]
}

Clip_Prepared :: struct {
	clean: [dynamic]Draw_Curve,
	ordered: [dynamic]Draw_Curve,
	loops,chains: [dynamic][]Draw_Curve,
	simple: bool,
	region: [dynamic]Clip_Edge,
	// Ordered boundary followed by clipped Round centerlines. Offsets
	// survive a resize of the backing array. Publish only complete runs.
	paths: [dynamic]Draw_Curve,
	ends: [dynamic]int,
	boundary_count: int,
	exterior_ready: bool,
	frame: Clip_Frame,
	tol: f64,
	fixed_side: bool,
	bevel_fast: bool,
}

// A rectangular network can be reduced to its perimeter when complete
// strips cover its interior. Require actual turns at all four corners.
// Bevel endpoints may protrude past the diagonal, so retain their caps.
clip_solid_network :: proc(closed,open: [][]Draw_Curve,r: f64,style: Draw_Join,cancel: ^bool) -> []Draw_Curve {
	box: BBox2_f64
	valid := false
	groups := [2][][]Draw_Curve{closed,open}
	for runs in groups {
		for run in runs {
			if clip_stop(cancel) { return nil }
			for c in run {
				if c.kind!=.Line || (c.a.x==c.b.x)==(c.a.y==c.b.y) { return nil }
				bbox2_expand_point(&box,c.a,&valid)
				bbox2_expand_point(&box,c.b,&valid)
			}
		}
	}
	a,b:=box.min,box.max
	corners:=[4]Vec2_f64{a,{b.x,a.y},b,{a.x,b.y}}
	turns: [4]bool
	sides: [4][dynamic]Vec2_f64
	strips: [2][dynamic]f64
	for &s in sides { s.allocator=context.temp_allocator }
	for &s in strips { s.allocator=context.temp_allocator }
	for runs,k in groups {
		for run in runs {
			prev:=run[len(run)-1]
			for c,i in run {
				if i>0 || k==0 {
					if c.a!=prev.b { return nil }
					if draw_cross(prev.b-prev.a,c.b-c.a)!=0 {
						for p,j in corners { if c.a==p { turns[j]=true } }
					}
				}
				prev=c
				u:=c.a.x==c.b.x ? 1 : 0
				v:=1-u
				lo,hi:=min(c.a[u],c.b[u]),max(c.a[u],c.b[u])
				if lo==a[u] && hi==b[u] { append(&strips[u],c.a[v]) }
				if c.a[v]==a[v] { append(&sides[u],Vec2_f64{lo,hi}) }
				if c.a[v]==b[v] { append(&sides[u+2],Vec2_f64{lo,hi}) }
			}
		}
	}
	filled:=false
	for &s,u in strips {
		slice.sort(s[:])
		end:=a[1-u]
		for x in s {
			if x-r>end { break }
			end=x+r
		}
		if end>=b[1-u] { filled=true }
	}
	if !filled { return nil }
	ring: [4]Draw_Curve
	for &s,i in sides {
		if !turns[i] { return nil }
		slice.sort_by(s[:],proc(x,y: Vec2_f64) -> bool { return x.x<y.x })
		end:=a[i%2]
		for span in s {
			if span.x>end { return nil }
			end=max(end,span.y)
		}
		if end!=b[i%2] { return nil }
		ring[i]={a=corners[i],b=corners[(i+1)%4],layer=open[0][0].layer}
	}
	out,ok:=clip_analytic([][]Draw_Curve{ring[:]},[]bool{false},false,r,style)
	if !ok { return nil }
	if style!=.Bevel { return out }
	// Only the four exterior quadrants can extend past the octagon.
	// Along each side the nearest cap of each orientation contains all
	// farther caps in that quadrant. Interior endpoints need a full solve.
	Cap :: struct { p,d: Vec2_f64 }
	ends: [4][4][2]Cap
	for run in open {
		first,last:=run[0],run[len(run)-1]
		for cap in ([2]Cap{{first.a,first.a-first.b},{last.b,last.b-last.a}}) {
			p,d:=cap.p,cap.d
			side:=p.y==a.y ? 0 : p.x==a.x ? 1 : p.y==b.y ? 2 : p.x==b.x ? 3 : -1
			if side<0 { return nil }
			dir:=d.x>0 ? 0 : d.y>0 ? 1 : d.x<0 ? 2 : 3
			pair:=&ends[side][dir]
			u:=side%2
			if pair[0].d=={} || p[u]<pair[0].p[u] { pair[0]=cap }
			if pair[1].d=={} || p[u]>pair[1].p[u] { pair[1]=cap }
		}
	}
	tol:=min(0.006,r*0.03)
	step:=2*math.acos(clamp(1-tol/r,-1.0,1.0))
	frame:=clip_frame(ring[:],r)
	raw:=make([dynamic]Stroke_Edge,context.temp_allocator)
	for e in out { append(&raw,Stroke_Edge{e.a,e.b}) }
	for side in ends {
		for pair in side {
			for cap,i in pair {
				if cap.d=={} || i==1 && cap.p==pair[0].p { continue }
				u:=draw_perp(cap.d)*(-r/draw_len(cap.d))
				stroke_join(&raw,cap.p,u,-u,step)
				append(&raw,Stroke_Edge{cap.p-u,cap.p+u})
			}
		}
	}
	input:=make([]Clip_Edge,len(raw),context.temp_allocator)
	for e,i in raw { input[i]={clip_point(frame,e.a),clip_point(frame,e.b),0} }
	result:=clip_boolean(input,.Union,.Positive,cancel)
	lines:=make([]Draw_Curve,len(result),context.temp_allocator)
	for e,i in result { lines[i]={a=clip_world(frame,e.a),b=clip_world(frame,e.b)} }
	return stroke_simplify(lines,ring[0],tol)
}

clip_offset :: proc(clean: []Draw_Curve,p: Vec2_f64,side,r: f64,style: Draw_Join,network: ^bool,cancel: ^bool,work: ^Clip_Work = nil,prepared: ^Clip_Prepared = nil,reference := false) -> []Draw_Curve {
	if len(clean)==0 || clip_stop(cancel) { return nil }
	closed,open := make([dynamic][]Draw_Curve,context.temp_allocator),make([dynamic][]Draw_Curve,context.temp_allocator)
	// Do not pair the ends of a cut outline with touching score strokes.
	// Layers are contiguous after source preparation.
	simple := true
	if prepared!=nil && len(prepared.ordered)>0 {
		closed,open,simple=prepared.loops,prepared.chains,prepared.simple
	} else {
		for lo:=0; lo<len(clean); {
			hi:=lo+1
			for hi<len(clean) && clean[hi].layer==clean[lo].layer { hi+=1 }
			rings,chains := draw_runs(clean[lo:hi])
			append(&closed,..rings[:])
			append(&open,..chains[:])
			lo=hi
		}
		if len(closed)>0 && len(open)>0 { _,simple = draw_links(clean) }
		if prepared!=nil {
			prepared.simple = simple
			resize(&prepared.ordered,len(clean))
			pos := 0
			clear(&prepared.loops)
			clear(&prepared.chains)
			for group,i in ([2][][]Draw_Curve{closed[:],open[:]}) {
				for run in group {
					dst := prepared.ordered[pos:pos+len(run)]
					copy(dst,run)
					if i==0 { append(&prepared.loops,dst) } else { append(&prepared.chains,dst) }
					pos+=len(run)
				}
			}
		}
	}
	if prepared!=nil { prepared.fixed_side,prepared.bevel_fast = len(open)>0,false }
	if len(clean)==1 {
		c := clean[0]
		if c.kind == .Arc || c.kind == .Line {
			if side < 0 { return nil }
			return draw_stroke(clean,r,style)
		}
	}
	// A cycle that is part of a branched pen stroke must not fill its
	// interior. Independent closed contours in a mixed selection still do.
	regions := make([dynamic][]Draw_Curve,context.temp_allocator)
	strokes := make([dynamic][]Draw_Curve,context.temp_allocator)
	// Restrict pen-loop classification to overlapping chains. A separate
	// drawing on the far side of the sheet must not turn a loop into a stroke.
	chains := make([]BBox2_f64,len(open),context.temp_allocator)
	if !simple { for run,i in open { chains[i]=clip_bounds(run) } }
	for run in closed {
		touch := false
		if !simple && run[0].kind!=.Circle {
			box := clip_bounds(run)
			extent: BBox2_f64
			valid := false
			query := box
			for {
				for b in chains {
					if !draw_overlaps(query,b) { continue }
					bbox2_expand_point(&extent,b.min,&valid)
					bbox2_expand_point(&extent,b.max,&valid)
				}
				if !valid || query==extent || bbox_inside_mm(box,extent) { break }
				query=extent
			}
			touch = valid && bbox_inside_mm(box,extent)
		}
		if touch { append(&strokes,run) } else { append(&regions,run) }
	}
	if len(regions)==0 {
		if network != nil { network^ = true }
		if side < 0 { return nil }
		if !reference && len(open)>0 && len(clean)>32 {
			if out:=clip_solid_network(strokes[:],open[:],r,style,cancel); len(out)>0 { return out }
		}
	}
	boxes := make([]BBox2_f64,len(regions),context.temp_allocator)
	for ring,i in regions { boxes[i] = clip_bounds(ring) }
	// Prove separation including the maximum miter reach before solving
	// independently. Nested or potentially interacting paths stay together.
	if len(regions)>1 && len(open)+len(strokes)==0 {
		margin := style==.Corner ? r*8 : r
		tree := make([]Draw_Extent,len(boxes),context.temp_allocator)
		for box,i in boxes {
			tree[i] = {box={box.min-{margin,margin},box.max+{margin,margin}},slot=i}
		}
		draw_extent_order(tree)
		draw_extent_build(tree)
		hits := make([dynamic]int,context.temp_allocator)
		isolated,inside_any := true,false
		for e in tree {
			clear(&hits)
			draw_extent_query(tree,e.box,nil,&hits)
			if len(hits)!=1 { isolated = false; break }
			if draw_overlaps(e.box,{p,p}) && path_inside(regions[e.slot],p) { inside_any = true }
		}
		if isolated {
			result := make([dynamic]Draw_Curve,0,len(clean)*2,context.temp_allocator)
			for ring in regions {
				if clip_stop(cancel) { return nil }
				out,ok := clip_analytic([][]Draw_Curve{ring},[]bool{false},inside_any==(side>0),r,style)
				if !ok { isolated = false; break }
				append(&result,..out)
			}
			if isolated { return result[:] }
		}
	}
	holes := make([]bool,len(regions),context.temp_allocator)
	depth := -1
	inside := false
	for ring,i in regions {
		level := 0
		for parent,j in regions {
			if j != i && bbox_inside_mm(boxes[i],boxes[j]) && clip_nested(ring,parent) { level += 1 }
		}
		holes[i] = level%2 != 0
		if level > depth && path_inside(ring,p) { depth,inside = level,!holes[i] }
	}
	inward := inside == (side > 0)
	if len(open)>0 { inward = side < 0 }
	// Preserve exact arcs and segment order on isolated circles and convex
	// line contours. Concave corners and interacting contours use clipping.
	if len(strokes)+len(open)==0 && len(regions)>0 {
		if result,ok := clip_analytic(regions[:],holes,inward,r,style); ok { return result }
	}
	tol := min(0.006,r*0.03)
	step := 2*math.acos(clamp(1-tol/r,-1.0,1.0))
	frame := clip_frame(clean,r)
	subject := make([dynamic]Clip_Edge,context.temp_allocator)
	raw := make([dynamic]Stroke_Edge,context.temp_allocator)
	pts := make([dynamic]Vec2_f64,context.temp_allocator)
	// Small mixed offsets have many internal crossings. Clip convex
	// pieces directly. Wide circular joins are cheaper with capsule pruning.
	envelope := (style==.Bevel || !reference && r<=2 && len(open)>0 && len(regions)>0 && !inward) && len(clean)>8
	// Straight open runs have no joins. All styles use the same round caps.
	if envelope && !reference && len(regions)+len(strokes)==0 {
		envelope=false
		for run in open { if len(run)!=1 || run[0].kind!=.Line { envelope=true; break } }
	}
	batch := Clip_Bevel{frame=frame,cancel=cancel}
	ribbons := make([dynamic][]Vec2_f64,context.temp_allocator)
	closed_count := 0
	batch.edges.allocator,batch.parts.allocator = context.temp_allocator,context.temp_allocator
	prune := !reference && !envelope && r>=0.2 && len(clean)>8
	spans := make([dynamic]Clip_Span,context.temp_allocator)
	record :: proc(a: ^[dynamic]Clip_Span,points: []Vec2_f64) {
		for j in 1 ..< len(points) {
			d := points[j]-points[j-1]
			if draw_dot(d,d)>1e-18 { append(a,Clip_Span{points[j-1],d,1/draw_dot(d,d)}) }
		}
	}
	region: []Clip_Edge
	if prepared!=nil && prepared.frame==frame && prepared.tol==tol {
		region = prepared.region[:]
	} else {
		for ring,i in regions {
			if clip_stop(cancel) { return nil }
			clip_flat(ring,tol,&pts)
			part := make([dynamic]Clip_Edge,0,len(pts),context.temp_allocator)
			for j in 1 ..< len(pts) {
				a,b := clip_point(frame,pts[j-1]),clip_point(frame,pts[j])
				if a != b { append(&part,Clip_Edge{a,b,0}) }
			}
			failed := false
			for e in clip_boolean(part[:],.Union,.NonZero,cancel,failed=&failed) {
				if holes[i] { append(&subject,Clip_Edge{e.b,e.a,0}) } else { append(&subject,e) }
			}
			if failed { return nil }
		}
		failed := false
		region = clip_boolean(subject[:],.Union,.Positive,cancel,failed=&failed)
		if failed { return nil }
		if prepared!=nil && !clip_stop(cancel) && (len(region)>0 || len(regions)==0) {
			clear(&prepared.region)
			append(&prepared.region,..region)
			prepared.frame,prepared.tol = frame,tol
			clear(&prepared.paths)
			clear(&prepared.ends)
			prepared.boundary_count,prepared.exterior_ready=0,false
		}
	}
	boundary: []Draw_Curve
	if len(region)>0 {
		// Buffer only the resolved boundary, so interior overlap seams never
		// erode material during an inset.
		if clip_stop(cancel) { return nil }
		runs:=make([dynamic][]Draw_Curve,context.temp_allocator)
		if prepared!=nil && prepared.boundary_count>0 {
			start:=0
			for end in prepared.ends[:prepared.boundary_count] {
				append(&runs,prepared.paths[start:end])
				start=end
			}
			boundary=prepared.paths[:start]
		} else {
			boundary=make([]Draw_Curve,len(region),context.temp_allocator)
			for e,i in region { boundary[i] = {a=clip_world(frame,e.a),b=clip_world(frame,e.b)} }
			loose: [dynamic][]Draw_Curve
			runs,loose=draw_runs(boundary)
			if len(loose)>0 { return nil }
			if prepared!=nil {
				for run in runs {
					append(&prepared.paths,..run[:])
					append(&prepared.ends,len(prepared.paths))
				}
				prepared.boundary_count=len(runs)
			}
		}
		for run in runs {
			if envelope {
				clip_flat(run,tol,&pts)
				append(&ribbons,slice.clone(pts[:],context.temp_allocator))
				closed_count+=1
				continue
			}
			if prune && !inward {
				// The normalized region has material on the left. For a
				// dilation only the right-hand curve can be exposed.
				clip_flat(run,tol,&pts)
				prev := pts[len(pts)-1]-pts[len(pts)-2]
				u := draw_perp(prev)*(-r/draw_len(prev))
				for j in 1 ..< len(pts) {
					a,b := pts[j-1],pts[j]
					v := draw_perp(b-a)*(-r/draw_len(b-a))
					left := a+v
					if j>1 && draw_dot(u,v)>=r*r*math.cos(step) {
						left = a+(u+v)*(r*r/(r*r+draw_dot(u,v)))
						raw[len(raw)-1].b = left
					} else { stroke_join(&raw,a,u,v,step,style) }
					append(&raw,Stroke_Edge{left,b+v})
					u = v
				}
			} else { stroke_run(&raw,run,r,tol,step,true,&pts,style) }
			if prune { record(&spans,pts[:]) }
		}
	}
	input := make([dynamic]Clip_Edge,0,len(region)+len(raw),context.temp_allocator)
	if !prune || inward { append(&input,..region) }
	// Resolve complete ribbons in batches before a wide offset creates
	// intersections with every neighbouring stroke in a dense drawing.
	flush :: proc(edges: ^[dynamic]Stroke_Edge,dst: ^[dynamic]Clip_Edge,f: Clip_Frame,stop: ^bool) {
		part := make([dynamic]Clip_Edge,0,len(edges),context.temp_allocator)
		for e in edges {
			a,b := clip_point(f,e.a),clip_point(f,e.b)
			if a!=b { append(&part,Clip_Edge{a,b,0}) }
		}
		for e in clip_boolean(part[:],.Union,.Positive,stop) { append(dst,Clip_Edge{e.a,e.b,1}) }
		clear(edges)
	}
	if !inward && len(open)+len(strokes)>0 {
		exterior:=prune && style==.Round && len(boundary)>0
		cached:=exterior && prepared!=nil && prepared.exterior_ready
		tree := make([]Draw_Extent,envelope || cached ? 0 : len(boundary),context.temp_allocator)
		for &item,i in tree { item = {box=draw_bounds(boundary[i]),slot=i} }
		draw_extent_order(tree)
		if len(tree)>0 { draw_extent_build(tree) }
		hits := make([dynamic]int,context.temp_allocator)
		cuts := make([dynamic]f64,context.temp_allocator)
		chain := make([dynamic]Draw_Curve,context.temp_allocator)
		paths:=make([dynamic]Draw_Curve,context.temp_allocator)
		ends:=make([dynamic]int,context.temp_allocator)
		for group,index in ([2][][]Draw_Curve{strokes[:],open[:]}) {
			for run in group {
				if clip_stop(cancel) { return nil }
				if envelope {
					clip_flat(run,tol,&pts)
					append(&ribbons,slice.clone(pts[:],context.temp_allocator))
					if index==0 { closed_count+=1 }
					continue
				}
				if !prune && r>0.5 && len(raw)>=1024 { flush(&raw,&input,frame,cancel) }
				if exterior {
					clip_flat(run,tol,&pts)
					record(&spans,pts[:])
					if !cached { clip_exterior(pts[:],tree,boundary,&hits,&cuts,&chain,&paths,&ends) }
					continue
				}
				begin := len(raw)
				stroke_run(&raw,run,r,tol,step,index==0,&pts,style)
				if prune { record(&spans,pts[:]) }
				// A complete ribbon strictly inside the original material
				// cannot contribute any boundary to an outward union.
				if len(tree)==0 || len(raw)==begin { continue }
				clear(&hits)
				box := draw_bounds({a=raw[begin].a,b=raw[begin].b})
				valid := true
				for e in raw[begin:] {
					bbox2_expand_point(&box,e.a,&valid)
					bbox2_expand_point(&box,e.b,&valid)
				}
				box.min -= {1/frame.scale,1/frame.scale}
				box.max += {1/frame.scale,1/frame.scale}
				draw_extent_query(tree,box,nil,&hits)
				if len(hits)==0 && path_inside(boundary,raw[begin].a) { resize(&raw,begin) }
			}
		}
		if exterior {
			start:=0
			if prepared!=nil {
				start=prepared.ends[prepared.boundary_count-1]
				if !cached {
					append(&prepared.paths,..paths[:])
					for end in ends { append(&prepared.ends,start+end) }
					prepared.exterior_ready=true
				}
				paths=prepared.paths
			}
			splits:=ends[:]
			if prepared!=nil { splits=prepared.ends[prepared.boundary_count:] }
			for end in splits {
				stroke_run(&raw,paths[start:end],r,tol,step,false,&pts,.Round)
				start=end
			}
		}
	}
	if envelope {
		if !reference {
			merged:=clip_envelope(ribbons[:],closed_count,frame,r,step,cancel,work,region,inward,style)
			if len(merged)>0 {
				lines:=make([]Draw_Curve,len(merged),context.temp_allocator)
				for e,i in merged { lines[i]={a=clip_world(frame,e.a),b=clip_world(frame,e.b)} }
				if out:=stroke_simplify(lines,clean[0],tol); len(out)>0 {
					if prepared!=nil { prepared.bevel_fast=style==.Bevel }
					return out
				}
			}
		}
		if style!=.Bevel { return clip_offset(clean,p,side,r,style,network,cancel,work,prepared,true) }
		for path,i in ribbons {
			if clip_stop(cancel) { return nil }
			clip_bevel_run(&batch,path,r,step,i<closed_count)
		}
		merged:=clip_bevel_finish(&batch,work)
		// A rounded intersection can leave a one-grid-unit sliver
		// between retraced strip ends. Weld it before the final union.
		merged=clip_snap(merged,1)
		if len(merged)==0 { return nil }
		for e in merged { append(&input,Clip_Edge{e.a,e.b,1}) }
	}
	index := make([]Draw_Extent,len(spans),context.temp_allocator)
	for &s,i in spans {
		index[i] = {box=draw_bounds({a=s.a,b=s.a+s.d}),slot=i}
	}
	draw_extent_order(index)
	if len(index)>0 { draw_extent_build(index) }
	buried := make([dynamic]Clip_Edge,context.temp_allocator)
	safe := r-3*tol-4/frame.scale
	pad := Vec2_f64{safe,safe}
	cover := make([]int,len(raw),context.temp_allocator)
	if len(index)>0 && safe>0 {
		clip_dispatch(work,{phase=.Cover,cancel=cancel,edges=raw[:],tree=index,spans=spans[:],safe=safe,cover=cover})
	}
	prior := 0
	for e,i in raw {
		if i%128==0 && clip_stop(cancel) { return nil }
		a,b := clip_point(frame,e.a),clip_point(frame,e.b)
		if a==b { continue }
		if cover[i]!=0 {
			// Only collapse consecutive chords inside the same convex
			// capsule. Winding outside it is unchanged.
			if prior==cover[i] && buried[len(buried)-1].b==a {
				buried[len(buried)-1].b=b
			} else { append(&buried,Clip_Edge{a,b,1}) }
			prior=cover[i]
			continue
		}
		prior=0
		append(&input,Clip_Edge{a,b,1})
	}
	result := clip_boolean(input[:],inward ? .Difference : .Union,.Positive,cancel,buried[:])

	lines := make([]Draw_Curve,len(result),context.temp_allocator)
	n := 0
	for e in result {
		a,b := clip_world(frame,e.a),clip_world(frame,e.b)
		if len(index)>0 && safe>0 {
			box := draw_bounds({a=a,b=b})
			if clip_cover(index,spans[:],{a,b},{box.max-pad,box.min+pad},safe*safe)>=0 { continue }
		}
		lines[n] = {a=a,b=b}
		n += 1
	}
	lines = lines[:n]
	return stroke_simplify(lines,clean[0],tol)
}

clip_analytic :: proc(rings: [][]Draw_Curve,holes: []bool,inward: bool,r: f64,style: Draw_Join) -> ([]Draw_Curve,bool) {
	first := rings[0][0]
	if first.kind == .Circle {
		out := make([dynamic]Draw_Curve,context.temp_allocator)
		for ring,i in rings {
			c := ring[0]
			if c.kind != .Circle || c.u != first.u { return nil,false }
			radius := draw_len(c.a-c.u)
			if inward != holes[i] { radius -= r } else { radius += r }
			if radius <= OFFSET_JOIN_TOL { continue }
			for other,j in rings {
				if i != j && holes[i] != holes[j] && math.abs(draw_len(other[0].a-other[0].u)-draw_len(c.a-c.u)) <= 2*r { return nil,false }
			}
			c.a = c.u+(c.a-c.u)*(radius/draw_len(c.a-c.u))
			c.b,c.selected,c.v.x = c.a,true,holes[i] ? -2*math.PI : 2*math.PI
			append(&out,c)
		}
		return out[:],true
	}
	if len(rings)!=1 || len(rings[0])<3 || len(rings[0])>32 { return nil,false }
	ring := rings[0]
	if draw_area2(ring)<0 {
		slice.reverse(ring)
		for &c in ring { c=draw_reverse(c) }
	}
	for c in ring {
		if c.kind != .Line { return nil,false }
		for f in ring { if draw_cross(c.b-c.a,f.a-c.a) < -1e-9 { return nil,false } }
	}
	out := draw_parallel(ring,0,inward ? r : -r,style)
	if len(out)==0 { return nil,false }
	for &c in out {
		c.selected = true
		if inward {
			for f in ring { if draw_cross(f.b-f.a,c.a-f.a) < (r-1e-7)*draw_len(f.b-f.a) { return nil,false } }
		}
	}
	ordered,_ := draw_runs(out)
	if len(ordered)==1 { return ordered[0],true }
	return nil,false
}

