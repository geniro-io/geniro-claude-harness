#!/usr/bin/env bash
# Tests for lib/unit-dir.sh (planning root, unit dir, handoff path).
#
# Run: bash tests/state/unit-dir.sh
# Exits non-zero on any failure. Temp git repos only.

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck disable=SC1091
source "$REPO_ROOT/lib/unit-dir.sh"

TMPDIR_BASE="$(cd "$(mktemp -d)" && pwd -P)"
ORIGINAL_PWD="$PWD"
trap 'cd "$ORIGINAL_PWD"; rm -rf "$TMPDIR_BASE"' EXIT

TESTS_RUN=0
TESTS_FAILED=0
pass() { TESTS_RUN=$((TESTS_RUN + 1)); echo "PASS: $1"; }
fail() { TESTS_RUN=$((TESTS_RUN + 1)); TESTS_FAILED=$((TESTS_FAILED + 1)); echo "FAIL: $1" >&2; }
check() { # name got want
  if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (got '$2', want '$3')"; fi
}

# New repo with one commit on main; `.geniro/` gitignored unless $1 = tracked.
new_repo() {
  local d
  d="$(mktemp -d "$TMPDIR_BASE/repo.XXXXXX")"
  cd "$d" || return 1
  git init -q -b main
  [ "${1:-}" = tracked ] || printf '.geniro/\n' > .gitignore
  git add -A 2>/dev/null
  git -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
  d="$(pwd -P)"
  PLAN="$d/.geniro/planning"
  mkdir -p "$PLAN"
  REPO="$d"
}

seed() { # <dir-name> <file> <branch>
  mkdir -p "$PLAN/$1"
  printf -- '---\ntier: T1\nbranch: %s\n---\nbody\n' "$3" > "$PLAN/$1/$2"
}

new_repo
git checkout -q -b feat/work
check "integration branch maps to its slug dir" "$(_geniro_unit_dir main)" "$PLAN/main"
check "master is an integration branch" "$(_geniro_unit_dir master)" "$PLAN/master"
seed some-task state.md '"feat/work"'
check "binding via state.md (quoted value)" "$(_geniro_unit_dir)" "$PLAN/some-task"

new_repo
git checkout -q -b feat/other
seed review-dir review.md feat/other
check "binding via review.md" "$(_geniro_unit_dir)" "$PLAN/review-dir"

new_repo
seed old-bind state.md feat/dup
seed new-bind debug.md feat/dup
touch -t 202001010000 "$PLAN/old-bind/state.md"
check "several bindings: newest wins" "$(_geniro_unit_dir feat/dup)" "$PLAN/new-bind"

new_repo
seed my-feature state.md main
check "plan dir with branch: main is unbound, matched by stripped name" "$(_geniro_unit_dir feat/my-feature)" "$PLAN/my-feature"
check "unbound dir also matched for a 3-segment branch via full slug only" "$(_geniro_unit_dir a/b/my-feature)" "$PLAN/a-b-my-feature"

new_repo
seed x state.md feat/x
check "feat/x lands in dir bound to it" "$(_geniro_unit_dir feat/x)" "$PLAN/x"
check "fix/x does not land in feat/x's dir" "$(_geniro_unit_dir fix/x)" "$PLAN/fix-x"

new_repo
mkdir -p "$PLAN/ci-1088-add-thing"
check "ticket match, one candidate" "$(_geniro_unit_dir feat/CI-1088-other-words)" "$PLAN/ci-1088-add-thing"
mkdir -p "$PLAN/ci-1088-second"
check "ticket match, two candidates falls through to name" "$(_geniro_unit_dir feat/CI-1088-other-words)" "$PLAN/ci-1088-other-words"

new_repo
check "fallback naming: two segments drop the prefix" "$(_geniro_unit_dir feat/new-thing)" "$PLAN/new-thing"
check "fallback naming: one segment keeps the slug" "$(_geniro_unit_dir solo)" "$PLAN/solo"
check "fallback naming: three segments keep the full slug" "$(_geniro_unit_dir a/b/c)" "$PLAN/a-b-c"
seed new-thing state.md fix/new-thing
check "fallback uses full slug when T is bound to another branch" "$(_geniro_unit_dir feat/new-thing)" "$PLAN/feat-new-thing"

