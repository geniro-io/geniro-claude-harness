#!/usr/bin/env bash
# Smoke test for hooks/session-start-restore.sh (SessionStart hook).
#
# Run: bash tests/hooks/session-start-restore.sh
#
# Coverage:
#   - All 4 source paths (compact / resume / startup / clear).
#   - Tier-1 slug match + Tier-2 frontmatter `branch:` fallback.
#   - Cold startup (no active task) — systemMessage suppression.
#   - Validation pass / fail / skipped (CLAUDE_PLUGIN_ROOT misset).
#   - Block 5 non-resumable rendering (per-action-type + fallback).
#   - Block 5b errors (resolved-filter).
#   - Block 5c open questions (resolved-filter).
#   - Block 5d approvals (no filter).
#   - Block 5d `classes_shown` (renders inline-flow value; absent renders nothing).
#   - Empty-list cases (no false Block emissions).

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HOOK="$REPO_ROOT/hooks/session-start-restore.sh"

TMPDIR_BASE="$(mktemp -d)"
ORIGINAL_PWD="$PWD"
trap 'cd "$ORIGINAL_PWD"; rm -rf "$TMPDIR_BASE"' EXIT

TESTS_RUN=0
TESTS_FAILED=0
pass() { TESTS_RUN=$((TESTS_RUN + 1)); echo "PASS: $1"; }
fail() { TESTS_RUN=$((TESTS_RUN + 1)); TESTS_FAILED=$((TESTS_FAILED + 1)); echo "FAIL: $1" >&2; }

# Run hook with given source + cwd; emit raw stdout (caller pipes to jq).
run_hook() {
  local source="$1" sandbox="$2"
  printf '{"source":"%s","cwd":"%s"}' "$source" "$sandbox" \
    | CLAUDE_PLUGIN_ROOT="$REPO_ROOT" bash "$HOOK"
}

# Build a sandbox with a valid state.md under branch `feature/x`.
new_sandbox() {
  local d; d="$(mktemp -d "$TMPDIR_BASE/sandbox.XXXXXXXXXX")"
  mkdir -p "$d"
  cd "$d" || return 1
  git init -q
  git checkout -q -b "feature/x" 2>/dev/null
  mkdir -p .geniro/planning/feature-x
  cat > .geniro/planning/feature-x/state.md <<'EOF'
---
tier: T1
producer: implement
schema-version: 1
branch: feature/x
timestamp: 2026-05-19T15:00:00Z
phase: implement
status: in-progress
non-resumable-actions: []
---

## Phase log
- analyze done
EOF
  echo "$d"
}

# ---------------------------------------------------------------------------
# 1. clear source → silent (exit 0, no output)
# ---------------------------------------------------------------------------

sandbox=$(new_sandbox)
out=$(run_hook clear "$sandbox")
if [ -z "$out" ]; then
  pass "clear source produces no output"
else
  fail "clear source should be silent — got: $out"
fi

# ---------------------------------------------------------------------------
# 2. compact source → all blocks fire when state.md is valid
# ---------------------------------------------------------------------------

sandbox=$(new_sandbox)
out=$(run_hook compact "$sandbox")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')
sm=$(echo "$out" | jq -r '.systemMessage // ""')

grep -q "Context was compressed by compaction" <<<"$ac" \
  && pass "compact: Block 1 prefix" \
  || fail "compact: Block 1 prefix missing"

grep -q "instructions/implement.md" <<<"$ac" \
  && pass "compact: Block 2 active-skill instructions pointer" \
  || fail "compact: active-skill pointer missing"

grep -q "state.md" <<<"$ac" \
  && pass "compact: Block 2 state.md pointer (validation passed)" \
  || fail "compact: state.md pointer missing"

grep -q "Resume steps:" <<<"$ac" \
  && pass "compact: Block 6 resume protocol header" \
  || fail "compact: Block 6 missing"

grep -q "active task: feature-x · skill: /implement · branch: feature/x · phase: implement · non-resumable: 0" <<<"$sm" \
  && pass "compact: systemMessage shape (task/skill/branch/phase/non-resumable)" \
  || fail "compact: systemMessage shape wrong — '$sm'"

# ---------------------------------------------------------------------------
# 3. resume source → "Restoring from prior session" prefix
# ---------------------------------------------------------------------------

sandbox=$(new_sandbox)
out=$(run_hook resume "$sandbox")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')
grep -q "Restoring from prior session" <<<"$ac" \
  && pass "resume: Block 1 phrasing" \
  || fail "resume: Block 1 phrasing missing"

# ---------------------------------------------------------------------------
# 4. startup source with active task → "Active task detected"
# ---------------------------------------------------------------------------

sandbox=$(new_sandbox)
out=$(run_hook startup "$sandbox")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')
sm=$(echo "$out" | jq -r '.systemMessage // ""')

grep -q "Active task detected at startup" <<<"$ac" \
  && pass "startup with task: Block 1 phrasing" \
  || fail "startup with task: Block 1 missing"

[ -n "$sm" ] \
  && pass "startup with task: systemMessage emitted" \
  || fail "startup with task: systemMessage suppressed (should be emitted)"

# ---------------------------------------------------------------------------
# 5. startup source with NO active task → cold-startup phrasing,
#    Block 6 suppressed, systemMessage suppressed.
# ---------------------------------------------------------------------------

sandbox="$TMPDIR_BASE/cold-$$"
mkdir -p "$sandbox" && cd "$sandbox" && git init -q && git checkout -q -b "fresh" 2>/dev/null || exit 1
out=$(run_hook startup "$sandbox")
sm=$(echo "$out" | jq -r '.systemMessage // ""')
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')

[ -z "$sm" ] \
  && pass "cold startup: systemMessage suppressed" \
  || fail "cold startup: systemMessage should be suppressed — '$sm'"

# Block 1 phrasing — must NOT claim a task was detected.
if grep -q "Active task detected" <<<"$ac"; then
  fail "cold startup: Block 1 says 'Active task detected' (must omit)"
else
  pass "cold startup: Block 1 omits 'Active task detected'"
fi

grep -q "no in-flight task" <<<"$ac" \
  && pass "cold startup: Block 1 cold-startup phrasing fires" \
  || fail "cold startup: Block 1 cold-startup phrasing missing"

# Block 6 — entire resume protocol must be suppressed (no active task,
# so no "active task" block). State.md / spec.md / plan.md references would
# be meaningless.
if grep -q "Resume steps:" <<<"$ac"; then
  fail "cold startup: Block 6 should be suppressed (no active task)"
else
  pass "cold startup: Block 6 suppressed"
fi
if grep -q "Read state.md" <<<"$ac"; then
  fail "cold startup: should not reference state.md (no active task)"
else
  pass "cold startup: no state.md reference"
fi

# ---------------------------------------------------------------------------
# 6. Validation FAIL → Block 3, state.md pointer suppressed
# ---------------------------------------------------------------------------

sandbox=$(new_sandbox)
# Corrupt the state.md by removing the frontmatter opener.
cat > "$sandbox/.geniro/planning/feature-x/state.md" <<'EOF'
not-a-frontmatter
foo: bar
EOF

out=$(run_hook compact "$sandbox")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')

grep -q "STATE FILE FAILED VALIDATION" <<<"$ac" \
  && pass "validation fail: Block 3 fires" \
  || fail "validation fail: Block 3 missing"

# State.md pointer should NOT appear under "- " bullets (only instructions trio).
if echo "$ac" | grep -E "^- .*state\.md$" >/dev/null; then
  fail "validation fail: state.md pointer should be suppressed"
else
  pass "validation fail: state.md pointer suppressed"
fi

# ---------------------------------------------------------------------------
# 7. Helper missing → Block 4 fires (validation skipped)
# ---------------------------------------------------------------------------

sandbox=$(new_sandbox)
out=$(printf '{"source":"compact","cwd":"%s"}' "$sandbox" \
  | CLAUDE_PLUGIN_ROOT=/tmp/no-such-dir-$$ bash "$HOOK")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')

grep -q "Helpers not installed" <<<"$ac" \
  && pass "helper missing: Block 4 fires" \
  || fail "helper missing: Block 4 missing"

# ---------------------------------------------------------------------------
# 8. Tier-2 fallback — task-dir name differs from slug
# ---------------------------------------------------------------------------

sandbox="$TMPDIR_BASE/tier2-$$"
mkdir -p "$sandbox" && cd "$sandbox" && git init -q && git checkout -q -b "feature/y" 2>/dev/null || exit 1
# Put state.md in a task-dir that does NOT match slug "feature-y" — Tier-1 must miss,
# Tier-2 frontmatter `branch:` grep must find it.
mkdir -p .geniro/planning/different-name
cat > .geniro/planning/different-name/state.md <<'EOF'
---
tier: T1
producer: refactor
schema-version: 1
branch: feature/y
timestamp: 2026-05-19T15:00:00Z
phase: rewrite
status: in-progress
non-resumable-actions: []
---

body
EOF

out=$(run_hook compact "$sandbox")
sm=$(echo "$out" | jq -r '.systemMessage // ""')
grep -q "active task: different-name · skill: /refactor · branch: feature/y · phase: rewrite" <<<"$sm" \
  && pass "tier-2 fallback: branch grep finds non-slug task-dir" \
  || fail "tier-2 fallback failed — sm='$sm'"

# ---------------------------------------------------------------------------
# 9. Block 5 — structured non-resumable rendering
# ---------------------------------------------------------------------------

sandbox=$(new_sandbox)
cat > "$sandbox/.geniro/planning/feature-x/state.md" <<'EOF'
---
tier: T1
producer: implement
schema-version: 1
branch: feature/x
timestamp: 2026-05-19T15:00:00Z
phase: ship
status: in-progress
non-resumable-actions:
  - action: git-push
    target: origin/feature/x
    ref: a3f9e2
    completed-at: 2026-05-19T14:32:00Z
  - action: pr-comment-posted
    pr: 142
    comment-id: 1834720
    completed-at: 2026-05-19T14:35:00Z
  - action: custom-unknown
    completed-at: 2026-05-19T14:40:00Z
---

body
EOF

out=$(run_hook compact "$sandbox")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')

grep -q "git-push (target: origin/feature/x, ref: a3f9e2" <<<"$ac" \
  && pass "Block 5: git-push structured rendering" \
  || fail "Block 5: git-push not rendered correctly"

grep -q "pr-comment-posted (pr: 142, comment-id: 1834720" <<<"$ac" \
  && pass "Block 5: pr-comment-posted rendering" \
  || fail "Block 5: pr-comment-posted not rendered correctly"

grep -q "custom-unknown (completed:" <<<"$ac" \
  && pass "Block 5: unknown-action fallback" \
  || fail "Block 5: unknown-action fallback missing"

# slack-notify-sent + release-tagged rendering.
sandbox=$(new_sandbox)
cat > "$sandbox/.geniro/planning/feature-x/state.md" <<'EOF'
---
tier: T1
producer: implement
schema-version: 1
branch: feature/x
timestamp: 2026-05-19T15:00:00Z
phase: ship
status: in-progress
non-resumable-actions:
  - action: slack-notify-sent
    channel: "#deploys"
    ts: 1747393200.123456
    completed-at: 2026-05-19T14:40:00Z
  - action: release-tagged
    tag: v1.85.0
    completed-at: 2026-05-19T14:45:00Z
---

body
EOF

out=$(run_hook compact "$sandbox")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')

grep -q "slack-notify-sent (channel: #deploys, ts: 1747393200.123456" <<<"$ac" \
  && pass "Block 5: slack-notify-sent structured rendering" \
  || fail "Block 5: slack-notify-sent not rendered correctly"

grep -q "release-tagged (tag: v1.85.0, completed:" <<<"$ac" \
  && pass "Block 5: release-tagged structured rendering" \
  || fail "Block 5: release-tagged not rendered correctly"

# pr-comment-amended rendering (review post-posting overturn reconciliation).
sandbox=$(new_sandbox)
cat > "$sandbox/.geniro/planning/feature-x/state.md" <<'EOF'
---
tier: T1
producer: review
schema-version: 1
branch: feature/x
timestamp: 2026-05-19T15:00:00Z
phase: action-gate
status: in-progress
non-resumable-actions:
  - action: pr-comment-amended
    pr-ref: owner/repo#2811
    comment-id: 123456789
    kind: delete
    completed-at: 2026-05-19T14:50:00Z
---

body
EOF

out=$(run_hook compact "$sandbox")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')

