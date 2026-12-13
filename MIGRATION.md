# Migration Notes

Plugin-maintainer-authored breaking-change log consumed by `/geniro:update` Phase 4 and the `/geniro:setup` re-run migration sweep.

**Consumption contract (both consumers).** The `## vX.Y.Z` headings group changes into feature cohorts for human readability — they track plugin features, not the package's semver version, so a cohort's heading number can sit outside the installed package's version range while its features are already live (the "v3.0.0" cohort shipped across several 2.x releases). Consumers therefore do NOT select entries by version range. Walk *every* `### <name>` entry across *all* sections and run its `Auto-detect:` command — these are read-only (`grep` / `find` / `ls` / `printf`-class only — never mutate) and report whether THIS install is affected. The auto-detect output is the sole relevance signal: an empty result means the install is already current for that entry and it is skipped. This contract governs entry selection and the relevance signal; each consumer applies and re-verifies an entry's `Auto-fix:` per its own interaction model.

For users installing the plugin fresh (no pre-existing `.geniro/`), this file is purely informational — `/geniro:setup` writes the current schema directly.

---

## v5.0.0

### Code-search rules in `global.md` are no longer copied into subagent prompts

Skills no longer collect a project's code-search rules into a `PROJECT SEARCH POLICY` slot and paste it into subagent prompts, and most agent prompts no longer say which tool to search or read with. Rules in `.geniro/instructions/global.md` still apply where the file is loaded: the reviewer, codebase research, codebase explorer, knowledge retrieval and reflection agents load it themselves, and `/geniro:implement` delegates receive its `## Rules` and `## Constraints` verbatim.

**Action required:** None.

**Auto-detect:** N/A — a prompt change, not a state change.

**Auto-fix:** N/A

**Severity:** LOW — the finding verifier and the general-purpose spawns that load no instruction file, such as the `/geniro:audit-instructions` reviewers, no longer see those rules, including any off-limits-directory rule.

---

### Task context is restored after a compaction only, not at session start or resume

The SessionStart restore hook now fires on `compact` alone. A new session no longer opens with the "Active task detected" block (task folder, files, recorded decisions, standing rules), and a resumed session no longer gets that block again. The block differs between sessions, so at the front of a new session it broke the prompt cache sessions otherwise share; a resumed session already holds the whole conversation. To pick up an in-flight task in a new session, re-invoke its skill: each skill finds its own `state.md` and resumes from it. Under Cursor, `sessionStart` still restores.

**Action required:** None.

**Auto-detect:** N/A — a hook wiring change, not a state change.

**Auto-fix:** N/A

**Severity:** LOW — post-compaction restore is unchanged; learnings auto-archive now runs after a compaction instead of at every session start.

---

### New opt-in: keep each ticket's folder in its own worktree

Set `GENIRO_PLANNING_ROOT=worktree` (see the README, "Where ticket documents live") and a ticket's folder under `.geniro/planning/` is written to the linked worktree its branch is checked out in, instead of the main checkout. Nothing changes unless you set it; the default stays `main`.

**Action required:** None.

**Auto-detect:** N/A — an opt-in setting, not a state change.

**Auto-fix:** N/A

**Severity:** LOW — behavior is unchanged until the setting is turned on.

---

### Session-bound skill state, the audit report and planning now always live in the main checkout

Every `.geniro/` write now lands in the repository's main checkout, never in a linked git worktree, so everything can be analysed in one place. Session-bound skill state (`/geniro:debug`, `/geniro:refactor`, `/geniro:onboard`, `/geniro:investigate`, `/geniro:resolve`, `/geniro:audit-instructions`) and the `/geniro:audit-instructions` dated report moved from the worktree's `.geniro/state/` to `<main>/.geniro/state/`. A project that tracks `.geniro/planning` in git now gets planning written to the main checkout too, where it can be committed from if you want it in history; the plugin no longer special-cases it. A bare-hub layout (`<hub>/.bare` plus a `<hub>/.git` file) resolves to the hub, not to its first worktree.

Instructions, workflow and actions are read from the main checkout only, so a branch's own committed copy in a worktree no longer overrides main's.

**Action required:** None for most installs. An in-flight run resumes from its old worktree location automatically: the resume check finds `./.geniro/state/<skill>/<slug>/state.md`, moves the whole dir to the main checkout and continues. If your project tracks `.geniro/planning` in git and you committed specs or handoffs inside a worktree's branch, copy or merge those task folders into the main checkout's `.geniro/planning/`: the skills now look only there, so they will not find the committed copies. Likewise merge any `.geniro/instructions/`, `workflow/` or `actions/` edits made on a branch inside a worktree into the main checkout: they no longer override main's.

**Auto-detect:** N/A — nothing to detect; the resume path handles old state.

**Auto-fix:** Manual-only — the planning and instruction/workflow/action merges above.

**Severity:** LOW — old state still resumes; new files land in the main checkout, and instructions, workflow and actions are read from there only.

---

### Review and debug handoffs, the review brief and task-dirs now live together in one unit dir

Every human-facing artifact of one unit of work now sits in one folder, `<PLANNING_ROOT>/<unit>/`, next to `spec.md` and `state.md`. `<PLANNING_ROOT>` is the main checkout's `.geniro/planning`. Moved: the `/geniro:review` handoff to `<unit>/review.md`, the `/geniro:debug` handoffs to `<unit>/debug.md` and `<unit>/debug-adversarial.md`, the review brief to `<unit>/review-brief-<date>.md`; `/geniro:investigate` now saves its answer as `<unit>/investigate-<topic-slug>.md`. Task-dirs created by `/geniro:plan` and `/geniro:implement` resolve under `<PLANNING_ROOT>` instead of the current directory, so a task started in a linked worktree no longer loses its spec and state when the worktree is removed.

Old files keep working: the skills still read `.geniro/state/handoff/from-{review,debug,debug-adversarial}-<branch>.md` when no handoff exists in the unit dir. New runs write only the new paths, so an old handoff you have not moved goes stale once a new run writes beside it.

**Action required:** Move the old handoffs and briefs into their unit dir; the auto-fix does it. A brief moves only when its unit dir is unambiguous; others stay and the loop prints why. Task-dirs inside linked worktrees (`.geniro/planning/*/state.md` under a `git worktree list` path other than the main checkout) are not moved: finish the task, or copy the dir into `<PLANNING_ROOT>` yourself once no session is running it.

**Auto-detect:**

```bash
root="$(git worktree list --porcelain 2>/dev/null | sed -n '1s/^worktree //p')"
find "${root:-.}/.geniro/state/handoff" -maxdepth 1 \( -name 'from-review-*.md' -o -name 'from-debug-*.md' \) 2>/dev/null
find "${root:-.}/.geniro/state/review" -path '*/.geniro/state/review/brief-*.md' 2>/dev/null
```

**Auto-fix:**

```bash
source "${PLUGIN_PATH:-$CLAUDE_PLUGIN_ROOT}/lib/unit-dir.sh" || exit 1
root="$(_geniro_repo_root)"
known=""  # slugs whose real branch a legacy handoff supplied in this run
move_to_unit() { # <file> <branch> <target name>
  unit="$(_geniro_unit_dir "$2")"
  [ -n "$unit" ] || { echo "left $1: no unit dir for '$2'"; return; }
  if [ -e "$unit/$3" ]; then echo "left $1: $unit/$3 already exists"; return; fi
  mkdir -p "$unit" && mv "$1" "$unit/$3" && echo "moved $1 -> $unit/$3"
}
for f in "$root"/.geniro/state/handoff/from-*.md; do
  [ -f "$f" ] || continue
  case "$(basename "$f")" in
    from-review-*) name=review ;;
    from-debug-adversarial-*) name=debug-adversarial ;;
    from-debug-*) name=debug ;;
    *) continue ;;
  esac
  branch="$(awk 'NR==1 && $0 != "---" {exit} NR>1 && /^---/ {exit} /^branch:/ {sub(/^branch:[ \t]*/, ""); print; exit}' "$f" | tr -d "\"'")"
  [ -n "$branch" ] || { echo "left $f: no branch: in frontmatter"; continue; }
  known="$known
$(_geniro_branch_slug "$branch")$(printf '\t')$branch"
  move_to_unit "$f" "$branch" "$name.md"
done
rdir="$root/.geniro/state/review"
while IFS= read -r f; do
  [ -f "$f" ] || continue
  rel="${f#"$rdir"/}"
  base="$(basename "$f")"
  date="$(printf '%s' "$base" | grep -oE '[0-9]{4}-[0-9]{2}-[0-9]{2}\.md$' | sed 's/\.md$//')"
  [ -n "$date" ] || { echo "left $f: no date in file name"; continue; }
  slug="${rel#brief-}"; slug="${slug%-$date.md}"
  case "$rel" in
    */*) branch="$slug" ;;  # nested: the path is the raw branch name
    *)
      branch="$(printf '%s\n' "$known" | awk -F'\t' -v s="$slug" '$1 == s {print $2; exit}')"
      if [ -n "$branch" ]; then :
      elif [ -d "$(_geniro_unit_dir "$slug")" ]; then branch="$slug"
      else echo "left $f: no unit dir or handoff identifies the branch for '$slug'"; continue
      fi ;;
  esac
  move_to_unit "$f" "$branch" "review-brief-$date.md"
done <<EOF
$(find "$rdir" -path '*/.geniro/state/review/brief-*.md' -type f 2>/dev/null | sort)
EOF
```

Nothing is deleted: a file whose target already exists, or whose branch cannot be read, stays where it is and the loop prints why. A top-level brief carries only the branch slug in its name, so it moves only when an existing unit dir resolves for that exact slug or a handoff moved in the same run names the branch. A brief for a branch containing `/` may sit nested (`brief-feat/x-<date>.md`); its path names the raw branch, so it moves unless its target exists, and the emptied directory stays.

**Severity:** LOW — old handoffs are still read, so nothing breaks; the move only brings an in-flight task's files together.

---

### `/geniro:setup` names the commands section `## Essential Commands`, not `## Commands`

A `CLAUDE.md` generated by an earlier `/geniro:setup` carries its build, test, and lint commands under `## Commands`. Skills that look the section up (`/geniro:implement` and `/geniro:refactor` resolve the test command, `/geniro:debug` the test framework) cite it as "Essential Commands", so a project still on the old heading gives them nothing to find by name, and the next setup re-run would otherwise add a second section beside it.

**Action required:** None when you re-run `/geniro:setup`: its merge renames `## Commands` to `## Essential Commands` in the existing file. Without a re-run, rename the heading by hand.

**Auto-detect:**

```bash
grep -HnE '^## Commands[[:space:]]*$' CLAUDE.md AGENTS.md 2>/dev/null
```

**Auto-fix:** Manual-only — the `/geniro:setup` re-run merge renames the heading while preserving the section's content.

**Severity:** LOW — the commands stay in the file; only a by-name lookup misses them.

---

### Instruction scaffolds no longer write placeholder bullets

The scaffolds `/geniro:setup` writes (`plan.md`, `implement.md`) and `/geniro:instructions create` writes (`code-style.md`, `implement.md`, `global.md`) are now section headings with no bullets under `## Rules`, `## Constraints` and each `### After <phase>`. Earlier scaffolds wrote placeholder bullets such as `- (none — add hard limits for /geniro:plan here)` and `- (example: "…")` into `.geniro/instructions/*.md`. The load echo counts every top-level bullet, so those placeholders surfaced as real rules and constraints: a file whose only Constraints bullet was the placeholder loaded as "1 constraint". The `implement.md` scaffold also wrote `- Maximum PR size: 500 lines changed (warn user if exceeded; do not block)` as a constraint, which the new scaffold no longer does.

**Action required:** Delete the placeholder bullets from the main checkout's `.geniro/instructions/*.md`; the auto-fix does it. A file created from the old `implement.md` scaffold also carries "Maximum PR size: 500 lines changed" as a constraint — keep it only if your team chose that limit, since the auto-fix leaves that line alone.

**Auto-detect:**

```bash
root="$(git worktree list --porcelain 2>/dev/null | sed -n '1s/^worktree //p')"
grep -HnE '^[-*] \((none (—|-) add |example: ")' "${root:-.}"/.geniro/instructions/*.md 2>/dev/null
```

**Auto-fix:**

```bash
source "${CLAUDE_PLUGIN_ROOT}/lib/atomic-state-write.sh" || exit 1
root="$(git worktree list --porcelain 2>/dev/null | sed -n '1s/^worktree //p')"
for f in "${root:-.}"/.geniro/instructions/*.md; do
  [ -f "$f" ] || continue
  grep -qE '^[-*] \((none (—|-) add |example: ")' "$f" || continue
  atomic_state_write_cmd "$f" grep -vE '^[-*] \((none (—|-) add |example: ")' "$f"
done
```

Only the matched lines are removed; every other line stays as written.

**Severity:** LOW — a placeholder is inert text, but the load echo overstates how many rules and constraints a project has, and the PR-size line states a limit nobody chose.

---

### `intent` is a reserved reviewer name; `/geniro:review` and `/geniro:implement` run one more reviewer

A new always-fire `intent` reviewer joins `/geniro:review` Phase 2 and `/geniro:implement` Phase 3. It judges the change against its own stated reason — the PR title and body, commit messages, linked ticket, and plan or spec, plus the inline plan's new `Premises:` line under `/geniro:implement` — asking whether each fact the change relies on is true in the code, whether it fixes the root cause rather than a symptom, and whether its scope covers the whole stated problem (`skills/_shared/review-criteria/intent-criteria.md`). It fires at every size, so every run spends one more reviewer: `/geniro:review`'s always-fire set is now five under its size boundary and seven at or over it.

