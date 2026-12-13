"""Paint helpers. Only the framebuffer determines covered, revealed and flagged cells."""

from functools import lru_cache
from pathlib import Path
import sys

from PyQt5.QtCore import Qt, QRectF, QPointF
from PyQt5.QtGui import QFont, QFontDatabase, QImage, QPainter, QPen, QPolygonF

from landscape import color
from sprites import icon, FLAG, MINE

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from fb2png import load_font_from_rtl, PAL

INK = "123342"
MUTED = "4f6d6b"
PAPER = "fff7e0"
GOLD = "ffcb50"
TEAL = "167461"
FACE = "Microsoft YaHei UI"
MONO = "Consolas"


def prepare_fonts():
    # Some offscreen Qt builds start with an empty system font database.
    fonts = QFontDatabase()
    if not fonts.families():
        for name in ["msyh.ttc", "msyhbd.ttc", "consola.ttf", "consolab.ttf", "segoeuib.ttf"]:
            fonts.addApplicationFont("C:/Windows/Fonts/" + name)


@lru_cache(96)
def font(size, bold=False, family=FACE):
    f = QFont(family)
    f.setPixelSize(size)
    f.setBold(bold)
    f.setHintingPreference(QFont.PreferNoHinting)
    return f


def label(p, text, x, y, size=16, c=INK, bold=False, align="left", family=FACE):
    p.setFont(font(size, bold, family))
    p.setPen(color(c))
    bounds = QRectF(x if align == "left" else x - (500 if align == "center" else 1000), y - 30, 1000, 60)
    flags = {"left": Qt.AlignLeft, "right": Qt.AlignRight, "center": Qt.AlignHCenter}
    p.drawText(bounds, Qt.AlignVCenter | flags[align] | Qt.TextSingleLine, str(text))


def rect(p, x, y, w, h, c):
    p.fillRect(QRectF(x, y, w, h), color(c))


def line(p, x, y, x2, y2, c, width=2):
    p.setPen(QPen(color(c), width, Qt.SolidLine, Qt.RoundCap, Qt.RoundJoin))
    p.drawLine(QPointF(x, y), QPointF(x2, y2))


def box(p, x, y, w, h, fill, edge=INK, stroke=2, corner=7):
    """Chamfered corners, with the border kept inside the requested bounds."""

    def shape(x, y, w, h, k, c):
        a, b = x + w, y + h
        points = [
            (x + k, y),
            (a - k, y),
            (a, y + k),
            (a, b - k),
            (a - k, b),
            (x + k, b),
            (x, b - k),
            (x, y + k),
        ]
        p.setPen(Qt.NoPen)
        p.setBrush(color(c))
        p.drawPolygon(QPolygonF([QPointF(*pair) for pair in points]))

    if stroke:
        shape(x, y, w, h, corner, edge)
    shape(x + stroke, y + stroke, w - 2 * stroke, h - 2 * stroke, max(0, corner - stroke * 0.6), fill)


def panel(p, x, y, w, h):
    box(p, x + 3, y + 8, w, h, "5510212c", stroke=0, corner=14)
    box(p, x, y, w, h + 5, "b89d74", stroke=4, corner=12)
    box(p, x + 4, y + 4, w - 8, h - 8, PAPER, stroke=0, corner=10)
    rect(p, x + 14, y + 4, w - 28, 3, "ffffff")


def mouse_icon(p, x, y, right=False):
    box(p, x - 9, y - 12, 18, 24, "fff5dd", INK, 2, 6)
    rect(p, x + (1 if right else -7), y - 8, 6, 7, "ff7547" if right else "22ac85")
    rect(p, x - 7, y - 1, 14, 2, INK)
    rect(p, x - 1, y - 10, 2, 10, INK)


def play_triangle(p, x, y, c=INK):
    p.setPen(Qt.NoPen)
    p.setBrush(color(c))
    p.drawPolygon(QPolygonF([QPointF(x - 6, y - 9), QPointF(x + 8, y), QPointF(x - 6, y + 9)]))


def expand_icon(p, cx, cy, c, contract=False, size=9):
    for a in [1, -1]:
        for b in [1, -1]:
            x, y = cx + a * size, cy + b * size
            if contract:
                x, y = x - 6 * a, y - 6 * b
                a, b = -a, -b
            line(p, x, y, x - 6 * a, y, c)
            line(p, x, y, x, y - 6 * b, c)


def bars(p, x, y, n):
    for i in range(3):
        h = 9 + 6 * i
        c = ("239b70", "e99b27", "ed633e")[n] if i <= n else "cbd3c1"
        rect(p, x + i * 8, y + 10 - h, 6, h, c)


