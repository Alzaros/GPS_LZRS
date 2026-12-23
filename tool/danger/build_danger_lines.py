#!/usr/bin/env python3
"""Builds assets/danger_lines.json: every danger zone of France as a line
along its road, for the map without a trip.

Input: the official fixed camera list (data.gouv.fr, Licence Ouverte) and the
roads of Overture Maps (OpenStreetMap data, ODbL), read straight from their
public bucket.

French law forbids showing where a camera is. The output holds zones only:
each has the legal length (300 m, 2 km or 4 km) and the camera sits at a random
place inside. A zone that cannot reach most of that length is left out rather
than drawn short around its camera.

Usage: pip install pyarrow numpy
       python3 tool/danger/build_danger_lines.py cameras.csv 2026-12-16.0 /tmp/cache
"""
import csv, hashlib, json, math, os, random, struct, sys
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor

import numpy as np
import pyarrow as pa
import pyarrow.compute as pc
import pyarrow.fs as fs
import pyarrow.parquet as pq

OUT = os.path.join(os.path.dirname(__file__), '../../assets/danger_lines.json')
# Lower is a bigger road: a camera between a main road and a side street is
# on the main road.
RANK = {'motorway': 0, 'trunk': 0, 'primary': 1, 'secondary': 2, 'tertiary': 3,
        'unclassified': 4, 'residential': 5, 'living_street': 6}
M_PER_DEG = 111195.0
MIN_SHARE = 0.75  # of the legal length, below which a zone is left out


def read_cameras(path):
    text = open(path, 'rb').read()
    try:
        text = text.decode('utf-8')
    except UnicodeDecodeError:
        text = text.decode('latin-1')
    rows = list(csv.reader(text.splitlines(), delimiter=';'))
    head = [h.strip().lower() for h in rows[0]]
    col = lambda name: next(i for i, h in enumerate(head) if h.startswith(name))
    la, lo, vma, typ = col('lat'), col('lon'), col('vma'), col('type')
    out = []
    for r in rows[1:]:
        try:
            lat, lon = (float(r[i].replace(',', '.')) for i in (la, lo))
        except (ValueError, IndexError):
            continue
        if not (41 < lat < 51.5 and -5.5 < lon < 10):
            continue  # overseas
        try:
            limit = float(r[vma])
        except ValueError:
            limit = None
        # Red-light cameras have no limit in the list and stand in town.
        if limit is None:
            length = 300 if r[typ].strip() == 'ETFR' else 2000
        else:
            length = 4000 if limit >= 110 else 300 if limit <= 50 else 2000
        decimals = min(len(r[i].strip().replace(',', '.').partition('.')[2]) for i in (la, lo))
        out.append((lat, lon, length, min(200.0, 50 + 0.5 * 10 ** -decimals * 111000)))
    return out


def fetch_roads(cameras, release, cache):
    """Road segments close to a camera, as (class, is_link, oneway, wkb)."""
    path = os.path.join(cache, 'roads.parquet')
    if os.path.exists(path):
        return pq.read_table(path)
    s3 = fs.S3FileSystem(anonymous=True, region='us-west-2',
                         proxy_options=os.environ.get('HTTPS_PROXY') or None)
    base = f'overturemaps-us-west-2/release/{release}/theme=transportation/type=segment'
    lat = np.array([c[0] for c in cameras])
    lon = np.array([c[1] for c in cameras])
    reach = np.array([c[2] for c in cameras]) + 300.0
    dy = reach / M_PER_DEG
    dx = dy / np.cos(np.radians(lat))

    def near(xmin, ymin, xmax, ymax):
        return (lon + dx >= xmin) & (lon - dx <= xmax) & (lat + dy >= ymin) & (lat - dy <= ymax)

    def groups(f):
        md = pq.ParquetFile(f, filesystem=s3).metadata
        idx = {md.schema.column(i).path: i for i in range(md.num_columns)}
        out = []
        for g in range(md.num_row_groups):
            st = lambda n: md.row_group(g).column(idx['bbox.' + n]).statistics
            if near(st('xmin').min, st('ymin').min, st('xmax').max, st('ymax').max).any():
                out.append((f, g))
        return out

    def read(job):
        f, g = job
        t = pq.ParquetFile(f, filesystem=s3).read_row_group(
            g, columns=['class', 'subclass', 'bbox', 'geometry'])
        t = t.filter(pc.is_in(t['class'], pa.array(list(RANK))))
        box = t['bbox'].combine_chunks()
        b = [box.field(n).to_numpy(zero_copy_only=False) for n in ('xmin', 'ymin', 'xmax', 'ymax')]
        keep = np.zeros(len(t), bool)
        if len(t):
            for k in np.nonzero(near(b[0].min(), b[1].min(), b[2].max(), b[3].max()))[0]:
                keep |= ((b[2] >= lon[k] - dx[k]) & (b[0] <= lon[k] + dx[k]) &
                         (b[3] >= lat[k] - dy[k]) & (b[1] <= lat[k] + dy[k]))
        return t.filter(pa.array(keep)).select(['class', 'subclass', 'geometry'])

    files = [f.path for f in s3.get_file_info(fs.FileSelector(base))]
    with ThreadPoolExecutor(16) as ex:
        jobs = [j for o in ex.map(groups, files) for j in o]
        print(len(jobs), 'blocks to read', flush=True)
        parts = []
        for i, t in enumerate(ex.map(read, jobs)):
            parts.append(t)
            if i % 100 == 0:
                print(i, flush=True)
    table = pa.concat_tables(parts)
    os.makedirs(cache, exist_ok=True)
    pq.write_table(table, path)
    return table


