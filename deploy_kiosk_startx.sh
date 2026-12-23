#!/bin/bash
# =============================================================
# deploy_kiosk_startx.sh — PVE-VDIClient one-shot deploy, STARTX variant (Debian 13; guest VM: Windows / Linux(deepin))
# 与 deploy_kiosk.sh 的区别 / Difference vs deploy_kiosk.sh:
#   不用 lightdm 登录管理器(部分瘦客户机有问题), 开机 getty 自登录 tty1 -> 自动 startx
#   -> 停在终端并提示, 手动输入 vdi 回车才连接虚拟机(可反复重连/便于排错)。
#   No display manager: getty autologin on tty1 -> startx -> a shell prompt appears;
#   type `vdi` + Enter to enter the VM (re-runnable, easy to debug).
#   两种脚本二选一部署 / deploy EITHER script, not both.
# 用法/Usage (thin client):
#   sudo apt install -y git
#   git clone https://github.com/Alanine-gH/PVE-VDIClient.git
#   cd PVE-VDIClient && sudo bash deploy_kiosk.sh
# 交互 6 项 / 6 interactive inputs, 其余全自动 / everything else automated
# 免交互 / unattended:
#   PVE_IP=... PVE_PORT=8006 PVE_USER=root TOKEN_NAME=vdi \
#   TOKEN_VALUE=xxx AUTO_VMID=100 sudo bash deploy_kiosk.sh
# 幂等 / idempotent, 可重复运行 / safe to re-run
# =============================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
UDEV_RULE="/etc/udev/rules.d/99-usb-redirect.rules"

# ---------- 输出助手 / bilingual output helpers ----------
C_G="\033[32m"; C_Y="\033[33m"; C_R="\033[31m"; C_B="\033[36m"; C_N="\033[0m"
# 注意: 必须用 if 而非 [ ] && , 否则单参数调用返回1, 在 set -e 下会杀死脚本
say()  { echo -e "${C_B}[INFO]${C_N} $1"; if [ -n "${2:-}" ]; then echo -e "       $2"; fi; }
ok()   { echo -e "${C_G}[ OK ]${C_N} $1"; if [ -n "${2:-}" ]; then echo -e "       $2"; fi; }
warn() { echo -e "${C_Y}[WARN]${C_N} $1"; if [ -n "${2:-}" ]; then echo -e "       $2"; fi; }
die()  { echo -e "${C_R}[FAIL]${C_N} $1" >&2; if [ -n "${2:-}" ]; then echo -e "       $2" >&2; fi; exit 1; }

# ---------- 0. root 检查 / root check ----------
[ "$(id -u)" -eq 0 ] || die "请提权运行: sudo bash $0" \
    "Run as root: sudo bash $0"

# ---------- 1. 定位/获取项目 / locate or clone repo ----------
if [ -f "${SCRIPT_DIR}/vdiclient.py" ]; then
    APP_DIR="${SCRIPT_DIR}"
    say "检测到脚本位于仓库内, 使用当前目录: ${APP_DIR}" \
        "Script runs inside the repo, using: ${APP_DIR}"
else
    APP_DIR="/opt/PVE-VDIClient"
    if [ -d "${APP_DIR}/.git" ]; then
        say "更新已有仓库 ${APP_DIR} ..." "Updating existing repo ${APP_DIR} ..."
        git -C "${APP_DIR}" pull --ff-only || warn "git pull 失败, 沿用现有代码" \
            "git pull failed, keeping current code"
    else
        say "克隆仓库到 ${APP_DIR} ..." "Cloning repo to ${APP_DIR} ..."
        rm -rf "${APP_DIR}"
        git clone https://github.com/Alanine-gH/PVE-VDIClient.git "${APP_DIR}" \
            || git clone https://gitee.com/AlanineKong/pve-vdiclient.git "${APP_DIR}" \
            || die "克隆失败, 请检查网络" "Clone failed, check network"
    fi
fi

# ---------- 2. 输入(已有配置自动读取 / re-run reads existing ini) ----------
ask() { # ask 变量 提示(双语) 默认 是否必填
    local __var="$1" __msg="$2" __def="${3:-}" __req="${4:-y}" __in=""
    if [ -n "${!__var:-}" ]; then
        eval "__val=\"\${${__var}}\""
        ok "${__msg} = ${__val}" "(from env)"
        return 0
    fi
    while :; do
        if [ -n "$__def" ]; then
            read -r -p "$(echo -e "${C_B}?${C_N} ${__msg} [${__def}]: ")" __in
            __in="${__in:-$__def}"
        else
            read -r -p "$(echo -e "${C_B}?${C_N} ${__msg}: ")" __in
        fi
        if [ -z "$__in" ] && [ "$__req" = "y" ]; then warn "该项必填" "required"; continue; fi
        printf -v "$__var" '%s' "$__in"
        break
    done
}

CONFIG_FILE="${APP_DIR}/vdiclient.ini"
CONFIG_EXISTS=""
if [ -f "${CONFIG_FILE}" ] && [ -z "${PVE_IP:-}" ]; then
    say "检测到已有配置, 自动读取连接参数..." \
        "Existing config found, reading connection params..."
    mapfile -t _INI < <(python3 - "${CONFIG_FILE}" <<'PYEOF'
import sys, json, configparser
cp = configparser.ConfigParser(delimiters='=')
cp.read(sys.argv[1])
h = cp["Hosts.PVE"]
ip, port = next(iter(json.loads(h["hostpool"]).items()))
vals = [ip, str(port), h.get("auth_backend", "pam"), h.get("user", ""),
        h.get("token_name", "") or "", h.get("token_value", "") or "",
        str(h.get("auto_vmid", ""))]
print("\n".join(vals))
PYEOF
)
    if [ ${#_INI[@]} -ge 7 ] && [ -n "${_INI[0]}" ]; then
        PVE_IP="${_INI[0]}"; PVE_PORT="${_INI[1]}"; PVE_BACKEND="${_INI[2]}"; PVE_USER="${_INI[3]}"
        TOKEN_NAME="${_INI[4]}"; TOKEN_VALUE="${_INI[5]}"; AUTO_VMID="${_INI[6]}"
        ok "读取成功: ${PVE_IP}:${PVE_PORT} backend=${PVE_BACKEND} user=${PVE_USER} token=$([[ -n ${TOKEN_NAME} ]] && echo 已配置/configured || echo 未配置/missing) vmid=${AUTO_VMID}" \
           "Loaded from ini"
        CONFIG_EXISTS=1
    else
        warn "配置读取失败, 转为交互输入" "Config unreadable, falling back to prompts"
    fi
fi
if [ ! "${CONFIG_EXISTS}" ]; then
    echo "=============================================="
    echo "  请输入 PVE 连接信息 / Enter PVE connection info (回车=default)"
    echo "=============================================="
    ask PVE_IP      "PVE 节点 IP或域名 | PVE node IP/hostname"  ""     "y"
    ask PVE_PORT    "PVE 端口 | PVE port"                      "8006" "y"
    ask PVE_BACKEND "认证后端 pam|pve | auth backend"          "pam"  "y"
    ask PVE_USER    "用户名(只填用户名!) | username only"      "root" "y"
    ask TOKEN_NAME  "API Token 名称 | API token name"          ""     "n"
    ask TOKEN_VALUE "API Token 密钥 | API token value"         ""     "n"
    ask AUTO_VMID   "开机自动连接的 VMID | auto-connect VMID"  ""     "y"
    echo ""
fi
[[ "$PVE_PORT" =~ ^[0-9]+$ ]]  || die "端口必须是数字: $PVE_PORT" "Port must be numeric: $PVE_PORT"
[[ "$AUTO_VMID" =~ ^[0-9]+$ ]] || die "VMID 必须是数字: $AUTO_VMID" "VMID must be numeric: $AUTO_VMID"
if [ -z "${TOKEN_NAME:-}" ] || [ -z "${TOKEN_VALUE:-}" ]; then
    warn "未填 Token: 无法无人值守自动登录" \
         "No token: unattended auto-login will not work"
fi

# ---------- 3. 系统依赖 / system deps ----------
say "安装系统依赖..." "Installing system dependencies..."
export DEBIAN_FRONTEND=noninteractive
apt update -qq
apt install -y -qq git python3 python3-venv python3-pip python3-tk \
    virt-viewer xserver-xorg x11-xserver-utils xinit xterm \
    pcmanfm librsvg2-common dbus-x11 \
    curl openssh-server \
    || die "apt 安装失败" "apt install failed"
ok "系统依赖完成" "System dependencies done"

# X 运行时目录权限(异常时 GUI 客户端连不上 X, 表现就是黑屏+鼠标)
if [ -d /tmp/.X11-unix ]; then
    chmod 1777 /tmp/.X11-unix 2>/dev/null || true
    chown root:root /tmp/.X11-unix 2>/dev/null || true
fi
rm -f /tmp/.X0-lock 2>/dev/null || true

# ---------- 3.5 PVE 连通性预检 / preflight (fail fast) ----------
# 网络不通时后续所有 API 调用都会超时, 这里提前判定并给出排查方向
say "预检 PVE 连通性 ${PVE_IP}:${PVE_PORT} ..." \
    "Preflight PVE connectivity ${PVE_IP}:${PVE_PORT} ..."
if [ "${SKIP_NET_CHECK:-0}" = "1" ]; then
    warn "SKIP_NET_CHECK=1: 跳过连通性预检 (网络稍后再排)" \
         "SKIP_NET_CHECK=1: connectivity preflight skipped"
    NET_RES="SKIP|skipped"
else
NET_RES=$(python3 - "${PVE_IP}" "${PVE_PORT}" <<'PYEOF'
import socket, ssl, sys
ip, port = sys.argv[1], int(sys.argv[2])
try:
    s = socket.create_connection((ip, port), timeout=6)
except socket.timeout:
    print("TIMEOUT|connect timed out (6s)"); raise SystemExit
except OSError as e:
    print(f"REFUSED|{e.strerror or e}"); raise SystemExit
ctx = ssl.create_default_context()
ctx.check_hostname = False
ctx.verify_mode = ssl.CERT_NONE
try:
    t = ctx.wrap_socket(s, server_hostname=ip)
    t.close()
    print("OK|tcp+tls")
except Exception as e:
    try: s.close()
    except Exception: pass
    print(f"TLS|{type(e).__name__}: {e}")
PYEOF
) || NET_RES=""
fi
case "${NET_RES%%|*}" in
    SKIP)
        : ;;
    OK)
        ok "PVE 连通性正常 (TCP + TLS 握手)" "PVE reachable (TCP + TLS handshake)" ;;
    TIMEOUT|REFUSED)
        die "连不上 PVE ${PVE_IP}:${PVE_PORT} [${NET_RES%%|*}]" \
            "排查: 1) ping ${PVE_IP}  2) ip a 看是否同网段  3) PVE 防火墙放行 8006  4) IP/端口是否填错  5) curl -k https://${PVE_IP}:${PVE_PORT}" ;;
    TLS)
        die "TCP 通但 TLS 握手失败: ${NET_RES#*|}" \
            "依次排查: 1) 重试一次(偶发)  2) systemctl status pveproxy (PVE 上)  3) MTU 过大(PPPoE/VPN 常见, 试 ip link set dev <网卡> mtu 1400)  4) 中间设备拦截 443/8006" ;;
    *)
        die "无法预检 PVE 连通性 (python3 不可用?)" \
            "手动测试: curl -k https://${PVE_IP}:${PVE_PORT}" ;;
