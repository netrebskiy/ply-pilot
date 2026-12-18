package main

// All HLSL shaders are embedded as raw string literals for instant startup and zero runtime file I/O.

UI_SHADER_HLSL :: `
cbuffer UI_Globals : register(b0) {
	float2 viewport_size;
	float2 _pad;
	float4 _vector_data[2];
	float2 _vector_tail;
	uint2 dim_artwork;
	float2 stroke_pan;
	float stroke_scale;
	uint stroke_start;
	uint stroke_count;
	uint stroke_anchors;
	uint projected_start, projected_count;
	float2 projected_pan;
	float projected_scale;
	uint projected_first;
	float4 projected_clip;
	uint part_poses, part_pose_first, part_pose_count;
	uint stroke_first;
	uint2 masked_sources;
};

cbuffer Warp_Controls : register(b1) {
	float2 warp_grid;
	float2 warp_origin;
	float2 warp_x;
	float2 warp_y;
	float4 warp_offsets[128];
};

float4 warp_weights(float u, int i, int n) {
	float v = 1-u;
	float4 w = float4(-0.5*u*v*v, 1-2.5*u*u+1.5*u*u*u, 0.5*u+2*u*u-1.5*u*u*u, -0.5*v*u*u);
	if (i == 0) { w.y += 2*w.x; w.z -= w.x; w.x = 0; }
	if (i == n-2) { w.z += 2*w.w; w.y -= w.w; w.w = 0; }
	return w;
}

float2 warp_point(float2 uv) {
	int2 n = int2(warp_grid);
	float2 xy = saturate(uv)*(n-1);
	int2 cell = min(int2(xy),n-2);
	float4 wx = warp_weights(xy.x-cell.x,cell.x,n.x);
	float4 wy = warp_weights(xy.y-cell.y,cell.y,n.y);
	float2 p = warp_origin + uv.x*warp_x + uv.y*warp_y;
	[unroll] for (int y=0; y<4; ++y) {
		float2 row = 0;
		[unroll] for (int x=0; x<4; ++x) {
			int2 ij = clamp(cell+int2(x,y)-1,0,n-1);
			int k = ij.y*n.x+ij.x;
			float4 pair = warp_offsets[k >> 1];
			row += wx[x]*((k & 1) ? pair.zw : pair.xy);
		}
		p += wy[y]*row;
	}
	return p;
}

struct UI_Quad_GPU {
	float4 rect;          // x0, y0, x1, y1 (screen px)
	float4 clip_rect;     // x0, y0, x1, y1 (screen px)
	float4 uv_rect;       // u0, v0, u1, v1 (or origin.xy, step_px, radius_px for bullet grid)
	uint   color;         // RGBA8
	uint   border_color;  // RGBA8
	float  corner_radius; // px
	uint   flags_border;  // low 16 bits = flags (bit 0: glyph, bit 1: shadow, bit 2: bullet grid), high 16 bits = border_px * 16
};

StructuredBuffer<UI_Quad_GPU> g_quads : register(t0);
StructuredBuffer<UI_Quad_GPU> g_strokes : register(t2);
StructuredBuffer<UI_Quad_GPU> g_projected : register(t3);
Texture2D<float>              g_font  : register(t1);
SamplerState                  g_samp  : register(s0);

struct VS_Out {
	float4 pos           : SV_POSITION;
	float2 px_pos        : TEXCOORD0;
	float2 uv            : TEXCOORD1;
	nointerpolation float4 rect          : TEXCOORD2;
	nointerpolation float4 clip_rect     : TEXCOORD3;
	nointerpolation float4 color         : COLOR0;
	nointerpolation float4 border_color  : COLOR1;
	nointerpolation float  corner_radius : TEXCOORD4;
	nointerpolation float  border_px     : TEXCOORD5;
	nointerpolation uint   flags         : TEXCOORD6;
	nointerpolation float4 uv_rect       : TEXCOORD7;
};

float4 unpack_rgba8(uint c) {
	return float4(
		float(c & 0xFFu) / 255.0,
		float((c >> 8u) & 0xFFu) / 255.0,
		float((c >> 16u) & 0xFFu) / 255.0,
		float((c >> 24u) & 0xFFu) / 255.0
	);
}

VS_Out vs_main(uint vid : SV_VertexID, uint iid : SV_InstanceID) {
	// Strip uses the same diagonal and winding as the original two triangles.
	static const float2 CORNERS[4] = {
		float2(1.0, 0.0),
		float2(1.0, 1.0),
		float2(0.0, 0.0),
		float2(0.0, 1.0),
	};

	UI_Quad_GPU q;
	float4 placement = 0;
	float2 axis = 0;
	bool projected = iid >= projected_start && iid < projected_start + projected_count;
	if (iid >= projected_start + projected_count) iid -= projected_count;
	bool retained = projected || (iid >= stroke_start && iid < stroke_start + stroke_count);
	if (retained) {
		uint index = iid-stroke_start;
		uint anchor = !projected && stroke_anchors == 1 ? index%3 : 0;
		if (projected) {
			q = g_projected[projected_first+iid-projected_start];
			// Suppress just the baked copies replaced by live score instances.
			if (masked_sources.x && q.flags_border != 128u &&
			    q.clip_rect.y >= float(masked_sources.x) && q.clip_rect.y <= float(masked_sources.y))
				q.flags_border = 256u;
			uint entry = uint(max(0.0,q.clip_rect.x))-part_pose_first;
			if (part_poses && entry < part_pose_count) {
				UI_Quad_GPU pose = g_quads[part_poses-1 + entry];
				placement = pose.rect;
				axis = pose.uv_rect.xy;
			}
		} else {
			q = g_strokes[stroke_first + (stroke_anchors == 1 ? index/3 : index)];
			// At subpixel spans both opaque handle interiors completely
			// cover the segment. Combine only consecutive records so the
			// painter's order is unchanged, including selected endpoints.
			bool compact = stroke_anchors == 3;
			bool shortLine = stroke_anchors == 1 && !dim_artwork.x && projected_clip.z > projected_clip.x &&
			                 all(abs(q.uv_rect.xy-q.uv_rect.zw)*stroke_scale <= 1);
			[branch] if (compact || shortLine) {
				VS_Out pair = (VS_Out)0;
				if (anchor) return pair;
				float4 ends = round(q.uv_rect*stroke_scale + stroke_pan.xyxy);
				float2 lo = min(ends.xy,ends.zw)-3, hi = max(ends.xy,ends.zw)+3;
				uint segment = compact ? index : index/3;
				uint next = segment ^ 1u;
				if (next < (compact ? stroke_count : stroke_count/3)) {
					UI_Quad_GPU other = g_strokes[stroke_first + next];
					float4 more = round(other.uv_rect*stroke_scale + stroke_pan.xyxy);
					float2 l = min(lo,min(more.xy,more.zw)-3);
					float2 h = max(hi,max(more.xy,more.zw)+3);
					if (all(h-l <= 9) && (compact || all(abs(other.uv_rect.xy-other.uv_rect.zw)*stroke_scale <= 1))) {
						if (segment & 1u) return pair;
						lo = l;
						hi = h;
						pair.uv_rect = more;
						pair.flags = 16u | ((other.border_color & 3u)<<2);
					}
				}
				float2 p = lerp(max(lo,projected_clip.xy),min(hi,projected_clip.zw),CORNERS[vid]);
				pair.pos = float4(p/viewport_size*float2(2,-2)+float2(-1,1),0,1);
				pair.rect = ends;
				if (any(hi <= projected_clip.xy) || any(lo >= projected_clip.zw)) pair.pos = 0;
				pair.flags |= 16384u | (q.border_color & 3u);
				return pair;
			}
			if (stroke_anchors == 2) q.uv_rect = float4(warp_point(q.uv_rect.xy),warp_point(q.uv_rect.zw));
		}
		if (projected_clip.z > projected_clip.x) q.clip_rect = projected_clip;
		if (anchor) {
			bool selected = (q.border_color & anchor) != 0;
			q.uv_rect.xy = anchor == 1 ? q.uv_rect.xy : q.uv_rect.zw;
			q.color = selected ? 0xff40b4ffu : 0xff231b16u;
			q.border_color = selected ? 0u : 0xfff4c494u;
			q.flags_border = selected ? 0u : (16u << 16);
		}
		float2 pan = projected ? projected_pan : stroke_pan;
		float scale = projected ? projected_scale : stroke_scale;
		float4 offset = pan.xyxy;
		if (q.flags_border == 128u) {
			q.rect = q.rect*scale + offset;
			q.flags_border |= 2048u;
		} else if (q.flags_border == 0u || q.flags_border == (16u << 16)) {
			float2 center = round(q.uv_rect.xy*stroke_scale + stroke_pan);
			q.rect = center.xyxy + float4(-3,-3,3,3);
			if (q.corner_radius == 0) q.flags_border |= 1024u;
		} else if (q.flags_border == 16u) {
			q.uv_rect = q.uv_rect*scale + offset;
			q.rect = float4(min(q.uv_rect.xy,q.uv_rect.zw)-1.25,max(q.uv_rect.xy,q.uv_rect.zw)+1.25);
			// Skip a line only when opaque handle interiors cover its entire
			// raster footprint. The translucent outer pixel must still blend.
			if (!projected && stroke_anchors == 1) {
				float2 a = round(q.uv_rect.xy), b = round(q.uv_rect.zw);
				float2 span = abs(q.uv_rect.xy - q.uv_rect.zw);
				if (all(span < 1.45) && (a.x == b.x || a.y == b.y))
					q.rect = -2.0;
			}
		} else if (q.flags_border == 32u) {
			q.uv_rect.xy = q.uv_rect.xy*scale + pan;
			q.corner_radius *= scale;
			q.rect = q.uv_rect.xyxy + float4(-1,-1,1,1)*(q.corner_radius+2);
		} else {
			q.rect = q.rect*scale + offset;
			q.uv_rect = q.uv_rect*scale + offset;
		}
	} else {
		if (iid >= stroke_start) iid -= stroke_count;
		q = g_quads[iid];
		if (q.flags_border & 32768u) {
			UI_Quad_GPU pose = g_quads[iid-1];
			placement = pose.rect;
			axis = pose.uv_rect.xy;
		}
	}
	if (q.flags_border == 256u) {
		VS_Out culled = (VS_Out)0;
		culled.pos = float4(-2.0, -2.0, -2.0, 1.0);
		return culled;
	}
	float2 t = CORNERS[vid];
	float2 px;
	if ((q.flags_border & 64u) != 0u) {
		// Cubic endpoints and controls. Bound the preview by their convex hull.
		float2 lo = min(min(q.rect.xy, q.rect.zw), min(q.uv_rect.xy, q.uv_rect.zw)) - 2;
		float2 hi = max(max(q.rect.xy, q.rect.zw), max(q.uv_rect.xy, q.uv_rect.zw)) + 2;
		if (!any(axis) && (hi.x < q.clip_rect.x || lo.x > q.clip_rect.z || hi.y < q.clip_rect.y || lo.y > q.clip_rect.w)) {
			VS_Out culled = (VS_Out)0;
			culled.pos = float4(-2.0, -2.0, -2.0, 1.0);
			return culled;
		}
		px = lerp(lo, hi, t);
	} else {
		if (!any(axis) && (q.flags_border & 8192u) == 0u &&
		    (q.rect.z < q.clip_rect.x || q.rect.x > q.clip_rect.z ||
		     q.rect.w < q.clip_rect.y || q.rect.y > q.clip_rect.w)) {
			VS_Out culled = (VS_Out)0;
			culled.pos = float4(-2.0, -2.0, -2.0, 1.0);
			return culled;
		}
		px = lerp(q.rect.xy, q.rect.zw, t);
		// Long diagonals cover very little of their axis-aligned box.
		// Keep both round caps and a guard beyond the 1.25 px AA radius.
		float2 delta = q.uv_rect.zw - q.uv_rect.xy;
		[branch] if (retained && q.flags_border == 16u && all(abs(delta) > 12.0)) {
			float2 dir = normalize(delta);
			float2 corner = (t*2-1)*1.5;
			px = lerp(q.uv_rect.xy,q.uv_rect.zw,t.x) + dir*corner.x + float2(-dir.y,dir.x)*corner.y;
		}
	}

	float2 local_px = px;
	if (any(axis)) {
		float2 d = px - placement.xy;
		px = placement.zw + d.x*axis + d.y*float2(-axis.y,axis.x);
		q.flags_border |= 4096u;
	}
	if (q.flags_border & 8192u) {
		float2 center = (q.rect.xy + q.rect.zw) * 0.5;
		float2 d = px - center;
		float s, c;
		sincos(q.corner_radius, s, c);
		px = center + float2(c*d.x - s*d.y, s*d.x + c*d.y);
		q.corner_radius = 0;
	}
	float2 ndc;
	ndc.x = (px.x / max(viewport_size.x, 1.0)) * 2.0 - 1.0;
	ndc.y = 1.0 - (px.y / max(viewport_size.y, 1.0)) * 2.0;

	VS_Out o;
	o.pos = float4(ndc, 0.0, 1.0);
	o.px_pos = local_px;
	o.uv = lerp(q.uv_rect.xy, q.uv_rect.zw, t);
	if (projected) o.uv = (local_px - projected_pan) / projected_scale;
	if (q.flags_border & 32768u) o.uv = g_quads[iid-1].uv_rect.zw;
	if (q.flags_border == 640u) {
		// Inverse similarity transform. Interpolate the original screen
		// position across the fill quad, keeping stationary edges in place.
		float4 inversePose = g_quads[iid-1].rect;
		o.uv = inversePose.xy + px.x * inversePose.zw + px.y * float2(-inversePose.w,inversePose.z);
	}
	o.rect = q.rect;
	o.clip_rect = q.clip_rect;
	o.color = unpack_rgba8(q.color);
	if (dim_artwork.x && (retained || (iid+1 >= dim_artwork.x && iid < dim_artwork.y))) o.color.a *= 0.15;
	o.border_color = unpack_rgba8(q.border_color);
	o.corner_radius = q.corner_radius;
	o.border_px = float((q.flags_border >> 16u) & 0xFFFFu) / 16.0;
	o.flags = q.flags_border & 0xFFFFu;
	o.uv_rect = q.uv_rect;
	return o;
}

float rounded_box_sdf(float2 p, float2 half_size, float r) {
	float2 q = abs(p) - half_size + float2(r, r);
	return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

float sd_seg(float2 p, float2 a, float2 b) {
	float2 pa = p - a;
	float2 ba = b - a;
	float h = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-6), 0.0, 1.0);
	return length(pa - ba * h);
}

float sd_box_2d(float2 p, float2 b) {
	float2 d = abs(p) - b;
	return length(max(d, 0.0)) + min(max(d.x, d.y), 0.0);
}

float eval_ui_icon_sdf(uint id, float2 p, float st) {
	float d = 1e5;
	if (id == 1u) { // Chevron_Right
		d = min(sd_seg(p, float2(-0.24, -0.46), float2(0.28, 0.0)),
		        sd_seg(p, float2(0.28, 0.0), float2(-0.24, 0.46))) - st;
	} else if (id == 2u) { // Chevron_Down
		d = min(sd_seg(p, float2(-0.46, -0.24), float2(0.0, 0.28)),
		        sd_seg(p, float2(0.0, 0.28), float2(0.46, -0.24))) - st;
	} else if (id == 3u) { // Cube
		float2 tp = float2(0.0, -0.76);
		float2 tr = float2(0.66, -0.38);
		float2 br = float2(0.66, 0.38);
		float2 bt = float2(0.0, 0.76);
		float2 bl = float2(-0.66, 0.38);
		float2 tl = float2(-0.66, -0.38);
		d = min(min(sd_seg(p, tp, tr), sd_seg(p, tr, br)), sd_seg(p, br, bt));
		d = min(d, min(min(sd_seg(p, bt, bl), sd_seg(p, bl, tl)), sd_seg(p, tl, tp)));
		d = min(d, min(sd_seg(p, float2(0.0, 0.0), bt), min(sd_seg(p, float2(0.0, 0.0), tl), sd_seg(p, float2(0.0, 0.0), tr))));
		d -= st;
	} else if (id == 4u) { // Assembly (two grouped nodes)
		float b1 = abs(sd_box_2d(p - float2(0.20, -0.20), float2(0.38, 0.38))) - st;
		float b2 = abs(sd_box_2d(p - float2(-0.20, 0.20), float2(0.38, 0.38))) - st;
		d = min(b1, b2);
	} else if (id == 5u) { // Sheet
		float frm = abs(sd_box_2d(p, float2(0.58, 0.68))) - st;
		float mrk = abs(sd_box_2d(p - float2(0.28, 0.38), float2(0.14, 0.14))) - st;
		d = min(frm, mrk);
	} else if (id == 6u) { // Flat_Part (rounded profile + circular hole)
		float outer = abs(sd_box_2d(p, float2(0.56, 0.38)) - 0.14) - st;
		float hole  = abs(length(p - float2(-0.08, 0.0)) - 0.20) - st;
		d = min(outer, hole);
	} else if (id == 7u) { // Tag
		d = min(min(sd_seg(p, float2(-0.64, -0.44), float2(0.18, -0.44)),
		            sd_seg(p, float2(0.18, -0.44), float2(0.70, 0.0))),
		        min(sd_seg(p, float2(0.70, 0.0), float2(0.18, 0.44)),
		            sd_seg(p, float2(0.18, 0.44), float2(-0.64, 0.44))));
		d = min(d, sd_seg(p, float2(-0.64, 0.44), float2(-0.64, -0.44))) - st;
		d = min(d, length(p - float2(-0.34, 0.0)) - (st * 1.45));
	} else if (id == 8u) { // Check
		d = min(sd_seg(p, float2(-0.56, 0.04), float2(-0.14, 0.44)),
		        sd_seg(p, float2(-0.14, 0.44), float2(0.58, -0.42))) - st * 1.15;
	} else if (id == 9u) { // Warning
		d = min(min(sd_seg(p, float2(0.0, -0.68), float2(0.70, 0.62)),
		            sd_seg(p, float2(0.70, 0.62), float2(-0.70, 0.62))),
		        sd_seg(p, float2(-0.70, 0.62), float2(0.0, -0.68))) - st;
		d = min(d, sd_seg(p, float2(0.0, -0.22), float2(0.0, 0.16)) - st);
		d = min(d, length(p - float2(0.0, 0.40)) - (st * 1.3));
	} else if (id == 10u) { // Missing (circle + X)
		d = abs(length(p) - 0.64) - st;
		d = min(d, sd_seg(p, float2(-0.28, -0.28), float2(0.28, 0.28)) - st);
		d = min(d, sd_seg(p, float2(0.28, -0.28), float2(-0.28, 0.28)) - st);
	} else if (id == 11u) { // Plus
		d = min(sd_seg(p, float2(-0.52, 0.0), float2(0.52, 0.0)),
		        sd_seg(p, float2(0.0, -0.52), float2(0.0, 0.52))) - st * 1.1;
	} else if (id == 12u) { // Minus
		d = sd_seg(p, float2(-0.52, 0.0), float2(0.52, 0.0)) - st * 1.1;
	} else if (id == 13u) { // Link
		float l1 = abs(sd_box_2d(p - float2(-0.26, 0.0), float2(0.22, 0.10)) - 0.14) - st;
		float l2 = abs(sd_box_2d(p - float2(0.26, 0.0), float2(0.22, 0.10)) - 0.14) - st;
		d = min(min(l1, l2), sd_seg(p, float2(-0.14, 0.0), float2(0.14, 0.0)) - st);
	} else if (id == 14u) { // Flip
		float axis = sd_seg(p, float2(0.0, -0.66), float2(0.0, 0.66)) - st * 0.9;
		float arw = min(sd_seg(p, float2(-0.62, 0.0), float2(-0.22, 0.0)), sd_seg(p, float2(0.22, 0.0), float2(0.62, 0.0)));
		arw = min(arw, min(sd_seg(p, float2(-0.62, 0.0), float2(-0.40, -0.22)), sd_seg(p, float2(-0.62, 0.0), float2(-0.40, 0.22))));
		arw = min(arw, min(sd_seg(p, float2(0.62, 0.0), float2(0.40, -0.22)), sd_seg(p, float2(0.62, 0.0), float2(0.40, 0.22)))) - st;
		d = min(axis, arw);
	} else if (id == 18u) { // Arrow_Left
		d = min(sd_seg(p, float2(-0.50, 0.0), float2(0.50, 0.0)),
		        min(sd_seg(p, float2(-0.50, 0.0), float2(-0.04, -0.40)),
		            sd_seg(p, float2(-0.50, 0.0), float2(-0.04, 0.40)))) - st * 1.1;
	} else if (id == 19u) { // Arrow_Right
		d = min(sd_seg(p, float2(-0.50, 0.0), float2(0.50, 0.0)),
		        min(sd_seg(p, float2(0.50, 0.0), float2(0.04, -0.40)),
		            sd_seg(p, float2(0.50, 0.0), float2(0.04, 0.40)))) - st * 1.1;
	} else if (id == 20u) { // Diff
		float a0 = abs(sd_box_2d(p - float2(-0.20, -0.20), float2(0.36, 0.36))) - st;
		float a1 = abs(sd_box_2d(p - float2(0.20, 0.20), float2(0.36, 0.36))) - st;
		d = min(a0, a1);
	} else if (id == 21u) { // Checkout (left-pointing U-turn restore arrow)
		float2 q = p - float2(0.24, 0.12);
		float arc_d = (q.x >= 0.0) ? abs(length(q) - 0.34) : min(length(q - float2(0.0, -0.34)), length(q - float2(0.0, 0.34)));
		float top_shaft = sd_seg(p, float2(-0.46, -0.22), float2(0.24, -0.22));
		float bot_tail  = sd_seg(p, float2(-0.24, 0.46), float2(0.24, 0.46));
		float head = min(sd_seg(p, float2(-0.46, -0.22), float2(-0.14, -0.52)),
		                 sd_seg(p, float2(-0.46, -0.22), float2(-0.14, 0.08)));
		d = min(min(top_shaft, bot_tail), min(arc_d, head)) - st;
	} else if (id == 22u) { // Trash
		float lid = sd_seg(p, float2(-0.56, -0.36), float2(0.56, -0.36));
		float hdl = min(sd_seg(p, float2(-0.20, -0.36), float2(-0.20, -0.58)),
		                min(sd_seg(p, float2(-0.20, -0.58), float2(0.20, -0.58)),
		                    sd_seg(p, float2(0.20, -0.58), float2(0.20, -0.36))));
		float bin = min(sd_seg(p, float2(-0.42, -0.36), float2(-0.32, 0.60)),
		                min(sd_seg(p, float2(0.42, -0.36), float2(0.32, 0.60)),
		                    sd_seg(p, float2(-0.32, 0.60), float2(0.32, 0.60))));
		float ribs = min(sd_seg(p, float2(-0.14, -0.14), float2(-0.11, 0.38)),
		                 sd_seg(p, float2(0.14, -0.14), float2(0.11, 0.38)));
		d = min(min(lid, hdl), min(bin, ribs)) - st * 0.95;
	} else if (id == 23u) { // Bold
		float stem = sd_seg(p,float2(-0.36,-0.60),float2(-0.36,0.60));
		float bars = min(sd_seg(p,float2(-0.36,-0.60),float2(0.06,-0.60)),
		             min(sd_seg(p,float2(-0.36,0.00),float2(0.10,0.00)),
		                 sd_seg(p,float2(-0.36,0.60),float2(0.10,0.60))));
		float2 q = p - float2(p.y < 0 ? 0.06 : 0.10, p.y < 0 ? -0.30 : 0.30);
		float bowl = max(abs(length(q)-0.30), -q.x);
		d = min(min(stem,bars),bowl) - 0.125;
	} else if (id == 24u) { // Italic
		p.x += 0.30*p.y;
		d = min(sd_seg(p,float2(0,-0.60),float2(0,0.60)) - 0.105,
		        sd_seg(float2(p.x,abs(p.y)),float2(-0.29,0.60),float2(0.29,0.60)) - 0.075);
	} else if (id >= 25u && id <= 27u) { // Text alignment
		float shift = (float(id)-26.0)*0.28;
		float full = sd_seg(float2(p.x,abs(p.y+0.23)),float2(-0.68,0.45),float2(0.68,0.45));
		float shorter = sd_seg(float2(p.x-shift,abs(p.y-0.23)),float2(-0.40,0.45),float2(0.40,0.45));
		d = min(full,shorter)-0.085;
	} else if (id >= 28u && id <= 30u) {
		float lens = abs(length(float2(p.x,abs(p.y)+0.38))-0.86)-st;
		float pupil = id == 30u ? sd_seg(p,float2(-0.2,0),float2(0.2,0))-st : length(p)-0.19;
		d = min(lens,pupil);
		if (id == 29u) d = min(d,sd_seg(p,float2(-0.68,-0.68),float2(0.68,0.68))-st);
	}
	return d;
}

bool fill_cross(float2 p, float2 a, float2 b) {
	return (a.y > p.y) != (b.y > p.y) && p.x < a.x + (p.y-a.y)*(b.x-a.x)/(b.y-a.y);
}

// Even-odd coverage. The second span, when present, is the component mask.
bool fill_inside(float2 p, uint first, uint last, bool projected) {
	bool parity = false;
	// Odd records hold a scanline directory. A merged or edited span
	// has no matching length and uses the original interval traversal.
	[branch] if (last-first >= 512) {
		UI_Quad_GPU header;
		if (projected) header = g_projected[first+1];
		else header = g_quads[first+1];
		[branch] if (header.color < 4 && header.border_color == last-first) {
			float scale = projected ? g_projected[first+3].clip_rect.w : g_quads[first+3].clip_rect.w;
			uint band = uint(clamp((p.y-header.clip_rect.w)*scale,0.0,127.0));
			uint slot = first+5+2*band;
			UI_Quad_GPU range;
			if (projected) range = g_projected[slot];
			else range = g_quads[slot];
			last = first+uint(range.clip_rect.w);
			first += range.border_color;
		}
	}
	[loop] for (uint j=first; j<last; j++) {
		UI_Quad_GPU e;
		if (projected) e = g_projected[j];
		else e = g_quads[j];
		uint run = e.color >> 2;
		if (run && (p.y < asfloat(e.border_color) || p.y >= e.clip_rect.w)) {
			j += run - 1;
			continue;
		}
		e.color &= 3u;
		if (p.y < e.clip_rect.x || p.y >= e.clip_rect.y || p.x >= e.clip_rect.z) continue;
		if (e.color == 0u) {
			if (p.x < min(e.rect.x, e.rect.z)) {
				parity = parity != ((e.rect.y > p.y) != (e.rect.w > p.y));
			} else {
				parity = parity != fill_cross(p,e.rect.xy,e.rect.zw);
			}
		} else if (e.color == 1u) {
			float min_x = min(min(e.rect.x, e.rect.z), min(e.uv_rect.x, e.uv_rect.z));
			if (p.x < min_x) {
				parity = parity != ((e.rect.y > p.y) != (e.rect.w > p.y));
			} else {
				float2 a = e.rect.xy;
				[loop] for (int k=1; k<=24; k++) {
					float t=k/24.0, s=1-t;
					float2 b = s*s*s*e.rect.xy + 3*s*t*(s*e.uv_rect.xy+t*e.uv_rect.zw) + t*t*t*e.rect.zw;
					parity = parity != fill_cross(p,a,b);
					a=b;
				}
			}
		} else {
			float2 d = p-e.uv_rect.xy;
			float h = e.corner_radius*e.corner_radius-d.y*d.y;
			if (h <= 0) continue;
			if (e.color == 3u) {
				parity = parity != (d.x*d.x < h);
			} else {
				[unroll] for (int signX=-1; signX<=1; signX+=2) {
					float x = signX*sqrt(h);
					float angle = frac((atan2(d.y,x)-e.uv_rect.z)/6.28318531)*6.28318531;
					if (x > d.x && angle < e.uv_rect.w) parity = !parity;
				}
			}
		}
	}
	return parity;
}

float4 ps_main(VS_Out i) : SV_TARGET {
	[branch] if (i.flags & 16384u) {
		// Composite coverage in painter order before evaluating the shared palette.
		float4 dx = abs(i.pos.x-float4(i.rect.xz,i.uv_rect.xz));
		float4 dy = abs(i.pos.y-float4(i.rect.yw,i.uv_rect.yw));
		float4 d = max(dx,dy);
		float4 a = (d <= 3)*(1-(d > 2)*(2.0/27));
		if (!(i.flags & 16u)) a.zw = 0;
		float4 w = a;
		w.xyz *= 1-a.w;
		w.xy *= 1-a.z;
		w.x *= 1-a.y;
		float alpha = dot(w,1.0);
		w /= max(alpha,0.001);
		float4 selected = (i.flags & uint4(1,2,4,8)) != 0;
		float4 border = (d > 1)*(2.0/27)+(d > 2)*(23.0/27);
		float3 rgb = float3(22,27,35) + float3(126,169,209)*dot(w*(1-selected),border)
		           + float3(233,153,29)*dot(w,selected);
		return float4(rgb/255.0,alpha);
	}
	// Per-quad clip evaluation (zero scissor state switches)
	float2 clip_pos = (i.flags & (4096u|8192u)) ? i.pos.xy : i.px_pos;
	if (clip_pos.x < i.clip_rect.x || clip_pos.y < i.clip_rect.y ||
		clip_pos.x > i.clip_rect.z || clip_pos.y > i.clip_rect.w) {
		discard;
	}
	if ((i.flags & 1024u) != 0u) {
		// Six-pixel square handles are snapped to integer coordinates.
		// At pixel centers the generic box SDF has only three possible values.
		float2 delta = abs(i.px_pos - (i.rect.xy + 3));
		float d = max(delta.x,delta.y);
		float border = d > 2 ? 25.0/27 : (d > 1 ? 2.0/27 : 0);
		float4 col = lerp(i.color,i.border_color,border*i.border_color.a);
		col.a *= d > 2 ? 25.0/27 : 1;
		return col;
	}
	if ((i.flags & 128u) != 0u) {
		uint4 span = uint4(i.uv_rect);
		bool projected = (i.flags & 2048u) != 0;
		// Raster interpolation can put the same pixel on opposite sides
		// of a horizontal edge in the screen and world-space streams.
		float2 pointPos = i.pos.xy;
		if (i.flags & 4096u) pointPos = projected ? i.uv : i.px_pos;
		else if (projected) {
			precise float2 delta = pointPos - projected_pan;
			precise float2 local = delta / projected_scale;
			precise float2 residual = delta - local * projected_scale;
			pointPos = local + residual / projected_scale;
		}
		bool inside = fill_inside(pointPos,span.x,span.y,projected);
		if ((i.flags & 512u) != 0u) {
			if (inside == fill_inside(i.uv,span.y,span.z,false)) discard;
			return i.color;
		}
		if (!inside) discard;
		if (span.w > span.z && !fill_inside(pointPos,span.z,span.w,projected)) discard;
		return i.color;
	}
	if ((i.flags & 1u) != 0u) {
		float cov = g_font.Sample(g_samp, i.uv);
		float4 col = i.color;
		col.a *= cov;
		if (col.a <= 0.004) {
			discard;
		}
		return col;
	}

	if ((i.flags & 112u) != 0u) {
		float d = 1e6;
		if ((i.flags & 16u) != 0u) {
			d = sd_seg(i.px_pos, i.uv_rect.xy, i.uv_rect.zw);
		} else if ((i.flags & 32u) != 0u) {
			float2 v = i.px_pos - i.uv_rect.xy;
			d = abs(length(v) - i.corner_radius);
			if (d > 1.3) discard;
			float angle = atan2(v.y, v.x) - i.uv_rect.z;
			if (frac(angle / 6.28318531) * 6.28318531 > i.uv_rect.w) discard;
		} else {
			float2 prev = i.rect.xy;
			[loop] for (int k = 1; k <= 24; ++k) {
				float t = k / 24.0, s = 1.0 - t;
				float2 p = s*s*s*i.rect.xy + 3*s*t*(s*i.uv_rect.xy + t*i.uv_rect.zw) + t*t*t*i.rect.zw;
				d = min(d, sd_seg(i.px_pos, prev, p));
				prev = p;
			}
		}
		// Evaluate coverage in the origin placement, including its holes.
		if (i.flags & 32768u) {
			if (d >= 1.25 || projected_scale <= 0) discard;
			if (!fill_inside((i.px_pos-projected_pan)/projected_scale,uint(round(i.uv.x)),uint(round(i.uv.y)),true)) discard;
		}
		return float4(i.color.rgb, i.color.a * saturate(1.25 - d));
	}

	if ((i.flags & 4u) != 0u) {
		// O(1) 1-quad procedural bullet grid for Vector Space
		float step_px = max(i.uv_rect.z, 6.0);
		float rad_px = max(i.uv_rect.w, 0.8);
		float2 rel = i.px_pos - i.uv_rect.xy;
		float2 cell = frac(rel / step_px + 0.5) - 0.5;
		float dist = length(cell * step_px);
		float a = 1.0 - smoothstep(rad_px - 0.55, rad_px + 0.55, dist);
		if (a <= 0.004) {
			discard;
		}
		return float4(i.color.rgb, i.color.a * a);
	}

	float2 center = 0.5 * (i.rect.xy + i.rect.zw);

	if ((i.flags & 8u) != 0u) {
		float icon_sz = max(i.uv_rect.z, 8.0);
		float px_scale = 2.0 / icon_sz;
		float2 np = (i.px_pos - center) * px_scale;
		float st = max(i.uv_rect.y, 1.2) * 0.5 * px_scale;
		uint icon_id = uint(i.uv_rect.x + 0.5);
		float d = eval_ui_icon_sdf(icon_id, np, st);
		float a = 1.0 - smoothstep(-0.85 * px_scale, 0.85 * px_scale, d);
		float4 col = i.color;
		col.a *= a;
		if (col.a <= 0.004) {
			discard;
		}
		return col;
	}

	float2 half_size = 0.5 * (i.rect.zw - i.rect.xy);

	if ((i.flags & 2u) != 0u) {
		// Soft SDF drop shadow
		float softness = max(i.corner_radius, 6.0);
		float2 inner_half = max(half_size - float2(softness, softness), float2(1.0, 1.0));
		float d = rounded_box_sdf(i.px_pos - center, inner_half, min(softness * 0.5, min(inner_half.x, inner_half.y)));
		float a = 1.0 - smoothstep(-softness * 0.2, softness, d);
		float4 col = i.color;
		col.a *= a * a;
		if (col.a <= 0.004) {
			discard;
		}
		return col;
	}

	float r = min(i.corner_radius, min(half_size.x, half_size.y));
	float d = rounded_box_sdf(i.px_pos - center, half_size, r);

	float aa = 0.75;
	float outer_alpha = 1.0 - smoothstep(-aa, aa, d);
	if (outer_alpha <= 0.004) {
		discard;
	}

	float4 col = i.color;
	if (i.border_px > 0.01) {
		float border_mask = smoothstep(-i.border_px - aa, -i.border_px + aa, d);
		col = lerp(col, i.border_color, border_mask * i.border_color.a);
	}
	col.a *= outer_alpha;
	return col;
}
`

