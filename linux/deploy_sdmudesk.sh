#!/bin/bash
# =============================================================
# deploy_sdmudesk.sh — SdmuDesk Linux 原生选择页一键部署 (Debian 12/13)
#
# 从零装成瘦客户机:
#   getty@tty1 自登录 -> startx -> openbox + idesk 桌面 -> 双击 SdmuDesk 图标进入选择页
#   targets/*.ini 里每个 ini 是一台虚拟机; 文件名 = 卡片显示名
#   点击卡片 -> PVE API 取 SPICE 票据 -> remote-viewer 全屏 -> 断开回到选择页
#
# 用法 / Usage:
#   sudo bash linux/deploy_sdmudesk.sh
#
# 所有选择运行时询问, 不接受命令行参数 / interactive only, no arguments.
# 幂等: 可重复运行; 已存在的 targets/*.ini 不会被覆盖.
# =============================================================
set -euo pipefail

LINUX_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${LINUX_DIR}/.." && pwd)"
APP_DIR="/opt/sdmudesk"
TARGETS_DIR="${APP_DIR}/targets"
BUILD_DIR=""
cleanup() {
    if [ -n "${BUILD_DIR}" ] && [ -d "${BUILD_DIR}" ]; then
        rm -rf -- "${BUILD_DIR}"
    fi
}
trap cleanup EXIT

say()  { printf '\033[36m[INFO]\033[0m %s\n       %s\n' "$1" "${2:-}"; }
ok()   { printf '\033[32m[ OK ]\033[0m %s\n       %s\n' "$1" "${2:-}"; }
warn() { printf '\033[33m[WARN]\033[0m %s\n       %s\n' "$1" "${2:-}" >&2; }
die()  { printf '\033[31m[FAIL]\033[0m %s\n       %s\n' "$1" "${2:-}" >&2; exit 1; }

[ "$#" -eq 0 ] || die "本脚本不接受命令行参数" "This script takes no arguments; run: sudo bash linux/deploy_sdmudesk.sh"
[ "$(id -u)" -eq 0 ] || die "请提权运行: sudo bash linux/deploy_sdmudesk.sh" "Run as root: sudo bash linux/deploy_sdmudesk.sh"
if [ ! -t 0 ]; then
    die "本脚本必须交互运行(需要回答用户名提问)" "Must be run interactively in a terminal"
fi
[ -f "${LINUX_DIR}/sdmudesk.c" ] || die "缺少 ${LINUX_DIR}/sdmudesk.c" "Missing ${LINUX_DIR}/sdmudesk.c; run this script from the repository"
[ -f "${LINUX_DIR}/installer/sdmudesk.png" ] || die "缺少 ${LINUX_DIR}/installer/sdmudesk.png" "Missing ${LINUX_DIR}/installer/sdmudesk.png"

# ---------- 1. 选择运行选择页的普通用户 / pick the kiosk user ----------
DEFAULT_USER="${SUDO_USER:-}"
if [ -z "${DEFAULT_USER}" ] || [ "${DEFAULT_USER}" = "root" ] || ! id "${DEFAULT_USER}" >/dev/null 2>&1; then
    DEFAULT_USER="$(getent passwd | awk -F: '$3>=1000 && $3<60000 && $7 !~ /(nologin|false)$/ {print $1; exit}')"
