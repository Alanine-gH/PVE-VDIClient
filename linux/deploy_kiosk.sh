#!/bin/bash
# =============================================================
# deploy_kiosk.sh — PVE-VDIClient 一键部署 (Debian 13 瘦客户机; 客户机 VM: Windows / Linux deepin)
# 两种部署模式 / two modes (运行时询问, 无需任何参数):
#   lightdm  自动登录后直接进入虚拟机 (零交互, 适合公共机)
#   startx   自登录到桌面, 点[教学桌面]图标或敲 vdi 再进虚拟机 (可维护, 便于排错)
#   lightdm: autologin then straight into the VM.
#   startx:  autologin to the desktop, click [Teaching Desktop] or type vdi.
# =============================================================
# 用法/Usage (thin client):
#   sudo apt install -y git
#   git clone https://github.com/Alanine-gH/PVE-VDIClient.git
#   cd PVE-VDIClient && sudo bash linux/deploy_kiosk.sh
# 交互 / interactive prompts (每次运行都会问, 不接受命令行参数或环境变量):
#   1) 部署模式 lightdm / startx
#   2) PVE IP、端口、认证后端、用户名、Token 名、Token 值、auto_vmid
#   3) 运行 Kiosk 的普通用户名
# 若已有 vdiclient.ini, 连接信息自动读入并跳过第 2 组; 是否重建 ini 会单独询问
# No CLI args and no env vars: every choice is a runtime prompt.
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

# 所有选择都在运行时询问 -> 必须交互运行, 否则 ask() 会在 EOF 上死循环
# Every choice is a runtime prompt, so stdin must be a terminal
if [ ! -t 0 ]; then
    die "本脚本必须交互运行(需要回答提问) / must run interactively" \
        "在终端里执行/run in a terminal: sudo bash $0"
fi

# ---------- 1. 定位/获取项目 / locate or clone repo ----------
# 仓库布局: core/ (共用 Python 核心)  linux/ (本部署脚本)  windows/ (Windows 瘦客户机)
# repo layout: core/ linux/ windows/ ; this script lives in linux/
if [ -f "${SCRIPT_DIR}/../core/vdiclient.py" ]; then
    APP_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
    say "仓库布局 core/linux/windows, 使用仓库根: ${APP_DIR}" \
        "repo layout core/linux/windows, using repo root: ${APP_DIR}"
elif [ -f "${SCRIPT_DIR}/vdiclient.py" ]; then
    APP_DIR="${SCRIPT_DIR}"   # 兼容旧式平铺布局 / legacy flat layout
    say "检测到旧式平铺布局: ${APP_DIR}" "legacy flat layout: ${APP_DIR}"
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
# 子目录定位(旧平铺布局回退到 APP_DIR 本身) / subdirs, fallback for legacy layout
if [ -f "${APP_DIR}/core/vdiclient.py" ]; then CORE_DIR="${APP_DIR}/core"; else CORE_DIR="${APP_DIR}"; fi
if [ -d "${APP_DIR}/linux" ]; then LINUX_DIR="${APP_DIR}/linux"; else LINUX_DIR="${APP_DIR}"; fi
# ---------- 1.5 部署模式 / deploy mode ----------
# lightdm = 自动登录后直接进入虚拟机(零交互, 适合公共机)
# startx  = 自登录到桌面, 双击[教学桌面]图标或敲 vdi 再进虚拟机(可维护)
# 不接受任何命令行参数: 模式每次运行都问
MODE=""
if [ -t 0 ]; then
            echo ""
            echo "=============================================="
            echo " 请选择部署模式 / choose deploy mode"
            echo "  1) lightdm  autologin -> straight into the VM (no interaction) / 自动登录直接进虚拟机"
            echo "  2) startx   autologin to desktop -> click [Teaching Desktop] or type vdi / 进桌面再连"
            echo "=============================================="
    while :; do
        read -r -p "$(echo -e "${C_B}?${C_N} select 选择 [1/2, default 默认 2]: ")" _m
        case "${_m:-2}" in
            1|lightdm) MODE="lightdm"; break ;;
            2|startx)  MODE="startx";  break ;;
            *) warn "请输入 1 或 2" "enter 1 or 2" ;;
        esac
    done
else
    MODE="startx"
    warn "非交互运行(stdin 不是终端), 默认 startx 模式" \
         "non-interactive: defaulting to startx"
