#!/bin/bash
# =============================================================
# SdmuDesk Linux Setup — interactive installer (runs as root)
# Payload (sdmudesk binary, targets/*.ini, VERSION) is extracted by the .run launcher.
# No INI configuration is asked for here: bundled targets are installed as-is.
# =============================================================
set -euo pipefail
export LANG=C.UTF-8
export DEBIAN_FRONTEND=noninteractive

PAYLOAD="${SDMU_PAYLOAD:-$(cd "$(dirname "$0")" && pwd)}"
VERSION="$(cat "${PAYLOAD}/VERSION" 2>/dev/null || echo "unknown")"
APP_DIR="/opt/sdmudesk"
TARGETS_DIR="${APP_DIR}/targets"
LOG_FILE="/var/log/sdmudesk-install.log"
RESTORE_BIN="/usr/local/bin/sdmudesk-restore"
BACKUP_DIR="/var/lib/sdmudesk-preinstall"
APT_HOLD_FILE="/etc/apt/preferences.d/99-sdmudesk-hold"

if [ "$(id -u)" -ne 0 ]; then
    echo "SdmuDesk Setup 需要 root 权限 / root privileges required." >&2
    exit 1
fi
if ! command -v apt-get >/dev/null 2>&1; then
    echo "需要 apt-get（Debian/Ubuntu）/ apt-get is required (Debian/Ubuntu)." >&2
    exit 1
fi
if [ ! -x "${PAYLOAD}/sdmudesk" ]; then
    echo "安装包损坏：缺少程序 / corrupt installer: sdmudesk binary missing" >&2
    exit 1
fi
if [ ! -f "${PAYLOAD}/sdmudesk-restore" ]; then
    echo "安装包损坏：缺少恢复程序 / corrupt installer: restore helper missing" >&2
    exit 1
fi

if [ -t 1 ]; then
    C_RST=$'\033[0m'; C_B=$'\033[1m'; C_G=$'\033[32m'; C_Y=$'\033[33m'; C_R=$'\033[31m'; C_C=$'\033[36m'
else
    C_RST=""; C_B=""; C_G=""; C_Y=""; C_R=""; C_C=""
fi

# Prevent two installer instances from changing the system at the same time.
LOCK_FILE="/var/lock/sdmudesk-install.lock"
if command -v flock >/dev/null 2>&1; then
    exec 9>"${LOCK_FILE}" 2>/dev/null || true
    if ! flock -n 9; then
        echo "另一个 SdmuDesk 安装器正在运行 / another installer is running" >&2
        exit 1
    fi
fi

clear_screen() { if [ -t 1 ]; then printf '\033[2J\033[H'; fi; }
draw_header() {
    printf '%s\n' "${C_C}============================================================${C_RST}"
    printf '  %sSdmuDesk Linux 安装程序 / Installer  v%s%s\n' "${C_B}" "${VERSION}" "${C_RST}"
    printf '  山东管理学院 实验实训中心 / Experimental Training Center\n'
    printf '%s\n' "${C_C}============================================================${C_RST}"
}

detect_user() {
    local u="${SUDO_USER:-}"
    if [ -z "$u" ] || [ "$u" = "root" ] || ! id "$u" >/dev/null 2>&1; then
        u="$(getent passwd | awk -F: '$3>=1000 && $3<60000 && $7 !~ /(nologin|false)$/ {print $1; exit}')"
    fi
    printf '%s' "$u"
}

KIOSK_USER="$(detect_user)"
if [ -z "$KIOSK_USER" ] || ! id "$KIOSK_USER" >/dev/null 2>&1; then
    echo "找不到普通用户，请先创建普通用户再运行安装程序 / no regular user found; create one first" >&2
    exit 1
fi
OS_PRETTY="$(. /etc/os-release 2>/dev/null && printf '%s' "${PRETTY_NAME:-Debian}")"
BUNDLED_COUNT="$(find "${PAYLOAD}/targets" -maxdepth 1 -name '*.ini' -type f 2>/dev/null | wc -l)"
if [ "${BUNDLED_COUNT}" -lt 1 ]; then
    echo "安装包损坏：缺少 INI / corrupt installer: no bundled targets/*.ini" >&2
    exit 1
fi

refresh_user_vars() {
    KIOSK_UID="$(id -u "${KIOSK_USER}")"
    KIOSK_GID="$(id -g "${KIOSK_USER}")"
    KIOSK_HOME="$(getent passwd "${KIOSK_USER}" | cut -d: -f6)"
}

