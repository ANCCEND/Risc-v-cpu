"""Interactive XSim frontend. No game engine or mine positions on the host."""

from collections import deque
import queue
import sys
import threading
import time
import traceback

from PyQt5.QtCore import Qt, QThread, pyqtSignal, QTimer
from PyQt5.QtGui import QIcon, QPixmap
from PyQt5.QtWidgets import QApplication

from graphics import prepare_fonts
from screen import Screen
from sounds import Sounds
from simulator import LEVELS, Session, Stopped
from sprites import ROBOT, sprite


class Worker(QThread):
    """Own XSim in one thread. Never wait for Vivado in Qt's event loop."""

    updated = pyqtSignal(object, object)
    failed = pyqtSignal(str)
    progress = pyqtSignal(str)

    def __init__(self):
        super().__init__()
        self.stopped = threading.Event()
        self.inbox = queue.Queue()

    def run(self):
        sim = Session(self.stopped)
        failed = False
        try:
            self.updated.emit(("boot",), sim.start(self.progress.emit))
            while not self.stopped.is_set():
                try:
                    command = self.inbox.get(timeout=2)
                except queue.Empty:
                    if sim.process.poll() is not None:
                        raise RuntimeError(f"XSim 已退出，日志在 {sim.work / 'xsim.txt'}")
                    sim.heartbeat()
                    continue
                if command is None:
                    break
                operation = {
                    "move": sim.mouse,
                    "click": sim.mouse,
                    "menu": sim.menu,
                    "enter": sim.enter,
                    "select": sim.select,
                }[command[0]]
                frame = operation(*command[1:])
                self.updated.emit(command, frame)
        except Stopped:
            pass
        except Exception as exc:
            failed = True
            if sim.work:
                (sim.work / "desktop_error.txt").write_text(traceback.format_exc(), encoding="utf8")
            if not self.stopped.is_set():
                self.failed.emit(str(exc))
        finally:
            sim.close(keep_logs=failed)

    def stop(self):
        self.stopped.set()
        self.inbox.put(None)


