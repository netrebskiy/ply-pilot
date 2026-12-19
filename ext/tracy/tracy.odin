package tracy

TRACY_ENABLE :: #config(TRACY_ENABLE, false)
TRACY_ON_DEMAND :: #config(TRACY_ON_DEMAND, true)

Source_Location_Data :: struct {
	name:     cstring,
	function: cstring,
	file:     cstring,
	line:     u32,
	color:    u32,
}

when TRACY_ON_DEMAND {
	Zone_Ctx :: struct {
		id:            u32,
		active:        i32,
		connection_id: u64,
	}
} else {
	Zone_Ctx :: struct {
		id:     u32,
		active: i32,
	}
}

Plot_Format :: enum i32 {
	Number     = 0,
	Memory     = 1,
	Percentage = 2,
	Watt       = 3,
}

Message_Severity :: enum i8 {
	Trace   = 0,
	Debug   = 1,
	Info    = 2,
	Warning = 3,
	Error   = 4,
	Fatal   = 5,
}

when TRACY_ENABLE {
	foreign import tracy_lib {
		"TracyClient.lib",
		"system:ws2_32.lib",
		"system:dbghelp.lib",
		"system:advapi32.lib",
		"system:user32.lib",
	}

	@(default_calling_convention = "c")
	foreign tracy_lib {
		___tracy_set_thread_name :: proc(name: cstring) ---
		___tracy_alloc_srcloc :: proc(line: u32, source: cstring, sourceSz: uint, function: cstring, functionSz: uint, color: u32) -> u64 ---
		___tracy_alloc_srcloc_name :: proc(line: u32, source: cstring, sourceSz: uint, function: cstring, functionSz: uint, name: cstring, nameSz: uint, color: u32) -> u64 ---
		___tracy_emit_zone_begin :: proc(srcloc: ^Source_Location_Data, active: i32) -> Zone_Ctx ---
		___tracy_emit_zone_begin_callstack :: proc(srcloc: ^Source_Location_Data, depth: i32, active: i32) -> Zone_Ctx ---
		___tracy_emit_zone_begin_alloc :: proc(srcloc: u64, active: i32) -> Zone_Ctx ---
		___tracy_emit_zone_begin_alloc_callstack :: proc(srcloc: u64, depth: i32, active: i32) -> Zone_Ctx ---
		___tracy_emit_zone_end :: proc(ctx: Zone_Ctx) ---
		___tracy_emit_zone_text :: proc(ctx: Zone_Ctx, txt: cstring, size: uint) ---
		___tracy_emit_zone_name :: proc(ctx: Zone_Ctx, txt: cstring, size: uint) ---
		___tracy_emit_zone_color :: proc(ctx: Zone_Ctx, color: u32) ---
		___tracy_emit_zone_value :: proc(ctx: Zone_Ctx, value: u64) ---
		___tracy_connected :: proc() -> i32 ---
		___tracy_emit_memory_alloc :: proc(ptr: rawptr, size: uint) ---
		___tracy_emit_memory_free :: proc(ptr: rawptr) ---
		___tracy_emit_logString :: proc(severity: i8, color: i32, callstack_depth: i32, size: uint, txt: cstring) ---
		___tracy_emit_frame_mark :: proc(name: cstring) ---
		___tracy_emit_frame_mark_start :: proc(name: cstring) ---
		___tracy_emit_frame_mark_end :: proc(name: cstring) ---
		___tracy_emit_plot :: proc(name: cstring, val: f64) ---
		___tracy_emit_plot_float :: proc(name: cstring, val: f32) ---
		___tracy_emit_plot_int :: proc(name: cstring, val: i64) ---
		___tracy_emit_plot_config :: proc(name: cstring, type: i32, step: i32, fill: i32, color: u32) ---
		___tracy_emit_message_appinfo :: proc(txt: cstring, size: uint) ---
	}
}

@(deferred_out = ZoneEnd)
Zone :: proc(active := true, color: u32 = 0, loc := #caller_location) -> Zone_Ctx {
	when TRACY_ENABLE {
		srcloc := ___tracy_alloc_srcloc(
			u32(loc.line),
			cstring(raw_data(loc.file_path)),
			len(loc.file_path),
			cstring(raw_data(loc.procedure)),
			len(loc.procedure),
			color,
		)
		return ___tracy_emit_zone_begin_alloc(srcloc, active ? 1 : 0)
	} else {
		_ = active
		_ = color
		_ = loc
		return {}
	}
}

