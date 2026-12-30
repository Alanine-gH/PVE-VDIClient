#!/bin/bash
# =============================================================
# sdmudesk-restore — restore Debian to the state before SdmuDesk was installed.
# Installed by SdmuDesk-Linux-Setup.run; expects /var/lib/sdmudesk-preinstall/.
# Usage: sudo sdmudesk-restore [-y|--yes]
# =============================================================
set -uo pipefail
export LANG=C.UTF-8
export DEBIAN_FRONTEND=noninteractive

BK="/var/lib/sdmudesk-preinstall"
LOG="/var/log/sdmudesk-restore.log"
SELF_PATH="/usr/local/bin/sdmudesk-restore"

say() {
    printf '%s\n' "$*"
    printf '%s\n' "$*" >> "$LOG" 2>/dev/null || true
}

if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
    echo "用法 / Usage: sudo sdmudesk-restore [-y|--yes]"
    echo "恢复到安装 SdmuDesk 之前的 Debian 状态 / Restore Debian to the pre-SdmuDesk state."
    exit 0
fi

if [ "$(id -u)" -ne 0 ]; then
    if command -v sudo >/dev/null 2>&1; then
        exec sudo -- bash "$0" "$@"
    fi
    echo "需要 root 权限 / root required: sudo sdmudesk-restore" >&2
    exit 1
fi

: > "$LOG" 2>/dev/null || true

if [ ! -d "$BK" ] || [ ! -f "$BK/backup.ok" ] || [ ! -f "$BK/manifest" ] || [ ! -f "$BK/packages.before" ]; then
    say "[FAIL] 没有可用的安装前快照 / no pre-install snapshot at $BK"
    say "      可能已经恢复过，或不是由 SdmuDesk-Linux-Setup.run 安装的。"
    exit 1
fi

ASSUME_YES=0
case "${1:-}" in -y|--yes) ASSUME_YES=1 ;; esac
if [ "$ASSUME_YES" -ne 1 ]; then
    echo ""
    echo "============================================================"
    echo " SdmuDesk 恢复程序 / Restore to pre-install state"
    echo "============================================================"
    echo " 将恢复 Debian 到安装 SdmuDesk 之前："
    echo "   · 移除 /opt/sdmudesk、启动器与恢复程序"
    echo "   · 还原被修改的配置文件和 systemd 自启状态"
    echo "   · 卸载安装器新装的软件包，恢复旧版本"
    echo "   · 删除安装前快照"
    echo ""
    read -r -p "确认恢复? / Confirm restore? [y/N]: " ans || ans=""
    case "$ans" in y|Y|yes|YES) ;; *) echo "已取消 / cancelled"; exit 1 ;; esac
fi

say "[1/6] 停止 SdmuDesk 进程 / stopping processes"
pkill -x sdmudesk 2>/dev/null || true
pkill -x remote-viewer 2>/dev/null || true
pkill -x idesk 2>/dev/null || true
sleep 0.3

