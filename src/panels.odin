package main

import "core:fmt"
import "core:math"
import "core:path/filepath"
import "core:slice"
import "core:strings"

inspector_slot_list :: proc(app: ^App_State, panel_id: u32, sc: ^UI_Box, effect: ^Effect = nil, corners: []Effect_Corner = nil,tabs := false) -> bool {
	ui := &app.ui
	vs := &app.vector_space
	pp := &vs.proj_pool
	scope := slot_scope(app)
	if effect == nil && scope == .None { return false }
	parts := 0
	has_tips := false
	manual := false
	Row :: struct { item, loop, number: int }
	rows := make([dynamic]Row,context.temp_allocator)
	active := app.slot_mode && tabs == app.tab_mode
	caption := tabs ? "Tabs" : "Slots"
	if effect != nil {
		active = app.fx.picking
		caption = effect.automatic ? "Excluded corners" : "Assigned corners"
		instances := effect_instances(app)
		parts = len(instances)
		for c,i in corners {
			if c.owner != effect.id || c.excluded != effect.automatic { continue }
			if items := instances[c.key.group]; len(items)>0 { append(&rows,Row{items[0],i,int(c.segment)+1}) }
		}
	} else {
		sources: map[u32]u32
		if tabs { sources = effect_sources(vs) }
		seen := make(map[u32]bool,context.temp_allocator)
		for &it,i in vs.items {
			if !slot_receiver(app,&it,scope) { continue }
			key := component_key(&it)
			if seen[key] { continue }
			seen[key] = true
			base := sources[it.proj_id]
			slot := proj_pool_slot(pp,base!=0 ? base : it.proj_id)
			if slot < 0 { continue }
			parts += 1
			number := 0
			for lp,k in pp.loops[pp.loop_start[slot]:][:pp.loop_count[slot]] {
				if tabs {
					if !tab_outer(lp) { continue }
					segs := pp.segs[lp.seg_start:][:lp.seg_count]
					area := has_tips ? f64(0) : tab_winding(segs)
					for s,j in segs {
						if !has_tips { has_tips,_ = tab_candidate(segs,j,area,0) }
						if s.is_tab & SLOT_OVERRIDE != 0 { manual = true }
						if s.is_tab & 1 == 0 { continue }
						number += 1
						ref := TAB_REF | (lp.seg_start+u32(j)-pp.loops[pp.loop_start[slot]].seg_start)
						append(&rows,Row{i,int(ref),number})
					}
					continue
				}
				if !slot_eligible(lp) { continue }
				number += 1
				if lp.is_slot & SLOT_OVERRIDE != 0 { manual = true }
				if lp.is_slot & 1 != 0 { append(&rows,Row{i,k,number}) }
			}
		}
	}
	count := len(rows)
	if parts == 0 || (tabs && !has_tips && !manual && count==0) { return false }

	// Zero in the low word identifies Slots. Headless defaults omit the panel.
	effect_id := effect != nil ? u64(effect.id) : tabs ? u64(TAB_REF) : u64(0)
	panel := ((u64(panel_id)+1)<<32) | effect_id
	height := app.list_heights_em[panel]
	if height == 0 { height = app.list_heights_em[effect_id] }
	if height == 0 { height = max(2,min(5,f32(count))*1.35+0.25) }
	field := ui_make_box(ui, fmt.tprintf("###targets_%d",panel), {.Draw_Border,.Draw_Background,.Clickable})
	field.pref_size = {ui_pct(1,0),ui_em(ui,height+2.5,1)}
	field.child_layout_axis = .Y
	field.padding = {1,1}
	inside := rect_contains(sc.rect,ui.input.mouse_pos)
	hover := inside && rect_contains(field.rect,ui.input.mouse_pos)
	field.border_color = active ? ui_theme_color(ui,.Selection_Outline) : ui_theme_color(ui,hover ? .Text : .Text_Muted)
	field.bg_color = active ? ui_apply_alpha(field.border_color,0.86) : 0
	if hover || ui.active_key == field.key {
		if ui_signal_from_box(ui,field).clicked && !active {
			if effect == nil { app_push_command(app,Cmd_Slot_Mode{true,tabs}) }
			else { app.fx.picking,app.fx.remove = true,effect.automatic }
		}
	}
	field.border_px = 1
	ui_push_parent(ui,field)
	title := ui_make_box(ui, fmt.tprintf("%s (%d)###targets_title_%d",caption,count,panel), {.Draw_Text})
	title.pref_size = {ui_pct(1,0),ui_em(ui,1.7,1)}
	title.padding.x = 6
	list := ui_make_box(ui, fmt.tprintf("###targets_list_%d",panel), {.Clip,.Scroll_Y,.Allow_Overflow_Y})
	list.pref_size = {ui_pct(1,0),ui_em(ui,height,0)}
	list.child_layout_axis = .Y
	_ = ui_signal_from_box(ui,list)
	ui_push_parent(ui,list)
	over := inside && rect_contains(list.rect,ui.input.mouse_pos)
	rh := math.round(ui.font_size*1.35)
	hover_group: u32
	if effect==nil && app.hovered_slot.flat_id!=FLAT_ITEM_NONE {
		if idx := vector_space_find_by_id(vs,app.hovered_slot.flat_id); idx>=0 { hover_group = component_key(&vs.items[idx]) }
	}
	if active && !over && hover_group!=0 {
		for r,i in rows {
			if component_key(&vs.items[r.item])!=hover_group || u32(r.loop)!=app.hovered_slot.loop_index { continue }
			y := f32(i)*rh
			h := max(rh,rect_height(list.rect))
			list.view_off_target_y = clamp_f32(list.view_off_target_y,y+rh-h,y)
			if list.view_off_y != list.view_off_target_y { ui.animating = true }
			break
		}
	}
	if count == 0 {
		hint := active ? "  Pick holes in Arrange" : "  Click to select slots"
		if tabs { hint = active ? "  Pick tips in Arrange" : "  Click to select tabs" }
		if effect != nil { hint = active ? "  Pick or drag in Arrange" : "  Click to select corners" }
		_ = ui_label(ui,fmt.tprintf("%s###target_hint_%d",hint,panel),true,1.35)
	}
	first := max(0,min(count-1,int(list.view_off_y/rh)))
	end := min(count,first+int(ui.font_size*height/rh)+2)
	if first > 0 {
		pad := ui_make_box(ui,fmt.tprintf("###targets_before_%d",panel),{})
		pad.pref_size = {ui_pct(1,0),ui_px(f32(first)*rh,1)}
	}
	for i in first..<end {
		r := rows[i]
		it := &vs.items[r.item]
		ref := Slot_Ref{it.id,u32(r.loop)}
		code := flat_item_computed_id(it)
		name := flat_item_name(vs,it)
		if len(code) > 0 && code[0] != '?' { name = code }
		else if parts > 1 { name = fmt.tprintf("%s #%d",name,component_key(it)) }
		row := ui_make_box(ui,fmt.tprintf("###slot_%d_%d",panel,i),{.Draw_Background})
		row.pref_size = {ui_pct(1,0),ui_px(rh,1)}
		row.child_layout_axis = .X
		hot := over && rect_contains(row.rect,ui.input.mouse_pos) && app.palette.kind == .None && !ui.drag_tab.active
		match := hover_group==component_key(it) && app.hovered_slot.loop_index==ref.loop_index
		txt := fmt.tprintf("%s%s %d",parts > 1 ? fmt.tprintf("%s   ",name) : "",tabs ? "Tab" : "Slot",r.number)
		if effect != nil {
			c := corners[r.loop]
			match = app.fx.hover == c.key
			if hot { app.fx.hover = c.key }
			txt = fmt.tprintf("%s   %s %d / C%d",name,effect.bump ? "Loop" : "Slot",c.key.loop,r.number)
		} else if hot { app.hovered_slot = ref }
		row.bg_color = hot || match ? ui_theme_color(ui,.Button_Hot) : 0
		ui_push_parent(ui,row)
		label := ui_make_box(ui,fmt.tprintf("%s###slot_label_%d_%d",txt,panel,i),{.Draw_Text,.Clip})
		label.pref_size = {ui_pct(1,0),ui_pct(1,1)}
		label.padding.x = 6
		x := ui_make_box(ui,fmt.tprintf("x###remove_slot_%d_%d_%d",panel,it.id,r.loop),{.Draw_Text,.Clickable,.Draw_Hot_Effects})
		x.pref_size = {ui_px(rh,1),ui_pct(1,1)}
		x.text_align_center = true
		x.text_color = ui_theme_color(ui,.Text_Muted)
		x.hover_cursor = .Hand
		if hot || ui.active_key == x.key {
			if ui_signal_from_box(ui,x).clicked && hot {
				if effect == nil { app_push_command(app,Cmd_Remove_Slot(ref)) }
				else { app_push_command(app,Cmd_Effect{action=.Pick,id=effect.id,key=corners[r.loop].key,remove=!effect.automatic}) }
			}
		}
		ui_pop_parent(ui)
	}
	if end < count {
		pad := ui_make_box(ui,fmt.tprintf("###targets_after_%d",panel),{})
		pad.pref_size = {ui_pct(1,0),ui_px(f32(count-end)*rh,1)}
	}
	ui_pop_parent(ui)
	ui_set_next_cursor(ui,.Size_NS)
	grip := ui_make_box(ui,fmt.tprintf("###target_grip_%d",panel),{.Clickable,.Draw_Background})
	grip.pref_size = {ui_pct(1,0),ui_em(ui,0.8,1)}
	grip.bg_color = 0
	ui_push_parent(ui,grip)
	grip.child_layout_axis = .X
	grip.padding.y = math.round(ui.font_size*0.32)
	ui_spacer(ui)
	bar := ui_make_box(ui,fmt.tprintf("###target_handle_%d",panel),{.Draw_Background})
	bar.pref_size = {ui_em(ui,2.4,1),ui_px(2,1)}
	bar.bg_color = ui_theme_color(ui,.Text_Muted)
	ui_spacer(ui)
	ui_pop_parent(ui)
	if inside || ui.active_key == grip.key {
		sig := ui_signal_from_box(ui,grip)
		if sig.hovering || sig.dragging { bar.bg_color = field.border_color }
		if sig.pressed { ui.drag_store[0] = height }
		if sig.dragging { app_push_command(app,Cmd_Resize_Part_List{height_em=ui.drag_store[0]+sig.drag_delta.y/ui.font_size,field_id=panel}) }
	}
	ui_pop_parent(ui)
	reset_hot := false
	if effect != nil { return over && f32(count)*rh > rect_height(list.rect) }
	if manual && active {
		reset := ui_button(ui,fmt.tprintf("Reset to automatic###slot_reset_%d",panel))
		reset_hot = reset.hovering
		if reset.clicked && inside { app_push_command(app,Cmd_Edit_Slots{action=.Reset}) }
	}
	if active && inside && !hover && !reset_hot && ui.input.mouse_left_dn { app_push_command(app,Cmd_Slot_Mode{}) }
	return over && f32(count)*rh > rect_height(list.rect)
}
// --- Diff Conflict UI Helpers ---

app_removed_rows :: proc(app: ^App_State, t: Diff_Tree, parent, depth: int, panel_id: u32, query: string) {
	ui := &app.ui
	for p, ci in t.removed_parent {
		if p != parent { continue }
		ch := app.diff.changes[ci]
		if ch.kind != .Removed || ch.resolution != .Pending || !fuzzy_match_ci(ch.name, query) { continue }
		btn := ui_icon_button(ui, fmt.tprintf("%s  (removed)###gone_%d_%d", ch.name, panel_id, ci), .Minus, false, true, false)
		btn.box.padding[0] += f32(depth)*ui.font_size
		if btn.clicked { app_push_command(app, Cmd_Select_Diff_Change{index = ci}) }
	}
}

app_diff_conflict_visuals :: proc(ui: ^UI_State, ch: Diff_Change_Item) -> (badge: string, bg: u32, fg: u32, icon: UI_Icon) {
	if ch.resolution != .Pending {
		switch ch.resolution {
		case .Accepted:       return "OK", ui_theme_color(ui, .Diff_Added_Bg), ui_theme_color(ui, .Diff_Added), .Check
		case .Kept_Old:       return "OLD", ui_theme_color(ui, .Weak), ui_theme_color(ui, .Text_Muted), .Check
		case .Deleted_Vector: return "DEL", ui_theme_color(ui, .Diff_Removed_Bg), ui_theme_color(ui, .Diff_Removed), .Minus
		case .Relinked:       return "LINK", ui_theme_color(ui, .Diff_Added_Bg), ui_theme_color(ui, .Diff_Added), .Link
		case .Kept_Detached:  return "DETACH", ui_theme_color(ui, .Weak), ui_theme_color(ui, .Text_Muted), .Check
		case .Sent_Flat:      return "SENT", ui_theme_color(ui, .Diff_Added_Bg), ui_theme_color(ui, .Diff_Added), .Flat_Part
		case .Pending:
		}
	}
	switch ch.conflict {
	case .Missing_Part:
		return "MISSING", ui_theme_color(ui, .Diff_Removed_Bg), ui_theme_color(ui, .Diff_Removed), .Missing
	case .Became_Non_Flat:
		return "NON-FLAT", ui_theme_color(ui, .Diff_Modified_Bg), ui_theme_color(ui, .Diff_Modified), .Warning
	case .Geometry_Changed:
		return "CHANGED", ui_theme_color(ui, .Diff_Modified_Bg), ui_theme_color(ui, .Diff_Modified), .Diff
	case .Qty_Changed:
		return "QTY", ui_theme_color(ui, .Diff_Modified_Bg), ui_theme_color(ui, .Diff_Modified), .Warning
	case .Added_Part:
		return "ADDED", ui_theme_color(ui, .Diff_Added_Bg), ui_theme_color(ui, .Diff_Added), .Plus
	case .Removed_Unlaid:
		return "REMOVED", ui_theme_color(ui, .Diff_Removed_Bg), ui_theme_color(ui, .Diff_Removed), .Minus
	}
	return "DIFF", ui_theme_color(ui, .Weak), ui_theme_color(ui, .Text), .Diff
}

app_diff_conflict_detail_lines :: proc(app: ^App_State, ch: Diff_Change_Item) -> (detail: string, sheet_tag: string) {
	if ch.part_group_id != 0 {
		for &it in app.vector_space.items {
			if it.kind == .Part && it.part_group_id == ch.part_group_id {
				cid := flat_item_computed_id(&it)
				if len(cid) > 0 {
					sheet_tag = fmt.tprintf("Laid at %s", cid)
				}
				break
			}
		}
	}
	switch ch.conflict {
	case .Missing_Part:
		return "Missing in updated 3D model", sheet_tag
	case .Became_Non_Flat:
		return "No longer lay-flattable", sheet_tag
	case .Qty_Changed:
		return fmt.tprintf("Quantity %d -> %d", ch.old_qty, ch.new_qty), sheet_tag
	case .Added_Part:
		return fmt.tprintf("New part  %.0f x %.0f x %.0f mm", ch.delta_w_mm, ch.delta_h_mm, ch.delta_t_mm), ""
	case .Removed_Unlaid:
		return "Removed from 3D (not laid flat)", ""
	case .Geometry_Changed:
		parts := make([dynamic]string, 0, 5, context.temp_allocator)
		if math.abs(ch.delta_w_mm) > 0.05 { append(&parts, fmt.tprintf("W %+.1f", ch.delta_w_mm)) }
		if math.abs(ch.delta_h_mm) > 0.05 { append(&parts, fmt.tprintf("H %+.1f", ch.delta_h_mm)) }
		if math.abs(ch.delta_t_mm) > 0.05 { append(&parts, fmt.tprintf("T %+.1f", ch.delta_t_mm)) }
		if .Topology in ch.reasons { append(&parts, "topology") } else if .Features in ch.reasons { append(&parts, "features") }
		if .Engrave in ch.reasons { append(&parts, "engrave") }
		if .Score in ch.reasons { append(&parts, "score") }
		if .Quantity in ch.reasons && ch.old_qty != ch.new_qty {
			append(&parts, fmt.tprintf("qty %d->%d", ch.old_qty, ch.new_qty))
		}
		detail = (len(parts) > 0) ? strings.join(parts[:], ", ", context.temp_allocator) : "Geometry changed"
		return detail, sheet_tag
	}
	return "", sheet_tag
}

app_build_diff_solver_actions :: proc(app: ^App_State, ci: int, ch: Diff_Change_Item, panel_id: u32) {
	ui := &app.ui
	scope := fmt.tprintf("ds_%d_%d", panel_id, ci)
	if ch.resolution != .Pending {
		lbl := ui_label(ui, fmt.tprintf("Resolved (%v)###dres_%s", ch.resolution, scope), true, 1.3)
		lbl.text_color = ui_theme_color(ui, .Diff_Added)
		return
	}

	make_sec_row :: proc(ui: ^UI_State, key: string) -> ^UI_Box {
		r := ui_make_box(ui, key, {})
		r.pref_size = {ui_pct(1.0, 0.0), ui_children_sum(1.0)}
		r.child_layout_axis = .X
		r.gap = 4
		ui_push_parent(ui, r)
		return r
	}

	switch ch.conflict {
	case .Missing_Part:
		if ui_icon_button(ui, fmt.tprintf("Re-link...###d_lnk_%s", scope), .Link, true, false, true).clicked {
			app_push_command(app, Cmd_Begin_Relink_Picker{change_idx = ci, pick_3d = false})
		}
		_ = make_sec_row(ui, fmt.tprintf("###d_sec_%s", scope))
		b_del := ui_icon_button(ui, fmt.tprintf("Delete###d_del_%s", scope), .Minus, false, true, false)
		b_del.box.pref_size[0] = ui_pct(0.5, 0.0)
		if b_del.clicked { app_push_command(app, Cmd_Resolve_Diff_Delete_Vector{change_idx = ci}) }
		b_det := ui_icon_button(ui, fmt.tprintf("Detach###d_det_%s", scope), .Tag, false, false, false)
		b_det.box.pref_size[0] = ui_pct(0.5, 0.0)
		if b_det.clicked { app_push_command(app, Cmd_Resolve_Diff_Keep_Detached{change_idx = ci}) }
		ui_pop_parent(ui)

	case .Became_Non_Flat:
		if ui_icon_button(ui, fmt.tprintf("Re-link...###d_lnk_%s", scope), .Link, true, false, true).clicked {
			app_push_command(app, Cmd_Begin_Relink_Picker{change_idx = ci, pick_3d = false})
		}
		_ = make_sec_row(ui, fmt.tprintf("###d_sec_%s", scope))
		b_old := ui_icon_button(ui, fmt.tprintf("Keep Old###d_old_%s", scope), .Check, false, false, false)
		b_old.box.pref_size[0] = ui_pct(0.5, 0.0)
		if b_old.clicked { app_push_command(app, Cmd_Resolve_Diff_Keep_Old{change_idx = ci}) }
		b_del := ui_icon_button(ui, fmt.tprintf("Delete###d_del_%s", scope), .Minus, false, true, false)
		b_del.box.pref_size[0] = ui_pct(0.5, 0.0)
		if b_del.clicked { app_push_command(app, Cmd_Resolve_Diff_Delete_Vector{change_idx = ci}) }
		ui_pop_parent(ui)

	case .Geometry_Changed:
		if ch.part_group_id != 0 {
			if ui_icon_button(ui, fmt.tprintf("Accept Update###d_acc_%s", scope), .Check, true, false, true).clicked {
				app_push_command(app, Cmd_Resolve_Diff_Accept{change_idx = ci})
			}
			_ = make_sec_row(ui, fmt.tprintf("###d_sec_%s", scope))
			b_old := ui_icon_button(ui, fmt.tprintf("Keep Old###d_old_%s", scope), .None, false, false, false)
			b_old.box.pref_size[0] = ui_pct(0.5, 0.0)
			if b_old.clicked { app_push_command(app, Cmd_Resolve_Diff_Keep_Old{change_idx = ci}) }
			b_del := ui_icon_button(ui, fmt.tprintf("Delete###d_del_%s", scope), .Minus, false, true, false)
			b_del.box.pref_size[0] = ui_pct(0.5, 0.0)
			if b_del.clicked { app_push_command(app, Cmd_Resolve_Diff_Delete_Vector{change_idx = ci}) }
			ui_pop_parent(ui)
		} else {
			if ui_icon_button(ui, fmt.tprintf("Send Flat###d_sf_%s", scope), .Flat_Part, true, false, true).clicked {
				app_push_command(app, Cmd_Resolve_Diff_Send_Flat{change_idx = ci})
			}
			if ui_icon_button(ui, fmt.tprintf("Acknowledge###d_acc_%s", scope), .Check, false, false, true).clicked {
				app_push_command(app, Cmd_Resolve_Diff_Accept{change_idx = ci})
			}
		}

	case .Qty_Changed:
		if ui_icon_button(ui, fmt.tprintf("Update Qty -> %d###d_acc_%s", ch.new_qty, scope), .Check, true, false, true).clicked {
			app_push_command(app, Cmd_Resolve_Diff_Accept{change_idx = ci})
		}
		if ui_icon_button(ui, fmt.tprintf("Keep Qty (%d)###d_old_%s", ch.old_qty, scope), .None, false, false, true).clicked {
			app_push_command(app, Cmd_Resolve_Diff_Keep_Old{change_idx = ci})
		}

	case .Added_Part:
		if ui_icon_button(ui, fmt.tprintf("Send Flat###d_sf_%s", scope), .Flat_Part, true, false, true).clicked {
			app_push_command(app, Cmd_Resolve_Diff_Send_Flat{change_idx = ci})
		}
		if ui_icon_button(ui, fmt.tprintf("Acknowledge###d_acc_%s", scope), .Check, false, false, true).clicked {
			app_push_command(app, Cmd_Resolve_Diff_Accept{change_idx = ci})
		}

	case .Removed_Unlaid:
		if ui_icon_button(ui, fmt.tprintf("Acknowledge###d_acc_%s", scope), .Check, true, false, true).clicked {
			app_push_command(app, Cmd_Resolve_Diff_Accept{change_idx = ci})
		}
	}
}

// --- Typed View Builders ---

app_vec_outliner_is_collapsed :: proc(app: ^App_State, item_id: u32) -> bool {
	for i in 0 ..< app.outliner_vec_collapsed_len {
		if app.outliner_vec_collapsed[i] == item_id { return true }
	}
	return false
}

app_vec_outliner_toggle_collapsed :: proc(app: ^App_State, item_id: u32) {
	for i in 0 ..< app.outliner_vec_collapsed_len {
		if app.outliner_vec_collapsed[i] == item_id {
			app.outliner_vec_collapsed_len -= 1
			app.outliner_vec_collapsed[i] = app.outliner_vec_collapsed[app.outliner_vec_collapsed_len]
			return
		}
	}
	if app.outliner_vec_collapsed_len < len(app.outliner_vec_collapsed) {
		app.outliner_vec_collapsed[app.outliner_vec_collapsed_len] = item_id
		app.outliner_vec_collapsed_len += 1
	}
}

