#!/usr/bin/env bash
# Smoke test for lib/clean-task-transients.sh
#
# Run: bash tests/state/clean-task-transients.sh
# Exits non-zero on any failure.
#
# Plugin-developer tooling only — not shipped to user projects.

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck disable=SC1091
source "$REPO_ROOT/lib/clean-task-transients.sh"

TMPDIR="$(mktemp -d)"
trap 'rm -rf "$TMPDIR"' EXIT

TESTS_RUN=0
TESTS_FAILED=0

pass() {
  TESTS_RUN=$((TESTS_RUN + 1))
  echo "PASS: $1"
}

fail() {
  TESTS_RUN=$((TESTS_RUN + 1))
  TESTS_FAILED=$((TESTS_FAILED + 1))
  echo "FAIL: $1" >&2
}

# Build a representative planning task-dir with both transient and durable files.
seed_task_dir() {
  local d="$1"
  mkdir -p "$d"
  # T1 transients (must be removed)
  : > "$d/.kr-out.md"
  : > "$d/.ce-out.md"
  : > "$d/.tr-out.md"
  : > "$d/.spec-challenge-out.md"
  : > "$d/.research-out.md"
  : > "$d/.research-backend.md"          # per-facet
  : > "$d/.research-critique.md"  # Phase 4 critique
  : > "$d/notes.md"
  : > "$d/ui-verify.png"           # superseded name, still swept
  : > "$d/playwright-verify.png"   # legacy name, still swept
  # T1.5 durables (must survive)
  printf 'spec\n'      > "$d/spec.md"
  printf 'state\n'     > "$d/state.md"
  printf 'plan\n'      > "$d/plan-v1.md"
  printf 'milestone\n' > "$d/milestone-1.md"
  printf 'png\n'       > "$d/visual-before.png"
  printf 'png\n'       > "$d/visual-after.png"
  printf 'review\n'    > "$d/review.md"
  printf 'debug\n'     > "$d/debug.md"
  printf 'debug\n'     > "$d/debug-adversarial.md"
  printf 'brief\n'     > "$d/review-brief-2026-01-01.md"
  printf 'answer\n'    > "$d/investigate-some-topic.md"
}

# Test 1: every documented transient is removed.
t1="$TMPDIR/task-clean"
seed_task_dir "$t1"
clean_task_transients "$t1"
leftover=$(find "$t1" -maxdepth 1 \( \
  -name '.kr-out.md' -o -name '.ce-out.md' -o -name '.tr-out.md' \
  -o -name '.spec-challenge-out.md' \
  -o -name '.research-*.md' -o -name 'notes.md' \
  -o -name 'ui-verify.png' -o -name 'playwright-verify.png' \
  \) 2>/dev/null)
if [ -z "$leftover" ]; then
  pass "clean_task_transients — removes all T1 transients (incl. per-facet + critique)"
else
  fail "clean_task_transients — left transients behind: $leftover"
fi

# Test 2: durable artifacts survive.
if [ -f "$t1/spec.md" ] && [ -f "$t1/state.md" ] && [ -f "$t1/plan-v1.md" ] && [ -f "$t1/milestone-1.md" ] \
   && [ -f "$t1/visual-before.png" ] && [ -f "$t1/visual-after.png" ] \
   && [ -f "$t1/review.md" ] && [ -f "$t1/debug.md" ] && [ -f "$t1/debug-adversarial.md" ] \
   && [ -f "$t1/review-brief-2026-01-01.md" ] && [ -f "$t1/investigate-some-topic.md" ]; then
  pass "clean_task_transients — preserves T1.5 durables (spec/state/plan/milestone/visual)"
else
  fail "clean_task_transients — deleted a durable artifact (dir now: $(ls "$t1"))"
fi

# Test 3: the task-dir itself is NOT removed (no rm -rf of the dir).
if [ -d "$t1" ]; then
  pass "clean_task_transients — leaves the task-dir in place"
else
  fail "clean_task_transients — removed the whole task-dir"
fi

# Test 4: missing dir is a silent no-op (rc 0), not an error.
set +e
clean_task_transients "$TMPDIR/does-not-exist"
rc=$?
set -e
if [ "$rc" -eq 0 ]; then
  pass "clean_task_transients — missing dir is a no-op (rc=0)"
else
  fail "clean_task_transients — missing dir returned rc=$rc (expected 0)"
fi

# Test 5: empty arg is a no-op (rc 0) — never operate on cwd.
sentinel="$TMPDIR/sentinel-cwd"
mkdir -p "$sentinel"
: > "$sentinel/.kr-out.md"
set +e
( cd "$sentinel" && clean_task_transients "" )
rc=$?
set -e
if [ "$rc" -eq 0 ] && [ -f "$sentinel/.kr-out.md" ]; then
  pass "clean_task_transients — empty arg is a no-op, never touches cwd"
else
  fail "clean_task_transients — empty arg mishandled (rc=$rc, file present=$([ -f "$sentinel/.kr-out.md" ] && echo yes || echo no))"
fi

# Test 5b: zero-arg call under `set -u` must reach the guard (rc=0), not abort on
# an unbound $1. Run in a subshell so an unfixed helper fails one assertion
# instead of crashing the suite.
set +e
rc=$(set -u; clean_task_transients >/dev/null 2>&1; echo $?)
set -e
if [ "$rc" -eq 0 ]; then
  pass "clean_task_transients — zero-arg under set -u returns 0 (not an unbound crash)"
