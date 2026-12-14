#!/usr/bin/env bash
set -euo pipefail

TARGET_IMAGE="${1:-localhost/davcos-nvidia}"
TAG="${2:-latest}"

AKMODS_NVIDIA_IMAGE="$(./build_files/get-akmods-image.sh)"

podman build \
    --pull=missing \
    --file Containerfile.nvidia \
    --tag "${TARGET_IMAGE}:${TAG}" \
    --build-arg DAVCOS_VARIANT=nvidia \
    --build-arg "AKMODS_NVIDIA_IMAGE=${AKMODS_NVIDIA_IMAGE}" \
    .
