package main

import "core:fmt"
import "core:math"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:unicode"

Arrange_Selection :: struct {
	signature: u64,
	any_capabilities, all_capabilities: Item_Capabilities,
	can_align: bool,
	flip_target: u32,
	valid, receivers_ready, details_ready, has_parts, has_sheet, parented_art: bool,
	item_slots, curve_slots, receivers: [dynamic]int,
	frames: [dynamic]Path_Frame,
	partial_paths: bool,
	scope: Slot_Scope,
	revision: u64,
	items, curves, snapshot: rawptr,
	count, curve_count, first, first_curve, sel_cnt, members, instances: int,
	engraves, scores: int,
	free_art, bound_art, parts: int,
	paths_checked, multiple_paths: bool,
	same_kind, same_group, has_group, mixed_parent, mixed_anchor: bool,
	mixed_host, mixed_side, mixed_size: bool,
	numbers: [Inspector_Field]struct { ready, mixed: bool, value: f64 },
}

// Selection flags belong to the document. Keep the ordered slots alongside
// the shared summary for numeric edits, the palette and the Inspector.
selection_current :: proc(app: ^App_State) -> bool {
	vs,sel := &app.vector_space,&app.selection
	return sel.valid && sel.revision == vs.revision && sel.snapshot == app_get_snapshot(app) &&
	       sel.items == raw_data(vs.items) && sel.count == len(vs.items) &&
	       sel.curves == raw_data(vs.curves) && sel.curve_count == len(vs.curves)
}

app_selection :: proc(app: ^App_State) -> ^Arrange_Selection {
	vs,sel := &app.vector_space,&app.selection
	if selection_current(app) { return sel }
	if sel.item_slots.allocator.procedure == nil {
		sel.item_slots = make([dynamic]int,app.allocator)
		sel.curve_slots = make([dynamic]int,app.allocator)
		sel.receivers = make([dynamic]int,app.allocator)
	}
	clear(&sel.item_slots)
	clear(&sel.curve_slots)
	sel.has_parts,sel.parented_art = false,false
	for &it,i in vs.items {
		if it.kind == .Part { sel.has_parts = true }
		if it.selected { append(&sel.item_slots,i) }
	}
	for &c,i in vs.curves {
		if c.parent_id != FLAT_ITEM_NONE { sel.parented_art = true }
		if art_selected(&c) { append(&sel.curve_slots,i) }
	}
	selection_summarize(app)
	return sel
}

// Pose changes preserve membership, but invalidate numeric values and path frames.
selection_summarize :: proc(app: ^App_State) {
	vs,sel := &app.vector_space,&app.selection
	clear(&sel.frames)
	clear(&sel.receivers)
	sel^ = {valid=true,signature=vs.revision+1,flip_target=FLAT_ITEM_NONE,revision=vs.revision,snapshot=app_get_snapshot(app),items=raw_data(vs.items),count=len(vs.items),
	        curves=raw_data(vs.curves),curve_count=len(vs.curves),first=-1,first_curve=-1,
	        has_parts=sel.has_parts,parented_art=sel.parented_art,same_kind=true,same_group=true,
	        frames=sel.frames,item_slots=sel.item_slots,curve_slots=sel.curve_slots,receivers=sel.receivers}
	for i in sel.item_slots {
		it := &vs.items[i]
		sel.signature = property_mix(sel.signature,u64(it.id))
		caps := item_capabilities(it)
		if sel.first < 0 { sel.first = i; sel.all_capabilities = caps }
		sel.all_capabilities &= caps
		sel.any_capabilities |= caps
		if .Flippable in caps && (sel.flip_target == FLAT_ITEM_NONE || it.id == vs.selected_item) {
			sel.flip_target = it.id
		}
		first := &vs.items[sel.first]
		if it.kind == .Part { sel.parts += 1 }
		sel.has_group = sel.has_group || it.kind == .Group
		sel.has_sheet = sel.has_sheet || it.kind == .Sheet
		sel.same_kind = sel.same_kind && it.kind == first.kind
		sel.same_group = sel.same_group && it.part_group_id == first.part_group_id
		sel.mixed_parent = sel.mixed_parent || it.parent_id != first.parent_id
		sel.mixed_anchor = sel.mixed_anchor || it.label_anchor != first.label_anchor
	}
	for i in sel.curve_slots {
		c := &vs.curves[i]
		sel.signature = property_mix(sel.signature,1<<32|u64(c.id))
		if sel.first_curve < 0 { sel.first_curve = i }
		if c.group != 0 { sel.bound_art += 1 }
		else if !art_warp_output(c) { sel.free_art += 1 }
		if sel.first >= 0 { sel.same_kind,sel.same_group = false,false }
	}
	if len(sel.curve_slots) > 0 {
		if sel.first < 0 { sel.all_capabilities = CURVE_CAPABILITIES }
		sel.all_capabilities &= CURVE_CAPABILITIES
		sel.any_capabilities |= CURVE_CAPABILITIES
	}
	sel.sel_cnt = len(sel.item_slots)+len(sel.curve_slots)
	sel.can_align = selection_can_align(vs,sel)
}

selection_can_align :: proc(vs: ^Vector_Space_State,sel: ^Arrange_Selection) -> bool {
	if .Alignable not_in sel.all_capabilities { return false }
	root := -1
	for i in sel.item_slots {
		if alignment_owner(vs,i) != i { continue }
		if root >= 0 { return true }
		root = i
	}
	for i in sel.curve_slots {
		if alignment_owner(vs,vector_space_find_by_id(vs,vs.curves[i].parent_id)) >= 0 { continue }
		if root != -1 { return true }
		root = -2
	}
	if root < 0 { return false }
	it := &vs.items[root]
	return flat_item_geometric_parent_idx(vs,it) >= 0 ||
	       it.kind == .Part && vector_space_find_by_id(vs,it.host_sheet_id) >= 0
}

can_space :: proc(sel: ^Arrange_Selection) -> bool {
	return sel.sel_cnt >= 2 && .Movable in sel.all_capabilities
}

selection_receivers :: proc(app: ^App_State) -> ^Arrange_Selection {
	vs,sel := &app.vector_space,app_selection(app)
	if sel.receivers_ready { return sel }
	sel.receivers_ready = true
	sel.scope = slot_scope(app)
	if sel.scope == .Arrange {
		for i in sel.item_slots {
			if slot_receiver(app,&vs.items[i],sel.scope) { append(&sel.receivers,i) }
		}
	} else if sel.scope != .None {
		for &it,i in vs.items {
			if slot_receiver(app,&it,sel.scope) { append(&sel.receivers,i) }
		}
	}
	return sel
}

// A numeric property belongs to the entire connected object. Keep only
// selected frames, in selection order, for the duration of the selection.
selected_path_frames :: proc(app: ^App_State) -> []Path_Frame {
	vs,sel := &app.vector_space,app_selection(app)
	if len(sel.frames) != 0 || len(sel.curve_slots) == 0 { return sel.frames[:] }
	if sel.frames.allocator.procedure == nil { sel.frames = make([dynamic]Path_Frame,app.allocator) }
	contour_table_sync(vs)
	ids := vs.contours.path_ids[:]
	frames := make(map[int]Path_Frame,context.temp_allocator)
	for i in sel.curve_slots {
		root := ids[i]
		frame,found := frames[root]
		if !found {
			partial: bool
			frame,partial = path_frame(vs,root)
			sel.partial_paths = sel.partial_paths || partial
			frames[root] = frame
		}
		append(&sel.frames,frame)
	}
	return sel.frames[:]
}

app_clear_vector_selection :: proc(app: ^App_State) {
	vs,sel := &app.vector_space,app_selection(app)
	for i in sel.item_slots {
		vector_note_selection(vs,i)
		vs.items[i].selected = false
	}
	for i in sel.curve_slots {
		vector_note_selection(vs,len(vs.items)+i)
		art_set_selected(&vs.curves[i],false)
	}
	vs.selected_item = FLAT_ITEM_NONE
	clear(&sel.item_slots)
	clear(&sel.curve_slots)
	sel.valid = false
}

selection_has_multiple_paths :: proc(app: ^App_State) -> bool {
	vs := &app.vector_space
	roots := art_membership(vs)
	first := -1
	for i in app_selection(app).curve_slots {
		if vs.curves[i].group != 0 { continue }
		if first >= 0 && roots[i] != first { return true }
		first = roots[i]
	}
	return false
}


palette_choose :: proc(app: ^App_State,cmd: Command) {
	app_push_command(app,cmd)
	if _,opening := cmd.(Cmd_Open_Palette); !opening {
		app_push_command(app,Cmd_Open_Palette{kind=.None})
	}
}


Palette_Match :: struct {
	item: ^Palette_Item,
	score: int,
}

// Score the best ordered subsequence. Each query prefix keeps both its
// best score so far and the score ending on the previous title letter.
// Walking backwards prevents one letter from matching twice.
palette_score :: proc(title: string,query: []rune) -> (int,bool) {
	if len(query) == 0 { return 0,true }
	if len(query) > len(title) { return 0,false }
	miss :: -1_000_000
	best,last: [UI_TEXT_INPUT_CAP]int
	for i in 0..<len(query) { best[i],last[i] = miss,miss }
	boundary := true
	pos,top := 0,miss
	for r in title {
		if unicode.is_space(r) { boundary = true; continue }
		c := unicode.to_lower(r)
		for j := min(pos,len(query)-1); j >= 0; j -= 1 {
			score := miss
			if c == query[j] {
				if j == 0 {
					score = pos == 0 ? 8 : -min(pos,8)
				} else if best[j-1] != miss {
					score = max(best[j-1],last[j-1]+16)
				}
				if score != miss && boundary { score += 12 }
			}
			last[j] = score
			best[j] = max(score,best[j]-1)
		}
		top = max(top,last[len(query)-1])
		boundary = !unicode.is_letter(r) && !unicode.is_digit(r)
		pos += 1
	}
	if top == miss { return 0,false }
	if pos == len(query) { return max(int),true }
	return top-min(pos-len(query),12),true
}

palette_results :: proc(app: ^App_State) -> []Palette_Match {
	items := app_build_palette_items(app)
	query: [UI_TEXT_INPUT_CAP]rune
	n := 0
	for r in ui_text_input_str(&app.palette.input) {
		if unicode.is_space(r) { continue }
		query[n] = unicode.to_lower(r)
		n += 1
	}
	results := make([]Palette_Match,len(items),context.temp_allocator)
	count := 0
	for &item in items {
		if score,ok := palette_score(item.title,query[:n]); ok {
			results[count] = {&item,score}
			count += 1
		}
	}
	results = results[:count]
	if n > 0 {
		slice.stable_sort_by(results,proc(a,b: Palette_Match) -> bool { return a.score > b.score })
	}
	return results
}

