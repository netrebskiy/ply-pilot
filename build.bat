@echo off
setlocal
cd /d "%~dp0" || exit /b 1
if not exist build mkdir build
odin run tools/build.odin -file -out:build/build.exe -vet -strict-style -- %*
exit /b %errorlevel%
