---
repo: harness
updated: 2026-12-07
---

## Goal
A plugin (Claude Code first, Copilot later) that makes agent-built code trustworthy without ceremony: one coordinator thread, zero-context workers, hook-enforced gates. Design in `CONCEPT.md`.

## Active workstream
- Two-week pilot on Ionian Flow, 2026-12-07 to 2026-12-21, switched on by the config file in that repo.
- Merged today: hand-off gate (`docs/designs/coordinator-hands-off.md`, F1 to F5), `dev/measure-tokens.sh`, and the commit gate rework: every repo a commit can run in is checked, from its root (`lib/commit-dir.sh`). 1085 checks green.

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

## Debt
- Read gate: `<`, `$( )`, continuations uncounted; `~` in `cd` not expanded.
- Hand-off gaps, rare in the replay: script files, computed paths, writes into other repos, `git apply`, `patch`, `rm`.
- Commit gate: `cd "$PWD"` and `cd "$(git rev-parse --show-toplevel)"` are denied; a suite slower than the 180 s hook limit passes unchecked unless it limits itself.
- `gate.log` forged entries: counters must read fields by position.
- Read and commit gates call `lib/config.sh` per key; move to `--get`. No `claude plugin eval` cases.
- `docs/constitution.md` template (`CONCEPT.md` 5a) not built.

## Next
Fix what the pilot finds. On 2026-12-21 write the milestone 1 lessons: catches, wrong denials, token cost, and whether a fixed task set (eval suite) is worth building.