app_build_palette_items :: proc(app: ^App_State, allocator := context.temp_allocator) -> []Palette_Item {
	items := make([dynamic]Palette_Item, 0, 40, allocator)
	target := (app.palette.target_panel == PANEL_NULL) ? app.panels.focused : app.palette.target_panel

	if app.palette.kind == .Scratch {
		scratch_palette(app,&items)
		return items[:]
	}
	if app.palette.kind == .Add_Tab {
		for kind in View_Kind {
			if !studio_allows_view(app.studio, kind) { continue }
			append(&items, Palette_Item{
				title = view_kind_title(kind),
				badge = "+",
				cmd   = Cmd_Open_View{panel_id = target, view_kind = kind},
			})
		}
		return items[:]
	}

	append(&items,
		Palette_Item{"Arrange Studio", "Ctrl+1", Cmd_Switch_Studio{.Arrange}},
		Palette_Item{"Instructions Studio", "Ctrl+2", Cmd_Switch_Studio{.Instructions}},
	)
	if app.palette.kind == .Studio {
		append(&items, Palette_Item{"Reset Layout", "", Cmd_Reset_Layout{}})
		return items[:]
	}
	append(&items,
		Palette_Item{"Hybrid Mode", "Shift+1", Cmd_Draw{action=.Tool,tool=.Off}},
		Palette_Item{"Artwork Mode", "Shift+2", Cmd_Draw{action=.Tool,tool=.Nodes}},
		Palette_Item{app.studio == .Instructions ? "Layout Mode" : "Part Mode", "Shift+3", Cmd_Draw{action=.Tool,tool=.Off,parts_only=true}},
	)
	export_target,_,found_export := panel_find_view(app.panels,.Export)
	if !found_export { export_target,_,_ = panel_find_view(app.panels,.Inspector) }
	append(&items,Palette_Item{"Export Panel","",Cmd_Open_View{panel_id=export_target,view_kind=.Export}})
	parts := app_selected_part_count(app)
	for mode in Scroll_Mode {
		if mode == app.scroll_mode { continue }
		label := mode == .Auto ? "3D scrolling · Auto detect" : mode == .Touchpad ? "3D scrolling · Touchpad (orbit)" : "3D scrolling · Mouse wheel (zoom)"
		append(&items,Palette_Item{label,"",Cmd_Scroll_Mode{mode}})
	}
	if app.studio == .Instructions {
		append(&items,
			Palette_Item{"Undo", "Ctrl+Z", Cmd_Undo{}},
			Palette_Item{"Redo", "Ctrl+Shift+Z", Cmd_Redo{}},
			Palette_Item{"Save Project", "Ctrl+S", Cmd_Save_Project{}},
			Palette_Item{"Open Project", "Ctrl+R", Cmd_Load_Project{}},
			Palette_Item{"New Project", "Ctrl+G", Cmd_New_Project{}},
			Palette_Item{"Add Tab", "Ctrl+T", Cmd_Open_Palette{kind = .Add_Tab, target_panel = target}},
			Palette_Item{"Reset Layout", "", Cmd_Reset_Layout{}},
		)
		if app_get_snapshot(app) == nil { return items[:] }
		s := &app.instr
		append(&items,
			Palette_Item{"Select visible objects","Ctrl+A",Cmd_Instr{action=.Visible}},
			Palette_Item{"Invert visible object selection","Ctrl+Shift+A",Cmd_Instr{action=.Invert}},
			Palette_Item{"Detect assembly joints","",Cmd_Instr{action=.Detect_Joints}},
		)
		if app.draw.tool == .Nodes || rope_editing(app) {
			append(&items,Palette_Item{"Select same curve types","Shift+G E",Cmd_Draw{action=.Auto_Select,filter=.Same_Type}})
		} else {
			if len(s.selected) > 0 {
				append(&items,Palette_Item{"Select same types on canvas","Shift+G E",Cmd_Instr{action=.Same_Type,canvas=true}})
			}
			if parts > 0 || instr_has_rope(s) {
				append(&items,Palette_Item{"Select same types in Step 3D","Shift+G E",Cmd_Instr{action=.Same_Type}})
			}
		}
		append(&items,Palette_Item{"Show all objects","V A",Cmd_Instr{action=.Show_All}})
		if !instr_draft(s) && s.active > 0 {
			append(&items,Palette_Item{"Ghost unchanged parts","V F",Cmd_Instr{action=.Ghost_Unchanged}})
		}
		if parts > 0 || instr_has_rope(s) {
			append(&items,Palette_Item{"Isolate selected objects","V E",Cmd_Instr{action=.Isolate}},
				Palette_Item{"Deselect objects","Alt+A",Cmd_Instr{action=.Deselect}})
		}
		if parts > 0 {
			append(&items,Palette_Item{"Reset position","Alt+G",Cmd_Instr{action=.Reset_Position}},
				Palette_Item{"Reset rotation","Alt+R",Cmd_Instr{action=.Reset_Rotation}},
				Palette_Item{"Reset scale","Alt+S",Cmd_Instr{action=.Reset_Scale}})
		}
		if parts > 0 {
			m := app.ui.input.mouse_pos
			append(&items,Palette_Item{"Move along plate normal","G F",Cmd_Instr{action=.Start_Edit,mode=.Move,axis=4,delta={m.x,m.y,0}}})
			append(&items,
				Palette_Item{"Select same component","Shift+G C",Cmd_Instr{action=.Same_Component}},
				Palette_Item{"Select same plate thickness","Shift+G T",Cmd_Instr{action=.Same_Thickness}},
				Palette_Item{"Select parts on same sheet","Shift+G S",Cmd_Instr{action=.Same_Sheet}},
			)
		}
		append(&items,Palette_Item{"Asset scratch","Shift+A",Cmd_Instr{action=.Scratch}})
		artwork_palette(app,&items)
		append(&items,
			Palette_Item{"Toggle wrapped overview","",Cmd_Instr{action=.Overview}},
			Palette_Item{"Toggle canvas helpers","`",Cmd_Instr{action=.Toggle_Helpers}},
			Palette_Item{"Frame canvas","Shift+F",Cmd_Instr{action=.Fit}},
			Palette_Item{"Add page","",Cmd_Instr{action=.Add_Page}},
			Palette_Item{"Insert page","",Cmd_Instr{action=.Begin_Insert_Page}},
			Palette_Item{"Add arrow","",Cmd_Instr{action=.Arrow,keep=true,delta=instr_center(s,{96,24})}},
			Palette_Item{"Import SVG artwork...","",Cmd_Instr{action=.Import_SVG,keep=true}},
			Palette_Item{"Add note","",Cmd_Instr{action=.Begin_Note}},
		)
		append(&items,
			Palette_Item{"New step","Shift+E",Cmd_Instr{action=.New_Step}},
			Palette_Item{"New step next to current","Alt+Shift+E",Cmd_Instr{action=.Insert_After}},
			Palette_Item{"Duplicate step","",Cmd_Instr{action=.Duplicate}},
		)
		marks := instr_marks(s)
		maps := 0
		for id in s.selected { if instr_is_map(id) { maps += 1 } }
		for canvas in ([]bool{true,false}) {
			n := 0
			if canvas { n = len(s.selected) }
			else { n = rope_editing(app) ? len(s.controls) : instr_has_rope(s) ? 1 : parts }
			if n == 0 { continue }
			if canvas && instr_can_copy_canvas(s,marks) || !canvas && instr_has_rope(s) {
				m := app.ui.input.mouse_pos
				append(&items,Palette_Item{canvas ? "Duplicate canvas objects" : "Duplicate 3D ropes","Shift+D",
				       Cmd_Instr{action=.Duplicate_Objects,canvas=canvas,keep=true,delta={m.x,m.y,0}}})
			}
			for mode in ([]Instr_Mode{.Move,.Rotate,.Align,.Scale,.Spacing}) {
				if canvas && maps > 0 && mode != .Move { continue }
				if n < 2 && (mode == .Align || mode == .Spacing) { continue }
				title := fmt.tprintf("%s %s",mode == .Scale ? "Scale" : fmt.tprintf("%v",mode),canvas ? "on Canvas" : "in Step 3D")
				badge := mode == .Move ? "G" : mode == .Rotate ? "R" : mode == .Align ? "A" : mode == .Spacing ? "Shift+S" : "S"
				pos := app.ui.input.mouse_pos
				append(&items,Palette_Item{title,badge,Cmd_Instr{action=.Start_Edit,mode=mode,canvas=canvas,delta={pos.x,pos.y,0}}})
			}
		}
		if parts > 0 { append(&items,Palette_Item{"Reset part poses","Shift+R",Cmd_Instr{action=.Reset_Pose}}) }
		if len(s.views) > 0 {
			append(&items,Palette_Item{"Activate Step","",Cmd_Instr{action=.Activate_Step}},
			       Palette_Item{"Add part ID callouts on first appearance","",Cmd_Instr{action=.Auto_Callouts}})
			for v in s.views {
				if s.selected[u64(v.id)] {
					append(&items,Palette_Item{"Highlight mating areas on selected steps","",Cmd_Instr{action=.Selected_Contacts}})
					break
				}
			}

		}
		if len(s.views) > 0 && !s.assembly {
			for v in s.views {
				if s.selected[u64(v.id)] && v.page != 0 {
					append(&items,Palette_Item{"Detach selected views from pages","",Cmd_Instr{action=.Place}})
					break
				}
			}
			if rope_editing(app) || app.draw.tool == .Nodes {
				for mode in 1 ..= 5 {
					append(&items,Palette_Item{fmt.tprintf("Select / %s",EDIT_NAMES[mode]),fmt.tprintf("%d",mode),Cmd_Draw{action=.Mode,mode=mode}})
				}
			} else {
				append(&items,Palette_Item{"Previous view","1",Cmd_Instr{action=.Cycle,delta={-1,0,0}}},
				              Palette_Item{"Next view","2",Cmd_Instr{action=.Cycle,delta={1,0,0}}},
				              Palette_Item{"Select active view only","3",Cmd_Instr{action=.Select_Only}})
			}
			for &v in s.views {
				if v.page == 0 { append(&items,Palette_Item{"Paginate loose views","Shift+Q",Cmd_Instr{action=.Paginate}}); break }
			}
			append(&items,
				Palette_Item{"Copy objects to selected steps","D S",Cmd_Instr{action=.Copy_Selected}},
				Palette_Item{"Copy objects to previous steps","D B",Cmd_Instr{action=.Copy_Backward}},
				Palette_Item{"Copy objects to following steps","D F",Cmd_Instr{action=.Copy_Forward}},
				Palette_Item{s.copy_visibility ? "Copy visibility · On" : "Copy visibility · Off","D V",Cmd_Instr{action=.Toggle_Copy_Visibility}},
				Palette_Item{"Commit camera to selected steps","C C",Cmd_Instr{action=.Commit_Camera}},
				Palette_Item{"Match orientation","",Cmd_Instr{action=.Match}},
				Palette_Item{"Match framing","C S",Cmd_Instr{action=.Match_Framing}},
				Palette_Item{"Match camera","C D",Cmd_Instr{action=.Match_Camera}},
			)
		}
		if len(s.views) > 0 || instr_draft(s) {
			append(&items,
				Palette_Item{instr_draft(s) ? "Frame assembly" : "Frame Step 3D","C F",Cmd_Instr{action=.Frame}},
				Palette_Item{"Reset view","C R",Cmd_Instr{action=.Restore_Camera}},
				Palette_Item{"Align camera to face","C A",Cmd_Instr{action=.Align_Face}},
				Palette_Item{"Reset roll","",Cmd_Instr{action=.Reset_Roll}},
				Palette_Item{"Front view","C 1",Cmd_Instr{action=.Front}},
				Palette_Item{"Right view","C 2",Cmd_Instr{action=.Right}},
				Palette_Item{"Top view","C 3",Cmd_Instr{action=.Top}},
				Palette_Item{"Isometric view","C 4",Cmd_Instr{action=.Isometric}},
				Palette_Item{"Reverse view","C 5",Cmd_Instr{action=.Reverse}},
			)
			if parts > 0 || instr_has_rope(s) {
				append(&items,
					Palette_Item{"Hide selected objects","V D",Cmd_Instr{action=.Hide}},
					Palette_Item{"Show selected objects","V S",Cmd_Instr{action=.Show}})
			}
			if parts > 0 {
				append(&items,
					Palette_Item{"Ghost parts","V G",Cmd_Instr{action=.Ghost}},
					Palette_Item{"Reset visibility","V R",Cmd_Instr{action=.Reset}},
					Palette_Item{"Set part color","",Cmd_Instr{action=.Begin_Color}},
					Palette_Item{"Reset appearance","",Cmd_Instr{action=.Reset_Appearance}},
				)
				for m in Instr_Material {
					append(&items,Palette_Item{fmt.tprintf("Material  %v",m),"",Cmd_Instr{action=.Material,id=u32(m)}})
				}
			}
		}
		if !instr_draft(s) {
			append(&items,Palette_Item{"Add 3D rope","",Cmd_Instr{action=.Draw_Rope}},
				Palette_Item{"Add checkmark","",Cmd_Instr{action=.Checkmark,keep=true}},
				Palette_Item{"Add incorrect mark","",Cmd_Instr{action=.Cross,keep=true}},
				Palette_Item{"Edit highlighted faces","",Cmd_Instr{action=.Highlight_Faces}},
				Palette_Item{"Paint highlight color","",Cmd_Instr{action=.Paint_Highlights}},
				Palette_Item{"Highlight mating areas","",Cmd_Instr{action=.Contacts}},
				Palette_Item{len(s.mating_preview)>0 ? "Close mating preview" : "Preview mating areas across all steps","",Cmd_Instr{action=.Preview_Contacts}},
				Palette_Item{"Highlight mating areas across all steps","",Cmd_Instr{action=.All_Contacts}},
				Palette_Item{"Highlight whole mating faces","",Cmd_Instr{action=.Features}},
				Palette_Item{"Clear connection highlights","",Cmd_Instr{action=.Clear_Contacts}})
			if s.highlight_mode!=.Off {
				append(&items,Palette_Item{"Finish editing highlights","Esc",Cmd_Instr{action=.End_Highlights}},
				       Palette_Item{"Recolor all highlights in step","",Cmd_Instr{action=.Recolor_Highlights}})
			}
			if instr_has_rope(s) {
				append(&items,Palette_Item{s.rope_nodes ? "Exit spline Edit" : "Edit selected spline","Tab",Cmd_Instr{action=.Toggle_Rope_Edit}})
				if !s.rope_nodes { append(&items,Palette_Item{"Remove selected rope","X",Cmd_Instr{action=.Remove_Rope}}) }
				else {
					for mode in Rope_Mode {
						append(&items,Palette_Item{fmt.tprintf("Set handles to %v",mode),"V",Cmd_Instr{action=.Handle_Type,id=u32(mode)}})
					}
					append(&items,Palette_Item{"Open or close spline","Alt+C",Cmd_Instr{action=.Toggle_Closed}},
						Palette_Item{"Dissolve anchor","Ctrl+X",Cmd_Instr{action=.Dissolve,keep=true}},
						Palette_Item{"Delete anchors","X",Cmd_Instr{action=.Delete_Knots}})
				}
			}
			if !s.maps_disabled && !s.manual_maps {
				append(&items,Palette_Item{"Create or update automatic sheet maps","",Cmd_Instr{action=.Automatic_Maps}})
			}
			if !s.maps_disabled && s.manual_maps {
				append(&items,Palette_Item{"Preview automatic sheet maps","",Cmd_Instr{action=.Preview_Maps}},
					Palette_Item{"Convert to automatic sheet maps","",Cmd_Instr{action=.Automatic_Maps}})
				if parts > 0 { append(&items,Palette_Item{"Toggle parts on sheet map","",Cmd_Instr{action=.Used}}) }
			}
			if parts > 0 {
				append(&items,
					Palette_Item{"Add part ID callouts","",Cmd_Instr{action=.Callout}},
					Palette_Item{"Ghost installed position","",Cmd_Instr{action=.Ghost_Installed}},
					Palette_Item{"Ghost moved position","",Cmd_Instr{action=.Ghost_Moved}},
					Palette_Item{"Clear ghost positions","",Cmd_Instr{action=.Clear_Ghosts}},
					Palette_Item{"Toggle X-ray highlight","",Cmd_Instr{action=.Xray}})
			}
		}
		if len(marks) == 1 && len(s.selected) == 1 && s.objects[marks[0]].kind == .Callout {
			link := instr_callout(s.objects[marks[0]])
			if link.extra != 0 {
				append(&items,Palette_Item{"Ungroup part ID callouts","",Cmd_Instr{action=.Ungroup_Callouts}})
			}
			if !s.objects[marks[0]].arrow_hidden && link.extra != 0 {
				next := 1+s.leader%instr_dot_count(&app.vector_space.str_pool,link)
				append(&items,Palette_Item{"Select next callout leader","",Cmd_Instr{action=.Select_Leader,id=u32(next)}})
				if s.leader > 0 { append(&items,Palette_Item{"Remove selected leader","X",Cmd_Instr{action=.Remove_Leader}}) }
			}
			if !s.objects[marks[0]].arrow_hidden && (s.leader > 0 || link.extra == 0) {
				append(&items,Palette_Item{"Reset leader endpoint","",Cmd_Instr{action=.Reset_Leader}})
			}
		}
		if len(marks) >= 2 && len(marks) == len(s.selected) {
			labels := true
			for i in marks { if s.objects[i].kind != .Callout { labels = false; break } }
			if labels { append(&items,Palette_Item{"Combine matching part ID callouts","",Cmd_Instr{action=.Combine_Callouts}}) }
		}
		if s.maps_disabled {
			append(&items,Palette_Item{"Enable sheet maps","",Cmd_Instr{action=.Enable_Maps}})
		} else {
			append(&items,Palette_Item{"Disable all sheet maps","",Cmd_Instr{action=.Disable_Maps}})
			for x in s.map_styles {
				if x.hidden { append(&items,Palette_Item{"Restore hidden sheet maps","",Cmd_Instr{action=.Restore_Maps}}); break }
			}
		}
		if !s.maps_disabled || s.manual_maps || len(s.map_styles) > 0 {
			append(&items,Palette_Item{"Delete all sheet maps","",Cmd_Instr{action=.Delete_Maps}})
		}
		if maps > 0 { append(&items,Palette_Item{"Reset selected sheet maps","",Cmd_Instr{action=.Reset_Map}}) }
		if len(s.selected) > 0 && s.leader == 0 { append(&items,Palette_Item{maps == len(s.selected) ? "Hide selected sheet maps" : "Delete selected canvas elements","X",Cmd_Instr{action=.Delete}}) }
		if len(s.labels) > 0 { append(&items,Palette_Item{"Renumber steps","",Cmd_Instr{action=.Renumber}}) }
		if s.pages > 1 { append(&items,Palette_Item{"Number pages by step order","",Cmd_Instr{action=.Number_Pages}}) }
		if app.export_job.print.page_count > 0 {
			append(&items,Palette_Item{"Cancel publication","",Cmd_Instr{action=.Cancel_Print}})
		} else if s.pages > 0 {
			append(&items,Palette_Item{"Check publication","",Cmd_Instr{action=.Preflight}})
			pages,page := instr_export_pages(s)
			for dpi in INSTR_EXPORT_DPI {
				append(&items,Palette_Item{fmt.tprintf("Export PDF · all pages · %d DPI...",dpi),"",Cmd_Instr_PDF{dpi=dpi}})
				if pages > 0 {
					append(&items,Palette_Item{fmt.tprintf("Export PDF · selected pages · %d DPI...",dpi),"",Cmd_Instr_PDF{dpi=dpi,selected=true}})
				}
				if page != 0 {
					append(&items,Palette_Item{fmt.tprintf("Export PNG · page %d · %d DPI...",page,dpi),"",Cmd_Instr_PNG{dpi=dpi,page=page}})
				}
			}
		}
		if len(marks) == 1 {
			i := marks[0]
			o := s.objects[i]
			if o.kind == .Arrow { append(&items,Palette_Item{"Toggle arrow fade","",Cmd_Instr{action=.Arrow_Fade,id=u32(i)}}) }
			if o.kind == .Note {
				append(&items,Palette_Item{"Edit note","",Cmd_Instr{action=.Begin_Note,id=u32(i),keep=true}})
			}
			if o.kind == .Page {
				append(&items,Palette_Item{o.layout_locked ? "Unlock page layout" : "Lock page layout","",Cmd_Instr{action=.Layout_Lock,id=o.page,keep=!o.layout_locked}})
				if !o.layout_locked {
					names := [Instr_Format]string{.Booklet="Booklet 400 × 200 mm",.A4_Landscape="A4 landscape",.A4_Portrait="A4 portrait",.Letter_Landscape="Letter landscape",.Letter_Portrait="Letter portrait"}
					for f in Instr_Format {
						if f != o.format { append(&items,Palette_Item{fmt.tprintf("Paper · %s",names[f]),"",Cmd_Instr{action=.Page_Format,id=o.page,format=f}}) }
					}
					for g in Instr_Grid {
						cols,rows := instr_grid(g,instr_paper(o.format))
						append(&items,Palette_Item{fmt.tprintf("Reflow page %d · %d × %d",o.page,cols,rows),"",Cmd_Instr{action=.Reflow,id=o.page,grid=g}})
					}
				}
			}
		}
		return items[:]
	}
	joint_target,_,found_joints := panel_find_view(app.panels,.Joint_Features)
	if !found_joints { joint_target,_,_ = panel_find_view(app.panels,.Inspector) }
	append(&items,
		Palette_Item{"Place Part ID Labels","",Cmd_Place_IDs{}},
		Palette_Item{"Connections graph","",Cmd_Open_View{panel_id=PANEL_NULL,view_kind=.Connections_Graph}},
		Palette_Item{"Scan assembly connections","",Cmd_Scan_Connections{}},
		Palette_Item{"Joint Features","",Cmd_Open_View{panel_id=joint_target,view_kind=.Joint_Features}},
		Palette_Item{"Undo", "Ctrl+Z", Cmd_Undo{}},
		Palette_Item{"Redo", "Ctrl+Shift+Z", Cmd_Redo{}},
		Palette_Item{"New Project", "Ctrl+G", Cmd_New_Project{}},
		Palette_Item{"Save Project (.plyp)", "Ctrl+S", Cmd_Save_Project{}},
		Palette_Item{"Save Project As... (.plyp)", "Ctrl+Shift+S", Cmd_Save_Project{force_dialog = true}},
		Palette_Item{"Open Project... (.plyp)", "Ctrl+R", Cmd_Load_Project{}},
		Palette_Item{"Create Version Checkpoint", "", Cmd_Create_Version{label = "Checkpoint", trigger = .Manual_Checkpoint}},
		Palette_Item{"New Tab", "Ctrl+T", Cmd_Open_Palette{kind = .Add_Tab, target_panel = target}},
		Palette_Item{"Import SVG Artwork...", "", Cmd_Draw{action=.Import,file="svg"}},
		Palette_Item{"Import DXF Artwork...", "", Cmd_Draw{action=.Import,file="dxf"}},
		Palette_Item{"Warp Group", "", Cmd_Warp{action=.Create}},
		Palette_Item{"Edit Warp Source", "", Cmd_Warp{action=.Source}},
		Palette_Item{"Reset Warp", "", Cmd_Warp{action=.Reset}},
		Palette_Item{"Remove Warp", "", Cmd_Warp{action=.Remove}},
		Palette_Item{"Apply Warp", "", Cmd_Warp{action=.Apply}},
		Palette_Item{"Make Clipped Shape", "Q D", Cmd_Draw{action=.Combine,operation=.Clip}},
		Palette_Item{"Trim / Lasso Trim", "Q T", Cmd_Draw{action=.Tool,tool=.Trim}},
		Palette_Item{"Healing Trim", "Q T 4", Cmd_Draw{action=.Tool,tool=.Trim,mode=4}},
		Palette_Item{"Combine Paths / Union", "", Cmd_Draw{action=.Combine,operation=.Union}},
		Palette_Item{"Combine Paths / Intersect", "", Cmd_Draw{action=.Combine,operation=.Intersect}},
		Palette_Item{"Combine Paths / Subtract Front", "", Cmd_Draw{action=.Combine,operation=.Subtract}},
		Palette_Item{"Combine Paths / Subtract Back", "", Cmd_Draw{action=.Combine,operation=.Reverse_Subtract}},
		Palette_Item{"Combine Paths / Exclude (XOR)", "", Cmd_Draw{action=.Combine,operation=.Exclude}},
		Palette_Item{"Combine Paths / Divide", "", Cmd_Draw{action=.Combine,operation=.Divide}},
		Palette_Item{"Combine Paths / Cut Path", "", Cmd_Draw{action=.Combine,operation=.Cut}},
		Palette_Item{"Combine Paths / Make Compound Path", "", Cmd_Draw{action=.Combine,operation=.Combine}},
		Palette_Item{"Combine Paths / Break Apart", "", Cmd_Draw{action=.Combine,operation=.Break_Apart}},
		Palette_Item{"Combine Paths / Join Nearest Ends", "", Cmd_Draw{action=.Combine,operation=.Join}},
		Palette_Item{"Combine Paths / Close Path", "", Cmd_Draw{action=.Combine,operation=.Close}},
		Palette_Item{"Place Text", "Q B", Cmd_Draw{action=.Tool,tool=.Text}},
		Palette_Item{"Copy Part or Contour to Artwork", "Q Shift+C", Cmd_Draw{action=.Tool,tool=.Contours}},
		Palette_Item{"Copy Contours to Artwork", "", Cmd_Draw{action=.Copy}},
		Palette_Item{"Delete Selected Points", "X", Cmd_Draw{action=.Delete_Nodes}},
		Palette_Item{"Bind Artwork to Component", "", Cmd_Draw{action=.Bind}},
		Palette_Item{"Unbind Artwork", "", Cmd_Draw{action=.Unbind}},
		Palette_Item{"Detect Tabs, Slots and Notches", "0.25 mm", Cmd_Detect_Tab_Slots{JOINT_DEFAULT_CLEARANCE}},
		Palette_Item{"Send Flat (Selected Parts -> Arrange)", "F", Cmd_Send_Flat{}},
		Palette_Item{"Select Flat Face", "", Cmd_Begin_Flat_Face_Select{}},
		Palette_Item{"Flip Front/Back Side (Selected Flat)", "", Cmd_Flip_Flat_Side{item_id = FLAT_ITEM_NONE}},
		Palette_Item{"Duplicate Selected Items", "Shift+D", Cmd_Duplicate_Selected_Flats{ephemeral = false}},
		Palette_Item{"Align Selected: Left", "A", Cmd_Align_Selected_Flats{mode = .Left}},
		Palette_Item{"Align Selected: Right", "A", Cmd_Align_Selected_Flats{mode = .Right}},
		Palette_Item{"Align Selected: Top", "A", Cmd_Align_Selected_Flats{mode = .Top}},
		Palette_Item{"Align Selected: Bottom", "A", Cmd_Align_Selected_Flats{mode = .Bottom}},
		Palette_Item{"Align Selected: Center Horizontally", "A+E", Cmd_Align_Selected_Flats{mode = .Center_H}},
		Palette_Item{"Align Selected: Center Vertically", "A+E", Cmd_Align_Selected_Flats{mode = .Center_V}},
		Palette_Item{"Add Label to Selected Item", "Shift+B", Cmd_Add_Label{parent_id = FLAT_ITEM_NONE}},
		Palette_Item{"Add Sheet (12x12\")", "", Cmd_Add_Sheet{size_mm = {DEFAULT_SHEET_MM, DEFAULT_SHEET_MM}}},
		Palette_Item{"Delete Selected Vector Items", "X", Cmd_Delete_Selected_Flats{}},
		Palette_Item{"Select All Parts", "", Cmd_Select_All_Parts{}},
		Palette_Item{"Select Same Types", "Shift+G E", Cmd_Draw{action=.Auto_Select,filter=.Same_Type}},
		Palette_Item{"Deselect All", "Esc", Cmd_Clear_Selection{}},
		Palette_Item{"Export LightBurn...", "", Cmd_Export_Sheets{format=.LightBurn}},
		Palette_Item{"Send to LightBurn", "", Cmd_Export_Sheets{format=.Send}},
		Palette_Item{"Export Arrange SVG...", "", Cmd_Export_SVG{face_id = max(u32)}},
		Palette_Item{"Export Arrange DXF...", "", Cmd_Export_DXF{face_id = max(u32)}},
		Palette_Item{"Export Vector Selection SVG...", "", Cmd_Export_SVG{face_id = max(u32), selection_only = true}},
		Palette_Item{"Export Vector Selection DXF...", "", Cmd_Export_DXF{face_id = max(u32), selection_only = true}},
		Palette_Item{"Copy Arrange as SVG", "", Cmd_Copy_SVG{}},
		Palette_Item{"Copy Vector Selection as SVG", "", Cmd_Copy_SVG{selection_only = true}},
		Palette_Item{"Hide / Show Selected Parts", "Shift+E", Cmd_Toggle_Hide_Selected{}},
		Palette_Item{"Toggle plywood preview","",Cmd_Toggle_Plywood{}},
		Palette_Item{"Toggle 3D Scores and Engravings", "V S", Cmd_Toggle_Markings{}},
		Palette_Item{"Isolate Selection", "ve", Cmd_Isolate_Selection{}},
		Palette_Item{"Show All", "va", Cmd_Show_All{}},
		Palette_Item{"Isolate Laid (Show Flat Only)", "vd", Cmd_Isolate_Laid{}},
		Palette_Item{"Isolate Unlaid", "vf", Cmd_Isolate_Unlaid{}},
		Palette_Item{"Outliner: Collapse All Child Nodes", "", Cmd_Collapse_All_Child_Nodes{node_idx = max(u32)}},
		Palette_Item{"Search Active Pane", "Ctrl+F", Cmd_Toggle_Pane_Search{panel_id = target}},
		Palette_Item{"Toggle Maximize Pane", "Ctrl+Shift+F", Cmd_Toggle_Zoom_Panel{panel_id = target}},
		Palette_Item{"Close Active Tab", "Ctrl+W", Cmd_Close_Tab{panel_id = target, tab_idx = -1}},
		Palette_Item{"Start Profiling", "", Cmd_Profiler{action=.Start}},
		Palette_Item{"Stop Profiling", "", Cmd_Profiler{action=.Stop}},
		Palette_Item{"Profiler / Freeze or Resume Timeline", "", Cmd_Profiler{action=.Freeze}},
		Palette_Item{"Write Diagnostic Dump", "", Cmd_Diag_Dump{include_minidump = true}},
		Palette_Item{"Reset Layout", "", Cmd_Reset_Layout{}},
		Palette_Item{"Frame Selection", "Shift+F", Cmd_Frame_Selection{arrange = app_vector_pane_active(app, app.ui.input.mouse_pos)}},
		Palette_Item{"Align camera to face", "C A", Cmd_Instr{action=.Align_Face}},
		Palette_Item{"Reset 3D Camera", "C R", Cmd_Reset_Camera{}},
		Palette_Item{"Fit All Geometry", "", Cmd_Frame_Selection{all_geometry = true}},
		Palette_Item{"Increase UI Font Size", "Ctrl+Shift+2", Cmd_Set_Font_Size{delta_px = 1.0}},
		Palette_Item{"Decrease UI Font Size", "Ctrl+Shift+1", Cmd_Set_Font_Size{delta_px = -1.0}},
	)
	vs := &app.vector_space
	sel := app_selection(app)
	if sel.free_art >= 2 && !sel.paths_checked {
		sel.multiple_paths = selection_has_multiple_paths(app)
		sel.paths_checked = true
	}
	if app.draw.tool == .Off && vs.effect_id!=0 {
		d := effect_read(vs,vs.effect_id)
		groups,_ := effect_groups(app,&d,sel)
		for g in groups {
			e := &d.sets[g.first]
			name := g.mixed[1] ? effect_default_name(e^) : effect_name(e)
			label := fmt.tprintf("%s #%d",name,e.id)
			append(&items,Palette_Item{fmt.tprintf("Delete joint feature set / %s",label),"",Cmd_Effect{action=.Delete,id=e.id}})
			if e.automatic {
				append(&items,Palette_Item{fmt.tprintf("Clear exclusions / %s",label),"",Cmd_Effect{action=.Reset,id=e.id}})
			}
		}
	}
	if idx := warp_suspended(vs); idx >= 0 {
		append(&items,Palette_Item{"Resume Warp","",Cmd_Warp{action=.Resume,owner=vs.items[idx].id}})
	}
	warp := warp_selected(vs) >= 0 || vs.warp.owner != 0
	n := 0
	for item in items {
		#partial switch c in item.cmd {
		case Cmd_Export_SVG: if c.selection_only && sel.sel_cnt == 0 { continue }
		case Cmd_Export_DXF: if c.selection_only && sel.sel_cnt == 0 { continue }
		case Cmd_Copy_SVG: if c.selection_only && sel.sel_cnt == 0 { continue }
		case Cmd_Duplicate_Selected_Flats: if .Duplicable not_in sel.all_capabilities { continue }
		case Cmd_Delete_Selected_Flats,Cmd_Add_Label:
			if sel.sel_cnt == 0 { continue }
		case Cmd_Align_Selected_Flats: if !sel.can_align && app.draw.tool != .Nodes { continue }
		case Cmd_Flip_Flat_Side: if sel.flip_target == FLAT_ITEM_NONE || app_get_snapshot(app) == nil { continue }
		case Cmd_Send_Flat,Cmd_Isolate_Selection: if parts == 0 { continue }
		case Cmd_Warp:
			if c.action == .Create {
				if warp || (sel.free_art == 0 && selected_text(app) == nil) { continue }
			} else if !warp && c.action != .Resume { continue }
		case Cmd_Draw:
			#partial switch c.action {
			case .Combine:
				if warp || sel.bound_art > 0 || sel.free_art == 0 { continue }
				if c.operation == .Clip { if sel.multiple_paths { continue } }
				else if !sel.multiple_paths && c.operation != .Close && c.operation != .Break_Apart { continue }
			case .Delete_Nodes: if app.draw.tool != .Nodes { continue }
			case .Bind: if sel.free_art == 0 || .Receives_Artwork not_in sel.any_capabilities { continue }
			case .Unbind: if sel.bound_art == 0 { continue }
			case .Copy: if sel.parts == 0 { continue }
			}
		}
		items[n] = item
		n += 1
	}
	return items[:n]
}

