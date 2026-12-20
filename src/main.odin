package main

import "base:intrinsics"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:mem/virtual"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:sys/windows"

DEFAULT_SERVER_PORT :: u16(18490)
MAX_INGEST_BYTES :: 128 * mem.Megabyte
MAX_LOG_ENTRIES :: 64

// Virtual key constants
VK_BACK      :: u32(0x08)
VK_TAB       :: u32(0x09)
VK_RETURN    :: u32(0x0D)
VK_MENU      :: u32(0x12)
VK_ESCAPE    :: u32(0x1B)
VK_SPACE     :: u32(0x20)
VK_END       :: u32(0x23)
VK_HOME      :: u32(0x24)
VK_LEFT      :: u32(0x25)
VK_UP        :: u32(0x26)
VK_RIGHT     :: u32(0x27)
VK_DOWN      :: u32(0x28)
VK_DELETE    :: u32(0x2E)
VK_F7        :: u32(0x76)
VK_OEM_PLUS  :: u32(0xBB)
VK_OEM_COMMA :: u32(0xBC)
VK_OEM_MINUS :: u32(0xBD)

// --- Everything-Is-a-Command Tagged Union ---

Cmd_Load_Sample :: struct { name: string }
Cmd_Load_File :: struct { path: string }
Cmd_Ingest_Buffer :: struct { data: []u8, source_label: string }
Cmd_Save_BRP0 :: struct { path: string }

Cmd_Select_Face :: struct { face_id: u32 }
Cmd_Select_Part :: struct { body_id: u32, additive: bool }
Cmd_Clear_Selection :: struct {}
Cmd_Detect_Tab_Slots :: struct { clearance_mm: f64 }
Cmd_Resize_Part_List :: struct { height_em: f32, field_id: u64 }
Slot_Ref :: struct { flat_id, loop_index: u32 }
Cmd_Remove_Slot :: distinct Slot_Ref
Cmd_Slot_Mode :: struct { active, tabs, notches: bool }
Cmd_Edit_Slots :: struct {
	action: enum { Toggle, Add, Remove, Reset },
	point, end: Vec2_f64,
	box: bool,
	tolerance: f64,
}
Cmd_Select_All_Parts :: struct {}

Cmd_Draw :: struct {
	stroke: []Vec2_f64,
	action: Draw_Action,
	filter: Auto_Select,
	tool: Draw_Tool,
	parts_only: bool,
	mode: int,
	p, drag: Vec2_f64,
	free, constrain, additive, subtract, crossing: bool,
	join_endpoint: bool,
	snap_point: Vec2_f64,
	angle, scale: f64,
	whole: bool,
	axis: Vec_Axis_Lock,
	operation: Path_Op,
	topology: Art_Command,
	file: string,
	align: Align_Mode,
	layer: Proj_Layer,
	index: int,
}
Cmd_Send_Flat :: struct { skip_non_flat: bool }
Cmd_Dismiss_Flat_Prompt :: struct {}
Cmd_Select_Node :: struct { node_idx: u32, additive: bool }
Outliner_Section :: enum u8 {
	Design_Space,
	Vector_Space,
}
Cmd_Toggle_Outliner_Section :: struct { section: Outliner_Section }
Cmd_Toggle_Vector_Branch :: struct { item_id: u32 }
Cmd_Preview_Spacing :: struct { start_px, end_px: Vec2, axis: Vec_Axis_Lock }
Cmd_Cancel_Spacing :: struct {}
Cmd_Toggle_Spacing :: struct { group: bool }
Cmd_Collapse_All_Child_Nodes :: struct { node_idx: u32 }
Cmd_Toggle_Hide_Selected :: struct {}
Cmd_Row_Visibility :: struct { id: u32, source: enum {Node,Body,Item} }
Cmd_Toggle_Markings :: struct {}
Cmd_Isolate_Selection :: struct {}
Cmd_Show_All :: struct {}
Cmd_Isolate_Laid :: struct {}
Cmd_Isolate_Unlaid :: struct {}
Cmd_Hierarchy_Select_Step :: struct { expand: bool, in_vector: bool }
Cmd_Enter_Radius_Select :: struct { in_vector: bool }
Cmd_Select_Radius :: struct { origin_mm: Vec3_f64, radius_mm: f64, in_vector: bool, origin_2d_mm: Vec2_f64 }
Cmd_Flip_Flat_Side :: struct { item_id: u32 }
Cmd_Begin_Flat_Face_Select :: struct {}
Cmd_Stop_Flat_Face_Select :: struct { cancel: bool }
Cmd_Set_Flat_Face :: struct { item_id: u32, face_id: u32 }
Cmd_Remove_Flat :: struct { flat_id: u32 }
Cmd_Select_Component :: struct { id: u32 }
Cmd_Select_Flat :: struct { flat_id: u32, additive: bool }
Cmd_Translate_Selected_Flats :: struct { delta_mm: Vec2_f64 }
Cmd_Rotate_Selected_Flats :: struct { delta_deg: f64, pivot: Vec2_f64, custom: bool }
Cmd_Add_Sheet :: struct { size_mm: Vec2_f64, pos_mm: Vec2_f64, has_pos: bool }
Cmd_Resize_Sheet :: struct { item_id: u32, size_mm: Vec2_f64 }
Cmd_Set_Sheet_Rank :: struct { item_id: u32, rank: u16 }
Cmd_Add_Label :: struct { parent_id: u32, text_height_mm: f64, anchor: Label_Anchor, ephemeral: bool }
Cmd_Format_Text :: struct { content, family: string, mask, value: u8 }
Cmd_Open_Font_Menu :: struct { query: string }
Cmd_Set_Label_Height :: struct { item_id: u32, text_height_mm: f64, centered: bool }
Cmd_Set_Label_Anchor :: struct { item_id: u32, anchor: Label_Anchor }
Cmd_Set_Flat_Parent :: struct { item_id: u32, parent_id: u32 }
Cmd_Set_Flat_Transform :: struct { item_id: u32, pos_mm: Vec2_f64, rot_deg: f64 }
Cmd_Edit_Selected :: struct { field: Inspector_Field, expression: string }
Cmd_Duplicate_Selected_Flats :: struct { ephemeral: bool }
Cmd_Delete_Selected_Flats :: struct {}
Cmd_Align_Selected_Flats :: struct { mode: Align_Mode }
Cmd_Pattern_Selected_Flats :: struct {
	count_1:   int,
	step_1_mm: Vec2_f64,
	count_2:   int,
	step_2_mm: Vec2_f64,
	alternate_flip: bool,
}

Cmd_Box_Select :: struct {
	in_vector: bool,
	start_pos: Vec2,
	end_pos:   Vec2,
	additive:  bool,
	deselect:  bool,
}

Cmd_Offset_Thickness :: struct { face_id: u32, delta_mm: f64 }
Cmd_Export_SVG :: struct { face_id: u32, out_path: string, selection_only: bool }
Cmd_Export_DXF :: struct { face_id: u32, out_path: string, selection_only: bool }

Cmd_Copy_SVG :: struct { selection_only: bool }

Cmd_Reject_Changes :: struct { node, change: int }
Cmd_Review_Branch :: struct { node: int, keep: bool }
Cmd_Snap_Transform :: struct { origin, reference, target: Vec2_f64, rotate: bool }
Cmd_Set_Diff_Mode :: struct { mode: Diff_Mode }
Cmd_Select_Diff_Change :: struct { index: int }
Cmd_Next_Diff_Change :: struct { unresolved_only: bool }
Cmd_Prev_Diff_Change :: struct { unresolved_only: bool }
Cmd_Sync_Updated_Flats :: struct {}
Cmd_Accept_Diff :: struct {}
Cmd_Reject_Update :: struct {}
Cmd_Target_Update :: struct { node_idx: int }
Cmd_Resolve_Diff_Accept :: struct { change_idx: int }
Cmd_Resolve_Diff_Keep_Old :: struct { change_idx: int }
Cmd_Resolve_Diff_Delete_Vector :: struct { change_idx: int }
Cmd_Resolve_Diff_Keep_Detached :: struct { change_idx: int }
Cmd_Resolve_Diff_Relink :: struct { change_idx: int, target_comp_idx: u32, target_body_id: u32 }
Cmd_Resolve_Diff_Send_Flat :: struct { change_idx: int }
Cmd_Begin_Relink_Picker :: struct { change_idx: int, pick_3d: bool }
Cmd_Cancel_Relink_Picker :: struct {}

Cmd_Split_Panel :: struct { panel_id: u32, dir: Panel_Split_Dir, view_kind: View_Kind }
Cmd_Close_Panel :: struct { panel_id: u32 }
Cmd_Resize_Split :: struct { min_child: u32, max_child: u32, min_pct: f32, max_pct: f32 }
Cmd_Select_Tab :: struct { panel_id: u32, tab_idx: int }
Cmd_Move_Tab :: struct { src_panel: u32, src_tab: int, dst_panel: u32, dst_idx: int }
Cmd_Dock_Tab_Split :: struct { src_panel: u32, src_tab: int, dst_panel: u32, dir: Panel_Split_Dir }
Cmd_Close_Tab :: struct { panel_id: u32, tab_idx: int }
Cmd_Focus_Panel :: struct { panel_id: u32 }
Cmd_Focus_Panel_Cycle :: struct { delta: int }
Cmd_Focus_Panel_Dir :: struct { dir: Panel_Split_Dir }
Cmd_Toggle_Zoom_Panel :: struct { panel_id: u32 }
Cmd_Open_View :: struct { panel_id: u32, view_kind: View_Kind }
Cmd_Toggle_Tab_Bar_Side :: struct { panel_id: u32 }
Cmd_Toggle_Pane_Search :: struct { panel_id: u32 }
Studio_Kind :: enum u32 { Arrange, Instructions }
Cmd_Switch_Studio :: struct { studio: Studio_Kind }
Cmd_Scroll_Mode :: struct { mode: Scroll_Mode }
Scroll_Mode :: enum { Auto, Touchpad, Mouse }
Cmd_Reset_Layout :: struct {}

Cmd_Set_Camera :: struct { yaw_deg: f32, pitch_deg: f32, distance: f32 }
Cmd_Orbit_Camera :: struct { dyaw: f32, dpitch: f32, droll: f32, turntable: bool }
Cmd_Pan_Camera :: struct { dx_px: f32, dy_px: f32, vp_h: f32 }
Cmd_Zoom_Camera :: struct { wheel_delta: f32 }
Cmd_Reset_Camera :: struct {}
Cmd_Frame_Selection :: struct { arrange, eagle, all_geometry: bool }
Cmd_End_Eagle :: struct { cursor: Vec2, cancel: bool }
Cmd_Pan_Zoom_Vector :: struct { dpan_px: Vec2, wheel_delta: f32, has_zoom_pos: bool, zoom_pos: Vec2 }
Cmd_Set_Font_Size :: struct { delta_px: f32 }

Palette_Kind :: enum u8 {
	None,
	Command,
	Add_Tab,
	Studio,
}

Cmd_Open_Palette :: struct {
	kind:         Palette_Kind,
	target_panel: u32,
	anchor:       Rect,
}

Cmd_Begin_KB_Insert :: struct {
	view_kind:    View_Kind,
	target_panel: u32,
}

KB_Insert_State :: struct {
	active:       bool,
	view_kind:    View_Kind,
	target_panel: u32,
}

Cmd_Undo :: struct {}
Cmd_Redo :: struct {}
Cmd_Save_Project :: struct { path: string, force_dialog: bool }
Cmd_New_Project :: struct {}
Cmd_Load_Project :: struct { path: string }
Cmd_Create_Version :: struct { label: string, trigger: Version_Trigger }
Cmd_Restore_Version :: struct { version_id: u32 }
Cmd_Delete_Version :: struct { version_id: u32 }
Cmd_Profiler :: struct {
	action: enum {Start, Stop, Freeze, Inspect},
	age: int,
}
Cmd_Diag_Dump :: struct { out_path: string, include_minidump: bool }
Cmd_Render_PNG :: struct { out_path: string, width: u32, height: u32, golden: string }

Command :: union {
	Cmd_Load_Sample,
	Cmd_Load_File,
	Cmd_Ingest_Buffer,
	Cmd_Save_BRP0,
	Cmd_Select_Face,
	Cmd_Select_Part,
	Cmd_Clear_Selection,
	Cmd_Detect_Tab_Slots,
	Cmd_Resize_Part_List,
	Cmd_Remove_Slot,
	Cmd_Effect,
	Cmd_Warp,
	Cmd_Slot_Mode,
	Cmd_Edit_Slots,
	Cmd_Select_All_Parts,
	Cmd_Draw,
	Cmd_Send_Flat,
	Cmd_Remove_Flat,
	Cmd_Select_Component,
	Cmd_Select_Flat,
	Cmd_Translate_Selected_Flats,
	Cmd_Rotate_Selected_Flats,
	Cmd_Add_Sheet,
	Cmd_Resize_Sheet,
	Cmd_Set_Sheet_Rank,
	Cmd_Add_Label,
	Cmd_Format_Text,
	Cmd_Open_Font_Menu,
	Cmd_Set_Label_Height,
	Cmd_Set_Label_Anchor,
	Cmd_Set_Flat_Parent,
	Cmd_Set_Flat_Transform, Cmd_Edit_Selected,
	Cmd_Duplicate_Selected_Flats,
	Cmd_Delete_Selected_Flats,
	Cmd_Align_Selected_Flats,
	Cmd_Pattern_Selected_Flats,
	Cmd_Box_Select,
	Cmd_Offset_Thickness,
	Cmd_Export_SVG,
	Cmd_Export_DXF,
	Cmd_Copy_SVG,
	Cmd_Reject_Changes, Cmd_Review_Branch, Cmd_Snap_Transform,
	Cmd_Set_Diff_Mode,
	Cmd_Select_Diff_Change,
	Cmd_Next_Diff_Change,
	Cmd_Prev_Diff_Change,
	Cmd_Sync_Updated_Flats,
	Cmd_Accept_Diff,
	Cmd_Reject_Update,
	Cmd_Target_Update,
	Cmd_Resolve_Diff_Accept,
	Cmd_Resolve_Diff_Keep_Old,
	Cmd_Resolve_Diff_Delete_Vector,
	Cmd_Resolve_Diff_Keep_Detached,
	Cmd_Resolve_Diff_Relink,
	Cmd_Resolve_Diff_Send_Flat,
	Cmd_Begin_Relink_Picker,
	Cmd_Cancel_Relink_Picker,
	Cmd_Split_Panel,
	Cmd_Close_Panel,
	Cmd_Resize_Split,
	Cmd_Select_Tab,
	Cmd_Move_Tab,
	Cmd_Dock_Tab_Split,
	Cmd_Close_Tab,
	Cmd_Focus_Panel,
	Cmd_Focus_Panel_Cycle,
	Cmd_Focus_Panel_Dir,
	Cmd_Toggle_Zoom_Panel,
	Cmd_Open_View,
	Cmd_Toggle_Tab_Bar_Side,
	Cmd_Toggle_Pane_Search,
	Cmd_Reset_Layout,
	Cmd_Switch_Studio,
	Cmd_Scroll_Mode,
	Cmd_Instr,
	Cmd_Instr_PDF,
	Cmd_Instr_PNG,
	Cmd_Set_Camera,
	Cmd_Orbit_Camera,
	Cmd_Pan_Camera,
	Cmd_Zoom_Camera,
	Cmd_Reset_Camera,
	Cmd_Frame_Selection,
	Cmd_End_Eagle,
	Cmd_Pan_Zoom_Vector,
	Cmd_Set_Font_Size,
	Cmd_Open_Palette,
	Cmd_Begin_KB_Insert,
	Cmd_Dismiss_Flat_Prompt,
	Cmd_Select_Node,
	Cmd_Toggle_Outliner_Section,
	Cmd_Toggle_Vector_Branch,
	Cmd_Preview_Spacing,
	Cmd_Cancel_Spacing,
	Cmd_Toggle_Spacing,
	Cmd_Collapse_All_Child_Nodes,
	Cmd_Toggle_Hide_Selected,
	Cmd_Row_Visibility,
	Cmd_Toggle_Markings,
	Cmd_Isolate_Selection,
	Cmd_Show_All,
	Cmd_Isolate_Laid,
	Cmd_Isolate_Unlaid,
	Cmd_Hierarchy_Select_Step,
	Cmd_Enter_Radius_Select,
	Cmd_Select_Radius,
	Cmd_Flip_Flat_Side,
	Cmd_Begin_Flat_Face_Select,
	Cmd_Stop_Flat_Face_Select,
	Cmd_Set_Flat_Face,
	Cmd_Undo,
	Cmd_Redo,
	Cmd_Save_Project,
	Cmd_New_Project,
	Cmd_Load_Project,
	Cmd_Create_Version,
	Cmd_Restore_Version,
	Cmd_Delete_Version,
	Cmd_Profiler,
	Cmd_Diag_Dump,
	Cmd_Render_PNG,
	Cmd_Commit_Transform,
}

Cmd_Commit_Transform :: struct {
	whole_move: bool,
	moved_items: []int,
	renumber: bool,
	art_only:   bool,
	pose:       [2]int,
}

// Explicit I1 active modal tag (single source of truth across 4-stage routing).
Active_Modal :: enum u8 {
	None,
	// Stage 1: Text & inline input owners
	Text_Instr_Note,
	Text_Offset_Edit,
	Text_Effect_Field,
	Text_Palette,
	Text_Pane_Search,
	Text_Font_Menu,
	Text_Inspector,
	// Stage 2: Exclusive modals & chords
	Modal_Instr_Edit,
	Modal_Flat_Prompt,
	Modal_KB_Insert,
	Modal_Slot,
	Modal_Effect_Pick,
	Modal_Relink,
	Modal_Drag_Tab,
	Modal_Transform,
	Modal_Align,
	Modal_Pattern,
	Modal_Visual_Chord,
	Modal_Draw_Chord,
	Modal_Auto_Select_Chord,
}

// Unified C3 preview state keeping the committed document immutable during drag/scrub.
Preview_Kind :: enum u8 {
	None,
	Move,
	Rotate,
	Spacing,
}

Preview_Delta :: struct {
	kind:        Preview_Kind,
	delta_mm:    Vec2_f64,
	angle_deg:   f64,
	pivot_mm:    Vec2_f64,
	scale:       f64,
	axis:        Vec_Axis_Lock,
	gpu_active:  bool,
}

app_preview_clear :: proc(app: ^App_State) {
	app.preview = {}
}

