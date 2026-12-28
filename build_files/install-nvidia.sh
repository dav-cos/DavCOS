#!/usr/bin/env bash
set -euo pipefail

MOK_KEY="/run/secrets/davcos-mok.key"
MOK_CERT_DER="/run/secrets/davcos-mok.der"
AKMODS_PRIVATE_KEY="/etc/pki/akmods/private/private_key.priv"
AKMODS_PUBLIC_CERT="/etc/pki/akmods/certs/public_key.der"
EXPECTED_SIGNER="DavCOS Secure Boot Signing"

for tool in dnf5 dnf rpm akmods modinfo depmod dracut lsinitrd runuser getent openssl; do
    command -v "$tool" >/dev/null || {
        echo "Required NVIDIA build tool is missing: $tool" >&2
        exit 1
    }
done

[[ -r "$MOK_KEY" ]] || { echo "DavCOS Secure Boot private key is unavailable." >&2; exit 1; }
[[ -r "$MOK_CERT_DER" ]] || { echo "DavCOS Secure Boot certificate is unavailable." >&2; exit 1; }

BASE_KERNEL_RELEASE="$(rpm -q --qf '%{VERSION}-%{RELEASE}.%{ARCH}\n' kernel-core)"
CACHYOS_KERNEL_RELEASE="$(rpm -q --qf '%{VERSION}-%{RELEASE}.%{ARCH}\n' kernel-cachyos-core)"
FEDORA_VERSION="$(rpm -E '%fedora')"

[[ -n "$BASE_KERNEL_RELEASE" && -n "$CACHYOS_KERNEL_RELEASE" ]] || {
    echo "Could not identify both the Bazzite and CachyOS kernel releases." >&2
    exit 1
}

for kernel_release in "$CACHYOS_KERNEL_RELEASE" "$BASE_KERNEL_RELEASE"; do
    kernel_build_dir="/usr/src/kernels/$kernel_release"
    if [[ ! -r "$kernel_build_dir/Makefile" && ! -r "/usr/lib/modules/$kernel_release/build/Makefile" ]]; then
        echo "Matching kernel development tree is missing for $kernel_release." >&2
        exit 1
    fi
    [[ -s "/boot/vmlinuz-$kernel_release" ]] || {
        echo "akmods requires the installed kernel image /boot/vmlinuz-$kernel_release." >&2
        exit 1
    }
done

# Force the Open Kernel Module source for Blackwell. RPM Fusion builds it
# through the stable akmod-nvidia package when this macro is defined.
install -d -m 0755 /etc/rpm
cat > /etc/rpm/macros.nvidia-kmod <<'EOF'
%_with_kmod_nvidia_open 1
EOF

echo "Enabling RPM Fusion repositories for Fedora ${FEDORA_VERSION}..."
dnf5 -y install \
    "https://mirrors.rpmfusion.org/free/fedora/rpmfusion-free-release-${FEDORA_VERSION}.noarch.rpm" \
    "https://mirrors.rpmfusion.org/nonfree/fedora/rpmfusion-nonfree-release-${FEDORA_VERSION}.noarch.rpm"

# Prevent the RPM transaction hook from starting an akmods build inside the
# bootc image transaction. The explicit builds below target both kernel ABIs.
OSTREE_MARKER_CREATED=0
if [[ ! -e /run/ostree-booted ]]; then
    touch /run/ostree-booted
    OSTREE_MARKER_CREATED=1
fi

dnf5 -y install akmod-nvidia xorg-x11-drv-nvidia-cuda egl-wayland

if (( OSTREE_MARKER_CREATED )); then
    rm -f /run/ostree-booted
fi

getent group akmods >/dev/null || {
    echo "The akmods group was not created by the RPM Fusion package transaction." >&2
    exit 1
}

install -d -o root -g akmods -m 0750 /etc/pki/akmods/private
install -d -o root -g root -m 0755 /etc/pki/akmods/certs
rm -f "$AKMODS_PRIVATE_KEY" "$AKMODS_PUBLIC_CERT"
install -o root -g akmods -m 0640 "$MOK_KEY" "$AKMODS_PRIVATE_KEY"
install -o root -g root -m 0644 "$MOK_CERT_DER" "$AKMODS_PUBLIC_CERT"

runuser -u akmods -- test -r "$AKMODS_PRIVATE_KEY"
runuser -u akmods -- test -r "$AKMODS_PUBLIC_CERT"
openssl x509 -inform DER -in "$AKMODS_PUBLIC_CERT" -noout -subject -nameopt RFC2253 |
    grep -Fq "CN=$EXPECTED_SIGNER"

