# Иконка-заглушка viision: линия поездки на фоне карты (светлая, тёмная и «тонированная» для iOS).
# Запуск: python3 tools/make_icon.py — три PNG 1024×1024 появятся в текущей папке;
# их место — viision/Assets.xcassets/AppIcon.appiconset. Настоящая иконка — потом.
# Рисуем в 4 раза крупнее и уменьшаем — края гладкие.
from PIL import Image, ImageDraw

S = 4096
POINTS = [(0.20, 0.80), (0.30, 0.62), (0.46, 0.66), (0.55, 0.50), (0.46, 0.34), (0.62, 0.24), (0.80, 0.30)]


def spline(points, steps=40):
    """Кривая Катмулла — Рома через точки."""
    pts = [points[0]] + points + [points[-1]]
    out = []
    for i in range(1, len(pts) - 2):
        p0, p1, p2, p3 = pts[i - 1], pts[i], pts[i + 1], pts[i + 2]
        for k in range(steps):
            t = k / steps
            t2, t3 = t * t, t * t * t
            out.append(tuple(0.5 * ((2 * p1[j]) + (-p0[j] + p2[j]) * t + (2 * p0[j] - 5 * p1[j] + 4 * p2[j] - p3[j]) * t2
                                    + (-p0[j] + 3 * p1[j] - 3 * p2[j] + p3[j]) * t3) for j in range(2)))
    out.append(points[-1])
    return [(x * S, y * S) for x, y in out]


def draw(background, line, start, end, path):
    image = Image.new("RGB", (S, S), background)
    d = ImageDraw.Draw(image)
    curve = spline(POINTS)
    width = int(S * 0.085)
    d.line(curve, fill=line, width=width)
    r = width / 2
    for x, y in curve:                       # круглые изгибы
        d.ellipse([x - r, y - r, x + r, y + r], fill=line)
    for (x, y), color in [(curve[0], start), (curve[-1], end)]:
        R = width * 0.95
        d.ellipse([x - R, y - R, x + R, y + R], fill=line)
        R2 = width * 0.5
        d.ellipse([x - R2, y - R2, x + R2, y + R2], fill=color)
    image.resize((1024, 1024), Image.LANCZOS).save(path)


blue = (0, 110, 255)
draw((243, 239, 232), blue, (255, 255, 255), (255, 255, 255), "icon-light.png")
draw((28, 28, 30), (40, 135, 255), (28, 28, 30), (28, 28, 30), "icon-dark.png")
draw((0, 0, 0), (225, 225, 225), (0, 0, 0), (0, 0, 0), "icon-tinted.png")