app_active_modal :: proc(app: ^App_State) -> Active_Modal {
	focused_node: ^Panel_Node = panel_is_leaf(app.panels, app.panels.focused) ? &app.panels.nodes[app.panels.focused] : nil
	if app.instr.edit.mode != .None { return .Modal_Instr_Edit }
	if app.studio == .Instructions && (app.instr.editing_note || app.instr.editing_color) { return .Text_Instr_Note }
	if app.offset_edit.active || app.offset_edit.scrubbing { return .Text_Offset_Edit }
	if app.fx.field != 0 { return .Text_Effect_Field }
	if app.slot_mode && app.palette.kind == .None { return .Modal_Slot }
	if app.palette.kind != .None { return .Text_Palette }
	if app.flat_prompt.active { return .Modal_Flat_Prompt }
	if app.kb_insert.active { return .Modal_KB_Insert }
	if outliner_editing(app) || focused_node != nil && focused_node.search_open { return .Text_Pane_Search }
	if app.font_menu_item != 0 && app.vector_space.selected_item == app.font_menu_item { return .Text_Font_Menu }
	if app.inspector_edit.field != .None { return .Text_Inspector }
	if app.fx.picking { return .Modal_Effect_Pick }
	if app.ui.drag_tab.active { return .Modal_Drag_Tab }
	if app.diff.relink_active && !app.diff.relink_pick_3d { return .Modal_Relink }
	if app.visual_mode { return .Modal_Visual_Chord }
	if app.draw_pending { return .Modal_Draw_Chord }
	if app.vec_transform_active { return .Modal_Transform }
	if app.vec_align.active { return .Modal_Align }
	if app.vec_pattern.active { return .Modal_Pattern }
	if app.auto_select_pending { return .Modal_Auto_Select_Chord }
	return .None
}

app_is_text_modal :: proc(m: Active_Modal) -> bool {
	return m >= .Text_Instr_Note && m <= .Text_Inspector
}

app_is_overlay_modal :: proc(app: ^App_State) -> bool {
	return app.font_menu_item != 0 || app.palette.kind != .None || app.ui.drag_tab.active || app.kb_insert.active || app.flat_prompt.active || (app.diff.relink_active && !app.diff.relink_pick_3d)
}

app_is_text_editing :: proc(app: ^App_State) -> bool {
	focused_node: ^Panel_Node = panel_is_leaf(app.panels, app.panels.focused) ? &app.panels.nodes[app.panels.focused] : nil
	return outliner_editing(app) || app.draw_pending || app.offset_edit.active || app.offset_edit.scrubbing || app.slot_mode || app.fx.field != 0 || app.fx.picking || (focused_node != nil && focused_node.search_open) || app.inspector_edit.field != .None
}

app_is_vec_modal :: proc(app: ^App_State) -> bool {
	return app.vec_transform_active || app.vec_align.active || app.vec_pattern.active || app.instr.edit.mode != .None
}

// --- Unified Reusable Palette & Log Types ---

Log_Entry :: struct {
	text: [160]u8,
	len:  int,
}

Palette_State :: struct {
	kind:         Palette_Kind,
	target_panel: u32,
	anchor:       Rect,
	input:        UI_Text_Input,
	sel_idx:      int,
}

Palette_Item :: struct {
	title: string,
	badge: string,
	cmd:   Command,
}

Inspector_Field :: enum u8 {
	None,
	Pos_X,
	Pos_Y,
	Rot_Deg,
	Sheet_W,
	Sheet_H,
	Sheet_ID,
	Label_Height,
	Label_Parent,
	Label_Text,
}

Inspector_Edit_State :: struct {
	text_rect: Rect,
	scrub_field: Inspector_Field,
	scrub_delta: f64,
	previewing: bool,
	field:   Inspector_Field,
	item_id: u32,
	input:   UI_Text_Input,
}

// --- Async Non-Blocking Model Load Job (SPMD Worker Pool) ---

Async_Load_Kind :: enum u8 {
	None,
	Artwork,
	Sample,
	File,
	Buffer,
	Snapshot,
	Project,
	Restore_Version,
}

Async_Load_State :: struct {
	artwork, operands: []Draw_Curve,
	operation: Path_Op,
	art_tag: u32,
	art_revision: u64,
	art_layer: Proj_Layer,
	branch_base:         ^Render_Snapshot,
	branch_target:       int,
	reject_source: ^Render_Snapshot,
	reject_tokens: []string,
	remember_path:       bool,
	kind:                Async_Load_Kind,
	in_flight:           bool,
	done:                bool,
	name_buf:            [260]u8,
	name_len:            int,
	input_buf:           []u8,
	prev_input_buf:      []u8,
	prev_name_buf:       [260]u8,
	prev_name_len:       int,
	generation:          u64,
	allocator:           mem.Allocator,
	result_snap:         ^Render_Snapshot,
	result_prev_snap:    ^Render_Snapshot,
	result_err:          BRP0_Load_Error,
	result_ok:           bool,
	tess_jd:             Tessellate_Job_Data,
	prev_tess_jd:        Tessellate_Job_Data,
	// Project / Restore_Version async outputs
	result_file_raw:     Project_View,
	result_vs:           Vector_Space_State,
	result_cache:        Vector_Cache,
	result_baseline:     []Packed_Flat_Item,
	owned_blobs:         [dynamic]BRep_Blob_Entry,
	retired_undo:        [dynamic]Undo_Entry,
	result_versions:     Version_Store,
	result_meta:         Version_Meta,
	result_layout:       PLYP_Layout,
	result_studios:      PLYP_Studios,
	result_diff:         Model_Diff,
	result_blobs:        [dynamic]PLYP2_Parsed_Blob,
	result_curr_blob_id: u32,
	result_prev_blob_id: u32,
	result_version_id:   u32,
	undo_target:         int, // one-based, zero denotes version checkout
	undo_generation:     u64,
	has_result_vs:       bool,
	has_result_versions: bool,
}

Export_Job :: struct {
	print: Instr_Print,
	in_flight, done, selection_only, clipboard: bool,
	markup: string,
	path: string,
	face_id: u32,
	svg, ok: bool,
	snap: ^Render_Snapshot,
	vs: Vector_Space_State,
}

Async_Save_State :: struct {
	remember_path:    bool,
	owns_pools:       bool,
	in_flight:        bool,
	done:             bool,
	path_buf:         [260]u8,
	path_len:         int,
	saved_gen:        u64,
	saved_version_id: u32,
	parent_version_id: u32,
	result_ok:        bool,
	err_msg_buf:      [128]u8,
	err_msg_len:      int,
	str_pool:         String_Pool,
	proj_pool:        Proj_Pool,
	versions:         Version_Store,
	items:            []Packed_Flat_Item,
	blobs:            [dynamic]PLYP2_Blob_Input,
	source:           Project_View,
	ser_input:        PLYP2_Serialize_Input,
}

MAX_UNDO_ENTRIES :: 128

File_Dialog_Proc :: #type proc(ctx: rawptr, default_path: string, allocator: mem.Allocator) -> (path: string, ok: bool)

BRep_Blob_Entry :: struct {
	mapped: bool,
	id:    u32,
	hash:  u64,
	label: string,
	bytes: []u8,
}

Undo_Delta_Slot :: struct {
	slot:   int,
	before: Packed_Flat_Item,
	after:  Packed_Flat_Item,
}

Undo_Entry :: struct {
	gen:               u64,
	meta:              Version_Meta,
	curr_blob_id:      u32,
	prev_blob_id:      u32,
	active_version_id: u32,
	patch:             bool,
	item_count:        int,
	first:             int,
	split, gap:        int,
	art:               Art_History,
	slots:             []int,             // Noncontiguous node edits, indexed like items.
	items:             []Packed_Flat_Item,
	deltas:            []Undo_Delta_Slot, // O(K) bidirectional deltas for hot pose/property edits.
}

undo_entry_destroy :: proc(entry: ^Undo_Entry, allocator: mem.Allocator) {
	delete(entry.art.edges,allocator)
	delete(entry.art.moves)
	delete(entry.art.controls)
	entry.art = {}
	if len(entry.items) > 0 { delete(entry.items, allocator) }
	if len(entry.slots) > 0 { delete(entry.slots, allocator) }
	if len(entry.deltas) > 0 { delete(entry.deltas, allocator) }
	entry.items = nil
	entry.slots = nil
	entry.deltas = nil
}

Flat_Prompt_State :: struct {
	active:        bool,
	valid_count:   int,
	invalid_count: int,
	marked_bodies: []bool,
}

MAX_HIER_SEL_STACK :: 16

Hier_Sel_Step :: struct {
	selected: []bool,
	node_idx: u32,
}

Vec_Hier_Sel_Step :: struct {
	first: int,
	primary: u32,
	cur_parent_id: u32,
}

W_Select_State :: struct {
	active:            bool,
	in_vector:         bool,
	radius_mode:       bool,
	base_selected:     []bool,
	cur_node:          u32,
	stack:             [MAX_HIER_SEL_STACK]Hier_Sel_Step,
	stack_len:         int,
	origin_mm:         Vec3_f64,
	radius_mm:         f64,
	vec_cur_parent_id: u32,
	vec_origin_mm:     Vec2_f64,
	vec_base_kinds:    [5]bool,
}

// --- Application State ---

App_State :: struct {
	scroll_mode: Scroll_Mode,
	warp_job: ^Warp_Job,
	warp_cache: Warp_Cache,
	allocator:            mem.Allocator,
	headless:             bool,
	out_dir:              string,

	pool:                 Compute_Pool,
	io:                   IO_Worker,
	server:               Ingest_Server,
	ui:                   UI_State,
	renderer:             D3D11_Renderer,
	studio:               Studio_Kind,
	studio_panels:        ^[Studio_Kind]Panel_Tree,
	instr: Instr_State,
	panels:               ^Panel_Tree,
	draw_pending: bool,
	offset_edit: struct {
		active, scrubbing: bool,
		original: f64,
		input: UI_Text_Input,
		rect: Rect,
		anchor: Vec2_f64,
		has_anchor: bool,
	},
	vector_space:         Vector_Space_State,
	k3:                   K3_Frame_List,

	snapshot:             ^Render_Snapshot,
	tab_slots:            Joint_Results,
	joint_job:            Joint_Job,
	prev_snapshot:        ^Render_Snapshot,
	pending_update:       ^Render_Snapshot,
	diff:                 Model_Diff,
	async_load:           Async_Load_State,
	async_save:           Async_Save_State,
	flat_job:             Send_Flat_Job_Data,
	draw: Draw_State,
	trim: Trim_Stroke,
	export_job:           Export_Job,
	next_gen:             u64,
	last_file_path:       [260]u8,
	last_file_len:        int,

	// RAM-backed Undo/Redo history, Version_Store, and deduplicated B-rep blobs
	project_view:         Project_View,
	brep_blobs:           [dynamic]BRep_Blob_Entry,
	next_blob_id:         u32,
	curr_blob_id:         u32,
	prev_blob_id:         u32,
	versions:             Version_Store,
	undo_stack:           [dynamic]Undo_Entry,
	undo_cursor:          int,
	undo_synced:          bool,
	undo_revision:        u64,
	next_undo_gen:        u64,
	saved_entry_gen:      u64,
	restoring_undo:       bool,
	pending_undo_deltas:  [dynamic]Undo_Delta_Slot,
	preview:              Preview_Delta,

	// Saved .plyp project state & Win32 dialog hooks
	project_path:         [260]u8,
	project_path_len:     int,
	dialog_ctx:           rawptr,
	save_dialog_fn:       File_Dialog_Proc,
	open_dialog_fn:       File_Dialog_Proc,

	// Design Space orthographic camera & selection (single by default, Ctrl for persistent multi-selection)
	camera:               Orbit_Camera,
	eagle: struct {
		active, arrange: bool,
		camera: Orbit_Camera,
		pan: Vec2_f64,
		zoom: f32,
	},
	body_state:           []bool,
	selected_parts:       []bool,
	hidden_parts:         []bool,
	visual_mode:          bool,
	hide_markings:        bool,
	scores:               Score_Job,
	auto_select_pending: bool,
	w_select:             W_Select_State,
	selected_face:        u32,
	hovered_face:           u32,
	bom_hover:              u32, // component index + 1, zero when idle
	parts_list:             Parts_List,
	hovered_body:           u32,
	flat_prompt:                 Flat_Prompt_State,
	flat_face_select_active:     bool,
	flat_face_from_design:       bool,
	last_part_in_design:         bool,
	flat_face_select_dirty:      bool,
	flat_face_select_undo_cursor: int,
	outliner: Outliner_State,
	outliner_collapsed: [dynamic]bool,
	outliner_vec_collapsed: map[u32]bool,
	hierarchy_steps: [dynamic]Vec_Hier_Sel_Step,
	hierarchy_ids: [dynamic]u32,
	outliner_design_collapsed: bool,
	outliner_vector_collapsed: bool,
	diff_panel_auto_opened: bool,

	// Unified reusable palette (Command Palette, Add Tab Palette, etc.) & keyboard pane insertion
	palette:              Palette_State,
	kb_insert:            KB_Insert_State,

	command_count:        u64,
	profiler:             Session_Profiler,
	last_frame_ms:        f64,
	vector_vertices:      [dynamic]Vector_2D_Vertex,
	release_workspace:    bool,
	vector_cache:         Vector_Cache,
	selection:            Arrange_Selection,
	last_status:          [256]u8,
	last_status_len:      int,
	notice:               enum {Hidden, New, Visible},
	headless_clipboard:   string,
	last_export:          [256]u8,
	last_export_len:      int,
	log_entries:          [MAX_LOG_ENTRIES]Log_Entry,
	log_count:            int,

	cmd_queue:            [dynamic]Command,
	needs_redraw:         bool,

	// Transient pointer & Blender 'G' transform state (Move + Alt Rotate sub-mode)
	design_orbiting:         bool,
	design_panning:          bool,
	design_lmb_down:         bool,
	design_lmb_pos:          Vec2,
	vec_panning:             bool,
	vec_lmb_down:            bool,
	vec_lmb_pos:             Vec2,
	vec_transform_active:         bool,
	vec_mode_key: u32,
	vec_mode_timer: Timer,
	vec_snap: Vector_Snap,
	vec_original_mode: Vec_Transform_Mode,
	vec_transform_mode:           Vec_Transform_Mode,
	vec_axis_lock:           Vec_Axis_Lock,
	vec_transform_ephemeral: bool,
	vec_transform_start_mm:  Vec2_f64,
	vec_grab_mm:             Vec2_f64,
	vec_spacing_start_dist:  f64,
	scaling_text:            bool,
	spacing_equal, spacing_group: bool,
	spacing_axis: Vec_Axis_Lock,
	spacing_groups: int,
	vec_rot_pivot_mm:        Vec2_f64,
	vec_edit_base:           Cmd_Draw,
	vec_edit_slots:          [dynamic]int,
	vec_edit_revision:       u64,
	vec_rot_prev_angle:      f64,
	vec_rot_accum_rad:       f64,
	vec_rot_angle_init:      bool,
	vec_align:               Vec_Align_State,
	vec_rot_align:           Vec_Rot_Align_State,
	vec_pattern:             Vec_Pattern_State,
	inspector_edit:          Inspector_Edit_State,
	list_heights_em:         map[u64]f32,
	hovered_slot:            Slot_Ref,
	fx:                      Effect_Editor,
	slot_mode:               bool,
	show_all_joints:         bool,
	tab_mode:                bool,
	notch_mode:              bool,
	slot_targets:            [dynamic]Slot_Target,
	font_menu_item:          u32,
	font_catalog:            Font_Catalog,
}

Vec_Transform_Mode :: enum u8 {
	Move,
	Rotate,
	Spacing,
}

Vec_Axis_Lock :: enum u8 {
	None,
	X,
	Y,
}

Vec_Rot_Align_State :: struct {
	active:       bool,
	resume_gpu:   bool,
	has_edge:     bool,
	orig_p0_mm:   Vec2_f64,
	orig_p1_mm:   Vec2_f64,
	edge_p0_mm:   Vec2_f64,
	edge_p1_mm:   Vec2_f64,
	target_horiz: bool,
	delta_deg:    f64,
}

Vec_Align_State :: struct {
	active:              bool,
	suppressed_until_up: bool,
	center_mode:         bool,
	mode:                Align_Mode,
	start_px:            Vec2,
	start_mm:            Vec2_f64,
	ref_bbox_mm:         BBox2_f64,
	has_ref_bbox:        bool,
	moved_any:           bool,
}

Vec_Pattern_State :: struct {
	active:          bool,
	rectangular:     bool,       // false = Stage 1 (1D Linear), true = Stage 2 (2D Rect)
	active_axis:     u8,         // 0 = Axis 1, 1 = Axis 2
	distribute_mode: bool,       // false = Step (pitch/gap), true = Distribute (total span)
	axis_start_mm:   Vec2_f64,
	base_bbox_mm:    BBox2_f64,
	base_center_mm:  Vec2_f64,
	count_1:         int,
	step_1_mm:       Vec2_f64,
	dir_1:           Vec2_f64,
	dir_1_locked:    bool,
	count_2:         int,
	step_2_mm:       Vec2_f64,
	alternate_flip: bool,
	dir_2:           Vec2_f64,
	dir_2_locked:    bool,
	gap_1_mm:        f64,
	gap_2_mm:        f64,
	has_typed_1:     bool,
	typed_val_1_mm:  f64,
	has_typed_2:     bool,
	typed_val_2_mm:  f64,
	num_buf:         [96]u8,
	num_original:    f64,
	num_len:         int,
	num_is_count:    bool,
}

app_push_log :: proc(app: ^App_State, msg: string) {
	if app.log_count >= MAX_LOG_ENTRIES {
		for i in 1 ..< MAX_LOG_ENTRIES { app.log_entries[i - 1] = app.log_entries[i] }
		app.log_count = MAX_LOG_ENTRIES - 1
	}
	e := &app.log_entries[app.log_count]
	n := min(len(msg), len(e.text))
	if n > 0 { mem.copy(&e.text[0], raw_data(msg), n) }
	e.len = n
	app.log_count += 1
	diag_record_status(msg)
}

app_set_status :: proc(app: ^App_State, format: string, args: ..any) {
	if app.inspector_edit.previewing { return }
	s := fmt.tprintf(format, ..args)
	n := min(len(s), len(app.last_status))
	if n > 0 { mem.copy(&app.last_status[0], raw_data(s), n) }
	app.last_status_len = n
	app.notice = .New
	app_push_log(app, s)
}

app_get_status :: proc(app: ^App_State) -> string { return string(app.last_status[:app.last_status_len]) }

app_set_last_export :: proc(app: ^App_State, path: string) {
	n := min(len(path), len(app.last_export))
	if n > 0 { mem.copy(&app.last_export[0], raw_data(path), n) }
	app.last_export_len = n
}

app_get_last_export :: proc(app: ^App_State) -> string { return string(app.last_export[:app.last_export_len]) }

app_set_last_file :: proc(app: ^App_State, path: string) {
	n := min(len(path), len(app.last_file_path))
	if n > 0 { mem.copy(&app.last_file_path[0], raw_data(path), n) }
	app.last_file_len = n
}

