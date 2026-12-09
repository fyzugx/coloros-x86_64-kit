@echo off
rem ColorOS x86_64 Kit (unofficial): opens the window that builds the installer ISO from your own OTA zip and writes it
rem to a USB stick. "Start.cmd /console" runs the same in this console window instead (so do the options of
rem windows\build-iso.ps1, for example: Start.cmd -Linux none). See README.
if /i "%~1"=="/console" goto console
if not "%~1"=="" goto options
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0windows\gui.ps1"
if not errorlevel 1 exit /b 0
echo The window could not be opened; continuing in this console window.
:console
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0windows\build-iso.ps1"
goto end
:options
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0windows\build-iso.ps1" %*
:end
echo.
pause
