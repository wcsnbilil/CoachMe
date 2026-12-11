"""Two-view 3D: fuse a face-on swing and a down-the-line swing of the same golfer into one figure.

One camera gives image x and y exactly but only guesses depth. The face-on picture's x is the
down-the-line picture's depth and the other way round, so two swings filmed 90 degrees apart and
aligned phase by phase give all three coordinates from pixels, none from a depth estimate.

  python tools/avatar/fuse.py golfdb <golfdb dir> <out dir> [pairs]   # same player, both views; skeleton sheets, no video pixels
  python tools/avatar/fuse.py selftest

The two swings are different swings: timing is matched at the swing phases and linearly in between.
"""
from __future__ import annotations

import json
import math
import sys
from pathlib import Path

import numpy as np

SEGMENTS = [(11, 13), (13, 15), (12, 14), (14, 16), (23, 25), (25, 27), (24, 26), (26, 28),
            (11, 12), (23, 24), (11, 23), (12, 24)]
FEET = [29, 30, 31, 32]
BONES = [(11, 12), (11, 13), (13, 15), (12, 14), (14, 16), (11, 23), (12, 24), (23, 24),
         (23, 25), (25, 27), (24, 26), (26, 28), (27, 29), (29, 31), (28, 30), (30, 32), (7, 8), (15, 19), (16, 20)]


def fit(image: np.ndarray, world: np.ndarray, aspect: float):
    """GolfAvatarFit: picture heights per metre, image x of the hips, image y of the ground."""
    ok = [f for f in range(len(image)) if np.isfinite(image[f, :33, :2]).all() and np.isfinite(world[f, :33, :3]).all()]
    if not ok:
        return None
    scales = []
    for f in ok:
        a = sum(math.hypot((image[f, j, 0] - image[f, i, 0]) * aspect, image[f, j, 1] - image[f, i, 1]) for i, j in SEGMENTS)
        b = sum(math.hypot(world[f, j, 0] - world[f, i, 0], world[f, j, 1] - world[f, i, 1]) for i, j in SEGMENTS)
        if a > 1e-6 and b > 1e-6:
            scales.append(a / b)
    if not scales:
        return None
    return (float(np.median(scales)), float(np.median([(image[f, 23, 0] + image[f, 24, 0]) / 2 for f in ok])),
            float(np.median([image[f, FEET, 1].max() for f in ok])))


def metres(image: np.ndarray, aspect: float, fitted) -> np.ndarray:
    """(frames, 33, 2): right and up in metres, as the camera saw them."""
    s, x0, floor = fitted
    return np.stack([(image[:, :33, 0] - x0) * aspect / s, (floor - image[:, :33, 1]) / s], axis=-1)


def warp(events_from, events_to, t):
    """Time in the other swing at the same point of the swing: equal at every phase, linear between."""
    return np.interp(t, np.asarray(events_from, float), np.asarray(events_to, float))


def sample(points: np.ndarray, times: np.ndarray, at: np.ndarray) -> np.ndarray:
    flat = points.reshape(len(points), -1)
    return np.stack([np.interp(at, times, flat[:, k]) for k in range(flat.shape[1])], axis=1).reshape(len(at), *points.shape[1:])


LIMBS = [(11, 13, [13, 15, 17, 19, 21]), (13, 15, [15, 17, 19, 21]), (12, 14, [14, 16, 18, 20, 22]), (14, 16, [16, 18, 20, 22]),
         (23, 25, [25, 27, 29, 31]), (25, 27, [27, 29, 31]), (24, 26, [26, 28, 30, 32]), (26, 28, [28, 30, 32])]


