#!/usr/bin/env bash
# Builds the Valhalla routing tiles bundled in the iPhone app.
#
# Usage: tool/build_routing_tiles.sh OUT_DIR PBF [PBF...]
# Writes OUT_DIR/valhalla_tiles.tar (uncompressed: the app memory-maps it).
#
# Needs pyvalhalla pinned to the Valhalla version of valhalla-mobile
# (see packages/valhalla_router/ios/valhalla_router/Package.swift), so that
# tiles and engine match: pip install pyvalhalla==3.6.3
# Run it with that environment's python first on PATH.
set -euo pipefail

out="$(realpath -m "$1")"; shift
work="$(mktemp -d)"
mkdir -p "$out" "$work/tiles"

python -I - "$work" > "$work/valhalla.json" <<'PY'
import json, sys
from valhalla import get_config
work = sys.argv[1]
config = get_config(tile_extract="", tile_dir=f"{work}/tiles")
m = config["mjolnir"]
m["tile_extract"] = ""
# No admin or timezone databases: France defaults are fine for cars.
for key in ("admin", "timezone", "traffic_extract", "transit_dir", "landmarks"):
    m.pop(key, None)
json.dump(config, sys.stdout, indent=1)
PY

python -m valhalla valhalla_build_tiles -c "$work/valhalla.json" "$@"

# Plain tar of the tile hierarchy (0/, 1/, 2/): Valhalla indexes it on open.
tar -C "$work/tiles" -cf "$out/valhalla_tiles.tar" --exclude='*.tmp' $(cd "$work/tiles" && ls -d [0-9]*)
ls -l "$out/valhalla_tiles.tar"
rm -rf "$work"
