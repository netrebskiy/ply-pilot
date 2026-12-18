package main

import "core:fmt"
import "core:math"
import "core:slice"
import "core:testing"

offset_files := [2]string{"tests/golden/closed-shape-offset-test1.svg","tests/golden/messy-shape-offset-test2.svg"}

// Check the exported geometry independently of the clipping implementation.
verify_offset_invariants :: proc(t: ^testing.T,curves: []Draw_Curve) {
	testing.expect(t,len(curves)>0)
	degree := make(map[[2]i64]int,context.temp_allocator)
	seen := make(map[[6]i64]bool,context.temp_allocator)
	for c in curves {
		testing.expect(t,draw_valid(c))
		if c.kind == .Circle { continue }
		a,b := c.a,c.b
		if a.x>b.x || a.x==b.x && a.y>b.y { a,b=b,a }
		m := draw_eval(c,0.5)
		key: [6]i64
		for x,i in ([6]f64{a.x,a.y,b.x,b.y,m.x,m.y}) { key[i]=i64(math.round(x*1e6)) }
		testing.expect(t,!seen[key],"duplicate edge")
		seen[key]=true
		degree[{key[0],key[1]}] += 1
		degree[{key[2],key[3]}] += 1
	}
	for _,d in degree { testing.expect(t,d%2==0,"open contour") }
	testing.expect(t,!offset_crossing(curves),"crossed boundary")
}

// A separate floating-point chord sweep checks fitted curves, without
// using the offsetter's grid, winding test or intersection routines.
offset_crossing :: proc(curves: []Draw_Curve) -> bool {
	edges := make([dynamic]Stroke_Edge,context.temp_allocator)
	pts := make([dynamic]Vec2_f64,context.temp_allocator)
	for c in curves {
		clear(&pts)
		append(&pts,c.a)
		switch c.kind {
		case .Line: append(&pts,c.b)
		case .Cubic: cubic_bezier_flatten(c.a,c.u,c.v,c.b,0.0005,&pts)
		case .Arc,.Circle:
			n := clamp(int(math.ceil(math.abs(c.v.x)*math.sqrt(draw_len(c.a-c.u)/0.004))),4,16384)
			for i in 1 ..< n { append(&pts,draw_eval(c,f64(i)/f64(n))) }
			append(&pts,c.b)
		}
		for i in 1 ..< len(pts) {
			a,b := pts[i-1],pts[i]
			if a.x>b.x { a,b=b,a }
			append(&edges,Stroke_Edge{a,b})
		}
	}
	slice.sort_by(edges[:],proc(a,b: Stroke_Edge)->bool { return a.a.x<b.a.x })
	for e,i in edges {
		for f in edges[i+1:] {
			if f.a.x>e.b.x { break }
			if max(f.a.y,f.b.y)<min(e.a.y,e.b.y) || min(f.a.y,f.b.y)>max(e.a.y,e.b.y) { continue }
			if e.a==f.a || e.a==f.b || e.b==f.a || e.b==f.b { continue }
			u,v := e.b-e.a,f.b-f.a
			if draw_cross(u,f.a-e.a)*draw_cross(u,f.b-e.a)<0 &&
			   draw_cross(v,e.a-f.a)*draw_cross(v,e.b-f.a)<0 { return true }
		}
	}
	return false
}

@(test)
test_offset_imports :: proc(t: ^testing.T) {
	for file,index in offset_files {
		for style in Draw_Join {
			for r in ([4]f64{0.05,0.2,1,5}) {
				for side in ([2]f64{1,-1}) {
					src,ok := vector_read_artwork(file,.Cut)
					testing.expect(t,ok && len(src)==(index==0 ? 207 : 1198))
					start := timer_start()
					out := draw_offset_at(src,{-1,-1},side,style,r)
					ms := timer_elapsed_ms(start)
					runs,open := draw_runs(out)
					if style == .Round && r == 0.2 {
						fmt.printf("%s side %g %.2fms %d edges %d rings area %.5f\n",file,side,ms,len(out),len(runs),draw_area2(out)*0.5)
						testing.expect_value(t,len(runs),3-index)
						target := index==0 ? 3144.12 : 2941.64
						if side<0 { target = index==0 ? 2913.01 : 2649.49 }
						testing.expect(t,math.abs(draw_area2(out)*0.5-target)<1)
					}
					testing.expect(t,len(open)==0)
					verify_offset_invariants(t,out)
					free_all(context.temp_allocator)
				}
			}
		}
	}
}

