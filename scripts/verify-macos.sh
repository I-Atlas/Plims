#!/bin/bash
# Check the actual files, including unlisted helpers nested in the bundle.
set -euo pipefail

[[ $# -ge 1 ]] || { echo "Usage: $0 <directory or Mach-O> ..." >&2; exit 2; }
inventory=$(mktemp)
trap 'rm -f "$inventory"' EXIT
find "$@" -type f -print0 > "$inventory"
count=0
while IFS= read -r -d '' binary; do
    kind=$(file -b "$binary")
    [[ "$kind" == *Mach-O* ]] || continue
    archs=$(xcrun lipo -archs "$binary")
    if [[ "$archs" != arm64 ]]; then
        echo "Expected exactly arm64, found $archs in $binary" >&2
        exit 1
    fi
    settings=$(xcrun vtool -show-build "$binary")
    if ! grep -Eq 'platform[[:space:]]+MACOS$' <<<"$settings"; then
        echo "Expected macOS in $binary" >&2
        exit 1
    fi
    minos=$(printf '%s\n' "$settings" | awk '$1 == "minos" {print $2}')
    if [[ "$minos" != 14.0 && "$minos" != 14.0.0 ]]; then
        echo "Expected macOS 14.0, found $minos in $binary" >&2
        exit 1
    fi
    printf '%s macOS %s %s\n' "$archs" "$minos" "$binary"
    ((count += 1))
done < "$inventory"
(( count > 0 )) || { echo "No Mach-O files found" >&2; exit 1; }
