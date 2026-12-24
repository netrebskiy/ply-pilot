package main

import "core:fmt"

// The three prefix menus use the same bindings for dispatch and display.
Shortcut :: struct { key, action: string }
MOVE_SHORTCUT :: Shortcut{"G","Move"}
ROTATE_SHORTCUT :: Shortcut{"R","Rotate"}
ALIGN_SHORTCUT :: Shortcut{"A","Align"}
SPACING_SHORTCUT :: Shortcut{"S","Spacing"}
PATTERN_SHORTCUT :: Shortcut{"T","Pattern"}

DRAW_KEYS := [?]struct { hint: Shortcut, tool: Draw_Tool }{
	{{"W","Line"},.Line}, {{"G","Rectangle"},.Rectangle}, {{"E","Pen"},.Pen},
	{{"C","Circle"},.Circle}, {{"A","Arc"},.Arc}, {{"V","Nodes"},.Nodes},
	{{"T","Trim"},.Trim}, {{"X","Extend"},.Extend}, {{"S","Offset"},.Offset},
	{{"R","Mirror"},.Mirror}, {{"F","Profile"},.Profile}, {{"B","Text"},.Text},
}
VISUAL_KEYS := [?]struct { hint: Shortcut, cmd: Command }{
	{{"E","Isolate"},Cmd_Isolate_Selection{}}, {{"A","Show all"},Cmd_Show_All{}},
	{{"F","Unlaid"},Cmd_Isolate_Unlaid{}}, {{"D","Laid"},Cmd_Isolate_Laid{}},
	{{"S","Markings"},Cmd_Toggle_Markings{}},
}
Auto_Key :: struct { hint: Shortcut, filter: Auto_Select }
AUTO_KEYS := [?]Auto_Key{
	{{"C","Components"},.Components}, {{"S","Sheets"},.Sheets}, {{"T","Text"},.Text},
	{{"V","Nodes"},.Nodes}, {{"A","Everything"},.Everything}, {{"E","Same type"},.Same_Type},
}

canvas_auto_keys :: proc(app: ^App_State) -> []Auto_Key {
	// The instruction artwork projection contains only curves.
	return app.studio == .Instructions ? AUTO_KEYS[3:] : AUTO_KEYS[:]
}

// Shortcuts are ordered by priority. Only live values need formatting.
Shortcut_Bar :: struct {
	title: string,
	items: [20]Shortcut,
	count: int,
}

hints :: proc(h: ^Shortcut_Bar, items: ..Shortcut) {
	for item in items {
		h.items[h.count] = item
		h.count += 1
	}
}

align_hints :: proc(h: ^Shortcut_Bar,mode: Align_Mode) {
	h.title = fmt.tprintf("Align  %s",align_mode_label(mode))
	hints(h,{"Move mouse","Choose side"},{"E","Center"},{"Enter","Apply"},{"Esc","Cancel"})
}