`intent` is now a built-in dimension name, so `skills/_shared/load-custom-reviewers.md` rejects a custom reviewer whose slug is `intent`, as it does for `bugs` or `conventions`: `.geniro/instructions/review-extra/intent.md` is skipped with a one-line warning and stops running.

Related: a finding that the stated reason's factual premise is false is no longer rerouted to "needs you to confirm intent", or kept off the PR at MEDIUM, because the PR or plan describes the behavior as deliberate. A statement of fact the code contradicts is the defect's cause, not a choice.

**Action required:** None for most installs. If `.geniro/instructions/review-extra/` holds a reviewer named `intent`, rename the file and its `slug:` field together (the slug must match the filename) to a name that is not reserved, for example `intent-fit`; until then it does not run.

**Auto-detect:**

```bash
find .geniro/instructions/review-extra -maxdepth 1 -iname 'intent.md' 2>/dev/null
```

**Auto-fix:** Manual-only — the new name is the author's choice.

**Severity:** LOW — only an install with a custom reviewer of that exact name is affected, and it gets a warning; the built-in review is unaffected.

---

### `/geniro:plan` asks one approval instead of four

Phase 5 now authors the three section clusters (Goal & scope / Approach & steps / Safety & done) without a question per cluster, and no longer writes `section_<id>` entries to `approvals[]`. The Phase 8 final approval renders the full spec digest in one chat message — scope map, public surface, steps, test seams, done checklist, and a digest of every section — and "Request changes" names the sections to revise. The cluster gate's "Explain a section further" and "Revise specific sections" picks went with it. The `phase: section-approve` value and the phase file's name are unchanged, and a state file carrying `section_<id>` approvals from an earlier run resumes fine: nothing reads them.

The launch-settings gate at the end of the plan also gains "Yes — use the recommended settings", which pre-sets every field to its default without asking each one; "Let me choose each setting" and "No" are unchanged. A "Request changes" pick is now saved as a `revision_request` entry in `approvals[]`, and the final approval's "Abort — discard spec" becomes "Abort — stop planning", which ends the run cleanly and leaves the uncommitted spec.md on disk.

**Action required:** None for a normal install. If `.geniro/instructions/plan.md` or `global.md` holds a rule or `## Additional Steps` block written around the section-approval or per-cluster gates — a step that runs after each cluster is approved, say — it no longer has a gate to hang on. `/geniro:instructions validate` only ever accepted `After explore` and `After user-approve` as plan anchors, so re-anchor such a step to `### After user-approve` (it runs against the approved, committed spec), or move the intent into a `## Rules` entry.

**Auto-detect:**

```bash
grep -nEi 'section-approve|section approval|cluster (gate|approval)|each cluster|every cluster' .geniro/instructions/plan.md .geniro/instructions/global.md 2>/dev/null
```

**Auto-fix:** Manual-only — whether a gate-shaped rule moves to `After user-approve` or becomes a rule is a judgment call.

**Severity:** LOW — plans still complete and approve; the only loss is a user-authored step or rule that expected a pause after each cluster.

---

### Subagent models are now cost classes (session / light); `GENIRO_CURSOR_SUBAGENT_MODEL` is removed

Every subagent spawn runs at one of two cost classes (`skills/_shared/model-tiering.md` §Cost classes): `session`, the model you chose for the session, or `light`, for work that applies a decision already made or gathers evidence the orchestrator re-checks. Light has two sizes. For example, the test runner and the setup verifier run on the host's smallest current model (`light (smallest)`), and the memory sweep, code delegates, ad-hoc research and the `/geniro:audit-instructions` fix agents run on its mid current model (`light (mid)`); `model-tiering.md` §Cost classes lists every site. Reviewers, finding verifiers and the codebase explorer stay on your session model. A light class never runs above your session model; on Cursor it runs at the session model.

Agents no longer pin a model: every `agents/*.md` declares `model: inherit` and the spawn site names the class, so one agent can run at `session` at one site and light at another. How each host spells the classes is in `model-tiering.md` §Runtime resolution. The `GENIRO_CURSOR_SUBAGENT_MODEL` environment variable that `scripts/build-cursor-agents.sh` read is removed, and the script now fails the build on any agent that declares a model other than `inherit`.

**Action required:** None for a normal install. Two exceptions: if you set `GENIRO_CURSOR_SUBAGENT_MODEL` when regenerating Cursor agents, it is now ignored, so choose the model through the Cursor session model instead; if you maintain a fork whose `agents/*.md` declares a non-`inherit` model, the Cursor build now rejects it, so change it to `model: inherit` and name the class at the spawn site.

**Auto-detect:** N/A — spawn-routing change in the shipped skills with no project-state impact; the environment variable lives in the shell that runs the Cursor build, not in the project.

**Auto-fix:** Manual-only — none required.

**Severity:** LOW — cost routing only; the plugin's own agents and skills are updated together, and the only breakage is a Cursor build of a fork that still pins a model.

---

### Five guard hooks are removed; only the `.geniro/` force-add check remains

`hooks/file-protection.sh`, `hooks/security-pattern-check.sh`, `hooks/block-dangerous-git.sh`, `hooks/block-geniro-deletion.sh`, and `hooks/enforce-state-helper.sh` no longer ship, nor does their shared command parser `lib/write-vectors.sh`. `hooks/hooks.json` registers one PreToolUse hook, `hooks/block-geniro-force-add.sh`, which blocks `git add -f` on `.geniro/` paths — the one check kept from the deletion guard, under its old pattern ID `git-add-force-geniro`. `cursor/hooks.json` drops its `preToolUse` entries to match.

Across ~3,400 transcripts from 21 days the five guards fired 296 times and no block prevented a mistake: most were read-only or intended commands whose text the guards misparsed, the rest ordinary cleanup the run meant to do (`HOOKS.md` §Removed guards).

What they enforced is now a writer's contract. State writes still route through the `atomic-state-write` helpers (`CLAUDE.md` §State Files); destructive git, bulk `.geniro/` deletion, protected-file writes and security patterns fall to the model's judgment, Claude Code's permission system, and `/geniro:review`. Every `allow_patterns` ID except `git-add-force-geniro` retires with its hook — an entry naming one is inert, not an error. A Cursor profile install that still lists a removed script is harmless: the shim answers `{"permission":"allow"}` for a script that does not exist.

**Action required:** None. Optionally drop the now-inert IDs from the project's safety config.

**Auto-detect:**

```bash
grep -lE '"(write-[a-z-]+|safety-json-edit|sec-[a-z-]+|force-push[a-z-]*|reset-hard|branch-delete-force|clean-fd|checkout-mass-discard|restore-mass-discard|update-ref-delete|filter-branch|push-delete|stash-drop|worktree-remove-force|rm-geniro-[a-z-]+|find-geniro-delete|enforce-state-helper)"' .geniro/safety.json 2>/dev/null
```

**Auto-fix:** Manual-only — remove the retired IDs from `allow_patterns[]`; leaving them changes nothing.

**Severity:** LOW — guards are removed, so nothing that used to pass now fails.

---

### Hook guards close several bypass classes; Cursor gains `Delete` coverage and fail-closed; two stale behavior claims corrected

