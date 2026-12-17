@echo off
setlocal

if not exist build mkdir build
if not exist build\out mkdir build\out

set "RC_EXE="
where rc >nul 2>nul
if not errorlevel 1 (
    set "RC_EXE=rc"
) else (
    for /f "delims=" %%I in ('dir /b /s "C:\Program Files (x86)\Windows Kits\10\bin\rc.exe" 2^>nul ^| findstr /i "\\x64\\rc.exe"') do set "RC_EXE=%%I"
)
if "%RC_EXE%"=="" (
    echo RESOURCE COMPILER ^(rc.exe^) NOT FOUND.
    exit /b 1
)
"%RC_EXE%" /nologo /fo build\PlyPilot.res assets\PlyPilot.rc
if errorlevel 1 (
    echo RESOURCE COMPILE FAILED.
    exit /b 1
)

rem Compile the same embedded HLSL constants as a standalone build tool.
if not exist build\shaders mkdir build\shaders
copy /y src\shaders.odin build\shaders\shaders.odin >nul || exit /b 1
copy /y tools\compile_shaders.odin build\shaders\compile_shaders.odin >nul || exit /b 1
odin run build\shaders -out:build\compile_shaders.exe -vet -strict-style
if errorlevel 1 exit /b 1
if /i "%~1"=="shaders" exit /b 0

set "ODIN_MODE=-debug"
if /i "%~1"=="release" set "ODIN_MODE=-o:speed"
echo [1/13] Strict Odin build (%ODIN_MODE% -vet -strict-style)...
rem Keep the empty workspace small. The scratch allocator grows for larger frames.
odin build src -out:build\PlyPilot.exe -resource:build\PlyPilot.res -collection:ext=./ext -subsystem:windows %ODIN_MODE% -vet -strict-style -define:DEFAULT_TEMP_ALLOCATOR_BACKING_SIZE=65536 -extra-linker-flags:"/delayload:d3d11.dll /delayload:comdlg32.dll delayimp.lib"
if errorlevel 1 (
    echo BUILD FAILED.
    exit /b 1
)

echo [2/13] Running Odin Unit Tests (-vet + Tracking_Allocator leak checks)...
odin test src -out:build\unit_tests.exe -collection:ext=./ext -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
if errorlevel 1 (
    echo UNIT TESTS FAILED.
    exit /b 1
)

call :verify 3 smoke state || exit /b 1
call :verify 4 workflow_diff state_diff || exit /b 1
call :verify 5 vector_space state_vector || exit /b 1
call :verify 6 vector_align_pattern state_align_pattern || exit /b 1
call :verify 7 fusion_import state_fusion || exit /b 1
call :verify 8 layflat_valid state_layflat_valid || exit /b 1
call :verify 9 save_undo state_save_undo || exit /b 1
call :verify 10 diff_resolve_views state_diff_resolve || exit /b 1
call :verify 11 versioning state_versioning || exit /b 1
call :verify 12 drawing state_drawing || exit /b 1
call :verify 13 tab_slots state_tab_slots || exit /b 1

if /i not "%~1"=="fusion" goto passed
echo [Fusion] Building and Verifying Native C++ Fusion 360 Add-In...
call fusion_exporter\build_addin.bat
if errorlevel 1 (
    echo NATIVE C++ ADD-IN CHECK FAILED.
    exit /b 1
)

:passed
echo.
echo ALL CHECKS PASSED.
exit /b 0

:verify
echo [%1/13] Running headless verification (%2.cmd)...
build\PlyPilot.exe --headless tests\scripts\%2.cmd --dump-state build\%3.json --out-dir build\out
if errorlevel 1 (
    echo HEADLESS VERIFICATION FAILED FOR %2.cmd.
    exit /b 1
)
exit /b 0