// One allocation per model. Rows 0..2 hold selection, visibility and prompt marks.
app_resize_body_state :: proc(app: ^App_State, snap: ^Render_Snapshot) {
	app.show_all_joints = false
	n := snap == nil ? 0 : len(snap.model.bodies)
	if n == len(app.selected_parts) { return }
	if app.body_state != nil { delete(app.body_state, app.allocator) }
	app.body_state = nil
	if n > 0 { app.body_state = make([]bool, n * (4 + MAX_HIER_SEL_STACK), app.allocator) }
	app.selected_parts = app.body_state[:n]
	app.hidden_parts = app.body_state[n:2*n]
	app.w_select = {}
	app.flat_prompt = {}
}

app_save_selection_row :: proc(app: ^App_State, row: int) -> []bool {
	n := len(app.selected_parts)
	dst := app.body_state[row*n:(row+1)*n]
	copy(dst, app.selected_parts)
	return dst
}

app_get_snapshot :: proc(app: ^App_State) -> ^Render_Snapshot {
	return intrinsics.atomic_load_explicit(&app.snapshot, .Acquire)
}

app_is_body_laid :: proc(app: ^App_State, body_id: u32) -> bool {
	snap := app_get_snapshot(app)
	if snap != nil && int(body_id) < len(snap.model.bodies) {
		if brep_body_is_flat_only(&snap.model, body_id) {
			return false
		}
		b := snap.model.bodies[body_id]
		if b.component_idx != max(u32) && int(b.component_idx) < len(snap.model.components) {
			tok := brep_component_token(&snap.model, int(b.component_idx))
			if vector_space_has_active_part_for_component(&app.vector_space, tok, b.component_idx) {
				return true
			}
		}
	}
	return vector_space_has_active_part_for_body(&app.vector_space, body_id)
}

app_is_body_diff_forced_visible :: proc(app: ^App_State, body_id: u32) -> bool {
	if !app.diff.active { return false }
	snap := app_get_snapshot(app)
	if snap == nil || int(body_id) >= len(snap.model.bodies) { return false }
	comp_idx := snap.model.bodies[body_id].component_idx

	if app.diff.relink_active && (comp_idx == app.diff.relink_hover_comp || body_id == app.diff.relink_hover_body) {
		return true
	}
	for ch, ci in app.diff.changes {
		matches := (ch.curr_body_id == body_id) ||
		           (comp_idx != max(u32) && ch.curr_comp_idx == comp_idx)
		if !matches { continue }
		if ci == app.diff.active_change { return true }
		if ch.resolution == .Pending && (ch.conflict == .Geometry_Changed || ch.conflict == .Became_Non_Flat || ch.conflict == .Qty_Changed || ch.conflict == .Added_Part) {
			return true
		}
	}
	return false
}

app_is_body_hidden_in_design :: proc(app: ^App_State, body_id: u32) -> bool {
	snap := app_get_snapshot(app)
	if snap != nil && int(body_id) < len(snap.model.bodies) {
		if brep_body_is_flat_only(&snap.model, body_id) {
			return true
		}
	}
	if app.diff.active && app.diff.mode == .Changes_Only && int(body_id) < len(app.diff.curr_body_diff) {
		if app.diff.curr_body_diff[body_id] == .Unchanged {
			return true
		}
	}
	// Always keep active or unresolved conflict bodies visible in 3D so changes are visible in both spaces
	if app_is_body_diff_forced_visible(app, body_id) {
		return false
	}
	if int(body_id) < len(app.selected_parts) {
		return app.hidden_parts[body_id]
	}
	return false
}

app_collapse_all_outliner_nodes :: proc(app: ^App_State, root_node: u32 = max(u32)) {
	app.outliner.valid,app.outliner.selection_valid = false,false
	snap := app_get_snapshot(app)
	if snap == nil { clear(&app.outliner_collapsed); return }
	nodes := snap.model.nodes
	limit := len(nodes)
	if app.outliner_collapsed.allocator.procedure == nil { app.outliner_collapsed = make([dynamic]bool,app.allocator) }
	resize(&app.outliner_collapsed,limit)
	if root_node == max(u32) {
		for ni in 0 ..< limit {
			app.outliner_collapsed[ni] = (nodes[ni].flags & BRP0_NODE_FLAG_LEAF) == 0
		}
		return
	}
	for ni in 0 ..< limit {
		if (nodes[ni].flags & BRP0_NODE_FLAG_LEAF) != 0 { continue }
		in_sub := (u32(ni) == root_node)
		if !in_sub {
			cur := nodes[ni].parent_node
			for cur != max(u32) && int(cur) < len(nodes) {
				if cur == root_node {
					in_sub = true
					break
				}
				cur = nodes[cur].parent_node
			}
		}
		if in_sub {
			app.outliner_collapsed[ni] = true
		}
	}
}

app_sync_hidden_to_laid :: proc(app: ^App_State) {
	snap := app_get_snapshot(app)
	for i in 0 ..< len(app.selected_parts) {
		app.hidden_parts[i] = false
	}
	if snap == nil { return }
	limit := len(snap.model.bodies)
	for bi in 0 ..< limit {
		app.hidden_parts[bi] = app_is_body_laid(app, u32(bi))
	}
}

app_unhide_unlaid_bodies :: proc(app: ^App_State) {
	snap := app_get_snapshot(app)
	if snap == nil { return }
	limit := len(snap.model.bodies)
	// After deletion, resolve all hidden bodies against one scan of survivors.
	hidden := false
	for h in app.hidden_parts[:limit] {
		if h { hidden = true; break }
	}
	if !hidden { return }
	bodies := make([]bool, limit, context.temp_allocator)
	components := make([]bool, len(snap.model.components), context.temp_allocator)
	tokens := make(map[string]bool, context.temp_allocator)
	for &it in app.vector_space.items {
		if it.kind != .Part || it.detached || it.diff_kind == .Removed { continue }
		if int(it.source_body_id) < limit { bodies[it.source_body_id] = true }
		if int(it.source_comp_idx) < len(components) { components[it.source_comp_idx] = true }
		if tok := flat_item_token(&app.vector_space, &it); len(tok) > 0 { tokens[tok] = true }
	}
	for &body, bi in snap.model.bodies {
		if !app.hidden_parts[bi] { continue }
		laid := bodies[bi]
		if ci := int(body.component_idx); !laid && ci < len(components) {
			tok := brep_component_token(&snap.model, ci)
			laid = len(tok) > 0 ? tokens[tok] : components[ci]
		}
		app.hidden_parts[bi] = laid && !brep_body_is_flat_only(&snap.model, u32(bi))
	}
}

app_update_selected_face_from_parts :: proc(app: ^App_State) {
	app.selected_face = max(u32)
	snap := app_get_snapshot(app)
	if snap == nil { return }
	limit := len(snap.model.bodies)
	for bi in 0 ..< limit {
		if app.selected_parts[bi] && !app_is_body_hidden_in_design(app, u32(bi)) {
			if fid, ok_f := brep_best_planar_face_for_body(&snap.model, u32(bi)); ok_f {
				app.selected_face = fid
				return
			}
		}
	}
}

app_collect_node_subtree_bodies :: proc(
	app: ^App_State,
	model: ^BRP0_Model,
	node_idx: u32,
	skip_hidden: bool,
	out: ^[dynamic]u32,
) {
	for ni in 0 ..< len(model.nodes) {
		in_subtree := (u32(ni) == node_idx)
		if !in_subtree {
			cur := model.nodes[ni].parent_node
			for cur != max(u32) && int(cur) < len(model.nodes) {
				if cur == node_idx {
					in_subtree = true
					break
				}
				cur = model.nodes[cur].parent_node
			}
		}
		if !in_subtree { continue }
		nd := model.nodes[ni]
		if (nd.flags & BRP0_NODE_FLAG_LEAF) != 0 && nd.display_body_id != max(u32) && int(nd.display_body_id) < len(app.selected_parts) {
			if !skip_hidden || !app_is_body_hidden_in_design(app, nd.display_body_id) {
				append(out, nd.display_body_id)
			}
		}
	}
}

app_node_covers_selected_bodies :: proc(model: ^BRP0_Model, node_idx: u32, selected: []bool) -> bool {
	limit := len(model.bodies)
	for bi in 0 ..< limit {
		if !selected[bi] { continue }
		covered := false
		for nd in model.nodes {
			if (nd.flags & BRP0_NODE_FLAG_LEAF) == 0 || nd.display_body_id != u32(bi) { continue }
			cur := nd.parent_node
			hit := false
			for cur != max(u32) && int(cur) < len(model.nodes) {
				if cur == node_idx {
					hit = true
					break
				}
				cur = model.nodes[cur].parent_node
			}
			if hit {
				covered = true
				break
			}
		}
		if !covered { return false }
	}
	return true
}

app_w_select_begin :: proc(app: ^App_State) {
	app.w_select = W_Select_State{
		active        = true,
		base_selected = app_save_selection_row(app, 3),
		cur_node      = max(u32),
		radius_mm     = 50.0,
	}
	snap := app_get_snapshot(app)
	if snap == nil { return }
	model := &snap.model
	limit := len(model.bodies)

	has_b := false
	bmin, bmax: Vec3_f64
	for bi in 0 ..< limit {
		if !app.selected_parts[bi] { continue }
		b := model.bodies[bi]
		if !has_b {
			bmin = b.bbox_min
			bmax = b.bbox_max
			has_b = true
		} else {
			for k in 0 ..< 3 {
				bmin[k] = min(bmin[k], b.bbox_min[k])
				bmax[k] = max(bmax[k], b.bbox_max[k])
			}
		}
	}
	if has_b {
		app.w_select.origin_mm = (bmin + bmax) * 0.5
		d := bmax - bmin
		diag := math.sqrt(d.x * d.x + d.y * d.y + d.z * d.z)
		app.w_select.radius_mm = max(f64(10.0), diag * 0.5)
	}

	if len(model.nodes) > 0 {
		sel_cnt := 0
		first_leaf := max(u32)
		for nd, ni in model.nodes {
			if (nd.flags & BRP0_NODE_FLAG_LEAF) != 0 && nd.display_body_id != max(u32) && int(nd.display_body_id) < len(app.selected_parts) {
				if app.selected_parts[nd.display_body_id] {
					if sel_cnt == 0 { first_leaf = u32(ni) }
					sel_cnt += 1
				}
			}
		}
		if sel_cnt == 1 {
			app.w_select.cur_node = first_leaf
		} else if sel_cnt > 1 && first_leaf != max(u32) {
			cur := model.nodes[first_leaf].parent_node
			for cur != max(u32) && int(cur) < len(model.nodes) {
				if app_node_covers_selected_bodies(model, cur, app.selected_parts) {
					app.w_select.cur_node = cur
					break
				}
				cur = model.nodes[cur].parent_node
			}
		}
	}
}

app_w_select_begin_vector :: proc(app: ^App_State) {
	if app.hierarchy_ids.allocator.procedure == nil {
		app.hierarchy_ids = make([dynamic]u32,app.allocator)
		app.hierarchy_steps = make([dynamic]Vec_Hier_Sel_Step,app.allocator)
	}
	clear(&app.hierarchy_ids)
	clear(&app.hierarchy_steps)
	app.w_select = W_Select_State{
		active            = true,
		in_vector         = true,
		cur_node          = max(u32),
		radius_mm         = 50.0,
		vec_cur_parent_id = FLAT_ITEM_NONE,
	}
	vs := &app.vector_space
	b: BBox2_f64
	init := false
	sel_cnt := 0
	first_sel_id := FLAT_ITEM_NONE
	common_parent := FLAT_ITEM_NONE
	common_init := false

	for &it in vs.items {
		if !it.selected { continue }
		sel_cnt += 1
		if first_sel_id == FLAT_ITEM_NONE { first_sel_id = it.id }
		if it.kind == .Group {
			app.w_select.vec_base_kinds[int(Flat_Item_Kind.Part)] = true
		} else {
			app.w_select.vec_base_kinds[int(it.kind)] = true
		}
		if fb, has_fb := flat_item_world_bbox_mm(vs, &it); has_fb {
			bbox2_expand_point(&b, fb.min, &init)
			bbox2_expand_point(&b, fb.max, &init)
		}
		if !common_init {
			common_parent = it.parent_id
			common_init = true
		} else if it.parent_id != common_parent {
			common_parent = FLAT_ITEM_NONE
		}
	}
	if init {
		app.w_select.vec_origin_mm = (b.min + b.max) * 0.5
		d := b.max - b.min
		app.w_select.radius_mm = max(f64(10.0), math.hypot(d.x, d.y) * 0.5)
	}
	if sel_cnt == 1 {
		app.w_select.vec_cur_parent_id = first_sel_id
	} else if common_parent != FLAT_ITEM_NONE {
		app.w_select.vec_cur_parent_id = common_parent
	}
}

app_apply_vector_radius_selection :: proc(app: ^App_State, origin_mm: Vec2_f64, radius_mm: f64) -> int {
	app.undo_synced = false
	app.selection.valid = false
	app.vector_cache.links_valid = false
	vs := &app.vector_space
	any_kind := false
	for k in 0 ..< len(app.w_select.vec_base_kinds) {
		if app.w_select.vec_base_kinds[k] { any_kind = true; break }
	}
	r2 := radius_mm * radius_mm
	vs.selected_item = FLAT_ITEM_NONE
	sel_cnt := 0
	for &it in vs.items {
		it.selected = false
		if it.kind == .Group { continue }
		if any_kind ? !app.w_select.vec_base_kinds[int(it.kind)] : (it.kind != .Part) {
			continue
		}
		fb, has_fb := flat_item_world_bbox_mm(vs, &it)
		if !has_fb { continue }
		dx := max(f64(0), max(fb.min.x - origin_mm.x, origin_mm.x - fb.max.x))
		dy := max(f64(0), max(fb.min.y - origin_mm.y, origin_mm.y - fb.max.y))
		if dx * dx + dy * dy <= r2 {
			it.selected = true
			if vs.selected_item == FLAT_ITEM_NONE { vs.selected_item = it.id }
			sel_cnt += 1
		}
	}
	return sel_cnt
}

app_apply_radius_selection :: proc(app: ^App_State, origin_mm: Vec3_f64, radius_mm: f64) -> int {
	snap := app_get_snapshot(app)
	if snap == nil { return 0 }
	r2 := radius_mm * radius_mm
	limit := len(snap.model.bodies)
	for bi in 0 ..< limit {
		if app_is_body_hidden_in_design(app, u32(bi)) {
			app.selected_parts[bi] = false
			continue
		}
		b := snap.model.bodies[bi]
		d2: f64 = 0
		for k in 0 ..< 3 {
			v := origin_mm[k]
			if v < b.bbox_min[k] {
				diff := b.bbox_min[k] - v
				d2 += diff * diff
			} else if v > b.bbox_max[k] {
				diff := v - b.bbox_max[k]
				d2 += diff * diff
			}
		}
		app.selected_parts[bi] = (d2 <= r2)
	}
	app_update_selected_face_from_parts(app)
	return app_selected_part_count(app)
}

app_fill_selected_flat_targets :: proc(app: ^App_State, model: ^BRP0_Model, sel_bodies: []bool) {
	if app.flat_face_select_active && app.flat_face_from_design {
		copy(sel_bodies,app.selected_parts)
		return
	}
	seen_comp := make([]bool, len(model.components), context.temp_allocator)
	for &it in app.vector_space.items {
		if it.kind != .Part || !it.selected { continue }
		tok := flat_item_token(&app.vector_space, &it)
		ci := -1
		if len(tok) > 0 {
			ci = brep_find_component_by_token(model, tok)
		}
		if ci < 0 && it.source_comp_idx != max(u32) && int(it.source_comp_idx) < len(model.components) {
			ci = int(it.source_comp_idx)
		}
		if ci >= 0 && ci < len(model.components) {
			if seen_comp[ci] { continue }
			seen_comp[ci] = true
			if it.source_body_id != max(u32) && int(it.source_body_id) < len(sel_bodies) &&
			   !brep_body_is_flat_only(model, it.source_body_id) && model.bodies[it.source_body_id].component_idx == u32(ci) {
				sel_bodies[it.source_body_id] = true
			} else {
				for bi in 0 ..< len(sel_bodies) {
					if !brep_body_is_flat_only(model, u32(bi)) && model.bodies[bi].component_idx == u32(ci) {
						sel_bodies[bi] = true
						break
					}
				}
			}
		} else if it.source_body_id != max(u32) && int(it.source_body_id) < len(sel_bodies) && !brep_body_is_flat_only(model, it.source_body_id) {
			sel_bodies[it.source_body_id] = true
		}
	}
}

app_selected_part_count :: proc(app: ^App_State) -> int {
	snap := app_get_snapshot(app)
	if snap == nil { return 0 }
	cnt := 0
	limit := len(snap.model.bodies)
	for i in 0 ..< limit {
		if app.selected_parts[i] { cnt += 1 }
	}
	return cnt
}

app_clear_part_selection :: proc(app: ^App_State) {
	for i in 0 ..< len(app.selected_parts) { app.selected_parts[i] = false }
	app.selected_face = max(u32)
}

app_is_same_design_update :: proc(old_snap, new_snap: ^Render_Snapshot) -> bool {
	if old_snap == nil || new_snap == nil { return false }
	a := old_snap.source_label
	b := new_snap.source_label
	if a == b { return true }
	if (a == "cabinet_v1" && b == "cabinet_v2") || (a == "cabinet_v2" && b == "cabinet_v1") { return true }
	if (a == "fusion_v1" && b == "fusion_v2") || (a == "fusion_v2" && b == "fusion_v1") { return true }
	// Recognize Fusion/BRP0 revisions sharing at least one persistent Component.entityToken
	if len(old_snap.model.components) > 0 && len(new_snap.model.components) > 0 {
		for ci in 0 ..< len(new_snap.model.components) {
			tok := brep_component_token(&new_snap.model, ci)
			if len(tok) > 0 && brep_find_component_by_token(&old_snap.model, tok) >= 0 {
				return true
			}
		}
	}
	return false
}

