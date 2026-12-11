"""Run CoachMe's 外下/内下 verdict on the amateur validation sheet and report sensitivity / specificity.

    python tools/validation/eval_amateur.py --sheet ~/coachme-validation/clips.csv \
        --videos ~/coachme-validation/videos --out ~/coachme-validation/run1

Videos, landmarks and the filled-in sheet stay under --videos / --out (keep both outside the repo).
Positive class = ground_truth "ott"; a positive prediction = verdict 外下过度.
--metrics-only skips the pipeline and scores the coachme_* columns already in the sheet.
"""

from __future__ import annotations

import argparse
import csv
import json
import math
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]

COLUMNS = ["clip_id", "source_url", "start_s", "end_s", "camera_angle", "handedness", "fps", "slow_mo", "club",
           "self_reported_flight", "community_verdict", "n_agreeing_comments", "ground_truth", "label_source",
           "confidence", "labeler", "notes", "local_file",
           "coachme_verdict", "coachme_offset", "coachme_confidence", "coachme_reason"]
LABELS = {"ott", "not_ott", "in_to_out"}
CONF_RANK = {"low": 0, "medium": 1, "high": 2}
OUTSIDE, INSIDE, IN_RANGE, REFUSED = "外下过度", "内下过度", "路径在职业范围内", "无法判断"
VIDEO_EXT = (".mp4", ".mov", ".m4v", ".webm", ".mkv")


def read_sheet(path: Path) -> list[dict]:
    with path.open(encoding="utf-8-sig", newline="") as f:
        rows = list(csv.DictReader(f))
    missing = [c for c in COLUMNS if rows and c not in rows[0]]
    if missing:
        sys.exit(f"{path}: missing columns {missing}")
    return rows


def eligible(row: dict, min_conf: str) -> bool:
    return (row["ground_truth"] in LABELS and row["camera_angle"] == "dtl"
            and CONF_RANK.get(row["confidence"], -1) >= CONF_RANK[min_conf])


def wilson(k: int, n: int, z: float = 1.96) -> tuple[float, float] | None:
    if n == 0:
        return None
    p = k / n
    d = 1 + z * z / n
    c = (p + z * z / (2 * n)) / d
    h = z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n)) / d
    return max(0.0, c - h), min(1.0, c + h)


def auc(pos: list[float], neg: list[float]) -> float | None:
    if not pos or not neg:
        return None
    wins = sum((p > n) + 0.5 * (p == n) for p in pos for n in neg)
    return wins / (len(pos) * len(neg))


def metrics(rows: list[dict]) -> dict:
    """rows: eligible rows with ground_truth and coachme_verdict filled in."""
    pos = [r for r in rows if r["ground_truth"] == "ott"]
    neg = [r for r in rows if r["ground_truth"] != "ott"]
    judged_pos = [r for r in pos if r["coachme_verdict"] != REFUSED]
    judged_neg = [r for r in neg if r["coachme_verdict"] != REFUSED]
    tp = sum(r["coachme_verdict"] == OUTSIDE for r in judged_pos)
    fp = sum(r["coachme_verdict"] == OUTSIDE for r in judged_neg)
    tn = len(judged_neg) - fp
    i2o = [r for r in rows if r["ground_truth"] == "in_to_out" and r["coachme_verdict"] != REFUSED]

    def offsets(rs):
        return [float(r["coachme_offset"]) for r in rs if r.get("coachme_offset") not in (None, "")]

    def rate(k, n):
        ci = wilson(k, n)
        return {"k": k, "n": n, "value": k / n if n else None, "ci95": ci}

    return {
        "n": len(rows), "n_pos": len(pos), "n_neg": len(neg),
        "refused": sum(r["coachme_verdict"] == REFUSED for r in rows),
        "sensitivity": rate(tp, len(judged_pos)),
        "specificity": rate(tn, len(judged_neg)),
        "sensitivity_refused_as_miss": rate(tp, len(pos)),
        "specificity_refused_as_correct": rate(tn + len(neg) - len(judged_neg), len(neg)),
        "in_to_out_flagged_inside": rate(sum(r["coachme_verdict"] == INSIDE for r in i2o), len(i2o)),
        "offset_auc": auc(offsets(judged_pos), offsets(judged_neg)),
        "confusion": {"tp": tp, "fn": len(judged_pos) - tp, "fp": fp, "tn": tn},
    }


