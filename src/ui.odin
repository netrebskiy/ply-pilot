package main

import "core:c"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:mem/virtual"
import "core:strings"
import "core:unicode/utf8"
import stbtt "vendor:stb/truetype"

UI_BOX_TABLE_SIZE :: 4096
UI_FONT_ATLAS_W :: 512
UI_FONT_ATLAS_H :: 1536
UI_FONT_FIRST_CHAR :: 32
UI_FONT_NUM_CHARS :: 96
UI_STACK_MAX :: 64
UI_MAX_KEY_EVENTS :: 16

PANEL_POOL_MAX :: 64
PANEL_MAX_TABS :: 16
PANEL_NULL :: max(u32)

UI_Axis :: enum int {
	X = 0,
	Y = 1,
}

ui_axis_flip :: proc(a: UI_Axis) -> UI_Axis {
	return (a == .X) ? .Y : .X
}

UI_Size_Kind :: enum {
	Null,
	Pixels,
	Text_Content,
	Percent_Of_Parent,
	Children_Sum,
}

UI_Size :: struct {
	kind:       UI_Size_Kind,
	value:      f32,
	strictness: f32, // 0.0 = fully flexible, 1.0 = rigid
}

UI_Cursor_Kind :: enum u8 {
	Arrow,
	Size_WE,
	Size_NS,
	Size_NWSE,
	Size_NESW,
	Hand,
	IBeam,
}

UI_Theme_Tag :: enum u8 {
	Root,
	Inspector,
	Inspector_Header,
	Property_Label,
	Property_Field,
	Toolbar,
	Floating,
	Accent,
	Button,
	Button_Hot,
	Button_Active,
	Selected,
	Selection_Outline,
	Border,
	Border_Focused,
	Text,
	Text_Muted,
	Text_Accent,
	Axis_X, Axis_Y, Axis_Z, Axis_Normal,
	Success,
	Danger,
	Danger_Bg,
	Warning,
}

UI_Box_Flag :: enum u32 {
	Clickable,
	Drop_Site,
	Scroll_Y,
	Allow_Overflow_X,
	Allow_Overflow_Y,
	Floating_X,
	Floating_Y,
	Skip_View_Off_Y,
	Draw_Background,
	Draw_Border,
	Draw_Drop_Shadow,
	Draw_Glass,
	Draw_Text,
	Draw_Icon,
	Draw_Leader,
	Draw_Hot_Effects,
	Draw_Active_Effects,
	Clip,
}

UI_Icon :: enum u8 {
	None          = 0,
	Chevron_Right = 1,
	Chevron_Down  = 2,
	Cube          = 3,
	Assembly      = 4,
	Sheet         = 5,
	Flat_Part     = 6,
	Tag           = 7,
	Check         = 8,
	Warning       = 9,
	Missing       = 10,
	Plus          = 11,
	Minus         = 12,
	Link          = 13,
	Flip          = 14,
	Arrow_Left    = 18,
	Arrow_Right   = 19,
	Checkout      = 21,
	Trash         = 22,
	Bold          = 23,
	Italic        = 24,
	Align_Left    = 25,
	Align_Center  = 26,
	Align_Right   = 27,
	Eye           = 28,
	Eye_Off       = 29,
	Eye_Mixed     = 30,
	Close,
	Maximize,
	Restore,
	Save,
	Layout,
	Tree,
	Sliders,
	Table,
	History,
	Eyedropper,
	Connections,
	Pick,
}

UI_Box_Flags :: bit_set[UI_Box_Flag; u32]

// Flat 64-byte GPU quad struct matching UI_SHADER_HLSL verbatim
// flags_border: low 16 bits = flags (bit 0 = font glyph, bit 1 = soft drop shadow), high 16 bits = border_px * 16
UI_Quad :: struct {
	rect:          [4]f32, // x0, y0, x1, y1
	clip_rect:     [4]f32, // x0, y0, x1, y1
	uv_rect:       [4]f32, // u0, v0, u1, v1
	color:         u32,    // RGBA8
	border_color:  u32,    // RGBA8
	corner_radius: f32,
	flags_border:  u32,
}

#assert(size_of(UI_Quad) == 64)
#assert(offset_of(UI_Quad,rect)==0 && offset_of(UI_Quad,clip_rect)==16 && offset_of(UI_Quad,uv_rect)==32)
#assert(offset_of(UI_Quad,color)==48 && offset_of(UI_Quad,border_color)==52)
#assert(offset_of(UI_Quad,corner_radius)==56 && offset_of(UI_Quad,flags_border)==60)

UI_Draw_List :: struct {
	hollow_frames: bool,
	graphs: ^Graph_View,
	quads: []UI_Quad,
	count: int,
	storage: ^[dynamic]UI_Quad,
	chrome_start: int,
	glass_starts: [dynamic]int, // Background quad indices in paint order

}

UI_Glyph :: struct {
	u0, v0, u1, v1: f32,
	x0, y0, x1, y1: f32,
	x_advance:      f32,
}

UI_Font :: struct {
	atlas_pixels: []u8,
	atlas_w:      int,
	atlas_h:      int,
	pixel_height: f32,
	ascent:       f32,
	line_height:  f32,
	glyphs:       [UI_FONT_NUM_CHARS]UI_Glyph,
	unicode_keys: [512]rune,
	unicode_glyphs: [512]UI_Glyph,
	unicode_count: int,
	unicode_dirty: bool,
}

UI_Key_Event :: struct {
	scan:      u32,
	vk:        u32,
	repeated:  bool,
	char_rune: rune,
	ctrl:      bool,
	shift:     bool,
	alt:       bool,
}

UI_Input :: struct {
	mouse_pos:       Vec2,
	mouse_delta:     Vec2,
	mouse_wheel:     f32,
	touch_scroll:    Vec2,
	touch_pan:       Vec2,
	touch_zoom:      f32,
	touch_routed:    bool,
	touch_end:       bool,
	mouse_left:      bool,
	mouse_left_dn:   bool,
	mouse_left_travel: Vec2, // Motion since button down within this input frame.
	mouse_left_up:   bool,
	mouse_left_dbl:  bool,
	mouse_right:     bool,
	mouse_right_travel: Vec2,
	mouse_right_dn:  bool,
	mouse_right_up:  bool,
	mouse_middle:    bool,
	mouse_middle_dn: bool,
	mouse_middle_up: bool,
	ctrl:            bool,
	shift:           bool,
	alt:             bool,
	w_held:          bool,
	z_held, focus_lost: bool,
	a_held:          bool,
	e_held:          bool,
	r_held:          bool,
	g_held, s_held, d_held: bool,
	keys:            [UI_MAX_KEY_EVENTS]UI_Key_Event,
	key_count:       int,
	viewport_w:      f32,
	viewport_h:      f32,
	dt:              f32,
}

// Flat consumed Input_Event[64] queue for 4-stage I1 event routing
// (Text -> Active_Modal -> Global/UI Chrome -> Focused Studio).
INPUT_MAX_EVENTS :: 64

Input_Event_Kind :: enum u8 {
	None,
	Key,
	Mouse_Down,
	Mouse_Up,
	Mouse_Double,
	Mouse_Move,
	Mouse_Wheel,
	Focus_Lost,
}

Input_Mouse_Button :: enum u8 {
	None,
	Left,
	Right,
	Middle,
}

Input_Event :: struct {
	kind:      Input_Event_Kind,
	button:    Input_Mouse_Button,
	consumed:  bool,
	key:       UI_Key_Event,
	mouse_pos: Vec2,
	delta:     Vec2,
	wheel:     f32,
	ctrl:      bool,
	shift:     bool,
	alt:       bool,
}

Input_Queue :: struct {
	events: [INPUT_MAX_EVENTS]Input_Event,
	count:  int,
}

input_queue_push :: proc(q: ^Input_Queue, ev: Input_Event) {
	if q.count >= INPUT_MAX_EVENTS { return }
	q.events[q.count] = ev
	q.count += 1
}

input_event_consume :: proc(ev: ^Input_Event) {
	ev.consumed = true
}

input_queue_from_keys :: proc(input: UI_Input) -> Input_Queue {
	q: Input_Queue
	for i in 0 ..< min(input.key_count, UI_MAX_KEY_EVENTS) {
		ke := input.keys[i]
		input_queue_push(&q, Input_Event{
			kind      = .Key,
			key       = ke,
			mouse_pos = input.mouse_pos,
			ctrl      = ke.ctrl,
			shift     = ke.shift,
			alt       = ke.alt,
		})
	}
	return q
}

UI_Signal :: struct {
	box:            ^UI_Box,
	hovering:       bool,
	pressed:        bool,
	released:       bool,
	clicked:        bool,
	double_clicked: bool,
	right_clicked:  bool,
	middle_clicked: bool,
	dragging:       bool,
	drag_delta:     Vec2,
}

UI_Box :: struct {
	// Persistent hash table / free list link
	hash_next:         ^UI_Box,
	key:               u64,
	last_frame_index:  u64,

	// Per-frame intrusive hierarchy
	first:             ^UI_Box,
	last:              ^UI_Box,
	next:              ^UI_Box,
	prev:              ^UI_Box,
	parent:            ^UI_Box,
	child_count:       int,

	// Per-frame configuration
	flags:             UI_Box_Flags,
	wheel:             ^Color_Picker,
	thumbnail:         ^Art_Thumbnail,
	histogram:         []f32,
	histogram_cursor:  int, // One-based sample from the right.
	histogram_ms:      f32,
	label:             string,
	pref_size:         [2]UI_Size,
	min_size:          [2]f32,
	fixed_pos:         [2]f32,
	child_layout_axis: UI_Axis,
	padding:           [2]f32,
	gap:               f32,
	bg_color:          u32,
	hot_bg_color:      u32,
	active_bg_color:   u32,
	border_color:      u32,
	text_color:        u32,
	corner_radius:     f32,
	border_px:         f32,
	text_align_center: bool,
	icon:              UI_Icon,
	icon_size:         f32,
	hover_cursor:      UI_Cursor_Kind,
	transparency:      f32,
	squish:            f32,

	// Layout solver outputs (persist across frames for next-frame hit testing)
	calc_size:         [2]f32,
	rel_pos:           [2]f32,
	rect:              Rect,

	// Persistent exponential animation & scroll state
	hot_t:             f32,
	active_t:          f32,
	view_off_y:        f32,
	view_off_target_y: f32,
	view_bounds_y:     f32,
	anim_val:          f32,
	anim_init:         bool,
	collapsed:         bool,
}

UI_Theme :: struct {
	colors: [UI_Theme_Tag]u32,
}

UI_Stack :: struct($T: typeid) {
	items:    [UI_STACK_MAX]T,
	depth:    int,
	auto_pop: bool,
}

// --- Typed Domain Views & Alternating-Axis Panel Tree (RAD Debugger Pattern) ---

View_Kind :: enum u8 {
	Design_Space   = 0,
	Vector_Space   = 1,
	Outliner       = 2,
	Inspector      = 3,
	Export_Log     = 5,
	Versions       = 6,
	Profiler       = 7,
	BOM            = 9,
	Step_3D = 10,
	Instructions_Canvas = 11,
	Export = 12,
	Joint_Features = 13,
	Connections_Graph = 14,
}

Panel_Split_Dir :: enum u8 {
	Left  = 0,
	Right = 1,
	Up    = 2,
	Down  = 3,
}

Panel_Tab_Side :: enum u8 {
	Top    = 0,
	Bottom = 1,
}

Panel_Tab :: struct {
	view_id: u32,
	kind:    View_Kind,
}

UI_TEXT_INPUT_CAP :: 128

// Cursor and selection are UTF-8 byte offsets.
UI_Text_Input :: struct {
	multiline: bool,
	first_line: int,
	scroll_x: f32,
	buf:    [UI_TEXT_INPUT_CAP]u8,
	len:    int,
	cursor: int, // Caret byte index in [0..len]
	mark:   int, // Selection anchor in [0..len]; selection active when cursor != mark
}

Panel_Node :: struct {
	alive:         bool,
	first:         u32,
	last:          u32,
	next:          u32,
	prev:          u32,
	parent:        u32,
	child_count:   int,

	split_axis:    UI_Axis,
	pct_of_parent: f32,
	tab_side:      Panel_Tab_Side,

	tabs:          [PANEL_MAX_TABS]Panel_Tab,
	tab_count:     int,
	selected_tab:  int,

	// Per-pane Ctrl+F inline search state (reuses UI_Text_Input)
	search_open:    bool,
	search_input:   UI_Text_Input,
	search_sel_idx: int,
}

UI_Window_Action :: enum u8 {
	None,
	Minimize,
	Toggle_Maximize,
	Close,
}

UI_Box_Select :: struct {
	active:    bool,
	in_vector: bool,
	start_pos: Vec2,
	end_pos:   Vec2,
}

Panel_Tree :: struct {
	nodes:        [PANEL_POOL_MAX]Panel_Node,
	root:         u32,
	focused:      u32,
	zoom_root:    u32,
	next_view_id: u32,
}

UI_Drag_Tab_State :: struct {
	active:       bool,
	src_panel:    u32,
	src_tab_idx:  int,
	view_id:      u32,
	kind:         View_Kind,
	start_pos:    Vec2,
	has_preview:  bool,
	preview_rect: Rect,
}

UI_State :: struct {
	persist_arena:      virtual.Arena,
	frame_arena:        virtual.Arena,
	box_table:          [UI_BOX_TABLE_SIZE]^UI_Box,
	free_box_list:      ^UI_Box,
	root:               ^UI_Box,
	floating_root:      ^UI_Box,

	// Scoped context stacks
	parent_stack:       UI_Stack(^UI_Box),
	cursor_stack:       UI_Stack(UI_Cursor_Kind),

	frame_index:        u64,
	elapsed_sec:        f64,
	hot_key:            u64,
	active_key:         u64,
	drag_start_pos:     Vec2,
	drag_store:         [4]f32,
	ui_anim_snap:        bool,
	animating:          bool,
	mouse_over_ui:      bool,
	cursor_kind:        UI_Cursor_Kind,
	font_size:          f32,
	property_width:     f32, // Available row width while building a compact property pane.
	font_dirty:         bool,

	drag_tab:            UI_Drag_Tab_State,
	drop_hot_key:        u64,
	box_select:          UI_Box_Select,
	pane_frames:         [PANEL_POOL_MAX]Pane_Frame,
	pane_count:          int,

	// Custom borderless titlebar state (read by Win32 WM_NCHITTEST & window controls)
	titlebar_h:          f32,
	titlebar_hit_rects:  [16]Rect,
	titlebar_hit_count:  int,
	window_maximized:    bool,
	window_action:       UI_Window_Action,

	input:               UI_Input,
	theme:              UI_Theme,
	font:               UI_Font,
	draw_list:          UI_Draw_List,
	draw_storage:       [dynamic]UI_Quad,

	// Solved viewport rects for Design Space (3D) and Vector Space (2D)
	design_rect:        Rect,
	vector_rect:        Rect,
	has_design_rect:    bool,
	has_vector_rect:    bool,
	content_rect:       Rect,
}

