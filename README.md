# DavCOS

DavCOS is a custom Linux distribution based on **Bazzite DX**, **Universal Blue**, and **bootc**.

## Images and variants

| Image | Target | Tags |
|---|---|---|
| `ghcr.io/dav-cos/davcos` | AMD / Mesa | `develop` from `dev`, `latest` from `main` |
| `ghcr.io/dav-cos/davcos-nvidia` | NVIDIA | `develop` from `dev`, `latest` from `main` |

Both images derive from `ghcr.io/ublue-os/bazzite-dx:stable`. The NVIDIA variant currently adds drivers through Universal Blue NVIDIA Open AKMODS, selecting a build compatible with the base image kernel. The CachyOS kernel transition and its matching NVIDIA module build are in progress; see the implementation notes for the staged migration. The `stable` tag is promoted manually.

## GitHub Actions

- **Build DavCOS images** builds and publishes the OCI images to GHCR.
- **Build DavCOS disk images** generates the configured disk images, including QCOW2.
- **Build DavCOS Live ISO** manually generates a KDE Plasma Live ISO. Its `variant` input selects the AMD or NVIDIA installation payload.
- **Test CachyOS kernel integration** builds an isolated, unpublished test image from `dev` to validate the matching CachyOS kernel/devel package pair, MOK kernel signing, and the bootc single-kernel layout. It does not publish or modify the production images.
- **Test NVIDIA Open Kernel Modules** builds an isolated, unpublished image from `dev`, forces RPM Fusion's `kernel-open` build, and checks that NVIDIA modules are built and signed for both the CachyOS default kernel and the retained Bazzite kernel. It does not publish or modify the production images.

The Live ISO uses a shared AMD/Mesa live environment. The selected DavCOS OCI image is embedded in the ISO and installed through Anaconda. The installer is configured for BTRFS. Steam's automatic desktop-session startup is disabled in the Live environment to prevent runtime downloads from exhausting the temporary writable overlay; Steam remains part of the installed DavCOS payload.

## Live ISO and MEGA publishing

Run **Build DavCOS Live ISO** from the Actions tab and select `amd` or `nvidia`. The ISO and its SHA-256 checksum are also retained as a GitHub artifact for 7 days.

Runs from `dev` and `main` publish to separate MEGA directories:

- `dev` → `DavCOS/develop/`, using `DavCOS-amd-develop-Live.iso` and `DavCOS-nvidia-develop-Live.iso`.
- `main` → `DavCOS/latest/`, using `DavCOS-amd-latest-Live.iso` and `DavCOS-nvidia-latest-Live.iso`.

Each run replaces only the selected variant in the directory associated with its branch. Uploads are staged under temporary names, checked by remote file size, and then moved to their stable names. MEGA download links are included in the GitHub Actions run summary.

The MEGA upload requires repository-level authentication configuration in GitHub Actions. Keep all authentication values out of the repository and workflow logs.

The rclone MEGA backend does not expose remote hashes. The workflow therefore checks remote file sizes and publishes the SHA-256 checksum as a separate sidecar file. After downloading an ISO, verify it with:

```bash
sha256sum --check DavCOS-amd-latest-Live.iso.sha256
```

For the NVIDIA ISO, use its corresponding checksum file. For development builds, replace `latest` with `develop` in the filename.

## Documentation

See [docs/DAVCOS-IMPLEMENTATION.md](docs/DAVCOS-IMPLEMENTATION.md) for implementation details, AKMODS, BTRFS, local builds, the installer, and validation status.

## Status

The AMD and NVIDIA Live ISO pipelines have completed successfully, and their ISO uploads to MEGA have been verified. Both variants have been booted in a UEFI virtual machine with Secure Boot enabled, installed successfully, and confirmed to complete their first boot from disk. BTRFS is used for installation.

The image workflow validates that the Secure Boot signing key matches the public MOK certificate and that the Cosign private key matches the committed public key before publishing. The isolated CachyOS kernel test workflow has passed; it is separate from the production image pipelines. The isolated NVIDIA Open Kernel Module test has not passed yet. After fixing the checksum and prerequisite-ordering issues, the latest run reached RPM Fusion's `akmod-nvidia` installation but failed because its `%post` hook attempted to run `akmodsbuild` as root. The first workaround attempted to create `/run/ostree-booted`, but the logs show that bootc detection is also triggered by `OSTREE_VERSION` in `/usr/lib/os-release`; that marker alone therefore did not suppress the hook. The test now temporarily removes that field from `/usr/lib/os-release` only during the RPM installation, restores the original file immediately afterward (including on failure), and then invokes `akmods` explicitly so compilation is delegated to the unprivileged build account. This revised workaround requires a successful CI rerun. The CachyOS kernel and RPM Fusion NVIDIA modules are not yet enabled in production. Alternate-kernel boot integration remains pending. Remaining validation includes testing the NVIDIA image on the MSI RTX 5080 laptop, checking BTRFS snapshot and rollback behavior, and completing the kernel and Secure Boot integration.