def fmt_rate(m: dict) -> str:
    if not m["n"]:
        return "—（0 杆）"
    lo, hi = m["ci95"]
    return f"{m['value']:.0%}（{m['k']}/{m['n']}，95% CI {lo:.0%}–{hi:.0%}）"


def report(m: dict, title: str) -> str:
    a = m["offset_auc"]
    c = m["confusion"]
    return "\n".join([
        f"### {title}",
        f"- 共 {m['n']} 杆：外下 {m['n_pos']}、非外下 {m['n_neg']}；无法判断 {m['refused']}",
        f"- 敏感度（判定的杆里）：{fmt_rate(m['sensitivity'])}",
        f"- 特异度（判定的杆里）：{fmt_rate(m['specificity'])}",
        f"- 敏感度（无法判断算漏报）：{fmt_rate(m['sensitivity_refused_as_miss'])}",
        f"- 特异度（无法判断算没误报）：{fmt_rate(m['specificity_refused_as_correct'])}",
        f"- 内下真值里判成内下过度：{fmt_rate(m['in_to_out_flagged_inside'])}",
        f"- offset AUC（不看阈值，只看排序）：{'—' if a is None else f'{a:.2f}'}",
        f"- 混淆矩阵：TP {c['tp']} / FN {c['fn']} / FP {c['fp']} / TN {c['tn']}",
    ])


def find_video(row: dict, videos: Path) -> Path | None:
    if row.get("local_file"):
        p = videos / row["local_file"]
        return p if p.exists() else None
    for ext in VIDEO_EXT:
        p = videos / f"{row['clip_id']}{ext}"
        if p.exists():
            return p
    return None


def app_phases(path: Path, backend: str, pose_model: Path) -> tuple[tuple[int, int, int] | None, str]:
    """The App's phases: SwingNet on the whole frame, then the person-crop retry (SwingAnalyzer.analyse)."""
    from fallback_audit import pose_normalised
    from golfdb_eval import load_model, probabilities
    from person_crop import estimate, phases_from_probs, read_frames_cropped
    from run_path import swingnet_phases

    phases = swingnet_phases(path, backend)
    if phases is not None:
        return phases, ""
    crop = estimate(pose_normalised(path, pose_model))
    if crop is None:
        return None, "没有识别出挥杆阶段；人物框不稳定或太小，没有做人物增强"
    phases = phases_from_probs(probabilities(load_model(backend), read_frames_cropped(path, crop)))
    if phases is None:
        return None, "人物增强后仍没有识别出挥杆阶段"
    return tuple(phases), "人物增强候选"


ZOOM_NOTE = "自动放大人物后判定（App 没有这一步）"


def zoomed(path: Path, backend: str, pose_model: Path):
    """Golfer too small for the whole-frame pipeline: zoom in (auto_zoom.box) and treat the crop as the clip.
    -> (cropped frames, fps, phases) or None."""
    from auto_zoom import box, crop_frames, to_input
    from golfdb_eval import load_model, probabilities
    from person_crop import phases_from_probs
    from run_path import read_video

    frames, fps = read_video(path)
    crop, _ = box(frames, pose_model) if frames else (None, None)
    if crop is None:
        return None
    frames = crop_frames(frames, crop)
    phases = phases_from_probs(probabilities(load_model(backend), to_input(frames)))
    return None if phases is None else (frames, fps, tuple(phases))


