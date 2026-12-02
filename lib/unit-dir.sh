#!/usr/bin/env bash
# Unit dir resolver: every human-facing artifact of one unit of work lives in
# ONE folder, <PLANNING_ROOT>/<unit>/, next to spec.md and state.md.
#
# PLANNING_ROOT (_geniro_planning_root [branch]) depends on the mode
# (_geniro_planning_mode: env GENIRO_PLANNING_ROOT = main | worktree; unset or
# empty = main; any other value warns on stderr and means main):
#   main (default): <_geniro_repo_root>/.geniro/planning, the main checkout, never
#     a linked worktree.
#   worktree: <physical path of the linked worktree that has the branch checked
#     out>/.geniro/planning (default: the current branch), so the answer is the
#     same from any tree. Falls back to the main checkout's planning dir when the
#     branch is an integration branch, is checked out in the main worktree (the
#     first `git worktree list --porcelain` stanza), or is checked out nowhere.
#     A detached HEAD (no branch) in a linked worktree resolves to that
#     worktree's own planning dir; elsewhere to main. Rules 2-4 below search the
#     branch's root first, then the main checkout's planning dir, so a ticket
#     started in main keeps living there; rule 5 creates in the branch's root.
# Only per-ticket unit dirs move: .geniro/{instructions,workflow,actions,knowledge},
# _geniro_state_dir and the `_`-prefixed planning files stay in the main checkout.
# _ud_planning_target routes a relative `.geniro/planning/<x>/...` path the same
# way (its unit-dir lookup decides when <x> exists in both roots).
#
# _geniro_state_dir <skill> [branch] prints <_geniro_repo_root>/.geniro/state/<skill>/<branch slug>
#   (default: the current branch). Never creates it. No skill: prints nothing.
#
# _geniro_unit_dir [branch] prints the absolute unit dir for the branch (default:
#   the current branch). Never creates it. First match wins:
#   1. No branch (detached/non-git), or an integration branch (main, master,
#      develop, trunk, the target of refs/remotes/origin/HEAD):
#      <PLANNING_ROOT>/<branch slug>. No binding search: every plan authored on
#      main records `branch: main`.
#   2. Explicit binding: a dir directly under PLANNING_ROOT (names starting with
#      `_` or `.` skipped) where state.md, review.md, debug.md or
#      debug-adversarial.md has a first-frontmatter-block `branch:` equal to the
#      branch. Several: the one with the newest matching file.
#   3. Name: T = slug of the branch minus its first segment when it has exactly
#      one `/` (two segments) (feat/ci-1-x -> ci-1-x; a/b/c and x keep the full slug);
#      S = the full slug. First of T, S that exists and is not bound to ANOTHER
#      branch (one of the four files declares a branch that is neither this one
#      nor an integration branch).
#   4. Ticket: K = first [A-Za-z][A-Za-z0-9]*-[0-9]+ in the branch (first
#      segment dropped as in 3), lowercased. Exactly ONE dir named K or K-* not
#      bound to another branch is returned; zero or several fall through.
#   5. <PLANNING_ROOT>/T, unless a dir T exists bound to another branch: then S.
#
# _geniro_handoff_target <review|debug|debug-adversarial> [branch] prints the path
#   a PRODUCER writes: the newest existing <name>.md among all dirs bound to the
#   branch (rule 2) and the unit dir; else <unit>/<name>.md. Never the legacy path.
#
# _geniro_handoff_path <review|debug|debug-adversarial> [branch] prints the path
#   a CONSUMER reads: the target path if that file exists, else the legacy
#   <repo-root>/.geniro/state/handoff/from-<name>-<branch slug>.md if it exists,
#   else the target path.
#
# Always rc 0. Bash 3.2 and zsh compatible.

if [ -z "${_UD_DEPS_LOADED:-}" ]; then
  # Cross-shell self-location (see emit-learning.sh): BASH_SOURCE is bash-only.
  if [ -n "${BASH_SOURCE:-}" ]; then
    _ud_self="${BASH_SOURCE[0]}"
  elif [ -n "${ZSH_VERSION:-}" ]; then
    eval '_ud_self="${(%):-%x}"'
  else
    _ud_self="$0"
  fi
  _ud_script_dir="$(cd "$(dirname "$_ud_self")" && pwd)"
  # shellcheck disable=SC1091
  source "$_ud_script_dir/repo-root.sh"
  # shellcheck disable=SC1091
  source "$_ud_script_dir/branch-slug.sh"
  _UD_DEPS_LOADED=1
