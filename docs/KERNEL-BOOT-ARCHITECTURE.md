# Kernel and boot architecture

## Scope and status

DavCOS intends to use the standard CachyOS kernel as its default kernel on both hardware variants while retaining the Bazzite DX kernel as an alternate option:

- AMD variant: Lenovo IdeaPad 5 Pro 14ACN6, Ryzen 5 5600U with Radeon Vega Cezanne.
- NVIDIA variant: MSI Vector 16 HX AI A2XW, Intel CPU and NVIDIA RTX 5080 Laptop GPU.

Both CPUs support x86-64-v3. The selected CachyOS package is the standard `kernel-cachyos` build, not the LTS or server flavor. The tested kernel package is built for the current Fedora 45 base.

**Status:** the isolated CachyOS kernel build and boot have been validated in a UEFI VM. The prototype reconciler now keeps OSTree-owned BLS files separate from the GRUB menu entries: original entries remain under `/boot/loader/entries/`, while a complete generated menu is published under `/boot/grub2/davcos-entries/` and selected through GRUB's `blsdir` environment variable. This prevents Bazzite alternate-kernel entries from being scanned as OSTree deployment entries. The generated menu uses deterministic numeric filenames to order Current CachyOS, Current Bazzite, Rollback CachyOS, and Rollback Bazzite. Visible titles follow `DavCOS (<release>)` for Current and `DavCOS Rollback (<release>)` for Rollback, with the kernel release identifying CachyOS or Bazzite. Original OSTree entry titles use the CachyOS form; their kernel paths and command lines remain unchanged. The boot-time service, finalization hook, and path watcher remain isolated to the prototype. The new isolated-directory implementation still requires VM validation before it can be considered complete; no production Containerfile has been migrated.

## Current repository implementation

The production image definitions remain deliberately unchanged:

- `Containerfile` builds the AMD image from `ghcr.io/ublue-os/bazzite-dx:stable`.
- `Containerfile.nvidia` uses the same Bazzite DX base and imports the matching Universal Blue NVIDIA Open AKMODS image.
- `build_files/get-akmods-image.sh` resolves the AKMODS image from the kernel installed in the Bazzite DX base.
- The production build workflow checks the MOK signing-key pair and Cosign signing-key pair, but does not yet install or sign the CachyOS kernel or build RPM Fusion NVIDIA modules.

The bootable prototype is defined by `Containerfile.kernel-prototype`, `build_files/build-kernel-prototype.sh`, `.github/workflows/build-kernel-prototype.yml`, `system_files/usr/libexec/davcos/reconcile-kernel-entries`, and the related systemd units. It builds only from `dev` and publishes to the separate `davcos-kernel-prototype` image name. Its reconciler reads OSTree-owned entries, resolves each deployment link, copies the Bazzite alternate kernel artifacts, and creates a complete GRUB-only BLS directory. The GRUB environment variable `blsdir=grub2/davcos-entries` directs `blscfg` to that directory instead of OSTree's `/boot/loader/entries/`. OSTree's original entries are retained and have only their `title` fields normalized; their kernel paths and complete `options` lines remain unchanged. The separate GRUB directory contains a CachyOS and Bazzite entry for each retained deployment and is atomically staged before publication. Distinct descending numeric filename prefixes enforce the complete menu order directly: Current CachyOS, Current Bazzite, then each Rollback deployment's CachyOS and Bazzite entries. Every generated entry has its own numeric prefix; the ordering does not depend on RPM's special tilde comparison.

The boot-time reconciler and additive OSTree finalization hook are enabled only in this prototype. The path unit watches both versioned OSTree BLS directories and the UEFI and BIOS GRUB environment-block locations; changes to the latter trigger a check that restores the expected `blsdir` selection if needed. The service uses a private mount namespace to preserve the host's read-only `/boot` state. See [CachyOS prototype build notes](KERNEL-PROTOTYPE-BUILD.md) for the detailed lifecycle and validation procedure.

