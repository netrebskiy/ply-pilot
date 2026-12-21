package main

import "core:math"

// Built-in single-line stroke font (6x10 grid in Y-up, descenders to -2)
stroke_glyph_strokes :: proc(ch: u8) -> (strokes: string, advance_units: f64) {
	// Legacy straight strokes and shared advances. A semicolon lifts the pen.
	switch ch {
	case 'A': return "00 39 60;13 53", 7.8
	case 'B': return "00 09 49 58 56 45 05;45 54 51 40 00", 7.8
	case 'C': return "68 49 29 07 02 20 40 61", 7.8
	case 'D': return "00 09 39 57 52 30 00", 7.8
	case 'E': return "59 09 00 50;05 45", 7.5
	case 'F': return "59 09 00;05 45", 7.3
	case 'G': return "68 49 29 07 02 20 50 62 64 34", 7.8
	case 'H': return "00 09;60 69;05 65", 7.8
	case 'I': return "19 59;39 30;10 50", 7.2
	case 'J': return "29 69;59 52 30 10 02", 7.6
	case 'K': return "00 09;69 04;26 60", 7.8
	case 'L': return "09 00 50", 7.3
	case 'M': return "00 09 34 69 60", 8.0
	case 'N': return "00 09 60 69", 7.8
	case 'O': return "29 49 67 62 40 20 02 07 29", 7.8
	case 'P': return "00 09 49 67 65 44 04", 7.8
	case 'Q': return "29 49 67 62 40 20 02 07 29;42 60", 7.8
	case 'R': return "00 09 49 67 65 44 04;34 60", 7.8
	case 'S': return "68 49 29 08 06 25 44 63 61 40 20 01", 7.8
	case 'T': return "09 69;39 30", 7.6
	case 'U': return "09 02 20 40 62 69", 7.8
	case 'V': return "09 30 69", 7.8
	case 'W': return "09 10 35 50 69", 8.0
	case 'X': return "09 60;69 00", 7.8
	case 'Y': return "09 35 69;35 30", 7.8
	case 'Z': return "09 69 00 60", 7.8

	case 'a': return "15 45 54 50;53 13 02 01 10 40 51", 6.8
	case 'b': return "09 00 40 51 54 45 05", 6.8
	case 'c': return "54 45 15 04 01 10 40 51", 6.6
	case 'd': return "59 50 10 01 04 15 55", 6.8
	case 'e': return "03 53 54 45 15 04 01 10 40 51", 6.8
	case 'f': return "58 49 39 28 20;05 45", 6.2
	case 'g': return "55 15 04 01 10 40 51;55 5a 4b 1b 0a", 6.8
	case 'h': return "09 00;04 15 45 54 50", 6.8
	case 'i': return "25 20;28 27", 4.6
	case 'j': return "35 3a 2b 1b 0a;38 37", 5.2
	case 'k': return "09 00;55 02;23 50", 6.6
	case 'l': return "29 21 30", 4.6
	case 'm': return "05 00;04 15 25 34 30;34 45 55 64 60", 7.8
	case 'n': return "05 00;04 15 45 54 50", 6.8
	case 'o': return "15 45 54 51 40 10 01 04 15", 6.8
	case 'p': return "05 0b;04 15 45 54 51 40 10 01", 6.8
	case 'q': return "55 5b;54 45 15 04 01 10 40 51", 6.8
	case 'r': return "05 00;04 25 45 54", 6.0
	case 's': return "54 45 15 04 13 42 51 40 10 01", 6.6
	case 't': return "28 21 30 50;05 45", 6.0
	case 'u': return "05 01 10 40 51 55", 6.8
	case 'v': return "05 30 55", 6.8
	case 'w': return "05 10 33 50 65", 7.8
	case 'x': return "05 50;55 00", 6.8
	case 'y': return "05 30;55 2a 1b 0b", 6.8
	case 'z': return "05 55 00 50", 6.6

	case '0': return "29 49 67 62 40 20 02 07 29;12 57", 7.8
	case '1': return "17 39 30;10 50", 7.2
	case '2': return "07 29 49 67 65 00 60", 7.8
	case '3': return "08 29 49 67 66 45 25;45 64 61 40 20 01", 7.8
	case '4': return "50 59 03 63", 7.8
	case '5': return "69 19 05 45 63 61 40 10 01", 7.8
	case '6': return "58 49 29 07 01 20 40 61 64 45 05", 7.8
	case '7': return "09 69 20", 7.8
	case '8': return "25 06 08 29 49 68 66 45 25 04 01 20 40 61 64 45", 7.8
	case '9': return "64 44 24 05 08 29 49 67 61 40 20 11", 7.8

	case '?': return "07 29 49 67 65 34 32;31 30", 7.8
	case '-': return "14 54", 7.2
	case '_': return "00 60", 7.4
	case ' ': return "", 5.0
	}
	return "00 60 69 09 00", 7.6
}