BREP_POSE_HLSL :: `
struct BodyPose { float4 rotation; float4 offset; float4 pivot; float4 sx; float4 sy; float4 sz; };
StructuredBuffer<BodyPose> poses : register(t4);
float3 rotate_body(float3 p, float4 q) {
	return p + 2.0 * cross(q.xyz, cross(q.xyz, p) + q.w * p);
}
float3 position_body(float3 p, uint id) {
	BodyPose b = poses[id];
	float3 d = p - b.pivot.xyz;
	d += b.sx.xyz*d.x + b.sy.xyz*d.y + b.sz.xyz*d.z;
	return rotate_body(d, b.rotation) + b.pivot.xyz + b.offset.xyz;
}
`

BREP_MESH_SHADER_HLSL :: BREP_POSE_HLSL + `
struct Plate { float4 origin; float4 axis; };
StructuredBuffer<Plate> plates : register(t5);

struct Score_Part_GPU {
	float4 origin_flags;      // xyz = basis.origin, w = asfloat(flags: bit0=planar, bit1=rolled, bit2=single_bend, bit3=reverse_normal)
	float4 u_tol;             // xyz = basis.u, w = plane_tol_mm
	float4 v_width;           // xyz = basis.v, w = bend.width
	float4 n_straight;        // xyz = basis.n, w = bend.straight
	float4 bend_start_dev;    // xyz = bend.start, w = bend.developed
	float4 bend_across_ang;   // xyz = bend.across, w = bend.angle
	float4 bend_along_flange; // xyz = bend.along, w = bend.flange
	float4 bend_radial_rad;   // xyz = bend.radial, w = length(bend.radial)
	float2 grid_min;
	float2 grid_inv_cell;
	uint2  grid_dims;
	uint   grid_offset;
	uint   fill_start;
	uint   fill_count;
	uint3  _pad;
	float4 fill_box;          // min.x, min.y, max.x, max.y
};

struct Score_Body_Link_GPU {
	float4 row0;
	float4 row1;
	float4 row2;
	uint   part_idx;
	uint   next_link;
	uint   has_xform;
	uint   _pad;
};

struct Score_Curve_GPU {
	float4 ab;       // a.x, a.y, b.x, b.y
	float4 uv;       // cubic: c1, c2; arc/circle: center.xy, start_ang, sweep_ang
	float4 bbox;     // curve: min.xy, max.xy; fill_edge: min_y, max_y, max_x, block_max_y
	uint   kind;     // 0=Line, 1=Cubic, 2=Arc, 3=Circle (fill_edge: kind | (run << 2))
	uint   color;    // curve: packed RGBA8; fill_edge: asuint(block_min_y)
	float  radius;
	uint   extra;    // fill_edge: asuint(min_x)
};

StructuredBuffer<Score_Part_GPU>      score_parts : register(t6);
StructuredBuffer<Score_Body_Link_GPU> score_links : register(t7);
StructuredBuffer<Score_Curve_GPU>     score_curves : register(t8);
StructuredBuffer<uint2>               score_grid_cells : register(t9);
StructuredBuffer<uint>                score_grid_ids : register(t10);

cbuffer Scene_Globals : register(b0) {
	float4x4 view_proj;
	float3   eye_pos;
	uint     selected_face;
	float3   light_dir;
	uint     hovered_face;
	uint     ghost_pass;
	uint     score_link_count;
	uint     illustration;
	uint     _pad1;
};
StructuredBuffer<uint> body_flags : register(t3);
uint get_body_flag(uint body_id) { return body_flags[body_id]; }

float3 score_project_3d_to_2d(Score_Part_GPU part, float3 p, float3 n) {
	float3 res = float3(0, 0, -1);
	uint flags = asuint(part.origin_flags.w);
	float3 origin = part.origin_flags.xyz;
	float3 u_ax = part.u_tol.xyz;
	float3 v_ax = part.v_width.xyz;
	float3 n_ax = part.n_straight.xyz;
	float tol = part.u_tol.w;

	if ((flags & 4u) != 0u) {
		float3 b_start = part.bend_start_dev.xyz;
		float  b_dev = part.bend_start_dev.w;
		float3 b_across = part.bend_across_ang.xyz;
		float  b_ang = part.bend_across_ang.w;
		float3 b_along = part.bend_along_flange.xyz;
		float  b_flange = part.bend_along_flange.w;
		float3 b_radial = part.bend_radial_rad.xyz;
		float  b_rad = max(part.bend_radial_rad.w, 1e-5);
		float  b_width = part.v_width.w;
		float  b_straight = part.n_straight.w;

		float x = dot(p - b_start, b_across);
		if (x >= -0.05 && x <= b_width + 0.05) {
			float3 d0 = p - origin;
			if (abs(dot(d0, n_ax)) <= tol && dot(n, n_ax) >= 0.85) {
				float y = dot(p - b_start, b_along);
				if (y >= -0.05 && y <= b_straight + 0.05) {
					res = float3(dot(d0, u_ax), dot(d0, v_ax), 1);
				}
			}
			if (res.z < 0.0) {
				float3 rad_unit = b_radial / b_rad;
				float3 cyl_c = b_start + b_across * clamp(x, 0.0, b_width) + b_along * b_straight - b_radial;
				float3 rel = p - cyl_c;
				if (abs(length(rel) - b_rad) <= max(tol, 0.15)) {
					float ang = atan2(dot(rel, b_along), dot(rel, rad_unit));
					if (ang >= -0.02 && ang <= b_ang + 0.02) {
						float3 exp_n = (rad_unit * cos(ang) + b_along * sin(ang)) * (dot(n_ax, rad_unit) >= 0.0 ? 1.0 : -1.0);
						if (dot(n, exp_n) >= 0.5) {
							float y = b_straight + clamp(ang / max(b_ang, 1e-6), 0.0, 1.0) * b_dev;
							float3 df = b_start + b_across * clamp(x, 0.0, b_width) + b_along * y - origin;
							res = float3(dot(df, u_ax), dot(df, v_ax), 1);
						}
					}
				}
			}
			if (res.z < 0.0 && b_flange > 1e-4) {
				float s, c;
				sincos(b_ang, s, c);
				float3 rad_unit = b_radial / b_rad;
				float3 p_exit = b_start + b_across * clamp(x, 0.0, b_width) + b_along * (b_straight + b_rad * s) + b_radial * (c - 1.0);
				float3 tangent = b_along * c - rad_unit * s;
				float3 fl_n = (rad_unit * c + b_along * s) * (dot(n_ax, rad_unit) >= 0.0 ? 1.0 : -1.0);
				if (abs(dot(p - p_exit, fl_n)) <= tol && dot(n, fl_n) >= 0.85) {
					float tail = dot(p - p_exit, tangent);
					if (tail >= -0.05 && tail <= b_flange + 0.05) {
						float y = b_straight + b_dev + clamp(tail, 0.0, b_flange);
						float3 df = b_start + b_across * clamp(x, 0.0, b_width) + b_along * y - origin;
						res = float3(dot(df, u_ax), dot(df, v_ax), 1);
					}
				}
			}
		}
	} else if ((flags & 2u) != 0u) {
		float3 dir = ((flags & 8u) != 0u) ? -n_ax : n_ax;
		if (dot(n, dir) >= 0.5) {
			float3 d = p - origin;
			res = float3(dot(d, u_ax), dot(d, v_ax), 1);
		}
	} else {
		float3 d = p - origin;
		if (abs(dot(d, n_ax)) <= tol && dot(n, n_ax) >= 0.85) {
			res = float3(dot(d, u_ax), dot(d, v_ax), 1);
		}
	}
	return res;
}

bool score_fill_cross(float2 p, float2 a, float2 b) {
	return (a.y > p.y) != (b.y > p.y) && p.x < a.x + (p.y - a.y) * (b.x - a.x) / (b.y - a.y);
}

bool score_fill_inside(float2 p, uint first, uint count) {
	uint last = first + count;
	bool parity = false;
	[loop] for (uint j = first; j < last; j++) {
		Score_Curve_GPU e = score_curves[j];
		uint run = e.kind >> 2u;
		if (run != 0u && (p.y < asfloat(e.color) || p.y >= e.bbox.w)) {
			j += run - 1u;
			continue;
		}
		uint kind = e.kind & 3u;
		if (p.y < e.bbox.x || p.y >= e.bbox.y || p.x >= e.bbox.z) continue;
		if (kind == 0u) {
			if (p.x < asfloat(e.extra)) {
				parity = parity != ((e.ab.y > p.y) != (e.ab.w > p.y));
			} else {
				parity = parity != score_fill_cross(p, e.ab.xy, e.ab.zw);
			}
		} else if (kind == 1u) {
			if (p.x < asfloat(e.extra)) {
				parity = parity != ((e.ab.y > p.y) != (e.ab.w > p.y));
			} else {
				float2 a = e.ab.xy;
				[loop] for (int k = 1; k <= 24; k++) {
					float t = k / 24.0, s = 1.0 - t;
					float2 b = s*s*s*e.ab.xy + 3.0*s*t*(s*e.uv.xy + t*e.uv.zw) + t*t*t*e.ab.zw;
					parity = parity != score_fill_cross(p, a, b);
					a = b;
				}
			}
		} else {
			float2 d = p - e.uv.xy;
			float h = e.radius * e.radius - d.y * d.y;
			if (h <= 0.0) continue;
			if (kind == 3u) {
				parity = parity != (d.x * d.x < h);
			} else {
				[unroll] for (int signX = -1; signX <= 1; signX += 2) {
					float x = signX * sqrt(h);
					float angle = frac((atan2(d.y, x) - e.uv.z) / 6.28318531) * 6.28318531;
					if (x > d.x && angle < e.uv.w) parity = !parity;
				}
			}
		}
	}
	return parity;
}

float score_sd_seg(float2 p, float2 a, float2 b) {
	float2 pa = p - a, ba = b - a;
	float h = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-8), 0.0, 1.0);
	return length(pa - ba * h);
}

float score_curve_dist(Score_Curve_GPU c, float2 p, float max_d) {
	if (p.x < c.bbox.x - max_d || p.x > c.bbox.z + max_d ||
	    p.y < c.bbox.y - max_d || p.y > c.bbox.w + max_d) return 1e9;
	if (c.kind == 0u) {
		return score_sd_seg(p, c.ab.xy, c.ab.zw);
	} else if (c.kind == 3u) {
		return abs(length(p - c.uv.xy) - c.radius);
	} else if (c.kind == 2u) {
		float2 v = p - c.uv.xy;
		float dr = abs(length(v) - c.radius);
		float angle = frac((atan2(v.y, v.x) - c.uv.z) / 6.28318531) * 6.28318531;
		if (angle <= c.uv.w) return dr;
		return min(length(p - c.ab.xy), length(p - c.ab.zw));
	} else {
		float d = 1e9;
		float2 prev = c.ab.xy;
		[loop] for (int k = 1; k <= 16; k++) {
			float t = k / 16.0, s = 1.0 - t;
			float2 q = s*s*s*c.ab.xy + 3.0*s*t*(s*c.uv.xy + t*c.uv.zw) + t*t*t*c.ab.zw;
			d = min(d, score_sd_seg(p, prev, q));
			prev = q;
		}
		return d;
	}
}

void score_eval_part(Score_Part_GPU part, float2 uv, float px_mm, inout float3 lit) {
	if (part.fill_count > 0u &&
	    uv.x >= part.fill_box.x && uv.x <= part.fill_box.z &&
	    uv.y >= part.fill_box.y && uv.y <= part.fill_box.w) {
		if (score_fill_inside(uv, part.fill_start, part.fill_count)) {
			lit = float3(80.0 / 255.0, 43.0 / 255.0, 22.0 / 255.0);
		}
	}
	if (part.grid_dims.x > 0u && part.grid_dims.y > 0u) {
		float2 fcell = (uv - part.grid_min) * part.grid_inv_cell;
		int2 cell = int2(floor(fcell));
		if (cell.x >= 0 && cell.y >= 0 && cell.x < int(part.grid_dims.x) && cell.y < int(part.grid_dims.y)) {
			uint2 span = score_grid_cells[part.grid_offset + uint(cell.y) * part.grid_dims.x + uint(cell.x)];
			float best_d = px_mm * 1.35;
			uint best_col = 0u;
			bool hit = false;
			[loop] for (uint k = 0u; k < span.y; k++) {
				Score_Curve_GPU c = score_curves[score_grid_ids[span.x + k]];
				float d = score_curve_dist(c, uv, best_d);
				if (d < best_d) {
					best_d = d;
					best_col = c.color;
					hit = true;
				}
			}
			if (hit) {
				float cov = saturate(1.15 - best_d / max(px_mm, 1e-5));
				float3 scol = float3(best_col & 255u, (best_col >> 8u) & 255u, (best_col >> 16u) & 255u) / 255.0;
				lit = lerp(lit, scol, cov);
			}
		}
	}
}

struct VS_In {
	float3 pos     : POSITION;
	float3 normal  : NORMAL;
	uint   face_id : TEXCOORD0;
	uint   body_id : TEXCOORD1;
};

struct VS_Out {
	float4 pos       : SV_POSITION;
	float3 world_pos : TEXCOORD0;
	float3 normal    : TEXCOORD1;
	nointerpolation uint face_id : TEXCOORD2;
	nointerpolation uint body_id : TEXCOORD3;
	float3 local_pos : TEXCOORD4;
	float3 local_normal : TEXCOORD5;
	float4 sheet : TEXCOORD7;
	nointerpolation uint style : TEXCOORD6;
};
StructuredBuffer<float4> material_coords : register(t5);
VS_Out vs_main(VS_In i, uint vertex : SV_VertexID) {
	VS_Out o;
	o.local_pos = i.pos;
	o.local_normal = i.normal;
	o.sheet = 0;
	o.style = 0;
	if (illustration != 0u) {
		o.sheet = material_coords[vertex];
		o.style = (uint)poses[i.body_id].offset.w | ((uint)poses[i.body_id].pivot.w << 24);
		i.pos = position_body(i.pos, i.body_id);
		BodyPose b = poses[i.body_id];
		float3 x = b.sx.xyz + float3(1,0,0), y = b.sy.xyz + float3(0,1,0), z = b.sz.xyz + float3(0,0,1);
		i.normal = rotate_body(normalize(cross(y,z)*i.normal.x + cross(z,x)*i.normal.y + cross(x,y)*i.normal.z), b.rotation);
	}
	o.pos = mul(view_proj, float4(i.pos, 1.0));
	o.world_pos = i.pos;
	o.normal = i.normal;
	o.face_id = i.face_id;
	o.body_id = i.body_id;
	return o;
}

struct PS_Out {
	float4 color    : SV_TARGET0;
	float  sel_mask : SV_TARGET1;
};

PS_Out ps_main(VS_Out i) {
	uint bf = get_body_flag(i.body_id);
	if ((bf & 128u) != 0u) {
		discard;
	}

	if (ghost_pass == 3u) {
		if ((bf & 257u) == 0u && i.face_id != selected_face) discard;
		PS_Out mask;
		mask.color = 1.0;
		mask.sel_mask = 1.0;
		return mask;
	}
	float3 n = normalize(i.normal);
	float3 v = normalize(eye_pos - i.world_pos);
	float3 l1 = normalize(light_dir);
	float3 l2 = normalize(float3(-0.55, -0.45, 0.70));

	float ndl1 = max(dot(n, l1), 0.0);
	float ndl2 = max(dot(n, l2), 0.0);
	float hemi = 0.5 + 0.5 * n.z;

	PS_Out o;
	if (illustration != 0u) {
		Plate p = plates[i.body_id];
		uint material = (i.style >> 24) & 7u;
		bool plywood = material == 1u || (material == 0u && (p.origin.w > 0.0 || i.sheet.w != 0));
		float3 base = plywood ? float3(0.918, 0.859, 0.784) : float3(0.72, 0.74, 0.77);
		bool cut = plywood && (i.sheet.w != 0 ? i.sheet.w > 0 : p.origin.w > 0.0 && abs(dot(normalize(i.local_normal),p.axis.xyz)) < 0.9999);
		if (!cut && (i.style & 0x08000000u))
			base = float3((i.style >> 16) & 255u, (i.style >> 8) & 255u, i.style & 255u) / 255.0;
		if (plywood) {
			float3 delta = i.local_pos - p.origin.xyz;
			float3 grain_pos = i.sheet.w != 0 ? float3(i.sheet.xy,0) : delta;
			float grain = sin(dot(grain_pos, float3(0.13, 1.7, 0.54)) + 0.6 * sin(grain_pos.x * 0.21));
			base += grain * 0.013;
			if (cut) {
				float t = i.sheet.w != 0 ? i.sheet.z : saturate(dot(delta,p.axis.xyz)/max(p.origin.w,1e-6));
				float aa = max(0.0001,0.5*fwidth(t));
				float layer = 1.0-smoothstep(0.22-aa,0.22+aa,abs(t-0.5));
				base *= lerp(float3(0.94,0.79,0.59),float3(0.63,0.42,0.27),layer);
			}
		}
		if (material == 3u) {
			float spec = pow(saturate(dot(n,normalize(l1 + v))), 24.0);
			base = base * (0.54 + 0.38 * ndl1 + 0.2 * hemi) + 0.36 * spec;
		} else base *= 0.83 + 0.12 * ndl1 + 0.09 * ndl2;
		if (bf & 1024u) base = lerp(base, 1.0, 0.75);
		if (!cut && (bf & 2048u)) base = lerp(base, float3(0.16, 0.66, 0.88), 0.14);
		if (i.face_id == hovered_face) base = lerp(base,float3(0.25,0.70,1.0),0.44);
		o.color = float4(base, 1.0);
		o.sel_mask = (bf & 1u) ? 1.0 : 0.0;
		return o;
	}
	if (ghost_pass != 0u) {
		// Git-diff ghost mesh for previous/removed geometry (translucent red)
		float3 ghost_col = ((bf & 256u) != 0u) ? float3(1.0, 0.34, 0.32) : float3(0.94, 0.26, 0.28);
		float rim = 1.0 - max(dot(n, v), 0.0);
		float3 lit_g = ghost_col * (0.48 + 0.45 * ndl1 + 0.35 * rim);
		float ga = ((bf & 256u) != 0u) ? 0.44 : 0.34;
		o.color = float4(saturate(lit_g), ga);
		o.sel_mask = 0.0;
		return o;
	}

	// Studio dark-theme crisp CAD aluminum / matte graphite palette
	float3 base_col = ((i.body_id & 1u) == 0u)
		? float3(0.68, 0.70, 0.74)
		: float3(0.58, 0.60, 0.64);

	if ((bf & 4u) != 0u && (bf & (8u | 16u | 32u | 64u)) == 0u) {
		// All view mode: subtle cool-slate tint for parts already laid flat
		base_col = lerp(base_col, float3(0.40, 0.46, 0.56), 0.48);
	}
	if ((bf & 64u) != 0u) {
		base_col = float3(0.32, 0.33, 0.36);
	}
	if ((bf & 8u) != 0u) {
		base_col = float3(0.24, 0.80, 0.44);
	} else if ((bf & 16u) != 0u) {
		base_col = float3(0.30, 0.84, 0.52);
	} else if ((bf & 32u) != 0u) {
		base_col = float3(0.90, 0.30, 0.32);
	}

	bool is_sel_part = (bf & 1u) != 0u;
	bool is_sel_face = (i.face_id == selected_face);
	bool is_diff_act = (bf & 256u) != 0u;
	if (!is_sel_part && !is_sel_face && (i.face_id == hovered_face || (bf & 2u) != 0u)) {
		base_col = lerp(base_col, float3(0.92, 0.92, 0.95), 0.35);
	}

	if (is_diff_act) {
		base_col = lerp(base_col, float3(1.0, 0.94, 0.60), 0.25);
	}
	if ((bf & 512u) != 0u) {
		base_col = lerp(base_col, float3(0.96, 0.68, 0.18), 0.72);
	}

	float3 h = normalize(l1 + v);
	float spec = pow(max(dot(n, h), 0.0), 32.0) * 0.22;

	float3 lit = base_col * (0.26 + 0.18 * hemi + 0.58 * ndl1 + 0.22 * ndl2) + float3(spec, spec, spec);
	if (score_link_count > 0u && i.body_id < score_link_count) {
		float3 ln = normalize(i.local_normal);
		float px_mm = max(length(fwidth(i.local_pos)), 1e-4);
		uint link_idx = i.body_id;
		[loop] for (uint guard = 0u; guard < 16u && link_idx != 0xFFFFFFFFu; guard++) {
			Score_Body_Link_GPU lnk = score_links[link_idx];
			if (lnk.part_idx != 0xFFFFFFFFu) {
				float3 lp = i.local_pos;
				float3 lnorm = ln;
				if (lnk.has_xform != 0u) {
					lp = float3(dot(lnk.row0.xyz, i.local_pos) + lnk.row0.w,
					            dot(lnk.row1.xyz, i.local_pos) + lnk.row1.w,
					            dot(lnk.row2.xyz, i.local_pos) + lnk.row2.w);
					lnorm = normalize(float3(dot(lnk.row0.xyz, ln),
					                         dot(lnk.row1.xyz, ln),
					                         dot(lnk.row2.xyz, ln)));
				}
				Score_Part_GPU part = score_parts[lnk.part_idx];
				float3 proj = score_project_3d_to_2d(part, lp, lnorm);
				if (proj.z > 0.0) {
					score_eval_part(part, proj.xy, px_mm, lit);
				}
			}
			link_idx = lnk.next_link;
		}
	}
	o.color = float4(saturate(lit), 1.0);
	o.sel_mask = (is_sel_part || is_sel_face || is_diff_act) ? 1.0 : 0.0;
	return o;
}
`

