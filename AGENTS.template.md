# AGENTS.md template for projects using git shadow

Copy below section into `AGENTS.md` of project that uses git shadow.

## Git Shadow workflow for AI agents

Use **git shadow** to keep thinking work in `@local` and clean work in public branch.

### Branch model

- `feature/x` — public branch for review.
- `feature/x@local` — local thinking branch; work here.
- `main` / `main@local` — public / local base branches.
- Run `git shadow config show --json` to confirm `LOCAL_SUFFIX` and `PUBLIC_BASE_BRANCH`.

### Commit rules

- Public code with `///` or `// @local` markers: `git shadow commit -m "..."`.
  Extracts markers to `.git-shadow/annotations/<relpath>`, writes clean public commit + `[MEMORY]` sidecar.
- Public code without markers: `git commit`.
- Local notes, scratch files, debug logs: `git commit -m "[MEMORY] <subject>"`.
  `[MEMORY]` commits must not modify files already tracked by the public branch.

### Local annotations workflow

- `///` and `// @local` mark local-only reasoning inside source files; `git shadow commit` extracts them to `.git-shadow/annotations/<relpath>` (gitignored, local-only) so the public commit stays clean.
- Use `git shadow show --with-annotations <file>` to view the committed source with markers overlaid.
- Use `git shadow annotations reapply [path]` to write markers back into the working tree for editing.

### Local patch workflow

- Use `git shadow local add <path>` to store local-only edits to a public-tracked file as a unified-diff sidecar under `.git-shadow/patches/<relpath>.patch`.
- The sidecar is committed as `[MEMORY]` and the source file in the working tree keeps the local change applied.
- Use `git shadow local apply` to reapply every stored sidecar after sync, re-anchor, or checkout.
- Use `git shadow local rm [--revert] <path>` to remove a sidecar; `--revert` also restores the source file to `HEAD`.
- Use `git shadow local diff [path]` to print one sidecar or all sidecars.
- Use `git shadow local status` to tell patch-overlay dirt (`[patch]`/`[patch-stale]`) from genuine uncommitted changes (`[dirty]`/`[staged]`/`[untracked]`); abort dumps carry the same classes.
- `git shadow status` also reports `local-patches` (paths classed `[patch]`) and `unpatched-dirty` (paths that would abort a clean-tree check: `[patch-stale]`/`[dirty]`/`[staged]`/`[untracked]`) — JSON keys `local_patches`/`unpatched_dirty`.
- If `git shadow local apply` warns that a sidecar is an orphan, the source no longer matches. Refresh the sidecar with `git shadow local add <path>` or remove it.
- `git shadow commit` subtracts the stored patch from staged public-tracked files before marker extraction, so the public commit never contains the local overlay.
- An applied overlay never counts as dirt and never blocks `feature start`, `feature sync`, `base sync`, `feature publish`, `feature finish`, `re-anchor`, or `git shadow commit` — each strips and reapplies overlays automatically (`git shadow commit` subtracts it from the commit instead). Do not `git shadow local rm --revert` before these ops; only `[patch-stale]`/`[dirty]`/`[staged]`/`[untracked]` block.

### Typical workflow

```bash
# one-time setup on a fresh clone or fork (from a checkout of the public base)
git shadow init

# keep the local base current
git shadow base sync

# start work
git shadow feature start feature/x

#    Or start it in a dedicated worktree on feature/x@local:
git shadow feature start feature/x --worktree          # under WORKTREE_ROOT
git shadow feature start feature/x --worktree-dir <dir>

# work on feature/x@local
#   - `git shadow commit -m "..."` if files contain `///` or `// @local`
#   - `git commit` if no markers
#   - `git commit -m "[MEMORY] ..."` for local-only reasoning files

# check what is publishable
git shadow status

# publish and push
git shadow feature publish
git shadow push feature/x
```

### When the public branch changes

- Remote feature branch rebased with identical patches: `git shadow feature sync --recover`.
- Conflict during sync: resolve, then `git shadow feature sync --continue`.
- Abort sync: `git shadow feature sync --abort`.
- Public base force-pushed or rewritten, patch-ids do not match: `git shadow re-anchor feature/x@local`.
- `feature finish` aborts "not merged" but the feature was rewritten and merged remotely (stale local public ref): `git shadow re-anchor feature/x@local` when the remote branch still exists; when the remote branch was deleted after the merge completed, `git branch -f feature/x <base>` (`git update-ref refs/heads/feature/x <base>` if `feature/x` is checked out in a worktree), then re-run `finish`. Do not `re-anchor` against a deleted remote branch — it silently re-anchors at the stale head.
- Release/hotfix directly on a public branch: `GIT_SHADOW=1 git commit` on `main`, `git shadow push main`, then `git shadow base sync` absorbs it onto `main@local`.

### Catching up a long-lived feature with an advanced base

`git shadow base sync` only updates `<base>@local`. `git shadow feature sync` only applies the feature's own public-branch changes. If `<base>` has advanced past a long-lived feature, catch up manually.

> If you have active `git shadow local` patch overlays, save each sidecar first (`git shadow local diff <path> > <backup>` or copy `.git-shadow/patches/<relpath>.patch`), then remove it with `git shadow local rm --revert <path>`. After the re-anchor step, apply the saved patch and re-capture with `git shadow local add <path>`.

1. Update the local base: `git checkout <base>@local` && `git shadow base sync`.
2. Rebase the public feature branch onto the new public base: `git checkout <name>` && `git rebase <base>` (resolve, then `git rebase --continue`). This is safe only if the feature has not been pushed; if it has, use `GIT_SHADOW=1 git merge --no-edit <base>` instead.
3. Rebase the local feature branch onto the new local base: `git checkout <name>@local` && `git rebase <base>@local` (resolve, then `git rebase --continue`).
4. Re-anchor: `git shadow re-anchor <name>@local`.
5. Verify with `git shadow status` and `git shadow check public <name>`, then `git shadow feature publish` && `git shadow push <name>`.

Do not commit on `<base>@local` first — there is no base publish path; publishing exists only for feature branches.

### After merge

```bash
# On <name>@local in the main checkout:
git shadow feature finish

