package main

import "core:fmt"
import "core:math"
import "core:path/filepath"
import "core:slice"
import "core:strings"

inspector_slot_list :: proc(app: ^App_State, panel_id: u32, sc: ^UI_Box, effect: ^Effect = nil, corners: []Effect_Corner = nil,tabs := false,notches := false) -> bool {
	ui := &app.ui
	vs := &app.vector_space
	pp := &vs.proj_pool
	selection := selection_receivers(app)
	scope := selection.scope
	if effect == nil && scope == .None { return false }
	parts := 0
	has_tips := false
	manual := false
	Row :: struct { item, loop, number: int }
	rows := make([dynamic]Row,context.temp_allocator)
	edges := tabs || notches
	active := app.slot_mode && edges==app.tab_mode && notches==app.notch_mode
	caption := notches ? "Notches" : tabs ? "Tabs" : "Slots"
	if effect != nil {
		active = app.fx.picking
		caption = effect.automatic ? "Excluded corners" : "Assigned corners"
		if effect.bump { caption = effect.automatic ? "Excluded walls" : "Assigned walls" }
		instances := effect_instances(app)
		parts = len(instances)
		for c,i in corners {
			if c.owner != effect.id || c.excluded != effect.automatic { continue }
			if items := instances[c.key.group]; len(items)>0 { append(&rows,Row{items[0],i,int(c.segment)+1}) }
		}
	} else {
		sources: map[u32]u32
		if edges { sources = effect_sources(vs) }
		seen := make(map[u32]bool,context.temp_allocator)
		for i in selection.receivers {
			it := &vs.items[i]
			key := component_key(it)
			if seen[key] { continue }
			seen[key] = true
			base := sources[it.proj_id]
			slot := proj_pool_slot(pp,base!=0 ? base : it.proj_id)
			if slot < 0 { continue }
			parts += 1
			number := 0
			for lp,k in pp.loops[pp.loop_start[slot]:][:pp.loop_count[slot]] {
				if edges {
					if !tab_outer(lp) { continue }
					segs := pp.segs[lp.seg_start:][:lp.seg_count]
					area := has_tips ? f64(0) : tab_winding(segs)
					for s,j in segs {
						if notches {
							if !has_tips { _,has_tips = notch_profile(segs,j,area) }
							if s.is_notch & SLOT_OVERRIDE!=0 { manual = true }
							if s.is_notch & 1==0 { continue }
							number += 1
							ref := NOTCH_REF | (lp.seg_start+u32(j)-pp.loops[pp.loop_start[slot]].seg_start)
							append(&rows,Row{i,int(ref),number})
							continue
						}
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
				if lp.is_slot & 1 != 0 { append(&rows,Row{i,k,number}) }
			}
		}
	}
	count := len(rows)
	if parts == 0 || (edges && !has_tips && !manual && count==0) { return false }

	// Zero in the low word identifies Slots. Headless defaults omit the panel.
	effect_id := effect != nil ? u64(effect.id) : notches ? u64(NOTCH_REF) : tabs ? u64(TAB_REF) : u64(0)
	panel := ((u64(panel_id)+1)<<32) | effect_id
	height := app.list_heights_em[panel]
	if height == 0 { height = app.list_heights_em[effect_id] }
	compact := count == 0 && !active && height == 0
	if height == 0 { height = max(2,min(5,f32(count))*1.35+0.25) }
	field := ui_make_box(ui, fmt.tprintf("###targets_%d",panel), {.Draw_Border,.Draw_Background,.Clickable})
	field.pref_size = {ui_pct(1,0),ui_em(ui,compact ? 1.7 : height+2.5,1)}
	field.child_layout_axis = .Y
	field.padding = {1,1}
	inside := rect_contains(sc.rect,ui.input.mouse_pos)
	hover := inside && rect_contains(field.rect,ui.input.mouse_pos)
	field.border_color = active ? ui_theme_color(ui,.Selection_Outline) : ui_theme_color(ui,hover ? .Text : .Text_Muted)
	field.bg_color = active ? ui_apply_alpha(field.border_color,0.86) : 0
	if hover || ui.active_key == field.key {
		if ui_signal_from_box(ui,field).clicked && !active {
			if effect == nil { app_push_command(app,Cmd_Slot_Mode{true,tabs,notches}) }
			else { app.fx.picking,app.fx.remove = true,effect.automatic }
		}
	}
	field.border_px = hover || active ? 1 : 0
	ui_push_parent(ui,field)
	title := ui_make_box(ui, fmt.tprintf("%s (%d)###targets_title_%d",caption,count,panel), {.Draw_Text})
	title.pref_size = {ui_pct(1,0),ui_em(ui,1.7,1)}
	title.padding.x = 6
	if compact {
		ui_pop_parent(ui)
		return false
	}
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
		txt := fmt.tprintf("%s%s %d",parts > 1 ? fmt.tprintf("%s   ",name) : "",notches ? "Notch" : tabs ? "Tab" : "Slot",r.number)
		if effect != nil {
			c := corners[r.loop]
			match = app.fx.hover == c.key
			if hot { app.fx.hover = c.key }
			if effect.bump {
				txt = fmt.tprintf("%s   %s wall / E%d",name,c.side==.Left ? "Left" : "Right",r.number)
			} else { txt = fmt.tprintf("%s   Slot %d / C%d",name,c.key.loop,r.number) }
		} else if hot { app.hovered_slot = ref }
		row.bg_color = hot || match ? ui_theme_color(ui,.Button_Hot) : 0
		ui_push_parent(ui,row)
		label := ui_make_box(ui,fmt.tprintf("%s###slot_label_%d_%d",txt,panel,i),{.Draw_Text,.Clip})
		label.pref_size = {ui_pct(1,0),ui_pct(1,1)}
		label.padding.x = 6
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
	if effect != nil { return over && f32(count)*rh > rect_height(list.rect) }
	if active && inside && !hover && ui.input.mouse_left_dn { app_push_command(app,Cmd_Slot_Mode{}) }
	return over && f32(count)*rh > rect_height(list.rect)
}
// --- Diff Conflict UI Helpers ---

app_removed_rows :: proc(app: ^App_State, t: Diff_Tree, parent, depth: int, panel_id: u32, pattern: []Search_Letter) {
	ui := &app.ui
	for p, ci in t.removed_parent {
		if p != parent { continue }
		ch := app.diff.changes[ci]
		if ch.kind != .Removed || ch.resolution != .Pending || !search_contains(pattern,ch.name) { continue }
		btn := ui_icon_button(ui, fmt.tprintf("%s  (removed)###gone_%d_%d", ch.name, panel_id, ci), .Minus, false, true, false)
		btn.box.padding[0] += f32(depth)*ui.font_size
		if btn.clicked { app_push_command(app, Cmd_Select_Diff_Change{index = ci}) }
	}
}

app_diff_conflict_visuals :: proc(ui: ^UI_State, ch: Diff_Change_Item) -> (badge: string, fg: u32, icon: UI_Icon) {
	switch ch.resolution {
	case .Accepted:       return "Accepted", ui_theme_color(ui, .Text_Muted), .Check
	case .Kept_Old:       return "Kept old", ui_theme_color(ui, .Text_Muted), .Check
	case .Deleted_Vector: return "Deleted flat", ui_theme_color(ui, .Text_Muted), .Check
	case .Relinked:       return "Relinked", ui_theme_color(ui, .Text_Muted), .Check
	case .Kept_Detached:  return "Detached", ui_theme_color(ui, .Text_Muted), .Check
	case .Sent_Flat:      return "Sent flat", ui_theme_color(ui, .Text_Muted), .Check
	case .Pending:
	}
	switch ch.conflict {
	case .Missing_Part:    return "Missing", ui_theme_color(ui, .Diff_Removed), .Missing
	case .Became_Non_Flat: return "No longer flat", ui_theme_color(ui, .Diff_Modified), .Warning
	case .Added_Part:      return "Added", ui_theme_color(ui, .Diff_Added), .Plus
	case .Removed_Unlaid:  return "Removed", ui_theme_color(ui, .Diff_Removed), .Minus
	case .Qty_Changed:
		return fmt.tprintf("Qty %d → %d", ch.old_qty, ch.new_qty), ui_theme_color(ui, .Diff_Modified), .Diff
	case .Geometry_Changed:
		label := "Geometry"
		if .Topology in ch.reasons { label = "Topology" }
		else if .Features in ch.reasons { label = "Features" }
		else if .Dimensions in ch.reasons { label = "Dimensions" }
		else if .Engrave in ch.reasons { label = "Engraving" }
		else if .Score in ch.reasons { label = "Scoring" }
		return label, ui_theme_color(ui, .Diff_Modified), .Diff
	}
	unreachable()
}

diff_accept_safe :: proc(ch: Diff_Change_Item) -> bool {
	return ch.conflict == .Geometry_Changed || ch.conflict == .Qty_Changed || ch.conflict == .Removed_Unlaid
}

// Pack controls at their text width and wrap whole buttons on narrow panes.
diff_button :: proc(ui: ^UI_State, width: f32, used: ^f32, spec: string, primary := false, danger := false) -> bool {
	label, _ := ui_split_label_and_key(spec)
	pad := math.round(ui.font_size * 0.3)
	w := ui_measure_text(&ui.font, label).x + 2*pad
	row := ui_current_parent(ui).last
	if used^ == 0 || used^ + w > width {
		row = ui_make_box(ui, "", {})
		row.pref_size = {ui_pct(1, 0), ui_em(ui, 1.75)}
		row.child_layout_axis = .X
		row.gap = 2
		used^ = 0
	}
	ui_push_parent(ui, row)
	btn := ui_button(ui, spec, 0, primary)
	btn.box.padding.x = pad
	btn.box.flags += {.Clip}
	if danger {
		btn.box.text_color = ui_theme_color(ui, btn.hovering ? .Diff_Removed : .Text_Muted)
		btn.box.hot_bg_color = ui_theme_color(ui, .Diff_Removed_Bg)
	}
	ui_pop_parent(ui)
	used^ += w + row.gap
	return btn.clicked
}

app_build_diff_solver_actions :: proc(app: ^App_State, ci: int, ch: Diff_Change_Item, panel_id: u32, width: f32, summary: string) {
	ui := &app.ui
	scope := fmt.tprintf("%d_%d", panel_id, ci)
	details := make([dynamic]string, 0, 8, context.temp_allocator)
	if ch.part_group_id != 0 {
		for &it in app.vector_space.items {
			if it.kind != .Part || it.part_group_id != ch.part_group_id { continue }
			if id := flat_item_computed_id(&it); id != "" && id[0] != '?' {
				append(&details, id)
				break
			}
		}
	}
	if ch.conflict == .Added_Part {
		append(&details, fmt.tprintf("%.1f × %.1f × %.1f mm", ch.delta_w_mm, ch.delta_h_mm, ch.delta_t_mm))
	} else if ch.conflict == .Geometry_Changed || ch.conflict == .Became_Non_Flat {
		axes := [3]string{"Width", "Height", "Thickness"}
		for delta, i in ([3]f64{ch.delta_w_mm, ch.delta_h_mm, ch.delta_t_mm}) {
			if math.abs(delta) > DIFF_DIST_TOL_MM {
				append(&details, fmt.tprintf("%s %+.1f mm", axes[i], delta))
			}
		}
		if .Engrave in ch.reasons && summary != "Engraving" { append(&details, "Engraving") }
		if .Score in ch.reasons && summary != "Scoring" { append(&details, "Scoring") }
		if .Quantity in ch.reasons && ch.old_qty != ch.new_qty {
			append(&details, fmt.tprintf("Qty %d → %d", ch.old_qty, ch.new_qty))
		}
	}
	line := ""
	for part, i in details {
		joined := line == "" ? part : fmt.tprintf("%s   %s", line, part)
		if line != "" && ui_measure_text(&ui.font, joined).x + ui.font_size > width {
			_ = ui_label(ui, fmt.tprintf("%s###df_detail_%s_%d", line, scope, i), true)
			line = part
		} else {
			line = joined
		}
	}
	if line != "" { _ = ui_label(ui, fmt.tprintf("%s###df_detail_%s", line, scope), true) }

	used: f32
	placed := ch.part_group_id != 0
	relink := ch.conflict == .Missing_Part || ch.conflict == .Became_Non_Flat
	if relink {
		if diff_button(ui, width, &used, fmt.tprintf("Relink…###d_lnk_%s", scope), true) {
			app_push_command(app, Cmd_Begin_Relink_Picker{change_idx = ci})
		}
	} else {
		send := ch.conflict == .Added_Part || (ch.conflict == .Geometry_Changed && !placed)
		if send && diff_button(ui, width, &used, fmt.tprintf("Send flat###d_sf_%s", scope), true) {
			app_push_command(app, Cmd_Resolve_Diff_Send_Flat{change_idx = ci})
		}
		accept := placed ? "Update flat" : "Accept"
		if ch.conflict == .Qty_Changed { accept = fmt.tprintf("Use %d", ch.new_qty) }
		if diff_button(ui, width, &used, fmt.tprintf("%s###d_acc_%s", accept, scope), !send) {
			app_push_command(app, Cmd_Resolve_Diff_Accept{change_idx = ci})
		}
	}
	if placed {
		if ch.conflict == .Missing_Part {
			if diff_button(ui, width, &used, fmt.tprintf("Detach###d_det_%s", scope)) {
				app_push_command(app, Cmd_Resolve_Diff_Keep_Detached{change_idx = ci})
			}
		} else {
			keep := ch.conflict == .Qty_Changed ? fmt.tprintf("Keep %d", ch.old_qty) : "Keep old"
			if diff_button(ui, width, &used, fmt.tprintf("%s###d_old_%s", keep, scope)) {
				app_push_command(app, Cmd_Resolve_Diff_Keep_Old{change_idx = ci})
			}
		}
	}
	can_delete := placed && ch.conflict != .Qty_Changed
	can_revert := ch.component_token != "" && app.prev_snapshot != nil
	if can_delete && can_revert {
		group := ui_current_parent(ui)
		label := group.expanded ? "Less" : "More"
		if diff_button(ui, width, &used, fmt.tprintf("%s###d_more_%s", label, scope)) {
			group.expanded = !group.expanded
		}
		if !group.expanded { return }
		used = 0
	}
	if can_delete && diff_button(ui, width, &used, fmt.tprintf("Delete flat###d_del_%s", scope), danger = true) {
		app_push_command(app, Cmd_Resolve_Diff_Delete_Vector{change_idx = ci})
	}
	if can_revert && diff_button(ui, width, &used, fmt.tprintf("Revert 3D###reject_one_%s", scope), danger = true) {
		app_push_command(app, Cmd_Reject_Changes{node = -1, change = ci})
	}
}

// --- Typed View Builders ---

app_vec_outliner_is_collapsed :: proc(app: ^App_State, item_id: u32) -> bool {
	return app.outliner_vec_collapsed[item_id]
}

app_vec_outliner_toggle_collapsed :: proc(app: ^App_State, item_id: u32) {
	app.outliner.valid = false
	if app.outliner_vec_collapsed == nil { app.outliner_vec_collapsed = make(map[u32]bool,app.allocator) }
	if app.outliner_vec_collapsed[item_id] { delete_key(&app.outliner_vec_collapsed,item_id) }
	else { app.outliner_vec_collapsed[item_id] = true }
}

// Frame-local display links. Spatial ownership must never change a part's transform parent.
Vector_Tree_Row :: struct {
	parent, rank: int,
	host: u32,
	visible, mixed: bool,
}

// One active query, in document order, for both Arrange and the Outliner.
vector_search_matches :: proc(vs: ^Vector_Space_State,cache: ^Vector_Cache,query: string) -> []int {
	if query == "" { return nil }
	q := &cache.search
	if q.query == query && q.revision == vs.revision && q.count == len(vs.items) &&
	   q.items == raw_data(vs.items) { return q.matches[:] }
	if q.matches.allocator.procedure == nil { q.matches = make([dynamic]int,vs.allocator) }
	if cache.tree_filtered { cache.filter_changed = true }
	if q.query != query {
		if q.query != "" { delete(q.query,q.matches.allocator) }
		q.query = strings.clone(query,q.matches.allocator)
	}
	q.revision,q.items,q.count = vs.revision,raw_data(vs.items),len(vs.items)
	clear(&q.matches)
	pattern := search_pattern(query)
	for &it,i in vs.items {
		id := flat_item_computed_id(&it)
		match: bool
		switch it.kind {
		case .Sheet: match = search_contains(pattern,"Sheet ",id)
		case .Part:  match = search_contains(pattern,id," ",flat_item_name(vs,&it))
		case .Label: match = search_contains(pattern,"Label ",id)
		case .Group: match = search_contains(pattern,flat_item_name(vs,&it))
		}
		if match { append(&q.matches,i) }
	}
	return q.matches[:]
}

vector_tree_rows :: proc(vs: ^Vector_Space_State, cache: ^Vector_Cache, query: string) -> []Vector_Tree_Row {
	root := len(vs.items)
	matches := vector_search_matches(vs,cache,query)
	rebuild := cache.tree_revision != vs.revision || cache.tree_items != raw_data(vs.items) || len(cache.tree) != root+2
	if !rebuild && !cache.filter_changed && cache.tree_filtered == (query != "") { return cache.tree[:] }
	if cache.tree.allocator.procedure == nil { cache.tree = make([dynamic]Vector_Tree_Row,vs.allocator) }
	cache.tree_filtered,cache.filter_changed = query != "",false
	cache.tree_revision,cache.tree_items = vs.revision,raw_data(vs.items)
	resize(&cache.tree,root+2)
	rows := cache.tree[:]
	if rebuild { vector_tree_parents(vs,rows) }
	else {
		for &row in rows { row.visible = false }
	}
	// Filter once and expose the ancestor path even when a matching leaf is collapsed.
	count := query == "" ? root : len(matches)
	for k in 0 ..< count {
		i := query == "" ? k : matches[k]
		for p := i; p != root && !rows[p].visible; p = rows[p].parent { rows[p].visible = true }
	}
	return rows
}

vector_tree_parents :: proc(vs: ^Vector_Space_State,rows: []Vector_Tree_Row) {
	root,loose := len(vs.items),len(vs.items)+1
	for &row in rows { row = {parent = root, rank = MAX_SHEET_COUNT} }
	for &it, i in vs.items {
		if p := vector_space_find_by_id(vs,it.parent_id); p >= 0 && (it.kind == .Label || vs.items[p].kind == .Group) {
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
		if host := vector_space_find_by_id(vs,row.host); host >= 0 && vs.items[host].kind == .Sheet {
			row.parent = host
		} else {
			row.parent = loose
		}
	}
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

app_emit_vec_outliner :: proc(app: ^App_State,panel_id: u32,sc: ^UI_Box,rows: []Outliner_Row,searching: bool,item_hit: ^bool) {
	vs,ui := &app.vector_space,&app.ui
	first,end := outliner_window(ui,sc,len(rows))
	defer outliner_gap(ui,len(rows)-end)
	for k in first..<end {
		idx,depth := rows[k].index,rows[k].depth
		it := &vs.items[idx]
		has_children := rows[k].branch
		collapsed := has_children && !searching && app_vec_outliner_is_collapsed(app,it.id)
		cells := outline_cells(app,true,idx)
		v_icon := UI_Icon.Flat_Part
		v_ic_col := ui_theme_color(ui, .Text)
		v_name := cells.name
		switch it.kind {
		case .Sheet: v_icon = .Sheet
		case .Group: v_icon = .Assembly
		case .Part:
			v_icon = .Flat_Part
			v_ic_col = flat_item_has_pending_proj(it) ? ui_theme_color(ui, .Diff_Modified) : ui_theme_color(ui, .Text)
			if it.diff_kind == .Removed { v_ic_col = ui_theme_color(ui, .Diff_Removed) }
		case .Label:
			v_icon = .Tag
			v_ic_col = it.selected ? ui_theme_color(ui, .Text) : ui_theme_color(ui, .Text_Muted)
		}

		row := ui_make_box(ui, fmt.tprintf("###out_v_%d_%d", panel_id, it.id), {
			.Clickable, .Draw_Background, .Draw_Hot_Effects, .Draw_Active_Effects, .Clip,
		})
		row.pref_size = {ui_pct(1.0, 0.0), ui_em(ui,OUTLINE_EM,1)}
		row.child_layout_axis = .X
		row.padding = {math.round(ui.font_size * (0.4 + f32(depth) * 0.95)), 0}
		row.gap = math.round(ui.font_size * 0.3)
		row.bg_color = outliner_background(ui,it.selected,k)
		row.hot_bg_color = it.selected ? ui_theme_color(ui, .Selected) : ui_theme_color(ui, .Button_Hot)
		row.active_bg_color = ui_theme_color(ui, .Button_Active)
		row.corner_radius = 0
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
		eye := outliner_cells(app,row,nlbl,cells,arrange_hidden(vs,it) ? .Eye_Off : .Eye)
		nlbl.text_color = it.selected ? ui_theme_color(ui, .Text) : ((it.kind == .Label) ? ui_theme_color(ui, .Text_Muted) : ui_theme_color(ui, .Text))
		ui_pop_parent(ui)

		if sig.hovering {
			vs.hovered_item = it.id
			item_hit^ = true
		}
		if sig.clicked {
			item_hit^ = true
			if eye {
				app_push_command(app,Cmd_Row_Visibility{id=it.id,source=.Item})
			} else if has_children && ui.input.mouse_pos.x < sig.box.rect.x0 + sig.box.padding[0] + ui.font_size * 1.35 {
				app_push_command(app, Cmd_Toggle_Vector_Branch{item_id = it.id})
			} else {
				app_push_command(app, Cmd_Select_Flat{flat_id = it.id, additive = ui.input.ctrl || ui.input.shift})
			}
		}


	}
}

Parts_List_Row :: struct {
	component, missing: int,
	id_item: u32, // One-based slot, resolved only for visible cells.
	first_body, first_item: u32,
}

// The table owns only the order, totals and one-based links. Visible rows read
// current selection through those links without rebuilding or sorting on picks.
Parts_List :: struct {
	rows: [dynamic]Parts_List_Row,
	next: [dynamic]u32,
	items, components: rawptr,
	generation, revision: u64,
	bodies: int,
}

parts_list_selected :: proc(app: ^App_State, row: Parts_List_Row) -> bool {
	list := &app.parts_list
	for i := row.first_body; i != 0; i = list.next[i-1] {
		if app.selected_parts[i-1] { return true }
	}
	for i := row.first_item; i != 0; i = list.next[list.bodies+int(i)-1] {
		if app.vector_space.items[i-1].selected { return true }
	}
	return false
}

parts_list_rows :: proc(app: ^App_State, model: ^BRP0_Model) -> []Parts_List_Row {
	vs, list := &app.vector_space, &app.parts_list
	generation := u64(0)
	if snap := app_get_snapshot(app); snap != nil { generation = snap.generation }
	total := len(model.bodies)+len(vs.items)
	if list.rows.allocator.procedure == nil {
		list.rows = make([dynamic]Parts_List_Row,app.allocator)
		list.next = make([dynamic]u32,app.allocator)
	} else if list.revision == vs.parts_revision && list.generation == generation &&
	          list.items == raw_data(vs.items) && list.components == raw_data(model.components) &&
	          list.bodies == len(model.bodies) && len(list.next) == total {
		return list.rows[:]
	}
	list.items, list.components = raw_data(vs.items), raw_data(model.components)
	list.revision, list.generation, list.bodies = vs.parts_revision, generation, len(model.bodies)
	resize(&list.rows,len(model.components))
	resize(&list.next,total)
	rows := list.rows[:]
	for comp, ci in model.components {
		rows[ci] = {component = ci, missing = int(comp.visible_qty)}
	}
	for body, bi in model.bodies {
		if int(body.component_idx) >= len(rows) { continue }
		row := &rows[body.component_idx]
		list.next[bi], row.first_body = row.first_body, u32(bi+1)
	}
	for &it,i in vs.items {
		if it.ephemeral { continue }
		if id := bom_component_id(vs, &it, model); id != max(u32) {
			row := &rows[id]
			if row.id_item == 0 && it.computed_id != "" { row.id_item = u32(i+1) }
			if it.host_sheet_id != FLAT_ITEM_NONE && !it.overhang_warn { row.missing -= 1 }
			list.next[list.bodies+i], row.first_item = row.first_item, u32(i+1)
		}
	}
	n := 0
	for comp, ci in model.components {
		if comp.flags & BRP0_COMP_FLAG_LEAF == 0 { continue }
		rows[n] = rows[ci]
		n += 1
	}
	resize(&list.rows,n)
	slice.sort_by(list.rows[:], proc(a, b: Parts_List_Row) -> bool {
		if a.missing == b.missing { return a.component < b.component }
		return a.missing > b.missing
	})
	return list.rows[:]
}

app_build_bom :: proc(app: ^App_State, panel: u32, model: ^BRP0_Model, query: string, width: f32) {
	ui := &app.ui
	rows := parts_list_rows(app, model)
	pattern := search_pattern(query)

	// Leave space for the component name even in a narrow dock.
	id_width := min(ui_em(ui, 4).value, width*0.14)
	qty_width := min(ui_em(ui, 5.5).value, width*0.26)
	sc := ui_make_box(ui, fmt.tprintf("###bom_%d", panel), {.Clip, .Scroll_Y, .Allow_Overflow_Y})
	sc.pref_size = {ui_fill(), ui_fill()}
	sc.child_layout_axis = .Y
	_ = ui_signal_from_box(ui, sc)
	ui_push_parent(ui, sc)
	defer ui_pop_parent(ui)
	// Filter before indexing the scroll range. Row keys still use component IDs.
	if query != "" {
		filtered := make([dynamic]Parts_List_Row,context.temp_allocator)
		for r in rows {
			if search_contains(pattern,brep_component_name(model,r.component)) { append(&filtered,r) }
		}
		rows = filtered[:]
	}
	stride := ui_em(ui,1.65).value+sc.gap
	height := rect_height(sc.rect)
	if height <= 0 { height = ui.input.viewport_h }
	first := clamp(int(sc.view_off_y/stride)-1,0,len(rows))
	end := clamp(int((sc.view_off_y+height)/stride)+2,first+1,len(rows)+1)
	win := Vector_Row_Window{stride=stride,skipped=first}
	vector_flush_skipped(ui,&win)
	defer {
		win.skipped = len(rows)+1-end
		vector_flush_skipped(ui,&win)
	}
	for index in first ..< end {
		header := index == 0
		part := Parts_List_Row{component = -1}
		if !header { part = rows[index-1] }
		ci := part.component
		i := ci+1
		cells := [4]string{"Component", "ID", "Original", "Arranged"}
		if !header {
			name := brep_component_name(model, ci)
			original := int(model.components[ci].visible_qty)
			id := part.id_item > 0 ? app.vector_space.items[part.id_item-1].computed_id : "-"
			cells = {name, id, fmt.tprintf("%d", original), fmt.tprintf("%d", original-part.missing)}
		}
		row := ui_make_box(ui, fmt.tprintf("###bom_row_%d_%d", panel, i), {.Clip, .Draw_Background})
		row.pref_size = {ui_pct(1, 1), ui_em(ui, 1.65, 1)}
		row.child_layout_axis = .X
		if !header {
			row.flags += {.Clickable, .Draw_Hot_Effects, .Draw_Active_Effects}
			row.bg_color = parts_list_selected(app,part) ? ui_theme_color(ui, .Selected) : 0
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
			cell.pref_size[0] = col == 0 ? ui_fill() : ui_px(col == 1 ? id_width : qty_width)
			cell.text_align_center = col != 0
		}
		ui_pop_parent(ui)
	}
}

instr_outliner :: proc(app: ^App_State, panel: u32, snap: ^Render_Snapshot, query: string) {
	if snap == nil { return }
	instr_prepare(app,snap)
	pattern := search_pattern(query)
	ui,s,m := &app.ui,&app.instr,&snap.model
	tree := len(m.nodes) > 0
	count := tree ? len(m.nodes) : len(m.bodies)
	resize(&s.collapsed,count)
	sc := ui_make_box(ui,fmt.tprintf("###instructions_tree_%d",panel),{.Clickable,.Clip,.Scroll_Y,.Allow_Overflow_Y})
	sc.pref_size = {ui_pct(1,0),ui_pct(1,0)}
	sc.child_layout_axis = .Y
	_ = ui_signal_from_box(ui,sc)
	ui_push_parent(ui,sc)
	defer ui_pop_parent(ui)
	win := Vector_Row_Window{stride=ui_em(ui,1.62).value,height=max(rect_height(sc.rect),ui.input.viewport_h),y= -sc.view_off_y}
	Stats :: struct { total,visible,selected,ghost: int }
	stats := make([]Stats,count,context.temp_allocator)
	view := instr_work_view(app)
	for key,i in s.keys {
		if brep_body_is_flat_only(m,u32(i)) { continue }
		o,_ := instr_override(s,view.id,key)
		n := tree ? int(m.bodies[i].node_idx) : i
		for depth := 0; n < count && depth < count; depth += 1 {
			stats[n].total += 1
			if o.visibility != BODY_FLAG_HIDDEN { stats[n].visible += 1 }
			if o.visibility == 1024 { stats[n].ghost += 1 }
			if app.selected_parts[i] { stats[n].selected += 1 }
			if !tree { break }
			n = int(m.nodes[n].parent_node)
		}
	}
	for st,i in stats {
		if st.total == 0 { continue }
		name: string
		depth := 0
		branch := false
		if tree {
			node := m.nodes[i]
			depth = int(node.depth)
			branch = node.flags & BRP0_NODE_FLAG_LEAF == 0
			hidden := false
			parent := int(node.parent_node)
			for j := 0; j < count && parent < count && query == ""; j += 1 {
				if s.collapsed[parent] { hidden = true; break }
				parent = int(m.nodes[parent].parent_node)
			}
			if hidden { continue }
			name = brep_node_name(m,i)
		} else { name = brep_body_name(m,i) }
		if query != "" && !search_contains(pattern,name) { continue }
		win.y += win.stride
		if win.y < -win.stride || win.y > win.height+2*win.stride { win.skipped += 1; continue }
		vector_flush_skipped(ui,&win)
		row := ui_make_box(ui,fmt.tprintf("###instr_row_%d_%d",panel,i),{.Clickable,.Draw_Background,.Clip})
		row.pref_size = {ui_pct(1,0),ui_px(win.stride,1)}
		row.child_layout_axis = .X
		row.padding = {math.round(ui.font_size*0.35),0}
		sig := ui_signal_from_box(ui,row)
		if st.selected > 0 || sig.hovering { row.bg_color = ui_apply_alpha(ui_theme_color(ui,.Border_Focused),st.selected > 0 ? 0.76 : 0.9) }
		ui_push_parent(ui,row)
		fg := ui_theme_color(ui,st.visible == 0 || st.ghost == st.total ? .Text_Muted : .Text)
		indent := ui_make_box(ui,"",{})
		indent.pref_size[0] = ui_px(f32(depth)*ui.font_size,1)
		ch := ui_icon_box(ui,fmt.tprintf("###instr_fold_%d_%d",panel,i),!branch ? .None : s.collapsed[i] ? .Chevron_Right : .Chevron_Down,fg,ui.font_size)
		_ = ui_icon_box(ui,fmt.tprintf("###instr_kind_%d_%d",panel,i),branch ? .Assembly : .Cube,fg,ui.font_size*1.4)
		label := ui_make_box(ui,fmt.tprintf("%s###instr_name_%d_%d",name,panel,i),{.Draw_Text,.Clip})
		label.pref_size = {ui_pct(1,0),ui_pct(1,0)}
		label.text_color = fg
		icon := st.visible == 0 ? UI_Icon.Eye_Off : st.visible < st.total || st.ghost > 0 ? UI_Icon.Eye_Mixed : UI_Icon.Eye
		eye := ui_icon_box(ui,fmt.tprintf("###instr_eye_%d_%d",panel,i),icon,fg,ui.font_size*1.6,ui.font_size*1.15)
		ui_pop_parent(ui)
		if sig.clicked {
			if rect_contains(eye.rect,ui.input.mouse_pos) { app_push_command(app,Cmd_Instr{action=.Tree_Toggle,id=u32(i)}) }
			else if branch && rect_contains(ch.rect,ui.input.mouse_pos) { s.collapsed[i] = !s.collapsed[i] }
			else { app_push_command(app,Cmd_Instr{action=.Tree_Select,id=u32(i),add=ui.input.ctrl,span=ui.input.shift}) }
		}
	}
	vector_flush_skipped(ui,&win)
}

instr_axis_guide :: proc(app: ^App_State, area: Rect) {
	e := &app.instr.edit
	if e.canvas || e.mode == .None || e.axis == 0 || e.picking_normal || rect_height(area) <= 0 || rect_width(area) <= 0 { return }
	ui := &app.ui
	cam := instr_viewport_camera(instr_work_view(app),area)
	vp,_,_,_ := camera_view_proj(cam,rect_width(area)/rect_height(area))
	a := camera_project_point(vp,area,Vec3(e.pivot))
	roles := [4]UI_Theme_Tag{.Axis_X,.Axis_Y,.Axis_Z,.Axis_Normal}
	for role,i in roles {
		if e.plane {
			if i == 3 || u32(i+1) == e.axis { continue }
		} else if u32(i+1) != min(e.axis,4) { continue }
		dir := e.plane ? e.guide_axes[i] : e.guide
		if dir == {} { continue }
		d := camera_project_point(vp,area,Vec3(e.pivot+dir*f64(camera_ortho_half_height(cam))))-a
		length := math.sqrt(d.x*d.x+d.y*d.y)
		q := UI_Quad{rect={area.x0,area.y0,area.x1,area.y1},clip_rect={area.x0,area.y0,area.x1,area.y1},
		             color=ui_apply_alpha(ui_theme_color(ui,role),0.24),flags_border=16}
		if length < 0.01 {
			q.flags_border,q.corner_radius,q.uv_rect = 32,5,{a.x,a.y,0,2*math.PI}
		} else {
			d *= (rect_width(area)+rect_height(area)+math.abs(a.x-area.x0)+math.abs(a.y-area.y0))/length
			q.uv_rect = {a.x-d.x,a.y-d.y,a.x+d.x,a.y+d.y}
		}
		ui_push_quad(&ui.draw_list,q)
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
	pattern := search_pattern(search_query)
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
	case .Design_Space, .Step_3D:
		if uninit_or_loading {
			if app.async_load.in_flight {
				ui_emit_loading_bar(ui, view_rect)
			}
			return
		}
		ui.design_rect = view_rect
		if kind == .Step_3D { instr_axis_guide(app,view_rect) }
		if kind == .Step_3D && !instr_draft(&app.instr) {
			r := instr_frame_rect(instr_work_view(app),view_rect)
			ui_push_quad(&ui.draw_list,{rect={r.x0,r.y0,r.x1,r.y1},clip_rect={view_rect.x0,view_rect.y0,view_rect.x1,view_rect.y1},
			                           border_color=ui_apply_alpha(ui_theme_color(ui,.Text_Muted),0.3),flags_border=1<<20})
		}
		ui.has_design_rect = rect_width(ui.design_rect) > 0 && rect_height(ui.design_rect) > 0

	case .Vector_Space:
		// Always render Vector Space immediately (initial 12x12" Sheet A + Label A visible on Frame 1)
		ui.vector_rect = view_rect
		ui.has_vector_rect = true
		vs := &app.vector_space
		step_mm: f32 = 20.0
		for step_mm * vs.zoom < 18.0 { step_mm *= 2.0 }
		for step_mm * vs.zoom > 44.0 && step_mm > 2.5 { step_mm *= 0.5 }
		origin_px := vector_mm_to_screen(vs, view_rect, {0, 0})
		ui_push_bullet_grid(ui, view_rect, origin_px, step_mm * vs.zoom, 1.1, pack_rgba8(60, 65, 76, 190))

	case .Instructions_Canvas:
		if !app.async_load.in_flight { instr_canvas(app,panel_id,view_rect); return }
		label := "Open a model to begin"

		_ = ui_label(ui, fmt.tprintf("%s###instructions_%d", label, panel_id), true)

	case .BOM:
		if uninit_or_loading {
			_ = ui_label(ui, fmt.tprintf("No components###bom_empty_%d", panel_id), true)
			return
		}
		app_build_bom(app, panel_id, &snap.model, search_query, rect_width(view_rect))

	case .Outliner:
		if app.async_load.in_flight {
			ui_emit_loading_bar(ui, view_rect)
			return
		}
		if app.studio == .Instructions { instr_outliner(app,panel_id,snap,search_query); return }
		outliner_header(app,panel_id,rect_width(view_rect))
		o := outliner_project(app,search_query)
		searching := search_query != "" || outliner_searching(o)
		sc := ui_make_box(ui, fmt.tprintf("###outliner_sc_%d", panel_id), {.Clickable, .Clip, .Scroll_Y, .Allow_Overflow_Y})
		sc.pref_size = {ui_pct(1.0, 0.0), ui_pct(1.0, 0.0)}
		sc.child_layout_axis = .Y
		sc.pref_size[1] = ui_fill()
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
		if !app.outliner_design_collapsed || searching {
			if snap != nil {
				tree := diff_tree(app)
				filter := app.diff.active && app.diff.mode == .Changes_Only && app.pending_update == nil
				if app.diff.active && app.pending_update == nil {
					if ui_icon_button(ui, filter ? "Show full tree###tree_filter" : "Changes only###tree_filter", .Warning, filter, false, false).clicked {
						app_push_command(app, Cmd_Set_Diff_Mode{mode = filter ? .Overlay : .Changes_Only})
					}
					app_removed_rows(app, tree, -1, 0, panel_id, pattern)
				}
				if len(snap.model.nodes) > 0 {
					// BRP0 parents precede their children. Bits denote selected and
					// unselected visible leaves respectively. Hidden leaves contribute neither.
					if !o.selection_valid || len(o.leaves) != len(snap.model.nodes) || app.diff.active {
						resize(&o.leaves,len(snap.model.nodes))
						for &v in o.leaves { v = 0 }
						leaves := o.leaves[:]
						for i := len(leaves)-1; i >= 0; i -= 1 {
							n := snap.model.nodes[i]
							b := n.display_body_id
							if n.flags & BRP0_NODE_FLAG_LEAF != 0 && b != max(u32) && !app_is_body_hidden_in_design(app,b) {
								leaves[i] |= int(b) < len(app.selected_parts) && app.selected_parts[b] ? 1 : 2
							}
							if n.parent_node != max(u32) { leaves[n.parent_node] |= leaves[i] }
						}
						o.selection_valid = true
					}
					leaves := o.leaves[:]
					first,end := outliner_window(ui,sc,len(o.design),app.diff.active)
					defer outliner_gap(ui,len(o.design)-end)
					for k in first..<end {
						ni := o.design[k].index
						node := snap.model.nodes[ni]
						nname := brep_node_name(&snap.model, ni)
						pending := ni < len(tree.pending) ? tree.pending[ni] : 0
						if filter && pending == 0 { continue }
						is_find_cur := len(search_query) > 0 && k == search_sel_idx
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
							is_sel = is_sel || leaves[ni] == 1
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
						row.pref_size = {ui_pct(1.0, 0.0), ui_em(ui,OUTLINE_EM,1)}
						row.child_layout_axis = .X
						row.padding = {math.round(ui.font_size * (0.4 + f32(node.depth) * 0.95)), 0}
						row.gap = math.round(ui.font_size * 0.3)
						row.bg_color = outliner_background(ui,is_sel,k)
						row.hot_bg_color = is_sel ? ui_theme_color(ui, .Selected) : ui_theme_color(ui, .Button_Hot)
						row.active_bg_color = ui_theme_color(ui, .Button_Active)
						row.corner_radius = 0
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
							collapsed := !searching && !filter && ni < len(app.outliner_collapsed) && app.outliner_collapsed[ni]
							_ = ui_icon_box(ui, fmt.tprintf("###out_chv_%d_%d", panel_id, ni), collapsed ? .Chevron_Right : .Chevron_Down, ui_theme_color(ui, .Text_Muted), math.round(ui.font_size * 0.85), math.round(ui.font_size * 0.68))
						} else if node.depth > 0 {
							sp_in := ui_make_box(ui, "", {})
							sp_in.pref_size = {ui_px(math.round(ui.font_size * 0.45), 1.0), ui_pct(1.0, 0.0)}
						}
						_ = ui_icon_box(ui, fmt.tprintf("###out_ic_%d_%d", panel_id, ni), row_icon, icon_col, math.round(ui.font_size * 1.05), math.round(ui.font_size * 0.82))
						nlbl := ui_make_box(ui, fmt.tprintf("%s###out_nt_%d_%d", nname, panel_id, ni), {.Draw_Text, .Clip})
						nlbl.pref_size = {ui_text_dim(0, 0.2), ui_pct(1.0, 0.0)}
						nlbl.text_color = txt_col
						eye := false
						if pending == 0 {
							eye = outliner_cells(app,row,nlbl,outline_cells(app,false,ni),is_hidden || !is_leaf && leaves[ni] == 0 ? .Eye_Off : .Eye)
						}
						if pending > 0 && (!is_leaf || rect_width(row.rect) >= ui.font_size*14) {
							ui_spacer(ui)
							if v := tree.change[ni]; v > 0 {
								label, fg, _ := app_diff_conflict_visuals(ui, app.diff.changes[v-1])
								_ = ui_badge(ui, fmt.tprintf("%s###change_%d_%d", label, panel_id, ni), fg)
							} else {
								_ = ui_badge(ui, fmt.tprintf("%d###count_%d_%d", pending, panel_id, ni), ui_theme_color(ui, .Text))
							}
						}
						ui_pop_parent(ui)
						if pending > 0 && app.pending_update == nil && !is_leaf && (filter || ni >= len(app.outliner_collapsed) || !app.outliner_collapsed[ni]) {
							actions := ui_make_box(ui, fmt.tprintf("###branch_actions_%d_%d", panel_id, ni), {})
							actions.pref_size = {ui_pct(1,0), ui_children_sum(1)}
							actions.child_layout_axis = .X
							ui_push_parent(ui, actions)
							for title, action in ([2]string{"Accept safe", "Reject"}) {
								btn := ui_icon_button(ui, fmt.tprintf("%s###review_%d_%d_%d", title, panel_id, ni, action), .None, false, false, false)
								btn.box.pref_size[0] = ui_pct(0.5,0)
								if btn.clicked {
									if action == 0 { app_push_command(app, Cmd_Review_Branch{node = ni}) } else { app_push_command(app, Cmd_Reject_Changes{node = ni}) }
								}
							}
							ui_pop_parent(ui)
							app_removed_rows(app, tree, ni, int(node.depth)+1, panel_id, pattern)
						}

						if sig.hovering {
							if is_leaf && node.display_body_id != max(u32) {
								app.hovered_body = node.display_body_id
							}
							item_hit = true
						}
						if sig.clicked {
							item_hit = true
							if eye {
								app_push_command(app,Cmd_Row_Visibility{id=u32(ni),source=.Node})
							} else if !is_leaf && ni < len(app.outliner_collapsed) && ui.input.mouse_pos.x < sig.box.rect.x0 + sig.box.padding[0] + ui.font_size * 1.35 {
								app.outliner_collapsed[ni] = !app.outliner_collapsed[ni]
								o.valid = false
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
					first,end := outliner_window(ui,sc,len(o.design))
					defer outliner_gap(ui,len(o.design)-end)
					for k in first..<end {
						bi := o.design[k].index
						name := brep_body_name(&snap.model,bi)
						is_find_cur := search_query != "" && k == search_sel_idx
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
						row.pref_size = {ui_pct(1.0, 0.0), ui_em(ui,OUTLINE_EM,1)}
						row.child_layout_axis = .X
						row.padding = {math.round(ui.font_size * 0.45), 2}
						row.gap = math.round(ui.font_size * 0.35)
						row.bg_color = outliner_background(ui,is_sel,k)
						row.hot_bg_color = is_sel ? ui_theme_color(ui, .Selected) : ui_theme_color(ui, .Button_Hot)
						row.active_bg_color = ui_theme_color(ui, .Button_Active)
						row.corner_radius = 0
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
						eye := outliner_cells(app,row,nlbl,outline_cells(app,false,bi),is_hidden ? .Eye_Off : .Eye)
						ui_pop_parent(ui)
						if sig.hovering {
							app.hovered_body = u32(bi)
							item_hit = true
						}
						if sig.clicked {
							item_hit = true
							if eye { app_push_command(app,Cmd_Row_Visibility{id=u32(bi),source=.Body}) }
							else { app_push_command(app, Cmd_Select_Part{body_id = u32(bi), additive = ui.input.ctrl || ui.input.shift}) }
						}
					}
				}
			} else {
				_ = ui_label(ui, "No model loaded###out_empty_3d", true, 1.3)
			}
		}

		vs_sig := ui_collapsible_section_header(ui, fmt.tprintf("out_vs_hdr_%d", panel_id), "ARRANGE", app.outliner_vector_collapsed, .Sheet)
		if vs_sig.hovering { item_hit = true }
		if vs_sig.clicked {
			item_hit = true
			app_push_command(app, Cmd_Toggle_Outliner_Section{section = .Vector_Space})
		}

		if !app.outliner_vector_collapsed || searching {
			app_emit_vec_outliner(app,panel_id,sc,o.arranged[:],searching,&item_hit)
			if len(o.loose) > 0 {
				collapsed := !searching && app_vec_outliner_is_collapsed(app, 0)
				sig := ui_collapsible_section_header(ui, fmt.tprintf("out_loose_%d", panel_id), "Unassigned Parts", collapsed, .Flat_Part)
				if sig.hovering || sig.clicked { item_hit = true }
				if sig.clicked { app_push_command(app, Cmd_Toggle_Vector_Branch{item_id = 0}) }
				if !collapsed {
					app_emit_vec_outliner(app,panel_id,sc,o.loose[:],searching,&item_hit)
				}
			}
		}
		ui_pop_parent(ui)
		if sc_sig.clicked && !item_hit && !ui.input.ctrl && app.palette.kind == .None && !ui.drag_tab.active && !app.kb_insert.active {
			app_push_command(app, Cmd_Clear_Selection{})
		}

	case .Inspector:
		if app.studio == .Instructions { instr_panel(app,panel_id); return }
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
				box.pref_size = {width,ui_px(12+3*(math.ceil(ui.font.line_height)+2),1)}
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
				if sig.released {
					app_preview_clear(app)
					app_push_command(app, inspector_scrub_command(&app.inspector_edit))
				}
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

		summary := app_selection(app)
		if app.vec_transform_active && !app.preview.gpu_active || app.vec_align.active {
			summary.numbers = {}
			clear(&summary.frames)
		}
		refresh := !summary.details_ready
		summary.details_ready = true
		sel_it: ^Flat_Item
		sel_curve: ^Art_Curve
		if summary.first >= 0 { sel_it = &app.vector_space.items[summary.first] }
		if summary.first_curve >= 0 { sel_curve = &app.vector_space.curves[summary.first_curve] }
		sel_cnt := summary.sel_cnt
		same_kind := summary.same_kind
		same_group := summary.same_group
		has_group := summary.has_group
		mixed_parent := summary.mixed_parent
		mixed_anchor := summary.mixed_anchor
		if app.draw.tool == .Off {
			if n := app_selected_part_count(app); n > 0 && snap != nil {
				ui_section_header(ui,fmt.tprintf("selected_3d_%d",panel_id),"3D",fmt.tprintf("%d selected",n),.Cube)
				if n == 1 {
					for body,i in snap.model.bodies {
						if !app.selected_parts[i] { continue }
						_ = ui_label(ui,fmt.tprintf("%s###body_%d",brep_body_name(&snap.model,i),panel_id),false,1.4)
						if ci := int(body.component_idx); ci < len(snap.comp_analysis) {
							a := snap.comp_analysis[ci]
							info := a.lay_flattable ? fmt.tprintf("Thickness   %g mm",a.thickness_mm) : "Cannot lay flat"
							_ = ui_label(ui,fmt.tprintf("%s###plate_%d",info,panel_id),true,1.4)
						}
						break
					}
				}
			}
		}
		if sel_it != nil || sel_curve != nil {
			{
				cid := sel_it != nil ? flat_item_computed_id(sel_it) : ""
				sel_id := sel_it != nil ? sel_it.id : sel_curve.id
				h_icon := UI_Icon.Flat_Part
				h_ic_col := ui_theme_color(ui, .Text)
				h_title := ""
				if sel_it != nil {
					h_title = flat_item_name(&app.vector_space, sel_it)
					switch sel_it.kind {
					case .Sheet: h_icon = .Sheet; h_title = "Sheet"
					case .Part:  h_icon = .Flat_Part
					case .Label: h_icon = .Tag; h_title = "Label"
					case .Group: h_icon = .Assembly
					}
				} else {
					h_title = fmt.tprintf("%v %d", sel_curve.kind, sel_curve.id)
				}
				badge_txt := cid
				if sel_cnt > 1 {
					h_title = "Selection"
					h_icon = .Assembly
					badge_txt = fmt.tprintf("%d items", sel_cnt)
				}

				if sel_cnt == 1 && sel_it != nil && sel_it.kind == .Group {
					if refresh {
						items,curves := group_contents(&app.vector_space,sel_it.id)
						summary.members = len(items)+len(curves)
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
					_ = ui_badge(ui, fmt.tprintf("%s###insp_hid_%d", badge_txt, panel_id), ui_theme_color(ui, .Text))
					ui_pop_parent(ui)
				}
				ui_pop_parent(ui)

				if !has_group && .Movable in summary.all_capabilities {
					ui_section_header(ui, fmt.tprintf("insp_tr_h_%d", panel_id), "POSITION", "mm")
					_ = ui_card_begin(ui, fmt.tprintf("###insp_tr_card_%d", panel_id))
					{
						insp_pair(app, panel_id, sel_id, false)
						insp_field_row(app, panel_id, sel_id, .Rot_Deg, "Rotation (deg)")
					}
					ui_pop_parent(ui)
				}

				if same_kind && sel_it != nil {
				switch sel_it.kind {
				case .Group:
				case .Sheet:
					ui_section_header(ui, fmt.tprintf("insp_sh_h_%d", panel_id), "SHEET SIZE", "mm", .Sheet)
					_ = ui_card_begin(ui, fmt.tprintf("###insp_sh_card_%d", panel_id))
					{
						if sel_cnt == 1 { insp_field_row(app, panel_id, sel_it.id, .Sheet_ID, "Sheet ID", cid) }
						insp_pair(app, panel_id, sel_it.id, true)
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
						sz := flat_item_local_size_mm(&app.vector_space,sel_it)
						summary.instances = sel_it.instances
						for i in summary.item_slots {
							it := &app.vector_space.items[i]
							if it.host_sheet_id != sel_it.host_sheet_id { summary.mixed_host = true }
							summary.mixed_side = summary.mixed_side || it.flipped_side != sel_it.flipped_side
							summary.mixed_size = summary.mixed_size || it.proj_id != sel_it.proj_id && flat_item_local_size_mm(&app.vector_space,it) != sz
						}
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
						if .Flippable in summary.all_capabilities {
							insp_kv_row(ui, fmt.tprintf("###insp_pi_%d", panel_id), "Side", mixed_side ? "Mixed" : (sel_it.flipped_side ? "Flipped (Back)" : "Front"))
						}
						insp_kv_row(ui, fmt.tprintf("###insp_pb_%d", panel_id), "Size", mixed_size ? "Mixed" : fmt.tprintf("%.1f x %.1f mm", sz.x, sz.y))
						insp_kv_row(ui, fmt.tprintf("###insp_pl_%d", panel_id), "Layers", !same_group ? "By part" : fmt.tprintf("Cut, Engr:%d, Score:%d", engr_cnt, score_cnt), ui_theme_color(ui, .Text_Muted))
						if same_group && inst_cnt > 1 {
							insp_kv_row(ui, fmt.tprintf("###insp_pins_%d", panel_id), "Instances", fmt.tprintf("%d copies", inst_cnt), ui_theme_color(ui, .Text_Muted))
						}
					}
					ui_pop_parent(ui)

					if sel_cnt == 1 && sel_it.overhang_warn {
						_ = ui_card_begin(ui, fmt.tprintf("###insp_ov_card_%d", panel_id))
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
						picker.box.bg_color = open ? ui_theme_color(ui,.Selected) : 0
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
							style.box.bg_color = active ? ui_theme_color(ui,.Selected) : 0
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
							align.box.bg_color = active ? ui_theme_color(ui,.Selected) : 0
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
			if app.draw.tool == .Off { slot_scroll = inspector_slot_list(app,panel_id,sc) }
		}
		if app.draw.tool == .Off && (app.vector_space.effect_id != 0 || summary.has_parts) {
			slot_scroll = inspector_slot_list(app,panel_id,sc,tabs=true) || slot_scroll
			slot_scroll = inspector_slot_list(app,panel_id,sc,notches=true) || slot_scroll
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
		sc.pref_size = {ui_pct(1, 0), ui_pct(1, 0)}
		sc.child_layout_axis = .Y
		sc.padding = {math.round(ui.font_size * 0.45), math.round(ui.font_size * 0.4)}
		sc.gap = 2
		_ = ui_signal_from_box(ui, sc)
		ui_push_parent(ui, sc)
		defer ui_pop_parent(ui)
		mouse := ui.input.mouse_pos
		if !rect_contains(sc.rect, mouse) { ui.input.mouse_pos = {-10000, -10000} }
		defer ui.input.mouse_pos = mouse
		d := &app.diff
		if !d.active || len(d.changes) == 0 {
			_ = ui_label(ui, fmt.tprintf("No changes###df_none_%d", panel_id), true)
			return
		}

		width := rect_width(view_rect) - 2*sc.padding.x
		used: f32
		modes := [4]string{"Overlay", "Old", "New", "Changes"}
		for mode, i in ([4]Diff_Mode{.Overlay, .Old_Only, .New_Only, .Changes_Only}) {
			label := modes[i]
			if diff_button(ui, width, &used, fmt.tprintf("%s###ds_dm_%d_%d", label, panel_id, mode), d.mode == mode) {
				app_push_command(app, Cmd_Set_Diff_Mode{mode})
			}
		}
		ui_divider(ui, fmt.tprintf("###df_head_%d", panel_id))

		active := clamp(d.active_change, 0, len(d.changes)-1)
		matches, safe := 0, 0
		needs_review := false
		// Search includes reviewed changes in the same order as pane navigation.
		for pass in 0..<2 {
			if pass == 1 {
				reviewed := len(d.changes) - d.unresolved_count
				if reviewed == 0 || search_query != "" { break }
				toggle := ui_collapsible_section_header(ui, fmt.tprintf("df_reviewed_%d", panel_id),
					fmt.tprintf("Reviewed (%d)", reviewed), !sc.expanded)
				if toggle.clicked { sc.expanded = !sc.expanded; ui.animating = true }
				if !sc.expanded { break }
			}
			for ch, ci in d.changes {
				resolved := ch.resolution != .Pending
				if search_query == "" && resolved != (pass == 1) { continue }
				if !resolved {
					if diff_accept_safe(ch) { safe += 1 }
					if ch.conflict == .Missing_Part || ch.conflict == .Became_Non_Flat || .Quantity in ch.reasons { needs_review = true }
				}
				if !search_contains(pattern,ch.name) { continue }
				matches += 1
				selected := ci == active
				status, color, icon := app_diff_conflict_visuals(ui, ch)
				key := fmt.tprintf("%d_%d", panel_id, ci)
				item := ui_list_item(ui, fmt.tprintf("###df_ch_%s", key), selected)
				row := item.box
				row.padding.x = math.round(ui.font_size * 0.4)
				row.gap = math.round(ui.font_size * 0.35)
				ui_push_parent(ui, row)
				compact := width < ui.font_size * 10
				if !compact { _ = ui_icon_box(ui, fmt.tprintf("###df_ic_%s", key), icon, color, math.round(ui.font_size)) }
				name := ui_make_box(ui, fmt.tprintf("###df_nm_%s", key), {.Draw_Text, .Clip})
				name.label = strings.clone(ch.name, arena_allocator(&ui.frame_arena))
				name.pref_size = {ui_pct(1, 0), ui_pct(1, 0)}
				if resolved && !selected { name.text_color = ui_theme_color(ui, .Text_Muted) }
				tag := ui_make_box(ui, fmt.tprintf("%s###df_bg_%s", status, key), {.Draw_Text})
				tag.text_color = color
				tag.pref_size = {ui_text_dim(0, 1), ui_pct(1, 0)}
				if compact {
					row.child_layout_axis = .Y
					row.pref_size.y = ui_em(ui, 2.9)
					row.gap = 0
					name.pref_size.y, tag.pref_size.y = ui_pct(0.5, 0), ui_pct(0.5, 0)
				}
				ui_pop_parent(ui)
				if item.clicked {
					app_push_command(app, Cmd_Select_Diff_Change{index = ci})
				}

				if selected {
					group := ui_make_box(ui, fmt.tprintf("###df_active_%s", key), {})
					group.pref_size = {ui_pct(1, 0), ui_children_sum(1)}
					group.child_layout_axis = .Y
					group.gap = 2
					was_expanded := group.expanded
					if !resolved {
						group.padding.y = 3
						if width >= ui.font_size*15 { group.padding.x = math.round(ui.font_size*1.4) }
						ui_push_parent(ui, group)
						app_build_diff_solver_actions(app, ci, ch, panel_id, width - 2*group.padding.x, status)
						ui_pop_parent(ui)
					}
					// Reveal the selection once, including any wrapped actions.
					if group.rect == {} || group.expanded != was_expanded {
						top := sc.padding.y
						for b := sc.first; b != row; b = b.next { top += b.pref_size.y.value + sc.gap }
						bottom := top + row.pref_size.y.value + sc.gap + 2*group.padding.y
						for b := group.first; b != nil; b = b.next { bottom += b.pref_size.y.value + group.gap }
						sc.view_off_target_y = clamp_f32(sc.view_off_target_y, clamp_f32(bottom-rect_height(view_rect), 0, top), top)
						if sc.view_off_target_y != sc.view_off_y { ui.animating = true }
					}
				}
			}
		}
		if search_query != "" {
			if matches == 0 { _ = ui_label(ui, fmt.tprintf("No matches###df_empty_%d", panel_id), true) }
			return
		}

		// The baseline command drops missing flats and does not apply quantity edits.
		// Keep those decisions in the review until resolved.
		ui_divider(ui, fmt.tprintf("###ds_ftr_div_%d", panel_id))
		used = 0
		if !needs_review && d.unresolved_count != 1 {
			label := d.unresolved_count == 0 ? "Done" : "Accept all"
			if diff_button(ui, width, &used, fmt.tprintf("%s###ds_done_%d", label, panel_id), d.unresolved_count == 0) {
				app_push_command(app, Cmd_Accept_Diff{})
			}
		}
		if safe > 1 && (needs_review || safe < d.unresolved_count) &&
		   diff_button(ui, width, &used, fmt.tprintf("Accept safe (%d)###ds_safe_%d", safe, panel_id)) {
			for ch, ci in d.changes {
				if ch.resolution == .Pending && diff_accept_safe(ch) {
					app_push_command(app, Cmd_Resolve_Diff_Accept{change_idx = ci})
				}
			}
		}
		if app_update_checkpoint(app) != 0 && diff_button(ui, width, &used, fmt.tprintf("Reject update###ds_reject_%d", panel_id), danger = true) {
			app_push_command(app, Cmd_Reject_Update{})
		}

	case .Export_Log:
		hdr := ui_make_box(ui, fmt.tprintf("###log_hdr_%d", panel_id), {})
		hdr.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.55, 1.0)}
		hdr.child_layout_axis = .X
		hdr.padding = {math.round(ui.font_size * 0.55), math.round(ui.font_size * 0.25)}
		hdr.gap = 6
		ui_push_parent(ui, hdr)
		if lp := diag_get_log_path(); len(lp) > 0 {
			_ = ui_label(ui, fmt.tprintf("Log: %s###log_path_%d", filepath.base(lp), panel_id), true, 1.15)
		} else {
			_ = ui_label(ui, fmt.tprintf("Session Log (memory)###log_path_%d", panel_id), true, 1.15)
		}
		ui_spacer(ui)
		if ui_button(ui, fmt.tprintf("Save Dump###log_dump_%d", panel_id)).clicked {
			app_push_command(app, Cmd_Diag_Dump{include_minidump = true})
		}
		ui_pop_parent(ui)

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
			if search_contains(pattern,s) {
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
			_ = ui_badge(ui, fmt.tprintf("%d ver###ver_cnt_%d", len(app.versions.ids), panel_id), ui_theme_color(ui, .Text))
			act_str := (app.versions.active_id != 0) ? fmt.tprintf("v%d", app.versions.active_id) : "none"
			_ = ui_badge(ui, fmt.tprintf("cur: %s###ver_act_%d", act_str, panel_id), ui_theme_color(ui, .Diff_Added))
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
				if !search_contains(pattern,fmt.tprintf("v%d %s", vid, lbl)) { continue }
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

Pane_Frame :: struct {
	id: u32,
	rect: Rect,
	tab, plus, zoom: ^UI_Box,
	top, focused: bool,
}

// All three edges are known after layout. Leave the tab and zoom button
// open towards the body. Inactive panes don't draw a second divider.
draw_pane_frame :: proc(ui: ^UI_State, frame: Pane_Frame) {
	if frame.tab == nil || frame.zoom == nil { return }
	r,t,z := frame.rect,frame.tab.rect,frame.zoom.rect
	color := ui_theme_color(ui, frame.focused ? .Border_Focused : .Border)
	line :: proc(ui: ^UI_State, clip: Rect, color: u32, r: Rect) {
		if r.x1 <= r.x0 || r.y1 <= r.y0 { return }
		ui_push_quad(&ui.draw_list,{rect={r.x0,r.y0,r.x1,r.y1},
		             clip_rect={clip.x0,clip.y0,clip.x1,clip.y1},color=color})
	}
	seam := frame.top ? t.y1-1 : t.y0
	cap := frame.top ? r.y0 : r.y1-1
	line(ui,r,color,{r.x0,seam,t.x0,seam+1})
	line(ui,r,color,{t.x1,seam,z.x0,seam+1})
	for b in ([2]Rect{t,z}) {
		line(ui,r,color,{b.x0,b.y0,b.x0+1,b.y1})
		line(ui,r,color,{b.x1-1,b.y0,b.x1,b.y1})
		line(ui,r,color,{b.x0,cap,b.x1,cap+1})
	}
	if frame.focused {
		base := frame.top ? r.y1-1 : r.y0
		y0,y1 := min(base,seam),max(base,seam)+1
		line(ui,r,color,{r.x0,y0,r.x0+1,y1})
		line(ui,r,color,{r.x1-1,y0,r.x1,y1})
		line(ui,r,color,{r.x0,base,r.x1,base+1})
	}
}

// Compute each shared boundary once. Splitters, content and tab controls use
// the same rounded coordinates while the layout settles.
layout_panels :: proc(app: ^App_State, panel_id: u32, content_rect: Rect, rects: ^[PANEL_POOL_MAX]Rect, zoom := PANEL_NULL) {
	pt,ui := app.panels,&app.ui
	if panel_is_leaf(pt,panel_id) { return }
	n := &pt.nodes[panel_id]
	panel_rect := rects[panel_id]
	// Expand by moving the existing boundaries. Reversing the transition
	// reuses their current positions and leaves the saved split ratios intact.
	branch := zoom
	if branch == panel_id { branch = PANEL_NULL }
	for branch != PANEL_NULL && pt.nodes[branch].parent != panel_id {
		branch = pt.nodes[branch].parent
	}
	prev := panel_rect
	pct := f32(0)
	for cid := n.first; cid != PANEL_NULL; cid = pt.nodes[cid].next {
		child := &pt.nodes[cid]
		if branch == PANEL_NULL { pct += child.pct_of_parent }
		else if cid == branch { pct = 1 }
		r := prev
		if child.next != PANEL_NULL {
			key := fmt.tprintf("split_%d_%d", cid, child.next)
			resizing := ui.active_key == fnv64a_str(key)
			// Hold the target under a press through release. A dragged splitter
			// itself tracks the pointer without easing.
			hold := ui.input.mouse_left_dn || ui.active_key != 0 && (ui.input.mouse_left || ui.input.mouse_left_up)
			pos := ui_anim(ui,fmt.tprintf("split_pos_%d_%s",app.studio,key),pct,pct,hold ? 0 : 64,snap=resizing)
			if n.split_axis == .X {
				r.x1 = clamp(math.round(panel_rect.x0 + pos*rect_width(panel_rect)),prev.x0,prev.x1)
				prev.x0 = r.x1
			} else {
				r.y1 = clamp(math.round(panel_rect.y0 + pos*rect_height(panel_rect)),prev.y0,prev.y1)
				prev.y0 = r.y1
			}
		}
		rects[cid] = r
	}
	if branch != PANEL_NULL {
		layout_panels(app,branch,content_rect,rects,zoom)
		return
	}
	hit_half := max(f32(4.0), math.round(ui.font_size / 3.0))

	for cid := n.first; cid != PANEL_NULL && pt.nodes[cid].next != PANEL_NULL; cid = pt.nodes[cid].next {
		min_child := cid
		max_child := pt.nodes[cid].next
		r_min, r_max := rects[min_child], rects[max_child]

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
		sbox.rect = b_rect
		sig := ui_signal_from_box(ui, sbox)
		if n.split_axis == .X || sig.hovering || sig.dragging {
			line := ui_make_box(ui, "", {.Floating_X, .Floating_Y, .Draw_Background})
			line.fixed_pos = {r_min.x0-content_rect.x0,r_min.y0-content_rect.y0}
			if n.split_axis == .X {
				line.fixed_pos.x += rect_width(r_min)
				line.pref_size = {ui_px(1),ui_px(rect_height(panel_rect))}
			} else {
				line.fixed_pos.y += rect_height(r_min)
				line.pref_size = {ui_px(rect_width(panel_rect)),ui_px(1)}
			}
			line.bg_color = ui_theme_color(ui, sig.hovering || sig.dragging ? .Border_Focused : .Border)
		}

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
		layout_panels(app, cid, content_rect, rects)
	}
}

view_kind_icon :: proc(kind: View_Kind) -> UI_Icon {
	switch kind {
	case .Design_Space, .Step_3D: return .Cube
	case .Vector_Space: return .Layout
	case .Outliner: return .Tree
	case .Inspector: return .Sliders
	case .Versions: return .History
	case .BOM, .Profiler: return .Table
	case .Diff_Inspector: return .Diff
	case .Instructions_Canvas, .Export_Log: return .Sheet
	}
	return .None
}

chrome_button :: proc(ui: ^UI_State, key: string, icon: UI_Icon, width: f32, titlebar := false) -> UI_Signal {
	b := ui_icon_box(ui, key, icon, ui_theme_color(ui, .Text_Muted), width, ui_chrome(ui).icon)
	b.flags += {.Clickable, .Draw_Background, .Draw_Hot_Effects, .Draw_Active_Effects}
	b.hot_bg_color = ui_theme_color(ui, .Button_Hot)
	b.active_bg_color = ui_theme_color(ui, .Button_Active)
	b.hover_cursor = .Hand
	if titlebar {
		ui_register_titlebar_hit(ui, b.rect)
		if icon == .Close {
			b.hot_bg_color = ui_theme_color(ui, .Diff_Removed_Bg)
			b.active_bg_color = pack_rgba8(140, 28, 36, 255)
		}
	}
	sig := ui_signal_from_box(ui, b)
	if sig.hovering { b.text_color = ui_theme_color(ui, .Text) }
	return sig
}

app_build_panel_tree_ui :: proc(app: ^App_State, content_box: ^UI_Box) {
	ui := &app.ui
	pt := app.panels
	bar := ui_chrome(ui).bar
	content_rect := Rect{0, bar, ui.input.viewport_w, ui.input.viewport_h - bar}
	ui.content_rect = content_rect

	active_root := panel_visible_root(pt)
	overlay_open := app.palette.kind != .None || app.kb_insert.active || app.flat_prompt.active || (app.diff.relink_active && !app.diff.relink_pick_3d)

	ui_push_parent(ui, content_box)
	defer ui_pop_parent(ui)

	rects: [PANEL_POOL_MAX]Rect
	rects[pt.root] = content_rect
	layout_panels(app, pt.root, content_rect, &rects,active_root)
	leaves := make([dynamic]u32, 0, 16, context.temp_allocator)
	panel_collect_leaves_recursive(pt, active_root, &leaves)
	multiple_panes := panel_leaf_count(pt) > 1
	search_bar_h := math.round(ui.font_size * 1.85)
	ui.pane_count = 0
	for pid in leaves {
		n := &pt.nodes[pid]
		panel_rect := rects[pid]
		if rect_width(panel_rect) < 24 || rect_height(panel_rect) < 24 { continue }

		is_focused := !overlay_open && pt.focused == pid
		if !overlay_open && (ui.input.mouse_left_dn || ui.input.mouse_right_dn || ui.input.mouse_middle_dn) &&
			rect_contains(panel_rect, ui.input.mouse_pos) && pt.focused != pid {
			app_push_command(app, Cmd_Focus_Panel{panel_id = pid})
		}

		frame := &ui.pane_frames[ui.pane_count]
		ui.pane_count += 1
		frame^ = {id=pid, rect=panel_rect, top=n.tab_side == .Top, focused=is_focused}
		pbox := ui_make_box(ui, fmt.tprintf("###panel_leaf_%d", pid), {.Floating_X, .Floating_Y, .Clip})
		pbox.fixed_pos = {panel_rect.x0 - content_rect.x0, panel_rect.y0 - content_rect.y0}
		pbox.pref_size = {ui_px(rect_width(panel_rect), 1.0), ui_px(rect_height(panel_rect), 1.0)}
		pbox.padding = {0, 0}
		pbox.child_layout_axis = .Y

		extra_top := n.search_open ? search_bar_h : 0
		view_rect := Rect{
			panel_rect.x0,
			panel_rect.y0 + extra_top + (n.tab_side == .Top ? bar : 0),
			panel_rect.x1,
			panel_rect.y1 - (n.tab_side == .Top ? 0 : bar),
		}

		build_tab_bar :: proc(app: ^App_State, pid: u32, n: ^Panel_Node, frame: ^Pane_Frame, multiple_panes: bool) {
			width := rect_width(frame.rect)
			ui := &app.ui
			m := ui_chrome(ui)
			tbar := ui_make_box(ui, fmt.tprintf("###tbar_%d", pid), {.Clip})
			tbar.pref_size = {ui_pct(1, 0), ui_px(m.bar)}
			tbar.child_layout_axis = .X
			ui_push_parent(ui, tbar)
			can_close := n.tab_count > 1 || multiple_panes
			narrow := width < 2*m.bar + f32(n.tab_count)*3*m.bar
			for ti in 0 ..< n.tab_count {
				tab := n.tabs[ti]
				is_sel := ti == n.selected_tab
				title := view_kind_title(tab.kind)
				if tab.kind == .Step_3D {
					s := &app.instr
					if instr_draft(s) { title = "Step 3D · Assembly" }
					else if len(s.views) > 0 { title = fmt.tprintf("Step 3D · Step %s",instr_number_text(instr_number(s,s.active))) }
				}
				if tab.kind == .Diff_Inspector && app.diff.active && app.diff.unresolved_count > 0 {
					title = fmt.tprintf("%s (%d)", title, app.diff.unresolved_count)
				}

				tbtn := ui_make_box(ui, fmt.tprintf("###tab_%d_%d", pid, tab.view_id), {.Clickable, .Drop_Site, .Clip})
				tbtn.pref_size = {ui_children_sum(0), ui_pct(1, 0)}
				tbtn.child_layout_axis = .X
				tbtn.padding.x = m.pad
				tbtn.hover_cursor = .Hand
				if is_sel { frame.tab = tbtn }
				tsig := ui_signal_from_box(ui, tbtn)
				color := ui_theme_color(ui, is_sel || tsig.hovering ? .Text : .Text_Muted)
				if is_sel && frame.focused { color = ui_theme_color(ui, .Text_Accent) }
				if tab.kind == .Diff_Inspector && app.diff.active && app.diff.unresolved_count > 0 && !is_sel {
					color = ui_theme_color(ui, .Diff_Modified)
				}

				ui_push_parent(ui, tbtn)
				_ = ui_icon_box(ui, "", view_kind_icon(tab.kind), color, m.icon, m.icon)
				show_title := !narrow || is_sel
				over_close := show_title && can_close && tsig.hovering && ui.input.mouse_pos.x >= tbtn.rect.x1-m.icon-m.pad
				if show_title {
					label := ui_label(ui, "")
					label.label = title
					label.flags += {.Clip}
					label.text_color = color
					label.pref_size[1] = ui_pct(1, 0)
					label.padding.x = m.pad
				}
				if show_title && can_close {
					_ = ui_icon_box(ui, "", .Close, ui_theme_color(ui, over_close ? .Text : .Text_Muted), m.icon, m.icon-2)
				}
				ui_pop_parent(ui)

				if tsig.clicked {
					if over_close {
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

			plus := chrome_button(ui, fmt.tprintf("###tadd_%d", pid), .Plus, m.bar)
			frame.plus = plus.box
			if plus.clicked {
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

			zoomed := app.panels.zoom_root == pid
			zsig := chrome_button(ui, fmt.tprintf("###tzoom_%d", pid), zoomed ? .Restore : .Maximize, m.bar)
			frame.zoom = zsig.box

			ui_pop_parent(ui)
		}

		ui_push_parent(ui, pbox)
		if n.tab_side == .Top {
			build_tab_bar(app, pid, n, frame, multiple_panes)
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
			build_tab_bar(app, pid, n, frame, multiple_panes)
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

		// Keyboard pane insertion mode overlay (reuses Image-1 docking icon sites with W/A/S/D hints!)
		if app.kb_insert.active && pid == app.kb_insert.target_panel {
			ui_push_parent(ui, ui.floating_root)
			pc := rect_center(panel_rect)
			sz := Vec2{56, 56}
			gap := f32(6.0)
			cx := (panel_rect.x0 + panel_rect.x1) * 0.5
			cy := (panel_rect.y0 + panel_rect.y1) * 0.5
			vk := app.kb_insert.view_kind

			if app_build_dock_icon_site(app, fmt.tprintf("###kbi_u_%d", pid), {pc.x - sz.x * 0.5, pc.y - sz.y * 1.5 - gap}, sz, 1, -1, {panel_rect.x0, panel_rect.y0, panel_rect.x1, cy}, "W") {
				app_push_command(app, Cmd_Split_Panel{panel_id = pid, dir = .Up, view_kind = vk})
				app.kb_insert.active = false
			}
			if app_build_dock_icon_site(app, fmt.tprintf("###kbi_c_%d", pid), {pc.x - sz.x * 0.5, pc.y - sz.y * 0.5}, sz, 0, 0, panel_rect, "Tab") {
				app_push_command(app, Cmd_Open_View{panel_id = pid, view_kind = vk})
				app.kb_insert.active = false
			}
			if app_build_dock_icon_site(app, fmt.tprintf("###kbi_d_%d", pid), {pc.x - sz.x * 0.5, pc.y + sz.y * 0.5 + gap}, sz, 1, +1, {panel_rect.x0, cy, panel_rect.x1, panel_rect.y1}, "S") {
				app_push_command(app, Cmd_Split_Panel{panel_id = pid, dir = .Down, view_kind = vk})
				app.kb_insert.active = false
			}
			if app_build_dock_icon_site(app, fmt.tprintf("###kbi_l_%d", pid), {pc.x - sz.x * 1.5 - gap, pc.y - sz.y * 0.5}, sz, 2, -1, {panel_rect.x0, panel_rect.y0, cx, panel_rect.y1}, "A") {
				app_push_command(app, Cmd_Split_Panel{panel_id = pid, dir = .Left, view_kind = vk})
				app.kb_insert.active = false
			}
			if app_build_dock_icon_site(app, fmt.tprintf("###kbi_r_%d", pid), {pc.x + sz.x * 0.5 + gap, pc.y - sz.y * 0.5}, sz, 2, +1, {cx, panel_rect.y0, panel_rect.x1, panel_rect.y1}, "D") {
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
		ew := min(f32(240), rect_width(content_rect) * 0.25)
		eh := min(f32(180), rect_height(content_rect) * 0.25)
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

			cands := app.diff.candidates[:app.diff.candidate_count]
			app.diff.relink_hover_comp = max(u32)
			app.diff.relink_hover_body = max(u32)
			limit_c := len(cands)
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
	anchor := app.palette.anchor
	studio_menu := app.palette.kind == .Studio
	anchored := rect_width(anchor) > 0
	m := ui_chrome(ui)
	pal_w := min(max(f32(1), ui.input.viewport_w - 8), math.round(ui.font_size * (anchored ? 15 : 40)))
	pal_x := math.round((ui.input.viewport_w - pal_w) * 0.5)
	pal_y := math.round(ui.titlebar_h + ui.font_size * 1.5)
	items := app_build_palette_items(app)
	row_h := anchored ? m.bar : ui_em(ui, 1.65).value
	rows := clamp(int((ui.input.viewport_h-pal_y-4*ui.font_size-20)/(row_h+3)),1,16)
	if anchored {
		pal_x = clamp(anchor.x0, 0, max(f32(0), ui.input.viewport_w-pal_w))
		above, below := anchor.y0, ui.input.viewport_h-anchor.y1
		header := (studio_menu ? 0 : ui_em(ui, 1.9).value) + 2*m.pad
		rows = clamp(int((max(above,below)-header)/row_h),1,len(items))
		height := header + f32(rows)*row_h
		pal_y = below >= height || below >= above ? anchor.y1 : max(f32(0), anchor.y0-height)
	}

	pal := ui_make_box(ui, "###unified_palette", {
		.Floating_X, .Floating_Y, .Draw_Background, .Draw_Border, .Draw_Drop_Shadow, .Clip,
	})
	pal.fixed_pos = {pal_x, pal_y}
	pal.pref_size = {ui_px(pal_w, 1.0), ui_children_sum(1.0)}
	pal.child_layout_axis = .Y
	pad := anchored ? m.pad : f32(6)
	pal.padding = {pad, pad}
	pal.gap = anchored ? 0 : 3
	pal.bg_color = ui_theme_color(ui, .Floating)
	pal.border_color = ui_theme_color(ui, .Border_Focused)
	pal.border_px = 1.0
	pal.corner_radius = 2.0

	if (ui.input.mouse_left_dn || ui.input.mouse_right_dn || ui.input.mouse_middle_dn) &&
	   !rect_contains(pal.rect, ui.input.mouse_pos) {
		app_push_command(app, Cmd_Open_Palette{kind=.None})
	}
	ui_push_parent(ui, pal)
	{
		q := ui_text_input_str(&app.palette.input)
		pattern := search_pattern(q)
		if !studio_menu {
			placeholder := app.palette.kind == .Add_Tab ? "Add tab view..." : "Search commands..."
			_ = ui_text_input_box(ui, "pal_in", &app.palette.input, "> ", placeholder, "", true, ui_em(ui, 1.9, 1.0), 2.0)
		}

		n := 0
		for item in items {
			if search_contains(pattern,item.title) { items[n] = item; n += 1 }
		}
		if rect_contains(pal.rect,ui.input.mouse_pos) { app.palette.sel_idx -= int(ui.input.mouse_wheel) }
		app.palette.sel_idx = clamp(app.palette.sel_idx,0,max(0,n-1))
		first := max(0,app.palette.sel_idx-rows+1)
		for idx in first..<min(n,first+rows) {
			item := items[idx]
			is_sel := idx == app.palette.sel_idx

			row := ui_make_box(ui, fmt.tprintf("###pal_row_%d", idx), {.Clickable, .Draw_Background, .Draw_Hot_Effects})
			row.pref_size = {ui_pct(1.0, 0.0), ui_px(row_h)}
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

			if rsig.clicked { palette_choose(app,item.cmd) }
		}
		if n == 0 { _ = ui_label(ui,"No matching commands###pal_none",true,1.4) }
		if !anchored {
			ftr := ui_make_box(ui, "###pal_ftr", {})
			ftr.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.55, 1.0)}
			ftr.child_layout_axis = .X
			ftr.padding = {8, 2}
			ui_push_parent(ui, ftr)
			ui_spacer(ui)
			if app.palette.kind == .Add_Tab {
				ui_label(ui,"Ctrl+Space adds tab    Ctrl+Shift+Space splits###pal_hint",true,1.25)
			} else if n > rows {
				ui_label(ui,fmt.tprintf("%d of %d###pal_hint",app.palette.sel_idx+1,n),true,1.25)
			}
			ui_spacer(ui)
			ui_pop_parent(ui)
		}
	}
	ui_pop_parent(ui)
	ui_pop_parent(ui)
}

inspector_scrub_command :: proc(ed: ^Inspector_Edit_State) -> Command {
	return Cmd_Edit_Selected{ed.scrub_field, fmt.tprintf("$+(%.2f)", ed.scrub_delta)}
}

app_emit_inspector_preview :: proc(app: ^App_State, vr: Rect, dl: ^Vector_2D_Draw_List) {
	if (app.fx.field > 1 || app.fx.scrub != 0) && effect_preview(app,vr,dl) { return }
	ed := &app.inspector_edit
	if app.scaling_text || ed.field == .Label_Text {
		vs := &app.vector_space
		if it := selected_text(app); it != nil {
			vs.preview_items = make(map[int]^Flat_Item,1,context.temp_allocator)
			it = vector_edit_item(vs,vector_space_find_by_id(vs,it.id))
			scaled: Proj_Face_2D
			if app.scaling_text {
				k := app.preview.scale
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
				vs.preview_items = nil
			}
			app_emit_vector_space_geometry(app,vr,dl)
			draw_canvas(app,vr)
			return
		}
	}
	if app.vec_align.active && app.vec_align.moved_any && app.draw.tool != .Nodes {
		vs := &app.vector_space
		apply_alignment(vs,true)
		defer { vs.preview_items,vs.preview_slots,vs.preview_curves = nil,nil,nil }
		app_emit_vector_space_geometry(app,vr,dl)
		draw_canvas(app,vr)
		return
	}
	cmd := app_inspector_command(app)
	if app.vector_space.warp.owner != 0 {
		previous := app.draw.preview
		if move,ok := cmd.(Cmd_Draw); ok { app.draw.preview = move }
		app_emit_vector_space_geometry(app,vr,dl)
		draw_canvas(app,vr)
		app.draw.preview = previous
		return
	}
	if ed.scrub_field != .None { cmd = inspector_scrub_command(ed) }
	if cmd == nil || app.vec_transform_active {
		app_emit_vector_space_geometry(app, vr, dl)
		draw_canvas(app,vr)
		return
	}

	vs := &app.vector_space
	previous,mode := app.preview,app.vec_transform_mode
	defer {
		vs.preview_items = nil
		ed.previewing,vs.preview_slots,vs.preview_curves = false,nil,nil
		app.preview,app.vec_transform_mode = previous,mode
	}
	#partial switch c in cmd {
	case Cmd_Edit_Selected:
		if edit,ok := evaluate_numeric_edit(app,c); ok && edit.changed {
			ed.previewing,vs.preview_slots,vs.preview_curves = true,app_selection(app).curve_slots[:],edit.curves
			preview_numeric_items(app,edit)
		}
	case Cmd_Set_Sheet_Rank:
		i := vector_space_find_by_id(vs,c.item_id)
		if i >= 0 && !vector_space_sheet_rank_in_use(vs,c.rank,c.item_id) {
			vs.preview_items = make(map[int]^Flat_Item,1,context.temp_allocator)
			sheet := vector_edit_item(vs,i)
			sheet.sheet_rank = c.rank
			buf: [2]u8
			sheet.computed_id = strings.clone(sheet_rank_to_str(c.rank,&buf),context.temp_allocator)
			vector_update_part_ids(vs)
		}
	case Cmd_Set_Flat_Parent:
		// Reparenting preserves the world pose. Only generated label text changes.
		parent := vector_space_find_by_id(vs,c.parent_id)
		if c.parent_id == FLAT_ITEM_NONE || parent >= 0 && vs.items[parent].kind != .Label {
			vs.preview_items = make(map[int]^Flat_Item,1,context.temp_allocator)
			for i in app_selection(app).item_slots {
				if vs.items[i].kind != .Label || flat_item_name(vs,&vs.items[i]) != "" { continue }
				it := vector_edit_item(vs,i)
				it.computed_id = parent >= 0 ? flat_item_computed_id(&vs.items[parent]) : "?"
			}
		}
	}
	app_emit_vector_space_geometry(app,vr,dl)
	draw_canvas(app,vr)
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
	search.bg_color = 0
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

status_hint :: proc(ui: ^UI_State, key, action: string) {
	cap := ui_label(ui, "")
	cap.label = key
	cap.flags += {.Draw_Border}
	cap.border_color = ui_theme_color(ui, .Border_Focused)
	cap.border_px = 1
	cap.pref_size[0] = ui_text_dim(0, 1)
	cap.pref_size[1] = ui_px(ui_chrome(ui).bar - 4)
	label := ui_label(ui, "", true)
	label.label = action
	label.padding.x = 0
	label.pref_size = {ui_text_dim(0, 1), ui_pct(1, 0)}
}

app_status_bar :: proc(app: ^App_State, mouse: Vec2) {
	ui := &app.ui
	m := ui_chrome(ui)
	h: Shortcut_Bar
	resolve_shortcuts(app,&h)
	bar := ui_make_box(ui, "###status_bar", {.Draw_Background, .Clip})
	bar.bg_color = ui_theme_color(ui, .Toolbar)
	bar.pref_size = {ui_pct(1, 1), ui_px(m.bar)}
	bar.child_layout_axis = .X
	bar.padding = {m.pad, 2}
	bar.gap = m.pad
	ui_push_parent(ui, bar)
	defer ui_pop_parent(ui)

	title := ui_label(ui, "###st_pane")
	title.label = h.title
	title.padding = {}
	title.pref_size = {ui_text_dim(0,1),ui_pct(1,0)}
	space := ui.input.viewport_w - 4*m.pad - ui_measure_text(&ui.font,h.title).x
	widths: [20]f32
	for item,i in h.items[:h.count] {
		widths[i] = ui_measure_text(&ui.font,item.key).x + ui_measure_text(&ui.font,item.action).x + 4*m.pad
	}
	// Keep the first two actions and live operation state ahead of diagnostics.
	reserve := min(space,widths[0]+widths[1]+2*m.bar)
	notice := app.notice != .Hidden ? app_get_status(app) : ""
	if notice != "" { reserve += min(space/3,ui_measure_text(&ui.font,notice).x+3*m.pad) }

	selection := ""
	if app.studio == .Arrange && !app.last_part_in_design && selection_current(app) {
		sel := &app.selection
		if sel.sel_cnt == 1 && sel.first >= 0 {
			it := &app.vector_space.items[sel.first]
			selection = fmt.tprintf("%s   %s   1 selected",flat_item_name(&app.vector_space,it),flat_item_computed_id(it))
		} else if sel.sel_cnt > 0 { selection = fmt.tprintf("%d selected",sel.sel_cnt) }
	}
	if selection != "" {
		w := ui_measure_text(&ui.font,selection).x + 3*m.pad
		if w <= space-reserve { space -= w } else { selection = "" }
	}
	p := app.renderer.profile
	timing := app.headless ? fmt.tprintf("%.2f ms",app.last_frame_ms) :
	          fmt.tprintf("%sCPU %.2f   GPU %.2f   Present %.2f ms",app.profiler.recording ? "REC  " : "",app.last_frame_ms-p.present_ms,p.gpu_ms,p.present_ms)
	timing_width := ui_measure_text(&ui.font,timing).x + 3*m.pad
	if timing_width <= space-reserve { space -= timing_width } else { timing = "" }
	if notice != "" { space -= min(space/3,ui_measure_text(&ui.font,notice).x+3*m.pad) }

	for item,i in h.items[:h.count] {
		if widths[i] + (i+1 < h.count ? 2*m.bar : 0) > space {
			// Show every remaining shortcut on hover without growing the bar.
			more := ui_label(ui,fmt.tprintf("+%d###st_more",h.count-i))
			more.pref_size[1] = ui_pct(1,0)
			if rect_contains(more.rect,mouse) {
				ui_push_parent(ui,ui.floating_root)
				tip := ui_make_box(ui,"",{.Floating_X,.Floating_Y,.Draw_Background,.Draw_Border,.Clip})
				tip.bg_color = ui_theme_color(ui,.Floating)
				tip.border_px = 1
				tip.child_layout_axis = .Y
				tip.pref_size = {ui_em(ui,18),ui_children_sum()}
				tip.fixed_pos = {max(f32(0),min(more.rect.x0,ui.input.viewport_w-tip.pref_size[0].value)),
				                 max(f32(0),ui.input.viewport_h-m.bar*f32(h.count-i+1))}
				ui_push_parent(ui,tip)
				for rest in h.items[i:h.count] {
					row := ui_make_box(ui,"",{})
					row.pref_size = {ui_pct(1),ui_px(m.bar)}
					row.padding = {m.pad,2}
					ui_push_parent(ui,row)
					status_hint(ui,rest.key,rest.action)
					ui_pop_parent(ui)
				}
				ui_pop_parent(ui)
				ui_pop_parent(ui)
			}
			break
		}
		status_hint(ui,item.key,item.action)
		space -= widths[i]
	}
	message := ui_label(ui,"###st_msg",true)
	message.label = notice
	message.flags += {.Clip}
	message.pref_size = {ui_fill(),ui_pct(1,0)}
	if selection != "" {
		label := ui_label(ui,"###st_selection",true)
		label.label = selection
		label.pref_size[1] = ui_pct(1,0)
	}
	if timing != "" {
		stats := ui_label(ui,"###st_fps",true)
		stats.label = timing
		stats.pref_size = {ui_text_dim(0,1),ui_pct(1,0)}
		stats.flags += {.Clickable}
		stats.hover_cursor = .Hand
		if ui_signal_from_box(ui,stats).clicked {
			target, _, found := panel_find_view(app.panels, .Profiler)
			if !found { target, _, _ = panel_find_view(app.panels, .Inspector) }
			app_push_command(app, Cmd_Open_View{panel_id = target, view_kind = .Profiler})
		}
	}
}

app_build_ui :: proc(app: ^App_State, input: UI_Input, vec2d_list: ^Vector_2D_Draw_List, pointer_consumed := true) {
	app.instr.board.bounds = nil
	app.instr.board.rect = {}
	ui := &app.ui
	ui_begin_frame(ui, input)
	// Handle the press against the button the user saw, before moving any
	// edges. Windows sends the second press as a double-click instead of down.
	if (input.mouse_left_dn || input.mouse_left_dbl) && !app_is_overlay_modal(app) {
		for frame in ui.pane_frames[:ui.pane_count] {
			if !panel_is_leaf(app.panels,frame.id) || !ui_consume_press(ui,frame.zoom) { continue }
			_ = app_execute_command(app,Cmd_Focus_Panel{panel_id=frame.id})
			_ = app_execute_command(app,Cmd_Toggle_Zoom_Panel{panel_id=frame.id})
			break
		}
	}
	app.font_catalog.anchor = nil
	if app.font_menu_item != 0 || app.palette.kind != .None {
		// Route pointer events exclusively to the floating list.
		ui.input.mouse_pos = {-10000,-10000}
		ui.input.mouse_wheel = 0
	}
	app.inspector_edit.scrub_field = .None

	m := ui_chrome(ui)
	ui.titlebar_h = m.bar
	titlebar := ui_make_box(ui, "###titlebar", {.Clip})
	titlebar.pref_size = {ui_pct(1, 1), ui_px(m.bar)}
	titlebar.child_layout_axis = .X
	ui_push_parent(ui, titlebar)
	{
		brand := ui_label(ui, "PlyPilot###tb_title", true)
		brand.pref_size = {ui_text_dim(0, 1), ui_pct(1, 0)}
		brand.padding.x = m.pad*2
		dirty := app_project_is_dirty(app)
		name := app.project_path_len > 0 ? filepath.base(app_get_project_path(app)) : "Untitled.plyp"
		project := ui_label(ui, fmt.tprintf("%s%s###tb_project", name, dirty ? "*" : ""), !dirty)
		project.flags += {.Clip}
		project.pref_size = {ui_fill(), ui_pct(1, 0)}
		project.padding = {}

		picker := ui_make_box(ui, "###studio_picker", {.Clickable, .Draw_Background, .Draw_Hot_Effects})
		picker.pref_size = {ui_px(m.bar*7), ui_pct(1, 0)}
		picker.child_layout_axis = .X
		picker.bg_color = ui_theme_color(ui, .Button)
		picker.hot_bg_color = ui_theme_color(ui, .Button_Hot)
		picker.hover_cursor = .Hand
		ui_register_titlebar_hit(ui, picker.rect)
		if ui_signal_from_box(ui, picker).clicked {
			app_push_command(app, Cmd_Open_Palette{kind=.Studio, anchor=picker.rect})
		}
		ui_push_parent(ui, picker)
		muted := ui_theme_color(ui, .Text_Muted)
		_ = ui_icon_box(ui, "", .Layout, muted, m.bar, m.icon)
		studio := ui_label(ui, app.studio == .Arrange ? "Arrange###studio" : "Instructions###studio", true)
		studio.pref_size = {ui_fill(), ui_pct(1, 0)}
		_ = ui_icon_box(ui, "", .Chevron_Down, muted, m.bar, m.icon)
		ui_pop_parent(ui)
		if chrome_button(ui, "###tb_save", .Save, m.bar*1.6, true).clicked {
			app_push_command(app, Cmd_Save_Project{})
		}

		w := math.round(m.bar*1.25)
		if chrome_button(ui, "###win_min", .Minus, w, true).clicked { ui.window_action = .Minimize }
		if chrome_button(ui, "###win_max", ui.window_maximized ? .Restore : .Maximize, w, true).clicked {
			ui.window_action = .Toggle_Maximize
		}
		if chrome_button(ui, "###win_cls", .Close, w, true).clicked { ui.window_action = .Close }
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
	if input.mouse_left_dn || input.mouse_left_dbl || input.focus_lost { app.outliner.active = 0 }
	app_build_panel_tree_ui(app, content_box)
	// Resolve row hover before drawing Arrange regardless of dock order.
	if ui.has_vector_rect {
		if !pointer_consumed && app.palette.kind == .None { app_vector_pointer(app,input) }
		section := timer_start()
		first := ui.draw_list.count
		app_emit_inspector_preview(app, ui.vector_rect, vec2d_list)
		if vec2d_list != nil && (app.slot_mode || app.draw.parts_only) {
			vec2d_list.constants.dim_artwork = {u32(first+1),u32(ui.draw_list.count)}
		}
		app.profiler.sample.vector += timer_elapsed_ms(section)
	}

	app_status_bar(app,input.mouse_pos)
	ui_layout_frame(ui)
	for frame in ui.pane_frames[:ui.pane_count] {
		draw_pane_frame(ui,frame)
		if app.palette.kind == .Add_Tab && app.palette.target_panel == frame.id {
			app.palette.anchor = frame.plus.rect
		}
	}

	// 4. Floating Overlays (Box-Select Rect + Unified Palette)
	if app.palette.kind != .None { ui.input = input }
	app_build_floating_overlays(app)
	if app.font_menu_item != 0 {
		ui.input = input
		app_font_popup(app)
	}
	ui_finish_frame(ui)
}
