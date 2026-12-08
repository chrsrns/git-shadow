#!/usr/bin/env bash

# -------------------------------------------------------------------
# Library: patches.sh
# Purpose: local patch sidecar helpers for local-only edits to
#          public-tracked files.
#
# Sidecar path: .git-shadow/patches/<relpath>.patch
# Stored as a unified diff of the working tree vs HEAD for <relpath>.
# -------------------------------------------------------------------

PATCHES_DIR=".git-shadow/patches"

# Global transaction state.
PATCHES_TX_DEPTH=0
PATCHES_TX_SAVED_TRAP=""
PATCHES_TX_REAPPLIED=0

# -------------------------------------------------------------------
# Transaction helpers
# -------------------------------------------------------------------

# Internal EXIT handler for patches_transaction.
_patches_tx_exit() {
  if [[ "$PATCHES_TX_REAPPLIED" -eq 0 && "$PATCHES_TX_DEPTH" -gt 0 ]]; then
    PATCHES_REAPPLY_PAUSE=0
    patches_reapply >/dev/null 2>&1 || true
    PATCHES_TX_REAPPLIED=1
  fi
  if [[ -n "${PATCHES_TX_SAVED_TRAP:-}" ]]; then
    eval "$PATCHES_TX_SAVED_TRAP" || true
  fi
}

# Run a callback while the patch sidecar lifecycle is protected.
#
# Usage: patches_transaction <callback> [args...]
# Strip every stored sidecar, call <callback> [args...], and re-apply sidecars
# on every return or exit path. Saves/restores the existing EXIT trap and uses
# a per-process depth counter so nested transactions do not double-strip or
# double-reapply.
patches_transaction() {
  local callback="$1"
  shift

  PATCHES_TX_REAPPLIED=0
  PATCHES_TX_DEPTH=$((PATCHES_TX_DEPTH + 1))

  if [[ "$PATCHES_TX_DEPTH" -gt 1 ]]; then
    "$callback" "$@"
    return $?
  fi

  # Outermost transaction: save the existing EXIT trap and install ours.
  PATCHES_TX_SAVED_TRAP="$(trap -p EXIT 2>/dev/null || true)"
  trap '_patches_tx_exit' EXIT

  local status=0
  local cb_status=0
  if ! patches_strip >/dev/null; then
    status=1
  else
    if "$callback" "$@"; then
      cb_status=0
    else
      cb_status=$?
    fi
    if [[ "$PATCHES_TX_REAPPLIED" -eq 0 ]]; then
      if ! patches_reapply >/dev/null; then
        status=1
      fi
      PATCHES_TX_REAPPLIED=1
    fi
    if [[ "$status" -eq 0 ]]; then
      status=$cb_status
    fi
  fi

  # Restore the previous EXIT trap.
  if [[ -n "$PATCHES_TX_SAVED_TRAP" ]]; then
    eval "$PATCHES_TX_SAVED_TRAP" || true
  else
    trap - EXIT
  fi
  PATCHES_TX_DEPTH=0
  return "$status"
}

# Print 'sync' or 'finish' when a paused operation state exists and
# return 0; return 1 when neither exists. The non-exiting half of
# patches_require_no_paused_op — usable by callers that must refuse an
# action without aborting the process (doctor --fix).
patches_paused_op() {
  if state_active "$(sync_state_file)"; then
    printf 'sync\n'
    return 0
  fi
  if state_active "$(finish_state_file)"; then
    printf 'finish\n'
    return 0
  fi
  return 1
}

# Abort if a paused sync or finish state exists.
patches_require_no_paused_op() {
  local op
  if op="$(patches_paused_op)"; then
    case "$op" in
      sync)
        ui_error "A sync is in progress. Resolve or run 'git shadow feature sync --abort' / 'git shadow base sync --abort'."
        ;;
      finish)
        ui_error "A finish is in progress. Resolve or run 'git shadow feature finish --abort'."
        ;;
    esac
    exit 1
  fi
}

# Print the sidecar path for a repository-relative source path. The output
# is repository-relative: it is a HEAD pathspec and a display string, not a
# filesystem path — prefix it with repo_root for filesystem access
# or use patches_sidecar_abs.
patches_sidecar_for() {
  local relpath="${1#./}"
  if [[ -n "$relpath" ]]; then
    printf '%s/%s.patch\n' "$PATCHES_DIR" "$relpath"
  fi
}

# Print the absolute sidecar path for a repository-relative source path.
patches_sidecar_abs() {
  local root sidecar
  root="${_PCTX_ROOT:-}"
  if [[ -z "$root" ]]; then root="$(repo_root)" || return 1; fi
  sidecar="$(patches_sidecar_for "$1")"
  [[ -z "$sidecar" ]] && return 1
  printf '%s/%s\n' "$root" "$sidecar"
}

