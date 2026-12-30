@echo off
setlocal
set "SRC=%~dp0vecpeek.dll"
set "DIR=%LOCALAPPDATA%\Programs\VecPeek"
set "DLL=%DIR%\vecpeek.dll"

if not exist "%SRC%" (
    echo vecpeek.dll is missing. Extract the whole zip first, then run install.cmd again.
    goto fail
)
if /i not "%PROCESSOR_ARCHITECTURE%"=="AMD64" (
    echo This build needs 64-bit x86 Windows.
    goto fail
)
if not exist "%DIR%" mkdir "%DIR%"

rem An older version may be in use. Windows allows renaming a loaded DLL, not overwriting it.
del /q "%DIR%\*.old" >nul 2>&1
if exist "%DLL%" ren "%DLL%" "vecpeek-%RANDOM%.old"

copy /y "%SRC%" "%DLL%" >nul || goto failcopy
copy /y "%~dp0uninstall.cmd" "%DIR%\" >nul
copy /y "%~dp0LICENSES.txt" "%DIR%\" >nul
"%SystemRoot%\System32\regsvr32.exe" /s "%DLL%"
if errorlevel 1 (
    echo Windows could not register the DLL.
    goto fail
)

echo Installed. Open a folder with SVG files to see their thumbnails.
echo.
echo - If "SVG thumbnails" is on in PowerToys, turn it off, then run install.cmd again.
echo - Files you viewed before may show old icons: run Disk Cleanup and tick Thumbnails.
echo - To remove it, run uninstall.cmd.
echo.
pause
exit /b 0

:failcopy
echo Could not copy files to "%DIR%".
:fail
echo Not installed.
echo.
pause
exit /b 1
