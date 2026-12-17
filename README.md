# DavCOS

DavCOS is a custom Linux distribution based on **Bazzite DX**, **Universal Blue**, and **bootc**.

## Images and variants

| Image | Target | Tags |
|---|---|---|
| ghcr.io/dav-cos/davcos | AMD / Mesa | develop from dev, latest from main |
| ghcr.io/dav-cos/davcos-nvidia | NVIDIA | develop from dev, latest from main |

Both images derive from ghcr.io/ublue-os/bazzite-dx:stable. The NVIDIA variant currently adds drivers through Universal Blue NVIDIA Open AKMODS, selecting a build compatible with the base image kernel. The CachyOS kernel transition and its matching NVIDIA module build are in progress; see the implementation notes for the staged migration. The stable tag is promoted manually.

## GitHub Actions

- **Build DavCOS images** builds and publishes the OCI images to GHCR.
- **Build DavCOS disk images** generates the configured disk images, including QCOW2.
- **Build DavCOS Live ISO** manually generates a KDE Plasma Live ISO. Its variant input selects the AMD or NVIDIA installation payload.
- **Test CachyOS kernel integration** builds an isolated, unpublished test image from dev to validate the matching CachyOS kernel/devel package pair, MOK kernel signing, and the bootc single-kernel layout. It does not publish or modify the production images.
- **Test NVIDIA Open Kernel Modules** builds an isolated, unpublished image from dev, forces RPM Fusion's kernel-open build, and checks that NVIDIA modules are built and signed for both the CachyOS default kernel and the retained Bazzite kernel. It does not publish or modify the production images.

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

## Documentation

See [docs/DAVCOS-IMPLEMENTATION.md](docs/DAVCOS-IMPLEMENTATION.md) for implementation details, AKMODS, BTRFS, local builds, the installer, and validation status.

## Status

The AMD and NVIDIA Live ISO pipelines have completed successfully, and their ISO uploads to MEGA have been verified. Both variants have been booted in a UEFI virtual machine with Secure Boot enabled, installed successfully, and confirmed to complete their first boot from disk. BTRFS is used for installation.

The image workflow validates that the Secure Boot signing key matches the public MOK certificate and that the Cosign private key matches the committed public key before publishing. The isolated CachyOS kernel test workflow has passed; it is separate from the production image pipelines.

The latest isolated NVIDIA Open Kernel Module test successfully compiled the Open modules for the CachyOS kernel and generated the kernel-specific RPM. DNF5 reported the generated local RPM as available but did not install it. The explicit installation fallback then reached RPM, which rejected the package because the generated kmod RPM itself is unsigned. This is distinct from Secure Boot module signing: the kernel module files are signed individually with the DavCOS MOK key during RPM packaging, while the RPM container has no RPM package signature. The test now invokes RPM with --nosignature for this local generated package only, while retaining mandatory checks that every installed NVIDIA module reports the expected DavCOS MOK signer and that the nvidia module has the open-module license. The next run must validate this distinction, both kernel builds, and explicit initramfs rebuilds. The CachyOS kernel and RPM Fusion NVIDIA modules are not yet enabled in production. Alternate-kernel boot integration remains pending.

Remaining validation includes testing the NVIDIA image on the MSI RTX 5080 laptop, checking BTRFS snapshot and rollback behavior, and completing the kernel and Secure Boot integration.
