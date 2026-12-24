# DavCOS

DavCOS is a custom Linux distribution based on **Bazzite DX**, **Universal Blue**, and **bootc**.

## Images and variants

| Image | Target | Tags |
|---|---|---|
| ghcr.io/dav-cos/davcos | AMD / Mesa | develop from dev, latest from main |
| ghcr.io/dav-cos/davcos-nvidia | NVIDIA | develop from dev, latest from main |

Both images derive from `ghcr.io/ublue-os/bazzite-dx:stable`. The NVIDIA variant currently adds drivers through Universal Blue NVIDIA Open AKMODS, selecting a build compatible with the base image kernel. The planned CachyOS kernel transition and RPM Fusion NVIDIA Open Kernel Module integration have passed isolated build tests but are not yet part of the production images. The `stable` tag is promoted manually.

## GitHub Actions

- **Build DavCOS images** builds and publishes the OCI images to GHCR.
- **Build DavCOS disk images** generates the configured disk images, including QCOW2.
- **Build DavCOS Live ISO** manually generates a KDE Plasma Live ISO. Its variant input selects the AMD or NVIDIA installation payload.
- **Build CachyOS kernel prototype** builds and publishes a separate, non-production OCI image from `dev` for UEFI/Secure Boot VM boot testing. It does not modify or publish either production image. It can be started automatically by relevant changes on `dev`, directly through its own `workflow_dispatch` trigger, or manually from the default-branch dispatch stub, which must call the Actions workflow-dispatch API with `ref=dev`.

Before building the prototype image, its workflow runs `bash -n` against the kernel build script and every runtime helper under `system_files/usr/libexec/davcos/`, and verifies that every helper retains its executable bit in Git (`100755`). It then runs the associated clipboard and systemd checks and asserts the exact explicit-Bash `ExecStopPost` command, including systemd's best-effort `-` prefix. The earlier isolated kernel and NVIDIA build harnesses were retired after validation. The CachyOS prototype reuses the validated kernel-signing procedure and reconciles BLS entries after OSTree staged-deployment finalization, during normal boot, and whenever OSTree changes either versioned BLS entries directory. A systemd path unit watches both `/boot/loader.0/entries` and `/boot/loader.1/entries`, covering deploy/undeploy bootloader swaps. The path-triggered service waits briefly for the OSTree bootloader transaction to settle. The reconciler compares generated BLS content before replacing files, preventing its own writes from creating an endless path-trigger loop. The finalization drop-in invokes its helper explicitly through `/usr/bin/bash` because direct systemd execution of the script returned `203/EXEC` in the VM; the Bash invocation was then validated successfully. The finalization hook treats `SERVICE_RESULT=success` as the success criterion; `EXIT_CODE` and `EXIT_STATUS` may be unset for this `RemainAfterExit` oneshot unit and are not required. The prototype workflow asserts this guard. It uses `ostree admin status --json` to keep Current assigned to the newest deployment: the pending deployment when one exists, otherwise deployment index 0. Repeated status records for the same `(stateroot, checksum, serial)` identity are deduplicated while pending and index-0 roles are preserved; this accommodates OSTree status output that lists one deployment more than once. BLS boot-link references are resolved to their actual deployment directories before deduplication: when multiple boot-link serials resolve to the same deployment, only one original BLS entry is reconciled, preferring the reference whose serial matches the resolved deployment directory. When multiple OSTree boot-link serials resolve to the same deployment, the non-canonical BLS alias is removed only after the canonical parent and fallback entries have been published; the unique deployment remains bootable. Generated fallback files matching `*-bazzite.conf` or `*~bazzite.conf` are excluded from input scanning. Fedora's GRUB `blscfg` orders BLS entries by filename using RPM version comparison (`rpmvercmp`); it does not use the BLS `version` or `sort-key` fields for ordering. Each fallback retains its parent's OSTree `version` metadata but uses a `~bazzite` filename suffix (for example, `ostree-3~bazzite.conf`). RPM tilde ordering places the parent CachyOS filename before its Bazzite fallback in GRUB's descending menu order. The reconciler removes the previous `-bazzite` and `z-bazzite` generated names for retained deployments after publishing the replacement. The boot-link serial is not assumed to equal the deployment-directory serial. The booted flag never changes deployment roles, so manually booting a rollback deployment does not relabel it as Current. Both the finalization hook and boot-time service use this same rule. BLS filenames place each deployment's CachyOS entry immediately before its Bazzite entry, with Current before Rollback. With Current and Rollback retained, the GRUB menu order is Current CachyOS, Current Bazzite, Rollback CachyOS, Rollback Bazzite. This runtime integration is enabled only in the prototype; it does not change the production images or add NVIDIA modules. The Containerfile invokes its build script explicitly through Bash, so the build does not depend on the executable bit being preserved when the script is copied through the scratch context stage. See [prototype build notes](docs/KERNEL-PROTOTYPE-BUILD.md) for build and runtime validation details.

