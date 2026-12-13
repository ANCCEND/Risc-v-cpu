"""Build indexed, deduplicated 8x8 tiles for the board. Never used at run time."""

from collections import Counter
import os
from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent
OUT = HERE.parents[1] / "pipelined-cpu/srcs/pixel"
os.environ["QT_QPA_PLATFORM"] = "offscreen"
sys.path.insert(0, str(HERE.parent / "desktop"))
from PyQt5.QtCore import QRectF
from PyQt5.QtGui import QImage, QPainter
from PyQt5.QtWidgets import QApplication
from landscape import color, landscape
from graphics import prepare_fonts, label, rect, box, bars, panel, tile, line
from graphics import TEAL, GOLD, PAPER, INK, MUTED, MONO
from sprites import icon, pixels, title, CHIP, MINE, ROBOT, CLOCK, FLAG, STAR
from simulator import LEVELS

# Ids 0..28799 are six screens (80 x 60 map entries each).
# Ids 28800..29823 are 64 cells x 16 entries. HUD patches follow.
NEXT = 29824
PLANES = []


def image(w, h, bg=PAPER):
    img = QImage(w, h, QImage.Format_RGB32)
    img.fill(color(bg))
    return img


def draw_menu(p, selected):
    p.drawImage(QRectF(155, 42, 344, 132), title())
    panel(p, 168, 179, 304, 214)
    label(p, "选择难度", 185, 199, 15, INK, True)
    label(p, "棋盘", 324, 200, 13, MUTED, True, "center")
    label(p, "雷数", 391, 200, 13, MUTED, True, "center")
    for i, level in enumerate(LEVELS):
        y = 232 + i * 32
        chosen = selected == i
        box(
            p,
            182,
            y - 14,
            276,
            28,
            "d4f2d1" if chosen else "fffdf1",
            TEAL if chosen else "d5ceb6",
            2 if chosen else 1,
            4,
        )
        p.save()
        p.translate(194, y)
        p.scale(0.72, 0.72)
        bars(p, 0, 0, i)
        p.restore()
        label(p, level.title, 223, y - 1, 15, INK, True)
        label(p, f"{level.width}×{level.height}", 324, y, 15, INK, True, "center", MONO)
        label(p, level.mines, 391, y, 16, INK, True, "center", MONO)
        box(p, 427, y - 8, 17, 17, TEAL if chosen else PAPER, TEAL if chosen else "bfc9ba", 1, 3)
        if chosen:
            line(p, 430, y, 434, y + 4, PAPER)
            line(p, 434, y + 4, 440, y - 4, PAPER)
    box(p, 272, 318, 96, 35, "cb752c", INK, 2, 6)
    box(p, 274, 320, 92, 27, GOLD, stroke=0, corner=4)
    rect(p, 279, 320, 82, 2, "fff3ac")
    label(p, "开始游戏", 320, 333, 16, INK, True, "center")
    label(p, "方向键移动     中心键或左键确认", 320, 371, 13, MUTED, True, "center")


def draw_game(p, index):
    lv = LEVELS[index]
    w, h = (288, 288) if index == 0 else (20 * lv.width, 320)
    x, y = 320 - w // 2, 264 - h // 2
    left = 140 if index != 2 else 2
    panel(p, left, 42, 640 - left * 2, 422)
    icon(p, MINE, 172, 68, 28)
    label(p, "剩余雷数", 217, 58, 13, MUTED, True, "center")
    icon(p, ROBOT, 320, 72, 46)
    icon(p, CLOCK, 382, 70, 29)
    label(p, "用时", 436, 58, 13, MUTED, True, "center")
    rect(p, x - 3, y - 3, w + 6, h + 6, INK)
    rect(p, x, y, w, h, "60bd86")
    # The only return target is the logical cell immediately northwest of (0,0).
    box(p, x - 16, y - 16, 16, 16, GOLD, INK, 1, 3)
    line(p, x - 12, y - 8, x - 4, y - 8, INK)
    line(p, x - 12, y - 8, x - 9, y - 11, INK)
    line(p, x - 12, y - 8, x - 9, y - 5, INK)
    label(p, lv.title, 164, 445, 16, INK, True)
    label(p, f"{lv.width}×{lv.height}", 205, 446, 15, MUTED, True, family=MONO)
    label(p, "已揭开", 286, 444, 13, MUTED, True)
    label(p, f"/ {lv.goal}", 398, 444, 16, INK, True, family=MONO)
    rect(p, 344, 454, 128, 4, "d6cfb7")
    if index == 2:
        label(p, "左上角返回", 29, 445, 13, MUTED, True)
        label(p, "右键插旗", 610, 445, 13, MUTED, True, "right")