transform_hints :: proc(app: ^App_State, h: ^Shortcut_Bar) {
	mode,preview := app.vec_transform_mode,app.preview
	e := &app.instr.edit
	if e.canvas {
		preview = e.placement.delta
		preview.delta_mm = e.offset
		if e.turning || e.mode == .Rotate { mode = .Rotate }
		else if e.mode == .Move { mode = .Move }
		else { mode = .Spacing }
	}
	rot := mode == .Rotate
	switch app.vec_snap.stage {
	case .Origin:
		h.title = "Snap origin"
		hints(h,{"LMB","Vertex or midpoint"},{"Esc","Cancel"})
		return
	case .Pivot:
		h.title = fmt.tprintf("Pivot  %.1f deg",preview.angle_deg)
		if !e.canvas { hints(h,{"A","Pick reference"}) }
		hints(h,{"LMB","Apply"},{"Esc","Cancel"})
		return
	case .Reference:
		h.title = "Reference"
		hints(h,{"LMB","Pick direction"},{"Esc","Cancel"})
		return
	case .Target:
		h.title = "Target"
		hints(h,{"LMB",rot ? "Point, edge or tangent" : "Destination vertex or midpoint"},{"Esc","Cancel"})
		return
	case .Off:
	}
	axis := app.vec_axis_lock == .X ? " X" : app.vec_axis_lock == .Y ? " Y" : ""
	hints(h,{app.draw.dragging ? "Release" : "LMB/Enter","Apply"},{"Esc","Cancel"})
	switch mode {
	case .Move:
		h.title = fmt.tprintf("Move%s  %.2f, %.2f mm",axis,preview.delta_mm.x,preview.delta_mm.y)
		hints(h,{"X/V","Axis"},{"C","Snap"},{"Q","Midpoint"})
		if !e.map_selected { hints(h,{"Hold R","Rotate"},{"F","Flip"},{"Hold A","Align edge"}) }
		if e.canvas {
			hints(h,{"Shift","Lock direction"})
			if !instr_copying(e) { hints(h,{"Hold D","Reorder steps"}) }
		} else { hints(h,{"Ctrl","Free"}) }
	case .Rotate:
		if app.vec_rot_align.active {
			h.title = "Align edge"
			hints(h,{"Release A","Resume rotation"})
			return
		}
		free := app.ui.input.shift != (app.draw.tool == .Nodes)
		h.title = fmt.tprintf("Rotate  %.1f deg  %s",preview.angle_deg,free ? "Free" : "15 deg steps")
		if !e.turning { hints(h,{"C","Pick pivot"}) }
		hints(h,{"A","Align edge"},{"F","Flip"},{"Shift",free ? "Snap" : "Free"})
	case .Spacing:
		scale := e.canvas ? e.mode == .Scale : app.draw.tool == .Nodes || (selection_current(app) && path_scale_active(app))
		name := app.scaling_text ? "Scale text" : scale ? "Scale" : app.spacing_equal ? "Equal gaps" : "Spacing"
		h.title = fmt.tprintf("%s%s  %.2fx",name,axis,preview.scale)
		if !app.scaling_text {
			hints(h,{"X/V","Axis"})
			if !scale && !e.canvas {
				hints(h,{"E",app.spacing_equal ? "Scale gaps" : "Equal gaps"},{"G",app.spacing_group ? "Ungroup" : "Group"})
			}
		}
	}
}

pattern_hints :: proc(app: ^App_State,h: ^Shortcut_Bar) {
	p := &app.vec_pattern
	count := p.rectangular ? fmt.tprintf("%dx%d",p.count_1,p.count_2) : fmt.tprintf("%d",p.count_1)
	entry := ""
	if p.num_len > 0 || p.num_is_count {
		entry = fmt.tprintf("  [%s%s_]",p.num_is_count ? "*" : "",string(p.num_buf[:p.num_len]))
	}
	h.title = fmt.tprintf("Pattern %s  %s  Axis %d  %.1f mm%s",count,p.distribute_mode ? "Distribute" : "Step",
	                     p.active_axis+1,p.active_axis == 0 ? p.gap_1_mm : p.gap_2_mm,entry)
	hints(h,{"LMB/Enter","Apply"},{"Esc","Cancel"},{"Tab/T",p.rectangular ? "Switch axis" : "Second axis"})
	if p.rectangular { hints(h,{"Shift+Tab","Linear"}) }
	hints(h,{"D",p.distribute_mode ? "Step" : "Distribute"},{"F","Alternate flip"},{"G/V","Count"},{"X","Type count"},{"Wheel","Count"},{"Alt","15 deg steps"},{"Ctrl+Wheel","Zoom"})
	if entry != "" { hints(h,{"Backspace","Erase"}) }
}

