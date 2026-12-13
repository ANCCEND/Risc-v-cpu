"""Drive the existing board RTL from a desktop pointing device, using XSim."""

from dataclasses import dataclass
from functools import cached_property
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import threading
import time


HERE = Path(__file__).resolve().parent
SRCS = HERE.parents[1] / "pipelined-cpu" / "srcs"
WIN, LOSS = 0xF00D, 0xDEAD


@dataclass(frozen=True)
class Level:
    title: str
    width: int
    height: int
    mines: int
    menu_row: int

    @property
    def left(self):
        return (40 - self.width) // 2

    @property
    def top(self):
        return (30 - self.height) // 2

    @property
    def goal(self):
        return self.width * self.height - self.mines


LEVELS = (Level("初级", 9, 9, 10, 14), Level("中级", 16, 16, 40, 16), Level("高级", 30, 16, 99, 18))


@dataclass(frozen=True)
class Frame:
    seq: int
    x: int
    y: int
    ctrl: int
    irq: int
    led: int
    seg: int
    cycles: int
    events: int
    received: int
    reads: int
    irq2: int
    nested: int
    writes: int
    pc: int
    ir: int
    data: int
    fetch_pc: int
    fb: bytes

    @classmethod
    def decode(cls, text, seq):
        header, *words = text.splitlines()
        version, *fields = header.split()
        if version != "V1" or len(fields) != 18 or len(words) != 600:
            raise ValueError("XSim 显存快照不完整")
        fb = b"".join(int(word, 16).to_bytes(4, "little") for word in words)
        frame = cls(*map(int, fields), fb)
        if frame.seq != seq or frame.irq not in (0, 1):
            raise ValueError("仿真序号或中断状态异常")
        if frame.events != frame.reads or (3 * frame.events) % 65536 != frame.received:
            raise ValueError("PS/2 接收计数与 MMIO 读取计数不一致")
        if frame.playing and not frame.outcome and frame.led != frame.remaining % (1 << 32):
            raise ValueError("数码管剩余数与显存不一致")
        return frame

    @property
    def playing(self):
        return self.irq == 1

    @property
    def outcome(self):
        return self.led if self.playing and self.led in (WIN, LOSS) else None

    @cached_property
    def level(self):
        # The C program paints the selected menu line yellow. SEG holds the
        # initial count for the whole level, LED later changes to WIN / LOSS.
        for level in LEVELS:
            if self.playing:
                if self.seg == level.mines:
                    return level
            elif self.fb[2 * (level.menu_row * 40 + 19) + 1] == 6:
                return level
        raise ValueError("当前 ROM 的难度菜单或数码管数据不匹配")

    @cached_property
    def board(self):
        if not self.playing:
            return ()
        level = self.level
        return tuple(
            self.fb[2 * ((level.top + r) * 40 + level.left + c)] & 63
            for r in range(level.height)
            for c in range(level.width)
        )

    @property
    def opened(self):
        return sum(g <= 8 for g in self.board)

    @property
    def remaining(self):
        return self.level.mines - self.board.count(10)


def find_bin():
    candidates = []
    if os.getenv("XILINX_VIVADO"):
        candidates.append(Path(os.environ["XILINX_VIVADO"]) / "bin")
    if shutil.which("xsim.bat"):
        candidates.append(Path(shutil.which("xsim.bat")).parent)
    candidates.extend(Path(p) for p in ("D:/xlinx/Vivado/2020.2/bin", "C:/Xilinx/Vivado/2020.2/bin"))
    for path in candidates:
        if all((path / (tool + ".bat")).is_file() for tool in ("xvlog", "xelab", "xsim")):
            return path
    raise FileNotFoundError("找不到 Vivado。请将 XILINX_VIVADO 设为 Vivado 安装目录。")


class Stopped(Exception):
    """Application shutdown while waiting for a response."""