// --- View Metadata ---

view_kind_title :: proc(kind: View_Kind) -> string {
	switch kind {
	case .Design_Space:
		return "3D"
	case .Vector_Space:
		return "Arrange"
	case .Outliner:
		return "Outliner"
	case .Inspector:
		return "Inspector"
	case .Connections_Graph: return "Connections graph"
	case .Joint_Features: return "Joint Features"
	case .Export: return "Export"
	case .Export_Log:
		return "Export Log"
	case .Versions:
		return "Versions"
	case .Step_3D: return "Step 3D"
	case .Instructions_Canvas: return "Canvas"
	case .BOM:
		return "Arrangement Analysis"
	case .Profiler:
		return "Debug Profiler"
	}
	return "View"
}

view_kind_from_name :: proc(name: string) -> (View_Kind, bool) {
	lower := strings.to_lower(name, context.temp_allocator)
	switch lower {
	case "step_3d": return .Step_3D, true
	case "canvas": return .Instructions_Canvas, true
	case "3d", "design", "design_space":
		return .Design_Space, true
	case "arrange", "vector", "vector_space":
		return .Vector_Space, true
	case "outliner":
		return .Outliner, true
	case "inspector", "properties", "props":
		return .Inspector, true
	case "connections_graph": return .Connections_Graph, true
	case "joint_features": return .Joint_Features, true
	case "export": return .Export, true
	case "log", "export_log":
		return .Export_Log, true
	case "versions", "version", "history", "versions_inspector":
		return .Versions, true
	case "arrangement_analysis", "parts_list", "bom", "components":
		return .BOM, true
	case "profiler", "debug_profiler":
		return .Profiler, true
	}
	return .Design_Space, false
}

// --- Built-in Semantic Tag Theme (Dark Black + Crisp White Highlights) ---

UI_DEFAULT_FONT_SIZE :: f32(13)

UI_Chrome :: struct {
	bar, icon, pad: f32,
}

ui_chrome :: proc(ui: ^UI_State) -> UI_Chrome {
	scale := ui.font_size / UI_DEFAULT_FONT_SIZE
	return {math.round(20*scale), math.round(12*scale), math.round(4*scale)}
}

ui_default_theme :: proc() -> UI_Theme {
	t: UI_Theme
	t.colors[.Root]             = pack_rgba8(9, 9, 11, 255)
	t.colors[.Inspector]        = pack_rgba8(19, 19, 22, 255)
	t.colors[.Inspector_Header] = pack_rgba8(29, 29, 34, 255)
	t.colors[.Property_Label]   = pack_rgba8(169, 171, 182, 255)
	t.colors[.Property_Field]   = pack_rgba8(0, 0, 0, 255)
	t.colors[.Toolbar]          = pack_rgba8(14, 14, 16, 255)
	t.colors[.Floating]         = pack_rgba8(13, 13, 15, 252)
	t.colors[.Accent]           = pack_rgba8(242, 242, 246, 255)
	t.colors[.Button]           = pack_rgba8(20, 20, 24, 255)
	t.colors[.Button_Hot]       = pack_rgba8(34, 34, 40, 255)
	t.colors[.Button_Active]    = pack_rgba8(54, 54, 62, 255)
	t.colors[.Selected]          = pack_rgba8(33, 34, 39, 255)
	t.colors[.Selection_Outline] = pack_rgba8(64, 156, 255, 255)
	t.colors[.Border]            = pack_rgba8(37, 38, 43, 255)
	t.colors[.Border_Focused]   = pack_rgba8(134, 140, 151, 255)
	t.colors[.Text]             = pack_rgba8(240, 240, 244, 255)
	t.colors[.Text_Muted]       = pack_rgba8(136, 143, 156, 255)
	t.colors[.Text_Accent]      = pack_rgba8(255, 255, 255, 255)
	t.colors[.Axis_X] = pack_rgba8(239,89,99,255)
	t.colors[.Axis_Y] = pack_rgba8(123,208,82,255)
	t.colors[.Axis_Z] = pack_rgba8(78,148,248,255)
	t.colors[.Axis_Normal] = pack_rgba8(246,186,73,255)
	t.colors[.Success]       = pack_rgba8(72, 214, 122, 255)
	t.colors[.Danger]     = pack_rgba8(238, 86, 86, 255)
	t.colors[.Danger_Bg]  = pack_rgba8(48, 18, 20, 255)
	t.colors[.Warning]    = pack_rgba8(244, 184, 64, 255)
	return t
}

ui_register_titlebar_hit :: proc(ui: ^UI_State, r: Rect) {
	if ui.titlebar_hit_count < len(ui.titlebar_hit_rects) {
		ui.titlebar_hit_rects[ui.titlebar_hit_count] = r
		ui.titlebar_hit_count += 1
	}
}

ui_theme_color :: proc(ui: ^UI_State, tag: UI_Theme_Tag) -> u32 {
	return ui.theme.colors[tag]
}

// --- Sizing Helpers (Em-Scaled & Pixel-Snapped) ---

ui_px :: proc(v: f32, strictness: f32 = 1.0) -> UI_Size {
	return UI_Size{kind = .Pixels, value = v, strictness = strictness}
}

ui_em :: proc(ui: ^UI_State, mult: f32, strictness: f32 = 1.0) -> UI_Size {
	return UI_Size{kind = .Pixels, value = math.round(ui.font_size * mult), strictness = strictness}
}

ui_pct :: proc(pct: f32, strictness: f32 = 0.0) -> UI_Size {
	return UI_Size{kind = .Percent_Of_Parent, value = pct, strictness = strictness}
}

ui_text_dim :: proc(extra_px: f32 = 0, strictness: f32 = 1.0) -> UI_Size {
	return UI_Size{kind = .Text_Content, value = extra_px, strictness = strictness}
}

ui_children_sum :: proc(strictness: f32 = 1.0) -> UI_Size {
	return UI_Size{kind = .Children_Sum, value = 0, strictness = strictness}
}

ui_fill :: proc() -> UI_Size {
	return UI_Size{kind = .Null, value = 0, strictness = 0.0}
}

// --- Context Stack Operations ---

ui_stack_push :: proc(s: ^UI_Stack($T), val: T) {
	assert(s.depth < UI_STACK_MAX)
	s.items[s.depth] = val
	s.depth += 1
}

ui_stack_pop :: proc(s: ^UI_Stack($T)) {
	assert(s.depth > 0)
	s.depth -= 1
}

ui_stack_set_next :: proc(s: ^UI_Stack($T), val: T) {
	ui_stack_push(s, val)
	s.auto_pop = true
}

ui_stack_top :: proc(s: ^UI_Stack($T), fallback: T) -> T {
	if s.depth <= 0 {
		return fallback
	}
	return s.items[s.depth - 1]
}

ui_stack_auto_pop :: proc(s: ^UI_Stack($T)) {
	if s.auto_pop && s.depth > 0 {
		s.depth -= 1
		s.auto_pop = false
	}
}

ui_push_parent :: proc(ui: ^UI_State, box: ^UI_Box) { ui_stack_push(&ui.parent_stack, box) }
ui_pop_parent :: proc(ui: ^UI_State) { ui_stack_pop(&ui.parent_stack) }
ui_current_parent :: proc(ui: ^UI_State) -> ^UI_Box { return ui_stack_top(&ui.parent_stack, nil) }

ui_set_next_cursor :: proc(ui: ^UI_State, v: UI_Cursor_Kind) { ui_stack_set_next(&ui.cursor_stack, v) }

ui_auto_pop_all :: proc(ui: ^UI_State) {
	ui_stack_auto_pop(&ui.cursor_stack)
}

// --- Font Baking (stb_truetype with zero-fail fallback, supports dynamic zoom re-bake) ---

ui_font_init :: proc(font: ^UI_Font, allocator: mem.Allocator, pixel_height: f32 = UI_DEFAULT_FONT_SIZE) {
	font.atlas_w = UI_FONT_ATLAS_W
	font.unicode_count = 0
	font.atlas_h = UI_FONT_ATLAS_H
	font.pixel_height = clamp_f32(pixel_height, 11.0, 26.0)
	if len(font.atlas_pixels) != UI_FONT_ATLAS_W * UI_FONT_ATLAS_H {
		font.atlas_pixels = make([]u8, UI_FONT_ATLAS_W * UI_FONT_ATLAS_H, allocator)
	} else {
		mem.zero_slice(font.atlas_pixels)
	}

	candidates := [3]string{
		"C:\\Windows\\Fonts\\segoeui.ttf",
		"C:\\Windows\\Fonts\\consola.ttf",
		"C:\\Windows\\Fonts\\arial.ttf",
	}

	baked := false
	for path in candidates {
		view := project_map(path)
		defer project_unmap(view)
		ttf_data := view.data
		if len(ttf_data) < 64 {
			continue
		}
		baked_chars: [UI_FONT_NUM_CHARS]stbtt.bakedchar
		res := stbtt.BakeFontBitmap(
			raw_data(ttf_data),
			0,
			font.pixel_height,
			raw_data(font.atlas_pixels),
			c.int(font.atlas_w),
			128, // ASCII only. Unicode glyphs occupy separate rows starting at 512.
			c.int(UI_FONT_FIRST_CHAR),
			c.int(UI_FONT_NUM_CHARS),
			raw_data(baked_chars[:]),
		)
		if res > 0 {
			fi: stbtt.fontinfo
			if stbtt.InitFont(&fi, raw_data(ttf_data), 0) {
				asc, desc, gap: c.int
				stbtt.GetFontVMetrics(&fi, &asc, &desc, &gap)
				scale := stbtt.ScaleForPixelHeight(&fi, font.pixel_height)
				font.ascent = f32(asc) * scale
				font.line_height = f32(asc - desc + gap) * scale
			} else {
				font.ascent = font.pixel_height * 0.8
				font.line_height = font.pixel_height * 1.25
			}
			inv_w := 1.0 / f32(font.atlas_w)
			inv_h := 1.0 / f32(font.atlas_h)
			for i in 0 ..< UI_FONT_NUM_CHARS {
				bc := baked_chars[i]
				font.glyphs[i] = UI_Glyph{
					u0        = f32(bc.x0) * inv_w,
					v0        = f32(bc.y0) * inv_h,
					u1        = f32(bc.x1) * inv_w,
					v1        = f32(bc.y1) * inv_h,
					x0        = bc.xoff,
					y0        = bc.yoff,
					x1        = bc.xoff + f32(bc.x1 - bc.x0),
					y1        = bc.yoff + f32(bc.y1 - bc.y0),
					x_advance = bc.xadvance,
				}
			}
			baked = true
			break
		}
	}

	if !baked {
		font.ascent = font.pixel_height * 0.8
		font.line_height = font.pixel_height * 1.25
		for i in 0 ..< UI_FONT_NUM_CHARS {
			font.glyphs[i] = UI_Glyph{
				x0        = 0,
				y0        = -font.ascent,
				x1        = font.pixel_height * 0.55,
				y1        = 0,
				x_advance = font.pixel_height * 0.6,
			}
		}
	}
}

ui_set_font_size :: proc(ui: ^UI_State, pixel_height: f32) {
	clamped := clamp_f32(pixel_height, 11.0, 24.0)
	if math.abs(clamped - ui.font_size) < 0.25 {
		return
	}
	ui.font_size = clamped
	ui_font_init(&ui.font, arena_allocator(&ui.persist_arena), clamped)
	ui.font_dirty = true
}

ui_measure_text :: proc(font: ^UI_Font, text: string) -> Vec2 {
	w: f32 = 0
	for ch in text {
		idx := int(ch) - UI_FONT_FIRST_CHAR
		if idx >= 0 && idx < UI_FONT_NUM_CHARS {
			w += font.glyphs[idx].x_advance
		} else {
			w += ui_unicode_glyph(font,ch).x_advance
		}
	}
	return Vec2{math.ceil(w), math.ceil(font.line_height)}
}

// --- UI Lifecycle & Box Cache with Pruning ---

ui_init :: proc(ui: ^UI_State, defer_font := false) -> bool {
	ui^ = UI_State{}
	if arena_init(&ui.persist_arena, 16 * mem.Megabyte) != .None {
		return false
	}
	if arena_init(&ui.frame_arena, 8 * mem.Megabyte) != .None {
		arena_destroy(&ui.persist_arena)
		return false
	}
	ui.theme = ui_default_theme()
	ui.draw_storage = make([dynamic]UI_Quad,1024,context.allocator)
	ui.font_size = UI_DEFAULT_FONT_SIZE
	if !defer_font { ui_font_init(&ui.font, arena_allocator(&ui.persist_arena), ui.font_size) }
	return true
}

ui_destroy :: proc(ui: ^UI_State) {
	delete(ui.draw_storage)
	arena_destroy(&ui.frame_arena)
	arena_destroy(&ui.persist_arena)
	ui^ = UI_State{}
}

ui_split_label_and_key :: proc(spec: string) -> (display: string, key: u64) {
	if idx := strings.index(spec, "###"); idx >= 0 {
		display = spec[:idx]
		key = fnv64a_str(spec[idx + 3:])
	} else if len(spec) == 0 {
		display = ""
		key = 0
	} else {
		display = spec
		key = fnv64a_str(spec)
	}
	return display, key
}