esac

# ---------- 4. venv + 多 pip 源 / venv + mirror fallback ----------
VENV_PY="${APP_DIR}/venv/bin/python"
say "创建/复用虚拟环境 ..." "Creating/reusing venv ..."
[ -x "${VENV_PY}" ] || python3 -m venv "${APP_DIR}/venv"
"${VENV_PY}" -m pip install --upgrade pip -q || true
say "安装 Python 依赖 (国内源自动切换)..." \
    "Installing Python deps (auto mirror fallback)..."
MIRRORS=(
    "https://pypi.tuna.tsinghua.edu.cn/simple"
    "https://mirrors.aliyun.com/pypi/simple/"
    "https://pypi.mirrors.ustc.edu.cn/simple/"
    "https://mirrors.cloud.tencent.com/pypi/simple"
    "https://repo.huaweicloud.com/repository/pypi/simple"
    "https://mirrors.pku.edu.cn/pypi/web/simple"
    "https://pypi.org/simple"
)
PIP_OK=""
for M in "${MIRRORS[@]}"; do
    say "  尝试源/trying: ${M}"
    if "${VENV_PY}" -m pip install -r "${APP_DIR}/requirements.txt" \
         -i "${M}" --timeout 15 --retries 2 -q; then PIP_OK="${M}"; break; fi
    warn "  该源失败" "mirror failed, next"
done
[ -n "${PIP_OK}" ] || die "所有 pip 源均失败" "All pip mirrors failed"
ok "依赖安装成功 (源/source: ${PIP_OK})"

# ---------- 5. 生成 vdiclient.ini (原生格式 / native ini format) ----------
# 校验现有 ini / validate existing ini
INI_VALID=0
if [ -f "${CONFIG_FILE}" ]; then
    python3 - "${CONFIG_FILE}" <<'PYEOF' && INI_VALID=1
import sys, configparser
cp = configparser.ConfigParser(delimiters='=')
cp.read(sys.argv[1])
sys.exit(0 if cp.sections() else 1)
PYEOF
    if [ "${INI_VALID}" != "1" ]; then
        warn "现有 ini 无可解析内容(空/损坏), 备份为 .broken 并重新生成" \
             "Existing ini empty/corrupt, backed up as .broken, regenerating"
        cp -p "${CONFIG_FILE}" "${CONFIG_FILE}.broken.$(date +%s)"
        rm -f "${CONFIG_FILE}"
    fi
fi
# 已有有效配置时: 询问是否覆盖重新生成(用已读取的参数重建规范 ini)
# offer to regenerate a valid ini from the already-loaded values
REGEN_INI="${REGEN_INI:-0}"
if [ "${INI_VALID}" = "1" ] && [ -f "${CONFIG_FILE}" ]; then
    INI_COMPLETE=0
    python3 - "${CONFIG_FILE}" <<'PYEOF' && INI_COMPLETE=1
import sys, json, configparser
cp = configparser.ConfigParser(delimiters='=')
cp.read(sys.argv[1])
good = 'General' in cp and 'Hosts.PVE' in cp
if good:
    h = cp['Hosts.PVE']
    try:
        json.loads(h['hostpool'])
    except Exception:
        good = False
    for k in ('auth_backend', 'user', 'token_name', 'token_value', 'auto_vmid'):
        if not str(h.get(k, '')).strip():
            good = False
sys.exit(0 if good else 1)
PYEOF
    if [ "${INI_COMPLETE}" = "1" ]; then
        ok "已有配置文件且信息齐全" "Existing config is complete"
    else
        warn "已有配置文件但信息不完整(缺 hostpool/user/token/auto_vmid 等)" \
             "Existing config is incomplete (hostpool/user/token/auto_vmid missing)"
    fi
    if [ "${REGEN_INI}" = "1" ]; then
        say "REGEN_INI=1, 覆盖重新生成" "REGEN_INI=1, will regenerate"
    elif [ -t 0 ]; then
        read -r -p "$(echo -e "${C_B}?${C_N} 保留现有配置还是覆盖重新生成? K=保留 / R=重新生成 [K]: ")" _rg
        case "${_rg}" in [Rr]*) REGEN_INI=1 ;; *) REGEN_INI=0 ;; esac
    else
        warn "非交互运行, 默认保留现有配置(如需重建: REGEN_INI=1)" \
             "Non-interactive, keeping the existing config (set REGEN_INI=1 to rebuild)"
    fi
    if [ "${REGEN_INI}" = "1" ]; then
        cp -p "${CONFIG_FILE}" "${CONFIG_FILE}.bak.$(date +%s)"
        rm -f "${CONFIG_FILE}"
        ok "旧配置已备份为 .bak.<时间戳>, 准备重新生成" \
           "Old config backed up as .bak.<ts>, regenerating"
    fi
fi
if [ -f "${CONFIG_FILE}" ]; then
    warn "ini 已存在, 跳过生成(不覆盖)" \
         "ini exists, generation skipped (no overwrite)"
else
    say "生成配置文件 ${CONFIG_FILE} ..." "Generating ${CONFIG_FILE} ..."
    cat > "${CONFIG_FILE}" <<EOF
[General]
# 窗口标题 | window title
title = VDI Client
# 主题 | theme: system / light / dark
theme = dark
icon = vdiicon.ico
logo = vdiclient.png
# Kiosk 模式(瘦客户机建议 True) | kiosk mode
kiosk = True
# 全屏 | fullscreen
fullscreen = True
# remote-viewer Kiosk 启动(True=隐藏顶部菜单, 调试可改 False) | viewer kiosk
viewer_kiosk = False
# 连接前显示 SPICE ini(排查用) | show vv file before connect
inidebug = False
# 客户机类型 | guest types: both / lxc / qemu
guest_type = both
page_size = 10
#timeout = 15

[Hosts.PVE]
# PVE 节点列表 JSON | node list JSON, keep indentation
hostpool = {
               "${PVE_IP}" : ${PVE_PORT}
           }
# 认证后端 | auth backend: pam / pve
auth_backend = ${PVE_BACKEND}
auth_totp = false
# 自签名证书环境必须 false | keep false for self-signed certs
tls_verify = false
# 用户名只填用户名部分(自动拼接 realm) | username only, realm appended
user = ${PVE_USER}
token_name = ${TOKEN_NAME}
token_value = ${TOKEN_VALUE}
# 开机自动连接的虚拟机 | auto-connect VM id
auto_vmid = ${AUTO_VMID}

# SPICE 代理改写(脚本自动探测写入) | auto-written by this script
#[SpiceProxyRedirect]
#pve1.example.com:3128 = ${PVE_IP}:3128

# USB 重定向(自动共享, 插入即用) | usb redirect + autoshare
[AdditionalParameters]
enable-usbredir = true
enable-usb-autoshare = true

# 每次连接前自动重推断开文件到 VM(自还原客户机必需) | re-push per connect
[AgentPush]
agent_push_key = ${APP_DIR}/disconnect_key
agent_push_file_win = ${APP_DIR}/disconnect.bat
agent_push_file_linux = ${APP_DIR}/disconnect.sh
EOF
    ok "配置文件已生成" "Config generated"
    # 生成后立即校验, 防止磁盘满等写入失败留下空 ini / validate right after write
    python3 - "${CONFIG_FILE}" <<'PYEOF' || die "ini 生成后校验失败(疑似磁盘满), 先执行 df -h 排查" \
        "Generated ini failed validation (disk full?), run df -h first"
import sys, configparser
cp = configparser.ConfigParser(delimiters='=')
cp.read(sys.argv[1])
sys.exit(0 if cp.sections() else 1)
PYEOF
fi
chmod 600 "${CONFIG_FILE}"
ok "配置文件权限已收紧 (600)" "Config permissions tightened (600)"

# 追加/确保 [AgentPush] 段(兼容旧 ini, 不覆盖原文件) | ensure AgentPush section for legacy ini
if ! grep -q '^\[AgentPush\]' "${CONFIG_FILE}" 2>/dev/null; then
    cat >> "${CONFIG_FILE}" <<EOF

