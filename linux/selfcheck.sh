#!/bin/bash
# =============================================================
# selfcheck.sh — PVE-VDIClient 部署后自检 / post-deploy self-check
# 由 deploy_kiosk.sh (双模式) 调用, 自身不接受命令行参数(用环境变量传入)
# 用法 / usage:
#   SELFCHECK_MODE=startx|lightdm SELFCHECK_CONFIG=<ini> SELFCHECK_USER=<kiosk用户> bash selfcheck.sh
# 退出码 / exit: 0 = 无阻塞项, 1 = 有 FAIL
# 只读: 不修改任何文件, 仅打印结论与修复建议
# =============================================================
set -uo pipefail

MODE="${SELFCHECK_MODE:-startx}"
CONFIG="${SELFCHECK_CONFIG:-}"
KUSER="${SELFCHECK_USER:-}"
[ -n "${MODE}" ] || MODE="startx"
[ -n "${CONFIG}" ] || CONFIG="/opt/PVE-VDIClient/vdiclient.ini"
[ -n "${KUSER}" ] || KUSER="kiosk"
APP_DIR="$(dirname "${CONFIG}")"
# core/linux/windows 布局: 核心在 ${APP_DIR}/core; 旧平铺布局回退到 APP_DIR
if [ -f "${APP_DIR}/core/vdiclient.py" ]; then CORE_DIR="${APP_DIR}/core"; else CORE_DIR="${APP_DIR}"; fi
if [ -d "/etc/lightdm" ] && [ "${MODE}" = "auto" ]; then MODE="lightdm"; fi

C_G="\033[32m"; C_Y="\033[33m"; C_R="\033[31m"; C_N="\033[0m"
PASS=0; FAIL=0; WARN=0
ok()  { PASS=$((PASS+1)); printf "  ${C_G}[PASS]${C_N} %s\n" "$1"; return 0; }
bad() {
    FAIL=$((FAIL+1)); printf "  ${C_R}[FAIL]${C_N} %s\n" "$1"
    if [ -n "${2:-}" ]; then printf "         ${C_Y}修复/fix:${C_N} %s\n" "$2"; fi
    return 0
}
wn()  {
    WARN=$((WARN+1)); printf "  ${C_Y}[WARN]${C_N} %s\n" "$1"
    if [ -n "${2:-}" ]; then printf "         %s\n" "$2"; fi
    return 0
}

echo ""
echo "============================================================"
echo " 部署自检 / post-deploy self-check   (mode=${MODE}, user=${KUSER})"
echo "------------------------------------------------------------"

# ---------- 1. 磁盘 ----------
AVAIL_MB=$(df -Pm "${APP_DIR}" 2>/dev/null | awk 'NR==2{print $4}') || true
if [ -n "${AVAIL_MB}" ] && [ "${AVAIL_MB}" -ge 300 ] 2>/dev/null; then
    ok "磁盘余量/disk free ${AVAIL_MB}MB (>=300MB)"
else
    bad "磁盘余量不足/low disk: ${AVAIL_MB:-?}MB" "清理后重跑/clean up then re-run: df -h ${APP_DIR}"
fi

# ---------- 2. venv 与依赖 ----------
VENV_PY="${APP_DIR}/venv/bin/python"
if "${VENV_PY}" -c 'import proxmoxer, requests, customtkinter' 2>/dev/null; then
    ok "Python 依赖可导入/python deps importable (proxmoxer/requests/customtkinter)"
else
    bad "Python 依赖缺失/deps missing or import failed" "${VENV_PY} -m pip install -r ${CORE_DIR}/requirements.txt"
fi
if "${VENV_PY}" -c "import ast;ast.parse(open('${CORE_DIR}/vdiclient.py',encoding='utf-8').read());ast.parse(open('${CORE_DIR}/poweroff_watchdog.py',encoding='utf-8').read())" 2>/dev/null; then
    ok "vdiclient.py / poweroff_watchdog.py 语法正常/syntax ok"
else
    bad "源码语法或编码异常/source syntax or encoding error" "git -C ${APP_DIR} pull --ff-only 后重跑/then re-run"
fi
if command -v remote-viewer >/dev/null 2>&1; then
    ok "remote-viewer 就绪/ready: $(command -v remote-viewer)"