new_repo
git checkout -q --detach
got="$(_geniro_unit_dir)"
case "$got" in
  "$PLAN"/detached-*) pass "detached HEAD maps to detached-<sha> dir" ;;
  *) fail "detached HEAD (got '$got')" ;;
esac

new_repo
git checkout -q -b feat/wt
wt="$TMPDIR_BASE/linked-ignored"
git worktree add -q "$wt" -b feat/in-wt
wt="$(cd "$wt" && pwd -P)"
check "planning root from linked worktree with .geniro ignored is the primary" "$(cd "$wt" && _geniro_planning_root)" "$REPO/.geniro/planning"
check "planning root from the primary itself" "$(_geniro_planning_root)" "$REPO/.geniro/planning"

new_repo tracked
wt="$TMPDIR_BASE/linked-tracked"
git worktree add -q "$wt" -b feat/in-wt
wt="$(cd "$wt" && pwd -P)"
check "planning root from linked worktree with tracked planning is still the primary" "$(cd "$wt" && _geniro_planning_root)" "$REPO/.geniro/planning"

new_repo
check "state dir for a named branch" "$(_geniro_state_dir debug feat/My_Branch)" "$REPO/.geniro/state/debug/feat-my-branch"
git checkout -q -b feat/cur
check "state dir defaults to the current branch" "$(_geniro_state_dir resolve)" "$REPO/.geniro/state/resolve/feat-cur"
check "state dir with no skill prints nothing" "$(_geniro_state_dir)" ""
if [ ! -e "$REPO/.geniro/state" ]; then pass "state dir is never created"; else fail "state dir was created"; fi
git checkout -q --detach
got="$(_geniro_state_dir debug)"
case "$got" in
  "$REPO/.geniro/state/debug/detached-"*) pass "state dir on detached HEAD uses detached-<sha>" ;;
  *) fail "state dir on detached HEAD (got '$got')" ;;
esac
git checkout -q feat/cur
wt="$TMPDIR_BASE/linked-state"
git worktree add -q "$wt" -b feat/state-wt
wt="$(cd "$wt" && pwd -P)"
check "state dir from a linked worktree lands in main" "$(cd "$wt" && _geniro_state_dir debug)" "$REPO/.geniro/state/debug/feat-state-wt"

nogit="$(mktemp -d "$TMPDIR_BASE/nogit.XXXXXX")"
got="$(cd "$nogit" && _geniro_planning_root)"
check "non-git planning root falls back to the repo-root walk" "$got" "$(cd "$nogit" && _geniro_repo_root)/.geniro/planning"

new_repo
git checkout -q -b feat/hp
unit="$(_geniro_unit_dir)"
check "handoff path: neither exists -> unit path" "$(_geniro_handoff_path review)" "$unit/review.md"
mkdir -p "$REPO/.geniro/state/handoff"
: > "$REPO/.geniro/state/handoff/from-review-feat-hp.md"
check "handoff path: legacy only -> legacy path" "$(_geniro_handoff_path review)" "$REPO/.geniro/state/handoff/from-review-feat-hp.md"
mkdir -p "$unit"
: > "$unit/review.md"
check "handoff path: new exists -> new path" "$(_geniro_handoff_path review)" "$unit/review.md"
check "handoff path: explicit branch arg" "$(_geniro_handoff_path debug-adversarial feat/hp)" "$unit/debug-adversarial.md"

new_repo
git checkout -q -b feat/x
seed x debug.md feat/x
seed fix-null-crash state.md feat/x
touch -t 202001010000 "$PLAN/x/debug.md"
check "two dirs bound: debug handoff found in the older dir" "$(_geniro_handoff_path debug)" "$PLAN/x/debug.md"
check "two dirs bound: producer targets the dir holding debug.md" "$(_geniro_handoff_target debug)" "$PLAN/x/debug.md"
check "two dirs bound: unit dir is the newest bound" "$(_geniro_unit_dir)" "$PLAN/fix-null-crash"
check "two dirs bound: no review.md -> unit dir target" "$(_geniro_handoff_target review)" "$PLAN/fix-null-crash/review.md"
seed fix-null-crash review.md feat/x
touch -t 202001010000 "$PLAN/fix-null-crash/review.md"
seed x review.md feat/x
check "two dirs bound: newest review.md wins" "$(_geniro_handoff_target review)" "$PLAN/x/review.md"

