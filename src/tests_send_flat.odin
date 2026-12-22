package main

import "core:testing"
import "core:math"

@(test)
send_flat_imported_plate :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	b: BRP0_Builder
	brep_builder_init(&b)
	brep_append_plate_body(&b,"Plate",{},100,60,3.175,5,{},4)
	expected := b.faces[0].area
	b.faces[0].area,b.faces[1].area = 1760.72,1668.67
	b.coedges[1].is_opposed_to_edge = 1
	b.coedges[5].is_opposed_to_edge = 0
	// A small outer bevel exercises the skin area balance check.
	b.faces[3].normal,_ = normalize64({1,0,0.012})

	brep_append_plate_body(&b,"Scoop",{120,0,0},100,60,3.175,0,{},4)
	scoop := &b.faces[len(b.faces)-1]
	scoop.normal = {0,1,0}
	for idx in b.mesh_indices[scoop.mesh_index_start:][:scoop.mesh_index_count] {
		v := &b.mesh_verts[idx]
		if v.pos.z == 0 { v.pos.z = 2.52 }
	}

	a: App_State
	if !testing.expect(t,app_init(&a,true,1,nil,nil,".build/out",context.allocator)) { return }
	defer app_destroy(&a)
	if !testing.expect(t,app_execute_command(&a,Cmd_Ingest_Buffer{brep_builder_serialize(&b,context.temp_allocator),"plates"})) { return }
	snap := app_get_snapshot(&a)
	m := &snap.model
	ca := snap.comp_analysis[0]
	testing.expect(t,ca.lay_flattable)
	testing.expect_value(t,snap.comp_analysis[1].rejection,Plate_Rejection_Reason.Partial_Curved_Cut)
	for flip in ([2]bool{false,true}) {
		proj,err := project_component_flat(m,0,ca,flip)
		if !testing.expect(t,err == .None && len(proj.loops)==2) { return }
		testing.expect(t,math.abs(flat_skin_area(m,proj.face_id)-expected)<1e-6)
		size := proj.bbox.max-proj.bbox.min
		testing.expect(t,math.abs(size.x-100)<1e-6 && math.abs(size.y-60)<1e-6)
		hole := proj.loops[1].segments[0]
		testing.expect(t,!proj.loops[1].is_outer && hole.kind == .Circle && hole.radius == 5)
	}
	before := len(a.vector_space.items)
	testing.expect(t,app_execute_command(&a,Cmd_Select_All_Parts{}))
	testing.expect(t,app_execute_command(&a,Cmd_Send_Flat{}))
	testing.expect(t,a.flat_prompt.active && a.flat_prompt.invalid_count==1 && a.flat_prompt.valid_count==1)
	testing.expect_value(t,len(a.vector_space.items),before)
	testing.expect(t,app_execute_command(&a,Cmd_Send_Flat{skip_non_flat=true}))
	if !testing.expect_value(t,len(a.vector_space.items),before+1) { return }
	testing.expect_value(t,a.vector_space.items[before].source_comp_idx,u32(0))
	testing.expect(t,app_execute_command(&a,Cmd_Undo{}))
	testing.expect_value(t,len(a.vector_space.items),before)
}

@(test)
send_flat_tapered_slot :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	b: BRP0_Builder
	brep_builder_init(&b)
	append(&b.components,BRP0_Component{})
	append(&b.bodies,BRP0_Body{face_count=6})
	for width,i in ([2]f64{28.9005,28.7966}) {
		z := f64(i)*3.175
		append(&b.faces,BRP0_Face{origin={0,0,z},normal={0,0,2*f64(i)-1},u_axis={1,0,0},
		                         area=6000-width*3.175,loop_count=2,loop_start=u32(len(b.loops))})
		brep_append_rect_loop_to_face(&b,u32(i),-50,-30,50,30,z,true,true)
		brep_append_rect_loop_to_face(&b,u32(i),-width/2,0,width/2,3.175,z,false,false)
	}
	for n,i in ([4]Vec3_f64{{1,0,-0.01636},{0,-1,0},{-1,0,-0.01636},{0,1,0}}) {
		lid := u32(len(b.loops))
		append(&b.faces,BRP0_Face{normal=n,loop_start=lid,loop_count=1,area=i%2==0 ? 10.08 : 91.59})
		append(&b.loops,BRP0_Loop{coedge_start=u32(len(b.coedges)),coedge_count=2,is_outer=1})
		append(&b.coedges,BRP0_CoEdge{edge_id=4+u32(i)},BRP0_CoEdge{edge_id=12+u32(i)})
	}
	m := BRP0_Model{components=b.components[:],bodies=b.bodies[:],faces=b.faces[:],loops=b.loops[:],
	                coedges=b.coedges[:],edges=b.edges[:]}
	ca := brep_analyze_component(&m,0)
	testing.expect_value(t,ca.rejection,Plate_Rejection_Reason.Tapered_Slot)
	for width,i in ([2]f64{28.7966,28.9005}) {
		testing.expect(t,math.abs(ca.opening_mm[i]-width)<1e-6)
		p,err := project_planar_face(&m,u32(1-i))
		if !testing.expect(t,err == .None && len(p.loops)==2) { return }
		e := p.loops[1].segments[1]
		testing.expect(t,math.abs(math.abs(e.p1.x-e.p0.x)-width)<1e-6)
		_,blocked := project_component_flat(&m,0,ca,i==1)
		testing.expect(t,blocked != .None)
	}
}

