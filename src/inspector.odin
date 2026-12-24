package main

import "core:fmt"
import "core:math"

INSP_ROW :: 1.24

insp_column :: proc(ui: ^UI_State) -> f32 {
	return min(math.round(ui.property_width*0.39),ui.font_size*12)
}

// The caption and its leader share one fixed column. The value owns all
// remaining space, including when it changes from display to text entry.
insp_caption :: proc(ui: ^UI_State,label: string,linked := false) {
	col := ui_make_box(ui,"",{.Clip})
	col.pref_size = {ui_px(insp_column(ui)),ui_pct(1,1)}
	col.padding.x,col.gap = 4,3
	ui_push_parent(ui,col)
	leader := ui_spacer(ui)
	leader.flags += {.Draw_Leader}
	leader.bg_color = ui_theme_color(ui,.Border)
	name := ui_make_box(ui,"",{.Draw_Text,.Clip})
	name.label,name.text_color = label,ui_theme_color(ui,.Property_Label)
	name.pref_size = {ui_text_dim(0,0),ui_pct(1,1)}
	if linked { _ = ui_icon_box(ui,"",.Link,name.text_color,ui.font_size,ui.font_size) }
	ui_pop_parent(ui)
}

insp_row_begin :: proc(ui: ^UI_State,label: string,linked := false) {
	row := ui_make_box(ui,"",{.Clip})
	row.pref_size = {ui_pct(1,0),ui_em(ui,INSP_ROW)}
	row.gap = 3
	ui_push_parent(ui,row)
	if label!="" { insp_caption(ui,label,linked) }
}

insp_header_begin :: proc(ui: ^UI_State,key: string) -> ^UI_Box {
	row := ui_make_box(ui,key,{.Clip,.Draw_Background,.Draw_Hot_Effects})
	row.pref_size = {ui_pct(1,0),ui_em(ui,INSP_ROW)}
	row.bg_color,row.hot_bg_color = ui_theme_color(ui,.Inspector_Header),ui_theme_color(ui,.Button_Active)
	row.padding.x,row.gap = 3,3
	ui_push_parent(ui,row)
	return row
}

insp_header_text :: proc(ui: ^UI_State,key,title,detail: string,enabled := true) -> ^UI_Box {
	text := ui_make_box(ui,key,{.Draw_Text,.Clip})
	text.label = title
	text.pref_size = {ui_pct(1,0),ui_pct(1,1)}
	if !enabled { text.text_color = ui_theme_color(ui,.Text_Muted) }
	if detail!="" {
		badge := ui_badge(ui,fmt.tprintf("%s###%s_count",detail,key),ui_theme_color(ui,.Text_Muted))
		badge.pref_size[1] = ui_pct(1,1)
	}
	return text
}

insp_section :: proc(ui: ^UI_State,key,title: string,detail := "") -> bool {
	row := insp_header_begin(ui,fmt.tprintf("###%s",key))
	row.flags += {.Clickable}
	row.hover_cursor = .Hand
	if ui_signal_from_box(ui,row).clicked { row.collapsed = !row.collapsed }
	_ = ui_icon_box(ui,"",row.collapsed ? .Chevron_Right : .Chevron_Down,ui_theme_color(ui,.Property_Label))
	_ = insp_header_text(ui,fmt.tprintf("###%s_title",key),title,detail)
	ui_pop_parent(ui)
	return !row.collapsed
}

// Give choices a full row if their longest caption would be clipped.
insp_choices_begin :: proc(ui: ^UI_State,label,longest: string,count: int) {
	if ui.property_width-insp_column(ui) >= (ui_measure_text(&ui.font,longest).x+5)*f32(count) {
		insp_row_begin(ui,label)
		return
	}
	_ = ui_label(ui,label,true,INSP_ROW)
	insp_row_begin(ui,"")
}

insp_choice :: proc(ui: ^UI_State,key,label: string,index,count: int,selected: bool) -> bool {
	sig := ui_button(ui,fmt.tprintf("%s###%s_%d",label,key,index),accent=selected)
	b := sig.box
	b.pref_size = {ui_pct(1/f32(count),0),ui_pct(1,1)}
	b.padding,b.corner_radius = {},0
	b.flags += {.Clip}
	b.bg_color = ui_theme_color(ui,selected ? .Button_Active : .Property_Field)
	b.text_color = ui_theme_color(ui,selected ? .Text : .Property_Label)
	return sig.clicked && !selected
}

