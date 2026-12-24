package main

import "core:math"

// Both studios measure gestures in document millimeters. The result is a
// placement delta. Each document owns its objects and applies it on commit.
Canvas_Gesture :: struct {
	vec_mode_key: u32,
	vec_mode_timer: Timer,
	vec_snap: Vector_Snap,
	vec_axis_lock: Vec_Axis_Lock,
	entry: UI_Text_Input,
	accept, invalid: bool,
	vec_transform_start_mm:  Vec2_f64,
	vec_spacing_start_dist:  f64,
	vec_rot_pivot_mm:        Vec2_f64,
	vec_rot_prev_angle:      f64,
	vec_rot_accum_rad:       f64,
	vec_rot_angle_init:      bool,
}

canvas_gesture_begin :: proc(g: ^Canvas_Gesture,start,pivot: Vec2_f64) {
	g^ = {vec_transform_start_mm=start,vec_rot_pivot_mm=pivot,vec_spacing_start_dist=draw_len(start-pivot)}
	_ = canvas_angle(g,start,true,false)
}

canvas_move :: proc(delta: Vec2_f64,axis: Vec_Axis_Lock,lock: bool) -> Vec2_f64 {
	if axis == .X { return {delta.x,0} }
	if axis == .Y { return {0,delta.y} }
	return lock ? draw_lock_delta(delta) : delta
}

canvas_angle :: proc(g: ^Canvas_Gesture,cur_mm: Vec2_f64,freeze_rot_angle,snap: bool) -> f64 {
	d := cur_mm - g.vec_rot_pivot_mm
	if math.hypot(d.x, d.y) > 1e-3 {
		ang := math.atan2(d.y, d.x)
		if !g.vec_rot_angle_init || freeze_rot_angle {
			g.vec_rot_prev_angle = ang
			g.vec_rot_angle_init = true
		} else {
			step := ang - g.vec_rot_prev_angle
			if step > math.PI  { step -= 2.0 * math.PI }
			if step < -math.PI { step += 2.0 * math.PI }
			g.vec_rot_accum_rad += step
			g.vec_rot_prev_angle = ang
		}
	}
	raw_deg := g.vec_rot_accum_rad * (180.0 / math.PI)
	return snap ? math.round(raw_deg/15)*15 : raw_deg
}

canvas_ratio :: proc(g: ^Canvas_Gesture,cur_mm: Vec2_f64) -> f64 {
	scale := f64(1.0)
	if g.vec_spacing_start_dist > 1.0 {
		cur_dist := math.hypot(cur_mm.x - g.vec_rot_pivot_mm.x, cur_mm.y - g.vec_rot_pivot_mm.y)
		scale = cur_dist / g.vec_spacing_start_dist
	} else {
		scale = max(0.0, 1.0 + (cur_mm.x - g.vec_transform_start_mm.x) / 100.0)
	}
	return scale
}

canvas_align_mode :: proc(d_px: Vec2,center_mode: bool) -> Align_Mode {
	new_mode := Align_Mode.None
	if math.hypot(f64(d_px.x), f64(d_px.y)) >= f64(ALIGN_DEADZONE_PX) {
		if math.abs(d_px.x) >= math.abs(d_px.y) {
			if center_mode {
				new_mode = .Center_V
			} else {
				new_mode = (d_px.x < 0) ? .Left : .Right
			}
		} else {
			if center_mode {
				new_mode = .Center_H
			} else {
				new_mode = (d_px.y < 0) ? .Top : .Bottom
			}
		}
	}
	return new_mode
}

canvas_rotate :: proc(p,pivot: Vec2_f64,angle: f64) -> Vec2_f64 {
	return pivot+rotate_vec2_cw_deg(p-pivot,angle)
}

canvas_dot_step :: proc(zoom: f32) -> f32 {
	step_mm := f32(20)
	z := max(zoom,0.01)
	for step_mm*z < 18 { step_mm *= 2 }
	for step_mm*z > 44 && step_mm > 2.5 { step_mm *= 0.5 }
	return step_mm*z
}

