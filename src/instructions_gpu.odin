package main

import "base:intrinsics"
import "core:math"
import d3d11 "vendor:directx/d3d11"

// The publication worker owns the renderer. Reuse its bounded MSAA target for
// vector artwork, reading only the occupied rectangle of each resolved tile.
Instr_Print_GPU :: struct {
	r: ^D3D11_Renderer,
	staging: [INSTR_READBACKS]^d3d11.ITexture2D,
	print: ^Instr_Print,
}

// Submit two later copies before mapping the oldest. Only the export
// thread touches the immediate context, including during the final drain.
INSTR_READBACKS :: 3

instr_gpu_release :: proc(g: ^Instr_Print_GPU) {
	for &texture in g.staging { safe_release(&texture) }
}

instr_gpu_copy :: proc(g: ^Instr_Print_GPU,index,x,y,w,h: int) -> bool {
	r := g.r
	slot := &g.staging[index%len(g.staging)]
	if slot^ == nil {
		desc := d3d11.TEXTURE2D_DESC{
			Width=r.width,Height=r.height,MipLevels=1,ArraySize=1,Format=.R8G8B8A8_UNORM,
			SampleDesc={Count=1},Usage=.STAGING,CPUAccessFlags={.READ},
		}
		if r.device->CreateTexture2D(&desc,nil,slot) < 0 { return false }
	}
	box := d3d11.BOX{left=u32(x),top=u32(y),right=u32(x+w),bottom=u32(y+h),back=1}
	r.ctx->CopySubresourceRegion(slot^,0,0,0,0,r.color_tex,0,&box)
	return true
}

instr_gpu_read :: proc(g: ^Instr_Print_GPU,index,w,h: int,out: []u8,stride: int,alpha_only := false) -> bool {
	ctx := g.r.ctx
	texture := g.staging[index%len(g.staging)]
	mapped: d3d11.MAPPED_SUBRESOURCE
	if ctx->Map(texture,0,.READ,{},&mapped) < 0 { return false }
	defer ctx->Unmap(texture,0)
	for row in 0..<h {
		src := ([^]u8)(mapped.pData)[row*int(mapped.RowPitch):][:4*w]
		if alpha_only {
			for col in 0..<w { out[row*stride+col] = src[4*col+3] }
		} else { copy(out[4*row*stride:][:4*w],src) }
	}
	return true
}

instr_gpu_pixels :: proc(g: ^Instr_Print_GPU,k: ^K3_Frame_List,x,y,w,h: int,out: []u8,alpha_only := false) -> bool {
	r := g.r
	r.design_valid = false
	k.full_upload = true
	k.cb.dim_alpha,k.cb.copy_alpha = 1,1
	// Geometry remains in page millimeters. Only placement and cover rectangles
	// change across tiles, so the GPU records are uploaded once per crop.
	draws := k.draws
	k.draws = make([dynamic]K3_Draw,len(draws))
	defer { delete(k.draws); k.draws = draws }
	vp := d3d11.VIEWPORT{Width=f32(r.width),Height=f32(r.height),MaxDepth=1}
	r.ctx->RSSetViewports(1,&vp)
	rw,rh := int(r.width),int(r.height)
	cols := (w+rw-1)/rw
	count := cols*((h+rh-1)/rh)
	for n in 0..<count+INSTR_READBACKS-1 {
		if intrinsics.atomic_load(&g.print.state) == .Canceled { return false }
		if n < count {
			i,j := n%cols*rw,n/cols*rh
			tw,th := min(w-i,rw),min(h-j,rh)
			origin := Vec2{f32(x+i),f32(y+j)}
			for d,index in draws {
				k.draws[index] = d
				item := &k.draws[index]
				item.pose = {origin=-origin,rotation={1,0}}
				if d.cover != {} {
					item.cover = {d.cover.x0-origin.x,d.cover.y0-origin.y,d.cover.x1-origin.x,d.cover.y1-origin.y}
				}
			}
			zero: [4]f32
			r.ctx->ClearRenderTargetView(r.msaa_rtv,&zero)
			k.cb.clip_rect = {0,0,f32(tw),f32(th)}
			if !render_k3_pass(r,{0,0,f32(tw),f32(th)},k,nil) { return false }
			r.ctx->OMSetRenderTargets(0,nil,nil)
			r.ctx->ResolveSubresource(r.color_tex,0,r.msaa_color_tex,0,.R8G8B8A8_UNORM)
			if !instr_gpu_copy(g,n,0,0,tw,th) { return false }
		}
		oldest := n-(INSTR_READBACKS-1)
		if oldest < 0 { continue }
		i,j := oldest%cols*rw,oldest/cols*rh
		at := (j*w+i)*(alpha_only ? 1 : 4)
		if !instr_gpu_read(g,oldest,min(w-i,rw),min(h-j,rh),out[at:],w,alpha_only) { return false }
	}
	return true
}

