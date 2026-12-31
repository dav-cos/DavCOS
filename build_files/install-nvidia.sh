#!/usr/bin/env bash
set -euo pipefail

MOK_KEY="/run/secrets/davcos-mok.key"
MOK_CERT_DER="/run/secrets/davcos-mok.der"
AKMODS_KEY="/etc/pki/akmods/private/private_key.priv"
AKMODS_CERT="/etc/pki/akmods/certs/public_key.der"
OS_RELEASE_FILE="/etc/os-release"
OS_RELEASE_BACKUP="/run/davcos-os-release.backup"
OS_RELEASE_MODIFIED=0
AKMODS_SCRIPT=""
AKMODS_SCRIPT_BACKUP="/run/davcos-akmods.backup"
AKMODS_SCRIPT_MODIFIED=0
RUNUSER_WRAPPER="/run/davcos-akmods-runuser"
EXPECTED_SIGNER="DavCOS Secure Boot Signing"

cleanup() {
    local status=$?
    rm -f "$AKMODS_KEY"
    if [[ "$AKMODS_SCRIPT_MODIFIED" == "1" && -f "$AKMODS_SCRIPT_BACKUP" ]]; then
        cp -a "$AKMODS_SCRIPT_BACKUP" "$AKMODS_SCRIPT"
        rm -f "$AKMODS_SCRIPT_BACKUP"
    fi
    rm -f "$RUNUSER_WRAPPER"
    if [[ "$OS_RELEASE_MODIFIED" == "1" && -f "$OS_RELEASE_BACKUP" ]]; then
        cp -a "$OS_RELEASE_BACKUP" "$OS_RELEASE_FILE"
        rm -f "$OS_RELEASE_BACKUP"
    fi
    if [[ $status -ne 0 ]]; then
        echo "NVIDIA akmods build failed; recent build logs follow:" >&2
        find /var/cache/akmods/nvidia -type f -name '*.log' \
            -exec sh -c 'echo "--- $1"; tail -n 100 "$1"' _ {} \; 2>/dev/null || true
    fi
    exit "$status"
}
trap cleanup EXIT

for tool in dnf5 rpm modinfo depmod openssl getent readlink setpriv lsinitrd dracut stat; do
    command -v "$tool" >/dev/null || {
        echo "Required base-image tool is missing: $tool" >&2
        exit 1
    }
done

[[ -r "$MOK_KEY" ]] || { echo "DavCOS Secure Boot private key is unavailable." >&2; exit 1; }
[[ -r "$MOK_CERT_DER" ]] || { echo "DavCOS Secure Boot certificate is unavailable." >&2; exit 1; }

CACHYOS_KERNEL_RELEASE="$(rpm -q --qf '%{VERSION}-%{RELEASE}.%{ARCH}\n' kernel-cachyos-core)"
BASE_KERNEL_RELEASE="$(rpm -q --qf '%{VERSION}-%{RELEASE}.%{ARCH}\n' kernel-core)"
FEDORA_VERSION="$(rpm -E '%fedora')"

for kernel_release in "$CACHYOS_KERNEL_RELEASE" "$BASE_KERNEL_RELEASE"; do
    kernel_build_dir="/usr/src/kernels/$kernel_release"
    if [[ ! -r "$kernel_build_dir/Makefile" && ! -r "/usr/lib/modules/$kernel_release/build/Makefile" ]]; then
        echo "Matching kernel development tree is missing for $kernel_release." >&2
        exit 1
    fi
done

echo "Enabling RPM Fusion repositories for Fedora $FEDORA_VERSION..."
dnf5 -y install \
    "https://mirrors.rpmfusion.org/free/fedora/rpmfusion-free-release-$FEDORA_VERSION.noarch.rpm" \
    "https://mirrors.rpmfusion.org/nonfree/fedora/rpmfusion-nonfree-release-$FEDORA_VERSION.noarch.rpm"

dnf5 -y install akmods kmodtool rpm-build
command -v akmods >/dev/null || {
    echo "The akmods package did not install its akmods command." >&2
    exit 1
}
getent group akmods >/dev/null || {
    echo "The akmods group was not created by the RPM Fusion packages." >&2
    exit 1
}