fi
say "部署模式/deploy mode: ${MODE}" "Deploy mode: ${MODE}"
# ---------- 1.6 配置来源: 手动 / 模板 / 已有 ini ----------
# Config source: manual input, a site template, or the existing ini
CONFIG_FILE="${APP_DIR}/vdiclient.ini"
TPL_DIR="${APP_DIR}/templates"
TPL_FILES=""
if [ -d "${TPL_DIR}" ]; then
    for _tf in "${TPL_DIR}"/*.ini; do
        [ -e "${_tf}" ] && TPL_FILES="${TPL_FILES}${_tf}"$'\n'
    done
fi
if [ -n "${TPL_FILES}" ]; then
    echo ""
    echo "=============================================="
    echo " 配置来源 / config source"
    echo "  1) 手动输入或沿用现有 vdiclient.ini / manual or existing ini"
    _n=1
    while IFS= read -r _tf; do
        [ -n "${_tf}" ] || continue
        _n=$((_n+1))
        _tip=$(grep -oE '"[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+"' "${_tf}" 2>/dev/null | head -n1 | tr -d '"')
        echo "  ${_n}) 模板/template ${_tf##*/}  (${_tip:-?})"
    done <<< "${TPL_FILES}"
    echo "=============================================="
    while :; do
        read -r -p "$(echo -e "${C_B}?${C_N} 选择/select [1-${_n}, 默认 1]: ")" _cs || die "读取输入失败/EOF" "input failed (EOF)"
        _cs="${_cs:-1}"
        case "${_cs}" in
            1) break ;;
            *) if [ "${_cs}" -ge 2 ] 2>/dev/null && [ "${_cs}" -le "${_n}" ] 2>/dev/null; then
                   _pick=$(printf '%s' "${TPL_FILES}" | sed -n "$(( _cs - 1 ))p")
                   if [ -n "${_pick}" ] && [ -f "${_pick}" ]; then
                       if [ -f "${CONFIG_FILE}" ]; then
                           cp -p "${CONFIG_FILE}" "${CONFIG_FILE}.bak.$(date +%s)"
                       fi
                       cp -f "${_pick}" "${CONFIG_FILE}"
                       ok "已应用模板/applied template: ${_pick##*/}" "template applied"
                       break
                   fi
               fi
               warn "无效选择/invalid choice" "enter a number in range" ;;
        esac
    done
fi

# ---------- 2. 输入(已有配置自动读取 / re-run reads existing ini) ----------
ask() { # ask 变量 提示(双语) 默认 是否必填
    local __var="$1" __msg="$2" __def="${3:-}" __req="${4:-y}" __in=""
    while :; do
        if [ -n "$__def" ]; then
            read -r -p "$(echo -e "${C_B}?${C_N} ${__msg} [${__def}]: ")" __in || die "读取输入失败/EOF (需要交互终端)" "input read failed (interactive terminal required)"
            __in="${__in:-$__def}"
        else
            read -r -p "$(echo -e "${C_B}?${C_N} ${__msg}: ")" __in || die "读取输入失败/EOF (需要交互终端)" "input read failed (interactive terminal required)"
        fi
        if [ -z "$__in" ] && [ "$__req" = "y" ]; then warn "该项必填" "required"; continue; fi
        printf -v "$__var" '%s' "$__in"
        break
    done
}

CONFIG_FILE="${APP_DIR}/vdiclient.ini"
CONFIG_EXISTS=""
if [ -f "${CONFIG_FILE}" ]; then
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
BASE_PKGS="git python3 python3-venv python3-pip python3-tk virt-viewer xserver-xorg x11-xserver-utils curl openssh-server locales fonts-wqy-zenhei fonts-wqy-microhei"
if [ "${MODE}" = "lightdm" ]; then
    MODE_PKGS="lightdm lightdm-gtk-greeter openbox"
else
    MODE_PKGS="xinit xterm pcmanfm librsvg2-common dbus-x11"
fi
say "模式/mode=${MODE} 追加包/extra: ${MODE_PKGS}" "Mode ${MODE}, extra: ${MODE_PKGS}"
apt install -y -qq ${BASE_PKGS} ${MODE_PKGS} \
    || die "apt 安装失败" "apt install failed"
ok "系统依赖完成" "System dependencies done"

