#!/usr/bin/env bash

# -------------------------------------------------------------------
# Library: sync.sh
# Purpose: shared helpers for diff-sync apply/continue/abort/recover.
# -------------------------------------------------------------------

SYNC_STATE_FILE_NAME="git-shadow-sync"

# The sync state file lives in the common .git dir so a paused sync is
# visible from every worktree.
sync_state_file() {
  state_file "$SYNC_STATE_FILE_NAME"
}

sync_has_conflicts() {
  # Fail closed: a failed enumeration reports conflicts, never "clean".
  conflicted_paths >/dev/null || return 0
  [[ -n "$(conflicted_paths)" ]]
}

# Create a well-formed sync commit from a staged net diff.
#
# Arguments:
#   <local_branch>  name of the local branch receiving the sync
#   <public_branch> name of the public branch the diff came from
#   <start_sha>     start of the public diff range
#   <end_sha>       end of the public diff range
#   [source_branch] optional feature branch that produced the diff (for feature finish)
#
# The caller must stage the diff before calling. This function only runs
# `git commit` with a [SYNC] subject and a body describing the provenance.
sync_commit() {
  local local_branch="$1"
  local public_branch="$2"
  local start_sha="$3"
  local end_sha="$4"
  local source_branch="${5:-}"

  local short_start short_end
  short_start="$(git rev-parse --short "$start_sha")"
  short_end="$(git rev-parse --short "$end_sha")"

  local subject
  subject="[SYNC] $(commit_subject_ascii "$local_branch"): net diff from $(commit_subject_ascii "$public_branch") ($short_start..$short_end)"

  local -a body_args=()
  body_args+=(-m "Source: $(printf '%s' "$public_branch" | commit_text_ascii)")
  body_args+=(-m "Range: $start_sha..$end_sha")

  if [[ -n "$source_branch" ]]; then
    body_args+=(-m "Finished feature: $(printf '%s' "$source_branch" | commit_text_ascii)")
  fi

  local pids
  pids="$(sync_patch_ids "$start_sha" "$end_sha" | tr '\n' ' ' | sed 's/ $//')"
  if [[ -n "$pids" ]]; then
    body_args+=(-m "Patch-ids: $pids")
  fi

  local synced
  synced="$(git log --format='- %h %s - %an' --no-color "${start_sha}..${end_sha}" 2>/dev/null | commit_text_ascii)"
  if [[ -n "$synced" ]]; then
    body_args+=(-m "$(printf 'Synced commits:\n%s' "$synced")")
  fi

  env GIT_SHADOW=1 git commit --quiet -m "$subject" "${body_args[@]}"
}

# Print the patch-ids of the public commits in start..end, one per line.
sync_patch_ids() {
  local start="$1"
  local end="$2"
  local revlist
  if ! revlist="$(git rev-list --reverse "${start}..${end}" 2>/dev/null)"; then
    ui_error "sync_patch_ids: cannot list commits from $start to $end"
    return 1
  fi
  if [[ -n "$revlist" ]]; then
    patch_ids_for $revlist
  fi
}