// Widgets report gestures. Callers own the values, previews and commands.
insp_value :: proc(ui: ^UI_State,key,label,value: string,height: f32 = 1.65,width: f32 = 1,
                   numeric := false,swatch: u32 = 0,menu := false,readonly := false,tint: u32 = 0,split := false,
                   unit := "",pick := false,active := false) -> (UI_Signal,^UI_Box) {
	compact := ui.property_width>0
	flags := UI_Box_Flags{.Clip}
	if !readonly { flags += {.Clickable} }
	row := ui_make_box(ui,key,flags)
	row.pref_size = {ui_pct(width,0),ui_em(ui,compact ? INSP_ROW : height,1)}
	row.gap = compact ? 3 : 6
	row.hover_cursor = numeric ? .Size_WE : .Hand
	sig := ui_signal_from_box(ui,row)
	ui_push_parent(ui,row)
	if compact && width==1 { insp_caption(ui,label) }
	cell := row
	if compact {
		cell = ui_make_box(ui,"",{.Clip})
		cell.pref_size = {ui_pct(1,0),ui_pct(1,1)}
		cell.gap,cell.padding.x = 3,4
		cell.hot_t = row.hot_t
		ui_push_parent(ui,cell)
	}
	if !readonly || compact && width<1 {
		cell.flags += {.Draw_Background,.Draw_Hot_Effects}
		cell.padding.x = math.round(ui.font_size*0.35)
		cell.bg_color = ui_theme_color(ui,active ? .Button_Active : .Property_Field)
		cell.hot_bg_color = ui_theme_color(ui,.Button_Hot)
		cell.corner_radius = compact ? 0 : 2
	}
	if !compact || width<1 {
		name := ui_make_box(ui,fmt.tprintf("%s###%s_k",label,key),{.Draw_Text})
		name.pref_size = {ui_text_dim(0,compact ? 1 : 0.4),ui_pct(1,0)}
		name.text_color = ui_theme_color(ui,.Text_Muted)
	}
	center := compact && (!readonly || width<1)
	if !center { ui_spacer(ui) }
	if swatch != 0 || split {
		well := ui_make_box(ui,"",{})
		well.pref_size = {ui_em(ui,1.1),ui_pct(1,1)}
		well.padding.y = math.round(ui.font_size*((compact ? INSP_ROW : height)-1.1)*0.5)
		ui_push_parent(ui,well)
		square := ui_make_box(ui,"",{.Draw_Background,.Draw_Border})
		square.pref_size = {ui_em(ui,1.1),ui_em(ui,1.1)}
		square.bg_color = pack_rgba8(u8(swatch>>16),u8(swatch>>8),u8(swatch),255)
		square.border_px = 1
		square.corner_radius = 2
		if split {
			square.bg_color = 0xff505050
			ui_push_parent(ui,square)
			half := ui_make_box(ui,"",{.Draw_Background})
			half.pref_size = {ui_pct(0.5,1),ui_pct(1,1)}
			half.bg_color = 0xffdddddd
			ui_pop_parent(ui)
		}
		ui_pop_parent(ui)
	}
	if center && (pick || unit!="") {
		pad := ui_make_box(ui,"",{})
		pad.pref_size[0] = pick ? ui_em(ui,1.15) : ui_px(ui_measure_text(&ui.font,unit).x)
	}
	text := ui_make_box(ui,fmt.tprintf("%s_v",key),{.Draw_Text,.Clip})
	text.label = value
	text.pref_size = {center ? ui_pct(1,0) : ui_text_dim(0,compact ? 0 : 1),ui_pct(1,0)}
	text.text_align_center = center
	text.text_color = tint != 0 ? tint : ui_theme_color(ui,.Text)
	if unit!="" {
		suffix := ui_make_box(ui,"",{.Draw_Text})
		suffix.label,suffix.text_color = unit,ui_theme_color(ui,.Text_Muted)
		suffix.pref_size = {ui_text_dim(),ui_pct(1,1)}
	}
	if menu || pick { _ = ui_icon_box(ui,"",pick ? .Pick : .Chevron_Down,ui_theme_color(ui,.Text_Muted)) }
	if compact { ui_pop_parent(ui) }
	ui_pop_parent(ui)
	return sig,text
}

