package main

import "base:intrinsics"
import "core:mem"
import "core:slice"
import "core:thread"
import "core:testing"
import "base:runtime"
import w "core:sys/windows"

foreign import gdi "system:gdi32.lib"
foreign gdi {
	BeginPath :: proc "system" (dc: w.HDC) -> w.BOOL ---
	EndPath :: proc "system" (dc: w.HDC) -> w.BOOL ---
	GetPath :: proc "system" (dc: w.HDC, points: [^]w.POINT, kinds: [^]u8, count: i32) -> i32 ---
	SetTextAlign :: proc "system" (dc: w.HDC, flags: u32) -> u32 ---
	GetGlyphIndicesW :: proc "system" (dc: w.HDC, chars: [^]u16, n: i32, indices: [^]u16, flags: u32) -> u32 ---
	GetGlyphOutlineW :: proc "system" (dc: w.HDC, ch, format: u32, metrics: ^Glyph_Metrics, size: u32, data: rawptr, transform: ^[4]i32) -> u32 ---
}

Font_Catalog :: struct {
	worker: ^thread.Thread,
	ready: bool,
	names: [dynamic]string,
	cursor: int,
	reveal: bool,
	anchor: ^UI_Box,
	search: UI_Text_Input,
}

font_enum :: proc "system" (f: ^w.ENUMLOGFONTW, _: ^w.NEWTEXTMETRICW, kind: w.DWORD, data: w.LPARAM) -> w.INT {
	context = runtime.default_context()
	c := cast(^Font_Catalog)uintptr(data)
	name := f.elfLogFont.lfFaceName
	if kind & 1 != 0 || name[0] == '@' || name[0] == 0 { return 1 }
	n := 0
	for n < len(name) && name[n] != 0 { n += 1 }
	s,err := w.utf16_to_utf8(name[:n],c.names.allocator)
	if err == nil { append(&c.names,s) }
	return 1
}

font_catalog_load :: proc(t: ^thread.Thread) {
	c := cast(^Font_Catalog)t.data
	dc := w.CreateCompatibleDC(nil)
	if dc != nil {
		w.EnumFontFamiliesW(dc,nil,font_enum,w.LPARAM(uintptr(c)))
		w.DeleteDC(dc)
	}
	slice.sort(c.names[:])
	intrinsics.atomic_store_explicit(&c.ready,true,.Release)
}

font_catalog_open :: proc(c: ^Font_Catalog, allocator: mem.Allocator, headless := false) {
	if c.worker != nil { return }
	c.names = make([dynamic]string,0,256,allocator)
	c.worker = thread.create(font_catalog_load)
	c.worker.data = c
	thread.start(c.worker)
	if headless { thread.join(c.worker) }
}

font_catalog_close :: proc(c: ^Font_Catalog) {
	if c.worker == nil { return }
	thread.join(c.worker)
	thread.destroy(c.worker)
	for name in c.names { delete(name,c.names.allocator) }
	delete(c.names)
	c^ = {}
}

font_catalog_ready :: proc(c: ^Font_Catalog) -> bool {
	return intrinsics.atomic_load_explicit(&c.ready,.Acquire)
}

@(test)
windows_text_test :: proc(t: ^testing.T) {
	catalog: Font_Catalog
	font_catalog_open(&catalog,context.allocator)
	defer font_catalog_close(&catalog)
	thread.join(catalog.worker)
	testing.expect(t,font_catalog_ready(&catalog))
	testing.expect(t,len(catalog.names) > 0)
	for name,i in catalog.names {
		testing.expect(t,len(name) != 0 && name[0] != '@')
		if i > 0 { testing.expect(t,catalog.names[i-1] <= name) }
	}
	ti: UI_Text_Input
	_ = ui_text_input_insert_str(&ti,"日本語")
	_,_ = ui_text_input_handle_key(&ti,{vk=VK_LEFT})
	_,_ = ui_text_input_handle_key(&ti,{vk=VK_BACK})
	testing.expect_value(t,ui_text_input_str(&ti),"日語")
	_,_ = ui_text_input_handle_key(&ti,{char_rune='本'})
	testing.expect_value(t,ui_text_input_str(&ti),"日本語")
	_,_ = ui_text_input_handle_key(&ti,{vk=VK_DELETE})
	testing.expect_value(t,ui_text_input_str(&ti),"日本")
}

win_font :: proc(name: string, height: i32, style: u8) -> w.HGDIOBJ {
	return w.HGDIOBJ(w.CreateFontW(-height,0,0,0,style & TEXT_BOLD != 0 ? 700 : 400,
		style & TEXT_ITALIC != 0 ? 1 : 0,0,0,1,4,0,4,0,w.utf8_to_wstring(name,context.temp_allocator)))
}

font_has :: proc(dc: w.HDC, chars: []u16) -> bool {
	ids: [2]u16
	return GetGlyphIndicesW(dc,raw_data(chars),i32(len(chars)),raw_data(ids[:]),1) != 0xffffffff && ids[0] != 0xffff
}