instruction_edit_hints :: proc(app: ^App_State,h: ^Shortcut_Bar) {
	e := &app.instr.edit
	defer if e.instances != nil { h.title = fmt.tprintf("Instance-relative · %d parts · %s",len(e.instances),h.title) }
	if e.pick != .None && e.pick != .Locked {
		h.title = e.pick == .Axis ? "Select rotation axis" : e.pick == .Origin ? "Select first point" : "Select second point"
		hints(h,{"LMB",e.pick == .Axis ? "Edge or center" : "Vertex"},{"Esc","Cancel"})
		return
	}
	if e.picking_normal {
		h.title = "Movement normal"
		hints(h,{"LMB","Pick face"},{"Esc","Cancel"})
		return
	}
	if e.awaiting_joint {
		h.title = "Finding joint directions"
		hints(h,{"Esc","Cancel"})
		return
	}
	axis := e.axis == 1 ? "X" : e.axis == 2 ? "Y" : e.axis == 3 ? "Z" : "Free"
	if e.axis == 4 || e.axis == 5 {
		axis = fmt.tprintf("%snormal · %s",e.axis == 5 ? "Reverse " : "",e.individual ? "individual" : "rigid")
	} else if e.face_lock { axis = "Face normal" } else if e.axis == 6 { axis = fmt.tprintf("Joint %d",e.joint+1) }
	if e.local { axis = fmt.tprintf("Local %s",axis) }
	if e.plane { axis = fmt.tprintf("Exclude %s",axis) }
	if e.trackball { axis = "Trackball" }
	value := ui_text_input_str(&e.input)
	if e.canvas {
		if !e.valid { h.title = "Invalid value or direction"; hints(h,{"Esc","Cancel"}); return }
		if e.mode == .Align { align_hints(h,e.placement.align); return }
		transform_hints(app,h)
		return
	}
	if e.dissolving { h.title = "Dissolve knot"; hints(h,{"Enter","Apply"},{"Esc","Cancel"}); return }
	if e.drawing { h.title = "Place rope"; hints(h,{"E","Extend"},{"LMB","Anchor"},{"Esc","Cancel"}); return }
	if !e.valid { value = "Invalid value or direction" }
	else if value == "" && e.mode == .Move { value = fmt.tprintf("%.2f mm",e.preview_mm) }
	h.title = fmt.tprintf("%v  %s  %s",e.mode,axis,value)
	hints(h,{"Space","Apply"},{"Esc","Cancel"})
	if e.rope && app.vec_snap.stage != .Off {
		h.title = app.vec_snap.stage == .Origin ? "Snap from" : app.vec_snap.stage == .Target ? "Snap to" : "Rotate around pivot"
		hints(h,{"LMB","Pick"})
		return
	}
	if e.rope && app.instr.rope_nodes {
		if e.mode == .Move { hints(h,{"C","Snap"},{"Shift","Lock direction"}) }
		if e.mode == .Rotate { hints(h,{"C","Pivot"},{"Shift","15° steps"}) }
		if e.mode == .Align { hints(h,{"E","Center"}) }
	}
	if e.pick == .Locked {
		if value == "" { value = fmt.tprintf("%.2f°",e.preview_mm) }
		h.title = fmt.tprintf("Rotate around axis  %s",value)
		hints(h,{"Enter","Apply"},{"Shift","15° steps"})
		return
	}
	if !e.rope && e.mode == .Rotate { hints(h,{"C","Pick axis"}) }
	if !e.rope && e.mode == .Move {
		if e.instances == nil && !instr_draft(&app.instr) { hints(h,{"G","Instance-relative"}) }
		hints(h,{"C","Point to point"})
	}
	if !e.rope && e.mode == .Move { hints(h,{"F","Cycle normal/joints"},{"Shift+F","Individual"}) }
	if e.input.len == 0 {
		hints(h,{"X/V/Z","Axis"})
		if !e.rope { hints(h,{"Repeat","Local axis"}) }
		if e.mode == .Rotate { hints(h,{"R","Trackball"}) }
		if e.mode == .Move { hints(h,{"D","Face normal"}) }
		if e.mode == .Move || e.mode == .Scale { hints(h,{"Shift+axis","Plane"}) }
	}
	if e.rope && app.instr.rope_nodes && e.axis == 0 && (e.mode == .Move || e.mode == .Rotate || e.mode == .Align) { return }
	hints(h,{"Shift","Snap"})
}

