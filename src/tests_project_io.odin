package main

import "base:runtime"
import "core:mem"
import "core:fmt"
import "core:time"
import "core:testing"
import "core:os"

when #config(IO_PROFILE,false) {
	@(test)
	project_io_profile :: proc(t: ^testing.T) { measure_project_io(t) }
}

measure_project_io :: proc(t: ^testing.T) {
	context.allocator = runtime.heap_allocator()
	elapsed :: proc(start: time.Tick) -> f64 { return time.duration_milliseconds(time.tick_since(start)) }
	for path in ([]string{"tests/golden/offset-objects.plyp",".build/history-scale.plyp",".build/out/guided/current/guided-copy.plyp",".build/recover354/active.plyp"}) {
		if !os.exists(path) { fmt.println("Skipping missing fixture",path); continue }
		dest := ".build/project-io-probe.plyp"
		_ = os.remove(dest)
		defer _ = os.remove(dest)
		defer _ = os.remove(".build/project-io-probe.plyp.bak")
		for trial in 0..<11 {
			defer free_all(context.temp_allocator)
			a := new(App_State)
			defer free(a)
			if !testing.expect(t,app_init(a,false,0,nil,nil,".",context.allocator)) { return }
			defer app_destroy(a)
			start := time.tick_now()
			if !testing.expect(t,app_execute_command(a,Cmd_Load_Project{path=path})) { return }
			app_wait_idle(a)
			analysis,tess := a.async_load.analysis_ms,a.async_load.tessellation_ms
			at := time.tick_now()
			app_consume_async_load(a)
			publish := elapsed(at)
			open := elapsed(start)
			if !testing.expect(t,a.project_path_len > 0) { return }
			app_wait_idle(a)
			if trial == 0 {
				fmt.printf("Fixture %s items=%d curves=%d views=%d versions=%d overrides=%d\n",path,len(a.vector_space.items),len(a.vector_space.curves),len(a.instr.views),len(a.versions.ids),len(a.instr.overrides))
			}
			start = time.tick_now()
			if !testing.expect(t,app_execute_command(a,Cmd_Save_Project{path=dest})) { return }
			dispatch := elapsed(start)
			at = time.tick_now()
			testing.expect(t,app_execute_command(a,Cmd_Create_Version{label="during",trigger=.Manual_Checkpoint}))
			edit := elapsed(at)
			app_wait_idle(a)
			durable := elapsed(start)
			testing.expect(t,a.async_save.result_ok)
			at = time.tick_now()
			app_consume_async_save(a)
			finish := elapsed(at)
			if trial == 10 { project_verify_fixture(a,t,dest) }
			fmt.printf("IO %s %d %.3f %.3f %.3f %.3f %.3f %.3f %.3f %.3f\n",path,trial,open,publish,dispatch,edit,finish,durable,analysis,tess)
		}
	}
}

@(test)
project_override_directory :: proc(t: ^testing.T) {
	sp: String_Pool
	str_pool_init(&sp)
	defer str_pool_destroy(&sp)
	defer free_all(context.temp_allocator)
	items: [OVERRIDES_PER_BLOCK*2+3]Instr_Override
	for &o,i in items { o.key,o.view = u64(i+1),u32(i) }
	id := instr_pack_overrides(&sp,items[:],0)
	marks := make([]bool,len(sp.hashes),context.temp_allocator)
	dst := make([dynamic]Instr_Override)
	defer delete(dst)
	if !testing.expect(t,instr_override_blocks(&sp,id,nil,marks) && instr_override_blocks(&sp,id,&dst,nil)) { return }
	testing.expect(t,mem.compare(mem.slice_to_bytes(items[:]),mem.slice_to_bytes(dst[:])) == 0)
	keys: [3]u32
	mem.copy(&keys,raw_data(str_pool_get(&sp,id)),size_of(keys))
	for key in keys { testing.expect(t,marks[key-1]) }
	for invalid in ([4]u32{0,max(u32),keys[2],str_pool_intern(&sp,"bad")}) {
		bad := [2]u32{invalid,keys[0]}
		dir := str_pool_intern(&sp,string(mem.slice_to_bytes(bad[:])))
		testing.expect(t,!instr_override_blocks(&sp,dir,nil,nil))
		testing.expect(t,!instr_override_blocks(&sp,dir,&dst,nil))
		testing.expect_value(t,len(dst),len(items))
	}
}

