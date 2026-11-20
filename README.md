# Contado

An iPhone app that shows all your rides on one map and the places you have been to:
municipalities, provinces, regions and countries.

Not on the App Store yet.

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

- Records rides. Also imports GPX files: with the + button, or with Share → Contado from another app.
- Splits each ride into cycling, walking, bus or car, metro or train, stops and GPS gaps.
- Fills GPS gaps with a route along roads. The route can be changed on the map.
- Edits a ride: the type of a part, a part with bad GPS, the start or the end.
  The GPX file is not changed, and edits can be undone.
- Calendar for any month or year: distance by bike and on foot, moving time, elevation gain,
  the longest ride, new municipalities.
- Places: visited municipalities, provinces, regions and countries. Countries are downloaded in the app;
  the borders come from OpenStreetMap and are rebuilt every six months.
- Names rides by municipalities ("Bologna → Imola"), offline.
- Two map styles: Standard and Relief.

## Privacy

Rides, edits and recordings are stored only on the iPhone. No account, no analytics.
Location is used only while a ride is being recorded. What leaves the phone:

| What | Where it goes | When |
|---|---|---|
| The map area on screen | OpenFreeMap (map), AWS (elevation) | When the map loads new pieces |
| Which countries you download | GitHub | When you open the list of countries or download one |
| The ends of a GPS gap and your points | FOSSGIS route server | Only when you tap Restore |

Full text: [PRIVACY.md](PRIVACY.md). The same list is in the app: Settings → About.

## Building

Requirements: Xcode 26 and an iPhone with iOS 26.2 or later.

1. Open `viision.xcodeproj` (the project keeps its old working name).
2. In Signing & Capabilities, choose your team.
3. Run on the iPhone. Xcode downloads the only dependency, MapLibre Native.

Country borders come from [neasmith/contado-data](https://github.com/neasmith/contado-data),
which builds them from OpenStreetMap.

Notes on how the app works are in `docs/` (in Russian). `tools/make_icon.py` makes the light,
dark and tinted app icons from `tools/icon-source.png`.

## Data and software

- Map data, borders and routes © [OpenStreetMap contributors](https://www.openstreetmap.org/copyright), ODbL
- Map tiles and the Liberty style: [OpenFreeMap](https://openfreemap.org), schema by [OpenMapTiles](https://openmaptiles.org)
- Map rendering: [MapLibre Native](https://maplibre.org), BSD 2-Clause
- Elevation: [Mapzen Terrain Tiles](https://github.com/tilezen/joerd/blob/master/docs/attribution.md) via AWS Open Data
- Routes for gaps: [OSRM by FOSSGIS](https://routing.openstreetmap.de/about.html)
- OpenStreetMap extracts: [Geofabrik](https://download.geofabrik.de)

## License

[PolyForm Noncommercial 1.0.0](LICENSE.md): the code can be read, used and changed for non-commercial
purposes. Commercial use needs permission.

Made by neasmith. Code written with Claude (Anthropic).
