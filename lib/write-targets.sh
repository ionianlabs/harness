#!/bin/bash
# write_targets <cwd> <command>: print the files a Bash command line writes or removes.
# One line per target, in order of appearance: <kind><TAB><absolute path>, kind = write | remove.
# Pure bash string work (macOS bash 3.2 safe): no external process, no stderr, always exit 0.
# It reports targets only; the allow/deny decision belongs to the caller. Shell keywords, sudo and env
# options are skipped; bash/sh/zsh/dash -c strings and eval are parsed, at most 2 levels deep.
# python and node scripts given by -c, -e, --eval or a heredoc on stdin count when they name a target literally.
# Documented gaps: writes inside $( ), backticks and process substitution; script files and computed
# paths in python or node; other interpreters (perl -e without -i); strings deeper than 2 levels; git apply,
# patch, find -delete, xargs, touch, ln, dd, truncate, install; variables are not expanded.
# Sourced: defines functions only. Executed: bash lib/write-targets.sh <cwd> <command>.
#
# Word state lives in locals of write_targets, which the _wt_ helpers reach by dynamic scope.

_wt_find() {  # ch, start: set pc to the next ch at or after start; 1 if none
  local j=$2
  while [ "$j" -lt "$n" ]; do
    if [ "${s:$j:1}" = "$1" ]; then pc=$j; return 0; fi
    j=$((j+1))
  done
  return 1
}

_wt_pclose() {  # start (just after an opening paren): set pc to the matching close paren; 1 if unbalanced
  local j=$1 d=1 c
  while [ "$j" -lt "$n" ]; do
    c=${s:$j:1}
    case "$c" in
      \\) j=$((j+1)) ;;
      "'") j=$((j+1)); while [ "$j" -lt "$n" ] && [ "${s:$j:1}" != "'" ]; do j=$((j+1)); done ;;
      '"') j=$((j+1))
           while [ "$j" -lt "$n" ] && [ "${s:$j:1}" != '"' ]; do
             if [ "${s:$j:1}" = '\' ]; then j=$((j+1)); fi
             j=$((j+1))
           done ;;
      '(') d=$((d+1)) ;;
      ')') d=$((d-1)); if [ "$d" = 0 ]; then pc=$j; return 0; fi ;;
    esac
    j=$((j+1))
  done
  return 1
}

_wt_push() {  # text, kind (w word, r write redirect, i input, h heredoc, s separator, g grouping), unresolvable
  T[nt]=$1; K[nt]=$2; U[nt]=$3; nt=$((nt+1))
  case "$2" in s|g) if [ "$nt" -ge 16 ] && [ "$nh" -eq 0 ]; then _wt_consume; fi ;; esac   # not while a heredoc body is unread
}

_wt_flush() {  # end the word in progress
  if [ "$has" = 1 ]; then
    if [ "$nt" -gt 0 ] && [ "${K[$((nt-1))]}" = h ]; then HD[nh]=$w; HDd[nh]=${T[$((nt-1))]}; nh=$((nh+1)); fi
    _wt_push "$w" w "$unres"
  fi
  w=''; has=0; unres=0; wdig=1
}

_wt_fd() {  # before a redirect operator: a digits-only word in progress is its fd number, else end the word
  if [ "$has" = 1 ] && [ "$wdig" = 1 ] && [ -n "$w" ]; then w=''; has=0; unres=0; wdig=1; else _wt_flush; fi
}