fi

_ud_mode_set() {
  case "${GENIRO_PLANNING_ROOT:-}" in
    ''|main) _ud_mode=main ;;
    worktree) _ud_mode=worktree ;;
    *)
      _ud_mode=main
      if [ -z "${_GENIRO_PLANNING_WARNED:-}" ]; then
        export _GENIRO_PLANNING_WARNED=1
        echo "geniro: GENIRO_PLANNING_ROOT='$GENIRO_PLANNING_ROOT' is not main or worktree — ticket folders stay in the main checkout." >&2
      fi
      ;;
  esac
}

_geniro_planning_mode() {
  _ud_mode_set
  printf '%s' "$_ud_mode"
}

# Physical path of the linked worktree that has branch $1 checked out; prints
# nothing when none does. The first porcelain stanza is the main worktree and
# never counts.
_ud_worktree_of() {
  local p
  p="$(git worktree list --porcelain 2>/dev/null | awk -v want="refs/heads/$1" '
    /^worktree / { n++; path = $0; sub(/^worktree /, "", path); hit = 0 }
    $0 == "branch " want { hit = 1 }
    /^$/ { if (hit && n > 1 && path != "") { print path; done = 1; exit } path = ""; hit = 0 }
    END { if (!done && hit && n > 1 && path != "") print path }
  ')" || true
  [ -n "$p" ] || return 0
  _gr_phys "$p" || true
}

# Sets, in the current shell, _ud_mode, _ud_main (the main checkout's planning
# dir) and _ud_root (the planning dir for branch $1, default the current branch).
_ud_root_into() {
  local branch="${1-}" raw nl gd cdir top wt
  nl=$'\n'
  _ud_mode_set
  _gr_resolve
  _ud_main="$_GR_ROOT/.geniro/planning"
  _ud_root="$_ud_main"
  [ "$_ud_mode" = worktree ] || return 0
  [ -n "$branch" ] || branch="$(git branch --show-current 2>/dev/null || true)"
  if [ -z "$branch" ]; then
    raw="$(git rev-parse --path-format=absolute --git-dir --git-common-dir --show-toplevel 2>/dev/null)" || raw=""
    case "$raw" in
      "--path-format=absolute"|"--path-format=absolute$nl"*) raw="${raw#--path-format=absolute}"; raw="${raw#"$nl"}" ;;
    esac
    gd="${raw%%"$nl"*}"
    cdir=""; top=""
    case "$raw" in
      *"$nl"*) raw="${raw#*"$nl"}"; cdir="${raw%%"$nl"*}" ;;
    esac
    case "$raw" in
      *"$nl"*) top="${raw#*"$nl"}"; top="${top%%"$nl"*}" ;;
    esac
    [ -z "$gd" ] || gd="$(_gr_phys "$gd" || true)"
    [ -z "$cdir" ] || cdir="$(_gr_phys "$cdir" || true)"
    [ -z "$top" ] || top="$(_gr_phys "$top" || true)"
    if [ -n "$gd" ] && [ -n "$cdir" ] && [ "$gd" != "$cdir" ] && [ -n "$top" ]; then
      _ud_root="$top/.geniro/planning"
    fi
    return 0
  fi
  _ud_load_head
  _ud_is_integration "$branch" && return 0
  wt="$(_ud_worktree_of "$branch")"
  [ -z "$wt" ] || _ud_root="$wt/.geniro/planning"
  return 0
}

_geniro_planning_root() {
  _ud_root_into "${1-}"
  printf '%s' "$_ud_root"
}

_geniro_state_dir() {
  local skill="${1-}" branch="${2-}" root
  [ -n "$skill" ] || return 0
  [ -z "$branch" ] && branch="$(git branch --show-current 2>/dev/null || true)"
  root="$(_geniro_repo_root)" || true
  [ -n "$root" ] || return 0
  printf '%s' "$root/.geniro/state/$skill/$(_geniro_branch_slug "$branch")"
}

