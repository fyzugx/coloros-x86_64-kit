@echo off
rem Write an installer ISO you already built to a USB stick (everything on the stick is erased). See README.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0windows\write-usb.ps1" %*
echo.
pause
