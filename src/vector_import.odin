package main

import "core:encoding/xml"
import "core:math"
import "core:os"
import "core:strconv"
import "core:strings"

path_import :: proc(app: ^App_State,file: string) -> bool {
	path := file
	if !app.headless && (file == "svg" || file == "dxf") {
		ok: bool
		path,ok = platform_dialog_file(app.dialog_ctx,false,"",context.temp_allocator,file)
		if !ok { return false }
	}
	if !app.headless { return app_dispatch_async_load(app,.Artwork,path) }
	curves,ok := vector_read_artwork(path,app.draw.layer)
	if !ok { return false }
	path_insert(&app.vector_space,curves,false)
	app.draw.changed = true
	return true
}

vector_read_artwork :: proc(path: string,layer: Proj_Layer) -> ([]Draw_Curve,bool) {
	data,err := os.read_entire_file(path,context.temp_allocator)
	if err != nil || len(data) == 0 { return nil,false }
	out := make([dynamic]Draw_Curve,context.temp_allocator)
	ok := false
	if len(path) > 4 {
		ext := path[len(path)-4:]
		if strings.equal_fold(ext,".svg") { ok = svg_read(data,layer,&out) }
		if strings.equal_fold(ext,".dxf") { ok = dxf_read(string(data),layer,&out) }
	}
	if !ok || len(out) == 0 { return nil,false }
	for c in out { if !draw_valid(c) { return nil,false } }
	return out[:],true
}

vector_read_layer :: proc(name: string,default_layer: Proj_Layer) -> Proj_Layer {
	if strings.equal_fold(name,"score") || strings.equal_fold(name,"#16a34a") { return .Score }
	if strings.equal_fold(name,"engrave") || strings.equal_fold(name,"#9333ea") { return .Engrave }
	if strings.equal_fold(name,"cut") || strings.equal_fold(name,"outer") || strings.equal_fold(name,"inner") || name == "#000000" { return .Cut }
	return default_layer
}

SVG_Frame :: struct {
	x,y,p: Vec2_f64,
	layer: Proj_Layer,
	skip,hidden: bool,
	viewport: Vec2_f64,
}

svg_vector :: proc(f: SVG_Frame,v: Vec2_f64) -> Vec2_f64 { return f.x*v.x+f.y*v.y }

svg_space :: proc(s: ^string) {
	for len(s^) > 0 && (s^[0] <= ' ' || s^[0] == ',') { s^ = s^[1:] }
}

svg_number :: proc(s: ^string) -> (f64,bool) {
	svg_space(s)
	v := s^
	i := 0
	if i < len(v) && (v[i] == '-' || v[i] == '+') { i += 1 }
	for i < len(v) && v[i] >= '0' && v[i] <= '9' { i += 1 }
	if i < len(v) && v[i] == '.' {
		i += 1
		for i < len(v) && v[i] >= '0' && v[i] <= '9' { i += 1 }
	}
	if i < len(v) && (v[i] == 'e' || v[i] == 'E') {
		i += 1
		if i < len(v) && (v[i] == '-' || v[i] == '+') { i += 1 }
		for i < len(v) && v[i] >= '0' && v[i] <= '9' { i += 1 }
	}
	if i == 0 { return 0,false }
	x,ok := strconv.parse_f64(v[:i])
	s^ = v[i:]
	return x,ok && !math.is_nan(x) && !math.is_inf(x)
}

svg_attr :: proc(el: ^xml.Element,key: string) -> string {
	for a in el.attribs { if a.key == key { return a.val } }
	return ""
}

svg_parse_length :: proc(value: string,mm := false) -> (f64,bool) {
	s := value
	v,ok := svg_number(&s)
	if !ok { return 0,false }
	k := mm ? f64(1) : 96.0/25.4
	switch strings.to_lower(strings.trim_space(s),context.temp_allocator) {
	case "","px": return v*k*25.4/96,true
	case "mm": return v*k,true
	case "cm": return v*k*10,true
	case "in": return v*k*25.4,true
	case "pt": return v*k*25.4/72,true
	}
	return 0,false
}

svg_length :: proc(el: ^xml.Element,key: string,mm := false) -> f64 {
	v,_ := svg_parse_length(svg_attr(el,key),mm)
	return v
}