CANVAS_EDIT_ALPHA :: 1.0/3.0
CANVAS_PARTS_ALPHA :: 0.15
CANVAS_TOUCH_PAN_GAIN :: 10.0

canvas_under_pointer :: proc(app: ^App_State,pos: Vec2) -> bool {
	if app.ui.mouse_over_ui { return false }
	if app.studio == .Instructions {
		return app.instr.board.zoom > 0 && rect_contains(app.instr.board.rect,pos)
	}
	return app.ui.has_vector_rect && rect_contains(app.ui.vector_rect,pos)
}

app_canvas_navigation :: proc(app: ^App_State,input: UI_Input,text_editing: bool) {
	instructions := app.studio == .Instructions
	if input.focus_lost { app.vec_panning = false; return }
	if instructions && app.instr.board.zoom > 0 || app.ui.has_vector_rect {
		in_vec := canvas_under_pointer(app,input.mouse_pos)
		if in_vec && !app.eagle.active && input.touch_pan != {} {
			_ = app_execute_command(app, Cmd_Pan_Zoom_Vector{dpan_px = input.touch_pan * CANVAS_TOUCH_PAN_GAIN})
		}
		w_select := !instructions && app.draw.tool == .Off && input.w_held && !text_editing && !app.vec_transform_active && !app.vec_align.active && !app.vec_pattern.active
		if !app.eagle.active && !w_select && in_vec && input.mouse_wheel != 0 && (!app.vec_pattern.active || input.ctrl) {
			_ = app_execute_command(app, Cmd_Pan_Zoom_Vector{wheel_delta = input.mouse_wheel, has_zoom_pos = true, zoom_pos = input.mouse_pos})
		}
		if !app.eagle.active && in_vec && input.mouse_middle_dn { app.vec_panning = true }
		if app.vec_panning {
			app.vec_panning = input.mouse_middle
			if app.vec_panning && input.mouse_delta != {} {
				_ = app_execute_command(app, Cmd_Pan_Zoom_Vector{dpan_px = input.mouse_delta})
			}
		}
	}
}

// The panel tree has resolved capture and the current viewport. Consume
// the pointer once, before emitting either part geometry or artwork.
canvas_drag_started :: proc(delta: Vec2) -> bool {
	return math.abs(delta.x) > 4 || math.abs(delta.y) > 4
}

