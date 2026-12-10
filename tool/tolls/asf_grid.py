"""Reads the triangular class-1 toll matrices of the ASF (VINCI Autoroutes)
tariff PDF.

Each block of the PDF is a lower-triangular grid: station names are printed
at 45 degrees along the diagonal, and the cell at (row i, column j) is the
price between station i and station j (j < i), the same in both directions.
A "." cell means there is no tariff for that pair (for example two halves of
a half-interchange).

Two ways to find the cells are supported, because the PDF pages are not all
drawn the same way:

- "uniform": square cells of constant pitch, found from the vertical lines.
- "lines": rows and columns taken from the drawn grid lines (pages whose
  cells are not square).

Station names are read from the rotated text next to the diagonal.
"""
import bisect
import collections
import math
import re
import statistics


def _flat(c):
    return abs(c['matrix'][1]) < 1e-6 and abs(c['matrix'][2]) < 1e-6


def _inside(o, b):
    return b[0] <= o['x0'] and o['x1'] <= b[2] and b[1] <= o['top'] and o['bottom'] <= b[3]


def _dedupe(values, tol=0.6):
    out = []
    for v in sorted(values):
        if not out or v - out[-1] > tol:
            out.append(v)
    return out


def _numeric_chars(pg, bbox):
    return [c for c in pg.chars
            if _flat(c) and _inside(c, bbox) and re.fullmatch(r'[\d,.]', c['text'])]


def _uniform_grid(pg, bbox):
    lines = [l for l in pg.lines if _inside(l, bbox)]
    vx = sorted(set(round(l['x0'], 2) for l in lines if abs(l['x0'] - l['x1']) < 0.1))
    diffs = [b - a for a, b in zip(vx, vx[1:])]
    mode = collections.Counter(round(d, 1) for d in diffs).most_common(1)[0][0]
    pitch = statistics.mean(d for d in diffs if abs(d - mode) < 0.15)
    x0 = vx[0]
    col0 = sorted([c for c in _numeric_chars(pg, bbox) if x0 < (c['x0'] + c['x1']) / 2 < x0 + pitch],
                  key=lambda c: c['top'])
    hy = sorted(set(round(l['top'], 2) for l in lines if abs(l['top'] - l['bottom']) < 0.1))
    first = (col0[0]['top'] + col0[0]['bottom']) / 2
    y0 = max(y for y in hy if y < first)
    last = (col0[-1]['top'] + col0[-1]['bottom']) / 2
    n = int((last - y0) // pitch) + 2
    rows = [y0 + i * pitch for i in range(n)]
    cols = [x0 + i * pitch for i in range(n)]
    return rows, cols, n


def _lines_grid(pg, bbox):
    lines = [l for l in pg.lines if _inside(l, bbox)]
    vlines = [l for l in lines if abs(l['x0'] - l['x1']) < 0.1]
    hlines = [l for l in lines if abs(l['top'] - l['bottom']) < 0.1]
    x0 = min(l['x0'] for l in vlines)
    col0 = sorted([c for c in _numeric_chars(pg, bbox) if x0 < (c['x0'] + c['x1']) / 2 < x0 + 6],
                  key=lambda c: c['top'])
    first = (col0[0]['top'] + col0[0]['bottom']) / 2
    last = (col0[-1]['top'] + col0[-1]['bottom']) / 2
    rows = _dedupe(l['top'] for l in hlines if l['x0'] <= x0 + 1 and l['x1'] > x0 + 3)
    y0 = max(y for y in rows if y < first)
    rows = [y for y in rows if y >= y0]
    nrows = bisect.bisect_left(rows, last)
    rows = rows[:nrows + 1]
    n = nrows + 1
    ymid = (rows[-2] + rows[-1]) / 2
    cols = _dedupe(l['x0'] for l in vlines if l['top'] <= ymid <= l['bottom'])
    cols = [x for x in cols if x >= x0 - 0.1][:n]
    while len(cols) < n:
        cols.append(cols[-1] + (cols[-1] - cols[-2]))
    return rows, cols, n


def _labels(pg, bbox, rows, cols, n):
    """Groups the rotated label characters by the diagonal step they sit on."""
    pitch_r = rows[1] - rows[0]
    anchors = [(cols[i] + 3, rows[i - 1] if i else rows[0] - pitch_r) for i in range(n)]
    groups = collections.defaultdict(list)
    for c in pg.chars:
        if (_flat(c) or not _inside(c, bbox) or 'Futura' not in c['fontname']
                or 'Heavy' in c['fontname']):
            continue
        a = math.atan2(c['matrix'][1], c['matrix'][0])
        s, k = math.sin(a), math.cos(a)
        u = c['x0'] * s + c['top'] * k
        us = [ax * s + ay * k for ax, ay in anchors]
        i = min(range(n), key=lambda j: abs(us[j] - u))
        step = abs(us[1] - us[0])
        if abs(us[i] - u) < 0.45 * step and c['x0'] > anchors[i][0] - 8:
            groups[i].append(c)
    stations = []
    for i in range(n):
        run = []
        for c in sorted(groups.get(i, []), key=lambda c: c['x0']):
            if run and c['text'] == run[-1]['text'] and abs(c['x0'] - run[-1]['x0']) < 0.5:
                continue  # fake-bold duplicate glyph
            if run and c['x0'] - run[-1]['x1'] > 4:
                break  # end of the label; what follows is a motorway badge
            run.append(c)
        exit_no = ''.join(c['text'] for c in run if 'Condensed' in c['fontname']).strip()
        name = ''.join(c['text'] for c in run if 'Condensed' not in c['fontname']).strip()
        stations.append({'exit': exit_no or None, 'name': name})
    return stations


def parse_block(pg, bbox, grid='uniform'):
    rows, cols, n = (_uniform_grid if grid == 'uniform' else _lines_grid)(pg, bbox)
    stations = _labels(pg, bbox, rows, cols, n)
    cells = collections.defaultdict(list)
    for c in pg.chars:
        if not _flat(c) or not _inside(c, bbox):
            continue
        cx = (c['x0'] + c['x1']) / 2
        cy = (c['top'] + c['bottom']) / 2
        if not (rows[0] < cy < rows[-1] and cols[0] < cx):
            continue
        r = bisect.bisect_right(rows, cy) - 1
        col = bisect.bisect_right(cols, cx) - 1
        if col <= r:
            cells[(r, col)].append(c)
    prices = []
    for r in range(n - 1):
        for col in range(r + 1):
            text = ''.join(x['text'] for x in sorted(cells.get((r, col), []),
                                                     key=lambda x: x['x0'])).strip()
            if re.fullmatch(r'\d+(,\d+)?', text):
                prices.append((r + 1, col, float(text.replace(',', '.'))))
            elif text not in ('.', ''):
                raise ValueError(f'unreadable cell row={r} col={col}: {text!r}')
    return stations, prices