@(test)
test_offset_properties :: proc(t: ^testing.T) {
	seed := u32(123456)
	for trial in 0 ..< 108 {
		seed = 1664525*seed+1013904223
		w,h := 12+f64(seed%500)/10,14+f64((seed>>12)%500)/10
		src := [?]Draw_Curve{{a={0,0},b={w,0}},{a={w,0},b={w,h}},{a={w,h},b={0,h}},{a={0,h},b={0,0}}}
		for style in Draw_Join {
			for side in ([2]f64{1,-1}) {
				for r in ([2]f64{0.2,2}) {
					out := draw_offset_at(src[:],{-2,-2},side,style,r)
					verify_offset_invariants(t,out)
					want := (w+side*2*r)*(h+side*2*r)
					if side > 0 && style == .Round { want -= (4-math.PI)*r*r }
					if side > 0 && style == .Bevel { want -= 2*r*r }
					testing.expect(t,math.abs(draw_area2(out)/2-want)<0.001*want)
					for c in out {
						for j in 0 ..= 4 {
							p := draw_eval(c,f64(j)/4)
							d := f64(1e20)
							for f in src { d=min(d,point_to_segment_dist2d(p,f.a,f.b)) }
							testing.expect(t,d >= (style==.Bevel ? 0.707 : 1.0)*r-0.01 && d <= (style==.Corner ? 8.0 : 1.0)*r+0.01)
						}
					}
				}
			}
		}
		slice.reverse(src[:])
		for &c,i in src {
			if i%2==0 { c=draw_reverse(c) }
			c.a=rotate_vec2_cw_deg(c.a,f64(trial))+{10000,-10000}
			c.b=rotate_vec2_cw_deg(c.b,f64(trial))+{10000,-10000}
		}
		moved := draw_offset_at(src[:],{},1,.Round,0.2)
		verify_offset_invariants(t,moved)
		testing.expect(t,math.abs(draw_area2(moved)/2-(w*h+0.4*(w+h)+0.04*math.PI))<0.02)
		free_all(context.temp_allocator)
	}
}

@(test)
test_offset_svg_instances :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	data := `<svg width="20 MM" height="20mm" viewBox="0 0 20 20" xmlns:xlink="http://www.w3.org/1999/xlink">
	<defs><g id="box"><path d="M0 0 H2 V2 H0 L0 0.000001 Z"/></g></defs>
	<g visibility="hidden"><use href="#box"/><use visibility="visible" href="#box" x="1"/></g>
	<g transform="scale(0)"><use href="#box"/></g>
	<svg x="10" y="5" width="4" height="4" viewBox="0 0 2 2"><use xlink:href="#box"/></svg></svg>`
	out := make([dynamic]Draw_Curve,context.temp_allocator)
	testing.expect(t,svg_read(transmute([]u8)data,.Cut,&out))
	if !testing.expect(t,len(out)==8) { return }
	testing.expect(t,draw_len(out[0].a-{1,0})<1e-8 && draw_len(out[4].a-{10,5})<1e-8)
	testing.expect(t,math.abs(draw_area2(out[:])-40)<1e-7)
	verify_offset_invariants(t,out[:])
}

@(test)
test_clip_winding :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	edges: [8]Clip_Edge
	for set in 0 ..< 2 {
		x := i64(set*5)
		p := [4]Clip_Point{{x,0},{x+10,0},{x+10,10},{x,10}}
		for a,i in p { edges[set*4+i] = {a,p[(i+1)%4],set} }
	}
	for op in Clip_Op {
		areas := [4]int{150,50,50,100}
		for rule in Clip_Fill {
			area := 0
			for e in clip_boolean(edges[:],op,rule) { area += int(clip_cross(e.a,e.b)) }
			testing.expect_value(t,area,rule==.Negative ? 0 : 2*areas[int(op)])
		}
	}
}

