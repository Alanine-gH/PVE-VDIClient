# KioskDesk — Windows 7 瘦客户机

双击 `KioskDesk-x86.exe` 进入全屏选择页：只列出 `kiosk.ini` 里配置的远程电脑，点击即连（SPICE 或 RDP），断开后自动回到本页；右下角 **关闭电脑 / Shutdown** 与 **退出 / Exit**。

## 一键安装（只需一次）

1. 右键 **`install.bat` → 以管理员身份运行**。它自动完成：
   - 拷贝 `KioskDesk-x86.exe` → `C:\KioskDesk\KioskDesk.exe`（连同 `kiosk.ini`、`templates\mingzhi.ini`）
   - 按系统架构**静默安装 `virt-viewer-*.msi`**（SPICE 客户端，已随包提供，无需上网下载）
   - `Unblock-File` 解除“来自网络”锁定
   - 写入 `HKCU\...\Run\KioskDesk` 开机自启
2. 重启后自动进入选择页；或双击 `C:\KioskDesk\KioskDesk.exe`。

> 首次双击若出现蓝色 **“Windows 已保护你的电脑”**（SmartScreen，未签名程序的提示，**不是**管理员权限）：
> 点 **更多信息 → 仍要运行**。同一个 exe 文件只提示这一次。

## 文件

| 文件 | 作用 |
|---|---|
| `KioskDesk-x86.exe` | 32 位版（32/64 位系统都能跑，推荐） |
| `KioskDesk-x64.exe` | 64 位版（仅 64 位系统） |
| `KioskDesk.cs` | 源码（C# 3 / WinForms，.NET Framework 3.5） |
| `build.bat` | 重新编译（系统自带 `csc.exe` v3.5） |
| `install.bat` | 一键安装（管理员运行一次） |
| `kiosk.ini` | 目标列表（唯一需要改的文件） |
| `virt-viewer-x86-11.0-1.0.msi` | SPICE 客户端（32 位）官方安装包，install.bat 自动装 |
| `virt-viewer-x64-11.0-1.0.msi` | SPICE 客户端（64 位） |
| `app.ico` | exe 图标 |

## 配置 `kiosk.ini`

```
# SPICE (PVE 虚拟机):  名称|@pve配置文件名|VMID
明志楼|@mingzhi.ini|101

# RDP 直连:           名称|主机|用户名|密码(可空)
Windows教学机|192.168.3.101|student|
```

- `@mingzhi.ini` 指 `templates\mingzhi.ini`（与 Linux 瘦客户机同一份 PVE 配置）。查找顺序：exe 同目录 → `templates\` → `..\templates\`。
- 改完配置在界面按 **F5** 重新加载。

## 连接原理

| 方式 | 客户端 | 服务端要求 |
|---|---|---|
| SPICE（@pve） | 随包的 `remote-viewer.exe`（install.bat 装好） | PVE Token 需 VM.Audit / VM.Console；VM 显示为 SPICE(qxl) |
| RDP | 系统自带 `mstsc.exe` | 目标机开启远程桌面（deepin/Linux 需 xrdp） |

SPICE 流程：调 PVE API（强制 TLS 1.2，自签证书忽略校验）→ 取 `spiceproxy` 票据 → 按 `SpiceProxyRedirect` 把 proxy 主机名改写为 IP（如 `sdmu.edu.cn:3128 → 172.30.1.13:3128`）→ 生成 `kioskdesk_<vmid>.vv` → 启动 `remote-viewer.exe`。断开后自动回到选择页。

## 已实测

- `build.bat`：x86 / x64 编译通过（带图标）
- 启动 → 读 `kiosk.ini` → 显示「明志楼 · VM 101」卡片
- .NET 3.5 强制 TLS 1.2 后：PVE 9.2.2 版本接口、节点 `sdmu`、VM 101/100/102、`spiceproxy` 票据全部返回成功
- `virt-viewer` MSI：官方 v11.0（2021-11-18）x86/x64 已解包验证含 `bin\remote-viewer.exe`
- 未在本机实测：remote-viewer 画面（开发机未安装）、Windows 7 实机

## 已知限制

- Windows 7 SP1 需已启用 .NET Framework 3.5（Win7 自带，默认开启）
- 未做代码签名：SmartScreen 对每个新的 exe 哈希首次提示一次
- `remote-viewer` 对 Windows 7 的兼容性以 virt-viewer 11.0 官方发布为准，需实机确认