# ---------- 3.2 中文显示环境: locale + 中文字体 ----------
# 部分瘦客户机没有 UTF-8 locale 和中文字体, 中文会渲染成方块(□)
# Some thin clients lack a UTF-8 locale and CJK fonts, so Chinese shows as boxes
say "配置中文环境 (locale + 字体)..." "Setting up Chinese locale and fonts..."
if command -v locale-gen >/dev/null 2>&1; then
    sed -i 's/^# *\\(zh_CN\\.UTF-8 UTF-8\\)/\\1/' /etc/locale.gen 2>/dev/null || true
    sed -i 's/^# *\\(en_US\\.UTF-8 UTF-8\\)/\\1/' /etc/locale.gen 2>/dev/null || true
    grep -q '^zh_CN.UTF-8' /etc/locale.gen 2>/dev/null || echo 'zh_CN.UTF-8 UTF-8' >> /etc/locale.gen
    grep -q '^en_US.UTF-8' /etc/locale.gen 2>/dev/null || echo 'en_US.UTF-8 UTF-8' >> /etc/locale.gen
    locale-gen >/dev/null 2>&1 || warn "locale-gen 失败/locale-gen failed"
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
ok "中文环境就绪 (zh_CN.UTF-8 + 文泉驿字体)" "Chinese locale + fonts ready"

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
case "${NET_RES%%|*}" in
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

# SPICE 代理端口 3128: 跨网段(如 172.x 到另一栋楼)必须可达, 否则 remote-viewer 会卡在连接
# SPICE proxy port 3128 must be reachable across subnets, otherwise the viewer hangs
if [ "${NET_RES%%|*}" = "OK" ]; then
    if python3 -c "import socket; socket.create_connection(('${PVE_IP}',3128),timeout=4).close()" 2>/dev/null; then
        ok "SPICE 代理端口 3128 可达/port 3128 reachable (cross-subnet ok)" "proxy port reachable"
    else
        warn "SPICE 代理端口 3128 不可达: 跨网段连接会卡住或失败" \
             "SPICE proxy 3128 unreachable: cross-subnet sessions will hang - open it on the firewall"
    fi
fi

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
    if "${VENV_PY}" -m pip install -r "${CORE_DIR}/requirements.txt" \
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
REGEN_INI=0   # 仅由运行时询问决定, 不接受环境变量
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
    if [ -t 0 ]; then
        read -r -p "$(echo -e "${C_B}?${C_N} 保留现有配置还是覆盖重新生成? K=保留 / R=重新生成 [K]: ")" _rg
        case "${_rg}" in [Rr]*) REGEN_INI=1 ;; *) REGEN_INI=0 ;; esac
    else
        warn "非交互运行(stdin 不是终端), 默认保留现有配置" \
             "non-interactive: keeping the existing config"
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
icon = ${CORE_DIR}/vdiicon.ico
logo = ${CORE_DIR}/vdiclient.png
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
# 默认值取系统里第一个普通用户(重跑时回车即用), 没有则自动创建 kiosk
_DEF_USER=$(getent passwd 2>/dev/null | awk -F: '$3>=1000 && $3<65534 && $7!~/nologin|false/ {print $1; exit}') || true
ask KIOSK_USER "运行 Kiosk 的普通用户名(回车=上面默认值或新建 kiosk) | kiosk username (Enter=default or create kiosk)" "${_DEF_USER}" "n"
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
for _f in "${APP_DIR}/disconnect_key.pub" "${CORE_DIR}/poweroff_watchdog.py" \
          "${CORE_DIR}/vdiclient.py" "${CORE_DIR}/vdiclient.ini.template"; do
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

if [ "${MODE}" = "lightdm" ]; then
# ========== 模式 A: lightdm 自动登录 -> 直接进虚拟机 ==========
say "配置 lightdm 自动登录..." "Configuring lightdm autologin..."
# 关掉 startx 模式的 tty1 自登录, 避免两套机制抢 X
systemctl disable getty@tty1 2>/dev/null || true
rm -f /etc/systemd/system/getty@tty1.service.d/autologin.conf 2>/dev/null || true
systemctl daemon-reload 2>/dev/null || true
systemctl set-default graphical.target 2>/dev/null || true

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

