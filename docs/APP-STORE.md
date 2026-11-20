# Contado — страница в App Store

Тексты для App Store Connect (по-английски, сухо). В скобках — ограничение по длине.

## Основное

- **Name** (30): `Contado`. Если имя занято — `Contado: Ride Map`.
- **Subtitle** (30): `All your rides on one map`
- **Category**: Health & Fitness, вторая — Navigation.
- **Age rating**: 4+ (во всех вопросах анкеты — None / No).
- **Copyright**: `2026 neasmith`
- **Privacy Policy URL**: https://github.com/neasmith/contado/blob/main/PRIVACY.md
- **Support URL**: https://github.com/neasmith/contado/issues
- **App Privacy** (анкета о данных): **Data Not Collected**.

Обе ссылки работают, только когда репозиторий `neasmith/contado` открытый.

## Promotional Text (170)

```
Record rides or import GPX files. See every ride on one map and the municipalities, regions and countries you have been to.
```

## Description (4000)

```
Contado shows all your rides on one map and the places you have been to.

Record a ride in the app, or import GPX files from other apps: tap +, or open a GPX file and choose Share → Contado.

Each ride is split into cycling, walking, bus or car, metro or train, stops and GPS gaps. GPS gaps are filled with a route along roads, and you can change the route on the map. You can also change the type of a part of a ride, mark a part with bad GPS, or trim the start or the end. The original GPX file is never changed.

Places shows the municipalities, provinces, regions and countries you have visited. Download the countries you need; the borders come from OpenStreetMap.

Calendar shows any month or year: distance by bike and on foot, moving time, elevation gain and new municipalities.

Privacy: your rides stay on your iPhone. No account, no analytics, no tracking. Location is used only while you record a ride.
```

## Keywords (100)

```
gpx,cycling,bike,ride,walk,map,tracker,route,record,gps,municipality,region,atlas,places,travel
```

Названия других приложений (Komoot, Strava) в ключевые слова ставить нельзя — правило App Store 2.3.7.

## Notes for the reviewer (App Review Information → Notes)

```
No account is needed.

To test recording: tap Record, walk for a minute, tap Stop, then Save ride.
To test import: open any .gpx file on the iPhone and choose Share → Contado, or tap + in Activities.
Places → Add country downloads country borders (for example Italy) to show visited municipalities.

Background location ("location" background mode) is used only while a recording runs, so the ride keeps recording with the screen off. When no recording runs, the app does not use location.
```

Пример GPX для проверяющих (ссылка в заметке) — добавить позже; это не должна быть личная поездка.

## Скриншоты

App Store требует скриншоты экрана 6,9″ (1320 × 2868) — iPhone 16/17 Pro Max. Если своего такого
телефона нет — снять в симуляторе iPhone 17 Pro Max в Xcode (Cmd+S сохраняет снимок).
Хватит 3–5: карта со всеми поездками, поездка с куском «без GPS», календарь, Places, запись.