// Frame-local display links. Spatial ownership must never change a part's transform parent.
Vector_Tree_Row :: struct {
	parent, first, next: int,
	leaf_count, after_leaves: int,
	rank: int,
	host: u32,
	visible, mixed: bool,
}

vector_tree_rows :: proc(vs: ^Vector_Space_State, query: string) -> []Vector_Tree_Row {
	root := len(vs.items)
	loose := root + 1
	rows := make([]Vector_Tree_Row, root + 2, context.temp_allocator)
	index := make(map[u32]int, root, context.temp_allocator)
	for &row in rows { row = {parent = root, first = -1, next = -1, rank = MAX_SHEET_COUNT} }
	for &it, i in vs.items { index[it.id] = i }
	for &it, i in vs.items {
		if p, found := index[it.parent_id]; found && (it.kind == .Label || vs.items[p].kind == .Group) {
			rows[i].parent = p
		}
		if it.kind == .Part { rows[i].host = it.host_sheet_id }
		if it.kind == .Sheet { rows[i].rank = int(it.sheet_rank) }
	}

	// A sheet array takes its earliest sheet rank. A part array nests under its common host.
	for &it, i in vs.items {
		if it.kind != .Part && it.kind != .Sheet { continue }
		p := rows[i].parent
		for depth := 0; p != root && depth < 16; depth += 1 {
			if vs.items[p].kind != .Group { break }
			rows[p].rank = min(rows[p].rank, rows[i].rank)
			if it.kind == .Part {
				if rows[p].host == 0 { rows[p].host = it.host_sheet_id }
				if rows[p].host != it.host_sheet_id { rows[p].mixed = true }
			}
			p = rows[p].parent
		}
	}
	for &it, i in vs.items {
		row := &rows[i]
		if row.rank < MAX_SHEET_COUNT || (it.kind != .Part && it.kind != .Group) { continue }
		if row.mixed { continue }
		if row.parent != root && !rows[row.parent].mixed && rows[row.parent].host == row.host { continue }
		if host, found := index[row.host]; found && vs.items[host].kind == .Sheet {
			row.parent = host
		} else {
			row.parent = loose
		}
	}
	// Filter once and expose the ancestor path even when a matching leaf is collapsed.
	for &it, i in vs.items {
		if query != "" && !fuzzy_match_ci(app_flat_item_search_text(vs, &it), query) { continue }
		for p := i; p != root && !rows[p].visible; p = rows[p].parent { rows[p].visible = true }
	}
	// Reverse insertion retains creation order for all non-sheet siblings.
	for i := root - 1; i >= 0; i -= 1 {
		if !rows[i].visible { continue }
		link := &rows[rows[i].parent].first
		for link^ >= 0 && rows[link^].rank < rows[i].rank { link = &rows[link^].next }
		rows[i].next = link^
		link^ = i
	}
	// Consecutive leaves have no collapsible descendants. Skip a whole run
	// above or below the viewport without visiting every artwork item.
	for i := root-1; i >= 0; i -= 1 {
		if rows[i].first >= 0 { continue }
		next := rows[i].next
		rows[i].leaf_count,rows[i].after_leaves = 1,next
		if next > i && rows[next].leaf_count > 0 {
			rows[i].leaf_count += rows[next].leaf_count
			rows[i].after_leaves = rows[next].after_leaves
		}
	}
	return rows
}

// Keep scroll extent exact while creating widgets only for visible rows.
Vector_Row_Window :: struct {
	y, stride, height: f32,
	skipped: int,
}

vector_flush_skipped :: proc(ui: ^UI_State, window: ^Vector_Row_Window) {
	if window.skipped == 0 { return }
	gap := ui_make_box(ui, "", {})
	gap.pref_size[1] = ui_px(f32(window.skipped)*window.stride - ui_current_parent(ui).gap, 1)
	window.skipped = 0
}

app_emit_vec_outliner_children :: proc(
	app: ^App_State, panel_id: u32, rows: []Vector_Tree_Row, parent, depth: int, searching: bool, item_hit: ^bool, window: ^Vector_Row_Window,
) {
	if depth > 16 { return }
	vs := &app.vector_space
	ui := &app.ui
	for cursor := rows[parent].first; cursor >= 0; {
		idx := cursor
		cursor = rows[idx].next
		if window != nil && rows[idx].leaf_count > 1 {
			n := rows[idx].leaf_count
			end := window.y + f32(n)*window.stride
			if end < -3*window.stride || window.y > window.height+2*window.stride {
				window.y = end
				window.skipped += n
				cursor = rows[idx].after_leaves
				continue
			}
		}
		it := &vs.items[idx]
		has_children := rows[idx].first >= 0
		collapsed := has_children && !searching && app_vec_outliner_is_collapsed(app, it.id)
		if window != nil {
			y := window.y
			window.y += window.stride
			if y < -3*window.stride || y > window.height + 2*window.stride {
				window.skipped += 1
				if has_children && !collapsed {
					app_emit_vec_outliner_children(app, panel_id, rows, idx, depth+1, searching, item_hit, window)
				}
				continue
			}
			vector_flush_skipped(ui, window)
		}
		cid := flat_item_computed_id(it)
		v_icon := UI_Icon.Flat_Part
		v_ic_col := ui_theme_color(ui, .Text)
		v_name := flat_item_name(vs, it)
		switch it.kind {
		case .Artwork:
			v_name = fmt.tprintf("%v %d",it.curve.kind,it.id)
			v_ic_col = arrange_layer_color(it.curve.layer)
		case .Sheet:
			v_icon = .Sheet
			v_name = (len(cid) > 0) ? fmt.tprintf("Sheet %s (%.0fx%.0f)", cid, it.size_mm.x, it.size_mm.y) : fmt.tprintf("Sheet %.0fx%.0f", it.size_mm.x, it.size_mm.y)
		case .Group:
			v_icon = .Assembly
			if len(v_name) == 0 { v_name = "Group" }
			if rows[idx].mixed && !has_children { v_name = fmt.tprintf("%s (split)", v_name) }
		case .Part:
			v_icon = .Flat_Part
			v_ic_col = flat_item_has_pending_proj(it) ? ui_theme_color(ui, .Diff_Modified) : ui_theme_color(ui, .Text)
			if it.diff_kind == .Removed { v_ic_col = ui_theme_color(ui, .Diff_Removed) }
		case .Label:
			v_icon = .Tag
			v_ic_col = it.selected ? ui_theme_color(ui, .Text) : ui_theme_color(ui, .Text_Muted)
			v_name = fmt.tprintf("\"%s\" Label", cid)
		}

		row := ui_make_box(ui, fmt.tprintf("###out_v_%d_%d", panel_id, it.id), {
			.Clickable, .Draw_Background, .Draw_Hot_Effects, .Draw_Active_Effects, .Clip,
		})
		row.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.62, 1.0)}
		row.child_layout_axis = .X
		row.padding = {math.round(ui.font_size * (0.4 + f32(depth) * 0.95)), 2}
		row.gap = math.round(ui.font_size * 0.3)
		row.bg_color = it.selected ? ui_theme_color(ui, .Selected) : 0
		row.hot_bg_color = it.selected ? ui_theme_color(ui, .Selected) : ui_theme_color(ui, .Button_Hot)
		row.active_bg_color = ui_theme_color(ui, .Button_Active)
		row.corner_radius = 2.0
		row.hover_cursor = .Hand
		sig := ui_signal_from_box(ui, row)
		if it.selected {
			bar := ui_make_box(ui, fmt.tprintf("###out_vb_%d_%d", panel_id, it.id), {.Floating_X, .Floating_Y, .Draw_Background})
			bar.fixed_pos = {0, 2}
			bar.pref_size = {ui_px(2.0, 1.0), ui_px(max(f32(4), rect_height(row.rect) - 4), 1.0)}
			bar.bg_color = ui_theme_color(ui, .Border_Focused)
		}

		ui_push_parent(ui, row)
		if has_children {
			_ = ui_icon_box(ui, fmt.tprintf("###out_vchv_%d_%d", panel_id, it.id), collapsed ? .Chevron_Right : .Chevron_Down, ui_theme_color(ui, .Text_Muted), math.round(ui.font_size * 0.85), math.round(ui.font_size * 0.68))
		} else if depth > 0 {
			sp_in := ui_make_box(ui, "", {})
			sp_in.pref_size = {ui_px(math.round(ui.font_size * 0.45), 1.0), ui_pct(1.0, 0.0)}
		}
		_ = ui_icon_box(ui, fmt.tprintf("###out_vic_%d_%d", panel_id, it.id), v_icon, v_ic_col, math.round(ui.font_size * 1.0), math.round(ui.font_size * 0.80))
		nlbl := ui_make_box(ui, fmt.tprintf("%s###out_vt_%d_%d", v_name, panel_id, it.id), {.Draw_Text})
		nlbl.pref_size = {ui_text_dim(0, 0.2), ui_pct(1.0, 0.0)}
		nlbl.text_color = it.selected ? ui_theme_color(ui, .Text) : ((it.kind == .Label) ? ui_theme_color(ui, .Text_Muted) : ui_theme_color(ui, .Text))
		ui_pop_parent(ui)

		if sig.hovering {
			vs.hovered_item = it.id
			item_hit^ = true
		}
		if sig.clicked {
			item_hit^ = true
			if has_children && ui.input.mouse_pos.x < sig.box.rect.x0 + sig.box.padding[0] + ui.font_size * 1.35 {
				app_push_command(app, Cmd_Toggle_Vector_Branch{item_id = it.id})
			} else {
				app_push_command(app, Cmd_Select_Flat{flat_id = it.id, additive = ui.input.ctrl || ui.input.shift})
			}
		}

		if has_children && !collapsed {
			app_emit_vec_outliner_children(app, panel_id, rows, idx, depth + 1, searching, item_hit, window)
		}
	}
}

Parts_List_Row :: struct {
	component: int,
	flat_id: string,
	missing: int,
	selected: bool,
}

parts_list_rows :: proc(app: ^App_State, model: ^BRP0_Model) -> []Parts_List_Row {
	vs := &app.vector_space
	rows := make([]Parts_List_Row, len(model.components), context.temp_allocator)
	for comp, ci in model.components {
		rows[ci] = {component = ci, missing = int(comp.visible_qty)}
	}
	for body, bi in model.bodies {
		if int(body.component_idx) < len(rows) && app.selected_parts[bi] { rows[body.component_idx].selected = true }
	}
	for &it in vs.items {
		if it.ephemeral { continue }
		if id := bom_component_id(vs, &it, model); id != max(u32) {
			row := &rows[id]
			if len(row.flat_id) == 0 { row.flat_id = flat_item_computed_id(&it) }
			if it.host_sheet_id != FLAT_ITEM_NONE && !it.overhang_warn { row.missing -= 1 }
			if it.selected { row.selected = true }
		}
	}
	n := 0
	for comp, ci in model.components {
		if comp.flags & BRP0_COMP_FLAG_LEAF == 0 { continue }
		rows[n] = rows[ci]
		n += 1
	}
	slice.sort_by(rows[:n], proc(a, b: Parts_List_Row) -> bool {
		if a.missing == b.missing { return a.component < b.component }
		return a.missing > b.missing
	})
	return rows[:n]
}

app_build_bom :: proc(app: ^App_State, panel: u32, model: ^BRP0_Model, query: string) {
	ui := &app.ui
	rows := parts_list_rows(app, model)

	sc := ui_make_box(ui, fmt.tprintf("###bom_%d", panel), {.Clip, .Scroll_Y, .Allow_Overflow_Y})
	sc.pref_size = {ui_fill(), ui_fill()}
	sc.child_layout_axis = .Y
	_ = ui_signal_from_box(ui, sc)
	ui_push_parent(ui, sc)
	defer ui_pop_parent(ui)
	for index in 0 ..< len(rows)+1 {
		header := index == 0
		part := Parts_List_Row{component = -1}
		if !header { part = rows[index-1] }
		ci := part.component
		i := ci+1
		cells := [4]string{"Component", "ID", "Original", "Arranged"}
		if !header {
			name := brep_component_name(model, ci)
			if len(query) > 0 && !fuzzy_match_ci(name, query) { continue }
			original := int(model.components[ci].visible_qty)
			cells = {name, len(part.flat_id) > 0 ? part.flat_id : "-", fmt.tprintf("%d", original), fmt.tprintf("%d", original-part.missing)}
		}
		row := ui_make_box(ui, fmt.tprintf("###bom_row_%d_%d", panel, i), {.Clip, .Draw_Background})
		row.pref_size = {ui_pct(1, 1), ui_em(ui, 1.65, 1)}
		row.child_layout_axis = .X
		if !header {
			row.flags += {.Clickable, .Draw_Hot_Effects, .Draw_Active_Effects}
			row.bg_color = part.selected ? ui_theme_color(ui, .Selected) : 0
			row.hot_bg_color = ui_theme_color(ui, .Button_Hot)
			if rect_contains(sc.rect, ui.input.mouse_pos) || ui.active_key == row.key {
				sig := ui_signal_from_box(ui, row)
				if sig.hovering { app.bom_hover = u32(i) }
				if sig.pressed { app_push_command(app, Cmd_Select_Component{u32(ci)}) }
			}
		}
		ui_push_parent(ui, row)
		for value, col in cells {
			cell := ui_label(ui, fmt.tprintf("%s###bom_cell_%d_%d_%d", value, panel, i, col), header, 1.65)
			cell.flags += {.Clip}
			if part.missing > 0 { cell.text_color = ui_theme_color(ui, .Diff_Removed) }
			cell.pref_size[0] = col == 0 ? ui_fill() : ui_em(ui, col == 1 ? 4 : 5.5, 0.75)
			cell.text_align_center = col != 0
		}
		ui_pop_parent(ui)
	}
}

