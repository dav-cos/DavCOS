#!/usr/bin/env bash
set -euo pipefail

MOK_KEY="/run/secrets/davcos-mok.key"
MOK_CERT_DER="/run/secrets/davcos-mok.der"
AKMODS_KEY="/etc/pki/akmods/private/private_key.priv"
AKMODS_CERT="/etc/pki/akmods/certs/public_key.der"
OSTREE_MARKER="/run/ostree-booted"
OSTREE_MARKER_CREATED=0
OS_RELEASE_FILE="/usr/lib/os-release"
OS_RELEASE_BACKUP="/run/davcos-os-release.backup"
OS_RELEASE_MODIFIED=0

cleanup() {
    local status=$?
    rm -f "${AKMODS_KEY}"
    if [[ "${OSTREE_MARKER_CREATED}" == "1" ]]; then
        rm -f "${OSTREE_MARKER}"
    fi
    if [[ "${OS_RELEASE_MODIFIED}" == "1" && -f "${OS_RELEASE_BACKUP}" ]]; then
        cp -a "${OS_RELEASE_BACKUP}" "${OS_RELEASE_FILE}"
        rm -f "${OS_RELEASE_BACKUP}"
    fi
    if [[ $status -ne 0 ]]; then
        echo "NVIDIA akmods build failed; recent build logs follow:" >&2
        find /var/cache/akmods/nvidia -maxdepth 1 -type f -name '*.log' \
            -exec sh -c 'echo "--- $1"; tail -n 100 "$1"' _ {} \; 2>/dev/null || true
    fi
    exit "$status"
}
trap cleanup EXIT

# Check only tools supplied by the Bazzite DX base image here.
# akmods is installed below from the Fedora/RPM Fusion repositories.
for tool in dnf5 rpm modinfo depmod openssl getent; do
    command -v "${tool}" >/dev/null || {
        echo "Required base-image tool is missing: ${tool}" >&2
        exit 1
    }
done

[[ -r "${MOK_KEY}" ]] || { echo "MOK signing key secret is unavailable." >&2; exit 1; }
[[ -r "${MOK_CERT_DER}" ]] || { echo "MOK certificate secret is unavailable." >&2; exit 1; }

# First install and sign both kernels using the already validated kernel test.
# This leaves CachyOS as the canonical bootc kernel and Bazzite as an alternate.
/ctx/test-cachyos-kernel.sh

CACHYOS_KERNEL_RELEASE="$(rpm -q --qf '%{VERSION}-%{RELEASE}.%{ARCH}\n' kernel-cachyos-core)"
BASE_KERNEL_RELEASE="$(rpm -q --qf '%{VERSION}-%{RELEASE}.%{ARCH}\n' kernel-core)"

for kernel_release in "${CACHYOS_KERNEL_RELEASE}" "${BASE_KERNEL_RELEASE}"; do
    [[ -d "/usr/src/kernels/${kernel_release}" ]] || {
        echo "Matching kernel development tree is missing: ${kernel_release}" >&2
        exit 1
    }
done

FEDORA_VERSION="$(rpm -E %fedora)"
[[ "${FEDORA_VERSION}" == "45" ]] || {
    echo "Unexpected Fedora release for this test: ${FEDORA_VERSION}" >&2
    exit 1
}

echo "Enabling RPM Fusion repositories for Fedora ${FEDORA_VERSION}..."
dnf5 -y install \
    "https://mirrors.rpmfusion.org/free/fedora/rpmfusion-free-release-${FEDORA_VERSION}.noarch.rpm" \
    "https://mirrors.rpmfusion.org/nonfree/fedora/rpmfusion-nonfree-release-${FEDORA_VERSION}.noarch.rpm"

dnf5 -y install akmods kmodtool rpm-build
for tool in akmods; do
    command -v "${tool}" >/dev/null || {
        echo "Required package tool is still missing after installation: ${tool}" >&2
        exit 1
    }
done
getent group akmods >/dev/null || {
    echo "The akmods group was not created by the RPM Fusion/Fedora packages." >&2
    exit 1
}

