#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

python3 - "$@" <<'PY'
import hashlib
import json
import os
import re
import subprocess
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path.cwd()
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
MAX_REVIEWS_PER_PHASE = 1


def load_env() -> dict[str, str]:
    env: dict[str, str] = {}
    for name in (".env.example", ".env.local"):
        path = ROOT / name
        if not path.exists():
            continue
        for raw in path.read_text(encoding="utf-8").splitlines():
            line = raw.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            k, v = line.split("=", 1)
            env[k.strip()] = v.strip()
    env.update(os.environ)
    return env


def snapshot_repo() -> dict[str, str]:
    hashes: dict[str, str] = {}
    for dirpath, dirnames, filenames in os.walk(ROOT):
        dirnames[:] = sorted(d for d in dirnames if d not in SKIP_DIRS)
        for fname in sorted(filenames):
            p = Path(dirpath) / fname
            if p.is_symlink() or not p.is_file():
                continue
            rel = p.relative_to(ROOT).as_posix()
            hashes[rel] = hashlib.sha256(p.read_bytes()).hexdigest()
    return hashes


def parse_contract(path: Path) -> tuple[list[str], list[int]]:
    text = path.read_text(encoding="utf-8")
    criteria: list[str] = []
    checks: list[int] = []
    section = None
    for line in text.splitlines():
        if line.startswith("## "):
            section = line[3:].strip().lower()
            continue
        if section == "how it will be checked":
            m = re.match(r"^(\d+)\.\s+\*\*", line)
            if m:
                checks.append(int(m.group(1)))
        elif section == "criteria and hard thresholds":
            m = re.match(r"^-\s+\*\*([^*]+?):\*\*", line)
            if m:
                criteria.append(m.group(1).strip())
    return criteria, checks


def git_info() -> tuple[str, int]:
    try:
        commit = subprocess.check_output(["git", "rev-parse", "--short", "HEAD"], text=True).strip()
        status = subprocess.check_output(["git", "status", "--porcelain"], text=True)
        uncommitted = sum(1 for line in status.splitlines() if line.strip())
        return commit, uncommitted
    except subprocess.CalledProcessError:
        return "uncommitted", 0


def parse_report(text: str, req_criteria: list[str], req_checks: list[int]) -> tuple[str, list[str]]:
    errors: list[str] = []
    fails: list[str] = []

    verdicts = re.findall(r"^VERDICT:\s*(PASS|FAIL)\s*$", text, re.MULTILINE)
    if len(verdicts) != 1:
        errors.append(f"expected exactly 1 VERDICT line, found {len(verdicts)}")

    seen_criteria: dict[str, list[str]] = {}
    for name, status in re.findall(r"^CRITERION:\s*([^:]+?):\s*(PASS|FAIL)\b", text, re.MULTILINE):
        seen_criteria.setdefault(name.strip(), []).append(status)

    for name in req_criteria:
        statuses = seen_criteria.get(name, [])
        if len(statuses) != 1:
            errors.append(f"criterion '{name}' count={len(statuses)}")
        elif statuses[0] == "FAIL":
            fails.append(f"criterion '{name}' FAILED")
    for extra in set(seen_criteria) - set(req_criteria):
        errors.append(f"unknown criterion '{extra}'")

    seen_checks: dict[int, list[str]] = {}
    for num_s, status in re.findall(r"^CHECK\s+(\d+):\s*(PASS|FAIL)\b", text, re.MULTILINE):
        seen_checks.setdefault(int(num_s), []).append(status)

    for num in req_checks:
        statuses = seen_checks.get(num, [])
        if len(statuses) != 1:
            errors.append(f"check {num} count={len(statuses)}")
        elif statuses[0] == "FAIL":
            fails.append(f"check {num} FAILED")
    for extra in set(seen_checks) - set(req_checks):
        errors.append(f"unknown check {extra}")

    if errors:
        return "ERROR", errors
    if verdicts[0] == "FAIL":
        fails.append("reviewer VERDICT is FAIL")
    elif fails:
        fails.append("reviewer said PASS despite failed lines")
    if fails:
        return "FAIL", fails
    return "PASS", ["all checks and criteria passed"]