RAIL_OUTLINE :: [12]Vec3_f64{
	{0,0,0},{32.3198,0,0},{32.3198,1.9125,0},{29.3198,1.9125,0},
	{29.3198,5.0875,0},{26.1448,5.0875,0},{26.1448,1.9125,0},{13.175,1.9125,0},
	{13.175,5.0875,0},{10,5.0875,0},{10,1.9125,0},{0,1.9125,0},
}

rail_fixture :: proc(rotated: bool) -> []u8 {
	b: BRP0_Builder
	brep_builder_init(&b)
	off,n := brep_builder_add_string(&b,"Rail")
	append(&b.components,BRP0_Component{name_offset=off,name_len=n,token_offset=off,token_len=n,
	                                     visible_qty=2,flags=BRP0_COMP_FLAG_LEAF})
	for bid in 0..<u32(2) {
		append(&b.nodes,BRP0_Node{parent_node=max(u32),display_body_id=bid,name_offset=off,name_len=n,flags=BRP0_NODE_FLAG_LEAF})
		delta := Vec3_f64{0,10*f64(bid),0}
		h := Vec3_f64{0,0,3.175}
		points := RAIL_OUTLINE
		if rotated {
			for &p in points { p = p.zxy }
			h = h.zxy
		}
		for &p in points { p += delta }
		size := Vec3_f64{32.3198,5.0875,3.175}
		if rotated { size = size.zxy }
		append(&b.bodies,BRP0_Body{body_id=bid,node_idx=bid,face_start=u32(len(b.faces)),face_count=14,
		                           bbox_min=delta,bbox_max=delta+size,name_offset=off,name_len=n,flags=BRP0_BODY_FLAG_SOLID})
		for i in 0..<14 {
			j := rotated ? 13-i : i
			fid,lid,start := u32(len(b.faces)),u32(len(b.loops)),u32(len(b.mesh_indices))
			f := BRP0_Face{body_id=bid,loop_start=lid,loop_count=1,mesh_index_start=start}
			if j < 12 {
				p,q := points[j],points[(j+1)%12]
				f.origin = p
				f.normal,_ = normalize64(cross64(q-p,h))
				f.u_axis,_ = normalize64(q-p)
				f.area = length64(q-p)*3.175
				brep_append_quad_loop(&b,fid,{p,q,q+h,p+h},true)
				brep_add_quad_mesh(&b,p,q,q+h,p+h,f.normal,fid,bid)
			} else {
				z := j==12 ? h : Vec3_f64{}
				f.origin = delta+z
				f.normal = (j==12 ? h : -h)/3.175
				f.u_axis,_ = normalize64(points[1]-points[0])
				f.area = 32.3198*1.9125+2*3.175*3.175
				append(&b.loops,BRP0_Loop{face_id=fid,coedge_start=u32(len(b.coedges)),coedge_count=12,is_outer=1})
				for k in 0..<12 {
					a := j==12 ? k : 11-k
					c := j==12 ? (k+1)%12 : (22-k)%12
					append(&b.coedges,BRP0_CoEdge{edge_id=u32(len(b.edges)),loop_id=lid})
					append(&b.edges,BRP0_Edge{p0=points[a]+z,p1=points[c]+z,curve_type=u32(Curve_Type.Line)})
				}
				for rect in ([3][4]int{{0,1,2,11},{6,3,4,5},{10,7,8,9}}) {
					r := rect
					if j==13 { r = {rect[3],rect[2],rect[1],rect[0]} }
					brep_add_quad_mesh(&b,points[r[0]]+z,points[r[1]]+z,points[r[2]]+z,points[r[3]]+z,f.normal,fid,bid)
				}
			}
			f.v_axis = cross64(f.normal,f.u_axis)
			f.mesh_index_count = u32(len(b.mesh_indices))-start
			append(&b.faces,f)
		}
	}
	return brep_builder_serialize(&b,context.temp_allocator)
}

