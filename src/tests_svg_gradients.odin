package main

import "core:c"
import "core:os"
import "core:strings"
import "core:testing"
import stbi "vendor:stb/image"

@(test)
test_svg_gradients :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	data := instr_read_svg("tests/golden/instruction-gradients.svg",context.temp_allocator)
	if !testing.expect(t,instr_svg_data_valid(data.bytes)) { return }
	testing.expect(t,!instr_svg_data_valid(data.bytes[:len(data.bytes)-1]))
	thumb: [120*120]u32
	testing.expect(t,svg_thumbnail(data.bytes,thumb[:],120,false,0,0))
	testing.expect(t,thumb[28*120+16]&255 > 190 && (thumb[28*120+104]>>16)&255 > 190)
	// Duplicate offsets give a hard edge. The focus and radii follow the
	// original box axes through an element rotation and nonuniform scaling.
	source := `<svg><defs><radialGradient id="spot" fx="25%" fy="50%">
		<stop stop-color="red"/><stop offset=".5" stop-color="red"/>
		<stop offset=".5" stop-color="blue"/><stop offset="1" stop-color="blue"/>
		</radialGradient></defs><g fill="url(#spot)" transform="rotate(90) scale(2 1)">
		<rect width="13" height="10"/></g></svg>`
	spot := instr_parse_svg(transmute([]u8)source,context.temp_allocator)
	shapes,_,ok := instr_svg_unpack(spot.bytes)
	if !testing.expect(t,ok && len(shapes)==1) { return }
	g := svg_gradient_at(spot.bytes,shapes[0].fill)
	testing.expect(t,svg_gradient_sample(&g,{0,-6.5}).r==1)
	testing.expect(t,svg_gradient_sample(&g,{0,3}).r==1)
	testing.expect(t,svg_gradient_sample(&g,{0,3.5}).b==1)
	testing.expect(t,svg_gradient_sample(&g,{3,-6.5}).b==1)
	for invalid in ([]string{
		`<svg><rect width="10" height="10" fill="url(#missing)"/></svg>`,
		`<svg><linearGradient id="a" href="#a"/><rect width="10" height="10" fill="url(#a)"/></svg>`,
		`<svg><radialGradient id="a" r="-1"><stop/></radialGradient><circle r="5" fill="url(#a)"/></svg>`,
	}) {
		testing.expect(t,len(instr_parse_svg(transmute([]u8)invalid,context.temp_allocator).bytes)==0)
	}
}

