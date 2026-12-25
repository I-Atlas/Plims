#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export ARCHS=arm64 MACOSX_DEPLOYMENT_TARGET=14.0
export CARGO_TARGET_DIR="$PWD/target"
export CLANG_MODULE_CACHE_PATH="$PWD/target/clang-cache"
target=aarch64-apple-darwin
[[ $(uname -s) == Darwin && $(uname -m) == "$ARCHS" ]] || {
    echo 'Run on native Apple Silicon macOS' >&2
    exit 1
}
sw_vers
echo "host=$(uname -m) ARCHS=$ARCHS MACOSX_DEPLOYMENT_TARGET=$MACOSX_DEPLOYMENT_TARGET"
xcrun swiftc --version
scripts/test-macos.sh
rustc -vV
pin=$(awk -F'"' '/^channel = / {print $2}' rust-toolchain.toml)
rustc -vV | grep -Fx "release: $pin"
rustc -vV | grep -Fx "host: $target"
rustc --print cfg --target "$target" | grep -Fx 'target_arch="aarch64"'
cargo --version
lock=$(shasum -a 256 Cargo.lock)
cargo build --workspace --locked
cargo run --locked --bin plims -- --help
cargo build --locked -p plims-ffi --features bindgen --bin plims-bindgen

mkdir -p target/macos
work=$(mktemp -d "$CARGO_TARGET_DIR/macos/check.XXXXXX")
trap 'rm -rf "$work"' EXIT
cp specs/fixtures/{corners,portrait,corrupt,landscape}.png specs/fixtures/rotated.jpg "$work/"
jpeg_bytes=$(stat -f %z "$work/rotated.jpg")
for profile in debug release; do
    if [[ $profile == debug ]]; then
        cargo_profile=dev
        optimization=-Onone
    else
        cargo_profile=release
        optimization=-O
    fi
    echo "$profile ARCHS=$ARCHS Rust=$target minOS=$MACOSX_DEPLOYMENT_TARGET"
    cargo build --locked --target "$target" --profile "$cargo_profile" -p plims-ffi -p plims-cli
    build="$CARGO_TARGET_DIR/$target/$profile"
    generated="$work/$profile"
    product="$CARGO_TARGET_DIR/macos/$profile"
    contents="$product/Plims.app/Contents"
    mkdir -p "$generated" "$contents"/{MacOS,Frameworks}
    cp apps/macos/Info.plist "$contents/"
    [[ $(plutil -extract LSMinimumSystemVersion raw "$contents/Info.plist") == "$MACOSX_DEPLOYMENT_TARGET" ]]
    cp "$build/plims" "$product/plims"
    lib="$contents/Frameworks/libplims_ffi.dylib"
    cp "$build/libplims_ffi.dylib" "$lib"
    "$CARGO_TARGET_DIR/debug/plims-bindgen" generate --library "$build/libplims_ffi.dylib" \
        --language swift --out-dir "$generated" --no-format
    xcrun install_name_tool -id @rpath/libplims_ffi.dylib "$lib"
    codesign --force --sign - "$lib"
    helper="$contents/MacOS/PlimsVideo"
    xcrun swiftc -swift-version 6 -target "$ARCHS-apple-macosx$MACOSX_DEPLOYMENT_TARGET" \
        "$optimization" -warnings-as-errors apps/macos/VideoHelper/*.swift -o "$helper"
    codesign --force --sign - "$helper"
    cp "$helper" "$generated/PlimsVideo"
    xcrun swiftc -swift-version 6 -target "$ARCHS-apple-macosx$MACOSX_DEPLOYMENT_TARGET" \
        "$optimization" -warnings-as-errors -D PLIMS_VIDEO_TESTS apps/macos/VideoHelper/*.swift \
        apps/macos/Tests/VideoHelperTests.swift -o "$generated/VideoHelperTests"
    "$generated/VideoHelperTests"
    host="$contents/MacOS/Plims"
    swift_args=(
        -swift-version 6 -target "$ARCHS-apple-macosx$MACOSX_DEPLOYMENT_TARGET"
        "$optimization" -I "$generated" -Xcc "-fmodule-map-file=$generated/PlimsEngineFFI.modulemap"
        "$generated/PlimsEngine.swift" apps/macos/ProbeSession.swift
        -L "$contents/Frameworks" -lplims_ffi -Xlinker -rpath
    )
    desktop_sources=()
    for source in apps/macos/*.swift; do
        case "$source" in */ProbeHost.swift|*/ProbeSession.swift) continue ;; esac
        desktop_sources+=("$source")
    done
    xcrun swiftc "${swift_args[@]}" -Xlinker @executable_path/../Frameworks \
        "${desktop_sources[@]}" apps/macos/ProbeHost.swift -o "$host"
    codesign --force --sign - "$product/Plims.app"
    codesign --verify --strict "$product/Plims.app"
    xcrun swiftc "${swift_args[@]}" -Xlinker "$contents/Frameworks" -D PLIMS_BRIDGE \
        apps/macos/Tests/ProbeSessionTests.swift -o "$generated/BridgeTests"
    "$generated/BridgeTests" "$work/corners.png" "$work/corrupt.png"
    xcrun swiftc "${swift_args[@]}" -Xlinker "$contents/Frameworks" -warnings-as-errors \
        "${desktop_sources[@]}" apps/macos/Tests/{Desktop,Preferences,Workflow,BatchModel,BatchRunner,Video,Fit,Compare}Tests.swift \
        apps/macos/Tests/{ClipboardIO,FolderWatcher,InputAutomation}Tests.swift \
        apps/macos/Tests/VideoFixtures.swift -o "$generated/DesktopTests"
    scripts/verify-macos.sh "$product"
    for probe in "$host" "$product/plims"; do
        args=("$probe")
        if [[ "$probe" == "$product/plims" ]]; then args+=(inspect); fi
        RESULT=$("${args[@]}" "$work/corners.png")
        echo "$probe $RESULT"
        [[ "$RESULT" == 'image/png 3x2 (94 bytes, transparency: true)' ]]
        [[ $("${args[@]}" "$work/portrait.png") == 'image/png 2x3 (95 bytes, transparency: true)' ]]
        [[ $("${args[@]}" "$work/rotated.jpg") == "image/jpeg 3000x1500 ($jpeg_bytes bytes, transparency: false)" ]]
        status=0
        "${args[@]}" "$work/corrupt.png" > "$work/stdout" 2> "$work/stderr" || status=$?
        [[ $status == 3 && ! -s "$work/stdout" ]]
        grep '^corrupt_media' "$work/stderr"
    done
    mkdir "$generated/out"
    xcrun swiftc -swift-version 6 -parse-as-library -warnings-as-errors \
        -target "$ARCHS-apple-macosx$MACOSX_DEPLOYMENT_TARGET" "$optimization" \
        apps/macos/Tests/WebReadyTests.swift -o "$generated/WebReadyTests"
    "$product/plims" pipeline run web-ready "$work/landscape.png" "$work/rotated.jpg" \
        --output-dir "$generated/out" --json > "$generated/cli.json"
    [[ $(plutil -extract revision raw "$generated/cli.json") == 1 ]]
    "$generated/WebReadyTests" "$generated/out" < "$generated/cli.json"
    status=0
    "$product/plims" pipeline run web-ready "$work/corrupt.png" --output-dir "$generated/out" \
        --json > "$generated/failure.json" 2> "$generated/failure.log" || status=$?
    [[ $status == 3 && $(plutil -extract items.0.error raw "$generated/failure.json") == corrupt_media ]]
    "$generated/DesktopTests" "$generated/out"
    xcrun swiftc "${swift_args[@]}" -Xlinker "$contents/Frameworks" -warnings-as-errors \
        "${desktop_sources[@]}" apps/macos/Tests/ResultCardTests.swift -o "$generated/CardTests"
    "$generated/CardTests" "$generated/out/landscape.plims.webp"
    for name in corners.png portrait.png corrupt.png landscape.png rotated.jpg; do
        cmp "specs/fixtures/$name" "$work/$name"
    done
done
[[ "$lock" == "$(shasum -a 256 Cargo.lock)" ]]
echo "Unchanged $lock"