view_targets() {
    clear_screen
    draw_header
    printf '\n  自带目标 / Bundled targets (原样安装，不修改 INI / installed as-is, not edited):\n\n'
    local f name vmid host
    for f in "${PAYLOAD}/targets"/*.ini; do
        [ -e "$f" ] || continue
        name="$(basename "$f" .ini)"
        vmid="$(awk -F= '/^[[:space:]]*auto_vmid[[:space:]]*=/{gsub(/[[:space:]]/,"",$2); print $2; exit}' "$f" 2>/dev/null || true)"
        host="$(grep -oE '"[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+"' "$f" 2>/dev/null | head -n1 | tr -d '"' || true)"
        printf '    %-24s  %-16s  VM %s\n' "${name}" "${host:--}" "${vmid:--}"
    done
    printf '\n  安装后位置 / installed to: %s/\n' "${TARGETS_DIR}"
    printf '  维护只需编辑 INI，然后选择页按 F5 / maintain by editing INIs, F5 reloads\n'
    printf '\n按回车返回 / Press Enter to return: '
    IFS= read -r _ || true
}

ask_user() {
    clear_screen
    draw_header
    printf '\n  当前运行用户 / current kiosk user: %s\n\n' "${KIOSK_USER}"
    printf '  系统普通用户 / regular users:\n'
    getent passwd | awk -F: '$3>=1000 && $3<60000 && $7 !~ /(nologin|false)$/ {printf "    %s (uid=%s, %s)\n", $1, $3, $6}'
    printf '\n输入要使用的用户名 / Enter username (empty to cancel): '
    local newu=""
    IFS= read -r newu || true
    [ -n "${newu}" ] || return 0
    if id "${newu}" >/dev/null 2>&1; then
        local uid; uid="$(id -u "${newu}")"
        if [ "${uid}" -ge 1000 ] && [ "${uid}" -lt 60000 ] && [ -d "$(getent passwd "${newu}" | cut -d: -f6)" ]; then
            KIOSK_USER="${newu}"
        fi
    fi
    return 0
}

menu_restore() {
    clear_screen
    draw_header
    if [ -x "${RESTORE_BIN}" ] && [ -f "${BACKUP_DIR}/backup.ok" ]; then
        printf '\n  将运行恢复程序 / running restore helper: %s\n\n' "${RESTORE_BIN}"
        "${RESTORE_BIN}" || { printf '\n按回车返回 / Press Enter to return: '; IFS= read -r _ || true; }
        exit 0
    else
        printf '\n  没有可用的安装前快照，无法恢复 / no pre-install snapshot found.\n'
        printf '  尚未安装或已经恢复过 / not installed yet, or already restored.\n'
        printf '\n按回车返回 / Press Enter to return: '
        IFS= read -r _ || true
    fi
}

while :; do
    refresh_user_vars
    clear_screen
    draw_header
    printf '\n  系统/System  : %s (%s)\n' "${OS_PRETTY}" "$(uname -m)"
    printf '  内核/Kernel  : %s\n' "$(uname -r)"
    printf '  运行用户/User: %s  (uid=%s, %s)\n' "${KIOSK_USER}" "${KIOSK_UID}" "${KIOSK_HOME}"
    printf '  自带目标/Targets: %s 个 INI / bundled INI files\n' "${BUNDLED_COUNT}"
    printf '  安装位置/Path: %s\n' "${APP_DIR}"
    printf '  日志/Log     : %s\n' "${LOG_FILE}"
    printf '  安全/Safety  : 安装前自动快照，可随时回滚到安装前 / snapshot + rollback available\n'
    printf '\n  ------------------------------------------------------------\n'
    printf '  [1] 开始安装 / Install now\n'
    printf '  [2] 更换运行用户 / Change kiosk user\n'
    printf '  [3] 查看自带 INI 目标 / View bundled targets\n'
    printf '  [4] 退出 / Quit\n'
    printf '  [5] 恢复安装前状态 / Restore pre-install state\n'
    printf '  ------------------------------------------------------------\n\n'
    printf '选择/Select [1-5, default 1]: '
    choice=""
    IFS= read -r choice || exit 0
    choice="${choice:-1}"
    case "${choice}" in
        1) break ;;
        2) ask_user ;;
        3) view_targets ;;
        4|q|Q) exit 0 ;;
        5) menu_restore ;;
        *) ;;
    esac
done

# ---------- installation progress page ----------
: > "${LOG_FILE}" 2>/dev/null || LOG_FILE="/tmp/sdmudesk-install.log"
: > "${LOG_FILE}"
log_line() { printf '%s %s\n' "$(date '+%F %T')" "$*" >> "${LOG_FILE}"; }

STEP_TOTAL=9
declare -a STEP_TITLES STEP_STATES
STEP_TITLES[1]="系统检查与安全预检 / System and safety checks"
STEP_TITLES[2]="创建安装前快照 / Create pre-install snapshot"
STEP_TITLES[3]="安装系统依赖 / Install system packages"
STEP_TITLES[4]="配置中文环境 / Configure locale and fonts"
STEP_TITLES[5]="安装程序与 INI / Install SdmuDesk and targets"
STEP_TITLES[6]="配置开机自启 / Configure boot autostart"
STEP_TITLES[7]="配置设备权限 / Configure udev and poweroff"
STEP_TITLES[8]="运行自检 / Run self-check"
STEP_TITLES[9]="完成收尾 / Finalize"
for i in $(seq 1 "${STEP_TOTAL}"); do STEP_STATES[$i]=0; done
SPIN_CHAR="|"

draw_progress() {
    clear_screen
    draw_header
    printf '\n  正在安装 / Installing ...\n\n'
    for i in $(seq 1 "${STEP_TOTAL}"); do
        case "${STEP_STATES[$i]}" in
            0) mark="   " ;;
            1) mark=" ${SPIN_CHAR} " ;;
            2) mark="${C_G} OK${C_RST}" ;;
            3) mark="${C_Y}WRN${C_RST}" ;;
            *) mark="${C_R}ERR${C_RST}" ;;
        esac
        printf '  [%s] %s\n' "${mark}" "${STEP_TITLES[$i]}"
    done
    printf '\n  日志/Log: %s\n' "${LOG_FILE}"
    printf '  请勿关闭窗口或断电 / Do not close this window or power off\n'
}

install_failed() {
    local idx="$1"
    printf '\n  %s[FAIL]%s 第 %s 步失败 / step %s failed: %s\n\n' "${C_R}" "${C_RST}" "${idx}" "${idx}" "${STEP_TITLES[$idx]}"
    printf '  最近日志 / Recent log:\n'
    tail -n 25 "${LOG_FILE}" 2>/dev/null | sed 's/^/    /' || true
    printf '\n  修复后重新运行安装程序 / fix the issue and re-run the installer\n'
    printf '  恢复到安装前状态 / roll back: sudo %s\n' "${RESTORE_BIN##*/}"
    exit 1
}

