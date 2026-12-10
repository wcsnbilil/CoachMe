"""Properties of path_fault.analyze and preflight.early_setup on the committed GolfDB 400 landmarks.

The verdict must not depend on where the golfer stands in the picture, on the video's resolution, on
which way the picture faces, or on which arm the pose model calls left. The quick and early retake
checks may only refuse a swing that the full analysis also refuses.

Run: python3 -I tools/faults/test_golfdb_invariance.py
"""
import sys
import unittest
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
for sub in ("faults", "baseline", "preflight"):
    sys.path.insert(0, str(ROOT / "tools" / sub))
import path_fault  # noqa: E402
import preflight  # noqa: E402
import regress  # noqa: E402

REFUSED = "无法判断"
LEFT_RIGHT = [(1, 4), (2, 5), (3, 6), (7, 8), (9, 10), (11, 12), (13, 14), (15, 16), (17, 18), (19, 20),
              (21, 22), (23, 24), (25, 26), (27, 28), (29, 30), (31, 32)]
DOWNSWING_ONLY = {"下杆有一段双手追踪丢失或乱跳", "下杆轨迹在参考高度上取不到足够的点"}


def summary(result):
    offset = result.get("offset")
    return (result["verdict"], result.get("reason"), result.get("confidence"),
            None if offset is None else float(offset), result.get("side"))


def swap_left_right(lm):
    out = lm.copy()
    for a, b in LEFT_RIGHT:
        out[:, [a, b]] = out[:, [b, a]]
    return out


def mirror(lm, width):
    out = lm.copy()
    out[:, :, 0] = width - out[:, :, 0]
    return out


class GolfDBInvarianceTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.clips = []
        for swing, lm in regress.load():
            e = swing["events"]
            phases = (e[regress.ADDRESS], e[regress.TOP], e[regress.IMPACT])
            cls.clips.append((swing, lm, phases, summary(path_fault.analyze(lm, *phases))))
        assert len(cls.clips) == 400, len(cls.clips)

    def check(self, name, change, same):
        differ = []
        for swing, lm, phases, base in self.clips:
            got = summary(path_fault.analyze(change(swing, lm), *phases))
            if not same(base, got):
                differ.append(f"{swing['name']}: {base} -> {got}")
        self.assertEqual(differ, [], f"{name}: {len(differ)} clips changed\n" + "\n".join(differ[:10]))

    def test_moving_the_golfer_in_the_picture_changes_nothing(self):
        def shift(_, lm):
            out = lm.copy()
            out[:, :, 0] += 137.25
            out[:, :, 1] -= 58.5
            return out
        self.check("translate", shift, lambda a, b: a[:3] == b[:3] and a[4] == b[4]
                   and (a[3] is None) == (b[3] is None) and (a[3] is None or abs(a[3] - b[3]) < 1e-9))

    def test_a_higher_resolution_copy_gives_the_same_result(self):
        def double(_, lm):
            out = lm.copy()
            out[:, :, :2] *= 2
            return out
        self.check("scale", double, lambda a, b: a[:3] == b[:3] and a[4] == b[4]
                   and (a[3] is None) == (b[3] is None) and (a[3] is None or abs(a[3] - b[3]) < 1e-9))

    def test_a_mirrored_picture_is_the_same_swing_from_the_other_side(self):
        def flipped(a, b):
            return a[:3] == b[:3] and (a[4] is None) == (b[4] is None) and (a[4] is None or a[4] == -b[4]) \
                and (a[3] is None) == (b[3] is None) and (a[3] is None or abs(a[3] - b[3]) < 1e-9)
        self.check("mirror", lambda swing, lm: mirror(lm, swing["width"]), flipped)

    def test_left_right_labels_from_the_model_do_not_matter(self):
        self.check("swap", lambda _, lm: swap_left_right(lm), lambda a, b: a == b)

    def test_early_refusal_is_always_a_full_refusal(self):
        problems = []
        refused_early = 0
        for swing, lm, phases, base in self.clips:
            early = preflight.early_setup(lm, *phases)
            if early is None:
                continue
            refused_early += 1
            if base[0] != REFUSED:
                problems.append(f"{swing['name']}: early {early}, full {base[0]}")
            elif base[1] != early and base[1] not in DOWNSWING_ONLY:
                problems.append(f"{swing['name']}: early {early}, full {base[1]}")
        self.assertGreater(refused_early, 0, "数据里应有被提前拒判的杆，否则这条检查没有意义")
        self.assertEqual(problems, [], "\n".join(problems[:10]))

    def test_early_check_only_needs_the_frames_up_to_the_top(self):
        differ = []
        for swing, lm, phases, _ in self.clips:
            need = preflight.early_frames(*phases)
            if preflight.early_setup(lm[:need], *phases) != preflight.early_setup(lm, *phases):
                differ.append(swing["name"])
        self.assertEqual(differ, [])

    def test_quick_check_never_refuses_a_judged_swing(self):
        problems = []
        for swing, lm, _, base in self.clips:
            samples = lm[preflight.sample_indices(len(lm))]
            q = preflight.quick(samples, duration=swing["frames"] / 30)
            if q["reason"] is not None and base[0] != REFUSED:
                problems.append(f"{swing['name']}: quick {q['reason']}, full {base[0]}")
        self.assertEqual(problems, [])


if __name__ == "__main__":
    unittest.main(verbosity=2)
