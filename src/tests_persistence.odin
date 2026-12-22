package main

import "core:testing"
import "core:os"
import "core:sys/windows"

@(test)
test_project_large_sections :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,1)) { return }
	defer app_destroy(&app)
	path := ".build/large-sections.plyp"
	defer _ = os.remove(path)
	vs := &app.vector_space
	v := &app.versions
	clear(&vs.items)
	payload := make([]u8,64*1024*1024+1)
	payload[len(payload)-1] = 42
	name := str_pool_intern(&vs.str_pool,string(payload))
	delete(payload)
	append(&vs.items,Flat_Item{kind=.Group,id=1})
	// Repeated ordered references exercise the aggregate limit without
	// requiring hundreds of megabytes of duplicate geometry in the fixture.
	for i in 0 ..< 41 {
		_ = app_create_version_entry(&app,.Manual_Checkpoint,"large")
		resize(&v.refs,len(v.refs)+99_999)
		v.item_counts[i] = 100_000
		v.label_str_ids[i] = name
	}
	if !testing.expect(t,app_save_project(&app,{path=path})) { return }
	if !testing.expect(t,app_load_project(&app,{path=path})) { return }
	testing.expect_value(t,len(v.refs),4_100_001)
	testing.expect_value(t,len(v.rows),1)
	value := str_pool_get(&vs.str_pool,v.label_str_ids[0])
	testing.expect(t,len(value)==64*1024*1024+1 && value[len(value)-1]==42)
}

@(test)
test_project_long_instruction_session :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,1)) { return }
	defer app_destroy(&app)
	path := ".build/session.plyp"
	defer _ = os.remove(path)
	defer _ = os.remove(".build/session.plyp.bak")
	if !testing.expect(t,app_execute_command(&app,Cmd_Load_Sample{"fusion_v1"})) { return }
	s := &app.instr
	for i in 1 ..= 3826 { instr_append_override(s,{key=u64(i)}) }
	app_push_undo_snapshot(&app)
	first := len(app.vector_space.str_pool.bytes)
	for i in 1 ..= 300 {
		s.overrides[17].move.x = f64(i)
		app_push_undo_snapshot(&app)
		if i%50 != 0 { continue }
		if !testing.expect(t,app_execute_command(&app,Cmd_Undo{})) { return }
		testing.expect_value(t,s.overrides[17].move.x,f64(i-1))
		if !testing.expect(t,app_save_project(&app,{path=path})) { return }
		if !testing.expect(t,app_execute_command(&app,Cmd_Redo{})) { return }
		testing.expect_value(t,s.overrides[17].move.x,f64(i))
		if i == 50 { testing.expect(t,len(app.vector_space.str_pool.bytes)-first < 50*size_of(Instr_Override)*64) }
		if !testing.expect(t,app_load_project(&app,{path=path})) { return }
		testing.expect_value(t,s.overrides[17].move.x,f64(i-1))
		if i == 100 { testing.expect(t,app_execute_command(&app,Cmd_Load_Sample{"fusion_v2"})) }
	}
	if !testing.expect(t,app_execute_command(&app,Cmd_Restore_Version{version_id=1})) { return }
	testing.expect_value(t,s.overrides[17].move.x,49.0)
	if !testing.expect(t,app_save_project(&app,{path=path})) { return }
	if !testing.expect(t,app_load_project(&app,{path=path})) { return }
	testing.expect_value(t,app.versions.parent_ids[len(app.versions.ids)-1],u32(1))
	testing.expect_value(t,s.overrides[17].move.x,49.0)
	if !testing.expect(t,app_load_project(&app,{path=".build/session.plyp.bak"})) { return }
	testing.expect_value(t,s.overrides[17].move.x,299.0)
}

@(test)
test_project_sections_and_locked_destination :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,1)) { return }
	defer app_destroy(&app)
	path := ".build/locked.plyp"
	defer _ = os.remove(path)
	defer _ = os.remove(".build/locked.plyp.bak")
	if !testing.expect(t,app_save_project(&app,{path=path})) { return }
	data,err := os.read_entire_file(path,context.temp_allocator)
	if !testing.expect(t,err==nil) { return }
	h := (^PLYP2_Header)(raw_data(data))
	vs: Vector_Space_State
	vector_space_init(&vs,context.allocator)
	defer vector_space_destroy(&vs)
	v: Version_Store
	version_store_init(&v)
	defer version_store_destroy(&v)
	for offset in ([5]int{int(h.string_pool_offset),int(h.proj_pool_offset)+4,int(h.scene_offset)+size_of(Version_Meta),int(h.versions_offset)+12,int(h.blobs_offset+h.blobs_size)+size_of(PLYP_Layout)}) {
		ptr := (^u32)(&data[offset])
		original := ptr^
		ptr^ = max(u32)
		res,ok := plyp_parse_and_unpack(data,&vs,&v)
		if ok { delete(res.blobs) }
		testing.expect(t,!ok)
		ptr^ = original
	}
	app_push_undo_snapshot(&app)
	lock := windows.CreateFileW(windows.utf8_to_wstring(path,context.temp_allocator),windows.GENERIC_READ,windows.FILE_SHARE_READ,nil,windows.OPEN_EXISTING,windows.FILE_ATTRIBUTE_NORMAL,nil)
	if !testing.expect(t,lock != windows.INVALID_HANDLE_VALUE) { return }
	testing.expect(t,!app_save_project(&app,{path=path}))
	windows.CloseHandle(lock)
	testing.expect(t,app_project_is_dirty(&app))
	after,read_err := os.read_entire_file(path,context.temp_allocator)
	testing.expect(t,read_err == nil && string(after) == string(data))
	testing.expect(t,app_load_project(&app,{path=path}))
	testing.expect_value(t,len(app.versions.ids),1)
}

@(test)
test_stale_version_effect_targets :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,1)) { return }
	defer app_destroy(&app)
	vs := &app.vector_space
	for cmd in ([]Command{Cmd_Load_Sample{name="notches"},Cmd_Select_All_Parts{},Cmd_Send_Flat{},Cmd_Clear_Selection{}}) {
		if !testing.expect(t,app_execute_command(&app,cmd)) { return }
	}
	testing.expect(t,effect_script(&app,{"add_joint_set"}))
	testing.expect(t,effect_script(&app,{"fill_joints","1"}))
	d := effect_read(vs,vs.effect_id)
	if !testing.expect(t,len(d.corners)>0) { return }
	d.corners[0].key.point.x += 10
	effect_save(vs,&d)
	old := vs.effect_id
	id := app_create_version_entry(&app,.Manual_Checkpoint,"stale corner")
	items := app_pack_live_items(vs,context.temp_allocator)
	testing.expect(t,!effect_verify(vs))
	testing.expect(t,app_restore_version(&app,{version_id=id}))
	testing.expect(t,effect_verify(vs) && vs.effect_id != old)
	testing.expect_value(t,effect_meta_id(app.versions.metas[version_store_find(&app.versions,id)]),old)
	for it,i in items { testing.expect_value(t,vs.items[i].proj_id,it.proj_id) }
}