@(deferred_out = ZoneEnd)
ZoneN :: proc(name: string, active := true, color: u32 = 0, loc := #caller_location) -> Zone_Ctx {
	when TRACY_ENABLE {
		srcloc := ___tracy_alloc_srcloc_name(
			u32(loc.line),
			cstring(raw_data(loc.file_path)),
			len(loc.file_path),
			cstring(raw_data(loc.procedure)),
			len(loc.procedure),
			cstring(raw_data(name)),
			len(name),
			color,
		)
		return ___tracy_emit_zone_begin_alloc(srcloc, active ? 1 : 0)
	} else {
		_ = name
		_ = active
		_ = color
		_ = loc
		return {}
	}
}

ZoneEnd :: proc(ctx: Zone_Ctx) {
	when TRACY_ENABLE {
		___tracy_emit_zone_end(ctx)
	} else {
		_ = ctx
	}
}

ZoneText :: proc(ctx: Zone_Ctx, text: string) {
	when TRACY_ENABLE {
		___tracy_emit_zone_text(ctx, cstring(raw_data(text)), len(text))
	} else {
		_ = ctx
		_ = text
	}
}

ZoneName :: proc(ctx: Zone_Ctx, name: string) {
	when TRACY_ENABLE {
		___tracy_emit_zone_name(ctx, cstring(raw_data(name)), len(name))
	} else {
		_ = ctx
		_ = name
	}
}

ZoneColor :: proc(ctx: Zone_Ctx, color: u32) {
	when TRACY_ENABLE {
		___tracy_emit_zone_color(ctx, color)
	} else {
		_ = ctx
		_ = color
	}
}

ZoneValue :: proc(ctx: Zone_Ctx, value: u64) {
	when TRACY_ENABLE {
		___tracy_emit_zone_value(ctx, value)
	} else {
		_ = ctx
		_ = value
	}
}

FrameMark :: proc(name: cstring = nil) {
	when TRACY_ENABLE {
		___tracy_emit_frame_mark(name)
	} else {
		_ = name
	}
}

FrameMarkStart :: proc(name: cstring) {
	when TRACY_ENABLE {
		___tracy_emit_frame_mark_start(name)
	} else {
		_ = name
	}
}

FrameMarkEnd :: proc(name: cstring) {
	when TRACY_ENABLE {
		___tracy_emit_frame_mark_end(name)
	} else {
		_ = name
	}
}

SetThreadName :: proc(name: cstring) {
	when TRACY_ENABLE {
		___tracy_set_thread_name(name)
	} else {
		_ = name
	}
}

Plot :: proc(name: cstring, val: f64) {
	when TRACY_ENABLE {
		___tracy_emit_plot(name, val)
	} else {
		_ = name
		_ = val
	}
}

PlotF :: proc(name: cstring, val: f32) {
	when TRACY_ENABLE {
		___tracy_emit_plot_float(name, val)
	} else {
		_ = name
		_ = val
	}
}

PlotI :: proc(name: cstring, val: i64) {
	when TRACY_ENABLE {
		___tracy_emit_plot_int(name, val)
	} else {
		_ = name
		_ = val
	}
}

PlotConfig :: proc(name: cstring, format: Plot_Format, step := false, fill := true, color: u32 = 0) {
	when TRACY_ENABLE {
		___tracy_emit_plot_config(name, i32(format), step ? 1 : 0, fill ? 1 : 0, color)
	} else {
		_ = name
		_ = format
		_ = step
		_ = fill
		_ = color
	}
}

Message :: proc(text: string, color: i32 = 0, severity: Message_Severity = .Info) {
	when TRACY_ENABLE {
		___tracy_emit_logString(i8(severity), color, 0, len(text), cstring(raw_data(text)))
	} else {
		_ = text
		_ = color
		_ = severity
	}
}

AppInfo :: proc(text: string) {
	when TRACY_ENABLE {
		___tracy_emit_message_appinfo(cstring(raw_data(text)), len(text))
	} else {
		_ = text
	}
}

IsConnected :: proc() -> bool {
	when TRACY_ENABLE {
		return ___tracy_connected() != 0
	} else {
		return false
	}
}
