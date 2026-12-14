#!/usr/bin/env bash
set -euo pipefail

# Derive the akmods tag from the actual kernel installed in Bazzite DX.
# This avoids hard-coding a kernel version that will become stale after updates.
BASE_IMAGE="${BASE_IMAGE:-ghcr.io/ublue-os/bazzite-dx:stable}"

echo "Inspecting ${BASE_IMAGE} to determine its kernel..." >&2
podman pull "${BASE_IMAGE}" >&2

FEDORA_VERSION="$(
    podman run --rm --entrypoint /usr/bin/rpm "${BASE_IMAGE}" -E '%fedora' |
    tr -d '[:space:]'
)"

if [[ -z "${FEDORA_VERSION}" || "${FEDORA_VERSION}" == "%fedora" ]]; then
    echo "Unable to determine Fedora version from ${BASE_IMAGE}" >&2
    exit 1
fi

mapfile -t KERNEL_PACKAGES < <(
    podman run --rm --entrypoint /usr/bin/rpm "${BASE_IMAGE}" \
        -q --qf '%{VERSION}-%{RELEASE}.%{ARCH}\n' kernel-core |
    sort -u
)

if ((${#KERNEL_PACKAGES[@]} != 1)); then
    printf 'Expected exactly one installed kernel-core package; found %s:\n' \
        "${#KERNEL_PACKAGES[@]}" >&2
    printf '  %s\n' "${KERNEL_PACKAGES[@]}" >&2
    echo "Review the Bazzite DX kernel layout before building the NVIDIA variant." >&2
    exit 1
fi

KERNEL_VERSION="${KERNEL_PACKAGES[0]}"

# Bazzite currently uses the Open Gaming Collective (OGC) kernel.
# Fall back to the main Fedora kernel flavor if the kernel release is not OGC.
if [[ "${KERNEL_VERSION}" == *ogc-lts* ]]; then
    KERNEL_FLAVOR="ogc-lts"
elif [[ "${KERNEL_VERSION}" == *ogc* ]]; then
    KERNEL_FLAVOR="ogc"
else
    KERNEL_FLAVOR="main"
fi

AKMODS_TAG="${KERNEL_FLAVOR}-${FEDORA_VERSION}-${KERNEL_VERSION}"
AKMODS_IMAGE="ghcr.io/ublue-os/akmods-nvidia-open:${AKMODS_TAG}"

echo "Using ${AKMODS_IMAGE}" >&2
podman pull "${AKMODS_IMAGE}" >&2

printf '%s\n' "${AKMODS_IMAGE}"
