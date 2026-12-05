#!/usr/bin/env bash
# Pins every stagex/* image in the Containerfile to the current digest of its :latest tag.
# Rerun to pick up StageX security updates, then `make build && make verify` and commit the diff.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

names="$(grep -oE 'stagex/[a-z0-9-]+(:latest|@sha256:[0-9a-f]{64})' Containerfile | sed -E 's/[:@].*//' | sort -u)"
for name in ${names}; do
  digest="$(docker buildx imagetools inspect "${name}:latest" --format '{{json .Manifest}}' | jq -r .digest)"
  [[ "${digest}" =~ ^sha256:[0-9a-f]{64}$ ]] || { echo "FAIL: could not resolve ${name}:latest" >&2; exit 1; }
  sed -i.bak -E "s#${name}(:latest|@sha256:[0-9a-f]{64})#${name}@${digest}#g" Containerfile
  echo "${name}@${digest}"
done
rm -f Containerfile.bak
