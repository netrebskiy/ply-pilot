package main

import "base:intrinsics"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:reflect"
import "core:slice"
import "core:strconv"
import "core:strings"

Sheet_Role :: enum { Sheets, Outlines, Slots, Holes, Scores, Engrave, Artwork_Cut, Labels }
Sheet_Colors :: [Sheet_Role]u8
SHEET_ROLES := [Sheet_Role]string{.Sheets="Sheets",.Outlines="Part outlines",.Slots="Slots",.Holes="Decorative holes",.Scores="Scores",.Engrave="Engrave",.Artwork_Cut="Artwork cut",.Labels="Labels"}
SHEET_KEYS := [Sheet_Role]string{.Sheets="sheets",.Outlines="outlines",.Slots="slots",.Holes="holes",.Scores="scores",.Engrave="engrave",.Artwork_Cut="artwork_cut",.Labels="labels"}
LIGHTBURN_DEFAULT := Sheet_Colors{.Sheets=30,.Outlines=0,.Slots=4,.Holes=5,.Scores=1,.Engrave=2,.Artwork_Cut=3,.Labels=1}
LIGHTBURN_RGB := [32]u32{
	0x000000,0x0000ff,0xff0000,0x00e000,0xd0d000,0xff8000,0x00e0e0,0xff00ff,
	0xb4b4b4,0x0000a0,0xa00000,0x00a000,0xa0a000,0xc08000,0x00a0ff,0xa000a0,
	0x808080,0x7d87b9,0xbb7784,0x4a6fe3,0xd33f6a,0x8cd78c,0xf0b98d,0xf6c4e1,
	0xfa9ed4,0x500a78,0xb45a00,0x004754,0x86fa88,0xffdb66,0xf36926,0x0c96d9,
}
LIGHTBURN_CODES := [len(LIGHTBURN_RGB)]string{
	"00","01","02","03","04","05","06","07","08","09","10","11","12","13","14","15",
	"16","17","18","19","20","21","22","23","24","25","26","27","28","29","T1","T2",
}

Export_Preset :: struct {
	name: [96]u8,
	count: int,
	colors: Sheet_Colors,
	layers: [30]LB_Layer,
}
export_name :: proc(p: ^Export_Preset) -> string { return string(p.name[:p.count]) }

Export_Panel :: struct {
	presets: [dynamic]Export_Preset,
	selected: int, // Zero is the built-in preset.
	menu,expanded: int,
	pending: Export_Format,
	field: LB_Field,
	loaded,editing,rename: bool,
	input: UI_Text_Input,
}
Export_Settings_IO :: struct {
	active,load: bool,
	presets: [dynamic]Export_Preset,
	selected: int,
}
Cmd_Export_Config :: struct {
	action: enum { Load, New, Rename, Delete, Select, Map, Layer },
	name: string,
	role: Sheet_Role,
	code: u8,
	field: LB_Field,
	value: f64,
}

export_colors :: proc(s: ^Export_Panel) -> Sheet_Colors {
	if s.selected == 0 { return LIGHTBURN_DEFAULT }
	return s.presets[s.selected-1].colors
}

export_settings_encode :: proc(s: ^Export_Settings_IO) -> string {
	b := strings.builder_make(context.temp_allocator)
	for &p,i in s.presets {
		fmt.sbprintf(&b,"%d",int(i+1 == s.selected))
		for role in Sheet_Role { strings.write_string(&b,LIGHTBURN_CODES[p.colors[role]]) }
		fmt.sbprintf(&b,"\t%s",export_name(&p))
		for &layer,j in p.layers {
			if layer[.numPasses]==0 { continue }
			fmt.sbprintf(&b,"\t%d",j)
			for f in LB_Field { if f!=.LPI { fmt.sbprintf(&b,",%.17g",layer[f]) } }
		}
		strings.write_byte(&b,'\n')
	}
	return strings.to_string(b)
}