grep -q "pr-comment-amended (pr: owner/repo#2811, comment-id: 123456789, kind: delete, completed:" <<<"$ac" \
  && pass "Block 5: pr-comment-amended structured rendering" \
  || fail "Block 5: pr-comment-amended not rendered correctly"

# ---------------------------------------------------------------------------
# 10. Block 5b — Errors (resolved filter)
# ---------------------------------------------------------------------------

sandbox=$(new_sandbox)
cat > "$sandbox/.geniro/planning/feature-x/state.md" <<'EOF'
---
tier: T1
producer: implement
schema-version: 1
branch: feature/x
timestamp: 2026-05-19T15:00:00Z
phase: implement
status: in-progress
non-resumable-actions: []
---

## Errors
- ts: 2026-05-19T10:42:00Z
  tool: Bash
  detail: "npm test"
  error: "TypeError"
  attempted_fix: "added dep"
  resolved: false
- ts: 2026-05-19T11:00:00Z
  tool: Bash
  detail: "npm lint"
  error: "missing semi"
  attempted_fix: "added semi"
  resolved: true
EOF

out=$(run_hook compact "$sandbox")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')

grep -q "ERRORS ENCOUNTERED IN PRIOR TURNS" <<<"$ac" \
  && pass "Block 5b: header fires" \
  || fail "Block 5b: header missing"

grep -q "npm test" <<<"$ac" \
  && pass "Block 5b: unresolved error renders" \
  || fail "Block 5b: unresolved error missing"

if grep -q "missing semi" <<<"$ac"; then
  fail "Block 5b: resolved entry leaked (should be filtered)"
else
  pass "Block 5b: resolved entry filtered out"
fi

# ---------------------------------------------------------------------------
# 11. Block 5c — Open Questions (resolved filter)
# ---------------------------------------------------------------------------

sandbox=$(new_sandbox)
cat > "$sandbox/.geniro/planning/feature-x/state.md" <<'EOF'
---
tier: T1
producer: implement
schema-version: 1
branch: feature/x
timestamp: 2026-05-19T15:00:00Z
phase: implement
status: in-progress
non-resumable-actions: []
---

## Open Questions
- ts: 2026-05-19T10:30:00Z
  asked_in_phase: analyze
  question: "What OAuth provider?"
  resolved: false
- ts: 2026-05-19T10:31:00Z
  asked_in_phase: analyze
  question: "Old question"
  resolved: true
EOF

out=$(run_hook compact "$sandbox")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')

grep -q "PENDING QUESTIONS FROM PRIOR TURN" <<<"$ac" \
  && pass "Block 5c: header fires" \
  || fail "Block 5c: header missing"

grep -q "What OAuth provider" <<<"$ac" \
  && pass "Block 5c: unresolved question renders" \
  || fail "Block 5c: unresolved question missing"

if grep -q "Old question" <<<"$ac"; then
  fail "Block 5c: resolved entry leaked"
else
  pass "Block 5c: resolved entry filtered"
fi

# ---------------------------------------------------------------------------
# 11b. Block 5c — an entry whose question text is missing, empty, or
#      whitespace-only is dropped entirely, not rendered as a bare "?". The
#      body-YAML parser turns ANY bullet containing a colon into an entry, so
#      a foreign/unrelated bullet with no `question:` key at all must also be
#      filtered — not just an explicit `question: ""`.
# ---------------------------------------------------------------------------

sandbox=$(new_sandbox)
cat > "$sandbox/.geniro/planning/feature-x/state.md" <<'EOF'
---
tier: T1
producer: implement
schema-version: 1
branch: feature/x
timestamp: 2026-05-19T15:00:00Z
phase: implement
status: in-progress
non-resumable-actions: []
---

## Open Questions
- ts: 2026-05-19T10:30:00Z
  asked_in_phase: analyze
  question: ""
  resolved: false
- ts: 2026-05-19T10:31:00Z
  asked_in_phase: analyze
  question: "   "
  resolved: false
- ts: 2026-05-19T10:32:00Z
  asked_in_phase: analyze
  resolved: false
EOF

out=$(run_hook compact "$sandbox")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')

if grep -q "PENDING QUESTIONS" <<<"$ac"; then
  fail "Block 5c: header fired for entries with no real question text"
else
  pass "Block 5c: header suppressed when every entry has no question text"
fi

if grep -qE '^\s*-\s*"\?"\s*$' <<<"$ac"; then
  fail "Block 5c: a bare \"?\" bullet was surfaced (empty/missing question text)"
else
  pass "Block 5c: no bare \"?\" bullet surfaced"
fi

# ---------------------------------------------------------------------------
# 12. Block 5d — Approvals (no filter)
# ---------------------------------------------------------------------------

sandbox=$(new_sandbox)
cat > "$sandbox/.geniro/planning/feature-x/state.md" <<'EOF'
---
tier: T1
producer: implement
schema-version: 1
branch: feature/x
timestamp: 2026-05-19T15:00:00Z
phase: ship
status: in-progress
non-resumable-actions: []
approvals:
  - category: ship_mode
    picked: "open PR"
    at: 2026-05-19T14:00:00Z
    asked_in_phase: ship
  - category: implement_workspace_setup
    picked: "Git worktree"
    source: default
    at: 2026-05-19T13:00:00Z
    asked_in_phase: analyze
  - category: ship_mode_preset
    picked: "draft"
    source: launch_config
    at: 2026-05-19T13:30:00Z
    asked_in_phase: analyze
---

body
EOF

out=$(run_hook compact "$sandbox")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')

grep -q "DECISIONS ALREADY MADE" <<<"$ac" \
  && pass "Block 5d: header fires" \
  || fail "Block 5d: header missing"

grep -q '\[ship_mode\] User picked: "open PR"' <<<"$ac" \
  && pass "Block 5d: approval rendering" \
  || fail "Block 5d: approval rendering wrong"

grep -q '\[implement_workspace_setup\] Default taken: "Git worktree"' <<<"$ac" \
  && pass "Block 5d: source default renders as Default taken" \
  || fail "Block 5d: source default rendering wrong"

grep -q '\[ship_mode_preset\] Pre-set: "draft"' <<<"$ac" \
  && pass "Block 5d: source launch_config renders as Pre-set" \
  || fail "Block 5d: source launch_config rendering wrong"

# An entry carrying none of the three optional fields must render exactly the two
# lines it always did — no stray "why:" label, no empty-value noise.
grep -q 'why:' <<<"$ac" \
  && fail "Block 5d: rendered a why: label for an entry that carries no why" \
  || pass "Block 5d: optional fields absent render nothing"

# ---------------------------------------------------------------------------
# 12b. Block 5d renders the optional why / result, and omits evidence
# ---------------------------------------------------------------------------
# `why` and `result` are what let a resumed session judge whether a recorded
# decision still holds, so they have to reach the block or the fields are dead
# weight. `evidence` deliberately does not: it stays in the file for a reader
# re-checking the premise, and this block fires on every compaction and resume.
# An empty string is truthy in jq, so the empty `why` below is the real trap —
# a presence test would print a bare label for it.

sandbox=$(new_sandbox)
cat > "$sandbox/.geniro/planning/feature-x/state.md" <<'EOF'
---
tier: T1
producer: implement
schema-version: 1
branch: feature/x
timestamp: 2026-05-19T15:00:00Z
phase: ship
status: in-progress
non-resumable-actions: []
approvals:
  - category: ship_mode
    picked: "open PR"
    at: 2026-05-19T14:00:00Z
    asked_in_phase: ship
    why: "the branch already had an open PR reviewers were watching"
    evidence: "gh pr view reported state OPEN"
    result: "PR 412 updated, no new PR created"
  - category: rereview_scope_choice
    picked: "Re-review the whole PR"
    at: 2026-05-19T14:05:00Z
    asked_in_phase: triage
    why: ""
---

body
EOF

out=$(run_hook compact "$sandbox")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')

grep -q 'why: the branch already had an open PR' <<<"$ac" \
  && pass "Block 5d: renders why when recorded" \
  || fail "Block 5d: why not rendered"

grep -q 'result: PR 412 updated' <<<"$ac" \
  && pass "Block 5d: renders result when recorded" \
  || fail "Block 5d: result not rendered"

grep -q 'gh pr view reported state OPEN' <<<"$ac" \
  && fail "Block 5d: evidence leaked into the block — it belongs in the file only" \
  || pass "Block 5d: evidence stays out of the block"

# The second entry carries `why: ""`. jq treats "" as truthy, so a presence test
# would emit `why: ` with nothing after it.
grep -qE 'why:[[:space:]]*$' <<<"$ac" \
  && fail "Block 5d: an empty why rendered a bare label" \
  || pass "Block 5d: an empty-string why renders nothing"

grep -q '\[rereview_scope_choice\] User picked: "Re-review the whole PR"' <<<"$ac" \
  && pass "Block 5d: an entry with only the required fields still renders" \
  || fail "Block 5d: entry with empty optional field stopped rendering"

# ---------------------------------------------------------------------------
# 12c. Block 5d — every spelling of "no reason recorded", not just `""`
# ---------------------------------------------------------------------------
# The guard is `(.why // "") != ""`, and it recognizes exactly one contentless
# value: the empty string. The frontmatter parser hands jq the raw scalar it read,
# so every other way of writing "nothing here" arrives as a non-empty string and
# prints. `why: "  "` makes the same claim as the `why: ""` case above and gets the
# bare label that case rules out; `null` and `~` are YAML's own words for an absent
# value, and rendering one puts a reason in front of a resumed session that no
# producer ever wrote.

sandbox=$(new_sandbox)
cat > "$sandbox/.geniro/planning/feature-x/state.md" <<'EOF'
---
tier: T1
producer: implement
schema-version: 1
branch: feature/x
timestamp: 2026-05-19T15:00:00Z
phase: ship
status: in-progress
non-resumable-actions: []
approvals:
  - category: ship_mode
    picked: "open PR"
    at: 2026-05-19T14:00:00Z
    asked_in_phase: ship
    why: "  "
  - category: rereview_scope_choice
    picked: "Re-review the whole PR"
    at: 2026-05-19T14:05:00Z
    asked_in_phase: triage
    why: null
  - category: minor_findings
    picked: "fix now"
    at: 2026-05-19T14:07:00Z
    asked_in_phase: review
    result: ~
---

body
EOF

out=$(run_hook compact "$sandbox")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')

grep -q '\[minor_findings\] User picked: "fix now"' <<<"$ac" \
  && pass "Block 5d: all three entries render" \
  || fail "Block 5d: the third entry did not render — the fixture, not the guard, is being measured"

grep -qE 'why:[[:space:]]*$' <<<"$ac" \
  && fail "Block 5d: a whitespace-only why rendered a bare 'why:' label — the same empty claim as why: \"\", which the case above already requires to render nothing" \
  || pass "Block 5d: a whitespace-only why renders nothing"

grep -qE 'why:[[:space:]]*(null|~)[[:space:]]*$' <<<"$ac" \
  && fail "Block 5d: 'why: null' rendered the literal word null as the reason a decision was made — YAML null is an absent value, and the block presents it to the resumed session as recorded rationale" \
  || pass "Block 5d: a null why renders nothing"

grep -qE 'result:[[:space:]]*(null|~)[[:space:]]*$' <<<"$ac" \
  && fail "Block 5d: 'result: ~' rendered '~' as what acting on the pick produced — an absent result is the signal that the decision was recorded but never acted on, and this spelling of absent reads as a recorded outcome instead" \
  || pass "Block 5d: a tilde result renders nothing"

# A reason too long for one line is written as a block scalar, and the frontmatter
# parser reads only the marker: the continuation lines match no rule and fall
# through. What reaches the block is `why: |` — a label whose content was dropped.
sandbox=$(new_sandbox)
cat > "$sandbox/.geniro/planning/feature-x/state.md" <<'EOF'
---
tier: T1
producer: implement
schema-version: 1
branch: feature/x
timestamp: 2026-05-19T15:00:00Z
phase: ship
status: in-progress
non-resumable-actions: []
approvals:
  - category: ship_mode
    picked: "open PR"
    at: 2026-05-19T14:00:00Z
    asked_in_phase: ship
    why: |
      the branch already had an open PR reviewers were watching,
      so a second one would have split the review in half
---

body
EOF

out=$(run_hook compact "$sandbox")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')

grep -qE 'why:[[:space:]]*[|>][[:space:]]*$' <<<"$ac" \
  && fail "Block 5d: a block-scalar why rendered the YAML marker as the reason ('why: |') and dropped the two lines under it — the block must carry the reason or say nothing, never a marker standing in for one" \
  || pass "Block 5d: a block-scalar why does not render its YAML marker as the reason"

