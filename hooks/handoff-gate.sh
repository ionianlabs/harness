#!/bin/bash
# Ionian Harness hand-off gate.
# Denies the main thread (empty agent_id) a repo write through Edit, Write, MultiEdit, NotebookEdit
# and the common Bash write forms; dispatched workers are never denied, only logged.
# This gate enforces process and saves tokens, so it fails open: any error, missing tool or odd
# payload exits 0. Spec: docs/designs/coordinator-hands-off.md (F2, F3).
# Few process starts on purpose: one jq, one git, config only where a value is needed.

IFS= read -r -d '' payload
now() { date +%H:%M:%S; }

# lines for fail-open cases that precede any config check go to the git dir of the hook's own
# working directory, else /tmp
fallback_log() {  # agent tool note
  local g d; g="$(git rev-parse --absolute-git-dir 2>/dev/null)"; d="${g:-/tmp}/harness"
  [ -d "$d" ] || mkdir -p "$d" 2>/dev/null
  printf '%s agent=%s tool=%s path=- allowed note=%s\n' "$(now)" "$1" "$2" "$3" >> "$d/gate.log" 2>/dev/null
}

command -v jq >/dev/null 2>&1 || { fallback_log unknown unknown no-jq; exit 0; }
parsed="$(jq -r '@sh "tool=\(.tool_name // "") agent_id=\(.agent_id // "") agent_type=\(.agent_type // "") cwdok=\(.cwd | type == "string") cwd=\(.cwd | if type == "string" then . else "" end) fp=\(.tool_input.file_path // "") np=\(.tool_input.notebook_path // "") cmd=\(.tool_input.command // "")"' <<<"$payload" 2>/dev/null)" \
  || { fallback_log unknown unknown unparseable; exit 0; }
tool=""; agent_id=""; agent_type=""; cwdok=false; cwd=""; fp=""; np=""; cmd=""
eval "$parsed"
if [ -z "$agent_id" ]; then label=main; else label="${agent_type:-unknown}"; fi

case "$tool" in Edit|Write|MultiEdit|NotebookEdit|Bash) ;; *) exit 0 ;; esac

if [ "$tool" = Bash ]; then
  # a command with none of these words cannot be a write form this gate knows
  [[ $cmd == *">"* || $cmd == *python* || $cmd == *node* || $cmd == *sed* || $cmd == *perl* || $cmd == *tee* || $cmd == *cp* || $cmd == *mv* || $cmd == *rm* ]] || exit 0
fi

if [ "$cwdok" != true ] || [ -z "$cwd" ]; then fallback_log "$label" "$tool" no-cwd; exit 0; fi

if gitout="$(git -C "$cwd" rev-parse --show-toplevel --absolute-git-dir 2>/dev/null)"; then
  [[ $gitout == *$'\n'* ]] || exit 0
  top="${gitout%%$'\n'*}"; gdir="${gitout#*$'\n'}"
else
  # --show-toplevel fails with cwd inside a git dir (the spec-review skill saves files there):
  # derive the work tree from the git dir. A bare repo or a separate git dir has none: fail open.
  gdir="$(git -C "$cwd" rev-parse --absolute-git-dir 2>/dev/null)" || exit 0
  case "$gdir" in
    */.git) top="${gdir%/.git}" ;;
    */.git/worktrees/*)
      [[ ${gdir##*/.git/worktrees/} != */* ]] || exit 0
      IFS= read -r top < "$gdir/gitdir" 2>/dev/null || exit 0   # the file names <work tree>/.git
      [[ $top == */.git ]] || exit 0
      top="${top%/.git}" ;;
    *) exit 0 ;;
  esac
fi
[ -n "$top" ] && [ -n "$gdir" ] || exit 0

case "$0" in */*) here="${0%/*}/.." ;; *) here=.. ;; esac   # the plugin root, without a process start
nl=$'\n'
cfgout="$(bash "$here/lib/config.sh" "$top" --get handoff.enabled=true handoff.allow=STATE.md)" || exit 0   # status 1: no config
cfg_enabled="${cfgout%%"$nl"*}"; cfg_allow="${cfgout#*"$nl"}"
[ "$cfg_enabled" = "false" ] && exit 0

logf="$gdir/harness/gate.log"
logline() {  # path decision [note]: a newline or carriage return in a field would forge a log line
  local cr=$'\r' l="$label" t="$tool" p="$1"
  l="${l//$nl/ }"; l="${l//$cr/ }"; t="${t//$nl/ }"; t="${t//$cr/ }"; p="${p//$nl/ }"; p="${p//$cr/ }"
  [ -d "$gdir/harness" ] || mkdir -p "$gdir/harness" 2>/dev/null
  printf '%s agent=%s tool=%s path=%s %s%s\n' "$(now)" "$l" "$t" "$p" "$2" "${3:+ note=$3}" >> "$logf" 2>/dev/null
}

# norm <path> <base>: sets LEX (lexical absolute) and PHYS (longest existing parent resolved with pwd -P)
norm() {
  local p="$1" b="$2" part out="" d rest="" pp
  case "$p" in "~"|"~/"*) p="$HOME${p#"~"}" ;; esac
  case "$p" in /*) ;; *) p="$b/$p" ;; esac
  set -f
  local IFS=/
  for part in $p; do
    case "$part" in ""|.) ;; ..) out="${out%/*}" ;; *) out="$out/$part" ;; esac
  done
  set +f
  LEX="${out:-/}"
  d="$LEX"
  while [ ! -d "$d" ] && [ "$d" != / ]; do rest="/${d##*/}$rest"; d="${d%/*}"; [ -n "$d" ] || d=/; done
  pp="$(cd -P "$d" 2>/dev/null && pwd -P)" || pp="$d"
  [ "$pp" = / ] && pp=""
  PHYS="$pp$rest"; [ -n "$PHYS" ] || PHYS=/
}

ihome="${IONIAN_HOME:-$HOME/Ionian}"
case "$ihome" in "~"|"~/"*) ihome="$HOME${ihome#"~"}" ;; esac
case "$ihome" in /*) ;; *) ihome="$PWD/$ihome" ;; esac   # a relative IONIAN_HOME is taken against the hook's working directory, as lib/config.sh does
home_cfg="$ihome/harness/${top##*/}.toml"
home_cfg_phys=""
allow_loaded=""; allow_globs=()