# One scan of every candidate file's first-frontmatter-block `branch:` value
# (quotes and blanks stripped), newest file first. Lines: <dir><TAB><branch>.
_ud_scan_load() {
  _ud_scan=""
  [ -d "$1" ] || return 0
  _ud_scan="$(find "$1" -mindepth 2 -maxdepth 2 -type f \( -name state.md -o -name review.md -o -name debug.md -o -name debug-adversarial.md \) -exec ls -t {} + 2>/dev/null | awk '
    {
      f = $0; d = f; sub(/\/[^\/]*$/, "", d); base = d; sub(/.*\//, "", base)
      if (base ~ /^[_.]/) next
      n = 0
      while ((getline line < f) > 0) {
        n++
        if (n == 1) { if (line != "---") break; continue }
        if (line ~ /^---[ \t]*$/) break
        if (line ~ /^branch:/) {
          v = line; sub(/^branch:/, "", v); gsub(/["'"'"' \t\r]/, "", v)
          if (v != "") printf "%s\t%s\n", d, v
          break
        }
      }
      close(f)
    }' 2>/dev/null)" || true
}

_ud_load_head() {
  _ud_head="$(git symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null || true)"
}

_ud_is_integration() {
  case "$1" in main|master|develop|trunk) return 0 ;; esac
  [ -n "${_ud_head:-}" ] && [ "$1" = "${_ud_head#*/}" ]
}

# rc 0 when the dir declares a branch that is neither $2 nor an integration branch.
_ud_bound_other() {
  local d="$1" b="$2" sd sb tab
  tab="$(printf '\t')"
  while IFS="$tab" read -r sd sb; do
    [ "$sd" = "$d" ] || continue
    [ "$sb" = "$b" ] && continue
    _ud_is_integration "$sb" && continue
    return 0
  done <<EOF
$_ud_scan
EOF
  return 1
}

_ud_subdirs() {
  find "$1" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | sort
}

# Bound dirs of branch $1, newest first, one per line.
_ud_bound_dirs() {
  local b="$1" sd sb tab seen="
"
  tab="$(printf '\t')"
  while IFS="$tab" read -r sd sb; do
    [ "$sb" = "$b" ] || continue
    case "$seen" in *"
$sd
"*) continue ;; esac
    seen="$seen$sd
"
    printf '%s\n' "$sd"
  done <<EOF
$_ud_scan
EOF
}

# _ud_scan of root $1, plus the main checkout's planning dir $2 when it differs
# (searched after $1).
_ud_scan_roots() {
  local first
  _ud_scan_load "$1"
  [ "$1" != "$2" ] || return 0
  first="$_ud_scan"
  _ud_scan_load "$2"
  if [ -n "$first" ] && [ -n "$_ud_scan" ]; then
    _ud_scan="$first
$_ud_scan"
  else
    _ud_scan="$first$_ud_scan"
  fi
}

# Sets _ud_unit: the unit dir for branch $1 in root $2; the main checkout's
# planning dir $3 is searched after $2 by rules 2-4. Needs _ud_scan and _ud_head.
_ud_resolve() {
  local branch="$1" root="$2" main="$3" s t rest k d name found n r
  s="$(_geniro_branch_slug "$branch")"
  if [ -z "$branch" ] || _ud_is_integration "$branch"; then
    _ud_unit="$root/$s"
    return 0
  fi

  d="$(_ud_bound_dirs "$branch" | head -n 1)" || true
  if [ -n "$d" ]; then _ud_unit="$d"; return 0; fi

  rest="$branch"
  case "$branch" in
    */*/*) ;;
    */*) rest="${branch#*/}" ;;
  esac
  t="$(_geniro_branch_slug "$rest")"
  for name in "$t" "$s"; do
    for r in "$root" "$main"; do
      if [ -d "$r/$name" ] && ! _ud_bound_other "$r/$name" "$branch"; then
        _ud_unit="$r/$name"
        return 0
      fi
    done
  done

  k="$(printf '%s' "$rest" | grep -oE '[A-Za-z][A-Za-z0-9]*-[0-9]+' 2>/dev/null | head -n 1 | tr '[:upper:]' '[:lower:]')" || true
  if [ -n "$k" ]; then
    for r in "$root" "$main"; do
      [ -d "$r" ] || continue
      n=0
      found=""
      while IFS= read -r d; do
        [ -z "$d" ] && continue
        name="${d%/}"; name="${name##*/}"
        case "$name" in "$k"|"$k"-*) ;; *) continue ;; esac
        _ud_bound_other "$d" "$branch" && continue
        n=$((n + 1))
        found="$d"
      done <<EOF
