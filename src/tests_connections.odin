package main

import "core:testing"
import "core:fmt"
import "core:os"
import "core:slice"

@(test)
connections_panel :: proc(t: ^testing.T) {
	sc: Scenario
	if !scenario_begin(&sc,t,".build/out/connections") { return }
	a := &sc.app
	defer free_all(context.temp_allocator)
	defer app_destroy(a)
	path := os.get_env("PLY_GRAPH_PROJECT",context.temp_allocator)
	if path!="" { step(&sc,Cmd_Load_Project{path=path}) }
	else {
		step(&sc,Cmd_Load_Sample{"tab_contact"})
		step(&sc,Cmd_Select_All_Parts{})
		step(&sc,Cmd_Send_Flat{true})
	}
	if a.studio!=.Arrange { step(&sc,Cmd_Switch_Studio{.Arrange}) }
	step(&sc,Cmd_Clear_Selection{})
	step(&sc,Cmd_Open_View{panel_id=PANEL_NULL,view_kind=.Connections_Graph})
	pid,ti,_ := panel_find_view(a.panels,.Connections_Graph)
	id := a.panels.nodes[pid].tabs[ti].view_id
	a.panels.zoom_root = pid
	if !testing.expect(t,render_init_headless(&a.renderer,1200,720)) { return }
	frame :: proc(a: ^App_State,ev := UI_Input{}) {
		input := ev
		input.viewport_w,input.viewport_h,input.dt = 1200,720,0.016
		app_gui_frame(a,input)
	}
	cursor := a.undo_cursor
	if path=="" {
		frame(a)
		testing.expect(t,len(a.graphs[id].nodes)==2 && len(a.graphs[id].s.connections)==0)
		testing.expect(t,!a.tab_slots.valid && !a.instr.joints.valid)
	}
	step(&sc,Cmd_Scan_Connections{})
	testing.expect(t,a.undo_cursor==cursor)
	start := timer_start()
	frame(a)
	g := a.graphs[id]
	if !testing.expect(t,g!=nil) { return }
	if path!="" {
		fmt.println("Graph first frame ms, bytes, parts, pairs, fits, unresolved, scan",timer_elapsed_ms(start),g.uploaded,len(g.nodes),len(g.s.pairs),len(g.s.connections),g.s.unresolved,a.instr.joints.counts)
	}
	if !testing.expect(t,len(g.s.connections)>0) { return }
	located,notches,both := 0,0,0
	pick := 0

	stats: [6][4]int
	for c,i in g.s.connections {
		j := a.instr.joints.items[c.result]
		stats[int(j.kind)][int(len(g.marks[i][0].strokes)>0)+2*int(len(g.marks[i][1].strokes)>0)] += 1
		if len(g.marks[i][0].strokes)>0 && len(g.marks[i][1].strokes)>0 {
			located += 1
			if g.s.endpoints[c.b].role==.Notch { notches += 1 }
		}
	}
	for p,i in g.s.parts {
		incoming,outgoing := false,false
		for k in p.incident {
			c := g.s.connections[k]
			if g.s.endpoints[c.a].owner==i { outgoing = true } else { incoming = true }
			testing.expect(t,structure_other(&g.s,k,i).owner!=i)
		}
		if incoming && outgoing { both += 1 }
		if len(p.incident)>len(g.s.parts[pick].incident) { pick = i }
	}
	if path!="" { fmt.println("located,notches,both",located,notches,both,"pick",pick,stats) }
	frame(a)
	testing.expect(t,render_save_png(&a.renderer,app_resolve_out_path(a,"overview.png"),""))
	step(&sc,Cmd_Select_Flat{g.s.parts[pick].flat_id,false})
	frame(a)
	testing.expect(t,render_save_png(&a.renderer,app_resolve_out_path(a,"selected.png"),""))
	testing.expect(t,located>0)
	if path!="" {

		// Measure full frames, including UI uploads, without PNG readback.
		for pass in 0..<2 {
			times: [19]f64
			if pass==1 {
				n := &g.nodes[pick]
				f := n.shape.fill[len(n.shape.fill)/2]
				p := graph_point(g,pick,(f.lo+f.hi)*0.5)
				g.zoom,g.pan = 7,(g.center-p)*7
				frame(a)
			}
			for _,i in times {
				before := timer_start()
				if i%2==0 { _ = app_execute_command(a,Cmd_Clear_Selection{}) }
				else { _ = app_execute_command(a,Cmd_Select_Flat{g.s.parts[pick].flat_id,false}) }
				frame(a)
				times[i] = timer_elapsed_ms(before)
			}
			slice.sort(times[:])
			fmt.println("selection median, p95, rebuilt, edges, pairs, written, graph upload, UI upload",times[9],times[18],g.rebuilt,g.visited,g.pair_visits,g.bytes,g.uploaded,a.renderer.profile.ui_bytes)
			n := &g.nodes[pick]
			hit := Vec2{}
			for f in n.shape.fill {
				p := graph_point(g,pick,(f.lo+f.hi)*0.5)
				if rect_contains(g.rect,Vec2(p)) && graph_pick(g,p)==pick { hit = Vec2(p); break }
			}
			frame(a,{mouse_pos=hit,mouse_left_dn=true,mouse_left=true})
			if !testing.expect(t,g.drag==pick+1) { return }
			for _,i in times {
				before := timer_start()
				frame(a,{mouse_pos=hit+Vec2{f32(i),3},mouse_left=true})
				times[i] = timer_elapsed_ms(before)
			}
			slice.sort(times[:])
			fmt.println("drag median, p95, rebuilt, edges, pairs, written, graph upload, UI upload",times[9],times[18],g.rebuilt,g.visited,g.pair_visits,g.bytes,g.uploaded,a.renderer.profile.ui_bytes)
			frame(a,{key_count=1,keys={0={vk=VK_ESCAPE}}})
			testing.expect(t,n.pos==n.home)
			frame(a)
			fmt.println("stationary graph bytes",g.uploaded)
			frame(a,{mouse_middle_dn=true,mouse_middle=true,mouse_pos={600,350}})
			for _,i in times {
				before := timer_start()
				frame(a,{mouse_middle=true,mouse_pos={600+f32(i),350}})
				times[i] = timer_elapsed_ms(before)
			}
			slice.sort(times[:])
			fmt.println("pan median, p95, rebuilt, uploaded",times[9],times[18],g.rebuilt,g.uploaded)
			frame(a,{key_count=1,keys={0={vk=VK_ESCAPE}}})
		}
		// Isolate one real receiver and its neighbors in the in-memory layout.
		// The same completed assembly scan must survive the membership change.
		keep := make(map[u32]bool,context.temp_allocator)
		target := u32(0)
		for p,i in g.s.parts {
			if len(p.incident)<4 || len(p.incident)>10 { continue }
			has_notch := false
			clear(&keep)
			for k in p.incident {
				c := g.s.connections[k]
				if g.s.endpoints[c.b].owner==i && g.s.endpoints[c.b].role==.Notch { has_notch = true }
				keep[g.nodes[structure_other(&g.s,k,i).owner].group] = true
			}
			if !has_notch || len(keep)<3 { continue }
			target = p.flat_id
			keep[g.nodes[i].group] = true
			break
		}
		if target!=0 {
			_ = app_execute_command(a,Cmd_Clear_Selection{})
			for &it in a.vector_space.items {
				if it.kind==.Part && component_key(&it) not_in keep { it.selected = true }
			}
			a.selection.valid = false
			step(&sc,Cmd_Delete_Selected_Flats{})
			frame(a)
			testing.expect(t,render_save_png(&a.renderer,app_resolve_out_path(a,"neighborhood.png"),""))
			step(&sc,Cmd_Select_Flat{target,false})
			frame(a)
			testing.expect(t,render_save_png(&a.renderer,app_resolve_out_path(a,"receiver.png"),""))
		}
		return
	}
	c := g.s.connections[0]
	src,dst := g.s.endpoints[c.a].owner,g.s.endpoints[c.b].owner
	testing.expect(t,len(g.s.pairs)==1 && len(g.s.parts[src].incident)==1 && g.s.parts[dst].incident[0]==0)
	pixels := make([]u8,1200*720*4)
	defer delete(pixels)
	for i in ([3]int{src,dst,-1}) {
		if i>=0 { step(&sc,Cmd_Select_Flat{g.s.parts[i].flat_id,false}) } else { step(&sc,Cmd_Clear_Selection{}) }
		frame(a)
		if !testing.expect(t,render_read_image(&a.renderer,"","",pixels)) { return }
		for side,idx in ([2]int{src,dst}) {
			e := g.marks[0][idx].strokes[0]
			p := graph_point(g,side,(e.a+e.b)*0.5)
			found := false
			for y in int(p.y)-2..=int(p.y)+2 {
				for x in int(p.x)-2..=int(p.x)+2 {
					b := pixels[4*(y*1200+x):]
					if b[0]==250 && b[1]==186 && b[2]==81 { found = true }
				}
			}
			testing.expect(t,found)
		}
	}
	step(&sc,Cmd_Select_Flat{g.s.parts[dst].flat_id,false})
	step(&sc,Cmd_Select_Flat{g.s.parts[src].flat_id,true})
	frame(a)
	pa,pb := graph_path(g,0)
	frame(a,{mouse_pos=Vec2((pa+pb)*0.5)})
	testing.expect(t,len(g.expanded)==1 && g.hover==0 && g.nodes[src].selected && g.nodes[dst].selected)
	step(&sc,Cmd_Clear_Selection{})
	frame(a)
	testing.expect(t,len(g.expanded)==0 && g.hover<0)
	original := g.nodes[src].home
	hit := Vec2(graph_point(g,src,g.nodes[src].shape.center))
	frame(a,{mouse_pos=hit,mouse_left=true,mouse_left_dn=true})
	frame(a,{mouse_pos=hit+{24,30},mouse_left=true})
	testing.expect(t,g.nodes[src].pos!=original)
	frame(a,{key_count=1,keys={0={vk=VK_ESCAPE}}})
	testing.expect(t,g.nodes[src].pos==original && a.undo_cursor==cursor)
	step(&sc,Cmd_Select_Flat{g.s.parts[src].flat_id,false})
	step(&sc,Cmd_Duplicate_Selected_Flats{})
	frame(a)
	testing.expect(t,len(g.nodes)==2 && len(g.s.connections)==1)
	step(&sc,Cmd_Undo{})
	frame(a)
	testing.expect(t,len(g.nodes)==2 && len(g.s.connections)==1)
	// A second tab can share the same mouth. Reversing another fit must
	// not reverse the underlying pair or duplicate the shared endpoint.
	joints := []Joint{
		{tab=0,slot=1,tip=1,mouth=8},{tab=0,slot=1,tip=2,mouth=8},
		{tab=1,slot=0,tip=3,mouth=9},{tab=1,slot=0,kind=.cross_lap,tip=4,mouth=10},
		{tab=0,slot=1,status=.ambiguous},{tab=0,slot=1,status=.interference},
	}
	r := Joint_Results{items=joints}
	index := structure_build(&a.vector_space,app_get_snapshot(a),&r,context.temp_allocator)
	if !testing.expect(t,len(index.pairs)==1 && len(index.connections)==4) { return }
	testing.expect(t,index.connections[0].b==index.connections[1].b && !index.connections[3].directed)
	testing.expect(t,index.endpoints[index.connections[2].a].owner==dst && len(index.parts[src].incident)==4)
	step(&sc,Cmd_Remove_Flat{flat_id=g.s.parts[dst].flat_id})
	frame(a)
	testing.expect(t,len(g.s.connections)==0 && g.s.unresolved==1)
	step(&sc,Cmd_Undo{})
	frame(a)
	testing.expect(t,len(g.s.connections)==1)
}
