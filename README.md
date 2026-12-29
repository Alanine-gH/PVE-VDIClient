<div align="center">

<!-- 可选：将自定义图标放到 docs/logo.png 后，把下方 img src 改为 docs/logo.png -->
<img src="windows/app.ico" width="120" alt="PVE 瘦客户机套件 · PVE-VDIClient" />

# PVE 瘦客户机套件 · PVE-VDIClient

**把普通电脑变成 Proxmox VE 虚拟机瘦客户机（Linux GTK3 / Windows 客户端）**

开机进入选择页 -> 点击远程虚拟机 -> 断开自动返回 -> 可一键关机。
复刻自 joshpatten/PVE-VDIClient，扩展了 Debian 12/13 原生 C + GTK3（SdmuDesk）与 Windows 7 瘦客户机套件。

[![Stars](https://img.shields.io/github/stars/Alanine-gH/PVE-VDIClient?style=flat-square&logo=github&color=4C8BF5)](https://github.com/Alanine-gH/PVE-VDIClient/stargazers) [![License](https://img.shields.io/badge/license-Apache--2.0-blue?style=flat-square)](./LICENSE) ![platform](https://img.shields.io/badge/platform-Linux%20%7C%20Windows-4C8BF5?style=flat-square) ![upstream](https://img.shields.io/badge/upstream-joshpatten%2FPVE-VDIClient-2EA44F?style=flat-square) ![client](https://img.shields.io/badge/client-SPICE%20%2F%20GTK3-F59E0B?style=flat-square)

[简介](#简介) · [目录结构](#目录结构) · [安全提醒](#安全配置提醒) · [许可](#许可证)

</div>

---

> 本仓库复刻并扩展自 [joshpatten/PVE-VDIClient](https://github.com/joshpatten/PVE-VDIClient)（Apache-2.0）。

> **安全提醒**：上游快照及原 README 提到 `templates/mingyuan.ini` 可能包含明文配置模板，请勿在公开分支提交或复用真实 PVE API Token，部署时请务必使用独立低权限凭据并及时轮换。

## 简介

`PVE-VDIClient` 用于将普通 PC 或旧电脑快速改造为面向 **Proxmox VE（PVE）** 虚拟桌面的瘦客户机终端，支持 Linux（Debian 12/13 原生 C + GTK3 选择页 `SdmuDesk`）与 Windows（含随包 SPICE 客户端）双平台场景。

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
