#!/usr/bin/env bash
# Report drift between the four config roots, driven by references/sync-map.tsv.
# Exit 1 if any mirror pair differs or is missing.

HOME_ROOT="${CONFIG_SYNC_HOME:-$HOME/.claude}"
TPS_ROOT="${CONFIG_SYNC_TPS:-/c/git/training-project-skills}"
CCP_ROOT="${CONFIG_SYNC_CCP:-/c/git/claude-common-plugins}"
CDT_ROOT="${CONFIG_SYNC_CDT:-/c/git/claude-dev-template}"
MAP="$(dirname "$0")/../references/sync-map.tsv"

[ -f "$MAP" ] || { echo "sync map not found: $MAP" >&2; exit 2; }

fail=0
home_paths=(); tps_paths=(); ccp_paths=(); cdt_paths=()
cdt_claude_class=variant

compare() { # $1=src $2=dst $3=class -> prints status, returns 1 if mirror drift
  local a=$1 b=$2 cls=$3 n
  if [ ! -e "$a" ] || [ ! -e "$b" ]; then
    echo "MISSING"
    [ "$cls" = mirror ] && return 1
    return 0
  fi
  if [ "$cls" = variant ]; then
    n=$(diff -r "$a" "$b" 2>/dev/null | grep -c '^[<>]')
    echo "VARIANT ($n diff lines)"
    return 0
  fi
  if [ -d "$a" ]; then
    n=$(diff -rq "$a" "$b" 2>/dev/null | wc -l)
  else
    cmp -s "$a" "$b" && n=0 || n=1
  fi
  [ "$n" -eq 0 ] && { echo "IDENTICAL"; return 0; }
  echo "DIFFERS ($n files)"
  return 1
}

check() { # $1=label $2=src $3=dst $4=class $5=home_path
  local st
  st=$(compare "$2" "$3" "$4") || fail=1
  printf '%-4s %-58s %s\n' "$1" "$5" "$st"
}

# Checks one root of a map row. Returns 1 if the row has no counterpart in that root.
check_counterpart() { # $1=label $2=root $3=path $4=class $5=home_path
  [ "$3" != "-" ] && [ "$4" != "-" ] || return 1
  check "$1" "$HOME_ROOT/$5" "$2/$3" "$4" "$5"
  return 0
}

while IFS=$'\t' read -r home tps ccp class_tps class_ccp cdt class_cdt _notes; do
  case "$home" in ''|'#'*|home) continue;; esac
  home_paths+=("$home")
  check_counterpart TPS "$TPS_ROOT" "$tps" "$class_tps" "$home" && tps_paths+=("$tps")
  check_counterpart CCP "$CCP_ROOT" "$ccp" "$class_ccp" "$home" && ccp_paths+=("$ccp")
  check_counterpart CDT "$CDT_ROOT" "$cdt" "$class_cdt" "$home" && cdt_paths+=("$cdt")
  [ "$ccp" = "templates/CLAUDE.md" ] && [ "$cdt" = "CLAUDE.md" ] && [ "$class_cdt" != "-" ] && cdt_claude_class=$class_cdt
done < <(tr -d '\r' < "$MAP")

check CDT "$CCP_ROOT/templates/CLAUDE.md" "$CDT_ROOT/CLAUDE.md" "$cdt_claude_class" "CLAUDE.md (CCP templates -> CDT)"

show_status() { # $1=label $2=root, remaining args = pathspecs
  local label=$1 root=$2; shift 2
  echo
  echo "--- git status ($label: $root) ---"
  [ $# -gt 0 ] && git -C "$root" status --short -- "$@" 2>&1
}

show_status HOME "$HOME_ROOT" "${home_paths[@]}"
show_status TPS "$TPS_ROOT" "${tps_paths[@]}"
show_status CCP "$CCP_ROOT" "${ccp_paths[@]}"
show_status CDT "$CDT_ROOT" "${cdt_paths[@]}"

exit $fail
