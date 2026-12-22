package main

import "core:fmt"
import "core:math"

// Widgets report gestures. Callers own the values, previews and commands.
insp_value :: proc(ui: ^UI_State,key,label,value: string,height: f32 = 1.65,width: f32 = 1,
                   numeric := false,swatch: u32 = 0,menu := false,readonly := false,tint: u32 = 0) -> (UI_Signal,^UI_Box) {
	flags := UI_Box_Flags{.Clip}
	if !readonly { flags += {.Clickable,.Draw_Background,.Draw_Hot_Effects} }
	row := ui_make_box(ui,key,flags)
	row.pref_size = {ui_pct(width,0),ui_em(ui,height,1)}
	row.child_layout_axis,row.gap = .X,6
	if !readonly {
		row.padding.x = math.round(ui.font_size*0.35)
		row.hot_bg_color = ui_theme_color(ui,.Button_Hot)
		row.hover_cursor = numeric ? .Size_WE : .Hand
		row.corner_radius = 2
	}
	ui_push_parent(ui,row)
	name := ui_make_box(ui,fmt.tprintf("%s###%s_k",label,key),{.Draw_Text})
	name.pref_size = {ui_text_dim(0,0.4),ui_pct(1,0)}
	name.text_color = ui_theme_color(ui,.Text_Muted)
	ui_spacer(ui)
	if swatch != 0 {
		well := ui_make_box(ui,"",{})
		well.pref_size = {ui_em(ui,1.1),ui_pct(1,1)}
		well.padding.y = math.round(ui.font_size*(height-1.1)*0.5)
		ui_push_parent(ui,well)
		square := ui_make_box(ui,"",{.Draw_Background,.Draw_Border})
		square.pref_size = {ui_em(ui,1.1),ui_em(ui,1.1)}
		square.bg_color = pack_rgba8(u8(swatch>>16),u8(swatch>>8),u8(swatch),255)
		square.corner_radius = 2
		ui_pop_parent(ui)
	}
	text := ui_make_box(ui,fmt.tprintf("%s###%s_v",value,key),{.Draw_Text,.Clip})
	text.pref_size = {ui_text_dim(0,1),ui_pct(1,0)}
	text.text_color = tint != 0 ? tint : ui_theme_color(ui,.Text)
	if menu { _ = ui_icon_box(ui,"",.Chevron_Down,ui_theme_color(ui,.Text_Muted)) }
	ui_pop_parent(ui)
	if readonly { return {},text }
	return ui_signal_from_box(ui,row),text
}

insp_kv_row :: proc(ui: ^UI_State,key,label,value: string,tint: u32 = 0) {
	_,_ = insp_value(ui,key,label,value,height=1.32,readonly=true,tint=tint)
}

insp_scrub :: proc(ui: ^UI_State,sig: UI_Signal,step: f64,started := false) -> (f64,bool) {
	dx := ui.input.mouse_pos.x-ui.drag_start_pos.x
	return f64(math.round(dx))*step,(sig.dragging || sig.released) && (started || math.abs(dx) >= 3)
}

insp_input :: proc(ui: ^UI_State,key,label: string,input: ^UI_Text_Input,height: f32 = 1.65,width: f32 = 1,unit := "",hint := "") -> Rect {
	box := ui_text_input_box(ui,key,input,fmt.tprintf("%s ",label),hint,unit,true,ui_em(ui,height,1),2)
	box.pref_size[0] = ui_pct(width,0)
	return box.rect
}

insp_checkbox :: proc(ui: ^UI_State,key: string,checked: bool,mixed := false,label := "") -> bool {
	row := ui_make_box(ui,key,{.Clickable,.Draw_Background,.Draw_Hot_Effects,.Clip})
	row.child_layout_axis,row.gap,row.hover_cursor = .X,6,.Hand
	row.hot_bg_color = ui_theme_color(ui,.Button_Hot)
	row.pref_size = {ui_pct(1,0),ui_em(ui,1.65)}
	if label == "" { row.pref_size = {ui_em(ui,1.2,1),ui_pct(1,1)} }
	ui_push_parent(ui,row)
	check := ui_icon_box(ui,"",mixed ? .Minus : checked ? .Check : .None,ui_theme_color(ui,.Text),ui.font_size*1.2,math.round(ui.font_size*0.87))
	check.flags += {.Draw_Background,.Draw_Border}
	check.bg_color = checked || mixed ? ui_theme_color(ui,.Selected) : ui_theme_color(ui,.Button)
	check.border_color,check.border_px = ui_theme_color(ui,.Border),1
	if label != "" { _ = ui_label(ui,label,true,1.65) }
	ui_pop_parent(ui)
	return ui_signal_from_box(ui,row).clicked
}

