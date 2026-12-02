# AGENTS.md template for projects using git shadow

Copy below section into `AGENTS.md` of project that uses git shadow.

## Git Shadow workflow for AI agents

**git shadow** separates thinking (`@local`) from public work.

Notation: `⊥` = do not; `X ← Y` = X is set from Y.

### Branch model

- `feature/x` — public review branch.
- `feature/x@local` — thinking branch.
- `main` / `main@local` — base public / local branches.
- Run `git shadow config show --json` to confirm `LOCAL_SUFFIX` and `PUBLIC_BASE_BRANCH`.

### Commit rules

- Public code with `///` or `// @local` markers: `git shadow commit -m "..."`.
  Extracts markers to `.git-shadow/annotations/<relpath>`; clean public commit + `[MEMORY]` sidecar.
- Public code without markers: `git commit`.
- Local notes / scratch / debug: `git commit -m "[MEMORY] <subject>"`.
  `[MEMORY]` commits must not modify files already tracked by the public branch.
- `///`/`// @local` = local-only reasoning in source. `git shadow show --with-annotations <file>` views extracted markers overlaid; `git shadow annotations reapply [path]` writes markers back.

### Typical workflow

```bash
# one-time setup on a fresh clone or fork (from a checkout of the public base)
git shadow init

# keep local base current
git shadow base sync

# start (or in a worktree)
git shadow feature start feature/x
# git shadow feature start feature/x --worktree          # under WORKTREE_ROOT
# git shadow feature start feature/x --worktree-dir <dir>

# work on feature/x@local
#   - `git shadow commit -m "..."` if files contain `///` or `// @local`
#   - `git commit` if no markers
#   - `git commit -m "[MEMORY] ..."` for local-only reasoning files

# check publishable count
git shadow status

