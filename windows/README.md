# SdmuDesk — Windows 瘦客户机

双击安装包进入全屏选择页：只列出 `targets\` 文件夹里每个 ini 对应的远程电脑，点击即连（SPICE 或 RDP），断开后自动回到本页；右下角 **关闭电脑 / Shutdown** 与 **退出 / Exit**。

## 安装（只需一次，一个 exe 从零装好）

**`SdmuDesk-Setup.exe`（205.1 MB / 215,047,168 字节）** — 自带全部内容，无需联网、无需另装 .NET、无需另装 SPICE 客户端：

1. 双击 `SdmuDesk-Setup.exe` → UAC 允许（管理员）
2. 检测 .NET Framework 4.5+；没有就静默安装内嵌的 **.NET Framework 4.8 离线安装器**（3–5 分钟）
3. 解压到 `C:\SdmuDesk`（SdmuDesk.exe、targets\明志楼.ini、VirtViewer v11.0-256\）
4. 写入 `HKCU\...\Run\SdmuDesk` 开机自启；生成 `C:\SdmuDesk\uninstall.bat`
5. 完成后点「运行 SdmuDesk」

> 首次双击若弹「Windows 已保护你的电脑」（SmartScreen，未签名程序）→ 更多信息 → 仍要运行（一次）。

安装后入口：`C:\SdmuDesk\SdmuDesk.exe`（重启后自动进入）。

**官方下载（最新合集 v1.0.1，Windows 组件 v1.1.0 无变更）**：
- GitHub 直链：https://github.com/Alanine-gH/PVE-VDIClient/releases/download/v1.0.0/SdmuDesk-Setup.exe （最新版发布页：https://github.com/Alanine-gH/PVE-VDIClient/releases/tag/v1.0.1 ）
- Gitee：https://gitee.com/AlanineKong/pve-vdiclient/releases/tag/v1.0.0 （单附件限制 100 MB，Windows 包拆为 `SdmuDesk-Setup.exe.part1/.part2/.part3`，与 `join_windows_setup.cmd` 同目录双击合并后校验 SHA256）
- SHA256：`718b1f8d90d5f00e98beae63c0791bdd0d6b540e720ef41a14363ca9fe62f81c`
- 云端合集最新版本为 `v1.0.1`（合集内 Windows 组件保持 v1.1.0、Linux 组件升级为 v1.2.2 修复 `dbus-x11` 依赖冲突）。
- v1.1.0 修复：`.vv` 票据改写 `%TEMP%` 并在退出后清理；`viewer_kiosk=True` 补全 `--kiosk-quit on-disconnect`；SPICE 代理改写去尾 `/` 并支持非 IP 回退；重装不覆盖用户 `targets\*.ini`；修复安装完成按钮重复触发及 `build.bat`/`install.bat` 中文注释与复制路径问题。

## 连接 / 断开

| 操作 | 效果 |
|---|---|
| 选择页点击「明志楼 / VM 100」 | 调 PVE API 取 SPICE 票据，`remote-viewer.exe --full-screen <vv>` 全屏打开 |
| 鼠标移到屏幕最顶部 | 出现工具栏，含 **Disconnect**（断开连接） |
| 断开后 | 自动回到选择页 |
| 选择页右下角「关闭电脑 / Shutdown」 | `shutdown /s` 关闭本机 |
| 选择页按 **F5** | 重新加载 targets\*.ini |

SPICE 走 `--full-screen`（全屏、保留顶部菜单，能断开）；RDP 走 `mstsc /v:主机 /f`。

## 配置：扫描 targets 文件夹，每个 ini 一个目标，文件名 = 卡片显示名

`C:\SdmuDesk\targets\*.ini` 是唯一的配置文件（没有单独的 kiosk.ini）：**每个 ini 是一台可连接的虚拟机，也是一个完整配置**；文件名（去 `.ini`）就是选择页卡片上显示的名字。

- 现有：`targets\明志楼.ini` → 卡片「明志楼」
- 再加一台：把另一份 PVE 配置 ini 放进 `targets\`（如 `机房B.ini`）→ 按 **F5** → 选择页出现第二张卡片「机房B」
- 每个目标 ini 与 Linux 版的 `linux/targets/*.ini` 同格式：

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
auto_vmid = 100

[SpiceProxyRedirect]
sdmu.edu.cn:3128 = 172.30.1.13:3128

[AdditionalParameters]
enable-usbredir = true
enable-usb-autoshare = true
disable-effects = all
color-depth = 16
```

- `kiosk` / `fullscreen`（选择页窗口模式）取 `targets\` 里按文件名排序**第一个** ini 的 `[General]`
- `viewer_kiosk` / `inidebug` 按你所点那个目标的 ini 的 `[General]` 生效
- `[AdditionalParameters]` 原样透传为 `.vv` 键（与 Linux 同格式，true/false → 1/0）：`disable-effects`、`color-depth`、`enable-usbredir`、`usb-filter` 等；Windows 默认 `enable-usbredir=0`，可被 ini 覆盖
- 改完任何 ini 按 **F5** 立即重新加载（不用重装、不用重启）

## 声音（SPICE 音频）

- 虚拟机声音 → SPICE 音频通道 → 瘦客户机 `remote-viewer` 播放。包内自带 GStreamer 音频插件（`directsoundsink` / `autoaudiosink` / `audioconvert` / `audioresample`），无需另装
- PVE 侧：VM 需要音频设备 `audio0: device=ich9-intel-hda,driver=spice`（VM 100 已配置）
- VM 内：系统要识别到声卡且未静音（Deepin 用 `aplay -l`、音量设置检查）
- 瘦客户机：需要可用的音频输出设备 + Windows Audio 服务在运行
- 安装完成时自检并在完成界面 / `C:\SdmuDesk\SdmuDeskSetup.log` 给出：`.NET 4.5+`、`音频输出设备`、`Windows Audio 服务`、`GStreamer 音频插件`、`驱动异常设备`（WMI）。**声卡驱动属硬件厂商驱动，无法通用内置**；检测到没有音频输出设备时会提示安装声卡驱动

## USB 重定向（U 盘等）

- Windows 上 remote-viewer 通过 **UsbDk** 驱动直接访问 USB 设备；安装程序会检测 `HKLM\SYSTEM\CurrentControlSet\Services\UsbDk`，没有就静默安装内嵌的官方 **UsbDk 1.0.22**（64 位系统装 x64 MSI、32 位装 x86 MSI）
- `targets\*.ini` 的 `[AdditionalParameters]`：`enable-usbredir = true`、`enable-usb-autoshare = true` → 插在瘦客户机上的非 HID USB 设备（U 盘等）自动重定向进虚拟机（默认自动重定向过滤规则 `0x03,-1,-1,-1,0|-1,-1,-1,-1,1` 排除 HID 键鼠，不会抢走键盘鼠标）
- **USB 3.x UAS 设备**（如 Realtek RTL9210 NVMe 硬盘盒）在 Windows 客户端的 libusb 不支持 bulk streams → QEMU 报 `bulk streams alloc failed ... usb-redir-host does not provide streams, disconnecting` → 客户端显示 `rejected by host`。解决：guest 内核参数 `usb-storage.quirks=0bda:9210:u`（加到 `/etc/default/grub` 的 `GRUB_CMDLINE_LINUX_DEFAULT`，`update-grub` 重启）→ 用 usb-storage(BOT) 代替 uas。VM 100 已加并生效（/proc/cmdline 可见）；普通 BOT 设备（U 盘）不受影响；Windows 客户机禁用 UASPStor 不会回退 BOT
- 64 位 Win7 需要系统补丁 **KB3033929**（SHA-256 驱动签名支持），否则 UsbDk 驱动签名不被认可、装不上或加载不了
- 重定向期间该 USB 设备从瘦客户机脱离、进入虚拟机；断开 SPICE 后归还给瘦客户机
- 不需要 USB 重定向就把这两项改成 `false`（代码默认 `enable-usbredir=0`）

## virt-viewer 11 的 USB 闪退修复（libusb 降级）

- 现象：插入 USB 设备后 remote-viewer 闪退（SPICE 会话关闭，回到选择页）
- 原因：virt-viewer 11 的 Windows 构建把 libusb 升到 **1.0.24**，USB 重定向时崩溃（上游 issue virt-viewer#61）；v10 的 libusb 1.0.22 正常（v10 另有音频问题，v11 才修好）
- 处理：`VirtViewer v11.0-256\bin\libusb-1.0.dll` 已替换为 **virt-viewer 10.0 x86 MSI** 里的 libusb 1.0.22（233,686 字节，sha256 `d919ddddebd66184e7e784d4330fefb9d497fb0f665470821da8e6ab676d1fb8`；原 v11 的 1.0.24 是 237,907 字节 / `0eef2a48…`），其余文件保持 v11
- 该目录不入 git（.gitignore）；补丁随 payload 打进 `SdmuDesk-Setup.exe`。若日后重新解压官方 v11 包，需要再次替换

## 性能调优（延迟大）

- 客户端：`targets\*.ini` 的 `[AdditionalParameters]` 已设 `disable-effects = all`（关特效）、`color-depth = 16`（16 位色，带宽/渲染减半）；改完按 F5 重连生效；介意画质可删掉 `color-depth` 或改 `32`
- PVE：VM 100 已通过 API 把 `cores` 2 → **4**、`cpu` `x86-64-v2-AES` → **host**（暴露 AVX2，利于软件渲染）；已 stop/start 重启进程，`cpus=4` 生效（`nproc` 输出 4）
- VM 内未运行 qemu-guest-agent（PVE API 报 `QEMU guest agent is not running`）：Deepin 里执行 `sudo apt install qemu-guest-agent spice-vdagent`，并 `sudo systemctl enable --now qemu-guest-agent spice-vdagentd`（SPICE 动态分辨率/剪贴板/鼠标更顺）
- 其他：降低 VM 分辨率、关闭 Deepin 桌面特效

## 兼容性：Win7 / Win8 / 32 位 / 64 位

- **`SdmuDesk-Setup.exe` 是原生 Win32 引导**（x86，MSVC v142 静态 CRT，只依赖 user32/gdi32/advapi32/kernel32）：不依赖任何预装 .NET，Win7 SP1、Win8、8.1、10、11 的 32 位和 64 位系统都能直接运行（64 位系统走 WoW64）。它用两套注册表视图读 `HKLM\SOFTWARE\Microsoft\NET Framework Setup\NDP\v4\Full\Release`：
  - 缺 .NET 4.5+（裸 Win7 SP1）：解出内嵌的 .NET Framework 4.8 离线安装器（x86/x64 通用），`/q /norestart` 静默安装，再启动安装核心
  - 已有 .NET 4.5+（Win8 自带 4.5 = 378389；Win8.1 自带 4.5.1 = 378675；Win10/11 自带 4.8）：跳过 .NET，直接启动安装核心
- 安装核心 `SdmuDeskSetupCore.exe` 用 **csc v4.0.30319（.NET 4.x）** 编译，内嵌在引导里；所以 **Win8 不再要求启用「.NET Framework 3.5」可选功能**（旧版用 .NET 3.5 编译的安装器在 Win8 上默认跑不起来）
- `SdmuDesk.exe`（x86，.NET 4 编译）32/64 位通用；`remote-viewer.exe`（VirtViewer 11.0，x86）32/64 位通用
- UsbDk：核心是 AnyCPU 进程——64 位系统为 64 位进程 → 安装 x64 MSI（内含 64 位与 32 位 `UsbDkHelper.dll`）；32 位系统 → 安装 x86 MSI
- 32 位系统没有 WOW64 注册表视图，引导的 `KEY_WOW64_64KEY` 打不开会自动回退到本机视图

## 源码文件

| 文件 | 作用 |
|---|---|
| `SdmuDesk.cs` | 客户端源码（C# / WinForms；.NET 4.x：TLS 1.2） |
| `Installer.cs` | 安装核心源码（.NET 4 编译成 `SdmuDeskSetupCore.exe`，内嵌于 Setup）：解压 payload、装 UsbDk、写自启、环境自检 |
| `SetupLauncher.cpp` | 原生 Win32 引导源码（`SdmuDesk-Setup.exe`）：检测/安装 .NET 4.8 → 启动安装核心 |
| `app.manifest` | 安装程序清单（requireAdministrator） |
| `build.bat` | 用 `csc.exe` v4.0.30319 重建 SdmuDesk-x86/x64.exe |
| `targets\明志楼.ini` | 目标示例：一台可连接的虚拟机（文件名即卡片名） |
| `app.ico` | 图标 |

> exe 与 VirtViewer 目录（几百 MB）不入 git，只通过 GitHub Release 发布。

## 已实测

- 安装包：隔离目录安装 7361 个文件，约 7 秒
- 字段反馈：Win7 瘦客户机装好后**可以连上**明志楼（SPICE 画面正常）
- API：PVE 9.2.2 / 节点 sdmu / VM 100 / spiceproxy OK（.NET 4.x + TLS 1.2）
- 未验证：.NET 4.8 静默安装那段（开发机已有 4.8，走了跳过分支）

## 已知限制

- 未签名：SmartScreen 首次提示一次；UAC 仅安装时需要
- Win7 需 SP1 才能装 .NET 4.8；Win8 RTM 自带 .NET 4.5（够用），不安装 .NET 4.8（微软的 4.8 不支持 Win8 RTM）
- 连接偏慢：首次 TLS 握手 + SPICE 建链；后续可考虑复用连接
- USB 重定向依赖 UsbDk 驱动（安装包自动安装）；若 UsbDk 未装/装失败，remote-viewer 会报「USB 重新定向错误 ... Operation not supported or unimplemented on this platform [-12]」，此时把 `[AdditionalParameters]` 的 `enable-usbredir` 改 `false` 可关掉