app_publish_snapshot :: proc(
	app: ^App_State,
	new_snap: ^Render_Snapshot,
	keep_prev_for_diff: bool = true,
	record_pre_update_version: bool = false,
) {
	if record_pre_update_version && keep_prev_for_diff && new_snap != nil && app_get_snapshot(app) != nil {
		lbl := fmt.tprintf("Before update: %s", new_snap.source_label)
		_ = app_create_version_entry(app, .Pre_Fusion_Update, lbl)
	}
	app.flat_prompt = Flat_Prompt_State{}
	app.fx = {}
	app.flat_face_select_active = false
	app.flat_face_select_dirty = false
	app.visual_mode = false
	app.auto_select_pending = false
	app.draw_pending = false
	app.offset_edit = {}
	app.w_select = W_Select_State{}
	if !keep_prev_for_diff || new_snap == nil { instr_clear(&app.instr) }
	old := intrinsics.atomic_exchange_explicit(&app.snapshot, new_snap, .Acq_Rel)
	app_resize_body_state(app, new_snap)
	if new_snap == nil {
		app.curr_blob_id = 0
		app.prev_blob_id = 0
		for i in 0 ..< len(app.selected_parts) { app.hidden_parts[i] = false }
		app_collapse_all_outliner_nodes(app)
		if old != nil { snapshot_destroy(old, app.allocator) }
		if app.prev_snapshot != nil { snapshot_destroy(app.prev_snapshot, app.allocator); app.prev_snapshot = nil }
		diff_destroy(&app.diff)
		return
	}
	app_collapse_all_outliner_nodes(app)
	new_blob_id := app_register_brep_blob(app, new_snap.model.raw, new_snap.source_label)
	if keep_prev_for_diff && old != nil {
		app.prev_blob_id = app.curr_blob_id
		app.curr_blob_id = new_blob_id
		if app.prev_snapshot != nil { snapshot_destroy(app.prev_snapshot, app.allocator) }
		app.prev_snapshot = old
		diff_destroy(&app.diff)
		app.diff = diff_compute(app.prev_snapshot, new_snap, &app.vector_space, app.allocator)
		effect_restore_sources(&app.vector_space)
		vector_space_apply_model_diff(&app.vector_space, new_snap, &app.diff)
		_ = effect_refresh(app)
		app_sync_hidden_to_laid(app)
		if app.diff.active && app.diff.active_change >= 0 && app.diff.active_change < len(app.diff.changes) {
			app_focus_diff_change(app, app.diff.active_change)
		}
		if app.diff.active && len(app.diff.changes) > 0 {
			app_open_and_focus_diff_solver(app)
		}
	} else {
		app.prev_blob_id = 0
		app.curr_blob_id = new_blob_id
		for i in 0 ..< len(app.selected_parts) { app.hidden_parts[i] = false }
		if old != nil { snapshot_destroy(old, app.allocator) }
		if app.prev_snapshot != nil { snapshot_destroy(app.prev_snapshot, app.allocator); app.prev_snapshot = nil }
		diff_destroy(&app.diff)
		// Undo can still reference projections and names from the prior document.
		vector_space_clear(&app.vector_space, len(app.undo_stack) > 0)
		version_store_clear(&app.versions)
		app_close_auto_diff_solver(app)
	}
}

app_open_and_focus_diff_solver :: proc(app: ^App_State) {
	if pid, ti, ok := panel_find_view(app.panels, .Diff_Inspector); ok {
		if pid != PANEL_NULL && int(pid) < PANEL_POOL_MAX {
			app.panels.nodes[pid].selected_tab = ti
			app.panels.focused = pid
		}
		return
	}
	target := PANEL_NULL
	if ipid, _, ok_i := panel_find_view(app.panels, .Inspector); ok_i {
		target = ipid
	} else if panel_is_leaf(app.panels, app.panels.focused) {
		target = app.panels.focused
	} else {
		target = panel_first_leaf(app.panels, app.panels.root)
	}
	if target != PANEL_NULL {
		tab := Panel_Tab{view_id = panel_next_view_id(app.panels), kind = .Diff_Inspector}
		if panel_add_tab(app.panels, target, tab, true) {
			app.panels.focused = target
			app.diff_panel_auto_opened = true
		}
	}
}

app_close_auto_diff_solver :: proc(app: ^App_State) {
	if !app.diff_panel_auto_opened { return }
	defer app.diff_panel_auto_opened = false
	pid, ti, ok := panel_find_view(app.panels, .Diff_Inspector)
	if !ok || !panel_is_leaf(app.panels, pid) { return }
	n := &app.panels.nodes[pid]
	if n.tab_count > 1 {
		_ = panel_close_tab(app.panels, pid, ti)
		if ipid, iti, ok_i := panel_find_view(app.panels, .Inspector); ok_i && ipid == pid {
			app.panels.nodes[pid].selected_tab = iti
		}
	}
}

app_is_model_load_command :: proc(cmd: Command) -> bool {
	#partial switch _ in cmd {
	case Cmd_Load_Sample, Cmd_Load_File, Cmd_Ingest_Buffer:
		return true
	}
	return false
}

app_command_should_record_undo :: proc(app: ^App_State, cmd: Command) -> bool {
	switch c in cmd {
	case Cmd_Load_Sample, Cmd_Load_File:
		return app.headless
	case Cmd_Ingest_Buffer:
		return app.headless && app.pending_update == nil
	case Cmd_Review_Branch, Cmd_Snap_Transform, Cmd_Accept_Diff, Cmd_Sync_Updated_Flats, Cmd_Offset_Thickness,
	     Cmd_Resolve_Diff_Accept, Cmd_Resolve_Diff_Keep_Old, Cmd_Resolve_Diff_Delete_Vector,
	     Cmd_Resolve_Diff_Keep_Detached, Cmd_Resolve_Diff_Relink, Cmd_Resolve_Diff_Send_Flat:
		return true
	case Cmd_Target_Update:
		return app.headless && c.node_idx != FUSION_CHOOSE_TARGET
	case Cmd_Restore_Version, Cmd_Reject_Update, Cmd_Reject_Changes:
		return app.headless
	case Cmd_Row_Visibility: return c.source != .Item
	case Cmd_Instr: return app.instr.changed
	case Cmd_Instr_PDF, Cmd_Instr_PNG: return false
	case Cmd_Warp:
		return c.action in bit_set[Warp_Action]{.Create,.Source,.Remove,.Apply,.Publish} || app.headless && c.action != .Enter
	case Cmd_Draw:
		return app.draw.changed
	case Cmd_Send_Flat:
		return !app.flat_prompt.active && app.flat_job.snap == nil
	case Cmd_Duplicate_Selected_Flats:
		return !c.ephemeral
	case Cmd_Add_Label:
		return !c.ephemeral
	case Cmd_Remove_Flat, Cmd_Translate_Selected_Flats, Cmd_Rotate_Selected_Flats, Cmd_Commit_Transform,
	     Cmd_Add_Sheet, Cmd_Resize_Sheet, Cmd_Set_Sheet_Rank,
	     Cmd_Format_Text, Cmd_Set_Label_Height, Cmd_Set_Label_Anchor, Cmd_Set_Flat_Parent,
	     Cmd_Edit_Selected, Cmd_Set_Flat_Transform, Cmd_Delete_Selected_Flats, Cmd_Flip_Flat_Side, Cmd_Set_Flat_Face,
	     Cmd_Align_Selected_Flats, Cmd_Pattern_Selected_Flats, Cmd_Remove_Slot, Cmd_Edit_Slots, Cmd_Effect,
	     Cmd_Toggle_Hide_Selected, Cmd_Isolate_Selection,
	     Cmd_Show_All, Cmd_Isolate_Laid, Cmd_Isolate_Unlaid:
		return true
	case Cmd_Undo, Cmd_Redo, Cmd_Save_Project, Cmd_New_Project, Cmd_Load_Project, Cmd_Create_Version, Cmd_Delete_Version,
	     Cmd_Save_BRP0, Cmd_Export_SVG, Cmd_Export_DXF, Cmd_Copy_SVG, Cmd_Select_Face, Cmd_Select_Part, Cmd_Clear_Selection, Cmd_Detect_Tab_Slots,
	     Cmd_Select_All_Parts, Cmd_Select_Component, Cmd_Select_Flat, Cmd_Box_Select, Cmd_Resize_Part_List, Cmd_Slot_Mode,
	     Cmd_Set_Diff_Mode, Cmd_Select_Diff_Change, Cmd_Next_Diff_Change, Cmd_Prev_Diff_Change,
	     Cmd_Begin_Relink_Picker, Cmd_Cancel_Relink_Picker,
	     Cmd_Split_Panel, Cmd_Close_Panel, Cmd_Resize_Split, Cmd_Select_Tab,
	     Cmd_Move_Tab, Cmd_Dock_Tab_Split, Cmd_Close_Tab, Cmd_Focus_Panel,
	     Cmd_Focus_Panel_Cycle, Cmd_Focus_Panel_Dir, Cmd_Toggle_Zoom_Panel,
	     Cmd_Open_View, Cmd_Toggle_Tab_Bar_Side, Cmd_Toggle_Pane_Search,
	     Cmd_Switch_Studio, Cmd_Scroll_Mode,
	     Cmd_Reset_Layout, Cmd_Set_Camera, Cmd_Orbit_Camera, Cmd_Pan_Camera,
	     Cmd_Zoom_Camera, Cmd_Reset_Camera, Cmd_Frame_Selection, Cmd_End_Eagle, Cmd_Pan_Zoom_Vector,
	     Cmd_Set_Font_Size, Cmd_Open_Palette, Cmd_Open_Font_Menu, Cmd_Begin_KB_Insert,
	     Cmd_Dismiss_Flat_Prompt, Cmd_Select_Node, Cmd_Toggle_Outliner_Section,
	     Cmd_Toggle_Vector_Branch, Cmd_Toggle_Markings, Cmd_Preview_Spacing, Cmd_Cancel_Spacing, Cmd_Toggle_Spacing,
	     Cmd_Collapse_All_Child_Nodes,
	     Cmd_Hierarchy_Select_Step, Cmd_Enter_Radius_Select, Cmd_Select_Radius,
	     Cmd_Begin_Flat_Face_Select, Cmd_Stop_Flat_Face_Select,
	     Cmd_Profiler, Cmd_Diag_Dump, Cmd_Render_PNG:
		return false
	}
	return false
}

app_init :: proc(
	app: ^App_State,
	headless: bool,
	server_port: u16,
	wake_proc: Wake_UI_Proc = nil,
	wake_ctx: rawptr = nil,
	out_dir: string = ".build/out",
	allocator := context.allocator,
	defer_font := false,
) -> bool {
	app^ = App_State{
		allocator     = allocator,
		headless      = headless,
		out_dir       = out_dir,
		camera        = camera_default(),
		draw = {layer = .Score, mode = 1, join = .Round},
		selected_face = max(u32),
		hovered_face  = max(u32),
		hovered_body  = max(u32),
		cmd_queue     = make([dynamic]Command, 0, 32, allocator),
		brep_blobs    = make([dynamic]BRep_Blob_Entry, 0, 4, allocator),
		undo_stack    = make([dynamic]Undo_Entry, 0, 32, allocator),
		undo_cursor   = -1,
		pending_undo_deltas = make([dynamic]Undo_Delta_Slot, 0, 0, allocator),
	}

	instr_init(app)
	app.studio_panels = new([Studio_Kind]Panel_Tree, allocator)
	app.panels = &app.studio_panels[.Arrange]
	panel_tree_init_default(app.panels)
	panel_tree_init_default(&app.studio_panels[.Instructions], .Instructions)
	vector_space_init(&app.vector_space, allocator)
	version_store_init(&app.versions, allocator)

	startup_mark("state")
	lane_cnt := headless ? 2 : 0
	if !worker_pool_init(&app.pool, lane_cnt, wake_proc, wake_ctx, allocator) {
		version_store_destroy(&app.versions)
		vector_space_destroy(&app.vector_space)
		delete(app.undo_stack)
		delete(app.brep_blobs)
		instr_destroy(&app.instr)
		free(app.studio_panels, allocator)
		delete(app.cmd_queue)
		return false
	}
	if !io_worker_init(&app.io, wake_proc, wake_ctx, allocator) {
		worker_pool_destroy(&app.pool)
		version_store_destroy(&app.versions)
		vector_space_destroy(&app.vector_space)
		delete(app.undo_stack)
		delete(app.brep_blobs)
		instr_destroy(&app.instr)
		free(app.studio_panels, allocator)
		delete(app.cmd_queue)
		return false
	}
	startup_mark("workers")
	if !ui_init(&app.ui, defer_font) {
		io_worker_destroy(&app.io)
		worker_pool_destroy(&app.pool)
		version_store_destroy(&app.versions)
		vector_space_destroy(&app.vector_space)
		delete(app.undo_stack)
		delete(app.brep_blobs)
		instr_destroy(&app.instr)
		free(app.studio_panels, allocator)
		delete(app.cmd_queue)
		return false
	}
	startup_mark("ui")
	if !headless || server_port == 0 {
		_ = ingest_server_start(&app.server, server_port, wake_proc, wake_ctx, allocator)
	}

	app_set_status(app, "Ready")
	app.notice = .Hidden
	return true
}

async_load_cleanup_unconsumed :: proc(st: ^Async_Load_State, alloc: mem.Allocator) {
	vector_cache_destroy(&st.result_cache)
	if st.result_baseline != nil { delete(st.result_baseline,alloc) }
	for &entry in st.retired_undo {
		undo_entry_destroy(&entry, alloc)
	}
	delete(st.retired_undo)
	for b in st.owned_blobs {
		if len(b.label) > 0 { delete(b.label,alloc) }
		if !b.mapped { mem.free(raw_data(b.bytes),alloc) }
	}
	delete(st.owned_blobs)
	if st.artwork != nil { delete(st.artwork,alloc) }
	if st.operands != nil { delete(st.operands,alloc) }
	if st.reject_tokens != nil { delete(st.reject_tokens, alloc) }
	if st.result_snap != nil {
		snapshot_destroy(st.result_snap, alloc)
		st.result_snap = nil
	}
	if st.result_prev_snap != nil {
		snapshot_destroy(st.result_prev_snap, alloc)
		st.result_prev_snap = nil
	}
	if st.kind != .Restore_Version && st.input_buf != nil {
		delete(st.input_buf, alloc)
		st.input_buf = nil
	}
	if st.kind != .Restore_Version && st.prev_input_buf != nil {
		delete(st.prev_input_buf, alloc)
		st.prev_input_buf = nil
	}
	project_unmap(st.result_file_raw)
	if st.result_blobs != nil {
		delete(st.result_blobs)
		st.result_blobs = nil
	}
	if st.has_result_vs {
		vector_space_destroy(&st.result_vs)
		st.has_result_vs = false
	}
	if st.has_result_versions {
		version_store_destroy(&st.result_versions)
		st.has_result_versions = false
	}
	diff_destroy(&st.result_diff)
	st^ = Async_Load_State{}
}

async_save_cleanup_unconsumed :: proc(st: ^Async_Save_State, alloc: mem.Allocator) {
	delete(st.ser_input.artwork.nodes,alloc)
	delete(st.ser_input.artwork.edges,alloc)
	st.ser_input.artwork = {}
	if len(st.items) > 0 {
		delete(st.items, alloc)
		st.items = nil
	}
	if st.blobs != nil {
		delete(st.blobs)
		st.blobs = nil
	}
	if st.str_pool.allocator.procedure != nil {
		str_pool_destroy(&st.str_pool)
	}
	if st.owns_pools && st.proj_pool.allocator.procedure != nil {
		proj_pool_destroy(&st.proj_pool)
	}
	if st.owns_pools && st.versions.allocator.procedure != nil {
		version_store_destroy(&st.versions)
	}
	st^ = Async_Save_State{}
}

app_release_workspace :: proc(app: ^App_State) {
	trim_reset(&app.trim)
	delete(app.selection.item_slots)
	delete(app.selection.curve_slots)
	delete(app.selection.frames)
	delete(app.selection.receivers)
	app.selection = {}
	vector_cache_destroy(&app.vector_cache)
	delete(app.vector_vertices)
	delete(app.vec_edit_slots)
	app.vec_edit_slots = nil
	app.vector_vertices = nil
	render_destroy(&app.renderer)
	app.release_workspace = false
}

app_destroy :: proc(app: ^App_State) {
	delete(app.hierarchy_steps)
	delete(app.hierarchy_ids)
	outliner_destroy(&app.outliner)
	delete(app.outliner_collapsed)
	delete(app.outliner_vec_collapsed)
	delete(app.parts_list.rows)
	delete(app.parts_list.next)
	delete(app.list_heights_em)
	delete(app.slot_targets)
	font_catalog_close(&app.font_catalog)
	profile_finish(&app.profiler, true)
	ingest_server_stop(&app.server)
	worker_pool_destroy(&app.pool)
	io_worker_destroy(&app.io)
	delete(app.scores.parts)
	delete(app.scores.curves)
	delete(app.scores.contours)
	if app.scores.arena.curr_block != nil { arena_destroy(&app.scores.arena) }
	delete(app.scores.vertices)
	delete(app.scores.gpu_parts)
	delete(app.scores.gpu_links)
	delete(app.scores.gpu_curves)
	delete(app.scores.gpu_cells)
	delete(app.scores.gpu_ids)
	delete(app.scores.live.vertices)
	delete(app.scores.live.gpu_parts)
	delete(app.scores.live.gpu_links)
	delete(app.scores.live.gpu_curves)
	delete(app.scores.live.gpu_cells)
	delete(app.scores.live.gpu_ids)
	warp_free(app)
	delete(app.warp_cache.samples,app.allocator)
	joint_clear(&app.tab_slots)
	if app.export_job.in_flight { _ = app_finish_export(app) }
	delete(app.headless_clipboard, app.allocator)
	app_clear_flat_job(app)
	async_load_cleanup_unconsumed(&app.async_load, app.allocator)
	async_save_cleanup_unconsumed(&app.async_save, app.allocator)
	app_release_workspace(app)
	snapshot_destroy(app.pending_update, app.allocator)
	app_publish_snapshot(app, nil, false)
	app_clear_undo_history(app)
	delete(app.undo_stack)
	delete(app.pending_undo_deltas)
	delete(app.brep_blobs)
	version_store_destroy(&app.versions)
	k3_frame_destroy(&app.k3)
	vector_space_destroy(&app.vector_space)
	ui_destroy(&app.ui)
	instr_destroy(&app.instr)
	free(app.studio_panels, app.allocator)
	delete(app.cmd_queue)
}

app_wait_idle :: proc(app: ^App_State) {
	worker_pool_wait_idle(&app.pool)
	io_worker_wait_idle(&app.io)
}

app_is_loading :: proc(app: ^App_State) -> bool {
	return app.joint_job.model != nil || app.export_job.in_flight || app.async_load.in_flight || app.async_save.in_flight || worker_pool_active_job(&app.pool) != .None
}

app_has_completed_export :: proc(app: ^App_State) -> bool {
	return app.export_job.in_flight && intrinsics.atomic_load_explicit(&app.export_job.done, .Acquire)
}

app_has_completed_async_load :: proc(app: ^App_State) -> bool {
	return intrinsics.atomic_load_explicit(&app.async_load.done, .Acquire)
}

app_has_completed_async_save :: proc(app: ^App_State) -> bool {
	return intrinsics.atomic_load_explicit(&app.async_save.done, .Acquire)
}

app_push_command :: proc(app: ^App_State, cmd: Command) { append(&app.cmd_queue, cmd) }

app_resolve_out_path :: proc(app: ^App_State, path: string) -> string {
	if filepath.is_abs(path) || strings.contains(path, "/") || strings.contains(path, "\\") { return path }
	if len(app.out_dir) > 0 {
		joined, _ := filepath.join({app.out_dir, path}, context.temp_allocator)
		return joined
	}
	return path
}

// --- SPMD Multi-Part Projection Job for Cmd_Send_Flat ---

Send_Flat_Task :: struct {
	comp_idx: u32,
	body_id:  u32,
	face_id:  u32,
	flipped:  bool,
	err:      Project_Error,
	proj:     Proj_Face_2D,
}

