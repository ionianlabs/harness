#!/bin/bash
# Ionian Harness commit gate (PreToolUse on Bash).
# On `git commit`: refuse --no-verify, scan staged lines for secrets, run the unit
# suite from harness.toml, require a test change when source changed. Exit 2 denies,
# the exit code is the real runner's, nothing is piped into grep.

# This gate protects something, so it fails closed: if it cannot do its job, it denies.
payload="$(</dev/stdin)"   # a builtin read, not a cat process
# Early exit, derived from the matching below: every path that can deny needs the text `commit` in
# the command (commit_re and tree_re both contain it, and strip_heredocs only removes text), and
# the fallbacks for a missing jq or invalid JSON grep the payload for `git[^"]*commit`. The command
# is the payload's JSON-decoded string, and decoding can only produce a letter that is not in the
# payload through a \uXXXX escape. So a payload with neither `commit` nor `\u` in it can never
# reach a denial; anything else goes on to the full gate.
case "$payload" in *commit*|*'\u'*) ;; *) exit 0 ;; esac
if ! command -v jq >/dev/null 2>&1; then
  # cannot parse the payload; only deny if this looks like a commit at all
  grep -q 'git[^"]*commit' <<<"$payload" && { echo "Commit gate: jq is not installed, cannot verify this commit. Install jq (brew install jq)." >&2; exit 2; }
  exit 0
fi
if ! jq -e . >/dev/null 2>&1 <<<"$payload"; then
  grep -q 'git[^"]*commit' <<<"$payload" && { echo "Commit gate: the hook payload is not valid JSON, cannot verify this commit. Run the same git commit again as a plain command." >&2; exit 2; }
  exit 0
