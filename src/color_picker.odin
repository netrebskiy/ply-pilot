package main

import "core:fmt"
import "core:math"
import "core:strings"
import w "core:sys/windows"

foreign import picker_gdi "system:gdi32.lib"
foreign picker_gdi {
	GetPixel :: proc "system" (dc: w.HDC,x,y: i32) -> u32 ---
}

Color_Picker :: struct {
	anchor: ^UI_Box,
	h,s,v: f32, // Degrees, unit saturation and value. Retain hue through gray.
	field: int, // HSV, RGB, then the shared hex preview.
	number: UI_Text_Input,
	ring, sampling, changed, invalid: bool,
}

color_from_rgb :: proc(p: ^Color_Picker,rgb: u32) {
	r,g,b := f32(u8(rgb>>16)),f32(u8(rgb>>8)),f32(u8(rgb))
	hi := max(r,g,b)
	d := hi-min(r,g,b)
	p.v = hi/255
	if hi > 0 { p.s = d/hi }
	if d == 0 { return }
	switch {
	case hi == r: p.h = (g-b)/d
	case hi == g: p.h = 2+(b-r)/d
	case: p.h = 4+(r-g)/d
	}
	if p.h < 0 { p.h += 6 }
	p.h *= 60
}

color_rgb :: proc(h,s,v: f32) -> u32 {
	channel :: proc(x,s,v: f32) -> u32 {
		t := math.abs(x-3)-1
		return u32(math.round(255*v*(1-s+s*clamp(t,f32(0),f32(1)))))
	}
	x := h/60
	return channel(x,s,v)<<16 | channel(x < 2 ? x+4 : x-2,s,v)<<8 | channel(x < 4 ? x+2 : x-4,s,v)
}

color_preview :: proc(app: ^App_State) {
	p := &app.color_picker
	ui_text_input_set(&app.instr.note,fmt.tprintf("#%06X",color_rgb(p.h,p.s,p.v)))
	p.changed,p.invalid = true,false
}

color_commit :: proc(app: ^App_State) {
	s := &app.instr
	if !app.color_picker.changed && s.note.len==0 { s.editing_color = false; return }
	label := ui_text_input_str(&s.note)
	if _,ok := instr_color(label); !ok || app.color_picker.invalid {
		app_set_status(app,"Enter a valid channel value, #RRGGBB or Auto")
		return
	}
	if s.color_action == .Property {
		app_push_command(app,property_command(app,label))
	} else { app_push_command(app,Cmd_Instr{action=s.color_action,id=s.color_id,text=strings.clone(label,context.temp_allocator)}) }
	s.editing_color = false
}

color_key :: proc(app: ^App_State,key: UI_Key_Event) {
	p := &app.color_picker
	if key.vk == VK_ESCAPE { app.instr.editing_color = false; return }
	if key.vk == VK_RETURN || key.vk == VK_TAB { color_commit(app); return }
	if p.field == 6 {
		if _,changed := ui_text_input_handle_key(&app.instr.note,key); changed {
			rgb,ok := instr_color(ui_text_input_str(&app.instr.note))
			p.changed,p.invalid = true,!ok
			if ok { color_from_rgb(p,rgb) }
		}
		return
	}
	if _,changed := ui_text_input_handle_key(&p.number,key); !changed { return }
	p.invalid = true
	if p.number.len == 0 || p.number.len > 3 { return }
	n := u32(0)
	for ch in ui_text_input_str(&p.number) {
		if ch < '0' || ch > '9' { return }
		n = n*10+u32(ch-'0')
	}
	limits := [?]u32{360,100,100,255,255,255}
	if n > limits[p.field] { return }
	switch p.field {
	case 0: p.h = f32(n)
	case 1: p.s = f32(n)/100
	case 2: p.v = f32(n)/100
	case:
		shift := u32(5-p.field)*8
		rgb := color_rgb(p.h,p.s,p.v)
		color_from_rgb(p,(rgb &~ (255<<shift)) | n<<shift)
	}
	color_preview(app)
}

// The pure hue corner points at 120 degrees in triangle-local coordinates.
color_rotation :: proc(h: f32) -> Vec2 {
	angle := (h-120)*(math.PI/180)
	return {math.cos(angle),math.sin(angle)}
}

