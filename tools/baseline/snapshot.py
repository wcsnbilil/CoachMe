"""expected.json as committed on a git ref, for the no-drop gates."""
import json
import subprocess
import sys


def expected_at(ref, path, root):
    """Parsed file on ref; None only when ref is valid and the file is not there yet."""
    def git(*args):
        return subprocess.run(["git", *args], capture_output=True, text=True, cwd=root)

    if git("rev-parse", "--verify", "--quiet", f"{ref}^{{commit}}").returncode != 0:
        sys.exit(f"找不到 {ref}，没法和它比较（CI 里要 fetch 基准分支）")
    if not git("ls-tree", "--name-only", ref, "--", str(path)).stdout.strip():
        return None
    shown = git("show", f"{ref}:{path}")
    if shown.returncode != 0:
        sys.exit(f"读不出 {ref}:{path}：{shown.stderr.strip()}")
    return json.loads(shown.stdout)
