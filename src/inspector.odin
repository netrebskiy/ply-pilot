package main

import "core:fmt"
import "core:math"

// Widgets report gestures. Callers own the values, previews and commands.
insp_value :: proc(ui: ^UI_State,key,label,value: string,height: f32 = 1.65,width: f32 = 1,
                   numeric := false,swatch: u32 = 0,menu := false,readonly := false,tint: u32 = 0,split := false) -> (UI_Signal,^UI_Box) {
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
	if swatch != 0 || split {
		well := ui_make_box(ui,"",{})
		well.pref_size = {ui_em(ui,1.1),ui_pct(1,1)}
		well.padding.y = math.round(ui.font_size*(height-1.1)*0.5)
		ui_push_parent(ui,well)
		square := ui_make_box(ui,"",{.Draw_Background,.Draw_Border})
		square.pref_size = {ui_em(ui,1.1),ui_em(ui,1.1)}
		square.bg_color = pack_rgba8(u8(swatch>>16),u8(swatch>>8),u8(swatch),255)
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

insp_checkbox :: proc(ui: ^UI_State,key: string,checked: bool,mixed := false,label := "",hover: ^bool = nil) -> bool {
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
	sig,text := insp_value(ui,key,label,val_str,height,width,numeric)
	delta,scrub := insp_scrub(ui,sig,field == .Rot_Deg || field == .Xray_Intensity || field == .Map_Size ? 1 : 0.1)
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

inspector_font_button :: proc(app: ^App_State,panel_id,item_id: u32,family: string) {
	ui := &app.ui
	open := app.font_menu_item == item_id
	picker := ui_button(ui,fmt.tprintf("%s###font_%d",family,panel_id),0,open)
	picker.box.pref_size = {ui_pct(1,0),ui_em(ui,1.95)}
	picker.box.flags += {.Clip}
	picker.box.text_align_center = false
	picker.box.bg_color = open ? ui_theme_color(ui,.Selected) : 0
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
	format := ui_make_box(ui,fmt.tprintf("###text_format_%d",panel),{})
	format.pref_size = {ui_pct(1,0),ui_em(ui,1.95)}
	format.child_layout_axis = .X
	format.gap = 4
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
	for k in s.keys[:s.count] {
		r := s.rows[k]
		if r.count!=last && s.total>1 {
			ui_section_header(ui,fmt.tprintf("arrange_scope_%d",r.count),fmt.tprintf("%d of %d",r.count,s.total),"")
		}
		last = r.count
		val := r.first
		label_id := owner[.Text_Height]
		#partial switch k {
		case .Position_X: insp_pair(app,panel,owner[k],false)
		case .Rotation: insp_field_row(app,panel,owner[k],.Rot_Deg,"Rotation (deg)")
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
	box.bg_color = 0
	box.hot_bg_color = ui_theme_color(ui,.Button_Hot)
	box.hover_cursor = .IBeam
	box.corner_radius = 2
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