# Print the source relpath for a sidecar file path (or empty if not a
# sidecar). Accepts toplevel-relative and absolute sidecar paths.
patches_relpath_from_sidecar() {
  local sidecar="$1"
  local root
  root="${_PCTX_ROOT:-$(repo_root)}"
  if [[ -n "$root" ]]; then
    sidecar="${sidecar#"$root"/$PATCHES_DIR/}"
  fi
  sidecar="${sidecar#./$PATCHES_DIR/}"
  sidecar="${sidecar#$PATCHES_DIR/}"
  if [[ -n "$sidecar" && "$sidecar" == *.patch ]]; then
    printf '%s\n' "${sidecar%.patch}"
  fi
}

# Normalize a user-supplied path to a toplevel-relative relpath. Absolute
# paths and paths relative to the caller's cwd are accepted. Returns 1 when
# the resolved path escapes the worktree toplevel (leading .., an absolute
# path outside the worktree, or a symlink resolving outside).
patches_normalize_path() {
  local arg="${1#./}" root abs
  [[ -z "$arg" ]] && return 1
  root="$(repo_root)" || return 1
  case "$arg" in
    /*) abs="$arg" ;;
    *)  abs="$PWD/$arg" ;;
  esac
  abs="$(abs_path_m "$abs")" || return 1
  root="$(abs_path_m "$root")" || return 1
  [[ "$abs" == "$root/"* ]] || return 1
  printf '%s\n' "${abs#"$root"/}"
}

# Remove the empty parent directories of <sidecar_abs>, walking up to
# (not including) the .git-shadow/patches root. Stops at the first
# non-empty level and at the patches root itself.
patches_prune_empty_parents() {
  local sidecar_abs="$1" root base dir
  root="$(repo_root)" || return 0
  base="$root/$PATCHES_DIR"
  dir="$(dirname "$sidecar_abs")"
  while [[ "$dir" == "$base/"* ]]; do
    rmdir "$dir" 2>/dev/null || break
    dir="$(dirname "$dir")"
  done
}

# List all existing sidecar relpaths, one per line, sorted.
patches_list_sidecars() {
  local root
  root="$(repo_root)" || return 0
  if [[ ! -d "$root/$PATCHES_DIR" ]]; then
    return 0
  fi
  local sidecar
  find "$root/$PATCHES_DIR" -type f -name '*.patch' -print0 2>/dev/null | \
    while IFS= read -r -d '' sidecar; do
      patches_relpath_from_sidecar "$sidecar"
    done | sort
}

# Store the current working-tree-vs-HEAD delta for <relpath> as a sidecar.
#
# Usage: patches_store <relpath>
# Returns 0 on success, 1 on empty diff, binary file, deletion, new file
# (not public-tracked), or staged changes.
patches_store() {
  local relpath="${1#./}"
  if [[ -z "$relpath" ]]; then
    return 1
  fi

  local root
  root="$(repo_root)" || return 1

  # A normalized relpath must keep its sidecar inside .git-shadow/patches/ —
  # an escaping path would write a sidecar invisible to the enumeration loops.
  local sidecar sidecar_abs
  sidecar="$(patches_sidecar_for "$relpath")"
  sidecar_abs="$(abs_path_m "$root/$sidecar")"
  if [[ "$sidecar_abs" != "$(abs_path_m "$root")/$PATCHES_DIR/"* ]]; then
    ui_error "patches_store: '$relpath' escapes the worktree toplevel."
    return 1
  fi

  # The path must be public-tracked: present in HEAD and introduced by at
  # least one non-[MEMORY] commit. On @local, HEAD alone is not the oracle —
  # [MEMORY]-only files live there too and must be rejected.
  if ! rev_path_exists HEAD "$relpath"; then
    ui_error "patches_store: '$relpath' is not public-tracked. [MEMORY] commits are for new local files."
    return 1
  fi

  local add_subjects
  add_subjects="$(git -C "$root" log --diff-filter=A --format='%s' HEAD -- "$relpath" 2>/dev/null)"
  local all_memory=1 add_subject
  while IFS= read -r add_subject; do
    commit_subject_is_memory "$add_subject" || { all_memory=0; break; }
  done <<< "$add_subjects"
  if [[ -z "$add_subjects" || $all_memory -eq 1 ]]; then
    ui_error "patches_store: '$relpath' exists only via [MEMORY] commits. [MEMORY] commits are for new local files."
    return 1
  fi

  # Reject deleted files.
  if [[ ! -e "$root/$relpath" ]]; then
    ui_error "patches_store: '$relpath' has been deleted. Delete sidecars are not supported."
    return 1
  fi

  # Reject paths with staged changes.
  if ! git -C "$root" diff --cached --quiet -- "$relpath" 2>/dev/null; then
    ui_error "patches_store: '$relpath' has staged changes. Stage only public work, then re-run."
    return 1
  fi

  # Reject binary files.
  local numstat
  numstat="$(git -C "$root" diff --numstat HEAD -- "$relpath" 2>/dev/null | head -1)"
  set -- $numstat
  if [[ "${1:-}" = "-" && "${2:-}" = "-" ]]; then
    ui_error "patches_store: '$relpath' is binary. Binary patches are not supported."
    return 1
  fi

  mkdir -p "$(dirname "$sidecar_abs")"

  git -C "$root" diff --no-ext-diff --no-color HEAD -- "$relpath" > "$sidecar_abs"
  if [[ ! -s "$sidecar_abs" ]]; then
    rm -f "$sidecar_abs"
    patches_prune_empty_parents "$sidecar_abs"
    ui_error "patches_store: no working-tree delta for '$relpath'."
    return 1
  fi

  return 0
}

# Internal: run the sidecar check/apply ladder for <relpath> in a temporary
# tree so callers never build their own mktemp/RETURN-trap/apply plumbing.
#
# Usage: _patches_apply_ladder <relpath> <sidecar_source> <base_source> <mode> [out_file]
#   <sidecar_source>  worktree          — the worktree sidecar is required
#                     worktree-or-head  — worktree sidecar, else HEAD:<sidecar>
#   <base_source>     HEAD              — materialize HEAD:<relpath> as the base
#                     <path>            — a file holding the base content
#   <mode>            check | apply | check-reverse | apply-reverse
#   [out_file]        receives the applied file for apply/apply-reverse
#
# Exit status: 0 success; 1 the apply/check failed; 2 no sidecar exists in any
# permitted source; 3 the base content could not be produced (missing
# HEAD:<relpath> or missing base file).  The temp tree is removed on every
# exit path.
_patches_apply_ladder() {
  local tmp_dir
  tmp_dir="$(mktemp -d)" || return 1

  # A RETURN trap cannot own this cleanup: under functrace (e.g. bats) it
  # fires on nested function returns too, deleting the temp tree mid-ladder.
  local rc=0
  _patches_apply_ladder_work "$tmp_dir" "$@" || rc=$?
  rm -rf "$tmp_dir"
  return "$rc"
}

_patches_apply_ladder_work() {
  local tmp_dir="$1"; shift
  local relpath="${1#./}"
  local sidecar_source="$2"
  local base_source="$3"
  local mode="$4"
  local out_file="${5:-}"

  local root
  root="${_PCTX_ROOT:-}"
  if [[ -z "$root" ]]; then root="$(repo_root)" || return 1; fi

  local sidecar
  sidecar="$(patches_sidecar_for "$relpath")"

  # Resolve the sidecar content.
  local sidecar_file="$root/$sidecar"
  if [[ ! -f "$sidecar_file" ]]; then
    if [[ "$sidecar_source" == "worktree-or-head" ]] && \
       rev_path_exists HEAD "$sidecar"; then
      # The sidecar may exist only in HEAD (deleted in the worktree, not yet
      # committed); use the committed copy so the ladder still runs.
      sidecar_file="$tmp_dir/head_sidecar.patch"
      if ! rev_blob_to HEAD "$sidecar" "$sidecar_file"; then
        return 2
      fi
    else
      return 2
    fi
  fi

  # Resolve the base content.
  local base_file="$base_source"
  if [[ "$base_source" == "HEAD" ]]; then
    base_file="$tmp_dir/base.content"
    if ! rev_blob_to HEAD "$relpath" "$base_file"; then
      return 3
    fi
  else
    # A relative base path is toplevel-relative.
    if [[ "$base_file" != /* ]]; then
      base_file="$root/$base_file"
    fi
    if [[ ! -f "$base_file" ]]; then
      return 3
    fi
  fi

  mkdir -p "$tmp_dir/$(dirname "$relpath")"
  cp "$base_file" "$tmp_dir/$relpath" || return 1
  cp "$sidecar_file" "$tmp_dir/patch.patch" || return 1

  case "$mode" in
    check)          git -C "$tmp_dir" apply --check patch.patch >/dev/null 2>&1 ;;
    apply)          git -C "$tmp_dir" apply patch.patch >/dev/null 2>&1 ;;
    check-reverse)  git -C "$tmp_dir" apply -R --check patch.patch >/dev/null 2>&1 ;;
    apply-reverse)  git -C "$tmp_dir" apply -R patch.patch >/dev/null 2>&1 ;;
    *)              return 1 ;;
  esac || return 1

  if [[ -n "$out_file" ]]; then
    cp "$tmp_dir/$relpath" "$out_file" || return 1
  fi
  return 0
}

# Internal: return 0 when the working tree file for <relpath> equals
# HEAD:<relpath> plus the stored patch applied.
_patches_path_is_applied_overlay() {
  local relpath="$1"

  local root
  root="${_PCTX_ROOT:-}"
  if [[ -z "$root" ]]; then root="$(repo_root)" || return 1; fi

  local out_file
  out_file="$(mktemp)"
  # shellcheck disable=SC2064  # expand at trap-fire time; the variable stays in scope
  trap 'rm -f "$out_file"; trap - RETURN' RETURN

  if ! _patches_apply_ladder "$relpath" worktree HEAD apply "$out_file"; then
    return 1
  fi

  diff -q "$out_file" "$root/$relpath" >/dev/null 2>&1
}

# Classify one `git status --porcelain -z` record's dirt class.
#
# Usage: patches_classify_path <status_xy> <relpath>
# Prints one of: patch, patch-stale, dirty, staged, untracked, clean.
# Exempt paths (.git-shadow.env, .gitignore, registered-worktree dirs —
# untracked records only) print `clean`.
patches_classify_path() {
  local status="$1" path="$2"

  # Untracked record.
  if [[ "$status" == "??" ]]; then
    # Local-only config/setup files that are normally gitignored may be
    # present while the repo is being configured; treat them as clean.
    if [[ "$path" == .git-shadow.env || "$path" == */.git-shadow.env ||
          "$path" == .gitignore || "$path" == */.gitignore ]]; then
      printf 'clean\n'
      return 0
    fi
    # A registered worktree directory looks like an untracked path in the
    # main checkout; it is not dirt we care about here.
    local root abs_path
    root="${_PCTX_ROOT:-}"
    if [[ -z "$root" ]]; then root="$(repo_root)" || return 1; fi
    abs_path="$(abs_path_m "$root/$path")"
    local wtset_ok=0
    if [[ -n "${_PCTX_WTSET:-}" ]]; then
      printf '%s\n' "$_PCTX_WTSET" | grep -qxF "$abs_path" && wtset_ok=1
    else
      worktree_paths | grep -qxF "$abs_path" 2>/dev/null && wtset_ok=1
    fi
    if [[ "$wtset_ok" -eq 1 ]]; then
      printf 'clean\n'
      return 0
    fi
    printf 'untracked\n'
    return 0
  fi

  # Staged change (first column covers every unmerged code too).
  if [[ "${status:0:1}" != " " && "${status:0:1}" != "?" ]]; then
    printf 'staged\n'
    return 0
  fi

  # Unstaged tracked change.
  if [[ "${status:1:1}" != " " && "${status:1:1}" != "?" ]]; then
    local sidecar_abs
    sidecar_abs="$(patches_sidecar_abs "$path")" || return 1
    if [[ -f "$sidecar_abs" ]]; then
      if _patches_path_is_applied_overlay "$path"; then
        printf 'patch\n'
      else
        printf 'patch-stale\n'
      fi
    else
      printf 'dirty\n'
    fi
    return 0
  fi

  printf 'clean\n'
}