_wt_heredocs() {  # at a newline: skip the lines of every pending heredoc
  local k=0 line rest bs ls
  while [ "$k" -lt "$nh" ]; do
    bs=$i; ls=$i; hbody=${s:$i}   # an unterminated heredoc runs to the end
    while [ "$i" -lt "$n" ]; do
      ls=$i
      rest=${s:$i}
      line=${rest%%"$nl"*}
      i=$((i+${#line}+1))
      if [ "${HDd[$k]}" = '<<-' ]; then
        while [ "${line:0:1}" = "$tab" ]; do line=${line:1}; done
      fi
      if [ "$line" = "${HD[$k]}" ]; then hbody=${s:$bs:$((ls-bs))}; break; fi
    done
    k=$((k+1))
  done
  nh=0
}

_wt_tokenise() {
  local c nxt j op kind run re='^[A-Za-z0-9_./,:=+@%-]+'
  while [ "$i" -lt "$n" ]; do
    if [ "$i" -ge 512 ]; then s=${s:$i}; n=${#s}; i=0; fi   # indexing costs O(i) in bash 3.2: keep i small
    c=${s:$i:1}
    case "$c" in
      [A-Za-z0-9_./,:=+@%-])   # a run of ordinary characters at once
        nxt=${s:$((i+1)):1}
        case "$nxt" in
          [A-Za-z0-9_./,:=+@%-]) [[ ${s:$i:256} =~ $re ]]; run=${BASH_REMATCH[0]} ;;
          *) run=$c ;;
        esac
        w="$w$run"; has=1; i=$((i+${#run}))
        case "$run" in *[!0-9]*) wdig=0 ;; esac
        continue ;;
    esac
    case "$c" in
      ' '|"$tab") _wt_flush ;;
      "$nl") _wt_flush; i=$((i+1)); hbody=
             if [ "$nh" -gt 0 ]; then _wt_heredocs; HB[nt]=$hbody; HBS[nt]=1; fi   # the body rides on this newline token
             _wt_push '' s 0
             continue ;;
      \\) if [ "$((i+1))" -ge "$n" ]; then i=$n; continue; fi
          nxt=${s:$((i+1)):1}
          if [ "$nxt" = "$nl" ]; then i=$((i+2)); continue; fi
          w="$w$nxt"; has=1; wdig=0; i=$((i+2)); continue ;;
      "'") j=$((i+1))
           while [ "$j" -lt "$n" ] && [ "${s:$j:1}" != "'" ]; do j=$((j+1)); done
           if [ "$j" -ge "$n" ]; then bad=1; break; fi
           w="$w${s:$((i+1)):$((j-i-1))}"; has=1; wdig=0; i=$((j+1)); continue ;;
      '"') j=$((i+1)); has=1; wdig=0
           while [ "$j" -lt "$n" ]; do
             c=${s:$j:1}
             if [ "$c" = '"' ]; then break; fi
             case "$c" in
               \\) nxt=${s:$((j+1)):1}
                   case "$nxt" in
                     '"'|'\'|'$'|'`') w="$w$nxt"; j=$((j+2)) ;;
                     "$nl") j=$((j+2)) ;;
                     *) w="$w\\"; j=$((j+1)) ;;
                   esac ;;
               '$') nxt=${s:$((j+1)):1}; unres=1
                    if [ "$nxt" = '(' ]; then
                      _wt_pclose $((j+2)) || { bad=1; break; }
                      w="$w${s:$j:$((pc-j+1))}"; j=$((pc+1))
                    elif [ "$nxt" = '{' ]; then
                      _wt_find '}' $((j+2)) || { bad=1; break; }
                      w="$w${s:$j:$((pc-j+1))}"; j=$((pc+1))
                    else
                      w="$w\$"; j=$((j+1))
                    fi ;;
               '`') unres=1
                    _wt_find '`' $((j+1)) || { bad=1; break; }
                    w="$w${s:$j:$((pc-j+1))}"; j=$((pc+1)) ;;
               *) w="$w$c"; j=$((j+1)) ;;
             esac
           done
           if [ "$bad" = 1 ] || [ "$j" -ge "$n" ]; then bad=1; break; fi
           i=$((j+1)); continue ;;
      '$') nxt=${s:$((i+1)):1}; has=1; wdig=0; unres=1
           if [ "$nxt" = '(' ]; then
             _wt_pclose $((i+2)) || { bad=1; break; }
             w="$w${s:$i:$((pc-i+1))}"; i=$((pc+1)); continue
           elif [ "$nxt" = '{' ]; then
             _wt_find '}' $((i+2)) || { bad=1; break; }
             w="$w${s:$i:$((pc-i+1))}"; i=$((pc+1)); continue
           fi
           w="$w\$"; i=$((i+1)); continue ;;
      '`') has=1; wdig=0; unres=1
           _wt_find '`' $((i+1)) || { bad=1; break; }
           w="$w${s:$i:$((pc-i+1))}"; i=$((pc+1)); continue ;;
      ';') _wt_flush; _wt_push '' s 0 ;;
      '|') _wt_flush
           nxt=${s:$((i+1)):1}
           if [ "$nxt" = '|' ] || [ "$nxt" = '&' ]; then i=$((i+1)); fi
           _wt_push '' s 0 ;;
      '&') nxt=${s:$((i+1)):1}
           if [ "$nxt" = '&' ]; then _wt_flush; _wt_push '' s 0; i=$((i+1))
           elif [ "$nxt" = '>' ]; then
             _wt_flush
             if [ "${s:$((i+2)):1}" = '>' ]; then _wt_push '&>>' r 0; i=$((i+2)); else _wt_push '&>' r 0; i=$((i+1)); fi
           else _wt_flush; _wt_push '' s 0
           fi ;;
      '>'|'<') nxt=${s:$((i+1)):1}
           if [ "$nxt" = '(' ]; then   # process substitution: an opaque word
             has=1; wdig=0; unres=1
             _wt_pclose $((i+2)) || { bad=1; break; }
             w="$w${s:$i:$((pc-i+1))}"; i=$((pc+1)); continue
           fi
           _wt_fd
           kind=i
           if [ "$c" = '>' ]; then
             kind=r
             case "$nxt" in
               '>') op='>>'; i=$((i+1)) ;;
               '|') op='>|'; i=$((i+1)) ;;
               '&') op='>&'; i=$((i+1)) ;;
               *) op='>' ;;
             esac
           else
             op='<'
             if [ "$nxt" = '<' ]; then
               if [ "${s:$((i+2)):1}" = '<' ]; then op='<<<'; i=$((i+2))
               elif [ "${s:$((i+2)):1}" = '-' ]; then op='<<-'; kind=h; i=$((i+2))
               else op='<<'; kind=h; i=$((i+1))
               fi
             elif [ "$nxt" = '&' ]; then i=$((i+1))
             fi
           fi
           _wt_push "$op" "$kind" 0 ;;
      '('|')') _wt_flush; _wt_push "$c" g 0 ;;
      '#') if [ "$has" = 0 ]; then
             while [ "$i" -lt "$n" ] && [ "${s:$i:1}" != "$nl" ]; do i=$((i+1)); done
             continue
           fi
           w="$w#"; wdig=0 ;;
      *) w="$w$c"; has=1
         case "$c" in [0-9]) ;; *) wdig=0 ;; esac ;;
    esac
    i=$((i+1))
  done
  if [ "$bad" != 1 ]; then _wt_flush; fi
}

