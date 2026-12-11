"""Swing prior: what the camera you did not have would have seen, learned from professional swings.

GolfDB has players filmed both face-on and down the line. A down-the-line picture gives height and
depth, a face-on picture gives height and left/right. For every pair of clips of the same player the
down-the-line picture is the input and the face-on picture's left/right is the target (and the other
way round), so the model learns the missing direction of a golf swing from the direction pairs seen.

  python tools/avatar/prior.py evaluate <poses.npz> <golfDB.pkl>          # players held out, against baselines
  python tools/avatar/prior.py train <poses.npz> <golfDB.pkl> <out.json>  # all players
  python tools/avatar/prior.py generate <model.json> <poses.npz>          # Swift table + Swift/Python check data
  python tools/avatar/prior.py selftest <model.json>
"""
from __future__ import annotations

import json
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import fuse  # noqa: E402
from prior_pack import PER_SEGMENT  # noqa: E402

FEET = [29, 30, 31, 32]
JOINTS = [0, 7, 8, 11, 12, 13, 14, 15, 16, 19, 20, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32]
SWAP = {7: 8, 11: 12, 13: 14, 15: 16, 19: 20, 23: 24, 25: 26, 27: 28, 29: 30, 31: 32}
# GolfDB labels 8 events; the app's SwingNet phases are the first 6 and the last (no mid-follow-through).
APP_EVENTS = [0, 1, 2, 3, 4, 5, 7]


def app_moments(events) -> np.ndarray:
    """Index (fractional) into a packed swing's 64 moments of each moment on the app's phase timeline."""
    e = np.asarray(events, float)
    packed = np.concatenate([[e[k] + (e[k + 1] - e[k]) * i / PER_SEGMENT for i in range(PER_SEGMENT)] for k in range(7)] + [[e[7]]])
    own = e[APP_EVENTS]
    wanted = np.concatenate([[own[k] + (own[k + 1] - own[k]) * i / PER_SEGMENT for i in range(PER_SEGMENT)] for k in range(len(own) - 1)] + [[own[-1]]])
    return np.interp(wanted, packed, np.arange(len(packed)))


def seen(image: np.ndarray, aspect: float) -> np.ndarray:
    """(moments, 33, 2): right and up in body heights (shoulders above ankles), hips over 0, feet on 0."""
    right = (image[:, :, 0] - np.median(image[:, [23, 24], 0].mean(axis=1))) * aspect
    up = np.median(image[:, FEET, 1].max(axis=1)) - image[:, :, 1]
    height = np.median(up[:, [11, 12]].mean(axis=1) - up[:, [27, 28]].mean(axis=1))
    return np.stack([right, up], axis=-1) / height


def mirrored(p: np.ndarray) -> np.ndarray:
    q = p.copy()
    for a, b in SWAP.items():
        q[:, [a, b]] = p[:, [b, a]]
    q[..., 0] = -q[..., 0]
    return q


def load(poses: Path, pkl: Path):
    import pandas as pd
    data = np.load(poses)
    table = pd.read_pickle(pkl).set_index("id")
    clips = []
    for i, clip_id in enumerate(data["ids"]):
        row = table.loc[int(clip_id)]
        image = data["image"][i].astype(float)
        if not np.isfinite(image).all():
            continue
        at = app_moments([e - row.events[0] for e in row.events[1:9]])
        resampled = np.stack([np.interp(at, np.arange(len(image)), image.reshape(len(image), -1)[:, k])
                              for k in range(66)], axis=1).reshape(len(at), 33, 2)
        p = seen(resampled, float(data["aspect"][i]))
        world = data["world"][i].astype(float)
        clips.append(dict(id=int(clip_id), player=row.player, view=row.view, club=row.club, p=p, world=world, at=at))
    return clips


def canonical(clips):
    """Face-on: right-handed, so the backswing goes to the picture's left. Down the line: toes to the right.
    Left-handed players are mirrored into right-handed ones."""
    by_player = {}
    for c in clips:
        by_player.setdefault(c["player"], []).append(c)
    out = []
    for player, group in by_player.items():
        faces = [c for c in group if c["view"] == "face-on"]
        top = PER_SEGMENT * 3
        lefty = np.median([c["p"][top, [15, 16], 0].mean() - c["p"][0, [15, 16], 0].mean() for c in faces]) > 0
        for c in group:
            p = c["p"]
            if c["view"] == "face-on":
                if lefty:
                    p = mirrored(p)
            else:
                if np.mean(p[:, [31, 32], 0] - p[:, [29, 30], 0]) < 0:
                    p = p * np.array([-1.0, 1.0])
                if lefty:
                    q = p.copy()
                    for a, b in SWAP.items():
                        q[:, [a, b]] = p[:, [b, a]]
                    p = q
            out.append(dict(c, p=p, lefty=bool(lefty)))
    return out


