package main

import "core:math"
import d3d11 "vendor:directx/d3d11"

// Only a visible glass surface needs a resolved copy and a horizontal pass.
// Keep both at popup size. No allocation or additional draw in other views.
UI_Glass :: struct {
	width,height: u32,
	source: ^d3d11.ITexture2D,
	input,filtered: ^d3d11.IShaderResourceView,
	target: ^d3d11.IRenderTargetView,
	x,y: ^d3d11.IPixelShader,
}

glass_destroy :: proc(g: ^UI_Glass) {
	safe_release(&g.target)
	safe_release(&g.filtered)
	safe_release(&g.input)
	safe_release(&g.source)
	safe_release(&g.x)
	safe_release(&g.y)
	g^ = {}
}

glass_prepare :: proc(r: ^D3D11_Renderer,w,h: u32) -> bool {
	g := &r.glass
	if g.width>=w && g.height>=h { return true }
	// Reuse the same two textures for stacked popups and changing result counts.
	width,height := max(w,g.width),max(h,g.height)
	glass_destroy(g)
	defer if g.target==nil { glass_destroy(g) }
	x :: #load("../.build/shaders/glass_x.cso")
	y :: #load("../.build/shaders/glass_y.cso")
	if r.device->CreatePixelShader(raw_data(x),len(x),nil,&g.x)<0 ||
	   r.device->CreatePixelShader(raw_data(y),len(y),nil,&g.y)<0 { return false }
	desc := d3d11.TEXTURE2D_DESC{Width=width,Height=height,MipLevels=1,ArraySize=1,Format=.R8G8B8A8_UNORM,
	                            SampleDesc={Count=1},Usage=.DEFAULT,BindFlags={.SHADER_RESOURCE}}
	if r.device->CreateTexture2D(&desc,nil,&g.source)<0 ||
	   r.device->CreateShaderResourceView(g.source,nil,&g.input)<0 { return false }
	desc.BindFlags += {.RENDER_TARGET}
	tmp: ^d3d11.ITexture2D
	if r.device->CreateTexture2D(&desc,nil,&tmp)<0 { return false }
	defer tmp->Release()
	if r.device->CreateShaderResourceView(tmp,nil,&g.filtered)<0 ||
	   r.device->CreateRenderTargetView(tmp,nil,&g.target)<0 { return false }
	g.width,g.height = width,height
	return true
}

// Called between the ordinary UI and the translucent surface. The second
// pass uses the first quad of that surface so it shares its corner mask.
glass_draw :: proc(r: ^D3D11_Renderer,output: ^d3d11.IRenderTargetView,rect: [4]f32) {
	lo := Vec2{max(math.floor(rect.x),0),max(math.floor(rect.y),0)}
	hi := Vec2{min(math.ceil(rect.z),f32(r.width)),min(math.ceil(rect.w),f32(r.height))}
	if hi.x<=lo.x || hi.y<=lo.y { return }
	box := d3d11.BOX{left=u32(lo.x),top=u32(lo.y),right=u32(hi.x),bottom=u32(hi.y),back=1}
	if !glass_prepare(r,box.right-box.left,box.bottom-box.top) { return }
	g := &r.glass
	src: ^d3d11.IResource
	output->GetResource(&src)
	defer src->Release()
	r.ctx->OMSetRenderTargets(1,&g.target,nil)
	r.ctx->CopySubresourceRegion(g.source,0,0,0,0,src,0,&box)
	vp := d3d11.VIEWPORT{Width=hi.x-lo.x,Height=hi.y-lo.y,MaxDepth=1}
	r.ctx->RSSetViewports(1,&vp)
	r.ctx->VSSetShader(r.ssao_vs,nil,0)
	r.ctx->PSSetShader(g.x,nil,0)
	r.ctx->PSSetShaderResources(2,1,&g.input)
	r.ctx->Draw(3,0)

	dst := output
	r.ctx->OMSetRenderTargets(1,&dst,nil)
	vp.Width,vp.Height = f32(r.width),f32(r.height)
	r.ctx->RSSetViewports(1,&vp)
	r.ctx->VSSetShader(r.ui_vs,nil,0)
	r.ctx->PSSetShader(g.y,nil,0)
	r.ctx->PSSetShaderResources(2,1,&g.filtered)
	r.ctx->DrawInstanced(4,1,0,0)
	empty: ^d3d11.IShaderResourceView
	r.ctx->PSSetShaderResources(2,1,&empty)
	r.ctx->PSSetShader(r.ui_ps,nil,0)
}

