#!/usr/bin/env bash
set -euo pipefail

# bootc manages /boot per deployment. Kernel and initramfs artifacts remain
# under /usr/lib/modules; remove transient files produced by RPM scriptlets
# only after all kernel-specific akmods have been built and installed.
if [[ -d /boot ]]; then
    find /boot -mindepth 1 -maxdepth 1 -exec rm -rf -- {} +
fi

echo "Removed transient build-time /boot artifacts; bootc will populate /boot per deployment."
