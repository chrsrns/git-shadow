#!/usr/bin/env bash
set -euo pipefail

# -------------------------------------------------------------------
# Library: common.sh
# Purpose: shared utilities for paths and Git repository sanity checks.
# -------------------------------------------------------------------

# Load environment config (three-tier: defaults / user / project)
# shellcheck disable=SC1091  # resolved relative to this script location at runtime
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/env.sh"
load_env

# Load semantic UI helpers (colors, output functions)
# shellcheck disable=SC1091  # resolved relative to this script location at runtime
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/ui.sh"

# Load checkpoint parser / storage helpers
# shellcheck disable=SC1091  # resolved relative to this script location at runtime
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/checkpoint.sh"

# Load paused-operation state-file helpers (before sync/finish-state, which delegate here)
# shellcheck disable=SC1091  # resolved relative to this script location at runtime
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/state-file.sh"

# Load diff-sync sync helpers
# shellcheck disable=SC1091  # resolved relative to this script location at runtime
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/sync.sh"

# Load feature/base sync command flow
# shellcheck disable=SC1091  # resolved relative to this script location at runtime
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/sync-command.sh"

# Load finish-state helpers
# shellcheck disable=SC1091  # resolved relative to this script location at runtime
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/finish-state.sh"

# Load patch-id helpers
# shellcheck disable=SC1091  # resolved relative to this script location at runtime
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/patch-id.sh"

# Load local annotation helpers
# shellcheck disable=SC1091  # resolved relative to this script location at runtime
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/annotations.sh"

# Load local marker guard helpers
# shellcheck disable=SC1091  # resolved relative to this script location at runtime
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/guard.sh"

# Load git hook installer helpers
# shellcheck disable=SC1091  # resolved relative to this script location at runtime
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/hook-installer.sh"

# Load diff-sync check pass helpers
# shellcheck disable=SC1091  # resolved relative to this script location at runtime
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/check.sh"

# Load worktree lifecycle helpers
# shellcheck disable=SC1091  # resolved relative to this script location at runtime
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/worktree.sh"

# Load local patch sidecar helpers
# shellcheck disable=SC1091  # resolved relative to this script location at runtime
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/patches.sh"

# Load managed AGENTS.local.md block helpers
# shellcheck disable=SC1091  # resolved relative to this script location at runtime
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/agents-block.sh"

