#!/bin/bash
# =============================================================
# deploy_kiosk.sh — PVE-VDIClient Debian 13 (Trixie) 交互式一键部署
# 用法(瘦客户机上仅需三步):
#   sudo apt install -y git
#   git clone https://github.com/Alanine-gH/PVE-VDIClient.git
#   cd PVE-VDIClient && sudo bash deploy_kiosk.sh
# 交互输入 6 项: PVE IP / 端口 / user / token_name / token_value / auto_vmid
# 其余全自动: 依赖安装、venv、多 pip 源自动切换、ini 生成、udev、开机自启
# 免交互: 全部用环境变量传入, 如
#   PVE_IP=10.64.31.211 PVE_PORT=8006 PVE_USER=root TOKEN_NAME=vdi \
#   TOKEN_VALUE=xxx AUTO_VMID=100 sudo bash deploy_kiosk.sh
# 幂等: 可重复运行, 已存在的配置不会被覆盖
# =============================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
UDEV_RULE="/etc/udev/rules.d/99-usb-redirect.rules"

# ---------- 颜色 ----------
C_G="\033[32m"; C_Y="\033[33m"; C_R="\033[31m"; C_B="\033[36m"; C_N="\033[0m"
say()  { echo -e "${C_B}[INFO]${C_N} $*"; }
ok()   { echo -e "${C_G}[ OK ]${C_N} $*"; }
warn() { echo -e "${C_Y}[WARN]${C_N} $*"; }
die()  { echo -e "${C_R}[FAIL]${C_N} $*" >&2; exit 1; }

# ---------- 0. root 检查 ----------
[ "$(id -u)" -eq 0 ] || die "请提权运行: sudo bash $0"

# ---------- 1. 定位/获取项目目录 ----------
if [ -f "${SCRIPT_DIR}/vdiclient.py" ]; then
    APP_DIR="${SCRIPT_DIR}"
    say "检测到脚本位于仓库内, 使用当前目录: ${APP_DIR}"
else
    APP_DIR="/opt/PVE-VDIClient"
    if [ -d "${APP_DIR}/.git" ]; then
        say "更新已有仓库 ${APP_DIR} ..."
        git -C "${APP_DIR}" pull --ff-only || warn "git pull 失败, 沿用现有代码"
    else
        say "克隆仓库到 ${APP_DIR} ..."
        rm -rf "${APP_DIR}"
        git clone https://github.com/Alanine-gH/PVE-VDIClient.git "${APP_DIR}" \
            || git clone https://gitee.com/AlanineKong/pve-vdiclient.git "${APP_DIR}" \
            || die "克隆失败, 请检查网络"
    fi
fi

# ---------- 2. 输入(已有配置自动读取, 免重输) ----------
ask() { # ask 变量名 提示语 默认值 是否必填
    local __var="$1" __msg="$2" __def="${3:-}" __req="${4:-y}" __in=""
    if [ -n "${!__var:-}" ]; then           # 环境变量已给值 -> 跳过提问
        eval "__val=\"\${${__var}}\""
        ok "${__msg} = ${__val} (来自环境变量)"
        return 0
    fi
    while :; do
        if [ -n "$__def" ]; then
            read -r -p "$(echo -e "${C_B}?${C_N} ${__msg} [${__def}]: ")" __in
            __in="${__in:-$__def}"
        else
            read -r -p "$(echo -e "${C_B}?${C_N} ${__msg}: ")" __in
        fi
        if [ -z "$__in" ] && [ "$__req" = "y" ]; then warn "该项必填, 请重新输入"; continue; fi
        printf -v "$__var" '%s' "$__in"
        break
    done
}

CONFIG_FILE="${APP_DIR}/vdiclient.ini"
CONFIG_EXISTS=""
if [ -f "${CONFIG_FILE}" ] && [ -z "${PVE_IP:-}" ]; then
    say "检测到已有配置 ${CONFIG_FILE}, 自动读取连接参数..."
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
        ok "读取成功: ${PVE_IP}:${PVE_PORT} backend=${PVE_BACKEND} user=${PVE_USER} token=$([[ -n ${TOKEN_NAME} ]] && echo 已配置 || echo 未配置) vmid=${AUTO_VMID}"
        CONFIG_EXISTS=1
    else
        warn "配置读取失败, 转为交互输入"
    fi
