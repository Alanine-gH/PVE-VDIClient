#!/bin/bash
# SdmuDesk Linux 一键引导安装脚本 / One-command bootstrap installer
# 用法 / Usage:
#   curl -fsSL https://gitee.com/AlanineKong/pve-vdiclient/raw/main/install.sh | sudo bash
#   wget -qO-  https://gitee.com/AlanineKong/pve-vdiclient/raw/main/install.sh | sudo bash
set -euo pipefail

GITEE_BASE="https://gitee.com/AlanineKong/pve-vdiclient/raw/main/linux"
GITHUB_BASE="https://raw.githubusercontent.com/Alanine-gH/PVE-VDIClient/main/linux"
RUN_NAME="SdmuDesk-Linux-Setup.run"

SCRIPT_DIR=""
if [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ]; then
    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fi

TMP_DIR=""
cleanup() {
    [ -n "${TMP_DIR}" ] && [ -d "${TMP_DIR}" ] && rm -rf -- "${TMP_DIR}"
}
trap cleanup EXIT

fetch_file() {
    local url="$1" out="$2"
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --connect-timeout 15 --max-time 120 -o "$out" "$url"
    elif command -v wget >/dev/null 2>&1; then
        wget -q --timeout=15 -O "$out" "$url"
    else
        echo "[FAIL] 需要 curl 或 wget / curl or wget is required" >&2
        return 1
    fi
}

RUN_FILE=""
if [ -n "${SCRIPT_DIR}" ] && [ -f "${SCRIPT_DIR}/linux/${RUN_NAME}" ]; then
    RUN_FILE="${SCRIPT_DIR}/linux/${RUN_NAME}"
    echo "[INFO] 使用本地安装包 / Using local installer: ${RUN_FILE}"
else
    TMP_DIR="$(mktemp -d /tmp/sdmudesk-dl.XXXXXX)"
    RUN_FILE="${TMP_DIR}/${RUN_NAME}"
    SHA_FILE="${TMP_DIR}/${RUN_NAME}.sha256"

    echo "[INFO] 正在下载 ${RUN_NAME} ..."
    if fetch_file "${GITEE_BASE}/${RUN_NAME}" "${RUN_FILE}"; then
        fetch_file "${GITEE_BASE}/${RUN_NAME}.sha256" "${SHA_FILE}" 2>/dev/null || rm -f "${SHA_FILE}"
    else
        echo "[WARN] Gitee 下载失败，切换 GitHub ..."
        fetch_file "${GITHUB_BASE}/${RUN_NAME}" "${RUN_FILE}"
        fetch_file "${GITHUB_BASE}/${RUN_NAME}.sha256" "${SHA_FILE}" 2>/dev/null || rm -f "${SHA_FILE}"
    fi

    if [ -s "${SHA_FILE}" ] && command -v sha256sum >/dev/null 2>&1; then
        echo "[INFO] 校验 SHA256 ..."
        (cd "${TMP_DIR}" && sha256sum -c "${RUN_NAME}.sha256")
    fi
    chmod 755 "${RUN_FILE}"
fi

RUN_CMD=(bash "${RUN_FILE}")
if [ "$(id -u)" -ne 0 ]; then
    if command -v sudo >/dev/null 2>&1; then
        RUN_CMD=(sudo -- bash "${RUN_FILE}")
    else
        echo "[FAIL] 需要 root 权限，请切换 root 后重试 / root privileges required" >&2
        exit 1
    fi
fi

if [ -t 0 ]; then
    "${RUN_CMD[@]}"
elif [ -r /dev/tty ]; then
    "${RUN_CMD[@]}" </dev/tty
else
    "${RUN_CMD[@]}"
fi
