#!/usr/bin/env bash
set -euo pipefail

bridge="${1:-system_files/usr/libexec/davcos/davcos-spice-clipboard-bridge}"
[[ -f "$bridge" ]] || { echo "Bridge script not found: $bridge" >&2; exit 1; }

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT
mkdir -p "$tmpdir/bin"
export XDG_RUNTIME_DIR="$tmpdir"
export FAKE_CLIPBOARD="$tmpdir/clipboard"
export FAKE_LOG="$tmpdir/writes.log"
: > "$FAKE_CLIPBOARD"
: > "$FAKE_LOG"

cat > "$tmpdir/bin/xclip" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${1:-}" == "-o" ]]; then
    cat "$FAKE_CLIPBOARD"
    exit 0
fi
if [[ "${1:-}" == "-selection" && "${2:-}" == "clipboard" && "${3:-}" == "-i" && -f "${4:-}" ]]; then
    if [[ -e "/proc/$/fd/9" ]]; then
        echo "xclip inherited the clipboard flock descriptor" >&2
        exit 3
    fi
    cat "$4" > "$FAKE_CLIPBOARD"
    printf 'write\n' >> "$FAKE_LOG"
    exit 0
fi
echo "Unexpected xclip invocation: $*" >&2
exit 2
MOCK
chmod +x "$tmpdir/bin/xclip"
export PATH="$tmpdir/bin:$PATH"

# An unchanged clipboard must not be written back to X11.
printf 'same text\n' > "$FAKE_CLIPBOARD"
printf 'same text\n' | bash "$bridge" --sync
[[ ! -s "$FAKE_LOG" ]] || { echo "Duplicate clipboard content was written" >&2; exit 1; }

# A changed clipboard must be forwarded exactly, including trailing newlines.
printf 'new text\n\n' | bash "$bridge" --sync
printf 'new text\n\n' | cmp - "$FAKE_CLIPBOARD"
[[ "$(wc -l < "$FAKE_LOG")" -eq 1 ]] || { echo "Expected exactly one clipboard write" >&2; exit 1; }

# The reflected Wayland event must be deduplicated.
printf 'new text\n\n' | bash "$bridge" --sync
[[ "$(wc -l < "$FAKE_LOG")" -eq 1 ]] || { echo "Reflected clipboard content caused a feedback write" >&2; exit 1; }

echo "PASS: clipboard deduplication, exact text preservation, feedback-loop prevention, and lock-fd isolation"