# The RPM Fusion launcher uses runuser, but PAM cannot open a login session
# in this bootc build container. Temporarily replace that one invocation with
# a setpriv wrapper; it still runs akmodsbuild as the unprivileged akmods user.
AKMODS_SCRIPT="$(readlink -f "$(command -v akmods)")"
[[ -f "$AKMODS_SCRIPT" ]] || {
    echo "Unable to resolve the installed akmods script." >&2
    exit 1
}
RUNUSER_COUNT="$(grep -Foc '/sbin/runuser -s /bin/bash -c' "$AKMODS_SCRIPT" || true)"
[[ "$RUNUSER_COUNT" == "1" ]] || {
    echo "The installed akmods script does not contain exactly one expected runuser invocation." >&2
    exit 1
}
cp -a "$AKMODS_SCRIPT" "$AKMODS_SCRIPT_BACKUP"
AKMODS_SCRIPT_MODIFIED=1

cat > "$RUNUSER_WRAPPER" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ "$#" -ne 5 || "$1" != "-s" || "$3" != "-c" ]]; then
    echo "Unexpected runuser arguments in the DavCOS akmods wrapper." >&2
    exit 2
fi
shell="$2"
command_string="$4"
target_user="$5"
exec /usr/bin/setpriv --reuid="$target_user" --regid="$target_user" --init-groups -- "$shell" -c "$command_string"
EOF
chmod 0755 "$RUNUSER_WRAPPER"
"$RUNUSER_WRAPPER" -s /bin/bash -c '[[ "$(id -un)" == "akmods" ]]' akmods

sed -i 's|/sbin/runuser -s /bin/bash -c|/run/davcos-akmods-runuser -s /bin/bash -c|' "$AKMODS_SCRIPT"
grep -Fq '/run/davcos-akmods-runuser -s /bin/bash -c' "$AKMODS_SCRIPT" || {
    echo "Failed to install the non-PAM akmods build-user launcher." >&2
    exit 1
}

install -d -m 0755 /etc/pki/akmods/private /etc/pki/akmods/certs
install -o root -g akmods -m 0640 "$MOK_KEY" "$AKMODS_KEY"
install -o root -g akmods -m 0644 "$MOK_CERT_DER" "$AKMODS_CERT"
install -D -m 0644 "$MOK_CERT_DER" /usr/share/davcos/secureboot/MOK.der

install -d -m 0755 /etc/rpm
cat > /etc/rpm/macros.nvidia-kmod <<'EOF'
%_with_kmod_nvidia_open 1
EOF
chmod 0644 /etc/rpm/macros.nvidia-kmod

echo "Installing RPM Fusion akmod-nvidia..."
if [[ -f "$OS_RELEASE_FILE" ]] && grep -q '^OSTREE_VERSION=' "$OS_RELEASE_FILE"; then
    cp -a "$OS_RELEASE_FILE" "$OS_RELEASE_BACKUP"
    OS_RELEASE_MODIFIED=1
    sed -i '/^OSTREE_VERSION=/d' "$OS_RELEASE_FILE"
fi
dnf5 -y install akmod-nvidia xorg-x11-drv-nvidia-cuda egl-wayland
if [[ "$OS_RELEASE_MODIFIED" == "1" ]]; then
    cp -a "$OS_RELEASE_BACKUP" "$OS_RELEASE_FILE"
    rm -f "$OS_RELEASE_BACKUP"
    OS_RELEASE_MODIFIED=0
fi
rpm -q akmod-nvidia

install_kmod_rpm_for_kernel() {
    local kernel_release="$1"
    local rpm_file=""
    local candidate
    local provides
    local payload
    local module_file

    echo "Locating the generated NVIDIA kmod RPM for $kernel_release..."
    while IFS= read -r -d '' candidate; do
        provides="$(rpm -qp --provides "$candidate" 2>/dev/null || true)"
        if grep -Fqx "kernel-modules-for-kernel = $kernel_release" <<<"$provides"; then
            rpm_file="$candidate"
            break
        fi
    done < <(find /var/cache/akmods/nvidia -type f -name 'kmod-nvidia-*.rpm' -print0 2>/dev/null)

    [[ -n "$rpm_file" ]] || {
        echo "No generated kmod-nvidia RPM providing kernel-modules-for-kernel = $kernel_release was found." >&2
        find /var/cache/akmods/nvidia -type f -name '*.rpm' -print >&2 2>/dev/null || true
        exit 1
    }

    echo "Inspecting generated package: $rpm_file"
    rpm -qp --qf 'Package: %{NAME}-%{VERSION}-%{RELEASE}.%{ARCH}\n' "$rpm_file"
    payload="$(rpm -qpl "$rpm_file")"
    for module_file in nvidia.ko.xz nvidia-modeset.ko.xz nvidia-uvm.ko.xz nvidia-drm.ko.xz; do
        grep -Fq "/$module_file" <<<"$payload" || {
            echo "Generated RPM does not contain expected module payload: $module_file" >&2
            printf '%s\n' "$payload" >&2
            exit 1
        }
    done

    echo "Installing the generated local kmod RPM; only its RPM package signature is skipped."
    rpm --nosignature -Uvh --replacepkgs "$rpm_file"
    rpm -q "$(rpm -qp --qf '%{NAME}' "$rpm_file")"
}