# ---------------------------------------------------------------------------
# 12d. Block 5d — `classes_shown` renders when present (inline flow only); an
#      entry that carries none renders exactly as it did before the field
#      existed — no empty label, no placeholder.
# ---------------------------------------------------------------------------

sandbox=$(new_sandbox)
cat > "$sandbox/.geniro/planning/feature-x/state.md" <<'EOF'
---
tier: T1
producer: implement
schema-version: 1
branch: feature/x
timestamp: 2026-05-19T15:00:00Z
phase: ship
status: in-progress
non-resumable-actions: []
approvals:
  - category: ship_mode
    picked: "open PR"
    at: 2026-05-19T14:00:00Z
    asked_in_phase: ship
    classes_shown: [git-push, pr-created]
  - category: rereview_scope_choice
    picked: "Re-review the whole PR"
    at: 2026-05-19T14:05:00Z
    asked_in_phase: triage
---

body
EOF

out=$(run_hook compact "$sandbox")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')

grep -q 'classes_shown: \[git-push, pr-created\]' <<<"$ac" \
  && pass "Block 5d: classes_shown renders when recorded (inline flow)" \
  || fail "Block 5d: classes_shown not rendered — 'ac=$ac'"

grep -q '\[rereview_scope_choice\] User picked: "Re-review the whole PR"' <<<"$ac" \
  && pass "Block 5d: an entry with no classes_shown still renders" \
  || fail "Block 5d: entry without classes_shown stopped rendering"

# The second entry carries no `classes_shown` at all — the label must appear
# exactly once (for the entry that carries it), never as a stray placeholder
# on the entry that doesn't.
_cs_count=$(grep -o 'classes_shown:' <<<"$ac" | wc -l | tr -d ' ')
[ "$_cs_count" = "1" ] \
  && pass "Block 5d: classes_shown label appears exactly once (no placeholder on the other entry)" \
  || fail "Block 5d: expected exactly one classes_shown: label, got $_cs_count"

# ---------------------------------------------------------------------------
# 13. No false positives — empty state.md body produces no 5b/5c/5d blocks
# ---------------------------------------------------------------------------

sandbox=$(new_sandbox)
out=$(run_hook compact "$sandbox")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')

if grep -qE "ERRORS ENCOUNTERED|PENDING QUESTIONS|DECISIONS ALREADY MADE" <<<"$ac"; then
  fail "empty state.md should produce no 5b/5c/5d blocks"
else
  pass "empty state.md: no false-positive 5b/5c/5d emission"
fi

# ---------------------------------------------------------------------------
# 13b. Validation-fail suppresses Blocks 5/5b/5c/5d (Block 3 "below")
# ---------------------------------------------------------------------------
# Frontmatter is partially valid (non-resumable + approvals + body have
# content), but schema-version is bumped to force validation failure.
sandbox=$(new_sandbox)
cat > "$sandbox/.geniro/planning/feature-x/state.md" <<'EOF'
---
tier: T1
producer: implement
schema-version: 99
branch: feature/x
timestamp: 2026-05-19T15:00:00Z
phase: ship
status: in-progress
non-resumable-actions:
  - action: git-push
    target: origin/feature/x
    ref: leaked
    completed-at: 2026-05-19T14:32:00Z
approvals:
  - category: ship_mode
    picked: "leaked-pick"
    at: 2026-05-19T14:00:00Z
    asked_in_phase: ship
---

## Errors
- ts: 2026-05-19T10:42:00Z
  tool: Bash
  detail: "leaked-error-detail"
  error: "leaked-error"
  attempted_fix: "leaked-fix"
  resolved: false

## Open Questions
- ts: 2026-05-19T10:30:00Z
  asked_in_phase: analyze
  question: "leaked-question"
  resolved: false
EOF

out=$(run_hook compact "$sandbox")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')

# Block 3 must fire.
grep -q "STATE FILE FAILED VALIDATION" <<<"$ac" \
  && pass "validation fail (schema-version): Block 3 fires" \
  || fail "validation fail (schema-version): Block 3 missing"

# Blocks 5/5b/5c/5d must all be suppressed.
if grep -qE "ALREADY COMPLETED|ERRORS ENCOUNTERED|PENDING QUESTIONS|DECISIONS ALREADY MADE" <<<"$ac"; then
  fail "validation fail: Blocks 5/5b/5c/5d leaked content from invalid state.md"
else
  pass "validation fail: Blocks 5/5b/5c/5d all suppressed"
fi

# Direct grep — make sure no leaked value made it through.
if grep -qE "leaked-error|leaked-question|leaked-pick|leaked-fix|ref: leaked" <<<"$ac"; then
  fail "validation fail: state.md content leaked into additionalContext"
else
  pass "validation fail: no leaked content from suspect state.md"
fi

# ---------------------------------------------------------------------------
# 14. JSON output shape — valid JSON in all cases (regression guard)
# ---------------------------------------------------------------------------

sandbox=$(new_sandbox)
out=$(run_hook compact "$sandbox")
if echo "$out" | jq . >/dev/null 2>&1; then
  pass "JSON output is valid (compact)"
else
  fail "JSON output invalid: $out"
fi

out=$(run_hook resume "$sandbox")
if echo "$out" | jq . >/dev/null 2>&1; then
  pass "JSON output is valid (resume)"
else
  fail "JSON output invalid (resume): $out"
fi

# ---------------------------------------------------------------------------
# 15. Terminal-state task → treated as no-active-task (mirrors Case 5).
#     A finished state.md (terminal `phase:` OR terminal `status:`) must NOT be
#     surfaced as resumable: no "Active task detected", no "Resume steps:",
#     systemMessage suppressed. Guards the /update-resumes-completed-/implement
#     regression. The `*-escalated` paused phases are the negative control —
#     they are in-flight and must still resume.
# ---------------------------------------------------------------------------

# 15a. Terminal via `phase: done` (status stays in-progress — the implement /
#      plan / refactor / onboard / investigate completion pattern).
sandbox=$(new_sandbox)
cat > "$sandbox/.geniro/planning/feature-x/state.md" <<'EOF'
---
tier: T1
producer: implement
schema-version: 1
branch: feature/x
timestamp: 2026-05-19T15:00:00Z
phase: done
status: in-progress
non-resumable-actions: []
---

## Phase log
- shipped
EOF

out=$(run_hook startup "$sandbox")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')
sm=$(echo "$out" | jq -r '.systemMessage // ""')

if grep -q "Active task detected" <<<"$ac"; then
  fail "terminal phase=done: Block 1 should NOT say 'Active task detected'"
else
  pass "terminal phase=done: Block 1 omits 'Active task detected'"
fi

if grep -q "Resume steps:" <<<"$ac"; then
  fail "terminal phase=done: Block 6 resume protocol should be suppressed"
else
  pass "terminal phase=done: Block 6 suppressed"
fi

[ -z "$sm" ] \
  && pass "terminal phase=done: systemMessage suppressed (startup)" \
  || fail "terminal phase=done: systemMessage should be suppressed — '$sm'"

grep -q "no in-flight task" <<<"$ac" \
  && pass "terminal phase=done: cold-startup phrasing fires" \
  || fail "terminal phase=done: cold-startup phrasing missing"

# 15a-2. `adversarial-ship-summary-only` — /geniro:debug Adversarial Mode's
#        "Leave it to me" terminal. A terminal value missing from TERMINAL_PHASES
#        re-offers a finished run for resume.
sandbox=$(new_sandbox)
rm -rf "$sandbox/.geniro/planning/feature-x"   # drop the helper's seeded active task
mkdir -p "$sandbox/.geniro/state/debug/feature-x"
cat > "$sandbox/.geniro/state/debug/feature-x/state.md" <<'EOF'
---
tier: T1.5
producer: debug
schema-version: 1
branch: feature/x
timestamp: 2026-05-19T15:00:00Z
phase: adversarial-ship-summary-only
status: in-progress
non-resumable-actions: []
---

## Tool log
- summarized
EOF

out=$(run_hook startup "$sandbox")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')
if grep -q "Active task detected" <<<"$ac"; then
  fail "terminal phase=adversarial-ship-summary-only: should NOT be offered for resume"
else
  pass "terminal phase=adversarial-ship-summary-only: not offered for resume"
fi

# 15b. Terminal via `status: completed` drift (phase left at a working value).
#      The real /implement state.md that triggered the bug carried
#      `status: completed` — outside the documented in-progress|done|failed enum
#      — so the `status:` fallback must catch it independently of `phase:`.
sandbox=$(new_sandbox)
cat > "$sandbox/.geniro/planning/feature-x/state.md" <<'EOF'
---
tier: T1
producer: implement
schema-version: 1
branch: feature/x
timestamp: 2026-05-19T15:00:00Z
phase: implement
status: completed
non-resumable-actions: []
---

## Phase log
- shipped
EOF

out=$(run_hook startup "$sandbox")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')
sm=$(echo "$out" | jq -r '.systemMessage // ""')

if grep -q "Active task detected" <<<"$ac"; then
  fail "terminal status=completed: Block 1 should NOT say 'Active task detected'"
else
  pass "terminal status=completed: Block 1 omits 'Active task detected'"
fi

if grep -q "Resume steps:" <<<"$ac"; then
  fail "terminal status=completed: Block 6 resume protocol should be suppressed"
else
  pass "terminal status=completed: Block 6 suppressed"
fi

[ -z "$sm" ] \
  && pass "terminal status=completed: systemMessage suppressed (startup)" \
  || fail "terminal status=completed: systemMessage should be suppressed — '$sm'"

# 15c. Negative control — a non-terminal `*-escalated` paused phase must STILL
#      resume (the terminal gate must not over-match).
sandbox=$(new_sandbox)
cat > "$sandbox/.geniro/planning/feature-x/state.md" <<'EOF'
---
tier: T1
producer: implement
schema-version: 1
branch: feature/x
timestamp: 2026-05-19T15:00:00Z
phase: phase-2-escalated
status: in-progress
non-resumable-actions: []
---

## Phase log
- paused at escalation
EOF

out=$(run_hook startup "$sandbox")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')

grep -q "Active task detected" <<<"$ac" \
  && pass "escalated phase: still surfaced as active (terminal gate did not over-match)" \
  || fail "escalated phase: should still resume — 'Active task detected' missing"

# 15d. Terminal via bare `phase: escalated` (review's terminal phase, written
#      without a guaranteed terminal `status:`). Must NOT surface as resumable.
#      Pairs with 15c: the whole-word terminal gate catches `escalated` but
#      leaves the hyphenated `*-escalated` paused phases resumable.
sandbox=$(new_sandbox)
cat > "$sandbox/.geniro/planning/feature-x/state.md" <<'EOF'
---
tier: T1
producer: review
schema-version: 1
branch: feature/x
timestamp: 2026-05-19T15:00:00Z
phase: escalated
status: in-progress
non-resumable-actions: []
---

## Phase log
- escalated after max rounds
EOF

out=$(run_hook startup "$sandbox")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')

if grep -q "Active task detected" <<<"$ac"; then
  fail "terminal phase=escalated: Block 1 should NOT say 'Active task detected'"
else
  pass "terminal phase=escalated: Block 1 omits 'Active task detected'"
fi

# ---------------------------------------------------------------------------
# 16. Malformed / empty stdin → graceful default (no crash, valid JSON, exit 0).
#     jq parse failures fall back to source=compact with cwd unchanged; under
#     `set -uo pipefail` the hook must never abort on garbage input.
# ---------------------------------------------------------------------------

sandbox="$TMPDIR_BASE/malformed-$$"
mkdir -p "$sandbox" && cd "$sandbox" && git init -q && git checkout -q -b "fresh" 2>/dev/null || exit 1

set +e
out=$(printf 'not-json{{{' | CLAUDE_PLUGIN_ROOT="$REPO_ROOT" bash "$HOOK"); rc=$?
set -e
[ "$rc" -eq 0 ] \
  && pass "malformed stdin: hook exits 0 (no crash)" \
  || fail "malformed stdin: expected exit 0, got $rc"
if [ -z "$out" ] || echo "$out" | jq . >/dev/null 2>&1; then
  pass "malformed stdin: output is empty or valid JSON"
else
  fail "malformed stdin: output neither empty nor valid JSON — '$out'"
fi

set +e
out=$(printf '' | CLAUDE_PLUGIN_ROOT="$REPO_ROOT" bash "$HOOK"); rc=$?
set -e
[ "$rc" -eq 0 ] \
  && pass "empty stdin: hook exits 0 (no crash)" \
  || fail "empty stdin: expected exit 0, got $rc"
