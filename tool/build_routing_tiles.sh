#!/usr/bin/env bash
# Builds the Valhalla routing tiles bundled in the iPhone app.
#
# Usage: tool/build_routing_tiles.sh OUT_DIR PBF [PBF...]
# Writes OUT_DIR/valhalla_tiles.tar (uncompressed: the app memory-maps it).
#
# Needs pyvalhalla pinned to the Valhalla version of valhalla-mobile
# (see packages/valhalla_router/ios/valhalla_router/Package.swift), so that
# tiles and engine match: pip install pyvalhalla==3.6.3
# Run it with that environment's python first on PATH. Also needs osmium-tool
# when several extracts are given.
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
# No admin or timezone databases (France defaults are fine for cars): point
# them at files that do not exist rather than dropping the keys.
for key in ("admin", "timezone", "traffic_extract", "landmarks"):
    if key in m:
        m[key] = f"{work}/none-{key}"
m["transit_dir"] = f"{work}/transit"
m["logging"] = {"type": "std_out", "color": False}
json.dump(config, sys.stdout, indent=1)
PY

# Regional extracts overlap at their borders: merge them (deduplicated)
# into one sorted file first.
if [ "$#" -gt 1 ]; then
  osmium merge --overwrite -o "$work/input.osm.pbf" "$@"
  set -- "$work/input.osm.pbf"
fi

# Routing-only tweak: 30 km/h streets count as ZONE30_SPEED km/h, default 49
# (tool/zone30_as_40.py).
if [ "${ZONE30_AS_40:-1}" = "1" ]; then
  if [ "$#" -gt 1 ]; then echo "expected one input after merge" >&2; exit 1; fi
  filter=(w/maxspeed=30 w/maxspeed:forward=30 w/maxspeed:backward=30
          w/zone:maxspeed=FR:30,FR:zone30 w/maxspeed:type=FR:30,FR:zone30)
  osmium tags-filter --overwrite -R -o "$work/z30.osm.pbf" "$1" "${filter[@]}"
  osmium tags-filter --overwrite -R -i -o "$work/rest.osm.pbf" "$1" "${filter[@]}"
  python -I "$(dirname "$0")/zone30_as_40.py" "$work/z30.osm.pbf" "$work/z40.osm.pbf"
  osmium merge --overwrite -o "$work/tuned.osm.pbf" "$work/rest.osm.pbf" "$work/z40.osm.pbf"
  set -- "$work/tuned.osm.pbf"
fi

python -m valhalla valhalla_build_tiles -c "$work/valhalla.json" "$@"

# Plain tar of the tile hierarchy (0/, 1/, 2/): Valhalla indexes it on open.
tar -C "$work/tiles" -cf "$out/valhalla_tiles.tar" --exclude='*.tmp' $(cd "$work/tiles" && ls -d [0-9]*)
ls -l "$out/valhalla_tiles.tar"
rm -rf "$work"
