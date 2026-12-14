"""Responsive desktop display. All interaction uses the same geometry as painting."""

from PyQt5.QtCore import Qt, QRectF, QPointF
from PyQt5.QtGui import QPainter
from PyQt5.QtWidgets import QWidget

from graphics import (
    INK,
    MUTED,
    PAPER,
    GOLD,
    TEAL,
    MONO,
    bars,
    box,
    expand_icon,
    label,
    line,
    mouse_icon,
    panel,
    primary,
    rect,
    tile,
    vga,
)
from landscape import color, landscape
from simulator import LEVELS, WIN
from sprites import icon, title, pixels, CHIP, MINE, ROBOT, CLOCK, STAR


class Screen(QWidget):
    pending_cell = None

    def __init__(self):
        super().__init__()
        self.setWindowTitle("RISC-V 扫雷  ·  XSim")
        self.setMinimumSize(720, 440)
        self.setMouseTracking(True)
        self.controls = {}
        self.hover = self.pressed = None
        self.frame = None
        self.inspect = self.enlarged = False
        self.raw = None
        self.selection = 1
        self.elapsed = 0
        self.progress = "准备仿真环境"
        self.error = ""
        self.waiting = None
        self.anim = 0
        self.result = False
        self.scale = 1

    def hit(self, point):
        spot = QPointF(point.x() / self.scale, point.y() / self.scale)
        for key, region in reversed(list(self.controls.items())):
            if region.contains(spot):
                return key
        return None

    def button(self, key, x, y, w, h):
        self.controls[key] = QRectF(x, y, w, h)
        return self.hover == key, self.pressed == key

    def paintEvent(self, event):
        p = QPainter(self)
        self.scale = min(self.width() / 1100, self.height() / 800)
        p.scale(self.scale, self.scale)
        w, h = self.width() / self.scale, self.height() / self.scale
        self.controls = {}
        p.drawImage(QRectF(0, 62, w, h - 62), landscape())
        self.header(p, w)
        cx, cy = w / 2, (h + 62) / 2 - 3
        if self.error:
            self.fault(p, cx, cy)
        else:
            if self.inspect:
                avail = w - 420
                width = self.cabinet_width(avail) if self.frame and self.frame.playing else 450
                cx = (w - 390 - width) / 2 + width / 2
                self.monitor(p, cx + width / 2 + 24, cy)
            else:
                avail = w - 60
            if self.frame and self.frame.playing:
                self.play(p, cx, cy, avail)
            else:
                self.menu(p, cx, cy)
            if self.enlarged and self.raw:
                self.zoom(p, w, h)
        p.end()

    def header(self, p, w):
        rect(p, 0, 0, w, 62, INK)
        rect(p, 0, 62, w, 3, "55355761")
        icon(p, CHIP, 47, 31, 36)
        label(p, "RISC-V", 78, 30, 23, PAPER, True, family=MONO)
        rect(p, 174, 20, 2, 22, "46707a")
        label(p, "扫雷", 193, 30, 20, PAPER, True)
        if hasattr(self, "sounds"):
            for key, title_text, x in (("music", "音乐", w-614), ("effects", "音效", w-500)):
                hot, _ = self.button(key, x, 11, 102, 40)
                box(p, x, 11, 102, 40, "284855" if hot else INK, "597683", 1, 6)
                label(p, title_text, x+12, 30, 15, PAPER, True)
                n = self.sounds.levels[key]
                if not self.sounds.clips or n == 0:
                    label(p, "无声" if not self.sounds.clips else "静音", x+55, 30, 13, GOLD, True)
                else:
                    for i in range(3):
                        rect(p, x+55+i*11, 34-i*6, 7, 8+i*6, "7ce0bd" if i<n else "46606c")
        state = "连接中" if not self.frame else "已连接"
        if self.error:
            state = "已断开"
        lamp = "ff8156" if self.error else ("69e5ac" if self.frame else GOLD)
        dot = w - 362
        box(p, dot - 5, 26, 10, 10, lamp, stroke=0, corner=2)
        label(p, "XSim " + state, dot + 12, 30, 15, "c7e5dd", True)
        rect(p, w - 245, 19, 1, 24, "46707a")
        hot, _ = self.button("inspect", w - 223, 11, 143, 40)
        box(
            p,
            w - 223,
            11,
            143,
            40,
            "24655f" if self.inspect else "284855" if hot else INK,
            "7ce0bd" if self.inspect else "597683",
            1,
            6,
        )
        for a, b, c, d in [
            (-11, 0, -6, 0),
            (-6, 0, -3, -8),
            (-3, -8, 2, 8),
            (2, 8, 5, 0),
            (5, 0, 11, 0),
        ]:
            line(p, w - 199 + a, 31 + b, w - 199 + c, 31 + d, "7ce0bd")
        label(p, "硬件面板", w - 178, 30, 16, PAPER, True)
        hot, _ = self.button("full", w - 66, 11, 42, 40)
        if hot:
            box(p, w - 66, 11, 42, 40, "284855", stroke=0, corner=4)
        expand_icon(p, w - 45, 31, PAPER, self.isFullScreen())

    def menu(self, p, cx, cy):
        x, y = cx - 219, cy - 94
        p.drawImage(QRectF(cx - 198, cy - 286, 414, 159), title())
        panel(p, x, y, 438, 371)
        label(p, "选择难度", x + 26, y + 33, 18, INK, True)
        label(p, "棋盘", x + 235, y + 34, 14, MUTED, True, "center")
        label(p, "雷数", x + 310, y + 34, 14, MUTED, True, "center")
        for i, lv in enumerate(LEVELS):
            top = y + 58 + i * 65
            key = ("select", i)
            hot, _ = self.button(key, x + 22, top, 394, 56)
            active = self.selection == i
            bg = "d4f2d1" if active else "f4edd2" if hot else "fffdf1"
            box(
                p,
                x + 22,
                top,
                394,
                56,
                bg,
                TEAL if active else "95ab99" if hot else "d5ceb6",
                3 if active else 2,
                6,
            )
            bars(p, x + 42, top + 28, i)
            label(p, lv.title, x + 82, top + 27, 18, INK, True)
            label(p, f"{lv.width}×{lv.height}", x + 235, top + 28, 17, INK, True, "center", MONO)
            label(p, lv.mines, x + 310, top + 28, 18, INK, True, "center", MONO)
            box(
                p,
                x + 370,
                top + 17,
                22,
                22,
                TEAL if active else "fffdf1",
                TEAL if active else "c6c7b8",
                2,
                4,
            )
            if active:
                p.setRenderHint(QPainter.Antialiasing, True)
                line(p, x + 375, top + 28, x + 380, top + 33, PAPER, 2.6)
                line(p, x + 380, top + 33, x + 388, top + 23, PAPER, 2.6)
                p.setRenderHint(QPainter.Antialiasing, False)
        busy = self.frame is None or self.waiting == "enter"
        hot, down = self.button("start", x + 22, y + 263, 394, 62)
        if busy:
            primary(
                p,
                x + 22,
                y + 263,
                394,
                62,
                self.progress if not self.frame else "正在生成棋盘",
                disabled=True,
            )
            rect(p, x + 35, y + 316, 368, 3, "ccbd9c")
            rect(p, x + 35 + (self.anim % 60) * 5, y + 316, 68, 3, TEAL)
        else:
            primary(p, x + 22, y + 263, 394, 62, "开始游戏", hot, down, play=True)
        mouse_icon(p, cx - 118, y + 346)
        label(p, "左键揭开", cx - 98, y + 345, 15, MUTED, True)
        rect(p, cx - 3, y + 337, 1, 18, "c7bea5")
        mouse_icon(p, cx + 31, y + 346, True)
        label(p, "右键插旗", cx + 51, y + 345, 15, MUTED, True)

    def cell_size(self, avail):
        lv = self.frame.level
        return min(54 if lv.width == 9 else 33, int((avail - 42) / lv.width))

    def cabinet_width(self, avail):
        return self.cell_size(avail) * self.frame.level.width + 40

    def play(self, p, cx, cy, avail):
        f = self.frame
        lv = f.level
        n = self.cell_size(avail)
        bw, bh = lv.width * n, lv.height * n
        w, h = bw + 40, bh + 148
        x, y = round(cx - w / 2), round(cy - h / 2)
        panel(p, x, y, w, h)
        # Physical instrument-style counters.
        icon(p, MINE, x + 44, y + 45, 35)
        label(p, "剩余雷数", x + 76, y + 28, 14, MUTED, True)
        remaining = f"{f.remaining:02d}"
        pixels(p, remaining, x + 76 + (len(remaining) * 6 - 1) * 2, y + 57, 4, INK)
        icon(p, CLOCK, x + w - 166, y + 45, 36)
        label(p, "用时", x + w - 135, y + 28, 14, MUTED, True)
        minutes, seconds = divmod(self.elapsed, 60)
        time = f"{minutes:02d}:{seconds:02d}"
        pixels(p, time, x + w - 80, y + 57, 4 if minutes < 100 else 3, INK)
        hot, down = self.button("restart", cx - 34, y + 12, 68, 66)
        box(p, cx - 33, y + 14, 66, 62, "d89c39", stroke=3, corner=8)
        box(
            p,
            cx - 30,
            y + 17 + (3 if down else 0),
            60,
            51,
            "ffe590" if hot else GOLD,
            stroke=0,
            corner=5,
        )
        if hot:
            label(p, "重开", cx, y + 42, 17, INK, True, "center")
        else:
            icon(p, ROBOT, cx, y + 43 + (3 if down else 0), 48)
        bx, by = x + 20, y + 85
        rect(p, bx - 4, by - 4, bw + 8, bh + 8, INK)
        for i, value in enumerate(f.board):
            r, c = divmod(i, lv.width)
            xx, yy = bx + c * n, by + r * n
            hot, down = self.button(("cell", c, r), xx, yy, n, n)
            p.drawImage(QRectF(xx, yy, n, n), tile(value, (c + r) % 2, hot and not f.outcome, down))
            if self.pending_cell == (lv.left + c, lv.top + r):
                rect(p, xx, yy, n - 1, n - 1, "92245249")
                for j in range(3):
                    rect(
                        p,
                        xx + n * (0.24 + j * 0.20),
                        yy + n * 0.45,
                        n * 0.12,
                        n * 0.14,
                        GOLD if j == self.anim // 3 % 3 else PAPER,
                    )
        fy = by + bh + 31
        hot, _ = self.button("menu", x + 15, fy - 19, 91, 38)
        box(p, x + 15, fy - 18, 91, 36, "d9efce" if hot else "f3ebd0", "bfb79d", 1, 5)
        line(p, x + 30, fy, x + 36, fy - 6, INK, 2)
        line(p, x + 30, fy, x + 36, fy + 6, INK, 2)
        label(p, "菜单", x + 51, fy - 1, 16, INK, True)
        if f.outcome:
            hot, _ = self.button("again", x + w - 132, fy - 19, 115, 38)
            box(p, x + w - 132, fy - 18, 115, 36, "ffe694" if hot else GOLD, INK, 2, 5)
            label(p, "再来一局", x + w - 74, fy - 1, 16, INK, True, "center")
            label(
                p,
                "扫雷成功" if f.outcome == WIN else "踩到雷了",
                cx,
                fy - 2,
                20,
                TEAL if f.outcome == WIN else "bb3929",
                True,
                "center",
            )
        else:
            label(p, lv.title, x + 125, fy - 1, 16, INK, True)
            label(p, f"{lv.width}×{lv.height}", x + 169, fy, 16, MUTED, True, family=MONO)
            label(p, "已揭开", x + w - 124, fy - 1, 14, MUTED, True, "right")
            label(p, f"{f.opened} / {lv.goal}", x + w - 22, fy, 17, INK, True, "right", MONO)
            rect(p, x + w - 116, fy + 14, 93, 3, "dfd8bd")
            rect(p, x + w - 116, fy + 14, 93 * f.opened / lv.goal, 3, TEAL)
        if self.waiting in ("enter", "menu"):
            rect(p, bx, by, bw, bh, "880e2c38")
            box(p, cx - 96, cy - 24, 192, 52, INK, stroke=0)
            label(
                p,
                "正在重开" if self.waiting == "enter" else "正在返回",
                cx,
                cy,
                17,
                PAPER,
                True,
                "center",
            )
        if self.result:
            self.finish(p, cx, cy, bx, by, bw, bh)

    def finish(self, p, cx, cy, bx, by, bw, bh):
        f = self.frame
        won = f.outcome == WIN
        rect(p, bx, by, bw, bh, "8616343d")
        x, y = cx - 163, cy - 117
        panel(p, x, y, 326, 247)
        icon(p, STAR if won else MINE, cx, y + 42, 46)
        label(
            p,
            "扫雷成功！" if won else "踩到雷了",
            cx,
            y + 88,
            27,
            TEAL if won else "a93325",
            True,
            "center",
        )
        label(
            p,
            f"{f.level.title}    已揭开 {f.opened} / {f.level.goal}    {self.elapsed//60:02d}:{self.elapsed%60:02d}",
            cx,
            y + 125,
            15,
            MUTED,
            True,
            "center",
        )
        hot, down = self.button("retry", x + 28, y + 149, 270, 50)
        primary(p, x + 28, y + 149, 270, 50, "再来一局", hot, down)
        hot, _ = self.button("review", x + 28, y + 205, 270, 34)
        label(p, "查看棋盘", cx, y + 220, 15, TEAL if hot else MUTED, True, "center")

    def monitor(self, p, x, cy):
        y = cy - 324
        panel(p, x, y, 366, 648)
        label(p, "VGA 原始画面", x + 22, y + 32, 17, INK, True)
        label(p, "640×480", x + 306, y + 33, 15, MUTED, True, "right", MONO)
        hot, _ = self.button("zoom", x + 18, y + 11, 330, 286)
        expand_icon(p, x + 333, y + 33, TEAL if hot else MUTED, size=8)
        rect(p, x + 20, y + 53, 326, 246, TEAL if hot else INK)
        if self.frame:
            if self.raw is None:
                self.raw = vga(self.frame)
            p.drawImage(QRectF(x + 23, y + 56, 320, 240), self.raw)
        else:
            label(p, "等待显存数据", x + 183, y + 172, 17, PAPER, True, "center")
        label(p, "RISC-V", x + 23, y + 333, 21, INK, True, family=MONO)
        label(p, "50 MHz", x + 343, y + 333, 17, TEAL, True, "right", MONO)
        rect(p, x + 23, y + 354, 320, 2, "d6cfb7")
        f = self.frame
        if f:
            rows = [
                ("CPU 周期", f"{f.cycles:,}"),
                ("PS/2 鼠标包", f"{f.events:,}"),
                ("IRQ2 进入次数", f"{f.irq2:,}"),
                ("嵌套中断", f"{f.nested:,}"),
                ("显存写入次数", f"{f.writes:,}"),
            ]
        else:
            rows = [
                (s, "—")
                for s in ("CPU 周期", "PS/2 鼠标包", "IRQ2 进入次数", "嵌套中断", "显存写入次数")
            ]
        for i, (name, value) in enumerate(rows):
            label(p, name, x + 24, y + 378 + 32 * i, 15, MUTED, True)
            label(p, value, x + 342, y + 378 + 32 * i, 18, INK, True, "right", MONO)
        box(p, x + 20, y + 535, 326, 92, INK, stroke=0, corner=6)
        label(p, "最近移动 / 按键", x + 34, y + 557, 14, "b1d8ce", True)
        label(p, "MMIO  0x1104", x + 333, y + 558, 15, "8fefc0", True, "right", MONO)
        pc = f"0x{f.pc:04X}" if f and f.pc else "—"
        data = f"0x{f.data:08X}" if f and f.pc else "—"
        label(p, f"PC {pc}", x + 34, y + 596, 16, PAPER, True, family=MONO)
        label(p, f"DATA {data}", x + 334, y + 596, 16, PAPER, True, "right", MONO)

    def zoom(self, p, w, h):
        rect(p, 0, 62, w, h - 62, "d9122b34")
        self.controls = {k: v for k, v in self.controls.items() if k in ("full", "inspect")}
        self.button("zoom", 0, 62, w, h - 62)
        x, y = w / 2 - 320, (h - 62 - 480) / 2 + 62
        panel(p, x - 18, y - 59, 676, 557)
        label(p, "VGA 原始画面", x, y - 29, 18, INK, True)
        label(p, "单击返回", x + 640, y - 29, 15, MUTED, True, "right")
        p.drawImage(QRectF(x, y, 640, 480), self.raw)

    def fault(self, p, cx, cy):
        panel(p, cx - 312, cy - 134, 624, 268)
        label(p, "仿真连接中断", cx, cy - 86, 24, INK, True, "center")
        p.setPen(color(MUTED))
        p.drawText(QRectF(cx - 275, cy - 51, 550, 102), Qt.AlignCenter | Qt.TextWrapAnywhere, self.error)
        hot, down = self.button("reconnect", cx - 115, cy + 58, 230, 52)
        primary(p, cx - 115, cy + 58, 230, 52, "重新连接", hot, down)
