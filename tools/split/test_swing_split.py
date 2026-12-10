"""Synthetic checks for swing_split.py (same clips as CoachMeCore/Tests/DiagnosisTests/SwingSplitterTests.swift).

Run: python3 -I tools/split/test_swing_split.py
"""
import sys
import unittest
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import swing_split as ss  # noqa: E402


def swing(frames=90, dx=0.0, dy=0.0):
    """Hands at hip height, up above the shoulders, back down through impact, up to a finish."""
    lm = np.zeros((frames, 33, 3))
    for f in range(frames):
        lm[f, ss.LS] = (190 + dx, 200 + dy, 1); lm[f, ss.RS] = (210 + dx, 200 + dy, 1)
        lm[f, ss.LH] = (190 + dx, 300 + dy, 1); lm[f, ss.RH] = (210 + dx, 300 + dy, 1)
        if f < 20:
            y = 310
        elif f < 45:
            y = 310 - 150 * (f - 20) / 25
        elif f < 55:
            y = 160 + 150 * (f - 45) / 10
        elif f < 70:
            y = 310 - 160 * (f - 55) / 15
        else:
            y = 150
        lm[f, ss.LW] = (240 + dx, y + dy, 1); lm[f, ss.RW] = (244 + dx, y + dy, 1)
    return lm


def lowering(frames=60):
    """Finish -> lower the club -> stand at address."""
    lm = np.repeat(swing(1), frames, axis=0)
    y = 150 + 160 * np.minimum(1, np.arange(frames) / 40)
    lm[:, ss.LW, 1] = y
    lm[:, ss.RW, 1] = y
    return lm


def three_swings():
    return np.concatenate([swing(), lowering(), swing(), lowering(), swing()])


class FindSwingsTests(unittest.TestCase):
    def test_one_swing(self):
        found = ss.find_swings(swing(), fps=30)
        self.assertEqual(len(found), 1)
        address, top, impact = found[0]
        self.assertLessEqual(address, 21)
        self.assertAlmostEqual(top, 45, delta=2)
        self.assertAlmostEqual(impact, 55, delta=2)

    def test_three_swings_in_order(self):
        found = ss.find_swings(three_swings(), fps=30)
        self.assertEqual(len(found), 3)
        for a, t, i in found:
            self.assertLess(a, t)
            self.assertLess(t, i)
        for prev, nxt in zip(found, found[1:]):
            self.assertLess(prev[2], nxt[0])

    def test_standing_still_or_too_short_is_no_swing(self):
        self.assertEqual(ss.find_swings(np.repeat(swing(1), 120, axis=0), fps=30), [])
        self.assertEqual(ss.find_swings(swing()[:9], fps=30), [])

    def test_no_trunk_is_no_swing(self):
        lm = swing()
        lm[:, [ss.LS, ss.RS, ss.LH, ss.RH], 2] = 0
        self.assertEqual(ss.find_swings(lm, fps=30), [])

    def test_position_in_the_picture_does_not_matter(self):
        lm = three_swings()
        moved = three_swings()
        moved[:, :, 0] += 123.0
        moved[:, :, 1] -= 45.0
        self.assertEqual(ss.find_swings(moved, fps=30), ss.find_swings(lm, fps=30))

    def test_double_frame_rate_finds_the_same_swings(self):
        lm = three_swings()
        at30 = ss.find_swings(lm, fps=30)
        at60 = ss.find_swings(np.repeat(lm, 2, axis=0), fps=60)
        self.assertEqual(len(at60), len(at30))
        for a, b in zip(at30, at60):
            for x, y in zip(a, b):
                self.assertAlmostEqual(y / 2, x, delta=2)

    def test_one_hidden_wrist_at_the_top_does_not_move_the_top(self):
        lm = swing()
        base = ss.find_swings(lm, fps=30)
        lm[40:50, ss.RW, :2] = np.nan
        self.assertEqual(ss.find_swings(lm, fps=30), base)


class WindowsTests(unittest.TestCase):
    def test_fewer_than_two_swings_is_analysed_whole(self):
        self.assertEqual(ss.windows([], 90, 30), [])
        self.assertEqual(ss.windows([(20, 45, 55)], 90, 30), [])
        self.assertEqual(len(ss.windows([(20, 45, 55)], 90, 30, single=True)), 1)
        self.assertEqual(ss.windows([], 90, 30, single=True), [])

    def test_windows_hold_their_swing_stay_in_the_clip_and_never_overlap(self):
        lm = three_swings()
        found = ss.find_swings(lm, fps=30)
        wins = ss.windows(found, len(lm), 30)
        self.assertEqual(len(wins), 3)
        for (a, _, i), (start, end) in zip(found, wins):
            self.assertTrue(0 <= start <= a)
            self.assertTrue(i < end <= len(lm))
        for (_, end), (start, _) in zip(wins, wins[1:]):
            self.assertLessEqual(end, start)

    def test_slow_motion_swing_gets_wider_padding(self):
        fps = 30
        real = ss.windows([(100, 120, 130)], 10_000, fps, single=True)[0]
        took = int(ss.SLOW_SWING_S * 3 * fps)
        slow = ss.windows([(100, 100 + took * 2 // 3, 100 + took)], 10_000, fps, single=True)[0]
        self.assertGreater(100 - slow[0], 100 - real[0])
        self.assertGreater(slow[1] - (100 + took), real[1] - 130)

    def test_padding_is_clipped_at_both_ends(self):
        self.assertEqual(ss.windows([(0, 5, 8)], 9, 30, single=True), [(0, 9)])


if __name__ == "__main__":
    unittest.main(verbosity=2)