def wkb_line(b):
    end = '<' if b[0] == 1 else '>'
    if struct.unpack_from(end + 'I', b, 1)[0] != 2:
        return None
    n = struct.unpack_from(end + 'I', b, 5)[0]
    return np.frombuffer(b, end + 'f8', 2 * n, 9).reshape(n, 2)


class Roads:
    CELL = 0.005

    def __init__(self, table):
        self.pos, ids = [], {}
        self.next = defaultdict(list)  # node -> [(node, rank, link, road)]
        self.grid = defaultdict(list)
        lines = zip(table['class'].to_pylist(), table['subclass'].to_pylist(), table['geometry'].to_pylist())
        for road, (cls, sub, wkb) in enumerate(lines):
            pts = wkb_line(wkb)
            if pts is None:
                continue
            link = sub == 'link'
            prev = None
            for x, y in pts.tolist():
                key = (round(x * 1e6), round(y * 1e6))
                n = ids.get(key)
                if n is None:
                    n = ids[key] = len(self.pos)
                    self.pos.append((x, y))
                if prev is not None and prev != n:
                    self.next[prev].append((n, RANK[cls], link, road))
                    self.next[n].append((prev, RANK[cls], link, road))
                    self._index(prev, n, RANK[cls], link, road)
                prev = n

    def _index(self, a, b, rank, link, road):
        (ax, ay), (bx, by) = self.pos[a], self.pos[b]
        c = self.CELL
        for i in range(int(min(ax, bx) // c), int(max(ax, bx) // c) + 1):
            for j in range(int(min(ay, by) // c), int(max(ay, by) // c) + 1):
                self.grid[i, j].append((a, b, rank, link, road))

    def meters(self, a, b):
        (ax, ay), (bx, by) = a, b
        k = math.cos(math.radians((ay + by) / 2))
        return math.hypot((bx - ax) * k, by - ay) * M_PER_DEG

    def snap(self, lat, lon, tolerance):
        """Edge the camera is on and the point on it."""
        k = math.cos(math.radians(lat))
        i, j = int(lon // self.CELL), int(lat // self.CELL)
        best = None
        for di in (-1, 0, 1):
            for dj in (-1, 0, 1):
                for a, b, rank, link, road in self.grid.get((i + di, j + dj), ()):
                    (ax, ay), (bx, by) = self.pos[a], self.pos[b]
                    ux, uy = (bx - ax) * k, by - ay
                    px, py = (lon - ax) * k, lat - ay
                    t = max(0.0, min(1.0, (px * ux + py * uy) / (ux * ux + uy * uy or 1e-18)))
                    d = math.hypot(px - t * ux, py - t * uy) * M_PER_DEG
                    if d > tolerance:
                        continue
                    score = d + 12 * rank + (15 if link else 0)
                    if best is None or score < best[0]:
                        best = (score, a, b, rank, link, road, (ax + t * (bx - ax), ay + t * (by - ay)))
        return best

    def walk(self, start, a, b, rank, link, road, length):
        """Points from [start] through node b, along the same road, up to
        [length] meters. Returns (points, meters)."""
        pts, done, seen = [start], 0.0, {a}
        prev, at = start, b
        while True:
            step = self.meters(prev, self.pos[at])
            if done + step >= length:
                t = (length - done) / step if step else 0
                q = self.pos[at]
                pts.append((prev[0] + t * (q[0] - prev[0]), prev[1] + t * (q[1] - prev[1])))
                return pts, length
            done += step
            here = self.pos[at]
            pts.append(here)
            seen.add(at)
            k = math.cos(math.radians(here[1]))
            h = math.atan2((here[0] - prev[0]) * k, here[1] - prev[1]) if step else 0
            best = None
            for n, r, l, w in self.next[at]:
                if n in seen:
                    continue
                q = self.pos[n]
                turn = abs((math.atan2((q[0] - here[0]) * k, q[1] - here[1]) - h + math.pi) % (2 * math.pi) - math.pi)
                if turn > math.radians(70):
                    continue
                cost = turn + 0.5 * abs(r - rank) + (0.7 if l != link else 0) - (0.4 if w == road else 0)
                if best is None or cost < best[0]:
                    best = (cost, n, r, l, w)
            if best is None:
                return pts, done
            prev, at = here, best[1]
            road = best[4]


def simplify(pts, tolerance):
    """Douglas-Peucker, tolerance in meters."""
    k = math.cos(math.radians(pts[0][1]))
    xy = [(x * k * M_PER_DEG, y * M_PER_DEG) for x, y in pts]
    keep, stack = {0, len(pts) - 1}, [(0, len(pts) - 1)]
    while stack:
        a, b = stack.pop()
        (ax, ay), (bx, by) = xy[a], xy[b]
        ux, uy = bx - ax, by - ay
        n2 = ux * ux + uy * uy or 1e-9
        worst, at = tolerance, None
        for i in range(a + 1, b):
            px, py = xy[i][0] - ax, xy[i][1] - ay
            t = max(0.0, min(1.0, (px * ux + py * uy) / n2))
            d = math.hypot(px - t * ux, py - t * uy)
            if d > worst:
                worst, at = d, i
        if at is not None:
            keep.add(at)
            stack += [(a, at), (at, b)]
    return [pts[i] for i in sorted(keep)]


def zone(roads, camera, secret):
    lat, lon, length, tolerance = camera
    s = roads.snap(lat, lon, tolerance)
    if s is None:
        return None, 'no road'
    _, a, b, rank, link, road, start = s
    rng = random.Random(hashlib.sha256(secret + repr((lat, lon)).encode()).digest())
    before = rng.random() * length
    ahead, got_ahead = roads.walk(start, a, b, rank, link, road, length)
    back, got_back = roads.walk(start, b, a, rank, link, road, length)
    if got_ahead + got_back < MIN_SHARE * length:
        return None, 'too short'
    # Where the road ends early, the zone slides instead of being cut there.
    before = min(got_back, max(before, length - got_ahead))
    after = min(got_ahead, length - before)

    def cut(pts, meters):
        out, done = [pts[0]], 0.0
        for p, q in zip(pts, pts[1:]):
            step = roads.meters(p, q)
            if done + step >= meters:
                t = (meters - done) / step if step else 0
                out.append((p[0] + t * (q[0] - p[0]), p[1] + t * (q[1] - p[1])))
                break
            out.append(q)
            done += step
        return out

    # The point on the road next to the camera is not kept.
    line = cut(back, before)[:0:-1] + cut(ahead, after)[1:]
    return (simplify(line, 4), length) if len(line) >= 2 else (None, 'too short')


def main():
    cameras = read_cameras(sys.argv[1])
    release, cache = sys.argv[2], sys.argv[3]
    print(len(cameras), 'cameras in mainland France and Corsica')
    roads = Roads(fetch_roads(cameras, release, cache))
    secret = os.urandom(16)  # thrown away: places cannot be worked out again
    lines, left_out = [], defaultdict(int)
    for c in cameras:
        line, info = zone(roads, c, secret)
        if line is None:
            left_out[info] += 1
        else:
            lines.append([v for x, y in line for v in (round(x * 1e5), round(y * 1e5))])
    lines.sort()
    # Differences between points, in 1e-5 degree (about 1 m): 4 times smaller.
    packed = [l[:2] + [l[i] - l[i - 2] for i in range(2, len(l))] for l in lines]
    with open(OUT, 'w') as f:
        json.dump({'source': f'data.gouv.fr camera list, Overture Maps {release} (OpenStreetMap, ODbL)',
                   'lines': packed}, f, separators=(',', ':'), ensure_ascii=False)
    print(len(lines), 'zones,', dict(left_out), 'left out,', os.path.getsize(OUT) // 1024, 'KB')


if __name__ == '__main__':
    main()
