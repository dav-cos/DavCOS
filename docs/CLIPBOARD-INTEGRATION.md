# SPICE clipboard integration

DavCOS provides text clipboard synchronization for KDE Plasma Wayland guests running under QEMU/KVM with a SPICE guest-agent channel.

## Data flow

- Host-to-guest synchronization is handled by the standard `spice-vdagent` guest agent.
- Guest-to-host synchronization is handled by `davcos-spice-clipboard.service` in the graphical user session.
- The bridge watches Wayland text clipboard changes with `wl-paste --watch`, resolves the active Xwayland display and authority, and publishes changed text to the X11 clipboard with `xclip`.
- Before publishing, the helper reads the current X11 selection and compares it byte-for-byte with the Wayland payload. Identical content is ignored to prevent a reflected clipboard update from creating a feedback loop.

## Lock descriptor ownership

Each Wayland clipboard event starts a short-lived helper process. The helper opens descriptor 9 on `$XDG_RUNTIME_DIR/davcos-spice-clipboard.lock` and takes an exclusive `flock` while it compares and updates the X11 selection.

The `xclip` write operation starts a persistent X11 selection owner. If that process inherits descriptor 9, the lock remains held after the helper exits because the descriptor is still open in the persistent child. Subsequent clipboard-event helpers then block while trying to acquire the same lock.

The bridge therefore closes descriptor 9 specifically for the `xclip` write command:

```bash
xclip -selection clipboard -i "$new_file" 9>&-
```

The helper retains the lock until its own operation completes, but the long-lived X11 selection owner cannot retain it. This preserves serialization without holding the lock across clipboard events.

## Regression test

Run the bridge test from the repository root:

```bash
bash tests/test-spice-clipboard-bridge.sh
```

The test uses a mock `xclip` executable to verify:

- unchanged clipboard content is not written back;
- changed text is forwarded exactly, including trailing newlines;
- reflected content is deduplicated;
- the `xclip` write process does not inherit descriptor 9.

The test does not require a graphical session or a running SPICE guest agent.

## Runtime troubleshooting

Inspect the user service:

```bash
systemctl --user status davcos-spice-clipboard.service
journalctl --user -u davcos-spice-clipboard.service -b
```

The bridge requires the SPICE virtio port `/dev/virtio-ports/com.redhat.spice.0`, a running Wayland session, `wl-paste`, and a reachable Xwayland display. The integration is text-only.