# Internal: emit one NUL-delimited `xy<TAB>class<TAB>path` record per dirty
# path (clean records dropped). Buffers the `git status` enumeration to a
# temp file so its exit status stays observable — process substitution
# would hide the failure. Returns 1 when the enumeration fails.
patches_dirty_records() {
  local _PCTX_ROOT _PCTX_WTSET
  _PCTX_ROOT="$(repo_root)" || return 1
  _patches_classify_ctx

  local enum_out rc
  enum_out="$(mktemp)" || return 1
  _patches_status_enum "$enum_out"
  rc=$?
  if [[ "$rc" -ne 0 ]]; then
    rm -f "$enum_out"
    return 1
  fi
  # Helper calls complete before the RETURN trap arms: under functrace a
  # nested function's return would fire it mid-write (V253).
  # shellcheck disable=SC2064  # expand at trap-fire time; the variable stays in scope
  trap 'rm -f "$enum_out"; trap - RETURN' RETURN

  # Porcelain records are NUL-delimited so paths with spaces, quotes, or
  # non-ASCII bytes arrive unquoted and cannot merge into one record.
  local rec status path class
  while IFS= read -r -d '' rec || [[ -n "$rec" ]]; do
    [[ -z "$rec" ]] && continue
    status="${rec:0:2}"
    path="${rec:3}"

    class="$(patches_classify_path "$status" "$path")" || return 1
    [[ "$class" == "clean" ]] && continue

    printf '%s\t%s\t%s\0' "$status" "$class" "$path"
  done < "$enum_out"

  return 0
}