[AgentPush]
agent_push_key = ${APP_DIR}/disconnect_key
agent_push_file_win = ${APP_DIR}/disconnect.bat
agent_push_file_linux = ${APP_DIR}/disconnect.sh
EOF
    ok "已追加 AgentPush 配置段" "AgentPush section appended"
fi

# ---------- 5.5 自动探测 SPICE Proxy / auto spice proxy rewrite ----------
if [ -n "${TOKEN_NAME:-}" ] && [ -n "${TOKEN_VALUE:-}" ]; then
    say "自动探测 SPICE Proxy (调 PVE API)..." \
        "Probing SPICE proxy via PVE API..."
    PROBE_INFO=$(python3 - "${PVE_IP}" "${PVE_PORT}" "${PVE_USER}" "${PVE_BACKEND}" \
        "${TOKEN_NAME}" "${TOKEN_VALUE}" "${AUTO_VMID}" <<'PYEOF' 2>/dev/null
import sys, json, ssl, socket, urllib.request, urllib.error
ip, port, user, backend, tname, tval, vmid = sys.argv[1:8]
ctx = ssl.create_default_context()
ctx.check_hostname = False
ctx.verify_mode = ssl.CERT_NONE
auth = f"PVEAPIToken={user}@{backend}!{tname}={tval}"

def req(path, post=False):
    r = urllib.request.Request(f"https://{ip}:{port}{path}", headers={"Authorization": auth})
    if post:
        r.method = "POST"
    try:
        return json.load(urllib.request.urlopen(r, context=ctx, timeout=15))["data"]
    except urllib.error.HTTPError as e:
        if e.code == 401:
            print("ERR|HTTP 401 认证失败: token 名/值 或 user@backend 不匹配"); raise SystemExit
        if e.code == 403:
            print("ERR|HTTP 403 权限不足: Token 特权分离未取消, 或未授权 VM.Audit/VM.Console"); raise SystemExit
        print(f"ERR|PVE API 错误 {e.code}: {e.reason}"); raise SystemExit

# 关键: 捕获 URLError/超时, 不把 traceback 甩到屏幕上(截图里的噪音来源)
try:
    node = req("/api2/json/nodes")[0]["node"]
    d = req(f"/api2/json/nodes/{node}/qemu/{vmid}/spiceproxy", post=True)
except urllib.error.URLError as e:
    reason = getattr(e, "reason", e)
    if isinstance(reason, socket.timeout) or "timed out" in str(reason).lower():
        print(f"ERR|连接 {ip}:{port} 超时 — 检查网段/防火墙/MTU(可试把网卡 MTU 降到 1400)")
    else:
        print(f"ERR|{reason}")
    raise SystemExit
except Exception as e:
    print(f"ERR|{type(e).__name__}: {e}"); raise SystemExit

proxy = d.get("proxy", "").replace("http://", "")
print(f"{node}|{proxy}|{d.get('host','')}|{d.get('port','')}|{d.get('tls-port','')}")
PYEOF
    ) || PROBE_INFO=""
    if [ -z "${PROBE_INFO}" ]; then
        warn "PVE API 探测失败, 跳过自动改写" \
             "PVE API probe failed, auto rewrite skipped"
    elif [ "${PROBE_INFO%%|*}" = "ERR" ]; then
        warn "SPICE Proxy 未写入: ${PROBE_INFO#*|}" \
             "SPICE proxy not written; fix the above and re-run (connection may fail across subnets)"
    else
        IFS='|' read -r NODE SPICE_PROXY VV_HOST VV_PORT VV_TLSPORT <<< "${PROBE_INFO}"
        say "节点/node=${NODE} host=${VV_HOST} port=${VV_PORT} tls-port=${VV_TLSPORT} proxy=${SPICE_PROXY}"
        if [ -z "${SPICE_PROXY}" ]; then
            warn "PVE 未返回 proxy 字段, 跳过改写" "no proxy field returned, rewrite skipped"
        else
            python3 - "${CONFIG_FILE}" "${SPICE_PROXY}" "${PVE_IP}" <<'PYEOF'
import sys, os, shutil
path, proxy, ip = sys.argv[1], sys.argv[2], sys.argv[3]
rule = f"{proxy} = {ip}:3128"
lines = open(path).read().splitlines()
out, in_sec, replaced = [], False, False
for l in lines:
    s = l.strip()
    if s.startswith('['):
        if in_sec and not replaced:
            out.append(rule); replaced = True
        in_sec = s == '[SpiceProxyRedirect]'
        out.append(l)
        continue
    if in_sec and s and not s.startswith('#'):
        continue
    out.append(l)
if in_sec and not replaced:
    out.append(rule); replaced = True
if not replaced:
    out += ['', '[SpiceProxyRedirect]', rule]
shutil.copy2(path, path + '.bak')
tmp = path + '.tmp'
with open(tmp, 'w') as f:
    f.write('\n'.join(out) + '\n')
os.replace(tmp, path)
print('  自动写入/added: [SpiceProxyRedirect]', rule)
PYEOF
            ok "SPICE Proxy 已自动改写: ${SPICE_PROXY} -> ${PVE_IP}:3128" \
               "SPICE proxy rewritten automatically"
        fi
    fi
else
    warn "未配置 Token, 跳过 Proxy 探测" "No token, proxy probe skipped"
fi

# ---------- 6. USB udev 规则 / USB udev rule ----------
say "配置 USB 设备访问权限..." "Configuring USB device permissions..."
cat > "${UDEV_RULE}" <<'EOF'
# PVE-VDIClient USB redirection | USB 重定向
SUBSYSTEM=="usb", MODE="0666"
SUBSYSTEM=="usb_device", MODE="0666"
EOF
udevadm control --reload-rules
udevadm trigger || true
ok "udev 规则已写入 ${UDEV_RULE}" "udev rule written"
warn "MODE=0666 允许所有用户访问 USB 设备(瘦客户机可接受)" \
     "MODE=0666 grants all users USB access (acceptable on kiosk)"

# ---------- 7. 开机自启 / boot autostart ----------
say "配置开机自启..." "Configuring boot autostart..."
if [ -n "${KIOSK_USER:-}" ]; then
    ok "Kiosk 用户 = ${KIOSK_USER}" "(from env)"
else
    ask KIOSK_USER "运行 Kiosk 的普通用户名(回车=自动创建 kiosk) | kiosk username (Enter=auto-create)" "" "n"
fi
if [ -z "${KIOSK_USER:-}" ] || [ "${KIOSK_USER}" = "root" ]; then
    KIOSK_USER="kiosk"
    warn "root 不能自动登录, 已改用 kiosk" "root cannot autologin, using kiosk"
fi
if ! id "${KIOSK_USER}" &>/dev/null; then
    say "创建用户 ${KIOSK_USER} ..." "Creating user ${KIOSK_USER} ..."
    useradd -m -s /bin/bash "${KIOSK_USER}"
fi
KIOSK_HOME="$(getent passwd "${KIOSK_USER}" | cut -d: -f6)"
[ -n "${KIOSK_HOME}" ] && [ -d "${KIOSK_HOME}" ] || die "用户创建失败" "user create failed"

# ini 属主必须是运行 vdiclient 的用户: 只 chmod 600 而属主为 root 时, kiosk 读不到文件,
# configparser 静默跳过 -> vdiclient 弹 "No parsable sections"(实测踩过)
chmod 755 "${APP_DIR}" 2>/dev/null || true   # 目录不可进入 kiosk 也读不到里面的文件
if [ -f "${CONFIG_FILE}" ]; then
    chown "${KIOSK_USER}:${KIOSK_USER}" "${CONFIG_FILE}" 2>/dev/null || true
    chmod 600 "${CONFIG_FILE}" 2>/dev/null || true
fi
# 运行所需文件对 kiosk 可读(私钥必须 600, ssh 才接受; 其余 640)
if [ -f "${APP_DIR}/disconnect_key" ]; then
    chown "${KIOSK_USER}:${KIOSK_USER}" "${APP_DIR}/disconnect_key" 2>/dev/null || true
    chmod 600 "${APP_DIR}/disconnect_key" 2>/dev/null || true
fi
for _f in "${APP_DIR}/disconnect_key.pub" "${APP_DIR}/poweroff_watchdog.py" \
          "${APP_DIR}/vdiclient.py" "${APP_DIR}/vdiclient.ini.template"; do
    if [ -f "${_f}" ]; then
        chown "${KIOSK_USER}:${KIOSK_USER}" "${_f}" 2>/dev/null || true
        chmod 640 "${_f}" 2>/dev/null || true
    fi
done

# 硬件组: 桌面环境(DDE/xfce/浏览视频等)需要这些组才能渲染与访问设备
for _g in video audio render input netdev; do
    if getent group "${_g}" >/dev/null 2>&1; then
        usermod -aG "${_g}" "${KIOSK_USER}" 2>/dev/null || true
    fi
done
# 家目录与 .config 属主: root 拥有的 .config 会让桌面会话初始化失败(黑屏的常见原因)
chown "${KIOSK_USER}:${KIOSK_USER}" "${KIOSK_HOME}" 2>/dev/null || true
install -d -o "${KIOSK_USER}" -g "${KIOSK_USER}" "${KIOSK_HOME}/.config" 2>/dev/null \
    || install -d "${KIOSK_HOME}/.config"
chown -R "${KIOSK_USER}:${KIOSK_USER}" "${KIOSK_HOME}/.config" 2>/dev/null || true

