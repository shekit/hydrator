# HydrateMac — Agent Instructions

Native macOS hydration reminder app with realistic Metal water shaders, floating windows, linked multi-screen cascading fill/drain, and on-device CoreML + Vision drinking detection.
Source of truth: `brief.md` (what & why) and `PLAN.md` (phases).

## Repo Layout
| Path | Purpose |
|---|---|
| `brief.md` | Product scope and design decisions (source of truth) |
| `PLAN.md` | Ordered phases and try-it outcomes |
| `feature-list.json` | Phase features, verification lines, status, evidence |
| `project-progress.md` | Newest-first log of commits, decisions, findings, blockers, state |
| `check-ins.md` | Owner check-ins at each phase end |
| `harness/contracts/` | Written "done" contract per phase (`P1.md`, `P2.md`, `P3.md`) |
| `harness/prompts/` | Independent reviewer prompt (`evaluator.md`) |
| `harness/evaluations/` | Committed independent reviewer reports (max 1 per phase) |
| `scripts/` | Harness and build scripts (`evaluate.sh`, `check-hygiene.sh`, `build-app.sh`, `export-model.sh`) |
| `src/` | Product Swift & Metal code (`HydrateCore`, `HydrateVision`, `HydrateApp`) |
| `resources/` | Bundled CoreML model, Metal shader source, `Info.plist` |
| `tests/` | Unit and end-to-end verification tests (never imported by `src/`) |
| `data/` | Gitignored runtime data |
| `dist/` | Gitignored built `.app` bundle |
| `.harness/` | Gitignored scratch runs, review artifacts, temp files |

## Session Routine
**Start**
1. Read `AGENTS.md`, `brief.md`, `PLAN.md`, the top entries of `project-progress.md`, and `feature-list.json`.
2. Find the first phase in `feature-list.json` with `failing` features.
3. Inspect recent commits (`git log -n 10 --oneline`).

**During**
1. Follow the phase contract in `harness/contracts/<ID>.md` (write the contract first if starting a new phase).
2. Build one feature at a time; commit after each feature with its ID prefix (e.g., `P1.1: ...`).
3. Verify using isolated dev/test config (`HYDRATE_DATA_DIR=.harness/...`), never polluting live `data/` or live `UserDefaults`.
4. Run unit tests, end-to-end checks, and `./scripts/check-hygiene.sh`.
5. Run the independent reviewer **at most once per phase**: `./scripts/evaluate.sh <ID>`.
   - If `PASS`: record the report path in `feature-list.json` and mark phase features `passing`.
   - If `FAIL`: fix the concrete bugs found, re-run unit/E2E tests and `./scripts/check-hygiene.sh`, commit the fixes, note both the report path and fix commit in `feature-list.json` + `check-ins.md`, and **move straight on to the next phase** — **do NOT re-run `evaluate.sh` for the same phase**.

**End**
1. Run `./scripts/check-hygiene.sh`.
2. Commit finished work (never leave a feature half-committed).
3. Update `project-progress.md` (newest first) and append the phase check-in to `check-ins.md`.

## Hard Rules
1. **No personal names.** Keep the owner's personal name and home-directory username out of every file, path, log, and commit. Use relative paths or `$HOME` / `$(git rev-parse --show-toplevel)`. Use repo git identity `shekit <8786917+shekit@users.noreply.github.com>`.
2. **Everything stays in the project folder.** All runtime data, logs, caches, temp, and scratch files live inside this repo (`data/`, `reports/`, `dist/`, `.harness/`). Never write project scratch files to `/tmp`.
3. **Git discipline.** Commit after each feature. Never force-push and never rewrite history.
4. **Autonomous when away.** Make the simplest choice that fits `brief.md` and record the choice and reason in `project-progress.md`.
5. **1-review cap & 2-hour blocker cap.** Maximum **1 `scripts/evaluate.sh <PHASE>` run per phase** (enforced in code). Never loop on reviews.
6. **Numbers from source, not memory.** Verify timings, counts, flags, schemas, and output directly from commands/files.
7. **Dev first, release separately.** Test completely against isolated dev/test config first.
8. **Never weaken verification.** Never delete or weaken unit tests, hygiene checks, or contract criteria to force a pass.
9. **Privacy & security.** No network calls at runtime (100% on-device Vision/CoreML); never commit secrets/tokens.
10. **Clean separation.** Product code in `src/` never imports from `tests/` or `harness/`.

## Code Principles
- **Pristine code:** smallest change, delete before adding, no dead code, no TODOs, no duplicates.
- **Near-zero comments:** no narrating comments or commented-out code; comment only non-obvious external quirks (max 3 lines).
- **Flat & clear:** early returns, shallow nesting, typed models, explicit edge validation.
- **Idempotent & loud:** safe to re-run; no silent fallbacks that mask real bugs.

## Phase Check-In Format
End every phase in `check-ins.md` and your final message with these exact 6 short sections:
- **Built:** what was implemented (files/components)
- **Took:** duration per step/stage
- **Try it:** table of `Action | Expected result`
- **Scenarios:** one plain-English line per verified end-to-end scenario
- **Waiting on you:** permissions, manual steps, or decisions needed
- **Review:** independent reviewer verdict, report path, and bugs fixed