fi
[ -n "${DEFAULT_USER}" ] || die "找不到普通用户，请先创建用户" "No regular user found; create one first"
echo ""
echo "=============================================="
echo " SdmuDesk Linux 原生选择页 / native selection page"
echo "=============================================="
echo " 运行选择页的普通用户 / kiosk user [${DEFAULT_USER}]"
read -r -p "? 用户名/username [${DEFAULT_USER}]: " KIOSK_USER || die "读取输入失败/EOF" "Failed to read input (EOF)"
KIOSK_USER="${KIOSK_USER:-${DEFAULT_USER}}"
id "${KIOSK_USER}" >/dev/null 2>&1 || die "用户不存在: ${KIOSK_USER}" "User does not exist: ${KIOSK_USER}"
[ "${KIOSK_USER}" != "root" ] || die "不能使用 root 运行图形选择页" "Do not run the graphical page as root"
KIOSK_UID="$(id -u "${KIOSK_USER}")"
KIOSK_GID="$(id -g "${KIOSK_USER}")"
[ "${KIOSK_UID}" -ge 1000 ] || die "必须是普通用户(uid>=1000)" "Must be a regular user (uid>=1000)"
KIOSK_HOME="$(getent passwd "${KIOSK_USER}" | cut -d: -f6)"
resolve_desktop_dir() {
    local dir=""
    if [ -f "${KIOSK_HOME}/.config/user-dirs.dirs" ]; then
        dir="$(sed -n 's/^XDG_DESKTOP_DIR="\(.*\)"$/\1/p' "${KIOSK_HOME}/.config/user-dirs.dirs" 2>/dev/null | tail -n1)"
        dir="${dir/\$HOME/${KIOSK_HOME}}"
    fi
    if [ -z "${dir}" ] && command -v xdg-user-dir >/dev/null 2>&1; then
        dir="$(runuser -u "${KIOSK_USER}" -- env HOME="${KIOSK_HOME}" xdg-user-dir DESKTOP 2>/dev/null || true)"
    fi
    [ -n "${dir}" ] || dir="${KIOSK_HOME}/Desktop"
    printf '%s' "${dir}"
}
[ -d "${KIOSK_HOME}" ] || die "用户主目录不存在: ${KIOSK_HOME}" "Home directory missing: ${KIOSK_HOME}"
ok "选择页用户/kiosk user: ${KIOSK_USER} (${KIOSK_HOME})" "uid=${KIOSK_UID}"

# ---------- 2. 安装依赖 / install build + runtime dependencies ----------
say "安装编译与运行依赖 (Debian apt)..." "Installing build and runtime dependencies via apt..."
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq || die "apt update 失败" "apt update failed"
PKGS="build-essential pkg-config libgtk-3-dev libcurl4-openssl-dev libjson-glib-dev \
virt-viewer xserver-xorg xinit x11-xserver-utils xauth openbox xterm dbus-x11 \
fonts-wqy-zenhei fonts-wqy-microhei locales sudo"
# shellcheck disable=SC2086
apt-get install -y -qq ${PKGS} || die "apt 安装失败" "apt install failed"
apt-get install -y -qq --no-install-recommends idesk || die "idesk 桌面安装失败" "idesk desktop install failed"
for tool in gcc pkg-config; do
    command -v "${tool}" >/dev/null 2>&1 || die "缺少 ${tool}" "Missing ${tool}"
done
ok "依赖安装完成 / dependencies installed" "GTK3 + libcurl + json-glib + Xorg + virt-viewer"

# ---------- 3. 中文 locale 与字体 / Chinese locale and fonts ----------
say "配置中文环境 (locale + 字体)..." "Configuring Chinese locale and fonts..."
if command -v locale-gen >/dev/null 2>&1; then
    sed -i 's/^# *\(zh_CN\.UTF-8 UTF-8\)/\1/' /etc/locale.gen 2>/dev/null || true
    sed -i 's/^# *\(en_US\.UTF-8 UTF-8\)/\1/' /etc/locale.gen 2>/dev/null || true
    grep -q '^zh_CN.UTF-8' /etc/locale.gen 2>/dev/null || echo 'zh_CN.UTF-8 UTF-8' >> /etc/locale.gen
    grep -q '^en_US.UTF-8' /etc/locale.gen 2>/dev/null || echo 'en_US.UTF-8 UTF-8' >> /etc/locale.gen
    locale-gen >/dev/null 2>&1 || warn "locale-gen 失败/locale-gen failed" "Chinese may show as boxes"
fi
if [ -f /etc/default/locale ]; then
    if grep -q '^LANG=' /etc/default/locale 2>/dev/null; then
        sed -i 's/^LANG=.*/LANG=zh_CN.UTF-8/' /etc/default/locale
    else
        echo 'LANG=zh_CN.UTF-8' >> /etc/default/locale
    fi
else
    echo 'LANG=zh_CN.UTF-8' > /etc/default/locale