def main() -> int:
    args = sys.argv[1:]
    force = "--force" in args
    pos_args = [a for a in args if a != "--force"]
    if len(pos_args) != 1 or pos_args[0] in ("-h", "--help"):
        print("Usage: scripts/evaluate.sh <PHASE_ID> [--force]  (e.g. P1)", file=sys.stderr)
        return 2

    phase_id = pos_args[0]
    contract_path = ROOT / "harness" / "contracts" / f"{phase_id}.md"
    prompt_path = ROOT / "harness" / "prompts" / "evaluator.md"
    if not contract_path.exists():
        print(f"Missing contract: {contract_path}", file=sys.stderr)
        return 2

    eval_dir = ROOT / "harness" / "evaluations"
    existing = sorted(eval_dir.glob(f"{phase_id}-*.md")) if eval_dir.exists() else []
    if len(existing) >= MAX_REVIEWS_PER_PHASE and not force:
        latest = existing[-1].relative_to(ROOT)
        print(
            f"REVIEW_CAP_REACHED: phase {phase_id} already has {len(existing)} evaluation(s) "
            f"(latest: {latest}). Fix real findings once, re-run unit/hygiene tests, log in check-ins.md, "
            "and move on to the next phase. Pass --force only if the owner explicitly asks for another run."
        )
        return 4

    env = load_env()
    cli = env.get("REVIEWER_CLI", "codex").strip() or "codex"
    model = env.get("REVIEWER_MODEL", "").strip()
    effort = env.get("REVIEWER_EFFORT", "medium").strip()

    req_criteria, req_checks = parse_contract(contract_path)
    if not req_criteria or not req_checks:
        print(f"Contract {contract_path} has no parseable criteria or checks", file=sys.stderr)
        return 3

    ts = datetime.now(timezone.utc).strftime("%Y%m%d-%H%M%S")
    run_dir = ROOT / ".harness" / "runs" / f"eval-{phase_id}-{ts}"
    run_dir.mkdir(parents=True, exist_ok=True)
    raw_report = run_dir / "raw-report.md"

    runs_root = ROOT / ".harness" / "runs"
    evidence_runs = sorted(
        p.name for p in runs_root.iterdir()
        if p.is_dir() and not p.name.startswith("eval-")
    ) if runs_root.exists() else []

    commit, uncommitted = git_info()
    full_prompt = (
        prompt_path.read_text(encoding="utf-8")
        + "\n---\n"
        + f"Contract: harness/contracts/{phase_id}.md\n"
        + f"Commit: {commit} (uncommitted files: {uncommitted})\n"
        + f"Required CRITERION names (exact): {json.dumps(req_criteria)}\n"
        + f"Required CHECK numbers: {json.dumps(req_checks)}\n"
        + f"Recorded runs in .harness/runs/: {json.dumps(evidence_runs[-20:])}\n"
    )
    (run_dir / "prompt.md").write_text(full_prompt, encoding="utf-8")

    before = snapshot_repo()
    t0 = time.monotonic()

    if cli == "codex":
        cmd = ["codex", "exec", "-s", "read-only", "-C", str(ROOT), "-o", str(raw_report)]
        if model:
            cmd += ["-m", model]
        if effort:
            cmd += ["-c", f'model_reasoning_effort="{effort}"']
        cmd.append("-")
        proc = subprocess.run(cmd, input=full_prompt, text=True, capture_output=True)
        (run_dir / "stdout.log").write_text(proc.stdout, encoding="utf-8")
        (run_dir / "stderr.log").write_text(proc.stderr, encoding="utf-8")
    elif cli == "claude":
        cmd = ["claude", "-p", "--permission-mode", "plan", "--no-session-persistence"]
        if model:
            cmd += ["--model", model]
        if effort:
            cmd += ["--effort", effort]
        proc = subprocess.run(cmd, input=full_prompt, text=True, capture_output=True)
        raw_report.write_text(proc.stdout, encoding="utf-8")
        (run_dir / "stderr.log").write_text(proc.stderr, encoding="utf-8")
    else:
        print(f"Unsupported REVIEWER_CLI: {cli}", file=sys.stderr)
        return 2

    elapsed_s = round(time.monotonic() - t0, 1)
    after = snapshot_repo()
    changed = sorted(k for k in set(before) | set(after) if before.get(k) != after.get(k))

    report_body = raw_report.read_text(encoding="utf-8") if raw_report.exists() else ""
    if proc.returncode != 0 or not report_body.strip():
        verdict, reasons = "ERROR", [f"reviewer process exit={proc.returncode}, empty_report={not report_body.strip()}"]
    else:
        verdict, reasons = parse_report(report_body, req_criteria, req_checks)

    if changed and verdict != "ERROR":
        verdict = "FAIL"
        reasons.append(f"reviewer modified repo files: {changed}")

    eval_dir.mkdir(parents=True, exist_ok=True)
    eval_path = eval_dir / f"{phase_id}-{ts}.md"

    footer = (
        "\n\n---\n"
        f"FINAL VERDICT: {verdict}\n"
        f"Reasons: {'; '.join(reasons)}\n"
        f"Contract: harness/contracts/{phase_id}.md\n"
        f"Commit: {commit} (uncommitted: {uncommitted})\n"
        f"Reviewer: {cli} (model={model or 'default'}, effort={effort or 'default'})\n"
        f"Duration: {elapsed_s}s\n"
        f"Changed files: {json.dumps(changed)}\n"
    )
    eval_path.write_text(report_body.rstrip() + footer, encoding="utf-8")
    print(f"Evaluation written to {eval_path.relative_to(ROOT)}")
    print(f"FINAL VERDICT: {verdict} ({'; '.join(reasons)})")
    return {"PASS": 0, "FAIL": 1, "ERROR": 3}[verdict]


sys.exit(main())
PY
