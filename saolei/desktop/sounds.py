"""Play sounds for committed XSim results, not speculative mouse input."""
from pathlib import Path
from PyQt5.QtCore import QUrl
from simulator import WIN, LOSS


def cue_for(op, previous, current):
    if op in ("menu", "enter", "select"):
        return "select"
    if op != "click" or not previous or previous.outcome:
        return None
    if current.outcome == WIN:
        return "win"
    if current.outcome == LOSS:
        return "defeat"
    if current.remaining != previous.remaining:
        return "flag" if current.remaining < previous.remaining else "unflag"
    return "open" if current.opened > previous.opened else None


class Sounds:
    def __init__(self, parent):
        self.clips = {}
        self.current = None
        self.levels = {"music": 2, "effects": 2}
        try:
            from PyQt5.QtMultimedia import QSoundEffect
        except ImportError:
            return
        root = Path(__file__).resolve().parents[1] / "audio"
        for name in ("music", "flag", "unflag", "defeat", "win", "open", "select"):
            clip = QSoundEffect(parent)
            clip.setSource(QUrl.fromLocalFile(str(root / (name + ".wav"))))
            self.clips[name] = clip
        self.clips["music"].setLoopCount(QSoundEffect.Infinite)
        for channel, value in self.levels.items():
            self.set_level(channel, value)

    def set_level(self, channel, value):
        self.levels[channel] = value
        for name, clip in self.clips.items():
            if (name == "music") == (channel == "music"):
                clip.setVolume((0, 0.12, 0.32, 0.65)[value])

    def update(self, op, previous, frame):
        if not self.clips:
            return
        if op == "boot":
            self.clips["music"].play()
        cue = cue_for(op, previous, frame)
        if cue:
            if self.current:
                self.current.stop()
            self.current = self.clips[cue]
            if self.levels["effects"]:
                self.current.play()

    def stop(self):
        for clip in self.clips.values():
            clip.stop()
