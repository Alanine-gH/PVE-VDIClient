#!/bin/bash
# =============================================================
# deploy_kiosk.sh — PVE-VDIClient Debian 13 (Trixie) Interactive one-shot deploy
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
    virt-viewer lightdm lightdm-gtk-greeter xserver-xorg x11-xserver-utils \
    openbox curl openssh-server \
    || die "apt 安装失败" "apt install failed"
ok "系统依赖完成" "System dependencies done"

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
# remote-viewer Kiosk 启动; 调试改 False | viewer kiosk
viewer_kiosk = True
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
EOF
    ok "配置文件已生成" "Config generated"
fi
chmod 600 "${CONFIG_FILE}"
ok "配置文件权限已收紧 (600)" "Config permissions tightened (600)"

# ---------- 5.5 自动探测 SPICE Proxy / auto spice proxy rewrite ----------
if [ -n "${TOKEN_NAME:-}" ] && [ -n "${TOKEN_VALUE:-}" ]; then
    say "自动探测 SPICE Proxy (调 PVE API)..." \
        "Probing SPICE proxy via PVE API..."
    PROBE_INFO=$(python3 - "${PVE_IP}" "${PVE_PORT}" "${PVE_USER}" "${PVE_BACKEND}" \
        "${TOKEN_NAME}" "${TOKEN_VALUE}" "${AUTO_VMID}" <<'PYEOF'
import sys, json, ssl, urllib.request, urllib.error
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
        return json.load(urllib.request.urlopen(r, context=ctx, timeout=10))["data"]
    except urllib.error.HTTPError as e:
        if e.code == 401:
            sys.exit(f"HTTP 401 认证失败/token或user/backend不一致 | auth failed, check token & user@backend")
        if e.code == 403:
            sys.exit(f"HTTP 403 权限不足: Token特权分离未取消或未授权PVEAuditor | forbidden, privilege separation or ACL")
        sys.exit(f"PVE API 错误 {e.code} | PVE API error {e.code}: {e.reason}")
node = req("/api2/json/nodes")[0]["node"]
d = req(f"/api2/json/nodes/{node}/qemu/{vmid}/spiceproxy", post=True)
proxy = d.get("proxy", "").replace("http://", "")
print(f"{node}|{proxy}|{d.get('host','')}|{d.get('port','')}|{d.get('tls-port','')}")
PYEOF
    ) || PROBE_INFO=""
    if [ -z "${PROBE_INFO}" ]; then
        warn "PVE API 探测失败, 跳过自动改写" \
             "PVE API probe failed, auto rewrite skipped"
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

mkdir -p /etc/lightdm/lightdm.conf.d
cat > /etc/lightdm/lightdm.conf.d/50-autologin.conf <<EOF
[Seat:*]
autologin-user=${KIOSK_USER}
autologin-user-timeout=0
user-session=openbox
autologin-session=openbox
EOF
groupadd -f autologin 2>/dev/null || true
usermod -aG autologin "${KIOSK_USER}"
rm -f "${KIOSK_HOME}/.config/autostart/vdiclient-kiosk.desktop" 2>/dev/null || true
cat > /etc/X11/Xsession.d/95vdiclient-autostart <<EOF
# PVE-VDIClient kiosk autostart (deploy_kiosk.sh)
if [ -x "${VENV_PY}" ] && ! pgrep -f 'vdiclient\\.py' >/dev/null 2>&1; then
    (${VENV_PY} ${APP_DIR}/vdiclient.py --config_location ${CONFIG_FILE} \\
        >> ${KIOSK_HOME}/vdiclient.log 2>&1) &
fi
EOF
chmod 644 /etc/X11/Xsession.d/95vdiclient-autostart
cat > "${KIOSK_HOME}/.xinitrc" <<EOF
#!/bin/sh
exec ${VENV_PY} ${APP_DIR}/vdiclient.py --config_location ${CONFIG_FILE}
EOF
chown "${KIOSK_USER}:${KIOSK_USER}" "${KIOSK_HOME}/.xinitrc"
chmod +x "${KIOSK_HOME}/.xinitrc"
ok "开机自启完成 (openbox + Xsession.d, 用户/user: ${KIOSK_USER})" \
   "Boot autostart configured"

# ---------- 8. Windows 一键断开+瘦客户机关机 / one-click disconnect+poweroff ----------
say "配置 Windows 一键断开(SSH 触发关机)..." \
    "Setting up Windows one-click disconnect (SSH poweroff)..."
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
# 一键 bat: 自带私钥权限修复(Windows 上 ssh 会拒绝权限过宽的私钥)
cat > "${KSSH_DIR}/disconnect.bat" <<EOF
@echo off
rem PVE-VDIClient disconnect: fix private key ACL then poweroff thin client via ssh
icacls "%USERPROFILE%\disconnect_key" /inheritance:r /grant:r "%USERNAME%:R" >nul 2>&1
ssh -i "%USERPROFILE%\disconnect_key" -o StrictHostKeyChecking=no kiosk@${CLIENT_IP} sudo /sbin/poweroff
EOF
cat > "${KSSH_DIR}/windows-disconnect-setup.txt" <<EOF
===== Windows 一键断开设置 / Windows one-click disconnect setup =====
方式A(推荐, 双击即用) | Option A (recommended):
  1. 用U盘把 disconnect_key 和 disconnect.bat 拷到 C:\Users\<你>\ 目录
     copy disconnect_key + disconnect.bat to C:\Users\<you>\
  2. 双击 disconnect.bat 即可: 瘦客户机关机, 会话断开, VM 继续运行
     double-click disconnect.bat: client powers off, VM keeps running

