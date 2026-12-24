# SdmuDesk — Windows 瘦客户机

双击安装包进入全屏选择页：只列出 `targets\` 文件夹里每个 ini 对应的远程电脑，点击即连（SPICE 或 RDP），断开后自动回到本页；右下角 **关闭电脑 / Shutdown** 与 **退出 / Exit**。

## 安装（只需一次，一个 exe 从零装好）

**`SdmuDesk-Setup.exe`（193.5 MB）** — 自带全部内容，无需联网、无需另装 .NET、无需另装 SPICE 客户端：

1. 双击 `SdmuDesk-Setup.exe` → UAC 允许（管理员）
2. 检测 .NET Framework 4.5+；没有就静默安装内嵌的 **.NET Framework 4.8 离线安装器**（3–5 分钟）
3. 解压到 `C:\SdmuDesk`（SdmuDesk.exe、targets\明志楼.ini、VirtViewer v11.0-256\）
4. 写入 `HKCU\...\Run\SdmuDesk` 开机自启；生成 `C:\SdmuDesk\uninstall.bat`
5. 完成后点「运行 SdmuDesk」

> 首次双击若弹「Windows 已保护你的电脑」（SmartScreen，未签名程序）→ 更多信息 → 仍要运行（一次）。

安装后入口：`C:\SdmuDesk\SdmuDesk.exe`（重启后自动进入）。

**官方下载**：GitHub Release `windows-v1.0.0` → https://github.com/Alanine-gH/PVE-VDIClient/releases/tag/windows-v1.0.0
（SHA256 见 Release 页面）

## 连接 / 断开

| 操作 | 效果 |
|---|---|
| 选择页点击「明志楼 / VM 101」 | 调 PVE API 取 SPICE 票据，`remote-viewer.exe --full-screen <vv>` 全屏打开 |
| 鼠标移到屏幕最顶部 | 出现工具栏，含 **Disconnect**（断开连接） |
| 断开后 | 自动回到选择页 |
| 选择页右下角「关闭电脑 / Shutdown」 | `shutdown /s` 关闭本机 |
| 选择页按 **F5** | 重新加载 targets\*.ini |

SPICE 走 `--full-screen`（全屏、保留顶部菜单，能断开）；RDP 走 `mstsc /v:主机 /f`。

## 配置：扫描 targets 文件夹，每个 ini 一个目标，文件名 = 卡片显示名

`C:\SdmuDesk\targets\*.ini` 是唯一的配置文件（没有单独的 kiosk.ini）：**每个 ini 是一台可连接的虚拟机，也是一个完整配置**；文件名（去 `.ini`）就是选择页卡片上显示的名字。

- 现有：`targets\明志楼.ini` → 卡片「明志楼」
- 再加一台：把另一份 PVE 配置 ini 放进 `targets\`（如 `机房B.ini`）→ 按 **F5** → 选择页出现第二张卡片「机房B」
- 每个目标 ini 与 Linux 瘦客户机的 `vdiclient.ini` 同格式：

```ini
[General]
kiosk = True
fullscreen = True
viewer_kiosk = False   ; False=remote-viewer --full-screen（顶部菜单含 Disconnect）; True=--kiosk（无菜单）
inidebug = False       ; True=连接前弹出生成的 .vv 内容

[Hosts.PVE]
hostpool = {
               "172.30.1.13" : 8006
           }
auth_backend = pam
user = root
token_name = mingzhi
token_value = <Token 值>
auto_vmid = 101

[SpiceProxyRedirect]
sdmu.edu.cn:3128 = 172.30.1.13:3128
```

- `kiosk` / `fullscreen`（选择页窗口模式）取 `targets\` 里按文件名排序**第一个** ini 的 `[General]`
- `viewer_kiosk` / `inidebug` 按你所点那个目标的 ini 的 `[General]` 生效
- `guest_type` / `page_size` 仅 Linux vdiclient 使用，Windows 忽略
- 改完任何 ini 按 **F5** 立即重新加载（不用重装、不用重启）
## 源码文件

| 文件 | 作用 |
|---|---|
| `SdmuDesk.cs` | 客户端源码（C# / WinForms；.NET 4.x：TLS 1.2） |
| `Installer.cs` | 安装程序源码（内嵌 payload.zip + .NET 4.8 离线安装器；检测缺 .NET 则静默安装） |
| `app.manifest` | 安装程序清单（requireAdministrator） |
| `build.bat` | 用 `csc.exe` v4.0.30319 重建 SdmuDesk-x86/x64.exe |
| `targets\明志楼.ini` | 目标示例：一台可连接的虚拟机（文件名即卡片名） |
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
- Windows 版不启用 USB 重定向：生成的 `.vv` 带 `enable-usbredir=0`，避免 remote-viewer 默认自动重定向 USB 设备时弹「USB 重新定向错误 ... Operation not supported or unimplemented on this platform [-12]」。键盘鼠标走 SPICE 输入通道，不受影响；确需 U 盘等 USB 映射需另装 libusb/WinUSB 驱动后再开启
