// SdmuDesk-Setup.exe — native Win32 bootstrapper (no .NET dependency).
//
// Why: the managed installer (Installer.cs) used to be compiled for .NET 3.5 so it could run on a
// bare Windows 7. Windows 8/8.1 however ship .NET Framework 4.5 only; .NET 3.5 is an optional
// feature that is disabled by default there. This native x86 launcher runs on Windows 7 SP1,
// Windows 8, 8.1, 10 and 11 — both 32-bit and 64-bit (WoW64) — without any preinstalled runtime:
//   1) read HKLM\...\NDP\v4\Full\Release (both registry views); if .NET 4.5+ is missing
//      (bare Windows 7), extract the embedded .NET Framework 4.8 offline installer and run it
//      silently (/q /norestart) while showing a small waiting window
//   2) extract the embedded managed core SdmuDeskSetupCore.exe (Installer.cs compiled against
//      .NET 4.x with csc v4.0.30319) and run it; the core shows the UI, unpacks the payload,
//      installs UsbDk, writes autostart and reports the self-check
//
// Resources embedded by the resource script: 101 = ndp48-offline.exe, 102 = SdmuDeskSetupCore.exe,
// 1 ICON = app.ico, manifest = app.manifest (requireAdministrator).

#include <windows.h>
#include <stdio.h>
#include <stdlib.h>

#define IDR_NDP48 101
#define IDR_CORE  102

static const wchar_t *kTitle = L"SdmuDesk 安装程序";

// Highest "Release" DWORD found in the 64-bit and 32-bit registry views; 0 if .NET 4.x is absent.
static int GetDotNetRelease(void)
{
    int best = 0;
    REGSAM views[2] = { KEY_WOW64_64KEY, KEY_WOW64_32KEY };
    for (int i = 0; i < 2; i++)
    {
        HKEY h = NULL;
        LONG rc = RegOpenKeyExW(HKEY_LOCAL_MACHINE,
            L"SOFTWARE\\Microsoft\\NET Framework Setup\\NDP\\v4\\Full", 0,
            KEY_READ | views[i], &h);
        if (rc == ERROR_SUCCESS && h)
        {
            DWORD type = 0; DWORD val = 0; DWORD cb = sizeof(val);
            if (RegQueryValueExW(h, L"Release", NULL, &type, (LPBYTE)&val, &cb) == ERROR_SUCCESS
                && type == REG_DWORD)
            {
                if ((int)val > best) best = (int)val;
            }
            RegCloseKey(h);
        }
    }
    return best;
}

// Write an RCDATA resource to %TEMP%\<leaf> and return the full path.
static BOOL ExtractRes(int id, const wchar_t *leaf, wchar_t *outPath, int outChars)
{
    wchar_t tmp[MAX_PATH];
    DWORD n = GetTempPathW(MAX_PATH, tmp);
    if (n == 0 || n >= MAX_PATH) return FALSE;
    _snwprintf_s(outPath, outChars, _TRUNCATE, L"%s%s", tmp, leaf);
    HRSRC hRes = FindResourceW(NULL, MAKEINTRESOURCEW(id), RT_RCDATA);
    if (!hRes) return FALSE;
    DWORD size = SizeofResource(NULL, hRes);
    HGLOBAL hg = LoadResource(NULL, hRes);
    if (!hg) return FALSE;
    const void *p = LockResource(hg);
    if (!p) return FALSE;
    HANDLE f = CreateFileW(outPath, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    if (f == INVALID_HANDLE_VALUE) return FALSE;
    DWORD wr = 0; BOOL ok = WriteFile(f, p, size, &wr, NULL);
    CloseHandle(f);
    return ok && wr == size;
}

static void PumpMessages(void)
{
    MSG msg;
    while (PeekMessageW(&msg, NULL, 0, 0, PM_REMOVE)) { TranslateMessage(&msg); DispatchMessageW(&msg); }
}

static LRESULT CALLBACK BootWndProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp)
{
    return DefWindowProcW(hwnd, msg, wp, lp);
}

