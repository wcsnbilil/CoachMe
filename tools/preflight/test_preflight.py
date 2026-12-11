"""Synthetic checks for preflight.py (same cases as CoachMeCore/Tests/DiagnosisTests/PreflightTests.swift).

Run: python3 -I tools/preflight/test_preflight.py
"""
import sys
import unittest
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools" / "preflight"))
sys.path.insert(0, str(ROOT / "tools" / "faults"))
import path_fault  # noqa: E402
import preflight as pre  # noqa: E402
from test_path_fault import make_swing  # noqa: E402


def standing(width=0.02):
    """Golfer standing down the line: shoulders and hips nearly on top of each other, hands below the hips."""
    p = np.full((33, 3), np.nan)
    torso = 120.0
    p[pre.LS] = (360 - width * torso / 2, 400, 1); p[pre.RS] = (360 + width * torso / 2, 400, 1)
    p[pre.LH] = (360 - width * torso / 2, 520, 1); p[pre.RH] = (360 + width * torso / 2, 520, 1)
    p[pre.LW] = (380, 600, 1); p[pre.RW] = (382, 602, 1)
    return p


def clip(pose, count=16):
    return np.stack([pose] * count)


class SampleTests(unittest.TestCase):
    def test_short_clip_uses_every_frame(self):
        self.assertEqual(pre.sample_indices(5), [0, 1, 2, 3, 4])
        self.assertEqual(pre.sample_indices(0), [])

    def test_samples_span_the_clip_in_order(self):
        s = pre.sample_indices(300)
        self.assertEqual(len(s), pre.QUICK_SAMPLES)
        self.assertEqual((s[0], s[-1]), (0, 299))
        self.assertEqual(s, sorted(set(s)))


class QuickTests(unittest.TestCase):
    def test_down_the_line_passes(self):
        r = pre.quick(clip(standing()), duration=3)
        self.assertTrue(r["ok"])
        self.assertAlmostEqual(r["width"], 0.02, places=3)

    def test_too_short(self):
        self.assertEqual(pre.quick(clip(standing()), duration=pre.MIN_SECONDS - 0.01)["reason"], "duration")
        self.assertTrue(pre.quick(clip(standing()), duration=pre.MIN_SECONDS)["ok"])

    def test_nobody(self):
        self.assertEqual(pre.quick(clip(np.full((33, 3), np.nan)), duration=3)["reason"], "person")
        self.assertEqual(pre.quick(np.zeros((0, 33, 3)), duration=3)["reason"], "person")

    def test_half_the_samples_with_a_pose_is_enough(self):
        samples = clip(standing())
        samples[: len(samples) // 2] = np.nan
        self.assertTrue(pre.quick(samples, duration=3)["ok"])
        samples[: len(samples) // 2 + 1] = np.nan
        self.assertEqual(pre.quick(samples, duration=3)["reason"], "person")

    def test_no_trunk(self):
        p = standing()
        p[[pre.LS, pre.RS, pre.LH, pre.RH], 2] = 0.1
        self.assertEqual(pre.quick(clip(p), duration=3)["reason"], "body")

    def test_one_shoulder_and_one_hip_is_a_trunk(self):
        p = standing()
        p[[pre.RS, pre.LH], 2] = 0.1
        self.assertNotEqual(pre.quick(clip(p), duration=3)["reason"], "body")

    def test_face_on_is_refused_but_one_narrow_sample_is_enough(self):
        self.assertEqual(pre.quick(clip(standing(width=0.8)), duration=3)["reason"], "camera")
        samples = clip(standing(width=0.8))
        samples[3] = standing(width=0.3)
        self.assertTrue(pre.quick(samples, duration=3)["ok"])

    def test_hands_above_the_hips_are_not_a_standing_sample(self):
        p = standing(width=0.8)
        p[[pre.LW, pre.RW], 1] = 300
        r = pre.quick(clip(p), duration=3)
        self.assertTrue(r["ok"])
        self.assertIsNone(r["width"])

    def test_other_people_are_reported_not_refused(self):
        r = pre.quick(clip(standing()), duration=3, people=2)
        self.assertTrue(r["ok"])
        self.assertEqual(r["people"], 2)

    def test_width_scale_free(self):
        a = pre.quick(clip(standing(width=0.3)), duration=3)["width"]
        p = standing(width=0.3)
        p[:, :2] *= 3
        self.assertEqual(pre.quick(clip(p), duration=3)["width"], a)


class EarlySetupTests(unittest.TestCase):
    def test_bad_phase_order(self):
        lm, a, t, i = make_swing()
        self.assertEqual(pre.early_setup(lm, t, t, i), "阶段顺序不对")
        self.assertEqual(pre.early_setup(lm, a, i, i), "阶段顺序不对")

    def test_not_enough_frames_yet_is_no_decision(self):
        lm, a, t, i = make_swing(shoulder_width=0.9)
        self.assertIsNone(pre.early_setup(lm[:t], a, t, i))

    def test_needs_frames_past_the_top(self):
        lm, a, t, i = make_swing()
        self.assertGreater(pre.early_frames(a, t, i), t)

    def test_agrees_with_the_full_analysis_on_synthetic_swings(self):
        cases = {
            "clean": make_swing(loop=0.3),
            "camera": make_swing(shoulder_width=0.9),
            "lefty": make_swing(loop=-0.3, lefty=True),
        }
        hidden = make_swing(frames=120)
        hidden[0][:, [pre.LW, pre.RW], 2] = 0.0
        cases["wrists"] = hidden
        no_trunk = make_swing()
        no_trunk[0][:, [pre.LS, pre.RS, pre.LH, pre.RH], 2] = 0.0
        cases["trunk"] = no_trunk
        for name, (lm, a, t, i) in cases.items():
            full = path_fault.analyze(lm, a, t, i)
            early = pre.early_setup(lm, a, t, i)
            with self.subTest(name):
                if early is None:
                    continue
                self.assertEqual(full["verdict"], pre.REFUSED)
                self.assertEqual(full["reason"], early)
        self.assertIsNone(pre.early_setup(*cases["clean"]))
        self.assertEqual(pre.early_setup(*cases["camera"]), path_fault.analyze(*cases["camera"])["reason"])
        self.assertIsNotNone(pre.early_setup(*cases["wrists"]))
        self.assertIsNotNone(pre.early_setup(*cases["trunk"]))


if __name__ == "__main__":
    unittest.main(verbosity=2)