BREP_PICK_SHADER_HLSL :: BREP_POSE_HLSL + `
cbuffer Scene_Globals : register(b0) {
	float4x4 view_proj;
	float3   eye_pos;
	uint     selected_face;
	float3   light_dir;
	uint     hovered_face;
	uint     ghost_pass;
	uint     _scene_pad;
	uint     illustration;
	uint     _pad1;
};
StructuredBuffer<uint> body_flags : register(t3);
uint get_body_flag_pick(uint body_id) { return body_flags[body_id]; }

struct VS_In {
	float3 pos     : POSITION;
	float3 normal  : NORMAL;
	uint   face_id : TEXCOORD0;
	uint   body_id : TEXCOORD1;
};

struct VS_Out {
	float4 pos : SV_POSITION;
	nointerpolation uint face_id : TEXCOORD0;
	nointerpolation uint body_id : TEXCOORD1;
	float3 normal : TEXCOORD2;
};

VS_Out vs_main(VS_In i) {
	VS_Out o;
	o.normal = i.normal;
	if (illustration != 0u) i.pos = position_body(i.pos, i.body_id);
	o.pos = mul(view_proj, float4(i.pos, 1.0));
	o.face_id = i.face_id;
	o.body_id = i.body_id;
	return o;
}

uint4 ps_main(VS_Out i) : SV_TARGET {
	if ((get_body_flag_pick(i.body_id) & 128u) != 0u) {
		discard;
	}
	return uint4(i.face_id + 1u, asuint(i.normal));
}
`

