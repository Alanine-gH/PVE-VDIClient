@echo off
chcp 65001 >nul
rem SdmuDesk build - .NET Framework 4.x csc (required: TLS 1.2 for PVE API on Windows 7; .NET 3.5 cannot do TLS 1.2)
rem Builds SdmuDesk-x86.exe (32/64-bit Windows) and SdmuDesk-x64.exe (64-bit Windows).
rem Usage: double-click build.bat
setlocal
cd /d "%~dp0"

set "CSC=%SystemRoot%\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
if not exist "%CSC%" set "CSC=%SystemRoot%\Microsoft.NET\Framework\v4.0.30319\csc.exe"
if not exist "%CSC%" (
    echo [FAIL] .NET Framework 4.x csc.exe not found. Install .NET Framework 4.5+ and retry.
    exit /b 1
)

set "OPTS=/nologo /target:winexe /codepage:65001 /optimize+ /win32icon:app.ico /reference:System.Web.Extensions.dll"

"%CSC%" %OPTS% /platform:x86 /out:SdmuDesk-x86.exe SdmuDesk.cs
if errorlevel 1 (
    echo [FAIL] x86 compile failed
    exit /b 1
)
"%CSC%" %OPTS% /platform:x64 /out:SdmuDesk-x64.exe SdmuDesk.cs
if errorlevel 1 (
    echo [FAIL] x64 compile failed
    exit /b 1
)

echo [OK] SdmuDesk-x86.exe  (32-bit, runs on 32/64-bit Windows 7)
echo [OK] SdmuDesk-x64.exe  (64-bit, 64-bit Windows 7 only)
endlocal
