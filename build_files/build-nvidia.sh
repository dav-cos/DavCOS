#!/usr/bin/env bash
set -euo pipefail

TARGET_IMAGE="${1:-localhost/davcos-nvidia}"
TAG="${2:-latest}"

: "${DAVCOS_MOK_KEY_FILE:?Set DAVCOS_MOK_KEY_FILE to the DavCOS Secure Boot private-key file}"
: "${DAVCOS_MOK_CERT_FILE:?Set DAVCOS_MOK_CERT_FILE to the matching public MOK.der file}"
[[ -r "$DAVCOS_MOK_KEY_FILE" ]] || { echo "Cannot read DAVCOS_MOK_KEY_FILE." >&2; exit 1; }
[[ -r "$DAVCOS_MOK_CERT_FILE" ]] || { echo "Cannot read DAVCOS_MOK_CERT_FILE." >&2; exit 1; }

podman build \
    --pull=missing \
    --file Containerfile.nvidia \
    --tag "$TARGET_IMAGE:$TAG" \
    --build-arg DAVCOS_VARIANT=nvidia \
    --secret "id=davcos-mok-key,src=$DAVCOS_MOK_KEY_FILE" \
    --secret "id=davcos-mok-cert,src=$DAVCOS_MOK_CERT_FILE" \
    .
