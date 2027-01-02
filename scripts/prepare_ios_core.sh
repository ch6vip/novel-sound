#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ "$(uname -s)" != Darwin ]]; then echo 'macOS with Xcode is required.' >&2; exit 1; fi
version="$(sed -n 's/^version:[[:space:]]*//p' "$ROOT/pubspec.yaml" | tr -d '\r')"
if [[ "$version" != '1.0.209+226' ]]; then
  echo "No verified iOS archives for App version $version" >&2; exit 1
fi
core="$ROOT/prebuilt/core"
# SHA256 pinned to novel-core 33c13a8c40194280f54b5542c7bf21160253d19c (Actions run 53198889955, static iOS validation).
(
  cd "$core"
  shasum -a 256 -c <<'SUMS'
0e3a509c019e9a3b86a9e16e9240628a2d189e8e19a2d2759c404ec1738e6b26  fqapi_core-1.0.209+226-ios-arm64.a
c7a38924ceec45559ff32caa5247acae25688883d4d15cf7239e05efa5a3876a  fqapi_core-1.0.209+226-ios-sim-arm64.a
a3036c2a987fe19c4d691efd61679a476f1ce7ce9044cf0e2e34f60fb748ffe4  fqapi_core-1.0.209+226-ios-sim-x86_64.a
SUMS
)
device="$core/fqapi_core-$version-ios-arm64.a"
sim_arm="$core/fqapi_core-$version-ios-sim-arm64.a"
sim_intel="$core/fqapi_core-$version-ios-sim-x86_64.a"
xcrun lipo "$device" -verify_arch arm64
xcrun lipo "$sim_arm" -verify_arch arm64
xcrun lipo "$sim_intel" -verify_arch x86_64
mkdir -p "$ROOT/ios/Frameworks/iphoneos" "$ROOT/ios/Frameworks/iphonesimulator"
cp "$device" "$ROOT/ios/Frameworks/iphoneos/libfqapi_core.a"
# Only simulator slices may share a fat archive; device arm64 has a different platform.
sim_library="$ROOT/ios/Frameworks/iphonesimulator/libfqapi_core.a"
xcrun lipo -create "$sim_arm" "$sim_intel" -output "$sim_library"
# Xcode 27's lipo can interpret a second architecture as another input file.
for arch in arm64 x86_64; do
  xcrun lipo "$sim_library" -verify_arch "$arch" || {
    echo "Failed to verify $arch in $sim_library" >&2
    exit 1
  }
done