verify_kernel_modules() {
    local kernel_release="$1"
    local module module_path signer license

    echo "Building NVIDIA Open Kernel Modules for $kernel_release..."
    akmods --force --rebuild --kernels "$kernel_release" --akmod nvidia --verbose

    # RPM Fusion may leave its generated package available but not installed.
    # Install the exact kernel-specific RPM if modinfo cannot find the module.
    if ! modinfo -k "$kernel_release" -n nvidia >/dev/null 2>&1; then
        install_kmod_rpm_for_kernel "$kernel_release"
    fi
    depmod -a "$kernel_release"

    for module in nvidia nvidia_modeset nvidia_uvm nvidia_drm; do
        module_path="$(modinfo -k "$kernel_release" -n "$module")"
        [[ -f "$module_path" ]] || {
            echo "Module file not found for $module on $kernel_release: $module_path" >&2
            exit 1
        }

        signer="$(modinfo -k "$kernel_release" -F signer "$module")"
        [[ "$signer" == "$EXPECTED_SIGNER" ]] || {
            echo "Unexpected signer for $module on $kernel_release: ${signer:-<unsigned>}" >&2
            exit 1
        }

        license="$(modinfo -k "$kernel_release" -F license "$module")"
        if [[ "$module" == "nvidia" ]] && ! grep -Eiq 'MIT/GPL' <<<"$license"; then
            echo "The nvidia module does not report the expected open-module license: $license" >&2
            exit 1
        fi

        printf 'Verified %-16s kernel=%s signer=%s license=%s path=%s\n' \
            "$module" "$kernel_release" "$signer" "$license" "$module_path"
    done
}

verify_kernel_modules "$CACHYOS_KERNEL_RELEASE"
verify_kernel_modules "$BASE_KERNEL_RELEASE"

install -d -m 0755 /etc/dracut.conf.d
cat > /etc/dracut.conf.d/99-davcos-nvidia.conf <<'EOF'
add_drivers+=" nvidia nvidia_modeset nvidia_uvm nvidia_drm "
EOF
chmod 0644 /etc/dracut.conf.d/99-davcos-nvidia.conf

rebuild_and_validate_initramfs() {
    local kernel_release="$1"
    local initramfs="/usr/lib/modules/$kernel_release/initramfs.img"
    local listing module module_path module_basename

    echo "Rebuilding initramfs for $kernel_release..."
    HOME=/tmp dracut --force --no-hostonly --kver "$kernel_release" \
        --add-drivers "nvidia nvidia_modeset nvidia_uvm nvidia_drm" \
        --reproducible --zstd "$initramfs"
    [[ -s "$initramfs" ]] || {
        echo "dracut did not produce an initramfs for $kernel_release." >&2
        exit 1
    }

    listing="$(lsinitrd "$initramfs")"
    for module in nvidia nvidia_modeset nvidia_uvm nvidia_drm; do
        module_path="$(modinfo -k "$kernel_release" -n "$module")"
        module_basename="$(basename "$module_path")"
        grep -Fq "$module_basename" <<<"$listing" || {
            echo "The $kernel_release initramfs is missing $module_basename." >&2
            exit 1
        }
    done
    echo "Validated initramfs: $initramfs ($(stat -c '%s bytes' "$initramfs"))"
}

rebuild_and_validate_initramfs "$CACHYOS_KERNEL_RELEASE"
rebuild_and_validate_initramfs "$BASE_KERNEL_RELEASE"

# Do not leave a boot-time akmods service that could try to rebuild modules
# without the build-only private key. Updates arrive as complete bootc images.
rm -f /etc/systemd/system/multi-user.target.wants/akmods.service \
    /usr/lib/systemd/system/multi-user.target.wants/akmods.service
rm -f /usr/share/vulkan/icd.d/nouveau_icd.*.json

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
