# DavCOS

DavCOS is a custom Linux distribution based on **Bazzite DX**, **Universal Blue**, and **bootc**.

## Images and variants

| Image | Target | Tags |
|---|---|---|
| ghcr.io/dav-cos/davcos | AMD / Mesa | develop from dev, latest from main |
| ghcr.io/dav-cos/davcos-nvidia | NVIDIA | develop from dev, latest from main |

Both images derive from `ghcr.io/ublue-os/bazzite-dx:stable` and require the signed CachyOS default kernel, with the signed Bazzite kernel retained as an alternate. Transient CachyOS COPR/DNF transport failures are retried with bounded backoff; a build never falls back to a Bazzite-only image. The NVIDIA variant adds RPM Fusion NVIDIA Open Kernel Modules built and signed for both kernel releases with the DavCOS MOK. The `stable` tag is promoted manually.

## GitHub Actions

- **Build DavCOS images** builds and publishes the OCI images to GHCR.
- **Build DavCOS disk images** generates the configured disk images, including QCOW2.
- **Build DavCOS Live ISO** manually generates a KDE Plasma Live ISO. Its variant input selects the AMD or NVIDIA installation payload.

The production image workflow runs `just check` before building. It validates Bash syntax and executable bits for build scripts and runtime helpers under `system_files/usr/libexec/davcos/`, and asserts key GRUB/NVIDIA configuration invariants. It also runs the associated clipboard and systemd checks and verifies the explicit-Bash `ExecStopPost` hook.


OSTree-owned files remain under `/boot/loader/entries/`; GRUB reads a separate DavCOS-managed BLS directory at `/boot/grub2/davcos-entries/`, selected through the GRUB environment variable `blsdir=/grub2/davcos-entries`. The leading slash is required: without it, GRUB falls back to the default OSTree entries directory. The persistent environment value is stored in `/boot/grub2/grubenv`, including on the validated UEFI setup. This separation is important: Bazzite alternate-kernel entries are no longer placed in OSTree's directory and therefore cannot be mistaken for additional OSTree deployment entries.

The reconciler creates a CachyOS and a Bazzite menu entry for each retained deployment, preserving the exact kernel command line and deployment reference. It assigns Current to the pending deployment when one exists, otherwise to OSTree index 0; all other retained deployments are Rollback. GRUB filenames use distinct descending numeric prefixes to guarantee the order Current CachyOS, Current Bazzite, Rollback CachyOS, Rollback Bazzite, followed by further rollback pairs in OSTree order. Distinct descending numeric filename prefixes enforce this order, which has been verified in the production AMD UEFI/Secure Boot VM. The visible titles are `DavCOS (CachyOS <release>)`, `DavCOS (Bazzite <release>)`, `DavCOS Rollback (CachyOS <release>)`, and `DavCOS Rollback (Bazzite <release>)`. The numeric prefixes are unique for every entry, so the order does not depend on the special RPM tilde comparison. OSTree-owned BLS files are strictly read-only: the reconciler reads them but never changes their titles, options, kernel/initramfs paths, metadata, ownership, permissions, SELinux labels, or removes entries. Custom titles exist only in the generated DavCOS GRUB entries.

The systemd path unit watches only the two versioned OSTree BLS directories. It deliberately does not watch `/boot/grub2/grubenv`: Greenboot updates that file while managing boot success, fallback, and retry state, and those writes must not trigger a concurrent reconciler run. The reconciler maintains the persistent `blsdir` value when it runs, preserves the host's read-only `/boot` state through a private mount namespace, stages a complete GRUB menu before publishing it, and protects OSTree's BLS directory with a read-only bind mount inside its private mount namespace; no OSTree entry is rewritten, relabeled, or deleted. The Greenboot health-check service is ordered after the reconciler, ensuring that the reconciler has completed its temporary `/boot` read-write phase and restored the original mount state before Greenboot performs rollback bookkeeping. The finalization drop-in invokes its helper explicitly through `/usr/bin/bash`; the hook is best-effort so an optional menu-reconciliation failure cannot invalidate a successful OSTree finalization. The same runtime integration is included in both production images. The NVIDIA build additionally compiles and signs the four required RPM Fusion modules for both kernel releases, and rebuilds both initramfs images. See [kernel and NVIDIA build notes](docs/KERNEL-BUILD.md) for build and runtime validation details.

## Boot health checks and automatic rollback

Greenboot owns the boot-success, retry-counter, and fallback state in `/boot/grub2/grubenv`. The DavCOS path unit watches only the two OSTree BLS directories and deliberately does not watch `grubenv`. The Greenboot health-check service has explicit `Wants=` and `After=` dependencies on the kernel reconciler, so Greenboot cannot race with the reconciler while it temporarily remounts `/boot` read-write and restores it to read-only.