app_canvas_pointer :: proc(app: ^App_State,input: UI_Input,panel: u32 = 0) {
	instructions := app.studio == .Instructions
	board := &app.instr.board
	if instructions && app.instr.inserting_page { instr_page_pointer(app,input); return }
	if instructions && app.instr.place.preset != .None { artwork_pointer(app,input); return }
	overlay_open := app_is_overlay_modal(app) || app.palette.kind != .None || app.ui.drag_tab.active
	if instructions && (input.focus_lost || overlay_open || app_is_vec_modal(app)) {
		app.vec_lmb_down = false
		if app.ui.box_select.in_vector { app.ui.box_select = {} }
		return
	}
	if right_mouse_gesture(input) { return }
	text_editing := app_is_text_editing(app)
	vec_modal_active := app_is_vec_modal(app)
	// --- 2D Vector Space Selection Controls (LMB = Pick / Box-Select, Ctrl/Shift+LMB = Additive, Ctrl+Box = Deselect) ---
	if !overlay_open && !vec_modal_active {
		vr := instructions ? board.rect : app.ui.vector_rect
		in_vec := rect_contains(vr, input.mouse_pos) && !app.ui.mouse_over_ui

		if instructions && in_vec && input.mouse_left_dn && instr_has_rope(&app.instr) {
			app.instr.rope_nodes,app.instr.rope_edit = false,0
			rope_only(&app.instr,-1)
		}
		nodes := app.draw.tool == .Nodes
		drawing := !instructions && !nodes && app.draw.tool != .Off && app.draw.tool != .Prefix && !text_editing
		if input.focus_lost {
			app.vec_lmb_down = false
			if app.ui.box_select.in_vector { app.ui.box_select = {} }
			if drawing {
				app_push_command(app,Cmd_Draw{action=.Tool,tool=.Nodes})
			}
			return
		}
		if !instructions && app.draw.tool == .Off && in_vec && input.mouse_left_dbl {
			app.vector_space.hovered_item = app_pick_vector_item(&app.vector_space,vr,input.mouse_pos,&app.vector_cache)
		}
		if drawing {
			down := in_vec && input.mouse_left_dn
			start := app.draw.down
			if down {
				start = vector_screen_to_mm(&app.vector_space,vr,input.mouse_pos)
				app_push_command(app,Cmd_Draw{action=.Begin,p=start,constrain=input.shift,free=input.ctrl})
			}
			if app.draw.tool == .Trim && app.draw.mode == 1 && app.draw.pressed && !down &&
			   (input.mouse_left || input.mouse_left_up) {
				p := vector_screen_to_mm(&app.vector_space,vr,input.mouse_pos)
				if app.draw.pending_revision != app.vector_space.revision {
					trim_reset(&app.trim)
					app.draw.pressed = false
				} else if len(app.trim.points)>0 || draw_len(p-start)*f64(app.vector_space.zoom) >= 3 {
					trim_sample(app,start,p)
				}
			}
			if input.mouse_left_up && (down || app.draw.pressed) {
				p := vector_screen_to_mm(&app.vector_space,vr,input.mouse_pos)
				d := p-start
				if draw_len(d)*f64(app.vector_space.zoom) < 3 { d = {} }
				tool := app.draw.tool == .Trim ? Draw_Tool.Trim : .Off
				app_push_command(app,Cmd_Draw{action=.Point,p=start,drag=d,tool=tool,free=input.ctrl,constrain=input.shift})
			}
			app.vec_lmb_down = false
		} else if (!instructions || nodes) && !app.slot_mode && !app.fx.picking && in_vec && input.mouse_left_dbl {
			app.vec_lmb_down = false
			p := vector_screen_to_mm(canvas_space(app),vr,input.mouse_pos)
			if !instructions && !app.draw.parts_only && warp_double_click(app,vr,input.mouse_pos) {
			} else if nodes {
				_ = app_execute_command(app,Cmd_Draw{action=.Connected,index=-1,p=p,additive=input.shift,subtract=input.ctrl})
			} else if it := selected_text(app); it != nil && it.name_str_id != 0 && it.id == app.vector_space.hovered_item {
				app_inspector_begin_edit(app,.Label_Text,it.id,flat_item_name(&app.vector_space,it))
			} else if idx,part := arrange_pick_artwork(app,p); idx >= 0 {
				_ = app_execute_command(app,Cmd_Draw{action=part >= 0 ? .Frame_Source : .Connected,index=idx,additive=input.shift})
			}
		} else if (input.mouse_left_dn || instructions && input.mouse_left_dbl) &&
		          rect_contains(vr,input.mouse_pos-input.mouse_left_travel) && !app.ui.mouse_over_ui {
			press := input
			press.mouse_pos -= input.mouse_left_travel
			if instructions && !nodes {
				app_push_command(app,Cmd_Focus_Panel{panel_id=panel})
				if !board.wrapped && instr_pick_leader(app,press,handles_only=true) { return }
			} else if !instructions && canvas_warp_hit(app,vr,press.mouse_pos) {
				return
			} else if nodes && !app.fx.picking && !app.slot_mode {
				_ = app_execute_command(app,Cmd_Draw{action=.Point,p=vector_screen_to_mm(canvas_space(app),vr,press.mouse_pos),additive=input.shift,subtract=input.ctrl})
			}
			app.vec_lmb_down,app.vec_lmb_pos,app.vec_lmb_double = true,press.mouse_pos,input.mouse_left_dbl
		}
		if app.vec_lmb_down {
			delta := input.mouse_pos - app.vec_lmb_pos
			moved := canvas_drag_started(delta)
			if nodes && moved && !app.ui.box_select.active {
				vs := canvas_space(app)
				start := vector_screen_to_mm(vs,vr,app.vec_lmb_pos)
				drag := app_execute_command(app,Cmd_Draw{action=.Point,p=start,mode=1,additive=input.shift})
				if drag {
					app.vec_lmb_down = false
					app_begin_vector_transform(app,app.vec_lmb_pos)
					app.draw.dragging = app.vec_transform_active
					app_update_vector_transform(app,input.mouse_pos,input.shift,false,free=input.ctrl)
					if input.mouse_left_up { canvas_finish(app,true) }
				}
			}
			if app.vec_lmb_down && (moved || app.ui.box_select.active && app.ui.box_select.in_vector) {
				app.ui.box_select = UI_Box_Select{active = true, in_vector = true, start_pos = app.vec_lmb_pos, end_pos = input.mouse_pos}
			}
			if app.vec_lmb_down && input.mouse_left_up {
				if !instructions && app.fx.picking {
					effect_pick(app,vr,app.vec_lmb_pos,input.mouse_pos,moved,input.ctrl)
					app.ui.box_select = {}
				} else if !instructions && app.slot_mode {
					c := Cmd_Edit_Slots{
						point=vector_screen_to_mm(&app.vector_space,vr,app.vec_lmb_pos),
						end=vector_screen_to_mm(&app.vector_space,vr,input.mouse_pos),
						box=app.ui.box_select.active && app.ui.box_select.in_vector,
						tolerance=4/f64(app.vector_space.zoom),
					}
					if input.ctrl { c.action = .Remove } else if input.shift || c.box { c.action = .Add }
					app_push_command(app,c)
					app.ui.box_select = {}
				} else if app.ui.box_select.active && app.ui.box_select.in_vector {
					_ = app_execute_command(app,Cmd_Box_Select{
						in_vector = true,
						start_pos = app.ui.box_select.start_pos,
						end_pos   = input.mouse_pos,
						additive  = input.shift && (nodes || !input.ctrl),
						deselect  = input.ctrl,
					})
					app.ui.box_select.active = false
				} else if !nodes {
					click := input
					click.mouse_pos = app.vec_lmb_pos
					if instructions {
						click.mouse_left_dbl = app.vec_lmb_double
						_ = instr_pick_canvas(app,click)
					} else {
						vs := &app.vector_space
						vs.hovered_item = app_pick_vector_item(vs,vr,click.mouse_pos,&app.vector_cache)
						if idx,part := arrange_pick_artwork(app,vector_screen_to_mm(vs,vr,click.mouse_pos)); idx >= 0 && part < 0 {
							_ = app_execute_command(app,Cmd_Draw{action=.Select,index=idx,additive=input.ctrl || input.shift})
						} else if vs.hovered_item != FLAT_ITEM_NONE {
							_ = app_execute_command(app,Cmd_Select_Flat{flat_id=vs.hovered_item,additive=input.ctrl || input.shift})
						} else if !input.ctrl && !input.shift {
							_ = app_execute_command(app,Cmd_Clear_Selection{})
						}
					}
				}
				app.vec_lmb_down = false
			}
		}
	}
}