def steady(points: np.ndarray, window: int = 5) -> np.ndarray:
    """Limb bones keep one length through the swing. The two videos are two swings, so a limb's depth
    can disagree with its picture from the front; its depth is rescaled (never past half or double,
    never changing sign) towards the length the bone has over the whole swing, by a factor that changes
    gently from frame to frame. x and y stay as filmed."""
    p = points.copy()
    for a, b, moved in LIMBS:
        d = p[:, b] - p[:, a]
        length = np.median(np.linalg.norm(d, axis=1))
        want = np.sqrt(np.maximum(length ** 2 - d[:, 0] ** 2 - d[:, 1] ** 2, 0))
        k = np.clip(want / np.maximum(np.abs(d[:, 2]), 1e-6), 0.5, 2.0)
        if window > 1:
            padded = np.pad(k, window // 2, mode="edge")
            k = np.convolve(padded, np.ones(window) / window, mode="valid")
        p[:, moved, 2] += (d[:, 2] * (k - 1))[:, None]
    return p


def fuse(face: dict, line: dict, master: str = "face", limbs: bool = True):
    """face / line: image (T,33,>=2), world (T,33,3), aspect, times (T), events (phase times, same count).

    Returns (times of the master swing between its first and last phase, (T,33,3) metres:
    x to the face-on picture's right, y up, z towards the face-on camera), or None."""
    ff, lf = fit(face["image"], face["world"], face["aspect"]), fit(line["image"], line["world"], line["aspect"])
    if ff is None or lf is None or len(face["events"]) != len(line["events"]) or len(face["events"]) < 2:
        return None
    fp, lp = metres(face["image"], face["aspect"], ff), metres(line["image"], line["aspect"], lf)
    ft, lt = np.asarray(face["times"], float), np.asarray(line["times"], float)
    fgood = np.isfinite(fp).all(axis=(1, 2)) & np.isfinite(face["world"][:, :33, :3]).all(axis=(1, 2))
    lgood = np.isfinite(lp).all(axis=(1, 2))
    if fgood.sum() < 2 or lgood.sum() < 2:
        return None
    mine, other = (face, line) if master == "face" else (line, face)
    mt = np.asarray(mine["times"], float)
    times = mt[(mt >= mine["events"][0]) & (mt <= mine["events"][-1])]
    if len(times) < 2:
        return None
    at_face = times if master == "face" else warp(line["events"], face["events"], times)
    at_line = times if master == "line" else warp(face["events"], line["events"], times)
    a = sample(fp[fgood], ft[fgood], at_face)
    b = sample(lp[lgood], lt[lgood], at_line)
    # Both cameras are level, so heights agree: use them to put the two pictures on one scale.
    height = lambda p: (p[:, [11, 12], 1].mean(axis=1) - p[:, [27, 28], 1].mean(axis=1))
    ratio = float(np.median(height(a) / np.maximum(height(b), 1e-6)))
    b = b * ratio
    # The chest faces the face-on camera; in the down-the-line picture that is where the toes point.
    toes = float(np.mean(b[:, [31, 32], 0] - b[:, [29, 30], 0]))
    sign = 1.0 if toes >= 0 else -1.0
    depth = sign * (b[:, :, 0] - np.median(b[:, [23, 24], 0].mean(axis=1)))
    points = np.stack([a[:, :, 0], (a[:, :, 1] + b[:, :, 1]) / 2, depth], axis=-1)
    return times, steady(points) if limbs else points


# ---- evaluation on GolfDB ---------------------------------------------------------------------

def detect(path: Path, model: Path):
    import cv2
    import mediapipe as mp
    from mediapipe.tasks import python as mpp
    from mediapipe.tasks.python import vision
    cap = cv2.VideoCapture(str(path))
    fps = cap.get(cv2.CAP_PROP_FPS) or 30.0
    frames = []
    while True:
        ok, img = cap.read()
        if not ok:
            break
        frames.append(img)
    cap.release()
    options = vision.PoseLandmarkerOptions(base_options=mpp.BaseOptions(model_asset_path=str(model)),
                                           running_mode=vision.RunningMode.VIDEO, num_poses=1)
    image, world = [], []
    with vision.PoseLandmarker.create_from_options(options) as landmarker:
        for i, img in enumerate(frames):
            r = landmarker.detect_for_video(mp.Image(image_format=mp.ImageFormat.SRGB, data=cv2.cvtColor(img, cv2.COLOR_BGR2RGB)),
                                            int(i * 1000 / fps))
            if r.pose_landmarks:
                image.append([[p.x, p.y] for p in r.pose_landmarks[0]])
                world.append([[p.x, p.y, p.z] for p in r.pose_world_landmarks[0]])
            else:
                image.append(np.full((33, 2), np.nan).tolist())
                world.append(np.full((33, 3), np.nan).tolist())
    h, w = frames[0].shape[:2]
    return dict(frames=frames, image=np.array(image), world=np.array(world), aspect=w / h, times=np.arange(len(frames), dtype=float))


def stick(points: np.ndarray, yaw: float, top: bool = False, size: int = 240):
    import cv2
    canvas = np.full((size, size, 3), 22, np.uint8)
    c, s = math.cos(yaw), math.sin(yaw)
    px = {}
    for j in range(33):
        x, y, z = points[j]
        right, towards = x * c - z * s, x * s + z * c
        u, v = (right, towards - 1.0) if top else (right, y)
        px[j] = (int(size / 2 + u * size / 2.3), int(size * 0.93 - (v + (1.0 if top else 0)) * size / 2.3))
    for a, b in BONES:
        colour = (0, 255, 255) if a % 2 == 1 and b % 2 == 1 else (255, 0, 255) if a % 2 == 0 and b % 2 == 0 else (210, 210, 210)
        cv2.line(canvas, px[a], px[b], colour, 2, cv2.LINE_AA)
    return canvas


def flat(image: np.ndarray, size: int = 240):
    """The detector's 2D skeleton as filmed. No video pixels: GolfDB frames are never written out."""
    import cv2
    canvas = np.full((size, size, 3), 40, np.uint8)
    if not np.isfinite(image).all():
        return canvas
    for a, b in BONES:
        colour = (0, 255, 255) if a % 2 == 1 and b % 2 == 1 else (255, 0, 255) if a % 2 == 0 and b % 2 == 0 else (210, 210, 210)
        cv2.line(canvas, (int(image[a, 0] * size), int(image[a, 1] * size)), (int(image[b, 0] * size), int(image[b, 1] * size)),
                 colour, 2, cv2.LINE_AA)
    return canvas


def golfdb(root: Path, out: Path, pairs: int):
    import cv2
    import pandas as pd
    rows = pd.read_pickle(root / "golfDB.pkl")
    rows = rows[rows.slow == 0]
    model = Path(__file__).resolve().parents[2] / "CoachMe" / "Resources" / "pose_landmarker_heavy.task"
    out.mkdir(parents=True, exist_ok=True)
    done = 0
    for player, group in rows.groupby("player"):
        if done >= pairs:
            break
        for club in sorted(set(group.club)):
            a, b = group[(group.view == "face-on") & (group.club == club)], group[(group.view == "down-the-line") & (group.club == club)]
            if len(a) == 0 or len(b) == 0:
                continue
            fa, li = a.iloc[0], b.iloc[0]
            views = []
            for row in (fa, li):
                clip = detect(root / "videos_160" / f"{row.id}.mp4", model)
                clip["events"] = [float(e - row.events[0]) for e in row.events[1:9]]
                views.append(clip)
            fused = fuse(views[0], views[1])
            if fused is None:
                print(f"{player} {club}: no fusion (pose missing)")
                continue
            times, points = fused

            def spread(p):
                names = dict(upperArmL=(11, 13), forearmL=(13, 15), upperArmR=(12, 14), forearmR=(14, 16), thighL=(23, 25),
                             shinL=(25, 27), thighR=(24, 26), shinR=(26, 28), shoulders=(11, 12), hips=(23, 24))
                cv = [float(v.std() / v.mean()) for v in (np.linalg.norm(p[:, i] - p[:, j], axis=1) for i, j in names.values())]
                return float(np.mean(cv)), max(cv)

            raw = fuse(views[0], views[1], limbs=False)[1]
            jerk = lambda q: float(np.abs(np.diff(q[:, [15, 16, 27, 28], 2], n=2, axis=0)).mean()) * 1000
            plain, fixed = spread(raw), spread(points)
            tried = "; ".join(f"window {w}: CV {spread(steady(raw, w))[0]:.3f}, jerk {jerk(steady(raw, w)):.1f} mm" for w in (1, 5, 9, 15))
            feet = float(np.linalg.norm(points[:, 27] - points[:, 28], axis=1).std())
            wrists = float(np.median(np.linalg.norm(points[:, 15] - points[:, 16], axis=1)))
            print(f"{player} {club}: face-on {fa.id}, down-the-line {li.id}; bone length CV mean {fixed[0]:.3f} max {fixed[1]:.3f} "
                  f"(limbs not steadied {plain[0]:.3f} / {plain[1]:.3f}); depth jerk {jerk(points):.1f} mm "
                  f"(not steadied {jerk(raw):.1f}); stance sd {feet:.3f} m; wrists apart {wrists:.3f} m (median); {tried}")
            (out / f"figure_{done + 1}.json").write_text(json.dumps(
                dict(seconds=[round(float(t) / 30, 4) for t in times], phases=[round(float(e) / 30, 4) for e in views[0]["events"]],
                     joints=np.round(points, 4).tolist())))
            sheet = []
            for e in views[0]["events"]:
                k = int(np.argmin(np.abs(times - e)))
                other = int(round(float(warp(views[0]["events"], views[1]["events"], times[k]))))
                seen = [flat(views[0]["image"][min(int(times[k]), len(views[0]["image"]) - 1)]),
                        flat(views[1]["image"][min(other, len(views[1]["image"]) - 1)])]
                sheet.append(np.hstack(seen + [stick(points[k], 0), stick(points[k], math.pi / 2), stick(points[k], math.pi / 4),
                                               stick(points[k], 0, top=True)]))
            name = f"fusion_{done + 1}_{str(player).replace(' ', '_')}_{club}.png"
            cv2.imwrite(str(out / name), np.vstack(sheet))
            done += 1
            break


def selftest():
    rng = np.random.default_rng(0)
    T = 40
    body = rng.normal(0, 0.3, (33, 3))
    body[[29, 30], 2] -= 0.4
    body[[31, 32], 2] += 0.4
    body[:, 1] += 1.0
    body[[27, 28, 29, 30, 31, 32], 1] = 0.05
    body[[11, 12], 1] = 1.4
    turn = np.linspace(0, 1.2, T)
    truth = np.stack([np.stack([body[:, 0] * math.cos(a) + body[:, 2] * math.sin(a), body[:, 1],
                                -body[:, 0] * math.sin(a) + body[:, 2] * math.cos(a)], axis=1) for a in turn])

    def film(points, depth_axis, flip, scale, cx, aspect, compress):
        right = points[:, :, 0] if depth_axis == 2 else flip * points[:, :, 2]
        towards = points[:, :, 2] if depth_axis == 2 else -flip * points[:, :, 0]
        image = np.stack([cx + right * scale / aspect, 0.9 - points[:, :, 1] * scale], axis=-1)
        world = np.stack([right, -points[:, :, 1], -towards * compress], axis=-1)
        return dict(image=image, world=world, aspect=aspect)

    for flip in (1, -1):
        face = film(truth, 2, 1, 0.42, 0.45, 16 / 9, 0.5)
        face.update(times=np.arange(T, dtype=float), events=[0, 13, 26, 39])
        slow = np.linspace(0, T - 1, 2 * T - 1)
        line = film(sample(truth, np.arange(T, dtype=float), slow), 0, flip, 0.3, 0.6, 9 / 16, 0.3)
        line.update(times=np.arange(2 * T - 1, dtype=float), events=[0, 26, 52, 78])
        for master in ("face", "line"):
            times, points = fuse(face, line, master=master, limbs=False)
            truth_at = truth if master == "face" else sample(truth, np.arange(T, dtype=float), slow)
            hips_x = np.median(truth_at[:, [23, 24], 0].mean(axis=1))
            hips_z = np.median(truth_at[:, [23, 24], 2].mean(axis=1))
            expected = truth_at - np.array([hips_x, 0, hips_z])
            expected[:, :, 1] -= truth[:, FEET, 1].min()
            assert np.abs(points - expected).max() < 1e-6, (master, np.abs(points - expected).max())
    hips = np.array([np.median(truth[:, [23, 24], 0].mean(axis=1)), truth[:, FEET, 1].min(), np.median(truth[:, [23, 24], 2].mean(axis=1))])
    assert np.abs(fuse(face, line)[1] - (truth - hips)).max() < 1e-6
    bent = truth.copy()
    bent[:, [15, 17, 19, 21], 2] += 0.08 * np.sin(np.arange(T) / 6)[:, None]
    forearm = lambda q: np.linalg.norm(q[:, 15] - q[:, 13], axis=1)
    held = steady(bent)
    assert forearm(held).std() < 0.5 * forearm(bent).std()
    assert np.abs(held[:, :, :2] - bent[:, :, :2]).max() == 0
    assert (np.sign(held[:, 15, 2] - held[:, 13, 2]) == np.sign(bent[:, 15, 2] - bent[:, 13, 2])).all()
    print("fuse selftest ok")


if __name__ == "__main__":
    if len(sys.argv) >= 2 and sys.argv[1] == "selftest":
        selftest()
    elif len(sys.argv) >= 4 and sys.argv[1] == "golfdb":
        golfdb(Path(sys.argv[2]), Path(sys.argv[3]), int(sys.argv[4]) if len(sys.argv) > 4 else 8)
    else:
        sys.exit(__doc__)
