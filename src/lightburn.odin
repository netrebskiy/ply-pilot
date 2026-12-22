package main

import "core:fmt"
import "core:math"
import "core:net"
import "core:strings"
import win "core:sys/windows"

lb_send :: proc(path: string,port := 19840,timeout := i32(3000)) -> string {
	socket,err := net.make_unbound_udp_socket(.IP4)
	if err!=nil { return "Cannot create LightBurn socket" }
	defer net.close(socket)
	if net.bind(socket,{net.IP4_Loopback,port+1})!=nil { return "LightBurn reply port busy" }
	ms := timeout
	if win.setsockopt(win.SOCKET(socket),win.SOL_SOCKET,win.SO_RCVTIMEO,&ms,4)!=0 { return "Cannot set LightBurn timeout" }
	target := net.Endpoint{net.IP4_Loopback,port}
	for msg,i in ([2]string{"PING",fmt.tprintf("LOADFILE:%s",path)}) {
		n,e := net.send_udp(socket,transmute([]u8)msg,target)
		if e!=nil || n!=len(msg) { return "LightBurn send failed" }
		buf: [64]u8
		count,peer,r := net.recv_udp(socket,buf[:])
		if r!=nil { return i==0 ? "LightBurn did not answer" : "LightBurn load unconfirmed" }
		if peer!=target { return "Unexpected LightBurn sender" }
		switch strings.trim_space(string(buf[:count])) {
		case "OK":
		case "!": return "LightBurn rejected request"
		case "?": return "Invalid LightBurn command"
		case: return "Unexpected LightBurn reply"
		}
	}
	return ""
}

LB_Writer :: struct {
	job: ^Export_Job,
	box: BBox2_f64,
	used: [32]bool,
	shapes: strings.Builder,
	path: [dynamic]Draw_Curve,
}

lb_index :: proc(w: ^LB_Writer,role: Sheet_Role,closed: bool) -> u8 {
	idx := w.job.colors[role]
	w.used[idx] = true
	if idx<30 && !closed && w.job.layers[idx][.fill]!=0 {
		w.job.bad_layer,w.job.failure = idx,"Open paths require Line mode. Change mode or remap the role."
	}
	return idx
}

lb_point :: proc(w: ^LB_Writer,p: Vec2_f64) -> Vec2_f64 {
	return {p.x-w.box.min.x,w.box.max.y-p.y}
}

lb_ellipse :: proc(w: ^LB_Writer,role: Sheet_Role,center,a,b: Vec2_f64) {
	c := lb_point(w,center)
	r,s := draw_len(a),draw_len(b)
	if r==0 || s==0 { return }
	fmt.sbprintf(&w.shapes,"<Shape Type=\"Ellipse\" CutIndex=\"%d\" Rx=\"%.9f\" Ry=\"%.9f\"><XForm>%.12f %.12f %.12f %.12f %.9f %.9f</XForm></Shape>\n",
	             lb_index(w,role,true),r,s,a.x/r,-a.y/r,b.x/s,-b.y/s,c.x,c.y)
}

// Tangent-matched cubic spans of at most 22.5 degrees (radial error < 7e-8 R).
lb_add :: proc(w: ^LB_Writer,c: Draw_Curve) {
	if c.kind!=.Arc { append(&w.path,c); return }
	n := max(1,int(math.ceil(math.abs(c.v.x)*8/math.PI)))
	k := 4.0/3.0*math.tan(c.v.x/(4*f64(n)))
	a := c.a
	for j in 1..=n {
		b := j==n ? c.b : draw_eval(c,f64(j)/f64(n))
		p,q := a-c.u,b-c.u
		append(&w.path,Draw_Curve{kind=.Cubic,a=a,b=b,u=a+Vec2_f64{-p.y,p.x}*k,v=b-Vec2_f64{-q.y,q.x}*k})
		a = b
	}
}

lb_flush :: proc(w: ^LB_Writer,role: Sheet_Role,closed: bool) {
	if len(w.path)==0 { return }
	defer clear(&w.path)
	first,last := w.path[0],w.path[len(w.path)-1]
	if first.kind==.Circle && len(w.path)==1 {
		r := draw_len(first.a-first.u)
		lb_ellipse(w,role,first.u,{r,0},{0,-r})
		return
	}
	if closed && draw_len(last.b-first.a)>1e-7 { append(&w.path,Draw_Curve{a=last.b,b=first.a}) }
	sb := &w.shapes
	fmt.sbprintf(sb,"<Shape Type=\"Path\" CutIndex=\"%d\"><XForm>1 0 0 1 0 0</XForm><VertList>",lb_index(w,role,closed))
	n := len(w.path)+int(!closed)
	for i in 0..<n {
		p := lb_point(w,i<len(w.path) ? w.path[i].a : last.b)
		fmt.sbprintf(sb,"V%.9f %.9f",p.x,p.y)
		prev := (i+len(w.path)-1)%len(w.path)
		if i<len(w.path) && w.path[i].kind==.Cubic {
			u := lb_point(w,w.path[i].u)
			fmt.sbprintf(sb,"c0x%.9fc0y%.9f",u.x,u.y)
		} else { strings.write_string(sb,"c0x1") }
		if (i>0 || closed) && w.path[prev].kind==.Cubic {
			v := lb_point(w,w.path[prev].v)
			fmt.sbprintf(sb,"c1x%.9fc1y%.9f",v.x,v.y)
		} else { strings.write_string(sb,"c1x1") }
	}
	strings.write_string(sb,"</VertList><PrimList>")
	for c,i in w.path { fmt.sbprintf(sb,"%s%d %d",c.kind==.Cubic ? "B" : "L",i,(i+1)%n) }
	strings.write_string(sb,"</PrimList></Shape>\n")
}