class Session:
    """One simulator per window. One outstanding request, acknowledged by seq."""

    def __init__(self, stopped=None):
        self.stopped = stopped or threading.Event()
        self.process = None
        self.frame = None
        self.work = None
        self.last_heartbeat = None

    def _spawn(self, name, *args):
        env = os.environ.copy()
        # Keep the host Qt/Python installation out of Vivado's own runtime.
        for key in ("PYTHONHOME", "PYTHONPATH", "QT_PLUGIN_PATH", "QT_QPA_PLATFORM"):
            env.pop(key, None)
        env["PATH"] = str(self.bin) + os.pathsep + env["PATH"]
        with (self.work / (name + ".txt")).open("wb") as out:
            return subprocess.Popen(
                [str(self.bin / (name + ".bat")), *args],
                cwd=self.work,
                env=env,
                stdin=subprocess.DEVNULL,
                stdout=out,
                stderr=subprocess.STDOUT,
                creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
            )

    def _compile(self, tool, *args):
        if self.stopped.is_set():
            raise Stopped
        result = self._spawn(tool, *args).wait(timeout=150)
        if result:
            raise RuntimeError(f"{tool} 编译失败，日志在 {self.work / (tool + '.txt')}")

    def start(self, progress=lambda text: None):
        self.bin = find_bin()
        base = Path(os.getenv("CPU21_WORK") or tempfile.gettempdir()) / "cpu21_mouse"
        if not str(base).isascii():
            raise RuntimeError("Vivado 需要英文临时路径。请将 CPU21_WORK 设为英文目录。")
        base.mkdir(parents=True, exist_ok=True)
        self.work = Path(tempfile.mkdtemp(dir=base, prefix="run_"))
        inputs = (
            sorted((SRCS / "rtl").glob("*.v"))
            + [SRCS / "board" / f for f in ("cpu21_board_top.v", "cpu21_saolei_rom.vh")]
            + [SRCS / "tb" / "tb_saolei_mouse.v"]
        )
        digest = hashlib.sha256(str(self.bin).encode())
        for f in inputs:
            digest.update(f.name.encode())
            digest.update(f.read_bytes())
        cache = base / ("rtl_" + digest.hexdigest()[:20])
        snapshot = self.work / "xsim.dir" / "mouse"
        if (cache / "xsimk.exe").is_file():
            progress("载入已编译的电路")
            shutil.copytree(cache, snapshot)
        else:
            progress("编译 RISC-V 流水线与外设")
            for f in inputs:
                shutil.copyfile(f, self.work / f.name)
            self._compile(
                "xvlog", "-d", "SAOLEI_ROM", "-i", ".", *(f.name for f in inputs if f.suffix == ".v")
            )
            progress("生成 XSim 仿真快照")
            self._compile("xelab", "-top", "tb_saolei_mouse", "-snapshot", "mouse")
            new = self.work / "compiled"
            shutil.copytree(snapshot, new)
            try:
                new.rename(cache)
            except FileExistsError:  # Two windows built the same circuit.
                pass
        if self.stopped.is_set():
            raise Stopped
        progress("启动 CPU，等待扫雷菜单")
        shutil.copyfile(HERE / "drive.tcl", self.work / "drive.tcl")
        self.heartbeat()
        self.process = self._spawn("xsim", "mouse", "-tclbatch", "drive.tcl")
        return self._receive(0, 90)

    def heartbeat(self):
        now = time.monotonic()
        if self.work and (self.last_heartbeat is None or now - self.last_heartbeat >= 5):
            (self.work / "alive").touch()
            self.last_heartbeat = now

    def _receive(self, seq, timeout=45):
        deadline = time.monotonic() + timeout
        reply = self.work / "reply.dat"
        while not reply.exists():
            if self.stopped.wait(0.004):
                raise Stopped
            if self.process.poll() is not None or time.monotonic() >= deadline:
                raise RuntimeError(f"XSim 已退出或等待超时，请查看 {self.work / 'xsim.txt'}")
        text = reply.read_text(encoding="ascii")
        reply.unlink()
        self.frame = Frame.decode(text, seq)
        return self.frame

    def mouse(self, x, y, button=0):
        """0 = move, 1 = left click, 2 = right click, including release."""
        prev = self.frame
        if not (0 <= x < 40 and 0 <= y < 30 and button in (0, 1, 2)):
            raise ValueError("鼠标坐标超出屏幕")
        if prev.outcome and (x, y) != (prev.x, prev.y):
            raise ValueError("本局结束，光标已锁定")
        if prev.playing:
            lv = prev.level
            if not (lv.left - 1 <= x <= lv.left + lv.width and lv.top - 1 <= y <= lv.top + lv.height):
                raise ValueError("鼠标坐标超出关卡")
        if not button and (x, y) == (prev.x, prev.y):
            return prev
        if self.stopped.is_set():
            raise Stopped
        self.heartbeat()
        seq = prev.seq + 1
        tmp = self.work / "mouse.tmp"
        tmp.write_text(f"{seq} {x} {y} {button}\n", encoding="ascii")
        tmp.replace(self.work / "mouse.req")
        return self._receive(seq)

    def menu(self):
        f = self.frame
        if f.playing:
            if f.outcome:
                self.mouse(f.x, f.y, 1)
            else:
                self.mouse(f.level.left - 1, f.level.top - 1, 1)
        if self.frame.playing:
            raise RuntimeError("固件未返回菜单")
        return self.frame

    def select(self, index):
        self.menu()
        lv = LEVELS[index]
        if self.frame.level != lv:
            self.mouse(19, lv.menu_row, 1)
        if self.frame.level != lv:
            raise RuntimeError("固件未切换难度")
        return self.frame

    def enter(self, index):
        self.select(index)
        frame = self.mouse(19, 20, 1)
        if not frame.playing or frame.level != LEVELS[index]:
            raise RuntimeError("固件未进入所选关卡")
        return frame

    def close(self, keep_logs=False):
        self.stopped.set()
        if self.process:
            (self.work / "close.req").touch()
            try:
                self.process.wait(timeout=8)
            except subprocess.TimeoutExpired:
                # The Tcl idle loop also exits when the heartbeat goes stale.
                return
        if not keep_logs and self.work and self.frame and not (self.work / "frame.tmp").exists():
            # Only the private mkdtemp directory, never the source or build cache.
            shutil.rmtree(self.work, ignore_errors=True)
