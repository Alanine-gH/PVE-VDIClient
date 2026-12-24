@echo off
rem SdmuDesk 一键安装 - 以管理员身份运行一次
rem 做三件事: 拷到 C:\SdmuDesk(含随包 SPICE 客户端) / 解除网络锁定 / 设开机自启
setlocal EnableExtensions
cd /d "%~dp0"

echo [1/4] copy SdmuDesk to C:\SdmuDesk ...
if not exist "C:\SdmuDesk" mkdir "C:\SdmuDesk"
copy /y "SdmuDesk-x86.exe" "C:\SdmuDesk\SdmuDesk.exe" >nul
if exist "kiosk.ini" copy /y "kiosk.ini" "C:\SdmuDesk\kiosk.ini" >nul
if exist "..\templates\mingzhi.ini" (
    if not exist "C:\SdmuDesk\templates" mkdir "C:\SdmuDesk\templates"
    copy /y "..\templates\mingzhi.ini" "C:\SdmuDesk\templates\mingzhi.ini" >nul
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
echo   Config    : C:\SdmuDesk\kiosk.ini
echo   SPICE     : C:\SdmuDesk\VirtViewer v11.0-256\bin\remote-viewer.exe (bundled, no install needed)
echo   Autostart : HKCU Run\SdmuDesk
echo.
echo   First launch may still show "Windows protected your PC":
echo   click "More info" -^> "Run anyway" ONCE, it will not ask again for this exe.
echo.
pause
endlocal
