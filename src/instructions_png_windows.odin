#+build windows
package main

import "base:runtime"
import "core:c"
import "core:math"
import w "core:sys/windows"
import stbi "vendor:stb/image"

GDI_LOGBRUSH :: struct {
	style: w.UINT,
	color: w.COLORREF,
	hatch: uintptr,
}

foreign import print_gdi "system:gdi32.lib"
foreign print_gdi {
	GdiFlush :: proc "system" () -> w.BOOL ---
	PolyBezierTo :: proc "system" (dc: w.HDC, pts: [^]w.POINT, count: u32) -> w.BOOL ---
	CloseFigure :: proc "system" (dc: w.HDC) -> w.BOOL ---
	FillPath :: proc "system" (dc: w.HDC) -> w.BOOL ---
	StrokePath :: proc "system" (dc: w.HDC) -> w.BOOL ---
	SetPolyFillMode :: proc "system" (dc: w.HDC, mode: c.int) -> c.int ---
	ExtCreatePen :: proc "system" (style: w.DWORD, width: w.DWORD, brush: ^GDI_LOGBRUSH, style_count: w.DWORD, styles: [^]w.DWORD) -> w.HPEN ---
}

Instr_Raster :: struct {
	dc: w.HDC,
	origin: [2]int,
	bitmap: w.HBITMAP,
	prev: w.HGDIOBJ,
	width,height: int,
	pixels: [][4]u8,
	scale: f64,
}

instr_raster_create :: proc(r: ^Instr_Raster, p: ^Instr_Print) -> bool {
	size := instr_paper(p.paper[0].format)*(f64(p.dpi)/25.4)
	r.width,r.height,r.scale = int(math.round(size.x)),int(math.round(size.y)),f64(p.dpi)/72
	return instr_raster_begin(r)
}

instr_raster_begin :: proc(r: ^Instr_Raster) -> bool {
	r.dc = w.CreateCompatibleDC(nil)
	if r.dc == nil { return false }
	info := w.BITMAPINFO{bmiHeader={biSize=size_of(w.BITMAPINFOHEADER),biWidth=i32(r.width),biHeight=-i32(r.height),biPlanes=1,biBitCount=32}}
	data: rawptr
	r.bitmap = w.CreateDIBSection(r.dc,&info,0,&data,nil,0)
	if r.bitmap == nil { return false }
	r.prev = w.SelectObject(r.dc,w.HGDIOBJ(r.bitmap))
	if r.prev == nil { return false }
	r.pixels = (cast([^][4]u8)data)[:r.width*r.height]
	// GDI clears alpha when painting artwork. Reserve 1 for untouched pixels.
	for &pixel in r.pixels { pixel = {0,0,0,1} }
	// GDI's default alternate fill matches PDF even-odd glyph contours.
	w.SelectObject(r.dc,w.GetStockObject(8)) // NULL_PEN
	w.SelectObject(r.dc,w.GetStockObject(18)) // DC_BRUSH
	return true
}

instr_raster_destroy :: proc(r: ^Instr_Raster) {
	if r.prev != nil { w.SelectObject(r.dc,r.prev) }
	if r.bitmap != nil { w.DeleteObject(w.HGDIOBJ(r.bitmap)) }
	if r.dc != nil { w.DeleteDC(r.dc) }
}

instr_raster_blit :: proc(r: ^Instr_Raster, rect: Rect, x,y,width,height: int, rgb: []u8) {
	left := int(math.round(f64(rect.x0)*r.scale))+x
	top := r.height-int(math.round(f64(rect.y0+rect.y1)*r.scale))+y
	for j in max(0,-top) ..< min(height,r.height-top) {
		for i in max(0,-left) ..< min(width,r.width-left) {
			k := (j*width+i)*4
			a := int(rgb[k+3])
			if a == 0 { continue }
			dst := &r.pixels[(top+j)*r.width+left+i]
			for channel in 0 ..< 3 {
				dst[channel] = u8(min(255,int(rgb[k+2-channel])+(int(dst[channel])*(255-a)+127)/255))
			}
			dst[3] = u8(max(2,a+int(dst[3])*(255-a)/255))
		}
	}
}

svg_gradient_sample :: proc(g: ^SVG_Gradient,p: Vec2_f64) -> [4]f32 {
	f := g.frame
	q := svg_local(p-f.p,f.x,f.y)
	t := q.x
	if f.radial != 0 {
		d := q-f.focus
		a,b := 1-draw_dot(f.focus,f.focus),draw_dot(d,f.focus)
		t = (b+math.sqrt(b*b+a*draw_dot(d,d)))/a
	}
	lo,hi := 0,len(g.stops)
	for lo < hi {
		mid := (lo+hi)/2
		if f64(g.stops[mid].offset) <= t { lo = mid+1 } else { hi = mid }
	}
	l,r := g.stops[max(0,lo-1)],g.stops[min(lo,len(g.stops)-1)]
	a,b := k3_unpack_color_f4(l.color),k3_unpack_color_f4(r.color)
	if l.offset == r.offset { return a }
	return a+(b-a)*((f32(t)-l.offset)/(r.offset-l.offset))
}

