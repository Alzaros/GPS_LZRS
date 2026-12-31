# GPS_LZRS

Personal iPhone GPS app, outside the Google ecosystem: prefers small roads, shows live traffic, and stays simple.

## Features (prototype)

- **Map**: our own "scale model" style, day and night (`lib/map_style.dart`), on OpenFreeMap tiles (OpenStreetMap data), with low 3D buildings. Interface colours are in `lib/look.dart`: orange is the only accent; blue, red and purple are kept for the route, jams and danger zones. Theme setting: Auto (dark between sunset and sunrise at the current position, computed on the phone), Light or Dark.
- **Live traffic**: TomTom traffic flow overlay, toggle in settings.
- **Own routing engine (Nouvelle-Aquitaine)**: [Valhalla](https://github.com/valhalla/valhalla) runs on the iPhone on an OpenStreetMap road graph bundled in the app, so the road choice follows our own preferences and works without a connection. When online, TomTom adds live traffic (travel time, jams, speed limits, guidance) along exactly those roads (route reconstruction). Outside the region, or if the engine fails, TomTom routing is used as before. The route card shows "moteur LZRS" when our engine chose the roads.
  - Normal: our fastest route, plus our route computed again with every jam and closed road that TomTom reports in the area counted at its delay (TomTom Traffic Incidents placed on our roads for that calculation, `lib/services/jam_costs.dart`), so it does not leave one jam for another; both compete with TomTom's live-traffic alternatives; live travel time and toll price decide, then the traffic-light tie-break. This finds the empty side streets around a jam. Routes with no toll or only a part of it compete too.
  - In both modes, minutes stuck in traffic count double when comparing routes (better to drive 10 more minutes than wait 10 in a jam), and when the chosen route is jammed, the route is computed again with the jams of the area (jammed streets are simply left out when the engine cannot place them). A mix of small roads and motorway, and the small detours tried while driving, still work by leaving out the jammed streets.
  - Balade: small roads within the detour slider. When small roads all the way take too long, a mix is chosen: small roads then the motorway (or the reverse), e.g. Niort to Saintes on small roads, then the A10, whichever has the most pretty road within the slider. Bends, woods, water and villages are favoured, endless straight lines avoided (`ScenicTaste` in `lib/services/scenic.dart` holds every weight): the engine's route is judged piece by piece, its dull pieces are declared slower and it is asked again, more and more boldly. During this search the engine counts on 75 km/h at most, so that the small road beside a straight main road is worth as much as it; the times shown are the real ones.
- **Two route modes**, picked on the route card before each trip (last choice remembered), with per-trip ticks to avoid tolls and ferries:
  - **Normal** (the base mode): best travel time with live traffic for its toll price, any road; TomTom alternatives compared.
  - **Balade** ("Scenic" in English, `chill` in the code): small roads, at most N % longer than the real fastest route, motorway included (slider in settings, 0 to 100 %, default 40). A two-sided button picks "Mix autoroute" (default: a motorway part is allowed when small roads all the way take too long) or "Sans péage" (the same, without toll roads).
  - Travel times always use legal speeds. Unpaved roads are always avoided.
- **Guidance**: Waze-style top banner (arrow + distance), no voice. Leaving the route recalculates at once, in the direction the car is driving.
- **Sound alerts**: jams, road works, closures reported on the route. The beep mixes with music (ducks it briefly) and keeps working with the screen locked or another app in front (background location + audio).
- **Driving view**: map turns with the direction of travel and zooms out at speed and in at low speed. 2D or 3D in settings (3D by default): the 3D view is tilted, keeps the car low on the screen and frames at least 400 m of road ahead in town, up to 3 km on motorways (`lib/drive_camera.dart`).
- **Route line**: always drawn above the danger zones (purple) and jams (red), which show as wide bands under it; red and purple stripes where both overlap.
- **Search during a trip**: a small button opens the search; the trip goes on until the place found is confirmed, as the new destination ("Y aller") or as a stop on the way ("Étape").
- **Stops**: up to 2 between the start and the destination (`lib/services/trip_legs.dart`), added from the route card or during the trip, driven in the order shown (they can be swapped). Each leg is planned like a trip of its own, then joined, so the rules of both modes hold between two stops. Orange dots on the map; the driving card gives the arrival time at the next stop, with a button to give it up. A stop counts as reached when driving past it or parking next to it, and guidance goes on by itself. Leaving the route only plans the way to the next stop again.
- **Trip cut short**: when iOS closes the app during a trip, a notification comes about 2 minutes later (`lib/services/trip_watch.dart`), and reopening the app offers to resume to the same destination with the same mode and options (`lib/services/trip_store.dart`). Offered for 3 hours, not when the car is already there.
- **Map without a trip**: jams and closed roads (black line with crosses) from TomTom, and danger zones as purple lines along the road, of the legal length, with the camera at a random place inside (`assets/danger_lines.json`, made by `tool/danger/build_danger_lines.py`; run it again when the official list changes). Jams are drawn on top of the zones. With a route on screen only the zones of the route show. Both can be switched off in settings; a message says so when TomTom refuses the tiles. Tiles count in TomTom's 200,000 free raster and 200,000 free vector tiles a month.
- **Favourites**: a built-in "Maison" (home) shortcut plus your own; star a destination to save it, long-press a chip to delete it.
- **Speed**: current speed and the legal speed limit of the road (TomTom `speedLimit` sections), bottom-left.
- **Offline map**: download the map around a route (button on the route card), and automatic downloads on Wi-Fi around favourites (home area, and home-to-favourite boxes), refreshed every 30 days. Trip maps are deleted after 30 days, and favourite maps once their favourite is removed; Settings shows the space used and can delete everything. Traffic still needs a connection.
- **While driving**: the live time of the current route is refreshed every minute in Normal, every 3 minutes in Balade. When a jam appears on it (or every 5 minutes) small detours around it are tried first (leave before the jam, come back after it), then a whole search. A change is offered (accept / ignore) only when it is worth it, see below; the road never changes by itself. The mode can be changed from the bottom bar. On arrival, the real trip time is shown against the forecast. The GPS runs in the background only during a trip.
- **Time against tolls** (`lib/services/trip_value.dart`, every threshold is there):
  - 1 EUR of toll counts as 2 minutes. Paying 4 EUR more must save 8 min; losing 2 min to save 4 EUR is a good deal, but never for more than 15 % of the trip lost. Used by Normal before departure and by every offer while driving. "Tenir compte du prix des péages" in the settings (on by default) switches it off.
  - While driving, a change must gain at least 5 % of the whole trip, never less than 2 min.
  - Only small changes are offered: new roads for at most a third of what is left (5 km allowed on short trips, 60 km at most), unless the road ahead is closed.
  - Prices come from the official ASF grid where the stations have a known position (Nouvelle-Aquitaine). Elsewhere the toll is estimated at 0.12 EUR/km and shown with "≈".
- **Your own driving times** (on by default, switch and reset in settings): during a trip the app compares the real time with TomTom's live forecast, separately in town, on open roads and on motorways, and corrects the next travel times and arrival times with it; routes are compared on these corrected times. Jams, breaks and drives off the route do not count, the correction grows with the driving time measured, and it never assumes driving above the speed limit. Only one ratio and one driving time per kind of road are stored, on the phone: no place, date or route (`lib/services/driving_pace.dart`). TomTom does not know who drives: its times are those of all drivers.
- **Search**: IGN Géoplateforme (official French addresses and points of interest) and TomTom Search together, Photon (OpenStreetMap) as a fallback. Long-press the map to route to any point. The last 10 destinations picked from the search are listed when the search field is focused (newest first, no duplicates, × to remove one).

- **Danger zones**: legal speed-camera zones from the official fixed camera list (Ministère de l'Intérieur, data.gouv.fr, refreshed weekly, cached offline): 4 km on motorways, 300 m in town, 2 km elsewhere, with the camera at a random place inside. One beep 500 m before and a banner until the end; the zone stays put when the route is recalculated. Exact camera positions are never shown.

- **Péage malin** (automatic suggestion on toll routes, "Économiser 3,40 € (+12 min)", accept or ignore per trip): finds up to 3 places to leave the motorway, pay and take a new ticket when it saves at least 2 EUR, from the official class-1 tariffs in `assets/tolls` (ASF, APRR, AREA), and announces each exit 1.5 km before. The extra time is estimated at about 4 min per stop. Example: Saintes to Lormont 8.50 EUR instead of 11.90 via Pons, Mirambeau and St-Aubin-de-Blaye.

- **Pretty or dull** (Balade only): a button while driving, then "Jolie" or "Moche", rates the last kilometer driven (`lib/services/road_marks.dart`); a wrong answer can be undone for 5 seconds. Settings > Rated roads lists the marks with their place (road name from the on-device engine, town from IGN, asked with a position rounded to about 1 km) and sends them as plain text through the share sheet, one line per mark, to tune `ScenicTaste`. They hold real positions: they stay on the phone until sent, and must never be committed here.

- **Report a problem** (switched off for now, code kept in lib/services/reports.dart and lib/reports_screen.dart): an orange button while driving logs, in one tap, the position, time, speed, route mode, destination, next instruction and the current route (simplified). Settings > Reports lists them (tap to see the spot on the map, add a note, delete) and exports them as a GeoJSON file through the iOS share sheet (opens in geojson.io, uMap, QGIS).
- **Languages**: French and English. Follows the phone language (French phones get French, any other language English) or a manual choice in settings. Strings are written inline as `tr('français', 'English')` (`lib/i18n.dart`); TomTom instructions and Photon results follow the same language.

- **Web preview** (`tool/build_web_preview.sh`): the same interface in a browser in demo mode (`--dart-define=DEMO=true`): simulated position in Bordeaux, sample search results, three simulated routes and a car that drives along the route. No network calls and no TomTom key, so the map only has the streets of Bordeaux (OpenStreetMap) and the parks and central buildings of `web/preview/city.json` (© IGN, PLAN IGN, Licence Ouverte 2.0). Used to check the interface before each iPhone build.

- **TomTom free quota** (per month): 20,000 routing requests, 2,500 incident requests, 2,500 searches. Incidents are only asked when another route is searched, shared by the modes computed together, and reused later only as long as TomTom's cache headers allow (2 minutes at most); the app says so when the quota is spent.

## Planned

- Own routing engine for the rest of France (one Geofabrik extract per region in the tiles workflow).
- CarPlay (requires a paid Apple developer account and an Apple entitlement).

## Setup

1. Create a free TomTom key at developer.tomtom.com.
2. Paste it in the app: Settings > TomTom key. It is asked once and stays on the phone, in the iOS Keychain (not restored from a backup onto another phone). Never compile a key into a published build: anyone can read it from the `.ipa`.
3. Routing graph (once, then to refresh the road data): Actions > "Routing tiles (Nouvelle-Aquitaine)" > Run workflow. It builds the Valhalla graph on a Linux runner (about 30 to 60 minutes) and publishes `valhalla_tiles.tar.gz` on the `routing-tiles` release. See `tool/build_routing_tiles.sh`.
4. Builds are manual: Actions > "iOS build" > Run workflow. Analysis and tests run first on Linux (Flutter version pinned in the workflow), then it builds an unsigned `GPS_LZRS.ipa` on a macOS runner, adds the routing graph from the `routing-tiles` release (if any) to the app, and publishes it in **Releases**. Requires iOS 16.4 or later.

## Install on iPhone (AltStore)

1. Open the latest release on your iPhone and download `GPS_LZRS.ipa`.
2. Share it to AltStore (or open AltStore > My Apps > + and pick the file).
3. With a free Apple ID, AltStore refreshes the app every 7 days.

## Security

- The repository and the `.ipa` are public: no key goes in the code, in a GitHub secret or in a build. Release builds ignore `TOMTOM_KEY`.
- Error texts shown on screen go through `safeError` (`lib/services/safe_error.dart`): the raw network errors hold the key and the trip.
- IGN and Photon get the position rounded to about 1 km. TomTom needs the exact one for routes and nearby places.
- In the workflows, only the publish jobs may write to the repository, and they run no downloaded package.

## Development

```sh
flutter pub get
flutter test --dart-define=TOMTOM_KEY=test
flutter run --dart-define=TOMTOM_KEY=<your key>
```

Data: © OpenStreetMap contributors and Overture Maps Foundation (ODbL), APRR and AREA tariffs and the Ministère de l'Intérieur camera list from data.gouv.fr (Licence Ouverte 2.0), ASF tariffs published by VINCI Autoroutes, live traffic © TomTom. Woods, water and towns used by Balade: © ESA WorldCover project 2021, contains modified Copernicus Sentinel data (CC BY 4.0), prepared by `tool/scenic/build_nature_grid.py`.
