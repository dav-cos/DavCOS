# CachyOS kernel and RPM Fusion NVIDIA build

## Production build integration

The production Containerfile and Containerfile.nvidia now share the same kernel build pipeline on dev:

1. build_files/build.sh installs the common DavCOS desktop packages and system overlay.
2. build_files/build-kernel.sh enables the CachyOS COPR and installs the standard kernel-cachyos package plus matching kernel-cachyos-devel-matched package. COPR metadata and package retrieval use bounded retries for transient network/repository transport failures (four attempts with 10/20/40-second backoff, extended DNF timeouts, and no minimum transfer-rate cutoff). Non-transient package/configuration errors fail immediately. CachyOS remains mandatory: if it cannot be installed, the image build fails; there is no Bazzite-only fallback. The script then signs the CachyOS and Bazzite kernel images with the DavCOS MOK, retains Bazzite as vmlinuz.alternate, creates both initramfs images, and enables the deployment-aware GRUB reconciler.
3. The NVIDIA Containerfile additionally runs build_files/install-nvidia.sh before finalization.
4. build_files/finalize-kernel-image.sh removes transient build-time files from /boot only after all kernel and NVIDIA module builds have completed. The kernel and initramfs artifacts remain under /usr/lib/modules for bootc.

Both production images continue to use the same ghcr.io/ublue-os/bazzite-dx:stable base. The AMD image contains no NVIDIA driver stack. The NVIDIA image adds RPM Fusion userspace drivers and NVIDIA Open Kernel Modules built for both kernel releases.

## RPM Fusion NVIDIA Open Kernel Modules

The NVIDIA build uses the stable RPM Fusion akmod-nvidia package and xorg-x11-drv-nvidia-cuda. It defines the following RPM macro in /etc/rpm/macros.nvidia-kmod:

    %_with_kmod_nvidia_open 1

This forces the Open Kernel Module source required by the RTX 5080/Blackwell GPU. The build does not install the separate akmod-nvidia-open package.

Both kernel development trees must be available:

- /usr/src/kernels/<CachyOS-release>
- /usr/src/kernels/<Bazzite-release>

The image build configures the akmods signing paths with the DavCOS MOK pair, runs akmods --force separately for each kernel release, and verifies that nvidia, nvidia_modeset, nvidia_uvm, and nvidia_drm all report the expected DavCOS signer. It also checks that the main module has the Dual MIT/GPL license, confirming the Open Kernel Module variant.

The initramfs for both kernels is rebuilt with the four NVIDIA modules included and parsed with lsinitrd. The private signing key is removed before the image layer is committed; only the public certificate and signed module artifacts remain. The runtime akmods.service is not enabled because kernel and driver updates are delivered as complete bootc image updates with their matching prebuilt modules.

The RPM Fusion post-transaction helper detects OSTree through /etc/os-release and /run/ostree-booted. During akmod-nvidia installation, the build temporarily backs up /etc/os-release and removes only its OSTREE_VERSION field; it does not create /run/ostree-booted. The original file is restored immediately after the transaction and by an EXIT cleanup guard if the build fails. The standard akmods launcher also invokes runuser, which cannot open a PAM session in this build container. The script backs up the installed launcher and temporarily replaces that one invocation with a setpriv wrapper that preserves the akmods UID, primary GID, and supplementary groups. The original launcher is restored and the wrapper removed before the image layer is committed. After akmods compiles each kernel-specific package, the build locates the RPM by its kernel-modules-for-kernel capability and installs that exact local package with rpm --nosignature -Uvh --replacepkgs. This skips only the unsigned RPM container's package signature; the embedded signatures of all four kernel modules remain mandatory and are checked with modinfo against the DavCOS MOK. Transient /boot/vmlinuz-<release> paths are kept until these builds finish because akmods checks that the target kernel is installed before it creates a module RPM.

## Secure Boot build material

Both production Containerfiles require the DavCOS MOK key and matching DER certificate as BuildKit secrets. The public certificate is installed at /usr/share/davcos/secureboot/MOK.der for the installed-system enrollment helper. The private key is used only while signing the kernel and NVIDIA modules and is not retained in the image.

For local builds, provide the matching files through environment variables:

    export DAVCOS_MOK_KEY_FILE=/path/to/DavCOS-MOK.key
    export DAVCOS_MOK_CERT_FILE=/path/to/MOK.der

    just build
    ./build_files/build-nvidia.sh

The GitHub image workflow uses the same BuildKit secret mounts. Pull-request builds create an ephemeral key pair because those images are not published; branch builds use the established DavCOS MOK pair. The workflow validates that the public and private keys match before building.

## Build and verification

The normal image workflow builds both variants:

- ghcr.io/dav-cos/davcos:develop from dev
- ghcr.io/dav-cos/davcos-nvidia:develop from dev

The corresponding main builds publish latest; stable remains a manual promotion from main.

After the first successful build, install the immutable develop image in a disposable UEFI/Secure Boot VM. Verify the common kernel and GRUB integration:

    bootc status
    uname -r
    grub2-editenv /boot/grub2/grubenv list
    find /boot/grub2/davcos-entries -maxdepth 1 -type f -name '*.conf' -print
    systemctl status davcos-kernel-reconcile.service
    findmnt /boot

Confirm that the menu contains Current CachyOS, Current Bazzite, Rollback CachyOS, and Rollback Bazzite. Treat `/boot/loader/entries/` as strictly read-only: verify that its file contents and metadata are not changed by reconciliation. Test all four boot paths and verify that `/boot` is read-only again after reconciliation.

For the NVIDIA image, also verify both kernel module sets and their signatures:

    for kernel in /usr/lib/modules/*; do
        release="${kernel##*/}"
        for module in nvidia nvidia_modeset nvidia_uvm nvidia_drm; do
            modinfo -k "$release" -F signer "$module"
        done
    done
    nvidia-smi

The module signer must be the DavCOS Secure Boot certificate. On the MSI Vector 16 HX AI A2XW, validate the RTX 5080, Wayland session, CUDA/NVENC, suspend/resume, external displays, and both kernel choices with Secure Boot enabled.

## Validation status

The integrated production build has completed successfully. CachyOS retrieval is mandatory; transient COPR/DNF transport failures receive bounded retries, while persistent or non-transient failures stop the build without publishing a Bazzite-only image. The AMD production image has passed all four Current/Rollback × CachyOS/Bazzite boot paths in a UEFI VM with Secure Boot enabled. The original OSTree BLS entries remain read-only during reconciliation.

NVIDIA hardware validation remains pending on the MSI Vector 16 HX AI A2XW with its RTX 5080 Laptop GPU. Also pending are deployment update/rollback/pruning tests and BTRFS snapshot and rollback validation.