Send_Flat_Job_Data :: struct {
	snap:  ^Render_Snapshot,
	tasks: []Send_Flat_Task,
	arenas: [MAX_LANES]virtual.Arena,
	used: [MAX_LANES]bool,
}

spmd_project_parts_job :: proc(user_data: rawptr) {
	jd := cast(^Send_Flat_Job_Data)user_data
	model := &jd.snap.model
	s, e := lane_range(len(jd.tasks))
	if s == e { return }
	idx := lane_idx()
	if arena_init(&jd.arenas[idx], mem.Megabyte) != .None {
		for i in s ..< e { jd.tasks[i].err = .Face_Not_Planar }
		return
	}
	jd.used[idx] = true
	out := arena_allocator(&jd.arenas[idx])
	for i in s ..< e {
		t := &jd.tasks[i]
		if t.comp_idx != max(u32) && int(t.comp_idx) < len(jd.snap.comp_analysis) {
			side := 2*int(t.comp_idx)+int(t.flipped)
			if side < len(jd.snap.score_surfaces) && len(jd.snap.score_surfaces[side].projection.loops) > 0 {
				t.proj = jd.snap.score_surfaces[side].projection
			} else {
				t.proj, t.err = project_component_flat(model,int(t.comp_idx),jd.snap.comp_analysis[t.comp_idx],t.flipped,out)
			}
		} else {
			t.proj, t.err = project_planar_face(model, t.face_id, out)
		}
		if ctx := lane_ctx(); ctx != nil && ctx.pool != nil { arena_reset(&ctx.scratch[0]) }
	}
}

app_consume_flat_job :: proc(app: ^App_State) {
	if app.flat_job.snap != nil && worker_pool_active_job(&app.pool) == .None {
		if app_commit_flat_job(app) {
			app_push_undo_snapshot(app)
		} else { app_set_status(app, "No parts could be projected") }
		app_clear_flat_job(app)
		app.needs_redraw = true
	}
}

app_clear_flat_job :: proc(app: ^App_State) {
	jd := &app.flat_job
	for used, i in jd.used {
		if used { arena_destroy(&jd.arenas[i]) }
	}
	if jd.tasks != nil { delete(jd.tasks, app.allocator) }
	jd^ = {}
}

app_commit_flat_job :: proc(app: ^App_State) -> bool {
	jd := &app.flat_job
	model := &jd.snap.model
	sent_count := 0
	cursor := Vec2_f64{}
	if bounds, ok := vector_space_bbox_mm(&app.vector_space); ok { cursor = {bounds.max.x + 18, bounds.min.y} }
	start := cursor
	hide_components := make([]bool, len(model.components), context.temp_allocator)
	hide_bodies := make([]bool, len(model.bodies), context.temp_allocator)
	for &t in jd.tasks {
		if t.err != .None { continue }
		proj := t.proj
		pname: string
		tok := ""
		qty := u32(1)
		if t.comp_idx != max(u32) && int(t.comp_idx) < len(model.components) {
			pname = brep_component_name(model, int(t.comp_idx))
			tok = brep_component_token(model, int(t.comp_idx))
			qty = max(model.components[t.comp_idx].visible_qty, u32(1))
		} else {
			pname = brep_body_name(model, int(t.body_id))
		}
		already_laid := false
		if t.comp_idx != max(u32) && int(t.comp_idx) < len(model.components) {
			already_laid = vector_space_has_active_part_for_component(&app.vector_space, tok, t.comp_idx)
		} else {
			already_laid = vector_space_has_active_part_for_body(&app.vector_space, t.body_id)
		}
		_ = vector_space_upsert_flat(&app.vector_space, t.body_id, proj.face_id, pname, proj, false, t.comp_idx, tok, qty, t.flipped, &cursor,jd.snap)
		// Deselect and hide newly laid parts (do not hide parts that were already laid)
		if !already_laid {
			if int(t.comp_idx) < len(hide_components) { hide_components[t.comp_idx] = true }
			if int(t.body_id) < len(hide_bodies) { hide_bodies[t.body_id] = true }
		}
		sent_count += 1
	}
	if sent_count == 0 { return false }
	_ = effect_refresh(app)
	for body, bi in model.bodies {
		if hide_bodies[bi] || (int(body.component_idx) < len(hide_components) && hide_components[body.component_idx]) {
			app.selected_parts[bi], app.hidden_parts[bi] = false, true
		}
	}
	vector_space_recompute_ids(&app.vector_space)
	if cursor.x > start.x && app.ui.has_vector_rect {
		vr := app.ui.vector_rect
		last := vector_mm_to_screen(&app.vector_space, vr, cursor)
		if last.x > vr.x1 || last.y > vr.y1 || last.y < vr.y0 {
			app.vector_space.pan_mm = -start
		}
	}
	app.selected_face = max(u32)
	app_set_status(app, "Sent %d part(s) flat (%d parts in Arrange)", sent_count, vector_space_count_kind(&app.vector_space, .Part))
	return true
}

// --- Shared Fusion-Style Box-Select Evaluation (Reused for 3D Design Space & 2D Vector Space) ---

box_select_matches :: proc(sel_box, item_rect: Rect, crossing: bool) -> bool {
	if crossing {
		return rect_overlaps(sel_box, item_rect)
	}
	return rect_contains_rect(sel_box, item_rect)
}

segment_intersects_rect :: proc(a, b: Vec2_f64, r: BBox2_f64) -> bool {
	// Liang-Barsky parametric clip in millimeters.
	dx := b.x - a.x
	dy := b.y - a.y
	t0: f64 = 0.0
	t1: f64 = 1.0
	p := [4]f64{-dx, dx, -dy, dy}
	q := [4]f64{a.x - r.min.x, r.max.x - a.x, a.y - r.min.y, r.max.y - a.y}
	for i in 0 ..< 4 {
		if math.abs(p[i]) < 1e-12 {
			if q[i] < 0 { return false }
		} else {
			t := q[i] / p[i]
			if p[i] < 0 {
				if t > t1 { return false }
				if t > t0 { t0 = t }
			} else {
				if t < t0 { return false }
				if t < t1 { t1 = t }
			}
		}
	}
	return t0 <= t1
}

app_flat_item_screen_rect :: proc(vs: ^Vector_Space_State, vr: Rect, it: ^Flat_Item) -> Rect {
	b, ok := flat_item_world_bbox_mm(vs, it)
	if !ok { return {} }
	p0 := vector_mm_to_screen(vs, vr, b.min)
	p1 := vector_mm_to_screen(vs, vr, b.max)
	return rect_round(Rect{p0.x, p0.y, p1.x, p1.y})
}

flat_item_has_selected_group_ancestor :: proc(vs: ^Vector_Space_State, it: ^Flat_Item, max_depth := 16) -> bool {
	cur := it.parent_id
	for depth := 0; cur != FLAT_ITEM_NONE && depth < max_depth; depth += 1 {
		pidx := vector_space_find_by_id(vs, cur)
		if pidx < 0 { break }
		p := &vs.items[pidx]
		if p.kind == .Group && p.selected { return true }
		cur = p.parent_id
	}
	return false
}

app_flat_item_point_hit :: proc(vs: ^Vector_Space_State, it: ^Flat_Item, pt_mm: Vec2_f64, pad_mm: f64, nearest: ^f64 = nil) -> bool {
	pos, rot := flat_item_world_pose(vs, it)
	sz := flat_item_local_size_mm(vs, it)
	center := pos + sz * 0.5
	local := rotate_vec2_cw_deg(pt_mm - center, -rot)
	hw := sz.x * 0.5
	hh := sz.y * 0.5
	if it.kind == .Part {
		if math.abs(local.x) > hw + pad_mm || math.abs(local.y) > hh + pad_mm { return false }
		return part_contour_hit(vs, it, BBox2_f64{pt_mm, pt_mm}, true, nearest = nearest)
	}
	if it.kind == .Sheet {
		// Sheets only hover/select along their perimeter edges, never inside the interior
		edge_tol := pad_mm * 1.5
		in_outer := math.abs(local.x) <= hw + edge_tol && math.abs(local.y) <= hh + edge_tol
		in_inner := math.abs(local.x) < max(0.0, hw - edge_tol) && math.abs(local.y) < max(0.0, hh - edge_tol)
		return in_outer && !in_inner
	}
	return math.abs(local.x) <= hw + pad_mm && math.abs(local.y) <= hh + pad_mm
}

// Top-to-bottom priority pick: Label -> Part -> Sheet
// Bound short runs in creation order. Reverse traversal keeps topmost-hit semantics.
Pick_Block :: struct {
	has_group: bool,
	bounds: [3]BBox2_f64,
	valid: [3]bool,
}

PICK_BLOCK_SIZE :: 32

vector_prepare_pick_blocks :: proc(vs: ^Vector_Space_State, cache: ^Vector_Cache) {
	if cache.pick_revision != vs.revision || cache.pick_count != len(vs.items) || cache.pick_items != raw_data(vs.items) {
		if cache.pick.allocator.procedure == nil { cache.pick = make([dynamic]Pick_Block,vs.allocator) }
		resize(&cache.pick,(len(vs.items)+PICK_BLOCK_SIZE-1)/PICK_BLOCK_SIZE)
		for index in 0 ..< len(cache.pick) {
			block := &cache.pick[index]
			block^ = {}
			for &it in vs.items[index*PICK_BLOCK_SIZE:min((index+1)*PICK_BLOCK_SIZE,len(vs.items))] {
				if it.kind == .Group { block.has_group = true; continue }
				j := it.kind == .Label ? 0 : it.kind == .Part ? 1 : 2
				pos,rot := flat_item_world_pose(vs,&it)
				half := flat_item_local_size_mm(vs,&it)*0.5
				extent := half
				if rot != 0 { extent = {half.x+half.y,half.x+half.y} }
				bbox2_expand_point(&block.bounds[j],pos+half-extent,&block.valid[j])
				bbox2_expand_point(&block.bounds[j],pos+half+extent,&block.valid[j])
			}
		}
		cache.pick_revision, cache.pick_count, cache.pick_items = vs.revision, len(vs.items), raw_data(vs.items)
	}
}

app_pick_vector_item :: proc(vs: ^Vector_Space_State, vr: Rect, mouse_pos: Vec2, diff_active: bool, diff_mode: Diff_Mode, cache: ^Vector_Cache = nil) -> u32 {
	if !rect_contains(vr, mouse_pos) { return FLAT_ITEM_NONE }
	pt_mm := vector_screen_to_mm(vs, vr, mouse_pos)
	pad_mm := 4.0 / max(f64(vs.zoom), 0.01)

	kinds := [3]Flat_Item_Kind{.Label, .Part, .Sheet}
	indexed := cache != nil && !diff_active
	if indexed { vector_prepare_pick_blocks(vs, cache) }
	for k,j in kinds {
		best := FLAT_ITEM_NONE
		nearest := pad_mm + 1
		for i := len(vs.items) - 1; i >= 0; i -= 1 {
			if indexed && (i == len(vs.items)-1 || (i+1)%PICK_BLOCK_SIZE == 0) {
				block := &cache.pick[i/PICK_BLOCK_SIZE]
				b := block.bounds[j]
				if !block.valid[j] || pt_mm.x < b.min.x-2*pad_mm || pt_mm.y < b.min.y-2*pad_mm ||
				   pt_mm.x > b.max.x+2*pad_mm || pt_mm.y > b.max.y+2*pad_mm {
					i -= i%PICK_BLOCK_SIZE
					continue
				}
			}
			it := &vs.items[i]
			if it.kind != k || arrange_hidden(vs,it) { continue }
			before := nearest
			if it.kind == .Part && diff_active {
				old, current := flat_visible_projections(it, true, diff_mode)
				for id in ([2]u32{current, old}) {
					if id == PROJ_ID_NONE { continue }
					view := it^
					view.proj_id = id
					if app_flat_item_point_hit(vs, &view, pt_mm, pad_mm, &nearest) { return it.id }
				}
			} else if app_flat_item_point_hit(vs, it, pt_mm, pad_mm, &nearest) {
				return it.id
			}
			if nearest < before && nearest <= pad_mm { best = it.id }
		}
		if best != FLAT_ITEM_NONE { return best }
	}
	return FLAT_ITEM_NONE
}

// Only groups and selected sheets require expanding an item selection.
// A geometric child inherits its parent's pose and must not move twice.
transform_includes_item :: proc(vs: ^Vector_Space_State,it: ^Flat_Item,sel: ^Arrange_Selection) -> bool {
	if it.selected || sel.has_group && flat_item_has_selected_group_ancestor(vs,it) { return true }
	if it.kind == .Part && (sel.has_sheet || sel.has_group) && it.host_sheet_id != FLAT_ITEM_NONE {
		if j := vector_space_find_by_id(vs,it.host_sheet_id); j >= 0 {
			return vs.items[j].selected || sel.has_group && flat_item_has_selected_group_ancestor(vs,&vs.items[j])
		}
	}
	return false
}

app_compute_transform_participants :: proc(app: ^App_State, capture_only := false) -> int {
	vs,sel := &app.vector_space,app_selection(app)
	clear(&vs.item_tx)
	if vs.item_tx.allocator.procedure == nil { vs.item_tx = make([dynamic]Item_Tx,vs.allocator) }
	items,slots := selection_members(vs,sel,true)
	for i in items {
		it := &vs.items[i]
		if it.kind == .Group { continue }
		move := true
		gp := flat_item_geometric_parent_idx(vs,it)
		for depth := 0; gp >= 0 && depth < 8; depth += 1 {
			par := &vs.items[gp]
			if transform_includes_item(vs,par,sel) { move = false; break }
			gp = flat_item_geometric_parent_idx(vs,par)
		}
		if !move { continue }
		item_capture(vs,i)
	}
	art_capture_transform(vs,slots)
	if !capture_only { activate_participants(vs) }
	return len(vs.item_tx)+len(slots)
}

// Alignment and spacing can reject the selection after resolving ownership.
// Delay all live flags and anchor conversion until the gesture is accepted.
activate_participants :: proc(vs: ^Vector_Space_State) {
	for &tx in vs.item_tx {
		it := &vs.items[tx.index]
		it.in_transform = true
		flat_item_bake_bottom_right_anchor(vs,it)
		tx.base = it.pos_mm
	}
	for tx in vs.curve_tx { art_set_in_transform(&vs.curves[tx.curve_idx],true) }
}

app_body_screen_rect :: proc(vp: Mat4, dr: Rect, body: BRP0_Body) -> Rect {
	mn := Vec3{f32(body.bbox_min[0]), f32(body.bbox_min[1]), f32(body.bbox_min[2])}
	mx := Vec3{f32(body.bbox_max[0]), f32(body.bbox_max[1]), f32(body.bbox_max[2])}
	corners := [8]Vec3{
		{mn.x, mn.y, mn.z}, {mx.x, mn.y, mn.z}, {mn.x, mx.y, mn.z}, {mx.x, mx.y, mn.z},
		{mn.x, mn.y, mx.z}, {mx.x, mn.y, mx.z}, {mn.x, mx.y, mx.z}, {mx.x, mx.y, mx.z},
	}
	r := Rect{1e30, 1e30, -1e30, -1e30}
	for c in corners {
		sp := camera_project_point(vp, dr, c)
		r.x0 = min(r.x0, sp.x)
		r.y0 = min(r.y0, sp.y)
		r.x1 = max(r.x1, sp.x)
		r.y1 = max(r.y1, sp.y)
	}
	return r
}

// --- Render Scene Parameter Builder ---

app_active_pane_search :: proc(app: ^App_State, kind: View_Kind) -> (query: string, sel_idx: int) {
	pid, _, found := panel_find_view(app.panels, kind)
	if !found || !panel_is_leaf(app.panels, pid) {
		return "", -1
	}
	n := &app.panels.nodes[pid]
	if !n.search_open || n.search_input.len <= 0 {
		return "", -1
	}
	return ui_text_input_str(&n.search_input), n.search_sel_idx
}

// Unified match counter + highlighter across all pane types for Ctrl+F Up/Down navigation
app_pane_search_match_count :: proc(app: ^App_State, kind: View_Kind, q: string) -> int {
	if len(q) == 0 { return 0 }
	pattern := search_pattern(q)
	snap := app_get_snapshot(app)
	cnt := 0
	switch kind {
	case .Design_Space:
		if snap != nil {
			for bi in 0 ..< len(snap.model.bodies) {
				if !app_is_body_hidden_in_design(app, u32(bi)) && search_contains(pattern,brep_body_name(&snap.model, bi)) { cnt += 1 }
			}
		}
	case .Vector_Space:
		cnt = len(vector_search_matches(&app.vector_space,&app.vector_cache,q))
	case .Outliner:
		if snap != nil {
			if len(snap.model.nodes) > 0 {
				for ni in 0 ..< len(snap.model.nodes) {
					if search_contains(pattern,brep_node_name(&snap.model, ni)) { cnt += 1 }
				}
			} else {
				for bi in 0 ..< len(snap.model.bodies) {
					if !brep_body_is_flat_only(&snap.model, u32(bi)) && search_contains(pattern,brep_body_name(&snap.model, bi)) { cnt += 1 }
				}
			}
		}
		cnt += len(vector_search_matches(&app.vector_space,&app.vector_cache,q))
	case .Diff_Inspector:
		if app.diff.active {
			for ch in app.diff.changes {
				if search_contains(pattern,ch.name) { cnt += 1 }
			}
		}
	case .Export_Log:
		for i := app.log_count - 1; i >= 0; i -= 1 {
			if search_contains(pattern,string(app.log_entries[i].text[:app.log_entries[i].len])) { cnt += 1 }
		}
	case .Versions:
		for id, i in app.versions.ids {
			lbl := str_pool_get(&app.vector_space.str_pool, app.versions.label_str_ids[i])
			s := fmt.tprintf("v%d %s", id, lbl)
			if search_contains(pattern,s) { cnt += 1 }
		}
	case .Profiler, .BOM, .Step_3D, .Instructions_Canvas:
		return 0
	case .Inspector:
		cnt = 1
	}
	return cnt
}

app_activate_vector_match :: proc(app: ^App_State,q: string,index: int,commit,additive: bool) {
	matches := vector_search_matches(&app.vector_space,&app.vector_cache,q)
	if index < 0 || index >= len(matches) { return }
	id := app.vector_space.items[matches[index]].id
	app.vector_space.hovered_item = id
	if commit { app_push_command(app,Cmd_Select_Flat{flat_id=id,additive=additive}) }
}