// Use GDI's existing fill rules and pen caps to mask the paint. Limit the
// scratch DIB to one tile, even for a page-sized gradient at print DPI.
instr_raster_gradient :: proc(r: ^Instr_Raster,v: Instr_Print_Vector,index: int) -> bool {
	b: BBox2_f64
	init := false
	for loop in v.subpaths {
		for s in loop.segments {
			bbox2_expand_point(&b,s.p0,&init)
			bbox2_expand_point(&b,s.p1,&init)
			if s.kind == .Cubic_Bezier {
				bbox2_expand_point(&b,s.c1,&init)
				bbox2_expand_point(&b,s.c2,&init)
			}
		}
	}
	pad := index == 0 ? 1 : 2+int(math.ceil(v.width*r.scale/2))
	x0,y0 := max(0,int(b.min.x*r.scale)-pad),max(0,int(b.min.y*r.scale)-pad)
	x1,y1 := min(r.width,int(b.max.x*r.scale)+pad),min(r.height,int(b.max.y*r.scale)+pad)
	if x1 <= x0 || y1 <= y0 { return true }
	mask := Instr_Raster{width=min(512,x1-x0),height=min(512,y1-y0),scale=r.scale}
	defer instr_raster_destroy(&mask)
	if !instr_raster_begin(&mask) { return false }
	shape := v
	shape.gradients = {}
	shape.fill,shape.stroke = index == 0 ? 1 : 0,index == 1 ? 1 : 0
	for y := y0; y < y1; y += mask.height {
		for x := x0; x < x1; x += mask.width {
			mask.origin = {x,y}
			for &pixel in mask.pixels { pixel.a = 1 }
			if !instr_raster_art(&mask,nil,{vector=shape}) || !GdiFlush() { return false }
			for j in 0..<min(mask.height,y1-y) {
				for i in 0..<min(mask.width,x1-x) {
					if mask.pixels[(mask.height-1-j)*mask.width+i].a == 1 { continue }
					point := Vec2_f64{f64(x+i)+0.5,f64(y+j)+0.5}/r.scale
					c := svg_gradient_sample(v.gradients[index],point)
					if c.a <= 0 { continue }
					dst := &r.pixels[(r.height-1-y-j)*r.width+x+i]
					alpha := dst.a == 0 ? f32(255) : dst.a == 1 ? 0 : f32(dst.a)
					for k in 0..<3 {
						dst[k] = u8(math.round(255*c[2-k]*c.a+f32(dst[k])*(1-c.a)))
					}
					dst.a = u8(max(2,math.round(255*c.a+alpha*(1-c.a))))
				}
			}
		}
	}
	return true
}