edit_mode_hints :: proc(app: ^App_State,h: ^Shortcut_Bar) {
	h.title = fmt.tprintf("Edit  %s",EDIT_NAMES[clamp(app.draw.mode,1,5)])
	hints(h,{"1","Auto"},{"2","Anchors"},{"3","Handles"},{"4","Segments"},{"5","Paths"})
}

draw_hints :: proc(app: ^App_State,h: ^Shortcut_Bar) {
	s := &app.draw
	h.title = fmt.tprintf("%v  %d",s.tool,s.mode)
	pick := ""
	switch s.tool {
	case .Off: return
	case .Prefix: h.title = "Draw"
	case .Nodes:
		edit_mode_hints(app,h)
		if app.studio != .Instructions { hints(h,{"Q","Draw"}) }
		hints(h,{"Tab","Exit edit"},{"G","Move"},{"R","Rotate"},{"S","Scale"},{"A","Align"},{"X","Delete"})
		return
	case .Line: pick = s.count > 0 ? "End" : s.mode == 2 ? "Center" : "Start"
	case .Pen: pick = s.count > 0 ? "Next anchor" : "First anchor"
	case .Rectangle: pick = s.count == 2 ? "Height" : s.count == 1 ? (s.mode == 3 ? "Edge" : "Opposite corner") : s.mode == 2 ? "Center" : "First corner"
	case .Circle: pick = s.count == 2 ? "Third point" : s.count == 1 ? (s.mode == 1 ? "Radius" : "Second point") : s.mode == 1 ? "Center" : "First point"
	case .Arc:
		steps := s.mode == 1 ? [3]string{"Start","End","Point on arc"} : [3]string{"Center","Start","End"}
		pick = steps[clamp(s.count,0,2)]
	case .Trim:
		pick = s.mode == 1 ? "Trim" : s.mode == 2 ? "Keep segment" : s.mode == 3 ? "Split" : "Healing Trim"
		if s.mode == 1 { hints(h,{"Drag","Lasso Trim"}) }
		hints(h,{"4","Heal"})
	case .Extend: pick = s.mode == 1 ? "Nearest end" : s.mode == 2 ? "Start" : "End"
	case .Offset:
		pick = s.mode == 2 ? "Both sides" : s.mode == 3 ? "Replace path" : "Offset path"
		h.title = fmt.tprintf("Offset  %.2f mm",s.distance_mm)
	case .Mirror: pick = s.mode == 1 ? (s.count == 0 ? "Axis start" : "Axis end") : "Mirror axis"
	case .Contours: pick = "Copy contour"
	case .Profile: pick = "Inside profile"
	case .Text: pick = "Place text"
	}
	if pick != "" { hints(h,{"LMB",pick}) }
	hints(h,{"Esc","Back to nodes"},{"Tab","Exit edit"},{"Q","Draw"})
	if s.tool == .Pen && s.mode != 2 { hints(h,{"Drag","Handle"}) }
	if (s.tool in bit_set[Draw_Tool]{.Line,.Rectangle,.Pen,.Circle,.Arc,.Trim,.Extend,.Mirror,.Offset}) { hints(h,{"1/2/3","Mode"}) }
	if (s.tool in bit_set[Draw_Tool]{.Line,.Rectangle,.Pen,.Circle,.Arc}) { hints(h,{"Shift","Constrain"},{"Ctrl","Free"}) }
}