new_repo
git checkout -q -b feat/tg
unit="$(_geniro_unit_dir)"
check "handoff target: nothing anywhere -> unit path" "$(_geniro_handoff_target debug)" "$unit/debug.md"
mkdir -p "$REPO/.geniro/state/handoff"
: > "$REPO/.geniro/state/handoff/from-debug-feat-tg.md"
check "handoff target: legacy only -> unit path" "$(_geniro_handoff_target debug)" "$unit/debug.md"
check "handoff path: legacy only -> legacy path" "$(_geniro_handoff_path debug)" "$REPO/.geniro/state/handoff/from-debug-feat-tg.md"

# --- GENIRO_PLANNING_ROOT: ticket folders in the linked worktree -------------
wtmode() { GENIRO_PLANNING_ROOT=worktree "$@"; }

new_repo
WT="$TMPDIR_BASE/linked-planroot"
git worktree add -q "$WT" -b feat/tk-1-x
WT="$(cd "$WT" && pwd -P)"
check "mode: unset is main" "$(_geniro_planning_mode)" "main"
check "mode: empty is main" "$(GENIRO_PLANNING_ROOT='' _geniro_planning_mode)" "main"
check "mode: main" "$(GENIRO_PLANNING_ROOT=main _geniro_planning_mode)" "main"
check "mode: worktree" "$(wtmode _geniro_planning_mode)" "worktree"
errf="$TMPDIR_BASE/mode-err"
got="$(GENIRO_PLANNING_ROOT=nope _geniro_planning_mode 2>"$errf")"
check "mode: garbage behaves as main" "$got" "main"
check "mode: garbage warns once on stderr" "$(cat "$errf")" "geniro: GENIRO_PLANNING_ROOT='nope' is not main or worktree — ticket folders stay in the main checkout."
check "garbage planning root is the main checkout's" "$(GENIRO_PLANNING_ROOT=nope _geniro_planning_root feat/tk-1-x 2>/dev/null)" "$PLAN"
check "mode main: planning root ignores the branch argument" "$(_geniro_planning_root feat/tk-1-x)" "$PLAN"

check "mode worktree: root of a branch checked out in the worktree (from main)" "$(wtmode _geniro_planning_root feat/tk-1-x)" "$WT/.geniro/planning"
check "mode worktree: same answer from the linked worktree" "$(cd "$WT" && wtmode _geniro_planning_root feat/tk-1-x)" "$WT/.geniro/planning"
check "mode worktree: current branch default from the linked worktree" "$(cd "$WT" && wtmode _geniro_planning_root)" "$WT/.geniro/planning"
check "mode worktree: an integration branch stays in main" "$(cd "$WT" && wtmode _geniro_planning_root main)" "$PLAN"
check "mode worktree: a branch with no worktree stays in main" "$(wtmode _geniro_planning_root feat/nowhere)" "$PLAN"
check "mode worktree: a branch checked out in main itself stays in main" "$(git checkout -q -b feat/in-main && wtmode _geniro_planning_root feat/in-main; git checkout -q main)" "$PLAN"
check "mode worktree: current branch in main is main's root" "$(wtmode _geniro_planning_root)" "$PLAN"
git -C "$WT" checkout -q --detach
git -C "$WT" checkout -q --detach
check "mode worktree: detached HEAD in a linked worktree uses that worktree's root" "$(cd "$WT" && wtmode _geniro_planning_root)" "$WT/.geniro/planning"
mkdir -p "$WT/.geniro/planning/tk-1-x"
check "mode worktree: detached, a write to an existing worktree ticket stays in the worktree" "$(cd "$WT" && wtmode _ud_planning_target .geniro/planning/tk-1-x/state.md)" "$WT/.geniro/planning/tk-1-x/state.md"
rmdir "$WT/.geniro/planning/tk-1-x"
git -C "$WT" checkout -q feat/tk-1-x
git checkout -q --detach
check "mode worktree: detached HEAD in the main checkout is main's root" "$(wtmode _geniro_planning_root)" "$PLAN"
git checkout -q main

