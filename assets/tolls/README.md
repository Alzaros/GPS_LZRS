# Toll prices (class 1, cars)

Official published motorway tariffs, used by the planned toll saver option
("péage malin": leave the motorway and re-enter it to pay less, at most 3
exits, only when it saves at least 2 EUR).

Regenerate with `python3 tool/tolls/build_toll_data.py` (needs `pdfplumber`).
The script downloads the sources, extracts the prices and checks a few of
them against values read on the PDF.

| File | Operator | Rates from | Source |
| --- | --- | --- | --- |
| `asf_class1.json` | ASF (VINCI Autoroutes) | 2026-06-01 | [ASF class 1 grid (PDF)](https://public-content.vinci-autoroutes.com/PDF/Tarifs-peage-asf/C1-TARIFS-WEB-2026-maille_maj062026.pdf), listed on [vinci-autoroutes.com](https://www.vinci-autoroutes.com/fr/tarifs-peage-reseaux-vinci-autoroutes) |
| `aprr_class1.json` | APRR | 2026-02-01 | [data.gouv.fr "Tarifs autoroutes APRR"](https://www.data.gouv.fr/datasets/tarifs-autoroutes-aprr), Licence Ouverte 2.0 |
| `area_class1.json` | AREA | 2026-02-01 | same dataset, Licence Ouverte 2.0 |

Tariffs change every year on 1 February (ASF also updated its grid on
1 June 2026). Re-run the script with the new source URLs when they do.

## Format

```jsonc
{
  "schema_version": 1,
  "operator": "ASF (VINCI Autoroutes)",
  "vehicle_class": 1,
  "currency": "EUR",
  "valid_from": "2026-06-01",
  "source": { "title": "...", "url": "...", "retrieved_on": "2026-12-10" },
  "notes": ["..."],
  "networks": [
    {
      "id": "a10-a83-a837-a87",
      "motorways": ["A10", "A83", "A837", "A87"],
      "symmetric": true,
      "stations": [
        { "name": "Saintes", "exit": "35", "kind": "exit" }
      ],
      "tolls": [[52, 8, 7.5]]
    }
  ]
}
```

- `stations[i]`: name as printed by the operator, exit number when it has one,
  and `kind`: `exit`, `barrier` (toll plaza, "Péage de ..."), `boundary`
  (end of the operator's network) or `junction`.
- `tolls`: indexes into `stations`, then the price in EUR.
  - `symmetric: true` (ASF): `[i, j, price]`, valid in both directions.
  - `symmetric: false` (APRR, AREA): `[entry, exit, price, distance_km]`.
- A pair that is not listed has no published tariff: the trip is not possible
  that way (for example both halves of a half-interchange) or is free.
- Station indexes are only valid inside their network. The same place can
  appear in several ASF networks (for example the Toulouse ring).

## Coverage and limits

- ASF: the 12 triangular grids of the PDF, which include the whole A10 from
  Tours to Bordeaux (Niort, Saintes, Pons, Mirambeau, St-Aubin-de-Blaye...),
  A62 Bordeaux-Toulouse, A63, A64, A65, A89, A20, A7, A9, A61, A11, A28, A81,
  A85. Not yet included: the cross table between A7/A9 and A61/A62 and the
  rectangular A71/A89/A10/A19 tables.
- Cofiroute, Escota, Sanef, SAPN and the other operators are not included yet.
- Station coordinates (Nouvelle-Aquitaine networks only: A10/A83/A837,
  A62/A64/A65/A20, A63, A89) come from OpenStreetMap.
  `tool/tolls/osm_snapshot.py` (run by the data-only "Toll OSM snapshot"
  workflow) saves the junctions and toll booths of the area to
  `tool/tolls/osm_snapshot_na.json`; `tool/tolls/verify_stations.py` then
  matches each station by its exit number on its own motorway (index ranges
  in `SEGMENTS`) and name, and checks that straight-line distances agree with
  the prices. `match` is `verified` (has `lat`/`lon`) or `none` (no position,
  never guessed). Per-station evidence: `VERIFY_REPORT.md`. Stations of the
  other networks and of APRR/AREA have no position.
- The APRR CSV of February 2026 splits station names that contain a space;
  the script rebuilds them (see `repair_aprr_rows`).

## Example (A10, Saintes to Lormont/Bordeaux)

Straight through: 11.90 EUR. Exiting and re-entering at Pons, Mirambeau and
St-Aubin-de-Blaye: 8.50 EUR, so 3.40 EUR saved (prices from the ASF grid
above; the extra driving time is not counted here).