# Split a patches_dirty_records record into REC_XY, REC_CLASS, REC_PATH on
# the first two TABs (REC_PATH absorbs embedded TABs). Returns 1 when the
# record lacks two TAB separators. Invoke in the caller's shell — the REC_*
# globals are lost inside command substitution.
patches_rec_decode() {
  local rec="$1"
  [[ "$rec" == *$'	'*$'	'* ]] || return 1
  local rest="${rec#*$'	'}"
  REC_XY="${rec%%$'	'*}"
  REC_CLASS="${rest%%$'	'*}"
  REC_PATH="${rest#*$'	'}"
}

# Run the single status enumeration; writes records to <out_file>, returns
# 1 on failure. Uses _PCTX_ROOT when bound non-empty, else repo_root.
_patches_status_enum() {
  local out_file="$1" root="${_PCTX_ROOT:-}"
  [[ -n "$root" ]] || { root="$(repo_root)" || return 1; }
  git -C "$root" status --porcelain -z --untracked-files=all --no-renames > "$out_file"
}

# Bind _PCTX_WTSET (newline-joined registered-worktree paths) for a record
# loop; the owner's `local` declaration restores it on return.
_patches_classify_ctx() {
  _PCTX_WTSET="$(worktree_paths)"
}

# Emit one NUL-delimited `??` relpath record per untracked path, sharing
# the same `git status` enumeration as patches_dirty_records — callers
# that must see classifier-exempt paths (.git-shadow.env, .gitignore,
# registered-worktree dirs) cannot use patches_dirty_records, which drops
# clean records. Buffers the enumeration so its exit status stays
# observable — process substitution would hide the failure. Returns 1
# when the enumeration fails.
patches_untracked_records() {
  local _PCTX_ROOT _PCTX_WTSET=""
  _PCTX_ROOT="$(repo_root)" || return 1

  local enum_out rc
  enum_out="$(mktemp)" || return 1
  _patches_status_enum "$enum_out"
  rc=$?
  if [[ "$rc" -ne 0 ]]; then
    rm -f "$enum_out"
    return 1
  fi
  # Helper calls complete before the RETURN trap arms: under functrace a
  # nested function's return would fire it mid-write (V253).
  # shellcheck disable=SC2064  # expand at trap-fire time; the variable stays in scope
  trap 'rm -f "$enum_out"; trap - RETURN' RETURN

  local rec
  while IFS= read -r -d '' rec || [[ -n "$rec" ]]; do
    [[ -z "$rec" ]] && continue
    [[ "${rec:0:2}" == "??" ]] && printf '%s\0' "${rec:3}"
  done < "$enum_out"

  return 0
}