@(test)
test_profile_branches :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src := [?]Draw_Curve{
		{kind=.Cubic,a={0,0},u={3,0},v={7,0},b={10,0}},
		{a={10,0},b={10,10}},{a={10,10},b={0,10}},{a={0,10},b={0,0}},
		{a={5,0},b={5,10}},{a={5,5},b={6,5}},{a={6,5},b={7,6}},
	}
	for p in ([2]Vec2_f64{{2,2},{8,3}}) {
		result := draw_profile(src[:],p)
		verify_offset_invariants(t,result)
		testing.expect(t,path_inside(result,p) && math.abs(draw_area2(result)-100)<0.0001)
	}
}

@(test)
test_offset_worker :: proc(t: ^testing.T) {
	app: App_State
	if !testing.expect(t,app_init(&app,true,2)) { return }
	defer app_destroy(&app)
	defer free_all(context.temp_allocator)
	src,ok := vector_read_artwork(offset_files[0],.Cut)
	if !testing.expect(t,ok) { return }
	app.draw = {tool=.Offset,mode=2,distance_mm=0.2,join=.Round}
	p := Vec2_f64{-1,-1}
	_,_,ready := draw_solve(&app,p,src)
	testing.expect(t,!ready)
	worker_pool_wait_idle(&app.pool)
	a,b,done := draw_solve(&app,p,src)
	testing.expect(t,done && len(a)>0 && len(b)>0)
	area := draw_area2(a)
	inner := draw_area2(b)
	app.draw.distance_mm = 1
	prev,_,pending := draw_solve(&app,p,src)
	testing.expect(t,!pending && draw_area2(prev)==area)
	app.draw.distance_mm = 0.5
	_,_,_ = draw_solve(&app,p,src)
	worker_pool_wait_idle(&app.pool)
	for _ in 0 ..< 2 {
		out,other,settled := draw_solve(&app,p,src)
		if settled {
			testing.expect(t,draw_area2(out)>area && draw_area2(other)<inner)
			return
		}
		worker_pool_wait_idle(&app.pool)
	}
	testing.expect(t,false,"latest offset did not settle")
}

@(test)
test_offset_sweep :: proc(t: ^testing.T) {
	// An L profile retains both arms throughout the sweep. Any sudden
	// disappearance, area reversal or disconnected loop is an error.
	data := `<svg width="40mm" height="40mm" viewBox="0 0 40 40"><path d="M0 0H32V14H14V32H0Z"/></svg>`
	for side in ([2]f64{1,-1}) {
		prev := f64(0)
		for i in 1 ..= 100 {
			src := make([dynamic]Draw_Curve,context.temp_allocator)
			testing.expect(t,svg_read(transmute([]u8)data,.Cut,&src))
			out := draw_offset_at(src[:],{-1,-1},side,.Round,f64(i)/20)
			verify_offset_invariants(t,out)
			area := draw_area2(out)
			testing.expect(t,i==1 || side*(area-prev)>0)
			prev = area
			free_all(context.temp_allocator)
		}
	}
}

@(test)
test_offset_nested :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	data := `<svg width="40mm" height="40mm" viewBox="0 0 40 40"><path d="M0 0H40V40H0L0 .005 M5 5H35V35H5Z M10 10H30V30H10Z"/></svg>`
	src := make([dynamic]Draw_Curve,context.temp_allocator)
	testing.expect(t,svg_read(transmute([]u8)data,.Cut,&src))
	out := draw_offset_at(src[:],{-1,-1},1,.Round,0.2)
	verify_offset_invariants(t,out)
	rings,loose := draw_runs(out)
	testing.expect(t,len(rings)==3 && len(loose)==0)
	holes := 0
	for ring in rings { if draw_area2(ring)<0 { holes += 1 } }
	testing.expect_value(t,holes,1)
	testing.expect(t,len(draw_offset_at(src[:4],{-1,-1},-1,.Round,21))==0)
	testing.expect(t,len(draw_profile(src[:],{-1,-1}))==0)
}

