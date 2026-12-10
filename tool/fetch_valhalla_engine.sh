#!/usr/bin/env bash
# Downloads the prebuilt Valhalla engine (valhalla-mobile release) into the
# valhalla_router plugin, where its Package.swift expects it. Run before any
# iOS build. The checksum is the one valhalla-mobile publishes for SwiftPM.
set -euo pipefail
version="0.6.6"
sha256="b28e73f6d314fa7fea9f27f1ce8683867f3afec920411d35dddeb8419bbc5518"
dest="$(dirname "$0")/../packages/valhalla_router/ios/valhalla_router/Frameworks"
if [ -d "$dest/valhalla-wrapper.xcframework" ]; then echo "already there"; exit 0; fi
tmp="$(mktemp -d)"
curl -sSfL --retry 3 -o "$tmp/w.zip" \
  "https://github.com/Rallista/valhalla-mobile/releases/download/$version/valhalla-wrapper.xcframework.zip"
echo "$sha256  $tmp/w.zip" | shasum -a 256 -c -
mkdir -p "$dest"
unzip -q "$tmp/w.zip" -d "$dest"
rm -rf "$tmp"
ls "$dest"
