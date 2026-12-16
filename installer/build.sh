#!/usr/bin/env bash

set -exo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE_IMAGE=${BASE_IMAGE:?}
INSTALL_IMAGE_PAYLOAD=${INSTALL_IMAGE_PAYLOAD:?}

# Prepare the live environment and make the installation payload available
# in the container storage embedded in the resulting ISO.
mkdir -p "$(realpath /root)"
mount -o remount,rw /proc/sys

if mountpoint -q /usr/lib/containers/storage; then
    podman save --format oci-archive "${INSTALL_IMAGE_PAYLOAD}" \
        | podman load --storage-opt additionalimagestore=''
else
    podman pull "${INSTALL_IMAGE_PAYLOAD}"
fi

# Apply the Anaconda profile and live-session systemd units.
cp -a /src/system_files/. /
systemctl enable davcos-live-overlay.service

# Prevent Steam from downloading its runtime in the live session.
# This affects only the Live ISO environment; the installed payload is unchanged.
rm -f /etc/xdg/autostart/steam.desktop

systemctl enable davcos-live-overlay.service

# Use a Fedora-signed kernel for Secure Boot compatibility and rebuild the
# initramfs with the dracut live modules required by Titanoboa.
"${SCRIPT_DIR}/titanoboa_hook_preinitramfs.sh"

dnf install -y dracut-live
kernel="$(kernel-install list --json pretty | jq -r '.[] | select(.has_kernel == true) | .version' | head -n1)"
if [[ -z "${kernel}" || ! -d "/usr/lib/modules/${kernel}" ]]; then
    echo "Unable to determine the installed kernel version." >&2
    exit 1
fi

DRACUT_NO_XATTR=1 dracut -v --force --reproducible --no-hostonly \
    --add "dmsquash-live dmsquash-live-autooverlay" \
    "/usr/lib/modules/${kernel}/initramfs.img" "${kernel}"

# Configure the KDE live session.
dnf install -y livesys-scripts
if [[ ! -f /etc/sysconfig/livesys ]]; then
    echo "The livesys-scripts package did not provide /etc/sysconfig/livesys." >&2
    exit 1
fi
sed -i 's/^livesys_session=.*/livesys_session=kde/' /etc/sysconfig/livesys
systemctl enable livesys.service livesys-late.service

# Install Anaconda and configure the bootc installation target.
"${SCRIPT_DIR}/titanoboa_hook_postrootfs.sh"

# Prepare EFI files and Titanoboa metadata.
dnf install -y grub2-efi-x64-cdboot
mkdir -p /boot/efi
cp -av /usr/lib/efi/*/*/EFI /boot/efi/
mkdir -p /usr/lib/bootc-image-builder
cp /src/iso.yaml /usr/lib/bootc-image-builder/iso.yaml

# The fallback EFI loader is expected by the boot media tooling.
cp -v /boot/efi/EFI/fedora/grubx64.efi /boot/efi/EFI/BOOT/fbx64.efi

systemd-firstboot --timezone UTC

# Give ostree/bootc enough temporary space while running from the live overlay.
rm -rf /var/tmp
mkdir -p /var/tmp
cat >/etc/systemd/system/var-tmp.mount <<'EOF'
[Unit]
Description=Large tmpfs for /var/tmp in the live environment
[Mount]
What=tmpfs
Where=/var/tmp
Type=tmpfs
Options=size=50%%,nr_inodes=1m,x-systemd.graceful-option=usrquota
[Install]
WantedBy=local-fs.target
EOF
systemctl enable var-tmp.mount

# systemd-tmpfiles expects /mnt to be a real directory, not a symlink.
rm /mnt
mkdir /mnt

dnf clean all