_wt_abs() {  # word: set res to its absolute path; empty when it cannot be placed
  res=
  case "$1" in
    '~') res=${HOME-} ;;
    '~/'*) if [ -n "${HOME-}" ]; then res="${HOME}/${1:2}"; fi ;;
    /*) res=$1 ;;
    *) [ "$cwdok" = 1 ] || return 0
       case "$cwd" in */) res="$cwd$1" ;; *) res="$cwd/$1" ;; esac ;;
  esac
  case "$res" in *"$nl"*) res= ;; esac   # a newline would break the line protocol
  return 0
}

_wt_isdig() {  # word is non-empty and all digits
  case "$1" in ''|*[!0-9]*) return 1 ;; esac
  return 0
}

_wt_emit() {  # kind, word index
  if [ "${CU[$2]}" = 1 ] || [ -z "${CW[$2]}" ]; then return 0; fi
  _wt_abs "${CW[$2]}"
  if [ -n "$res" ]; then printf '%s\t%s\n' "$1" "$res"; fi
  return 0
}

_wt_redir() {  # op, token index of the target word
  local t=${T[$2]}
  if [ "$1" = '>&' ] && { [ "$t" = - ] || _wt_isdig "$t"; }; then return 0; fi
  if [ "${U[$2]}" = 1 ] || [ -z "$t" ]; then return 0; fi
  case "$t" in /dev/*) return 0 ;; esac
  _wt_abs "$t"
  if [ -n "$res" ]; then printf 'write\t%s\n' "$res"; fi
  return 0
}

_wt_cd() {  # first argument index
  local a=$1
  while [ "$a" -lt "$cn" ]; do
    case "${CW[$a]}" in -P|-L|--) a=$((a+1)) ;; *) break ;; esac
  done
  if [ "$a" -ge "$cn" ] || [ "${CW[$a]}" = '~' ]; then
    cwd=${HOME-}; if [ -n "$cwd" ]; then cwdok=1; else cwdok=0; fi
    return 0
  fi
  [ "${CW[$a]}" = - ] && return 0
  [ -z "${CW[$a]}" ] && return 0
  if [ "${CU[$a]}" = 1 ]; then cwdok=0; return 0; fi
  _wt_abs "${CW[$a]}"
  if [ -n "$res" ]; then cwd=$res; cwdok=1; else cwdok=0; fi
  return 0
}

_wt_inplace_files() {  # in-place flag, script-given flag, nonopt indices: emit the files written
  local first=1 idx
  [ "$1" = 1 ] || return 0
  for idx in $3; do
    if [ "$2" = 0 ] && [ "$first" = 1 ]; then first=0; continue; fi
    _wt_emit write "$idx"
  done
}

_wt_sed() {  # first argument index
  local a=$1 inpl=0 hasE=0 endopt=0 nonopt='' t c rest
  while [ "$a" -lt "$cn" ]; do
    t=${CW[$a]}
    if [ "$endopt" = 0 ]; then
      case "$t" in
        --) endopt=1; a=$((a+1)); continue ;;
        --in-place|--in-place=*) inpl=1; a=$((a+1)); continue ;;
        --expression=*|--file=*) hasE=1; a=$((a+1)); continue ;;
        --expression|--file) hasE=1; a=$((a+2)); continue ;;
        --*) a=$((a+1)); continue ;;
        -?*) rest=${t:1}
             while [ -n "$rest" ]; do
               c=${rest:0:1}; rest=${rest:1}
               case "$c" in
                 i) inpl=1
                    if [ -z "$rest" ] && [ "$((a+1))" -lt "$cn" ] && [ -z "${CW[$((a+1))]}" ]; then a=$((a+1)); fi
                    rest= ;;
                 e|f) hasE=1; if [ -z "$rest" ]; then a=$((a+1)); fi; rest= ;;
               esac
             done
             a=$((a+1)); continue ;;
      esac
    fi
    nonopt="$nonopt $a"; a=$((a+1))
  done
  _wt_inplace_files "$inpl" "$hasE" "$nonopt"
}

_wt_perl() {  # first argument index
  local a=$1 inpl=0 hasE=0 endopt=0 nonopt='' t c rest
  while [ "$a" -lt "$cn" ]; do
    t=${CW[$a]}
    if [ "$endopt" = 0 ]; then
      case "$t" in
        --) endopt=1; a=$((a+1)); continue ;;
        --*) a=$((a+1)); continue ;;
        -?*) rest=${t:1}
             while [ -n "$rest" ]; do
               c=${rest:0:1}; rest=${rest:1}
               case "$c" in
                 i) inpl=1; rest= ;;
                 e|E) hasE=1; if [ -z "$rest" ]; then a=$((a+1)); fi; rest= ;;
                 M|m|I|x|d|D) rest= ;;
               esac
             done
             a=$((a+1)); continue ;;
      esac
    fi
    nonopt="$nonopt $a"; a=$((a+1))
  done
  _wt_inplace_files "$inpl" "$hasE" "$nonopt"
}

_wt_each() {  # kind, first argument index: every non-option word is a target (tee, rm)
  local a=$2 endopt=0 t
  while [ "$a" -lt "$cn" ]; do
    t=${CW[$a]}
    if [ "$endopt" = 0 ]; then
      case "$t" in
        --) endopt=1; a=$((a+1)); continue ;;
        -?*) a=$((a+1)); continue ;;
      esac
    fi
    _wt_emit "$1" "$a"; a=$((a+1))
  done
}

_wt_cpmv() {  # cp or mv, first argument index
  local a=$2 endopt=0 nonopt='' t c rest havet=0 noT=0 tv='' tu=0 srcs='' prev='' idx bn dpath dirmode=0 nsrc
  while [ "$a" -lt "$cn" ]; do
    t=${CW[$a]}
    if [ "$endopt" = 0 ]; then
      case "$t" in
        --) endopt=1; a=$((a+1)); continue ;;
        --no-target-directory) noT=1; a=$((a+1)); continue ;;
        --target-directory=*) havet=1; tv=${t#*=}; tu=${CU[$a]}; a=$((a+1)); continue ;;
        --target-directory) havet=1
          if [ "$((a+1))" -lt "$cn" ]; then tv=${CW[$((a+1))]}; tu=${CU[$((a+1))]}; fi
          a=$((a+2)); continue ;;
        --*) a=$((a+1)); continue ;;
        -?*) rest=${t:1}
             while [ -n "$rest" ]; do
               c=${rest:0:1}; rest=${rest:1}
               if [ "$c" = T ]; then noT=1; fi
               if [ "$c" = t ]; then
                 havet=1
                 if [ -z "$rest" ]; then
                   a=$((a+1))
                   if [ "$a" -lt "$cn" ]; then tv=${CW[$a]}; tu=${CU[$a]}; fi
                 else tv=$rest; tu=${CU[$a]}
                 fi
                 rest=
               fi
             done
             a=$((a+1)); continue ;;
      esac
    fi
    nonopt="$nonopt $a"; a=$((a+1))
  done
  if [ "$havet" = 1 ]; then
    srcs=$nonopt; dirmode=1
  else
    for idx in $nonopt; do
      if [ -n "$prev" ]; then srcs="$srcs $prev"; fi
      prev=$idx
    done
    [ -n "$srcs" ] || return 0
  fi
  if [ "$1" = mv ]; then
    for idx in $srcs; do _wt_emit remove "$idx"; done
  fi
  if [ "$havet" = 1 ]; then
    [ "$tu" = 1 ] && return 0
    [ -n "$tv" ] || return 0
    _wt_abs "$tv"; dpath=$res
  else
    [ "${CU[$prev]}" = 1 ] && return 0
    [ -n "${CW[$prev]}" ] || return 0
    _wt_abs "${CW[$prev]}"; dpath=$res
    set -- $srcs; nsrc=$#
    if [ "$noT" = 0 ]; then
      if [ "$nsrc" -ge 2 ]; then dirmode=1; fi
      case "${CW[$prev]}" in */) dirmode=1 ;; esac
      if [ -n "$dpath" ] && [ -d "$dpath" ]; then dirmode=1; fi
    fi
  fi
  [ -n "$dpath" ] || return 0
  if [ "$dirmode" = 0 ]; then printf 'write\t%s\n' "$dpath"; return 0; fi
  for idx in $srcs; do
    [ "${CU[$idx]}" = 1 ] && continue
    bn=${CW[$idx]}
    while [ "${bn%/}" != "$bn" ]; do bn=${bn%/}; done
    bn=${bn##*/}
    [ -n "$bn" ] || continue
    printf 'write\t%s/%s\n' "${dpath%/}" "$bn"
  done
  return 0
}

