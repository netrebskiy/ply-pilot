@echo off
setlocal enabledelayedexpansion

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

set "ODIN_MODE=-debug"
if /i "%~1"=="release" set "ODIN_MODE=-o:speed"
echo [1/12] Strict Odin build (%ODIN_MODE% -vet -strict-style)...
odin build src -out:build\PlyPilot.exe -resource:build\PlyPilot.res -collection:ext=./ext -subsystem:windows %ODIN_MODE% -vet -strict-style
if errorlevel 1 (
    echo BUILD FAILED.
    exit /b 1
)

echo [2/12] Running Odin Unit Tests (-vet + Tracking_Allocator leak checks)...
odin test src -collection:ext=./ext -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
if errorlevel 1 (
    echo UNIT TESTS FAILED.
    exit /b 1
)

echo [3/12] Running Headless Smoke Verification (smoke.cmd)...
build\PlyPilot.exe --headless tests\scripts\smoke.cmd --dump-state build\state.json --out-dir build\out
if errorlevel 1 (
    echo HEADLESS SMOKE VERIFICATION FAILED.
    exit /b 1
)

echo [4/12] Running Headless 4-Pane and Git-Diff Verification (workflow_diff.cmd)...
build\PlyPilot.exe --headless tests\scripts\workflow_diff.cmd --dump-state build\state_diff.json --out-dir build\out
if errorlevel 1 (
    echo HEADLESS WORKFLOW_DIFF VERIFICATION FAILED.
    exit /b 1
)

echo [5/12] Running Vector Space v2 Verification (vector_space.cmd)...
build\PlyPilot.exe --headless tests\scripts\vector_space.cmd --dump-state build\state_vector.json --out-dir build\out
if errorlevel 1 (
    echo HEADLESS VECTOR_SPACE VERIFICATION FAILED.
    exit /b 1
)

echo [6/12] Running Vector Space Align and Pattern Verification (vector_align_pattern.cmd)...
build\PlyPilot.exe --headless tests\scripts\vector_align_pattern.cmd --dump-state build\state_align_pattern.json --out-dir build\out
if errorlevel 1 (
    echo HEADLESS VECTOR_ALIGN_PATTERN VERIFICATION FAILED.
    exit /b 1
)

echo [7/12] Running Fusion Component Import and Layer Verification (fusion_import.cmd)...
build\PlyPilot.exe --headless tests\scripts\fusion_import.cmd --dump-state build\state_fusion.json --out-dir build\out
if errorlevel 1 (
    echo HEADLESS FUSION_IMPORT VERIFICATION FAILED.
    exit /b 1
)

echo [8/12] Running Golden Fusion Lay-Flat Verification (layflat_valid.cmd)...
build\PlyPilot.exe --headless tests\scripts\layflat_valid.cmd --dump-state build\state_layflat_valid.json --out-dir build\out
if errorlevel 1 (
    echo HEADLESS LAYFLAT_VALID VERIFICATION FAILED.
    exit /b 1
)

echo [9/12] Running Undo/Redo and .plyp Save/Open Verification (save_undo.cmd)...
build\PlyPilot.exe --headless tests\scripts\save_undo.cmd --dump-state build\state_save_undo.json --out-dir build\out
if errorlevel 1 (
    echo HEADLESS SAVE_UNDO VERIFICATION FAILED.
    exit /b 1
)

echo [10/12] Running Design View Modes and Guided Diff Resolution Verification (diff_resolve_views.cmd)...
build\PlyPilot.exe --headless tests\scripts\diff_resolve_views.cmd --dump-state build\state_diff_resolve.json --out-dir build\out
if errorlevel 1 (
    echo HEADLESS DIFF_RESOLVE_VIEWS VERIFICATION FAILED.
    exit /b 1
)

echo [11/12] Running Versioning ^& Proj_Pool Verification (versioning.cmd)...
build\PlyPilot.exe --headless tests\scripts\versioning.cmd --dump-state build\state_versioning.json --out-dir build\out
if errorlevel 1 (
    echo HEADLESS VERSIONING VERIFICATION FAILED.
    exit /b 1
)

echo [12/12] Running Overlay palette verification (overlay.cmd)...
build\PlyPilot.exe --headless tests\scripts\overlay.cmd --dump-state build\state_overlay.json --out-dir build\out
if errorlevel 1 (
    echo HEADLESS OVERLAY VERIFICATION FAILED.
    exit /b 1
)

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
