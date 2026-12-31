#!/usr/bin/env bash
set -euo pipefail

# Copy the repository's system overlay into the image.
if [[ -d /ctx/system_files ]]; then
    cp -avf /ctx/system_files/. /
fi

DAVCOS_VARIANT="${DAVCOS_VARIANT:-amd}"

install_package_list() {
    local package_file="$1"
    [[ -f "$package_file" ]] || return 0

    mapfile -t packages < <(
        sed 's/#.*//' "$package_file" | awk 'NF { print $1 }'
    )

    if ((${#packages[@]})); then
        echo "Installing packages from ${package_file}: ${packages[*]}"
        dnf5 install -y "${packages[@]}"
    fi
}

install_package_list /ctx/packages/common.txt

case "$DAVCOS_VARIANT" in
    amd|nvidia)
        install_package_list "/ctx/packages/${DAVCOS_VARIANT}.txt"
        ;;
    *)
        echo "Unsupported DAVCOS_VARIANT: $DAVCOS_VARIANT" >&2
        exit 1
        ;;
esac

# Enable the SPICE clipboard bridge for user sessions. The unit itself is
# guarded by the presence of the SPICE virtio-serial port, so it remains
# inactive on physical systems and non-SPICE virtual machines.
install -d /etc/systemd/user/graphical-session.target.wants
ln -sfn /usr/lib/systemd/user/davcos-spice-clipboard.service \
    /etc/systemd/user/graphical-session.target.wants/davcos-spice-clipboard.service

# Example for enabling a system unit:
# systemctl enable podman.socket