instruction_hints :: proc(app: ^App_State,h: ^Shortcut_Bar,canvas: bool) {
	s := &app.instr
	if s.place.edit!=0 {
		h.title = s.place.stamp.kind==.Frame ? "Edit box" : "Edit artwork"
		hints(h,{"Drag","Move handle"},{"Tab","Exit edit"},{"Esc",s.place.handle==0 ? "Exit edit" : "Cancel drag"})
		return
	}
	if canvas && s.place.persistent && !app.scratch.open {
		h.title = "Place artwork"
		hints(h,{"Shift+A","Change asset"},{"Ctrl+Z","Undo"},{"Esc","Stop placing"})
		return
	}
	if s.inserting_page {
		h.title = "Insert page"
		hints(h,{"Click","Insert at gap"},{"Esc","Cancel"})
		return
	}
	switch s.prefix {
	case 'D':
		h.title = "Copy objects"
		hints(h,{"S","Selected steps"},{"B","Earlier steps"},{"F","Later steps"},{"V",s.copy_visibility ? "Visibility on" : "Visibility off"},{"Esc","Cancel"})
	case 'H':
		h.title = "Handle type"
		hints(h,{"A","Auto"},{"L","Aligned"},{"F","Free"},{"V","Vector"},{"Esc","Cancel"})
	case 'G':
		h.title = "Select"
		hints(h,{"E","Same type"},{"C","Same component"},{"T","Same thickness"},{"S","Same sheet"},{"V","Invert"},{"A","All visible"},{"Esc","Cancel"})
	case 'V':
		h.title = "Visibility"
		hints(h,{"E","Isolate"},{"A","Show all"},{"D","Hide"},{"S","Show"},{"G","Ghost"})
		if app.studio == .Instructions && !instr_draft(s) && s.active > 0 { hints(h,{"F","Ghost unchanged"}) }
		hints(h,{"R","Reset"},{"Esc","Cancel"})
	case 'C':
		h.title = "Camera"
		if app.studio == .Instructions && !instr_draft(s) { hints(h,{"C","Commit"},{"S","Framing"},{"D","Camera"}) }
		hints(h,{"F","Fit"},{"R","Reset"},{"A","Align face"},{"1","Front"},{"2","Right"},{"3","Top"},{"4","Iso"},{"5","Reverse"},{"Esc","Cancel"})
	case:
		if s.dragging {
			hints(h,{"Release","Place"},{"Esc","Cancel"})
			return
		}
		if !canvas && instr_has_rope(s) { hints(h,{"Shift+D","Duplicate rope"}) }
		if !canvas && instr_has_rope(s) && s.rope_nodes {
			edit_mode_hints(app,h)
			hints(h,{"Tab","Object"},{"G","Move"},{"R","Rotate"},{"S","Scale"},{"A","Align"},{"E","Extend"},{"V","Handles"},{"Ctrl+click","Insert"},{"Ctrl+drag","Depth"},{"X","Delete"},{"Ctrl+X","Dissolve"},{"F","Join"},{"Alt+C","Toggle closed"})
			return
		}
		hints(h,{"G","Move"},{"R","Rotate"},{"A","Align"},{"S","Scale"},{"Shift+S","Spacing"},{"C","Camera"},{"V","Visibility"},{"D","Copy"},{"Shift+G","Select"})
		if !canvas && instr_has_rope(s) { hints(h,{"Tab","Edit spline"}) }
		if canvas { hints(h,{"Shift+A","Asset scratch"},{"Tab","Edit"},{"Shift+1/2/3","Modes"}) }
		if canvas { hints(h,{"X","Delete"},{"Shift+Q","Paginate"},{"Shift+D","Duplicate"}) }
		hints(h,{"Shift+F","Fit"},{"Space","Commands"})
	}
}

