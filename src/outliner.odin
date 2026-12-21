package main

import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"

// Row indices are valid only for this projection. Selection and actions
// always go back through the model's IDs.
Outliner_Row :: struct {
	index: int,
	depth: int,
	branch: bool,
}

Outliner_State :: struct {
	design,arranged,loose: [dynamic]Outliner_Row,
	leaves: [dynamic]u8,
	inputs: [4]UI_Text_Input,
	active,sort: int, // one-based, zero for no focus or document order
	descending,valid,selection_valid: bool,
	panel: u32,
	widths: [4]f32,
	x: [6]f32,
	generation,revision: u64,
	items: rawptr,
	count,rope_count: int,
	instructions: bool,
	query: string,
}

outliner_destroy :: proc(o: ^Outliner_State) {
	if o.query != "" { delete(o.query,o.design.allocator) }
	delete(o.design)
	delete(o.arranged)
	delete(o.loose)
	delete(o.leaves)
	o^ = {}
}

outliner_searching :: proc(o: ^Outliner_State) -> bool {
	for &field,i in o.inputs { if field.len != 0 && !(o.instructions && i == 2) { return true } }
	return false
}

outliner_editing :: proc(app: ^App_State) -> bool {
	o := &app.outliner
	if o.active == 0 || app.panels.focused != o.panel || !panel_is_leaf(app.panels,o.panel) { return false }
	n := &app.panels.nodes[o.panel]
	return n.tab_count > 0 && n.tabs[n.selected_tab].kind == .Outliner
}

Outline_Cells :: struct { name,kind,id: string, instances: int }

outline_cells :: proc(app: ^App_State,vector: bool,i: int) -> Outline_Cells {
	if vector {
		vs := &app.vector_space
		it := &vs.items[i]
		id := it.computed_id
		switch it.kind {
		case .Sheet: return {fmt.tprintf("Sheet %s",id),"Sheet",id,0}
		case .Group: return {id,"Array","",len(member_slots(vs,it.id,.Child))}
		case .Part: return {flat_item_name(vs,it),"Part",id,it.instances}
		case .Label: return {fmt.tprintf("\"%s\"",id),"Label","",0}
		}
	}
	model := &app_get_snapshot(app).model
	count := len(model.nodes) > 0 ? len(model.nodes) : len(model.bodies)
	if i >= count { return {fmt.tprintf("Rope %d",i-count+1),"Rope","",1} }
	if len(model.nodes) == 0 { return {brep_body_name(model,i),"Body","",1} }
	n := model.nodes[i]
	qty := int(n.component_idx) < len(model.components) ? int(model.components[n.component_idx].visible_qty) : 1
	return {brep_node_name(model,i),n.flags & BRP0_NODE_FLAG_LEAF != 0 ? "Body" : "Assembly","",qty}
}

Outline_Link :: struct { first,next,parent: int, visible,closed: bool }
Outline_Key :: struct { index,number: int, text: string, desc: bool }

outline_flatten :: proc(links: []Outline_Link,root: int,out: ^[dynamic]Outliner_Row) {
	// Walk siblings and return through the parent links without a depth limit.
	depth := 0
	i := links[root].first
	for i >= 0 {
		link := links[i]
		append(out,Outliner_Row{i,depth,link.first >= 0})
		if link.first >= 0 && !link.closed {
			depth += 1
			i = link.first
			continue
		}
		for links[i].next < 0 && links[i].parent != root {
			i = links[i].parent
			depth -= 1
		}
		i = links[i].next
	}
}

