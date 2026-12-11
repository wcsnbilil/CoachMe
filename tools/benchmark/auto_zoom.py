"""Find a golfer who is too small in the frame for the pose model, and zoom in on them.

Python only for now: the App refuses such a clip at its retake check ("nobody in the picture").
On GolfDB split 1 down-the-line clips pasted into a 1280x720 frame the whole-frame pipeline finds no phases
in 99% (MediaPipe finds a pose in under 1% of frames); with box() 2% (tools/robustness/phase_stress.py,
conditions small / small_motion2). The test background is still: a hand-held, shaking clip was not measured.
"""
from __future__ import annotations

from pathlib import Path

import numpy as np


def motion_box(frames, margin=0.25):
    """Square box (x, y, w, h normalised) around where the picture changes most: the swinging golfer and
    club on a tripod clip. None when nothing stands out (static clip, or the whole picture moves)."""
    import cv2
    small = [cv2.cvtColor(cv2.resize(f, None, fx=0.25, fy=0.25, interpolation=cv2.INTER_AREA), cv2.COLOR_BGR2GRAY)
             .astype(np.float32) for f in frames]
    if len(small) < 3:
        return None
    acc = np.mean([np.abs(b - a) for a, b in zip(small, small[1:])], axis=0)
    acc = cv2.GaussianBlur(acc, (0, 0), 2)
    if acc.max() < 1.0:
        return None
    H, W = acc.shape
    ys, xs = np.nonzero(acc > 0.25 * acc.max())
    x, x1 = np.percentile(xs, [2, 98])
    y, y1 = np.percentile(ys, [2, 98])
    w, h = x1 - x + 1, y1 - y + 1
    if w * h > 0.6 * W * H:
        return None
    side = max(w, h) * (1 + 2 * margin)
    cx, cy = x + w / 2, y + h / 2
    left, top = max(0.0, cx - side / 2), max(0.0, cy - side / 2)
    right, bottom = min(W, cx + side / 2), min(H, cy + side / 2)
    return left / W, top / H, (right - left) / W, (bottom - top) / H


def crop_frames(frames, crop):
    H, W = frames[0].shape[:2]
    x, y = int(W * crop[0]), int(H * crop[1])
    return [f[y:y + max(1, int(H * crop[3])), x:x + max(1, int(W * crop[2]))] for f in frames]


def to_frame(lms, crop):
    """Landmarks normalised to a crop box -> normalised to the whole frame."""
    return [[[crop[0] + p[0] * crop[2], crop[1] + p[1] * crop[3], *p[2:]] for p in f] for f in lms]


def pose(frames, model: Path, fps=30.0):
    """Per frame 33 [x, y, visibility, presence] normalised to the frames given, or [] when no pose."""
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
                                               data=cv2.cvtColor(np.ascontiguousarray(img), cv2.COLOR_BGR2RGB)),
                                      int(i * 1000 / fps))
            out.append([[p.x, p.y, p.visibility, p.presence] for p in res.pose_landmarks[0]]
                       if res.pose_landmarks else [])
    return out


def pose_rate(lms):
    return float(np.mean([len(f) == 33 for f in lms])) if lms else 0.0


def box(frames, pose_model: Path):
    """-> (box around the golfer or None, share of frames with a pose inside the motion box or None).
    Motion box first; the pose model then finds the golfer inside it and PersonCrop frames them.
    The motion box itself when the pose there is too patchy for a PersonCrop."""
    from person_crop import estimate
    crop = motion_box(frames)
    if crop is None:
        return None, None
    lms = pose(crop_frames(frames, crop), pose_model)
    h, w = frames[0].shape[:2]
    return estimate(to_frame(lms, crop), aspect=w / h) or crop, pose_rate(lms)


def to_input(frames, crop=None):
    """golfdb_eval.read_frames / person_crop.read_frames_cropped on decoded frames."""
    import cv2
    from golfdb_eval import MEAN, STD
    if crop is not None:
        frames = crop_frames(frames, crop)
    out = []
    for img in frames:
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