ui_box_lookup_or_create :: proc(ui: ^UI_State, key: u64) -> ^UI_Box {
	if key == 0 {
		return new(UI_Box, arena_allocator(&ui.frame_arena))
	}
	slot := key & (UI_BOX_TABLE_SIZE - 1)
	for cur := ui.box_table[slot]; cur != nil; cur = cur.hash_next {
		if cur.key == key {
			return cur
		}
	}
	b: ^UI_Box
	if ui.free_box_list != nil {
		b = ui.free_box_list
		ui.free_box_list = b.hash_next
		b^ = UI_Box{}
	} else {
		b = new(UI_Box, arena_allocator(&ui.persist_arena))
	}
	b.key = key
	b.hash_next = ui.box_table[slot]
	ui.box_table[slot] = b
	return b
}

ui_prune_stale_boxes :: proc(ui: ^UI_State) {
	for slot in 0 ..< UI_BOX_TABLE_SIZE {
		prev: ^UI_Box = nil
		cur := ui.box_table[slot]
		for cur != nil {
			nxt := cur.hash_next
			if cur.last_frame_index < ui.frame_index {
				if prev != nil {
					prev.hash_next = nxt
				} else {
					ui.box_table[slot] = nxt
				}
				cur.hash_next = ui.free_box_list
				ui.free_box_list = cur
			} else {
				prev = cur
			}
			cur = nxt
		}
	}
}

ui_anim :: proc(ui: ^UI_State, key_str: string, target: f32, initial: f32, rate: f32 = 20.0, snap := false) -> f32 {
	key := fnv64a_str(key_str)
	box := ui_box_lookup_or_create(ui, key)
	box.last_frame_index = ui.frame_index
	if !box.anim_init {
		box.anim_val = initial
		box.anim_init = true
	}
	dt := clamp_f32(ui.input.dt, 0.001, 0.05)
	if ui.ui_anim_snap || snap {
		box.anim_val = target
		return target
	}
	if rate == 0 { return box.anim_val }
	next_v, anim := exp_smooth_f32(box.anim_val, target, rate, dt)
	box.anim_val = next_v
	if anim {
		ui.animating = true
	}
	return next_v
}

ui_begin_frame :: proc(ui: ^UI_State, input: UI_Input) {
	arena_reset(&ui.frame_arena)
	ui.frame_index += 1
	ui.elapsed_sec += f64(clamp_f32(input.dt, 0.001, 0.05))
	ui.input = input
	ui.animating = false
	ui.mouse_over_ui = false
	ui.cursor_kind = .Arrow
	ui.hot_key = 0
	ui.drop_hot_key = 0
	ui.has_design_rect = false
	ui.has_vector_rect = false
	ui.drag_tab.has_preview = false
	ui.titlebar_hit_count = 0
	ui.window_action = .None

	// Reset stacks
	ui.parent_stack.depth = 0
	ui.cursor_stack.depth = 0

	ui.draw_list = UI_Draw_List{
		quads = ui.draw_storage[:], storage = &ui.draw_storage,
		count = 0,
	}

	// Root window box covering full client area
	root := ui_make_box(ui, "###__root__", {})
	root.pref_size = {ui_px(input.viewport_w, 1.0), ui_px(input.viewport_h, 1.0)}
	root.child_layout_axis = .Y
	ui.root = root

	// Lay out overlays independently so they can anchor to this frame's controls.
	flt := ui_make_box(ui, "###__floating_root__", {.Floating_X, .Floating_Y})
	flt.pref_size = {ui_px(input.viewport_w, 1.0), ui_px(input.viewport_h, 1.0)}
	flt.fixed_pos = {0, 0}
	ui.floating_root = flt
	ui_push_parent(ui, root)
}

ui_make_box :: proc(ui: ^UI_State, spec: string, flags: UI_Box_Flags) -> ^UI_Box {
	display, key := ui_split_label_and_key(spec)
	box := ui_box_lookup_or_create(ui, key)

	// Reset per-frame fields while preserving rect, hot_t, active_t, view_off, anim_val
	box.first = nil
	box.last = nil
	box.next = nil
	box.prev = nil
	box.parent = nil
	box.child_count = 0
	box.last_frame_index = ui.frame_index

	box.flags = flags
	box.wheel = nil
	box.thumbnail = nil
	box.histogram = nil
	box.histogram_cursor,box.histogram_ms = 0,0
	box.label = strings.clone(display, arena_allocator(&ui.frame_arena))
	box.pref_size = {}
	box.min_size = {}
	box.fixed_pos = {0, 0}
	box.child_layout_axis = UI_Axis.X
	box.padding = {0, 0}
	box.gap = 0

	box.bg_color = 0
	box.hot_bg_color = 0
	box.active_bg_color = 0
	box.border_color = ui_theme_color(ui, .Border)
	box.text_color = ui_theme_color(ui, .Text)
	box.corner_radius = 0
	box.border_px = 0
	box.text_align_center = false
	box.icon = .None
	box.icon_size = 0
	box.hover_cursor = ui_stack_top(&ui.cursor_stack, UI_Cursor_Kind.Arrow)
	box.transparency = 0
	box.squish = 0

	parent := ui_current_parent(ui)
	if parent != nil {
		box.parent = parent
		if parent.last == nil {
			parent.first = box
			parent.last = box
		} else {
			box.prev = parent.last
			parent.last.next = box
			parent.last = box
		}
		parent.child_count += 1
	}

	ui_auto_pop_all(ui)
	return box
}

// Press-activated controls can consume either Windows press event before
// layout changes their hit target. Release-activated widgets use sig.clicked.
ui_consume_press :: proc(ui: ^UI_State,box: ^UI_Box) -> bool {
	if box == nil || !(ui.input.mouse_left_dn || ui.input.mouse_left_dbl) ||
	   !rect_contains(box.rect,ui.input.mouse_pos) { return false }
	ui.input.mouse_left_dn,ui.input.mouse_left_dbl = false,false
	ui.mouse_over_ui = true
	return true
}

// Interaction against previous-frame rect + exponential hot_t/active_t animation
ui_signal_from_box :: proc(ui: ^UI_State, box: ^UI_Box) -> UI_Signal {
	sig := UI_Signal{box = box}
	in_rect := rect_contains(box.rect, ui.input.mouse_pos)

	if .Scroll_Y in box.flags && in_rect && ui.input.mouse_wheel != 0 {
		box.view_off_target_y -= ui.input.mouse_wheel * ui.font_size * 3.0
		max_scroll := max(f32(0), box.view_bounds_y - rect_height(box.rect))
		box.view_off_target_y = clamp_f32(box.view_off_target_y, 0, max_scroll)
	}
	if .Scroll_Y in box.flags {
		max_scroll := max(f32(0), box.view_bounds_y - rect_height(box.rect))
		box.view_off_target_y = clamp_f32(box.view_off_target_y, 0, max_scroll)
		dt := clamp_f32(ui.input.dt, 0.001, 0.05)
		next_y, anim_s := exp_smooth_f32(box.view_off_y, box.view_off_target_y, 24.0, dt)
		box.view_off_y = next_y
		if anim_s {
			ui.animating = true
		}
	}

	if .Drop_Site in box.flags && in_rect && ui.drag_tab.active {
		ui.drop_hot_key = box.key
		sig.hovering = true
	}

	if .Clickable not_in box.flags {
		return sig
	}

	if in_rect {
		sig.hovering = true
		ui.hot_key = box.key
		ui.mouse_over_ui = true
		if box.hover_cursor != .Arrow {
			ui.cursor_kind = box.hover_cursor
		}
		if ui.input.mouse_left_dn {
			ui.active_key = box.key
			ui.drag_start_pos = ui.input.mouse_pos
			sig.pressed = true
		}
		if ui.input.mouse_left_dbl {
			sig.double_clicked = true
		}
		if ui.input.mouse_right_up {
			sig.right_clicked = true
		}
		if ui.input.mouse_middle_up {
			sig.middle_clicked = true
		}
	}

	if ui.active_key == box.key {
		if box.hover_cursor != .Arrow {
			ui.cursor_kind = box.hover_cursor
		}
		if ui.input.mouse_left {
			sig.dragging = true
			sig.drag_delta = ui.input.mouse_pos - ui.drag_start_pos
		}
		if ui.input.mouse_left_up {
			sig.released = true
			if in_rect {
				sig.clicked = true
			}
			ui.active_key = 0
		}
	}

	dt := clamp_f32(ui.input.dt, 0.001, 0.05)
	hot_target: f32 = sig.hovering ? 1.0 : 0.0
	act_target: f32 = (ui.active_key == box.key && ui.input.mouse_left) ? 1.0 : 0.0
	anim_h, anim_a: bool
	box.hot_t, anim_h = exp_smooth_f32(box.hot_t, hot_target, 48.0, dt)
	box.active_t, anim_a = exp_smooth_f32(box.active_t, act_target, 60.0, dt)
	if anim_h || anim_a {
		ui.animating = true
	}

	return sig
}

// --- 5-Pass RAD Layout Solver (per axis: .X then .Y) ---

ui_box_is_floating :: proc(box: ^UI_Box, axis: UI_Axis) -> bool {
	return (axis == .X) ? (.Floating_X in box.flags) : (.Floating_Y in box.flags)
}

ui_box_allows_overflow :: proc(box: ^UI_Box, axis: UI_Axis) -> bool {
	return (axis == .X) ? (.Allow_Overflow_X in box.flags) : (.Allow_Overflow_Y in box.flags)
}

// Pass 1: Standalone sizes (.Pixels, .Text_Content)
ui_layout_standalone :: proc(ui: ^UI_State, box: ^UI_Box, axis: UI_Axis) {
	a := int(axis)
	pref := box.pref_size[a]
	switch pref.kind {
	case .Pixels:
		box.calc_size[a] = pref.value
	case .Text_Content:
		sz := ui_measure_text(&ui.font, box.label)
		box.calc_size[a] = sz[a] + box.padding[a] * 2.0 + pref.value
	case .Null, .Percent_Of_Parent, .Children_Sum:
		// Solved in later passes
	}
	if box.min_size[a] > 0 && box.calc_size[a] < box.min_size[a] && pref.kind != .Percent_Of_Parent && pref.kind != .Children_Sum && pref.kind != .Null {
		box.calc_size[a] = box.min_size[a]
	}

	for child := box.first; child != nil; child = child.next {
		ui_layout_standalone(ui, child, axis)
	}
}

// Pass 2: Upwards-dependent sizes (.Percent_Of_Parent)
ui_layout_upwards :: proc(box: ^UI_Box, axis: UI_Axis) {
	a := int(axis)
	if box.pref_size[a].kind == .Percent_Of_Parent {
		// Walk up to nearest well-determined ancestor
		anc := box.parent
		for anc != nil {
			k := anc.pref_size[a].kind
			if k == .Pixels || k == .Text_Content || k == .Percent_Of_Parent || anc.calc_size[a] > 0 {
				break
			}
			anc = anc.parent
		}
		if anc != nil {
			avail := max(f32(0), anc.calc_size[a] - anc.padding[a] * 2.0)
			box.calc_size[a] = max(box.min_size[a], avail * box.pref_size[a].value)
		}
	}
	for child := box.first; child != nil; child = child.next {
		ui_layout_upwards(child, axis)
	}
}

// Pass 3: Downwards-dependent sizes (.Children_Sum)
ui_layout_downwards :: proc(box: ^UI_Box, axis: UI_Axis) {
	for child := box.first; child != nil; child = child.next {
		ui_layout_downwards(child, axis)
	}

	a := int(axis)
	if box.pref_size[a].kind == .Children_Sum {
		sum: f32 = 0
		non_float_count := 0
		if box.child_layout_axis == axis {
			for child := box.first; child != nil; child = child.next {
				if ui_box_is_floating(child, axis) {
					continue
				}
				sum += child.calc_size[a]
				non_float_count += 1
			}
			if non_float_count > 1 {
				sum += box.gap * f32(non_float_count - 1)
			}
		} else {
			for child := box.first; child != nil; child = child.next {
				if ui_box_is_floating(child, axis) {
					continue
				}
				if child.calc_size[a] > sum {
					sum = child.calc_size[a]
				}
			}
		}
		box.calc_size[a] = max(box.min_size[a], sum + box.padding[a] * 2.0)
	}
}

// Pass 4: Enforce bounds & resolve overflow violations using strictness
ui_layout_violations :: proc(box: ^UI_Box, axis: UI_Axis) {
	a := int(axis)
	avail := max(f32(0), box.calc_size[a] - box.padding[a] * 2.0)

	if box.child_count > 0 && !ui_box_allows_overflow(box, axis) {
		if box.child_layout_axis == axis {
			total_size: f32 = 0
			total_flex: f32 = 0
			non_float_count := 0
			for child := box.first; child != nil; child = child.next {
				if ui_box_is_floating(child, axis) {
					continue
				}
				non_float_count += 1
				total_size += child.calc_size[a]
				total_flex += child.calc_size[a] * (1.0 - clamp_f32(child.pref_size[a].strictness, 0, 1))
			}
			if non_float_count > 1 {
				total_size += box.gap * f32(non_float_count - 1)
			}

			overflow := total_size - avail
			if overflow > 0 && total_flex > 1e-4 {
				for child := box.first; child != nil; child = child.next {
					if ui_box_is_floating(child, axis) {
						continue
					}
					flex := child.calc_size[a] * (1.0 - clamp_f32(child.pref_size[a].strictness, 0, 1))
					shrink := overflow * (flex / total_flex)
					child.calc_size[a] = max(child.min_size[a], child.calc_size[a] - shrink)
				}
			} else if overflow < 0 {
				flex_count := 0
				for child := box.first; child != nil; child = child.next {
					if ui_box_is_floating(child, axis) {
						continue
					}
					if child.pref_size[a].kind == .Null && child.pref_size[a].strictness == 0 {
						flex_count += 1
					}
				}
				if flex_count > 0 {
					share := (-overflow) / f32(flex_count)
					for child := box.first; child != nil; child = child.next {
						if ui_box_is_floating(child, axis) {
							continue
						}
						if child.pref_size[a].kind == .Null && child.pref_size[a].strictness == 0 {
							child.calc_size[a] = max(child.min_size[a], child.calc_size[a] + share)
						}
					}
				}
			}
		} else {
			for child := box.first; child != nil; child = child.next {
				if ui_box_is_floating(child, axis) {
					continue
				}
				if child.pref_size[a].kind == .Null && child.pref_size[a].strictness == 0 {
					child.calc_size[a] = max(child.min_size[a], avail)
				} else if child.calc_size[a] > avail && child.pref_size[a].strictness < 1.0 {
					child.calc_size[a] = max(child.min_size[a], avail)
				}
			}
		}
	}

	for child := box.first; child != nil; child = child.next {
		ui_layout_violations(child, axis)
	}
}