# STARTX 变体: 不用 lightdm(部分瘦客户机有问题), getty 在 tty1 自动登录 -> startx
# -> 停在终端, 手动输入 vdi 才连虚拟机 / stops at a shell; type `vdi` to enter the VM
say "清理旧 lightdm 自启(如有)..." "Removing previous lightdm autostart (if any)..."
systemctl disable lightdm 2>/dev/null || true
systemctl set-default multi-user.target 2>/dev/null || true
rm -f /etc/lightdm/lightdm.conf.d/50-autologin.conf 2>/dev/null || true
rm -f /etc/X11/Xsession.d/95vdiclient-autostart 2>/dev/null || true
rm -f "${KIOSK_HOME}/.config/autostart/vdiclient-kiosk.desktop" 2>/dev/null || true

# 1) getty@tty1 自登录(跳过输密码) / getty autologin on tty1, no password prompt
install -d /etc/systemd/system/getty@tty1.service.d
cat > /etc/systemd/system/getty@tty1.service.d/autologin.conf <<EOF
[Service]
ExecStart=
ExecStart=-/sbin/agetty --autologin ${KIOSK_USER} --noclear %I \$TERM
EOF
systemctl daemon-reload
systemctl enable getty@tty1 2>/dev/null || true

# 2) tty1 登录后自动 startx / start X automatically after tty1 login
cat > "${KIOSK_HOME}/.bash_profile" <<EOF
# PVE-VDIClient kiosk (deploy_kiosk_startx.sh)
# 仅 tty1 且无 DISPLAY 时进 X; startx 退出后 sleep 3 再交给 getty 重新拉起,
# 避免 startx 立即失败导致疯狂闪屏(不用 exec, 让控制权回到外壳)
if [ -z "\$DISPLAY" ] && [ "\$(tty 2>/dev/null)" = "/dev/tty1" ] \\
   && command -v startx >/dev/null 2>&1; then
    # 清理上次异常退出残留的 X 锁, 否则报 "Server is already active for display 0"
    [ -w /tmp ] && rm -f /tmp/.X0-lock 2>/dev/null
    [ -f "\$HOME/.Xauthority" ] && chmod 600 "\$HOME/.Xauthority" 2>/dev/null
    startx
    sleep 3
fi
EOF
chown "${KIOSK_USER}:${KIOSK_USER}" "${KIOSK_HOME}/.bash_profile"

# 3) 终端欢迎提示 + 输入 vdi 连接 / shell banner, type vdi to connect
cat > "${KIOSK_HOME}/.vdi-shellrc" <<'SHELLRC'
# PVE-VDIClient kiosk shell (deploy_kiosk_startx.sh)
export PS1='\n[\u@\h] 输入 vdi 连接虚拟机 / type vdi to enter the VM\n\$ '
echo ""
echo "=================================================="
echo "  PVE VDI 瘦客户机 / Thin Client"
echo "  点击桌面图标 [教学桌面] -> 进入虚拟机"
echo "  Click the desktop icon [Teaching Desktop] -> enter the VM"
echo "  或在本终端输入 vdi 回车 / or type vdi + Enter here"
echo "=================================================="
echo ""
SHELLRC
chown "${KIOSK_USER}:${KIOSK_USER}" "${KIOSK_HOME}/.vdi-shellrc"

# 4) vdi 命令: 拉起看门狗 + vdiclient, 退出后回到终端 / vdi wrapper command
cat > /usr/local/bin/vdi <<EOF
#!/bin/bash
# PVE-VDIClient: enter the VM (watchdog runs only while the session is active)
VENV_PY="${VENV_PY}"
APP_DIR="${APP_DIR}"
CFG="${CONFIG_FILE}"
[ -x "\$VENV_PY" ] || { echo "venv 缺失/venv missing: \$VENV_PY" >&2; exit 1; }
WD_PID=""
if ! pgrep -f 'poweroff_watchdog\\.py' >/dev/null 2>&1; then
    "\$VENV_PY" "\$APP_DIR/poweroff_watchdog.py" --config_location "\$CFG" \\
        >> "\$HOME/watchdog.log" 2>&1 &
    WD_PID=\$!
fi
"\$VENV_PY" "\$APP_DIR/vdiclient.py" --config_location "\$CFG"
RC=\$?
# vdiclient 退出后停掉看门狗, 避免"viewer 退出即关机"误触发
[ -n "\$WD_PID" ] && kill "\$WD_PID" 2>/dev/null
echo ""
echo "会话已结束/session ended (exit \$RC). 再次输入 vdi 重连 / type vdi again to retry."
exit \$RC
EOF
chmod 755 /usr/local/bin/vdi

# 4.5) 桌面图标: SVG 图标 + 教学桌面.desktop（点击即连虚拟机）
#     Debian 桌面点击要素: LF 行尾、.desktop 可执行、属主为桌面用户、gio 信任标记
#     桌面目录随 locale 不同(~/桌面 或 ~/Desktop), 逐个探测
ICON_DIR="/usr/local/share/icons"
ICON_FILE="${ICON_DIR}/teaching-desktop.svg"
install -d "${ICON_DIR}"
DESKTOP_DIR=""
for d in "${KIOSK_HOME}/桌面" "${KIOSK_HOME}/Desktop" "${KIOSK_HOME}/desktop"; do
    if [ -d "$d" ]; then DESKTOP_DIR="$d"; break; fi
done
if [ -z "${DESKTOP_DIR}" ]; then
    # 无既有桌面目录: 优先中文名(与 DDE 一致), 并写 user-dirs 让桌面壳认它
    DESKTOP_DIR="${KIOSK_HOME}/桌面"
    install -d "${DESKTOP_DIR}"
    install -d "${KIOSK_HOME}/.config"
    if ! grep -q '^XDG_DESKTOP_DIR=' "${KIOSK_HOME}/.config/user-dirs.dirs" 2>/dev/null; then
        echo 'XDG_DESKTOP_DIR="$HOME/桌面"' >> "${KIOSK_HOME}/.config/user-dirs.dirs"
        chown "${KIOSK_USER}:${KIOSK_USER}" "${KIOSK_HOME}/.config/user-dirs.dirs" 2>/dev/null || true
    fi
fi
DESK_FILE="${DESKTOP_DIR}/教学桌面.desktop"
say "桌面目录/desktop dir: ${DESKTOP_DIR}" "Desktop icon target directory"

# 纯矢量图标(莫兰迪低饱和): 显示器 + 板书行 + 播放三角
cat > "${ICON_FILE}" <<'SVGEOF'
<svg xmlns="http://www.w3.org/2000/svg" width="128" height="128" viewBox="0 0 128 128">
  <defs>
    <linearGradient id="bg" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="#5B6C6A"/>
      <stop offset="1" stop-color="#3A4746"/>
    </linearGradient>
  </defs>
  <rect x="3" y="3" width="122" height="122" rx="26" fill="url(#bg)"/>
  <rect x="17" y="25" width="94" height="61" rx="9" fill="#EDEAE3"/>
  <rect x="17.5" y="25.5" width="93" height="60" rx="8.5" fill="none" stroke="#C3CCC7" stroke-width="1.5"/>
  <rect x="28" y="37" width="50" height="5" rx="2.5" fill="#8E9C97"/>
  <rect x="28" y="49" width="64" height="5" rx="2.5" fill="#AEB9B4"/>
  <rect x="28" y="61" width="38" height="5" rx="2.5" fill="#AEB9B4"/>
  <path d="M76 48 L94 58 L76 68 Z" fill="#7FA88F"/>
  <rect x="56" y="86" width="16" height="9" fill="#C3CCC7"/>
  <rect x="40" y="95" width="48" height="8" rx="4" fill="#8E9C97"/>
</svg>
SVGEOF

cat > "${DESK_FILE}" <<EOF
[Desktop Entry]
Type=Application
Version=1.0
Name=教学桌面
Name[en]=Teaching Desktop
Comment=点击连接 PVE 虚拟机 / Click to connect to the PVE VM
Comment[en]=Click to connect to the PVE virtual machine
Exec=/usr/local/bin/vdi
Icon=${ICON_FILE}
Terminal=false
StartupNotify=true
Categories=Education;Network;
EOF

# Debian/GTK 桌面: 必须可执行 + 标记为可信, 否则双击只弹"不受信任的启动器"
sed -i 's/\r$//' "${DESK_FILE}" 2>/dev/null || true   # 防 CRLF: XDG 解析不了 \r
chmod 755 "${DESK_FILE}"
chown "${KIOSK_USER}:${KIOSK_USER}" "${DESK_FILE}" 2>/dev/null || true
chown -R "${KIOSK_USER}:${KIOSK_USER}" "${DESKTOP_DIR}" 2>/dev/null || true
if command -v gio >/dev/null 2>&1; then
    su - "${KIOSK_USER}" -c "gio set '${DESK_FILE}' metadata::trusted true" 2>/dev/null \
        || gio set "${DESK_FILE}" metadata::trusted true 2>/dev/null \
        || say "GNOME 系桌面首次双击若提示不受信任: 右键 -> 允许启动(仅一次)" \
               "GNOME desktops may ask to trust the launcher once (right-click -> Allow Launching)"
fi
# 双目录投放: 不同桌面壳读的目录不一样(中文 ~/桌面 vs ~/Desktop), 都放一份确保能看见
for _dd in "${KIOSK_HOME}/桌面" "${KIOSK_HOME}/Desktop"; do
    [ "${_dd}" = "${DESKTOP_DIR}" ] && continue
    install -d "${_dd}"
    cp -f "${DESK_FILE}" "${_dd}/教学桌面.desktop" 2>/dev/null || true
    sed -i 's/\r$//' "${_dd}/教学桌面.desktop" 2>/dev/null || true
    chmod 755 "${_dd}/教学桌面.desktop" 2>/dev/null || true
    chown "${KIOSK_USER}:${KIOSK_USER}" "${_dd}/教学桌面.desktop" 2>/dev/null || true
    chown "${KIOSK_USER}:${KIOSK_USER}" "${_dd}" 2>/dev/null || true
