package main

import "core:fmt"
import "core:slice"
import "core:testing"

// Opt in with -define:NOTCH_MODEL=true and a scratch copy at
// .build/out/notch_review.plyp. No project is ever saved by this test.
when #config(NOTCH_MODEL,false) {
	@(test)
	integration_notch_model :: proc(t: ^testing.T) {
		review_notch_model(t)
	}
}

// Key the unmodified cut in component space. A placement, pool index,
// loop start or edge direction can change without changing the notch.
Review_Edge :: struct {
	group: u32,
	a,b: Vec2_f64,
}

review_notches :: proc(vs: ^Vector_Space_State) -> map[Review_Edge]u8 {
	result := make(map[Review_Edge]u8,context.allocator)
	seen := make(map[u32]bool,context.temp_allocator)
	sources := effect_sources(vs)
	pp := &vs.proj_pool
	for &it in vs.items {
		if it.kind!=.Part || it.stale || it.detached || it.diff_kind==.Removed || flat_item_has_pending_proj(&it) { continue }
		key := component_key(&it)
		if seen[key] { continue }
		seen[key] = true
		id := sources[it.proj_id]
		slot := proj_pool_slot(pp,id!=0 ? id : it.proj_id)
		if slot<0 { continue }
		for lp in pp.loops[pp.loop_start[slot]:][:pp.loop_count[slot]] {
			if !tab_outer(lp) { continue }
			for g in pp.segs[lp.seg_start:][:lp.seg_count] {
				if g.is_notch==0 { continue }
				a,b := g.p0,g.p1
				if a.x>b.x || a.x==b.x && a.y>b.y { a,b = b,a }
				result[Review_Edge{key,a,b}] = g.is_notch
			}
		}
	}
	return result
}

// Normal project loading refreshes the old automatic bit, so capture
// the author's saved flags independently before invoking the command.
review_saved_notches :: proc(t: ^testing.T) -> map[Review_Edge]u8 {
	raw := project_map(".build/out/notch_review.plyp")
	if !testing.expect(t,raw.data!=nil,"Missing scratch project") { return nil }
	defer project_unmap(raw)
	vs: Vector_Space_State
	vector_space_init(&vs)
	defer vector_space_destroy(&vs)
	versions: Version_Store
	version_store_init(&versions)
	defer version_store_destroy(&versions)
	res,ok := plyp_parse_and_unpack(raw.data,&vs,&versions,context.allocator)
	if !testing.expect(t,ok) { return nil }
	defer delete(res.blobs)
	vs.effect_id = effect_meta_id(res.meta)
	return review_notches(&vs)
}

