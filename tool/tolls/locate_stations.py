"""Adds GPS coordinates to the toll stations in assets/tolls/*.json.

Stations are matched to OpenStreetMap (Overpass API):
- ASF exits with a number: `highway=motorway_junction` whose `ref` is the
  exit number, on one of the network's motorways; ties are broken by name.
- Other stations (APRR/AREA gates, toll plazas, exits without a number):
  best name match among motorway junctions (`name`, `exit_to`,
  `destination`) and toll booths (`barrier=toll_booth`).
- `boundary` and `junction` stations have no booth and are left without
  coordinates.

Each station gets `lat`, `lon` and `match` ("exit_ref", "name" or "none").
Run: python3 tool/tolls/locate_stations.py  (network access to Overpass needed)
"""
import json
import math
import re
import sys
import time
import unicodedata
import urllib.parse
import urllib.request
from difflib import SequenceMatcher
from pathlib import Path

OVERPASS = "https://overpass-api.de/api/interpreter"
ASSETS = Path(__file__).resolve().parents[2] / "assets" / "tolls"
FILES = ["asf_class1.json", "aprr_class1.json", "area_class1.json"]
NAME_THRESHOLD = 0.82


def overpass(query: str) -> list:
    data = urllib.parse.urlencode({"data": query}).encode()
    for attempt in range(4):
        try:
            req = urllib.request.Request(OVERPASS, data=data, headers={"User-Agent": "gps-lzrs-toll-data"})
            with urllib.request.urlopen(req, timeout=960) as res:
                return json.load(res)["elements"]
        except Exception as e:  # noqa: BLE001 - retry on any network error
            print(f"  overpass retry {attempt + 1}: {e}", file=sys.stderr)
            time.sleep(20 * (attempt + 1))
    raise RuntimeError("Overpass unavailable")


def norm(s: str) -> str:
    s = unicodedata.normalize("NFKD", s or "").encode("ascii", "ignore").decode().lower()
    s = s.replace("’", "'").replace("st-", "saint ").replace("ste-", "sainte ")
    s = re.sub(r"\b(st|ste)\b\.?", lambda m: "saint" if m.group(1) == "st" else "sainte", s)
    s = re.sub(r"\b(gare de peage|peage|gare|barriere|de|du|des|la|le|les|d|l|sortie|echangeur)\b", " ", s)
    s = re.sub(r"\([^)]*\)", " ", s)
    s = re.sub(r"[^a-z0-9]+", " ", s)
    return " ".join(s.split())


def similarity(a: str, b: str) -> float:
    a, b = norm(a), norm(b)
    if not a or not b:
        return 0.0
    if a == b:
        return 1.0
    if a in b.split(" / ") or (len(a) > 4 and (a in b or b in a)):
        return 0.9
    return SequenceMatcher(None, a, b).ratio()


def center(e: dict) -> tuple:
    if "lat" in e:
        return e["lat"], e["lon"]
    c = e.get("center", {})
    return c.get("lat"), c.get("lon")


def labels(e: dict) -> list:
    t = e.get("tags", {})
    out = [t.get(k, "") for k in ("name", "exit_to", "destination", "name:fr")]
    return [x for part in out if part for x in re.split(r"[;/]", part)]


def fetch_all_junctions() -> dict:
    """All motorway junctions in France, grouped by motorway ref (one query)."""
    q = (
        '[out:json][timeout:900];area["ISO3166-1"="FR"][admin_level=2]->.fr;'
        "way[highway=motorway][ref](area.fr)->.m;.m out body;"
        "node(w.m)[highway=motorway_junction];out;"
    )
    elements = overpass(q)
    refs_of_node: dict = {}
    for e in elements:
        if e["type"] == "way":
            refs = [r.strip().replace(" ", "") for r in re.split(r"[;,]", e.get("tags", {}).get("ref", ""))]
            for n in e.get("nodes", []):
                refs_of_node.setdefault(n, set()).update(r for r in refs if r)
    by_motorway: dict = {}
    for e in elements:
        if e["type"] == "node":
            for ref in refs_of_node.get(e["id"], ()):
                by_motorway.setdefault(ref, []).append(e)
    return by_motorway


