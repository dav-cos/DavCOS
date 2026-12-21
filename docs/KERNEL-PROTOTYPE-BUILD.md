# CachyOS kernel prototype build notes

## Build-script execution

The first CI attempt for the bootable prototype (workflow run [50143092174](https://github.com/dav-cos/DavCOS/actions/runs/50143092174)) stopped at the Containerfile build-script invocation, before the kernel package installation stage.

The failing command was:

```text
/bin/sh: line 1: /ctx/build-kernel-prototype.sh: Permission denied
exit status 126
```

The script is copied into an intermediate `scratch` stage and mounted into the Bazzite DX build stage. The build must not rely on the executable mode being preserved across that context copy.

The Containerfile now invokes the script explicitly through Bash:

```dockerfile
RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    --mount=type=secret,id=davcos-mok-key,target=/run/secrets/davcos-mok.key,required=true \
    --mount=type=secret,id=davcos-mok-cert,target=/run/secrets/davcos-mok.der,required=true \
    bash /ctx/build-kernel-prototype.sh
```

This changes only how the existing build script is launched. It does not change the kernel package selection, Secure Boot signing procedure, initramfs generation, or production images.

## Validation status

The failed run completed the following preliminary checks successfully:

- Shell syntax validation with `bash -n`.
- Download and SHA-256 verification of the public MOK certificate.
- Validation that the CI-provided private key matches the public certificate.

The image build itself failed before running the script. Consequently:

- No CachyOS prototype image was built or pushed.
- No new immutable prototype tag is available.
- No VM installation or boot test should be attempted from that failed run.

The corrected workflow must pass the image build, image inspection, and GHCR publication steps before the VM test can proceed. Check the Actions summary for the immutable commit tag; do not use the moving `dev` tag for the first controlled test.

## Scope and safety

The prototype remains isolated from `Containerfile` and `Containerfile.nvidia`. It publishes only to `ghcr.io/dav-cos/davcos-kernel-prototype` from the `dev` branch. The production image definitions and `main` branch are not modified by this fix.


## Shared DavCOS system features

The bootable prototype now runs the common `build_files/build.sh` before the CachyOS kernel build. Its build context includes both `build_files/` and `system_files/`, so the prototype receives the same shared packages and system overlay as the regular AMD image.

This includes:

- `spice-vdagent`, `wl-clipboard`, and `xclip`;
- the `davcos-spice-clipboard.service` user unit and its Wayland-to-X11 bridge;
- the system-wide `ujust enroll-secure-boot-keys` recipe and its MOK enrollment helper.

The Containerfile checks that these files and packages are present in the final image. This prevents a future kernel-only prototype build from silently dropping the common DavCOS desktop integration.

The SPICE clipboard bridge still requires a SPICE display and the `com.redhat.spice.0` virtio-serial channel in the VM. Its guest-to-host path is specifically the Wayland clipboard to the X11 selection consumed by `spice-vdagent`; see [implementation notes](DAVCOS-IMPLEMENTATION.md#spice-clipboard-integration).


## Automatic BLS reconciliation

The bootable prototype now includes a boot-time service for the retained Bazzite kernel:

- Runtime script: `system_files/usr/libexec/davcos/reconcile-kernel-entries`.
- Systemd unit: `system_files/usr/lib/systemd/system/davcos-kernel-reconcile.service`.
- The unit is enabled only by `build_files/build-kernel-prototype.sh`; it is not enabled in either production image.
- `Containerfile.kernel-prototype` checks that the script, unit, and enablement symlink are present.
- The workflow runs `bash -n` against both kernel build scripts before building the image.

At boot, the service matches the active `ostree=` command-line argument to one original BLS entry, discovers the BLS directory through `/boot/loader`, copies the alternate kernel and initramfs into the matching deployment boot directory, and writes a DavCOS-owned BLS entry. It preserves the complete original `options` line. The original entry's `title` alone is normalized to `DavCOS (CachyOS <release>)`; the alternate is titled `DavCOS (Bazzite <release>)`.

The service runs with `PrivateMounts=yes`. The script refuses to operate unless `/boot` is a separate mount point, temporarily changes the mount to read-write inside the service namespace, and restores its original read-only state. It does not regenerate GRUB configuration, change the default kernel, install an `ExecStopPost` hook, or delete stale entries.

The reconciler runs after a deployment has booted. Consequently, a newly installed deployment receives its alternate entry after its first successful boot. Rollback boots are reconciled in the same way when the rollback deployment becomes active. This first version intentionally does not create entries for not-yet-booted staged deployments and does not implement stale-entry cleanup.

### VM validation checklist

After installing the updated immutable prototype image in a disposable UEFI/Secure Boot VM:

1. Confirm `systemctl status davcos-kernel-reconcile.service` reports a successful run.
2. Confirm the original active deployment entry is titled `DavCOS (CachyOS <release>)` and its `options`, `linux`, and `initrd` directives still point to the active deployment.
3. Confirm a `davcos-<deployment-checksum>-bazzite.conf` entry exists and uses the exact same `options` line.
4. Confirm the alternate kernel and initramfs exist under the same `/boot/ostree/<deployment>/` directory as the canonical artifacts.
5. Confirm `findmnt /boot` reports read-only in the host namespace after the service completes.
6. Select the Bazzite entry in GRUB and confirm `uname -r` reports the Bazzite release while `bootc status` reports the same deployment.
7. Test a new deployment and rollback. Verify that each deployment gets its own fallback entry after it successfully boots and that previous deployment entries remain usable.

Do not test automatic stale-entry cleanup yet. The service deliberately leaves stale DavCOS entries and artifacts untouched until OSTree retention and pruning behavior has been validated.
