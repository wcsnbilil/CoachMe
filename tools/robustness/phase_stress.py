"""Which clip conditions make the App find no swing phases, and do the candidate fixes help?

  python tools/robustness/phase_stress.py --golfdb <GolfDB data dir> --conditions none,fps10,fps10_interp --out out

GolfDB split 1 down-the-line clips (the shipped SwingNet never trained on split 1), each degraded the way
the amateur clips from coach videos were: low frame rate, golfer small in a wide frame, clip starting after
address or ending at impact, golfer cut by the frame edge, camera off the target line (a synthetic warp,
and GolfDB's own "other" view with --view other). Every condition runs the App's pipeline in Python:
SwingNet on the whole frame with the App's selector; when that gives no phases, MediaPipe heavy pose ->
PersonCrop -> SwingNet on the crop. Writes <out>/<condition>@<view>.json (per clip) and prints a summary
row per condition.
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

CANVAS = (720, 1280)  # landscape phone video, H x W
PORTRAIT = (1280, 720)
PAD_FRAMES = 15
SLOW_FPS_STEP = {"fps15": 2, "fps10": 3, "fps6": 5}


def read_clip(path: Path) -> list[np.ndarray]:
    import cv2
    cap = cv2.VideoCapture(str(path))
    frames = []
    while True:
        ok, img = cap.read()
        if not ok:
            break
        frames.append(img)
    cap.release()
    return frames


def subsample(frames, events, k):
    return frames[::k], np.round(np.asarray(events) / k).astype(int)


def interpolate(frames, k):
    """k-1 linear blends between neighbours, so the clip plays at k times the frame rate."""
    out = []
    for a, b in zip(frames, frames[1:]):
        out.append(a)
        for j in range(1, k):
            out.append(((1 - j / k) * a.astype(np.float32) + j / k * b.astype(np.float32)).round().astype(np.uint8))
    out.append(frames[-1])
    return out


def place(frames, scale, canvas=CANVAS):
    """Golfer clip pasted (optionally shrunk) in the middle of a wide frame, on a still background: the first
    frame stretched and blurred past recognition (mirrored or tiled edges would add copies of the golfer)."""
    import cv2
    H, W = canvas
    back = cv2.GaussianBlur(cv2.resize(frames[0], (W // 8, H // 8), interpolation=cv2.INTER_AREA), (0, 0), 6)
    back = cv2.resize(back, (W, H), interpolation=cv2.INTER_LINEAR)
    out = []
    for img in frames:
        canvas = back.copy()
        if scale != 1:
            img = cv2.resize(img, None, fx=scale, fy=scale, interpolation=cv2.INTER_AREA)
        h, w = img.shape[:2]
        top, left = (H - h) // 2, (W - w) // 2
        canvas[top:top + h, left:left + w] = img
        out.append(canvas)
    return out


def cut(frames, side, share=0.2):
    """Golfer partly out of frame: drop the top (club at the top) or bottom (feet, ball) share of each frame."""
    n = int(round(frames[0].shape[0] * share))
    return [img[n:] if side == "top" else img[:-n] for img in frames]


def oblique(frames, degrees):
    """Camera turned off the target line: perspective warp as if rotated about the vertical axis."""
    import cv2
    h, w = frames[0].shape[:2]
    d = np.tan(np.radians(degrees)) * w / 4
    src = np.float32([[0, 0], [w, 0], [w, h], [0, h]])
    dst = np.float32([[0, d / 2], [w, -d / 2], [w, h + d / 2], [0, h - d / 2]])
    dst[:, 0] = (dst[:, 0] - w / 2) * np.cos(np.radians(degrees)) + w / 2
    m = cv2.getPerspectiveTransform(src, dst)
    return [cv2.warpPerspective(img, m, (w, h), borderMode=cv2.BORDER_REPLICATE) for img in frames]


def trim_end(frames, events, after=5):
    e = int(events[5]) + after
    return frames[:e + 1], np.asarray(events)


def trim_start(frames, events, event):
    s = int(events[event])
    return frames[s:], np.asarray(events) - s


def pad_start(frames, events, n=PAD_FRAMES):
    return [frames[0]] * n + frames, np.asarray(events) + n


def condition(name, frames, events):
    """-> (frames fed to the App, events in those frames, step k to map marks back to scored frames)."""
    parts = name.split("_")
    k_back = 1
    for p in parts:
        if p in SLOW_FPS_STEP:
            frames, events = subsample(frames, events, SLOW_FPS_STEP[p])
        elif p == "interp":
            k_back = next(SLOW_FPS_STEP[q] for q in parts if q in SLOW_FPS_STEP)
            frames = interpolate(frames, k_back)
        elif p == "small":
            frames = place(frames, 1.0)
        elif p == "tiny":
            frames = place(frames, 0.5)
        elif p == "portrait":
            frames = place(frames, 1.0, PORTRAIT)
        elif p in ("aspectcrop", "motion", "motion2"):
            pass
        elif p == "fromtakeaway":
            frames, events = trim_start(frames, events, 1)
        elif p == "frommidback":
            frames, events = trim_start(frames, events, 2)
        elif p == "cuttop":
            frames = cut(frames, "top")
        elif p == "cutbottom":
            frames = cut(frames, "bottom")
        elif p.startswith("oblique"):
            frames = oblique(frames, float(p[len("oblique"):]))
        elif p == "toimpact":
            frames, events = trim_end(frames, events)
        elif p == "pad":
            frames, events = pad_start(frames, events)
        elif p != "none":
            raise SystemExit(f"unknown condition part {p}")
    return frames, events, k_back


def to_input(frames, crop=None):
    """golfdb_eval.read_frames / person_crop.read_frames_cropped on decoded frames."""
    import cv2
    from golfdb_eval import MEAN, STD
    out = []
    for img in frames:
        if crop is not None:
            H, W = img.shape[:2]
            cw, ch = max(1, int(W * crop[2])), max(1, int(H * crop[3]))
            ox, oy = int(W * crop[0]), int(H * crop[1])
            img = img[oy:oy + ch, ox:ox + cw]
        h, w = img.shape[:2]
        if (h, w) != (160, 160):
            r = 160 / max(h, w)
            nh, nw = max(1, int(h * r)), max(1, int(w * r))
            img = cv2.resize(img, (nw, nh))
            top, left = (160 - nh) // 2, (160 - nw) // 2
            img = cv2.copyMakeBorder(img, top, 160 - nh - top, left, 160 - nw - left, cv2.BORDER_CONSTANT,
                                     value=[0.406 * 255, 0.456 * 255, 0.485 * 255])
        rgb = cv2.cvtColor(img, cv2.COLOR_BGR2RGB).astype(np.float32) / 255
        out.append((rgb.transpose(2, 0, 1) - MEAN) / STD)
    return np.stack(out).astype(np.float32)


def pose(frames, model: Path, fps=30.0):
    import cv2
    import mediapipe as mp
    from mediapipe.tasks import python as mpp
    from mediapipe.tasks.python import vision
    opts = vision.PoseLandmarkerOptions(base_options=mpp.BaseOptions(model_asset_path=str(model)),
                                        running_mode=vision.RunningMode.VIDEO, num_poses=1)
    out = []
    with vision.PoseLandmarker.create_from_options(opts) as lm:
        for i, img in enumerate(frames):
            res = lm.detect_for_video(mp.Image(image_format=mp.ImageFormat.SRGB,
                                               data=cv2.cvtColor(img, cv2.COLOR_BGR2RGB)), int(i * 1000 / fps))
            out.append([[p.x, p.y, p.visibility, p.presence] for p in res.pose_landmarks[0]]
                       if res.pose_landmarks else [])
    return out


def motion_box(frames, margin=0.25, spread=False):
    """Square box (x, y, w, h normalised) around where the picture changes most: the swinging golfer and
    club on a tripod clip. None when nothing stands out (static clip, or the whole picture moves).
    spread=False: the largest connected blob above mean + 3 sd. spread=True: every pixel above a quarter of
    the peak, bounds at the 2nd / 98th percentile (arms and club often break into separate blobs)."""
    import cv2
    small = [cv2.cvtColor(cv2.resize(f, None, fx=0.25, fy=0.25, interpolation=cv2.INTER_AREA), cv2.COLOR_BGR2GRAY)
             .astype(np.float32) for f in frames]
    if len(small) < 3:
        return None
    acc = np.mean([np.abs(b - a) for a, b in zip(small, small[1:])], axis=0)
    acc = cv2.GaussianBlur(acc, (0, 0), 2)
    H, W = acc.shape
    if spread:
        if acc.max() < 1.0:
            return None
        ys, xs = np.nonzero(acc > 0.25 * acc.max())
        x, x1 = np.percentile(xs, [2, 98])
        y, y1 = np.percentile(ys, [2, 98])
        w, h = x1 - x + 1, y1 - y + 1
    else:
        thr = max(acc.mean() + 3 * acc.std(), 2.0)
        n, _, stats, _ = cv2.connectedComponentsWithStats((acc > thr).astype(np.uint8))
        if n < 2:
            return None
        k = 1 + int(np.argmax(stats[1:, cv2.CC_STAT_AREA]))
        x, y, w, h = stats[k, :4]
    if w * h > 0.6 * W * H:
        return None
    side = max(w, h) * (1 + 2 * margin)
    cx, cy = x + w / 2, y + h / 2
    left, top = max(0.0, cx - side / 2), max(0.0, cy - side / 2)
    right, bottom = min(W, cx + side / 2), min(H, cy + side / 2)
    return left / W, top / H, (right - left) / W, (bottom - top) / H


def to_frame(lms, crop):
    """Landmarks normalised to a crop box -> normalised to the whole frame."""
    return [[[crop[0] + p[0] * crop[2], crop[1] + p[1] * crop[3], *p[2:]] for p in f] for f in lms]


def crop_frames(frames, crop):
    H, W = frames[0].shape[:2]
    x, y = int(W * crop[0]), int(H * crop[1])
    return [f[y:y + max(1, int(H * crop[3])), x:x + max(1, int(W * crop[2]))] for f in frames]


def pose_rate(lms):
    return float(np.mean([len(f) == 33 for f in lms])) if lms else 0.0


def app_marks(model, frames, pose_model: Path, aspect_crop=False, motion=None):
    """The App's phases for one clip: whole frame, then the person-crop retry.
    motion (candidate fixes, instead of the pose-based PersonCrop on the whole frame):
      "motion"  SwingNet on motion_box.
      "motion2" pose inside motion_box(spread) -> PersonCrop from those landmarks -> SwingNet on it;
                SwingNet on the motion box itself when the pose there gives no PersonCrop.
    -> (marks, used_crop, share of frames with a pose — on the whole frame, or inside the motion box — or None)."""
    from golfdb_eval import probabilities
    from person_crop import estimate
    marks = selector_marks(probabilities(model, to_input(frames)))
    if marks:
        return marks, False, None
    h, w = frames[0].shape[:2]
    if motion:
        crop = motion_box(frames, spread=motion == "motion2")
        if crop is None:
            return {}, False, None
        lms = pose(crop_frames(frames, crop), pose_model)
        rate = pose_rate(lms)
        if motion == "motion2":
            crop = estimate(to_frame(lms, crop), aspect=w / h) or crop
    else:
        lms = pose(frames, pose_model)
        rate = pose_rate(lms)
        crop = estimate(lms, aspect=w / h if aspect_crop else None)
    if crop is None:
        return {}, False, rate
    return selector_marks(probabilities(model, to_input(frames, crop))), True, rate


def selector_marks(probs):
    from app_selector import SwingNetEventSelector
    sel = SwingNetEventSelector()
    for t, row in enumerate(probs):
        sel.append(list(map(float, row)), float(t))
    return {phase: int(v[0]) for phase, v in sel.keyframes().items()}


PHASE_EVENT = {"address": 0, "takeaway": 1, "midBackswing": 2, "top": 3, "midDownswing": 4, "impact": 5,
               "finish": 7}


def score(marks, events, k_back):
    from golfdb_eval import tolerance
    tol = tolerance(events)
    got = {p: (None if p not in marks else int(round(marks[p] / k_back))) for p in PHASE_EVENT}
    ok = {p: got[p] is not None and abs(got[p] - int(events[e])) <= tol for p, e in PHASE_EVENT.items()}
    return {"tolerance": tol, "marks": got, "correct": ok}


def summary(rows):
    n = len(rows)
    if not n:
        return {}
    c = np.array([[r["correct"][p] for p in PHASE_EVENT] for r in rows], float)
    idx = {p: i for i, p in enumerate(PHASE_EVENT)}
    return {
        "clips": n,
        "no_phases": round(float(np.mean([not any(r["marks"].values()) for r in rows])), 3),
        "crop_used": round(float(np.mean([r["crop"] for r in rows])), 3),
        "pose_rate_when_retried": (None if not any(r.get("pose_rate") is not None for r in rows) else
                                   round(float(np.mean([r["pose_rate"] for r in rows if r.get("pose_rate") is not None])), 3)),
        "pce": round(float(c.mean()), 3),
        "top_impact": round(float(c[:, [idx["top"], idx["impact"]]].mean()), 3),
        "address_top_impact_all_ok": round(float(c[:, [idx["address"], idx["top"], idx["impact"]]].all(1).mean()), 3),
    }


def main():
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--golfdb", type=Path, required=True)
    ap.add_argument("--conditions", default="none")
    ap.add_argument("--limit", type=int, default=120)
    ap.add_argument("--view", default="down-the-line", help="GolfDB view: down-the-line, face-on or other (oblique)")
    ap.add_argument("--pose-model", type=Path, default=ROOT / "CoachMe" / "Resources" / "pose_landmarker_heavy.task")
    ap.add_argument("--out", type=Path, default=Path("phase_stress"))
    a = ap.parse_args()
    import pandas as pd
    from golfdb_eval import load_model
    df = pd.read_pickle(a.golfdb / "golfDB.pkl")
    df = df[(df["split"] == 1) & (df["view"] == a.view)].head(a.limit)
    model = load_model("numpy")
    a.out.mkdir(parents=True, exist_ok=True)
    clips = []
    for row in df.itertuples():
        path = a.golfdb / "videos_160" / f"{row.id}.mp4"
        if path.exists():
            ev = np.asarray(row.events)
            clips.append((int(row.id), int(row.slow), read_clip(path), (ev - ev[0])[1:-1]))
    for name in a.conditions.split(","):
        rows = []
        for cid, slow, frames, events in clips:
            f, e, k = condition(name, frames, events)
            parts = name.split("_")
            marks, used_crop, rate = app_marks(model, f, a.pose_model, "aspectcrop" in parts,
                                               next((q for q in parts if q in ("motion", "motion2")), None))
            r = score(marks, e, k)
            r.update(id=cid, slow=slow, crop=used_crop, pose_rate=rate)
            rows.append(r)
        report = {"condition": name, "view": a.view, "all": summary(rows),
                  "real_time": summary([r for r in rows if not r["slow"]]),
                  "slow_motion": summary([r for r in rows if r["slow"]]), "clips": rows}
        (a.out / f"{name}@{a.view}.json").write_text(json.dumps(report, ensure_ascii=False, indent=1), encoding="utf-8")
        print(json.dumps({k: report[k] for k in ("condition", "view", "all", "real_time", "slow_motion")}, ensure_ascii=False),
              flush=True)


if __name__ == "__main__":
    main()