insp_color_picker :: proc(app: ^App_State,panel: u32,name: string,action: Instr_Action,value: u32,mixed: bool,id := u32(0)) {
	ui,s := &app.ui,&app.instr
	color := mixed ? "Mixed" : value == 0 ? "Auto" : fmt.tprintf("#%06X",value & 0xffffff)
	if s.editing_color && s.color_action == action && s.color_id == id {
		_ = insp_input(ui,fmt.tprintf("color_%d_%s",panel,name),name,&s.note,hint="#RRGGBB or Auto")
		// Publication inks are independent of the application theme.
		inks := [?]string{"865431","272B36","F7F5EF","D24D32","E8A22E","329672","3085B2","7855A6"}
		strip := ui_make_box(ui,fmt.tprintf("###inks_%d",panel),{})
		strip.pref_size = {ui_pct(1,0),ui_em(ui,1.45)}
		strip.child_layout_axis,strip.gap = .X,4
		ui_push_parent(ui,strip)
		for ink,i in inks {
			chip := ui_make_box(ui,fmt.tprintf("###ink_%d_%d",panel,i),{.Clickable,.Draw_Background,.Draw_Border})
			chip.pref_size = {ui_pct(1.0/len(inks),0),ui_em(ui,1.45)}
			sample,_ := instr_color(ink)
			chip.bg_color = pack_rgba8(u8(sample>>16),u8(sample>>8),u8(sample),255)
			chip.corner_radius,chip.hover_cursor = 3,.Hand
			sig := ui_signal_from_box(ui,chip)
			if sig.hovering { chip.border_color = ui_theme_color(ui,.Text) }
			if sig.clicked {
				app_push_command(app,Cmd_Instr{action=action,id=id,text=ink})
				s.editing_color = false
			}
		}
		ui_pop_parent(ui)
		reset := "Use material color"
		#partial switch action {
		case .Engraving: reset = "Use default #865431"
		case .Arrow_Color: reset = "Use default #269FD6"
		case .Highlight_Color: reset = "Auto · contrast for mates"
		case .Rope_Color: reset = "Use default #CE8A42"
		}
		if ui_list_item(ui,fmt.tprintf("%s###reset_color_%d",reset,panel),false).clicked {
			app_push_command(app,Cmd_Instr{action=action,id=id,text="Auto"})
			s.editing_color = false
		}
		return
	}
	sig,_ := insp_value(ui,fmt.tprintf("###appearance_%s_%d",name,panel),name,color,swatch=mixed ? 0 : value)
	if sig.clicked { insp_begin_color(app,action,id,mixed ? "" : color) }
}

insp_begin_color :: proc(app: ^App_State,action: Instr_Action,id: u32,text: string) {
	s := &app.instr
	app.inspector_edit.field = .None
	s.editing_color,s.editing_note,s.material_open = true,false,false
	s.color_action,s.color_id = action,id
	ui_text_input_set(&s.note,text)
	s.note.mark = 0
}

insp_pair :: proc(app: ^App_State, panel_id, id: u32, size: bool) {
	ui := &app.ui
	row := ui_make_box(ui, fmt.tprintf("###pair_%d_%t", panel_id, size), {})
	row.child_layout_axis = .X
	row.pref_size = {ui_pct(1, 0), ui_children_sum(1)}
	row.gap = 4
	ui_push_parent(ui, row)
	insp_field_row(app, panel_id, id, size ? .Sheet_W : .Pos_X, size ? "Width" : "X")
	insp_field_row(app, panel_id, id, size ? .Sheet_H : .Pos_Y, size ? "Height" : "Y")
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
	} else if field == .Detail_Width {
		value = f64(instr_inset(app.instr.objects[item_id]).width)
		val_str = fmt.tprintf("%.2f",value)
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
				if !valid { return }
				if first { value = v; first = false }
				if math.abs(v-value) > 1e-8 { mixed = true; break }
			}
			if !mixed && len(selection.curve_slots) != 0 {
				for frame in selected_path_frames(app) {
					if field != .Pos_X && field != .Pos_Y && field != .Rot_Deg { return }
					v := path_number(frame, field)
					if first { value = v; first = false }
					if math.abs(v-value) > 1e-8 { mixed = true; break }
				}
			}
			number.ready, number.value, number.mixed = true, value, mixed
		}
		value, mixed = number.value, number.mixed
		if field == .Label_Height && app.scaling_text { value *= app.preview.scale }
		val_str = mixed ? "Mixed" : fmt.tprintf("%.2f", value)
	}
	editing := (app.inspector_edit.field == field && app.inspector_edit.item_id == item_id)
	if field == .Label_Text {
		box := ui_make_box(ui,fmt.tprintf("###text_edit_%d",panel_id),{.Clickable,.Clip,.Draw_Background,.Draw_Border,.Draw_Hot_Effects})
		box.pref_size = {ui_pct(width,0),ui_px(12+3*(math.ceil(ui.font.line_height)+2),1)}
		box.bg_color = 0
		box.hot_bg_color = ui_theme_color(ui,.Button_Hot)
		box.hover_cursor = .IBeam
		box.corner_radius = 2
		sig := ui_signal_from_box(ui,box)
		if sig.pressed && !editing {
			app_inspector_begin_edit(app,field,item_id,initial)
			editing = true
		}
		if editing {
			app.inspector_edit.text_rect = box.rect
			box.border_px = 1
			box.border_color = ui_theme_color(ui,.Border_Focused)
			ui_multiline_box(ui,box,&app.inspector_edit.input,sig,true,alignment)
		} else {
			display: UI_Text_Input
			ui_text_input_set(&display,initial)
			ui_multiline_box(ui,box,&display,sig,false,alignment)
		}
		return
	}
	height := field == .Label_Height ? f32(1.95) : f32(1.65)
	ed := &app.inspector_edit
	if editing {
		ed.text_rect = insp_input(ui,fmt.tprintf("insp_ed_%d_%d",panel_id,int(field)),label,&ed.input,height,width)
		return
	}
	key := fmt.tprintf("###insp_r_%d_%d_%d",panel_id,item_id,int(field))
	sig,text := insp_value(ui,key,label,val_str,height,width,numeric)
	delta,scrub := insp_scrub(ui,sig,field == .Rot_Deg || field == .Xray_Intensity || field == .Map_Size ? 1 : field == .Detail_Width ? 0.01 : 0.1)
	if numeric && scrub {
		if field == .Xray_Intensity { delta = clamp(value+delta,0,200)-value }
		if field == .Map_Size { delta = clamp(value+delta,10,500)-value }
		text.label = mixed && field != .Xray_Intensity ? fmt.tprintf("%+.2f",delta) : fmt.tprintf("%.2f",value+delta)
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