svg_transform :: proc(frame: ^SVG_Frame,transform: string) -> bool {
	s := transform
	svg_space(&s)
	for len(s) > 0 {
		open := strings.index(s,"(")
		close := strings.index(s,")")
		if open < 1 || close <= open { return false }
		args := s[open+1:close]
		v: [6]f64
		n := 0
		svg_space(&args)
		for len(args) > 0 {
			if n == 6 { return false }
			ok: bool
			v[n],ok = svg_number(&args)
			if !ok { return false }
			n += 1
			svg_space(&args)
		}
		x,y,p := Vec2_f64{1,0},Vec2_f64{0,1},Vec2_f64{}
		switch strings.trim_space(s[:open]) {
		case "translate": p = {v[0],v[1]}
		case "scale": x.x,y.y = v[0],n == 1 ? v[0] : v[1]
		case "rotate":
			x,y = rotate_vec2_cw_deg(x,v[0]),rotate_vec2_cw_deg(y,v[0])
			p = Vec2_f64{v[1],v[2]}-x*v[1]-y*v[2]
		case "matrix":
			if n != 6 { return false }
			x,y,p = {v[0],v[1]},{v[2],v[3]},{v[4],v[5]}
		case "skewX": y.x = math.tan(v[0]*math.PI/180)
		case "skewY": x.y = math.tan(v[0]*math.PI/180)
		case: return false
		}
		frame.p += svg_vector(frame^,p)
		frame.x,frame.y = svg_vector(frame^,x),svg_vector(frame^,y)
		s = s[close+1:]
		svg_space(&s)
	}
	return true
}

svg_emit :: proc(out: ^[dynamic]Draw_Curve,f: SVG_Frame,c: Draw_Curve) {
	r := c
	r.layer = f.layer
	r.a,r.b = f.p+svg_vector(f,c.a),f.p+svg_vector(f,c.b)
	if c.kind == .Cubic { r.u,r.v = f.p+svg_vector(f,c.u),f.p+svg_vector(f,c.v) }
	if draw_valid(r) { append(out,r) }
}

vector_import_ellipse :: proc(out: ^[dynamic]Draw_Curve,f: SVG_Frame,center,x,y: Vec2_f64,start,sweep: f64) {
	u,v := svg_vector(f,x),svg_vector(f,y)
	o := f.p+svg_vector(f,center)
	if math.abs(draw_dot(u,v)) < 1e-8 && math.abs(draw_len(u)-draw_len(v)) < 1e-8 {
		a := o+u*math.cos(start)+v*math.sin(start)
		b := o+u*math.cos(start+sweep)+v*math.sin(start+sweep)
		full := math.abs(sweep) >= 2*math.PI-1e-10
		append(out,Draw_Curve{kind=full ? .Circle : .Arc,a=a,b=full ? a : b,u=o,
		                      v={draw_cross(u,v)<0 ? -sweep : sweep,0},layer=f.layer})
		return
	}
	n := max(1,int(math.ceil(math.abs(sweep)/(math.PI/4))))
	step := sweep/f64(n)
	k := 4.0/3*math.tan(step/4)
	for i in 0 ..< n {
		t := start+f64(i)*step
		h := t+step
		a,b := o+u*math.cos(t)+v*math.sin(t),o+u*math.cos(h)+v*math.sin(h)
		append(out,Draw_Curve{kind=.Cubic,layer=f.layer,a=a,b=b,u=a+(v*math.cos(t)-u*math.sin(t))*k,v=b-(v*math.cos(h)-u*math.sin(h))*k})
	}
}

svg_arc :: proc(out: ^[dynamic]Draw_Curve,f: SVG_Frame,a,b: Vec2_f64,v: [7]f64) {
	if a == b { return }
	rx,ry := math.abs(v[0]),math.abs(v[1])
	if rx*ry == 0 { svg_emit(out,f,{a=a,b=b}); return }
	d := rotate_vec2_cw_deg((a-b)*0.5,-v[2])
	z := Vec2_f64{d.x/rx,d.y/ry}
	k := max(1.0,draw_len(z))
	rx,ry,z = rx*k,ry*k,z/k
	l := draw_dot(z,z)
	if l == 0 { return }
	q := draw_perp(z)*math.sqrt(max(0.0,(1-l)/l))
	if v[3] != v[4] { q = -q }
	x,y := rotate_vec2_cw_deg({rx,0},v[2]),rotate_vec2_cw_deg({0,ry},v[2])
	o := (a+b)*0.5+x*q.x+y*q.y
	start := draw_angle(z-q)
	sweep := normalize_angle_2pi(draw_angle(-z-q)-start)
	if v[4] == 0 { sweep -= 2*math.PI }
	before := len(out)
	vector_import_ellipse(out,f,o,x,y,start,sweep)
	if len(out)>before {
		out[before].a = f.p+svg_vector(f,a)
		out[len(out)-1].b = f.p+svg_vector(f,b)
	}
}