run_step() {
    local idx="$1" func="$2"
    STEP_STATES[$idx]=1
    draw_progress
    "${func}" >>"${LOG_FILE}" 2>&1 &
    local pid=$!
    if [ -t 1 ]; then
        local chars='|/-\\' n=0
        while kill -0 "${pid}" 2>/dev/null; do
            SPIN_CHAR="${chars:$((n % 4)):1}"
            n=$((n + 1))
            draw_progress
            sleep 0.25
        done
    fi
    local rc=0
    wait "${pid}" || rc=$?
    if [ "${rc}" -eq 0 ]; then
        STEP_STATES[$idx]=2
    elif [ "${rc}" -eq 10 ]; then
        STEP_STATES[$idx]=3
    else
        STEP_STATES[$idx]=4
        draw_progress
        install_failed "${idx}"
    fi
    draw_progress
    log_line "step ${idx} ${STEP_TITLES[$idx]} rc=${rc}"
}

step_system() {
    echo "checking system, user, architecture, disk and payload"
    command -v apt-get >/dev/null 2>&1 || { echo "apt-get missing"; return 1; }
    command -v dpkg-query >/dev/null 2>&1 || { echo "dpkg-query missing"; return 1; }
    command -v apt-mark >/dev/null 2>&1 || { echo "apt-mark missing"; return 1; }
    [ -r /etc/debian_version ] || { echo "not a Debian system"; return 1; }
    [ "$(uname -m)" = "x86_64" ] || { echo "unsupported architecture: $(uname -m) (need x86_64)"; return 1; }
    id "${KIOSK_USER}" >/dev/null 2>&1 || { echo "kiosk user missing"; return 1; }
    [ -d "${KIOSK_HOME}" ] || { echo "kiosk home missing"; return 1; }
    [ -x "${PAYLOAD}/sdmudesk" ] || { echo "payload binary missing"; return 1; }
    [ -f "${PAYLOAD}/sdmudesk-restore" ] || { echo "payload restore helper missing"; return 1; }
    [ "$(find "${PAYLOAD}/targets" -maxdepth 1 -name '*.ini' -type f | wc -l)" -gt 0 ] || { echo "payload targets missing"; return 1; }
    local free_mb
    free_mb="$(df -Pm / | awk 'NR==2 {print $4}')"
    if [ "${free_mb:-0}" -lt 800 ]; then
        echo "not enough free space on /: ${free_mb:-0} MB (need at least 800 MB)"
        return 1
    fi
    [ -w /var/lib ] || { echo "/var/lib is not writable"; return 1; }
    [ -w /opt ] || { echo "/opt is not writable"; return 1; }
    if [ -e "${BACKUP_DIR}" ] && [ ! -f "${BACKUP_DIR}/backup.ok" ]; then
        echo "incomplete pre-install snapshot exists at ${BACKUP_DIR}; refusing to touch it"
        return 1
    fi
    echo "system check OK: ${OS_PRETTY} / user ${KIOSK_USER}"
    echo "free space: ${free_mb} MB / architecture: $(uname -m)"
    return 0
}

