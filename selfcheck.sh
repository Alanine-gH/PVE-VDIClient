#!/bin/bash
# =============================================================
# selfcheck.sh — PVE-VDIClient 部署后自检 / post-deploy self-check
# 由 deploy_kiosk.sh (双模式) 调用; deploy_kiosk_startx.sh 只是转发壳
# 用法 / usage:
#   sudo bash selfcheck.sh --mode startx|lightdm --config <ini> --user <kiosk用户>
# 退出码 / exit: 0 = 无阻塞项, 1 = 有 FAIL
# 只读: 不修改任何文件, 仅打印结论与修复建议
# =============================================================
set -uo pipefail

MODE=""; CONFIG=""; KUSER=""
while [ $# -gt 0 ]; do
    case "$1" in
        --mode)   MODE="${2:-}";   shift 2 ;;
        --config) CONFIG="${2:-}"; shift 2 ;;
        --user)   KUSER="${2:-}";  shift 2 ;;
        *) shift ;;
    esac
done
[ -n "${MODE}" ] || MODE="startx"
[ -n "${CONFIG}" ] || CONFIG="/opt/PVE-VDIClient/vdiclient.ini"
[ -n "${KUSER}" ] || KUSER="kiosk"
APP_DIR="$(dirname "${CONFIG}")"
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
    ok "磁盘余量 ${AVAIL_MB}MB (>=300MB)"
else
    bad "磁盘余量不足: ${AVAIL_MB:-未知}MB" "清理后重跑: df -h ${APP_DIR}"
fi

# ---------- 2. venv 与依赖 ----------
VENV_PY="${APP_DIR}/venv/bin/python"
if "${VENV_PY}" -c 'import proxmoxer, requests, customtkinter' 2>/dev/null; then
    ok "Python 依赖可导入 (proxmoxer/requests/customtkinter)"
else
    bad "Python 依赖缺失或导入失败" "${VENV_PY} -m pip install -r ${APP_DIR}/requirements.txt"
fi
if "${VENV_PY}" -c "import ast;ast.parse(open('${APP_DIR}/vdiclient.py',encoding='utf-8').read());ast.parse(open('${APP_DIR}/poweroff_watchdog.py',encoding='utf-8').read())" 2>/dev/null; then
    ok "vdiclient.py / poweroff_watchdog.py 语法正常"
else
    bad "源码语法或编码异常" "git -C ${APP_DIR} pull --ff-only 后重跑"
fi
if command -v remote-viewer >/dev/null 2>&1; then
    ok "remote-viewer 就绪: $(command -v remote-viewer)"
else
    bad "缺 remote-viewer, 无法打开 SPICE 会话" "apt install -y virt-viewer"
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
    ok "ini 对运行用户 ${KUSER} 可读"
else
    bad "ini 对 ${KUSER} 不可读 -> vdiclient 会报 No parsable sections" \
        "chown ${KUSER}:${KUSER} ${CONFIG} && chmod 600 ${CONFIG}"
fi
if [ -x "${VENV_PY}" ]; then
    if su -s /bin/sh -c "test -x '${VENV_PY}'" "${KUSER}" 2>/dev/null; then
        ok "venv python 对 ${KUSER} 可执行"
    else
        bad "venv python 对 ${KUSER} 不可执行" "chmod -R a+rX ${APP_DIR}/venv"
    fi
fi
if su -s /bin/sh -c "test -x '${APP_DIR}'" "${KUSER}" 2>/dev/null; then
    ok "应用目录对 ${KUSER} 可进入"
else
    bad "应用目录 ${APP_DIR} 对 ${KUSER} 不可进入" "chmod 755 ${APP_DIR}"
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
    bad "无法从 ini 解析 PVE 参数 (python3 不可用或 ini 结构异常)" \
        "先确认: python3 -V; 再重跑部署脚本"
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
    wn "未配置 Token, 每次连接需手工登录 PVE" "在 ini 填 token_name/token_value 可无人值守"
fi

# ---------- 5. SPICE 代理 ----------
PROXY_LINE=$(awk '/^\[SpiceProxyRedirect\]/{f=1;next} /^\[/{f=0} \
    f && $0 !~ /^[[:space:]]*#/ && NF {print; exit}' "${CONFIG}") || true
if [ -n "${PROXY_LINE}" ]; then
    ok "SPICE 代理改写已写入: ${PROXY_LINE}"
else
    wn "未写入 [SpiceProxyRedirect] (同网段可直连; 跨网段会连不上)" \
       "手工在 ini 增加: PVE返回的proxy地址 = ${PVE_IP}:3128"
