#!/usr/bin/env python3
"""Summarise a phase 1 run directory into one screen.

Reads only files written by phase1_baseline.sh, Repo2RLEnv and Harbor.
Standard library only, so it runs with any Python 3.9+.

Layout it expects under RUN_DIR:
  <repo>__<pipeline>/gen.log            console output of `repo2rlenv generate`
  <repo>__<pipeline>/meta.env           KEY=VALUE lines written by the driver
  <repo>__<pipeline>/tasks/<task>/task.toml
  <repo>__<pipeline>/jobs/<control>/<trial>/result.json   control = oracle | nop
"""
from __future__ import annotations

import ast
import json
import re
import sys
from pathlib import Path

ANSI = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]")


def read_meta(path: Path) -> dict[str, str]:
    meta: dict[str, str] = {}
    if path.is_file():
        for line in path.read_text(errors="replace").splitlines():
            if "=" in line:
                key, _, value = line.partition("=")
                meta[key.strip()] = value.strip()
    return meta


def parse_gen_log(path: Path) -> dict:
    """Pull candidates / emitted / skip reasons out of the generation log.

    Returns None for a value that could not be found; the caller prints "?"
    rather than a guessed number.
    """
    out = {"candidates": None, "emitted": None, "skip_reasons": None}
    if not path.is_file():
        return out
    text = ANSI.sub("", path.read_text(errors="replace"))
    for key in ("candidates", "emitted"):
        hits = re.findall(rf"\b{key}\b\D{{0,12}}(\d+)", text)
        if hits:
            out[key] = int(hits[-1])
    hits = re.findall(r"\bskipped\b[^\n{]*(\{[^{}]*\})", text)
    if hits:
        try:
            parsed = ast.literal_eval(hits[-1])
            if isinstance(parsed, dict):
                out["skip_reasons"] = {str(k): int(v) for k, v in parsed.items()}
        except (ValueError, SyntaxError):
            pass
    return out


def trial_reward(result: dict):
    """Return (reward, error_type). reward is None when the trial was not graded."""
    err = result.get("exception_info") or None
    err_type = (err or {}).get("exception_type") if isinstance(err, dict) else None
    rewards = (result.get("verifier_result") or {}).get("rewards") or {}
    reward = None
    if isinstance(rewards, dict) and rewards:
        reward = rewards.get("reward", next(iter(rewards.values())))
    return reward, err_type


def read_control(job_root: Path) -> dict[str, tuple]:
    """task name -> (reward, error_type) for one control job directory."""
    seen: dict[str, tuple] = {}
    if not job_root.is_dir():
        return seen
    for result_file in sorted(job_root.glob("*/*/result.json")) + sorted(job_root.glob("*/result.json")):
        try:
            data = json.loads(result_file.read_text())
        except (OSError, ValueError):
            continue
        name = data.get("task_name")
        if not name or "verifier_result" not in data and "exception_info" not in data:
            continue
        seen[str(name)] = trial_reward(data)
    return seen


def fmt(value) -> str:
    return "?" if value is None else str(value)


def main() -> int:
    run_dir = Path(sys.argv[1]).expanduser()
    rows = []
    reasons_total: dict[str, int] = {}
    errors_total: dict[str, int] = {}
    totals = {"emitted": 0, "oracle_ok": 0, "nop_ok": 0, "both_ok": 0}

    for cell in sorted(p for p in run_dir.iterdir() if p.is_dir() and "__" in p.name):
        meta = read_meta(cell / "meta.env")
        gen = parse_gen_log(cell / "gen.log")
        tasks = sorted(p.parent.name for p in (cell / "tasks").glob("*/task.toml")) if (cell / "tasks").is_dir() else []
        oracle = read_control(cell / "jobs" / "oracle")
        nop = read_control(cell / "jobs" / "nop")

        oracle_ok = sum(1 for t in tasks if oracle.get(t, (None, None))[0] == 1)
        nop_ok = sum(1 for t in tasks if nop.get(t, (None, None))[0] == 0)
        both_ok = sum(
            1 for t in tasks
            if oracle.get(t, (None, None))[0] == 1 and nop.get(t, (None, None))[0] == 0
        )
        for control in (oracle, nop):
            for _, err_type in control.values():
                if err_type:
                    errors_total[err_type] = errors_total.get(err_type, 0) + 1
        for reason, count in (gen["skip_reasons"] or {}).items():
            reasons_total[reason] = reasons_total.get(reason, 0) + count

        controls_ran = meta.get("controls", "skipped")
        rows.append((
            meta.get("repo", cell.name.split("__")[0]),
            meta.get("pipeline", cell.name.split("__")[-1]),
            meta.get("gen_status", "?"),
            fmt(gen["candidates"]),
            str(len(tasks)),
            f"{oracle_ok}/{len(oracle)}" if controls_ran == "ran" else controls_ran,
            f"{nop_ok}/{len(nop)}" if controls_ran == "ran" else controls_ran,
            str(both_ok) if controls_ran == "ran" else "-",
            meta.get("gen_minutes", "?"),
        ))
        totals["emitted"] += len(tasks)
        totals["oracle_ok"] += oracle_ok
        totals["nop_ok"] += nop_ok
        totals["both_ok"] += both_ok

    header = ("repo", "pipeline", "gen", "cand", "tasks", "oracle=1", "nop=0", "both", "min")
    widths = [max(len(str(r[i])) for r in rows + [header]) for i in range(len(header))]
    line = lambda r: "  ".join(str(v).ljust(widths[i]) for i, v in enumerate(r))  # noqa: E731
    print(line(header))
    for row in rows:
        print(line(row))
    if not rows:
        print("(no repo/pipeline directories found)")

    print(f"total: tasks {totals['emitted']}  oracle=1 {totals['oracle_ok']}  "
          f"nop=0 {totals['nop_ok']}  both {totals['both_ok']}")
    if reasons_total:
        top = sorted(reasons_total.items(), key=lambda kv: -kv[1])[:6]
        print("skip reasons: " + ", ".join(f"{k} {v}" for k, v in top))
    else:
        print("skip reasons: not found in logs (read gen.log)")
    if errors_total:
        top = sorted(errors_total.items(), key=lambda kv: -kv[1])[:4]
        print("control errors: " + ", ".join(f"{k} {v}" for k, v in top))

    for boot in sorted(run_dir.glob("bootstrap/*/*/result.json")):
        try:
            data = json.loads(boot.read_text())
        except (OSError, ValueError):
            continue
        print(f"bootstrap {data.get('repo', boot.parent.parent.name)}: "
              f"turns {data.get('iterations', '?')}  "
              f"build {round(float(data.get('build_time_sec', 0)) / 60, 1)} min  "
              f"smoke {data.get('smoke_passed', '?')}  verify {data.get('verify_passed', '?')}  "
              f"cost est ${round(float(data.get('llm_cost_estimate_usd', 0) or 0), 2)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
