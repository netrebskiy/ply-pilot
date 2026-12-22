package main

import "core:fmt"
import "core:math"
import "core:strconv"
import "core:strings"

// Persistent order. The XML property names double as script keys.
// LPI is derived and never serialized.
LB_Field :: enum {
	fill, speed, minPower, maxPower, numPasses, kerf, tabsEnabled, tabSize,
	tabsUseSpacing, tabSpacing, limitMaxTabs, tabCountMax, tabCount, tabCutPower,
	skipInnerTabs, bidir, crossHatch, interval, angle, LPI,
}
LB_Layer :: [LB_Field]f64
LB_LABELS := [LB_Field]string{
	.fill="Mode",.speed="Speed (mm/s)",.minPower="Min power (%)",.maxPower="Max power (%)",.numPasses="Passes",.kerf="Kerf offset (mm)",
	.tabsEnabled="Auto-generate tabs",.tabSize="Tab size (mm)",.tabsUseSpacing="Placement",.tabSpacing="Spacing (mm)",.limitMaxTabs="Limit tabs per path",
	.tabCountMax="Max tabs per path",.tabCount="Tab count",.tabCutPower="Tab cut power (%)",.skipInnerTabs="Skip Inner Shapes",
	.bidir="Bi-directional fill",.crossHatch="Cross-hatch",.interval="Line interval (mm)",.angle="Scan angle (°)",.LPI="Lines per inch",
}
lb_layer_index :: proc(token: string) -> (u8,bool) {
	idx,ok := strconv.parse_int(token)
	return u8(idx),ok && idx>=0 && idx<30
}

lb_layer :: proc(s: ^Export_Panel,code: u8) -> LB_Layer {
	if s.selected!=0 {
		l := &s.presets[s.selected-1].layers[code]
		if l[.numPasses]!=0 { return l^ }
	}
	return #partial LB_Layer{.fill=f64(int(export_colors(s)[.Engrave]==code)),.numPasses=1,.interval=0.1,.bidir=1,
	        .tabsUseSpacing=1,.tabSize=0.5,.tabSpacing=50,.tabCount=2,.tabCountMax=10}
}

lb_toggle :: proc(f: LB_Field) -> bool {
	return f in bit_set[LB_Field]{.fill,.tabsEnabled,.tabsUseSpacing,.limitMaxTabs,.skipInnerTabs,.bidir,.crossHatch}
}

lb_valid :: proc(f: LB_Field,v: f64) -> bool {
	if !(v>=-1e9 && v<=1e9) { return false }
	if lb_toggle(f) { return v==0 || v==1 }
	#partial switch f {
	case .numPasses,.tabCount,.tabCountMax: return v>=1 && v==math.floor(v)
	case .minPower,.maxPower,.tabCutPower: return v>=0 && v<=100
	case .speed: return v>=0
	case .kerf,.angle: return true
	}
	return v>=0.000001 && (f!=.LPI || v<=25400000)
}

lb_visible :: proc(f: LB_Field,l: ^LB_Layer) -> bool {
	if f<=.numPasses { return true }
	if f>=.bidir { return l[.fill]!=0 }
	if l[.fill]!=0 || f>.tabsEnabled && l[.tabsEnabled]==0 { return false }
	#partial switch f {
	case .tabSpacing,.limitMaxTabs: return l[.tabsUseSpacing]!=0
	case .tabCountMax: return l[.tabsUseSpacing]!=0 && l[.limitMaxTabs]!=0
	case .tabCount: return l[.tabsUseSpacing]==0
	}
	return true
}

lb_roles :: proc(colors: Sheet_Colors,code: u8) -> string {
	b := strings.builder_make(context.temp_allocator)
	for r in Sheet_Role {
		if colors[r]!=code { continue }
		if len(strings.to_string(b))>0 { strings.write_string(&b,", ") }
		strings.write_string(&b,SHEET_ROLES[r])
	}
	return strings.to_string(b)
}

lb_commit :: proc(app: ^App_State) {
	s := &app.exports
	v,ok := strconv.parse_f64(ui_text_input_str(&s.input))
	if !ok { app_set_status(app,"Invalid %s",LB_LABELS[s.field]); return }
	app_push_command(app,Cmd_Export_Config{action=.Layer,code=u8(s.expanded-1),field=s.field,value=v})
}

lb_panel :: proc(app: ^App_State,panel: u32) {
	ui,s := &app.ui,&app.exports
	ui_section_header(ui,fmt.tprintf("layers_%d",panel),"LAYER SETTINGS","",.Sheet)
	for i in 0..<30 {
		code := u8(i)
		roles := lb_roles(export_colors(s),code)
		if roles=="" { continue }
		l := lb_layer(s,code)
		mode := l[.fill]!=0 ? "Fill" : "Line"
		sig,_ := insp_value(ui,fmt.tprintf("###layer_%d_%d",panel,i),fmt.tprintf("%02d · %s",i,roles),mode,swatch=0xff000000|LIGHTBURN_RGB[i],menu=true)
		if sig.clicked { s.expanded,s.editing,s.menu = s.expanded==i+1 ? 0 : i+1,false,0 }
		if s.expanded!=i+1 { continue }
		for f in LB_Field {
			if !lb_visible(f,&l) { continue }
			key := fmt.tprintf("###lb_%d_%d_%s",panel,i,f)
			label := LB_LABELS[f]
			if lb_toggle(f) {
				clicked := false
				if f==.fill || f==.tabsUseSpacing {
					value := f==.fill ? mode : l[f]!=0 ? "Even Spacing" : "Tabs Per Shape"
					toggle,_ := insp_value(ui,key,label,value)
					clicked = toggle.clicked
				} else { clicked = insp_checkbox(ui,key,l[f]!=0,label=label) }
				if clicked { app_push_command(app,Cmd_Export_Config{action=.Layer,code=code,field=f,value=1-l[f]}) }
				continue
			}
			if s.editing && s.field==f { _ = insp_input(ui,key,label,&s.input); continue }
			v := f==.LPI ? 25.4/l[.interval] : l[f]
			value := f==.interval ? fmt.tprintf("%.4f",v) : f==.LPI ? fmt.tprintf("%.2f",v) : fmt.tprintf("%g",v)
			row,_ := insp_value(ui,key,label,value)
			if row.clicked {
				s.editing,s.field,s.menu = true,f,0
				ui_text_input_set(&s.input,value)
				s.input.mark,s.input.cursor = 0,s.input.len
			}
		}
	}
}