app_build_view_contents :: proc(
	app: ^App_State,
	kind: View_Kind,
	panel_id: u32,
	view_rect: Rect,
	search_query: string,
	search_sel_idx: int,
) {
	ui := &app.ui
	snap := app_get_snapshot(app)
	section := timer_start()
	defer {
		#partial switch kind {
		case .Vector_Space: app.profiler.sample.vector += timer_elapsed_ms(section)
		case .Inspector: app.profiler.sample.inspector += timer_elapsed_ms(section)
		case .Outliner: app.profiler.sample.tree += timer_elapsed_ms(section)
		}
	}
	uninit_or_loading := (snap == nil) || app.async_load.in_flight

	switch kind {
	case .Design_Space:
		if uninit_or_loading {
			if app.async_load.in_flight {
				ui_emit_loading_bar(ui, view_rect)
			}
			return
		}
		ui.design_rect = view_rect
		ui.has_design_rect = true

	case .Vector_Space:
		// Always render Vector Space immediately (initial 12x12" Sheet A + Label A visible on Frame 1)
		ui.vector_rect = view_rect
		ui.has_vector_rect = true
		vs := &app.vector_space
		step_mm: f32 = 20.0
		for step_mm * vs.zoom < 18.0 { step_mm *= 2.0 }
		for step_mm * vs.zoom > 44.0 && step_mm > 2.5 { step_mm *= 0.5 }
		origin_px := vector_mm_to_screen(vs, view_rect, {0, 0})
		ui_push_bullet_grid(ui, view_rect, origin_px, step_mm * vs.zoom, 1.2, pack_rgba8(72, 72, 82, 190))
		if app.vec_transform_active && app.vec_transform_mode == .Spacing {
			axis := app.vec_axis_lock == .X ? "X" : (app.vec_axis_lock == .Y ? "Y" : "XY")
			if app.spacing_equal { axis = app.spacing_axis == .X ? "Equal X" : "Equal Y" }
			groups := app.spacing_group ? fmt.tprintf("   G: %d groups",app.spacing_groups) : ""
			label := fmt.tprintf("Spacing  %s   %.2fx%s###spacing_%d", axis, app.vec_spacing_scale, groups, panel_id)
			if app.scaling_text { label = fmt.tprintf("Scale text   %.2fx###spacing_%d",app.vec_spacing_scale,panel_id) }
			badge := ui_make_box(ui, label, {.Floating_X, .Floating_Y, .Draw_Text, .Draw_Background, .Draw_Border})
			badge.pref_size = {ui_text_dim(16, 1), ui_em(ui, 1.6, 1)}
			badge.fixed_pos = {10, 10}
			badge.text_align_center = true
			badge.bg_color = ui_theme_color(ui, .Root)
			badge.text_color = pack_rgba8(113, 225, 252, 255)
			badge.border_color = ui_theme_color(ui, .Border_Focused)
			badge.border_px = 1
			badge.corner_radius = 3
		}

	case .BOM:
		if uninit_or_loading {
			_ = ui_label(ui, fmt.tprintf("No components###bom_empty_%d", panel_id), true)
			return
		}
		app_build_bom(app, panel_id, &snap.model, search_query)

	case .Outliner:
		if app.async_load.in_flight {
			ui_emit_loading_bar(ui, view_rect)
			return
		}
		sc := ui_make_box(ui, fmt.tprintf("###outliner_sc_%d", panel_id), {.Clickable, .Clip, .Scroll_Y, .Allow_Overflow_Y})
		sc.pref_size = {ui_pct(1.0, 0.0), ui_pct(1.0, 0.0)}
		sc.child_layout_axis = .Y
		sc.padding = {math.round(ui.font_size * 0.45), math.round(ui.font_size * 0.35)}
		sc.gap = 2
		sc_sig := ui_signal_from_box(ui, sc)
		item_hit := false
		ui_push_parent(ui, sc)
		ds_sig := ui_collapsible_section_header(ui, fmt.tprintf("out_3d_hdr_%d", panel_id), "3D", app.outliner_design_collapsed, .Cube)
		if ds_sig.hovering { item_hit = true }
		if ds_sig.clicked {
			item_hit = true
			app_push_command(app, Cmd_Toggle_Outliner_Section{section = .Design_Space})
		}

		if app.pending_update != nil {
			_ = ui_label(ui, "Select branch to replace###branch_prompt", true, 1.25)
			if ui_icon_button(ui, "Replace whole design###branch_full", .None, false, true, false).clicked {
				app_push_command(app, Cmd_Target_Update{node_idx = FUSION_WHOLE_DESIGN})
			}
			if ui_icon_button(ui, "Cancel update###branch_cancel", .Minus, false, false, false).clicked {
				app_push_command(app, Cmd_Target_Update{node_idx = FUSION_CHOOSE_TARGET})
			}
		}
		if !app.outliner_design_collapsed || len(search_query) > 0 {
			if snap != nil {
				tree := diff_tree(app)
				filter := app.diff.active && app.diff.mode == .Changes_Only && app.pending_update == nil
				if app.diff.active && app.pending_update == nil {
					if ui_icon_button(ui, filter ? "Show full tree###tree_filter" : "Changes only###tree_filter", .Warning, filter, false, false).clicked {
						app_push_command(app, Cmd_Set_Diff_Mode{mode = filter ? .Overlay : .Changes_Only})
					}
					app_removed_rows(app, tree, -1, 0, panel_id, search_query)
				}
				if len(snap.model.nodes) > 0 {
					match_idx := 0
					for ni in 0 ..< len(snap.model.nodes) {
						node := snap.model.nodes[ni]
						nname := brep_node_name(&snap.model, ni)
						pending := ni < len(tree.pending) ? tree.pending[ni] : 0
						if filter && pending == 0 { continue }
						if len(search_query) > 0 {
							if !fuzzy_match_ci(nname, search_query) { continue }
						} else {
							ancestor_collapsed := false
							p := node.parent_node
							for p != max(u32) && int(p) < len(snap.model.nodes) {
								if int(p) < len(app.outliner_collapsed) && app.outliner_collapsed[p] {
									ancestor_collapsed = true
									break
								}
								p = snap.model.nodes[p].parent_node
							}
							if ancestor_collapsed && !filter { continue }
						}

						is_find_cur := len(search_query) > 0 && match_idx == search_sel_idx
						match_idx += 1
						is_leaf := (node.flags & BRP0_NODE_FLAG_LEAF) != 0
						cidx := int(node.component_idx)
						lay_ok := (cidx >= 0 && cidx < len(snap.comp_analysis)) ? snap.comp_analysis[cidx].lay_flattable : true

						is_sel := is_find_cur
						is_hidden := false
						is_marked_warn := false
						has_diff_accent := false
						row_icon := is_leaf ? UI_Icon.Cube : UI_Icon.Assembly
						accent_bar_col := ui_theme_color(ui, .Border_Focused)
						icon_col := ui_theme_color(ui, .Text_Muted)
						txt_col := ui_theme_color(ui, .Text)

						if is_leaf && node.display_body_id != max(u32) && int(node.display_body_id) < len(snap.model.bodies) {
							bid := node.display_body_id
							is_sel = is_sel || (int(bid) < len(app.selected_parts) && app.selected_parts[bid])
							is_hidden = app_is_body_hidden_in_design(app, bid)
							is_marked_warn = app.flat_prompt.active && int(bid) < len(app.selected_parts) && app.flat_prompt.marked_bodies[bid]
							if is_hidden {
								txt_col = ui_theme_color(ui, .Text_Muted)
								icon_col = ui_theme_color(ui, .Text_Muted)
							} else {
								icon_col = ui_theme_color(ui, .Text)
							}
							if app.diff.active && int(bid) < len(app.diff.curr_body_diff) {
								switch app.diff.curr_body_diff[bid] {
								case .Added:
									row_icon = .Plus
									has_diff_accent = true
									accent_bar_col = ui_theme_color(ui, .Diff_Added)
									icon_col = ui_theme_color(ui, .Diff_Added)
									txt_col = ui_theme_color(ui, .Diff_Added)
								case .Modified, .Moved:
									row_icon = .Warning
									has_diff_accent = true
									accent_bar_col = ui_theme_color(ui, .Diff_Modified)
									icon_col = ui_theme_color(ui, .Diff_Modified)
									txt_col = ui_theme_color(ui, .Diff_Modified)
								case .Removed:
									row_icon = .Minus
									has_diff_accent = true
									accent_bar_col = ui_theme_color(ui, .Diff_Removed)
									icon_col = ui_theme_color(ui, .Diff_Removed)
									txt_col = ui_theme_color(ui, .Diff_Removed)
								case .Unchanged:
								}
							}
						} else if !is_leaf {
							any_leaf := false
							all_leaf_sel := true
							for ci_n in 0 ..< len(snap.model.nodes) {
								cnd := snap.model.nodes[ci_n]
								if (cnd.flags & BRP0_NODE_FLAG_LEAF) == 0 || cnd.display_body_id == max(u32) { continue }
								in_sub := false
								p := cnd.parent_node
								for p != max(u32) && int(p) < len(snap.model.nodes) {
									if int(p) == ni { in_sub = true; break }
									p = snap.model.nodes[p].parent_node
								}
								if in_sub && !app_is_body_hidden_in_design(app, cnd.display_body_id) {
									any_leaf = true
									if int(cnd.display_body_id) >= len(app.selected_parts) || !app.selected_parts[cnd.display_body_id] {
										all_leaf_sel = false
										break
									}
								}
							}
							if any_leaf && all_leaf_sel { is_sel = true }
						}

						if is_marked_warn && !has_diff_accent {
							has_diff_accent = true
							accent_bar_col = ui_theme_color(ui, .Diff_Modified)
						}
						if is_leaf && !lay_ok {
							txt_col = is_marked_warn ? ui_theme_color(ui, .Diff_Modified) : ui_theme_color(ui, .Text_Muted)
							icon_col = txt_col
						}
						if is_sel {
							txt_col = ui_theme_color(ui, .Text)
						}

						row := ui_make_box(ui, fmt.tprintf("###out_n_%d_%d", panel_id, ni), {
							.Clickable, .Draw_Background, .Draw_Hot_Effects, .Draw_Active_Effects, .Clip,
						})
						row.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.65, 1.0)}
						row.child_layout_axis = .X
						row.padding = {math.round(ui.font_size * (0.4 + f32(node.depth) * 0.95)), 2}
						row.gap = math.round(ui.font_size * 0.3)
						row.bg_color = is_sel ? ui_theme_color(ui, .Selected) : 0
						row.hot_bg_color = is_sel ? ui_theme_color(ui, .Selected) : ui_theme_color(ui, .Button_Hot)
						row.active_bg_color = ui_theme_color(ui, .Button_Active)
						row.corner_radius = 2.0
						row.hover_cursor = .Hand
						sig := ui_signal_from_box(ui, row)

						sel_t := ui_anim(ui, fmt.tprintf("osel_%d_%d", panel_id, ni), is_sel ? 1.0 : 0.0, is_sel ? 1.0 : 0.0, 24.0)
						if sel_t > 0.05 || has_diff_accent {
							bar := ui_make_box(ui, fmt.tprintf("###out_bar_%d_%d", panel_id, ni), {.Floating_X, .Floating_Y, .Draw_Background})
							bar.fixed_pos = {0, 2}
							bar.pref_size = {ui_px(2.0, 1.0), ui_px(max(f32(4), rect_height(row.rect) - 4), 1.0)}
							bar.bg_color = ui_apply_alpha(accent_bar_col, is_sel ? (1.0 - sel_t) : 0.15)
						}

						ui_push_parent(ui, row)
						if !is_leaf {
							collapsed := !filter && ni < len(app.outliner_collapsed) && app.outliner_collapsed[ni]
							_ = ui_icon_box(ui, fmt.tprintf("###out_chv_%d_%d", panel_id, ni), collapsed ? .Chevron_Right : .Chevron_Down, ui_theme_color(ui, .Text_Muted), math.round(ui.font_size * 0.85), math.round(ui.font_size * 0.68))
						} else if node.depth > 0 {
							sp_in := ui_make_box(ui, "", {})
							sp_in.pref_size = {ui_px(math.round(ui.font_size * 0.45), 1.0), ui_pct(1.0, 0.0)}
						}
						_ = ui_icon_box(ui, fmt.tprintf("###out_ic_%d_%d", panel_id, ni), row_icon, icon_col, math.round(ui.font_size * 1.05), math.round(ui.font_size * 0.82))
						nlbl := ui_make_box(ui, fmt.tprintf("%s###out_nt_%d_%d", nname, panel_id, ni), {.Draw_Text, .Clip})
						nlbl.pref_size = {ui_text_dim(0, 0.2), ui_pct(1.0, 0.0)}
						nlbl.text_color = txt_col
						if pending > 0 && (!is_leaf || rect_width(row.rect) >= ui.font_size*14) {
							ui_spacer(ui)
							if v := tree.change[ni]; v > 0 {
								label, bg, fg, _ := app_diff_conflict_visuals(ui, app.diff.changes[v-1])
								_ = ui_badge(ui, fmt.tprintf("%s###change_%d_%d", label, panel_id, ni), bg, fg)
							} else {
								_ = ui_badge(ui, fmt.tprintf("%d###count_%d_%d", pending, panel_id, ni), ui_theme_color(ui, .Selected), ui_theme_color(ui, .Text))
							}
						}
						ui_pop_parent(ui)
						if pending > 0 && app.pending_update == nil && !is_leaf && (filter || ni >= len(app.outliner_collapsed) || !app.outliner_collapsed[ni]) {
							actions := ui_make_box(ui, fmt.tprintf("###branch_actions_%d_%d", panel_id, ni), {})
							actions.pref_size = {ui_pct(1,0), ui_children_sum(1)}
							actions.child_layout_axis = .X
							ui_push_parent(ui, actions)
							for title, k in ([2]string{"Accept safe", "Reject"}) {
								btn := ui_icon_button(ui, fmt.tprintf("%s###review_%d_%d_%d", title, panel_id, ni, k), .None, false, false, false)
								btn.box.pref_size[0] = ui_pct(0.5,0)
								if btn.clicked {
									if k == 0 { app_push_command(app, Cmd_Review_Branch{node = ni}) } else { app_push_command(app, Cmd_Reject_Changes{node = ni}) }
								}
							}
							ui_pop_parent(ui)
							app_removed_rows(app, tree, ni, int(node.depth)+1, panel_id, search_query)
						}

						if sig.hovering {
							if is_leaf && node.display_body_id != max(u32) {
								app.hovered_body = node.display_body_id
							}
							item_hit = true
						}
						if sig.clicked {
							item_hit = true
							if !is_leaf && ni < len(app.outliner_collapsed) && ui.input.mouse_pos.x < sig.box.rect.x0 + sig.box.padding[0] + ui.font_size * 1.35 {
								app.outliner_collapsed[ni] = !app.outliner_collapsed[ni]
							} else if app.pending_update != nil {
								app_push_command(app, Cmd_Target_Update{node_idx = ni})
							} else if pending > 0 && tree.change[ni] > 0 {
								app_push_command(app, Cmd_Select_Diff_Change{index = tree.change[ni]-1})
							} else {
								app_push_command(app, Cmd_Select_Node{node_idx = u32(ni), additive = ui.input.ctrl || ui.input.shift})
							}
						}
					}
				} else {
					match_idx := 0
					for bi in 0 ..< len(snap.model.bodies) {
						name := brep_body_name(&snap.model, bi)
						if !fuzzy_match_ci(name, search_query) { continue }
						is_find_cur := len(search_query) > 0 && match_idx == search_sel_idx
						match_idx += 1
						is_sel := (bi < len(app.selected_parts) && app.selected_parts[bi]) || is_find_cur
						is_hidden := app_is_body_hidden_in_design(app, u32(bi))

						row_icon := UI_Icon.Cube
						has_diff_accent := false
						accent_bar_col := ui_theme_color(ui, .Border_Focused)
						txt_col := is_hidden ? ui_theme_color(ui, .Text_Muted) : ui_theme_color(ui, .Text)
						icon_col := txt_col
						if app.diff.active && bi < len(app.diff.curr_body_diff) {
							switch app.diff.curr_body_diff[bi] {
							case .Added:
								row_icon = .Plus
								has_diff_accent = true
								accent_bar_col = ui_theme_color(ui, .Diff_Added)
								icon_col = ui_theme_color(ui, .Diff_Added)
								txt_col = ui_theme_color(ui, .Diff_Added)
							case .Modified, .Moved:
								row_icon = .Warning
								has_diff_accent = true
								accent_bar_col = ui_theme_color(ui, .Diff_Modified)
								icon_col = ui_theme_color(ui, .Diff_Modified)
								txt_col = ui_theme_color(ui, .Diff_Modified)
							case .Removed:
								row_icon = .Minus
								has_diff_accent = true
								accent_bar_col = ui_theme_color(ui, .Diff_Removed)
								icon_col = ui_theme_color(ui, .Diff_Removed)
								txt_col = ui_theme_color(ui, .Diff_Removed)
							case .Unchanged:
							}
						}
						if is_sel { txt_col = ui_theme_color(ui, .Text) }

						row := ui_make_box(ui, fmt.tprintf("###out_b_%d_%d", panel_id, bi), {
							.Clickable, .Draw_Background, .Draw_Hot_Effects, .Draw_Active_Effects, .Clip,
						})
						row.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.65, 1.0)}
						row.child_layout_axis = .X
						row.padding = {math.round(ui.font_size * 0.45), 2}
						row.gap = math.round(ui.font_size * 0.35)
						row.bg_color = is_sel ? ui_theme_color(ui, .Selected) : 0
						row.hot_bg_color = is_sel ? ui_theme_color(ui, .Selected) : ui_theme_color(ui, .Button_Hot)
						row.active_bg_color = ui_theme_color(ui, .Button_Active)
						row.corner_radius = 2.0
						row.hover_cursor = .Hand
						sig := ui_signal_from_box(ui, row)

						if is_sel || has_diff_accent {
							bar := ui_make_box(ui, fmt.tprintf("###out_bbar_%d_%d", panel_id, bi), {.Floating_X, .Floating_Y, .Draw_Background})
							bar.fixed_pos = {0, 2}
							bar.pref_size = {ui_px(2.0, 1.0), ui_px(max(f32(4), rect_height(row.rect) - 4), 1.0)}
							bar.bg_color = accent_bar_col
						}
						ui_push_parent(ui, row)
						_ = ui_icon_box(ui, fmt.tprintf("###out_bic_%d_%d", panel_id, bi), row_icon, icon_col, math.round(ui.font_size * 1.05), math.round(ui.font_size * 0.82))
						nlbl := ui_make_box(ui, fmt.tprintf("%s###out_bt_%d_%d", name, panel_id, bi), {.Draw_Text})
						nlbl.pref_size = {ui_text_dim(0, 0.2), ui_pct(1.0, 0.0)}
						nlbl.text_color = txt_col
						ui_pop_parent(ui)
						if sig.hovering {
							app.hovered_body = u32(bi)
							item_hit = true
						}
						if sig.clicked {
							item_hit = true
							app_push_command(app, Cmd_Select_Part{body_id = u32(bi), additive = ui.input.ctrl || ui.input.shift})
						}
					}
				}
				if app.diff.active {
					for ch, ci in app.diff.changes {
						if ch.kind != .Removed || !fuzzy_match_ci(ch.name, search_query) { continue }
						row := ui_make_box(ui, fmt.tprintf("###out_rem_%d_%d", panel_id, ci), {.Clickable, .Draw_Background, .Draw_Hot_Effects, .Clip})
						row.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.60, 1.0)}
						row.child_layout_axis = .X
						row.padding = {math.round(ui.font_size * 0.45), 2}
						row.gap = math.round(ui.font_size * 0.35)
						row.bg_color = 0
						row.hot_bg_color = ui_theme_color(ui, .Button_Hot)
						row.corner_radius = 2.0
						row.hover_cursor = .Hand
						sig := ui_signal_from_box(ui, row)
						ui_push_parent(ui, row)
						_ = ui_icon_box(ui, fmt.tprintf("###out_ric_%d_%d", panel_id, ci), .Minus, ui_theme_color(ui, .Diff_Removed), math.round(ui.font_size * 1.0), math.round(ui.font_size * 0.78))
						nlbl := ui_make_box(ui, fmt.tprintf("%s###out_rt_%d_%d", ch.name, panel_id, ci), {.Draw_Text, .Clip})
						nlbl.pref_size = {ui_text_dim(0, 0.2), ui_pct(1.0, 0.0)}
						nlbl.text_color = ui_theme_color(ui, .Diff_Removed)
						ui_pop_parent(ui)
						if sig.hovering { item_hit = true }
						if sig.clicked {
							item_hit = true
							app_push_command(app, Cmd_Select_Diff_Change{index = ci})
						}
					}
				}
			} else {
				_ = ui_label(ui, "No model loaded###out_empty_3d", true, 1.3)
			}
		}

		ui_divider(ui, fmt.tprintf("###out_div_%d", panel_id))
		vs_sig := ui_collapsible_section_header(ui, fmt.tprintf("out_vs_hdr_%d", panel_id), "ARRANGE", app.outliner_vector_collapsed, .Sheet)
		if vs_sig.hovering { item_hit = true }
		if vs_sig.clicked {
			item_hit = true
			app_push_command(app, Cmd_Toggle_Outliner_Section{section = .Vector_Space})
		}

		if !app.outliner_vector_collapsed || len(search_query) > 0 {
			vs_tree := &app.vector_space
			cache := &app.vector_cache
			rows: []Vector_Tree_Row
			if search_query != "" || len(vs_tree.items) < 128 {
				rows = vector_tree_rows(vs_tree, search_query)
			} else {
				if cache.tree_revision != vs_tree.revision || len(cache.tree) != len(vs_tree.items)+2 || cache.tree_items != raw_data(vs_tree.items) {
					if cache.tree.allocator.procedure == nil { cache.tree = make([dynamic]Vector_Tree_Row, app.allocator) }
					resize(&cache.tree, len(vs_tree.items)+2)
					copy(cache.tree[:], vector_tree_rows(vs_tree, ""))
					cache.tree_revision, cache.tree_items = vs_tree.revision, raw_data(vs_tree.items)
				}
				rows = cache.tree[:]
			}
			root := len(app.vector_space.items)
			searching := search_query != ""
			window := Vector_Row_Window{stride = ui_em(ui, 1.62).value + sc.gap, height = max(rect_height(sc.rect), ui.input.viewport_h)}
			win: ^Vector_Row_Window
			if root > 128 {
				win = &window
				window.y = sc.last.rel_pos[1] + sc.last.calc_size[1] + sc.gap - sc.view_off_y
			}
			app_emit_vec_outliner_children(app, panel_id, rows, root, 0, searching, &item_hit, win)
			vector_flush_skipped(ui, &window)
			if rows[root + 1].first >= 0 {
				collapsed := !searching && app_vec_outliner_is_collapsed(app, 0)
				sig := ui_collapsible_section_header(ui, fmt.tprintf("out_loose_%d", panel_id), "Unassigned Parts", collapsed, .Flat_Part)
				if sig.hovering || sig.clicked { item_hit = true }
				if sig.clicked { app_push_command(app, Cmd_Toggle_Vector_Branch{item_id = 0}) }
				if !collapsed {
					window.y += window.stride
					app_emit_vec_outliner_children(app, panel_id, rows, root + 1, 1, searching, &item_hit, win)
					vector_flush_skipped(ui, &window)
				}
			}
		}
		ui_pop_parent(ui)
		if sc_sig.clicked && !item_hit && !ui.input.ctrl && app.palette.kind == .None && !ui.drag_tab.active && !app.kb_insert.active {
			app_push_command(app, Cmd_Clear_Selection{})
		}

	case .Inspector:
		sc := ui_make_box(ui, fmt.tprintf("###insp_sc_%d", panel_id), {.Clip, .Scroll_Y, .Allow_Overflow_Y})
		sc.pref_size = {ui_pct(1.0, 0.0), ui_pct(1.0, 0.0)}
		sc.child_layout_axis = .Y
		sc.padding = {math.round(ui.font_size * 0.55), math.round(ui.font_size * 0.45)}
		sc.gap = 6
		ui_push_parent(ui, sc)
		draw_inspector(app,panel_id)
		slot_scroll := false
		defer {
			wheel := ui.input.mouse_wheel
			if slot_scroll { ui.input.mouse_wheel = 0 }
			_ = ui_signal_from_box(ui,sc)
			ui.input.mouse_wheel = wheel
		}
		if app.draw.tool == .Nodes {
			ui_pop_parent(ui)
			break
		}

		insp_field_row :: proc(app: ^App_State, panel_id: u32, item_id: u32, field: Inspector_Field, label: string, initial := "", alignment: f32 = 0) {
			ui := &app.ui
			pair := field == .Pos_X || field == .Pos_Y || field == .Sheet_W || field == .Sheet_H
			width := ui_pct(pair ? 0.5 : 1.0, 0)
			numeric := field != .Sheet_ID && field != .Label_Parent && field != .Label_Text
			val_str := initial
			value: f64
			mixed := false
			if numeric {
				number := &app.vector_cache.inspector.numbers[field]
				if !number.ready {
					first := true
					frames := path_frames(&app.vector_space)
					for &it,i in app.vector_space.items {
						if !it.selected { continue }
						v, valid := inspector_number(&it, field)
						if it.kind == .Artwork { v = path_number(frames[i],field) }
						if !valid { return }
						if first { value = v; first = false }
						if math.abs(v-value) > 1e-8 { mixed = true; break }
					}
					number.ready, number.value, number.mixed = true, value, mixed
				}
				value, mixed = number.value, number.mixed
				if field == .Label_Height && app.scaling_text { value *= app.vec_spacing_scale }
				val_str = mixed ? "Mixed" : fmt.tprintf("%.2f", value)
			}
			editing := (app.inspector_edit.field == field && app.inspector_edit.item_id == item_id)
			if field == .Label_Text {
				box := ui_make_box(ui,fmt.tprintf("###text_edit_%d",panel_id),{.Clickable,.Clip,.Draw_Background,.Draw_Border,.Draw_Hot_Effects})
				box.pref_size = {width,ui_px(12+3*(math.ceil(ui.font.line_height)+2),1)}
				box.bg_color = ui_theme_color(ui,.Button)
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
			height := ui_em(ui,field == .Label_Height ? 1.95 : 1.65)
			if editing {
				input := ui_text_input_box(ui, fmt.tprintf("insp_ed_%d_%d", panel_id, int(field)), &app.inspector_edit.input, fmt.tprintf("%s ", label), "", "", true, height, 2.0)
				input.pref_size[0] = width
				return
			}
			row := ui_make_box(ui, fmt.tprintf("###insp_r_%d_%d_%d", panel_id, item_id, int(field)), {
				.Clickable, .Draw_Background, .Draw_Hot_Effects, .Clip,
			})
			row.pref_size = {width, height}
			row.child_layout_axis = .X
			row.padding = {math.round(ui.font_size * 0.35), 2}
			row.gap = 6
			row.bg_color = 0
			row.hot_bg_color = ui_theme_color(ui, .Button_Hot)
			row.corner_radius = 2.0
			row.hover_cursor = numeric ? .Size_WE : .Hand
			sig := ui_signal_from_box(ui, row)
			dx := ui.input.mouse_pos.x - ui.drag_start_pos.x
			scrub := numeric && (sig.dragging || sig.released) && math.abs(dx) >= 3
			if scrub {
				delta := f64(math.round(dx)) * (field == .Rot_Deg ? 1.0 : 0.1)
				val_str = mixed ? fmt.tprintf("%+.2f", delta) : fmt.tprintf("%.2f", value+delta)
				app.inspector_edit.scrub_field = field
				app.inspector_edit.scrub_delta = delta
				if sig.released { app_push_command(app, inspector_scrub_command(&app.inspector_edit)) }
			}
			ui_push_parent(ui, row)
			k_lbl := ui_make_box(ui, fmt.tprintf("%s###insp_rk_%d_%d_%d", label, panel_id, item_id, int(field)), {.Draw_Text})
			k_lbl.pref_size = {ui_text_dim(0, 0.4), ui_pct(1.0, 0.0)}
			k_lbl.text_color = ui_theme_color(ui, .Text_Muted)
			ui_spacer(ui)
			v_txt := val_str
			v_lbl := ui_make_box(ui, fmt.tprintf("%s###insp_rv_%d_%d_%d", v_txt, panel_id, item_id, int(field)), {.Draw_Text})
			v_lbl.pref_size = {ui_text_dim(0, 1.0), ui_pct(1.0, 0.0)}
			v_lbl.text_color = ui_theme_color(ui, .Text)
			ui_pop_parent(ui)
			if sig.clicked && !scrub {
				app_inspector_begin_edit(app, field, item_id, val_str)
			}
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

		insp_kv_row :: proc(ui: ^UI_State, key, label, val: string, val_col: u32 = 0) {
			row := ui_make_box(ui, key, {})
			row.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.32, 1.0)}
			row.child_layout_axis = .X
			row.gap = 6
			ui_push_parent(ui, row)
			kl := ui_make_box(ui, fmt.tprintf("%s###%s_k", label, key), {.Draw_Text})
			kl.pref_size = {ui_text_dim(0, 0.4), ui_pct(1.0, 0.0)}
			kl.text_color = ui_theme_color(ui, .Text_Muted)
			ui_spacer(ui)
			vl := ui_make_box(ui, fmt.tprintf("%s###%s_v", val, key), {.Draw_Text})
			vl.pref_size = {ui_text_dim(0, 1.0), ui_pct(1.0, 0.0)}
			vl.text_color = (val_col != 0) ? val_col : ui_theme_color(ui, .Text)
			ui_pop_parent(ui)
		}

		summary := &app.vector_cache.inspector
		items := app.vector_space.items
		refresh := !summary.valid || summary.revision != app.vector_space.revision ||
		           summary.items != raw_data(items) || summary.count != len(items) || summary.snapshot != snap ||
		           (app.vec_transform_active && !app.gpu_preview)
		sel_it: ^Flat_Item
		if refresh {
			summary^ = Inspector_Summary{valid = !app.vec_transform_active || app.gpu_preview,
			                            revision = app.vector_space.revision, items = raw_data(items),
			                            count = len(items), snapshot = snap, same_kind = true, same_group = true}
			for &it, idx in app.vector_space.items {
				summary.kind_counts[it.kind] += 1
				if !it.selected { continue }
				if sel_it == nil { sel_it = &it; summary.first = idx }
				summary.sel_cnt += 1
				summary.same_kind = summary.same_kind && it.kind == sel_it.kind
				summary.same_group = summary.same_group && it.part_group_id == sel_it.part_group_id
				summary.has_group = summary.has_group || it.kind == .Group
				summary.mixed_parent = summary.mixed_parent || it.parent_id != sel_it.parent_id
				summary.mixed_anchor = summary.mixed_anchor || it.label_anchor != sel_it.label_anchor
			}
		} else if summary.sel_cnt > 0 {
			sel_it = &items[summary.first]
		}
		kind_counts := summary.kind_counts
		sel_cnt := summary.sel_cnt
		same_kind := summary.same_kind
		same_group := summary.same_group
		has_group := summary.has_group
		mixed_parent := summary.mixed_parent
		mixed_anchor := summary.mixed_anchor
		if sel_it != nil {
			{
				cid := flat_item_computed_id(sel_it)
				h_icon := UI_Icon.Flat_Part
				h_ic_col := ui_theme_color(ui, .Text)
				h_title := flat_item_name(&app.vector_space, sel_it)
				switch sel_it.kind {
				case .Sheet: h_icon = .Sheet; h_title = "Sheet"
				case .Part:  h_icon = .Flat_Part
				case .Label: h_icon = .Tag; h_title = "Label"
				case .Group: h_icon = .Assembly
				case .Artwork: h_title = fmt.tprintf("%v %d",sel_it.curve.kind,sel_it.id)
				}
				badge_txt := cid
				if sel_cnt > 1 {
					h_title = "Selection"
					h_icon = .Assembly
					badge_txt = fmt.tprintf("%d items", sel_cnt)
				}

				if sel_cnt == 1 && sel_it.kind == .Group {
					if refresh {
						mcnt := 0
						for &ch in app.vector_space.items {
							if ch.kind != .Group && flat_item_is_descendant_of(&app.vector_space, ch.id, sel_it.id) {
								mcnt += 1
							}
						}
						summary.members = mcnt
					}
					mcnt := summary.members
					badge_txt = fmt.tprintf("%d items", mcnt)
				}

				_ = ui_card_begin(ui, fmt.tprintf("###insp_hdr_card_%d", panel_id))
				{
					hrow := ui_make_box(ui, fmt.tprintf("###insp_hrow_%d", panel_id), {})
					hrow.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.5, 1.0)}
					hrow.child_layout_axis = .X
					hrow.gap = 6
					ui_push_parent(ui, hrow)
					_ = ui_icon_box(ui, fmt.tprintf("###insp_hic_%d", panel_id), h_icon, h_ic_col, math.round(ui.font_size * 1.15), math.round(ui.font_size * 0.92))
					hlbl := ui_make_box(ui, fmt.tprintf("%s###insp_hdr_%d", h_title, panel_id), {.Draw_Text})
					hlbl.pref_size = {ui_text_dim(0, 0.2), ui_pct(1.0, 0.0)}
					hlbl.text_color = ui_theme_color(ui, .Text)
					ui_spacer(ui)
					_ = ui_badge(ui, fmt.tprintf("%s###insp_hid_%d", badge_txt, panel_id), pack_rgba8(26, 26, 33, 255), ui_theme_color(ui, .Text), pack_rgba8(48, 48, 58, 255))
					ui_pop_parent(ui)
				}
				ui_pop_parent(ui)

				if !has_group {
					ui_section_header(ui, fmt.tprintf("insp_tr_h_%d", panel_id), "POSITION", "mm")
					_ = ui_card_begin(ui, fmt.tprintf("###insp_tr_card_%d", panel_id))
					{
						insp_pair(app, panel_id, sel_it.id, false)
						insp_field_row(app, panel_id, sel_it.id, .Rot_Deg, "Rotation (deg)")
					}
					ui_pop_parent(ui)
				}

				if same_kind {
				switch sel_it.kind {
				case .Group,.Artwork:
				case .Sheet:
					ui_section_header(ui, fmt.tprintf("insp_sh_h_%d", panel_id), "SHEET SIZE", "mm", .Sheet)
					_ = ui_card_begin(ui, fmt.tprintf("###insp_sh_card_%d", panel_id))
					{
						if sel_cnt == 1 { insp_field_row(app, panel_id, sel_it.id, .Sheet_ID, "Sheet ID", cid) }
						insp_pair(app, panel_id, sel_it.id, true)
						if sel_cnt == 1 {
							insp_kv_row(ui, fmt.tprintf("###insp_sin_%d", panel_id), "Inches", fmt.tprintf("%.2f\" x %.2f\"", sel_it.size_mm.x / 25.4, sel_it.size_mm.y / 25.4), ui_theme_color(ui, .Text_Muted))

							pr_row := ui_make_box(ui, fmt.tprintf("###insp_presets_%d", panel_id), {})
							pr_row.pref_size = {ui_pct(1.0, 0.0), ui_children_sum(1.0)}
							pr_row.child_layout_axis = .X
							pr_row.gap = 4
							ui_push_parent(ui, pr_row)
							b1 := ui_button(ui, fmt.tprintf("12x12\"###pr_12_%d", panel_id)); b1.box.pref_size[0] = ui_pct(0.33, 0.0)
							if b1.clicked { app_push_command(app, Cmd_Resize_Sheet{item_id = sel_it.id, size_mm = {304.8, 304.8}}) }
							b2 := ui_button(ui, fmt.tprintf("24x12\"###pr_24_%d", panel_id)); b2.box.pref_size[0] = ui_pct(0.34, 0.0)
							if b2.clicked { app_push_command(app, Cmd_Resize_Sheet{item_id = sel_it.id, size_mm = {609.6, 304.8}}) }
							b3 := ui_button(ui, fmt.tprintf("24x24\"###pr_24b_%d", panel_id)); b3.box.pref_size[0] = ui_pct(0.33, 0.0)
							if b3.clicked { app_push_command(app, Cmd_Resize_Sheet{item_id = sel_it.id, size_mm = {609.6, 609.6}}) }
							ui_pop_parent(ui)
						}
					}
					ui_pop_parent(ui)

				case .Part:
					host_str := "Off-Sheet (?)"
					if sel_it.host_sheet_id != FLAT_ITEM_NONE {
						if sidx := vector_space_find_by_id(&app.vector_space, sel_it.host_sheet_id); sidx >= 0 {
							host_str = fmt.tprintf("Sheet %s", flat_item_computed_id(&app.vector_space.items[sidx]))
						}
					}
					if refresh {
						inst_cnt := 0
						mixed_side, mixed_size := false, false
						sz := flat_item_local_size_mm(&app.vector_space, sel_it)
						for &it2 in app.vector_space.items {
							if it2.selected {
								if it2.host_sheet_id != sel_it.host_sheet_id { summary.mixed_host = true }
								mixed_side = mixed_side || it2.flipped_side != sel_it.flipped_side
								mixed_size = mixed_size || (it2.proj_id != sel_it.proj_id && flat_item_local_size_mm(&app.vector_space, &it2) != sz)
							}
							if it2.kind == .Part && it2.part_group_id == sel_it.part_group_id { inst_cnt += 1 }
						}
						summary.instances, summary.mixed_side, summary.mixed_size = inst_cnt, mixed_side, mixed_size
					}
					if summary.mixed_host { host_str = "Mixed" }
					inst_cnt, mixed_side, mixed_size := summary.instances, summary.mixed_side, summary.mixed_size
					sz := flat_item_local_size_mm(&app.vector_space, sel_it)
					score_cnt := 0
					engr_cnt := 0
					if pslot := proj_pool_slot(&app.vector_space.proj_pool, sel_it.proj_id); pslot >= 0 {
						ls := int(app.vector_space.proj_pool.loop_start[pslot])
						lc := int(app.vector_space.proj_pool.loop_count[pslot])
						for li in 0 ..< lc {
							layer := Proj_Layer(app.vector_space.proj_pool.loops[ls + li].layer)
							if layer == .Score { score_cnt += 1 } else if layer == .Engrave { engr_cnt += 1 }
						}
					}

					ui_section_header(ui, fmt.tprintf("insp_pt_h_%d", panel_id), "PART", same_group ? fmt.tprintf("x%d", max(sel_it.qty, u32(1))) : "", .Flat_Part)
					_ = ui_card_begin(ui, fmt.tprintf("###insp_pt_card_%d", panel_id))
					{
						insp_kv_row(ui, fmt.tprintf("###insp_ph_%d", panel_id), "Host", host_str)
						insp_kv_row(ui, fmt.tprintf("###insp_pi_%d", panel_id), "Side", mixed_side ? "Mixed" : (sel_it.flipped_side ? "Flipped (Back)" : "Front"))
						insp_kv_row(ui, fmt.tprintf("###insp_pb_%d", panel_id), "Size", mixed_size ? "Mixed" : fmt.tprintf("%.1f x %.1f mm", sz.x, sz.y))
						insp_kv_row(ui, fmt.tprintf("###insp_pl_%d", panel_id), "Layers", !same_group ? "By part" : fmt.tprintf("Cut, Engr:%d, Score:%d", engr_cnt, score_cnt), ui_theme_color(ui, .Text_Muted))
						if same_group && inst_cnt > 1 {
							insp_kv_row(ui, fmt.tprintf("###insp_pins_%d", panel_id), "Instances", fmt.tprintf("%d sheets", inst_cnt), ui_theme_color(ui, .Text_Muted))
						}
						btn_lbl := app.flat_face_select_active ? fmt.tprintf("Select Flat Side (Active)###insp_flat_face_%d", panel_id) : fmt.tprintf("Select Flat Side###insp_flat_face_%d", panel_id)
						if same_group && ui_icon_button(ui, btn_lbl, .Flip, app.flat_face_select_active, false, true).clicked {
							if app.flat_face_select_active {
								app_push_command(app, Cmd_Stop_Flat_Face_Select{})
							} else {
								app_push_command(app, Cmd_Begin_Flat_Face_Select{})
							}
						}
					}
					ui_pop_parent(ui)

					if sel_cnt == 1 && sel_it.overhang_warn {
						_ = ui_card_begin(ui, fmt.tprintf("###insp_ov_card_%d", panel_id), ui_theme_color(ui, .Diff_Modified_Bg), ui_theme_color(ui, .Diff_Modified))
						wrow := ui_make_box(ui, fmt.tprintf("###insp_ovr_%d", panel_id), {})
						wrow.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.35, 1.0)}
						wrow.child_layout_axis = .X
						wrow.gap = 5
						ui_push_parent(ui, wrow)
						_ = ui_icon_box(ui, fmt.tprintf("###insp_ovic_%d", panel_id), .Warning, ui_theme_color(ui, .Diff_Modified), math.round(ui.font_size * 0.95), math.round(ui.font_size * 0.80))
						wl := ui_label(ui, fmt.tprintf("Overhang outside sheet###insp_ov_%d", panel_id), false, 1.25)
						wl.text_color = ui_theme_color(ui, .Diff_Modified)
						ui_pop_parent(ui)
						ui_pop_parent(ui)
					}

				case .Label:
					par_disp := "None"
					if sel_it.parent_id != FLAT_ITEM_NONE {
						if pidx := vector_space_find_by_id(&app.vector_space, sel_it.parent_id); pidx >= 0 {
							par_disp = fmt.tprintf("%s (#%d)", flat_item_computed_id(&app.vector_space.items[pidx]), sel_it.parent_id)
						}
					}
					ui_section_header(ui, fmt.tprintf("insp_lb_h_%d", panel_id), "LABEL", "", .Tag)
					_ = ui_card_begin(ui, fmt.tprintf("###insp_lb_card_%d", panel_id))
					{
						if name := flat_item_name(&app.vector_space,sel_it); name != "" && sel_cnt == 1 {
							insp_field_row(app,panel_id,sel_it.id,.Label_Text,"Text",name,f32(text_alignment(sel_it.text_style)))
						}
						family := flat_item_token(&app.vector_space,sel_it)
						if family == "" {
							legacy := TEXT_FONTS
							family = legacy[sel_it.text_style & TEXT_FONT_MASK]
						}
						open := app.font_menu_item == sel_it.id
						picker := ui_button(ui,fmt.tprintf("%s###font_%d",family,panel_id),0,open)
						picker.box.pref_size = {ui_pct(1,0),ui_em(ui,1.95)}
						picker.box.flags += {.Clip}
						picker.box.text_align_center = false
						picker.box.bg_color = ui_theme_color(ui,open ? .Selected : .Button)
						ui_push_parent(ui,picker.box)
						ui_spacer(ui)
						_ = ui_icon_box(ui,fmt.tprintf("###font_chevron_%d",panel_id),.Chevron_Down,ui_theme_color(ui,.Text_Muted))
						ui_pop_parent(ui)
						if open { app.font_catalog.anchor = picker.box }
						if picker.clicked {
							if cmd := app_inspector_command(app); cmd != nil { app_push_command(app,cmd) }
							app.inspector_edit.field = .None
							app_push_command(app,Cmd_Open_Font_Menu{})
						}

						format := ui_make_box(ui,fmt.tprintf("###text_format_%d",panel_id),{})
						format.pref_size = {ui_pct(1,0),ui_em(ui,1.95)}
						format.child_layout_axis = .X
						format.gap = 4
						ui_push_parent(ui,format)
						for flag,i in ([2]u8{TEXT_BOLD,TEXT_ITALIC}) {
							active := sel_it.text_style & flag != 0
							style := ui_mini_icon_button(ui,fmt.tprintf("###style_%d_%d",panel_id,i),
								i == 0 ? .Bold : .Italic,ui_theme_color(ui,active ? .Text_Accent : .Text))
							style.box.pref_size[0] = ui_em(ui,2.25)
							style.box.icon_size = math.round(ui.font_size*1.12)
							style.box.bg_color = ui_theme_color(ui,active ? .Selected : .Button)
							if style.clicked { app_push_command(app,Cmd_Format_Text{mask=flag,value=active ? 0 : flag}) }
						}
						ui_spacer(ui)
						for icon,i in ([3]UI_Icon{.Align_Left,.Align_Center,.Align_Right}) {
							value := u8(i)<<4
							active := sel_it.text_style & TEXT_ALIGN_MASK == value
							align := ui_mini_icon_button(ui,fmt.tprintf("###text_align_%d_%d",panel_id,i),
								icon,ui_theme_color(ui,active ? .Text_Accent : .Text))
							align.box.pref_size[0] = ui_em(ui,2.25)
							align.box.icon_size = math.round(ui.font_size*1.12)
							align.box.bg_color = ui_theme_color(ui,active ? .Selected : .Button)
							if align.clicked { app_push_command(app,Cmd_Format_Text{mask=TEXT_ALIGN_MASK,value=value}) }
						}
						ui_pop_parent(ui)
						insp_field_row(app,panel_id,sel_it.id,.Label_Height,"Height (mm)")
						insp_field_row(app, panel_id, sel_it.id, .Label_Parent, "Parent", mixed_parent ? "Mixed" : par_disp)
						anc_str := mixed_anchor ? "Mixed" : (sel_it.label_anchor == .Bottom_Right ? "Bottom-Right" : "Free")
						if ui_icon_button(ui, fmt.tprintf("Anchor: %s###insp_anc_%d", anc_str, panel_id), .Tag, false, false, true).clicked {
							nxt_anc: Label_Anchor = (sel_it.label_anchor == .Bottom_Right) ? .Free : .Bottom_Right
							app_push_command(app, Cmd_Set_Label_Anchor{item_id = FLAT_ITEM_NONE, anchor = nxt_anc})
						}
					}
					ui_pop_parent(ui)
				}
				}
				if app.draw.tool == .Off { slot_scroll = inspector_slot_list(app,panel_id,sc) }
			}

		} else {
			ui_section_header(ui, fmt.tprintf("insp_ws_hdr_%d", panel_id), "ARRANGE", "", .Sheet)
			stat_row := ui_make_box(ui, fmt.tprintf("###insp_stats_%d", panel_id), {})
			stat_row.pref_size = {ui_pct(1.0, 0.0), ui_children_sum(1.0)}
			stat_row.child_layout_axis = .X
			stat_row.gap = 4
			ui_push_parent(ui, stat_row)
			{
				make_stat :: proc(ui: ^UI_State, key: string, cnt: int, name: string, icon: UI_Icon) {
					c := ui_card_begin(ui, key)
					c.pref_size[0] = ui_pct(0.5, 0.0)
					c.padding = {6, 5}
					c.gap = 2
					top := ui_make_box(ui, fmt.tprintf("%s_t", key), {})
					top.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.25, 1.0)}
					top.child_layout_axis = .X
					top.gap = 4
					ui_push_parent(ui, top)
					_ = ui_icon_box(ui, fmt.tprintf("%s_ic", key), icon, ui_theme_color(ui, .Text_Muted), math.round(ui.font_size * 0.85), math.round(ui.font_size * 0.72))
					vl := ui_make_box(ui, fmt.tprintf("%d###%s_v", cnt, key), {.Draw_Text})
					vl.pref_size = {ui_text_dim(0, 1.0), ui_pct(1.0, 0.0)}
					vl.text_color = ui_theme_color(ui, .Text)
					ui_pop_parent(ui)
					nl := ui_make_box(ui, fmt.tprintf("%s###%s_n", name, key), {.Draw_Text})
					nl.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.15, 1.0)}
					nl.text_color = ui_theme_color(ui, .Text_Muted)
					ui_pop_parent(ui)
				}
				make_stat(ui, fmt.tprintf("###st_sh_%d", panel_id), kind_counts[.Sheet], "Sheets", .Sheet)
				make_stat(ui, fmt.tprintf("###st_pt_%d", panel_id), kind_counts[.Part], "Parts", .Flat_Part)
			}
			ui_pop_parent(ui)

			if snap != nil {
				ui_divider(ui, fmt.tprintf("###insp_3d_div_%d", panel_id))
				ui_section_header(ui, fmt.tprintf("insp_3d_hdr_%d", panel_id), "3D", fmt.tprintf("%d", len(snap.model.bodies)), .Cube)
				_ = ui_card_begin(ui, fmt.tprintf("###insp_3d_card_%d", panel_id))
				insp_kv_row(ui, fmt.tprintf("###insp_3ds_%d", panel_id), "Source", snap.source_label)
				ui_pop_parent(ui)
			}
			if app.draw.tool == .Off { slot_scroll = inspector_slot_list(app,panel_id,sc) }
		}
		if app.draw.tool == .Off && (app.vector_space.effect_id != 0 || vector_space_count_kind(&app.vector_space,.Part) > 0) {
			slot_scroll = inspector_slot_list(app,panel_id,sc,tabs=true) || slot_scroll
			slot_scroll = effect_inspector(app,panel_id,sc) || slot_scroll
		}
		ui_pop_parent(ui)

	case .Diff_Inspector:
		if uninit_or_loading {
			if app.async_load.in_flight {
				ui_emit_loading_bar(ui, view_rect)
			}
			return
		}
		sc := ui_make_box(ui, fmt.tprintf("###diff_sc_%d", panel_id), {.Clip, .Scroll_Y, .Allow_Overflow_Y})
		sc.pref_size = {ui_pct(1.0, 0.0), ui_pct(1.0, 0.0)}
		sc.child_layout_axis = .Y
		sc.padding = {math.round(ui.font_size * 0.55), math.round(ui.font_size * 0.45)}
		sc.gap = 6
		_ = ui_signal_from_box(ui, sc)
		ui_push_parent(ui, sc)
		if app.diff.active && len(app.diff.changes) > 0 {
			if app.diff.active_change < 0 || app.diff.active_change >= len(app.diff.changes) {
				app.diff.active_change = 0
			}
			total_c := len(app.diff.changes)
			resolved_c := total_c - app.diff.unresolved_count
			prog := f32(resolved_c) / max(f32(total_c), 1.0)
			anim_prog := ui_anim(ui, fmt.tprintf("ds_prog_%d", panel_id), prog, prog, 18.0)

			// 1. Summary Header + Progress Bar + Diff Mode Strip
			_ = ui_card_begin(ui, fmt.tprintf("###ds_sum_card_%d", panel_id))
			{
				srow := ui_make_box(ui, fmt.tprintf("###ds_srow_%d", panel_id), {})
				srow.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.35, 1.0)}
				srow.child_layout_axis = .X
				srow.gap = 4
				ui_push_parent(ui, srow)
				if app.diff.added_count > 0 {
					_ = ui_badge(ui, fmt.tprintf("+%d###ds_sa_%d", app.diff.added_count, panel_id), ui_theme_color(ui, .Diff_Added_Bg), ui_theme_color(ui, .Diff_Added))
				}
				if app.diff.modified_count > 0 {
					_ = ui_badge(ui, fmt.tprintf("~%d###ds_sm_%d", app.diff.modified_count, panel_id), ui_theme_color(ui, .Diff_Modified_Bg), ui_theme_color(ui, .Diff_Modified))
				}
				if app.diff.removed_count > 0 {
					_ = ui_badge(ui, fmt.tprintf("-%d###ds_sr_%d", app.diff.removed_count, panel_id), ui_theme_color(ui, .Diff_Removed_Bg), ui_theme_color(ui, .Diff_Removed))
				}
				ui_spacer(ui)
				left_txt := (app.diff.unresolved_count == 0) ? "All resolved" : fmt.tprintf("%d left", app.diff.unresolved_count)
				ll := ui_label(ui, fmt.tprintf("%s###ds_left_%d", left_txt, panel_id), false, 1.25)
				ll.text_color = (app.diff.unresolved_count == 0) ? ui_theme_color(ui, .Diff_Added) : ui_theme_color(ui, .Text_Muted)
				ui_pop_parent(ui)

				// Animated progress track
				trk := ui_make_box(ui, fmt.tprintf("###ds_trk_%d", panel_id), {.Draw_Background, .Clip})
				trk.pref_size = {ui_pct(1.0, 0.0), ui_px(3.0, 1.0)}
				trk.bg_color = pack_rgba8(24, 24, 30, 255)
				trk.corner_radius = 1.0
				ui_push_parent(ui, trk)
				fill_w := max(f32(0), math.round(rect_width(trk.rect) * clamp_f32(anim_prog, 0, 1)))
				bar := ui_make_box(ui, fmt.tprintf("###ds_tfill_%d", panel_id), {.Floating_X, .Floating_Y, .Draw_Background})
				bar.fixed_pos = {0, 0}
				bar.pref_size = {ui_px(fill_w, 1.0), ui_px(3.0, 1.0)}
				bar.bg_color = (app.diff.unresolved_count == 0) ? ui_theme_color(ui, .Diff_Added) : ui_theme_color(ui, .Diff_Modified)
				bar.corner_radius = 1.0
				ui_pop_parent(ui)

				// Compact 4-way Diff Display Mode selector inside Diff Solver pane
				mrow := ui_make_box(ui, fmt.tprintf("###ds_mrow_%d", panel_id), {})
				mrow.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.45, 1.0)}
				mrow.child_layout_axis = .X
				mrow.gap = 3
				ui_push_parent(ui, mrow)
				d_modes := [4]Diff_Mode{.Overlay, .New_Only, .Old_Only, .Changes_Only}
				d_lbls := [4]string{"Ovl", "New", "Old", "Chg"}
				if rect_width(mrow.rect) < ui.font_size * 12 { d_lbls = {"Ov", "N", "O", "Ch"} }
				for mi in 0 ..< 4 {
					is_dm := app.diff.mode == d_modes[mi]
					mb := ui_make_box(ui, fmt.tprintf("%s###ds_dm_%d_%d", d_lbls[mi], panel_id, mi), {
						.Clickable, .Draw_Background, .Draw_Text, .Draw_Hot_Effects,
					})
					mb.pref_size = {ui_pct(0.25, 0.0), ui_pct(1.0, 0.0)}
					mb.padding = {2, 1}
					mb.bg_color = 0
					mb.hot_bg_color = ui_theme_color(ui, .Button_Hot)
					mb.border_px = 0.0
					mb.text_color = is_dm ? ui_theme_color(ui, .Text) : ui_theme_color(ui, .Text_Muted)
					mb.text_align_center = true
					mb.corner_radius = 2.0
					mb.hover_cursor = .Hand
					if is_dm {
						ui_push_parent(ui, mb)
						ind := ui_make_box(ui, fmt.tprintf("###ds_dm_ind_%d_%d", panel_id, mi), {.Floating_X, .Floating_Y, .Draw_Background})
						ind.fixed_pos = {0, max(f32(0), rect_height(mb.rect) - 1.5)}
						ind.pref_size = {ui_pct(1.0, 0.0), ui_px(1.5, 1.0)}
						ind.bg_color = ui_theme_color(ui, .Border_Focused)
						ui_pop_parent(ui)
					}
					if ui_signal_from_box(ui, mb).clicked {
						app_push_command(app, Cmd_Set_Diff_Mode{mode = d_modes[mi]})
					}
				}
				ui_pop_parent(ui)
			}
			ui_pop_parent(ui)

			// 2. Active Conflict Solver Card (navigator + details + stacked full-width action buttons)
			act_idx := app.diff.active_change
			ach := app.diff.changes[act_idx]
			abadge, abbg, abfg, aicon := app_diff_conflict_visuals(ui, ach)
			adetail, asheet := app_diff_conflict_detail_lines(app, ach)

			_ = ui_card_begin(ui, fmt.tprintf("###ds_act_card_%d", panel_id), pack_rgba8(15, 15, 19, 255), abfg)
			{
				nav := ui_make_box(ui, fmt.tprintf("###ds_nav_%d", panel_id), {})
				nav.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.55, 1.0)}
				nav.child_layout_axis = .X
				nav.gap = 3
				ui_push_parent(ui, nav)
				ps := ui_icon_button(ui, fmt.tprintf("###ds_prev_%d", panel_id), .Arrow_Left, false, false, false)
				ps.box.padding = {4, 2}
				if ps.clicked {
					app_push_command(app, Cmd_Prev_Diff_Change{unresolved_only = false})
				}
				cn := ui_make_box(ui, fmt.tprintf("%d/%d###ds_idx_%d", act_idx + 1, total_c, panel_id), {.Draw_Text})
				cn.pref_size = {ui_text_dim(2, 1.0), ui_pct(1.0, 0.0)}
				cn.text_color = ui_theme_color(ui, .Text_Muted)
				cn.text_align_center = true
				ns := ui_icon_button(ui, fmt.tprintf("###ds_next_%d", panel_id), .Arrow_Right, false, false, false)
				ns.box.padding = {4, 2}
				if ns.clicked {
					app_push_command(app, Cmd_Next_Diff_Change{unresolved_only = false})
				}
				ui_spacer(ui)
				if rect_width(nav.rect) >= ui.font_size * 13 {
					bdg := ui_badge(ui, fmt.tprintf("%s###ds_abdg_%d", abadge, panel_id), abbg, abfg, abfg)
					bdg.padding = {4, 1}
				}
				ui_pop_parent(ui)

				// Part title row with icon
				prow := ui_make_box(ui, fmt.tprintf("###ds_prow_%d", panel_id), {})
				prow.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.45, 1.0)}
				prow.child_layout_axis = .X
				prow.gap = 5
				ui_push_parent(ui, prow)
				_ = ui_icon_box(ui, fmt.tprintf("###ds_pic_%d", panel_id), aicon, abfg, math.round(ui.font_size * 1.05), math.round(ui.font_size * 0.85))
				pl := ui_make_box(ui, fmt.tprintf("%s###ds_pnm_%d", ach.name, panel_id), {.Draw_Text})
				pl.pref_size = {ui_text_dim(0, 0.2), ui_pct(1.0, 0.0)}
				pl.text_color = ui_theme_color(ui, .Text)
				ui_pop_parent(ui)

				if len(adetail) > 0 {
					dl := ui_label(ui, fmt.tprintf("%s###ds_det_%d", adetail, panel_id), true, 1.2)
					dl.text_color = ui_theme_color(ui, .Text_Muted)
				}
				if len(asheet) > 0 {
					sl := ui_label(ui, fmt.tprintf("%s###ds_sht_%d", asheet, panel_id), true, 1.2)
					sl.text_color = pack_rgba8(130, 175, 225, 255)
				}

				app_build_diff_solver_actions(app, act_idx, ach, panel_id)
				if ach.resolution == .Pending && ach.component_token != "" {
					if ui_icon_button(ui, fmt.tprintf("Reject component###reject_one_%d",panel_id), .Minus, false, true, true).clicked {
						app_push_command(app,Cmd_Reject_Changes{node = -1, change = act_idx})
					}
				}
			}
			ui_pop_parent(ui)

			// 3. Conflict Queue (Unresolved + Resolved)
			if app.diff.unresolved_count > 0 {
				ui_section_header(ui, fmt.tprintf("df_uhdr_%d", panel_id), "CONFLICTS", fmt.tprintf("%d", app.diff.unresolved_count), .Warning)
				match_idx := 0
				for ch, ci in app.diff.changes {
					if ch.resolution != .Pending || !fuzzy_match_ci(ch.name, search_query) { continue }
					is_act := (ci == app.diff.active_change) || (len(search_query) > 0 && match_idx == search_sel_idx)
					match_idx += 1
					badge, bg, fg, cicon := app_diff_conflict_visuals(ui, ch)

					row := ui_make_box(ui, fmt.tprintf("###df_ch_%d_%d", panel_id, ci), {
						.Clickable, .Draw_Background, .Draw_Hot_Effects, .Draw_Active_Effects, .Clip,
					})
					row.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.65, 1.0)}
					row.child_layout_axis = .X
					row.padding = {math.round(ui.font_size * 0.45), 2}
					row.gap = 5
					row.bg_color = is_act ? ui_theme_color(ui, .Selected) : 0
					row.hot_bg_color = ui_theme_color(ui, .Button_Hot)
					row.active_bg_color = ui_theme_color(ui, .Button_Active)
					row.corner_radius = 2.0
					row.hover_cursor = .Hand
					if is_act {
						bar := ui_make_box(ui, fmt.tprintf("###df_bar_%d_%d", panel_id, ci), {.Floating_X, .Floating_Y, .Draw_Background})
						bar.fixed_pos = {0, 2}
						bar.pref_size = {ui_px(2.0, 1.0), ui_px(max(f32(4), rect_height(row.rect) - 4), 1.0)}
						bar.bg_color = fg
					}
					sig := ui_signal_from_box(ui, row)
					ui_push_parent(ui, row)
					_ = ui_icon_box(ui, fmt.tprintf("###df_ic_%d_%d", panel_id, ci), cicon, fg, math.round(ui.font_size * 0.95), math.round(ui.font_size * 0.78))
					nl := ui_make_box(ui, fmt.tprintf("%s###df_nm_%d_%d", ch.name, panel_id, ci), {.Draw_Text, .Clip})
					nl.pref_size = {ui_text_dim(0, 0.2), ui_pct(1.0, 0.0)}
					nl.text_color = is_act ? ui_theme_color(ui, .Text) : fg
					ui_spacer(ui)
					if rect_width(row.rect) >= ui.font_size * 14 {
						_ = ui_badge(ui, fmt.tprintf("%s###df_bg_%d_%d", badge, panel_id, ci), bg, fg)
					}
					ui_pop_parent(ui)
					if sig.clicked {
						app_push_command(app, Cmd_Select_Diff_Change{index = ci})
					}
				}
			}

			if resolved_c > 0 {
				ui_section_header(ui, fmt.tprintf("df_rhdr_%d", panel_id), "RESOLVED", fmt.tprintf("%d", resolved_c), .Check)
				for ch, ci in app.diff.changes {
					if ch.resolution == .Pending || !fuzzy_match_ci(ch.name, search_query) { continue }
					is_act := (ci == app.diff.active_change)
					badge, bg, fg, cicon := app_diff_conflict_visuals(ui, ch)
					row := ui_make_box(ui, fmt.tprintf("###df_rch_%d_%d", panel_id, ci), {
						.Clickable, .Draw_Background, .Draw_Hot_Effects, .Clip,
					})
					row.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.55, 1.0)}
					row.child_layout_axis = .X
					row.padding = {math.round(ui.font_size * 0.45), 2}
					row.gap = 5
					row.bg_color = is_act ? ui_theme_color(ui, .Selected) : 0
					row.hot_bg_color = ui_theme_color(ui, .Button_Hot)
					row.corner_radius = 2.0
					row.hover_cursor = .Hand
					sig := ui_signal_from_box(ui, row)
					ui_push_parent(ui, row)
					_ = ui_icon_box(ui, fmt.tprintf("###df_ric_%d_%d", panel_id, ci), cicon, fg, math.round(ui.font_size * 0.90), math.round(ui.font_size * 0.74))
					nl := ui_make_box(ui, fmt.tprintf("%s###df_rnm_%d_%d", ch.name, panel_id, ci), {.Draw_Text, .Clip})
					nl.pref_size = {ui_text_dim(0, 0.2), ui_pct(1.0, 0.0)}
					nl.text_color = is_act ? ui_theme_color(ui, .Text) : ui_theme_color(ui, .Text_Muted)
					ui_spacer(ui)
					if rect_width(row.rect) >= ui.font_size * 14 {
						_ = ui_badge(ui, fmt.tprintf("%s###df_rbg_%d_%d", badge, panel_id, ci), bg, fg)
					}
					ui_pop_parent(ui)
					if sig.clicked {
						app_push_command(app, Cmd_Select_Diff_Change{index = ci})
					}
				}
			}

			ui_divider(ui, fmt.tprintf("###ds_ftr_div_%d", panel_id))
			if app.diff.unresolved_count > 0 {
				has_safe := false
				for dch in app.diff.changes {
					if dch.resolution == .Pending &&
					   (dch.conflict == .Geometry_Changed || dch.conflict == .Qty_Changed || dch.conflict == .Removed_Unlaid) {
						has_safe = true
						break
					}
				}
				if has_safe {
					if ui_icon_button(ui, fmt.tprintf("Accept Safe###ds_safe_%d", panel_id), .Check, false, false, true).clicked {
						for dch, dci in app.diff.changes {
							if dch.resolution == .Pending &&
							   (dch.conflict == .Geometry_Changed || dch.conflict == .Qty_Changed || dch.conflict == .Removed_Unlaid) {
								app_push_command(app, Cmd_Resolve_Diff_Accept{change_idx = dci})
							}
						}
					}
				}
			}
			if app_update_checkpoint(app) != 0 {
				if ui_icon_button(ui, fmt.tprintf("Reject Update###ds_reject_%d", panel_id), .Minus, false, true, false).clicked {
					app_push_command(app, Cmd_Reject_Update{})
				}
			}
			done_accent := (app.diff.unresolved_count == 0)
			if ui_icon_button(ui, fmt.tprintf("%s###ds_done_%d", done_accent ? "Done" : "Accept All", panel_id), .Check, done_accent, false, true).clicked {
				app_push_command(app, Cmd_Accept_Diff{})
			}
		} else {
			_ = ui_card_begin(ui, fmt.tprintf("###df_none_card_%d", panel_id))
			_ = ui_icon_box(ui, fmt.tprintf("###df_none_ic_%d", panel_id), .Check, ui_theme_color(ui, .Text_Muted), math.round(ui.font_size * 1.4), math.round(ui.font_size * 1.1))
			_ = ui_label(ui, "No active changes###df_none", true, 1.35)
			ui_pop_parent(ui)
		}
		ui_pop_parent(ui)

	case .Export_Log:
		sc := ui_make_box(ui, fmt.tprintf("###log_sc_%d", panel_id), {.Clip, .Scroll_Y, .Allow_Overflow_Y})
		sc.pref_size = {ui_pct(1.0, 0.0), ui_pct(1.0, 0.0)}
		sc.child_layout_axis = .Y
		sc.padding = {math.round(ui.font_size * 0.55), math.round(ui.font_size * 0.45)}
		sc.gap = 2
		_ = ui_signal_from_box(ui, sc)
		ui_push_parent(ui, sc)
		match_idx := 0
		for i := app.log_count - 1; i >= 0; i -= 1 {
			e := &app.log_entries[i]
			s := string(e.text[:e.len])
			if fuzzy_match_ci(s, search_query) {
				is_cur := len(search_query) > 0 && match_idx == search_sel_idx
				match_idx += 1
				lbl := ui_label(ui, fmt.tprintf("%s###lg_%d_%d", s, panel_id, i), !is_cur && i != app.log_count - 1, 1.25)
				if is_cur { lbl.text_color = ui_theme_color(ui, .Text_Accent) }
			}
		}
		ui_pop_parent(ui)

	case .Profiler:
		profile_panel(app, panel_id)

	case .Versions:
		sc := ui_make_box(ui, fmt.tprintf("###ver_sc_%d", panel_id), {.Clip, .Scroll_Y, .Allow_Overflow_Y})
		sc.pref_size = {ui_pct(1.0, 0.0), ui_pct(1.0, 0.0)}
		sc.child_layout_axis = .Y
		sc.padding = {math.round(ui.font_size * 0.4), math.round(ui.font_size * 0.35)}
		sc.gap = 4
		_ = ui_signal_from_box(ui, sc)
		ui_push_parent(ui, sc)

		// Summary & quick actions header
		_ = ui_card_begin(ui, fmt.tprintf("###ver_sum_%d", panel_id))
		{
			srow := ui_make_box(ui, fmt.tprintf("###ver_srow_%d", panel_id), {})
			srow.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.35, 1.0)}
			srow.child_layout_axis = .X
			srow.gap = 4
			ui_push_parent(ui, srow)
			_ = ui_badge(ui, fmt.tprintf("%d ver###ver_cnt_%d", len(app.versions.ids), panel_id), pack_rgba8(28, 32, 42, 255), ui_theme_color(ui, .Text))
			act_str := (app.versions.active_id != 0) ? fmt.tprintf("v%d", app.versions.active_id) : "none"
			_ = ui_badge(ui, fmt.tprintf("cur: %s###ver_act_%d", act_str, panel_id), pack_rgba8(24, 42, 34, 255), ui_theme_color(ui, .Diff_Added))
			ui_spacer(ui)
			_ = ui_label(ui, fmt.tprintf("%d vec / %d brep###ver_pools_%d", len(app.vector_space.proj_pool.ids), len(app.brep_blobs), panel_id), true, 1.2)
			ui_pop_parent(ui)

			arow := ui_make_box(ui, fmt.tprintf("###ver_arow_%d", panel_id), {})
			arow.pref_size = {ui_pct(1.0, 0.0), ui_children_sum(1.0)}
			arow.child_layout_axis = .X
			arow.gap = 4
			ui_push_parent(ui, arow)
			b_chk := ui_icon_button(ui, fmt.tprintf("+ Checkpoint###ver_chk_%d", panel_id), .Plus, false, false, false)
			b_chk.box.pref_size[0] = ui_pct(0.55, 0.0)
			if b_chk.clicked {
				app_push_command(app, Cmd_Create_Version{label = "Checkpoint", trigger = .Manual_Checkpoint})
			}
			b_sav := ui_icon_button(ui, fmt.tprintf("Save###ver_sav_%d", panel_id), .Check, true, false, false)
			b_sav.box.pref_size[0] = ui_pct(0.45, 0.0)
			if b_sav.clicked {
				app_push_command(app, Cmd_Save_Project{})
			}
			ui_pop_parent(ui)
		}
		ui_pop_parent(ui)

		if len(app.versions.ids) == 0 {
			_ = ui_card_begin(ui, fmt.tprintf("###ver_empty_%d", panel_id))
			_ = ui_label(ui, "No versions yet. Save (.plyp) or update Fusion model to record versions.###ver_emp_lbl", true, 1.3)
			ui_pop_parent(ui)
		} else {
			vlist := ui_make_box(ui, fmt.tprintf("###ver_list_%d", panel_id), {})
			vlist.pref_size = {ui_pct(1.0, 0.0), ui_children_sum(1.0)}
			vlist.child_layout_axis = .Y
			vlist.gap = 0
			ui_push_parent(ui, vlist)

			match_idx := 0
			for i := len(app.versions.ids) - 1; i >= 0; i -= 1 {
				vid := app.versions.ids[i]
				lbl := str_pool_get(&app.vector_space.str_pool, app.versions.label_str_ids[i])
				if !fuzzy_match_ci(fmt.tprintf("v%d %s", vid, lbl), search_query) { continue }
				row_idx := match_idx
				is_find := len(search_query) > 0 && match_idx == search_sel_idx
				match_idx += 1
				is_cur := (vid == app.versions.active_id)

				trig_lbl := "CHK"
				trig_fg := ui_theme_color(ui, .Text_Muted)
				switch app.versions.triggers[i] {
				case .Manual_Save:
					trig_lbl = "SAVE"
					trig_fg = ui_theme_color(ui, .Diff_Added)
				case .Pre_Fusion_Update:
					trig_lbl = "PRE"
					trig_fg = ui_theme_color(ui, .Diff_Modified)
				case .Manual_Checkpoint:
				}

				row := ui_make_box(ui, fmt.tprintf("###ver_row_%d_%d", panel_id, vid), {.Draw_Background, .Clip})
				row.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.75, 1.0)}
				row.child_layout_axis = .X
				row.padding = {6, 1}
				row.gap = 5
				row.corner_radius = 2.0
				row_hovered := rect_contains(row.rect, ui.input.mouse_pos)
				if is_cur {
					row.bg_color = ui_theme_color(ui, .Selected)
				} else if is_find {
					row.bg_color = pack_rgba8(28, 34, 46, 255)
				} else if row_hovered {
					row.bg_color = pack_rgba8(26, 26, 31, 255)
				} else {
					row.bg_color = ((row_idx & 1) == 1) ? pack_rgba8(19, 19, 23, 255) : pack_rgba8(13, 13, 15, 255)
				}

				if is_cur {
					bar := ui_make_box(ui, fmt.tprintf("###ver_bar_%d_%d", panel_id, vid), {.Floating_X, .Floating_Y, .Draw_Background})
					bar.fixed_pos = {0, 2}
					bar.pref_size = {ui_px(2.0, 1.0), ui_px(max(f32(4), rect_height(row.rect) - 4), 1.0)}
					bar.bg_color = ui_theme_color(ui, .Border_Focused)
				}

				ui_push_parent(ui, row)
				{
					id_box := ui_make_box(ui, fmt.tprintf("v%d###ver_id_%d_%d", vid, panel_id, vid), {.Draw_Text})
					id_box.pref_size = {ui_text_dim(0, 1.0), ui_pct(1.0, 0.0)}
					id_box.text_color = is_cur ? ui_theme_color(ui, .Diff_Added) : ui_theme_color(ui, .Text)

					tr_box := ui_make_box(ui, fmt.tprintf("%s###ver_tr_%d_%d", trig_lbl, panel_id, vid), {.Draw_Text})
					tr_box.pref_size = {ui_text_dim(0, 1.0), ui_pct(1.0, 0.0)}
					tr_box.text_color = trig_fg

					icnt := app.versions.item_counts[i]
					desc := (len(lbl) > 0) ? fmt.tprintf("%s (%d)", lbl, icnt) : fmt.tprintf("%d items", icnt)
					nm_box := ui_make_box(ui, fmt.tprintf("%s###ver_nm_%d_%d", desc, panel_id, vid), {.Draw_Text, .Clip})
					nm_box.pref_size = {ui_fill(), ui_pct(1.0, 0.0)}
					nm_box.text_color = is_cur ? ui_theme_color(ui, .Text) : ui_theme_color(ui, .Text_Muted)

					b_res := ui_mini_icon_button(ui, fmt.tprintf("###ver_rs_%d_%d", panel_id, vid), .Checkout, is_cur ? ui_theme_color(ui, .Diff_Added) : ui_theme_color(ui, .Text_Muted), false)
					if b_res.hovering && !is_cur {
						b_res.box.text_color = ui_theme_color(ui, .Text)
					}
					if b_res.clicked {
						app_push_command(app, Cmd_Restore_Version{version_id = vid})
					}

					b_del := ui_mini_icon_button(ui, fmt.tprintf("###ver_dl_%d_%d", panel_id, vid), .Trash, ui_theme_color(ui, .Text_Muted), true)
					if b_del.clicked {
						app_push_command(app, Cmd_Delete_Version{version_id = vid})
					}
				}
				ui_pop_parent(ui)
			}
			ui_pop_parent(ui)
		}
		ui_pop_parent(ui)
	}
}