> **Superseded — historical record only.** Every guard this entry hardens — `file-protection.sh`, `security-pattern-check.sh`, `block-dangerous-git.sh`, `block-geniro-deletion.sh` (all but its `.geniro/` force-add check) and `enforce-state-helper.sh` — was removed; see "Five guard hooks are removed; only the `.geniro/` force-add check remains" above. None of the bypass classes below is blocked any more, no `allow_patterns` ID except `git-add-force-geniro` is read, and the Cursor `Delete` routing went with the guards; `cursor/hooks.json` keeps `"failClosed": true` on the one remaining force-add entry. The two corrected behavior claims at the end (review resume, `/geniro:setup`'s restart-session warning) still stand.

A plugin-audit round closed a set of guard gaps that had reopened one hop from earlier fixes, and corrected two doc-only claims that had drifted from what the skills actually do. Nothing here is opt-in — every change either blocks a command that previously passed, or removes a claim that was never true.

**Hook guards now also block:**

- A shell write to `.geniro/safety.json` (`printf … >`, `cp`, an interpreter's `open(…, 'w')`) — previously the only guarded route was the `Edit`/`Write` one, so a single Bash command could self-grant every other bypass. New pattern ID `safety-json-edit` on `file-protection.sh`'s Bash branch, shared with `enforce-state-helper.sh`'s existing file-tool guard on the same path.
- A `/../` segment inside a `.geniro`-bearing path in `enforce-state-helper.sh` and in `security-pattern-check.sh`'s test/fixture carve-out (previously exempted an ancestor directory literally named `tests`/`spec`/`e2e`/`fixtures`/`benchmarks` anywhere above the repo root, including via a `..` escape).
- Mixed-case and option-abbreviated spellings of git and shell commands (`GIT push --force`, `git reset --har`, `BASH -c "..."`) that previously evaded the case-sensitive/full-spelling matchers.
- Glob and brace forms of `.geniro` (`rm -rf .genir?`, `{.geniro,x}`), a `cd .geniro && find … -delete`, an ambiguous shell-variable target, and `mv -t <dir> .geniro` — five further spellings the `.geniro/` deletion guard previously let through.
- `cp -t .git/hooks`, `mv -t .git/hooks`, and `ln -s … .git/hooks/pre-commit` — previously only a plain `cp`/`mv` destination inside `.git/hooks/` was caught, so a git hook (code that runs on the next commit) could still be planted via the `-t`/`--target-directory` form or via `ln`.
- Deletion of a `.geniro/`-bearing path through Cursor's `Delete` file tool. Cursor's file-delete action was previously unguarded entirely — the deletion guard and the protected-path guard were wired only to `beforeShellExecution`, which a `Delete` call never reaches. `cursor/hooks.json` now routes `preToolUse` `Delete` to both.

**Cursor's guards now fail closed.** Cursor's own default is to fail a hook OPEN on a crash, a timeout, or any non-2 exit — an entry has to opt in with `"failClosed": true`. That flag is now set on every Cursor entry for the four data-loss guards (`block-dangerous-git.sh`, `block-geniro-deletion.sh`, `file-protection.sh`, `enforce-state-helper.sh`); `security-pattern-check.sh` (a content scan, not a data-loss guard) stays at the default. A malformed or truncated payload reaching the Cursor shim while `jq` is present no longer silently allows either — it now reaches the guard's own fail-closed scan, the same as when `jq` is absent.

**Two stale behavior claims are corrected, not just documented:**

- `/geniro:review` no longer claims that SessionStart recovery resumes its runs — the restore hook only ever collected `state.md`, and review's own state lives at `state/handoff/from-review-<branch>.md`, so that resume never actually fired. A review run now resumes only by re-invoking `/geniro:review`.
- `/geniro:setup`'s restart-session warning (the old §5.4) is removed, along with the `plugin_version` state field it compared. It could never fire on a normal re-run — the previous successful run deletes the state file the comparison needed — and restarting after a plugin update is `/geniro:update`'s job, which still warns.

**Action required:** None for a normal workflow — every closed class was already meant to be blocked, and the two corrected claims only ever affected what the skill *told* you, not what it *did*. If a saved command, alias, or CI script relied on one of the newly-closed forms above to reach a file the guard now catches (a `cp -t .git/hooks` deploy step, a case-varied `GIT` wrapper, a `.geniro/safety.json` write via `printf`), rewrite it to the guard's suggested alternative (printed on the block) or add the named pattern ID to `.geniro/safety.json` `allow_patterns` if the write is genuinely intended.

**Auto-detect:** N/A — these are hook-behavior changes with no state artifact to grep for; each guard closure only reveals itself when a previously-passing command is now blocked (fail-loud, with the pattern ID and a suggested alternative in the message).

**Auto-fix:** Manual-only — rewrite the blocked command to its suggested form, or add the pattern ID to `.geniro/safety.json` `allow_patterns` for a workflow that genuinely needs the bypass.

**Severity:** MEDIUM — every change tightens an existing safety boundary or removes a false claim; the risk is a script or habit that depended on one of the closed loopholes, not data loss from the change itself. The two behavior corrections are LOW on their own (informational).

---

### Deep mode is removed — `--deep` and everything it gated are gone

Deep mode was an opt-in quality mode on `/geniro:plan`, `/geniro:implement`, `/geniro:review`, and `/geniro:debug` — a 3x generative pass plus majority-vote verification, at 3-5x the token cost, for a run willing to pay it. It is now a pure removal: nothing from the deep path was promoted into the default path, which behaves exactly as the non-deep path always did.

What's gone:

- The `--deep` flag and its `argument-hint` entry on all four skills, and the Standard/Deep depth chooser each skill folded into its early setup question.
- `skills/_shared/deep-mode.md` (the canonical cross-skill contract) and the four `skills/{plan,review,implement,debug}/deep-mode-reference.md` files.
- The spec frontmatter `launch_config.deep_mode` key — `/geniro:plan` no longer writes it and `/geniro:implement` no longer reads it.
- The `deep-mode: <true|false>` state and handoff frontmatter field, and the `deep_mode_choice` `approvals[]` category, on all four skills.

`/geniro:review`'s round ≥2 re-review gate keeps asking scope and steering; only the depth question is gone, so the gate now fires two questions where it used to fire three. `/geniro:resolve` never exposed `--deep`, but it read the same shared tier concept to decide how many verifiers vote on a contested fix or a decline; that ruling — one verifier by default, escalating to a 3-vote majority only when the call is contested or high-stakes — is unchanged and is now stated directly in its own skill rather than by citing the deleted shared file.

**Action required:** Remove `--deep` from any saved command aliases, actions, or `.geniro/instructions/*.md` rules that invoke these four skills — the flag is now inert (read as ordinary argument text) rather than an error. Drop a lingering `deep_mode:` key from a spec's `launch_config` block, a `deep-mode:` line from a task's `state.md` or handoff frontmatter, and any `approvals[]` entry carrying `category: deep_mode_choice` — none of them are read by anything anymore, and leaving them in place is cosmetic debt rather than a broken run (an unrecognized `launch_config` key is never flagged by the spec validator, which only checks its own known key list).

**Auto-detect:**

```bash
grep -rlE '^[[:space:]]*deep_mode:[[:space:]]*(true|false)\b' .geniro/planning 2>/dev/null
grep -rlE '^deep-mode:[[:space:]]*(true|false)\b' .geniro/state .geniro/planning 2>/dev/null
grep -rlE 'category:[[:space:]]*deep_mode_choice' .geniro/state .geniro/planning 2>/dev/null
```

**Auto-fix:** Manual-only — these are stale keys in the user's own spec/state/handoff files, not plugin content: delete the `deep_mode:` line from any `launch_config` block, delete the `deep-mode:` line from state.md/handoff frontmatter, and drop any `approvals[]` entry whose `category` is `deep_mode_choice`. Skippable — every one of them is inert once found, not a source of a broken run.

**Severity:** LOW — losing an opt-in quality flag is not data loss, and a spec carrying a stale `deep_mode` key still validates clean (the Phase 7 `launch_config_consistency` check only requires its own current key list; it never fails on an extra, unrecognized one). Everyone else sees only the narrower flag surface on the four skills.

---

### `/geniro:resolve` fixes the comments itself; the resolve handoff is gone

`/geniro:resolve` was a read-only producer: it triaged an open PR's review comments into a
`spec.md` plus a `from-resolve-<branch>.md` handoff, and `/geniro:implement` applied the fixes and
closed the threads. It is now a 3-phase executor (Fetch & Triage -> Decide -> Fix & Close) that
applies the fixes itself, commits, pushes, posts the replies and resolves the threads, all behind
one ship gate.

What changed for a run:

- **A worth-doing filter decides each comment before any fix.** An ask that is over-engineering,
  outside the PR's scope, would regress working behavior, or is its own separate piece of work is
  `decline`d with an evidence-backed push-back rather than implemented. Every decline is re-checked
  by a fresh verifier before its reply is drafted.
- **Anything that changes behavior is picked by you.** One multi-select gate covers every fix that
  alters an API shape, a default, error semantics, a data format, or ordering. Unpicked items are
  applied to nothing and posted to nothing.
- **Verification is signal-gated.** The old always-on verifier spawn per `fix`/`wontfix` is gone; a
  verifier now runs on a `decline` or a contested `fix` only. An uncontested fix verifies itself by
  landing and passing its test.
- **No spec, no handoff, no `/geniro:implement` leg.** `spec_path:`, `comment_resolutions[]`, the
  `## Comment Resolution Map` spec section, the `related_comments` open-question field, and
  `/geniro:implement`'s `RESOLVE_HANDOFF` signal and Ship-step thread-resolution sub-step are all
  removed. `.geniro/state/resolve/<slug>/` is now swept at terminal exit like the other
  session-bound skills, since nothing downstream reads it.

**Action required:** A `from-resolve-<branch>.md` handoff left over from an earlier run is now inert
— `/geniro:implement` no longer looks for one, so its fixes will not be applied and its threads will
not be closed by that route. Delete the stale handoff and re-run `/geniro:resolve` on the PR, which
re-triages only the threads still unresolved. Any tooling that parses `comment_resolutions[]` needs
to stop expecting it.

**Auto-detect:**

```bash
ls .geniro/state/handoff/from-resolve-*.md 2>/dev/null
```

**Auto-fix:** Manual-only — deleting a handoff discards its recorded verdicts and drafted replies,
so whether to re-run `/geniro:resolve` or work the PR by hand is the user's call.

**Severity:** MEDIUM — only installs holding an unconsumed resolve handoff are affected, and the
failure is inaction (the handoff is ignored) rather than a broken run.

---

### `hooks/file-protection.sh` no longer protects env files

> **Superseded — historical record only.** `hooks/file-protection.sh` itself was removed — see "Five guard hooks are removed; only the `.geniro/` force-add check remains" above. No `write-env` pattern exists to relax and nothing guards env-file writes; `hooks/security-pattern-check.sh`, which this entry says still scans written content, was removed with it. A leftover `write-env` entry in `allow_patterns` is inert.

The `write-env` pattern is removed. Writing, copying, or redirecting into an env file in any
spelling — the populated one, `.env.local`, `.env.production` — is no longer blocked, and the pattern ID
`write-env` no longer exists.

Every carve-out added for this pattern (`.env.example` and the other template spellings, `.env*bak*`)
still left the next legitimate spelling blocking: copying an env file into a fresh worktree, into a
fixture tree, or out of a backup is ordinary setup work, and a run that hits the guard resends the
identical command or hands it back to the user. Content-level secret scanning is unaffected —
`hooks/security-pattern-check.sh` still scans what a write puts INTO a file.

Git internals, lock files, `*.pem`, `*.key`, `credentials.*`, `secrets.*`, `*.tfstate` and `.vault`
are unchanged.

**Action required:** None. A project that listed `write-env` in `.geniro/safety.json`
`allow_patterns` can drop the entry — it now names a pattern that does not exist. An unknown entry
is ignored, so leaving it in place breaks nothing.

**Auto-detect:**

```bash
grep -o '"write-env"' .geniro/safety.json 2>/dev/null
```

**Auto-fix:** Remove the `"write-env"` string from the `allow_patterns` array in
`.geniro/safety.json`, leaving every other entry intact.

**Severity:** LOW — a stale allowlist entry is inert, and the guard relaxing means fewer blocks, not
a broken run. Projects relying on this guard to prevent an accidental env-file overwrite should know
it no longer fires.

---

### `adversarial-tester-agent` is gone; `/geniro:review` no longer authors tests

`agents/adversarial-tester-agent.md` no longer ships (the plugin now carries 7 agents, down from 8). The capability moved, not disappeared: `/geniro:implement` Phase 3 and `/geniro:debug` Adversarial Mode now generate hypotheses and author the same failing-then-passing-verified edge-case tests inline, in the orchestrator's own context, with no separate subagent spawn — the F→P verification invariant and the rule that a bug caught this way is a HIGH finding gating ship are unchanged.

`/geniro:review` drops the capability rather than inlining it. Its Phase 4.3 test-confirmation gate, the `## Authored Tests` handoff section, the Phase 6 failing-tests push gate, and the authored-test carve-out in the reporter boundary are all removed — `/geniro:review` now authors nothing and is strictly read-only end to end. A workflow that relied on review's test-authoring offer, or that parses a `from-review-<branch>.md` handoff for a `## Authored Tests` section, needs to move that expectation to `/geniro:implement` Phase 3 or `/geniro:debug` Adversarial Mode instead.

`--no-adversarial` still works on `/geniro:implement`, but its meaning narrowed along with the mechanism: it now skips the inline edge-case test-authoring step, where it previously skipped spawning the separate agent. The flag's effect at the call site is unchanged — the step still doesn't run — so nothing to do if you already pass it.

Independently, the always-fire reviewer dimension grid in both `/geniro:implement` Phase 3 and `/geniro:review` Phase 2 now scales with the run's own size signal — the two skills key off different signals, each documented in its own column of `skills/_shared/review-grid-scaling.md`. `/geniro:implement` narrows on the codebase-explorer's four-level `change_scope` (fewer dimensions on `trivial`/`small`, the full set on `medium`/`big`, or on any diff whose scanned `Risk flags` matched a signal). `/geniro:review` narrows on its own binary size boundary (>8 files OR >400 LOC), expanding to the full set at or over that boundary or whenever its own computed `risk-tier` reads high. The narrowed set is always announced and recorded, never silently dropped.

**Action required:** If any `.geniro/actions/*.md` or `.geniro/instructions/*.md` file names `adversarial-tester-agent` directly — a custom action that spawns it, or an instruction file that references it by name — update or remove that reference; the agent no longer resolves under any spawn ladder. If your own tooling parses a review handoff for a `## Authored Tests` section, stop expecting one.

**Auto-detect:**

```bash
grep -rl "adversarial-tester-agent" .geniro/actions .geniro/instructions 2>/dev/null
```

**Auto-fix:** Manual-only — the reference is user-authored content; whether to drop it or point at `/geniro:implement`'s inline step is a judgment call.

**Severity:** MEDIUM — an install with a custom action or instruction file naming the deleted agent breaks the next time that file runs; everyone else sees only the narrower `/geniro:review` surface and the scaled reviewer grid, both of which degrade gracefully (fewer or no findings offered, never a failure).

---

### The state-helper guard no longer matches `Bash`

> **Superseded — historical record only.** `hooks/enforce-state-helper.sh` was removed outright — see "Five guard hooks are removed; only the `.geniro/` force-add check remains" above — so neither branch is enforced any more: a state-file write from the shell or through `Edit`/`Write` goes unchecked, and routing it through `atomic_state_write` / `atomic_state_append` is the writer's contract (`CLAUDE.md` §State Files). The `enforce-state-helper` entry in `allow_patterns` that this entry says still governs the file-tool branch is inert, and the T1 dot-prefix scratch exemption described below went with the guard.

`hooks/enforce-state-helper.sh` is registered under the `Edit|Write|MultiEdit|NotebookEdit`
matcher only. Its shell-side branch — redirection, `tee`, `sed -i`, `cp`/`mv` destinations,
`dd of=`, interpreter-mediated writes, and the seven shell-indirection channels it re-ran
itself on — is gone, along with the ~1,100 lines of command parsing behind it.

The branch had no declared target to read, so it inferred one from the command string, and
when the inference failed it matched any `.geniro` string anywhere in the command. Measured
across 1,408 sessions: 67 blocks, compliance under a third of the time, the rest a
near-identical retry or a workaround — including a block on an edit to `MIGRATION.md` whose
prose merely mentioned a state path.

Writing a state file from the shell is now unenforced. It is still wrong: it truncates and
rewrites, so a concurrent reader sees a partial file. Route it through `atomic_state_write` /
`atomic_state_append` per `skills/_shared/atomic-state-write.md`.

The T1 scratch exemption changed shape in the same pass: any dot-prefixed basename under
`.geniro` is now treated as transient, replacing the closed roster of known filenames
(`.kr-out.md` and siblings). A run's own scratch names no longer have to be on a list.

**Action required:** None mechanically. If a project added `enforce-state-helper` to
`allow_patterns` purely to get shell-side writes through, that entry can be dropped — it now
only affects `Edit`/`Write`.

**Auto-detect:**

```bash
grep -l '"enforce-state-helper"' .geniro/safety.json 2>/dev/null
```

**Auto-fix:** Manual-only — the entry still governs the file-tool branch, so whether to drop it
depends on why it was added.

**Severity:** LOW — a guard narrows, so nothing that used to pass now fails.

---

### Three guards stop firing on files that were never the risk

> **Superseded — historical record only.** All three guards named below (`file-protection.sh`, `security-pattern-check.sh`, and `block-geniro-deletion.sh` apart from its `.geniro/` force-add check) were removed — see "Five guard hooks are removed; only the `.geniro/` force-add check remains" above. The carve-outs describe code that no longer ships, and the `write-env`, `write-lockfile`, `worktree-remove-with-state` and `sec-*` IDs in `allow_patterns` are inert.

Each carve-out below comes from a measured false positive, not a theory:

- **`file-protection.sh`** no longer blocks `.env` templates (`.env.example`, `.env.sample`,
  `.env.template`, `.env.dist`, `.env.default(s)`) or `.env` backups (`.env*bak*`) — placeholders
  and pre-edit snapshots, neither carrying a live secret. Lock files are no longer blocked inside
  a disposable tree (`/tmp`, `/private/tmp`, `/var/folders`, a session scratchpad).
- **`security-pattern-check.sh`** skips every pattern for test paths (`__tests__/`, `test(s)/`,
  `spec/`, `e2e/`, `fixture(s)/`, `benchmark(s)/`, `*.spec.*`, `*.test.*`, `*_test.*`, `test_*`,
  `conftest.py`) and session scratchpads. Its patterns describe shapes that are dangerous when
  shipped; test code exercises them deliberately.
- **`block-geniro-deletion.sh`**'s `worktree-remove-with-state` now inspects the worktree before
  blocking, and allows removal when its `.geniro` is absent, empty, or fully tracked. It used
  to fire on command shape alone. The pattern was later removed outright — `git worktree remove`
  is no longer guarded, so a leftover `worktree-remove-with-state` entry does nothing.

Deny messages across `file-protection.sh` and `block-dangerous-git.sh` now name the
non-destructive alternative before the `safety.json` bypass.

**Action required:** None. If a project added `write-env`, `write-lockfile`, or
`worktree-remove-with-state` to `allow_patterns` to work around one of these false positives,
the entry is likely no longer needed — and each one currently disables that pattern everywhere,
including where it should fire.

**Auto-detect:**

```bash
grep -oE '"(write-env|write-lockfile|worktree-remove-with-state|sec-[a-z-]+)"' .geniro/safety.json 2>/dev/null
```

**Auto-fix:** Manual-only — review each listed pattern ID and drop the ones that were added to
silence a false positive this change fixes.

**Severity:** LOW — every change widens what passes.

---

### The gate-render guard is removed

`hooks/enforce-gate-render.sh` no longer ships, and `hooks/hooks.json` registers no `AskUserQuestion` hook. The guard hard-blocked a decision question fired with no visible assistant message in the current turn, and separately blocked a single call batching several product-decision findings. Both rules survive as prose contracts — `skills/_shared/gate-rendering.md` §Turn-completion guard (render, then ask) and `skills/_shared/per-finding-question-reference.md` §Single-finding gate (one finding per call) — but nothing enforces them at the tool boundary. The `gate-render` pattern ID retires with the hook: an `allow_patterns` entry naming it is inert, not an error.

**Action required:** None. Optionally drop the now-inert `gate-render` entry from the project's safety config.

**Auto-detect:**

```bash
grep -l '"gate-render"' .geniro/safety.json 2>/dev/null
```

**Auto-fix:** Manual-only — remove the `gate-render` string from `allow_patterns[]`; leaving it changes nothing.

**Severity:** LOW — a guard is removed, so nothing that used to pass now fails.

---

### `/geniro:plan --prd` and its problem-discovery phase are removed

The `--prd` flag, the Phase 0.5 problem-first interview, the state.md `## Problem Framing` block, and the spec's optional `## Problem & Evidence` section are gone. The phase file `skills/plan/loop-phase-0.5-problem-discovery.md` no longer ships, `problem-discovery` is no longer a `phase:` value, and `## Problem & Evidence` is no longer an allowed body section — the Phase 7 `schema_completeness` check now fails a spec carrying it.

**Action required:** Delete or fold in a `## Problem & Evidence` section on any spec you still re-validate, and re-anchor any `## Additional Steps` block in your plan instructions file that targets the `problem-discovery` phase.

**Auto-detect:** `grep -rl "## Problem & Evidence" .geniro/planning 2>/dev/null; grep -rl "problem-discovery" .geniro/instructions 2>/dev/null`

**Auto-fix:** Manual-only — the section's content is the user's, so folding it into sections 1-3 is a judgment call.

---

### `spec.md` frontmatter `effort_tier` is now validated

Phase 7 gained check 14: `effort_tier` must be present and one of `trivial` / `small` / `medium` / `big`, lowercase. A spec missing the field, or carrying `Trivial`, now fails the validator. The field gates Phase 5 milestone-mode and check 3's research threshold, both of which read the lowercase enum, so an absent or miscased value silently relaxed them.

**Action required:** Add or lowercase `effort_tier` on any spec you re-validate.

**Auto-detect:** `find .geniro/planning -name spec.md -exec sh -c 'grep -qE "^effort_tier: (trivial|small|medium|big)$" "$1" || echo "$1"' _ {} \; 2>/dev/null`

**Auto-fix:** Manual-only — the correct tier is a judgment about the task.

---

### Rule proposals are `/geniro:reflect` only — every other skill's rule offer removed

Five skills used to end a run by offering to write a project rule. All five offers are gone:

| Skill | Removed |
|---|---|
| `/geniro:plan` | Phase 8.6 "Suggest improvements" (Phase 8.7 custom post-approval steps renumbered to 8.6) |
| `/geniro:onboard` | Phase 2.3.5 "Suggest improvements" |
| `/geniro:debug` | Phase 3.4 "Suggest improvements" and the recurring-diagnosis rule-capture offer in Phase 3.3 (cleanup renumbered 3.5 → 3.4, non-resumable updates 3.6 → 3.5) |
| `/geniro:refactor` | The recurring-pattern rule-capture offer in Phase 3.5, plus the "Document as ADR" 4th option on the PRODUCT-DECISION gate and its `adr-documented` terminal state |
| `/geniro:investigate` | The "Save key findings to memory" follow-up pick and the whole Step 4a save-routing walk (CLAUDE.md Domain Context / ADR / learnings / native memory) |

A rule prompt riding the tail of a plan, a debug session, or an onboarding run interrupts the deliverable the user asked for, and the run that produced a lesson is the worst judge of whether it generalizes. Rule mining is now exclusively `/geniro:reflect`, which the user invokes when they want it and which synthesizes candidates in an isolated agent against the full candidate bar.

Nothing is lost from the memory layers: every one of those skills still emits its learnings (`decision`, `diagnosis`, `discovery`, `pitfall`), and `/geniro:reflect` mines them. `/geniro:investigate` keeps its `discovery` emit — only the interactive save-walk is gone, so its terminal state after "Done — answer is sufficient" is now `done` rather than `present-summary-only`.

Two shared files were deleted: `skills/_shared/recurrence-rule-capture.md` and `skills/investigate/save-routing.md`. A user-authored instructions entry referencing either path, or anchoring an `## Additional Steps` block to the removed `/geniro:refactor` `adr-documented` phase value, no longer resolves.

**Auto-detect:** `grep -rln "recurrence-rule-capture\|save-routing\|adr-documented" .geniro/instructions/ 2>/dev/null`

**Auto-fix:** Manual — re-anchor the flagged instruction block to a surviving phase value (`skills/instructions/instructions-authoring-reference.md` carries the per-skill enum), or delete it if it only customized a removed step.

**Severity:** LOW — user-authored instruction files are unaffected unless they named a removed step; no state-file schema changed.

---

### Plugin renamed `geniro-claude-plugin` → `geniro` — reinstall under the new name

Claude Code namespaces plugin-provided skills as `/<plugin-name>:<skill-name>`. Because each skill's frontmatter also carried a hand-written `geniro:` prefix, commands rendered doubled: `/geniro-claude-plugin:geniro:plan`. The plugin manifest name is now `geniro` and the frontmatter prefix is dropped, so commands render as `/geniro:plan` — the form every doc already used.

Agent registration follows the plugin name, so the marketplace-install spawn prefix is now `geniro:<agent>` (e.g. `geniro:reviewer-agent`). The spawn ladder in `skills/_shared/spawn-agent.md` is unchanged otherwise — prefixed → bare → `general-purpose` with the agent body inlined.

**Action required:** Reinstall under the new plugin id. The old id no longer resolves, so `/geniro:update` cannot migrate the install itself:

```bash
claude plugin uninstall geniro-claude-plugin@geniro-claude-harness
claude plugin marketplace update geniro-claude-harness
claude plugin install geniro@geniro-claude-harness --scope user
```

Restart the session afterward. No project state under `.geniro/` changes — instructions, actions, planning artifacts, and learnings are untouched.

**Auto-detect:** `grep -l "geniro-claude-plugin@geniro-claude-harness" "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/plugins/installed_plugins.json" 2>/dev/null`

**Auto-fix:** Manual-only — the uninstall/install pair above mutates the global plugin registry and must be run by the user.

**Severity:** HIGH — until reinstalled, the plugin's commands still resolve under the old doubled names and `claude plugin update` cannot find the new id.

---

### `evidence-on-completion` Stop hook removed

The `require-evidence-on-completion.sh` Stop hook — which scanned the last assistant message for completion-claim phrases ("shipped", "all tests pass", "ready to ship") not backed by an Evidence Block and emitted a stderr reminder — has been removed, along with its `evidence-stop` allowlist pattern ID. It was warn-only and never blocked. Stop hooks fire roughly 50-80% of the time, so as a reminder it was unreliable by construction while still costing a registration, a documentation section, and a test suite to maintain. The Evidence Standard is unchanged and its enforcement was never the hook: `skills/_shared/evidence-standard.md` is enforced in consumption — a reviewer-agent attaches an Evidence Block at emit-time, and an orchestrator re-runs validation itself rather than trusting a prior PASS report. What is gone is a reminder that fired on some turns, not a gate.

**Action required:** Optional — if your project's `.geniro/safety.json` `allow_patterns` lists `evidence-stop`, that entry is now an inert no-op and can be removed. Leaving it in place causes no harm.

**Auto-detect:** `grep -l 'evidence-stop' .geniro/safety.json 2>/dev/null`

**Auto-fix:** Manual-only — remove the `"evidence-stop"` string from `.geniro/safety.json` `allow_patterns` if present (a user-file JSON edit; left in place it is harmless).

**Severity:** LOW — the hook lived in the plugin (auto-removed on update), it never blocked anything, and the only user-side residue is an inert allowlist entry.

---

### New opt-in shape: `/geniro:reflect --this-session`

`/geniro:reflect` gains a third input shape. `--this-session` mines the session you are running in rather than past transcripts on disk: nothing is selected from disk, the corrections are extracted inline from the live conversation, and synthesis still runs in the same isolated agent. Because it reads no transcript file, this shape works outside Claude Code too — the search-string and empty shapes still need Claude Code's transcript layout.

**Action required:** None. The shape is additive and off by default — an invocation that does not type it behaves exactly as before, and no state-file schema changed.

**Auto-detect:** N/A — behavior change in the shipped skills with no project-state impact.

**Auto-fix:** Manual-only — none required.

**Severity:** LOW — new opt-in behavior only; nothing existing changes.

---

### `approvals[]` gains an optional `classes_shown` field

T1.5 `state.md` and T2 handoff `approvals[]` entries admit a new field, `classes_shown: [<action-class>, ...]`, drawn from the same enum as `non-resumable-actions[].action` (`git-push`, `pr-created`, `pr-comment-posted`, `pr-review-comment-batch`, `pr-comment-amended`, `git-commit`, `slack-notify-sent`, `release-tagged`). It records which action classes an outward-facing approval gate actually named in its question, options, or blast-radius render — the boundary a later action gets checked against. `hooks/session-start-restore.sh`'s Block 5d renderer surfaces it alongside `why` and `result` when the producer recorded it; an entry that lacks the field renders exactly as it did before this change, with no empty label or placeholder.

The field must be written as an inline flow sequence (`classes_shown: [git-push, pr-created]`), never a YAML block sequence. The restore hook's frontmatter block-list parser treats any line starting with whitespace + `-` + a space as the start of the next `approvals[]` entry, so a block-style `classes_shown:` list is misread as a second, phantom entry — the real entry flushes early (any `why`/`result` written after it lands on the phantom instead) and the approvals count inflates by one, whatever the class count.

**Action required:** None. Every `approvals[]` entry written before today lacks the field and keeps resuming unchanged; a producer opts in per-entry by adding it in inline flow form.

**Auto-detect:**

```bash
grep -rlE '^[[:space:]]*classes_shown:[[:space:]]*$' .geniro/planning .geniro/state 2>/dev/null
```

(A hit is a `classes_shown` written as a YAML block sequence — the one shape this hook cannot parse. Empty output means every occurrence on disk, if any, is already inline.)

**Auto-fix:** Manual-only — rewrite the flagged block sequence as a single inline flow line (`classes_shown: [<same items>]`).

**Severity:** LOW — additive optional field; an install with no `classes_shown` anywhere is unaffected, and existing entries validate and render unchanged.

---

## v2.78.0

### Automatic post-task improvement suggestions removed — run `/geniro:reflect` instead

> **Superseded — historical record only.** The trailing clause below — that `/geniro:plan` and `/geniro:onboard` keep their inline candidate-drafting steps and that the recurring-pattern rule offers in `/geniro:debug` and `/geniro:refactor` are unchanged — no longer holds. All four were removed by *"Rule proposals are `/geniro:reflect` only — every other skill's rule offer removed"* (in the v5.0.0 section). No action beyond that entry.

`/geniro:implement`, `/geniro:review`, and `/geniro:refactor` no longer spawn the `reflection-agent` automatically after a run settles — the "Suggest improvements" step (and its background-spawn/drain machinery) is removed from all three. Rule and improvement mining is now the dedicated `/geniro:reflect` skill: run it on demand to analyze recent sessions — diffs, findings, or transcript extracts — for durable rule candidates, walked one at a time with the same candidate bar and routing targets as before. `/geniro:plan` and `/geniro:onboard` keep their inline candidate-drafting steps, and the recurring-pattern rule offers in `/geniro:debug` and `/geniro:refactor` are unchanged.

**Action required:** None beyond awareness — run `/geniro:reflect` when you want improvement suggestions; no state-file schema changed.

**Auto-detect:** N/A — behavior change in the shipped skills with no project-state impact.

**Auto-fix:** Manual-only — none required.

**Severity:** LOW — the same suggestions remain available on demand; nothing fires automatically anymore.

---

### `/geniro:implement` no longer patches docs at Ship

The "Update Docs" Ship sub-step is removed from `/geniro:implement` — a run no longer edits documentation files itself before shipping. Documentation staleness is still covered: the architecture reviewer's docs-staleness check in the Phase 3 self-review flags docs the diff made stale as ordinary findings, which route through the normal fix loop and gates.

**Action required:** None — docs-staleness findings still surface via the self-review; apply them like any other finding.

**Auto-detect:** N/A — behavior change in the shipped skill with no project-state impact.

**Auto-fix:** Manual-only — none required.

**Severity:** LOW — removes an automatic edit step; the review-side check preserves coverage.

---

### `/geniro:plan` Phase 7.5 spec-challenge fires on every plan

The pre-approval spec-challenge — which re-verifies the spec's cited claims against live code and red-teams the approach before the human approval gate — runs on every plan, at every effort tier. It previously ran only on Big-tier or `--deep` runs, which left the fact-check off for most plans and pushed the first real claim verification into `/geniro:implement`, after the plan was already approved. The pass no longer generates competing alternative approaches in either mode — approach search belongs to Phase 4, which runs earlier with the user in the loop.

**Action required:** None. Expect one extra verification pass per plan, its cost scaled to the spec's own claim count.

**Auto-detect:** N/A — behavior change in the shipped skill with no project-state impact.

**Auto-fix:** Manual-only — none required.

**Severity:** LOW — the pre-edit fact-check in `/geniro:implement` remains always-on as the backstop.

---

### `/geniro:plan` no longer researches library candidates at plan time

The plan-side build-vs-buy check no longer spawns a web-research agent or lists candidate libraries. Build-vs-buy stays a textual consideration in approach prose: a spec names a package only when it is already in the project manifest or the user named it, otherwise it describes the capability generically. Candidate research, registry existence-verification, and the binding install confirmation live in `/geniro:implement` Step 8.5, unchanged.

**Action required:** None — library adoption still requires the explicit confirmation gate in `/geniro:implement`.

**Auto-detect:** N/A — behavior change in the shipped skill with no project-state impact.

**Auto-fix:** Manual-only — none required.

**Severity:** LOW — moves the research later in the pipeline; the adoption gate is unchanged.

---

### `/geniro:review` merges the `guidelines` and `rules-compliance` dimensions into `conventions`

One always-fire `conventions` dimension now covers the scopes of the former `guidelines` and `rules-compliance` dimensions — it reads all three criteria files (style rubrics + repo-modal patterns + authored-rule citations when the repo has rule files). Findings previously tagged `guidelines` / `rules-compliance` now surface under `conventions`; see `skills/review/phase-2-spawns.md` §2.1 for the current always-fire / conditional split. Custom reviewers under `.geniro/instructions/review-extra/` are unaffected, but instruction files that reference the retired dimension names should update to `conventions`.

**Action required:** Check `.geniro/instructions/review-extra/` and other instruction files for references to the retired dimension names and update them to `conventions`.

**Auto-detect:**

```bash
grep -rn "guidelines\|rules-compliance" .geniro/instructions/ 2>/dev/null
```

(Empty output = not affected.)

**Auto-fix:** Manual-only — update matched references to `conventions` (context-dependent prose edits).

**Severity:** LOW — findings keep surfacing under the merged dimension; only stale name references need touching.

---

### Reflection improvement suggestions now fire only on substantial runs

> **Superseded — historical record only.** The automatic spawn this entry narrows was removed wholesale by *"Automatic post-task improvement suggestions removed — run `/geniro:reflect` instead"* (above). Nothing described below still fires; run `/geniro:reflect` on demand instead. No action.

The post-task `reflection-agent` spawn — which proposes project-rule improvement candidates after a run settles — is now conditional: `/geniro:review` spawns it only when the finalized report keeps 3 or more findings, and `/geniro:implement` only when the change scope is big. When it fires, behavior is unchanged (background spawn, candidates drained before the run exits). `/geniro:refactor`'s synchronous reflection spawn is unchanged.

**Action required:** None — small runs simply skip the improvement-suggestion pass.

**Auto-detect:** N/A — behavior change in the shipped skill with no project-state impact.

**Auto-fix:** Manual-only — none required.

**Severity:** LOW — conditional skip of an advisory step; no schema, state, or user-file change.

---

### `/geniro:review` re-runs no longer collapse repeats into a Carried-over section

On a round ≥2 re-run, an unchanged repeat finding now stays in the main `## Findings` list with its `repeat-of-prior-round` marker, and the report + handoff carry a one-line repeats count in the Disposition line (`<R> repeated unchanged from round <N-1>`). There is no `## Carried-over from round N` section, and the re-review gate no longer asks a repeat-handling question. The `rereview_repeat_handling` approvals category is retired — values persisted by older runs are read by no consumer and are ignored harmlessly (same pattern as the removed `--tdd` flag). A `## Carried-over` section in a handoff produced by an older version is simply absent from the next handoff `/geniro:review` produces.

**Action required:** None — the next `/geniro:review` run writes the handoff in the new shape.

**Auto-detect:**

```bash
grep -l "## Carried-over" .geniro/state/handoff/from-review-*.md 2>/dev/null
```

(Hits = handoffs produced by the older version; re-run `/geniro:review` to regenerate.)

**Auto-fix:** Manual-only — none required (re-running `/geniro:review` regenerates the handoff).

**Severity:** LOW — presentation-only change; old persisted values degrade to no-ops.

---

## v3.0.0

The v3 release lands the /implement 3-phase rewrite, MANDATORY /review spawn list with pre/post-spawn verification gates, /plan workflow_refs[] tracker linkage (m5-v2 schema), cluster-gated `/plan` approval (three dependency-ordered gates) with restored Phase 2 Visual Companion, structured `open_questions[]` in T2 handoffs with a 3-gate safety chain, T1/T1.5 state tier split for Ship-cleanup preservation, and universal `model: inherit` for all plugin subagents. Seven changes need user attention; auto-fix is provided where mechanical, manual review is called out where judgment is needed.

---

### Persistent `.geniro/` content now writes to the main repo checkout (primary worktree)

`/geniro:instructions` CRUD, `/geniro:actions` create/edit/delete, and `/geniro:setup`'s instruction/workflow scaffolds now resolve their write target to the main repo checkout (the primary worktree root) instead of the invoked worktree's cwd, so instructions, actions, and workflow files authored from a linked git worktree survive `git worktree remove`. `/geniro:actions` edit/delete no longer refuse cross-worktree operations — they resolve to the canonical main-repo copy (the local copy when only it exists; one question only when both copies exist and differ). `run`/`list`/`validate` keep the local-wins read behavior unchanged, so worktree-local copies from older versions are still read in place.

**Action required:** None for main-worktree users. Users with live linked worktrees holding locally-authored instructions/actions should copy them into the main checkout's `.geniro/` (one manual `cp` per file) so they survive worktree removal.

**Auto-detect:**

```bash
[ "$(git rev-parse --git-dir 2>/dev/null)" != "$(git rev-parse --git-common-dir 2>/dev/null)" ] && find .geniro/instructions .geniro/actions -maxdepth 2 -name '*.md' 2>/dev/null
```

(Reports worktree-local instruction/action files when the session runs from a linked worktree; empty from the main checkout.)

**Auto-fix:** Manual-only — copy each listed file to the same path under the main checkout, then keep or delete the worktree copy depending on whether it is an intentional branch-local variant (reads still prefer the local copy).

**Severity:** LOW — reads keep local-wins so nothing breaks in place; the change only moves where new writes land.

---

### `config-weakening` safety hook removed

The `block-config-weakening.sh` PreToolUse hook — which hard-blocked edits to an existing linter / formatter / type-checker config file (eslint / prettier / biome / ruff / tsconfig / golangci) so a check could not be silenced at edit time — has been removed, along with its `config-weakening` allowlist pattern ID. Editing those config files is no longer guarded at edit time, so intentional config tuning no longer needs a bypass; `/geniro:review` still flags a config change that weakens a rule when it reads the resulting diff.

**Action required:** Optional — if your project's `.geniro/safety.json` `allow_patterns` lists `config-weakening`, that entry is now an inert no-op and can be removed. Leaving it in place causes no harm.

**Auto-detect:** `grep -l 'config-weakening' .geniro/safety.json 2>/dev/null`

**Auto-fix:** Manual-only — remove the `"config-weakening"` string from `.geniro/safety.json` `allow_patterns` if present (a user-file JSON edit; left in place it is harmless).

**Severity:** LOW — the hook lived in the plugin (auto-removed on update); the only user-side residue is an inert allowlist entry.

---

### spec.md section 9 gains an optional per-criterion `verify:` command

`/geniro:plan` specs may now attach an optional `verify: <shell command>` line to a section 9 (Validation) criterion — a single acceptance command for that criterion, distinct from the project-wide test suite. After the end-of-phase suite goes green, `/geniro:implement` runs each `verify:` command once (via its own Bash, not `test-runner-agent`), classifies the result on the existing `{ALL_GREEN, HAS_FAILURES, INFRA_ERROR}` verdict taxonomy, and attaches the result as evidence; a failing `verify:` routes into the same message-first escalation prompt so the human stays the ship decider. The field is OPTIONAL and backward-compatible — a spec with no `verify:` line behaves exactly as before (prose-only verification). The validator (`validator-checks.md` check #8 `validation_method`) gains a shape-only sub-rule: a present `verify:` must be a non-empty command string; it never executes the command. `verify:` is a body-level field (not frontmatter), so it is independent of `geniro_schema_version` (m5-v1 / m5-v2).

**Action required:** None — existing specs without `verify:` keep working unchanged. New `/geniro:plan` runs may add `verify:` lines per criterion; `/geniro:implement` picks them up organically.

**Auto-detect:** N/A — additive optional field (absent `verify:` = prior behavior); nothing to detect in an existing install.

**Auto-fix:** Manual-only — none required.

**Severity:** LOW — additive optional spec field with graceful absence handling; no schema-version bump, no state migration.

---

### `/geniro:review` re-runs can collapse unchanged repeat findings into a Carried-over section

> **Superseded — historical record only.** The Carried-over section and the repeat-handling choice this entry introduces were both removed by *"`/geniro:review` re-runs no longer collapse repeats into a Carried-over section"* (above). Nothing described below still fires — an unchanged repeat stays in the main `## Findings` list, and the `rereview_repeat_handling` approvals category is retired. Follow the removal entry, not this one. No action.

A round ≥2 `/geniro:review` re-run now offers a "Repeat findings" choice at the re-review gate: move unchanged repeats (issues raised in an earlier round and never fixed, surfacing identically this round) into a collapsed `## Carried-over from round <N>` handoff section, or keep every repeat in the main findings list. The choice routes presentation only — under either pick every repeat stays in the report and in the handoff, and a repeat that strengthened since last round (fresh convergence, a newly-reachable code path, or a verifier confirmation absent before) still promotes back to the active `## Findings` list. The pick persists as a new `approvals[]` category `rereview_repeat_handling`. A first review or fresh-PR round has no prior round to carry over from, so the section and the choice never appear there.

**Action required:** None — first-review and fresh-PR runs are unaffected; the new section and gate only appear on a round ≥2 re-run, and the collapse is opt-in per run.

**Auto-detect:** N/A — additive `/geniro:review` behavior, no existing install state to migrate.

**Auto-fix:** Manual-only — none required.

**Severity:** LOW — additive re-review behavior with an opt-in section and a new approvals category; no schema-version bump, no state migration.

---

### `/geniro:actions run` no longer asks for confirmation

The run-mode risk-class confirmation gate is removed. Previously `/geniro:actions run <name>` confirmed before executing — a 1-click prompt for `medium` actions and a Cancel-default prompt for `high` actions. Now every action runs directly: invoking `/geniro:actions run <name>` IS the authorization, so no "are you sure?" prompt fires regardless of `risk_class`. The `risk_class` frontmatter field is unchanged and still required — it now drives only the `list` Risk column, the `delete` high-risk warning, the validate lint rules, and the L2 learning tag. Operational WAIT points are unaffected (cross-worktree confirmation, free-text action picker, tool-scope gap prompt, and any `[AUQ]`/`## Confirm:` checkpoint an action author placed inside the body). The run-mode rejection-signal emit to `learnings.jsonl` is also removed (there is no longer a confirmation to reject).

**Action required:** None — existing actions and their `risk_class:` values keep working as-is; the only change is that runs no longer prompt.

**Auto-detect:** N/A — behavior change in the shipped skill with no project-state impact.

**Auto-fix:** Manual-only — none required.

**Severity:** LOW — removes a prompt; no schema, state, or user-file change.

---

### `--tdd` / `--standard` flags removed from `/geniro:review`

The Standard/TDD mode axis is gone from `/geniro:review`. The post-review test-confirmation gate was, at the time of that change, the only remaining test question: it fired automatically in every run whose kept findings included testable ones, offering to author failing tests for them, with a Failing-tests gate gating any commit/push of the authored tests. Passing `--tdd` or `--standard` no longer changes behavior (test authoring never filtered the posted finding set, so the post set is unchanged). The `mode:` frontmatter field and `- Mode:` summary line are dropped from new review handoffs; values persisted by older runs (`mode: tdd` / `mode: standard`, `tdd_mode_choice` approvals) are read by no consumer and are ignored harmlessly.

*[Updated: the post-review test-confirmation gate and its Failing-tests push gate described above have since been removed entirely — `/geniro:review` now authors no tests in any run and posts findings only. Edge-case test authoring lives in `/geniro:implement` Phase 3 and `/geniro:debug` Adversarial Mode; see `skills/_shared/reporter-boundary.md` §1.]*

**Action required:** None — remove `--tdd` / `--standard` from any saved command aliases, actions, or notes that invoke `/geniro:review`; the flags are now inert.

**Auto-detect:** N/A — flag removal with no project-state impact; stale `mode:` values in pre-update handoff files are ignored and disappear when `/geniro:review` next overwrites the handoff.

**Auto-fix:** Manual-only — none required.

**Severity:** LOW — behavior-preserving removal; old state-file values degrade to no-ops.

---

### `--simplify` flag removed from `/geniro:review`

The `--simplify` flag (and its `simplify-mode` handoff field) is gone from `/geniro:review`. The reuse / quality / efficiency lens it added is now covered by the always-on review dimensions — architecture (reuse, premature abstraction), conventions (modal-pattern drift, and the naming / dead-code scope of the former `guidelines` dimension it now covers), and optimizations (efficiency) — at their standard thresholds. Applying a simplification is downstream work (`/geniro:implement` or `/geniro:refactor`), not part of producing a review. Passing `--simplify` no longer changes behavior (it is read as ordinary argument text and ignored); the dedicated `simplify-criteria.md` reference file is removed.

**Action required:** None — remove `--simplify` from any saved command aliases, actions, or `.geniro/instructions/review*.md` rules that invoke `/geniro:review`; the flag is now inert. A project that relied on the aggressive simplify thresholds still gets the same finding classes from the standard dimensions at their normal thresholds.

**Auto-detect:**

```bash
grep -rl -- '--simplify' .geniro/instructions/ .geniro/actions/ 2>/dev/null
```

**Auto-fix:** Manual-only — drop the now-inert `--simplify` token from the matched instruction/action files.

**Severity:** LOW — behavior-preserving removal; the flag degrades to a no-op and the simplify lens persists via the standard dimensions.

---

### `Validation:` enum on m6-v2 review handoffs gains `unverified`

The per-finding `Validation:` field in `.geniro/state/handoff/from-review-<branch>.md` admits a fourth value, `unverified` — orchestrator-assigned when the Phase 4.2 per-finding verifier fails to spawn after retry (never agent-emitted). The finding stays in the report (fail-open), is excluded from the PR post set, and is surfaced under `## Caveats`. A pre-update consumer reading a post-update handoff treats `unverified` as a value outside its three-value enum at the Pre-Post guard and aborts the post — fail-loud, no silent corruption.

**Action required:** None for current installs. If a PR post aborts on an unexpected `Validation:` value, the consuming session is running an older plugin version — update it (or re-run `/geniro:review` after resolving the failed verifier spawn) and retry.

**Auto-detect:**

```bash
grep -l "Validation: unverified" .geniro/state/handoff/from-review-*.md 2>/dev/null
```

**Auto-fix:** Manual-only — update the plugin in the consuming session, or re-run `/geniro:review` to regenerate the handoff once verifier spawns succeed.

**Severity:** LOW — cross-version skew only; the Pre-Post guard fails loud at the posting boundary.

---

### State-helper enforcement now hard-blocks direct writes to `.geniro/` state paths (incl. Bash-side)

> **Superseded — historical record only.** The hard-block this entry describes no longer exists. `hooks/enforce-state-helper.sh` first lost its Bash-side coverage ("The state-helper guard no longer matches `Bash`" above), then was removed with the other guards — see "Five guard hooks are removed; only the `.geniro/` force-add check remains" above. No hook checks a write to a canonical `.geniro/` state path, from the shell or the file tools; routing it through `atomic_state_write` / `atomic_state_append` is the writer's contract (`CLAUDE.md` §State Files), and an `enforce-state-helper` entry in `allow_patterns` is inert.

`hooks/enforce-state-helper.sh` flips from warn-mode to hard-block, and now also covers the `Bash` tool. Direct `Edit`/`Write`/`MultiEdit` to a canonical state path under `.geniro/` (`.geniro/state/`, `.geniro/planning/`, `.geniro/knowledge/`, `.geniro/instructions/`, `.geniro/actions/`, `.geniro/workflow/`, `.geniro/.geniro-state.json`) is blocked (exit 2), as are Bash-side writes into the same paths (redirection `>`/`>>`, `tee`, in-place `sed -i`, `cp`/`mv` destinations, `dd of=`). Reads stay allowed, commands invoking the sanctioned helpers (`atomic_state_write` / `atomic_state_append`) are allowed, and paths under `.geniro/state/tdd/` are exempt (the TDD cycle's own RED-phase state file, written via its own mktemp + mv procedure, per `skills/_shared/tdd-cycle.md` §State file contract). The prior warn-mode let a consumer session ignore 42 warnings in one run; the block makes the contract enforceable.

**Action required:** Route writes to `.geniro/` state paths through `atomic_state_write` / `atomic_state_append` (per `skills/_shared/atomic-state-write.md`). If a workflow legitimately needs to bypass the guard, add `enforce-state-helper` to `.geniro/safety.json` `allow_patterns`.

**Auto-detect:** N/A — only reveals itself when a blocked write occurs (fail-loud); the hook output prints the exact bypass ID to add.

**Auto-fix:** Manual-only — route writes through `atomic_state_write` / `atomic_state_append`, or add `enforce-state-helper` to `.geniro/safety.json` `allow_patterns`.

**Severity:** MEDIUM — fail-loud with the bypass ID; no silent corruption possible, but a workflow that hand-wrote a state file directly will now stop until migrated to the helper or allowlisted.

---

### Post-task improvement suggestions now fire across implement / refactor / review / plan / onboard

> **Superseded — historical record only.** The automatic `/implement`, `/refactor`, and `/review` spawns this entry added were removed by *"Automatic post-task improvement suggestions removed — run `/geniro:reflect` instead"* (in the v2.78.0 section), which also retires the trailing "Improvements" prompt in those three skills; `/geniro:reflect` covers that work on demand. `/plan`'s and `/onboard`'s inline candidate-drafting steps were themselves later removed — see the v5.0.0 section, *"Rule proposals are `/geniro:reflect` only — every other skill's rule offer removed"*. Nothing from this entry still ships. No action.

A new read-only `reflection-agent` (with inline equivalents in /plan and /onboard) synthesizes durable project-rule improvement candidates at the end of a task and offers to route them to CLAUDE.md / `.claude/rules/` / `.geniro/instructions/` / ADR. `/implement` Phase 3 moves its "Suggest Improvements" step ahead of the Ship-mode prompt (previously a post-PR trailing step that got dropped on wrap-up); `/review`, `/plan`, and `/onboard` gain the step for the first time. The user approves before anything is written — instruction-scoped rules hand off to `/geniro:instructions create`; declines are logged so they do not re-surface.

**Action required:** Informational — the agent and steps ship with the update automatically; no project-state migration. Expect a new optional "Improvements" prompt at the end of these skills (skipped silently when nothing durable was learned).

**Auto-detect:** N/A — additive behavior change; nothing to detect in an existing install.

**Auto-fix:** Manual-only — none required.

**Severity:** LOW — additive and opt-in at the prompt; on an Opus orchestrator session, each `/implement` / `/refactor` / `/review` run adds one more read-only subagent spawn (set orchestrator tier via `/model sonnet` if cost-sensitive).

---

### Ship cleanup now preserves durable artifacts (T1 → T1.5 split)

`/geniro:implement` Phase 3 Ship sub-step now preserves `spec.md`, `state.md`, `plan-*.md`, `milestone-*.md` (the new T1.5 durable layer). Only transient working files (`.kr-out.md`, `.ce-out.md`, `.tr-out.md`, `.adversarial-out.md`, `.spec-challenge-out.md`, `.research-out.md` / `.research-<facet>.md`, `notes.md`, `playwright-verify.png`) delete at terminal exit. Downstream `/geniro:review` spec-compliance and `/geniro:implement` adjustment routing now find their context reliably across runs.

**Action required:** Delete leftover transient files inside finished task-dirs. These are left by runs that predate the cleanup contract OR by any run that ended without reaching its cleanup (interrupted session, killed terminal) — the detector cannot distinguish file origin, only that the file outlived its run. This entry deliberately doubles as a recurring sweep: it is the system's only channel for catching transients left by interrupted runs, so re-detection on a later update means NEW leftovers appeared since the last sweep, not that the previous fix failed.

Both commands below sweep the current checkout's `.geniro/planning` and the main checkout's, and share one liveness predicate: a transient is a leftover only when its task-dir's `state.md` is missing or terminal (`phase:` done/aborted/routed/failed/escalated/ship-committed-only/self-review-only/debug-handoff/ship-summary-only/adversarial-aborted/verify-summary-only/reverted/adr-documented/map-truncated/present-summary-only, or `status:` done/completed/failed/aborted/routed — mirroring the session-restore hook's full terminal sets in `hooks/session-start-restore.sh`). Transients inside a live task-dir are the working files of an in-flight run, not leftovers — they are never matched, and they become detectable once that task finishes. A status-blind glob here once flagged (and would have deleted) a running `/implement` task's research outputs. `notes.md` is deliberately excluded from this sweep: the name is plausibly user-authored content, so an external sweep deleting it risks data loss — `/geniro:implement`'s own in-run cleanup handles its `notes.md`.

**Auto-detect:**

```bash
pr="$(source "${PLUGIN_PATH:-$CLAUDE_PLUGIN_ROOT}/lib/repo-root.sh" && _geniro_repo_root)"; [ "$pr" = "$(pwd -P)" ] && pr=""
find .geniro/planning ${pr:+"$pr/.geniro/planning"} -maxdepth 2 \( -name '.kr-out.md' -o -name '.ce-out.md' -o -name '.tr-out.md' -o -name '.adversarial-out.md' -o -name '.spec-challenge-out.md' -o -name '.research-*.md' -o -name 'playwright-verify.png' \) -exec sh -c '
  for f do
    s="${f%/*}/state.md"
    if [ ! -f "$s" ] || grep -Eq "^phase:[[:space:]]*(done|aborted|routed|failed|escalated|ship-committed-only|self-review-only|debug-handoff|ship-summary-only|adversarial-aborted|verify-summary-only|reverted|adr-documented|map-truncated|present-summary-only)[[:space:]]*$|^status:[[:space:]]*(done|completed|failed|aborted|routed)[[:space:]]*$" "$s"; then
      printf "%s\n" "$f"
    fi
  done' sh {} + 2>/dev/null
```

**Auto-fix:**

```bash
pr="$(source "${PLUGIN_PATH:-$CLAUDE_PLUGIN_ROOT}/lib/repo-root.sh" && _geniro_repo_root)"; [ "$pr" = "$(pwd -P)" ] && pr=""
find .geniro/planning ${pr:+"$pr/.geniro/planning"} -maxdepth 2 \( -name '.kr-out.md' -o -name '.ce-out.md' -o -name '.tr-out.md' -o -name '.adversarial-out.md' -o -name '.spec-challenge-out.md' -o -name '.research-*.md' -o -name 'playwright-verify.png' \) -exec sh -c '
  for f do
    s="${f%/*}/state.md"
    if [ ! -f "$s" ] || grep -Eq "^phase:[[:space:]]*(done|aborted|routed|failed|escalated|ship-committed-only|self-review-only|debug-handoff|ship-summary-only|adversarial-aborted|verify-summary-only|reverted|adr-documented|map-truncated|present-summary-only)[[:space:]]*$|^status:[[:space:]]*(done|completed|failed|aborted|routed)[[:space:]]*$" "$s"; then
      rm -f "$f"
    fi
  done' sh {} + 2>/dev/null
```

**Severity:** LOW — leftover transient files are inert; both `/geniro:plan` (on `done`/`aborted`) and `/geniro:implement` (on every terminal exit) now clean their own scratch via the shared `clean_task_transients` helper, so a completed plan-only or milestone-sliced run no longer leaves `.research-*.md` behind (that was a systematic leak — `/geniro:implement` cleaned only the task-dir it ran in, never the parent planning dir of a milestone slice). With that closed, an interrupted or killed run is the remaining way a transient outlives its cleanup, and this entry is the recurring sweep that catches those — periodic re-detection after an interrupted run is expected behavior, not a sign a prior fix failed.

---

### Universal `model: inherit` cost trade-off

All plugin subagents (`reviewer-agent` / `knowledge-retrieval-agent` / `codebase-explorer-agent` / `test-runner-agent` / `adversarial-tester-agent`) now declare `model: inherit` in frontmatter, and spawn sites OMIT the `model=` argument. *[Updated: every agent still declares `model: inherit`, and the spawn site names a cost class per `skills/_shared/model-tiering.md` §Cost classes — `session` omits `model=`, while the test runner and the memory sweep run as light classes on a model no more expensive than your session's. `adversarial-tester-agent` no longer exists — it was deleted, and its edge-case test-authoring capability now runs inline inside `/geniro:implement` Phase 3 and `/geniro:debug` Adversarial Mode, with no separate subagent spawn.]* If your orchestrator session is on Opus, every reviewer-agent per `/review` and every Phase-3 spawn per `/implement` also runs on Opus — significantly higher cost than the prior hardcoded Sonnet floor. To restore the cheaper baseline, switch orchestrator tier via `/model sonnet` before running `/review` or `/implement`.

One spawn site deliberately retains a hardcoded tier per `skills/_shared/model-tiering.md`: the `/geniro:setup` Phase 4 verification subagent (Sonnet under a tightly constrained NO-Write/Edit tool budget — safety contract, not preference). *[Updated: two corrections. First, no spawn site hardcodes a model any more: the setup Phase 4 verifier is now `light (smallest)`, and every other spawn names its cost class per `skills/_shared/model-tiering.md` §Cost classes (do not re-enumerate the site list here; it drifts). Second, the "tool budget" framing above does not hold: the Agent tool carries no per-spawn tool allowlist (`ARCHITECTURE.md` §Subagent model selection), so the setup Phase-4 spawn's read-only floor is enforced only by its spawn-prompt instructions, not by a tool grant — a tier defended by a claimed tool budget is defended by nothing.]*

**Action required:** Informational. If cost-sensitive, set orchestrator tier explicitly per session via `/model sonnet`. User-authored custom reviewers (`.geniro/instructions/review-extra/*.md`) may declare an explicit `model:` field to opt OUT of inherit on a per-reviewer basis.

**Auto-detect:** N/A — informational; the change is unconditional after update.

**Auto-fix:** Manual-only — user picks their orchestrator tier per session; the plugin no longer overrides.

**Severity:** HIGH — silent cost increase on the first `/review` or `/implement` run post-update is user-surprising; this warning surfaces the change before invocation.

---

### `reviewer-agent` maxTurns bumped 80 → 100

`agents/reviewer-agent.md` frontmatter bumped to `maxTurns: 100` for worst-case PR review headroom (15+ changed files with cross-module dependency chains). Plugin-managed installs auto-update; vendored copies under `.claude/agents/geniro-*-reviewer-agent.md` retain the old value and may truncate mid-review.

**Action required:** Bump vendored copies to match.

**Auto-detect:** `grep -l 'maxTurns: 80' .claude/agents/geniro-*reviewer-agent.md 2>/dev/null`

**Auto-fix:**

```bash
for f in .claude/agents/geniro-*reviewer-agent.md; do
  [ -f "$f" ] && sed -i.bak 's/^maxTurns: 80$/maxTurns: 100/' "$f" && rm -f "$f.bak"
done
```

**Severity:** LOW — only affects vendored installs; the plugin-managed path auto-refreshes.

---

### New `codebase-research-agent` replaces built-in `Explore` for cross-skill codebase research

`agents/codebase-research-agent.md` is a new plugin-defined specialist (6th agent in the agents/ directory). It replaces the built-in Claude Code `Explore` subagent for every plugin skill's codebase research (`/plan` Phase 1, `/debug` Phase 1, `/implement` Phase 2 ad-hoc, `/review` Phase 1 peer-PR scout, `/refactor` Phase 1 wide locator queries, `/onboard` Phase 1 narrow locators, `/investigate` Phase 2 Codebase Analyst). Two reasons: built-in `Explore` is pinned to Haiku 4.5 (breaking the orchestrator-tier-inherits rule for evidence-gathering subagents), and it is exposed to upstream bug [anthropics/claude-code#38928](https://github.com/anthropics/claude-code/issues/38928) on MCP-heavy host sessions. The new agent declares `model: inherit` and is unaffected by the bug as a plugin-defined custom agent. Canonical invocation contract: `skills/_shared/context-isolation-checklist.md` § Codebase research. Plugin-managed installs pick up the new agent automatically; vendored installs need to copy the new file.

**Action required:** Re-vendor the agent file for vendored installs.

**Auto-detect:** `[ ! -f .claude/agents/geniro-codebase-research-agent.md ] && ls .claude/agents/geniro-*.md >/dev/null 2>&1 && echo "vendored install missing codebase-research-agent"`

**Auto-fix:**

```bash
# Re-run the vendor copy step if the install is vendored
if ls .claude/agents/geniro-*.md >/dev/null 2>&1; then
  cp "${CLAUDE_PLUGIN_ROOT}/agents/codebase-research-agent.md" .claude/agents/geniro-codebase-research-agent.md
fi
```

**Severity:** LOW — additive feature. Skills that try to spawn `codebase-research-agent` on a vendored install missing the new file fall through to step 3 of the runtime-degradation ladder (`general-purpose` with body inlined) and still work, just with one wasted "not found" round-trip on first spawn.

---

### `/review` handoff per-finding body gains verification fields (schema m6-v1 → m6-v2)

> **Always-fire count since changed — the schema bump above is current; the dimension count below is not.** The always-fire set has been reshaped more than once since and now scales with the run's size; `skills/_shared/review-grid-scaling.md` holds the current set. `regressions` did join the always-fire set as this entry records; the "8th always-fire dim" framing and the "bump to 8" guidance in Severity below no longer match it.

`/geniro:review` Phase 4.2 was rewritten to spawn one fresh `reviewer-agent` per HIGH-severity finding (no tier-scaling — ALL HIGHs verified). Each verifier emits `Validation: confirmed | refuted | clarified`, `Recommended-action`, `Verification-confidence` (1-5 coarse scale), and `Verification-evidence` (literal file:line quote). (A fourth `Validation:` value, `unverified`, was added later — orchestrator-assigned when the verifier failed to spawn, never agent-emitted; see the dedicated entry above.) These 4 fields persist into the T2 handoff per-finding body schema. The `geniro_schema_version` field in `.geniro/state/handoff/from-review-<branch>.md` bumps from `m6-v1` to `m6-v2`; downstream consumers (Phase 6 §7.0 fail-closed guard, /implement Phase 1 Step 12) accept both. Legacy `m6-v1` handoffs read by an `m6-v2` consumer treat the 4 missing fields on HIGH findings as `Validation: confirmed + warn` (mirrors the `step0_status: pending` back-compat pattern).

A new `regressions` reviewer dimension is added as the 8th always-fire dim (between `conventions` and the conditional dims). Catches unintended deletes + behavior changes outside stated intent. Spec.md / PR body / commit messages serve as intent source; when absent, behavior-mutating hunks emit INTENT-CHECK findings for the user to confirm at the §3 Step 0 gate.

**Action required:** None — backward compatible. Existing `m6-v1` handoffs continue to work. New `/review` runs produce `m6-v2` handoffs with the verification fields populated.

**Auto-detect:** N/A — schema version bump is producer-driven; legacy reads degrade gracefully.

**Auto-fix:** N/A.

**Severity:** LOW — additive schema change with graceful absence handling. Reviewers (custom or built-in) that hardcoded the 7-always-fire count in their authoring conventions should bump to 8.

---

### spec.md frontmatter gains optional `workflow_refs[]` (schema m5-v1 → m5-v2)

`/geniro:plan` now persists Linear / Jira / GitHub-Issues / Asana tracker references into spec.md frontmatter. The new field is OPTIONAL — old spec.md files without it remain valid. `/geniro:implement` Step 0 treats absence as "no tracker linkage" and proceeds without workflow on-task-start hooks. `/geniro:debug` and `/geniro:refactor` Phase 1 entry read the cached `status` field as priming context (read-only — never mutates tracker state). The `geniro_schema_version` field bumps from `m5-v1` to `m5-v2`; downstream readers accept both.

Per-entry shape: `{kind, issue_id, url, fetched_at, title?, suggested_branch?, status?, parent_ref?}`. Phase 7 validator gains check #12 `workflow_refs_consistency` — warns when `.geniro/workflow/<kind>.md` is missing; fails on structural field-presence violations; skipped on `m5-v1` specs.

**Action required:** None — backward compatible. New `/plan` runs against tracker URLs gain the field organically.

**Auto-detect:** N/A.

**Auto-fix:** N/A.

**Severity:** LOW — additive schema change with graceful absence handling.

---

### `/plan` per-section AUQ with `preview` field + Phase 2 Visual Companion restored

> **Superseded — historical record only.** The per-section Phase 5 gate described below was replaced by three dependency-ordered cluster gates (Goal & scope / Approach & steps / Safety & done), one lean question each, and `preview` is now omitted at every `/geniro:plan` AUQ — the consequences of each option are rendered to a chat message before the question instead of into an option side-box. Phase 2's UI-conditional Visual Companion still ships as described. Check a custom `.geniro/instructions/plan.md` against the cluster gates, not against the per-section pattern below.

`/geniro:plan` Phase 5 now opens one AUQ per section with rendered `preview` content (no more "pre-fill all 10 sections" batch). Phase 3 + Phase 4 options also carry `preview` (consequence-of-picking / ASCII data-flow + code identifier + tradeoff). Phase 2 Visual Companion is restored for UI-shaped topics — fires only on UI trigger (Phase 1 surfaced UI files OR topic carries a UI noun) and calls `skills/_shared/ui-preview-gate.md` to produce a textual UI preview before any code is written.

Any user `.geniro/instructions/plan.md` rule referencing the dropped pre-fill batch step or describing Phase 2 as "DROPPED" becomes stale and may mislead the model.

**Action required:** Re-read your `.geniro/instructions/plan.md` (if present) for references to the dropped batch step or to "Phase 2 dropped"; rewrite to match the new section-by-section incremental authoring pattern and the conditional Visual Companion.

**Auto-detect:** `grep -El 'pre-fill (all|the) (sections|10 sections)|Phase 2 (is )?(DROPPED|dropped|not used)' .geniro/instructions/plan.md 2>/dev/null`

**Auto-fix:** Manual-only — judgment-driven rule rewrite. `/geniro:instructions validate` surfaces drift on next run.

**Severity:** MEDIUM — stale custom rules degrade `/plan` UX; visible only on next `/plan` invocation.

---

### `/review` MANDATORY spawn list + post-spawn verification gate

> **Dimension names since changed — the gate mechanism below is current.** `guidelines` was folded into `conventions` by *"`/geniro:review` merges the `guidelines` and `rules-compliance` dimensions into `conventions`"* (above), and the always-fire set has been reshaped since; `skills/_shared/review-grid-scaling.md` holds the current set.

`/geniro:review` Phase 2 step 2.2 now writes `spawn_dims_declared: [...]` + `spawn_dims_count: N` to state.md frontmatter at spawn-batch entry; Phase 4 §4.0 verifies actual spawns match the declaration (catches the silent-skip bug where reviewers reasoned themselves into dropping dimensions). The spawn list is MANDATORY: 7 always (bugs / security / architecture / tests / optimizations / guidelines / conventions) + up to 3 conditional (design / pr-metadata / spec-compliance) + N custom from `.geniro/instructions/review-extra/`. Custom-reviewer discovery moved from Phase 2 entry into Phase 1.5 mechanical pre-pass so Phase 2 has zero cognitive load for it.

T2 handoff (`from-review-<branch>.md`) gains structured `open_questions[]` frontmatter (`{id, source, question, related_findings, status: unresolved | resolved | wontfix, resolution}`). A 3-gate safety chain prevents posting or implementing with unresolved questions: Phase 6 Pre-gate (producer-side, fires FIRST in Phase 6) + Pre-Post-PR guard (defensive, before `gh api` POST) + Consumer-side `/implement` Phase 1 Step 12 (refuses to leave Phase 1 with unresolved entries). `/geniro:debug` Phase 3 gains the same Pre-gate pattern at the same producer position.

Old T2 handoff files lack `spawn_dims_declared[]` / `spawn_dims_count` / `open_questions[]` fields; downstream readers (orchestrator inspection, `/update` walk) treat missing fields as "no declaration" or "no open questions" and proceed safely.

**Action required:** None — backward compatible. New `/review` and `/debug` runs gain the fields organically. If you have manual workflows that parse T2 handoff files, update them to read the new fields when present.

**Auto-detect:** N/A — new fields populate on next `/review` or `/debug` run.

**Auto-fix:** N/A.

**Severity:** LOW — additive fields with graceful absence handling.

---

### `/implement` Phase 2 todo-list decomposition

`/geniro:implement` Phase 2 now uses the host's todo list to decompose the edit batch into 3-15 sequential todos with a one-in-progress invariant. No user-content format change — todos live in the host's task store, not state.md. Resuming a pre-v3 in-progress Phase 2 state.md re-decomposes on next Phase 2 entry.

**Action required:** None — internal mechanic change.

**Auto-detect:** N/A.

**Auto-fix:** N/A.

**Severity:** LOW — visible only as a progress-indicator improvement.

---

## v2.4.0

Cleanup of orphan files and directories that survived prior migrations. These paths are not read by any current skill — purely inert. Also removes the deprecated `user-preferences.md` instruction file.

### Orphan root-level state files

`.geniro/debug/` (root-level, distinct from `.geniro/state/debug/`), `.geniro/review-findings-state.md` (root-level, distinct from `.geniro/state/review-findings-state.md`), and `.geniro/.geniro-state.json` (legacy JSON marker replaced by `.geniro/state/setup/state.md`) are orphan paths from pre-v1.84 layouts. No current skill reads or writes them.

**Action required:** Delete orphan files.

**Auto-detect:** `ls -d .geniro/debug/ 2>/dev/null; ls .geniro/review-findings-state.md 2>/dev/null; ls .geniro/.geniro-state.json 2>/dev/null`

**Auto-fix:**

```bash
rm -rf .geniro/debug/ 2>/dev/null
rm -f .geniro/review-findings-state.md 2>/dev/null
rm -f .geniro/.geniro-state.json 2>/dev/null
```

**Severity:** LOW — orphan files inert; cleanup purely cosmetic.

---

### Orphan knowledge subdirectories

`.geniro/knowledge/gotchas/`, `.geniro/knowledge/patterns/`, `.geniro/knowledge/sessions/` are non-canonical subdirectories. The canonical L2 path is `.geniro/knowledge/learnings.jsonl` only. No skill reads from these subdirectories.

**Action required:** Delete orphan subdirectories.

**Auto-detect:** `ls -d .geniro/knowledge/{gotchas,patterns,sessions}/ 2>/dev/null`

**Auto-fix:**

```bash
rm -rf .geniro/knowledge/{gotchas,patterns,sessions}/ 2>/dev/null
```

**Severity:** LOW — orphan directories inert; cleanup purely cosmetic.

---

### Orphan state files at `.geniro/state/` root

State files placed directly at `.geniro/state/` root (not in a skill subdirectory) are non-canonical. Canonical T1.5 paths follow `.geniro/state/<skill>/<slug>/state.md`. Files like `integration-flakes-grind.md` and `pre-compact-snapshot.json` at state root are task artifacts from prior sessions that were never cleaned up.

**Action required:** Delete orphan files at state root.

**Auto-detect:** `find .geniro/state/ -maxdepth 1 -type f 2>/dev/null`

**Auto-fix:**

```bash
find .geniro/state/ -maxdepth 1 -type f -exec rm -f {} + 2>/dev/null
```

**Severity:** LOW — orphan files inert; cleanup purely cosmetic.

---

### Removed `user-preferences.md` instruction file

`user-preferences.md` was removed from the plugin in v2.2.0. The file is no longer loaded by any skill — its former role is superseded by the current `load-custom-instructions` pipeline tier (canonical set: `skills/_shared/load-custom-instructions.md` §Procedure). Existing `.geniro/instructions/user-preferences.md` files are inert.

**Action required:** Delete orphan file.

**Auto-detect:** `ls .geniro/instructions/user-preferences.md 2>/dev/null`

**Auto-fix:**

```bash
rm -f .geniro/instructions/user-preferences.md 2>/dev/null
```

**Severity:** LOW — file inert; no loader reads it.

---

## v1.84.0 (released 2026-05-20)

The consolidation reduced 18 skills to 11 and introduced the 3-tier state framework, 4-layer memory model, compaction-survival hook, per-skill canonical phase enums, and the `risk_class:` + `review-extra/` schemas in /actions + /instructions. The user-visible breaks below need attention from anyone whose `.geniro/` predates v1.84.

### Actions require `risk_class:` frontmatter

Actions are now gated by `risk_class: low | medium | high`. Older actions lack the field and fail `/geniro:actions validate`.

**Action required:** Run `/geniro:actions validate`. For each action surfaced, run `/geniro:actions edit <slug>` and add `risk_class:` (low = automation only; medium = external API call; high = mutating shared infrastructure).

**Auto-detect:** `find .geniro/actions -maxdepth 1 -name '*.md' -exec grep -L '^risk_class:' {} +`

**Auto-fix:**

```bash
find .geniro/actions -maxdepth 1 -name '*.md' -exec grep -L '^risk_class:' {} + | while IFS= read -r f; do
  awk 'NR==1 && $0=="---" {print; print "risk_class: low"; next} {print}' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
done
```

Adds `risk_class: low` right after the opening `---` of each affected action's frontmatter (awk, not `sed -i` — the insert-with-newline sed forms are GNU-only and fail on macOS BSD sed). A file without frontmatter is rewritten unchanged and still needs a manual `/geniro:actions edit <slug>`. Users should review and adjust to `medium` or `high` where appropriate after the fix.

**Severity:** HIGH — `/geniro:actions list` and `/geniro:actions run <slug>` validate frontmatter on every invocation; missing field surfaces as a CRITICAL lint and refuses the run.

---

### Custom-reviewer files moved to `review-extra/<slug>.md`

`.geniro/instructions/review-extra/` is now reserved for user-authored review dimensions. Older custom reviewers stored at arbitrary paths (e.g., `.geniro/instructions/my-reviewer.md`) are no longer auto-discovered by `/review`, `/implement` Phase 3, or `/refactor` Phase 3.

**Action required:** For each non-canonical instruction file acting as a custom reviewer, recreate via `/geniro:instructions create review-extra/<slug>` (interview copies the body + adds `slug` / `description` / `model` / `paths` / `severity-default` frontmatter), then `/geniro:instructions delete <old-scope>`.

**Auto-detect:** `ls .geniro/instructions/*.md 2>/dev/null | grep -vE '/(global|code-style|memory|implement|plan|review|resolve|debug|refactor|onboard|investigate|reflect)\.md$'`

**Auto-fix:** manual-only — custom reviewer migration requires user judgment to set frontmatter fields (`description`, `model`, `paths`, `severity-default`). Run `/geniro:instructions create review-extra/<slug>` per file.

**Severity:** MEDIUM — `load-custom-reviewers.md` reads only `review-extra/*.md`; old files persist untouched but fire no reviewer-agent spawns.

---

### Orphan instruction files for 8 deleted skills

Skills dropped in the consolidation: `/brainstorm`, `/decompose`, `/follow-up`, `/deep-simplify`, `/features`, `/learnings`, `/cleanup`, `/vendor`. Their `.geniro/instructions/<scope>.md` files are no longer loaded by any skill.

**Action required:** Per-file decide: (a) migrate the rules content to the replacement skill's instruction file (mapping in README.md "Skills deleted" section: `/follow-up` → `/implement`; `/learnings` → auto-step in `/implement` Phase 3; `/deep-simplify` → `/review` standard dimensions; `/decompose` → `/plan` milestone-mode), then (b) delete: `/geniro:instructions delete <scope>`.

**Auto-detect:** `ls .geniro/instructions/{brainstorm,decompose,follow-up,deep-simplify,features,learnings,cleanup,vendor}.md 2>/dev/null`

**Auto-fix:**

```bash
# Move rules content from deleted-skill instruction files to their replacement skill files
for pair in "follow-up:implement" "deep-simplify:review" "decompose:plan" "brainstorm:plan"; do
  old="${pair%%:*}"; new="${pair##*:}"
  src=".geniro/instructions/$old.md"; dst=".geniro/instructions/$new.md"
  if [ -f "$src" ]; then
    if [ -f "$dst" ]; then
      echo "" >> "$dst"
      echo "# Migrated from $old.md" >> "$dst"
      cat "$src" >> "$dst"
    else
      mv "$src" "$dst"
    fi
    rm -f "$src"
  fi
done
# Delete orphan files for skills with no direct replacement
rm -f .geniro/instructions/{features,learnings,cleanup,vendor}.md 2>/dev/null
```

Review the merged content after migration — some rules may need rewording for the new skill context.

**Severity:** MEDIUM — files inert (no loader reads them); rules they encoded are silently dropped until migrated to the replacement skill.

---

### L3 registry files renamed with `_` prefix

`.geniro/planning/` L3 registry files are now standardized under `_`-prefix to visually distinguish persistent-global from task-local: `_FEATURES.md`, `_CODEBASE_MAP.md`, `_project.md`, `_architecture.md`. `load-semantic.sh` reads only `_`-prefixed paths. `_CODEBASE_MAP.md` retains a one-shot backward-compat read of legacy `CODEBASE_MAP.md` per `_shared/primary-worktree.md`; the other names do NOT.

**Action required:** Rename files to add `_` prefix.

**Auto-detect:** `ls .geniro/planning/{FEATURES,CODEBASE_MAP,project,architecture}.md 2>/dev/null`

**Auto-fix:**

```bash
cd .geniro/planning && \
  [ -f FEATURES.md ]     && mv FEATURES.md     _FEATURES.md     ; \
  [ -f CODEBASE_MAP.md ] && mv CODEBASE_MAP.md _CODEBASE_MAP.md ; \
  [ -f project.md ]      && mv project.md      _project.md      ; \
  [ -f architecture.md ] && mv architecture.md _architecture.md
```

**Severity:** MEDIUM — `/plan`, `/implement`, `/onboard` report "no L3 registry found" until renamed; content is preserved, only the path needs adjusting.

---

### CLAUDE.md may reference deleted skills

`/setup`-generated CLAUDE.md from older installs lists 18 skills including the 8 deleted ones. Users following the table hit "command not found".

**Action required:** Run `/geniro:setup` re-run mode. Phase Generate runs orchestrator-inline section merge — preserves user-edited prose while updating detected project facts — and CLAUDE.md carries no plugin markers of any kind (it is user-owned content, not plugin-managed). The Geniro skill table itself is excluded content and is never written to CLAUDE.md (`skills/setup/verification-checks.md` §Excluded content), so the remedy is a general regeneration, not a table swap. Phase Validate verifies zero refs to dropped skills.

**Auto-detect:** `grep -q '^\*\*Skills deleted' CLAUDE.md 2>/dev/null || grep -El '/geniro:(brainstorm|decompose|follow-up|deep-simplify|features|learnings|cleanup|vendor)\b' CLAUDE.md 2>/dev/null`

(Heading-gated + canonical-form-anchored. The first grep short-circuits when CLAUDE.md already carries the "Skills deleted" receipts heading — receipt mentions there are intentional. The second grep is anchored to the canonical `/geniro:<command>` form `/setup` writes; bare-text mentions like `learnings.jsonl` filenames don't match. If your CLAUDE.md uses non-canonical shorthand like bare `/brainstorm`, run `/geniro:setup` re-run regardless.)

**Auto-fix:** manual-only — requires `/geniro:setup` re-run which is an interactive skill invocation. Run `/geniro:setup` after `/update` completes.

**Severity:** MEDIUM — users invoking listed commands hit "not found"; other skills work normally.

---

### Legacy state-file paths superseded by T1/T2/T3

`.geniro/state/` was reorganized per the tier framework: T1.5 durable session-bound (`<skill>/<slug>/state.md`), T2 inter-skill handoff (`handoff/from-<producer>-<branch>.md`), T3 persistent CRUD. Legacy paths like `.geniro/state/follow-up/`, `.geniro/state/decompose/`, `.geniro/state/learnings/`, `.geniro/state/review-findings-state.md` are orphan (skills that wrote them are deleted).

**Action required:** Optional cosmetic cleanup (orphan files inert).

**Auto-detect:** `ls -d .geniro/state/{follow-up,brainstorm,decompose,learnings,deep-simplify,cleanup,vendor,features}/ 2>/dev/null; ls .geniro/state/review-findings-state.md 2>/dev/null`

**Auto-fix:**

```bash
rm -rf .geniro/state/{follow-up,brainstorm,decompose,learnings,deep-simplify,cleanup,vendor,features}/ 2>/dev/null
rm -f .geniro/state/review-findings-state.md .geniro/state/review-findings-adversarial.md 2>/dev/null
```

(Per-subdir `rm -rf .geniro/state/<x>/` and per-file `rm -f` only — never a bulk `rm -rf .geniro/state/`.)

**Severity:** LOW — orphan files inert; new skills read the current paths only. Cleanup purely cosmetic. See also v2.4.0 entries for additional orphan paths (root-level `.geniro/debug/`, `.geniro/review-findings-state.md`, `.geniro/.geniro-state.json`, non-canonical knowledge subdirs, state-root loose files).

---

### New safety hooks may block unfamiliar operations

> **Superseded — historical record only.** Of the hooks this entry introduces, only `session-start-restore.sh` (read-only, never blocks) still ships. `enforce-state-helper.sh` and `block-geniro-deletion.sh` were removed — see "Five guard hooks are removed; only the `.geniro/` force-add check remains" above — and no hook checks direct writes to `.geniro/` state paths. The `.geniro/` force-add check survives as `hooks/block-geniro-force-add.sh`, which still blocks `git add -f` on `.geniro/` paths.

New safety hooks added: `enforce-state-helper.sh` (warns on direct `Edit`/`Write` to `.geniro/` state paths — suggests `atomic_state_write`), `block-geniro-deletion.sh` extended (now blocks `git add -f` on `.geniro/` paths because IDE "Discard All Changes" becomes one-click data-loss), `session-start-restore.sh` (compaction-restore — read-only, never blocks).

**Action required:** If a workflow legitimately needs to bypass a guard, add the pattern ID to `.geniro/safety.json` `allow_patterns` (full ID list in HOOKS.md "Per-project allowlist"). The hook output prints the exact ID to add.

**Auto-detect:** N/A — only reveals itself when a blocked operation occurs (fail-loud).

**Auto-fix:** N/A — no migration needed. Hooks activate automatically.

**Severity:** LOW — fail-loud with the bypass ID; no silent corruption possible.

---

### `learnings.jsonl` gained optional `trust:` field

`trust: verified | retrieved | inferred` was added to L2 entries. Entries without the field are treated as implicit `verified` for backward-compat.

**Action required:** None. Future writes carry `trust:`; old reads still work.

**Auto-detect:** N/A — informational.

**Auto-fix:** N/A — no migration needed. Backward compatible.

**Severity:** LOW — no migration needed.

---

### 3 deleted agent files (informational)

Older vendored installs may have `.claude/agents/geniro-{backend,frontend,skeptic}-agent.md` copied at install time. The `backend`, `frontend`, and `skeptic` agents were removed in a prior consolidation. *[Updated: this entry originally also listed `knowledge-retrieval` among the removed agents — that was wrong; `knowledge-retrieval-agent.md` is a live current agent (`agents/knowledge-retrieval-agent.md`), and the auto-detect/auto-fix below no longer touch it.]* The plugin update overwrites the agent directory, but vendored copies under `.claude/agents/` are user-owned and untouched.

**Action required:** Optional cleanup for vendored installs only.

**Auto-detect:** `ls .claude/agents/geniro-{backend,frontend,skeptic}-agent.md 2>/dev/null`

**Auto-fix:**

```bash
rm -f .claude/agents/geniro-{backend,frontend,skeptic}-agent.md 2>/dev/null
```

**Severity:** LOW — orphan files cause a warning when Claude Code lists agents but do not break spawns (the plugin's current agents register independently).

---

## Notes on `/setup` re-run cleanup scope

`/geniro:setup` re-run runs a **migration sweep** (Phase 3.0) that reads this MIGRATION.md and silently applies safe mechanical auto-fix commands (state-path renames, frontmatter additions, and similar) for entries where the auto-detect indicates the install is affected. Destructive cleanups (rm/delete-class, e.g. orphan-file deletion) are never silently applied — they are surfaced to `## Open Questions` for the user to run via `/geniro:update`'s per-entry walk.

User-authored `.geniro/instructions/review-extra/*`, `.geniro/actions/*`, `.geniro/knowledge/learnings.jsonl`, `.geniro/planning/_*.md` artifacts are **never** touched by the migration sweep — only entries with explicit `Auto-fix:` commands from this file are applied.

`/geniro:update` Phase 4 walks the same full entry set interactively — relevance decided by each entry's read-only auto-detect, not by version range — with per-entry AUQ ("Fix it for me" / "Show me how" / "Skip" / "Cancel").