// Return true when an exact move can be committed. Rotation continues from
// the chosen pivot until confirmed, or takes a reference edge in Arrange.
canvas_snap_pick :: proc(s: ^Vector_Snap,g: ^Canvas_Gesture,rot: bool) -> bool {
	switch s.stage {
	case .Off, .Pivot:
	case .Origin:
		s.origin = s.hit
		if rot {
			g.vec_rot_pivot_mm = s.origin
			g.vec_rot_angle_init,g.vec_rot_accum_rad = false,0
			s.stage = .Pivot
		} else { s.stage = .Target }
	case .Reference:
		if s.hit != s.origin { s.reference,s.stage = s.hit,.Target }
	case .Target:
		g.vec_transform_start_mm = s.origin
		return true
	}
	return false
}

// Both documents consume the same input. Only the commit touches the model.
canvas_finish :: proc(app: ^App_State,apply: bool) {
	if apply && app.gesture.invalid { return }
	if app.instr.edit.canvas {
		_ = app_execute_command(app,Cmd_Instr{action=apply ? .Accept_Edit : .Cancel_Edit})
	} else if app.vec_align.active {
		if apply { app_confirm_vector_align(app,true) }
		else { app_cancel_vector_align(app,true) }
	} else if apply { app_confirm_vector_transform(app) }
	else { app_cancel_vector_transform(app) }
	app.gesture = {}
}