// Use the keyboard router's owner, including text controls that override a tool.
// The switch is exhaustive so adding an input owner requires a hint policy.
resolve_shortcuts :: proc(app: ^App_State, h: ^Shortcut_Bar) {
	ui := &app.ui
	node: ^Panel_Node
	kind := View_Kind.Vector_Space
	if panel_is_leaf(app.panels,app.panels.focused) {
		node = &app.panels.nodes[app.panels.focused]
		if node.tab_count > 0 { kind = node.tabs[node.selected_tab].kind }
	}
	h.title,h.count = view_kind_title(kind),0
	switch app_active_modal(app) {
	case .Text_Export_Name:
		h.title = app.exports.field==.fill ? "Configuration name" : "Layer setting"
		hints(h,{"Enter","Save"},{"Esc","Cancel"})
	case .Text_Instr_Note:
		h.title = app.instr.editing_color ? "Color" : "Note"
		hints(h,{"Enter/Tab","Apply"},{"Esc","Cancel"})
	case .Text_Offset_Edit:
		h.title = "Offset"
		hints(h,{app.offset_edit.scrubbing ? "Release" : "Enter","Apply"},{"Esc","Cancel"})
	case .Text_Effect_Field:
		h.title = "Joint feature"
		hints(h,{"Enter","Apply"},{"Esc","Cancel"})
	case .Text_Palette:
		h.title = app.palette.kind==.Scratch ? "Choose asset" : app.palette.kind == .Studio ? "Studio" : app.palette.kind == .Add_Tab ? "Add tab" : "Commands"
		hints(h,{"Up/Down","Navigate"},{"Enter","Choose"},{"Esc","Close"})
		if app.palette.kind == .Add_Tab { hints(h,{"Ctrl+Enter","Split"}) }
	case .Text_Pane_Search:
		if outliner_editing(app) {
			h.title = "Filter column"
			hints(h,{"Tab","Next column"},{"Enter","Finish"},{"Esc","Clear"})
		} else {
			h.title = "Find"
			hints(h,{"Up/Down","Match"},{"Enter","Select"},{"Esc","Close"})
		}
	case .Text_Font_Menu:
		h.title = "Font"
		hints(h,{"Up/Down","Navigate"},{"Enter","Choose"},{"Esc","Close"})
	case .Text_Inspector:
		h.title = "Inspector"
		if app.inspector_edit.input.multiline { hints(h,{"Ctrl+Enter","Apply"},{"Enter","New line"}) }
		else { hints(h,{"Enter","Apply"}) }
		hints(h,{"Esc","Cancel"})
	case .Modal_Instr_Edit: instruction_edit_hints(app,h)
	case .Modal_Flat_Prompt:
		h.title = "Send flat"
		if app.flat_prompt.valid_count > 0 { hints(h,{"Enter","Send valid parts"}) }
		hints(h,{"Esc","Cancel"})
	case .Modal_KB_Insert:
		h.title = fmt.tprintf("Insert %s",view_kind_title(app.kb_insert.view_kind))
		hints(h,{"W/A/S/D","Split"},{"Space/Enter","Add tab"},{"Esc","Cancel"},{"Arrows","Split"},{"H/J/K/L","Split"})
	case .Modal_Slot:
		h.title = app.notch_mode ? "Notches" : app.tab_mode ? "Tabs" : "Slots"
		hints(h,{"LMB","Toggle"},{"Shift","Add"},{"Ctrl","Remove"},{"R","Reset"},{"Esc","Exit"},{"Drag","Box select"},{"Ctrl+Z","Undo"},{"Ctrl+Y","Redo"})
	case .Modal_Effect_Pick:
		h.title = "Joints"
		hints(h,{"LMB","Toggle"},{"Drag","Box select"},{"Ctrl","Remove"},{"Esc","Finish"})
	case .Modal_Drag_Tab:
		h.title = "Dock"
		hints(h,{"Release","Place tab"},{"Esc","Cancel"})
	case .Modal_Transform: transform_hints(app,h)
	case .Modal_Align: align_hints(h,app.vec_align.mode)
	case .Modal_Pattern: pattern_hints(app,h)
	case .Modal_Visual_Chord:
		h.title = "Visibility"
		for &b in VISUAL_KEYS { hints(h,b.hint) }
		hints(h,{"Esc","Cancel"})
	case .Modal_Draw_Chord:
		h.title = "Draw"
		for b in DRAW_KEYS { hints(h,b.hint) }
		hints(h,{"Shift+C","Contours"},{"D","Make Clipped Shape"},{"Esc","Cancel"})
	case .Modal_Auto_Select_Chord:
		h.title = "Select"
		for b in canvas_auto_keys(app) { hints(h,b.hint) }
		hints(h,{"Esc","Cancel"})
	case .None:
		mouse := ui.input.mouse_pos
		in_3d := ui.has_design_rect && rect_contains(ui.design_rect,mouse)
		if app.studio == .Instructions {
			canvas := instr_canvas_active(app,node,mouse)
			if app.instr.highlight_mode!=.Off && !canvas {
				paint := app.instr.highlight_mode==.Paint
				h.title = paint ? "Paint highlights" : "Highlight faces"
				hints(h,{"LMB",paint ? "Paint or add" : "Toggle"},{"Ctrl+LMB","Remove"},{"RMB","Orbit"},{"Ctrl+Z","Undo"},{"Esc","Finish"})
				return
			}
			if canvas { h.title = app.draw.parts_only ? "Canvas layout" : "Canvas" }
			else if in_3d { h.title = app.draw.parts_only ? "Step 3D parts" : "Step 3D" }
			if canvas && app.draw.tool == .Nodes { draw_hints(app,h) } else { instruction_hints(app,h,canvas) }
		} else if app.flat_face_select_active {
			h.title = "Flat face"
			hints(h,{"LMB","Pick face"},{"Enter","Apply"},{"Esc","Cancel"})
		} else if app.w_select.active {
			if app.w_select.radius_mode {
				h.title = fmt.tprintf("Radius  %.1f mm",app.w_select.radius_mm)
				hints(h,{"Wheel","Radius"})
			} else {
				h.title = "Hierarchy"
				hints(h,{"Wheel","Expand or shrink"},{"R","Radius"})
			}
			hints(h,{"Release W","Finish"})
		} else if app.eagle.active {
			h.title = "Overview"
			hints(h,{"Release Z","Return"},{"Esc","Cancel"})
		} else if app.fx.scrub != 0 || app.inspector_edit.scrub_field != .None {
			h.title = "Adjust"
			hints(h,{"Release","Apply"})
			if app.fx.scrub != 0 { hints(h,{"Esc","Cancel"}) }
		} else if ui.box_select.active {
			h.title = "Box select"
			hints(h,{"Release","Select"},{"Shift","Add"},{"Ctrl","Remove"})
		} else if app.draw.tool != .Off {
			draw_hints(app,h)
		} else if in_3d || kind == .Design_Space && !app_vector_pane_active(app,mouse) {
			if app.instr.prefix == 'C' { instruction_hints(app,h,false); return }
			h.title = "3D"
			hints(h,{"C","Camera"},{"RMB","Orbit"},{"MMB","Pan"},{"Wheel","Zoom"},{"F","Send flat"},{"V","Visibility"},{"W","Hierarchy"},{"Shift+F","Frame"},{"Space","Commands"})
		} else if app_vector_pane_active(app,mouse) {
			h.title = app.draw.parts_only ? "Arrange parts" : "Arrange"
			if selection_current(app) && app.selection.sel_cnt > 0 {
				sel := &app.selection
				if .Movable in sel.all_capabilities { hints(h,MOVE_SHORTCUT) }
				if .Rotatable in sel.all_capabilities { hints(h,ROTATE_SHORTCUT) }
				hints(h,{"Tab","Edit"})
				if .Duplicable in sel.all_capabilities { hints(h,{"Shift+D","Duplicate"},PATTERN_SHORTCUT) }
				if sel.can_align { hints(h,ALIGN_SHORTCUT) }
				if selected_text(app) != nil { hints(h,{"S","Scale text"}) }
				else if path_scale_active(app) { hints(h,{"S","Scale"}) }
				else if can_space(sel) { hints(h,SPACING_SHORTCUT) }
			} else { hints(h,{"LMB","Select"},{"Tab","Edit"}) }
			hints(h,{"Q","Draw"},{"Shift+G","Select by type"},{"V","Visibility"},{"Space","Commands"})
		} else {
			if kind == .Outliner || kind == .BOM { hints(h,{"Ctrl+F","Find"}) }
			if node != nil && node.tab_count > 1 { hints(h,{"Ctrl+Tab","Next tab"}) }
			hints(h,{"Space","Commands"},{"Ctrl+T","Add tab"},{"Ctrl+Shift+F","Maximize"})
		}
	}
}