// Triangle weights are black=1-v, white=v*(1-s), pure hue=v*s.
color_emit_wheel :: proc(ui: ^UI_State,box: ^UI_Box,clip: Rect) {
	p,r := box.wheel,box.rect
	rot := color_rotation(p.h)
	pack :: proc(rgb: u32) -> u32 { return pack_rgba8(u8(rgb>>16),u8(rgb>>8),u8(rgb),255) }
	ui_push_quad(&ui.draw_list,{
		rect={r.x0,r.y0,r.x1,r.y1},clip_rect={clip.x0,clip.y0,clip.x1,clip.y1},
		uv_rect={rot.x,rot.y,1.420282*p.v*(p.s-0.5),1.23*p.v-0.82},
		color=pack(color_rgb(p.h,1,1)),border_color=pack(color_rgb(p.h,p.s,p.v)),flags_border=16,
	})
}

color_wheel :: proc(app: ^App_State,size: f32) {
	ui,p := &app.ui,&app.color_picker
	box := ui_make_box(ui,"###color_wheel",{.Clickable})
	box.pref_size = {ui_px(size),ui_px(size)}
	box.wheel,box.hover_cursor = p,.Hand
	sig := ui_signal_from_box(ui,box)
	r := box.rect
	if !(sig.pressed || sig.dragging || sig.released) || rect_width(r) <= 0 { return }
	pos := (ui.input.mouse_pos-Vec2{r.x0,r.y0})*(2/rect_width(r))-Vec2{1,1}
	if sig.pressed {
		dist2 := pos.x*pos.x+pos.y*pos.y
		if dist2 > 1 { ui.active_key = 0; return }
		p.ring = dist2 >= 0.83*0.83
		// Auto and mixed have no explicit RGB. Start with a visible hue.
		if rgb,_ := instr_color(ui_text_input_str(&app.instr.note)); p.ring && rgb == 0 { p.s,p.v = 1,1 }
		p.field = 6
	}
	if p.ring {
		p.h = math.atan2(pos.x,-pos.y)*(180/math.PI)
		if p.h < 0 { p.h += 360 }
	} else {
		rot := color_rotation(p.h)
		pos = {pos.x*rot.x+pos.y*rot.y,pos.y*rot.x-pos.x*rot.y}
		p.v = clamp((pos.y+0.82)/1.23,f32(0),f32(1))
		if p.v > 0 { p.s = clamp(0.5+pos.x/(1.420282*p.v),f32(0),f32(1)) }
	}
	color_preview(app)
}

COMMON_COLORS :: [2][8]u32{
	{0x000000,0x272B36,0x60646C,0xA0A4AD,0xF7F5EF,0xFFFFFF,0xD9B783,0x865431},
	{0xD24D32,0xF47D20,0xFFD43B,0x329672,0x14B8A6,0x3085B2,0x7855A6,0xE14D90},
}

