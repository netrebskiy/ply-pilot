package main

import "base:intrinsics"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"

Sheet_Role :: enum { Sheets, Outlines, Slots, Holes, Scores, Engrave, Artwork_Cut }
Sheet_Colors :: [Sheet_Role]u8
SHEET_ROLES := [Sheet_Role]string{.Sheets="Sheets",.Outlines="Part outlines",.Slots="Slots",.Holes="Decorative holes",.Scores="Scores",.Engrave="Engrave",.Artwork_Cut="Artwork cut"}
SHEET_KEYS := [Sheet_Role]string{.Sheets="sheets",.Outlines="outlines",.Slots="slots",.Holes="holes",.Scores="scores",.Engrave="engrave",.Artwork_Cut="artwork_cut"}
LIGHTBURN_DEFAULT := Sheet_Colors{.Sheets=30,.Outlines=0,.Slots=4,.Holes=5,.Scores=1,.Engrave=2,.Artwork_Cut=3}
LIGHTBURN_RGB := [32]u32{
	0x000000,0x0000ff,0xff0000,0x00e000,0xd0d000,0xff8000,0x00e0e0,0xff00ff,
	0xb4b4b4,0x0000a0,0xa00000,0x00a000,0xa0a000,0xc08000,0x00a0ff,0xa000a0,
	0x808080,0x7d87b9,0xbb7784,0x4a6fe3,0xd33f6a,0x8cd78c,0xf0b98d,0xf6c4e1,
	0xfa9ed4,0x500a78,0xb45a00,0x004754,0x86fa88,0xffdb66,0xf36926,0x0c96d9,
}
lightburn_code :: proc(i: u8) -> string {
	if i == 30 { return "T1" }
	if i == 31 { return "T2" }
	return fmt.tprintf("%02d",i)
}

Export_Preset :: struct {
	name: [96]u8,
	count: int,
	colors: Sheet_Colors,
}
export_name :: proc(p: ^Export_Preset) -> string { return string(p.name[:p.count]) }

Export_Panel :: struct {
	presets: [dynamic]Export_Preset,
	selected: int, // Zero is the built-in preset.
	menu: int,
	loaded,editing,rename: bool,
	input: UI_Text_Input,
}
Export_Settings_IO :: struct {
	active,load: bool,
	presets: [dynamic]Export_Preset,
	selected: int,
}
Cmd_Export_Config :: struct {
	action: enum { Load, New, Rename, Delete, Select, Map },
	name: string,
	role: Sheet_Role,
	code: u8,
}

export_colors :: proc(s: ^Export_Panel) -> Sheet_Colors {
	if s.selected == 0 { return LIGHTBURN_DEFAULT }
	return s.presets[s.selected-1].colors
}

export_settings_encode :: proc(s: ^Export_Settings_IO) -> string {
	b := strings.builder_make(context.temp_allocator)
	for &p,i in s.presets {
		fmt.sbprintf(&b,"%d",int(i+1 == s.selected))
		for role in Sheet_Role { strings.write_string(&b,lightburn_code(p.colors[role])) }
		fmt.sbprintf(&b,"\t%s\n",export_name(&p))
	}
	return strings.to_string(b)
}

export_settings_decode :: proc(s: ^Export_Settings_IO,data: string) -> bool {
	for line in strings.split_lines(data,context.temp_allocator) {
		if line == "" { continue }
		if len(line) <= 16 || line[15] != '\t' || len(line)-16 > 96 { return false }
		p: Export_Preset
		p.count = copy(p.name[:],transmute([]u8)line[16:])
		for role in Sheet_Role {
			start := 1+2*int(role)
			found := false
			for _,j in LIGHTBURN_RGB {
				if line[start:start+2] == lightburn_code(u8(j)) { p.colors[role],found = u8(j),true; break }
			}
			if !found { return false }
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
			append(&s.presets,Export_Preset{colors=export_colors(s)})
			s.selected = len(s.presets)
		}
		if s.selected == 0 { return false }
		p := &s.presets[s.selected-1]
		p.count = copy(p.name[:],transmute([]u8)name)
	case .Map:
		if c.code >= len(LIGHTBURN_RGB) { return false }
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
		s.presets[s.selected-1].colors[c.role] = c.code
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
	if len(t)>2 { c.name = strings.join(t[2:]," ",context.temp_allocator) }
	switch t[1] {
	case "load": c.action = .Load
	case "new": c.action = .New
	case "rename": c.action = .Rename
	case "select": c.action = .Select
	case "delete": c.action = .Delete
	case "map":
		if len(t)!=4 { return false }
		for role in Sheet_Role {
			if t[2]!=SHEET_KEYS[role] { continue }
			for _,i in LIGHTBURN_RGB {
				if t[3]==lightburn_code(u8(i)) { return app_execute_command(app,Cmd_Export_Config{action=.Map,role=role,code=u8(i)}) }
			}
		}
		return false
	case: return false
	}
	return app_execute_command(app,c)
}

export_panel :: proc(app: ^App_State,panel: u32) {
	ui,s := &app.ui,&app.exports
	if !s.loaded {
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
	if ui.input.focus_lost || ui.input.mouse_left_dn && !rect_contains(sc.rect,ui.input.mouse_pos) {
		s.menu,s.editing = 0,false
	}
	name := s.selected==0 ? "LightBurn" : export_name(&s.presets[s.selected-1])
	if s.editing {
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
			s.menu,s.editing,s.rename = 0,true,false
			ui_text_input_clear(&s.input)
		}
	}
	ui_section_header(ui,fmt.tprintf("export_map_%d",panel),"LIGHTBURN","SVG",.Sheet)
	colors := export_colors(s)
	for role in Sheet_Role {
		code := colors[role]
		key := int(role)+1
		sig,_ := insp_value(ui,fmt.tprintf("###map_%d_%d",panel,key),SHEET_ROLES[role],lightburn_code(code),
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
				chip := ui_make_box(ui,fmt.tprintf("%s###chip_%d_%d_%d",lightburn_code(i),panel,key,i),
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
	_ = ui_label(ui,fmt.tprintf("%d %s in one SVG###sheet_count_%d",len(app.vector_space.sheet_slots),len(app.vector_space.sheet_slots)==1 ? "sheet" : "sheets",panel),true)
	if ui_button(ui,fmt.tprintf("Export All Sheets...###export_all_%d",panel),accent=true).clicked {
		app_push_command(app,Cmd_Export_Sheets{})
	}
}
