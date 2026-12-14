"""Build the signed 16 kHz FPGA ROM from the five bundled mono WAV clips."""
from array import array
from pathlib import Path
import sys
import wave
import math

HERE = Path(__file__).resolve().parent
ROM = HERE.parents[1] / "pipelined-cpu/srcs/pixel/game_sound.mem"
# Keep these slot boundaries in sync with cpu21_game_sound.v.
SLOTS = (("flag", 0, 2048), ("unflag", 2048, 5120), ("win", 5120, 19456),
         ("mine", 19456, 27648), ("loss", 27648, 40960))


def build():
    rom = bytearray(40960)
    for name, start, end in SLOTS:
        with wave.open(str(HERE / (name + ".wav")), "rb") as f:
            if f.getparams()[:3] != (1, 2, 16000) or not 0 < f.getnframes() <= end - start:
                raise ValueError(f"{name}: expected mono 16-bit 16 kHz in its assigned slot")
            samples = array("h", f.readframes(f.getnframes()))
        if sys.byteorder == "big":
            samples.byteswap()
        for i, sample in enumerate(samples):
            rom[start + i] = min(95, max(-95, round(sample / 256))) & 255
    return "".join(f"{b:02x}\n" for b in rom).encode("ascii")


def write_wav(path, samples):
    data = array("h", samples)
    if sys.byteorder == "big":
        data.byteswap()
    with wave.open(str(path), "wb") as f:
        f.setparams((1, 2, 16000, 0, "NONE", "not compressed"))
        f.writeframes(data.tobytes())


def desktop(data):
    pcm = [v * 256 for v in array("b", bytes.fromhex(data.decode("ascii")))]
    write_wav(HERE / "defeat.wav", pcm[19456:])
    # Same eight-note sequence as audio_tick in saolei.c, 12 frames per note.
    def tone(hz, length, gain):
        for i in range(length):
            phase = 2 * math.pi * hz * i / 16000
            env = min(1, i / 64, (length - 1 - i) / 170) * (1 - 0.5 * i / length)
            yield round(gain * env * (math.sin(phase) + 0.2 * math.sin(3 * phase)))
    write_wav(HERE / "music.wav", (s for hz in (262, 330, 392, 523, 440, 392, 330, 294)
                                   for s in tone(hz, 3226, 8500)))
    write_wav(HERE / "open.wav", tone(1047, 560, 9000))
    write_wav(HERE / "select.wav", tone(659, 1440, 9000))


if __name__ == "__main__":
    data = build()
    if "--check" in sys.argv:
        if ROM.read_bytes() != data:
            raise SystemExit("game_sound.mem is stale")
    else:
        ROM.write_bytes(data)
        desktop(data)
    print("OK 40960 samples")
