"""Saves the OpenStreetMap data needed to check toll station positions in
Nouvelle-Aquitaine (and the motorway ends just outside it) to
tool/tolls/osm_snapshot_na.json.

For every motorway junction it keeps the motorway refs of the ways it is on,
its exit number (`ref`), `name`, `exit_to` and position; for every toll booth
its name, operator and position. The station check itself is done offline
from this file (see verify_stations.py).

Run: python3 tool/tolls/osm_snapshot.py  (network access to Overpass needed;
the "Toll OSM snapshot" workflow runs it on GitHub).
"""
import json
import time
import urllib.parse
import urllib.request
from pathlib import Path

OVERPASS = "https://overpass-api.de/api/interpreter"
OUT = Path(__file__).resolve().parent / "osm_snapshot_na.json"
# south, west, north, east: Nouvelle-Aquitaine plus Vendée, Toulouse and Tours.
BBOX = "42.7,-2.1,47.5,2.8"


def overpass(query: str) -> list:
    data = urllib.parse.urlencode({"data": query}).encode()
    for attempt in range(5):
        try:
            req = urllib.request.Request(OVERPASS, data=data, headers={"User-Agent": "gps-lzrs-toll-data"})
            with urllib.request.urlopen(req, timeout=600) as res:
                return json.load(res)["elements"]
        except Exception as e:  # noqa: BLE001 - retry on any network error
            print(f"overpass retry {attempt + 1}: {e}")
            time.sleep(30 * (attempt + 1))
    raise RuntimeError("Overpass unavailable")


def main() -> None:
    q = (
        f"[out:json][timeout:500][bbox:{BBOX}];"
        "way[highway=motorway][ref]->.mm;"
        "node(w.mm)[highway=motorway_junction]->.j;"
        "(.mm; .j;);"
        "out body;"
        "nwr[barrier=toll_booth];out center tags;"
    )
    elements = overpass(q)
    ways = {e["id"]: e for e in elements if e["type"] == "way" and "nodes" in e}
    refs_of_node: dict = {}
    for w in ways.values():
        tags = w.get("tags", {})
        if tags.get("highway") != "motorway":
            continue
        refs = {r.strip().replace(" ", "") for r in tags.get("ref", "").replace(",", ";").split(";") if r.strip()}
        for n in w["nodes"]:
            refs_of_node.setdefault(n, set()).update(refs)
    junctions, booths, seen = [], [], set()
    for e in elements:
        key = (e["type"], e["id"])
        if key in seen:
            continue
        seen.add(key)
        tags = e.get("tags", {})
        if e["type"] == "node" and tags.get("highway") == "motorway_junction":
            junctions.append({
                "id": e["id"], "lat": e["lat"], "lon": e["lon"],
                "motorways": sorted(refs_of_node.get(e["id"], ())),
                "ref": tags.get("ref"), "name": tags.get("name"),
                "exit_to": tags.get("exit_to") or tags.get("destination"),
            })
        elif tags.get("barrier") == "toll_booth":
            c = e if "lat" in e else e.get("center", {})
            booths.append({
                "id": f"{e['type'][0]}{e['id']}", "lat": c.get("lat"), "lon": c.get("lon"),
                "name": tags.get("name"), "operator": tags.get("operator"),
            })
    OUT.write_text(json.dumps({
        "source": "OpenStreetMap contributors, ODbL, via Overpass API",
        "bbox": BBOX,
        "junctions": sorted(junctions, key=lambda j: j["id"]),
        "toll_booths": sorted(booths, key=lambda b: b["id"]),
    }, ensure_ascii=False, indent=0) + "\n")
    print(f"{len(junctions)} junctions, {len(booths)} toll booths -> {OUT}")


if __name__ == "__main__":
    main()