BREP_EDGE_SHADER_HLSL :: BREP_POSE_HLSL + `
cbuffer Scene_Globals : register(b0) {
	float4x4 view_proj;
	float3   eye_pos;
	uint     selected_face;
	float3   light_dir;
	uint     hovered_face;
	uint     ghost_pass;
	uint     _scene_pad;
	uint     illustration;
	uint     _pad1;
};
StructuredBuffer<uint> body_flags : register(t3);
uint get_body_flag(uint body_id) { return body_flags[body_id]; }

struct VS_In {
	float3 pos     : POSITION;
	uint   edge_id : TEXCOORD0;
	uint   face_id : TEXCOORD1;
	uint   flags   : TEXCOORD2; // bit 31 marks a projected contour, edge_id holds its RGBA
};

struct VS_Out {
	float4 pos : SV_POSITION;
	nointerpolation uint face_id : TEXCOORD0;
	nointerpolation uint body_id : TEXCOORD1;
};

VS_Out vs_main(VS_In i) {
	VS_Out o;
	if (illustration != 0u) i.pos = position_body(i.pos, i.flags & 0x7fffffffu);
	o.pos = mul(view_proj, float4(i.pos, 1.0));
	o.face_id = i.face_id;
	o.body_id = i.flags;
	if (i.flags & 0x80000000u) o.face_id = i.edge_id;
	return o;
}

float4 ps_main(VS_Out i) : SV_TARGET {
	bool marking = (i.body_id & 0x80000000u) != 0u;
	uint bf = get_body_flag(i.body_id & 0x7fffffffu);
	if ((bf & 128u) != 0u) {
		discard;
	}
	if (ghost_pass == 3u) {
		if ((bf & 257u) == 0u && i.face_id != selected_face) discard;
		return (bf & 256u) ? float4(1.0, 0.90, 0.34, 0.12) : float4(0.55, 0.85, 1.0, 0.12);
	}
	if (illustration != 0u && (bf & 2048u)) return float4(0.1,0.48,0.86,1);
	if (illustration != 0u) return (bf & 1024u) ? float4(0.68,0.68,0.68,1) : float4(0.118,0.09,0.07,1);
	if (marking && ghost_pass == 0u) return float4(i.face_id & 255u, (i.face_id >> 8) & 255u, (i.face_id >> 16) & 255u, i.face_id >> 24)/255.0;
	if (ghost_pass != 0u) {
		return ((bf & 256u) != 0u) ? float4(1.0, 0.50, 0.46, 0.95) : float4(0.98, 0.34, 0.36, 0.78);
	}
	if ((bf & 256u) != 0u) {
		return float4(1.0, 0.90, 0.34, 1.0);
	}
	if ((bf & 8u) != 0u) {
		return float4(0.32, 0.98, 0.56, 1.0);
	}
	if ((bf & 16u) != 0u) {
		return float4(0.98, 0.78, 0.28, 1.0);
	}
	if ((bf & 32u) != 0u) {
		return float4(0.98, 0.38, 0.38, 1.0);
	}
	if ((bf & 64u) != 0u) {
		return float4(0.18, 0.19, 0.21, 1.0);
	}
	if ((bf & 4u) != 0u) {
		return float4(0.14, 0.17, 0.22, 1.0);
	}
	return float4(0.06, 0.06, 0.08, 1.0);
}
`