else
    bad "缺 remote-viewer, 无法打开 SPICE/missing remote-viewer" "apt install -y virt-viewer"
fi

# ---------- 3. ini 完整性与权限 ----------
INI_ONE=$(python3 - "${CONFIG}" <<'PYEOF' 2>/dev/null
import sys, json, configparser, os
path = sys.argv[1]
if not os.path.isfile(path):
    print("FAIL|ini 不存在"); raise SystemExit
mode = oct(os.stat(path).st_mode & 0o777)
cp = configparser.ConfigParser(delimiters='=')
try:
    cp.read(path)
except Exception as e:
    print(f"FAIL|ini 无法解析: {e!r}"); raise SystemExit
missing = []
if 'General' not in cp: missing.append('[General]')
if 'Hosts.PVE' not in cp:
    missing.append('[Hosts.PVE]')
else:
    h = cp['Hosts.PVE']
    try:
        if not json.loads(h['hostpool']): missing.append('hostpool 为空')
    except Exception:
        missing.append('hostpool 非合法 JSON')
    for k in ('auth_backend', 'user', 'token_name', 'token_value', 'auto_vmid'):
        if not str(h.get(k, '')).strip(): missing.append(k)
if missing:
    print("FAIL|ini 缺项: " + ", ".join(missing)); raise SystemExit
print(f"PASS|ini 完整 (权限 {mode})" if mode == '0o600' else f"WARN|ini 完整但权限为 {mode}, 建议 600")
PYEOF
) || true
INI_ST="${INI_ONE%%|*}"; INI_MSG="${INI_ONE#*|}"
case "${INI_ST}" in
    PASS) ok "${INI_MSG}" ;;
    WARN) wn "${INI_MSG}" "chmod 600 ${CONFIG}" ;;
    *)    bad "${INI_MSG}" "REGEN_INI=1 重跑部署脚本, 或删 ${CONFIG} 后重跑" ;;
esac

# 以运行用户身份验证可读 —— root 能读不代表 kiosk 能读(踩过: 属主 root + 600 -> No parsable sections)
if su -s /bin/sh -c "test -r '${CONFIG}'" "${KUSER}" 2>/dev/null; then
    ok "ini 对运行用户/readable by ${KUSER}: yes"
else
    bad "ini 对 ${KUSER} 不可读/not readable -> vdiclient reports No parsable sections" \
        "chown ${KUSER}:${KUSER} ${CONFIG} && chmod 600 ${CONFIG}"
fi
if [ -x "${VENV_PY}" ]; then
    if su -s /bin/sh -c "test -x '${VENV_PY}'" "${KUSER}" 2>/dev/null; then
        ok "venv python 对/executable by ${KUSER}: yes"
    else
        bad "venv python 对/not executable by ${KUSER}" "chmod -R a+rX ${APP_DIR}/venv"
    fi
fi
if su -s /bin/sh -c "test -x '${APP_DIR}'" "${KUSER}" 2>/dev/null; then
    ok "应用目录对/enterable by ${KUSER}: yes"
else
    bad "应用目录/app dir not enterable by ${KUSER}: ${APP_DIR}" "chmod 755 ${APP_DIR}"
fi

# ---------- 4. PVE API / 权限 / VM / SPICE ----------
PVE_LINE=$(python3 - "${CONFIG}" <<'PYEOF' 2>/dev/null
import sys, json, configparser
cp = configparser.ConfigParser(delimiters='=')
cp.read(sys.argv[1])
try:
    h = cp['Hosts.PVE']
    ip, port = next(iter(json.loads(h['hostpool']).items()))
    print("|".join([str(ip), str(port), h.get('user',''), h.get('auth_backend','pam'),
                    h.get('token_name','') or '', h.get('token_value','') or '',
                    str(h.get('auto_vmid',''))]))
except Exception:
    pass
PYEOF
) || true
IFS='|' read -r PVE_IP PVE_PORT PVE_USER PVE_BACKEND TOKEN_NAME TOKEN_VALUE AUTO_VMID <<< "${PVE_LINE}"

if [ -z "${PVE_LINE}" ]; then
    bad "无法从 ini 解析 PVE 参数/cannot parse PVE params (python3 or ini broken)" \
        "先确认/check: python3 -V; 再重跑部署脚本/then re-run the deploy script"