@(test)
project_queued_generations :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	a: App_State
	if !testing.expect(t,app_init(&a,true,1)) { return }
	defer app_destroy(&a)
	path := ".build/queued-first.plyp"
	second := ".build/queued-second.plyp"
	defer for file in ([]string{path,second,".build/queued-first.plyp.bak",".build/queued-second.plyp.bak"}) { _ = os.remove(file) }
	if !testing.expect(t,app_execute_command(&a,Cmd_Load_Sample{"cabinet_v1"})) { return }
	a.headless = false
	write :: proc(a: ^App_State,t: ^testing.T,path: string) {
		testing.expect(t,app_execute_command(a,Cmd_Save_Project{path=path}))
	}
	move :: proc(a: ^App_State,x: f64) {
		a.vector_space.items[0].pos_mm.x = x
		app_push_undo_snapshot(a)
	}
	move(&a,11)
	write(&a,t,path)
	write(&a,t,path)
	testing.expect_value(t,len(a.versions.ids),1)
	move(&a,20)
	write(&a,t,"")
	move(&a,22)
	write(&a,t,"")
	move(&a,33)
	write(&a,t,second)
	move(&a,44)
	for i in 0..<3 {
		testing.expect(t,!app_ready_to_close(&a))
		app_wait_idle(&a)
		if !testing.expect(t,a.async_save.result_ok) { return }
		app_consume_async_save(&a)
		testing.expect(t,app_project_is_dirty(&a))
		testing.expect_value(t,app_get_project_path(&a),i == 2 ? second : path)
	}
	testing.expect_value(t,a.vector_space.items[0].pos_mm.x,44.0)
	for file,i in ([]string{".build/queued-first.plyp.bak",path,second}) {
		if !testing.expect(t,app_load_project(&a,{path=file})) { return }
		app_wait_idle(&a)
		app_consume_async_load(&a)
		testing.expect_value(t,a.vector_space.items[0].pos_mm.x,11*f64(i+1))
		testing.expect_value(t,len(a.versions.ids),i == 0 ? 1 : i+2)
	}
	// Replace the mapped destination twice, including its hard-linked backup.
	for i in 0..<2 {
		move(&a,50+f64(i))
		write(&a,t,second)
		app_wait_idle(&a)
		testing.expect(t,a.async_save.result_ok)
		app_consume_async_save(&a)
	}
	testing.expect(t,app_ready_to_close(&a))
}

@(test)
project_supersede_and_cancel :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	a: App_State
	if !testing.expect(t,app_init(&a,true,1)) { return }
	defer app_destroy(&a)
	if !testing.expect(t,app_execute_command(&a,Cmd_Load_Sample{"cabinet_v1"})) { return }
	const_path := ".build/switch-target.plyp"
	defer _ = os.remove(const_path)
	defer _ = os.remove(".build/switch-target.plyp.bak")
	if !testing.expect(t,app_save_project(&a,{path=const_path})) { return }
	a.headless = false
	old := app_get_snapshot(&a)
	dialogs := 0
	a.dialog_ctx = &dialogs
	a.open_dialog_fn = proc(ctx: rawptr,path: string,_: mem.Allocator) -> (string,bool) {
		(^int)(ctx)^ += 1
		return path,true
	}
	app_gui_frame(&a,{viewport_w=800,viewport_h=600,dt=0.016,key_count=1,keys={0={vk='O',ctrl=true}}})
	a.dialog_ctx,a.open_dialog_fn = nil,nil
	if !testing.expect(t,dialogs == 1 && a.async_load.project_loading) { return }
	testing.expect(t,!app_execute_command(&a,Cmd_Add_Sheet{}))
	testing.expect(t,!app_execute_command(&a,Cmd_Save_Project{}))
	project_cancel_open(&a)
	app_wait_idle(&a)
	app_consume_async_load(&a)
	testing.expect(t,app_get_snapshot(&a) == old)
	if !testing.expect(t,app_load_project(&a,{path=const_path})) { return }
	app_wait_idle(&a)
	testing.expect(t,a.async_load.preview != nil)
	for path in ([]string{".build/does-not-exist.plyp","tests/golden/offset-objects.plyp"}) {
		testing.expect(t,app_execute_command(&a,Cmd_Load_Project{path=path}))
	}
	app_consume_async_load(&a)
	testing.expect(t,app_get_snapshot(&a) == old && a.async_load.in_flight)
	app_wait_idle(&a)
	app_consume_async_load(&a)
	testing.expect(t,app_get_snapshot(&a) == nil && len(a.vector_space.curves) > 0)
}

