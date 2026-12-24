package main

// All HLSL shaders are embedded as raw string literals for instant startup and zero runtime file I/O.

// Both canvases draw dots behind their content.
CANVAS_DOTS_HLSL :: `
float4 canvas_dot(float2 pos, float3 grid) {
	float2 cell = frac((pos - grid.xy) / grid.z + 0.5) - 0.5;
	float a = 1.0 - smoothstep(0.55, 1.65, length(cell * grid.z));
	return float4(60, 65, 76, 190 * a) / 255.0;
}
`

UI_SHADER_HLSL :: `
cbuffer UI_Globals : register(b0) {
	float2 viewport_size : packoffset(c0.x);
	float2 graph_pan : packoffset(c0.z);
	uint ui_first : packoffset(c3.z);
};

struct UI_Quad_GPU {
	float4 rect;          // x0, y0, x1, y1 (screen px)
	float4 clip_rect;     // x0, y0, x1, y1 (screen px)
	float4 uv_rect;       // u0, v0, u1, v1
	uint   color;         // RGBA8
	uint   border_color;  // RGBA8
	float  corner_radius; // px
	uint   flags_border;  // low 16 bits = flags (bit 0: glyph, bit 1: shadow, bit 3: icon), high 16 bits = border_px * 16
};

StructuredBuffer<UI_Quad_GPU> g_quads : register(t0);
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

	UI_Quad_GPU q = g_quads[ui_first+iid];
	if (q.flags_border & 224u) {
		q.rect += graph_pan.xyxy;
		q.uv_rect += graph_pan.xyxy;
	}
	float2 t = CORNERS[min(vid,3u)];
	float2 px = lerp(q.rect.xy, q.rect.zw, t);
	// A hollow square frame needs only the ring within the AA footprint.
	// Other quads repeat their last vertex for the remaining strip vertices.
	if (q.flags_border & 16384u) {
		uint corner = (vid >> 1u) & 3u;
		t = float2(corner == 1u || corner == 2u, corner >= 2u);
		float width = float(q.flags_border >> 16u)/16.0 + 1;
		float2 pad = min(width,0.5*(q.rect.zw-q.rect.xy)) * (vid & 1u);
		px = lerp(q.rect.xy+pad,q.rect.zw-pad,t);
	}
	// Graph fills use two horizontal spans. Strokes use an oriented AA strip.
	if (q.flags_border & 128u) {
		px = lerp(lerp(q.rect.xy,q.rect.zw,t.x),lerp(q.uv_rect.xy,q.uv_rect.zw,t.x),t.y);
	} else if (q.flags_border & 64u) {
		px.x = lerp(lerp(q.rect.x,q.rect.z,t.x),lerp(q.uv_rect.x,q.uv_rect.z,t.x),t.y);
	} else if (q.flags_border & 32u) {
		float2 d = q.rect.zw-q.rect.xy;
		d /= max(length(d),0.00001);
		px = lerp(q.rect.xy,q.rect.zw,t.x) + ((2*t.x-1)*d+(2*t.y-1)*float2(-d.y,d.x))*(q.corner_radius+1);
	}
	float2 ndc;
	ndc.x = (px.x / max(viewport_size.x, 1.0)) * 2.0 - 1.0;
	ndc.y = 1.0 - (px.y / max(viewport_size.y, 1.0)) * 2.0;

	VS_Out o;
	o.pos = float4(ndc, 0.0, 1.0);
	o.px_pos = px;
	o.uv = lerp(q.uv_rect.xy, q.uv_rect.zw, t);
	o.rect = q.rect;
	o.clip_rect = q.clip_rect;
	o.color = unpack_rgba8(q.color);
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


// Separable Gaussian, sigma 6 px, radius 14. Pair adjacent taps with the
// linear clamp sampler. The intermediate texture is local to the popup.
Texture2D<float4> backdrop : register(t2);
float3 glass_filter(float2 p, float2 axis) {
	uint w,h;
	backdrop.GetDimensions(w,h);
	float2 pixel = 1.0 / float2(w,h);
	float2 uv = p * pixel;
	// The reusable textures can be larger than this particular popup.
	float4 rect = g_quads[ui_first].rect;
	float2 extent = min(ceil(rect.zw),viewport_size) - max(floor(rect.xy),0);
	float2 hi = (extent - 0.5) * pixel;
	float3 c = backdrop.SampleLevel(g_samp,uv,0).rgb * 0.06754018;
	static const float2 taps[] = {
		float2(1.489585,0.13049887),
		float2(3.475714,0.11368594),
		float2(5.461880,0.08869234),
		float2(7.448104,0.06196459),
		float2(9.434408,0.03876838),
		float2(11.420811,0.02172131),
		float2(13.407333,0.01089848)
	};
	[unroll] for (int i=0;i<7;i++) {
		float2 d = axis * pixel * taps[i].x;
		c += taps[i].y * (backdrop.SampleLevel(g_samp,uv-d,0).rgb +
		                  backdrop.SampleLevel(g_samp,min(uv+d,hi),0).rgb);
	}
	return c;
}

float4 glass_x(float4 pos : SV_POSITION) : SV_TARGET {
	return float4(glass_filter(pos.xy,float2(1,0)),1);
}

float4 glass_y(VS_Out i) : SV_TARGET {
	if (any(i.pos.xy<i.clip_rect.xy) || any(i.pos.xy>i.clip_rect.zw)) discard;
	float2 p = i.pos.xy-i.rect.xy;
	float2 half_size = (i.rect.zw-i.rect.xy)*0.5;
	if (rounded_box_sdf(p-half_size,half_size,i.corner_radius)>0) discard;
	return float4(glass_filter(i.pos.xy-max(floor(i.rect.xy),0),float2(0,1)),1);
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
	} else if (id == 31u) { // Close
		d = sd_seg(abs(p),float2(0,0),float2(0.48,0.48))-st;
	} else if (id == 32u || id == 33u) { // Maximize / Restore
		float2 q = abs(p);
		if (id == 33u) q = 0.96-q;
		d = sd_seg(q.x > q.y ? q : q.yx,float2(0.72,0.20),float2(0.72,0.72))-st;
	} else if (id == 34u) { // Save
		float frame = abs(sd_box_2d(p,0.74));
		float slots = abs(sd_box_2d(float2(p.x,abs(p.y)-0.51),float2(0.37,0.23)));
		d = min(frame,slots)-st;
	} else if (id == 35u || id == 38u) { // Layout / Table
		float frame = abs(sd_box_2d(p,float2(0.80,0.70)));
		float col = sd_seg(p,float2(-0.24,-0.70),float2(-0.24,0.70));
		float row = id == 35u ? sd_seg(p,float2(-0.80,0),float2(-0.24,0))
		                       : sd_seg(float2(p.x,abs(p.y)),float2(-0.80,0.23),float2(0.80,0.23));
		d = min(frame,min(col,row))-st;
	} else if (id == 36u) { // Tree
		float trunk = sd_seg(p,float2(-0.69,-0.72),float2(-0.69,0.48));
		float2 q = float2(p.x,abs(p.y)-0.48);
		float nodes = abs(sd_box_2d(q-float2(0.34,0),float2(0.39,0.23)));
		d = min(trunk,min(nodes,sd_seg(q,float2(-0.69,0),float2(-0.05,0))))-st;
	} else if (id == 37u) { // Inspector
		float2 q = float2(p.y < 0 ? p.x : -p.x,abs(p.y)-0.42);
		float knob = length(q-float2(0.31,0));
		d = min(abs(knob-0.24),max(sd_seg(q,float2(-0.77,0),float2(0.77,0)),0.24-knob))-st;
	} else if (id == 40u) { // Eyedropper
		float2 q = float2(p.x+p.y,p.y-p.x)*0.707107;
		float tube = abs(sd_box_2d(q-float2(0,0.28),float2(0.16,0.43)))-st;
		d = min(tube,min(sd_seg(q,float2(0,-0.76),float2(0,-0.25))-0.23,
		                 sd_seg(q,float2(-0.37,-0.19),float2(0.37,-0.19))-st));
		d = min(d,sd_seg(q,float2(0,0.71),float2(0,0.94))-st);
	} else if (id == 41u) { // Connections
		float2 q = float2(p.x,abs(p.y));
		float2 a = float2(-0.57,0), b = float2(0.52,0.56);
		d = min(min(length(q-a),length(q-b))-0.24,sd_seg(q,a,b)-st);
	} else if (id == 42u) { // Pick a target in the viewport
		float2 q = abs(p+0.10);
		float corners = sd_seg(q.x > q.y ? q : q.yx,float2(0.64,0.17),float2(0.64,0.64));
		float2 v = p.x > p.y ? p : p.yx;
		float cursor = min(sd_seg(v,float2(-0.27,-0.27),float2(0.85,0.22)),
		                   sd_seg(v,float2(0.85,0.22),float2(0.34,0.34)));
		d = min(p.x > 0 && p.y > 0 ? 1.0 : corners,cursor)-st;
	} else if (id == 39u) { // History
		float hands = min(sd_seg(p,float2(0,-0.41),float2(0,0)),sd_seg(p,float2(0,0),float2(0.29,0.19)));
		d = min(abs(length(p)-0.77),hands)-st;
	}
	return d;
}

float4 ps_main(VS_Out i) : SV_TARGET {
	// Per-quad clip evaluation (zero scissor state switches)
	float2 clip_pos = i.px_pos;
	if (clip_pos.x < i.clip_rect.x || clip_pos.y < i.clip_rect.y ||
		clip_pos.x > i.clip_rect.z || clip_pos.y > i.clip_rect.w) {
		discard;
	}
	if (i.flags & 192u) return i.color;
	if (i.flags & 256u) { // One quad per dotted property leader
		if (uint(i.px_pos.x) % 3u == 0u) discard;
		return i.color;
	}
	if (i.flags & 32u) {
		float4 col = i.color;
		col.a *= saturate(i.corner_radius+0.5-sd_seg(i.px_pos,i.rect.xy,i.rect.zw));
		return col;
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

	float2 center = 0.5 * (i.rect.xy + i.rect.zw);

	if (i.flags & 16u) {
		float radius = (i.rect.z-i.rect.x)*0.5;
		float2 p = (i.px_pos-center)/radius;
		float r = length(p);
		float h = atan2(p.x,-p.y)/6.2831853;
		float3 ring = saturate(abs(frac(h+float3(0,2./3.,1./3.))*6-3)-1);
		// Inverse rotation into the same local frame used by color_wheel.
		float2 rot = i.uv_rect.xy;
		float2 q = float2(dot(p,rot),dot(p,float2(-rot.y,rot.x)));
		float v = (q.y+0.82)/1.23;
		float c = v*0.5+q.x/1.420282;
		float edge = min(1-v,min(c,v-c))*1.23;
		float3 rgb = r > 0.83 ? ring : saturate(v-c+c*i.color.rgb);
		float a = saturate(0.5+radius*max(edge,min(r-0.84,1-r)));
		[unroll] for (int j=0;j<2;j++) {
			float2 pos = j == 0 ? float2(0.796743,0.46) : i.uv_rect.zw;
			float d = (length(q-pos)-0.069)*radius;
			rgb = lerp(rgb,0,saturate(1.8-d));
			rgb = lerp(rgb,1,saturate(0.6-d));
			rgb = lerp(rgb,j == 0 ? i.color.rgb : i.border_color.rgb,saturate(-1.2-d));
			a = max(a,saturate(1.8-d));
		}
		return float4(rgb,a);
	}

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
	if ((i.flags & 32768u) != 0u) {
		// Dim the corners outside a rounded camera guide.
		return float4(i.color.rgb,i.color.a*(1-outer_alpha));
	}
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

DETAIL_FRAME_HLSL :: `
cbuffer DetailFrame : register(b1) {
	float2 detail_center;
	float detail_half, detail_radius;
	float detail_width, detail_shadow, detail_half_height, detail_pad;
};
float detail_distance(float2 p) {
	float2 q = abs(p - detail_center) - (float2(detail_half,detail_half_height) - detail_radius);
	return length(max(q,0)) + min(max(q.x,q.y),0) - detail_radius;
}
void detail_clip(float2 p) {
	if (detail_half > 0 && detail_distance(p) + detail_width > 0) discard;
}
`

BREP_MATERIAL_HLSL :: BREP_POSE_HLSL + DETAIL_FRAME_HLSL + `
struct Plate { float4 origin; float4 axis; };
StructuredBuffer<Plate> plates : register(t5);
float3 rgb(uint c) { return float3(c >> 16 & 255u,c >> 8 & 255u,c & 255u)/255.0; }
float3 engraving(uint body) {
	uint c = asuint(plates[body].axis.w);
	return rgb(c == 0u ? 0x865431u : c);
}
`

BREP_ROPE_HLSL :: `
struct RopeCurve { float4 a,b,c,d; };
StructuredBuffer<RopeCurve> ropes : register(t11);
float3 ropeDir(RopeCurve r, uint span, float t) {
	float s = 1-t;
	float3 d = s*s*(r.b.xyz-r.a.xyz) + 2*t*s*(r.c.xyz-r.b.xyz) + t*t*(r.d.xyz-r.c.xyz);
	if (t == 0 && r.b.w != 0 && r.b.w != 2) {
		// Both sides of a join evaluate the same ring, including the closing span.
		r = ropes[r.b.w > 0 ? span-1 : span+uint(-r.b.w)];
		d = r.d.xyz-r.c.xyz;
	}
	if (dot(d,d) < 1e-10) d = r.d.xyz-r.a.xyz;
	return dot(d,d) > 1e-10 ? normalize(d) : float3(1,0,0);
}
float3 ropeAxis(float3 dir) {
	return normalize(cross(dir, abs(dir.z) < 0.95 ? float3(0,0,1) : float3(0,1,0)));
}
void ropeVertex(uint vertex, out float3 p, out float3 n) {
	uint span = vertex / 2880u;
	RopeCurve r = ropes[span];
	uint cell = (vertex / 6u) % 480u;
	uint k = vertex % 6u;
	bool nextRing = k == 1 || k == 2 || k == 4;
	// Reserve four latitude bands at each exposed tip. Interior spans
	// retain all 48 bands, including the join across a closed seam.
	uint first = (r.b.w == 0 || r.b.w == 2) ? 4u : 0u;
	uint last = r.b.w >= 2 ? 44u : 48u;
	float ring = cell / 10u + (nextRing ? 1u : 0u);
	float t = saturate((ring-first)/(last-first));
	float latitude = (ring-clamp(ring,float(first),float(last)))*0.3926990817;
	int sector = int(cell % 10u) + ((k == 2 || k == 4 || k == 5) ? 1 : 0);
	float s = 1 - t;
	float3 dir = ropeDir(r,span,t);
	float3 u = ropeAxis(dir);
	if (nextRing && ring > float(first) && ring <= float(last)) {
		// Transport the preceding axis across the bend and connect to its
		// nearest sector. The ring itself stays identical on the next quad.
		float3 prev = ropeDir(r,span,(ring-1-first)/(last-first));
		float3 ref = ropeAxis(prev);
		ref -= (prev+dir)*(dot(ref,dir)/max(1e-6,1+dot(prev,dir)));
		sector += int(round(atan2(dot(ref,cross(dir,u)),dot(ref,u))/0.62831853));
	}
	float a = (uint(sector+10)%10u)*0.62831853;
	n = (u*cos(a)+cross(dir,u)*sin(a))*cos(latitude)+dir*sin(latitude);
	p = s*s*s*r.a.xyz + 3*t*s*s*r.b.xyz + 3*t*t*s*r.c.xyz + t*t*t*r.d.xyz + r.a.w*n;
}
`

BREP_MESH_SHADER_HLSL :: BREP_MATERIAL_HLSL + BREP_ROPE_HLSL + `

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
	uint     stock;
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

