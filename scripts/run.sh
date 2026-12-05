#!/bin/sh
# Boots the latest workerd-os release in QEMU:
#   curl -fsSL https://workerd-os.pages.dev/run.sh | sh
# Without WORKERD_OS_BUCKET it serves examples/hello from a local versitygw container.
# With it, every WORKERD_* and AWS_* variable in the environment becomes the node's workerd.env.
set -eu

repo=https://github.com/yawnt/workerd-os
iso=workerd-os-x86_64.iso
s3=workerd-os-versitygw
versitygw=docker.io/versity/versitygw:v1.11.0@sha256:8319a530d08d537426e2f855bae5280709795dc73a3f0c347973ef915d6343c5

need() {
  command -v "$1" >/dev/null 2>&1 || { echo "run.sh: $1 is required" >&2; exit 1; }
}

cleanup() {
  rm -rf "$tmp"
  [ -z "${WORKERD_OS_BUCKET:-}" ] && docker rm -f "$s3" >/dev/null 2>&1 || true
}

main() {
  need qemu-system-x86_64
  [ -n "${WORKERD_OS_BUCKET:-}" ] || need docker

  if [ -f "$iso" ]; then
    echo "==> Using ./$iso (delete it to download the latest release)"
  else
    echo "==> Downloading ./$iso"
    curl -fL# -o "$iso.part" "$repo/releases/latest/download/$iso"
    mv "$iso.part" "$iso"
  fi

  umask 077
  tmp=$(mktemp -d)
  trap cleanup EXIT
  trap 'exit 1' HUP INT TERM

  if [ -z "${WORKERD_OS_BUCKET:-}" ]; then
    echo "==> Serving examples/ over S3 on 127.0.0.1:7070"
    docker rm -f "$s3" >/dev/null 2>&1 || true
    docker create --name "$s3" -p 127.0.0.1:7070:7070 "$versitygw" \
      --access demo --secret demo-secret posix /workerd-os-main/examples >/dev/null
    curl -fsSL "$repo/archive/refs/heads/main.tar.gz" | docker cp - "$s3:/"
    docker start "$s3" >/dev/null
    printf '%s\n' "io.systemd.credential:workerd.env=WORKERD_OS_BUCKET=s3://hello" \
      AWS_ENDPOINT_URL=http://10.0.2.2:7070 AWS_ACCESS_KEY_ID=demo AWS_SECRET_ACCESS_KEY=demo-secret >"$tmp/env"
  else
    { printf 'io.systemd.credential:workerd.env='; env | grep -E '^(WORKERD|AWS)_'; } >"$tmp/env"
  fi

  echo "==> Booting; http://127.0.0.1:8080 answers once workerd is up. Ctrl-A X quits."
  qemu-system-x86_64 -machine q35 -cpu max -m 1024 -nographic -cdrom "$iso" \
    -nic user,model=virtio-net-pci,hostfwd=tcp:127.0.0.1:8080-:80 \
    -smbios "type=11,path=$tmp/env" \
    -smbios type=11,value=io.systemd.credential:workerd.greeting=Hello </dev/tty
}

main "$@"