insp_kv_row :: proc(ui: ^UI_State,key,label,value: string,tint: u32 = 0) {
	_,_ = insp_value(ui,key,label,value,height=1.32,readonly=true,tint=tint)
}

insp_scrub :: proc(ui: ^UI_State,sig: UI_Signal,step: f64,started := false) -> (f64,bool) {
	dx := ui.input.mouse_pos.x-ui.drag_start_pos.x
	return f64(math.round(dx))*step,(sig.dragging || sig.released) && (started || math.abs(dx) >= 3)
}

insp_input :: proc(ui: ^UI_State,key,label: string,input: ^UI_Text_Input,height: f32 = 1.65,width: f32 = 1,unit := "",hint := "") -> Rect {
	compact := ui.property_width>0
	if compact && width==1 { insp_row_begin(ui,label) }
	defer if compact && width==1 { ui_pop_parent(ui) }
	prefix := label == "" || compact && width==1 ? "" : fmt.tprintf("%s ",label)
	box := ui_text_input_box(ui,key,input,prefix,hint,unit,true,ui_em(ui,compact ? INSP_ROW : height,1),compact ? 0 : 2)
	if compact { box.padding.y = 0 }
	box.flags += {.Draw_Background}
	box.bg_color = ui_theme_color(ui,.Property_Field)
	box.pref_size[0] = ui_pct(width,0)
	return box.rect
}

insp_checkbox :: proc(ui: ^UI_State,key: string,checked: bool,mixed := false,label := "",hover: ^bool = nil) -> bool {
	row := ui_make_box(ui,key,{.Clickable,.Draw_Background,.Draw_Hot_Effects,.Clip})
	row.child_layout_axis,row.gap,row.hover_cursor = .X,6,.Hand
	row.hot_bg_color = ui_theme_color(ui,.Button_Hot)
	row.pref_size = {ui_pct(1,0),ui_em(ui,1.65)}
	if label == "" { row.pref_size = {ui_em(ui,1.2,1),ui_pct(1,1)} }
	ui_push_parent(ui,row)
	check := ui_icon_box(ui,"",mixed ? .Minus : checked ? .Check : .None,ui_theme_color(ui,.Text),ui.font_size*1.2,math.round(ui.font_size*0.87))
	check.flags += {.Draw_Background,.Draw_Border}
	check.bg_color = ui_theme_color(ui,checked || mixed ? .Selected : .Property_Field)
	check.border_color,check.border_px = ui_theme_color(ui,.Border),1
	if ui.property_width>0 && label=="" {
		row.padding.y = 2
		check.min_size.x = 0
		check.pref_size[0] = ui_pct(1,0)
		row.pref_size[0] = ui_em(ui,1)
		if checked || mixed {
			check.bg_color,check.text_color = ui_theme_color(ui,.Text),ui_theme_color(ui,.Property_Field)
		}
	}
	if label != "" { _ = ui_label(ui,label,true,1.65) }
	ui_pop_parent(ui)
	sig := ui_signal_from_box(ui,row)
	if hover!=nil { hover^ = sig.hovering }
	return sig.clicked
}

insp_color_picker :: proc(app: ^App_State,panel: u32,name: string,action: Instr_Action,value: u32,mixed: bool,id := u32(0)) {
	ui,s := &app.ui,&app.instr
	color := mixed ? "Mixed" : value == 0 ? "Auto" : fmt.tprintf("#%06X",value & 0xffffff)
	sig,_ := insp_value(ui,fmt.tprintf("###appearance_%s_%d",name,panel),name,color,swatch=value,split=mixed)
	if action == .Property && sig.hovering { s.property.hover = Property_Key(id) }
	if sig.clicked {
		if action == .Property { s.property = {key=Property_Key(id),stamp=property_stamp(app)} }
		insp_begin_color(app,action,id,mixed ? "" : color)
	}
	if s.editing_color && s.color_action == action && s.color_id == id {
		app.color_picker.anchor = sig.box
	}
}

