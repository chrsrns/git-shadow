# Troubleshooting

This page covers failure recovery for the most common situations where git shadow operations go wrong.

> **Quick state check** — when something feels off, start here:
> ```bash
> git status          # what branch, what is staged
> git shadow status   # shadow/public pair health
> git shadow doctor   # diagnostics: version, paused state, checkpoints, hooks, base drift
> git log --oneline -5
> ```

---

## Table of contents

1. [`feature publish` check pass failed](#1-feature-publish-check-pass-failed)
2. [Conflicts during `feature sync` / `base sync`](#2-conflicts-during-feature-sync--base-sync)
3. [`feature finish` pauses on conflict](#3-feature-finish-pauses-on-conflict)
4. [Public branch is not an ancestor of the checkpoint](#4-public-branch-is-not-an-ancestor-of-the-checkpoint)
5. [`git shadow status` reports `diverged`](#5-git-shadow-status-reports-diverged)
6. [`git shadow check public` finds unpromoted files](#6-git-shadow-check-public-finds-unpromoted-files)
7. [When to use `--recover` vs `re-anchor`](#7-when-to-use---recover-vs-re-anchor)
8. [Removing git shadow hooks from a project](#8-removing-git-shadow-hooks-from-a-project)
9. [Adopting git shadow on an existing repo](#9-adopting-git-shadow-on-an-existing-repo)
10. [Binary not found after installation](#10-binary-not-found-after-installation)
11. [Local comment markers leaked into a public commit](#11-local-comment-markers-leaked-into-a-public-commit)
12. [Committing directly on a public branch](#12-committing-directly-on-a-public-branch)
13. [Worktree issues](#13-worktree-issues)
14. [Local patches](#14-local-patches)
15. [Stacked feature pairs](#15-stacked-feature-pairs)
16. [User-global `core.hooksPath`](#16-user-global-corehookspath)

---

## 1. `feature publish` check pass failed

**Symptom:** `git shadow feature publish` aborts with a message like:

```
Check pass failed: public diff does not match filtered local diff
```

**What happened:** `feature publish` replays the public commits (non-`[MEMORY]` and non-`[CHECKPOINT]`) from the `@local` branch onto the public checkpoint base, then compares the resulting diff to the public diff. A mismatch means the public branch and the `@local` branch do not have the same content for the files that should be public.

**Common causes:**

- A `[MEMORY]` commit modified a file that is also tracked by the public branch.
- A non-`[MEMORY]` commit contains local-only content in a public-tracked file.
- The public branch moved past the checkpoint SHA stored in the latest `[CHECKPOINT]`.
- A file was renamed or deleted on one side but not the other.

If publish reports **"No publishable commits" but exits 1**, the publish range is empty yet the public tree differs from the `@local` head — a checkpoint may have skipped unpublished work. Run `git shadow feature sync` to realign, then publish again; never treat the empty-range failure as "nothing to do".

**Recovery:**

```bash
# 1. Check the branch-pair state
git shadow status

# 2. Compare the public and local trees
git diff feature/login feature/login@local
```

- If `git shadow status` shows `public-ahead` greater than zero, sync first:
  ```bash
  git shadow feature sync
  git shadow feature publish
  ```
- If the public *base* has moved, run `git shadow base sync` first.
- Inspect the diff for **public-tracked files**. If a `[MEMORY]` commit changed a tracked file, split the change:
  - If the local-only content is `///` or `// @local` markers, run `git shadow commit -m "<public message>"` to split them into a clean public commit and a `[MEMORY]` sidecar.
  - Otherwise, move the local-only content to a new local-only file and commit it as `[MEMORY] <subject>`.
  - Revert the tracked-file change (use `git rebase -i` or `git commit --amend`).
- Re-run `git shadow feature publish`.

---

## 2. Conflicts during `feature sync` / `base sync`

**Symptom:** `git shadow feature sync` or `git shadow base sync` exits 1 with a message that names the public branch, the actual diff range, the conflicting paths, and the exact resume commands:

```
❌ Conflict applying feature net diff from 'feature/login' (<diff_start>..<target_public>) to 'feature/login@local'.
❌ Conflicting paths: src/auth.ts
ℹ️  Resolve the conflicts, then run: git shadow feature sync --continue
ℹ️  Or run: git shadow feature sync --abort
```

**What happened:** The command is applying the *net diff* from `diff_start` to the current public HEAD onto the `@local` branch. `diff_start` is the checkpoint public SHA — or the recovered ancestor when you ran `--recover` after a rebase. A hunk in that net diff overlaps with changes that are already on `@local`.

When the public branch has not moved since the checkpoint, sync reports "already up to date" and **keeps the existing checkpoint** — it does not write a new one, so unpublished commits on `@local` stay publishable.

**Where you are:** You are on the `@local` branch with conflict markers in the working tree and a paused sync. The state file `.git/git-shadow-sync` records the mode, both branches, `diff_start`, `target_public`, the pre-sync local head, and the collected patch-ids; `git shadow doctor` reports the same paused state.

**Recovery:**

```bash
# 1. See which files are conflicted
git status

# 2. Open each conflicting file and resolve the markers (<<<<, ====, >>>>)
# 3. Stage the resolved files
git add src/auth.ts

# 4. Continue the sync
git shadow feature sync --continue
# or, for the base:
git shadow base sync --continue
```

If you run `--continue` while conflict markers are still unresolved, the command re-lists the unresolved paths along with the branch and diff range so you can keep going or abort.

**To abort and return to the last checkpoint:**

```bash
git shadow feature sync --abort
# or
git shadow base sync --abort
```

`--abort` resets the `@local` branch to the recorded pre-sync head, names the conflicting paths it discarded, and clears `.git/git-shadow-sync`. To try again later, restart with `git shadow feature sync` (or `base sync`).

**Prevention:** Sync regularly, especially before adding more local changes. Keep `[MEMORY]` commits limited to **new local-only files**; they must not modify files already tracked by the public branch.

---

## 3. `feature finish` pauses on conflict

**Symptom:** `git shadow feature finish` exits 1 with a conflict message naming the conflicting paths and the exact `--continue` / `--abort` commands.

**What happened:** `feature finish` does the following:

1. Pulls / fast-forwards the public base.
2. Applies the base net diff onto the `@local` base.
3. Replays each unapplied `[MEMORY]` commit from the feature's `@local` branch onto the `@local` base.
4. Creates one final `[CHECKPOINT]` and deletes the feature branches.

A conflict can happen in the base net diff or in a `[MEMORY]` apply. Instead of hard-resetting, `feature finish` pauses: it leaves conflict markers in the working tree, writes the state file `.git/git-shadow-finish`, and exits.

**Where you are:** You are on the local base branch (e.g. `main@local`) with conflict markers and a paused finish.

**Recovery:**

```bash
# 1. Check which files are conflicted
git status

# 2. Inspect the paused state (optional)
cat "$(git rev-parse --git-common-dir)/git-shadow-finish"

# 3. Resolve each conflicting file, then stage it
git add <path>

# 4. Resume the finish
git shadow feature finish --continue
```

To abort and restore the pre-finish state:

```bash
git shadow feature finish --abort
```

`--abort` resets the local base to the recorded `pre_finish_head` and preserves both feature branches.

**`--mark-applied`:** If a `[MEMORY]` commit has already been applied or resolved manually, record its provenance without replaying it:

```bash
git shadow feature finish --mark-applied <sha>
```

This creates an empty record commit on the local base carrying `git-shadow-source-memory:` and `git-shadow-source-pid:` trailers. When a finish is paused, it also updates `remaining_shas` and `pre_finish_head` so `--abort` does not discard the marker.

### Provenance trailer format

Every `[MEMORY]` replay and `--mark-applied` record commit carries these trailers in its body:

```
git-shadow-source-memory: <original-sha>
git-shadow-source-pid: <stable-patch-id>
```

These trailers let `feature finish` skip `[MEMORY]` commits that have already been applied or recorded, so re-running `feature finish` after `--continue` is idempotent.

**Example — recover a manually resolved [MEMORY]:**

```bash
# A [MEMORY] conflicts during finish; you resolve it by hand and commit.
git add notes/feature-x.md
git commit -m "[MEMORY] resolved notes"

# Record provenance so finish knows it was applied.
git shadow feature finish --mark-applied <original-sha>

# Continue or abort; finish will not try to replay it again.
git shadow feature finish --continue
```

---

## 4. Public branch is not an ancestor of the checkpoint

**Symptom:** `git shadow feature sync`, `git shadow base sync`, `git shadow feature publish`, or `git shadow feature finish` aborts with:

```
checkpoint public SHA <sha> is not an ancestor of <public-branch>
```

**What happened:** The public branch was rewritten (rebase, squash, amend, or a history rewrite on the remote). The commit stored in the latest `[CHECKPOINT]` no longer appears in the public branch history, so the tool cannot safely apply the recorded diff range.

**Recovery:**

1. **Try `--recover`** if the public branch was only rebased on the same base with identical patches:
   ```bash
   git shadow feature sync --recover
   # or, for the base:
   git shadow base sync --recover
   ```
   `--recover` uses patch-id matching to find the most recent checkpointed patch in the new public history and applies the net diff from that commit to the new public HEAD. It then creates a new `[CHECKPOINT]`.

2. **Use `re-anchor`** if `--recover` cannot find a matching patch-id, or if the base changed, or the patches were squashed/rewritten:
   ```bash
   git shadow re-anchor feature/login@local
   # or, for the base:
   git shadow re-anchor main@local
   ```
   `re-anchor` fetches the remote for the corresponding public branch, fast-forwards/resets the public branch to the remote, verifies that the `@local` tree contains the new public tree for all public-tracked files, and creates a fresh `[CHECKPOINT]`. It intentionally discards the previous checkpoint.

   `re-anchor` requires a clean working tree and no in-progress sync/publish.

3. If `re-anchor` fails because the local tree is missing or differs on a public-tracked file, compare the trees:
   ```bash
   git diff feature/login feature/login@local
   ```
   Move local-only changes into new `[MEMORY]` files and then `re-anchor`. When the difference is the *rewritten public content* itself (the rewrite changed file contents, not just history), apply the remote tree onto the `@local` branch and commit:

   ```bash
   git checkout feature/login@local
   git checkout origin/feature/login -- :/
   git commit -m "apply rewritten public tree"
   git shadow re-anchor feature/login@local
   ```

**Finish variant — rewritten then merged:** if `git shadow feature finish` aborts "not merged" but the feature *was* merged remotely as a rewrite, the local public ref is stale. When the remote branch still exists, `git shadow re-anchor <name>@local` resets it (or repoint directly: `git fetch origin <name>` + `git branch -f <name> origin/<name>`). When the remote branch was deleted post-merge and the merge is known to have completed: `git branch -f <name> <base>` (or `git update-ref refs/heads/<name> <base>` if `<name>` is checked out in a worktree), then re-run `finish`. Do not run `re-anchor` against a deleted remote branch — with no remote ref it silently re-anchors at the stale local head and the abort returns.

---

## 5. `git shadow status` reports `diverged`

**Symptom:** `git shadow status` prints:

```
publishable: 0
public-ahead: 0
diverged: true
```

or a status line saying `diverged`.

**What it means:** The `@local` tree and the current public tree differ on at least one public-tracked file, but there are no public commits to sync. This usually means a `[MEMORY]` or other local commit modified a file that is also tracked by the public branch.

**Recovery:**

```bash
# Compare the public and local trees
git diff feature/login feature/login@local
```

- If the differences are only in files that were **created by `[MEMORY]` commits and do not exist on the public branch**, those are expected and ignored by `git shadow status`.
- If the differences are in public-tracked files, split them:
  - Move local-only content to a new local-only file.
  - Commit it as `[MEMORY] <subject>`.
  - Revert the change to the public-tracked file.
  - Run `git shadow feature sync` or `git shadow base sync` to rebuild the checkpoint.
- If `public-ahead` is greater than zero, sync first:
  ```bash
  git shadow feature sync
  git shadow status
  ```

---

## 6. `git shadow check public` finds unpromoted files

**Symptom:** `git shadow check public main` or `git shadow check public feature/x` exits non-zero and lists files:

```
Unpromoted local-only files on public branch 'main':
  src/scratchpad.ts (first added on main@local as: [MEMORY] scratch notes)
```

**What it means:** A file that appears on the public branch was first created in a `[MEMORY]` commit on the local counterpart. In the diff-sync model this is a leak: `[MEMORY]` commits must not modify files tracked by the public branch, and files that start as local-only should not end up on the public branch.

**Recovery:**

- If the file is truly local-only (notes, scratch, plans), remove it from the public branch and keep it only on `@local` in a `[MEMORY]` commit that **adds a new file**.
- If the file should be public, remove it from the public branch, add it as a normal public commit on `@local` (or commit it on the public branch with `GIT_SHADOW=1`), and re-publish/push.
- After fixing, re-run `git shadow check public <branch>`.

**Note:** Use `///` or `// @local` markers to keep local-only reasoning directly in source files. Run `git shadow commit` to split them into a clean public commit and a `[MEMORY]` sidecar stored in `.git-shadow/annotations/`. Use `git shadow show --with-annotations <file>` to view the source with markers overlaid. See `AGENTS.md` and `docs/shadow-branch-pattern.md` for the full workflow.

---

## 7. When to use `--recover` vs `re-anchor`

Use **`--recover`** when:

- The public branch was rebased on the **same base**.
- The individual patches are **identical** (same `patch-id`s).
- The order may have been linearized, but the diffs are the same.

`--recover` is the safe, non-destructive option: it keeps your `@local` work untouched and creates a new `[CHECKPOINT]`.

Use **`re-anchor`** when:

- The public branch was **squashed** or otherwise rewritten.
- The **base** of the public branch changed.
- `--recover` could not find a checkpointed `patch-id`.
- You want a clean reset of the checkpoint range.

`re-anchor` discards the previous checkpoint and starts a new one from the current public and `@local` trees. It requires the `@local` tree to contain the new public tree for every public-tracked file; otherwise it aborts.

If both fail, the public and local lines have truly diverged. Resolve the content differences manually, then `re-anchor`.

Two caveats: `re-anchor` is not the recovery when the remote branch was deleted — with no remote ref it re-anchors at the stale local head; use the `git branch -f` repoint in §4's finish variant instead (asserting the merge completed). And when `feature finish` aborts "not merged" on a rewritten-then-merged feature, see §4's finish variant — the local public ref is stale, not unmerged.

---

## 8. Removing git shadow hooks from a project

**When to do this:** You want to stop using git shadow in a project, or you need to temporarily disable the hooks.

**Identify the hook files:**

```bash
git config --get core.hooksPath   # prints custom hook path if set, otherwise default is .git/hooks/
```

**Option A: remove only the git shadow block (recommended)**

The hooks installed by git shadow are delimited by a marker comment. Open the hook file and delete the git shadow section:

```bash
# pre-commit hook
nano .git/hooks/pre-commit   # or vim, or your editor
# Delete lines from "# git-shadow pre-commit hook" to "exit 0" (the git-shadow block)

# pre-push hook
nano .git/hooks/pre-push
# Delete lines from "# git-shadow pre-push hook" to "exit 0"
```

If the hook file only contained the git shadow block, you can delete it entirely:

```bash
rm .git/hooks/pre-commit
rm .git/hooks/pre-push
```

**Option B: bypass the hooks for one commit/push**

```bash
git commit --no-verify -m "your message"
git push --no-verify
```

Use this sparingly. The hooks in the diff-sync model protect public branches from accidentally receiving `[MEMORY]` or other local-only commits.

---

## 9. Adopting git shadow on an existing repo

**Scenario:** You have an existing project and want to adopt the shadow branch pattern.

**Step 1: install hooks**

```bash
git shadow install-hooks
```

**Step 2: ensure a shadow base branch exists**

For new features, `git shadow feature start` creates `main@local` from `main` and adds the first `[CHECKPOINT]` if it does not exist.

If you want to set it up manually:

```bash
git checkout main
git checkout -b main@local
```

**Step 3: create a feature pair and start working**

```bash
git shadow feature start feature/login
# work on feature/login@local
```

Use `git commit` for public commits and `git commit -m "[MEMORY] ..."` for local-only notes. `[MEMORY]` commits must add **new local-only files** (notes, scratch files, plans); they must not modify files already tracked by the public branch.

**Step 4: publish and sync**

```bash
git shadow feature publish
git shadow push feature/login
# after the PR is merged
git shadow feature finish
git shadow push main
```

**For an existing public branch without a shadow:**

Create the shadow branch at the same commit and bring it under checkpoint control:

```bash
git checkout feature/login
git checkout -b feature/login@local
git shadow re-anchor feature/login@local
```

`re-anchor` creates the first `[CHECKPOINT]` for the pair. The public branch must already contain the content you want the shadow branch to contain.

---

## 10. Binary not found after installation

**Symptom:** `git shadow` or `git-shadow` returns `command not found`.

**Curl / manual install:**

The binary is linked to `~/.local/bin`. Check if that directory is in your `PATH`:

```bash
echo $PATH | grep -o '\.local/bin'
```

If not, add this line to your shell profile (`~/.bashrc`, `~/.zshrc`, etc.):

```bash
export PATH="$HOME/.local/bin:$PATH"
```

Then reload:

```bash
source ~/.bashrc   # or ~/.zshrc
```

**npm install:**

Check where npm places global binaries:

```bash
npm bin -g
```

Add that path to your `PATH` if it is not already there.

**Verify the installation:**

```bash
git-shadow version
git shadow help
```

If the binary exists but still fails with an error like `TOOLKIT_ROOT not found`, the symlink may be pointing to a deleted or moved installation directory. Re-run the installer:

```bash
curl -fsSL https://raw.githubusercontent.com/chrsrns/git-shadow/main/install.sh | bash
```

---

## 11. Local comment markers leaked into a public commit

**Symptom:** `git shadow feature publish` or `git shadow check public` aborts with a message about local-only markers or `.git-shadow/annotations/` paths in the public tree.

**What happened:** A public commit contains `///` or `// @local` markers, or a `.git-shadow/annotations/` sidecar file was added to a public commit. Public commits must be clean of these artifacts.

**Recovery:**

- If you are still on the `@local` branch and the markers are in a public commit, split them:
  ```bash
  git reset --soft <public-commit>^
  git shadow commit -m "clean public message"
  ```
- If the public branch has already been pushed, rewrite the public history (e.g. `git rebase -i`) to remove the markers or sidecar files, then force-push with care.

**Prevention:**

- Use `git shadow commit -m "..."` on `@local` branches to split public work from `///` and `// @local` markers.
- Never run `git add .git-shadow/annotations/ ; git commit` on a public branch.
- Install the pre-commit hook with `git shadow install-hooks` to catch staged markers before they are committed.

---

## 12. Committing directly on a public branch

**Scenario:** You need to land a commit on `main` (or another public branch) without a feature pair — for example a release version bump or a hotfix.

**Steps:**

```bash
git checkout main
# make the change
GIT_SHADOW=1 git commit -m "chore(release): bump version to x.y.z"
git shadow push main
git checkout main@local
git shadow base sync
```

- The pre-commit hook rejects commits on public branches unless `GIT_SHADOW=1` is set.
- `git shadow push` sets `GIT_SHADOW=1` for the push.
- `git shadow base sync` applies the net diff to `main@local` and creates a fresh `[CHECKPOINT]`, so `git shadow status` stays accurate and future `feature start` calls branch from the latest checkpoint pair.

**Do not** commit on `main@local` first and try to publish it to `main`: there is no base publish path — publishing exists only for feature branches. A local-first commit would sit on `main@local` forever as `publishable`, and when the change later lands on `main` by other means you get a duplicate patch.
---

## 13. Worktree issues

**Scenario:** You use `git shadow feature start <name> --worktree` or `--worktree-dir` and run into trouble around `feature finish`, stale registrations, or shared state.

**`feature finish` refuses to run inside the worktree.** Bare `feature finish` only works from the main checkout on the feature's `@local` branch. Inside a linked worktree it exits with cleanup instructions. Run it from a base checkout instead:

```bash
# from a checkout of main or main@local
git shadow feature finish <name>
```

**`feature finish` aborts: dirty worktree.** The feature worktree is removed before its branches are deleted, so finish refuses when it contains uncommitted or untracked paths and names them. Commit or stash the work, then retry — or keep the worktree and `<name>@local` with `git shadow feature finish <name> --keep-worktree`.

**A base branch is held by another worktree.** A worktree can only check out a branch in one place. If a linked worktree holds `main` or `main@local`, finish cannot switch to the base and aborts before changing anything. Run `git shadow feature finish <name>` from that worktree, or free the branch.

**Stale registrations.** If the worktree directory was deleted by hand (`rm -rf`) while git still lists it, `git shadow doctor` reports the stale registration; finish prunes it automatically before deleting the feature branch. To clean up manually:

```bash
git worktree prune
git worktree list --porcelain
```

**`feature finish` seems to ignore a paused sync.** Sync and finish state files live in the shared `.git` directory (resolved via `git rev-parse --git-common-dir`), so a paused `feature sync` inside a worktree blocks `feature finish` in the main checkout and vice versa. Check `git shadow doctor` — it reports the paused state regardless of which checkout you are in.

**`--worktree` fails: WORKTREE_ROOT is not set.** The flag is opt-in; configure the parent directory once:

```bash
git shadow config set WORKTREE_ROOT <absolute-path> --project-config
```

---

## 14. Local patches

**Scenario:** You want local-only changes to public-tracked files (for example local build flags, test config, container settings) to persist through branch operations without leaking into public commits.

**Use `git shadow local add`:**

```bash
# After editing a public-tracked file with a local-only change
git shadow local add package.json
```

This stores the change as a unified-diff sidecar in `.git-shadow/patches/package.json.patch`, commits that sidecar as `[MEMORY]`, and keeps the source file modified in the working tree. The sidecar is gitignored and never appears in a public commit.

**What can be stored:**

- Existing public-tracked files.
- Text files only (binary files are rejected).
- Files that still exist and are not staged in the index with unrelated changes.

**What cannot be stored:**

- New files that are not yet tracked by the public branch.
- Deletions.
- Binary files.
- Files with staged unrelated changes (stage only the public change first).

**Common symptoms and recovery:**

- **`git shadow feature publish` or `git shadow check public` aborts with `.git-shadow/patches` on the public branch.** A patch sidecar was committed directly on a public branch. Public branches must never contain `.git-shadow/patches/` paths. Remove the files from the public branch and recreate the sidecar on the local branch with `git shadow local add`.
- **`git shadow local apply` warns "orphan sidecar."** The public source has changed in a way that the sidecar can no longer apply. The source is reset to `HEAD`. Refresh with `git shadow local add <path>` or remove the sidecar with `git shadow local rm <path>`.
- **`git shadow annotations reapply` overwrites a local patch.** Before reapplying markers, `git shadow annotations reapply` strips patch overlays, writes markers, and reapplies patch overlays. If markers and patches overlap on the same lines the patch may fail and become an orphan. In that case refresh the sidecar.
- **Working tree looks "dirty" when a patch is already applied.** `git shadow` operations treat a correctly-applied patch overlay as clean, so `ensure_clean_repo` does not force you to stash local config. A stale or mismatched overlay is still rejected.

---

## 15. Stacked feature pairs

**Scenario:** A feature pair is stacked on a parent feature pair — `feature start <name>` run on `<parent>@local`, or `--onto <parent>` from any checkout. The parent is recorded in `branch.<name>@local.shadow-parent`.

**Common symptoms and recovery:**

- **`feature publish` fails the check pass on a stacked child.** The replay targets the parent's public head; when the parent's unpublished work differs on a path the child's replay expects, `check_tree_matches` fails — this is the intended parent-first ordering signal. Publish the parent first (or reparent if the merge actually landed in the base). Pure parent additions on paths the child never touches do publish clean.
- **`feature finish` reports "not merged" but the MR landed in `main`, not the parent.** The error names `git shadow feature reparent <name> --onto <base>` — repoint the pair at the base and re-run finish.
- **`feature finish` fails pulling a parent public branch with no upstream.** The parent was never pushed; use `feature finish --no-pull`.
- **`status` or `feature list` shows a `parent` that no longer exists.** The `shadow-parent` dangles after the parent pair was finished or deleted — the effective base auto-retargets to the base pair, and `doctor` names it. Repoint with `feature reparent` or clear it with `git config --unset branch.<name>@local.shadow-parent`.
- **`feature reparent` to a sibling succeeds but the child still fails publish.** Reparenting moves the pointer only, not content — the child's tree was built on the old parent's line. Finish the old parent (or re-anchor the child with `git shadow re-anchor <name>@local` once the old parent's public work has landed where the child can see it).
- **`doctor` warns about a cycle or a chain past depth 8.** Hand-written or stale `shadow-parent` links are involved; break the named leg with `feature reparent` or `git config --unset`.
- **`feature finish --keep-worktree` left `<name>@local` with a `shadow-parent`.** The kept local branch retains the config; clear it with `git config --unset branch.<name>@local.shadow-parent` or `feature reparent`.
- **Publishable count on a child grew after the parent's `@local` was deleted.** When only the local half of the parent dies and the parent was already merged, non-`[MEMORY]` commits that lived on `<parent>@local` can fall into the child's publishable range through the missing-base fallback. Audit with `git shadow check public <name>` before publishing.

---

## 16. User-global `core.hooksPath`

**Scenario:** You (or a tool) set a machine-wide hooks directory, e.g. `git config --global core.hooksPath ~/.githooks`. Git then ignores every repository's own `.git/hooks/` directory machine-wide.

**Common symptoms and recovery:**

- **Commits or pushes in non-git-shadow repos are rejected with `[git-shadow] Refusing ...`.** Older git-shadow versions installed their hook blocks into the hooksPath directory itself, so the guards fire in every repository. Fix: remove the git-shadow blocks (from `# git-shadow pre-commit hook` / `# git-shadow pre-push hook` through the end of the block) from the shared files in the hooksPath directory, then re-run `git shadow install-hooks` in each git-shadow repo — current versions install into the repository's own hooks directory regardless of the global setting. `git shadow doctor` warns when it finds git-shadow blocks in an out-of-repo hooksPath file.
- **`git shadow install-hooks` warns that the hooks are inert.** With an out-of-repo `core.hooksPath` active, git never executes the repository's own hooks, so the freshly installed git-shadow guards do not fire. To keep both a global hook setup and per-repo hooks, copy `contrib/hook-dispatcher.sh` from the git-shadow installation once per hook name into the global hooks directory:

  ```bash
  cp contrib/hook-dispatcher.sh ~/.githooks/pre-commit
  cp contrib/hook-dispatcher.sh ~/.githooks/pre-push
  chmod +x ~/.githooks/pre-commit ~/.githooks/pre-push
  ```

  Each copy re-dispatches to the repository's own hook of the same name when one exists (passing arguments and stdin through) and does nothing otherwise. If the global file already has content you want to keep, merge the dispatcher logic manually — the copy must end up as the file git executes.
- **A feature worktree is missing the guards when the project uses an in-repo hooksPath like `.githooks/`.** Hook files that live in the working tree only exist in a fresh worktree if they are committed. Commit `.githooks/` before using `git shadow feature start --worktree` so every worktree carries them; untracked hook files do not propagate.