The Live ISO uses a shared AMD/Mesa live environment. The selected DavCOS OCI image is embedded in the ISO and installed through Anaconda. The installer is configured for BTRFS. Steam's automatic desktop-session startup is disabled in the Live environment to prevent runtime downloads from exhausting the temporary writable overlay; Steam remains part of the installed DavCOS payload.

## Live ISO and MEGA publishing

Run **Build DavCOS Live ISO** from the Actions tab and select amd or nvidia. The ISO and its SHA-256 checksum are also retained as a GitHub artifact for 7 days.

Runs from dev and main publish to separate MEGA directories:

- dev → DavCOS/develop/, using DavCOS-amd-develop-Live.iso and DavCOS-nvidia-develop-Live.iso.
- main → DavCOS/latest/, using DavCOS-amd-latest-Live.iso and DavCOS-nvidia-latest-Live.iso.

Each run replaces only the selected variant in the directory associated with its branch. Uploads are staged under temporary names, checked by remote file size, and then moved to their stable names. MEGA download links are included in the GitHub Actions run summary.

The MEGA upload requires repository-level authentication configuration in GitHub Actions. Keep all authentication values out of the repository and workflow logs.

The rclone MEGA backend does not expose remote hashes. The workflow therefore checks remote file sizes and publishes the SHA-256 checksum as a separate sidecar file. After downloading an ISO, verify it with:

```bash
sha256sum --check DavCOS-amd-latest-Live.iso.sha256
```

For the NVIDIA ISO, use its corresponding checksum file. For development builds, replace latest with develop in the filename.

## Live ISO installer diagnostics

The Live ISO keeps Anaconda's standard WebUI. It does not replace the installer interface or wrap the bootc deployment command.

Anaconda writes its normal diagnostic logs under `/tmp`, including `anaconda.log`, `program.log`, `storage.log`, and `syslog`. On successful installation, Anaconda copies its logs to `/var/log/anaconda/` on the installed system. On a fatal installation error, DavCOS runs a Kickstart `%onerror` handler that requests an Anaconda diagnostic bundle and creates a compressed archive under `/tmp`.

For persistent recovery after a failed installation, connect a writable USB drive (or a second VM disk) with the filesystem label `DAVCOS_LOGS` before starting the installer. The handler copies the archive to the volume's `DavCOS/` directory. If no such volume is available, the archive remains in the live installer RAM disk and must be copied elsewhere before rebooting or powering off. The Anaconda `sensitive-info.log` is deliberately excluded.

For VM log streaming, expose a virtio-serial channel named `org.fedoraproject.anaconda.log.0`. Anaconda detects this standard channel automatically; no custom installer UI or additional kernel argument is required. For a libvirt VM, add this device to its domain XML and start a host listener before booting the VM:

```xml
<channel type='tcp'>
  <source mode='connect' host='127.0.0.1' service='6080'/>
  <target type='virtio' name='org.fedoraproject.anaconda.log.0'/>
</channel>
```

On the host, run `nc -l 127.0.0.1 6080 > DavCOS-anaconda.log` before starting the VM. The listener must be available when the guest connects. Review diagnostic archives before sharing them because installer logs can contain system and storage details.

