#!/usr/bin/env bash
set -euo pipefail

# The akmods image is mounted at /akmods by Containerfile.nvidia.
# Its nvidia-install.sh script installs the prebuilt kmod and matching userspace RPMs.
AKMODS_RPMS="/akmods/rpms"
NVIDIA_INSTALLER="${AKMODS_RPMS}/ublue-os/nvidia-install.sh"

if [[ ! -x "${NVIDIA_INSTALLER}" ]]; then
    echo "Missing NVIDIA installer: ${NVIDIA_INSTALLER}" >&2
    echo "Check that AKMODS_NVIDIA_IMAGE points to a compatible akmods-nvidia-open image." >&2
    exit 1
fi

echo "Enabling the repositories required by the Universal Blue NVIDIA installer..."
dnf5 config-manager enable terra-mesa
dnf5 -y copr enable ublue-os/staging

echo "Installing Wayland EGL integration..."
dnf5 -y install \
    egl-wayland.x86_64 \
    egl-wayland.i686 \
    egl-wayland2.x86_64 \
    egl-wayland2.i686

echo "Installing NVIDIA open kernel modules and userspace drivers from Universal Blue akmods..."
IMAGE_NAME="SKIP_PACKAGE_INSTALL" \
AKMODNV_PATH="${AKMODS_RPMS}" \
MULTILIB=1 \
    "${NVIDIA_INSTALLER}"

# Avoid exposing Nouveau's Vulkan ICD alongside the NVIDIA ICD.
rm -f /usr/share/vulkan/icd.d/nouveau_icd.*.json

# Do not leave build-only repositories enabled in the resulting image.
dnf5 config-manager disable terra-mesa
dnf5 -y copr disable ublue-os/staging
