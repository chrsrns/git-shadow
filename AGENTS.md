# AGENTS.md

This repository uses **git shadow**.

If you are an AI coding agent, assistant, or automated contributor, you must follow the workflow described below.

---

## Core principle

```text
code for thinking  ≠  code for collaboration
```

This repository separates development into two layers:

```text
feature/x@local   → thinking workspace
feature/x         → published branch
```

The `@local` branch is for exploration, reasoning, debug code, pseudo-code, and local-only comments.
The public branch is for clean, reviewable, shareable code.

## Commit types on `@local`

### Public work

Use `git shadow commit -m "<public message>"` whenever a staged public file contains local-only markers (`///` or `// @local`).
This command:

- extracts the marked blocks into `.git-shadow/annotations/<relpath>`,
- writes a clean public commit with the markers removed,
- writes a `[MEMORY]` sidecar commit that stores the extracted annotations.

`///` and `// @local` are **never** stripped automatically during `feature publish`; they must be extracted first by `git shadow commit`.

### Public work without local markers

If the staged files contain no local markers, a plain `git commit` is allowed.

### Local-only reasoning

Use `git commit -m "[MEMORY] <subject>"` for notes, scratch files, plans, debug logs, and anything that should stay on `@local` only.

`[MEMORY]` commits must not modify files already tracked by the public branch. Put reasoning in separate local-only files (for example, `notes/`, `memory/`, `.ai/`). `git shadow` filters `[MEMORY]` commits during `feature publish`; public commits must not depend on them.

## Local annotations workflow

- Write local-only reasoning directly in source files with `///` or `// @local` markers.
- `.git-shadow/annotations/<relpath>` stores extracted markers and is gitignored; it is a local-only sidecar.
- Run `git shadow commit -m "<public message>"` on a `@local` branch to split staged changes into a clean public commit and a `[MEMORY]` sidecar.
- Use `git shadow show --with-annotations <file>` to view the committed source with markers overlaid.
- Use `git shadow annotations reapply [path]` to write markers back into the working tree for editing.
- Do not rely on publish-time stripping; always use `git shadow commit` to remove markers from public commits before `git shadow feature publish`.

## Local patch workflow

- Use `git shadow local add <path>` to store local-only edits to a public-tracked file as a unified-diff sidecar under `.git-shadow/patches/<relpath>.patch`.
- The sidecar is committed as `[MEMORY]` and the source file in the working tree keeps the local change applied.
- Use `git shadow local apply` to reapply every stored sidecar after sync, re-anchor, or checkout.
- Use `git shadow local rm [--revert] <path>` to remove a sidecar; `--revert` also restores the source file to `HEAD`.
- Use `git shadow local diff [path]` to print one sidecar or all sidecars.
- Use `git shadow local status` to tell patch-overlay dirt (`[patch]`/`[patch-stale]`) from genuine uncommitted changes (`[dirty]`/`[staged]`/`[untracked]`); abort dumps carry the same classes.
- `git shadow status` also reports `local-patches` (paths classed `[patch]`) and `unpatched-dirty` (paths that would abort a clean-tree check: `[patch-stale]`/`[dirty]`/`[staged]`/`[untracked]`) — JSON keys `local_patches`/`unpatched_dirty`.
- If `git shadow local apply` warns that a sidecar is an orphan, the source no longer matches. Refresh the sidecar with `git shadow local add <path>` or remove it.
- `git shadow commit` subtracts the stored patch from staged public-tracked files before marker extraction, so the public commit never contains the local overlay.

## Managed AGENTS.local.md block

`git shadow agents sync` creates or refreshes the managed git-shadow section in `AGENTS.local.md` at the repository root — run it from any branch, including public ones, and from any directory. The section is delimited by the whole-line markers `<!-- git-shadow:agents begin -->` and `<!-- git-shadow:agents end -->`; keep marker mentions mid-line like this, because a whole-line copy counts as a real marker and there is no escape syntax. Edit outside the markers only — the block is tool-owned and inside-block edits are discarded on regeneration.