elif [ -n "${TOKEN_NAME:-}" ] && [ -n "${TOKEN_VALUE:-}" ]; then
    API_OUT=$(python3 - "${PVE_IP}" "${PVE_PORT}" "${PVE_USER}" "${PVE_BACKEND}" \
        "${TOKEN_NAME}" "${TOKEN_VALUE}" "${AUTO_VMID}" <<'PYEOF' 2>/dev/null
import sys, json, ssl, socket, urllib.request, urllib.error
ip, port, user, backend, tname, tval, vmid = sys.argv[1:8]
ctx = ssl.create_default_context(); ctx.check_hostname = False; ctx.verify_mode = ssl.CERT_NONE
auth = f"PVEAPIToken={user}@{backend}!{tname}={tval}"

def api(path, post=False):
    r = urllib.request.Request(f"https://{ip}:{port}{path}", headers={"Authorization": auth})
    if post:
        r.method = "POST"
    return json.load(urllib.request.urlopen(r, context=ctx, timeout=15))["data"]

try:
    api("/api2/json/version")
except urllib.error.HTTPError as e:
    hint = {401: "Token 名/值或 user@realm 不匹配", 403: "创建 Token 时未取消『特权分离』"}.get(e.code, f"HTTP {e.code}")
    print(f"FAIL|PVE API 拒绝: {hint}"); raise SystemExit
except urllib.error.URLError as e:
    reason = getattr(e, "reason", e)
    if isinstance(reason, socket.timeout) or "timed out" in str(reason).lower():
        print(f"FAIL|连接 {ip}:{port} 超时 — 网段/防火墙/MTU(可试 MTU 1400)")
    else:
        print(f"FAIL|PVE 不可达: {reason}")
    raise SystemExit
except Exception as e:
    print(f"FAIL|PVE 不可达: {type(e).__name__}"); raise SystemExit
print("PASS|PVE API 可达, Token 认证通过")

try:
    nodes = [n["node"] for n in api("/api2/json/nodes")]
except Exception as e:
    print(f"FAIL|无法列出节点 ({type(e).__name__})"); raise SystemExit

found = None
errors = []
allvms = []
for n in nodes:
    try:
        for vm in api(f"/api2/json/nodes/{n}/qemu"):
            allvms.append((vm.get("vmid"), vm.get("name", "?"), n))
            if str(vm.get("vmid")) == str(vmid):
                found = n
    except urllib.error.HTTPError as e:
        errors.append(f"{n}=HTTP {e.code}")
    except Exception as e:
        errors.append(f"{n}={type(e).__name__}")
if not found:
    if errors:
        print(f"FAIL|无法列出 VM ({', '.join(errors)}): Token 缺 VM.Audit 或节点不可达")
    else:
        listing = ", ".join(f"{v}({nm})" for v, nm, _ in allvms) or "无"
        print(f"FAIL|没有 VMID={vmid}; 该节点上的 VM: {listing} — 请修正 auto_vmid")
    raise SystemExit
print(f"PASS|找到 VM {vmid} (节点 {found})")

try:
    st = api(f"/api2/json/nodes/{found}/qemu/{vmid}/status/current")
    print(f"PASS|VM 状态可查 (status={st.get('status')}, name={st.get('name')})")
except urllib.error.HTTPError as e:
    print(f"FAIL|读取 VM 状态被拒 (HTTP {e.code}): Token 缺 VM.Audit"); raise SystemExit

try:
    sp = api(f"/api2/json/nodes/{found}/qemu/{vmid}/spiceproxy", post=True)
    print(f"PASS|SPICE 配置可用 (proxy={sp.get('proxy','') or '空'})")
except urllib.error.HTTPError as e:
    hint = "VM 显示未设为 SPICE(qxl) 或 Token 缺 VM.Console" if e.code in (400, 500) else f"HTTP {e.code}"
    print(f"FAIL|获取 SPICE 配置失败: {hint}")
try:
    api(f"/api2/json/nodes/{found}/qemu/{vmid}/agent/get-osinfo")
    print("PASS|客户机 QEMU Guest Agent 通畅 (可推送断开文件)")
except Exception:
    print("WARN|客户机 guest agent 不通: 断开文件改由连接时重推/手工拷贝 | PVE 选项勾 Agent + VM 冷启动 + VM 内装 qemu-guest-agent")
PYEOF
) || true
    while IFS='|' read -r _st _msg; do
        [ -n "${_msg:-}" ] || continue
        case "${_st}" in
            PASS) ok "${_msg}" ;;
            WARN) wn "${_msg}" ;;
            *)    bad "${_msg}" "按提示修正 PVE Token 权限(VM.Audit/VM.Console/VM.PowerMgmt) 与 auto_vmid" ;;
        esac
    done <<< "${API_OUT}"
