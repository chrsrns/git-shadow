<p align="center">
  <img src="assets/logo/git-shadow-logo.svg" alt="git shadow" width="320" />
</p>

# Git Shadow

**Think in code. Publish clean code.**

Git Shadow introduces the **Shadow Branch Pattern**, a Git workflow that lets developers keep **local thinking artifacts** (comments, notes, exploration code) without polluting the shared repository.

![demo](https://gitshadow.dev/demo/demo.gif)

![MIT License](https://img.shields.io/badge/license-MIT-green)
![Git Tooling](https://img.shields.io/badge/tooling-git-orange)
![Shell Scripts](https://img.shields.io/badge/scripts-bash-lightgrey)
![Workflow](https://img.shields.io/badge/workflow-shadow--branch-purple)
[![Website](https://img.shields.io/badge/website-gitshadow.dev-violet)](https://gitshadow.dev)

This toolkit provides a small set of commands and hooks that create a **shadow branch workflow**:

```
feature/login@local   ← local thinking layer
feature/login         ← collaboration layer push to the remote repository
```

Your local branch can contain:

- design comments
- algorithm sketches
- architecture notes
- debugging helpers
- AI memory files

But the published branch remains **clean and reviewable**.

The result: 
Write the comments, structure and tools you need to think.
Publish only the code your team needs to read.

---

# Why this exists

Software development involves two different layers:

- **Code for collaboration** — the code shared with the team, reviewed, and maintained over time.
- **Code for thinking** — the temporary structures developers (or IA 🤖) use to reason about problems.

These thinking structures can include:

- exploratory comments
- algorithm outlines
- debugging helpers
- architecture notes

They are useful during development but are often considered noise in a shared repository.

Git Shadow introduces the **Shadow Branch Pattern** to solve this tension.

Developers can keep their personal thinking layer locally while publishing **clean, reviewable code** to the team repository.

Additionally, Git Shadow supports [AI-assisted development](#ai-assisted-development) by providing a transparent memory layer for AI tools.

---

# Concept

Each feature exists in **two branches**.

```
feature/login@local   ← local thinking layer
feature/login         ← collaboration layer push to the remote repository
```

Your development happens in the `@local` branch.

When you finish working and want to commit your work you can call the feature publish command :

```
git shadow feature publish
```

The toolkit:

1. looks for the latest `[CHECKPOINT]` on `feature/login@local`
2. collects the non-`[MEMORY]` commits after that checkpoint
3. replays them onto `feature/login`
4. runs a diff-based check pass
5. creates a new `[CHECKPOINT]` on `feature/login@local`

---

# Installation

## 1 Install git shadow

### curl (Linux / macOS / WSL — recommended)

```bash
curl -fsSL https://raw.githubusercontent.com/chrsrns/git-shadow/main/install.sh | bash
```

Clones the toolkit to `~/.local/share/git-shadow` and links the binary to `~/.local/bin`.
If `~/.local/bin` is not in your `PATH`, the installer prints the line to add to your shell profile.

> Install a specific version: `GIT_SHADOW_VERSION=0.1.0 curl -fsSL ... | bash`

### npm

```bash
npm install -g git-shadow
```

> Requires Node ≥ 14. Sets up the `git-shadow` binary via npm's global bin directory.

<details>
<summary>Manual installation</summary>

```bash
git clone https://github.com/chrsrns/git-shadow.git ~/.local/share/git-shadow
ln -s ~/.local/share/git-shadow/bin/git-shadow ~/.local/bin/git-shadow
```

</details>

---

## 2 Configure (optional)

Configuration is loaded from three levels, in order of priority:

| Level | Path | Scope |
|-------|------|-------|
| Project | `.git-shadow.env` at the worktree toplevel | per-repository (each linked worktree has its own; `feature start --worktree` copies it from the invoking checkout, else the main checkout) |
| User | `~/.config/git-shadow/config.env` | global for current user |
| Defaults | `config/defaults.env` (shipped) | built-in fallback |

`SHADOW_COMMIT_PREFIX` drives memory-commit classification: a commit whose subject begins with the prefix (or the literal `[MEMORY]`) stays on `@local` — excluded from publish, replayed by `feature finish`. Reconfiguring it is safe for history, but an empty/blank value or one beginning with `[CHECKPOINT]`/`[SYNC]` is invalid and warns on load. Note that the prefix is matched literally — pick a value no public commit should carry, or those commits classify as memory too. Manually committing `[CHECKPOINT]`/`[SYNC]`/prefix-led subjects on `@local` bypasses the tool's message guards; `checkpoint_latest` skips unparseable checkpoint subjects, but deliberate forged checkpoint subjects remain user responsibility.

The `git shadow config` command lets you inspect and manage configuration directly from the CLI:

```bash
git shadow config show                              # effective config with source tier
git shadow config get LOCAL_SUFFIX                  # single key value
git shadow config set PUBLIC_BASE_BRANCH=develop --project-config
git shadow config list                              # all available keys
```

Or edit the files manually. Example `.git-shadow.env`:

```bash
PUBLIC_BASE_BRANCH="develop"
LOCAL_SUFFIX="@local"
```

> Run `git shadow config list` to see all available keys and their defaults.

---

## 3 Set up the repository

One command, run from a checkout of the public base branch (or its `@local` counterpart):

```bash
git shadow init            # --yes adopts the detected remote default without prompting
```

`init` checks `PUBLIC_BASE_BRANCH` against the remote's default branch (`origin/HEAD`), installs the hooks below, creates `<base>@local` with an initial `[CHECKPOINT]`, and syncs the agents block. It leaves `AGENTS.local.md` uncommitted on `<base>@local` — `git commit -m "[MEMORY] agents"` it (or ignore it) before the next mutating op.

Or step by step:

```bash
git shadow install-hooks
```

The client-side hooks prevent accidental commits or pushes directly to public branches. Public branch writes are allowed only when `GIT_SHADOW=1` is set, which `git shadow` commands set internally.
The hooks will not error on other team members' environments if they haven't installed git shadow.

---


## Doctor

`git shadow doctor` checks the toolkit installation and current project repository status.

- checks essential toolkit scripts and configuration.
- checks git availability.
- checks `git shadow` command presence.
- checks current repo status (clean/staged, current branch).
- checks `WORKTREE_ROOT` validity, stale or orphaned worktree registrations, and worktrees holding a base branch.

```bash
git shadow doctor
```

---

# Create a feature

```bash
git shadow feature start feature/login
```

Or create the feature in a dedicated git worktree that checks out
`feature/login@local` (the public branch is never checked out):

```bash
git shadow feature start feature/login --worktree          # under WORKTREE_ROOT
git shadow feature start feature/login --worktree-dir <dir>
```

`--worktree` requires `WORKTREE_ROOT`, an absolute parent directory
(configure once: `git shadow config set WORKTREE_ROOT <path>`); the
worktree dir defaults to `<WORKTREE_ROOT>/<name with '/' → '-'>`.
`--worktree-dir` uses the given path verbatim. `--worktree` and
`--worktree-dir` are mutually exclusive.

Creates:

```
feature/login
feature/login@local
```

and switches to:

```
feature/login@local
```

---

# Stack a feature on another feature

A feature pair can be stacked on a parent feature pair — for a large
change split across MRs, or a follow-up that depends on an unmerged
review:

```bash
# from a checkout of the parent's @local:
git shadow feature start feature/login-part2

# or from anywhere, naming the parent (public or @local spelling):
git shadow feature start feature/login-part2 --onto feature/login
```

The child's public branch starts at the parent's public head and the
child's `@local` at the parent's `@local` head; the parent is recorded
in `branch.<name>@local.shadow-parent`. Stacks are single-parent chains
with a maximum depth of 8 — the base pair cannot be a stack target.

Publishing is still parent-first only where the content depends on it:
`feature publish` replays onto the parent's public head, so the check
pass fails when the parent's unpublished work differs on a path the
child's replay expects — while parent additions on paths the child
never touches publish clean.

Finishing a stacked child after its MR merges into the parent replays
the child's `[MEMORY]` commits and net diff onto the *parent* pair,
then the parent finishes into the base in turn — each pair's
unpublished backlog survives:

```bash
# on feature/login-part2@local, or named from the parent pair checkout:
git shadow feature finish
git shadow feature finish feature/login-part2   # from feature/login@local
```

If the parent pair is deleted (finished or removed) while a child still
points at it, the child's `shadow-parent` dangles and its effective base
auto-retargets to the base pair — `status`, `feature list`, and `doctor`
surface the condition. `finish` warns, naming each child it strands.

Repoint or unstack a pair config-only (safe while a sync or finish is
paused):

```bash
git shadow feature reparent feature/login-part2 --onto feature/other
git shadow feature reparent feature/login-part2 --onto main      # unstack
```

Notes and edges:

- `feature finish` on a stacked pair pulls the parent's *public* branch;
  when the parent has no upstream (never pushed), use `--no-pull`.
- `feature finish <name>` also runs from a checkout of the resolved
  parent pair, including a dedicated worktree hosting `<parent>@local`.
- `finish --keep-worktree` deletes the public branch but keeps
  `<name>@local` — the `shadow-parent` config stays set on it until
  `git config --unset branch.<name>@local.shadow-parent` or a reparent.
- Reparenting onto a sibling (a different unmerged feature) moves the
  provenance pointer only. The child's publish check pass then fails
  the tree-diff until the old parent finishes and the child re-anchors
  (`git shadow re-anchor <name>@local`) — the content the child was
  built on still lives on the old parent's line.
- Edge case: when the *local* half of a parent is deleted but the public
  branch remains merged into the child's base, the child falls back to
  the base pair — and non-`[MEMORY]` commits the parent had on its
  `@local` (already merged) can enter the child's publishable range.

---

# Work locally

Write your code normally on your "@local" branch.

Use regular `git commit` for code you plan to publish.
Use `git commit -m "[MEMORY] ..."` for reasoning, notes, debug code, and anything that should stay local.
`[MEMORY]` commits are filtered out during `git shadow feature publish`.
`[MEMORY]` commits must not modify files already tracked by the public branch; put reasoning in separate local files (notes, scratch files, markdowns).

---

# Publish work

```bash
git add .
git commit -m "feat(auth): user login function"
git shadow feature publish
```

This:

1. finds the latest `[CHECKPOINT]` on `feature/login@local`
2. collects the non-`[MEMORY]` commits after that checkpoint
3. replays them onto the public branch
4. runs a diff-based check pass to verify the public branch matches the filtered local tree
5. creates a new `[CHECKPOINT]` on `feature/login@local`

Push with the provided helper:

```bash
git shadow push feature/login
```

Commits with a subject starting with `[MEMORY]` are filtered from publication and stay on the `@local` branch.

---

# Keep in sync

When your colleagues push new commits to the public branch while you are still working on your shadow branch, run:

```bash
git shadow feature sync
```

This applies the **net diff** between the last `[CHECKPOINT]` and the current public branch head to your `@local` branch, then creates a new `[CHECKPOINT]`. It does not rebase or rewrite `@local` history; it works for rebase, squash, and merge public workflows.

```bash
# If the public branch was rebased and the checkpoint SHA is no longer an ancestor:
git shadow feature sync --recover

# If the diff application conflicts, resolve and continue:
git shadow feature sync --continue

# To abort an in-progress sync:
git shadow feature sync --abort
```

> ⚠️ **Use `git shadow feature sync` only on feature shadow branches (`feature/x@local`).** For base branches (e.g. `main@local`) use `git shadow base sync`.

---

# List open features

```bash
git shadow feature list

# or as JSON for scripting:
git shadow feature list --json
```

Read-only inventory of every open feature pair — a public `<name>` with its
`<name>@local` — excluding the local base pair and orphan `@local` branches
whose public counterpart is gone. Each entry shows the feature name, its
dedicated worktree path (`-` when the pair lives in the main checkout), the
latest `[CHECKPOINT]` summary (`-` when none), and the publishable-commit
count. Pairs print in ascending name order.

---

# Finish a feature

After the MR is merged :

```bash
# on feature/login@local:
git shadow feature finish

# or from a checkout of the base (main or main@local):
git shadow feature finish feature/login
```

If the feature lives in a worktree, finish removes the worktree before
deleting the feature branches; a dirty worktree or a `cd` inside it
aborts before any change. `--keep-worktree` keeps the worktree and
`feature/login@local`.

This command:

* pulls the public base branch (default: `main`)
* syncs the public base into `main@local` using net diff
* cherry-picks each `[MEMORY]` commit from `feature/x@local` onto `main@local`
* creates a new `[CHECKPOINT]` on `main@local` (skipped when the `main@local` tip already is a `[CHECKPOINT]` covering the current public head, e.g. on a retry)
* deletes the feature branches

Memory replay preserves the original commit body bytes and author name,
email, and date; committer metadata stays fresh. Fresh
`git-shadow-source-memory` / `git-shadow-source-pid` provenance trailers are
appended after the copied body. A body containing NUL cannot be represented
in a new git commit, so finish refuses it before making any change.
`--mark-applied <sha>` is different: it records a fresh empty provenance
assertion with subject and trailers only, without replaying or preserving
the source body/authorship.

(every branch naming is configurable inside your own `.env` file)

---

# Check a public branch

Before pushing `main` or a feature public branch to the remote, you can audit it for local-only leakage:

```bash
git shadow check public main

# or for a feature branch
git shadow check public feature/login
```

This audits the public branch for **unpromoted files** — files that appear on the public branch but were created or last modified by a `[MEMORY]` commit on the local counterpart branch. Public branches should never contain local-only content.

The `feature publish` check pass already verifies the public diff matches the filtered local diff, so `check public` is a secondary audit.

---

# Sync a base branch

When new public work lands on `main`, sync it into `main@local`:

```bash
git shadow base sync
```

This applies the net diff from the last `[CHECKPOINT]` to current `main` HEAD onto `main@local`. Use `--recover` if `main` was rebased.

## Recover from a rewritten public branch

If `main` was force-pushed and the checkpointed SHA is no longer an ancestor:

```bash
# Try patch-id recovery (works for rebases that keep the same patches)
git shadow base sync --recover

# Or start over after manual review
git shadow re-anchor main@local
```

## Recover a feature branch that was rewritten and merged

If `git shadow feature finish` aborts with "not merged" after the remote feature branch was rewritten and merged (e.g. a squashed MR), the local public ref is stale — it still points at the pre-rewrite SHA, so neither the ancestry check nor the tree check recognizes the merge. The abort prints the differing public-tracked paths and names the recovery that fits:

- **Remote branch still exists:** `git shadow re-anchor <name>@local` fetches the remote head, resets the stale local ref to it, and writes a fresh checkpoint. Re-run `finish`. If `re-anchor` aborts because `<name>@local` does not contain the rewritten public tree, apply it first (`git checkout <name>@local` + `git checkout origin/<name> -- :/` + commit), or simply repoint the stale ref — `git fetch origin <name>` + `git branch -f <name> origin/<name>` — since finish's merged-check compares the public tree to the base, never `<name>@local`.
- **Remote branch was deleted after merging:** repoint the stale local ref to any commit whose tree is contained in the base (the merge commit or the base tip): `git branch -f <name> <base>`, then re-run `finish`. Use `git update-ref refs/heads/<name> <base>` when `<name>` is checked out in a worktree. Only do this when you know the merge completed before deletion — a declined MR deletes the remote branch too, and this recipe finishes the feature regardless.

## Land a commit directly on a public branch

For release chores, hotfixes, or other changes that should not go through a feature pair, commit straight on the public base and let `base sync` absorb it:

```bash
git checkout main
# make the change (e.g. bump VERSION)
GIT_SHADOW=1 git commit -m "chore(release): bump version to x.y.z"
git shadow push main
git shadow base sync
```

The pre-commit hook requires `GIT_SHADOW=1` on public branches, and `git shadow push` sets it for the push. `base sync` then applies the net diff to `main@local` and records a `[CHECKPOINT]`, exactly as if the commit had landed on the remote.

Use this sparingly — normal work should still flow through `feature/*` pairs so the check pass can verify it.

---

# Workflow overview

```
develop
   │
   ├── feature/login
   │
develop@local
   │
   └── feature/login@local
```

Your `@local` branches keep `[MEMORY]` commits and `[CHECKPOINT]` markers. Public branches never contain either.

---

# Example daily workflow

Create feature:

```bash
git shadow feature start feature/user-login
```

Work normally on your @local branch

Publish:

```bash
git add .
git commit -m "feat(auth): user login function"
git shadow feature publish
git shadow push feature/user-login
```

If colleagues pushed new commits to the public branch in the meantime:

```bash
git shadow feature sync
```

Finish after your branch has been merged on the main branch:

```bash
git shadow feature finish
git shadow push main
```

---

# ✨ AI-assisted development

Modern development increasingly involves AI assistants.

This introduces a new challenge:  
AI tools often lack persistent, transparent project memory.

Developers repeatedly have to reintroduce context through prompts, while the AI builds implicit assumptions about the codebase that remain hidden and difficult to correct.

Git Shadow unintentionally provides an interesting foundation for solving this problem.

Because the shadow branch (`@local`) is never published, it can safely contain:
- exploration code
- temporary reasoning
- architecture notes
- AI-generated summaries of the codebase
- domain knowledge shortcuts

For a deeper dive into how Git Shadow can serve as a memory layer for AI-assisted development, see [Git Shadow as an AI Memory Layer](docs/git-shadow-as-ia-memory-layer.md).

---

## Shadow Branch Pattern

Git Shadow implements a workflow called the **Shadow Branch Pattern**.

**[Shadow Branch Pattern](docs/shadow-branch-pattern.md)**: Detailed explanation of the underlying pattern, including motivation, workflow, benefits, and trade-offs.

**[Troubleshooting](docs/troubleshooting.md)**: Recovery procedures for the most common failure modes — cherry-pick conflicts, merge conflicts, hook issues, branch recovery, and migration.

---

# Drawbacks

- **Additional workflow complexity** : The shadow branch pattern adds an extra layer to your Git workflow through dual branches and additional commands. This requires a small learning curve and may not be necessary for all projects.

- **Local-only information** : Your team members won’t benefit from your local commits, since that is the purpose of this pattern. Your local reasoning is therefore not directly visible to others, and important insights may still need to be promoted to shared documentation or code when relevant.

-  **Conflict management** : Since `@local` branches diverge from public branches, you may encounter merge conflicts when updating your base branch or finishing features. `git shadow feature sync` and `git shadow base sync` apply net diffs to keep the local branch current. If a replay or diff application fails, the tool aborts and asks you to resolve the conflict.

- **Not always necessary** : Everything Git Shadow does can be achieved manually with Git. Its value lies in automation, consistency, and reduced cognitive load. For simple workflows or small projects, the pattern may be unnecessary.

Like any abstraction, Git Shadow is most valuable when the benefits of separating thinking from collaboration outweigh the additional workflow complexity.

---

# Testing

Git Shadow includes a test suite using [Bats](https://github.com/bats-core/bats-core) (Bash Automated Testing System).

To run the tests:

1. Install Bats:
   - On macOS: `brew install bats-core`
   - On Ubuntu: `sudo apt-get install bats`
   - On Windows: Use WSL or install via npm: `npm install -g bats`

2. Run the tests:
   ```bash
   cd tests
   ./run-tests.sh
   ```

The test suite includes:
- Individual tests for each subcommand (`feature-start.bats`, `feature-publish.bats`, `feature-sync.bats`, `feature-finish.bats`, etc.)
- A comprehensive workflow test (`workflow.bats`) that validates the complete feature development cycle

---

# Status

Git Shadow is ready for daily development.

---

# Related tools

Several tools extend Git workflows in different ways:

- **Graphite**, **ghstack**, **StGit** — manage stacked changes and patch series
- **git-flow** — structures branching strategies for team collaboration

Git Shadow focuses on a different dimension: separating **local thinking layer** from **clean collaboration branches** through the Shadow Branch Pattern.

---

# License

MIT
