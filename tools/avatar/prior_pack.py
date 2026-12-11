"""Poses of the GolfDB swings whose player was filmed both face-on and down the line, for the swing prior.

  python tools/avatar/prior_pack.py detect <golfdb dir> <out.npz> <shard> <shards>
  python tools/avatar/prior_pack.py merge <out dir> <shard.npz>...

Each swing is read from address to finish and resampled to STEPS moments: the 8 labelled events and
equal steps between them, so every swing has the same moment at the same index. Only landmark
numbers are written: no video frame leaves the run.
"""
from __future__ import annotations

import json
import sys
from pathlib import Path

import numpy as np

PER_SEGMENT = 9
STEPS = 7 * PER_SEGMENT + 1
WARM_UP = 5
MIN_DETECTED = 0.7


def moments(events) -> np.ndarray:
    """Clip frame (fractional) of each of the STEPS moments."""
    e = np.asarray(events, float)
    at = [e[k] + (e[k + 1] - e[k]) * i / PER_SEGMENT for k in range(7) for i in range(PER_SEGMENT)]
    return np.array(at + [e[7]])


def resample(values: np.ndarray, frames: np.ndarray, at: np.ndarray) -> np.ndarray:
    flat = values.reshape(len(values), -1)
    return np.stack([np.interp(at, frames, flat[:, k]) for k in range(flat.shape[1])], axis=1).reshape(len(at), *values.shape[1:])


def detect(root: Path, out: Path, shard: int, shards: int):
    import cv2
    import mediapipe as mp
    import pandas as pd
    from mediapipe.tasks import python as mpp
    from mediapipe.tasks.python import vision
    table = pd.read_pickle(root / "golfDB.pkl")
    views = table[table.view.isin(["face-on", "down-the-line"])]
    both = [p for p, g in views.groupby("player") if g.view.nunique() == 2]
    rows = views[views.player.isin(both)].sort_values("id")
    rows = rows.iloc[shard::shards]
    model = Path(__file__).resolve().parents[2] / "CoachMe" / "Resources" / "pose_landmarker_heavy.task"
    ids, image, world, aspect, dropped = [], [], [], [], 0
    for row in rows.itertuples():
        events = [int(e - row.events[0]) for e in row.events[1:9]]
        if any(b <= a for a, b in zip(events, events[1:])):
            dropped += 1
            continue
        cap = cv2.VideoCapture(str(root / "videos_160" / f"{row.id}.mp4"))
        fps = cap.get(cv2.CAP_PROP_FPS) or 30.0
        w, h = cap.get(cv2.CAP_PROP_FRAME_WIDTH), cap.get(cv2.CAP_PROP_FRAME_HEIGHT)
        first, last = max(0, events[0] - WARM_UP), events[-1]
        options = vision.PoseLandmarkerOptions(base_options=mpp.BaseOptions(model_asset_path=str(model)),
                                               running_mode=vision.RunningMode.VIDEO, num_poses=1)
        frames, seen, metric = [], [], []
        with vision.PoseLandmarker.create_from_options(options) as landmarker:
            index = 0
            while index <= last:
                ok, picture = cap.read()
                if not ok:
                    break
                if index >= first:
                    r = landmarker.detect_for_video(
                        mp.Image(image_format=mp.ImageFormat.SRGB, data=cv2.cvtColor(picture, cv2.COLOR_BGR2RGB)),
                        int(index * 1000 / fps))
                    if r.pose_landmarks and index >= events[0]:
                        frames.append(index)
                        seen.append([[p.x, p.y] for p in r.pose_landmarks[0]])
                        metric.append([[p.x, p.y, p.z] for p in r.pose_world_landmarks[0]])
                index += 1
        cap.release()
        if len(frames) < MIN_DETECTED * (events[-1] - events[0] + 1) or not h:
            dropped += 1
            continue
        at = moments(events)
        ids.append(int(row.id))
        image.append(resample(np.array(seen), np.array(frames, float), at))
        world.append(resample(np.array(metric), np.array(frames, float), at))
        aspect.append(w / h)
    np.savez_compressed(out, ids=np.array(ids), image=np.array(image, np.float32), world=np.array(world, np.float32),
                        aspect=np.array(aspect, np.float32))
    print(f"shard {shard}/{shards}: {len(ids)} swings kept, {dropped} dropped")


def merge(out: Path, shards: list[Path]):
    parts = [np.load(p) for p in shards]
    order = np.argsort(np.concatenate([p["ids"] for p in parts]))
    out.mkdir(parents=True, exist_ok=True)
    arrays = {k: np.concatenate([p[k] for p in parts])[order] for k in ("ids", "image", "world", "aspect")}
    np.savez_compressed(out / "poses.npz", ids=arrays["ids"], image=arrays["image"].astype(np.float16),
                        world=arrays["world"].astype(np.float16), aspect=arrays["aspect"])
    (out / "README.json").write_text(json.dumps(dict(
        swings=int(len(arrays["ids"])), steps=STEPS, source="GolfDB videos_160, MediaPipe pose heavy",
        image="[swing][moment][33][x, y] normalised picture coordinates", world="[swing][moment][33][x, y, z] metres")))
    print(f"{len(arrays['ids'])} swings in {out / 'poses.npz'}")


if __name__ == "__main__":
    if len(sys.argv) == 6 and sys.argv[1] == "detect":
        detect(Path(sys.argv[2]), Path(sys.argv[3]), int(sys.argv[4]), int(sys.argv[5]))
    elif len(sys.argv) >= 4 and sys.argv[1] == "merge":
        merge(Path(sys.argv[2]), [Path(p) for p in sys.argv[3:]])
    else:
        sys.exit(__doc__)