check_rail_cut :: proc(t: ^testing.T, vs: ^Vector_Space_State, it: Flat_Item, y_sign: f64) {
	pp := &vs.proj_pool
	k := proj_pool_slot(pp,it.proj_id)
	if !testing.expect(t,k >= 0 && pp.loop_count[k] == 1) { return }
	lp := pp.loops[pp.loop_start[k]]
	if !testing.expect(t,lp.seg_count == 12 && lp.is_outer != 0 && lp.layer == u8(Proj_Layer.Cut)) { return }
	edges := pp.segs[lp.seg_start:][:lp.seg_count]
	area: f64
	for e in edges { area += e.p0.x*e.p1.y-e.p0.y*e.p1.x }
	testing.expect(t,abs(abs(area)/2-(32.3198*1.9125+2*3.175*3.175)) < 1e-8)
	points := RAIL_OUTLINE
	for p,i in points {
		q := points[(i+1)%12]
		a := Vec2_f64{p.x,y_sign*p.y}
		b := Vec2_f64{q.x,y_sign*q.y}
		found := false
		for e in edges {
			if (score_pt_near(e.p0,a) && score_pt_near(e.p1,b)) || (score_pt_near(e.p0,b) && score_pt_near(e.p1,a)) { found = true }
		}
		testing.expectf(t,found,"missing rail edge %v to %v",a,b)
	}
}