// Prefix links allow a substring to cross field boundaries without building
// a display string. Only the query allocates, once per search.
Search_Letter :: struct { value: rune, prefix: int }

search_pattern :: proc(query: string) -> []Search_Letter {
	if query == "" { return nil }
	p := make([]Search_Letter,len(query),context.temp_allocator)
	n,j := 0,0
	for r in query {
		c := unicode.to_lower(r)
		for j > 0 && p[j].value != c { j = p[j-1].prefix }
		if n != 0 && p[j].value == c { j += 1 }
		p[n] = {c,j}
		n += 1
	}
	return p[:n]
}

search_contains :: proc(p: []Search_Letter,fields: ..string) -> bool {
	if len(p) == 0 { return true }
	j := 0
	for field in fields {
		for r in field {
			c := unicode.to_lower(r)
			for j > 0 && p[j].value != c { j = p[j-1].prefix }
			if p[j].value == c {
				j += 1
				if j == len(p) { return true }
			}
		}
	}
	return false
}

// Bounded precedence parser. Each selected item supplies its own original value.
Number_Expr :: struct {
	rest: string,
	original: f64,
}

expr_take :: proc(e: ^Number_Expr, token: string) -> bool {
	e.rest = strings.trim_space(e.rest)
	if !strings.has_prefix(e.rest, token) { return false }
	e.rest = e.rest[len(token):]
	return true
}

expr_value :: proc(e: ^Number_Expr, precedence, depth: int) -> (f64, bool) {
	if depth > 32 { return 0, false }
	v: f64
	ok: bool
	if expr_take(e, "-") {
		v, ok = expr_value(e, 3, depth+1)
		v = -v
	} else if expr_take(e, "+") {
		v, ok = expr_value(e, 3, depth+1)
	} else if expr_take(e, "$") {
		v, ok = e.original, true
	} else if expr_take(e, "pi") {
		v, ok = math.PI, true
	} else {
		i := 0
		for i < len(e.rest) && e.rest[i] >= 'a' && e.rest[i] <= 'z' { i += 1 }
		name := e.rest[:i]
		e.rest = e.rest[i:]
		if expr_take(e, "(") {
			v, ok = expr_value(e, 0, depth+1)
			if !ok { return 0, false }
			switch name {
			case "":
			case "sin": v = math.sin(v)
			case "cos": v = math.cos(v)
			case "tan": v = math.tan(v)
			case "sqrt": v = math.sqrt(v)
			case "abs": v = math.abs(v)
			case "pow":
				if !expr_take(e, ",") { return 0, false }
				y, valid := expr_value(e, 0, depth+1)
				if !valid { return 0, false }
				v = math.pow(v, y)
			case: return 0, false
			}
			if !expr_take(e, ")") { return 0, false }
		} else {
			if i != 0 { return 0, false }
			for i < len(e.rest) {
				c := e.rest[i]
				if (c < '0' || c > '9') && c != '.' { break }
				i += 1
			}
			if i == 0 { return 0, false }
			v, ok = strconv.parse_f64(e.rest[:i])
			e.rest = e.rest[i:]
		}
	}
	if !ok { return 0, false }
	if expr_take(e, "in") || expr_take(e, "\"") {
		v *= 25.4
	} else if expr_take(e, "cm") {
		v *= 10
	} else {
		_ = expr_take(e, "mm")
	}
	for {
		if math.is_nan(v) || math.is_inf(v) { return 0, false }
		e.rest = strings.trim_space(e.rest)
		if len(e.rest) == 0 { break }
		op := e.rest[0]
		p := 0
		switch op {
		case '+', '-': p = 1
		case '*', '/': p = 2
		case '^': p = 3
		}
		if p <= precedence { break }
		e.rest = e.rest[1:]
		rhs, valid := expr_value(e, op == '^' ? 2 : p, depth+1)
		if !valid { return 0, false }
		switch op {
		case '+': v += rhs
		case '-': v -= rhs
		case '*': v *= rhs
		case '/':
			if rhs == 0 { return 0, false }
			v /= rhs
		case '^': v = math.pow(v, rhs)
		}
	}
	return v, true
}

parse_length_mm :: proc(s: string, original := f64(0)) -> (f64, bool) {
	e := Number_Expr{strings.to_lower(s, context.temp_allocator), original}
	v, ok := expr_value(&e, 0, 0)
	return v, ok && len(e.rest) == 0
}

// Vector transform and selection helpers.

app_vector_rect_or_default :: proc(app: ^App_State) -> Rect {
	if app.studio == .Instructions && app.draw.tool == .Nodes { return app.instr.board.rect }
	return app.ui.has_vector_rect ? app.ui.vector_rect : Rect{0, 0, 1000, 600}
}

app_vector_pane_active :: proc(app: ^App_State, mouse_pos: Vec2) -> bool {
	if app.studio == .Instructions { return app.draw.tool == .Nodes }
	if app.ui.has_vector_rect && rect_contains(app.ui.vector_rect, mouse_pos) { return true }
	if panel_is_leaf(app.panels, app.panels.focused) {
		fn := &app.panels.nodes[app.panels.focused]
		if fn.tab_count > 0 && fn.tabs[fn.selected_tab].kind == .Vector_Space { return true }
	}
	return false
}

Vector_Snap :: struct {
	stage: enum {Off, Origin, Pivot, Reference, Target},
	origin, reference, hit, direction: Vec2_f64,
	found, reset_poses: bool,
}

snap_candidate :: proc(s: ^Vector_Snap, mouse, p: Vec2_f64, best: ^f64, dir := Vec2_f64{}) {
	d := math.hypot(mouse.x-p.x, mouse.y-p.y)
	if d >= best^ { return }
	best^ = d
	s.hit, s.direction, s.found = p, dir, true
}

// Undo the sheet rotation and Y flip once per part. Only nearby lines need
// world-space endpoints for exact picking and preview.
snap_local_mouse :: proc(distance: Vec2_f64, deg: f64, b: BBox2_f64) -> Vec2_f64 {
	d := rotate_vec2_cw_deg(distance,-deg)
	return (b.min+b.max)*0.5 + Vec2_f64{d.x,-d.y}
}

snap_line_outside :: #force_inline proc(p,a,b: Vec2_f64, r: f64) -> bool {
	return (a.x < p.x-r && b.x < p.x-r) || (a.x > p.x+r && b.x > p.x+r) ||
	       (a.y < p.y-r && b.y < p.y-r) || (a.y > p.y+r && b.y > p.y+r)
}

snap_line :: proc(s: ^Vector_Snap, mouse, a, b: Vec2_f64, best: ^f64, edge: bool) {
	if snap_line_outside(mouse,a,b,best^) { return }
	snap_candidate(s, mouse, a, best)
	snap_candidate(s, mouse, b, best)
	snap_candidate(s, mouse, (a+b)*0.5, best)
	if !edge || (s.found && s.direction == {}) { return }
	d := b-a
	ll := d.x*d.x+d.y*d.y
	if ll < 1e-12 { return }
	t := clamp(((mouse.x-a.x)*d.x+(mouse.y-a.y)*d.y)/ll, 0.0, 1.0)
	snap_candidate(s, mouse, a+d*t, best, d)
}

app_update_snap :: proc(app: ^App_State, input: UI_Input) {
	s := &app.vec_snap
	vs := canvas_space(app)
	pp := &vs.proj_pool
	mouse := vector_screen_to_mm(vs, app_vector_rect_or_default(app), input.mouse_pos)
	rot := app.vec_transform_mode == .Rotate
	if s.stage == .Pivot {
		s.found = false
		app_update_vector_transform(app, input.mouse_pos, true, false)
		if input.mouse_left_dn { canvas_finish(app,true) }
		return
	}
	// GPU previews keep the original poses intact between picks.
	if !app.preview.gpu_active || s.reset_poses {
		for &tx in vs.item_tx {
			it := &vs.items[tx.index]
			if it.pos_mm != tx.original || it.rot_deg != tx.angle {
				app.renderer.vectors_valid = false
				it.pos_mm,it.rot_deg = tx.original,tx.angle
			}
			tx.base,tx.base_angle = it.pos_mm,it.rot_deg
		}
		for &tx in vs.curve_tx {
			if art_transform_changed(vs,&tx) {
				app.renderer.vectors_valid = false
				art_restore_origin(vs,&tx)
			}
			art_rebase_transform(vs,&tx)
		}
		s.reset_poses = false
	}
	s.found = false
	best := 12.0/f64(max(vs.zoom,0.01))
	edge := rot && s.stage == .Target
	if e := &vs.warp; e.owner != 0 {
		for i in 0 ..< warp_count(&e.mesh) {
			if e.selected[i] == (s.stage == .Origin) { snap_candidate(s,mouse,warp_control(e,i),&best) }
		}
	}
	indexed := app.preview.gpu_active
	if indexed { vector_prepare_pick_blocks(vs, &app.vector_cache) }
	for idx := 0; idx < len(vs.items); idx += 1 {
		if indexed && idx%PICK_BLOCK_SIZE == 0 {
			block := &app.vector_cache.pick[idx/PICK_BLOCK_SIZE]
			near := block.has_group
			for b, k in block.bounds {
				if block.valid[k] && mouse.x >= b.min.x-best && mouse.x <= b.max.x+best &&
				   mouse.y >= b.min.y-best && mouse.y <= b.max.y+best { near = true; break }
			}
			if !near { idx += PICK_BLOCK_SIZE-1; continue }
		}
		it := &vs.items[idx]
		if vs.warp.owner != 0 && it.parent_id == vs.warp.owner { continue }
		if s.stage == .Origin && app.draw.tool == .Nodes { continue }
		if s.stage == .Origin && !it.in_transform && !flat_item_has_selected_group_ancestor(vs, it) { continue }
		pos, deg := flat_item_world_pose(vs, it)
		if it.kind != .Part {
			corners := flat_item_world_corners_mm(vs, it)
			for p, i in corners { snap_line(s,mouse,p,corners[(i+1)%4],&best,edge) }
			continue
		}
		slot := proj_pool_slot(pp,it.proj_id)
		if slot < 0 { continue }
		b := pp.bboxes[slot]
		// Reject distant projections before scanning their exact snap candidates.
		half := (b.max-b.min)*0.5
		distance := mouse-(pos+half)
		reach := half.x+half.y+best
		if math.abs(distance.x) > reach || math.abs(distance.y) > reach { continue }
		local := snap_local_mouse(distance,deg,b)
		ls := pp.loop_start[slot]
		for lp in pp.loops[ls:ls+pp.loop_count[slot]] {
			for &seg in pp.segs[lp.seg_start:lp.seg_start+lp.seg_count] {
				if Proj_Seg_Kind(seg.kind) == .Line && snap_line_outside(local,seg.p0,seg.p1,best+1e-8) { continue }
				a := flat_map_point_sheet_mm(pos,deg,b,seg.p0)
				z := flat_map_point_sheet_mm(pos,deg,b,seg.p1)
				switch Proj_Seg_Kind(seg.kind) {
				case .Line:
					snap_line(s,mouse,a,z,&best,edge)
				case .Polyline:
					for j in 1 ..< int(seg.pt_count) {
						k := int(seg.pt_start)+j
						p0 := Vec2_f64{pp.pts_x[k-1],pp.pts_y[k-1]}
						p1 := Vec2_f64{pp.pts_x[k],pp.pts_y[k]}
						if snap_line_outside(local,p0,p1,best+1e-8) { continue }
						snap_line(s,mouse,flat_map_point_sheet_mm(pos,deg,b,p0),flat_map_point_sheet_mm(pos,deg,b,p1),&best,edge)
					}
				case .Cubic_Bezier:
					snap_candidate(s,mouse,a,&best)
					snap_candidate(s,mouse,z,&best)
					snap_candidate(s,mouse,flat_map_point_sheet_mm(pos,deg,b,(seg.p0+seg.p1+3*(seg.c1+seg.c2))/8),&best)
				case .Circle, .Arc:
					c := flat_map_point_sheet_mm(pos,deg,b,seg.center)
					circle := Proj_Seg_Kind(seg.kind) == .Circle
					if circle {
						snap_candidate(s,mouse,c,&best)
					} else {
						snap_candidate(s,mouse,a,&best)
						snap_candidate(s,mouse,z,&best)
						span := seg.is_ccw != 0 ? normalize_angle_2pi(seg.end_angle-seg.start_angle) : -normalize_angle_2pi(seg.start_angle-seg.end_angle)
						snap_candidate(s,mouse,c+rotate_vec2_cw_deg(a-c,-span*90/math.PI),&best)
					}
					d := mouse-c
					r := math.hypot(d.x,d.y)
					if edge && r > 1e-7 && (circle || angle_in_arc_sweep(seg.start_angle,seg.end_angle,deg*math.PI/180-math.atan2(d.y,d.x),seg.is_ccw != 0)) {
						snap_candidate(s,mouse,c+d*(seg.radius/r),&best,{-d.y,d.x})
					}
				}
			}
		}
	}
	// Stable document order preserves tie-breaking for coincident candidates.
	near := make([dynamic]int,context.temp_allocator)
	draw_near_slots(vs,mouse,best,&near)
	slice.sort(near[:])
	for idx in near {
		ac := vs.curves[idx]
		if vs.warp.owner != 0 && ac.parent_id == vs.warp.owner { continue }
		if ac.group != 0 { continue }
		c := art_to_draw(vs,&ac)
		if s.stage == .Origin {
			if app.draw.tool == .Nodes {
				if c.nodes == 0 { continue }
				for pt, j in draw_points(c) {
					if c.nodes & (u8(1)<<uint(j)) != 0 { snap_candidate(s, mouse, pt, &best) }
				}
				if !c.selected && c.nodes & 3 != 3 { continue }
			} else if !art_in_transform(&ac) { continue }
		}
		if c.kind == .Line {
			snap_line(s, mouse, c.a, c.b, &best, edge)
		} else {
			snap_candidate(s, mouse, c.a, &best)
			snap_candidate(s, mouse, c.b, &best)
			snap_candidate(s, mouse, draw_eval(c, 0.5), &best)
			if c.kind == .Circle { snap_candidate(s, mouse, c.u, &best) }
			if edge {
				t := draw_near(c, mouse)
				pt := draw_eval(c, t)
				dir := draw_perp(pt - c.u)
				if c.kind == .Cubic {
					u := 1 - t
					dir = u*u*(c.u - c.a) + 2*u*t*(c.v - c.u) + t*t*(c.b - c.v)
				}
				snap_candidate(s, mouse, pt, &best, dir)
			}
		}
	}
	if app.studio == .Instructions && s.stage == .Target {
		instr_snap_layout(&app.instr,mouse,s,&best,true)
	}
	if s.stage == .Target && rot {
		ref := s.reference-s.origin
		d := (s.found ? s.hit : mouse)-s.origin
		if s.found && s.direction != {} {
			d = s.direction
			if ref.x*d.x+ref.y*d.y < 0 { d = -d }
		}
		if math.hypot(d.x,d.y) < 1e-7 { return }
		angle := normalize_deg_180((math.atan2(d.y,d.x)-math.atan2(ref.y,ref.x))*180/math.PI)
		if app.preview.gpu_active { app.preview.angle_deg = angle } else { app_apply_vector_rotation_delta(app, angle) }
		if input.mouse_left_dn { canvas_finish(app,true) }
		return
	}
	if !input.mouse_left_dn || !s.found { return }
	if canvas_snap_pick(s,&app.gesture,rot) {
		app.vec_axis_lock = .None
		app_update_vector_transform(app,input.mouse_pos,false,false,s.hit,true)
		canvas_finish(app,true)
	} else if s.stage == .Pivot && app.draw.tool == .Nodes { app.vec_edit_base.p = s.origin }
}