fi
if [ ! "${CONFIG_EXISTS}" ]; then
    echo ""
    echo "=============================================="
    echo "  请输入 PVE 连接信息 (回车 = 使用默认值)"
    echo "=============================================="
    ask PVE_IP      "PVE 节点 IP/域名"
    ask PVE_PORT    "PVE 端口"                "8006" "y"
    ask PVE_BACKEND "认证后端 pam=系统用户 / pve=PVE内置" "pam" "y"
    ask PVE_USER    "用户名(只填用户名部分!)"  "root" "y"
    ask TOKEN_NAME  "API Token 名称(留空=弹窗手动输密码)"  ""  "n"
    ask TOKEN_VALUE "API Token 密钥"          ""  "n"
    ask AUTO_VMID   "开机自动连接的 VMID"      ""  "y"
    echo ""
fi
# 校验
[[ "$PVE_PORT" =~ ^[0-9]+$ ]]      || die "端口必须是数字: $PVE_PORT"
[[ "$AUTO_VMID" =~ ^[0-9]+$ ]]     || die "VMID 必须是数字: $AUTO_VMID"
if [ -z "$TOKEN_NAME" ] || [ -z "$TOKEN_VALUE" ]; then
    warn "未填 Token: 每次开机需要手动输入密码, 无法无人值守; 建议回到 PVE 创建 API Token 后重跑"
fi

# ---------- 3. 系统依赖 ----------
say "安装系统依赖 (apt)..."
export DEBIAN_FRONTEND=noninteractive
apt update -qq
apt install -y -qq git python3 python3-venv python3-pip python3-tk \
    virt-viewer lightdm lightdm-gtk-greeter xserver-xorg x11-xserver-utils \
    openbox curl \
    || die "apt 安装失败"

# ---------- 4. Python 虚拟环境 + 多 pip 源自动切换 ----------
VENV_PY="${APP_DIR}/venv/bin/python"
say "创建/复用虚拟环境 ${APP_DIR}/venv ..."
[ -x "${VENV_PY}" ] || python3 -m venv "${APP_DIR}/venv"
"${VENV_PY}" -m pip install --upgrade pip -q || true

say "安装 Python 依赖 (自动切换国内 pip 源)..."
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
    say "  尝试源: ${M}"
    if "${VENV_PY}" -m pip install -r "${APP_DIR}/requirements.txt" \
         -i "${M}" --timeout 15 --retries 2 -q; then
        PIP_OK="${M}"; break
    fi
    warn "  该源失败, 切换下一个"
done
[ -n "${PIP_OK}" ] || die "所有 pip 源均失败, 请检查网络后重跑"
ok "依赖安装成功 (源: ${PIP_OK})"

# ---------- 5. 生成 vdiclient.ini (保持原生 ini 结构, 仅替换输入值) ----------
CONFIG_FILE="${APP_DIR}/vdiclient.ini"
# 校验现有 ini 是否可解析(防止空文件/损坏文件导致客户端无法启动)
INI_VALID=0
if [ -f "${CONFIG_FILE}" ]; then
    python3 - "${CONFIG_FILE}" <<'PYEOF' && INI_VALID=1
import sys, configparser
cp = configparser.ConfigParser(delimiters='=')
cp.read(sys.argv[1])
sys.exit(0 if cp.sections() else 1)
PYEOF
    if [ "${INI_VALID}" != "1" ]; then
        warn "现有 ${CONFIG_FILE} 无可解析内容(空/损坏), 已备份为 .broken 并重新生成"
        cp -p "${CONFIG_FILE}" "${CONFIG_FILE}.broken.$(date +%s)"
        rm -f "${CONFIG_FILE}"
    fi
fi
if [ -f "${CONFIG_FILE}" ]; then
    warn "${CONFIG_FILE} 已存在, 跳过生成(不覆盖)。如需重新生成请先删除该文件"
else
    say "生成配置文件 ${CONFIG_FILE} ..."
    cat > "${CONFIG_FILE}" <<EOF
[General]
# 窗口标题
title = VDI Client
# 主题: system / light / dark
theme = dark
# 程序图标
icon = vdiicon.ico
# 窗口 Logo
logo = vdiclient.png
# Kiosk 模式: 隐藏关闭按钮, 瘦客户机建议 True
kiosk = True
# 全屏
fullscreen = True
# remote-viewer 是否 Kiosk 启动; 调试时改 False 可退出全屏
viewer_kiosk = True
# 连接前显示 SPICE ini (排查 USB 参数时改 True)
inidebug = False
# 显示的客户机类型: both / lxc / qemu
guest_type = both
# VM 列表分页大小
page_size = 10
# 无操作登出超时(分钟), 注释=不超时
#timeout = 15

[Hosts.PVE]
# PVE 节点列表, JSON 格式 'IP': 端口, 注意保持缩进
hostpool = {
               "${PVE_IP}" : ${PVE_PORT}
           }
