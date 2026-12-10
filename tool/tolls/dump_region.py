"""Dumps every motorway junction and toll booth of a few departments from
OpenStreetMap, with the motorway they belong to, so toll stations can be
checked one by one offline.

Run: python3 tool/tolls/dump_region.py  ->  tool/tolls/data/osm_region.json
"""
import json
import urllib.parse
import urllib.request
from pathlib import Path

DEPARTMENTS = ["Gironde", "Charente", "Charente-Maritime", "Deux-Sèvres"]
OUT = Path(__file__).resolve().parent / "data" / "osm_region.json"


def overpass(query: str) -> list:
    data = urllib.parse.urlencode({"data": query}).encode()
    req = urllib.request.Request("https://overpass-api.de/api/interpreter", data=data,
                                 headers={"User-Agent": "gps-lzrs-toll-data"})
    with urllib.request.urlopen(req, timeout=900) as res:
        return json.load(res)["elements"]


def main() -> None:
    result = {}
    for dep in DEPARTMENTS:
        q = (
            f'[out:json][timeout:600];area["name"="{dep}"]["admin_level"="6"]->.d;'
            "way[highway~\"^motorway(_link)?$\"](area.d)->.m;.m out tags ids;"
            "node(w.m)[highway=motorway_junction];out;"
            "nwr[barrier=toll_booth](area.d);out center;"
            "way[highway=motorway](area.d)->.mw;node(w.mw)[barrier=toll_booth];out;"
        )
        elements = overpass(q)
        ways = {e["id"]: e.get("tags", {}) for e in elements if e["type"] == "way" and "nodes" not in e and "center" not in e}
        items = []
        for e in elements:
            t = e.get("tags", {})
            if e["type"] == "way" and "center" not in e:
                continue
            lat = e.get("lat", e.get("center", {}).get("lat"))
            lon = e.get("lon", e.get("center", {}).get("lon"))
            items.append({
                "id": f'{e["type"]}/{e["id"]}', "lat": lat, "lon": lon,
                "highway": t.get("highway"), "barrier": t.get("barrier"),
                "ref": t.get("ref"), "name": t.get("name"),
                "exit_to": t.get("exit_to"), "destination": t.get("destination"),
            })
        result[dep] = {"items": items, "motorway_refs": sorted({w.get("ref", "") for w in ways.values() if w.get("ref")})}
        print(dep, len(items), "items")
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_text(json.dumps(result, ensure_ascii=False, indent=1) + "\n")


if __name__ == "__main__":
    main()