class Window(Screen):
    def __init__(self):
        super().__init__()
        self.resize(1280, 800)
        self.sounds = Sounds(self)
        self.setWindowIcon(QIcon(QPixmap.fromImage(sprite(ROBOT).scaled(64, 64, Qt.KeepAspectRatio))))
        self.queue = deque()
        self.started = None
        self.active = None
        self.clicked_at = 0
        self.key_cell = None
        self.button_down = None
        self.move_target = None
        self.move_timer = QTimer(self)
        self.move_timer.setSingleShot(True)
        self.move_timer.timeout.connect(self.send_hover)
        self.ticker = QTimer(self)
        self.ticker.timeout.connect(self.on_timer)
        self.ticker.start(50)
        self.launch()

    def launch(self):
        self.error = ""
        self.waiting = "boot"
        self.progress = "准备仿真环境"
        self.frame = None
        self.raw = None
        self.started = None
        self.elapsed = 0
        self.result = False
        self.selection = 1
        self.hover = self.pressed = None
        self.active = ("boot",)
        self.queue.clear()
        self.worker = Worker()
        self.worker.updated.connect(self.received)
        self.worker.progress.connect(self.set_progress)
        self.worker.failed.connect(self.fail)
        self.worker.start()
        self.update()

    def set_progress(self, value):
        self.progress = value
        self.update()

    def fail(self, message):
        self.sounds.stop()
        self.active = None
        self.waiting = None
        self.started = None
        self.error = message
        self.enlarged = False
        self.queue.clear()
        self.clear_motion()
        self.update()

    def on_timer(self):
        self.anim += 1
        if self.waiting == "boot" or self.pending_cell:
            self.update()
        if self.started is not None:
            now = int(time.monotonic() - self.started)
            if self.elapsed != now:
                self.elapsed = now
                self.update()

    @property
    def pending_cell(self):
        if self.active and self.active[0] == "click":
            return self.active[1:3]
        return None

    def clear_motion(self):
        self.move_timer.stop()
        self.move_target = None
        self.key_cell = None

    def submit(self, *command):
        # Hover can be coalesced, clicks stay ordered. A new level is a barrier.
        if self.error or self.waiting in ("menu", "enter"):
            return
        self.clear_motion()
        if command[0] in ("menu", "enter"):
            self.queue.clear()
            self.waiting = command[0]
            self.result = False
        if command[0] == "select":
            self.queue.clear()
        self.queue.append(command)
        self.dispatch()

    def dispatch(self):
        if not self.active and self.queue:
            self.active = self.queue.popleft()
            self.clicked_at = time.monotonic()
            self.worker.inbox.put(self.active)
            self.update()

    def received(self, command, frame):
        op = command[0]
        prev = self.frame
        self.sounds.update(op, prev, frame)
        self.frame = frame
        self.raw = None
        self.active = None
        if op in ("boot", "enter", "menu"):
            self.waiting = None
            self.elapsed = 0
            self.started = None
            self.result = False
            self.hover = None
            self.pressed = None
            self.clear_motion()
            if op != "boot":
                self.selection = LEVELS.index(frame.level)
        if op == "click":
            if self.started is None and frame.opened and prev and not prev.opened:
                self.started = self.clicked_at
            if frame.outcome:
                if self.started:
                    self.elapsed = int(time.monotonic() - self.started)
                self.started = None
                # Never apply buffered clicks to a finished board or the menu.
                self.queue.clear()
                self.clear_motion()
                self.waiting = None
                self.result = True
                self.hover = self.pressed = None
        self.update()
        self.dispatch()
        if self.move_target and not self.move_timer.isActive():
            self.send_hover()

    def send_hover(self):
        if not self.active and not self.waiting and self.move_target and not self.error:
            x, y = self.move_target
            self.move_target = None
            if self.frame and (x, y) != (self.frame.x, self.frame.y) and not self.frame.outcome:
                self.queue.append(("move", x, y))
                self.dispatch()

    def point(self, c, r):
        level = self.frame.level
        return (level.left + c, level.top + r)

    def move_to(self, c, r, delay=35):
        if not self.waiting and self.frame and self.frame.playing and not self.frame.outcome:
            self.key_cell = (c, r)
            self.move_target = self.point(c, r)
            if not self.move_timer.isActive():
                self.move_timer.start(delay)

    def click_tile(self, c, r, button):
        if self.waiting or not self.frame or not self.frame.playing or self.frame.outcome:
            return
        lv = self.frame.level
        if 0 <= c < lv.width and 0 <= r < lv.height:
            self.submit("click", *self.point(c, r), button)
            self.key_cell = (c, r)

    def choose(self, i):
        self.selection = i
        self.submit("select", i)
        self.update()

    def activate(self, key, button):
        if key in ("music", "effects"):
            self.sounds.set_level(key, (self.sounds.levels[key] + 1) % 4)
        elif key == "full":
            self.showNormal() if self.isFullScreen() else self.showFullScreen()
        elif key == "inspect" and not self.error:
            self.inspect = not self.inspect
            self.enlarged = False
            self.raw = None
            self.clear_motion()
        elif key == "zoom" and self.frame:
            self.enlarged = not self.enlarged
            self.clear_motion()
        elif key == "reconnect" and self.error:
            if not self.worker.isRunning():
                self.launch()
        elif self.error or self.enlarged or self.waiting in ("menu", "enter"):
            return
        elif isinstance(key, tuple):
            if key[0] == "select":
                self.choose(key[1])
            elif key[0] == "cell" and not self.result:
                self.click_tile(key[1], key[2], button)
        elif key in ("restart", "again", "retry", "start") and self.frame:
            self.submit("enter", self.selection)
        elif key == "menu":
            self.submit("menu")
        elif key == "review":
            self.result = False
        self.hover = None
        self.update()

    def mouseMoveEvent(self, event):
        key = self.hit(event.pos())
        if key == self.hover:
            return
        self.hover = key
        tile = isinstance(key, tuple) and key[0] == "cell"
        self.setCursor(
            Qt.PointingHandCursor
            if key and not (tile and (not self.frame or self.frame.outcome))
            else Qt.ArrowCursor
        )
        if tile and not self.result:
            self.move_to(*key[1:])
        else:
            self.clear_motion()
        self.setToolTip(
            {
                "full": "全屏 / 退出全屏  F11",
                "music": "背景音乐音量  B  ·  静音 / 低 / 中 / 高",
                "effects": "交互音效音量  V  ·  静音 / 低 / 中 / 高",
                "restart": "重新开始  R",
                "inspect": "切换硬件面板  H",
                "menu": "返回难度菜单  Esc",
                "zoom": "放大 / 收起原始 VGA 画面",
            }.get(key, "")
        )
        self.update()

    def leaveEvent(self, event):
        self.hover = None
        self.clear_motion()
        self.update()

    def mousePressEvent(self, event):
        key = self.hit(event.pos())
        if event.button() == Qt.LeftButton or (
            event.button() == Qt.RightButton and isinstance(key, tuple) and key[0] == "cell"
        ):
            self.pressed = key
            self.button_down = event.button()
            self.update()

    def mouseDoubleClickEvent(self, event):
        self.mousePressEvent(event)

    def mouseReleaseEvent(self, event):
        if self.button_down != event.button():
            return
        key = self.pressed
        self.pressed = self.button_down = None
        if key and self.hit(event.pos()) == key:
            self.activate(key, 2 if event.button() == Qt.RightButton else 1)
        self.update()

    def keyPressEvent(self, event):
        k = event.key()
        arrows = {Qt.Key_Left: (-1, 0), Qt.Key_Right: (1, 0), Qt.Key_Up: (0, -1), Qt.Key_Down: (0, 1)}
        enter = k in (Qt.Key_Return, Qt.Key_Enter, Qt.Key_Space)
        if event.isAutoRepeat() and k not in arrows:
            return
        if k in (Qt.Key_B, Qt.Key_V):
            self.activate("music" if k == Qt.Key_B else "effects", 1)
        elif k == Qt.Key_F11:
            self.activate("full", 1)
        elif k == Qt.Key_H:
            self.activate("inspect", 1)
        elif k == Qt.Key_Escape:
            if self.enlarged:
                self.activate("zoom", 1)
            elif self.result:
                self.activate("review", 1)
            elif self.isFullScreen():
                self.showNormal()
            elif self.frame and self.frame.playing:
                self.activate("menu", 1)
        elif not self.error and not self.enlarged and not self.waiting:
            if not self.frame.playing:
                if k in arrows:
                    self.choose((self.selection + sum(arrows[k])) % 3)
                elif k in (Qt.Key_1, Qt.Key_2, Qt.Key_3):
                    self.choose(k - Qt.Key_1)
                elif enter:
                    self.activate("start", 1)
            elif k == Qt.Key_R or (enter and self.frame.outcome):
                self.activate("restart", 1)
            elif not self.frame.outcome:
                f = self.frame
                lv = f.level
                c, r = self.key_cell or (f.x - lv.left, f.y - lv.top)
                if k in arrows:
                    dx, dy = arrows[k]
                    c = max(0, min(lv.width - 1, c + dx))
                    r = max(0, min(lv.height - 1, r + dy))
                    self.hover = ("cell", c, r)
                    self.move_to(c, r, 0)
                    self.update()
                elif enter or k == Qt.Key_F:
                    self.click_tile(c, r, 2 if k == Qt.Key_F else 1)

    def closeEvent(self, event):
        self.sounds.stop()
        self.worker.stop()
        event.accept()


def main():
    if hasattr(QApplication, "setHighDpiScaleFactorRoundingPolicy"):
        QApplication.setHighDpiScaleFactorRoundingPolicy(Qt.HighDpiScaleFactorRoundingPolicy.PassThrough)
    QApplication.setAttribute(Qt.AA_EnableHighDpiScaling, True)
    QApplication.setAttribute(Qt.AA_UseHighDpiPixmaps, True)
    app = QApplication(sys.argv)
    app.setApplicationName("RISC-V 扫雷")
    prepare_fonts()
    win = Window()
    screen = app.primaryScreen().availableGeometry()
    win.resize(min(1320, int(screen.width() * 0.92)), min(820, int(screen.height() * 0.91)))
    win.move(screen.center() - win.rect().center())
    win.show()
    rc = app.exec_()
    win.worker.stop()
    win.worker.wait()
    return rc


if __name__ == "__main__":
    sys.exit(main())