verify_module() {
    local kernel_release="$1"
    local module_name="$2"
    local module_file signer module_file_name

    module_file_name="${module_name//_/-}"
    module_file="$(find "/usr/lib/modules/$kernel_release/extra/nvidia" \
        -maxdepth 1 -type f -name "${module_file_name}.ko*" -print -quit)"
    [[ -n "$module_file" ]] || {
        echo "RPM Fusion did not install ${module_name} for kernel $kernel_release." >&2
        exit 1
    }

    signer="$(modinfo -F signer "$module_file")"
    [[ "$signer" == "$EXPECTED_SIGNER" ]] || {
        echo "Unexpected signer for ${module_name} ($kernel_release): ${signer:-<unsigned>}" >&2
        exit 1
    }

    printf 'Verified %s for %s (signer: %s)\n' "$module_name" "$kernel_release" "$signer"
}

for kernel_release in "$CACHYOS_KERNEL_RELEASE" "$BASE_KERNEL_RELEASE"; do
    echo "Building RPM Fusion NVIDIA Open Kernel Modules for $kernel_release..."
    if ! akmods --force --kernels "$kernel_release" --akmod nvidia; then
        find /var/cache/akmods/nvidia -maxdepth 1 -type f \
            \( -name '*.failed.log' -o -name '.last.log' \) \
            -exec sh -c 'echo "---- $1"; tail -n 100 "$1"' _ {} \; 2>/dev/null || true
        exit 1
    fi

    depmod -a "$kernel_release"

    for module_name in nvidia nvidia_modeset nvidia_uvm nvidia_drm; do
        verify_module "$kernel_release" "$module_name"
    done

    nvidia_module="$(find "/usr/lib/modules/$kernel_release/extra/nvidia" \
        -maxdepth 1 -type f -name 'nvidia.ko*' -print -quit)"
    module_license="$(modinfo -F license "$nvidia_module")"
    [[ "$module_license" == "Dual MIT/GPL" ]] || {
        echo "Expected the NVIDIA Open Kernel Module, got license: $module_license" >&2
        exit 1
    }

    kernel_dir="/usr/lib/modules/$kernel_release"
    [[ -s "$kernel_dir/initramfs.img" ]] || {
        echo "Missing initramfs for kernel $kernel_release." >&2
        exit 1
    }

    HOME=/tmp dracut --force --no-hostonly --kver "$kernel_release" \
        --add-drivers "nvidia nvidia_modeset nvidia_uvm nvidia_drm" \
        --reproducible --zstd "$kernel_dir/initramfs.img"
    initramfs_listing="$(lsinitrd "$kernel_dir/initramfs.img")"
    for module_name in nvidia nvidia_modeset nvidia_uvm nvidia_drm; do
        module_file_name="${module_name//_/-}"
        grep -Fq "${module_file_name}.ko" <<<"$initramfs_listing" || {
            echo "The $kernel_release initramfs is missing ${module_name}." >&2
            exit 1
        }
    done
done

# Keep the public certificate for diagnostics; never retain the private key.
rm -f "$AKMODS_PRIVATE_KEY"
[[ ! -e "$AKMODS_PRIVATE_KEY" ]] || {
    echo "The NVIDIA module-signing private key was not removed from the image build root." >&2
    exit 1
}

# bootc image updates already contain the matching kmods; no runtime rebuild
# service should attempt to compile modules without the build-only private key.
rm -f /etc/systemd/system/multi-user.target.wants/akmods.service \
    /usr/lib/systemd/system/multi-user.target.wants/akmods.service

rm -f /usr/share/vulkan/icd.d/nouveau_icd.*.json

install -d -m 0755 /etc/dracut.conf.d
cat > /etc/dracut.conf.d/99-davcos-nvidia.conf <<'EOF'
add_drivers+=" nvidia nvidia_modeset nvidia_uvm nvidia_drm "
EOF
chmod 0644 /etc/dracut.conf.d/99-davcos-nvidia.conf

install -d -m 0755 /usr/share/davcos
cat > /usr/share/davcos/nvidia-stack.txt <<EOF
NVIDIA driver source: RPM Fusion
Kernel module flavor: Open Kernel Modules
Kernel releases: $CACHYOS_KERNEL_RELEASE, $BASE_KERNEL_RELEASE
Module signer: $EXPECTED_SIGNER
Build-time private key: not retained
EOF
chmod 0644 /usr/share/davcos/nvidia-stack.txt

dnf5 clean all
echo "RPM Fusion NVIDIA Open Kernel Modules built and signed for both DavCOS kernels."