// Small topmost window telling the user that .NET 4.8 is being installed.
static HWND ShowWaitWindow(HINSTANCE hInst, const wchar_t *text)
{
    WNDCLASSW wc; ZeroMemory(&wc, sizeof(wc));
    wc.lpfnWndProc = BootWndProc;
    wc.hInstance = hInst;
    wc.hCursor = LoadCursor(NULL, IDC_ARROW);
    wc.hbrBackground = (HBRUSH)(COLOR_WINDOW + 1);
    wc.lpszClassName = L"SdmuDeskBootWindow";
    RegisterClassW(&wc);
    int w = 580, h = 150;
    int x = (GetSystemMetrics(SM_CXSCREEN) - w) / 2;
    int y = (GetSystemMetrics(SM_CYSCREEN) - h) / 2;
    HWND hwnd = CreateWindowExW(WS_EX_TOPMOST, wc.lpszClassName, kTitle,
        WS_OVERLAPPED | WS_CAPTION | WS_SYSMENU, x, y, w, h, NULL, NULL, hInst, NULL);
    if (!hwnd) return NULL;
    HFONT font = CreateFontW(-16, 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE, DEFAULT_CHARSET,
        OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH | FF_DONTCARE,
        L"Microsoft YaHei");
    HWND st = CreateWindowExW(0, L"STATIC", text, WS_CHILD | WS_VISIBLE | SS_CENTER,
        16, 14, w - 32, h - 56, hwnd, NULL, hInst, NULL);
    SendMessageW(st, WM_SETFONT, (WPARAM)(font ? font : GetStockObject(DEFAULT_GUI_FONT)), TRUE);
    ShowWindow(hwnd, SW_SHOWNOACTIVATE);
    UpdateWindow(hwnd);
    return hwnd;
}

// Run exe with cmdline and wait; keep the waiting window responsive (pump messages).
static DWORD RunAndWait(const wchar_t *exe, wchar_t *cmdline, HWND hwnd)
{
    STARTUPINFOW si; PROCESS_INFORMATION pi;
    ZeroMemory(&si, sizeof(si)); si.cb = sizeof(si);
    ZeroMemory(&pi, sizeof(pi));
    if (!CreateProcessW(exe, cmdline, NULL, NULL, FALSE, 0, NULL, NULL, &si, &pi)) return 0xFFFFFFFF;
    for (;;)
    {
        DWORD w = WaitForSingleObject(pi.hProcess, 40);
        if (hwnd) PumpMessages();
        if (w != WAIT_TIMEOUT) break;
    }
    DWORD code = 0xFFFFFFFF;
    GetExitCodeProcess(pi.hProcess, &code);
    CloseHandle(pi.hProcess);
    CloseHandle(pi.hThread);
    return code;
}

int WINAPI wWinMain(HINSTANCE hInst, HINSTANCE hPrev, LPWSTR lpCmd, int nShow)
{
    (void)hPrev; (void)lpCmd; (void)nShow;

    int rel = GetDotNetRelease();
    if (rel < 378389)
    {
        wchar_t ndp[MAX_PATH];
        if (!ExtractRes(IDR_NDP48, L"ndp48-offline.exe", ndp, MAX_PATH))
        {
            MessageBoxW(NULL, L"无法释放 .NET Framework 4.8 安装程序（临时目录不可写？）。", kTitle, MB_ICONERROR);
            return 1;
        }
        wchar_t cmd[MAX_PATH + 64];
        _snwprintf_s(cmd, _countof(cmd), _TRUNCATE, L"\"%s\" /q /norestart", ndp);
        HWND w = ShowWaitWindow(hInst, L"首次安装：正在安装 .NET Framework 4.8\r\n约 3-5 分钟，请稍候……");
        DWORD rc = RunAndWait(ndp, cmd, w);
        if (w) DestroyWindow(w);
        DeleteFileW(ndp);
        rel = GetDotNetRelease();
        if (rel < 378389)
        {
            wchar_t msg[512];
            _snwprintf_s(msg, _countof(msg), _TRUNCATE,
                L"安装 .NET Framework 4.8 失败（退出码 %lu）。\r\n请确认 Windows 7 已安装 SP1 后重试。",
                (unsigned long)rc);
            MessageBoxW(NULL, msg, kTitle, MB_ICONERROR);
            return 2;
        }
    }

    wchar_t core[MAX_PATH];
    if (!ExtractRes(IDR_CORE, L"SdmuDeskSetupCore.exe", core, MAX_PATH))
    {
        MessageBoxW(NULL, L"无法释放安装程序核心（临时目录不可写？）。", kTitle, MB_ICONERROR);
        return 3;
    }
    wchar_t cmd2[MAX_PATH + 8];
    _snwprintf_s(cmd2, _countof(cmd2), _TRUNCATE, L"\"%s\"", core);
    DWORD rc2 = RunAndWait(core, cmd2, NULL);
    DeleteFileW(core);
    return (int)rc2;
}
