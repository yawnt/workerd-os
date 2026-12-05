#!/usr/bin/env bash
# End-to-end verification of the standalone hybrid BIOS + UEFI workerd-os.iso in QEMU.
# Serves examples/ over S3 with versitygw, boots examples/hello from it, and tests all 4 boot paths
# + SMBIOS Type 11 credential injection:
#   1. BIOS CD-ROM (-cdrom)
#   2. UEFI CD-ROM (-cdrom + OVMF)
#   3. BIOS raw disk (-drive format=raw, proving bare-metal dd to USB/SSD)
#   4. UEFI raw disk (-drive format=raw + OVMF, proving bare-metal dd to USB/SSD)
#
# Usage: ./scripts/verify-iso.sh [path-or-https-url-to-workerd-os.iso]
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ISO_SRC="${1:-${ISO_PATH:-${ROOT_DIR}/dist/workerd-os-x86_64.iso}}"
HOST_PORT="${HOST_PORT:-18080}"
BOOT_TIMEOUT="${BOOT_TIMEOUT:-120}"
OVMF_CODE="${OVMF_CODE:-/opt/homebrew/share/qemu/edk2-x86_64-code.fd}"
VERSITYGW_IMAGE="${VERSITYGW_IMAGE:-docker.io/versity/versitygw@sha256:8319a530d08d537426e2f855bae5280709795dc73a3f0c347973ef915d6343c5}"
S3_PORT="${S3_PORT:-17070}"
SECRET_VAL="iso-smbios-secret-42"
EXPECTED_SHA="$(printf '%s' "${SECRET_VAL}" | shasum -a 256 | awk '{print $1}')"

TMPDIR="$(mktemp -d /tmp/workerd-os-iso-verify.XXXXXX)"
QPID=""
S3_NAME=""
cleanup() {
  [[ -n "${QPID}" ]] && kill -9 "${QPID}" >/dev/null 2>&1 || true
  [[ -n "${S3_NAME}" ]] && docker rm -f "${S3_NAME}" >/dev/null 2>&1 || true
  rm -rf "${TMPDIR}"
}
trap cleanup EXIT

