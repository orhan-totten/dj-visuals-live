#!/bin/zsh
# Builds the Debug app, signs it with a stable identity (so permissions survive rebuilds) and opens it.
set -euo pipefail
cd ${0:A:h:h}
xcodegen generate --quiet
xcodebuild -quiet -project OnOneVisuals.xcodeproj -scheme OnOneVisuals \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/DerivedData build
app=.build/DerivedData/Build/Products/Debug/OnOneVisuals.app
scripts/sign.sh $app
pkill -f "$app/Contents/MacOS" 2>/dev/null || true
open $app