fi
tool="$(jq -r '.tool_name // ""' <<<"$payload")"
[ "$tool" = "Bash" ] || exit 0
cmd="$(jq -r '.tool_input.command // ""' <<<"$payload")"
# A heredoc body fed to a non-shell command is data: drop it before any commit check. Fail closed:
# a body stays when the line before the marker names a shell (also behind env, sudo, docker exec...),
# a variable or eval/source, when the terminator is missing, or when the marker may sit inside a quote.
scan=""
strip_heredocs() {
  local -a L=() pend=(); local l line rest m p seg t b skip i=0 n j out="" word dash h
  while IFS= read -r line || [ -n "$line" ]; do L+=("$line"); done <<<"$1"
  n=${#L[@]}
  while [ "$i" -lt "$n" ]; do
    line="${L[i]}"; out+="$line"$'\n'; i=$((i+1)); rest="$line"; p=""; pend=()
    while [[ "$rest" =~ (^|[^\<])\<\<(-?)[[:space:]]*[\'\"]?([[:alnum:]_.-]+) ]]; do
      m="${BASH_REMATCH[0]}"; dash="${BASH_REMATCH[2]}"; word="${BASH_REMATCH[3]}"
      p+="${rest%%"$m"*}${BASH_REMATCH[1]}"; rest="${rest#*"$m"}"
      seg="${p//&>/>}"; seg="${seg//>&/>}"; seg="${seg//<&/<}"; seg="${seg##*[;&|(\`]}"
      skip=1; [ -z "${seg//[[:space:]]/}" ] && skip=0
      [ "$(( $(tr -cd '"' <<<"$p" | wc -c) % 2 ))" = 1 ] && skip=0
      [ "$(( $(tr -cd "'" <<<"$p" | wc -c) % 2 ))" = 1 ] && skip=0
      set -f; for t in $seg; do b="${t##*/}"
        case "$b" in sh|bash|zsh|dash|ksh|ash|csh|tcsh|fish|eval|source|.|*'$'*|*'`'*) skip=0 ;; esac; done; set +f
      pend+=("$skip|$dash|$word")
    done
    # a shell anywhere else on the marker line (a pipe or chain after the marker) keeps every body on it checked
    set -f; for t in $line; do b="${t##*/}"
      case "$b" in sh|bash|zsh|dash|ksh|ash|csh|tcsh|fish|eval|source|.|*'$'*|*'`'*) for ((j=0; j<${#pend[@]}; j++)); do pend[j]="0|${pend[j]#*|}"; done ;; esac; done; set +f
    for h in ${pend[@]+"${pend[@]}"}; do
      skip="${h%%|*}"; h="${h#*|}"; dash="${h%%|*}"; word="${h#*|}"
      for ((j=i; j<n; j++)); do l="${L[j]}"; [ -n "$dash" ] && l="${l#"${l%%[!$'\t']*}"}"; [ "$l" = "$word" ] && break; done
      if [ "$j" -ge "$n" ]; then break; fi
      if [ "$skip" = 1 ]; then i=$((j+1)); else for ((; i<=j; i++)); do out+="${L[i]}"$'\n'; done; fi
    done
  done
  scan="$out"
}
rawcmd="$cmd"; strip_heredocs "$cmd"; cmd="$scan"
# `git` as a word anywhere (after a newline, quote, paren, path or prefix command), then global options, then `commit`
# or `commit-tree`; the value of -c or -C may be quoted or have escaped spaces: "my dir", 'my dir', my\ dir
commit_re='(^|[^[:alnum:]_.-])git([[:space:]]+(-[cC][[:space:]]+(\\.|"[^"]*"|'"'"'[^'"'"']*'"'"'|[^[:space:]\\"'"'"']|["'"'"'])+|-[^[:space:]]+))*[[:space:]]+commit(-tree)?([^[:alnum:]_-]|$)'
here="$(cd "$(dirname "$0")/.." && pwd)"
cwd="$(jq -r '.cwd // "."' <<<"$payload")"
[[ "$cmd" =~ $commit_re ]] || exit 0
[ -f "$here/lib/commit-dir.sh" ] || { echo "Commit gate: lib/commit-dir.sh missing at $here, refusing to commit unverified." >&2; exit 2; }
[ -f "$here/lib/config.sh" ] || { echo "Commit gate: lib/config.sh missing at $here, refusing to commit unverified." >&2; exit 2; }
. "$here/lib/commit-dir.sh"
nl=$'\n'
case "$cwd" in /*) ;; *) cwd="$PWD/$cwd" ;; esac
[ -d "$cwd" ] || cwd="$PWD"
cg_norm "$cwd"; startdir="$np"

# the repo root of a directory (cached); a directory outside any repo is its own root
topc=""
top_of() {
  case "$topc" in *"$nl$1="*) t="${topc#*"$nl$1="}"; t="${t%%"$nl"*}"; return 0 ;; esac
  t="$(git -C "$1" rev-parse --show-toplevel 2>/dev/null)" || t="$1"
  topc="$topc$nl$1=$t"
}
gatedc=""; plainc=""
is_gated() {  # dir: gtop = its repo root; true when that repo has a harness config
  top_of "$1"; gtop="$t"
  case "$gatedc" in *"$nl$t$nl"*) return 0 ;; esac
  case "$plainc" in *"$nl$t$nl"*) return 1 ;; esac
  if bash "$here/lib/config.sh" "$t" --exists ""; then gatedc="$gatedc$nl$t$nl"; return 0; fi
  plainc="$plainc$nl$t$nl"; return 1
}
cfg() { bash "$here/lib/config.sh" "$repo" "$1" "$2"; }
# work happens in the repo root: commands in harness.toml are written relative to it
enter_repo() {
  repo="$1"; cd "$repo" 2>/dev/null || true
  state="$(git rev-parse --git-dir 2>/dev/null || echo /tmp)"; case "$state" in /*) ;; *) state="$repo/$state" ;; esac
  state="$state/harness"; mkdir -p "$state"; log="$state/gate.log"
}
deny() {
  local nm=""; top_of "$startdir"; [ "$repo" != "$t" ] && nm=" (repo $repo)"
  echo "  -> commit DENIED: $1" >> "$log"; printf 'Commit gate: %s%s\n' "$1" "$nm" >&2; [ -n "$2" ] && printf '%s\n' "$2" | tail -n 25 >&2; exit 2
}

# steps 2 to 4 for the repo entered: secret scan, unit suite, source without test change; once per repo
run_checks() {
  local secrets unit out took budget start testdir src_glob staged src_changed tests_changed
  secrets="$(cfg security.secrets "gitleaks git --pre-commit --staged --redact --no-banner")"
  if command -v "${secrets%% *}" >/dev/null 2>&1; then
    out="$(eval "$secrets" 2>&1)" || deny "secret scan failed ($secrets). Remove the secret from the staged files (move it to an environment variable or a secrets store), unstage anything that must not be committed with git restore --staged <file>, stage the fixed files, then commit again." "$out"
  else
    echo "  note: secret scanner not installed (${secrets%% *}), skipped" >> "$log"
  fi
  unit="$(cfg test.unit)"
  if [ -n "$unit" ]; then
    start=$(date +%s)
    out="$(eval "$unit" 2>&1)" || deny "unit suite is red ($unit). Make it green, then commit." "$out"
    took=$(( $(date +%s) - start )); budget="$(cfg limits.unit_seconds 30)"
    [ "$took" -gt "$budget" ] && echo "  note: unit suite took ${took}s, budget ${budget}s" >> "$log"
  else
    echo "  note: no test.unit in harness.toml, tests skipped" >> "$log"
  fi
  if [ "$(cfg gate.require_tests true)" = "true" ] && [[ ! "$rawcmd" =~ \[no-tests\] ]]; then
    testdir="$(cfg test.dir tests)"
    src_glob="$(cfg gate.source_glob '\.(py|js|ts|tsx|go|rs|sh|rb|java|kt|swift)$')"
    staged="$(git diff --cached --name-only)"
    src_changed="$(grep -E "$src_glob" <<<"$staged" | grep -v "^$testdir/" || true)"
    tests_changed="$(grep "^$testdir/" <<<"$staged" || true)"
    if [ -n "$src_changed" ] && [ -z "$tests_changed" ]; then
      deny "source files changed but nothing under $testdir/ did. Add or update a test, or put [no-tests] in the commit message with a reason." "$src_changed"
    fi
  fi
}

# one commit of the command: where can it run, and which of those repos are gated
handle() {
  local d gl="" e r IFS=$' \t\n'
  cg_begin "$startdir"
  if [ -n "$enc" ]; then cg_scan "${pre:0:encpos}"; cg_scan "${pre:encpos+1}"; else cg_scan "$pre"; fi
  cg_scan "$gopts" opts
  cg_finish "${enc:+1}"
  IFS=$'\n'; set -f
  for d in $cg_cands; do
    if is_gated "$d"; then case "$gl" in *"$nl$gtop|"*) ;; *) gl="$gl$nl$gtop|$d" ;; esac; fi
  done
  IFS=$' \t\n'; set +f
  [ -n "$gl" ] || return 0
  if [ "$cg_unres" = 1 ]; then   # the directory cannot be computed and a gated repo is among the candidates
    e="${gl#"$nl"}"; e="${e%%"$nl"*}"; enter_repo "${e%%|*}"
    echo "$(date +%H:%M:%S) agent=$(jq -r '.agent_type // "main"' <<<"$payload") tool=Bash git commit in $repo" >> "$log"
    deny "cannot tell which directory this commit runs in (step: $cg_why). Run the commit as git -C <absolute path> commit ... or cd to the absolute path first."
  fi
  IFS=$'\n'; set -f
  for e in $gl; do
    IFS=$' \t\n'; set +f
    r="${e%%|*}"; enter_repo "$r"
    echo "$(date +%H:%M:%S) agent=$(jq -r '.agent_type // "main"' <<<"$payload") tool=Bash git commit in $repo" >> "$log"
    [ "$tree" = 1 ] && deny "git commit-tree creates commits without running the gate. Stage the files with git add, then run a plain git commit -m \"message\"."
    # 1. no bypass
    [[ "$args" =~ --no-verify|[[:space:]]-n([[:space:]]|$) ]] && deny "--no-verify is not allowed. Fix the cause, then commit."
    case "$checked" in *"$nl$repo$nl"*) ;; *) run_checks; checked="$checked$nl$repo$nl" ;; esac
    echo "  -> commit allowed" >> "$log"
    IFS=$'\n'; set -f
  done
  IFS=$' \t\n'; set +f
}

checked=""; consumed=""; prev=-1; nmatch=0
while [[ "$cmd" =~ $commit_re ]]; do
  bound="${BASH_REMATCH[1]}"; m="${BASH_REMATCH[0]}"
  gopts="${m:${#bound}}"; gopts="${gopts:3}"; gopts="${gopts%commit*}"   # BASH_REMATCH[2] keeps only the last option
  tree=0; tl="${m:${#bound}+3}"; tl="${tl:${#gopts}}"; case "$tl" in commit-tree*) tree=1 ;; esac
  pre="$consumed${cmd%%"$m"*}$bound"
  rest="${cmd#*"$m"}"; consumed="$consumed${cmd%%"$m"*}$m"; cmd="$rest"
  case "${m: -1}" in [[:alnum:]_-]) ;; *) rest="${m: -1}$rest" ;; esac
  # the arguments of this commit: text after the match, up to the next ; & | newline ) or the quote that encloses it
  enc=""; encpos=0; for ((i=0; i<${#pre}; i++)); do c="${pre:i:1}"
    if [ -z "$enc" ]; then case "$c" in \"|\') enc="$c"; encpos=$i ;; esac; elif [ "$c" = "$enc" ]; then enc=""; fi; done
  args=""; inq=""; for ((i=0; i<${#rest}; i++)); do c="${rest:i:1}"
    if [ -n "$inq" ]; then [ "$c" = "$inq" ] && inq=""
    else case "$c" in ';'|'&'|'|'|')'|$'\n') break ;; esac; [ -n "$enc" ] && [ "$c" = "$enc" ] && break
      case "$c" in \"|\') inq="$c" ;; esac; fi
    args="$args$c"; done
  # a later match inside a quote opened after the previous commit is text of that commit (a message): not a commit
  if [ "$nmatch" -eq 0 ] || [ -z "$enc" ] || [ "$encpos" -lt "$prev" ]; then handle; fi
  nmatch=$((nmatch+1)); prev=${#pre}
done
exit 0
