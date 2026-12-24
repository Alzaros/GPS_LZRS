#!/usr/bin/env bash
# CI workaround: Xcode's Swift Package Manager hangs on the macOS runner while
# fetching maplibre-gl-native-distribution (a 157 MB binary). Download the
# same xcframework ourselves (checksum from that package, version 7.0.0) and
# point the maplibre_gl plugin in the pub cache at the local copy.
# Run after `flutter pub get`. Fails loudly if the plugin no longer matches.
set -euo pipefail
url="https://github.com/maplibre/maplibre-native/releases/download/ios-v7.0.0/MapLibre.dynamic.xcframework.zip"
sha256="64f2472ab7e1f76cea2b77c09fc9920668f9b3727938e0f6944263d292bf1734"

pkg="$(ls -d "${PUB_CACHE:-$HOME/.pub-cache}"/hosted/pub.dev/maplibre_gl-*/ios/maplibre_gl | tail -1)"
manifest="$pkg/Package.swift"

# The CI cache keeps the pub cache as a previous build left it: patched.
if grep -q 'binaryTarget(name: "MapLibre", path: "MapLibre.xcframework")' "$manifest" \
    && [ -f "$pkg/MapLibre.xcframework/Info.plist" ]; then
  echo "already there"; exit 0
fi
grep -q 'maplibre-gl-native-distribution.git", exact: "7.0.0"' "$manifest" || {
  echo "::error::maplibre_gl Package.swift changed, update tool/vendor_maplibre_ios.sh"; exit 1; }

if [ ! -d "$pkg/MapLibre.xcframework" ]; then
  tmp="$(mktemp -d)"
  curl -sSfL --retry 3 -o "$tmp/m.zip" "$url"
  echo "$sha256  $tmp/m.zip" | shasum -a 256 -c -
  unzip -q "$tmp/m.zip" -d "$tmp/x"
  mv "$(find "$tmp/x" -maxdepth 2 -name '*.xcframework' -type d | head -1)" "$pkg/MapLibre.xcframework"
  rm -rf "$tmp"
fi

python3 - "$manifest" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
s = s.replace('.package(url: "https://github.com/maplibre/maplibre-gl-native-distribution.git", exact: "7.0.0"),', '')
s = s.replace('.product(name: "MapLibre", package: "maplibre-gl-native-distribution")', '"MapLibre"')
s = s.replace('targets: [\n', 'targets: [\n        .binaryTarget(name: "MapLibre", path: "MapLibre.xcframework"),\n', 1)
open(p, "w").write(s)
PY
cat "$manifest"