SSAO_SHADER_HLSL :: `
float4 clear_paper() : SV_TARGET { return 1.0; }
float4 clear_vector() : SV_TARGET {
	return float4(0.035, 0.035, 0.040, 1.0);
}

cbuffer SSAO_Globals : register(b0) {
	float4 vp_rect;      // x0, y0, w, h
	float  z_near;
	float  z_far;
	float  mm_per_px;
	float  ao_strength;
};
float4 canvas_grid(float4 pos : SV_POSITION) : SV_TARGET {
	float2 d = (frac((pos.xy-vp_rect.xy)/vp_rect.z + 0.5)-0.5)*vp_rect.z;
	return float4(0.087,0.09,0.106,1) + float4(0.22,0.22,0.24,0) * saturate(1.55-length(d));
}

Texture2DMS<float> g_depth : register(t0);

struct VS_Out {
	float4 pos : SV_POSITION;
};

VS_Out vs_main(uint vid : SV_VertexID) {
	// Fullscreen triangle covering active viewport
	float2 uv = float2((vid << 1u) & 2u, vid & 2u);
	VS_Out o;
	o.pos = float4(uv * float2(2.0, -2.0) + float2(-1.0, 1.0), 0.0, 1.0);
	return o;
}

float read_z(int2 p, int2 lo, int2 hi) {
	int2 c = clamp(p, lo, hi);
	float d = g_depth.Load(c, 0);
	return z_near + d * (z_far - z_near);
}

float4 ps_main(VS_Out i) : SV_TARGET {
	int2 px = int2(i.pos.xy);
	int2 lo = int2(vp_rect.xy);
	int2 hi = lo + int2(vp_rect.zw) - int2(1, 1);

	float d0 = g_depth.Load(clamp(px, lo, hi), 0);
	if (d0 >= 0.99995) {
		discard;
	}

	float z0 = z_near + d0 * (z_far - z_near);
	float zx = read_z(px + int2(1, 0), lo, hi) - read_z(px - int2(1, 0), lo, hi);
	float zy = read_z(px + int2(0, 1), lo, hi) - read_z(px - int2(0, 1), lo, hi);
	// Since v.z = z0 - zs = -(dz/dx * dx + dz/dy * dy), +zx/+zy makes dot(nrm, v) == 0 on all flat planes
	float3 nrm = normalize(float3(zx, zy, 2.0 * mm_per_px));

	// Per-pixel interleaved rotation angle (zero noise texture needed)
	float ang = frac(52.9829189 * frac(dot(float2(px)-vp_rect.xy, float2(0.06711056, 0.00583715)))) * 6.2831853;
	float ca = cos(ang);
	float sa = sin(ang);

	static const float2 TAPS[12] = {
		float2( 0.25,  0.10), float2(-0.22,  0.18), float2( 0.12, -0.26), float2(-0.18, -0.20),
		float2( 0.52,  0.24), float2(-0.48,  0.32), float2( 0.30, -0.50), float2(-0.36, -0.44),
		float2( 0.88,  0.16), float2(-0.82,  0.40), float2( 0.20, -0.90), float2(-0.56, -0.78),
	};

	float radius_px = 14.0;
	float radius_mm = max(radius_px * mm_per_px, 4.0);
	float z_bias = max(0.45, mm_per_px * 1.1);
	float occ = 0.0;
	[unroll]
	for (int t = 0; t < 12; t++) {
		float2 rtap = float2(TAPS[t].x * ca - TAPS[t].y * sa, TAPS[t].x * sa + TAPS[t].y * ca);
		float2 off_px = rtap * radius_px;
		int2 sp = px + int2(round(off_px));
		float ds = g_depth.Load(clamp(sp, lo, hi), 0);
		if (ds >= 0.99995) {
			continue;
		}
		float zs = z_near + ds * (z_far - z_near);
		float3 v = float3(off_px * mm_per_px, (z0 - z_bias) - zs);
		float dist = length(v);
		if (dist > 1e-3 && dist < radius_mm * 2.5) {
			float ndv = dot(nrm, v / dist);
			float range_w = saturate(1.0 - dist / (radius_mm * 2.5));
			occ += saturate(ndv - 0.28) * range_w;
		}
	}

	float shade = saturate((occ / 12.0) * ao_strength);
	return float4(0.0, 0.0, 0.0, min(shade * 0.62,ao_strength < 1.0 ? 0.14 : 1.0));
}
`

