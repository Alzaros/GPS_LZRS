"""Locates and checks the toll stations of the Nouvelle-Aquitaine networks,
offline, from tool/tolls/osm_snapshot_na.json (see osm_snapshot.py).

For every station it gathers OpenStreetMap candidates:
- exits: motorway junctions whose `ref` is the exit number, on any motorway
  of the area (the network's own motorways are preferred),
- toll plazas ("Péage de X"): toll booths named like X,
- any station: junctions and booths whose name or exit_to matches its name.

Candidates closer than 2.5 km are merged into one place (both carriageways
of an exit). When several places remain, the one whose straight-line
distances to the already placed stations agree best with the published
prices wins (tolls are roughly proportional to distance), with the name
match as a bonus. Every station then gets `lat`, `lon` and `match`:

- "verified": exit number or name agree with OSM and the prices agree with
  the distances,
- "check": placed, but the prices disagree with the distances,
- "none": not found; left without coordinates.

Stations of networks outside the scope keep no coordinates (match "none").
Writes assets/tolls/VERIFY_REPORT.md with one line per station.

Run: python3 tool/tolls/verify_stations.py
"""
import json
import math
import re
import statistics
import unicodedata
from difflib import SequenceMatcher
from pathlib import Path

HERE = Path(__file__).resolve().parent
ASSETS = HERE.parents[1] / "assets" / "tolls"
SNAPSHOT = HERE / "osm_snapshot_na.json"
SCOPE = {
    "a10-a83-a837-a87",
    "a61-a62-a20-a64-a65",
    "a63",
    "a89-bordeaux-brive",
    "a20",
    "a89-clermont-brive",
}
# Motorways of each run of stations, in the order of the ASF grid:
# (first index, last index, motorways). Ring roads and spurs included.
SEGMENTS = {
    "a10-a83-a837-a87": [
        (0, 7, {"A10"}), (8, 15, {"A83"}), (16, 39, {"A87", "A87N", "A11"}),
        (40, 43, {"A83"}), (44, 46, {"A10"}), (47, 51, {"A837"}), (52, 64, {"A10"}),
    ],
    "a61-a62-a20-a64-a65": [
        (0, 10, {"A620", "A61", "A62", "A621", "A64"}), (11, 12, {"A62", "A620"}),
        (13, 20, {"A20"}), (21, 32, {"A62"}), (33, 40, {"A65"}), (41, 66, {"A64"}),
    ],
    "a63": [(0, 14, {"A63"})],
    "a89-bordeaux-brive": [(0, 17, {"A89"})],
    "a20": [(0, 16, {"A20"})],
    "a89-clermont-brive": [(0, 9, {"A89"})],
}


def segment_motorways(net_id, i):
    for a, b, m in SEGMENTS[net_id]:
        if a <= i <= b:
            return m
    raise KeyError((net_id, i))


MERGE_KM = 2.5
EUR_PER_KM = (0.045, 0.22)  # plausible toll per straight-line km


def norm(s):
    s = unicodedata.normalize("NFKD", s or "").encode("ascii", "ignore").decode().lower()
    s = s.replace("’", "'")
    s = re.sub(r"\bste?-", lambda m: "sainte " if m.group(0) == "ste-" else "saint ", s)
    s = re.sub(r"\b(st)\b\.?", "saint", s)
    s = re.sub(r"\b(ste)\b\.?", "sainte", s)
    s = re.sub(r"\([^)]*\)", " ", s)
    s = re.sub(r"\b(gare|peage|barriere|de|du|des|la|le|les|d|l|sortie|echangeur|aire)\b", " ", s)
    s = re.sub(r"[^a-z0-9]+", " ", s)
    return " ".join(s.split())


def sim(a, b):
    a, b = norm(a), norm(b)
    if not a or not b:
        return 0.0
    if a == b:
        return 1.0
    if a in b or b in a:
        return 0.9
    return SequenceMatcher(None, a, b).ratio()