// Pass 5: Compute final screen positions, scroll bounds & pixel-snap with math.round()
ui_layout_positions :: proc(box: ^UI_Box, axis: UI_Axis) {
	a := int(axis)
	parent_start: f32 = 0
	if box.parent != nil {
		parent_start = (a == 0) ? box.parent.rect.x0 : box.parent.rect.y0
	}

	pos0: f32
	if ui_box_is_floating(box, axis) {
		pos0 = math.round(parent_start + box.fixed_pos[a])
	} else {
		scroll_off: f32 = 0
		if axis == .Y && box.parent != nil && (.Skip_View_Off_Y not_in box.flags) {
			scroll_off = box.parent.view_off_y
		}
		pos0 = math.round(parent_start + box.rel_pos[a] - scroll_off)
	}
	pos1 := math.round(pos0 + box.calc_size[a])

	if box.squish > 0.001 {
		half := (pos1 - pos0) * 0.5 * clamp_f32(box.squish, 0, 0.45)
		pos0 = math.round(pos0 + half)
		pos1 = math.round(pos1 - half)
	}

	if a == 0 {
		box.rect.x0 = pos0
		box.rect.x1 = pos1
	} else {
		box.rect.y0 = pos0
		box.rect.y1 = pos1
	}

	cursor := box.padding[a]
	max_extent: f32 = 0
	for child := box.first; child != nil; child = child.next {
		if !ui_box_is_floating(child, axis) {
			if box.child_layout_axis == axis {
				child.rel_pos[a] = cursor
				cursor += child.calc_size[a] + box.gap
			} else {
				child.rel_pos[a] = box.padding[a]
			}
			ext := child.rel_pos[a] + child.calc_size[a]
			if ext > max_extent {
				max_extent = ext
			}
		}
		ui_layout_positions(child, axis)
	}
	if axis == .Y {
		box.view_bounds_y = max_extent + box.padding[1]
	}
}

// --- Single-Draw-Call Quad Emitter ---

ui_reserve_quads :: proc(dl: ^UI_Draw_List, n: int) {
	if dl.count + n <= len(dl.quads) { return }
	assert(dl.storage != nil)
	resize(dl.storage, max(dl.count + n, 2 * len(dl.storage^)))
	dl.quads = dl.storage^[:]
}

ui_push_quad :: proc(dl: ^UI_Draw_List, q: UI_Quad) {
	if dl.count >= len(dl.quads) { ui_reserve_quads(dl, 1) }
	dl.quads[dl.count] = q
	dl.count += 1
}

// Emits a minimal cycling indeterminate loading bar inside an empty/uninitialized pane
ui_emit_loading_bar :: proc(ui: ^UI_State, rect: Rect) {
	w := rect_width(rect)
	h := rect_height(rect)
	if w < 24 || h < 24 {
		return
	}
	ui.animating = true
	track_w := clamp_f32(w * 0.32, 80.0, 220.0)
	track_h := f32(2.0)
	tx0 := math.round(rect.x0 + (w - track_w) * 0.5)
	ty0 := math.round(rect.y0 + (h - track_h) * 0.5)
	track_rect := Rect{tx0, ty0, tx0 + track_w, ty0 + track_h}

	// Track
	ui_push_quad(&ui.draw_list, UI_Quad{
		rect          = {track_rect.x0, track_rect.y0, track_rect.x1, track_rect.y1},
		clip_rect     = {rect.x0, rect.y0, rect.x1, rect.y1},
		color         = pack_rgba8(32, 32, 38, 255),
		corner_radius = 1.0,
	})

	// Smoothly cycling white indicator bar
	seg_w := math.round(track_w * 0.30)
	phase := f32(math.mod(ui.elapsed_sec * 0.85, 1.0))
	// Ping-pong or continuous wrap across track (clipped cleanly to track_rect!)
	bx0 := math.round(tx0 - seg_w + phase * (track_w + seg_w))
	ui_push_quad(&ui.draw_list, UI_Quad{
		rect          = {bx0, ty0, bx0 + seg_w, ty0 + track_h},
		clip_rect     = {track_rect.x0, track_rect.y0, track_rect.x1, track_rect.y1},
		color         = ui_theme_color(ui, .Border_Focused),
		corner_radius = 1.0,
	})
}

ui_apply_alpha :: proc(color: u32, transparency: f32) -> u32 {
	if transparency <= 0.001 {
		return color
	}
	c4 := unpack_rgba8(color)
	c4.w *= clamp_f32(1.0 - transparency, 0.0, 1.0)
	return pack_rgba_f32(c4)
}

ui_emit_text :: proc(ui: ^UI_State, text: string, pos: Vec2, color: u32, clip: Rect) {
	x := math.round(pos.x)
	baseline_y := math.round(pos.y + ui.font.ascent)

	for ch in text {
		idx := int(ch) - UI_FONT_FIRST_CHAR
		g: UI_Glyph
		if idx >= 0 && idx < UI_FONT_NUM_CHARS {
			g = ui.font.glyphs[idx]
		} else {
			g = ui_unicode_glyph(&ui.font,ch)
		}
		if g.x1 > g.x0 && g.y1 > g.y0 && (g.u1 > g.u0) {
			rx0 := math.round(x + g.x0)
			ry0 := math.round(baseline_y + g.y0)
			rx1 := math.round(x + g.x1)
			ry1 := math.round(baseline_y + g.y1)
			ui_push_quad(&ui.draw_list, UI_Quad{
				rect         = {rx0, ry0, rx1, ry1},
				clip_rect    = {clip.x0, clip.y0, clip.x1, clip.y1},
				uv_rect      = {g.u0, g.v0, g.u1, g.v1},
				color        = color,
				flags_border = 1, // bit 0 = font atlas texture
			})
		}
		x += g.x_advance
	}
}

ui_popup :: proc(ui: ^UI_State, key: string) -> ^UI_Box {
	box := ui_make_box(ui, key, {.Floating_X, .Floating_Y, .Draw_Background, .Draw_Border, .Draw_Drop_Shadow, .Draw_Glass, .Clip})
	box.bg_color = ui_theme_color(ui, .Floating)
	box.border_color = ui_theme_color(ui, .Border_Focused)
	box.border_px, box.corner_radius = 1, 2
	return box
}

// Mark the next quad so its backdrop includes earlier popups but not its own contents.
ui_glass_tint :: proc(dl: ^UI_Draw_List, color: u32) -> u32 {
	if dl.glass_starts == nil { dl.glass_starts = make([dynamic]int, context.temp_allocator) }
	append(&dl.glass_starts, dl.count)
	return ui_apply_alpha(color, 0.20)
}

ui_emit_box_recursive :: proc(ui: ^UI_State, box: ^UI_Box, parent_clip: Rect) {
	clip := parent_clip
	if .Clip in box.flags {
		clip = rect_intersect(parent_clip, box.rect)
		if clip.x1 <= clip.x0 || clip.y1 <= clip.y0 { return }
	}

	if (.Draw_Background in box.flags) && box.transparency < 0.99 && rect_contains(box.rect, ui.input.mouse_pos) {
		ui.mouse_over_ui = true
	}

	if box.transparency < 0.995 {
		if .Draw_Drop_Shadow in box.flags {
			shadow_pad := math.round(ui.font_size * 0.7)
			shadow_col := ui_apply_alpha(pack_rgba8(0, 0, 0, 145), box.transparency)
			ui_push_quad(&ui.draw_list, UI_Quad{
				rect          = {box.rect.x0 - shadow_pad, box.rect.y0 - shadow_pad + 3, box.rect.x1 + shadow_pad, box.rect.y1 + shadow_pad + 5},
				clip_rect     = {parent_clip.x0, parent_clip.y0, parent_clip.x1, parent_clip.y1},
				color         = shadow_col,
				corner_radius = max(box.corner_radius + shadow_pad * 0.5, 6.0),
				flags_border  = 2, // bit 1 = soft drop shadow
			})
		}

		if (.Draw_Background in box.flags) || (.Draw_Border in box.flags) {
			bg := (.Draw_Background in box.flags) ? box.bg_color : u32(0)
			if (.Draw_Background in box.flags) && (.Draw_Hot_Effects in box.flags) && box.hot_bg_color != 0 && box.hot_t > 0.001 {
				bg = lerp_rgba8(bg, box.hot_bg_color, box.hot_t)
			}
			if (.Draw_Background in box.flags) && (.Draw_Active_Effects in box.flags) && box.active_bg_color != 0 && box.active_t > 0.001 {
				bg = lerp_rgba8(bg, box.active_bg_color, box.active_t)
			}
			if .Draw_Glass in box.flags { bg = ui_glass_tint(&ui.draw_list, bg) }
			bg = ui_apply_alpha(bg, box.transparency)
			border_c := (.Draw_Border in box.flags) ? ui_apply_alpha(box.border_color, box.transparency) : 0
			border_fixed := u32(clamp_f32(box.border_px, 0, 16) * 16.0)
			ui_push_quad(&ui.draw_list, UI_Quad{
				rect          = {box.rect.x0, box.rect.y0, box.rect.x1, box.rect.y1},
				clip_rect     = {clip.x0, clip.y0, clip.x1, clip.y1},
				color         = bg,
				border_color  = border_c,
				corner_radius = clamp_f32(box.corner_radius, 0.0, 2.0), // 2px max rounding per UI spec
				flags_border  = (border_fixed << 16),
			})
		}

		if .Draw_Leader in box.flags && rect_width(box.rect)>0 {
			y := math.round((box.rect.y0+box.rect.y1)*0.5)
			ui_push_quad(&ui.draw_list,UI_Quad{
				rect={box.rect.x0,y,box.rect.x1,y+1},
				clip_rect={clip.x0,clip.y0,clip.x1,clip.y1},
				color=ui_apply_alpha(box.bg_color,box.transparency),
				flags_border=256, // bit 8 = dotted leader
			})
		}

		if (.Draw_Icon in box.flags) && box.icon != .None {
			isz := (box.icon_size > 0) ? box.icon_size : math.round(ui.font_size * 0.88)
			cx := math.round((box.rect.x0 + box.rect.x1) * 0.5)
			cy := math.round((box.rect.y0 + box.rect.y1) * 0.5)
			r := math.round(isz * 0.5) + 2.0
			ui_push_quad(&ui.draw_list, UI_Quad{
				rect         = {cx - r, cy - r, cx + r, cy + r},
				clip_rect    = {clip.x0, clip.y0, clip.x1, clip.y1},
				uv_rect      = {f32(box.icon), 1.35, isz, 0},
				color        = ui_apply_alpha(box.text_color, box.transparency),
				flags_border = 8, // bit 3 = procedural SDF vector icon
			})
		}

		if box.wheel != nil { color_emit_wheel(ui,box,clip) }
		if box.thumbnail != nil { art_thumbnail_emit(ui,box,clip) }
		if len(box.histogram) > 0 {
			r := box.rect
			step := rect_width(r)/f32(len(box.histogram))
			for h, i in box.histogram {
				if h <= 0 { continue }
				x := r.x1-f32(i)*step
				ui_push_quad(&ui.draw_list, UI_Quad{
					rect = {math.round(x-step), r.y1-max(f32(1), math.round(h*rect_height(r))), math.round(x), r.y1},
					clip_rect = {clip.x0, clip.y0, clip.x1, clip.y1},
					color = ui_apply_alpha(box.text_color, box.transparency),
				})
			}
			bounds := Vec4{clip.x0,clip.y0,clip.x1,clip.y1}
			if box.histogram_ms > 0 {
				for budget in ([2]f32{4,1000.0/144}) {
					y := math.round(r.y1-rect_height(r)*budget/box.histogram_ms)
					ui_push_quad(&ui.draw_list,{rect={r.x0,y,r.x1,y+1},clip_rect=bounds,
					                          color=ui_apply_alpha(ui_theme_color(ui,.Warning),0.65)})
				}
			}
			if box.histogram_cursor > 0 {
				x := math.round(r.x1-(f32(box.histogram_cursor)-0.5)*step)
				ui_push_quad(&ui.draw_list,{rect={x-1,r.y0,x+1,r.y1},clip_rect=bounds,color=ui_theme_color(ui,.Text)})
			}
		}
		if (.Draw_Text in box.flags) && len(box.label) > 0 {
			sz := ui_measure_text(&ui.font, box.label)
			tx := box.rect.x0 + box.padding[0]
			if box.text_align_center {
				tx = box.rect.x0 + (rect_width(box.rect) - sz.x) * 0.5
			}
			ty := box.rect.y0 + (rect_height(box.rect) - sz.y) * 0.5
			tc := ui_apply_alpha(box.text_color, box.transparency)
			ui_emit_text(ui, box.label, Vec2{tx, ty}, tc, clip)
		}
	}

	for child := box.first; child != nil; child = child.next {
		ui_emit_box_recursive(ui, child, clip)
	}
}

ui_emit_layer :: proc(ui: ^UI_State, root: ^UI_Box) {
	for axis in UI_Axis {
		ui_layout_standalone(ui, root, axis)
		ui_layout_upwards(root, axis)
		ui_layout_downwards(root, axis)
		ui_layout_violations(root, axis)
		ui_layout_positions(root, axis)
	}
	ui_emit_box_recursive(ui, root, {0,0,ui.input.viewport_w,ui.input.viewport_h})
}

ui_layout_frame :: proc(ui: ^UI_State) {
	ui.draw_list.chrome_start = ui.draw_list.count
	ui_pop_parent(ui)
	ui_emit_layer(ui, ui.root)
}

ui_finish_frame :: proc(ui: ^UI_State) {
	if ui.floating_root != nil && ui.floating_root.first != nil {
		ui_emit_layer(ui, ui.floating_root)
	}
	// Reclaim stale cached UI_Boxes to intrusive free list
	ui_prune_stale_boxes(ui)
}

ui_end_frame :: proc(ui: ^UI_State) {
	ui_layout_frame(ui)
	ui_finish_frame(ui)
}

// --- High-Level Widget Builders (Em-Scaled, Theme-Tagged) ---

