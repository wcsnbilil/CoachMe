"""Properties of app_selector on random input and on the committed GolfDB split 1 probabilities.

Run: python3 -I tools/benchmark/test_selector_properties.py
"""
import itertools
import math
import random
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools" / "benchmark"))
sys.path.insert(0, str(ROOT / "tools" / "baseline"))
import app_selector  # noqa: E402
from app_selector import EVENTS, SwingNetEventSelector, ordered  # noqa: E402
import regress_phases  # noqa: E402

FLOOR = app_selector._T["probabilityFloor"]
MIN_MEAN_LOG = app_selector._T["minMeanLogProbability"]
BACKGROUND = [0.0] * EVENTS + [1.0]


def brute_force(rows):
    def score(frames):
        return math.prod(max(rows[f][e], FLOOR) for e, f in enumerate(frames))
    return list(max(itertools.combinations(range(len(rows)), EVENTS), key=score))


def keyframes(rows, start=0.0, step=1 / 30):
    s = SwingNetEventSelector()
    for i, row in enumerate(rows):
        s.append(row, start + i * step)
    return s.keyframes()


class RandomInputTests(unittest.TestCase):
    def test_picks_the_best_increasing_frames(self):
        rng = random.Random(7)
        for trial in range(300):
            n = rng.randint(EVENTS, 12)
            rows = [[rng.random() for _ in range(EVENTS)] + [0.0] for _ in range(n)]
            frames, product = ordered(rows)
            self.assertEqual(frames, brute_force(rows), f"trial {trial}")
            self.assertTrue(all(a < b for a, b in zip(frames, frames[1:])))
            self.assertAlmostEqual(product, math.prod(max(rows[f][e], FLOOR) for e, f in enumerate(frames)))

    def test_floored_scores_still_give_increasing_frames(self):
        rng = random.Random(11)
        for _ in range(100):
            rows = [[rng.choice([0.0, 0.0, rng.random()]) for _ in range(EVENTS)] + [0.0]
                    for _ in range(rng.randint(EVENTS, 30))]
            frames, _ = ordered(rows)
            self.assertEqual(len(frames), EVENTS)
            self.assertTrue(all(a < b for a, b in zip(frames, frames[1:])))

    def test_confidence_limit_is_the_geometric_mean_of_the_eight_picks(self):
        just_above = math.exp(MIN_MEAN_LOG) * 1.01
        just_below = math.exp(MIN_MEAN_LOG) * 0.99
        diagonal = [[v if e == i else 0.0 for e in range(EVENTS)] + [1 - v] for i, v in enumerate([just_above] * EVENTS)]
        self.assertEqual(len(keyframes(diagonal)), 7)
        diagonal = [[v if e == i else 0.0 for e in range(EVENTS)] + [1 - v] for i, v in enumerate([just_below] * EVENTS)]
        self.assertEqual(keyframes(diagonal), {})

    def test_mid_follow_through_is_ordered_but_not_shown(self):
        rows = [[1.0 if e == i else 0.0 for e in range(EVENTS)] + [0.0] for i in range(EVENTS)]
        marks = keyframes(rows, step=1)
        self.assertEqual(list(marks), ["address", "takeaway", "midBackswing", "top", "midDownswing", "impact", "finish"])
        self.assertEqual(marks["finish"][0], 7)


class GolfDBSplit1Tests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.clips = [(swing, probs.tolist()) for swing, probs in regress_phases.load()]
        assert len(cls.clips) == 350, len(cls.clips)

    def test_background_frames_before_or_after_only_shift_the_picks(self):
        pad = [BACKGROUND] * 10
        differ = []
        for swing, rows in self.clips:
            frames, product = ordered(rows)
            before, p1 = ordered(pad + rows)
            after, p2 = ordered(rows + pad)
            if [f - 10 for f in before] != frames or after != frames or p1 != product or p2 != product:
                differ.append(swing["id"])
        self.assertEqual(differ, [])

    def test_frame_rate_and_start_time_do_not_change_which_frames_are_picked(self):
        differ = []
        for swing, rows in self.clips:
            a = keyframes(rows)
            b = keyframes(rows, start=12.5, step=1 / 240)
            if set(a) != set(b) or any(round(a[k][0] * 30) != round((b[k][0] - 12.5) * 240) for k in a):
                differ.append(swing["id"])
        self.assertEqual(differ, [])


if __name__ == "__main__":
    unittest.main(verbosity=2)