install -d -m 0755 /etc/pki/akmods/private /etc/pki/akmods/certs
install -o root -g akmods -m 0640 "${MOK_KEY}" "${AKMODS_KEY}"
install -o root -g akmods -m 0644 "${MOK_CERT_DER}" "${AKMODS_CERT}"
install -D -m 0644 "${MOK_CERT_DER}" /usr/share/davcos/secureboot/MOK.der

# Force the RPM Fusion spec to build the open-source kernel module variant.
install -D -m 0644 /dev/null /etc/rpm/macros.nvidia-kmod
printf '%%_with_kmod_nvidia_open 1\n' > /etc/rpm/macros.nvidia-kmod

echo "Installing RPM Fusion akmod-nvidia..."
# bootc images expose OSTREE_VERSION in /usr/lib/os-release but do not
# carry /run/ostree-booted. The current akmods-ostree-post detection treats
# OSTREE_VERSION alone as an OSTree host and invokes akmodsbuild directly from
# the RPM %post scriptlet, which fails because the scriptlet runs as root.
# Temporarily hide OSTREE_VERSION during package installation, restoring the
# original os-release file immediately afterward (and from the EXIT trap).
if [[ -f "${OS_RELEASE_FILE}" ]] && grep -q '^OSTREE_VERSION=' "${OS_RELEASE_FILE}"; then
    cp -a "${OS_RELEASE_FILE}" "${OS_RELEASE_BACKUP}"
    sed -i '/^OSTREE_VERSION=/d' "${OS_RELEASE_FILE}"
    OS_RELEASE_MODIFIED=1
fi
if [[ ! -e "${OSTREE_MARKER}" ]]; then
    touch "${OSTREE_MARKER}"
    OSTREE_MARKER_CREATED=1
fi
dnf5 -y install akmod-nvidia
if [[ "${OSTREE_MARKER_CREATED}" == "1" ]]; then
    rm -f "${OSTREE_MARKER}"
    OSTREE_MARKER_CREATED=0
fi
if [[ "${OS_RELEASE_MODIFIED}" == "1" ]]; then
    cp -a "${OS_RELEASE_BACKUP}" "${OS_RELEASE_FILE}"
    rm -f "${OS_RELEASE_BACKUP}"
    OS_RELEASE_MODIFIED=0
fi
rpm -q akmod-nvidia

verify_kernel_modules() {
    local kernel_release="$1"
    local module module_path signer license

    echo "Building NVIDIA Open Kernel Modules for ${kernel_release}..."
    akmods --force --rebuild --kernels "${kernel_release}" --akmod nvidia --verbose
    depmod -a "${kernel_release}"

    for module in nvidia nvidia_modeset nvidia_uvm nvidia_drm; do
        module_path="$(modinfo -k "${kernel_release}" -n "${module}")"
        [[ -f "${module_path}" ]] || {
            echo "Module file not found for ${module} on ${kernel_release}: ${module_path}" >&2
            exit 1
        }

        signer="$(modinfo -k "${kernel_release}" -F signer "${module}")"
        [[ "${signer}" == "DavCOS Secure Boot Signing" ]] || {
            echo "Unexpected signer for ${module} on ${kernel_release}: ${signer}" >&2
            exit 1
        }

        license="$(modinfo -k "${kernel_release}" -F license "${module}")"
        if [[ "${module}" == "nvidia" ]] && ! grep -Eiq 'MIT/GPL' <<< "${license}"; then
            echo "The nvidia module does not report the expected open-module license: ${license}" >&2
            exit 1
        fi

        printf 'Verified %-16s kernel=%s signer=%s license=%s path=%s\n' \
            "${module}" "${kernel_release}" "${signer}" "${license}" "${module_path}"
    done
}

verify_kernel_modules "${CACHYOS_KERNEL_RELEASE}"
verify_kernel_modules "${BASE_KERNEL_RELEASE}"

# The private key is removed by the EXIT trap. Keep only the public certificate.
[[ -s "${AKMODS_CERT}" ]] || {
    echo "The public akmods certificate is missing." >&2
    exit 1
}

echo "NVIDIA Open Kernel Module build and Secure Boot signing test completed."
echo "CachyOS kernel: ${CACHYOS_KERNEL_RELEASE}"
echo "Bazzite alternate kernel: ${BASE_KERNEL_RELEASE}"
echo "The test does not validate GPU operation or bootloader selection."