ui_button :: proc(ui: ^UI_State, spec: string, width_em: f32 = 0, accent: bool = false) -> UI_Signal {
	box := ui_make_box(ui, spec, {
		.Clickable,
		.Draw_Background,
		.Draw_Text,
		.Draw_Hot_Effects,
		.Draw_Active_Effects,
	})
	pad_x := math.round(ui.font_size * 0.65)
	pad_y := math.round(ui.font_size * 0.25)
	box.padding = {pad_x, pad_y}
	box.pref_size[0] = (width_em > 0) ? ui_em(ui, width_em, 1.0) : ui_text_dim(0, 1.0)
	box.pref_size[1] = ui_em(ui, 1.75, 1.0)
	box.bg_color = accent ? ui_theme_color(ui, .Selected) : 0
	box.hot_bg_color = ui_theme_color(ui, .Button_Hot)
	box.active_bg_color = ui_theme_color(ui, .Button_Active)
	box.border_color = 0
	box.text_color = ui_theme_color(ui, .Text)
	box.corner_radius = 2.0
	box.border_px = 0.0
	box.text_align_center = true
	box.hover_cursor = .Hand
	return ui_signal_from_box(ui, box)
}

ui_label :: proc(ui: ^UI_State, spec: string, muted: bool = false, height_em: f32 = 1.35) -> ^UI_Box {
	box := ui_make_box(ui, spec, {.Draw_Text})
	box.padding = {math.round(ui.font_size * 0.25), math.round(ui.font_size * 0.12)}
	box.pref_size[0] = ui_text_dim(0, 0.5)
	box.pref_size[1] = ui_em(ui, height_em, 1.0)
	box.text_color = muted ? ui_theme_color(ui, .Text_Muted) : ui_theme_color(ui, .Text)
	return box
}

ui_list_item :: proc(ui: ^UI_State, spec: string, selected: bool, bg_override: u32 = 0) -> UI_Signal {
	box := ui_make_box(ui, spec, {
		.Clickable,
		.Draw_Background,
		.Draw_Text,
		.Draw_Hot_Effects,
		.Draw_Active_Effects,
		.Clip,
	})
	box.padding = {math.round(ui.font_size * 0.55), math.round(ui.font_size * 0.2)}
	box.pref_size[0] = ui_pct(1.0, 0.0)
	box.pref_size[1] = ui_em(ui, 1.65, 1.0)
	base_bg := (bg_override != 0) ? bg_override : u32(0)
	box.bg_color = selected ? ui_theme_color(ui, .Selected) : base_bg
	box.hot_bg_color = selected ? ui_theme_color(ui, .Selected) : ui_theme_color(ui, .Button_Hot)
	box.active_bg_color = ui_theme_color(ui, .Button_Active)
	box.border_color = 0
	box.border_px = 0.0
	box.corner_radius = 2.0
	box.hover_cursor = .Hand
	return ui_signal_from_box(ui, box)
}

ui_spacer :: proc(ui: ^UI_State) -> ^UI_Box {
	box := ui_make_box(ui, "", {})
	box.pref_size = {ui_fill(), ui_fill()}
	return box
}

ui_icon_box :: proc(ui: ^UI_State, key: string, icon: UI_Icon, color: u32, box_w_px: f32 = 0, icon_px: f32 = 0) -> ^UI_Box {
	box := ui_make_box(ui, key, {.Draw_Icon})
	w := (box_w_px > 0) ? math.round(box_w_px) : math.round(ui.font_size * 1.15)
	box.pref_size = {ui_px(w, 1.0), ui_pct(1.0, 0.0)}
	box.min_size = {w, 0}
	box.icon = icon
	box.icon_size = (icon_px > 0) ? icon_px : math.round(ui.font_size * 0.85)
	box.text_color = color
	return box
}

ui_divider :: proc(ui: ^UI_State, key: string) {
	d := ui_make_box(ui, key, {})
	d.pref_size = {ui_pct(1.0, 0.0), ui_px(6, 1.0)}
}

ui_badge :: proc(ui: ^UI_State, spec: string, fg: u32) -> ^UI_Box {
	b := ui_make_box(ui, spec, {.Draw_Text})
	b.padding = {2, 1}
	b.pref_size = {ui_text_dim(0, 1.0), ui_em(ui, 1.28, 1.0)}
	b.border_px = 0.0
	b.text_color = fg
	b.text_align_center = true
	return b
}

ui_section_header :: proc(ui: ^UI_State, key, title, count_str: string, icon: UI_Icon = .None) {
	row := ui_make_box(ui, key, {})
	row.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.45, 1.0)}
	row.child_layout_axis = .X
	row.padding = {math.round(ui.font_size * 0.2), 1}
	row.gap = math.round(ui.font_size * 0.3)
	ui_push_parent(ui, row)
	if icon != .None {
		_ = ui_icon_box(ui, fmt.tprintf("###%s_ic", key), icon, ui_theme_color(ui, .Text_Muted), math.round(ui.font_size * 0.95), math.round(ui.font_size * 0.78))
	}
	lbl := ui_make_box(ui, fmt.tprintf("%s###%s_t", title, key), {.Draw_Text})
	lbl.pref_size = {ui_text_dim(0, 0.5), ui_pct(1.0, 0.0)}
	lbl.text_color = ui_theme_color(ui, .Text_Muted)
	ui_spacer(ui)
	if len(count_str) > 0 {
		_ = ui_badge(ui, fmt.tprintf("%s###%s_c", count_str, key), ui_theme_color(ui, .Text_Muted))
	}
	ui_pop_parent(ui)
}

ui_collapsible_section_header :: proc(ui: ^UI_State, key, title: string, collapsed: bool, icon: UI_Icon = .None) -> UI_Signal {
	row := ui_make_box(ui, fmt.tprintf("###%s", key), {
		.Clickable, .Draw_Background, .Draw_Hot_Effects, .Draw_Active_Effects, .Clip,
	})
	row.pref_size = {ui_pct(1.0, 0.0), ui_em(ui, 1.5, 1.0)}
	row.child_layout_axis = .X
	row.padding = {math.round(ui.font_size * 0.2), 1}
	row.gap = math.round(ui.font_size * 0.3)
	row.bg_color = 0
	row.hot_bg_color = ui_theme_color(ui, .Button_Hot)
	row.active_bg_color = ui_theme_color(ui, .Button_Active)
	row.corner_radius = 2.0
	row.hover_cursor = .Hand
	sig := ui_signal_from_box(ui, row)

	txt_col := sig.hovering ? ui_theme_color(ui, .Text) : ui_theme_color(ui, .Text_Muted)
	ui_push_parent(ui, row)
	_ = ui_icon_box(
		ui,
		fmt.tprintf("###%s_chv", key),
		collapsed ? .Chevron_Right : .Chevron_Down,
		txt_col,
		math.round(ui.font_size * 0.85),
		math.round(ui.font_size * 0.68),
	)
	if icon != .None {
		_ = ui_icon_box(ui, fmt.tprintf("###%s_ic", key), icon, txt_col, math.round(ui.font_size * 0.95), math.round(ui.font_size * 0.78))
	}
	lbl := ui_make_box(ui, fmt.tprintf("%s###%s_t", title, key), {.Draw_Text})
	lbl.pref_size = {ui_text_dim(0, 0.5), ui_pct(1.0, 0.0)}
	lbl.text_color = txt_col
	ui_pop_parent(ui)
	return sig
}

ui_icon_button :: proc(ui: ^UI_State, spec: string, icon: UI_Icon, accent: bool = false, danger: bool = false, fill_w: bool = false) -> UI_Signal {
	display, _ := ui_split_label_and_key(spec)
	id_part := fmt.tprintf("ib_%s_%d", display, int(icon))
	if idx := strings.index(spec, "###"); idx >= 0 {
		id_part = spec[idx + 3:]
	}
	box_spec := fmt.tprintf("###%s", id_part)
	box := ui_make_box(ui, box_spec, {
		.Clickable,
		.Draw_Background,
		.Draw_Hot_Effects,
		.Draw_Active_Effects,
		.Clip,
	})
	box.child_layout_axis = .X
	box.padding = {math.round(ui.font_size * 0.55), math.round(ui.font_size * 0.2)}
	box.gap = math.round(ui.font_size * 0.35)
	box.pref_size[0] = fill_w ? ui_pct(1.0, 0.0) : ui_children_sum(1.0)
	box.pref_size[1] = ui_em(ui, 1.85, 1.0)
	box.bg_color = accent ? ui_theme_color(ui, .Selected) : 0
	box.border_color = 0
	box.hot_bg_color = danger ? pack_rgba8(72, 24, 28, 255) : ui_theme_color(ui, .Button_Hot)
	box.active_bg_color = danger ? pack_rgba8(96, 30, 34, 255) : ui_theme_color(ui, .Button_Active)
	box.corner_radius = 2.0
	box.border_px = 0.0
	box.hover_cursor = .Hand
	sig := ui_signal_from_box(ui, box)

	txt_col := danger ? ui_theme_color(ui, .Danger) : ui_theme_color(ui, .Text)
	ui_push_parent(ui, box)
	if fill_w { ui_spacer(ui) }
	if icon != .None {
		_ = ui_icon_box(ui, fmt.tprintf("###%s_ic", box_spec), icon, txt_col, math.round(ui.font_size * 0.95), math.round(ui.font_size * 0.80))
	}
	if len(display) > 0 {
		tlbl := ui_make_box(ui, fmt.tprintf("%s###%s_tx", display, box_spec), {.Draw_Text})
		tlbl.pref_size = {ui_text_dim(0, 1.0), ui_pct(1.0, 0.0)}
		tlbl.text_color = txt_col
		tlbl.text_align_center = true
	}
	if fill_w { ui_spacer(ui) }
	ui_pop_parent(ui)
	return sig
}

ui_mini_icon_button :: proc(ui: ^UI_State, key: string, icon: UI_Icon, icon_col: u32, danger: bool = false) -> UI_Signal {
	box := ui_make_box(ui, key, {
		.Clickable,
		.Draw_Background,
		.Draw_Icon,
		.Draw_Hot_Effects,
		.Draw_Active_Effects,
		.Clip,
	})
	sz := math.round(ui.font_size * 1.45)
	box.pref_size = {ui_px(sz, 1.0), ui_pct(1.0, 0.0)}
	box.min_size = {math.round(ui.font_size * 1.35), 0}
	box.icon = icon
	box.icon_size = math.round(ui.font_size * 0.82)
	box.bg_color = 0
	box.border_color = 0
	box.hot_bg_color = danger ? pack_rgba8(72, 24, 28, 255) : ui_theme_color(ui, .Button_Hot)
	box.active_bg_color = danger ? pack_rgba8(96, 30, 34, 255) : ui_theme_color(ui, .Button_Active)
	box.corner_radius = 2.0
	box.border_px = 0.0
	box.hover_cursor = .Hand
	sig := ui_signal_from_box(ui, box)
	box.text_color = (danger && sig.hovering) ? ui_theme_color(ui, .Danger) : icon_col
	return sig
}

ui_card_begin :: proc(ui: ^UI_State, key: string) -> ^UI_Box {
	card := ui_make_box(ui, key, {.Clip})
	card.pref_size = {ui_pct(1.0, 0.0), ui_children_sum(1.0)}
	card.child_layout_axis = .Y
	card.padding = {0, 2}
	card.gap = 4
	card.border_px = 0.0
	ui_push_parent(ui, card)
	return card
}

// --- Unified Reusable Text Input Engine (Home/End, Ctrl+Left/Right, Shift Select, Ctrl+Backspace/Del, Ctrl+A/C/X/V) ---

ui_text_input_str :: proc(ti: ^UI_Text_Input) -> string {
	n := clamp(ti.len, 0, UI_TEXT_INPUT_CAP)
	return string(ti.buf[:n])
}

ui_text_input_clear :: proc(ti: ^UI_Text_Input) {
	ti.len = 0
	ti.cursor = 0
	ti.mark = 0
}

ui_text_input_set :: proc(ti: ^UI_Text_Input, text: string) {
	ti.first_line,ti.scroll_x = 0,0
	n := min(len(text), UI_TEXT_INPUT_CAP)
	for n > 0 && n < len(text) && text[n] & 0xc0 == 0x80 { n -= 1 }
	if n > 0 {
		mem.copy(&ti.buf[0], raw_data(text), n)
	}
	ti.len = n
	ti.cursor = n
	ti.mark = n
}

ui_text_input_clamp :: proc(ti: ^UI_Text_Input) {
	ti.len = clamp(ti.len, 0, UI_TEXT_INPUT_CAP)
	ti.cursor = clamp(ti.cursor, 0, ti.len)
	ti.mark = clamp(ti.mark, 0, ti.len)
}

ui_text_input_sel_range :: proc(ti: ^UI_Text_Input) -> (lo, hi: int) {
	ui_text_input_clamp(ti)
	return min(ti.cursor, ti.mark), max(ti.cursor, ti.mark)
}

ui_is_word_byte :: proc(c: u8) -> bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_'
}

ui_is_space_byte :: proc(c: u8) -> bool {
	return c == ' ' || c == '\t' || c == '\n'
}

ui_text_input_word_left :: proc(ti: ^UI_Text_Input, from: int) -> int {
	p := clamp(from, 0, ti.len)
	for p > 0 && ui_is_space_byte(ti.buf[p - 1]) {
		p -= 1
	}
	if p == 0 {
		return 0
	}
	if ui_is_word_byte(ti.buf[p - 1]) {
		for p > 0 && ui_is_word_byte(ti.buf[p - 1]) {
			p -= 1
		}
	} else {
		for p > 0 && !ui_is_word_byte(ti.buf[p - 1]) && !ui_is_space_byte(ti.buf[p - 1]) {
			p -= 1
		}
	}
	return p
}

ui_text_input_word_right :: proc(ti: ^UI_Text_Input, from: int) -> int {
	p := clamp(from, 0, ti.len)
	if p >= ti.len {
		return ti.len
	}
	if ui_is_word_byte(ti.buf[p]) {
		for p < ti.len && ui_is_word_byte(ti.buf[p]) {
			p += 1
		}
	} else if !ui_is_space_byte(ti.buf[p]) {
		for p < ti.len && !ui_is_word_byte(ti.buf[p]) && !ui_is_space_byte(ti.buf[p]) {
			p += 1
		}
	}
	for p < ti.len && ui_is_space_byte(ti.buf[p]) {
		p += 1
	}
	return p
}

