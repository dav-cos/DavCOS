# Kernel and boot architecture

## Scope and status

DavCOS intends to use the standard CachyOS kernel as its default kernel on both hardware variants while retaining the Bazzite DX kernel as an alternate option:

- AMD variant: Lenovo IdeaPad 5 Pro 14ACN6, Ryzen 5 5600U with Radeon Vega Cezanne.
- NVIDIA variant: MSI Vector 16 HX AI A2XW, Intel CPU and NVIDIA RTX 5080 Laptop GPU.

Both CPUs support x86-64-v3. The selected CachyOS package is the standard `kernel-cachyos` build, not the LTS or server flavor. The tested kernel package is built for the current Fedora 45 base.

**Status:** the isolated CachyOS kernel build and boot have been validated in a UEFI VM. The prototype BLS reconciler processes every retained deployment represented by an original OSTree BLS entry and creates a Bazzite fallback alongside its CachyOS entry. An additive `ExecStopPost` hook runs it against the pending deployment after OSTree finalization, before reboot. VM testing exposed that systemd could not directly execute the helper (`203/EXEC`); invoking it explicitly through `/usr/bin/bash` succeeded and the hook completed its reconciliation. For the inspected current-plus-rollback layout this yields four entries. The multi-deployment implementation has passed synthetic filesystem tests and all four current/rollback × CachyOS/Bazzite boot paths have been manually validated in the installed VM. The reconciler also restores `/boot` to read-only after execution. No production Containerfile has been migrated.

## Current repository implementation

The production image definitions remain deliberately unchanged:

- `Containerfile` builds the AMD image from `ghcr.io/ublue-os/bazzite-dx:stable`.
- `Containerfile.nvidia` uses the same Bazzite DX base and imports the matching Universal Blue NVIDIA Open AKMODS image.
- `build_files/get-akmods-image.sh` resolves the AKMODS image from the kernel installed in the Bazzite DX base.
- The production build workflow checks the MOK signing-key pair and Cosign signing-key pair, but does not yet install or sign the CachyOS kernel or build RPM Fusion NVIDIA modules.

The earlier isolated test-only Containerfiles, scripts, and workflows were removed after their successful validation runs. A new bootable prototype is defined by `Containerfile.kernel-prototype`, `build_files/build-kernel-prototype.sh`, `.github/workflows/build-kernel-prototype.yml`, `system_files/usr/libexec/davcos/reconcile-kernel-entries`, and `system_files/usr/lib/systemd/system/davcos-kernel-reconcile.service`. It builds only from `dev` and publishes to the separate `davcos-kernel-prototype` image name. The boot-time reconciler and the additive OSTree finalization hook are enabled only in this prototype. Their purpose and limits are documented in [DAVCOS-IMPLEMENTATION.md](DAVCOS-IMPLEMENTATION.md).

All regular runtime helpers under `system_files/usr/libexec/davcos/` must retain Git mode `100755`. The OSTree `ExecStopPost` hook is launched directly by systemd, so a helper committed without its executable bit fails before its shebang or script body can run. The prototype workflow checks every file in this directory for executable permissions and runs Bash syntax validation on each helper before the image build.

## Validated image-side kernel layout

The isolated test established the following constraints:

1. Install `kernel-cachyos` together with `kernel-cachyos-devel-matched`.
2. Sign both the CachyOS kernel image and the retained Bazzite kernel image with the DavCOS MOK certificate.
3. Keep exactly one canonical `/usr/lib/modules/<kernel-release>/vmlinuz` in the image. The tested arrangement keeps CachyOS as `vmlinuz` and stores the Bazzite image as `vmlinuz.alternate`.
4. Keep each kernel's `initramfs.img` beside its own module tree.
5. For the NVIDIA variant, build the Open modules against the exact development tree for each kernel and sign all four required modules with the same DavCOS MOK trust anchor.
6. Verify the image with `bootc container lint`.