outliner_project :: proc(app: ^App_State,query: string,rope_count := 0) -> ^Outliner_State {
	o,vs,snap := &app.outliner,&app.vector_space,app_get_snapshot(app)
	gen := snap != nil ? snap.generation : 0
	instructions := app.studio == .Instructions
	if o.valid && o.instructions == instructions && o.rope_count == rope_count && o.revision == vs.parts_revision && o.items == raw_data(vs.items) &&
	   o.count == len(vs.items) && o.generation == gen && o.query == query { return o }
	if o.design.allocator.procedure == nil {
		o.design = make([dynamic]Outliner_Row,app.allocator)
		o.arranged = make([dynamic]Outliner_Row,app.allocator)
		o.loose = make([dynamic]Outliner_Row,app.allocator)
		o.leaves = make([dynamic]u8,app.allocator)
	}
	if o.query != query {
		if o.query != "" { delete(o.query,app.allocator) }
		o.query = strings.clone(query,app.allocator)
	}
	if o.generation != gen || o.instructions != instructions { o.selection_valid = false }
	o.instructions,o.rope_count = instructions,rope_count
	o.items,o.count,o.revision,o.generation,o.valid = raw_data(vs.items),len(vs.items),vs.parts_revision,gen,true
	clear(&o.design)
	clear(&o.arranged)
	clear(&o.loose)
	cols: [4][]Search_Letter
	for &input,i in o.inputs {
		if instructions && i == 2 { continue }
		cols[i] = search_pattern(ui_text_input_str(&input))
	}
	filter := outliner_searching(o)
	search := filter || query != ""
	global := search_pattern(query)
	for pass in 0..<2 {
		vector := pass == 1
		if vector && instructions { break }
		if !vector && snap == nil { continue }
		n := len(vs.items)
		tree: []Vector_Tree_Row
		if vector {
			members_index(vs)
			tree = vector_tree_rows(vs,&app.vector_cache,query)
		} else {
			n = len(snap.model.nodes)
			if n == 0 { n = len(snap.model.bodies) }
			n += rope_count
		}
		links := make([]Outline_Link,n+2,context.temp_allocator)
		for &link in links { link = {first= -1,next= -1,parent=n} }
		keys := make([dynamic]Outline_Key,context.temp_allocator)
		for i in 0..<n {
			l := &links[i]
			if vector {
				l.parent = tree[i].parent
				l.closed = !search && app_vec_outliner_is_collapsed(app,vs.items[i].id)
			} else if i < len(snap.model.nodes) {
				p := int(snap.model.nodes[i].parent_node)
				if p < i { l.parent = p }
				l.closed = !search &&
				           i < len(app.outliner_collapsed) && app.outliner_collapsed[i]
			}
			if o.sort == 0 && !search { l.visible = true; continue }
			c := outline_cells(app,vector,i)
			if o.sort != 0 {
				key := Outline_Key{index=i,desc=o.descending}
				switch o.sort {
				case 1: key.text = c.name
				case 2: key.text = c.kind
				case 3: key.text = c.id
				case 4: key.number = c.instances
				}
				append(&keys,key)
			}
			if query != "" && (vector ? !tree[i].visible : !search_contains(global,c.name)) { continue }
			if filter && (!search_contains(cols[0],c.name) || !search_contains(cols[1],c.kind) ||
			   !search_contains(cols[2],c.id) || len(cols[3]) > 0 &&
			   (c.instances == 0 || !search_contains(cols[3],fmt.tprintf("%d",c.instances)))) { continue }
			l.visible = true
		}
		if search {
			for l,i in links[:n] {
				if !l.visible { continue }
				for p := links[i].parent; p < n && !links[p].visible; p = links[p].parent { links[p].visible = true }
			}
		}
		if o.sort != 0 {
			slice.sort_by(keys[:],proc(a,b: Outline_Key) -> bool {
				if a.number != b.number { return a.desc ? a.number > b.number : a.number < b.number }
				if a.text != b.text { return a.desc ? a.text > b.text : a.text < b.text }
				return a.index < b.index
			})
		}
		for k := n-1; k >= 0; k -= 1 {
			i := o.sort != 0 ? keys[k].index : k
			if !links[i].visible { continue }
			p := links[i].parent
			at := &links[p].first
			if vector && o.sort == 0 && tree[i].rank > 0 {
				for at^ >= 0 && tree[at^].rank < tree[i].rank { at = &links[at^].next }
			}
			links[i].next,at^ = at^,i
		}
		if vector {
			outline_flatten(links,n,&o.arranged)
			outline_flatten(links,n+1,&o.loose)
		} else { outline_flatten(links,n,&o.design) }
	}
	return o
}

OUTLINE_EM :: 1.42