- `git shadow doctor` warns when the file is missing, lacks the block, or the block is stale or malformed; `git shadow agents sync` and `git shadow doctor --fix` repair everything except malformed markers (fix those by hand). A `missing` or `absent` warning is deliberate — the remedy is installing the block.
- The rendered flavor comes from `AGENTS_TEMPLATE` (`full` or `ultra`, default `full`). Config resolution stays cwd-scoped, so a project-tier flavor is only visible to commands run from the directory holding `.git-shadow.env`.
- `agents sync` writes the working tree only and stages nothing — a staged file ends `MM` afterwards. It refuses during paused sync/finish and native merge/rebase/cherry-pick/revert states, and it writes only the invoking worktree's file.
- The file is not exempt from dirt checks. Untracked → `git commit -m "[MEMORY] ..."` it on a `@local` branch or add it to `.gitignore`; public-tracked → a public commit (never `[MEMORY]`). On a public branch the remedies are `.gitignore` or a public commit. `git shadow commit` on a staged `AGENTS.local.md` publishes it like any other public file. If it is overlaid by a `.git-shadow/patches/` sidecar, syncing turns the sidecar `patch-stale` — refresh with `git shadow local add AGENTS.local.md`.

## Agent behavior rules

1. Default to the shadow branch

Always prefer working in the `@local` branch when available. Example: `feature/login@local`.
Do not treat the public branch as the primary workspace for iterative reasoning.

2. Use `@local` as a cognitive workspace

In the shadow branch, you are encouraged to write and preserve:

- reasoning comments,
- implementation plans,
- pseudo-code,
- temporary debug code,
- intermediate refactors,
- local-only TODO notes,
- hypotheses and exploration artifacts.

These artifacts are useful in `@local` and should not be removed prematurely.
Put them into separate `[MEMORY] <subject>` commits so they are filtered from the public branch.

3. Do not prematurely optimize for cleanliness in `@local`

When working in the shadow branch:

- prefer explicit reasoning over premature cleanup,
- keep useful comments if they help thinking,
- keep exploratory code while a task is still in progress,
- do not erase cognitive context too early.

In `@local`, clarity of thought is more important than polish.

4. Publish only clean code

Before publishing to the public branch, choose what to keep as local-only artifacts such as:

- reasoning notes,
- debug logs,
- temporary probes,
- unfinished pseudo-code,
- local-only planning notes,
- architecture and design markdowns.

Anything that helps later reasoning but is not ready to share must be committed in a separate `[MEMORY] <subject>` commit.
`[MEMORY]` commits must not modify files already tracked by the public branch.

Published code must be:

- readable,
- minimal,
- production-ready,
- suitable for code review.

## Preferred workflow

```bash
# 0. On a fresh clone or fork, onboard in one shot (from a checkout of the public base)
git shadow init

# 1. Keep the local base up to date
git shadow base sync

# 2. Start a feature
git shadow feature start <branch-name>

#    Or start it in a dedicated worktree on <branch-name>@local:
git shadow feature start <branch-name> --worktree          # under WORKTREE_ROOT
git shadow feature start <branch-name> --worktree-dir <dir>

# 3. Work on <branch-name>@local (the current checkout, or the worktree)
#    - Use `git shadow commit -m "..."` for public code that contains `///` or `// @local` markers.
#    - Use `git commit` for public code without markers.
#    - Use `git commit -m "[MEMORY] ..."` for local-only reasoning files.

# 4. Check status before publishing
git shadow status

# 5. Publish public commits and create a new checkpoint
git shadow feature publish