The rename to `vmlinuz.alternate` is an image-layout convention. The prototype's boot-time reconciler now turns that artifact into a selectable BLS entry after the deployment has successfully booted. The image build itself does not write deployment-specific boot entries.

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
- GRUB loads BLS entries through blscfg. The observed entries are under /boot/loader.0/entries/ and reference kernel/initramfs files under /boot/ostree/.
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

The prototype's reconciler processes all retained OSTree deployments represented by original BLS entries. It obtains deployment roles from `ostree admin status --json`, not `/proc/cmdline`:

- OSTree remains responsible for creating, retaining, and removing deployment entries. DavCOS changes only the `title` field of each original entry; its `options`, `linux`, `initrd`, and other metadata are preserved. The deployment with `pending: true` is Current when one exists; otherwise the deployment with OSTree `index: 0` is Current. All other retained deployments are Rollback. Status records are keyed by `(stateroot, checksum, serial)`: repeated records for the same identity are deduplicated, while pending and index-0 roles are retained even if the same identity appears at multiple indices. The `booted` flag never determines the role, so manually booting a rollback deployment does not rename it to Current. The same role is applied to both kernel choices belonging to a deployment, independent of which kernel is selected.
- For each original BLS entry, the reconciler parses its exact `ostree=` argument and resolves `/sysroot/ostree/boot.<n>/<stateroot>/<boot-checksum>/<serial>`. The `<serial>` symlink points to the corresponding deployment root under `/sysroot/ostree/deploy/<stateroot>/deploy/`. The deployment checksum and boot checksum are distinct and are never treated as interchangeable.
- The deployment root is the source of truth for both kernel trees. The reconciler validates the canonical `vmlinuz` and `initramfs.img`, locates exactly one `vmlinuz.alternate` and its matching `initramfs.img`, and copies the alternate pair into the `/boot/ostree` directory referenced by that deployment's original BLS entry.
- DavCOS creates one separate BLS entry for the alternate Bazzite kernel per retained deployment. Its `options` line is copied byte-for-byte from that deployment's original entry, preserving the complete kernel command line and exact `ostree=` reference.
- Fedora's GRUB `blscfg` orders BLS entries by filename using RPM version comparison (`rpmvercmp`); the BLS `version` and `sort-key` fields do not control this order. Each generated Bazzite fallback retains its parent's OSTree `version` metadata but uses a `~bazzite` filename suffix (for example, `ostree-2~bazzite.conf`). In GRUB's descending order, RPM's special tilde handling places `ostree-2.conf` before `ostree-2~bazzite.conf`. This yields Current CachyOS, Current Bazzite, Rollback CachyOS, Rollback Bazzite. During migration, only the previous DavCOS-generated `<parent>-bazzite.conf`, `<parent>z-bazzite.conf`, and `davcos-<boot-checksum>-bazzite.conf` filenames for retained deployments are removed after their replacements are published; no unrelated stale-deployment cleanup is performed.
- The reconciler discovers `/boot/loader/entries` by resolving `/boot/loader`. It skips stale original entries whose OSTree deployment link no longer exists, but fails closed on broken links, ambiguous kernel layouts, or invalid paths.
- The boot-time service, the BLS path watcher, and the finalization hook are enabled only in the kernel prototype. The path watcher monitors both OSTree bootversion entry directories (`/boot/loader.0/entries` and `/boot/loader.1/entries`) and starts the same reconciler whenever OSTree adds, replaces, or removes BLS entries, including operations such as `ostree admin undeploy` that do not run the staged-finalization service. The service waits two seconds before reading the entries to allow the bootloader transaction to finish. The reconciler publishes alternate and parent BLS files only when their contents differ, so its own writes do not cause an endless activation loop. Both use the same rule: pending deployment if present, otherwise deployment index 0. With two retained deployments, the reconciler produces four choices in this order: Current CachyOS, Current Bazzite, Rollback CachyOS, Rollback Bazzite. More retained deployments produce two choices each, grouped by OSTree deployment order.
- Before changing BLS files, the script calculates the total size of missing or changed alternate artifacts and checks available space on `/boot`, retaining a 32 MiB reserve. It copies all required kernel/initramfs pairs before publishing any BLS changes. A failed copy can leave an unreferenced artifact, but does not publish an entry pointing to a partial file.
- The service uses `PrivateMounts=yes`; the script temporarily remounts `/boot` read-write in that private mount namespace and restores its original read-only state before exiting.
- Leave `bootloader-update.service`, bootupd, shim, and the main GRUB configuration under their existing owners. No `grub2-mkconfig` invocation is used.
- Do not delete stale DavCOS entries or kernel artifacts until deployment retention, rollback, and garbage-collection behavior has been demonstrated.