svg_path :: proc(out: ^[dynamic]Draw_Curve,f: SVG_Frame,data: string,poly := false,closed := false) -> bool {
	s := data
	cmd,prev := u8(0),u8(0)
	begin := len(out)
	p,first,handle := Vec2_f64{},Vec2_f64{},Vec2_f64{}
	if poly { cmd = 'M' }
	for {
		svg_space(&s)
		if len(s) == 0 { break }
		if s[0] >= 'A' { cmd,s = s[0],s[1:] }
		rel := cmd >= 'a'
		op := rel ? cmd-32 : cmd
		n := 0
		switch op {
		case 'M','L','T': n = 2
		case 'H','V': n = 1
		case 'S','Q': n = 4
		case 'C': n = 6
		case 'A': n = 7
		case 'Z':
			if len(out)>begin && draw_len(svg_vector(f,p-first))<1e-5 {
				out[len(out)-1].b = f.p+svg_vector(f,first)
			} else { svg_emit(out,f,{a=p,b=first}) }
			p,cmd,prev = first,0,op
			continue
		case: return false
		}
		v: [7]f64
		for &x,i in v[:n] {
			if op == 'A' && (i == 3 || i == 4) {
				svg_space(&s)
				if len(s) == 0 || (s[0] != '0' && s[0] != '1') { return false }
				x,s = f64(s[0]-'0'),s[1:]
				continue
			}
			ok: bool
			x,ok = svg_number(&s)
			if !ok { return false }
		}
		base := rel ? p : Vec2_f64{}
		b := base+Vec2_f64{v[max(0,n-2)],v[n-1]}
		u,w := base+Vec2_f64{v[0],v[1]},base+Vec2_f64{v[2],v[3]}
		switch op {
		case 'M': first,cmd,begin = b,rel ? 'l' : 'L',len(out)
		case 'H','V','L':
			if op == 'H' { b.y = p.y }
			if op == 'V' { b.x = p.x }
			svg_emit(out,f,{a=p,b=b})
		case 'C','S':
			if op == 'S' { w,u = u,(prev == 'C' || prev == 'S') ? 2*p-handle : p }
			svg_emit(out,f,{kind=.Cubic,a=p,b=b,u=u,v=w})
			handle = w
		case 'Q','T':
			if op == 'T' { u = (prev == 'Q' || prev == 'T') ? 2*p-handle : p }
			svg_emit(out,f,{kind=.Cubic,a=p,b=b,u=p+(u-p)*(2.0/3),v=b+(u-b)*(2.0/3)})
			handle = u
		case 'A': svg_arc(out,f,p,b,v)
		}
		p,prev = b,op
	}
	if closed { svg_emit(out,f,{a=p,b=first}) }
	return true
}

