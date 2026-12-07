#!/bin/bash
# Token use per Claude Code session, main thread vs workers, by model. Numbers only, no transcript text.
# usage: bash dev/measure-tokens.sh [--raw] FROM TO PROJECT_DIR...   (FROM, TO as YYYY-MM-DD, inclusive, UTC)
# PROJECT_DIR is a folder under ~/.claude/projects (override the root with CLAUDE_PROJECTS_DIR) or a path.
# Why bash + jq: the transcripts are JSON lines and jq groups and dedupes them in a few lines; no extra runtime.
#
# Definition (SC5 of docs/designs/coordinator-hands-off.md): per session,
#   tokens = input_tokens + cache_creation_input_tokens + cache_read_input_tokens + output_tokens.
# - A session is one <project>/<id>.jsonl; it belongs to the window by the date of its first timestamp.
# - One API response is written as several lines (one per content block) with the same message.id and
#   the same usage. Usage is counted once per message.id. Tool calls are counted per tool_use id over all lines.
# - Main = assistant entries not marked isSidechain. Workers = sidechain entries in the main file plus every
#   <project>/<id>/subagents/agent-*.jsonl (the real home of subagent usage). Dispatches = Agent or Task tool_use
#   blocks in the main thread.
# - Medians are over all sessions in the window (a session without worker usage counts as 0).
raw=0; [ "$1" = "--raw" ] && { raw=1; shift; }
from="$1"; to="$2"; shift 2 2>/dev/null
[ -n "$to" ] && [ $# -gt 0 ] || { echo "usage: bash dev/measure-tokens.sh [--raw] FROM TO PROJECT_DIR..." >&2; exit 2; }
command -v jq >/dev/null || { echo "jq is required" >&2; exit 2; }
root="${CLAUDE_PROJECTS_DIR:-$HOME/.claude/projects}"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT

# one JSON object per session: start, rows per side and model, tool calls, dispatches
SESSION='
def blocks: (.message.content | if type == "array" then .[] else empty end);
def rows($side): [ .[] | select(.message.usage != null and .message.id != null) ]
  | unique_by(.message.id) | group_by(.message.model)
  | map({side: $side, model: (.[0].message.model // "unknown"),
         i: (map(.message.usage.input_tokens // 0) | add),
         c: (map(.message.usage.cache_creation_input_tokens // 0) | add),
         r: (map(.message.usage.cache_read_input_tokens // 0) | add),
         o: (map(.message.usage.output_tokens // 0) | add)});
def tools: [ .[] | blocks | select(.type == "tool_use") | .id ] | unique | length;
def asst: map(select(.type == "assistant"));
($m | asst) as $ma | ($w | asst) as $wa
| ($ma | map(select(.isSidechain != true))) as $main
| ($ma | map(select(.isSidechain == true)) + $wa) as $work
| { start: (([$m[] | .timestamp // empty] | min // "") [0:10]),
    rows: (($main | rows("main")) + ($work | rows("work"))),
    tm: ($main | tools), tw: ($work | tools),
    disp: ([ $main[] | blocks | select(.type == "tool_use" and (.name == "Agent" or .name == "Task")) | .id ] | unique | length) }'

for p in "$@"; do
  d="$p"; [ -d "$d" ] || d="$root/$p"
  [ -d "$d" ] || { echo "no such project folder: $p" >&2; continue; }
  name="$(basename -- "$d")"; : > "$tmp/$name.jsonl"
  for f in "$d"/*.jsonl; do
    [ -f "$f" ] || continue
    sid="$(basename -- "$f" .jsonl)"; : > "$tmp/w"
    [ -d "$d/$sid/subagents" ] && find "$d/$sid/subagents" -name 'agent-*.jsonl' -exec cat {} + > "$tmp/w" 2>/dev/null
    jq -n -c --slurpfile m "$f" --slurpfile w "$tmp/w" "$SESSION" >> "$tmp/$name.jsonl" 2>/dev/null
  done
done

# statistics over a set of sessions (slurped), as TSV: header line then one line per (side, model)
STATS='
def med: sort | if length == 0 then 0 else (length / 2 | floor) as $k | if length % 2 == 1 then .[$k] else (.[$k-1] + .[$k]) / 2 end end;
def sess($side; $ks; $mod): map([.rows[] | select(.side == $side and ($mod == "*" or .model == $mod)) | [. as $r | $ks[] | $r[.]] | add] | add // 0);
. as $S | ($S | length) as $n
| (["main", "work"] | map(. as $side | ($S | map(.rows[] | select(.side == $side) | .model) | unique | map([$side, .]) + [[$side, "*"]])) | add) as $keys
| ([ "H", $n, ($S | map(.tm) | add // 0), ($S | map(.tw) | add // 0), ($S | map(.disp) | add // 0),
     ($S | sess("main"; ["i","c","r","o"]; "*") | [min // 0, med, max // 0] | map(floor | tostring) | join("/")) ] | @tsv),
  ($keys[] | . as [$side, $mod]
   | [ $side, $mod,
       ($S | map(select(any(.rows[]; .side == $side and ($mod == "*" or .model == $mod)))) | length),
       ( [ ["i"], ["c"], ["r"], ["o"], ["i","c","r","o"] ][] as $ks
         | ($S | sess($side; $ks; $mod)) | [med, add // 0] | .[] ) ] | @tsv)'

fmt='
function h(x) { if (raw) return sprintf("%d", x); if (x >= 1e9) return sprintf("%.2fG", x/1e9); if (x >= 1e6) return sprintf("%.1fM", x/1e6); if (x >= 1e4) return sprintf("%.0fk", x/1e3); return sprintf("%d", x) }
$1 == "H" { printf "%s\n  sessions %d | tool calls main %d, workers %d | worker dispatches %d | main tokens per session min/median/max %s\n", title, $2, $3, $4, $5, $6; printf "  %-5s %-22s %4s | %17s | %17s | %17s | %17s | %17s\n", "side", "model", "n", "input med/total", "cache-write", "cache-read", "output", "ALL"; next }
{ printf "  %-5s %-22s %4d |", $1, $2, $3; for (k = 4; k <= 12; k += 2) printf " %7s /%8s |", h($k), h($(k+1)); printf "\n" }'

all="$tmp/ALL.jsonl"; : > "$all"
count=0
for p in "$@"; do
  name="$(basename -- "$p")"; [ -f "$tmp/$name.jsonl" ] || continue
  count=$((count+1))
  jq -c --arg f "$from" --arg t "$to" 'select(.start != "" and .start >= $f and .start <= $t)' "$tmp/$name.jsonl" > "$tmp/$name.win"
  cat "$tmp/$name.win" >> "$all"
  jq -s -r "$STATS" "$tmp/$name.win" | awk -F'\t' -v raw=$raw -v title="$name  [$from .. $to]" "$fmt"
done
if [ "$count" -gt 1 ]; then jq -s -r "$STATS" "$all" | awk -F'\t' -v raw=$raw -v title="ALL  [$from .. $to]" "$fmt"; fi
exit 0
