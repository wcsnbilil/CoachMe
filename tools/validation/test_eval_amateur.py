"""Metric checks for eval_amateur.py on made-up rows (no video). python tools/validation/test_eval_amateur.py"""

import csv
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from eval_amateur import COLUMNS, auc, eligible, metrics, read_sheet, wilson  # noqa: E402


def row(gt, verdict, offset="", conf="high", angle="dtl"):
    return {"ground_truth": gt, "coachme_verdict": verdict, "coachme_offset": offset,
            "confidence": conf, "camera_angle": angle}


def test_counts():
    rows = [row("ott", "外下过度", 0.3), row("ott", "路径在职业范围内", 0.1), row("ott", "无法判断"),
            row("not_ott", "路径在职业范围内", -0.2), row("not_ott", "外下过度", 0.2),
            row("in_to_out", "内下过度", -0.6), row("in_to_out", "无法判断")]
    m = metrics(rows)
    assert m["confusion"] == {"tp": 1, "fn": 1, "fp": 1, "tn": 2}, m["confusion"]
    assert m["sensitivity"]["n"] == 2 and m["sensitivity"]["k"] == 1
    assert m["specificity"]["n"] == 3 and m["specificity"]["k"] == 2
    assert m["sensitivity_refused_as_miss"]["n"] == 3
    assert m["specificity_refused_as_correct"] == {**m["specificity_refused_as_correct"], "k": 3, "n": 4}
    assert m["in_to_out_flagged_inside"]["k"] == 1 and m["in_to_out_flagged_inside"]["n"] == 1
    assert m["refused"] == 2
    assert abs(m["offset_auc"] - 5 / 6) < 1e-9, m["offset_auc"]


def test_wilson_and_auc():
    assert wilson(0, 0) is None
    lo, hi = wilson(8, 10)
    assert abs(lo - 0.490) < 0.002 and abs(hi - 0.943) < 0.002, (lo, hi)
    assert auc([1.0], [1.0]) == 0.5 and auc([], [1.0]) is None


def test_eligible():
    assert eligible(row("ott", ""), "low")
    assert not eligible(row("exclude", ""), "low")
    assert not eligible(row("ott", "", angle="face_on"), "low")
    assert not eligible(row("ott", "", conf="medium"), "high")


def test_template_matches_columns():
    rows = read_sheet(HERE / "clips_template.csv")
    with (HERE / "clips_template.csv").open(encoding="utf-8") as f:
        assert next(csv.reader(f)) == COLUMNS
    assert all(r["source_url"] and not r["coachme_verdict"] for r in rows)



def test_metrics_only_runs_from_repo_root():
    import subprocess
    root = HERE.parents[1]
    r = subprocess.run([sys.executable, str(HERE / "eval_amateur.py"), "--sheet", str(HERE / "clips_template.csv"),
                        "--metrics-only"], cwd=root, capture_output=True, text=True, encoding="utf-8")
    assert r.returncode == 0, r.stderr
    r = subprocess.run([sys.executable, str(HERE / "eval_amateur.py"), "--sheet", str(HERE / "clips_template.csv"),
                        "--videos", str(root)], cwd=root, capture_output=True, text=True, encoding="utf-8")
    assert r.returncode != 0 and "outside the repo" in r.stderr, r.stderr


if __name__ == "__main__":
    for name, fn in list(globals().items()):
        if name.startswith("test_"):
            fn()
            print("ok", name)