done
ok "桌面图标已生成: ${DESK_FILE} (+另一桌面目录副本)" \
   "Desktop launcher created (plus a copy in the alternate desktop dir)"

# 5) .xinitrc: 逐级尝试桌面, 全失败则降级为图标层+终端 —— 绝不留在黑屏+鼠标
#    踩过的坑:
#      a) exec /etc/X11/Xsession 会替换进程, Xsession 失败后进程即结束, 降级逻辑永远不执行
#      b) 从未装过显示管理器的机器上 /etc/X11/Xsession 找不到 session-manager, 直接退出
#      c) .Xauthority 权限错、/tmp/.X0-lock 残留都会让客户端连不上 X(看起来就是黑屏+鼠标)
cat > "${KIOSK_HOME}/.xinitrc" <<'XINITEOF'
#!/bin/sh
# PVE-VDIClient STARTX kiosk (deploy_kiosk_startx.sh)
# 所有启动动作写入 ~/xinit.log, 黑屏时先看它
LOG="$HOME/xinit.log"
echo "=== xinitrc $(date '+%F %T') ===" >>"$LOG" 2>&1
# 日志重定向失败(如 $HOME 只读)时不要因此中断整个会话
if : >>"$LOG" 2>/dev/null; then exec >>"$LOG" 2>&1; fi

# X 认证文件权限修正(权限错会让 GUI 客户端连不上 X)
[ -f "$HOME/.Xauthority" ] && chmod 600 "$HOME/.Xauthority" 2>/dev/null

# 会话总线: 桌面环境(DDE/GNOME/xfce)多数依赖它
if [ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ] && command -v dbus-launch >/dev/null 2>&1; then
    eval "$(dbus-launch --sh-syntax)"
    echo "dbus: ${DBUS_SESSION_BUS_ADDRESS:-failed}"
fi

# 1) Debian 标准会话(Ysession 只在前台跑, 返回即失败, 继续往下走)
if [ -x /etc/X11/Xsession ]; then
    echo "try: /etc/X11/Xsession"
    /etc/X11/Xsession
    echo "Xsession returned (failed), falling through"
fi

# 2) 逐个尝试 xsessions 里登记的会话
#    必须"完整桌面优先": 按字母序 openbox 排在 xfce 前面, 先试 openbox 会得到空桌面
TRIED=""
try_session_file() {
    _d="$1"
    case " ${TRIED} " in *" ${_d} "*) return 0 ;; esac
    TRIED="${TRIED} ${_d}"
    _cmd=$(sed -n 's/^Exec=//p' "$_d" | head -n1 | sed 's/%[UuFfick]//g')
    [ -n "$_cmd" ] || return 0
    set -- $_cmd
    [ -n "${1:-}" ] || return 0
    case "$1" in
        default|none) echo "skip alternatives placeholder: $_d"; return 0 ;;
    esac
    if command -v "$1" >/dev/null 2>&1; then
        echo "try session: $_cmd (from $_d)"
        "$@"
        echo "session exited: $_cmd (rc=$?)"
    else
        echo "skip session: $1 not installed (from $_d)"
    fi
}

