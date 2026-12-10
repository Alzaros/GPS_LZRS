#!/usr/bin/env python3
"""Downloads the Bordeaux streets and water used by the web preview's map.

The preview runs on a host that cannot load map tiles, so it ships its own
small street map: OpenStreetMap roads (motorway to residential) and water
areas in a box around Bordeaux, simplified to a compact JSON file,
web/preview/roads.json. Run by the "Preview map data" workflow (data only),
because Overpass is not reachable from the development sandbox.

Format: {"bbox": [w, s, e, n], "roads": [[class, oneway, name, [lon, lat, lon, lat, ...]], ...],
         "water": [[lon, lat, lon, lat, ...], ...]}
OpenStreetMap data (c) OpenStreetMap contributors, ODbL.
"""
import json
import sys
import time
import urllib.parse
import urllib.request

BBOX = (44.78, -0.72, 44.93, -0.47)  # south, west, north, east
CLASSES = {
    'motorway': 0, 'motorway_link': 0, 'trunk': 1, 'trunk_link': 1,
    'primary': 2, 'primary_link': 2, 'secondary': 3, 'secondary_link': 3,
    'tertiary': 4, 'tertiary_link': 4, 'unclassified': 5, 'residential': 5,
    'living_street': 5,
}
MIRRORS = [
    'https://overpass-api.de/api/interpreter',
    'https://overpass.kumi.systems/api/interpreter',
    'https://maps.mail.ru/osm/tools/overpass/api/interpreter',
]


def query(q):
    data = urllib.parse.urlencode({'data': q}).encode()
    last = None
    for attempt in range(6):
        url = MIRRORS[attempt % len(MIRRORS)]
        try:
            req = urllib.request.Request(url, data=data, headers={'User-Agent': 'gps-lzrs-preview/1.0'})
            with urllib.request.urlopen(req, timeout=300) as r:
                return json.load(r)
        except Exception as e:  # noqa: BLE001
            last = e
            print(f'{url}: {e}', file=sys.stderr)
            time.sleep(20)
    raise SystemExit(f'Overpass failed: {last}')


def flat(geom):
    out = []
    for p in geom:
        out += [round(p['lon'], 5), round(p['lat'], 5)]
    return out


def main():
    s, w, n, e = BBOX
    box = f'({s},{w},{n},{e})'
    hw = '|'.join(CLASSES)
    roads = query(f'[out:json][timeout:280];way["highway"~"^({hw})$"]{box};out tags geom;')
    water = query(f'[out:json][timeout:280];(way["natural"="water"]{box};way["waterway"="riverbank"]{box};'
                  f'relation["natural"="water"]{box};);out geom;')
    out_roads = []
    for el in roads['elements']:
        t = el.get('tags', {})
        if 'geometry' not in el:
            continue
        oneway = 1 if t.get('oneway') in ('yes', '1') or t.get('junction') == 'roundabout' else 0
        out_roads.append([CLASSES[t['highway']], oneway, t.get('name', ''), flat(el['geometry'])])
    out_water = []
    for el in water['elements']:
        if el['type'] == 'way' and 'geometry' in el:
            out_water.append(flat(el['geometry']))
        elif el['type'] == 'relation':
            for m in el.get('members', []):
                if m.get('role') == 'outer' and 'geometry' in m:
                    out_water.append(flat(m['geometry']))
    with open('web/preview/roads.json', 'w') as f:
        json.dump({'bbox': [w, s, e, n], 'roads': out_roads, 'water': out_water}, f, separators=(',', ':'))
    print(f'{len(out_roads)} roads, {len(out_water)} water areas')


if __name__ == '__main__':
    main()