# 会话起来后拉起 vdiclient(自动连 auto_vmid) + 看门狗
cat > /etc/X11/Xsession.d/95vdiclient-autostart <<EOF
# PVE-VDIClient kiosk autostart + guardian (lightdm mode)
# vdiclient 崩溃会自动重启(最多 10 次); 正常退出(rc=0)不再拉起
if [ -x "${VENV_PY}" ]; then
    # 看门狗: 只保留一份
    if ! pgrep -f 'poweroff_watchdog\.py' >/dev/null 2>&1; then
        (${VENV_PY} ${CORE_DIR}/poweroff_watchdog.py --config_location ${CONFIG_FILE} \
            >> ${KIOSK_HOME}/watchdog.log 2>&1) &
    fi
    # 主程序: 守护重启
    if ! pgrep -f 'vdiclient\.py' >/dev/null 2>&1; then
        (
          n=0
          while [ \$n -lt 10 ]; do
            ${VENV_PY} ${CORE_DIR}/vdiclient.py --config_location ${CONFIG_FILE} \
                >> ${KIOSK_HOME}/vdiclient.log 2>&1
            rc=\$?
            [ \$rc -eq 0 ] && break
            n=\$((n+1))
            echo "[guardian] vdiclient exited rc=\$rc, restart \$n/10" >> ${KIOSK_HOME}/vdiclient.log
            sleep 5
          done
        ) &
    fi
fi
EOF
chmod 644 /etc/X11/Xsession.d/95vdiclient-autostart

# 直接进 VM 的 .xinitrc: lightdm+openbox 不会读它, 但手动 startx 时会用; 同时覆盖 startx 模式的降级链
cat > "${KIOSK_HOME}/.xinitrc" <<EOF
#!/bin/sh
exec ${VENV_PY} ${CORE_DIR}/vdiclient.py --config_location ${CONFIG_FILE}
EOF
chown "${KIOSK_USER}:${KIOSK_USER}" "${KIOSK_HOME}/.xinitrc"
chmod +x "${KIOSK_HOME}/.xinitrc"
sed -i 's/\r$//' "${KIOSK_HOME}/.xinitrc" 2>/dev/null || true

# lightdm+openbox 下没有桌面图标层, 清掉 startx 模式留下的图标避免误解
rm -f "${KIOSK_HOME}/桌面/教学桌面.desktop" "${KIOSK_HOME}/Desktop/教学桌面.desktop" 2>/dev/null || true
# 清掉 startx 模式在 tty1 上的自动 startx, 避免与 lightdm 抢 X
if [ -f "${KIOSK_HOME}/.bash_profile" ] && \
   grep -qE '(^|[[:space:]/])startx([[:space:]]|$)' "${KIOSK_HOME}/.bash_profile" 2>/dev/null; then
    mv -f "${KIOSK_HOME}/.bash_profile" "${KIOSK_HOME}/.bash_profile.startx.bak" 2>/dev/null \
        || rm -f "${KIOSK_HOME}/.bash_profile" 2>/dev/null || true
    ok "已停用 tty1 自动 startx(避免与 lightdm 冲突)" "tty1 auto-startx disabled (avoids clashing with lightdm)"
fi
systemctl enable lightdm 2>/dev/null || true
ok "开机自启完成 (lightdm 自动登录 + 直接进 VM, 用户/user: ${KIOSK_USER})" \
   "Boot autostart done (lightdm autologin, straight into the VM)"

else
# ========== 模式 B: getty 自登录 -> startx 桌面 -> 图标/vdi 进虚拟机 ==========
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