insp_begin_color :: proc(app: ^App_State,action: Instr_Action,id: u32,text: string) {
	s := &app.instr
	app.inspector_edit.field = .None
	s.editing_color,s.editing_note,s.material_open = true,false,false
	s.color_action,s.color_id = action,id
	app.color_picker = Color_Picker{field=6}
	rgb,_ := instr_color(text)
	color_from_rgb(&app.color_picker,rgb)
	ui_text_input_set(&s.note,text)
	s.note.mark = 0
}

insp_part :: proc(app: ^App_State,panel: u32,it: ^Flat_Item,s: ^Arrange_Selection,refresh: bool) {
	ui,vs := &app.ui,&app.vector_space
	size := flat_item_local_size_mm(vs,it)
	if refresh {
		s.instances = it.instances
		for i in s.item_slots {
			other := &vs.items[i]
			s.mixed_host = s.mixed_host || other.host_sheet_id!=it.host_sheet_id
			s.mixed_side = s.mixed_side || other.flipped_side!=it.flipped_side
			s.mixed_size = s.mixed_size || other.proj_id!=it.proj_id && flat_item_local_size_mm(vs,other)!=size
		}
		pp := &vs.proj_pool
		if slot := proj_pool_slot(pp,it.proj_id); s.same_group && slot>=0 {
			for loop in pp.loops[pp.loop_start[slot]:][:pp.loop_count[slot]] {
				if Proj_Layer(loop.layer)==.Score { s.scores += 1 }
				if Proj_Layer(loop.layer)==.Engrave { s.engraves += 1 }
			}
		}
	}
	if insp_section(ui,fmt.tprintf("insp_pt_h_%d",panel),"Part information",fmt.tprintf("%d selected",s.sel_cnt)) {
		host := "Off-sheet"
		if s.mixed_host { host = "Mixed" }
		else if it.host_sheet_id!=FLAT_ITEM_NONE {
			if idx := vector_space_find_by_id(vs,it.host_sheet_id); idx>=0 {
				host = fmt.tprintf("Sheet %s",flat_item_computed_id(&vs.items[idx]))
			}
		}
		insp_kv_row(ui,fmt.tprintf("###insp_ph_%d",panel),"Host",host)
		layers := s.same_group ? fmt.tprintf("Cut · Engrave %d · Score %d",s.engraves,s.scores) : "By part"
		insp_kv_row(ui,fmt.tprintf("###insp_pl_%d",panel),"Layers",layers)
		if s.same_group && s.instances>1 {
			insp_kv_row(ui,fmt.tprintf("###insp_pins_%d",panel),"Instances",fmt.tprintf("%d copies",s.instances))
		}
		if s.same_group && it.qty>1 {
			insp_kv_row(ui,fmt.tprintf("###insp_qty_%d",panel),"Quantity",fmt.tprintf("%d",it.qty))
		}
	}
	if s.sel_cnt==1 && it.overhang_warn {
		row := ui_make_box(ui,fmt.tprintf("###insp_ovr_%d",panel),{.Clip})
		row.pref_size = {ui_pct(1,0),ui_em(ui,INSP_ROW)}
		ui_push_parent(ui,row)
		color := ui_theme_color(ui,.Warning)
		_ = ui_icon_box(ui,"",.Warning,color)
		warning := ui_label(ui,fmt.tprintf("Overhang outside sheet###insp_ov_%d",panel),false,INSP_ROW)
		warning.text_color = color
		ui_pop_parent(ui)
	}
	if !insp_section(ui,fmt.tprintf("insp_tr_h_%d",panel),"Transform","mm") { return }
	if .Flippable in s.all_capabilities {
		can_pick := app_get_snapshot(app)!=nil && !it.missing && !it.stale && !it.detached
		side := s.mixed_side ? "Mixed" : it.flipped_side ? "Back" : "Front"
		sig,_ := insp_value(ui,fmt.tprintf("###insp_pi_%d",panel),"Side",side,pick=can_pick,readonly=!can_pick,active=app.flat_face_select_active)
		if sig.clicked && !app.flat_face_select_active { app_push_command(app,Cmd_Begin_Flat_Face_Select{}) }
	}
	if .Movable in s.all_capabilities {
		insp_pair(app,panel,it.id,false)
		insp_field_row(app,panel,it.id,.Rot_Deg,"Rotation")
	}
	// Projected dimensions are measured from the component, never resized per copy.
	insp_row_begin(ui,"Size",s.same_group && s.instances>1)
	for axis,i in ([2]string{"W","H"}) {
		value := s.mixed_size ? "Mixed" : fmt.tprintf("%.1f",size[i])
		_,_ = insp_value(ui,fmt.tprintf("###insp_dim_%d_%d",panel,i),axis,value,width=0.5,readonly=true)
	}
	ui_pop_parent(ui)
}

