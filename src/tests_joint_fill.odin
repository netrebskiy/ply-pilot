package main

import "core:testing"

@(test)
slot_fill_geometry_test :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	vs := &app.vector_space
	vector_space_init(vs)
	defer vector_space_destroy(vs)
	pp := &vs.proj_pool
	// One split crosses the loop seam. Both are closer to the corner than
	// the radius, and the CAD vertices deviate slightly from the wall.
	split := [?]Vec2_f64{{0.0000008,0.126},{0,0},{8,0},{7.9999992,0.126},{8,3},{0,3}}
	tight := [?]Vec2_f64{{10,0},{18,0},{18,0.3},{10,0.3}}
	curved := [?]Vec2_f64{{30,0},{33,0},{0,33},{0,30}}
	segs := make([dynamic]Packed_Proj_Seg,context.temp_allocator)
	loops := make([dynamic]Packed_Proj_Loop,context.temp_allocator)
	for points in ([][]Vec2_f64{split[:],tight[:],curved[:]}) {
		append(&loops,Packed_Proj_Loop{seg_start=u32(len(segs)),seg_count=u32(len(points)),is_slot=1})
		for p,i in points { append(&segs,Packed_Proj_Seg{p0=p,p1=points[(i+1)%len(points)]}) }
	}
	segs[11] = effect_arc(curved[1],curved[2],{})
	segs[13] = effect_arc(curved[3],curved[0],{})
	id := proj_pool_intern_packed(pp,1,{},{max={33,33}},loops[:],segs[:],nil,nil)
	append(&vs.items,Flat_Item{id=3,kind=.Part,proj_id=id})
	d := effect_read(vs,0)
	append(&d.sets,Effect{id=1,set_id=1,filter=.Slots,enabled=true,radius=0.2})
	effect_save(vs,&d)
	if !testing.expect(t,effect_fill(&app,1) && effect_verify(vs)) { return }
	d = effect_read(vs,vs.effect_id)
	testing.expect_value(t,d.sets[0].count,u32(2))
	slot := proj_pool_slot(pp,vs.items[len(vs.items)-1].proj_id)
	for lp,k in pp.loops[pp.loop_start[slot]:][:pp.loop_count[slot]] {
		out := pp.segs[lp.seg_start:][:lp.seg_count]
		if k==1 {
			testing.expect(t,len(out)==4)
			for g,i in out { testing.expect(t,g.kind==0 && g.p0==tight[i]) }
			continue
		}
		testing.expect(t,len(out)==8)
		fillets,walls := 0,0
		for g,i in out {
			next := out[(i+1)%len(out)]
			testing.expect(t,draw_len(g.p1-next.p0)<1e-8)
			a,b := effect_slot_curve(g),effect_slot_curve(next)
			testing.expect(t,draw_len(draw_normal(a,1)-draw_normal(b,0))<1e-8)
			if g.kind!=1 { continue }
			testing.expect(t,draw_len(draw_eval(a,1)-g.p1)<1e-8)
			if abs(g.radius-0.2)<1e-8 { fillets+=1 }
			if g.center=={} && (g.radius==30 || g.radius==33) { walls+=1 }
		}
		testing.expect(t,fillets==4 && walls==(k==2 ? 2 : 0))
	}
}