# 认证后端: pam=系统用户 / pve=PVE内置用户
auth_backend = ${PVE_BACKEND}
# 2FA TOTP (无人值守必须 false)
auth_totp = false
# 自签名证书环境必须 false
tls_verify = false
# 用户名(只填用户名部分, 代码自动拼接 user@auth_backend)
user = ${PVE_USER}
# API Token (同时填写后单集群自动登录, 实现无人值守)
token_name = ${TOKEN_NAME}
# API Token 密钥
token_value = ${TOKEN_VALUE}
# 开机自动连接的虚拟机 ID
auto_vmid = ${AUTO_VMID}

# SPICE 代理改写(仅当连接卡住时启用): 左边填 PVE 实际返回的 proxy 值
# 排查方法: inidebug = True 连一次, 读出 proxy= 后面的字符串
#[SpiceProxyRedirect]
#pve1.example.com:3128 = ${PVE_IP}:3128

# USB 重定向参数(传入 remote-viewer 连接文件, true 自动转为 1)
[AdditionalParameters]
enable-usbredir = true
enable-usb-autoshare = true
EOF
    ok "配置文件已生成"
fi
chmod 600 "${CONFIG_FILE}"
ok "配置文件权限已收紧 (600)"

# ---------- 5.5 自动探测 SPICE Proxy 并写入重写规则 ----------
# PVE 返回的 vv 文件里 proxy= 是节点主机名, 瘦客户机解析不了会导致
# remote-viewer 报"无法连接到图形服务器"; 这里直接调 API 拿到真实值自动改写
if [ -n "${TOKEN_NAME}" ] && [ -n "${TOKEN_VALUE}" ]; then
    say "自动探测 SPICE Proxy (调 PVE API)..."
    PROBE_INFO=$(python3 - "${PVE_IP}" "${PVE_PORT}" "${PVE_USER}" "${PVE_BACKEND}" \
        "${TOKEN_NAME}" "${TOKEN_VALUE}" "${AUTO_VMID}" <<'PYEOF'
import sys, json, ssl, urllib.request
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
            sys.exit(f"PVE API 401 认证失败: 检查 user/{backend}/{tname}/token_value 是否与 PVE 中创建的一致")
        if e.code == 403:
            sys.exit(f"PVE API 403 权限不足: Token 勾了特权分离或 root@pam 未授权(PVEAuditor)")
        sys.exit(f"PVE API 错误 {e.code}: {e.reason}")
node = req("/api2/json/nodes")[0]["node"]
d = req(f"/api2/json/nodes/{node}/qemu/{vmid}/spiceproxy", post=True)
proxy = d.get("proxy", "").replace("http://", "")
print(f"{node}|{proxy}|{d.get('host','')}|{d.get('port','')}|{d.get('tls-port','')}")
PYEOF
    ) || PROBE_INFO=""
    if [ -z "${PROBE_INFO}" ]; then
        warn "PVE API 探测失败(Token 无权限/值错误或网络不通), 跳过自动改写"
    else
        IFS='|' read -r NODE SPICE_PROXY VV_HOST VV_PORT VV_TLSPORT <<< "${PROBE_INFO}"
        say "节点=${NODE} host=${VV_HOST} port=${VV_PORT} tls-port=${VV_TLSPORT} proxy=${SPICE_PROXY}"
        if [ -z "${SPICE_PROXY}" ]; then
            warn "PVE 未返回 proxy 字段, 跳过改写"
        else
            python3 - "${CONFIG_FILE}" "${SPICE_PROXY}" "${PVE_IP}" <<'PYEOF'
import sys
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
import os, shutil
shutil.copy2(path, path + '.bak')
tmp = path + '.tmp'
with open(tmp, 'w') as f:
    f.write('\n'.join(out) + '\n')
os.replace(tmp, path)
print('  自动写入: [SpiceProxyRedirect]', rule)
PYEOF
            ok "SPICE Proxy 已自动改写: ${SPICE_PROXY} -> ${PVE_IP}:3128"
        fi
    fi
else
    warn "未配置 Token, 跳过 Proxy 自动探测; 连接报'无法连接到图形服务器'时再重跑本脚本"
fi

# ---------- 6. USB udev 规则 ----------
say "配置 USB 设备访问权限..."
cat > "${UDEV_RULE}" <<'EOF'
# PVE-VDIClient USB 重定向: 允许普通用户访问 usb 设备节点
SUBSYSTEM=="usb", MODE="0666"
SUBSYSTEM=="usb_device", MODE="0666"
EOF
udevadm control --reload-rules
udevadm trigger || true
ok "udev 规则已写入 ${UDEV_RULE}"
warn "MODE=0666 允许本机所有用户读写所有 USB 设备(瘦客户机场景可接受)"

