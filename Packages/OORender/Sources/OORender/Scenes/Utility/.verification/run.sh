#!/usr/bin/env bash
set -euo pipefail

fixtures="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
package="$(cd "$fixtures/../../../../.." && pwd)"
stage="$(mktemp -d "${TMPDIR:-/tmp}/onone-w4b-tests.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/OORender/Tests/OORenderTests"
cp "$package/Package.swift" "$stage/OORender/Package.swift"
ln -s "$package/Sources" "$stage/OORender/Sources"
ln -s "$package/../OOCore" "$stage/OOCore"
cp "$fixtures/"*.swift "$stage/OORender/Tests/OORenderTests/"
swift test --package-path "$stage/OORender" "$@"