// Outside the timed interval. Exercise publication over an existing project,
// compare the saved step and masks, then edit, undo and check out the version.
project_verify_fixture :: proc(a: ^App_State,t: ^testing.T,path: string) {
	pixels :: proc(a: ^App_State,t: ^testing.T) -> u64 {
		if a.snapshot == nil { return 0 }
		if !a.renderer.initialized && !testing.expect(t,render_init_headless(&a.renderer,640,400)) { return 0 }
		a.ui.design_rect,a.ui.has_design_rect = {0,0,640,400},true
		p := app_build_render_params(a,nil,nil)
		render_draw_frame(&a.renderer,&p)
		data := make([]u8,640*400*3,context.temp_allocator)
		testing.expect(t,render_read_image(&a.renderer,"","",data))
		return hash_bytes_simd(data)
	}
	svg,ok := export_vector_space_svg(&a.vector_space)
	image := pixels(a,t)
	mask := hash_bytes_simd(mem.slice_to_bytes(a.hidden_parts))
	overrides := hash_bytes_simd(mem.slice_to_bytes(a.instr.overrides[:]))
	saved := a.saved_entry_gen
	testing.expect(t,saved != 0)
	if !testing.expect(t,app_execute_command(a,Cmd_Load_Project{path=path})) { return }
	app_wait_idle(a)
	if !testing.expect(t,a.async_load.result_ok) { return }
	app_consume_async_load(a)
	app_wait_idle(a)
	testing.expect_value(t,pixels(a,t),image)
	testing.expect_value(t,hash_bytes_simd(mem.slice_to_bytes(a.hidden_parts)),mask)
	testing.expect_value(t,hash_bytes_simd(mem.slice_to_bytes(a.instr.overrides[:])),overrides)
	reopened,again := export_vector_space_svg(&a.vector_space)
	testing.expect(t,ok && again && reopened == svg)
	version := a.versions.active_id
	before := len(a.vector_space.items)
	if !testing.expect(t,app_execute_command(a,Cmd_Add_Sheet{size_mm={500,250}})) { return }
	testing.expect(t,app_execute_command(a,Cmd_Undo{}))
	testing.expect_value(t,len(a.vector_space.items),before)
	testing.expect(t,app_execute_command(a,Cmd_Restore_Version{version}))
	testing.expect_value(t,pixels(a,t),image)
	restored,valid := export_vector_space_svg(&a.vector_space)
	testing.expect(t,valid && restored == svg)
	fmt.printf("Verified v%d, %d SVG bytes, pixel hash %x\n",version,len(svg),image)
}

@(test)
project_truncated_recovery :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	a: App_State
	if !testing.expect(t,app_init(&a,true,1)) { return }
	defer app_destroy(&a)
	path := ".build/interrupted-io.plyp"
	backup := ".build/interrupted-io.plyp.bak"
	defer _ = os.remove(path)
	defer _ = os.remove(backup)
	if !testing.expect(t,app_execute_command(&a,Cmd_Load_Sample{"cabinet_v1"})) { return }
	for x in 1..=2 {
		a.vector_space.items[0].pos_mm.x = f64(x)
		app_push_undo_snapshot(&a)
		if !testing.expect(t,app_save_project(&a,{path=path})) { return }
	}
	data,err := os.read_entire_file(path,context.temp_allocator)
	if !testing.expect(t,err == nil && len(data)>1) { return }
	// Simulate a truncated destination. A subsequent replacement must
	// leave the earlier, independently readable backup intact.
	if !testing.expect(t,project_write_atomic(path,data[:len(data)/2]) == nil) { return }
	testing.expect(t,!app_load_project(&a,{path=path}))
	testing.expect_value(t,a.vector_space.items[0].pos_mm.x,2.0)
	if !testing.expect(t,app_save_project(&a,{path=path})) { return }
	if !testing.expect(t,app_load_project(&a,{path=backup})) { return }
	testing.expect_value(t,a.vector_space.items[0].pos_mm.x,1.0)
}