insp_pair :: proc(app: ^App_State, panel_id, id: u32, size: bool) {
	ui := &app.ui
	insp_row_begin(ui,size ? "Size" : "Position")
	insp_field_row(app, panel_id, id, size ? .Sheet_W : .Pos_X, size ? "W" : "X")
	insp_field_row(app, panel_id, id, size ? .Sheet_H : .Pos_Y, size ? "H" : "Y")
	ui_pop_parent(ui)
}

insp_field_row :: proc(app: ^App_State, panel_id: u32, item_id: u32, field: Inspector_Field, label: string, initial := "", alignment: f32 = 0, mixed_value := false) {
	ui := &app.ui
	pair := field == .Pos_X || field == .Pos_Y || field == .Sheet_W || field == .Sheet_H
	width := pair ? f32(0.5) : f32(1)
	numeric := inspector_numeric(field)
	val_str := initial
	value: f64
	mixed := mixed_value
	if field == .Map_Size {
		value = f64(app.instr.map_percent)
		val_str = fmt.tprintf("%.2f",value)
	} else if field == .Xray_Intensity {
		value = xray_intensity(app.instr.details[item_id])
		val_str = mixed ? "Mixed" : fmt.tprintf("%.2f",value)
	} else if field == .Arrow_Width {
		value = instr_arrow(app.instr.objects[item_id]).width
		val_str = fmt.tprintf("%.2f",value)
	} else if field == .Rope_Diameter || field == .Rope_Start || field == .Rope_End {
		value = rope_property(app.instr.details[item_id-1],field)
		val_str = fmt.tprintf("%.2f",value)
	} else if numeric {
		number := &app.selection.numbers[field]
		if !number.ready {
			first := true
			selection := &app.selection
			for idx in selection.item_slots {
				it := &app.vector_space.items[idx]
				v, valid := inspector_number(it, field)
				if !valid { continue }
				if first { value = v; first = false }
				if math.abs(v-value) > 1e-8 { mixed = true; break }
			}
			if !mixed && len(selection.curve_slots) != 0 && (field == .Pos_X || field == .Pos_Y || field == .Rot_Deg) {
				for frame in selected_path_frames(app) {
					v := path_number(frame, field)
					if first { value = v; first = false }
					if math.abs(v-value) > 1e-8 { mixed = true; break }
				}
			}
			if first { return }
			number.ready, number.value, number.mixed = true, value, mixed
		}
		value, mixed = number.value, number.mixed
		if field == .Label_Height && app.scaling_text { value *= app.preview.scale }
		val_str = mixed ? "Mixed" : fmt.tprintf("%.2f", value)
	}
	editing := (app.inspector_edit.field == field && app.inspector_edit.item_id == item_id)
	if field == .Label_Text {
		insp_multiline(app,fmt.tprintf("###text_edit_%d",panel_id),field,item_id,initial,editing,false,alignment,width)
		return
	}
	height := field == .Label_Height ? f32(1.95) : f32(1.65)
	ed := &app.inspector_edit
	if editing {
		ed.text_rect = insp_input(ui,fmt.tprintf("insp_ed_%d_%d",panel_id,int(field)),label,&ed.input,height,width)
		return
	}
	key := fmt.tprintf("###insp_r_%d_%d_%d",panel_id,item_id,int(field))
	angle := field == .Rot_Deg && ui.property_width>0
	display := angle && !mixed ? fmt.tprintf("%s°",val_str) : val_str
	sig,text := insp_value(ui,key,label,display,height,width,numeric)
	delta,scrub := insp_scrub(ui,sig,field == .Rot_Deg || field == .Xray_Intensity || field == .Map_Size ? 1 : 0.1)
	if numeric && scrub {
		if field == .Xray_Intensity { delta = clamp(value+delta,0,200)-value }
		if field == .Map_Size { delta = clamp(value+delta,10,500)-value }
		text.label = mixed && field != .Xray_Intensity ? fmt.tprintf("%+.2f",delta) : fmt.tprintf("%.2f",value+delta)
		if angle { text.label = fmt.tprintf("%s°",text.label) }
		ed.scrub_field,ed.scrub_delta = field,delta
		if sig.released {
			app_preview_clear(app)
			if insp_instruction_length(field) {
				if cmd := insp_length_command(field,item_id,value+delta); cmd != nil { app_push_command(app,cmd) }
				ed.scrub_field = .None
			} else { app_push_command(app,inspector_scrub_command(ed)) }
		}
	} else if sig.clicked { app_inspector_begin_edit(app,field,item_id,field == .Xray_Intensity && mixed ? "" : val_str) }
}