app_capture_nodes :: proc(app: ^App_State) -> []int {
	vs := canvas_space(app)
	if app.vec_edit_slots.allocator.procedure == nil {
		app.vec_edit_slots = make([dynamic]int,app.allocator)
	}
	app.vec_edit_revision = vs.revision
	contour_table_sync(vs)
	clear(&app.vec_edit_slots)
	append(&app.vec_edit_slots,..vs.contours.selected[:])
	return app.vec_edit_slots[:]
}

app_begin_vector_transform :: proc(app: ^App_State, mouse_pos: Vec2, ephemeral: bool = false, mode: Vec_Transform_Mode = .Move) {
	vs := canvas_space(app)
	nodes := app.draw.tool == .Nodes
	scale_text := !nodes && mode == .Spacing && selected_text(app) != nil
	if !nodes {
		sel := app_selection(app)
		if (mode == .Rotate ? Item_Capability.Rotatable : Item_Capability.Movable) not_in sel.all_capabilities { return }
		if mode == .Spacing && !scale_text && !path_scale_active(app) && !can_space(sel) { return }
	}
	count := 0
	pivot := Vec2_f64{}
	app.profiler.gesture = {}
	if nodes {
		app.vec_grab_mm = vector_screen_to_mm(vs,app_vector_rect_or_default(app),mouse_pos)
		n,b,_ := draw_node_bounds(vs,gesture=&app.profiler.gesture,grab=&app.vec_grab_mm,slots=app_capture_nodes(app))
		count,pivot = n,(b.min+b.max)*0.5
		app.vec_edit_base = {action=.Transform,p=pivot,scale=1}
		app.draw.preview = {}
		for &it in vs.items { it.in_transform = false }
		clear(&vs.item_tx)
		clear(&vs.curve_tx)
	} else {
		if mode != .Move {
			ok: bool
			pivot,ok = app_selection_midpoint(app)
			if !ok { return }
		}
		count = app_compute_transform_participants(app,mode == .Spacing)
	}
	if count == 0 || (mode == .Spacing && count < 2 && !scale_text && !path_scale_active(app)) {
		clear(&app.vec_edit_slots)
		clear(&vs.item_tx)
		clear(&vs.curve_tx)
		clear(&vs.node_tx)
		if nodes { app_set_status(app,"Select editable geometry to transform") }
		return
	}
	vr := app_vector_rect_or_default(app)
	cur_mm := vector_screen_to_mm(vs, vr, mouse_pos)
	if !nodes && mode == .Spacing { activate_participants(vs) }
	if !nodes {
		for tx in vs.item_tx {
			if app.profiler.gesture.x == 0 { app.profiler.gesture.y = int(vs.items[tx.index].id) }
			app.profiler.gesture.x += 1
		}
		for tx in vs.curve_tx {
			if app.profiler.gesture.x == 0 { app.profiler.gesture.y = int(vs.curves[tx.curve_idx].id) }
			app.profiler.gesture.x += 1
		}
	}
	app.vec_snap = {}
	app.vec_mode_key = 0
	gpu_active := !nodes && app.renderer.initialized
	if gpu_active {
		if len(vs.curve_tx) > 0 && mode == .Spacing {
			gpu_active = false
		}
		for tx in vs.item_tx {
			it := &vs.items[tx.index]
			if it.kind != .Label && flat_item_geometric_parent_idx(vs,it) >= 0 {
				gpu_active = false
				break
			}
		}
	}
	app.preview = Preview_Delta{
		kind       = mode == .Rotate ? .Rotate : (mode == .Spacing ? .Spacing : .Move),
		pivot_mm   = pivot,
		scale      = 1.0,
		gpu_active = gpu_active,
	}
	app.scaling_text = scale_text
	if scale_text { app.preview.gpu_active = false }
	app.renderer.vectors_valid = false
	app.vec_transform_active = true
	app.vec_transform_mode = mode
	app.vec_original_mode = mode
	app.vec_axis_lock = .None
	app.vec_transform_ephemeral = ephemeral
	canvas_gesture_begin(&app.gesture,cur_mm,pivot)
	app.vec_rot_align = Vec_Rot_Align_State{}
	app.spacing_equal,app.spacing_group = false,false
	app.spacing_groups = 0
	if mode == .Spacing && !nodes && !scale_text { prepare_spacing_origins(vs) }
}

app_transform_midpoint :: proc(app: ^App_State) -> (Vec2_f64,bool) {
	vs := canvas_space(app)
	if app.draw.tool != .Nodes { return app_selection_midpoint(app) }
	_,b,ok := draw_node_bounds(vs,app.draw.preview,slots=app.vec_edit_slots[:])
	return (b.min+b.max)*0.5,ok
}

// Items have mutable sub-origins. Edit geometry stays immutable until confirm,
// so accumulate each sub-mode in a single rigid transform instead.
app_rebase_transform :: proc(app: ^App_State) {
	if app.draw.tool == .Nodes {
		if app.draw.preview.action == .Transform { app.vec_edit_base = app.draw.preview }
		app.draw.snapped = false
		return
	}
	for &tx in app.vector_space.item_tx {
		it := &app.vector_space.items[tx.index]
		tx.base,tx.base_angle = it.pos_mm,it.rot_deg
	}
	for &tx in app.vector_space.curve_tx {
		art_rebase_transform(&app.vector_space,&tx)
	}
}

app_set_vector_rotation :: proc(app: ^App_State, want_rotating: bool, mouse_pos: Vec2) {
	vs := canvas_space(app)
	if !app.vec_transform_active || (app.vec_transform_mode == .Rotate) == want_rotating { return }
	resume_gpu := app.preview.gpu_active || app.vec_rot_align.resume_gpu
	app_materialize_preview(app, true)
	if !want_rotating && app.vec_rot_align.active {
		app_end_rot_edge_align(app)
	}
	app_rebase_transform(app)
	vr := app_vector_rect_or_default(app)
	cur_mm := vector_screen_to_mm(vs, vr, mouse_pos)
	app.vec_axis_lock = .None

	if want_rotating {
		pivot, ok := app_transform_midpoint(app)
		if !ok { return }
		app.vec_transform_mode = .Rotate
		app.vec_rot_pivot_mm = pivot
		d := cur_mm - pivot
		if math.hypot(d.x, d.y) > 1e-3 {
			app.vec_rot_prev_angle = math.atan2(d.y, d.x)
			app.vec_rot_angle_init = true
		} else {
			app.vec_rot_prev_angle = 0
			app.vec_rot_angle_init = false
		}
		app.vec_rot_accum_rad = 0
	} else {
		app.vec_transform_mode = .Move
		app.vec_transform_start_mm = cur_mm
	}
	app.preview = Preview_Delta{
		kind       = want_rotating ? .Rotate : .Move,
		pivot_mm   = app.vec_rot_pivot_mm,
		scale      = 1.0,
		gpu_active = resume_gpu,
	}
}

app_apply_vector_rotation_delta :: proc(app: ^App_State, applied_deg: f64, update_hosts := true) {
	app.preview.kind = .Rotate
	app.preview.angle_deg = applied_deg
	app.preview.pivot_mm = app.vec_rot_pivot_mm
	if app.draw.tool == .Nodes {
		base := app.vec_edit_base
		offset := base.p+base.drag-app.vec_rot_pivot_mm
		app.draw.preview = base
		app.draw.preview.angle += applied_deg
		app.draw.preview.drag += rotate_vec2_cw_deg(offset,applied_deg)-offset
		return
	}
	apply_rigid_transform(&app.vector_space,{kind=.Rotate,pivot_mm=app.vec_rot_pivot_mm,angle_deg=applied_deg})
	if update_hosts { vector_update_hosts(&app.vector_space, true) }
}

app_begin_rot_edge_align :: proc(app: ^App_State) {
	vs := canvas_space(app)
	if !app.vec_transform_active || app.vec_transform_mode != .Rotate { return }
	resume := app.preview.gpu_active
	app_materialize_preview(app, true)
	app_rebase_transform(app)
	app.vec_rot_accum_rad = 0
	app.vec_rot_angle_init = false
	app.preview.angle_deg = 0
	app.vec_rot_align = Vec_Rot_Align_State{active = true, resume_gpu = resume}
	// Selection and item order are fixed for the duration of the hold.
	indices := &app.vector_cache.align_items
	if indices.allocator.procedure == nil { indices^ = make([dynamic]int,vs.allocator) }
	clear(indices)
	for &it,i in vs.items {
		if it.kind != .Part || !it.in_transform { continue }
		append(indices,i)
	}
	for &c, ci in vs.curves {
		if c.group != 0 { continue }
		if app.draw.tool == .Nodes {
			if c.nodes & 3 != 3 { continue }
		} else if !art_in_transform(&c) { continue }
		append(indices, -(ci + 1))
	}
	app.renderer.vectors_valid = false
	app.vec_align.suppressed_until_up = true
}

app_update_rot_edge_align :: proc(app: ^App_State, mouse_pos: Vec2) {
	vs := canvas_space(app)
	if !app.vec_transform_active || app.vec_transform_mode != .Rotate || !app.vec_rot_align.active { return }
	vr := app_vector_rect_or_default(app)
	cur_mm := vector_screen_to_mm(vs, vr, mouse_pos)
	hit_tol_mm := f64(14.0 / max(vs.zoom, 0.01))

	pp := &vs.proj_pool
	best_dist := hit_tol_mm + 1.0
	best_p0, best_p1: Vec2_f64
	found := false

	for idx in app.vector_cache.align_items {
		if idx < 0 {
			c := path_preview(art_to_draw(vs,&vs.curves[-(idx + 1)]), app.draw.preview)
			if c.kind != .Line || draw_len(c.a-c.b) < 1e-3 { continue }
			if d := point_to_segment_dist2d(cur_mm,c.a,c.b); d <= hit_tol_mm && d < best_dist {
				best_dist,best_p0,best_p1,found = d,c.a,c.b,true
			}
			continue
		}
		it := &vs.items[idx]
		slot := proj_pool_slot(pp, it.proj_id)
		if slot < 0 { continue }
		pb := pp.bboxes[slot]
		base_pos, base_rot := flat_item_world_pose(vs, it)
		half := (pb.max-pb.min)*0.5
		distance := cur_mm-(base_pos+half)
		reach := half.x+half.y+best_dist
		if math.abs(distance.x) > reach || math.abs(distance.y) > reach { continue }
		local := snap_local_mouse(distance,base_rot,pb)
		ls := int(pp.loop_start[slot])
		lc := int(pp.loop_count[slot])
		for li in 0 ..< lc {
			lp := pp.loops[ls + li]
			ss := int(lp.seg_start)
			for si in 0 ..< int(lp.seg_count) {
				seg := &pp.segs[ss + si]
				if Proj_Seg_Kind(seg.kind) != .Line { continue }
				if snap_line_outside(local,seg.p0,seg.p1,best_dist+1e-8) { continue }
				p0 := flat_map_point_sheet_mm(base_pos, base_rot, pb, seg.p0)
				p1 := flat_map_point_sheet_mm(base_pos, base_rot, pb, seg.p1)
				if math.hypot(p1.x - p0.x, p1.y - p0.y) < 1e-3 { continue }
				d := point_to_segment_dist2d(cur_mm, p0, p1)
				if d <= hit_tol_mm && d < best_dist {
					best_dist = d
					best_p0 = p0
					best_p1 = p1
					found = true
				}
			}
		}
	}

	canvas_align_edge(app,best_p0,best_p1,found)
}

canvas_align_edge :: proc(app: ^App_State,best_p0,best_p1: Vec2_f64,found: bool) {
	if found {
		dv := best_p1 - best_p0
		ang_deg := math.atan2(dv.y, dv.x) * (180.0 / math.PI)
		quad := int(math.round(ang_deg / 90.0))
		target_deg := f64(quad) * 90.0
		delta_deg := normalize_deg_180(target_deg - ang_deg)
		app.vec_rot_align.has_edge = true
		app.vec_rot_align.target_horiz = (quad % 2 == 0)
		app.vec_rot_align.delta_deg = delta_deg
		app.vec_rot_align.orig_p0_mm = best_p0
		app.vec_rot_align.orig_p1_mm = best_p1
		app.vec_rot_align.edge_p0_mm = app.vec_rot_pivot_mm + rotate_vec2_cw_deg(best_p0 - app.vec_rot_pivot_mm, delta_deg)
		app.vec_rot_align.edge_p1_mm = app.vec_rot_pivot_mm + rotate_vec2_cw_deg(best_p1 - app.vec_rot_pivot_mm, delta_deg)
	} else {
		app.vec_rot_align.has_edge = false
		app.vec_rot_align.delta_deg = 0
	}
}

app_end_rot_edge_align :: proc(app: ^App_State) {
	if !app.vec_rot_align.active { return }
	app.renderer.vectors_valid = false
	if app.vec_rot_align.has_edge {
		app_apply_vector_rotation_delta(app, app.vec_rot_align.delta_deg)
	}
	app_rebase_transform(app)
	app.vec_rot_accum_rad = 0
	app.vec_rot_angle_init = false
	app.preview.angle_deg = 0
	app.vec_rot_align = Vec_Rot_Align_State{}
}

// Rebuild clusters only on a mode change. Mouse motion is affine in scale.
app_prepare_spacing :: proc(app: ^App_State) {
	vs := &app.vector_space
	app.preview.gpu_active = false
	app.renderer.vectors_valid = false
	app.spacing_groups = 0
	Unit :: struct { b: BBox2_f64, idx, root, members: int, start: f64 }
	items := make([]Unit,len(vs.item_tx),context.temp_allocator)
	for tx in vs.item_tx { vs.items[tx.index].pos_mm = tx.base }
	for tx,i in vs.item_tx {
		it := &vs.items[tx.index]
		b,ok := flat_item_world_bbox_mm(vs,it)
		if !ok { b.min = flat_item_world_center_mm(vs,it); b.max = b.min }
		items[i] = {b,tx.index,i,1,b.min.x}
	}
	n := len(items)
	if n == 0 { return }
	less :: proc(a,b: Unit) -> bool { return a.start == b.start ? a.idx < b.idx : a.start < b.start }
	if app.spacing_group {
		slice.sort_by(items,less)
		for &a,i in items { a.root = i }
		for &a,i in items {
			it := &vs.items[a.idx]
			if it.kind != .Part { continue }
			for &b in items[i+1:] {
				if b.start > a.b.max.x+10 { break }
				other := &vs.items[b.idx]
				if other.kind != .Part || it.proj_id != other.proj_id || it.token_str_id != other.token_str_id { continue }
				s,t := a.b.max-a.b.min,b.b.max-b.b.min
				near := min(10.0,0.25*min(s.x,s.y,t.x,t.y))
				dx := max(0.0,b.start-a.b.max.x)
				dy := max(0.0,b.b.min.y-a.b.max.y,a.b.min.y-b.b.max.y)
				if dx*dx+dy*dy > near*near { continue }
				r,q := a.root,b.root
				for items[r].root != r { r = items[r].root }
				for items[q].root != q { q = items[q].root }
				items[max(r,q)].root = min(r,q)
			}
		}
	}
	for &a,i in items {
		a.root = items[a.root].root
		if a.root == i { continue }
		u := &items[a.root]
		init := true
		bbox2_expand_point(&u.b,a.b.min,&init)
		bbox2_expand_point(&u.b,a.b.max,&init)
		u.members += 1
	}
	units := make([]Unit,n,context.temp_allocator)
	centers: BBox2_f64
	init := false
	count := 0
	for a,i in items {
		if a.root != i { continue }
		if a.members > 1 { app.spacing_groups += 1 }
		bbox2_expand_point(&centers,(a.b.min+a.b.max)*0.5,&init)
		units[count] = a
		count += 1
	}
	units = units[:count]
	span := centers.max-centers.min
	app.spacing_axis = app.vec_axis_lock
	if app.spacing_axis == .None { app.spacing_axis = span.x >= span.y ? .X : .Y }
	k := app.spacing_axis == .X ? 0 : 1
	width := f64(0)
	for &u in units {
		u.start = u.b.min[k]
		width += u.b.max[k]-u.start
	}
	slice.sort_by(units,less)
	left,last := units[0].start,units[count-1]
	gap := (last.b.max[k]-left-width)/f64(max(1,count-1))
	cursor := left
	for u,i in units {
		it := &vs.item_tx[vs.items[u.idx].tx]
		it.spacing_shift = {}
		it.spacing_rate = (u.b.min+u.b.max)*0.5-app.vec_rot_pivot_mm
		if app.spacing_equal && count > 1 {
			it.spacing_shift[k] = cursor-u.start
			it.spacing_rate = {}
			first_c := (left+units[0].b.max[k])*0.5
			last_c := (last.start+last.b.max[k])*0.5
			it.spacing_rate[k] = first_c-app.vec_rot_pivot_mm[k]+(last_c-first_c)*f64(i)/f64(count-1)
			cursor += u.b.max[k]-u.start+gap
		} else {
			if app.vec_axis_lock == .X { it.spacing_rate.y = 0 }
			if app.vec_axis_lock == .Y { it.spacing_rate.x = 0 }
		}
	}
	for a in items {
		it,root := &vs.item_tx[vs.items[a.idx].tx],&vs.item_tx[vs.items[items[a.root].idx].tx]
		it.spacing_shift,it.spacing_rate = root.spacing_shift,root.spacing_rate
	}
	if !app.spacing_equal && !app.spacing_group { prepare_spacing_origins(vs) }
	apply_spacing(app)
	vector_update_hosts(vs,true)
}