# 2) tty1 登录后自动 startx(失败熔断 + 45s 看门狗: 桌面卡死时杀 X 回终端) / auto startx with breaker + watchdog
cat > "${KIOSK_HOME}/.bash_profile" <<EOF
# PVE-VDIClient kiosk (deploy_kiosk.sh, startx mode)
# 保留用户环境(PATH 等), 避免只读 .bash_profile 而丢掉 ~/.profile
[ -f "\$HOME/.profile" ] && . "\$HOME/.profile"
if [ -z "\$DISPLAY" ] && [ "\$(tty 2>/dev/null)" = "/dev/tty1" ] && command -v startx >/dev/null 2>&1; then
    _failfile="\$HOME/.startx-fail"
    _n=\$(cat "\$_failfile" 2>/dev/null || echo 0)
    if [ "\${_n:-0}" -ge 3 ] 2>/dev/null; then
        echo ""
        echo "startx 已连续失败 \${_n} 次, 停止自动启动, 停在文本终端"
        echo "startx failed \${_n} times; auto-start disabled, staying in text console"
        echo "看日志/read log: cat ~/xinit.log  修复后/fix then: rm -f ~/.startx-fail && startx"
    else
        [ -w /tmp ] && rm -f /tmp/.X0-lock 2>/dev/null
        [ -f "\$HOME/.Xauthority" ] && chmod 600 "\$HOME/.Xauthority" 2>/dev/null
        # 看门狗: X 起来后 45 秒内没有窗口管理器/终端 = 桌面卡死(黑屏+光标+键盘无响应)
        # 这时 startx 不会自己返回, 熔断永远不触发 -> 主动杀 X 把终端还给人
        startx &
        _sxpid=\$!
        (
            _i=0
            while [ \$_i -lt 45 ]; do
                if pgrep -x xfwm4 >/dev/null 2>&1 || pgrep -x openbox >/dev/null 2>&1 \
                   || pgrep -x xterm >/dev/null 2>&1 || pgrep -x icewm >/dev/null 2>&1; then
                    exit 0
                fi
                sleep 1
                _i=\$((_i + 1))
            done
            echo "[watchdog] no window manager after 45s -> killing X" >> "\$HOME/xinit.log"
            pkill -x Xorg 2>/dev/null || true
        ) &
        wait \$_sxpid
        _rc=\$?
        if [ "\$_rc" -ne 0 ]; then
            echo \$((_n + 1)) > "\$_failfile" 2>/dev/null
        else
            rm -f "\$_failfile" 2>/dev/null
        fi
        sleep 3
    fi
fi
EOF
chown "${KIOSK_USER}:${KIOSK_USER}" "${KIOSK_HOME}/.bash_profile"

# 3) 终端欢迎提示 + 输入 vdi 连接 / shell banner, type vdi to connect
cat > "${KIOSK_HOME}/.vdi-shellrc" <<'SHELLRC'
# PVE-VDIClient kiosk shell (deploy_kiosk.sh, startx mode)
export PS1='\n[\u@\h] 输入 vdi 连接虚拟机 / type vdi to enter the VM\n\$ '
echo ""
echo "=================================================="
echo "  PVE VDI 瘦客户机 / Thin Client"
echo "  Click [Teaching Desktop] on the desktop / 点击桌面图标 进入虚拟机"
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
CORE_DIR="${CORE_DIR}"
CFG="${CONFIG_FILE}"
[ -x "\$VENV_PY" ] || { echo "venv 缺失/venv missing: \$VENV_PY" >&2; exit 1; }
WD_PID=""
if ! pgrep -f 'poweroff_watchdog\\.py' >/dev/null 2>&1; then
    "\$VENV_PY" "\$CORE_DIR/poweroff_watchdog.py" --config_location "\$CFG" \\
        >> "\$HOME/watchdog.log" 2>&1 &
    WD_PID=\$!
fi
"\$VENV_PY" "\$CORE_DIR/vdiclient.py" --config_location "\$CFG"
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
# 图标以仓库文件为准(可直接改 teaching-desktop.svg), 仓库缺失时才用内置内容
# icon comes from the repo file; built-in copy is only a fallback
SVG_SRC="${LINUX_DIR}/teaching-desktop.svg"
if [ -f "${SVG_SRC}" ]; then
    cp -f "${SVG_SRC}" "${ICON_FILE}"
    ok "图标已从仓库拷贝/copied from repo: ${SVG_SRC}" "icon copied from repo file"
else
    warn "仓库缺少 teaching-desktop.svg, 使用内置图标" "repo svg missing, using built-in"
cat > "${ICON_FILE}" <<'SVGEOF'
<svg xmlns="http://www.w3.org/2000/svg" width="128" height="128" viewBox="0 0 128 128">
  <rect x="3" y="3" width="122" height="122" rx="26" fill="#5B6C6A"/>
  <rect x="17" y="25" width="94" height="61" rx="9" fill="#EDEAE3"/>
  <path d="M76 48 L94 58 L76 68 Z" fill="#7FA88F"/>
</svg>
SVGEOF
fi

DESK_SRC="${LINUX_DIR}/教学桌面.desktop"
if [ -f "${DESK_SRC}" ]; then
    cp -f "${DESK_SRC}" "${DESK_FILE}"
    # 强制指向实际安装路径(模板改过 Icon/Exec 也能对齐)
    sed -i "s|^Icon=.*|Icon=${ICON_FILE}|" "${DESK_FILE}" 2>/dev/null || true
    sed -i "s|^Exec=.*|Exec=/usr/local/bin/vdi|" "${DESK_FILE}" 2>/dev/null || true
    ok "启动器已从仓库拷贝/launcher copied from repo" "launcher copied from repo file"
