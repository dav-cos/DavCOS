# Secure Boot key enrollment

## Purpose

DavCOS uses two independent Machine Owner Key (MOK) certificates:

- **Universal Blue MOK**: trusts the kernel and out-of-tree modules signed by the Universal Blue build infrastructure.
- **DavCOS MOK**: trusts both CachyOS/Bazzite kernel images and RPM Fusion NVIDIA Open Kernel Modules signed with the DavCOS Secure Boot certificate.

Both certificates must be enrolled when the installed system uses artifacts signed by both authorities. Enrolling one does not enroll the other.

## Integrated enrollment command

On an installed DavCOS system booted in UEFI mode, run:

```bash
ujust enroll-secure-boot-keys
```

This recipe is installed in the Universal Blue custom recipe directory and is available without cloning the DavCOS repository. The helper is installed at:

```text
/usr/libexec/davcos/enroll-secure-boot-keys
```

The production image build installs the public DavCOS certificate for enrollment and uses the matching private key only during the build to sign the kernel images and, in the NVIDIA variant, the RPM Fusion kernel modules. The helper uses the certificates already installed in the image:

- `/etc/pki/akmods/certs/akmods-ublue.der` for the Universal Blue certificate;
- `/usr/share/davcos/secureboot/MOK.der` for the DavCOS certificate.

Both files must exist and be non-empty. The helper does not download certificates and does not require network access, `curl`, or `sha256sum`. It never accesses or requires a private signing key.

The helper checks each certificate independently with `mokutil --test-key`. With the exit-status behavior used by this helper, status **0** means the certificate is absent and must be queued; status **1** means it is already enrolled or is pending enrollment. Only absent certificates are passed to `mokutil --import`. Because `--test-key` does not distinguish an enrolled certificate from a pending request, the helper reports the combined state as **enrolled or pending** rather than claiming that enrollment is complete.

All missing certificates are submitted in one `mokutil --import` request, allowing MokManager to enroll them together using one temporary password. The helper also sets the MOK prompt timeout to indefinite, matching the Universal Blue procedure.

## Completing enrollment

After the command completes:

1. Review the pending certificates printed by `mokutil --list-new`.
2. Reboot the computer.
3. In MokManager, select **Enroll MOK** and inspect/confirm the pending certificates.
4. Confirm enrollment and enter the temporary password configured by the command.
5. Reboot into DavCOS.

Verify the result with:

```bash
sudo mokutil --list-enrolled
sudo mokutil --test-key /etc/pki/akmods/certs/akmods-ublue.der
sudo mokutil --test-key /usr/share/davcos/secureboot/MOK.der
```

## Requirements and safety

- The system must be booted in UEFI mode with EFI variables available.
- Both public certificates must be present at the paths listed above.
- `mokutil` and `sudo` must be available.
- The helper does not enable or disable Secure Boot, change firmware keys, reset the MOK database, or remove existing certificates.
- Do not use `mokutil --reset`: it would remove existing MOK enrollments.
- MOK enrollment is a firmware-mediated operation. A certificate queued for enrollment is not trusted until the operator confirms it in MokManager during reboot.

## Repository development

The repository-level `Justfile` also contains an `enroll-secure-boot-keys` recipe for maintainers working from a DavCOS source checkout. On an installed system, use the system-wide `ujust` command shown above; the repository `Justfile` is not copied into the operating system.

## Upstream references

Universal Blue's current Just configuration enrolls its certificate from `/etc/pki/akmods/certs/akmods-ublue.der` using `mokutil --timeout -1` and `mokutil --import`. DavCOS retains that upstream certificate and adds its own certificate to the same import request rather than replacing the Universal Blue procedure.

References:

- [Universal Blue Just configuration](https://github.com/ublue-os/config/blob/main/build/ublue-os-just/00-default.just)
- [Universal Blue custom just recipes](https://blue-build.org/learn/universal-blue/)
- [Bazzite Secure Boot documentation](https://docs.bazzite.gg/General/Installation_Guide/secure_boot/)
- [DavCOS public signing certificates](https://github.com/dav-cos/davcos-trust/tree/main/mok)
