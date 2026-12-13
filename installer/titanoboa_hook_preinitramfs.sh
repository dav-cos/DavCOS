#!/usr/bin/env bash

set -exo pipefail

# Replace the image kernel with the Fedora kernel so the live ISO can boot
# with Secure Boot enabled. This follows the approach used by Bazzite.
kernel_pkgs=(
    kernel
    kernel-core
    kernel-devel
    kernel-devel-matched
    kernel-modules
    kernel-modules-core
    kernel-modules-extra
)

dnf -y versionlock delete "\${kernel_pkgs[@]}"
dnf --setopt=protect_running_kernel=False -y remove "\${kernel_pkgs[@]}"
rm -rf /usr/lib/modules/*
dnf -y --repo fedora,updates --setopt=tsflags=noscripts install kernel kernel-core

kernel="$(find /usr/lib/modules -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | head -n1)"
if [[ -z "\${kernel}" ]]; then
    echo "Fedora kernel installation did not create a module directory." >&2
    exit 1
fi
depmod "\${kernel}"

# The standard DavCOS live environment is used for both ISO variants.
# Keep NVIDIA firmware available for machines using the Nouveau driver.
dnf install -yq nvidia-gpu-firmware || :
dnf clean all -yq
