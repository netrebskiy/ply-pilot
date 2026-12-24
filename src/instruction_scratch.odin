package main

import "base:intrinsics"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:slice"

SCRATCH_KEYS := "QWERTASDFGZXCVB"
SCRATCH_SIDE :: 48
SCRATCH_DEFAULTS := [15]Artwork_Preset{0=.Warning,1=.Rotate,2=.Fragile,5=.Motion,6=.Step,7=.Divider,8=.Repeat,9=.Completed}

// Preferences own the actual symbol, never a project string-pool index.
Scratch_Record :: struct {
	magic: u32,
	preset: Artwork_Preset,
	size: Vec2_f64,
	scale,angle: f64,
	tint: u32,
}
Scratch_Asset :: struct {
	record: Scratch_Record,
	blob: []u8,
	pixels: []u32,
}
Scratch_Job :: struct {
	load,done,failed,session: bool,
	first: int,
	assets: []Scratch_Asset,
	swap: int, // one-based destination, borrowed snapshots stay immutable during I/O
	pair: [2]Scratch_Asset,
}
Asset_Scratch :: struct {
	slots: [15]Scratch_Asset,
	job: ^Scratch_Job,
	previous: Scratch_Asset,
	previous_slot: int, // one based, zero means no assignment to undo
	previous_swap,right_slot: int,
	press: Vec2,
	dragging: bool,
	initialized,open,held: bool,
	timer: Timer,
	rect: Rect,
	mouse: Vec2,
	hot,edit: int,
	reveal: bool,
}

scratch_free :: proc(a: ^Scratch_Asset) {
	delete(a.blob)
	delete(a.pixels)
	a^ = {}
}

scratch_destroy :: proc(app: ^App_State) {
	s := &app.scratch
	if j := s.job; j != nil {
		for &a in j.assets { scratch_free(&a) }
		delete(j.assets)
		free(j)
	}
	for &a in s.slots { scratch_free(&a) }
	scratch_free(&s.previous)
	s^ = {}
}

scratch_read :: proc(path: string,a: ^Scratch_Asset) -> bool {
	raw,err := os.read_entire_file(path,context.temp_allocator)
	if err != nil || len(raw)<size_of(Scratch_Record) { return false }
	r: Scratch_Record
	mem.copy(&r,raw_data(raw),size_of(r))
	if r.magic!=0x31535050 || r.preset<.None || r.preset>.Symbol && r.preset!=.Text { return false }
	if r.preset==.Symbol {
		if !(min(r.size.x,r.size.y)>0 && max(r.size.x,r.size.y)<=1e6 && r.scale>0 && r.scale<=1e6 && math.abs(r.angle)<1e8) ||
		   r.tint!=0 && r.tint>>24!=1 { return false }
		blob := raw[size_of(r):]
		if !instr_svg_data_valid(blob) { return false }
		a.blob = slice.clone(blob)
	}
	a.record = r
	return true
}

// Both loading and replacement run on the existing serial I/O lane. Only
// completed results cross into the UI. A failed replacement keeps the old pin.
scratch_io :: proc(data: rawptr) {
	j := cast(^Scratch_Job)data
	defer intrinsics.atomic_store(&j.done,true)
	dir: string
	if !j.session {
		cfg,ok := app_last_project_config_path()
		if ok { dir = filepath.dir(cfg) }
		if !j.load && (dir=="" || os.make_directory_all(dir)!=nil) { j.failed = true; return }
	}
	scratch_files(j,dir)
}

scratch_write :: proc(dir: string,i: int,a: Scratch_Asset) -> bool {
	path := fmt.tprintf("%s/scratch-%c.bin",dir,SCRATCH_KEYS[i])
	record := a.record
	record.magic = 0x31535050
	bytes := make([]u8,size_of(record)+len(a.blob),context.temp_allocator)
	mem.copy(raw_data(bytes),&record,size_of(record))
	copy(bytes[size_of(record):],a.blob)
	tmp := fmt.tprintf("%s.tmp",path)
	return os.write_entire_file(tmp,bytes)==nil && os.rename(tmp,path)==nil
}