color_popup :: proc(app: ^App_State) {
	ui,p,s := &app.ui,&app.color_picker,&app.instr
	input := &ui.input
	ui.mouse_over_ui = true
	if input.mouse_right_dn || input.focus_lost { s.editing_color = false; return }
	if p.sampling {
		ui.cursor_kind = .Hand
		if input.mouse_left_dn {
			p.sampling = false
			point: w.POINT
			if !w.GetCursorPos(&point) { return }
			dc := w.GetDC(nil)
			defer w.ReleaseDC(nil,dc)
			c := GetPixel(dc,point.x,point.y)
			if c == 0xffffffff { app_set_status(app,"Cannot sample this pixel"); return }
			color_from_rgb(p,u32(u8(c))<<16 | (c&0xff00) | c>>16)
			p.field = 6
			color_preview(app)
		}
		return
	}

	gap := math.round(ui.font_size*0.35)
	row_h := math.round(ui.font_size*1.75)
	width := min(math.round(ui.font_size*18),input.viewport_w)
	controls_h := 4*gap+(4+len(COMMON_COLORS))*(row_h+gap)
	scope := ""
	if s.color_action==.Property {
		scope = property_breakdown(app,s.property.key)
		if scope!="" { controls_h += row_h+gap }
	}
	size := min(width-4*gap,max(f32(1),input.viewport_h-controls_h))
	height := size+controls_h
	x,y := input.viewport_w-width,(input.viewport_h-height)*0.5
	if p.anchor != nil {
		r := p.anchor.rect
		x,y = r.x1-width,r.y1+gap
		if y+height > input.viewport_h { y = r.y0-height-gap }
	}
	x = clamp(x,f32(0),input.viewport_w-width)
	y = clamp(y,f32(0),max(f32(0),input.viewport_h-height))
	if (input.mouse_left_dn || input.mouse_left_dbl) && !rect_contains({x,y,x+width,y+height},input.mouse_pos) {
		if p.changed && !p.invalid { color_commit(app) } else { s.editing_color = false }
		return
	}
	ui_push_parent(ui,ui.floating_root)
	defer ui_pop_parent(ui)
	panel := ui_popup(ui, "###color_popup")
	panel.fixed_pos,panel.pref_size = {x,y},{ui_px(width),ui_px(height)}
	panel.child_layout_axis,panel.padding,panel.gap = .Y,{2*gap,2*gap},gap
	ui_push_parent(ui,panel)
	defer ui_pop_parent(ui)
	if scope!="" { _ = ui_label(ui,scope,true,1.75) }
	color_wheel(app,size)
	rgb := color_rgb(p.h,p.s,p.v)
	values := [?]int{int(math.round(p.h)),int(math.round(p.s*100)),int(math.round(p.v*100)),int(u8(rgb>>16)),int(u8(rgb>>8)),int(u8(rgb))}
	labels := [?]string{"H ","S ","V ","R ","G ","B ",""}
	for line in 0..<3 {
		row := ui_make_box(ui,"",{})
		row.pref_size,row.gap = {ui_pct(1,1),ui_px(row_h)},gap
		ui_push_parent(ui,row)
		for i in line*3..<min(line*3+3,7) {
			temp: UI_Text_Input
			ti := &s.note
			if i < 6 {
				ti = &p.number
				if i != p.field {
					ui_text_input_set(&temp,fmt.tprintf("%d",values[i]))
					ti = &temp
				}
			}
			field := ui_text_input_box(ui,fmt.tprintf("color_field_%d",i),ti,labels[i],"","",p.field==i,ui_px(row_h))
			field.flags += {.Draw_Background}
			field.bg_color = ui_theme_color(ui,.Property_Field)
			field.pref_size[0] = ui_fill()
			if i == p.field && p.invalid {
				field.flags += {.Draw_Border}
				field.border_px,field.border_color = 1,ui_theme_color(ui,.Danger)
			}
			if (input.mouse_left_dn || input.mouse_left_dbl) && rect_contains(field.rect,input.mouse_pos) && p.field != i {
				if i < 6 { p.number = temp; p.number.cursor,p.number.mark = temp.len,0 }
				if p.invalid && p.field == 6 { color_preview(app) }
				p.field,p.invalid = i,false
			}
		}
		if line == 2 {
			pick := ui_icon_button(ui,"###color_sample",.Eyedropper)
			pick.box.pref_size[1] = ui_px(row_h)
			if pick.clicked { p.sampling = true; app_set_status(app,"Click a pixel to sample its color") }
		}
		ui_pop_parent(ui)
	}
	for colors in COMMON_COLORS {
		row := ui_make_box(ui,"",{})
		row.pref_size,row.gap = {ui_pct(1,1),ui_px(row_h)},gap
		ui_push_parent(ui,row)
		for color in colors {
			sig := ui_button(ui,fmt.tprintf("###swatch_%06X",color))
			chip := sig.box
			chip.pref_size = {ui_fill(),ui_px(row_h)}
			chip.bg_color = pack_rgba8(u8(color>>16),u8(color>>8),u8(color),255)
			chip.hot_bg_color,chip.active_bg_color = 0,0
			chip.flags += {.Draw_Border}
			chip.border_px = sig.hovering ? 2 : 1
			chip.border_color = ui_theme_color(ui,sig.hovering ? .Border_Focused : .Border)
			if sig.clicked {
				ui_text_input_set(&s.note,fmt.tprintf("#%06X",color))
				p.invalid = false
				color_commit(app)
			}
		}
		ui_pop_parent(ui)
	}
	label := "Use material color"
	#partial switch s.color_action {
	case .Property:
		if s.property.key != .Tint && s.property.key != .Rope_Color { return }
		label = s.property.key == .Tint ? "Use original SVG colors" : "Use default #CE8A42"
	case .Engraving: label = "Use default #865431"
	case .Arrow_Color: label = "Use default #269FD6"
	case .Highlight_Color: label = "Auto · contrast for mates"
	case .Rope_Color: label = "Use default #CE8A42"
	}
	reset := ui_list_item(ui,fmt.tprintf("%s###color_auto",label),false)
	reset.box.pref_size[1] = ui_px(row_h)
	if reset.clicked {
		ui_text_input_set(&s.note,"Auto")
		p.invalid = false
		color_commit(app)
	}
}