lb_settings :: proc(sb: ^strings.Builder,w: ^LB_Writer) {
	for role in ([]Sheet_Role{.Engrave,.Scores,.Labels,.Artwork_Cut,.Holes,.Slots,.Outlines,.Sheets}) {
		idx := w.job.colors[role]
		if !w.used[idx] { continue }
		w.used[idx] = false
		tool := idx>=30
		kind := tool ? "Tool" : w.job.layers[idx][.fill]!=0 ? "Scan" : "Cut"
		fmt.sbprintf(sb,"<CutSetting type=\"%s\"><index Value=\"%d\"/><name Value=\"%s\"/><doOutput Value=\"%d\"/>",kind,idx,tool ? LIGHTBURN_CODES[idx] : lb_roles(w.job.colors,idx),int(!tool))
		if !tool {
			l := &w.job.layers[idx]
			if l[.minPower]>l[.maxPower] { w.job.bad_layer,w.job.failure = idx,"Minimum power exceeds maximum" }
			for f in LB_Field {
				if f==.fill || f==.LPI || !lb_visible(f,l) || f==.speed && l[f]==0 { continue }
				fmt.sbprintf(sb,"<%s Value=\"%.12g\"/>",f,l[f])
			}
			if l[.fill]==0 && l[.tabsEnabled]!=0 { strings.write_string(sb,"<manualTabs Value=\"0\"/>") }
		}
		strings.write_string(sb,"</CutSetting>\n")
	}
}

lb_write :: proc(job: ^Export_Job,label_ids: map[u32]bool) -> (string,bool) {
	vs := &job.vs
	box,ok := vector_space_bbox_mm(vs)
	if !ok { return "",false }
	w := LB_Writer{job=job,box=box,shapes=strings.builder_make(context.temp_allocator),path=make([dynamic]Draw_Curve,context.temp_allocator)}
	curves := make([dynamic]Draw_Curve,context.temp_allocator)
	pp := &vs.proj_pool
	for &it in vs.items {
		if it.kind==.Sheet {
			p := flat_item_world_corners_mm(vs,&it)
			for a,i in p { lb_add(&w,{a=a,b=p[(i+1)%4]}) }
			lb_flush(&w,.Sheets,true)
			continue
		}
		if it.kind!=.Part { continue }
		slot := proj_pool_slot(pp,it.proj_id)
		if slot<0 { continue }
		pos,deg := it.pos_mm,it.rot_deg
		b,start := pp.bboxes[slot],pp.loop_start[slot]
		for lp in pp.loops[start:start+pp.loop_count[slot]] {
			if lp.seg_count==0 { continue }
			role := pool_loop_role(lp)
			seg := pp.segs[lp.seg_start]
			if lp.seg_count==1 && Proj_Seg_Kind(seg.kind)==.Polyline && (seg.c1!=Vec2_f64{} && seg.c2!=Vec2_f64{}) {
				c := flat_map_point_sheet_mm(pos,deg,b,seg.center)
				lb_ellipse(&w,role,c,flat_map_point_sheet_mm(pos,deg,b,seg.center+seg.c1)-c,flat_map_point_sheet_mm(pos,deg,b,seg.center+seg.c2)-c)
				continue
			}
			clear(&curves)
			draw_pool_loop(pp,lp,pos,deg,b,&curves)
			for c,i in curves {
				if i>0 && draw_len(c.a-curves[i-1].b)>1e-2 { lb_flush(&w,role,false) }
				lb_add(&w,c)
			}
			lb_flush(&w,role,lp.is_open==0)
		}
	}
	guides := sheet_guide_art(vs)
	draw_export_paths(nil,vs,&guides,box,{lb=&w,guides=true})
	draw_export_paths(nil,vs,vs,box,{lb=&w,label_ids=label_ids})
	sb := strings.builder_make(context.temp_allocator)
	strings.write_string(&sb,"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<LightBurnProject AppVersion=\"2.0.05\" FormatVersion=\"1\" MirrorX=\"False\" MirrorY=\"False\">\n")
	lb_settings(&sb,&w)
	strings.write_string(&sb,strings.to_string(w.shapes))
	strings.write_string(&sb,"</LightBurnProject>\n")
	return strings.to_string(sb),job.failure==""
}