else
    wn "未配置 Token/token not set: manual login each time" "在 ini 填 token_name/token_value 可无人值守/fill both for unattended"
fi

# ---------- 5. SPICE 代理 ----------
PROXY_LINE=$(awk '/^\[SpiceProxyRedirect\]/{f=1;next} /^\[/{f=0} \
    f && $0 !~ /^[[:space:]]*#/ && NF {print; exit}' "${CONFIG}") || true
if [ -n "${PROXY_LINE}" ]; then
    ok "SPICE 代理改写已写入/proxy rewrite present: ${PROXY_LINE}"
else
    wn "未写入 [SpiceProxyRedirect]/not written (same subnet ok; cross-subnet fails)" \
       "手工在 ini 增加/add manually: PVE proxy = ${PVE_IP}:3128"
fi

# ---------- 6. 应用目录文件属主(运行用户视角) ----------
for _f in vdiclient.py poweroff_watchdog.py disconnect_key; do
    _p="${APP_DIR}/${_f}"
    case "${_f}" in vdiclient.py|poweroff_watchdog.py) _p="${CORE_DIR}/${_f}" ;; esac
    if [ -f "${_p}" ]; then
        if su -s /bin/sh -c "test -r '${_p}'" "${KUSER}" 2>/dev/null; then
            ok "${_f} 可读/readable by ${KUSER}"
        else
            bad "${_f} 不可读/not readable by ${KUSER}" "chown ${KUSER}:${KUSER} ${_p}"
        fi
    fi
done

# ---------- 6.5 中文显示前提 ----------
if locale -a 2>/dev/null | grep -qi 'zh_CN.utf8'; then
    ok "中文 locale 已生成/zh_CN.UTF-8 present" "locale ok"
else
    wn "缺 zh_CN.UTF-8 locale: 中文可能显示为方块" "确认 /etc/locale.gen 后执行 locale-gen"
fi
if fc-list 2>/dev/null | grep -qiE 'wqy|wenquanyi|noto.*cjk'; then
    ok "中文字体已安装/CJK font present" "CJK font ok"
else
    wn "缺中文字体: 中文会渲染成方块(英文仍可读)" "apt install -y fonts-wqy-zenhei fonts-wqy-microhei && fc-cache -f"
fi

# ---------- 7. USB 与关机链路 ----------
if grep -q 'MODE="0666"' /etc/udev/rules.d/99-usb-redirect.rules 2>/dev/null; then
    ok "USB udev 规则/rule in place (0666)"
else
    bad "USB udev 规则缺失/rule missing" "重跑部署脚本/re-run deploy script"
fi
if visudo -c -q >/dev/null 2>&1; then
    if grep -q poweroff /etc/sudoers.d/vdiclient-kiosk-poweroff 2>/dev/null; then
        ok "sudoers 仅放行/allows only poweroff"
    else
        bad "sudoers 未配置/not configured (watchdog cannot power off)" "重跑部署脚本/re-run deploy script"
    fi
else
    bad "sudoers 语法错误/syntax error" "visudo -c 查看/check"
fi
systemctl is-active --quiet ssh 2>/dev/null \
    && ok "ssh 服务运行中 (手工排查可用)" \
    || wn "ssh 未运行 (不影响连接, 仅影响远程排查)" "systemctl enable --now ssh"

# ---------- 8. 图形启动方式(按 mode 分支) ----------
# 先确认用户存在, 否则后面拼出的路径都是错的(/xinit.log 之类)
KHOME=$(getent passwd "${KUSER}" 2>/dev/null | cut -d: -f6)
if [ -z "${KHOME}" ] || [ ! -d "${KHOME}" ]; then
    bad "用户 ${KUSER} 不存在/user missing or no home: cannot check graphical setup" \
        "重跑部署脚本/re-run deploy (creates the user)"
    KHOME="/home/${KUSER}"