// --- Reusable Mini-Icon Helpers (Zoom Rect/Double-Rect & Image-1 Split Docking Icons) ---

ui_emit_mini_rect_icon :: proc(ui: ^UI_State, key: string, pos, size: Vec2, border_col: u32, fill_col: u32 = 0) {
	b := ui_make_box(ui, key, {.Floating_X, .Floating_Y, .Draw_Background, .Draw_Border})
	b.fixed_pos = {math.round(pos.x), math.round(pos.y)}
	b.pref_size = {ui_px(math.round(size.x), 1.0), ui_px(math.round(size.y), 1.0)}
	b.bg_color = fill_col
	b.border_color = border_col
	b.border_px = 1.0
	b.corner_radius = 0
}

// Draws a compact RAD-Debugger-style split/dock icon box (reused by tab drag-docking AND keyboard pane insert)
app_build_dock_icon_site :: proc(
	app: ^App_State,
	key: string,
	pos: Vec2,
	size: Vec2,
	axis_hint: int, // 0 = center tab-group, 1 = vertical split (top/bot), 2 = horizontal split (left/right)
	highlight_half: int, // 0 = full, -1 = min half, +1 = max half
	preview: Rect,
	hint: string = "",
) -> (dropped: bool) {
	ui := &app.ui
	flags := UI_Box_Flags{.Floating_X, .Floating_Y, .Drop_Site, .Draw_Background, .Draw_Border}
	if len(hint) > 0 { flags |= {.Clickable} }
	box := ui_make_box(ui, key, flags)
	box.fixed_pos = {math.round(pos.x), math.round(pos.y)}
	box.pref_size = {ui_px(math.round(size.x), 1.0), ui_px(math.round(size.y), 1.0)}
	box.bg_color = pack_rgba8(14, 14, 16, 232)
	box.border_color = pack_rgba8(64, 64, 72, 255)
	box.border_px = 1.0
	box.corner_radius = 2.0
	if len(hint) > 0 { box.hover_cursor = .Hand }
	sig := ui_signal_from_box(ui, box)

	if sig.hovering {
		box.border_color = ui_theme_color(ui, .Border_Focused)
		box.bg_color = pack_rgba8(32, 32, 38, 245)
		ui.drag_tab.has_preview = true
		ui.drag_tab.preview_rect = preview
		if (len(hint) > 0 && sig.clicked) || (len(hint) == 0 && ui.input.mouse_left_up) {
			dropped = true
		}
	}

	// Draw inner geometric diagram rects matching Image 1 (bold & legible)
	ui_push_parent(ui, box)
	pad := f32(6.0)
	iw := max(f32(8), size.x - pad * 2)
	ih := max(f32(8), size.y - pad * 2)
	hi_col := sig.hovering ? ui_theme_color(ui, .Border_Focused) : pack_rgba8(152, 152, 166, 255)
	lo_col := pack_rgba8(64, 64, 74, 255)
	hi_fill := sig.hovering ? pack_rgba8(245, 245, 252, 68) : pack_rgba8(240, 240, 248, 22)

	if axis_hint == 0 {
		ui_emit_mini_rect_icon(ui, fmt.tprintf("%s_c", key), {pad, pad}, {iw, ih}, hi_col, hi_fill)
	} else if axis_hint == 1 {
		hh := math.floor((ih - 3.0) * 0.5)
		c0 := (highlight_half <= 0) ? hi_col : lo_col
		c1 := (highlight_half >= 0) ? hi_col : lo_col
		f0 := (highlight_half < 0) ? hi_fill : 0
		f1 := (highlight_half > 0) ? hi_fill : 0
		ui_emit_mini_rect_icon(ui, fmt.tprintf("%s_t", key), {pad, pad}, {iw, hh}, c0, f0)
		ui_emit_mini_rect_icon(ui, fmt.tprintf("%s_b", key), {pad, pad + hh + 3.0}, {iw, hh}, c1, f1)
	} else {
		hw := math.floor((iw - 3.0) * 0.5)
		c0 := (highlight_half <= 0) ? hi_col : lo_col
		c1 := (highlight_half >= 0) ? hi_col : lo_col
		f0 := (highlight_half < 0) ? hi_fill : 0
		f1 := (highlight_half > 0) ? hi_fill : 0
		ui_emit_mini_rect_icon(ui, fmt.tprintf("%s_l", key), {pad, pad}, {hw, ih}, c0, f0)
		ui_emit_mini_rect_icon(ui, fmt.tprintf("%s_r", key), {pad + hw + 3.0, pad}, {hw, ih}, c1, f1)
	}

	if len(hint) > 0 {
		hl := ui_make_box(ui, fmt.tprintf("%s###%s_hl", hint, key), {.Floating_X, .Floating_Y, .Draw_Text})
		hl.fixed_pos = {0, 0}
		hl.pref_size = {ui_px(math.round(size.x), 1.0), ui_px(math.round(size.y), 1.0)}
		hl.text_color = sig.hovering ? ui_theme_color(ui, .Border_Focused) : ui_theme_color(ui, .Text)
		hl.text_align_center = true
	}
	ui_pop_parent(ui)
	return dropped
}

