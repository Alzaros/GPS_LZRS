#!/usr/bin/env python3
"""Builds assets/nature_grid.bin.gz: woods, water and buildings around roads.

Chill uses it to tell a road through a forest or along a river from one
across open fields (lib/services/scenic.dart). Source: ESA WorldCover 2021,
10 m land cover (CC BY 4.0), read straight from its public bucket.

Usage: python -I tool/scenic/build_nature_grid.py OUT.bin.gz
Needs: pip install rasterio numpy

Format, once unzipped: a JSON header line, then one byte per cell, rows from
south to north, cells from west to east:
  bits 0-2  share of trees, 0 (none) to 7 (all)
  bits 3-4  water: 0 none, 1 at least 1 %, 2 at least 5 %, 3 at least 20 %
  bits 5-7  share of buildings and streets, 0 to 6, or 7 inside a town or its
            suburbs (TOWN_SHARE of the ground built within TOWN_RADIUS)
"""
import gzip
import json
import sys
from concurrent.futures import ThreadPoolExecutor

import numpy as np
import rasterio
from rasterio.windows import Window

# Nouvelle-Aquitaine with a margin, in whole tenths of a degree.
SOUTH, NORTH, WEST, EAST = 42.7, 47.3, -1.9, 2.7
PER_DEGREE = 12000  # source pixels per degree
CELL_LAT, CELL_LON = 24, 30  # source pixels per cell: 0.002 x 0.0025 degree
URL = ("https://esa-worldcover.s3.eu-central-1.amazonaws.com/v200/2021/map/"
       "ESA_WorldCover_10m_2021_v200_{}_Map.tif")
TREES, BUILT, WATER = 10, 50, 80
# Cenon 0.58, Yvrac (suburb) 0.17, Matha 0.12, Saint-Savinien (village) 0.06.
TOWN_RADIUS, TOWN_SHARE = 1500, 0.17


def share(mask: np.ndarray) -> np.ndarray:
    h, w = mask.shape
    return mask.reshape(h // CELL_LAT, CELL_LAT, w // CELL_LON, CELL_LON).mean(axis=(1, 3))


def encode(cover: np.ndarray) -> tuple[np.ndarray, np.ndarray]:
    trees = np.rint(share(cover == TREES) * 7).astype(np.uint8)
    built = share(cover == BUILT)
    water = np.digitize(share(cover == WATER), [0.01, 0.05, 0.20]).astype(np.uint8)
    return trees | (water << 3), built.astype(np.float32)


def around(values: np.ndarray, rows: int, cols: int) -> np.ndarray:
    """Mean over the box of [rows] and [cols] cells on each side."""
    s = np.pad(values.astype(np.float64), ((rows + 1, rows), (cols + 1, cols))).cumsum(0).cumsum(1)
    h, w = 2 * rows + 1, 2 * cols + 1
    return (s[h:, w:] - s[:-h, w:] - s[h:, :-w] + s[:-h, :-w]) / (h * w)


def read_strip(job: tuple[int, int, int]) -> tuple[int, int, tuple[np.ndarray, np.ndarray]]:
    """One strip (0.1 degree high) of one 3-degree source tile, north up."""
    lat10, lon0, lon1 = job  # tenths of a degree
    tile_lat, tile_lon = lat10 // 30 * 3, lon0 // 30 * 3
    name = f"{'N' if tile_lat >= 0 else 'S'}{abs(tile_lat):02d}{'E' if tile_lon >= 0 else 'W'}{abs(tile_lon):03d}"
    step = PER_DEGREE // 10
    with rasterio.open(URL.format(name)) as src:
        top = (tile_lat + 3) * 10 - (lat10 + 1)
        window = Window((lon0 - tile_lon * 10) * step, top * step, (lon1 - lon0) * step, step)
        return lat10, lon0, encode(src.read(1, window=window))


def main(out: str) -> None:
    s, n, w, e = (round(v * 10) for v in (SOUTH, NORTH, WEST, EAST))
    cells_lat, cells_lon = PER_DEGREE // 10 // CELL_LAT, PER_DEGREE // 10 // CELL_LON
    grid = np.zeros(((n - s) * cells_lat, (e - w) * cells_lon), np.uint8)
    built = np.zeros(grid.shape, np.float32)
    # Longitude ranges that stay inside one source tile.
    cuts = [w] + [c for c in range(-180 * 10, 180 * 10, 30) if w < c < e] + [e]
    jobs = [(lat, a, b) for lat in range(s, n) for a, b in zip(cuts, cuts[1:])]
    with ThreadPoolExecutor(12) as pool:
        for lat, lon, cells in pool.map(read_strip, jobs):
            row, col = (lat - s) * cells_lat, (lon - w) * cells_lon
            nature, houses = cells
            where = np.s_[row:row + houses.shape[0], col:col + houses.shape[1]]
            grid[where], built[where] = nature[::-1], houses[::-1]
    # A cell is about 222 m high and 195 m wide here.
    town = around(built, round(TOWN_RADIUS / 222), round(TOWN_RADIUS / 195)) >= TOWN_SHARE
    grid |= np.where(town, 7, np.rint(built * 6)).astype(np.uint8) << 5
    header = {
        "south": SOUTH, "west": WEST, "rows": grid.shape[0], "cols": grid.shape[1],
        "cellLat": CELL_LAT / PER_DEGREE, "cellLon": CELL_LON / PER_DEGREE,
        "source": "ESA WorldCover 2021 v200, CC BY 4.0",
    }
    data = json.dumps(header).encode() + b"\n" + grid.tobytes()
    with open(out, "wb") as f:
        f.write(gzip.compress(data, 9, mtime=0))
    print(f"{grid.shape[0]} x {grid.shape[1]} cells")


if __name__ == "__main__":
    main(sys.argv[1])
