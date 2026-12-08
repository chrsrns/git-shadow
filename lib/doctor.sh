#!/usr/bin/env bash
# -------------------------------------------------------------------
# Library: doctor.sh
# Purpose: read-only diagnostic checks for `git shadow doctor`.
#
# Each check emits one terse line. doctor_run prints the total number of
# warnings/errors to stdout and always returns 0; the caller exits 1 when
# DOCTOR_WARNINGS is non-zero (V101).
# -------------------------------------------------------------------

DOCTOR_WARNINGS=0
DOCTOR_FAILED_CHECKS=()

_doctor_tally() {
  "$@" || { DOCTOR_WARNINGS=$((DOCTOR_WARNINGS + 1)); DOCTOR_FAILED_CHECKS+=("$1"); }
}

# Installed-version vs repo-version skew. Runs only when the current repo is
# the git-shadow toolkit repo (bin/git-shadow, commands/version.sh and VERSION
# at the toplevel); skipped otherwise (V96).
doctor_version_check() {
  local toplevel
  toplevel="$(repo_root || true)"
  if [[ -z "$toplevel" || ! -f "$toplevel/bin/git-shadow" \
     || ! -f "$toplevel/commands/version.sh" || ! -f "$toplevel/VERSION" ]]; then
    ui_info "version: skipped (not the git-shadow toolkit repo)"
    return 0
  fi

  local repo_version installed_version
  repo_version="$(cat "$toplevel/VERSION" 2>/dev/null || true)"
  installed_version="$(git shadow version 2>/dev/null || true)"
  if [[ -z "$installed_version" && -f "$HOME/.local/share/git-shadow/VERSION" ]]; then
    installed_version="$(cat "$HOME/.local/share/git-shadow/VERSION" 2>/dev/null || true)"
  fi

  if [[ -z "$repo_version" || -z "$installed_version" ]]; then
    ui_warn "version: unable to detect installed or repo version"
    return 1
  fi
  if [[ "$installed_version" != "$repo_version" ]]; then
    ui_warn "version: installed '$installed_version' differs from repo '$repo_version'"
    return 1
  fi
  ui_ok "version: $repo_version"
  return 0
}

# Report .git/git-shadow-sync and .git/git-shadow-finish state files, naming
# the mode/branches and the exact --continue / --abort commands.
doctor_state_check() {
  local found=0
  local sync_file finish_file
  sync_file="$(sync_state_file)"
  finish_file="$(finish_state_file)"

  if state_active "$sync_file"; then
    local mode="" pub="" loc=""
    if sync_load_state; then
      mode="${SYNC_MODE:-?}"
      pub="${SYNC_PUBLIC_BRANCH:-?}"
      loc="${SYNC_LOCAL_BRANCH:-?}"
    fi
    ui_warn "state: sync in progress ($sync_file, mode=${mode:-?}, $loc <- $pub); resume with 'git shadow ${mode:-feature} sync --continue' or abort with 'git shadow ${mode:-feature} sync --abort'"
    found=1
  fi
  if state_active "$finish_file"; then
    local phase="" local_base=""
    if finish_load_state; then
      phase="${FINISH_PHASE:-?}"
      local_base="${FINISH_LOCAL_BASE:-?}"
    fi
    ui_warn "state: finish in progress ($finish_file, phase=${phase:-?}, base=${local_base:-?}); resume with 'git shadow feature finish --continue' or abort with 'git shadow feature finish --abort'"
    found=1
  fi
  if [[ $found -eq 0 ]]; then
    ui_ok "state: no sync or finish in progress"
    return 0
  fi
  return 1
}