def pairs(clips):
    """(down-the-line clip, face-on clip) of the same player with the same club."""
    by = {}
    for i, c in enumerate(clips):
        by.setdefault((c["player"], c["club"]), {}).setdefault(c["view"], []).append(i)
    return [(d, f) for views in by.values() for d in views.get("down-the-line", []) for f in views.get("face-on", [])]


LIMBS = fuse.LIMBS
WINDOW = 5
AXIS = {"line": 0, "face": 2}


def figure(p: np.ndarray, direction: str, missing: np.ndarray) -> np.ndarray:
    """(moments, 33, 3) in body heights: x to the face-on picture's right, y up, z towards the face-on camera.
    `p` is what the one camera saw (canonical), `missing` the direction it could not see."""
    out = np.zeros((len(p), 33, 3))
    out[:, :, 1] = p[:, :, 1]
    out[:, :, 2 if direction == "line" else 0] = p[:, :, 0]
    out[:, JOINTS, AXIS[direction]] = missing
    return out


LOWEST, HIGHEST = 0.75, 1.33
ACROSS = [(11, 12), (23, 24)]
NARROWEST = 0.75
SURE = 0.25


def widened(points: np.ndarray, axis: int) -> np.ndarray:
    """Players finish differently, so near the finish the average puts both shoulders (and both hips) at
    almost the same place in the learned direction, and the body would go flat. Along `axis` the two are
    pushed apart, evenly, until the body is at least NARROWEST of its median width over the swing. Which
    one is in front is taken from the last moment where the average was SURE of it."""
    q = points.copy()
    for a, b in ACROSS:
        d = q[:, b] - q[:, a]
        width = np.median(np.linalg.norm(d, axis=1))
        flat = (d ** 2).sum(axis=1) - d[:, axis] ** 2
        least = np.sqrt(np.maximum((NARROWEST * width) ** 2 - flat, 0))
        sure = np.abs(d[:, axis]) >= SURE * width
        if not sure.any():
            continue
        last = np.maximum.accumulate(np.where(sure, np.arange(len(d)), -1))
        last[last < 0] = np.argmax(sure)
        side = np.sign(d[last, axis])
        add = np.maximum(least - side * d[:, axis], 0) * side / 2
        q[:, a, axis] -= add
        q[:, b, axis] += add
    return q


