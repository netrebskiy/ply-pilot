package main

import "core:mem"
import "core:slice"

Graph_Edge :: struct { a,b: Vec2_f64, outer: bool }
Graph_Slab :: struct { lo,hi,left,right: Vec2_f64 }
Graph_Shape :: struct {
	center,size: Vec2_f64,
	edges: [dynamic]Graph_Edge,
	fill: [dynamic]Graph_Slab,
}

// Decompose closed cut loops by parity once per projection. The same horizontal
// spans support exact hole-aware picking and drawing at any camera scale.
graph_shape :: proc(pp: ^Proj_Pool,slot: int,a: mem.Allocator) -> (s: Graph_Shape) {
	tmp := context.temp_allocator
	s.edges = make([dynamic]Graph_Edge,a)
	s.fill = make([dynamic]Graph_Slab,a)
	box := pp.bboxes[slot]
	s.center,s.size = (box.min+box.max)*0.5,box.max-box.min
	pts := make([dynamic]Vec2_f64,tmp)
	rows := make([dynamic]f64,tmp)
	for lp in pp.loops[pp.loop_start[slot]:][:pp.loop_count[slot]] {
		if lp.is_open!=0 || Proj_Layer(lp.layer)!=.Cut { continue }
		for seg in pp.segs[lp.seg_start:][:lp.seg_count] {
			if Proj_Seg_Kind(seg.kind)==.Polyline {
				clear(&pts)
				for k in seg.pt_start ..< seg.pt_start+seg.pt_count { append(&pts,Vec2_f64{pp.pts_x[k],pp.pts_y[k]}) }
			} else {
				_ = marking_points({kind=Proj_Seg_Kind(seg.kind),p0=seg.p0,p1=seg.p1,c1=seg.c1,c2=seg.c2,
					center=seg.center,radius=seg.radius,start_angle=seg.start_angle,end_angle=seg.end_angle,is_ccw=seg.is_ccw!=0},&pts)
			}
			for i in 1 ..< len(pts) {
				p,q := pts[i-1],pts[i]
				if p==q { continue }
				if p.y>q.y { p,q=q,p }
				append(&s.edges,Graph_Edge{p,q,lp.is_outer!=0})
				append(&rows,p.y,q.y)
			}
		}
	}
	slice.sort(rows[:])
	slice.sort_by(s.edges[:],proc(a,b: Graph_Edge)->bool { return a.a.y<b.a.y })
	active := make([dynamic]Graph_Edge,tmp)
	x := make([dynamic]Vec2_f64,tmp)
	next := 0
	for i in 1 ..< len(rows) {
		y := Vec2_f64{rows[i-1],rows[i]}
		if y.y-y.x<1e-9 { continue }
		for next<len(s.edges) && s.edges[next].a.y<=y.x { append(&active,s.edges[next]); next += 1 }
		clear(&x)
		for k:=len(active)-1; k>=0; k-=1 {
			e := active[k]
			if e.b.y<=y.x { unordered_remove(&active,k); continue }
			append(&x,(y-e.a.y)*((e.b.x-e.a.x)/(e.b.y-e.a.y))+e.a.x)
		}
		slice.sort_by(x[:],proc(a,b: Vec2_f64)->bool { return a.x+a.y<b.x+b.y })
		for k:=1; k<len(x); k+=2 {
			append(&s.fill,Graph_Slab{{x[k-1].x,y.x},{x[k].y,y.y},x[k-1],x[k]})
		}
	}
	return
}

Graph_Mark :: struct {
	anchor: Vec2_f64,
	strokes: [dynamic]Graph_Edge,
	tab: [4]Vec2_f64,
	filled: bool,
}

// Clip physical contact strips to the saved outline. In particular a notch
// is only the returning walls, never the entire outer loop.
graph_span :: proc(mark: ^Graph_Mark,s: ^Graph_Shape,p,q: Vec2_f64,outer: bool) {
	d := q-p
	width := draw_len(d)
	if width<JOINT_EPS { return }
	d /= width
	for e in s.edges {
		if e.outer!=outer { continue }
		n := Vec2_f64{-d.y,d.x}
		if max(abs(draw_dot(e.a-p,n)),abs(draw_dot(e.b-p,n)))>0.015 { continue }
		x,y := draw_dot(e.a-p,d),draw_dot(e.b-p,d)
		l,h := max(0,min(x,y)),min(width,max(x,y))
		if h-l<JOINT_EPS { continue }
		append(&mark.strokes,Graph_Edge{p+l*d,p+h*d,outer})
	}
}

graph_mark :: proc(m: ^BRP0_Model,j: ^Joint,body,source: u32,saved: Planar_Basis,s: ^Graph_Shape,a: mem.Allocator) -> (mark: Graph_Mark) {
	basis := saved
	mark.anchor = s.center
	if len(s.edges)>0 { mark.anchor = (s.edges[0].a+s.edges[0].b)*0.5 }
	frame,ok := marking_frame(m,body,source)
	if !ok { return }
	if body!=source {
		basis.origin = marking_transform({frame.dst,frame.src},basis.origin)
		basis.u = marking_transform({frame.dst,frame.src},frame.dst.origin+basis.u)-frame.src.origin
		basis.v = marking_transform({frame.dst,frame.src},frame.dst.origin+basis.v)-frame.src.origin
	}
	mark.strokes = make([dynamic]Graph_Edge,a)
	tab := body==j.tab
	if tab && j.kind!=.cross_lap && j.kind!=.guide && j.kind!=.bore {
		f := m.faces[j.tip]
		for lp in m.loops[f.loop_start:][:f.loop_count] {
			for ce in m.coedges[lp.coedge_start:][:lp.coedge_count] {
				e := m.edges[ce.edge_id]
				graph_span(&mark,s,planar_project_point_ortho(basis,e.p0),planar_project_point_ortho(basis,e.p1),true)
				if len(mark.strokes)>0 { break }
			}
		}
		if len(mark.strokes)>0 {
			tip := mark.strokes[0]
			v := j.axis*j.engagement
			back := Vec2_f64{dot64(v,basis.u),dot64(v,basis.v)}
			mark.tab = {tip.a,tip.b,tip.a-back,tip.b-back}
			mark.filled = true
		}
	} else {
		for ct in mating_spans(j) {
			fid := tab ? ct.tab : ct.slot
			if int(fid)>=len(m.faces) { continue }
			wall := m.faces[fid]
			p := ct.origin+wall.normal*dot64(wall.origin-ct.origin,wall.normal)
			q := p+ct.across*ct.width
			outer := j.kind==.open_slot || j.kind==.cross_lap || tab || j.kind==.guide && int(j.mouth)<len(m.loops) && m.loops[j.mouth].is_outer!=0
			graph_span(&mark,s,planar_project_point_ortho(basis,p),planar_project_point_ortho(basis,q),outer)
			if j.kind==.cross_lap || j.kind==.guide {
				graph_span(&mark,s,planar_project_point_ortho(basis,p),planar_project_point_ortho(basis,p+mating_axis(j,ct)*ct.depth),outer)
			}
		}
	}
	nearest := max(f64)
	center := planar_project_point_ortho(basis,j.center)
	for e in mark.strokes {
		p := (e.a+e.b)*0.5
		if d := draw_len(p-center); d<nearest { nearest,mark.anchor = d,p }
	}
	return
}
