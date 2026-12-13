"""Original low-resolution alpine background. Render once and scale without filtering."""

from math import sin, sqrt
from random import Random
from functools import lru_cache
from PyQt5.QtCore import QPoint, Qt
from PyQt5.QtGui import QColor, QImage, QPainter, QPolygon


@lru_cache(None)
def color(hexcode):
    return QColor("#" + hexcode)


def mix(a, b, t):
    return QColor(
        *(round(u + (v - u) * t) for u, v in zip(color(a).getRgb()[:3], color(b).getRgb()[:3]))
    )


@lru_cache(1)
def landscape():
    W, H = 560, 320
    rng = Random(21)
    rand = rng.randint
    image = QImage(W, H, QImage.Format_RGB32)
    p = QPainter(image)
    p.setPen(Qt.NoPen)

    def rect(x, y, w, h, c):
        p.fillRect(int(x), int(y), int(w), int(h), color(c) if isinstance(c, str) else c)

    def poly(points, c):
        p.setBrush(color(c))
        p.drawPolygon(QPolygon([QPoint(int(x), int(y)) for x, y in points]))

    def grad(y0, y1, c, d):
        for y in range(y0, y1):
            rect(0, y, W, 1, mix(c, d, round(22 * (y - y0) / (y1 - y0)) / 22))

    def disc(x, y, r, c):
        for j in range(-r, r + 1):
            w = round(sqrt(r * r - j * j))
            rect(x - w, y + j, 2 * w + 1, 1, c)

    def cloud(x, y, w):
        # Three sunlit layers give the banks a stepped outline.
        lumps = [(x + rand(0, w), rand(3, max(4, w // 8))) for _ in range(14)]
        for j, (xx, r) in enumerate(lumps):
            r = int(r * (1.5 if j in (2, 7, 9) else 1))
            disc(xx, y - r // 2, r, "fffadf")
            rect(xx - r, y, 2 * r, 3, "fffadf")
        for xx, r in lumps:
            rect(xx - r + 2, y - r // 3 + 1, r * 2, 3 + r // 3, "d4f3ea")
        for i in range(7):
            rect(x + rand(-16, w), y + rand(4, 9), rand(5, w // 2), 1, "fffadf")

    grad(0, 176, "59bada", "d4f5e7")
    for i in range(65):
        x, y = rand(-20, W), rand(4, 108)
        rect(x, y, rand(3, 62), 1, mix("8cd8e5", "d6f1e8", y / 140))
    disc(107, 64, 30, "b5e7e5")
    disc(107, 64, 26, "fff6cc")
    disc(107, 64, 23, "ffde82")
    for i in range(4):
        rect(74 + i * 3, 70 + i * 4, rand(30, 61), 1, "fff7cb")
    for c in [
        (-22, 65, 68),
        (138, 83, 64),
        (362, 54, 45),
        (497, 47, 83),
        (25, 121, 101),
        (182, 139, 170),
        (407, 126, 100),
        (6, 30, 19),
        (445, 23, 31),
    ]:
        cloud(*c)
    for x, y in [(145, 50), (157, 44), (161, 54), (402, 82), (414, 77), (393, 91)]:
        for i in range(-3, 4):
            rect(x + i, y - abs(i) // 2, 1, 1, "386b7f")

    def ridge(controls, jitter=2):
        values = []
        for (x1, y1), (x2, y2) in zip(controls, controls[1:]):
            for x in range(x1, x2):
                z = (x - x1) / (x2 - x1)
                values.append(
                    round(
                        y1
                        + z * (y2 - y1)
                        + jitter * (sin(x * 0.49) + 0.5 * sin(x * 0.19) + 0.4 * sin(x * 1.78))
                    )
                )
        return values

    far = ridge(
        [
            (0, 104),
            (40, 118),
            (73, 89),
            (89, 101),
            (99, 97),
            (137, 126),
            (171, 84),
            (191, 103),
            (204, 94),
            (279, 143),
            (362, 128),
            (384, 110),
            (395, 116),
            (437, 80),
            (474, 122),
            (511, 109),
            (537, 79),
            (560, 104),
        ]
    )
    for x, y in enumerate(far):
        rect(x, y, 1, 230 - y, "86c3d1")
        rect(x, y, 1, max(2, (115 - y) * 0.53 + rand(-2, 3)), "e0f5ee")

    # Asymmetric faces, broken snow caps, descending ridgelines.
    def peak(x, y, r, light, shadow):
        ux = x - r
        pts = [
            (ux, y + r),
            (x - r * 0.47, y + r * 0.40),
            (x - r * 0.35, y + r * 0.33),
            (x - r * 0.31, y + r * 0.21),
            (x - r * 0.17, y + r * 0.17),
            (x - 2, y),
            (x + 3, y),
            (x + r * 0.14, y + r * 0.135),
            (x + r * 0.27, y + r * 0.18),
            (x + r * 0.54, y + r * 0.44),
            (x + r * 0.60, y + r * 0.44),
            (x + r, y + r),
        ]
        edge = ridge([(int(a), int(b)) for a, b in pts], 1.4)
        for i, top in enumerate(edge):
            xx = ux + i
            rect(xx, top, 1, 235 - top, light if xx < x else shadow)

        def facet(coords, c):
            poly([(x + a * r, y + b * r) for a, b in coords], c)

        facet(
            [
                (-0.02, 0.03),
                (0.06, 0.18),
                (-0.1, 0.36),
                (-0.25, 0.73),
                (-0.4, 0.79),
                (-0.51, 0.90),
                (-0.17, 0.43),
                (-0.3, 0.53),
            ],
            shadow,
        )
        facet([(-0.24, 0.28), (-0.71, 0.8), (-0.56, 0.55), (-0.62, 0.58), (-0.27, 0.28)], shadow)
        facet([(0.14, 0.19), (0.57, 0.65), (0.39, 0.53), (0.42, 0.66), (0.26, 0.38)], light)
        facet([(0.51, 0.46), (0.74, 0.82), (0.63, 0.7), (0.62, 0.76), (0.48, 0.55)], light)
        for i, top in enumerate(edge):
            xx = ux + i
            a = (xx - x) / r
            base = y + r * (0.245 + 0.07 * sin(25 * a) + 0.047 * sin(48 * a) + 0.038 * sin(a * 77))
            if a < 0:
                base += 3
            high = round(base + rand(-1, 1))
            if high > top:
                rect(xx, top, 1, high - top, "fffde9" if xx <= x else "b2e3e7")
            if top < y + r * 0.36 and xx < x:
                rect(xx, top, 1, 3, "fffde9")
        facet([(0, 0.02), (0.045, 0.19), (-0.08, 0.27)], "c8edef")
        facet([(0.08, 0.13), (0.24, 0.25), (0.31, 0.36)], "e5f8ef")
        for i in range(36):
            a = rand(-43, 40) / 100
            h = int(y + r * (abs(a) * 0.5 + 0.34)) + rand(0, 12)
            rect(x + a * r, h, rand(1, 3), 1, "88c2ce")

    peak(28, 93, 117, "75b3c8", "559bb7")
    peak(127, 111, 112, "80bfd0", "589fb8")
    peak(503, 106, 116, "6faec6", "538fb0")
    peak(458, 69, 156, "6aafc5", "478da9")
    near = ridge(
        [
            (0, 126),
            (63, 158),
            (93, 146),
            (152, 175),
            (214, 154),
            (315, 188),
            (420, 174),
            (484, 144),
            (526, 159),
            (560, 122),
        ],
        2,
    )
    for x, y in enumerate(near):
        rect(x, y, 1, 219 - y, "4f9dac")
        if x % 3 == 0:
            rect(x - 1, y + 4, rand(2, 8), 1, "6fbac1")

    def fir(x, base, h, c, accent=None):
        rect(x - 1, base - h, 2, h, c)
        for i in range(2, h - 2):
            spread = max(1, int((i * 0.237) * (1 - ((h - i) % max(3, h // 6)) / (h / 3))))
            w = spread + rand(0, 1)
            rect(x - w, base - h + i, w + spread + 1, 1, c)
            if accent and i % 4 == 0:
                rect(x - w, base - h + i, max(1, w // 2), 1, accent)

    for b, t, col in [(172, 36, "338894"), (198, 46, "256e78")]:
        for x in range(W):
            base = int(
                b
                - t * 0.67 * (abs(x - W * 0.5) / (W * 0.5)) ** 1.5
                + 4 * sin(x * 0.05)
                + 7 * sin(x * 0.021)
            )
            rect(x, base, 1, 222 - base, col)
            if x % 3 == 1:
                fir(x, base + 2, rand(5, t // 2), col)
    grad(208, 320, "6bcec6", "248b9e")
    for j in range(250):
        x = rand(0, W)
        y = rand(208, 303)
        rect(x, y, rand(3, 24), 1, rng.choice(["8ce0cb", "54bdb9", "b7eee0"]))
    for i in range(40):
        rect(95 + rand(-27, 29), rand(209, 272), rand(3, 28), 1, "ffefb4")
    for x in range(W):
        d = min(x, W - 1 - x)
        if d < 97:
            b = int(214 - d * 0.055 + 2 * sin(x * 0.04))
            rect(x, 205, 1, b - 205, "195e65")
            if d % 4 == 0:
                fir(x, 207, rand(5, 24), "195e65")
    for x in (0, 12, 22, 40, 516, 535, 545, 555, 561):
        fir(x, 252, rand(63, 122), "153f4c", "2b6a69")

    def rock(x, y, r):
        poly(
            [
                (x - r, y),
                (x - r + 3, y - r * 0.55),
                (x + 1, y - r * 0.8),
                (x + r - 1, y - r * 0.46),
                (x + r + 1, y),
            ],
            "23434d",
        )
        rect(x - r * 0.6, y - r * 0.58, r, 2, "62908a")

    for x in (52, 542, 38, 483):
        rock(x, 245, rand(6, 14))
    ground = ridge(
        [
            (0, 236),
            (41, 250),
            (77, 248),
            (120, 261),
            (149, 288),
            (230, 304),
            (293, 307),
            (396, 293),
            (433, 270),
            (467, 263),
            (502, 239),
            (560, 242),
        ],
        1.25,
    )
    for x, y in enumerate(ground):
        rect(x, y, 1, H - y, "286b56")
        rect(x, y, 1, 23 + int(3 * sin(x * 0.12)) + rand(-2, 3), "529e5a")
        rect(x, y, 1, 10 + rand(-2, 2), "8bc957")
        rect(x, y, 1, 3, "d4e56b")
        if rand(1, 5) == 1:
            rect(x, y - rand(1, 4), 1, 4, "a7d751")
    for i in range(840):
        x = rand(0, W - 1)
        y = ground[x] + rand(2, 67)
        rect(x, y, rand(1, 5), rand(1, 2), rng.choice(["155449", "448c55", "78b94e", "206457"]))
    for i in range(90):
        x = rand(0, W - 1)
        y = ground[x] + rand(1, 45)
        rect(x, y, 1, 4, "225950")
        c = rng.choice(["fff7d1", "ffcc4d", "ff8757"])
        rect(x - 1, y - 1, 3, 2, c)
        rect(x, y - 2, 1, 3, c)
        rect(x, y - 1, 1, 1, "fc9840")
    for x in (8, 32, 514, 546, 558):
        fir(x, ground[x] + 23, rand(90, 165), "113946", "2e685d")
    for x in (36, 64, 147, 438, 523):
        rock(x, ground[x] + rand(10, 34), rand(5, 13))
    # A summit marker on the right shore.
    rect(481, 206, 3, 53, "183948")
    rect(481, 205, 1, 52, "fff5c9")
    rect(480, 203, 5, 4, "203c48")
    rect(481, 203, 3, 2, "fff6a1")
    poly(
        [
            (484, 207),
            (495, 205),
            (505, 209),
            (514, 207),
            (509, 214),
            (514, 220),
            (504, 222),
            (494, 218),
            (484, 220),
        ],
        "953835",
    )
    poly(
        [
            (484, 207),
            (495, 205),
            (505, 209),
            (514, 207),
            (509, 213),
            (513, 217),
            (504, 219),
            (494, 215),
            (484, 217),
        ],
        "ff6944",
    )
    rect(486, 208, 7, 2, "ffbe65")
    p.end()
    return image