app_update_vector_transform :: proc(app: ^App_State, mouse_pos: Vec2, shift_held: bool, freeze_rot_angle: bool, exact := Vec2_f64{}, use_exact := false, free := false) {
	vs := canvas_space(app)
	if !app.vec_transform_active { return }
	vr := app_vector_rect_or_default(app)
	cur_mm := use_exact ? exact : vector_screen_to_mm(vs, vr, mouse_pos)

	switch app.vec_transform_mode {
	case .Rotate:
		applied_deg := canvas_value(&app.gesture,canvas_angle(&app.gesture,cur_mm,freeze_rot_angle,shift_held == (app.draw.tool == .Nodes)))
		app.preview = Preview_Delta{kind = .Rotate, angle_deg = applied_deg, pivot_mm = app.vec_rot_pivot_mm, gpu_active = app.preview.gpu_active}
		if app.preview.gpu_active { return }
		app_apply_vector_rotation_delta(app, applied_deg)
		return
	case .Move:
		axis := app.vec_axis_lock
		locked := shift_held && axis == .None
		delta_mm := canvas_translation(&app.gesture,cur_mm,locked)
		if app.draw.tool == .Nodes {
			app.draw.snapped = false
			if (app.draw.dragging || vs.warp.owner != 0) && !free && !use_exact && app.gesture.entry.len == 0 {
				// Snap the picked control, preserving its grab offset and all relative positions.
				anchor := app.vec_transform_start_mm
				best := f64(1e30)
				if e := &vs.warp; e.owner != 0 {
					for i in 0 ..< warp_count(&e.mesh) {
						if !e.selected[i] { continue }
						pt := warp_control(e,i,app.vec_edit_base)
						if d := draw_len(pt-app.vec_transform_start_mm); d < best { best,anchor = d,pt }
					}
				} else {
					anchor = draw_transform_point(app.vec_grab_mm,app.vec_edit_base)
				}
				to := anchor+delta_mm
				snap := draw_snap(vs,to,true)
				if app.studio == .Instructions {
					radius := snap == to ? 10.0/f64(max(vs.zoom,0.01)) : draw_len(snap-to)
					layout := Vector_Snap{stage=.Target}
					instr_snap_layout(&app.instr,to,&layout,&radius,true)
					if layout.found { snap = layout.hit }
				}
				if snap != to && (!locked || draw_on_ray(snap-anchor,delta_mm)) {
					delta_mm = locked ? draw_lock_delta(snap-anchor) : snap-anchor
					snap = anchor+delta_mm
					if axis == .X { snap.y = anchor.y }
					if axis == .Y { snap.x = anchor.x }
					app.draw.snapped,app.draw.snap_point = true,snap
				}
			}
		}
		delta_mm = canvas_move(delta_mm,axis,false)
		if app.draw.tool == .Nodes {
			app.draw.preview = app.vec_edit_base
			app.draw.preview.drag += delta_mm
			app.draw.preview.join_endpoint = app.draw.snapped
			app.draw.preview.snap_point = app.draw.snap_point
			return
		}
		app.preview = Preview_Delta{kind = .Move, delta_mm = delta_mm, axis = axis, gpu_active = app.preview.gpu_active}
		if app.preview.gpu_active { return }
		apply_rigid_transform(vs,app.preview)
	case .Spacing:
		scale := canvas_value(&app.gesture,canvas_ratio(&app.gesture,cur_mm),true)
		app.preview = Preview_Delta{kind = .Spacing, pivot_mm = app.vec_rot_pivot_mm, scale = scale, axis = app.vec_axis_lock, gpu_active = app.preview.gpu_active}
		if app.scaling_text {
			if it := selected_text(app); it != nil {
				app.preview.scale = max(scale,1.0/it.text_height_mm)
			}
			return
		}
		if app.draw.tool == .Nodes || path_scale_active(app) {
			app.draw.preview = {action=.Transform,p=app.vec_rot_pivot_mm,scale=max(1e-6,scale),axis=app.vec_axis_lock,whole=app.draw.tool != .Nodes}
			return
		}
		if app.preview.gpu_active { return }
		apply_spacing(app)
	}
	vector_update_hosts(vs, true)
}

// Preview poses stay in the shader until commit or a tool needs world coordinates.
app_materialize_preview :: proc(app: ^App_State, committing := false) {
	if !app.preview.gpu_active { return }
	app.preview.gpu_active = false
	app.renderer.vectors_valid = false
	if app.vec_transform_mode == .Rotate {
		app_apply_vector_rotation_delta(app, app.preview.angle_deg, !committing)
		return
	}
	if app.vec_transform_mode == .Move {
		apply_rigid_transform(&app.vector_space,app.preview)
		return
	}
	apply_spacing(app)
}

// Finish only after the caller has committed or restored the captured data.
app_reset_transform :: proc(app: ^App_State) {
	vs := canvas_space(app)
	app.vec_transform_active,app.vec_transform_ephemeral,app.scaling_text = false,false,false
	app.vec_mode_key,app.vec_transform_mode,app.vec_original_mode = 0,.Move,.Move
	app.vec_axis_lock,app.vec_snap,app.vec_rot_align = .None,{},{}
	clear(&app.vec_edit_slots)
	clear(&vs.node_tx)
	app_preview_clear(app)
}

app_confirm_vector_transform :: proc(app: ^App_State) {
	vs := canvas_space(app)
	if !app.vec_transform_active { return }
	app.draw.dragging,app.draw.snapped = false,false
	if app.scaling_text {
		scale := app.preview.scale
		app_reset_transform(app)
		if it := selected_text(app); it != nil {
			it.in_transform = false
			clear(&vs.item_tx)
			_ = app_execute_command(app,Cmd_Set_Label_Height{item_id=it.id,text_height_mm=it.text_height_mm*scale,centered=true})
		}
		return
	}
	if app.draw.tool == .Nodes || app.draw.preview.whole {
		if app.vec_rot_align.active { app_end_rot_edge_align(app) }
		app.vec_snap = {}
		if app.vec_transform_ephemeral || app.draw.preview.whole {
			for &it in vs.items { it.in_transform,it.ephemeral,it.prev_selected = false,false,false }
			for &c in vs.curves { art_set_in_transform(&c, false); art_set_ephemeral(&c, false); art_set_prev_selected(&c, false) }
		}
		clear(&vs.item_tx)
		clear(&vs.curve_tx)
		// Keep captured node slots until the command has consumed them.
		app.vec_transform_active = false
		if app.draw.preview.action == .Transform { _ = app_execute_command(app,app.draw.preview) }
		app_reset_transform(app)
		app.draw.preview = {}
		return
	}
	// Rigid transforms preserve containment when all sheets and parts move together.
	whole_move := app.preview.gpu_active && app.vec_transform_mode != .Spacing && !app.vec_transform_ephemeral
	app_materialize_preview(app, true)
	if !app.vec_transform_active { return }
	app.vec_mode_key = 0
	app.vec_snap = {}
	if app.vec_rot_align.active {
		app_end_rot_edge_align(app)
	}
	if whole_move {
		for &it in vs.items {
			if (it.kind == .Part || it.kind == .Sheet) && !it.in_transform { whole_move = false; break }
		}
	}
	commit,changed := capture_transform(app,app.vec_transform_ephemeral)
	commit.whole_move = whole_move
	app_reset_transform(app)
	if !changed {
		clear(&app.pending_undo_deltas)
		return
	}
	_ = app_execute_command(app,commit)
}

app_cancel_vector_transform :: proc(app: ^App_State) {
	app.selection.valid = false
	app.scaling_text = false
	unchanged := (app.preview.gpu_active || app.draw.tool == .Nodes) && !app.vec_transform_ephemeral
	clear(&app.vec_edit_slots)
	app_preview_clear(app)
	app.draw.preview,app.draw.dragging,app.draw.snapped = {},false,false
	if !app.vec_transform_active { return }
	app.vec_mode_key = 0
	app.vec_snap = {}
	if app.vec_transform_ephemeral {
		for i := len(app.vector_space.items) - 1; i >= 0; i -= 1 {
			if app.vector_space.items[i].ephemeral {
				flat_item_destroy(&app.vector_space.items[i], app.vector_space.allocator)
				ordered_remove(&app.vector_space.items, i)
			}
		}
		for i := len(app.vector_space.curves) - 1; i >= 0; i -= 1 {
			if art_ephemeral(&app.vector_space.curves[i]) {
				ordered_remove(&app.vector_space.curves, i)
			}
		}
		app.vector_space.selected_item = FLAT_ITEM_NONE
		for &it in app.vector_space.items {
			it.selected = it.prev_selected
			it.prev_selected = false
			it.in_transform = false
			it.ephemeral = false
			if it.selected {
				app.vector_space.selected_item = it.id
			}
		}
		for &c in app.vector_space.curves {
			sel := art_prev_selected(&c)
			art_set_selected(&c, sel)
			art_set_prev_selected(&c, false)
			art_set_in_transform(&c, false)
			art_set_ephemeral(&c, false)
			if sel { app.vector_space.selected_item = c.id }
		}
		clear(&app.vector_space.item_tx)
		clear(&app.vector_space.curve_tx)
		draw_adopt_strokes(app)
		vector_index_items(&app.vector_space)
		if app.vector_space.effect_id != 0 { _ = effect_refresh(app) }
		app_set_status(app, "Cancelled")
	} else if app.draw.tool != .Nodes {
		vs := &app.vector_space
		for tx in vs.item_tx {
			it := &vs.items[tx.index]
			it.pos_mm,it.rot_deg,it.label_anchor = tx.original,tx.angle,tx.anchor
			it.in_transform = false
		}
		for &tx in vs.curve_tx {
			art_restore_origin(vs,&tx)
			art_set_in_transform(&vs.curves[tx.curve_idx],false)
		}
		clear(&vs.node_tx)
		clear(&app.vector_space.item_tx)
		clear(&app.vector_space.curve_tx)
	}
	app_reset_transform(app)
	if !unchanged { app.vector_space.revision += 1; vector_refresh_ids(&app.vector_space) }
}

ALIGN_DEADZONE_PX :: f32(12.0)

align_mode_label :: proc(m: Align_Mode) -> string {
	switch m {
	case .None:     return "None"
	case .Left:     return "Left"
	case .Right:    return "Right"
	case .Top:      return "Top"
	case .Bottom:   return "Bottom"
	case .Center_H: return "Center Horizontally"
	case .Center_V: return "Center Vertically"
	}
	return "None"
}

app_begin_vector_align :: proc(app: ^App_State, mouse_pos: Vec2, center_mode: bool) {
	vs := canvas_space(app)
	ref_b: BBox2_f64
	ok := false
	if app.draw.tool == .Nodes {
		n,b,_ := draw_node_bounds(vs,slots=app_capture_nodes(app))
		ref_b,ok = b,n >= 2
	} else {
		ref_b,ok = alignment_reference(app)
	}
	if !ok {
		clear(&app.vec_edit_slots)
		if app.draw.tool == .Nodes { app_set_status(app,"Select two or more points to align") }
		else { app_set_status(app, "Align: select 2+ items or a Part/Label inside a parent/Sheet") }
		return
	}
	if app.draw.tool != .Nodes { app_compute_transform_participants(app,true) }
	app.gesture = {}
	app.vec_lmb_down = false
	app.design_lmb_down = false
	app.vec_align = Vec_Align_State{
		active       = true,
		center_mode  = center_mode,
		mode         = .None,
		start_px     = mouse_pos,
		ref_bbox_mm  = ref_b,
		has_ref_bbox = true,
	}
}

app_update_vector_align :: proc(app: ^App_State, mouse_pos: Vec2, center_mode: bool) {
	if !app.vec_align.active { return }
	d_px := mouse_pos - app.vec_align.start_px
	new_mode := canvas_align_mode(d_px,center_mode)
	if new_mode != app.vec_align.mode || center_mode != app.vec_align.center_mode {
		app.vec_align.center_mode = center_mode
		app.vec_align.mode = new_mode
		if app.draw.tool == .Nodes {
			b := app.vec_align.ref_bbox_mm
			app.draw.preview = {action=.Transform,p=b.min,drag=b.max,align=new_mode,scale=1}
			app.vec_align.moved_any = new_mode != .None
		} else if new_mode != .None {
			app.vec_align.moved_any = alignment_offsets(app,new_mode,app.vec_align.ref_bbox_mm) > 0
		} else {
			app.vec_align.moved_any = false
		}
	}
}

app_confirm_vector_align :: proc(app: ^App_State, suppress_until_up: bool) {
	if !app.vec_align.active { return }
	if app.draw.tool == .Nodes {
		if app.vec_align.moved_any { _ = app_execute_command(app,app.draw.preview) }
		app.draw.preview = {}
	} else if app.vec_align.mode != .None && app.vec_align.moved_any {
		_ = app_execute_command(app,Cmd_Align_Selected_Flats{mode=app.vec_align.mode})
	}
	app_end_vector_align(app,suppress_until_up)
}

app_end_vector_align :: proc(app: ^App_State,suppress_until_up: bool) {
	app.vec_align = {suppressed_until_up=suppress_until_up}
	clear(&app.vec_edit_slots)
	clear(&app.vector_space.item_tx)
	clear(&app.vector_space.curve_tx)
	clear(&app.vector_space.node_tx)
	app.draw.preview = {}
}

app_cancel_vector_align :: proc(app: ^App_State, suppress_until_up: bool) {
	if !app.vec_align.active { return }
	app_end_vector_align(app,suppress_until_up)
	app_set_status(app, "Align cancelled")
}

pattern_axis_extent_mm :: proc(bbox: BBox2_f64, unit_dir: Vec2_f64) -> f64 {
	w := max(f64(0.0), bbox.max.x - bbox.min.x)
	h := max(f64(0.0), bbox.max.y - bbox.min.y)
	return w * math.abs(unit_dir.x) + h * math.abs(unit_dir.y)
}

pattern_max_count_for_axis :: proc(app: ^App_State, other_count: int) -> int {
	oc := max(other_count, 1)
	max_c := min(PATTERN_MAX_AXIS_COUNT, PATTERN_MAX_TOTAL_CELLS / oc)
	include, any_sel := vector_space_collect_include_mask(&app.vector_space, context.temp_allocator)
	if !any_sel { return 1 }

	sheet_cnt := 0
	for it, i in app.vector_space.items {
		if include[i] && it.kind == .Sheet { sheet_cnt += 1 }
	}
	if sheet_cnt > 0 {
		used_cnt := 0
		for it in app.vector_space.items {
			if it.kind == .Sheet && int(it.sheet_rank) < MAX_SHEET_COUNT { used_cnt += 1 }
		}
		free_cnt := max(0, MAX_SHEET_COUNT - used_cnt)
		max_cells := 1 + free_cnt / sheet_cnt
		max_c = min(max_c, max_cells / oc)
	}
	return max(1, max_c)
}

app_pattern_recalc_axis_step :: proc(app: ^App_State, axis: u8) {
	p := &app.vec_pattern
	dir := axis == 0 ? p.dir_1 : p.dir_2
	step := axis == 0 ? &p.step_1_mm : &p.step_2_mm
	extent := pattern_axis_extent_mm(p.base_bbox_mm, dir)
	typed := axis == 0 ? p.has_typed_1 : p.has_typed_2
	mag: f64
	if typed {
		value := axis == 0 ? p.typed_val_1_mm : p.typed_val_2_mm
		count := axis == 0 ? p.count_1 : p.count_2
		mag = p.distribute_mode ? value / f64(max(count-1,1)) : extent + value
		step^ = dir * mag
	} else {
		mag = draw_len(step^)
	}
	if axis == 0 {
		p.gap_1_mm = mag - extent
	} else {
		p.gap_2_mm = mag - extent
	}
}

app_begin_vector_pattern :: proc(app: ^App_State, mouse_pos: Vec2) {
	if .Duplicable not_in app_selection(app).all_capabilities { return }
	include, include_curves, any_sel := vector_space_collect_include_masks(&app.vector_space, context.temp_allocator)
	if !any_sel {
		app_set_status(app, "Pattern: select item(s) in Arrange first")
		return
	}
	if pattern_max_count_for_axis(app, 1) < 2 {
		app_set_status(app, "Pattern failed: sheet limit reached")
		return
	}
	base_bbox, init := vector_pattern_bounds(&app.vector_space, include, include_curves)
	if !init { return }

	vr := app_vector_rect_or_default(app)
	start_mm := vector_screen_to_mm(&app.vector_space, vr, mouse_pos)
	ext1 := pattern_axis_extent_mm(base_bbox, {1, 0})
	ext2 := pattern_axis_extent_mm(base_bbox, {0, 1})
	app.vec_lmb_down = false
	app.design_lmb_down = false
	app.vec_pattern = Vec_Pattern_State{
		active         = true,
		rectangular    = false,
		active_axis    = 0,
		axis_start_mm  = start_mm,
		base_bbox_mm   = base_bbox,
		base_center_mm = (base_bbox.min + base_bbox.max) * 0.5,
		count_1        = 2,
		dir_1          = {1, 0},
		gap_1_mm       = 5.0,
		step_1_mm      = {ext1 + 5.0, 0},
		count_2        = 1,
		dir_2          = {0, 1},
		gap_2_mm       = 5.0,
		step_2_mm      = {0, ext2 + 5.0},
	}
}

