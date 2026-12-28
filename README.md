# PVE VDI Client — 瘦客户机套件（Linux / Windows）

把普通电脑变成 PVE 虚拟机瘦客户机：开机进入选择页 → 点击远程电脑 → 断开自动返回 → 可一键关闭本机。
上游 / upstream: [joshpatten/PVE-VDIClient](https://github.com/joshpatten/PVE-VDIClient) · Apache-2.0

## 目录 / Layout

| 目录 | 内容 | 适用 |
|---|---|---|
| `core/` | `vdiclient.py`（旧版 Python 客户端）、`poweroff_watchdog.py`、`requirements.txt`、`vdiclient.ini.template`、图标 | 旧版 Linux 部署仍在使用，保留不动 |
| `linux/` | **`SdmuDesk-Linux-Setup.run`（Release 单文件安装器）、`installer/`（安装器源码）、`sdmudesk.c`（原生 C + GTK3 选择页）、`deploy_sdmudesk.sh`（源码部署）、`targets/*.ini`（每台 VM 一个配置）**；`deploy_kiosk.sh` / `selfcheck.sh` 为旧版 Python 部署 | Debian 12 / 13 瘦客户机 |
| `windows/` | `SdmuDesk-x86.exe` / `SdmuDesk-x64.exe`、`SdmuDesk.cs`、`targets\*.ini`、`install.bat`、`build.bat`、`VirtViewer v11.0-256/`（随包 SPICE 客户端） | Windows 7 瘦客户机 |
| `templates/` | 各校区 PVE 配置模板（`mingzhi.ini` 等，**含 API Token 明文**） | 配置 |
| `docs/` | 本地维护文档（不入库） | 参考 |

## Linux 瘦客户机（Debian 12 / 13）— SdmuDesk 原生选择页

Linux 版已整体重写为 **原生 C + GTK3** 程序（`linux/sdmudesk.c`），与 Windows 版 `SdmuDesk` 同样的可视化选择页：开机直接显示目标卡片，点击哪张卡片就投影哪台虚拟机；不再经过原来的大型 Python 客户端，也不需要 pip / venv。旧版 `deploy_kiosk.sh` 与 `core/` 保留给已有部署，不影响新版本。

### 一键安装：Release 单文件安装器（推荐）

Release **`linux-v1.0.0`** 资产 **`SdmuDesk-Linux-Setup.run`**（约 38 KB，SHA256 `02e33cc2d12ee91cf00c2cf7cdc3a73aac2de7a34d176eea27ca6b293a63bc41`）是一个自解压可执行安装器，自带预编译程序、2 份 INI 和交互式安装页。目标机**只需要先装 git**，其余环境全部由安装器用 apt 自动安装：

```bash
sudo apt update && sudo apt install -y git
git clone --depth 1 --branch linux-v1.0.0 https://github.com/Alanine-gH/PVE-VDIClient.git
cd PVE-VDIClient
sudo ./linux/SdmuDesk-Linux-Setup.run
```

- GitHub 连接不稳定时用 Gitee 镜像：`git clone --depth 1 --branch linux-v1.0.0 https://gitee.com/AlanineKong/pve-vdiclient.git`
- 也可直接从 GitHub Release 下载同一个文件后运行：`chmod +x SdmuDesk-Linux-Setup.run && sudo ./SdmuDesk-Linux-Setup.run`
- 不是 root 时，安装器会自动用 `sudo` 重新运行（需要系统已有 sudo；否则请以 root 执行）

安装器先显示**交互式终端页面**（与 Windows 安装向导对应）：

```
  SdmuDesk Linux 安装程序 / Installer  v1.0.0
  系统/System  : Debian GNU/Linux 12 (bookworm) (x86_64)
  运行用户/User: syzx  (uid=1000, /home/...)
  自带目标/Targets: 2 个 INI / bundled INI files
  [1] 开始安装 / Install now
  [2] 更换运行用户 / Change kiosk user
  [3] 查看自带 INI 目标 / View bundled targets
  [4] 退出 / Quit
```

选择 `1` 后自动执行以下步骤，**不再询问或生成 INI**：

| 步骤 | 内容 |
|---|---|
| 依赖 | apt 安装 `virt-viewer`、`xserver-xorg`、`xinit`、`openbox`、`xterm`、`dbus-x11`、文泉驿字体、`locales`、`sudo`、`libcurl4-openssl-dev`、`libjson-glib-dev`（保证 Debian 12/13 运行时库齐全） |
| 程序 | 安装预编译的 `/opt/sdmudesk/sdmudesk`（48 KB，Debian 12 构建，无 gcc / 无 Python 运行时），创建 `/usr/local/bin/sdmudesk` |
| INI | 把安装器自带的 `targets/*.ini` 安装到 `/opt/sdmudesk/targets/`，属主为运行用户、权限 600；**已存在的 INI 不覆盖** |
| 自启 | `getty@tty1` 自登录 → `startx` → `openbox` → 全屏选择页；停用 lightdm/gdm3/sddm，不经过显示管理器 |
| 权限 | USB 重定向 udev 规则；`sudoers` 仅放行 `/sbin/poweroff`、`systemctl poweroff` |
| 自检 | 动态库、targets、字体/locale、自启文件；`sdmudesk --check-api` 验证每个目标的 PVE 登录、VMID 定位和 SPICE 代理可达 |
| 重启 | 完成页显示 **10 秒倒计时并自动重启**（`R` 立即重启、`C` 取消）；重启后直接进入可视化选择页 |

安装日志：`/var/log/sdmudesk-install.log`。安装器的“更换运行用户”只改 kiosk 运行用户，不改任何 INI。

### 从源码部署（开发 / 无 Release 时）

```bash
sudo bash linux/deploy_sdmudesk.sh
```

该脚本在目标机现场 `gcc -O2` 编译并安装到相同位置，交互询问一次运行用户；适合改源码后部署。Release 安装器不依赖它，也不需要目标机有编译器。

### 目标配置：`targets/*.ini`

**文件名（去掉 `.ini`）就是卡片上显示的名字**，每个 ini 是一台可连接的虚拟机，也是完整配置。仓库自带示例（`linux/targets/`，安装器/源码部署仅在新装时复制到 `/opt/sdmudesk/targets/`）：

| 文件 | 卡片 | 目标 |
|---|---|---|
| `明志楼.ini` | 明志楼 | 172.30.1.13 / VM 100 |
| `明志楼-win10.ini` | 明志楼-win10 | 172.30.1.13 / VM 103（win10-02） |

- 新增一台：复制一个 ini，改文件名和 `auto_vmid`（必要时改 PVE 地址 / Token），放到 `/opt/sdmudesk/targets/`，在选择页按 **F5** 立即重载，无需重启
- 修改已有：直接编辑 `/opt/sdmudesk/targets/*.ini`，按 **F5** 或重启后生效
- 字段与 Windows 版一致：`[General]`（`kiosk` / `fullscreen` / `viewer_kiosk` / `inidebug`）、`[Hosts.PVE]`（`hostpool` / `user` / `auth_backend` / `token_name` / `token_value` / `auto_vmid`）、`[SpiceProxyRedirect]`、`[AdditionalParameters]`（原样写入 `.vv`，`true/false` 转 `1/0`）
- 自带的 Linux 示例默认 **关闭** 自动 USB 重定向（`enable-usbredir = false`、`enable-usb-autoshare = false`），避免 RTL9210 等 USB 硬盘盒被自动转发给客户机后弹出「USB 重新定向错误 … rejected by host」；确需 U 盘重定向时再改成 `true`
- 含 API Token 明文（与 Windows 版 `targets/` 一样由校内仓库管理），文件权限 600，仅限校内使用

### 操作

| 操作 | 效果 |
|---|---|
| 点击卡片 | 调 PVE API 取 SPICE 票据 → `remote-viewer --full-screen` 全屏连接；`viewer_kiosk = True` 时改用 `--kiosk` |
| 断开 | `viewer_kiosk = False` 时鼠标移到屏幕顶部出现工具栏，点 **Disconnect**；退出后自动回到选择页并提示「已断开：…（再次点击即可重连）」 |
| F5 | 重新扫描 `targets/*.ini` |
| 关闭电脑 | 确认后 `sudo -n /sbin/poweroff` 关闭瘦客户机 |
| 退出 | 确认后停在文本终端；重新进入：`sudo reboot` 或 `rm -f /tmp/sdmudesk-exit && startx` |
| 日志 | `~/sdmudesk.log`、`~/sdmudesk-xinit.log` |

已做的验证（2026-12-27，WSL Ubuntu + Xvfb 1920×1080，真实 PVE 172.30.1.13）：

- 原生二进制 66 KB，`--check-targets` 两个目标均 PASS；`--check-api` 两个目标均 `[OK]`，代理改写为 `http://172.30.1.13:3128`
- 选择页中文渲染正常；点击「明志楼-win10」→ 真实打开 VM 103 的 Windows 10 桌面（1920×1080 全屏）→ 结束 viewer 后自动回到选择页，状态显示「已断开：明志楼-win10（再次点击即可重连）」
- 运行中新增第三个 ini → 按 F5 → 卡片从 2 张变为 3 张
- 部署脚本 `bash -n` 通过；生成的 `.bash_profile` / `.xinitrc` 通过 `dash -n`
- 在 **Debian 12 (bookworm) chroot** 中复核：部署脚本的完整 apt 包列表 `apt-get -s install` 全部可解析（rc=0）；gcc 12.2 + GTK3/curl/json-glib 编译成功（60 KB，未 strip）；`--check-targets` 两个目标 PASS
- **安装器实测**：在 Debian 12 (bookworm) 与 Debian 13 (trixie) 的 minbase chroot 中分别完整运行 `SdmuDesk-Linux-Setup.run`（`SDMU_INSTALL_NO_REBOOT=1`，交互输入 `1`）→ 安装器 rc=0，依赖安装/程序/INI/自启文件/sudoers 全部写入，`ldd` 无缺失库，`--check-api` 两个目标均 `[OK]`；重复运行时已有 INI 保持不变；退出后临时 payload 目录已清理。chroot 没有 systemd，因此第 5 步“开机自启”在 chroot 中显示 WARN（systemctl 无法执行），真实 Debian 系统上会执行 systemd enable 并自动重启（实机重启仍需现场验收）

> 旧版 `linux/deploy_kiosk.sh`（lightdm / startx 两种模式 + Python `vdiclient.py`）仍保留在仓库中；本文档上面描述的是新的默认 Linux 版本。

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

## 旧版 Python 客户端的一键关机（仅 `deploy_kiosk.sh`）

- 客户机桌面 `点我关机.sh`（自动推送）或 `shutdown.desktop`
- 瘦客户机看门狗每 3 秒经 PVE guest agent 轮询标记，命中后弹出中英双语读秒窗（10 秒），**ESC 取消**，超时自动关机瘦客户机
- `remote-viewer` 退出（会话断开）同样触发读秒；稳定运行 ≥60 秒的会话才会计入，启动期闪退不会误关机
- 新版原生选择页不使用 guest agent，也不运行该看门狗；断开 viewer 回到选择页，不自动关机

## 许可 / License

Apache-2.0，见 `LICENSE`。基于 joshpatten/PVE-VDIClient 修改。
