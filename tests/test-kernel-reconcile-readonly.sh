#!/usr/bin/env bash
set -euo pipefail

script="system_files/usr/libexec/davcos/reconcile-kernel-entries"

fail() {
    printf 'kernel reconciler read-only regression: %s\n' "$*" >&2
    exit 1
}

[[ -f "$script" ]] || fail "reconciler not found: $script"

# Guard against the former code paths that rewrote titles, replaced original
# files, changed their metadata, or removed legacy-looking files in OSTree's
# BLS directory.
for forbidden in \
    'source_entries' \
    'source_titles' \
    'davcos-title.' \
    'temporary_source' \
    'legacy_entry' \
    'mv -f "$temporary_source" "$source_entry"' \
    'chmod --reference="$source_entry"' \
    'chown --reference="$source_entry"' \
    '"${entries[$index]}"'; do
    if grep -Fq -- "$forbidden" "$script"; then
        fail "forbidden OSTree BLS mutation pattern found: $forbidden"
    fi
done

# Enforce the read-only contract at runtime in the reconciler's private
# mount namespace, not merely by convention.
grep -Fq 'mount --bind "$bls_dir" "$bls_dir"' "$script" || \
    fail "OSTree BLS directory is not bind-mounted"
grep -Fq 'mount -o remount,bind,ro "$bls_dir"' "$script" || \
    fail "OSTree BLS directory is not remounted read-only"

# No write-oriented helper may target the OSTree BLS directory.
if grep -Eq '(^|[[:space:]])(rm|mv|cp|install|chmod|chown|restorecon)[[:space:]].*\$bls_dir' "$script"; then
    fail "a write-oriented command references the OSTree BLS directory"
fi

printf 'kernel reconciler read-only regression: PASS\n'