fi

# ---------- 6. 应用目录文件属主(运行用户视角) ----------
for _f in vdiclient.py poweroff_watchdog.py disconnect_key; do
    if [ -f "${APP_DIR}/${_f}" ]; then
        if su -s /bin/sh -c "test -r '${APP_DIR}/${_f}'" "${KUSER}" 2>/dev/null; then
            ok "${_f} 对 ${KUSER} 可读"
        else
            bad "${_f} 对 ${KUSER} 不可读" "chown ${KUSER}:${KUSER} ${APP_DIR}/${_f}"
        fi
    fi
done

# ---------- 7. USB 与关机链路 ----------
if grep -q 'MODE="0666"' /etc/udev/rules.d/99-usb-redirect.rules 2>/dev/null; then
    ok "USB udev 规则已生效 (0666)"
else
    bad "USB udev 规则缺失" "重跑部署脚本"
fi
if visudo -c -q >/dev/null 2>&1; then
    if grep -q poweroff /etc/sudoers.d/vdiclient-kiosk-poweroff 2>/dev/null; then
        ok "sudoers 仅放行 poweroff"
    else
        bad "sudoers 未配置 poweroff (看门狗无法关机)" "重跑部署脚本"
    fi
else
    bad "sudoers 语法错误" "visudo -c 查看"
fi
systemctl is-active --quiet ssh 2>/dev/null \
    && ok "ssh 服务运行中 (手工排查可用)" \
    || wn "ssh 未运行 (不影响连接, 仅影响远程排查)" "systemctl enable --now ssh"

# ---------- 8. 图形启动方式(按 mode 分支) ----------
# 先确认用户存在, 否则后面拼出的路径都是错的(/xinit.log 之类)
KHOME=$(getent passwd "${KUSER}" 2>/dev/null | cut -d: -f6)
if [ -z "${KHOME}" ] || [ ! -d "${KHOME}" ]; then
    bad "用户 ${KUSER} 不存在或家目录缺失, 无法检查图形启动配置" \
        "重跑部署脚本(会自动创建该用户), 或检查 --user 参数"
    KHOME="/home/${KUSER}"
fi