outliner_header :: proc(app: ^App_State,panel: u32,width: f32) {
	ui,o := &app.ui,&app.outliner
	unit := ui.font_size
	w := max(f32(1),math.round(width)-2)
	o.x[5] = w
	o.x[4] = max(0,w-math.round(unit*1.7))
	weights,limits := [4]f32{0,0.19,0.12,0.2},[4]f32{0,6,4,6}
	steps := app.studio == .Instructions
	if steps { limits[3] = 2.4 }
	for i := 3; i > 0; i -= 1 {
		if steps && i == 2 { o.x[i] = o.x[i+1]; continue }
		preferred := o.widths[i] > 0 ? o.widths[i]*unit : min(w*weights[i],unit*limits[i])
		o.x[i] = math.round(max(o.x[i+1]-preferred,w*(0.24+0.08*f32(i))))
	}
	labels := [4]string{"Name","Type","ID","Instances"}
	if steps { labels[3] = "Qty" }
	for j in 0..<2 {
		line := ui_make_box(ui,"",{.Clip})
		line.child_layout_axis = .X
		line.pref_size = {ui_pct(1,1),ui_em(ui,OUTLINE_EM,1)}
		ui_push_parent(ui,line)
		for label,i in labels {
			if steps && i == 2 { continue }
			size := ui_px(max(1,o.x[i+1]-o.x[i]),1)
			if j == 0 {
				suffix := o.sort == i+1 ? (o.descending ? " v" : " ^") : ""
				box := ui_make_box(ui,fmt.tprintf("%s%s###out_sort_%d_%d",label,suffix,panel,i),{.Clickable,.Draw_Text,.Clip,.Draw_Hot_Effects})
				box.pref_size = {size,ui_pct(1,1)}
				box.padding.x = 4
				box.hot_bg_color = ui_theme_color(ui,.Button_Hot)
				box.hover_cursor = .Hand
				if ui_signal_from_box(ui,box).clicked {
					if o.sort != i+1 { o.sort,o.descending = i+1,false }
					else if o.descending { o.sort,o.descending = 0,false }
					else { o.descending = true }
					o.valid = false
				}
			} else {
				box := ui_text_input_box(ui,fmt.tprintf("out_search_%d_%d",panel,i),&o.inputs[i],"",size.value >= ui_measure_text(&ui.font,"Search").x+9 ? "Search" : "...","",
				                         o.active == i+1 && o.panel == panel,ui_pct(1,1),0)
				box.pref_size[0] = size
				if ui.input.mouse_left_dn && ui.active_key == box.key { o.panel,o.active = panel,i+1 }
			}
		}
		if j == 0 {
			_ = ui_icon_box(ui,"",.Eye,ui_theme_color(ui,.Text_Muted),o.x[5]-o.x[4])
			for i in 1..<4 {
				if steps && i == 2 { continue }
				handle := ui_make_box(ui,fmt.tprintf("###out_resize_%d_%d",panel,i),{.Floating_X,.Clickable,.Draw_Background})
				handle.fixed_pos.x = o.x[i]-2
				handle.pref_size = {ui_px(4,1),ui_pct(1,1)}
				handle.hover_cursor = .Size_WE
				sig := ui_signal_from_box(ui,handle)
				if sig.hovering || sig.dragging { handle.bg_color = ui_theme_color(ui,.Border_Focused) }
				if sig.dragging {
					o.widths[i] = clamp((o.x[i+1]+line.rect.x0-ui.input.mouse_pos.x)/unit,2.4,14)
				}
			}
		}
		ui_pop_parent(ui)
	}
}

outliner_cells :: proc(app: ^App_State,row,label: ^UI_Box,c: Outline_Cells,eye: UI_Icon) -> bool {
	ui,o := &app.ui,&app.outliner
	label.flags += {.Clip,.Floating_X}
	label.fixed_pos.x = row.padding.x+ui.font_size*2.5
	label.pref_size[0] = ui_px(max(0,o.x[1]-label.fixed_pos.x-2),1)
	values := [3]string{c.kind,c.id,c.instances > 0 ? fmt.tprintf("%d",c.instances) : ""}
	for value,k in values {
		i := k+1
		if o.x[i] == o.x[i+1] { continue }
		rule := ui_make_box(ui,"",{.Floating_X,.Draw_Background})
		rule.fixed_pos.x = o.x[i]
		rule.pref_size = {ui_px(1,1),ui_pct(1,1)}
		rule.bg_color = ui_apply_alpha(ui_theme_color(ui,.Border),0.48)
		cell := ui_make_box(ui,fmt.tprintf("%s###oc_%d_%d",value,row.key,i),{.Floating_X,.Draw_Text,.Clip})
		cell.fixed_pos.x = o.x[i]+4
		cell.pref_size = {ui_px(max(1,o.x[i+1]-o.x[i]-5),1),ui_pct(1,1)}
		cell.text_color = ui_theme_color(ui,.Text_Muted)
		cell.text_align_center = i == 3
	}
	icon := ui_icon_box(ui,"",eye,ui_theme_color(ui,.Text_Muted),max(1,o.x[5]-o.x[4]),ui.font_size*0.82)
	icon.flags += {.Floating_X}
	icon.fixed_pos.x = o.x[4]
	return ui.input.mouse_pos.x >= row.rect.x0+o.x[4]
}