@(test)
test_offset_order :: proc(t: ^testing.T) {
	for pass in 0 ..< 3 {
		src,ok := vector_read_artwork(offset_files[1],.Cut)
		if !testing.expect(t,ok) { return }
		if pass==1 { slice.reverse(src) }
		if pass==2 {
			seed:=u32(456)
			for &c,i in src {
				seed=1664525*seed+1013904223
				j:=int(seed%u32(i+1))
				c,src[j]=src[j],c
			}
		}
		for &c,i in src { if i%2==0 { c=draw_reverse(c) } }
		for r in ([2]f64{0.2,10}) {
			out := draw_offset_at(src,{-1,-1},1,.Round,r)
			rings,loose := draw_runs(out)
			area := draw_area2(out)*0.5
			fmt.printf("order %d %g %d %g\n",pass,r,len(rings),area)
			testing.expect(t,len(rings)==2 && len(loose)==0 && math.abs(area-(r<1 ? 2941.64 : 8902.32))<1)
		}
		free_all(context.temp_allocator)
	}
}

@(test)
test_offset_merge :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src,ok := vector_read_artwork(offset_files[1],.Cut)
	if !testing.expect(t,ok) { return }
	copies: [2][dynamic]Draw_Curve
	for &part in copies { part.allocator=context.temp_allocator }
	for c in src { append(&copies[c.a.y<167 ? 0 : 1],c) }
	// Bound the first contact by sampling the two original copies.
	gap := f64(1e20)
	for a in copies[0] {
		for b in copies[1] {
			if draw_len(b.a-a.a)>gap+draw_len(b.b-b.a)+draw_len(a.b-a.a)+10 { continue }
			for i in 0 ..= 8 {
				q := draw_eval(a,f64(i)/8)
				gap=min(gap,draw_len(q-draw_eval(b,draw_near(b,q))),draw_len(q-b.a),draw_len(q-b.b))
			}
		}
	}
	fmt.printf("first contact %.5f mm\n",gap/2)
	for delta in ([2]f64{-0.1,0.1}) {
		r := gap*0.5+delta
		out := draw_offset_at(src,{-1,-1},1,.Round,r)
		rings,loose := draw_runs(out)
		testing.expect(t,len(rings)==(delta<0 ? 2 : 1) && len(loose)==0)
		verify_offset_invariants(t,out)
		for part in copies {
			separate := draw_offset_at(part[:],{-1,-1},1,.Round,r)
			verify_offset_invariants(t,separate)
			for c in separate {
				q := draw_eval(c,0.5)+draw_normal(c,0.5)*0.03
				if !path_inside(out,q) { testing.expect(t,false,"combined result lost material"); break }
			}
		}
	}
}

