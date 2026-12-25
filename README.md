# PVE VDI Client — 瘦客户机套件（Linux / Windows）

把普通电脑变成 PVE 虚拟机瘦客户机：开机进入选择页 → 点击远程电脑 → 断开自动返回 → 可一键关闭本机。
上游 / upstream: [joshpatten/PVE-VDIClient](https://github.com/joshpatten/PVE-VDIClient) · Apache-2.0

## 目录 / Layout

| 目录 | 内容 | 适用 |
|---|---|---|
| `core/` | `vdiclient.py`（SPICE 主程序）、`poweroff_watchdog.py`、`requirements.txt`、`vdiclient.ini.template`、图标 | 两种系统共用的 Python 核心 |
| `linux/` | `deploy_kiosk.sh`（部署）、`selfcheck.sh`（自检）、`teaching-desktop.svg`、`教学桌面.desktop`、`shutdown.desktop` | Debian 13 瘦客户机 |
| `windows/` | `SdmuDesk-x86.exe` / `SdmuDesk-x64.exe`、`SdmuDesk.cs`、`targets\*.ini`、`install.bat`、`build.bat`、`VirtViewer v11.0-256/`（随包 SPICE 客户端） | Windows 7 瘦客户机 |
| `templates/` | 各校区 PVE 配置模板（`mingzhi.ini` 等，**含 API Token 明文**） | 配置 |
| `docs/` | 本地维护文档（不入库） | 参考 |

## Linux 瘦客户机（Debian 13）

```bash
sudo bash linux/deploy_kiosk.sh
```

一个脚本两种模式（运行时询问，不接受任何参数）：

| 模式 | 行为 |
|---|---|
| `1` lightdm | 自动登录后**直接进 VM**（零交互，适合公共机） |
| `2` startx | 自登录到桌面，点「教学桌面」图标或终端敲 `vdi` 再进 VM（可维护） |

- 首次运行交互 6 项（PVE IP、端口、认证后端、用户名、Token 名、Token 值、auto_vmid），已有 `vdiclient.ini` 时自动读入
- 部署结束自动跑 `linux/selfcheck.sh`：FAIL 即中止并给出修复命令
- 详见 `linux/deploy_kiosk.sh` 头部注释与 `docs/修改说明.md`

## Windows 7 瘦客户机 — SdmuDesk

**单个安装包（拷这一个文件到目标电脑即可）**：`windows\SdmuDesk-Setup.exe`（193.5 MB，内嵌 SdmuDesk.exe、targets\明志楼.ini、VirtViewer 客户端、.NET Framework 4.8 离线安装器）

```
双击 SdmuDesk-Setup.exe
  -> UAC 允许（安装 .NET 需要管理员）
  -> 缺 .NET 4.5+ 时静默安装内嵌的 .NET 4.8（3-5 分钟）
  -> 解压到 C:\SdmuDesk（约 7360 个文件，7 秒）
  -> 写入 HKCU Run\SdmuDesk 开机自启，生成 uninstall.bat
  -> 点“运行 SdmuDesk”即可；以后重启自动进入
```

也可以不安装，直接双击 `windows\SdmuDesk-x86.exe`（同目录已带 `VirtViewer v11.0-256\`）。
`install.bat`（管理员）可把整套拷到 `C:\SdmuDesk` 并设自启。

- **目标 = `targets\` 文件夹里的每个 `.ini`**：文件名（去 `.ini`）就是选择页卡片上显示的名字，如 `targets\明志楼.ini` → 「明志楼」；再放一个 `机房B.ini` → 多一张卡片，按 **F5** 重载
- 安装器是**原生 Win32 引导**（不依赖预装 .NET）：Win7 SP1 / Win8 / 8.1 / 10 / 11 的 32 位和 64 位都能直接跑；Win7 缺 .NET 4.5+ 时静默装内嵌 4.8，Win8 自带 4.5 直接跳过；UsbDk 按系统位数自动选 x64 / x86 MSI
- 每个 `targets\*.ini` 自带全部配置：`[General]`（`kiosk` `fullscreen` `viewer_kiosk` `inidebug`）+ `[Hosts.PVE]`（IP/端口/token/vmid）+ `[SpiceProxyRedirect]`；窗口模式取第一个 ini 的 `[General]`，`viewer_kiosk` / `inidebug` 按所点目标的 ini 生效
- 选择的 viewer 模式：`viewer_kiosk=False` → `remote-viewer --full-screen`（全屏，鼠标移到屏幕顶部出现工具栏含 **Disconnect**）；`True` → `--kiosk`（无菜单）
- USB 重定向（U 盘等）：安装包自动检测并静默安装内嵌的官方 **UsbDk 1.0.22** 驱动（x64 / x86 按系统位数）；`targets\*.ini` 的 `[AdditionalParameters]` 设 `enable-usbredir = true`、`enable-usb-autoshare = true` → 插在瘦客户机上的非 HID USB 设备自动转进虚拟机（键鼠 HID 不转）；64 位 Win7 需系统补丁 KB3033929；已修复 virt-viewer 11 插 USB 闪退的上游 Bug（`bin\libusb-1.0.dll` 换成 v10 的 1.0.22）
- 声音：虚拟机声音经 SPICE 音频通道送到瘦客户机（remote-viewer 自带 GStreamer `directsoundsink`）；PVE 的 VM 需有 `audio0 = device=ich9-intel-hda,driver=spice`（VM 100 已配置）；安装完成时会自检 `.NET / 音频输出设备 / Windows Audio 服务 / GStreamer 音频插件 / 驱动异常设备` 并写入 `SdmuDeskSetup.log`
- 性能：`targets\*.ini` 的 `[AdditionalParameters]` 透传 `.vv` 参数，已设 `disable-effects = all`、`color-depth = 16`（改完 F5 重连生效）；VM 100 已调为 4 核 + cpu=host；VM 100 内核参数已加 `usb-storage.quirks=0bda:9210:u`（RTL9210 用 usb-storage BOT 代替 uas）
- 断开后自动回到本页；页面右下角：**关闭电脑**、**退出**
- 首次双击若弹「Windows 已保护你的电脑」（SmartScreen，未签名程序）：点**更多信息 → 仍要运行**，同一文件只提示一次
- 详见 `windows/README.md`

## 前置条件（Linux）

| 位置 | 要求 |
|---|---|
| PVE | Token 权限 `VM.Audit` `VM.Console` `VM.PowerMgmt`，创建时取消「特权分离」 |
| VM | 显示器 `SPICE (qxl)`；选项勾选 QEMU Guest Agent；VM 内装 `qemu-guest-agent spice-vdagent` |
| VM | 勾选 Agent 后需**关机再启动**（不是 reboot），否则 `/dev/virtio-ports/org.qemu.guest_agent.0` 不出现 |
| PVE | USB 直通：VM 硬件 → 添加 → USB 设备 → 勾 usb3 |

## 一键关机（Linux 瘦客户机 / 客户机内）

- 客户机桌面 `点我关机.sh`（自动推送）或 `shutdown.desktop`
- 瘦客户机看门狗每 3 秒经 PVE guest agent 轮询标记，命中后弹出中英双语读秒窗（10 秒），**ESC 取消**，超时自动关机瘦客户机
- `remote-viewer` 退出（会话断开）同样触发读秒；稳定运行 ≥60 秒的会话才会计入，启动期闪退不会误关机

## 许可 / License

Apache-2.0，见 `LICENSE`。基于 joshpatten/PVE-VDIClient 修改。
