@echo off
chcp 65001 >nul
rem SdmuDesk quick install - run as administrator once.
rem Copies files to C:\SdmuDesk, unblocks exe, and adds HKCU autostart.
setlocal EnableExtensions
cd /d "%~dp0"

echo [1/4] copy SdmuDesk to C:\SdmuDesk ...
if not exist "C:\SdmuDesk" mkdir "C:\SdmuDesk"
copy /y "SdmuDesk-x86.exe" "C:\SdmuDesk\SdmuDesk.exe" >nul
if not exist "C:\SdmuDesk\targets" mkdir "C:\SdmuDesk\targets"
if exist "targets\*.ini" (
    for %%F in ("targets\*.ini") do (
        if not exist "C:\SdmuDesk\targets\%%~nxF" copy /y "%%~fF" "C:\SdmuDesk\targets\%%~nxF" >nul
    )
)

echo [2/4] copy bundled SPICE client (VirtViewer) ...
if exist "VirtViewer v11.0-256" (
    xcopy /e /i /q /y "VirtViewer v11.0-256" "C:\SdmuDesk\VirtViewer v11.0-256" >nul
) else (
    echo    [WARN] VirtViewer folder not found next to install.bat
)

echo [3/4] unblock + autostart ...
powershell -NoProfile -Command "Unblock-File -Path 'C:\SdmuDesk\SdmuDesk.exe' -ErrorAction SilentlyContinue" >nul 2>&1
reg add "HKCU\Software\Microsoft\Windows\CurrentVersion\Run" /v SdmuDesk /t REG_SZ /d "\"C:\SdmuDesk\SdmuDesk.exe\"" /f >nul

echo [4/4] done.
echo.
echo   Installed : C:\SdmuDesk\SdmuDesk.exe
echo   Targets   : C:\SdmuDesk\targets\*.ini
echo   SPICE     : C:\SdmuDesk\VirtViewer v11.0-256\bin\remote-viewer.exe (bundled, no install needed)
echo   Autostart : HKCU Run\SdmuDesk
echo.
echo   First launch may still show "Windows protected your PC":
echo   click "More info" -^> "Run anyway" ONCE, it will not ask again for this exe.
echo.
pause
endlocal