// --- Tiled Panel Tree UI (Image-1 Docking, Borderless Tabs, Single/Double Rect Zoom, Ctrl+F Search) ---

app_build_panel_splitters_and_boundaries :: proc(app: ^App_State, root_id, panel_id: u32, content_rect: Rect) {
	pt := &app.panels
	ui := &app.ui
	if !panel_is_valid(pt, panel_id) || panel_is_leaf(pt, panel_id) { return }

	n := &pt.nodes[panel_id]
	panel_rect := (panel_id == root_id) ? content_rect : panel_target_rect(pt, content_rect, root_id, panel_id)
	hit_half := max(f32(4.0), math.round(ui.font_size / 3.0))

	for cid := n.first; cid != PANEL_NULL && pt.nodes[cid].next != PANEL_NULL; cid = pt.nodes[cid].next {
		min_child := cid
		max_child := pt.nodes[cid].next
		r_min := panel_target_rect_child(pt, panel_rect, panel_id, min_child)
		r_max := panel_target_rect_child(pt, panel_rect, panel_id, max_child)

		b_rect: Rect
		if n.split_axis == .X {
			b_rect = Rect{r_min.x1 - hit_half, panel_rect.y0, r_max.x0 + hit_half, panel_rect.y1}
		} else {
			b_rect = Rect{panel_rect.x0, r_min.y1 - hit_half, panel_rect.x1, r_max.y0 + hit_half}
		}

		// Draggable splitter handle
		ui_set_next_cursor(ui, (n.split_axis == .X) ? .Size_WE : .Size_NS)
		sbox := ui_make_box(ui, fmt.tprintf("###split_%d_%d", min_child, max_child), {.Floating_X, .Floating_Y, .Clickable})
		sbox.fixed_pos = {b_rect.x0 - content_rect.x0, b_rect.y0 - content_rect.y0}
		sbox.pref_size = {ui_px(rect_width(b_rect), 1.0), ui_px(rect_height(b_rect), 1.0)}
		sig := ui_signal_from_box(ui, sbox)

		line := ui_make_box(ui, fmt.tprintf("###split_ln_%d_%d", min_child, max_child), {.Floating_X, .Floating_Y, .Draw_Background})
		if n.split_axis == .X {
			lx := math.round((r_min.x1 + r_max.x0) * 0.5) - content_rect.x0
			line.fixed_pos = {lx, panel_rect.y0 - content_rect.y0}
			line.pref_size = {ui_px(1.0, 1.0), ui_px(rect_height(panel_rect), 1.0)}
		} else {
			ly := math.round((r_min.y1 + r_max.y0) * 0.5) - content_rect.y0
			line.fixed_pos = {panel_rect.x0 - content_rect.x0, ly}
			line.pref_size = {ui_px(rect_width(panel_rect), 1.0), ui_px(1.0, 1.0)}
		}
		line.bg_color = (sig.hovering || sig.dragging) ? ui_theme_color(ui, .Border) : pack_rgba8(22, 22, 26, 255)

		if sig.double_clicked {
			comb := pt.nodes[min_child].pct_of_parent + pt.nodes[max_child].pct_of_parent
			app_push_command(app, Cmd_Resize_Split{min_child = min_child, max_child = max_child, min_pct = comb * 0.5, max_pct = comb * 0.5})
		} else if sig.pressed {
			ui.drag_store[0] = pt.nodes[min_child].pct_of_parent
			ui.drag_store[1] = pt.nodes[max_child].pct_of_parent
		} else if sig.dragging {
			total_px := (n.split_axis == .X) ? rect_width(panel_rect) : rect_height(panel_rect)
			if total_px > 100.0 {
				delta_px := (n.split_axis == .X) ? sig.drag_delta.x : sig.drag_delta.y
				comb := ui.drag_store[0] + ui.drag_store[1]
				new_min := max(f32(50.0), ui.drag_store[0] * total_px + delta_px) / total_px
				new_max := comb - new_min
				if new_max * total_px < 50.0 {
					new_max = 50.0 / total_px
					new_min = comb - new_max
				}
				app_push_command(app, Cmd_Resize_Split{min_child = min_child, max_child = max_child, min_pct = new_min, max_pct = new_max})
			}
		}

		// Much larger Image-1 "insert in between panes" boundary drop icons when dragging a tab
		if ui.drag_tab.active {
			ui_push_parent(ui, ui.floating_root)
			bc := rect_center(b_rect)
			if n.split_axis == .X {
				sz := Vec2{36, 68}
				pw := min(f32(220), rect_width(panel_rect) * 0.28)
				pv := Rect{bc.x - pw * 0.5, panel_rect.y0, bc.x + pw * 0.5, panel_rect.y1}
				if app_build_dock_icon_site(app, fmt.tprintf("###bd_%d_%d", min_child, max_child), bc - sz * 0.5, sz, 2, 0, pv) {
					app_push_command(app, Cmd_Dock_Tab_Split{src_panel = ui.drag_tab.src_panel, src_tab = ui.drag_tab.src_tab_idx, dst_panel = min_child, dir = .Right})
					ui.drag_tab.active = false
				}
			} else {
				sz := Vec2{68, 36}
				ph := min(f32(180), rect_height(panel_rect) * 0.28)
				pv := Rect{panel_rect.x0, bc.y - ph * 0.5, panel_rect.x1, bc.y + ph * 0.5}
				if app_build_dock_icon_site(app, fmt.tprintf("###bd_%d_%d", min_child, max_child), bc - sz * 0.5, sz, 1, 0, pv) {
					app_push_command(app, Cmd_Dock_Tab_Split{src_panel = ui.drag_tab.src_panel, src_tab = ui.drag_tab.src_tab_idx, dst_panel = min_child, dir = .Down})
					ui.drag_tab.active = false
				}
			}
			ui_pop_parent(ui)
		}
	}

	for cid := n.first; cid != PANEL_NULL; cid = pt.nodes[cid].next {
		app_build_panel_splitters_and_boundaries(app, root_id, cid, content_rect)
	}
}

