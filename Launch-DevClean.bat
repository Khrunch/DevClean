@echo off
setlocal
set "SCRIPT_DIR=%~dp0"
set "ADMIN_FLAG="

if /i "%~1"=="--admin" set "ADMIN_FLAG=-Elevate"
if /i "%~1"=="-admin" set "ADMIN_FLAG=-Elevate"

where pwsh >nul 2>&1
if %ERRORLEVEL%==0 (
    set "PS_EXE=pwsh.exe"
) else (
    set "PS_EXE=powershell.exe"
)

if defined ADMIN_FLAG (
    "%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -Command "Start-Process '%PS_EXE%' -Verb RunAs -ArgumentList '-NoProfile -ExecutionPolicy Bypass -STA -File \"%SCRIPT_DIR%DevClean.ps1\"'"
) else (
    "%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -STA -File "%SCRIPT_DIR%DevClean.ps1" %*
)

endlocal