app_pane_search_activate :: proc(app: ^App_State, kind: View_Kind, q: string, sel_idx: int, commit: bool, additive: bool = false) {
	if len(q) == 0 { return }
	pattern := search_pattern(q)
	snap := app_get_snapshot(app)
	mi := 0
	switch kind {
	case .Design_Space, .Outliner:
		if snap != nil {
			if kind == .Outliner && len(snap.model.nodes) > 0 {
				for ni in 0 ..< len(snap.model.nodes) {
					if !search_contains(pattern,brep_node_name(&snap.model, ni)) { continue }
					if mi == sel_idx {
						bid := snap.model.nodes[ni].display_body_id
						if bid != max(u32) && int(bid) < len(snap.model.bodies) {
							app.hovered_body = bid
							camera_fit_bbox(&app.camera, snap.body_fit[bid].fit, app.ui.design_rect)
						}
						if commit {
							app_push_command(app, Cmd_Select_Node{node_idx = u32(ni), additive = additive})
						}
						return
					}
					mi += 1
				}
			} else {
				for bi in 0 ..< len(snap.model.bodies) {
					if kind == .Design_Space && app_is_body_hidden_in_design(app, u32(bi)) { continue }
					if !search_contains(pattern,brep_body_name(&snap.model, bi)) { continue }
					if mi == sel_idx {
						app.hovered_body = u32(bi)
						camera_fit_bbox(&app.camera, snap.body_fit[bi].fit, app.ui.design_rect)
						if commit {
							app_push_command(app, Cmd_Select_Part{body_id = u32(bi), additive = additive})
						}
						return
					}
					mi += 1
				}
			}
		}
		if kind == .Outliner { app_activate_vector_match(app,q,sel_idx-mi,commit,additive) }
	case .Vector_Space:
		app_activate_vector_match(app,q,sel_idx,commit,additive)
	case .Diff_Inspector:
		if !app.diff.active { return }
		for ch, ci in app.diff.changes {
			if !search_contains(pattern,ch.name) { continue }
			if mi == sel_idx {
				app.diff.active_change = ci
				camera_fit_bbox(&app.camera, app_diff_fit_bounds(app, ch), app.ui.design_rect)
				return
			}
			mi += 1
		}
	case .Versions:
		for i := len(app.versions.ids) - 1; i >= 0; i -= 1 {
			id := app.versions.ids[i]
			lbl := str_pool_get(&app.vector_space.str_pool, app.versions.label_str_ids[i])
			if !search_contains(pattern,fmt.tprintf("v%d %s", id, lbl)) { continue }
			if mi == sel_idx {
				if commit {
					app_push_command(app, Cmd_Restore_Version{version_id = id})
				}
				return
			}
			mi += 1
		}
	case .Inspector, .Export_Log, .Profiler, .BOM, .Step_3D, .Instructions_Canvas:
	}
}

app_diff_fit_bounds :: proc(app: ^App_State, ch: Diff_Change_Item) -> BBox_f64 {
	snap := app_get_snapshot(app)
	prev := app.prev_snapshot
	b := ch.bbox
	curr_ok := snap != nil && int(ch.curr_body_id) < len(snap.body_fit) && snap.body_fit[ch.curr_body_id].valid
	if curr_ok { b = snap.body_fit[ch.curr_body_id].fit }
	if prev != nil && int(ch.prev_body_id) < len(prev.body_fit) && prev.body_fit[ch.prev_body_id].valid {
		old := prev.body_fit[ch.prev_body_id].fit
		b = curr_ok ? bbox_union(b, old) : old
	}
	return b
}

app_focus_diff_change :: proc(app: ^App_State, idx: int) {
	if !app.diff.active || idx < 0 || idx >= len(app.diff.changes) { return }
	app.diff.active_change = idx
	ch := app.diff.changes[idx]
	camera_fit_bbox(&app.camera, app_diff_fit_bounds(app, ch), app.ui.design_rect)

	// Center Vector Space viewport on the affected laid part(s) if present
	if ch.part_group_id != 0 && app.ui.has_vector_rect {
		vr := app.ui.vector_rect
		vw := rect_width(vr)
		vh := rect_height(vr)
		if vw > 40 && vh > 40 {
			b: BBox2_f64
			has_b := false
			for &it in app.vector_space.items {
				if it.kind == .Part && it.part_group_id == ch.part_group_id {
					if fb, ok := flat_item_world_bbox_mm(&app.vector_space, &it); ok {
						bbox2_expand_point(&b, fb.min, &has_b)
						bbox2_expand_point(&b, fb.max, &has_b)
					}
				}
			}
			if has_b {
				pad := f64(28.0)
				z := max(f64(app.vector_space.zoom), 0.01)
				center_mm := Vec2_f64{(b.min.x + b.max.x) * 0.5, (b.min.y + b.max.y) * 0.5}
				app.vector_space.pan_mm.x = ((f64(vw) * 0.5 - pad) / z) - center_mm.x
				app.vector_space.pan_mm.y = ((f64(vh) * 0.5 - pad) / z) - center_mm.y
			}
		}
	}
}

app_diff_clear_body_flags_for_change :: proc(app: ^App_State, ch: Diff_Change_Item) {
	snap := app_get_snapshot(app)
	if snap != nil {
		for b, bi in snap.model.bodies {
			if bi >= len(app.diff.curr_body_diff) { break }
			if (ch.curr_comp_idx != max(u32) && b.component_idx == ch.curr_comp_idx) ||
			   (ch.curr_comp_idx == max(u32) && u32(bi) == ch.curr_body_id) {
				app.diff.curr_body_diff[bi] = .Unchanged
			}
		}
	}
	if app.prev_snapshot != nil {
		for b, pi in app.prev_snapshot.model.bodies {
			if pi >= len(app.diff.prev_body_diff) { break }
			if (ch.prev_comp_idx != max(u32) && b.component_idx == ch.prev_comp_idx) ||
			   (ch.prev_comp_idx == max(u32) && u32(pi) == ch.prev_body_id) {
				app.diff.prev_body_diff[pi] = .Unchanged
			}
		}
	}
}

app_diff_restore_body_flags_for_change :: proc(app: ^App_State, ch: Diff_Change_Item) {
	dk: Diff_Kind = .Modified
	switch ch.kind {
	case .Added:     dk = .Added
	case .Removed:   dk = .Removed
	case .Modified, .Moved, .Unchanged: dk = .Modified
	}
	snap := app_get_snapshot(app)
	if snap != nil && ch.kind != .Removed {
		for b, bi in snap.model.bodies {
			if bi >= len(app.diff.curr_body_diff) { break }
			if (ch.curr_comp_idx != max(u32) && b.component_idx == ch.curr_comp_idx) ||
			   (ch.curr_comp_idx == max(u32) && u32(bi) == ch.curr_body_id) {
				app.diff.curr_body_diff[bi] = dk
			}
		}
	}
	if app.prev_snapshot != nil && ch.kind != .Added {
		for b, pi in app.prev_snapshot.model.bodies {
			if pi >= len(app.diff.prev_body_diff) { break }
			if (ch.prev_comp_idx != max(u32) && b.component_idx == ch.prev_comp_idx) ||
			   (ch.prev_comp_idx == max(u32) && u32(pi) == ch.prev_body_id) {
				app.diff.prev_body_diff[pi] = dk
			}
		}
	}
}

app_reconcile_diff_after_restore :: proc(app: ^App_State) {
	if !app.diff.active { return }

	// If a Relink was undone/redone across vector items, recompute diff baseline first so
	// Missing_Part / Added_Part / Geometry_Changed entries match the restored vector items.
	need_recompute := false
	for &ch in app.diff.changes {
		if ch.part_group_id != 0 {
			for &it in app.vector_space.items {
				if it.kind == .Part && it.part_group_id == ch.part_group_id {
					if ch.conflict == .Geometry_Changed && it.diff_kind == .Removed {
						need_recompute = true
						break
					}
					it_tok := flat_item_token(&app.vector_space, &it)
					if ch.conflict == .Missing_Part && ch.resolution == .Pending &&
					   len(it_tok) > 0 && it_tok != ch.component_token {
						need_recompute = true
						break
					}
				}
			}
		}
		if need_recompute { break }
	}
	if need_recompute {
		if snap := app_get_snapshot(app); snap != nil && app.prev_snapshot != nil {
			diff_destroy(&app.diff)
			app.diff = diff_compute(app.prev_snapshot, snap, &app.vector_space, app.allocator)
		}
	}

	for &ch in app.diff.changes {
		switch ch.conflict {
		case .Geometry_Changed, .Became_Non_Flat, .Qty_Changed:
			if ch.part_group_id != 0 {
				found := false
				any_detached := false
				any_stale := false
				cur_qty := u32(0)
				for &it in app.vector_space.items {
					if it.kind == .Part && it.part_group_id == ch.part_group_id {
						found = true
						if it.detached { any_detached = true }
						if it.stale || flat_item_has_pending_proj(&it) { any_stale = true }
						cur_qty = it.qty
					}
				}
				if !found {
					ch.resolution = .Deleted_Vector
					app_diff_clear_body_flags_for_change(app, ch)
				} else if any_detached {
					ch.resolution = .Kept_Detached
					app_diff_clear_body_flags_for_change(app, ch)
				} else if !any_stale {
					if ch.conflict == .Qty_Changed && cur_qty == ch.old_qty {
						ch.resolution = .Kept_Old
					} else if ch.resolution != .Kept_Old {
						ch.resolution = .Accepted
					}
					app_diff_clear_body_flags_for_change(app, ch)
				} else {
					ch.resolution = .Pending
					app_diff_restore_body_flags_for_change(app, ch)
				}
			}
		case .Missing_Part:
			if ch.part_group_id != 0 {
				found := false
				any_detached := false
				relinked_tok := ""
				for &it in app.vector_space.items {
					if it.kind == .Part && it.part_group_id == ch.part_group_id {
						found = true
						if it.detached { any_detached = true }
						relinked_tok = flat_item_token(&app.vector_space, &it)
					}
				}
				if !found {
					ch.resolution = .Deleted_Vector
					app_diff_clear_body_flags_for_change(app, ch)
				} else if any_detached {
					ch.resolution = .Kept_Detached
					app_diff_clear_body_flags_for_change(app, ch)
				} else if len(relinked_tok) > 0 && relinked_tok != ch.component_token {
					ch.resolution = .Relinked
					app_diff_clear_body_flags_for_change(app, ch)
				} else {
					ch.resolution = .Pending
					app_diff_restore_body_flags_for_change(app, ch)
				}
			}
		case .Added_Part:
			laid := false
			if len(ch.component_token) > 0 {
				laid = vector_space_has_active_part_for_component(&app.vector_space, ch.component_token, ch.curr_comp_idx)
			} else if ch.curr_body_id != max(u32) {
				laid = vector_space_has_active_part_for_body(&app.vector_space, ch.curr_body_id)
			}
			if laid {
				if ch.resolution != .Relinked {
					ch.resolution = .Sent_Flat
				}
				app_diff_clear_body_flags_for_change(app, ch)
			} else {
				ch.resolution = .Pending
				app_diff_restore_body_flags_for_change(app, ch)
			}
		case .Removed_Unlaid:
		}
	}
	diff_recompute_counts(&app.diff)
}

app_build_render_params :: proc(
	app: ^App_State,
	vec2d_list: ^Vector_2D_Draw_List,
	draw_list: ^UI_Draw_List,
) -> Render_Scene_Params {
	snap := app_get_snapshot(app)
	p := Render_Scene_Params{
		curr_snap       = snap,
		prev_snap       = app.prev_snapshot,
		cam             = app.camera,
		design_rect     = app.ui.design_rect,
		has_design_rect = app.ui.has_design_rect,
		vector_rect     = app.ui.vector_rect,
		has_vector_rect = app.ui.has_vector_rect,
		selected_face   = app.selected_face,
		hovered_face    = app.hovered_face,
		draw_curr_3d    = true,
		hide_markings   = app.hide_markings,
		draw_prev_ghost = false,
		prev_solid_mode = false,
		outline_color   = {0.42, 0.70, 1.0, 1.0},
		vec2d_list      = vec2d_list,
		k3              = vec2d_list != nil ? &app.k3 : nil,
		ui_draw_list    = draw_list,
	}
	if draw_list != nil && app.studio != .Instructions { score_refresh(app,snap,&p) }

	active_hunk_curr := max(u32)
	active_hunk_prev := max(u32)
	active_hunk_comp := max(u32)
	active_hunk_prev_comp := max(u32)
	if app.diff.active && app.diff.active_change >= 0 && app.diff.active_change < len(app.diff.changes) {
		ch := app.diff.changes[app.diff.active_change]
		active_hunk_curr = ch.curr_body_id
		active_hunk_prev = ch.prev_body_id
		active_hunk_comp = ch.curr_comp_idx
		active_hunk_prev_comp = ch.prev_comp_idx
	}

	ds_search, ds_search_sel := app_active_pane_search(app, .Design_Space)
	design_query := search_pattern(ds_search)
	has_manual_sel := app.selected_face != max(u32) || app_selected_part_count(app) > 0
	has_active_diff_outline := false

	if snap != nil {
		limit := len(snap.model.bodies)
		p.curr_body_flags = make([]u32, limit, context.temp_allocator)
		if app.studio == .Instructions {
			instr_render(app,&p)
			if draw_list != nil { instr_tiles(app,&p) }
			return p
		}
		sel_bodies: []bool
		if app.flat_face_select_active {
			sel_bodies = make([]bool, limit, context.temp_allocator)
			app_fill_selected_flat_targets(app, &snap.model, sel_bodies)
		}
		// Vector membership and selection are stable during viewport navigation.
		cache := &app.vector_cache
		nc := len(snap.model.components)
		bom := bom_members(&snap.model, app.bom_hover)
		size := 2*(limit+nc)
		retain := vec2d_list != nil && vec2d_list.retained
		reuse := retain && cache.links_revision == app.vector_space.revision &&
		         cache.links_items == raw_data(app.vector_space.items) && cache.links_count == len(app.vector_space.items) &&
		         cache.links_valid && cache.links_generation == snap.generation && len(cache.links) == size
		flags: []bool
		if retain {
			if cache.links.allocator.procedure == nil { cache.links = make([dynamic]bool, app.allocator) }
			resize(&cache.links, size)
			flags = cache.links[:]
			if !reuse { for &flag in flags { flag = false } }
			cache.links_generation = snap.generation
			cache.links_revision = app.vector_space.revision
			cache.links_items, cache.links_count = raw_data(app.vector_space.items), len(app.vector_space.items)
		} else {
			flags = make([]bool, size, context.temp_allocator)
		}
		cache.links_valid = retain
		linked, laid := flags[:limit], flags[limit:2*limit]
		linked_comp, laid_components := flags[2*limit:2*limit+nc], flags[2*limit+nc:]
		if !reuse {
			tokens := make(map[string]bool, context.temp_allocator)
			for &it in app.vector_space.items {
				if it.kind != .Part || it.detached || it.diff_kind == .Removed { continue }
				if it.selected || flat_item_has_selected_group_ancestor(&app.vector_space, &it) {
					if int(it.source_body_id) < limit { linked[it.source_body_id] = true }
					if int(it.source_comp_idx) < len(linked_comp) { linked_comp[it.source_comp_idx] = true }
				}
				if int(it.source_body_id) < limit { laid[it.source_body_id] = true }
				if int(it.source_comp_idx) < len(laid_components) { laid_components[it.source_comp_idx] = true }
				if tok := flat_item_token(&app.vector_space, &it); len(tok) > 0 { tokens[tok] = true }
			}
			for &sent, ci in laid_components {
				if tok := brep_component_token(&snap.model, ci); len(tok) > 0 { sent = tokens[tok] }
			}
		}
		forced := make([]bool, limit, context.temp_allocator)
		warn := make([]bool, limit, context.temp_allocator)
		forced_comp := make([]bool, len(laid_components), context.temp_allocator)
		warn_comp := make([]bool, len(laid_components), context.temp_allocator)
		if app.diff.active {
			for ch, ci in app.diff.changes {
				pending := ch.resolution == .Pending
				bad := pending && ch.conflict == .Became_Non_Flat
				if ci != app.diff.active_change && !bad && !(pending && (ch.conflict == .Geometry_Changed || ch.conflict == .Qty_Changed || ch.conflict == .Added_Part)) { continue }
				if int(ch.curr_body_id) < limit {
					forced[ch.curr_body_id] = true
					if bad { warn[ch.curr_body_id] = true }
				}
				if int(ch.curr_comp_idx) < len(forced_comp) {
					forced_comp[ch.curr_comp_idx] = true
					if bad { warn_comp[ch.curr_comp_idx] = true }
				}
			}
		}
		ds_match_idx := 0
		for bi in 0 ..< limit {
			flags: u32 = 0
			comp_idx := snap.model.bodies[bi].component_idx
			is_flat_only := brep_body_is_flat_only(&snap.model, u32(bi))
			has_comp := int(comp_idx) < len(laid_components)
			is_laid := !is_flat_only && (laid[bi] || (has_comp && laid_components[comp_idx]))
			bom_hot := int(comp_idx) < len(bom) && bom[comp_idx]
			visible := bom_hot || linked[bi] || (has_comp && linked_comp[comp_idx]) || forced[bi] || (has_comp && forced_comp[comp_idx]) ||
			           (app.diff.active && app.diff.relink_active && (comp_idx == app.diff.relink_hover_comp || u32(bi) == app.diff.relink_hover_body))
			filtered := app.diff.active && app.diff.mode == .Changes_Only && bi < len(app.diff.curr_body_diff) && app.diff.curr_body_diff[bi] == .Unchanged
			is_hidden := is_flat_only || filtered || (app.hidden_parts[bi] && !visible)

			if app.flat_face_select_active {
				if is_flat_only || !sel_bodies[bi] {
					p.curr_body_flags[bi] = BODY_FLAG_HIDDEN
					continue
				}
			} else if is_hidden {
				p.curr_body_flags[bi] = BODY_FLAG_HIDDEN
				continue
			}
			if is_laid {
				flags |= BODY_FLAG_SENT
			}
			if !app.flat_face_select_active && (app.selected_parts[bi] || linked[bi] || (has_comp && linked_comp[comp_idx])) {
				flags |= BODY_FLAG_SELECTED
			}
			if !app.flat_face_select_active && (bom_hot || u32(bi) == app.hovered_body) {
				flags |= BODY_FLAG_HOVERED
			}
			if len(ds_search) > 0 {
				if search_contains(design_query,brep_body_name(&snap.model,bi)) {
					if ds_match_idx == ds_search_sel {
						flags |= BODY_FLAG_HOVERED
					}
					ds_match_idx += 1
				} else {
					flags |= BODY_FLAG_DIFF_MUTED
				}
			}
			if app.flat_prompt.active && app.flat_prompt.marked_bodies[bi] {
				flags |= BODY_FLAG_WARN
			}
			if app.diff.active && bi < len(app.diff.curr_body_diff) {
				switch app.diff.curr_body_diff[bi] {
				case .Added:
					flags |= BODY_FLAG_DIFF_ADDED
				case .Modified, .Moved:
					flags |= BODY_FLAG_DIFF_MOD
				case .Unchanged:
					flags |= BODY_FLAG_DIFF_MUTED
				case .Removed:
				}
				if warn[bi] || (has_comp && warn_comp[comp_idx]) { flags |= BODY_FLAG_WARN }
				is_active_hunk := (u32(bi) == active_hunk_curr) ||
				                  (active_hunk_comp != max(u32) && comp_idx == active_hunk_comp)
				if is_active_hunk {
					flags |= BODY_FLAG_DIFF_ACTIVE
					has_active_diff_outline = true
				}
			}
			if app.diff.relink_active && ((app.diff.relink_hover_comp != max(u32) && comp_idx == app.diff.relink_hover_comp) ||
			   (app.diff.relink_hover_body != max(u32) && u32(bi) == app.diff.relink_hover_body)) {
				flags |= BODY_FLAG_DIFF_ACTIVE | BODY_FLAG_HOVERED
				has_active_diff_outline = true
			}
			p.curr_body_flags[bi] = flags
		}
	}

	if !has_manual_sel && has_active_diff_outline {
		p.outline_color = {1.0, 0.84, 0.28, 1.0}
	}

	if app.diff.active && app.prev_snapshot != nil {
		limit := len(app.prev_snapshot.model.bodies)
		p.prev_body_flags = make([]u32, limit, context.temp_allocator)
		switch app.diff.mode {
		case .Overlay, .Changes_Only:
			p.draw_curr_3d = true
			p.draw_prev_ghost = true
			p.prev_solid_mode = false
			for bi in 0 ..< limit {
				dk := (bi < len(app.diff.prev_body_diff)) ? app.diff.prev_body_diff[bi] : Diff_Kind.Unchanged
				pcomp := app.prev_snapshot.model.bodies[bi].component_idx
				if dk == .Removed || dk == .Modified {
					flags := BODY_FLAG_DIFF_REM
					if u32(bi) == active_hunk_prev || (active_hunk_prev_comp != max(u32) && pcomp == active_hunk_prev_comp) {
						flags |= BODY_FLAG_DIFF_ACTIVE
					}
					p.prev_body_flags[bi] = flags
				} else {
					p.prev_body_flags[bi] = BODY_FLAG_HIDDEN
				}
			}
		case .New_Only:
			p.draw_curr_3d = true
			p.draw_prev_ghost = false
		case .Old_Only:
			p.draw_curr_3d = false
			p.draw_prev_ghost = true
			p.prev_solid_mode = true
			for bi in 0 ..< limit {
				dk := (bi < len(app.diff.prev_body_diff)) ? app.diff.prev_body_diff[bi] : Diff_Kind.Unchanged
				pcomp := app.prev_snapshot.model.bodies[bi].component_idx
				flags: u32 = (dk == .Removed || dk == .Modified) ? BODY_FLAG_DIFF_REM : BODY_FLAG_DIFF_MUTED
				if u32(bi) == active_hunk_prev || (active_hunk_prev_comp != max(u32) && pcomp == active_hunk_prev_comp) {
					flags |= BODY_FLAG_DIFF_ACTIVE
				}
				p.prev_body_flags[bi] = flags
			}
		}
	}

	return p
}