OUTLINE_SHADER_HLSL :: `
cbuffer Outline_Globals : register(b0) {
	float4 vp_rect;       // x0, y0, w, h
	float4 outline_color; // RGBA float
};

Texture2DMS<float> g_sel_mask : register(t0);

struct VS_Out {
	float4 pos : SV_POSITION;
};

VS_Out vs_main(uint vid : SV_VertexID) {
	float2 uv = float2((vid << 1u) & 2u, vid & 2u);
	VS_Out o;
	o.pos = float4(uv * float2(2.0, -2.0) + float2(-1.0, 1.0), 0.0, 1.0);
	return o;
}

float sample_mask(int2 p, int2 lo, int2 hi) {
	int2 c = clamp(p, lo, hi);
	float m = 0.0;
	m += g_sel_mask.Load(c, 0);
	m += g_sel_mask.Load(c, 1);
	m += g_sel_mask.Load(c, 2);
	m += g_sel_mask.Load(c, 3);
	return m * 0.25;
}

float4 ps_main(VS_Out i) : SV_TARGET {
	int2 px = int2(i.pos.xy);
	int2 lo = int2(vp_rect.xy);
	int2 hi = lo + int2(vp_rect.zw) - int2(1, 1);

	float coverage = sample_mask(px, lo, hi);
	return float4(outline_color.rgb, 0.5 * outline_color.a * coverage);
}
`