_wt_wrapopts() {  # sudo or env, set b to the first word after the options of the wrapper at b-1
  local t rest c step flags vals
  if [ "$1" = sudo ]; then flags=EHnSbiskKvl; vals=ugUCDhprtT; else flags=i0v; vals=uC; fi
  while [ "$b" -lt "$cn" ]; do
    t=${CW[$b]}
    case "$t" in
      --) b=$((b+1)); return 0 ;;
      --chdir=*) if [ "$1" = env ]; then envc=1; envd=${t#--chdir=}; envdu=${CU[$b]}; fi; b=$((b+1)) ;;
      --chdir) if [ "$1" = env ]; then envc=1; envd=${CW[$((b+1))]-}; envdu=${CU[$((b+1))]-1}; b=$((b+2)); else b=$((b+1)); fi ;;
      --unset|--user|--group|--other-user|--host|--prompt|--role|--type|--close-from) b=$((b+2)) ;;
      --*) b=$((b+1)) ;;
      -?*) rest=${t:1}; step=1
           while [ -n "$rest" ]; do
             c=${rest:0:1}; rest=${rest:1}
             case "$flags" in *"$c"*) continue ;; esac
             case "$vals" in
               *"$c"*) if [ -z "$rest" ]; then step=2; fi
                       if { [ "$1" = env ] && [ "$c" = C ]; } || { [ "$1" = sudo ] && [ "$c" = D ]; }; then
                         envc=1
                         if [ -n "$rest" ]; then envd=$rest; envdu=${CU[$b]}
                         else envd=${CW[$((b+1))]-}; envdu=${CU[$((b+1))]-1}; fi
                       fi
                       break ;;
             esac
           done
           b=$((b+step)) ;;
      *) return 0 ;;
    esac
  done
}

