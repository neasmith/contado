# Иконка Contado: из картинки tools/icon-source.png — три PNG 1024×1024 для iOS:
# обычная, тёмная (тёмный фон, тёмно-зелёный чуть светлее, чтобы читался) и «окрашенная»
# (светло-серые линии на чёрном — цвет кладёт сама iOS).
# Запуск из папки проекта: python3 tools/make_icon.py — файлы сразу ложатся в AppIcon.appiconset.
import os

import numpy as np
from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "..", "Contado", "Assets.xcassets", "AppIcon.appiconset")

source = Image.open(os.path.join(HERE, "icon-source.png")).convert("RGB").resize((1024, 1024), Image.LANCZOS)
pixels = np.asarray(source).astype(float) / 255

# Фон — цвет углов. Насколько пиксель «линия», а не фон: по расстоянию от цвета фона.
corners = np.concatenate([pixels[:40, :40].reshape(-1, 3), pixels[-40:, -40:].reshape(-1, 3)])
background = np.median(corners, axis=0)
distance = np.linalg.norm(pixels - background, axis=2)
alpha = np.clip((distance - 0.04) / 0.18, 0, 1)[..., None]
# Цвет линии без примеси фона: на краях пиксель — смесь линии и крема.
ink = np.clip((pixels - (1 - alpha) * background) / np.maximum(alpha, 1e-3), 0, 1)


def save(image, name):
    Image.fromarray((np.clip(image, 0, 1) * 255).round().astype(np.uint8)).save(os.path.join(OUT, name))


save(pixels, "icon-light.png")

# Тёмная: самые тёмные цвета поднимаем до 62 % яркости, фон — как у тёмных панелей iOS.
value = ink.max(axis=2, keepdims=True)
lighter = ink * (np.maximum(value, 0.62) / np.maximum(value, 1e-3))
save(alpha * lighter + (1 - alpha) * np.array([28, 28, 30]) / 255, "icon-dark.png")

# «Окрашенная»: светло-серые линии на чёрном.
save(np.repeat(alpha * 225 / 255, 3, axis=2), "icon-tinted.png")
