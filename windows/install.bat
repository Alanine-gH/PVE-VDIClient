@echo off
rem KioskDesk 一键安装 - 以管理员身份运行一次
rem 做三件事: 拷到 C:\KioskDesk(含随包 SPICE 客户端) / 解除网络锁定 / 设开机自启
setlocal EnableExtensions
cd /d "%~dp0"

echo [1/4] copy KioskDesk to C:\KioskDesk ...
if not exist "C:\KioskDesk" mkdir "C:\KioskDesk"
copy /y "KioskDesk-x86.exe" "C:\KioskDesk\KioskDesk.exe" >nul
if exist "kiosk.ini" copy /y "kiosk.ini" "C:\KioskDesk\kiosk.ini" >nul
if exist "..\templates\mingzhi.ini" (
    if not exist "C:\KioskDesk\templates" mkdir "C:\KioskDesk\templates"
    copy /y "..\templates\mingzhi.ini" "C:\KioskDesk\templates\mingzhi.ini" >nul
)

echo [2/4] copy bundled SPICE client (VirtViewer) ...
if exist "VirtViewer v11.0-256" (
    xcopy /e /i /q /y "VirtViewer v11.0-256" "C:\KioskDesk\VirtViewer v11.0-256" >nul
) else (
    echo    [WARN] VirtViewer folder not found next to install.bat
)

echo [3/4] unblock + autostart ...
powershell -NoProfile -Command "Unblock-File -Path 'C:\KioskDesk\KioskDesk.exe' -ErrorAction SilentlyContinue" >nul 2>&1
reg add "HKCU\Software\Microsoft\Windows\CurrentVersion\Run" /v KioskDesk /t REG_SZ /d "\"C:\KioskDesk\KioskDesk.exe\"" /f >nul

echo [4/4] done.
echo.
echo   Installed : C:\KioskDesk\KioskDesk.exe
echo   Config    : C:\KioskDesk\kiosk.ini
echo   SPICE     : C:\KioskDesk\VirtViewer v11.0-256\bin\remote-viewer.exe (bundled, no install needed)
echo   Autostart : HKCU Run\KioskDesk
echo.
echo   First launch may still show "Windows protected your PC":
echo   click "More info" -^> "Run anyway" ONCE, it will not ask again for this exe.
echo.
pause
endlocal
