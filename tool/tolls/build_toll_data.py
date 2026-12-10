"""Builds the class-1 (car) toll price files in assets/tolls/ from the
operators' official published tariffs.

    pip install pdfplumber
    python3 tool/tolls/build_toll_data.py            # downloads the sources
    python3 tool/tolls/build_toll_data.py --cache DIR  # reuse downloaded files

Sources (see assets/tolls/README.md for the format and the coverage):
- ASF (VINCI Autoroutes): class-1 tariff grid PDF, rates from 1 June 2026.
- APRR and AREA: entry/exit CSV files on data.gouv.fr (Licence Ouverte 2.0),
  rates from 1 February 2026.
"""
import argparse
import csv
import datetime
import json
import os
import sys
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from asf_grid import parse_block  # noqa: E402

ROOT = os.path.normpath(os.path.join(os.path.dirname(__file__), '..', '..'))
OUT = os.path.join(ROOT, 'assets', 'tolls')

ASF_URL = ('https://public-content.vinci-autoroutes.com/PDF/Tarifs-peage-asf/'
           'C1-TARIFS-WEB-2026-maille_maj062026.pdf')
ASF_PAGE = 'https://www.vinci-autoroutes.com/fr/tarifs-peage-reseaux-vinci-autoroutes'
APRR_DATASET = 'https://www.data.gouv.fr/datasets/tarifs-autoroutes-aprr'
APRR_URL = ('https://static.data.gouv.fr/resources/tarifs-autoroutes-aprr/'
            '20260802-131933/2026-02.csv')
AREA_URL = ('https://static.data.gouv.fr/resources/tarifs-autoroutes-aprr/'
            '20260802-131936/2026-02.csv')

# Triangular blocks of the ASF PDF: (page index, bbox in PDF points, grid mode,
# network id, motorways). Bboxes separate the blocks that share a page.
ASF_BLOCKS = [
    (0, (0, 100, 595, 841), 'uniform', 'a7-a8-a9-a46-a54-a709', ['A7', 'A8', 'A9', 'A46', 'A54', 'A709']),
    (2, (0, 100, 595, 610), 'uniform', 'a9-a61-a62-a66-a75-a709', ['A9', 'A61', 'A62', 'A66', 'A75', 'A709']),
    (2, (0, 610, 595, 841), 'uniform', 'a68-a61-a62', ['A68', 'A61', 'A62']),
    (3, (0, 100, 595, 841), 'lines', 'a61-a62-a20-a64-a65', ['A61', 'A62', 'A20', 'A64', 'A65']),
    (3, (440, 290, 595, 420), 'lines', 'a64-nord', ['A64']),
    (4, (0, 105, 595, 325), 'uniform', 'a63', ['A63']),
    (4, (0, 330, 595, 565), 'uniform', 'a20', ['A20']),
    (4, (0, 565, 595, 841), 'uniform', 'a89-bordeaux-brive', ['A89']),
    (5, (0, 100, 595, 841), 'uniform', 'a10-a83-a837-a87', ['A10', 'A83', 'A837', 'A87']),
    (6, (0, 100, 595, 841), 'uniform', 'a11-a28-a81-a85', ['A11', 'A28', 'A81', 'A85']),
    (7, (0, 100, 595, 405), 'uniform', 'a72-a89', ['A72', 'A89']),
    (7, (0, 405, 280, 620), 'uniform', 'a89-clermont-brive', ['A89']),
]

# Labels the text layer cannot give whole (two-line labels), checked on the PDF.
ASF_NAME_FIXES = {
    ('a7-a8-a9-a46-a54-a709', 0): 'Bifurcation A46S/A43 (vers A43 ou A46)',
    ('a7-a8-a9-a46-a54-a709', 7): 'Bifurcation A46S/A7/A47 (vers Lyon ou St-Étienne)',
    ('a7-a8-a9-a46-a54-a709', 13): 'Auberives (accès nord/sud uniquement)',
    ('a9-a61-a62-a66-a75-a709', 17): 'Péage du Perthus',
    ('a9-a61-a62-a66-a75-a709', 19): 'Frontière Espagnole',
    ('a72-a89', 12): 'Tarare est',
}

