package main

import "core:fmt"
import "core:math"
import "core:slice"
import "core:strconv"
import "core:strings"

// --- Unified Reusable Palette Catalog (Command Palette + Add Tab Palette) ---

inspector_count_item :: proc(summary: ^Inspector_Summary,it: ^Flat_Item) {
	summary.sel_cnt += 1
	if it.kind == .Part { summary.parts += 1 }
}

inspector_count_curve :: proc(summary: ^Inspector_Summary, c: ^Art_Curve) {
	summary.sel_cnt += 1
	if c.group != 0 { summary.bound_art += 1 }
	else if !art_warp_output(c) { summary.free_art += 1 }
}

selection_has_multiple_paths :: proc(vs: ^Vector_Space_State) -> bool {
	for root,i in path_ids(draw_selected_source(vs)) {
		if i > 0 && root == i { return true }
	}
	return false
}


palette_choose :: proc(app: ^App_State,cmd: Command) {
	app_push_command(app,cmd)
	if _,opening := cmd.(Cmd_Open_Palette); !opening {
		app_push_command(app,Cmd_Open_Palette{kind=.None})
	}
}


app_build_palette_items :: proc(app: ^App_State, allocator := context.temp_allocator) -> []Palette_Item {
	items := make([dynamic]Palette_Item, 0, 40, allocator)
	target := (app.palette.target_panel == PANEL_NULL) ? app.panels.focused : app.palette.target_panel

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

	parts := app_selected_part_count(app)
	append(&items,
		Palette_Item{"Arrange Studio", "Ctrl+1", Cmd_Switch_Studio{.Arrange}},
		Palette_Item{"Instructions Studio", "Ctrl+2", Cmd_Switch_Studio{.Instructions}},
	)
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
			Palette_Item{"Select visible parts","Ctrl+A",Cmd_Instr{action=.Visible}},
			Palette_Item{"Invert visible part selection","Ctrl+Shift+A",Cmd_Instr{action=.Invert}},
			Palette_Item{"Detect assembly joints","",Cmd_Instr{action=.Detect_Joints}},
		)
		append(&items,Palette_Item{"Show all parts","V A",Cmd_Instr{action=.Show_All}})
		if parts > 0 {
			append(&items,Palette_Item{"Isolate selected parts","V E",Cmd_Instr{action=.Isolate}},
				Palette_Item{"Reset position","Alt+G",Cmd_Instr{action=.Reset_Position}},
				Palette_Item{"Reset rotation","Alt+R",Cmd_Instr{action=.Reset_Rotation}},
				Palette_Item{"Reset scale","Alt+S",Cmd_Instr{action=.Reset_Scale}})
		}
		if parts > 0 {
			m := app.ui.input.mouse_pos
			append(&items,Palette_Item{"Move along plate normal","G F",Cmd_Instr{action=.Start_Edit,mode=.Move,axis=4,delta={m.x,m.y,0}}})
			append(&items,
				Palette_Item{"Deselect parts","Alt+A",Cmd_Instr{action=.Deselect}},
				Palette_Item{"Select same component","Shift+G C",Cmd_Instr{action=.Same_Component}},
				Palette_Item{"Select same plate thickness","Shift+G T",Cmd_Instr{action=.Same_Thickness}},
				Palette_Item{"Select parts on same sheet","Shift+G S",Cmd_Instr{action=.Same_Sheet}},
			)
		}
		append(&items,
			Palette_Item{"Frame canvas","Shift+F",Cmd_Instr{action=.Fit}},
			Palette_Item{"Add page","Q",Cmd_Instr{action=.Add_Page,delta=instr_center(s,{400,200})}},
			Palette_Item{"Add arrow","",Cmd_Instr{action=.Arrow,delta=instr_center(s,{96,24})}},
			Palette_Item{"Add note","",Cmd_Instr{action=.Begin_Note}},
		)
		append(&items,
			Palette_Item{"New step","Shift+E",Cmd_Instr{action=.New_Step}},
			Palette_Item{"Add view","T",Cmd_Instr{action=.Duplicate}},
			Palette_Item{"Show assembly","V T",Cmd_Instr{action=.Assembly}},
		)
		for canvas in ([]bool{true,false}) {
			n := 0
			if canvas && len(s.marks) != 0 { n = len(s.marks) }
			else if canvas { if !s.assembly { for sel in s.selected { if sel { n += 1 } } } }
			else { n = parts }
			if n == 0 { continue }
			for mode in ([]Instr_Mode{.Move,.Rotate,.Align,.Scale,.Spacing}) {
				if n < 2 && (mode == .Align || mode == .Spacing) { continue }
				title := fmt.tprintf("%s %s",mode == .Scale ? "Scale" : fmt.tprintf("%v",mode),canvas ? "on Canvas" : "in Step 3D")
				badge := mode == .Move ? "G" : mode == .Rotate ? "R" : mode == .Align ? "A" : mode == .Spacing ? "Shift+S" : "S"
				pos := app.ui.input.mouse_pos
				append(&items,Palette_Item{title,badge,Cmd_Instr{action=.Start_Edit,mode=mode,canvas=canvas,delta={pos.x,pos.y,0}}})
			}
		}
		if parts > 0 { append(&items,Palette_Item{"Reset part poses","Shift+R",Cmd_Instr{action=.Reset_Pose}}) }
		if len(s.views) > 0 && !s.assembly {
			for v,i in s.views {
				if s.selected[i] && v.page != 0 {
					append(&items,Palette_Item{"Detach selected views from pages","",Cmd_Instr{action=.Place}})
					break
				}
			}
			append(&items,Palette_Item{"Previous view","1",Cmd_Instr{action=.Cycle,delta={-1,0,0}}},
			              Palette_Item{"Next view","2",Cmd_Instr{action=.Cycle,delta={1,0,0}}},
			              Palette_Item{"Select active view only","3",Cmd_Instr{action=.Select_Only}})
			active := s.views[s.active]
			g := s.steps[active.step]
			if g.count > 1 {
				append(&items,Palette_Item{"Select all views of step","Shift+3",Cmd_Instr{action=.Select_Siblings}},
				              Palette_Item{"Remove active view","",Cmd_Instr{action=.Remove_View}})
			}
			if g.first > 0 { append(&items,Palette_Item{"Move step earlier","",Cmd_Instr{action=.Earlier}}) }
			if g.first+g.count < len(s.views) {
				append(&items,Palette_Item{"Move step later","",Cmd_Instr{action=.Later}},
				              Palette_Item{"Merge step with next","",Cmd_Instr{action=.Merge_Next}})
			}
			for &v in s.views {
				if v.page == 0 { append(&items,Palette_Item{"Paginate loose views","Shift+Q",Cmd_Instr{action=.Paginate}}); break }
			}
			append(&items,
				Palette_Item{"Match orientation","C A",Cmd_Instr{action=.Match}},
				Palette_Item{"Match framing","C S",Cmd_Instr{action=.Match_Framing}},
				Palette_Item{"Match camera","C D",Cmd_Instr{action=.Match_Camera}},
			)
		}
		if len(s.views) > 0 || instr_draft(s) {
			append(&items,
				Palette_Item{instr_draft(s) ? "Frame assembly" : "Frame selected views","C F",Cmd_Instr{action=.Frame}},
				Palette_Item{"Reset roll","C R",Cmd_Instr{action=.Reset_Roll}},
				Palette_Item{"Front view","C 1",Cmd_Instr{action=.Front}},
				Palette_Item{"Right view","C 2",Cmd_Instr{action=.Right}},
				Palette_Item{"Top view","C 3",Cmd_Instr{action=.Top}},
				Palette_Item{"Isometric view","C 4",Cmd_Instr{action=.Isometric}},
				Palette_Item{"Reverse view","C 5",Cmd_Instr{action=.Reverse}},
			)
			if parts > 0 {
				append(&items,
					Palette_Item{"Hide parts","V D",Cmd_Instr{action=.Hide}},
					Palette_Item{"Show parts","V S",Cmd_Instr{action=.Show}},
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
		if app.export_job.print.page_count > 0 {
			append(&items,Palette_Item{"Cancel publication","",Cmd_Instr{action=.Cancel_Print}})
		} else if s.pages > 0 {
			append(&items,Palette_Item{"Check publication","",Cmd_Instr{action=.Preflight}})
			pages := 0
			for i in s.marks { if s.objects[i].kind == .Page { pages += 1 } }
			for dpi in ([]int{300,150,600}) {
				append(&items,Palette_Item{fmt.tprintf("Export PDF · all pages · %d DPI...",dpi),"",Cmd_Instr_PDF{dpi=dpi}})
				if pages > 0 {
					append(&items,Palette_Item{fmt.tprintf("Export PDF · selected pages · %d DPI...",dpi),"",Cmd_Instr_PDF{dpi=dpi,selected=true}})
				}
				if pages == 1 || (pages == 0 && s.pages == 1) {
					page := u32(1)
					for i in s.marks { if s.objects[i].kind == .Page { page = s.objects[i].page } }
					append(&items,Palette_Item{fmt.tprintf("Export PNG · page %d · %d DPI...",page,dpi),"",Cmd_Instr_PNG{dpi=dpi,page=page}})
				}
			}
		}
		if len(s.marks) == 1 {
			i := s.marks[0]
			o := s.objects[i]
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
	append(&items,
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
		Palette_Item{"Hybrid Mode", "Shift+1", Cmd_Draw{action=.Tool,tool=.Off}},
		Palette_Item{"Artwork Mode", "Shift+2", Cmd_Draw{action=.Tool,tool=.Nodes}},
		Palette_Item{"Part Mode", "Shift+3", Cmd_Draw{action=.Tool,tool=.Off,parts_only=true}},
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
		Palette_Item{"Add Label to Selected Item", "Shift+B", Cmd_Add_Label{parent_id = FLAT_ITEM_NONE, text_height_mm = 8.0, anchor = .Free, ephemeral = false}},
		Palette_Item{"Add Sheet (12x12\")", "", Cmd_Add_Sheet{size_mm = {DEFAULT_SHEET_MM, DEFAULT_SHEET_MM}}},
		Palette_Item{"Delete Selected Vector Items", "X", Cmd_Delete_Selected_Flats{}},
		Palette_Item{"Select All Parts", "", Cmd_Select_All_Parts{}},
		Palette_Item{"Deselect All", "Esc", Cmd_Clear_Selection{}},
		Palette_Item{"Export Arrange SVG...", "", Cmd_Export_SVG{face_id = max(u32)}},
		Palette_Item{"Export Arrange DXF...", "", Cmd_Export_DXF{face_id = max(u32)}},
		Palette_Item{"Export Vector Selection SVG...", "", Cmd_Export_SVG{face_id = max(u32), selection_only = true}},
		Palette_Item{"Export Vector Selection DXF...", "", Cmd_Export_DXF{face_id = max(u32), selection_only = true}},
		Palette_Item{"Copy Arrange as SVG", "", Cmd_Copy_SVG{}},
		Palette_Item{"Copy Vector Selection as SVG", "", Cmd_Copy_SVG{selection_only = true}},
		Palette_Item{"Diff Mode: Overlay", "", Cmd_Set_Diff_Mode{mode = .Overlay}},
		Palette_Item{"Diff Mode: New Only", "", Cmd_Set_Diff_Mode{mode = .New_Only}},
		Palette_Item{"Diff Mode: Old Only", "", Cmd_Set_Diff_Mode{mode = .Old_Only}},
		Palette_Item{"Diff Mode: Changes Only", "", Cmd_Set_Diff_Mode{mode = .Changes_Only}},
		Palette_Item{"Hide / Show Selected Parts", "Shift+E", Cmd_Toggle_Hide_Selected{}},
		Palette_Item{"Toggle 3D Scores and Engravings", "V S", Cmd_Toggle_Markings{}},
		Palette_Item{"Isolate Selection", "ve", Cmd_Isolate_Selection{}},
		Palette_Item{"Show All", "va", Cmd_Show_All{}},
		Palette_Item{"Isolate Laid (Show Flat Only)", "vd", Cmd_Isolate_Laid{}},
		Palette_Item{"Isolate Unlaid", "vf", Cmd_Isolate_Unlaid{}},
		Palette_Item{"Outliner: Collapse All Child Nodes", "", Cmd_Collapse_All_Child_Nodes{node_idx = max(u32)}},
		Palette_Item{"Next Diff Conflict", "Alt+D", Cmd_Next_Diff_Change{unresolved_only = true}},
		Palette_Item{"Previous Diff Conflict", "Alt+A", Cmd_Prev_Diff_Change{unresolved_only = true}},
		Palette_Item{"Resolve Diff: Accept Active", "", Cmd_Resolve_Diff_Accept{change_idx = -1}},
		Palette_Item{"Resolve Diff: Keep Old Vector", "", Cmd_Resolve_Diff_Keep_Old{change_idx = -1}},
		Palette_Item{"Resolve Diff: Delete Vector", "", Cmd_Resolve_Diff_Delete_Vector{change_idx = -1}},
		Palette_Item{"Resolve Diff: Re-link Missing Part", "", Cmd_Begin_Relink_Picker{change_idx = -1, pick_3d = false}},
		Palette_Item{"Accept Diff Baseline", "", Cmd_Accept_Diff{}},
		Palette_Item{"Search Active Pane", "Ctrl+F", Cmd_Toggle_Pane_Search{panel_id = target}},
		Palette_Item{"Toggle Maximize Pane", "Ctrl+Shift+F", Cmd_Toggle_Zoom_Panel{panel_id = target}},
		Palette_Item{"Close Active Tab", "Ctrl+W", Cmd_Close_Tab{panel_id = target, tab_idx = -1}},
		Palette_Item{"Start Profiling", "", Cmd_Profiler{action=.Start}},
		Palette_Item{"Stop Profiling", "", Cmd_Profiler{action=.Stop}},
		Palette_Item{"Profiler / Freeze or Resume Timeline", "", Cmd_Profiler{action=.Freeze}},
		Palette_Item{"Write Diagnostic Dump", "", Cmd_Diag_Dump{include_minidump = true}},
		Palette_Item{"Reset Layout (4-Pane Default)", "", Cmd_Reset_Layout{}},
		Palette_Item{"Frame Selection", "Shift+F", Cmd_Frame_Selection{arrange = app_vector_pane_active(app, app.ui.input.mouse_pos)}},
		Palette_Item{"Reset 3D Camera", "", Cmd_Reset_Camera{}},
		Palette_Item{"Fit All Geometry", "", Cmd_Frame_Selection{all_geometry = true}},
		Palette_Item{"Increase UI Font Size", "Ctrl+Shift+2", Cmd_Set_Font_Size{delta_px = 1.0}},
		Palette_Item{"Decrease UI Font Size", "Ctrl+Shift+1", Cmd_Set_Font_Size{delta_px = -1.0}},
	)
	vs := &app.vector_space
	sel := &app.vector_cache.inspector
	local: Inspector_Summary
	if !sel.valid || sel.revision != vs.revision || sel.items != raw_data(vs.items) || sel.count != len(vs.items) || sel.curves != raw_data(vs.curves) || sel.curve_count != len(vs.curves) {
		sel = &local
		for &it in vs.items { if it.selected { inspector_count_item(sel,&it) } }
		for &c in vs.curves { if art_selected(&c) { inspector_count_curve(sel,&c) } }
	}
	if sel.free_art >= 2 && !sel.paths_checked {
		sel.multiple_paths = selection_has_multiple_paths(vs)
		sel.paths_checked = true
	}
	if app.draw.tool == .Off && (sel.parts > 0 || parts > 0) {
		d := effect_read(vs,vs.effect_id)
		groups,owners := effect_groups(app,&d)
		if len(owners) > 0 {
			append(&items,Palette_Item{"Add Effect / Slot rounding","",Cmd_Effect{action=.Round}},
			              Palette_Item{"Add Effect / Tab bumps","",Cmd_Effect{action=.Bumps}},
			              Palette_Item{"Add Effect / Notch bumps","",Cmd_Effect{action=.Notch_Bumps}})
		}
		for g in groups {
			e := &d.sets[g.first]
			name := g.mixed[1] ? effect_default_name(e^) : effect_name(e)
			label := fmt.tprintf("%s #%d",name,e.id)
			append(&items,Palette_Item{fmt.tprintf("Delete Effect / %s",label),"",Cmd_Effect{action=.Delete,id=e.id}})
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
		case Cmd_Set_Diff_Mode,Cmd_Next_Diff_Change,Cmd_Prev_Diff_Change,Cmd_Resolve_Diff_Accept,
		     Cmd_Resolve_Diff_Keep_Old,Cmd_Resolve_Diff_Delete_Vector,Cmd_Begin_Relink_Picker,Cmd_Accept_Diff:
			if !app.diff.active { continue }
		case Cmd_Export_SVG: if c.selection_only && sel.sel_cnt == 0 { continue }
		case Cmd_Export_DXF: if c.selection_only && sel.sel_cnt == 0 { continue }
		case Cmd_Copy_SVG: if c.selection_only && sel.sel_cnt == 0 { continue }
		case Cmd_Duplicate_Selected_Flats,Cmd_Delete_Selected_Flats,Cmd_Add_Label:
			if sel.sel_cnt == 0 { continue }
		case Cmd_Align_Selected_Flats: if sel.sel_cnt < 2 { continue }
		case Cmd_Flip_Flat_Side: if sel.parts == 0 { continue }
		case Cmd_Send_Flat,Cmd_Isolate_Selection: if parts == 0 { continue }
		case Cmd_Warp:
			if c.action == .Create {
				if warp || (sel.free_art == 0 && selected_text(vs) == nil) { continue }
			} else if !warp && c.action != .Resume { continue }
		case Cmd_Draw:
			#partial switch c.action {
			case .Combine:
				if warp || sel.bound_art > 0 || sel.free_art == 0 { continue }
				if !sel.multiple_paths && c.operation != .Close && c.operation != .Break_Apart { continue }
			case .Delete_Nodes: if app.draw.tool != .Nodes { continue }
			case .Bind: if sel.free_art == 0 || sel.parts == 0 { continue }
			case .Unbind: if sel.bound_art == 0 { continue }
			case .Copy: if sel.parts == 0 { continue }
			}
		}
		items[n] = item
		n += 1
	}
	return items[:n]
}

fuzzy_match_ci :: proc(haystack, needle: string) -> bool {
	if len(needle) == 0 { return true }
	lh := strings.to_lower(haystack, context.temp_allocator)
	ln := strings.to_lower(needle, context.temp_allocator)
	return strings.contains(lh, ln)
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
	return app.ui.has_vector_rect ? app.ui.vector_rect : Rect{0, 0, 1000, 600}
}

app_vector_pane_active :: proc(app: ^App_State, mouse_pos: Vec2) -> bool {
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
	vs := &app.vector_space
	pp := &vs.proj_pool
	mouse := vector_screen_to_mm(vs, app_vector_rect_or_default(app), input.mouse_pos)
	rot := app.vec_transform_mode == .Rotate
	if s.stage == .Pivot {
		s.found = false
		app_update_vector_transform(app, input.mouse_pos, true, false)
		if input.mouse_left_dn { app_confirm_vector_transform(app) }
		return
	}
	// GPU previews keep the original poses intact between picks.
	if !app.preview.gpu_active || s.reset_poses {
		for &it in vs.items {
			if !it.in_transform { continue }
			if it.pos_mm != it.tx_origin_mm || it.rot_deg != it.tx_origin_deg {
				app.renderer.vectors_valid = false
				it.pos_mm, it.rot_deg = it.tx_origin_mm, it.tx_origin_deg
			}
			it.sub_origin_mm, it.sub_origin_deg = it.pos_mm, it.rot_deg
		}
		for &tx in vs.curve_tx {
			c := &vs.curves[tx.curve_idx]
			if c.a != tx.orig_a || c.b != tx.orig_b || c.u != tx.orig_u || c.v != tx.orig_v || c.rot_deg != tx.orig_rot_deg {
				app.renderer.vectors_valid = false
				c.a, c.b, c.u, c.v, c.rot_deg = tx.orig_a, tx.orig_b, tx.orig_u, tx.orig_v, tx.orig_rot_deg
			}
			tx.sub_a, tx.sub_b, tx.sub_u, tx.sub_v, tx.sub_rot_deg = c.a, c.b, c.u, c.v, c.rot_deg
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
	indexed := app.preview.gpu_active && len(vs.items) >= 128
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
	for &ac in vs.curves {
		if vs.warp.owner != 0 && ac.parent_id == vs.warp.owner { continue }
		if ac.group != 0 { continue }
		c := art_to_draw(&ac)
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
		if input.mouse_left_dn { app_confirm_vector_transform(app) }
		return
	}
	if !input.mouse_left_dn || !s.found { return }
	switch s.stage {
	case .Off, .Pivot:
	case .Origin:
		s.origin = s.hit
		if rot {
			app.vec_rot_pivot_mm = s.origin
			if app.draw.tool == .Nodes { app.vec_edit_base.p = s.origin }
			app.vec_rot_angle_init = false
			app.vec_rot_accum_rad = 0
			s.stage = .Pivot
			app_set_status(app,"Rotate freely or press A to pick a reference")
		} else {
			s.stage = .Target
			app_set_status(app,"Pick the destination vertex or midpoint")
		}
	case .Reference:
		if s.hit == s.origin { return }
		s.reference = s.hit
		s.stage = .Target
		app_set_status(app,"Pick a point, edge or tangent")
	case .Target:
		app.vec_transform_start_mm = s.origin
		app.vec_axis_lock = .None
		app_update_vector_transform(app,input.mouse_pos,false,false,s.hit,true)
		app_confirm_vector_transform(app)
	}
}

app_begin_vector_transform :: proc(app: ^App_State, mouse_pos: Vec2, ephemeral: bool = false, mode: Vec_Transform_Mode = .Move) {
	nodes := app.draw.tool == .Nodes
	scale_text := !nodes && mode == .Spacing && selected_text(&app.vector_space) != nil
	if mode == .Spacing && !nodes && !scale_text && !path_scale_active(&app.vector_space) && vector_space_selected_count(&app.vector_space) < 2 { return }
	count := 0
	pivot := Vec2_f64{}
	app.profiler.gesture = {}
	if nodes {
		app.vec_grab_mm = vector_screen_to_mm(&app.vector_space,app_vector_rect_or_default(app),mouse_pos)
		n,b,_ := draw_node_bounds(&app.vector_space,gesture=&app.profiler.gesture,grab=&app.vec_grab_mm)
		count,pivot = n,(b.min+b.max)*0.5
		app.vec_edit_base = {action=.Transform,p=pivot,scale=1}
		app.draw.preview = {}
		for &it in app.vector_space.items { it.in_transform = false }
		for &c in app.vector_space.curves { art_set_in_transform(&c, false) }
		clear(&app.vector_space.curve_tx)
	} else { count = app_compute_transform_participants(&app.vector_space) }
	if count == 0 || (mode == .Spacing && count < 2 && !scale_text && !path_scale_active(&app.vector_space)) {
		if nodes { app_set_status(app,"Select editable geometry to transform") }
		return
	}
	vr := app_vector_rect_or_default(app)
	cur_mm := vector_screen_to_mm(&app.vector_space, vr, mouse_pos)
	if !nodes && (mode == .Rotate || mode == .Spacing) {
		ok: bool
		pivot, ok = vector_space_selected_midpoint_mm(&app.vector_space)
		if !ok { return }
	}
	if !nodes {
		for &it in app.vector_space.items {
			if !it.in_transform { continue }
			if app.profiler.gesture.x == 0 { app.profiler.gesture.y = int(it.id) }
			app.profiler.gesture.x += 1
			it.tx_origin_mm = it.pos_mm
			it.tx_origin_deg = it.rot_deg
			it.tx_origin_anchor = it.label_anchor
			it.sub_origin_mm = it.pos_mm
			it.sub_origin_deg = it.rot_deg
		}
		if app.vector_space.curve_tx.allocator.procedure == nil && len(app.vector_space.curves) > 0 {
			app.vector_space.curve_tx = make([dynamic]Art_Curve_Tx, 0, 16, app.vector_space.allocator)
		}
		clear(&app.vector_space.curve_tx)
		for &c, ci in app.vector_space.curves {
			if !art_in_transform(&c) { continue }
			if app.profiler.gesture.x == 0 { app.profiler.gesture.y = int(c.id) }
			app.profiler.gesture.x += 1
			append(&app.vector_space.curve_tx, Art_Curve_Tx{
				curve_idx    = ci,
				orig_a       = c.a,
				orig_b       = c.b,
				orig_u       = c.u,
				orig_v       = c.v,
				orig_rot_deg = c.rot_deg,
				sub_a        = c.a,
				sub_b        = c.b,
				sub_u        = c.u,
				sub_v        = c.v,
				sub_rot_deg  = c.rot_deg,
			})
		}
	}
	app.vec_snap = {}
	app.vec_mode_key = 0
	gpu_active := !nodes && (!app.headless || vector_space_total_count(&app.vector_space) >= 128) && app.renderer.initialized && !app.diff.active
	if gpu_active {
		if len(app.vector_space.curve_tx) > 0 && mode == .Spacing {
			gpu_active = false
		}
		for &it in app.vector_space.items {
			if it.in_transform && (it.kind == .Group || (it.kind != .Label && flat_item_geometric_parent_idx(&app.vector_space, &it) >= 0)) {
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
	app.vec_transform_rotating = (mode == .Rotate)
	app.vec_transform_standalone_rot = (mode == .Rotate)
	app.vec_axis_lock = .None
	app.vec_transform_ephemeral = ephemeral
	app.vec_transform_start_mm = cur_mm
	app.vec_rot_accum_rad = 0
	app.vec_rot_angle_init = false
	app.vec_rot_align = Vec_Rot_Align_State{}
	app.spacing_equal,app.spacing_group = false,false
	app.spacing_groups = 0
	app.vec_spacing_start_dist = 0
	if mode == .Rotate {
		app.vec_rot_pivot_mm = pivot
		d := cur_mm - pivot
		if math.hypot(d.x, d.y) > 1e-3 {
			app.vec_rot_prev_angle = math.atan2(d.y, d.x)
			app.vec_rot_angle_init = true
		}
	} else if mode == .Spacing {
		app.vec_rot_pivot_mm = pivot
		d := cur_mm - pivot
		app.vec_spacing_start_dist = math.hypot(d.x, d.y)
	}
}

app_transform_midpoint :: proc(app: ^App_State) -> (Vec2_f64,bool) {
	if app.draw.tool != .Nodes { return vector_space_selected_midpoint_mm(&app.vector_space) }
	_,b,ok := draw_node_bounds(&app.vector_space,app.draw.preview)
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
	for &it in app.vector_space.items {
		if it.in_transform { it.sub_origin_mm,it.sub_origin_deg = it.pos_mm,it.rot_deg }
	}
	for &tx in app.vector_space.curve_tx {
		c := &app.vector_space.curves[tx.curve_idx]
		tx.sub_a, tx.sub_b, tx.sub_u, tx.sub_v, tx.sub_rot_deg = c.a, c.b, c.u, c.v, c.rot_deg
	}
}

app_set_vector_rotation :: proc(app: ^App_State, want_rotating: bool, mouse_pos: Vec2) {
	if !app.vec_transform_active || app.vec_transform_rotating == want_rotating { return }
	resume_gpu := app.preview.gpu_active || app.vec_rot_align.resume_gpu
	app_materialize_preview(app, true)
	if !want_rotating && app.vec_rot_align.active {
		app_end_rot_edge_align(app)
	}
	app_rebase_transform(app)
	vr := app_vector_rect_or_default(app)
	cur_mm := vector_screen_to_mm(&app.vector_space, vr, mouse_pos)
	app.vec_axis_lock = .None

	if want_rotating {
		pivot, ok := app_transform_midpoint(app)
		if !ok { return }
		app.vec_transform_mode = .Rotate
		app.vec_transform_rotating = true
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
		app.vec_transform_rotating = false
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
	for &it in app.vector_space.items {
		if !it.in_transform { continue }
		if pidx := flat_item_geometric_parent_idx(&app.vector_space, &it); pidx >= 0 {
			p_pos, p_rot := flat_item_world_pose(&app.vector_space, &app.vector_space.items[pidx])
			p_center := p_pos + flat_item_local_size_mm(&app.vector_space, &app.vector_space.items[pidx]) * 0.5
			base_wc := p_center + rotate_vec2_cw_deg(it.sub_origin_mm, p_rot)
			rot_wc := app.vec_rot_pivot_mm + rotate_vec2_cw_deg(base_wc - app.vec_rot_pivot_mm, applied_deg)
			it.pos_mm = rotate_vec2_cw_deg(rot_wc - p_center, -p_rot)
			it.rot_deg = normalize_deg_180(it.sub_origin_deg + applied_deg)
		} else {
			flat_apply_rotation_around_pivot(&app.vector_space, &it, it.sub_origin_mm, it.sub_origin_deg, app.vec_rot_pivot_mm, applied_deg)
		}
	}
	for &tx in app.vector_space.curve_tx {
		art_curve_set_from_origin_rotate(&app.vector_space.curves[tx.curve_idx], &tx, app.vec_rot_pivot_mm, applied_deg)
	}
	if update_hosts { vector_update_hosts(&app.vector_space, true) }
}

app_begin_rot_edge_align :: proc(app: ^App_State) {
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
	if indices.allocator.procedure == nil { indices^ = make([dynamic]int,app.vector_space.allocator) }
	clear(indices)
	for &it,i in app.vector_space.items {
		if it.kind != .Part || !it.in_transform { continue }
		append(indices,i)
	}
	for &c, ci in app.vector_space.curves {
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
	if !app.vec_transform_active || app.vec_transform_mode != .Rotate || !app.vec_rot_align.active { return }
	vr := app_vector_rect_or_default(app)
	cur_mm := vector_screen_to_mm(&app.vector_space, vr, mouse_pos)
	hit_tol_mm := f64(14.0 / max(app.vector_space.zoom, 0.01))

	pp := &app.vector_space.proj_pool
	best_dist := hit_tol_mm + 1.0
	best_p0, best_p1: Vec2_f64
	found := false

	for idx in app.vector_cache.align_items {
		if idx < 0 {
			c := path_preview(art_to_draw(&app.vector_space.curves[-(idx + 1)]), app.draw.preview)
			if c.kind != .Line || draw_len(c.a-c.b) < 1e-3 { continue }
			if d := point_to_segment_dist2d(cur_mm,c.a,c.b); d <= hit_tol_mm && d < best_dist {
				best_dist,best_p0,best_p1,found = d,c.a,c.b,true
			}
			continue
		}
		it := &app.vector_space.items[idx]
		slot := proj_pool_slot(pp, it.proj_id)
		if slot < 0 { continue }
		pb := pp.bboxes[slot]
		base_pos, base_rot := flat_item_world_pose(&app.vector_space, it)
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
	items := make([]Unit,len(vs.items),context.temp_allocator)
	for &it in vs.items { if it.in_transform { it.pos_mm = it.sub_origin_mm } }
	n := 0
	for &it,i in vs.items {
		if !it.in_transform { continue }
		b,ok := flat_item_world_bbox_mm(vs,&it)
		if !ok { b.min = flat_item_world_center_mm(vs,&it); b.max = b.min }
		items[n] = {b,i,n,1,b.min.x}
		n += 1
	}
	if n == 0 { return }
	items = items[:n]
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
		it := &vs.items[u.idx]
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
		it,root := &vs.items[a.idx],&vs.items[items[a.root].idx]
		it.spacing_shift,it.spacing_rate = root.spacing_shift,root.spacing_rate
	}
	app_apply_spacing(app)
}

app_apply_spacing :: proc(app: ^App_State) {
	vs := &app.vector_space
	for &it in vs.items {
		if !it.in_transform { continue }
		d := it.spacing_shift+it.spacing_rate*(app.preview.scale-1)
		if p := flat_item_geometric_parent_idx(vs,&it); p >= 0 {
			_,rot := flat_item_world_pose(vs,&vs.items[p])
			d = rotate_vec2_cw_deg(d,-rot)
		}
		it.pos_mm = it.sub_origin_mm+d
	}
	vector_update_hosts(vs,true)
}

app_update_vector_transform :: proc(app: ^App_State, mouse_pos: Vec2, shift_held: bool, freeze_rot_angle: bool, exact := Vec2_f64{}, use_exact := false, free := false) {
	if !app.vec_transform_active { return }
	vr := app_vector_rect_or_default(app)
	cur_mm := use_exact ? exact : vector_screen_to_mm(&app.vector_space, vr, mouse_pos)

	switch app.vec_transform_mode {
	case .Rotate:
		d := cur_mm - app.vec_rot_pivot_mm
		if math.hypot(d.x, d.y) > 1e-3 {
			ang := math.atan2(d.y, d.x)
			if !app.vec_rot_angle_init || freeze_rot_angle {
				app.vec_rot_prev_angle = ang
				app.vec_rot_angle_init = true
			} else {
				step := ang - app.vec_rot_prev_angle
				if step > math.PI  { step -= 2.0 * math.PI }
				if step < -math.PI { step += 2.0 * math.PI }
				app.vec_rot_accum_rad += step
				app.vec_rot_prev_angle = ang
			}
		}
		raw_deg := app.vec_rot_accum_rad * (180.0 / math.PI)
		inc :: f64(15.0)
		free_angle := shift_held != (app.draw.tool == .Nodes)
		applied_deg := free_angle ? raw_deg : (math.round(raw_deg / inc) * inc)
		app.preview = Preview_Delta{kind = .Rotate, angle_deg = applied_deg, pivot_mm = app.vec_rot_pivot_mm, gpu_active = app.preview.gpu_active}
		if app.preview.gpu_active { return }
		app_apply_vector_rotation_delta(app, applied_deg)
		return
	case .Move:
		delta_mm := cur_mm - app.vec_transform_start_mm
		axis := app.vec_axis_lock
		locked := shift_held && axis == .None
		if locked { delta_mm = draw_lock_delta(delta_mm) }
		if app.draw.tool == .Nodes {
			app.draw.snapped = false
			if (app.draw.dragging || app.vector_space.warp.owner != 0) && !free && !use_exact {
				// Snap the picked control, preserving its grab offset and all relative positions.
				anchor := app.vec_transform_start_mm
				best := f64(1e30)
				if e := &app.vector_space.warp; e.owner != 0 {
					for i in 0 ..< warp_count(&e.mesh) {
						if !e.selected[i] { continue }
						pt := warp_control(e,i,app.vec_edit_base)
						if d := draw_len(pt-app.vec_transform_start_mm); d < best { best,anchor = d,pt }
					}
				} else {
					anchor = draw_transform_point(app.vec_grab_mm,app.vec_edit_base)
				}
				to := anchor+delta_mm
				snap := draw_snap(&app.vector_space,to,true)
				if snap != to && (!locked || draw_on_ray(snap-anchor,delta_mm)) {
					delta_mm = locked ? draw_lock_delta(snap-anchor) : snap-anchor
					snap = anchor+delta_mm
					if axis == .X { snap.y = anchor.y }
					if axis == .Y { snap.x = anchor.x }
					app.draw.snapped,app.draw.snap_point = true,snap
				}
			}
		}
		if axis == .X { delta_mm.y = 0 }
		if axis == .Y { delta_mm.x = 0 }
		if app.draw.tool == .Nodes {
			app.draw.preview = app.vec_edit_base
			app.draw.preview.drag += delta_mm
			return
		}
		app.preview = Preview_Delta{kind = .Move, delta_mm = delta_mm, axis = axis, gpu_active = app.preview.gpu_active}
		if app.preview.gpu_active { return }
		for &it in app.vector_space.items {
			if !it.in_transform { continue }
			if pidx := flat_item_geometric_parent_idx(&app.vector_space, &it); pidx >= 0 {
				_, p_rot := flat_item_world_pose(&app.vector_space, &app.vector_space.items[pidx])
				it.pos_mm = it.sub_origin_mm + rotate_vec2_cw_deg(delta_mm, -p_rot)
			} else {
				it.pos_mm = it.sub_origin_mm + delta_mm
			}
		}
		for &tx in app.vector_space.curve_tx {
			art_curve_set_from_origin_translate(&app.vector_space.curves[tx.curve_idx], &tx, delta_mm)
		}
	case .Spacing:
		scale := f64(1.0)
		if app.vec_spacing_start_dist > 1.0 {
			cur_dist := math.hypot(cur_mm.x - app.vec_rot_pivot_mm.x, cur_mm.y - app.vec_rot_pivot_mm.y)
			scale = cur_dist / app.vec_spacing_start_dist
		} else {
			scale = max(0.0, 1.0 + (cur_mm.x - app.vec_transform_start_mm.x) / 100.0)
		}
		app.preview = Preview_Delta{kind = .Spacing, pivot_mm = app.vec_rot_pivot_mm, scale = scale, axis = app.vec_axis_lock, gpu_active = app.preview.gpu_active}
		if app.scaling_text {
			if it := selected_text(&app.vector_space); it != nil {
				app.preview.scale = max(scale,1.0/it.text_height_mm)
			}
			return
		}
		if app.draw.tool == .Nodes || path_scale_active(&app.vector_space) {
			app.draw.preview = {action=.Transform,p=app.vec_rot_pivot_mm,scale=max(1e-6,scale),axis=app.vec_axis_lock,whole=app.draw.tool != .Nodes}
			return
		}
		if app.preview.gpu_active { return }
		if app.spacing_equal || app.spacing_group { app_apply_spacing(app); return }
		frames := path_frames(&app.vector_space,true)
		for &it in app.vector_space.items {
			if !it.in_transform { continue }
			if pidx := flat_item_geometric_parent_idx(&app.vector_space, &it); pidx >= 0 {
				p_pos, p_rot := flat_item_world_pose(&app.vector_space, &app.vector_space.items[pidx])
				p_center := p_pos + flat_item_local_size_mm(&app.vector_space, &app.vector_space.items[pidx]) * 0.5
				base_wc := p_center + rotate_vec2_cw_deg(it.sub_origin_mm, p_rot)
				offset := (base_wc - app.vec_rot_pivot_mm) * (scale - 1.0)
				if app.vec_axis_lock == .X { offset.y = 0 }
				if app.vec_axis_lock == .Y { offset.x = 0 }
				it.pos_mm = it.sub_origin_mm + rotate_vec2_cw_deg(offset, -p_rot)
			} else {
				base_wc := it.sub_origin_mm + flat_item_local_size_mm(&app.vector_space, &it) * 0.5
				offset := (base_wc - app.vec_rot_pivot_mm) * (scale - 1.0)
				if app.vec_axis_lock == .X { offset.y = 0 }
				if app.vec_axis_lock == .Y { offset.x = 0 }
				it.pos_mm = it.sub_origin_mm + offset
			}
		}
		for &tx in app.vector_space.curve_tx {
			ci := tx.curve_idx
			c := &app.vector_space.curves[ci]
			base_wc: Vec2_f64
			if ci < len(frames) && frames[ci].valid {
				base_wc = (frames[ci].box.min + frames[ci].box.max) * 0.5
			} else {
				tmp := c^
				tmp.a, tmp.b, tmp.u, tmp.v = tx.sub_a, tx.sub_b, tx.sub_u, tx.sub_v
				b := draw_bounds(art_to_draw(&tmp))
				base_wc = (b.min + b.max) * 0.5
			}
			offset := (base_wc - app.vec_rot_pivot_mm) * (scale - 1.0)
			if app.vec_axis_lock == .X { offset.y = 0 }
			if app.vec_axis_lock == .Y { offset.x = 0 }
			art_curve_set_from_origin_translate(c, &tx, offset)
		}
	}
	vector_update_hosts(&app.vector_space, true)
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
	for &it in app.vector_space.items {
		if !it.in_transform { continue }
		delta := app.preview.delta_mm
		if app.vec_transform_mode == .Spacing {
			center := flat_item_world_center_mm(&app.vector_space, &it)
			delta = (center-app.preview.pivot_mm)*(app.preview.scale-1)
			if app.preview.axis == .X { delta.y = 0 }
			if app.preview.axis == .Y { delta.x = 0 }
		}
		if parent := flat_item_geometric_parent_idx(&app.vector_space, &it); parent >= 0 {
			_, angle := flat_item_world_pose(&app.vector_space, &app.vector_space.items[parent])
			delta = rotate_vec2_cw_deg(delta, -angle)
		}
		it.pos_mm = it.sub_origin_mm+delta
	}
	for &tx in app.vector_space.curve_tx {
		c := &app.vector_space.curves[tx.curve_idx]
		delta := app.preview.delta_mm
		if app.vec_transform_mode == .Spacing {
			b := draw_bounds(art_to_draw(c))
			delta = ((b.min + b.max) * 0.5 - app.preview.pivot_mm) * (app.preview.scale - 1)
			if app.preview.axis == .X { delta.y = 0 }
			if app.preview.axis == .Y { delta.x = 0 }
		}
		art_curve_set_from_origin_translate(c, &tx, delta)
	}
}

app_confirm_vector_transform :: proc(app: ^App_State) {
	app.draw.dragging,app.draw.snapped = false,false
	if app.vec_transform_active && app.scaling_text {
		app.scaling_text,app.vec_transform_active = false,false
		app.vec_mode_key,app.vec_transform_mode,app.vec_axis_lock = 0,.Move,.None
		if it := selected_text(&app.vector_space); it != nil {
			it.in_transform = false
			_ = app_execute_command(app,Cmd_Set_Label_Height{item_id=it.id,text_height_mm=it.text_height_mm*app.preview.scale,centered=true})
		}
		return
	}
	if app.vec_transform_active && (app.draw.tool == .Nodes || app.draw.preview.whole) {
		if app.vec_rot_align.active { app_end_rot_edge_align(app) }
		app.vec_snap = {}
		for &it in app.vector_space.items { it.in_transform,it.ephemeral,it.prev_selected = false,false,false }
		for &c in app.vector_space.curves { art_set_in_transform(&c, false); art_set_ephemeral(&c, false); art_set_prev_selected(&c, false) }
		clear(&app.vector_space.curve_tx)
		app.vec_transform_ephemeral = false
		app.vec_transform_active,app.vec_transform_rotating,app.vec_transform_standalone_rot = false,false,false
		app.vec_mode_key,app.vec_transform_mode,app.vec_axis_lock = 0,.Move,.None
		if app.draw.preview.action == .Transform { _ = app_execute_command(app,app.draw.preview) }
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
	pose: [2]int
	art_only := !app.vec_transform_ephemeral
	sheet_moved := false
	changed := app.vec_transform_ephemeral
	clear(&app.pending_undo_deltas)
	delta_limit := app_undo_delta_limit(vector_space_total_count(&app.vector_space))
	record_delta := !app.vec_transform_ephemeral && delta_limit > 0
	for &it,i in app.vector_space.items {
		if (it.kind == .Part || it.kind == .Sheet) && !it.in_transform { whole_move = false }
		if it.in_transform {
			if it.kind == .Sheet { sheet_moved = true; record_delta = false; clear(&app.pending_undo_deltas) }
			if it.pos_mm != it.tx_origin_mm || it.rot_deg != it.tx_origin_deg || it.label_anchor != it.tx_origin_anchor {
				changed = true
				if record_delta {
					if len(app.pending_undo_deltas) < delta_limit {
						orig := it
						orig.pos_mm, orig.rot_deg, orig.label_anchor = it.tx_origin_mm, it.tx_origin_deg, it.tx_origin_anchor
						orig.in_transform, orig.ephemeral, orig.prev_selected = false, false, false
						append(&app.pending_undo_deltas, Undo_Delta_Slot{slot = i, before = pack_flat_item(orig)})
					} else {
						record_delta = false
						clear(&app.pending_undo_deltas)
					}
				}
			}
			art_only = false
			if pose.y == 0 { pose.x = i }
			pose.y = i+1
		}
		it.in_transform = false
		it.ephemeral = false
		it.prev_selected = false
	}
	base := len(app.vector_space.items)
	for &tx in app.vector_space.curve_tx {
		c := &app.vector_space.curves[tx.curve_idx]
		slot := base + tx.curve_idx
		if c.a != tx.orig_a || c.b != tx.orig_b || c.u != tx.orig_u || c.v != tx.orig_v || c.rot_deg != tx.orig_rot_deg {
			changed = true
			if record_delta {
				if len(app.pending_undo_deltas) < delta_limit {
					orig := c^
					orig.a, orig.b, orig.u, orig.v, orig.rot_deg = tx.orig_a, tx.orig_b, tx.orig_u, tx.orig_v, tx.orig_rot_deg
					art_set_in_transform(&orig, false)
					art_set_ephemeral(&orig, false)
					art_set_prev_selected(&orig, false)
					before_p := draw_pack_curve(art_to_draw(&orig), orig.id, orig.parent_id)
					before_p.flags |= orig.targets << 1
					append(&app.pending_undo_deltas, Undo_Delta_Slot{slot = slot, before = before_p})
				} else {
					record_delta = false
					clear(&app.pending_undo_deltas)
				}
			}
		}
		if pose.y == 0 { pose.x = slot } else { pose.x = min(pose.x, slot) }
		pose.y = max(pose.y, slot + 1)
	}
	if sheet_moved || !record_delta { clear(&app.pending_undo_deltas) }
	for &c in app.vector_space.curves {
		art_set_in_transform(&c, false)
		art_set_ephemeral(&c, false)
		art_set_prev_selected(&c, false)
	}
	clear(&app.vector_space.curve_tx)
	app.vec_transform_active = false
	app.vec_transform_rotating = false
	app.vec_transform_standalone_rot = false
	app.vec_transform_mode = .Move
	app.vec_axis_lock = .None
	app.vec_transform_ephemeral = false
	app.vec_rot_align = Vec_Rot_Align_State{}
	app_preview_clear(app)
	if !changed {
		clear(&app.pending_undo_deltas)
		return
	}
	if !art_only { pose = {} }
	_ = app_execute_command(app, Cmd_Commit_Transform{whole_move = whole_move, art_only = art_only, pose = pose})
}

app_cancel_vector_transform :: proc(app: ^App_State) {
	app.scaling_text = false
	unchanged := app.preview.gpu_active && !app.vec_transform_ephemeral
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
		clear(&app.vector_space.curve_tx)
		draw_adopt_strokes(app)
		vector_index_items(&app.vector_space)
		if app.vector_space.effect_id != 0 { _ = effect_refresh(app) }
		app_set_status(app, "Cancelled")
	} else {
		for &it in app.vector_space.items {
			if it.in_transform && app.draw.tool != .Nodes {
				it.pos_mm = it.tx_origin_mm
				it.rot_deg = it.tx_origin_deg
				it.label_anchor = it.tx_origin_anchor
			}
			it.in_transform = false
		}
		if app.draw.tool != .Nodes {
			for &tx in app.vector_space.curve_tx {
				c := &app.vector_space.curves[tx.curve_idx]
				c.a, c.b, c.u, c.v, c.rot_deg = tx.orig_a, tx.orig_b, tx.orig_u, tx.orig_v, tx.orig_rot_deg
			}
		}
		for &c in app.vector_space.curves { art_set_in_transform(&c, false) }
		clear(&app.vector_space.curve_tx)
	}
	app.vec_transform_active = false
	app.vec_transform_rotating = false
	app.vec_transform_standalone_rot = false
	app.vec_transform_mode = .Move
	app.vec_axis_lock = .None
	app.vec_transform_ephemeral = false
	app.vec_rot_align = Vec_Rot_Align_State{}
	if !unchanged { vector_space_recompute_ids(&app.vector_space) }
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

app_restore_vector_align_origins :: proc(app: ^App_State) {
	app.renderer.vectors_valid = false
	for &it in app.vector_space.items {
		it.pos_mm = it.tx_origin_mm
		it.rot_deg = it.tx_origin_deg
		it.label_anchor = it.tx_origin_anchor
	}
	for &tx in app.vector_space.curve_tx {
		if tx.curve_idx >= 0 && tx.curve_idx < len(app.vector_space.curves) {
			c := &app.vector_space.curves[tx.curve_idx]
			c.a, c.b, c.u, c.v, c.rot_deg = tx.orig_a, tx.orig_b, tx.orig_u, tx.orig_v, tx.orig_rot_deg
		}
	}
}

app_begin_vector_align :: proc(app: ^App_State, mouse_pos: Vec2, center_mode: bool) {
	_, ref_b, ok := vector_space_align_target_info(&app.vector_space)
	if app.draw.tool == .Nodes {
		n,b,_ := draw_node_bounds(&app.vector_space)
		ref_b,ok = b,n >= 2
	}
	if !ok {
		if app.draw.tool == .Nodes { app_set_status(app,"Select two or more points to align") }
		else { app_set_status(app, "Align: select 2+ items or a Part/Label inside a parent/Sheet") }
		return
	}
	for &it in app.vector_space.items {
		it.tx_origin_mm = it.pos_mm
		it.tx_origin_deg = it.rot_deg
		it.tx_origin_anchor = it.label_anchor
	}
	if app.vector_space.curve_tx.allocator.procedure == nil && len(app.vector_space.curves) > 0 {
		app.vector_space.curve_tx = make([dynamic]Art_Curve_Tx, 0, 16, app.vector_space.allocator)
	}
	clear(&app.vector_space.curve_tx)
	_, include_curves, _ := vector_space_collect_include_masks(&app.vector_space, context.temp_allocator)
	for &c, ci in app.vector_space.curves {
		if !include_curves[ci] { continue }
		append(&app.vector_space.curve_tx, Art_Curve_Tx{
			curve_idx    = ci,
			orig_a       = c.a,
			orig_b       = c.b,
			orig_u       = c.u,
			orig_v       = c.v,
			orig_rot_deg = c.rot_deg,
		})
	}
	vr := app_vector_rect_or_default(app)
	app.vec_lmb_down = false
	app.design_lmb_down = false
	app.vec_align = Vec_Align_State{
		active       = true,
		center_mode  = center_mode,
		mode         = .None,
		start_px     = mouse_pos,
		start_mm     = vector_screen_to_mm(&app.vector_space, vr, mouse_pos),
		ref_bbox_mm  = ref_b,
		has_ref_bbox = true,
	}
}

app_update_vector_align :: proc(app: ^App_State, mouse_pos: Vec2, center_mode: bool) {
	if !app.vec_align.active { return }
	d_px := mouse_pos - app.vec_align.start_px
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
	if new_mode != app.vec_align.mode || center_mode != app.vec_align.center_mode {
		app_restore_vector_align_origins(app)
		app.vec_align.center_mode = center_mode
		app.vec_align.mode = new_mode
		if app.draw.tool == .Nodes {
			b := app.vec_align.ref_bbox_mm
			app.draw.preview = {action=.Transform,p=b.min,drag=b.max,align=new_mode,scale=1}
			app.vec_align.moved_any = new_mode != .None
		} else if new_mode != .None {
			moved, ref_b, ok := vector_space_align_selected(&app.vector_space, new_mode, &app.pool, &app.vec_align.ref_bbox_mm)
			app.vec_align.moved_any = ok && moved > 0
			if ok {
				app.vec_align.ref_bbox_mm = ref_b
				app.vec_align.has_ref_bbox = true
			}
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
		mode := app.vec_align.mode
		vector_commit_alignment(&app.vector_space)
		app_push_undo_snapshot(app)
		app_set_status(app, "Aligned %s", align_mode_label(mode))
	} else {
		app_restore_vector_align_origins(app)
	}
	app.vec_align = Vec_Align_State{suppressed_until_up = suppress_until_up}
	clear(&app.vector_space.curve_tx)
}

app_cancel_vector_align :: proc(app: ^App_State, suppress_until_up: bool) {
	if !app.vec_align.active { return }
	app_restore_vector_align_origins(app)
	clear(&app.vector_space.curve_tx)
	app.vec_align = Vec_Align_State{suppressed_until_up = suppress_until_up}
	app.draw.preview = {}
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
	if axis == 0 {
		ext := pattern_axis_extent_mm(p.base_bbox_mm, p.dir_1)
		if p.has_typed_1 {
			step_mag := p.distribute_mode \
				? (p.typed_val_1_mm / f64(max(p.count_1 - 1, 1))) \
				: (ext + p.typed_val_1_mm)
			p.step_1_mm = p.dir_1 * step_mag
			p.gap_1_mm = step_mag - ext
		} else {
			p.gap_1_mm = math.hypot(p.step_1_mm.x, p.step_1_mm.y) - ext
		}
	} else {
		ext := pattern_axis_extent_mm(p.base_bbox_mm, p.dir_2)
		if p.has_typed_2 {
			step_mag := p.distribute_mode \
				? (p.typed_val_2_mm / f64(max(p.count_2 - 1, 1))) \
				: (ext + p.typed_val_2_mm)
			p.step_2_mm = p.dir_2 * step_mag
			p.gap_2_mm = step_mag - ext
		} else {
			p.gap_2_mm = math.hypot(p.step_2_mm.x, p.step_2_mm.y) - ext
		}
	}
}

app_begin_vector_pattern :: proc(app: ^App_State, mouse_pos: Vec2) {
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
	dist_px := math.hypot(raw.x, raw.y) * zoom

	if p.active_axis == 0 {
		dir := p.dir_1
		step_mag := math.hypot(p.step_1_mm.x, p.step_1_mm.y)
		if dist_px >= 6.0 {
			if alt_held {
				ang := math.atan2(raw.y, raw.x)
				step_rad := 15.0 * (math.PI / 180.0)
				snapped := math.round(ang / step_rad) * step_rad
				dir = {math.cos(snapped), math.sin(snapped)}
				p.dir_1_locked = true
			} else if !p.dir_1_locked {
				if math.abs(raw.x) >= math.abs(raw.y) {
					dir = {(raw.x >= 0) ? 1.0 : -1.0, 0.0}
				} else {
					dir = {0.0, (raw.y >= 0) ? 1.0 : -1.0}
				}
			}
			ext := pattern_axis_extent_mm(p.base_bbox_mm, dir)
			if !p.has_typed_1 {
				mag_mm := max(0.0, raw.x * dir.x + raw.y * dir.y)
				if p.distribute_mode {
					step_mag = mag_mm / f64(max(p.count_1 - 1, 1))
				} else {
					step_mag = mag_mm
					if math.abs(step_mag - ext) * zoom <= 6.0 {
						step_mag = ext
					}
				}
			}
		}
		p.dir_1 = dir
		if p.has_typed_1 {
			app_pattern_recalc_axis_step(app, 0)
		} else {
			ext := pattern_axis_extent_mm(p.base_bbox_mm, p.dir_1)
			p.step_1_mm = p.dir_1 * step_mag
			p.gap_1_mm = step_mag - ext
		}
		if !p.dir_2_locked {
			perp := Vec2_f64{-p.dir_1.y, p.dir_1.x}
			if p.dir_2.x * perp.x + p.dir_2.y * perp.y < 0 {
				perp = -perp
			}
			p.dir_2 = perp
			if p.rectangular {
				sm2 := math.hypot(p.step_2_mm.x, p.step_2_mm.y)
				p.step_2_mm = p.dir_2 * sm2
				p.gap_2_mm = sm2 - pattern_axis_extent_mm(p.base_bbox_mm, p.dir_2)
			}
		}
	} else {
		dir := p.dir_2
		step_mag := math.hypot(p.step_2_mm.x, p.step_2_mm.y)
		if alt_held && dist_px >= 6.0 {
			ang := math.atan2(raw.y, raw.x)
			step_rad := 15.0 * (math.PI / 180.0)
			snapped := math.round(ang / step_rad) * step_rad
			dir = {math.cos(snapped), math.sin(snapped)}
			p.dir_2_locked = true
			ext := pattern_axis_extent_mm(p.base_bbox_mm, dir)
			if !p.has_typed_2 {
				mag_mm := max(0.0, raw.x * dir.x + raw.y * dir.y)
				if p.distribute_mode {
					step_mag = mag_mm / f64(max(p.count_2 - 1, 1))
				} else {
					step_mag = mag_mm
					if math.abs(step_mag - ext) * zoom <= 6.0 {
						step_mag = ext
					}
				}
			}
		} else if p.dir_2_locked {
			if dist_px >= 6.0 && !p.has_typed_2 {
				ext := pattern_axis_extent_mm(p.base_bbox_mm, dir)
				mag_mm := max(0.0, raw.x * dir.x + raw.y * dir.y)
				if p.distribute_mode {
					step_mag = mag_mm / f64(max(p.count_2 - 1, 1))
				} else {
					step_mag = mag_mm
					if math.abs(step_mag - ext) * zoom <= 6.0 {
						step_mag = ext
					}
				}
			}
		} else {
			perp := Vec2_f64{-p.dir_1.y, p.dir_1.x}
			proj := raw.x * perp.x + raw.y * perp.y
			if math.abs(proj) * zoom >= 6.0 {
				dir = (proj >= 0) ? perp : -perp
				ext := pattern_axis_extent_mm(p.base_bbox_mm, dir)
				if !p.has_typed_2 {
					mag_mm := math.abs(proj)
					if p.distribute_mode {
						step_mag = mag_mm / f64(max(p.count_2 - 1, 1))
					} else {
						step_mag = mag_mm
						if math.abs(step_mag - ext) * zoom <= 6.0 {
							step_mag = ext
						}
					}
				}
			}
		}
		p.dir_2 = dir
		if p.has_typed_2 {
			app_pattern_recalc_axis_step(app, 1)
		} else {
			ext := pattern_axis_extent_mm(p.base_bbox_mm, p.dir_2)
			p.step_2_mm = p.dir_2 * step_mag
			p.gap_2_mm = step_mag - ext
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
	was_dist := p.distribute_mode
	p.distribute_mode = !was_dist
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
	case .Label_Height: return it.text_height_mm, it.kind == .Label
	}
	return 0, false
}

app_inspector_begin_edit :: proc(app: ^App_State, field: Inspector_Field, item_id: u32, initial: string) {
	app.font_menu_item = 0
	app.inspector_edit.field = field
	app.inspector_edit.item_id = item_id
	app.inspector_edit.input.multiline = field == .Label_Text
	numeric := field != .Sheet_ID && field != .Label_Parent && field != .Label_Text
	bulk := numeric && app.vector_space.warp.owner == 0 && vector_space_selected_count(&app.vector_space) > 1
	ui_text_input_set(&app.inspector_edit.input, bulk ? "$" : initial)
	app.inspector_edit.input.mark = 0
	app.inspector_edit.input.cursor = app.inspector_edit.input.len
}

app_inspector_command :: proc(app: ^App_State) -> Command {
	ed := &app.inspector_edit
	if ed.field == .None { return nil }

	idx := vector_space_find_by_id(&app.vector_space, ed.item_id)
	txt := ui_text_input_str(&ed.input)
	if idx < 0 {
		cidx := vector_space_find_curve_by_id(&app.vector_space, ed.item_id)
		if cidx < 0 { return nil }
		c := &app.vector_space.curves[cidx]
		#partial switch ed.field {
		case .Pos_X, .Pos_Y, .Rot_Deg:
			if !art_selected(c) || txt == "$" { return nil }
			if vector_space_selected_count(&app.vector_space) == 1 {
				frames := path_frames(&app.vector_space)
				if cidx < len(frames) && frames[cidx].valid && txt == fmt.tprintf("%.2f", path_number(frames[cidx], ed.field)) { return nil }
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
	case .None:
	case .Pos_X, .Pos_Y, .Rot_Deg, .Sheet_W, .Sheet_H, .Label_Height:
		if !it.selected || txt == "$" { return nil }
		// Accepting the displayed value must preserve any hidden precision.
		if vector_space_selected_count(&app.vector_space) == 1 {
			value, ok := inspector_number(it, ed.field)
			if ok && txt == fmt.tprintf("%.2f", value) { return nil }
		}
		return Cmd_Edit_Selected{ed.field, txt}
	case .Sheet_ID:
		if r, ok := sheet_str_to_rank(txt); ok {
			return Cmd_Set_Sheet_Rank{item_id = it.id, rank = r}
		}

	case .Label_Text:
		if it.selected && strings.trim_space(txt) != "" && txt != flat_item_name(&app.vector_space,it) {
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
	matches := make([]string,len(TEXT_FONTS)+len(c.names),context.temp_allocator)
	count := 0
	for name in TEXT_FONTS {
		if query != "" && !fuzzy_match_ci(name,query) { continue }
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
			if !prefix && !fuzzy_match_ci(name,query) { continue }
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
	case .Text_Instr_Note:
		s := &app.instr
		if ke.vk == VK_ESCAPE { s.editing_note, s.editing_color = false, false }
		else if ke.vk == VK_TAB || ke.vk == VK_RETURN {
			label := ui_text_input_str(&s.note)
			if s.editing_color {
				if _, ok := instr_color(label); !ok { app_set_status(app, "Use #RRGGBB or Auto"); input_event_consume(ev); return true }
				app_push_command(app, Cmd_Instr{action = .Color, text = label})
			} else {
				if len(label) > 96 { app_set_status(app, "Note exceeds 96 bytes"); input_event_consume(ev); return true }
				if label != "" {
					cmd := Cmd_Instr{action = .Note, text = strings.clone(label, context.temp_allocator), delta = instr_center(s, {96, 24})}
					if s.note_target >= 0 { cmd.action, cmd.id = .Edit_Note, u32(s.note_target) }
					app_push_command(app, cmd)
				}
			}
			s.editing_note, s.editing_color = false, false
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
		if ke.vk == VK_ESCAPE {
			app_push_command(app, Cmd_Open_Palette{kind = .None})
		} else if ke.vk == VK_UP {
			app.palette.sel_idx = max(0, app.palette.sel_idx - 1)
		} else if ke.vk == VK_DOWN {
			app.palette.sel_idx += 1
		} else if ke.vk == VK_RETURN {
			items := app_build_palette_items(app)
			q := ui_text_input_str(&app.palette.input)
			matched_idx := 0
			for item in items {
				if fuzzy_match_ci(item.title, q) {
					if matched_idx == app.palette.sel_idx {
						if ke.ctrl {
							if open_cmd, is_open := item.cmd.(Cmd_Open_View); is_open {
								app_push_command(app, Cmd_Begin_KB_Insert{
									view_kind    = open_cmd.view_kind,
									target_panel = open_cmd.panel_id,
								})
								break
							}
						}
						palette_choose(app, item.cmd)
						break
					}
					matched_idx += 1
				}
			}
		} else {
			_, changed := ui_text_input_handle_key(&app.palette.input, ke^)
			if changed { app.palette.sel_idx = 0 }
		}
		input_event_consume(ev)
		return true
	case .Text_Pane_Search:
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
				app_push_command(app, Cmd_Format_Text{family = name, mask = TEXT_FONT_MASK})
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
			if app.inspector_edit.field == .Label_Text && !ke.ctrl {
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
	case .Modal_Instr_Edit:
		instr_edit_key(app, ke^)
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
	if app.studio == .Instructions {
		if ke.scan != 0 { ke.vk = studio_key(ke.scan) }
		if ke.repeated || ke.vk == 0 { input_event_consume(ev); return true }
		if instr_key(app, ke^, focused_node, input.mouse_pos) { input_event_consume(ev); return true }
		if !ke.ctrl {
			if ke.vk == VK_TAB { app_push_command(app, Cmd_Focus_Panel_Cycle{delta = ke.shift ? -1 : 1}) }
			if ke.vk == VK_SPACE { app_push_command(app, Cmd_Open_Palette{kind = .Command, target_panel = app.panels.focused}) }
			input_event_consume(ev)
			return true
		}
		if ke.vk != 'E' && ke.vk != '1' && ke.vk != '2' && ke.vk != 'G' && ke.vk != 'R' && ke.vk != 'Z' && ke.vk != 'S' && ke.vk != 'F' && ke.vk != 'T' && ke.vk != 'W' && ke.vk != VK_TAB {
			input_event_consume(ev)
			return true
		}
		return false
	}
	#partial switch modal {
	case .Modal_Visual_Chord:
		if ke.vk == 0x10 || ke.vk == 0x11 || ke.vk == 0x12 { input_event_consume(ev); return true }
		app.visual_mode = false
		switch ke.vk {
		case 'E': app_push_command(app, Cmd_Isolate_Selection{})
		case 'A': app_push_command(app, Cmd_Show_All{})
		case 'F': app_push_command(app, Cmd_Isolate_Unlaid{})
		case 'D': app_push_command(app, Cmd_Isolate_Laid{})
		case 'S': app_push_command(app, Cmd_Toggle_Markings{})
		case VK_ESCAPE, VK_SPACE: app_set_status(app, "Visual mode cancelled")
		}
		input_event_consume(ev)
		return true
	case .Modal_Draw_Chord:
		if ke.repeated || ke.vk == 0x10 { input_event_consume(ev); return true }
		app.draw_pending = false
		tool := draw_tool_key(int(ke.vk))
		if ke.shift && ke.vk == 'C' { tool = .Contours }
		if !ke.ctrl && !ke.alt && tool != .Off { _ = app_execute_command(app, Cmd_Draw{action = .Tool, tool = tool}) }
		input_event_consume(ev)
		return true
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
				for &it in app.vector_space.items {
					if it.in_transform { it.pos_mm = it.sub_origin_mm }
				}
				for &tx in app.vector_space.curve_tx {
					c := &app.vector_space.curves[tx.curve_idx]
					c.a, c.b, c.u, c.v, c.rot_deg = tx.sub_a, tx.sub_b, tx.sub_u, tx.sub_v, tx.sub_rot_deg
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
		case 'C':
			if app.vec_transform_mode != .Spacing && app.vec_snap.stage == .Off && !app.vec_rot_align.active {
				if app.draw.tool == .Nodes {
					app.draw.preview, app.draw.snapped = {}, false
					app.vec_edit_base = {action = .Transform, scale = 1}
				}
				app.preview.delta_mm = {}
				app.preview.angle_deg = 0
				app.vec_snap = {stage = .Origin, reset_poses = true}
				app.vec_mode_key = 0
				app_set_status(app, "Pick a vertex or midpoint on the selection")
			}
		case 'A':
			if app.vec_snap.stage == .Pivot {
				if app.draw.tool == .Nodes { app.draw.preview = {} }
				app.vec_align.suppressed_until_up = true
				app.preview.angle_deg = 0
				app.vec_snap.stage = .Reference
				app_set_status(app, "Pick the reference direction")
			}
		case VK_RETURN:
			if app.vec_snap.stage == .Off { app_confirm_vector_transform(app) }
		case VK_ESCAPE, VK_SPACE:
			app_cancel_vector_transform(app)
		case 'X':
			if !ke.ctrl && !ke.alt && app.vec_transform_mode != .Rotate {
				app.vec_axis_lock = (app.vec_axis_lock == .X) ? .None : .X
			}
		case 'V', 'Y':
			if !ke.ctrl && !ke.alt && app.vec_transform_mode != .Rotate {
				app.vec_axis_lock = (app.vec_axis_lock == .Y) ? .None : .Y
			}
		}
		if (ke.vk == 'X' || ke.vk == 'V' || ke.vk == 'Y') && (app.spacing_equal || app.spacing_group) { app_prepare_spacing(app) }
		input_event_consume(ev)
		return true
	case .Modal_Align:
		switch ke.vk {
		case VK_RETURN: app_confirm_vector_align(app, true)
		case VK_ESCAPE, VK_SPACE: app_cancel_vector_align(app, true)
		}
		input_event_consume(ev)
		return true
	case .Modal_Pattern:
		switch ke.vk {
		case 'F':
			if !ke.ctrl && !ke.alt { app.vec_pattern.alternate_flip = !app.vec_pattern.alternate_flip }
		case VK_RETURN:
			app_confirm_vector_pattern(app)
		case VK_ESCAPE, VK_SPACE:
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
		filter: Auto_Select
		switch ke.vk {
		case 'C': filter = .Components
		case 'S': filter = .Sheets
		case 'T': filter = .Text
		case 'V', 'N': filter = .Nodes
		case 'A':
			filter = .Everything
			app.vec_align.suppressed_until_up = true
		case:
			app_set_status(app, "Auto select cancelled")
			input_event_consume(ev)
			return true
		}
		_ = app_execute_command(app, Cmd_Draw{action = .Auto_Select, filter = filter})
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
	if ke.alt && app.diff.active && (ke.vk == 'D' || ke.vk == 'A') {
		app_push_command(app, ke.vk == 'A' ? Command(Cmd_Prev_Diff_Change{unresolved_only = true}) : Command(Cmd_Next_Diff_Change{unresolved_only = true}))
		input_event_consume(ev)
		return true
	}
	if ke.vk == VK_SPACE {
		app_push_command(app, Cmd_Open_Palette{kind = .Command, target_panel = app.panels.focused})
		input_event_consume(ev)
		return true
	}
	if ke.vk == VK_F7 {
		app_push_command(app, ke.shift ? Command(Cmd_Prev_Diff_Change{unresolved_only = true}) : Command(Cmd_Next_Diff_Change{unresolved_only = true}))
		input_event_consume(ev)
		return true
	}
	return false
}

app_route_stage_studio :: proc(app: ^App_State, ev: ^Input_Event, input: UI_Input) -> bool {
	if ev.consumed || ev.kind != .Key { return false }
	ke := &ev.key
	if !ke.ctrl && !ke.alt && (app_vector_pane_active(app, input.mouse_pos) || app.draw.tool != .Off) {
		if ke.shift && ke.vk >= '1' && ke.vk <= '3' {
			if !ke.repeated {
				_ = app_execute_command(app, Cmd_Draw{action = .Tool, tool = ke.vk == '2' ? .Nodes : .Off, parts_only = ke.vk == '3'})
			}
			input_event_consume(ev)
			return true
		}
		if ke.shift && ke.vk == 'G' && !app.vec_lmb_down {
			app.auto_select_pending = true
			input_event_consume(ev)
			return true
		}
		if ke.vk == VK_TAB {
			_ = app_execute_command(app, Cmd_Draw{action = .Tool, tool = app.draw.tool == .Off ? .Nodes : .Off})
			input_event_consume(ev)
			return true
		}
		if ke.vk == VK_ESCAPE {
			if app.vec_lmb_down {
				app.vec_lmb_down, app.ui.box_select.active = false, false
				input_event_consume(ev)
				return true
			} else if (app.draw.tool == .Nodes || app.draw.tool == .Off) && warp_suspended(&app.vector_space) >= 0 {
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
		last_mode := app.draw.tool == .Nodes ? u32('5') : u32('3')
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
			} else if vector_space_selected_count(&app.vector_space) > 0 {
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
			if (app_vector_pane_active(app, input.mouse_pos) || vector_space_selected_count(&app.vector_space) > 0) &&
				vector_space_selected_count(&app.vector_space) > 0 {
				if app_execute_command(app, Cmd_Duplicate_Selected_Flats{ephemeral = true}) {
					app_begin_vector_transform(app, input.mouse_pos, true)
				}
			}
			input_event_consume(ev)
			return true
		}
	case 'A':
		if app_vector_pane_active(app, input.mouse_pos) && !app.vec_align.suppressed_until_up {
			app_begin_vector_align(app, input.mouse_pos, input.e_held)
			app.vec_mode_key, app.vec_mode_timer = 'A', timer_start()
			input_event_consume(ev)
			return true
		}
	case 'S':
		if selected_text(&app.vector_space) != nil || (app_vector_pane_active(app, input.mouse_pos) && (app.draw.tool == .Nodes || path_scale_active(&app.vector_space) || vector_space_selected_count(&app.vector_space) >= 2)) {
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
	case 'R':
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
				if app_execute_command(app, Cmd_Add_Label{parent_id = pid, text_height_mm = 8.0, anchor = .Free, ephemeral = true}) {
					app_begin_vector_transform(app, input.mouse_pos, true)
				}
			}
			input_event_consume(ev)
			return true
		}
	case 'G':
		if app_vector_pane_active(app, input.mouse_pos) {
			app_begin_vector_transform(app, input.mouse_pos, false)
			if app.vec_transform_active { app.vec_mode_key, app.vec_mode_timer = ke.vk, timer_start() }
			input_event_consume(ev)
			return true
		}
	case 'T':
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
		if app.diff.relink_active {
			app_push_command(app, Cmd_Cancel_Relink_Picker{})
		} else if app.flat_face_select_active {
			app_push_command(app, Cmd_Stop_Flat_Face_Select{cancel = true})
		} else if app.ui.drag_tab.active {
			app.ui.drag_tab.active = false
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

	if input.focus_lost || input.mouse_left_dn || input.mouse_right_dn {
		app.draw_pending, app.visual_mode, app.auto_select_pending = false, false, false
		app.instr.prefix = 0
	}
	for i in 0 ..< q.count {
		ev := &q.events[i]
		if ev.consumed || ev.kind != .Key { continue }
		// Keep native text and navigation events intact until the studio shortcut layer.
		list_input := app.palette.kind != .None || app.font_menu_item != 0 || (focused_node != nil && focused_node.search_open)
		if ev.key.ctrl && ev.key.vk == VK_SPACE {
			ev.key.vk, ev.key.ctrl = VK_RETURN, ev.key.shift || app.inspector_edit.field == .Label_Text
			ev.ctrl = ev.key.ctrl
		} else if ev.key.alt && list_input && (ev.key.vk == 'W' || ev.key.vk == 'S') {
			ev.key.vk, ev.key.alt = ev.key.vk == 'W' ? VK_UP : VK_DOWN, false
			ev.alt = false
		}
		if app.font_menu_item != 0 && app.vector_space.selected_item != app.font_menu_item {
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