export_settings_decode :: proc(s: ^Export_Settings_IO,data: string) -> bool {
	for line in strings.split_lines(data,context.temp_allocator) {
		if line == "" { continue }
		sep := strings.index_byte(line,'\t')
		fields := strings.split(line[sep+1:],"\t",context.temp_allocator)
		if (sep != 15 && sep != 17) || fields[0]=="" || len(fields[0])>96 { return false }
		p: Export_Preset
		p.count = copy(p.name[:],transmute([]u8)fields[0])
		for record in fields[1:] {
			values := strings.split(record,",",context.temp_allocator)
			if len(values)!=len(LB_Layer) { return false }
			idx := lb_layer_index(values[0]) or_return
			for token,i in values[1:] {
				v := strconv.parse_f64(token) or_return
				if !lb_valid(LB_Field(i),v) { return false }
				p.layers[idx][LB_Field(i)] = v
			}
		}
		for role in Sheet_Role {
			start := 1+2*int(role)
			if start == sep { p.colors[role] = p.colors[.Scores]; continue }
			code := slice.linear_search(LIGHTBURN_CODES[:],line[start:start+2]) or_return
			p.colors[role] = u8(code)
		}
		append(&s.presets,p)
		if line[0] == '1' { s.selected = len(s.presets) }
	}
	return true
}

export_settings_run :: proc(data: rawptr) {
	if lane_idx() != 0 { return }
	job := cast(^Export_Job)data
	defer intrinsics.atomic_store_explicit(&job.done,true,.Release)
	s := &job.settings
	cfg,ok := app_last_project_config_path()
	if !ok { return }
	dir := filepath.dir(cfg)
	path,err := filepath.join({dir,"export-presets.txt"},context.temp_allocator)
	if err != nil { return }
	if s.load {
		if !os.is_file(path) { job.ok = true; return }
		raw,e := os.read_entire_file(path,context.temp_allocator)
		job.ok = e == nil && export_settings_decode(s,string(raw))
	} else {
		_ = os.make_directory_all(dir)
		job.ok = project_write_atomic(path,transmute([]u8)export_settings_encode(s)) == nil
	}
}

export_settings_finish :: proc(app: ^App_State) -> bool {
	job,s := &app.export_job,&app.exports
	ok := job.ok
	if job.settings.load {
		s.loaded = true
		if ok {
			delete(s.presets)
			s.presets,s.selected = job.settings.presets,job.settings.selected
			job.settings.presets = nil
		}
	}
	delete(job.settings.presets)
	if !ok { app_set_status(app,"Could not %s export configurations",job.settings.load ? "load" : "save") }
	job^ = {}
	if s.pending!=.SVG {
		if ok { app_push_command(app,Cmd_Export_Sheets{format=s.pending}) }
		s.pending = .SVG
	}
	return ok
}