Stroke_Pen :: struct {
	proj: Proj_Face_2D,
	init: bool,
	x, scale, width, slant: f64,
	at: Vec2_f64,
}

stroke_point :: proc(p: ^Stroke_Pen,v: Vec2_f64) -> Vec2_f64 {
	return {p.x+(v.x*p.width+v.y*p.slant)*p.scale,v.y*p.scale}
}

stroke_move :: proc(p: ^Stroke_Pen,at: Vec2_f64,capacity := 4) {
	p.at = at
	append(&p.proj.loops,Proj_Loop{
		is_open=true,is_outer=true,
		segments=make([dynamic]Proj_Segment,0,capacity,p.proj.loops.allocator),
	})
}

stroke_line :: proc(p: ^Stroke_Pen,to: Vec2_f64) {
	a,b := stroke_point(p,p.at),stroke_point(p,to)
	append(&p.proj.loops[len(p.proj.loops)-1].segments,Proj_Segment{kind=.Line,p0=a,p1=b})
	bbox2_expand_point(&p.proj.bbox,a,&p.init)
	bbox2_expand_point(&p.proj.bbox,b,&p.init)
	p.at = to
}

stroke_arc :: proc(p: ^Stroke_Pen,center,to: Vec2_f64,ccw: bool) {
	a,b := draw_angle(p.at-center),draw_angle(to-center)
	circle := p.at == to
	segs := &p.proj.loops[len(p.proj.loops)-1].segments
	if p.slant == 0 {
		c,r := stroke_point(p,center),draw_len(p.at-center)*p.scale
		append(segs,Proj_Segment{
			kind=circle ? .Circle : .Arc,center=c,radius=r,start_angle=a,end_angle=b,is_ccw=ccw,
			p0=stroke_point(p,p.at),p1=stroke_point(p,to),
		})
		bbox2_expand_arc(&p.proj.bbox,c,r,a,b,ccw,&p.init)
	} else {
		// Italic shear turns a circle into an ellipse. Shear the control
		// points of cubic spans of at most a quarter turn along with it.
		span := circle ? 2*math.PI : normalize_angle_2pi(ccw ? b-a : a-b)
		n := int(math.ceil(span/(math.PI/2)))
		step := (ccw ? span : -span)/f64(n)
		k := (4.0/3.0)*math.tan(step/4)
		from := p.at
		for i in 1 ..= n {
			end := i == n ? to : center+rotate_vec2_cw_deg(p.at-center,step*f64(i)*180/math.PI)
			seg := Proj_Segment{
				kind=.Cubic_Bezier,p0=stroke_point(p,from),p1=stroke_point(p,end),
				c1=stroke_point(p,from+draw_perp(from-center)*k),
				c2=stroke_point(p,end-draw_perp(end-center)*k),
			}
			append(segs,seg)
			bbox2_expand_cubic_bezier(&p.proj.bbox,seg.p0,seg.c1,seg.c2,seg.p1,&p.init)
			from = end
		}
	}
	p.at = to
}

stroke_circle :: proc(p: ^Stroke_Pen,center: Vec2_f64,r: f64) {
	stroke_move(p,center+Vec2_f64{r,0},p.slant == 0 ? 1 : 4)
	stroke_arc(p,center,p.at,true)
}

