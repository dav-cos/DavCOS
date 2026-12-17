# Kernel and boot architecture

## Scope and status

DavCOS intends to use the standard CachyOS kernel as its default kernel on both hardware variants while retaining the Bazzite DX kernel as an alternate option:

- AMD variant: Lenovo IdeaPad 5 Pro 14ACN6, Ryzen 5 5600U with Radeon Vega Cezanne.
- NVIDIA variant: MSI Vector 16 HX AI A2XW, Intel CPU and NVIDIA RTX 5080 Laptop GPU.

Both CPUs support x86-64-v3. The selected CachyOS package is the standard `kernel-cachyos` build, not the LTS or server flavor. The tested kernel package is built for the current Fedora 45 base.

**Status:** the kernel and NVIDIA module build/signing path has passed isolated CI validation. No production Containerfile has been migrated, and no alternate-kernel GRUB entry has been implemented or tested on hardware.

## Current repository implementation

The production image definitions remain deliberately unchanged:

- `Containerfile` builds the AMD image from `ghcr.io/ublue-os/bazzite-dx:stable`.
- `Containerfile.nvidia` uses the same Bazzite DX base and imports the matching Universal Blue NVIDIA Open AKMODS image.
- `build_files/get-akmods-image.sh` resolves the AKMODS image from the kernel installed in the Bazzite DX base.
- The production build workflow checks the MOK signing-key pair and Cosign signing-key pair, but does not yet install or sign the CachyOS kernel or build RPM Fusion NVIDIA modules.

The isolated test-only Containerfiles, scripts, and workflows were removed after the successful validation runs. Their results are summarized in [DAVCOS-IMPLEMENTATION.md](DAVCOS-IMPLEMENTATION.md).

## Validated image-side kernel layout

The isolated test established the following constraints:

1. Install `kernel-cachyos` together with `kernel-cachyos-devel-matched`.
2. Sign both the CachyOS kernel image and the retained Bazzite kernel image with the DavCOS MOK certificate.
3. Keep exactly one canonical `/usr/lib/modules/<kernel-release>/vmlinuz` in the image. The tested arrangement keeps CachyOS as `vmlinuz` and stores the Bazzite image as `vmlinuz.alternate`.
4. Keep each kernel's `initramfs.img` beside its own module tree.
5. For the NVIDIA variant, build the Open modules against the exact development tree for each kernel and sign all four required modules with the same DavCOS MOK trust anchor.
6. Verify the image with `bootc container lint`.

The rename to `vmlinuz.alternate` is only an image-layout convention. It does not create a boot entry and must not be advertised as a working recovery mechanism until the bootloader integration is implemented and boot-tested.

## bootc, GRUB, and bootupd responsibilities

DavCOS currently inherits the Bazzite DX boot stack: UEFI Secure Boot with shim and GRUB, managed through the bootc/bootupd installation path.

The responsibilities must remain separated:

- **bootc deployments:** bootc manages the operating-system deployments and their boot entries. The previous deployment shown by the Bazzite GRUB menu is a deployment rollback target, not a second kernel from the current deployment.
- **Kernel images:** the bootc split-kernel layout expects a canonical kernel image and its initramfs in the module tree. The image-side test confirmed the single-canonical-kernel constraint.
- **bootupd:** bootupd manages bootloader installation and bootloader payload updates. The current bootc bootloader documentation states that bootc invokes bootupd during installation; it does not automatically run `bootupctl update` after installation. DavCOS must not assume that adding kernel-selection logic also updates shim or GRUB binaries.
- **Secure Boot:** shim/GRUB must accept the signed kernel through the enrolled DavCOS MOK. NVIDIA kernel modules must also carry signatures trusted by the same enrolled certificate.

