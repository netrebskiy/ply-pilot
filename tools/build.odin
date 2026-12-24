package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"

check :: proc(err: os.Error, action: string) {
	if err != nil {
		fmt.eprintln(action, err)
		os.exit(1)
	}
}

run :: proc(args: ..string) {
	fmt.println(strings.join(args, " ", context.temp_allocator))
	p, err := os.process_start({command = args, stdout = os.stdout, stderr = os.stderr})
	check(err, args[0])
	state, wait_err := os.process_wait(p)
	check(wait_err, args[0])
	if state.exit_code != 0 { os.exit(state.exit_code) }
}

on_path :: proc(name: string) -> bool {
	state, _, _, err := os.process_exec({command = {"where.exe", name}}, context.temp_allocator)
	return err == nil && state.exit_code == 0
}

ensure_msvc :: proc() {
	if !on_path("cl.exe") {
		vswhere := fmt.tprintf("%s/Microsoft Visual Studio/Installer/vswhere.exe", os.get_env("ProgramFiles(x86)", context.temp_allocator))
		state, path, _, err := os.process_exec({command = {vswhere, "-latest", "-products", "*", "-requires",
			"Microsoft.VisualStudio.Component.VC.Tools.x86.x64", "-property", "installationPath"}}, context.temp_allocator)
		check(err, vswhere)
		if state.exit_code != 0 || len(strings.trim_space(string(path))) == 0 {
			fmt.eprintln("MSVC x64 tools not found")
			os.exit(1)
		}
		dir := fmt.tprintf("%s/VC/Auxiliary/Build", strings.trim_space(string(path)))
		env_state, env, errors, env_err := os.process_exec({
			working_dir = dir, command = {"cmd.exe", "/d", "/c", "call", "vcvars64.bat", ">nul", "&&", "set"},
		}, context.temp_allocator)
		check(env_err, dir)
		if env_state.exit_code != 0 {
			fmt.eprintln(string(errors))
			os.exit(1)
		}
		for line in strings.split_lines(string(env), context.temp_allocator) {
			i := strings.index(line, "=")
			if i > 0 { check(os.set_env(line[:i], line[i+1:]), line[:i]) }
		}
	}
}

fusion :: proc() {
	ensure_msvc()
	run("cl.exe", "/nologo", "/O2", "/MD", "/EHsc", "/std:c++17", "/W3", "/WX", "/UNDEBUG",
	    "/DWIN32", "/D_WINDOWS", "/DUNICODE", "/D_UNICODE", "fusion_exporter/test_brp0.cpp",
	    "/Fo.build/test_brp0.obj", "/Fe.build/test_brp0.exe", "/link", "ws2_32.lib")
	run(`.\.build\test_brp0.exe`)
	sdk := fmt.tprintf("%s/Autodesk/Autodesk Fusion 360/API/CPP", os.get_env("APPDATA", context.temp_allocator))
	if !os.is_file(fmt.tprintf("%s/include/Core/CoreAll.h", sdk)) {
		fmt.println("Fusion SDK absent, skipping add-in DLL")
		return
	}
	run("cl.exe", "/nologo", "/O2", "/MD", "/EHsc", "/std:c++17", "/LD", "/W3", "/WX", "/DNDEBUG",
	    "/DWIN32", "/D_WINDOWS", "/D_USRDLL", "/DUNICODE", "/D_UNICODE", fmt.tprintf("/I%s/include", sdk),
	    "fusion_exporter/PlyPilotExporter.cpp", "/Fo.build/PlyPilotExporter.obj", "/Fe.build/PlyPilotExporter.dll",
	    "/link", fmt.tprintf("/LIBPATH:%s/lib", sdk), "core.lib", "fusion.lib", "ws2_32.lib", "/IMPLIB:.build/PlyPilotExporter.lib")
	check(os.make_directory_all("fusion_exporter/resources"), "resources")
	for size in ([]string{"16x16", "32x32"}) {
		check(os.copy_file(fmt.tprintf("fusion_exporter/resources/%s-normal.svg", size), "assets/ply-pilot.svg"), size)
	}
	check(os.copy_file("fusion_exporter/PlyPilotExporter.dll", ".build/PlyPilotExporter.dll"), "Stop Fusion before installing the add-in")
}

