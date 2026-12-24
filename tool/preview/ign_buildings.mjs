// Buildings of central Bordeaux and parks of the preview area, for the web
// preview only (the app draws those of its OpenFreeMap tiles).
// Source: IGN, PLAN IGN vector tiles, Licence Ouverte 2.0.
//
// Usage: npm i --prefix /tmp/mvt @mapbox/vector-tile pbf
//        node tool/preview/ign_buildings.mjs /tmp/mvt web/preview/city.json
// Format: {"buildings": [[height, x0, y0, dx, dy, ...], ...], "parks": [[x0, y0, dx, dy, ...], ...]}
// x, y: lon, lat in 1e-5 degrees, then differences.
import { createRequire } from 'node:module';
import { execFileSync } from 'node:child_process';
import { writeFileSync } from 'node:fs';

const [, , modules, out] = process.argv;
const load = createRequire(`${modules}/x.js`);
const { VectorTile } = await import(load.resolve('@mapbox/vector-tile'));
const { PbfReader } = await import(load.resolve('pbf'));

const PREVIEW = [-0.72, 44.78, -0.47, 44.93];
const CENTRE = [-0.592, 44.833, -0.562, 44.853];

const tileX = (lon, z) => Math.floor(((lon + 180) / 360) * 2 ** z);
const tileY = (lat, z) => Math.floor(((1 - Math.asinh(Math.tan((lat * Math.PI) / 180)) / Math.PI) / 2) * 2 ** z);
const lonOf = (x, z) => (x / 2 ** z) * 360 - 180;
const latOf = (y, z) => (Math.atan(Math.sinh(Math.PI * (1 - (2 * y) / 2 ** z))) * 180) / Math.PI;

/** Outer rings of [layer] in [box], as [x, y] in 1e-5 degrees. */
function* rings(box, z, layer) {
  for (let x = tileX(box[0], z); x <= tileX(box[2], z); x++) {
    for (let y = tileY(box[3], z); y <= tileY(box[1], z); y++) {
      const url = `https://data.geopf.fr/tms/1.0.0/PLAN.IGN/${z}/${x}/${y}.pbf`;
      const tile = new VectorTile(new PbfReader(execFileSync('curl', ['-sf', '--retry', '3', url], { maxBuffer: 1 << 26 })));
      const l = tile.layers[layer];
      for (let i = 0; i < (l?.length ?? 0); i++) {
        const f = l.feature(i);
        for (const ring of f.loadGeometry()) {
          const pts = ring.map((p) => [
            Math.round(lonOf(x + p.x / l.extent, z) * 1e5),
            Math.round(latOf(y + p.y / l.extent, z) * 1e5),
          ]);
          const area = pts.reduce((s, [a, b], j) => {
            const [c, d] = pts[(j + 1) % pts.length];
            return s + a * d - c * b;
          }, 0) / 2;
          if (area < 0) yield { pts, area: -area, tags: f.properties }; // clockwise once north is up: outer
        }
      }
    }
  }
}

const deltas = (pts) => pts.flatMap(([x, y], i) => (i ? [x - pts[i - 1][0], y - pts[i - 1][1]] : [x, y]));

const buildings = [];
for (const { pts, area, tags } of rings(CENTRE, 15, 'bati_surf')) {
  if (area < 30 || String(tags.symbo).startsWith('CIMETIERE')) continue; // 1 unit is about 0.9 m2
  buildings.push([Math.round(Number(tags.hauteur) || 6), ...deltas(pts)]);
}
const parks = [];
for (const { pts, area } of rings(PREVIEW, 13, 'ocs_vegetation_surf')) if (area > 2500) parks.push(deltas(pts));
writeFileSync(out, JSON.stringify({ buildings, parks }));
console.log(`${buildings.length} buildings, ${parks.length} parks`);