step_snapshot() {
    echo "creating pre-install snapshot at ${BACKUP_DIR}"
    if [ -e "${BACKUP_DIR}" ]; then
        if [ -f "${BACKUP_DIR}/backup.ok" ]; then
            echo "existing pre-install snapshot preserved: ${BACKUP_DIR}"
            # Refresh the recovery helper without touching the original snapshot.
            install -m 755 "${PAYLOAD}/sdmudesk-restore" "${RESTORE_BIN}" || return 1
            if [ ! -f "${APT_HOLD_FILE}" ] && [ -f "${BACKUP_DIR}/apt-hold.list" ]; then
                install -m 644 "${BACKUP_DIR}/apt-hold.list" "${APT_HOLD_FILE}" || return 1
            fi
            return 0
        fi
        echo "incomplete snapshot directory exists; refusing to continue: ${BACKUP_DIR}"
        return 1
    fi
    local tmp="${BACKUP_DIR}.new.$$"
    rm -rf -- "${tmp}"
    mkdir -p "${tmp}/files" || return 1
    : > "${tmp}/manifest"
    local p
    local -a managed=(
        "/opt/sdmudesk"
        "/usr/local/bin/sdmudesk"
        "/usr/local/bin/sdmudesk-restore"
        "/etc/udev/rules.d/99-sdmudesk-usb.rules"
        "/etc/apt/preferences.d/99-sdmudesk-hold"
        "/etc/sudoers.d/sdmudesk-poweroff"
        "/etc/systemd/system/getty@tty1.service.d"
        "/etc/systemd/system/getty@tty1.service.d/autologin.conf"
        "/etc/locale.gen"
        "/etc/default/locale"
        "/etc/X11/Xsession.d/95vdiclient-autostart"
        "/etc/lightdm/lightdm.conf.d/50-autologin.conf"
        "${KIOSK_HOME}/.bash_profile"
        "${KIOSK_HOME}/.xinitrc"
        "${KIOSK_HOME}/.config/autostart/vdiclient-kiosk.desktop"
    )
    for p in "${managed[@]}"; do
        if [ -e "${p}" ] || [ -L "${p}" ]; then
            mkdir -p "${tmp}/files$(dirname "${p}")" || { rm -rf -- "${tmp}"; return 1; }
            cp -a -- "${p}" "${tmp}/files${p}" || { rm -rf -- "${tmp}"; return 1; }
            printf 'PRESENT\t%s\n' "${p}" >> "${tmp}/manifest"
            echo "backed up: ${p}"
        else
            printf 'ABSENT\t%s\n' "${p}" >> "${tmp}/manifest"
            echo "absent: ${p}"
        fi
    done
    # Package state before any apt-get install of this installer.
    dpkg-query -W -f='${Package}\t${Version}\t${Status}\n' 2>/dev/null \
        | awk -F'\t' '$3=="install ok installed"' | sort > "${tmp}/packages.before" || { rm -rf -- "${tmp}"; return 1; }
    # Pin pre-existing packages to their current versions so dependency resolution
    # cannot silently upgrade base packages whose old versions are no longer in the mirror.
    awk -F'\t' '$3=="install ok installed" {printf "Package: %s\nPin: version %s\nPin-Priority: 1001\n\n", $1, $2}' \
        "${tmp}/packages.before" > "${tmp}/apt-hold.list" || { rm -rf -- "${tmp}"; return 1; }
    apt-mark showmanual 2>/dev/null | sort -u > "${tmp}/manual.before" || true
    # Record systemd symlinks (default target, display managers and getty@tty1).
    find /etc/systemd/system -xdev -type l -printf '%p\t%l\n' 2>/dev/null | sort > "${tmp}/systemd-links.before" || true
    (systemctl get-default 2>/dev/null || readlink -f /etc/systemd/system/default.target 2>/dev/null || true) > "${tmp}/default-target.before"
    printf 'VERSION=%s\nCREATED_AT=%s\nKIOSK_USER=%s\nKIOSK_HOME=%s\n' \
        "${VERSION}" "$(date '+%F %T')" "${KIOSK_USER}" "${KIOSK_HOME}" > "${tmp}/meta"
    chmod 700 "${tmp}"
    chown -R root:root "${tmp}" 2>/dev/null || true
    printf 'ok\n' > "${tmp}/backup.ok"
    mv -- "${tmp}" "${BACKUP_DIR}" || { rm -rf -- "${tmp}"; return 1; }
    install -m 755 "${PAYLOAD}/sdmudesk-restore" "${RESTORE_BIN}" || return 1
    install -m 644 "${BACKUP_DIR}/apt-hold.list" "${APT_HOLD_FILE}" || return 1
    echo "snapshot complete and recovery helper installed: ${RESTORE_BIN}"
    return 0
}