方式B(桌面快捷方式) | Option B (shortcut):
  目标/target(单行/one line):
  C:\Windows\System32\cmd.exe /c ssh -i %USERPROFILE%\disconnect_key -o StrictHostKeyChecking=no kiosk@${CLIENT_IP} sudo /sbin/poweroff
  名称/name: 断开连接 Disconnect
  注意: Windows 首次运行若报 'Permissions for ... too open', 用方式A的bat(自带icacls修复)
  if ssh complains 'permissions too open', run disconnect.bat once (fixes ACL)

本机 IP/client ip: ${CLIENT_IP}  私钥/privkey: ${KSSH_KEY}
EOF
ok "断开链路就绪: 私钥=${KSSH_KEY} 一键脚本=${KSSH_DIR}/disconnect.bat" \
   "Disconnect chain ready (disconnect.bat included)"

# ---------- 8.5 自动推送 disconnect 文件到 Windows VM / auto push via PVE guest agent ----------
# 通过 PVE API + qemu-guest-agent 直写 VM 用户目录, 免 U 盘/HTTP
# agent 未装/未运行时提示并跳过, 不影响部署
say "自动推送断开文件到 Windows VM (PVE guest agent)..." \
    "Auto-pushing disconnect files into the Windows VM via PVE guest agent..."
python3 - "${PVE_IP}" "${PVE_PORT}" "${PVE_USER}" "${PVE_BACKEND}" \
    "${TOKEN_NAME}" "${TOKEN_VALUE}" "${AUTO_VMID}" \
    "${KSSH_KEY}" "${KSSH_DIR}/disconnect.bat" <<'PYEOF'
import sys, json, ssl, time, urllib.request, urllib.parse, urllib.error, base64
ip, port, user, backend, tname, tval, vmid, key_path, bat_path = sys.argv[1:10]
ctx = ssl.create_default_context(); ctx.check_hostname = False; ctx.verify_mode = ssl.CERT_NONE
auth = f"PVEAPIToken={user}@{backend}!{tname}={tval}"

def api(path, data=None):
    r = urllib.request.Request(f"https://{ip}:{port}{path}",
        headers={"Authorization": auth, "Content-Type": "application/x-www-form-urlencoded"},
        data=urllib.parse.urlencode(data).encode() if data else None)
    return json.load(urllib.request.urlopen(r, context=ctx, timeout=15))["data"]

def fail(msg):
    print(f"[WARN] {msg}")
    print("       推送跳过, 请手动拷贝 disconnect_key + disconnect.bat | push skipped, copy manually")
    sys.exit(0)

# 1) 节点 + agent 可用性
try:
    node = api("/api2/json/nodes")[0]["node"]
    api(f"/nodes/{node}/qemu/{vmid}/agent/get-osinfo")
except urllib.error.HTTPError as e:
    fail(f"qemu-guest-agent 不可用(HTTP {e.code}): VM 内需安装并启用 guest agent | guest agent unavailable")
except Exception as e:
    fail(f"PVE API 不可达: {e!r} | PVE API unreachable")
print(f"[INFO] agent 就绪/agent ready, node={node}")

# 2) agent exec 列出 C:\Users, 选一个真实存在的普通用户目录
try:
    r = api(f"/nodes/{node}/qemu/{vmid}/agent/exec",
            {"command": json.dumps(["cmd", "/c", "dir", "/b", "C:\\Users"]),
             "arg": json.dumps([])})
    pid = r["pid"]
    users = []
    for _ in range(10):
        s = api(f"/nodes/{node}/qemu/{vmid}/agent/exec-status", {"pid": pid})
        if s.get("exited"):
            users = [u for u in (s.get("out-data") or "").split()
                     if u.lower() not in ("public", "default", "all users")]
            break
        time.sleep(1)
except Exception as e:
    fail(f"agent exec 失败: {e!r} | agent exec failed")
if not users:
    fail("C:\\Users 下未找到普通用户目录 | no normal user profile found under C:\\Users")
wdir = f"C:\\Users\\{users[0]}"
print(f"[INFO] 目标目录/target: {wdir}")

# 3) 逐文件 file-open(writer) -> 分块写 base64 -> file-close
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
    push(key_path, wdir + "\\disconnect_key")
    push(bat_path, wdir + "\\disconnect.bat")
except urllib.error.HTTPError as e:
    fail(f"文件写入失败(HTTP {e.code}) | file write failed")
except Exception as e:
    fail(f"文件写入失败: {e!r} | file write failed")
print(f"[ OK ] 已推送到 VM / pushed into VM: {wdir}\\disconnect_key + disconnect.bat")
print("       Windows 里双击 disconnect.bat 即关机 / double-click disconnect.bat to poweroff")
PYEOF

# ---------- 9. 完成提示 / final hints ----------
echo ""
echo "============================================================"
echo -e " ${C_G}部署完成 / DEPLOY DONE${C_N}"
echo "------------------------------------------------------------"
echo " 1. 手动测试/test:"
echo "    ${VENV_PY} ${APP_DIR}/vdiclient.py --config_location ${CONFIG_FILE}"
echo " 2. 重启生效/reboot:"
echo "    sudo systemctl restart lightdm  或/或  sudo reboot"
echo " 3. USB 插入即用前提/PnP USB prerequisite (PVE 网页):"
echo "    VM 硬件 -> 添加 -> USB 设备 -> 勾选 usb3"
echo " 4. Windows 断开设置/windows disconnect setup:"
echo "    拷 disconnect_key + disconnect.bat 到 Windows 用户目录, 双击即关机"
echo "    ${KSSH_DIR}/windows-disconnect-setup.txt"
echo " 5. 客户端日志/client log:"
echo "    tail -50 ${KIOSK_HOME}/vdiclient.log"
echo "============================================================"