void score_eval_part(Score_Part_GPU part, float2 uv, float px_mm, uint body, inout float3 lit) {
	if (part.fill_count > 0u &&
	    uv.x >= part.fill_box.x && uv.x <= part.fill_box.z &&
	    uv.y >= part.fill_box.y && uv.y <= part.fill_box.w) {
		if (score_fill_inside(uv, part.fill_start, part.fill_count)) {
			lit = engraving(body);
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
				float3 scol = best_col == 0xff000000u ? 0 : engraving(body);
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
	nointerpolation uint patchIndex : TEXCOORD8;
};
StructuredBuffer<float4> material_coords : register(t5);
struct ContactPatch { float4 origin, u, v; };
StructuredBuffer<ContactPatch> contactPatches : register(t11);
VS_Out vs_main(VS_In i, uint vertex : SV_VertexID) {
	VS_Out o;
	o.local_pos = i.pos;
	o.local_normal = i.normal;
	o.sheet = stock != 0u ? material_coords[vertex] : 0;
	o.style = 0;
	o.patchIndex = 0;
	if (ghost_pass == 5u || ghost_pass == 7u || ghost_pass == 8u || ghost_pass == 10u) {
		// Procedural draws have no vertex buffer to offset. The mask pass
		// supplies its first span in the otherwise unused selected_face slot.
		if (ghost_pass == 8u) vertex += selected_face * 2880u;
		RopeCurve r = ropes[vertex / 2880u];
		o.patchIndex = (uint)r.d.w;
		if (ghost_pass == 7u && !(o.patchIndex & 4096u)) {
			o.pos = float4(0,0,-1,1);
			o.world_pos = o.normal = 0;
			o.face_id = o.body_id = 0;
			return o;
		}
		ropeVertex(vertex,i.pos,i.normal);
		o.style = asuint(r.c.w);
		i.face_id = i.body_id = 0;
	} else if (illustration == 1u) {
		o.patchIndex = (uint)poses[i.body_id].sx.w;
		o.style = (uint)poses[i.body_id].offset.w | ((uint)poses[i.body_id].pivot.w << 24);
		BodyPose b = poses[i.body_id];
		bool moved = ghost_pass == 6u ? b.sy.w == 2 : b.sy.w != 2;
		if (ghost_pass == 6u && b.sy.w == 0) {
			o.pos = float4(0,0,-1,1);
			o.world_pos = o.normal = 0;
			o.face_id = o.body_id = 0;
			return o;
		}
		if (moved) i.pos = position_body(i.pos, i.body_id);
		float3 x = b.sx.xyz + float3(1,0,0), y = b.sy.xyz + float3(0,1,0), z = b.sz.xyz + float3(0,0,1);
		if (moved) i.normal = rotate_body(normalize(cross(y,z)*i.normal.x + cross(z,x)*i.normal.y + cross(x,y)*i.normal.z), b.rotation);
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

void apply_scores(VS_Out i, inout float3 lit) {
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
					score_eval_part(part, proj.xy, px_mm, i.body_id, lit);
				}
			}
			link_idx = lnk.next_link;
		}
	}
}

