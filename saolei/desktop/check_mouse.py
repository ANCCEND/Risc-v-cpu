"""End-to-end GUI regression. Uses real Qt events and XSim, even when offscreen."""

import argparse
import os
from pathlib import Path
from statistics import median
import time

os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")
from PyQt5.QtCore import Qt, QEvent, QPointF
from PyQt5.QtGui import QMouseEvent
from PyQt5.QtTest import QTest
from PyQt5.QtWidgets import QApplication

from graphics import prepare_fonts
from play import Window
from simulator import LEVELS, LOSS, WIN


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", type=Path, help="save screenshots")
    parser.add_argument(
        "--win-with", type=Path, help="center-first normal-mode WIN framebuffer from tb_saolei"
    )
    args = parser.parse_args()
    if args.output:
        args.output.mkdir(parents=True, exist_ok=True)
    app = QApplication([])
    prepare_fonts()
    w = Window()
    for clip in w.sounds.clips.values():
        clip.setMuted(True)  # local to this offscreen test
    w.resize(1280, 800)
    w.show()
    delays = []

    def idle(timeout=50):
        deadline = time.monotonic() + timeout
        while True:
            app.processEvents()
            if w.error:
                raise RuntimeError(w.error)
            if not (w.active or w.queue or w.waiting or w.move_target or w.move_timer.isActive()):
                w.repaint()
                return w.frame
            assert time.monotonic() < deadline, ("GUI timeout", w.active, w.waiting, w.move_target)
            QTest.qWait(5)

    def save(name):
        f = w.frame
        print(
            name,
            f"cycles={f.cycles} ps2={f.events} reads={f.reads} irq2={f.irq2} nested={f.nested}",
            f"opened={f.opened} remaining={f.remaining} LED={f.led:08X}",
            flush=True,
        )
        if args.output:
            assert w.grab().save(str(args.output / (name + ".png")))

    def at(key):
        w.repaint()
        pt = (w.controls[key].center() * w.scale).toPoint()
        assert w.hit(pt) == key, (key, pt, w.hit(pt))
        return pt

    def click(key, right=False, wait=True):
        start = time.monotonic()
        QTest.mouseClick(w, Qt.RightButton if right else Qt.LeftButton, pos=at(key))
        if wait:
            f = idle()
            if right:
                delays.append((time.monotonic() - start) * 1000)
            return f

    def hover(x, y):
        pos = QPointF(at(("cell", x, y)))
        app.sendEvent(w, QMouseEvent(QEvent.MouseMove, pos, Qt.NoButton, Qt.NoButton, Qt.NoModifier))
        f = idle()
        assert (f.x, f.y) == (f.level.left + x, f.level.top + y)
        return f

    def key(k):
        QTest.keyClick(w, k)
        return idle()

    try:
        f = idle(150)
        assert not f.playing and f.level == LEVELS[1]
        for channel, shortcut in (("music", Qt.Key_B), ("effects", Qt.Key_V)):
            other = "effects" if channel == "music" else "music"
            click(channel)
            assert w.sounds.levels[channel] == 3
            for n in (0, 1, 2):
                key(shortcut)
                assert w.sounds.levels == {channel: n, other: 2}
                for name, clip in w.sounds.clips.items():
                    if (name == "music") == (channel == "music"):
                        assert abs(clip.volume() - (0, 0.12, 0.32, 0.65)[n]) < 0.001
        print("PASS independent sound controls, clips=", len(w.sounds.clips), flush=True)
        save("01_menu")
        key(Qt.Key_F11)
        assert w.isFullScreen()
        key(Qt.Key_Escape)
        assert not w.isFullScreen()
        w.resize(1280, 800)
        f = click("start")
        assert f.playing and f.remaining == 40 and f.opened == 0
        assert f.events == 2 and f.nested > 0
        assert hover(3, 0).data & 65535 == 0xC0D8
        f = click(("cell", 3, 0), True)
        assert f.led == 39 and f.data == 0x20000 and f.board[3] == 10
        assert w.sounds.current is w.sounds.clips.get("flag")
        f = click(("cell", 3, 0))
        assert f.opened == 0 and w.started is None and f.led == 39
        assert click(("cell", 3, 0), True).led == 40
        assert w.sounds.current is w.sounds.clips.get("unflag")
        # Three quick presses, including two on different tiles during settling.
        for x in (0, 15, 0):
            click(("cell", x, 15), True, False)
        f = idle()
        assert f.led == 39 and f.board[-1] == 10 and f.board[-16] == 9
        click(("cell", 15, 15), True)
        f = click(("cell", 8, 8))
        assert f.opened >= 9 and w.started is not None and not f.outcome
        click(("cell", 3, 0), True)
        save("02_play")
        click("inspect")
        save("03_rtl")
        click("zoom")
        assert w.enlarged
        save("04_vga")
        click("zoom")
        assert not w.enlarged
        click(("cell", 3, 0), True)
        # The distributed ROM seeds its generator at boot, so center first has
        # the same minefield as the independent board-button regression.
        if args.win_with:
            raw = bytes.fromhex(args.win_with.read_text(encoding="utf8").split("FB 2400")[-1])
            expected = [raw[((7 + i // 16) * 40 + 12 + i % 16) * 2] for i in range(256)]
            assert expected.count(10) == 40
            for i, g in enumerate(expected):
                if w.frame.board[i] == 9 and g != 10:
                    f = click(("cell", i % 16, i // 16))
                    assert f.outcome != LOSS, i
            assert f.outcome == WIN and f.opened == 216 and list(f.board) == expected
            assert w.sounds.current is w.sounds.clips.get("win")
            assert w.result and w.started is None and f.remaining == 0
            save("05_won")
            click("review")
            assert not w.result
            save("06_board")
            click("again")
            click(("cell", 8, 8))
        # Find a mine through ordinary clicks only. A later game has a new seed.
        for i in range(256):
            if w.frame.board[i] == 9:
                f = click(("cell", i % 16, i // 16))
                if f.outcome:
                    break
        assert f.outcome == LOSS and w.result and f.board.count(12) == 1
        assert w.sounds.current is w.sounds.clips.get("defeat")
        save("07_lost")
        f = click("retry")
        assert f.playing and not f.opened and not f.outcome and w.elapsed == 0
        assert not click("menu").playing
        click(("select", 0))
        f = click("start")
        assert f.level == LEVELS[0] and f.remaining == 10 and len(f.board) == 81
        for i in range(11):
            click(("cell", i % 9, i // 9), True, False)
        f = idle()
        assert f.remaining == -1 and f.led == 0xFFFFFFFF and not w.started
        key(Qt.Key_R)
        f = key(Qt.Key_Space)
        assert f.opened >= 9
        key(Qt.Key_H)
        save("08_easy")
        key(Qt.Key_Escape)
        key(Qt.Key_3)
        f = key(Qt.Key_Return)
        assert f.level == LEVELS[2] and len(f.board) == 480
        w.resize(960, 600)
        key(Qt.Key_H)
        hover(0, 0)
        click(("cell", 0, 0), True)
        f = hover(29, 15)
        assert f.x == 34 and f.y == 22
        f = click(("cell", 29, 15), True)
        assert f.board[0] == f.board[-1] == 10 and f.remaining == 97
        assert f.events == f.reads == f.irq2 and f.nested > 0
        assert f.pc != 0 and f.ir & 127 == 3
        click(("cell", 15, 8))
        save("09_hard")
        w.resize(1280, 800)
        key(Qt.Key_H)
        save("10_wide")
        f = click("menu")
        assert not f.playing and f.level == LEVELS[2]
        print(
            f"PASS mouse GUI, packets={f.events} nested={f.nested} median right click={median(delays):.1f} ms"
        )
    finally:
        w.close()
        assert w.worker.wait(30000), "worker did not stop"
        app.processEvents()


if __name__ == "__main__":
    main()