svg_read :: proc(data: []u8,layer: Proj_Layer,out: ^[dynamic]Draw_Curve,shapes: ^[dynamic]SVG_Shape = nil) -> bool {
	if shapes != nil && !strings.has_suffix(strings.trim_space(string(data)),">") { return false }
	doc,err := xml.parse_bytes(data,allocator=context.temp_allocator)
	if doc == nil { return false }
	defer xml.destroy(doc,context.temp_allocator)
	if err != .None || len(doc.elements) == 0 { return false }
	unit :: 25.4/96
	// Store children in reverse document order for a depth-first stack.
	Visit :: struct { index: int, frame: SVG_Frame, depth: int, instance: bool, paint: SVG_Paint }
	stack := make([dynamic]Visit,context.temp_allocator)
	ids := make(map[string]int,context.temp_allocator)
	child := make([]int,len(doc.elements),context.temp_allocator)
	prev := make([]int,len(doc.elements),context.temp_allocator)
	for &el,i in doc.elements {
		if id := svg_attr(&el,"id"); id != "" { ids[id] = i }
		if i > 0 && int(el.parent)<i { prev[i],child[el.parent] = child[el.parent],i }
	}
	if shapes != nil && doc.elements[0].ident != "svg" { return false }
	append(&stack,Visit{0,{x={unit,0},y={0,unit},layer=layer},0,false,{fill=0xff000000,width=1}})
	gradients := SVG_Gradients{elements=doc.elements[:],ids=ids,child=child,prev=prev}
	if shapes != nil { gradients.defs = make(map[int]SVG_Gradient_Def,context.temp_allocator) }
	budget := len(doc.elements)+1000000
	for len(stack)>0 {
		item := pop(&stack)
		budget -= 1
		if budget < 0 || item.depth > 64 { return false }
		el,f := doc.elements[item.index],item.frame
		if el.ident == "defs" || el.ident == "clipPath" || el.ident == "mask" || el.ident == "symbol" && !item.instance { continue }
		if !svg_transform(&f,svg_attr(&el,"transform")) { return false }
		if draw_cross(f.x,f.y) == 0 { continue }
		if el.ident == "svg" || el.ident == "use" {
			f.p += svg_vector(f,{svg_length(&el,"x"),svg_length(&el,"y")})
		}
		if el.ident == "svg" {
			view := svg_attr(&el,"viewBox")
			if shapes != nil {
				w,h := svg_length(&el,"width"),svg_length(&el,"height")
				f.viewport = {w > 0 ? w : 300,h > 0 ? h : 150}
			}
			if len(view) > 0 {
				v: [4]f64
				for &x in v { ok: bool; x,ok = svg_number(&view); if !ok { return false } }
				if min(v[2],v[3]) <= 0 { return false }
				w,h := svg_length(&el,"width"),svg_length(&el,"height")
				if w <= 0 { w = h > 0 ? h*v[2]/v[3] : v[2] }
				if h <= 0 { h = w*v[3]/v[2] }
				sx,sy := w/v[2],h/v[3]
				if svg_attr(&el,"preserveAspectRatio") != "none" { sx,sy = min(sx,sy),min(sx,sy) }
				f.p += svg_vector(f,{(w-sx*v[2])*0.5-v[0]*sx,(h-sy*v[3])*0.5-v[1]*sy})
				f.viewport = {w/sx,h/sy}
				f.x *= sx
				f.y *= sy
			}
		}
		f.skip = svg_attr(&el,"display") == "none"
		visibility := svg_attr(&el,"visibility")
		stroke := svg_attr(&el,"stroke")
		paint := item.paint
		if shapes != nil {
			for attr in el.attribs {
				if !svg_paint_set(&paint,attr.key,attr.val) { return false }
			}
		}
		for style in strings.split(svg_attr(&el,"style"),";",context.temp_allocator) {
			k := strings.index(style,":")
			if k < 0 { continue }
			key,value := style[:k],style[k+1:]
			if shapes != nil && !svg_paint_set(&paint,strings.trim_space(key),strings.trim_space(value)) { return false }
			switch strings.trim_space(key) {
			case "stroke": stroke = strings.trim_space(value)
			case "display": f.skip = strings.trim_space(value) == "none"
			case "visibility": visibility = strings.trim_space(value)
			}
		}
		f.layer = vector_read_layer(svg_attr(&el,"data-layer"),vector_read_layer(stroke,f.layer))
		if f.skip { continue }
		if visibility == "visible" { f.hidden = false }
		if visibility == "hidden" || visibility == "collapse" { f.hidden = true }
		if el.ident == "use" {
			ref := svg_attr(&el,"href")
			if ref == "" { ref = svg_attr(&el,"xlink:href") }
			if len(ref)>1 && ref[0]=='#' {
				if id,ok := ids[ref[1:]]; ok { append(&stack,Visit{id,f,item.depth+1,true,paint}) }
			}
			continue
		}
		for j := child[item.index]; j != 0; j = prev[j] { append(&stack,Visit{j,f,item.depth,false,paint}) }
		if f.hidden { continue }
		begin := len(out)
		switch el.ident {
		case "text","image","style","foreignObject":
			if shapes != nil { return false }
		case "path": if !svg_path(out,f,svg_attr(&el,"d")) { return false }
		case "polygon","polyline": if !svg_path(out,f,svg_attr(&el,"points"),true,el.ident == "polygon") { return false }
		case "line":
			svg_emit(out,f,{a={svg_length(&el,"x1"),svg_length(&el,"y1")},b={svg_length(&el,"x2"),svg_length(&el,"y2")}})
		case "circle","ellipse":
			rx,ry := svg_length(&el,"rx"),svg_length(&el,"ry")
			if el.ident == "circle" { rx = svg_length(&el,"r"); ry = rx }
			if min(rx,ry) <= 0 { continue }
			vector_import_ellipse(out,f,{svg_length(&el,"cx"),svg_length(&el,"cy")},{rx,0},{0,ry},0,2*math.PI)
		case "rect":
			a := Vec2_f64{svg_length(&el,"x"),svg_length(&el,"y")}
			w,h := svg_length(&el,"width"),svg_length(&el,"height")
			if min(w,h) <= 0 { continue }
			rx,ry := svg_length(&el,"rx"),svg_length(&el,"ry")
			if svg_attr(&el,"rx") == "" { rx = ry }
			if svg_attr(&el,"ry") == "" { ry = rx }
			if min(rx,ry) > 0 {
				rx,ry = min(rx,w*0.5),min(ry,h*0.5)
				centers := [4]Vec2_f64{{w-rx,ry},{w-rx,h-ry},{rx,h-ry},{rx,ry}}
				radial := [4]Vec2_f64{{0,-ry},{rx,0},{0,ry},{-rx,0}}
				for center,j in centers {
					svg_emit(out,f,{a=a+centers[(j+3)%4]+radial[j],b=a+center+radial[j]})
					vector_import_ellipse(out,f,a+center,{rx,0},{0,ry},f64(j-1)*math.PI/2,math.PI/2)
				}
			} else {
				pts := [4]Vec2_f64{a,a+{w,0},a+{w,h},a+{0,h}}
				for pt,j in pts { svg_emit(out,f,{a=pt,b=pts[(j+1)%4]}) }
			}
		}
		if shapes != nil && len(out) > begin {
			paint.width *= math.sqrt(math.abs(draw_cross(f.x,f.y)))
			sh := SVG_Shape{begin=begin,end=len(out),paint=paint}
			for ref,i in paint.refs {
				if ref == "" { continue }
				g,ok := svg_resolve_gradient(&gradients,ref,f,out[begin:])
				if !ok { return false }
				sh.gradients[i] = g
				// A zero-area object bounding box has no paint server.
				if g == nil {
					if i == 0 { sh.paint.fill = 0 } else { sh.paint.stroke = 0 }
				}
			}
			if sh.paint.fill == 0 && (sh.paint.stroke == 0 || sh.paint.width <= 0) { continue }
			sh.paint.refs = {}
			append(shapes,sh)
		}
	}
	return true
}