The AMD UEFI/Secure Boot VM has passed both sides of the update lifecycle: a staged bootc update completed its normal first boot and Greenboot health checks, and a controlled required-health-check failure exercised Greenboot fallback detection and recovery. The journal exposed the original race: the reconciler restored `/boot` to read-only immediately before Greenboot attempted to update `grubenv`. Removing the `grubenv` path trigger and serializing health checks after reconciliation resolved it. On the recovery boot, Greenboot reported that the default deployment had been rolled back; the required checks passed, `boot_success=1` was recorded, and `boot_counter` was cleared. The temporary failing health-check script used for this VM test is not part of the repository or production image.

This validates the tested staged-update and health-check fallback path; it does not establish recovery from every failure mode, such as a deployment that cannot reach Greenboot or a firmware/bootloader failure.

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
- [Kernel and boot architecture](docs/KERNEL-BOOT-ARCHITECTURE.md): integrated CachyOS/Bazzite dual-kernel design, bootc, GRUB, and bootupd.
- [Kernel and NVIDIA build notes](docs/KERNEL-BUILD.md): shared kernel integration, RPM Fusion module compilation, signing, and validation.
- [Secure Boot key enrollment](docs/SECURE-BOOT.md): combined Universal Blue and DavCOS MOK enrollment and verification.

## Status

The AMD and NVIDIA Live ISO pipelines have completed successfully, and their ISO uploads to MEGA have been verified. Both variants have been booted in a UEFI virtual machine with Secure Boot enabled, installed successfully, and confirmed to complete their first boot from disk. BTRFS is used for installation.

The image workflow validates the DavCOS MOK signing pair and the Cosign signing pair before publishing.

The CachyOS kernel build procedure has passed isolated validation and is now integrated into both production Containerfiles. It installs `kernel-cachyos` with its matching development package, signs the CachyOS and retained Bazzite kernel images with the DavCOS MOK, preserves a single canonical `vmlinuz` for bootc, generates both initramfs files, and enables the deployment-aware GRUB reconciler.

The RPM Fusion NVIDIA Open Kernel Module procedure has also passed isolated validation. The NVIDIA Containerfile now installs `akmod-nvidia` and the CUDA userspace package from RPM Fusion, forces the Open Kernel Module build for Blackwell, builds the modules against both exact kernel development trees, verifies the DavCOS MOK signer and Open module license, and rebuilds both initramfs archives. The integrated production image build has completed; the AMD production image has passed all four boot paths in a UEFI/Secure Boot VM. NVIDIA hardware validation remains pending.

**Production integration is implemented on `dev`; the integrated build and AMD UEFI/Secure Boot VM validation have completed successfully. NVIDIA hardware validation remains pending.** Both production images use CachyOS as their canonical bootc kernel and retain the signed Bazzite kernel as a non-canonical artifact. The reconciler resolves each original OSTree BLS reference through `/sysroot/ostree/boot.<n>/<stateroot>/<boot-checksum>/<serial>` to identify its actual deployment, then generates two menu entries per retained deployment in the isolated GRUB BLS directory. The original OSTree BLS entries remain strictly read-only. DavCOS never changes their titles, directives, metadata, ownership, permissions, SELinux labels, or removes them. GRUB's `blsdir` variable points to the generated directory, so GRUB sees the four (or more) kernel choices without OSTree scanning the Bazzite fallback entries as deployment records. Distinct descending numeric filename prefixes encode the exact position of every entry, without relying on a `~bazzite` suffix or RPM tilde comparison. The reconciler repairs `blsdir=/grub2/davcos-entries` whenever it runs; Greenboot's grubenv updates are intentionally not path triggers. The finalization hook and boot-time service use the same Current/Rollback rule. The reconciler preflights `/boot` space, stages a complete menu, uses a private mount namespace for temporary write access, and leaves unrelated stale deployment artifacts untouched. The AMD image contains no NVIDIA driver stack. The NVIDIA image replaces the previous Universal Blue AKMODS import with RPM Fusion-built and DavCOS-signed modules.

The production workflow associated with the Greenboot coordination changes passed `just check` and completed both AMD and NVIDIA image builds. The AMD production image has passed all four Current/Rollback × CachyOS/Bazzite boot paths, a normal staged-update/health-check cycle, and a controlled Greenboot fallback-recovery test in a UEFI/Secure Boot VM. Remaining validation is focused on NVIDIA hardware testing on the MSI RTX 5080 laptop, OSTree deployment pruning/removal behavior, and BTRFS subvolume, snapshot, and rollback behavior.
