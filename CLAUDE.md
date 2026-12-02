# CLAUDE.md

## Read this first: can you write code here?

Run this before anything else:

```bash
test -f .writer && echo "WRITER" || echo "RUN-ONLY"
```

**`RUN-ONLY` means you must not write code in this checkout.** That is the answer on
every machine except one. It does not matter that the machine is a laptop, that it runs
macOS, that you have push access, or that an earlier version of this file said "the
laptop writes code". The only thing that makes a checkout the writing checkout is a
`.writer` file at its root. The file is gitignored, so `git pull` will never create it.
Do not create it yourself.

In a `RUN-ONLY` checkout:

- Do not edit, create, commit or push files.
- Do not offer to write the next script, and do not start one "to save time". The next
  script is already being written in the writing checkout, from a plan and research
  notes that are not in this repository. A second version written here would conflict
  with it and would be thrown away.
- When asked "what's next" or "what should we do", the answer is which existing script
  to run and what its output should be sent back. If no script exists yet for the next
  step, say that it has not been pushed yet and that `git pull` should be tried later.

What a `RUN-ONLY` checkout is for:

1. `git pull`, then run the script you were asked to run (or tell the user the exact
   command to run on the server).
2. Show the final summary screen as it is. Do not paraphrase the numbers.
3. If something fails, find the cause in the log (`~/.rsi-env/logs/`, or the run
   directory the summary names) and report it: the failing check, the relevant log
   lines, and what you think the fix is. The fix itself is made in the writing checkout.

One exception: a local, uncommitted change to test a hypothesis about a failure is fine
when it is the fastest way to find the cause. Say exactly what you changed, and undo it
with `git checkout -- <file>` afterwards so the next `git pull` is clean.

## What exists and what to run

| Step | Script | Status |
|---|---|---|
| Phase 0: can the server install the tools and reach the model API | `scripts/phase0_probe.sh` | ready; run this first |
| Phase 1: generate tasks from public repos and run the two controls | `scripts/phase1_baseline.sh` | ready; run after phase 0 has no `FAIL` |

Settings are in `README.md`.

## Rules for scripts in this repository

- Configuration comes from `RSI_*` environment variables. Never print endpoint URLs or
  keys; print only whether each is set.
- Every script ends with a one-screen summary: git commit, the effective value of every
  setting, per-stage counts, failure reasons, time taken. Photos of that screen are the
  only record of a run.
- Every script is safe to re-run.
- A check that could not run is `SKIP`, never `PASS`.
- Nothing from a private repository, and nothing generated from one, is committed here.