check "mode worktree: new unit is created in the worktree root" "$(wtmode _geniro_unit_dir feat/tk-1-x)" "$WT/.geniro/planning/tk-1-x"
check "mode worktree: same unit dir from the linked worktree" "$(cd "$WT" && wtmode _geniro_unit_dir)" "$WT/.geniro/planning/tk-1-x"
check "mode main: unit dir stays in main" "$(cd "$WT" && _geniro_unit_dir)" "$PLAN/tk-1-x"
check "mode worktree: integration branch unit dir is main's" "$(cd "$WT" && wtmode _geniro_unit_dir main)" "$PLAN/main"

seed early-start state.md feat/tk-1-x
check "mode worktree: a unit bound to the branch in main (started before the switch) is still found" "$(cd "$WT" && wtmode _geniro_unit_dir)" "$PLAN/early-start"
mkdir -p "$WT/.geniro/planning/tk-1-x"
check "mode worktree: an unbound dir by name in the worktree does not beat the main binding" "$(cd "$WT" && wtmode _geniro_unit_dir)" "$PLAN/early-start"
mkdir -p "$WT/.geniro/planning/in-wt"
printf -- '---\ntier: T1\nbranch: feat/tk-1-x\n---\n' > "$WT/.geniro/planning/in-wt/state.md"
check "mode worktree: a binding in the worktree root is searched before main" "$(cd "$WT" && wtmode _geniro_unit_dir)" "$WT/.geniro/planning/in-wt"
check "mode main: binding in main wins, worktree dirs are not searched" "$(cd "$WT" && _geniro_unit_dir)" "$PLAN/early-start"

check "mode worktree: handoff target is the newest bound review.md across both roots (none yet -> unit/review.md)" "$(cd "$WT" && wtmode _geniro_handoff_target review)" "$WT/.geniro/planning/in-wt/review.md"
: > "$PLAN/early-start/review.md"
check "mode worktree: handoff target finds a review.md in main" "$(cd "$WT" && wtmode _geniro_handoff_target review)" "$PLAN/early-start/review.md"
check "mode worktree: handoff path follows the target" "$(cd "$WT" && wtmode _geniro_handoff_path review)" "$PLAN/early-start/review.md"
: > "$WT/.geniro/planning/in-wt/review.md"
check "mode worktree: newest review.md wins across roots" "$(cd "$WT" && wtmode _geniro_handoff_target review)" "$WT/.geniro/planning/in-wt/review.md"

new_repo
git worktree add -q "$TMPDIR_BASE/linked-fresh" -b feat/fresh-2
WT2="$(cd "$TMPDIR_BASE/linked-fresh" && pwd -P)"
check "mode worktree: fresh ticket handoff target is in the worktree" "$(cd "$WT2" && wtmode _geniro_handoff_target debug)" "$WT2/.geniro/planning/fresh-2/debug.md"
check "mode worktree: state dir stays in main" "$(cd "$WT2" && wtmode _geniro_state_dir debug)" "$REPO/.geniro/state/debug/feat-fresh-2"
check "mode worktree: underscore planning files resolve to main" "$(cd "$WT2" && wtmode _ud_planning_target .geniro/planning/_FEATURES.md)" ""
check "mode worktree: a ticket path resolves to the worktree" "$(cd "$WT2" && wtmode _ud_planning_target .geniro/planning/fresh-2/state.md)" "$WT2/.geniro/planning/fresh-2/state.md"