# Print the latest checkpoint public/local SHAs and the publishable /
# public-ahead / diverged counts for a single @local branch (V97).
doctor_checkpoint_summary() {
  local local_branch="$1"
  local public_branch
  public_branch="$(public_branch_from_any "$local_branch")"

  local cp
  cp="$(checkpoint_latest "$local_branch")"
  if [[ -z "$cp" ]]; then
    ui_warn "checkpoints: '$local_branch' has no [CHECKPOINT]"
    return 1
  fi

  local cp_public cp_local
  read -r cp_public cp_local <<< "$(checkpoint_parse "$cp")"

  if ! branch_exists "$public_branch"; then
    ui_warn "checkpoints: '$local_branch' public:${cp_public:0:7} local:${cp_local:0:7} — public branch '$public_branch' missing"
    return 1
  fi

  local public_head local_head publishable=0 public_ahead=0 diverged=false
  public_head="$(git rev-parse "$public_branch")"
  local_head="$(git rev-parse "$local_branch")"

  if ! publishable="$(check_publishable_count "$local_branch" "$cp_local" 2>/dev/null)"; then
    publishable=0
  fi

  if [[ "$cp_public" != "$public_head" ]]; then
    if git merge-base --is-ancestor "$cp_public" "$public_head"; then
      public_ahead="$(git rev-list --count "${cp_public}..${public_head}")"
    else
      public_ahead="?"
    fi
  fi

  if ! check_tree_matches "$public_head" "$local_head" 2>/dev/null; then
    diverged=true
  fi

  ui_ok "checkpoints: $local_branch public:${cp_public:0:7} local:${cp_local:0:7} publishable:$publishable public-ahead:$public_ahead diverged:$diverged"
  return 0
}

# Verify the pre-commit and pre-push hooks exist, contain the git-shadow
# marker block (V98), and match a fresh render (V155).
doctor_hooks_check() {
  local issues=0 pc pp
  pc="$(detect_hook_file pre-commit)"
  pp="$(detect_hook_file pre-push)"

  if [[ ! -f "$pc" ]]; then
    ui_warn "hooks: pre-commit hook missing ($pc)"
    issues=1
  elif ! grep -Fq "$HOOK_CHECK_MARKER" "$pc" 2>/dev/null; then
    ui_warn "hooks: pre-commit hook lacks git-shadow marker ($pc)"
    issues=1
  else
    local installed desired
    installed="$(hook_block_extract "$pc" "$HOOK_CHECK_MARKER")"
    desired="$(hook_block_fresh "$HOOK_CHECK_MARKER" "$(hook_pre_commit_content)")"
    if [[ "$installed" != "$desired" ]]; then
      ui_warn "hooks: pre-commit hook is stale ($pc). Run 'git shadow install-hooks' to refresh."
      issues=1
    fi
  fi

  if [[ ! -f "$pp" ]]; then
    ui_warn "hooks: pre-push hook missing ($pp)"
    issues=1
  elif ! grep -Fq "$HOOK_PRE_PUSH_MARKER" "$pp" 2>/dev/null; then
    ui_warn "hooks: pre-push hook lacks git-shadow marker ($pp)"
    issues=1
  else
    local installed desired
    installed="$(hook_block_extract "$pp" "$HOOK_PRE_PUSH_MARKER")"
    desired="$(hook_block_fresh "$HOOK_PRE_PUSH_MARKER" "$(hook_pre_push_content)")"
    if [[ "$installed" != "$desired" ]]; then
      ui_warn "hooks: pre-push hook is stale ($pp). Run 'git shadow install-hooks' to refresh."
      issues=1
    fi
  fi

  # Out-of-repo core.hooksPath checks: stale git-shadow blocks in the
  # shared file (report-only, --fix never touches out-of-repo files) and
  # inert managed hooks when no chaining dispatcher is in place.
  local hooks_path
  hooks_path="$(git config --get core.hooksPath || true)"
  hooks_path="${hooks_path%/}"
  # Husky raw-value key remaps to the project hooks dir, matching
  # detect_hook_file: a contained .husky is honored (live) and skips
  # below, while a symlinked escape fails containment and warns.
  [[ "$hooks_path" == ".husky/_" ]] && hooks_path=".husky"
  if [[ -n "$hooks_path" ]]; then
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

    # Skip when the hooksPath is honored in-worktree (hooks there are live).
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

    if [[ "$honored" -ne 0 ]]; then
      # Fallback-equality short-circuit: the fallback install target IS
      # the active hooks dir - hooks live, nothing to warn.
      local common_dir canon_fallback
      common_dir="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || common_dir=""
      canon_fallback="$(abs_path_m "$common_dir/hooks")"
      if [[ -n "$common_dir" && "$canon" != "$canon_fallback" ]]; then
        local hname active
        for hname in pre-commit pre-push; do
          active="$canon/$hname"
          if [[ -f "$active" ]] && { grep -qF "git-shadow pre-commit hook" "$active" 2>/dev/null || grep -qF "git-shadow pre-push hook" "$active" 2>/dev/null; }; then
            ui_warn "hooks: git-shadow hook block found in shared out-of-repo hooksPath file ($active) - the guards fire in every repository on this machine. Remove the block manually (from the marker line through the end of the block); --fix does not touch out-of-repo files."
            issues=1
          fi
          if [[ ! -x "$active" ]] || ! grep -q '^# git-shadow hook dispatcher' "$active" 2>/dev/null; then
            ui_warn "hooks: $hname is inert while out-of-repo core.hooksPath ($hooks_path) is active - copy contrib/hook-dispatcher.sh into the hooksPath directory as $hname to chain to repo-local hooks."
            issues=1
          fi
        done
      fi
    fi
  fi

  if [[ $issues -eq 0 ]]; then
    ui_ok "hooks: pre-commit and pre-push up to date"
  fi
  return $issues
}