app_build_panel_tree_ui :: proc(app: ^App_State, content_box: ^UI_Box) {
	ui := &app.ui
	pt := &app.panels
	content_rect := content_box.rect
	if rect_width(content_rect) < 8 || rect_height(content_rect) < 8 {
		content_rect = Rect{0, ui.titlebar_h, ui.input.viewport_w, ui.input.viewport_h - math.round(ui.font_size * 1.65)}
	}
	ui.content_rect = content_rect

	active_root := (pt.zoom_root != PANEL_NULL && panel_is_valid(pt, pt.zoom_root)) ? pt.zoom_root : pt.root
	overlay_open := app.palette.kind != .None || app.kb_insert.active || app.flat_prompt.active || (app.diff.relink_active && !app.diff.relink_pick_3d)

	ui_push_parent(ui, content_box)
	defer ui_pop_parent(ui)

	// Pass 1: Non-leaf splitter handles + Image-1 between-pane boundary drop sites
	app_build_panel_splitters_and_boundaries(app, active_root, active_root, content_rect)

	// Pass 2: Leaf panels
	leaves := make([dynamic]u32, 0, 16, context.temp_allocator)
	panel_collect_leaves_recursive(pt, active_root, &leaves)

	cw := max(f32(1), rect_width(content_rect))
	ch := max(f32(1), rect_height(content_rect))
	gutter := f32(0)
	tab_bar_h := math.round(ui.font_size * 1.9)
	search_bar_h := math.round(ui.font_size * 1.85)

	for pid in leaves {
		n := &pt.nodes[pid]
		target_px := panel_target_rect(pt, content_rect, active_root, pid)

		tx0 := (target_px.x0 - content_rect.x0) / cw
		ty0 := (target_px.y0 - content_rect.y0) / ch
		tx1 := (target_px.x1 - content_rect.x0) / cw
		ty1 := (target_px.y1 - content_rect.y0) / ch

		ax0 := ui_anim(ui, fmt.tprintf("p_%d_x0", pid), tx0, tx0, 22.0)
		ay0 := ui_anim(ui, fmt.tprintf("p_%d_y0", pid), ty0, ty0, 22.0)
		ax1 := ui_anim(ui, fmt.tprintf("p_%d_x1", pid), tx1, tx1, 22.0)
		ay1 := ui_anim(ui, fmt.tprintf("p_%d_y1", pid), ty1, ty1, 22.0)

		panel_rect := rect_round(rect_pad(Rect{
			content_rect.x0 + ax0 * cw,
			content_rect.y0 + ay0 * ch,
			content_rect.x0 + ax1 * cw,
			content_rect.y0 + ay1 * ch,
		}, -gutter))

		if rect_width(panel_rect) < 24 || rect_height(panel_rect) < 24 { continue }

		is_focused := !overlay_open && pt.focused == pid
		if !overlay_open && (ui.input.mouse_left_dn || ui.input.mouse_right_dn || ui.input.mouse_middle_dn) &&
			rect_contains(panel_rect, ui.input.mouse_pos) && pt.focused != pid {
			app_push_command(app, Cmd_Focus_Panel{panel_id = pid})
		}

		active_kind := (n.tab_count > 0 && n.selected_tab >= 0 && n.selected_tab < n.tab_count) ? n.tabs[n.selected_tab].kind : View_Kind.Design_Space
		is_viewport_view := (active_kind == .Design_Space || active_kind == .Vector_Space)

		pbox_flags := UI_Box_Flags{.Floating_X, .Floating_Y, .Clip}
		pbox := ui_make_box(ui, fmt.tprintf("###panel_leaf_%d", pid), pbox_flags)
		pbox.fixed_pos = {panel_rect.x0 - content_rect.x0, panel_rect.y0 - content_rect.y0}
		pbox.pref_size = {ui_px(rect_width(panel_rect), 1.0), ui_px(rect_height(panel_rect), 1.0)}
		pbox.padding = {0, 0}
		pbox.child_layout_axis = .Y
		pbox.border_px = 0.0

		extra_top := n.search_open ? search_bar_h : 0
		view_rect := Rect{
			panel_rect.x0,
			(n.tab_side == .Top) ? (panel_rect.y0 + tab_bar_h + extra_top) : (panel_rect.y0 + extra_top),
			panel_rect.x1,
			(n.tab_side == .Top) ? panel_rect.y1 : (panel_rect.y1 - tab_bar_h),
		}

		build_tab_bar :: proc(app: ^App_State, pid: u32, n: ^Panel_Node, tab_bar_h: f32, is_focused: bool, is_viewport: bool) {
			_ = is_viewport
			ui := &app.ui
			// Strictly borderless tab bar: no background fill, no container border
			tbar := ui_make_box(ui, fmt.tprintf("###tbar_%d", pid), {.Clip})
			tbar.pref_size = {ui_pct(1.0, 0.0), ui_px(tab_bar_h, 1.0)}
			tbar.child_layout_axis = .X
			tbar.padding = {math.round(ui.font_size * 0.45), math.round(ui.font_size * 0.15)}
			tbar.gap = math.round(ui.font_size * 0.65)

			ui_push_parent(ui, tbar)
			can_close := n.tab_count > 1 || panel_leaf_count(&app.panels) > 1
			active_tab_btn: ^UI_Box = nil
			for ti in 0 ..< n.tab_count {
				tab := n.tabs[ti]
				is_sel := ti == n.selected_tab
				title := view_kind_title(tab.kind)
				if tab.kind == .Diff_Inspector && app.diff.active && app.diff.unresolved_count > 0 {
					title = fmt.tprintf("%s (%d)", title, app.diff.unresolved_count)
				}

				// Zero visual containers for tabs; combined inline tab name + close cross
				tab_lbl := can_close ? fmt.tprintf("%s  x###tab_%d_%d", title, pid, tab.view_id) : fmt.tprintf("%s###tab_%d_%d", title, pid, tab.view_id)
				tbtn := ui_make_box(ui, tab_lbl, {.Clickable, .Drop_Site, .Draw_Text})
				tbtn.padding = {math.round(ui.font_size * 0.2), math.round(ui.font_size * 0.15)}
				tbtn.pref_size = {ui_text_dim(0, 1.0), ui_pct(1.0, 0.0)}
				tbtn.text_color = is_sel ? (is_focused ? ui_theme_color(ui, .Text_Accent) : ui_theme_color(ui, .Text)) : ui_theme_color(ui, .Text_Muted)
				if tab.kind == .Diff_Inspector && app.diff.active && app.diff.unresolved_count > 0 && !is_sel {
					tbtn.text_color = ui_theme_color(ui, .Diff_Modified)
				}
				tbtn.hover_cursor = .Hand

				tsig := ui_signal_from_box(ui, tbtn)
				if tsig.hovering && !is_sel {
					tbtn.text_color = ui_theme_color(ui, .Text)
				}
				if is_sel {
					active_tab_btn = tbtn
				}

				if tsig.clicked {
					// Check if click landed on the trailing inline 'x' region
					x_zone := ui.font_size * 1.15
					if can_close && ui.input.mouse_pos.x >= tbtn.rect.x1 - x_zone {
						app_push_command(app, Cmd_Close_Tab{panel_id = pid, tab_idx = ti})
					} else {
						app_push_command(app, Cmd_Select_Tab{panel_id = pid, tab_idx = ti})
					}
				} else if tsig.middle_clicked && can_close {
					app_push_command(app, Cmd_Close_Tab{panel_id = pid, tab_idx = ti})
				} else if tsig.dragging && (math.abs(tsig.drag_delta.x) > 8 || math.abs(tsig.drag_delta.y) > 8) && !ui.drag_tab.active {
					ui.drag_tab = UI_Drag_Tab_State{
						active      = true,
						src_panel   = pid,
						src_tab_idx = ti,
						view_id     = tab.view_id,
						kind        = tab.kind,
						start_pos   = ui.input.mouse_pos,
					}
				}

				if ui.drag_tab.active && tsig.hovering {
					no_op := ui.drag_tab.src_panel == pid && ui.drag_tab.src_tab_idx == ti
					if !no_op {
						ui.drag_tab.has_preview = true
						ui.drag_tab.preview_rect = tbtn.rect
						if ui.input.mouse_left_up {
							app_push_command(app, Cmd_Move_Tab{src_panel = ui.drag_tab.src_panel, src_tab = ui.drag_tab.src_tab_idx, dst_panel = pid, dst_idx = ti})
							ui.drag_tab.active = false
						}
					}
				}
			}

			// Smoothly sliding active tab underline (no visual box around tabs!)
			if active_tab_btn != nil && rect_width(tbar.rect) > 1 {
				tx := active_tab_btn.rect.x0 - tbar.rect.x0
				tw := max(f32(1), rect_width(active_tab_btn.rect))
				ul_x := ui_anim(ui, fmt.tprintf("tul_x_%d", pid), tx, tx, 24.0)
				ul_w := ui_anim(ui, fmt.tprintf("tul_w_%d", pid), tw, tw, 24.0)
				ul := ui_make_box(ui, fmt.tprintf("###tab_ul_%d", pid), {.Floating_X, .Floating_Y, .Draw_Background})
				ul.fixed_pos = {math.round(ul_x), tab_bar_h - 2.0}
				ul.pref_size = {ui_px(math.round(ul_w), 1.0), ui_px(1.5, 1.0)}
				ul.bg_color = is_focused ? ui_theme_color(ui, .Border_Focused) : ui_theme_color(ui, .Text_Muted)
			}

			// Borderless '+' button directly after the last tab -> opens unified Palette in Add_Tab mode
			plus := ui_make_box(ui, fmt.tprintf("+###tadd_%d", pid), {.Clickable, .Draw_Text})
			plus.pref_size = {ui_em(ui, 1.35, 1.0), ui_pct(1.0, 0.0)}
			plus.text_color = ui_theme_color(ui, .Text_Muted)
			plus.text_align_center = true
			plus.hover_cursor = .Hand
			psig := ui_signal_from_box(ui, plus)
			if psig.hovering { plus.text_color = ui_theme_color(ui, .Text) }
			if psig.clicked {
				app_push_command(app, Cmd_Open_Palette{kind = .Add_Tab, target_panel = pid})
			}

			// Spacer (also acts as tab-bar append drop zone)
			sp := ui_spacer(ui)
			sp.flags |= {.Drop_Site}
			if ui.drag_tab.active && rect_contains(sp.rect, ui.input.mouse_pos) && ui.drag_tab.src_panel != pid {
				ui.drag_tab.has_preview = true
				ui.drag_tab.preview_rect = tbar.rect
				if ui.input.mouse_left_up {
					app_push_command(app, Cmd_Move_Tab{src_panel = ui.drag_tab.src_panel, src_tab = ui.drag_tab.src_tab_idx, dst_panel = pid, dst_idx = n.tab_count})
					ui.drag_tab.active = false
				}
			}

			// Borderless Zoom button: small single rectangle (or double overlapping rectangle when zoomed)
			zbtn := ui_make_box(ui, fmt.tprintf("###tzoom_%d", pid), {.Clickable})
			zbtn.pref_size = {ui_em(ui, 1.6, 1.0), ui_pct(1.0, 0.0)}
			zbtn.hover_cursor = .Hand
			zsig := ui_signal_from_box(ui, zbtn)
			is_zoomed := app.panels.zoom_root == pid
			zcol := (is_zoomed || zsig.hovering) ? ui_theme_color(ui, .Text) : ui_theme_color(ui, .Text_Muted)
			zcut := ui_theme_color(ui, .Root)

			ui_push_parent(ui, zbtn)
			rw := math.round(ui.font_size * 0.65)
			rh := math.round(ui.font_size * 0.52)
			cx := math.round((rect_width(zbtn.rect) - rw) * 0.5)
			cy := math.round((rect_height(zbtn.rect) - rh) * 0.5)
			if is_zoomed {
				ui_emit_mini_rect_icon(ui, fmt.tprintf("###zr1_%d", pid), {cx + 2, cy - 2}, {rw, rh}, zcol)
				ui_emit_mini_rect_icon(ui, fmt.tprintf("###zr2_%d", pid), {cx - 2, cy + 2}, {rw, rh}, zcol, zcut)
			} else {
				ui_emit_mini_rect_icon(ui, fmt.tprintf("###zr0_%d", pid), {cx, cy}, {rw, rh}, zcol)
			}
			ui_pop_parent(ui)

			if zsig.clicked {
				app_push_command(app, Cmd_Toggle_Zoom_Panel{panel_id = pid})
			}

			ui_pop_parent(ui)
		}

		ui_push_parent(ui, pbox)
		if n.tab_side == .Top {
			build_tab_bar(app, pid, n, tab_bar_h, is_focused, is_viewport_view)
		}

		// Per-pane Ctrl+F search bar (reuses unified ui_text_input_box widget)
		if n.search_open {
			sq := ui_text_input_str(&n.search_input)
			vk := (n.tab_count > 0) ? n.tabs[n.selected_tab].kind : View_Kind.Design_Space
			mcnt := app_pane_search_match_count(app, vk, sq)
			if mcnt > 0 && n.search_sel_idx >= mcnt { n.search_sel_idx = 0 }
			placeholder := fmt.tprintf("Find in %s... (Up/Down to step, Esc to close)", view_kind_title(vk))
			suffix := (len(sq) > 0) ? fmt.tprintf("[%d/%d]", (mcnt > 0 ? n.search_sel_idx + 1 : 0), mcnt) : ""
			_ = ui_text_input_box(ui, fmt.tprintf("psearch_%d", pid), &n.search_input, "Find: ", placeholder, suffix, is_focused, ui_px(search_bar_h, 1.0), 0.0)
		}

		vbody := ui_make_box(ui, fmt.tprintf("###vbody_%d", pid), {.Clip})
		vbody.pref_size = {ui_pct(1.0, 0.0), ui_fill()}
		vbody.child_layout_axis = .Y
		ui_push_parent(ui, vbody)
		if n.tab_count > 0 && n.selected_tab >= 0 && n.selected_tab < n.tab_count {
			sq := n.search_open ? ui_text_input_str(&n.search_input) : ""
			app_build_view_contents(app, n.tabs[n.selected_tab].kind, pid, view_rect, sq, n.search_sel_idx)
		}
		ui_pop_parent(ui)

		if n.tab_side == .Bottom {
			build_tab_bar(app, pid, n, tab_bar_h, is_focused, is_viewport_view)
		}
		ui_pop_parent(ui)

		// Image 1: Much bigger in-pane docking cluster (ONLY appears when cursor is inside this pane!)
		if ui.drag_tab.active && rect_contains(panel_rect, ui.input.mouse_pos) {
			same_single := (pid == ui.drag_tab.src_panel && n.tab_count <= 1)
			if !same_single {
				ui_push_parent(ui, ui.floating_root)
				pc := rect_center(panel_rect)
				sz := Vec2{56, 56}
				gap := f32(6.0)
				cx := (panel_rect.x0 + panel_rect.x1) * 0.5
				cy := (panel_rect.y0 + panel_rect.y1) * 0.5

				if app_build_dock_icon_site(app, fmt.tprintf("###in_u_%d", pid), {pc.x - sz.x * 0.5, pc.y - sz.y * 1.5 - gap}, sz, 1, -1, {panel_rect.x0, panel_rect.y0, panel_rect.x1, cy}) {
					app_push_command(app, Cmd_Dock_Tab_Split{src_panel = ui.drag_tab.src_panel, src_tab = ui.drag_tab.src_tab_idx, dst_panel = pid, dir = .Up})
					ui.drag_tab.active = false
				}
				if pid != ui.drag_tab.src_panel {
					if app_build_dock_icon_site(app, fmt.tprintf("###in_c_%d", pid), {pc.x - sz.x * 0.5, pc.y - sz.y * 0.5}, sz, 0, 0, panel_rect) {
						app_push_command(app, Cmd_Move_Tab{src_panel = ui.drag_tab.src_panel, src_tab = ui.drag_tab.src_tab_idx, dst_panel = pid, dst_idx = n.tab_count})
						ui.drag_tab.active = false
					}
				}
				if app_build_dock_icon_site(app, fmt.tprintf("###in_d_%d", pid), {pc.x - sz.x * 0.5, pc.y + sz.y * 0.5 + gap}, sz, 1, +1, {panel_rect.x0, cy, panel_rect.x1, panel_rect.y1}) {
					app_push_command(app, Cmd_Dock_Tab_Split{src_panel = ui.drag_tab.src_panel, src_tab = ui.drag_tab.src_tab_idx, dst_panel = pid, dir = .Down})
					ui.drag_tab.active = false
				}
				if app_build_dock_icon_site(app, fmt.tprintf("###in_l_%d", pid), {pc.x - sz.x * 1.5 - gap, pc.y - sz.y * 0.5}, sz, 2, -1, {panel_rect.x0, panel_rect.y0, cx, panel_rect.y1}) {
					app_push_command(app, Cmd_Dock_Tab_Split{src_panel = ui.drag_tab.src_panel, src_tab = ui.drag_tab.src_tab_idx, dst_panel = pid, dir = .Left})
					ui.drag_tab.active = false
				}
				if app_build_dock_icon_site(app, fmt.tprintf("###in_r_%d", pid), {pc.x + sz.x * 0.5 + gap, pc.y - sz.y * 0.5}, sz, 2, +1, {cx, panel_rect.y0, panel_rect.x1, panel_rect.y1}) {
					app_push_command(app, Cmd_Dock_Tab_Split{src_panel = ui.drag_tab.src_panel, src_tab = ui.drag_tab.src_tab_idx, dst_panel = pid, dir = .Right})
					ui.drag_tab.active = false
				}
				ui_pop_parent(ui)
			}
		}

		// Keyboard pane insertion mode overlay (reuses Image-1 docking icon sites with h/j/k/l hints!)
		if app.kb_insert.active && pid == app.kb_insert.target_panel {
			ui_push_parent(ui, ui.floating_root)
			pc := rect_center(panel_rect)
			sz := Vec2{56, 56}
			gap := f32(6.0)
			cx := (panel_rect.x0 + panel_rect.x1) * 0.5
			cy := (panel_rect.y0 + panel_rect.y1) * 0.5
			vk := app.kb_insert.view_kind

			if app_build_dock_icon_site(app, fmt.tprintf("###kbi_u_%d", pid), {pc.x - sz.x * 0.5, pc.y - sz.y * 1.5 - gap}, sz, 1, -1, {panel_rect.x0, panel_rect.y0, panel_rect.x1, cy}, "k") {
				app_push_command(app, Cmd_Split_Panel{panel_id = pid, dir = .Up, view_kind = vk})
				app.kb_insert.active = false
			}
			if app_build_dock_icon_site(app, fmt.tprintf("###kbi_c_%d", pid), {pc.x - sz.x * 0.5, pc.y - sz.y * 0.5}, sz, 0, 0, panel_rect, "Tab") {
				app_push_command(app, Cmd_Open_View{panel_id = pid, view_kind = vk})
				app.kb_insert.active = false
			}
			if app_build_dock_icon_site(app, fmt.tprintf("###kbi_d_%d", pid), {pc.x - sz.x * 0.5, pc.y + sz.y * 0.5 + gap}, sz, 1, +1, {panel_rect.x0, cy, panel_rect.x1, panel_rect.y1}, "j") {
				app_push_command(app, Cmd_Split_Panel{panel_id = pid, dir = .Down, view_kind = vk})
				app.kb_insert.active = false
			}
			if app_build_dock_icon_site(app, fmt.tprintf("###kbi_l_%d", pid), {pc.x - sz.x * 1.5 - gap, pc.y - sz.y * 0.5}, sz, 2, -1, {panel_rect.x0, panel_rect.y0, cx, panel_rect.y1}, "h") {
				app_push_command(app, Cmd_Split_Panel{panel_id = pid, dir = .Left, view_kind = vk})
				app.kb_insert.active = false
			}
			if app_build_dock_icon_site(app, fmt.tprintf("###kbi_r_%d", pid), {pc.x + sz.x * 0.5 + gap, pc.y - sz.y * 0.5}, sz, 2, +1, {cx, panel_rect.y0, panel_rect.x1, panel_rect.y1}, "l") {
				app_push_command(app, Cmd_Split_Panel{panel_id = pid, dir = .Right, view_kind = vk})
				app.kb_insert.active = false
			}
			ui_pop_parent(ui)
		}
	}

	// Outer root boundary split sites when dragging a tab
	if ui.drag_tab.active {
		ui_push_parent(ui, ui.floating_root)
		rc := rect_center(content_rect)
		ew := min(f32(240), cw * 0.25)
		eh := min(f32(180), ch * 0.25)
		if app_build_dock_icon_site(app, "###root_e_l", {content_rect.x0 + 8, rc.y - 34}, {36, 68}, 2, -1, {content_rect.x0, content_rect.y0, content_rect.x0 + ew, content_rect.y1}) {
			app_push_command(app, Cmd_Dock_Tab_Split{src_panel = ui.drag_tab.src_panel, src_tab = ui.drag_tab.src_tab_idx, dst_panel = active_root, dir = .Left})
			ui.drag_tab.active = false
		}
		if app_build_dock_icon_site(app, "###root_e_r", {content_rect.x1 - 44, rc.y - 34}, {36, 68}, 2, +1, {content_rect.x1 - ew, content_rect.y0, content_rect.x1, content_rect.y1}) {
			app_push_command(app, Cmd_Dock_Tab_Split{src_panel = ui.drag_tab.src_panel, src_tab = ui.drag_tab.src_tab_idx, dst_panel = active_root, dir = .Right})
			ui.drag_tab.active = false
		}
		if app_build_dock_icon_site(app, "###root_e_u", {rc.x - 34, content_rect.y0 + 8}, {68, 36}, 1, -1, {content_rect.x0, content_rect.y0, content_rect.x1, content_rect.y0 + eh}) {
			app_push_command(app, Cmd_Dock_Tab_Split{src_panel = ui.drag_tab.src_panel, src_tab = ui.drag_tab.src_tab_idx, dst_panel = active_root, dir = .Up})
			ui.drag_tab.active = false
		}
		if app_build_dock_icon_site(app, "###root_e_d", {rc.x - 34, content_rect.y1 - 44}, {68, 36}, 1, +1, {content_rect.x0, content_rect.y1 - eh, content_rect.x1, content_rect.y1}) {
			app_push_command(app, Cmd_Dock_Tab_Split{src_panel = ui.drag_tab.src_panel, src_tab = ui.drag_tab.src_tab_idx, dst_panel = active_root, dir = .Down})
			ui.drag_tab.active = false
		}
		ui_pop_parent(ui)
	}

	// Image 1: Live Drop Preview Highlight (shared by tab drag AND keyboard pane insertion hover)
	if (ui.drag_tab.active || app.kb_insert.active) && ui.drag_tab.has_preview {
		ui_push_parent(ui, ui.floating_root)
		pr := ui.drag_tab.preview_rect
		pv := ui_make_box(ui, "###drop_preview", {.Floating_X, .Floating_Y, .Draw_Background, .Draw_Border})
		pv.fixed_pos = {pr.x0, pr.y0}
		pv.pref_size = {ui_px(rect_width(pr), 1.0), ui_px(rect_height(pr), 1.0)}
		pv.bg_color = pack_rgba8(255, 255, 255, 24)
		pv.border_color = ui_theme_color(ui, .Border_Focused)
		pv.border_px = 1.5
		ui_pop_parent(ui)
	}

	// Image 1: Floating Preview Card while dragging a tab
	if ui.drag_tab.active {
		ui_push_parent(ui, ui.floating_root)

		// Floating mini-pane preview following cursor (Image 1)
		fw := f32(210)
		fh := f32(130)
		fp := ui_make_box(ui, "###drag_preview_card", {
			.Floating_X, .Floating_Y, .Draw_Background, .Draw_Border, .Draw_Drop_Shadow, .Clip,
		})
		fp.fixed_pos = {math.round(ui.input.mouse_pos.x + 14), math.round(ui.input.mouse_pos.y + 12)}
		fp.pref_size = {ui_px(fw, 1.0), ui_px(fh, 1.0)}
		fp.child_layout_axis = .Y
		fp.bg_color = pack_rgba8(14, 14, 16, 228)
		fp.border_color = pack_rgba8(160, 160, 172, 230)
		fp.border_px = 1.0
		fp.corner_radius = 2.0
		ui_push_parent(ui, fp)
		{
			hdr := ui_make_box(ui, fmt.tprintf("%s###drag_prev_hdr", view_kind_title(ui.drag_tab.kind)), {.Draw_Background, .Draw_Border, .Draw_Text})
			hdr.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.5, 1.0)}
			hdr.padding = {6, 2}
			hdr.bg_color = ui_theme_color(ui, .Toolbar)
			hdr.border_color = ui_theme_color(ui, .Border)
			hdr.border_px = 1.0
			hdr.text_color = ui_theme_color(ui, .Text)
		}
		ui_pop_parent(ui)
		ui_pop_parent(ui)

		if ui.input.mouse_left_up {
			ui.drag_tab.active = false
		}
	}
}