else
    warn "仓库缺少 教学桌面.desktop, 使用内置内容" "repo desktop file missing, using built-in"
cat > "${DESK_FILE}" <<EOF
[Desktop Entry]
Type=Application
Version=1.0
Name=教学桌面
Name[en]=Teaching Desktop
Comment=点击连接 PVE 虚拟机 / Click to connect to the PVE VM
Exec=/usr/local/bin/vdi
Icon=${ICON_FILE}
Terminal=false
StartupNotify=true
Categories=Education;Network;
EOF
fi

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

# Xfce 默认不显示桌面图标(/desktop-icons/style=0), 写入 channel 配置让会话启动即显示
# Xfce hides desktop icons by default; seed the channel so the launcher is visible
XFCE_CFG="${KIOSK_HOME}/.config/xfce4/xfconf/xfce-perchannel-xml"
if command -v xfconf-query >/dev/null 2>&1 || [ -d "${KIOSK_HOME}/.config/xfce4" ]; then
    install -d "${XFCE_CFG}" 2>/dev/null || true
    if [ ! -f "${XFCE_CFG}/xfce4-desktop.xml" ]; then
        cat > "${XFCE_CFG}/xfce4-desktop.xml" <<'XFCEOF'
<?xml version="1.0" encoding="UTF-8"?>
<channel name="xfce4-desktop" version="1.0">
  <property name="desktop-icons" type="empty">
    <property name="style" type="int" value="2"/>
    <property name="icon-size" type="int" value="48"/>
    <property name="file-icons" type="empty">
      <property name="show-home" type="bool" value="false"/>
      <property name="show-filesystem" type="bool" value="false"/>
      <property name="show-removable" type="bool" value="false"/>
      <property name="show-trash" type="bool" value="false"/>
    </property>
  </property>
</channel>
XFCEOF
        chown -R "${KIOSK_USER}:${KIOSK_USER}" "${KIOSK_HOME}/.config/xfce4" 2>/dev/null || true
        ok "Xfce 桌面图标已开启/style=2" "Xfce desktop icons enabled (style=2)"
    else
        say "Xfce 已有桌面配置, 保留不动(运行时由 xfconf-query 校正)" \
            "existing xfce config kept; corrected at runtime by xfconf-query"
    fi
fi

# 5) .xinitrc: 逐级尝试桌面, 全失败则降级为图标层+终端 —— 绝不留在黑屏+鼠标
#    踩过的坑:
#      a) exec /etc/X11/Xsession 会替换进程, Xsession 失败后进程即结束, 降级逻辑永远不执行
#      b) 从未装过显示管理器的机器上 /etc/X11/Xsession 找不到 session-manager, 直接退出
#      c) .Xauthority 权限错、/tmp/.X0-lock 残留都会让客户端连不上 X(看起来就是黑屏+鼠标)
cat > "${KIOSK_HOME}/.xinitrc" <<'XINITEOF'
#!/bin/sh
# PVE-VDIClient STARTX kiosk (deploy_kiosk.sh, startx mode)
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

# Xfce 默认 /desktop-icons/style=0 不显示桌面图标: 会话起来后校正一次(带日志)
# Xfce hides desktop icons by default; fix it once the session is up
(
    n=0
    while [ $n -lt 15 ]; do
        if command -v xfconf-query >/dev/null 2>&1 && xfconf-query -c xfce4-desktop -l >/dev/null 2>&1; then
            xfconf-query -c xfce4-desktop -p /desktop-icons/style -n -t int -s 2 2>/dev/null \
                || xfconf-query -c xfce4-desktop -p /desktop-icons/style -s 2 2>/dev/null || true
            xfconf-query -c xfce4-desktop -p /desktop-icons/icon-size -n -t int -s 48 2>/dev/null || true
            echo "xfce desktop icons: style=2 applied"
            break
        fi
        n=$((n+1))
        sleep 1
    done
) >>"$LOG" 2>&1 &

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
_xf='WenQuanYi Zen Hei Mono'
if ! fc-list 2>/dev/null | grep -qi 'WenQuanYi'; then _xf='Monospace'; fi
exec xterm -fa "$_xf" -fs 14 -bg black -fg '#7EE787' -geometry 96x22-0-0 \
    -e bash --rcfile "$HOME/.vdi-shellrc" -i
