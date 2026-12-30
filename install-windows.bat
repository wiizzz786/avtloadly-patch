@echo off
setlocal
cd /d "%~dp0"

if not "%~1"=="" (
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0setup.ps1" %*
    echo.
    pause
    exit /b %ERRORLEVEL%
)

echo ==================================================================
echo   avtloadly-patch - Windows Launcher
echo   (Originally created by bitxeno / bitxeno/atvloadly)
echo ==================================================================
echo.
echo   1. Start with Docker Desktop + Auto-Updates (Recommended)
echo   2. Patch Native App + Auto-Updates (No Docker)
echo   3. Run Self-Test + Live Apple Handshake (-Doctor -TestApple)
echo   4. Start with Docker Desktop (No Auto-Updates)
echo   5. Quit
echo.
set /p CHOICE="Choose an option [1-5] (default 1): "
if "%CHOICE%"=="" set CHOICE=1

if "%CHOICE%"=="1" (
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0setup.ps1"
) else if "%CHOICE%"=="2" (
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0setup.ps1" -NativeBuild
) else if "%CHOICE%"=="3" (
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0setup.ps1" -Doctor -TestApple
) else if "%CHOICE%"=="4" (
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0setup.ps1" -NoAutoUpdate
) else if "%CHOICE%"=="5" (
    exit /b 0
) else (
    echo Invalid choice: %CHOICE%
)

echo.
pause