_wt_sub() {  # a command string run by a nested shell: parse it with the effective cwd, at most 2 levels
  local sc=
  [ "$depth" -lt 2 ] || return 1
  if [ "$cwdok" = 1 ]; then sc=$cwd; fi
  _wt_main "$sc" "$1" $((depth+1))
  return 0
}

_wt_shc() {  # first argument index of bash, sh, zsh or dash: find -c and parse its string
  local a=$1 t
  while [ "$a" -lt "$cn" ]; do
    t=${CW[$a]}
    case "$t" in
      -o|+o|-O|+O) a=$((a+2)) ;;
      --*) a=$((a+1)) ;;
      -?*) case "${t:1}" in
             *c*) a=$((a+1))
                  if [ "$a" -lt "$cn" ] && [ "${CU[$a]}" != 1 ]; then _wt_sub "${CW[$a]}"; fi
                  return 0 ;;
           esac
           a=$((a+1)) ;;
      *) return 0 ;;
    esac
  done
}

_wt_eval() {  # first argument index: the remaining words joined are one command line
  local a=$1 str=
  while [ "$a" -lt "$cn" ]; do str="$str ${CW[$a]}"; a=$((a+1)); done
  _wt_sub "$str" && { cwd=$rcwd; cwdok=$rok; }   # eval runs in this shell: its cd carries out
  return 0
}

# Inline interpreter scripts (python, node): a write counts only when it names its target literally,
# directly or through a name assigned once to a plain string literal. Anything computed is no target,
# and so is anything in doubt: the gate saves tokens and fails open.
_wt_interp() {  # py or js, first argument index: find the script (-c, -e, --eval or stdin) and scan it
  local lang=$1 a=$2 t
  while [ "$a" -lt "$cn" ]; do
    t=${CW[$a]}
    case "$lang$t" in
      py-c|py-[A-Za-z]*c|js-e|js--eval|js-p|js--print|js-pe|js-ep)
        a=$((a+1))
        if [ "$a" -lt "$cn" ] && [ "${CU[$a]}" != 1 ]; then _wt_script "$lang" "${CW[$a]}"; fi
        return 0 ;;
      js--eval=*) if [ "${CU[$a]}" != 1 ]; then _wt_script js "${t#--eval=}"; fi; return 0 ;;
      py-m) return 0 ;;
      py-W|py-X|js-r|js--require|js--import|js--loader|js--input-type|js-C|js--conditions) a=$((a+2)) ;;
      py-|js-) break ;;
      py--|js--) a=$((a+1)); [ "$a" -lt "$cn" ] && [ "${CW[$a]}" = - ] && break; return 0 ;;
      py-*|js-*) a=$((a+1)) ;;
      *) return 0 ;;   # a script file: a documented gap
    esac
  done
  if [ -n "$cbody" ]; then _wt_script "$lang" "$cbody"; fi
  return 0
}

_wt_upto() {  # literal, offset into r: fnd = the text from the offset up to the first literal, fok = 1 if it was found
  local w=${r:$2:1024}   # a short window first: a slice of the whole rest costs a copy of it
  case "$w" in *"$1"*) fnd=${w%%"$1"*}; fok=1; return 0 ;; esac
  w=${r:$2}
  case "$w" in *"$1"*) fnd=${w%%"$1"*}; fok=1 ;; *) fnd=$w; fok=0 ;; esac
  return 0
}

