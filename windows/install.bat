@echo off
rem KioskDesk 一键安装 - 以管理员身份运行一次
rem 做四件事: 拷到 C:\KioskDesk / 静默安装 virt-viewer(SPICE 客户端) / 解除网络锁定 / 设开机自启
setlocal EnableExtensions
cd /d "%~dp0"

echo [1/5] copy KioskDesk to C:\KioskDesk ...
if not exist "C:\KioskDesk" mkdir "C:\KioskDesk"
copy /y "KioskDesk-x86.exe" "C:\KioskDesk\KioskDesk.exe" >nul
if exist "kiosk.ini" copy /y "kiosk.ini" "C:\KioskDesk\kiosk.ini" >nul
if exist "..\templates\mingzhi.ini" (
    if not exist "C:\KioskDesk\templates" mkdir "C:\KioskDesk\templates"
    copy /y "..\templates\mingzhi.ini" "C:\KioskDesk\templates\mingzhi.ini" >nul
)

rem --- detect OS architecture ---
set "ARCH=x64"
if /i "%PROCESSOR_ARCHITECTURE%"=="x86" if not defined PROCESSOR_ARCHITEW6432 set "ARCH=x86"

echo [2/5] check remote-viewer (SPICE client) ...
dir /b "%ProgramFiles%\VirtViewer*\bin\remote-viewer.exe" >nul 2>&1
if not errorlevel 1 goto :vv_ok
dir /b "%ProgramFiles(x86)%\VirtViewer*\bin\remote-viewer.exe" >nul 2>&1
if not errorlevel 1 goto :vv_ok

if "%ARCH%"=="x86" (set "VVMSI=virt-viewer-x86-11.0-1.0.msi") else (set "VVMSI=virt-viewer-x64-11.0-1.0.msi")
if not exist "%VVMSI%" (
    echo    [WARN] %VVMSI% not found next to install.bat, SPICE client not installed
    goto :vv_done
)
echo [3/5] installing virt-viewer silently: %VVMSI%  (may take 1-2 minutes) ...
msiexec /i "%VVMSI%" /qn /norestart
if errorlevel 1 echo    [WARN] msiexec returned errorlevel %errorlevel%
goto :vv_done
:vv_ok
echo    remote-viewer already installed
:vv_done

echo [4/5] unblock + autostart ...
powershell -NoProfile -Command "Unblock-File -Path 'C:\KioskDesk\KioskDesk.exe' -ErrorAction SilentlyContinue" >nul 2>&1
reg add "HKCU\Software\Microsoft\Windows\CurrentVersion\Run" /v KioskDesk /t REG_SZ /d "\"C:\KioskDesk\KioskDesk.exe\"" /f >nul

echo [5/5] done.
echo.
echo   Installed : C:\KioskDesk\KioskDesk.exe
echo   Config    : C:\KioskDesk\kiosk.ini
echo   SPICE     : virt-viewer (remote-viewer.exe) installed when MSI was present
echo   Autostart : HKCU Run\KioskDesk
echo.
echo   First launch may still show "Windows protected your PC":
echo   click "More info" -^> "Run anyway" ONCE, it will not ask again for this exe.
echo.
pause
endlocal
