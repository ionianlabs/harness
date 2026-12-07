#!/bin/bash
# Unit tests for the hooks: fake payloads in, exit codes out. Under 30 seconds.
# Independent groups run in parallel subshells; output is replayed in group order, so the
# log, the final count and the exit code are deterministic.
cd "$(dirname "$0")/.." || exit 1
export HARNESS_STATE_TMP=1
ROOT="$PWD"
TROOT="$(mktemp -d)"; export TMPDIR="$TROOT"   # every fixture lives under one root, removed at the end
SBX="$(mktemp -d)"; git -C "$SBX" init -q       # cwd for payloads without a cwd: hooks log here, never into this repo
fail=0; n=0
check() {  # name, expected exit, hook, payload
  n=$((n+1)); local got
  echo "$4" | (cd "$SBX" && bash "$3") >/dev/null 2>&1; got=$?
  if [ "$got" = "$2" ]; then echo "ok   $1"; else echo "FAIL $1 (expected $2, got $got)"; fail=1; fi
}
tmp="$(mktemp -d)"; git -C "$tmp" init -q; printf 'line %d\n' $(seq 1 400) > "$tmp/big.txt"; echo hi > "$tmp/small.txt"
R="$ROOT/hooks/read-gate.sh"; C="$ROOT/hooks/commit-gate.sh"; unset IONIAN_HOME
fresh="$(mktemp -d)"
repo_with() {  # extra harness.toml text, then files to stage; prints the repo dir
  local d; d="$(mktemp -d "$fresh/r.XXXXXX")"; git -C "$d" init -q
  printf '[test]\nunit = "true"\ndir = "tests"\n[security]\nsecrets = "true"\n%b' "$1" > "$d/harness.toml"; shift
  for f in "$@"; do mkdir -p "$d/$(dirname "$f")"; echo x > "$d/$f"; git -C "$d" add "$f"; done
  echo "$d"
}
commit() { echo "{\"tool_name\":\"Bash\",\"cwd\":\"$1\",\"tool_input\":{\"command\":\"git commit -m '$2'\"}}"; }
bash_cmd() { jq -nc --arg c "$1" --arg d "${2:-$tmp}" '{tool_name:"Bash",cwd:$d,tool_input:{command:$c}}'; }
ok() {  # name, condition result (0 = pass)
  n=$((n+1)); if [ "$2" = 0 ]; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi
}
mcheck() {  # name, message, wanted substring, unwanted substring
  n=$((n+1)); if [[ "$2" == *"$3"* && "$2" != *"$4"* ]]; then echo "ok   $1"; else echo "FAIL $1: $2"; fail=1; fi
}
g_read1() {
check "read: small file passes"            0 $R "{\"tool_name\":\"Read\",\"session_id\":\"t1\",\"cwd\":\"$tmp\",\"tool_input\":{\"file_path\":\"$tmp/small.txt\"}}"
check "read: big file denied"              2 $R "{\"tool_name\":\"Read\",\"session_id\":\"t1\",\"cwd\":\"$tmp\",\"tool_input\":{\"file_path\":\"$tmp/big.txt\"}}"
check "read: offset/limit passes"          0 $R "{\"tool_name\":\"Read\",\"session_id\":\"t1\",\"tool_input\":{\"file_path\":\"$tmp/big.txt\",\"offset\":10,\"limit\":3}}"
check "read: reader agent exempt"          0 $R "{\"tool_name\":\"Read\",\"agent_type\":\"reader\",\"session_id\":\"t1\",\"tool_input\":{\"file_path\":\"$tmp/big.txt\"}}"
for a in spec-paraphrase spec-critic spec-readiness; do
  check "read: $a agent exempt"          0 $R "{\"tool_name\":\"Read\",\"agent_type\":\"$a\",\"session_id\":\"t4\",\"tool_input\":{\"file_path\":\"$tmp/big.txt\"}}"
  [ -f "agents/$a.md" ] && echo "ok   read: $a has an agent file" || { echo "FAIL read: $a has no agent file"; fail=1; }
done
# plugin agents arrive namespaced (verified 2026-11-03 with claude --plugin-dir)
for a in reader spec-paraphrase spec-critic spec-readiness; do
  check "read: ionian-harness:$a exempt" 0 $R "{\"tool_name\":\"Read\",\"agent_type\":\"ionian-harness:$a\",\"session_id\":\"t6-$a\",\"tool_input\":{\"file_path\":\"$tmp/big.txt\"}}"
done
check "read: other plugin's reader denied" 2 $R "{\"tool_name\":\"Read\",\"agent_type\":\"other-plugin:reader\",\"session_id\":\"t7\",\"tool_input\":{\"file_path\":\"$tmp/big.txt\"}}"
check "read: other agent still denied"     2 $R "{\"tool_name\":\"Read\",\"agent_type\":\"coder\",\"session_id\":\"t5\",\"tool_input\":{\"file_path\":\"$tmp/big.txt\"}}"
check "bash: cat big denied"               2 $R "{\"tool_name\":\"Bash\",\"session_id\":\"t2\",\"tool_input\":{\"command\":\"cat $tmp/big.txt\"}}"
check "bash: cat | head passes"            0 $R "{\"tool_name\":\"Bash\",\"session_id\":\"t2\",\"tool_input\":{\"command\":\"cat $tmp/big.txt | head -3\"}}"
check "bash: head -n passes"               0 $R "{\"tool_name\":\"Bash\",\"session_id\":\"t2\",\"tool_input\":{\"command\":\"head -n 5 $tmp/big.txt\"}}"
check "bash: head without -n counts 10 lines" 0 $R "{\"tool_name\":\"Bash\",\"session_id\":\"t2\",\"tool_input\":{\"command\":\"head $tmp/big.txt\"}}"
bcmd() { jq -nc --arg c "$1" --arg d "$tmp" --argjson n "$n" '{tool_name:"Bash",session_id:("tb"+($ARGS.named.n|tostring)+"-'"$$"'"),cwd:$d,tool_input:{command:$c}}'; }
check "bash: cat big 2>/dev/null denied"   2 $R "$(bcmd "cat $tmp/big.txt 2>/dev/null")"
check "bash: cat big > file passes"        0 $R "$(bcmd "cat $tmp/big.txt > $tmp/out.txt")"
cp "$tmp/big.txt" "$tmp/big file.txt"; cp "$tmp/small.txt" "$tmp/small file.txt"
check "bash: cat quoted big path denied"   2 $R "$(bcmd "cat \"$tmp/big file.txt\"")"
check "bash: cat quoted small path passes" 0 $R "$(bcmd "cat '$tmp/small file.txt'")"
mkdir "$tmp/sub"; cp "$tmp/big.txt" "$tmp/sub/deep.txt"
check "bash: cd sub && cat big denied"     2 $R "$(bcmd "cd sub && cat deep.txt")"
check "bash: true; cat big denied"         2 $R "$(bcmd "true; cat $tmp/big.txt")"
check "bash: cd dir && cat small passes"   0 $R "$(bcmd "cd $tmp && cat small.txt")"
check "bash: chain with a pipe passes"     0 $R "$(bcmd "cd $tmp && cat big.txt | head -3")"
check "bash: echo with ; in quotes passes" 0 $R "$(bcmd "echo \"x; cat $tmp/big.txt\"")"
check "bash: head -n 5000 big denied"      2 $R "$(bcmd "head -n 5000 $tmp/big.txt")"
check "bash: tail -n 400 big denied"       2 $R "$(bcmd "tail -n 400 $tmp/big.txt")"
check "bash: head -n 350 big passes"       0 $R "$(bcmd "head -n 350 $tmp/big.txt")"
check "bash: head -3 big passes"           0 $R "$(bcmd "head -3 $tmp/big.txt")"
check "bash: tail -n5 big passes"          0 $R "$(bcmd "tail -n5 $tmp/big.txt")"
check "bash: head -n 5000 small passes"    0 $R "$(bcmd "head -n 5000 $tmp/small.txt")"
check "bash: pipe elsewhere, cat big denied" 2 $R "$(bcmd "cat $tmp/big.txt; ls | wc -l")"
}
g_read2() {
# images and PDFs are rendered by Read, not loaded as lines; newline bytes in them are no line count
printf '\x89PNG\r\n\x1a\n%.0s' $(seq 1 400) > "$tmp/shot.png"; cp "$tmp/big.txt" "$tmp/doc.pdf"
check "read: big png passes"               0 $R "{\"tool_name\":\"Read\",\"session_id\":\"t8\",\"tool_input\":{\"file_path\":\"$tmp/shot.png\"}}"
check "read: big pdf passes"               0 $R "{\"tool_name\":\"Read\",\"session_id\":\"t8\",\"tool_input\":{\"file_path\":\"$tmp/doc.pdf\"}}"
# a subagent cannot dispatch the reader, so its denial must name a step it can take
msg_has() {  # name, agent_type, expected substring, unwanted substring
  n=$((n+1)); local m
  m="$(echo "{\"tool_name\":\"Read\",\"agent_type\":\"$2\",\"session_id\":\"t9-$2\",\"tool_input\":{\"file_path\":\"$tmp/big.txt\"}}" | (cd "$SBX" && bash $R) 2>&1 >/dev/null)"
  if [[ "$m" == *"$3"* && "$m" != *"$4"* ]]; then echo "ok   $1"; else echo "FAIL $1: $m"; fail=1; fi
}
# F1.11-F1.13: every denial names the ask.sh command; fallback text without claude or with ask = false
NOCLAUDE="$(tr : '\n' <<<"$PATH" | grep -vxF "$(dirname "$(command -v claude)")" | paste -sd: -)"
askrepo="$(mktemp -d)"; git -C "$askrepo" init -q; printf '[read]\nask = "false"\n' > "$askrepo/harness.toml"
dmsg() {  # session, agent_id, agent_type, cwd, PATH ; prints the denial stderr, run in a throwaway repo
  jq -nc --arg s "$1" --arg i "$2" --arg t "$3" --arg c "$4" --arg f "$tmp/big.txt" \
    '{tool_name:"Read",session_id:$s,agent_id:$i,agent_type:$t,cwd:$c,tool_input:{file_path:$f}}' \
    | (cd "$tmp" && PATH="$5" bash "$R" 2>&1 >/dev/null)
}
mcheck() {  # name, message, wanted substring, unwanted substring
  n=$((n+1)); if [[ "$2" == *"$3"* && "$2" != *"$4"* ]]; then echo "ok   $1"; else echo "FAIL $1: $2"; fail=1; fi
}
ASK="bash $ROOT/lib/ask.sh \""
m="$(dmsg f11a "" "" "$tmp" "$PATH")"
mcheck "read: main denial names the ask command and file" "$m" "$ASK" "@@none@@"
mcheck "read: main denial names the denied file"          "$m" "$tmp/big.txt" "reader"
mcheck "read: main denial says offset and limit on ranges" "$m" "offset and limit" "reader"
m="$(dmsg f11b "agent-1" "general-purpose" "$tmp" "$PATH")"
mcheck "read: subagent denial names the ask command"       "$m" "$ASK" "reader"
mcheck "read: subagent denial names the denied file"       "$m" "$tmp/big.txt" "reader"
m="$(dmsg f12a "" "" "$tmp" "$NOCLAUDE")"
mcheck "read: no claude on PATH, main gets fallback"       "$m" "Grep (or grep -n)" "ask.sh"
m="$(dmsg f12b "agent-1" "general-purpose" "$tmp" "$NOCLAUDE")"
mcheck "read: no claude on PATH, subagent gets fallback"   "$m" "Grep (or grep -n)" "ask.sh"
m="$(dmsg f12c "" "" "$askrepo" "$PATH")"
mcheck "read: ask = false, main gets fallback"             "$m" "Grep (or grep -n)" "ask.sh"
m="$(dmsg f12d "agent-1" "general-purpose" "$askrepo" "$PATH")"
mcheck "read: ask = false, subagent gets fallback"         "$m" "Grep (or grep -n)" "ask.sh"
n=$((n+1)); if grep -q "agent=main tool=Read session=f11a " "$tmp/.git/harness/gate.log"; then echo "ok   read: log line carries session"; else echo "FAIL read: log line carries session"; fail=1; fi
# read: documented gap: outside a git repo the denial counter lives in /tmp/harness (shared by every non-git cwd); kept because a per-user path would need a decision on cleanup
ng="$(mktemp -d)"; gapsess="gapsess-$$-$RANDOM"   # a session id of its own: two suites at once never meet in /tmp/harness
(cd "$ng" && echo "{\"tool_name\":\"Read\",\"session_id\":\"$gapsess\",\"tool_input\":{\"file_path\":\"$tmp/big.txt\"}}" | bash "$R" >/dev/null 2>&1)
if [ -f "/tmp/harness/denials-$gapsess" ]; then echo "ok   read: documented gap: state outside git lives in /tmp/harness"; else echo "FAIL read: documented gap: state outside git lives in /tmp/harness"; fail=1; fi
n=$((n+1)); rm -rf "$ng"
rm -f "/tmp/harness/denials-$gapsess" "/tmp/harness/reads-$gapsess"   # only this test's own files; the directory and gate.log are shared, so they stay
for i in 1 2 3; do echo "{\"tool_name\":\"Read\",\"session_id\":\"t3\",\"tool_input\":{\"file_path\":\"$tmp/big.txt\"}}" | (cd "$SBX" && bash $R) >/dev/null 2>&1; done
check "read: loop guard, 4th passes"       0 $R "{\"tool_name\":\"Read\",\"session_id\":\"t3\",\"tool_input\":{\"file_path\":\"$tmp/big.txt\"}}"
}
g_failopen() {
# the read gate saves tokens, so its own errors must never deny a call
  local pr cmd d rc
  pr="$(mktemp -d)"; mkdir -p "$pr/hooks" "$pr/lib"; cp "$ROOT"/lib/*.sh "$pr/lib/"; cp "$R" "$pr/hooks/read-gate.sh"
  cmd="$(jq -r '.hooks.PreToolUse[] | select(.matcher=="Read|Bash") | .hooks[0].command' "$ROOT/hooks/hooks.json")"
  d="$(mktemp -d)"; git -C "$d" init -q; printf 'line %d\n' $(seq 1 400) > "$d/big.txt"
  runwrap() { jq -nc --arg c "$d" --arg f "$d/big.txt" '{tool_name:"Read",session_id:"fo1",cwd:$c,tool_input:{file_path:$f}}' | (cd "$d" && CLAUDE_PLUGIN_ROOT="$pr" bash -c "$cmd" >/dev/null 2>&1); }
  runwrap; rc=$?; n=$((n+1)); if [ "$rc" = 2 ]; then echo "ok   failopen: intact gate through hooks.json still denies"; else echo "FAIL failopen: intact gate through hooks.json (got $rc)"; fail=1; fi
  echo 'if [ then' >> "$pr/hooks/read-gate.sh"
  runwrap; rc=$?; n=$((n+1)); if [ "$rc" = 0 ]; then echo "ok   failopen: gate with a syntax error is skipped"; else echo "FAIL failopen: gate with a syntax error (got $rc)"; fail=1; fi
  n=$((n+1)); if [ "$(jq -r '.hooks.PreToolUse[] | select(.matcher=="Bash") | .hooks[0].command' "$ROOT/hooks/hooks.json")" = 'bash "${CLAUDE_PLUGIN_ROOT}/hooks/commit-gate.sh"' ]; then echo "ok   failopen: commit gate entry unchanged"; else echo "FAIL failopen: commit gate entry changed"; fail=1; fi
  # a payload that reaches deny with an empty path (limit -1 makes the empty file count as large) is allowed and logged
  jq -nc --arg c "$d" '{tool_name:"Bash",session_id:"fo2",cwd:$c,tool_input:{command:"cat \"\""}}' | (cd "$d" && HARNESS_READ_LIMIT=-1 bash "$R" >/dev/null 2>&1); rc=$?
  n=$((n+1)); if [ "$rc" = 0 ] && grep -q 'gate error, allowed' "$d/.git/harness/gate.log"; then echo "ok   failopen: empty path reaching deny is allowed and logged"; else echo "FAIL failopen: empty path reaching deny (got $rc)"; fail=1; fi
  rm -rf "$pr" "$d"
}
g_budget() {
# read-gate-v2 F2 part a: per-agent line budget for Read ranges; own throwaway repos, state never lands here
  local br br2 br3 st f rc err
  br="$(mktemp -d)"; git -C "$br" init -q; br2="$(mktemp -d)"; git -C "$br2" init -q; br3="$(mktemp -d)"; git -C "$br3" init -q
  for d in "$br" "$br2" "$br3"; do printf 'line %d\n' $(seq 1 400) > "$d/big.txt"; done
  printf '[read]\nfile_budget = "100"\n' > "$br2/harness.toml"; printf '[read]\nask = "false"\n' > "$br3/harness.toml"
  printf 'line %d\n' $(seq 1 200) > "$br/mid.txt"; printf '\x89PNG\r\n\x1a\n%.0s' $(seq 1 400) > "$br/shot.png"
  st="$br/.git/harness"; f="$br/big.txt"
  rd() {  # repo session agent_id agent_type offset limit file ; sets rc and err
    err="$(jq -nc --arg s "$2" --arg i "$3" --arg t "$4" --arg o "$5" --arg l "$6" --arg f "$7" --arg c "$1" \
      '{tool_name:"Read",session_id:$s,agent_id:$i,agent_type:$t,cwd:$c,
        tool_input:({file_path:$f}+(if $o!="" then {offset:($o|tonumber)} else {} end)+(if $l!="" then {limit:($l|tonumber)} else {} end))}' \
      | (cd "$1" && bash "$R" 2>&1 >/dev/null)

)"; rc=$?
  }
  rdc() {  # name, expected exit, then rd arguments
    local nm="$1" want="$2"; shift 2; rd "$@"; n=$((n+1))
    if [ "$rc" = "$want" ]; then echo "ok   $nm"; else echo "FAIL $nm (expected $want, got $rc)"; fail=1; fi
  }
  has() { grep -qxF "$2" "$st/$1" 2>/dev/null; }
  rdc "F2.1 read 1-300 passes"                     0 "$br" s1 "" "" 1 300 "$f"
  rdc "F2.2 read 200-299 passes, all seen"         0 "$br" s1 "" "" 200 100 "$f"
  rdc "F2.2 union stays 300: 301-350 still fits"   0 "$br" s1 "" "" 301 50 "$f"
  rdc "F2.3 read: 1-300 then 301-360 denied"       0 "$br" s3 "" "" 1 300 "$f"
  rdc "F2.3 read: 301-360 would make 360"          2 "$br" s3 "" "" 301 60 "$f"
  mcheck "F2.3 read: denial says seen 1-300"       "$err" "seen 1-300" "loop"
  mcheck "F2.3 read: denial says budget 350"       "$err" "budget 350" "loop"
  mcheck "F2.3 read: denial names lib/ask.sh"      "$err" "lib/ask.sh" "loop"
  ok "F2.3 read: denied read records nothing" "$([ "$(wc -l < "$st/reads-s3" | tr -d ' ')" = 1 ]; echo $?)"
  rdc "F2.3 ranges: 1-3"                           0 "$br" s3b "" "" 1 3 "$f"
  rdc "F2.3 ranges: 9-9"                           0 "$br" s3b "" "" 9 1 "$f"
  rdc "F2.3 ranges: 20-400 denied"                 2 "$br" s3b "" "" 20 381 "$f"
  mcheck "F2.3 ranges joined with commas"          "$err" "seen 1-3,9-9" "loop"
  rdc "F2.3 fallback: 1-300"                       0 "$br3" s3c "" "" 1 300 "$br3/big.txt"
  rdc "F2.3 fallback: 301-360 denied"              2 "$br3" s3c "" "" 301 60 "$br3/big.txt"
  mcheck "F2.3 fallback keeps seen and budget"     "$err" "seen 1-300" "ask.sh"
  mcheck "F2.3 fallback has budget and Grep text"  "$err" "budget 350" "ask.sh"
  mcheck "F2.3 fallback names the Grep text"       "$err" "Grep (or grep -n)" "ask.sh"
  rdc "F2.4 offset 391 alone passes"               0 "$br" s4 "" "" 391 "" "$f"
  ok "F2.4 offset 391 records 391 400" "$(has reads-s4 "main $f 391 400"; echo $?)"
  rdc "F2.4 limit 5 alone passes"                  0 "$br" s4 "" "" "" 5 "$f"
  ok "F2.4 limit 5 records 1 5" "$(has reads-s4 "main $f 1 5"; echo $?)"
  rdc "F2.4 offset 10 limit 3 passes"              0 "$br" s4 "" "" 10 3 "$f"
  ok "F2.4 offset 10 limit 3 records 10 12" "$(has reads-s4 "main $f 10 12"; echo $?)"
  rdc "F2.5 read: offset 1 limit 400 is whole"     2 "$br" s5 "" "" 1 400 "$f"
  rdc "F2.5 read: limit past the end is whole"     2 "$br" s5 "" "" 1 1000 "$f"
  rdc "F2.5 read: offset 1 alone is whole"         2 "$br" s5 "" "" 1 "" "$f"
  ok "F2.5 read: whole-file denials record nothing" "$([ ! -e "$st/reads-s5" ]; echo $?)"
  rdc "F2.7 budget denial 1 of 3"                  0 "$br" s7 "" "" 1 300 "$f"
  rdc "F2.7 denied 1"                              2 "$br" s7 "" "" 301 60 "$f"
  rdc "F2.7 denied 2"                              2 "$br" s7 "" "" 301 60 "$f"
  rdc "F2.7 whole-file denial shares the counter"  2 "$br" s7 "" "" "" "" "$f"
  rdc "F2.7 4th read passes"                       0 "$br" s7 "" "" 301 60 "$f"
  ok "F2.7 loop guard pass is recorded" "$(has reads-s7 "main $f 301 360"; echo $?)"
  ok "F2.7 log notes the loop guard" "$(grep -q 'loop guard' "$st/gate.log"; echo $?)"
  rdc "F2.8 reader whole read passes"              0 "$br" s8 "" reader "" "" "$f"
  rdc "F2.8 spec-critic range passes"              0 "$br" s8 "" ionian-harness:spec-critic 1 400 "$f"
  ok "F2.8 exempt agents record nothing" "$([ ! -e "$st/reads-s8" ]; echo $?)"
  mkdir -p "$st"; : > "$st/reads-s9"; chmod 000 "$st/reads-s9"
  rdc "F2.9 unreadable state fails open"           0 "$br" s9 "" "" 1 300 "$f"
  ok "F2.9 log says state error" "$(grep -q 'state error' "$st/gate.log"; echo $?)"
  rdc "F2.9 whole-file denial unaffected"          2 "$br" s9 "" "" "" "" "$f"
  chmod 600 "$st/reads-s9"
  rdc "F2.10 file_budget 100 denies 1-150"         2 "$br2" s10 "" "" 1 150 "$br2/big.txt"
  rdc "F2.10 file_budget 100 allows 1-100"         0 "$br2" s10b "" "" 1 100 "$br2/big.txt"
  rdc "F2.11 whole read of 200-line file passes"   0 "$br" s11 "" "" "" "" "$br/mid.txt"
  rdc "F2.11 range of 200-line file passes"        0 "$br" s11 "" "" 1 200 "$br/mid.txt"
  ok "F2.11 not-large files are not recorded" "$([ ! -e "$st/reads-s11" ]; echo $?)"
  rdc "images are not counted"                     0 "$br" s12 "" "" 1 5 "$br/shot.png"
  ok "images record nothing" "$([ ! -e "$st/reads-s12" ]; echo $?)"
  rdc "F2.19 read 1-350 passes"                    0 "$br" s19 "" "" 1 350 "$f"
  rdc "F2.19 then 351-400 denied"                  2 "$br" s19 "" "" 351 50 "$f"
  rdc "F2.20 agent a1 reads 1-300"                 0 "$br" s20 a1 general-purpose 1 300 "$f"
  rdc "F2.20 agent b1 reads 1-300"                 0 "$br" s20 b1 general-purpose 1 300 "$f"
  ok "F2.20 state has both agents" "$(has reads-s20 "a1 $f 1 300" && has reads-s20 "b1 $f 1 300"; echo $?)"
  for i in 1 2 3; do rdc "F2.21 a1 whole read denied $i" 2 "$br" s21 a1 general-purpose "" "" "$f"; done
  rdc "F2.21 b1 first whole read denied"           2 "$br" s21 b1 general-purpose "" "" "$f"
  rdc "F2.21 a1 4th passes"                        0 "$br" s21 a1 general-purpose "" "" "$f"
  # the gate never denies what it cannot measure: small files, missing files, plain commands
  rdc "small file whole read passes"               0 "$br" s22 "" "" "" "" "$br/mid.txt"
  rdc "missing file read passes"                   0 "$br" s22 "" "" "" "" "$br/nope.txt"
  rdc "missing file with offset passes"            0 "$br" s22 "" "" 5 10 "$br/nope.txt"
  rdc "relative path is resolved against cwd"      0 "$br" s23 "" "" 1 300 big.txt
  ok "relative path is recorded absolute" "$(has reads-s23 "main $br/big.txt 1 300"; echo $?)"
  rc=0; jq -nc --arg c "$br" '{tool_name:"Bash",session_id:"s25",cwd:$c,tool_input:{command:"ls"}}' | (cd "$br" && bash "$R" >/dev/null 2>&1) || rc=$?
  ok "bash ls passes" "$rc"
  rm -rf "$br" "$br2" "$br3"
}
bb_setup() {
# read-gate-v2 F2 part b: Bash read forms count into the same per-agent ledger as Read
# three groups share this setup so they run in parallel; every group is its own subshell, so plain variables are fine
  br="$(mktemp -d)"; git -C "$br" init -q; br2="$(mktemp -d)"; git -C "$br2" init -q
  printf 'line %d\n' $(seq 1 400) > "$br/big.txt"; printf 'line %d\n' $(seq 1 400) > "$br2/big.txt"
  printf '[read]\nfile_budget = "100"\n' > "$br2/harness.toml"
  printf 'line %d\n' $(seq 1 200) > "$br/mid.txt"; printf '\x89PNG\r\n\x1a\n%.0s' $(seq 1 400) > "$br/shot.png"
  mkdir "$br/sub"; printf 'line %d\n' $(seq 1 400) > "$br/sub/deep.txt"
  sp="$br/dbl  space.txt"; printf 'line %d\n' $(seq 1 400) > "$sp"
  st="$br/.git/harness"; f="$br/big.txt"
  bsh() {  # repo session agent_id agent_type command ; sets rc and err
    err="$(jq -nc --arg s "$2" --arg i "$3" --arg t "$4" --arg c "$1" --arg m "$5" \
      '{tool_name:"Bash",session_id:$s,agent_id:$i,agent_type:$t,cwd:$c,tool_input:{command:$m}}' \
      | (cd "$1" && bash "$R" 2>&1 >/dev/null))"; rc=$?
  }
  bdc() {  # name, expected exit, then repo session agent_id agent_type command
    local nm="$1" want="$2"; shift 2; bsh "$@"; n=$((n+1))
    if [ "$rc" = "$want" ]; then echo "ok   $nm"; else echo "FAIL $nm (expected $want, got $rc)"; fail=1; fi
  }
  rdo() {  # repo session offset limit file ; main-thread Read, sets rc and err
    err="$(jq -nc --arg s "$2" --arg c "$1" --arg o "$3" --arg l "$4" --arg f "$5" \
      '{tool_name:"Read",session_id:$s,cwd:$c,tool_input:({file_path:$f}+(if $o!="" then {offset:($o|tonumber)} else {} end)+(if $l!="" then {limit:($l|tonumber)} else {} end))}' \
      | (cd "$1" && bash "$R" 2>&1 >/dev/null))"; rc=$?
  }
  has() { grep -qxF "$2" "$st/$1" 2>/dev/null; }
  nrec() { if [ -e "$st/reads-$1" ]; then wc -l < "$st/reads-$1" | tr -d ' '; else echo 0; fi; }
}
g_budgetb1() {
  bb_setup
  # F2.3 shared ledger: Read and Bash count into one budget
  rdo "$br" b3 1 300 "$f"; bdc "F2.3 bash: after Read 1-300, sed 301-360 denied" 2 "$br" b3 "" "" "sed -n '301,360p' $f"
  mcheck "F2.3 bash: denial says seen 1-300"   "$err" "seen 1-300" "loop"
  mcheck "F2.3 bash: denial says budget 350"   "$err" "budget 350" "loop"
  mcheck "F2.3 bash: denial names lib/ask.sh"  "$err" "lib/ask.sh" "loop"
  bdc "F2.3 bash: seen lines cost nothing"     0 "$br" b3 "" "" "sed -n '200,299p' $f"
  bdc "F2.3 bash first, then Read denied"      0 "$br" b3b "" "" "sed -n '1,300p' $f"
  rdo "$br" b3b 301 60 "$f"; n=$((n+1)); if [ "$rc" = 2 ]; then echo "ok   F2.3 Read after bash 1-300: 301-360 denied"; else echo "FAIL F2.3 Read after bash 1-300 (got $rc)"; fail=1; fi
  mcheck "F2.3 Read after bash: seen 1-300"   "$err" "seen 1-300" "loop"
  bdc "F2.3 bash fallback ask=false"           0 "$br2" b3c "" "" "sed -n '1,100p' $br2/big.txt"
  bdc "F2.3 bash: ranges joined with commas"   0 "$br" b3d "" "" "sed -n -e '1,3p' -e '9p' $f"
  bdc "F2.3 bash: 20-400 denied"               2 "$br" b3d "" "" "sed -n '20,400p' $f"
  mcheck "F2.3 bash: seen 1-3,9-9"             "$err" "seen 1-3,9-9" "loop"
  bdc "F2.3 one sed with two ranges, 351 lines" 2 "$br" b3e "" "" "sed -n '1,200p;250,400p' $f"
  mcheck "F2.3 each print command is counted"  "$err" "seen 1-200" "loop"
  ok "F2.3 denied command records nothing" "$([ "$(nrec b3e)" = 0 ]; echo $?)"
  bdc "F2.3 && chain: second read denied"      2 "$br" b3f "" "" "sed -n '1,300p' $f && sed -n '301,360p' $f"
  ok "F2.3 && chain denial records nothing" "$([ "$(nrec b3f)" = 0 ]; echo $?)"
  bdc "F2.3 ; chain: both reads fit"           0 "$br" b3g "" "" "sed -n '1,100p' $f; head -n 50 $f"
  ok "F2.3 ; chain records both" "$(has reads-b3g "main $f 1 100" && has reads-b3g "main $f 1 50"; echo $?)"
  # F2.5 whole-file reads stay denied
  bdc "F2.5 sed -n 1,400p denied"              2 "$br" b5 "" "" "sed -n '1,400p' $f"
  bdc "F2.5 sed -n 1,\$p denied"               2 "$br" b5 "" "" "sed -n '1,\$p' $f"
  bdc "F2.5 cat denied"                        2 "$br" b5 "" "" "cat $f"
  bdc "F2.5 head -n 351 denied (over limit)"   2 "$br" b5b "" "" "head -n 351 $f"
  bdc "F2.5 tail -n +1 covers every line"      2 "$br" b5c "" "" "tail -n +1 $f"
  ok "F2.5 whole-file denials record nothing" "$([ ! -e "$st/reads-b5" ] && [ ! -e "$st/reads-b5b" ] && [ ! -e "$st/reads-b5c" ]; echo $?)"
  # F2.6 a pipe makes the segment targeted; not counted
  bdc "F2.6 sed piped to cat passes"           0 "$br" b6 "" "" "sed -n '1,300p' $f | cat"
  bdc "F2.6 awk with a > inside quotes is not a redirect" 0 "$br" b6b "" "" "awk 'NR>=5 && NR<=8' $f"
  ok "F2.6 piped sed not counted" "$([ ! -e "$st/reads-b6" ]; echo $?)"
  ok "F2.6 quoted > does not hide the awk range" "$(has reads-b6b "main $f 5 8"; echo $?)"
  bdc "F2.6 sed redirected to a file passes"   0 "$br" b6c "" "" "sed -n '1,400p' $f > $br/o.txt"
  # F2.7 loop guard shared across forms, per agent and file
  bdc "F2.7 bash denial 1"                     2 "$br" b7 "" "" "cat $f"
  bdc "F2.7 bash denial 2"                     2 "$br" b7 "" "" "sed -n '1,400p' $f"
  rdo "$br" b7 "" "" "$f"; n=$((n+1)); if [ "$rc" = 2 ]; then echo "ok   F2.7 Read denial 3 shares the counter"; else echo "FAIL F2.7 Read denial 3 (got $rc)"; fail=1; fi
  bdc "F2.7 4th read passes"                   0 "$br" b7 "" "" "sed -n '1,300p' $f"
  ok "F2.7 loop guard pass is recorded" "$(has reads-b7 "main $f 1 300"; echo $?)"
  rm -rf "$br" "$br2"
}
g_budgetb2() {
  bb_setup
  # F2.8 exempt agents
  bdc "F2.8 reader sed passes"                 0 "$br" b8 x reader "cat $f"
  bdc "F2.8 spec-critic head passes"           0 "$br" b8 x ionian-harness:spec-critic "head -n 50 $f"
  ok "F2.8 exempt bash records nothing" "$([ ! -e "$st/reads-b8" ]; echo $?)"
  # F2.9 fail open
  bdc "F2.9 unexpanded variable in sed passes" 0 "$br" b9 "" "" 'sed -n "$X" '"$f"
  ok "F2.9 log says parse error" "$(grep -q 'parse error' "$st/gate.log"; echo $?)"
  ok "F2.9 parse error records nothing" "$([ ! -e "$st/reads-b9" ]; echo $?)"
  mkdir -p "$st"; : > "$st/reads-b9s"; chmod 000 "$st/reads-b9s"
  bdc "F2.9 unreadable state, sed passes"      0 "$br" b9s "" "" "sed -n '1,300p' $f"
  ok "F2.9 bash log says state error" "$(grep -q 'state error' "$st/gate.log"; echo $?)"
  bdc "F2.9 whole-file denial unaffected"      2 "$br" b9s "" "" "cat $f"
  chmod 600 "$st/reads-b9s"
  # F2.10 configured budget
  bdc "F2.10 file_budget 100 denies head 150"  2 "$br2" b10 "" "" "head -n 150 $br2/big.txt"
  bdc "F2.10 file_budget 100 allows head 100"  0 "$br2" b10b "" "" "head -n 100 $br2/big.txt"
  # F2.11 small files
  bdc "F2.11 sed 1,200p of 200-line file"      0 "$br" b11 "" "" "sed -n '1,200p' $br/mid.txt"
  bdc "F2.11 cat of 200-line file"             0 "$br" b11 "" "" "cat $br/mid.txt"
  bdc "F2.11 missing file passes"              0 "$br" b11 "" "" "sed -n '1,200p' $br/nope.txt"
  ok "F2.11 nothing recorded" "$([ ! -e "$st/reads-b11" ]; echo $?)"
  # F2.12 to F2.18 and F2.23: the delivered range of each form
  rng() {  # name, session, command, expected "start end" list separated by ';'
    bdc "$1 passes" 0 "$br" "$2" "" "" "$3"
    local want="$4" r
    local IFS=';'; for r in $want; do ok "$1 delivers $r" "$(has "reads-$2" "main $f $r"; echo $?)"; done
  }
  rng "F2.12 sed -n '10,12p'"            b12 "sed -n '10,12p' $f" "10 12"
  rng "F2.13 sed -n 10p"                 b13 "sed -n 10p $f" "10 10"
  rng "F2.13 sed -n -e -e"               b13b "sed -n -e '1,3p' -e '9p' $f" "1 3;9 9"
  rng "F2.14 head -n 20"                 b14 "head -n 20 $f" "1 20"
  rng "F2.14 head -20"                   b14b "head -20 $f" "1 20"
  rng "F2.15 tail -n 20"                 b15 "tail -n 20 $f" "381 400"
  rng "F2.16 tail -n +395"               b16 "tail -n +395 $f" "395 400"
  rng "F2.17 awk NR>=5 && NR<=8"         b17 "awk 'NR>=5 && NR<=8' $f" "5 8"
  rng "F2.18 awk NR==5,NR==8"            b18 "awk 'NR==5,NR==8' $f" "5 8"
  rng "F2.23 sed -n '391,\$p'"           b23 "sed -n '391,\$p' $f" "391 400"
  bdc "relative path after cd passes" 0 "$br" b12r "" "" "cd sub && sed -n '1,3p' deep.txt"
  ok "cd sub records the absolute path" "$(has reads-b12r "main $br/sub/deep.txt 1 3"; echo $?)"
  # F2.19 and F2.20
  bdc "F2.19 head -n 350 passes"               0 "$br" b19 "" "" "head -n 350 $f"
  bdc "F2.19 then sed 351,400p denied"         2 "$br" b19 "" "" "sed -n '351,400p' $f"
  bdc "F2.20 agent a1 reads 1-300"             0 "$br" b20 a1 general-purpose "sed -n '1,300p' $f"
  bdc "F2.20 agent b1 reads 1-300"             0 "$br" b20 b1 general-purpose "sed -n '1,300p' $f"
  ok "F2.20 state has both agents" "$(has reads-b20 "a1 $f 1 300" && has reads-b20 "b1 $f 1 300"; echo $?)"
  for i in 1 2 3; do bdc "F2.21 a1 cat denied $i" 2 "$br" b21 a1 general-purpose "cat $f"; done
  bdc "F2.21 b1 first cat denied"              2 "$br" b21 b1 general-purpose "cat $f"
  bdc "F2.21 a1 4th passes"                    0 "$br" b21 a1 general-purpose "cat $f"
  rm -rf "$br" "$br2"
}
g_budgetb3() {
  bb_setup
  # F2.22 sed without -n prints everything
  bdc "F2.22 sed s/a/b/ is whole-file"         2 "$br" b22 "" "" "sed 's/a/b/' $f"
  bdc "F2.22 sed -i passes"                    0 "$br" b22b "" "" "sed -i 's/a/b/' $br2/big.txt"
  bdc "F2.22 sed with regex address passes"    0 "$br" b22b "" "" "sed -n '/line 5/p' $f"
  bdc "F2.22 regex address beside a range: nothing counted" 0 "$br" b22b "" "" "sed -n -e '1,300p' -e '/line 5/p' $f"
  bdc "F2.22 head -c passes"                  0 "$br" b22b "" "" "head -c 100 $f"
  bdc "F2.22 tail -c passes"                   0 "$br" b22b "" "" "tail -c 100 $f"
  bdc "F2.22 other awk program passes"         0 "$br" b22b "" "" "awk '{print}' $f"
  ok "F2.22 uncounted forms record nothing" "$([ ! -e "$st/reads-b22b" ]; echo $?)"
  # F2.24 split at ||
  bdc "F2.24 sed whole range || true"          2 "$br" b24 "" "" "sed -n '1,400p' $f || true"
  bdc "F2.24 cat || true"                      2 "$br" b24b "" "" "cat $f || true"
  bdc "F2.24 || with a pipe on the other side" 0 "$br" b24c "" "" "true || cat $f | head -3"
  bdc "F2.24 || inside quotes does not split"  0 "$br" b24d "" "" "echo 'a || cat $f'"
  # images, PDFs, plain commands
  bdc "bash cat of a big png passes"           0 "$br" b25 "" "" "cat $br/shot.png"
  bdc "bash sed range of a big png passes"     0 "$br" b25 "" "" "sed -n '1,300p' $br/shot.png"
  ok "png reads are not recorded" "$([ ! -e "$st/reads-b25" ]; echo $?)"
  bdc "bash ls passes"                         0 "$br" b26 "" "" "ls"
  bdc "bash git status passes"                 0 "$br" b26 "" "" "git status"
  # nit: a path with two spaces in a row matches exactly
  rdo "$br" b27 1 300 "$sp"; rdo "$br" b27 301 60 "$sp"
  n=$((n+1)); if [ "$rc" = 2 ]; then echo "ok   union: path with two spaces matches exactly"; else echo "FAIL union: path with two spaces matches exactly (got $rc)"; fail=1; fi
  mcheck "union: two-space path seen 1-300" "$err" "seen 1-300" "loop"
  bdc "union: two-space path via bash"         2 "$br" b27b "" "" "sed -n '1,300p' '$sp'; sed -n '301,360p' '$sp'"
  rm -rf "$br" "$br2"
}
g_budgetb4() {
  bb_setup
  # review fixes: multi-line commands, heredocs, tail/head option forms, &>, sed Nq, interval merge
  local nl=$'\n'
  rng() {  # name, session, command, expected "start end" list separated by ';'
    bdc "$1 passes" 0 "$br" "$2" "" "" "$3"
    local want="$4" r
    local IFS=';'; for r in $want; do ok "$1 delivers $r" "$(has "reads-$2" "main $f $r"; echo $?)"; done
  }
  bdc "split: heredoc body is not a command"       0 "$br" c1 "" "" "git commit -F - <<EOF${nl}cat $f${nl}EOF"
  bdc "split: <<-'EOF' heredoc body skipped"       0 "$br" c1b "" "" "git commit -F - <<-'EOF'${nl}cat $f${nl}EOF"
  bdc "split: <<\"EOF\" heredoc body skipped"      0 "$br" c1c "" "" "git commit -F - <<\"EOF\"${nl}cat $f${nl}EOF"
  bdc "split: <<-EOF with tab-indented end"        0 "$br" c1d "" "" "git commit -F - <<-EOF${nl}cat $f${nl}	EOF"
  bdc "split: command after a heredoc still judged" 2 "$br" c1e "" "" "cat <<EOF${nl}x${nl}EOF${nl}cat $f"
  bdc "split: quote spans lines"                   0 "$br" c2 "" "" "git commit -m \"title${nl}cat $f${nl}\""
  bdc "split: newline outside quotes splits"       2 "$br" c2b "" "" "ls${nl}cat $f"
  bdc "split: quote closed on line 2, then ; splits" 2 "$br" c2c "" "" "echo \"a${nl}b\"; cat $f"
  bdc "split: unterminated quote fails open"       0 "$br" c2d "" "" "echo \"abc${nl}cat $f"
  bdc "split: unterminated heredoc fails open"     0 "$br" c2e "" "" "cat <<EOF${nl}cat $f"
  bdc "tail -f passes"                             0 "$br" c3 "" "" "tail -f $f"
  bdc "tail -F passes"                             0 "$br" c3 "" "" "tail -F $f"
  bdc "tail --follow passes"                       0 "$br" c3 "" "" "tail --follow $f"
  bdc "tail -f -n 20 passes"                       0 "$br" c3 "" "" "tail -f -n 20 $f"
  ok "tail follow forms record nothing" "$([ ! -e "$st/reads-c3" ]; echo $?)"
  rng "tail --lines=20"                            c4 "tail --lines=20 $f" "381 400"
  rng "tail --lines 20"                            c4b "tail --lines 20 $f" "381 400"
  rng "head --lines=5"                             c4c "head --lines=5 $f" "1 5"
  bdc "head --bytes=100 passes"                    0 "$br" c4d "" "" "head --bytes=100 $f"
  bdc "head --bytes 100 passes"                    0 "$br" c4d "" "" "head --bytes 100 $f"
  bdc "tail --bytes=100 passes"                    0 "$br" c4d "" "" "tail --bytes=100 $f"
  ok "bytes forms record nothing" "$([ ! -e "$st/reads-c4d" ]; echo $?)"
  rng "head without a count is 10 lines"           c5 "head $f" "1 10"
  rng "tail without a count is the last 10"        c5b "tail $f" "391 400"
  bdc "cat big &> out.log passes"                  0 "$br" c6 "" "" "cat $f &> $br/out.log"
  bdc "cat big >& out.log passes"                  0 "$br" c6 "" "" "cat $f >& $br/out.log"
  bdc "cat big & still splits"                     2 "$br" c6b "" "" "cat $f & true"
  rng "sed 5q is lines 1-5"                        c7 "sed 5q $f" "1 5"
  rng "sed -e 5q is lines 1-5"                     c7b "sed -e 5q $f" "1 5"
  bdc "sed 400q is a whole-file read"              2 "$br" c7c "" "" "sed 400q $f"
  bdc "sed with another command and 5q is whole"   2 "$br" c7d "" "" "sed -e 's/a/b/' -e 5q $f"
  # union merges intervals: a huge ledger entry costs nothing
  mkdir -p "$st"; echo "main $f 1 100000000" > "$st/reads-c8"
  local t0 t1; t0=$(date +%s)
  rdo "$br" c8 301 60 "$f"
  t1=$(date +%s)
  n=$((n+1)); if [ "$rc" = 2 ]; then echo "ok   union: read after a 1-100000000 entry decided"; else echo "FAIL union: huge entry (got $rc)"; fail=1; fi
  mcheck "union: huge entry reported as seen 1-100000000" "$err" "seen 1-100000000" "loop"
  ok "union: huge entry decides in under 20 seconds" "$([ $(( t1 - t0 )) -lt 20 ]; echo $?)"
  printf 'main %s 101 200\nmain %s 1 60\nmain %s 50 100\nmain %s 300 310\n' "$f" "$f" "$f" "$f" > "$st/reads-c9"
  rdo "$br" c9 150 251 "$f"
  mcheck "union: overlapping and adjacent entries merge" "$err" "seen 1-200,300-310" "loop"
  rm -rf "$br" "$br2"
}
g_session() {
# read-gate-v2 F3: the main thread's session read budget, kept in mainlines-<session>
  bb_setup
  local i
  for i in 40 41 100 300; do printf 'line %d\n' $(seq 1 $i) > "$br/l$i.txt"; done
  printf '[read]\nsession_budget = "100"\nsmall_read = "10"\n' > "$br2/harness.toml"
  printf 'line %d\n' $(seq 1 20) > "$br2/l20.txt"; printf 'line %d\n' $(seq 1 10) > "$br2/l10.txt"
  mlsum() {  # session : the summed lines in mainlines-<session> of the first repo
    awk '{ s += $1 } END { print s + 0 }' "$st/mainlines-$1" 2>/dev/null
  }
  seed() { mkdir -p "$st"; echo "$2" > "$st/mainlines-$1"; }
  seedrd() {  # session total offset limit file : prewrites the total, then one main-thread Read
    seed "$1" "$2"; rdo "$br" "$1" "$3" "$4" "$5"
  }
  worker() {  # session file : a worker agent's Read
    err="$(jq -nc --arg s "$1" --arg f "$2" --arg c "$br" \
      '{tool_name:"Read",session_id:$s,agent_id:"a1",agent_type:"general-purpose",cwd:$c,tool_input:{file_path:$f}}' \
      | (cd "$br" && bash "$R" 2>&1 >/dev/null))"; rc=$?
  }
  want() {  # name, expected exit of the last call
    n=$((n+1)); if [ "$rc" = "$2" ]; then echo "ok   $1"; else echo "FAIL $1 (expected $2, got $rc)"; fail=1; fi
  }
  seedrd s2 3000 "" "" "$br/l41.txt"; want "F3.1 a 41-line Read at 3000 lines is denied" 2
  mcheck "F3.1 denial says to dispatch a subagent" "$err" "subagent" "loop"
  mcheck "F3.1 denial names lib/ask.sh"            "$err" "lib/ask.sh" "loop"
  mcheck "F3.1 denial names the denied file"       "$err" "$br/l41.txt" "loop"
  mcheck "F3.1 denial says offset and limit"       "$err" "offset and limit" "loop"
  ok "F3.1 denied read adds nothing" "$([ "$(mlsum s2)" = 3000 ]; echo $?)"
  seedrd s2 3000 1 41 "$br/big.txt"; want "F3.1 a ranged 41-line Read of a large file is denied" 2
  seedrd s2b 3000 "" "" "$br/l40.txt"; want "F3.2 a 40-line Read at 3000 lines passes" 0
  ok "F3.2 the small read is counted" "$([ "$(mlsum s2b)" = 3040 ]; echo $?)"
  seedrd s3 2999 "" "" "$br/l300.txt"; want "F3.3 a 300-line Read at 2999 lines passes" 0
  ok "F3.3 the total becomes 3299" "$([ "$(mlsum s3)" = 3299 ]; echo $?)"
  seed s4 3000; worker s4 "$br/l41.txt"; want "F3.4 a worker agent's 41-line Read passes" 0
  ok "F3.4 a worker's read is not counted" "$([ "$(mlsum s4)" = 3000 ]; echo $?)"
  err="$(jq -nc --arg c "$br" --arg f "$br/big.txt" '{tool_name:"Read",session_id:"s4",agent_id:"a1",agent_type:"general-purpose",cwd:$c,tool_input:{file_path:$f,offset:1,limit:100}}' | (cd "$br" && bash "$R" 2>&1 >/dev/null))"; rc=$?
  want "F3.4 a worker's 100-line range of a large file passes" 0
  ok "F3.4 a worker's large-file range is not counted" "$([ "$(mlsum s4)" = 3000 ]; echo $?)"
  seed s5 3000
  for i in 1 2 3; do rdo "$br" s5 "" "" "$br/l41.txt"; want "F3.5 denial $i" 2; done
  rdo "$br" s5 "" "" "$br/l41.txt"; want "F3.5 the 4th read of the file passes" 0
  ok "F3.5 the loop guard pass is counted" "$([ "$(mlsum s5)" = 3041 ]; echo $?)"
  rdo "$br" s6 1 100 "$br/big.txt"; rdo "$br" s6 1 100 "$br/big.txt"; want "F3.6 the same 100 lines again pass" 0
  ok "F3.6 each delivery adds 100" "$([ "$(mlsum s6)" = 200 ]; echo $?)"
  seed s7 3000; bsh "$br" s7 "" "" "sed -n '1,100p' $br/mid.txt"; want "F3.7 sed of 100 lines of a small file at 3000 is denied" 2
  mcheck "F3.7 denial says to dispatch a subagent" "$err" "subagent" "loop"
  # what counts: every Bash form the gate measures, whatever the file size
  bsh "$br" s8 "" "" "cat $br/mid.txt"; ok "cat of a small file counts its lines" "$([ "$(mlsum s8)" = 200 ]; echo $?)"
  bsh "$br" s8 "" "" "head -n 20 $br/mid.txt; sed -n '5,7p' $br/big.txt"
  ok "head and sed ranges count their lines" "$([ "$(mlsum s8)" = 223 ]; echo $?)"
  seed s8b 3000; bsh "$br" s8b "" "" "cat $br/mid.txt"; want "cat of 200 lines at 3000 is denied" 2
  seed s8c 3000; bsh "$br" s8c "" "" "head -n 40 $br/mid.txt"; want "head -n 40 at 3000 passes" 0
  bsh "$br" s8d "" "" "sed -n '/line 5/p' $br/mid.txt; head -c 50 $br/mid.txt"
  ok "an uncounted form adds nothing" "$([ ! -e "$st/mainlines-s8d" ]; echo $?)"
  bsh "$br" s8e "" "" "sed -n '1,30p' $br/mid.txt; sed -n '1,30p' $br/mid.txt"
  ok "two reads in one command are both counted" "$([ "$(mlsum s8e)" = 60 ]; echo $?)"
  seed s8f 2980; bsh "$br" s8f "" "" "sed -n '1,50p' $br/mid.txt; sed -n '1,50p' $br/mid.txt"
  want "a second read of a command can be denied by the first one" 2
  ok "a denied command counts nothing" "$([ "$(mlsum s8f)" = 2980 ]; echo $?)"
  rdo "$br" s9 "" "" "$br/nope.txt"; rdo "$br" s9 "" "" "$br/shot.png"
  ok "missing files and images add nothing" "$([ ! -e "$st/mainlines-s9" ]; echo $?)"
  err="$(jq -nc --arg c "$br" --arg f "$br/l41.txt" '{tool_name:"Read",session_id:"s10",agent_type:"reader",cwd:$c,tool_input:{file_path:$f}}' | (cd "$br" && bash "$R" 2>&1 >/dev/null))"; rc=$?
  want "an exempt agent type is not judged" 0
  ok "an exempt agent adds nothing" "$([ ! -e "$st/mainlines-s10" ]; echo $?)"
  # configured budget and small read; state errors fail open
  mkdir -p "$br2/.git/harness"; echo 100 > "$br2/.git/harness/mainlines-s11"
  rdo "$br2" s11 "" "" "$br2/l20.txt"; want "session_budget 100 and small_read 10 deny 20 lines" 2
  rdo "$br2" s11 "" "" "$br2/l10.txt"; want "small_read 10 lets 10 lines pass" 0
  echo 99 > "$br2/.git/harness/mainlines-s11b"; rdo "$br2" s11b "" "" "$br2/l20.txt"; want "99 is under the budget of 100" 0
  seed s12 3000; chmod 000 "$st/mainlines-s12"; rdo "$br" s12 "" "" "$br/l41.txt"; want "an unreadable mainlines file fails open" 0
  ok "the unreadable file is logged as a state error" "$(grep -q 'state error' "$st/gate.log"; echo $?)"
  chmod 600 "$st/mainlines-s12"
  seed s14 99999999999999999999999; rdo "$br" s14 "" "" "$br/l100.txt"; want "a corrupt 23-digit mainlines line does not deny a 100-line Read" 0
  mcheck "the corrupt line gives no denial text" "$err" "" "loaded"
  printf '99999999999999999999999\n3000\n' > "$st/mainlines-s14b"; rdo "$br" s14b "" "" "$br/l100.txt"
  want "a corrupt line is skipped and the valid 3000 still counts" 2
  mkdir -p "$st/mainlines-s15"; rdo "$br" s15 "" "" "$br/l100.txt"; want "a directory as mainlines passes" 0
  ok "a directory as mainlines prints nothing on stderr" "$([ -z "$err" ]; echo $?)"
  bdc "an ordinary git status on the main thread passes" 0 "$br" s13 "" "" "git status"
  ok "git status counts nothing" "$([ ! -e "$st/mainlines-s13" ]; echo $?)"
  rm -rf "$br" "$br2"
}
g_commit1() {
  tmp="$(mktemp -d)"; git -C "$tmp" init -q; printf 'line %d\n' $(seq 1 400) > "$tmp/big.txt"; echo hi > "$tmp/small.txt"
# commit gate, in a throwaway repo with its own harness.toml
printf '[test]\nunit = "true"\ndir = "tests"\n[security]\nsecrets = "true"\n' > "$tmp/harness.toml"
mkdir -p "$tmp/tests" "$tmp/src"; echo "x=1" > "$tmp/src/a.py"; git -C "$tmp" add -A
check "commit: non-commit bash ignored"    0 $C "{\"tool_name\":\"Bash\",\"cwd\":\"$tmp\",\"tool_input\":{\"command\":\"git status\"}}"
check "commit: --no-verify denied"         2 $C "{\"tool_name\":\"Bash\",\"cwd\":\"$tmp\",\"tool_input\":{\"command\":\"git commit --no-verify -m x\"}}"
# every way of spelling a commit reaches the gate; --no-verify makes "recognised" visible as exit 2
for c in 'git -c user.name=x commit --no-verify -m x' 'git --no-pager commit --no-verify -m x' \
         "bash -c 'git commit --no-verify -m x'" 'sh -c "git commit --no-verify -m x"' \
         $'cd .\ngit commit --no-verify -m x' 'env A=1 git commit --no-verify -m x' \
         '(git commit --no-verify -m x)' '/usr/bin/git commit --no-verify -m x'; do
  check "commit: recognised: ${c//$'\n'/\\n}" 2 $C "$(bash_cmd "$c")"
done
for c in 'git log --grep commit' 'git status && echo commit' 'legit commit --no-verify'; do
  check "commit: not a commit: $c" 0 $C "$(bash_cmd "$c")"
done
check "commit: source without tests denied" 2 $C "{\"tool_name\":\"Bash\",\"cwd\":\"$tmp\",\"tool_input\":{\"command\":\"git commit -m 'add a'\"}}"
check "commit: [no-tests] escape passes"   0 $C "{\"tool_name\":\"Bash\",\"cwd\":\"$tmp\",\"tool_input\":{\"command\":\"git commit -m 'add a [no-tests] config only'\"}}"
echo "def test_a(): pass" > "$tmp/tests/test_a.py"; git -C "$tmp" add -A
check "commit: source plus test passes"    0 $C "{\"tool_name\":\"Bash\",\"cwd\":\"$tmp\",\"tool_input\":{\"command\":\"git commit -m 'add a with test'\"}}"
printf '[test]\nunit = "false"\n[security]\nsecrets = "true"\n' > "$tmp/harness.toml"
check "commit: red unit suite denied"      2 $C "{\"tool_name\":\"Bash\",\"cwd\":\"$tmp\",\"tool_input\":{\"command\":\"git commit -m x\"}}"
printf '[test]\nunit = "true"\n[security]\nsecrets = "false"\n' > "$tmp/harness.toml"
check "commit: failed secret scan denied"  2 $C "{\"tool_name\":\"Bash\",\"cwd\":\"$tmp\",\"tool_input\":{\"command\":\"cd $tmp && git commit -m x\"}}"
}
g_commit2() {
  tmp="$(mktemp -d)"; printf '[test]\nunit = "true"\n' > "$tmp/harness.toml"
# shell scripts under hooks/ and lib/ count as source (docs/designs/commit-gate-shell-tests.md)
d="$(repo_with "" hooks/x.sh)"
check "commit: hooks/*.sh without tests denied" 2 $C "$(commit "$d" "change x")"
commit "$d" "change x" | bash $C 2>&1 >/dev/null | grep -qF hooks/x.sh && echo "ok   commit: denial names hooks/x.sh" || { echo "FAIL commit: denial names hooks/x.sh"; fail=1; }
d="$(repo_with "" lib/y.sh)"
check "commit: lib/*.sh without tests denied" 2 $C "$(commit "$d" "change y")"
commit "$d" "change y" | bash $C 2>&1 >/dev/null | grep -qF lib/y.sh && echo "ok   commit: denial names lib/y.sh" || { echo "FAIL commit: denial names lib/y.sh"; fail=1; }
check "commit: hooks/*.sh plus test passes" 0 $C "$(commit "$(repo_with "" hooks/x.sh tests/x_test.sh)" "change x with test")"
check "commit: hooks/*.sh [no-tests] passes" 0 $C "$(commit "$(repo_with "" hooks/x.sh)" "change x [no-tests] comment only")"
check "commit: require_tests false passes"  0 $C "$(commit "$(repo_with '[gate]\nrequire_tests = "false"\n' hooks/x.sh)" "change x")"
# the gate acts only where a harness config exists: repo harness.toml or ~/Ionian/harness/<repo>.toml (IONIAN_HOME overrides ~/Ionian)
home="$(mktemp -d "$fresh/home.XXXXXX")"
d="$(repo_with "" src/a.py)"; rm "$d/harness.toml"
HOME="$home" check "commit: unconfigured repo left alone" 0 $C "$(commit "$d" "add a")"
HOME="$home" check "commit: unconfigured --no-verify left alone" 0 $C "$(bash_cmd 'git commit --no-verify -m x' "$d")"
[ ! -e "$d/.git/harness" ] && echo "ok   commit: unconfigured repo gets no .git/harness" || { echo "FAIL commit: unconfigured repo gets no .git/harness"; fail=1; }
mkdir -p "$home/Ionian/harness"; printf '[test]\nunit = "true"\n[security]\nsecrets = "true"\n' > "$home/Ionian/harness/$(basename "$d").toml"
HOME="$home" check "commit: home config gates the repo" 2 $C "$(commit "$d" "add a")"
check "config: reads section.key"          0 "$ROOT/lib/config.sh" ""
[ "$(lib/config.sh "$tmp" test.unit)" = "true" ] && echo "ok   config: value" || { echo "FAIL config: value"; fail=1; }
[ "$(lib/config.sh "$tmp" nope.key dflt)" = "dflt" ] && echo "ok   config: default" || { echo "FAIL config: default"; fail=1; }
bash lib/config.sh "$tmp" --exists && echo "ok   config: --exists with repo file" || { echo "FAIL config: --exists with repo file"; fail=1; }
HOME="$home" bash lib/config.sh "$(mktemp -d "$fresh/bare.XXXXXX")" --exists && { echo "FAIL config: --exists without any file"; fail=1; } || echo "ok   config: --exists without any file"
# IONIAN_HOME replaces ~/Ionian; the old ~/.config/harness location is no longer read
rn="$(mktemp -d "$fresh/named.XXXXXX")"; nm="$(basename "$rn")"
h2="$(mktemp -d "$fresh/home.XXXXXX")"; ih="$(mktemp -d "$fresh/ih.XXXXXX")"
mkdir -p "$h2/Ionian/harness" "$ih/harness"
printf '[test]\nunit = "fromhome"\n' > "$h2/Ionian/harness/$nm.toml"
[ "$(HOME="$h2" lib/config.sh "$rn" test.unit)" = "fromhome" ] && echo "ok   config: default ~/Ionian/harness" || { echo "FAIL config: default ~/Ionian/harness"; fail=1; }
printf '[test]\nunit = "fromihome"\n' > "$ih/harness/$nm.toml"
[ "$(HOME="$h2" IONIAN_HOME="$ih" lib/config.sh "$rn" test.unit)" = "fromihome" ] && echo "ok   config: IONIAN_HOME overrides default" || { echo "FAIL config: IONIAN_HOME overrides default"; fail=1; }
mkdir -p "$h2/x/harness"; printf '[test]\nunit = "fromtilde"\n' > "$h2/x/harness/$nm.toml"
[ "$(HOME="$h2" IONIAN_HOME='~/x' lib/config.sh "$rn" test.unit)" = "fromtilde" ] && echo "ok   config: IONIAN_HOME ~ expands against HOME" || { echo "FAIL config: IONIAN_HOME ~ expands against HOME"; fail=1; }
h3="$(mktemp -d "$fresh/home.XXXXXX")"; mkdir -p "$h3/.config/harness"
printf '[test]\nunit = "old"\n' > "$h3/.config/harness/$nm.toml"
[ -z "$(HOME="$h3" lib/config.sh "$rn" test.unit)" ] && echo "ok   config: old ~/.config/harness not read" || { echo "FAIL config: old ~/.config/harness not read"; fail=1; }
HOME="$h3" bash lib/config.sh "$rn" --exists && { echo "FAIL config: old location not counted by --exists"; fail=1; } || echo "ok   config: old location not counted by --exists"
}
g_commit3() {
  home="$(mktemp -d "$fresh/home.XXXXXX")"
# git -C <dir> commit is checked against the repo at <dir>, relative to the payload cwd
unc="$(repo_with "" src/a.py)"; rm "$unc/harness.toml"
cfgd="$(repo_with "" src/a.py)"
HOME="$home" check "commit: -C configured repo gated from unconfigured cwd" 2 $C "$(bash_cmd "git -C $cfgd commit -m x" "$unc")"
red="$(repo_with '' src/a.py)"; printf '[test]\nunit = "false"\n[security]\nsecrets = "true"\n' > "$red/harness.toml"
HOME="$home" check "commit: -C unconfigured repo left alone from red cwd" 0 $C "$(bash_cmd "git -C $unc commit -m x" "$red")"
HOME="$home" check "commit: -C relative dir resolved against cwd" 2 $C "$(bash_cmd "git -C ../$(basename "$cfgd") commit -m x" "$unc")"
HOME="$home" check "commit: -C missing dir falls back to cwd repo" 2 $C "$(bash_cmd "git -C /nonexistent/zz commit -m x" "$cfgd")"
# --no-verify and -n count only inside the arguments of the git commit itself
clean="$(repo_with "")"
check "commit: sed -n before a commit is not --no-verify" 0 $C "$(bash_cmd "sed -n 1p x && git commit -m msg" "$clean")"
check "commit: -n after commit denied"          2 $C "$(bash_cmd "git commit -n -m x" "$clean")"
check "commit: --no-verify after message denied" 2 $C "$(bash_cmd "git commit -m x --no-verify" "$clean")"
check "commit: --no-verify after quoted message denied" 2 $C "$(bash_cmd "git commit -m 'a; b' --no-verify" "$clean")"
check "commit: quoted text mentioning commit and -n is not --no-verify" 0 $C "$(bash_cmd $'python3 - <<\'EOF\'\nprint("git -C x commit; then -n")\nEOF' "$clean")"
check "commit: quoted text with -n and a space is not --no-verify" 0 $C "$(bash_cmd $'python3 - <<\'EOF\'\nprint("git -C x commit; then -n now")\nEOF' "$clean")"
check "commit: -n after a separator is not --no-verify" 0 $C "$(bash_cmd "git commit -m x; ls -n" "$clean")"
# an unparseable payload is judged like the no-jq case: denied only when it looks like a commit
check "commit: invalid JSON that looks like a commit denied" 2 $C '{"tool_name":"Bash","tool_input":{"command":"git commit -m x"'
check "commit: invalid JSON that is no commit passes" 0 $C '{"tool_name":"Bash","tool_input":{"command":"git status"'
# git commit-tree makes commits without any hook, so it is denied; other git commands stay out of the gate
check "commit: commit-tree denied" 2 $C "$(bash_cmd 'git commit-tree HEAD^{tree} -m x' "$clean")"
check "commit: commit-tree with -C denied" 2 $C "$(bash_cmd 'git -C . commit-tree abc123 -p HEAD' "$clean")"
for c in 'git log --format=%T' 'git write-tree' 'git rev-parse HEAD^{tree}' 'git show --format=%T -s HEAD'; do
  check "commit: not commit-tree: $c" 0 $C "$(bash_cmd "$c" "$clean")"
done
}
g_commit4() {
  clean="$(repo_with "")"
# heredoc bodies fed to a non-shell command are data; fed to a shell (or when unsure) they are still checked
srcrepo="$(repo_with "" src/a.py)"
check "commit: python heredoc mentioning commit-tree passes" 0 $C "$(bash_cmd $'python3 - <<\'EOF\'\ns = "`git commit-tree` denied"\nEOF' "$clean")"
check "commit: python heredoc mentioning git commit -m skips the suite rule" 0 $C "$(bash_cmd $'python3 - <<\'EOF\'\nprint("git commit -m x")\nEOF' "$srcrepo")"
check "commit: python heredoc mentioning git commit --no-verify passes" 0 $C "$(bash_cmd $'python3 - <<\'EOF\'\nprint("git commit --no-verify -m x")\nEOF' "$clean")"
check "commit: bash heredoc with commit-tree denied" 2 $C "$(bash_cmd $'bash <<EOF\ngit commit-tree HEAD^{tree}\nEOF' "$clean")"
check "commit: sh heredoc with git commit --no-verify denied" 2 $C "$(bash_cmd $'sh <<\'X\'\ngit commit --no-verify -m x\nX' "$clean")"
check "commit: bash -s heredoc with commit-tree denied" 2 $C "$(bash_cmd $'bash -s <<"X"\ngit commit-tree HEAD^{tree}\nX' "$clean")"
check "commit: env bash heredoc with commit-tree denied" 2 $C "$(bash_cmd $'env A=1 bash <<EOF\ngit commit-tree HEAD^{tree}\nEOF' "$clean")"
check "commit: bash 2>&1 heredoc with commit-tree denied" 2 $C "$(bash_cmd $'bash 2>&1 <<EOF\ngit commit-tree HEAD^{tree}\nEOF' "$clean")"
check "commit: <<- python heredoc passes" 0 $C "$(bash_cmd $'python3 - <<-EOF\n\tgit commit-tree x\n\tEOF' "$clean")"
check "commit: <<- bash heredoc with commit-tree denied" 2 $C "$(bash_cmd $'bash <<-EOF\n\tgit commit-tree x\n\tEOF' "$clean")"
check "commit: commit after a cat heredoc is still gated" 2 $C "$(bash_cmd $'cat <<EOF > a.txt\ngit commit-tree x\nEOF\ngit commit -m x' "$srcrepo")"
check "commit: cat heredoc then clean commit passes" 0 $C "$(bash_cmd $'cat <<EOF > a.txt\ngit commit-tree x\nEOF\ngit commit -m x' "$clean")"
check "commit: two heredocs, shell second, denied" 2 $C "$(bash_cmd $'cat <<A; bash <<B\nhello\nA\ngit commit-tree x\nB' "$clean")"
check "commit: two heredocs on one line, both data, pass" 0 $C "$(bash_cmd $'cat <<A <<B\ngit commit-tree x\nA\ngit commit-tree y\nB' "$clean")"
check "commit: heredoc without terminator is still checked" 2 $C "$(bash_cmd $'cat <<EOF\ngit commit-tree x' "$clean")"
check "commit: heredoc into variable-built command is still checked" 2 $C "$(bash_cmd $'$sh <<EOF\ngit commit-tree x\nEOF' "$clean")"
check "commit: [no-tests] in a heredoc message still counts" 0 $C "$(bash_cmd $'git commit -F - <<EOF\nchange [no-tests] docs\nEOF' "$srcrepo")"
# a shell reached through the rest of the marker line (pipe, chain) keeps the body checked
check "commit: cat heredoc piped to bash denied" 2 $C "$(bash_cmd $'cat <<EOF | bash\ngit commit --no-verify -m x\nEOF' "$clean")"
check "commit: cat heredoc piped to sh -s denied" 2 $C "$(bash_cmd $'cat <<EOF | sh -s\ngit commit-tree x\nEOF' "$clean")"
check "commit: cat heredoc to file then bash file denied" 2 $C "$(bash_cmd $'cat <<EOF > run.sh && bash run.sh\ngit commit-tree x\nEOF' "$clean")"
check "commit: cat heredoc to notes.md passes" 0 $C "$(bash_cmd $'cat <<EOF > notes.md\ngit commit-tree x\nEOF' "$clean")"
check "commit: python heredoc printing commit-tree passes" 0 $C "$(bash_cmd $'python3 - <<EOF\nprint("git commit-tree x")\nEOF' "$clean")"
}
g_secret() {
# live secret scan: the real gitleaks binary against staged content (skipped when it is not installed)
if command -v gitleaks >/dev/null 2>&1; then
  live="$(repo_with '' src/a.py tests/a_test.sh)"
  printf '[test]\nunit = "true"\ndir = "tests"\n' > "$live/harness.toml"   # no [security]: the default scan command runs
  # built at runtime, never a literal; finite input, because git hooks run with SIGPIPE ignored and tr on /dev/urandom never ends
  fake="ghp_$(head -c 4096 /dev/urandom | LC_ALL=C tr -dc 'A-Za-z0-9' | head -c 36)"
  echo "token = $fake" > "$live/src/leak.txt"; git -C "$live" add src/leak.txt
  check "secret: staged token denied (live gitleaks)" 2 $C "$(commit "$live" "add leak")"
  msg="$(commit "$live" "add leak" | bash $C 2>&1 >/dev/null)"
  [[ "$msg" == *"Remove the secret"* && "$msg" == *"git restore --staged"* && "$msg" == *"commit again"* ]] && echo "ok   secret: denial says remove, unstage, commit again" || { echo "FAIL secret: denial says remove, unstage, commit again"; fail=1; }
  [[ "$msg" != *"$fake"* && "$msg" != *"no-verify"* && "$msg" != *"no-tests"* ]] && echo "ok   secret: denial leaks no token and names no escape hatch" || { echo "FAIL secret: denial leaks no token and names no escape hatch"; fail=1; }
  n=$((n+2))
  git -C "$live" rm -q -f --cached src/leak.txt; rm "$live/src/leak.txt"
  check "secret: clean staged change passes (live gitleaks)" 0 $C "$(commit "$live" "clean change")"
  echo "token = $fake" > "$live/src/unstaged.txt"
  check "secret: unstaged-only secret does not block (staged scan)" 0 $C "$(commit "$live" "clean change")"
else
  echo "skip secret: live gitleaks checks (gitleaks not installed)"
fi
}
# ask.sh: fake claude first on PATH, throwaway git repo so gate.log never lands in this repo
A="$ROOT/lib/ask.sh"
ask_setup() {  # own throwaway repo with a fake claude dir, big.txt and two.txt
  ar="$(mktemp -d)"; git -C "$ar" init -q; fk="$ar/fake"; mkdir "$fk"
  printf 'line %d\n' $(seq 1 400) > "$ar/big.txt"; printf 'alpha\nbeta\n' > "$ar/two.txt"
}
fakecl() { printf '#!/bin/bash\n%s\n' "$1" > "$fk/claude"; chmod +x "$fk/claude"; }
askrun() {  # args to ask.sh; sets aout, aerr, arc; runs inside the throwaway repo
  aout="$(cd "$ar" && PATH="$fk:$PATH" bash "$A" "$@" 2>"$ar/err" </dev/null)"; arc=$?; aerr="$(cat "$ar/err")"
}
g_ask1() {
  ask_setup
fakecl 'cat'
askrun "where is line 200?" big.txt
[ "$arc" = 0 ] && [[ "$aout" == *"where is line 200?"* ]] && [[ "$aout" == *"<file path=\"$ar/big.txt\">"* ]] \
  && printf '%s\n' "$aout" | grep -qx "$(printf '200\tline 200')" && [ "$(printf '%s\n' "$aout" | grep -c "^[0-9]*	line ")" = 400 ]; ok "ask: numbered lines, tag with absolute path, question (F1.1)" $?
askrun "q" big.txt two.txt
[ "$arc" = 0 ] && [ "$(printf '%s\n' "$aout" | grep -c '^<file path=')" = 2 ] \
  && [ "$(printf '%s\n' "$aout" | grep '^<file path=' | head -1)" = "<file path=\"$ar/big.txt\">" ] \
  && [ "$(printf '%s\n' "$aout" | grep '^<file path=' | tail -1)" = "<file path=\"$ar/two.txt\">" ]; ok "ask: two files in argument order (F1.2)" $?
askrun;                  [ "$arc" = 64 ] && [ "$(printf '%s\n' "$aerr" | wc -l | tr -d ' ')" = 1 ] && [[ "$aerr" == *usage* ]]; ok "ask: no arguments exits 64 with usage (F1.3)" $?
askrun "q";              [ "$arc" = 64 ]; ok "ask: question without file exits 64 (F1.3)" $?
askrun "" big.txt;       [ "$arc" = 64 ]; ok "ask: empty question exits 64 (F1.3)" $?
askrun "q" missing.txt;  [ "$arc" = 65 ] && [[ "$aerr" == *missing.txt* ]]; ok "ask: missing file exits 65 naming it (F1.4)" $?
mkdir "$ar/adir"
askrun "q" adir;         [ "$arc" = 65 ]; ok "ask: directory exits 65 (F1.4)" $?
printf 'a\0b\n' > "$ar/nul.dat"; echo x > "$ar/shot.png"
fakecl 'touch "'"$ar"'/called"'
askrun "q" two.txt nul.dat; [ "$arc" = 66 ] && [[ "$aerr" == *nul.dat* ]] && [ ! -e "$ar/called" ]; ok "ask: NUL byte exits 66, no claude call (F1.5)" $?
askrun "q" shot.png two.txt; [ "$arc" = 66 ] && [[ "$aerr" == *shot.png* ]] && [ ! -e "$ar/called" ]; ok "ask: image extension exits 66, no claude call (F1.5)" $?
askrun "q" nul.dat missing.txt; [ "$arc" = 66 ]; ok "ask: first failing file in order decides (F1.5)" $?
askrun "q" shot.png missing.txt; [ "$arc" = 66 ] && [ ! -e "$ar/called" ]; ok "ask: first failure decides, later files and claude untouched (F1.5)" $?
fakecl 'cat'
aout="$(cd "$ar" && HARNESS_ASK_MAX_BYTES=1000 PATH="$fk:$PATH" bash "$A" "q" big.txt 2>"$ar/err")"; arc=$?; aerr="$(cat "$ar/err")"
[ "$arc" = 67 ] && [[ "$aerr" == *1000* ]] && [[ "$aerr" == *Grep* ]]; ok "ask: payload over the cap exits 67 naming cap and Grep (F1.6)" $?
nc="$ar/nocl"; mkdir "$nc"; for t in bash git perl awk tr cmp wc date mktemp rm mkdir cat dirname basename sed grep head tail ls kill sleep; do p="$(command -v $t)"; [ -n "$p" ] && ln -s "$p" "$nc/$t"; done
aout="$(cd "$ar" && PATH="$nc" "$nc/bash" "$A" "q" big.txt 2>"$ar/err")"; arc=$?; aerr="$(cat "$ar/err")"
[ "$arc" = 68 ] && [[ "$aerr" == *claude* ]]; ok "ask: claude not on PATH exits 68 (F1.7)" $?
fakecl 'echo "API error"; exit 1'
askrun "q" big.txt; [ "$arc" = 69 ] && [ -z "$aout" ] && [ "$(printf '%s\n' "$aerr" | wc -l | tr -d ' ')" = 1 ]; ok "ask: failing call exits 69, stdout empty, one stderr line (F1.8)" $?
  rm -rf "$ar"
}
g_ask2() {
  ask_setup
fakecl 'echo $$ > "'"$ar"'/pid"; sleep 121 & echo $! > "'"$ar"'/cpid"; sleep 120'
t0=$SECONDS
aout="$(cd "$ar" && HARNESS_ASK_TIMEOUT=1 PATH="$fk:$PATH" bash "$A" "q" big.txt 2>"$ar/err")"; arc=$?; aerr="$(cat "$ar/err")"
dt=$((SECONDS-t0)); sleep 0.3
alive=0; for f in pid cpid; do kill -0 "$(cat "$ar/$f")" 2>/dev/null && alive=1; done
[ "$arc" = 70 ] && [[ "$aerr" == *timed\ out* ]] && [ "$dt" -le 20 ] && [ "$alive" = 0 ] && [ -z "$aout" ]; ok "ask: timeout exits 70 within 20 s, claude and child killed (F1.9)" $?
rm -f "$ar/pid" "$ar/cpid"
  rm -rf "$ar"
}
g_ask3() {
  ask_setup
fakecl 'cat >/dev/null; echo ok'
rm -rf "$ar/.git/harness"
unset CLAUDE_CODE_SESSION_ID; askrun "q" big.txt two.txt
ll="$(tail -1 "$ar/.git/harness/gate.log")"
[ "$arc" = 0 ] && [[ "$ll" =~ ^[0-9:]{8}\ agent=unknown\ tool=ask\ session=unknown\ files=2\ bytes=[0-9]+\ exit=0\ seconds=[0-9]+$ ]]; ok "ask: gate.log line, session unknown without env (F1.10)" $?
aout="$(cd "$ar" && CLAUDE_CODE_SESSION_ID=sess-9 PATH="$fk:$PATH" bash "$A" "q" missing.txt 2>/dev/null)"
ll="$(tail -1 "$ar/.git/harness/gate.log")"
[[ "$ll" == *"tool=ask session=sess-9 files=1 bytes=0 exit=65 "* ]]; ok "ask: failing run is logged with session id and exit (F1.10)" $?
aout="$(cd "$ar" && CLAUDE_SESSION_ID=old-name PATH="$fk:$PATH" bash "$A" "q" missing.txt 2>/dev/null)"
ll="$(tail -1 "$ar/.git/harness/gate.log")"
[[ "$ll" == *"tool=ask session=unknown "* ]]; ok "ask: CLAUDE_SESSION_ID alone is ignored, session unknown" $?
fakecl 'printf "%s\n" "$@" > "'"$ar"'/argv"; env > "'"$ar"'/env"; pwd > "'"$ar"'/pwd"; ls -A | wc -l > "'"$ar"'/cwdfiles"; cat >/dev/null; echo ok'
askrun "q" two.txt
av="$ar/argv"; has() { grep -qxF -- "$1" "$av"; }
pair() { awk -v a="$1" -v b="$2" 'prev==a && $0==b {f=1} {prev=$0} END{exit !f}' "$av"; }
[ "$arc" = 0 ] && has -p && pair --model haiku && pair --tools "" && pair --setting-sources "" && has --no-session-persistence \
  && has --strict-mcp-config && has --disable-slash-commands && has --system-prompt && pair --output-format text; ok "ask: headless call flags (F1.14)" $?
HARNESS_ASK_MODEL=sonnet askrun "q" two.txt; pair --model sonnet; ok "ask: HARNESS_ASK_MODEL overrides the model (F1.14)" $?
grep -qx 'CLAUDE_CODE_DISABLE_AUTO_MEMORY=1' "$ar/env" && grep -qx 'CLAUDE_CODE_DISABLE_CLAUDE_MDS=1' "$ar/env"; ok "ask: env disables auto memory and CLAUDE.md files (F1.14)" $?
cwd="$(cat "$ar/pwd")"; [ "$(tr -d ' ' < "$ar/cwdfiles")" = 0 ] && [ ! -e "$cwd" ] && [ "$cwd" != "$ar" ]; ok "ask: runs from an empty temp dir removed on exit (F1.14)" $?
grep -qF 'L<start>-L<end>' "$av" && grep -qF 'at most 25 bullets' "$av"; ok "ask: system prompt names the line range form and the 25 bullet cap" $?
# review fixes: odd file names, interrupt, session sanitizing
printf 'eq\n' > "$ar/a=b"; printf 'dash\n' > "$ar/-x.txt"; fakecl 'cat'
askrun "q" 'a=b' '-x.txt'
[ "$arc" = 0 ] && printf '%s\n' "$aout" | grep -qx "$(printf '1\teq')" && printf '%s\n' "$aout" | grep -qx "$(printf '1\tdash')" \
  && [[ "$aout" == *"<file path=\"$ar/a=b\">"* ]] && [[ "$aout" == *"<file path=\"$ar/-x.txt\">"* ]]; ok "ask: file names a=b and -x.txt arrive numbered (F1.1)" $?
fakecl 'echo $$ > "'"$ar"'/pid"; sleep 30 & echo $! > "'"$ar"'/cpid"; wait'
rm -f "$ar/pid" "$ar/cpid"
( cd "$ar" && PATH="$fk:$PATH" exec bash "$A" "q" big.txt >/dev/null 2>&1 </dev/null ) & ap=$!
for _ in $(seq 1 50); do [ -s "$ar/pid" ] && [ -s "$ar/cpid" ] && break; sleep 0.05; done
pids="$(cat "$ar/pid" "$ar/cpid" 2>/dev/null)"; kill -TERM "$ap" 2>/dev/null
wait "$ap"; arc=$?; sleep 0.2; alive=0; for p in $pids; do kill -0 "$p" 2>/dev/null && alive=1; done
[ "$arc" = 143 ] && [ "$alive" = 0 ] && [ -n "$pids" ]; ok "ask: TERM kills claude and its child, exits 143" $?
fakecl 'cat >/dev/null; echo ok'
sid="$(printf 'ab\nx=y')"
aout="$(cd "$ar" && CLAUDE_CODE_SESSION_ID="$sid" PATH="$fk:$PATH" bash "$A" "q" two.txt 2>/dev/null)"
ll="$(tail -1 "$ar/.git/harness/gate.log")"
[[ "$ll" == *"tool=ask session=ab_x_y files=1 "* ]] && [ "$(grep -c 'tool=ask session=ab_x_y' "$ar/.git/harness/gate.log")" = 1 ]; ok "ask: session id in gate.log is sanitized" $?
  rm -rf "$ar"
}
g_agents() {  # coordinator-hands-off F1, F4, F5: agent files and skill texts
  fm() {  # file key: the frontmatter value of key
    awk -v k="$2" 'NR==1 && $0!="---" {exit} NR>1 && $0=="---" {exit} NR>1 && index($0, k ": ")==1 {print substr($0, length(k)+3)}' "$1"
  }
  body() { awk 'c>=2 {print} $0=="---" {c++}' "$1"; }
  has_all() {  # name, file, phrases...: one ok line per phrase
    local nm="$1" f="$2" p; shift 2
    for p in "$@"; do grep -qF -- "$p" "$f"; ok "$nm: contains $p" $?; done
  }
  local a f
  for a in coder reviewer drafter; do
    f="agents/$a.md"
    [ "$(fm "$f" name)" = "$a" ]; ok "agents/$a: name (F1)" $?
    [ "$(fm "$f" model)" = "sonnet" ]; ok "agents/$a: model sonnet (F1)" $?
    [ -n "$(fm "$f" description)" ]; ok "agents/$a: description non-empty (F1)" $?
    [[ "$(fm "$f" description)" == *"Dispatch when"* ]]; ok "agents/$a: description has Dispatch when (F1.4)" $?
    body "$f" | grep -qF 'skills/'; [ $? = 1 ] && [ -s "$f" ]; ok "agents/$a: body never mentions skills/ (F1.8)" $?
  done
  [ "$(fm agents/coder.md tools)" = "Read, Edit, Write, Bash, Grep, Glob" ]; ok "agents/coder: tools exact (F1.1)" $?
  [ "$(fm agents/reviewer.md tools)" = "Read, Grep, Glob, Bash" ]; ok "agents/reviewer: tools exact (F1.2)" $?
  [ "$(fm agents/drafter.md tools)" = "Read, Write, Edit, Grep, Glob" ]; ok "agents/drafter: tools exact (F1.3)" $?
  [[ "$(fm agents/coder.md description)" == *"Dispatch when"*"behaviour change or fix"*"brief"* ]]; ok "agents/coder: Dispatch when a behaviour change or fix with a brief (F1.4)" $?
  [[ "$(fm agents/reviewer.md description)" == *"Dispatch when"*"finished commit"* ]]; ok "agents/reviewer: Dispatch when a finished commit (F1.4)" $?
  [[ "$(fm agents/drafter.md description)" == *"Dispatch when"*"spec to write or revise"* ]]; ok "agents/drafter: Dispatch when a spec to write or revise (F1.4)" $?
  has_all "agents/coder (F1.5)" agents/coder.md 'test first' 'STATUS: DONE' 'RED:' 'GREEN:' 'one commit per item' 'dependency manifests' 'follow the denial' 'ask.sh' 'BLOCKED'
  has_all "agents/reviewer (F1.6)" agents/reviewer.md 'read-only' 'file:line' 'no findings' 'prove the behaviour' 'smallest change' 'reuse what exists' 'surface nobody asked for' 'input handling' 'secrets' 'injection' 'auth' 'personal data in fixtures'
  has_all "agents/coder orphans" agents/coder.md 'in the code this item changed' 'left unused' 'Code that was dead before this item stays' 'under CONCERNS'
  has_all "agents/reviewer orphans" agents/reviewer.md 'trace to the brief' 'left unused'
  has_all "agents/drafter (F1.7)" agents/drafter.md '## Success criteria' 'Testability:' '[NEEDS CLARIFICATION' 'could not place' 'verbatim' 'Status: approved'
  has_all "agents/drafter prose" agents/drafter.md '## Prose' 'ASD-STE100' 'controlled dictionary, does not apply' 'One idea per sentence.' 'At most 25 words per sentence.' 'stays within 20 words' 'Names stay exact.' 'State each rule once.' 'Count the words; do not estimate.'
  grep -qF 'ionian-harness:coder' skills/tdd/SKILL.md; ok "skills/tdd: points to ionian-harness:coder (F1.9)" $?
  [ "$(wc -l < skills/tdd/SKILL.md)" -le 25 ]; ok "skills/tdd: short pointer (F1.9)" $?
  [ ! -e skills/spec-draft/template.md ]; ok "skills/spec-draft/template.md is removed (F1.9)" $?
  has_all "skills/spec-draft (F4)" skills/spec-draft/SKILL.md 'at most five' 'Why it matters:' 'problem with evidence' 'every user requirement' 'every decision' 'rejected alternatives' 'assumptions' 'out of scope' 'ionian-harness:drafter' 'could not place' 'every requirement in the brief' 'spec-review' 'If the drafter cannot be dispatched, tell the user and stop.'
  ! grep -qE 'template\.md|You are the drafter|Copy ' skills/spec-draft/SKILL.md; ok "skills/spec-draft: no instruction to write the spec on the main thread (F4.4)" $?
  has_all "skills/spec-review (F5)" skills/spec-review/SKILL.md 'ionian-harness:drafter' 'fix list' 'Status: reviewed' 'Status: approved' 'verbatim' 'never into a reviewer dispatch' 'If the drafter cannot be dispatched, tell the user and stop.' 'findings 4, fixed 3, rejected 1'
  dashscan() { LC_ALL=C grep -lI -e "$(printf '\342\200\223')" -e "$(printf '\342\200\224')" "$@" 2>&1; }   # bytes of U+2013 and U+2014; no -P, macOS grep has none
  export -f dashscan
  local dfix dhits
  dfix="$(mktemp -d "$TMPDIR/dash.XXXXXX")"; printf 'a \342\200\224 b\n' > "$dfix/em.txt"
  [ "$(dashscan "$dfix/em.txt")" = "$dfix/em.txt" ]; ok "dash scan: detects an em dash in a fixture" $?
  dhits="$(git ls-files -z | xargs -0 bash -c 'dashscan "$@"' _ 2>&1)"
  if [ -z "$dhits" ]; then ok "repo: no em or en dashes in tracked files" 0; else ok "repo: no em or en dashes in tracked files" 1; echo "     hits: $dhits"; fi
}
ho_setup() {  # coordinator-hands-off F2 and F3: shared fixture of the g_handoff1..5 groups, so they run in parallel (each group is its own subshell)
  H="$ROOT/hooks/handoff-gate.sh"; NONE='@@none@@'
  hih="$(mktemp -d "$fresh/hi.XXXXXX")"
  hp() {  # tool, tool_input json, cwd, agent_id, agent_type
    # plain printf: the values are fixed fixture strings, and a process start is what costs time here
    printf '{"tool_name":"%s","cwd":"%s","tool_input":%s%s}' "$1" "$3" "$2" "${4:+,\"agent_id\":\"$4\",\"agent_type\":\"$5\"}"
  }
  hrun() {  # repo, payload; the hook runs inside the repo, so its fallback log lands there
    err="$(printf '%s' "$2" | (cd "$1" && IONIAN_HOME="$hih" bash "$H" 2>&1 >/dev/null))"; rc=$?
  }
  hlines() { local c=0 x; if [ -f "$1/.git/harness/gate.log" ]; then while IFS= read -r x; do c=$((c+1)); done < "$1/.git/harness/gate.log"; fi; echo $c; }
  hcase() {  # name repo tool input want_rc want_lines [agent_id agent_type cwd]
    local b a; b="$(hlines "$2")"
    hrun "$2" "$(hp "$3" "$4" "${9:-$2}" "$7" "$8")"
    a="$(hlines "$2")"
    [ "$rc" = "$5" ] && [ $((a-b)) = "$6" ]; ok "handoff: $1 (exit $5, $6 log line)" $?
  }
  hlog() {  # name repo regex-of-the-line-after-the-time
    local l="" x pat; while IFS= read -r x; do l="$x"; done < "$2/.git/harness/gate.log" 2>/dev/null; pat="^[0-9][0-9]:[0-9][0-9]:[0-9][0-9] $3\$"
    [[ $l =~ $pat ]]; ok "$1" $?
  }
  hrepo() {  # extra harness.toml text; prints the repo dir
    local d; d="$(mktemp -d "$fresh/h.XXXXXX")"; git -C "$d" init -q; mkdir -p "$d/src"
    printf '[test]\nunit = "true"\n%b' "$1" > "$d/harness.toml"; echo "$d"
  }
  r1="$(hrepo "")"; r2="$(hrepo '[handoff]\nallow = "STATE.md,notes/*.md"\n')"; r3="$(hrepo '[handoff]\nallow = " STATE.md , notes/*.md "\n')"
  r4="$(hrepo '[handoff]\nallow = "notes/*.md"\n')"; r5="$(hrepo '[handoff]\nenabled = "false"\n')"; r6="$(hrepo '[handoff]\nallow = "harness.toml"\n')"
  F() { printf '{"file_path":"%s"}' "$1"; }
  fb() {  # name repo command want_rc [agent_id agent_type]: a main-thread (or worker) Bash command through the real gate and the real parser
    local c="$3"; c="${c//\\/\\\\}"; c="${c//\"/\\\"}"; c="${c//$'\n'/\\n}"
    hrun "$2" "$(hp Bash "{\"command\":\"$c\"}" "$2" "$5" "$6")"
    ok "handoff e2e: $1 (exit $4)" "$([ "$rc" = "$4" ]; echo $?)"
    [ "$4" = 2 ] && mcheck "handoff e2e: $1 names the ${FBNAME:-coder}" "$err" "${FBNAME:-coder}" "${FBNOT:-$NONE}"
  }
}
g_handoff1() {  # F2.1 to F2.6 and F3.1, F3.3
  ho_setup
  # F2.1 to F2.4, F2.13 (one line per decision)
  hcase "F2.1 Write src/app.py" "$r1" Write "$(F src/app.py)" 2 1
  mcheck "handoff: F2.1 stderr names the coder" "$err" coder "$NONE"
  hlog "handoff: F2.13 denied line form" "$r1" 'agent=main tool=Write path=src/app\.py DENIED'
  hcase "F2.2 Edit docs/designs/x.md" "$r1" Edit "$(F docs/designs/x.md)" 2 1
  mcheck "handoff: F2.2 stderr names the drafter and not the coder" "$err" drafter coder
  hcase "F2.3 NotebookEdit analysis/n.ipynb" "$r1" NotebookEdit '{"notebook_path":"analysis/n.ipynb"}' 2 1
  mcheck "handoff: F2.3 stderr names the coder" "$err" coder "$NONE"
  hlog "handoff: F2.3 log path is the notebook" "$r1" 'agent=main tool=NotebookEdit path=analysis/n\.ipynb DENIED'
  hcase "F2.4 Write STATE.md under the default allow" "$r1" Write "$(F STATE.md)" 0 1
  hlog "handoff: F2.13 allowed line form" "$r1" 'agent=main tool=Write path=STATE\.md allowed'
  # F2.5, F2.15, F2.20 allow lists
  hcase "F2.5 allow glob notes/*.md matches" "$r2" Write "$(F notes/today.md)" 0 1
  hcase "F2.5 allow set, src/app.py still denied" "$r2" Write "$(F src/app.py)" 2 1
  hcase "F2.15 a set allow replaces the default" "$r4" Write "$(F STATE.md)" 2 1
  hcase "F2.20 allow globs are trimmed" "$r3" Write "$(F STATE.md)" 0 1
  # F2.6 workers
  hcase "F2.6 prefixed coder writes src/app.py" "$r1" Write "$(F src/app.py)" 0 1 a1 ionian-harness:coder
  hlog "handoff: F2.6 worker log carries the raw agent_type" "$r1" 'agent=ionian-harness:coder tool=Write path=src/app\.py allowed'
  hcase "F2.6 bare drafter writes docs/designs/x.md" "$r1" Write "$(F docs/designs/x.md)" 0 1 a2 drafter
  hlog "handoff: F2.6 bare worker log" "$r1" 'agent=drafter tool=Write path=docs/designs/x\.md allowed'
  # F3.1 and F3.3 end to end
  fb "F3.1 sed -i" "$r1" "sed -i 's/a/b/' src/app.py" 2
  fb "F3.1 sed -i with empty suffix" "$r1" "sed -i '' 's/a/b/' src/app.py" 2
  fb "F3.1 perl -pi" "$r1" "perl -pi -e 's/a/b/' src/app.py" 2
  fb "F3.1 sed -n" "$r1" "sed -n '1,5p' src/app.py" 0
  fb "F3.3 pipe into tee" "$r1" 'echo x | tee src/out.txt' 2
  fb "F3.3 tee -a with input" "$r1" 'tee -a src/out.txt < in.txt' 2
  fb "F3.3 tee /tmp" "$r1" 'tee /tmp/out.txt' 0
}
g_handoff2() {  # F2.7 to F2.9, F2.14, F2.16, F2.19, F2.21, F2.22 and F3.2
  ho_setup
  # F2.7, F2.8, F2.16 outside the tree and .git
  hcase "F2.7 /tmp/scratch.txt is outside the tree" "$r1" Write "$(F /tmp/scratch.txt)" 0 1
  hlog "handoff: F2.16 outside-tree target is logged absolute and lexical" "$r1" 'agent=main tool=Write path=/tmp/scratch\.txt allowed'
  hcase "F2.8 .git/info/exclude by absolute path" "$r1" Write "$(F "$r1/.git/info/exclude")" 0 1
  hlog "handoff: F2.8 log path is relative to the tree" "$r1" 'agent=main tool=Write path=\.git/info/exclude allowed'
  # F2.9 normalisation, F2.14 relative to cwd, F2.16 MultiEdit, F2.19 symlink
  hcase "F2.9 ./src/../src/app.py" "$r1" Write "$(F ./src/../src/app.py)" 2 1
  hlog "handoff: F2.9 normalised log path" "$r1" 'agent=main tool=Write path=src/app\.py DENIED'
  hcase "F2.9 absolute path of src/app.py" "$r1" Write "$(F "$r1/src/app.py")" 2 1
  hcase "F2.14 relative path against cwd src" "$r1" Write "$(F app.py)" 2 1 "" "" "$r1/src"
  hlog "handoff: F2.14 log path is relative to the tree" "$r1" 'agent=main tool=Write path=src/app\.py DENIED'
  hcase "F2.16 MultiEdit src/app.py" "$r1" MultiEdit "$(F src/app.py)" 2 1
  lk="$fresh/link.$$"; ln -s "$r1" "$lk"
  hcase "F2.19 repo opened through a symlink" "$r1" Write "$(F "$lk/src/app.py")" 2 1 "" "" "$lk"
  hlog "handoff: F2.19 log path is relative to the physical tree" "$r1" 'agent=main tool=Write path=src/app\.py DENIED'
  # F2.21, F2.22 protected config
  hcase "F2.21 Write harness.toml" "$r1" Write "$(F harness.toml)" 2 1
  mcheck "handoff: F2.21 stderr names the coder" "$err" coder "$NONE"
  hcase "F2.21 harness.toml stays denied when listed in allow" "$r6" Write "$(F harness.toml)" 2 1
  mcheck "handoff: F2.21 stderr names the coder with allow" "$err" coder "$NONE"
  hcase "F2.22 worker writes harness.toml" "$r1" Write "$(F harness.toml)" 0 1 a1 coder
  r8="$(mktemp -d "$fresh/h.XXXXXX")"; git -C "$r8" init -q; hi="$(mktemp -d "$fresh/hi.XXXXXX")"; mkdir "$hi/harness"; printf '[handoff]\nallow = "STATE.md"\n' > "$hi/harness/$(basename "$r8").toml"
  hih="$hi"; hcase "F2.22 Edit of the home config" "$r8" Edit "$(F "$hi/harness/$(basename "$r8").toml")" 2 1
  hlog "handoff: F2.22 log path is the absolute config path" "$r8" "agent=main tool=Edit path=$hi/harness/$(basename "$r8")\\.toml DENIED"
  mcheck "handoff: F2.22 stderr names the coder" "$err" coder "$NONE"
  # F3.2 end to end
  fb "F3.2 redirect" "$r1" 'echo x > src/out.txt' 2
  fb "F3.2 append" "$r1" 'echo x >> src/out.txt' 2
  fb "F3.2 /dev/null" "$r1" 'echo x > /dev/null' 0
  fb "F3.2 2>&1 then /dev/null" "$r1" 'make 2>&1 > /dev/null' 0
  fb "F3.2 /tmp" "$r1" 'echo x > /tmp/out.txt' 0
}
g_handoff3() {  # F2.10 to F2.12, F2.17, F2.18 and F3.4 to F3.6
  ho_setup
  hih="$(mktemp -d "$fresh/hi.XXXXXX")"
  # F2.10, F2.11, F2.18 nothing logged
  hcase "F2.10 enabled = false" "$r5" Write "$(F src/app.py)" 0 0
  [ ! -e "$r5/.git/harness/gate.log" ]; ok "handoff: F2.10 no gate.log" $?
  r7="$(mktemp -d "$fresh/h.XXXXXX")"; git -C "$r7" init -q
  hcase "F2.11 no harness config" "$r7" Write "$(F src/app.py)" 0 0
  [ ! -e "$r7/.git/harness/gate.log" ]; ok "handoff: F2.11 no gate.log created" $?
  nr="$(mktemp -d "$fresh/n.XXXXXX")"
  hcase "F2.18 cwd outside any repo" "$r1" Write "$(F src/app.py)" 0 0 "" "" "$nr"
  # F2.12, F2.17 fail-open lines
  rf="$(mktemp -d "$fresh/h.XXXXXX")"; git -C "$rf" init -q
  hrun "$rf" 'not json'; [ "$rc" = 0 ]; ok "handoff: F2.12 unparseable stdin exits 0" $?
  hlog "handoff: F2.12 unparseable line" "$rf" 'agent=unknown tool=unknown path=- allowed note=unparseable'
  nj="$(mktemp -d "$fresh/nj.XXXXXX")"; for t in bash git date mkdir dirname cat; do p="$(command -v $t)"; [ -n "$p" ] && ln -s "$p" "$nj/$t"; done
  printf '%s' "$(hp Write "$(F src/app.py)" "$rf" "" "")" | (cd "$rf" && PATH="$nj" "$nj/bash" "$H" >/dev/null 2>&1); rc=$?
  [ "$rc" = 0 ]; ok "handoff: F2.12 no jq exits 0" $?
  hlog "handoff: F2.12 no-jq line" "$rf" 'agent=unknown tool=unknown path=- allowed note=no-jq'
  hcase "F2.12 Write with no path key" "$r1" Write '{}' 0 1
  hlog "handoff: F2.12 no-path line" "$r1" 'agent=main tool=Write path=- allowed note=no-path'
  hrun "$r7" '{"tool_name":"Write","tool_input":{"file_path":"src/app.py"}}'; [ "$rc" = 0 ]; ok "handoff: F2.17 missing cwd exits 0" $?
  hlog "handoff: F2.17 no-cwd line, no config check" "$r7" 'agent=main tool=Write path=- allowed note=no-cwd'
  hrun "$rf" '{"tool_name":"Edit","cwd":42,"tool_input":{"file_path":"src/app.py"}}'; [ "$rc" = 0 ]; ok "handoff: F2.17 non-string cwd exits 0" $?
  hlog "handoff: F2.17 non-string cwd line" "$rf" 'agent=main tool=Edit path=- allowed note=no-cwd'
  # F3.4 to F3.6 end to end
  fb "F3.4 cp into src" "$r1" 'cp /tmp/a.py src/app.py' 2
  fb "F3.4 mv into src" "$r1" 'mv /tmp/a.py src/app.py' 2
  fb "F3.4 cp out of src" "$r1" 'cp src/app.py /tmp/app.py' 0
  fb "F3.5 STATE.md under the default allow" "$r1" 'echo x > STATE.md' 0
  hlog "handoff e2e: F3.5 log line has path=STATE.md" "$r1" 'agent=main tool=Bash path=STATE\.md allowed'
  fb "F3.6 quoted > in a commit message" "$r1" 'git commit -m "a > b"' 0
  fb "F3.6 git merge" "$r1" 'git merge feature' 0
  fb "F3.6 git stash" "$r1" 'git stash' 0
  fb "F3.6 git checkout" "$r1" 'git checkout main' 0
  fb "F3.6 quoted > in echo" "$r1" 'echo "a > b"' 0
}
g_handoff4() {  # the Bash plumbing against a stub parser, F3.7 to F3.9
  ho_setup
  # Bash plumbing against a stub parser (the real lib/write-targets.sh is tested elsewhere)
  tp="$(mktemp -d "$fresh/tp.XXXXXX")"; mkdir "$tp/hooks" "$tp/lib"; cp "$ROOT/hooks/handoff-gate.sh" "$tp/hooks/"; cp "$ROOT/lib/config.sh" "$tp/lib/"
  H="$tp/hooks/handoff-gate.sh"
  stub() {  # kind path [kind path ...]: the stub parser prints these targets
    { echo 'write_targets() {'; while [ $# -ge 2 ]; do echo "  printf '%s\\t%s\\n' '$1' '$2'"; shift 2; done; echo '  return 0'; echo '}'; } > "$tp/lib/write-targets.sh"
  }
  B() { printf '{"command":"%s"}' "$1"; }
  stub write "$r1/src/app.py"
  hcase "Bash main sed -i on src/app.py" "$r1" Bash "$(B 'sed -i x src/app.py')" 2 1
  mcheck "handoff: Bash denial names the coder" "$err" coder "$NONE"
  hlog "handoff: Bash denied line" "$r1" 'agent=main tool=Bash path=src/app\.py DENIED'
  hcase "Bash worker sed -i on src/app.py" "$r1" Bash "$(B 'sed -i x src/app.py')" 0 1 a1 coder
  hlog "handoff: Bash worker line logs the target" "$r1" 'agent=coder tool=Bash path=src/app\.py allowed'
  stub remove "$r1/src/app.py"
  hcase "Bash rm of an ordinary file passes" "$r1" Bash "$(B 'rm src/app.py')" 0 1
  stub remove "$r1/harness.toml"
  hcase "Bash rm harness.toml is denied" "$r1" Bash "$(B 'rm harness.toml')" 2 1
  stub write "$r1/STATE.md"
  hcase "Bash write to STATE.md under the default allow" "$r1" Bash "$(B 'echo x > STATE.md')" 0 1
  hlog "handoff: Bash allowed line logs the matched target" "$r1" 'agent=main tool=Bash path=STATE\.md allowed'
  stub write "$r1/STATE.md" write "$r1/src/app.py"
  hcase "Bash first denied target decides" "$r1" Bash "$(B 'tee STATE.md src/app.py')" 2 1
  hlog "handoff: Bash log shows the denied target, not the first" "$r1" 'agent=main tool=Bash path=src/app\.py DENIED'
  stub
  hcase "Bash with no target" "$r1" Bash "$(B 'echo hi > /dev/null')" 0 1
  hlog "handoff: Bash no target logs path=-" "$r1" 'agent=main tool=Bash path=- allowed'
  hcase "Bash command without a trigger word is not logged" "$r1" Bash "$(B 'ls -la')" 0 0
  rm "$tp/lib/write-targets.sh"
  hcase "Bash with the parser library missing" "$r1" Bash "$(B 'sed -i x src/app.py')" 0 1
  hlog "handoff: Bash without the parser logs path=-" "$r1" 'agent=main tool=Bash path=- allowed'
  jq -e '.hooks.PreToolUse | map(.matcher) | index("Edit|Write|MultiEdit|NotebookEdit|Bash") != null' "$ROOT/hooks/hooks.json" >/dev/null; ok "handoff: hooks.json has the PreToolUse entry" $?
  H="$ROOT/hooks/handoff-gate.sh"
  # F3.7 to F3.9 end to end
  fb "F3.7 python3 script file (documented gap)" "$r1" "python3 fix.py" 0
  fb "F3.7 git apply (documented gap)" "$r1" 'git apply fix.patch' 0
  fb "F3.7 target in a variable (documented gap)" "$r1" 'f=src/app.py; echo x > $f' 0
  fb "F3.8 worker sed -i" "$r1" "sed -i 's/a/b/' src/app.py" 0 a1 coder
  fb "F3.9 enabled = false" "$r5" 'echo x > src/out.txt' 0
  hrun "$r1" 'echo x > src/out.txt'; ok "handoff e2e: F3.9 unparseable stdin (exit 0)" "$([ "$rc" = 0 ]; echo $?)"
}
g_handoff5() {  # F3.10 to F3.13
  ho_setup
  local hi r8 cn
  fb "F3.10 cd src then redirect" "$r1" 'cd src && echo x > out.txt' 2
  mcheck "handoff e2e: F3.10 stderr names src/out.txt" "$err" src/out.txt "$NONE"
  hlog "handoff e2e: F3.10 log line has the target src/out.txt" "$r1" 'agent=main tool=Bash path=src/out\.txt DENIED'
  fb "F3.10 cd /tmp then redirect" "$r1" 'cd /tmp && echo x > out.txt' 0
  fb "F3.11 2> into src" "$r1" 'make 2> src/err.log' 2
  fb "F3.11 &> into src" "$r1" 'make &> src/all.log' 2
  fb "F3.11 >| into src" "$r1" 'echo x >| src/out.txt' 2
  fb "F3.11 2>&1" "$r1" 'make 2>&1' 0
  fb "F3.11 2> /dev/null" "$r1" 'make 2> /dev/null' 0
  fb "F3.12 git log redirected into src" "$r1" 'git log > src/x.txt' 2
  fb "F3.12 git log" "$r1" 'git log' 0
  for r8 in "$r1" "$r6"; do
    cn="$([ "$r8" = "$r6" ] && echo ", allow harness.toml")"
    fb "F3.13 rm harness.toml$cn" "$r8" 'rm harness.toml' 2
    fb "F3.13 mv harness.toml away$cn" "$r8" 'mv harness.toml /tmp/x' 2
    fb "F3.13 mv onto harness.toml$cn" "$r8" 'mv /tmp/x harness.toml' 2
    fb "F3.13 redirect into harness.toml$cn" "$r8" 'echo x > harness.toml' 2
  done
  r8="$(mktemp -d "$fresh/h.XXXXXX")"; git -C "$r8" init -q; hi="$(mktemp -d "$fresh/hi.XXXXXX")"; mkdir "$hi/harness"
  printf '[handoff]\nallow = "STATE.md"\n' > "$hi/harness/$(basename "$r8").toml"
  hih="$hi"; fb "F3.13 rm of the home config by absolute path" "$r8" "rm $hi/harness/$(basename "$r8").toml" 2
  fb "F3.13 rm of an ordinary file (documented gap)" "$r1" 'rm src/app.py' 0
}
g_fast() {  # fast paths of the read gate: commands it does not judge, awkward payloads, non-JSON
  local fr p nasty
  fr="$(mktemp -d "$fresh/f.XXXXXX")"; git -C "$fr" init -q
  rg() { (cd "$fr" && bash "$R") >/dev/null 2>&1; }   # the hook runs in $fr, so anything it ran by mistake would leave a file there
  p="$(jq -nc --arg d "$fr" '{tool_name:"Bash",session_id:"fast1",cwd:$d,tool_input:{command:"git status && ls -la"}}')"
  echo "$p" | rg; ok "read: command with no judged word exits 0" $?
  grep -q 'agent=main tool=Bash session=fast1 git status && ls -la$' "$fr/.git/harness/gate.log"; ok "read: command with no judged word still writes its gate.log line" $?
  # newlines, double and single quotes, $( ), backticks: parsed as data, never run
  nasty="$(cat <<'EOF'
echo "a b" 'it'"'"'s' $(touch ran1) `touch ran2`
ls
EOF
)"
  p="$(jq -nc --arg d "$fr" --arg c "$nasty" '{tool_name:"Bash",session_id:"fast2",cwd:$d,tool_input:{command:$c}}')"
  echo "$p" | rg; ok "read: awkward command text parses and exits 0" $?
  [ ! -e "$fr/ran1" ] && [ ! -e "$fr/ran2" ]; ok "read: awkward command text is never executed" $?
  grep -q 'session=fast2 echo "a b" ' "$fr/.git/harness/gate.log"; ok "read: awkward command text is logged" $?
  p="$(jq -nc --arg d "$fr" --arg c "$nasty"$'\ncat '"$tmp/big.txt" '{tool_name:"Bash",session_id:"fast3",cwd:$d,tool_input:{command:$c}}')"
  echo "$p" | rg; [ $? = 2 ] && [ ! -e "$fr/ran1" ]; ok "read: judged word beside awkward text still denies, nothing runs" $?
  # a judged word that only appears once quotes or a /dev/null redirect are removed is still judged
  local k=0 c
  for c in "c''at $tmp/big.txt" "\"ca\"t $tmp/big.txt" "ca\\t $tmp/big.txt" "ca>/dev/nullt $tmp/big.txt" "ca2>&1t $tmp/big.txt"; do
    k=$((k+1))   # a session of its own each, so the loop guard of three never lets one through
    p="$(jq -nc --arg d "$fr" --arg c "$c" --arg s "fast4-$k" '{tool_name:"Bash",session_id:$s,cwd:$d,tool_input:{command:$c}}')"
    echo "$p" | rg; [ $? = 2 ]; ok "read: disguised cat denied: $c" $?
  done
  # commit gate early exit: no `commit` in the payload leaves no trace; a JSON escape that spells it is still gated
  local cr; cr="$(repo_with '')"
  echo "$(bash_cmd "git status" "$cr")" | (cd "$SBX" && bash "$C") >/dev/null 2>&1; ok "commit: command without commit exits 0" $?
  [ ! -e "$cr/.git/harness/gate.log" ]; ok "commit: command without commit writes nothing" $?
  # the command is "git commit --no-verify" with the c of commit written as a JSON unicode escape (backslash, u, 0063);
  # printf, not echo: the macOS bash 3.2 echo would turn the escape into c before the hook sees it
  local bs=$'\x5c'
  printf '%s\n' '{"tool_name":"Bash","cwd":"'"$cr"'","tool_input":{"command":"git '"${bs}"'u0063ommit --no-verify -m x"}}' | (cd "$SBX" && bash "$C") >/dev/null 2>&1; [ $? = 2 ]; ok "commit: commit spelled with a unicode escape still gated" $?
  check "commit: plain commit --no-verify still denied"       2 $C '{"tool_name":"Bash","cwd":"'"$cr"'","tool_input":{"command":"git commit --no-verify -m x"}}'
  echo 'this is not json {' | rg; ok "read: non-JSON payload fails open" $?
}
g_config() {  # lib/config.sh --get mode
  local d CF out rr nm
  CF="$ROOT/lib/config.sh"; d="$(mktemp -d "$fresh/cg.XXXXXX")"
  rr="$d/proj"; mkdir -p "$rr" "$d/ih/harness"; nm=proj
  out="$(IONIAN_HOME="$d/ih" bash "$CF" "$rr" --get handoff.enabled=true handoff.allow=STATE.md 2>&1)"; rc=$?
  [ "$rc" = 1 ] && [ -z "$out" ]; ok "config --get: no config file exits 1 and prints nothing" $?
  printf '[handoff]\nenabled = "false"\n[test]\nunit = "u1"\n' > "$rr/harness.toml"
  printf '[handoff]\nallow = "a,b"\nenabled = "yes"\n' > "$d/ih/harness/$nm.toml"
  out="$(IONIAN_HOME="$d/ih" bash "$CF" "$rr" --get handoff.allow=STATE.md handoff.enabled=true test.unit=; echo x)"
  [ "$out" = $'a,b\nfalse\nu1\nx' ]; ok "config --get: repo and home values come back in request order, the repo file first" $?
  out="$(IONIAN_HOME="$d/ih" bash "$CF" "$rr" --get handoff.nokey=dflt; echo x)"
  [ "$out" = $'dflt\nx' ]; ok "config --get: a missing key prints its default" $?
  out="$(IONIAN_HOME="$d/ih" bash "$CF" "$rr" --get handoff.nokey= handoff.enabled=true; echo x)"
  [ "$out" = $'\nfalse\nx' ]; ok "config --get: an empty default prints an empty line" $?
  rm "$rr/harness.toml"
  out="$(IONIAN_HOME="$d/ih" bash "$CF" "$rr" --get handoff.allow=STATE.md; echo x)"
  [ "$out" = $'a,b\nx' ]; ok "config --get: the home file alone is enough" $?
  IONIAN_HOME="$d/ih" bash "$CF" "$rr" --exists; ok "config --exists: unchanged with a home file" $?
  out="$(IONIAN_HOME="$d/ih" bash "$CF" "$rr" handoff.allow zz)"
  [ "$out" = "a,b" ]; ok "config single key: unchanged" $?
  out="$(IONIAN_HOME="$d/ih" bash "$CF" "$d/other" handoff.allow zz)"
  [ "$out" = "zz" ]; ok "config single key: default for a repo with no file" $?
  IONIAN_HOME="$d/ih" bash "$CF" "$rr//" --exists; ok "config --exists: two trailing slashes still find the home file" $?
  IONIAN_HOME="$d/ih" bash "$CF" "$rr/" --exists; ok "config --exists: one trailing slash still finds the home file" $?
  out="$(IONIAN_HOME="$d/ih" bash "$CF" "$rr//" handoff.allow zz)"
  [ "$out" = "a,b" ]; ok "config single key: two trailing slashes still find the home file" $?
  out="$(IONIAN_HOME="$d/ih" bash "$CF" "$rr/" --get handoff.allow=x)"
  [ "$out" = "a,b" ]; ok "config --get: one trailing slash still finds the home file" $?
  out="$(IONIAN_HOME="$d/ih" bash "$CF" "$rr//" --get handoff.allow=x)"
  [ "$out" = "a,b" ]; ok "config --get: two trailing slashes still find the home file" $?
  out="$(IONIAN_HOME="$d/ih" bash "$CF" "$rr" --get x.y=a=b; echo x)"
  [ "$out" = $'a=b\nx' ]; ok "config --get: a default holding = comes back whole" $?
  mkdir -p "$d/my proj"
  printf '[s]\nsp = "two words here"\nhs = "a#b" # note\n' > "$d/ih/harness/my proj.toml"
  out="$(IONIAN_HOME="$d/ih" bash "$CF" "$d/my proj/" --get s.sp= s.hs=; echo x)"
  [ "$out" = $'two words here\na#b\nx' ]; ok "config --get: values with spaces and a # inside quotes, repo name with a space, trailing slash" $?
  out="$(IONIAN_HOME="$d/ih" bash "$CF" "$d/my proj/" s.sp zz; echo x)"
  [ "$out" = $'two words here\nx' ]; ok "config single key: value with spaces, repo name with a space, trailing slash" $?
  out="$(IONIAN_HOME="$d/ih" bash "$CF" "$d/my proj" s.hs zz; echo x)"
  [ "$out" = $'a#b\nx' ]; ok "config single key: a # inside quotes" $?
  IONIAN_HOME="$d/ih" bash "$CF" "$d/my proj/" --exists; ok "config --exists: repo name with a space and a trailing slash" $?
}
g_handoff7() {  # F2.23: cwd inside the git dir still resolves the work tree
  ho_setup
  local rm wt gd sg bare b nl
  rm="$(hrepo "")"; mkdir -p "$rm/.git/harness/review/s"; gd="$rm/.git/harness/review/s"
  hcase "F2.23 main: docs/designs file from cwd in git dir is denied" "$rm" Write "$(F "$rm/docs/designs/x.md")" 2 1 "" "" "$gd"
  mcheck "handoff: F2.23 stderr names the drafter" "$err" drafter coder
  hcase "F2.23 main: src file from cwd in git dir is denied" "$rm" Write "$(F "$rm/src/app.py")" 2 1 "" "" "$gd"
  hcase "F2.23 main: relative x.md from cwd in git dir is a git dir file" "$rm" Write "$(F x.md)" 0 1 "" "" "$gd"
  hcase "F2.23 main: worker stays allowed" "$rm" Write "$(F "$rm/docs/designs/x.md")" 0 1 a1 drafter "$gd"
  hcase "F2.23 main: cwd at the git dir itself" "$rm" Write "$(F "$rm/src/app.py")" 2 1 "" "" "$rm/.git"
  hrun "$rm" "$(hp Bash '{"command":"echo x > '"$rm"'/docs/designs/x.md"}' "$gd")"
  [ "$rc" = 2 ]; ok "handoff: F2.23 main: Bash redirect from cwd in git dir is denied" $?
  hrun "$rm" "$(hp Bash '{"command":"echo x > out.md"}' "$gd")"
  [ "$rc" = 0 ]; ok "handoff: F2.23 main: Bash redirect to a git dir file is allowed" $?
  # linked worktree: the log goes to the worktree's own git dir
  git -C "$rm" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m i
  wt="$fresh/wt.$$.$RANDOM"; git -C "$rm" worktree add -q "$wt" -b wtb 2>/dev/null
  wt="$(cd "$wt" && pwd -P)"; printf '[test]\nunit = "true"\n' > "$wt/harness.toml"
  b="$(git -C "$wt" rev-parse --absolute-git-dir)"; mkdir -p "$b/harness/review/s"
  hrun "$wt" "$(hp Write "$(F "$wt/docs/designs/x.md")" "$b/harness/review/s")"
  [ "$rc" = 2 ]; ok "handoff: F2.23 worktree: docs/designs file from cwd in its git dir is denied" $?
  [ -f "$b/harness/gate.log" ]; ok "handoff: F2.23 worktree: log goes to the worktree git dir" $?
  hrun "$wt" "$(hp Write "$(F x.md)" "$b/harness/review/s")"
  [ "$rc" = 0 ]; ok "handoff: F2.23 worktree: relative file in git dir is allowed" $?
  # fail open: bare repo, separate git dir, no repo
  bare="$fresh/bare.$$.$RANDOM"; git init -q --bare "$bare"; mkdir -p "$bare/refs/x"
  hrun "$rm" "$(hp Write "$(F "$rm/src/app.py")" "$bare/refs/x")"
  [ "$rc" = 0 ]; ok "handoff: F2.23 bare repo stays fail open" $?
  sg="$fresh/sg.$$.$RANDOM"; mkdir -p "$sg"; git init -q --separate-git-dir "$sg/g" "$sg/w"
  printf '[test]\nunit = "true"\n' > "$sg/w/harness.toml"
  hrun "$rm" "$(hp Write "$(F "$sg/w/src/app.py")" "$sg/g/refs")"
  [ "$rc" = 0 ]; ok "handoff: F2.23 separate git dir stays fail open" $?
  nl="$(mktemp -d "$fresh/nr.XXXXXX")"
  hrun "$rm" "$(hp Write "$(F "$nl/a.txt")" "$nl")"
  [ "$rc" = 0 ]; ok "handoff: F2.23 no repo stays fail open" $?
}
g_handoff6() {  # coordinator-hands-off review fixes
  ho_setup
  local ra rb pb th stub err2 t1 t2 line nm up px
  # fix 1: case and symlink bypass of the protected config
  ra="$(hrepo '[handoff]\nallow = "*"\n')"
  hcase "fix1 Harness.toml under allow *" "$ra" Write "$(F Harness.toml)" 2 1
  hcase "fix1 HARNESS.TOML under allow *" "$ra" Write "$(F HARNESS.TOML)" 2 1
  ln -s harness.toml "$ra/hl"
  hcase "fix1 symlink hl to harness.toml under allow *" "$ra" Write "$(F hl)" 2 1
  hcase "fix1 a worker writes Harness.toml" "$ra" Write "$(F Harness.toml)" 0 1 a1 coder
  rb="$(mktemp -d "$fresh/h.XXXXXX")"; git -C "$rb" init -q; nm="${rb##*/}"
  mkdir "$hih/harness"; printf '[handoff]\nallow = "STATE.md"\n' > "$hih/harness/$nm.toml"
  up="$(printf '%s' "$nm" | tr '[:lower:]' '[:upper:]')"
  hcase "fix1 upper-cased home config name" "$rb" Write "$(F "$hih/harness/$up.toml")" 2 1
  # fix 2: forged gate.log lines
  hcase "fix2 newline in file_path adds one log line" "$r1" Write "$(F 'src/a\n12:00:00 agent=coder tool=Write path=x allowed')" 2 1
  hlog "fix2 that line starts with the time and agent=" "$r1" 'agent=.*'
  hcase "fix2 newline in agent_type adds one log line" "$r1" Write "$(F src/a)" 0 1 a1 'coder\n12:00:00 agent=main tool=Write path=x allowed'
  hlog "fix2 the agent_type line starts with the time and agent=" "$r1" 'agent=coder 12:00:00 .*'
  # fix 3: relative IONIAN_HOME is taken against the hook's working directory
  pb="$(mktemp -d "$fresh/pb.XXXXXX")"; mkdir -p "$pb/repo" "$pb/ih/harness"; git -C "$pb/repo" init -q
  printf '[handoff]\nallow = "STATE.md"\n' > "$pb/ih/harness/repo.toml"
  err="$(printf '%s' "$(hp Edit "$(F "$pb/ih/harness/repo.toml")" "$pb/repo")" | (cd "$pb/repo" && IONIAN_HOME=../ih bash "$H" 2>&1 >/dev/null))"; rc=$?
  ok "fix3 relative IONIAN_HOME: Edit of the home config exits 2" "$([ "$rc" = 2 ]; echo $?)"
  # pins
  hrun "$r1" "$(hp Write "$(F docs/designs/x.md)" "$r1")"
  [ "$rc" = 2 ] && [ "$err" = 'Hand-off gate: the main thread does not write files in the repo (docs/designs/x.md). Dispatch the "ionian-harness:drafter" agent with a brief for this spec, then run the spec-review skill on the result.' ]; ok "pin: denial text (a) byte for byte" $?
  hrun "$r1" "$(hp Write "$(F src/app.py)" "$r1")"
  [ "$rc" = 2 ] && [ "$err" = 'Hand-off gate: the main thread does not write files in the repo (src/app.py). Dispatch the "ionian-harness:coder" agent with a brief holding the goal, the files, the acceptance checks and the test command. When it returns, dispatch "ionian-harness:reviewer" on the resulting commit, then compare both reports with the user'"'"'s requirements before you report.' ]; ok "pin: denial text (b) byte for byte" $?
  stub="$(mktemp -d "$fresh/st.XXXXXX")"; mkdir "$stub/hooks" "$stub/lib"
  cp "$ROOT/hooks/handoff-gate.sh" "$stub/hooks/"; cp "$ROOT/lib/config.sh" "$stub/lib/"
  printf 'write_targets() { printf "write\\t%%s\\nwrite\\t%%s\\n" "$STUB_A" "$STUB_B"; }\n' > "$stub/lib/write-targets.sh"
  sr() {  # stub-a stub-b: a Bash command through the gate with the stub parser; sets rc, err
    err="$(printf '%s' "$(hp Bash '{"command":"echo x > y"}' "$r1")" | (cd "$r1" && STUB_A="$1" STUB_B="$2" IONIAN_HOME="$hih" bash "$stub/hooks/handoff-gate.sh" 2>&1 >/dev/null))"; rc=$?
  }
  sr STATE.md /tmp/o
  [ "$rc" = 0 ]; ok "pin: two allowed targets exit 0" $?
  hlog "pin: the first target is logged when allowed" "$r1" 'agent=main tool=Bash path=STATE\.md allowed'
  sr /tmp/o src/app.py
  [ "$rc" = 2 ] && [[ $err == *"(src/app.py)"* ]]; ok "pin: the denial names the denied second target" $?
  hlog "pin: the log names the denied second target" "$r1" 'agent=main tool=Bash path=src/app\.py DENIED'
  hrun "$r1" "$(hp Write "$(F src/app.py)" "")"
  [ "$rc" = 0 ]; ok "pin: an empty cwd exits 0" $?
  hlog "pin: an empty cwd logs note=no-cwd" "$r1" 'agent=main tool=Write path=- allowed note=no-cwd'
  th="$(mktemp -d "$fresh/th.XXXXXX")"
  err="$(printf '%s' "$(hp Write "$(F '~/n.txt')" "$r1")" | (cd "$r1" && HOME="$th" IONIAN_HOME="$hih" bash "$H" 2>&1 >/dev/null))"; rc=$?
  [ "$rc" = 0 ]; ok "pin: ~/ file_path resolves under HOME and exits 0" $?
  line=""; while IFS= read -r px; do line="$px"; done < "$r1/.git/harness/gate.log"
  [[ $line == *" agent=main tool=Write path=$th/n.txt allowed" ]]; ok "pin: ~/ file_path is logged as the absolute path under HOME" $?
  hrun "$r1" "$(hp Write "$(F 'src/a\nb')" "$r1")"
  [ "$rc" = 2 ] && [ "$(printf '%s\n' "$err" | wc -l | tr -d ' ')" = 1 ]; ok "fix7 a newline in a denied path leaves a one-line denial" $?
  hcase "pin: the work-tree root is denied" "$r1" Write "$(F .)" 2 1
  hlog "pin: the work-tree root logs path=." "$r1" 'agent=main tool=Write path=\. DENIED'
  hcase "pin: enabled = no leaves the gate on" "$(hrepo '[handoff]\nenabled = "no"\n')" Write "$(F src/app.py)" 2 1
  hcase "pin: enabled = False leaves the gate on" "$(hrepo '[handoff]\nenabled = "False"\n')" Write "$(F src/app.py)" 2 1
  t1="$(jq -r '.hooks.PreToolUse[].hooks[].command | select(contains("handoff-gate"))' "$ROOT/hooks/hooks.json")"
  [ "$t1" = 'bash -n "${CLAUDE_PLUGIN_ROOT}/hooks/handoff-gate.sh" 2>/dev/null || exit 0; bash "${CLAUDE_PLUGIN_ROOT}/hooks/handoff-gate.sh"' ]; ok "pin: hooks.json hand-off command string" $?
}
g_wscripts() {  # coordinator-hands-off F3.14 to F3.18: inline python and node scripts
  ho_setup
  local tb nl2 wr cmd body i t0 t1
  . "$ROOT/lib/write-targets.sh"
  tb="$(printf '\t')"; wr="write$tb"; nl2='
'
  ws() {  # command, wanted output; the command is the check name
    local g; g="$(write_targets /w "$1")"; n=$((n+1))
    if [ "$g" = "$2" ]; then echo "ok   wscripts: $1"; else echo "FAIL wscripts: $1: got [$g] want [$2]"; fail=1; fi
  }
  # F3.14 forms
  ws "python3 -c \"open('src/a.py','w').write('x')\"" "${wr}/w/src/a.py"
  ws "python -c \"open('src/a.py','w').write('x')\"" "${wr}/w/src/a.py"
  ws "/usr/bin/python3.12 -c \"open('src/a.py','w').write('x')\"" "${wr}/w/src/a.py"
  ws "env X=1 python3 -c \"open('src/a.py','w').write('x')\"" "${wr}/w/src/a.py"
  ws "sudo python3 -c \"open('src/a.py','w').write('x')\"" "${wr}/w/src/a.py"
  ws "node -e \"require('fs').writeFileSync('src/a.js','x')\"" "${wr}/w/src/a.js"
  ws "node --eval \"require('fs').appendFileSync('src/a.js','x')\"" "${wr}/w/src/a.js"
  ws "node18 -e \"fs.writeFile('src/a.js','x',cb)\"" "${wr}/w/src/a.js"
  ws "python3 - <<'EOF'${nl2}import sys${nl2}open('src/a.py','w').write('x')${nl2}EOF" "${wr}/w/src/a.py"
  ws "python3 - <<'EOF' 2>&1 | tail -3${nl2}open('src/a.py','w').write('x')${nl2}EOF" "${wr}/w/src/a.py"
  ws "python3 <<EOF${nl2}open('src/a.py','w')${nl2}EOF${nl2}echo done" "${wr}/w/src/a.py"
  ws "cd src && python3 -c \"open('a.py','w')\"" "${wr}/w/src/a.py"
  ws "python3 - <<'EOF' a b c d e f g h i j k l m n o p q r s t | tail -3${nl2}open('src/a.py','w')${nl2}EOF" "${wr}/w/src/a.py"
  ws "python3 -c \"s = 'it\\\\'s'; open('src/a.py','w')\"" "${wr}/w/src/a.py"
  ws "bash -c \"python3 -c \\\"open('src/a.py','w')\\\"\"" "${wr}/w/src/a.py"
  # F3.15 literal targets
  ws "python3 -c \"open('src/a.py','a')\"" "${wr}/w/src/a.py"
  ws "python3 -c \"open('src/a.py','x')\"" "${wr}/w/src/a.py"
  ws "python3 -c \"open('src/a.py','r+')\"" "${wr}/w/src/a.py"
  ws "python3 -c \"open('src/a.py','wb')\"" "${wr}/w/src/a.py"
  ws "python3 -c \"open('src/a.py', mode='w')\"" "${wr}/w/src/a.py"
  ws "python3 -c \"from pathlib import Path; Path('src/a.py').write_text('x')\"" "${wr}/w/src/a.py"
  ws "python3 -c \"Path('src/a.py').write_bytes(b'x')\"" "${wr}/w/src/a.py"
  ws "python3 -c \"Path('src/a.py').open('w')\"" "${wr}/w/src/a.py"
  ws "python3 -c \"p='src/a.py'; open(p,'w').write('x')\"" "${wr}/w/src/a.py"
  ws "python3 -c \"p = Path('src/a.py')${nl2}p.write_text('x')\"" "${wr}/w/src/a.py"
  ws "python3 -c \"p = Path('src/a.py')${nl2}p.open('w')\"" "${wr}/w/src/a.py"
  ws "node -e \"const p = 'src/a.js'; fs.writeFileSync(p, 'x')\"" "${wr}/w/src/a.js"
  ws "node -e \"fs.promises.writeFile('src/a.js', 'x')\"" "${wr}/w/src/a.js"
  ws "python3 -c \"open('/tmp/z','w')\"" "${wr}/tmp/z"
  ws "python3 -c \"open('~/z','w')\"" "${wr}/w/./~/z"
  # F3.16 no target: reads, computed paths, doubt, text that only looks like a write
  ws "python3 -c \"open('src/a.py').read()\"" ''
  ws "python3 -c \"open('src/a.py','r')\"" ''
  ws "python3 -c \"open('src/a.py','rb')\"" ''
  ws "python3 -c \"open('/tmp/o','w').write(open('src/a.py').read())\"" "${wr}/tmp/o"
  ws "python3 -c \"import os; open(os.path.join('src','a.py'),'w')\"" ''
  ws "python3 -c \"open(f'src/{x}.py','w')\"" ''
  ws "python3 -c \"open('src/%s.py' % x,'w')\"" ''
  ws "python3 -c \"import sys; open(sys.argv[1],'w')\"" ''
  ws "python3 -c \"for p in ['src/a.py']: open(p,'w')\"" ''
  ws "python3 -c \"p='src/a.py'${nl2}p='src/b.py'${nl2}open(p,'w')\"" ''
  ws "python3 -c \"p='src/a.py' + x; open(p,'w')\"" ''
  ws "python3 -c \"open(p,'w')\"" ''
  ws "python3 -c \"# open('src/a.py','w')${nl2}print(1)\"" ''
  ws "python3 -c \"print(\\\"open('src/a.py','w')\\\")\"" ''
  ws "python3 -c \"s = '''${nl2}open('src/a.py','w')${nl2}'''\"" ''
  ws "python3 -c \"open('a\\\\n','w')\"" ''
  ws "node -e \"fs.writeFileSync(path.join('src','a.js'),'x')\"" ''
  ws "node -e \"fs.writeFileSync(\\\`src/\\\${x}.js\\\`,'x')\"" ''
  ws "node -e \"// fs.writeFileSync('src/a.js','x')${nl2}1\"" ''
  ws "node -e \"console.log(fs.readFileSync('src/a.js'))\"" ''
  ws "python3 fix.py" ''
  ws "python3 -m json.tool src/a.json" ''
  ws "python3 --version" ''
  ws "echo \"open('src/a.py','w')\"" ''
  ws "cat <<'EOF'${nl2}open('src/a.py','w')${nl2}EOF" ''
  ws "python3 script.py <<'EOF'${nl2}open('src/a.py','w')${nl2}EOF" ''
  # F3.16 a script that changes directory: relative literals are no targets, absolute ones are
  ws "python3 -c \"import os; os.chdir('/tmp'); open('src/a.py','w')\"" ''
  ws "python3 - <<'EOF'${nl2}import os, tempfile${nl2}with tempfile.TemporaryDirectory() as d:${nl2}    os.chdir(d)${nl2}    open('src/a.py','w')${nl2}EOF" ''
  ws "python3 -c \"import contextlib; contextlib.chdir('/tmp'); open('src/a.py','w')\"" ''
  ws "node -e \"process.chdir('/tmp'); fs.writeFileSync('src/a.js','x')\"" ''
  ws "python3 -c \"import os; os.chdir('/tmp'); open('/w/src/a.py','w')\"" "${wr}/w/src/a.py"
  ws "python3 -c \"import os; os.chdir('/tmp'); p='src/a.py'; Path(p).write_text('x')\"" ''
  ws "python3 -c \"# os.chdir('/tmp')${nl2}open('src/a.py','w')\"" "${wr}/w/src/a.py"
  ws "python3 -c \"print(\\\"os.chdir('/tmp')\\\"); open('src/a.py','w')\"" "${wr}/w/src/a.py"
  # F3.16 a name bound again in any way is no literal
  ws "python3 -c \"p='src/a.py'${nl2}(p, q) = ('/tmp/a', 2)${nl2}open(p,'w')\"" ''
  ws "python3 -c \"p='src/a.py'${nl2}p, q = '/tmp/a', 2${nl2}open(p,'w')\"" ''
  ws "python3 -c \"p='src/a.py'${nl2}q, p = 2, '/tmp/a'${nl2}open(p,'w')\"" ''
  ws "python3 -c \"p='src/a.py'${nl2}[p, q] = ['/tmp/a', 2]${nl2}open(p,'w')\"" ''
  ws "python3 -c \"p='src/a.py'${nl2}*p, q = ['/tmp/a', 2]${nl2}open(p,'w')\"" ''
  ws "python3 -c \"p='src/a.py'${nl2}(p := '/tmp/a')${nl2}open(p,'w')\"" ''
  ws "python3 -c \"p='src/a.py'${nl2}for p in ['/tmp/a']: open(p,'w')\"" ''
  ws "python3 -c \"p='src/a.py'${nl2}for q, p in z: open(p,'w')\"" ''
  ws "python3 -c \"p='src/a.py'${nl2}with f() as p: open(p,'w')\"" ''
  ws "python3 -c \"p='src/a.py'${nl2}with f() as (q, p): open(p,'w')\"" ''
  ws "python3 -c \"p='src/a.py'${nl2}import tmp as p${nl2}open(p,'w')\"" ''
  ws "python3 -c \"p='src/a.py'${nl2}from tmp import p${nl2}open(p,'w')\"" ''
  ws "python3 -c \"p='src/a.py'${nl2}def f(p): open(p,'w')\"" ''
  ws "python3 -c \"p='src/a.py'${nl2}def p(): pass${nl2}open(p,'w')\"" ''
  ws "python3 -c \"p='src/a.py'${nl2}f = lambda p: open(p,'w')\"" ''
  ws "node -e \"let p = 'src/a.js'; ({p} = o); fs.writeFileSync(p,'x')\"" ''
  ws "node -e \"let p = 'src/a.js'; [p] = o; fs.writeFileSync(p,'x')\"" ''
  ws "node -e \"let p = 'src/a.js'; [q, p] = o; fs.writeFileSync(p,'x')\"" ''
  ws "node -e \"var p = 'src/a.js'; var {p} = o; fs.writeFileSync(p,'x')\"" ''
  ws "node -e \"let p = 'src/a.js'; for (const p of xs) fs.writeFileSync(p,'x')\"" ''
  ws "node -e \"let p = 'src/a.js'; function f(p) { fs.writeFileSync(p,'x') }\"" ''
  ws "node -e \"let p = 'src/a.js'; xs.forEach((p) => fs.writeFileSync(p,'x'))\"" ''
  ws "node -e \"let p = 'src/a.js'; try { f() } catch (p) { fs.writeFileSync(p,'x') }\"" ''
  ws "node -e \"let p = 'src/a.js'; import {x as p} from 'm'; fs.writeFileSync(p,'x')\"" ''
  ws "python3 -c \"import re,io${nl2}p='src/a.py'${nl2}open(p,'w')\"" "${wr}/w/src/a.py"
  ws "python3 -c \"for a in x: pass${nl2}p='src/a.py'${nl2}open(p,'w')\"" "${wr}/w/src/a.py"
  # a call that only passes the name, or keyword arguments, is no rebinding
  ws "python3 -c \"p='src/a.py'${nl2}s = f(p, x=1)${nl2}with open(p, mode='w') as g: pass\"" "${wr}/w/src/a.py"
  ws "python3 -c \"p='src/a.py'${nl2}print(p, end='')${nl2}open(p,'w')\"" "${wr}/w/src/a.py"
  # F3.17 through the gate: the same judgement as any other target
  fb "F3.17 python3 -c into the tree" "$r1" "python3 -c \"open('src/app.py','w').write('x')\"" 2
  fb "F3.17 python3 heredoc into the tree" "$r1" "python3 - <<'EOF'${nl2}open('src/app.py','w').write('x')${nl2}EOF" 2
  fb "F3.17 node -e into the tree" "$r1" "node -e \"require('fs').writeFileSync('src/app.js','x')\"" 2
  fb "F3.17 python3 writes /tmp" "$r1" "python3 -c \"open('/tmp/out.txt','w')\"" 0
  fb "F3.17 python3 reads the tree, writes /tmp" "$r1" "python3 -c \"open('/tmp/o','w').write(open('src/app.py').read())\"" 0
  fb "F3.17 python3 STATE.md is on the allow-list" "$r1" "python3 -c \"open('STATE.md','w')\"" 0
  fb "F3.17 python3 harness.toml is protected" "$r6" "python3 -c \"open('harness.toml','w')\"" 2
  fb "F3.17 python3 inside .git" "$r1" "python3 -c \"open('.git/info/exclude','a')\"" 0
  fb "F3.17 python3 after cd src" "$r1" "cd src && python3 -c \"open('a.py','w')\"" 2
  fb "F3.17 python3 after cd /tmp" "$r1" "cd /tmp && python3 -c \"open('a.py','w')\"" 0
  fb "F3.17 a worker writes through python3" "$r1" "python3 -c \"open('src/app.py','w')\"" 0 a1 coder
  FBNAME=drafter FBNOT=coder fb "F3.17 python3 into docs/designs" "$r1" "python3 -c \"open('docs/designs/x.md','w')\"" 2
  # F3.18 a long heredoc stays fast
  body=""; for i in $(seq 1 480); do body="$body    rows.append({'name': name, 'value': compute(x, 3)})  # add a row${nl2}"; done
  cmd="python3 - <<'EOF'${nl2}${body}open('src/z.py','w')${nl2}EOF"
  t0=$(date +%s); body="$(write_targets /w "$cmd")"; t1=$(date +%s)
  [ "$body" = "${wr}/w/src/z.py" ]; ok "wscripts: F3.18 a 50k heredoc still finds its target" $?
  [ $((t1 - t0)) -le 3 ]; ok "wscripts: F3.18 a 50k heredoc takes 3 s at most" $?
}
g_wtargets() {  # coordinator-hands-off F3: lib/write-targets.sh parser
  local vb va tb wr rv nl2 err d got lw
  vb="$(compgen -v)"
  . "$ROOT/lib/write-targets.sh"
  va="$(compgen -v)"
  [ "$vb" = "$va" ]; ok "wtargets: sourcing defines no variables" $?
  tb="$(printf '\t')"; wr="write$tb"; rv="remove$tb"; nl2='
'
  wt() {  # command, wanted output, [cwd]: the command is the check name
    local g; g="$(write_targets "${3-/w}" "$1")"; n=$((n+1))
    if [ "$g" = "$2" ]; then echo "ok   wtargets: $1"; else echo "FAIL wtargets: $1: got [$g] want [$2]"; fail=1; fi
  }
  got="$(bash "$ROOT/lib/write-targets.sh" /w 'echo x > a')"; [ "$got" = "${wr}/w/a" ]; ok "wtargets: CLI form prints the target" $?
  err="$(for c in 'echo "unterminated' 'cat <<EOF' '>' "echo 'abc" 'echo $(' '))((' 'echo `x'; do write_targets /w "$c" 2>&1 >/dev/null; done)"
  [ -z "$err" ]; ok "wtargets: garbage input prints nothing on stderr" $?
  write_targets /w '>' >/dev/null; ok "wtargets: returns 0 on garbage" $?
  wt 'echo ok > a; echo "x' "${wr}/w/a"
  wt 'echo x > "a' ''
  # F3.1
  wt "sed -i 's/a/b/' src/app.py" "${wr}/w/src/app.py"
  wt "sed -i '' 's/a/b/' src/app.py" "${wr}/w/src/app.py"
  wt "perl -pi -e 's/a/b/' src/app.py" "${wr}/w/src/app.py"
  wt "sed -n '1,5p' src/app.py" ''
  wt "sed 's/a/b/' f" ''
  # F3.2
  wt 'echo x > src/out.txt' "${wr}/w/src/out.txt"
  wt 'echo x >> src/out.txt' "${wr}/w/src/out.txt"
  wt 'echo x > /dev/null' ''
  wt 'make 2>&1 > /dev/null' ''
  wt 'echo x > /tmp/out.txt' "${wr}/tmp/out.txt"
  # F3.3
  wt 'echo x | tee src/out.txt' "${wr}/w/src/out.txt"
  wt 'tee -a src/out.txt < in.txt' "${wr}/w/src/out.txt"
  wt 'tee /tmp/out.txt' "${wr}/tmp/out.txt"
  wt 'tee -- -a b' "${wr}/w/-a${nl2}${wr}/w/b"
  # F3.4
  wt 'cp /tmp/a.py src/app.py' "${wr}/w/src/app.py"
  wt 'mv /tmp/a.py src/app.py' "${rv}/tmp/a.py${nl2}${wr}/w/src/app.py"
  wt 'cp src/app.py /tmp/app.py' "${wr}/tmp/app.py"
  # F3.5
  wt 'echo x > STATE.md' "${wr}/w/STATE.md"
  # F3.6
  wt 'git commit -m "a > b"' ''
  wt 'git merge feature' ''
  wt 'git stash' ''
  wt 'git checkout main' ''
  wt 'echo "a > b"' ''
  # F3.7
  wt 'python3 fix.py' ''
  wt 'git apply fix.patch' ''
  wt 'f=src/app.py; echo x > $f' ''
  # F3.10
  wt 'cd src && echo x > out.txt' "${wr}/w/src/out.txt"
  wt 'cd /tmp && echo x > out.txt' "${wr}/tmp/out.txt"
  wt 'echo a & echo b > c' "${wr}/w/c"
  wt 'make 2>&1 && echo x > d' "${wr}/w/d"
  wt 'false || echo x > d' "${wr}/w/d"
  wt 'echo a | cat > d' "${wr}/w/d"
  wt 'echo a |& cat > d' "${wr}/w/d"
  # F3.11
  wt 'make 2> src/err.log' "${wr}/w/src/err.log"
  wt 'make &> src/all.log' "${wr}/w/src/all.log"
  wt 'echo x >| src/out.txt' "${wr}/w/src/out.txt"
  wt 'make 2>&1' ''
  wt 'make 2> /dev/null' ''
  # F3.12
  wt 'git log > src/x.txt' "${wr}/w/src/x.txt"
  wt 'git log' ''
  # F3.13
  wt 'rm harness.toml' "${rv}/w/harness.toml"
  wt 'mv harness.toml /tmp/x' "${rv}/w/harness.toml${nl2}${wr}/tmp/x"
  wt 'mv /tmp/x harness.toml' "${rv}/tmp/x${nl2}${wr}/w/harness.toml"
  wt 'rm /abs/home/harness/w.toml' "${rv}/abs/home/harness/w.toml"
  wt 'rm src/app.py' "${rv}/w/src/app.py"
  # redirect forms
  wt 'echo x >out' "${wr}/w/out"
  wt 'make 2>err' "${wr}/w/err"
  wt 'make &>>all' "${wr}/w/all"
  wt 'make >&file' "${wr}/w/file"
  wt 'make >&2' ''
  wt 'make 2>&-' ''
  wt 'make >&-' ''
  wt 'echo 2 > f' "${wr}/w/f"
  wt 'echo x > "my file.txt"' "${wr}/w/my file.txt"
  wt 'echo x > ~/y' "${wr}$HOME/y"
  wt 'echo x > a.*' "${wr}/w/a.*"
  # quotes
  wt "echo 'a > b'" ''
  wt 'echo a\>b' ''
  wt 'echo "a \" > b"' ''
  wt 'echo "a" > "b c"' "${wr}/w/b c"
  wt 'echo x # > f' ''
  # substitutions are opaque
  wt 'echo $(echo x > a) > b' "${wr}/w/b"
  wt 'echo `echo x > a` > b' "${wr}/w/b"
  wt 'echo "$(echo x > a)" > b' "${wr}/w/b"
  wt 'echo $(echo ")" > a) > b' "${wr}/w/b"
  # heredocs and here-strings
  wt "cat > f <<'EOF'${nl2}echo y > z${nl2}EOF" "${wr}/w/f"
  wt "cat <<\"EOF\" > f${nl2}x > y${nl2}EOF${nl2}echo a > after" "${wr}/w/f${nl2}${wr}/w/after"
  wt "cat <<-EOF > f${nl2}${tb}body > x${nl2}${tb}EOF${nl2}echo z > after" "${wr}/w/f${nl2}${wr}/w/after"
  wt "cat <<EOF > f${nl2}echo y > z" "${wr}/w/f"
  wt 'cat <<< "a > b"' ''
  wt 'cat < in.txt' ''
  wt "echo a${nl2}echo b > c" "${wr}/w/c"
  # leading words
  wt 'sudo sed -i s/a/b/ f' "${wr}/w/f"
  wt 'A=1 B=2 sed -i s/a/b/ f' "${wr}/w/f"
  wt '/usr/bin/sed -i s/a/b/ f' "${wr}/w/f"
  wt 'gsed -i s/a/b/ f' "${wr}/w/f"
  wt 'env A=1 nohup time rm f' "${rv}/w/f"
  wt '{ rm f; }' "${rv}/w/f"
  wt '(cd src && echo x > out.txt)' "${wr}/w/src/out.txt"
  # sed and perl
  wt 'sed -Ei s/a/b/ f' "${wr}/w/f"
  wt 'sed -ni p f' "${wr}/w/f"
  wt 'sed -i.bak -e s/a/b/ -e s/c/d/ a b' "${wr}/w/a${nl2}${wr}/w/b"
  wt 'sed --in-place=.bak s/x/y/ f' "${wr}/w/f"
  wt 'sed --in-place s/x/y/ f' "${wr}/w/f"
  wt 'sed -i -f script.sed f' "${wr}/w/f"
  wt 'sed -i s/x/y/ a b' "${wr}/w/a${nl2}${wr}/w/b"
  wt 'perl -i.bak -pe s/a/b/ f' "${wr}/w/f"
  wt 'perl -pi.bak -e s/a/b/ f' "${wr}/w/f"
  wt 'perl -i script.pl f' "${wr}/w/f"
  wt 'perl -ne print f' ''
  wt 'perl -Mstrict -e 1 f' ''
  wt 'perl -e "print 1" > x' "${wr}/w/x"
  # cp and mv
  wt 'cp -r a b dir/' "${wr}/w/dir/a${nl2}${wr}/w/dir/b"
  wt 'cp a b dir' "${wr}/w/dir/a${nl2}${wr}/w/dir/b"
  wt 'rm a 2>/dev/null' "${rv}/w/a"
  wt 'cp -t dir a b' "${wr}/w/dir/a${nl2}${wr}/w/dir/b"
  wt 'cp --target-directory=dir /x/a' "${wr}/w/dir/a"
  wt 'mv -t dir a b' "${rv}/w/a${nl2}${rv}/w/b${nl2}${wr}/w/dir/a${nl2}${wr}/w/dir/b"
  d="$(mktemp -d "$fresh/wt.XXXXXX")"; mkdir "$d/sub"
  wt 'cp a.txt sub' "${wr}$d/sub/a.txt" "$d"
  wt 'cp a.txt b.txt' "${wr}$d/b.txt" "$d"
  wt "cp /tmp/a.txt $d/sub" "${wr}$d/sub/a.txt"
  wt 'mv a.txt sub' "${rv}$d/a.txt${nl2}${wr}$d/sub/a.txt" "$d"
  # rm
  wt 'rm -rf -- a -b' "${rv}/w/a${nl2}${rv}/w/-b"
  wt 'rm -r a b' "${rv}/w/a${nl2}${rv}/w/b"
  # cd and unresolvable words
  wt 'cd "$X" && echo x > rel' ''
  wt 'cd "$X" && echo x > /tmp/abs' "${wr}/tmp/abs"
  wt 'cd && echo x > y' "${wr}$HOME/y"
  wt 'cd ~ && echo x > y' "${wr}$HOME/y"
  wt 'cd - && echo x > y' "${wr}/w/y"
  wt 'cd -P src && echo x > y' "${wr}/w/src/y"
  wt 'cd .. && echo x > y' "${wr}/w/../y"
  wt 'cd a; cd b; echo x > y' "${wr}/w/a/b/y"
  wt 'echo x > $f' ''
  wt 'echo x > "$f"' ''
  wt "echo x > '\$f'" "${wr}/w/\$f"
  wt 'echo x > `pwd`/f' ''
  wt 'rm $f a' "${rv}/w/a"
  wt 'cp $f dir/' ''
  wt 'sed -i s/a/b/ "$f" g' "${wr}/w/g"
  # F3 review fixes
  wt 'if x; then sed -i s/a/b/ f; fi' "${wr}/w/f"
  wt 'for x in a; do rm f; done' "${rv}/w/f"
  wt 'while true; do echo x > o; done' "${wr}/w/o"
  wt 'if grep -q a f; then echo ok; else tee g < f; fi' "${wr}/w/g"
  wt 'fi; done; esac' ''
  wt 'bash -c "echo x > f"' "${wr}/w/f"
  wt 'sh -c "sed -i s/a/b/ f"' "${wr}/w/f"
  wt 'sudo dash -c "rm f"' "${rv}/w/f"
  wt 'zsh -ec "rm f"' "${rv}/w/f"
  wt "bash -lc 'cd src && echo x > o'" "${wr}/w/src/o"
  wt 'eval "rm harness.toml"' "${rv}/w/harness.toml"
  wt "bash -c \"bash -c \\\"bash -c 'echo x > deep'\\\"\"" ''
  wt 'bash script.sh > log' "${wr}/w/log"
  wt 'sudo -u root tee f' "${wr}/w/f"
  wt 'env -i sed -i s/a/b/ f' "${wr}/w/f"
  wt 'sudo -E -u root sed -i s/a/b/ f' "${wr}/w/f"
  wt 'env -u PATH A=1 rm x' "${rv}/w/x"
  wt 'env -C /tmp rm x' "${rv}/tmp/x"
  wt '(cd /tmp && true); echo x > out' "${wr}/w/out"
  wt '(cd src && echo a > in1); echo b > in2' "${wr}/w/src/in1${nl2}${wr}/w/in2"
  wt '{ cd src; echo x > o; }' "${wr}/w/src/o"
  wt '( (cd a) ; echo x > b )' "${wr}/w/b"
  wt "echo x > \"STATE.md${nl2}b\"" ''
  wt "sed -i \\${nl2} s/a/b/ f" "${wr}/w/f"
  wt "echo x \\${nl2}> f" "${wr}/w/f"
  wt 'tee >(gzip > z) f' "${wr}/w/f"
  wt 'echo x > f' '' ''
  wt 'echo x > /tmp/f' "${wr}/tmp/f" ''
  wt 'cp -T a b' "${wr}/w/b"
  wt 'cp -T a /tmp' "${wr}/tmp"
  wt "echo x > \"a\\${nl2}b\"" "${wr}/w/ab"
  # review round 2
  wt '/usr/bin/env tee f' "${wr}/w/f"
  wt '/usr/bin/sudo /bin/tee f' "${wr}/w/f"
  wt 'time -p rm x' "${rv}/w/x"
  wt 'env -C /repo tee harness.toml' "${wr}/repo/harness.toml"
  wt 'env --chdir=/repo tee f' "${wr}/repo/f"
  wt 'env --chdir /repo tee f' "${wr}/repo/f"
  wt 'env -C/repo tee f' "${wr}/repo/f"
  wt 'env -C sub tee f; tee g' "${wr}/w/sub/f${nl2}${wr}/w/g"
  wt 'sudo -D /tmp rm x' "${rv}/tmp/x"
  wt 'env -C "$D" tee f' ''
  wt 'eval "cd s"; tee f' "${wr}/w/s/f"
  wt 'bash -c "cd s"; tee f' "${wr}/w/f"
  lw="$(printf 'a%.0s' $(seq 1 10000))"
  got="$(write_targets /w "echo $lw > f")"; [ "$got" = "${wr}/w/f" ]; ok "wtargets: a 10000-character command still parses" $?
  lw="$(printf 'a%.0s' $(seq 1 100001))"
  got="$(write_targets /w "echo $lw > f")"; [ -z "$got" ]; ok "wtargets: a command over 100000 characters gives no targets" $?
  wt 'echo x > café.txt' "${wr}/w/café.txt"
  ( unset LC_ALL; write_targets /w 'echo x > f' >/dev/null; [ -z "${LC_ALL+x}" ] ); ok "wtargets: LC_ALL does not leak" $?
}
g_descr() {  # the hosted Claude app rejects a skill or agent description that contains < or >
  local f bad=0
  for f in "$ROOT"/skills/*/SKILL.md "$ROOT"/agents/*.md; do
    grep -m1 '^description:' "$f" | grep -q '[<>]' && { echo "     has < or >: ${f#$ROOT/}"; bad=1; }
  done
  ok "plugin: no skill or agent description contains < or >" $bad
}
g_measure() {  # dev/measure-tokens.sh: dedupe by message id, sidechain split, date window
  local d="$TROOT/mt" out p="$TROOT/mt/proj"
  mkdir -p "$p/aaa/subagents" "$p/bbb" "$p/ccc"
  a() {  # sidechain, id, model, in, cache-write, cache-read, out, tool_use id (empty for none), tool name, timestamp
    jq -nc --argjson sc "$1" --arg id "$2" --arg m "$3" --argjson u "[$4,$5,$6,$7]" --arg t "$8" --arg n "$9" --arg ts "${10}" \
      '{type:"assistant",isSidechain:$sc,timestamp:$ts,message:{id:$id,model:$m,usage:{input_tokens:$u[0],cache_creation_input_tokens:$u[1],cache_read_input_tokens:$u[2],output_tokens:$u[3]},
        content:[if $t == "" then {type:"text",text:"x"} else {type:"tool_use",id:$t,name:$n,input:{}} end]}}'
  }
  # session aaa (in window): m1 is written as two lines, 100 tokens, one Agent and one Bash call; m2 is 10 tokens
  { a false m1 opus 10 20 30 40 t1 Agent 2026-11-10T08:00:00Z; a false m1 opus 10 20 30 40 t2 Bash 2026-11-10T08:00:01Z
    a false m2 opus 1 2 3 4 "" "" 2026-11-10T08:00:02Z
    a true  s1 sonnet 5 0 0 5 t3 Bash 2026-11-10T08:00:03Z; } > "$p/aaa.jsonl"        # sidechain line inside the main file: 10 tokens
  { a true w1 sonnet 100 0 0 50 t4 Read 2026-11-10T08:00:04Z; a true w1 sonnet 100 0 0 50 "" "" 2026-11-10T08:00:05Z; } > "$p/aaa/subagents/agent-x.jsonl"   # 150 tokens, counted once
  a false m3 opus 1000 0 0 0 "" "" 2026-11-12T08:00:00Z > "$p/bbb.jsonl"             # in window: 1000 tokens
  a false m4 opus 99999 0 0 0 "" "" 2026-12-20T08:00:00Z > "$p/ccc.jsonl"            # outside the window
  out="$(bash "$ROOT/dev/measure-tokens.sh" --raw 2026-11-09 2026-12-06 "$p" | tr -s ' ')"
  case "$out" in *"sessions 2 | tool calls main 2, workers 2 | worker dispatches 1 |"*) ok "measure: window keeps 2 sessions, tool calls and dispatches counted once" 0 ;; *) ok "measure: window keeps 2 sessions, tool calls and dispatches counted once" 1; echo "$out" ;; esac
  case "$out" in *"main * 2 |"*"| 555 / 1110 |"*) ok "measure: message id counted once (main 110 + 1000, median 555)" 0 ;; *) ok "measure: message id counted once (main 110 + 1000, median 555)" 1; echo "$out" ;; esac
  case "$out" in *"work * 1 |"*"| 80 / 160 |"*) ok "measure: sidechain split (workers 10 + 150, from main file and subagents folder)" 0 ;; *) ok "measure: sidechain split (workers 10 + 150, from main file and subagents folder)" 1; echo "$out" ;; esac
  out="$(bash "$ROOT/dev/measure-tokens.sh" --raw 2026-12-01 2026-12-31 "$p" | tr -s ' ')"
  case "$out" in *"sessions 1 |"*"main * 1 |"*"| 99999 / 99999 |"*) ok "measure: other window keeps only the later session" 0 ;; *) ok "measure: other window keeps only the later session" 1; echo "$out" ;; esac
}
cdfix() {  # fixture of the commit directory groups: A green, B and S red, U no config, in a fresh HOME
  h="$(mktemp -d "$fresh/hcd.XXXXXX")"; mkdir -p "$h/proj"
  A="$h/proj/a"; B="$h/proj/b"; S="$h/proj/b sp"; U="$h/proj/u"   # A green suite, B and S red suite, U no config
  for x in "$A" "$B" "$S" "$U"; do mkdir -p "$x"; git -C "$x" init -q; done
  printf '[test]\nunit = "true"\n[security]\nsecrets = "true"\n' > "$A/harness.toml"
  for x in "$B" "$S"; do printf '[test]\nunit = "false"\n[security]\nsecrets = "true"\n' > "$x/harness.toml"; done
  R="$h/proj/r"; R2="$h/proj/r2"
  for x in "$R" "$R2"; do mkdir -p "$x/sub"; git -C "$x" init -q; printf '[test]\nunit = "test -f marker.txt"\n[security]\nsecrets = "test -f marker.txt"\n' > "$x/harness.toml"; echo ok > "$x/marker.txt"; done
  cc() { HOME="$h" check "commit dir: $1" "$2" "$C" "$(bash_cmd "$3" "$4")"; }
}
g_commitcd() {  # the commit gate checks the repo the commit really happens in
  local h A B S U R R2 x rc m
  cdfix
  cc "tilde cd with ;, from the green repo, lands in the red one" 2 'cd ~/proj/b; git commit -m x' "$A"
  cc "tilde cd with &&" 2 'cd ~/proj/b && git add f && git commit -m x' "$A"
  cc "reverse: red cwd, cd to the green repo passes" 0 'cd ~/proj/a && git commit -m x' "$B"
  cc "\$HOME in cd" 2 'cd $HOME/proj/b && git commit -m x' "$A"
  cc "\${HOME} in cd" 2 'cd ${HOME}/proj/b && git commit -m x' "$A"
  cc "double quoted dir with a space" 2 "cd \"\$HOME/proj/b sp\" && git commit -m x" "$A"
  cc "single quoted dir with a space" 2 "cd '$S' && git commit -m x" "$A"
  cc "escaped space in a dir" 2 'cd ~/proj/b\ sp && git commit -m x' "$A"
  cc "-C with tilde" 2 'git -C ~/proj/b commit -m x' "$A"
  cc "-C with \$HOME" 2 'git -C $HOME/proj/b commit -m x' "$A"
  cc "-C double quoted with a space" 2 "git -C \"\$HOME/proj/b sp\" commit -m x" "$A"
  cc "-C single quoted with a space" 2 "git -C '$S' commit -m x" "$A"
  cc "-C reverse passes" 0 'git -C ~/proj/a commit -m x' "$B"
  cc "two -C options in a row" 2 'git -C ~/proj -C b commit -m x' "$A"
  cc "two -C options, the last one wins" 0 'git -C ~/proj/b -C ../a commit -m x' "$B"
  cc "-C after a cd, relative to it" 2 'cd ~/proj && git -C b commit -m x' "$A"
  cc "two cd segments, relative one after the other" 2 'cd ~/proj; cd b && git commit -m x' "$A"
  cc "three cd segments with .." 2 'cd ~/proj/a && cd .. && cd b && git commit -m x' "$A"
  cc "cd segments split by a newline" 2 $'cd ~/proj\ncd b\ngit commit -m x' "$A"
  cc "a later cd back to the green repo passes" 0 'cd ~/proj/b && cd ../a && git commit -m x' "$B"
  cc "cd with no argument goes home, which has no config" 0 'cd && git commit -m x' "$B"
  cc "cd -- with no dir goes home" 0 'cd -- && git commit -m x' "$B"
  cc "cd -- before a dir" 2 'cd -- ~/proj/b && git commit -m x' "$A"
  cc "subshell with cd" 2 '(cd ~/proj/b && git commit -m x)' "$A"
  cc "a subshell that ended leaves the directory alone" 0 '(cd ~/proj/b); git commit -m x' "$A"
  cc "cd inside bash -c" 2 'bash -c "cd ~/proj/b && git commit -m x"' "$A"
  cc "cd in a pipeline stage does not move the commit" 0 'cd ~/proj/b | cat; git commit -m x' "$A"
}
g_commitcd2() {  # the commit gate checks the repo the commit really happens in
  local h A B S U R R2 x rc m
  cdfix
  # not resolvable: deny when a gated repo is among the candidates, naming the step
  cc "variable in cd, gated cwd, denied" 2 'cd $d && git commit -m x' "$A"
  cc "command substitution in cd, gated cwd, denied" 2 'cd $(echo b) && git commit -m x' "$A"
  cc "pushd, gated cwd, denied" 2 'pushd ~/proj/b && git commit -m x' "$A"
  cc "cd to a missing dir, gated cwd, denied" 2 'cd ~/proj/none && git commit -m x' "$A"
  cc "-C with a variable, gated cwd, denied" 2 'git -C $d commit -m x' "$A"
  cc "unresolved, then an absolute cd, resolves again" 0 "cd \$d; cd $A && git commit -m x" "$B"
  cc "variable in cd, no config anywhere, passes" 0 'cd $d && git commit -m x' "$U"
  cc "plain resolvable dir without config passes" 0 'cd ~/proj/u && git commit -m x' "$U"
  cc "from a session without config, cd into the red repo denied" 2 'cd ~/proj/b && git commit -m x' "$U"
  cc "mkdir, cd, git init, commit passes from a gated cwd" 0 'mkdir newx && cd newx && git init -q && git commit -m x' "$A"
  cc "cd into a dir made by the chain, no git init, lands in the red repo around it" 2 'mkdir newy && cd newy && git commit -m x' "$B"
  cc "the same from the green repo passes" 0 'mkdir newy && cd newy && git commit -m x' "$A"
  cc "mkdir, cd, commit from a session without config passes" 0 'mkdir newz && cd newz && git commit -m x' "$U"
  # not simple: the cd may not have run, so every gated repo named before the commit is checked
  cc "false && cd green; commit, from the red repo" 2 'false && cd ~/proj/a; git commit -m x' "$B"
  cc "if false; then cd green; fi; commit, from the red repo" 2 'if false; then cd ~/proj/a; fi; git commit -m x' "$B"
  cc "eval of a cd, from the red repo" 2 'eval "cd ~/proj/a"; git commit -m x' "$B"
  cc "leading redirect before cd, from the red repo" 2 '>/dev/null cd ~/proj/a; git commit -m x' "$B"
  cc "leading assignment before cd, from the red repo" 2 'x=1 cd ~/proj/a; git commit -m x' "$B"
  cc "cd as the last stage of a pipeline, from the red repo" 2 'true | cd ~/proj/a; git commit -m x' "$B"
  cc "cd behind ||, to the red repo, from the green one" 2 'false || cd ~/proj/b; git commit -m x' "$A"
  cc "cd then || exit stays exact: red cwd, green target" 0 'cd ~/proj/a || exit 1; git commit -m x' "$B"
  cc "cd after a plain command in a && chain stays exact (red target)" 2 'git add f && cd ~/proj/b && git commit -m x' "$A"
  cc "cd after a plain command in a && chain stays exact (green target)" 0 'git add f && cd ~/proj/a && git commit -m x' "$B"
  cc "a missing dir, git init, commit: gated against the red start repo" 2 'cd ~/proj/missing; git init -q; git commit -m x' "$B"
  cc "the same from the green repo is unresolved, denied" 2 'cd ~/proj/missing; git init -q; git commit -m x' "$A"
}
g_commitcd3() {  # the commit gate checks the repo the commit really happens in
  local h A B S U R R2 x rc m
  cdfix
  # literal assignments
  cc "VAR=\$HOME/x then cd \$VAR, from no config" 2 'd=$HOME/proj/b; cd $d && git commit -m x' "$U"
  cc "VAR=\$HOME/x then cd \$VAR, from the green repo" 2 'd=$HOME/proj/b; cd $d && git commit -m x' "$A"
  cc "VAR=~/x then cd \"\$VAR\", green target from the red repo" 0 'd=~/proj/a; cd "$d" && git commit -m x' "$B"
  cc "VAR=/abs then cd \${VAR}/sub" 2 "d=$h/proj; cd \${d}/b && git commit -m x" "$U"
  cc "VAR in -C" 2 'd=~/proj/b; git -C $d commit -m x' "$U"
  cc "assigned twice is unresolved: gated cwd denies" 2 'd=~/proj/a; d=~/proj/b; cd $d && git commit -m x' "$A"
  cc "assigned twice is unresolved: no config anywhere passes" 0 'd=~/proj/a; d=~/proj/b; cd $d && git commit -m x' "$U"
  cc "computed assignment is unresolved" 2 'd=$(echo b); cd ~/proj/$d && git commit -m x' "$A"
  # several commits in one command
  cc "two commits in two repos, the red one second" 2 'cd ~/proj/a && git commit -m x; cd ~/proj/b && git commit -m y' "$U"
  cc "two commits in two repos, the red one first" 2 'cd ~/proj/b && git commit -m x; cd ~/proj/a && git commit -m y' "$U"
  cc "two commits in two green or free repos pass" 0 'cd ~/proj/a && git commit -m x; cd ~/proj/u && git commit -m y' "$U"
  cc "--no-verify on the second commit denied" 2 'git commit -m x; git commit --no-verify -m y' "$A"
  cc "commit-tree as the second one denied" 2 'git commit -m x; git commit-tree HEAD^{tree}' "$A"
  m="$(bash_cmd 'cd ~/proj/a && git commit -m x; cd ~/proj/b && git commit -m y' "$U" | (cd "$SBX" && HOME="$h" bash "$C" 2>&1 >/dev/null))"
  mcheck "commit dir: the denial names the repo" "$m" "$B" 'zz-nothing'
}
g_commitcd4() {  # the commit gate checks the repo the commit really happens in
  local h A B S U R R2 x rc m
  cdfix
  # variables and options that move git elsewhere
  cc "--git-dir of the red repo, from the green one" 2 "git --git-dir=$B/.git commit -m x" "$A"
  cc "GIT_DIR of the red repo, from the green one" 2 "GIT_DIR=$B/.git git commit -m x" "$A"
  cc "env -C to the red repo, from the green one" 2 'env -C ~/proj/b git commit -m x' "$A"
  cc "CDPATH with a relative cd" 2 'CDPATH=~/proj; cd b && git commit -m x' "$A"
  # text that only contains a commit
  cc "a message that mentions another git commit passes" 0 'git commit -m "split git commit in two"' "$A"
  cc "quoted text with a missing dir falls back to the start repo (green)" 0 'echo "cd /nonexistent/zz && git commit -m x"' "$A"
  cc "quoted text with a missing dir falls back to the start repo (red)" 2 'echo "cd /nonexistent/zz && git commit -m x"' "$B"
  # the suite and the scan run at the repo root, however deep the commit starts
  cc "suite at the root: commit from a subdirectory" 0 'git commit -m x' "$R/sub"
  cc "suite at the root: cd sub" 0 'cd ~/proj/r/sub && git commit -m x' "$A"
  cc "suite at the root: git -C sub" 0 'git -C ~/proj/r/sub commit -m x' "$A"
  cc "suite at the root, two repos, each at its own root" 0 'git -C ~/proj/r/sub commit -m x; git -C ~/proj/r2/sub commit -m y' "$A"
  rm "$R2/marker.txt"
  cc "suite at the root, red: commit from a subdirectory" 2 'git commit -m x' "$R2/sub"
  cc "suite at the root, red: cd sub" 2 'cd ~/proj/r2/sub && git commit -m x' "$A"
  cc "suite at the root, red: git -C sub" 2 'git -C ~/proj/r2/sub commit -m x' "$A"
  cc "suite at the root, two repos, the second is red" 2 'git -C ~/proj/r/sub commit -m x; git -C ~/proj/r2/sub commit -m y' "$A"
  m="$(bash_cmd 'cd $d && git commit -m x' "$A" | (cd "$SBX" && HOME="$h" bash "$C" 2>&1 >/dev/null))"
  mcheck "commit dir: the denial names the step" "$m" 'cd $d' 'zz-nothing'
  mcheck "commit dir: the denial gives the way out" "$m" 'git -C <absolute path> commit' 'zz-nothing'
  m="$(bash_cmd 'cd ~/proj/b && git commit -m x' "$A" | (cd "$SBX" && HOME="$h" bash "$C" 2>&1 >/dev/null))"
  mcheck "commit dir: a red suite in B is reported from A's cwd" "$m" 'unit suite is red' 'cannot'
}
run_group() {  # name: run the group in a subshell, output and counters to files
  ( n=0; fail=0; "$1"; echo "$n $fail" > "$OUT/$1.rc" ) > "$OUT/$1.out" 2>&1 &
}
OUT="$TROOT/out"; mkdir "$OUT"
groups="g_read1 g_read2 g_failopen g_budget g_budgetb1 g_budgetb2 g_budgetb3 g_budgetb4 g_session g_commit1 g_commit2 g_commit3 g_commit4 g_secret g_ask1 g_ask2 g_ask3 g_fast"
groups="$groups g_wscripts g_wtargets"   # coordinator-hands-off F3 parser, own line
groups="$groups g_agents"   # coordinator-hands-off group, own line
groups="$groups g_handoff1 g_handoff2 g_handoff3 g_handoff4 g_handoff5 g_handoff6 g_handoff7 g_config"   # coordinator-hands-off F2 and F3 end to end, split to run in parallel
groups="$groups g_descr"    # descriptions the hosted Claude app accepts
groups="$groups g_commitcd g_commitcd2 g_commitcd3 g_commitcd4"  # commit gate directory resolution
groups="$groups g_measure"  # dev/measure-tokens.sh
for g in $groups; do run_group $g; done
wait
total=0
for g in $groups; do
  cat "$OUT/$g.out"
  if [ -s "$OUT/$g.rc" ]; then read -r gn gf < "$OUT/$g.rc"; total=$((total+gn)); [ "$gf" = 0 ] || fail=1
  else echo "FAIL group $g did not finish"; fail=1; fi
done
rm -rf "$TROOT"
echo "$total checks"; exit $fail