step_apt() {
    echo "apt-get update"
    apt-get update -qq || return 1
    echo "apt-get install runtime dependencies"
    # Install runtime libraries (not -dev packages, whose toolchain dependencies
    # force base-package upgrades and break exact rollback). Prefer the release
    # codename suite so packages from the security pocket do not pull newer
    # dependencies than the pinned pre-install versions.
    local codename=""
    [ -r /etc/os-release ] && codename="$(. /etc/os-release 2>/dev/null; printf '%s' "${VERSION_CODENAME:-}")"
    local -a apt_target=()
    [ -n "${codename}" ] && apt_target=(-t "${codename}")
    local -a runtime_libs=(libjson-glib-1.0-0)
    if apt-cache show libcurl4t64 >/dev/null 2>&1; then
        runtime_libs=(libcurl4t64 libjson-glib-1.0-0)
    else
        runtime_libs=(libcurl4 libjson-glib-1.0-0)
    fi
    apt-get install -y -qq --no-upgrade "${apt_target[@]}" \
        virt-viewer xserver-xorg xinit x11-xserver-utils xauth openbox xterm dbus-x11 \
        fonts-wqy-zenhei fonts-wqy-microhei locales sudo udev \
        "${runtime_libs[@]}" || return 1
    local cur_pkgs
    cur_pkgs="$(mktemp /tmp/sdmudesk-aptcheck.XXXXXX)"
    dpkg-query -W -f='${Package}\t${Version}\t${Status}\n' 2>/dev/null \
        | awk -F'\t' '$3=="install ok installed"' | sort > "${cur_pkgs}"
    if ! awk -F'\t' 'NR==FNR{before[$1]=$2;next} ($1 in before){if(before[$1]!=$2){print "changed: "$1" "before[$1]" -> "$2;bad=1} seen[$1]=1} END{for(p in before)if(!(p in seen)){print "missing: "p;bad=1};exit bad}' \
            "${BACKUP_DIR}/packages.before" "${cur_pkgs}"; then
        rm -f "${cur_pkgs}"
        echo "ERROR: a pre-existing package changed during installation"
        return 1
    fi
    rm -f "${cur_pkgs}"
    echo "packages installed"
    return 0
}

step_locale() {
    echo "configuring Chinese locale and fonts"
    if command -v locale-gen >/dev/null 2>&1; then
        sed -i 's/^# *\(zh_CN\.UTF-8 UTF-8\)/\1/' /etc/locale.gen 2>/dev/null || true
        sed -i 's/^# *\(en_US\.UTF-8 UTF-8\)/\1/' /etc/locale.gen 2>/dev/null || true
        grep -q '^zh_CN.UTF-8' /etc/locale.gen 2>/dev/null || echo 'zh_CN.UTF-8 UTF-8' >> /etc/locale.gen
        grep -q '^en_US.UTF-8' /etc/locale.gen 2>/dev/null || echo 'en_US.UTF-8 UTF-8' >> /etc/locale.gen
        locale-gen >/dev/null 2>&1 || echo "WARN: locale-gen failed"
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
    if [ -d /tmp/.X11-unix ]; then chmod 1777 /tmp/.X11-unix 2>/dev/null || true; fi
    rm -f /tmp/.X0-lock 2>/dev/null || true
    echo "locale and fonts configured"
    return 0
}