outliner_window :: proc(ui: ^UI_State,sc: ^UI_Box,n: int,variable := false) -> (first,end: int) {
	if variable { return 0,n }
	h := ui_em(ui,OUTLINE_EM).value
	y := sc.view_off_y-sc.last.rel_pos.y-sc.last.calc_size.y
	height := rect_height(sc.rect)
	if height <= 0 { height = ui.input.viewport_h }
	first = clamp(int(y/h)-2,0,n)
	end = clamp(int((y+height)/h)+3,first,n)
	outliner_gap(ui,first)
	return
}

outliner_gap :: proc(ui: ^UI_State,n: int) {
	if n <= 0 { return }
	box := ui_make_box(ui,"",{})
	box.pref_size[1] = ui_px(f32(n)*ui_em(ui,OUTLINE_EM).value,1)
}

outliner_background :: proc(ui: ^UI_State,selected: bool,i: int) -> u32 {
	if selected { return ui_theme_color(ui,.Selected) }
	return i%2 == 1 ? pack_rgba8(255,255,255,7) : 0
}

outliner_toggle_visibility :: proc(app: ^App_State,c: Cmd_Row_Visibility) -> bool {
	vs := &app.vector_space
	if c.source == .Item {
		if vector_space_find_by_id(vs,c.id) < 0 { return false }
		if vs.hidden == nil { vs.hidden = make(map[u32]bool,app.allocator) }
		if vs.hidden[c.id] { delete_key(&vs.hidden,c.id) }
		else { vs.hidden[c.id] = true }
		app.renderer.vectors_valid = false
		return true
	}
	snap := app_get_snapshot(app)
	if snap == nil { return false }
	bodies := make([dynamic]u32,context.temp_allocator)
	if c.source == .Node {
		if int(c.id) >= len(snap.model.nodes) { return false }
		app_collect_node_subtree_bodies(app,&snap.model,c.id,false,&bodies)
	} else if int(c.id) < len(app.hidden_parts) { append(&bodies,c.id) }
	hide := false
	for id in bodies { if !app.hidden_parts[id] { hide = true; break } }
	for id in bodies {
		app.hidden_parts[id] = hide
		if hide { app.selected_parts[id] = false }
	}
	app_update_selected_face_from_parts(app)
	return len(bodies) > 0
}

// A hidden container hides its contents without overwriting their own
// visibility. Component links never propagate visibility to another copy.
arrange_hidden :: proc(vs: ^Vector_Space_State,it: ^Flat_Item) -> bool {
	if len(vs.hidden) == 0 { return false }
	if vs.hidden[it.id] { return true }
	for root in ([2]u32{it.parent_id,it.host_sheet_id}) {
		id := root
		for depth := 0; id != FLAT_ITEM_NONE && depth < len(vs.items); depth += 1 {
			if vs.hidden[id] { return true }
			i := vector_space_find_by_id(vs,id)
			if i < 0 { break }
			id = vs.items[i].parent_id
		}
	}
	return false
}

// Combine selected, visible, ghosted and hidden states up the tree once.
outliner_step_leaves :: proc(app: ^App_State,m: ^BRP0_Model,view: u32,count: int) {
	o,s := &app.outliner,&app.instr
	resize(&o.leaves,count)
	for &state in o.leaves { state = 0 }
	for key,i in s.keys {
		if brep_body_is_flat_only(m,u32(i)) { continue }
		n := len(m.nodes) > 0 ? int(m.bodies[i].node_idx) : i
		if n >= count { continue }
		override,_ := instr_override(s,view,key)
		if app.selected_parts[i] { o.leaves[n] |= 1 }
		o.leaves[n] |= override.visibility == BODY_FLAG_HIDDEN ? 8 : override.visibility == 1024 ? 4 : 2
	}
	for i := len(m.nodes)-1; i >= 0; i -= 1 {
		if p := int(m.nodes[i].parent_node); p < i { o.leaves[p] |= o.leaves[i] }
	}
}
