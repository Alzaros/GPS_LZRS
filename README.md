# GPS_LZRS

Personal iPhone GPS app, outside the Google ecosystem: prefers small roads, shows live traffic, and stays simple.

## Features (prototype)

- **Map**: OpenFreeMap styles (OpenStreetMap data), theme setting: Auto (dark between sunset and sunrise at the current position, computed on the phone), Light or Dark.
- **Live traffic**: TomTom traffic flow overlay, toggle in settings.
- **Own routing engine (Nouvelle-Aquitaine)**: [Valhalla](https://github.com/valhalla/valhalla) runs on the iPhone on an OpenStreetMap road graph bundled in the app, so the road choice follows our own preferences and works without a connection. When online, TomTom adds live traffic (travel time, jams, speed limits, guidance) along exactly those roads (route reconstruction). Outside the region, or if the engine fails, TomTom routing is used as before. The route card shows "moteur LZRS" when our engine chose the roads.
  - Rapide: our fastest route, plus a variant that leaves out the streets TomTom reports as jammed or closed on it (TomTom Traffic Incidents, used per request and never stored), compete with TomTom's live-traffic alternatives; live travel time decides, then the traffic-light tie-break. This finds the empty side streets around a jam.
  - Normal: Valhalla's balanced costing.
  - In every mode, minutes stuck in traffic count double when comparing routes (better to drive 10 more minutes than wait 10 in a jam), and when the chosen route is jammed, a variant avoiding the jammed streets is tried.
  - Chill: three variants from "no motorway or trunk road at all" to "a few", always without unpaved roads; the calmest one within the detour slider wins.
- **Route modes**, picked on the route card before each trip (last choice remembered):
  - **Rapide**: minimal travel time with live traffic, any road; TomTom alternatives compared, rerouting every minute.
  - **Normal**: balanced TomTom route (`routeType=eco`) with live traffic.
  - **Chill**: small roads. Computes the fastest route plus variants that avoid motorways (`routeType=thrilling`, `avoid=motorways`) and keeps the one with the least motorway that costs at most N extra minutes (slider in settings, 0 to 30 min, default 10).
  - Travel times always use legal speeds. Unpaved roads are always avoided.
- **Guidance**: Waze-style top banner (arrow + distance), no voice. Automatic rerouting (every minute in Rapide, every 3 minutes otherwise) for traffic and when leaving the route.
- **Sound alerts**: jams, road works, closures reported on the route. The beep mixes with music (ducks it briefly) and keeps working with the screen locked or another app in front (background location + audio).
- **Driving view**: map turns with the direction of travel and zooms out at speed (13 above 100 km/h) and in at low speed (16 under 40 km/h).
- **Favourites**: a built-in "Maison" (home) shortcut plus your own; star a destination to save it, long-press a chip to delete it.
- **Speed**: current speed and the legal speed limit of the road (TomTom `speedLimit` sections), bottom-left.
- **Offline map**: download the map around a route (button on the route card), and automatic downloads on Wi-Fi around favourites (home area, and home-to-favourite boxes), refreshed every 30 days. Routing and traffic still need a connection.
- **While driving**: if traffic reveals a route at least 1 min faster, it is offered (accept / ignore); the mode can be changed from the bottom bar. On arrival, the real trip time is shown against the forecast.
- **Search**: Photon geocoder (OpenStreetMap). Long-press the map to route to any point. The last 10 destinations picked from the search are listed when the search field is focused (newest first, no duplicates, × to remove one).

- **Danger zones**: legal speed-camera zones from the official fixed camera list (Ministère de l'Intérieur, data.gouv.fr, refreshed weekly, cached offline): 4 km on motorways, 300 m in town, 2 km elsewhere, with the camera at a random place inside. One beep on entry and a banner while inside. Exact camera positions are never shown.

- **Péage malin** (automatic suggestion on toll routes, "Économiser 3,40 € (+12 min)", accept or ignore per trip): finds up to 3 places to leave the motorway, pay and take a new ticket when it saves at least 2 EUR, from the official class-1 tariffs in `assets/tolls` (ASF, APRR, AREA), and announces each exit 1.5 km before. The extra time is estimated at about 4 min per stop. Example: Saintes to Lormont 8.50 EUR instead of 11.90 via Pons, Mirambeau and St-Aubin-de-Blaye.

- **Report a problem** (switched off for now, code kept in lib/services/reports.dart and lib/reports_screen.dart): an orange button while driving logs, in one tap, the position, time, speed, route mode, destination, next instruction and the current route (simplified). Settings > Reports lists them (tap to see the spot on the map, add a note, delete) and exports them as a GeoJSON file through the iOS share sheet (opens in geojson.io, uMap, QGIS).
- **Languages**: French and English. Follows the phone language (French phones get French, any other language English) or a manual choice in settings. Strings are written inline as `tr('français', 'English')` (`lib/i18n.dart`); TomTom instructions and Photon results follow the same language.

- **Web preview** (`tool/build_web_preview.sh`): the same interface in a browser in demo mode (`--dart-define=DEMO=true`): simulated position in Bordeaux, sample search results, three simulated routes and a car that drives along the route. No network calls and no TomTom key, so the map has no streets. Used to check the interface before each iPhone build.

## Planned

- Own routing engine for the rest of France (one Geofabrik extract per region in the tiles workflow).
- Feed live TomTom jams into the engine's costs (today they only rank its routes).
- CarPlay (requires a paid Apple developer account and an Apple entitlement).

## Setup

1. Create a free TomTom key at developer.tomtom.com.
2. Add it as the `TOMTOMSECRET` repository secret (Settings > Secrets and variables > Actions).
3. Routing graph (once, then to refresh the road data): Actions > "Routing tiles (Nouvelle-Aquitaine)" > Run workflow. It builds the Valhalla graph on a Linux runner (about 30 to 60 minutes) and publishes `valhalla_tiles.tar.gz` on the `routing-tiles` release. See `tool/build_routing_tiles.sh`.
4. Builds are manual: Actions > "iOS build" > Run workflow. It builds an unsigned `GPS_LZRS.ipa` on a macOS runner, adds the routing graph from the `routing-tiles` release (if any) to the app, and publishes it in **Releases**. Requires iOS 16.4 or later.

## Install on iPhone (AltStore)

1. Open the latest release on your iPhone and download `GPS_LZRS.ipa`.
2. Share it to AltStore (or open AltStore > My Apps > + and pick the file).
3. With a free Apple ID, AltStore refreshes the app every 7 days.

## Development

```sh
flutter pub get
flutter test --dart-define=TOMTOM_KEY=test
flutter run --dart-define=TOMTOM_KEY=<your key>
```

Data: © OpenStreetMap contributors, © TomTom.