review_notch_model :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	saved := review_saved_notches(t)
	defer delete(saved)
	if !testing.expect(t,len(saved)>0,"Expected saved notch labels") { return }
	s: Scenario
	if !scenario_begin(&s,t,".build/out") { return }
	defer app_destroy(&s.app)
	vs := &s.app.vector_space
	cli(&s,"load_project notch_review.plyp")
	step(&s,Cmd_Clear_Selection{})
	if testing.failed(t) { return }
	loaded := review_notches(vs)
	defer delete(loaded)
	for edge,flag in saved {
		if flag & SLOT_OVERRIDE!=0 { testing.expect_value(t,loaded[edge] & 3,flag & 3) }
	}
	step(&s,Cmd_Detect_Tab_Slots{JOINT_DEFAULT_CLEARANCE})
	if !testing.expect(t,!s.app.tab_slots.scoped) { return }
	full := review_notches(vs)
	// The two rounded posts on sheet G must each expose both flanks
	// and the crown under one unselected Tabs reference.
	cli(&s,"tab_mode on")
	found := [2]bool{}
	posts: [2]Slot_Target
	for target,i in s.app.slot_targets {
		group := component_key(&vs.items[target.item])
		if group!=528 && group!=529 || i<2 { continue }
		first,mid := s.app.slot_targets[i-2],s.app.slot_targets[i-1]
		if first.ref!=target.ref || mid.ref!=target.ref { continue }
		testing.expect(t,!target.marked && abs(draw_len(mid.a-mid.b)-2)<JOINT_EPS)
		for flank in ([2]Slot_Target{first,target}) {
			testing.expect(t,slot_pick(&s.app,(flank.a+flank.b)*0.5,JOINT_EPS)==target.ref)
		}
		found[group-528] = true
		posts[group-528] = target
	}
	testing.expect(t,found[0] && found[1])
	cli(&s,"tab_mode off")
	defer delete(full)
	common,missing,extra,overrides := 0,0,0,0
	// Reviewed automatic verdicts in the numbered sheet order.
	Known :: struct { group: u32, a,b: Vec2_f64, automatic: bool }
	review := []Known{
		{407,{-10.7958,0.3250},{40.3874,0.3250},true},
		{472,{-11.9269,-2.9108},{3.5985,-2.9108},false},
		{476,{-3.0597,9.4173},{0.1153,9.4173},true},
		{491,{3.5263,-14.3250},{6.8250,-14.3250},false},
		{495,{96.8250,-4.6198},{100.0000,-4.6198},true},
		{507,{-42.0000,-4.5859},{-38.8250,-4.5859},true},
		{508,{-37.5875,-29.0161},{-34.4125,-29.0161},true},
		{530,{26.8265,3.7190},{30.2054,2.5510},true},
		{533,{-34.6493,-21.4750},{-34.6493,-18.3000},true},
		{533,{-30.5000,-28.0750},{-30.5000,-24.7000},true},
		{533,{30.5000,-28.0750},{30.5000,-24.7000},true},
		{533,{34.6493,-21.4750},{34.6493,-18.3000},true},
		{535,{-31.4811,-25.0000},{-31.4811,-3.7856},true},
		{536,{-5.5875,-52.5910},{-5.5875,-25.0000},false},
		{536,{-2.4125,-52.5910},{-2.4125,-25.0000},false},
	}
	checked: [15]bool
	edges := make([dynamic]Review_Edge,context.temp_allocator)
	for edge in saved { append(&edges,edge) }
	for edge in full { if edge not_in saved { append(&edges,edge) } }
	slice.sort_by(edges[:],proc(x,y: Review_Edge) -> bool {
		if x.group!=y.group { return x.group<y.group }
		if x.a.x!=y.a.x { return x.a.x<y.a.x }
		if x.a.y!=y.a.y { return x.a.y<y.a.y }
		if x.b.x!=y.b.x { return x.b.x<y.b.x }
		return x.b.y<y.b.y
	})
	for edge in edges {
		flag := saved[edge]
		if flag & SLOT_OVERRIDE!=0 { overrides += 1 }
		manual,automatic := flag & 1!=0,slot_auto(full[edge])!=0
		if manual && automatic { common += 1 }
		known := false
		for entry,i in review {
			if entry.group!=edge.group || draw_len(entry.a-edge.a)>=JOINT_EPS || draw_len(entry.b-edge.b)>=JOINT_EPS { continue }
			testing.expect_value(t,automatic,entry.automatic)
			testing.expect_value(t,full[edge] & 1!=0,entry.automatic)
			checked[i],known = true,true
			break
		}
		if manual==automatic { continue }
		if manual { missing += 1 } else { extra += 1 }
		testing.expect(t,known,"Unexpected disagreement on the Atakebune reference")
		fmt.printf("%s only group=%d width=%.4f (%.4f,%.4f) to (%.4f,%.4f) override=%t\n",
		           manual ? "Saved" : "Automatic",edge.group,draw_len(edge.b-edge.a),
		           edge.a.x,edge.a.y,edge.b.x,edge.b.y,flag & SLOT_OVERRIDE!=0)
	}
	fmt.printf("Notches shared=%d saved_only=%d automatic_only=%d manual_flags=%d\n",common,missing,extra,overrides)
	for present in checked { testing.expect(t,present,"Missing reviewed edge") }
	if !testing.expect(t,common==153 && missing==3 && extra==8,"Unexpected Atakebune counts") { return }
	// Give the scoped scan a different starting point so a no-op or
	// accidentally refreshing the entire assembly can be observed.
	step(&s,Cmd_Detect_Tab_Slots{0})
	strict := review_notches(vs)
	defer delete(strict)
	group := max(u32)
	for edge,flag in full {
		if slot_auto(flag)!=slot_auto(strict[edge]) { group = min(group,edge.group) }
	}
	if group==max(u32) {
		for edge,flag in full { if slot_auto(flag)!=0 { group = min(group,edge.group) } }
	}
	for &it in vs.items {
		if it.kind!=.Part || component_key(&it)!=group { continue }
		step(&s,Cmd_Select_Flat{it.id,false})
		break
	}
	for scoped in ([2]bool{true,false}) {
		if !scoped { step(&s,Cmd_Clear_Selection{}) }
		step(&s,Cmd_Detect_Tab_Slots{JOINT_DEFAULT_CLEARANCE})
		testing.expect_value(t,s.app.tab_slots.scoped,scoped)
		again := review_notches(vs)
		defer delete(again)
		expected := 0
		for edge,flag in full {
			if scoped && edge.group!=group { continue }
			testing.expect_value(t,again[edge],flag)
			expected += 1
		}
		if scoped {
			for edge,flag in strict {
				if edge.group==group { continue }
				testing.expect_value(t,again[edge],flag)
				expected += 1
			}
		}
		testing.expect_value(t,len(again),expected)
	}
	// A manual override must remain reachable even after the contact test
	// changes. Reset should leave exactly the automatic set on every part.
	cli(&s,"notch_mode on")
	cli(&s,"reset_notches")
	reset := review_notches(vs)
	defer delete(reset)
	for edge,flag in reset {
		if flag!=1 { fmt.printf("Unreset group=%d %v to %v flag=%d\n",edge.group,edge.a,edge.b,flag) }
		testing.expect_value(t,flag,u8(1))
		testing.expect_value(t,slot_auto(full[edge]),u8(1))
	}
	testing.expect_value(t,len(reset),common+extra)
	cli(&s,"notch_mode off")
	for post in posts {
		step(&s,Cmd_Select_Flat{post.ref.flat_id,false})
		cli(&s,"tab_mode on")
		step(&s,Cmd_Edit_Slots{point=(post.a+post.b)*0.5,tolerance=JOINT_EPS,action=.Add})
		cli(&s,"tab_mode off")
		d := effect_read(vs,vs.effect_id)
		for e in d.sets {
			if e.group==component_key(&vs.items[post.item]) && e.bump && !e.notch && e.automatic {
				step(&s,Cmd_Effect{action=.Style,id=e.id,value={crush=true}})
				break
			}
		}
		pp := &vs.proj_pool
		slot := proj_pool_slot(pp,vs.items[post.item].proj_id)
		ribs := 0
		for lp in pp.loops[pp.loop_start[slot]:][:pp.loop_count[slot]] {
			if !tab_outer(lp) { continue }
			for g in pp.segs[lp.seg_start:][:lp.seg_count] {
				if g.kind==1 && abs(g.radius-0.15)<JOINT_EPS { ribs += 1 }
			}
		}
		testing.expect(t,ribs>=2,"Missing crush ribs on the rounded post")
	}
}