References:
- [bootc bootloader documentation](https://bootc.dev/bootc/bootc-bootloaders.7.html)
- [bootupd project scope](https://github.com/coreos/bootupd)
- [Bazzite rollback documentation](https://docs.bazzite.gg/Installing_and_Managing_Software/Updates_Rollbacks_and_Rebasing/rolling_back_system_updates/)

The exact GRUB configuration, BLS entry format, mount paths, and lifecycle hooks must be inspected on a freshly installed DavCOS deployment before implementation. Do not hard-code paths or assume that a generic `grub2-mkconfig` invocation is safe on the bootc-managed system.

## RakuOS reference and what DavCOS should reuse

The inspected RakuOS implementation is [RakuOS/rakuos-base at commit 3c641ba2156a65f090fee886430282da32f0c4e6](https://github.com/RakuOS/rakuos-base/tree/3c641ba2156a65f090fee886430282da32f0c4e6).

Its `build_files/kernels.sh` documents the same bootc constraint and implements `stash_alternate_kernels()`: the default kernel keeps `vmlinuz`, while non-default kernel images are renamed to `vmlinuz.alternate`. Its build scripts also enable services named `rakuos-bootloader-update.service`, `rakuos-rescue-entries.service`, and `rakuos-kernel-select.service`.

The inspected RakuOS base build script explicitly comments that bootupd's bootloader updater fails for RakuOS and that a RakuOS-specific service keeps shim and GRUB updated. The implementation of those services is not contained in the inspected `rakuos-base` source snapshot; their behavior must not be inferred from their names alone.

DavCOS should reuse the **architectural idea** of retaining multiple signed kernels and providing explicit kernel selection, not import the complete RakuOS core or assume its bootloader services are portable to Bazzite/bootc.

## Proposed DavCOS component

Create a dedicated `davcos-kernel` component. It should be independent of RakuOS packages and have clearly separated build-time and runtime responsibilities.

### Build-time responsibilities

- Install the standard CachyOS kernel and its matching development package.
- Keep the Bazzite DX kernel as the alternate kernel.
- Sign both kernel images using the DavCOS MOK key supplied only during the build.
- Generate and validate a separate initramfs for each kernel.
- For the NVIDIA image, build and install RPM Fusion Open Kernel Modules for both kernel releases, then verify their signatures.
- Leave one canonical `vmlinuz` for bootc and store the alternate kernel image under a non-canonical filename.
- Retain only the public MOK certificate in the image.
- Remove build-only repository configuration and temporary private-key material before the image layer is committed.

### Runtime responsibilities

The exact mechanism remains to be designed against the installed system. The component is expected to:

- Discover the kernels belonging to the active bootc deployment.
- Create a selectable boot entry for the alternate kernel without replacing or corrupting bootc's deployment entries.
- Preserve the kernel command line required by the active deployment, including root filesystem, encryption, console, and OSTree/bootc arguments.
- Ensure the alternate entry references the correct kernel and initramfs from the same deployment.
- Keep the default kernel selection explicit and provide a safe timeout/menu behavior.
- Reconcile entries after a new deployment, update, rollback, or removal of an old deployment.
- Remove stale entries only after confirming that no retained deployment depends on their files.
- Keep shim/GRUB binary updates separate from kernel-entry synchronization and coordinate with bootupd rather than silently replacing its role.

A CLI may expose operations such as listing available kernels and selecting the default kernel. Exact command names and persistent state format should be chosen only after the boot-entry prototype is validated.

## Critical design distinction: kernel fallback vs deployment rollback

These are two different recovery mechanisms and both should remain available:

1. **Kernel fallback:** boot the Bazzite kernel from the same bootc deployment that normally starts with CachyOS. This helps isolate a kernel-specific regression while keeping the same userspace deployment.
2. **Deployment rollback:** boot a previous bootc deployment, which may contain an older userspace and older kernel set. This is the existing bootc/Bazzite rollback mechanism.

The GRUB menu must make the distinction understandable. A Bazzite kernel entry must not accidentally point to the previous deployment, and a previous-deployment entry must continue to be generated and maintained by bootc.

## Update and rollback lifecycle requirements

The implementation must be deployment-aware rather than treating `/boot` as a static directory.

For every new deployment, verify that:

- The CachyOS default kernel, Bazzite alternate kernel, and their initramfs files belong to that deployment.
- The required signed kernel and NVIDIA module artifacts are present.
- The new deployment receives valid boot entries for its available kernels.
- The previous deployment's boot entries remain valid for the bootc rollback window.
- A rollback restores the correct deployment and does not leave a stale kernel entry pointing into a removed deployment.
- Garbage collection does not remove kernel/initramfs files still referenced by a retained deployment or boot entry.
- Updating shim or GRUB through bootupd does not erase or invalidate DavCOS kernel-selection entries.

Do not implement automatic cleanup until the retention and rollback behavior has been demonstrated in a VM.

## Implementation sequence

1. **Inspect an installed Bazzite/DavCOS system.** Record the actual EFI System Partition and `/boot` mount layout, bootupd state, GRUB version/configuration, BLS entries, OSTree/bootc deployment identifiers, kernel arguments, and how the previous deployment entry is represented.
2. **Inspect lifecycle hooks.** Determine when bootc creates, stages, activates, rolls back, and removes deployments. Identify a reliable systemd or bootc-supported integration point without modifying bootloader state during an image build.
3. **Build a minimal boot-entry prototype.** In a disposable UEFI VM with Secure Boot enabled, add one alternate-kernel entry for the current deployment. Do not yet add automatic cleanup or change the default kernel.
4. **Validate Secure Boot.** Confirm shim/GRUB accepts the DavCOS-signed alternate kernel and that the kernel loads the expected initramfs.
5. **Validate deployment operations.** Test update, reboot, rollback, deployment pinning/removal, and bootloader updates. Confirm both kernel choices remain correct for every retained deployment.
6. **Implement `davcos-kernel`.** Package the validated entry-generation, selection, and reconciliation logic with explicit failure handling and diagnostics.
7. **Integrate production images.** Migrate the AMD image first, then add RPM Fusion NVIDIA Open modules to the NVIDIA image.
8. **Validate on target hardware.** Test the Lenovo AMD system and the MSI RTX 5080 system with Secure Boot enabled, including kernel selection, suspend/resume, graphics, networking, and recovery.

## Non-goals and safety constraints

- Do not disable Secure Boot.
- Do not copy private signing keys into OCI image layers, the installed filesystem, or the Git repository.
- Do not replace bootupd or mask its services until a demonstrated incompatibility requires a separately reviewed design.
- Do not regenerate the complete GRUB configuration blindly from an image build or runtime service.
- Do not treat `vmlinuz.alternate` as bootable merely because the file exists.
- Do not remove bootc deployment entries or change the existing deployment rollback behavior.
- Do not integrate CachyOS into production until the alternate-kernel entry and deployment lifecycle have passed VM tests.

## Current next action

The next concrete task is a read-only inspection of the boot state on an installed Bazzite-derived system and a disposable VM. Capture the EFI/boot mount layout, `bootupctl status`, GRUB/BLS files, `ostree admin status` or the corresponding bootc deployment status, and the active kernel command line. Use that evidence to choose the entry-generation mechanism before writing the runtime component.