fi

if [ "${MODE}" = "lightdm" ]; then
    if grep -qs "autologin-user=${KUSER}" /etc/lightdm/lightdm.conf.d/*.conf; then
        ok "lightdm 自动登录/autologin configured (${KUSER})"
    else
        bad "lightdm 未配置/autologin missing for ${KUSER}: boots to login box" "重跑 deploy_kiosk.sh/re-run"
    fi
    if id -nG "${KUSER}" 2>/dev/null | tr ' ' '\n' | grep -qx autologin; then
        ok "用户已在 autologin 组/user in autologin group"
    else
        wn "用户不在 autologin 组/user not in autologin group" "usermod -aG autologin ${KUSER}"
    fi
    if [ -f /etc/X11/Xsession.d/95vdiclient-autostart ]; then
        ok "Xsession.d 自启钩子/hook present"
    else
        bad "缺 Xsession.d 钩子/hook missing: vdiclient never starts" "重跑 deploy_kiosk.sh/re-run"
    fi
    if systemctl is-enabled lightdm >/dev/null 2>&1; then
        ok "lightdm 已 enable/enabled"
    else
        bad "lightdm 未 enable/not enabled: no graphical boot" "systemctl enable lightdm"
    fi
else
    if grep -qs "autologin ${KUSER}" /etc/systemd/system/getty@tty1.service.d/*.conf; then
        ok "tty1 自登录/autologin configured (${KUSER})"
    else
        bad "tty1 自登录未配置/autologin missing: boots to login prompt" "重跑 deploy_kiosk.sh/re-run (startx mode)"
    fi
    KHOME=$(getent passwd "${KUSER}" 2>/dev/null | cut -d: -f6)
    if [ -n "${KHOME}" ] && grep -qE '(^|[[:space:]/])startx([[:space:]]|$)' "${KHOME}/.bash_profile" 2>/dev/null; then
        ok ".bash_profile 会自动 startx/auto-startx on tty1"
    else
        bad ".bash_profile 未包含 startx/no startx call" "重跑 deploy_kiosk.sh/re-run (startx mode)"
    fi
    if [ -n "${KHOME}" ] && [ -f "${KHOME}/.xinitrc" ] && sh -n "${KHOME}/.xinitrc" 2>/dev/null; then
        ok ".xinitrc 语法/syntax ok"
    else
        bad ".xinitrc 缺失或语法错误/missing or bad syntax" "重跑 deploy_kiosk.sh/re-run (startx mode)"
    fi
    XSESS=0
    for _xs in /usr/share/xsessions/*.desktop; do
        [ -e "${_xs}" ] && XSESS=$((XSESS+1))
    done
    if [ "${XSESS}" -gt 0 ]; then
        ok "检测到/detected ${XSESS} 个桌面会话/desktop sessions"
        for _xs in /usr/share/xsessions/*.desktop; do
            [ -e "${_xs}" ] || continue
            _n=$(sed -n 's/^Name=//p' "${_xs}" | head -n1)
            _e=$(sed -n 's/^Exec=//p' "${_xs}" | head -n1 | sed 's/%[UuFfick]//g' | awk '{print $1}')
            if [ "${_e}" = "default" ] || [ "${_e}" = "none" ]; then
                _alt=$(readlink -f /etc/alternatives/x-session-manager 2>/dev/null)
                if [ -n "${_alt}" ] && [ -x "${_alt}" ]; then
                    ok "会话/session ${_n:-default} -> alternatives -> ${_alt}"
                else
                    wn "default 会话未设定/session-manager not set" ".xinitrc 会跳过并尝试其他/skipped, tries others"
                fi
            elif [ -n "${_e}" ] && command -v "${_e}" >/dev/null 2>&1; then
                ok "会话可用/session usable: ${_n:-?} -> ${_e}"
            else
                wn "会话/session ${_n:-?} 启动程序缺失/binary missing: ${_e:-?}" "装回桌面包或删该 .desktop/install pack or delete it"
            fi
        done
    else
        wn "未检测到桌面会话/no session: fallback to icons+terminal" "如需桌面/for a desktop: apt install -y xfce4"
    fi
    command -v xterm >/dev/null 2>&1 \
        && ok "兜底终端 xterm 就绪" \
        || bad "缺 xterm: 桌面起不来时无操作入口" "apt install -y xterm"
    if [ -n "${KHOME}" ] && grep -q 'fallback: wm + desktop icons + xterm' "${KHOME}/.xinitrc" 2>/dev/null; then
        ok ".xinitrc 含降级链/fallback chain present"
    else
        bad ".xinitrc 缺降级链/no fallback: black screen if desktop fails" "重跑 deploy_kiosk.sh/re-run (startx mode)"
    fi
    if [ -f "${KHOME}/桌面/教学桌面.desktop" ] || [ -f "${KHOME}/Desktop/教学桌面.desktop" ]; then
        ok "桌面图标/desktop icon deployed (教学桌面.desktop)"
    else
        bad "桌面图标缺失/desktop icon missing" "重跑 deploy_kiosk.sh/re-run (startx mode)"
    fi
    if [ -f /usr/local/share/icons/teaching-desktop.svg ]; then
        ok "SVG 图标存在/icon present"
    else
        bad "SVG 图标缺失/icon missing" "重跑 deploy_kiosk.sh/re-run (startx mode)"
    fi
    if [ -x /usr/local/bin/vdi ]; then
        ok "vdi 命令/command executable"
    else
        bad "vdi 命令缺失/command missing" "重跑 deploy_kiosk.sh/re-run (startx mode)"
    fi
    if [ -f "${KHOME}/xinit.log" ]; then
        ok "图形会话日志/session log: ${KHOME}/xinit.log"
    else
        wn "尚无 ${KHOME}/xinit.log (created after first startx)" "重启后/after reboot: sudo cat ${KHOME}/xinit.log"
    fi
fi

# ---------- 9. 用户与家目录属主 ----------
KHOME2=$(getent passwd "${KUSER}" 2>/dev/null | cut -d: -f6)
if [ -n "${KHOME2}" ]; then
    _own=$(stat -c '%U' "${KHOME2}" 2>/dev/null || echo "?")
    if [ "${_own}" = "${KUSER}" ]; then
        ok "家目录属主/home owner ok (${KUSER})"
    else
        bad "家目录属主/home owned by ${_own}: desktop cannot start" "chown -R ${KUSER}:${KUSER} ${KHOME2}"
    fi
    if [ -d "${KHOME2}/.config" ]; then
        _cown=$(stat -c '%U' "${KHOME2}/.config" 2>/dev/null || echo "?")
        if [ "${_cown}" = "${KUSER}" ]; then
            ok ".config 属主/owner ok"
        else
            bad ".config 属主/owned by ${_cown}: session init fails" "chown -R ${KUSER}:${KUSER} ${KHOME2}/.config"
        fi
    fi
fi
_gmiss=""
for _g in video audio render; do
    if getent group "${_g}" >/dev/null 2>&1 \
       && ! id -nG "${KUSER}" 2>/dev/null | tr ' ' '\n' | grep -qx "${_g}"; then
        _gmiss="${_gmiss} ${_g}"
    fi
done
if [ -z "${_gmiss}" ]; then
    ok "硬件组/groups ok (video/audio/render)"
else
    wn "未加入组/missing groups:${_gmiss}" "usermod -aG video,audio,render ${KUSER} 后重启/then reboot"
fi

# ---------- 汇总 ----------
echo ""
printf " 自检汇总/summary: ${C_G}PASS=%d${C_N}  ${C_Y}WARN=%d${C_N}  ${C_R}FAIL=%d${C_N}\n" \
    "${PASS}" "${WARN}" "${FAIL}"
if [ "${FAIL}" -gt 0 ]; then
    printf " ${C_R}[FAIL]${C_N} %d 项失败, 按上面 fix 提示处理后重跑部署脚本\n" "${FAIL}"
    printf "        %d check(s) failed; apply the fixes above and re-run the deploy script\n" "${FAIL}"
    exit 1
fi
printf " ${C_G}[ OK ]${C_N} 自检通过 (WARN 项不阻塞): 重启后应能进入界面并连接虚拟机\n"
printf "        Self-check passed; WARN items do not block connecting.\n"
exit 0
