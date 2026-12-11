"""python tools/robustness/test_phase_stress.py"""
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
from phase_stress import CANVAS, PAD_FRAMES, condition, score  # noqa: E402

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "benchmark"))
from auto_zoom import crop_frames, motion_box, to_frame  # noqa: E402

FRAMES = [np.full((160, 160, 3), i, np.uint8) for i in range(90)]
EVENTS = np.array([10, 20, 30, 40, 45, 50, 60, 80])


def test_fps_and_interp():
    f, e, k = condition("fps10", FRAMES, EVENTS)
    assert len(f) == 30 and k == 1 and list(e[:2]) == [3, 7]
    f, e, k = condition("fps10_interp", FRAMES, EVENTS)
    assert len(f) == 88 and k == 3 and f[1][0, 0, 0] == 1 and f[3][0, 0, 0] == 3


def test_small_and_trim():
    f, _, _ = condition("tiny", FRAMES, EVENTS)
    assert f[0].shape[:2] == CANVAS
    f, _, _ = condition("portrait_aspectcrop", FRAMES, EVENTS)
    assert f[0].shape[:2] == (1280, 720)
    f, e, _ = condition("fromtakeaway_pad", FRAMES, EVENTS)
    assert len(f) == 70 + PAD_FRAMES and e[1] == PAD_FRAMES and f[0][0, 0, 0] == 20


def test_cut_oblique_toimpact():
    f, _, _ = condition("cuttop", FRAMES, EVENTS)
    assert f[0].shape == (128, 160, 3)
    f, _, _ = condition("oblique20", FRAMES, EVENTS)
    assert f[0].shape == (160, 160, 3) and f[5][80, 80, 0] == 5
    f, e, _ = condition("toimpact", FRAMES, EVENTS)
    assert len(f) == 56 and list(e) == list(EVENTS)


def test_motion_box_finds_the_mover():
    frames = []
    for t in range(20):
        img = np.full((720, 1280, 3), 90, np.uint8)
        x = 600 + int(60 * np.sin(t / 3))
        img[300:420, x:x + 30] = 250
        frames.append(img)
    x, y, w, h = box = motion_box(frames)
    assert 0.35 < x < 0.5 and 0.3 < y < 0.45 and w < 0.25 and h < 0.45
    assert crop_frames(frames, box)[0].shape[:2] == (int(720 * h), int(1280 * w))
    assert motion_box([np.full((720, 1280, 3), 90, np.uint8)] * 10) is None
    assert to_frame([[[0.5, 0.5, 1, 1]]], (0.2, 0.4, 0.1, 0.2)) == [[[0.25, 0.5, 1, 1]]]


def test_score_maps_back():
    marks = {"address": 30, "takeaway": 60, "midBackswing": 90, "top": 120, "midDownswing": 135, "impact": 150,
             "finish": 240}
    r = score(marks, EVENTS, 3)
    assert all(r["correct"].values())
    assert not any(score({}, EVENTS, 1)["correct"].values())


if __name__ == "__main__":
    for name, fn in list(globals().items()):
        if name.startswith("test_"):
            fn()
    print("ok")