_wt_scan() {  # py or js, script text: sk = the text without comments, each string literal replaced by a marker
  local r=$2 i=0 j q dl run w body tail bad fnd fok bqt='`'
  sk=; SV=(); SB=(); ns=0
  while :; do
    if [ "$i" -ge 4096 ]; then r=${r:$i}; i=0; fi   # indexing and copying cost the length of r: keep it short
    w=${r:$i:256}
    [ -n "$w" ] || break
    if [ "$1" = py ]; then run=${w%%[\#\'\"]*}; else run=${w%%[/\'\"\`]*}; fi
    if [ -n "$run" ]; then sk="$sk$run"; i=$((i+${#run})); continue; fi
    q=${w:0:1}
    case "$q" in
      '#') _wt_upto "$nl" $i; i=$((i+${#fnd})); continue ;;   # the newline itself stays in the text
      '/') case "${w:1:1}" in
             /) _wt_upto "$nl" $i; i=$((i+${#fnd})); continue ;;
             '*') _wt_upto '*/' $((i+2)); i=$((i+2+${#fnd})); if [ "$fok" = 1 ]; then i=$((i+2)); fi; sk="$sk "; continue ;;
           esac
           sk="$sk/"; i=$((i+1)); continue ;;
    esac
    dl="$q$q$q"; body=${w:1}; bad=0
    if [ "${w:1:1}" != "$q" ] && [[ $body == *"$q"* ]] && body=${body%%"$q"*} && [[ $body != *'\'* && $q != "$bqt" ]]; then
      i=$((i+${#body}+2))   # fast path: a short string with no escape inside the window
    elif [ "$1" = py ] && [ "${w:0:3}" = "$dl" ]; then
      body=; _wt_upto "$dl" $((i+3)); body=$fnd; i=$((i+3+${#fnd})); if [ "$fok" = 1 ]; then i=$((i+3)); fi
    else
      body=; j=$((i+1))
      while :; do
        _wt_upto "$q" $j; body="$body$fnd"; j=$((j+${#fnd}))
        [ "$fok" = 1 ] || break
        j=$((j+1))
        tail=${fnd##*[!\\]}   # trailing backslashes: an odd count escapes the quote
        if [ $(( ${#tail} % 2 )) = 1 ]; then body="$body$q"; continue; fi
        break
      done
      i=$j
    fi
    case "$body" in *'\'*) bad=1 ;; esac
    if [ "$q" = "$bqt" ]; then case "$body" in *'${'*) bad=1 ;; esac; fi
    SV[ns]=$body; SB[ns]=$bad; sk="$sk$M$ns$E"; ns=$((ns+1))
  done
  return 0
}

_wt_keys() {  # key, handler: run the handler at each occurrence of key in sk, with LC the 120 characters before it and RC the 300 from it on
  local r=$sk pre
  while :; do
    case "$r" in *"$1"*) ;; *) break ;; esac
    pre=${r%%"$1"*}
    if [ ${#pre} -gt 120 ]; then LC=${pre: -120}; else LC=$pre; fi
    r=${r:${#pre}}
    RC=${r:0:300}
    r=${r:${#1}}
    "$2"
  done
  return 0
}

_wt_wmode() {  # an open() mode that writes: w, a, x or a plus
  case "$1" in ''|*[!rwaxbtU+]*) return 1 ;; esac
  case "$1" in *[wax+]*) return 0 ;; esac
  return 1
}

_wt_emitlit() {  # string index: a target when the string is a plain literal
  local p=${SV[$1]}
  [ "${SB[$1]}" != 1 ] || return 0
  if [ "$cdseen" = 1 ]; then case "$p" in /*) ;; *) return 0 ;; esac; fi   # a script that changes directory: only absolute paths are known
  case "$p" in ''|*'$'*|*'`'*) return 0 ;; '~'|'~/'*) p="./$p" ;; esac   # neither python nor node expands ~
  _wt_abs "$p"
  if [ -n "$res" ]; then printf 'write\t%s\n' "$res"; fi
  return 0
}

_wt_bind() {  # name, kind (any or p): bidx = the string index of the one plain literal the name is assigned
  local nm=$1 re cnt=0 r m
  bidx=
  if [ "$lang" = py ]; then
    re="(^|[$nl;])[ $tab]*$nm[ $tab]*=[ $tab]*(${M}([0-9]+)${E}|(pathlib\.)?Path\([ $tab]*${M}([0-9]+)${E}[ $tab]*\))[ $tab]*(\$|[$nl;])"
  else
    re="(^|[^A-Za-z0-9_\$.])(const|let|var)[ $tab]+$nm[ $tab]*=[ $tab]*${M}([0-9]+)${E}[ $tab]*(\$|[$nl;])"
  fi
  [[ $sk =~ $re ]] || return 0
  if [ "$lang" = py ]; then
    if [ -n "${BASH_REMATCH[3]}" ]; then [ "$2" = any ] || return 0; bidx=${BASH_REMATCH[3]}; else bidx=${BASH_REMATCH[5]}; fi
  else
    [ "$2" = any ] || return 0; bidx=${BASH_REMATCH[3]}
  fi
  # assigned once: any other binding makes the name unreliable: assignment (also augmented or walrus),
  # tuple, list, starred or destructuring targets, loop variables, as, import, def, class, function and
  # lambda parameters, arrow parameters, catch
  local bnd='[^A-Za-z0-9_.$]' bl="[^A-Za-z0-9_.\$$nl]" nid='[^A-Za-z0-9_]' tg='[][A-Za-z0-9_,(){}:*.$ '"$tab"']'
  re="(^|$bnd)($nm[ $tab]*([-+*/%|&^@:]|//|\\*\\*|>>|<<)?=([^=]|\$)|(for|as|global|nonlocal|catch|import|class)[ $tab(]+([^$nl;:=]*$bl)?$nm($nid|\$)|(def|lambda|function)[^$nl]*[(, $tab]$nm[,) $tab=:(]|\\(([^()$nl]*$bl)?$nm($nid[^()$nl]*)?\\)[ $tab]*=>)"
  r=$sk
  while [[ $r =~ $re ]] && [ "$cnt" -lt 2 ]; do cnt=$((cnt+1)); r=${r#*"${BASH_REMATCH[0]}"}; done
  re="(^|[$nl;])[ $tab]*($tg*$bl)?$nm($nid$tg*)?=([^=]|\$)"   # a compound target: the left side holds a comma, bracket or star
  r=$sk
  while [[ $r =~ $re ]] && [ "$cnt" -lt 2 ]; do
    m=${BASH_REMATCH[0]}; r=${r#*"$m"}
    case "$m" in *[A-Za-z0-9_]'('*) continue ;; esac   # a call with keyword arguments
    case "$m" in *[,\(\[\{\*]*) cnt=$((cnt+1)) ;; esac
  done
  [ "$cnt" = 1 ] || bidx=
  return 0
}

_wt_emitvar() {  # name, kind: a target when the name is bound once to a literal
  _wt_bind "$1" "$2"
  if [ -n "$bidx" ]; then _wt_emitlit "$bidx"; fi
  return 0
}

_wt_recv() {  # the text before a dot in LC: a name (rname) or Path(literal) (ridx)
  local lc re
  rname=; ridx=
  [[ $LC =~ ^(.*)\.[\ $tab]*$ ]] || return 1
  lc=${BASH_REMATCH[1]}
  re="(^|[^A-Za-z0-9_.])($nmre)[ $tab]*\$"
  if [[ $lc =~ $re ]]; then rname=${BASH_REMATCH[2]}; return 0; fi
  re="(^|[^A-Za-z0-9_])Path\\([ $tab]*${M}([0-9]+)${E}[ $tab]*\\)[ $tab]*\$"
  if [[ $lc =~ $re ]]; then ridx=${BASH_REMATCH[2]}; return 0; fi
  return 1
}

_wt_recv_target() {  # kind of receiver wanted: emit the receiver's literal
  if [ -n "$ridx" ]; then _wt_emitlit "$ridx"; elif [ -n "$rname" ]; then _wt_emitvar "$rname" p; fi
}

_wt_h_open() {  # open(S|name, [mode=]S), io.open(...), and receiver.open([mode=]S)
  local re="^open\\(${ws}(${M}([0-9]+)${E}|($nmre))${ws},${ws}(mode${ws}=${ws})?${M}([0-9]+)${E}"
  local lc1=${LC: -1}
  if [[ $lc1 == "." ]]; then
    re="^open\\(${ws}(mode${ws}=)?${ws}${M}([0-9]+)${E}"
    if [[ $RC =~ $re ]] && _wt_wmode "${SV[${BASH_REMATCH[2]}]}" && _wt_recv; then _wt_recv_target; fi
    return 0
  fi
  case "$lc1" in [A-Za-z0-9_]) return 0 ;; esac
  if [[ $RC =~ $re ]]; then
    _wt_wmode "${SV[${BASH_REMATCH[5]}]}" || return 0
    if [ -n "${BASH_REMATCH[2]}" ]; then _wt_emitlit "${BASH_REMATCH[2]}"; else _wt_emitvar "${BASH_REMATCH[3]}" any; fi
  fi
  return 0
}

_wt_h_write() {  # receiver.write_text( and receiver.write_bytes(
  local re="^write_(text|bytes)${ws}\\("
  if [[ $RC =~ $re ]] && _wt_recv; then _wt_recv_target; fi
  return 0
}

_wt_h_node() {  # fs write call with a literal or a once-assigned name as the first argument
  local re="^(writeFile|appendFile)(Sync)?\\([ $tab$nl]*(${M}([0-9]+)${E}|($nmre))[ $tab$nl]*[,)]"
  case "${LC: -1}" in [A-Za-z0-9_\$]) return 0 ;; esac
  if [[ $RC =~ $re ]]; then
    if [ -n "${BASH_REMATCH[4]}" ]; then _wt_emitlit "${BASH_REMATCH[4]}"; else _wt_emitvar "${BASH_REMATCH[5]}" any; fi
  fi
  return 0
}

_wt_script() {  # py or js, script text
  local sk= ns=0 cdseen=0 LC RC rname ridx bidx lang=$1 M=$'\002' E=$'\003' ws="[ $tab]*"
  local -a SV SB
  local nmre='[A-Za-z_][A-Za-z0-9_]*'
  if [ "$lang" = py ]; then
    case "$2" in *open*|*write_text*|*write_bytes*) ;; *) return 0 ;; esac
  else
    case "$2" in *writeFile*|*appendFile*) ;; *) return 0 ;; esac
  fi
  _wt_scan "$lang" "$2"
  case "$sk" in *chdir*) cdseen=1 ;; esac   # in code only: comments and strings are already out
  if [ "$lang" = py ]; then
    _wt_keys open _wt_h_open
    _wt_keys write_text _wt_h_write
    _wt_keys write_bytes _wt_h_write
  else
    _wt_keys writeFile _wt_h_node
    _wt_keys appendFile _wt_h_node
  fi
  return 0
}

_wt_cmd() {  # run the collected command words CW[0..cn-1]
  local b=0 w1 bn nm name envc=0 envd= envdu=1 savok savcwd
  while [ "$b" -lt "$cn" ]; do
    w1=${CW[$b]}
    bn=$w1
    case "$w1" in *=*) ;; *) bn=${w1##*/} ;; esac   # wrappers may be given by path
    case "$bn" in
      sudo) b=$((b+1)); _wt_wrapopts sudo; continue ;;
      env) b=$((b+1)); _wt_wrapopts env; continue ;;
      time) b=$((b+1))
            while [ "$b" -lt "$cn" ] && [ "${CW[$b]}" = -p ]; do b=$((b+1)); done
            continue ;;
      command|builtin|exec|nohup) b=$((b+1)); continue ;;
    esac
    case "$w1" in
      '{'|'!'|if|then|else|elif|do|while|until) b=$((b+1)); continue ;;
    esac
    nm=${w1%%=*}
    if [ "$nm" != "$w1" ] && [ -n "$nm" ]; then
      case "$nm" in [0-9]*|*[!A-Za-z0-9_]*) ;; *) b=$((b+1)); continue ;; esac
    fi
    break
  done
  if [ "$cn" -gt "$b" ] && [ "${CW[$((cn-1))]}" = '}' ]; then cn=$((cn-1)); fi
  [ "$b" -lt "$cn" ] || return 0
  [ "${CU[$b]}" = 1 ] && return 0
  name=${CW[$b]##*/}
  savok=$cwdok; savcwd=$cwd
  if [ "$envc" = 1 ]; then
    res=
    if [ "$envdu" != 1 ] && [ -n "$envd" ]; then _wt_abs "$envd"; fi
    if [ -n "$res" ]; then cwd=$res; cwdok=1; else cwdok=0; fi
  fi
  case "$name" in
    cd) _wt_cd $((b+1)) ;;
    sed|gsed) _wt_sed $((b+1)) ;;
    perl) _wt_perl $((b+1)) ;;
    tee) _wt_each write $((b+1)) ;;
    rm) _wt_each remove $((b+1)) ;;
    cp) _wt_cpmv cp $((b+1)) ;;
    mv) _wt_cpmv mv $((b+1)) ;;
    bash|sh|zsh|dash) _wt_shc $((b+1)) ;;
    eval) _wt_eval $((b+1)) ;;
    python|python[0-9]*) _wt_interp py $((b+1)) ;;
    node|nodejs|node[0-9]*) _wt_interp js $((b+1)) ;;
  esac
  if [ "$envc" = 1 ]; then cwdok=$savok; cwd=$savcwd; fi
  return 0
}

_wt_consume() {  # run the tokens T[k..nt-1]; called at the end, and mid-stream at a separator (bash 3.2 arrays are lists)
  while [ "$k" -lt "$nt" ]; do
    case "${K[$k]}" in
      w) CW[cn]=${T[$k]}; CU[cn]=${U[$k]}; cn=$((cn+1)) ;;
      r) if [ "$((k+1))" -lt "$nt" ] && [ "${K[$((k+1))]}" = w ]; then
           _wt_redir "${T[$k]}" $((k+1)); k=$((k+1))
         fi ;;
      i) if [ "$((k+1))" -lt "$nt" ] && [ "${K[$((k+1))]}" = w ]; then k=$((k+1)); fi ;;
      h) chd=1; if [ "$((k+1))" -lt "$nt" ] && [ "${K[$((k+1))]}" = w ]; then k=$((k+1)); fi ;;
      s) if [ "$chd" = 1 ]; then _wt_body_of $k; fi
         _wt_cmd; cn=0; cbody=; chd=0 ;;
      g) _wt_cmd; cn=0; cbody=; chd=0
         if [ "${T[$k]}" = '(' ]; then SC[sp]=$cwd; SO[sp]=$cwdok; sp=$((sp+1))
         elif [ "$sp" -gt 0 ]; then sp=$((sp-1)); cwd=${SC[$sp]}; cwdok=${SO[$sp]}
         fi ;;
    esac
    k=$((k+1))
  done
  T=(); K=(); U=(); HB=(); HBS=(); nt=0; k=0
}

