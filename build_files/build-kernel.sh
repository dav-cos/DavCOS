#!/usr/bin/env bash
set -euo pipefail

MOK_KEY="/run/secrets/davcos-mok.key"
MOK_CERT_DER="/run/secrets/davcos-mok.der"
WORK_DIR="$(mktemp -d /tmp/davcos-kernel.XXXXXX)"
trap 'rm -rf "$WORK_DIR"' EXIT

for tool in dnf5 rpm sbsign sbverify openssl dracut lsinitrd; do
    command -v "$tool" >/dev/null || {
        echo "Required tool is missing: $tool" >&2
        exit 1
    }
done

[[ -r "$MOK_KEY" ]] || { echo "Secure Boot signing material is unavailable." >&2; exit 1; }
[[ -r "$MOK_CERT_DER" ]] || { echo "The public MOK certificate is unavailable." >&2; exit 1; }

BASE_KERNEL_RELEASE="$(rpm -q --qf '%{VERSION}-%{RELEASE}.%{ARCH}\n' kernel-core)"
BASE_KERNEL_COUNT="$(printf '%s\n' "$BASE_KERNEL_RELEASE" | sed '/^$/d' | wc -l)"
if [[ "$BASE_KERNEL_COUNT" -ne 1 ]]; then
    echo "Expected exactly one installed Bazzite kernel-core package." >&2
    exit 1
fi
echo "Bazzite fallback kernel: $BASE_KERNEL_RELEASE"

dnf5 -y install dnf5-plugins sbsigntools dracut policycoreutils jq util-linux-core
for tool in jq unshare; do
    command -v "$tool" >/dev/null || {
        echo "Required runtime tool is missing after package installation: $tool" >&2
        exit 1
    }
done
setsebool -P domain_kernel_load_modules on

# Bazzite exposes /root as a symlink to /var/roothome. Dracut's kernel RPM
# scriptlets follow this link, so prepare the target in the OCI build root.
if [[ -L /root ]]; then
    root_home_target="$(readlink /root)"
    case "$root_home_target" in
        /var/roothome|var/roothome)
            install -d -m 0700 /var/roothome
            echo "Prepared /var/roothome for dracut."
            ;;
    esac
fi

# Retry transient COPR/DNF transport failures without ever accepting a
# build that lacks the required CachyOS kernel and matching development tree.
run_dnf_with_retry() {
    local label="$1"
    shift
    local attempt=1
    local max_attempts=4
    local delay=10
    local log_file="$WORK_DIR/dnf-${label//[^a-zA-Z0-9]/_}.log"

    while (( attempt <= max_attempts )); do
        echo "${label}: attempt ${attempt}/${max_attempts}"
        if dnf5 -y --setopt=timeout=120 --setopt=minrate=0 --setopt=retries=2 "$@" 2>&1 | tee "$log_file"; then
            return 0
        fi

        if ! grep -Eiq 'Curl error|timed out|timeout was reached|temporary failure|could not resolve|connection (reset|refused|failed)|network is unreachable|failed to connect|HTTP error 5[0-9][0-9]|status code: 5[0-9][0-9]|less than [0-9]+ bytes/sec|failed to download files|repomd.xml.*(error|failed)' "$log_file"; then
            echo "${label}: failure does not look like a transient network/repository transport error; not retrying." >&2
            return 1
        fi

        if (( attempt == max_attempts )); then
            echo "${label}: transient failure persisted after ${max_attempts} attempts." >&2
            return 1
        fi

        echo "${label}: transient repository/network failure; retrying in ${delay}s..." >&2
        sleep "$delay"
        attempt=$((attempt + 1))
        delay=$((delay * 2))
    done
}

run_dnf_with_retry "Enable CachyOS COPR" copr enable bieszczaders/kernel-cachyos
run_dnf_with_retry "Install CachyOS kernel" install kernel-cachyos kernel-cachyos-devel-matched
rpm -q kernel-cachyos kernel-cachyos-core kernel-cachyos-devel-matched

CACHYOS_KERNEL_RELEASE="$(rpm -q --qf '%{VERSION}-%{RELEASE}.%{ARCH}\n' kernel-cachyos-core)"
CACHYOS_KERNEL_COUNT="$(printf '%s\n' "$CACHYOS_KERNEL_RELEASE" | sed '/^$/d' | wc -l)"
if [[ "$CACHYOS_KERNEL_COUNT" -ne 1 ]]; then
    echo "Expected exactly one installed CachyOS kernel-core package." >&2
    exit 1
fi

[[ "$BASE_KERNEL_RELEASE" != "$CACHYOS_KERNEL_RELEASE" ]] || {
    echo "The CachyOS and Bazzite kernel releases unexpectedly match." >&2
    exit 1
}

BASE_KERNEL_DIR="/usr/lib/modules/$BASE_KERNEL_RELEASE"
CACHYOS_KERNEL_DIR="/usr/lib/modules/$CACHYOS_KERNEL_RELEASE"

for kernel_image in "$BASE_KERNEL_DIR/vmlinuz" "$CACHYOS_KERNEL_DIR/vmlinuz"; do
    [[ -s "$kernel_image" ]] || {
        echo "Missing kernel image: $kernel_image" >&2
        exit 1
    }
done

openssl x509 -inform DER -in "$MOK_CERT_DER" \
    -out "$WORK_DIR/davcos-mok.pem" -outform PEM
chmod 0644 "$WORK_DIR/davcos-mok.pem"