scratch_files :: proc(j: ^Scratch_Job,dir: string) {
	if j.swap!=0 {
		if j.session { return }
		// Save the destination before vacating the source.
		if !scratch_write(dir,j.swap-1,j.pair[0]) { j.failed = true; return }
		if !scratch_write(dir,j.first,j.pair[1]) {
			j.failed = true
			_ = scratch_write(dir,j.swap-1,j.pair[1])
		}
		return
	}
	for &a,k in j.assets {
		i := j.first+k
		if j.load {
			path := fmt.tprintf("%s/scratch-%c.bin",dir,SCRATCH_KEYS[i])
			a.record.preset = SCRATCH_DEFAULTS[i]
			if dir!="" && os.is_file(path) && !scratch_read(path,&a) {
				a.record.preset = .None
				j.failed = true
			}
		} else if !j.session && !scratch_write(dir,i,a) { j.failed = true; return }
		p := a.record.preset
		if p<.Fragile { continue }
		blob := a.blob
		if p!=.Symbol { blob = art_symbol_data(p).bytes }
		a.pixels = make([]u32,SCRATCH_SIDE*SCRATCH_SIDE)
		svg_thumbnail(blob,a.pixels,SCRATCH_SIDE,true,a.record.tint,a.record.angle)
	}
}

scratch_finish :: proc(app: ^App_State) {
	s := &app.scratch
	j := s.job
	if j==nil || !intrinsics.atomic_load(&j.done) { return }
	if j.failed { app_set_status(app,"Could not %s asset scratch settings",j.load ? "load" : "save") }
	if j.swap!=0 && !j.failed {
		scratch_free(&s.previous)
		s.previous_slot,s.previous_swap = j.swap,j.first+1
		s.slots[j.first],s.slots[j.swap-1] = j.pair[1],j.pair[0]
		if p := &app.instr.place; p.persistent {
			if p.slot==j.first { p.slot = j.swap-1 }
			else if p.slot==j.swap-1 { p.slot = j.first }
		}
	}
	for &a,k in j.assets {
		i := j.first+k
		if !j.load {
			if j.failed { scratch_free(&a); continue }
			scratch_free(&s.previous)
			s.previous,s.previous_slot,s.previous_swap = s.slots[i],i+1,0
		}
		s.slots[i] = a
	}
	delete(j.assets)
	free(j)
	s.job = nil
}

scratch_dispatch :: proc(app: ^App_State,first: int,asset: Scratch_Asset = {},swap := 0) -> bool {
	s := &app.scratch
	j := new(Scratch_Job,app.allocator)
	j.load,j.first,j.session = first<0,max(0,first),app.headless
	if swap!=0 {
		j.swap,j.pair = swap,{s.slots[first],s.slots[swap-1]}
	} else {
		j.assets = make([]Scratch_Asset,j.load ? len(s.slots) : 1,app.allocator)
		if !j.load { j.assets[0] = asset }
	}
	s.job = j
	if app.headless {
		context.allocator = app.allocator
		scratch_io(j)
		scratch_finish(app)
	} else if !io_worker_dispatch(&app.io,{proc_fn=scratch_io,user_data=j}) {
		j.failed,j.done = true,true
		scratch_finish(app)
		return false
	}
	return true
}

scratch_poll :: proc(app: ^App_State) {
	s := &app.scratch
	if s.job!=nil { scratch_finish(app) }
	if app.studio==.Instructions && !s.initialized && !app.headless {
		s.initialized = scratch_dispatch(app,-1)
	}
}

scratch_palette :: proc(app: ^App_State,items: ^[dynamic]Palette_Item) {
	s := &app.scratch
	if len(app.instr.selected)==1 {
		for id in app.instr.selected {
			i := property_slot(&app.instr,id)
			if id>>32==1 && i>=0 && app.instr.objects[i].kind==.SVG {
				o := app.instr.objects[i]
				append(items,Palette_Item{"Use selected SVG","",Cmd_Instr{action=.Assign_Asset,preset=.Symbol,id=instr_svg(o).id,keep=true}})
			}
		}
	}
	append(items,Palette_Item{"Import SVG…","",Cmd_Instr{action=.Assign_Asset,preset=.Import}})
	if s.slots[s.edit].record.preset!=.None { append(items,Palette_Item{"Clear slot","",Cmd_Instr{action=.Assign_Asset}}) }
	if s.previous_slot==s.edit+1 { append(items,Palette_Item{"Undo slot change","",Cmd_Instr{action=.Assign_Asset,add=true}}) }
	artwork_palette(app,items,true)
}