All regular runtime helpers under `system_files/usr/libexec/davcos/` must retain Git mode `100755`. The prototype workflow checks every helper for executable permissions and runs Bash syntax validation before the image build.

## Validated image-side kernel layout

The isolated test established the following constraints:

1. Install `kernel-cachyos` together with `kernel-cachyos-devel-matched`.
2. Sign both the CachyOS kernel image and the retained Bazzite kernel image with the DavCOS MOK certificate.
3. Keep exactly one canonical `/usr/lib/modules/<kernel-release>/vmlinuz` in the image. The tested arrangement keeps CachyOS as `vmlinuz` and stores the Bazzite image as `vmlinuz.alternate`.
4. Keep each kernel's `initramfs.img` beside its own module tree.
5. For the NVIDIA variant, build the Open modules against the exact development tree for each kernel and sign all four required modules with the same DavCOS MOK trust anchor.
6. Verify the image with `bootc container lint`.

The rename to `vmlinuz.alternate` is an image-layout convention. The prototype's boot-time reconciler now turns that artifact into a selectable BLS entry after the deployment has successfully booted. The image build itself does not write deployment-specific boot entries.

## Fedora GRUB 2.12 BLS and environment-block behavior

Fedora's GRUB BLS implementation selects the entry directory through the `blsdir`
environment variable. The value is relative to the boot filesystem; for this
prototype it is `grub2/davcos-entries`. If `blsdir` is absent, GRUB falls back
to its default `loader/entries` directory.

The BLS parser scans `.conf` files and creates a Linux menu item when it finds
a `linux` directive (or a UKI item when it finds `efi`). The kernel command
line is taken from `options` (or the configured default kernel options), and
one or more `initrd` directives are accepted. Fedora's GRUB implementation
orders entries by their filenames using RPM version comparison; the BLS
`version` field is not the ordering mechanism. DavCOS therefore keeps its
distinct, fixed-width numeric filename prefixes. No change to that ordering
scheme is required.

The GRUB environment-block location is platform-dependent:

- UEFI Fedora GRUB first loads `${config_directory}/grubenv`, which for this
  installation is `/boot/efi/EFI/fedora/grubenv`. Only if that file is absent
  does the generated configuration fall back to `$prefix/grubenv`.
- BIOS uses `/boot/grub2/grubenv`.

The reconciler must write the environment block that the active GRUB
configuration actually loads. Writing only `/boot/grub2/grubenv` on this UEFI
system leaves `blsdir` unchanged from GRUB's perspective: GRUB continues to
scan the default OSTree `loader/entries` directory, which explains why the
generated Bazzite entries are not shown even though the files exist in
`/boot/grub2/davcos-entries/`.

The runtime helper now selects the UEFI path when
`/sys/firmware/efi` exists, verifies that `/boot/efi` is mounted, and uses the
BIOS path otherwise. The systemd path unit watches both locations, while the
service requires both boot filesystems to be mounted before reconciliation.

