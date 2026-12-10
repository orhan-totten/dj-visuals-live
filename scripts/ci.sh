#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

if ! command -v xcodegen >/dev/null 2>&1; then
    echo "XcodeGen is required. Install it with brew install xcodegen and rerun CI." >&2
    exit 1
fi

export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$PWD/.build/ClangModuleCache}"
export SWIFTPM_MODULECACHE_OVERRIDE="${SWIFTPM_MODULECACHE_OVERRIDE:-$PWD/.build/ManifestModuleCache}"

xcode_args=(-quiet -project OnOneVisuals.xcodeproj -scheme OnOneVisuals
    -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/DerivedData)
swiftpm_args=(test)
# An already sandboxed runner cannot start a second manifest sandbox.
if [[ ${ONONE_CI_NESTED_SANDBOX:-1} == 0 ]]; then
    xcode_args+=(-IDEPackageSupportDisableManifestSandbox=1)
    swiftpm_args+=(--disable-sandbox)
fi

# URL.path() percent-encodes ("Application%20Support"), so FileManager never finds the file and saved
# data silently fails to load. Use .path(percentEncoded: false) or .path instead.
if grep -rn --include='*.swift' '\.path()' App Packages/*/Sources; then
    echo "Use .path(percentEncoded: false) instead of .path() for file system paths." >&2
    exit 1
fi

# Every slider resets to default and sticks to neutral: use ResettableSlider (or ParamSlider), never a bare Slider.
if grep -rn --include='*.swift' -E '(^|[^A-Za-z])Slider\(' App | grep -v 'App/ResettableSlider.swift' | grep -v 'resettable-ok'; then
    echo "Use ResettableSlider instead of a bare Slider so it can reset to default and snaps to neutral." >&2
    exit 1
fi

xcodegen generate
if [[ ${ONONE_CI_HEADLESS:-0} == 1 ]]; then
    xcodebuild "${xcode_args[@]}" build build-for-testing
    xcrun xctest .build/DerivedData/Build/Products/Debug/OnOneVisualsTests.xctest
else
    xcodebuild "${xcode_args[@]}" build test
fi

for package in Packages/*/Package.swift; do
    package_dir="${package%/Package.swift}"
    package_name="${package_dir##*/}"
    swift "${swiftpm_args[@]}" --package-path "$package_dir" --scratch-path ".build/$package_name"
done