DXF_Vertex :: struct { p: Vec2_f64, bulge: f64 }

dxf_polyline :: proc(out: ^[dynamic]Draw_Curve,pts: []DXF_Vertex,closed: bool,layer: Proj_Layer) {
	for v,i in pts {
		if i+1 == len(pts) && !closed { break }
		b := pts[(i+1)%len(pts)].p
		c := Draw_Curve{a=v.p,b=b,layer=layer}
		if math.abs(v.bulge) > 1e-12 {
			k := -v.bulge
			c.kind,c.v.x = .Arc,4*math.atan(k)
			c.u = (v.p+b)*0.5+draw_perp(b-v.p)*((1-k*k)/(4*k))
		}
		if draw_valid(c) { append(out,c) }
	}
}

dxf_read :: proc(data: string,layer: Proj_Layer,out: ^[dynamic]Draw_Curve) -> bool {
	lines := strings.split_lines(data,context.temp_allocator)
	for &line in lines { line = strings.trim_space(line) }
	unit := f64(1)
	entities,legacy,closed := false,false,false
	pts := make([dynamic]DXF_Vertex,context.temp_allocator)
	op := layer
	for i := 0; i+1 < len(lines); {
		code,kind := lines[i],lines[i+1]
		i += 2
		if code != "0" { continue }
		start := i
		for i+1 < len(lines) && lines[i] != "0" {
			if lines[i+1] == "$INSUNITS" && i+3 < len(lines) {
				switch lines[i+3] {
				case "1": unit = 25.4
				case "2": unit = 304.8
				case "5": unit = 10
				case "6": unit = 1000
				case "9": unit = 0.0254
				case "14": unit = 100
				}
			}
			i += 2
		}
		if kind == "SECTION" { entities = start+1 < i && lines[start+1] == "ENTITIES"; continue }
		if kind == "ENDSEC" { entities = false; continue }
		if !entities { continue }
		if kind == "SEQEND" && legacy {
			dxf_polyline(out,pts[:],closed,op)
			legacy = false
			continue
		}
		if kind != "VERTEX" {
			clear(&pts)
			op,closed = layer,false
		}
		a,b := Vec2_f64{},Vec2_f64{}
		r,lo,hi,bulge := f64(0),f64(0),f64(0),f64(0)
		for j := start; j+1 < i; j += 2 {
			key,value := lines[j],lines[j+1]
			if key == "8" { op = vector_read_layer(value,op); continue }
			if key == "70" && kind != "VERTEX" {
				flags,_ := strconv.parse_int(value)
				closed = flags&1 != 0
				continue
			}
			if key != "10" && key != "20" && key != "11" && key != "21" && key != "40" && key != "41" && key != "42" && key != "50" && key != "51" { continue }
			x,ok := strconv.parse_f64(value)
			if !ok || math.is_inf(x) || math.is_nan(x) { return false }
			switch key {
			case "10":
				a.x = x*unit
				if kind == "LWPOLYLINE" || kind == "SPLINE" { append(&pts,DXF_Vertex{p=a}) }
			case "20":
				a.y = -x*unit
				if (kind == "LWPOLYLINE" || kind == "SPLINE") && len(pts)>0 { pts[len(pts)-1].p.y = a.y }
			case "11": b.x = x*unit
			case "21": b.y = -x*unit
			case "40": r = kind == "ELLIPSE" ? x : x*unit
			case "41": if kind == "ELLIPSE" { lo = x }
			case "42":
				if kind == "ELLIPSE" { hi = x; continue }
				bulge = x
				if kind == "LWPOLYLINE" && len(pts)>0 { pts[len(pts)-1].bulge = x }
			case "50": lo = -x*math.PI/180
			case "51": hi = -x*math.PI/180
			}
		}
		switch kind {
		case "LINE": if a != b { append(out,Draw_Curve{a=a,b=b,layer=op}) }
		case "CIRCLE","ARC":
			if r <= 0 { return false }
			sweep := kind == "CIRCLE" ? -2*math.PI : -normalize_angle_2pi(lo-hi)
			c := Draw_Curve{kind=kind == "CIRCLE" ? .Circle : .Arc,u=a,v={sweep,0},layer=op}
			c.a = a+Vec2_f64{math.cos(lo),math.sin(lo)}*r
			c.b = kind == "CIRCLE" ? c.a : draw_eval(c,1)
			append(out,c)
		case "ELLIPSE":
			if r <= 0 || r > 1 || draw_len(b) < 1e-8 { return false }
			sweep := normalize_angle_2pi(hi-lo)
			if sweep < 1e-10 { sweep = 2*math.PI }
			vector_import_ellipse(out,{x={1,0},y={0,1},layer=op},a,b,-draw_perp(b)*r,lo,sweep)
		case "LWPOLYLINE": dxf_polyline(out,pts[:],closed,op)
		case "POLYLINE": legacy = true
		case "VERTEX": if legacy { append(&pts,DXF_Vertex{a,bulge}) }
		case "SPLINE":
			if len(pts) == 4 { append(out,Draw_Curve{kind=.Cubic,a=pts[0].p,u=pts[1].p,v=pts[2].p,b=pts[3].p,layer=op}) }
		}
	}
	// Change the DXF Y-up convention once for the entire drawing, preserving relative positions.
	if len(out^) == 0 { return false }
	top := draw_bounds(out^[0]).min.y
	for c in out^ { top = min(top,draw_bounds(c).min.y) }
	for &c in out^ {
		c.a.y -= top
		c.b.y -= top
		if c.kind != .Line { c.u.y -= top }
		if c.kind == .Cubic { c.v.y -= top }
	}
	return true
}