// Keep GDI's native cubic contours. The existing projection code handles bounds and export.
windows_text_proj :: proc(text, family: string, height: f64, style: u8, allocator: mem.Allocator) -> Proj_Face_2D {
	dc := w.CreateCompatibleDC(nil)
	if dc == nil { return {} }
	defer w.DeleteDC(dc)
	face := win_font(family,2048,style)
	if face == nil { return {} }
	defer w.DeleteObject(face)
	old := w.SelectObject(dc,face)
	defer w.SelectObject(dc,old)
	fallback: w.HGDIOBJ
	defer if fallback != nil { w.SelectObject(dc,face); w.DeleteObject(fallback) }
	w.SetBkMode(dc, .TRANSPARENT)
	SetTextAlign(dc,24) // TA_BASELINE
	chars := w.utf8_to_utf16(text,context.temp_allocator)
	BeginPath(dc)
	x: i32
	for i := 0; i < len(chars) && chars[i] != 0; {
		end := i+1
		if chars[i] >= 0xd800 && chars[i] <= 0xdbff && end < len(chars) { end += 1 }
		part := chars[i:end]
		w.SelectObject(dc,face)
		if !font_has(dc,part) {
			if fallback == nil { fallback = win_font("Yu Gothic",2048,style) }
			if fallback != nil { w.SelectObject(dc,fallback) }
		}
		size: w.SIZE
		w.GetTextExtentPoint32W(dc,cast(cstring16)&chars[i],i32(len(part)),&size)
		w.TextOutW(dc,x,0,cast(cstring16)&chars[i],i32(len(part)))
		x += size.cx
		i = end
	}
	EndPath(dc)
	n := int(GetPath(dc,nil,nil,0))
	if n <= 0 { return {} }
	pts := make([]w.POINT,n,context.temp_allocator)
	kinds := make([]u8,n,context.temp_allocator)
	if GetPath(dc,raw_data(pts),raw_data(kinds),i32(n)) != i32(n) { return {} }
	p := Proj_Face_2D{loops=make([dynamic]Proj_Loop,0,16,allocator)}
	init := false
	at,start: Vec2_f64
	point :: proc(pt: w.POINT, h: f64) -> Vec2_f64 {
		return Vec2_f64{f64(pt.x),-f64(pt.y)}*(h/2048)
	}
	for i := 0; i < n; i += 1 {
		kind := kinds[i] & 6
		if kind == 6 {
			start = point(pts[i],height)
			at = start
			append(&p.loops,Proj_Loop{is_outer=true,segments=make([dynamic]Proj_Segment,0,8,allocator)})
			continue
		}
		if len(p.loops) == 0 { continue }
		lp := &p.loops[len(p.loops)-1]
		seg := Proj_Segment{kind=.Line,p0=at}
		if kind == 4 && i+2 < n {
			seg.kind = .Cubic_Bezier
			seg.c1,seg.c2 = point(pts[i],height),point(pts[i+1],height)
			i += 2
		}
		seg.p1 = point(pts[i],height)
		if seg.kind == .Cubic_Bezier {
			bbox2_expand_cubic_bezier(&p.bbox,at,seg.c1,seg.c2,seg.p1,&init)
		} else {
			bbox2_expand_point(&p.bbox,at,&init)
			bbox2_expand_point(&p.bbox,seg.p1,&init)
		}
		append(&lp.segments,seg)
		at = seg.p1
		if kinds[i] & 1 != 0 && at != start {
			append(&lp.segments,Proj_Segment{kind=.Line,p0=at,p1=start})
		}
	}
	return p
}

Glyph_Metrics :: struct {
	width,height: u32,
	origin: w.POINT,
	dx,dy: i16,
}

// The first 512 rows contain the original ASCII bake. Cache additional glyphs on demand.
ui_unicode_glyph :: proc(font: ^UI_Font, ch: rune) -> UI_Glyph {
	for key,i in font.unicode_keys[:font.unicode_count] {
		if key == ch { return font.unicode_glyphs[i] }
	}
	missing := font.glyphs[int('?')-UI_FONT_FIRST_CHAR]
	if len(font.atlas_pixels) == 0 || ch < 32 { return missing }
	dc := w.CreateCompatibleDC(nil)
	if dc == nil { return missing }
	defer w.DeleteDC(dc)
	code := u32(ch)
	chars := [2]u16{u16(code),0}
	n := 1
	if code > 0xffff {
		code -= 0x10000
		chars = {u16(0xd800+(code>>10)),u16(0xdc00+(code&1023))}
		n = 2
	}
	for name in ([3]string{"Segoe UI","Yu Gothic","Segoe UI Symbol"}) {
		face := win_font(name,i32(font.pixel_height),0)
		if face == nil { continue }
		defer w.DeleteObject(face)
		old := w.SelectObject(dc,face)
		defer w.SelectObject(dc,old)
		ids: [2]u16
		if GetGlyphIndicesW(dc,raw_data(chars[:]),i32(n),raw_data(ids[:]),1) == 0xffffffff || ids[0] == 0xffff { continue }
		m: Glyph_Metrics
		transform := [4]i32{65536,0,0,65536}
		buf: [1024]u8
		if GetGlyphOutlineW(dc,u32(ids[0]),0x86,&m,len(buf),&buf,&transform) == 0xffffffff { continue }
		width,height := int(m.width),int(m.height)
		if width > 32 || height > 32 { continue }
		if font.unicode_count == len(font.unicode_keys) { font.unicode_count = 0 }
		i := font.unicode_count
		x,y := (i%16)*32,512+(i/16)*32
		for row in 0..<height {
			for col in 0..<width {
				v := buf[row*((width+3)&~3)+col]
				font.atlas_pixels[(y+row)*font.atlas_w+x+col] = u8(min(255,int(v)*4))
			}
		}
		g := UI_Glyph{
			u0=f32(x)/f32(font.atlas_w), v0=f32(y)/f32(font.atlas_h),
			u1=f32(x+width)/f32(font.atlas_w), v1=f32(y+height)/f32(font.atlas_h),
			x0=f32(m.origin.x),y0=-f32(m.origin.y),
			x1=f32(m.origin.x)+f32(width),y1=-f32(m.origin.y)+f32(height),x_advance=f32(m.dx),
		}
		font.unicode_keys[i],font.unicode_glyphs[i] = ch,g
		font.unicode_count += 1
		font.unicode_dirty = true
		return g
	}
	return missing
}
