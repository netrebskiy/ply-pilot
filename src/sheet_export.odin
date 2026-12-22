package main

import "core:fmt"


Sheet_Inks :: struct {
	colors: [Sheet_Role]string,
	configured: bool,
	lb: ^LB_Writer,
	guides: bool,
	label_ids: map[u32]bool,
}
svg_inks :: proc(colors: ^Sheet_Colors = nil) -> Sheet_Inks {
	inks := Sheet_Inks{colors={.Sheets="#2563EB",.Outlines="#000000",.Slots="#FFD600",
	                        .Holes="#FF8000",.Scores="#16A34A",.Engrave="#9333EA",.Artwork_Cut="#000000",.Labels="#DC2626"}}
	if colors != nil {
		inks.configured = true
		for role in Sheet_Role { inks.colors[role] = fmt.tprintf("#%06X",LIGHTBURN_RGB[colors[role]]) }
	}
	return inks
}

operation_role :: proc(op: Proj_Layer) -> Sheet_Role {
	switch op {
	case .Cut: return .Artwork_Cut
	case .Score: return .Scores
	case .Engrave: return .Engrave
	}
	return .Scores
}

// Test in sheet coordinates, including rotated sheets. The same clearance
// convention is used when planning an ID and when exporting its parent.
sheet_contains_rect :: proc(vs: ^Vector_Space_State,sh: ^Flat_Item,center,half: Vec2_f64,angle: f64) -> (inside,overlap: bool) {
	pos,rot := flat_item_world_pose(vs,sh)
	h := sh.size_mm*0.5
	d := rotate_vec2_cw_deg(center-pos-h,-rot)
	u := rotate_vec2_cw_deg({1,0},angle-rot)
	r := Vec2_f64{abs(u.x)*half.x+abs(u.y)*half.y,abs(u.y)*half.x+abs(u.x)*half.y}
	inside = abs(d.x)+r.x <= h.x+1e-3 && abs(d.y)+r.y <= h.y+1e-3
	overlap = abs(d.x)<h.x+r.x && abs(d.y)<h.y+r.y &&
	          abs(draw_dot(d,u))<half.x+abs(u.x)*h.x+abs(u.y)*h.y &&
	          abs(draw_cross(u,d))<half.y+abs(u.y)*h.x+abs(u.x)*h.y
	return
}

sheet_export_item :: proc(job: ^Export_Job,it: ^Flat_Item) -> bool {
	vs := &job.vs
	if it.ephemeral || it.kind == .Group || it.missing { return false }
	if it.kind == .Sheet { return true }
	if it.kind == .Part {
		if it.overhang_warn { job.crossing += 1; return false }
		if it.host_sheet_id != FLAT_ITEM_NONE { return true }
		job.excluded += 1
		return false
	}
	owner := FLAT_ITEM_NONE
	if i := vector_space_find_by_id(vs,it.parent_id); i>=0 {
		parent := &vs.items[i]
		if parent.kind == .Sheet {
			owner = parent.id
		} else if parent.kind == .Part {
			owner = parent.host_sheet_id
			if owner == FLAT_ITEM_NONE || parent.missing { return false }
		}
	}
	pos,deg := flat_item_world_pose(vs,it)
	half := flat_item_local_size_mm(vs,it)*0.5
	crosses := false
	for k in vs.sheet_slots {
		sh := &vs.items[k]
		if owner != FLAT_ITEM_NONE && owner != sh.id { continue }
		inside,hit := sheet_contains_rect(vs,sh,pos+half,half,deg)
		if inside { return true }
		crosses = crosses || hit
	}
	if crosses || owner != FLAT_ITEM_NONE { job.crossing += 1 }
	else { job.excluded += 1 }
	return false
}

sheet_export_curve :: proc(job: ^Export_Job,c: Draw_Curve) -> bool {
	vs := &job.vs
	crosses := false
	for k in vs.sheet_slots {
		sh := &vs.items[k]
		half := sh.size_mm*0.5
		local := draw_pose(vs,sh,c,true)
		b := draw_bounds(local)
		tol := Vec2_f64{1e-3,1e-3}
		if bbox_inside_mm(b,{-half-tol,half+tol}) { return true }
		if draw_box_hit(local,{-half,half},true) { crosses = true }
	}
	if crosses { job.crossing += 1 }
	else { job.excluded += 1 }
	return false
}
