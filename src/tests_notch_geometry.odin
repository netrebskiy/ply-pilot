package main

import "core:testing"

@(test)
notch_incomplete_trim :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	// The analytic face has an unmatched section crossing. No closed
	// interval can be inferred without independent coverage on that face.
	m := BRP0_Model{
		loops=[]BRP0_Loop{{coedge_count=1,is_outer=1}},
		coedges=[]BRP0_CoEdge{{edge_id=0}},
		edges=[]BRP0_Edge{{p0={0,0,0},p1={0,0,2}}},
		mesh_verts=[]BRP0_Mesh_Vertex{
			{pos={0,0,0}}, {pos={0,4,0}}, {pos={0,4,2}}, {pos={0,0,2}},
		},
		mesh_indices=[]u32{0,1,2,0,2,3},
	}
	f := BRP0_Face{loop_count=1}
	hits := make([dynamic]f64,context.temp_allocator)
	notch_sections(&m,f,{0,0,1},{0,1,0},{0,0,1},&hits)
	testing.expect_value(t,len(hits),0)
	f.mesh_index_count = 6
	notch_sections(&m,f,{0,0,1},{0,1,0},{0,0,1},&hits)
	if !testing.expect_value(t,len(hits),4) { return }
	testing.expect(t,hits[0]==0 && hits[1]==2 && hits[2]==2 && hits[3]==4)
	notch_sections(&m,f,{0,0,3},{0,1,0},{0,0,1},&hits)
	testing.expect_value(t,len(hits),0)
}

@(test)
notch_wall_geometry :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	// Keep the receiver (including both wall seams) identical in every
	// assembly. Vary only the solid(s) between its walls.
	source,err := brep_load_from_bytes(joint_sample(context.temp_allocator,open=true))
	if !testing.expect(t,err==.None) { return }
	Case :: struct {
		name: string,
		offset: Vec3_f64,
		left_end,right_start: f64,
		shape: enum { Thickness, Length, Separate },
		expected: bool,
	}
	for c in ([]Case{
		{"shared band",{},7,3,.Thickness,true},
		{"off-center shared band",{},1.5,1,.Thickness,true},
		{"disjoint bands",{},3,7,.Thickness,false},
		{"bands meet on one line",{},5,5,.Thickness,false},
		{"shared band along notch",{},7,3,.Length,true},
		{"disjoint bands along notch",{},3,7,.Length,false},
		{"bands meet along notch",{},5,5,.Length,false},
		{"asymmetric clearance limit",{0.05,0,0},7,3,.Thickness,true},
		{"only right wall",{0.15,0,0},7,3,.Thickness,false},
		{"only left wall",{-0.15,0,0},7,3,.Thickness,false},
		{"past the wall seams",{0,14,0},7,3,.Thickness,true},
		{"tangent to mouth",{0,34,0},7,3,.Thickness,false},
		{"no overlap through thickness",{0,0,-10},7,3,.Thickness,false},
		{"one wall each on separate solids",{},-1,1,.Separate,false},
		{"laminated panels sharing a seam",{},0,0,.Separate,true},
		{"laminated panels with air between",{},-0.05,0.05,.Separate,false},
		{"laminated panels interfering",{},0.05,-0.05,.Separate,false},
	}) {
		b: BRP0_Builder
		brep_builder_init(&b)
		for i in 0..<(c.shape==.Separate ? 2 : 1) {
			points := []Vec3_f64{
				{-20,9,0},{15,9,0},{15,9,c.right_start},{20,9,c.right_start},
				{20,9,10},{-15,9,10},{-15,9,c.left_end},{-20,9,c.left_end},
			}
			lo,hi := Vec3_f64{-20,-9,0}+c.offset,Vec3_f64{20,9,10}+c.offset
			delta,normal := Vec3_f64{0,-18,0},Vec3_f64{0,1,0}
			switch c.shape {
			case .Thickness:
				for &p in points { p += c.offset }
			case .Length:
				// Rotate the stepped profile so both axes are independently tested.
				for &p in points { p = {p.x,p.z,7-p.y} }
				delta,normal = {0,0,18},{0,0,-1}
				lo,hi = {-20,0,-2},{20,10,16}
			case .Separate:
				if i==0 { hi.x = c.left_end } else { lo.x = c.right_start }
				points = []Vec3_f64{{lo.x,9,0},{hi.x,9,0},{hi.x,9,10},{lo.x,9,10}}
			}
			append(&b.bodies,BRP0_Body{body_id=u32(i),face_start=u32(len(b.faces)),flags=BRP0_BODY_FLAG_SOLID,
			                           bbox_min=lo,bbox_max=hi,component_idx=max(u32),node_idx=max(u32)})
			joint_sample_sides(&b,points,delta)
			joint_sample_cap(&b,points,{},normal,true,false)
			joint_sample_cap(&b,points,delta,-normal,false,false)
			b.bodies[i].face_count = u32(len(b.faces))-b.bodies[i].face_start
		}
		edges := make([]u32,len(source.edges),context.temp_allocator)
		_ = brep_copy_branch_body(&b,&source,1,max(u32),max(u32),edges,nil)
		m,load_err := brep_load_from_bytes(brep_builder_serialize(&b,context.temp_allocator))
		if !testing.expect(t,load_err==.None,c.name) { return }
		r := Joint_Results{clearance=0.25}
		job := Joint_Job{model=&m,result=&r}
		joint_prepare(&job)
		// A re-export may reverse edge geometry without updating all the
		// coedge flags. Recover traversal from the shared vertices.
		for thickness in ([2]f64{14,0}) {
			if thickness==0 {
				for &edge in m.edges {
					if edge.p0.y == -9.2 && edge.p1.y == -9.2 { edge.p0,edge.p1 = edge.p1,edge.p0 }
				}
			}
			m.notch_edges = make([]bool,len(m.edges),context.temp_allocator)
			for face in m.faces[len(m.faces)-2:] {
				joint_check_notches(&job,m.loops[face.loop_start],thickness)
			}
			// Assert which edge was marked on each side, not just the count.
			closed_ends := 0
			for e,i in m.edges {
				floor := e.p0.y == -9.2 && e.p1.y == -9.2 && e.p0.x != e.p1.x
				if floor { closed_ends += 1 }
				testing.expect(t,m.notch_edges[i]==(floor && c.expected),c.name)
			}
			testing.expect_value(t,closed_ends,2)
		}
	}
}