canvas_key :: proc(app: ^App_State,ev: UI_Key_Event) -> bool {
	g,e := &app.gesture,&app.instr.edit
	if app.vec_align.active && ev.vk != VK_ESCAPE && ev.vk != VK_SPACE && ev.vk != VK_RETURN { return true }
	switch ev.vk {
	case VK_ESCAPE: canvas_finish(app,false)
	case VK_SPACE,VK_RETURN:
		if ev.vk == VK_SPACE && !e.canvas { return true }
		if g.vec_snap.stage == .Off || g.vec_snap.stage == .Pivot {
			if !e.canvas && g.entry.len == 0 { canvas_finish(app,true) }
			else { g.accept = true }
		}
	case 'F','Q':
		if !e.canvas { return false }
		if ev.ctrl || ev.alt || ev.repeated || g.entry.len > 0 || g.vec_snap.stage != .Off || app.vec_rot_align.active { return true }
		if ev.vk == 'F' && (e.mode == .Rotate || e.turning) { g.vec_rot_accum_rad += math.PI }
		else if e.mode == .Move {
			if ev.vk == 'Q' {
				b := instr_reference(&app.instr)
				g.vec_transform_start_mm,g.vec_axis_lock = (b.min+b.max)*0.5,.None
			} else if !e.map_selected {
				instr_move_pivot(&app.instr)
				e.placement.delta.angle_deg += 180
			}
		}
	case 'C':
		if ev.ctrl || ev.alt || g.entry.len > 0 || g.vec_snap.stage != .Off || e.turning || app.vec_rot_align.active { return true }
		if e.canvas {
			if e.mode != .Move && e.mode != .Rotate { return true }
			instr_edit_restore(&app.instr)
			e.modified,e.turn_base = false,0
		} else {
			if app.vec_transform_mode == .Spacing || app.vec_rot_align.active { return true }
			if app.draw.tool == .Nodes {
				app.draw.preview,app.draw.snapped = {},false
				app.vec_edit_base = {action=.Transform,scale=1}
			}
			app.preview.delta_mm,app.preview.angle_deg = {},0
		}
		g.vec_snap,g.vec_mode_key,g.vec_axis_lock = {stage=.Origin,reset_poses=true},0,.None
	case 'X','V','Y','W':
		if ev.ctrl || ev.alt || ev.repeated || g.vec_snap.stage != .Off { return true }
		if e.canvas ? e.mode == .Rotate || e.turning : app.vec_transform_mode == .Rotate { return true }
		axis := ev.vk == 'X' ? Vec_Axis_Lock.X : Vec_Axis_Lock.Y
		g.vec_axis_lock = g.vec_axis_lock == axis ? .None : axis
		if !e.canvas && (app.spacing_equal || app.spacing_group) { app_prepare_spacing(app) }
	case:
		if ev.char_rune == 0 && ev.vk != VK_BACK && ev.vk != VK_DELETE { return false }
		if g.vec_snap.stage != .Off { return true }
		transform_number_key(&g.entry,ev)
	}
	return true
}

transform_number_key :: proc(entry: ^UI_Text_Input,ev: UI_Key_Event) {
	if ev.char_rune != 0 && entry.len == 0 && (ev.char_rune < '0' || ev.char_rune > '9') {
		switch ev.char_rune {
		case '+','-','.','(','$':
		case: return
		}
	}
	_,_ = ui_text_input_handle_key(entry,ev)
}