# Or, from a checkout of the base (public or @local):
git shadow feature finish <name>

git shadow push <public-base-branch>
```

`git shadow feature sync` is not needed before `git shadow feature finish` — finish pulls the
public base, verifies the merge (including squash merges), applies the base net diff, and
replays `[MEMORY]` commits itself.

If the feature lives in a worktree, `git shadow feature finish` removes the worktree before deleting
the feature branches — use `--keep-worktree` to keep both it and `feature/x@local`.
A dirty worktree or a `cd` inside it aborts `finish` before any change.
So does any untracked file in the worktree other than a toplevel `.git-shadow.env` — commit it, move it, or use `--keep-worktree`.

`--keep-worktree` and `--keep-branches` are stored in the paused finish state, so
`git shadow feature finish --continue` and `git shadow feature finish --mark-applied`
honor the original intent. Re-supplying either flag on `--continue` or `--mark-applied`
widens the stored value to `1`; it never narrows a stored `1` back to `0`.

`WORKTREE_ROOT` is the parent directory for `--worktree` worktrees and is empty by default.
Configure it once per project or user:

```bash
git shadow config set WORKTREE_ROOT <absolute-path> --project-config
```

### Stacked feature pairs

A feature pair can be stacked on a parent feature pair (split MRs, follow-ups on unmerged work):

```bash
# from a checkout of <parent>@local, or from anywhere with --onto:
git shadow feature start feature/x-part2
git shadow feature start feature/x-part2 --onto feature/x
```

- The child's public branch starts at the parent's public head; `<name>@local` starts at `<parent>@local`'s head. The parent is stored in `branch.<name>@local.shadow-parent` — chains are single-parent, max depth 8, and the base pair cannot be a target.
- `git shadow status` and `feature list` show the `parent` field; `doctor` warns on dangling parents, cycles, depth violations, and orphan config.
- Publish stays parent-first only on content dependence: the check pass replays onto the parent's public head, so it fails when the parent's unpublished work differs on paths the child's replay expects; pure parent additions on untouched paths publish clean.
- `feature finish` on a stacked pair targets the parent pair: the parent's public branch is pulled (use `--no-pull` when it has no upstream), the child's `[MEMORY]`s and net diff land on `<parent>@local`, and the parent's own unpublished backlog stays publishable. Named `feature finish <name>` also runs from the resolved parent pair checkout, including a worktree hosting `<parent>@local`.
- A deleted parent pair leaves the child's `shadow-parent` dangling; the effective base auto-retargets to the base pair, and `status`/`list`/`doctor` surface it. `finish` warns naming each stranded child.
- `git shadow feature reparent <name> --onto <parent>` rewrites the pointer config-only (safe while a sync or finish is paused); `--onto <base>` (either spelling) unstacks. Reparenting to a sibling does not move content — the child's publish check pass fails the tree-diff until the old parent finishes and the child re-anchors.
- `finish --keep-worktree` keeps `<name>@local` with its `shadow-parent` still set — clear it with `git config --unset branch.<name>@local.shadow-parent` or a reparent.
- No automatic restacking: `<child>@local` inherits the parent's later work only through `finish` replay or a manual `git rebase`.

### Safety and verification

- Run `git shadow check public feature/x` before push to audit leaked local-only content.
- The pre-commit hook rejects public-tracked files that contain `///` or `// @local` markers and rejects staged paths that have a `.git-shadow/patches/` sidecar, unless `GIT_SHADOW=1` is set.
- `git shadow feature publish` runs a diff-based check pass and also scans the replayed tree for local markers and `.git-shadow/annotations/` or `.git-shadow/patches/` paths.
- Run `git shadow doctor` for a read-only repo diagnostic: version skew, paused sync/finish state, per-`@local` checkpoint summary, hooks (install status and freshness), the `AGENTS.local.md` managed block (staleness and marker health), orphan `.git-shadow/annotations/` records, orphan `.git-shadow/patches/` sidecars, unpromoted files, `SPEC.md` integrity (duplicate row IDs and a `union` merge driver), and worktree health (`WORKTREE_ROOT` validity, stale or orphaned worktree registrations, base branches held by other worktrees). Exits 1 on any warning.

### Agent decision rule

If change helps thinking, keep in `feature/x@local` (usually `[MEMORY]`).
If change ready for review, publish to `feature/x`.