# 6. Push the public branch
git shadow push <branch-name>
```

If the remote public branch moves while you are still working on `@local`, run `git shadow feature sync [--recover|--continue|--abort]`.
Use `--recover` when the public branch was rebased but the patches are identical.
Use `--continue` after resolving a conflict.
Use `--abort` to stop an in-progress sync.

If the public branch was force-pushed or rewritten and patch-id recovery cannot match, use `git shadow re-anchor <branch@local>`.

If `git shadow feature finish` aborts "not merged" but the feature was rewritten and merged remotely, the local public ref is stale: run `git shadow re-anchor <name>@local` when the remote branch still exists. When the remote branch was deleted after the merge completed, repoint it with `git branch -f <name> <base>` (`git update-ref refs/heads/<name> <base>` if `<name>` is checked out in a worktree), then re-run `finish`. See `docs/troubleshooting.md` §4 for the content-differing and deleted-remote details.

### Catching up a long-lived feature with an advanced base

`git shadow base sync` only updates `<base>@local`. It does not pull new base commits into an existing feature branch. `git shadow feature sync` only applies changes from the feature's own public branch; it does not pull base commits.

If `<base>` has advanced while your feature is still open, catch up manually.

> **Precondition:** If you have active `git shadow local` patch overlays, save each sidecar before the `git checkout` / `git rebase` steps below (`git shadow local diff <path> > <backup>` or copy `.git-shadow/patches/<relpath>.patch`), then remove the overlay with `git shadow local rm --revert <path>`. After `git shadow re-anchor <name>@local`, apply the saved patch, resolve any conflicts, and re-capture with `git shadow local add <path>`.

1. Update the local base:
   ```bash
   git checkout <base>@local
   git shadow base sync
   ```

2. Rebase the public feature branch onto the new public base. This is safe only if the feature has not yet been pushed to a shared remote; if it has already been pushed, use `GIT_SHADOW=1 git merge --no-edit <base>` instead.
   ```bash
   git checkout <name>
   git rebase <base>
   # resolve conflicts, then:
   git rebase --continue
   ```

3. Rebase the local feature branch onto the new local base:
   ```bash
   git checkout <name>@local
   git rebase <base>@local
   # resolve conflicts, then:
   git rebase --continue
   ```

4. Re-anchor the checkpoint:
   ```bash
   git shadow re-anchor <name>@local
   ```

5. Verify, then publish/push as usual:
   ```bash
   git shadow status
   git shadow check public <name>
   git shadow feature publish
   git shadow push <name>
   ```

Never force-push a public branch that already exists on a remote unless your repository's policy allows it and you bypass the pre-push hook with `GIT_SHADOW=1`.

Manually merging `<base>@local` into `<name>@local` pulls base content into the
feature's publish range where it cannot replay: `feature publish` excludes
merge commits and commits already reachable from `<base>@local`, so that base
content stays unpublishable. If you merged the local base in, rebase it back
out with the steps above instead of leaving the merge in place.

After the PR is merged:

```bash
# On <name>@local in the main checkout:
git shadow feature finish

# Or, from a checkout of the base (public or @local):
git shadow feature finish <name>

