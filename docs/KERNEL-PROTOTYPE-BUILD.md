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
- Download and SHA-256 verification of the public MOK certificate.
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

The bootable prototype includes a shared reconciler invoked by both an OSTree finalization hook and a boot-time safety service. It creates a selectable Bazzite entry for every retained OSTree deployment represented by an original BLS entry:

- Runtime script: `system_files/usr/libexec/davcos/reconcile-kernel-entries`.
- Boot-time systemd unit: `system_files/usr/lib/systemd/system/davcos-kernel-reconcile.service`.
- Finalization helper: `system_files/usr/libexec/davcos/reconcile-kernel-entries-after-finalize`.
- OSTree drop-in: `system_files/usr/lib/systemd/system/ostree-finalize-staged.service.d/10-davcos-kernel-reconcile.conf`.
- The boot-time unit and OSTree drop-in are installed only in the kernel prototype; neither is enabled in the production images.
- `Containerfile.kernel-prototype` checks that the script, unit, and enablement symlink are present.
- The workflow runs `bash -n` against both kernel build scripts and the reconciler before building the image. It also checks the duplicate-BLS-alias regression: two boot-link serials resolving to one deployment must produce one entry, with the deployment-serial-matching BLS file preferred. A filename-order fixture verifies the RPM tilde convention used by Fedora GRUB.

For each original BLS entry, the service parses the exact `ostree=` argument and resolves the matching link under `/sysroot/ostree/boot.<n>/<stateroot>/<boot-checksum>/<serial>`. That link resolves to the corresponding deployment root under `/sysroot/ostree/deploy/<stateroot>/deploy/`. The boot checksum in the BLS argument is distinct from the deployment checksum in the deployment directory; the script validates the link rather than assuming they match.

The reconciler reads both kernel trees from that deployment root. It validates the canonical CachyOS `vmlinuz` and initramfs, finds exactly one Bazzite `vmlinuz.alternate` and its matching `initramfs.img`, and copies the alternate artifacts into the same `/boot/ostree` directory referenced by the original BLS entry. It then writes a Bazzite BLS entry using the original OSTree filename plus the `~bazzite` suffix (for example, `ostree-1~bazzite.conf`), copies the exact original `options` line, and reuses the original BLS `version` field as metadata. Fedora GRUB orders BLS entries by filename with RPM version comparison (`rpmvercmp`), not by the BLS `version` or `sort-key` fields. The tilde suffix sorts the Bazzite fallback immediately after its CachyOS parent in the descending menu order. The reconciler excludes both new and legacy generated fallback names from input scanning and removes only the old `-bazzite`, `z-bazzite`, and checksum-based generated names for deployments it has successfully reconciled. The original entry's `title` alone is normalized according to deployment role obtained from `ostree admin status --json`. The pending deployment is Current when present; otherwise the deployment with OSTree `index: 0` is Current. All other retained deployments are Rollback. OSTree may report one `(stateroot, checksum, serial)` deployment identity in multiple status records; the reconciler deduplicates those records while retaining pending and index-0 role information. The `booted` flag never changes these roles. Alternate entries use the corresponding `DavCOS (Bazzite <release>)` or `DavCOS Rollback (Bazzite <release>)` title. The deployment checksum, stateroot, and serial from JSON are matched to the deployment directory resolved from the BLS symlink; the BLS boot checksum is never treated as the deployment checksum. The serial at the end of the BLS boot-link path is not required to match the deployment-directory serial: on the test system, both `.../<boot-checksum>/1` and `.../<boot-checksum>/0` resolve to the same `<deployment-checksum>.0` directory. The reconciler deduplicates these aliases by the resolved deployment identity and prefers the BLS entry whose boot-link serial matches the deployment-directory serial. It therefore generates only one Bazzite fallback entry for that deployment, using the canonical original BLS entry. The non-canonical OSTree BLS alias is removed only after the canonical parent entry and its Bazzite fallback have been published; it resolves to the same deployment directory and adds no independent boot choice.

The reconciler processes all retained deployments represented by original BLS entries, not just the running deployment. With the current and rollback deployments both retained, it generates two Bazzite fallback entries and normalizes the current CachyOS title and prefixes the rollback deployment's CachyOS and Bazzite entries with `DavCOS Rollback`: four entries in total. Each additional retained deployment represented by a valid OSTree BLS link receives the same pair of kernel choices. Stale original entries whose deployment link no longer exists are skipped; broken links and ambiguous kernel layouts cause a fail-closed error.

Before writing BLS entries, the script preflights the total size of all alternate artifacts that need copying and checks free space on `/boot`, preserving a 32 MiB reserve. It copies all kernel/initramfs pairs before changing any BLS file, so a failed copy cannot publish a BLS entry pointing to a partial artifact. The script does not delete stale DavCOS entries or kernel files.

