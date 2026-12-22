@echo off
rem hotshot terminal trigger: run this from the terminal you want the
rem screenshot typed into. The console window the script runs in stays in
rem the foreground until the Snipping Tool overlay opens, so that terminal
rem becomes the injection target -- the same target the Start Menu hotkey
rem picks when you press it while a terminal is focused.
rem
rem The Windows PowerShell host is used on purpose: it ships with Windows,
rem matching the Start Menu shortcut installed by install.ps1.
setlocal
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0hotshot-capture.ps1" %*
exit /b %ERRORLEVEL%
