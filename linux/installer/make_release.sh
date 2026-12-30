#!/bin/bash
# Build the single-file SdmuDesk Linux Setup .run from a Debian-12-built binary.
# Usage: bash linux/installer/make_release.sh <path-to-sdmudesk-binary> [version]
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "${HERE}/../.." && pwd)"
BIN="${1:-${ROOT}/linux/build/sdmudesk}"
VERSION="${2:-1.2.2}"
OUT="${ROOT}/linux/SdmuDesk-Linux-Setup.run"

[ -f "${BIN}" ] || { echo "binary not found: ${BIN}" >&2; exit 1; }
[ -f "${HERE}/setup.sh" ] || { echo "setup.sh not found" >&2; exit 1; }
[ -f "${HERE}/launcher.sh" ] || { echo "launcher.sh not found" >&2; exit 1; }
[ -f "${HERE}/restore.sh" ] || { echo "restore.sh not found" >&2; exit 1; }
[ -f "${HERE}/sdmudesk.png" ] || { echo "sdmudesk.png not found" >&2; exit 1; }
TMP="$(mktemp -d)"
trap 'rm -rf -- "${TMP}"' EXIT
mkdir -p "${TMP}/payload/targets"
cp "${BIN}" "${TMP}/payload/sdmudesk"
chmod 755 "${TMP}/payload/sdmudesk"
cp "${ROOT}/linux/targets/"*.ini "${TMP}/payload/targets/"
cp "${HERE}/setup.sh" "${TMP}/payload/setup.sh"
chmod 644 "${TMP}/payload/setup.sh"
cp "${HERE}/restore.sh" "${TMP}/payload/sdmudesk-restore"
chmod 755 "${TMP}/payload/sdmudesk-restore"
cp "${HERE}/sdmudesk.png" "${TMP}/payload/sdmudesk.png"
chmod 644 "${TMP}/payload/sdmudesk.png"
printf '%s\n' "${VERSION}" > "${TMP}/payload/VERSION"
tar -C "${TMP}/payload" -czf "${TMP}/payload.tar.gz" .
{
    cat "${HERE}/launcher.sh"
    printf '\n__SDMUDESK_PAYLOAD__\n'
    base64 -w 76 "${TMP}/payload.tar.gz"
} > "${OUT}"
chmod 755 "${OUT}"
echo "built ${OUT} (${VERSION}) $(stat -c%s "${OUT}") bytes"
(cd "${ROOT}/linux" && sha256sum "SdmuDesk-Linux-Setup.run" > "SdmuDesk-Linux-Setup.run.sha256")
cat "${OUT}.sha256"
