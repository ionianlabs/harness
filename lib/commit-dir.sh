#!/bin/bash
# Which directories can a `git commit` run in? Sourced by hooks/commit-gate.sh; defines functions only.
# The text before the commit is walked as a shell would, with a set of possible current directories
# (cg_cs) and the path work done lexically (bash `cd ..` is lexical too). Simple command: only literal
# cd segments joined by ; && or newline, literal -C options and plain ( ) subshells. The set then holds
# exactly one directory. A cd is exact when it surely ran if the commit runs: it starts a list item
# (start, ; or newline before it), or every connector from it to the commit is && (`git add x && cd B &&
# git commit`: no commit without the cd). A cd behind ||, after a && chain that a ; or newline cut off
# (`false && cd A; git commit`), in a pipeline (zsh runs the last stage in the current shell), in
# if/while/for/case/function bodies, in eval or source, behind a leading assignment or redirect, or with
# CDPATH, GIT_DIR, GIT_WORK_TREE, --git-dir, --work-tree or env -C around, makes the command not simple:
# the candidates are then the start directory plus every directory the command names before the commit.
# A directory that cannot be computed (another variable, command substitution, glob, pushd, cd -, a
# missing path) sets cg_unres: the caller denies only if a gated repo is among the known candidates.
# Documented gaps: a cd hidden in a script, alias or function defined elsewhere; CDPATH, GIT_DIR and
# friends set outside the command; variables set outside the command.
# Literal assignments (VAR=/abs, VAR=~/x, VAR=$HOME/x) assigned once earlier in the command resolve.
# Why not lib/write-targets.sh: it reports only write targets and treats every variable as unknown.
# Bash 3.2 safe.

_cg_nl=$'\n'

_cg_has() { case "${!1}" in *"$_cg_nl$2$_cg_nl"*) return 0 ;; esac; return 1; }
_cg_put() {  # list name, value: add to a newline separated list (kept as "\nA\nB\n")
  local cur="${!1}"; [ -n "$cur" ] || cur="$_cg_nl"
  case "$cur" in *"$_cg_nl$2$_cg_nl"*) return 0 ;; esac
  printf -v "$1" '%s' "$cur$2$_cg_nl"
}

cg_norm() {  # absolute path: np = the path with . and .. and // resolved lexically
  local IFS=/ part p n=0; local -a st=()
  set -f; for part in $1; do
    case "$part" in ''|.) ;; ..) [ "$n" -gt 0 ] && n=$((n-1)) ;; *) st[n]=$part; n=$((n+1)) ;; esac
  done; set +f
  np=""; for ((p=0; p<n; p++)); do np="$np/${st[p]}"; done
  [ -n "$np" ] || np=/
}

cg_begin() {  # start directory (absolute): a clean state
  cg_cs="$_cg_nl$1$_cg_nl"; cg_seen="$cg_cs"; cg_pend=""
  cg_unres=0; cg_why=""; cg_exact=1; cg_cunc=0; cg_sp=0; cg_pk=semi
  cg_mk=0; cg_init=0; cg_cdpath=""
  cg_vn=(); cg_vv=(); cg_vc=(); cg_nv=0
  cg_sd=(); cg_su=(); cg_sx=(); cg_sq=(); cg_sy=()
}

cg_fail() {  # raw step text: the directory cannot be computed
  [ "$cg_unres" = 1 ] || cg_why="$1"
  cg_unres=1
}