build_stroke_label_proj :: proc(text: string,height_mm: f64,allocator := context.allocator,style: u8 = 0) -> Proj_Face_2D {
	h := max(f64(1),height_mm)
	font := style & TEXT_FONT_MASK
	widths := [4]f64{1,1,0.72,1.25}
	p := Stroke_Pen{scale=h/9,width=widths[font],slant=style & TEXT_ITALIC != 0 ? 0.22 : 0}
	p.proj.loops = make([dynamic]Proj_Loop,0,16,allocator)
	cursor: f64
	passes := style & TEXT_BOLD != 0 ? 2 : 1
	for i in 0 ..< len(text) {
		ch := text[i]
		strokes,adv := stroke_glyph_strokes(ch)
		offset: f64
		if font == 1 {
			offset = (9-adv)*0.5
			adv = 9
		}
		for pass in 0 ..< passes {
			p.x = cursor+(offset+0.55*f64(pass))*p.scale
			if font == 0 && stroke_round_glyph(&p,ch) { continue }
			for j := 0; j < len(strokes); j += 3 {
				y := strokes[j+1]
				point := Vec2_f64{f64(strokes[j]-'0'),y == 'a' ? -1 : y == 'b' ? -2 : f64(y-'0')}
				if j == 0 || strokes[j-1] == ';' { stroke_move(&p,point) }
				else { stroke_line(&p,point) }
			}
		}
		cursor += adv*p.scale*p.width
	}
	if !p.init { p.proj.bbox = {min={0,0},max={max(f64(1),h*0.6),h}} }
	return p.proj
}

