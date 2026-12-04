#!/usr/bin/env python3
from __future__ import annotations

import json
import os
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SKIP_DIRS = {
    ".git",
    ".harness",
    "data",
    "reports",
    ".venv",
    "__pycache__",
    ".pytest_cache",
    ".build",
    "node_modules",
    ".next",
}


def main() -> int:
    errors: list[str] = []
    owner_user = os.environ.get("USER", "").strip()
    name_re = re.compile(re.escape(owner_user), re.IGNORECASE) if len(owner_user) >= 3 else None
    home_path_re = re.compile(r"/Users/[A-Za-z0-9._-]+")

    for dirpath, dirnames, filenames in os.walk(ROOT):
        dirnames[:] = sorted(d for d in dirnames if d not in SKIP_DIRS)
        for fname in sorted(filenames):
            p = Path(dirpath) / fname
            if p.is_symlink() or not p.is_file():
                continue
            rel = p.relative_to(ROOT).as_posix()
            try:
                text = p.read_text(encoding="utf-8")
            except UnicodeDecodeError:
                continue
            if name_re and name_re.search(text):
                errors.append(f"personal username matched in {rel}")
            if home_path_re.search(text):
                errors.append(f"hardcoded /Users/<name> path in {rel}")
            if rel.startswith("src/") and re.search(r"^\s*(from|import)\s+(tests|harness)\b", text, re.MULTILINE):
                errors.append(f"forbidden test/harness import in {rel}")

    fl = ROOT / "feature-list.json"
    if fl.exists():
        try:
            json.loads(fl.read_text(encoding="utf-8"))
        except json.JSONDecodeError as exc:
            errors.append(f"invalid feature-list.json: {exc}")
    else:
        errors.append("missing feature-list.json")

    if (ROOT / ".git").exists():
        res = subprocess.run(
            ["git", "log", "--all", "--format=%an %ae %cn %ce %s"],
            cwd=ROOT,
            capture_output=True,
            text=True,
        )
        if res.returncode == 0 and name_re and name_re.search(res.stdout):
            errors.append("personal username found in git history")

    if errors:
        for err in errors:
            print(f"HYGIENE FAIL: {err}", file=sys.stderr)
        return 1

    print("HYGIENE OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
