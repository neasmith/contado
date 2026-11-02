#!/usr/bin/env python3
"""
Фабрика данных для режима Streets.

Берёт сырой ответ Overpass (JSON с границами и улицами провинции) и делает файлы,
которые кладутся внутрь приложения:
  <prefix>-areas.json      — границы: провинция, коммуны, кварталы (формат Region в Swift)
  streets-<id>.bin         — улицы одной коммуны в двоичном формате (читает StreetsFile в Swift)

Запуск:  python3 make_osm_data.py bologna-province.json OSM bologna
Нужен только обычный Python 3, без дополнительных библиотек.

Двоичный формат streets-<id>.bin (все числа little-endian):
  "VSTR"                      4 байта — метка формата
  version      UInt32         сейчас 1
  nameCount    UInt32
  nameCount раз:  length UInt16, затем length байт UTF-8
  wayCount     UInt32
  wayCount раз:
     id         Int64          номер линии в OSM
     nameIndex  Int32          номер названия, −1 — без названия
     kind       UInt8          номер типа дороги в списке KINDS
     pointCount UInt32
     pointCount раз: lat Int32, lon Int32  (градусы × 1 000 000)
"""
import json
import os
import struct
import sys

VERSION = 1

# Порядок важен: тот же список — StreetWay.kinds в Swift.
KINDS = [
    "residential", "living_street", "pedestrian", "unclassified", "road",
    "tertiary", "tertiary_link", "secondary", "secondary_link", "primary", "primary_link",
    "service", "footway", "cycleway", "path", "track",
]
BAD_SERVICE = {"driveway", "parking_aisle", "drive-through", "fuel", "emergency_access"}
BAD_FOOTWAY = {"sidewalk", "crossing", "traffic_island"}
BAD_ACCESS = {"private", "no", "customers", "emergency", "delivery", "permit"}


def keep(tags):
    """Какие линии считаем улицами — те же правила, что в прототипе."""
    highway = tags.get("highway")
    if highway not in KINDS:
        return False
    if tags.get("area") == "yes" or tags.get("indoor") == "yes":
        return False
    if tags.get("access") in BAD_ACCESS:
        return False
    if highway == "service" and tags.get("service") in BAD_SERVICE:
        return False
    if highway == "footway" and tags.get("footway") in BAD_FOOTWAY:
        return False
    return True


# ---------- геометрия (то же, что в Swift: Regions.swift) ----------

def assemble_rings(ways):
    """Склеиваем куски границы в замкнутые контуры."""
    pool = [w for w in ways if len(w) >= 2]
    rings = []
    while pool:
        ring = pool.pop()
        while ring[0] != ring[-1]:
            end = ring[-1]
            k = next((i for i, w in enumerate(pool) if w[0] == end or w[-1] == end), None)
            if k is None:
                break
            nxt = pool.pop(k)
            piece = nxt if nxt[0] == end else nxt[::-1]
            ring = ring + piece[1:]
        if ring[0] == ring[-1] and len(ring) >= 4:
            rings.append(ring)
    return rings


def interior_point(rings):
    """Точка гарантированно внутри: середина самого широкого участка на средней широте."""
    def span(r):
        lats = [p[0] for p in r]
        return max(lats) - min(lats)
    main = max(rings, key=span)
    lats = [p[0] for p in main]
    lat = (min(lats) + max(lats)) / 2 + 1e-9
    crossings = []
    for r in rings:
        for (a_lat, a_lon), (b_lat, b_lon) in zip(r, r[1:]):
            if (a_lat > lat) != (b_lat > lat):
                crossings.append(a_lon + (lat - a_lat) / (b_lat - a_lat) * (b_lon - a_lon))
    crossings.sort()
    best, width = (lat, main[0][1]), -1
    for i in range(0, len(crossings) - 1, 2):
        w = crossings[i + 1] - crossings[i]
        if w > width:
            width, best = w, (lat, (crossings[i] + crossings[i + 1]) / 2)
    return best


class Shape:
    """«Точка внутри» лучом, с разбивкой границы на горизонтальные полосы."""

    def __init__(self, rings, strips=256):
        pts = [p for r in rings for p in r]
        self.min_lat = min(p[0] for p in pts)
        self.max_lat = max(p[0] for p in pts)
        self.min_lon = min(p[1] for p in pts)
        self.max_lon = max(p[1] for p in pts)
        self.n = strips
        self.h = max((self.max_lat - self.min_lat) / strips, 1e-9)
        self.strips = [[] for _ in range(strips)]
        for r in rings:
            for a, b in zip(r, r[1:]):
                for s in range(self.strip(min(a[0], b[0])), self.strip(max(a[0], b[0])) + 1):
                    self.strips[s].append((a[0], a[1], b[0], b[1]))

    def strip(self, lat):
        return min(self.n - 1, max(0, int((lat - self.min_lat) / self.h)))

    def contains(self, lat, lon):
        if not (self.min_lat <= lat <= self.max_lat and self.min_lon <= lon <= self.max_lon):
            return False
        inside = False
        for a_lat, a_lon, b_lat, b_lon in self.strips[self.strip(lat)]:
            if (a_lat > lat) != (b_lat > lat):
                if lon < a_lon + (lat - a_lat) / (b_lat - a_lat) * (b_lon - a_lon):
                    inside = not inside
        return inside


# ---------- сборка ----------