else
  fail "clean_task_transients — zero-arg under set -u (rc=$rc, expected 0)"
fi

# Test 6: idempotent — second run on an already-clean dir is a no-op.
set +e
clean_task_transients "$t1"
rc=$?
set -e
if [ "$rc" -eq 0 ] && [ -f "$t1/spec.md" ]; then
  pass "clean_task_transients — idempotent on an already-clean dir"
else
  fail "clean_task_transients — second run not idempotent (rc=$rc)"
fi

# Test 7: direct CLI invocation works (BASH_SOURCE==0 entrypoint).
t7="$TMPDIR/task-cli"
seed_task_dir "$t7"
bash "$REPO_ROOT/lib/clean-task-transients.sh" "$t7"
if [ ! -f "$t7/.research-backend.md" ] && [ -f "$t7/spec.md" ]; then
  pass "clean-task-transients.sh — direct CLI invocation cleans transients, keeps durables"
else
  fail "clean-task-transients.sh — direct CLI invocation misbehaved"
fi

# Test 8: a relative .geniro/ dir resolves into main from a linked worktree and
# from a subdirectory of main; an absolute dir is untouched; empty stays a no-op.
mr="$(cd "$(mktemp -d "$TMPDIR/mainroute.XXXXXX")" && pwd -P)"
git init -q -b main "$mr/main"
git -C "$mr/main" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
git -C "$mr/main" worktree add -q "$mr/wt" -b wt 2>/dev/null
mkdir -p "$mr/main/sub"
seed_task_dir "$mr/main/.geniro/planning/t"
seed_task_dir "$mr/wt/.geniro/planning/t"
( cd "$mr/wt" && clean_task_transients ".geniro/planning/t" )
if [ ! -f "$mr/main/.geniro/planning/t/.research-backend.md" ] && [ -f "$mr/main/.geniro/planning/t/spec.md" ] \
   && [ -f "$mr/wt/.geniro/planning/t/.research-backend.md" ]; then
  pass "clean_task_transients — relative .geniro/ dir from a linked worktree cleans main's, not its own"
else
  fail "clean_task_transients — worktree-relative dir was not routed to main"
fi
seed_task_dir "$mr/main/.geniro/planning/t"
( cd "$mr/main/sub" && clean_task_transients "./.geniro/planning/t" )
if [ ! -f "$mr/main/.geniro/planning/t/.research-backend.md" ] && [ -f "$mr/main/.geniro/planning/t/spec.md" ]; then
  pass "clean_task_transients — ./.geniro/ dir from a subdirectory of main cleans main's"
else
  fail "clean_task_transients — subdirectory-relative dir was not routed to main"
fi
( cd "$mr/main/sub" && clean_task_transients "$mr/wt/.geniro/planning/t" )
if [ ! -f "$mr/wt/.geniro/planning/t/.research-backend.md" ]; then
  pass "clean_task_transients — an absolute dir is cleaned as given"
else
  fail "clean_task_transients — absolute dir was not cleaned"
fi
( cd "$mr/wt" && clean_task_transients "" ); rc=$?
if [ "$rc" -eq 0 ]; then pass "clean_task_transients — empty arg stays a no-op rc 0"; else fail "clean_task_transients — empty arg rc=$rc"; fi

# Test 9: GENIRO_PLANNING_ROOT=worktree routes a relative planning ticket dir to
# the worktree; a ticket dir that exists only in main stays in main; mode main
# is unchanged.
pw="$(cd "$(mktemp -d "$TMPDIR/planroute.XXXXXX")" && pwd -P)"
git init -q -b main "$pw/main"
git -C "$pw/main" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
git -C "$pw/main" worktree add -q "$pw/wt" -b feat/pw 2>/dev/null
seed_task_dir "$pw/main/.geniro/planning/t"
seed_task_dir "$pw/wt/.geniro/planning/t"
seed_task_dir "$pw/main/.geniro/planning/only-main"
( cd "$pw/wt" && GENIRO_PLANNING_ROOT=worktree clean_task_transients ".geniro/planning/t" )
if [ ! -f "$pw/wt/.geniro/planning/t/.research-backend.md" ] && [ -f "$pw/main/.geniro/planning/t/.research-backend.md" ]; then
  pass "clean_task_transients — mode worktree: relative ticket dir cleans the worktree's, not main's"
else
  fail "clean_task_transients — mode worktree: ticket dir misrouted"
fi
( cd "$pw/wt" && GENIRO_PLANNING_ROOT=worktree clean_task_transients ".geniro/planning/only-main" )
if [ ! -f "$pw/main/.geniro/planning/only-main/.research-backend.md" ] && [ -f "$pw/main/.geniro/planning/only-main/spec.md" ]; then
  pass "clean_task_transients — mode worktree: a ticket dir that exists only in main is cleaned there"
else
  fail "clean_task_transients — mode worktree: main-only ticket dir not cleaned"
fi
seed_task_dir "$pw/wt/.geniro/planning/t"
( cd "$pw/wt" && clean_task_transients ".geniro/planning/t" )
if [ -f "$pw/wt/.geniro/planning/t/.research-backend.md" ] && [ ! -f "$pw/main/.geniro/planning/t/.research-backend.md" ]; then
  pass "clean_task_transients — mode main: relative ticket dir still resolves to main"
else
  fail "clean_task_transients — mode main: routing changed"
fi

echo
echo "Tests run:    $TESTS_RUN"
echo "Tests failed: $TESTS_FAILED"
[ "$TESTS_FAILED" -eq 0 ]
