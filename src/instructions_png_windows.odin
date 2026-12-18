#+build windows
package main

import "base:runtime"
import "core:c"
import "core:math"
import w "core:sys/windows"
import stbi "vendor:stb/image"

foreign import print_gdi "system:gdi32.lib"
foreign print_gdi {
	GdiFlush :: proc "system" () -> w.BOOL ---
	PolyBezierTo :: proc "system" (dc: w.HDC, pts: [^]w.POINT, count: u32) -> w.BOOL ---
	FillPath :: proc "system" (dc: w.HDC) -> w.BOOL ---
}

Instr_Raster :: struct {
	dc: w.HDC,
	bitmap: w.HBITMAP,
	prev: w.HGDIOBJ,
	width,height: int,
	pixels: [][4]u8,
	scale: f64,
}

instr_raster_create :: proc(r: ^Instr_Raster, p: ^Instr_Print) -> bool {
	size := instr_paper(p.paper[0].format)*(f64(p.dpi)/25.4)
	r.width,r.height,r.scale = int(math.round(size.x)),int(math.round(size.y)),f64(p.dpi)/72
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

instr_raster_blit :: proc(r: ^Instr_Raster, rect: Rect, x,y,width,height,stride: int, rgb: []u8) {
	left := int(math.round(f64(rect.x0)*r.scale))+x
	top := r.height-int(math.round(f64(rect.y0+rect.y1)*r.scale))+y
	for j in max(0,-top) ..< min(height,r.height-top) {
		for i in max(0,-left) ..< min(width,r.width-left) {
			k := (j*stride+i)*4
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

instr_raster_art :: proc(r: ^Instr_Raster, art: Instr_Print_Art) -> bool {
	point :: proc(r: ^Instr_Raster, p: Vec2_f64) -> w.POINT {
		return {i32(math.round(p.x*r.scale)),i32(r.height)-i32(math.round(p.y*r.scale))}
	}
	if len(art.path) > 0 {
		points: [7]w.POINT
		for v,i in art.path { points[i] = point(r,v) }
		w.SetDCBrushColor(r.dc,w.COLORREF(art.fill))
		if !w.Polygon(r.dc,&points[0],c.int(len(art.path))) { return false }
	}
	if art.text == "" { return true }
	w.SetDCBrushColor(r.dc,w.COLORREF(art.ink))
	if !BeginPath(r.dc) { return false }
	for loop in instr_print_glyphs(art) {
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
	}
	return bool(EndPath(r.dc)) && bool(FillPath(r.dc))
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