@(test)
test_offset_dense :: proc(t: ^testing.T) {
	app: App_State
	// Keep the deterministic two-lane suite and allow benchmarking with
	// the desktop worker count without opening a window.
	if !testing.expect(t,app_init(&app,!#config(OFFSET_DESKTOP,false),0)) { return }
	defer app_destroy(&app)
	defer free_all(context.temp_allocator)
	fmt.printf("offset workers %d\n",app.pool.lane_count)
	app.draw = {tool=.Offset,join=.Round}
	p := Vec2_f64{-1,-1}
	for size in ([3]int{0,50,100}) {
		src := make([dynamic]Draw_Curve,context.temp_allocator)
		if size==0 {
			curves,ok := vector_read_artwork(offset_files[1],.Cut)
			if !testing.expect(t,ok) { return }
			append(&src,..curves)
		} else {
			for axis in 0 ..< 2 {
				for i in 0 ..= size {
					for j in 0 ..< size {
						a,d := Vec2_f64{f64(i),f64(j)},Vec2_f64{0,1}
						if axis==1 { a,d=a.yx,d.yx }
						append(&src,Draw_Curve{a=a,b=a+d})
					}
				}
			}
		}
		for r in ([4]f64{1,5,25,100}) {
			app.draw.distance_mm = r
			start := timer_start()
			_,_,ready := draw_solve(&app,p,src[:])
			testing.expect(t,!ready)
			worker_pool_wait_idle(&app.pool)
			out,_,done := draw_solve(&app,p,src[:])
			fmt.printf("dense %d r %g %.3f ms %d curves\n",len(src),r,timer_elapsed_ms(start),len(out))
			testing.expect(t,done)
			verify_offset_invariants(t,out)
			if size>0 {
				want := f64(size*size)+4*r*f64(size)+math.PI*r*r
				testing.expect(t,math.abs(draw_area2(out)*0.5-want)<0.001*want)
			}
		}
		if size==0 {
			for style in Draw_Join {
				app.draw.join=style
				for r in ([8]f64{0.2,0.25,1,5,25,100,0.1,5}) {
					app.draw.distance_mm=r
					start:=timer_start()
					_,_,cached:=draw_solve(&app,p,src[:])
					worker_pool_wait_idle(&app.pool)
					out,_,ready:=draw_solve(&app,p,src[:])
					fmt.printf("svg %v %g %.3f ms %d curves\n",style,r,timer_elapsed_ms(start),len(out))
					testing.expect(t,!cached && ready)
					verify_offset_invariants(t,out)
					if r==0.25 {
						ref:=draw_offset_at(src[:],p,1,style,r,reference=true)
						verify_offset_invariants(t,ref)
						a,b:=offset_boundary_error(out,ref),offset_boundary_error(ref,out)
						fmt.printf("quarter %v max %.6f %.6f mm\n",style,a,b)
						testing.expect(t,max(a,b)<=0.02)
					}
				}
			}
			app.draw.join=.Round
		}
		when #config(OFFSET_TIMING,false) {
			for sweep in 0 ..< (size==0 ? 2 : 1) {
				for style in Draw_Join {
					app.draw.join = style
					samples: [100]f64
					for &ms,i in samples {
						r := sweep==0 ? 1+f64(i*37%100) : 0.2+0.018*f64(i*37%100)
						app.draw.distance_mm = r
						start := timer_start()
						_,_,cached := draw_solve(&app,p,src[:])
						worker_pool_wait_idle(&app.pool)
						out,_,ready := draw_solve(&app,p,src[:])
						ms = timer_elapsed_ms(start)
						if cached || !ready || len(out)==0 {
							fmt.printf("invalid sample %v %d %g\n",style,len(src),r)
							testing.expect(t,false)
							return
						}
					}
					slice.sort(samples[:])
					fmt.printf("%s %v %d p50 %.3f p95 %.3f p99 %.3f max %.3f ms\n",sweep==0 ? "warm" : "small",style,len(src),samples[49],samples[94],samples[98],samples[99])
				}
			}
			app.draw.join = .Round
		}
	}
}

// Each L has two round end caps, a square overlap on the inside
// and half a square added by the diagonal join. Test enough distinct
// runs to bypass the single-line and convex-polygon shortcuts.
@(test)
test_offset_bevel_elbows :: proc(t: ^testing.T) {
	for r in ([2]f64{1,5}) {
		src := make([dynamic]Draw_Curve,context.temp_allocator)
		for i in 0 ..< 16 {
			o := Vec2_f64{40*f64(i),0}
			append(&src,Draw_Curve{a=o,b=o+{20,0}},Draw_Curve{a=o+{20,0},b=o+{20,15}})
		}
		out := draw_offset_at(src[:],{-1,-1},1,.Bevel,r)
		verify_offset_invariants(t,out)
		rings,open := draw_runs(out)
		testing.expect(t,len(rings)==16 && len(open)==0)
		expected := 2*r*35+(math.PI-0.5)*r*r
		for ring in rings {
			testing.expect(t,math.abs(draw_area2(ring)*0.5-expected)<0.1*r)
		}
		for i in 0 ..< 16 {
			p := Vec2_f64{40*f64(i)+20,0}
			testing.expect(t,path_inside(out,p+{0.45*r,-0.45*r}))
			testing.expect(t,!path_inside(out,p+{0.6*r,-0.6*r}))
			testing.expect(t,path_inside(out,p+{-0.95*r,1.05*r}))
			testing.expect(t,!path_inside(out,p+{-1.05*r,1.05*r}))
			testing.expect(t,path_inside(out,p+{0,15+0.95*r}))
			testing.expect(t,!path_inside(out,p+{0.9*r,15+0.9*r}))
		}
		testing.expect(t,len(draw_offset_at(src[:],{-1,-1},-1,.Bevel,r))==0)
		free_all(context.temp_allocator)
	}
}

// Compare geometric boundaries in both directions. Different valid
// line, arc and cubic decompositions can have unequal primitive counts.
offset_boundary_error :: proc(src,dst: []Draw_Curve) -> f64 {
	boxes := make([]BBox2_f64,len(dst),context.temp_allocator)
	for c,i in dst { boxes[i]=draw_bounds(c) }
	worst := f64(0)
	for c in src {
		for j in 0 ..= 8 {
			q := draw_eval(c,f64(j)/8)
			best := f64(1)
			for box,i in boxes {
				if box.min.x>q.x+best || box.max.x<q.x-best || box.min.y>q.y+best || box.max.y<q.y-best { continue }
				f := dst[i]
				best=min(best,draw_len(draw_eval(f,draw_near(f,q))-q),draw_len(f.a-q),draw_len(f.b-q))
			}
			worst=max(worst,best)
		}
	}
	return worst
}

@(test)
test_offset_network_coverage :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	src:=make([dynamic]Draw_Curve,context.temp_allocator)
	for axis in 0 ..< 2 {
		for i in 0 ..= 6 {
			for j in 0 ..< 6 {
				a,d:=Vec2_f64{f64(i),f64(j)},Vec2_f64{0,1}
				if axis==1 { a,d=a.yx,d.yx }
				append(&src,Draw_Curve{a=a,b=a+d})
			}
		}
	}
	closed,open:=draw_runs(src[:])
	for style in Draw_Join {
		testing.expect(t,len(clip_solid_network(closed[:],open[:],0.49,style,nil))==0)
		for r in ([3]f64{0.5,2,10}) {
			got:=clip_solid_network(closed[:],open[:],r,style,nil)
			ref:=draw_offset_at(src[:],{-1,-1},1,style,r,reference=true)
			verify_offset_invariants(t,got)
			verify_offset_invariants(t,ref)
			a,b:=offset_boundary_error(got,ref),offset_boundary_error(ref,got)
			fmt.printf("network %v %g error %.6f %.6f\n",style,r,a,b)
			testing.expect(t,max(a,b)<0.02)
		}
	}
	// The missing perimeter segment must remain visible as a notch.
	ordered_remove(&src,2)
	closed,open=draw_runs(src[:])
	testing.expect(t,len(clip_solid_network(closed[:],open[:],1,.Round,nil))==0)
}