# Print the classified dirt table — `XY <path> [<class>]`, one line per
# dirty `git status` record; `clean` records are dropped.
#
# With `porcelain` as $1, prints `XY <path> <class>` records instead —
# re-rendered from each record, with C-quoted paths (git's non--z
# porcelain convention).
#
# Returns 1 when the enumeration fails.
patches_dirty_table() {
  local mode="${1:-human}"

  local recs
  recs="$(mktemp)" || return 1
  # The producer is an in-process call; it must complete before the trap
  # arms or its return fires the trap under functrace (V253).
  if ! patches_dirty_records > "$recs"; then
    rm -f "$recs"
    return 1
  fi
  # shellcheck disable=SC2064  # expand at trap-fire time; the variable stays in scope
  trap 'rm -f "$recs"; trap - RETURN' RETURN

  local rec status class path
  while IFS= read -r -d '' rec || [[ -n "$rec" ]]; do
    [[ -z "$rec" ]] && continue
    patches_rec_decode "$rec" || return 1
    status="$REC_XY"
    class="$REC_CLASS"
    path="$REC_PATH"

    if [[ "$mode" == "porcelain" ]]; then
      printf '%s %s %s\n' "$status" "$(patches_cquote "$path")" "$class"
    else
      printf '%s %s [%s]\n' "$status" "$path" "$class"
    fi
  done < "$recs"

  return 0
}

# C-quote a path for machine-readable output, matching git's non-`-z`
# porcelain convention: quote and escape when the path contains a double
# quote, backslash, control byte, or non-ASCII byte.
patches_cquote() {
  local path="$1"
  if [[ "$path" != *[\"\\]* && "$path" =~ ^[[:print:]]+$ ]]; then
    printf '%s\n' "$path"
    return 0
  fi

  local out='"' i ch
  for (( i = 0; i < ${#path}; i++ )); do
    ch="${path:i:1}"
    case "$ch" in
      '"')  out+='\"' ;;
      '\')  out+='\\' ;;
      $'\n') out+='\n' ;;
      $'\t') out+='\t' ;;
      $'\r') out+='\r' ;;
      $'\a') out+='\a' ;;
      $'\b') out+='\b' ;;
      $'\f') out+='\f' ;;
      $'\v') out+='\v' ;;
      [[:print:]]) out+="$ch" ;;
      *) printf -v ch '\\%03o' "'$ch"; out+="$ch" ;;
    esac
  done
  printf '%s"\n' "$out"
}

# Print the relpath of every stored sidecar whose source file is not dirty.
patches_unapplied_sidecars() {
  local _PCTX_ROOT _PCTX_WTSET=""
  _PCTX_ROOT="$(repo_root)" || return 1

  local enum_out rc
  enum_out="$(mktemp)" || return 1
  _patches_status_enum "$enum_out"
  rc=$?
  if [[ "$rc" -ne 0 ]]; then
    rm -f "$enum_out"
    return 1
  fi
  # Helper calls complete before the RETURN trap arms: under functrace a
  # nested function's return would fire it mid-write (V253).
  # shellcheck disable=SC2064  # expand at trap-fire time; the variable stays in scope
  trap 'rm -f "$enum_out"; trap - RETURN' RETURN

  local rec path
  local -a dirty_paths=()
  while IFS= read -r -d '' rec || [[ -n "$rec" ]]; do
    [[ -z "$rec" ]] && continue
    dirty_paths+=("${rec:3}")
  done < "$enum_out"

  local rel dirty
  while IFS= read -r rel; do
    [[ -z "$rel" ]] && continue
    dirty=0
    for path in "${dirty_paths[@]}"; do
      [[ "$path" == "$rel" ]] && { dirty=1; break; }
    done
    [[ "$dirty" -eq 0 ]] && printf '%s\n' "$rel"
  done < <(patches_list_sidecars)
  return 0
}