if [ "${MODE}" = "lightdm" ]; then
    if grep -qs "autologin-user=${KUSER}" /etc/lightdm/lightdm.conf.d/*.conf; then
        ok "lightdm 自动登录已配置 (${KUSER})"
    else
        bad "lightdm 未配置 ${KUSER} 自动登录, 开机停在登录框" "重跑 deploy_kiosk.sh"
    fi
    if id -nG "${KUSER}" 2>/dev/null | tr ' ' '\n' | grep -qx autologin; then
        ok "用户已加入 autologin 组"
    else
        wn "用户不在 autologin 组" "usermod -aG autologin ${KUSER}"
    fi
    if [ -f /etc/X11/Xsession.d/95vdiclient-autostart ]; then
        ok "Xsession.d 自启钩子存在"
    else
        bad "缺 Xsession.d 自启钩子, 登录后不会拉起 vdiclient" "重跑 deploy_kiosk.sh"
    fi
    if systemctl is-enabled lightdm >/dev/null 2>&1; then
        ok "lightdm 已 enable"
    else
        bad "lightdm 未 enable, 开机无图形界面" "systemctl enable lightdm"
    fi
else
    if grep -qs "autologin ${KUSER}" /etc/systemd/system/getty@tty1.service.d/*.conf; then
        ok "tty1 自登录已配置 (${KUSER})"
    else
        bad "tty1 自登录未配置, 开机停在登录提示" "重跑 deploy_kiosk.sh (模式 startx)"
    fi
    KHOME=$(getent passwd "${KUSER}" 2>/dev/null | cut -d: -f6)
    if [ -n "${KHOME}" ] && grep -qE '(^|[[:space:]/])startx([[:space:]]|$)' "${KHOME}/.bash_profile" 2>/dev/null; then
        ok ".bash_profile 会在 tty1 自动 startx"
    else
        bad ".bash_profile 未包含 startx" "重跑 deploy_kiosk.sh (模式 startx)"
    fi
    if [ -n "${KHOME}" ] && [ -f "${KHOME}/.xinitrc" ] && sh -n "${KHOME}/.xinitrc" 2>/dev/null; then
        ok ".xinitrc 语法正常"
    else
        bad ".xinitrc 缺失或语法错误" "重跑 deploy_kiosk.sh (模式 startx)"
    fi
    XSESS=0
    for _xs in /usr/share/xsessions/*.desktop; do
        [ -e "${_xs}" ] && XSESS=$((XSESS+1))
    done
    if [ "${XSESS}" -gt 0 ]; then
        ok "检测到 ${XSESS} 个桌面会话"
        for _xs in /usr/share/xsessions/*.desktop; do
            [ -e "${_xs}" ] || continue
            _n=$(sed -n 's/^Name=//p' "${_xs}" | head -n1)
            _e=$(sed -n 's/^Exec=//p' "${_xs}" | head -n1 | sed 's/%[UuFfick]//g' | awk '{print $1}')
            if [ "${_e}" = "default" ] || [ "${_e}" = "none" ]; then
                _alt=$(readlink -f /etc/alternatives/x-session-manager 2>/dev/null)
                if [ -n "${_alt}" ] && [ -x "${_alt}" ]; then
                    ok "会话 ${_n:-default} 走 alternatives -> ${_alt}"
                else
                    wn "default 会话未设定 x-session-manager" ".xinitrc 会跳过并尝试其他会话"
                fi
            elif [ -n "${_e}" ] && command -v "${_e}" >/dev/null 2>&1; then
                ok "会话可用: ${_n:-?} -> ${_e}"
            else
                wn "会话 ${_n:-?} 的启动程序缺失: ${_e:-未知}" "装回桌面包或删该 .desktop(会自动跳过)"
            fi
        done
    else
        wn "未检测到桌面会话, 将降级为图标层+终端" "如需桌面: apt install -y xfce4"
    fi
    command -v xterm >/dev/null 2>&1 \
        && ok "兜底终端 xterm 就绪" \
        || bad "缺 xterm: 桌面起不来时无操作入口" "apt install -y xterm"
    if [ -n "${KHOME}" ] && grep -q 'fallback: wm + desktop icons + xterm' "${KHOME}/.xinitrc" 2>/dev/null; then
        ok ".xinitrc 含降级链 (桌面失败落到图标层+终端)"
    else
        bad ".xinitrc 缺降级链, 桌面失败会黑屏" "重跑 deploy_kiosk.sh (模式 startx)"
    fi
    if [ -f "${KHOME}/桌面/教学桌面.desktop" ] || [ -f "${KHOME}/Desktop/教学桌面.desktop" ]; then
        ok "桌面图标已部署 (教学桌面.desktop)"
    else
        bad "桌面图标缺失" "重跑 deploy_kiosk.sh (模式 startx)"
    fi
    if [ -f /usr/local/share/icons/teaching-desktop.svg ]; then
        ok "SVG 图标存在"
    else
        bad "SVG 图标缺失" "重跑 deploy_kiosk.sh (模式 startx)"
    fi
    if [ -x /usr/local/bin/vdi ]; then
        ok "vdi 命令可执行"
    else
        bad "vdi 命令缺失" "重跑 deploy_kiosk.sh (模式 startx)"
    fi
    if [ -f "${KHOME}/xinit.log" ]; then
        ok "图形会话日志已有记录: ${KHOME}/xinit.log"
    else
        wn "尚无 ${KHOME}/xinit.log (重启后由 startx 生成)" "重启后: sudo cat ${KHOME}/xinit.log"
    fi
fi

# ---------- 9. 用户与家目录属主 ----------
KHOME2=$(getent passwd "${KUSER}" 2>/dev/null | cut -d: -f6)
if [ -n "${KHOME2}" ]; then
    _own=$(stat -c '%U' "${KHOME2}" 2>/dev/null || echo "?")
    if [ "${_own}" = "${KUSER}" ]; then
        ok "家目录属主正确 (${KUSER})"
    else
        bad "家目录属主为 ${_own}, 桌面会起不来" "chown -R ${KUSER}:${KUSER} ${KHOME2}"
    fi
    if [ -d "${KHOME2}/.config" ]; then
        _cown=$(stat -c '%U' "${KHOME2}/.config" 2>/dev/null || echo "?")
        if [ "${_cown}" = "${KUSER}" ]; then
            ok ".config 属主正确"
        else
            bad ".config 属主为 ${_cown}, 桌面会话初始化会失败" "chown -R ${KUSER}:${KUSER} ${KHOME2}/.config"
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
    ok "硬件组已加入 (video/audio/render)"
else
    wn "未加入组:${_gmiss}" "usermod -aG video,audio,render ${KUSER} 后重启"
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