def art():
    for scene in range(6):
        canvas = image(640, 480, INK)
        p = QPainter(canvas)
        # Resample the same procedural landscape that the desktop displays.
        p.drawImage(QRectF(0, 32, 640, 448), landscape().scaled(320, 224))
        icon(p, CHIP, 20, 16, 24)
        label(p, "RISC-V", 40, 16, 18, PAPER, True, family=MONO)
        rect(p, 113, 8, 1, 16, "68928f")
        label(p, "扫雷", 128, 15, 15, PAPER, True)
        label(p, "FPGA  50 MHz", 625, 16, 14, "a2e8cc", True, "right", MONO)
        if scene < 3:
            draw_menu(p, scene)
        else:
            draw_game(p, scene - 3)
        p.end()
        PLANES.append(canvas)
    for size in [20, 32]:
        for slot in range(32):
            img = image(32, 32)
            p = QPainter(img)
            g = slot & 15
            p.drawImage(0, 0, tile(min(12, g), slot >> 4).scaled(size, size))
            p.end()
            PLANES.append(img)
    assert sum(im.width() * im.height() // 64 for im in PLANES) == NEXT
    # 29824: 16x16 HUD digits 0..9, minus, space, colon.
    for g in "0123456789- :":
        im = image(16, 16)
        p = QPainter(im)
        if g != " ":
            pixels(p, g, 8, 8, 2, INK)
        p.end()
        PLANES.append(im)
    # 29876: 320x32 banners for the two terminal states.
    for won in [True, False]:
        im = image(320, 32)
        p = QPainter(im)
        box(p, 1, 1, 318, 30, "c5efcb" if won else "ffdbbb", TEAL if won else "b54934", 2, 6)
        icon(p, STAR if won else MINE, 25, 16, 22)
        label(p, "扫雷成功！" if won else "踩到雷了", 49, 15, 16, TEAL if won else "a03a27", True)
        label(p, "按中心键或左键返回", 295, 15, 13, INK, True, "right")
        p.end()
        PLANES.append(im)
    # 30196: two independent 96x16 badges in the header.
    for text, flag in [("揭开", False), ("插旗", True), ("键盘", False), ("鼠标", False)]:
        im = image(96, 16, INK)
        p = QPainter(im)
        if flag:
            icon(p, FLAG, 20, 8, 16)
        else:
            box(p, 17, 5, 7, 7, "79e4a7", stroke=0, corner=2)
        label(
            p,
            ("SW3 " if text in ("揭开", "插旗") else "PS/2 ") + text,
            30,
            7,
            12,
            GOLD if flag else "dcf9ee",
            True,
        )
        p.end()
        PLANES.append(im)


def quantize(im):
    bits = im.constBits()
    bits.setsize(im.byteCount())
    rgb = memoryview(bits).cast("I")
    return [((c >> 12) & 0xF00) | ((c >> 8) & 0xF0) | ((c >> 4) & 15) for c in rgb]


def dump(name, values, n, digits):
    if len(values) > n:
        raise ValueError(f"{name} overflow: {len(values)}/{n}")
    with (OUT / name).open("w", encoding="ascii", newline="\n") as f:
        for x in values + [0] * (n - len(values)):
            f.write(f"{x:0{digits}x}\n")


def encode():
    art()
    raw = [quantize(img) for img in PLANES]
    count = Counter(v for plane in raw for v in plane)
    palette = [v for v, _ in count.most_common(256)]

    def dist(c, d):
        return sum((((c >> s) & 15) - ((d >> s) & 15)) ** 2 for s in [0, 4, 8])

    lookup = {v: i for i, v in enumerate(palette)}
    for c in count:
        if c not in lookup:
            lookup[c] = min(range(len(palette)), key=lambda i: dist(c, palette[i]))
    patterns = {}
    indices = []
    for img, data in zip(PLANES, raw):
        pix = bytes(lookup[c] for c in data)
        w = img.width()
        for y in range(0, img.height(), 8):
            for x in range(0, w, 8):
                block = b"".join(pix[j * w + x : j * w + x + 8] for j in range(y, y + 8))
                indices.append(patterns.setdefault(block, len(patterns)))
    print(
        f"{len(count)} RGB444 colors -> {len(palette)}; {len(indices)} references -> {len(patterns)} unique tiles"
    )
    assert len(indices) == 30292
    OUT.mkdir(exist_ok=True, parents=True)
    dump("pixel_map.mem", indices, 32768, 3)
    packed = [int.from_bytes(tile[i : i + 8], "little") for tile in patterns for i in range(0, 64, 8)]
    dump("pixel_atlas.mem", packed, 4096 * 8, 16)
    dump("pixel_palette.mem", palette, 256, 3)


if __name__ == "__main__":
    app = QApplication([])
    prepare_fonts()
    encode()