# Prices read on the PDF by eye, used to check the extraction.
ASF_CHECKS = [
    ('a10-a83-a837-a87', 'Péage de Tours centre', 'Sainte-Maure', 4.3),
    ('a10-a83-a837-a87', 'Saintes', 'Lormont', 11.9),
    ('a10-a83-a837-a87', 'Saintes', 'St-Aubin-de-Blaye', 6.1),
    ('a10-a83-a837-a87', 'St-Aubin-de-Blaye', 'Lormont', 4.0),
    ('a89-bordeaux-brive', 'Bordeaux limite de concession', 'Brive ouest', 20.2),
    ('a61-a62-a20-a64-a65', 'La Réole', 'Langon', 1.8),
    ('a61-a62-a20-a64-a65', 'Marmande', 'La Réole', 1.5),
]


def station_kind(name):
    low = name.lower()
    if low.startswith('péage') or 'barriere' in low or 'système ouvert' in low:
        return 'barrier'
    if 'limite de concession' in low or 'lim.conc' in low or low.startswith('frontière'):
        return 'boundary'
    if low.startswith('bifurcation') or low.startswith('bretelle'):
        return 'junction'
    return 'exit'


def fetch(url, cache, name):
    path = os.path.join(cache, name)
    if not os.path.exists(path):
        print(f'downloading {url}')
        urllib.request.urlretrieve(url, path)
    return path


def build_asf(pdf_path):
    import pdfplumber
    doc = pdfplumber.open(pdf_path)
    networks = []
    for page, bbox, grid, net_id, motorways in ASF_BLOCKS:
        stations, prices = parse_block(doc.pages[page], bbox, grid)
        for i, st in enumerate(stations):
            st['name'] = ASF_NAME_FIXES.get((net_id, i), st['name'])
            if not st['name']:
                raise ValueError(f'{net_id}: no name for station {i}')
            st['kind'] = station_kind(st['name'])
        networks.append({
            'id': net_id,
            'motorways': motorways,
            'symmetric': True,
            'stations': stations,
            'tolls': [[i, j, p] for i, j, p in prices],
        })
    by_id = {n['id']: n for n in networks}
    for net_id, a, b, expected in ASF_CHECKS:
        net = by_id[net_id]
        names = [s['name'] for s in net['stations']]
        ia, ib = names.index(a), names.index(b)
        key = (max(ia, ib), min(ia, ib))
        got = next(p for i, j, p in net['tolls'] if (i, j) == key)
        if got != expected:
            raise AssertionError(f'{net_id} {a} -> {b}: {got} != {expected}')
    return networks


def repair_aprr_rows(rows):
    """The 2026-02 APRR CSV was split on spaces: an entry such as
    "SAINT GENIS" appears as entry "SAINT" and exit "GENIS AMBERIEU".
    The real station names are the exits of the rows whose entry is clean,
    so each broken row is re-split so both halves are real names."""
    exits = {r['gare_sortie'] for r in rows}
    clean = {r['gare_entree'] for r in rows} & exits
    names = {r['gare_sortie'] for r in rows if r['gare_entree'] in clean}
    open_sys = 'Système Ouvert'
    out = []
    for r in rows:
        e, s = r['gare_entree'], r['gare_sortie']
        if not (e in names and s in names):
            words = s.split(' ')
            if s.endswith(open_sys) and s != open_sys:
                e, s = ' '.join([e] + s[:-len(open_sys)].split()), open_sys
            elif s != open_sys:
                splits = [(' '.join([e] + words[:k]), ' '.join(words[k:]))
                          for k in range(1, len(words))]
                ok = [p for p in splits if p[0] in names and p[1] in names]
                if len(ok) != 1:
                    raise ValueError(f'cannot repair APRR row {r}')
                e, s = ok[0]
        out.append((e, s, r['distance_tarifaire_km'], r['tarif_classe_1']))
    return out


