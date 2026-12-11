"""Markdown table from phase_stress.py outputs: python tools/robustness/phase_stress_report.py res/*.json"""
import json
import sys
from pathlib import Path

COLS = [("no_phases", "认不出阶段"), ("crop_used", "用了人物增强"), ("pce", "7 阶段准确率"),
        ("top_impact", "顶点+击球准确率"), ("address_top_impact_all_ok", "准备/顶点/击球全对")]


def row(name, s):
    return f"| {name} | {s['clips']} | " + " | ".join(f"{s[k]:.0%}" for k, _ in COLS) + " |"


def main():
    reports = [json.loads(Path(p).read_text(encoding="utf-8")) for p in sys.argv[1:]]
    reports.sort(key=lambda r: (r["view"], r["condition"]))
    out = ["| 情况 | 段数 | " + " | ".join(t for _, t in COLS) + " |", "|---|---" + "|---" * len(COLS) + "|"]
    for r in reports:
        name = r["condition"] + ("" if r["view"] == "down-the-line" else f"（{r['view']}）")
        out.append(row(name, r["all"]))
        if r.get("real_time"):
            out.append(row("　└ 实时", r["real_time"]))
    print("\n".join(out))


if __name__ == "__main__":
    main()