canvas_value :: proc(g: ^Canvas_Gesture,base: f64,positive := false) -> f64 {
	g.invalid = false
	if g.entry.len == 0 { return base }
	value,ok := parse_length_mm(ui_text_input_str(&g.entry),base)
	g.invalid = !ok || !(math.abs(value) <= 1e7) || positive && !(value > 0 && value <= 1000)
	return g.invalid ? base : value
}

canvas_translation :: proc(g: ^Canvas_Gesture,mouse: Vec2_f64,lock: bool) -> Vec2_f64 {
	axis := g.vec_axis_lock
	d := canvas_move(mouse-g.vec_transform_start_mm,axis,lock && g.vec_snap.stage == .Off)
	if g.entry.len == 0 { g.invalid = false; return d }
	value := canvas_value(g,axis == .Y ? d.y : d.x)
	return axis == .Y ? Vec2_f64{0,value} : Vec2_f64{value,0}
}

canvas_released :: proc(g: ^Canvas_Gesture,input: UI_Input) -> bool {
	k := g.vec_mode_key
	if k == 0 || k == 'G' && input.g_held || k == 'R' && input.r_held ||
	   k == 'S' && input.s_held || k == 'A' && input.a_held { return false }
	g.vec_mode_key = 0
	return timer_elapsed_ms(g.vec_mode_timer) >= 250
}

canvas_transform_input :: proc(app: ^App_State,input: UI_Input) {
	g,e := &app.gesture,&app.instr.edit
	if input.focus_lost { canvas_finish(app,false); return }
	if right_mouse_gesture(input) { return }
	apply := canvas_released(g,input) || g.accept || input.mouse_left_dn ||
	         !e.canvas && app.draw.dragging && input.mouse_left_up
	// A keyboard confirmation accepts the displayed alignment even if E
	// was released in the same frame.
	if g.accept && e.canvas && e.mode == .Align && e.modified {
		canvas_finish(app,true)
		return
	}
	g.accept = false
	if app.vec_align.active {
		app_update_vector_align(app,input.mouse_pos,input.e_held || input.shift)
		if apply { canvas_finish(app,true) }
		return
	}
	if g.vec_snap.stage != .Off && g.vec_snap.stage != .Pivot {
		if !e.canvas { app_update_snap(app,input); return }
		mouse := canvas_world({app.instr.board.rect.x0,app.instr.board.rect.y0},app.instr.board.pan,app.instr.board.zoom,input.mouse_pos)
		instr_snap(&app.instr,mouse,&g.vec_snap)
		if !input.mouse_left_dn || !g.vec_snap.found || !canvas_snap_pick(&g.vec_snap,g,e.mode == .Rotate) { return }
	}
	if e.canvas {
		instr_canvas_preview(app,input)
		if !e.valid { g.invalid = true }
	} else if !apply && app.vec_transform_mode == .Rotate && input.a_held && !input.ctrl && !input.alt {
		if !app.vec_rot_align.active { app_begin_rot_edge_align(app) }
		app_update_rot_edge_align(app,input.mouse_pos)
	} else if !apply || !app.vec_rot_align.active {
		if app.vec_rot_align.active {
			resume := app.vec_rot_align.resume_gpu
			app_end_rot_edge_align(app)
			app.preview.gpu_active = resume
		}
		navigating := app.vec_panning || (!app.eagle.active && (input.mouse_wheel != 0 || input.touch_pan != {}))
		app_update_vector_transform(app,input.mouse_pos,input.shift || g.vec_snap.stage == .Pivot,navigating,free=input.ctrl)
	}
	if apply { canvas_finish(app,true) }
}

canvas_warp_hit :: proc(app: ^App_State,vr: Rect,mouse: Vec2) -> bool {
	if app.draw.parts_only { return false }
	hit,ok := warp_visual_hit(app,vr,mouse)
	if ok { app_push_command(app,Cmd_Warp{action=hit.action,owner=hit.owner,cols=hit.cols,rows=hit.rows}) }
	return ok
}