@(test)
test_offset_bevel_reference :: proc(t: ^testing.T) {
	for r in ([3]f64{0.2,5,100}) {
		for side in ([2]f64{1,-1}) {
			if side<0 && r>0.2 { continue }
			src,ok := vector_read_artwork(offset_files[1],.Cut)
			if !testing.expect(t,ok) { return }
			out := draw_offset_at(src,{-1,-1},side,.Bevel,r)
			ref := draw_offset_at(src,{-1,-1},side,.Bevel,r,reference=true)
			verify_offset_invariants(t,out)
			verify_offset_invariants(t,ref)
			stats :: proc(curves: []Draw_Curve) -> [3]int {
				rings,open := draw_runs(curves)
				holes := 0
				for ring in rings { if draw_area2(ring)<0 { holes+=1 } }
				return {len(rings),holes,len(open)}
			}
			want,got := stats(ref),stats(out)
			expected := [3]int{2,0,0}
			if r==5 { expected={4,2,0} }
			testing.expect_value(t,want,expected)
			testing.expect(t,want==got && got[0]>got[1] && got[2]==0)
			area := draw_area2(ref)
			testing.expect(t,area>0 && math.abs(draw_area2(out)-area)<0.001*area)
			a,b := offset_boundary_error(out,ref),offset_boundary_error(ref,out)
			fmt.printf("bevel r %g side %g topology %v reference %v max %.6f %.6f mm\n",r,side,got,want,a,b)
			testing.expect(t,max(a,b)<=0.02)
			free_all(context.temp_allocator)
		}
	}
}