# publish and push
git shadow feature publish
git shadow push feature/x
```

### Local patch workflow

- `git shadow local add <path>` — store local-only edits to a public-tracked file as `.git-shadow/patches/<relpath>.patch`; sidecar committed as `[MEMORY]`, source file stays modified.
- `git shadow local apply` — reapply all sidecars after sync, re-anchor, or checkout.
- `git shadow local rm [--revert] <path>` — remove sidecar; `--revert` restores source to `HEAD`.
- `git shadow local diff [path]` — print one or all sidecars.
- `git shadow local status` — classify dirt: `[patch]`/`[patch-stale]` = overlay, `[dirty]`/`[staged]`/`[untracked]` = real changes; abort dumps carry the same classes.
- `git shadow status` reports `local-patches` (paths classed `[patch]`) + `unpatched-dirty` (paths failing the clean-tree check) — JSON `local_patches`/`unpatched_dirty`.
- `git shadow local apply` orphan warning → refresh with `local add` or remove sidecar.
- `git shadow commit` subtracts the stored patch from staged public-tracked files before marker extraction.
- An applied overlay is never dirt and never blocks mutating ops (`feature start`, `feature sync`, `base sync`, `feature publish`, `feature finish`, `re-anchor`, `git shadow commit`) — strip + reapply is automatic. ⊥ `local rm --revert` before these ops; only `[patch-stale]`/`[dirty]`/`[staged]`/`[untracked]` block.

### When public branch changes

- Identical rebase on remote: `git shadow feature sync --recover`.
- Sync conflict: resolve, then `git shadow feature sync --continue`.
- Abort: `git shadow feature sync --abort`.
- Public base force-pushed/rewritten, patch-ids differ: `git shadow re-anchor feature/x@local`.
- Finish aborts "not merged" but feature was rewritten+merged remotely: `re-anchor feature/x@local` if remote branch exists; if deleted post-merge, `git branch -f feature/x <base>` (`git update-ref refs/heads/feature/x <base>` if `feature/x` is worktree-checked-out), then re-run `finish`. Remote deleted → ⊥ `re-anchor` (silently re-anchors at stale head).
- Release/hotfix directly on public branch: `GIT_SHADOW=1 git commit` on `main`, `git shadow push main`, then `git shadow base sync`.

### Long-lived feature catch-up

- `git shadow base sync` updates `<base>@local` only; `git shadow feature sync` only applies the feature's own public changes.
- Active `git shadow local` overlays? Save sidecars (`git shadow local diff <path> > <backup>` or copy `.git-shadow/patches/<relpath>.patch`), then `git shadow local rm --revert <path>` before the rebase steps. After re-anchor, apply saved patch and re-capture with `git shadow local add <path>`.
- Base advanced past a long feature? Steps:
  1. Update local base: `git checkout <base>@local` && `git shadow base sync`.
  2. `git checkout <name>` && `git rebase <base>` — public branch pushed already? use `GIT_SHADOW=1 git merge --no-edit <base>` instead.
  3. `git checkout <name>@local` && `git rebase <base>@local`.
  4. `git shadow re-anchor <name>@local`.
- Verify with `git shadow status` and `git shadow check public <name>` before `git shadow feature publish` && `git shadow push <name>`.

No base publish path — publishing exists only for feature branches; do not commit on `<base>@local` first.

### After merge

```bash
# on <name>@local in the main checkout
git shadow feature finish
# or, from a base checkout (public or @local)
git shadow feature finish <name>
git shadow push <public-base-branch>
```

No `git shadow feature sync` needed before `git shadow feature finish` — finish pulls the base,
verifies the merge (incl. squash), applies the base net diff, replays `[MEMORY]` itself.

If the feature is in a worktree, `git shadow feature finish` removes it before deleting branches.
Use `--keep-worktree` to keep both the worktree and `feature/x@local`.
A dirty worktree or `cwd` inside the worktree aborts `finish` before any change.
Any untracked file in the worktree other than toplevel `.git-shadow.env` aborts too — commit it, move it, or `--keep-worktree`.
`--keep-worktree`/`--keep-branches` persist in the paused finish state, so
`--continue` and `--mark-applied` honor them; re-supplying a flag widens the stored value.

`WORKTREE_ROOT` is the parent directory for `--worktree` worktrees and is empty by default.
Configure it with `git shadow config set WORKTREE_ROOT <absolute-path> --project-config`.

### Stacked pairs

- Stack a child on a parent pair: `feature start <name>` from `<parent>@local`, or `--onto <parent>` (public or @local spelling) from anywhere. Child public ← parent public head; `<name>@local` ← `<parent>@local` head; parent recorded in `branch.<name>@local.shadow-parent`. Chains single-parent, depth ≤ 8; base pair ⊥ target.
- `status`/`feature list` show `parent`; `doctor` warns on dangling/cycle/depth/orphan config.
- Publish enforces parent-first only on content dependence: check pass replays onto parent's public head — fails when parent's unpublished work differs on expected paths; pure additions on untouched paths publish clean.
- `feature finish` targets the parent pair: parent public pulled (`--no-pull` when it has no upstream), child `[MEMORY]`s + net diff land on `<parent>@local`, parent backlog stays publishable. Named `finish <name>` runs from resolved parent checkout incl. a worktree hosting `<parent>@local`.
- Deleted parent → child's `shadow-parent` dangles; effective base auto-retargets to base pair. `finish` warns naming stranded children.
- `feature reparent <name> --onto <parent>` rewrites pointer config-only (paused-op safe); `--onto <base>` (public or `@local` spelling) unstacks. Sibling reparent moves no content — publish tree-diff fails until old parent finishes, then `re-anchor`.
- `finish --keep-worktree` keeps `<name>@local` with `shadow-parent` still set — clear via `git config --unset` or reparent.
- No auto-restack: `<child>@local` gains later parent work only via `finish` replay or manual rebase.

### Safety

- Run `git shadow check public feature/x` before push to audit local-only leaks.
- Pre-commit hook rejects public-tracked files with `///` or `// @local` markers and staged paths with a `.git-shadow/patches/` sidecar, unless `GIT_SHADOW=1` is set.
- `git shadow feature publish` runs diff-based check pass + scans replayed tree for local markers and `.git-shadow/annotations/` or `.git-shadow/patches/` paths.
- `git shadow doctor` — read-only diagnostic: version skew, paused sync/finish, `@local` checkpoints, hooks (install status and freshness), `AGENTS.local.md` managed block (staleness, marker health), orphan `.git-shadow/annotations/` records, orphan `.git-shadow/patches/` sidecars, unpromoted files, `SPEC.md` integrity (duplicate row IDs, `union` merge driver), worktree health (`WORKTREE_ROOT` validity, stale or orphaned worktree registrations, base branches held by other worktrees). Exits 1 on warning.

### Decision rule

Thinking → `feature/x@local` (usually `[MEMORY]`).
Ready for review → `feature/x`.