app_update_vector_pattern :: proc(app: ^App_State, mouse_pos: Vec2, alt_held: bool) {
	if !app.vec_pattern.active { return }
	p := &app.vec_pattern
	vr := app_vector_rect_or_default(app)
	cur_mm := vector_screen_to_mm(&app.vector_space, vr, mouse_pos)
	raw := cur_mm - p.axis_start_mm
	zoom := max(f64(app.vector_space.zoom), 0.01)
	first := p.active_axis == 0
	dir := first ? p.dir_1 : p.dir_2
	locked := first ? p.dir_1_locked : p.dir_2_locked
	typed := first ? p.has_typed_1 : p.has_typed_2
	count := first ? p.count_1 : p.count_2
	step := first ? p.step_1_mm : p.step_2_mm

	drag := draw_len(raw) * zoom >= 6
	if alt_held && drag {
		increment := math.PI / 12
		angle := math.round(draw_angle(raw) / increment) * increment
		dir = {math.cos(angle), math.sin(angle)}
		locked = true
	} else if !locked && first && drag {
		if math.abs(raw.x) >= math.abs(raw.y) {
			dir = {raw.x >= 0 ? 1 : -1, 0}
		} else {
			dir = {0, raw.y >= 0 ? 1 : -1}
		}
	} else if !locked && !first {
		// An unlocked second axis only responds to perpendicular motion.
		perp := draw_perp(p.dir_1)
		d := draw_dot(raw, perp)
		drag = math.abs(d) * zoom >= 6
		if drag { dir = d >= 0 ? perp : -perp }
	}

	if first {
		p.dir_1, p.dir_1_locked = dir, locked
	} else {
		p.dir_2, p.dir_2_locked = dir, locked
	}
	if typed {
		app_pattern_recalc_axis_step(app, p.active_axis)
	} else {
		extent := pattern_axis_extent_mm(p.base_bbox_mm, dir)
		mag := draw_len(step)
		if drag {
			mag = max(0.0, draw_dot(raw,dir))
			if p.distribute_mode {
				mag /= f64(max(count-1,1))
			} else if math.abs(mag-extent)*zoom <= 6 {
				mag = extent
			}
		}
		if first {
			p.step_1_mm, p.gap_1_mm = dir*mag, mag-extent
		} else {
			p.step_2_mm, p.gap_2_mm = dir*mag, mag-extent
		}
	}
	if first && !p.dir_2_locked {
		perp := draw_perp(dir)
		p.dir_2 = draw_dot(p.dir_2,perp) < 0 ? -perp : perp
		if p.rectangular {
			mag := draw_len(p.step_2_mm)
			p.step_2_mm = p.dir_2 * mag
			p.gap_2_mm = mag - pattern_axis_extent_mm(p.base_bbox_mm, p.dir_2)
		}
	}
}

app_pattern_enter_or_toggle_rect :: proc(app: ^App_State, mouse_pos: Vec2) {
	if !app.vec_pattern.active { return }
	p := &app.vec_pattern
	vr := app_vector_rect_or_default(app)
	if !p.rectangular {
		if pattern_max_count_for_axis(app, p.count_1) < 2 {
			app_set_status(app, "Rectangular pattern unavailable (count/sheet limit)")
			return
		}
		p.rectangular = true
		p.active_axis = 1
		p.count_2 = 2
		p.dir_2 = Vec2_f64{-p.dir_1.y, p.dir_1.x}
		p.dir_2_locked = false
		ext2 := pattern_axis_extent_mm(p.base_bbox_mm, p.dir_2)
		p.gap_2_mm = 5.0
		p.step_2_mm = p.dir_2 * (ext2 + 5.0)
		p.has_typed_2 = false
		p.typed_val_2_mm = 0
	} else {
		p.active_axis = (p.active_axis == 0) ? 1 : 0
	}
	p.axis_start_mm = vector_screen_to_mm(&app.vector_space, vr, mouse_pos)
	p.num_len = 0
	p.num_is_count = false
}

app_pattern_adjust_count :: proc(app: ^App_State, delta: int) {
	if !app.vec_pattern.active || delta == 0 { return }
	p := &app.vec_pattern
	if p.active_axis == 0 {
		mx := pattern_max_count_for_axis(app, max(p.count_2, 1))
		p.count_1 = clamp(p.count_1 + delta, 2, max(mx, 2))
		app_pattern_recalc_axis_step(app, 0)
	} else {
		mx := pattern_max_count_for_axis(app, max(p.count_1, 1))
		p.count_2 = clamp(p.count_2 + delta, 1, max(mx, 1))
		if p.count_2 == 1 {
			p.rectangular = false
			p.active_axis = 0
			p.has_typed_2 = false
		} else {
			app_pattern_recalc_axis_step(app, 1)
		}
	}
}

app_pattern_toggle_distribute :: proc(app: ^App_State) {
	if !app.vec_pattern.active { return }
	p := &app.vec_pattern
	p.distribute_mode = !p.distribute_mode
	if p.has_typed_1 {
		ext1 := pattern_axis_extent_mm(p.base_bbox_mm, p.dir_1)
		if p.distribute_mode {
			p.typed_val_1_mm = (ext1 + p.typed_val_1_mm) * f64(max(p.count_1 - 1, 1))
		} else {
			p.typed_val_1_mm = (p.typed_val_1_mm / f64(max(p.count_1 - 1, 1))) - ext1
		}
		app_pattern_recalc_axis_step(app, 0)
	}
	if p.has_typed_2 {
		ext2 := pattern_axis_extent_mm(p.base_bbox_mm, p.dir_2)
		if p.distribute_mode {
			p.typed_val_2_mm = (ext2 + p.typed_val_2_mm) * f64(max(p.count_2 - 1, 1))
		} else {
			p.typed_val_2_mm = (p.typed_val_2_mm / f64(max(p.count_2 - 1, 1))) - ext2
		}
		app_pattern_recalc_axis_step(app, 1)
	}
}

app_pattern_apply_typed_buffer :: proc(app: ^App_State) {
	if !app.vec_pattern.active { return }
	p := &app.vec_pattern
	if p.num_len == 0 {
		if p.active_axis == 0 {
			p.has_typed_1 = false
		} else {
			p.has_typed_2 = false
		}
		return
	}
	txt := string(p.num_buf[:p.num_len])
	if txt[0] == '=' { txt = txt[1:] }
	if p.num_is_count {
		if v, ok := parse_length_mm(txt, p.num_original); ok && v >= 1 && v <= 1e9 && math.floor(v) == v {
			n := int(v)
			if p.active_axis == 0 {
				mx := pattern_max_count_for_axis(app, max(p.count_2, 1))
				p.count_1 = clamp(n, 2, max(mx, 2))
				app_pattern_recalc_axis_step(app, 0)
			} else {
				mx := pattern_max_count_for_axis(app, max(p.count_1, 1))
				p.count_2 = clamp(n, 1, max(mx, 1))
				if p.count_2 == 1 {
					p.rectangular = false
					p.active_axis = 0
				} else {
					app_pattern_recalc_axis_step(app, 1)
				}
			}
		}
		return
	}
	if mm, ok := parse_length_mm(txt, p.num_original); ok && math.abs(mm) <= 1e9 {
		if p.active_axis == 0 {
			p.has_typed_1 = true
			p.typed_val_1_mm = mm
			app_pattern_recalc_axis_step(app, 0)
		} else {
			p.has_typed_2 = true
			p.typed_val_2_mm = mm
			app_pattern_recalc_axis_step(app, 1)
		}
	}
}

app_confirm_vector_pattern :: proc(app: ^App_State) {
	if !app.vec_pattern.active { return }
	c1 := app.vec_pattern.count_1
	s1 := app.vec_pattern.step_1_mm
	c2 := app.vec_pattern.rectangular ? app.vec_pattern.count_2 : 1
	s2 := app.vec_pattern.rectangular ? app.vec_pattern.step_2_mm : Vec2_f64{0, 0}
	flip := app.vec_pattern.alternate_flip
	app.vec_pattern = Vec_Pattern_State{}
	_ = app_execute_command(app, Cmd_Pattern_Selected_Flats{
		alternate_flip = flip,
		count_1   = c1,
		step_1_mm = s1,
		count_2   = c2,
		step_2_mm = s2,
	})
}

app_cancel_vector_pattern :: proc(app: ^App_State) {
	if !app.vec_pattern.active { return }
	app.vec_pattern = Vec_Pattern_State{}
	app_set_status(app, "Pattern cancelled")
}

inspector_number :: proc(it: ^Flat_Item, field: Inspector_Field) -> (f64, bool) {
	#partial switch field {
	case .Pos_X: return it.pos_mm.x, it.kind != .Group
	case .Pos_Y: return it.pos_mm.y, it.kind != .Group
	case .Rot_Deg: return it.rot_deg, it.kind != .Group
	case .Sheet_W: return it.size_mm.x, it.kind == .Sheet
	case .Sheet_H: return it.size_mm.y, it.kind == .Sheet
	case .Label_Height: return it.text_height_mm, .Editable_Text in item_capabilities(it)
	}
	return 0, false
}

insp_instruction_length :: proc(field: Inspector_Field) -> bool {
	return field == .Arrow_Width || field == .Rope_Diameter || field == .Rope_Start || field == .Rope_End || field == .Xray_Intensity || field == .Map_Size
}

inspector_numeric :: proc(field: Inspector_Field) -> bool {
	return field != .Sheet_ID && field != .Label_Parent && field != .Label_Text
}

app_inspector_begin_edit :: proc(app: ^App_State, field: Inspector_Field, item_id: u32, initial: string) {
	app.font_menu_item = 0
	app.instr.editing_color = false
	app.inspector_edit.field = field
	app.inspector_edit.arrange_stamp = app.studio==.Arrange ? arrange_edit_stamp(app) : 0
	app.inspector_edit.item_id = item_id
	app.inspector_edit.input.multiline = field == .Label_Text
	numeric := inspector_numeric(field) && !insp_instruction_length(field)
	bulk := numeric && app.vector_space.warp.owner == 0 && app_selection(app).sel_cnt > 1
	ui_text_input_set(&app.inspector_edit.input, bulk ? "$" : initial)
	app.inspector_edit.input.mark = 0
	app.inspector_edit.input.cursor = app.inspector_edit.input.len
}

insp_length_command :: proc(field: Inspector_Field,id: u32,value: f64) -> Command {
	if field == .Map_Size {
		if !(value >= 10 && value <= 500) { return nil }
		return Cmd_Instr{action=.Map_Size,delta={f32(value),0,0}}
	}
	if field == .Xray_Intensity {
		if !(value >= 0 && value <= 200) { return nil }
		return Cmd_Instr{action=.Xray_Intensity,delta={f32(value),0,0}}
	}
	if field == .Rope_Start || field == .Rope_End {
		if !(value >= 0 && value <= 100) { return nil }
		return Cmd_Instr{action=.Rope_Point,id=field == .Rope_Start ? 5 : 6,delta={f32(value),0,0}}
	}
	if !(value > 0) { return nil }
	if field == .Arrow_Width { return Cmd_Instr{action=.Arrow_Width,id=id,delta={f32(value),0,0}} }
	return Cmd_Instr{action=.Rope_Point,id=4,delta={f32(value/2),0,0}}
}

app_inspector_command :: proc(app: ^App_State) -> Command {
	ed := &app.inspector_edit
	if ed.field == .None || !arrange_edit_current(app,ed.arrange_stamp) { return nil }
	if ed.field == .Entity_Property { return property_command(app,ui_text_input_str(&ed.input)) }

	txt := ui_text_input_str(&ed.input)
	if insp_instruction_length(ed.field) {
		s,id := &app.instr,ed.item_id
		old: f64
		if ed.field == .Map_Size {
			old = f64(s.map_percent)
		} else if ed.field == .Xray_Intensity {
			if int(id) >= len(s.details) || !xray_target(app,int(id)) { return nil }
			old = xray_intensity(s.details[id])
		} else if ed.field == .Arrow_Width {
			if int(id) >= len(s.objects) || s.objects[id].kind != .Arrow || !s.selected[instr_object_id(s.objects[id])] { return nil }
			old = instr_arrow(s.objects[id]).width
		} else {
			if !instr_has_rope(s) || s.rope_edit != int(id) { return nil }
			old = rope_property(s.details[id-1],ed.field)
		}
		if ed.field != .Xray_Intensity && txt == fmt.tprintf("%.2f",old) { return nil }
		value,valid := parse_length_mm(txt,old)
		if !valid { return nil }
		return insp_length_command(ed.field,id,value)
	}
	idx := vector_space_find_by_id(&app.vector_space, ed.item_id)
	if idx < 0 {
		cidx := vector_space_find_curve_by_id(&app.vector_space, ed.item_id)
		if cidx < 0 { return nil }
		c := &app.vector_space.curves[cidx]
		#partial switch ed.field {
		case .Pos_X, .Pos_Y, .Rot_Deg:
			if !art_selected(c) || txt == "$" { return nil }
			if app_selection(app).sel_cnt == 1 {
				frame := selected_path_frames(app)[0]
				if txt == fmt.tprintf("%.2f", path_number(frame, ed.field)) { return nil }
			}
			return Cmd_Edit_Selected{ed.field, txt}
		}
		return nil
	}
	it := &app.vector_space.items[idx]
	if app.vector_space.warp.owner == it.id && (ed.field == .Pos_X || ed.field == .Pos_Y) {
		_,b,ok := draw_node_bounds(&app.vector_space)
		if !ok { return nil }
		axis := ed.field == .Pos_X ? 0 : 1
		old := (b.min[axis]+b.max[axis])*0.5
		if txt == fmt.tprintf("%.3f",old) { return nil }
		expr := Number_Expr{strings.to_lower(txt,context.temp_allocator),old}
		value,valid := expr_value(&expr,0,0)
		if !valid || len(expr.rest) != 0 || !(math.abs(value) <= 1e9) { return nil }
		cmd := Cmd_Draw{action=.Transform,scale=1}
		cmd.drag[axis] = value-old
		return cmd
	}

	switch ed.field {
	case .Entity_Property, .None, .Arrow_Width, .Rope_Diameter, .Rope_Start, .Rope_End, .Xray_Intensity, .Map_Size:
	case .Pos_X, .Pos_Y, .Rot_Deg, .Sheet_W, .Sheet_H, .Label_Height:
		if !it.selected || txt == "$" { return nil }
		// Accepting the displayed value must preserve any hidden precision.
		if app_selection(app).sel_cnt == 1 {
			value, ok := inspector_number(it, ed.field)
			if ok && txt == fmt.tprintf("%.2f", value) { return nil }
		}
		return Cmd_Edit_Selected{ed.field, txt}
	case .Sheet_ID:
		if r, ok := sheet_str_to_rank(txt); ok {
			return Cmd_Set_Sheet_Rank{item_id = it.id, rank = r}
		}

	case .Label_Text:
		if it.selected && strings.trim_space(txt) != "" && (app_selection(app).sel_cnt>1 || txt != flat_item_name(&app.vector_space,it)) {
			return Cmd_Format_Text{content=fmt.tprintf("%s",txt)}
		}
	case .Label_Parent:
		t := strings.trim_space(txt)
		if t == "-" || t == "none" || t == "NONE" {
			return Cmd_Set_Flat_Parent{item_id = FLAT_ITEM_NONE, parent_id = FLAT_ITEM_NONE}
		} else if pid_num, ok_n := strconv.parse_int(t); ok_n && pid_num >= 0 {
			return Cmd_Set_Flat_Parent{item_id = FLAT_ITEM_NONE, parent_id = u32(pid_num)}
		} else {
			for &cand in app.vector_space.items {
				if cand.id != it.id && cand.kind != .Label && flat_item_computed_id(&cand) == t {
					return Cmd_Set_Flat_Parent{item_id = FLAT_ITEM_NONE, parent_id = cand.id}
				}
			}
		}
	}
	return nil
}

app_inspector_commit_edit :: proc(app: ^App_State) {
	cmd := app_inspector_command(app)
	app.inspector_edit.field = .None
	if cmd != nil { _ = app_execute_command(app, cmd) }
}

font_menu_results :: proc(c: ^Font_Catalog) -> []string {
	query := ui_text_input_str(&c.search)
	pattern := search_pattern(query)
	matches := make([]string,len(TEXT_FONTS)+len(c.names),context.temp_allocator)
	count := 0
	for name in TEXT_FONTS {
		if query != "" && !search_contains(pattern,name) { continue }
		matches[count] = name
		count += 1
	}
	if query == "" {
		copy(matches[count:],c.names[:])
		return matches
	}
	for prefix in ([2]bool{true,false}) {
		for name in c.names {
			if len(name) < len(query) { continue }
			if strings.equal_fold(name[:len(query)],query) != prefix { continue }
			if !prefix && !search_contains(pattern,name) { continue }
			matches[count] = name
			count += 1
		}
	}
	return matches[:count]
}

// --- I1: 4-Stage Consumed Input_Event Routing (Text -> Active_Modal -> Global/Chrome -> Focused Studio) ---