inspector_font_button :: proc(app: ^App_State,panel_id,item_id: u32,family: string) {
	ui := &app.ui
	open := app.font_menu_item == item_id
	compact := ui.property_width>0
	if compact { insp_row_begin(ui,"Font") }
	defer if compact { ui_pop_parent(ui) }
	picker := ui_button(ui,fmt.tprintf("%s###font_%d",family,panel_id),0,open)
	picker.box.pref_size = {ui_pct(1,0),ui_em(ui,compact ? INSP_ROW : 1.95)}
	picker.box.flags += {.Clip}
	picker.box.text_align_center = compact
	if compact { picker.box.corner_radius = 0 }
	if !open { picker.box.bg_color = ui_theme_color(ui,.Property_Field) }
	ui_push_parent(ui,picker.box)
	ui_spacer(ui)
	_ = ui_icon_box(ui,fmt.tprintf("###font_chevron_%d",panel_id),.Chevron_Down,ui_theme_color(ui,.Text_Muted))
	ui_pop_parent(ui)
	if open { app.font_catalog.anchor = picker.box }
	if item_id == PROPERTY_FONT && picker.hovering { app.instr.property.hover = .Font }
	if picker.clicked {
		if cmd := app_inspector_command(app); cmd != nil { app_push_command(app,cmd) }
		app.inspector_edit.field = .None
		app_push_command(app,Cmd_Open_Font_Menu{artwork=item_id==PROPERTY_FONT})
	}
}

// Label and artwork inspectors share the same controls and mixed-state rules.
inspector_text_format :: proc(app: ^App_State,panel: u32,bold,italic,alignment: Property_Row,artwork: bool) {
	ui := &app.ui
	compact := ui.property_width>0
	if compact { insp_row_begin(ui,"Format") }
	defer if compact { ui_pop_parent(ui) }
	format := ui_make_box(ui,fmt.tprintf("###text_format_%d",panel),{})
	format.pref_size = {ui_pct(1,0),ui_em(ui,compact ? INSP_ROW : 1.95)}
	format.child_layout_axis = .X
	format.gap = compact ? 2 : 4
	ui_push_parent(ui,format)
	defer ui_pop_parent(ui)
	for icon,i in ([5]UI_Icon{.Bold,.Italic,.Align_Left,.Align_Center,.Align_Right}) {
		if i == 2 { ui_spacer(ui) }
		k := i==0 ? Property_Key.Bold : i==1 ? .Italic : .Alignment
		row := i==0 ? bold : i==1 ? italic : alignment
		active := !row.mixed && row.first.n == (i<2 ? 1 : f64(i-2))
		id := i<2 ? fmt.tprintf("###style_%d_%d",panel,i) : fmt.tprintf("###text_align_%d_%d",panel,i-2)
		button := ui_mini_icon_button(ui,id,icon,ui_theme_color(ui,active ? .Text_Accent : .Text))
		button.box.pref_size[0] = ui_em(ui,2.25)
		button.box.icon_size = math.round(ui.font_size*1.12)
		if compact {
			button.box.pref_size[0] = ui_pct(0.18,0)
			button.box.corner_radius = 0
			button.box.icon_size = ui.font_size
			button.box.bg_color = ui_theme_color(ui,.Property_Field)
		}
		if active { button.box.bg_color = ui_theme_color(ui,.Selected) }
		else if row.mixed && i<2 { button.box.bg_color = ui_theme_color(ui,.Button_Hot) }
		if artwork && button.hovering { app.instr.property.hover = k }
		if !button.clicked { continue }
		if artwork {
			app.instr.property = {key=k,stamp=property_stamp(app)}
			value := active ? "off" : "on"
			if i>=2 { value = property_choices(.Alignment)[i-2] }
			app_push_command(app,property_command(app,value))
		} else if i>=2 {
			app_push_command(app,Cmd_Format_Text{mask=TEXT_ALIGN_MASK,value=u8(i-2)<<4})
		} else {
			flag := i==0 ? TEXT_BOLD : TEXT_ITALIC
			app_push_command(app,Cmd_Format_Text{mask=flag,value=active ? 0 : flag})
		}
	}
}

