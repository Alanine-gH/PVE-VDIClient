# KioskDesk — Windows 7 瘦客户机

双击 `KioskDesk-x86.exe` 进入全屏选择页：只列出 `kiosk.ini` 里配置的远程电脑，点击即连（SPICE 或 RDP），断开后自动回到本页；右下角 **关闭电脑 / Shutdown** 与 **退出 / Exit**。

## 两种安装方式

### A) 单个安装包（推荐，拷这一个 exe 到别的电脑即可）

双击 **`KioskDesk-Setup.exe`**（77.8 MB，自带全部内容，无需联网、无需其他文件）：

- 解压到 `%LOCALAPPDATA%\KioskDesk`（约 7360 个文件：KioskDesk.exe、kiosk.ini、templates\mingzhi.ini、VirtViewer v11.0-256\）
- 写入 `HKCU\...\Run\KioskDesk` 开机自启
- 生成 `uninstall.bat`（删除自启 + 安装目录）
- 完成后可点“运行 KioskDesk”
- **不需要管理员**（HKCU + 用户目录）；首次运行若弹「Windows 已保护你的电脑」→ 更多信息 → 仍要运行（一次）

安装后程序入口：`%LOCALAPPDATA%\KioskDesk\KioskDesk.exe`

### B) 直接运行（从仓库 / 复制 windows 整个文件夹）

`windows\` 目录下已带 `VirtViewer v11.0-256\`，直接双击 `KioskDesk-x86.exe` 就能用；`install.bat`（管理员）可把它拷到 `C:\KioskDesk` 并设开机自启。

## 文件

| 文件 | 作用 |
|---|---|
| `KioskDesk-Setup.exe` | **单文件安装包**（内嵌 payload，双击安装） |
| `Installer.cs` | 安装程序源码（自解压 zip → %LOCALAPPDATA%\KioskDesk → 写自启） |
| `KioskDesk-x86.exe` | 32 位客户端（32/64 位系统都能跑） |
| `KioskDesk-x64.exe` | 64 位客户端（仅 64 位系统） |
| `KioskDesk.cs` | 客户端源码（C# 3 / WinForms / .NET 3.5） |
| `kiosk.ini` | 目标列表 |
| `VirtViewer v11.0-256/` | 随包 SPICE 客户端（官方 virt-viewer 11.0 解压好，含 `bin\remote-viewer.exe`） |
| `build.bat` | 重建 KioskDesk-x86/x64.exe |
| `install.bat` | 备用：拷到 C:\KioskDesk 并设自启（管理员） |
| `app.ico` | exe 图标 |

## 配置 `kiosk.ini`

```
# SPICE (PVE 虚拟机):  名称|@pve配置文件名|VMID
明志楼|@mingzhi.ini|101

# RDP 直连:           名称|主机|用户名|密码(可空)
Windows教学机|192.168.3.101|student|
```

- SPICE 启动 `remote-viewer.exe --kiosk <vv>`：**强制全屏、无工具栏**
- RDP 用 `mstsc.exe /v:主机 /f`：全屏
- 断开后自动回到选择页；按 **F5** 重新加载配置

## 连接原理

SPICE：读 PVE 配置 → HTTPS（强制 TLS 1.2，自签证书忽略校验）调 API 取 `spiceproxy` 票据 → 按 `SpiceProxyRedirect` 把 proxy 主机名改写为 IP（`sdmu.edu.cn:3128 → 172.30.1.13:3128`）→ 生成 `kioskdesk_<vmid>.vv` → 启动 `remote-viewer.exe --kiosk` → 退出后回到选择页。

## 已实测

- `KioskDesk-Setup.exe`：隔离目录安装成功 → 7361 个文件（payload 7360 + uninstall.bat），约 7 秒，日志 `DoWork done`
- 客户端：点击「明志楼」→ `spice connect 明志楼 vmid=101 node=sdmu` → `remote-viewer.exe` 进程启动
- PVE API：9.2.2 / 节点 sdmu / VM 101·100·102 / spiceproxy OK
- KioskDesk 改用 .NET 4.x 编译（csc v4.0.30319）：TLS 1.2 在 .NET 4.5+ 运行时可用；安装程序本体仍为 .NET 3.5 以兼容更老的系统
- 未在开发机验证：Windows 7 实机、SPICE 画面（本机为 Win11）

## 已知限制

- **需要 .NET Framework 4.5+**（KioskDesk 用 .NET 4.x 编译：PVE 9 只接受 TLS 1.2，而 .NET 3.5 在 Win7 上无法开启 TLS 1.2 → 连接会报「基础连接已经关闭: 发送时发生错误」）。Win7 SP1 请安装 .NET Framework 4.5 或 4.8；Windows 10/11 通常已自带
- 未做代码签名：SmartScreen 对每个新 exe 首次提示一次
- 安装程序写 `HKCU\...\Run` 在受限沙箱里被拒（测试环境现象）；普通用户会话可写
- `KIOSKDESK_HOME` 环境变量可覆盖安装目录（默认 `%LOCALAPPDATA%\KioskDesk`）