# judge <kind> <path> <base>: sets DEC (allowed or DENIED) and SHOWN (the path as logged and told)
judge() {
  local kind="$1" lx ph rel="" intree=0 prot=0 g
  norm "$2" "$3"; lx="$LEX"; ph="$PHYS"
  if [[ $ph == "$top" ]]; then intree=1; rel=.; elif [[ $ph == "$top"/* ]]; then intree=1; rel="${ph#"$top"/}"; fi
  if [ $intree = 1 ]; then SHOWN="$rel"; else SHOWN="$lx"; fi
  DEC=allowed
  [ -n "$agent_id" ] && return          # workers are logged, never denied
  # protected: the repo config or the home config, also through a symlink (-ef) or a different letter case
  shopt -s nocasematch; [[ $rel == harness.toml ]] && prot=1; shopt -u nocasematch
  [ $prot = 0 ] && [ -e "$ph" ] && [ "$ph" -ef "$top/harness.toml" ] && prot=1
  if [ $prot = 0 ]; then
    if [ -z "$home_cfg_phys" ]; then norm "$home_cfg" /; home_cfg_phys="$PHYS"; fi
    shopt -s nocasematch; [[ $ph == "$home_cfg_phys" ]] && prot=1; shopt -u nocasematch
    [ $prot = 0 ] && [ -e "$ph" ] && [ -e "$home_cfg" ] && [ "$ph" -ef "$home_cfg" ] && prot=1
  fi
  if [ $prot = 1 ]; then DEC=DENIED; return; fi
  [ "$kind" = remove ] && return        # documented gap: rm of an ordinary file passes
  [ $intree = 0 ] && return
  [[ $rel == .git || $rel == .git/* ]] && return
  if [ -z "$allow_loaded" ]; then
    allow_loaded=1
    IFS=, read -ra allow_globs <<<"$cfg_allow"
  fi
  for g in "${allow_globs[@]}"; do
    g="${g#"${g%%[![:space:]]*}"}"; g="${g%"${g##*[![:space:]]}"}"
    [ -n "$g" ] || continue
    [[ $rel == $g ]] && return
  done
  DEC=DENIED
}

deny() {  # shown path
  local sp=${1//$'\n'/ }; sp=${sp//$'\r'/ }
  if [[ $1 == docs/designs/* ]]; then
    echo "Hand-off gate: the main thread does not write files in the repo ($sp). Dispatch the \"ionian-harness:drafter\" agent with a brief for this spec, then run the spec-review skill on the result." >&2
  else
    echo "Hand-off gate: the main thread does not write files in the repo ($sp). Dispatch the \"ionian-harness:coder\" agent with a brief holding the goal, the files, the acceptance checks and the test command. When it returns, dispatch \"ionian-harness:reviewer\" on the resulting commit, then compare both reports with the user's requirements before you report." >&2
  fi
  exit 2
}

if [ "$tool" != Bash ]; then
  if [ "$tool" = NotebookEdit ]; then target="$np"; else target="$fp"; fi
  if [ -z "$target" ]; then logline - allowed no-path; exit 0; fi
  judge write "$target" "$cwd"
  logline "$SHOWN" "$DEC"
  [ "$DEC" = DENIED ] && deny "$SHOWN"
  exit 0
fi

# Bash: the targets come from the parser library
if [ ! -f "$here/lib/write-targets.sh" ] || ! . "$here/lib/write-targets.sh" 2>/dev/null || ! declare -F write_targets >/dev/null 2>&1; then
  logline - allowed; exit 0
fi
targets="$(write_targets "$cwd" "$cmd" 2>/dev/null)"
first=""
while IFS=$'\t' read -r tkind tpath; do
  [ -n "$tpath" ] || continue
  judge "$tkind" "$tpath" "$cwd"
  [ -n "$first" ] || first="$SHOWN"
  if [ "$DEC" = DENIED ]; then logline "$SHOWN" DENIED; deny "$SHOWN"; fi
done <<<"$targets"
logline "${first:--}" allowed
exit 0