ui_text_input_delete_range :: proc(ti: ^UI_Text_Input, lo, hi: int) -> bool {
	a := clamp(lo, 0, ti.len)
	b := clamp(hi, a, ti.len)
	if b <= a {
		return false
	}
	tail := ti.len - b
	if tail > 0 {
		mem.copy(&ti.buf[a], &ti.buf[b], tail)
	}
	ti.len -= (b - a)
	ti.cursor = a
	ti.mark = a
	return true
}

ui_rune_step :: proc(ti: ^UI_Text_Input, direction: int) -> int {
	i := clamp(ti.cursor+direction,0,ti.len)
	for i > 0 && i < ti.len && ti.buf[i] & 0xc0 == 0x80 { i += direction }
	return i
}

ui_text_input_insert_str :: proc(ti: ^UI_Text_Input, s: string) -> bool {
	ui_text_input_clamp(ti)
	changed := false
	if ti.cursor != ti.mark {
		lo, hi := ui_text_input_sel_range(ti)
		changed = ui_text_input_delete_range(ti, lo, hi)
	}
	for ch in s {
		if (ch < 32 && !(ti.multiline && ch == '\n')) || ch == 127 { continue }
		bytes,n := utf8.encode_rune(ch)
		if ti.len+n > UI_TEXT_INPUT_CAP { break }
		tail := ti.len-ti.cursor
		if tail > 0 { mem.copy(&ti.buf[ti.cursor+n],&ti.buf[ti.cursor],tail) }
		mem.copy(&ti.buf[ti.cursor],&bytes[0],n)
		ti.len += n
		ti.cursor += n
		ti.mark = ti.cursor
		changed = true
	}
	return changed
}

ui_text_input_handle_key :: proc(ti: ^UI_Text_Input, ev: UI_Key_Event) -> (consumed: bool, changed: bool) {
	ui_text_input_clamp(ti)

	if ev.char_rune >= 32 && ev.char_rune != 127 {
		ch,n := utf8.encode_rune(ev.char_rune)
		return true, ui_text_input_insert_str(ti, string(ch[:n]))
	}
	if ev.vk == 0 {
		return false, false
	}

	// 2. Ctrl editing / clipboard / select-all shortcuts
	if ev.ctrl && !ev.alt {
		switch ev.vk {
		case 'A':
			ti.mark = 0
			ti.cursor = ti.len
			return true, false
		case 'C':
			lo, hi := ui_text_input_sel_range(ti)
			if hi > lo {
				platform_clipboard_set(string(ti.buf[lo:hi]))
			}
			return true, false
		case 'X':
			lo, hi := ui_text_input_sel_range(ti)
			if hi > lo {
				platform_clipboard_set(string(ti.buf[lo:hi]))
				return true, ui_text_input_delete_range(ti, lo, hi)
			}
			return true, false
		case 'V':
			clip := platform_clipboard_get(context.temp_allocator)
			if len(clip) > 0 {
				return true, ui_text_input_insert_str(ti, clip)
			}
			return true, false
		}
	}

	if ti.multiline && !ev.ctrl && (ev.vk == VK_UP || ev.vk == VK_DOWN || ev.vk == VK_HOME || ev.vk == VK_END) {
		start,end := ui_line_range(ti,ti.cursor)
		if ev.vk == VK_HOME || ev.vk == VK_END {
			ti.cursor = ev.vk == VK_HOME ? start : end
		} else if (ev.vk == VK_UP && start > 0) || (ev.vk == VK_DOWN && end < ti.len) {
			column := 0
			for _ in string(ti.buf[start:ti.cursor]) { column += 1 }
			next,stop := ui_line_range(ti,ev.vk == VK_UP ? start-1 : end+1)
			ti.cursor = next
			for column > 0 && ti.cursor < stop {
				ti.cursor = ui_rune_step(ti,1)
				column -= 1
			}
		}
		if !ev.shift { ti.mark = ti.cursor }
		return true,false
	}

	// 3. Standard caret navigation, word jumps, Shift selection, Backspace/Delete, Ctrl+Backspace/Delete
	switch ev.vk {
	case VK_LEFT:
		if !ev.shift && !ev.ctrl && ti.cursor != ti.mark {
			lo, _ := ui_text_input_sel_range(ti)
			ti.cursor = lo
			ti.mark = lo
		} else {
			dst := ev.ctrl ? ui_text_input_word_left(ti, ti.cursor) : ui_rune_step(ti,-1)
			ti.cursor = dst
			if !ev.shift {
				ti.mark = dst
			}
		}
		return true, false

	case VK_RIGHT:
		if !ev.shift && !ev.ctrl && ti.cursor != ti.mark {
			_, hi := ui_text_input_sel_range(ti)
			ti.cursor = hi
			ti.mark = hi
		} else {
			dst := ev.ctrl ? ui_text_input_word_right(ti, ti.cursor) : ui_rune_step(ti,1)
			ti.cursor = dst
			if !ev.shift {
				ti.mark = dst
			}
		}
		return true, false

	case VK_HOME:
		ti.cursor = 0
		if !ev.shift {
			ti.mark = 0
		}
		return true, false

	case VK_END:
		ti.cursor = ti.len
		if !ev.shift {
			ti.mark = ti.len
		}
		return true, false

	case VK_BACK:
		if ti.cursor != ti.mark {
			lo, hi := ui_text_input_sel_range(ti)
			return true, ui_text_input_delete_range(ti, lo, hi)
		}
		if ti.cursor == 0 {
			return true, false
		}
		lo := ev.ctrl ? ui_text_input_word_left(ti, ti.cursor) : ui_rune_step(ti,-1)
		return true, ui_text_input_delete_range(ti, lo, ti.cursor)

	case VK_DELETE:
		if ti.cursor != ti.mark {
			lo, hi := ui_text_input_sel_range(ti)
			return true, ui_text_input_delete_range(ti, lo, hi)
		}
		if ti.cursor >= ti.len {
			return true, false
		}
		hi := ev.ctrl ? ui_text_input_word_right(ti, ti.cursor) : ui_rune_step(ti,1)
		return true, ui_text_input_delete_range(ti, ti.cursor, hi)
	}

	// 4. Consume non-Ctrl/non-Alt printable keydowns so character keys never leak to global hotkeys
	if !ev.ctrl && !ev.alt {
		is_printable_vk := (ev.vk >= '0' && ev.vk <= '9') || (ev.vk >= 'A' && ev.vk <= 'Z') ||
			ev.vk == VK_SPACE || (ev.vk >= 0xBA && ev.vk <= 0xDF)
		if is_printable_vk {
			return true, false
		}
	}

	return false, false
}

ui_line_range :: proc(ti: ^UI_Text_Input, at: int) -> (start,end: int) {
	start,end = at,at
	for start > 0 && ti.buf[start-1] != '\n' { start -= 1 }
	for end < ti.len && ti.buf[end] != '\n' { end += 1 }
	return
}

// Single text buffer, with per-line hit testing and selection rectangles.
ui_multiline_box :: proc(ui: ^UI_State, box: ^UI_Box, ti: ^UI_Text_Input, sig: UI_Signal, focused: bool, alignment: f32) {
	txt := ui_text_input_str(ti)
	step := math.ceil(ui.font.line_height)+2
	width := max(16,rect_width(box.rect)-16)
	lines: [UI_TEXT_INPUT_CAP+1]int
	count,caret := 1,0
	for ch,i in txt {
		if ch != '\n' { continue }
		lines[count] = i+1
		if i < ti.cursor { caret = count }
		count += 1
	}
	if focused && (sig.pressed || sig.dragging || sig.double_clicked) {
		local := ui.input.mouse_pos - Vec2{box.rect.x0+8,box.rect.y0+6}
		line := clamp(ti.first_line+int(math.floor(local.y/step)),0,count-1)
		start,end := ui_line_range(ti,lines[line])
		offset := math.round(max(0,width-ui_measure_text(&ui.font,txt[start:end]).x)*alignment)
		ti.cursor = start+ui_text_hit_index(&ui.font,txt[start:end],local.x+ti.scroll_x-offset)
		if sig.pressed && !ui.input.shift { ti.mark = ti.cursor }
		if sig.double_clicked { ti.mark,ti.cursor = start,end }
		caret = line
	}
	if focused {
		ti.first_line = clamp(ti.first_line,max(0,caret-2),caret)
		x := ui_measure_text(&ui.font,txt[lines[caret]:ti.cursor]).x
		ti.scroll_x = clamp_f32(ti.scroll_x,max(0,x-width+2),x)
	}
	lo,hi := ui_text_input_sel_range(ti)
	ui_push_parent(ui,box)
	for i in ti.first_line..<min(count,ti.first_line+3) {
		start,end := ui_line_range(ti,lines[i])
		y := 6+f32(i-ti.first_line)*step
		x := 8-ti.scroll_x+math.round(max(0,width-ui_measure_text(&ui.font,txt[start:end]).x)*alignment)
		if focused && lo != hi && lo <= end && hi > start {
			a := ui_measure_text(&ui.font,txt[start:max(start,lo)]).x
			b := ui_measure_text(&ui.font,txt[start:min(end,hi)]).x
			sel := ui_make_box(ui,"",{.Floating_X,.Floating_Y,.Draw_Background})
			sel.fixed_pos = {x+a,y}
			sel.pref_size = {ui_px(max(2,b-a),1),ui_px(step,1)}
			sel.bg_color = pack_rgba8(255,255,255,58)
		}
		line := ui_make_box(ui,"",{.Floating_X,.Floating_Y,.Draw_Text})
		line.fixed_pos = {x,y}
		line.pref_size = {ui_text_dim(0,1),ui_px(step,1)}
		line.label = strings.clone(txt[start:end],arena_allocator(&ui.frame_arena))
		if focused && i == caret {
			cursor := ui_make_box(ui,"",{.Floating_X,.Floating_Y,.Draw_Background})
			cursor.fixed_pos = {x+ui_measure_text(&ui.font,txt[start:ti.cursor]).x,y}
			cursor.pref_size = {ui_px(1,1),ui_px(step,1)}
			cursor.bg_color = ui_theme_color(ui,.Border_Focused)
		}
	}
	ui_pop_parent(ui)
}

ui_text_hit_index :: proc(font: ^UI_Font, text: string, rel_x: f32) -> int {
	if rel_x <= 0 || len(text) == 0 {
		return 0
	}
	x: f32 = 0
	for ch,i in text {
		idx := int(ch) - UI_FONT_FIRST_CHAR
		adv := (idx >= 0 && idx < UI_FONT_NUM_CHARS) ? font.glyphs[idx].x_advance : ui_unicode_glyph(font,ch).x_advance
		if rel_x < x + adv * 0.5 {
			return i
		}
		x += adv
	}
	return len(text)
}

// Unified reusable visual input textbox (reused by Palette, Pane Search, and any future input boxes)
ui_text_input_box :: proc(
	ui: ^UI_State,
	key_id: string,
	ti: ^UI_Text_Input,
	prefix: string,
	placeholder: string,
	suffix: string,
	focused: bool,
	height: UI_Size,
	corner_radius: f32 = 2.0,
) -> ^UI_Box {
	ui_text_input_clamp(ti)
	box := ui_make_box(ui, fmt.tprintf("###%s", key_id), {.Clickable, .Clip})
	box.pref_size = {ui_pct(1.0, 0.0), height}
	box.padding = {8, 3}
	box.bg_color = 0
	box.border_color = 0
	box.border_px = 0.0
	box.corner_radius = corner_radius
	box.hover_cursor = .IBeam
	sig := ui_signal_from_box(ui, box)

	txt := ui_text_input_str(ti)
	prefix_w := (len(prefix) > 0) ? ui_measure_text(&ui.font, prefix).x : 0
	text_x0 := box.padding[0] + prefix_w

	// Mouse click, Shift+click, drag-select, and double-click word select
	if sig.double_clicked && ti.len > 0 {
		rel_x := ui.input.mouse_pos.x - (box.rect.x0 + text_x0)
		hit := clamp(ui_text_hit_index(&ui.font, txt, rel_x), 0, max(0, ti.len - 1))
		if ui_is_word_byte(ti.buf[hit]) {
			lo := hit
			for lo > 0 && ui_is_word_byte(ti.buf[lo - 1]) { lo -= 1 }
			hi := hit + 1
			for hi < ti.len && ui_is_word_byte(ti.buf[hi]) { hi += 1 }
			ti.mark = lo
			ti.cursor = hi
		} else {
			ti.mark = 0
			ti.cursor = ti.len
		}
	} else if sig.pressed {
		rel_x := ui.input.mouse_pos.x - (box.rect.x0 + text_x0)
		idx := ui_text_hit_index(&ui.font, txt, rel_x)
		ti.cursor = idx
		if !ui.input.shift {
			ti.mark = idx
		}
	} else if sig.dragging && ui.input.mouse_delta.x != 0 {
		// Holding still after focus must preserve the field's initial selection.
		rel_x := ui.input.mouse_pos.x - (box.rect.x0 + text_x0)
		ti.cursor = ui_text_hit_index(&ui.font, txt, rel_x)
	}

	box_w := (rect_width(box.rect) > 16) ? rect_width(box.rect) : 320.0
	box_h := (rect_height(box.rect) > 4) ? rect_height(box.rect) : math.round(ui.font_size * 1.85)
	frame_alloc := arena_allocator(&ui.frame_arena)

	ui_push_parent(ui, box)
	if len(prefix) > 0 {
		pbox := ui_make_box(ui, fmt.tprintf("###%s_pfx", key_id), {.Floating_X, .Floating_Y, .Draw_Text})
		pbox.label = strings.clone(prefix, frame_alloc)
		pbox.fixed_pos = {box.padding[0], 0}
		pbox.pref_size = {ui_px(math.ceil(prefix_w) + 2.0, 1.0), ui_pct(1.0, 0.0)}
		pbox.text_color = ui_theme_color(ui, .Text_Muted)
	}

	// Selection highlight rectangle
	if ti.len > 0 && ti.cursor != ti.mark {
		lo, hi := ui_text_input_sel_range(ti)
		sx0 := math.round(text_x0 + ui_measure_text(&ui.font, txt[:lo]).x)
		sx1 := math.round(text_x0 + ui_measure_text(&ui.font, txt[:hi]).x)
		sel_h := math.round(min(box_h - 6.0, ui.font.line_height + 2.0))
		sel_y := math.round((box_h - sel_h) * 0.5)
		sbox := ui_make_box(ui, fmt.tprintf("###%s_sel", key_id), {.Floating_X, .Floating_Y, .Draw_Background})
		sbox.fixed_pos = {sx0, sel_y}
		sbox.pref_size = {ui_px(max(f32(2.0), sx1 - sx0), 1.0), ui_px(max(f32(4.0), sel_h), 1.0)}
		sbox.bg_color = pack_rgba8(255, 255, 255, 58)
		sbox.corner_radius = 1.0
	}

	// Main text or muted placeholder (assigned directly so user text containing "###" is rendered safely)
	disp := (ti.len > 0) ? txt : placeholder
	tbox := ui_make_box(ui, fmt.tprintf("###%s_txt", key_id), {.Floating_X, .Floating_Y, .Draw_Text})
	tbox.label = strings.clone(disp, frame_alloc)
	tbox.fixed_pos = {text_x0, 0}
	tbox.pref_size = {ui_px(max(f32(16.0), box_w - text_x0 - box.padding[0]), 1.0), ui_pct(1.0, 0.0)}
	tbox.text_color = (ti.len > 0) ? ui_theme_color(ui, .Text) : ui_theme_color(ui, .Text_Muted)

	// Crisp pixel-snapped vertical caret & focus underline
	if focused {
		cx := math.round(text_x0 + ui_measure_text(&ui.font, txt[:ti.cursor]).x)
		ch := math.round(min(box_h - 6.0, ui.font.line_height + 1.0))
		cy := math.round((box_h - ch) * 0.5)
		cbox := ui_make_box(ui, fmt.tprintf("###%s_cur", key_id), {.Floating_X, .Floating_Y, .Draw_Background})
		cbox.fixed_pos = {cx, cy}
		cbox.pref_size = {ui_px(1.5, 1.0), ui_px(max(f32(4.0), ch), 1.0)}
		cbox.bg_color = ui_theme_color(ui, .Border_Focused)

		ul := ui_make_box(ui, fmt.tprintf("###%s_ul", key_id), {.Floating_X, .Floating_Y, .Draw_Background})
		ul.fixed_pos = {0, max(f32(0), box_h - 1.0)}
		ul.pref_size = {ui_pct(1.0, 0.0), ui_px(1.0, 1.0)}
		ul.bg_color = ui_theme_color(ui, .Border_Focused)
	}

	// Optional right-aligned suffix (e.g. "[1/3]" match count)
	if len(suffix) > 0 {
		sw := ui_measure_text(&ui.font, suffix).x
		sfx := ui_make_box(ui, fmt.tprintf("###%s_sfx", key_id), {.Floating_X, .Floating_Y, .Draw_Text})
		sfx.label = strings.clone(suffix, frame_alloc)
		sfx.fixed_pos = {max(text_x0, box_w - sw - box.padding[0]), 0}
		sfx.pref_size = {ui_px(math.ceil(sw) + 2.0, 1.0), ui_pct(1.0, 0.0)}
		sfx.text_color = ui_theme_color(ui, .Text_Muted)
	}
	ui_pop_parent(ui)
	return box
}

