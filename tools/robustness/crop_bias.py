"""Do the phases from the App's person-crop retry (「人物增强」) shift the 外下/内下 offset?

  python tools/robustness/crop_bias.py --golfdb <GolfDB data dir> --frame native --out out
  python tools/robustness/crop_bias.py --golfdb <GolfDB data dir> --frame wide --out out

GolfDB split 1 down-the-line clips. The pose landmarks are the same for every row of a clip; only the
address / top / impact frames change: GolfDB's labels, SwingNet on the whole frame, and SwingNet on the
PersonCrop box forced on every clip (the App only uses it when the whole frame gives no phases).
--frame wide pastes the clip, enlarged 3x, into a 1280x720 frame first (golfer about half the height).
Writes <out>/crop_bias_<frame>.json and prints the summary: signed keyframe error against the labels and
offset minus the offset with labelled phases. Measurement only.
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

import numpy as np

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path.insert(0, str(ROOT / "tools" / "benchmark"))
sys.path.insert(0, str(ROOT / "tools" / "faults"))
sys.path.insert(0, str(HERE))

REFUSED = "无法判断"
OUTSIDE = "外下过度"


def widen(frames):
    import cv2
    from phase_stress import place
    return place([cv2.resize(f, None, fx=3, fy=3, interpolation=cv2.INTER_CUBIC) for f in frames], 1.0)


def pixels(lms, w, h):
    out = np.full((len(lms), 33, 3), np.nan)
    for i, f in enumerate(lms):
        if len(f) == 33:
            out[i] = [(p[0] * w, p[1] * h, p[2]) for p in f]
    return out


def phases(probs):
    from person_crop import phases_from_probs
    p = phases_from_probs(probs)
    return None if p is None else [int(v) for v in p]


def judge(lms, ph):
    from path_fault import analyze
    if ph is None:
        return {"phases": None, "verdict": REFUSED, "offset": None, "reason": "没有识别出挥杆阶段"}
    r = analyze(lms, *ph)
    return {"phases": ph, "verdict": r["verdict"], "offset": r.get("offset"), "reason": r.get("reason", "")}


def stats(values):
    v = np.array([x for x in values if x is not None], float)
    if not len(v):
        return {"n": 0}
    return {"n": int(len(v)), "mean": round(float(v.mean()), 4), "median": round(float(np.median(v)), 4),
            "p10": round(float(np.percentile(v, 10)), 4), "p90": round(float(np.percentile(v, 90)), 4),
            "mean_abs": round(float(np.abs(v).mean()), 4)}


def summary(rows):
    out = {"clips": len(rows)}
    for kind in ("whole", "crop"):
        got = [r for r in rows if r[kind]["phases"]]
        both = [r for r in got if r[kind]["offset"] is not None and r["label"]["offset"] is not None]
        out[kind] = {
            "no_phases": len(rows) - len(got),
            "keyframe_error_frames": {name: stats([r[kind]["phases"][k] - r["label"]["phases"][k] for r in got])
                                      for k, name in enumerate(("address", "top", "impact"))},
            "offset_minus_label_offset": stats([r[kind]["offset"] - r["label"]["offset"] for r in both]),
            "outside_with_labels": sum(r["label"]["verdict"] == OUTSIDE for r in both),
            "outside_lost": sum(r["label"]["verdict"] == OUTSIDE and r[kind]["verdict"] != OUTSIDE for r in both),
            "outside_gained": sum(r["label"]["verdict"] != OUTSIDE and r[kind]["verdict"] == OUTSIDE for r in both),
            "verdict_changed": sum(r["label"]["verdict"] != r[kind]["verdict"] for r in both),
            "judged_with_labels_refused_here": sum(r["label"]["offset"] is not None and r[kind]["offset"] is None
                                                   for r in got),
        }
    pair = [r for r in rows if r["whole"]["offset"] is not None and r["crop"]["offset"] is not None]
    out["crop_minus_whole_offset"] = stats([r["crop"]["offset"] - r["whole"]["offset"] for r in pair])
    return out


def main():
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--golfdb", type=Path, required=True)
    ap.add_argument("--frame", choices=["native", "wide"], default="native")
    ap.add_argument("--limit", type=int, default=149)
    ap.add_argument("--pose-model", type=Path, default=ROOT / "CoachMe" / "Resources" / "pose_landmarker_heavy.task")
    ap.add_argument("--out", type=Path, default=Path("crop_bias"))
    a = ap.parse_args()
    import pandas as pd
    from auto_zoom import pose, to_input
    from golfdb_eval import load_model, probabilities
    from person_crop import estimate
    from phase_stress import read_clip

    df = pd.read_pickle(a.golfdb / "golfDB.pkl")
    df = df[(df["split"] == 1) & (df["view"] == "down-the-line")].head(a.limit)
    model = load_model("numpy")
    rows = []
    for n, row in enumerate(df.itertuples(), 1):
        path = a.golfdb / "videos_160" / f"{row.id}.mp4"
        if not path.exists():
            continue
        frames = read_clip(path)
        if a.frame == "wide":
            frames = widen(frames)
        ev = np.asarray(row.events)
        ev = (ev - ev[0])[1:-1]
        h, w = frames[0].shape[:2]
        norm = pose(frames, a.pose_model)
        lms = pixels(norm, w, h)
        crop = estimate(norm)
        r = {"id": int(row.id), "slow": int(row.slow), "crop_box": crop,
             "label": judge(lms, [int(ev[0]), int(ev[3]), int(ev[5])]),
             "whole": judge(lms, phases(probabilities(model, to_input(frames)))),
             "crop": judge(lms, None if crop is None else phases(probabilities(model, to_input(frames, crop))))}
        rows.append(r)
        print(f"{n}/{len(df)} {row.id}: label {r['label']['offset']} whole {r['whole']['offset']} "
              f"crop {r['crop']['offset']}", flush=True)
    report = {"frame": a.frame, "all": summary(rows), "real_time": summary([r for r in rows if not r["slow"]]),
              "slow_motion": summary([r for r in rows if r["slow"]]), "clips": rows}
    a.out.mkdir(parents=True, exist_ok=True)
    (a.out / f"crop_bias_{a.frame}.json").write_text(json.dumps(report, ensure_ascii=False, indent=1), encoding="utf-8")
    print("SUMMARY " + json.dumps({k: report[k] for k in ("frame", "all", "real_time", "slow_motion")}, ensure_ascii=False))


if __name__ == "__main__":
    main()
