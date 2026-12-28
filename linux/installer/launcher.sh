#!/bin/bash
# SdmuDesk Linux Setup launcher (self-extracting)
# The real interactive installer and payload are appended after __SDMUDESK_PAYLOAD__.
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
    if command -v sudo >/dev/null 2>&1; then
        exec sudo -- bash "$0" "$@"
    fi
    echo "SdmuDesk Setup 需要 root 权限 / root privileges required." >&2
    echo "请用 root 运行 / run as root: $0" >&2
    exit 1
fi

SELF="$(readlink -f "$0")"
WORK="$(mktemp -d /tmp/sdmudesk-setup.XXXXXX)"
cleanup() {
    rm -rf -- "${WORK:-}"
}
trap cleanup EXIT

PAYLOAD_LINE="$(awk '/^__SDMUDESK_PAYLOAD__$/{print NR + 1; exit}' "$SELF")"
if [ -z "${PAYLOAD_LINE}" ]; then
    echo "安装包损坏：找不到 payload / corrupt installer: payload marker missing" >&2
    exit 1
fi

if ! tail -n +"${PAYLOAD_LINE}" "$SELF" | base64 -d | tar -xzf - -C "$WORK"; then
    echo "安装包解压失败 / failed to extract installer payload" >&2
    exit 1
fi

export SDMU_PAYLOAD="$WORK"
bash "$WORK/setup.sh"
exit $?
