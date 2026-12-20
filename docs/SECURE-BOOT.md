# Secure Boot key enrollment

## Purpose

DavCOS uses two independent Machine Owner Key (MOK) certificates:

- **Universal Blue MOK**: trusts the kernel and out-of-tree modules signed by the Universal Blue build infrastructure.
- **DavCOS MOK**: trusts kernel images and NVIDIA Open Kernel Modules signed with the DavCOS Secure Boot certificate.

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

The helper uses:

- `/etc/pki/akmods/certs/akmods-ublue.der` for the Universal Blue certificate;
- `/usr/share/davcos/secureboot/MOK.der` for the DavCOS certificate when present;
- otherwise, the public DavCOS certificate from the `dav-cos/davcos-trust` repository.

The downloaded or installed DavCOS certificate is checked against its pinned SHA-256 digest before it is passed to `mokutil`. The helper never accesses or requires the private signing key.

The command checks each certificate independently and skips keys that are already enrolled. It submits all missing certificates in one `mokutil --import` request, allowing MokManager to enroll them together using one temporary password. It also sets the MOK prompt timeout to indefinite, matching the Universal Blue procedure.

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

If the DavCOS certificate was downloaded only for the enrollment request and is not installed at the path above, retrieve and verify the public certificate before testing it:

```bash
curl --fail --silent --show-error --location \
  https://raw.githubusercontent.com/dav-cos/davcos-trust/main/mok/MOK.der \
  --output /tmp/DavCOS-MOK.der
echo "0640b7985466f922680680aca26deb9af1c01a25dd3ff8ad242333f8d86a95dd  /tmp/DavCOS-MOK.der" | sha256sum --check
sudo mokutil --test-key /tmp/DavCOS-MOK.der
```

## Requirements and safety

- The system must be booted in UEFI mode with EFI variables available.
- The Universal Blue certificate must be present at the path used by the current upstream `ujust enroll-secure-boot-key` recipe.
- `mokutil`, `curl`, `sha256sum`, and `sudo` must be available.
- The helper does not enable or disable Secure Boot, change firmware keys, reset the MOK database, or remove existing certificates.
- Do not use `mokutil --reset`: it would remove existing MOK enrollments.
- MOK enrollment is a firmware-mediated operation. The certificates are not trusted until the operator confirms them in MokManager during reboot.

## Repository development

The repository-level `Justfile` also contains an `enroll-secure-boot-keys` recipe for maintainers working from a DavCOS source checkout. On an installed system, use the system-wide `ujust` command shown above; the repository `Justfile` is not copied into the operating system.

## Upstream references

Universal Blue's current Just configuration enrolls its certificate from `/etc/pki/akmods/certs/akmods-ublue.der` using `mokutil --timeout -1` and `mokutil --import`. DavCOS keeps that upstream certificate and adds its own certificate to the same import request rather than replacing the Universal Blue procedure.

References:

- [Universal Blue Just configuration](https://github.com/ublue-os/config/blob/main/build/ublue-os-just/00-default.just)
- [Universal Blue custom just recipes](https://blue-build.org/learn/universal-blue/)
- [Bazzite Secure Boot documentation](https://docs.bazzite.gg/General/Installation_Guide/secure_boot/)
- [DavCOS public signing certificates](https://github.com/dav-cos/davcos-trust/tree/main/mok)
