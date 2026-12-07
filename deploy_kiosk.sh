#!/bin/bash
# deploy_kiosk.sh — PVE-VDIClient Debian 13 (Trixie) Kiosk 一键部署脚本
# 用法: sudo bash deploy_kiosk.sh
# 作者: Alanine-KongShuo
# 说明: 脚本可重复执行(幂等)，已存在的配置不会被覆盖，只补缺失部分。
set -euo pipefail

APP_DIR="/opt/PVE-VDIClient"
CONFIG_FILE="${APP_DIR}/vdiclient.ini"
UDEV_RULE="/etc/udev/rules.d/99-usb-redirect.rules"
KIOSK_USER="${KIOSK_USER:-}"
VENV_PY="${APP_DIR}/venv/bin/python"

# ---------- 0. root 检查 ----------
if [ "$(id -u)" -ne 0 ]; then
    echo "[ERROR] 请使用 root 运行: sudo bash $0" >&2
    exit 1
fi

# ---------- 1. 系统依赖 ----------
echo "[1/7] 安装系统依赖..."
export DEBIAN_FRONTEND=noninteractive
apt update
apt install -y git python3 python3-venv python3-pip virt-viewer lightdm lightdm-gtk-greeter xserver-xorg x11-xserver-utils

# ---------- 2. 克隆/更新项目 ----------
echo "[2/7] 准备项目目录 ${APP_DIR}..."
if [ -d "${APP_DIR}/.git" ]; then
    git -C "${APP_DIR}" pull --ff-only || echo "[WARN] git pull 失败，沿用现有代码"
else
    rm -rf "${APP_DIR}"
    git clone https://github.com/joshpatten/PVE-VDIClient.git "${APP_DIR}"
fi

# ---------- 3. 虚拟环境 ----------
echo "[3/7] 创建 Python 虚拟环境并安装依赖..."
if [ ! -x "${VENV_PY}" ]; then
    python3 -m venv "${APP_DIR}/venv"
fi
"${VENV_PY}" -m pip install --upgrade pip -q
"${VENV_PY}" -m pip install -r "${APP_DIR}/requirements.txt" -q
# 国内网络可取消下一行注释以切换清华镜像:
# "${VENV_PY}" -m pip install -r "${APP_DIR}/requirements.txt" -q -i https://pypi.tuna.tsinghua.edu.cn/simple

# ---------- 4. 生成配置文件 ----------
echo "[4/7] 生成配置文件 ${CONFIG_FILE}..."
if [ -f "${CONFIG_FILE}" ]; then
    echo "      已存在，跳过（不覆盖）。请手动确认 hostpool / token 等字段。"
else
    cp "${APP_DIR}/vdiclient.ini.example" "${CONFIG_FILE}"
    echo "      已从模板生成占位配置，部署完成后请编辑:"
    echo "      nano ${CONFIG_FILE}"
fi
chmod 600 "${CONFIG_FILE}"   # 含 token_value，限制为 root 可读

# ---------- 5. USB 重定向 udev 规则 ----------
echo "[5/7] 配置 USB 设备访问权限 (udev)..."
cat > "${UDEV_RULE}" <<'EOF'
# PVE-VDIClient USB 重定向: 允许普通用户访问 usb 设备节点
SUBSYSTEM=="usb", MODE="0666"
SUBSYSTEM=="usb_device", MODE="0666"
EOF
udevadm control --reload-rules
udevadm trigger || true
echo "      已写入 ${UDEV_RULE}"
echo "      [安全提示] MODE=0666 允许本机所有用户读写所有 USB 设备。"
echo "      更严格的替代方案见文档: docs/部署说明.md (plugdev 组方案)。"

# ---------- 6. 确定 Kiosk 用户 ----------
echo "[6/7] 配置开机自启..."
if [ -z "${KIOSK_USER}" ]; then
    read -r -p "输入运行 Kiosk 的普通用户名 (回车使用当前非 root 用户): " KIOSK_USER
fi
if [ -z "${KIOSK_USER}" ] || [ "${KIOSK_USER}" = "root" ]; then
    KIOSK_USER="$(logname 2>/dev/null || echo '')"
fi
if [ -z "${KIOSK_USER}" ]; then
    echo "[ERROR] 无法确定 Kiosk 用户，请用 KIOSK_USER=xxx sudo bash $0 重跑" >&2
    exit 1
fi
KIOSK_HOME="$(getent passwd "${KIOSK_USER}" | cut -d: -f6)"
if [ -z "${KIOSK_HOME}" ] || [ ! -d "${KIOSK_HOME}" ]; then
    echo "[ERROR] 用户 ${KIOSK_USER} 不存在" >&2
    exit 1
fi
echo "      Kiosk 用户: ${KIOSK_USER}"

# 6a. lightdm 自动登录 (开机直达桌面，无需输密码)
LIGHTDM_CONF="/etc/lightdm/lightdm.conf.d/50-autologin.conf"
mkdir -p /etc/lightdm/lightdm.conf.d
cat > "${LIGHTDM_CONF}" <<EOF
[Seat:*]
autologin-user=${KIOSK_USER}
autologin-user-timeout=0
autologin-session=lightdm-xsession
EOF

# 6b. .xinitrc 兜底 (使用 startx 手动启动时生效)
XINITRC="${KIOSK_HOME}/.xinitrc"
cat > "${XINITRC}" <<EOF
#!/bin/sh
exec ${VENV_PY} ${APP_DIR}/vdiclient.py --config_location ${CONFIG_FILE}
EOF
chown "${KIOSK_USER}:${KIOSK_USER}" "${XINITRC}"
chmod +x "${XINITRC}"

# 6c. 桌面自启动文件 (lightdm 登录进 X 会话后自动拉起客户端)
AUTOSTART_DIR="${KIOSK_HOME}/.config/autostart"
mkdir -p "${AUTOSTART_DIR}"
cat > "${AUTOSTART_DIR}/vdiclient-kiosk.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=PVE VDI Client Kiosk
Exec=${VENV_PY} ${APP_DIR}/vdiclient.py --config_location ${CONFIG_FILE}
Terminal=false
X-GNOME-Autostart-enabled=true
EOF
chown -R "${KIOSK_USER}:${KIOSK_USER}" "${KIOSK_HOME}/.config"

# 6d. 自动登录组 (Debian 要求 autologin-user 必须在 autologin 组内)
groupadd -f autologin 2>/dev/null || true
usermod -aG autologin "${KIOSK_USER}"

# ---------- 7. 完成提示 ----------
echo ""
echo "============================================================"
echo " 部署完成! 剩余手动步骤:"
echo "------------------------------------------------------------"
echo " 1. 编辑配置文件 (必须):"
echo "      nano ${CONFIG_FILE}"
echo "    必改字段: [Hosts.PVE] hostpool(填你的 PVE IP:端口) /"
echo "    auth_backend=pam / user=root / token_name / token_value /"
echo "    auto_vmid(目标 VMID)"
echo "    注意: user 只填用户名部分(root), 不要写 root@pam!"
echo " 2. 重启生效:"
echo "      systemctl restart lightdm  或  reboot"
echo " 3. 手动测试 (可不重启先验证):"
echo "      sudo -u ${KIOSK_USER} ${VENV_PY} ${APP_DIR}/vdiclient.py --config_location ${CONFIG_FILE}"
echo " 4. USB 测试: 插入 U 盘后, Windows 虚拟机内应出现该设备;"
echo "    可用 'ls -l /dev/bus/usb/' 确认节点权限为 rw-rw-rw-"
echo "============================================================"