# Resolve absolute paths
abs_path() {
  local path="$1"

  # If already absolute (Unix or Windows drive path), return as-is.
  if [[ "$path" = /* || "$path" =~ ^[A-Za-z]:[\\/] ]]; then
    echo "$path"
    return
  fi

  # Prefer realpath when available.
  if command -v realpath >/dev/null 2>&1; then
    realpath "$path"
    return
  fi

  # Prefer readlink -f on platforms that support it (Linux, Git Bash).
  if command -v readlink >/dev/null 2>&1 && readlink -f / >/dev/null 2>&1; then
    readlink -f "$path"
    return
  fi

  # Fallback: use POSIX shell only.
  local cwd
  cwd="$(pwd)"
  local dir
  dir="$(dirname "$path")"
  local base
  base="$(basename "$path")"
  if [[ -d "$dir" ]]; then
    cd "$dir"
    printf '%s/%s\n' "$(pwd)" "$base"
    cd "$cwd"
    return
  fi

  # If directory does not exist, resolve parent and append basename.
  cd "$dir" >/dev/null 2>&1 || return 1
  printf '%s/%s\n' "$(pwd)" "$base"
  cd "$cwd"
}

# Resolve a path to absolute canonical form, tolerating components that do
# not exist yet (worktree targets are usually created by `git worktree add`).
abs_path_m() {
  local path="$1"
  if [[ "$path" != /* ]]; then
    path="$PWD/$path"
  fi
  if command -v realpath >/dev/null 2>&1; then
    realpath -m "$path"
    return
  fi
  if command -v readlink >/dev/null 2>&1 && readlink -m / >/dev/null 2>&1; then
    readlink -m "$path"
    return
  fi
  printf '%s\n' "$path"
}

# Expand a leading ~ or ~/ in a configured path to $HOME.
expand_tilde() {
  local path="$1"
  # shellcheck disable=SC2088  # tildes are matched literally here and expanded manually below
  if [[ "$path" == "~" ]]; then
    printf '%s\n' "$HOME"
  elif [[ "$path" == "~/"* ]]; then
    printf '%s/%s\n' "$HOME" "${path#"~/"}"
  else
    printf '%s\n' "$path"
  fi
}

# Print the worktree toplevel (absolute). The single
# `git rev-parse --show-toplevel` oracle for toolkit code — every
# filesystem access and git pathspec anchors here. Returns 1 outside a
# worktree.
repo_root() {
  git rev-parse --show-toplevel 2>/dev/null || return 1
}

# Print the worktree toplevel, else $PWD. For read-only checks that must
# tolerate a missing toplevel (doctor scans).
repo_root_or_pwd() {
  repo_root || printf '%s\n' "$PWD"
}

# Print the unmerged paths in the index, one per line, toplevel-relative,
# sorted and deduplicated. The single "which paths are conflicted" oracle;
# runs from the toplevel so the whole index is enumerated from any cwd.
# Stderr is propagated and a failed enumeration returns non-zero — an
# error must not look like an empty conflict set.
conflicted_paths() {
  local root
  root="$(repo_root)" || return 1
  git -C "$root" ls-files -u | cut -f2- | sort -u
}

# Return 0 iff local branch <name> exists. The single branch-existence
# oracle; <name> is a short branch name, not a full ref.
branch_exists() {
  git show-ref --verify --quiet "refs/heads/$1"
}

# Switch the invoking checkout to <branch> when it holds a different
# branch, then verify the held branch. A same-branch switch is skipped —
# it fails under an unmerged index. On checkout failure the error names
# the holding worktree when one resolves, else git's refusal reason.
# Returns 1 without mutating anything.
checkout_branch_verified() {
  local target="$1"
  [[ "$(current_branch)" == "$target" ]] && return 0
  local co_err held
  if ! co_err="$(git checkout "$target" 2>&1)"; then
    held="$(worktree_find_for_branch "$target" 2>/dev/null || true)"
    if [[ -n "$held" ]]; then
      ui_error "Cannot checkout '$target': it is checked out in worktree '$held'."
      ui_info  "Run this command from that worktree, or detach '$target' there first."
    else
      ui_error "Cannot checkout '$target': $co_err"
    fi
    return 1
  fi
  if [[ "$(current_branch)" != "$target" ]]; then
    ui_error "Checkout did not land on '$target'."
    return 1
  fi
}

# Return 0 iff object <rev>:<path> exists. An empty <rev> probes the
# staged index (":<path>").
rev_path_exists() {
  git cat-file -e "$1:$2" 2>/dev/null || return 1
}

# Write the <rev>:<path> blob to file <out>. Git's stderr is suppressed —
# a missing or unreadable object surfaces only as return 1. An empty
# <rev> reads the staged blob (":<path>").
rev_blob_to() {
  git show "$1:$2" > "$3" 2>/dev/null || return 1
}

# Print every local branch name ending with LOCAL_SUFFIX (short names,
# sorted). The single `git for-each-ref` glob oracle for shadow
# enumeration.
local_branch_refs() {
  git for-each-ref --format='%(refname:short)' "refs/heads/**/*${LOCAL_SUFFIX}" | sort
}

# Print every public branch name having a <name><LOCAL_SUFFIX>
# counterpart, sorted (derived from local_branch_refs + branch_exists).
# The local base pair is included; callers that exclude it filter by
# name.
paired_public_branches() {
  local ref name
  while IFS= read -r ref; do
    [[ -z "$ref" ]] && continue
    name="${ref%${LOCAL_SUFFIX}}"
    branch_exists "$name" || continue
    printf '%s\n' "$name"
  done < <(local_branch_refs)
}

# Print the recorded shadow-parent (the parent's public branch name) for
# <local_branch>, empty when unset. Reads
# branch.<local_branch>.shadow-parent — the only provenance store.
stack_parent_for() {
  git config --get "branch.$1.shadow-parent" 2>/dev/null || true
}

# _stack_resolve <local_branch> [<pending_parent_public>]
# Core shadow-parent chain walk. Prints the effective local base: the
# first live parent pair's @local, else the base pair's @local. A parent
# pair is live only when both <parent> and <parent><LOCAL_SUFFIX> exist;
# a dead or half-dead link terminates the walk (never walked past to a
# grandparent), as does a base-valued or unset shadow-parent.
# With <pending_parent_public>, <local_branch>'s stored link is replaced
# by that value and <local_branch>'s own pair counts as live — validating
# a link for a pair that may not exist yet.
# Fails (return 1, error naming the chain) on a cycle or live-link
# depth > 8.
_stack_resolve() {
  local local_branch="$1"
  local pending="${2-}"
  local pending_active=$(( $# >= 2 ))
  local base_local="${PUBLIC_BASE_BRANCH}${LOCAL_SUFFIX}"
  local self_public="${local_branch%${LOCAL_SUFFIX}}"

  local current="$local_branch" parent_public parent_local
  local immediate_parent_local="" depth=0
  local -A seen=()
  local chain="$local_branch"
  while :; do
    seen[$current]=1
    if (( pending_active )); then
      parent_public="$pending"
      pending_active=0
    else
      parent_public="$(stack_parent_for "$current")"
    fi
    # Unset or base-valued shadow-parent: terminal, counts no link.
    [[ -z "$parent_public" || "$parent_public" == "$PUBLIC_BASE_BRANCH" ]] && break
    parent_local="${parent_public}${LOCAL_SUFFIX}"
    # Dead or half-dead link: dangling — stop, effective base is the base
    # pair unless a live immediate parent was already recorded. In
    # pending mode the validated node counts as live so a stored link
    # pointing back at it surfaces as a cycle.
    if [[ "$parent_public" != "$self_public" || $# -lt 2 ]]; then
      if ! branch_exists "$parent_public" || ! branch_exists "$parent_local"; then
        break
      fi
    fi
    [[ -z "$immediate_parent_local" ]] && immediate_parent_local="$parent_local"
    depth=$((depth + 1))
    if (( depth > 8 )); then
      ui_error "Stack depth exceeds 8 following shadow-parent chain: $chain -> $parent_local"
      return 1
    fi
    current="$parent_local"
    chain="$chain -> $current"
    if [[ -n "${seen[$current]:-}" ]]; then
      ui_error "shadow-parent cycle: $chain"
      return 1
    fi
  done

  _STACK_DEPTH=$depth
  printf '%s\n' "${immediate_parent_local:-$base_local}"
}

# Print <local_branch>'s effective local base (the chain walk). The base
# pair itself always resolves to itself. Fails naming the chain on a
# cycle or depth > 8; mutating callers must abort before mutation,
# read-only consumers resolve the failure to the base pair (V295).
stack_local_base() {
  local local_branch="$1"
  if [[ "$local_branch" == "${PUBLIC_BASE_BRANCH}${LOCAL_SUFFIX}" ]]; then
    printf '%s\n' "${PUBLIC_BASE_BRANCH}${LOCAL_SUFFIX}"
    return 0
  fi
  _stack_resolve "$local_branch"
}

# Validate a pending shadow-parent link: with <local_branch>'s parent set
# to <parent_public>, return 0 when the resulting chain is acyclic and
# within depth, 1 naming the leg otherwise. <local_branch>'s pair counts
# as live — validates links for pairs not yet created (feature start)
# and rewrites on live pairs (feature reparent).
stack_validate_edge() {
  _stack_resolve "$1" "$2" >/dev/null
}

# Print the number of live shadow-parent links from <local_branch> up to
# <target_local> when the target lies on its chain, nothing otherwise.
# Dead links and cycles terminate the walk; bounded by the depth cap.
_stack_links_to() {
  local current="$1" target="$2" n=0 guard=0
  while (( guard++ <= 16 )); do
    [[ "$current" == "$target" ]] && { printf '%s\n' "$n"; return 0; }
    local parent_public parent_local
    parent_public="$(stack_parent_for "$current")"
    [[ -z "$parent_public" || "$parent_public" == "$PUBLIC_BASE_BRANCH" ]] && break
    parent_local="${parent_public}${LOCAL_SUFFIX}"
    branch_exists "$parent_public" && branch_exists "$parent_local" || break
    current="$parent_local"
    n=$((n + 1))
  done
  return 1
}

# Normalize the workspace path from config
resolve_workspace_dir() {
  if [[ "$WORKSPACE_DIR" = /* ]]; then
    printf '%s\n' "$WORKSPACE_DIR"
  else
    abs_path "$TOOLKIT_ROOT/$WORKSPACE_DIR"
  fi
}

# Resolve project relative path to absolute
resolve_project_path() {
  local project_arg="$1"

  if [[ -z "$project_arg" || "$project_arg" = "." ]]; then
    printf '%s\n' "$PWD"
    return
  fi

  local workspace
  workspace="$(resolve_workspace_dir)"

  if [[ "$project_arg" = /* ]]; then
    printf '%s\n' "$(abs_path "$project_arg")"
  else
    printf '%s\n' "$(abs_path "$workspace/$project_arg")"
  fi
}

# Verify the target directory exists and is a Git repository
enter_project() {
  local project_arg="$1"
  local project_path
  project_path="$(resolve_project_path "$project_arg")"

  if [[ ! -d "$project_path" ]]; then
    echo "❌ Project directory not found: $project_path" >&2
    exit 1
  fi

  cd "$project_path"

  if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    echo "❌ Not a Git repository: $project_path" >&2
    exit 1
  fi
}

# Get currently checked-out Git branch name
current_branch() {
  git branch --show-current
}

# Branch suffix transform: strip or ensure LOCAL_SUFFIX.
_branch_transform() {
  local branch="$1"
  local mode="$2"

  if [[ "$mode" == "strip" ]]; then
    if [[ "$branch" =~ ${LOCAL_SUFFIX}$ ]]; then
      printf '%s\n' "${branch%"$LOCAL_SUFFIX"}"
    else
      printf '%s\n' "$branch"
    fi
  elif [[ "$mode" == "ensure" ]]; then
    if [[ "$branch" =~ ${LOCAL_SUFFIX}$ ]]; then
      printf '%s\n' "$branch"
    else
      printf '%s\n' "${branch}${LOCAL_SUFFIX}"
    fi
  else
    echo "_branch_transform: unknown mode '$mode'" >&2
    return 1
  fi
}

# Convert local branch name into public counterpart (strip suffix)
public_branch_from_any() {
  _branch_transform "$1" strip
}

# Convert any branch to its local shadow variant (add suffix if missing)
local_branch_from_any() {
  _branch_transform "$1" ensure
}

# Abort unless the current branch ends with LOCAL_SUFFIX. An optional
# label names the command in the refusal message (default "This command").
require_local_branch() {
  local label="${1:-This command}"
  local branch
  branch="$(current_branch)"
  if [[ -z "$branch" ]]; then
    ui_error "Unable to determine current branch."
    exit 1
  fi
  if [[ ! "$branch" =~ ${LOCAL_SUFFIX}$ ]]; then
    ui_error "$label must be run from a branch ending with '${LOCAL_SUFFIX}'."
    exit 1
  fi
}

# Print the name of an in-progress native Git operation — cherry-pick,
# merge, rebase, or revert — and return 0; return 1 when none exists.
# The single probe set behind require_no_in_progress_git_op, also usable
# by callers that need a non-exiting check (doctor --fix refusals).
in_progress_git_op() {
  local cherry_pick_head_file merge_head_file rebase_merge_dir rebase_apply_dir revert_head_file
  cherry_pick_head_file="$(git rev-parse --git-path CHERRY_PICK_HEAD)"
  merge_head_file="$(git rev-parse --git-path MERGE_HEAD)"
  rebase_merge_dir="$(git rev-parse --git-path rebase-merge)"
  rebase_apply_dir="$(git rev-parse --git-path rebase-apply)"
  revert_head_file="$(git rev-parse --git-path REVERT_HEAD)"

  if [[ -f "$cherry_pick_head_file" ]]; then
    printf 'cherry-pick\n'
    return 0
  fi

  if [[ -f "$merge_head_file" ]]; then
    printf 'merge\n'
    return 0
  fi

  if [[ -d "$rebase_merge_dir" || -d "$rebase_apply_dir" ]]; then
    printf 'rebase\n'
    return 0
  fi

  if [[ -f "$revert_head_file" ]]; then
    printf 'revert\n'
    return 0
  fi

  return 1
}

# Abort when a cherry-pick, merge, rebase, or revert is in progress; the
# state is named in the refusal. Used by ensure_clean_repo and by command
# leaves that tolerate a dirty tree but not a mid-operation repo.
require_no_in_progress_git_op() {
  local op
  if op="$(in_progress_git_op)"; then
    ui_error "A $op is still in progress."
    exit 1
  fi
}

# Return 0 iff the index differs from HEAD. The index is repo-global, so
# no toplevel anchor is needed.
index_dirty() {
  ! git diff --cached --quiet
}

# Ensure repo is in a clean state (no ongoing rebase/merge/cherry-pick, no dirty tree)
ensure_clean_repo() {
  require_no_in_progress_git_op

  # The two detect_hook_file-resolved managed hook paths never count as
  # gate-blocking dirt (unconditional - install-hooks runs in a
  # subprocess of the op, so no in-op signal could reach the gate).
  # patches_classify_path still classifies them honestly, so status
  # reports their dirt; worktree_is_dirty stays non-exempt.
  local gate_root pc_rel pp_rel
  gate_root="$(repo_root 2>/dev/null)" || gate_root=""
  pc_rel="$(detect_hook_file pre-commit 2>/dev/null)"
  pp_rel="$(detect_hook_file pre-push 2>/dev/null)"
  if [[ -n "$gate_root" ]]; then
    pc_rel="${pc_rel#$gate_root/}"
    pp_rel="${pp_rel#$gate_root/}"
  else
    pc_rel=""; pp_rel=""
  fi
  if ! patches_overlay_clean "$pc_rel" "$pp_rel"; then
    if index_dirty; then
      ui_error "Working tree contains staged but uncommitted changes."
    else
      ui_error "Working tree contains uncommitted changes."
    fi
    ui_info  "Refresh local patches with 'git shadow local add' or resolve the changes below."
    if ! patches_dirty_table >&2; then
      ui_error "Unable to enumerate working tree status."
    fi
    exit 1
  fi
}

# Exit 0 when the installed git version is >= <major>.<minor>; unparseable
# versions compare as too old.
git_version_at_least() {
  local want_major="$1" want_minor="$2"
  local ver major minor
  ver="$(git --version 2>/dev/null | sed -n 's/^git version \([0-9][0-9]*\)\.\([0-9][0-9]*\).*/\1 \2/p')"
  set -- $ver
  major="${1:-}"
  minor="${2:-}"
  if [[ -z "$major" || -z "$minor" ]]; then
    return 1
  fi
  if (( major > want_major )); then
    return 0
  fi
  if (( major < want_major )); then
    return 1
  fi
  if (( minor >= want_minor )); then
    return 0
  fi
  return 1
}

# Detect the location of the Git hooks file according to core.hooksPath
# containment rules: an in-worktree hooksPath (canonicalized inside a
# registered worktree toplevel) is honored as the install and detection
# target; an out-of-repo hooksPath is ignored and the hook path resolves
# to <git-common-dir>/hooks/<name>. `.husky/_` maps to `.husky/<name>`
# per the raw-value husky convention. Never use `git rev-parse
# --git-path` here - it resolves through core.hooksPath itself.
detect_hook_file() {
  local hook_name="${1:-pre-commit}"
  local hooks_path

  hooks_path="$(git config --get core.hooksPath || true)"
  hooks_path="${hooks_path%/}"

  # hooks/ is shared across worktrees; --git-common-dir resolves to the
  # common git dir even inside a linked worktree, where .git is a file.
  local common_dir fallback
  common_dir="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || common_dir=""
  if [[ -n "$common_dir" ]]; then
    fallback="$common_dir/hooks/$hook_name"
  else
    fallback=".git/hooks/$hook_name"
  fi

  if [[ -z "$hooks_path" ]]; then
    printf '%s\n' "$fallback"
    return
  fi

  # Husky uses .husky/_ as internal hooksPath, but project hooks live in
  # .husky/ - the raw-value husky convention key.
  if [[ "$hooks_path" == ".husky/_" ]]; then
    local husky_top
    husky_top="$(git rev-parse --show-toplevel 2>/dev/null)" || husky_top=""
    if [[ -n "$husky_top" ]]; then
      printf '%s\n' "$husky_top/.husky/$hook_name"
    else
      printf '%s\n' ".husky/$hook_name"
    fi
    return
  fi

  # A relative hooksPath anchors at the invoking worktree's toplevel
  # (git's own anchoring), never at cwd, so an install invoked from a
  # subdirectory lands in the same place.
  local toplevel anchored canon
  toplevel="$(git rev-parse --show-toplevel 2>/dev/null)" || toplevel=""
  if [[ "$hooks_path" != /* ]]; then
    if [[ -n "$toplevel" ]]; then
      anchored="$toplevel/$hooks_path"
    else
      anchored="$PWD/$hooks_path"
    fi
  else
    anchored="$hooks_path"
  fi
  canon="$(abs_path_m "$anchored")"

  # Honor the hooksPath iff it canonicalizes inside a registered
  # worktree toplevel. Raw records may be gitdirs under
  # --separate-git-dir/submodule layouts, so each record resolves
  # through worktree_record_toplevel before comparison. A symlinked
  # in-repo dir escaping the toplevel fails canonical containment and
  # is therefore not honored.
  local honored=1 rec wt_top canon_top
  while IFS= read -r rec; do
    [[ -z "$rec" ]] && continue
    wt_top="$(worktree_record_toplevel "$rec")"
    canon_top="$(abs_path_m "$wt_top")"
    if [[ "$canon" == "$canon_top" || "$canon" == "$canon_top"/* ]]; then
      honored=0
      break
    fi
  done < <(worktree_records 2>/dev/null | cut -f1)

  if [[ "$honored" -eq 0 ]]; then
    printf '%s\n' "$canon/$hook_name"
  else
    printf '%s\n' "$fallback"
  fi
}

# Normalize tool-generated commit text to printable ASCII (0x20-0x7E plus
# newline and tab). Bytes outside the set are dropped; multibyte UTF-8
# sequences vanish whole because all their bytes are >= 0x80.
# Single normalization oracle - call sites must not re-roll sed/tr.
commit_text_ascii() {
  LC_ALL=C tr -dc '\011\012\040-\176'
}

# Normalize a tool-composed subject for memory-class safety: when the subject
# begins with the configured SHADOW_COMMIT_PREFIX (byte-prefix match), the
# prefix passes verbatim and the tail is normalized; otherwise the whole
# subject is normalized. Subject normalization additionally drops newline and
# tab - a subject is single-line.
commit_subject_ascii() {
  local subject="$1"
  local prefix="${SHADOW_COMMIT_PREFIX:-}"
  local tail
  if [[ -n "$prefix" && "${subject:0:${#prefix}}" == "$prefix" ]]; then
    tail="${subject:${#prefix}}"
    tail="$(printf '%s' "$tail" | commit_text_ascii | tr -d '\012\011')"
    printf '%s%s' "$prefix" "$tail"
  else
    printf '%s' "$subject" | commit_text_ascii | tr -d '\012\011'
  fi
}
