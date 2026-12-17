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
RUNUSER_WRAPPER="/usr/local/libexec/davcos-akmods-runuser"

cleanup() {
    local status=$?
    rm -f "${AKMODS_KEY}"
    if [[ "${AKMODS_SCRIPT_MODIFIED}" == "1" && -f "${AKMODS_SCRIPT_BACKUP}" ]]; then
        cp -a "${AKMODS_SCRIPT_BACKUP}" "${AKMODS_SCRIPT}"
        rm -f "${AKMODS_SCRIPT_BACKUP}"
    fi
    rm -f "${RUNUSER_WRAPPER}"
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
for tool in dnf5 rpm modinfo depmod openssl getent readlink setpriv lsinitrd dracut; do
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

# akmods normally uses runuser to launch akmodsbuild as the unprivileged
# "akmods" account. In this build container PAM cannot open a login session,
# so runuser fails before compilation. Replace only that invocation in the
# temporary test environment with setpriv: it applies the same target UID,
# primary GID and supplementary groups without opening a PAM session.
AKMODS_SCRIPT="$(readlink -f "$(command -v akmods)")"
[[ -f "${AKMODS_SCRIPT}" ]] || {
    echo "Unable to resolve the installed akmods script." >&2
    exit 1
}
[[ "$(grep -Foc '/sbin/runuser -s /bin/bash -c' "${AKMODS_SCRIPT}")" == "1" ]] || {
    echo "The installed akmods script does not contain the expected runuser invocation." >&2
    exit 1
}
cp -a "${AKMODS_SCRIPT}" "${AKMODS_SCRIPT_BACKUP}"
install -d -m 0755 /usr/local/libexec
cat > "${RUNUSER_WRAPPER}" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ "$#" -ne 5 || "$1" != "-s" || "$3" != "-c" ]]; then
    echo "Unexpected runuser arguments in the DavCOS akmods test wrapper." >&2
    exit 2
fi
shell="$2"
command_string="$4"
target_user="$5"
exec /usr/bin/setpriv --reuid="${target_user}" --regid="${target_user}" --init-groups -- "${shell}" -c "${command_string}"
EOF
chmod 0755 "${RUNUSER_WRAPPER}"
sed -i 's|/sbin/runuser -s /bin/bash -c|/usr/local/libexec/davcos-akmods-runuser -s /bin/bash -c|' "${AKMODS_SCRIPT}"
AKMODS_SCRIPT_MODIFIED=1
grep -Fq '/usr/local/libexec/davcos-akmods-runuser -s /bin/bash -c' "${AKMODS_SCRIPT}" || {
    echo "Failed to install the non-PAM akmods build-user launcher." >&2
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
# RPM Fusion's akmods-ostree-post hook checks /etc/os-release and
# /run/ostree-booted. Its condition runs the build helper if EITHER
# OSTREE_VERSION is present OR the ostree marker exists. In this image-build
# context that invokes akmodsbuild as root and fails. Temporarily remove only
# OSTREE_VERSION from /etc/os-release, and do not create /run/ostree-booted.
# Preserve and restore the original file (including a possible symlink) even
# if the package transaction fails.
if [[ -f "${OS_RELEASE_FILE}" ]] && grep -q '^OSTREE_VERSION=' "${OS_RELEASE_FILE}"; then
    cp -a "${OS_RELEASE_FILE}" "${OS_RELEASE_BACKUP}"
    OS_RELEASE_MODIFIED=1
    sed -i '/^OSTREE_VERSION=/d' "${OS_RELEASE_FILE}"
fi
dnf5 -y install akmod-nvidia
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

# RPM scriptlets may emit non-fatal dracut errors in the container because
# they try to include the build host's /root directory. Rebuild both initramfs
# images explicitly after the NVIDIA modules have been installed, then parse
# each image to ensure it is a readable dracut archive.
rebuild_and_validate_initramfs() {
    local kernel_release="$1"
    local initramfs="/usr/lib/modules/${kernel_release}/initramfs.img"

    echo "Rebuilding initramfs for ${kernel_release}..."
    HOME=/tmp dracut --force --no-hostonly --kver "${kernel_release}" \
        --reproducible --zstd "${initramfs}"
    [[ -s "${initramfs}" ]] || {
        echo "dracut did not produce an initramfs for ${kernel_release}." >&2
        exit 1
    }
    lsinitrd "${initramfs}" >/dev/null
    echo "Validated initramfs: ${initramfs} ($(stat -c '%s bytes' "${initramfs}"))"
}

rebuild_and_validate_initramfs "${CACHYOS_KERNEL_RELEASE}"
rebuild_and_validate_initramfs "${BASE_KERNEL_RELEASE}"

# The private key is removed by the EXIT trap. Keep only the public certificate.
[[ -s "${AKMODS_CERT}" ]] || {
    echo "The public akmods certificate is missing." >&2
    exit 1
}

echo "NVIDIA Open Kernel Module build and Secure Boot signing test completed."
echo "CachyOS kernel: ${CACHYOS_KERNEL_RELEASE}"
echo "Bazzite alternate kernel: ${BASE_KERNEL_RELEASE}"
echo "The test does not validate GPU operation or bootloader selection."