// --- Shared Fusion-Style Box-Select Overlay + Unified Reusable Palette (Image 2) ---

app_build_floating_overlays :: proc(app: ^App_State) {
	ui := &app.ui

	// Shared Fusion-style box-select rectangle (Left->Right = solid covered; Right->Left = crossing)
	if ui.box_select.active {
		r := rect_round(rect_from_points(ui.box_select.start_pos, ui.box_select.end_pos))
		crossing := ui.box_select.end_pos.x < ui.box_select.start_pos.x
		ui_push_parent(ui, ui.floating_root)
		bx := ui_make_box(ui, "###box_sel_rect", {.Floating_X, .Floating_Y, .Draw_Background, .Draw_Border})
		bx.fixed_pos = {r.x0, r.y0}
		bx.pref_size = {ui_px(rect_width(r), 1.0), ui_px(rect_height(r), 1.0)}
		bx.bg_color = crossing ? pack_rgba8(244, 184, 64, 24) : pack_rgba8(255, 255, 255, 22)
		bx.border_color = crossing ? ui_theme_color(ui, .Diff_Modified) : ui_theme_color(ui, .Border_Focused)
		bx.border_px = 1.0
		bx.corner_radius = 0
		ui_pop_parent(ui)
	}

	// Floating Cancel / Complete buttons in upper-right corner of Design Space
	if app.flat_face_select_active && ui.has_design_rect {
		dr := ui.design_rect
		ui_push_parent(ui, ui.floating_root)
		hud := ui_make_box(ui, "###ds_flat_face_hud", {.Floating_X, .Floating_Y, .Draw_Background, .Draw_Border, .Draw_Drop_Shadow})
		prev_w := rect_width(hud.rect)
		if prev_w < 10 { prev_w = 240 }
		hx := clamp(math.round(dr.x1 - prev_w - 10), dr.x0 + 8, max(dr.x0 + 8, dr.x1 - prev_w - 8))
		hud.fixed_pos = {hx, math.round(dr.y0 + 10)}
		hud.pref_size = {ui_children_sum(1.0), ui_children_sum(1.0)}
		hud.child_layout_axis = .X
		hud.padding = {4, 4}
		hud.gap = 6
		hud.bg_color = ui_theme_color(ui, .Floating)
		hud.border_color = ui_theme_color(ui, .Selection_Outline)
		hud.border_px = 1.0
		hud.corner_radius = 2.0
		ui_push_parent(ui, hud)
		if ui_button(ui, "Cancel (Esc)###ds_cancel_flat_face", 0, false).clicked {
			app_push_command(app, Cmd_Stop_Flat_Face_Select{cancel = true})
		}
		if ui_button(ui, "Complete (Enter)###ds_complete_flat_face", 0, true).clicked {
			app_push_command(app, Cmd_Stop_Flat_Face_Select{cancel = false})
		}
		ui_pop_parent(ui)
		ui_pop_parent(ui)
	}

	// Non-lay-flattable confirmation prompt modal
	if app.flat_prompt.active {
		ui_push_parent(ui, ui.floating_root)
		mw := min(ui.input.viewport_w - 48, math.round(ui.font_size * 34.0))
		mx := math.round((ui.input.viewport_w - mw) * 0.5)
		my := math.round(ui.titlebar_h + ui.font_size * 2.5)
		mdl := ui_make_box(ui, "###flat_prompt_modal", {
			.Floating_X, .Floating_Y, .Draw_Background, .Draw_Border, .Draw_Drop_Shadow, .Clip,
		})
		mdl.fixed_pos = {mx, my}
		mdl.pref_size = {ui_px(mw, 1.0), ui_children_sum(1.0)}
		mdl.child_layout_axis = .Y
		mdl.padding = {12, 10}
		mdl.gap = 8
		mdl.bg_color = ui_theme_color(ui, .Floating)
		mdl.border_color = ui_theme_color(ui, .Diff_Modified)
		mdl.border_px = 1.0
		mdl.corner_radius = 2.0

		ui_push_parent(ui, mdl)
		hdr := ui_label(ui, fmt.tprintf("Non-Lay-Flattable Parts Marked (%d)###fp_hdr", app.flat_prompt.invalid_count), false, 1.45)
		hdr.text_color = ui_theme_color(ui, .Diff_Modified)
		_ = ui_label(ui, fmt.tprintf("%d non-planar/beveled component(s) cannot be laid flat (highlighted in Outliner & 3D).###fp_msg", app.flat_prompt.invalid_count), true, 1.3)

		btn_row := ui_make_box(ui, "###fp_btns", {})
		btn_row.pref_size = {ui_pct(1.0, 0.0), ui_children_sum(1.0)}
		btn_row.child_layout_axis = .X
		btn_row.gap = 8
		ui_push_parent(ui, btn_row)
		ui_spacer(ui)
		if ui_button(ui, "Cancel (Esc)###fp_cancel").clicked {
			app_push_command(app, Cmd_Dismiss_Flat_Prompt{})
		}
		if app.flat_prompt.valid_count > 0 {
			if ui_button(ui, fmt.tprintf("Proceed with %d Valid (Enter)###fp_ok", app.flat_prompt.valid_count), 0, true).clicked {
				app_push_command(app, Cmd_Send_Flat{skip_non_flat = true})
			}
		}
		ui_pop_parent(ui)
		ui_pop_parent(ui)
		ui_pop_parent(ui)
	}

	// Pick-in-3D banner or Re-link Candidate Picker modal
	if app.diff.relink_active && app.diff.relink_change_idx >= 0 && app.diff.relink_change_idx < len(app.diff.changes) {
		rch := app.diff.changes[app.diff.relink_change_idx]
		snap := app_get_snapshot(app)
		if app.diff.relink_pick_3d {
			ui_push_parent(ui, ui.floating_root)
			bw := min(ui.input.viewport_w - 48, math.round(ui.font_size * 34.0))
			bx := math.round((ui.input.viewport_w - bw) * 0.5)
			by := math.round(ui.titlebar_h + ui.font_size * 3.0)
			bn := ui_make_box(ui, "###relink_3d_banner", {
				.Floating_X, .Floating_Y, .Draw_Background, .Draw_Border, .Draw_Drop_Shadow,
			})
			bn.fixed_pos = {bx, by}
			bn.pref_size = {ui_px(bw, 1.0), ui_children_sum(1.0)}
			bn.child_layout_axis = .X
			bn.padding = {10, 6}
			bn.gap = 8
			bn.bg_color = ui_theme_color(ui, .Floating)
			bn.border_color = ui_theme_color(ui, .Selection_Outline)
			bn.border_px = 1.0
			bn.corner_radius = 2.0
			ui_push_parent(ui, bn)
			_ = ui_label(ui, fmt.tprintf("Click a part in 3D to re-link '%s'###r3d_msg", rch.name), false, 1.35)
			ui_spacer(ui)
			if ui_button(ui, "Cancel (Esc)###r3d_can").clicked {
				app_push_command(app, Cmd_Cancel_Relink_Picker{})
			}
			ui_pop_parent(ui)
			ui_pop_parent(ui)
		} else if snap != nil {
			ui_push_parent(ui, ui.floating_root)
			mw := min(ui.input.viewport_w - 48, math.round(ui.font_size * 38.0))
			mx := math.round((ui.input.viewport_w - mw) * 0.5)
			my := math.round(ui.titlebar_h + ui.font_size * 3.2)

			mdl := ui_make_box(ui, "###relink_modal", {
				.Floating_X, .Floating_Y, .Draw_Background, .Draw_Border, .Draw_Drop_Shadow, .Clip,
			})
			mdl.fixed_pos = {mx, my}
			mdl.pref_size = {ui_px(mw, 1.0), ui_children_sum(1.0)}
			mdl.child_layout_axis = .Y
			mdl.padding = {10, 8}
			mdl.gap = 5
			mdl.bg_color = ui_theme_color(ui, .Floating)
			mdl.border_color = ui_theme_color(ui, .Border_Focused)
			mdl.border_px = 1.0
			mdl.corner_radius = 2.0

			ui_push_parent(ui, mdl)
			hdr := ui_make_box(ui, "###rl_hdr_row", {})
			hdr.pref_size = {ui_pct(1.0, 0.0), ui_children_sum(1.0)}
			hdr.child_layout_axis = .X
			hdr.gap = 6
			ui_push_parent(ui, hdr)
			_ = ui_label(ui, fmt.tprintf("Re-link Missing Part '%s'###rl_hdr", rch.name), false, 1.4)
			ui_spacer(ui)
			if ui_button(ui, "Pick in 3D###rl_pick3d", 0, true).clicked {
				app_push_command(app, Cmd_Begin_Relink_Picker{change_idx = app.diff.relink_change_idx, pick_3d = true})
			}
			if ui_button(ui, "Cancel###rl_can").clicked {
				app_push_command(app, Cmd_Cancel_Relink_Picker{})
			}
			ui_pop_parent(ui)

			Relink_Cand :: struct {
				comp_idx: u32,
				body_id:  u32,
				name:     string,
				is_added: bool,
				w, h, t:  f64,
				score:    f64,
			}
			cands := make([dynamic]Relink_Cand, 0, 16, context.temp_allocator)
			ref_w := math.abs(rch.delta_w_mm)
			ref_h := math.abs(rch.delta_h_mm)
			model := &snap.model
			if len(model.components) > 0 {
				for ci in 0 ..< len(model.components) {
					if ci < len(snap.comp_analysis) && !snap.comp_analysis[ci].lay_flattable { continue }
					dbi := brep_component_first_display_body(model, ci)
					if dbi < 0 { continue }
					p_bi := brep_component_primary_body(model, ci)
					csig := (p_bi >= 0) ? brep_body_extract_invariants(model, p_bi, context.temp_allocator) : Body_Invariant_Sig{}
					cw, ch_d, ct_d := f64(0), f64(0), f64(0)
					if p_bi >= 0 { cw, ch_d, ct_d = brep_component_local_dims(snap, ci, p_bi, csig) }
					is_add := false
					for dch in app.diff.changes {
						if dch.conflict == .Added_Part && dch.resolution == .Pending && dch.curr_comp_idx == u32(ci) {
							is_add = true
							break
						}
					}
					dim_diff := min(math.abs(cw - ref_w) + math.abs(ch_d - ref_h), math.abs(cw - ref_h) + math.abs(ch_d - ref_w))
					sc := (is_add ? 0.0 : 1000.0) + dim_diff
					append(&cands, Relink_Cand{u32(ci), u32(dbi), brep_component_name(model, ci), is_add, cw, ch_d, ct_d, sc})
				}
			} else {
				for bi in 0 ..< len(model.bodies) {
					if brep_body_is_flat_only(model, u32(bi)) { continue }
					if _, ok_f := brep_best_planar_face_for_body(model, u32(bi)); !ok_f { continue }
					bsig := brep_body_extract_invariants(model, bi, context.temp_allocator)
					cw, ch_d, ct_d := brep_body_local_dims(model, bi, bsig)
					is_add := false
					for dch in app.diff.changes {
						if dch.conflict == .Added_Part && dch.resolution == .Pending && dch.curr_body_id == u32(bi) {
							is_add = true
							break
						}
					}
					dim_diff := min(math.abs(cw - ref_w) + math.abs(ch_d - ref_h), math.abs(cw - ref_h) + math.abs(ch_d - ref_w))
					sc := (is_add ? 0.0 : 1000.0) + dim_diff
					append(&cands, Relink_Cand{max(u32), u32(bi), brep_body_name(model, bi), is_add, cw, ch_d, ct_d, sc})
				}
			}
			slice.sort_by(cands[:], proc(a, b: Relink_Cand) -> bool { return a.score < b.score })

			app.diff.relink_hover_comp = max(u32)
			app.diff.relink_hover_body = max(u32)
			limit_c := min(len(cands), 10)
			if limit_c == 0 {
				_ = ui_label(ui, "No lay-flattable candidate parts available###rl_none", true, 1.3)
			}
			for ci_c in 0 ..< limit_c {
				cand := cands[ci_c]
				tag := cand.is_added ? " [New]" : ""
				txt := fmt.tprintf("%s%s   %.1f x %.1f x %.1f mm###rl_c_%d", cand.name, tag, cand.w, cand.h, cand.t, ci_c)
				bg := u32(0)
				sig := ui_list_item(ui, txt, false, bg)
				if cand.is_added { sig.box.text_color = ui_theme_color(ui, .Diff_Added) }
				if sig.hovering {
					app.diff.relink_hover_comp = cand.comp_idx
					app.diff.relink_hover_body = cand.body_id
				}
				if sig.clicked {
					app_push_command(app, Cmd_Resolve_Diff_Relink{
						change_idx      = app.diff.relink_change_idx,
						target_comp_idx = cand.comp_idx,
						target_body_id  = cand.body_id,
					})
				}
			}
			ui_pop_parent(ui)
			ui_pop_parent(ui)
		}
	}

	// Unified Reusable Palette Widget (Image 2: Command Palette, Add Tab Palette, etc.)
	if app.palette.kind == .None { return }

	ui_push_parent(ui, ui.floating_root)
	pal_w := min(ui.input.viewport_w - 48, math.round(ui.font_size * 40.0))
	pal_x := math.round((ui.input.viewport_w - pal_w) * 0.5)
	pal_y := math.round(ui.titlebar_h + ui.font_size * 1.5)

	pal := ui_make_box(ui, "###unified_palette", {
		.Floating_X, .Floating_Y, .Draw_Background, .Draw_Border, .Draw_Drop_Shadow, .Clip,
	})
	pal.fixed_pos = {pal_x, pal_y}
	pal.pref_size = {ui_px(pal_w, 1.0), ui_children_sum(1.0)}
	pal.child_layout_axis = .Y
	pal.padding = {6, 6}
	pal.gap = 3
	pal.bg_color = ui_theme_color(ui, .Floating)
	pal.border_color = ui_theme_color(ui, .Border_Focused)
	pal.border_px = 1.0
	pal.corner_radius = 2.0

	ui_push_parent(ui, pal)
	{
		q := ui_text_input_str(&app.palette.input)
		placeholder := (app.palette.kind == .Add_Tab) ? "Add tab view..." : "Search commands..."
		_ = ui_text_input_box(ui, "pal_in", &app.palette.input, "> ", placeholder, "", true, ui_em(ui, 1.9, 1.0), 2.0)

		items := app_build_palette_items(app)
		shown := 0
		for item, idx in items {
			if !fuzzy_match_ci(item.title, q) { continue }
			if shown >= 16 { break }
			is_sel := shown == app.palette.sel_idx

			row := ui_make_box(ui, fmt.tprintf("###pal_row_%d", idx), {.Clickable, .Draw_Background, .Draw_Hot_Effects})
			row.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.65, 1.0)}
			row.child_layout_axis = .X
			row.padding = {8, 2}
			row.bg_color = is_sel ? ui_theme_color(ui, .Selected) : 0
			row.hot_bg_color = ui_theme_color(ui, .Button_Hot)
			row.border_color = 0
			row.border_px = 0.0
			row.corner_radius = 2.0
			row.hover_cursor = .Hand
			rsig := ui_signal_from_box(ui, row)

			ui_push_parent(ui, row)
			lbl := ui_label(ui, fmt.tprintf("%s###pal_t_%d", item.title, idx), false, 1.35)
			lbl.text_color = is_sel ? ui_theme_color(ui, .Text_Accent) : ui_theme_color(ui, .Text)
			ui_spacer(ui)
			if len(item.badge) > 0 {
				b := ui_make_box(ui, fmt.tprintf("%s###pal_b_%d", item.badge, idx), {.Draw_Text})
				b.padding = {5, 1}
				b.pref_size = {ui_text_dim(0, 1.0), ui_em(ui, 1.25, 1.0)}
				b.border_px = 0.0
				b.text_color = ui_theme_color(ui, .Text_Muted)
			}
			ui_pop_parent(ui)

			if rsig.clicked {
				app_push_command(app, item.cmd)
				app_push_command(app, Cmd_Open_Palette{kind = .None})
			}
			shown += 1
		}
		if shown > 0 && app.palette.sel_idx >= shown {
			app.palette.sel_idx = shown - 1
		}

		// Image 2 footer hint bar
		ftr := ui_make_box(ui, "###pal_ftr", {})
		ftr.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.55, 1.0)}
		ftr.child_layout_axis = .X
		ftr.padding = {8, 2}
		ftr.border_px = 0.0
		ui_push_parent(ui, ftr)
		ui_spacer(ui)
		ui_label(ui, "Up/Down: navigate   Return: tab   Ctrl+Return: split (hjkl/arrows)   Esc: cancel###pal_hint", true, 1.25)
		ui_spacer(ui)
		ui_pop_parent(ui)
	}
	ui_pop_parent(ui)
	ui_pop_parent(ui)
}