instr_arrow_mask :: proc(g: ^Instr_Print_GPU,sections: []Arrow_Section,scale: f64,width,height: int) -> (m: Arrow_Mask,ok: bool) {
	lo,hi := Vec2_f64{f64(width),f64(height)},Vec2_f64{}
	for s in sections {
		for k in 0 ..< 2 {
			lo[k] = min(lo[k],min(s.a[k],s.b[k])*scale)
			hi[k] = max(hi[k],max(s.a[k],s.b[k])*scale)
		}
	}
	m.x,m.y = max(0,int(lo.x)),max(0,int(lo.y))
	m.w,m.h = min(width,int(math.ceil(hi.x)))-m.x,min(height,int(math.ceil(hi.y)))-m.y
	if m.w <= 0 || m.h <= 0 { return {},true }
	k := K3_Frame_List{cb={zoom=f32(scale)}}
	defer delete(k.records)
	defer delete(k.draws)
	for s in sections {
		append(&k.records,K3_Curve_GPU{ab={f32(s.a.x),f32(s.a.y),f32(s.b.x),f32(s.b.y)},anchor_pad={f32(s.alpha)/255,0}})
	}
	append(&k.draws,K3_Draw{op=.Ribbon,span={lines=u32(len(sections))},color=0xffffffff})
	m.pixels = make([]u8,m.w*m.h)
	if !instr_gpu_pixels(g,&k,m.x,m.y,m.w,m.h,m.pixels,true) {
		delete(m.pixels)
		return {},false
	}
	return m,true
}

instr_gpu_maps :: proc(g: ^Instr_Print_GPU,crop: Instr_Map_Crop,out: []u8) -> bool {
	p := g.print
	scale := f64(p.dpi)/25.4
	k := K3_Frame_List{cb={zoom=f32(scale)}}
	defer delete(k.records)
	defer delete(k.draws)
	stack := p.layers[crop.first:crop.end]
	shadow: [dynamic]BBox2_f64
	defer delete(shadow)
	box :: proc(b: BBox2_f64,scale: f64) -> Rect {
		return {f32(b.min.x*scale),f32(b.min.y*scale),f32(b.max.x*scale),f32(b.max.y*scale)}
	}
	for layer,i in stack {
		instr_map_shadow(stack,i,&shadow)
		for b in shadow {
			for d in MAP_SHADOW {
				for edge in instr_shadow_edges(b,d) {
					append(&k.draws,K3_Draw{op=.Tint,cover=box(edge,scale),color=MAP_SHADOW_ALPHA<<24})
				}
			}
		}
		face := box(layer.face,scale)
		append(&k.draws,K3_Draw{op=.Tint,cover=face,color=0xffffffff})
		first := u32(len(k.records))
		for tri in p.fills[layer.fill_start:layer.fill_end] {
			v := tri.points
			append(&k.records,k3_pack_curve_gpu({a=v[0],b=v[1]}, {},Vec2(v[2]),0,16))
		}
		if u32(len(k.records)) > first {
			append(&k.draws,K3_Draw{op=.Fill,span={first=first,lines=u32(len(k.records))-first}})
			append(&k.draws,K3_Draw{op=.Cover,cover=face,color=MAP_FILL})
		}
		for j := layer.line_start; j < layer.line_end; {
			width := p.maps[j].width
			start := u32(len(k.records))
			for j < layer.line_end && p.maps[j].width == width {
				l := p.maps[j]
				append(&k.records,k3_pack_curve_gpu({a=l.a,b=l.b},{},{},l.color,0))
				j += 1
			}
			append(&k.draws,K3_Draw{op=.Stroke,span={first=start,lines=u32(len(k.records))-start},stroke_hw=f32(max(0.5,width*scale*0.5))})
		}
		if layer.frame.no_tab { continue }
		tab := box(layer.tab,scale)
		append(&k.draws,K3_Draw{op=.Tint,cover=tab,color=MAP_TAB})
		buf: [2]u8
		text := sheet_rank_to_str(layer.rank,&buf)
		em := (layer.tab.max.y-layer.tab.min.y)*0.82
		center := (layer.tab.min+layer.tab.max)*0.5
		base := center+instr_tab_baseline(len(text),em)*Vec2_f64{1,-1}
		span := K3_Range{first=u32(len(k.records))}
		loops := instr_print_glyphs({text=text,size=em*72/25.4})
		point :: proc(v: Vec2_f64,base: Vec2_f64) -> Vec2_f64 { return base+v*Vec2_f64{25.4/72,-25.4/72} }
		for cubic in ([]bool{false,true}) {
			for loop in loops {
				for seg in loop.segments {
					if (seg.kind == .Cubic_Bezier) != cubic { continue }
					c := Draw_Curve{a=point(seg.p0,base),b=point(seg.p1,base)}
					if cubic {
						c.kind,c.u,c.v = .Cubic,point(seg.c1,base),point(seg.c2,base)
						span.curves += 1
					} else { span.lines += 1 }
					append(&k.records,k3_pack_curve_gpu(c,{},Vec2(center),0,16))
				}
			}
		}
		append(&k.draws,K3_Draw{op=.Fill,span=span},K3_Draw{op=.Cover,cover=tab,color=0xffffffff})
	}
	return instr_gpu_pixels(g,&k,crop.x,crop.y,crop.w,crop.h,out)
}
