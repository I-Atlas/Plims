#!/bin/bash
# Exercise the Swift delivery lifecycle and the architecture gate without Rust.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $(uname -m) == arm64 && $(uname -s) == Darwin ]]
mkdir -p target
work=$(mktemp -d "$PWD/target/swift-checks.XXXXXX")
trap 'rm -rf "$work"' EXIT
export CLANG_MODULE_CACHE_PATH="$PWD/target/clang-cache"
mkdir -p "$work/product/Contents/Helpers"
for mode in -Onone -O; do
    xcrun swiftc -swift-version 6 -warnings-as-errors -target arm64-apple-macosx14.0 \
        "$mode" apps/macos/ProbeSession.swift apps/macos/Tests/ProbeSessionTests.swift \
        -o "$work/product/Lifecycle"
    "$work/product/Lifecycle"
    xcrun swiftc -swift-version 6 -warnings-as-errors -target arm64-apple-macosx14.0 \
        "$mode" apps/macos/Shortcut.swift apps/macos/Tests/ShortcutTests.swift \
        -o "$work/ShortcutTests"
    "$work/ShortcutTests"
    scripts/verify-macos.sh "$work/product"
done

# An inert Mach-O header is sufficient. Never build or execute an Intel target.
printf '\317\372\355\376\007\000\000\001\003\000\000\000\002\000\000\000' > "$work/product/Contents/Helpers/bad-helper"
printf '\000%.0s' {1..16} >> "$work/product/Contents/Helpers/bad-helper"
if scripts/verify-macos.sh "$work/product" > "$work/log" 2>&1; then
    echo "Unexpected acceptance of incompatible helper" >&2
    exit 1
fi
grep 'x86_64.*bad-helper' "$work/log"
echo 'PASS incompatible helper rejected'
