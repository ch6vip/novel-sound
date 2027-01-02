#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ "$(uname -s)" != Darwin ]]; then echo 'macOS with Xcode is required.' >&2; exit 1; fi
version="$(sed -n 's/^version:[[:space:]]*//p' "$ROOT/pubspec.yaml" | tr -d '\r')"
if [[ "$version" != '1.0.209+225' ]]; then
  echo "No verified iOS archives for App version $version" >&2; exit 1
fi
core="$ROOT/prebuilt/core"
# SHA256 pinned to novel-core 33c13a8c40194280f54b5542c7bf21160253d19c (Actions run 53198889955, static iOS validation).
(
  cd "$core"
  shasum -a 256 -c <<'SUMS'
8d1bbf27364c93a987bc63ecb845b86169ec3be4992c88ca02f6353b160e1d1b  fqapi_core-1.0.209+225-ios-arm64.a
1b35ea5a348b35ef1f2594745b4c81f5544fb5e1f8f8103b796b57a44b52670a  fqapi_core-1.0.209+225-ios-sim-arm64.a
04c8bc56f0dcef00b59b665bc6550e9412a74a5378eca4333b73e5fa17c293bf  fqapi_core-1.0.209+225-ios-sim-x86_64.a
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
