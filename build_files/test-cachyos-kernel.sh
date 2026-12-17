#!/usr/bin/env bash
set -euo pipefail

MOK_KEY="/run/secrets/davcos-mok.key"
MOK_CERT_DER="/run/secrets/davcos-mok.der"
WORK_DIR="$(mktemp -d /tmp/davcos-kernel-test.XXXXXX)"
trap 'rm -rf "${WORK_DIR}"' EXIT

for tool in dnf5 rpm sbsign sbverify openssl dracut; do
    command -v "${tool}" >/dev/null || {
        echo "Required tool is missing: ${tool}" >&2
        exit 1
    }
done

[[ -r "${MOK_KEY}" ]] || { echo "MOK signing key secret is unavailable." >&2; exit 1; }
[[ -r "${MOK_CERT_DER}" ]] || { echo "MOK certificate secret is unavailable." >&2; exit 1; }

BASE_KERNEL_RELEASE="$(rpm -q --qf '%{VERSION}-%{RELEASE}.%{ARCH}\n' kernel-core)"
[[ -n "${BASE_KERNEL_RELEASE}" ]] || {
    echo "Unable to identify the Bazzite DX kernel before installing CachyOS." >&2
    exit 1
}

echo "Bazzite DX kernel: ${BASE_KERNEL_RELEASE}"

dnf5 -y install dnf5-plugins sbsigntools dracut policycoreutils
setsebool -P domain_kernel_load_modules on

# Bazzite/OSTree images keep root's home at /var/roothome and expose it
# through the /root symlink. The target may be absent in an OCI build
# container; dracut follows /root while the kernel RPM %posttrans scriptlet
# creates its initramfs. Create the target before installing another kernel.
if [[ -L /root ]]; then
    root_home_target="$(readlink /root)"
    case "${root_home_target}" in
        /var/roothome|var/roothome)
            install -d -m 0700 /var/roothome
            echo "Prepared the Bazzite root-home target for dracut: /var/roothome"
            ;;
    esac
fi

dnf5 -y copr enable bieszczaders/kernel-cachyos
dnf5 -y install kernel-cachyos kernel-cachyos-devel-matched
rpm -q kernel-cachyos kernel-cachyos-core kernel-cachyos-devel-matched

CACHYOS_KERNEL_RELEASE="$(rpm -q --qf '%{VERSION}-%{RELEASE}.%{ARCH}\n' kernel-cachyos-core)"
[[ -n "${CACHYOS_KERNEL_RELEASE}" ]] || {
    echo "The CachyOS kernel-core package is not installed." >&2
    exit 1
}

[[ "${BASE_KERNEL_RELEASE}" != "${CACHYOS_KERNEL_RELEASE}" ]] || {
    echo "The CachyOS and Bazzite kernels unexpectedly have the same release." >&2
    exit 1
}

BASE_KERNEL_DIR="/usr/lib/modules/${BASE_KERNEL_RELEASE}"
CACHYOS_KERNEL_DIR="/usr/lib/modules/${CACHYOS_KERNEL_RELEASE}"

for kernel_dir in "${BASE_KERNEL_DIR}" "${CACHYOS_KERNEL_DIR}"; do
    [[ -s "${kernel_dir}/vmlinuz" ]] || {
        echo "Missing kernel image: ${kernel_dir}/vmlinuz" >&2
        exit 1
    }
done

openssl x509 -inform DER -in "${MOK_CERT_DER}" \
    -out "${WORK_DIR}/davcos-mok.pem" -outform PEM
chmod 0644 "${WORK_DIR}/davcos-mok.pem"

sign_kernel() {
    local kernel_image="$1"
    local signed_image="${kernel_image}.signed"

    echo "Signing ${kernel_image} with the DavCOS Secure Boot certificate..."
    sbsign --key "${MOK_KEY}" --cert "${WORK_DIR}/davcos-mok.pem" \
        --output "${signed_image}" "${kernel_image}"
    mv -f "${signed_image}" "${kernel_image}"
    sbverify --cert "${WORK_DIR}/davcos-mok.pem" "${kernel_image}"
}

# Sign both kernel images before stashing the Bazzite image. The Bazzite
# kernel is retained as a future alternate, not yet exposed as a boot entry.
sign_kernel "${CACHYOS_KERNEL_DIR}/vmlinuz"
sign_kernel "${BASE_KERNEL_DIR}/vmlinuz"

# bootc's split-kernel layout permits one canonical vmlinuz only.
mv "${BASE_KERNEL_DIR}/vmlinuz" "${BASE_KERNEL_DIR}/vmlinuz.alternate"

# The initramfs belongs beside each kernel in /usr/lib/modules.
# Rebuild CachyOS explicitly for bootc; preserve the Bazzite initramfs if
# the base image already supplied one.
if [[ ! -s "${CACHYOS_KERNEL_DIR}/initramfs.img" ]]; then
    dracut --force --no-hostonly --kver "${CACHYOS_KERNEL_RELEASE}" \
        --reproducible --zstd "${CACHYOS_KERNEL_DIR}/initramfs.img"
fi
if [[ ! -s "${BASE_KERNEL_DIR}/initramfs.img" ]]; then
    dracut --force --no-hostonly --kver "${BASE_KERNEL_RELEASE}" \
        --reproducible --zstd "${BASE_KERNEL_DIR}/initramfs.img"
fi

[[ -s "${CACHYOS_KERNEL_DIR}/initramfs.img" ]] || {
    echo "CachyOS initramfs was not generated." >&2
    exit 1
}
[[ -s "${BASE_KERNEL_DIR}/initramfs.img" ]] || {
    echo "Bazzite alternate initramfs is missing." >&2
    exit 1
}

# Keep the public certificate in the image for future bootloader integration.
install -D -m 0644 "${MOK_CERT_DER}" /usr/share/davcos/secureboot/MOK.der

# Kernel RPM scriptlets may populate /boot in a non-booted build container.
# bootc images carry the kernel and initramfs under /usr/lib/modules instead.
if [[ -d /boot ]]; then
    find /boot -mindepth 1 -maxdepth 1 -exec rm -rf -- {} +
fi

# The COPR repository is only a build-time source.
dnf5 -y copr disable bieszczaders/kernel-cachyos
dnf5 clean all

# Verify the expected bootc kernel layout: CachyOS is the sole canonical
# vmlinuz, while Bazzite remains stored under its alternate filename.
mapfile -t CANONICAL_KERNELS < <(find /usr/lib/modules -mindepth 2 -maxdepth 2 -name vmlinuz -print)
[[ "${#CANONICAL_KERNELS[@]}" -eq 1 ]] || {
    printf 'Expected one canonical vmlinuz, found %s:\n' "${#CANONICAL_KERNELS[@]}" >&2
    printf '  %s\n' "${CANONICAL_KERNELS[@]}" >&2
    exit 1
}
[[ "${CANONICAL_KERNELS[0]}" == "${CACHYOS_KERNEL_DIR}/vmlinuz" ]] || {
    echo "CachyOS is not the sole canonical bootc kernel." >&2
    exit 1
}
[[ -s "${BASE_KERNEL_DIR}/vmlinuz.alternate" ]] || {
    echo "The Bazzite alternate kernel image is missing." >&2
    exit 1
}

echo "Kernel package and signing test completed."
echo "Default kernel: ${CACHYOS_KERNEL_RELEASE}"
echo "Stashed alternate kernel: ${BASE_KERNEL_RELEASE}"
echo "Note: bootloader selection and NVIDIA module signing are not part of this test."
