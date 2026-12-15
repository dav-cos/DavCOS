#!/usr/bin/env bash

set -exo pipefail

source /etc/os-release
: "${INSTALL_IMAGE_PAYLOAD:?INSTALL_IMAGE_PAYLOAD is required}"

PACKAGES=(
    firefox
    anaconda-live
    libblockdev-btrfs
    libblockdev-lvm
    libblockdev-dm
    libblockdev-mpath
    udisks2-btrfs
    gparted
)

dnf install -qy --enable-repo=fedora-cisco-openh264 --allowerasing "${PACKAGES[@]}"

mkdir -p /var/lib/rpm-state /usr/share/anaconda
echo "DavCOS release ${VERSION_ID:-unknown}" >/etc/system-release

# Anaconda installs the exact OCI image selected by the workflow. The source
# is embedded in the live image's containers-storage, so installation does
# not depend on downloading the payload again.
cat >>/usr/share/anaconda/interactive-defaults.ks <<EOF

%pre --erroronfail
mkdir -p /tmp/anacoda_custom_logs
%end

bootc --source-imgref=containers-storage:${INSTALL_IMAGE_PAYLOAD} --target-imgref=${INSTALL_IMAGE_PAYLOAD}
bootloader --append "rootflags=compress=zstd:1"

%include /usr/share/anaconda/post-scripts/set-user-home.ks
%include /usr/share/anaconda/post-scripts/disable-fedora-flatpak.ks
%include /usr/share/anaconda/post-scripts/restore-selinux-labels.ks
%include /usr/share/anaconda/post-scripts/set-vconsole-keymap.ks

EOF

# Disable update/maintenance services that should not run from a temporary
# live session.
for service in \
    rpm-ostree-countme.service \
    rpm-ostreed-automatic.timer \
    podman-auto-update.timer; do
    if systemctl list-unit-files "${service}" >/dev/null 2>&1; then
        systemctl disable "${service}"
    fi
done

# rpm-ostree must not be used to modify the immutable live environment.
rm -f /usr/bin/rpm-ostree
dnf clean all