instr_raster_art :: proc(r: ^Instr_Raster,g: ^Instr_Print_GPU, art: Instr_Print_Art) -> bool {
	point :: proc(r: ^Instr_Raster, p: Vec2_f64) -> w.POINT {
		return {i32(math.round(p.x*r.scale))-i32(r.origin.x),i32(r.height+r.origin.y)-i32(math.round(p.y*r.scale))}
	}
	if len(art.arrow) > 0 {
		if !GdiFlush() { return false }
		mask,ok := instr_arrow_mask(g,art.arrow,r.scale*72/25.4,r.width,r.height)
		if !ok { return false }
		defer delete(mask.pixels)
		for alpha,i in mask.pixels {
			if alpha == 0 { continue }
			pixel := &r.pixels[(mask.y+i/mask.w)*r.width+mask.x+i%mask.w]
			a := int(alpha)
			if pixel.a == 0 { pixel.a = 255 }
			if pixel.a == 1 { pixel.a = 0 }
			for k in 0 ..< 3 {
				channel := int((art.fill>>u32(8*(2-k)))&255)
				pixel[k] = u8((a*channel+(255-a)*int(pixel[k])+127)/255)
			}
			pixel.a = u8(a+(255-a)*int(pixel.a)/255)
		}
		return true
	}
	emit_loops :: proc(r: ^Instr_Raster,loops: []Proj_Loop,close_all: bool) -> bool {
		if !BeginPath(r.dc) { return false }
		for loop in loops {
			for seg,k in loop.segments {
				if k == 0 {
					first := point(r,seg.p0)
					if !w.MoveToEx(r.dc,first.x,first.y,nil) { return false }
				}
				end := point(r,seg.p1)
				if seg.kind == .Cubic_Bezier {
					pts := [3]w.POINT{point(r,seg.c1),point(r,seg.c2),end}
					if !PolyBezierTo(r.dc,&pts[0],3) { return false }
				} else if !w.LineTo(r.dc,end.x,end.y) { return false }
			}
			if close_all || loop.is_outer { _ = CloseFigure(r.dc) }
		}
		return bool(EndPath(r.dc))
	}
	if v := art.vector; len(v.subpaths) > 0 {
		if v.gradients[0] != nil {
			if !instr_raster_gradient(r,v,0) { return false }
		} else if v.fill != 0 {
			w.SetDCBrushColor(r.dc,w.COLORREF(v.fill & 0xffffff))
			_ = SetPolyFillMode(r.dc,v.even_odd ? 1 : 2)
			defer _ = SetPolyFillMode(r.dc,1)
			if !emit_loops(r,v.subpaths,true) || !FillPath(r.dc) { return false }
		}
		if v.gradients[1] != nil && v.width > 0 {
			if !instr_raster_gradient(r,v,1) { return false }
		} else if v.stroke != 0 && v.width > 0 {
			style := w.DWORD(0x00010000) | (v.round_caps ? w.DWORD(0) : w.DWORD(0x00000200))
			lb := GDI_LOGBRUSH{color=w.COLORREF(v.stroke & 0xffffff)}
			pen := ExtCreatePen(style,max(1,w.DWORD(math.round(v.width*r.scale))),&lb,0,nil)
			if pen == nil { return false }
			prev := w.SelectObject(r.dc,w.HGDIOBJ(pen))
			defer {
				w.SelectObject(r.dc,prev)
				w.DeleteObject(w.HGDIOBJ(pen))
			}
			if !emit_loops(r,v.subpaths,false) || !StrokePath(r.dc) { return false }
		}
		return true
	}
	if len(art.path) > 0 {
		points: [CALLOUT_DOT_POINTS]w.POINT
		if len(art.path)>len(points) { return false }
		w.SetDCBrushColor(r.dc,w.COLORREF(art.fill))
		for v,j in art.path { points[j] = point(r,v) }
		if !w.Polygon(r.dc,&points[0],c.int(len(art.path))) { return false }
	}
	if art.text == "" { return true }
	w.SetDCBrushColor(r.dc,w.COLORREF(art.ink))
	return emit_loops(r,instr_print_glyphs(art),true) && bool(FillPath(r.dc))
}

// The instruction worker composites a whole stack at publication resolution.
// Both backends use the same cropped, premultiplied image.
Instr_Map_Crop :: struct {
	first,end: int,
	x,y,w,h: int,
}

instr_map_crop :: proc(p: ^Instr_Print,page: Instr_Object) -> Instr_Map_Crop {
	scale := f64(p.dpi)/25.4
	size := instr_paper(page.format)*scale
	lo,hi := size,Vec2_f64{}
	c: Instr_Map_Crop
	for item,i in p.layers {
		if item.page != page.page { continue }
		if c.end == 0 { c.first = i }
		c.end = i+1
		f := item.frame
		for k in 0..<2 {
			lo[k] = min(lo[k],f.pos[k]*scale)
			hi[k] = max(hi[k],(f.pos[k]+f.size[k])*scale)
		}
	}
	if c.end == 0 { return {} }
	// Include the outer half stroke and the furthest shadow.
	pad := int(math.ceil(1.3*scale))+1
	c.x,c.y = max(0,int(lo.x)-pad),max(0,int(lo.y)-pad)
	c.w = min(int(math.round(size.x)),int(hi.x)+pad)-c.x
	c.h = min(int(math.round(size.y)),int(hi.y)+pad)-c.y
	if c.w <= 0 || c.h <= 0 { return {} }
	return c
}

instr_raster_write :: proc(r: ^Instr_Raster, job: ^Export_Job) -> bool {
	if !GdiFlush() { return false }
	for &p in r.pixels {
		if p.a == 1 { p = {}; continue }
		if p.a == 0 { p.a = 255 }
		for j in 0 ..< 3 { p[j] = u8(min(255,int(p[j])*255/int(p.a))) }
		p.r,p.b = p.b,p.r
	}
	Buffer :: struct { ctx: runtime.Context, data: [dynamic]u8 }
	collect :: proc "c" (ptr,data: rawptr, size: c.int) {
		out := cast(^Buffer)ptr
		context = out.ctx
		append(&out.data,..(cast([^]u8)data)[:size])
	}
	buf := Buffer{ctx=context}
	defer delete(buf.data)
	if stbi.write_png_to_func(collect,&buf,c.int(r.width),c.int(r.height),4,raw_data(r.pixels),c.int(4*r.width)) == 0 { return false }
	return instr_print_commit(job,buf.data[:])
}

