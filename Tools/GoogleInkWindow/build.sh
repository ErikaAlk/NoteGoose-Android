#!/bin/bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
work=${1:?supply a build directory}
mkdir -p "$work"
work=$(cd "$work" && pwd)
ink=ink-1b7a473979750049b85f69c85650e01c1e600aee
absl=abseil-cpp-20260526.0
fetch() {
    if [[ ! -f "$work/$1.tgz" ]]; then
        curl --fail --location --retry 2 --silent --show-error "https://codeload.github.com/$2/tar.gz/$3" -o "$work/$1.tgz"
    fi
    (cd "$work" && printf '%s  %s.tgz\n' "$4" "$1" | shasum -a 256 -c -)
    tar xzf "$work/$1.tgz" -C "$stage"
}
stage=$(mktemp -d "$work/window.XXXXXX")
fetch "$ink" google/ink 1b7a473979750049b85f69c85650e01c1e600aee 151dc2760ba0182bb27d59df6789f9173bc5700a0eba1f025b26cce414e4b2ee
fetch "$absl" abseil/abseil-cpp 20260526.0 6e1aee535473414164bf83e4ebc40240dec71a4701f8a642d906e95bea1aea0c
work="$stage"
slice() {
    local sdk=$1 platform=iOS deployment=18.0
    if [[ $sdk == macosx ]]; then platform=Darwin; deployment=14.0; fi
    local build="$work/product-$sdk"
    cmake -S "$here" -B "$build" -G Ninja -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_SYSTEM_NAME="$platform" -DCMAKE_OSX_SYSROOT="$(xcrun --sdk "$sdk" --show-sdk-path)" \
        -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET="$deployment" \
        -DABSL_SOURCE="$work/$absl" -DINK_SOURCE="$work/$ink"
    cmake --build "$build" --target ink-window --parallel 4
    find "$build/absl" -name '*.a' >"$build/window-libs.txt"
    echo "$build/libink-window.a" >>"$build/window-libs.txt"
    local framework="$stage/$sdk/GoogleInkWindow.framework"
    mkdir -p "$framework/Headers" "$framework/Modules"
    cp "$here/include/GoogleInkWindow.h" "$framework/Headers"
    cp "$here/include/module.modulemap" "$framework/Modules"
    # The static framework also distributes Abseil. Preserve its upstream declaration.
    local resources="$framework"
    if [[ $sdk == macosx ]]; then resources="$framework/Versions/A/Resources"; fi
    mkdir -p "$resources"
    cp "$work/$absl/PrivacyInfo.xcprivacy" "$resources/"
    xcrun libtool -static -filelist "$build/window-libs.txt" -o "$framework/GoogleInkWindow"
    python3 - "$framework/Info.plist" "$deployment" "$sdk" <<'PYINFO'
import sys,plistlib
with open(sys.argv[1],'wb') as f:
    plistlib.dump(dict(CFBundleIdentifier='app.notegoose.GoogleInkWindow',CFBundleExecutable='GoogleInkWindow',
                       CFBundlePackageType='FMWK',CFBundleName='GoogleInkWindow',CFBundleVersion='1',
                       CFBundleShortVersionString='1.0',MinimumOSVersion=sys.argv[2],
                       CFBundleSupportedPlatforms=[{'macosx':'MacOSX','iphoneos':'iPhoneOS','iphonesimulator':'iPhoneSimulator'}[sys.argv[3]]]),f)
PYINFO
}
pids=()
args=()
for sdk in iphoneos iphonesimulator macosx; do
    slice "$sdk" >"$stage/$sdk.log" 2>&1 & pids+=($!)
    args+=(-framework "$stage/$sdk/GoogleInkWindow.framework")
done
for pid in "${pids[@]}"; do wait "$pid"; done
xcodebuild -create-xcframework "${args[@]}" -output "$stage/GoogleInkWindow.xcframework"
mkdir -p "$repo/Vendor/Notices"
cp "$work/$ink/LICENSE" "$repo/Vendor/Notices/GoogleInk.txt"
cp "$work/$absl/LICENSE" "$repo/Vendor/Notices/Abseil-20260526.txt"
if [[ -e "$repo/Vendor/GoogleInkWindow.xcframework" ]]; then
    mv "$repo/Vendor/GoogleInkWindow.xcframework" "$stage/previous.xcframework"
fi
mv "$stage/GoogleInkWindow.xcframework" "$repo/Vendor/"