def primary(p, x, y, w, h, title, hot=False, down=False, disabled=False, play=False):
    d = 3 if down else 0
    fill = "e8ddc1" if disabled else "ffd867" if hot else GOLD
    box(p, x, y + d, w, h - d, "d8c9a9" if disabled else "ce762f", stroke=3, corner=8)
    box(p, x + 3, y + d + 3, w - 6, h - 11 - d, fill, stroke=0, corner=5)
    rect(p, x + 8, y + d + 3, w - 16, 3, "fff1af" if not disabled else "fff5dd")
    if play:
        play_triangle(p, x + w / 2 - 58, y + h / 2 - 2 + d)
    label(p, title, x + w / 2 + (11 if play else 0), y + h / 2 - 3 + d, 20, INK, True, "center")


# Thick 7x9 numerals sized for the entire range of board cell sizes.
DIGITS = (
    (),
    (12, 28, 60, 12, 12, 12, 12, 12, 63),
    (62, 127, 99, 3, 14, 56, 96, 127, 127),
    (62, 127, 99, 3, 30, 3, 99, 127, 62),
    (6, 14, 30, 54, 102, 127, 127, 6, 6),
    (127, 127, 96, 126, 63, 3, 99, 127, 62),
    (30, 62, 96, 126, 127, 99, 99, 127, 62),
    (127, 127, 3, 6, 12, 24, 24, 24, 24),
    (62, 127, 99, 99, 62, 99, 99, 127, 62),
)
NUM_COLOR = (INK, "2462bf", "09765a", "cf4330", "5f48a8", "983847", "137788", "27394d", "726451")


@lru_cache(256)
def tile(v, checker, hot=False, pressed=False):
    img = QImage(32, 32, QImage.Format_RGB32)
    p = QPainter(img)
    if v in (9, 10):
        fill = ("66bb88", "73c68c")[checker]
        shadow = ("379572", "42a075")[checker]
        light = ("95d698", "a7e29f")[checker]
        if hot:
            fill, shadow, light = "a4e390", "69b471", "d1f69e"
        rect(p, 0, 0, 32, 32, "265d54")
        rect(p, 0, 0, 31, 31, shadow)
        rect(p, 0, 0, 31, 28, light)
        rect(p, 2, 2, 29, 26, fill)
        rect(p, 29, 3, 2, 25, shadow)
        rect(p, 0, 28, 2, 2, fill)
        rect(p, 2, 2, 3, 1, light)
        if pressed:
            rect(p, 1, 1, 30, 30, shadow)
        if v == 10:
            icon(p, FLAG, 16, 15, 28)
    else:
        rect(p, 0, 0, 32, 32, "bcaf91")
        fill = "ff8960" if v == 12 else ("f6e9c8", "f9edcf")[checker]
        rect(p, 0, 0, 31, 31, fill)
        if 1 <= v <= 8:
            for j, row in enumerate(DIGITS[v]):
                for i in range(7):
                    if row & (64 >> i):
                        rect(p, 9 + 2 * i, 7 + 2 * j, 2, 2, NUM_COLOR[v])
        if v in (11, 12):
            icon(p, MINE, 16, 16, 26)
    if hot:
        for x, y, w, h in ((0, 0, 32, 2), (0, 30, 32, 2), (0, 0, 2, 32), (30, 0, 2, 32)):
            rect(p, x, y, w, h, "ffea80" if v in (9, 10) else "d38729")
    p.end()
    return img


@lru_cache(1)
def vga_font():
    return load_font_from_rtl()


@lru_cache(256)
def glyph_image(g, c, bg, cursor):
    img = QImage(8, 8, QImage.Format_RGB32)
    rows = vga_font().get(g, [0] * 8)
    for y, row in enumerate(rows):
        for x in range(8):
            shade = c if row & (128 >> x) else bg
            if cursor and (x in (0, 7) or y in (0, 7)):
                shade = 6
            red, green, blue = PAL[shade]
            img.setPixel(x, y, 0xFF000000 | ((red * 17) << 16) | ((green * 17) << 8) | (blue * 17))
    return img


def vga(frame):
    """Each 8x8 glyph is doubled by the physical 640 x 480 pixel scan."""
    img = QImage(320, 240, QImage.Format_RGB32)
    img.fill(0xFF000000)
    p = QPainter(img)
    bg = frame.ctrl >> 4 & 7
    for i in range(1200):
        g, c = frame.fb[2 * i] & 63, frame.fb[2 * i + 1] & 7
        y, x = divmod(i, 40)
        enabled = bool(frame.ctrl & 1) and (x, y) == (frame.x, frame.y)
        if g or bg or enabled:
            p.drawImage(8 * x, 8 * y, glyph_image(g, c, bg, enabled))
    p.end()
    return img