app_drain_commands :: proc(app: ^App_State) -> int {
	n := len(app.cmd_queue)
	for i := 0; i < len(app.cmd_queue); i += 1 {
		_ = app_execute_command(app, app.cmd_queue[i])
	}
	clear(&app.cmd_queue)
	return n
}

app_empty_workspace :: proc(app: ^App_State) -> bool {
	items := app.vector_space.items
	return app_get_snapshot(app) == nil && app.prev_snapshot == nil && app.draw.tool == .Off &&
	       !app.vec_pattern.active && !app.vec_transform_active && !app.diff.active &&
	       (len(items) == 0 || (len(items) <= 2 && items[0].kind == .Sheet && items[0].rot_deg == 0 &&
	        (len(items) == 1 || (items[1].kind == .Label && items[1].parent_id == items[0].id && items[1].name_str_id == 0))))
}

// The panel tree has resolved capture and the current viewport. Consume
// the pointer once, before emitting either part geometry or artwork.
app_vector_pointer :: proc(app: ^App_State,input: UI_Input) {
	overlay_open := app_is_overlay_modal(app)
	text_editing := app_is_text_editing(app)
	vec_modal_active := app_is_vec_modal(app)
	// --- 2D Vector Space Selection Controls (LMB = Pick / Box-Select, Ctrl/Shift+LMB = Additive, Ctrl+Box = Deselect) ---
	if !overlay_open && !vec_modal_active {
		vr := app.ui.vector_rect
		in_vec := rect_contains(vr, input.mouse_pos) && !app.ui.mouse_over_ui

		nodes := app.draw.tool == .Nodes
		if input.focus_lost || input.mouse_right_dn {
			app.vec_lmb_down = false
			if app.ui.box_select.in_vector { app.ui.box_select = {} }
			if nodes || app.draw.tool == .Off { return }
		}
		if app.draw.tool == .Off && in_vec && (input.mouse_left_dbl || input.mouse_left_up) {
			app.vector_space.hovered_item = app_pick_vector_item(&app.vector_space,vr,input.mouse_pos,app.diff.active,app.diff.mode,&app.vector_cache)
		}
		if !nodes && app.draw.tool != .Off && app.draw.tool != .Prefix && !text_editing {
			down := in_vec && input.mouse_left_dn
			start := app.draw.down
			if input.mouse_right_dn || input.focus_lost {
				app_push_command(app,Cmd_Draw{action=.Tool,tool=.Nodes})
			} else if down {
				start = vector_screen_to_mm(&app.vector_space,vr,input.mouse_pos)
				app_push_command(app,Cmd_Draw{action=.Begin,p=start,constrain=input.shift,free=input.ctrl})
			}
			if app.draw.tool == .Trim && app.draw.mode == 1 && app.draw.pressed && !down &&
			   (input.mouse_left || input.mouse_left_up) && !input.focus_lost && !input.mouse_right_dn {
				p := vector_screen_to_mm(&app.vector_space,vr,input.mouse_pos)
				if app.draw.pending_revision != app.vector_space.revision {
					trim_reset(&app.trim)
					app.draw.pressed = false
				} else if len(app.trim.points)>0 || draw_len(p-start)*f64(app.vector_space.zoom) >= 3 {
					trim_sample(app,start,p)
				}
			}
			if input.mouse_left_up && (down || app.draw.pressed) && !input.focus_lost && !input.mouse_right_dn {
				p := vector_screen_to_mm(&app.vector_space,vr,input.mouse_pos)
				d := p-start
				if draw_len(d)*f64(app.vector_space.zoom) < 3 { d = {} }
				tool := app.draw.tool == .Trim ? Draw_Tool.Trim : .Off
				app_push_command(app,Cmd_Draw{action=.Point,p=start,drag=d,tool=tool,free=input.ctrl,constrain=input.shift})
			}
			app.vec_lmb_down = false
		} else if !app.slot_mode && !app.fx.picking && in_vec && input.mouse_left_dbl {
			app.vec_lmb_down = false
			p := vector_screen_to_mm(&app.vector_space,vr,input.mouse_pos)
			if !app.draw.parts_only && warp_double_click(app,vr,input.mouse_pos) {
			} else if nodes {
				_ = app_execute_command(app,Cmd_Draw{action=.Connected,index=-1,p=p,additive=input.shift,subtract=input.ctrl})
			} else if it := selected_text(app); it != nil && it.id == app.vector_space.hovered_item {
				app_inspector_begin_edit(app,.Label_Text,it.id,flat_item_name(&app.vector_space,it))
			} else if idx,part := arrange_pick_artwork(app,p); idx >= 0 {
				_ = app_execute_command(app,Cmd_Draw{action=part >= 0 ? .Frame_Source : .Connected,index=idx,additive=input.shift})
			}
		} else if in_vec && input.mouse_left_dn {
			if hit,ok := warp_visual_hit(app,vr,input.mouse_pos); ok && !app.draw.parts_only {
				app_push_command(app,Cmd_Warp{action=hit.action,owner=hit.owner,cols=hit.cols,rows=hit.rows})
			} else {
				app.vec_lmb_down = true
				app.vec_lmb_pos = input.mouse_pos
			}
		}
		if app.vec_lmb_down {
			delta := input.mouse_pos - app.vec_lmb_pos
			moved := math.abs(delta.x) > 4 || math.abs(delta.y) > 4
			if moved && !app.ui.box_select.active {
				vs := &app.vector_space
				start := vector_screen_to_mm(vs,vr,app.vec_lmb_pos)
				drag := false
				if nodes {
					drag = app_execute_command(app,Cmd_Draw{action=.Point,p=start,mode=1,additive=input.shift})
				}
				if drag {
					app.vec_lmb_down = false
					app_begin_vector_transform(app,app.vec_lmb_pos)
					app.draw.dragging = app.vec_transform_active
					app_update_vector_transform(app,input.mouse_pos,input.shift,false,free=input.ctrl)
					if input.mouse_left_up { app_confirm_vector_transform(app) }
				}
			}
			if app.vec_lmb_down && moved {
				app.ui.box_select = UI_Box_Select{active = true, in_vector = true, start_pos = app.vec_lmb_pos, end_pos = input.mouse_pos}
			}
			if app.vec_lmb_down && input.mouse_left_up {
				if app.fx.picking {
					effect_pick(app,vr,app.vec_lmb_pos,input.mouse_pos,moved,input.ctrl)
					app.ui.box_select = {}
				} else if app.slot_mode {
					c := Cmd_Edit_Slots{
						point=vector_screen_to_mm(&app.vector_space,vr,app.vec_lmb_pos),
						end=vector_screen_to_mm(&app.vector_space,vr,input.mouse_pos),
						box=app.ui.box_select.active && app.ui.box_select.in_vector,
						tolerance=4/f64(app.vector_space.zoom),
					}
					if input.ctrl { c.action = .Remove } else if input.shift || c.box { c.action = .Add }
					app_push_command(app,c)
					app.ui.box_select = {}
				} else if app.ui.box_select.active && app.ui.box_select.in_vector {
					_ = app_execute_command(app,Cmd_Box_Select{
						in_vector = true,
						start_pos = app.ui.box_select.start_pos,
						end_pos   = input.mouse_pos,
						additive  = input.shift && (nodes || !input.ctrl),
						deselect  = input.ctrl,
					})
					app.ui.box_select.active = false
				} else if nodes {
					_ = app_execute_command(app,Cmd_Draw{action=.Point,p=vector_screen_to_mm(&app.vector_space,vr,app.vec_lmb_pos),additive=input.shift,subtract=input.ctrl})
				} else if idx,part := arrange_pick_artwork(app,vector_screen_to_mm(&app.vector_space,vr,input.mouse_pos)); idx >= 0 && part < 0 {
					_ = app_execute_command(app,Cmd_Draw{action=.Select,index=idx,additive=input.ctrl || input.shift})
				} else if app.vector_space.hovered_item != FLAT_ITEM_NONE {
					_ = app_execute_command(app,Cmd_Select_Flat{flat_id = app.vector_space.hovered_item, additive = input.ctrl || input.shift})
				} else if !input.ctrl && !input.shift {
					_ = app_execute_command(app,Cmd_Clear_Selection{})
				}
				app.vec_lmb_down = false
			}
		}
	}
}