# Router and resolver agree: a plan authored on main, implemented in a worktree.
new_repo
git worktree add -q "$TMPDIR_BASE/linked-agree" -b feat/ci-1-x
WT3="$(cd "$TMPDIR_BASE/linked-agree" && pwd -P)"
seed ci-1-x state.md main
agree() { # label: router and _geniro_unit_dir name the same folder
  local u
  u="$(cd "$WT3" && wtmode _geniro_unit_dir)"
  check "$1" "$(cd "$WT3" && wtmode _ud_planning_target ".geniro/planning/${u##*/}/f.md")" "$u/f.md"
}
check "mode worktree: a main plan bound to main is found by name from the worktree" "$(cd "$WT3" && wtmode _geniro_unit_dir)" "$PLAN/ci-1-x"
agree "router agrees: folder only in main"
mkdir -p "$WT3/.geniro/planning/ci-1-x"
check "mode worktree: the worktree's own folder wins by name" "$(cd "$WT3" && wtmode _geniro_unit_dir)" "$WT3/.geniro/planning/ci-1-x"
agree "router agrees: folder in both roots"
printf -- '---\ntier: T1\nbranch: feat/other\n---\n' > "$WT3/.geniro/planning/ci-1-x/state.md"
agree "router agrees: worktree folder bound to another branch, main folder usable"
rm -rf "$WT3/.geniro/planning/ci-1-x" "$PLAN/ci-1-x"
agree "router agrees: no folder yet"
check "mode worktree: a top-level planning file keeps main routing" "$(cd "$WT3" && wtmode _ud_planning_target .geniro/planning/notes.md)" ""
check "mode main: the router prints nothing" "$(cd "$WT3" && _ud_planning_target .geniro/planning/ci-1-x/f.md)" ""
check "mode worktree: a dot-prefixed folder keeps main routing" "$(cd "$WT3" && wtmode _ud_planning_target .geniro/planning/.cache/f.md)" ""

# One public call warns at most once on stderr.
warns="$(cd "$WT3" && GENIRO_PLANNING_ROOT=nope _geniro_unit_dir 2>&1 >/dev/null | wc -l | tr -d ' ')"
check "invalid mode: one _geniro_unit_dir call warns once" "$warns" "1"
warns="$(cd "$WT3" && GENIRO_PLANNING_ROOT=nope _geniro_handoff_target review 2>&1 >/dev/null | wc -l | tr -d ' ')"
check "invalid mode: one _geniro_handoff_target call warns once" "$warns" "1"

# A branch checked out in the main checkout never moves the folder, in any layout.
new_repo
git checkout -q -b feat/sep-1
check "mode worktree: plain repo, branch in main stays in main" "$(wtmode _geniro_planning_root feat/sep-1)" "$PLAN"
SRC="$TMPDIR_BASE/sm-src"
mkdir -p "$SRC"
( cd "$SRC" && git init -q -b main && git -c user.email=t@t -c user.name=t commit -q --allow-empty -m init )
SUP="$TMPDIR_BASE/sm-super"
mkdir -p "$SUP"
( cd "$SUP" && git init -q -b main && git -c user.email=t@t -c user.name=t commit -q --allow-empty -m init \
  && git -c protocol.file.allow=always -c user.email=t@t -c user.name=t submodule add -q "$SRC" sub 2>/dev/null )
cd "$SUP/sub" || exit 1
git checkout -q -b feat/sub-1
want="$(_geniro_repo_root)/.geniro/planning"
got="$(wtmode _geniro_planning_root feat/sub-1)"
check "mode worktree: submodule, branch in its main checkout is the main planning dir" "$got" "$want"
case "$got" in */.git/*) fail "submodule planning root is inside a git dir ($got)" ;; *) pass "submodule planning root is outside any git dir" ;; esac
SEP="$TMPDIR_BASE/sep-checkout"
mkdir -p "$SEP"
git init -q -b main --separate-git-dir "$TMPDIR_BASE/sep-gitdir" "$SEP"
cd "$SEP" || exit 1
git -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
git checkout -q -b feat/sep-2
got="$(wtmode _geniro_planning_root feat/sep-2)"
check "mode worktree: --separate-git-dir, branch in main is the checkout's planning dir" "$got" "$(_geniro_repo_root)/.geniro/planning"
case "$got" in "$TMPDIR_BASE/sep-gitdir"*) fail "separate-git-dir planning root is inside the git dir ($got)" ;; *) pass "separate-git-dir planning root is outside the git dir" ;; esac
cd "$ORIGINAL_PWD" || exit 1

echo
echo "Tests run:    $TESTS_RUN"
echo "Tests failed: $TESTS_FAILED"
[ "$TESTS_FAILED" -eq 0 ]
