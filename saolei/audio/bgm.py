"""Pack the desktop loop into a 4-bit IMA ADPCM stream for the FPGA."""
from array import array
from pathlib import Path
import math
import sys
import wave

HERE = Path(__file__).resolve().parent
PIXEL = HERE.parents[1] / "pipelined-cpu/srcs/pixel"
STEPS = (
    7,8,9,10,11,12,13,14,16,17,19,21,23,25,28,31,34,37,41,45,50,55,60,66,
    73,80,88,97,107,118,130,143,157,173,190,209,230,253,279,307,337,371,408,
    449,494,544,598,658,724,796,876,963,1060,1166,1282,1411,1552,1707,1878,
    2066,2272,2499,2749,3024,3327,3660,4026,4428,4871,5358,5894,6484,7132,
    7845,8630,9493,10442,11487,12635,13899,15289,16818,18500,20350,22385,
    24623,27086,29794,32767)


def music_samples(stride):
    with wave.open(str(HERE / "music.wav"), "rb") as f:
        if f.getparams()[:3] != (1, 2, 31250):
            raise ValueError("music.wav must be mono 16-bit PCM, 31250 Hz")
        raw = array("h", f.readframes(f.getnframes()))
    if sys.byteorder == "big":
        raw.byteswap()
    if not 32 <= len(raw) <= stride * (32768 - 1) * 8:
        raise ValueError("Music exceeds the 128 KiB FPGA allocation or is too short")
    # Circular low-pass filter before decimation, including the loop boundary.
    taps = []
    cutoff = 0.872 / stride
    for i in range(-31, 32):
        v = math.sin(cutoff * math.pi * i) / (math.pi * i) if i else cutoff
        taps.append(v * (0.54 + 0.46 * math.cos(math.pi * i / 31)))
    scale = sum(taps)
    padded = raw[-31:] + raw + raw[:31]
    for i in range(0, len(raw), stride):
        yield round(sum(x * w for x, w in zip(padded[i:i+63], taps)) / scale)


def transition(index, mag):
    step = STEPS[index]
    delta = step >> 3
    for bit in range(3):
        if mag & (4 >> bit):
            delta += step >> bit
    index += (-1,-1,-1,-1,2,4,6,8)[mag]
    return min(88, max(0, index)), delta


def encode():
    table = [transition(i, m) for i in range(89) for m in range(8)]
    words = [0] * 32768
    idx = pred = 0
    with wave.open(str(HERE / "music.wav"), "rb") as f:
        stride = 2 if f.getnframes() <= 2 * 32767 * 8 else 4
    for n, sample in enumerate(music_samples(stride), 8):
        d = abs(sample - pred)
        step = STEPS[idx]
        code = 8 if sample < pred else 0
        for bit in range(3):
            if d >= step >> bit:
                code |= (4 >> bit)
                d -= step >> bit
        idx, delta = table[8*idx + (code & 7)]
        pred = min(32767, max(-32768, pred + (-delta if code & 8 else delta)))
        words[n//8] |= code << (4 * (n % 8))
    # Bit 31 selects 15625 Hz. Older, longer tracks use 7812.5 Hz.
    words[0] = n | ((stride == 2) << 31)
    return {"bgm.mem": "".join(f"{v:08x}\n" for v in words),
            "bgm_steps.mem": "".join(f"{i:02x}{d:04x}\n" for i,d in table + [(0,0)]*(1024-len(table)))}


def build_music(check=False):
    for name, text in encode().items():
        path = PIXEL / name
        if check:
            if path.read_text(encoding="ascii") != text:
                raise ValueError(f"{name} is stale")
        else:
            path.write_bytes(text.encode("ascii"))


def check_capture(work):
    """Decode independently of the hardware table and compare every 6-bit sample."""
    words = [int(n, 16) for n in (work / "bgm.mem").read_bytes().split()]
    capture = bytes.fromhex((work / "music_capture.hex").read_text("ascii"))
    pred = idx = 0
    expected = bytearray()
    for pos in range(8, (words[0] & 0x3ffff) + 1):
        code = (words[pos // 8] >> (pos % 8 * 4)) & 15
        step = STEPS[idx]
        change = step // 8 + (step if code & 4 else 0)
        change += (step // 2 if code & 2 else 0) + (step // 4 if code & 1 else 0)
        pred = max(-32768, min(32767, pred + (-change if code & 8 else change)))
        idx = max(0, min(88, idx + (-1,-1,-1,-1,2,4,6,8)[code & 7]))
        expected.append((pred >> 10) & 63)
    if capture != expected * 2 or len(set(expected)) < 8:
        raise ValueError("BGM capture differs from reference, is silent, or did not loop")
    print(f"PASS {len(capture)} decoded samples, two identical loops")


if __name__ == "__main__":
    build_music("--check" in sys.argv)
