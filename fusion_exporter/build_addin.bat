@echo off
setlocal enabledelayedexpansion

set "SCRIPT_DIR=%~dp0"
set "REPO_DIR=%SCRIPT_DIR%.."
if not exist "%REPO_DIR%\build" mkdir "%REPO_DIR%\build"

where cl.exe >nul 2>&1
if errorlevel 1 (
    set "VSWHERE=%ProgramFiles(x86)%\Microsoft Visual Studio\Installer\vswhere.exe"
    if not exist "!VSWHERE!" (
        echo ERROR: cl.exe not in PATH and vswhere.exe not found.
        exit /b 1
    )
    for /f "usebackq delims=" %%I in (`"!VSWHERE!" -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath`) do set "VS_PATH=%%I"
    if not exist "!VS_PATH!\VC\Auxiliary\Build\vcvars64.bat" (
        echo ERROR: vcvars64.bat not found under "!VS_PATH!".
        exit /b 1
    )
    call "!VS_PATH!\VC\Auxiliary\Build\vcvars64.bat" >nul
)

echo [C++ 1/2] Building and running BRP0 C++17 standalone unit tests...
cl /nologo /O2 /MD /EHsc /std:c++17 /W3 /WX /UNDEBUG /DWIN32 /D_WINDOWS /DUNICODE /D_UNICODE ^
    "%SCRIPT_DIR%test_brp0.cpp" /Fo:"%REPO_DIR%\build\test_brp0.obj" /Fe:"%REPO_DIR%\build\test_brp0.exe" ^
    /link ws2_32.lib
if errorlevel 1 (
    echo C++ UNIT TEST BUILD FAILED.
    exit /b 1
)
"%REPO_DIR%\build\test_brp0.exe"
if not "!errorlevel!"=="0" (
    echo C++ UNIT TEST RUN FAILED.
    exit /b 1
)

set "FUSION_CPP=%APPDATA%\Autodesk\Autodesk Fusion 360\API\CPP"
if not exist "%FUSION_CPP%\include\Core\CoreAll.h" (
    echo WARNING: Fusion 360 C++ SDK not found at "%FUSION_CPP%". Skipping PlyPilotExporter.dll build.
    exit /b 0
)

echo [C++ 2/2] Building native Fusion 360 Add-In (PlyPilotExporter.dll)...
cl /nologo /O2 /MD /EHsc /std:c++17 /LD /W3 /WX /DNDEBUG /DWIN32 /D_WINDOWS /D_USRDLL /DUNICODE /D_UNICODE ^
    /I"%FUSION_CPP%\include" "%SCRIPT_DIR%PlyPilotExporter.cpp" ^
    /Fo:"%REPO_DIR%\build\PlyPilotExporter.obj" /Fe:"%REPO_DIR%\build\PlyPilotExporter.dll" ^
    /link /LIBPATH:"%FUSION_CPP%\lib" core.lib fusion.lib ws2_32.lib ^
    /IMPLIB:"%REPO_DIR%\build\PlyPilotExporter.lib"
if errorlevel 1 (
    echo FUSION C++ ADD-IN BUILD FAILED.
    exit /b 1
)

del /q "%REPO_DIR%\build\PlyPilotExporter.obj" "%REPO_DIR%\build\PlyPilotExporter.lib" "%REPO_DIR%\build\PlyPilotExporter.exp" "%REPO_DIR%\build\test_brp0.obj" >nul 2>&1
echo Built native add-in: %REPO_DIR%\build\PlyPilotExporter.dll
if not exist "%SCRIPT_DIR%resources" mkdir "%SCRIPT_DIR%resources"
for %%S in (16x16 32x32) do (
    copy /y "%REPO_DIR%\assets\ply-pilot.svg" "%SCRIPT_DIR%resources\%%S-normal.svg" >nul
    if errorlevel 1 exit /b 1
)
copy /y "%REPO_DIR%\build\PlyPilotExporter.dll" "%SCRIPT_DIR%PlyPilotExporter.dll" >nul
if errorlevel 1 (
    tasklist /m PlyPilotExporter.dll /fo csv /nh | findstr /i /c:"Fusion360.exe" >nul
    if errorlevel 1 (
        echo ERROR: Could not install PlyPilotExporter.dll.
        exit /b 1
    )
    echo WARNING: Fusion 360 has the add-in loaded. Installation deferred. Stop the add-in and rerun fusion_exporter\build_addin.bat to install.
) else (
    echo Installed native add-in: %SCRIPT_DIR%PlyPilotExporter.dll
)
exit /b 0
