# CLAUDE.md

## Where code is written and where it runs

This repository is edited in one place and run in another.

- **The laptop checkout is the only place code is written.** Commits and pushes come from there.
- **A server checkout only pulls and runs.** If you are working in a checkout on the
  server, do not edit, commit or push. Two sides committing makes the histories diverge,
  and the server has no way to send files back except photos of the screen.

On the server, the job is:

1. `git pull`, then run the script you were asked to run.
2. Show the final summary screen as it is. Do not paraphrase the numbers.
3. If something fails, find the cause in the log (`~/.rsi-env/logs/`) and report it:
   the failing check, the relevant log lines, and what you think the fix is. The fix
   itself is made on the laptop.

A local, uncommitted change to test a hypothesis is fine when it is the fastest way to
find a cause. Say exactly what you changed, and undo it with `git checkout -- <file>`
afterwards so the next `git pull` is clean.

## Rules for scripts in this repository

- Configuration comes from `RSI_*` environment variables. Never print endpoint URLs or
  keys; print only whether each is set.
- Every script ends with a one-screen summary: git commit, the effective value of every
  setting, per-stage counts, failure reasons, time taken. Photos of that screen are the
  only record of a run.
- Every script is safe to re-run.
- A check that could not run is `SKIP`, never `PASS`.
- Nothing from a private repository, and nothing generated from one, is committed here.