app_route_stage_text :: proc(app: ^App_State, modal: Active_Modal, ev: ^Input_Event, focused_node: ^Panel_Node) -> bool {
	if ev.consumed || ev.kind != .Key { return false }
	ke := &ev.key
	#partial switch modal {
	case .Text_Export_Name:
		s := &app.exports
		if ke.vk == VK_ESCAPE { s.editing = false }
		else if ke.vk == VK_TAB || ke.vk == VK_RETURN {
			if s.field==.fill {
				app_push_command(app,Cmd_Export_Config{action=s.rename ? .Rename : .New,name=ui_text_input_str(&s.input)})
			} else { lb_commit(app) }
		} else { _,_ = ui_text_input_handle_key(&s.input,ke^) }
		input_event_consume(ev)
		return true
	case .Text_Instr_Note:
		s := &app.instr
		if s.editing_color {
			color_key(app,ke^)
			input_event_consume(ev)
			return true
		}
		if ke.vk == VK_ESCAPE { s.editing_note = false }
		else if ke.vk == VK_TAB || ke.vk == VK_RETURN {
			label := ui_text_input_str(&s.note)
			if len(label) > 96 { app_set_status(app, "Note exceeds 96 bytes"); input_event_consume(ev); return true }
			if label != "" {
				cmd := Cmd_Instr{action = .Note, text = strings.clone(label, context.temp_allocator), delta = instr_center(s, {96, 24})}
				if s.note_target >= 0 { cmd.action, cmd.id = .Edit_Note, u32(s.note_target) }
				app_push_command(app, cmd)
			}
			s.editing_note = false
		} else { _, _ = ui_text_input_handle_key(&s.note, ke^) }
		input_event_consume(ev)
		return true
	case .Text_Offset_Edit:
		ed := &app.offset_edit
		if ke.vk == VK_ESCAPE {
			_ = app_execute_command(app, Cmd_Draw{action = .Offset_Distance, p = {ed.original, 0}})
			ed^ = {}
			app.ui.active_key = 0
		} else if ed.active {
			_, changed := ui_text_input_handle_key(&ed.input, ke^)
			if changed || ke.vk == VK_RETURN {
				v, ok := parse_length_mm(ui_text_input_str(&ed.input), ed.original)
				if ok && app_execute_command(app, Cmd_Draw{action = .Offset_Distance, p = {v, 0}}) {
					if ke.vk == VK_RETURN { ed.active = false }
				} else if ke.vk == VK_RETURN { app_set_status(app, "Enter a nonnegative distance") }
			}
		}
		input_event_consume(ev)
		return true
	case .Text_Effect_Field:
		if ke.vk == VK_ESCAPE { app.fx.field = 0 }
		else if ke.vk == VK_RETURN { effect_commit_input(app) }
		else { _, _ = ui_text_input_handle_key(&app.fx.input, ke^) }
		input_event_consume(ev)
		return true
	case .Text_Palette:
		if app.palette.kind==.Scratch { app.scratch.reveal = true }
		if ke.vk == VK_ESCAPE {
			app_push_command(app, Cmd_Open_Palette{kind = .None})
		} else if ke.vk == VK_UP {
			app.palette.sel_idx = max(0, app.palette.sel_idx - 1)
		} else if ke.vk == VK_DOWN {
			app.palette.sel_idx += 1
		} else if ke.vk == VK_RETURN {
			results := palette_results(app)
			if len(results) > 0 {
				cmd := results[min(app.palette.sel_idx,len(results)-1)].item.cmd
				if open,ok := cmd.(Cmd_Open_View); ok && ke.ctrl {
					app_push_command(app,Cmd_Begin_KB_Insert{view_kind=open.view_kind,target_panel=open.panel_id})
				} else {
					palette_choose(app,cmd)
				}
			}
		} else if app.palette.kind != .Studio {
			_, changed := ui_text_input_handle_key(&app.palette.input, ke^)
			if changed { app.palette.sel_idx = 0 }
		}
		input_event_consume(ev)
		return true
	case .Text_Pane_Search:
		if outliner_editing(app) {
			o := &app.outliner
			field := &o.inputs[o.active-1]
			if ke.vk == VK_ESCAPE {
				ui_text_input_clear(field)
				o.valid,o.active = false,0
			} else if ke.vk == VK_RETURN {
				o.active = 0
			} else if ke.vk == VK_TAB {
				o.active = 1+(o.active+(ke.shift ? 2 : 0))%4
				if o.instructions && o.active == 3 { o.active = ke.shift ? 2 : 4 }
			} else if _,changed := ui_text_input_handle_key(field,ke^); changed {
				o.valid = false
			}
			input_event_consume(ev)
			return true
		}
		vk := (focused_node.tab_count > 0) ? focused_node.tabs[focused_node.selected_tab].kind : View_Kind.Design_Space
		if ke.ctrl && ke.vk == 'F' {
			if ke.shift {
				app_push_command(app, Cmd_Toggle_Zoom_Panel{panel_id = app.panels.focused})
			} else {
				app_push_command(app, Cmd_Toggle_Pane_Search{panel_id = app.panels.focused})
			}
			input_event_consume(ev)
			return true
		}
		if ke.vk == VK_ESCAPE {
			app_push_command(app, Cmd_Toggle_Pane_Search{panel_id = app.panels.focused})
			input_event_consume(ev)
			return true
		}
		if ke.vk == VK_UP || ke.vk == VK_DOWN {
			q := ui_text_input_str(&focused_node.search_input)
			mcnt := app_pane_search_match_count(app, vk, q)
			if mcnt > 0 {
				delta := (ke.vk == VK_DOWN) ? 1 : -1
				focused_node.search_sel_idx = (focused_node.search_sel_idx + delta + mcnt) % mcnt
				app_pane_search_activate(app, vk, q, focused_node.search_sel_idx, false)
			}
			input_event_consume(ev)
			return true
		}
		if ke.vk == VK_RETURN {
			q := ui_text_input_str(&focused_node.search_input)
			mcnt := app_pane_search_match_count(app, vk, q)
			if mcnt > 0 {
				idx := clamp(focused_node.search_sel_idx, 0, mcnt - 1)
				app_pane_search_activate(app, vk, q, idx, true, ke.ctrl)
			}
			input_event_consume(ev)
			return true
		}
		if consumed, changed := ui_text_input_handle_key(&focused_node.search_input, ke^); consumed {
			if changed { focused_node.search_sel_idx = 0 }
			input_event_consume(ev)
			return true
		}
		if !ke.ctrl && !ke.alt {
			input_event_consume(ev)
			return true
		}
	case .Text_Font_Menu:
		if ke.vk == VK_ESCAPE {
			app.font_menu_item = 0
		} else if ke.vk == VK_UP || ke.vk == VK_DOWN {
			app.font_catalog.cursor = max(0, app.font_catalog.cursor + (ke.vk == VK_UP ? -1 : 1))
			app.font_catalog.reveal = true
		} else if ke.vk == VK_RETURN && font_catalog_ready(&app.font_catalog) {
			names := font_menu_results(&app.font_catalog)
			if len(names) > 0 {
				name := names[min(app.font_catalog.cursor, len(names)-1)]
				property_choose_font(app,name)
				app.font_menu_item = 0
			}
		} else if _, changed := ui_text_input_handle_key(&app.font_catalog.search, ke^); changed {
			app.font_catalog.cursor, app.font_catalog.reveal = 0, true
		}
		input_event_consume(ev)
		return true
	case .Text_Inspector:
		if ke.vk == VK_ESCAPE {
			app.inspector_edit.field = .None
			input_event_consume(ev)
			return true
		}
		if ke.vk == VK_RETURN {
			if app.inspector_edit.input.multiline && !ke.ctrl {
				_ = ui_text_input_insert_str(&app.inspector_edit.input, "\n")
			} else {
				app_inspector_commit_edit(app)
			}
			input_event_consume(ev)
			return true
		}
		if consumed, _ := ui_text_input_handle_key(&app.inspector_edit.input, ke^); consumed {
			input_event_consume(ev)
			return true
		}
		if !ke.ctrl && !ke.alt {
			input_event_consume(ev)
			return true
		}
	case .Modal_Pattern:
		if ke.char_rune != 0 && !ke.ctrl && !ke.alt {
			r := ke.char_rune
			p := &app.vec_pattern
			formula := p.num_is_count || (p.num_len > 0 && (p.num_buf[0] == '=' || p.num_buf[0] == '$'))
			if r == 'x' || r == 'X' || (r == '*' && !formula) {
				p.num_is_count = true
				p.num_len = 0
				input_event_consume(ev)
				return true
			}
			if r == 't' && p.num_len == 0 { input_event_consume(ev); return true }
			is_num_ch := (r >= '0' && r <= '9') || strings.contains_rune("abcimnopqrstw.-\"+*/^(),$=", r)
			if is_num_ch {
				if p.num_len == 0 {
					count := p.active_axis == 0 ? p.count_1 : p.count_2
					step := p.active_axis == 0 ? p.step_1_mm : p.step_2_mm
					p.num_original = p.active_axis == 0 ? p.gap_1_mm : p.gap_2_mm
					if p.distribute_mode { p.num_original = math.hypot(step.x, step.y)*f64(count-1) }
					if p.num_is_count { p.num_original = f64(count) }
				}
				if p.num_len < len(p.num_buf) {
					p.num_buf[p.num_len] = u8(r)
					p.num_len += 1
					app_pattern_apply_typed_buffer(app)
				}
				input_event_consume(ev)
				return true
			}
		}
	}
	return false
}

app_route_stage_modal :: proc(app: ^App_State, modal: Active_Modal, ev: ^Input_Event, focused_node: ^Panel_Node, input: UI_Input) -> bool {
	if ev.consumed || ev.kind != .Key { return false }
	ke := &ev.key
	if app.scratch.open {
		scratch_key(app,ke^)
		input_event_consume(ev)
		return true
	}
	if modal == .None && !ke.ctrl && !ke.alt && graph_key(app,ke.vk) { input_event_consume(ev); return true }
	if modal == .None && ke.vk == VK_ESCAPE && (app.design_lmb_down || app.vec_lmb_down || app.instr.rope_press.active) {
		app.design_lmb_down,app.vec_lmb_down = false,false
		app.ui.box_select,app.instr.rope_press = {},{}
		input_event_consume(ev)
		return true
	}
	if app.joint_job.resume_view != 0 && ke.vk == VK_ESCAPE {
		app.joint_job.resume_view = 0
		app_set_status(app,"Mating highlights canceled")
		return true
	}
	if app.export_job.placement.active && ke.vk == VK_ESCAPE {
		cancel_part_ids(&app.export_job)
		input_event_consume(ev)
		return true
	}
	if modal==.None && app.studio==.Instructions && app.instr.highlight_mode!=.Off && ke.vk==VK_ESCAPE {
		app_push_command(app,Cmd_Instr{action=.End_Highlights})
		input_event_consume(ev)
		return true
	}
	if app.fx.scrub != 0 && ke.vk == VK_ESCAPE {
		app.ui.active_key = 0
		app.fx.scrub = 0
		input_event_consume(ev)
		return true
	}
	if app.fx.picking && ke.vk == VK_ESCAPE {
		app.fx.picking = false
		input_event_consume(ev)
		return true
	}
	#partial switch modal {
	case .Modal_Drag_Tab:
		if ke.vk != VK_ESCAPE { return false }
		app.ui.drag_tab.active = false
		input_event_consume(ev)
		return true
	case .Modal_Instr_Edit:
		if ke.ctrl && (ke.vk == 'Z' || ke.vk == 'Y') {
			_ = app_execute_command(app,Cmd_Instr{action=.Cancel_Edit})
		} else { instr_edit_key(app, ke^) }
		input_event_consume(ev)
		return true
	case .Modal_Slot:
		if ke.vk == VK_ESCAPE {
			app_push_command(app, Cmd_Slot_Mode{})
		} else if ke.vk == 'R' && !ke.ctrl && !ke.alt && !ke.repeated {
			app_push_command(app, Cmd_Edit_Slots{action = .Reset})
		} else if ke.ctrl && ke.vk == 'Z' && !ke.shift {
			app_push_command(app, Cmd_Undo{})
		} else if ke.ctrl && (ke.vk == 'Y' || ke.vk == 'Z') {
			app_push_command(app, Cmd_Redo{})
		} else if ke.ctrl && ke.vk == 'S' {
			app_push_command(app, Cmd_Save_Project{force_dialog = ke.shift})
		}
		input_event_consume(ev)
		return true
	case .Modal_Flat_Prompt:
		if ke.vk == VK_RETURN && app.flat_prompt.valid_count > 0 {
			app_push_command(app, Cmd_Send_Flat{skip_non_flat = true})
		} else if ke.vk == VK_ESCAPE || ke.vk == VK_SPACE {
			app_push_command(app, Cmd_Dismiss_Flat_Prompt{})
		}
		input_event_consume(ev)
		return true
	case .Modal_KB_Insert:
		if ke.vk != 0 {
			target := app.kb_insert.target_panel
			vk := app.kb_insert.view_kind
			if ke.vk == VK_SPACE { ke.vk = VK_RETURN }
			switch ke.vk {
			case 'A', 'H', VK_LEFT:
				app_push_command(app, Cmd_Split_Panel{panel_id = target, dir = .Left, view_kind = vk})
				app.kb_insert.active = false
			case 'S', 'J', VK_DOWN:
				app_push_command(app, Cmd_Split_Panel{panel_id = target, dir = .Down, view_kind = vk})
				app.kb_insert.active = false
			case 'W', 'K', VK_UP:
				app_push_command(app, Cmd_Split_Panel{panel_id = target, dir = .Up, view_kind = vk})
				app.kb_insert.active = false
			case 'D', 'L', VK_RIGHT:
				app_push_command(app, Cmd_Split_Panel{panel_id = target, dir = .Right, view_kind = vk})
				app.kb_insert.active = false
			case VK_RETURN:
				app_push_command(app, Cmd_Open_View{panel_id = target, view_kind = vk})
				app.kb_insert.active = false
			case VK_ESCAPE, VK_SPACE:
				app.kb_insert.active = false
				app_set_status(app, "Cancelled pane insert")
			}
		}
		input_event_consume(ev)
		return true
	}
	if ke.vk == 0 {
		input_event_consume(ev)
		return true
	}
	if ke.ctrl && !ke.shift && !ke.alt && (ke.vk == '1' || ke.vk == '2') {
		if !ke.repeated { app_push_command(app, Cmd_Switch_Studio{ke.vk == '1' ? .Arrange : .Instructions}) }
		input_event_consume(ev)
		return true
	}
	if app.studio == .Instructions && modal != .Modal_Transform && modal != .Modal_Align && modal != .Modal_Auto_Select_Chord {
		if ke.vk==VK_ESCAPE && (app.instr.property.scrubbing || app.instr.property.menu!=.None) {
			property_cancel(app)
			app.ui.active_key = 0
			input_event_consume(ev)
			return true
		}
		if app.instr.inserting_page {
			if ke.vk == VK_ESCAPE { instr_cancel_page_insert(&app.instr) }
			input_event_consume(ev)
			return true
		}
		vk := ke.scan == 0 ? ke.vk : studio_key(ke.scan)
		if modal == .None && ke.shift && !ke.ctrl && !ke.alt && vk == 'A' && app.instr.prefix == 0 &&
		   (app.instr.place.preset == .None || app.instr.place.persistent) && instr_canvas_active(app,focused_node,input.mouse_pos) {
			if !ke.repeated { _ = scratch_open(app,input.mouse_pos,true) }
			input_event_consume(ev)
			return true
		}
		if app.instr.place.edit!=0 && ke.shift && ke.vk>='1' && ke.vk<='3' && canvas_mode_key(app,ke^) {
			input_event_consume(ev)
			return true
		}
		if (app.instr.place.persistent || app.instr.place.edit!=0) && ke.ctrl && (ke.vk=='Z' || ke.vk=='Y') { return false }
		if app.instr.place.preset != .None && artwork_key(app,ke.vk,true) { input_event_consume(ev); return true }
		if ke.scan != 0 { ke.vk = studio_key(ke.scan) }
		if ke.repeated || ke.vk == 0 { input_event_consume(ev); return true }
		canvas := instr_canvas_active(app,focused_node,input.mouse_pos)
		if canvas && ke.vk == VK_OEM_3 && !ke.ctrl && !ke.shift && !ke.alt {
			app_push_command(app,Cmd_Instr{action=.Toggle_Helpers})
			input_event_consume(ev)
			return true
		}
		if artwork_key(app,ke.vk,canvas) { input_event_consume(ev); return true }
		spline := !canvas && instr_has_rope(&app.instr)
		if app.instr.prefix == 0 {
			if (canvas || spline || app.draw.parts_only && ke.shift && ke.vk == '1') && canvas_mode_key(app,ke^,spline) {
				input_event_consume(ev)
				return true
			}
			if (app.draw.tool == .Nodes || rope_editing(app)) && edit_selection_key(app,ke^) {
				input_event_consume(ev)
				return true
			}
		}
		if canvas {
			if app.draw.tool == .Nodes && !ke.ctrl && ke.vk != VK_SPACE {
				if ke.vk == 'F' && ke.shift { _ = instr_key(app,ke^,focused_node,input.mouse_pos) }
				else if ke.vk == 'X' || ke.vk == VK_DELETE || ke.vk == VK_BACK {
					vs := canvas_space(app)
					whole := len(vs.contours.selected) != 0
					for slot in vs.contours.selected {
						if vs.curves[slot].targets & EDIT_STROKE == 0 { whole = false; break }
					}
					if whole {
						instr_select_art(&app.instr,vs)
						app_push_command(app,Cmd_Instr{action=.Delete})
					} else { app_set_status(app,"Select whole arrows to delete") }
				} else if ke.vk == VK_ESCAPE || ke.vk == 'G' || ke.vk == 'R' || ke.vk == 'S' || ke.vk == 'A' || ke.vk == 'V' {
					_ = app_route_stage_studio(app,ev,input)
				}
				input_event_consume(ev)
				return true
			}
		}
		if instr_key(app, ke^, focused_node, input.mouse_pos) { input_event_consume(ev); return true }
		if !ke.ctrl {
			if ke.vk == VK_SPACE { app_push_command(app, Cmd_Open_Palette{kind = .Command, target_panel = app.panels.focused}) }
			input_event_consume(ev)
			return true
		}
		if ke.vk != 'E' && ke.vk != '1' && ke.vk != '2' && ke.vk != 'G' && ke.vk != 'R' && ke.vk != 'Z' && ke.vk != 'Y' && ke.vk != 'S' && ke.vk != 'F' && ke.vk != 'T' && ke.vk != 'W' && ke.vk != VK_TAB {
			input_event_consume(ev)
			return true
		}
		return false
	}
	#partial switch modal {
	case .Modal_Visual_Chord:
		if ke.vk == 0x10 || ke.vk == 0x11 || ke.vk == 0x12 { input_event_consume(ev); return true }
		app.visual_mode = false
		for &binding in VISUAL_KEYS {
			if ke.vk == u32(binding.hint.key[0]) { app_push_command(app,binding.cmd); break }
		}
		if ke.vk == VK_ESCAPE || ke.vk == VK_SPACE { app_set_status(app,"Visual mode cancelled") }
		input_event_consume(ev)
		return true
	case .Modal_Draw_Chord:
		if ke.repeated || ke.vk == 0x10 { input_event_consume(ev); return true }
		app.draw_pending = false
		if ke.vk == 'D' && !ke.ctrl && !ke.alt && !ke.shift {
			_ = app_execute_command(app,Cmd_Draw{action=.Combine,operation=.Clip})
			input_event_consume(ev)
			return true
		}
		tool := draw_tool_key(int(ke.vk))
		if ke.shift && ke.vk == 'C' { tool = .Contours }
		if !ke.ctrl && !ke.alt && tool != .Off { _ = app_execute_command(app, Cmd_Draw{action = .Tool, tool = tool}) }
		input_event_consume(ev)
		return true
	}
	if modal == .None && !ke.ctrl && !ke.shift && !ke.alt && !ke.repeated {
		key := ke.scan != 0 ? studio_key(ke.scan) : ke.vk
		if app.instr.prefix == 'C' {
			app.instr.prefix = 0
			if action,ok := view_camera_key(key); ok {
				app_push_command(app,Cmd_Instr{action=action})
			}
			input_event_consume(ev)
			return true
		}
		if key == 'C' && app.ui.has_design_rect && rect_contains(app.ui.design_rect,input.mouse_pos) {
			app.instr.prefix = 'C'
			input_event_consume(ev)
			return true
		}
	}
	if ke.vk == 'Z' && !ke.ctrl && !ke.shift && !ke.alt && !ke.repeated && modal != .Modal_Auto_Select_Chord &&
	   !input.focus_lost && !app.ui.mouse_over_ui && !input.mouse_middle && !input.mouse_right {
		arrange := app.ui.has_vector_rect && rect_contains(app.ui.vector_rect, input.mouse_pos)
		if arrange || (app.ui.has_design_rect && rect_contains(app.ui.design_rect, input.mouse_pos)) {
			_ = app_execute_command(app, Cmd_Frame_Selection{arrange = arrange, eagle = true})
		}
		input_event_consume(ev)
		return true
	}
	#partial switch modal {
	case .Modal_Transform:
		if canvas_key(app,ke^) { input_event_consume(ev); return true }
		switch ke.vk {
		case 'E', 'G':
			if !ke.ctrl && !ke.alt && !ke.repeated && app.vec_transform_mode == .Spacing {
				_ = app_execute_command(app, Cmd_Toggle_Spacing{group = ke.vk == 'G'})
			}
		case 'F':
			if ke.ctrl || ke.alt || app.vec_snap.stage != .Off || app.vec_rot_align.active { input_event_consume(ev); return true }
			if app.vec_transform_mode == .Rotate {
				app.vec_rot_accum_rad += math.PI
				app.preview.angle_deg += 180
				if !app.preview.gpu_active { app_apply_vector_rotation_delta(app, app.preview.angle_deg) }
			} else if app.vec_transform_mode == .Move {
				if app.draw.tool == .Nodes { app.draw.preview = app.vec_edit_base }
				for tx in app.vector_space.item_tx { app.vector_space.items[tx.index].pos_mm = tx.base }
				for &tx in app.vector_space.curve_tx {
					art_restore_origin(&app.vector_space,&tx,true)
				}
				if mid, ok := app_transform_midpoint(app); ok {
					app.vec_rot_pivot_mm = mid
					app_apply_vector_rotation_delta(app, 180, false)
					app_rebase_transform(app)
					app.renderer.vectors_valid = false
				}
				app_update_vector_transform(app, input.mouse_pos, ke.shift, false)
			}
		case VK_TAB:
			if app.draw.tool != .Off && !ke.ctrl && !ke.alt {
				app_cancel_vector_transform(app)
				_ = app_execute_command(app, Cmd_Draw{action = .Tool, tool = .Off})
			}
		case 'Q':
			if app.vec_transform_mode == .Move && !ke.ctrl && !ke.alt {
				if mid, ok := app_transform_midpoint(app); ok {
					app_rebase_transform(app)
					app.vec_transform_start_mm = mid
					app.vec_axis_lock = .None
					app.vec_snap = {}
					app_update_vector_transform(app, input.mouse_pos, false, false)
				}
			}
		case 'A':
			if app.vec_snap.stage == .Pivot {
				if app.draw.tool == .Nodes { app.draw.preview = {} }
				app.vec_align.suppressed_until_up = true
				app.preview.angle_deg = 0
				app.vec_snap.stage = .Reference
			}
		}
		input_event_consume(ev)
		return true
	case .Modal_Align:
		_ = canvas_key(app,ke^)
		input_event_consume(ev)
		return true
	case .Modal_Pattern:
		switch ke.vk {
		case 'F':
			if !ke.ctrl && !ke.alt { app.vec_pattern.alternate_flip = !app.vec_pattern.alternate_flip }
		case VK_RETURN:
			app_confirm_vector_pattern(app)
		case VK_ESCAPE:
			app_cancel_vector_pattern(app)
		case VK_TAB:
			if ke.shift && app.vec_pattern.rectangular {
				app.vec_pattern.rectangular = false
				app.vec_pattern.active_axis = 0
				app.vec_pattern.count_2 = 1
				app.vec_pattern.has_typed_2 = false
				app.vec_pattern.num_len = 0
				app.vec_pattern.num_is_count = false
			} else {
				app_pattern_enter_or_toggle_rect(app, input.mouse_pos)
			}
		case 'T':
			p := &app.vec_pattern
			if !ke.ctrl && !ke.alt && (p.num_len == 0 || (p.num_buf[p.num_len-1] >= '0' && p.num_buf[p.num_len-1] <= '9')) {
				app_pattern_enter_or_toggle_rect(app, input.mouse_pos)
			}
		case 'D':
			if !ke.ctrl && !ke.alt { app_pattern_toggle_distribute(app) }
		case VK_UP, 'G':
			app_pattern_adjust_count(app, 1)
		case VK_DOWN, 'V':
			app_pattern_adjust_count(app, -1)
		case VK_BACK:
			p := &app.vec_pattern
			if p.num_len > 0 {
				p.num_len -= 1
				app_pattern_apply_typed_buffer(app)
			} else if p.num_is_count {
				p.num_is_count = false
			}
		}
		input_event_consume(ev)
		return true
	case .Modal_Auto_Select_Chord:
		if ke.repeated || ke.vk == 0x10 { input_event_consume(ev); return true }
		app.auto_select_pending = false
		key := ke.vk == 'N' ? u32('V') : ke.vk
		for binding in canvas_auto_keys(app) {
			if key != u32(binding.hint.key[0]) { continue }
			if binding.filter == .Everything { app.vec_align.suppressed_until_up = true }
			_ = app_execute_command(app, Cmd_Draw{action = .Auto_Select, filter = binding.filter})
			input_event_consume(ev)
			return true
		}
		app_set_status(app,"Auto select cancelled")
		input_event_consume(ev)
		return true
	}
	return false
}

