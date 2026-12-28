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

Before building the prototype image, its workflow runs `bash -n` against the kernel build script and every runtime helper under `system_files/usr/libexec/davcos/`, and verifies that every helper retains its executable bit in Git (`100755`). It then runs the associated clipboard and systemd checks and asserts the exact explicit-Bash `ExecStopPost` command, including systemd's best-effort `-` prefix. The earlier isolated kernel and NVIDIA build harnesses were retired after validation. The CachyOS prototype reuses the validated kernel-signing procedure; its CI workflow retries transient failures while downloading the public DavCOS MOK certificate and falls back from the raw-content endpoint to the GitHub Contents API before checking the pinned SHA-256 digest and reconciles the boot menu after OSTree staged-deployment finalization, during normal boot, and whenever OSTree changes either versioned BLS entries directory. OSTree-owned files remain under `/boot/loader/entries/`; GRUB reads a separate DavCOS-managed BLS directory at `/boot/grub2/davcos-entries/`, selected through the GRUB environment variable `blsdir=/grub2/davcos-entries`. The leading slash is required: without it, GRUB falls back to the default OSTree entries directory. The persistent environment value is stored in `/boot/grub2/grubenv`, including on the validated UEFI setup. This separation is important: Bazzite alternate-kernel entries are no longer placed in OSTree's directory and therefore cannot be mistaken for additional OSTree deployment entries. The reconciler creates a CachyOS and a Bazzite menu entry for each retained deployment, preserving the exact kernel command line and deployment reference. It assigns Current to the pending deployment when one exists, otherwise to OSTree index 0; all other retained deployments are Rollback. GRUB filenames use distinct descending numeric prefixes to guarantee the order Current CachyOS, Current Bazzite, Rollback CachyOS, Rollback Bazzite, followed by further rollback pairs in OSTree order. The prototype workflow checks the exact filename templates and exercises their descending order in a regression fixture. The visible titles are `DavCOS (CachyOS <release>)`, `DavCOS (Bazzite <release>)`, `DavCOS Rollback (CachyOS <release>)`, and `DavCOS Rollback (Bazzite <release>)`. The numeric prefixes are unique for every entry, so the order does not depend on the special RPM tilde comparison. Original OSTree entry titles use the corresponding CachyOS form while their boot arguments and kernel paths remain unchanged. The systemd path unit watches both versioned OSTree BLS directories and `/boot/grub2/grubenv`. The reconciler maintains the persistent `blsdir` value in that environment block and repairs it if it changes. The reconciler preserves the host's read-only `/boot` state through a private mount namespace, stages a complete GRUB menu before publishing it, and removes only legacy DavCOS fallback files from OSTree's BLS directory. The finalization drop-in invokes its helper explicitly through `/usr/bin/bash`; the hook is best-effort so an optional menu-reconciliation failure cannot invalidate a successful OSTree finalization. This runtime integration is enabled only in the prototype; it does not change the production images or add NVIDIA modules. See [prototype build notes](docs/KERNEL-PROTOTYPE-BUILD.md) for build and runtime validation details.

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

**The production images have not yet migrated to CachyOS.** The separate `davcos-kernel-prototype` image uses CachyOS as its canonical bootc kernel and retains the signed Bazzite kernel as a non-canonical artifact. The reconciler resolves each original OSTree BLS reference through `/sysroot/ostree/boot.<n>/<stateroot>/<boot-checksum>/<serial>` to identify its actual deployment, then generates two menu entries per retained deployment in the isolated GRUB BLS directory. The original OSTree BLS entries remain in their own directory and receive only a title update; their `options`, `linux`, and `initrd` directives are preserved. GRUB's `blsdir` variable points to the generated directory, so GRUB sees the four (or more) kernel choices without OSTree scanning the Bazzite fallback entries as deployment records. Distinct descending numeric filename prefixes encode the exact position of every entry, without relying on a `~bazzite` suffix or RPM tilde comparison. The path watcher observes `/boot/grub2/grubenv` and restores the expected `blsdir=/grub2/davcos-entries` if it changes. The finalization hook and boot-time service use the same Current/Rollback rule. The reconciler preflights `/boot` space, stages a complete menu, uses a private mount namespace for temporary write access, and leaves unrelated stale deployment artifacts untouched. The production images, their tags, and the existing NVIDIA AKMODS path remain unchanged.

The initial prototype CI attempt exposed a build-script invocation error (exit code 126): the script copied into the scratch context was not executable. This was corrected by invoking it explicitly through Bash. The note is retained as a historical build issue; the current prototype workflow also syntax-checks the BLS reconciliation script.

Remaining validation includes testing the NVIDIA image on the MSI RTX 5080 laptop, checking BTRFS snapshot and rollback behavior, and completing production kernel/NVIDIA integration.
