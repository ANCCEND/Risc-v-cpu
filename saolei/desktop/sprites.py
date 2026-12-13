"""Pixel sprites and LCD numerals for the Qt overlay."""

from functools import lru_cache
from PyQt5.QtCore import Qt, QRectF
from PyQt5.QtGui import QImage, QPainter
from landscape import color


PALETTE = {
    "#": "122e3b",
    "D": "214657",
    "B": "4f7989",
    "b": "8cb0b2",
    "w": "fffbed",
    "a": "fff4a1",
    "y": "ffcb48",
    "o": "f38b31",
    "r": "f6573c",
    "R": "a83432",
    "m": "8bf0bd",
    "g": "32ae89",
    "G": "166368",
    "L": "d7f6f1",
}

CHIP = """
...#..#..#..#...
...y..y..y..y...
..############..
#y#GGGGGGGGGG#y#
..#GmmmmmmmmG#..
..#Gm######mG#..
#y#Gm##m#m#mG#y#
..#Gm##m#m#mG#..
..#Gm######mG#..
#y#Gm#mmmm#mG#y#
..#Gm######mG#..
..#GmmmmmmmmG#..
#y#GGGGGGGGGG#y#
..############..
...y..y..y..y...
...#..#..#..#...
"""

MINE = """
......##......
..#...##...#..
.###.####.###.
..###BBBB###..
...#BwwwBB#...
..#BwbbDDDD#..
###BwBDDDDD###
###BBDDDD#####
..#BDDDDD###..
...#DDD####...
..#######D##..
.###.####.###.
..#...##...#..
......##......
"""
FLAG = """
..............
......###.....
....##arr#....
..##arrrr#....
.#arrrrrr#....
..##rrrR##....
....##R#w#....
......##w#....
.......#w#....
.......#w#....
.....###D##...
....#DDDDD##..
...##########.
..............
"""
CLOCK = """
.....####....
.....#ww#....
...########..
..#Byyyyyy##.
.#yywwwwwyy#.
.#yww#wwwwy#.
.#yww#wwwwy#.
.#yww###wwy#.
.#ywwwwwwwy#.
.#yywwwwwyy#.
..#yyyyyyy#..
...#######...
.............
"""
STAR = """
...#...
..#y#..
.#yay#.
#yaaay#
.#yay#.
..#y#..
...#...
"""
# Character on the start screen and the restart key.
ROBOT = """
.........###.........
........#aya#........
.........#o#.........
..........#..........
....#############....
...#aaaaaaaaaaaay#...
..#ayyyyyyyyyyyyyo#..
..#yy###########yo#..
.##y#D###########o##.
#o#y#DD##m###m###o#o#
#y#y#DD##m###m###o#y#
#y#y#DD##########o#y#
#o#y#DDDD#mmm####o#o#
.##y############yo##.
..#yyyyyyyyyyyyyyo#..
..#oooyyyyyyyyyooo#..
...###############...
....#DD#.....#DD#....
...#####.....#####...
"""
# Each Chinese glyph is drawn on a 17x17 grid.
SWEEP = """
...XX............
...XX............
...XX...XXXXXXXX.
...XX...XXXXXXXX.
.XXXXXX.......XX.
.XXXXXX.......XX.
...XX.........XX.
...XX.X.XXXXXXXX.
...XXXX.XXXXXXXX.
.XXXXX........XX.
.XXXX.........XX.
...XX.........XX.
...XX...XXXXXXXX.
...XX...XXXXXXXX.
.XXXX.........XX.
.XXX.............
.................
"""
THUNDER = """
..XXXXXXXXXXXXX..
..XXXXXXXXXXXXX..
.......XX........
.XXXXXXXXXXXXXXX.
.XX....XX.....XX.
.XX.XX.XX.XXX.XX.
....XX.XX.XXX....
.XXXXXXXXXXXXXXX.
.XXXXXXXXXXXXXXX.
.XX....XX.....XX.
.XX....XX.....XX.
.XXXXXXXXXXXXXXX.
.XX....XX.....XX.
.XX....XX.....XX.
.XXXXXXXXXXXXXXX.
.XX...........XX.
.................
"""
# Compact pixel numerals and title capitals. Bits run left to right.
GLYPHS = {
    "0": (14, 17, 19, 21, 25, 17, 14),
    "1": (4, 12, 4, 4, 4, 4, 14),
    "2": (14, 17, 1, 6, 8, 16, 31),
    "3": (30, 1, 1, 14, 1, 1, 30),
    "4": (2, 6, 10, 18, 31, 2, 2),
    "5": (31, 16, 16, 30, 1, 1, 30),
    "6": (6, 8, 16, 30, 17, 17, 14),
    "7": (31, 1, 2, 4, 8, 8, 8),
    "8": (14, 17, 17, 14, 17, 17, 14),
    "9": (14, 17, 17, 15, 1, 2, 12),
    ":": (0, 4, 4, 0, 4, 4, 0),
    "-": (0, 0, 0, 14, 0, 0, 0),
    "M": (17, 27, 21, 21, 17, 17, 17),
    "I": (31, 4, 4, 4, 4, 4, 31),
    "N": (17, 25, 25, 21, 19, 19, 17),
    "E": (31, 16, 16, 30, 16, 16, 31),
    "S": (15, 16, 16, 14, 1, 1, 30),
    "W": (17, 17, 17, 21, 21, 27, 17),
    "P": (30, 17, 17, 30, 16, 16, 16),
    "R": (30, 17, 17, 30, 20, 18, 17),
}


