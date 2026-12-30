@echo off
setlocal
set "DIR=%LOCALAPPDATA%\Programs\VecPeek"
set "DLL=%DIR%\vecpeek.dll"

if not exist "%DLL%" (
    echo VecPeek is not installed.
    echo.
    pause
    exit /b 1
)
"%SystemRoot%\System32\regsvr32.exe" /s /u "%DLL%"
if errorlevel 1 (
    echo Windows could not unregister the DLL. Nothing was removed.
    echo.
    pause
    exit /b 1
)

cd /d "%TEMP%"
del /q "%DLL%" "%DIR%\*.old" "%DIR%\LICENSES.txt" >nul 2>&1
set "LEFT="
if exist "%DLL%" set LEFT=1
if exist "%DIR%\*.old" set LEFT=1
if defined LEFT (
    echo Uninstalled. Windows is still using a file; after signing out you can delete
    echo "%DIR%"
) else (
    echo Uninstalled. Your previous SVG thumbnail handler, if any, is active again.
)
echo.
pause
rem This script may be running from the folder it removes, so do that last.
(goto) 2>nul & del /q "%DIR%\uninstall.cmd" 2>nul & rd "%DIR%" 2>nul
