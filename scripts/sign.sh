#!/bin/zsh
# Signs an app bundle with the best identity on this Mac, keeping the hardened runtime and entitlements.
# A stable identity matters: macOS ties microphone and audio-capture permission to the signature, so an
# ad-hoc signature (new on every build) makes it ask again after each rebuild.
#   scripts/sign.sh <path/to/OnOneVisuals.app>
# ONONE_SIGN_IDENTITY overrides the choice (a name or SHA-1 from `security find-identity -p codesigning`).
set -euo pipefail
app=${1:?usage: scripts/sign.sh <app>}
root=${0:A:h:h}
identities=$(security find-identity -v -p codesigning 2>/dev/null || true)
identity=${ONONE_SIGN_IDENTITY:-}
if [[ -z $identity ]]; then
    identity=$(print -r -- $identities | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' | head -1)
fi
if [[ -z $identity ]]; then
    identity=$(print -r -- $identities | sed -n 's/.*"\(Apple Development:[^"]*\)".*/\1/p' | head -1)
fi
if [[ -z $identity ]]; then
    identity=-
    print "No signing certificate found: signing ad hoc (macOS will re-ask for permissions after each build)."
fi
codesign --force --options runtime --timestamp=none \
    --entitlements "$root/App/OnOneVisuals.entitlements" --sign "$identity" "$app"
codesign --verify --strict "$app"
print "Signed with: $identity"