# ---------- file restoration (self path deferred until everything succeeded) ----------
say "[2/6] 恢复文件与配置 / restoring files and configs"
# Do not restore the running script or install log before apt operations finish.
while IFS=$'\t' read -r status path; do
    [ -n "${path:-}" ] || continue
    case "$path" in /*) ;; *) say "  skip invalid manifest path: $path"; continue ;; esac
    case "$path" in
        /|/etc|/usr|/var|/home|/opt|/usr/local|/etc/systemd/system|/etc/sudoers.d|/etc/udev/rules.d)
            say "  skip protected path: $path"; continue ;;
    esac
    if [ "$path" = "$SELF_PATH" ]; then
        continue
    fi
    if [ "$status" = "PRESENT" ]; then
        src="$BK/files$path"
        if [ -e "$src" ] || [ -L "$src" ]; then
            rm -rf -- "$path"
            mkdir -p -- "$(dirname "$path")"
            cp -a -- "$src" "$path" || { say "  WARN: failed to restore $path"; }
            log_safe="restored $path"
            say "  $log_safe"
        else
            say "  WARN: backup missing for $path"
        fi
    else
        rm -rf -- "$path"
        say "  removed $path"
    fi
done < "$BK/manifest"

# ---------- systemd symlink state (default target, enabled display managers, getty@tty1) ----------
say "[3/6] 恢复 systemd 自启状态 / restoring systemd links"
WATCH_RE='(^|/)(default\.target|display-manager\.service|lightdm\.service|gdm3\.service|sddm\.service|getty@tty1\.service)$'
if [ -d /etc/systemd/system ]; then
    SYMLINKS_TMP="$(mktemp /tmp/sdmudesk-symlinks.XXXXXX)"
    find /etc/systemd/system -xdev -type l -print > "$SYMLINKS_TMP" 2>/dev/null || true
    while IFS= read -r link; do
        if printf '%s\n' "$link" | grep -Eq "$WATCH_RE"; then
            rm -f -- "$link"
        fi
    done < "$SYMLINKS_TMP"
    rm -f "$SYMLINKS_TMP"
    if [ -f "$BK/systemd-links.before" ]; then
        while IFS=$'\t' read -r link target; do
            [ -n "${link:-}" ] && [ -n "${target:-}" ] || continue
            if printf '%s\n' "$link" | grep -Eq "$WATCH_RE"; then
                mkdir -p -- "$(dirname "$link")"
                ln -sfn -- "$target" "$link"
                say "  symlink $link -> $target"
            fi
        done < "$BK/systemd-links.before"
    fi
fi
if [ -d /run/systemd/system ] && command -v systemctl >/dev/null 2>&1; then
    systemctl daemon-reload 2>/dev/null || true
fi

# ---------- packages ----------
say "[4/6] 恢复软件包 / restoring packages"
CUR_TMP="$(mktemp /tmp/sdmudesk-current.XXXXXX)"
BEF_TMP="$(mktemp /tmp/sdmudesk-before.XXXXXX)"
NEW_TMP="$(mktemp /tmp/sdmudesk-new.XXXXXX)"
CHG_TMP="$(mktemp /tmp/sdmudesk-changed.XXXXXX)"
FAILURES=0

dpkg-query -W -f='${Package}\t${Version}\t${Status}\n' 2>/dev/null \
    | awk -F'\t' '$3=="install ok installed" {print $1"\t"$2}' | sort > "$CUR_TMP"
awk -F'\t' '$3=="install ok installed" {print $1"\t"$2}' "$BK/packages.before" | sort > "$BEF_TMP"

# packages that exist now but did not exist before installation
awk -F'\t' 'NR==FNR{before[$1]=1;next} !($1 in before){print $1}' "$BEF_TMP" "$CUR_TMP" > "$NEW_TMP"

if [ -s "$NEW_TMP" ]; then
    mapfile -t NEW_PKGS < "$NEW_TMP"
    say "  卸载安装器新装的 ${#NEW_PKGS[@]} 个软件包 / purging ${#NEW_PKGS[@]} newly installed packages"
    # NEW_PKGS is computed strictly as "installed now, absent in the pre-install snapshot".
    # Some minimal Debian images lack Essential packages that our dependencies pull in
    # (e.g. adduser on trixie); allow removing only those newly installed packages.
    if ! SUDO_FORCE_REMOVE=yes apt-get purge -y -q --allow-remove-essential "${NEW_PKGS[@]}" >> "$LOG" 2>&1; then
        say "  WARN: apt purge returned non-zero; see $LOG"
        FAILURES=$((FAILURES + 1))
    fi
else
    say "  没有新装软件包 / no new packages"
fi

# If a pre-existing package changed version during installation, try to reinstall the old version.
dpkg-query -W -f='${Package}\t${Version}\t${Status}\n' 2>/dev/null \
    | awk -F'\t' '$3=="install ok installed" {print $1"\t"$2}' | sort > "$CUR_TMP"
awk -F'\t' 'NR==FNR{cur[$1]=$2;next} cur[$1]!=$2{print $1"=" $2}' "$CUR_TMP" "$BEF_TMP" > "$CHG_TMP"
if [ -s "$CHG_TMP" ]; then
    say "  恢复原有软件包版本 / restoring pre-existing package versions"
    while IFS= read -r spec; do
        [ -n "$spec" ] || continue
        if ! apt-get install -y -q --allow-downgrades --no-install-recommends "$spec" >> "$LOG" 2>&1; then
            say "  WARN: could not restore $spec (see $LOG)"
            FAILURES=$((FAILURES + 1))
        fi
    done < "$CHG_TMP"
fi

# Restore manual package marks for packages that existed before (best effort).
if [ -s "$BK/manual.before" ] && [ -s "$CUR_TMP" ]; then
    awk -F'\t' 'NR==FNR{m[$1]=1;next} ($1 in m){print $1}' "$BK/manual.before" "$CUR_TMP" > "$CHG_TMP"
    if [ -s "$CHG_TMP" ]; then
        xargs -r apt-mark manual < "$CHG_TMP" >> "$LOG" 2>&1 || true
    fi
fi
rm -f "$CUR_TMP" "$BEF_TMP" "$NEW_TMP" "$CHG_TMP"

# ---------- refresh derived caches / cleanup ----------
say "[5/6] 刷新系统缓存并清理 / refreshing caches and cleaning"
if command -v udevadm >/dev/null 2>&1; then
    udevadm control --reload-rules 2>/dev/null || true
fi
if command -v locale-gen >/dev/null 2>&1; then
    locale-gen >/dev/null 2>&1 || true
fi
# Clean runtime scratch files without touching an active /tmp/sdmudesk-setup.* payload directory.
rm -f /tmp/sdmudesk-exit /tmp/sdmudesk_*.vv /tmp/sdmudesk-*.log /tmp/sdmudesk-*.lock \
    /tmp/sdmudesk-aptcheck.* /tmp/sdmudesk-symlinks.* /tmp/sdmudesk-current.* \
    /tmp/sdmudesk-before.* /tmp/sdmudesk-new.* /tmp/sdmudesk-changed.* 2>/dev/null || true
if [ -f "$BK/meta" ]; then
    _khome="$(awk -F= '$1=="KIOSK_HOME"{print $2; exit}' "$BK/meta" 2>/dev/null || true)"
    if [ -n "${_khome:-}" ] && [ -d "$_khome" ]; then
        rm -f -- "$_khome/.sdmudesk-fail" 2>/dev/null || true
    fi
fi
rm -rf "$BK/systemd-tmp" 2>/dev/null || true

if [ "$FAILURES" -ne 0 ]; then
    say "[FAIL] 恢复未完全成功（$FAILURES 个软件包步骤失败）。备份仍保留：$BK"
    say "       请查看 $LOG，修复后重新运行 sudo sdmudesk-restore"
    exit 1
fi

# ---------- final: handle self path, backup dir and logs ----------
say "[6/6] 移除恢复脚本与快照 / removing restore script and snapshot"
SELF_STATUS="$(awk -F'\t' -v p="$SELF_PATH" '$2==p{print $1}' "$BK/manifest" | head -n1)"
if [ "$SELF_STATUS" = "PRESENT" ] && { [ -e "$BK/files$SELF_PATH" ] || [ -L "$BK/files$SELF_PATH" ]; }; then
    rm -rf -- "$SELF_PATH"
    mkdir -p -- "$(dirname "$SELF_PATH")"
    cp -a -- "$BK/files$SELF_PATH" "$SELF_PATH" 2>/dev/null || true
elif [ "$SELF_STATUS" = "ABSENT" ] || [ -z "$SELF_STATUS" ]; then
    rm -f -- "$SELF_PATH"
fi
rm -rf "$BK"
rm -f /var/log/sdmudesk-install.log /var/log/sdmudesk-restore.log 2>/dev/null || true
# Do not recreate the log after removing it: report the final success only on stdout.
LOG="/dev/null"
say "[OK] 已恢复到安装 SdmuDesk 之前的状态 / restored to pre-install state"
say "     请重启使 systemd/自启状态生效 / reboot to apply: sudo reboot"
exit 0