if [[ "${ISO_SRC}" =~ ^https?:// ]]; then
  ISO_FILE="${TMPDIR}/workerd-os.iso"
  echo "==> Downloading ${ISO_SRC}..."
  curl -fsSL "${ISO_SRC}" -o "${ISO_FILE}"
else
  ISO_FILE="${ISO_SRC}"
fi

if [[ ! -f "${ISO_FILE}" ]]; then
  echo "FAIL: ISO not found at ${ISO_FILE}; run 'make build' first" >&2
  exit 1
fi
if [[ ! -f "${OVMF_CODE}" ]]; then
  echo "FAIL: OVMF firmware not found at ${OVMF_CODE}" >&2
  exit 1
fi

S3_NAME="workerd-os-s3-$$"
docker run -d --rm --name "${S3_NAME}" -p "127.0.0.1:${S3_PORT}:7070" -v "${ROOT_DIR}/examples:/examples:ro" \
  "${VERSITYGW_IMAGE}" --access demo --secret demo-secret posix --object-lock-mode local /examples >/dev/null
for _ in $(seq 1 40); do curl -s -o /dev/null "http://127.0.0.1:${S3_PORT}/" && break; sleep 0.25; done
curl -s -o /dev/null "http://127.0.0.1:${S3_PORT}/" || { echo "FAIL: versitygw did not start" >&2; exit 1; }

echo "==> Verifying ISO: ${ISO_FILE} ($(du -h "${ISO_FILE}" | awk '{print $1}'), sha256=$(shasum -a 256 "${ISO_FILE}" | awk '{print $1}'))"

run_case() {
  local name="$1" firmware="$2" media="$3" greeting="$4"
  local log_file="${TMPDIR}/${name}.log"
  local secret_b64
  secret_b64="$(printf '%s' "${SECRET_VAL}" | base64 | tr -d '\n')"

  local qemu_args=(
    -machine q35
    -cpu max
    -smp 2
    -m 1024
    -nographic
    -serial "file:${log_file}"
    -monitor none
    -smbios "type=11,value=io.systemd.credential:workerd.env=WORKERD_OS_BUCKET=s3://hello"$'\n'"AWS_ENDPOINT_URL=http://10.0.2.2:${S3_PORT}"
    -smbios "type=11,value=io.systemd.credential:workerd.aws-credentials=AWS_ACCESS_KEY_ID=demo"$'\n'"AWS_SECRET_ACCESS_KEY=demo-secret"
    -smbios "type=11,value=io.systemd.credential:workerd.greeting=${greeting}"
    -smbios "type=11,value=io.systemd.credential.binary:workerd.secret=${secret_b64}"
    -netdev "user,id=net0,ipv6=off,hostfwd=tcp:127.0.0.1:${HOST_PORT}-:80"
    -device virtio-net-pci,netdev=net0,romfile=
  )

  if [[ "${firmware}" == "uefi" ]]; then
    qemu_args+=(-drive "if=pflash,format=raw,readonly=on,file=${OVMF_CODE}")
  fi

  if [[ "${media}" == "cdrom" ]]; then
    qemu_args+=(-boot d -cdrom "${ISO_FILE}")
  else
    qemu_args+=(-drive "file=${ISO_FILE},format=raw,if=virtio,readonly=on")
  fi

  echo ""
  echo "==> [${name}] Booting QEMU (${firmware} / ${media}) with SMBIOS credentials..."
  local start_ts ready=0
  start_ts="$(date +%s)"
  qemu-system-x86_64 "${qemu_args[@]}" >/dev/null 2>&1 &
  QPID=$!

  while (( $(date +%s) - start_ts < BOOT_TIMEOUT )); do
    if ! kill -0 "${QPID}" >/dev/null 2>&1; then
      echo "FAIL [${name}]: QEMU exited unexpectedly" >&2
      tr -cd '\11\12\40-\176' < "${log_file}" | tail -n 60 >&2 || true
      exit 1
    fi
    if curl -fsS --max-time 2 "http://127.0.0.1:${HOST_PORT}/health" >/dev/null 2>&1; then
      ready=1
      break
    fi
    sleep 1
  done

  local elapsed=$(( $(date +%s) - start_ts ))
  if [[ "${ready}" -ne 1 ]]; then
    echo "FAIL [${name}]: workerd did not respond within ${BOOT_TIMEOUT}s" >&2
    tr -cd '\11\12\40-\176' < "${log_file}" | tail -n 80 >&2 || true
    exit 1
  fi

  local health creds do1 do2 https html
  health="$(curl -fsS "http://127.0.0.1:${HOST_PORT}/health")"
  creds="$(curl -fsS "http://127.0.0.1:${HOST_PORT}/creds")"
  do1="$(curl -fsS "http://127.0.0.1:${HOST_PORT}/do")"
  do2="$(curl -fsS "http://127.0.0.1:${HOST_PORT}/do")"
  https="$(curl -fsS "http://127.0.0.1:${HOST_PORT}/https")"
  html="$(curl -fsS "http://127.0.0.1:${HOST_PORT}/")"

  echo "  booted in ${elapsed}s"
  echo "  /health: ${health}"
  echo "  /creds:  ${creds}"
  echo "  /do:     ${do1} -> ${do2}"
  echo "  /https:  ${https}"

  echo "${health}" | grep -q '"ok":true'
  echo "${health}" | grep -q "\"greeting\":\"${greeting}\""
  echo "${creds}"  | grep -q "${EXPECTED_SHA}"
  echo "${do1}"    | grep -q '"count":1'
  echo "${do2}"    | grep -q '"count":2'
  echo "${https}"  | grep -q '"status":200'
  echo "${https}"  | grep -q 'Example Domain'
  echo "${html}"   | grep -q "${greeting}"

  kill -9 "${QPID}" >/dev/null 2>&1 || true
  wait "${QPID}" 2>/dev/null || true
  QPID=""
  echo "PASS [${name}] (${elapsed}s)"
}

run_case "bios-cdrom" "bios" "cdrom" "Booted-from-BIOS-CD"
run_case "uefi-cdrom" "uefi" "cdrom" "Booted-from-UEFI-CD"
run_case "bios-disk"  "bios" "disk"  "Booted-from-BIOS-Disk"
run_case "uefi-disk"  "uefi" "disk"  "Booted-from-UEFI-Disk"

echo ""
echo "==> ALL 4 HYBRID ISO BOOT MODES + SMBIOS CREDENTIAL CHECKS PASSED!"