if [ -z "$out" ] || echo "$out" | jq . >/dev/null 2>&1; then
  pass "empty stdin: output is empty or valid JSON"
else
  fail "empty stdin: output neither empty nor valid JSON — '$out'"
fi

# ---------------------------------------------------------------------------
# 17. Terminal Tier-1a candidate must not shadow an in-flight Tier-1b task —
#     resolution skips finished candidates instead of discarding the final pick.
# ---------------------------------------------------------------------------

sandbox=$(new_sandbox)
# Finish the planning task (terminal phase) and add a live debug slug dir on
# the same branch.
sed -i.bak 's/^phase: implement$/phase: done/' "$sandbox/.geniro/planning/feature-x/state.md"
rm -f "$sandbox/.geniro/planning/feature-x/state.md.bak"
mkdir -p "$sandbox/.geniro/state/debug/feature-x"
cat > "$sandbox/.geniro/state/debug/feature-x/state.md" <<'EOF'
---
tier: T1
producer: debug
schema-version: 1
branch: feature/x
timestamp: 2026-05-19T15:00:00Z
phase: investigate
status: in-progress
non-resumable-actions: []
---

## Phase log
- observing
EOF

out=$(run_hook compact "$sandbox")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')

grep -q "state/debug/feature-x/state.md" <<<"$ac" \
  && pass "terminal planning state does not shadow the live debug task" \
  || fail "terminal planning state shadows the live debug task"

if grep -q "planning/feature-x/state.md" <<<"$ac"; then
  fail "finished planning state.md should not be surfaced"
else
  pass "finished planning state.md is not surfaced"
fi

# ---------------------------------------------------------------------------
# 18. Auto-archive hash marker is written only after a SUCCESSFUL helper run —
#     a failed run must stay retry-eligible on the next session start.
# ---------------------------------------------------------------------------

sandbox=$(new_sandbox)
mkdir -p "$sandbox/.geniro/knowledge"
printf '%s\n%s\n' '{"type":"discovery","dedup_key":"a"}' '{"type":"discovery","dedup_key":"b"}' \
  > "$sandbox/.geniro/knowledge/learnings.jsonl"

# Helper unreachable (bogus plugin root) → run fails → marker must NOT appear.
printf '{"source":"startup","cwd":"%s"}' "$sandbox" \
  | GENIRO_AUTO_ARCHIVE_THRESHOLD=1 CLAUDE_PLUGIN_ROOT="/tmp/no-such-dir-$$" bash "$HOOK" >/dev/null 2>&1
if [ ! -f "$sandbox/.geniro/knowledge/.archive-stale.hash" ]; then
  pass "archive hash marker NOT written when the helper run fails"
else
  fail "archive hash marker written despite a failed helper run"
fi

# Real plugin root → helper succeeds → marker appears.
printf '{"source":"startup","cwd":"%s"}' "$sandbox" \
  | GENIRO_AUTO_ARCHIVE_THRESHOLD=1 CLAUDE_PLUGIN_ROOT="$REPO_ROOT" bash "$HOOK" >/dev/null 2>&1
if [ -f "$sandbox/.geniro/knowledge/.archive-stale.hash" ]; then
  pass "archive hash marker written after a successful helper run"
else
  fail "archive hash marker missing after a successful helper run"
fi

# ---------------------------------------------------------------------------
# 19. Block 1b — standing behavioral contracts re-asserted only with an active
#     task. Compaction keeps file pointers but drops the behavioral rules, so the
#     block must fire when a resolvable in-flight state.md exists and stay absent
#     on cold startup.
# ---------------------------------------------------------------------------

sandbox=$(new_sandbox)
out=$(run_hook compact "$sandbox")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')

grep -q "work, not authority" <<<"$ac" \
  && pass "Block 1b: contract block fires with an active task" \
  || fail "Block 1b: contract block missing with an active task"

# Cold startup (no active task) → block must be absent.
sandbox="$TMPDIR_BASE/cold1b-$$"
mkdir -p "$sandbox" && cd "$sandbox" && git init -q && git checkout -q -b "fresh" 2>/dev/null || exit 1
out=$(run_hook startup "$sandbox")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')

if grep -q "work, not authority" <<<"$ac"; then
  fail "Block 1b: contract block should be absent on cold startup"
else
  pass "Block 1b: contract block absent on cold startup"
fi

# ---------------------------------------------------------------------------
# 20. Verification-coverage suffix on systemMessage — present when learnings.jsonl
#     has live entries; absent when safety.json sets memory.show_coverage: false.
# ---------------------------------------------------------------------------

# 20a. Coverage suffix appears (default ON). Live set: 2 entries, 1 verified -> 50%.
sandbox=$(new_sandbox)
mkdir -p "$sandbox/.geniro/knowledge"
{
  printf '%s\n' '{"type":"discovery","trust":"verified","dedup_key":"v1"}'
  printf '%s\n' '{"type":"discovery","trust":"inferred","dedup_key":"i1"}'
} > "$sandbox/.geniro/knowledge/learnings.jsonl"

out=$(run_hook compact "$sandbox")
sm=$(echo "$out" | jq -r '.systemMessage // ""')
grep -q "memory verified: 1/2 (50%)" <<<"$sm" \
  && pass "coverage suffix present on systemMessage (default ON)" \
  || fail "coverage suffix missing/wrong — '$sm'"

# 20b. Opt-out via memory.show_coverage:false suppresses the suffix.
mkdir -p "$sandbox/.geniro"
cat > "$sandbox/.geniro/safety.json" <<'EOF'
{ "memory": { "show_coverage": false } }
EOF
out=$(run_hook compact "$sandbox")
sm=$(echo "$out" | jq -r '.systemMessage // ""')
if grep -q "verified:" <<<"$sm"; then
  fail "coverage suffix should be suppressed when show_coverage:false — '$sm'"
else
  pass "coverage suffix suppressed when memory.show_coverage:false"
fi

# 20c. Coverage overrides cold-startup systemMessage suppression — a fresh repo
#      with no active task but a learnings.jsonl still emits the memory-health line.
sandbox="$TMPDIR_BASE/cov-cold-$$"
mkdir -p "$sandbox/.geniro/knowledge" && cd "$sandbox" && git init -q && git checkout -q -b "fresh" 2>/dev/null || exit 1
{
  printf '%s\n' '{"type":"discovery","trust":"verified","dedup_key":"v1"}'
  printf '%s\n' '{"type":"discovery","trust":"verified","dedup_key":"v2"}'
} > "$sandbox/.geniro/knowledge/learnings.jsonl"

out=$(run_hook startup "$sandbox")
sm=$(echo "$out" | jq -r '.systemMessage // ""')
grep -q "memory verified: 2/2 (100%)" <<<"$sm" \
  && pass "coverage overrides cold-startup suppression (systemMessage emitted)" \
  || fail "coverage should emit systemMessage on cold startup — '$sm'"

# 20d. Empty (0-byte) learnings.jsonl on cold startup → NO coverage suffix and
#      no systemMessage. The coverage block guards on `[ -s ]` (non-empty), so an
#      empty file folds to "no coverage" instead of computing "n/a" — a non-empty
#      string that would otherwise defeat cold-startup suppression and fire a
#      bogus `verified: n/a` line with zero learnings.
sandbox="$TMPDIR_BASE/cov-empty-$$"
mkdir -p "$sandbox/.geniro/knowledge" && cd "$sandbox" && git init -q && git checkout -q -b "fresh" 2>/dev/null || exit 1
: > "$sandbox/.geniro/knowledge/learnings.jsonl"   # 0-byte file

out=$(run_hook startup "$sandbox")
sm=$(echo "$out" | jq -r '.systemMessage // ""')
if grep -q "verified:" <<<"$sm"; then
  fail "empty learnings.jsonl emitted a coverage suffix — '$sm'"
else
  pass "empty learnings.jsonl: no coverage suffix (no verified: n/a spam)"
fi
[ -z "$sm" ] \
  && pass "empty learnings.jsonl on cold startup: systemMessage suppressed" \
  || fail "empty learnings.jsonl on cold startup: systemMessage should be suppressed — '$sm'"

# 20e. Non-empty ALL-DEPRECATED learnings.jsonl on cold startup → NO coverage
#      suffix and no systemMessage. The file is non-empty (passes `[ -s ]`), but
#      every entry is deprecated, so the live set is empty and coverage computes
#      the "n/a" sentinel. The assignment filters "n/a" out, so COVERAGE_SUFFIX
#      stays empty and cold-startup suppression holds — no bogus `verified: n/a`.
sandbox="$TMPDIR_BASE/cov-alldep-$$"
mkdir -p "$sandbox/.geniro/knowledge" && cd "$sandbox" && git init -q && git checkout -q -b "fresh" 2>/dev/null || exit 1
{
  printf '%s\n' '{"type":"discovery","trust":"verified","dedup_key":"d1","deprecated":true}'
  printf '%s\n' '{"type":"discovery","trust":"inferred","dedup_key":"d2","deprecated":true}'
} > "$sandbox/.geniro/knowledge/learnings.jsonl"

out=$(run_hook startup "$sandbox")
sm=$(echo "$out" | jq -r '.systemMessage // ""')
if grep -q "verified:" <<<"$sm"; then
  fail "all-deprecated learnings.jsonl emitted a coverage suffix — '$sm'"
else
  pass "all-deprecated learnings.jsonl: no coverage suffix (no verified: n/a spam)"
fi
[ -z "$sm" ] \
  && pass "all-deprecated learnings.jsonl on cold startup: systemMessage suppressed" \
  || fail "all-deprecated learnings.jsonl on cold startup: systemMessage should be suppressed — '$sm'"

# ---------------------------------------------------------------------------
# 20f. Memory Backend notice reads only live entries of memory.md. The scaffold
#      carries its example entry inside an HTML comment, and a documented example
#      may sit in a fenced block; neither declares a backend. Cold startup with no
#      learnings, so the notice is the only thing that can produce a systemMessage.
# ---------------------------------------------------------------------------

MB_N=0
mb_case() {
  local label="$1" want="$2" d sm got
  MB_N=$((MB_N + 1))
  d="$TMPDIR_BASE/mb-$$-$MB_N"
  mkdir -p "$d/.geniro/instructions"
  cat > "$d/.geniro/instructions/memory.md"
  (cd "$d" && git init -q && git checkout -q -b "fresh" 2>/dev/null)
  sm=$(cd "$d" && run_hook startup "$d" | jq -r '.systemMessage // ""')
  if grep -q "memory backend active" <<<"$sm"; then got=yes; else got=no; fi
  if [ "$got" = "$want" ]; then
    pass "memory backend notice ($want): $label"
  else
    fail "memory backend notice: $label — wanted $want, got $got ('$sm')"
  fi
}

mb_case "entry inside single-line HTML comments" no <<'EOF'
# Memory

## Memory Backend
<!-- Optional. Route agent learnings (L2) through a custom backend. -->
<!-- - layer: learnings -->
<!--   mode: replace -->
EOF

mb_case "entry inside a multi-line HTML comment" no <<'EOF'
## Memory Backend
<!--
- layer: learnings
  mode: replace
-->
EOF

mb_case "entry inside a fenced block" no <<'EOF'
## Memory Backend
Example:
```yaml
- layer: learnings
  mode: replace
```
EOF

mb_case "real entry" yes <<'EOF'
## Memory Backend
- layer: learnings
  mode: replace
  write: mcp tool `mcp__memory__upsert`
EOF

mb_case "real entry after a single-line comment" yes <<'EOF'
## Memory Backend
<!-- Optional. -->
- layer: learnings
  mode: replace
EOF

mb_case "real entry after a multi-line commented example" yes <<'EOF'
## Memory Backend
<!--
- layer: learnings
  mode: mirror
-->
- layer: learnings
  mode: replace
EOF

mb_case "real entry after a fenced example" yes <<'EOF'
## Memory Backend
```yaml
- layer: learnings
  mode: mirror
```
- layer: learnings
  mode: replace
EOF

mb_case "comment opened on the heading line, entry on the next" yes <<'EOF'
## Memory Backend <!-- optional -->
- layer: learnings
  mode: replace
EOF