The boot-time service runs with `PrivateMounts=yes`. A companion `davcos-kernel-reconcile.path` unit watches both `/boot/loader.0/entries` and `/boot/loader.1/entries`, because OSTree swaps the active bootversion between those directories. This catches BLS changes from deployment operations such as `ostree admin undeploy`, which do not invoke `ostree-finalize-staged.service`. The triggered service includes a two-second settling delay before reconciliation. The reconciler compares generated BLS content before atomic replacement; once the menu is correct, its own writes produce no further directory changes and the path unit settles. The finalization helper requires `SERVICE_RESULT=success` and does not require `EXIT_CODE` or `EXIT_STATUS`, because those variables may be unset for the `RemainAfterExit=yes` oneshot unit. It invokes the same latest-deployment reconciler through `unshare --mount --propagation private`; this keeps `/boot` remounts out of the host mount namespace without changing the OSTree unit's mount settings. The reconciler refuses to operate unless `/boot` is a separate mount point, temporarily changes it to read-write inside its private namespace, and restores its original read-only state. It does not regenerate GRUB configuration or change the default kernel.

The `ExecStopPost` hook runs after `ostree admin finalize-staged` has successfully created the next deployment's BLS entry. It invokes `/usr/bin/bash /usr/libexec/davcos/reconcile-kernel-entries-after-finalize`; the helper launches the reconciler without a role selector. Both the hook and boot-time unit label the pending deployment Current when present, otherwise OSTree deployment index 0 Current. Manually booting a rollback deployment therefore never changes the deployment labels. The reconciler creates both kernel choices before the next GRUB menu is displayed. BLS filenames are ordered as CachyOS then Bazzite for each deployment, with Current before Rollback. Explicit Bash invocation resolved the `203/EXEC` failure seen with direct systemd execution and has been exercised successfully in the disposable VM after a staged update was finalized. Complete update/reboot/rollback testing and automatic stale-entry cleanup remain outstanding; cleanup stays out of scope until OSTree retention and pruning behavior has been validated.

### VM validation checklist

After installing the updated immutable prototype image in a disposable UEFI/Secure Boot VM:

1. Confirm `systemctl status davcos-kernel-reconcile.service` reports a successful run.
2. Confirm the newest deployment is titled `DavCOS (CachyOS <release>)` even if a rollback deployment is currently booted; the older deployment is titled `DavCOS Rollback (CachyOS <release>)`. Both original entries must retain their original `options`, `linux`, and `initrd` directives.
3. Confirm one `ostree-<index>-bazzite.conf` exists for each retained deployment and each uses the exact `options` line from its corresponding original entry. Confirm GRUB order is Current CachyOS, Current Bazzite, Rollback CachyOS, Rollback Bazzite.
4. Confirm each Bazzite kernel and initramfs comes from the same deployment root as its corresponding CachyOS kernel.
5. Confirm `findmnt /boot` reports read-only in the host namespace after the service completes.
6. Select the Bazzite entry for the current deployment in GRUB and confirm `uname -r` reports the Bazzite release while `bootc status` identifies the current deployment.
7. Select the Bazzite entry for the rollback deployment and confirm `bootc status` identifies the rollback deployment.
8. Run `sudo bootc upgrade` and confirm `ostree admin status --json` reports exactly one `pending: true` deployment.
9. For a controlled test, stop `ostree-finalize-staged.service` and confirm `ExecStop` succeeds. Inspect the journal for the DavCOS post-stop hook. Before rebooting, verify that both the pending deployment and the previous booted deployment have CachyOS and Bazzite entries, with the pending deployment labeled primary and the previous deployment labeled rollback.
10. Confirm `findmnt /boot` still reports read-only in the host namespace, reboot, and verify that the new deployment and both kernel choices boot correctly. Test rollback afterwards.

Do not test automatic stale-entry cleanup yet. The service deliberately leaves stale DavCOS entries and artifacts untouched until OSTree retention and pruning behavior has been validated.

## Finalization hook CI assertion

The workflow validates both the finalization hook and the path watcher, including systemd unit syntax and the content comparisons that prevent path-trigger loops.

The workflow validates the exact OSTree drop-in command:

```ini
ExecStopPost=-/usr/bin/bash /usr/libexec/davcos/reconcile-kernel-entries-after-finalize
```

The assertion intentionally includes both the explicit Bash interpreter, required to avoid the observed systemd `203/EXEC` failure, and the leading `-`, which makes this optional post-stop hook best-effort. A previous assertion checked the obsolete direct-execution form and caused the validation job to fail even though the installed drop-in was correct. The workflow also asserts the helper's exact `SERVICE_RESULT` guard (`if [[ "${SERVICE_RESULT:-}" != "success" ]]; then`) so a regression that again requires unset `EXIT_CODE` or `EXIT_STATUS` is caught before the image build. Keep both workflow assertions synchronized with the drop-in and helper whenever the hook changes.