cg_cd() {  # value, unresolved word (0/1), raw step text, unc (1: the cd may not have run)
  local v="$1" d t IFS=$'\n' ns="" P list
  if [ "$2" = 1 ]; then
    cg_fail "$3"
    [ "$4" = 1 ] || cg_cs=""
    return 0
  fi
  [ -z "$v" ] && return 0
  [ "$4" = 1 ] && cg_exact=0
  list="$cg_cs"
  if [ -z "$list" ]; then case "$v" in /*) list="$_cg_nl/$_cg_nl" ;; *) return 0 ;; esac; fi   # an absolute cd needs no known start
  set -f
  for d in $list; do
    case "$v" in /*) cg_norm "$v" ;; *) cg_norm "$d/$v" ;; esac
    t="$np"
    if [ -d "$t" ]; then _cg_put ns "$t"; _cg_put cg_seen "$t"
    elif [ "$cg_mk" = 1 ]; then _cg_put ns "$t"; _cg_put cg_seen "$t"   # a directory this chain makes
    else
      _cg_put ns "$d"; cg_fail "$3"
      while [ ! -d "$t" ] && [ "$t" != / ]; do t="${t%/*}"; [ -n "$t" ] || t=/; done
      _cg_put cg_seen "$t"
    fi
    if [ -n "$cg_cdpath" ] && [ "${v#/}" = "$v" ]; then
      for P in $cg_cdpath; do
        cg_norm "$P/$v"
        if [ -d "$np" ]; then _cg_put ns "$np"; _cg_put cg_seen "$np"; fi
      done
    fi
  done
  set +f
  if [ "$4" = 1 ]; then
    for d in $cg_cs; do _cg_put ns "$d"; done
  elif [ -n "$ns" ] && [ "${v#/}" != "$v" ] && [ "$cg_unres" = 1 ] && [ -d "$v" ]; then
    cg_unres=0; cg_why=""   # an absolute cd that worked: whatever was unknown before no longer counts
  fi
  [ -n "$ns" ] && cg_cs="$ns"
  return 0
}

_cg_special() {  # name, value, unresolved: variables that move where git acts; every value is a candidate
  local v="$2" P IFS=:
  cg_exact=0; cg_cunc=1
  if [ "$3" = 1 ]; then cg_fail "$1"; return 0; fi
  case "$1" in
    CDPATH) cg_cdpath=""; set -f
      for P in $v; do [ -n "$P" ] && cg_norm "$P" && _cg_put cg_cdpath "$np"; done; set +f
      IFS=$'\n'; for P in $cg_cdpath; do _cg_put cg_seen "$P"; done ;;
    *) case "$v" in /*) cg_norm "$v"; _cg_put cg_seen "$np"
         [ "${np##*/}" = .git ] && _cg_put cg_seen "${np%/*}" ;; esac ;;
  esac
}

_cg_isred() {  # a word that is a redirect: 2>x, >x, <x, &>x
  case "$1" in [0-9]*'>'*|[0-9]*'<'*|'>'*|'<'*|'&>'*) return 0 ;; esac
  return 1
}

cg_apply() {  # the words of one segment: W, WU, WR, nw; pk before it, kind after it
  local j=0 raw="${WR[*]}" asg=0 red=0 unc=0 k name val a nargs t
  local -a AN AV AU; AN=(); AV=(); AU=()
  if [ "$cg_mode" = opts ]; then
    while [ "$j" -lt "$nw" ]; do
      case "${W[j]}" in
        -C) j=$((j+1)); [ "$j" -lt "$nw" ] && cg_cd "${W[j]}" "${WU[j]}" "git -C ${WR[j]}" 0 ;;
        -c) j=$((j+1)) ;;
        --git-dir|--work-tree) j=$((j+1)); [ "$j" -lt "$nw" ] && _cg_special GIT_DIR "${W[j]}" "${WU[j]}" ;;
        --git-dir=*|--work-tree=*) _cg_special GIT_DIR "${W[j]#*=}" "${WU[j]}" ;;
      esac
      j=$((j+1))
    done
    return 0
  fi
  if [ "$kind" = bg ] || [ "$kind" = pipe ]; then return 0; fi   # a background job or a stage with one after it runs in a subshell
  while [ "$j" -lt "$nw" ]; do
    t="${W[j]}"
    if [[ "$t" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; then
      AN[asg]="${t%%=*}"; AV[asg]="${t#*=}"; AU[asg]="${WU[j]}"; asg=$((asg+1)); j=$((j+1))
    elif _cg_isred "$t"; then
      red=1; j=$((j+1)); case "$t" in *[0-9\&]'>'|*'>>'|'<'|[0-9]'<') j=$((j+1)) ;; esac
    else
      case "$t" in
        '{'|'!'|time|builtin|command|export) j=$((j+1)) ;;
        if|while|until|for|case|select|function|then|else|elif|do) cg_cunc=1; cg_exact=0; j=$((j+1)) ;;
        *) break ;;
      esac
    fi
  done
  # literal assignments: kept once, in a plain context; twice or computed is unknown
  for ((k=0; k<asg; k++)); do
    name="${AN[k]}"; val="${AV[k]}"; a="${AU[k]}"
    case "$name" in CDPATH|GIT_DIR|GIT_WORK_TREE) _cg_special "$name" "$val" "$a" ;; esac
    if [ "$j" -lt "$nw" ]; then unc=1; continue; fi   # a prefix of one command, not a variable of the shell
    if [ "$cg_cunc" = 1 ] || [ "$cg_pk" = or ] || [ "$cg_pk" = pipe ] || [ "$kind" = pipe ]; then a=1; fi
    _cg_setvar "$name" "$val" "$a"
  done
  [ "$j" -lt "$nw" ] || return 0
  [ "$asg" -gt 0 ] || [ "$red" = 1 ] && unc=1
  [ "$cg_cunc" = 1 ] && unc=1
  [ "$cg_pk" = or ] || [ "$cg_pk" = pipe ] || [ "$kind" = pipe ] && unc=1
  t="${W[j]}"
  case "$t" in
    cd) ;;
    pushd|popd) cg_fail "$raw"; return 0 ;;
    eval) cg_cunc=1; cg_exact=0
      for ((k=j+1; k<nw; k++)); do [ "${WU[k]}" = 1 ] && { cg_fail "$raw"; return 0; }; done
      cg_scan "${W[*]:j+1}" seg; return 0 ;;
    source|.) cg_cunc=1; cg_exact=0; return 0 ;;
    function|*'()') cg_cunc=1; cg_exact=0; return 0 ;;
    mkdir) cg_mk=1; return 0 ;;
    git) if [ "$((j+1))" -lt "$nw" ] && [ "${W[j+1]}" = init ]; then cg_init=1; [ "$((j+2))" -lt "$nw" ] && cg_mk=1; fi; return 0 ;;
    env) cg_exact=0
      for ((k=j+1; k<nw; k++)); do
        case "${W[k]}" in
          -C|--chdir) k=$((k+1)); [ "$k" -lt "$nw" ] && cg_cd "${W[k]}" "${WU[k]}" "env -C ${WR[k]}" 1 ;;
          --chdir=*) cg_cd "${W[k]#*=}" "${WU[k]}" "env ${WR[k]}" 1 ;;
          [A-Za-z_]*=*) case "${W[k]%%=*}" in CDPATH|GIT_DIR|GIT_WORK_TREE) _cg_special "${W[k]%%=*}" "${W[k]#*=}" "${WU[k]}" ;; esac ;;
        esac
      done
      return 0 ;;
    *) return 0 ;;
  esac
  j=$((j+1))
  while [ "$j" -lt "$nw" ]; do case "${W[j]}" in -P|-L|-e|-@) j=$((j+1)) ;; *) break ;; esac; done
  [ "$j" -lt "$nw" ] && [ "${W[j]}" = -- ] && j=$((j+1))
  nargs=0; a=$j
  while [ "$a" -lt "$nw" ]; do
    if _cg_isred "${W[a]}"; then case "${W[a]}" in *[0-9\&]'>'|*'>>'|'<') a=$((a+1)) ;; esac
    else nargs=$((nargs+1)); [ "$nargs" = 1 ] && k=$a
    fi
    a=$((a+1))
  done
  if [ "$cg_pk" = and ] && [ "$unc" = 0 ]; then
    IFS=$'\n'; for t in $cg_cs; do _cg_put cg_pend "$t"; done; IFS=$' \t\n'
  fi
  if [ "$nargs" = 0 ]; then
    if [ -n "$HOME" ]; then cg_cd "$HOME" 0 "$raw" "$unc"; else cg_fail "$raw"; fi
  elif [ "$nargs" -gt 1 ] || [ "${W[k]}" = - ]; then cg_fail "$raw"
  else cg_cd "${W[k]}" "${WU[k]}" "$raw" "$unc"
  fi
  return 0
}

_cg_setvar() {  # name, value, computed (1)
  local i
  for ((i=0; i<cg_nv; i++)); do
    if [ "${cg_vn[i]}" = "$1" ]; then cg_vc[i]=1; return 0; fi   # assigned twice
  done
  cg_vn[cg_nv]="$1"; cg_vv[cg_nv]="$2"; cg_vc[cg_nv]="$3"; cg_nv=$((cg_nv+1))
}

_cg_getvar() {  # name: gv = its value, gk = 1 when known
  local i; gv=""; gk=0
  for ((i=0; i<cg_nv; i++)); do
    if [ "${cg_vn[i]}" = "$1" ]; then [ "${cg_vc[i]}" = 1 ] && return 0; gv="${cg_vv[i]}"; gk=1; return 0; fi
  done
  if [ "$1" = HOME ] && [ -n "$HOME" ]; then gv="$HOME"; gk=1; fi
  return 0
}

cg_scan() {  # text, mode (seg: cd segments; opts: the options of git itself)
  local s="$1" n=${#1} i=0 c nx rest q="" w="" has=0 wu=0 ws=0 nw=0 kind
  local cg_mode="${2:-seg}"
  local -a W WU WR
  W=(); WU=(); WR=()
  _cg_end() {
    if [ "$has" = 1 ]; then W[nw]="$w"; WU[nw]="$wu"; WR[nw]="${s:ws:$((i-1-ws))}"; nw=$((nw+1)); fi
    w=""; has=0; wu=0
  }
  _cg_seg() {  # a connector of this kind ends the segment
    local d
    kind="$1"; _cg_end
    if [ "$nw" -gt 0 ]; then cg_apply; fi
    nw=0; W=(); WU=(); WR=()
    case "$1" in
      and) ;;
      open) cg_sd[cg_sp]="$cg_cs"; cg_su[cg_sp]="$cg_unres"; cg_sx[cg_sp]="$cg_exact"; cg_sq[cg_sp]="$cg_pend"; cg_sy[cg_sp]="$cg_why"
        cg_sp=$((cg_sp+1)); cg_pend="" ;;
      close) if [ "$cg_sp" -gt 0 ]; then
          cg_sp=$((cg_sp-1)); cg_cs="${cg_sd[cg_sp]}"; cg_unres="${cg_su[cg_sp]}"; cg_exact="${cg_sx[cg_sp]}"
          cg_pend="${cg_sq[cg_sp]}"; cg_why="${cg_sy[cg_sp]}"
        fi ;;
      *) cg_mk=0; cg_init=0
        if [ -n "$cg_pend" ]; then   # the chain was cut: its cds may not have run
          IFS=$'\n'; for d in $cg_pend; do _cg_put cg_cs "$d"; done; IFS=$' \t\n'; cg_pend=""; cg_exact=0
        fi ;;
    esac
    cg_pk="$1"
  }
  _cg_ref() {  # after a $: a name or {name} is looked up, anything else is unknown
    rest="${s:i}"
    if [[ "$rest" =~ ^([A-Za-z_][A-Za-z0-9_]*) ]]; then nx="${BASH_REMATCH[1]}"; i=$((i+${#nx}))
    elif [[ "$rest" =~ ^\{([A-Za-z_][A-Za-z0-9_]*)\} ]]; then nx="${BASH_REMATCH[1]}"; i=$((i+${#nx}+2))
    else wu=1; return 0; fi
    _cg_getvar "$nx"
    if [ "$gk" = 1 ]; then w="$w$gv"; else wu=1; fi
  }
  while [ "$i" -lt "$n" ]; do
    c="${s:i:1}"; i=$((i+1))
    if [ "$q" = "'" ]; then
      if [ "$c" = "'" ]; then q=""; else w="$w$c"; fi; continue
    fi
    if [ "$q" = '"' ]; then
      case "$c" in
        '"') q="" ;;
        '\') nx="${s:i:1}"
          case "$nx" in '"'|'$'|'\'|'`') w="$w$nx"; i=$((i+1)) ;; *) w="$w\\" ;; esac ;;
        '$') _cg_ref ;;
        '`') wu=1 ;;
        *) w="$w$c" ;;
      esac; continue
    fi
    case "$c" in
      ' '|$'\t') _cg_end ;;
      "'"|'"') [ "$has" = 0 ] && ws=$((i-1)); has=1; q="$c" ;;
      '\') nx="${s:i:1}"; i=$((i+1))
        if [ "$nx" != $'\n' ]; then [ "$has" = 0 ] && ws=$((i-2)); has=1; w="$w$nx"; fi ;;
      '$') [ "$has" = 0 ] && ws=$((i-1)); has=1; _cg_ref ;;
      '`') [ "$has" = 0 ] && ws=$((i-1)); has=1; wu=1 ;;
      '~') [ "$has" = 0 ] && ws=$((i-1))
        if [ "$has" = 0 ] || [[ "$w" =~ ^[A-Za-z_][A-Za-z0-9_]*=$ ]]; then
          case "${s:i:1}" in ''|/|' '|$'\t'|$'\n'|';'|'&'|'|'|')') has=1; _cg_getvar HOME; if [ "$gk" = 1 ]; then w="$w$gv"; else wu=1; fi ;; *) has=1; wu=1 ;; esac
        else w="$w~"; fi ;;
      '*'|'?'|'[') [ "$has" = 0 ] && ws=$((i-1)); has=1; wu=1 ;;
      '{') [ "$has" = 0 ] && ws=$((i-1)); has=1
        case "${s:i:1}" in ' '|$'\t'|$'\n') w="$w{" ;; *) wu=1 ;; esac ;;
      '#') if [ "$has" = 0 ]; then
          while [ "$i" -lt "$n" ] && [ "${s:i:1}" != $'\n' ]; do i=$((i+1)); done
        else w="$w#"; fi ;;
      ';'|$'\n') _cg_seg semi ;;
      '&'|'|')
        nx="${s:i:1}"
        if [ "$c" = '&' ] && { [ "${s:i-2:1}" = '>' ] || [ "${s:i-2:1}" = '<' ] || [ "$nx" = '>' ]; }; then
          [ "$has" = 0 ] && ws=$((i-1)); has=1; w="$w$c"
        elif [ "$nx" = "$c" ]; then i=$((i+1)); if [ "$c" = '&' ]; then _cg_seg and; else _cg_seg or; fi
        elif [ "$c" = '&' ]; then _cg_seg bg
        else _cg_seg pipe
        fi ;;
      '(') case "${s:i-2:1}" in '$'|'<'|'>') cg_exact=0 ;; esac   # a substitution is not a plain subshell
        _cg_seg open ;;
      ')') _cg_seg close ;;
      *) [ "$has" = 0 ] && ws=$((i-1)); has=1; w="$w$c" ;;
    esac
  done
  i=$((n+1))
  _cg_end
  if [ "$cg_mode" = opts ]; then cg_apply
  elif [ "$nw" -gt 0 ]; then   # words in front of the git word: env -C, GIT_DIR=x
    kind=semi; case "${W[0]}" in env|[A-Za-z_]*=*) cg_apply ;; esac
  fi
  return 0
}

cg_finish() {  # cg_cands: the directories to gate, newline separated; quoted: 1 when the commit sits inside a quote
  local d t IFS=$'\n'
  [ "$cg_pk" = or ] && cg_exact=0
  cg_cands=""
  if [ "$cg_exact" = 1 ] && [ "$cg_unres" = 0 ]; then d="$cg_cs"
  elif [ "$1" = 1 ] && [ "$cg_exact" = 1 ]; then d="$cg_cs"   # quoted text: a missing dir falls back to the start
  else d="$cg_seen$cg_cs"; fi
  [ "$1" = 1 ] && cg_unres=0
  set -f
  for t in $d; do
    if [ ! -d "$t" ]; then
      [ "$cg_init" = 1 ] && continue   # made and initialised by this very chain: a new repo, no config
      while [ ! -d "$t" ] && [ "$t" != / ]; do t="${t%/*}"; [ -n "$t" ] || t=/; done
    fi
    _cg_put cg_cands "$t"
  done
  set +f
  return 0
}
