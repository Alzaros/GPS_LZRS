#!/usr/bin/env bash
# Builds the web preview of the interface (demo mode: simulated GPS, search
# and routes, no TomTom key) into build/web_preview, keeping only the files a
# static host needs. Usage: tool/build_web_preview.sh
set -euo pipefail
cd "$(dirname "$0")/.."
flutter build web --release --no-web-resources-cdn --dart-define=DEMO=true
out=build/web_preview
rm -rf "$out" && mkdir -p "$out"
cd build/web
find . -type f \
  ! -name '*.symbols' ! -name '*.map' ! -name '*.frag' ! -name '*.bin' \
  ! -name NOTICES ! -name .last_build_id ! -name version.json \
  ! -name flutter_service_worker.js \
  ! -path './canvaskit/skwasm*' ! -path './canvaskit/wimp*' ! -path './canvaskit/webparagraph/*' \
  ! -path './icons/Icon-maskable-*' \
  -exec cp --parents {} "../../$out/" \;
echo "Preview ready in $out"