# Report the managed-block state of AGENTS.local.md — missing, absent,
# stale, or malformed all warn (malformed stays report-only for --fix);
# a propagated render failure warns; current is clean. Resolved at
# repo_root_or_pwd like the other tolerant scans.
doctor_agents_check() {
  local toplevel target state
  toplevel="$(repo_root_or_pwd)"
  target="$toplevel/$AGENTS_LOCAL_FILE"

  if ! state="$(agents_block_state "$target")"; then
    ui_warn "agents: cannot render the managed block — 'git shadow agents sync' fails the same way"
    return 1
  fi
  case "$state" in
    current)
      ui_ok "agents: $AGENTS_LOCAL_FILE managed block is current"
      return 0
      ;;
    missing)
      ui_warn "agents: $AGENTS_LOCAL_FILE is missing — run 'git shadow agents sync'"
      ;;
    absent)
      ui_warn "agents: $AGENTS_LOCAL_FILE lacks the managed git-shadow block — run 'git shadow agents sync'"
      ;;
    stale)
      ui_warn "agents: $AGENTS_LOCAL_FILE managed block is stale — run 'git shadow agents sync'"
      ;;
    malformed)
      ui_warn "agents: $AGENTS_LOCAL_FILE has malformed git-shadow markers — fix them manually"
      ;;
  esac
  return 1
}

# Doc-comment directives (C# XML doc / TypeScript triple-slash tags) that
# look like local `///` annotations but are regular documentation. Hardcoded
# so the false-positive scan stays stable and reviewable.
DOCTOR_DOC_DIRECTIVE_RE='^///[[:space:]]*<(reference|summary|remarks|param|returns|typeparam|exception|value|example|see|seealso|include|inheritdoc|permission)([[:space:]>]|$)'

# Warn when a `///` line in a public tree or the staged index matches a known
# doc-comment directive and its path is not covered by LOCAL_COMMENT_EXCLUDE.
# Local-annotation markers (`///` without a directive tag) never warn.
doctor_doc_directives_check() {
  local issues=0 ref

  # Public-branch trees: every public branch with an @local pair.
  while IFS= read -r ref; do
    [[ -z "$ref" ]] && continue
    _doctor_doc_directives_in_ref "$ref" "$ref" || issues=1
  done < <(paired_public_branches)

  # Staged index: only files staged since HEAD; committed @local content
  # legitimately carries `///` markers and must not warn.
  _doctor_doc_directives_staged || issues=1

  if [[ $issues -eq 0 ]]; then
    ui_ok "doc-directives: clean"
  fi
  return $issues
}