scratch_assign :: proc(app: ^App_State,c: Cmd_Instr) -> bool {
	s := &app.scratch
	i := c.reference==0 ? s.edit : int(c.reference)-1
	if i<0 || i>=len(s.slots) || s.job!=nil { return false }
	if !s.initialized { s.initialized = scratch_dispatch(app,-1); if !s.initialized || s.job!=nil { return false } }
	if c.action==.Move_Asset {
		if c.reference==0 || c.id==0 || int(c.id)>len(s.slots) || c.id==c.reference || s.slots[i].record.preset==.None { return false }
		return scratch_dispatch(app,i,swap=int(c.id))
	}
	a := Scratch_Asset{record={preset=c.preset}}
	if c.add {
		if s.previous_slot!=i+1 { return false }
		if s.previous_swap!=0 { return scratch_dispatch(app,i,swap=s.previous_swap) }
		a.record = s.previous.record
		if len(s.previous.blob)>0 { a.blob = slice.clone(s.previous.blob,app.allocator) }
	} else if c.preset==.Import {
		data: Instr_SVG_Data
		if c.graphic!=nil { data = c.graphic^ }
		else if app.headless { data = instr_read_svg(c.text,context.temp_allocator) }
		else {
			path,ok := platform_dialog_file(app.dialog_ctx,false,"",context.temp_allocator,"svg")
			if !ok || !app_dispatch_async_load(app,.Instruction_SVG,path) { return false }
			app.async_load.scratch_slot = i+1
			return true
		}
		if len(data.bytes)==0 { return false }
		a.record = {preset=.Symbol,size=data.size,scale=12/max(data.size.x,data.size.y)}
		a.blob = slice.clone(data.bytes,app.allocator)
	} else if c.preset==.Symbol {
		found := false
		for o in app.instr.objects {
			if o.kind!=.SVG || c.keep && !app.instr.selected[instr_object_id(o)] { continue }
			g := instr_svg(o)
			if g.id!=c.id { continue }
			a.record = {preset=.Symbol,size=g.size,scale=12/max(g.size.x,g.size.y)}
			if c.keep { a.record.scale,a.record.angle,a.record.tint = art_scale(o),o.angle,g.tint }
			a.blob = slice.clone(transmute([]u8)str_pool_get(&app.vector_space.str_pool,g.id),app.allocator)
			found = true
			break
		}
		if !found { return false }
	}
	return scratch_dispatch(app,i,a)
}

scratch_pick :: proc(app: ^App_State,i: int) -> bool {
	s := &app.scratch
	if !s.initialized { s.initialized = scratch_dispatch(app,-1) }
	if i<0 || i>=len(s.slots) { return false }
	a := &s.slots[i]
	r := a.record
	if r.preset==.None || !artwork_begin(app,{preset=r.preset}) { return false }
	p := &app.instr.place
	if r.preset==.Symbol {
		sp := &app.vector_space.str_pool
		p.stamp = art_stamp({size=r.size,tint=r.tint,id=str_pool_intern(sp,string(a.blob))})
		p.stamp.scale,p.stamp.angle = r.scale,r.angle
	}
	p.persistent,p.slot = true,i
	s.open = false
	return true
}

scratch_open :: proc(app: ^App_State,mouse: Vec2,held: bool) -> bool {
	s,b := &app.scratch,app.instr.board.rect
	if app.studio!=.Instructions || app.instr.edit.mode!=.None || app.instr.inserting_page ||
	   app.instr.place.preset!=.None && !app.instr.place.persistent || rect_width(b)<40 || rect_height(b)<30 { return false }
	if !s.initialized { s.initialized = scratch_dispatch(app,-1) }
	// Flip the popup, never the keyboard layout.
	side := math.floor(min(app.ui.font_size*6,(rect_width(b)-10)/5,(rect_height(b)-10)/3))
	w,h := 5*side+8,3*side+8
	x := mouse.x+12+w<=b.x1 ? mouse.x+12 : mouse.x-12-w
	y := mouse.y+12+h<=b.y1 ? mouse.y+12 : mouse.y-12-h
	x,y = clamp(math.round(x),b.x0,b.x1-w),clamp(math.round(y),b.y0,b.y1-h)
	s.rect,s.mouse,s.hot = {x,y,x+w,y+h},mouse,-1
	s.right_slot,s.dragging = 0,false
	s.open,s.held,s.timer = true,held,timer_start()
	return true
}

scratch_choose :: proc(app: ^App_State,i: int,edit,release: bool) {
	s := &app.scratch
	if i<0 || i>=len(s.slots) { s.open = false; return }
	if s.job!=nil { if release { s.open = false }; return }
	if edit || s.slots[i].record.preset==.None {
		s.open = false
		if release { return }
		s.edit,s.hot,s.reveal = i,i,true
		// Defer activation until the opening key and its WM_CHAR have both been routed.
		app_push_command(app,Cmd_Open_Palette{kind=.Scratch})
		return
	}
	_ = app_execute_command(app,Cmd_Instr{action=.Pick_Asset,id=u32(i+1)})
}

