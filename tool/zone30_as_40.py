"""Routing-only tweak (Alban): count 30 km/h streets as faster ones.

Speed: ZONE30_SPEED environment variable, default 49: "count them as 50"
(Alban, 2026-12-11), one less because no real limit is 49. The app
recognises it and shows the legal 30 (OfflineRouter.displayedLimit). The script keeps its old name so the build stays the same.

Bordeaux is full of 30 zones; at 30 km/h the engine avoids them in favour of
big avenues. Valhalla takes edge speeds from `maxspeed`, so ways limited to
30 get maxspeed=ZONE30_SPEED in the copy of the OSM data the routing graph is built
from. Displayed times stay real: they come from TomTom live traffic.

Usage: ZONE30_SPEED=49 python zone30_as_40.py IN_WAYS.osm.pbf OUT_WAYS.osm.pbf
IN_WAYS holds only the 30 km/h ways (osmium tags-filter, see
build_routing_tiles.sh); OUT_WAYS gets the same ways with the new tags.
"""
import os
import sys

import osmium

SPEED = os.environ.get("ZONE30_SPEED", "49")

SPEED_KEYS = ("maxspeed", "maxspeed:forward", "maxspeed:backward")
ZONE30 = {"FR:30", "FR:zone30", "FR:zone:30"}


def is_30(tags) -> bool:
    if any(tags.get(k) == "30" for k in SPEED_KEYS):
        return True
    return tags.get("zone:maxspeed") in ZONE30 or tags.get("maxspeed:type") in ZONE30


class Rewriter(osmium.SimpleHandler):
    def __init__(self, writer):
        super().__init__()
        self.writer = writer
        self.count = 0

    def way(self, w):
        tags = dict(w.tags)
        if not is_30(tags):
            self.writer.add_way(w)
            return
        for k in SPEED_KEYS:
            if tags.get(k) == "30":
                tags[k] = SPEED
        if "maxspeed" not in tags:
            tags["maxspeed"] = SPEED
        self.writer.add_way(w.replace(tags=tags))
        self.count += 1


def main(src: str, dst: str) -> None:
    writer = osmium.SimpleWriter(dst)
    handler = Rewriter(writer)
    handler.apply_file(src)
    writer.close()
    print(f"zone30_as_40: {handler.count} ways set to {SPEED} km/h")


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
