# CachyOS kernel prototype build notes

## Manual build trigger from the default branch

The prototype build workflow is maintained on `dev` and already exposes GitHub Actions' `workflow_dispatch` event. A small dispatch-only workflow may be kept on the repository's default branch (`main`) so maintainers can start the build from the Actions page without changing branches.

The default-branch stub must call the Actions workflow-dispatch endpoint for `.github/workflows/build-kernel-prototype.yml` and explicitly set `ref=dev`. It needs the `actions: write` permission for its `GITHUB_TOKEN`. A `repository_dispatch` event is not suitable for this purpose: GitHub evaluates that event against the default branch, so it does not reliably select the `dev` workflow revision.

The target workflow's existing `workflow_dispatch` trigger is sufficient; no additional event type is needed. The build job remains guarded by `github.ref == 'refs/heads/dev'` and continues to publish only the isolated prototype image.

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

## Runtime helper executable permissions

Every regular file installed from `system_files/usr/libexec/davcos/` is a runtime helper and must be committed with Git mode `100755`. The OSTree `ExecStopPost` drop-in invokes `reconcile-kernel-entries-after-finalize` through `/usr/bin/bash` explicitly. This avoids a VM-specific `203/EXEC` failure observed when systemd attempted to execute the script directly. The executable bit is still retained and checked by CI as a repository invariant and for any direct invocations elsewhere.

The prototype workflow checks the executable bit of every regular file in this directory after checkout and fails with the offending path if any helper is not executable. It also runs `bash -n` on each helper, so permission and syntax regressions are caught before signing material is prepared or the image is built. To repair the Git mode locally, use:

```bash
chmod +x system_files/usr/libexec/davcos/*
git diff --summary
git ls-files --stage system_files/usr/libexec/davcos/
```

The expected Git mode for each helper is `100755`. Keep the Containerfile's explicit Bash invocation for scripts copied through the scratch build-context stage; that build-time workaround is separate from the executable permissions required by installed runtime helpers.

## Validation status

The failed run completed the following preliminary checks successfully:

- Shell syntax validation with `bash -n`.
- Public MOK certificate retrieval with retries for transient network failures, a GitHub Contents API fallback, and SHA-256 verification.
- Validation that the CI-provided private key matches the public certificate.

The image build itself failed before running the script. Consequently:

- No CachyOS prototype image was built or pushed.
- No new immutable prototype tag is available.
- No VM installation or boot test should be attempted from that failed run.

The corrected workflow must pass the image build, image inspection, and GHCR publication steps before the VM test can proceed. Check the Actions summary for the immutable commit tag; do not use the moving `dev` tag for the first controlled test.

The current workflow also runs `bash -n` against `build-kernel-prototype.sh`, `reconcile-kernel-entries`, `reconcile-kernel-entries-after-finalize`, and the SPICE clipboard bridge before starting the image build. It then executes the clipboard regression test and verifies the relevant systemd units. A syntax-check failure stops the job before signing material is prepared or an image build is attempted.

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

The bootable prototype includes a deployment-aware reconciler invoked by both an OSTree finalization hook and a boot-time safety service. Its design deliberately separates OSTree's deployment metadata from GRUB's complete kernel menu:

- Runtime script: `system_files/usr/libexec/davcos/reconcile-kernel-entries`.
- Boot-time systemd unit: `system_files/usr/lib/systemd/system/davcos-kernel-reconcile.service`.
- Path watcher: `system_files/usr/lib/systemd/system/davcos-kernel-reconcile.path`.
- Finalization helper: `system_files/usr/libexec/davcos/reconcile-kernel-entries-after-finalize`.
- OSTree drop-in: `system_files/usr/lib/systemd/system/ostree-finalize-staged.service.d/10-davcos-kernel-reconcile.conf`.
- These units and helpers are installed only in the kernel prototype; they are not enabled in the production images.

### OSTree source entries and deployment identity

The reconciler reads original OSTree entries from the active `/boot/loader/entries/` directory (resolved through `/boot/loader`). It parses each exact `ostree=` argument and resolves the matching link under `/sysroot/ostree/boot.<n>/<stateroot>/<boot-checksum>/<serial>`. The link resolves to the actual deployment directory under `/sysroot/ostree/deploy/<stateroot>/deploy/`; the boot checksum is not assumed to equal the deployment checksum.

Deployment roles come from `ostree admin status --json`: a unique pending deployment is Current; otherwise deployment index 0 is Current. Other retained deployments are Rollback. Repeated status records are deduplicated by `(stateroot, checksum, serial)`, while pending and index-0 roles are preserved. If multiple boot-link serials resolve to the same deployment directory, the reconciler creates only one kernel pair and prefers the BLS source whose link serial matches the deployment-directory serial. It does not delete OSTree-owned source entries or boot links.

For every resolved deployment, the reconciler validates the canonical CachyOS kernel and initramfs, finds exactly one Bazzite `vmlinuz.alternate` and its matching `initramfs.img`, and copies the alternate artifacts into the same `/boot/ostree` deployment directory referenced by the source entry. The original OSTree BLS file receives only a normalized title:
- `DavCOS (CachyOS <release>)`
- `DavCOS Rollback (CachyOS <release>)`

Its original `options`, `linux`, `initrd`, and other metadata are preserved.

### GRUB environment-block selection

The `blsdir` setting must be written to the environment block loaded by the
active Fedora GRUB configuration, not merely to a similarly named file under
`/boot/grub2`. On UEFI, the generated GRUB configuration checks
`${config_directory}/grubenv` first; in this installation that resolves to
`/boot/efi/EFI/fedora/grubenv`. The `/boot/grub2/grubenv` location is the
BIOS fallback. The reconciler selects the UEFI path when running under UEFI,
requires the ESP to be mounted, and otherwise uses the BIOS path. The path
unit watches both locations so external changes trigger reconciliation.

