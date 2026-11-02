# viision — устройство

Что из чего состоит, где лежит и как связано. Обновляется вместе с кодом.

## Части

| Часть | Где | Что делает |
|---|---|---|
| Приложение | репозиторий `neasmith/viision` (закрытый), проект Xcode `~/viision` | всё, что на iPhone |
| Данные карты | репозиторий `neasmith/viision-data` (открытый) | скрипт `build_country.py` и расписание `.github/workflows/build.yml` |
| Сборка данных | GitHub Actions в `viision-data` | раз в месяц (и по кнопке Run workflow) собирает файлы карты |
| Готовые файлы карты | `viision-data` → Releases → выпуск `italy` | `it-index.json` и `region-<номер>.vpkg`; приложение качает их отсюда |
| Источник карты | OpenStreetMap через Geofabrik (`italy-latest.osm.pbf`) | улицы и границы |
| Источник поездок | Komoot / Strava → файлы GPX | импорт в приложение через «Файлы» |
| Карта на экране | MapKit (Apple) | позже — MapLibre |
| Названия городов | геокодер Apple (MKReverseGeocodingRequest) | автоназвания поездок |
| Заметки | проект Claude «Exploring the city phone app» → `claude/engine-notes.md` | правила анализа, эталонные цифры, решения, план |

Два репозитория, а не один: код приложения закрыт, а данные должны быть открыты,
иначе телефон не скачает их без пароля.

## Как идут данные

```
Komoot / Strava ──GPX──▶ iPhone: Documents/Tracks ──▶ анализ (TrackAnalyzer) ──▶ карта и список

OpenStreetMap ─▶ Geofabrik ─▶ GitHub Actions: osmium tags-filter + build_country.py
                                   │
                                   ▼
                     Releases «italy»: it-index.json, region-*.vpkg
                                   │  (общий файл — сам, регионы — по кнопке)
                                   ▼
                     iPhone: Documents/Maps ─▶ проценты улиц (StreetCoverage) ─▶ Documents/Areas/coverage.json

Код: Xcode ─commit/push─▶ GitHub viision ─▶ Claude читает и присылает файлы целиком
```

## Что лежит на телефоне (Documents)

| Путь | Что | Откуда |
|---|---|---|
| `Tracks/*.gpx` | копии импортированных поездок — первоисточник | импорт |
| `names.json` | названия поездок (авто и свои) | приложение |
| `Maps/it-index.json` | общий файл Италии | GitHub, ~2,3 МБ |
| `Maps/region-<номер>.vpkg` | скачанные регионы | GitHub, 3–42 МБ каждый |
| `Areas/coverage.json` | посчитанные проценты (для каких поездок и какой версии данных) | приложение |

Настройки (UserDefaults): `areaFocusID` — выбранная область в режиме Streets.

## Форматы файлов карты

Все числа — младший байт первым, координаты — целые миллионные доли градуса (≈ 10 см).

- `it-index.json` — все области: страна (2), регионы (4), провинции (6), коммуны (8), кварталы (10).
  У каждой: номер OSM, название, родитель, длина улиц в метрах, число улиц с названием.
  У страны, регионов и провинций — упрощённый контур (~200 м). У регионов — имя и размер файла.
- `region-<номер>.vpkg` — «VPKG»: оглавление и сжатые (DEFLATE) записи:
  - вид 0 — границы коммун и кварталов региона (формат «VARE»);
  - вид 1 — улицы одной коммуны (формат «VSTR» версии 2).
- «VSTR» — названия улиц и линии: номер OSM, название, тип дороги, точки
  (в версии 2 — разницей от предыдущей точки). Читает `StreetsCodec` (Streets.swift).
- «VARE» — области: номер, родитель, уровень, название, кольца контура. Читает `AreasCodec` (MapData.swift).

Список типов дорог (`KINDS` в скрипте и `StreetWay.kinds` в Swift) должен совпадать.
Поменяли формат — меняем номер версии и там, и там.

## Код приложения

| Файл | Что внутри |
|---|---|
| `viisionApp.swift`, `ContentView.swift` | запуск; карта, переключатель режимов, панель снизу |
| `Track.swift`, `GPXReader.swift` | точка, поездка, чтение GPX |
| `TrackAnalyzer.swift` | велосипед / пешком / транспорт / метро / остановки / без GPS |
| `LineSimplifier.swift` | упрощение линий (Дуглас — Пекер) |
| `TrackStore.swift` | список поездок, импорт, удаление |
| `TrackNames.swift` | автоназвания и переименование |
| `Track+Map.swift` | всё про карту Apple для поездок |
| `ActivitiesPanel.swift`, `TrackDetails.swift` | режим Activities: список и подробности поездки |
| `MapData.swift` | общий файл страны, файлы регионов, скачивание |
| `Streets.swift` | улицы коммуны (VSTR) |
| `Regions.swift` | области, «точка внутри», поездки по областям, контуры для карты |
| `StreetCoverage.swift` | проценты улиц |
| `AreaStore.swift` | режим Streets: всё вместе, порядок работы |
| `Areas+Map.swift` | всё про карту Apple для областей |
| `AreasPanel.swift` | режим Streets: панель |

Engine (всё без экранов) помечено `nonisolated` и работает в фоне.
MapKit — только в `ContentView`, `Track+Map`, `Areas+Map`, `TrackNames`: при смене карт переписываются они.

## Как работаем

1. План шага → согласие → Claude присылает файлы целиком.
2. Файлы — в `~/viision/viision`, сборка на iPhone, проверка.
3. Коммит в GitHub Desktop (`feat: …`, `fix: …`, по-английски) и **Push origin**.
4. Данные карты обновляются сами раз в месяц. Вручную: viision-data → Actions → Build map data → Run workflow.

## Чего пока нет

- Обновление уже скачанных регионов, когда на GitHub появились новые данные.
- Другие страны (тот же скрипт, другой файл Geofabrik и код страны).
- MapLibre и свой источник карты.
- Распространение кроме Xcode (TestFlight / App Store — платный аккаунт разработчика).
- Резервная копия поездок и названий.