@lru_cache(None)
def sprite(pattern):
    rows = pattern.strip().splitlines()
    img = QImage(max(map(len, rows)), len(rows), QImage.Format_ARGB32)
    img.fill(Qt.transparent)
    for y, row in enumerate(rows):
        for x, key in enumerate(row):
            if key in PALETTE:
                img.setPixelColor(x, y, color(PALETTE[key]))
    return img


def icon(p, pattern, x, y, size):
    img = sprite(pattern)
    h = size * img.height() / img.width()
    p.drawImage(QRectF(round(x - size / 2), round(y - h / 2), size, h), img)


def pixels(p, text, x, y, unit, c, spacing=1):
    w = unit * ((5 + spacing) * len(text) - spacing)
    ox = x - w / 2
    for j, ch in enumerate(text):
        for row, bits in enumerate(GLYPHS[ch]):
            for a in range(5):
                if bits & (16 >> a):
                    p.fillRect(
                        QRectF(
                            ox + unit * (j * (5 + spacing) + a), y - unit * 3.5 + row * unit, unit, unit
                        ),
                        color(c),
                    )


@lru_cache(1)
def title():
    img = QImage(172, 66, QImage.Format_ARGB32)
    img.fill(Qt.transparent)
    p = QPainter(img)
    p.setRenderHint(QPainter.Antialiasing, False)
    ink = color("153644")
    for i, pattern in enumerate([SWEEP, THUNDER]):
        for offset, border, fill in [
            (4, 2, "153644"),
            (0, 2, "153644"),
            (1, 0, "d77b34"),
            (0, 0, "fff7d2"),
        ]:
            for y, row in enumerate(pattern.strip().splitlines()):
                for x, g in enumerate(row):
                    if g == "X":
                        p.fillRect(
                            40 + i * 45 + 2 * x - border,
                            4 + y * 2 - border + offset,
                            2 + border * 2,
                            2 + border * 2,
                            ink if border else color("ffce54" if not offset and y >= 12 else fill),
                        )
    icon(p, ROBOT, 19, 26, 34)
    icon(p, STAR, 138, 21, 15)
    icon(p, STAR, 151, 33, 9)
    icon(p, STAR, 133, 8, 7)
    pixels(p, "MINESWEEPER", 82, 55, 2, "153644", 2)
    p.end()
    return img