# Return 0 iff every dirty tracked path has a stored sidecar and the file
# content equals HEAD plus the patch applied; any other dirt returns 1.
# Fails closed: a failed `git status` enumeration returns 1 rather than
# reporting the tree clean.
patches_overlay_clean() {
  # Optional extra exempt relpaths (relative to the repo root). Used by
  # ensure_clean_repo for the detect_hook_file-resolved managed hook
  # paths - those never count as gate-blocking dirt. Callers that must
  # stay non-exempt (worktree_is_dirty) pass nothing.
  local exempt_a="${1:-}" exempt_b="${2:-}"
  local _PCTX_ROOT _PCTX_WTSET
  _PCTX_ROOT="$(repo_root)" || return 1
  _patches_classify_ctx

  local enum_out rc
  enum_out="$(mktemp)" || return 1
  _patches_status_enum "$enum_out"
  rc=$?
  if [[ "$rc" -ne 0 ]]; then
    rm -f "$enum_out"
    return 1
  fi
  # Helper calls complete before the RETURN trap arms: under functrace a
  # nested function's return would fire it mid-write (V253).
  # shellcheck disable=SC2064  # expand at trap-fire time; the variable stays in scope
  trap 'rm -f "$enum_out"; trap - RETURN' RETURN

  local rec status path class
  while IFS= read -r -d '' rec || [[ -n "$rec" ]]; do
    [[ -z "$rec" ]] && continue
    status="${rec:0:2}"
    path="${rec:3}"
    if [[ -n "$exempt_a" && "$path" == "$exempt_a" ]] || [[ -n "$exempt_b" && "$path" == "$exempt_b" ]]; then
      continue
    fi
    class="$(patches_classify_path "$status" "$path")" || return 1
    case "$class" in
      clean|patch) ;;
      *) return 1 ;;
    esac
  done < "$enum_out"

  return 0
}

# Check whether every stored sidecar applies cleanly to HEAD. With --orphan,
# also verify the working tree equals HEAD plus the patch.
#
# Usage: patches_check [--orphan]
# Prints failing sidecar paths to stdout; returns 0 when all pass.
patches_check() {
  local check_applied=0
  if [[ "${1:-}" == "--orphan" ]]; then
    check_applied=1
    shift
  fi

  local root
  root="$(repo_root)" || return 1

  local sidecar relpath
  local -a sidecars=()
  while IFS= read -r -d '' sidecar; do
    sidecars+=("$sidecar")
  done < <(find "$root/$PATCHES_DIR" -type f -name '*.patch' -print0 2>/dev/null)

  if [[ ${#sidecars[@]} -eq 0 ]]; then
    return 0
  fi

  local issues=0
  for sidecar in "${sidecars[@]}"; do
    relpath="$(patches_relpath_from_sidecar "$sidecar")"
    [[ -z "$relpath" ]] && continue

    _patches_apply_ladder "$relpath" worktree HEAD check
    case $? in
      0) ;;
      3)
        printf '%s\t%s\n' "$sidecar" "source missing from HEAD"
        issues=1
        continue
        ;;
      *)
        printf '%s\t%s\n' "$sidecar" "cannot apply to HEAD"
        issues=1
        continue
        ;;
    esac

    if [[ "$check_applied" -eq 1 ]]; then
      if ! _patches_path_is_applied_overlay "$relpath"; then
        printf '%s\t%s\n' "$sidecar" "not applied to working tree"
        issues=1
      fi
    fi
  done

  return "$issues"
}

# Reverse-apply every stored sidecar from the working tree.
# Prints the relpath of each stripped sidecar.
# Aborts (returns 1) if any sidecar is neither at HEAD nor can be
# reverse-applied, leaving the working tree untouched.
patches_strip() {
  local root
  root="$(repo_root)" || return 1

  local sidecar relpath
  local -a strip_relpaths=()

  while IFS= read -r -d '' sidecar; do
    relpath="$(patches_relpath_from_sidecar "$sidecar")"
    [[ -z "$relpath" ]] && continue

    # Skip sidecars for paths currently involved in a merge conflict; the
    # working tree content is not in a state we can reverse-apply from.
    if [[ -n $(git -C "$root" ls-files -u -- "$relpath" 2>/dev/null) ]]; then
      continue
    fi

    # Only strip sidecars that are currently applied to the working tree.
    if ! _patches_path_is_applied_overlay "$relpath"; then
      continue
    fi

    # Reverse-check against the worktree file itself as the base content.
    if ! _patches_apply_ladder "$relpath" worktree "$relpath" check-reverse; then
      ui_warn "patches_strip: cannot reverse-apply patch for '$relpath'."
      return 1
    fi

    strip_relpaths+=("$relpath")
  done < <(find "$root/$PATCHES_DIR" -type f -name '*.patch' -print0 2>/dev/null)

  local out_file
  for relpath in "${strip_relpaths[@]}"; do
    out_file="$(mktemp)"
    if ! _patches_apply_ladder "$relpath" worktree "$relpath" apply-reverse "$out_file"; then
      rm -f "$out_file"
      ui_warn "patches_strip: cannot reverse-apply patch for '$relpath'."
      return 1
    fi
    cp "$out_file" "$root/$relpath"
    rm -f "$out_file"
    printf '%s\n' "$relpath"
  done
}