def build_regions(relations):
    allr = []
    for rel in relations:
        tags = rel.get("tags", {})
        name, level = tags.get("name"), tags.get("admin_level")
        if not name or not (level or "").isdigit():
            continue
        ways = [[(p["lat"], p["lon"]) for p in m["geometry"]]
                for m in rel.get("members", []) if m["type"] == "way" and m.get("geometry")]
        rings = assemble_rings(ways)
        if rings:
            allr.append({"id": rel["id"], "name": name, "level": int(level), "parentID": None, "rings": rings})

    province = next(r for r in allr if r["level"] == 6)
    pshape = Shape(province["rings"])
    result, comuni = [province], []
    for r in allr:
        if r["level"] != 8:
            continue
        lat, lon = interior_point(r["rings"])
        if pshape.contains(lat, lon):
            r["parentID"] = province["id"]
            comuni.append((r, Shape(r["rings"])))
            result.append(r)
    for r in allr:
        if r["level"] != 10:
            continue
        lat, lon = interior_point(r["rings"])
        parent = next((c for c, s in comuni if s.contains(lat, lon)), None)
        if parent:
            r["parentID"] = parent["id"]
            result.append(r)
    return province, comuni, result


def write_streets(path, ways):
    names, name_index = [], {}
    for w in ways:
        n = w["name"]
        if n is not None and n not in name_index:
            name_index[n] = len(names)
            names.append(n)
    out = bytearray(b"VSTR")
    out += struct.pack("<II", VERSION, len(names))
    for n in names:
        raw = n.encode("utf-8")
        out += struct.pack("<H", len(raw)) + raw
    out += struct.pack("<I", len(ways))
    for w in ways:
        idx = name_index[w["name"]] if w["name"] is not None else -1
        out += struct.pack("<qiBI", w["id"], idx, KINDS.index(w["kind"]), len(w["points"]))
        for lat, lon in w["points"]:
            out += struct.pack("<ii", round(lat * 1_000_000), round(lon * 1_000_000))
    with open(path, "wb") as f:
        f.write(out)
    return len(out)


def read_streets(path):
    """Читаем файл обратно — для проверки (так же, как Swift)."""
    data = open(path, "rb").read()
    assert data[:4] == b"VSTR"
    version, name_count = struct.unpack_from("<II", data, 4)
    off = 12
    names = []
    for _ in range(name_count):
        (length,) = struct.unpack_from("<H", data, off)
        off += 2
        names.append(data[off:off + length].decode("utf-8"))
        off += length
    (way_count,) = struct.unpack_from("<I", data, off)
    off += 4
    ways = []
    for _ in range(way_count):
        wid, idx, kind, count = struct.unpack_from("<qiBI", data, off)
        off += 17
        pts = struct.unpack_from("<%di" % (2 * count), data, off)
        off += 8 * count
        ways.append({"id": wid, "name": names[idx] if idx >= 0 else None, "kind": KINDS[kind],
                     "points": [(pts[i] / 1e6, pts[i + 1] / 1e6) for i in range(0, len(pts), 2)]})
    assert off == len(data)
    return ways


def main():
    source, out_dir, prefix = sys.argv[1], sys.argv[2], sys.argv[3]
    os.makedirs(out_dir, exist_ok=True)
    answer = json.load(open(source))
    if "remark" in answer:
        print("Overpass remark:", answer["remark"])
    elements = answer["elements"]

    province, comuni, regions = build_regions([e for e in elements if e["type"] == "relation"])
    print(f"province {province['name']}: {len(comuni)} municipalities, "
          f"{sum(1 for r in regions if r['level'] == 10)} districts")
    areas = [{"id": r["id"], "name": r["name"], "level": r["level"], "parentID": r["parentID"],
              "rings": [[{"lat": lat, "lon": lon} for lat, lon in ring] for ring in r["rings"]]}
             for r in regions]
    areas_path = os.path.join(out_dir, f"{prefix}-areas.json")
    with open(areas_path, "w") as f:
        json.dump(areas, f, separators=(",", ":"))
    print(f"{areas_path}: {os.path.getsize(areas_path) / 1e6:.1f} MB")

    ways = []
    for e in elements:
        if e["type"] == "way" and e.get("geometry") and len(e["geometry"]) >= 2 and keep(e.get("tags", {})):
            ways.append({"id": e["id"], "name": e["tags"].get("name"), "kind": e["tags"]["highway"],
                         "points": [(p["lat"], p["lon"]) for p in e["geometry"]]})
    print(f"streets kept: {len(ways)} ways, {sum(len(w['points']) for w in ways)} points")

    # Линия идёт в файл коммуны, если хоть одна её точка (или середина отрезка) внутри коммуны.
    # Линии на границе попадают в обе коммуны; приложение потом делит их по серединам кусочков.
    per_comune = {c["id"]: [] for c, _ in comuni}
    for w in ways:
        pts = w["points"]
        test = pts + [((a[0] + b[0]) / 2, (a[1] + b[1]) / 2) for a, b in zip(pts, pts[1:])]
        for c, shape in comuni:
            if any(shape.contains(lat, lon) for lat, lon in test):
                per_comune[c["id"]].append(w)

    total = 0
    for c, _ in comuni:
        path = os.path.join(out_dir, f"streets-{c['id']}.bin")
        size = write_streets(path, per_comune[c["id"]])
        back = read_streets(path)
        assert len(back) == len(per_comune[c["id"]])
        total += size
    print(f"{len(comuni)} street files, {total / 1e6:.1f} MB in total")


if __name__ == "__main__":
    main()
