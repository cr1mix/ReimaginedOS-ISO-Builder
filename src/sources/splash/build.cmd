@echo off
setlocal
set "VSWHERE=%ProgramFiles(x86)%\Microsoft Visual Studio\Installer\vswhere.exe"
"%VSWHERE%" -products * -latest -property installationPath > "%TEMP%\ros-vs.txt" || exit /b 1
set /p VS=<"%TEMP%\ros-vs.txt"
call "%VS%\VC\Auxiliary\Build\vcvars64.bat" >nul || exit /b 1
set "OUT=%~dp0..\..\tools\splash"
if not exist "%OUT%" mkdir "%OUT%"
cl /nologo /O2 /MT /W4 /GS- "%~dp0rossplash.c" /Fo"%OUT%\\" /Fe"%OUT%\rossplash.exe" /link /SUBSYSTEM:WINDOWS user32.lib gdi32.lib msimg32.lib || exit /b 1
cl /nologo /O2 /MT /W4 /GS- "%~dp0rosnotice.c" /Fo"%OUT%\\" /Fe"%OUT%\rosnotice.exe" /link /SUBSYSTEM:WINDOWS user32.lib gdi32.lib msimg32.lib || exit /b 1
del "%OUT%\rossplash.obj" "%OUT%\rosnotice.obj" 2>nul
exit /b 0
