# PVE VDI Client — 瘦客户机套件（Linux / Windows）

把普通电脑变成 PVE 虚拟机瘦客户机：开机进入选择页 → 点击远程电脑 → 断开自动返回 → 可一键关闭本机。
上游 / upstream: [joshpatten/PVE-VDIClient](https://github.com/joshpatten/PVE-VDIClient) · Apache-2.0

## 目录 / Layout

| 目录 | 内容 | 适用 |
|---|---|---|
| `linux/` | `SdmuDesk-Linux-Setup.run`（Release 单文件安装器）、`installer/`（安装器源码）、`sdmudesk.c`（原生 C + GTK3 选择页）、`deploy_sdmudesk.sh`（源码部署）、`targets/*.ini`（每台 VM 一个配置） | Debian 12 / 13 瘦客户机 |
| `windows/` | `SdmuDesk-x86.exe` / `SdmuDesk-x64.exe`、`SdmuDesk.cs`、`targets\*.ini`、`install.bat`、`build.bat`、`VirtViewer v11.0-256/`（随包 SPICE 客户端） | Windows 7 瘦客户机 |
| `templates/` | 可选站点模板 `mingyuan.ini`（明远楼 PVE，**含 API Token 明文**，不随安装器安装） | 配置 |
| `docs/` | 本地维护文档（不入库）：`修改说明.md`、`agents_index.md`、**`SdmuDesk-Linux-Setup-Guide.pdf`（图文部署指南）**、`.docx` 源文件、**`SdmuDesk-Debian13-WSL-Demo.mp4`（v1.2.0 桌面双击启动、安装与回滚录屏）** | 参考 |

## Linux 瘦客户机（Debian 12 / 13）— SdmuDesk 原生选择页

Linux 版是 **原生 C + GTK3** 程序（`linux/sdmudesk.c`），与 Windows 版 `SdmuDesk` 同样的可视化选择页：开机直接显示目标卡片，点击哪张卡片就投影哪台虚拟机。全部为原生二进制与 Shell 脚本，**不需要 Python、pip 或 venv**。

> 图文版从按开机键开始：见 [docs/SdmuDesk-Linux-Setup-Guide.pdf](docs/SdmuDesk-Linux-Setup-Guide.pdf)（14 页，含安装器、选择页、连接虚拟机的实际截图、v1.1.0 防范/恢复附录与 v1.2.0 startx 桌面双击启动附录；可编辑源文件为同目录 `.docx`）。
>
> 实际安装与回滚录屏：见 [docs/SdmuDesk-Debian13-WSL-Demo.mp4](docs/SdmuDesk-Debian13-WSL-Demo.mp4)（149.9 秒，1600×1000：上方 1600×900 原始画面 + 下方独立字幕带，不遮挡终端；在 WSL 的 Debian 13 中从终端安装 git 开始，真实运行 v1.2.0 安装器的 9 个步骤，展示 startx 桌面图标并双击进入选择页、连接 VM 103，最后用 `sdmudesk-restore` 回滚到安装前状态）。

### 一键安装：Release 单文件安装器（推荐）

Release **`linux-v1.2.0`** 资产 **`SdmuDesk-Linux-Setup.run`**（约 51 KB，SHA256 `10fbad7395941a7dfffdbc533f8c221afca07916442a205c052ad88e13b7a10c`）是一个自解压可执行安装器，自带预编译程序、2 份 INI、桌面图标/启动器与交互式安装页、**`sdmudesk-restore` 回滚程序**。目标机**只需要先装 git**，其余环境全部由安装器用 apt 自动安装：

```bash
sudo apt update && sudo apt install -y git
git clone --depth 1 --branch linux-v1.2.0 https://gitee.com/AlanineKong/pve-vdiclient.git
cd pve-vdiclient
sudo ./linux/SdmuDesk-Linux-Setup.run
```

- GitHub 备选：`git clone --depth 1 --branch linux-v1.2.0 https://github.com/Alanine-gH/PVE-VDIClient.git`（目录为 `PVE-VDIClient`）
- 也可直接从 GitHub Release 下载同一个文件后运行：`chmod +x SdmuDesk-Linux-Setup.run && sudo ./SdmuDesk-Linux-Setup.run`
- 不是 root 时，安装器会自动用 `sudo` 重新运行（需要系统已有 sudo；否则请以 root 执行）

安装器先显示**交互式终端页面**（与 Windows 安装向导对应）：

```
  SdmuDesk Linux 安装程序 / Installer  v1.2.0
  系统/System  : Debian GNU/Linux 12 (bookworm) (x86_64)
  运行用户/User: syzx  (uid=1000, /home/...)
  自带目标/Targets: 2 个 INI / bundled INI files
  [1] 开始安装 / Install now
  [2] 更换运行用户 / Change kiosk user
  [3] 查看自带 INI 目标 / View bundled targets
  [4] 退出 / Quit
  [5] 恢复安装前状态 / Restore pre-install state
```

菜单顶部会提示“安装前自动快照，可随时回滚”。选择 `1` 后自动执行以下 9 个步骤，**不再询问或生成 INI**：

| 步骤 | 内容 |
|---|---|
| 1. 系统检查与安全预检 | 检查 Debian、x86_64、`apt-get`/`dpkg-query`/`apt-mark`、运行用户与 HOME、payload 二进制/恢复程序/INI 完整性、`/` 可用空间 ≥ 800 MB、`/var/lib` 与 `/opt` 可写；已有不完整快照目录时拒绝继续；`flock` 安装互斥锁防止两个安装器同时运行 |
| 2. 创建安装前快照 | 原子生成 `/var/lib/sdmudesk-preinstall/`：`backup.ok`、`manifest`（受管路径的 PRESENT/ABSENT）、`files/` 原文件与目录（含 symlink）、`packages.before`（dpkg 全量包名+版本）、`apt-hold.list`、`manual.before`（apt 手动安装标记）、`systemd-links.before`（default target、display-manager、getty override 链接）、`meta`；写入 `/etc/apt/preferences.d/99-sdmudesk-hold`，把全部已装包**固定为安装前版本**（Pin-Priority 1001）；安装 `sdmudesk-restore` 到 `/usr/local/bin`。若已有完整快照则**保留首次备份**，只刷新恢复程序与版本固定文件 |
| 3. 安装系统依赖 | apt 安装 `virt-viewer`、`xserver-xorg`、`xinit`、`x11-xserver-utils`、`xauth`、`openbox`、`xterm`、`dbus-x11`、`idesk`、文泉驿字体、`locales`、`sudo`、`udev` 以及运行时库（Debian 12：`libcurl4`；Debian 13：`libcurl4t64`；两者均用 `libjson-glib-1.0-0`）。使用 `--no-upgrade`、已装包版本 pin 与 `-t <Debian codename>` 稳定版套件，避免安全源或 `-dev` 工具链依赖把基础包顺带升级。安装后再次对比 `packages.before`：任一**原有包版本变化或缺失即报错中止** |
| 4. 配置中文环境 | locale 与字体缓存 |
| 5. 安装程序与 INI | 安装预编译的 `/opt/sdmudesk/sdmudesk`（48 KB，Debian 12 构建，无 gcc / 无 Python 运行时），创建 `/usr/local/bin/sdmudesk`；把 `targets/*.ini` 安装到 `/opt/sdmudesk/targets/`（属主为运行用户、权限 600；**已存在的 INI 不覆盖**） |
| 6. 配置开机自启 | `getty@tty1` 自登录 → `startx` → `openbox` + `idesk` 桌面；生成可双击的 SdmuDesk 桌面图标（`~/Desktop/SdmuDesk.desktop`、`~/.ideskrc`、`~/.idesktop/SdmuDesk.lnk`、`/opt/sdmudesk/sdmudesk.png`、`/opt/sdmudesk/sdmudesk-launch`）；停用 lightdm/gdm3/sddm，不经过显示管理器 |
| 7. 配置设备权限 | USB 重定向 udev 规则；`sudoers` 仅放行 `/sbin/poweroff`、`systemctl poweroff` |
| 8. 运行自检 | 动态库、targets、字体/locale、自启文件、程序版本与 `--check-api`；确认恢复程序和 `backup.ok` 存在 |
| 9. 完成收尾 | 写入并同步日志；完成页显示桌面启动文件路径、10 秒倒计时自动重启（`R` 立即重启、`C` 取消），并显示恢复命令 `sudo sdmudesk-restore` |

安装日志：`/var/log/sdmudesk-install.log`。安装器的“更换运行用户”只改 kiosk 运行用户，不改任何 INI。

### startx 桌面与双击启动（v1.2.0 新增）

- `startx` 的 `.xinitrc` 启动 `openbox` 与 `idesk` 桌面图标管理器，**进入桌面后不再自动启动全屏选择页**；桌面左上角生成 **SdmuDesk** 图标，**双击图标即进入全屏选择页**。
- 启动图标文件：
  - `~/Desktop/SdmuDesk.desktop`：标准 freedesktop 桌面项（可执行，`Exec=/opt/sdmudesk/sdmudesk-launch`，`Icon=/opt/sdmudesk/sdmudesk.png`）
  - `~/.ideskrc`、`~/.idesktop/SdmuDesk.lnk`：`idesk` 的桌面与图标配置（左键双击执行）
  - `/opt/sdmudesk/sdmudesk-launch`：启动包装脚本，清理 `WAYLAND_DISPLAY`、强制 `GDK_BACKEND=x11`、设置 `SDMUDESK_TARGETS` 与日志后 `exec` 主程序
- 选择页的“退出”按钮现在关闭选择页并回到 startx 桌面（`openbox` / `idesk` 保持运行），之后可再次双击桌面图标进入程序；不再回到文本终端。要结束整个图形会话可在终端执行 `pkill openbox` 或重启。
- 回归测试：Debian 13 WSL 上 `startx` 等价的 `.xinitrc` 会话中桌面图标正常显示；`xdotool` 在图标位置双击后主程序进程启动并显示选择页。
- `.ideskrc`、`.idesktop/SdmuDesk.lnk`、桌面文件均纳入安装前快照；`sdmudesk-restore` 回滚时一并移除并还原 `idesk` 之前的状态。

### 防范机制与一键恢复（v1.1.0 新增）

- **恢复程序**：安装时写入 `/usr/local/bin/sdmudesk-restore`，可随时回滚到安装 SdmuDesk 之前的 Debian：

  ```bash
  sudo sdmudesk-restore          # 显示影响范围，输入 y 确认
  sudo sdmudesk-restore -y       # 无人值守
  sudo sdmudesk-restore --help   # 用法
  ```

  安装器菜单的 `[5] 恢复安装前状态` 也会直接运行它。恢复程序执行 6 个阶段：
  1. 停止 `sdmudesk` 与 `remote-viewer` 进程；
  2. 按 `manifest` 把受管路径恢复为安装前原样（原文件/目录/symlink 放回），安装前不存在的路径删除；
  3. 还原 systemd 自启相关符号链接（`default.target`、`display-manager.service`、`lightdm.service`、`gdm3.service`、`sddm.service`、`getty@tty1.service`）；
  4. 对比当前 dpkg 与 `packages.before`：**卸载安装器新装的包**（含 `SUDO_FORCE_REMOVE=yes` 与仅针对这些新增包的 `--allow-remove-essential`，适配 Debian 13 minbase），对安装前已存在但版本变化的包尝试 `apt-get install --allow-downgrades` 恢复旧版本，并恢复 apt 手动标记；
  5. 重载 udev 规则、刷新 locale、清理临时文件；
  6. 全部成功后移除恢复程序自身、快照目录与安装/恢复日志，提示 `sudo reboot`。**若软件包阶段失败则保留快照与恢复程序并返回非 0**，修复后可直接重跑恢复程序，不会丢弃回滚能力。

- **受管路径**：`/opt/sdmudesk`、`/usr/local/bin/sdmudesk`、`/usr/local/bin/sdmudesk-restore`、`/etc/udev/rules.d/99-sdmudesk-usb.rules`、`/etc/apt/preferences.d/99-sdmudesk-hold`、`/etc/sudoers.d/sdmudesk-poweroff`、`/etc/systemd/system/getty@tty1.service.d` 及其 `autologin.conf`、`/etc/locale.gen`、`/etc/default/locale`、`/etc/X11/Xsession.d/95vdiclient-autostart`、`/etc/lightdm/lightdm.conf.d/50-autologin.conf`、运行用户 HOME 下的 `.bash_profile`、`.xinitrc`、`.config/autostart/vdiclient-kiosk.desktop`、`.ideskrc`、`.idesktop/SdmuDesk.lnk`、`Desktop/SdmuDesk.desktop`。
- **重复安装不会覆盖首次备份**：若 `/var/lib/sdmudesk-preinstall/backup.ok` 已存在，安装器保留首次安装前快照，只刷新恢复程序；若发现目录存在但没有 `backup.ok`（中断的不完整快照），安全预检会拒绝继续。
- **失败提示**：安装任一步骤失败时，安装器在错误页提示 `sudo sdmudesk-restore`，并保留日志；已完成的安装前快照可用于回滚。
- **验证结果**：在 Debian 12 (bookworm) 与 Debian 13 (trixie) chroot 中分别完成 v1.1.0 安装 → `sdmudesk-restore -y` 回滚：两次安装与恢复均返回 0；`virt-viewer`、`xserver-xorg`、`openbox`、`xterm` 与全部安装器新增包均被清除；回滚后的 `dpkg` 包名+版本列表与安装前基线 **diff 为 0**；程序、恢复程序、快照、udev 规则、sudoers 与 locale 改动均不存在。
- **边界说明**：快照保护的是安装器管理的路径、systemd 自启链接和软件包状态；不会回滚安装后用户自行新增的其他无关文件，也不备份用户 INI 的业务数据内容（安装前已存在的 INI 目录会整体保存在 `files/` 中，回滚时原样恢复）。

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
| 退出 | 确认后关闭选择页并回到 startx 桌面；再次双击桌面 SdmuDesk 图标即可重新进入（不再返回文本终端） |
| 日志 | `~/sdmudesk.log`、`~/sdmudesk-xinit.log` |

已做的验证（2026-12-27，WSL Ubuntu + Xvfb 1920×1080，真实 PVE 172.30.1.13）：

- 原生二进制 48 KB（strip 后 48,824 字节），`--check-targets` 两个目标均 PASS；`--check-api` 两个目标均 `[OK]`，代理改写为 `http://172.30.1.13:3128`
- 选择页中文渲染正常；点击「明志楼-win10」→ 真实打开 VM 103 的 Windows 10 桌面（1920×1080 全屏）→ 结束 viewer 后自动回到选择页，状态显示「已断开：明志楼-win10（再次点击即可重连）」
- 运行中新增第三个 ini → 按 F5 → 卡片从 2 张变为 3 张
- 部署脚本 `bash -n` 通过；生成的 `.bash_profile` / `.xinitrc` 通过 `dash -n`
- 在 **Debian 12 (bookworm) chroot** 中复核：部署脚本的完整 apt 包列表 `apt-get -s install` 全部可解析（rc=0）；gcc 12.2 + GTK3/curl/json-glib 编译成功（60 KB，未 strip）；`--check-targets` 两个目标 PASS
- **安装器 v1.2.0 实测（Debian 12 bookworm + Debian 13 trixie minbase chroot）**：分别完整运行 `SdmuDesk-Linux-Setup.run`（`SDMU_INSTALL_NO_REBOOT=1`，交互输入 `1`）→ 安装器 rc=0，9 步中的 8 步 OK、第 6 步“开机自启”因 chroot 无 systemd 显示 WARN；依赖（含 `idesk`）、程序、图标与启动包装、INI、快照、恢复程序、自启文件、桌面文件（`.xinitrc` / `.ideskrc` / `.idesktop/SdmuDesk.lnk` / `Desktop/SdmuDesk.desktop`）、sudoers 全部写入；`--check-api` 两个目标均 `[OK]`。随后执行 `sdmudesk-restore -y` → 返回 0，新增软件包（含 `idesk`）全部清除、回滚后的 `dpkg` 包名+版本列表与安装前基线 **diff=0**，`/opt`、恢复程序、快照、udev 规则、sudoers、locale 与桌面启动相关文件均清理干净。
- **真实 Debian 13 WSL（v1.2.0）**：`~/.xinitrc` 启动 openbox + idesk 桌面，显示 SdmuDesk 图标；`xdotool` 在图标位置双击后主程序成功启动并进入选择页（无需 Execute 二次确认）；`sudo sdmudesk-restore -y` 回滚成功，卸载 99 个新装包，包集合与安装前 450 个包完全一致，桌面图标/`.ideskrc`/`.idesktop`/`.desktop`/图标/启动包装均移除。
- **图文部署指南**：`docs/SdmuDesk-Linux-Setup-Guide.pdf` 共 14 页（1,516,787 字节，SHA256 `021fec565aafbc9e06b3aac3dd7dbd372efee54c40ab6f30b6793442c5937d77`），第 1–9 页原流程与截图，第 10–12 页 v1.1.0 防范/恢复附录，第 13–14 页 v1.2.0 startx 桌面图标与双击启动附录（含实际截图）；已用 Poppler 渲染检查封面、步骤表与新增页面。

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
| PVE | API Token 需要 `VM.Audit`、`VM.Console` 权限（创建时取消「特权分离」，或单独授权） |
| VM | 显示器选择 `SPICE (qxl)`，连接前 VM 需处于运行状态 |
| 网络 | 瘦客户机可达 PVE 的 `8006`（API）与 SPICE 代理 `3128`；代理为主机名时写进 INI 的 `[SpiceProxyRedirect]` |
| 可选 | USB 重定向默认关闭；确需 U 盘重定向时在 INI 的 `[AdditionalParameters]` 打开并确认客户机支持 |

## 许可 / License

Apache-2.0，见 `LICENSE`。基于 joshpatten/PVE-VDIClient 修改。