# Re-apply every stored sidecar to the working tree. Uses an exact/3way/
# relaxed-context ladder. On degraded success the sidecar is rewritten as a
# diff against the new HEAD and committed as [MEMORY].
# When PATCHES_REAPPLY_PAUSE=1, a 3-way conflict leaves conflict markers and
# the function returns 1 (for resumable operations to pause); otherwise an
# orphan sidecar is restored to HEAD and warned.
patches_reapply() {
  local root
  root="$(repo_root)" || return 1

  local sidecar relpath
  local -a rewritten=()
  local -a orphans=()

  while IFS= read -r -d '' sidecar; do
    relpath="$(patches_relpath_from_sidecar "$sidecar")"
    [[ -z "$relpath" ]] && continue

    # Skip if already applied.
    if _patches_path_is_applied_overlay "$relpath"; then
      continue
    fi

    # Skip if the source file no longer exists in HEAD (public-tracked).
    if ! rev_path_exists HEAD "$relpath"; then
      ui_warn "patches_reapply: source '$relpath' no longer in HEAD; skipping."
      continue
    fi

    # Never touch a path with unmerged index entries: an inner op paused
    # inside this transaction (e.g. a base sync invoked as a subprocess, whose
    # PATCHES_REAPPLY_PAUSE binding never reaches this process) can leave a
    # 3-way conflict in flight, and any ladder run — worst case the orphan
    # restore — would wipe its conflict markers.
    if [[ -n "$(git -C "$root" ls-files -u -- "$relpath" 2>/dev/null)" ]]; then
      continue
    fi

    local applied=0
    local method=""
    local pause="${PATCHES_REAPPLY_PAUSE:-0}"

    # Exact apply.
    if git -C "$root" apply --check < "$sidecar" 2>/dev/null; then
      git -C "$root" apply < "$sidecar"
      applied=1
      method="exact"
    else
      # 3-way. Keep a copy of the pre-3way content: a failed or conflicted
      # attempt can leave unmerged index entries and conflict markers, which
      # must be undone before the relaxed ladder without touching the real
      # worktree content the relaxed apply is meant to work against.
      local pre_3way
      pre_3way="$(mktemp)"
      cp "$root/$relpath" "$pre_3way" 2>/dev/null || true

      if git -C "$root" apply --3way < "$sidecar" 2>/dev/null; then
        if [[ -z $(git -C "$root" ls-files -u -- "$relpath" 2>/dev/null) ]]; then
          applied=1
          method="3way"
        elif [[ "$pause" -eq 1 ]]; then
          # Resumable operation: leave 3-way conflict markers and pause.
          rm -f "$pre_3way"
          orphans+=("$relpath")
          continue
        else
          # 3-way conflict but not pausing: reset and fall through to relaxed.
          git -C "$root" reset -q HEAD -- "$relpath" 2>/dev/null || true
          cp "$pre_3way" "$root/$relpath" 2>/dev/null || true
        fi
      else
        git -C "$root" reset -q HEAD -- "$relpath" 2>/dev/null || true
        cp "$pre_3way" "$root/$relpath" 2>/dev/null || true
      fi
      rm -f "$pre_3way"

      # Relaxed context (but never zero; zero context can match the wrong file).
      if [[ $applied -eq 0 ]]; then
        local ctx
        for ctx in 2 1; do
          if git -C "$root" apply -C"$ctx" --check < "$sidecar" 2>/dev/null; then
            git -C "$root" apply -C"$ctx" < "$sidecar"
            applied=1
            method="relaxed -C$ctx"
            break
          fi
        done
      fi
    fi

    if [[ $applied -eq 0 ]]; then
      if [[ "$pause" -eq 1 ]]; then
        orphans+=("$relpath")
        continue
      fi
      # Orphan: restore to HEAD, warn, keep the sidecar.
      ui_warn "patches_reapply: cannot reapply patch for '$relpath' (orphan). Restore with 'git shadow local add'."
      if git -C "$root" checkout -q HEAD -- "$relpath" 2>/dev/null; then
        :
      elif rev_blob_to HEAD "$relpath" "$root/$relpath"; then
        :
      fi
      continue
    fi

    # Degraded reapply: log the method, then rewrite the sidecar so overlay
    # checks and subtraction stay consistent against the new HEAD.
    if [[ "$method" != "exact" ]]; then
      ui_warn "patches_reapply: '$relpath' reapplied via degraded method ($method); sidecar refreshed."
      git -C "$root" diff --no-ext-diff --no-color HEAD -- "$relpath" > "$sidecar"
      rewritten+=("$relpath")
    fi
  done < <(find "$root/$PATCHES_DIR" -type f -name '*.patch' -print0 2>/dev/null)

  if [[ ${#rewritten[@]} -gt 0 ]]; then
    patches_commit "[MEMORY] reapply local patches" "${rewritten[@]}"
  fi

  if [[ ${#orphans[@]} -gt 0 ]]; then
    for relpath in "${orphans[@]}"; do
      ui_warn "patches_reapply: cannot reapply patch for '$relpath' (orphan); paused for resolution."
    done
    return 1
  fi
}

# Remove the stored patch from staged content.
#
# Usage: patches_subtract <relpath> <staged_file> <out>
# Decides from the staged blob alone: if the sidecar would apply to the
# staged content, the patch is absent and the content passes through
# unchanged; if it reverse-applies, the patch is present and is subtracted;
# if neither check passes, returns 1 (partial or mixed staging).
# The sidecar is read from the worktree, falling back to the committed copy
# in HEAD when the worktree file is missing.
# Sets PATCHES_SUBTRACT_REMOVED_TRIPLE and PATCHES_SUBTRACT_REMOVED_LOCAL to
# 1 when subtraction removes the corresponding marker lines.
patches_subtract() {
  local relpath="${1#./}"
  local staged_file="$2"
  local out="$3"

  _patches_apply_ladder "$relpath" worktree-or-head "$staged_file" check
  local ladder_status=$?

  # No sidecar for this path; no subtraction needed.
  if [[ $ladder_status -eq 2 ]]; then
    cp "$staged_file" "$out"
    PATCHES_SUBTRACT_REMOVED_TRIPLE=0
    PATCHES_SUBTRACT_REMOVED_LOCAL=0
    return 0
  fi

  # The base content could not be produced.
  if [[ $ladder_status -eq 3 ]]; then
    return 1
  fi

  # The patch is absent from the staged blob: pass it through unchanged.
  if [[ $ladder_status -eq 0 ]]; then
    cp "$staged_file" "$out"
    PATCHES_SUBTRACT_REMOVED_TRIPLE=0
    PATCHES_SUBTRACT_REMOVED_LOCAL=0
    return 0
  fi

  # The patch is present: subtract it.
  if ! _patches_apply_ladder "$relpath" worktree-or-head "$staged_file" check-reverse; then
    return 1
  fi
  if ! _patches_apply_ladder "$relpath" worktree-or-head "$staged_file" apply-reverse "$out"; then
    return 1
  fi

  # Signal whether subtraction removed local markers.
  PATCHES_SUBTRACT_REMOVED_TRIPLE=0
  PATCHES_SUBTRACT_REMOVED_LOCAL=0
  local before after
  before="$(grep -cE "$LOCAL_COMMENT_PATTERN_TRIPLE" "$staged_file" 2>/dev/null || true)"
  after="$(grep -cE "$LOCAL_COMMENT_PATTERN_TRIPLE" "$out" 2>/dev/null || true)"
  if [[ "$before" -gt "$after" ]]; then
    # shellcheck disable=SC2034  # output flag read by the caller of patches_subtract
    PATCHES_SUBTRACT_REMOVED_TRIPLE=1
  fi
  before="$(grep -cE "$LOCAL_COMMENT_PATTERN_LOCAL" "$staged_file" 2>/dev/null || true)"
  after="$(grep -cE "$LOCAL_COMMENT_PATTERN_LOCAL" "$out" 2>/dev/null || true)"
  if [[ "$before" -gt "$after" ]]; then
    # shellcheck disable=SC2034  # output flag read by the caller of patches_subtract
    PATCHES_SUBTRACT_REMOVED_LOCAL=1
  fi
}

# Force-add sidecars and create a [MEMORY] commit.
#
# Usage: patches_commit [message] <relpath>...
# Default message: [MEMORY] local patches
patches_commit() {
  local msg="[MEMORY] local patches"
  if commit_subject_is_memory "${1:-}"; then
    # Optional memory-prefixed message supplied first.
    msg="$1"
    shift
  fi

  if [[ $# -eq 0 ]]; then
    return 1
  fi

  local root
  root="$(repo_root)" || return 1

  local relpath sidecar added=0
  for relpath in "$@"; do
    sidecar="$(patches_sidecar_for "$relpath")"
    if [[ -f "$root/$sidecar" ]]; then
      git -C "$root" add -f -- "$sidecar"
      added=1
    else
      # Sidecar was deleted (e.g. local rm); stage the deletion if tracked.
      if git -C "$root" ls-files --error-unmatch -- "$sidecar" >/dev/null 2>&1; then
        git -C "$root" rm -q -- "$sidecar"
        added=1
      fi
    fi
  done

  if [[ $added -eq 0 ]]; then
    return 1
  fi

  if index_dirty; then
    env GIT_SHADOW=1 git -C "$root" commit -m "$msg" >/dev/null
  fi
}