app_route_stage_global :: proc(app: ^App_State, ev: ^Input_Event, focused_node: ^Panel_Node) -> bool {
	if ev.consumed || ev.kind != .Key { return false }
	ke := &ev.key
	if ke.ctrl && !ke.alt && ke.vk == 'A' && app.draw.tool == .Nodes {
		_ = app_execute_command(app, Cmd_Draw{action = .All})
		input_event_consume(ev)
		return true
	}
	if ke.ctrl && ke.alt {
		switch ke.vk {
		case 'A', VK_LEFT:  app_push_command(app, Cmd_Focus_Panel_Dir{dir = .Left})
		case 'D', VK_RIGHT: app_push_command(app, Cmd_Focus_Panel_Dir{dir = .Right})
		case 'W', VK_UP:    app_push_command(app, Cmd_Focus_Panel_Dir{dir = .Up})
		case 'S', VK_DOWN:  app_push_command(app, Cmd_Focus_Panel_Dir{dir = .Down})
		}
		input_event_consume(ev)
		return true
	}
	if ke.ctrl {
		switch ke.vk {
		case 'Z':
			if ke.shift { app_push_command(app, Cmd_Redo{}) } else { app_push_command(app, Cmd_Undo{}) }
		case 'Y': app_push_command(app, Cmd_Redo{})
		case 'S': app_push_command(app, Cmd_Save_Project{force_dialog = ke.shift})
		case 'G', 'N': app_push_command(app, Cmd_New_Project{})
		case 'R', 'O': app_push_command(app, Cmd_Load_Project{})
		case 'T': app_push_command(app, Cmd_Open_Palette{kind = .Add_Tab, target_panel = app.panels.focused})
		case 'F':
			if ke.shift {
				app_push_command(app, Cmd_Toggle_Zoom_Panel{panel_id = app.panels.focused})
			} else {
				app_push_command(app, Cmd_Toggle_Pane_Search{panel_id = app.panels.focused})
			}
		case 'E', VK_OEM_COMMA:
			app_push_command(app, Cmd_Focus_Panel_Cycle{delta = ke.shift ? -1 : 1})
		case VK_TAB:
			if focused_node != nil && focused_node.tab_count > 1 {
				nxt := (focused_node.selected_tab + (ke.shift ? -1 : 1) + focused_node.tab_count) % focused_node.tab_count
				app_push_command(app, Cmd_Select_Tab{panel_id = app.panels.focused, tab_idx = nxt})
			}
		case 'W': app_push_command(app, Cmd_Close_Tab{panel_id = app.panels.focused, tab_idx = -1})
		case '1', '2':
			if ke.shift { app_push_command(app, Cmd_Set_Font_Size{delta_px = ke.vk == '2' ? 1 : -1}) }
		case VK_OEM_PLUS:  app_push_command(app, Cmd_Set_Font_Size{delta_px = 1.0})
		case VK_OEM_MINUS: app_push_command(app, Cmd_Set_Font_Size{delta_px = -1.0})
		}
		input_event_consume(ev)
		return true
	}
	if ke.vk == VK_SPACE {
		app_push_command(app, Cmd_Open_Palette{kind = .Command, target_panel = app.panels.focused})
		input_event_consume(ev)
		return true
	}
	return false
}

app_route_stage_studio :: proc(app: ^App_State, ev: ^Input_Event, input: UI_Input) -> bool {
	if ev.consumed || ev.kind != .Key { return false }
	ke := &ev.key
	if !ke.ctrl && !ke.alt && (app_vector_pane_active(app, input.mouse_pos) || app.draw.tool != .Off) {
		if canvas_mode_key(app,ke^) { input_event_consume(ev); return true }
		if edit_selection_key(app,ke^) {
			input_event_consume(ev)
			return true
		}
		if ke.vk == VK_ESCAPE {
			if (app.draw.tool == .Nodes || app.draw.tool == .Off) && warp_suspended(canvas_space(app)) >= 0 {
				_ = app_execute_command(app, Cmd_Warp{action = .Resume})
				input_event_consume(ev)
				return true
			} else if app.draw.tool != .Off {
				_ = app_execute_command(app, Cmd_Draw{action = .Tool, tool = .Nodes})
				input_event_consume(ev)
				return true
			}
		}
		if ke.vk == 'Q' {
			app.draw_pending = true
			input_event_consume(ev)
			return true
		}
		if ke.vk == 'V' && app.draw.tool != .Off {
			_ = app_execute_command(app, Cmd_Draw{action = app.draw.tool == .Nodes ? .Mode : .Tool, mode = 1, tool = .Nodes})
			input_event_consume(ev)
			return true
		}
		last_mode := app.draw.tool == .Trim ? u32('4') : u32('3')
		if app.draw.tool != .Off && ke.vk >= '1' && ke.vk <= last_mode {
			_ = app_execute_command(app, Cmd_Draw{action = .Mode, mode = int(ke.vk)-'0'})
			input_event_consume(ev)
			return true
		}
		if ke.vk == VK_DELETE || ke.vk == VK_BACK || ke.vk == 'X' {
			if app.draw.tool != .Off {
				app_push_command(app, Cmd_Draw{action = .Delete_Nodes})
			} else if draw_selected(&app.vector_space) {
				app_push_command(app, Cmd_Draw{action = .Delete})
			} else if app_selection(app).sel_cnt > 0 {
				app_push_command(app, Cmd_Delete_Selected_Flats{})
			}
			input_event_consume(ev)
			return true
		}
		if app.draw.tool != .Off && app.draw.tool != .Nodes {
			switch ke.vk {
			case 'T', 'B', 'L', 'F', 'Y', 'G', 'R', 'S', 'A':
				input_event_consume(ev)
				return true
			case 'D', 'E':
				if ke.shift { input_event_consume(ev); return true }
			}
		}
	}
	switch ke.vk {
	case 'D':
		if ke.shift && !ke.alt {
			if .Duplicable in app_selection(app).all_capabilities {
				if app_execute_command(app, Cmd_Duplicate_Selected_Flats{ephemeral = true}) {
					app_begin_vector_transform(app, input.mouse_pos, true)
				}
			}
			input_event_consume(ev)
			return true
		}
	case u32(ALIGN_SHORTCUT.key[0]):
		if app_vector_pane_active(app, input.mouse_pos) && !app.vec_align.suppressed_until_up {
			app_begin_vector_align(app, input.mouse_pos, input.e_held)
			app.vec_mode_key, app.vec_mode_timer = 'A', timer_start()
			input_event_consume(ev)
			return true
		}
	case u32(SPACING_SHORTCUT.key[0]):
		if selected_text(app) != nil || (app_vector_pane_active(app, input.mouse_pos) && (app.draw.tool == .Nodes || path_scale_active(app) || can_space(app_selection(app)))) {
			_ = app_execute_command(app, Cmd_Preview_Spacing{start_px = input.mouse_pos, end_px = input.mouse_pos})
			if app.vec_transform_active { app.vec_mode_key, app.vec_mode_timer = ke.vk, timer_start() }
			input_event_consume(ev)
			return true
		}
	case 'F':
		if ke.shift {
			in_arrange := app.ui.has_vector_rect && rect_contains(app.ui.vector_rect, input.mouse_pos)
			app_push_command(app, Cmd_Frame_Selection{arrange = in_arrange})
			input_event_consume(ev)
			return true
		} else if !app.ui.has_vector_rect || !rect_contains(app.ui.vector_rect, input.mouse_pos) {
			app_push_command(app, Cmd_Send_Flat{})
			input_event_consume(ev)
			return true
		}
	case 'E', 'Y':
		if ke.vk == 'E' && !ke.shift { return false }
		app_push_command(app, Cmd_Toggle_Hide_Selected{})
		input_event_consume(ev)
		return true
	case 'V':
		app.visual_mode = true
		input_event_consume(ev)
		return true
	case u32(ROTATE_SHORTCUT.key[0]):
		if input.w_held {
			in_design := app.ui.has_design_rect && rect_contains(app.ui.design_rect, input.mouse_pos) && !app.ui.mouse_over_ui
			in_vec := app.ui.has_vector_rect && rect_contains(app.ui.vector_rect, input.mouse_pos) && !app.ui.mouse_over_ui
			if (app.w_select.active && app.w_select.in_vector) || (in_vec && !in_design) {
				app_push_command(app, Cmd_Enter_Radius_Select{in_vector = true})
			} else if in_design || app.w_select.active {
				app_push_command(app, Cmd_Enter_Radius_Select{})
			}
			input_event_consume(ev)
			return true
		} else if app_vector_pane_active(app, input.mouse_pos) {
			app_begin_vector_transform(app, input.mouse_pos, false, .Rotate)
			if app.vec_transform_active { app.vec_mode_key, app.vec_mode_timer = ke.vk, timer_start() }
			input_event_consume(ev)
			return true
		}
	case 'B', 'L':
		if ke.vk == 'B' && !ke.shift { return false }
		if app_vector_pane_active(app, input.mouse_pos) {
			pid := app.vector_space.selected_item
			if pid == FLAT_ITEM_NONE {
				for &it in app.vector_space.items {
					if it.selected { pid = it.id; break }
				}
			}
			if pid == FLAT_ITEM_NONE { pid = app.vector_space.hovered_item }
			if pid != FLAT_ITEM_NONE {
				if app_execute_command(app, Cmd_Add_Label{parent_id = pid, ephemeral = true}) {
					app_begin_vector_transform(app, input.mouse_pos, true)
				}
			}
			input_event_consume(ev)
			return true
		}
	case u32(MOVE_SHORTCUT.key[0]):
		if app_vector_pane_active(app, input.mouse_pos) {
			app_begin_vector_transform(app, input.mouse_pos, false)
			if app.vec_transform_active { app.vec_mode_key, app.vec_mode_timer = ke.vk, timer_start() }
			input_event_consume(ev)
			return true
		}
	case u32(PATTERN_SHORTCUT.key[0]):
		if app_vector_pane_active(app, input.mouse_pos) {
			app_begin_vector_pattern(app, input.mouse_pos)
			input_event_consume(ev)
			return true
		}
	case VK_RETURN:
		if app.flat_face_select_active {
			app_push_command(app, Cmd_Stop_Flat_Face_Select{cancel = false})
			input_event_consume(ev)
			return true
		}
	case VK_ESCAPE:
		app.visual_mode = false
		app.w_select = W_Select_State{}
	if app.flat_face_select_active {
			app_push_command(app, Cmd_Stop_Flat_Face_Select{cancel = true})
		} else {
			closed_search := false
			for i in 0 ..< PANEL_POOL_MAX {
				if app.panels.nodes[i].alive && app.panels.nodes[i].search_open {
					app.panels.nodes[i].search_open = false
					ui_text_input_clear(&app.panels.nodes[i].search_input)
					app.panels.nodes[i].search_sel_idx = 0
					closed_search = true
				}
			}
			if !closed_search && app.eagle.active {
				_ = app_execute_command(app, Cmd_End_Eagle{cancel = true})
			} else if !closed_search {
				app_push_command(app, Cmd_Clear_Selection{})
			}
		}
		input_event_consume(ev)
		return true
	}
	return false
}

app_route_input_events :: proc(app: ^App_State, q: ^Input_Queue, input: UI_Input) {
	focused_node: ^Panel_Node = panel_is_leaf(app.panels, app.panels.focused) ? &app.panels.nodes[app.panels.focused] : nil

	if input.focus_lost || input.mouse_left_dn {
		app.draw_pending, app.visual_mode, app.auto_select_pending = false, false, false
		app.instr.prefix = 0
	}
	for i in 0 ..< q.count {
		ev := &q.events[i]
		if ev.consumed || ev.kind != .Key { continue }
		// Keep native text and navigation events intact until the studio shortcut layer.
		list_input := app.palette.kind != .None || app.font_menu_item != 0 || (focused_node != nil && focused_node.search_open)
		if ev.key.ctrl && ev.key.vk == VK_SPACE {
			ev.key.vk, ev.key.ctrl = VK_RETURN, ev.key.shift || app.inspector_edit.input.multiline
			ev.ctrl = ev.key.ctrl
		} else if ev.key.alt && list_input && (ev.key.vk == 'W' || ev.key.vk == 'S') {
			ev.key.vk, ev.key.alt = ev.key.vk == 'W' ? VK_UP : VK_DOWN, false
			ev.alt = false
		}
		if app.font_menu_item != 0 && app.font_menu_item != PROPERTY_FONT && app.vector_space.selected_item != app.font_menu_item {
			app.font_menu_item = 0
		}
		modal := app_active_modal(app)
		// Stage 1: Native text & inline input controls
		if app_route_stage_text(app, modal, ev, focused_node) { continue }
		// Stage 2: Exclusive active modals & chords
		if app_route_stage_modal(app, modal, ev, focused_node, input) { continue }
		// Stage 3: Global & UI chrome shortcuts
		if app_route_stage_global(app, ev, focused_node) { continue }
		// Stage 4: Focused studio shortcuts
		_ = app_route_stage_studio(app, ev, input)
	}
}

app_process_keyboard_events :: proc(app: ^App_State, input: UI_Input) -> Input_Queue {
	q := input_queue_from_keys(input)
	app_route_input_events(app, &q, input)
	return q
}

app_process_keyboard :: proc(app: ^App_State, input: UI_Input) {
	_ = app_process_keyboard_events(app, input)
}

edit_selection_key :: proc(app: ^App_State,ke: UI_Key_Event) -> bool {
	if ke.alt { return false }
	if ke.ctrl {
		if ke.vk != 'A' { return false }
		_ = app_execute_command(app,Cmd_Draw{action=.All})
	} else if ke.shift && ke.vk == 'G' && !app.vec_lmb_down {
		app.auto_select_pending = true
	} else if (app.draw.tool == .Nodes || rope_editing(app)) && ke.vk >= '1' && ke.vk <= '5' {
		_ = app_execute_command(app,Cmd_Draw{action=.Mode,mode=int(ke.vk)-'0'})
	} else { return false }
	return true
}

canvas_mode_key :: proc(app: ^App_State,ke: UI_Key_Event,spline := false) -> bool {
	if ke.ctrl || ke.alt { return false }
	nodes := app.draw.tool == .Nodes
	if ke.vk == VK_TAB { nodes = spline ? !app.instr.rope_nodes : app.draw.tool == .Off }
	else if ke.shift && ke.vk >= '1' && ke.vk <= '3' { nodes = ke.vk == '2' }
	else { return false }
	if !ke.repeated {
		if spline {
			if nodes != app.instr.rope_nodes { _ = app_execute_command(app,Cmd_Instr{action=.Toggle_Rope_Edit}) }
			if ke.vk != '3' { return true }
			rope_clear_selection(&app.instr)
		}
		_ = app_execute_command(app,Cmd_Draw{action=.Tool,tool=nodes ? .Nodes : .Off,parts_only=ke.vk == '3'})
	}
	return true
}