main :: proc() {
	mode := len(os.args) > 1 ? os.args[1] : "verify"
	switch mode {
	case "fusion":
		fusion()
		fmt.println("Fusion checks passed.")
		return
	case "dev", "dev-build", "verify", "debug", "release", "release-only", "test", "shaders", "tracy":
	case:
		fmt.eprintln("Usage: build.bat [dev|dev-build|verify|debug|release|release-only|test|shaders|fusion|tracy]")
		os.exit(1)
	}
	check(os.make_directory_all(".build/out"), ".build/out")
	check(os.make_directory_all(".build/shaders"), ".build/shaders")
	check(os.copy_file(".build/shaders/shaders.odin", "src/shaders.odin"), "shaders")
	check(os.copy_file(".build/shaders/compile_shaders.odin", "tools/compile_shaders.odin"), "shader compiler")
	run("odin", "run", ".build/shaders", "-out:.build/compile_shaders.exe", "-vet", "-strict-style")
	if mode == "shaders" { return }

	if mode != "test" {
		rc := "rc.exe"
		if !on_path(rc) {
			paths, err := os.glob("C:/Program Files (x86)/Windows Kits/10/bin/*/x64/rc.exe", context.temp_allocator)
			check(err, "Windows SDK")
			if len(paths) == 0 {
				fmt.eprintln("rc.exe not found in PATH or Windows SDK")
				os.exit(1)
			}
			rc = paths[len(paths)-1]
		}
		run(rc, "/nologo", "/fo", ".build/PlyPilot.res", "assets/PlyPilot.rc")
		if mode == "dev" || mode == "dev-build" {
			exe := fmt.tprintf(`.\build\PlyPilot-dev-%d.exe`,time.time_to_unix_nano(time.now()))
			run("odin", "build", "src", fmt.tprintf("-out:%s",exe), "-resource:.build/PlyPilot.res", "-collection:ext=./ext",
			    "-subsystem:windows", "-debug", "-vet", "-strict-style", "-define:DEV_RELOAD=true",
			    "-define:DEFAULT_TEMP_ALLOCATOR_BACKING_SIZE=65536",
			    "-extra-linker-flags:/delayload:d3d11.dll /delayload:comdlg32.dll delayimp.lib")
			if mode == "dev" {
				_,err := os.process_start({command={exe,"--dev-update"}})
				check(err,"start development build")
			}
			return
		}
		if mode == "tracy" {
			run("odin", "build", "src", "-out:build/PlyPilot.exe", "-resource:.build/PlyPilot.res", "-collection:ext=./ext",
			    "-subsystem:windows", "-o:speed", "-debug", "-vet", "-strict-style",
			    "-define:DEFAULT_TEMP_ALLOCATOR_BACKING_SIZE=65536",
			    "-define:TRACY_ENABLE=true",
			    "-extra-linker-flags:/delayload:d3d11.dll /delayload:comdlg32.dll delayimp.lib")
			return
		}
		run("odin", "build", "src", "-out:build/PlyPilot.exe", "-resource:.build/PlyPilot.res", "-collection:ext=./ext",
		    "-subsystem:windows", (mode == "release" || mode == "release-only") ? "-o:speed" : "-debug", "-vet", "-strict-style",
		    "-define:DEFAULT_TEMP_ALLOCATOR_BACKING_SIZE=65536",
		    "-extra-linker-flags:/delayload:d3d11.dll /delayload:comdlg32.dll delayimp.lib")
		if mode == "debug" || mode == "release-only" { return }
	}

	run("odin", "test", "src", "-out:.build/unit_tests.exe", "-collection:ext=./ext", "-vet", "-strict-style",
	    "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-define:ODIN_TEST_THREADS=1",
	    mode == "test" ? "-define:INTEGRATION=false" : "-define:TEST_EXECUTABLE=true")
	fmt.println("All checks passed.")
}
