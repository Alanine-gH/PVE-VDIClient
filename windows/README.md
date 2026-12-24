# KioskDesk — Windows 瘦客户机

双击安装包进入全屏选择页：只列出 `kiosk.ini` 里配置的远程电脑，点击即连（SPICE 或 RDP），断开后自动回到本页；右下角 **关闭电脑 / Shutdown** 与 **退出 / Exit**。

## 安装（只需一次，一个 exe 从零装好）

**`KioskDesk-Setup.exe`（193.5 MB）** — 自带全部内容，无需联网、无需另装 .NET、无需另装 SPICE 客户端：

1. 双击 `KioskDesk-Setup.exe` → UAC 允许（管理员）
2. 检测 .NET Framework 4.5+；没有就静默安装内嵌的 **.NET Framework 4.8 离线安装器**（3–5 分钟）
3. 解压到 `C:\KioskDesk`（KioskDesk.exe、kiosk.ini、templates\mingzhi.ini、VirtViewer v11.0-256\）
4. 写入 `HKCU\...\Run\KioskDesk` 开机自启；生成 `C:\KioskDesk\uninstall.bat`
5. 完成后点「运行 KioskDesk」

> 首次双击若弹「Windows 已保护你的电脑」（SmartScreen，未签名程序）→ 更多信息 → 仍要运行（一次）。

安装后入口：`C:\KioskDesk\KioskDesk.exe`（重启后自动进入）。

**官方下载**：GitHub Release `windows-v1.0.0` → https://github.com/Alanine-gH/PVE-VDIClient/releases/tag/windows-v1.0.0
（SHA256 见 Release 页面）

## 连接 / 断开

| 操作 | 效果 |
|---|---|
| 选择页点击「明志楼 / VM 101」 | 调 PVE API 取 SPICE 票据，`remote-viewer.exe --full-screen <vv>` 全屏打开 |
| 鼠标移到屏幕最顶部 | 出现工具栏，含 **Disconnect**（断开连接） |
| 断开后 | 自动回到选择页 |
| 选择页右下角「关闭电脑 / Shutdown」 | `shutdown /s` 关闭本机 |
| 选择页按 **F5** | 重新加载 kiosk.ini |

SPICE 走 `--full-screen`（全屏、保留顶部菜单，能断开）；RDP 走 `mstsc /v:主机 /f`。

## 配置 `kiosk.ini`（C:\KioskDesk\kiosk.ini，改完按 F5 重新加载）

所有参数都在 ini 里：IP、端口、token、vmid、界面选项。

```ini
[General]
kiosk = True              ; True=无边框全屏 kiosk 壳; False=普通窗口
fullscreen = True         ; 窗口全屏
viewer_kiosk = False      ; True=remote-viewer --kiosk(无菜单)  False=--full-screen(顶部菜单含 Disconnect)
inidebug = False          ; True=连接前弹出生成的 .vv 内容(调试)
guest_type = both         ; 仅 Linux vdiclient 使用, Windows 忽略
page_size = 10            ; 仅 Linux vdiclient 使用, Windows 忽略

[Hosts.PVE]
hostpool = {              ; PVE 地址:端口 (跨行 JSON)
               "172.30.1.13" : 8006
           }
auth_backend = pam
user = root
token_name = mingzhi
token_value = <你的 Token 值>
auto_vmid = 101

[SpiceProxyRedirect]
sdmu.edu.cn:3128 = 172.30.1.13:3128

[Targets]
1 = 明志楼|@PVE|101       ; SPICE: 名称|@PVE|VMID (用上面 [Hosts.PVE])
; 2 = 教学机|192.168.3.101|student|   ; RDP: 名称|主机|用户名|密码
```

- 旧的 `名称|@mingzhi.ini|VMID` 写法仍兼容（从外部 PVE ini 读参数）
- 改完配置按 **F5** 立即重新加载（不需要重装、不需要重启）
## 源码文件

| 文件 | 作用 |
|---|---|
| `KioskDesk.cs` | 客户端源码（C# / WinForms；.NET 4.x：TLS 1.2） |
| `Installer.cs` | 安装程序源码（内嵌 payload.zip + .NET 4.8 离线安装器；检测缺 .NET 则静默安装） |
| `app.manifest` | 安装程序清单（requireAdministrator） |
| `build.bat` | 用 `csc.exe` v4.0.30319 重建 KioskDesk-x86/x64.exe |
| `kiosk.ini` | 目标列表默认值 |
| `app.ico` | 图标 |

> exe 与 VirtViewer 目录（几百 MB）不入 git，只通过 GitHub Release 发布。

## 已实测

- 安装包：隔离目录安装 7361 个文件，约 7 秒
- 字段反馈：Win7 瘦客户机装好后**可以连上**明志楼（SPICE 画面正常）
- API：PVE 9.2.2 / 节点 sdmu / VM 101 / spiceproxy OK（.NET 4.x + TLS 1.2）
- 未验证：.NET 4.8 静默安装那段（开发机已有 4.8，走了跳过分支）

## 已知限制

- 未签名：SmartScreen 首次提示一次；UAC 仅安装时需要
- Win7 需 SP1 才能装 .NET 4.8
- 连接偏慢：首次 TLS 握手 + SPICE 建链；后续可考虑复用连接
