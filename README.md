# PVE VDI Client — Debian 瘦客户机 Kiosk

把一台 Debian 13 精简机变成 PVE 虚拟机瘦客户机：开机自动登录、进入 SPICE 桌面、U 盘插入即重定向、客户机内一键断开并关闭瘦客户机。

上游 / Upstream: [joshpatten/PVE-VDIClient](https://github.com/joshpatten/PVE-VDIClient) · Apache-2.0

![VDI View](screenshots/vdiview.png)

## 目录结构 / Layout

| 文件 | 作用 |
|---|---|
| `vdiclient.py` | 主程序：登录 → VM 列表 → 拉起 remote-viewer（跨平台 GUI） |
| `deploy_kiosk.sh` | **唯一部署脚本**：两种模式在运行时选择，不接受任何参数 |
| `selfcheck.sh` | 部署后自检（两种模式共用），输出 PASS/WARN/FAIL 与修复命令 |
| `poweroff_watchdog.py` | 瘦客户机看门狗：收到关机请求或会话断开 → 双语读秒 10 秒 → 关机（ESC 取消） |
| `shutdown.desktop` | 拷到**客户机桌面**的一键关机启动器 |
| `教学桌面.desktop` | 桌面启动器**源文件**（部署时拷到桌面目录） |
| `teaching-desktop.svg` | 桌面图标**源文件**（部署时拷到 `/usr/local/share/icons`） |
| `vdiclient.ini.template` | 配置模板（中文注释） |
| `screenshots/` `vdiclient.png` `vdiicon.ico` | 截图与图标 |

## 部署 / Deploy

```bash
sudo bash deploy_kiosk.sh
```

**不接受任何命令行参数，也不读环境变量**——所有选择都在运行时询问：

| 询问项 | 说明 |
|---|---|
| 部署模式 | `1` lightdm：自动登录后直接进 VM（零交互）；`2` startx：进桌面，点「教学桌面」或终端敲 `vdi` 再进 VM（可维护） |
| 连接信息 | PVE IP、端口、认证后端、用户名、Token 名、Token 值、auto_vmid |
| 运行用户 | Kiosk 普通用户名，回车自动创建 `kiosk` |
| 是否重建 ini | 已有有效 ini 时问 `K` 保留 / `R` 重新生成（旧文件备份为 `.bak.<时间戳>`） |

已有 `vdiclient.ini` 时连接信息自动读入，不再逐个询问。脚本幂等，可反复运行。

部署脚本自动完成：系统依赖 → venv + pip 七源回退 → 生成并校验 ini（损坏自动备份重生成）→ 探测并改写 SPICE Proxy → USB udev `0666` → 开机自启 → SSH 密钥 + sudoers（仅放行 poweroff）→ 经 PVE guest agent 把断开文件推入客户机 → `selfcheck.sh` 自检（FAIL 即中止并给修复命令）。

## 站点模板 / Site templates

`templates/` 下每个 `.ini` 是一个站点预设（PVE 地址 + Token + VMID）。部署脚本启动时会列出这些模板，输入序号即套用；也可以直接拷贝：

```bash
cp templates/mingzhi.ini /opt/pve-vdiclient/vdiclient.ini
```

| 模板 | 站点 |
|---|---|
| `mingyuan.ini` | 明远楼 `10.64.31.211` |
| `mingzhi.ini` | 明志楼 `172.30.1.13` |

模板含 API Token 明文，`/templates/` 已在 `.gitignore` 中，**不要提交到仓库**。要改地址/Token 直接编辑模板文件，重跑部署即生效。

## 前置条件 / Prerequisites

| 位置 | 要求 |
|---|---|
| PVE | API Token 权限：`VM.Audit` `VM.Console` `VM.PowerMgmt`；创建 Token 时取消「特权分离」 |
| VM | 显示器设为 `SPICE (qxl)` |
| VM | 选项 → **QEMU Guest Agent** 勾选「使用 QEMU Guest Agent」 |
| VM | 客户机内 `sudo apt install qemu-guest-agent spice-vdagent` 并 enable |
| VM | 勾选 Agent 后必须**关机再启动**（VM 内 reboot 无效），否则 `/dev/virtio-ports/org.qemu.guest_agent.0` 不出现 |
| PVE | USB 直通：VM 硬件 → 添加 → USB 设备 → 勾 usb3 |

## 一键关机 / One-click poweroff

SPICE 通道不经过客户机网卡，客户机无法直接断开连接，因此走反向通道：

1. 客户机内双击 `shutdown.desktop`（等效于 `touch /tmp/vdi-poweroff-request`）
2. 瘦客户机看门狗 ≤3 秒读到标记 → 弹出中英双语读秒窗（10 秒）
3. 按 **ESC** 取消；倒计时结束自动关机瘦客户机，VM 继续运行

`shutdown.desktop` 拷到 deepin 桌面后需 `chmod +x`；`Icon=` 可改为自定义图标绝对路径。
`remote-viewer` 退出（会话断开）也会触发同一读秒流程。

## 配置 / Config

完整注释见 `vdiclient.ini.template`。关键项：

| 段 | 键 | 说明 |
|---|---|---|
| `[General]` | `kiosk` | 隐藏关闭按钮（瘦客户机建议 `True`） |
| | `viewer_kiosk` | `True` 隐藏 remote-viewer 顶部菜单；调试设 `False` |
| | `inidebug` | 连接前显示 SPICE ini，排查 USB 参数是否写入 |
| | `guest_type` | `both` / `qemu` / `lxc` |
| `[Hosts.PVE]` | `hostpool` | JSON：`"IP" : 端口`，注意保留缩进 |
| | `auth_backend` `user` `token_name` `token_value` | `user` 只写 `root`，realm 由程序拼接 |
| | `auto_vmid` | 开机自动连接的 VMID |
| `[SpiceProxyRedirect]` | `代理:3128 = PVE_IP:3128` | 部署时自动探测写入 |
| `[AgentPush]` | 三个路径 | 断开文件的推送源，部署时自动写入 |
| `[AdditionalParameters]` | `enable-usbredir` / `enable-usb-autoshare` | USB 重定向；布尔值自动转 `0/1`（vv 文件格式要求） |

命令行：`vdiclient.py --config_location /opt/PVE-VDIClient/vdiclient.ini`，另支持 `--list_themes` `--config_type http` `--ignore_ssl`。

## 排障 / Troubleshooting

| 现象 | 处理 |
|---|---|
| `No parsable sections in ...ini` | ini 为空或损坏。先 `df -h /opt` 查磁盘，再 `sudo rm /opt/PVE-VDIClient/vdiclient.ini` 重跑部署 |
| 部署报 `qemu-guest-agent 不可用 (HTTP 500)` | PVE 未勾 Agent 开关，或客户机内服务未启动；勾选后**冷启动** VM |
| `A dependency job for qemu-guest-agent.service failed` | `ls /dev/virtio-ports/` 缺 `org.qemu.guest_agent.0` → 冷启动 VM |
| 客户机内 `ssh: connect to host ... port 22: timed out` | 已改用标记文件方案，不再需要客户机→瘦客户机 SSH；确认看门狗在运行 |
| 打开 SPICE 后全屏卡死、键鼠无响应 | PVE 返回的代理常是**主机名**（如 `sdmu.edu.cn:3128`），校园网 DNS 解析不到就一直卡在连接。在 `[SpiceProxyRedirect]` 里映射到可达 IP（`sdmu.edu.cn:3128 = 172.30.1.13:3128`）；vdiclient 也会自动兜底并弹窗提示 |
| `No QEMU guest agent configured` (500) | VM 选项未勾选 QEMU Guest Agent。勾选后**关机再启动**（reboot 无效），VM 内 `apt install qemu-guest-agent` 并 enable；否则断开文件推送与 `点我关机.sh` 都不可用 |
| 屏幕/终端里中文全是方块 □ | 缺 UTF-8 locale 或中文字体。部署脚本会装 `fonts-wqy-zenhei` 并生成 `zh_CN.UTF-8`；若仍乱码：`locale-gen` + `fc-cache -f` + 注销重登。所有输出都有英文对照，乱码时看英文即可 |
| USB 插入无反应 | 设 `inidebug = True` 检查生成的 ini 是否含 usb 参数；确认 VM 勾了 usb3 |
| startx 变体终端收不到键盘 | 无窗口管理器所致；装 `openbox` 并改 `.xinitrc` 为 `exec openbox-session` |

日志：瘦客户机 `~/vdiclient.log`、`~/watchdog.log`。

## 许可 / License

Apache-2.0，见 `LICENSE`。基于 joshpatten/PVE-VDIClient 修改。