### Separate GRUB BLS directory

The prototype does not place Bazzite fallback entries in OSTree's `/boot/loader/entries/` directory. That caused OSTree to treat alternate-kernel BLS files as additional deployment records. Instead, the reconciler publishes a complete menu under:

```text
/boot/grub2/davcos-entries/
```

It sets the GRUB environment variable to the boot-device-relative directory:

```bash
sudo grub2-editenv the active GRUB environment block list
# blsdir=grub2/davcos-entries
```

Fedora GRUB's `blscfg` uses `blsdir` to select the BLS directory relative to the boot device. OSTree continues to create and maintain its own entries under `/boot/loader/entries/`, while GRUB reads only the DavCOS directory. This keeps menu-only alternatives outside OSTree's deployment discovery.

The GRUB directory contains a CachyOS and Bazzite entry for each retained deployment. Generated titles follow the agreed naming:
- `DavCOS (CachyOS <release>)`
- `DavCOS (Bazzite <release>)`
- `DavCOS Rollback (CachyOS <release>)`
- `DavCOS Rollback (Bazzite <release>)`

Every generated entry receives a distinct, fixed-width numeric filename prefix. GRUB's descending BLS filename ordering therefore produces Current CachyOS first, Current Bazzite second, then each Rollback deployment's CachyOS and Bazzite entries in OSTree index order. The scheme does not depend on the RPM tilde comparison or on BLS `version`/`sort-key` metadata. The original BLS `version` metadata and exact `options` line are copied into both generated entries.

The directory is staged in full and then swapped into place. An ownership marker prevents DavCOS from replacing an unrelated directory. The reconciler updates `grubenv` only when the `blsdir` value differs, so its own path-watch event settles after one additional run. After the new directory and `blsdir` are published, it removes only legacy DavCOS fallback filenames from OSTree's directory: `davcos-*.conf`, `*-bazzite.conf`, and `*~bazzite.conf`. It does not remove original OSTree entries, stale deployment artifacts, or unrelated files.

### Service lifecycle and safety

The path unit watches both `/boot/loader.0/entries` and `/boot/loader.1/entries`, covering OSTree's bootversion swaps and operations such as `ostree admin undeploy`. It also watches the UEFI and BIOS GRUB environment-block locations, so a changed GRUB BLS directory selection triggers reconciliation. The service waits two seconds for the OSTree bootloader transaction to settle.

The finalization helper requires `SERVICE_RESULT=success` and invokes the reconciler through `unshare --mount --propagation private`. The service uses `PrivateMounts=yes`; the reconciler refuses to run unless `/boot` is a separate mount point, temporarily remounts it read-write only inside its private mount namespace, and restores its original read-only state. It preflights the required alternate-artifact space and preserves a 32 MiB reserve. It does not regenerate `grub.cfg`, invoke `grub2-mkconfig`, or replace bootupd, shim, or GRUB.

### VM validation checklist

After installing the updated immutable prototype image in a disposable UEFI/Secure Boot VM:

1. Confirm `systemctl status davcos-kernel-reconcile.service` reports a successful run.
2. On UEFI, confirm `grub2-editenv /boot/efi/EFI/fedora/grubenv list` reports `blsdir=grub2/davcos-entries`.
3. Confirm `/boot/grub2/davcos-entries/` contains exactly two entries per retained deployment and that their titles and ordering are Current CachyOS, Current Bazzite, Rollback CachyOS, Rollback Bazzite.
4. Confirm `/boot/loader/entries/` contains only OSTree-owned entries and no generated DavCOS Bazzite fallback files. Original OSTree entries must retain their exact `options`, `linux`, and `initrd` directives; only their titles are normalized.
5. Confirm `ostree admin status --json` does not gain additional deployment records as a result of the Bazzite menu entries.
6. Select the Bazzite entry for Current and confirm `uname -r` reports the Bazzite release while `bootc status` identifies the Current deployment.
7. Select the Bazzite entry for Rollback and confirm `bootc status` identifies the Rollback deployment.
8. Confirm `findmnt /boot` reports read-only in the host namespace after reconciliation.
9. Run `sudo bootc upgrade`; confirm the pending deployment is labeled Current in both kernel choices before reboot. Reboot and test both kernels, then test rollback and deployment pruning.

Do not test automatic stale kernel-artifact cleanup yet. The reconciler deliberately leaves those artifacts untouched until OSTree retention, rollback, and garbage-collection behavior has been validated.

## Finalization hook CI assertion

The workflow validates both the finalization hook and the path watcher, including systemd unit syntax and the content comparisons that prevent path-trigger loops.

The workflow validates the exact OSTree drop-in command:

```ini
ExecStopPost=-/usr/bin/bash /usr/libexec/davcos/reconcile-kernel-entries-after-finalize
```

The assertion intentionally includes both the explicit Bash interpreter, required to avoid the observed systemd `203/EXEC` failure, and the leading `-`, which makes this optional post-stop hook best-effort. A previous assertion checked the obsolete direct-execution form and caused the validation job to fail even though the installed drop-in was correct. The workflow also asserts the helper's exact `SERVICE_RESULT` guard (`if [[ "${SERVICE_RESULT:-}" != "success" ]]; then`) so a regression that again requires unset `EXIT_CODE` or `EXIT_STATUS` is caught before the image build. Keep both workflow assertions synchronized with the drop-in and helper whenever the hook changes.
