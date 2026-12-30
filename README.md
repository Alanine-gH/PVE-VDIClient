<div align="center">

<!-- 可选：将自定义图标放到 docs/logo.png 后，把下方 img src 改为 docs/logo.png -->
<img src="windows/app.ico" width="120" alt="PVE 瘦客户机套件 · PVE-VDIClient" />

# PVE 瘦客户机套件 · PVE-VDIClient

**把普通电脑变成 Proxmox VE 虚拟机瘦客户机（Linux GTK3 / Windows 客户端）**

开机进入选择页 -> 点击远程虚拟机 -> 断开自动返回 -> 可一键关机。
复刻自 joshpatten/PVE-VDIClient，扩展了 Debian 12/13 原生 C + GTK3（SdmuDesk）与 Windows 7 瘦客户机套件。

[![Stars](https://img.shields.io/github/stars/Alanine-gH/PVE-VDIClient?style=flat-square&logo=github&color=4C8BF5)](https://github.com/Alanine-gH/PVE-VDIClient/stargazers) [![License](https://img.shields.io/badge/license-Apache--2.0-blue?style=flat-square)](./LICENSE) ![platform](https://img.shields.io/badge/platform-Linux%20%7C%20Windows-4C8BF5?style=flat-square) ![upstream](https://img.shields.io/badge/upstream-joshpatten%2FPVE-VDIClient-2EA44F?style=flat-square) ![client](https://img.shields.io/badge/client-SPICE%20%2F%20GTK3-F59E0B?style=flat-square)

[简介](#简介) · [最新版安装](#最新版安装v101) · [目录结构](#目录结构) · [安全提醒](#安全配置提醒) · [许可](#许可证)

</div>

---

> 本仓库复刻并扩展自 [joshpatten/PVE-VDIClient](https://github.com/joshpatten/PVE-VDIClient)（Apache-2.0）。

> **版本提醒**：请务必使用最新版 **`v1.0.1`**（Linux 组件 `v1.2.2` / Windows 组件 `v1.1.0`）。旧版 `v1.0.0`（Linux `v1.2.1` 及更早）在已更新 `dbus-daemon` 的 Debian 13 上会触发 `dbus-x11` 依赖冲突报错，现已修复。

> **安全提醒**：上游快照及原 README 提到 `templates/mingyuan.ini` 可能包含明文配置模板，请勿在公开分支提交或复用真实 PVE API Token，部署时请务必使用独立低权限凭据并及时轮换。

## 简介

`PVE-VDIClient` 用于将普通 PC 或旧电脑快速改造为面向 **Proxmox VE（PVE）** 虚拟桌面的瘦客户机终端，支持 Linux（Debian 12/13 原生 C + GTK3 选择页 `SdmuDesk`）与 Windows（含随包 SPICE 客户端）双平台场景。

## 最新版安装（`v1.0.1`）

| 平台 | 组件版本 | 安装资产 | 大小 | SHA256 |
| :--- | :--- | :--- | :--- | :--- |
| Linux（Debian 12/13） | `v1.2.2` | `SdmuDesk-Linux-Setup.run` | 54,769 字节 | `ed2623914380f853d2aa3d8b0d6a2a5ba1efb12b3a1062198a874dcd1b10a9c2` |
| Windows（Win7 SP1–Win11） | `v1.1.0` | `SdmuDesk-Setup.exe` | 215,047,168 字节 | `718b1f8d90d5f00e98beae63c0791bdd0d6b540e720ef41a14363ca9fe62f81c` |

发布页：
- GitHub 最新版（`v1.0.1`）：https://github.com/Alanine-gH/PVE-VDIClient/releases/tag/v1.0.1
- Gitee 发布页（Windows 分卷及历史附件）：https://gitee.com/AlanineKong/pve-vdiclient/releases （Git 标签 `v1.0.1` 已同步，可直接用下方 `git clone` 命令拉取）

### Linux 全新安装（Gitee 镜像，国内推荐）

```bash
sudo apt update && sudo apt install -y git
git clone --depth 1 --branch v1.0.1 https://gitee.com/AlanineKong/pve-vdiclient.git
cd pve-vdiclient
sudo ./linux/SdmuDesk-Linux-Setup.run
```

### Linux 全新安装（GitHub）

```bash
sudo apt update && sudo apt install -y git
git clone --depth 1 --branch v1.0.1 https://github.com/Alanine-gH/PVE-VDIClient.git
cd PVE-VDIClient
sudo ./linux/SdmuDesk-Linux-Setup.run
```

### 已拉取旧版仓库并遇到 `dbus-x11` 报错时（原地升级重跑）

```bash
cd ~/pve-vdiclient
git fetch --depth 1 origin tag v1.0.1
git checkout v1.0.1
sudo ./linux/SdmuDesk-Linux-Setup.run
```

> 若当前已是 `root` 终端（系统未装 `sudo` 时），去掉命令前的 `sudo ` 直接执行即可；若旧仓库是从 GitHub 克隆的，将原地升级第一行改为 `cd ~/PVE-VDIClient`。如需完全回滚到安装前状态，执行 `sudo sdmudesk-restore`。

### Windows 安装

Windows 组件 `v1.1.0` 无变更，直接下载 [`SdmuDesk-Setup.exe`](https://github.com/Alanine-gH/PVE-VDIClient/releases/download/v1.0.0/SdmuDesk-Setup.exe)（Gitee 因单文件 100 MB 限制请从 Gitee 发布页下载 `part1/part2/part3` 与 `join_windows_setup.cmd` 合并），核对 SHA256 后双击运行，详见 [windows/README.md](./windows/README.md)。

### Linux v1.2.2 变更（随 `v1.0.1` 发布）

- 修复 Debian 12/13 上基础包（如 `dbus-daemon`）提前通过安全源更新后，`-t <codename>` 与 `99-sdmudesk-hold` 二进制版本锁定导致的 `dbus-x11` 依赖冲突。
- `99-sdmudesk-hold` 新增 `src:<源包>` 版本固定（`Pin-Priority: 995`，高于 `-t <codename>` 的 `990`），新装同源配套包自动匹配已装版本，同时保持已有包零升级/零变更。
- 重跑安装器时自动基于原始 `packages.before` 刷新 `apt-hold.list` 与 `/etc/apt/preferences.d/99-sdmudesk-hold`（保留首次快照不变）。
- 当镜像中已移除旧安全版本时，自动按顺序安全回退，必要时跳过可选的 `dbus-x11`（`.xinitrc` 已具备无 `dbus-launch` 保护）。

## 目录结构

| 目录 | 说明 | 适用系统 |
| :--- | :--- | :--- |
| `linux/` | `sdmudesk.c`、`deploy_sdmudesk.sh`、安装器源码与 `targets/*.ini` | Debian 12 / 13 |
| `windows/` | `SdmuDesk.cs`、可执行构建脚本、`targets\*.ini` 与 SPICE 客户端 | Windows 7 / 瘦客户机 |
| `templates/` | 可选站点配置模板（不含默认安装） | 配置参考 |

## 安全配置提醒

- 部署前请在 PVE 控制台创建仅具备目标 VM 查看/连接权限的专用 Token，切勿使用 `root@pam` 全权凭据。
- 如需公开 Fork 或分享配置，请先排查并剥离 `templates/` 中的敏感字段，仅保留脱敏示例。

## 许可证

遵循 [Apache-2.0](./LICENSE) 开源协议。