@(test)
send_flat_rail :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	for rotated in ([2]bool{false,true}) {
		s: Scenario
		if !scenario_begin(&s,t,".build/out/rail") { return }
		defer app_destroy(&s.app)
		step(&s,Cmd_Ingest_Buffer{rail_fixture(rotated),"rails"})
		snap := app_get_snapshot(&s.app)
		if snap == nil { return }
		ca := snap.comp_analysis[0]
		testing.expect_value(t,ca.thickness_mm,f64(3.175))
		for plate,i in snap.plate_frames {
			testing.expect_value(t,plate.origin.w,f32(3.175))
			for f,j in snap.model.faces[14*i:][:14] {
				skin := rotated ? j < 2 : j >= 12
				testing.expect(t,abs(dot64(f.normal,Vec3_f64(plate.axis.xyz))) == (skin ? 1 : 0))
			}
		}
		when #config(INTEGRATION,true) {
			if !rotated {
				check_material :: proc(t: ^testing.T, a: ^App_State, samples: [5][2]int) {
					pixels := make([]u8,1200*720*3,context.temp_allocator)
					if !testing.expect(t,render_read_image(&a.renderer,"","",pixels)) { return }
					// Both tab interiors, then light/dark/light plies across the long wall.
					for xy,j in samples {
						rgb := pixels[(xy.y*1200+xy.x)*3:][:3]
						ok := j < 2 ? rgb[2] > 150 : (j == 3 ? rgb[0] < 155 && rgb[0] > 100 : rgb[0] > 165 && rgb[2] < 130)
						testing.expectf(t,ok,"rail material at %v: %v",xy,rgb)
					}
				}
				step(&s,Cmd_Set_Camera{-80,55,42})
				step(&s,Cmd_Render_PNG{"top.png",1200,720,""})
				check_material(t,&s.app,{{144,120},{256,135},{144,143},{144,148},{144,152}})
				step(&s,Cmd_Set_Camera{-80,-55,42})
				step(&s,Cmd_Render_PNG{"bottom.png",1200,720,""})
				check_material(t,&s.app,{{132,155},{244,140},{144,120},{144,125},{144,129}})
			}
		}
		vs := &s.app.vector_space
		i := len(vs.items)
		step(&s,Cmd_Select_Part{1,false})
		step(&s,Cmd_Send_Flat{})
		if !testing.expect_value(t,len(vs.items),i+1) { return }
		id := vs.items[i].id
		for face in ([2]u32{ca.default_back_face,ca.default_front_face}) {
			testing.expect_value(t,vs.items[i].source_face_id,face)
			check_rail_cut(t,vs,vs.items[i],face == ca.default_back_face ? 1 : -1)
			step(&s,Cmd_Flip_Flat_Side{id})
		}
		step(&s,Cmd_Undo{})
		testing.expect_value(t,vs.items[i].source_face_id,ca.default_front_face)
		step(&s,Cmd_Set_Flat_Face{id,14+ca.default_back_face})
		testing.expect_value(t,vs.items[i].source_face_id,ca.default_back_face)
		step(&s,Cmd_Select_Flat{id,false})
		step(&s,Cmd_Begin_Flat_Face_Select{})
		step(&s,Cmd_Set_Flat_Face{id,14+ca.default_front_face})
		step(&s,Cmd_Stop_Flat_Face_Select{cancel=true})
		testing.expect_value(t,vs.items[i].source_face_id,ca.default_back_face)
		step(&s,Cmd_Duplicate_Selected_Flats{})
		if !testing.expect_value(t,len(vs.items),i+2) { return }
		step(&s,Cmd_Set_Flat_Transform{vs.items[i+1].id,{73,41},37})
		step(&s,Cmd_Set_Flat_Transform{id,{20,20},0})
		step(&s,Cmd_Clear_Selection{})
		step(&s,Cmd_Draw{action=.Layer,layer=.Engrave})
		step(&s,Cmd_Draw{action=.Tool,tool=.Circle})
		step(&s,Cmd_Draw{action=.Point,p={31,22},free=true})
		step(&s,Cmd_Draw{action=.Point,p={31.5,22},free=true})
		step(&s,Cmd_Clear_Selection{})
		if !testing.expect_value(t,len(vs.curves),1) { return }
		art := art_to_draw(vs,&vs.curves[0])
		// Recreate an older direct face pick with the original false flag.
		p,err := project_planar_face(&snap.model,ca.default_front_face)
		if !testing.expect(t,err == .None) { return }
		pid := proj_pool_intern(&vs.proj_pool,p,snap)
		for &it in vs.items[i:] { it.proj_id,it.source_face_id = pid,ca.default_front_face }
		step(&s,Cmd_Save_Project{path="rail.plyp"})
		step(&s,Cmd_Load_Project{path="rail.plyp"})
		testing.expect(t,!vs.items[i].flipped_side && vs.items[i].source_face_id==ca.default_front_face)
		for face in ([2]u32{ca.default_back_face,ca.default_front_face}) {
			step(&s,Cmd_Flip_Flat_Side{id})
			for it in vs.items[i:] {
				testing.expect_value(t,it.source_face_id,face)
				check_rail_cut(t,vs,it,face == ca.default_front_face ? 1 : -1)
			}
		}
		testing.expect_value(t,vs.items[i].proj_id,pid)
		step(&s,Cmd_Ingest_Buffer{rail_fixture(!rotated),"rails"})
		step(&s,Cmd_Show_All{})
		step(&s,Cmd_Select_Part{1,false})
		step(&s,Cmd_Send_Flat{})
		for sign,j in ([3]f64{1,-1,1}) {
			if j > 0 { step(&s,Cmd_Flip_Flat_Side{id}) }
			for it in vs.items[i:] { check_rail_cut(t,vs,it,sign) }
		}
		if !testing.expect_value(t,len(vs.curves),1) { return }
		testing.expect(t,art_to_draw(vs,&vs.curves[0]) == art)
		testing.expect(t,vs.items[i].pos_mm == Vec2_f64{20,20} && vs.items[i].rot_deg == 0)
		testing.expect(t,vs.items[i+1].pos_mm == Vec2_f64{73,41} && vs.items[i+1].rot_deg == 37)
	}
}

@(test)
send_flat_bar :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	b: BRP0_Builder
	brep_builder_init(&b)
	append(&b.components,BRP0_Component{})
	append(&b.bodies,BRP0_Body{face_count=6})
	brep_append_box_faces(&b,0,0,0,0,32,5,3)
	// A small recessed patch must not displace the larger pair on a plain bar.
	append(&b.faces,BRP0_Face{origin={1,1,2},normal={0,0,1},u_axis={1,0,0},area=0.01,loop_start=6,loop_count=1})
	brep_append_rect_loop_to_face(&b,6,1,1,1.1,1.1,2,true,true)
	m := BRP0_Model{components=b.components[:],bodies=b.bodies[:],faces=b.faces[:],loops=b.loops[:],
	                coedges=b.coedges[:],edges=b.edges[:]}
	for count in 6..=7 {
		m.bodies[0].face_count = u32(count)
		ca := brep_analyze_component(&m,0)
		testing.expect(t,ca.lay_flattable && ca.thickness_mm == 3 && ca.default_front_face == 0)
	}
}