app_gui_frame :: proc(app: ^App_State, raw_input: UI_Input) {
	input := raw_input
	frame_timer := timer_start()
	profile_begin(&app.profiler, frame_timer)
	app.needs_redraw = false

	warp_poll(app)
	joint_consume(app)
	if app_has_completed_export(app) { _ = app_finish_export(app) }
	if app.export_job.print.page_count > 0 && intrinsics.atomic_load(&app.export_job.print.state) == .Running {
		done := intrinsics.atomic_load_explicit(&app.io.progress_done,.Relaxed)
		total := intrinsics.atomic_load_explicit(&app.io.progress_total,.Relaxed)
		if total > 0 { app_set_status(app,"Publishing %d pages · %d%%",app.export_job.print.page_count,100*done/total) }
	}
	app_consume_flat_job(app)
	app_consume_async_save(app)
	app_consume_async_load(app)
	// Leave early Fusion arrivals queued until the first 3D-capable frame.
	if app.renderer.pick_staging != nil { app_consume_server_ingest(app) }
	if input.focus_lost {
		app.instr.prefix = 0
		if app.instr.dragging { _ = app_execute_command(app,Cmd_Instr{action=.Cancel}) }
	}
	if app.instr.touching {
		finish := input.mouse_left_dn || input.mouse_right_dn || input.mouse_middle_dn
		for ev in input.keys[:input.key_count] {
			if ev.vk != 0x10 && ev.vk != 0x11 && ev.vk != VK_MENU { finish = true }
		}
		if finish { _ = app_execute_command(app,Cmd_Instr{action=.Finish}) }
	}
	app_process_keyboard(app, input)
	if input.focus_lost && (app.offset_edit.active || app.offset_edit.scrubbing) {
		_ = app_execute_command(app,Cmd_Draw{action=.Offset_Distance,p={app.offset_edit.original,0}})
		app.offset_edit = {}
	}
	if app.offset_edit.active && input.mouse_left_dn && !rect_contains(app.offset_edit.rect,input.mouse_pos) {
		app.offset_edit.active = false
	}
	if app.fx.field != 0 && input.mouse_left_dn && !rect_contains(app.fx.rect,input.mouse_pos) { effect_commit_input(app) }
	if app.inspector_edit.field == .Label_Text && input.mouse_left_dn && !rect_contains(app.inspector_edit.text_rect,input.mouse_pos) {
		app_inspector_commit_edit(app)
	}
	if app.eagle.active && (input.focus_lost || !input.z_held) {
		_ = app_execute_command(app, Cmd_End_Eagle{cursor = input.mouse_pos, cancel = input.focus_lost})
	}
	if app.eagle.active {
		app.vec_panning, app.design_panning = false, false
	}
	// Drain keyboard & queued commands BEFORE building UI so Esc / S / Ctrl+F / A take effect on the exact same frame (0 delay!)
	_ = app_drain_commands(app)
	if app.instr.edit.mode != .None {
		instr_edit_input(app,input)
		input.mouse_left_dn,input.mouse_right_dn = false,false
	}

	overlay_open := app_is_overlay_modal(app)
	text_editing := app_is_text_editing(app)
	if !input.a_held {
		app.vec_align.suppressed_until_up = false
	}

	if app.vec_transform_active && app.vec_snap.stage == .Off && app.vec_original_mode != .Rotate && app.vec_transform_mode != .Spacing {
		app_set_vector_rotation(app, input.r_held || (input.a_held && !input.ctrl && !input.alt), input.mouse_pos)
	}

	release := app.draw.dragging && input.mouse_left_up
	if key := app.vec_mode_key; key != 0 {
		held := (key == 'G' && input.g_held) || (key == 'R' && input.r_held) || (key == 'S' && input.s_held) || (key == 'A' && input.a_held)
		if !held {
			release = timer_elapsed_ms(app.vec_mode_timer) >= 250
			app.vec_mode_key = 0
		}
	}
	// Apply navigation before generating the draw list so the final mouse event is visible.
	if !overlay_open && app.ui.has_vector_rect {
		in_vec := rect_contains(app.ui.vector_rect, input.mouse_pos) && !app.ui.mouse_over_ui
		w_select := app.draw.tool == .Off && input.w_held && !text_editing && !app.vec_transform_active && !app.vec_align.active && !app.vec_pattern.active
		if !app.eagle.active && !w_select && in_vec && input.mouse_wheel != 0 && (!app.vec_pattern.active || input.ctrl) {
			_ = app_execute_command(app, Cmd_Pan_Zoom_Vector{wheel_delta = input.mouse_wheel, has_zoom_pos = true, zoom_pos = input.mouse_pos})
		}
		if !app.eagle.active && in_vec && input.mouse_middle_dn { app.vec_panning = true }
		if app.vec_panning {
			app.vec_panning = input.mouse_middle
			if app.vec_panning && input.mouse_delta != {} {
				_ = app_execute_command(app, Cmd_Pan_Zoom_Vector{dpan_px = input.mouse_delta})
			}
		}
	}

	vec_modal_consumed_click := false
	snapping := app.vec_transform_active && app.vec_snap.stage != .Off
	if snapping {
		if input.mouse_right_dn || input.focus_lost { app_cancel_vector_transform(app) } else { app_update_snap(app,input) }
		vec_modal_consumed_click = input.mouse_left_dn || input.mouse_right_dn
	}
	// --- Move and rotate transforms in Vector Space ---
	if app.vec_transform_active && !snapping && app.vec_transform_mode != .Spacing {
		vec_modal_consumed_click = input.mouse_left_dn || input.mouse_right_dn
		if input.mouse_right_dn || input.focus_lost {
			app_cancel_vector_transform(app)
		} else if input.mouse_left_dn || release {
			if !app.vec_rot_align.active { app_update_vector_transform(app, input.mouse_pos, input.shift, false, free=input.ctrl) }
			app_confirm_vector_transform(app)
		} else if app.vec_transform_mode == .Rotate && input.a_held && !input.ctrl && !input.alt {
			if !app.vec_rot_align.active {
				app_begin_rot_edge_align(app)
			}
			app_update_rot_edge_align(app, input.mouse_pos)
		} else {
			if app.vec_rot_align.active {
				resume := app.vec_rot_align.resume_gpu
				app_end_rot_edge_align(app)
				app.preview.gpu_active = resume
			}
			navigating := app.vec_panning || (!app.eagle.active && input.mouse_wheel != 0)
			app_update_vector_transform(app, input.mouse_pos, input.shift, navigating, free=input.ctrl)
		}
	}

	// Update spacing before emitting geometry so guides and scale follow this frame's input.
	if app.vec_transform_active && app.vec_transform_mode == .Spacing {
		if input.mouse_right_dn {
			_ = app_execute_command(app, Cmd_Cancel_Spacing{})
			vec_modal_consumed_click = true
		} else {
			app_update_vector_transform(app, input.mouse_pos, input.shift, false, free=input.ctrl)
			if input.mouse_left_dn || release {
				app_confirm_vector_transform(app)
				vec_modal_consumed_click = true
			}
		}
	}
	// Hold-'A' Align Mode lifecycle (before app_build_ui for 0-frame guide/HUD latency)
	if app.vec_align.active {
		if overlay_open || text_editing || app.vec_transform_active || app.vec_pattern.active {
			app_cancel_vector_align(app, false)
		} else if input.mouse_right_dn {
			app_cancel_vector_align(app, true)
			vec_modal_consumed_click = true
		} else if input.mouse_left_dn {
			app_confirm_vector_align(app, true)
			vec_modal_consumed_click = true
		} else if release {
			app_update_vector_align(app, input.mouse_pos, input.e_held)
			app_confirm_vector_align(app, false)
		} else {
			app_update_vector_align(app, input.mouse_pos, input.e_held)
		}
	} else if (app.draw.tool == .Off || app.draw.tool == .Nodes) && input.a_held && !app.vec_align.suppressed_until_up && !input.ctrl && !input.alt &&
	          !overlay_open && !text_editing && !app.visual_mode && !app.vec_transform_active && !app.vec_pattern.active &&
	          app_vector_pane_active(app, input.mouse_pos) {
		app_begin_vector_align(app, input.mouse_pos, input.e_held)
		if app.vec_align.active {
			app.vec_mode_key = 'A'
			app.vec_mode_timer = timer_start()
			app_update_vector_align(app, input.mouse_pos, input.e_held)
		}
	}

	// 'T' Pattern Mode lifecycle (before app_build_ui for 0-frame ghost/HUD latency)
	if app.vec_pattern.active {
		if overlay_open || text_editing || app.vec_transform_active || app.vec_align.active {
			app_cancel_vector_pattern(app)
		} else if input.mouse_right_dn {
			app_cancel_vector_pattern(app)
			vec_modal_consumed_click = true
		} else if input.mouse_left_dn {
			app_confirm_vector_pattern(app)
			vec_modal_consumed_click = true
		} else {
			if input.mouse_wheel != 0 && !input.ctrl {
				step_cnt := (input.mouse_wheel > 0) ? 1 : -1
				app_pattern_adjust_count(app, step_cnt)
			}
			app_update_vector_pattern(app, input.mouse_pos, input.alt)
		}
	}

	vec2d_list := Vector_2D_Draw_List{verts = app_vector_vertices(app)}
	k3_frame_begin(&app.k3, app.allocator)

	app.hovered_body = max(u32)
	app.profiler.sample.input = timer_elapsed_ms(frame_timer)
	ui_timer := timer_start()
	app_build_ui(app, input, &vec2d_list, vec_modal_consumed_click)
	app.renderer.profile.ui_ms = timer_elapsed_ms(ui_timer)
	post_ui_timer := timer_start()

	if (app.ui.font_dirty || app.ui.font.unicode_dirty) && render_upload_font_atlas(&app.renderer, &app.ui.font) {
		app.ui.font.unicode_dirty = false
		app.ui.font_dirty = false
	}

	snap := app_get_snapshot(app)
	overlay_open = app_is_overlay_modal(app)
	text_editing = app_is_text_editing(app)
	vec_modal_active := app_is_vec_modal(app)
	if app.draw.tool != .Off || !input.w_held || overlay_open || text_editing || vec_modal_active {
		app.w_select.active = false
		app.w_select.radius_mode = false
	}

	// --- Vector Space 'W' Hierarchy/Radius Selection ---
	if !overlay_open && app.ui.has_vector_rect {
		vr := app.ui.vector_rect
		in_vec := rect_contains(vr, input.mouse_pos) && !app.ui.mouse_over_ui

		if app.draw.tool == .Off && input.w_held && in_vec && !text_editing && !vec_modal_active {
			if (!app.w_select.active || !app.w_select.in_vector) && app_selection(app).sel_cnt > 0 {
				app_w_select_begin_vector(app)
			}
			if input.mouse_wheel != 0 && app.w_select.active && app.w_select.in_vector {
				if app.w_select.radius_mode {
					app.w_select.radius_mm = clamp(app.w_select.radius_mm * math.pow(f64(1.18), f64(input.mouse_wheel)), 1.0, 50000.0)
					app_push_command(app, Cmd_Select_Radius{
						in_vector    = true,
						origin_2d_mm = app.w_select.vec_origin_mm,
						radius_mm    = app.w_select.radius_mm,
					})
				} else {
					app_push_command(app, Cmd_Hierarchy_Select_Step{in_vector = true, expand = input.mouse_wheel > 0})
				}
			}
		}
	}

	if app.instr.dragging && !app.instr.touching && !input.mouse_right && !input.mouse_middle {
		app_push_command(app,Cmd_Instr{action=.Finish})
	}
	// --- 3D Design Space Controls (RMB = Free Orbit, MMB = Pan, LMB = Pick / Box-Select, Ctrl/Shift+LMB = Additive, Ctrl+Box = Deselect) ---
	if !overlay_open && !vec_modal_active && !vec_modal_consumed_click && app.ui.has_design_rect {
		dr := app.ui.design_rect
		in_design := rect_contains(dr, input.mouse_pos) && !app.ui.mouse_over_ui

		if app.flat_face_select_active && in_design && snap != nil && app.renderer.initialized && !app.design_orbiting && !app.design_panning {
			rp_hov := app_build_render_params(app, nil, nil)
			new_hov := max(u32)
			if fid, hit := render_pick_face(&app.renderer, snap, rp_hov.cam, dr, i32(input.mouse_pos.x), i32(input.mouse_pos.y), rp_hov.curr_body_flags, true, rp_hov.poses); hit {
				if _,valid := flat_pick_side(snap,fid); valid {
					new_hov = fid
				}
			}
			if app.renderer.pick_pending {
				app.needs_redraw = true
			} else if new_hov != app.hovered_face {
				app.hovered_face = new_hov
				app.needs_redraw = true
			}
		} else if app.hovered_face != max(u32) {
			app.hovered_face = max(u32)
			app.needs_redraw = true
		}

		if input.w_held && in_design && !text_editing {
			if !app.w_select.active && app_selected_part_count(app) > 0 {
				app_w_select_begin(app)
			}
		}
		if in_design && !text_editing && !app.eagle.active && (input.touch_scroll != {} || input.touch_pan != {} || input.touch_zoom != 0) {
			instr_touch_camera(app,input,dr)
		}
		if in_design && input.mouse_wheel != 0 {
			if input.w_held && !text_editing {
				if !app.w_select.active && app_selected_part_count(app) > 0 {
					app_w_select_begin(app)
				}
				if app.w_select.active {
					if app.w_select.radius_mode {
						app.w_select.radius_mm = clamp(app.w_select.radius_mm * math.pow(f64(1.18), f64(input.mouse_wheel)), 1.0, 50000.0)
						app_push_command(app, Cmd_Select_Radius{origin_mm = app.w_select.origin_mm, radius_mm = app.w_select.radius_mm})
					} else {
						app_push_command(app, Cmd_Hierarchy_Select_Step{expand = input.mouse_wheel > 0})
					}
				}
			} else if !app.eagle.active {
				app_push_command(app, Cmd_Zoom_Camera{wheel_delta = input.mouse_wheel})
			}
		}
		if app.studio == .Instructions && snap != nil && in_design && (input.mouse_right_dn || input.mouse_middle_dn) {
			app_push_command(app,Cmd_Instr{action=.Begin})
		}
		if in_design && (input.mouse_right_dn || (input.mouse_middle_dn && input.shift)) { app.design_orbiting = true }
		if app.design_orbiting {
			if input.mouse_right || (input.mouse_middle && input.shift) {
				if input.mouse_delta.x != 0 || input.mouse_delta.y != 0 {
					c := rect_center(dr)
					r_lim := f32(0.42) * min(rect_width(dr), rect_height(dr))
					prev := input.mouse_pos - input.mouse_delta
					if math.hypot(prev.x - c.x, prev.y - c.y) > r_lim {
						a_prev := math.atan2(prev.y - c.y, prev.x - c.x)
						a_cur := math.atan2(input.mouse_pos.y - c.y, input.mouse_pos.x - c.x)
						droll := a_cur - a_prev
						if droll > math.PI  { droll -= 2.0 * math.PI }
						if droll < -math.PI { droll += 2.0 * math.PI }
						app_push_command(app, Cmd_Orbit_Camera{droll = droll})
					} else {
						app_push_command(app, Cmd_Orbit_Camera{dyaw = -input.mouse_delta.x * 0.008, dpitch = input.mouse_delta.y * 0.008})
					}
				}
			} else {
				app.design_orbiting = false
			}
		}
		if !app.eagle.active && in_design && input.mouse_middle_dn && !input.shift { app.design_panning = true }
		if app.design_panning {
			if input.mouse_middle {
				if input.mouse_delta.x != 0 || input.mouse_delta.y != 0 {
					app_push_command(app, Cmd_Pan_Camera{dx_px = input.mouse_delta.x, dy_px = input.mouse_delta.y, vp_h = rect_height(dr)})
				}
			} else {
				app.design_panning = false
			}
		}
		if !app.slot_mode && in_design && input.mouse_left_dn {
			app.design_lmb_down = true
			app.design_lmb_pos = input.mouse_pos
		}
		if app.design_lmb_down {
			delta := input.mouse_pos - app.design_lmb_pos
			moved := math.abs(delta.x) > 4 || math.abs(delta.y) > 4
			if input.mouse_left && moved && !app.flat_face_select_active {
				app.ui.box_select = UI_Box_Select{active = true, in_vector = false, start_pos = app.design_lmb_pos, end_pos = input.mouse_pos}
			}
			if input.mouse_left_up {
				if app.ui.box_select.active && !app.ui.box_select.in_vector {
					app_push_command(app, Cmd_Box_Select{
						in_vector = false,
						start_pos = app.ui.box_select.start_pos,
						end_pos   = input.mouse_pos,
						additive  = input.shift && !input.ctrl,
						deselect  = input.ctrl,
					})
					app.ui.box_select.active = false
				} else if app.flat_face_select_active {
					if snap != nil {
						rp_tmp := app_build_render_params(app, nil, nil)
						if fid, hit := render_pick_face(&app.renderer, snap, rp_tmp.cam, dr, i32(input.mouse_pos.x), i32(input.mouse_pos.y), rp_tmp.curr_body_flags, false, rp_tmp.poses); hit {
							app_push_command(app, Cmd_Set_Flat_Face{item_id = FLAT_ITEM_NONE, face_id = fid})
						}
					}
				} else if snap != nil {
					rp_tmp := app_build_render_params(app, nil, nil)
					if fid, hit := render_pick_face(&app.renderer, snap, rp_tmp.cam, dr, i32(input.mouse_pos.x), i32(input.mouse_pos.y), rp_tmp.curr_body_flags, false, rp_tmp.poses); hit {
						if int(fid) < len(snap.model.faces) {
							picked_bid := snap.model.faces[fid].body_id
							if app.diff.relink_active && app.diff.relink_pick_3d {
								picked_ci := (int(picked_bid) < len(snap.model.bodies)) ? snap.model.bodies[picked_bid].component_idx : max(u32)
								app_push_command(app, Cmd_Resolve_Diff_Relink{
									change_idx      = app.diff.relink_change_idx,
									target_comp_idx = picked_ci,
									target_body_id  = picked_bid,
								})
							} else {
								app_push_command(app, Cmd_Select_Part{body_id = picked_bid, additive = input.ctrl || input.shift})
							}
						}
					} else if !input.ctrl && !input.shift && !(app.diff.relink_active && app.diff.relink_pick_3d) {
						app_push_command(app, Cmd_Clear_Selection{})
					}
				}
				app.design_lmb_down = false
			}
		}
	} else if app.hovered_face != max(u32) {
		app.hovered_face = max(u32)
		app.needs_redraw = true
	}

	// A short swipe can deliver its last movement and release in the same frame.
	if input.touch_end && app.instr.touching { _ = app_execute_command(app,Cmd_Instr{action=.Finish}) }

	// Drain commands emitted during UI widgets / mouse picking and request an immediate redraw if anything mutated
	app.profiler.sample.post_ui = timer_elapsed_ms(post_ui_timer)
	command_timer := timer_start()
	late_commands := app_drain_commands(app) > 0
	app.profiler.sample.commands = timer_elapsed_ms(command_timer)
	if late_commands {
		app.needs_redraw = true
	}
	// The pending upload predates mouse commands. Preserve any cache invalidation they issued.
	invalidate_vectors := late_commands && !app.renderer.vectors_valid

	params_timer := timer_start()
	rp := app_build_render_params(app, &vec2d_list, &app.ui.draw_list)
	app.profiler.sample.params = timer_elapsed_ms(params_timer)
	if app.renderer.initialized {
		render_draw_frame(&app.renderer, &rp)
	} else if !app.headless && app_empty_workspace(app) {
		win32_draw_empty(app, &vec2d_list)
	}
	if invalidate_vectors { app.renderer.vectors_valid = false }

	app.last_frame_ms = timer_elapsed_ms(frame_timer)
	profile_record(app, input, vec2d_list.reuse)
	// Late commands may still reference the old streams until submission.
	if app.release_workspace && !app_is_loading(app) {
		if app_empty_workspace(app) { app_release_workspace(app) }
		app.release_workspace = false
	}
}

// --- CLI Entry Point ---

startup: struct {
	start: Timer,
	enabled, benchmark: bool,
	count: int,
	names: [32]string,
	ms: [32]f64,
	memory: [32]windows.PROCESS_MEMORY_COUNTERS_EX,
	blobs, mapped, snapshots, undo, ui, targets: int,
	worker_reserved, worker_committed: uint,
}

startup_mark :: proc(name: string) {
	if !startup.enabled || startup.count >= len(startup.ms) { return }
	i := startup.count
	startup.ms[i] = timer_elapsed_ms(startup.start)
	startup.names[i] = name
	m := &startup.memory[i]
	m.cb = size_of(m^)
	windows.GetProcessMemoryInfo(windows.GetCurrentProcess(), &m.counter, m.cb)
	startup.count += 1
}

// Sample only at a quiescent benchmark boundary, never in the frame loop.
startup_footprint :: proc(app: ^App_State) {
	if !startup.enabled { return }
	for b in app.brep_blobs {
		if b.mapped { startup.mapped += len(b.bytes) } else { startup.blobs += len(b.bytes) }
	}
	if worker_pool_active_job(&app.pool) == .None {
		for &lane in app.pool.lanes[:app.pool.lane_count] {
			for &sc in lane.scratch {
				for block := sc.curr_block; block != nil; block = block.prev {
					startup.worker_reserved += block.reserved
					startup.worker_committed += block.committed
				}
			}
		}
	}
	for s in ([2]^Render_Snapshot{app_get_snapshot(app), app.prev_snapshot}) {
		if s != nil { startup.snapshots += int(s.arena.total_used) }
	}
	for e in app.undo_stack { startup.undo += len(e.items)*size_of(Packed_Flat_Item) + len(e.deltas)*size_of(Undo_Delta_Slot) }
	startup.ui = cap(app.vector_vertices)*size_of(Vector_2D_Vertex) + int(app.ui.persist_arena.total_used + app.ui.frame_arena.total_used) + cap(app.ui.draw_storage)*size_of(UI_Quad)
	r := &app.renderer
	pixels := int(r.width)*int(r.height)
	if r.msaa_color_tex != nil { startup.targets += pixels*4*int(MSAA_SAMPLE_COUNT) }
	if r.msaa_depth_tex != nil { startup.targets += pixels*5*int(MSAA_SAMPLE_COUNT) }
	if r.pick_tex != nil { startup.targets += 8 }
}

startup_report :: proc() -> bool {
	sb: strings.Builder
	strings.builder_init(&sb, context.temp_allocator)
	fmt.sbprintln(&sb, "stage,elapsed_ms,private_bytes,resident_bytes,peak_private,peak_resident,owned_blobs,snapshot_used,undo_items,ui_bytes,target_bytes,mapped_blobs,worker_reserved,worker_committed")
	for i in 0..<startup.count {
		m := startup.memory[i]
		fmt.sbprintf(&sb, "%s,%.4f,%d,%d,%d,%d", startup.names[i], startup.ms[i], m.PrivateUsage, m.WorkingSetSize, m.PeakPagefileUsage, m.PeakWorkingSetSize)
		if i == startup.count-1 {
			fmt.sbprintf(&sb, ",%d,%d,%d,%d,%d,%d,%d,%d\n", startup.blobs, startup.snapshots, startup.undo, startup.ui, startup.targets, startup.mapped, startup.worker_reserved, startup.worker_committed)
		} else {
			fmt.sbprintln(&sb, ",,,,,,,,")
		}
	}
	return os.write_entire_file(".build/startup.csv", transmute([]u8)strings.to_string(sb)) == nil
}

main :: proc() {
	startup.start = timer_start()
	context.assertion_failure_proc = diag_assertion_failure_proc
	args := os.args
	headless_script := ""
	dump_state_path := ""
	out_dir := ".build/out"
	log_dir := ""
	crash_dir := ""
	log_level := Log_Level.Info
	no_file_log := false
	port := DEFAULT_SERVER_PORT
	serve_only := false
	initial_project_path := ""

	for i := 1; i < len(args); i += 1 {
		arg := args[i]
		if arg == "--headless" && i + 1 < len(args) {
			i += 1
			headless_script = args[i]
		} else if arg == "--dump-state" && i + 1 < len(args) {
			i += 1
			dump_state_path = args[i]
		} else if arg == "--out-dir" && i + 1 < len(args) {
			i += 1
			out_dir = args[i]
		} else if arg == "--log-dir" && i + 1 < len(args) {
			i += 1
			log_dir = args[i]
		} else if arg == "--crash-dir" && i + 1 < len(args) {
			i += 1
			crash_dir = args[i]
		} else if arg == "--log-level" && i + 1 < len(args) {
			i += 1
			if lv, ok := diag_parse_level(args[i]); ok { log_level = lv }
		} else if arg == "--no-file-log" {
			no_file_log = true
		} else if arg == "--port" && i + 1 < len(args) {
			i += 1
			if p, ok := strconv.parse_int(args[i]); ok && p >= 0 && p <= 65535 { port = u16(p) }
		} else if arg == "--startup-profile" || arg == "--startup-benchmark" {
			startup.enabled = true
			startup.benchmark = arg == "--startup-benchmark"
		} else if arg == "--serve-only" {
			serve_only = true
		} else if arg == "--help" || arg == "-h" {
			fmt.println("Usage: PlyPilot.exe [PROJECT.plyp] [--startup-profile | --startup-benchmark] [--port PORT] [--log-dir DIR] [--crash-dir DIR] [--log-level debug|info|warn|error] [--no-file-log] [--headless SCRIPT.cmd --dump-state STATE.json --out-dir DIR]")
			os.exit(0)
		} else if !strings.has_prefix(arg, "-") && strings.has_suffix(strings.to_lower(arg, context.temp_allocator), ".plyp") {
			initial_project_path = arg
		}
	}

	is_headless := len(headless_script) > 0
	diag_init(Diag_Config{
		log_dir               = log_dir,
		crash_dir             = crash_dir,
		min_level             = log_level,
		file_enabled          = !no_file_log && !startup.benchmark && (!is_headless || len(log_dir) > 0),
		stderr_enabled        = true,
		install_crash_handler = true,
	})
	defer diag_shutdown()

	if is_headless {
		code := run_headless_cli(headless_script, dump_state_path, out_dir)
		diag_shutdown()
		os.exit(code)
	}

	if serve_only {
		srv: Ingest_Server
		if !ingest_server_start(&srv, port) { diag_shutdown(); os.exit(1) }
		for {
			if snap, ok := ingest_server_take_pending(&srv); ok {
				snapshot_destroy(snap, srv.allocator)
			}
			sync.cpu_relax()
		}
	}

	when ODIN_OS == .Windows {
		startup_mark("arguments")
		code := run_gui_app(port, initial_project_path)
		if startup.count > 0 && !startup_report() { code = 1 }
		diag_shutdown()
		os.exit(code)
	} else {
		fmt.eprintln("GUI mode is Windows-only; use --headless.")
		diag_shutdown()
		os.exit(1)
	}
}