A newly finalized deployment is intended to receive its Bazzite entry before reboot through the `ExecStopPost` hook. The boot-time service remains as a safety net for first installation, recovery, and rollback. The `ExecStopPost` invocation has been validated in the VM with a staged `bootc upgrade` and controlled service stop. The next tests are a complete reboot into the pending deployment, a subsequent rollback, pruning, and confirmation that `/boot` remains read-only in the host namespace.
Systemd reference: https://www.freedesktop.org/software/systemd/man/latest/systemd.service.html.

## Bootable prototype validation

The prototype has demonstrated that the installed bootc deployment can boot the DavCOS-MOK-signed CachyOS kernel. The next validation target is the automatic alternate-kernel BLS reconciliation and its deployment lifecycle.

The prototype build:
- installs the standard `kernel-cachyos` and matching `kernel-cachyos-devel-matched` packages on the Bazzite DX base;
- signs both kernel images with the DavCOS MOK;
- keeps CachyOS as the sole canonical `vmlinuz` and renames the Bazzite image to `vmlinuz.alternate`;
- ensures both kernel module trees have an `initramfs.img` and parses both archives with `lsinitrd`;
- retains only the public MOK certificate and runs `bootc container lint`.

The workflow publishes the test image to `ghcr.io/dav-cos/davcos-kernel-prototype`, with an immutable full-commit tag and a moving `dev` alias. It does not touch the production `davcos` or `davcos-nvidia` packages or tags.

**Included in the prototype:** a deployment-aware BLS reconciler, invoked both after successful OSTree staged-deployment finalization and during normal boot. It uses `ostree admin status --json` to keep Current assigned to the newest deployment: pending when present, otherwise deployment index 0. The booted flag does not change deployment roles. It creates a Bazzite fallback entry for each retained deployment, copies that deployment's alternate kernel and initramfs into its own `/boot/ostree` directory, and preserves the original `options` line. BLS version fields are kept identical within each kernel pair as metadata. Fedora GRUB orders entries by filename with RPM version comparison, so the generated Bazzite filename uses the `~bazzite` suffix to place it immediately after its CachyOS parent in the descending menu order. With Current and Rollback retained, the order is Current CachyOS, Current Bazzite, Rollback CachyOS, Rollback Bazzite. **Not included:** stale-entry cleanup, NVIDIA modules, or any change to production Containerfiles. The `ExecStopPost` hook has passed the controlled VM invocation test; complete update/rollback/pruning validation remains outstanding.

For VM validation, use a disposable UEFI VM with Secure Boot enabled and the DavCOS MOK already enrolled. Take a snapshot, install the immutable prototype image reference reported in the Actions summary, and boot it. Verify the generated BLS entries and titles, select the Bazzite entry, and confirm `uname -r` and `bootc status`. Also confirm `/boot` remains read-only in the host mount namespace after the service completes. Then test a deployment update and rollback before considering stale-entry cleanup. Do not test this image on the production installation.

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
3. **Implement boot-time reconciliation.** Added to the prototype image. It enumerates retained original BLS entries, resolves each OSTree deployment link, generates the alternate entry for each deployment, and assigns versioned titles. Multi-deployment behavior has passed synthetic filesystem tests and all four current/rollback × CachyOS/Bazzite boot paths have been validated in the installed VM.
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
