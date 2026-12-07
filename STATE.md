---
repo: harness
updated: 2026-12-01
---

## Goal
A plugin (Claude Code first, Copilot later) that makes agent-built code trustworthy without ceremony: one coordinator thread, zero-context workers, hook-enforced gates. Design in `CONCEPT.md`.

## Active workstream
- `docs/designs/coordinator-hands-off.md` F2 and F3 built on branch `handoff-gate`, NOT merged: held to go deeper first. Adds `hooks/handoff-gate.sh`, `lib/write-targets.sh`, `lib/config.sh --get`. Main has F1, F4, F5 and read-gate-v2.
- On main, pushed: `tests/run.sh` dash check scans every tracked file by bytes, fails closed; `agents/drafter.md` gains `## Prose` and a word-count self-check; orphan rule in `agents/coder.md` Tidy step and `agents/reviewer.md` item 5. 513 checks green.

## Architecture
- `hooks/hooks.json`: `Read|Bash` -> `read-gate.sh` (budgets, fails open); `Bash` -> `commit-gate.sh` (secrets, suite, tests required, fails closed); branch adds writes and `Bash` -> `handoff-gate.sh` (main thread writes only `[handoff] allow`, fails open).
- `agents/`: `reader` (Haiku); `coder`, `reviewer`, `drafter` (Sonnet); three spec reviewers (Opus). `skills/`: `spec-draft`, `spec-review`, `tdd`, `state`.

## Decisions
- Main thread is architect; workers code, draft and probe. Detected by empty `agent_id`.
- Coders work in worktrees; the live plugin is a pinned checkout advanced only on a green suite.
- Hand-off gate protects its own config; only the user turns it off.
- Protective gates fail closed, token-saving gates fail open.
- Drafter prose rules: credited ASD-STE100 subset without its dictionary, so exact names survive.
- Coders remove only what their change left unused; older dead code goes under CONCERNS.
- Personal writing rules stay in global user instructions; the plugin ships only rules its agents need.
- Suite text checks match bytes with `LC_ALL=C grep`; macOS grep has no `-P`.

## Debt
- Suite about 110 s; the 30 s rule in `AGENTS.md` needs a decision.
- Read gate: `<`, `$( )`, continuations uncounted. Commit gate blind to variables and later heredocs.
- Hand-off parser gaps: interpreters, `git apply`, `patch`, variables, `$( )`, deep strings, `rm`; long strings slow; leaves `BASH_REMATCH` set.
- `gate.log` forged entries: counters must read fields by position.
- `..` collapsed before symlinks; outward `STATE.md` symlink passes; `/tmp` fallback log untested.
- Read and commit gates call `lib/config.sh` per key; move to `--get`. Flat TOML. No `claude plugin eval` cases.
- `docs/constitution.md` template (`CONCEPT.md` 5a) not built.

## Next
Set the scope for deepening the hand-off gate on `handoff-gate` with the user, then merge to main.
