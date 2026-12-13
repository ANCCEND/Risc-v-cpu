"""Decode the simulator's sampled RGB444 pins; no desktop drawing code."""

import re
import struct
import zlib
from pathlib import Path


def save_png(file, rgb):
    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data))

    scanlines = b"".join(b"\0" + rgb[y * 1920 : (y + 1) * 1920] for y in range(480))
    file.write_bytes(
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", struct.pack(">IIBBBBB", 640, 480, 8, 2, 0, 0, 0))
        + chunk(b"IDAT", zlib.compress(scanlines, 9))
        + chunk(b"IEND", b"")
    )


def decode(path):
    lines = path.read_bytes().splitlines()
    if len(lines) != 480 or any(len(row) != 1920 for row in lines):
        raise ValueError(f"Incomplete video frame: {path}")
    codes = b"".join(lines)
    rgb = bytes(int(chr(ch), 16) * 17 for ch in codes)
    save_png(path.with_suffix(".png"), rgb)
    crc = 0xFFFFFFFF
    for pos in range(0, len(codes), 3):
        crc = (
            ((crc << 1) & 0xFFFFFFFF) ^ (0x04C11DB7 if crc >> 31 else 0) ^ int(codes[pos : pos + 3], 16)
        )
    return f"{crc:08x}"


def simulate(work, srcs, run, victory=False):
    import shutil

    shutil.copyfile(srcs / "tb/tb_saolei_video.v", work / "tb_saolei_video.v")
    rtl = sorted("rtl/" + f.name for f in (work / "rtl").glob("*.v"))
    defines = ["-d", "CHECK_VICTORY"] if victory else []
    run(
        work,
        "xvlog",
        "-d",
        "SAOLEI_ROM",
        "-d",
        "SAOLEI_PIXEL",
        *defines,
        "-i",
        "board",
        "-i",
        "rtl",
        *rtl,
        "board/cpu21_board_top.v",
        "tb_saolei_video.v",
    )
    run(work, "xelab", "-top", "tb_saolei_video", "-snapshot", "video")
    (work / "run.tcl").write_text("run all\nquit\n", encoding="ascii")
    data = run(work, "xsim", "video", "-tclbatch", "run.tcl")
    count = 3 if victory else 8
    if f"PASS {count} complete VGA" not in data:
        raise RuntimeError("Incomplete board simulation")
    frames = re.findall(r"FRAME (\w+\.rgb) .*SIG=([0-9a-fA-F]+)", data)
    if len(frames) != count:
        raise ValueError("Incorrect frame count")
    for name, sig in frames:
        actual = decode(work / name)
        if actual != sig.lower():
            raise ValueError(f"{name}: RGB checksum {actual} differs from hardware {sig}")
        print(name, actual)
    print("PASS scanout and signatures")


if __name__ == "__main__":
    import sys

    for f in Path(sys.argv[1]).glob("*.rgb"):
        print(f.name, decode(f))
