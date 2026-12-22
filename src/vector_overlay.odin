package main

// Per-view editor geometry. The retained document and 3D color buffers
// survive cursor motion. These strokes use the same K3 shader after resolve.
Vector_Overlay :: struct {
	clip: Rect,
	lines,curves,handles: [dynamic]K3_Curve_GPU,
	guides: []Vector_2D_Vertex,
	filter: u32,
	warp: ^Warp_Constants,
	samples: []Warp_Line,
	generation: u64,
	dim: bool,
	depth_test: bool,
}

vector_overlay :: proc(app: ^App_State,clip: Rect) -> ^Vector_Overlay {
	o := &app.k3.overlays[int(clip == app.ui.design_rect)]
	o.clip = clip
	return o
}

overlay_add :: proc(batch: ^[dynamic]K3_Curve_GPU,c: K3_Curve_GPU) {
	if batch.allocator.procedure == nil { batch^ = make([dynamic]K3_Curve_GPU,context.temp_allocator) }
	append(batch,c)
}

overlay_line :: proc(app: ^App_State,clip: Rect,a,b: Vec2,color: u32,width: f32 = 1.5) {
	if max(a.x,b.x)+width < clip.x0 || min(a.x,b.x)-width > clip.x1 ||
	   max(a.y,b.y)+width < clip.y0 || min(a.y,b.y)-width > clip.y1 { return }
	o := vector_overlay(app,clip)
	overlay_add(&o.lines,{ab={a.x,a.y,b.x,b.y},anchor_pad={width*0.5,0},color=color})
}