XINITEOF
chown "${KIOSK_USER}:${KIOSK_USER}" "${KIOSK_HOME}/.xinitrc"
chmod +x "${KIOSK_HOME}/.xinitrc"
# 防 CRLF 污染: shebang 若变 "#!/bin/sh\r" 会直接执行失败
sed -i 's/\r$//' "${KIOSK_HOME}/.xinitrc" 2>/dev/null || true
ok "开机自启完成 (getty 自登录 + startx + 桌面图标/手动 vdi, 用户/user: ${KIOSK_USER})" \
   "Boot autostart configured (getty autologin + startx; desktop icon or manual vdi)"
fi   # end of mode branch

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
# 自检逻辑集中在 selfcheck.sh, 与部署模式无关的部分两模式共用
say "开始部署自检..." "Running post-deploy self-check..."
if [ -f "${LINUX_DIR}/selfcheck.sh" ]; then
    SELFCHECK_MODE="${MODE}" SELFCHECK_CONFIG="${CONFIG_FILE}" SELFCHECK_USER="${KIOSK_USER}" \
        bash "${LINUX_DIR}/selfcheck.sh" \
        || die "自检未通过, 按上面 fix 提示处理后重跑本脚本" \
               "Self-check failed; apply the fixes above and re-run"
else
    warn "缺少 ${LINUX_DIR}/selfcheck.sh, 跳过自检" "selfcheck.sh missing, self-check skipped"
fi

# ---------- 9. 完成提示 / final hints ----------
echo ""
echo "============================================================"
echo -e " ${C_G}部署完成 / DEPLOY DONE${C_N}"
echo "------------------------------------------------------------"
echo " 1. 手动测试/test:"
echo "    ${VENV_PY} ${CORE_DIR}/vdiclient.py --config_location ${CONFIG_FILE}"
echo " 2. 重启生效/reboot:"
if [ "${MODE}" = "lightdm" ]; then
echo "    sudo reboot   (lightdm autologin, straight into the VM) / lightdm 自动登录直接进虚拟机"
echo "    After reboot: autologin then straight into the VM"
else
echo "    sudo reboot   (no lightdm: tty1 autologin then startx desktop) / 无 lightdm 进 startx 桌面"
echo "    After reboot double-click [Teaching Desktop] to connect / 重启后双击桌面图标连接虚拟机"
echo "    After reboot: double-click the [Teaching Desktop] icon"
echo "    图标/icon: ${DESK_FILE}"
echo "    No desktop: fallback to a terminal, type vdi / 无桌面时降级为终端输入 vdi"
fi
echo " 3. USB 插入即用前提/PnP USB prerequisite (PVE 网页):"
echo "    VM Hardware -> Add -> USB Device -> tick usb3 / VM 硬件->添加->USB 设备->勾选 usb3"
echo " 4. Windows 断开设置/windows disconnect setup:"
echo "    copy disconnect_key + disconnect.bat to the Windows user profile, double-click / 拷到 Windows 用户目录双击"
echo "    ${KSSH_DIR}/windows-disconnect-setup.txt"
echo " 5. Linux/deepin 客户机 VM 注意事项/deepin VM notes:"
echo "    VM display must be SPICE(qxl); install guest agent inside the VM / VM 显示器须 SPICE(qxl) 并装 agent"
echo "      sudo apt install qemu-guest-agent spice-vdagent && 重启/reboot"
echo "    点我关机.sh is re-pushed on every connect (no baseline needed) / 每次连接自动重推, 无需存基线"
echo "    double-click 点我关机.sh: bilingual 10s countdown, ESC cancels / 双击后读秒10秒, ESC 取消"
echo "    Note: remote-viewer exit (kiosk link down) also starts the countdown / 会话断开同样触发读秒"
echo " 6. 客户端日志/client log:"
echo "    tail -50 ${KIOSK_HOME}/vdiclient.log"
echo " 7. 图形会话日志/graphical session log (黑屏先看这个):"
echo "    sudo cat ${KIOSK_HOME}/xinit.log   (root 下不要用 ~/xinit.log)"
echo "    Switch to a text console: Ctrl+Alt+F3 -> login ${KIOSK_USER} -> read log; kill X: pkill Xorg"
echo "============================================================"