// Count one path per contour root, while the numeric domain continues to
// plan its participating controls from the complete, original path frame.
arrange_union :: proc(app: ^App_State,panel: u32) {
	sel,vs,ui := app_selection(app),&app.vector_space,&app.ui
	s: Property_Summary
	s.total = len(sel.item_slots)
	owner: [Property_Key]u32
	for idx in sel.item_slots {
		it := &vs.items[idx]
		if it.kind != .Group {
			for k in ([3]Property_Key{.Position_X,.Position_Y,.Rotation}) {
				property_offer(&s,k,{})
				owner[k] = it.id
			}
		}
		#partial switch it.kind {
		case .Sheet:
			property_offer(&s,.Sheet_Width,{})
			property_offer(&s,.Sheet_Height,{})
			owner[.Sheet_Width] = it.id
		case .Part:
			property_offer(&s,.Part_Host,{n=f64(it.host_sheet_id)})
			property_offer(&s,.Part_Side,{n=it.flipped_side ? 1 : 0})
		case .Label:
			if .Editable_Text not_in item_capabilities(it) { continue }
			name := flat_item_name(vs,it)
			if name != "" { property_offer(&s,.Label_Content,{text=name}); owner[.Label_Content] = it.id }
			property_offer(&s,.Label_Parent,{n=f64(it.parent_id)})
			property_offer(&s,.Anchor,{n=it.label_anchor == .Free ? 0 : 1})
			fonts := TEXT_FONTS
			family := flat_item_token(vs,it)
			if family == "" { family = fonts[it.text_style&TEXT_FONT_MASK] }
			property_offer(&s,.Font,{text=family})
			property_offer(&s,.Text_Height,{n=it.text_height_mm})
			property_offer(&s,.Bold,{n=it.text_style&TEXT_BOLD != 0 ? 1 : 0})
			property_offer(&s,.Italic,{n=it.text_style&TEXT_ITALIC != 0 ? 1 : 0})
			property_offer(&s,.Alignment,{n=2*text_alignment(it.text_style)})
			owner[.Text_Height] = it.id
		}
	}
	if len(sel.curve_slots)>0 {
		contour_table_sync(vs)
		seen := make(map[int]bool,context.temp_allocator)
		for i in sel.curve_slots {
			root := vs.contours.path_ids[i]
			if seen[root] { continue }
			seen[root] = true
			s.total += 1
			for k in ([3]Property_Key{.Position_X,.Position_Y,.Rotation}) {
				if s.rows[k].count==0 { owner[k] = vs.curves[i].id }
				property_offer(&s,k,{})
			}
		}
	}
	property_sort(&s)
	last := 0
	expanded := true
	for k in s.keys[:s.count] {
		r := s.rows[k]
		if r.count!=last && s.total>1 {
			expanded = insp_section(ui,fmt.tprintf("arrange_scope_%d_%d",panel,r.count),fmt.tprintf("%d of %d",r.count,s.total))
		}
		last = r.count
		if !expanded { continue }
		val := r.first
		label_id := owner[.Text_Height]
		#partial switch k {
		case .Position_X: insp_pair(app,panel,owner[k],false)
		case .Rotation: insp_field_row(app,panel,owner[k],.Rot_Deg,"Rotation")
		case .Sheet_Width: insp_pair(app,panel,owner[k],true)
		case .Part_Side: insp_kv_row(ui,"###side","Side",r.mixed ? "Mixed" : val.n==1 ? "Back" : "Front")
		case .Part_Host: insp_kv_row(ui,"###host","Host",r.mixed ? "Mixed" : u32(val.n)==FLAT_ITEM_NONE ? "None" : fmt.tprintf("#%d",u32(val.n)))
		case .Text_Height: insp_field_row(app,panel,label_id,.Label_Height,"Height (mm)")
		case .Label_Content:
			if r.mixed { _ = ui_label(ui,"Text · Mixed",true) }
			insp_field_row(app,panel,owner[k],.Label_Text,"Text",r.mixed ? "" : val.text)
		case .Label_Parent:
			insp_field_row(app,panel,label_id,.Label_Parent,"Parent",r.mixed ? "Mixed" : u32(val.n)==FLAT_ITEM_NONE ? "None" : fmt.tprintf("%d",u32(val.n)))
		case .Anchor:
			sig,_ := insp_value(ui,"###label_anchor","Anchor",r.mixed ? "Mixed" : val.n==1 ? "Bottom right" : "Free")
			if sig.clicked { app_push_command(app,Cmd_Set_Label_Anchor{item_id=FLAT_ITEM_NONE,anchor=r.mixed || val.n==0 ? .Bottom_Right : .Free}) }
		case .Font: inspector_font_button(app,panel,vs.selected_item,r.mixed ? "Mixed" : val.text)
		case .Bold: inspector_text_format(app,panel,r,s.rows[.Italic],s.rows[.Alignment],false)
		}
	}
}

