# Subagent — load project instructions

A subagent starts with **no orchestrator context** — only its spawn prompt. The project rules the orchestrator loaded (code-style, constraints) do not reach it automatically. So an agent that explores or judges code loads the project's instruction files itself, mirroring what the orchestrator loads via `${CLAUDE_PLUGIN_ROOT}/skills/_shared/load-custom-instructions.md`.

## What to load

- **`global.md`** — project-wide rules. Load this whenever your work searches or explores the codebase: it carries constraints that bind your work.

- **`code-style.md`** — cross-cutting code-style rules. Load this additionally when your work judges or writes code (review, test authoring).

A project may ship none of these — an absent file is the normal case, not an error. Skip it silently.

## How to resolve each file

You have Bash, so resolve the path yourself:

1. If `$GENIRO_INSTRUCTIONS_DIR` (or `$CLAUDE_PLUGIN_OPTION_INSTRUCTIONS_DIR`; `$GENIRO_INSTRUCTIONS_DIR` wins when both are set) points to a directory, read `<that-dir>/<file>` (expand a leading `~` to `$HOME`; confirm the dir exists). This is the external-instructions override.
2. Otherwise read `<PRIMARY_ROOT>/.geniro/instructions/<file>` only, where `PRIMARY_ROOT` comes from the Mode A snippet in `${CLAUDE_PLUGIN_ROOT}/skills/_shared/primary-worktree.md` — the same single source the orchestrator's loader reads.

The orchestrator may have pre-inlined `code-style.md`'s whole content as a `CODE-STYLE INSTRUCTIONS:` labeled slot in your prompt. A whole-file slot and the on-disk file are the same source (the file is authoritative, the slot is a context-saving copy), so when the slot is present, skip that file's read.

## Echo what you loaded

Print one line naming each file you loaded — `Loaded global.md` or `No global.md found`. A silent load is indistinguishable from a skipped one, and this step is the head of a long workflow where a skip costs nothing visible at the time. The echo is what makes the skip surface in your own run.

It surfaces nowhere else: the orchestrator receives your report, never your narration. So carry the same fact into your report's summary section as a `Context loaded:` line, per your own output schema and `${CLAUDE_PLUGIN_ROOT}/skills/_shared/skip-visibility.md` §The load report. Report what actually happened — a slot you were handed is `slot`, a file you opened is `read`, a project that ships none is `absent`, a read that failed is `unreadable`. An agent reporting a load it did not make removes the one signal the spawn site has.
