"""python tools/robustness/test_crop_bias.py"""
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
from crop_bias import OUTSIDE, pixels, stats, summary, widen  # noqa: E402


def row(label, whole, crop):
    def j(ph, off, verdict):
        return {"phases": ph, "verdict": verdict, "offset": off, "reason": ""}
    return {"label": j([10, 40, 50], *label), "whole": j(*whole), "crop": j(*crop)}


def test_summary():
    rows = [row((0.2, OUTSIDE), ([10, 40, 50], 0.2, OUTSIDE), ([14, 41, 50], 0.05, "路径在职业范围内")),
            row((0.0, "路径在职业范围内"), (None, None, "无法判断"), ([8, 40, 49], 0.1, "路径在职业范围内"))]
    s = summary(rows)
    assert s["whole"]["no_phases"] == 1 and s["crop"]["no_phases"] == 0
    assert s["crop"]["keyframe_error_frames"]["address"]["mean"] == 1.0
    assert s["crop"]["offset_minus_label_offset"]["mean"] == -0.025
    assert s["crop"]["outside_lost"] == 1 and s["whole"]["outside_lost"] == 0
    assert s["crop_minus_whole_offset"] == stats([-0.15])


def test_pixels_and_widen():
    lms = pixels([[], [[0.5, 0.25, 0.9, 1.0]] * 33], 200, 100)
    assert np.isnan(lms[0]).all() and list(lms[1][0]) == [100.0, 25.0, 0.9]
    assert widen([np.zeros((160, 160, 3), np.uint8)] * 2)[0].shape == (720, 1280, 3)


if __name__ == "__main__":
    for name, fn in list(globals().items()):
        if name.startswith("test_"):
            fn()
    print("ok")