# Scan one tree ref (public branch head) for doc-comment directives.
_doctor_doc_directives_in_ref() {
  local label="$1"
  local ref="$2"
  local hits path line hit issues=0
  hits="$(git grep -I -n -E "$DOCTOR_DOC_DIRECTIVE_RE" "$ref" 2>/dev/null)" || return 0
  while IFS= read -r hit; do
    [[ -z "$hit" ]] && continue
    # git grep on a ref prints 'ref:path:line:content'; strip the ref prefix.
    hit="${hit#"$ref":}"
    path="${hit%%:*}"
    case "$path" in
      .git-shadow/annotations/* | .git-shadow/patches/*) continue ;;
    esac
    if annotations_triple_excluded "$path"; then
      continue
    fi
    line="${hit#*:}"
    line="${line%%:*}"
    ui_warn "doc-directives: '$label:$path' contains a /// doc-comment directive (line $line)"
    issues=1
  done <<< "$hits"
  return $issues
}

# Scan files staged since HEAD for doc-comment directives.
_doctor_doc_directives_staged() {
  local list
  list="$(git diff --cached --name-only --diff-filter=ACMRT -z 2>/dev/null || true)"
  [[ -z "$list" ]] && return 0
  local path issues=0
  while IFS= read -r -d '' path; do
    [[ -z "$path" ]] && continue
    case "$path" in
      .git-shadow/annotations/* | .git-shadow/patches/*) continue ;;
    esac
    if annotations_triple_excluded "$path"; then
      continue
    fi
    if git show ":$path" 2>/dev/null | grep -InE "$DOCTOR_DOC_DIRECTIVE_RE" >/dev/null; then
      ui_warn "doc-directives: staged '$path' contains a /// doc-comment directive"
      issues=1
    fi
  done < <(printf '%s' "$list")
  return $issues
}

# Run `git shadow check public <branch>` and report results (V99).
doctor_unpromoted_files() {
  local public_branch="$1"
  local out
  if out="$("$TOOLKIT_ROOT/bin/git-shadow" check public "$public_branch" 2>&1)"; then
    ui_ok "unpromoted: '$public_branch' clean"
    return 0
  fi
  ui_warn "unpromoted: 'check public $public_branch' failed"
  local line
  while IFS= read -r line; do
    [[ -n "$line" ]] && printf '  %s\n' "$line"
  done <<< "$out"
  return 1
}

# Warn on duplicate ^V<n>: / ^| T<n> | / ^| B<n> | row IDs in SPEC.md,
# and when the SPEC.md merge driver resolves to `union` — the driver that
# silently concatenates same-row edits. Driver resolution goes through
# `git check-attr` from the repo toplevel (wildcard patterns, attribute-list
# position, and .git/info/attributes included; comments excluded). Skipped
# entirely when SPEC.md is absent.
doctor_spec_integrity_check() {
  local toplevel driver
  toplevel="$(repo_root_or_pwd)"

  if [[ ! -f "$toplevel/SPEC.md" ]]; then
    ui_info "spec-integrity: skipped (no SPEC.md)"
    return 0
  fi

  local warned=0 dups id
  dups="$( {
    grep -oE '^V[0-9]+:' "$toplevel/SPEC.md" | tr -d ':'
    grep -oE '^\| [TB][0-9]+ \|' "$toplevel/SPEC.md" | tr -d '| '
  } | sort | uniq -d )"
  while IFS= read -r id; do
    if [[ -n "$id" ]]; then
      ui_warn "spec-integrity: duplicate ID '$id' in SPEC.md"
      warned=1
    fi
  done <<< "$dups"

  driver="$(git -C "$toplevel" check-attr merge -- SPEC.md 2>/dev/null)"
  driver="${driver##*: }"
  if [[ "$driver" == "union" ]]; then
    ui_warn "spec-integrity: SPEC.md merge driver resolves to 'union'"
    warned=1
  fi

  if [[ $warned -eq 1 ]]; then
    return 1
  fi
  ui_ok "spec-integrity: clean"
  return 0
}

# Warn when .git-shadow/annotations/ sidecars contain records marked
# '### orphan' — their ### search block could not be re-anchored, so the
# annotation is no longer applied to the source.
doctor_annotations_check() {
  local toplevel
  toplevel="$(repo_root_or_pwd)"
  local dir="$toplevel/.git-shadow/annotations"
  if [[ ! -d "$dir" ]]; then
    ui_info "annotations: no sidecars"
    return 0
  fi

  local orphans
  orphans="$(grep -rl '^### orphan$' "$dir" 2>/dev/null || true)"
  if [[ -n "$orphans" ]]; then
    local f
    while IFS= read -r f; do
      [[ -n "$f" ]] && ui_warn "annotations: orphan record(s) in '${f#"$toplevel"/}'"
    done <<< "$orphans"
    return 1
  fi
  ui_ok "annotations: no orphan records"
  return 0
}

# Warn on committed public-file drift between the public base and the local
# base that is not carried as a patch sidecar — such drift blocks every
# feature publish. The sidecar oracle is the base@local tree, not the
# working tree; base@local additions are exempt.
doctor_base_drift_check() {
  local public_base="${PUBLIC_BASE_BRANCH:-main}"
  local local_base="${public_base}${LOCAL_SUFFIX:-@local}"

  if ! branch_exists "$local_base"; then
    ui_info "base-drift: skipped (no '$local_base')"
    return 0
  fi

  local drifted issues=0 path
  drifted="$(cd "$(repo_root_or_pwd)" && check_base_tree_contained "$public_base" "$local_base")" \
    || issues=$?
  if [[ $issues -ne 0 && -z "$drifted" ]]; then
    ui_warn "base-drift: cannot compare trees '$public_base' and '$local_base'"
    return 1
  fi

  while IFS= read -r path; do
    [[ -z "$path" ]] && continue
    ui_warn "base-drift: '$path' differs between '$public_base' and '$local_base' without a patch sidecar"
  done < <(printf '%s\n' "$drifted")

  if [[ $issues -eq 0 ]]; then
    ui_ok "base-drift: clean"
  fi
  return $issues
}

# Warn when .git-shadow/patches/ sidecars cannot be applied to HEAD.
# The oracle is the committed HEAD content, not the working tree: an
# applied overlay is the normal state and must not warn.
# This flags orphan or stale local patches before a reapply tries to use them.
doctor_patches_check() {
  local output
  if ! output="$(patches_check 2>&1)"; then
    local sidecar reason
    while IFS=$'\t' read -r sidecar reason; do
      [[ -z "$sidecar" ]] && continue
      ui_warn "patches: orphan sidecar '$sidecar' ($reason)"
    done <<< "$output"
    return 1
  fi
  ui_ok "patches: no orphan sidecars"
  return 0
}

# Validate WORKTREE_ROOT when configured: absolute after ~ expansion, and
# either an existing directory or a path under a writable parent. Also
# warns when git is too old for 'git worktree remove' (< 2.17).
doctor_worktree_root_check() {
  local issues=0

  if ! worktree_supported; then
    ui_warn "worktree: git < 2.17 lacks 'git worktree remove'"
    issues=1
  fi

  local root="${WORKTREE_ROOT:-}"
  if [[ -z "$root" ]]; then
    ui_info "worktree-root: not configured"
  else
    root="$(expand_tilde "$root")"
    if [[ "$root" != /* ]]; then
      ui_warn "worktree-root: WORKTREE_ROOT must be absolute (got: '${WORKTREE_ROOT}')"
      issues=1
    elif [[ -d "$root" ]]; then
      ui_ok "worktree-root: $root"
    else
      # Read-only probe: find the nearest existing ancestor and check that
      # it is writable, without creating anything.
      local probe="$root"
      while [[ ! -d "$probe" && "$probe" != "/" ]]; do
        probe="$(dirname "$probe")"
      done
      if [[ -d "$probe" && -w "$probe" ]]; then
        ui_ok "worktree-root: $root (will be created on use)"
      else
        ui_warn "worktree-root: '$root' does not exist and has no writable parent"
        issues=1
      fi
    fi
  fi
  return $issues
}

# Warn on stale or orphaned worktree registrations, and on linked
# worktrees that hold the public or local base branch (a base checkout by
# feature finish is blocked there). Read-only: reports; pruning stale
# registrations is `doctor --fix` only.
doctor_worktree_check() {
  local issues=0
  local public_base="${PUBLIC_BASE_BRANCH:-main}"
  local local_base="${public_base}${LOCAL_SUFFIX:-@local}"
  local current_top
  current_top="$(abs_path_m "$(repo_root_or_pwd)")"

  local orphans wt_path wt_branch
  orphans="$(worktree_orphans)"
  if [[ -n "$orphans" ]]; then
    while IFS=$'\t' read -r wt_path wt_branch; do
      [[ -z "$wt_path" ]] && continue
      if [[ ! -d "$wt_path" ]]; then
        if worktree_is_locked "$wt_path"; then
          ui_warn "worktree: stale registration '$wt_path' (branch '$wt_branch') is locked — run 'git worktree unlock \"$wt_path\"', then 'git worktree prune'"
        else
          ui_warn "worktree: stale registration '$wt_path' (branch '$wt_branch') — run 'git worktree prune'"
        fi
      else
        ui_warn "worktree: '$wt_path' holds missing branch '$wt_branch' (orphaned)"
      fi
      issues=1
    done <<< "$orphans"
  fi

  local path held rec_locked
  # shellcheck disable=SC2034  # third record field consumed by other readers; required so the branch field does not fold
  while IFS=$'\t' read -r path held rec_locked; do
    [[ -z "$path" ]] && continue
    if [[ "$path" != "$current_top" && -d "$path" \
       && ( "$held" == "$public_base" || "$held" == "$local_base" ) ]]; then
      ui_warn "worktree: '$path' holds base branch '$held'; base checkouts (feature finish) are blocked"
      issues=1
    fi
  done < <(worktree_records)

  if [[ $issues -eq 0 ]]; then
    ui_ok "worktree: no stale or orphaned registrations"
  fi
  return $issues
}

# shadow-parent stack health: dangling named pairs, orphan config left by
# `git update-ref -d`, cycles, depth > 8, invalid placement (key under a
# branch lacking the @local suffix), invalid values (@local-suffixed or
# unresolvable), and a base-pair @local carrying a parent. A hand-written
# base-valued parent is legal and does not warn. Read-only; --fix does
# not repair — the user runs `feature reparent` or `git config --unset`.
doctor_stack_check() {
  local issues=0
  local line key branch value resolve_msg
  # The config enumeration ∪ @local refs is the oracle — a ref-deleted
  # @local leaves its shadow-parent behind, unlike `git branch -D`.
  # Config values may point at any branch section, so refs contribute
  # keys only through their own config; a ref without config cannot
  # warn and adds nothing to the union.
  local enumerated=0
  while IFS= read -r line; do
    [[ -z "$line" ]] && continue
    enumerated=$((enumerated + 1))
    key="${line%%[[:space:]]*}"
    value="${line#*[[:space:]]}"
    branch="${key#branch.}"
    branch="${branch%.shadow-parent}"

    if [[ "$branch" != *"${LOCAL_SUFFIX}" ]]; then
      ui_warn "stack: shadow-parent on non-@local branch '$branch' (invalid placement)"
      issues=1
      continue
    fi
    if [[ "$branch" == "${PUBLIC_BASE_BRANCH}${LOCAL_SUFFIX}" ]]; then
      ui_warn "stack: base pair '$branch' carries shadow-parent (the base pair carries none)"
      issues=1
    fi
    if [[ "$value" == *"${LOCAL_SUFFIX}" || -z "$value" ]]; then
      ui_warn "stack: shadow-parent value '$value' on '$branch' is invalid (parents are public branch names)"
      issues=1
      continue
    fi
    if [[ "$value" != "$PUBLIC_BASE_BRANCH" ]]; then
      if ! branch_exists "$value" || ! branch_exists "${value}${LOCAL_SUFFIX}"; then
        ui_warn "stack: '$branch' shadow-parent '$value' is dangling (pair absent — effective base auto-retargets to '$PUBLIC_BASE_BRANCH')"
        issues=1
      fi
    fi
    if ! branch_exists "$branch"; then
      ui_warn "stack: orphan shadow-parent config on deleted branch '$branch' — clear with 'git config --unset $key'"
      issues=1
      continue
    fi
    if ! resolve_msg="$(stack_local_base "$branch" 2>&1)"; then
      ui_warn "stack: $resolve_msg"
      issues=1
    fi
  done < <(git config --get-regexp '^branch\..*\.shadow-parent$' 2>/dev/null || true)

  if [[ $issues -eq 0 ]]; then
    if [[ $enumerated -eq 0 ]]; then
      ui_info "stack: no shadow-parent configs"
    else
      ui_ok "stack: no shadow-parent problems"
    fi
  fi
  return $issues
}

# Execute all checks in order, emit one line per check, print the total
# warning/error count, and return 0. The caller exits 1 when the printed
# count is non-zero (V101).
doctor_run() {
  DOCTOR_WARNINGS=0
  DOCTOR_FAILED_CHECKS=()

  _doctor_tally doctor_version_check
  _doctor_tally doctor_state_check

  # Checkpoint summary for every @local branch (V97).
  local ref seen=0
  while IFS= read -r ref; do
    [[ -z "$ref" ]] && continue
    seen=$((seen + 1))
    _doctor_tally doctor_checkpoint_summary "$ref"
  done < <(local_branch_refs)
  if [[ $seen -eq 0 ]]; then
    ui_ok "checkpoints: no ${LOCAL_SUFFIX} branches found"
  fi

  _doctor_tally doctor_hooks_check
  _doctor_tally doctor_agents_check
  _doctor_tally doctor_doc_directives_check

  # Unpromoted files for every public branch with a local counterpart (V99).
  while IFS= read -r ref; do
    [[ -z "$ref" ]] && continue
    _doctor_tally doctor_unpromoted_files "$ref"
  done < <(paired_public_branches)

  _doctor_tally doctor_base_drift_check
  _doctor_tally doctor_spec_integrity_check
  _doctor_tally doctor_annotations_check
  _doctor_tally doctor_patches_check
  _doctor_tally doctor_worktree_root_check
  _doctor_tally doctor_worktree_check
  _doctor_tally doctor_stack_check

  printf 'doctor: %d warning(s)/error(s)\n' "$DOCTOR_WARNINGS"
  return 0
}

# Print registered worktrees whose directory is missing (stale
# registrations), one `path<TAB>branch` per line.
_doctor_stale_worktrees() {
  local path branch
  while IFS=$'\t' read -r path branch; do
    [[ -z "$path" || -d "$path" ]] && continue
    printf '%s\t%s\n' "$path" "$branch"
  done < <(worktree_orphans)
}

# doctor --fix: apply only the mechanical repairs — `git worktree prune` for
# stale registrations and regeneration of stale hook blocks (V171) — then
# re-run the affected checks and set DOCTOR_WARNINGS to the post-fix count
# (V172). A failed repair warns and is counted; the run continues (V174).
# Missing or markerless hooks and orphan sidecars stay report-only.
doctor_fix() {
  doctor_run

  local worktree_repair_failed=0
  local hook_repairs_failed=0
  local agents_repair_failed=0
  local agents_refused=0
  local recheck_worktree=0
  local recheck_hooks=0
  local recheck_agents=0

  # Stale worktree registrations: `prune` alone defaults to a 3-month expire
  # and would leave fresh entries behind, so expire immediately.
  local stale path branch
  stale="$(_doctor_stale_worktrees)"
  if [[ -n "$stale" ]]; then
    if git worktree prune --expire now; then
      # Report per entry: prune skips locked registrations silently, so a
      # surviving entry is a repair failure, not a success.
      local remaining_paths
      remaining_paths="$(_doctor_stale_worktrees | cut -f1)"
      while IFS=$'\t' read -r path branch; do
        [[ -z "$path" ]] && continue
        if printf '%s\n' "$remaining_paths" | grep -qxF "$path"; then
          worktree_repair_failed=$((worktree_repair_failed + 1))
          if worktree_is_locked "$path"; then
            ui_warn "fix: stale registration '$path' is locked — run 'git worktree unlock \"$path\"', then 'git worktree prune'"
          else
            ui_warn "fix: stale registration '$path' still present after 'git worktree prune'"
          fi
        else
          ui_ok "fix: pruned stale worktree registration '$path' (branch '$branch')"
        fi
      done <<< "$stale"
    else
      ui_warn "fix: 'git worktree prune' failed"
      worktree_repair_failed=$((worktree_repair_failed + 1))
    fi
    recheck_worktree=1
  fi

  # Stale hook blocks: regenerate in place via install_hook_file. Hooks that
  # are missing or lack the git-shadow marker are not touched (report-only).
  local hook_name marker shebang hook_file installed desired content spec
  local -a hook_specs=(
    "pre-commit:$HOOK_CHECK_MARKER:bash"
    "pre-push:$HOOK_PRE_PUSH_MARKER:sh"
  )
  for spec in "${hook_specs[@]}"; do
    hook_name="${spec%%:*}"
    spec="${spec#*:}"
    marker="${spec%%:*}"
    shebang="${spec#*:}"
    case "$hook_name" in
      pre-commit) content="$(hook_pre_commit_content)" ;;
      pre-push)   content="$(hook_pre_push_content)" ;;
    esac
    desired="$(hook_block_fresh "$marker" "$content")"

    hook_file="$(detect_hook_file "$hook_name")"
    [[ -f "$hook_file" ]] || continue
    grep -Fq "$marker" "$hook_file" 2>/dev/null || continue
    installed="$(hook_block_extract "$hook_file" "$marker")"
    [[ "$installed" == "$desired" ]] && continue

    recheck_hooks=1
    # install_hook_file suppresses its own write failures under set -e when
    # called in a condition, so verify the refreshed block explicitly.
    if install_hook_file "$hook_name" "$marker" "$content" "$shebang" \
       && [[ "$(hook_block_extract "$hook_file" "$marker")" == "$desired" ]]; then
      :
    else
      ui_warn "fix: failed to refresh $hook_name hook ($hook_file)"
      hook_repairs_failed=$((hook_repairs_failed + 1))
    fi
  done

  # Managed AGENTS.local.md block: create/append/regenerate via
  # agents_block_install. Malformed markers are report-only, and a
  # paused sync/finish or an in-progress native merge/rebase/
  # cherry-pick/revert refuses the repair — warn, count once, continue;
  # no recheck runs on a refusal (the refusal is the counted warning).
  local agents_target agents_state
  agents_target="$(repo_root_or_pwd)/$AGENTS_LOCAL_FILE"
  if ! agents_state="$(agents_block_state "$agents_target")"; then
    agents_state="render-failed"
  fi
  case "$agents_state" in
    current|malformed)
      ;;
    *)
      local paused_op
      if paused_op="$(patches_paused_op)" || paused_op="$(in_progress_git_op)"; then
        ui_warn "fix: $AGENTS_LOCAL_FILE repair refused — a $paused_op is in progress"
        agents_refused=$((agents_refused + 1))
      else
        recheck_agents=1
        if agents_block_install "$agents_target"; then
          ui_ok "fix: reconciled managed block in $AGENTS_LOCAL_FILE"
          agents_block_dirt_remedy "$(repo_root_or_pwd)"
        else
          ui_warn "fix: failed to reconcile managed block in $AGENTS_LOCAL_FILE"
          agents_repair_failed=$((agents_repair_failed + 1))
        fi
      fi
      ;;
  esac

  # Post-fix count: baseline failures on unaffected checks carry over;
  # repaired checks are re-run; a failed repair adds a warning only when
  # the re-run check did not already surface that failure (V174).
  local post=0 check
  if [[ ${#DOCTOR_FAILED_CHECKS[@]} -gt 0 ]]; then
    for check in "${DOCTOR_FAILED_CHECKS[@]}"; do
      [[ "$check" == "doctor_hooks_check" && $recheck_hooks -eq 1 ]] && continue
      [[ "$check" == "doctor_worktree_check" && $recheck_worktree -eq 1 ]] && continue
      [[ "$check" == "doctor_agents_check" && $recheck_agents -eq 1 ]] && continue
      [[ "$check" == "doctor_agents_check" && $agents_refused -gt 0 ]] && continue
      post=$((post + 1))
    done
  fi
  local hook_fail=0 wt_fail=0 agents_fail=0
  if [[ $recheck_hooks -eq 1 ]]; then
    doctor_hooks_check || hook_fail=1
  fi
  if [[ $recheck_worktree -eq 1 ]]; then
    doctor_worktree_check || wt_fail=1
  fi
  if [[ $recheck_agents -eq 1 ]]; then
    doctor_agents_check || agents_fail=1
  fi
  post=$((post + hook_fail + wt_fail + agents_fail + agents_refused))
  [[ $hook_fail -eq 0 ]] && post=$((post + hook_repairs_failed))
  [[ $wt_fail -eq 0 ]] && post=$((post + worktree_repair_failed))
  [[ $agents_fail -eq 0 && $agents_refused -eq 0 ]] && post=$((post + agents_repair_failed))

  DOCTOR_WARNINGS=$post
  printf 'doctor: post-fix %d warning(s)/error(s)\n' "$post"
  return 0
}