fi
command -v fc-cache >/dev/null 2>&1 && fc-cache -f >/dev/null 2>&1 || true
if [ -d /tmp/.X11-unix ]; then
    chmod 1777 /tmp/.X11-unix 2>/dev/null || true
fi
rm -f /tmp/.X0-lock 2>/dev/null || true
ok "中文环境就绪 / Chinese locale and fonts ready" "LANG=zh_CN.UTF-8, WenQuanYi fonts"

# ---------- 4. 编译原生二进制 / build native binary on the target ----------
say "编译 SdmuDesk (C + GTK3)..." "Compiling SdmuDesk (C + GTK3)..."
BUILD_DIR="$(mktemp -d /tmp/sdmudesk-build.XXXXXX)"
CFLAGS_PKG="$(pkg-config --cflags gtk+-3.0 libcurl json-glib-1.0)" || die "pkg-config 找不到 GTK3/curl/json-glib 开发包" "pkg-config could not find dev packages"
LIBS_PKG="$(pkg-config --libs gtk+-3.0 libcurl json-glib-1.0)" || die "pkg-config 找不到库" "pkg-config failed"
# shellcheck disable=SC2086
gcc -O2 -Wall -Wextra -o "${BUILD_DIR}/sdmudesk" "${LINUX_DIR}/sdmudesk.c" ${CFLAGS_PKG} ${LIBS_PKG} \
    || die "编译失败，请把上面的 gcc 错误发给我" "Compilation failed; send the gcc errors"
strip "${BUILD_DIR}/sdmudesk" 2>/dev/null || true
[ -x "${BUILD_DIR}/sdmudesk" ] || die "编译产物不存在" "Build output missing"
ok "原生二进制编译成功 / native binary built" "$(du -h "${BUILD_DIR}/sdmudesk" | cut -f1)"

