"""Compare RGB444 frames from XSim with VIO observations, accounting for live time.

All board pixels, including the minefield, come from actual XSim pin captures.
Only the time and input-source indicator are set from the hardware sample.
"""

from pathlib import Path
import argparse
from verify_video import save_png

ART = Path(__file__).resolve().parents[2] / "pipelined-cpu/srcs/pixel"


def rom(name):
    return [int(v, 16) for v in (ART / f"pixel_{name}.mem").read_bytes().split()]


def read_samples(log):
    for line in log.read_text(encoding="utf8", errors="replace").splitlines():
        if line.startswith("SAMPLE "):
            _, name, *pairs = line.split()
            yield name, dict(item.split("=", 1) for item in pairs)


def scan(directory, tag, sample, output):
    lines = (directory / f"{tag}.rgb").read_bytes().splitlines()
    if len(lines) != 480 or any(len(line) != 1920 for line in lines):
        raise ValueError(f"Bad frame size: {tag}")
    data = [int(line[x : x + 3], 16) for line in lines for x in range(0, 1920, 3)]
    indices, atlas, palette = map(rom, ("map", "atlas", "palette"))

    def patch(x, y, width, height, start):
        for v in range(height):
            for u in range(width):
                tid = indices[start + (v // 8) * (width // 8) + u // 8]
                word = atlas[8 * tid + v % 8]
                data[(y + v) * 640 + x + u] = palette[(word >> (8 * (u % 8))) & 255]

    patch(416, 8, 96, 16, 30244 + 24 * int(sample["hid"]))
    if int(sample["scene"]) >= 3:
        for i, digit in enumerate(sample["timer"]):
            patch(400 + 16 * (i + (i >= 2)), 72, 16, 16, 29824 + 4 * int(digit))
    sig = 0xFFFFFFFF
    for px in data:
        sig = ((sig << 1) & 0xFFFFFFFF) ^ (0x04C11DB7 if sig >> 31 else 0) ^ px
    actual = sample["rgb"].upper()
    expected = f"{sig:08X}"
    print(f"{tag:12}  XSim+HUD={expected}  FPGA={actual}  time={sample['timer']}")
    if expected != actual:
        raise RuntimeError(f"RGB signature mismatch: {tag}")
    if output:
        rgb = bytes(17 * ((px >> shift) & 15) for px in data for shift in (8, 4, 0))
        save_png(output / f"{tag}.png", rgb)


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("log", type=Path)
    p.add_argument("sim", type=Path)
    p.add_argument("victory", type=Path)
    p.add_argument("--save", type=Path)
    args = p.parse_args()
    if args.save:
        args.save.mkdir(parents=True, exist_ok=True)
    samples = dict(read_samples(args.log))
    for frame, key in [
        ("menu", "initial"),
        ("easy_menu", "easy_menu"),
        ("easy", "easy"),
        ("normal", "normal"),
        ("hard", "hard"),
        ("menu", "restored"),
    ]:
        scan(args.sim, frame, samples[key], args.save)
    for frame, key, count in [
        ("easy21", "tile_0", 21),
        ("easy62", "tile_80", 62),
        ("win", "frozen", 71),
    ]:
        if int(samples[key]["open"]) != count:
            raise ValueError(f"Wrong open count {samples[key]['open']}, expected {count}")
        scan(args.victory, frame, samples[key], args.save)
    print("PASS 9 FPGA vs XSim RGB checks")