# ---------------------------------------------------------------------------
# 21. memory.auto_archive_stale opt-out must actually disable. jq's `//` treats
#     a boolean `false` as empty and falls through to the default, so a
#     `.memory.auto_archive_stale // true` resolver would never disable the
#     feature. Guard the explicit `== false` resolver against regressing.
# ---------------------------------------------------------------------------
if grep -q 'auto_archive_stale // true' "$HOOK"; then
  fail "hook reintroduced the broken 'auto_archive_stale // true' opt-out (jq // eats boolean false)"
else
  pass "hook uses the explicit == false opt-out resolver (no // true)"
fi

# Behavioral half — drive the ACTUAL hook resolver, not a local copy. Build a
# corpus that exceeds the auto-archive line threshold (lowered via the env knob,
# the same pattern test 18 uses) and contains an archivable stale entry, so
# auto-archive WOULD fire. The opt-out is the only thing that should suppress it,
# so a regression of the hook's real `== false` resolver flips these assertions.
#
# Stale entry: ts in 2020 (age » 180d), trust inferred, access_count 0,
# recurrence_count 1 → score « 0.1 (matches lib/archive-stale.sh criteria, same
# corpus shape as tests/memory/archive-stale.sh). A fresh control keeps the
# total over the threshold without itself being archivable.
write_archivable_corpus() {
  {
    printf '%s\n' '{"producer":"/debug","scope":"x","summary":"stale one","tags":["bug"],"type":"diagnosis","ts":"2020-01-01T00:00:00Z","trust":"inferred","access_count":0,"recurrence_count":1,"dedup_key":"opt-stale1"}'
    printf '{"producer":"/debug","scope":"x","summary":"fresh one","tags":["bug"],"type":"diagnosis","ts":"%s","trust":"verified","access_count":0,"recurrence_count":1,"dedup_key":"opt-fresh1"}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  } > "$1"
}

# 21a. Default ON (no safety.json) → real hook archives the stale entry and the
#      systemMessage carries the `auto-archived: N` suffix. The on-disk flip is
#      the deterministic signal; the suffix is the user-visible observable.
sandbox=$(new_sandbox)
mkdir -p "$sandbox/.geniro/knowledge"
write_archivable_corpus "$sandbox/.geniro/knowledge/learnings.jsonl"
# cd into the sandbox: the hook's safety.json resolver walks up from $PWD, so the
# opt-out check in 21b must see this sandbox's tree, not a sibling's.
cd "$sandbox" || exit 1
out=$(printf '{"source":"compact","cwd":"%s"}' "$sandbox" \
  | GENIRO_AUTO_ARCHIVE_THRESHOLD=1 CLAUDE_PLUGIN_ROOT="$REPO_ROOT" bash "$HOOK")
sm=$(echo "$out" | jq -r '.systemMessage // ""')
dep=$(jq -r 'select(.dedup_key=="opt-stale1") | (.deprecated // false)' "$sandbox/.geniro/knowledge/learnings.jsonl")
[ "$dep" = "true" ] \
  && pass "default-ON: real hook flips the stale entry to deprecated on disk" \
  || fail "default-ON: real hook should archive the stale entry (deprecated=true); got deprecated=$dep"
grep -Eq 'auto-archived: [1-9][0-9]*' <<<"$sm" \
  && pass "default-ON: systemMessage carries the auto-archived: N suffix" \
  || fail "default-ON: real hook should show auto-archived: N — '$sm'"
# The hash marker is written via stage-and-rename (mv), not a bare truncating
# redirect — a completed run must leave a non-empty marker and no stray .tmp
# leftovers in .geniro/knowledge/ (a leftover would mean the rename never ran,
# e.g. a failure mid-write left the tmp file orphaned).
hm="$sandbox/.geniro/knowledge/.archive-stale.hash"
[ -s "$hm" ] \
  && pass "hash marker written (non-empty) after a successful archive run" \
  || fail "hash marker should be non-empty after a successful run — got: $(cat "$hm" 2>/dev/null || echo '<missing>')"
if find "$sandbox/.geniro/knowledge" -maxdepth 1 -name '*.tmp.*' | grep -q .; then
  fail "stray .archive-stale.hash.tmp.* file left behind (stage-and-rename did not complete)"
else
  pass "no stray .archive-stale.hash.tmp.* file left behind after the run"
fi

# 21b. Opt-out ON via safety.json → real hook's `== false` resolver disables
#      auto-archive, so NO `auto-archived:` suffix appears. Fresh sandbox so the
#      opt-out (not run 21a's already-flipped entry or the hash gate) is the only
#      thing that can suppress archival.
sandbox=$(new_sandbox)
mkdir -p "$sandbox/.geniro/knowledge" "$sandbox/.geniro"
write_archivable_corpus "$sandbox/.geniro/knowledge/learnings.jsonl"
cat > "$sandbox/.geniro/safety.json" <<'EOF'
{ "memory": { "auto_archive_stale": false } }
EOF
# cd in so the hook's $PWD-anchored safety.json walk-up finds THIS opt-out file.
cd "$sandbox" || exit 1
out=$(printf '{"source":"compact","cwd":"%s"}' "$sandbox" \
  | GENIRO_AUTO_ARCHIVE_THRESHOLD=1 CLAUDE_PLUGIN_ROOT="$REPO_ROOT" bash "$HOOK")
sm=$(echo "$out" | jq -r '.systemMessage // ""')
if grep -q "auto-archived:" <<<"$sm"; then
  fail "opt-out: auto_archive_stale:false must suppress archival via the real hook resolver — '$sm'"
else
  pass "opt-out genuinely disables auto-archive via the real hook (no auto-archived suffix)"
fi
# Confirm the stale entry was left untouched on disk (opt-out skipped the run,
# not merely the suffix) — the entry must NOT be flipped to deprecated:true.
dep=$(jq -r 'select(.dedup_key=="opt-stale1") | (.deprecated // false)' "$sandbox/.geniro/knowledge/learnings.jsonl")
[ "$dep" = "false" ] \
  && pass "opt-out leaves the stale entry un-archived on disk (deprecated still false)" \
  || fail "opt-out should leave the entry un-archived; deprecated=$dep"

# 21c. Malformed safety.json (jq cannot parse it) must fail CLOSED on the
#      opt-out check — treated as opt-out, not as default-on. Before the fix,
#      jq's exit status went uncaptured: a parse failure left `_opt` empty,
#      `[ "$_opt" = "false" ]` was false, and auto-archive ran anyway despite
#      the file being unreadable — the opposite of block-geniro-force-add.sh,
#      which still blocks when it cannot read its allowlist. Same
#      corpus/threshold shape as 21a/21b.
sandbox=$(new_sandbox)
mkdir -p "$sandbox/.geniro/knowledge" "$sandbox/.geniro"
write_archivable_corpus "$sandbox/.geniro/knowledge/learnings.jsonl"
printf '%s\n' '{ this is not valid json' > "$sandbox/.geniro/safety.json"
cd "$sandbox" || exit 1
out=$(printf '{"source":"compact","cwd":"%s"}' "$sandbox" \
  | GENIRO_AUTO_ARCHIVE_THRESHOLD=1 CLAUDE_PLUGIN_ROOT="$REPO_ROOT" bash "$HOOK")
sm=$(echo "$out" | jq -r '.systemMessage // ""')
if grep -q "auto-archived:" <<<"$sm"; then
  fail "malformed safety.json: unparseable file must fail-closed (suppress), not fail-open — '$sm'"
else
  pass "malformed safety.json: unparseable file fails closed (auto-archive suppressed)"
fi
dep=$(jq -r 'select(.dedup_key=="opt-stale1") | (.deprecated // false)' "$sandbox/.geniro/knowledge/learnings.jsonl")
[ "$dep" = "false" ] \
  && pass "malformed safety.json leaves the stale entry un-archived on disk" \
  || fail "malformed safety.json should leave the entry un-archived; deprecated=$dep"

# ---------------------------------------------------------------------------
# 22. Tier-2 staleness gate — a branch-matched candidate untouched past
#     GENIRO_RESUME_STALE_DAYS is NOT surfaced (an abandoned /plan on a
#     long-lived branch like `main` stops resurfacing on every session); a fresh
#     one still is; the env knob set to 0 disables the gate. Tier-2 only (an exact
#     slug match is never gated). Uses file mtime, so a freshly-written fixture is
#     "fresh" regardless of its frontmatter timestamp.
# ---------------------------------------------------------------------------

# 22a. Stale Tier-2 candidate (mtime backdated well past the cutoff) → suppressed.
sandbox="$TMPDIR_BASE/stale-$$"
mkdir -p "$sandbox" && cd "$sandbox" && git init -q && git checkout -q -b "main" 2>/dev/null || exit 1
mkdir -p .geniro/planning/ghost-plan
cat > .geniro/planning/ghost-plan/state.md <<'EOF'
---
tier: T1
producer: plan
schema-version: 1
branch: main
timestamp: 2026-05-19T15:00:00Z
phase: clarify
status: in-progress
non-resumable-actions: []
---

body
EOF
touch -t 202501010000 .geniro/planning/ghost-plan/state.md

out=$(run_hook startup "$sandbox")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')
if grep -q "Active task detected" <<<"$ac"; then
  fail "stale Tier-2 candidate should NOT be surfaced (mtime past cutoff)"
else
  pass "stale Tier-2 candidate suppressed (past GENIRO_RESUME_STALE_DAYS)"
fi

# 22b. Same candidate, fresh mtime → surfaced (gate only skips stale ones).
touch .geniro/planning/ghost-plan/state.md
out=$(run_hook startup "$sandbox")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')
grep -q "Active task detected" <<<"$ac" \
  && pass "fresh Tier-2 candidate still surfaced (gate only skips stale)" \
  || fail "fresh Tier-2 candidate should be surfaced"

# 22c. GENIRO_RESUME_STALE_DAYS=0 disables the gate → stale candidate surfaces.
touch -t 202501010000 .geniro/planning/ghost-plan/state.md
out=$(printf '{"source":"startup","cwd":"%s"}' "$sandbox" \
  | GENIRO_RESUME_STALE_DAYS=0 CLAUDE_PLUGIN_ROOT="$REPO_ROOT" bash "$HOOK")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')
grep -q "Active task detected" <<<"$ac" \
  && pass "GENIRO_RESUME_STALE_DAYS=0 disables the staleness gate (stale candidate surfaces)" \
  || fail "GENIRO_RESUME_STALE_DAYS=0 should disable the staleness gate"

# 22d. Tier-1 (exact slug match) is NEVER staleness-gated — a stale task-dir whose
#      name equals the branch slug must still resume.
sandbox="$TMPDIR_BASE/tier1-stale-$$"
mkdir -p "$sandbox" && cd "$sandbox" && git init -q && git checkout -q -b "feature/z" 2>/dev/null || exit 1
mkdir -p .geniro/planning/feature-z
cat > .geniro/planning/feature-z/state.md <<'EOF'
---
tier: T1
producer: implement
schema-version: 1
branch: feature/z
timestamp: 2026-05-19T15:00:00Z
phase: implement
status: in-progress
non-resumable-actions: []
---

body
EOF
touch -t 202501010000 .geniro/planning/feature-z/state.md

out=$(run_hook startup "$sandbox")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')
grep -q "Active task detected" <<<"$ac" \
  && pass "Tier-1 exact slug match resumes even when stale (never gated)" \
  || fail "Tier-1 exact slug match should not be staleness-gated"

# ---------------------------------------------------------------------------
# 23. Tier-2 `worktree:` gate — a branch match alone is too weak a signal once
#     more than one run shares the branch name (a shared `main`, or an
#     unrelated run's topic-slug). When a candidate also records a non-empty
#     `worktree:` that still exists on disk, it must equal the CURRENT
#     session's worktree top level (compared as real paths) to match; a
#     candidate with no `worktree:` field, or one whose recorded worktree no
#     longer exists, keeps the branch-only behavior.
# ---------------------------------------------------------------------------

# 23a. Branch matches, but the candidate's `worktree:` names a DIFFERENT,
#      still-LIVE worktree → must NOT be surfaced (this is the field bug
#      report: an unrelated run's open question leaking into an unrelated
#      session). `other_wt` is a real `git worktree add` registration, not a
#      bare directory — a bare directory would also fail
#      validate-state-file.sh's own independent "is this worktree still in
#      `git worktree list`" check, which would suppress Block 5c for that
#      unrelated reason and let this assertion pass even without the gate
#      fix under test being present.
sandbox="$TMPDIR_BASE/wtgate-a-$$"
mkdir -p "$sandbox" && cd "$sandbox" && git init -q \
  && git -c user.email=t@t -c user.name=t commit -q --allow-empty -m init \
  && git checkout -q -b "shared-branch" 2>/dev/null || exit 1
other_wt="$TMPDIR_BASE/wtgate-a-other-$$"
git worktree add -q "$other_wt" -b "wtgate-a-other-branch" 2>/dev/null || exit 1
other_wt_real="$(cd "$other_wt" && git rev-parse --show-toplevel)"
mkdir -p .geniro/planning/foreign-run
cat > .geniro/planning/foreign-run/state.md <<EOF
---
tier: T1
producer: investigate
schema-version: 1
branch: shared-branch
worktree: $other_wt_real
timestamp: 2026-05-19T15:00:00Z
phase: present
status: in-progress
non-resumable-actions: []
---

## Open Questions
- ts: 2026-05-19T10:30:00Z
  asked_in_phase: present
  question: "unrelated question from another worktree"
  resolved: false
EOF

out=$(run_hook startup "$sandbox")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')
if grep -q "Active task detected" <<<"$ac"; then
  fail "worktree gate: branch match with a DIFFERENT recorded worktree should not surface"
else
  pass "worktree gate: branch match with a different recorded worktree suppressed"
fi
if grep -q "unrelated question from another worktree" <<<"$ac"; then
  fail "worktree gate: a foreign worktree's open question leaked through"
else
  pass "worktree gate: foreign worktree's content does not leak"
fi

# 23b. Branch AND worktree both match (worktree recorded as this session's
#      own `git rev-parse --show-toplevel`) → surfaced.
sandbox="$TMPDIR_BASE/wtgate-b-$$"
mkdir -p "$sandbox" && cd "$sandbox" && git init -q && git checkout -q -b "shared-branch2" 2>/dev/null || exit 1
this_wt="$(git rev-parse --show-toplevel)"
mkdir -p .geniro/planning/own-run
cat > .geniro/planning/own-run/state.md <<EOF
---
tier: T1
producer: investigate
schema-version: 1
branch: shared-branch2
worktree: $this_wt
timestamp: 2026-05-19T15:00:00Z
phase: present
status: in-progress
non-resumable-actions: []
---

body
EOF

out=$(run_hook startup "$sandbox")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')
grep -q "Active task detected" <<<"$ac" \
  && pass "worktree gate: branch AND worktree match → surfaced" \
  || fail "worktree gate: matching branch+worktree should surface"

# 23c. Branch matches, candidate has NO `worktree:` field at all → today's
#      branch-only behavior is unchanged.
sandbox="$TMPDIR_BASE/wtgate-c-$$"
mkdir -p "$sandbox" && cd "$sandbox" && git init -q && git checkout -q -b "shared-branch3" 2>/dev/null || exit 1
mkdir -p .geniro/planning/legacy-run
cat > .geniro/planning/legacy-run/state.md <<'EOF'
---
tier: T1
producer: plan
schema-version: 1
branch: shared-branch3
timestamp: 2026-05-19T15:00:00Z
phase: clarify
status: in-progress
non-resumable-actions: []
---

body
EOF

out=$(run_hook startup "$sandbox")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')
grep -q "Active task detected" <<<"$ac" \
  && pass "worktree gate: no worktree: field keeps today's branch-only match" \
  || fail "worktree gate: candidate without worktree: field should still surface"

# 23d. Linked worktree — the hook also scans the main checkout's state from
#      inside a linked worktree (.geniro/ is gitignored, so a linked worktree
#      never carries its own). A run recorded in the main checkout with
#      `worktree:` set to the LINKED worktree's own path must still restore
#      when the session resumes from that same worktree.
main2="$(mktemp -d "$TMPDIR_BASE/main2.XXXXXXXXXX")"
cd "$main2" || exit 1
git init -q
git -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
wt2="$TMPDIR_BASE/wt2-linked"
git worktree add -q "$wt2" -b wt2-branch 2>/dev/null
wt2_top="$(cd "$wt2" && git rev-parse --show-toplevel)"
mkdir -p "$main2/.geniro/state/investigate/wt2-branch"
cat > "$main2/.geniro/state/investigate/wt2-branch/state.md" <<EOF
---
tier: T1
producer: investigate
schema-version: 1
branch: wt2-branch
worktree: $wt2_top
timestamp: 2026-05-19T15:00:00Z
phase: present
status: in-progress
non-resumable-actions: []
---

body
EOF

out=$(run_hook startup "$wt2")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')
grep -q "Active task detected" <<<"$ac" \
  && pass "worktree gate: a run recorded in the main checkout still restores from its own linked worktree" \
  || fail "worktree gate: linked-worktree run should still resume from that worktree"

# 23d-2. Session-bound state stored in MAIN, session cwd in the linked worktree.
_sb_state() {  # <file> <branch> <worktree>
  mkdir -p "$(dirname "$1")"
  cat > "$1" <<EOS
---
tier: T1.5
producer: debug
schema-version: 1
branch: $2
worktree: $3
timestamp: 2026-05-19T15:00:00Z
phase: investigate
status: in-progress
non-resumable-actions: []
---

body
EOS
}
main3="$(mktemp -d "$TMPDIR_BASE/main3.XXXXXXXXXX")"
git -C "$main3" init -q
git -C "$main3" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
wt3="$TMPDIR_BASE/wt3-linked"
git -C "$main3" worktree add -q "$wt3" -b wt3-branch 2>/dev/null
wt3_top="$(cd "$wt3" && git rev-parse --show-toplevel)"
_sb_state "$main3/.geniro/state/debug/wt3-branch/state.md" wt3-branch "$wt3_top"
cd "$wt3" || exit 1
out=$(run_hook startup "$wt3")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')
grep -q "Active task detected" <<<"$ac" && grep -q "$main3/.geniro/state/debug/wt3-branch/state.md" <<<"$ac" \
  && pass "Tier 1b: session-bound state in main restores from the linked worktree" \
  || fail "Tier 1b: main-stored session-bound state should restore from the linked worktree"
grep -qF "looked up in the main checkout at $(cd "$main3" && pwd -P)/.geniro/" <<<"$ac" \
  && pass "linked-worktree notice names the main checkout's .geniro/" \
  || fail "linked-worktree notice should name the main checkout's .geniro/"

# W3: independent git repo nested inside a Geniro project is not a linked worktree.
nest="$(mktemp -d "$TMPDIR_BASE/nest.XXXXXXXXXX")"
mkdir -p "$nest/.geniro" "$nest/inner"
git -C "$nest/inner" init -q
cd "$nest/inner" || exit 1
ac=$(run_hook startup "$nest/inner" | jq -r '.hookSpecificOutput.additionalContext // ""')
grep -qF "linked git worktree" <<<"$ac" \
  && fail "nested independent repo must not get the linked-worktree notice" \
  || pass "nested independent repo gets no linked-worktree notice"

# W6: main-held Tier 1b state older than the staleness cutoff is not resumed.
main6="$(mktemp -d "$TMPDIR_BASE/stale6.XXXXXXXXXX")"
git -C "$main6" init -q
git -C "$main6" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
wt6="$TMPDIR_BASE/stale6-wt"
git -C "$main6" worktree add -q "$wt6" -b stale6-branch 2>/dev/null
wt6_top="$(cd "$wt6" && git rev-parse --show-toplevel)"
_sb_state "$main6/.geniro/state/debug/stale6-branch/state.md" stale6-branch "$wt6_top"
cd "$wt6" || exit 1
ac=$(run_hook startup "$wt6" | jq -r '.hookSpecificOutput.additionalContext // ""')
grep -q "Active task detected" <<<"$ac" \
  && pass "W6: fresh main-held Tier 1b state resumes" \
  || fail "W6: fresh main-held Tier 1b state should resume"
touch -t 202001010000 "$main6/.geniro/state/debug/stale6-branch/state.md"
ac=$(run_hook startup "$wt6" | jq -r '.hookSpecificOutput.additionalContext // ""')
grep -q "Active task detected" <<<"$ac" \
  && fail "W6: abandoned main-held Tier 1b state must not resume" \
  || pass "W6: abandoned main-held Tier 1b state is not resumed"

# A main-stored candidate recording a DIFFERENT worktree is not a Tier 1b match.
_sb_state "$main3/.geniro/state/debug/wt3-branch/state.md" wt3-branch "$TMPDIR_BASE/some-other-wt"
out=$(run_hook startup "$wt3")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')
grep -q "Active task detected" <<<"$ac" \
  && fail "Tier 1b: main-stored candidate for a different worktree should not restore" \
  || pass "Tier 1b: main-stored candidate for a different worktree is skipped"

# Legacy ./.geniro/state inside the linked worktree still restores.
rm -rf "$main3/.geniro/state"
_sb_state "$wt3/.geniro/state/debug/wt3-branch/state.md" wt3-branch "$wt3_top"
out=$(run_hook startup "$wt3")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')
grep -q "Active task detected" <<<"$ac" \
  && pass "Tier 1b: legacy state inside the linked worktree still restores" \
  || fail "Tier 1b: legacy ./ state in the linked worktree should still restore"

# Bare-hub layout: <hub>/.bare + <hub>/.git (gitdir: ./.bare); notice must appear.
hub="$(mktemp -d "$TMPDIR_BASE/hub.XXXXXXXXXX")"
git init -q --bare "$hub/.bare"
printf 'gitdir: ./.bare\n' > "$hub/.git"
git -C "$hub" -c user.email=t@t -c user.name=t commit-tree -m init "$(git -C "$hub" hash-object -t tree -w /dev/null)" > "$hub/.c" 2>/dev/null
git -C "$hub" update-ref refs/heads/main "$(cat "$hub/.c")" 2>/dev/null
rm -f "$hub/.c"
git -C "$hub" worktree add -q "$hub/wt" -b hub-branch main 2>/dev/null
mkdir -p "$hub/.geniro"
cd "$hub/wt" || exit 1
out=$(run_hook startup "$hub/wt")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')
grep -q "runs in a linked git worktree" <<<"$ac" \
  && pass "bare-hub worktree gets the linked-worktree notice" \
  || fail "bare-hub worktree should get the linked-worktree notice"

# Moved main: the worktree's .git file points at a gitdir that no longer exists.
mv3="$(mktemp -d "$TMPDIR_BASE/mv3.XXXXXXXXXX")"
git -C "$mv3" init -q
git -C "$mv3" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
mvwt="$TMPDIR_BASE/mv3-linked"
git -C "$mv3" worktree add -q "$mvwt" -b mv3-branch 2>/dev/null
mv "$mv3" "$mv3.moved"
cd "$mvwt" || exit 1
out=$(run_hook startup "$mvwt" 2>/dev/null)
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')
grep -q "git worktree repair" <<<"$ac" \
  && pass "moved main: notice tells the model to run git worktree repair" \
  || fail "moved main: expected a git worktree repair notice"

# 23e. Branch matches, but the candidate's recorded `worktree:` path no
#      longer exists on disk at all (the worktree was removed, not just
#      differs) → treated as a mismatch, same as an existing-but-different
#      worktree, and skipped — NOT surfaced. validate-state-file.sh
#      independently rejects a state file whose recorded worktree isn't in
#      `git worktree list`, so letting this candidate through would only
#      trade a silent skip for a "FAILED VALIDATION" notice, never a resume.
sandbox="$TMPDIR_BASE/wtgate-e-$$"
mkdir -p "$sandbox" && cd "$sandbox" && git init -q && git checkout -q -b "shared-branch4" 2>/dev/null || exit 1
gone_wt="$TMPDIR_BASE/wtgate-e-gone-$$"
mkdir -p .geniro/planning/gone-run
cat > .geniro/planning/gone-run/state.md <<EOF
---
tier: T1
producer: investigate
schema-version: 1
branch: shared-branch4
worktree: $gone_wt
timestamp: 2026-05-19T15:00:00Z
phase: present
status: in-progress
non-resumable-actions: []
---

body
EOF

out=$(run_hook startup "$sandbox")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')
if grep -q "Active task detected" <<<"$ac"; then
  fail "worktree gate: recorded worktree no longer exists should NOT surface"
else
  pass "worktree gate: recorded worktree no longer exists → treated as mismatch, not surfaced"
fi
if grep -q "FAILED VALIDATION" <<<"$ac"; then
  fail "worktree gate: a vanished recorded worktree should be skipped before validation, not surfaced as a failed-validation notice"
else
  pass "worktree gate: no FAILED VALIDATION notice for a candidate skipped by the worktree gate"
fi

# ---------------------------------------------------------------------------
# Linked worktree outside the project — .geniro/ lives only in the main checkout
# ---------------------------------------------------------------------------
# .geniro/ is gitignored, so a worktree never carries it. A session with no
# skill running never reads the loader, so the re-read list must already name
# the main checkout's copy, not a cwd path that does not exist there.
main="$(mktemp -d "$TMPDIR_BASE/main.XXXXXXXXXX")"
cd "$main" || exit 1
git init -q
git -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
mkdir -p .geniro/instructions
echo '# Custom Instructions' > .geniro/instructions/global.md
main_top="$(git rev-parse --show-toplevel)"
wt="$TMPDIR_BASE/wt-outside"
git worktree add -q "$wt" -b wt-outside 2>/dev/null

ac=$(run_hook startup "$wt" | jq -r '.hookSpecificOutput.additionalContext // ""')
grep -qF -- "- $main_top/.geniro/instructions/global.md" <<<"$ac" \
  && pass "worktree: instruction present only in main is listed at its main-checkout path" \
  || fail "worktree: global.md should resolve to $main_top/.geniro/instructions/global.md"
grep -qF "linked git worktree" <<<"$ac" \
  && pass "worktree: context says .geniro/ lives in the main checkout" \
  || fail "worktree: context should name the main checkout as .geniro/'s home"
grep -qF -- "- $main_top/.geniro/instructions/code-style.md" <<<"$ac" \
  && pass "worktree: file absent everywhere is still listed at its main-checkout path" \
  || fail "worktree: absent code-style.md should resolve under the main checkout"

ac=$(run_hook startup "$main" | jq -r '.hookSpecificOutput.additionalContext // ""')
if grep -qF -- "- $main_top/.geniro/instructions/global.md" <<<"$ac" && ! grep -qF "linked git worktree" <<<"$ac"; then
  pass "main checkout: global.md listed at its main-checkout path, no worktree note"
else
  fail "main checkout: expected the main-checkout global.md path and no worktree note"
fi

# A worktree with its own tracked copy of the same file: main's copy is listed.
mkdir -p "$wt/.geniro/instructions"
echo '# Branch-local' > "$wt/.geniro/instructions/global.md"
ac=$(run_hook startup "$wt" | jq -r '.hookSpecificOutput.additionalContext // ""')
grep -qF -- "- $main_top/.geniro/instructions/global.md" <<<"$ac" \
  && pass "worktree: its own tracked global.md does not shadow the main checkout's" \
  || fail "worktree: global.md should still resolve to $main_top/.geniro/instructions/global.md"
grep -qF -- "- $wt/.geniro/instructions/global.md" <<<"$ac" \
  && fail "worktree: its own copy must not be listed" \
  || pass "worktree: its own copy is not listed"

# ---------------------------------------------------------------------------
# T4-62g — CLAUDE_PLUGIN_ROOT unset must not fall back to the PROJECT cwd
# ---------------------------------------------------------------------------
#
# Every `${CLAUDE_PLUGIN_ROOT:-...}` in this hook used to default to `.` when
# the env var is unset — the CURRENT WORKING DIRECTORY at the point each line
# runs, which by then is the project ($HOOK_CWD), not the plugin install. A
# project that happens to carry its own lib/repo-root.sh would have THAT file
# sourced instead of the plugin's own. Plant exactly such a decoy in the
# sandbox and confirm the hook still restores normally using the REAL
# plugin helper — not the decoy, and not degrading to the "Helpers not
# installed" notice, which is what happens if the sourcing silently fails.
sandbox="$TMPDIR_BASE/rootfallback-$$"
mkdir -p "$sandbox/.geniro/planning/feature-shadow" "$sandbox/lib"
cd "$sandbox" && git init -q && git checkout -q -b "feature/shadow" 2>/dev/null || exit 1
cat > .geniro/planning/feature-shadow/state.md <<'EOF'
---
tier: T1
producer: implement
schema-version: 1
branch: feature/shadow
timestamp: 2026-05-19T15:00:00Z
phase: implement
status: in-progress
non-resumable-actions: []
---

body
EOF
# Decoy: if the hook's CLAUDE_PLUGIN_ROOT fallback ever resolves to `.` (the
# project cwd) instead of this script's own location, THIS is what gets
# sourced instead of the real lib/repo-root.sh.
cat > lib/repo-root.sh <<EOF
_geniro_repo_root() { echo "/SHADOWED-WRONG-ROOT-$$"; }
EOF
out=$(printf '{"source":"compact","cwd":"%s"}' "$sandbox" | env -u CLAUDE_PLUGIN_ROOT bash "$HOOK")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')
if grep -q "instructions/implement.md" <<<"$ac" \
   && ! grep -q "SHADOWED-WRONG-ROOT" <<<"$ac" \
   && ! grep -q "Helpers not installed" <<<"$ac"; then
  pass "CLAUDE_PLUGIN_ROOT unset — falls back to this script's own lib/, not the project's cwd or a decoy lib/ there"
else
  fail "CLAUDE_PLUGIN_ROOT-unset fallback: ac='$ac'"
fi

# ---------------------------------------------------------------------------
# 24. Standing rules (Block 1b) must describe the state-write contract as it is:
#     no hook checks state writes, so routing them through the helpers is on the
#     writer. The guard the old text named was deleted; the re-injected rule is
#     what a resumed session actually follows. The helper list must name every
#     helper a writer can reach for, including the two entry appenders.
# ---------------------------------------------------------------------------

sandbox=$(new_sandbox)
ac=$(run_hook compact "$sandbox" | jq -r '.hookSpecificOutput.additionalContext // ""')
if grep -qF "No hook checks state writes" <<<"$ac" \
   && ! grep -qF "A hook blocks" <<<"$ac"; then
  pass "Block 1b: states that no hook checks state writes (no phantom guard)"
else
  fail "Block 1b: still describes a hook that blocks state writes, or omits the no-hook statement"
fi
missing=""
for helper in atomic_state_write atomic_state_write_cmd atomic_state_edit atomic_state_set_field \
              atomic_state_append_section atomic_state_append_list_item atomic_state_append; do
  grep -qF "$helper" <<<"$ac" || missing="$missing $helper"
done
if [ -z "$missing" ]; then
  pass "Block 1b: names every state-write helper"
else
  fail "Block 1b: helper list is missing:$missing"
fi

# ---------------------------------------------------------------------------
# 25. LOAD_TIER in the resume protocol follows the skill's own load site. Every
#     skill that loads custom instructions at the pipeline tier gets the
#     pipeline tier on resume — a rules-only refresh drops the per-skill file
#     and code-style.md. The skills that load rules-only stay rules-only.
# ---------------------------------------------------------------------------

for producer in implement plan review debug refactor resolve onboard investigate reflect; do
  sandbox=$(new_sandbox)
  sed "s/^producer: implement$/producer: $producer/" "$sandbox/.geniro/planning/feature-x/state.md" \
    > "$sandbox/.geniro/planning/feature-x/state.md.new" \
    && mv "$sandbox/.geniro/planning/feature-x/state.md.new" "$sandbox/.geniro/planning/feature-x/state.md"
  ac=$(run_hook compact "$sandbox" | jq -r '.hookSpecificOutput.additionalContext // ""')
  if grep -qF "SKILL_SLUG: $producer, LOAD_TIER: pipeline," <<<"$ac"; then
    pass "resume protocol: $producer reloads at LOAD_TIER: pipeline"
  else
    fail "resume protocol: $producer should reload at LOAD_TIER: pipeline — got: $(grep -o 'SKILL_SLUG: [^,]*, LOAD_TIER: [a-z-]*' <<<"$ac")"
  fi
done
for producer in setup audit-instructions; do
  sandbox=$(new_sandbox)
  sed "s/^producer: implement$/producer: $producer/" "$sandbox/.geniro/planning/feature-x/state.md" \
    > "$sandbox/.geniro/planning/feature-x/state.md.new" \
    && mv "$sandbox/.geniro/planning/feature-x/state.md.new" "$sandbox/.geniro/planning/feature-x/state.md"
  ac=$(run_hook compact "$sandbox" | jq -r '.hookSpecificOutput.additionalContext // ""')
  if grep -qF "SKILL_SLUG: $producer, LOAD_TIER: rules-only," <<<"$ac"; then
    pass "resume protocol: $producer stays at LOAD_TIER: rules-only"
  else
    fail "resume protocol: $producer should stay at LOAD_TIER: rules-only — got: $(grep -o 'SKILL_SLUG: [^,]*, LOAD_TIER: [a-z-]*' <<<"$ac")"
  fi
done

# ---------------------------------------------------------------------------
# 26. Recovery question — the canonical fourth option, "Update worktree path", is
#     the only fix for validator exit 8 (the saved worktree left `git worktree
#     list`), so it is offered for that failure and for no other.
# ---------------------------------------------------------------------------

sandbox=$(new_sandbox)
cat > "$sandbox/.geniro/planning/feature-x/state.md" <<'EOF'
---
tier: T1.5
producer: implement
schema-version: 1
branch: feature/x
worktree: /no/such/worktree/anywhere
timestamp: 2026-05-19T15:00:00Z
phase: implement
status: in-progress
non-resumable-actions: []
---

body
EOF
ac=$(run_hook compact "$sandbox" | jq -r '.hookSpecificOutput.additionalContext // ""')
if grep -qF "STATE FILE FAILED VALIDATION" <<<"$ac" \
   && grep -qE "^  4\. Update worktree path" <<<"$ac" \
   && grep -qE "^  1\. Delete state file" <<<"$ac" \
   && grep -qE "^  3\. Skip validation" <<<"$ac"; then
  pass "recovery question: a stale worktree: path (validator rc 8) also offers 'Update worktree path'"
else
  fail "recovery question: rc 8 should list options 1-3 plus 'Update worktree path' — got: $(grep -A8 'STATE FILE FAILED' <<<"$ac")"
fi

sandbox=$(new_sandbox)
printf 'not-a-frontmatter\nfoo: bar\n' > "$sandbox/.geniro/planning/feature-x/state.md"
ac=$(run_hook compact "$sandbox" | jq -r '.hookSpecificOutput.additionalContext // ""')
if grep -qF "STATE FILE FAILED VALIDATION" <<<"$ac" \
   && ! grep -qF "Update worktree path" <<<"$ac" \
   && grep -qE "^  3\. Skip validation" <<<"$ac"; then
  pass "recovery question: an unrelated validation failure does not offer 'Update worktree path'"
else
  fail "recovery question: a non-worktree failure must not offer 'Update worktree path'"
fi

# ---------------------------------------------------------------------------
# 27. jq missing → the hook announces its own inactivity instead of silently
#     restoring nothing. PATH carries only dirname, so `command -v jq` fails.
# ---------------------------------------------------------------------------

sandbox=$(new_sandbox)
nojq="$TMPDIR_BASE/nojq-bin"
mkdir -p "$nojq"
ln -sf "$(command -v dirname)" "$nojq/dirname"
bash_bin="$(command -v bash)"
out=$(printf '{"source":"compact","cwd":"%s"}' "$sandbox" | env PATH="$nojq" "$bash_bin" "$HOOK" 2>/dev/null)
rc=$?
if [ "$rc" -eq 0 ] \
   && [ "$(jq -r '.systemMessage // ""' <<<"$out" 2>/dev/null)" != "" ] \
   && jq -r '.systemMessage' <<<"$out" | grep -qF "Geniro hook inactive: jq not found" \
   && [ -z "$(jq -r '.hookSpecificOutput.additionalContext // ""' <<<"$out" 2>/dev/null)" ]; then
  pass "jq missing: exit 0 with a systemMessage naming the inactive hook, nothing restored"
else
  fail "jq missing: rc=$rc out='$out'"
fi

# ---------------------------------------------------------------------------
# 28. Numeric sanitizers. A value `[ -gt ]` cannot use must fall back to the
#     default instead of reaching the test: 0 would archive on every session
#     start, and an all-digit value past the shell's integer range makes the
#     test error out, which silently disables auto-archive (or lock reclaim).
# ---------------------------------------------------------------------------

# 28a. GENIRO_AUTO_ARCHIVE_THRESHOLD=0 → default 5000, so a 2-line log is below it.
sandbox=$(new_sandbox)
mkdir -p "$sandbox/.geniro/knowledge"
printf '%s\n%s\n' '{"type":"discovery","dedup_key":"a"}' '{"type":"discovery","dedup_key":"b"}' \
  > "$sandbox/.geniro/knowledge/learnings.jsonl"
printf '{"source":"startup","cwd":"%s"}' "$sandbox" \
  | GENIRO_AUTO_ARCHIVE_THRESHOLD=0 CLAUDE_PLUGIN_ROOT="$REPO_ROOT" bash "$HOOK" >/dev/null 2>&1
if [ ! -f "$sandbox/.geniro/knowledge/.archive-stale.hash" ]; then
  pass "auto-archive threshold 0 falls back to the default (a 2-entry log is not archived)"
else
  fail "auto-archive threshold 0 was honoured: a 2-entry log was archived"
fi

# 28b. A threshold past the integer range → default 5000, so a 5001-line log IS
#      archived (the broken test used to evaluate false and skip it forever).
sandbox=$(new_sandbox)
mkdir -p "$sandbox/.geniro/knowledge"
awk 'BEGIN { for (i = 1; i <= 5001; i++) printf "{\"type\":\"discovery\",\"dedup_key\":\"k%d\"}\n", i }' \
  > "$sandbox/.geniro/knowledge/learnings.jsonl"
printf '{"source":"startup","cwd":"%s"}' "$sandbox" \
  | GENIRO_AUTO_ARCHIVE_THRESHOLD=99999999999999999999 CLAUDE_PLUGIN_ROOT="$REPO_ROOT" bash "$HOOK" >/dev/null 2>&1
if [ -f "$sandbox/.geniro/knowledge/.archive-stale.hash" ]; then
  pass "auto-archive threshold past the integer range falls back to the default (a 5001-entry log is archived)"
else
  fail "auto-archive threshold past the integer range disabled auto-archive on a 5001-entry log"
fi

# 28c. The hook's inline lock-reclaim fallback (a vendored install ships hooks/
#      without lib/) rejects 0 and an overlong digit string like it rejects junk.
FALLBACK=$(awk '
  /^if ! command -v _geniro_lock_reclaim_secs /{inb=1; next}
  inb && /^fi$/{exit}
  inb{print}
' "$HOOK")
if [ -z "$FALLBACK" ]; then
  fail "hook carries an inline _geniro_lock_reclaim_secs fallback"
else
  bad=""
  for v in 0 00 99999999999999999999 abc ""; do
    got=$(GENIRO_LOCK_RECLAIM_SECS="$v" bash -c "$FALLBACK
_geniro_lock_reclaim_secs")
    [ "$got" = "600" ] || bad="$bad '$v'->'$got'"
  done
  got=$(GENIRO_LOCK_RECLAIM_SECS=45 bash -c "$FALLBACK
_geniro_lock_reclaim_secs")
  [ "$got" = "45" ] || bad="$bad '45'->'$got'"
  if [ -z "$bad" ]; then
    pass "inline lock-reclaim fallback: 0, overlong and junk values resolve to 600; a valid value is kept"
  else
    fail "inline lock-reclaim fallback sanitizer:$bad"
  fi
fi

# ---------------------------------------------------------------------------
# 21. Large learnings log: the coverage jq must stay linear (splits("\n") took
#     ~8s at 2k entries and ~33s at 4k, past the hook's 10s timeout), and a
#     malformed line (archiver rc>=2) must surface the archiver's first stderr
#     line in the systemMessage instead of being dropped.
# ---------------------------------------------------------------------------
sandbox=$(new_sandbox)
mkdir -p "$sandbox/.geniro/knowledge"
_pad="$(printf 'x%.0s' $(seq 1 700))"
awk -v pad="$_pad" 'BEGIN{for(i=1;i<=2000;i++) printf "{\"producer\":\"/debug\",\"scope\":\"x\",\"summary\":\"%s\",\"tags\":[\"bug\"],\"type\":\"diagnosis\",\"ts\":\"2026-05-01T00:00:00Z\",\"trust\":\"verified\",\"dedup_key\":\"k%d\"}\n", pad, i}' \
  > "$sandbox/.geniro/knowledge/learnings.jsonl"
_t0=$(date +%s)
sm=$(run_hook startup "$sandbox" | jq -r '.systemMessage // ""')
_t1=$(date +%s)
if [ "$((_t1 - _t0))" -lt 5 ] && grep -q '2000/2000' <<<"$sm"; then
  pass "2000-entry learnings log: hook finishes in $((_t1 - _t0))s with the coverage suffix"
else
  fail "2000-entry learnings log: took $((_t1 - _t0))s, sm='$sm' (quadratic jq?)"
fi

# Malformed line + count above the auto-archive threshold -> archiver rc 2.
printf '%s\n' '{"producer":"/debug","scope":"x","summary":"old","tags":["bug"],"type":"diagnosis","ts":"2020-01-01T00:00:00Z","trust":"inferred","access_count":0,"recurrence_count":1,"dedup_key":"stale1"}' 'this is not json' >> "$sandbox/.geniro/knowledge/learnings.jsonl"
sm=$(printf '{"source":"startup","cwd":"%s"}' "$sandbox" \
  | GENIRO_AUTO_ARCHIVE_THRESHOLD=10 CLAUDE_PLUGIN_ROOT="$REPO_ROOT" bash "$HOOK" | jq -r '.hookSpecificOutput.additionalContext // ""')
if grep -q 'Auto-archive failed' <<<"$sm" && grep -q 'malformed' <<<"$sm"; then
  pass "archiver rc>=2 surfaces its first stderr line in the hook context"
else
  fail "archiver rc>=2 not surfaced — sm='$sm'"
fi

# Planning root: a state.md in the PRIMARY checkout's planning dir is restored
# from a linked worktree on the same branch (.geniro/ gitignored).
primary="$TMPDIR_BASE/plroot-primary-$$"
mkdir -p "$primary" && cd "$primary" && git init -q -b main \
  && printf '.geniro/\n' > .gitignore && git add .gitignore \
  && git -c user.email=t@t -c user.name=t commit -q -m init || exit 1
linked="$TMPDIR_BASE/plroot-linked-$$"
git worktree add -q "$linked" -b feature/plroot 2>/dev/null || exit 1
mkdir -p .geniro/planning/plroot-task
cat > .geniro/planning/plroot-task/state.md <<'EOF'
---
tier: T1
producer: implement
schema-version: 1
branch: feature/plroot
timestamp: 2026-05-19T15:00:00Z
phase: implement
status: in-progress
non-resumable-actions: []
---

body
EOF
out=$(run_hook startup "$linked")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')
if grep -q "Active task detected" <<<"$ac" && grep -q "plroot-task/state.md" <<<"$ac"; then
  pass "planning root: primary checkout's state.md restored from a linked worktree"
else
  fail "planning root: primary state.md not restored from linked worktree"
fi

# GENIRO_PLANNING_ROOT=worktree: ticket folders live in the linked worktree;
# a ticket started in the main checkout before the switch still resumes.
_wt_state() { # <path> <branch>
  mkdir -p "$(dirname "$1")"
  printf -- '---\ntier: T1\nproducer: implement\nschema-version: 1\nbranch: %s\ntimestamp: 2026-05-19T15:00:00Z\nphase: implement\nstatus: in-progress\nnon-resumable-actions: []\n---\n\nbody\n' "$2" > "$1"
}
primary="$(mktemp -d "$TMPDIR_BASE/wtmode-primary.XXXXXX")"
cd "$primary" && git init -q -b main \
  && printf '.geniro/\n' > .gitignore && git add .gitignore \
  && git -c user.email=t@t -c user.name=t commit -q -m init || exit 1
primary="$(pwd -P)"
linked="$TMPDIR_BASE/wtmode-linked"
git worktree add -q "$linked" -b feature/wtmode 2>/dev/null || exit 1
linked="$(cd "$linked" && pwd -P)"
mkdir -p "$primary/.geniro" "$linked/.geniro"

_wt_state "$linked/.geniro/planning/wtmode-ticket/state.md" feature/wtmode
out=$(GENIRO_PLANNING_ROOT=worktree run_hook startup "$linked")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')
if grep -q "Active task detected" <<<"$ac" && grep -qF "$linked/.geniro/planning/wtmode-ticket/state.md" <<<"$ac"; then
  pass "mode worktree: ticket folder in the linked worktree resumes"
else
  fail "mode worktree: worktree-held ticket not resumed"
fi
grep -qF "New ticket folders for this branch are created under $linked/.geniro/planning" <<<"$ac" \
  && grep -qF "every other .geniro/ file is in the main checkout at $primary/.geniro/" <<<"$ac" \
  && ! grep -qF "set GENIRO_PLANNING_ROOT=worktree" <<<"$ac" \
  && pass "mode worktree: notice names the resolved ticket folder and the main checkout" \
  || fail "mode worktree: notice text wrong"
out=$(run_hook startup "$linked")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')
grep -qF "looked up in the main checkout at $primary/.geniro/" <<<"$ac" \
  && grep -qF "set GENIRO_PLANNING_ROOT=worktree" <<<"$ac" \
  && ! grep -qF "New ticket folders for this branch" <<<"$ac" \
  && pass "mode main: notice keeps the main-checkout sentence and names the setting" \
  || fail "mode main: notice text wrong"

rm -rf "$linked/.geniro/planning"
_wt_state "$primary/.geniro/planning/wtmode-old/state.md" feature/wtmode
out=$(GENIRO_PLANNING_ROOT=worktree run_hook startup "$linked")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')
if grep -q "Active task detected" <<<"$ac" && grep -qF "$primary/.geniro/planning/wtmode-old/state.md" <<<"$ac"; then
  pass "mode worktree: a ticket started in the main checkout before the switch still resumes"
else
  fail "mode worktree: pre-switch ticket in main not resumed"
fi
_wt_state "$linked/.geniro/planning/wtmode-new/state.md" feature/wtmode
out=$(GENIRO_PLANNING_ROOT=worktree run_hook startup "$linked")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')
[ "$(grep -o "wtmode-old/state.md" <<<"$ac" | wc -l | tr -d ' ')" -le 1 ] && grep -qF "$linked/.geniro/planning/wtmode-new/state.md" <<<"$ac" \
  && pass "mode worktree: main-held and worktree-held tickets coexist, worktree-bound one wins" \
  || fail "mode worktree: coexisting tickets mis-resolved"

# Subdirectory session still finds the tree's own planning dir.
mkdir -p "$linked/sub/dir"
out=$(GENIRO_PLANNING_ROOT=worktree run_hook startup "$linked/sub/dir")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')
grep -qF "$linked/.geniro/planning/wtmode-new/state.md" <<<"$ac" \
  && pass "mode worktree: a session in a subdirectory resumes the worktree's ticket" \
  || fail "mode worktree: subdirectory session missed the ticket"

# No lib/: the fallback planning root honours the setting in a linked worktree.
out=$(printf '{"source":"startup","cwd":"%s"}' "$linked" \
  | GENIRO_PLANNING_ROOT=worktree CLAUDE_PLUGIN_ROOT=/tmp/no-such-dir-$$ bash "$HOOK")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')
grep -qF "$linked/.geniro/planning/wtmode-new/state.md" <<<"$ac" \
  && pass "no lib: fallback planning root is the worktree's with the setting on" \
  || fail "no lib: fallback planning root ignored the setting"

# An integration branch in a linked worktree sends everything to main: no
# ticket-folder line, and no hint to turn the setting on.
integ="$TMPDIR_BASE/wtmode-integ"
git -C "$primary" worktree add -q "$integ" -b develop 2>/dev/null || exit 1
integ="$(cd "$integ" && pwd -P)"
out=$(GENIRO_PLANNING_ROOT=worktree run_hook startup "$integ")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')
grep -qF "looked up in the main checkout at $primary/.geniro/" <<<"$ac" \
  && ! grep -qF "New ticket folders for this branch" <<<"$ac" \
  && ! grep -qF "set GENIRO_PLANNING_ROOT=worktree" <<<"$ac" \
  && pass "mode worktree: integration branch gets the main-checkout sentence only" \
  || fail "mode worktree: integration branch notice wrong"
mkdir -p "$integ/.geniro/planning"
out=$(printf '{"source":"startup","cwd":"%s"}' "$integ" \
  | GENIRO_PLANNING_ROOT=worktree CLAUDE_PLUGIN_ROOT=/tmp/no-such-dir-$$ bash "$HOOK")
ac=$(echo "$out" | jq -r '.hookSpecificOutput.additionalContext // ""')
! grep -qF "New ticket folders for this branch" <<<"$ac" \
  && pass "no lib: an integration branch keeps the planning root in main" \
  || fail "no lib: integration branch planning root moved to the worktree"

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------

echo
echo "Tests run:    $TESTS_RUN"
echo "Tests failed: $TESTS_FAILED"
[ "$TESTS_FAILED" -eq 0 ]