def build_open_data(path, label_cols):
    with open(path, encoding='utf-8') as f:
        rows = list(csv.DictReader(f))
    if label_cols == 'aprr':
        triples = repair_aprr_rows(rows)
    else:
        triples = [(r['libelle_gare_entree'], r['libelle_gare_sortie'],
                    r['distance_tarifaire_km'], r['tarif_classe_1']) for r in rows]
    names = sorted({t[0] for t in triples} | {t[1] for t in triples})
    index = {n: i for i, n in enumerate(names)}
    tolls = sorted([index[e], index[s], float(p), float(km)] for e, s, km, p in triples)
    return {
        'id': label_cols,
        'symmetric': False,
        'stations': [{'name': n, 'exit': None, 'kind': station_kind(n)} for n in names],
        'tolls': tolls,
    }


def write(name, operator, valid_from, source, networks, notes):
    doc = {
        'schema_version': 1,
        'operator': operator,
        'vehicle_class': 1,
        'currency': 'EUR',
        'valid_from': valid_from,
        'source': source,
        'notes': notes,
        'networks': networks,
    }
    path = os.path.join(OUT, name)
    with open(path, 'w', encoding='utf-8') as f:
        json.dump(doc, f, ensure_ascii=False, separators=(',', ':'))
        f.write('\n')
    pairs = sum(len(n['tolls']) for n in networks)
    stations = sum(len(n['stations']) for n in networks)
    print(f'{path}: {len(networks)} networks, {stations} stations, {pairs} prices')


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--cache', default='/tmp/toll-sources')
    args = ap.parse_args()
    os.makedirs(args.cache, exist_ok=True)
    os.makedirs(OUT, exist_ok=True)
    today = datetime.date.today().isoformat()

    asf_pdf = fetch(ASF_URL, args.cache, 'asf-c1-2026-06.pdf')
    write('asf_class1.json', 'ASF (VINCI Autoroutes)', '2026-06-01',
          {'title': 'ASF - Tarifs de péage classe 1, applicables au 1er juin 2026',
           'url': ASF_URL, 'page': ASF_PAGE, 'retrieved_on': today},
          build_asf(asf_pdf),
          ['Prices are the official closed-system grid; one price per pair, both directions.',
           'A pair missing from "tolls" has no published tariff (for example a half-interchange).',
           'A price may include the toll of another operator collected by ASF at the exit.',
           'Not included yet: the cross tables between blocks (page 2 of the PDF) and the '
           'rectangular A71/A89/A10/A19 tables (pages 8-9).'])

    aprr_csv = fetch(APRR_URL, args.cache, 'aprr-2026-02.csv')
    write('aprr_class1.json', 'APRR', '2026-02-01',
          {'title': 'Tarifs autoroutes APRR - APRR tarifs au 2026-02', 'url': APRR_URL,
           'page': APRR_DATASET, 'license': 'Licence Ouverte / Open Licence 2.0',
           'retrieved_on': today},
          [build_open_data(aprr_csv, 'aprr')],
          ['Directional: each row is [entry, exit, price_eur, distance_km].',
           'Station names were repaired: the source CSV splits multi-word entry names.'])

    area_csv = fetch(AREA_URL, args.cache, 'area-2026-02.csv')
    write('area_class1.json', 'AREA', '2026-02-01',
          {'title': 'Tarifs autoroutes APRR - AREA tarifs au 2026-02', 'url': AREA_URL,
           'page': APRR_DATASET, 'license': 'Licence Ouverte / Open Licence 2.0',
           'retrieved_on': today},
          [build_open_data(area_csv, 'area')],
          ['Directional: each row is [entry, exit, price_eur, distance_km].'])


if __name__ == '__main__':
    main()
