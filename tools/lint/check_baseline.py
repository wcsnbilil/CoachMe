"""Fails when a lint baseline gains an entry the base ref does not have.

  python3 tools/lint/check_baseline.py origin/main
"""
import json
import subprocess
import sys
from collections import Counter

BASELINES = ["tools/lint/baseline-rules.json", "tools/lint/baseline-thresholds.json"]


def key(entry):
    v = entry["violation"]
    return v["ruleIdentifier"], v["location"]["file"], entry["text"]


def entries_at(ref, path):
    if subprocess.run(["git", "rev-parse", "--verify", "--quiet", f"{ref}^{{commit}}"], capture_output=True).returncode != 0:
        sys.exit(f"找不到 {ref}，没法和它比较")
    if not subprocess.run(["git", "ls-tree", "--name-only", ref, "--", path], capture_output=True, text=True).stdout.strip():
        return None
    shown = subprocess.run(["git", "show", f"{ref}:{path}"], capture_output=True, text=True)
    if shown.returncode != 0:
        sys.exit(f"读不出 {ref}:{path}：{shown.stderr.strip()}")
    return json.loads(shown.stdout)


def main():
    base = sys.argv[1]
    grew = False
    for path in BASELINES:
        now = json.load(open(path, encoding="utf-8"))
        before = entries_at(base, path)
        if before is None:
            print(f"{path}: {len(now)}（{base} 上还没有基线）")
            continue
        print(f"{path}: {len(before)} -> {len(now)}")
        added = Counter(map(key, now)) - Counter(map(key, before))
        for rule, file, text in added:
            print(f"  新进基线：{rule} {file}: {text.strip()}")
        if added:
            grew = True
    if grew:
        print("基线只许变小。修掉新增的违规，不要把它记进基线。")
        sys.exit(1)


if __name__ == "__main__":
    main()