instr_raster_rule :: proc(r: ^Instr_Raster,g: ^Instr_Print_GPU,p: ^Instr_Print) -> bool {
	if p.style.width == 0 { return true }
	for art in instr_print_rule(p.paper[0],p.style) {
		if !instr_raster_art(r,g,art) { return false }
	}
	if !GdiFlush() { return false }
	for &pixel in r.pixels { if pixel.a == 0 { pixel.a = 255 } }
	return true
}

// Only the visible palette rows own samples. Use publication's SVG path and
// paint rules, so an imported symbol is recognizable without the source file.
THUMB_SIDE :: 20
Art_Thumbnail :: struct {
	key: u64,
	preset: Artwork_Preset,
	pixels: [THUMB_SIDE*THUMB_SIDE]u32,
}

art_palette_sample :: proc(app: ^App_State,c: Cmd_Instr,row: int,h: f32) {
	ui,s,sp := &app.ui,&app.instr,&app.vector_space.str_pool
	if c.preset<.Fragile {
		icon,color := artwork_icon(ui,c.preset,0xff5bb61b)
		_ = ui_icon_box(ui,"",icon,color,h+5,h*0.85)
		return
	}
	if s.thumbnails==nil { s.thumbnails = make([]Art_Thumbnail,16,app.allocator) }
	if row>=len(s.thumbnails) { return }
	t := &s.thumbnails[row]
	key := u64(c.preset)
	if c.preset==.Symbol {
		if c.id==0 || int(c.id)>len(sp.hashes) { return }
		key = sp.hashes[c.id-1]
	}
	if t.key!=key || t.preset!=c.preset {
		blob: []u8
		if c.preset==.Symbol { blob = transmute([]u8)str_pool_get(sp,c.id) }
		else { blob = art_symbol_data(c.preset).bytes }
		if !svg_thumbnail(blob,t.pixels[:],THUMB_SIDE,false,0,0) { return }
		t.key,t.preset = key,c.preset
	}
	b := ui_make_box(ui,"",{})
	b.pref_size,b.thumbnail = {ui_px(h+5),ui_px(h)},t
}

art_thumbnail_emit :: proc(ui: ^UI_State,box: ^UI_Box,clip: Rect) {
	thumbnail_emit(ui,box.thumbnail.pixels[:],THUMB_SIDE,box.rect,clip)
}

svg_thumbnail :: proc(blob: []u8,pixels: []u32,side: int,disc: bool,tint: u32,angle: f64) -> bool {
	n := side*2
	r := Instr_Raster{width=n,height=n,scale=f64(n)/30*25.4/72}
	defer instr_raster_destroy(&r)
	if !instr_raster_begin(&r) { return false }
	out := make([dynamic]Instr_Print_Art,context.temp_allocator)
	o := art_stamp({size={26,26},tint=tint})
	o.scale,o.angle,o.pos = 1,angle,{2,2}
	instr_print_svg(&out,o,blob,{30*72.0/25.4,30*72.0/25.4})
	for a in out { if !instr_raster_art(&r,nil,a) { return false } }
	if !GdiFlush() { return false }
	for &pixel,i in pixels {
		start := 2*(i%side)+2*n*(i/side)
		rgb: [3]int
		count := 0
		for j in ([4]int{0,1,n,n+1}) {
			p := r.pixels[start+j]
			x,y := (start+j)%n-side,(start+j)/n-side
			if disc && p.a==1 && (x*x+y*y)*900>side*side*676 { continue }
			background := p.a == 0 ? 0 : p.a == 1 ? 245 : (255-int(p.a))*245/255
			for ch in 0..<3 { rgb[ch] += min(255,int(p[2-ch])+background) }
			count += 1
		}
		if count>0 { pixel = pack_rgba8(u8(rgb[0]/count),u8(rgb[1]/count),u8(rgb[2]/count),u8(255*count/4)) }
	}
	return true
}

thumbnail_emit :: proc(ui: ^UI_State,pixels: []u32,side: int,r,clip: Rect) {
	k := rect_height(r)/f32(side)
	for y in 0..<side {
		x := 0
		for x<side {
			i := x
			color := pixels[y*side+x]
			for x<side && pixels[y*side+x]==color { x += 1 }
			if color==0 { continue }
			ui_push_quad(&ui.draw_list,{rect={math.round(r.x0+f32(i)*k),math.round(r.y0+f32(y)*k),math.round(r.x0+f32(x)*k),math.round(r.y0+f32(y+1)*k)},
			                clip_rect={clip.x0,clip.y0,clip.x1,clip.y1},color=color})
		}
	}
}