def fetch_candidates() -> list:
    q = (
        '[out:json][timeout:300];area["ISO3166-1"="FR"][admin_level=2]->.fr;'
        "(nwr[barrier=toll_booth](area.fr);node[highway=motorway_junction][name](area.fr););"
        "out center tags;"
    )
    return overpass(q)


def km(a: tuple, b: tuple) -> float:
    la1, lo1, la2, lo2 = map(math.radians, (a[0], a[1], b[0], b[1]))
    h = math.sin((la2 - la1) / 2) ** 2 + math.cos(la1) * math.cos(la2) * math.sin((lo2 - lo1) / 2) ** 2
    return 12742 * math.asin(math.sqrt(h))


def name_score(name: str, candidate: dict) -> float:
    return max((similarity(name, label) for label in labels(candidate)), default=0.0)


def pick_exit(st: dict, same_ref: list, prev):
    """Exit numbers repeat across the motorways of one network (A10 exit 11
    near Paris, A83 exit 11 at Niort): prefer a name match, then the
    candidate closest to the previous station in road order."""
    def score(c):
        s = name_score(st["name"], c) * 2
        lat, lon = center(c)
        if prev and lat is not None:
            s -= min(km(prev, (lat, lon)), 300) / 100
        return s
    return max(same_ref, key=score)


def best_by_name(name: str, candidates: list):
    best, score = None, 0.0
    for c in candidates:
        for label in labels(c):
            s = similarity(name, label)
            if s > score:
                best, score = c, s
    return (best, score) if score >= NAME_THRESHOLD else (None, score)


def main() -> None:
    print("Fetching toll booths and named junctions in France...")
    everything = fetch_candidates()
    print(f"  {len(everything)} candidates")
    print("Fetching motorway junctions in France...")
    junctions_by_motorway = fetch_all_junctions()
    print(f"  junctions on {len(junctions_by_motorway)} motorways")
    report = []
    for file in FILES:
        path = ASSETS / file
        data = json.loads(path.read_text())
        for net in data["networks"]:
            motorways = net.get("motorways") or []
            net_junctions = []
            for m in motorways:
                net_junctions += junctions_by_motorway.get(m.replace(" ", ""), [])
            prev = None
            for st in net["stations"]:
                st.pop("lat", None), st.pop("lon", None)
                st["match"] = "none"
                if st["kind"] in ("boundary", "junction"):
                    continue
                hit = None
                if st.get("exit"):
                    same_ref = [j for j in net_junctions if j.get("tags", {}).get("ref") == st["exit"]]
                    if same_ref:
                        hit, how = pick_exit(st, same_ref, prev), "exit_ref"
                if hit is None:
                    pool = net_junctions + everything if net_junctions else everything
                    hit, _ = best_by_name(st["name"], pool)
                    how = "name"
                if hit is not None:
                    lat, lon = center(hit)
                    if lat is not None:
                        st["lat"], st["lon"], st["match"] = round(lat, 6), round(lon, 6), how
                        # Flag suspicious jumps for manual review.
                        if prev and km(prev, (lat, lon)) > 60 and name_score(st["name"], hit) < 0.8:
                            st["match"] = how + "_check"
                        prev = (lat, lon)
            matched = sum(1 for s in net["stations"] if s["match"] != "none")
            to_check = [s["name"] for s in net["stations"] if s["match"].endswith("_check")]
            wanted = sum(1 for s in net["stations"] if s["kind"] not in ("boundary", "junction"))
            report.append(f"{file} {net['id']}: {matched}/{wanted} located")
            missing = [s["name"] for s in net["stations"] if s["match"] == "none" and s["kind"] not in ("boundary", "junction")]
            if missing:
                report.append("  missing: " + ", ".join(missing))
            if to_check:
                report.append("  to check (far from previous station, weak name match): " + ", ".join(to_check))
        path.write_text(json.dumps(data, ensure_ascii=False, separators=(",", ":")) + "\n")
    summary = "\n".join(report)
    print(summary)
    (ASSETS / "LOCATE_REPORT.txt").write_text(summary + "\n")


if __name__ == "__main__":
    main()
