#!/bin/bash
# Ionian Harness config reader. Flat TOML only: [section] headers and key = "value" lines.
# Usage: config.sh <repo-dir> <section.key> [default]
# Lookup order: <repo>/harness.toml, $IONIAN_HOME/harness/<repo-name>.toml (default IONIAN_HOME: ~/Ionian), then default.
# config.sh <repo-dir> --exists: exit 0 if either file exists, 1 if neither.
# config.sh <repo-dir> --get <section.key>=<default> [<section.key>=<default> ...]: exit 1 and print nothing if neither
# file exists (same test as --exists); else print exactly one line per requested key, in request order: the first
# non-empty value found (repo file first, then home file), else the default (which may be empty). One awk run in all.
repo="$1"; key="$2"; default="$3"
r="$repo"; while [ "${r%/}" != "$r" ]; do r="${r%/}"; done; name="${r##*/}"
ih="${IONIAN_HOME:-$HOME/Ionian}"
case "$ih" in "~"|"~/"*) ih="$HOME${ih#"~"}" ;; esac  # a literal leading ~ expands against HOME
home_cfg="$ih/harness/$name.toml"
if [ "$key" = "--exists" ]; then
  [ -f "$repo/harness.toml" ] || [ -f "$home_cfg" ]; exit
fi
if [ "$key" = "--get" ]; then
  files=()
  [ -f "$repo/harness.toml" ] && files+=("$repo/harness.toml")
  [ -f "$home_cfg" ] && files+=("$home_cfg")
  [ ${#files[@]} -gt 0 ] || exit 1
  nl=$'\n'; specs=""; shift 2
  for a in "$@"; do specs="$specs$a$nl"; done
  SPECS="$specs" awk '
    BEGIN { n = split(ENVIRON["SPECS"], sp, "\n") }
    FNR == 1 { section = "" }
    /^[[:space:]]*\[/ { gsub(/[][[:space:]]/, ""); section=$0; next }
    /^[[:space:]]*[A-Za-z_][A-Za-z0-9_]*[[:space:]]*=/ {
      k=$0; sub(/[[:space:]]*=.*/, "", k); gsub(/[[:space:]]/, "", k)
      v=$0; sub(/^[^=]*=[[:space:]]*/, "", v); sub(/[[:space:]]+#.*$/, "", v)
      gsub(/^"|"$/, "", v)
      if (v != "" && !((section "." k) in val)) val[section "." k] = v
    }
    END {
      for (i = 1; i < n; i++) {
        e = index(sp[i], "=")
        if (e) { kk = substr(sp[i], 1, e - 1); d = substr(sp[i], e + 1) } else { kk = sp[i]; d = "" }
        print ((kk in val) ? val[kk] : d)
      }
    }' "${files[@]}"
  exit 0
fi
for f in "$repo/harness.toml" "$home_cfg"; do
  [ -f "$f" ] || continue
  val="$(awk -v want="$key" '
    /^[[:space:]]*\[/ { gsub(/[][[:space:]]/, ""); section=$0; next }
    /^[[:space:]]*[A-Za-z_][A-Za-z0-9_]*[[:space:]]*=/ {
      k=$0; sub(/[[:space:]]*=.*/, "", k); gsub(/[[:space:]]/, "", k)
      v=$0; sub(/^[^=]*=[[:space:]]*/, "", v); sub(/[[:space:]]+#.*$/, "", v)
      gsub(/^"|"$/, "", v)
      if (section "." k == want) { print v; found=1; exit }
    }' "$f")"
  if [ -n "$val" ]; then echo "$val"; exit 0; fi
done
[ -n "$default" ] && echo "$default"
exit 0