git shadow push <public-base-branch>
```

If the feature lives in a worktree, `feature finish` removes the worktree before deleting
the feature branches — use `--keep-worktree` to keep both it and `<name>@local`.
A dirty worktree or a `cd` inside it aborts finish before any change.
`--keep-worktree` and `--keep-branches` are stored in the paused finish state, so
`git shadow feature finish --continue` and `git shadow feature finish --mark-applied`
honor the original intent. Re-supplying either flag on `--continue` or `--mark-applied`
widens the stored value to `1`; it never narrows a stored `1` back to `0`.

`WORKTREE_ROOT` is the parent directory for `--worktree` worktrees and is empty by
default. Configure it once per project or user:

```bash
git shadow config set WORKTREE_ROOT <absolute-path> --project-config
```

### Stacked feature pairs

A feature pair can be stacked on a parent feature pair (split MRs, follow-ups on unmerged work):

```bash
# from a checkout of <parent>@local, or from anywhere with --onto:
git shadow feature start <name>
git shadow feature start <name> --onto <parent>
```

- The child's public branch starts at the parent's public head; `<name>@local` starts at `<parent>@local`'s head. The parent is stored in `branch.<name>@local.shadow-parent` — chains are single-parent, max depth 8, and the base pair cannot be a target.
- `git shadow status` and `feature list` show the `parent` field; `git shadow doctor` warns on dangling parents, cycles, depth violations, and orphan config.
- Publish stays parent-first only on content dependence: the check pass replays onto the parent's public head, so it fails when the parent's unpublished work differs on paths the child's replay expects; pure parent additions on untouched paths publish clean.
- `feature finish` on a stacked pair targets the parent pair: the parent's public branch is pulled (use `--no-pull` when it has no upstream), the child's `[MEMORY]`s and net diff land on `<parent>@local`, and the parent's own unpublished backlog stays publishable. Named `feature finish <name>` also runs from the resolved parent pair checkout, including a worktree hosting `<parent>@local`.
- A deleted parent pair leaves the child's `shadow-parent` dangling; the effective base auto-retargets to the base pair, and `status`/`list`/`doctor` surface it. `finish` warns naming each stranded child.
- `git shadow feature reparent <name> --onto <parent>` rewrites the pointer config-only (safe while a sync or finish is paused); `--onto <base>` (either spelling) unstacks. Reparenting to a sibling does not move content — the child's publish check pass fails the tree-diff until the old parent finishes and the child re-anchors.
- `finish --keep-worktree` keeps `<name>@local` with its `shadow-parent` still set — clear it with `git config --unset branch.<name>@local.shadow-parent` or a reparent.
- No automatic restacking: `<child>@local` inherits the parent's later work only through `finish` replay or a manual `git rebase`.

### Direct commits on public branches

For release chores or hotfixes that should not go through a feature pair, commit directly on the public branch and let `base sync` absorb it:

```bash
git checkout main
GIT_SHADOW=1 git commit -m "chore(release): ..."
git shadow push main
git shadow base sync
```

The pre-commit hook requires `GIT_SHADOW=1` on public branches. Do not commit on `<base>@local` first — there is no base publish path; publishing exists only for feature branches.

If you are asked to finalize work, prefer publication through git shadow rather than manually copying noisy changes to the public branch.

## Safety checks

- Run `git shadow check public <branch>` to audit a public branch for unpromoted files or leaked local-only content.
- The pre-commit hook rejects public-tracked files that contain `///` or `// @local` markers and rejects staged paths that have a `.git-shadow/patches/` sidecar, unless `GIT_SHADOW=1` is set.
- `git shadow feature publish` runs a diff-based check pass and also scans the replayed tree for local markers and `.git-shadow/annotations/` or `.git-shadow/patches/` paths.
- Run `git shadow doctor` for a read-only repo diagnostic: version skew, in-progress sync/finish state, per-`@local` checkpoint summary, hook status, the `AGENTS.local.md` managed block (staleness and marker health), doc-comment directives in public trees or the staged index, base/base@local drift without a patch sidecar, unpromoted files, `SPEC.md` integrity (duplicate row IDs and a `union` merge driver), orphan `.git-shadow/annotations/` records, orphan `.git-shadow/patches/` sidecars, and worktree health (`WORKTREE_ROOT` validity, stale or orphaned worktree registrations, base branches held by other worktrees). It exits 1 on any warning.

## Git shadow configuration

Use this command to retrieve the effective git shadow configuration:

```bash
git shadow config show --json
```

## Separation of responsibilities

| Layer            | Purpose                          |
|------------------|----------------------------------|
| `@local`         | think, explore, debug, iterate   |
| public branch    | publish, review, share           |

### Agent decision rule

Use this rule at all times:

If a change helps thinking, it belongs in `@local`.
If a change is ready to be shared, it belongs in the public branch.

## Intent

The goal is not only to keep the repository clean.

The goal is to preserve a valuable truth:

```text
how code is produced ≠ how code is shared
```

git shadow exists to protect both.

Short reminder:

Use `@local` to think.
Use publish to share.