# Stage every change, keeping the ignored project config out of the index.
#
# `git add -A -- . ':(exclude).git-shadow.env'` is not safe: git treats an
# `:(exclude)` pathspec that names an ignored path as explicitly specified,
# warns "The following paths are ignored", and exits 1 (observed on git
# 2.55.0). Stage everything, then unstage the env file instead.
sync_stage_all() {
  local root
  root="$(repo_root)"
  git -C "$root" add -A -- .
  git -C "$root" reset -q -- .git-shadow.env 2>/dev/null || true

  # Unstage registered-worktree toplevels strictly nested under the
  # invoking toplevel (V287): a manually-added in-repo worktree bypasses
  # worktree_add's info/exclude write and would otherwise commit as a
  # 160000 gitlink. The invoking toplevel itself and out-of-repo paths
  # are skipped — unstaging "." would drop the whole net diff.
  local wt_path rel
  while IFS=$'\t' read -r wt_path _; do
    [[ -n "$wt_path" ]] || continue
    rel="$(realpath -m --relative-to="$root" "$wt_path" 2>/dev/null)" || continue
    [[ "$rel" == "." || "$rel" == ../* || "$rel" == /* || -z "$rel" ]] && continue
    if git -C "$root" diff --cached --quiet -- ":(literal)$rel"; then
      continue
    fi
    ui_warn "Unstaged swept worktree directory: $rel"
    git -C "$root" reset -q -- ":(literal)$rel" 2>/dev/null || true
  done < <(worktree_records)
}

# Apply the net diff from start..end to the current working tree using a
# 3-way merge. Returns the same exit code as git apply.
sync_apply_range() {
  local start="$1"
  local end="$2"
  local root
  root="$(repo_root)"
  git -C "$root" diff --binary --full-index "$start".."$end" | git -C "$root" apply --3way
}

# Apply the net diff from start..end, stage the changes (excluding
# .git-shadow.env), and create a [SYNC] commit when the tree changed.
#
# Prints the collected patch-ids (space-separated) on stdout before attempting
# the apply, so callers can save them to sync state when the apply conflicts.
#
# Returns 0 on success and 1 on conflict; the caller decides whether to save
# sync state, reset, or abort.
sync_apply_and_commit() {
  local local_branch="$1"
  local public_branch="$2"
  local start_sha="$3"
  local end_sha="$4"
  local source_branch="${5:-}"

  # Collect and print patch-ids first (V80).
  local pids
  pids="$(sync_patch_ids "$start_sha" "$end_sha" | tr '\n' ' ' | sed 's/ $//')"
  if [[ -n "$pids" ]]; then
    printf '%s\n' "$pids"
  fi

  # Apply net diff to the current working tree.
  if ! sync_apply_range "$start_sha" "$end_sha"; then
    return 1
  fi

  sync_stage_all

  if index_dirty; then
    sync_commit "$local_branch" "$public_branch" "$start_sha" "$end_sha" "$source_branch"
  fi
}

# Re-anchor local annotation sidecars, commit any updates as a [MEMORY] commit,
# and create a [CHECKPOINT].
#
# Usage: sync_reanchor_and_checkpoint <local_branch> <public_head> [--local <sha>] [pids...]
#
# --local overrides the SHA recorded in the checkpoint's local: field —
# used by stacked finish to preserve the effective base pair's pre-finish
# cp_local so its unpublished backlog is not swallowed.
#
# The current checkout must be <local_branch> (V81). Prints the new checkpoint
# SHA on stdout.
sync_reanchor_and_checkpoint() {
  local local_branch="$1"
  local public_head="$2"
  shift 2

  local local_override=""
  if [[ "${1:-}" == "--local" ]]; then
    if [[ $# -lt 2 || -z "$2" ]]; then
      ui_error "sync_reanchor_and_checkpoint: --local requires a SHA."
      return 1
    fi
    local_override="$2"
    shift 2
  fi

  local current_branch
  current_branch="$(current_branch)"
  if [[ "$current_branch" != "$local_branch" ]]; then
    ui_error "sync_reanchor_and_checkpoint requires checkout on '$local_branch' (current: '$current_branch')."
    return 1
  fi

  # Re-anchor local annotation sidecars to the updated source.
  annotations_reanchor_all_commit

  local new_local_head
  if [[ -n "$local_override" ]]; then
    new_local_head="$local_override"
  else
    new_local_head="$(git rev-parse "$local_branch")"
  fi
  checkpoint_create "$public_head" "$new_local_head" "$@"
}

# Try to find a new ancestor in the rewritten public history.
# Arguments: <end_public_sha> <pids_file>
# Prints the matching commit SHA, or returns 1 if none found.
sync_recover_ancestor() {
  local end_public="$1"
  local pids_file="$2"
  while IFS= read -r sha; do
    local pid
    pid="$(patch_id_for "$sha")"
    if [[ -n "$pid" ]] && grep -qxF "$pid" "$pids_file" 2>/dev/null; then
      printf '%s\n' "$sha"
      return 0
    fi
  done < <(git rev-list "$end_public")
  return 1
}

# Write the sync state file. Arguments are `key=value` pairs forwarded
# verbatim to state_save; the key set is named at the call site.
sync_save_state() {
  state_save "$(sync_state_file)" "$@"
}

# Load the sync state file into SYNC_* shell variables.
sync_load_state() {
  state_load "$(sync_state_file)" SYNC
}

sync_clear_state() {
  state_clear "$(sync_state_file)"
}