export_config_apply :: proc(app: ^App_State,c: Cmd_Export_Config) -> bool {
	s := &app.exports
	if app_is_loading(app) { return false }
	name := strings.trim_space(c.name)
	idx := -1
	if name == "LightBurn" { idx = 0 }
	for &p,i in s.presets { if export_name(&p) == name { idx = i+1 } }
	if c.action == .New || c.action == .Rename {
		if len(name) == 0 || len(name)>96 || strings.contains_any(name,"\r\n\t") || idx >= 0 && !(c.action == .Rename && idx == s.selected) {
			app_set_status(app,"Choose a unique name, up to 96 bytes")
			return false
		}
	}
	if s.presets.allocator.procedure == nil { s.presets = make([dynamic]Export_Preset,app.allocator) }
	switch c.action {
	case .Load: if s.loaded { return true }
	case .Select:
		if idx < 0 { return false }
		s.selected = idx
	case .Delete:
		if s.selected == 0 { return false }
		ordered_remove(&s.presets,s.selected-1)
		s.selected = 0
	case .New,.Rename:
		if c.action == .New {
			preset := Export_Preset{colors=export_colors(s)}
			if s.selected!=0 { preset.layers = s.presets[s.selected-1].layers }
			append(&s.presets,preset)
			s.selected = len(s.presets)
		}
		if s.selected == 0 { return false }
		p := &s.presets[s.selected-1]
		p.count = copy(p.name[:],transmute([]u8)name)
	case .Map,.Layer:
		if c.action==.Layer && !lb_valid(c.field,c.value) {
			app_set_status(app,"Invalid %s",LB_LABELS[c.field])
			return false
		}
		if s.selected == 0 {
			custom := "Custom"
			for i := 2; ; i += 1 {
				taken := false
				for &p in s.presets { if export_name(&p) == custom { taken = true; break } }
				if !taken { break }
				custom = fmt.tprintf("Custom %d",i)
			}
			p := Export_Preset{colors=LIGHTBURN_DEFAULT}
			p.count = copy(p.name[:],transmute([]u8)custom)
			append(&s.presets,p)
			s.selected = len(s.presets)
		}
		p := &s.presets[s.selected-1]
		if c.action==.Map {
			old := p.colors[c.role]
			if old<30 { p.layers[old] = lb_layer(s,old) }
			p.colors[c.role] = c.code
		} else {
			l := lb_layer(s,c.code)
			if c.field==.LPI { l[.interval] = 25.4/c.value } else { l[c.field] = c.value }
			p.layers[c.code] = l
		}
	}
	s.editing,s.menu = false,0
	// Headless edits belong to the current script. Only an explicit load reads user preferences.
	if app.headless && c.action != .Load { s.loaded = true; return true }
	job := &app.export_job
	job^ = {in_flight=true,settings={active=true,load=c.action == .Load,selected=s.selected}}
	job.settings.presets = make([dynamic]Export_Preset,app.allocator)
	if !job.settings.load { append(&job.settings.presets,..s.presets[:]) }
	if app.headless { lane_run_inline(export_settings_run,job) }
	else if io_worker_dispatch(&app.io,{kind=.Export_SVG,proc_fn=export_settings_run,user_data=job}) { return true }
	return export_settings_finish(app)
}

export_config_script :: proc(app: ^App_State,t: []string) -> bool {
	if len(t) < 2 { return false }
	c: Cmd_Export_Config
	switch t[1] {
	case "load": c.action = .Load
	case "new": c.action = .New
	case "rename": c.action = .Rename
	case "select": c.action = .Select
	case "delete": c.action = .Delete
	case "layer":
		if len(t)!=5 { return false }
		c.action = .Layer
		c.code = lb_layer_index(t[2]) or_return
		c.field = reflect.enum_from_name(LB_Field,t[3]) or_return
		c.value = strconv.parse_f64(t[4]) or_return
	case "map":
		if len(t)!=4 { return false }
		role := slice.linear_search(slice.enumerated_array(&SHEET_KEYS),t[2]) or_return
		code := slice.linear_search(LIGHTBURN_CODES[:],t[3]) or_return
		c.action,c.role,c.code = .Map,Sheet_Role(role),u8(code)
	case: return false
	}
	if (c.action==.New || c.action==.Rename || c.action==.Select) && len(t)>2 { c.name = strings.join(t[2:]," ",context.temp_allocator) }
	return app_execute_command(app,c)
}

INSTR_EXPORT_DPI :: [3]int{300,150,600}

instr_export_pages :: proc(s: ^Instr_State) -> (selected: int, png_page: u32) {
	if len(s.selected) > 0 {
		for &o in s.objects {
			if o.kind != .Page || !s.selected[instr_object_id(o)] { continue }
			selected += 1
			png_page = o.page
		}
	}
	if selected > 1 { png_page = 0 }
	if selected == 0 && s.pages == 1 { png_page = 1 }
	return
}