# ---------- 5. 安装程序与 targets / install binary and targets ----------
say "安装到 ${APP_DIR}..." "Installing to ${APP_DIR}..."
install -d -m 755 "${APP_DIR}"
install -m 755 "${BUILD_DIR}/sdmudesk" "${APP_DIR}/sdmudesk"
ln -sf "${APP_DIR}/sdmudesk" /usr/local/bin/sdmudesk
install -m 644 "${LINUX_DIR}/installer/sdmudesk.png" "${APP_DIR}/sdmudesk.png"
cat > "${APP_DIR}/sdmudesk-launch" <<LAUNCHER
#!/bin/sh
# SdmuDesk desktop launcher (generated by linux/deploy_sdmudesk.sh)
unset WAYLAND_DISPLAY
export GDK_BACKEND=x11
export LANG="\${LANG:-zh_CN.UTF-8}"
export SDMUDESK_TARGETS="${TARGETS_DIR}"
export SDMUDESK_LOG="\${HOME:-/tmp}/sdmudesk.log"
exec "${APP_DIR}/sdmudesk" "\$@"
LAUNCHER
chmod 755 "${APP_DIR}/sdmudesk-launch"
install -d -m 700 "${TARGETS_DIR}"
for seed in "${LINUX_DIR}/targets"/*.ini; do
    [ -e "${seed}" ] || continue
    dest="${TARGETS_DIR}/$(basename "${seed}")"
    if [ ! -e "${dest}" ]; then
        install -m 600 -o "${KIOSK_UID}" -g "${KIOSK_GID}" "${seed}" "${dest}"
        say "已安装目标配置 / installed target: $(basename "${seed}")" "new target; existing targets are never overwritten"
    else
        say "保留已有目标配置 / keeping existing target: $(basename "${seed}")" "edit it directly in ${TARGETS_DIR}"
    fi
done
chown -R "${KIOSK_UID}:${KIOSK_GID}" "${TARGETS_DIR}"
find "${TARGETS_DIR}" -maxdepth 1 -name '*.ini' -type f -exec chmod 600 {} +
find "${TARGETS_DIR}" -maxdepth 1 -name '*.ini' -type f -exec chown "${KIOSK_UID}:${KIOSK_GID}" {} +
COUNT_INI="$(find "${TARGETS_DIR}" -maxdepth 1 -name '*.ini' -type f | wc -l)"
[ "${COUNT_INI}" -gt 0 ] || die "没有 targets/*.ini，无法启动选择页" "No targets/*.ini found"
if ! sudo -u "${KIOSK_USER}" env SDMUDESK_TARGETS="${TARGETS_DIR}" SDMUDESK_LOG=/tmp/sdmudesk-check-targets.log "${APP_DIR}/sdmudesk" --check-targets >/tmp/sdmudesk-check-targets.txt 2>&1; then
    cat /tmp/sdmudesk-check-targets.txt >&2 || true
    rm -f /tmp/sdmudesk-check-targets.txt /tmp/sdmudesk-check-targets.log
    die "targets 配置校验失败" "Targets validation failed"
fi
sed 's/^/       /' /tmp/sdmudesk-check-targets.txt
rm -f /tmp/sdmudesk-check-targets.txt /tmp/sdmudesk-check-targets.log
ok "已安装 ${COUNT_INI} 个目标 / ${COUNT_INI} target(s) installed" "${TARGETS_DIR}"

# ---------- 6. USB 重定向权限 / USB redirection permissions ----------
say "配置 USB 重定向权限..." "Configuring USB redirection permissions..."
cat > /etc/udev/rules.d/99-sdmudesk-usb.rules <<'EOF'
# SdmuDesk Linux USB redirection | USB 重定向
SUBSYSTEM=="usb", MODE="0666"
SUBSYSTEM=="usb_device", MODE="0666"
EOF
udevadm control --reload-rules 2>/dev/null || true
udevadm trigger 2>/dev/null || true
ok "udev 规则已写入 / udev rule written" "99-sdmudesk-usb.rules"

# ---------- 7. 关机权限 / poweroff sudoers ----------
cat > /etc/sudoers.d/sdmudesk-poweroff <<EOF
${KIOSK_USER} ALL=NOPASSWD: /sbin/poweroff, /usr/bin/systemctl poweroff
EOF
chmod 440 /etc/sudoers.d/sdmudesk-poweroff
if ! visudo -cf /etc/sudoers.d/sdmudesk-poweroff >/dev/null 2>&1; then
    rm -f /etc/sudoers.d/sdmudesk-poweroff
    die "sudoers 校验失败" "sudoers validation failed"
fi
ok "关机权限已配置 / poweroff sudoers configured" "/etc/sudoers.d/sdmudesk-poweroff"

# ---------- 8. 开机自启 / boot autostart ----------
say "配置开机自启 (getty 自登录 -> startx -> openbox + idesk 桌面)..." "Configuring boot autostart (getty -> startx -> desktop)..."
systemctl disable lightdm gdm3 sddm 2>/dev/null || true
systemctl set-default multi-user.target 2>/dev/null || true
rm -f /etc/lightdm/lightdm.conf.d/50-autologin.conf 2>/dev/null || true
rm -f /etc/X11/Xsession.d/95vdiclient-autostart 2>/dev/null || true
rm -f "${KIOSK_HOME}/.config/autostart/vdiclient-kiosk.desktop" 2>/dev/null || true

install -d /etc/systemd/system/getty@tty1.service.d
AGETTY_BIN="$(command -v agetty || echo /sbin/agetty)"
cat > /etc/systemd/system/getty@tty1.service.d/autologin.conf <<EOF
[Service]
ExecStart=
ExecStart=-${AGETTY_BIN} --autologin ${KIOSK_USER} --noclear %I \$TERM
EOF
systemctl daemon-reload
systemctl enable getty@tty1 2>/dev/null || true

# 备份旧的用户启动文件 / back up previous user startup files once
TS="$(date +%s)"
for f in "${KIOSK_HOME}/.bash_profile" "${KIOSK_HOME}/.xinitrc"; do
    if [ -f "${f}" ]; then
        cp -a "${f}" "${f}.bak.${TS}" 2>/dev/null || true
    fi
done

cat > "${KIOSK_HOME}/.bash_profile" <<'PROFILE'
# SdmuDesk Linux kiosk (generated by linux/deploy_sdmudesk.sh)
# tty1 自登录后自动 startx; 连续失败 3 次停在文本终端 / auto-startx with fail breaker
[ -f "$HOME/.profile" ] && . "$HOME/.profile"
if [ -z "$DISPLAY" ] && [ "$(tty 2>/dev/null)" = "/dev/tty1" ] && command -v startx >/dev/null 2>&1; then
    _failfile="$HOME/.sdmudesk-fail"
    _n=$(cat "$_failfile" 2>/dev/null || echo 0)
    if [ "${_n:-0}" -ge 3 ] 2>/dev/null; then
        echo ""
        echo "SdmuDesk 桌面连续失败 ${_n} 次，停止自动启动 / failed ${_n} times, auto-start disabled"
        echo "看日志 / read log: cat ~/sdmudesk-xinit.log"
        echo "修复后 / fix then: rm -f $_failfile && startx"
    else
        rm -f /tmp/.X0-lock 2>/dev/null
        [ -f "$HOME/.Xauthority" ] && chmod 600 "$HOME/.Xauthority" 2>/dev/null
        startx
        _rc=$?
        if [ "$_rc" -ne 0 ]; then
            echo $((_n + 1)) > "$_failfile" 2>/dev/null
        else
            rm -f "$_failfile" 2>/dev/null
        fi
        sleep 2
    fi
fi
PROFILE

cat > "${KIOSK_HOME}/.xinitrc" <<'XINITRC'
#!/bin/sh
# SdmuDesk Linux X session (generated by linux/deploy_sdmudesk.sh)
# startx -> openbox + desktop manager; double-click SdmuDesk.desktop to open the selector.
LOG="$HOME/sdmudesk-xinit.log"
echo "=== sdmudesk session $(date '+%F %T') ===" >> "$LOG"
if command -v dbus-launch >/dev/null 2>&1; then
    eval "$(dbus-launch --sh-syntax)"
fi
xset s off -dpms s noblank 2>/dev/null || true

# openbox 让 remote-viewer --full-screen 能正确全屏 (没有 WM 时全屏提示不生效)
openbox >/dev/null 2>&1 &
_wm=$!
sleep 0.4
_desk=""
if command -v idesk >/dev/null 2>&1; then
    idesk >> "$LOG" 2>&1 &
    _desk=$!
    sleep 1.0
else
    echo "[sdmudesk] idesk missing; desktop launcher cannot be shown" >> "$LOG"
fi
wait "$_wm"
_rc=$?
[ -n "$_desk" ] && kill "$_desk" 2>/dev/null || true
exit "$_rc"
XINITRC

for f in "${KIOSK_HOME}/.bash_profile" "${KIOSK_HOME}/.xinitrc"; do
    sed -i 's/\r$//' "${f}" 2>/dev/null || true
    chown "${KIOSK_UID}:${KIOSK_GID}" "${f}"
done
chmod 644 "${KIOSK_HOME}/.bash_profile"
chmod 755 "${KIOSK_HOME}/.xinitrc"
DESKTOP_DIR="$(resolve_desktop_dir)"
DESKTOP_FILE="${DESKTOP_DIR}/SdmuDesk.desktop"
[ -d "${DESKTOP_DIR}" ] || install -d -m 755 -o "${KIOSK_UID}" -g "${KIOSK_GID}" "${DESKTOP_DIR}"
cat > "${DESKTOP_FILE}" <<EOF
[Desktop Entry]
Version=1.0
Type=Application
Name=SdmuDesk
Name[zh_CN]=SdmuDesk 虚拟机
Comment=Open the SdmuDesk virtual machine selector
Comment[zh_CN]=打开 SdmuDesk 虚拟机选择页
Exec=${APP_DIR}/sdmudesk-launch
TryExec=${APP_DIR}/sdmudesk-launch
Icon=${APP_DIR}/sdmudesk.png
Terminal=false
Categories=Network;RemoteAccess;
StartupNotify=false
EOF
chown "${KIOSK_UID}:${KIOSK_GID}" "${DESKTOP_FILE}"
chmod 755 "${DESKTOP_FILE}"
cat > "${KIOSK_HOME}/.ideskrc" <<'IDESKRC'
table Config
  FontName: WenQuanYi Micro Hei
  FontSize: 12
  FontColor: #DCE6E0
  ToolTip.FontSize: 11
  ToolTip.FontName: WenQuanYi Micro Hei
  ToolTip.ForeColor: #1C2321
  ToolTip.BackColor: #DCE6E0
  ToolTip.CaptionOnHover: true
  ToolTip.CaptionPlacement: Right
  Locked: false
  Transparency: 100
  Shadow: true
  ShadowColor: #000000
  ShadowX: 1
  ShadowY: 1
  Bold: true
  ClickDelay: 300
  IconSnap: true
  SnapWidth: 10
  SnapHeight: 10
  SnapOrigin: BottomRight
  SnapShadow: false
  SnapShadowTrans: 200
  CaptionOnHover: false
  CaptionPlacement: bottom
  FillStyle: fillinvert
  Background.Delay: 0
  Background.Source: None
  Background.File: None
  Background.Mode: Center
  Background.Color: #0C1210
end

table Actions
  Lock: control right doubleClk
  Reload: middle doubleClk
  Drag: left hold
  EndDrag: left singleClk
  Execute[0]: left doubleClk
  Execute[1]: right doubleClk
end
IDESKRC
chown "${KIOSK_UID}:${KIOSK_GID}" "${KIOSK_HOME}/.ideskrc"
chmod 644 "${KIOSK_HOME}/.ideskrc"
install -d -m 755 -o "${KIOSK_UID}" -g "${KIOSK_GID}" "${KIOSK_HOME}/.idesktop"
cat > "${KIOSK_HOME}/.idesktop/SdmuDesk.lnk" <<EOF
table Icon
  Caption: SdmuDesk
  Command: ${APP_DIR}/sdmudesk-launch
  Icon: ${APP_DIR}/sdmudesk.png
  Width: 64
  Height: 64
  X: 48
  Y: 48
end
EOF
chown "${KIOSK_UID}:${KIOSK_GID}" "${KIOSK_HOME}/.idesktop/SdmuDesk.lnk"
chmod 644 "${KIOSK_HOME}/.idesktop/SdmuDesk.lnk"
ok "开机自启已配置 / autostart configured" "tty1 autologin + startx + openbox + desktop launcher"

# ---------- 9. 自检 / self-check ----------
say "运行部署自检..." "Running post-deploy checks..."
FAIL=0
WARN=0
pass() { printf '  [PASS] %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf '  [FAIL] %s\n' "$1"; }
note() { WARN=$((WARN + 1)); printf '  [WARN] %s\n' "$1"; }

[ -x "${APP_DIR}/sdmudesk" ] && pass "binary executable: ${APP_DIR}/sdmudesk" || fail "binary missing"
[ "$(readlink -f /usr/local/bin/sdmudesk 2>/dev/null || true)" = "${APP_DIR}/sdmudesk" ] && pass "command available: sdmudesk" || note "symlink /usr/local/bin/sdmudesk missing"
if ldd "${APP_DIR}/sdmudesk" 2>/dev/null | grep -q 'not found'; then
    fail "shared library missing (ldd)"
else
    pass "shared libraries resolved (ldd)"
fi
[ "$(find "${TARGETS_DIR}" -maxdepth 1 -name '*.ini' -type f | wc -l)" -gt 0 ] && pass "targets/*.ini present" || fail "no targets/*.ini"
if sudo -u "${KIOSK_USER}" test -r "${TARGETS_DIR}/$(find "${TARGETS_DIR}" -maxdepth 1 -name '*.ini' -type f -printf '%f\n' | head -n1)"; then
    pass "kiosk user can read targets"
else
    fail "kiosk user cannot read targets (check ownership/permissions)"
fi
command -v remote-viewer >/dev/null 2>&1 && pass "remote-viewer installed: $(command -v remote-viewer)" || fail "remote-viewer missing"
if fc-list 2>/dev/null | grep -qiE 'wqy|wenquanyi'; then pass "CJK font installed"; else note "CJK font missing: Chinese may show as boxes"; fi
if locale -a 2>/dev/null | grep -qi 'zh_CN.utf8'; then pass "zh_CN.UTF-8 locale present"; else note "zh_CN.UTF-8 locale missing"; fi
[ -f /etc/systemd/system/getty@tty1.service.d/autologin.conf ] && pass "tty1 autologin drop-in present" || fail "tty1 autologin drop-in missing"
command -v idesk >/dev/null 2>&1 && pass "desktop icon manager installed: idesk" || fail "idesk missing"
grep -q '^[[:space:]]*idesk ' "${KIOSK_HOME}/.xinitrc" && pass "xinitrc starts desktop manager" || fail "xinitrc does not start idesk"
[ -x "${DESKTOP_DIR}/SdmuDesk.desktop" ] && pass "desktop launcher executable: ${DESKTOP_DIR}/SdmuDesk.desktop" || fail "desktop launcher missing or not executable"
grep -q "Exec=${APP_DIR}/sdmudesk-launch" "${DESKTOP_DIR}/SdmuDesk.desktop" 2>/dev/null && pass "desktop launcher Exec valid" || fail "desktop launcher Exec invalid"
[ -x "${APP_DIR}/sdmudesk-launch" ] && pass "desktop launch wrapper executable" || fail "desktop launch wrapper missing"
[ -f "${KIOSK_HOME}/.idesktop/SdmuDesk.lnk" ] && pass "idesk icon file present" || fail "idesk icon file missing"
visudo -cf /etc/sudoers.d/sdmudesk-poweroff >/dev/null 2>&1 && pass "poweroff sudoers valid" || fail "poweroff sudoers invalid"
if systemctl is-active --quiet lightdm 2>/dev/null; then
    note "lightdm is still running now; it is disabled and will not start after reboot"
else
    pass "lightdm not active"
fi
if timeout 60 sudo -u "${KIOSK_USER}" env SDMUDESK_TARGETS="${TARGETS_DIR}" SDMUDESK_LOG=/tmp/sdmudesk-deploy-check.log \
        "${APP_DIR}/sdmudesk" --check-api >/tmp/sdmudesk-check-api.txt 2>&1; then
    while IFS= read -r line; do printf '  %s\n' "${line}"; done < /tmp/sdmudesk-check-api.txt
    pass "PVE API + SPICE proxy reachable for every target"
else
    while IFS= read -r line; do printf '  %s\n' "${line}"; done < /tmp/sdmudesk-check-api.txt
    note "PVE API / SPICE check did not pass now; installation is complete, fix network or targets and reboot"
fi
rm -f /tmp/sdmudesk-check-api.txt /tmp/sdmudesk-deploy-check.log

if [ "${FAIL}" -gt 0 ]; then
    die "自检有 ${FAIL} 项失败, 请按上面提示修复" "Self-check failed (${FAIL} failures); fix the items above"
fi
ok "自检通过 / self-check passed" "PASS, WARN=${WARN}, FAIL=0"

# ---------- 10. 完成 / done ----------
echo ""
echo "============================================================"
echo " SdmuDesk Linux 部署完成 / DEPLOY DONE"
echo "------------------------------------------------------------"
echo " 重启生效 / reboot:      sudo reboot"
echo " 桌面图标 / desktop:     ${DESKTOP_FILE}  （双击进入选择页）"
echo " 目标配置 / targets:     ${TARGETS_DIR}/*.ini"
echo " 添加虚拟机 / add VM:    复制一个 ini, 改文件名和 auto_vmid, 在选择页按 F5"
echo " 连接 / connect:         点击卡片 / click a card"
echo " 断开 / disconnect:      鼠标移到屏幕顶部 -> Disconnect / toolbar"
echo " 返回桌面 / exit:        右下角[退出] 返回 startx 桌面，可再次双击图标"
echo " 日志 / logs:            ~/sdmudesk.log  ~/sdmudesk-xinit.log"
echo " 手动启动 / start:       startx   (在 tty1 文本终端)"
echo "============================================================"