# 2a) 完整桌面优先
for kw in xfce4 gnome plasma kde dde lxde lxqt cinnamon mate budgie; do
    for d in /usr/share/xsessions/*.desktop; do
        [ -e "$d" ] || continue
        if grep -qiE "^(Exec|Name|DesktopNames)=.*${kw}" "$d" 2>/dev/null; then
            try_session_file "$d"
        fi
    done
done
# 2b) 其余会话(含裸窗口管理器)
for d in /usr/share/xsessions/*.desktop; do
    [ -e "$d" ] || continue
    try_session_file "$d"
done

# 3) 兜底: 窗口管理器 + 桌面图标层 + 终端, 保证有可操作的画面
echo "fallback: wm + desktop icons + xterm"
for wm in openbox icewm fluxbox twm; do
    if command -v "$wm" >/dev/null 2>&1; then echo "wm: $wm"; "$wm" & break; fi
done
if command -v pcmanfm >/dev/null 2>&1; then
    echo "icons: pcmanfm --desktop"
    pcmanfm --desktop >>"$LOG" 2>&1 &
fi
exec xterm -fa Monospace -fs 14 -bg black -fg '#7EE787' -geometry 96x22-0-0 \
    -e bash --rcfile "$HOME/.vdi-shellrc" -i
XINITEOF
chown "${KIOSK_USER}:${KIOSK_USER}" "${KIOSK_HOME}/.xinitrc"
chmod +x "${KIOSK_HOME}/.xinitrc"
# 防 CRLF 污染: shebang 若变 "#!/bin/sh\r" 会直接执行失败
sed -i 's/\r$//' "${KIOSK_HOME}/.xinitrc" 2>/dev/null || true
ok "开机自启完成 (getty 自登录 + startx + 桌面图标/手动 vdi, 用户/user: ${KIOSK_USER})" \
   "Boot autostart configured (getty autologin + startx; desktop icon or manual vdi)"

# ---------- 8. 一键断开+瘦客户机关机 / one-click disconnect+poweroff ----------
# 客户机 VM 可以是 Windows(disconnect.bat) 或 Linux/deepin(disconnect.sh)
say "配置一键断开(标记文件+看门狗读秒关机, Windows/Linux 双版本)..." \
    "Setting up one-click disconnect (flag file + watchdog countdown, Windows/Linux)..."
systemctl enable --now ssh
KSSH_DIR="${APP_DIR}"
KSSH_KEY="${KSSH_DIR}/disconnect_key"
if [ ! -f "${KSSH_KEY}" ]; then
    ssh-keygen -t ed25519 -N "" -f "${KSSH_KEY}" -q
fi
install -d -m 700 -o "${KIOSK_USER}" -g "${KIOSK_USER}" "${KIOSK_HOME}/.ssh"
grep -qxf "$(cat ${KSSH_KEY}.pub)" "${KIOSK_HOME}/.ssh/authorized_keys" 2>/dev/null \
    || cat "${KSSH_KEY}.pub" >> "${KIOSK_HOME}/.ssh/authorized_keys"
chown "${KIOSK_USER}:${KIOSK_USER}" "${KIOSK_HOME}/.ssh/authorized_keys"
chmod 600 "${KIOSK_HOME}/.ssh/authorized_keys"
# sudoers 仅允许 poweroff | sudoers: poweroff only
cat > /etc/sudoers.d/vdiclient-kiosk-poweroff <<EOF
${KIOSK_USER} ALL=NOPASSWD: /sbin/poweroff, /usr/bin/systemctl poweroff
EOF
chmod 440 /etc/sudoers.d/vdiclient-kiosk-poweroff
visudo -c -q || die "sudoers 校验失败" "sudoers validation failed"
CLIENT_IP=$(hostname -I | awk '{print $1}')
# 一键断开方案(反向通道版): VM 无法直连瘦客户机 SSH, 且 SPICE 通道不经客户机网卡,
# VM 内脚本无法直接掐断连接 -> 改为标记文件 + 瘦客户机看门狗:
#   VM 脚本只写标记(/tmp/vdi-poweroff-request 或 C:\Users\Public\...),
#   poweroff_watchdog.py 经 PVE API + guest agent 轮询标记/监控 remote-viewer 退出,
#   弹双语读秒窗(10 秒), 按 ESC 取消, 超时自动关机瘦客户机。
# sudoers 仍只放行 poweroff(看门狗需要); SSH 密钥链路保留用于手工排查。
cat > "${KSSH_DIR}/disconnect.bat" <<EOF
@echo off
rem PVE-VDIClient one-click: drop a flag file; the thin-client watchdog (polling via PVE guest agent) starts the poweroff countdown
type nul > "%PUBLIC%\vdi-poweroff-request"
EOF
# Linux/deepin 版(本地名 disconnect.sh, 推到 VM 后重命名为 桌面/点我关机.sh): 只写标记文件
cat > "${KSSH_DIR}/disconnect.sh" <<EOF
#!/bin/sh
# PVE-VDIClient one-click (Linux/deepin VM): drop flag file; thin-client watchdog starts countdown
touch /tmp/vdi-poweroff-request
EOF
chmod 755 "${KSSH_DIR}/disconnect.sh"
cat > "${KSSH_DIR}/windows-disconnect-setup.txt" <<EOF
===== Windows 一键断开设置 / Windows one-click disconnect setup =====
disconnect.bat 现为标记文件版: 双击后写入 %PUBLIC%\vdi-poweroff-request,
瘦客户机看门狗(经 PVE guest agent 轮询)读到标记后弹出双语读秒窗口,
按 ESC 取消, 超时自动关机瘦客户机, VM 继续运行。
disconnect.bat drops a flag file; the thin-client watchdog polls it via the PVE
guest agent, shows a bilingual countdown, ESC cancels, timeout powers off the
client while the VM keeps running.

需要/Requirements: Windows VM 内安装 qemu-guest-agent; 瘦客户机已部署 poweroff_watchdog.py
本机 IP/client ip: ${CLIENT_IP}  私钥(仅手工排查用/debug only): ${KSSH_KEY}
EOF
ok "断开链路就绪(标记文件+看门狗): bat=${KSSH_DIR}/disconnect.bat sh=${KSSH_DIR}/disconnect.sh" \
   "Disconnect chain ready (flag-file + watchdog mode)"

# ---------- 8.5 自动推送 disconnect 文件到 VM (guest agent, Windows/Linux 双系统) ----------
# 通过 PVE API + qemu-guest-agent 直写 VM 用户目录, 免 U 盘/HTTP
# get-osinfo 自动识别客户机系统: Windows 推 .bat 到用户目录, Linux/deepin 推 桌面/点我关机.sh
# agent 未装/未运行时提示并跳过, 不影响部署; vdiclient 每次连接还会自动重推(自还原 VM 免维护)
say "自动推送断开文件到 VM (自动识别 Windows/Linux 客户机)..." \
    "Auto-pushing disconnect files into the VM (Windows/Linux auto-detected)..."
python3 - "${PVE_IP}" "${PVE_PORT}" "${PVE_USER}" "${PVE_BACKEND}" \
    "${TOKEN_NAME}" "${TOKEN_VALUE}" "${AUTO_VMID}" \
    "${KSSH_KEY}" "${KSSH_DIR}/disconnect.bat" "${KSSH_DIR}/disconnect.sh" <<'PYEOF'
import sys, json, ssl, time, urllib.request, urllib.parse, urllib.error, base64
ip, port, user, backend, tname, tval, vmid, key_path, bat_path, sh_path = sys.argv[1:11]
ctx = ssl.create_default_context(); ctx.check_hostname = False; ctx.verify_mode = ssl.CERT_NONE
auth = f"PVEAPIToken={user}@{backend}!{tname}={tval}"

def api(path, data=None):
    r = urllib.request.Request(f"https://{ip}:{port}{path}",
        headers={"Authorization": auth, "Content-Type": "application/x-www-form-urlencoded"},
        data=urllib.parse.urlencode(data).encode() if data else None)
    return json.load(urllib.request.urlopen(r, context=ctx, timeout=15))["data"]

def fail(msg):
    print(f"[WARN] {msg}")
    print("       推送跳过(连接时 vdiclient 仍会自动重推) | push skipped, vdiclient re-pushes on connect")
    sys.exit(0)

# agent exec: 提交命令并轮询取回 stdout
def exec_cmd(node, cmd, timeout=10):
    r = api(f"/nodes/{node}/qemu/{vmid}/agent/exec",
            {"command": json.dumps(cmd), "arg": json.dumps([])})
    for _ in range(timeout):
        s = api(f"/nodes/{node}/qemu/{vmid}/agent/exec-status", {"pid": r["pid"]})
        if s.get("exited"):
            return s.get("out-data") or ""
        time.sleep(1)
    return ""

# 1) 节点 + agent 可用性 + 客户机系统识别
try:
    node = api("/api2/json/nodes")[0]["node"]
    osinfo = api(f"/nodes/{node}/qemu/{vmid}/agent/get-osinfo") or {}
except urllib.error.HTTPError as e:
    fail(f"qemu-guest-agent 不可用(HTTP {e.code}): VM 内需安装并启用 guest agent | guest agent unavailable")
except Exception as e:
    fail(f"PVE API 不可达: {e!r} | PVE API unreachable")
gname = str(osinfo.get("name") or "").lower()
is_win = "windows" in gname
print(f"[INFO] agent 就绪/agent ready, node={node}, guest={osinfo.get('name') or '?'}")

# 2) 选目录: Windows=C:\Users\<user>, Linux=$HOME
try:
    if is_win:
        users = [u for u in exec_cmd(node, ["cmd", "/c", "dir", "/b", "C:\\Users"]).split()
                 if u.lower() not in ("public", "default", "all users")]
        if not users:
            fail("C:\\Users 下未找到普通用户目录 | no normal user profile found under C:\\Users")
        wdir = f"C:\\Users\\{users[0]}"
        targets = [(key_path, wdir + "\\disconnect_key"), (bat_path, wdir + "\\disconnect.bat")]
        print(f"[INFO] 目标目录/target: {wdir}")
    else:
        # guest agent exec 以 root 运行, $HOME=/root 是错的; 枚举真实普通用户(UID>=1000)
        lines = exec_cmd(node, ["sh", "-c",
            "getent passwd | awk -F: '$3>=1000 && $7!~/nologin|false/ {print $1\":\"$3\":\"$6}'"]).strip().splitlines()
        if not lines:
            fail("未找到普通用户(UID>=1000) | no regular user found")
        uname, uid, home = lines[0].split(":", 2)
        if not home:
            fail("普通用户无有效主目录 | no valid home dir")
        # 脚本放桌面并命名为 点我关机.sh(Desktop 不存在则自动创建)
        desktop = home + "/Desktop"
        exec_cmd(node, ["sh", "-c", "mkdir -p '" + desktop + "'"])
        sh_remote = desktop + "/点我关机.sh"
        targets = [(key_path, home + "/.disconnect_key"), (sh_path, sh_remote)]
        print(f"[INFO] 目标/target: {uname} -> {sh_remote}")
except Exception as e:
    fail(f"agent exec 失败: {e!r} | agent exec failed")

# 3) 逐文件 file-open(writer) -> 分块写 base64 -> file-close; Linux 需 chmod(agent 以 root 写入)
def push(lpath, rpath):
    b64 = base64.b64encode(open(lpath, "rb").read()).decode()
    h = api(f"/nodes/{node}/qemu/{vmid}/agent/file-open",
            {"file": rpath, "writer": 1})["cookie"]
    CH = 30000
    for i in range(0, len(b64), CH):
        api(f"/nodes/{node}/qemu/{vmid}/agent/file-write",
            {"cookie": h, "content": b64[i:i+CH]})
    api(f"/nodes/{node}/qemu/{vmid}/agent/file-close", {"cookie": h})

try:
    for lp, rp in targets:
        push(lp, rp)
    if not is_win:
        exec_cmd(node, ["sh", "-c",
                        "chown " + uid + ":" + uid + " '" + home + "/.disconnect_key'; "
                        "chmod 600 '" + home + "/.disconnect_key'; chmod 755 '" + sh_remote + "'"])
except urllib.error.HTTPError as e:
    fail(f"文件写入失败(HTTP {e.code}) | file write failed")
except Exception as e:
    fail(f"文件写入失败: {e!r} | file write failed")
print(f"[ OK ] 已推送到 VM / pushed into VM: {targets[0][1]} + {targets[1][1]}")
if is_win:
    print("       Windows 里双击 disconnect.bat: 写标记, 瘦客户机看门狗读秒后关机(ESC 可取消)")
else:
    print("       deepin 桌面双击 点我关机.sh 选'运行': 瘦客户机读秒后关机(ESC 可取消)")
print("       提示: vdiclient 每次连接前自动重推, 自还原 VM 免维护 | re-pushed on every connect")
PYEOF

# ---------- 8.9 部署自检 / post-deploy self-check ----------
# 目标: 脚本跑完就能判断"能不能连上", 不靠人工逐项排查
say "开始部署自检..." "Running post-deploy self-check..."
CHK_PASS=0; CHK_FAIL=0; CHK_WARN=0
chk_ok() {
    CHK_PASS=$((CHK_PASS+1))
    printf "  ${C_G}[PASS]${C_N} %s\n" "$1"
    return 0
}
chk_bad() { # 阻塞项: 不修好连不上
    CHK_FAIL=$((CHK_FAIL+1))
    printf "  ${C_R}[FAIL]${C_N} %s\n" "$1"
    if [ -n "${2:-}" ]; then printf "         ${C_Y}修复/fix:${C_N} %s\n" "$2"; fi
    return 0
}
chk_warn() { # 非阻塞项
    CHK_WARN=$((CHK_WARN+1))
    printf "  ${C_Y}[WARN]${C_N} %s\n" "$1"
    if [ -n "${2:-}" ]; then printf "         %s\n" "$2"; fi
    return 0
}

# 1) 磁盘余量(空 ini 事故的根源)
AVAIL_MB=$(df -Pm "${APP_DIR}" 2>/dev/null | awk 'NR==2{print $4}') || true
if [ -n "${AVAIL_MB}" ] && [ "${AVAIL_MB}" -ge 300 ] 2>/dev/null; then
    chk_ok "磁盘余量 ${AVAIL_MB}MB (>=300MB)"
else
    chk_bad "磁盘余量不足: ${AVAIL_MB:-未知}MB" "清理后重跑: df -h ${APP_DIR}"
fi

# 2) venv 与 Python 依赖
if "${VENV_PY}" -c 'import proxmoxer, requests, customtkinter' 2>/dev/null; then
    chk_ok "Python 依赖可导入 (proxmoxer/requests/customtkinter)"
else
    chk_bad "Python 依赖缺失或导入失败" "${VENV_PY} -m pip install -r ${APP_DIR}/requirements.txt"
fi

# 3) 源码可解析
if "${VENV_PY}" -c "import ast;ast.parse(open('${APP_DIR}/vdiclient.py',encoding='utf-8').read());ast.parse(open('${APP_DIR}/poweroff_watchdog.py',encoding='utf-8').read())" 2>/dev/null; then
    chk_ok "vdiclient.py / poweroff_watchdog.py 语法正常"
else
    chk_bad "源码语法或编码异常" "git -C ${APP_DIR} pull --ff-only 后重跑"
fi

# 4) remote-viewer(spice 客户端)
if command -v remote-viewer >/dev/null 2>&1; then
    chk_ok "remote-viewer 就绪: $(command -v remote-viewer)"
else
    chk_bad "缺 remote-viewer, 无法打开 SPICE 会话" "apt install -y virt-viewer"
fi

# 5) ini 完整性与权限
INI_CHECK=$(python3 - "${CONFIG_FILE}" <<'PYEOF'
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
        pool = json.loads(h['hostpool'])
        if not pool: missing.append('hostpool 为空')
    except Exception:
        missing.append('hostpool 非合法 JSON')
    for k in ('auth_backend', 'user', 'token_name', 'token_value', 'auto_vmid'):
        if not str(h.get(k, '')).strip(): missing.append(k)
if missing:
    print("FAIL|ini 缺项: " + ", ".join(missing)); raise SystemExit
# 只输出一行(优先级 FAIL > WARN > PASS), 否则 bash 侧解析会被多行打乱
if mode != '0o600':
    print(f"WARN|ini 完整但权限为 {mode}, 建议 600")
else:
    print("PASS|ini 完整 (hostpool/user/token/auto_vmid 齐全, 权限 600)")
PYEOF
) || true
INI_ST=${INI_CHECK%%|*}; INI_MSG=${INI_CHECK#*|}
case "${INI_ST}" in
    PASS) chk_ok "${INI_MSG}" ;;
    WARN) chk_warn "${INI_MSG}" "chmod 600 ${CONFIG_FILE}" ;;
    *)    chk_bad "${INI_MSG}" "REGEN_INI=1 bash $0 重新生成, 或删 ${CONFIG_FILE} 后重跑" ;;
esac
# 以运行用户身份再验一次: root 视角能读不代表 kiosk 能读
# (曾经 chmod 600 + 属主 root, root 自检 PASS, 但 kiosk 起来就报 No parsable sections)
if su -s /bin/sh -c "test -r '${CONFIG_FILE}'" "${KIOSK_USER}" 2>/dev/null; then
    chk_ok "ini 对运行用户 ${KIOSK_USER} 可读"
else
    chk_bad "ini 对 ${KIOSK_USER} 不可读 -> vdiclient 会报 No parsable sections" \
            "chown ${KIOSK_USER}:${KIOSK_USER} ${CONFIG_FILE} && chmod 600 ${CONFIG_FILE}"
fi
if [ -x "${VENV_PY}" ]; then
    if su -s /bin/sh -c "test -x '${VENV_PY}'" "${KIOSK_USER}" 2>/dev/null; then
        chk_ok "venv python 对 ${KIOSK_USER} 可执行"
    else
        chk_bad "venv python 对 ${KIOSK_USER} 不可执行" \
                "chmod -R a+rX ${APP_DIR}/venv"
    fi
fi

# 6) PVE API / Token 权限 / VM 存在 / SPICE 已配置 (连不上的核心原因)
if [ -n "${TOKEN_NAME:-}" ] && [ -n "${TOKEN_VALUE:-}" ]; then
    API_OUT=$(python3 - "${PVE_IP}" "${PVE_PORT}" "${PVE_USER}" "${PVE_BACKEND}" \
        "${TOKEN_NAME}" "${TOKEN_VALUE}" "${AUTO_VMID}" <<'PYEOF'
import sys, json, ssl, urllib.request, urllib.error
ip, port, user, backend, tname, tval, vmid = sys.argv[1:8]
ctx = ssl.create_default_context(); ctx.check_hostname = False; ctx.verify_mode = ssl.CERT_NONE
auth = f"PVEAPIToken={user}@{backend}!{tname}={tval}"

def api(path, post=False):
    r = urllib.request.Request(f"https://{ip}:{port}{path}", headers={"Authorization": auth})
    if post:
        r.method = "POST"
    return json.load(urllib.request.urlopen(r, context=ctx, timeout=12))["data"]

try:
    api("/api2/json/version")
except urllib.error.HTTPError as e:
    hint = {401: "Token 名/值或 user@realm 不匹配", 403: "权限不足: 创建 Token 时未取消『特权分离』"}.get(e.code, f"HTTP {e.code}")
    print(f"FAIL|PVE API 拒绝: {hint}")
    raise SystemExit
except Exception as e:
    print(f"FAIL|PVE API 不可达 {ip}:{port} ({type(e).__name__})")
    raise SystemExit
print("PASS|PVE API 可达, Token 认证通过")

try:
    nodes = [n["node"] for n in api("/api2/json/nodes")]
except Exception as e:
    print(f"FAIL|无法列出节点 ({type(e).__name__})")
    raise SystemExit

node = None
list_errors = []
for n in nodes:
    try:
        for vm in api(f"/api2/json/nodes/{n}/qemu"):
            if vm.get("vmid") == int(vmid):
                node = n
                break
    except urllib.error.HTTPError as e:
        list_errors.append(f"{n}=HTTP {e.code}")
    except Exception as e:
        list_errors.append(f"{n}={type(e).__name__}")
    if node:
        break
if not node:
    # 区分"没权限列 VM"和"VM 真的不存在", 否则用户会去查不存在的 VM
    if list_errors:
        print(f"FAIL|无法列出 VM ({', '.join(list_errors)}): Token 缺 VM.Audit 或节点不可达")
    else:
        print(f"FAIL|节点上确实没有 VMID={vmid} (检查 auto_vmid 是否填错)")
    raise SystemExit
print(f"PASS|找到 VM {vmid} (节点 {node})")

try:
    st = api(f"/api2/json/nodes/{node}/qemu/{vmid}/status/current")
    print(f"PASS|VM 状态可查 (status={st.get('status')}, name={st.get('name')})")
except urllib.error.HTTPError as e:
    print(f"FAIL|读取 VM 状态被拒 (HTTP {e.code}): Token 缺 VM.Audit")
    raise SystemExit

try:
    sp = api(f"/api2/json/nodes/{node}/qemu/{vmid}/spiceproxy", post=True)
    print(f"PASS|SPICE 配置可用 (proxy={sp.get('proxy', '') or '空'}, host={sp.get('host', '')})")
except urllib.error.HTTPError as e:
    hint = "VM 显示未设为 SPICE(qxl) 或 Token 缺 VM.Console" if e.code in (400, 500) else f"HTTP {e.code}"
    print(f"FAIL|获取 SPICE 配置失败: {hint}")
PYEOF
) || true
    while IFS='|' read -r _st _msg; do
        [ -n "${_msg:-}" ] || continue
        case "${_st}" in
            PASS) chk_ok "${_msg}" ;;
            *)    chk_bad "${_msg}" "检查 PVE Token 权限(VM.Audit/VM.Console/VM.PowerMgmt) 与 VM 显示类型 SPICE(qxl)" ;;
        esac
    done <<< "${API_OUT}"
else
    chk_warn "未配置 Token, 每次连接需手工登录 PVE" "在 ini 填 token_name/token_value 可无人值守"
fi

# 7) SPICE 代理改写(跨网段连接必需)
PROXY_LINE=$(awk '/^\[SpiceProxyRedirect\]/{f=1;next} /^\[/{f=0} \
    f && $0 !~ /^[[:space:]]*#/ && NF {print; exit}' "${CONFIG_FILE}") || true
if [ -n "${PROXY_LINE}" ]; then
    chk_ok "SPICE 代理改写已写入: ${PROXY_LINE}"
else
    chk_warn "未写入 [SpiceProxyRedirect] (同网段可直连; 跨网段会连不上)" \
             "手工在 ini 增加: PVE返回的proxy地址 = ${PVE_IP}:3128"
fi

# 8) 开机链路: getty 自登录 + startx 入口
if [ -f /etc/systemd/system/getty@tty1.service.d/autologin.conf ] \
   && grep -q "autologin ${KIOSK_USER}" /etc/systemd/system/getty@tty1.service.d/autologin.conf; then
    chk_ok "tty1 自登录已配置 (用户 ${KIOSK_USER})"
else
    chk_bad "tty1 自登录未配置, 开机停在登录提示" "重跑本脚本"
fi
if [ -x "${KIOSK_HOME}/.bash_profile" ] || [ -f "${KIOSK_HOME}/.bash_profile" ]; then
    # 匹配独立的 startx 调用(不依赖是否写成 exec startx)
    if grep -qE '(^|[[:space:]/])startx([[:space:]]|$)' "${KIOSK_HOME}/.bash_profile"; then
        chk_ok ".bash_profile 会在 tty1 自动 startx"
    else
        chk_bad ".bash_profile 未包含 startx" "重跑本脚本"
    fi
else
    chk_bad ".bash_profile 缺失" "重跑本脚本"
fi
if [ -f "${KIOSK_HOME}/.xinitrc" ] && sh -n "${KIOSK_HOME}/.xinitrc" 2>/dev/null; then
    chk_ok ".xinitrc 语法正常"
else
    chk_bad ".xinitrc 语法错误" "重跑本脚本"
fi

# 9) 桌面路线判定(有桌面 -> 走桌面; 无 -> 降级终端)
# 家目录与服务属主: root 拥有时桌面会话初始化会失败(黑屏常见原因)
_own=$(stat -c '%U' "${KIOSK_HOME}" 2>/dev/null || echo "?")
if [ "${_own}" = "${KIOSK_USER}" ]; then
    chk_ok "家目录属主正确 (${KIOSK_USER})"
else
    chk_bad "家目录属主为 ${_own}, 桌面会起不来" "chown -R ${KIOSK_USER}:${KIOSK_USER} ${KIOSK_HOME}"
fi
if [ -d "${KIOSK_HOME}/.config" ]; then
    _cown=$(stat -c '%U' "${KIOSK_HOME}/.config" 2>/dev/null || echo "?")
    if [ "${_cown}" = "${KIOSK_USER}" ]; then
        chk_ok ".config 属主正确"
    else
        chk_bad ".config 属主为 ${_cown}, 桌面配置无法写入→黑屏" \
                "chown -R ${KIOSK_USER}:${KIOSK_USER} ${KIOSK_HOME}/.config"
    fi
fi
_gmiss=""
for _g in video audio render; do
    if getent group "${_g}" >/dev/null 2>&1 \
       && ! id -nG "${KIOSK_USER}" 2>/dev/null | tr ' ' '\n' | grep -qx "${_g}"; then
        _gmiss="${_gmiss} ${_g}"
    fi
done
if [ -z "${_gmiss}" ]; then
    chk_ok "硬件组已加入 (video/audio/render)"
else
    chk_warn "未加入组:${_gmiss} (可能影响渲染/音视频)" \
             "usermod -aG video,audio,render ${KIOSK_USER} 然后重启"
fi

# 注意: 不用 ls|wc 取数量 —— 无匹配时 ls 返回非零, 在 set -euo pipefail 下会中断整个自检
XSESS=0
for _xs in /usr/share/xsessions/*.desktop; do
    if [ -e "${_xs}" ]; then XSESS=$((XSESS+1)); fi
done
if [ "${XSESS}" -gt 0 ]; then
    chk_ok "检测到 ${XSESS} 个桌面会话, startx 将进入系统桌面"
    for _xs in /usr/share/xsessions/*.desktop; do
        _name=$(sed -n 's/^Name=//p' "${_xs}" | head -n1)
        _exec=$(sed -n 's/^Exec=//p' "${_xs}" | head -n1 | sed 's/%[UuFfick]//g' | awk '{print $1}')
        # default.desktop 是 alternatives 包装, Exec=default 由 x-session-manager 决定, 不是真程序
        if [ "${_exec}" = "default" ] || [ "${_exec}" = "none" ]; then
            _alt=$(readlink -f /etc/alternatives/x-session-manager 2>/dev/null)
            if [ -n "${_alt}" ] && [ -x "${_alt}" ]; then
                chk_ok "会话 ${_name:-default} 走 alternatives -> ${_alt}"
            else
                chk_warn "default 会话未设定 x-session-manager" \
                         ".xinitrc 会自动跳过它并尝试其他会话(如 Xfce)"
            fi
        elif [ -n "${_exec}" ] && command -v "${_exec}" >/dev/null 2>&1; then
            chk_ok "会话可用: ${_name:-$(basename "${_xs}")} -> ${_exec}"
        else
            chk_warn "会话 ${_name:-$(basename "${_xs}")} 的启动程序缺失: ${_exec:-未知}" \
                     "装回对应桌面包, 或删掉该 .desktop; .xinitrc 会自动跳过并降级"
        fi
    done
else
    chk_warn "未检测到桌面会话, 将降级为图标层+终端" "如需桌面: apt install -y xfce4 或 dde"
    for pkg in xterm pcmanfm; do
        command -v "${pkg}" >/dev/null 2>&1 \
            && chk_ok "降级模式依赖就绪: ${pkg}" \
            || chk_bad "降级模式缺 ${pkg}" "apt install -y ${pkg}"
    done
fi
# 兜底能力(桌面失败时必须还有画面)
command -v xterm >/dev/null 2>&1 \
    && chk_ok "兜底终端 xterm 就绪" \
    || chk_bad "缺 xterm: 桌面起不来时会黑屏无操作入口" "apt install -y xterm"
if grep -q 'fallback: wm + desktop icons + xterm' "${KIOSK_HOME}/.xinitrc" 2>/dev/null; then
    chk_ok ".xinitrc 含降级链 (桌面失败自动落到图标层+终端)"
else
    chk_bad ".xinitrc 缺少降级链, 桌面失败会黑屏" "重跑本脚本"
fi
# 图形会话日志: 重启跑过一次 startx 后才存在
if [ -f "${KIOSK_HOME}/xinit.log" ]; then
    chk_ok "图形会话日志已有记录: ${KIOSK_HOME}/xinit.log"
else
    chk_warn "尚无 ${KIOSK_HOME}/xinit.log (重启后由 startx 生成)" \
             "重启后排查: sudo cat ${KIOSK_HOME}/xinit.log"
fi

# 10) 桌面图标
if [ -f "${DESK_FILE}" ] && [ -x "${DESK_FILE}" ]; then
    chk_ok "桌面图标可执行: ${DESK_FILE}"
else
    chk_bad "桌面图标缺失或无执行位: ${DESK_FILE}" "重跑本脚本"
fi
if [ -f "${ICON_FILE}" ] && grep -q '<svg' "${ICON_FILE}"; then
    chk_ok "SVG 图标存在: ${ICON_FILE}"
else
    chk_bad "SVG 图标缺失" "重跑本脚本"
fi
if grep -qx 'Exec=/usr/local/bin/vdi' "${DESK_FILE}" 2>/dev/null && [ -x /usr/local/bin/vdi ]; then
    chk_ok "图标 Exec 指向 /usr/local/bin/vdi (可执行)"
else
    chk_bad "图标 Exec 或 vdi 命令异常" "重跑本脚本"
fi

# 11) USB 直通前提
if grep -q 'MODE="0666"' "${UDEV_RULE}" 2>/dev/null; then
    chk_ok "USB udev 规则已生效 (0666)"
else
    chk_bad "USB udev 规则缺失" "重跑本脚本"
fi

# 12) 关机链路前提(sudoers + ssh)
if visudo -c -q >/dev/null 2>&1 && grep -q poweroff /etc/sudoers.d/vdiclient-kiosk-poweroff 2>/dev/null; then
    chk_ok "sudoers 仅放行 poweroff"
else
    chk_bad "sudoers 配置异常, 看门狗无法关机" "重跑本脚本"
fi
systemctl is-active --quiet ssh 2>/dev/null \
    && chk_ok "ssh 服务运行中 (手工排查可用)" \
    || chk_warn "ssh 未运行 (不影响连接, 仅影响远程排查)" "systemctl enable --now ssh"

# 13) 客户机 guest agent(影响断开文件推送)
if [ -n "${TOKEN_NAME:-}" ] && [ -n "${TOKEN_VALUE:-}" ]; then
    AGENT_OK=$(python3 - "${PVE_IP}" "${PVE_PORT}" "${PVE_USER}" "${PVE_BACKEND}" \
        "${TOKEN_NAME}" "${TOKEN_VALUE}" "${AUTO_VMID}" <<'PYEOF'
import sys, json, ssl, urllib.request
ip, port, user, backend, tname, tval, vmid = sys.argv[1:8]
ctx = ssl.create_default_context(); ctx.check_hostname = False; ctx.verify_mode = ssl.CERT_NONE
auth = f"PVEAPIToken={user}@{backend}!{tname}={tval}"
def api(p):
    r = urllib.request.Request(f"https://{ip}:{port}{p}", headers={"Authorization": auth})
    return json.load(urllib.request.urlopen(r, context=ctx, timeout=8))["data"]
try:
    for n in [x["node"] for x in api("/api2/json/nodes")]:
        try:
            if any(v.get("vmid") == int(vmid) for v in api(f"/api2/json/nodes/{n}/qemu")):
                api(f"/api2/json/nodes/{n}/qemu/{vmid}/agent/get-osinfo")
                print("YES"); break
        except Exception:
            pass
except Exception:
    pass
PYEOF
) || true
    if [ "${AGENT_OK}" = "YES" ]; then
        chk_ok "客户机 QEMU Guest Agent 通畅 (可推送断开文件)"
    else
        chk_warn "客户机 guest agent 不通: 断开文件改由连接时重推/手工拷贝" \
                 "PVE 选项勾选 QEMU Guest Agent + VM 冷启动 + VM 内装 qemu-guest-agent"
    fi
fi

# 汇总
echo ""
printf " 自检汇总/summary: ${C_G}PASS=%d${C_N}  ${C_Y}WARN=%d${C_N}  ${C_R}FAIL=%d${C_N}\n" \
    "${CHK_PASS}" "${CHK_WARN}" "${CHK_FAIL}"
if [ "${CHK_FAIL}" -gt 0 ]; then
    die "自检 ${CHK_FAIL} 项失败, 按上面 fix 提示处理后重跑本脚本" \
        "${CHK_FAIL} check(s) failed; apply the fix hints above and re-run"
fi
ok "自检通过: 部署完成即可连接 (WARN 项不阻塞)" \
   "Self-check passed; WARN items do not block connecting"

# ---------- 9. 完成提示 / final hints ----------
echo ""
echo "============================================================"
echo -e " ${C_G}部署完成 / DEPLOY DONE${C_N}"
echo "------------------------------------------------------------"
echo " 1. 手动测试/test:"
echo "    ${VENV_PY} ${APP_DIR}/vdiclient.py --config_location ${CONFIG_FILE}"
echo " 2. 重启生效/reboot:"
echo "    sudo reboot   (本变体无 lightdm, 重启后 tty1 自登录并进 startx)"
echo "    重启后进入桌面, 双击图标 [教学桌面] 即连接虚拟机"
echo "    After reboot: double-click the [Teaching Desktop] icon on the desktop"
echo "    图标位置/icon: ${DESK_FILE}"
echo "    无桌面环境时降级为终端, 输入 vdi 回车 (fallback: type vdi in the terminal)"
echo " 3. USB 插入即用前提/PnP USB prerequisite (PVE 网页):"
echo "    VM 硬件 -> 添加 -> USB 设备 -> 勾选 usb3"
echo " 4. Windows 断开设置/windows disconnect setup:"
echo "    拷 disconnect_key + disconnect.bat 到 Windows 用户目录, 双击=断开会话+关机"
echo "    ${KSSH_DIR}/windows-disconnect-setup.txt"
echo " 5. Linux/deepin 客户机 VM 注意事项/deepin VM notes:"
echo "    VM 硬件显示器须为 SPICE(qxl); VM 内安装 guest agent:"
echo "      sudo apt install qemu-guest-agent spice-vdagent && 重启/reboot"
echo "    桌面脚本 点我关机.sh 每次连接自动重推(自还原 VM 无需保存基线)"
echo "    桌面双击 点我关机.sh = 瘦客户机弹出双语读秒(10秒)后自动关机, 按 ESC 取消"
echo "    另: remote-viewer 退出(kiosk 断开)也会触发同一读秒关机"
echo " 6. 客户端日志/client log:"
echo "    tail -50 ${KIOSK_HOME}/vdiclient.log"
echo " 7. 图形会话日志/graphical session log (黑屏先看这个):"
echo "    sudo cat ${KIOSK_HOME}/xinit.log   (root 下不要用 ~/xinit.log)"
echo "    切到字符终端: Ctrl+Alt+F3 -> 登录 ${KIOSK_USER} -> 看日志; 强制退出 X: pkill Xorg"
echo "============================================================"