_wt_body_of() {  # token index: cbody = the heredoc body that the first newline token at or after it carries
  local j=$1
  cbody=
  while [ "$j" -lt "$nt" ]; do
    if [ "${HBS[$j]-}" = 1 ]; then cbody=${HB[$j]}; return 0; fi
    j=$((j+1))
  done
  return 0
}

_wt_main() {
  local s=$2 n i=0 w='' has=0 unres=0 wdig=1 bad=0 pc=0 nt=0 nh=0 k=0 cn=0 res=
  local cwd=$1 cwdok=0 tab nl depth=${3-0} sp=0
  local -a T K U HD HDd CW CU SC SO HB HBS
  local hbody= cbody= chd=0
  T=(); K=(); U=(); HD=(); HDd=(); CW=(); CU=(); SC=(); SO=(); HB=(); HBS=()
  tab=$'\t'
  nl=$'\n'
  n=${#s}
  if [ -n "$cwd" ]; then cwdok=1; fi
  case "$cwd" in *"$nl"*) cwdok=0 ;; esac
  _wt_tokenise
  _wt_consume
  _wt_cmd
  rcwd=$cwd; rok=$cwdok   # the end state, for eval (declared in write_targets, so nested runs reach it)
  return 0
}

write_targets() {  # cwd, command
  local rcwd rok
  local LC_ALL=C   # byte-wise strings: string indexing is about twice as fast as in a UTF-8 locale
  [ "${#2}" -le 100000 ] || return 0
  _wt_main "$1" "$2" 2>/dev/null
  return 0
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  write_targets "$1" "$2"
  exit 0
fi