$(_ud_subdirs "$r")
EOF
      if [ "$n" -eq 1 ]; then _ud_unit="$found"; return 0; fi
      if [ "$n" -gt 1 ]; then break; fi
    done
  fi

  if [ -d "$root/$t" ] && _ud_bound_other "$root/$t" "$branch"; then
    _ud_unit="$root/$s"
  else
    _ud_unit="$root/$t"
  fi
}

# Resolves the branch's unit dir in the current shell: sets _ud_root, _ud_main,
# _ud_unit and _ud_branch.
_ud_unit_into() {
  _ud_branch="${1-}"
  [ -n "$_ud_branch" ] || _ud_branch="$(git branch --show-current 2>/dev/null || true)"
  _ud_root_into "$_ud_branch"
  _ud_load_head
  _ud_scan_roots "$_ud_root" "$_ud_main"
  _ud_resolve "$_ud_branch" "$_ud_root" "$_ud_main"
}

# Sets _ud_target to the absolute path for a relative `.geniro/planning/<x>/...`
# target ($1); empty (the caller keeps its own resolution) in mode main, for
# `_`/`.`-prefixed <x>, for a top-level file, or when the path is not under
# planning. <x> existing under the branch's root wins, else <x> existing in the
# main checkout, else the branch's root; when <x> exists in main and the root
# differs, the unit-dir resolver decides, so the two always agree.
_ud_target_into() {
  local rest="${1#.geniro/planning/}" x base
  _ud_target=""
  [ "$rest" != "$1" ] || return 0
  x="${rest%%/*}"
  case "$x" in ''|_*|.*) return 0 ;; esac
  _ud_mode_set
  [ "$_ud_mode" = worktree ] || return 0
  _ud_root_into
  if [ "$x" = "$rest" ] && [ ! -d "$_ud_root/$x" ] && [ ! -d "$_ud_main/$x" ]; then return 0; fi
  base="$_ud_root"
  if [ "$_ud_root" != "$_ud_main" ] && [ -e "$_ud_main/$x" ]; then
    _ud_branch="$(git branch --show-current 2>/dev/null || true)"
    _ud_load_head
    _ud_scan_roots "$_ud_root" "$_ud_main"
    _ud_resolve "$_ud_branch" "$_ud_root" "$_ud_main"
    if [ "${_ud_unit##*/}" = "$x" ]; then
      base="${_ud_unit%/*}"
    elif [ ! -e "$_ud_root/$x" ]; then
      base="$_ud_main"
    fi
  fi
  _ud_target="$base/$rest"
}

_ud_planning_target() {
  _ud_target_into "$1"
  printf '%s' "$_ud_target"
}

_geniro_unit_dir() {
  _ud_unit_into "${1-}"
  printf '%s' "$_ud_unit"
}

_geniro_handoff_target() {
  local name="${1-}" d unit branch
  _ud_unit_into "${2-}"
  unit="$_ud_unit"
  branch="$_ud_branch"
  set --
  [ -f "$unit/$name.md" ] && set -- "$unit/$name.md"
  if [ -n "$branch" ] && ! _ud_is_integration "$branch"; then
    while IFS= read -r d; do
      [ -z "$d" ] && continue
      [ "$d" = "$unit" ] && continue
      [ -f "$d/$name.md" ] && set -- "$@" "$d/$name.md"
    done <<EOF
$(_ud_bound_dirs "$branch")
EOF
  fi
  case $# in
    0) printf '%s' "$unit/$name.md" ;;
    1) printf '%s' "$1" ;;
    *) command ls -t -- "$@" 2>/dev/null | head -n 1 | tr -d '\n' ;;
  esac
}

_geniro_handoff_path() {
  local name="${1-}" branch="${2-}" target legacy
  [ -z "$branch" ] && branch="$(git branch --show-current 2>/dev/null || true)"
  target="$(_geniro_handoff_target "$name" "$branch")"
  legacy="$(_geniro_repo_root)/.geniro/state/handoff/from-$name-$(_geniro_branch_slug "$branch").md"
  if [ -f "$target" ]; then
    printf '%s' "$target"
  elif [ -f "$legacy" ]; then
    printf '%s' "$legacy"
  else
    printf '%s' "$target"
  fi
}