instr_export_panel :: proc(app: ^App_State,panel: u32) {
	ui,s := &app.ui,&app.instr
	if app.export_job.print.page_count > 0 {
		if ui_button(ui,fmt.tprintf("Cancel publication###cancel_print_%d",panel)).clicked {
			app_push_command(app,Cmd_Instr{action=.Cancel_Print})
		}
		return
	}
	if s.pages == 0 {
		_ = ui_label(ui,"Add a page to export instructions.")
		return
	}
	if app_is_loading(app) {
		_ = ui_label(ui,"Waiting for the current job to finish...")
		return
	}
	selected,page := instr_export_pages(s)
	Output :: enum { All, Selected, PNG }
	for output in Output {
		title: string
		switch output {
		case .All: title = fmt.tprintf("PDF · All pages (%d)",s.pages)
		case .Selected:
			if selected == 0 { continue }
			title = fmt.tprintf("PDF · Selected pages (%d)",selected)
		case .PNG:
			if page == 0 {
				_ = ui_label(ui,"Select one page to export PNG.",true)
				continue
			}
			title = fmt.tprintf("PNG · Page %d",page)
		}
		_ = ui_label(ui,title)
		row := ui_make_box(ui,fmt.tprintf("###print_row_%d_%d",panel,output),{})
		row.pref_size,row.child_layout_axis,row.gap = {ui_pct(1,0),ui_em(ui,1.75)},.X,4
		ui_push_parent(ui,row)
		for dpi in INSTR_EXPORT_DPI {
			if ui_button(ui,fmt.tprintf("%d DPI...###print_%d_%d_%d",dpi,panel,output,dpi),accent=dpi==300).clicked {
				if output == .PNG {
					app_push_command(app,Cmd_Instr_PNG{dpi=dpi,page=page})
				} else {
					app_push_command(app,Cmd_Instr_PDF{dpi=dpi,selected=output==.Selected})
				}
			}
		}
		ui_pop_parent(ui)
	}
	if ui_button(ui,fmt.tprintf("Check publication###preflight_%d",panel)).clicked {
		app_push_command(app,Cmd_Instr{action=.Preflight})
	}
}