scratch_key :: proc(app: ^App_State,key: UI_Key_Event) {
	s := &app.scratch
	if key.repeated || key.vk==0 { return }
	if key.vk==VK_ESCAPE { s.open = false; return }
	if s.right_slot!=0 { return }
	if key.ctrl || key.alt { return }
	switch key.vk {
	case VK_RETURN: if s.hot>=0 { scratch_choose(app,s.hot,false,false) }; return
	case VK_LEFT,VK_RIGHT,VK_UP,VK_DOWN:
		delta := key.vk==VK_LEFT ? -1 : key.vk==VK_RIGHT ? 1 : key.vk==VK_UP ? -5 : 5
		s.hot = s.hot<0 ? 0 : (s.hot+delta+15)%15
		return
	}
	vk := key.scan==0 ? key.vk : studio_key(key.scan)
	if vk=='A' && s.held { return }
	if vk=='A' && key.shift { s.open = false; return }
	for ch,i in SCRATCH_KEYS {
		if vk==u32(ch) { scratch_choose(app,i,false,s.held); return }
	}
}

scratch_cell :: proc(b: Rect,m: Vec2) -> int {
	p := (m-{b.x0+4,b.y0+4})/((rect_width(b)-8)/5)
	if p.x>=0 && p.y>=0 && p.x<5 && p.y<3 { return int(p.y)*5+int(p.x) }
	return -1
}

scratch_pointer :: proc(app: ^App_State,input: ^UI_Input) {
	s := &app.scratch
	if app.studio!=.Instructions || input.focus_lost { s.open = false; return }
	click,right,release := input.mouse_left_dn,input.mouse_right_dn,input.mouse_right_up
	input.mouse_left_dn,input.mouse_left,input.mouse_left_up,input.mouse_left_dbl = false,false,false,false
	input.mouse_right_dn,input.mouse_right,input.mouse_right_up = false,false,false
	input.mouse_middle_dn,input.mouse_middle,input.mouse_middle_up = false,false,false
	input.mouse_wheel,input.touch_pan = 0,{}
	if s.mouse!=input.mouse_pos || click || right {
		s.mouse,s.hot = input.mouse_pos,scratch_cell(s.rect,input.mouse_pos)
	}
	if right && s.job==nil {
		s.press = input.mouse_pos-input.mouse_right_travel
		s.right_slot,s.dragging,s.held = scratch_cell(s.rect,s.press)+1,false,false
		if s.right_slot==0 { s.open = false; return }
	}
	if s.right_slot!=0 {
		from := s.right_slot-1
		if canvas_drag_started(s.mouse-s.press) { s.dragging = true }
		if !release { return }
		s.right_slot = 0
		if !s.dragging && s.hot==from { scratch_choose(app,from,true,false) }
		else if s.hot>=0 && s.hot!=from && s.slots[from].record.preset!=.None {
			_ = app_execute_command(app,Cmd_Instr{action=.Move_Asset,reference=u32(from+1),id=u32(s.hot+1)})
		}
		s.dragging = false
		return
	}
	if click { scratch_choose(app,s.hot,false,false); return }
	if s.held && !input.a_held {
		s.held = false
		if timer_elapsed_ms(s.timer)>=250 { scratch_choose(app,s.hot,false,true) }
	}
}

