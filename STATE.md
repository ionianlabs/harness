---
repo: harness
updated: 2026-12-07
---

## Goal
A plugin (Claude Code first, Copilot later) that makes agent-built code trustworthy without ceremony: one coordinator thread, zero-context workers, hook-enforced gates. Design in `CONCEPT.md`.

## Active workstream
- Hand-off gate merged to main (`40569a2`) and live in `harness-live`; main not pushed. Spec `docs/designs/coordinator-hands-off.md`, F1 to F5 built. 997 checks green.
- Hardened on a replay of 1,750 real main-thread calls: 272 writes denied, no wrong denial found. Added: working directory inside `.git` (F2.23), inline Python and Node scripts with a literal path (F3.14 to F3.18).
- Branch `measure-tokens`, not merged: `dev/measure-tokens.sh`, tokens per session, main thread against workers.

## Architecture
- `hooks/hooks.json`: `Read|Bash` -> `read-gate.sh` (budgets, fails open); `Bash` -> `commit-gate.sh` (secrets, suite, tests required, fails closed); file tools and `Bash` -> `handoff-gate.sh` (main thread writes only `[handoff] allow`, fails open) with `lib/write-targets.sh`.
- `agents/`: `reader` (Haiku); `coder`, `reviewer`, `drafter` (Sonnet); three spec reviewers (Opus). `skills/`: `spec-draft`, `spec-review`, `tdd`, `state`.

## Decisions
- Main thread is architect; workers code, draft and probe. Detected by empty `agent_id`.
- Coders work in worktrees; the live plugin is a pinned checkout advanced only on a green suite.
- Hand-off gate protects its own config; only the user turns it off.
- Protective gates fail closed, token-saving gates fail open.
- Script writes count only with a literal path bound once; when in doubt, allow: a wrong denial blocks a session.
- The 30 s suite rule stays: 9 to 29 s measured, depending on load.
- Token savings need a fixed task set: everyday sessions range from 1.8M to 97.8M tokens.
- Coders remove only what their change left unused; older dead code goes under CONCERNS.
- Personal writing rules stay in global user instructions.

## Debt
- Read gate: `<`, `$( )`, continuations uncounted. Commit gate blind to variables and later heredocs.
- Hand-off gaps, rare in the replay: script files, computed paths, writes into other repos, `git apply`, `patch`, `rm`. Quoted strings over 50k characters take about 5 s.
- `gate.log` forged entries: counters must read fields by position.
- Read and commit gates call `lib/config.sh` per key; move to `--get`. No `claude plugin eval` cases.
- `docs/constitution.md` template (`CONCEPT.md` 5a) not built.

## Next
Push main, then decide with the user whether to start the two-week pilot on Ionian Flow, which needs a `harness.toml` there.