@(test)
test_offset_far_joins :: proc(t: ^testing.T) {
	app: App_State
	if !testing.expect(t,app_init(&app,true,0)) { return }
	defer app_destroy(&app)
	for style in ([2]Draw_Join{.Corner,.Bevel}) {
		for r in ([3]f64{5,25,100}) {
			src,ok := vector_read_artwork(offset_files[1],.Cut)
			if !testing.expect(t,ok) { return }
			start := timer_start()
			app.draw = {tool=.Offset,join=style,distance_mm=r}
			_,_,_ = draw_solve(&app,{-1,-1},src)
			worker_pool_wait_idle(&app.pool)
			out,_,ready := draw_solve(&app,{-1,-1},src)
			testing.expect(t,ready)
			ms := timer_elapsed_ms(start)
			fmt.printf("far %v %g %.3f ms %d edges\n",style,r,ms,len(out))
			if style==.Bevel { testing.expect(t,app.vector_cache.artwork.solve.prepared.bevel_fast) }
			verify_offset_invariants(t,out)
			if r==5 {
				serial := draw_offset_at(src,{-1,-1},1,style,r)
				testing.expect_value(t,len(out),len(serial))
				testing.expect(t,math.abs(draw_area2(out)-draw_area2(serial))<1e-6)
			}
			free_all(context.temp_allocator)
			if ms>3000 { testing.expect(t,false,"wide join exceeded 3 s"); return }
		}
	}
}

@(test)
test_offset_wide :: proc(t: ^testing.T) {
	last := f64(0)
	for r in ([11]f64{0.2,0.49,0.5,0.51,5,10,25,50,100,110,180}) {
		src,ok := vector_read_artwork(offset_files[1],.Cut)
		if !testing.expect(t,ok) { return }
		box := clip_bounds(src)
		start := timer_start()
		out := draw_offset_at(src,{-1,-1},1,.Round,r)
		ms := timer_elapsed_ms(start)
		actual := clip_bounds(out)
		area := draw_area2(out)*0.5
		rings,open := draw_runs(out)
		fmt.printf("wide %g mm %.2f ms %d edges %d rings area %.4f bounds %v %v\n",r,ms,len(out),len(rings),area,actual.min-box.min,actual.max-box.max)
		testing.expect(t,area>last && len(open)==0)
		last = area
		for i in 0 ..< 2 {
			testing.expect(t,math.abs(actual.min[i]-box.min[i]+r)<0.02 && math.abs(actual.max[i]-box.max[i]-r)<0.02)
		}
		verify_offset_invariants(t,out)
		if r>=5 {
			// Independent distance check on original analytic curves.
			boxes := make([]BBox2_f64,len(src),context.temp_allocator)
			for c,i in src { boxes[i]=draw_bounds(c) }
			worst := f64(0)
			for c in out {
				for j in 0 ..< 5 {
					q := draw_eval(c,f64(j)/5)
					best := r+1
					for bounds,i in boxes {
						d := Vec2_f64{max(bounds.min.x-q.x,q.x-bounds.max.x,0),max(bounds.min.y-q.y,q.y-bounds.max.y,0)}
						if draw_dot(d,d)>best*best { continue }
						f := src[i]
						best=min(best,draw_len(draw_eval(f,draw_near(f,q))-q),draw_len(f.a-q),draw_len(f.b-q))
					}
					worst=max(worst,math.abs(best-r))
				}
			}
			fmt.printf("max error %g\n",worst)
			testing.expect(t,worst<0.02)
			for c in src { if !path_inside(out,c.a) { testing.expect(t,false,"lost source"); break } }
		}
		free_all(context.temp_allocator)
		if ms>2000 { testing.expect(t,false,"wide offset exceeded 2 s"); return }
	}
}

@(test)
test_offset_cost :: proc(t: ^testing.T) {
	for count in ([3]int{1,32,1250}) {
		src := make([]Draw_Curve,count*4,context.allocator)
		for i in 0 ..< count {
			o := Vec2_f64{f64(i%50)*20,f64(i/50)*20}
			p := [4]Vec2_f64{o,o+{10,0},o+{10,10},o+{0,10}}
			for a,j in p { src[4*i+j] = {a=a,b=p[(j+1)%4]} }
		}
		for pass in 0 ..< 2 {
			start := timer_start()
			out := draw_offset_at(src,{-1,-1},1,.Round,0.2)
			fmt.printf("Offset %d lines pass %d %.3f ms\n",len(src),pass,timer_elapsed_ms(start))
			rings,open := draw_runs(out)
			testing.expect(t,len(rings)==count && len(open)==0)
			free_all(context.temp_allocator)
		}
		delete(src)
	}
}