# ---------- 7. 开机自启 (lightdm 自动登录 + 桌面自启 + .xinitrc 兜底) ----------
say "配置开机自启..."
if [ -n "${KIOSK_USER:-}" ]; then
    ok "Kiosk 用户 = ${KIOSK_USER} (环境变量)"
else
    ask KIOSK_USER "运行 Kiosk 的普通用户名(回车=自动创建 kiosk 用户)" "" "n"
fi
# root 无法自动登录, 自动改用/创建专用 kiosk 用户
if [ -z "${KIOSK_USER}" ] || [ "${KIOSK_USER}" = "root" ]; then
    KIOSK_USER="kiosk"
    warn "root 不能作为自动登录用户, 已自动改用 kiosk"
fi
if ! id "${KIOSK_USER}" &>/dev/null; then
    say "创建用户 ${KIOSK_USER} (自动登录无需密码)..."
    useradd -m -s /bin/bash "${KIOSK_USER}"
fi
KIOSK_HOME="$(getent passwd "${KIOSK_USER}" | cut -d: -f6)"
[ -n "${KIOSK_HOME}" ] && [ -d "${KIOSK_HOME}" ] || die "用户 ${KIOSK_USER} 创建失败"

# 7a. lightdm 自动登录 (固定 openbox 会话: 裸机也有可登录的 X session, 不依赖任何 DE)
mkdir -p /etc/lightdm/lightdm.conf.d
cat > /etc/lightdm/lightdm.conf.d/50-autologin.conf <<EOF
[Seat:*]
autologin-user=${KIOSK_USER}
autologin-user-timeout=0
user-session=openbox
autologin-session=openbox
EOF
# 7b. autologin 组
groupadd -f autologin 2>/dev/null || true
usermod -aG autologin "${KIOSK_USER}"
# 7c. Xsession.d 自启动钩子: 任何 X 会话(openbox/DE)都会执行, 不依赖桌面环境的 autostart
#     替代旧的 ~/.config/autostart 方案(裸 lightdm 无 DE 时该机制不生效)
rm -f "${KIOSK_HOME}/.config/autostart/vdiclient-kiosk.desktop" 2>/dev/null || true
cat > /etc/X11/Xsession.d/95vdiclient-autostart <<EOF
# PVE-VDIClient kiosk autostart (deploy_kiosk.sh 生成)
if [ -x "${VENV_PY}" ] && ! pgrep -f 'vdiclient\.py' >/dev/null 2>&1; then
    (${VENV_PY} ${APP_DIR}/vdiclient.py --config_location ${CONFIG_FILE} \\
        >> ${KIOSK_HOME}/vdiclient.log 2>&1) &
fi
EOF
chmod 644 /etc/X11/Xsession.d/95vdiclient-autostart
# 7d. .xinitrc (startx 兜底, 与 lightdm 路径无关)
cat > "${KIOSK_HOME}/.xinitrc" <<EOF
#!/bin/sh
exec ${VENV_PY} ${APP_DIR}/vdiclient.py --config_location ${CONFIG_FILE}
EOF
chown "${KIOSK_USER}:${KIOSK_USER}" "${KIOSK_HOME}/.xinitrc"
chmod +x "${KIOSK_HOME}/.xinitrc"
ok "开机自启配置完成 (openbox 会话 + Xsession.d 钩子, 用户: ${KIOSK_USER})"

# ---------- 8. 完成提示 ----------
echo ""
echo "============================================================"
echo -e " ${C_G}部署完成!${C_N} 剩余步骤:"
echo "------------------------------------------------------------"
echo " 1. 手动验证 (可选但强烈建议):"
echo "    sudo -u ${KIOSK_USER} ${VENV_PY} ${APP_DIR}/vdiclient.py \\"
echo "        --config_location ${CONFIG_FILE}"
echo " 2. 重启生效:"
echo "    sudo systemctl restart lightdm   或   sudo reboot"
echo " 3. U 盘测试: 插入后 Windows 虚拟机内应直接出现设备;"
echo "    ls -l /dev/bus/usb/*/* 应显示 rw-rw-rw-"
echo " 4. 如仍有问题, 重跑本脚本即可(SProxy 会自动重新探测);"
echo "    客户端日志: tail -50 /home/${KIOSK_USER}/vdiclient.log"
echo "============================================================"