References:
- [Fedora Boot Loader Specification by Default](https://fedoraproject.org/wiki/Changes/BootLoaderSpecByDefault)
- [Fedora GRUB configuration layout](https://fedoraproject.org/wiki/Changes/UnifyGrubConfig)
- [GRUB 2 source](https://github.com/rhboot/grub2)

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

The installed BLS format and mount paths have been inspected in the prototype VM. The path watcher uses systemd's inotify-based `PathChanged=` monitoring on both versioned entries directories; directory monitoring observes changes to files directly inside those directories, not recursive changes below them. Runtime code must still validate them before writing and must not assume that a generic `grub2-mkconfig` invocation is safe on the bootc-managed system.

## Installed-system lifecycle inspection

A read-only inspection was completed on an installed UEFI DavCOS development system on 2026-12-21. The observed system reports the following:

- bootc 1.17.1, bootupd 0.3.2, GRUB 2.12, and shim 16.1.
- bootupctl status reports the EFI component installed and up to date.
- At the time of this inspection, GRUB loaded BLS entries through blscfg from the active OSTree directory under /boot/loader.0/entries/, with kernel/initramfs files under /boot/ostree/. The revised prototype changes the GRUB blsdir to the separate /boot/grub2/davcos-entries/ directory; OSTree continues to own the original entries.
- /boot is an ext4 filesystem mounted read-only during normal operation; the EFI System Partition is mounted read-write at /boot/efi.
- The prototype boots CachyOS `7.4.0-1.cachyos1.fc45.x86_64`; its Bazzite alternate is `7.3.9-ogc1.1.fc45.x86_64` under `/usr/lib/modules`.
- The two original BLS entries represented the current and rollback OSTree deployments, and both pointed to CachyOS kernels. Their `ostree=` arguments identify different deployments and must be preserved exactly.
- The Bazzite alternate kernel and its dracut initramfs are not owned by an RPM after the build script renames the kernel to `vmlinuz.alternate`.
- ostree-remount.service is enabled and active.
- bootloader-update.service is enabled. Its effective commands include bootupctl update and bootupctl migrate-static-grub-config, the latter supplied by an existing vendor drop-in. DavCOS must preserve this service and its ordering.

### OSTree service behavior

The installed ostree-finalize-staged.service is a static, RemainAfterExit=yes unit. Its ExecStop command is ostree admin finalize-staged. It requires /sysroot, /boot, and /etc, and its unit explicitly allows writes to /sysroot and /boot while keeping /etc read-only. This is a shutdown-time finalization step, not a regular boot-time service.

The installed ostree-boot-complete.service is conditionally activated. Its conditions include the OSTree boot command line and specific completion/failure markers. In the inspected boot it was skipped because none of its trigger conditions were met. It is therefore not a universal deployment synchronization hook.

### Additive ExecStopPost hook

Systemd guarantees that ExecStopPost= commands run after the service's stop operation, including after configured ExecStop= commands. It also exposes SERVICE_RESULT, EXIT_CODE, and EXIT_STATUS to the post-stop command. This makes an additive drop-in for ostree-finalize-staged.service a plausible place to invoke a lightweight DavCOS reconciliation command after OSTree has attempted staged finalization.

The additive hook is implemented and has been exercised successfully in the disposable UEFI/Secure Boot VM. Direct execution of the helper from systemd failed with `203/EXEC`, although the file was executable and its SELinux label matched the expected path context. Changing `ExecStopPost` to invoke `/usr/bin/bash` explicitly resolved the failure. The helper checks `SERVICE_RESULT=success` and skips reconciliation for any other result. It deliberately does not require `EXIT_CODE` or `EXIT_STATUS`: a VM update test showed both unset while `SERVICE_RESULT=success`, which is expected for this `RemainAfterExit=yes` oneshot unit without a main process. Reconciliation remains best-effort so a BLS-generation failure cannot turn successful OSTree finalization into a failed stop operation. The corrected guard is covered by a workflow assertion; a fresh staged-update test is still required. The following lifecycle cases remain to be validated:

1. The hook runs after `ostree admin finalize-staged` and sees the finalized pending deployment.
2. The pending deployment and the previous booted deployment both receive the correct CachyOS and Bazzite entries before reboot.
3. The helper can write BLS artifacts in its private mount namespace while the host `/boot` remains read-only.
4. A stop with no pending deployment and a failed finalization both leave existing boot entries untouched.
5. The extra work completes within the shutdown budget and does not interfere with a safe reboot.

The prototype installs an additive `ExecStopPost` drop-in at `system_files/usr/lib/systemd/system/ostree-finalize-staged.service.d/10-davcos-kernel-reconcile.conf`. Its helper launches the reconciler in a private mount namespace without a booted/pending selector. Both the finalization hook and boot-time service use the same deployment-role rule: the pending deployment is Current when present; otherwise OSTree deployment index 0 is Current. This keeps Current tied to the newest deployment in OSTree boot order even when the user manually boots a rollback deployment. Both paths preserve the host `/boot` mount as read-only. The hook was validated in the VM by staging an update and stopping `ostree-finalize-staged.service`; the explicit `/usr/bin/bash` invocation ran after OSTree finalization. A full update/rollback/pruning lifecycle test remains outstanding.

### Revised lifecycle design

The reconciler processes all retained deployments represented by valid original OSTree BLS entries. It obtains deployment roles from `ostree admin status --json`, not `/proc/cmdline`:

- OSTree remains responsible for creating, retaining, and removing its deployment entries. DavCOS changes only the `title` field of original entries; their `options`, `linux`, `initrd`, and other metadata are preserved. The pending deployment is Current when present; otherwise the deployment at OSTree `index: 0` is Current. All other retained deployments are Rollback. Repeated status records are deduplicated by `(stateroot, checksum, serial)`, preserving pending and index-0 role information. The booted flag never determines the role.
- Each original BLS `ostree=` reference is resolved through `/sysroot/ostree/boot.<n>/<stateroot>/<boot-checksum>/<serial>` to the actual deployment directory. The boot checksum and deployment checksum are distinct and are never treated as interchangeable. Multiple boot-link serials that resolve to the same deployment are represented by one generated kernel pair; the reference whose serial matches the deployment-directory serial is preferred.
- The deployment root is the source of truth for both kernel trees. The reconciler validates the canonical CachyOS kernel and initramfs, locates exactly one Bazzite `vmlinuz.alternate` and its matching `initramfs.img`, and copies the alternate pair into that deployment's existing `/boot/ostree` artifact directory.
- Original OSTree BLS files remain in `/boot/loader/entries/`. DavCOS normalizes their titles to `DavCOS (CachyOS <release>)` or `DavCOS Rollback (CachyOS <release>)`; no boot arguments or kernel paths are changed.
- DavCOS writes both kernel choices for every retained deployment into the dedicated `/boot/grub2/davcos-entries/` directory. The directory is not scanned by OSTree. GRUB's `blsdir` variable is set to the boot-device-relative path `grub2/davcos-entries`, causing `blscfg` to load only the DavCOS menu directory. The generated BLS copies preserve each source entry's exact `options` line and `version` metadata.
- Generated filenames use distinct, fixed-width descending numeric prefixes rather than OSTree's variable entry numbers. Each deployment receives two consecutive positions: CachyOS first, then Bazzite. The Current deployment receives the highest pair; Rollback deployments follow in OSTree index order. This makes the complete menu order explicit without relying on a `~bazzite` suffix. The prototype workflow validates the exact filename templates and tests the resulting descending order with a regression fixture.
- The generated directory is staged completely and swapped into place only after all kernel artifacts are copied. The reconciler refuses to replace an existing directory unless it contains the DavCOS ownership marker. It updates the platform-active GRUB environment block only when `blsdir` differs from the expected value.
- During migration, only legacy DavCOS Bazzite fallback files (`davcos-*.conf`, `*-bazzite.conf`, and `*~bazzite.conf`) are removed from OSTree's BLS directory, and only after the new GRUB directory and `blsdir` setting are published. OSTree-owned original entries and duplicate deployment links are not deleted by the reconciler.
- The path unit watches both OSTree bootversion entry directories and both known GRUB environment-block locations. This catches deploy/undeploy changes and repairs a changed GRUB directory selection. The service waits two seconds for OSTree transactions to settle; a repeated run does not rewrite `grubenv` when `blsdir` is already correct.
- Before changing boot files, the script checks the required alternate-artifact space and preserves a 32 MiB reserve. It uses `PrivateMounts=yes` to temporarily remount `/boot` read-write in its private mount namespace and restores the host's original read-only state.
- Leave `bootloader-update.service`, bootupd, shim, and the main GRUB configuration under their existing owners. No `grub2-mkconfig` invocation is used.

A newly finalized deployment is intended to receive both kernel choices before reboot through the `ExecStopPost` hook. The boot-time service remains a safety net for first installation, recovery, and deployment operations such as `ostree admin undeploy`. The new GRUB-only BLS directory and role ordering require a fresh disposable-VM test before the implementation is considered validated.

A newly finalized deployment is intended to receive its Bazzite entry before reboot through the `ExecStopPost` hook. The boot-time service remains as a safety net for first installation, recovery, and rollback. The `ExecStopPost` invocation has been validated in the VM with a staged `bootc upgrade` and controlled service stop. The next tests are a complete reboot into the pending deployment, a subsequent rollback, pruning, and confirmation that `/boot` remains read-only in the host namespace.
Systemd reference: https://www.freedesktop.org/software/systemd/man/latest/systemd.service.html.

## Bootable prototype validation

The prototype build:
- installs the standard `kernel-cachyos` and matching `kernel-cachyos-devel-matched` packages on the Bazzite DX base;
- signs both kernel images with the DavCOS MOK;
- keeps CachyOS as the sole canonical `vmlinuz` and renames the Bazzite image to `vmlinuz.alternate`;
- ensures both kernel module trees have an `initramfs.img` and parses both archives with `lsinitrd`;
- retains only the public MOK certificate and runs `bootc container lint`.

The workflow publishes the test image to `ghcr.io/dav-cos/davcos-kernel-prototype`, with an immutable full-commit tag and a moving `dev` alias. It does not touch the production `davcos` or `davcos-nvidia` packages or tags.

**Included in the prototype:** a deployment-aware reconciler invoked after successful OSTree staged-deployment finalization and during normal boot. It creates a separate GRUB BLS directory containing CachyOS and Bazzite choices for each retained deployment, then points GRUB's `blsdir` variable at that directory. The original OSTree entries remain separate and have their titles normalized to the DavCOS naming scheme. Distinct descending numeric filename prefixes enforce the menu order. **Not included:** stale kernel-artifact cleanup, NVIDIA modules, or any change to production Containerfiles. The finalization hook has previously passed its controlled invocation test; the revised GRUB-directory design still needs a fresh VM validation.

For VM validation, use a disposable UEFI VM with Secure Boot enabled and the DavCOS MOK already enrolled. Take a snapshot, install the immutable prototype image reference reported in the Actions summary, and boot it. On UEFI, confirm `grub2-editenv /boot/efi/EFI/fedora/grubenv list` reports `blsdir=grub2/davcos-entries`, verify the four generated entries and their titles, and confirm `/boot/loader/entries/` contains only OSTree-owned entries (no DavCOS Bazzite fallback files). Select both kernel choices for Current and Rollback and verify `uname -r` and `bootc status`. Also confirm `ostree admin status --json` does not gain additional records merely because the Bazzite menu entries exist, and that `/boot` remains read-only in the host mount namespace. Test deployment update, rollback, and pruning before considering stale-artifact cleanup. Do not test this image on the production installation.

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

- Discover the kernels belonging to every retained bootc deployment represented by a valid original OSTree BLS entry.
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

1. **Inspect an installed Bazzite/DavCOS system.** Completed for the UEFI prototype VM; actual EFI, `/boot`, GRUB, BLS, OSTree, and kernel artifact layout has been recorded.
2. **Validate a manual alternate-kernel entry.** Completed in the disposable VM; the Bazzite kernel successfully booted the same OSTree deployment as CachyOS.
3. **Implement boot-time reconciliation.** The prototype now enumerates retained original BLS entries, resolves each OSTree deployment link, generates a complete isolated GRUB BLS directory, and normalizes the original OSTree titles. Synthetic fixtures cover deployment identity deduplication, serial-alias selection, and deterministic menu ordering. The isolated-directory implementation still needs a fresh UEFI/Secure Boot VM test.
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

The four current/rollback × CachyOS/Bazzite boot paths and `/boot` read-only restoration have been validated in the disposable UEFI/Secure Boot VM. The next boot-lifecycle tests are deployment update, rollback, and pruning. Do not implement stale-entry cleanup or integrate the component into production until those tests pass.
