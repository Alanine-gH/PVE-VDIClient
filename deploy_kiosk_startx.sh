#!/bin/bash
# =============================================================
# deploy_kiosk_startx.sh — 兼容入口 / compatibility wrapper
# 真正的实现在 deploy_kiosk.sh (单一实现, 双模式), 本文件只做转发, 不再存放任何逻辑。
# The real implementation lives in deploy_kiosk.sh; this file only forwards.
# 用法 / usage:
#   sudo bash deploy_kiosk_startx.sh          # 等价于 deploy_kiosk.sh --mode=startx
#   sudo bash deploy_kiosk_startx.sh --mode=lightdm   # 仍按参数执行
# =============================================================
set -uo pipefail
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGET="${SELF_DIR}/deploy_kiosk.sh"
if [ ! -f "${TARGET}" ]; then
    echo "[FAIL] 找不到 ${TARGET} (本脚本只是转发壳, 需要同目录的 deploy_kiosk.sh)" >&2
    echo "       ${TARGET} not found; this wrapper needs deploy_kiosk.sh beside it" >&2
    exit 1
fi
# 若调用方没显式给 --mode, 默认 startx
_HAS_MODE=0
for _a in "$@"; do
    case "${_a}" in --mode=*) _HAS_MODE=1 ;; esac
done
if [ "${_HAS_MODE}" = "1" ]; then
    exec bash "${TARGET}" "$@"
else
    exec bash "${TARGET}" --mode=startx "$@"
fi