scratch_draw :: proc(app: ^App_State) {
	ui,s := &app.ui,&app.scratch
	b := s.rect
	clip := [4]f32{b.x0,b.y0,b.x1,b.y1}
	accent := ui_theme_color(ui,.Selection_Outline)
	tint := ui_glass_tint(&ui.draw_list,ui_theme_color(ui,.Floating))
	ui_push_quad(&ui.draw_list,{rect=clip,clip_rect=clip,color=tint,border_color=ui_theme_color(ui,.Border_Focused),flags_border=1<<20,corner_radius=2})
	unit := (rect_width(b)-8)/5
	for _,i in s.slots {
		source := i
		if s.dragging && s.right_slot>0 && s.hot>=0 && s.slots[s.right_slot-1].record.preset!=.None {
			if i==s.hot { source = s.right_slot-1 }
			else if i==s.right_slot-1 { source = s.hot }
		}
		a := &s.slots[source]
		x,y := b.x0+4+f32(i%5)*unit,b.y0+4+f32(i/5)*unit
		active := i==s.hot
		if active {
			ui_push_quad(&ui.draw_list,{rect={x+2,y+1,x+unit-2,y+unit-2},clip_rect=clip,color=ui_apply_alpha(accent,0.80),corner_radius=2})
		}
		cx,cy := math.round(x+unit/2),math.round(y+unit*0.45)
		r := math.floor(unit*0.33)
		if len(a.pixels)>0 {
			thumbnail_emit(ui,a.pixels,SCRATCH_SIDE,{cx-r,cy-r,cx+r,cy+r},b)
		} else if a.record.preset==.None {
			cy = math.round(y+unit/2)
			size := math.round(unit*0.24)
			ui_push_quad(&ui.draw_list,{rect={cx-r,cy-r,cx+r,cy+r},clip_rect=clip,uv_rect={f32(UI_Icon.Plus),1.5,size,0},
			              color=active ? 0xffffffff : ui_theme_color(ui,.Border_Focused),flags_border=8})
		} else {
			icon,color := artwork_icon(ui,a.record.preset,0xff59bf28)
			ui_push_quad(&ui.draw_list,{rect={cx-r,cy-r,cx+r,cy+r},clip_rect=clip,uv_rect={f32(icon),1.6,2*r-4,0},color=color,flags_border=8})
		}
		cap := UI_Box{text_color=0xffffffff,text_align_center=true}
		ui_shortcut_key(ui,&cap,SCRATCH_KEYS[i:i+1])
		side := cap.pref_size[1].value
		right,bottom := x+unit-2,y+unit-2
		cap.rect = {right-side,bottom-side,right,bottom}
		ui_emit_box_recursive(ui,&cap,b)
	}
}


// The assignment menu uses the same field, scroll model and keyboard reveal
// as the font dropdown. Keep the edited slot visible underneath it.
scratch_dropdown :: proc(app: ^App_State) {
	ui,s,p := &app.ui,&app.scratch,&app.palette
	items := palette_results(app)
	p.sel_idx = clamp(p.sel_idx,0,max(0,len(items)-1))
	b := s.rect
	unit := (rect_width(b)-8)/5
	x,y := b.x0+4+f32(s.edit%5)*unit,b.y0+4+f32(s.edit/5)*unit
	hint := fmt.tprintf("Find asset · %c",SCRATCH_KEYS[s.edit])
	d,ok := search_dropdown_begin(ui,"scratch",hint,&p.input,{x,y,x+unit,y+unit},len(items),p.sel_idx,s.reveal,corner=true)
	if !ok {
		app_push_command(app,Cmd_Open_Palette{kind=.None})
		return
	}
	defer search_dropdown_end(ui,d,len(items))
	s.reveal = false
	if len(items)==0 { _ = ui_label(ui,"No matching assets",true,1.6); return }
	for i in d.first..<d.last {
		item := items[i].item
		cmd := item.cmd.(Cmd_Instr)
		row := ui_button(ui,fmt.tprintf("###scratch_option_%d",i),0,i==p.sel_idx)
		row.box.flags -= {.Draw_Text}
		row.box.pref_size = {ui_pct(1,0),ui_px(d.row_h,1)}
		row.box.child_layout_axis = .X
		row.box.padding = {4,2}
		ui_push_parent(ui,row.box)
		if cmd.preset!=.Import && cmd.preset!=.None {
			art_palette_sample(app,cmd,i-d.first,d.row_h-4)
		} else {
			icon := cmd.add ? UI_Icon.Arrow_Left : cmd.preset==.Import ? UI_Icon.Plus : UI_Icon.Trash
			_ = ui_icon_box(ui,"",icon,ui_theme_color(ui,.Text_Muted),d.row_h+1)
		}
		label := ui_label(ui,item.title)
		label.pref_size = {ui_fill(),ui_pct(1,0)}
		label.flags += {.Clip}
		current := &s.slots[s.edit]
		if cmd.preset!=.None && cmd.preset==current.record.preset &&
		   (cmd.preset!=.Symbol || !cmd.keep && string(current.blob)==str_pool_get(&app.vector_space.str_pool,cmd.id)) {
			_ = ui_icon_box(ui,"",.Check,ui_theme_color(ui,.Text_Accent))
		}
		ui_pop_parent(ui)
		if row.clicked && rect_contains(d.list.rect,ui.input.mouse_pos) { palette_choose(app,item.cmd) }
	}
}