def run_pipeline(rows: list[dict], videos: Path, out: Path, calibration: Path | None, backend: str,
                 zoom: bool = True) -> None:
    sys.path.insert(0, str(ROOT / "tools" / "faults"))
    sys.path.insert(0, str(ROOT / "tools" / "benchmark"))
    import numpy as np
    from path_fault import analyze
    from run_path import pose_landmarks, read_video

    model = ROOT / "CoachMe" / "Resources" / "pose_landmarker_heavy.task"
    if not model.exists():
        sys.exit(f"missing {model}; run tools/download-model.sh")
    cal = json.loads(calibration.read_text(encoding="utf-8")) if calibration else None
    cache = out / "landmarks"
    cache.mkdir(parents=True, exist_ok=True)
    for n, row in enumerate(rows, 1):
        path = find_video(row, videos)
        if path is None:
            row.update(coachme_verdict="", coachme_reason="本地没有视频")
            print(f"{n}/{len(rows)} {row['clip_id']}: 本地没有视频", flush=True)
            continue
        phases, note = app_phases(path, backend, model)
        z = zoomed(path, backend, model) if phases is None and zoom else None
        if z is not None:
            frames, fps, phases = z
            note = ZOOM_NOTE
            lms = pose_landmarks(frames, fps, model)
            np.save(cache / f"{row['clip_id']}.zoom.npy", lms)
        if phases is None:
            r = {"verdict": REFUSED, "reason": note}
        else:
            npy = cache / f"{row['clip_id']}.npy"
            if z is None and npy.exists():
                lms = np.load(npy)
            elif z is None:
                frames, fps = read_video(path)
                lms = pose_landmarks(frames, fps, model)
                np.save(npy, lms)
            r = analyze(lms, *phases, calibration=cal)
            if note:
                r["reason"] = "；".join(x for x in (r.get("reason"), note) if x)
        row.update(coachme_verdict=r["verdict"], coachme_offset=r.get("offset", ""),
                   coachme_confidence=r.get("confidence") or "", coachme_reason=r.get("reason", ""))
        print(f"{n}/{len(rows)} {row['clip_id']}: {r['verdict']} {r.get('offset', '')} {r.get('reason', '')}", flush=True)


def main():
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--sheet", type=Path, required=True)
    p.add_argument("--videos", type=Path)
    p.add_argument("--out", type=Path, default=Path("validation_run"))
    p.add_argument("--calibration", type=Path)
    p.add_argument("--backend", choices=["numpy", "coreml"], default="numpy")
    p.add_argument("--min-confidence", choices=list(CONF_RANK), default="low")
    p.add_argument("--metrics-only", action="store_true")
    p.add_argument("--no-zoom", action="store_true",
                   help="App behaviour only: do not zoom in on a golfer too small for the whole-frame pipeline")
    a = p.parse_args()
    if not a.metrics_only and (a.out.resolve().is_relative_to(ROOT) or (a.videos and a.videos.resolve().is_relative_to(ROOT))):
        sys.exit("--out / --videos must be outside the repo: clips and landmarks never get committed")

    all_rows = read_sheet(a.sheet)
    rows = [r for r in all_rows if eligible(r, a.min_confidence)]
    if not a.metrics_only:
        if not a.videos:
            sys.exit("--videos is required unless --metrics-only")
        a.out.mkdir(parents=True, exist_ok=True)
        run_pipeline(rows, a.videos, a.out, a.calibration, a.backend, zoom=not a.no_zoom)
        with (a.out / "clips_filled.csv").open("w", encoding="utf-8", newline="") as f:
            w = csv.DictWriter(f, fieldnames=COLUMNS, extrasaction="ignore")
            w.writeheader()
            w.writerows(all_rows)
    scored = [r for r in rows if r["coachme_verdict"]]
    parts = [report(metrics(scored), f"全部（置信度 ≥ {a.min_confidence}）")]
    high = [r for r in scored if r["confidence"] == "high"]
    if high and a.min_confidence != "high":
        parts.append(report(metrics(high), "只看高置信度"))
    text = "\n\n".join(parts)
    print(text)
    if not a.metrics_only:
        (a.out / "report.md").write_text(text + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
