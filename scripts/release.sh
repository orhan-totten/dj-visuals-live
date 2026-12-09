#!/bin/zsh
# Builds a Release copy of On One Visuals and the oosim tool into dist/.
#   scripts/release.sh
# With a "Developer ID Application" certificate and NOTARY_PROFILE set (a profile saved with
# `xcrun notarytool store-credentials`), it is also notarised and stapled so other Macs open it
# without warnings. Without them it runs on this Mac and on Macs that allow it in Privacy & Security.
set -euo pipefail
cd ${0:A:h:h}
version=$(sed -n 's/.*MARKETING_VERSION: "\(.*\)"/\1/p' project.yml | head -1)
dist=dist
rm -rf $dist && mkdir -p $dist

xcodegen generate --quiet
xcodebuild -quiet -project OnOneVisuals.xcodeproj -scheme OnOneVisuals -configuration Release \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/Release build
ditto .build/Release/Build/Products/Release/OnOneVisuals.app $dist/OnOneVisuals.app
scripts/sign.sh $dist/OnOneVisuals.app

swift build -c release --package-path Packages/OOSim --scratch-path .build/OOSim-release --product oosim
cp .build/OOSim-release/release/oosim $dist/oosim
# The tool reads controller profiles from the resource bundle next to it.
cp -R .build/OOSim-release/release/OOSerato_OOSerato.bundle $dist/
cp Packages/OOSim/Examples/*.json $dist/ 2>/dev/null || true

zip=$dist/OnOneVisuals-$version.zip
ditto -c -k --keepParent $dist/OnOneVisuals.app $zip
if [[ -n ${NOTARY_PROFILE:-} ]] && codesign -dv $dist/OnOneVisuals.app 2>&1 | grep -q 'Developer ID Application'; then
    xcrun notarytool submit $zip --keychain-profile $NOTARY_PROFILE --wait
    xcrun stapler staple $dist/OnOneVisuals.app
    rm $zip && ditto -c -k --keepParent $dist/OnOneVisuals.app $zip
    print "Notarised."
else
    print "Not notarised (needs a Developer ID Application certificate and NOTARY_PROFILE)."
fi
print "Built $zip and $dist/oosim"