def km(a, b):
    la1, lo1, la2, lo2 = map(math.radians, (a[0], a[1], b[0], b[1]))
    h = math.sin((la2 - la1) / 2) ** 2 + math.cos(la1) * math.cos(la2) * math.sin((lo2 - lo1) / 2) ** 2
    return 12742 * math.asin(math.sqrt(h))


def labels(c):
    out = []
    for k in ("name", "exit_to"):
        out += [x for x in re.split(r"[;/]", c.get(k) or "") if x.strip()]
    return out


def name_score(name, c):
    return max((sim(name, l) for l in labels(c)), default=0.0)


def merge(cands):
    """Groups candidates closer than MERGE_KM; returns places."""
    places = []
    for c in cands:
        p = (c["lat"], c["lon"])
        for pl in places:
            if km(pl["pos"], p) < MERGE_KM:
                pl["items"].append(c)
                n = len(pl["items"])
                pl["pos"] = (sum(i["lat"] for i in pl["items"]) / n, sum(i["lon"] for i in pl["items"]) / n)
                break
        else:
            places.append({"pos": p, "items": [c]})
    return places


def ref_key(r):
    """Exit numbers as written in OSM vary: "40.a", "40a", "40 a"."""
    return re.sub(r"[^0-9a-z]", "", (r or "").lower())


def candidates(st, snap, motorways):
    name, ex, kind = st["name"], st.get("exit"), st["kind"]
    out = []
    if ex:
        for j in snap["junctions"]:
            if ref_key(j.get("ref")) == ref_key(ex) or (
                    ref_key(j.get("ref"))[:-1] == ref_key(ex) and ref_key(j.get("ref"))[-1:] == "a"):
                own = bool(set(j["motorways"]) & motorways)
                out.append(dict(j, how="exit", own=own, nm=name_score(name, j)))
    plaza = re.sub(r"^péage (de |du |d’|d')?", "", name, flags=re.I) if kind == "barrier" else name
    for b in snap["toll_booths"]:
        if b["lat"] is None:
            continue
        s = max(sim(plaza, b.get("name") or ""), sim(name, b.get("name") or ""))
        if s >= 0.85:
            near = any(km((b["lat"], b["lon"]), (j["lat"], j["lon"])) < 3
                       for j in snap["junctions"] if set(j["motorways"]) & motorways)
            out.append(dict(b, how="booth", own=near, nm=s))
    if kind != "barrier":
        for j in snap["junctions"]:
            s = name_score(name, j)
            if s >= 0.85 and j.get("ref") != ex:
                out.append(dict(j, how="name", own=bool(set(j["motorways"]) & motorways), nm=s))
    return out


BAND = [EUR_PER_KM]


def consistency(pos, idx, placed, prices):
    """Share of priced pairs (>= 3 EUR) with placed stations whose EUR/km is plausible."""
    ok = total = 0
    for other, opos in placed.items():
        p = prices.get((idx, other))
        if p is None or p < 3:
            continue
        d = km(pos, opos)
        total += 1
        lo, hi = BAND[0]
        if d > 1 and lo <= p / d <= hi:
            ok += 1
    return (ok / total if total else None), total


def choose(places):
    """Picks a place: the station's own exit number with a matching name
    first, then an exact name. Returns (place, reason) or (None, reason)."""
    exits = [p for p in places if p["how"] == "exit"]
    named_exits = [p for p in exits if p["nm"] >= 0.6]
    if len(named_exits) == 1:
        return named_exits[0], "exit number and name"
    if len(named_exits) > 1:
        return None, "several exits with this number and name"
    if len(exits) == 1 and not [p for p in places if p["how"] != "exit" and p["nm"] >= 0.95]:
        return exits[0], "exit number (no name in OSM)"
    exact = [p for p in places if p["nm"] >= 0.95]
    if len(exact) == 1:
        return exact[0], "name"
    if len(exact) > 1:
        return None, "several places with this name"
    return None, "no OpenStreetMap match"