// --- Top-Level Immediate-Mode UI Frame Builder (Custom Title Bar + Zero Top Action Buttons) ---

inspector_scrub_command :: proc(ed: ^Inspector_Edit_State) -> Command {
	return Cmd_Edit_Selected{ed.scrub_field, fmt.tprintf("$+(%.2f)", ed.scrub_delta)}
}

app_emit_inspector_preview :: proc(app: ^App_State, vr: Rect, dl: ^Vector_2D_Draw_List) {
	if (app.fx.field > 1 || app.fx.scrub != 0) && effect_preview(app,vr,dl) { return }
	ed := &app.inspector_edit
	if app.scaling_text || ed.field == .Label_Text {
		vs := &app.vector_space
		if it := selected_text(vs); it != nil {
			original := it^
			scaled: Proj_Face_2D
			if app.scaling_text {
				k := app.vec_spacing_scale
				scaled = text_scale_preview(vector_space_get_label_proj(vs,it),k)
				if flat_item_geometric_parent_idx(vs,it) < 0 {
					it.pos_mm += flat_item_local_size_mm(vs,it)*(0.5*(1-k))
				}
				it.text_height_mm *= k
				vs.preview_label = &scaled
			} else if it.id == ed.item_id {
				// Do not intern each keystroke or run the commit handler during preview.
				scaled = vector_space_ensure_label_proj(vs,ui_text_input_str(&ed.input),it.text_height_mm,it.text_style,it.token_str_id)^
				vs.preview_label = &scaled
			}
			defer {
				vs.preview_label = nil
				it^ = original
			}
			app_emit_vector_space_geometry(app,vr,dl)
			draw_canvas(app,vr)
			return
		}
	}
	cmd := app_inspector_command(app)
	if ed.scrub_field != .None { cmd = inspector_scrub_command(ed) }
	if cmd == nil || app.vec_transform_active {
		app_emit_vector_space_geometry(app, vr, dl)
		draw_canvas(app,vr)
		return
	}

	// Inspector commands preserve item order and IDs. Share the index and label
	// cache, but always evaluate relative expressions against committed items.
	vs := &app.vector_space
	items, revision := vs.items, vs.revision
	vs.items = make([dynamic]Flat_Item, len(items), context.temp_allocator)
	copy(vs.items[:], items[:])
	defer { vs.items, vs.revision = items, revision }
	ed.previewing = true
	_ = app_execute_command_inner(app, cmd)
	// Successive previews and the eventual commit can have the same revision.
	app.vector_cache.key = {}
	app.vector_cache.pick_items = nil
	app_emit_vector_space_geometry(app, vr, dl)
	draw_canvas(app,vr)
	ed.previewing = false
	app.vector_cache.key = {}
	app.vector_cache.pick_items = nil
}

app_font_popup :: proc(app: ^App_State) {
	ui,c := &app.ui,&app.font_catalog
	if c.anchor == nil || app.font_menu_item != app.vector_space.selected_item || ui.input.focus_lost {
		app.font_menu_item = 0
		return
	}
	anchor := c.anchor.rect
	ready := font_catalog_ready(c)
	names: []string
	if ready {
		names = font_menu_results(c)
	} else {
		ui.animating = true
	}
	c.cursor = clamp(c.cursor,0,max(0,len(names)-1))
	row_h := math.round(ui.font_size*1.85)
	search_h := math.round(ui.font_size*2.1)
	width := min(max(rect_width(anchor),math.round(ui.font_size*18)),max(f32(1),ui.input.viewport_w-12))
	below,above := ui.input.viewport_h-anchor.y1-10,anchor.y0-10
	height := min(search_h+16+row_h*f32(clamp(len(names),1,9)),max(row_h+search_h+16,max(above,below)))
	x := clamp_f32(anchor.x1-width,6,max(6,ui.input.viewport_w-width-6))
	y := below >= height || below >= above ? anchor.y1+4 : anchor.y0-height-4
	if (ui.input.mouse_left_dn || ui.input.mouse_right_dn || ui.input.mouse_middle_dn) &&
	   !rect_contains({x,y,x+width,y+height},ui.input.mouse_pos) {
		app.font_menu_item = 0
		ui.animating = true
		return
	}
	ui_push_parent(ui,ui.floating_root)
	popup := ui_make_box(ui,"###font_popup",{.Floating_X,.Floating_Y,.Draw_Background,.Draw_Border,.Draw_Drop_Shadow,.Clip})
	popup.fixed_pos = {x,y}
	popup.pref_size = {ui_px(width,1),ui_px(height,1)}
	popup.child_layout_axis = .Y
	popup.padding,popup.gap = {6,6},4
	popup.bg_color = ui_theme_color(ui,.Floating)
	popup.border_color = ui_theme_color(ui,.Border_Focused)
	popup.border_px,popup.corner_radius = 1,3
	ui_push_parent(ui,popup)
	search := ui_text_input_box(ui,"font_search",&c.search,"","Find font...","",true,ui_px(search_h,1),2)
	search.flags += {.Draw_Background}
	search.bg_color = ui_theme_color(ui,.Button)
	list := ui_make_box(ui,"###font_results",{.Clip,.Scroll_Y,.Allow_Overflow_Y})
	list_h := height-search_h-16
	list.pref_size = {ui_pct(1,0),ui_px(list_h,1)}
	list.child_layout_axis = .Y
	_ = ui_signal_from_box(ui,list)
	if c.reveal && ready {
		top := f32(c.cursor)*row_h
		list.view_off_y = clamp_f32(list.view_off_y,max(0,top+row_h-list_h),top)
		list.view_off_target_y = list.view_off_y
		c.reveal = false
	}
	ui_push_parent(ui,list)
	if len(names) == 0 {
		_ = ui_label(ui,ready ? "No matching fonts" : "Loading fonts...",true,1.6)
	} else {
		first := min(len(names),int(list.view_off_y/row_h))
		last := min(len(names),first+int(math.ceil(list_h/row_h))+1)
		window := Vector_Row_Window{stride=row_h,skipped=first}
		vector_flush_skipped(ui,&window)
		for i in first..<last {
			row := ui_button(ui,fmt.tprintf("%s###font_option_%d",names[i],i),0,i == c.cursor)
			row.box.pref_size = {ui_pct(1,0),ui_px(row_h,1)}
			row.box.text_align_center = false
			if i < len(TEXT_FONTS) && i+1 < len(names) && stroke_font_index(names[i]) >= 0 && stroke_font_index(names[i+1]) < 0 {
				ui_push_parent(ui,row.box)
				rule := ui_make_box(ui,"###stroke_font_divider",{.Floating_X,.Floating_Y,.Draw_Background})
				rule.fixed_pos = {0,row_h-1}
				rule.pref_size = {ui_pct(1,0),ui_px(1,1)}
				rule.bg_color = ui_theme_color(ui,.Text_Muted)
				ui_pop_parent(ui)
			}
			if names[i] == c.anchor.label {
				ui_push_parent(ui,row.box)
				ui_spacer(ui)
				_ = ui_icon_box(ui,"###font_current",.Check,ui_theme_color(ui,.Text_Accent))
				ui_pop_parent(ui)
			}
			if row.clicked && rect_contains(list.rect,ui.input.mouse_pos) {
				app_push_command(app,Cmd_Format_Text{family=names[i],mask=TEXT_FONT_MASK})
				app.font_menu_item = 0
			}
		}
		window.skipped = len(names)-last
		vector_flush_skipped(ui,&window)
	}
	ui_pop_parent(ui)
	ui_pop_parent(ui)
	ui_pop_parent(ui)
}

app_build_ui :: proc(app: ^App_State, input: UI_Input, vec2d_list: ^Vector_2D_Draw_List) {
	ui := &app.ui
	ui_begin_frame(ui, input)
	app.font_catalog.anchor = nil
	if app.font_menu_item != 0 {
		// Route pointer events exclusively to the floating list.
		ui.input.mouse_pos = {-10000,-10000}
		ui.input.mouse_wheel = 0
	}
	app.inspector_edit.scrub_field = .None

	// 1. Custom Borderless Top Bar (NO native OS titlebar, NO action buttons, uniform window buttons)
	ui.titlebar_h = math.round(ui.font_size * 2.05)
	btn_h := ui.titlebar_h - 1.0
	btn_w := math.round(ui.font_size * 3.0)

	titlebar := ui_make_box(ui, "###titlebar", {})
	titlebar.pref_size = {ui_pct(1.0, 1.0), ui_px(ui.titlebar_h, 1.0)}
	titlebar.child_layout_axis = .X
	titlebar.padding = {0, 0}
	titlebar.gap = 0
	ui_push_parent(ui, titlebar)
	{
		tb_left := ui_make_box(ui, "###tb_left", {})
		tb_left.pref_size = {ui_children_sum(1.0), ui_px(btn_h, 1.0)}
		tb_left.child_layout_axis = .X
		tb_left.padding = {math.round(ui.font_size * 0.65), 3}
		tb_left.gap = math.round(ui.font_size * 0.6)
		ui_push_parent(ui, tb_left)
		{
			t_lbl := ui_label(ui, "PLY-PILOT###tb_title", false, 1.45)
			t_lbl.padding = {0, 0}
			t_lbl.pref_size[1] = ui_pct(1.0, 0.0)
			t_lbl.text_color = ui_theme_color(ui, .Text_Muted)

			if app.project_path_len > 0 || app_project_is_dirty(app) {
				proj_base := app.project_path_len > 0 ? filepath.base(app_get_project_path(app)) : "untitled.plyp"
				dirty_suffix := app_project_is_dirty(app) ? "*" : ""
				proj_lbl_str := fmt.tprintf("%s%s###tb_project", proj_base, dirty_suffix)
				p_lbl := ui_label(ui, proj_lbl_str, true, 1.2)
				p_lbl.padding = {6, 0}
				p_lbl.pref_size[1] = ui_pct(1.0, 0.0)
				p_lbl.text_color = app_project_is_dirty(app) ? ui_theme_color(ui, .Accent) : ui_theme_color(ui, .Text_Muted)
			}
		}
		ui_pop_parent(ui)

		ui_spacer(ui)

		// Uniform flush window control buttons (Minimize / Maximize / Close) — strictly identical size always
		win_ctrls := ui_make_box(ui, "###win_ctrls", {})
		win_ctrls.pref_size = {ui_px(btn_w * 3.0, 1.0), ui_px(btn_h, 1.0)}
		win_ctrls.min_size = {btn_w * 3.0, btn_h}
		win_ctrls.child_layout_axis = .X
		win_ctrls.padding = {0, 0}
		win_ctrls.gap = 0
		ui_push_parent(ui, win_ctrls)
		{
			win_btn :: proc(ui: ^UI_State, spec: string, w, h: f32, close_red: bool) -> UI_Signal {
				b := ui_make_box(ui, spec, {.Clickable, .Draw_Background, .Draw_Text, .Draw_Hot_Effects, .Draw_Active_Effects})
				b.pref_size = {ui_px(w, 1.0), ui_px(h, 1.0)}
				b.min_size = {w, h}
				b.padding = {0, 0}
				b.corner_radius = 0
				b.bg_color = 0
				b.hot_bg_color = close_red ? ui_theme_color(ui, .Diff_Removed_Bg) : ui_theme_color(ui, .Button_Hot)
				b.active_bg_color = close_red ? pack_rgba8(140, 28, 36, 255) : ui_theme_color(ui, .Button_Active)
				b.text_color = ui_theme_color(ui, .Text_Muted)
				b.text_align_center = true
				b.hover_cursor = .Hand
				ui_register_titlebar_hit(ui, b.rect)
				s := ui_signal_from_box(ui, b)
				if s.hovering { b.text_color = ui_theme_color(ui, .Text) }
				return s
			}
			if win_btn(ui, "-###win_min", btn_w, btn_h, false).clicked { ui.window_action = .Minimize }
			max_lbl := ui.window_maximized ? "=###win_max" : "[]###win_max"
			if win_btn(ui, max_lbl, btn_w, btn_h, false).clicked { ui.window_action = .Toggle_Maximize }
			if win_btn(ui, "x###win_cls", btn_w, btn_h, true).clicked { ui.window_action = .Close }
		}
		ui_pop_parent(ui)
	}
	ui_pop_parent(ui)

	// 2. Main Tiled Panel Content Area
	content_box := ui_make_box(ui, "###panel_content", {.Clip})
	content_box.pref_size = {ui_pct(1.0, 0.0), ui_fill()}
	app.bom_hover = 0
	app.hovered_slot = {flat_id=FLAT_ITEM_NONE}
	app.fx.hover = {}
	app.fx.scrub = 0
	if app.slot_mode && rect_contains(ui.vector_rect,input.mouse_pos) && !ui.box_select.active {
		vs := &app.vector_space
		app.hovered_slot = slot_pick(app,vector_screen_to_mm(vs,ui.vector_rect,input.mouse_pos),4/f64(vs.zoom))
	}
	app_build_panel_tree_ui(app, content_box)
	// Resolve row hover before drawing Arrange regardless of dock order.
	if ui.has_vector_rect {
		section := timer_start()
		first := ui.draw_list.count
		app_emit_inspector_preview(app, ui.vector_rect, vec2d_list)
		if vec2d_list != nil && app.slot_mode {
			vec2d_list.constants.dim_artwork = {u32(first+1),u32(ui.draw_list.count)}
		}
		app.profiler.sample.vector += timer_elapsed_ms(section)
	}

	// 3. Minimal Dark Bottom Status Bar
	status_bar := ui_make_box(ui, "###status_bar", {})
	status_bar.pref_size = {ui_pct(1.0, 1.0), ui_em(ui, 1.55, 1.0)}
	status_bar.child_layout_axis = .X
	status_bar.padding = {math.round(ui.font_size * 0.6), math.round(ui.font_size * 0.15)}
	status_bar.gap = math.round(ui.font_size * 0.8)
	status_bar.border_px = 0.0
	ui_push_parent(ui, status_bar)
	{
		st_txt: string
		if app.kb_insert.active {
			st_txt = fmt.tprintf("Insert %s: h/Left j/Down k/Up l/Right | Enter: Tab | Esc: Cancel###st_msg", view_kind_title(app.kb_insert.view_kind))
		} else if app.visual_mode {
			st_txt = "Visual mode: e=Isolate Selection | a=Show All | f=Isolate Unlaid | d=Isolate Laid | Esc=Cancel###st_msg"
		} else if app.w_select.active {
			if app.w_select.radius_mode {
				st_txt = fmt.tprintf("Radius Select (%.1f mm): Wheel adjusts radius | Release W to finish###st_msg", app.w_select.radius_mm)
			} else {
				st_txt = "Hierarchy Select: Wheel Up=Expand Parent | Wheel Down=Shrink | R=Radius Mode | Release W to finish###st_msg"
			}
		} else if app.vec_transform_active {
			axis_tag := ""
			if app.vec_axis_lock == .X { axis_tag = " [X]" }
			if app.vec_axis_lock == .Y { axis_tag = " [Y]" }
			switch app.vec_transform_mode {
			case .Rotate:
				snap_lbl := input.shift ? "free" : "15 deg step, Shift=Free"
				if app.vec_transform_standalone_rot {
					st_txt = fmt.tprintf("Rotate (%+.1f deg, %s): MMB Pan | Wheel Zoom | LMB Confirm | RMB/Esc Cancel###st_msg", app.vec_rot_snapped_deg, snap_lbl)
				} else {
					st_txt = fmt.tprintf("Rotate (%+.1f deg, %s): Release R=Move | MMB Pan | Wheel Zoom | LMB Confirm | RMB/Esc Cancel###st_msg", app.vec_rot_snapped_deg, snap_lbl)
				}
			case .Spacing:
				st_txt = fmt.tprintf("Spacing (%.2fx%s): E=Equal gaps | G=Group nearby copies | X/Y=Lock | LMB Confirm | RMB/Esc Cancel###st_msg", app.vec_spacing_scale, axis_tag)
				if app.scaling_text {
					st_txt = fmt.tprintf("Scale text %.2fx   Enter or click to apply   Esc to cancel###st_msg",app.vec_spacing_scale)
				}
			case .Move:
				st_txt = fmt.tprintf("Move%s: X/Y=Lock | Hold R=Rotate | MMB Pan | Wheel Zoom | LMB Confirm | RMB/Esc Cancel###st_msg", axis_tag)
			}
		} else if app.vec_align.active {
			st_txt = fmt.tprintf("Align (%s): Flick Mouse | Hold E=Center | Release A or LMB Confirm | RMB/Esc Cancel###st_msg", align_mode_label(app.vec_align.mode))
		} else if app.vec_pattern.active {
			p := &app.vec_pattern
			count := p.rectangular ? fmt.tprintf("%dx%d", p.count_1, p.count_2) : fmt.tprintf("%d", p.count_1)
			gap := p.active_axis == 0 ? p.gap_1_mm : p.gap_2_mm
			entry := ""
			if p.num_len > 0 || p.num_is_count {
				entry = fmt.tprintf("  [%s%s_]", p.num_is_count ? "*" : "", string(p.num_buf[:p.num_len]))
			}
			st_txt = fmt.tprintf("Pattern %s  |  %s  |  Axis %d gap %.1f mm%s  |  Enter Apply  |  Esc Cancel###st_msg",
				count, p.distribute_mode ? "Distribute" : "Step", p.active_axis+1, gap, entry)
		} else {
			st_txt = fmt.tprintf("%s###st_msg", app_get_status(app))
		}
		ui_label(ui, st_txt, true, 1.2)
		ui_spacer(ui)
		if app.headless {
			ui_label(ui, fmt.tprintf("%.2f ms###st_fps", app.last_frame_ms), true, 1.2)
		} else {
			p := app.renderer.profile
			if ui_button(ui, fmt.tprintf("%sCPU %.2f   GPU %.2f   Present %.2f ms###st_fps", app.profiler.recording ? "REC  " : "", app.last_frame_ms-p.present_ms, p.gpu_ms, p.present_ms)).clicked {
				target, _, found := panel_find_view(&app.panels, .Profiler)
				if !found { target, _, _ = panel_find_view(&app.panels, .Inspector) }
				app_push_command(app, Cmd_Open_View{panel_id = target, view_kind = .Profiler})
			}
		}
	}
	ui_pop_parent(ui)

	// 4. Floating Overlays (Box-Select Rect + Unified Palette)
	app_build_floating_overlays(app)
	if app.font_menu_item != 0 {
		ui.input = input
		app_font_popup(app)
	}
	ui_end_frame(ui)
}