export_panel :: proc(app: ^App_State,panel: u32) {
	ui,s := &app.ui,&app.exports
	if app.studio == .Arrange && !s.loaded {
		if !app_is_loading(app) { app_push_command(app,Cmd_Export_Config{action=.Load}) }
		_ = ui_label(ui,"Loading configurations...")
		return
	}
	sc := ui_make_box(ui,fmt.tprintf("###export_%d",panel),{.Clip,.Scroll_Y,.Allow_Overflow_Y})
	sc.pref_size = {ui_pct(1,0),ui_pct(1,0)}
	sc.child_layout_axis,sc.padding,sc.gap = .Y,{8,8},5
	ui_push_parent(ui,sc)
	defer ui_pop_parent(ui)
	defer _ = ui_signal_from_box(ui,sc)
	if app.studio == .Instructions { instr_export_panel(app,panel); return }
	if ui.input.focus_lost || ui.input.mouse_left_dn && !rect_contains(sc.rect,ui.input.mouse_pos) {
		s.menu,s.editing = 0,false
	}
	name := s.selected==0 ? "LightBurn" : export_name(&s.presets[s.selected-1])
	if s.editing && s.field==.fill {
		_ = insp_input(ui,fmt.tprintf("cfg_name_%d",panel),"Name",&s.input,hint="Enter to save")
	} else {
		sig,_ := insp_value(ui,fmt.tprintf("###cfg_%d",panel),"Configuration",name,menu=true)
		if sig.clicked { s.menu = s.menu == -1 ? 0 : -1 }
		if s.menu == -1 {
			for i in 0 ..= len(s.presets) {
				title := i==0 ? "LightBurn" : export_name(&s.presets[i-1])
				if ui_list_item(ui,fmt.tprintf("%s###preset_%d_%d",title,panel,i),i==s.selected).clicked {
					app_push_command(app,Cmd_Export_Config{action=.Select,name=title})
				}
			}
			if s.selected != 0 {
				if ui_list_item(ui,fmt.tprintf("Rename...###rename_%d",panel),false).clicked {
					s.field = .fill
					s.menu,s.editing,s.rename = 0,true,true
					ui_text_input_set(&s.input,name)
					s.input.mark,s.input.cursor = 0,s.input.len
				}
				if ui_list_item(ui,fmt.tprintf("Delete configuration###delete_cfg_%d",panel),false).clicked {
					app_push_command(app,Cmd_Export_Config{action=.Delete})
				}
			}
		}
		if ui_button(ui,fmt.tprintf("+ New configuration###new_cfg_%d",panel)).clicked {
			s.field = .fill
			s.menu,s.editing,s.rename = 0,true,false
			ui_text_input_clear(&s.input)
		}
	}
	ui_section_header(ui,fmt.tprintf("export_map_%d",panel),"LIGHTBURN","",.Sheet)
	colors := export_colors(s)
	for role in Sheet_Role {
		code := colors[role]
		key := int(role)+1
		sig,_ := insp_value(ui,fmt.tprintf("###map_%d_%d",panel,key),SHEET_ROLES[role],LIGHTBURN_CODES[code],
		                   swatch=0xff000000 | LIGHTBURN_RGB[code],menu=true)
		if sig.clicked { s.menu,s.editing = s.menu == key ? 0 : key,false }
		if s.menu != key { continue }
		for row in 0..<4 {
			lane := ui_make_box(ui,fmt.tprintf("###chips_%d_%d_%d",panel,key,row),{})
			lane.pref_size,lane.child_layout_axis,lane.gap = {ui_pct(1,0),ui_em(ui,1.8)},.X,2
			ui_push_parent(ui,lane)
			for j in 0..<8 {
				i := u8(row*8+j)
				rgb := LIGHTBURN_RGB[i]
				r,g,b := u8(rgb>>16),u8(rgb>>8),u8(rgb)
				chip := ui_make_box(ui,fmt.tprintf("%s###chip_%d_%d_%d",LIGHTBURN_CODES[i],panel,key,i),
				                    {.Clickable,.Draw_Background,.Draw_Border,.Draw_Text})
				chip.pref_size = {ui_pct(0.125,0),ui_pct(1,1)}
				chip.bg_color,chip.text_align_center,chip.hover_cursor = pack_rgba8(r,g,b,255),true,.Hand
				chip.text_color = 299*int(r)+587*int(g)+114*int(b)>135000 ? 0xff000000 : 0xffffffff
				action := ui_signal_from_box(ui,chip)
				chip.border_color,chip.border_px = chip.text_color,i==code ? 2 : action.hovering ? 1 : 0
				if action.clicked { app_push_command(app,Cmd_Export_Config{action=.Map,role=role,code=i}) }
			}
			ui_pop_parent(ui)
		}
	}
	lb_panel(app,panel)
	if ui_button(ui,fmt.tprintf("Export LightBurn...###lb_save_%d",panel),accent=true).clicked { app_push_command(app,Cmd_Export_Sheets{format=.LightBurn}) }
	if ui_button(ui,fmt.tprintf("Send to LightBurn###lb_send_%d",panel)).clicked { app_push_command(app,Cmd_Export_Sheets{format=.Send}) }
	_ = ui_label(ui,fmt.tprintf("%d %s in one SVG###sheet_count_%d",len(app.vector_space.sheet_slots),len(app.vector_space.sheet_slots)==1 ? "sheet" : "sheets",panel),true)
	if ui_button(ui,fmt.tprintf("Export All Sheets...###export_all_%d",panel),accent=true).clicked {
		app_push_command(app,Cmd_Export_Sheets{})
	}
}