@(test)
integration_svg_gradients :: proc(t: ^testing.T) {
	s: Scenario
	if !scenario_begin(&s,t,".build/out/svg_gradients") { return }
	a,d := &s.app,&s.app.instr
	defer free_all(context.temp_allocator)
	defer app_destroy(a)
	test_cabinet_step(&s)
	cli(&s,"instr Import_SVG tests/golden/instruction-gradients.svg 285 40")
	if !testing.expect(t,len(d.objects)==2) { return }
	testing.expect(t,svg_single_color(&a.vector_space.str_pool,instr_svg(d.objects[1]).id)==0)
	check :: proc(t: ^testing.T,d: ^Instr_State,file: string,canvas: bool) {
		bytes,err := os.read_entire_file(file,context.temp_allocator)
		if !testing.expect(t,err == nil) { return }
		w,h,n: c.int
		img := stbi.load_from_memory(raw_data(bytes),c.int(len(bytes)),&w,&h,&n,4)
		if !testing.expect(t,img != nil) { return }
		defer stbi.image_free(img)
		board := &d.board
		f := instr_svg_frame(d.objects[1])
		for pt,i in ([7]Vec2_f64{{2,5},{13,5},{24,5},{2,13},{24,13},{13,21},{2,21}}) {
			p := f.p+svg_vector(f,pt-{13,13})
			q := Vec2(p*(150.0/25.4))
			if canvas { q = canvas_screen({board.rect.x0,board.rect.y0},board.pan,board.zoom,p) }
			if !testing.expect(t,q.x>=0 && q.x<f32(w) && q.y>=0 && q.y<f32(h)) { return }
			k := (int(q.y)*int(w)+int(q.x))*4
			r,g,b := img[k],img[k+1],img[k+2]
			switch i {
			case 0,4: testing.expectf(t,r>175 && g<80 && b<20,"Sample %d in %s at %v was %v",i,file,q,[3]u8{r,g,b})
			case 1: testing.expectf(t,g>215 && r<40 && b<40,"Sample %d in %s at %v was %v",i,file,q,[3]u8{r,g,b})
			case 2,3: testing.expectf(t,b>175 && g<80 && r<20,"Sample %d in %s at %v was %v",i,file,q,[3]u8{r,g,b})
			case 5: testing.expect(t,min(r,g,b)>210)
			case 6:
				if canvas { testing.expect(t,r>90 && r<170) }
				else { testing.expect(t,r<65 && img[k+3]>125 && img[k+3]<175) }
			}
		}
	}
	step(&s,Cmd_Render_PNG{"before.png",1440,860,""})
	check(t,d,".build/out/svg_gradients/before.png",true)
	records := len(a.k3.records)
	cli(&s,"instr Transform canvas Rotate 0 30")
	cli(&s,"instr Transform canvas Scale 0 1.5")
	cli(&s,"instr Move 5 4")
	d.board.pan += {7,-3}
	d.board.zoom *= 1.05
	step(&s,Cmd_Render_PNG{"after.png",1440,860,""})
	check(t,d,".build/out/svg_gradients/after.png",true)
	testing.expect(t,len(a.k3.records)==records && records>0)
	// Compare canvas pixels only. The status bar reports frame timing.
	canvas_hash :: proc(a: ^App_State) -> u64 {
		pixels := make([]u8,1440*860*3,context.temp_allocator)
		if !render_read_image(&a.renderer,"","",pixels) { return 0 }
		rect := a.instr.board.rect
		hash: u64
		for y in int(rect.y0)..<int(rect.y1) {
			hash = hash_bytes_simd(pixels[(y*1440+int(rect.x0))*3: (y*1440+int(rect.x1))*3],hash)
		}
		return hash
	}
	cached := canvas_hash(a)
	// Force reconstruction from the embedded graphic at exactly this pose.
	a.k3.instructions_mode = false
	step(&s,Cmd_Render_PNG{"fresh.png",1440,860,""})
	testing.expect(t,cached!=0 && canvas_hash(a)==cached)
	o := d.objects[1]
	step(&s,Cmd_Undo{})
	testing.expectf(t,d.objects[1].pos!=o.pos,"Undo from %v to %v",o.pos,d.objects[1].pos)
	step(&s,Cmd_Redo{})
	testing.expect(t,d.objects[1]==o)
	step(&s,Cmd_Save_Project{path="gradient.plyp"})
	step(&s,Cmd_New_Project{})
	step(&s,Cmd_Load_Project{path="gradient.plyp"})
	if !testing.expect(t,len(d.objects)==2 && d.objects[1]==o) { return }
	step(&s,Cmd_Render_PNG{"reopened.png",1440,860,""})
	check(t,d,".build/out/svg_gradients/reopened.png",true)
	cli(&s,"instr_png published.png 150 1 strict")
	check(t,d,".build/out/svg_gradients/published.png",false)
	cli(&s,"instr_pdf published.pdf 150 all strict")
	pdf,err := os.read_entire_file(".build/out/svg_gradients/published.pdf",context.temp_allocator)
	testing.expect(t,err==nil)
	for token in ([]string{"/ShadingType 2","/ShadingType 3","/FunctionType 3","/S /Luminosity","/Pattern CS"}) {
		testing.expect(t,strings.contains(string(pdf),token))
	}
}