def steady(points: np.ndarray, axis: int) -> np.ndarray:
    """The learned direction is an average of many players; this golfer's limbs still have to keep one
    length. Along `axis` each limb is rescaled (within LOWEST..HIGHEST, never changing sign, by a factor
    that changes gently) towards its median length over the swing. The filmed directions stay as filmed."""
    q = widened(points, axis)
    for a, b, moved in LIMBS:
        d = q[:, b] - q[:, a]
        length = np.median(np.linalg.norm(d, axis=1))
        flat = (d ** 2).sum(axis=1) - d[:, axis] ** 2
        want = np.sqrt(np.maximum(length ** 2 - flat, 0))
        k = np.clip(want / np.maximum(np.abs(d[:, axis]), 1e-6), LOWEST, HIGHEST)
        padded = np.pad(k, WINDOW // 2, mode="edge")
        k = np.convolve(padded, np.ones(WINDOW) / WINDOW, mode="valid")
        q[:, moved, axis] += (d[:, axis] * (k - 1))[:, None]
    return q


def learn(clips, pair_list):
    """Per direction: the missing coordinate of every joint at every moment, averaged over the pairs with
    each given clip counted once."""
    model = dict(joints=JOINTS, perSegment=PER_SEGMENT, phases=len(APP_EVENTS))
    for direction in ("line", "face"):
        _, missing, weight = tables(clips, pair_list, direction)
        model[direction] = ((weight / weight.sum()) @ missing).reshape(-1, len(JOINTS))
    return model


def complete(p: np.ndarray, direction: str, model: dict) -> np.ndarray:
    """One camera's picture of a swing (canonical, at the model's moments) -> the whole figure."""
    return steady(figure(p, direction, np.asarray(model[direction])), AXIS[direction])


def tables(clips, pair_list, direction):
    """direction 'line': given the down-the-line picture, the face-on picture's left/right. 'face': the reverse."""
    count = {}
    for d, f in pair_list:
        key = d if direction == "line" else f
        count[key] = count.get(key, 0) + 1
    given, missing, weight = [], [], []
    for d, f in pair_list:
        src, dst = (clips[d], clips[f]) if direction == "line" else (clips[f], clips[d])
        given.append(src["p"][:, JOINTS].reshape(-1))
        missing.append(dst["p"][:, JOINTS, 0].reshape(-1))
        weight.append(1.0 / count[d if direction == "line" else f])
    return np.array(given), np.array(missing), np.array(weight)


def mediapipe_guess(clip, direction):
    world = np.stack([np.interp(clip["at"], np.arange(64), clip["world"].reshape(64, -1)[:, k]) for k in range(99)], axis=1).reshape(-1, 33, 3)
    height = np.median(world[:, [27, 28], 1].mean(axis=1) - world[:, [11, 12], 1].mean(axis=1))
    depth = -world[:, :, 2] / height
    return (-depth if direction == "line" else depth)[:, JOINTS]


def evaluate(poses: Path, pkl: Path, folds: int = 5):
    clips = canonical(load(poses, pkl))
    pair_list = pairs(clips)
    players = sorted({c["player"] for c in clips})
    print(f"{len(clips)} swings, {len(players)} players, {len(pair_list)} pairs of a down-the-line and a face-on swing of one player")
    order = np.random.default_rng(0).permutation(len(players))
    same = {}
    for i, c in enumerate(clips):
        same.setdefault((c["player"], c["club"], c["view"]), []).append(i)
    floor = [np.abs(clips[a]["p"][:, JOINTS, 0] - clips[b]["p"][:, JOINTS, 0]).mean() for v in same.values() for a in v for b in v if a < b]
    print(f"two swings of one player from the same side differ by {np.mean(floor) * 100:.1f} % of body height: no method can score below that")
    for direction in ("line", "face"):
        errors = {"average professional swing": [], "with limb lengths kept": [], "MediaPipe depth": [], "regression on the picture (24 components)": []}
        spread = {"average professional swing": [], "with limb lengths kept": []}
        for fold in range(folds):
            held = {players[i] for i in order[fold::folds]}
            train = [(d, f) for d, f in pair_list if clips[d]["player"] not in held]
            test = [(d, f) for d, f in pair_list if clips[d]["player"] in held]
            model = learn(clips, train)
            given, missing, weight = tables(clips, train, direction)
            x = (given - given.mean(axis=0))
            _, s, vt = np.linalg.svd(x, full_matrices=False)
            z = x @ vt[:24].T
            w = np.linalg.solve(z.T @ z + np.mean(s[:24] ** 2) / len(z) * np.eye(24), z.T @ (missing - missing.mean(axis=0)))
            for d, f in test:
                src, dst = (clips[d], clips[f]) if direction == "line" else (clips[f], clips[d])
                target = dst["p"][:, JOINTS, 0]
                plain = figure(src["p"], direction, model[direction])
                kept = steady(plain, AXIS[direction])
                errors["average professional swing"].append(np.abs(plain[:, JOINTS, AXIS[direction]] - target).mean())
                errors["with limb lengths kept"].append(np.abs(kept[:, JOINTS, AXIS[direction]] - target).mean())
                guess = mediapipe_guess(src, direction)
                errors["MediaPipe depth"].append(np.abs(guess - guess.mean() + target.mean() - target).mean())
                fitted = missing.mean(axis=0) + (src["p"][:, JOINTS].reshape(-1) - given.mean(axis=0)) @ vt[:24].T @ w
                errors["regression on the picture (24 components)"].append(np.abs(fitted.reshape(target.shape) - target).mean())
                for name, whole in (("average professional swing", plain), ("with limb lengths kept", kept)):
                    lengths = np.array([np.linalg.norm(whole[:, b] - whole[:, a], axis=1) for a, b, _ in LIMBS])
                    spread[name].append((lengths.std(axis=1) / lengths.mean(axis=1)).mean())
        print(f"given only the {'down-the-line' if direction == 'line' else 'face-on'} picture, error of the direction it cannot see, % of body height: "
              + "; ".join(f"{k} {np.mean(v) * 100:.1f}" for k, v in errors.items())
              + ". Limb length CV: " + "; ".join(f"{k} {np.mean(v):.3f}" for k, v in spread.items()))


def train(poses: Path, pkl: Path, out: Path):
    clips = canonical(load(poses, pkl))
    pair_list = pairs(clips)
    model = learn(clips, pair_list)
    model["line"], model["face"] = np.round(model["line"], 4).tolist(), np.round(model["face"], 4).tolist()
    model["source"] = f"{len(pair_list)} pairs of swings of {len({c['player'] for c in clips})} GolfDB players"
    out.write_text(json.dumps(model, separators=(",", ":")) + "\n")
    print(f"{model['source']} -> {out} ({out.stat().st_size // 1024} KB)")


FILL = {**{j: 0 for j in (1, 2, 3, 4, 5, 6, 9, 10)}, 17: 15, 21: 15, 18: 16, 22: 16}
ROOT = Path(__file__).resolve().parents[2]
TABLE = ROOT / "CoachMeCore" / "Sources" / "Avatar" / "Generated" / "SwingPriorTable.swift"
CHECK = ROOT / "CoachMeCore" / "Tests" / "AvatarTests" / "SwingPriorCheckData.swift"


def frames(image, world, aspect, times, phases, direction, model, left_handed=False):
    """What the app does with one video: (times between the first and last phase, (T, 33, 3) metres) or None.
    `image` (T, 33, 2) and `world` (T, 33, 3) are the detector's landmarks, `phases` the 7 phase times."""
    fitted = fuse.fit(image, world, aspect)
    if fitted is None or len(phases) != model["phases"] or any(b <= a for a, b in zip(phases, phases[1:])):
        return None
    p = fuse.metres(image, aspect, fitted)
    times = np.asarray(times, float)
    keep = np.isfinite(p).all(axis=(1, 2)) & (times >= phases[0]) & (times <= phases[-1])
    if keep.sum() < 2:
        return None
    p, times = p[keep], times[keep]
    height = float(np.median(p[:, [11, 12], 1].mean(axis=1) - p[:, [27, 28], 1].mean(axis=1)))
    table = np.asarray(model[direction])
    at = np.interp(times, phases, np.arange(len(phases)) * model["perSegment"])
    learned = np.stack([np.interp(at, np.arange(len(table)), table[:, k]) for k in range(table.shape[1])], axis=1) * height
    column = {j: k for k, j in enumerate(model["joints"])}
    missing = np.zeros((len(p), 33))
    for j in range(33):
        source = FILL.get(j, j)
        if left_handed:
            source = SWAP.get(source, {v: k for k, v in SWAP.items()}.get(source, source))
        missing[:, j] = learned[:, column[source]]
    out = np.zeros((len(p), 33, 3))
    out[:, :, 1] = p[:, :, 1]
    if direction == "line":
        toes = float(np.sum(p[:, [31, 32], 0] - p[:, [29, 30], 0]))
        out[:, :, 2] = p[:, :, 0] if toes >= 0 else -p[:, :, 0]
        out[:, :, 0] = -missing if left_handed else missing
    else:
        out[:, :, 0] = p[:, :, 0]
        out[:, :, 2] = missing
    return times, steady(out, AXIS[direction])


def swift_rows(rows, indent="        "):
    return ",\n".join(indent + "[" + ", ".join(repr(float(v)) for v in row) + "]" for row in rows)


def generate(model_path: Path, poses: Path):
    model = json.loads(model_path.read_text())
    TABLE.parent.mkdir(parents=True, exist_ok=True)
    TABLE.write_text(f"""// Generated by tools/avatar/prior.py generate from {model['source']}.

/// For each moment of the swing (perSegment steps between consecutive phases) and each joint in `joints`:
/// the coordinate one camera cannot see, in body heights (shoulders above ankles), averaged over professional swings.
enum SwingPriorTable {{
    static let perSegment = {model['perSegment']}
    static let phases = {model['phases']}
    static let joints: [Int] = {model['joints']}
    /// Given a down-the-line video: how far each joint is to the face-on camera's right of the hips.
    static let line: [[Double]] = [
{swift_rows(model['line'])}
    ]
    /// Given a face-on video: how far each joint is towards the face-on camera from the hips.
    static let face: [[Double]] = [
{swift_rows(model['face'])}
    ]
}}
""")
    data = np.load(poses)
    image = np.round(data["image"][0].astype(float)[::5], 4)
    world = np.round(data["world"][0].astype(float)[::5], 4)
    aspect = round(float(data["aspect"][0]), 4)
    times = [round(i / 10, 1) for i in range(len(image))]
    phases = [0.0, 0.2, 0.4, 0.6, 0.8, 1.0, 1.2]
    cases = []
    for direction in ("line", "face"):
        for left in (False, True):
            kept, joints = frames(image, world, aspect, times, phases, direction, model, left)
            cases.append((direction, left, joints))
    flat = lambda a: "[" + ", ".join(repr(round(float(v), 6)) for v in np.asarray(a).reshape(-1)) + "]"
    CHECK.write_text(f"""// Generated by tools/avatar/prior.py generate: one packed swing run through the Python reference.

enum SwingPriorCheckData {{
    static let aspect = {aspect}
    static let seconds: [Double] = {times}
    static let phaseSeconds: [Double] = {phases}
    /// [frame][33][x, y], flattened.
    static let image: [Double] = {flat(image)}
    /// [frame][33][x, y, z], flattened.
    static let world: [Double] = {flat(world)}
    /// Per case [frame][33][x, y, z], flattened: down the line right- and left-handed, face-on right- and left-handed.
    static let expected: [[Double]] = [
{",\n".join("        " + flat(j) for _, _, j in cases)}
    ]
}}
""")
    print(f"{TABLE.relative_to(ROOT)}, {CHECK.relative_to(ROOT)} ({len(image)} frames)")


def selftest(model_path: Path):
    model = json.loads(model_path.read_text())
    table = np.asarray(model["line"])
    assert table.shape == ((model["phases"] - 1) * model["perSegment"] + 1, len(model["joints"]))
    column = {j: k for k, j in enumerate(model["joints"])}
    top = 3 * model["perSegment"]
    # A right-handed backswing takes the hands to the face-on picture's left, and the lead shoulder is on its right.
    assert table[top, column[15]] < table[0, column[15]] - 0.1
    assert table[0, column[11]] > table[0, column[12]]
    face = np.asarray(model["face"])
    impact = 5 * model["perSegment"]
    assert (face[:impact + 1, column[31]] > face[:impact + 1, column[29]]).all(), "until impact the toes are nearer the face-on camera than the heels"
    rigid = np.zeros((20, 33, 3))
    rigid[:, :, 0] = np.linspace(0, 1, 33)
    rigid[:, :, 1] = np.linspace(1, 0, 33) ** 2
    rigid[:, :, 2] = np.sin(np.arange(33))
    assert np.abs(steady(rigid, 0) - rigid).max() < 1e-9
    rigid[:, [12, 24]] = rigid[:, [11, 23]] + np.array([0.3, 0.0, 0.0])
    flat = rigid.copy()
    flat[15:, [12, 24], 0] = flat[15:, [11, 23], 0]
    wide = widened(flat, 0)
    for a, b in ACROSS:
        width = np.linalg.norm(wide[:, b] - wide[:, a], axis=1)
        assert width.min() > NARROWEST * np.median(width) - 1e-9, "the body never goes flat"
        assert (np.sign(wide[15:, b, 0] - wide[15:, a, 0]) == np.sign(rigid[0, b, 0] - rigid[0, a, 0])).all()
    assert np.abs(wide[:, :, 1:] - flat[:, :, 1:]).max() == 0
    print("prior selftest ok")


if __name__ == "__main__":
    if len(sys.argv) == 4 and sys.argv[1] == "evaluate":
        evaluate(Path(sys.argv[2]), Path(sys.argv[3]))
    elif len(sys.argv) == 5 and sys.argv[1] == "train":
        train(Path(sys.argv[2]), Path(sys.argv[3]), Path(sys.argv[4]))
    elif len(sys.argv) == 4 and sys.argv[1] == "generate":
        generate(Path(sys.argv[2]), Path(sys.argv[3]))
    elif len(sys.argv) == 3 and sys.argv[1] == "selftest":
        selftest(Path(sys.argv[2]))
    else:
        sys.exit(__doc__)
