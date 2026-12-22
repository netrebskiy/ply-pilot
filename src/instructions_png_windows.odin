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
	bitmap: w.HBITMAP,
	prev: w.HGDIOBJ,
	width,height: int,
	pixels: [][4]u8,
	scale: f64,
}

instr_raster_create :: proc(r: ^Instr_Raster, p: ^Instr_Print) -> bool {
	size := instr_paper(p.paper[0].format)*(f64(p.dpi)/25.4)
	return instr_raster_open(r,int(math.round(size.x)),int(math.round(size.y)),p.dpi)
}

instr_raster_open :: proc(r: ^Instr_Raster,width,height,dpi: int) -> bool {
	r.width,r.height,r.scale = width,height,f64(dpi)/72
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
	if len(art.arrow) > 0 {
		if !GdiFlush() { return false }
		mask := instr_arrow_mask(art.arrow,r.scale*72/25.4,r.width,r.height)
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
		point :: proc(r: ^Instr_Raster, p: Vec2_f64) -> w.POINT {
			return {i32(math.round(p.x*r.scale)),i32(r.height)-i32(math.round(p.y*r.scale))}
		}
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
		if v.fill != 0 {
			w.SetDCBrushColor(r.dc,w.COLORREF(v.fill & 0xffffff))
			_ = SetPolyFillMode(r.dc,v.even_odd ? 1 : 2)
			defer _ = SetPolyFillMode(r.dc,1)
			if !emit_loops(r,v.subpaths,true) || !FillPath(r.dc) { return false }
		}
		if v.stroke != 0 && v.width > 0 {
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
		points: [7]w.POINT
		w.SetDCBrushColor(r.dc,w.COLORREF(art.fill))
		for v,j in art.path { points[j] = point(r,v) }
		if !w.Polygon(r.dc,&points[0],c.int(len(art.path))) { return false }
	}
	if art.text == "" { return true }
	w.SetDCBrushColor(r.dc,w.COLORREF(art.ink))
	return emit_loops(r,instr_print_glyphs(art),true) && bool(FillPath(r.dc))
}

// The instruction worker composites a whole stack at publication resolution.
// PDF only needs a cropped surface. PNG paints directly on its page.
Instr_Map_Crop :: struct {
	first,end: int,
	x,y,w,h: int,
	image: int,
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

instr_raster_maps :: proc(r: ^Instr_Raster,p: ^Instr_Print,crop: Instr_Map_Crop) -> bool {
	scale := f64(p.dpi)/25.4
	stack := p.layers[crop.first:crop.end]
	shadow := make([dynamic]BBox2_f64,context.temp_allocator)
	point :: proc(v: Vec2_f64,scale: f64,crop: Instr_Map_Crop) -> w.POINT {
		return {i32(math.round(v.x*scale))-i32(crop.x),i32(math.round(v.y*scale))-i32(crop.y)}
	}
	for layer,i in stack {
		if !GdiFlush() { return false }
		instr_map_shadow(stack,i,&shadow)
		for b in shadow {
			for d in MAP_SHADOW {
				for edge in instr_shadow_edges(b,d) {
					a,z := point(edge.min,scale,crop),point(edge.max,scale,crop)
					for y in max(0,int(a.y))..<min(r.height,int(z.y)) {
						for x in max(0,int(a.x))..<min(r.width,int(z.x)) {
							dst := &r.pixels[y*r.width+x]
							alpha := dst.a == 0 ? 255 : dst.a == 1 ? 0 : int(dst.a)
							for k in 0..<3 { dst[k] = u8((int(dst[k])*(255-MAP_SHADOW_ALPHA)+127)/255) }
							dst.a = u8(MAP_SHADOW_ALPHA+(alpha*(255-MAP_SHADOW_ALPHA)+127)/255)
						}
					}
				}
			}
		}
		a,z := point(layer.face.min,scale,crop),point(layer.face.max,scale,crop)
		for y in max(0,int(a.y))..<min(r.height,int(z.y)) {
			for x in max(0,int(a.x))..<min(r.width,int(z.x)) { r.pixels[y*r.width+x] = {255,255,255,255} }
		}
		w.SetDCBrushColor(r.dc,w.COLORREF(MAP_FILL & 0xffffff))
		for tri in p.fills[layer.fill_start:layer.fill_end] {
			pts: [3]w.POINT
			for v,k in tri.points { pts[k] = point(v,scale,crop) }
			if !w.Polygon(r.dc,&pts[0],3) { return false }
		}
		// Stroke connected contours in batches with a one-pixel minimum.
		for j := layer.line_start; j < layer.line_end; {
			style := p.maps[j]
			lb := GDI_LOGBRUSH{color=w.COLORREF(style.color & 0xffffff)}
			pen := ExtCreatePen(0x00010000,max(1,w.DWORD(math.round(style.width*scale))),&lb,0,nil)
			if pen == nil { return false }
			prev := w.SelectObject(r.dc,w.HGDIOBJ(pen))
			defer {
				w.SelectObject(r.dc,prev)
				w.DeleteObject(w.HGDIOBJ(pen))
			}
			if !BeginPath(r.dc) { return false }
			first := j
			for j < layer.line_end {
				l := p.maps[j]
				if l.color != style.color || l.width != style.width { break }
				if j == first || p.maps[j-1].b != l.a {
					start := point(l.a,scale,crop)
					if !w.MoveToEx(r.dc,start.x,start.y,nil) { return false }
				}
				end := point(l.b,scale,crop)
				if !w.LineTo(r.dc,end.x,end.y) { return false }
				j += 1
			}
			if !EndPath(r.dc) || !StrokePath(r.dc) { return false }
		}
		if layer.frame.no_tab { continue }
		buf: [2]u8
		text := sheet_rank_to_str(layer.rank,&buf)
		at := layer.tab.min*(72.0/25.4)-Vec2_f64{f64(crop.x),f64(crop.y)}/r.scale
		size := (layer.tab.max-layer.tab.min)*(72.0/25.4)
		at.y = f64(r.height)/r.scale-at.y-size.y
		path := [4]Vec2_f64{at,at+{size.x,0},at+size,at+{0,size.y}}
		em := size.y*0.82
		baseline := at+size*0.5+instr_tab_baseline(len(text),em)
		if !instr_raster_art(r,{path=path[:],fill=MAP_TAB & 0xffffff,baseline=baseline,size=em,ink=0xffffff,text=text}) { return false }
	}
	return true
}

instr_raster_rgba :: proc(r: ^Instr_Raster) -> bool {
	if !GdiFlush() { return false }
	for &p in r.pixels {
		if p.a == 1 { p = {}; continue }
		if p.a == 0 { p.a = 255 }
		for j in 0 ..< 3 { p[j] = u8(min(255,int(p[j])*255/int(p.a))) }
		p.r,p.b = p.b,p.r
	}
	return true
}

instr_raster_write :: proc(r: ^Instr_Raster, job: ^Export_Job) -> bool {
	if !instr_raster_rgba(r) { return false }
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