step_install_app() {
    echo "installing ${APP_DIR}/sdmudesk"
    install -d -m 755 "${APP_DIR}" || return 1
    install -m 755 "${PAYLOAD}/sdmudesk" "${APP_DIR}/sdmudesk" || return 1
    ln -sf "${APP_DIR}/sdmudesk" /usr/local/bin/sdmudesk || return 1
    if [ -f "${PAYLOAD}/VERSION" ]; then
        install -m 644 "${PAYLOAD}/VERSION" "${APP_DIR}/VERSION" || true
    fi
    install -d -m 700 "${TARGETS_DIR}" || return 1
    for seed in "${PAYLOAD}/targets"/*.ini; do
        [ -e "${seed}" ] || continue
        dest="${TARGETS_DIR}/$(basename "${seed}")"
        if [ ! -e "${dest}" ]; then
            install -m 600 -o "${KIOSK_UID}" -g "${KIOSK_GID}" "${seed}" "${dest}" || return 1
            echo "installed target: $(basename "${seed}")"
        else
            echo "kept existing target: $(basename "${seed}")"
        fi
    done
    chown -R "${KIOSK_UID}:${KIOSK_GID}" "${TARGETS_DIR}" || return 1
    find "${TARGETS_DIR}" -maxdepth 1 -name '*.ini' -type f -exec chmod 600 {} + || return 1
    find "${TARGETS_DIR}" -maxdepth 1 -name '*.ini' -type f -exec chown "${KIOSK_UID}:${KIOSK_GID}" {} + || return 1
    local count; count="$(find "${TARGETS_DIR}" -maxdepth 1 -name '*.ini' -type f | wc -l)"
    [ "${count}" -gt 0 ] || { echo "no target ini installed"; return 1; }
    echo "validating installed targets"
    runuser -u "${KIOSK_USER}" -- env SDMUDESK_TARGETS="${TARGETS_DIR}" SDMUDESK_LOG=/tmp/sdmudesk-install-check.log \
        "${APP_DIR}/sdmudesk" --check-targets || return 1
    return 0
}

step_autostart() {
    echo "configuring boot autostart"
    local warn=0
    local f
    if [ -d /run/systemd/system ]; then
        systemctl disable lightdm gdm3 sddm 2>/dev/null || true
        systemctl set-default multi-user.target 2>/dev/null || warn=1
        systemctl daemon-reload 2>/dev/null || warn=1
        systemctl enable getty@tty1 2>/dev/null || warn=1
    else
        echo "WARN: systemd is not running (chroot/container); unit enable skipped"
        warn=1
    fi
    rm -f /etc/lightdm/lightdm.conf.d/50-autologin.conf 2>/dev/null || true
    rm -f /etc/X11/Xsession.d/95vdiclient-autostart 2>/dev/null || true
    rm -f "${KIOSK_HOME}/.config/autostart/vdiclient-kiosk.desktop" 2>/dev/null || true

    install -d /etc/systemd/system/getty@tty1.service.d || return 1
    local agetty; agetty="$(command -v agetty || echo /sbin/agetty)"
    cat > /etc/systemd/system/getty@tty1.service.d/autologin.conf <<EOF || return 1
[Service]
ExecStart=
ExecStart=-${agetty} --autologin ${KIOSK_USER} --noclear %I \$TERM
EOF

    cat > "${KIOSK_HOME}/.bash_profile" <<'PROFILE' || return 1
# SdmuDesk Linux kiosk (generated by SdmuDesk-Linux-Setup.run)
# tty1 自登录后自动 startx; 连续失败 3 次停在文本终端 / auto-startx with fail breaker
[ -f "$HOME/.profile" ] && . "$HOME/.profile"
if [ -z "$DISPLAY" ] && [ "$(tty 2>/dev/null)" = "/dev/tty1" ] && command -v startx >/dev/null 2>&1; then
    if [ -e /tmp/sdmudesk-exit ]; then
        echo ""
        echo "SdmuDesk 已退出，停在文本终端 / exited, staying in text console"
        echo "重新进入 / re-enter: sudo reboot   或 / or: rm -f /tmp/sdmudesk-exit && startx"
    else
        _failfile="$HOME/.sdmudesk-fail"
        _n=$(cat "$_failfile" 2>/dev/null || echo 0)
        if [ "${_n:-0}" -ge 3 ] 2>/dev/null; then
            echo ""
            echo "SdmuDesk 已连续失败 ${_n} 次，停止自动启动 / failed ${_n} times, auto-start disabled"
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
fi
PROFILE

    cat > "${KIOSK_HOME}/.xinitrc" <<'XINITRC' || return 1
#!/bin/sh
# SdmuDesk Linux X session (generated by SdmuDesk-Linux-Setup.run)
LOG="$HOME/sdmudesk-xinit.log"
echo "=== sdmudesk session $(date '+%F %T') ===" >> "$LOG"
if command -v dbus-launch >/dev/null 2>&1; then
    eval "$(dbus-launch --sh-syntax)"
fi
xset s off -dpms s noblank 2>/dev/null || true

# openbox 让 remote-viewer --full-screen 能正确全屏 (没有 WM 时全屏提示不生效)
openbox >/dev/null 2>&1 &
_wm=$!
sleep 0.3
/opt/sdmudesk/sdmudesk >> "$LOG" 2>&1
_rc=$?
kill "$_wm" 2>/dev/null || true
wait "$_wm" 2>/dev/null || true

if [ "$_rc" -ne 0 ] && [ ! -e /tmp/sdmudesk-exit ]; then
    echo "[sdmudesk] exited rc=$_rc, showing log in xterm" >> "$LOG"
    _xf='WenQuanYi Zen Hei Mono'
    if ! fc-list 2>/dev/null | grep -qi 'WenQuanYi'; then _xf='Monospace'; fi
    exec xterm -fa "$_xf" -fs 14 -bg black -fg '#7EE787' -geometry 100x28-0-0 \
        -e sh -c 'echo "SdmuDesk 启动失败 / start failed, log:"; tail -30 "$HOME/sdmudesk-xinit.log"; echo; echo "按回车关闭 / press Enter to close"; read x; exit 1'
fi
exit "$_rc"
XINITRC

    for f in "${KIOSK_HOME}/.bash_profile" "${KIOSK_HOME}/.xinitrc"; do
        sed -i 's/\r$//' "${f}" 2>/dev/null || true
        chown "${KIOSK_UID}:${KIOSK_GID}" "${f}" || return 1
    done
    chmod 644 "${KIOSK_HOME}/.bash_profile"
    chmod 755 "${KIOSK_HOME}/.xinitrc"
    if [ "${warn}" -eq 1 ]; then return 10; fi
    return 0
}

step_permissions() {
    echo "configuring udev and sudoers"
    cat > /etc/udev/rules.d/99-sdmudesk-usb.rules <<'EOF' || return 1
# SdmuDesk Linux USB redirection | USB 重定向
SUBSYSTEM=="usb", MODE="0666"
SUBSYSTEM=="usb_device", MODE="0666"
EOF
    udevadm control --reload-rules 2>/dev/null || true
    udevadm trigger 2>/dev/null || true
    cat > /etc/sudoers.d/sdmudesk-poweroff <<EOF || return 1
${KIOSK_USER} ALL=NOPASSWD: /sbin/poweroff, /usr/bin/systemctl poweroff
EOF
    chmod 440 /etc/sudoers.d/sdmudesk-poweroff
    if ! visudo -cf /etc/sudoers.d/sdmudesk-poweroff >/dev/null 2>&1; then
        rm -f /etc/sudoers.d/sdmudesk-poweroff
        echo "visudo validation failed"
        return 1
    fi
    echo "udev and sudoers configured"
    return 0
}

step_selfcheck() {
    echo "running self-check"
    local warn=0
    [ -x "${APP_DIR}/sdmudesk" ] || { echo "binary missing"; return 1; }
    if ldd "${APP_DIR}/sdmudesk" 2>/dev/null | grep -q 'not found'; then
        echo "shared library missing:"; ldd "${APP_DIR}/sdmudesk" | grep 'not found'; return 1
    fi
    command -v remote-viewer >/dev/null 2>&1 || { echo "remote-viewer missing"; return 1; }
    [ -f /etc/systemd/system/getty@tty1.service.d/autologin.conf ] || { echo "autologin drop-in missing"; return 1; }
    grep -q '/opt/sdmudesk/sdmudesk' "${KIOSK_HOME}/.xinitrc" || { echo "xinitrc missing launcher"; return 1; }
    visudo -cf /etc/sudoers.d/sdmudesk-poweroff >/dev/null 2>&1 || { echo "sudoers invalid"; return 1; }
    [ -x "${RESTORE_BIN}" ] || { echo "restore helper missing"; return 1; }
    [ -f "${BACKUP_DIR}/backup.ok" ] || { echo "pre-install snapshot missing"; return 1; }
    if fc-list 2>/dev/null | grep -qiE 'wqy|wenquanyi' \
        || [ -f /usr/share/fonts/truetype/wqy/wqy-zenhei.ttc ] \
        || [ -f /usr/share/fonts/truetype/wqy/wqy-microhei.ttc ]; then
        echo "CJK font OK"
    else
        echo "WARN: CJK font missing"
        warn=1
    fi
    if locale -a 2>/dev/null | grep -qi 'zh_CN.utf8'; then echo "zh_CN.UTF-8 locale OK"; else echo "WARN: zh_CN.UTF-8 locale missing"; warn=1; fi
    echo "checking PVE API and SPICE proxy for every installed target"
    if timeout 60 runuser -u "${KIOSK_USER}" -- env SDMUDESK_TARGETS="${TARGETS_DIR}" SDMUDESK_LOG=/tmp/sdmudesk-api-check.log \
            "${APP_DIR}/sdmudesk" --check-api; then
        echo "PVE API check OK"
    else
        echo "WARN: PVE API/SPICE check failed now (network or targets); installation continues"
        warn=1
    fi
    rm -f /tmp/sdmudesk-api-check.log
    if [ "${warn}" -eq 1 ]; then return 10; fi
    return 0
}

step_finalize() {
    [ -x "${RESTORE_BIN}" ] || { echo "restore helper missing"; return 1; }
    [ -f "${BACKUP_DIR}/backup.ok" ] || { echo "pre-install snapshot missing"; return 1; }
    rm -f /tmp/sdmudesk-exit "${KIOSK_HOME}/.sdmudesk-fail" 2>/dev/null || true
    sync
    echo "finalize OK; rollback ready: ${RESTORE_BIN}"
    return 0
}

run_step 1 step_system
run_step 2 step_snapshot
run_step 3 step_apt
run_step 4 step_locale
run_step 5 step_install_app
run_step 6 step_autostart
run_step 7 step_permissions
run_step 8 step_selfcheck
run_step 9 step_finalize

COUNT_INI="$(find "${TARGETS_DIR}" -maxdepth 1 -name '*.ini' -type f | wc -l)"
show_final() {
    local secs="$1"
    clear_screen
    draw_header
    printf '\n  %s[OK] 安装完成 / Installation complete%s\n\n' "${C_G}" "${C_RST}"
    printf '  程序/App        : %s/sdmudesk (v%s)\n' "${APP_DIR}" "${VERSION}"
    printf '  目标配置/Targets: %s/*.ini  (%s 个 / total %s)\n' "${TARGETS_DIR}" "${COUNT_INI}" "${COUNT_INI}"
    printf '  自启/Autostart  : tty1 自动登录 -> startx -> openbox -> SdmuDesk\n'
    printf '  维护/Maintain   : 直接编辑 %s/*.ini；选择页按 F5 重载\n' "${TARGETS_DIR}"
    printf '  日志/Logs       : ~/sdmudesk.log  ~/sdmudesk-xinit.log  %s\n' "${LOG_FILE}"
    printf '  恢复/Restore    : sudo sdmudesk-restore  （回滚到安装前的 Debian）\n'
    if [ "${secs}" -gt 0 ]; then
        printf '\n  系统将在 %s 秒后自动重启，进入可视化选择页 / Rebooting in %s s into the selection page\n' "${secs}" "${secs}"
        printf '  按 R 立即重启 / press R to reboot now；按 C 取消重启 / press C to cancel reboot\n'
    fi
}

if [ "${SDMU_INSTALL_NO_REBOOT:-0}" = "1" ]; then
    show_final 0
    printf '\n  SDMU_INSTALL_NO_REBOOT=1: 跳过重启 / reboot skipped (test mode)\n'
    exit 0
fi

seconds=10
while [ "${seconds}" -gt 0 ]; do
    show_final "${seconds}"
    key=""
    if IFS= read -r -t 1 -n 1 key; then
        case "${key}" in
            r|R) break ;;
            c|C)
                clear_screen
                printf '已取消重启 / reboot cancelled. 稍后手动重启: sudo reboot\n'
                exit 0
                ;;
        esac
    fi
    seconds=$((seconds - 1))
done
show_final 0
if [ -d /run/systemd/system ]; then
    systemctl reboot --no-block || reboot
else
    reboot
fi