sign_kernel() {
    local kernel_image="$1"
    local signed_image="$kernel_image.signed"

    echo "Signing $kernel_image with the DavCOS Secure Boot certificate..."
    sbsign --key "$MOK_KEY" --cert "$WORK_DIR/davcos-mok.pem" \
        --output "$signed_image" "$kernel_image"
    mv -f "$signed_image" "$kernel_image"
    sbverify --cert "$WORK_DIR/davcos-mok.pem" "$kernel_image"
}

sign_kernel "$CACHYOS_KERNEL_DIR/vmlinuz"
sign_kernel "$BASE_KERNEL_DIR/vmlinuz"
mv "$BASE_KERNEL_DIR/vmlinuz" "$BASE_KERNEL_DIR/vmlinuz.alternate"

if [[ ! -s "$CACHYOS_KERNEL_DIR/initramfs.img" ]]; then
    HOME=/tmp dracut --force --no-hostonly --kver "$CACHYOS_KERNEL_RELEASE" \
        --reproducible --zstd "$CACHYOS_KERNEL_DIR/initramfs.img"
fi
if [[ ! -s "$BASE_KERNEL_DIR/initramfs.img" ]]; then
    HOME=/tmp dracut --force --no-hostonly --kver "$BASE_KERNEL_RELEASE" \
        --reproducible --zstd "$BASE_KERNEL_DIR/initramfs.img"
fi

for initramfs in "$CACHYOS_KERNEL_DIR/initramfs.img" "$BASE_KERNEL_DIR/initramfs.img"; do
    [[ -s "$initramfs" ]] || {
        echo "Missing initramfs: $initramfs" >&2
        exit 1
    }
    lsinitrd "$initramfs" >/dev/null
done

install -D -m 0644 "$MOK_CERT_DER" /usr/share/davcos/secureboot/MOK.der

dnf5 -y copr disable bieszczaders/kernel-cachyos
dnf5 clean all

# Enable the deployment-aware BLS reconciler in both production variants.
RECONCILE_SCRIPT="/usr/libexec/davcos/reconcile-kernel-entries"
RECONCILE_UNIT="/usr/lib/systemd/system/davcos-kernel-reconcile.service"
RECONCILE_PATH="/usr/lib/systemd/system/davcos-kernel-reconcile.path"
FINALIZE_HOOK="/usr/libexec/davcos/reconcile-kernel-entries-after-finalize"
FINALIZE_DROPIN="/usr/lib/systemd/system/ostree-finalize-staged.service.d/10-davcos-kernel-reconcile.conf"
[[ -s "$FINALIZE_HOOK" ]] || {
    echo "Missing staged-deployment reconciliation hook." >&2
    exit 1
}
[[ -s "$FINALIZE_DROPIN" ]] || {
    echo "Missing OSTree finalization drop-in." >&2
    exit 1
}
[[ -s "$RECONCILE_SCRIPT" ]] || {
    echo "Missing DavCOS kernel reconciliation script." >&2
    exit 1
}
[[ -s "$RECONCILE_UNIT" ]] || {
    echo "Missing DavCOS kernel reconciliation service." >&2
    exit 1
}
[[ -s "$RECONCILE_PATH" ]] || {
    echo "Missing DavCOS kernel reconciliation path unit." >&2
    exit 1
}
install -d -m 0755 /etc/systemd/system/multi-user.target.wants
ln -sfn "$RECONCILE_UNIT" \
    /etc/systemd/system/multi-user.target.wants/davcos-kernel-reconcile.service
ln -sfn "$RECONCILE_PATH" \
    /etc/systemd/system/multi-user.target.wants/davcos-kernel-reconcile.path

# The additive ExecStopPost hook prepares BLS entries after OSTree has
# finalized a staged deployment, before the next GRUB menu is displayed.

CANONICAL_KERNELS="$(find /usr/lib/modules -mindepth 2 -maxdepth 2 -type f -name vmlinuz -print)"
CANONICAL_COUNT="$(printf '%s\n' "$CANONICAL_KERNELS" | sed '/^$/d' | wc -l)"
if [[ "$CANONICAL_COUNT" -ne 1 ]]; then
    echo "Expected exactly one canonical vmlinuz, found $CANONICAL_COUNT." >&2
    printf '%s\n' "$CANONICAL_KERNELS" >&2
    exit 1
fi
[[ "$CANONICAL_KERNELS" == "$CACHYOS_KERNEL_DIR/vmlinuz" ]] || {
    echo "CachyOS is not the sole canonical bootc kernel." >&2
    exit 1
}
[[ -s "$BASE_KERNEL_DIR/vmlinuz.alternate" ]] || {
    echo "The signed Bazzite alternate kernel is missing." >&2
    exit 1
}

install -d -m 0755 /usr/share/davcos
cat > /usr/share/davcos/kernel-stack.txt <<EOF
Kernel stack: CachyOS default with Bazzite kernel retained as non-canonical alternate
CachyOS kernel: $CACHYOS_KERNEL_RELEASE
Bazzite kernel: $BASE_KERNEL_RELEASE
Boot entries: reconciled after staged finalization and during normal boot
NVIDIA modules: installed only in the NVIDIA image using RPM Fusion
EOF
chmod 0644 /usr/share/davcos/kernel-stack.txt

echo "DavCOS kernel stack preparation completed."
echo "Default kernel: $CACHYOS_KERNEL_RELEASE"
echo "Retained Bazzite kernel: $BASE_KERNEL_RELEASE"
echo "No BLS entries are written during the image build; runtime reconciliation handles retained deployments."