VECTOR_2D_SHADER_HLSL :: `
cbuffer UI_Globals : register(b0) {
	float2 viewport_size;
	float2 pan;
	float2 pivot;
	float2 delta;
	float2 rotation;
	float2 spacing;
	uint hover;
	float zoom_delta;
};

struct VS_In {
	float2 pos       : POSITION;
	uint   color     : COLOR0;
	float  dash_dist : TEXCOORD0;
	uint   dash_mode : TEXCOORD1;
	float4 transform : TEXCOORD2;
	uint2 info : TEXCOORD3;
};

struct VS_Out {
	float4 pos       : SV_POSITION;
	float2 px_pos    : TEXCOORD0;
	nointerpolation float4 color : COLOR0;
	float  dash_dist : TEXCOORD1;
	nointerpolation uint dash_mode : TEXCOORD2;
};

float4 unpack_rgba8(uint c) {
	return float4(
		float(c & 0xFFu) / 255.0,
		float((c >> 8u) & 0xFFu) / 255.0,
		float((c >> 16u) & 0xFFu) / 255.0,
		float((c >> 24u) & 0xFFu) / 255.0
	);
}

VS_Out vs_main(VS_In i) {
	VS_Out o;
	float2 ndc;
	float2 local = i.pos * i.transform.z + float2(-i.pos.y, i.pos.x) * i.transform.w;
	float2 center = i.transform.xy;
	if (i.info.x & 1u) {
		local *= 1.0 + zoom_delta;
		center = center * (1.0 + zoom_delta) + pan;
	}
	if (i.info.x & 2u) {
		float2 d = center - pivot;
		center = pivot + d * rotation.x + float2(-d.y,d.x) * rotation.y + d * spacing + delta;
		local = local * rotation.x + float2(-local.y,local.x) * rotation.y;
	}
	// Array cell coordinates share the transform constants with G/R/S.
	if (i.info.x & 4u) {
		center += float((i.info.x >> 8u) & 255u) * pivot + float(i.info.x >> 16u) * delta;
	}
	float2 p = local + center;
	ndc.x = (p.x / max(viewport_size.x, 1.0)) * 2.0 - 1.0;
	ndc.y = 1.0 - (p.y / max(viewport_size.y, 1.0)) * 2.0;
	o.pos = float4(ndc, 0.0, 1.0);
	o.px_pos = p;
	o.color = (i.info.y != 0 && i.info.y == hover) ? float4(248,248,252,255)/255.0 : unpack_rgba8(i.color);
	o.dash_dist = i.dash_dist;
	o.dash_mode = i.dash_mode;
	return o;
}

// A batch preserves painter order. Each instance covers a block of line pairs
// from the same packed 20-byte vertex stream used by the ordinary path.
Buffer<uint> line_words : register(t0);
VS_Out vs_batch(float4 pose : TEXCOORD2, uint2 info : TEXCOORD3, uint2 span : TEXCOORD4, uint vertex : SV_VertexID) {
	if (vertex >= span.y) {
		VS_Out empty = (VS_Out)0;
		empty.pos = float4(-2,-2,0,1);
		return empty;
	}
	uint offset = (span.x + vertex) * 5;
	VS_In v;
	v.pos = asfloat(uint2(line_words[offset],line_words[offset+1]));
	v.color = line_words[offset+2];
	v.dash_dist = asfloat(line_words[offset+3]);
	v.dash_mode = line_words[offset+4];
	v.transform = pose;
	v.info = info;
	return vs_main(v);
}

float4 ps_main(VS_Out i) : SV_TARGET {
	if (i.dash_mode != 0u) {
		// Crisp dashed line for git-diff removed/old vector contours
		float phase = fmod(abs(i.dash_dist), 10.0);
		if (phase > 5.5) {
			discard;
		}
	}
	return i.color;
}
`
