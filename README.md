# Contado

**A personal atlas of your rides.** All your rides on one map, the GPS gaps filled in,
and the places you have been — municipalities, provinces, regions and countries.

*Contado* is Italian for the land around a town: in the Middle Ages, every comune had its own.
Yours is everywhere you have ridden.

Contado is an iPhone app. Everything it knows about you stays on your phone.

> The app is in development and not on the App Store yet.

<p>
  <img src="docs/screenshots/map.jpg" width="200" alt="All rides on one map">
  <img src="docs/screenshots/activities.jpg" width="200" alt="Activities: this month and the last 12 months">
  <img src="docs/screenshots/calendar-month.jpg" width="200" alt="Calendar: a month and its rides on the map">
</p>
<p>
  <img src="docs/screenshots/calendar-year.jpg" width="200" alt="Calendar: a year">
  <img src="docs/screenshots/places-countries.jpg" width="200" alt="Places: your countries">
  <img src="docs/screenshots/places-italy.jpg" width="200" alt="Places: visited regions of Italy">
</p>

## What it does

- **All your rides on one map.** Rides sync from Komoot or come in as GPX files
  (from Komoot, Strava, Garmin and others).
- **Understands each ride.** It tells apart cycling, walking, riding a bus or a car,
  the metro or a train, stops, and places where the GPS signal was lost.
- **Restores GPS gaps.** A gap is filled with a route along real roads. You can drag the route,
  add points and move the ends of the gap with your finger.
- **Edits a ride without touching the original.** Change the type of a part, redraw a part with bad
  GPS, trim the start or the end. The GPX file itself never changes, and every edit can be undone.
- **Calendar and stats.** Any month or year: distance by bike and on foot, moving time,
  elevation gain, the longest ride, and how many new municipalities you visited.
- **Places.** Download the countries you ride in and see which municipalities, provinces and regions
  you have visited. 22 European countries are available; their borders are rebuilt every month
  from OpenStreetMap.
- **Ride names that work offline.** "Bologna → Imola", made from your downloaded municipality borders.
- **Two map styles.** Standard and Relief, a darker map with terrain shading and labelled peaks.

## Privacy

Your rides, edits and restored routes are stored only on your iPhone.
No accounts, no analytics, no servers of our own. What leaves the phone, and why:

| What | Where it goes | When |
|---|---|---|
| Komoot access key | Komoot | When rides sync |
| The area you are looking at | OpenFreeMap (map), AWS (elevation) | When the map draws new pieces |
| Which country you download | GitHub | When you download a country |
| The ends of a gap and your points | FOSSGIS route server | Only when you tap Restore |

The same list is in the app: Settings → About → What leaves your phone.

## Status

- Works on the author's iPhone.
- Komoot sync currently uses an unofficial method. An official connection has been requested from Komoot.
- Before the App Store: a first-launch screen, design polish, a privacy policy page.

The plan is in [`docs/ROADMAP.md`](docs/ROADMAP.md) (in Russian).

## Building

Requirements: Xcode 26, an iPhone with iOS 26.2 or later.

1. Open `viision.xcodeproj` (the project keeps its old working name).
2. In Signing & Capabilities, choose your team.
3. Run on your iPhone. Xcode downloads the one dependency, MapLibre Native, by itself.

Country borders come from the public repository
[neasmith/viision-data](https://github.com/neasmith/viision-data), which builds them from OpenStreetMap.

## How it is made

SwiftUI and MapLibre Native. No paid services and no API keys.

- [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) — how the app is built, file formats, what lives where (in Russian)
- [`docs/DESIGN-TODO.md`](docs/DESIGN-TODO.md) — design notes (in Russian)
- `tools/make_icon.py` — draws the placeholder icon

## Data and software

- Map data, borders and routes © [OpenStreetMap contributors](https://www.openstreetmap.org/copyright), ODbL
- Map tiles and the Liberty style: [OpenFreeMap](https://openfreemap.org), schema by [OpenMapTiles](https://openmaptiles.org)
- Map rendering: [MapLibre Native](https://maplibre.org), BSD 2-Clause
- Elevation: [Mapzen Terrain Tiles](https://github.com/tilezen/joerd/blob/master/docs/attribution.md) via AWS Open Data
- Routes for gaps: [OSRM by FOSSGIS](https://routing.openstreetmap.de/about.html)
- OpenStreetMap extracts: [Geofabrik](https://download.geofabrik.de)

Komoot is a trademark of komoot GmbH. Contado is not affiliated with or endorsed by Komoot.

## License

All rights reserved for now. The code is planned to be published under a source-available,
non-commercial license: free to read and use, but not to sell without permission.

Made by neasmith. Code written together with Claude, an AI assistant by Anthropic.