// --- Alternating-Axis Panel Tree Operations ---

panel_alloc_node :: proc(pt: ^Panel_Tree) -> (u32, bool) {
	for i in 0 ..< PANEL_POOL_MAX {
		if !pt.nodes[i].alive {
			pt.nodes[i] = Panel_Node{
				alive         = true,
				first         = PANEL_NULL,
				last          = PANEL_NULL,
				next          = PANEL_NULL,
				prev          = PANEL_NULL,
				parent        = PANEL_NULL,
				pct_of_parent = 1.0,
				tab_side      = .Top,
			}
			return u32(i), true
		}
	}
	return PANEL_NULL, false
}

panel_next_view_id :: proc(pt: ^Panel_Tree) -> u32 {
	pt.next_view_id += 1
	return pt.next_view_id
}

panel_is_valid :: proc(pt: ^Panel_Tree, id: u32) -> bool {
	return id != PANEL_NULL && int(id) < PANEL_POOL_MAX && pt.nodes[id].alive
}

panel_is_leaf :: proc(pt: ^Panel_Tree, id: u32) -> bool {
	if !panel_is_valid(pt, id) {
		return false
	}
	return pt.nodes[id].first == PANEL_NULL
}

panel_link_child_back :: proc(pt: ^Panel_Tree, parent_id, child_id: u32) {
	p := &pt.nodes[parent_id]
	c := &pt.nodes[child_id]
	c.parent = parent_id
	c.next = PANEL_NULL
	c.prev = p.last
	if p.last != PANEL_NULL {
		pt.nodes[p.last].next = child_id
	} else {
		p.first = child_id
	}
	p.last = child_id
	p.child_count += 1
}

panel_link_child_relative :: proc(pt: ^Panel_Tree, parent_id, ref_id, new_id: u32, after: bool) {
	p := &pt.nodes[parent_id]
	r := &pt.nodes[ref_id]
	n := &pt.nodes[new_id]
	n.parent = parent_id
	if after {
		n.prev = ref_id
		n.next = r.next
		if r.next != PANEL_NULL {
			pt.nodes[r.next].prev = new_id
		} else {
			p.last = new_id
		}
		r.next = new_id
	} else {
		n.next = ref_id
		n.prev = r.prev
		if r.prev != PANEL_NULL {
			pt.nodes[r.prev].next = new_id
		} else {
			p.first = new_id
		}
		r.prev = new_id
	}
	p.child_count += 1
}

panel_unlink_child :: proc(pt: ^Panel_Tree, child_id: u32) {
	c := &pt.nodes[child_id]
	pid := c.parent
	if !panel_is_valid(pt, pid) {
		return
	}
	p := &pt.nodes[pid]
	if c.prev != PANEL_NULL {
		pt.nodes[c.prev].next = c.next
	} else {
		p.first = c.next
	}
	if c.next != PANEL_NULL {
		pt.nodes[c.next].prev = c.prev
	} else {
		p.last = c.prev
	}
	p.child_count -= 1
	c.parent = PANEL_NULL
	c.prev = PANEL_NULL
	c.next = PANEL_NULL
}

panel_normalize_children :: proc(pt: ^Panel_Tree, parent_id: u32) {
	if !panel_is_valid(pt, parent_id) {
		return
	}
	p := &pt.nodes[parent_id]
	sum: f32 = 0
	for cid := p.first; cid != PANEL_NULL; cid = pt.nodes[cid].next {
		sum += max(f32(0.01), pt.nodes[cid].pct_of_parent)
	}
	if sum <= 1e-6 {
		return
	}
	for cid := p.first; cid != PANEL_NULL; cid = pt.nodes[cid].next {
		pt.nodes[cid].pct_of_parent = max(f32(0.01), pt.nodes[cid].pct_of_parent) / sum
	}
}

panel_fix_axes_recursive :: proc(pt: ^Panel_Tree, id: u32, axis: UI_Axis) {
	if !panel_is_valid(pt, id) {
		return
	}
	pt.nodes[id].split_axis = axis
	child_axis := ui_axis_flip(axis)
	for cid := pt.nodes[id].first; cid != PANEL_NULL; cid = pt.nodes[cid].next {
		panel_fix_axes_recursive(pt, cid, child_axis)
	}
}

// New workspaces and explicit resets only. Saved projects restore their own tree.
panel_tree_init_default :: proc(pt: ^Panel_Tree, studio: Studio_Kind = .Arrange) {
	pt^ = Panel_Tree{
		root      = PANEL_NULL,
		focused   = PANEL_NULL,
		zoom_root = PANEL_NULL,
	}

	root_id, _ := panel_alloc_node(pt)
	outliner_id, _ := panel_alloc_node(pt)
	design_id, _ := panel_alloc_node(pt)
	vector_id, _ := panel_alloc_node(pt)
	inspector_id, _ := panel_alloc_node(pt)

	pt.nodes[root_id].split_axis = .X
	pt.nodes[root_id].pct_of_parent = 1.0

	setup_leaf :: proc(pt: ^Panel_Tree, id: u32, pct: f32, kind: View_Kind) {
		pt.nodes[id].split_axis = .Y
		pt.nodes[id].pct_of_parent = pct
		pt.nodes[id].tabs[0] = Panel_Tab{view_id = panel_next_view_id(pt), kind = kind}
		pt.nodes[id].tab_count = 1
		pt.nodes[id].selected_tab = 0
	}

	right, _ := panel_alloc_node(pt)
	pt.nodes[right].split_axis = .Y
	if studio == .Instructions {
		setup_leaf(pt, outliner_id, 0.14, .Outliner)
		setup_leaf(pt, design_id, 0.41, .Step_3D)
		setup_leaf(pt, vector_id, 0.72, .Instructions_Canvas)
		setup_leaf(pt, inspector_id, 0.28, .Inspector)
		pt.nodes[right].pct_of_parent = 0.45
		panel_link_child_back(pt, root_id, outliner_id)
		panel_link_child_back(pt, root_id, design_id)
		panel_link_child_back(pt, root_id, right)
		panel_link_child_back(pt, right, vector_id)
		panel_link_child_back(pt, right, inspector_id)
		pt.focused = design_id
	} else {
		left, _ := panel_alloc_node(pt)
		parts, _ := panel_alloc_node(pt)
		pt.nodes[left].split_axis = .Y
		pt.nodes[left].pct_of_parent = 0.28
		pt.nodes[right].pct_of_parent = 0.22
		setup_leaf(pt, design_id, 0.40, .Design_Space)
		setup_leaf(pt, outliner_id, 0.60, .Outliner)
		setup_leaf(pt, vector_id, 0.50, .Vector_Space)
		setup_leaf(pt, inspector_id, 0.74, .Inspector)
		setup_leaf(pt, parts, 0.26, .BOM)
		panel_link_child_back(pt, root_id, left)
		panel_link_child_back(pt, root_id, vector_id)
		panel_link_child_back(pt, root_id, right)
		panel_link_child_back(pt, left, design_id)
		panel_link_child_back(pt, left, outliner_id)
		panel_link_child_back(pt, right, inspector_id)
		panel_link_child_back(pt, right, parts)
		pt.focused = vector_id
	}
	pt.nodes[inspector_id].tabs[1] = Panel_Tab{view_id = panel_next_view_id(pt), kind = .Versions}
	pt.nodes[inspector_id].tabs[2] = Panel_Tab{view_id = panel_next_view_id(pt), kind = studio == .Arrange ? .Joint_Features : .Export}
	pt.nodes[inspector_id].tab_count = 3
	pt.root = root_id
	pt.zoom_root = PANEL_NULL
}

panel_leaf_count :: proc(pt: ^Panel_Tree) -> int {
	count := 0
	for i in 0 ..< PANEL_POOL_MAX {
		if pt.nodes[i].alive && pt.nodes[i].first == PANEL_NULL {
			count += 1
		}
	}
	return count
}

panel_collect_leaves_recursive :: proc(pt: ^Panel_Tree, id: u32, out: ^[dynamic]u32) {
	if !panel_is_valid(pt, id) {
		return
	}
	if panel_is_leaf(pt, id) {
		append(out, id)
		return
	}
	for cid := pt.nodes[id].first; cid != PANEL_NULL; cid = pt.nodes[cid].next {
		panel_collect_leaves_recursive(pt, cid, out)
	}
}

panel_first_leaf :: proc(pt: ^Panel_Tree, start_id: u32) -> u32 {
	if !panel_is_valid(pt, start_id) {
		return PANEL_NULL
	}
	cur := start_id
	for !panel_is_leaf(pt, cur) {
		cur = pt.nodes[cur].first
	}
	return cur
}

panel_target_rect_child :: proc(pt: ^Panel_Tree, parent_rect: Rect, parent_id, child_id: u32) -> Rect {
	rect := parent_rect
	if !panel_is_valid(pt, parent_id) {
		return rect_round(rect)
	}
	p := &pt.nodes[parent_id]
	w := rect_width(parent_rect)
	h := rect_height(parent_rect)
	if p.split_axis == .X {
		cursor := parent_rect.x0
		for cid := p.first; cid != PANEL_NULL; cid = pt.nodes[cid].next {
			next_x := cursor + w * pt.nodes[cid].pct_of_parent
			if cid == child_id {
				rect.x0 = cursor
				rect.x1 = next_x
				break
			}
			cursor = next_x
		}
	} else {
		cursor := parent_rect.y0
		for cid := p.first; cid != PANEL_NULL; cid = pt.nodes[cid].next {
			next_y := cursor + h * pt.nodes[cid].pct_of_parent
			if cid == child_id {
				rect.y0 = cursor
				rect.y1 = next_y
				break
			}
			cursor = next_y
		}
	}
	return rect_round(rect)
}

panel_target_rect :: proc(pt: ^Panel_Tree, root_rect: Rect, root_id, panel_id: u32) -> Rect {
	if !panel_is_valid(pt, panel_id) || panel_id == root_id {
		return rect_round(root_rect)
	}
	ancestors: [PANEL_POOL_MAX]u32
	anc_count := 0
	for p := panel_id; p != PANEL_NULL && p != root_id; p = pt.nodes[p].parent {
		ancestors[anc_count] = p
		anc_count += 1
		if anc_count >= PANEL_POOL_MAX {
			break
		}
	}
	cur_rect := root_rect
	for i := anc_count - 1; i >= 0; i -= 1 {
		node_id := ancestors[i]
		par_id := pt.nodes[node_id].parent
		cur_rect = panel_target_rect_child(pt, cur_rect, par_id, node_id)
	}
	return rect_round(cur_rect)
}

panel_add_tab :: proc(pt: ^Panel_Tree, leaf_id: u32, tab: Panel_Tab, select: bool = true) -> bool {
	if !panel_is_leaf(pt, leaf_id) {
		return false
	}
	n := &pt.nodes[leaf_id]
	if n.tab_count >= PANEL_MAX_TABS {
		return false
	}
	n.tabs[n.tab_count] = tab
	if select {
		n.selected_tab = n.tab_count
	}
	n.tab_count += 1
	return true
}

panel_find_view :: proc(pt: ^Panel_Tree, kind: View_Kind) -> (panel_id: u32, tab_idx: int, found: bool) {
	for i in 0 ..< PANEL_POOL_MAX {
		n := &pt.nodes[i]
		if !n.alive || n.first != PANEL_NULL {
			continue
		}
		for ti in 0 ..< n.tab_count {
			if n.tabs[ti].kind == kind {
				return u32(i), ti, true
			}
		}
	}
	return PANEL_NULL, -1, false
}