float3 stock_surface(VS_Out i,out bool cut,out bool plywood) {
	Plate p = plates[i.body_id];
	uint material = (i.style >> 24) & 7u;
	plywood = material == 1u || (material == 0u && (p.origin.w > 0.0 || i.sheet.w != 0));
	float3 base = plywood ? float3(0.918, 0.859, 0.784) : float3(0.72, 0.74, 0.77);
	cut = plywood && (i.sheet.w != 0 ? i.sheet.w > 0 : p.origin.w > 0.0 && abs(dot(normalize(i.local_normal),p.axis.xyz)) < 0.9999);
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
	return base;
}

float3 instruction_tint(float3 base, uint flags) {
	if (flags & 8192u) base = lerp(base, float3(1,1,1), 0.34);
	if (flags & 4096u) base = lerp(base,float3(0.07,0.66,0.98),0.64);
	return base;
}

Texture2DMS<float> transmission : register(t12);
PS_Out ps_main(VS_Out i) {
	detail_clip(i.pos.xy);
	if (ghost_pass == 8u) {
		PS_Out mask;
		mask.color = 1;
		mask.sel_mask = 1;
		return mask;
	}
	if (ghost_pass == 5u) {
		PS_Out cord;
		float3 base = rgb(i.style == 0 ? 0xce8a42u : i.style)*(0.58+0.42*saturate(dot(normalize(i.normal),light_dir)));
		if (i.patchIndex & 16384u) base = lerp(float3(0.04,0.04,0.05),base,0.15);
		cord.color = float4(instruction_tint(base,i.patchIndex),1);
		cord.sel_mask = 0;
		return cord;
	}
	uint bf = (ghost_pass == 7u || ghost_pass == 10u) ? i.patchIndex : get_body_flag(i.body_id);
	if (ghost_pass == 9u || ghost_pass == 10u) {
		if ((bf & 128u) || dot(i.normal,eye_pos-i.world_pos) <= 0) discard;
		PS_Out wall;
		wall.color = float4(0,0,0,0.34);
		wall.sel_mask = 0;
		return wall;
	}
	if (ghost_pass == 6u) {
		if ((bf & 128u) != 0 || dot(i.normal,eye_pos-i.world_pos) <= 0) discard;
		PS_Out echo;
		echo.color = float4(float3(0.26,0.62,0.82)*(0.76+0.24*abs(dot(normalize(i.normal),light_dir))),0.38);
		echo.sel_mask = 0;
		return echo;
	}
	if (ghost_pass == 4u || ghost_pass == 7u) {
		if ((bf & (128u|4096u)) != 4096u || dot(i.normal,eye_pos-i.world_pos) <= 0) discard;
		PS_Out hidden;
		float light = transmission.Load(int2(i.pos.xy),0);
		uint level = bf >> 16;
		float intensity = level == 0u ? 1.0 : level/10000.0;
		float strength = light >= 1 ? 0 : intensity*light/0.66;
		hidden.color = float4(0.08,0.67,0.96,strength*(frac((i.pos.x+i.pos.y)/8.0) < 0.25 ? 0.56 : 0.20));
		hidden.sel_mask = 0;
		return hidden;
	}
	if ((bf & 128u) != 0u) {
		discard;
	}

	if (ghost_pass == 3u) {
		if ((bf & 1u) == 0u && i.face_id != selected_face) discard;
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
	if (illustration != 0u || (stock != 0u && (bf & ~4u) == 0u && i.face_id != selected_face && i.face_id != hovered_face)) {
		bool cut, plywood;
		float3 base = stock_surface(i,cut,plywood);
		uint material = (i.style >> 24) & 7u;
		if (material == 3u) {
			float spec = pow(saturate(dot(n,normalize(l1 + v))), 24.0);
			base = base * (0.54 + 0.38 * ndl1 + 0.2 * hemi) + 0.36 * spec;
		} else base *= 0.83 + 0.12 * ndl1 + 0.09 * ndl2;
		apply_scores(i,base);
		base = instruction_tint(base,bf);
		[loop] for (uint ix = i.patchIndex; ix > 0u;) {
			ContactPatch patchData = contactPatches[ix-1];
			if (asuint(patchData.origin.w) == i.face_id) {
				float3 d = i.local_pos-patchData.origin.xyz;
				float2 uv = float2(dot(d,patchData.u.xyz),dot(d,patchData.v.xyz));
				bool inside = all(uv >= -0.00001) && all(uv <= 1.00001);
				if (inside && patchData.u.w < 0 && ix >= 2u) {
					float2 r = contactPatches[ix-2].origin.xy;
					float2 edge = float2(r.x < 0 ? uv.x : 1-uv.x, 1-uv.y);
					float2 q = max(0, 1 - edge / abs(r));
					inside = dot(q,q) <= 1;
				}
				if (inside) {
					uint ink = asuint(patchData.v.w);
					base = ink == 0u ? float3(1.0,0.34,0.04) : rgb(ink);
					break;
				}
			}
			uint next = (uint)(patchData.u.w < 0 ? -1-patchData.u.w : patchData.u.w);
			if (next >= ix) break;
			ix = next;
		}
		if (bf & 1024u) base = lerp(base, 1.0, 0.75);
		if (!cut && (bf & 2048u)) base = lerp(base, float3(0.16, 0.66, 0.88), 0.14);
		if (i.face_id == hovered_face) base = lerp(base,float3(0.25,0.70,1.0),0.44);
		o.color = float4(base, 1.0);
		o.sel_mask = (bf & 1u) ? 1.0 : 0.0;
		return o;
	}

	// Studio dark-theme crisp CAD aluminum / matte graphite palette
	float3 base_col = ((i.body_id & 1u) == 0u)
		? float3(0.52, 0.56, 0.63)
		: float3(0.45, 0.49, 0.56);

	if ((bf & 4u) != 0u && (bf & (64u)) == 0u) {
		// All view mode: subtle cool-slate tint for parts already laid flat
		base_col = lerp(base_col, float3(0.40, 0.46, 0.56), 0.48);
	}
	if ((bf & 64u) != 0u) {
		base_col = float3(0.32, 0.33, 0.36);
	}

	bool is_sel_part = (bf & 1u) != 0u;
	bool is_sel_face = (i.face_id == selected_face);
	if (!is_sel_part && !is_sel_face && (i.face_id == hovered_face || (bf & 2u) != 0u)) {
		base_col = lerp(base_col, float3(0.92, 0.92, 0.95), 0.35);
	}

	if ((bf & 512u) != 0u) {
		base_col = lerp(base_col, float3(0.96, 0.68, 0.18), 0.72);
		if (is_sel_face || i.face_id == hovered_face) base_col = float3(1.0, 0.16, 0.04);
	}

	float3 h = normalize(l1 + v);
	float spec = pow(max(dot(n, h), 0.0), 32.0) * 0.22;

	float3 lit = base_col * (0.26 + 0.18 * hemi + 0.58 * ndl1 + 0.22 * ndl2) + float3(spec, spec, spec);
	apply_scores(i,lit);
	o.color = float4(saturate(lit), 1.0);
	o.sel_mask = (is_sel_part || is_sel_face) ? 1.0 : 0.0;
	return o;
}
`

BREP_PICK_SHADER_HLSL :: BREP_POSE_HLSL + BREP_ROPE_HLSL + `
cbuffer Scene_Globals : register(b0) {
	float4x4 view_proj;
	float3   eye_pos;
	uint     selected_face;
	float3   light_dir;
	uint     hovered_face;
	uint     ghost_pass;
	uint     _scene_pad;
	uint     illustration;
	uint     stock;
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

VS_Out vs_main(VS_In i, uint vertex : SV_VertexID) {
	VS_Out o;
	if (ghost_pass == 5u) {
		ropeVertex(vertex,i.pos,o.normal);
		o.pos = mul(view_proj, float4(i.pos, 1.0));
		o.face_id = 0x80000000u | (vertex / 2880u);
		o.body_id = 0;
		return o;
	}
	o.normal = i.normal;
	if (illustration != 0u && poses[i.body_id].sy.w != 2) i.pos = position_body(i.pos, i.body_id);
	o.pos = mul(view_proj, float4(i.pos, 1.0));
	o.face_id = i.face_id;
	o.body_id = i.body_id;
	return o;
}

uint4 ps_main(VS_Out i) : SV_TARGET {
	if (ghost_pass != 5u && (get_body_flag_pick(i.body_id) & 128u) != 0u) {
		discard;
	}
	return uint4(i.face_id + 1u, asuint(i.normal));
}

RWBuffer<uint> crossing_hits : register(u0);
void ps_crossing(VS_Out i) {
	if ((get_body_flag_pick(i.body_id) & 128u) == 0u) {
		InterlockedOr(crossing_hits[i.body_id >> 5], 1u << (i.body_id & 31u));
	}
}
`

BREP_EDGE_SHADER_HLSL :: BREP_MATERIAL_HLSL + `
cbuffer Scene_Globals : register(b0) {
	float4x4 view_proj;
	float3   eye_pos;
	uint     selected_face;
	float3   light_dir;
	uint     hovered_face;
	uint     ghost_pass;
	uint     _scene_pad;
	uint     illustration;
	uint     stock;
	uint     highlight_edge;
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
	nointerpolation uint edge_id : TEXCOORD2;
};

VS_Out vs_main(VS_In i) {
	VS_Out o;
	if (illustration == 1u && poses[i.flags & 0x7fffffffu].sy.w != 2) i.pos = position_body(i.pos, i.flags & 0x7fffffffu);
	o.pos = mul(view_proj, float4(i.pos, 1.0));
	o.face_id = i.face_id;
	o.body_id = i.flags;
	o.edge_id = i.edge_id;
	if (i.flags & 0x80000000u) o.face_id = i.edge_id;
	return o;
}

float4 ps_main(VS_Out i) : SV_TARGET {
	detail_clip(i.pos.xy);
	bool marking = (i.body_id & 0x80000000u) != 0u;
	uint bf = get_body_flag(i.body_id & 0x7fffffffu);
	// Fade removes model edges but keeps the part's artwork.
	if ((bf & 128u) || (!marking && (bf & 8192u))) discard;
	if (ghost_pass == 3u) {
		if ((bf & 1u) == 0u && i.face_id != selected_face) discard;
		return float4(0.55, 0.85, 1.0, 0.12);
	}
	if (!marking && highlight_edge == i.edge_id+1u && highlight_edge != 0u) return float4(1,0.6,0.19,1);
	if (marking && ghost_pass == 0u) {
		float3 ink = i.face_id == 0xff000000u ? 0 : engraving(i.body_id & 0x7fffffffu);
		if (bf & 8192u) ink = lerp(ink,1,0.34);
		if (bf & 1024u) ink = lerp(ink,1,0.75);
		return float4(ink,1);
	}
	if (illustration != 0u && (bf & 2048u)) return float4(0.1,0.48,0.86,1);
	if (illustration != 0u || (stock != 0u && (bf & ~4u) == 0u)) return (bf & 1024u) ? float4(0.68,0.68,0.68,1) : float4(0.118,0.09,0.07,1);
	if ((bf & 64u) != 0u) {
		return float4(0.18, 0.19, 0.21, 1.0);
	}
	if ((bf & 4u) != 0u) {
		return float4(0.14, 0.17, 0.22, 1.0);
	}
	return float4(0.06, 0.06, 0.08, 1.0);
}
`

SSAO_SHADER_HLSL :: CANVAS_DOTS_HLSL + DETAIL_FRAME_HLSL + `
float4 clear_paper(float4 pos : SV_POSITION) : SV_TARGET {
	if (detail_half == 0) return 1.0;
	float d = detail_distance(pos.xy);
	float shadow = 0;
	if (detail_shadow > 0) {
		float s = detail_distance(pos.xy - float2(0.35,0.65)*detail_shadow);
		shadow = 0.30 * (1 - smoothstep(-detail_shadow,1.6*detail_shadow,s));
	}
	float cover = saturate(0.5-d);
	float border = cover - saturate(0.5-d-detail_width);
	float alpha = cover + shadow*(1-cover);
	float3 ink = float3(78,101,116)/255;
	return float4((cover + (ink-1)*border)/max(alpha,0.0001),alpha);
}

cbuffer SSAO_Globals : register(b0) {
	float4 vp_rect;      // x0, y0, w, h
	float  z_near;
	float  z_far;
	float  mm_per_px;
	uint   stock;
	float2 image_origin;
	float radius_px, radius_mm;
};
float4 canvas_grid(float4 pos : SV_POSITION) : SV_TARGET {
	float4 bg = float4(0.035,0.035,0.043,1);
	if (vp_rect.z <= 0) return bg;
	float4 ink = canvas_dot(pos.xy, vp_rect.xyz);
	return float4(lerp(bg.rgb, ink.rgb, ink.a), 1.0);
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

float slope(int2 p, int2 step_px, int2 lo, int2 hi, float z, uint sampleId) {
	float left = z - g_depth.Load(clamp(p-step_px,lo,hi),sampleId);
	float right = g_depth.Load(clamp(p+step_px,lo,hi),sampleId) - z;
	return (abs(left)<abs(right) ? left : right)*(z_far-z_near);
}

float4 ps_main(VS_Out i, out uint coverage : SV_Coverage) : SV_TARGET {
	int2 px = int2(i.pos.xy);
	int2 lo = int2(vp_rect.xy);
	int2 hi = int2(vp_rect.xy+vp_rect.zw)-1;
	coverage = 0;
	float d0 = 1;
	uint sampleId = 0;
	[unroll] for (uint s=0;s<4;s++) {
		float z = g_depth.Load(px,s);
		if(z < 1) coverage |= 1u<<s;
		if (z < d0) { d0 = z; sampleId = s; }
	}
	if (!coverage) discard;
	// Use one subpixel position throughout the depth derivative and taps.
	float zx = slope(px,int2(1,0),lo,hi,d0,sampleId);
	float zy = slope(px,int2(0,1),lo,hi,d0,sampleId);
	float3 nrm = normalize(float3(zx,zy,mm_per_px));

	// Each four-tap ring repeats after a quarter turn.
	float ang = frac(52.9829189 * frac(dot(floor(i.pos.xy-image_origin), float2(0.06711056, 0.00583715)))) * 1.5707963;
	float ca = cos(ang);
	float sa = sin(ang);

	// Stagger the rings and keep the outer taps inside the 3D falloff
	// even when the sampled surface is at a different depth.
	static const float2 TAPS[12] = {
		float2(0.09, 0.00), float2( 0.00,0.09), float2(-0.09, 0.00), float2(0.00,-0.09),
		float2(0.35, 0.20), float2(-0.20,0.35), float2(-0.35,-0.20), float2(0.20,-0.35),
		float2(0.34, 0.59), float2(-0.59,0.34), float2(-0.34,-0.59), float2(0.59,-0.34),
	};

	float z_bias = max(0.025,mm_per_px*0.08);
	float occ = 0.0;
	[unroll]
	for (int t = 0; t < 12; t++) {
		float2 rtap = float2(TAPS[t].x * ca - TAPS[t].y * sa, TAPS[t].x * sa + TAPS[t].y * ca);
		int2 off_px = int2(round(rtap*radius_px));
		int2 sp = px+off_px;
		if (any(sp<lo) || any(sp>hi) || all(off_px==0)) continue;
		float ds = g_depth.Load(sp,sampleId);
		if (ds>=1) continue;
		float3 v = float3(float2(off_px)*mm_per_px,(d0-ds)*(z_far-z_near)-z_bias);
		float dist = length(v);
		occ += saturate(dot(nrm,v)/dist-0.06)*(1-smoothstep(0,radius_mm,dist));
	}
	float shade = (occ / 12.0) * (stock != 0 ? 1.35 : 1.9);
	return float4(0.0, 0.0, 0.0, smoothstep(0.5,2,radius_px)*min(shade,stock != 0 ? 0.18 : 0.32));
}
`

OUTLINE_SHADER_HLSL :: `
cbuffer Outline_Globals : register(b0) {
	float4 vp_rect;       // x0, y0, w, h
	float4 outline_color; // RGBA float
	uint outline_only;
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
	if (outline_only != 0) {
		float nearby = max(max(sample_mask(px+int2(2,0),lo,hi),sample_mask(px-int2(2,0),lo,hi)),
		                   max(sample_mask(px+int2(0,2),lo,hi),sample_mask(px-int2(0,2),lo,hi)));
		return float4(outline_color.rgb,outline_color.a*saturate(nearby-coverage));
	}
	return float4(outline_color.rgb, 0.5 * outline_color.a * coverage);
}
`

VECTOR_2D_SHADER_HLSL :: `
// Match UI_Globals_CB. The UI pass uses the same pan slot for graph_pan.
cbuffer Vector_Globals : register(b0) {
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
		// Crisp dashed line for missing part vector contours
		float phase = fmod(abs(i.dash_dist), 10.0);
		if (phase > 5.5) {
			discard;
		}
	}
	return i.color;
}
`

// Phase 4 (K3 Flavor 2): GPU VS-Fan + Hardware Stencil-Invert Fills + GPU Analytic Curve Strokes.
K3_SHADER_HLSL :: `
cbuffer K3_Globals : register(b0) {
	float2 viewport_size;
	float2 screen_origin;
	float4 clip_rect;
	float4 cover_rect;
	float4 fill_color;
	float2 preview_delta;
	float2 preview_pivot;
	float2 preview_rot_cs;
	float copy_alpha;
	uint projected;
	float  zoom;
	float  dim_alpha;
	uint   step_count;
	uint   preview_mode;
	uint   first_curve;
	uint   selected_color;
	float2 rotation;
	uint indexed_art, handles, node_filter, outline;
	uint4 palette;
	float stroke_hw;
	uint gradient_index;
	uint2 _k3_pad;
};

struct K3_Curve_GPU {
	float4 ab;         // (a.x, a.y, b.x, b.y) in mm relative to base_mm
	float4 uv;         // Arc/Circle: (cx, cy, sweep_rad, 0); Cubic: (u.x, u.y, v.x, v.y)
	float2 anchor_pad; // Common fan anchor in source coordinates
	uint   color;      // RGBA8
	uint   kind_flags; // bits 0..1: kind, bit 2: transform, bit 3: selected, bit 4: fill
};

StructuredBuffer<K3_Curve_GPU> g_k3_curves : register(t0);
StructuredBuffer<uint2> k3_refs : register(t1);
StructuredBuffer<float4> k3_sources : register(t2);

float4 k3_unpack_rgba8(uint c) {
	return float4(
		float(c & 0xFFu) / 255.0,
		float((c >> 8u) & 0xFFu) / 255.0,
		float((c >> 16u) & 0xFFu) / 255.0,
		float((c >> 24u) & 0xFFu) / 255.0
	);
}

float2 k3_rot(float2 v, float2 cs) {
	return float2(v.x * cs.x - v.y * cs.y, v.x * cs.y + v.y * cs.x);
}

K3_Curve_GPU k3_load(uint iid, out float4 source) {
	uint index = first_curve + iid;
	source = float4(0,0,1,0);
	if (indexed_art != 0) {
		uint2 ref = k3_refs[index];
		index = ref.x;
		source = k3_sources[ref.y];
	}
	return g_k3_curves[index];
}

float2 k3_mm_to_px(float2 p_mm, float4 source) {
	if (indexed_art != 0) p_mm = source.xy + k3_rot(p_mm, source.zw);
	return screen_origin + k3_rot(p_mm, rotation) * zoom;
}

float2 k3_px_to_ndc(float2 px) {
	return float2(
		(px.x / max(viewport_size.x, 1.0)) * 2.0 - 1.0,
		1.0 - (px.y / max(viewport_size.y, 1.0)) * 2.0
	);
}

float2 k3_apply_preview(float2 p, uint flags) {
	if (preview_mode == 0u || (flags & 4u) == 0u) return p;
	if (preview_mode == 1u) return p + preview_delta;
	return preview_pivot + k3_rot(p - preview_pivot, preview_rot_cs);
}

float2 k3_eval(K3_Curve_GPU c, float t) {
	uint kind = c.kind_flags & 3u;
	float2 a = c.ab.xy, b = c.ab.zw, u = c.uv.xy;
	float2 p = lerp(a,b,t);
	if (kind == 1u || kind == 2u) {
		float s, cs;
		sincos(c.uv.z * t, s, cs);
		p = u + k3_rot(a-u,float2(cs,s));
	} else if (kind == 3u) {
		float om = 1.0 - t;
		p = om*om*om*a + 3.0*om*om*t*u + 3.0*om*t*t*c.uv.zw + t*t*t*b;
	}
	return k3_apply_preview(p,c.kind_flags);
}

// Pass A1: Stencil-Invert Triangle Fan (PS = NULL, ColorWriteMask = 0, STENCIL_OP_INVERT).
float4 vs_fill(uint vid : SV_VertexID, uint iid : SV_InstanceID) : SV_POSITION {
	float4 source;
	K3_Curve_GPU c = k3_load(iid,source);
	uint steps = max(step_count, 1u);
	if ((c.kind_flags & 16u) == 0u) return float4(-2,-2,-2,1);
	uint seg = vid / 3u;
	uint corner = vid % 3u;
	float2 p_mm;
	if (corner == 0u) {
		p_mm = c.anchor_pad;
	} else {
		float t = float(seg + (corner - 1u)) / float(steps);
		p_mm = k3_eval(c, t);
	}
	return float4(k3_px_to_ndc(k3_mm_to_px(p_mm,source)), 0.0, 1.0);
}

// Pass A2: Bounding Cover Quad (tests stencil bit and resets to 0).
struct K3_Cover_Out {
	float4 pos : SV_POSITION;
	float2 px  : TEXCOORD0;
};

K3_Cover_Out vs_cover(uint vid : SV_VertexID) {
	static const float2 CORNERS[4] = {
		float2(0.0, 0.0),
		float2(1.0, 0.0),
		float2(0.0, 1.0),
		float2(1.0, 1.0),
	};
	float2 px = lerp(cover_rect.xy, cover_rect.zw, CORNERS[vid]);
	K3_Cover_Out o;
	o.pos = float4(k3_px_to_ndc(px), 0.0, 1.0);
	o.px = px;
	return o;
}

float4 k3_gradient(float2 px) {
	K3_Curve_GPU g = g_k3_curves[gradient_index-1];
	float2 local = k3_rot((px-screen_origin)/zoom,rotation*float2(1,-1))/dot(rotation,rotation);
	float2 v = local-g.ab.xy;
	float2 p = float2(dot(v,g.uv.xy),dot(v,g.uv.zw));
	float t = p.x;
	if (g.kind_flags != 0) {
		float2 focus = g.ab.zw, d = p-focus;
		float a = max(1e-7,1-dot(focus,focus)), b = dot(d,focus);
		t = (b+sqrt(b*b+a*dot(d,d)))/a;
	}
	// Upper bound retains hard transitions at equal offsets.
	uint lo = gradient_index, end = lo+g.color, hi = end;
	[loop] while (lo < hi) {
		uint mid = (lo+hi)/2;
		if (g_k3_curves[mid].ab.x <= t) lo = mid+1;
		else hi = mid;
	}
	K3_Curve_GPU left = g_k3_curves[max(lo,gradient_index+1)-1];
	K3_Curve_GPU right = g_k3_curves[min(lo,end-1)];
	float u = saturate((t-left.ab.x)/max(1e-20,right.ab.x-left.ab.x));
	float4 c = lerp(k3_unpack_rgba8(left.color),k3_unpack_rgba8(right.color),u);
	c.a *= dim_alpha;
	return c;
}

float4 ps_cover(K3_Cover_Out i) : SV_TARGET {
	if (i.px.x < clip_rect.x || i.px.x > clip_rect.z || i.px.y < clip_rect.y || i.px.y > clip_rect.w) {
		discard;
	}
	[branch] if (gradient_index != 0) return k3_gradient(i.pos.xy);
	return fill_color;
}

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

// One record per cross-section, with the two silhouette miters in uv.
// Walk both banks in opposite directions to close the selection outline.
struct RibbonVertex { float4 pos : SV_POSITION; float alpha : COLOR0; };
RibbonVertex vs_ribbon(uint id : SV_VertexID) {
	uint side = id & 1u, j = id >> 1;
	if (outline != 0) {
		if (j == 2*step_count-1) j = 0;
		side = j >= step_count ? 1 : 0;
		if (side != 0) j = 2*step_count-2-j;
	}
	K3_Curve_GPU section = g_k3_curves[first_curve+j];
	float2 p = side == 0 ? section.ab.xy : section.ab.zw;
	p = screen_origin + k3_rot(p,rotation)*zoom;
	if (outline != 0) {
		float2 m = side == 0 ? section.uv.xy : section.uv.zw;
		float offset = outline == 1 ? (id & 1u) : (1+1.6*(id & 1u));
		p += k3_rot(m,normalize(rotation))*offset;
	}
	RibbonVertex v;
	v.pos = float4(k3_px_to_ndc(p),0,1);
	v.alpha = outline == 0 ? section.anchor_pad.x : 1;
	return v;
}
float4 ps_ribbon(RibbonVertex v) : SV_TARGET {
	return float4(fill_color.rgb,fill_color.a*v.alpha);
}

struct WarpLine { float4 ab; uint color; };
struct GuidePoint { float2 p; uint color; float distance; uint mode; };
StructuredBuffer<WarpLine> warp_lines : register(t3);
StructuredBuffer<GuidePoint> guide_points : register(t4);

// Pass B: GPU Analytic Curve Strokes (VS chord expansion + PS exact segment AA).
Texture2DMS<float> editor_depth : register(t12);
struct K3_Stroke_Out {
	float depth : TEXCOORD6;
	float4 pos           : SV_POSITION;
	float2 px            : TEXCOORD0;
	nointerpolation float2 p0    : TEXCOORD1;
	nointerpolation float2 p1    : TEXCOORD2;
	nointerpolation float  hw    : TEXCOORD3;
	nointerpolation uint   caps  : TEXCOORD4;
	float dash : TEXCOORD5;
	nointerpolation float4 color : COLOR0;
};

K3_Stroke_Out vs_stroke(uint vid : SV_VertexID, uint iid : SV_InstanceID) {
	static const float2 TRI_UV[6] = {
		float2(0.0, -1.0),
		float2(1.0, -1.0),
		float2(0.0,  1.0),
		float2(1.0, -1.0),
		float2(1.0,  1.0),
		float2(0.0,  1.0),
	};
	float4 source;
	K3_Curve_GPU c = (K3_Curve_GPU)0;
	float dash = -1;
	if (outline == 4u) {
		WarpLine segment = warp_lines[iid];
		c.ab = float4(warp_point(segment.ab.xy),warp_point(segment.ab.zw));
		c.color = segment.color;
		source = float4(0,0,1,0);
	} else if (outline == 5u) {
		GuidePoint a = guide_points[2*iid], b = guide_points[2*iid+1];
		c.ab = float4(a.p,b.p);
		c.color = a.color;
		if (a.mode != 0) dash = a.distance;
		source = float4(0,0,1,0);
	} else c = k3_load(iid,source);
	uint steps = max(step_count, 1u);
	uint seg = vid / 6u;
	float2 uv = TRI_UV[vid % 6u];

	K3_Stroke_Out o = (K3_Stroke_Out)0;
	if (outline == 2u) {
		// A one-pixel map contour is a line strip, one instance per curve.
		float2 p = k3_eval(c, float(vid)/steps);
		o.px = k3_mm_to_px(p,source);
		o.pos = float4(k3_px_to_ndc(o.px),0,1);
		return o;
	}
	float2 p0,p1;
	bool spatial = (c.kind_flags & 0x80000000u) != 0;
	if (spatial) {
		uint2 packed = asuint(c.anchor_pad);
		float4 z = float4(packed.x & 65535u,packed.x >> 16,packed.y & 65535u,packed.y >> 16)/65535;
		if (handles != 0) {
			if (seg < 4) o.depth = z.xwyz[seg];
			else o.depth = seg == 4 ? lerp(z.x,z.y,uv.x) : lerp(z.w,z.z,uv.x);
		} else {
			float t = (seg+uv.x)/steps, s = 1-t;
			o.depth = dot(z,float4(s*s*s,3*s*s*t,3*s*t*t,t*t*t));
		}
	}
	if (handles != 0) {
		uint kind = c.kind_flags & 3u;
		o.pos = float4(-2,-2,-2,1);
		if ((c.kind_flags & 32u) != 0) return o;
		if (seg < 4) {
			if (seg < 2 && (node_filter == 3 || (c.kind_flags & (64u << seg)) == 0)) return o;
			if (seg >= 2 && (node_filter == 2 || kind == 0 || (seg == 3 && kind != 3))) return o;
			float2 point_mm = seg == 0 ? c.ab.xy : seg == 1 ? c.ab.zw : seg == 2 ? c.uv.xy : c.uv.zw;
			o.p0 = round(k3_mm_to_px(k3_apply_preview(point_mm,c.kind_flags),source));
			o.px = o.p0 + float2(uv.x*2-1,uv.y)*3;
			o.pos = float4(k3_px_to_ndc(o.px),0,1);
			o.hw = seg < 2 ? -1 : -2;
			bool selected = (c.kind_flags & (256u << seg)) != 0;
			o.color = (selected ? float4(255,180,64,255) : float4(148,196,244,255))/255;
			o.p1.x = selected ? 1 : 0;
			return o;
		}
		if (kind != 3 || node_filter == 2) return o;
		p0 = k3_mm_to_px(k3_apply_preview(seg == 4 ? c.ab.xy : c.ab.zw,c.kind_flags),source);
		p1 = k3_mm_to_px(k3_apply_preview(seg == 4 ? c.uv.xy : c.uv.zw,c.kind_flags),source);
	} else {
		p0 = k3_mm_to_px(k3_eval(c,float(seg)/steps),source);
		p1 = k3_mm_to_px(k3_eval(c,float(seg+1u)/steps),source);
	}

	float hw = outline == 3u ? (spatial ? 0.75 : c.anchor_pad.x) : (stroke_hw > 0 ? stroke_hw : (outline == 1u ? 0.5 : 0.75));
	float pad = hw + 1.25;

	if (max(p0.x, p1.x) + pad < clip_rect.x || min(p0.x, p1.x) - pad > clip_rect.z ||
	    max(p0.y, p1.y) + pad < clip_rect.y || min(p0.y, p1.y) - pad > clip_rect.w) {
		o.pos = float4(-2.0, -2.0, -2.0, 1.0);
		return o;
	}

	float2 d = p1 - p0;
	float len = length(d);
	float2 dir = len > 1e-4 ? (d / len) : float2(1.0, 0.0);
	float2 perp = float2(-dir.y, dir.x);
	bool butt_start = stroke_hw > 0 && seg == 0u && (c.kind_flags & 4096u) != 0;
	bool butt_end   = stroke_hw > 0 && seg + 1u == steps && (c.kind_flags & 8192u) != 0;
	float cap_start = butt_start ? 1.25 : ((stroke_hw > 0 || seg == 0u) ? pad : 0.45);
	float cap_end   = butt_end ? 1.25 : ((stroke_hw > 0 || seg + 1u == steps) ? pad : 0.45);
	float2 along = (uv.x < 0.5) ? (p0 - dir * cap_start) : (p1 + dir * cap_end);
	float2 px = along + perp * (uv.y * pad);

	o.pos = float4(k3_px_to_ndc(px), 0.0, 1.0);
	o.px = px;
	o.p0 = p0;
	o.p1 = p1;
	o.hw = hw;
	o.dash = dash < 0 ? -1 : dash + dot(px-p0,dir);
	o.caps = (butt_start ? 1u : 0u) | (butt_end ? 2u : 0u);
	uint col = projected == 0 && (c.kind_flags & 8u) != 0 ? selected_color : c.color;
	if (outline == 1u) col = c.color == 4 && palette.x != palette.y ? 0xff00d6ffu : palette[c.color & 3u];
	o.color = k3_unpack_rgba8(col);
	if (handles != 0) o.color = float4(130,155,185,180)/255;
	if (projected != 0 || outline != 0) o.color.a *= copy_alpha;
	if (outline == 0) o.color.a *= dim_alpha;
	return o;
}

float4 ps_stroke(K3_Stroke_Out i) : SV_TARGET {
	if (i.px.x < clip_rect.x || i.px.x > clip_rect.z || i.px.y < clip_rect.y || i.px.y > clip_rect.w) {
		discard;
	}
	if (i.dash >= 0 && fmod(i.dash,10) > 5.5) discard;
	[branch] if (i.depth > 0) {
		if (i.depth > editor_depth.Load(int2(i.pos.xy),0)+0.000002) i.color.rgb *= 0.68;
	}
	float2 pa = i.px - i.p0;
	if (i.hw < 0) {
		float r = i.hw == -1 ? max(abs(pa.x),abs(pa.y)) : length(pa);
		if (r > 3) discard;
		return i.p1.x == 0 && r < 2 ? float4(22,27,35,255)/255 : i.color;
	}
	float2 ba = i.p1 - i.p0;
	float bb = dot(ba, ba);
	float d;
	if (i.caps != 0u) {
		if (bb < 1e-8) discard;
		float len = sqrt(bb);
		float2 dir = ba / len;
		float t = dot(pa, dir);
		if (((i.caps & 1u) != 0u && t < 0.0) || ((i.caps & 2u) != 0u && t > len)) {
			float da = t < 0.0 ? -t : t - len;
			float dp = abs(pa.x * (-dir.y) + pa.y * dir.x) - i.hw;
			d = length(max(float2(da, dp), 0.0)) + min(max(da, dp), 0.0);
		} else {
			float h = clamp(t / len, 0.0, 1.0);
			d = length(pa - ba * h) - i.hw;
		}
	} else {
		float h = clamp(dot(pa, ba) / max(bb, 1e-6), 0.0, 1.0);
		d = length(pa - ba * h) - i.hw;
	}
	float alpha = saturate(0.5 - d);
	if (alpha <= 0.001) discard;
	[branch] if (gradient_index != 0) i.color = k3_gradient(i.pos.xy);
	return float4(i.color.rgb, i.color.a * alpha);
}
`

BOARD_SHADER :: DETAIL_FRAME_HLSL + `
struct Quad { float4 clip; float4 uv; float4 bounds; };
StructuredBuffer<Quad> placements : register(t0);
Texture2D<float4> atlas : register(t1);
SamplerState linear_filter : register(s0);
Texture2DMS<float4> source : register(t2);
struct Vertex { float4 pos : SV_POSITION; float2 uv : TEXCOORD0; nointerpolation float4 bounds : TEXCOORD1; };
Vertex board_vs(uint v : SV_VertexID, uint i : SV_InstanceID) {
    Quad q = placements[i];
    float2 t = float2(v&1, v>>1);
    Vertex o;
    o.pos = float4(lerp(q.clip.xy,q.clip.zw,t),0,1);
    o.uv = lerp(q.uv.xy,q.uv.zw,t);
    o.bounds = q.bounds;
    return o;
}
float4 board_dim(Vertex v) : SV_TARGET {
    float radius = v.bounds.z;
    float2 q = abs(v.uv) - v.bounds.xy + radius;
    float d = length(max(q,0)) + min(max(q.x,q.y),0) - radius;
    float3 bg = v.bounds.w > 0 ? float3(1,1,1) : float3(9,9,11)/255;
    return float4(bg,abs(v.bounds.w)*(1-smoothstep(-0.75,0.75,d)));
}
float4 board_ps(Vertex v) : SV_TARGET {
    detail_clip(v.pos.xy);
    float2 uv = clamp(v.uv,v.bounds.xy+0.5,v.bounds.zw+0.5);
    float4 c = atlas.SampleLevel(linear_filter,uv/float2(4096,3072),0);
    return float4(c.rgb/max(c.a,0.0001),c.a);
}
cbuffer Destination : register(b0) { float4 origin; };
float4 board_erase() : SV_TARGET { return 0; }
float4 board_resolve(float4 pos : SV_POSITION) : SV_TARGET {
    int2 p = int2(pos.xy-origin.xy);
    return (source.Load(p,0)+source.Load(p,1)+source.Load(p,2)+source.Load(p,3))*0.25;
}
`