// The regular face uses the same cap height, baseline and advances as
// the straight variants. Each arc is specified by center, end and direction.
stroke_round_glyph :: proc(p: ^Stroke_Pen,ch: u8) -> bool {
	move :: stroke_move
	line :: stroke_line
	arc :: stroke_arc
	circle :: stroke_circle
	switch ch {
	case '0','O','Q':
		move(p,{0,3})
		line(p,{0,6})
		arc(p,{3,6},{6,6},false)
		line(p,{6,3})
		arc(p,{3,3},{0,3},false)
		if ch == '0' { move(p,{1,2}); line(p,{5,7}) }
		if ch == 'Q' { move(p,{4,2}); line(p,{6,0}) }
	case '2':
		move(p,{0,6})
		arc(p,{3,6},{4.8,3.6},false)
		line(p,{0,0})
		line(p,{6,0})
	case '3':
		move(p,{0.6,8.1})
		arc(p,{2.4,6.75},{2.4,9},false)
		line(p,{3.5,9})
		arc(p,{3.5,6.75},{3.5,4.5},false)
		line(p,{2,4.5})
		move(p,{3.5,4.5})
		arc(p,{3.5,2.25},{3.5,0},false)
		line(p,{2.25,0})
		arc(p,{2.25,2.25},{0,2.25},false)
	case '5':
		move(p,{6,9})
		line(p,{0.75,9})
		line(p,{0.25,5})
		line(p,{3.5,5})
		arc(p,{3.5,2.5},{3.5,0},false)
		line(p,{2,0})
		arc(p,{2,2},{0,2},false)
	case '6':
		move(p,{5.2,7.9})
		arc(p,{3,6.25},{0.25,6.25},true)
		line(p,{0.25,2.75})
		circle(p,{3,2.75},2.75)
	case '8':
		circle(p,{3,7},2)
		circle(p,{3,2.5},2.5)
	case '9':
		circle(p,{3,6.25},2.75)
		move(p,{5.75,6.25})
		line(p,{5.75,2.75})
		arc(p,{3,2.75},{0.8,1.1},false)
	case 'B':
		move(p,{0,0})
		line(p,{0,9})
		line(p,{3.5,9})
		arc(p,{3.5,7},{3.5,5},false)
		line(p,{0,5})
		move(p,{3.5,5})
		arc(p,{3.5,2.5},{3.5,0},false)
		line(p,{0,0})
	case 'C','G':
		move(p,{5.4,7.8})
		arc(p,{3,6},{0,6},true)
		line(p,{0,3})
		if ch == 'G' {
			arc(p,{3,3},{6,3},true)
			line(p,{6,4.5})
			line(p,{3.5,4.5})
		} else {
			arc(p,{3,3},{5.4,1.2},true)
		}
	case 'D':
		move(p,{0,0})
		line(p,{0,9})
		line(p,{2.5,9})
		arc(p,{2.5,5.5},{6,5.5},false)
		line(p,{6,3.5})
		arc(p,{2.5,3.5},{2.5,0},false)
		line(p,{0,0})
	case 'J':
		move(p,{2,9})
		line(p,{6,9})
		move(p,{5,9})
		line(p,{5,2.5})
		arc(p,{2.5,2.5},{0,2.5},false)
	case 'P','R':
		move(p,{0,0})
		line(p,{0,9})
		line(p,{3.5,9})
		arc(p,{3.5,6.5},{3.5,4},false)
		line(p,{0,4})
		if ch == 'R' { move(p,{3,4}); line(p,{6,0}) }
	case 'S','s':
		w: f64 = ch == 'S' ? 6 : 5
		r: f64 = ch == 'S' ? 2.25 : 1.25
		move(p,{w-0.2*r,3.6*r})
		arc(p,{w-r,3*r},{w-r,4*r},true)
		line(p,{r,4*r})
		arc(p,{r,3*r},{r,2*r},true)
		line(p,{w-r,2*r})
		arc(p,{w-r,r},{w-r,0},false)
		line(p,{r,0})
		arc(p,{r,r},{0.2*r,0.4*r},false)
	case 'U','u':
		r: f64 = ch == 'U' ? 3 : 2.5
		h: f64 = ch == 'U' ? 9 : 5
		move(p,{0,h})
		line(p,{0,r})
		arc(p,{r,r},{2*r,r},true)
		line(p,{2*r,h})
	case 'a':
		move(p,{1,5})
		line(p,{3.5,5})
		arc(p,{3.5,3.5},{5,3.5},false)
		line(p,{5,0})
		move(p,{5,2.8})
		line(p,{1.4,2.8})
		arc(p,{1.4,1.4},{1.4,0},true)
		line(p,{3.6,0})
		arc(p,{3.6,1.4},{5,1.4},true)
	case 'b','d','g','o','p','q':
		circle(p,{2.5,2.5},2.5)
		if ch == 'o' { break }
		x: f64 = ch == 'b' || ch == 'p' ? 0 : 5
		if ch == 'g' {
			move(p,{5,5})
			line(p,{5,0})
			arc(p,{3,0},{3,-2},false)
			line(p,{1,-2})
			arc(p,{1,-1},{0,-1},false)
		} else if ch == 'b' || ch == 'd' {
			move(p,{x,9})
			line(p,{x,0})
		} else {
			move(p,{x,5})
			line(p,{x,-2})
		}
	case 'c','e':
		if ch == 'e' {
			move(p,{0,2.5})
			line(p,{5,2.5})
		} else { move(p,{4.5,4}) }
		arc(p,{2.5,2.5},{4.5,1},true)
	case 'f':
		move(p,{5,7.5})
		arc(p,{3.5,7.5},{2,7.5},true)
		line(p,{2,0})
		move(p,{0,5})
		line(p,{4.5,5})
	case 'h','m','n','r':
		move(p,{0,ch == 'h' ? 9 : 5})
		line(p,{0,0})
		r: f64 = ch == 'm' ? 1.5 : 2.5
		for i in 0 ..< (ch == 'm' ? 2 : 1) {
			x := 2*r*f64(i)
			move(p,{x,5-r})
			if ch == 'r' {
				arc(p,{r,5-r},{4,4.5},false)
			} else {
				arc(p,{x+r,5-r},{x+2*r,5-r},false)
				line(p,{x+2*r,0})
			}
		}
	case 'j':
		move(p,{3,5})
		line(p,{3,-0.5})
		arc(p,{1.5,-0.5},{0,-0.5},false)
		move(p,{3,8})
		line(p,{3,7})
	case 'l','t':
		move(p,{2,ch == 'l' ? 9 : 8})
		line(p,{2,1})
		arc(p,{3,1},{3,0},true)
		if ch == 't' {
			line(p,{5,0})
			move(p,{0,5})
			line(p,{4.5,5})
		}
	case 'y':
		move(p,{0,5})
		line(p,{2.5,0})
		move(p,{5,5})
		// The radius at the join is perpendicular to the descending leg.
		center := Vec2_f64{2.5-math.sqrt(5.0),0}
		line(p,center+Vec2_f64{2,-1}*(2/math.sqrt(5.0)))
		arc(p,center,{center.x,-2},false)
		line(p,{0,-2})
	case: return false
	}
	return true
}