panel_collapse_single_child :: proc(pt: ^Panel_Tree, parent_id: u32) {
	if !panel_is_valid(pt, parent_id) {
		return
	}
	p := &pt.nodes[parent_id]
	if p.child_count != 1 {
		return
	}
	only_id := p.first
	gp_id := p.parent
	pct_saved := p.pct_of_parent

	panel_unlink_child(pt, only_id)
	if gp_id == PANEL_NULL {
		// Promoted child becomes the new root
		pt.root = only_id
		pt.nodes[only_id].parent = PANEL_NULL
		pt.nodes[only_id].pct_of_parent = 1.0
		if pt.zoom_root == parent_id {
			pt.zoom_root = only_id
		}
		p.alive = false
		panel_fix_axes_recursive(pt, pt.root, pt.nodes[pt.root].split_axis)
		return
	}

	gp := &pt.nodes[gp_id]
	if !panel_is_leaf(pt, only_id) && pt.nodes[only_id].split_axis == gp.split_axis {
		// Same split axis as grandparent: splice grandchildren directly into grandparent
		ref := parent_id
		cid := pt.nodes[only_id].first
		for cid != PANEL_NULL {
			nxt := pt.nodes[cid].next
			panel_unlink_child(pt, cid)
			pt.nodes[cid].pct_of_parent *= pct_saved
			panel_link_child_relative(pt, gp_id, ref, cid, true)
			ref = cid
			cid = nxt
		}
		panel_unlink_child(pt, parent_id)
		pt.nodes[only_id].alive = false
		p.alive = false
		if pt.zoom_root == parent_id || pt.zoom_root == only_id {
			pt.zoom_root = PANEL_NULL
		}
		panel_normalize_children(pt, gp_id)
		panel_fix_axes_recursive(pt, pt.root, pt.nodes[pt.root].split_axis)
		return
	}

	// Replace parent_id in grandparent's child list with only_id
	pt.nodes[only_id].pct_of_parent = pct_saved
	panel_link_child_relative(pt, gp_id, parent_id, only_id, true)
	panel_unlink_child(pt, parent_id)
	p.alive = false
	if pt.zoom_root == parent_id {
		pt.zoom_root = only_id
	}
	panel_normalize_children(pt, gp_id)
	panel_fix_axes_recursive(pt, pt.root, pt.nodes[pt.root].split_axis)
}

panel_split :: proc(
	pt: ^Panel_Tree,
	target_id: u32,
	dir: Panel_Split_Dir,
	new_kind: View_Kind,
	existing_tab: ^Panel_Tab = nil,
) -> (new_leaf: u32, ok: bool) {
	if !panel_is_valid(pt, target_id) {
		return PANEL_NULL, false
	}
	want_axis: UI_Axis = (dir == .Left || dir == .Right) ? .X : .Y
	after := (dir == .Right || dir == .Down)

	new_id, ok_alloc := panel_alloc_node(pt)
	if !ok_alloc {
		return PANEL_NULL, false
	}
	tab := (existing_tab != nil) ? existing_tab^ : Panel_Tab{view_id = panel_next_view_id(pt), kind = new_kind}
	pt.nodes[new_id].tabs[0] = tab
	pt.nodes[new_id].tab_count = 1
	pt.nodes[new_id].selected_tab = 0

	parent_id := pt.nodes[target_id].parent
	if panel_is_valid(pt, parent_id) && pt.nodes[parent_id].split_axis == want_axis {
		// Insert directly as sibling under parent
		half := pt.nodes[target_id].pct_of_parent * 0.5
		pt.nodes[target_id].pct_of_parent = half
		pt.nodes[new_id].pct_of_parent = half
		pt.nodes[new_id].split_axis = ui_axis_flip(want_axis)
		panel_link_child_relative(pt, parent_id, target_id, new_id, after)
		panel_normalize_children(pt, parent_id)
	} else {
		// Wrap target_id in a new internal parent splitting along want_axis
		wrap_id, ok_wrap := panel_alloc_node(pt)
		if !ok_wrap {
			pt.nodes[new_id].alive = false
			return PANEL_NULL, false
		}
		saved_pct := pt.nodes[target_id].pct_of_parent
		pt.nodes[wrap_id].split_axis = want_axis
		pt.nodes[wrap_id].pct_of_parent = saved_pct

		if parent_id == PANEL_NULL {
			pt.root = wrap_id
		} else {
			panel_link_child_relative(pt, parent_id, target_id, wrap_id, true)
			panel_unlink_child(pt, target_id)
		}

		pt.nodes[target_id].pct_of_parent = 0.5
		pt.nodes[new_id].pct_of_parent = 0.5
		if after {
			panel_link_child_back(pt, wrap_id, target_id)
			panel_link_child_back(pt, wrap_id, new_id)
		} else {
			panel_link_child_back(pt, wrap_id, new_id)
			panel_link_child_back(pt, wrap_id, target_id)
		}
		if pt.zoom_root == target_id {
			pt.zoom_root = wrap_id
		}
		panel_fix_axes_recursive(pt, pt.root, pt.nodes[pt.root].split_axis)
	}

	pt.focused = new_id
	return new_id, true
}

panel_close :: proc(pt: ^Panel_Tree, panel_id: u32) -> bool {
	if !panel_is_leaf(pt, panel_id) || panel_leaf_count(pt) <= 1 {
		return false
	}
	parent_id := pt.nodes[panel_id].parent
	if !panel_is_valid(pt, parent_id) {
		return false
	}

	panel_unlink_child(pt, panel_id)
	pt.nodes[panel_id].alive = false
	panel_normalize_children(pt, parent_id)

	if pt.zoom_root == panel_id {
		pt.zoom_root = PANEL_NULL
	}
	panel_collapse_single_child(pt, parent_id)

	if !panel_is_leaf(pt, pt.focused) {
		pt.focused = panel_first_leaf(pt, pt.root)
	}
	if pt.zoom_root != PANEL_NULL && !panel_is_valid(pt, pt.zoom_root) {
		pt.zoom_root = PANEL_NULL
	}
	return true
}

panel_close_tab :: proc(pt: ^Panel_Tree, panel_id: u32, tab_idx: int) -> bool {
	if !panel_is_leaf(pt, panel_id) {
		return false
	}
	n := &pt.nodes[panel_id]
	if tab_idx < 0 || tab_idx >= n.tab_count {
		return false
	}
	if n.tab_count == 1 {
		if panel_leaf_count(pt) <= 1 {
			return false // Never close the very last tab of the last panel
		}
		return panel_close(pt, panel_id)
	}
	for i := tab_idx; i < n.tab_count - 1; i += 1 {
		n.tabs[i] = n.tabs[i + 1]
	}
	n.tab_count -= 1
	if n.selected_tab >= n.tab_count {
		n.selected_tab = n.tab_count - 1
	}
	return true
}

panel_move_tab :: proc(pt: ^Panel_Tree, src_panel: u32, src_idx: int, dst_panel: u32, dst_idx: int) -> bool {
	if !panel_is_leaf(pt, src_panel) || !panel_is_leaf(pt, dst_panel) {
		return false
	}
	sn := &pt.nodes[src_panel]
	dn := &pt.nodes[dst_panel]
	if src_idx < 0 || src_idx >= sn.tab_count {
		return false
	}
	tab := sn.tabs[src_idx]

	if src_panel == dst_panel {
		target := clamp(dst_idx, 0, sn.tab_count - 1)
		if target == src_idx {
			return true
		}
		for i := src_idx; i < sn.tab_count - 1; i += 1 {
			sn.tabs[i] = sn.tabs[i + 1]
		}
		for i := sn.tab_count - 1; i > target; i -= 1 {
			sn.tabs[i] = sn.tabs[i - 1]
		}
		sn.tabs[target] = tab
		sn.selected_tab = target
		return true
	}

	if dn.tab_count >= PANEL_MAX_TABS {
		return false
	}
	insert_at := clamp(dst_idx, 0, dn.tab_count)
	for i := dn.tab_count; i > insert_at; i -= 1 {
		dn.tabs[i] = dn.tabs[i - 1]
	}
	dn.tabs[insert_at] = tab
	dn.tab_count += 1
	dn.selected_tab = insert_at
	pt.focused = dst_panel

	_ = panel_close_tab(pt, src_panel, src_idx)
	return true
}

panel_resize_pair :: proc(pt: ^Panel_Tree, min_child, max_child: u32, new_min_pct, new_max_pct: f32) -> bool {
	if !panel_is_valid(pt, min_child) || !panel_is_valid(pt, max_child) {
		return false
	}
	if pt.nodes[min_child].parent != pt.nodes[max_child].parent {
		return false
	}
	total := pt.nodes[min_child].pct_of_parent + pt.nodes[max_child].pct_of_parent
	if total <= 1e-4 {
		return false
	}
	mn := clamp_f32(new_min_pct, 0.05, total - 0.05)
	mx := total - mn
	_ = new_max_pct
	pt.nodes[min_child].pct_of_parent = mn
	pt.nodes[max_child].pct_of_parent = mx
	panel_normalize_children(pt, pt.nodes[min_child].parent)
	return true
}

panel_visible_root :: proc(pt: ^Panel_Tree) -> u32 {
	return panel_is_valid(pt,pt.zoom_root) ? pt.zoom_root : pt.root
}

panel_focus_cycle :: proc(pt: ^Panel_Tree, delta: int) {
	leaves := make([dynamic]u32, 0, 16, context.temp_allocator)
	panel_collect_leaves_recursive(pt, panel_visible_root(pt), &leaves)
	if len(leaves) == 0 {
		return
	}
	cur_idx := 0
	for lid, i in leaves {
		if lid == pt.focused {
			cur_idx = i
			break
		}
	}
	next_idx := (cur_idx + delta) % len(leaves)
	if next_idx < 0 {
		next_idx += len(leaves)
	}
	pt.focused = leaves[next_idx]
}

panel_focus_direction :: proc(pt: ^Panel_Tree, content_rect: Rect, dir: Panel_Split_Dir) {
	if !panel_is_leaf(pt, pt.focused) {
		return
	}
	leaves := make([dynamic]u32, 0, 16, context.temp_allocator)
	root := panel_visible_root(pt)
	panel_collect_leaves_recursive(pt, root, &leaves)
	cur_rect := panel_target_rect(pt, content_rect, root, pt.focused)
	cur_c := rect_center(cur_rect)

	best_id := pt.focused
	best_score: f32 = 1e30
	for lid in leaves {
		if lid == pt.focused {
			continue
		}
		r := panel_target_rect(pt, content_rect, root, lid)
		c := rect_center(r)
		d := c - cur_c
		valid := false
		primary: f32 = 0
		secondary: f32 = 0
		switch dir {
		case .Left:
			valid = d.x < -1.0
			primary = -d.x
			secondary = math.abs(d.y)
		case .Right:
			valid = d.x > 1.0
			primary = d.x
			secondary = math.abs(d.y)
		case .Up:
			valid = d.y < -1.0
			primary = -d.y
			secondary = math.abs(d.x)
		case .Down:
			valid = d.y > 1.0
			primary = d.y
			secondary = math.abs(d.x)
		}
		if valid {
			score := primary + secondary * 2.5
			if score < best_score {
				best_score = score
				best_id = lid
			}
		}
	}
	pt.focused = best_id
}

panel_toggle_zoom :: proc(pt: ^Panel_Tree, panel_id: u32) {
	if pt.zoom_root != PANEL_NULL {
		pt.zoom_root = PANEL_NULL
	} else if panel_is_valid(pt, panel_id) {
		pt.zoom_root = panel_id
	}
}

panel_tree_verify_invariants :: proc(pt: ^Panel_Tree) -> (ok: bool, reason: string) {
	if !panel_is_valid(pt, pt.root) {
		return false, "panel tree root is invalid"
	}
	if !panel_is_leaf(pt, pt.focused) {
		return false, "focused panel is not a valid leaf"
	}
	if pt.zoom_root != PANEL_NULL && !panel_is_valid(pt, pt.zoom_root) {
		return false, "zoom_root is not a valid panel"
	}

	visited: [PANEL_POOL_MAX]bool
	verify_node :: proc(pt: ^Panel_Tree, id: u32, expected_parent: u32, visited: ^[PANEL_POOL_MAX]bool) -> (bool, string) {
		if !panel_is_valid(pt, id) {
			return false, "invalid child node reference"
		}
		if visited[id] {
			return false, "cycle detected in panel tree"
		}
		visited[id] = true
		n := &pt.nodes[id]
		if n.parent != expected_parent {
			return false, "mismatched parent pointer"
		}
		if n.first == PANEL_NULL {
			// Leaf invariants
			if n.child_count != 0 {
				return false, "leaf has non-zero child_count"
			}
			if n.tab_count <= 0 || n.tab_count > PANEL_MAX_TABS {
				return false, "leaf has invalid tab_count"
			}
			if n.selected_tab < 0 || n.selected_tab >= n.tab_count {
				return false, "leaf has out-of-range selected_tab"
			}
			return true, ""
		}
		// Internal node invariants: never a degenerate 1-child wrapper
		if n.child_count < 2 {
			return false, fmt.tprintf("internal panel %d has < 2 children (%d)", id, n.child_count)
		}
		pct_sum: f32 = 0
		actual_count := 0
		for cid := n.first; cid != PANEL_NULL; cid = pt.nodes[cid].next {
			actual_count += 1
			pct_sum += pt.nodes[cid].pct_of_parent
			if pt.nodes[cid].pct_of_parent <= 0 {
				return false, "child pct_of_parent must be > 0"
			}
			if !panel_is_leaf(pt, cid) && pt.nodes[cid].split_axis == n.split_axis {
				return false, "non-alternating split axis between internal parent and child"
			}
			sub_ok, sub_msg := verify_node(pt, cid, id, visited)
			if !sub_ok {
				return false, sub_msg
			}
		}
		if actual_count != n.child_count {
			return false, "internal panel child_count mismatch"
		}
		if math.abs(pct_sum - 1.0) > 1e-3 {
			return false, fmt.tprintf("internal panel %d sibling pct_of_parent sum=%.4f != 1.0", id, pct_sum)
		}
		return true, ""
	}

	return verify_node(pt, pt.root, PANEL_NULL, &visited)
}
