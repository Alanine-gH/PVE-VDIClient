# PVE VDI Client — 瘦客户机套件（Linux / Windows）

把普通电脑变成 PVE 虚拟机瘦客户机：开机进入选择页 → 点击远程电脑 → 断开自动返回 → 可一键关闭本机。
上游 / upstream: [joshpatten/PVE-VDIClient](https://github.com/joshpatten/PVE-VDIClient) · Apache-2.0

## 目录 / Layout

| 目录 | 内容 | 适用 |
|---|---|---|
| `core/` | `vdiclient.py`（SPICE 主程序）、`poweroff_watchdog.py`、`requirements.txt`、`vdiclient.ini.template`、图标 | 两种系统共用的 Python 核心 |
| `linux/` | `deploy_kiosk.sh`（部署）、`selfcheck.sh`（自检）、`teaching-desktop.svg`、`教学桌面.desktop`、`shutdown.desktop` | Debian 13 瘦客户机 |
| `windows/` | `KioskDesk-x86.exe` / `KioskDesk-x64.exe`、`KioskDesk.cs`、`kiosk.ini`、`install.bat`、`build.bat`、`VirtViewer v11.0-256/`（随包 SPICE 客户端） | Windows 7 瘦客户机 |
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

## Windows 7 瘦客户机

**单个安装包（拷这一个文件到目标电脑即可）**：`windows\KioskDesk-Setup.exe`（77.8 MB，内嵌 KioskDesk.exe、kiosk.ini、mingzhi.ini、VirtViewer 客户端）

```
双击 KioskDesk-Setup.exe
  -> 解压到 %LOCALAPPDATA%\KioskDesk（约 7360 个文件，7 秒）
  -> 写入 HKCU Run\KioskDesk 开机自启
  -> 点“运行 KioskDesk”即可；以后重启自动进入
```

也可以不安装，直接双击 `windows\KioskDesk-x86.exe`（同目录已带 `VirtViewer v11.0-256\`）。
`install.bat`（管理员）可把整套拷到 `C:\KioskDesk` 并设自启。

- 选择页只列出 `kiosk.ini` 里配置的目标；点击即连（SPICE 用 `remote-viewer --kiosk` 强制全屏 / RDP 用 `mstsc /f`）；断开后自动回到本页
- 页面右下角：**关闭电脑 / Shutdown**、**退出 / Exit**；**F5** 重载配置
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