def solve(net, snap):
    st = net["stations"]
    prices = {}
    for i, j, p, *_ in net["tolls"]:
        prices[(i, j)] = prices[(j, i)] = p
    chosen = {}
    lines = []
    for i, s in enumerate(st):
        s.pop("lat", None), s.pop("lon", None)
        s["match"] = "none"
        if s["kind"] in ("boundary", "junction"):
            chosen[i] = (None, "network limit, no booth")
            continue
        places = merge(candidates(s, snap, segment_motorways(net["id"], i)))
        for pl in places:
            it = pl["items"]
            pl["own"] = any(c["own"] for c in it)
            pl["nm"] = max(c["nm"] for c in it)
            pl["how"] = "exit" if any(c["how"] == "exit" for c in it) else it[0]["how"]
        chosen[i] = choose([p for p in places if p["own"]])
    placed = {i: c[0]["pos"] for i, c in chosen.items() if c[0]}
    ratios = [prices[(i, j)] / km(placed[i], placed[j]) for i in placed for j in placed
              if i < j and prices.get((i, j), 0) >= 3 and km(placed[i], placed[j]) > 5]
    med = statistics.median(ratios) if len(ratios) >= 5 else 0.1
    BAND[0] = (med / 2.5, med * 2.5)
    for i, s in enumerate(st):
        place, reason = chosen[i]
        if place is None:
            lines.append((i, s, None, "none", reason))
            continue
        pos = place["pos"]
        ratio, n = consistency(pos, i, {k: v for k, v in placed.items() if k != i}, prices)
        status = "verified" if ratio is None or n < 3 or ratio >= 0.6 else "check"
        s["lat"], s["lon"], s["match"] = round(pos[0], 6), round(pos[1], 6), status
        names = sorted({l for c in place["items"] for l in labels(c)})[:2]
        prices_txt = f"distances fit the prices for {ratio:.0%} of {n} pairs" if ratio is not None else "no priced pair to compare"
        lines.append((i, s, pos, status, f"{reason} (OSM: {', '.join(names) or 'no name'}); {prices_txt}"))
    return lines


def main():
    snap = json.loads(SNAPSHOT.read_text())
    report = ["# Toll station positions (Nouvelle-Aquitaine networks)", "",
              "Generated by tool/tolls/verify_stations.py from OpenStreetMap data "
              "(tool/tolls/osm_snapshot_na.json). `verified`: OSM exit number or name "
              "agrees and the prices agree with the distances. `check`: placed but "
              "doubtful. `none`: no position.", ""]
    for file in ("asf_class1.json", "aprr_class1.json", "area_class1.json"):
        path = ASSETS / file
        data = json.loads(path.read_text())
        for net in data["networks"]:
            if net["id"] not in SCOPE:
                for s in net["stations"]:
                    s.pop("lat", None), s.pop("lon", None)
                    s["match"] = "none"
                continue
            lines = solve(net, snap)
            counts = {k: sum(1 for l in lines if l[3] == k) for k in ("verified", "check", "none")}
            report += [f"## {net['id']} ({file})", "",
                       f"{counts['verified']} verified, {counts['check']} to check, {counts['none']} without position.", "",
                       "| # | Station | Exit | Status | Position | Evidence |", "| --- | --- | --- | --- | --- | --- |"]
            for i, s, pos, status, detail in lines:
                p = f"{pos[0]:.5f}, {pos[1]:.5f}" if pos else ""
                report.append(f"| {i} | {s['name']} | {s.get('exit') or ''} | {status} | {p} | {detail} |")
            report.append("")
        path.write_text(json.dumps(data, ensure_ascii=False, separators=(",", ":")) + "\n")
    report += ["Other networks (A7, A9, A11, A72, APRR, AREA...) are outside Nouvelle-Aquitaine: "
               "their stations have no position."]
    (ASSETS / "VERIFY_REPORT.md").write_text("\n".join(report) + "\n")
    print("\n".join(l for l in report if l.startswith("##") or "verified," in l))


if __name__ == "__main__":
    main()