See [installer logging and failure recovery](docs/DAVCOS-IMPLEMENTATION.md#installer-logging-and-failure-recovery) for the full procedure.

## Virtual machine integration

DavCOS includes bidirectional clipboard support for KDE Plasma Wayland guests running under QEMU/KVM with a SPICE channel. The standard SPICE guest agent handles host-to-guest clipboard updates; a user-session bridge forwards guest Wayland clipboard changes to the X11 selection used by `spice-vdagent`. The bridge resolves the active Xwayland display and authority, runs only within the graphical session, and deduplicates clipboard contents to prevent feedback loops.

The bridge is attached to `graphical-session.target` and starts only when `/dev/virtio-ports/com.redhat.spice.0` is present. It therefore remains inactive on physical installations and virtual machines that do not expose the SPICE guest-agent channel. The integration requires a SPICE display/channel in the VM configuration and supports clipboard text. The event handler serializes updates with `flock`; its `xclip` selection-owner process must close the inherited lock descriptor so that the persistent X11 owner cannot keep the lock held between clipboard events. A regression test checks this descriptor boundary.

See [SPICE clipboard integration](docs/CLIPBOARD-INTEGRATION.md) for the architecture, troubleshooting, and regression-test details.

## Secure Boot

Enroll both the Universal Blue and DavCOS MOK certificates on an installed UEFI system with `ujust enroll-secure-boot-keys`. DavCOS installs this recipe into the Universal Blue `ujust` menu and provides its helper directly in the image; no repository checkout is required. The command checks both certificates already installed in the image and queues only certificates that are absent for confirmation in MokManager. See [Secure Boot key enrollment](docs/SECURE-BOOT.md) for requirements and verification.

## Documentation

- [Implementation notes](docs/DAVCOS-IMPLEMENTATION.md): image variants, installer, signing, BTRFS, and validation status.
- [Kernel and boot architecture](docs/KERNEL-BOOT-ARCHITECTURE.md): CachyOS/Bazzite dual-kernel design, bootc, GRUB, bootupd, and the planned `davcos-kernel` component.
- [CachyOS prototype build notes](docs/KERNEL-PROTOTYPE-BUILD.md): CI failure diagnosis, correction, and validation status.
- [Secure Boot key enrollment](docs/SECURE-BOOT.md): combined Universal Blue and DavCOS MOK enrollment and verification.

## Status

The AMD and NVIDIA Live ISO pipelines have completed successfully, and their ISO uploads to MEGA have been verified. Both variants have been booted in a UEFI virtual machine with Secure Boot enabled, installed successfully, and confirmed to complete their first boot from disk. BTRFS is used for installation.

The image workflow validates the Secure Boot signing-key pair and the Cosign signing-key pair before publishing.

The isolated CachyOS kernel validation completed successfully. It installed the standard CachyOS kernel and matching development package, signed the CachyOS and retained Bazzite kernel images with the DavCOS MOK, preserved a single canonical `vmlinuz` for bootc, generated the required initramfs files, and completed `bootc container lint`.

The isolated NVIDIA Open Kernel Module validation also completed successfully. It built RPM Fusion's Open modules for both the CachyOS and Bazzite kernels, installed the generated kernel-specific RPMs, verified all four module signers against the DavCOS MOK, checked the Open module license, and rebuilt and parsed both initramfs archives. The Bazzite root-home target was prepared before dracut, eliminating the earlier `/root` copy error. The missing `/dev/log` message remains a non-fatal limitation of the container build environment. The test results are retained in the implementation documentation; the temporary test workflows and their dedicated build files have been removed.

**The production images have not yet migrated to CachyOS.** The separate `davcos-kernel-prototype` image uses CachyOS as its canonical bootc kernel and retains the signed Bazzite kernel as a non-canonical artifact. Its reconciler creates a Bazzite BLS entry for every retained deployment represented by an original OSTree BLS entry. It resolves each BLS `ostree=` reference through `/sysroot/ostree/boot.<n>/<stateroot>/<boot-checksum>/<serial>` and matches the resolved deployment checksum, stateroot, and serial against `ostree admin status --json`. The additive `ExecStopPost` hook runs after successful staged-deployment finalization; the hook and normal boot-time service use the same newest-deployment rule (pending when present, otherwise index 0). Both kernel entries for a deployment share the same Current/Rollback role, regardless of which kernel is selected. With the next-boot and rollback deployments retained, this produces four entries. The reconciler preflights `/boot` space, uses a private mount namespace for temporary write access, and does not delete stale entries. The finalization hook has been exercised successfully in the disposable UEFI VM after a staged deployment was finalized: the explicit Bash invocation completed and the reconciliation ran before reboot. Deployment update, rollback after an update, and pruning remain to be tested. The prototype also reuses the common DavCOS image setup, including the SPICE clipboard bridge, shared packages, and Secure Boot enrollment recipe. The production images, their tags, and the existing NVIDIA AKMODS path remain unchanged.

The initial prototype CI attempt exposed a build-script invocation error (exit code 126): the script copied into the scratch context was not executable. This was corrected by invoking it explicitly through Bash. The note is retained as a historical build issue; the current prototype workflow also syntax-checks the BLS reconciliation script.

Remaining validation includes testing the NVIDIA image on the MSI RTX 5080 laptop, checking BTRFS snapshot and rollback behavior, and completing production kernel/NVIDIA integration.