insp_multiline :: proc(app: ^App_State,key: string,field: Inspector_Field,item_id: u32,initial: string,active,mixed: bool,alignment,width: f32) {
	ui := &app.ui
	editing := active
	box := ui_make_box(ui,key,{.Clickable,.Clip,.Draw_Background,.Draw_Border,.Draw_Hot_Effects})
	box.pref_size = {ui_pct(width,0),ui_px(12+3*(math.ceil(ui.font.line_height)+2),1)}
	box.bg_color = ui_theme_color(ui,.Property_Field)
	box.hover_cursor = .IBeam
	box.corner_radius = ui.property_width>0 ? 0 : 2
	sig := ui_signal_from_box(ui,box)
	if sig.hovering && field==.Entity_Property { app.instr.property.hover = Property_Key(item_id) }
	if sig.pressed && !editing {
		if field == .Entity_Property {
			app.instr.property = {key=Property_Key(item_id),stamp=property_stamp(app)}
			app.inspector_edit.field,app.inspector_edit.item_id,app.inspector_edit.arrange_stamp = field,item_id,0
			ui_text_input_set(&app.inspector_edit.input,mixed ? "" : initial)
			app.inspector_edit.input.multiline = true
		} else { app_inspector_begin_edit(app,field,item_id,initial) }
		editing = true
	}
	if editing {
		app.inspector_edit.text_rect = box.rect
		box.border_px = 1
		box.border_color = ui_theme_color(ui,.Border_Focused)
		ui_multiline_box(ui,box,&app.inspector_edit.input,sig,true,alignment)
	} else {
		box.hot_bg_color = ui_theme_color(ui,.Button_Hot)
		display: UI_Text_Input
		ui_text_input_set(&display,initial)
		ui_multiline_box(ui,box,&display,sig,false,alignment)
	}
}

arrange_edit_stamp :: proc(app: ^App_State) -> u64 {
	h := app_selection(app).signature
	if app.undo_cursor>=0 { h = property_mix(h,app.undo_stack[app.undo_cursor].gen) }
	return h|1
}

arrange_edit_current :: proc(app: ^App_State,stamp: u64) -> bool {
	return stamp==0 || app.studio==.Arrange && arrange_edit_stamp(app)==stamp
}
