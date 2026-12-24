package main

import "core:fmt"
import "core:os"
import d3d11 "vendor:directx/d3d11"
import d3dc "vendor:directx/d3d_compiler"

compile :: proc(name, source: string, entry, target: cstring) {
	blob, errors: ^d3d11.IBlob
	hr := d3dc.Compile(raw_data(source), len(source), nil, nil, nil, entry, target, 0, 0, &blob, &errors)
	if errors != nil {
		msg := cast([^]u8)errors->GetBufferPointer()
		fmt.eprintln(name, string(msg[:errors->GetBufferSize()]))
		errors->Release()
	}
	if hr < 0 || blob == nil { os.exit(1) }
	defer blob->Release()
	data := cast([^]u8)blob->GetBufferPointer()
	path := fmt.tprintf(".build/shaders/%s.cso", name)
	if err := os.write_entire_file(path, data[:blob->GetBufferSize()]); err != nil {
		fmt.eprintln(path, err)
		os.exit(1)
	}
}

main :: proc() {
	compile("board_vs", BOARD_SHADER, "board_vs", "vs_5_0")
	compile("board_ps", BOARD_SHADER, "board_ps", "ps_5_0")
	compile("board_erase", BOARD_SHADER, "board_erase", "ps_5_0")
	compile("board_resolve", BOARD_SHADER, "board_resolve", "ps_5_0")
	compile("ui_vs_blob", UI_SHADER_HLSL, "vs_main", "vs_5_0")
	compile("ui_ps_blob", UI_SHADER_HLSL, "ps_main", "ps_5_0")
	compile("glass_x", UI_SHADER_HLSL, "glass_x", "ps_5_0")
	compile("glass_y", UI_SHADER_HLSL, "glass_y", "ps_5_0")
	compile("board_dim", BOARD_SHADER, "board_dim", "ps_5_0")
	compile("paper_blob", SSAO_SHADER_HLSL, "clear_paper", "ps_5_0")
	compile("canvas_blob", SSAO_SHADER_HLSL, "canvas_grid", "ps_5_0")
	compile("ssao_vs_blob", SSAO_SHADER_HLSL, "vs_main", "vs_5_0")
	compile("ssao_ps_blob", SSAO_SHADER_HLSL, "ps_main", "ps_5_0")
	compile("out_vs_blob", OUTLINE_SHADER_HLSL, "vs_main", "vs_5_0")
	compile("out_ps_blob", OUTLINE_SHADER_HLSL, "ps_main", "ps_5_0")
	compile("v2_vs_blob", VECTOR_2D_SHADER_HLSL, "vs_main", "vs_5_0")
	compile("batch", VECTOR_2D_SHADER_HLSL, "vs_batch", "vs_5_0")
	compile("v2_ps_blob", VECTOR_2D_SHADER_HLSL, "ps_main", "ps_5_0")
	compile("mesh_vs_blob", BREP_MESH_SHADER_HLSL, "vs_main", "vs_5_0")
	compile("mesh_ps_blob", BREP_MESH_SHADER_HLSL, "ps_main", "ps_5_0")
	compile("pick_vs_blob", BREP_PICK_SHADER_HLSL, "vs_main", "vs_5_0")
	compile("crossing_ps_blob", BREP_PICK_SHADER_HLSL, "ps_crossing", "ps_5_0")
	compile("pick_ps_blob", BREP_PICK_SHADER_HLSL, "ps_main", "ps_5_0")
	compile("edge_vs_blob", BREP_EDGE_SHADER_HLSL, "vs_main", "vs_5_0")
	compile("edge_ps_blob", BREP_EDGE_SHADER_HLSL, "ps_main", "ps_5_0")
	compile("k3_fill_vs", K3_SHADER_HLSL, "vs_fill", "vs_5_0")
	compile("k3_cover_vs", K3_SHADER_HLSL, "vs_cover", "vs_5_0")
	compile("k3_cover_ps", K3_SHADER_HLSL, "ps_cover", "ps_5_0")
	compile("k3_ribbon_vs", K3_SHADER_HLSL, "vs_ribbon", "vs_5_0")
	compile("k3_ribbon_ps", K3_SHADER_HLSL, "ps_ribbon", "ps_5_0")
	compile("k3_stroke_vs", K3_SHADER_HLSL, "vs_stroke", "vs_5_0")
	compile("k3_stroke_ps", K3_SHADER_HLSL, "ps_stroke", "ps_5_0")
}
