#!/usr/bin/env bash
set -euo pipefail

# -------------------------------------------------------------------
# Script: init.sh
# Purpose: one-shot repo onboarding — remote-default config sanity,
#          hook install, local base creation + sync, agents block.
#
# Usage: git shadow init [--yes|--no-prompt] [<ignored>...]
# -------------------------------------------------------------------

TOOLKIT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck disable=SC1091  # resolved relative to this script location at runtime
source "$TOOLKIT_ROOT/lib/help.sh"
if gs_help_requested -- "$@"; then
  echo "Usage: git shadow init [--yes|--no-prompt] [<ignored>...]"
  exit 0
fi
# shellcheck disable=SC1091  # resolved relative to this script location at runtime
source "$TOOLKIT_ROOT/lib/common.sh"
# shellcheck disable=SC1091  # resolved relative to this script location at runtime
source "$TOOLKIT_ROOT/lib/config-utils.sh"

PROMPT_MODE=""
for arg in "$@"; do
  case "$arg" in
    --yes)       PROMPT_MODE=yes ;;
    --no-prompt) PROMPT_MODE=no ;;
  esac
done

enter_project '.'
patches_require_no_paused_op
ensure_clean_repo

LOCAL_BASE="${PUBLIC_BASE_BRANCH}${LOCAL_SUFFIX}"

# --- config sanity -----------------------------------------------------

origin_head="$(git symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null || true)"
detected="${origin_head#origin/}"
[[ -n "$origin_head" ]] || detected=""

if [[ -z "$detected" ]]; then
  ui_info "Remote default branch undetectable — assuming PUBLIC_BASE_BRANCH=$PUBLIC_BASE_BRANCH."
elif [[ "$detected" != "$PUBLIC_BASE_BRANCH" ]]; then
  write_config=0
  case "$PROMPT_MODE" in
    yes)
      write_config=1
      ;;
    no)
      ;;
    *)
      if [[ -t 0 ]]; then
        printf "Remote default branch is '%s' but PUBLIC_BASE_BRANCH=%s.\n" \
          "$detected" "$PUBLIC_BASE_BRANCH" >&2
        printf "Set PUBLIC_BASE_BRANCH=%s in project config? [y/N] " "$detected" >&2
        read -r reply
        case "$reply" in
          y|Y|yes|YES) write_config=1 ;;
        esac
      fi
      ;;
  esac

  if [[ "$write_config" -eq 1 ]]; then
    # A write must not target a file tracked on the invoking HEAD (lands
    # in a public commit) or on the local base (blocks checkout).
    if git ls-files --error-unmatch .git-shadow.env >/dev/null 2>&1; then
      ui_error "Cannot write PUBLIC_BASE_BRANCH: '.git-shadow.env' is tracked on '$(current_branch)'."
      ui_info  "Edit the file manually and commit it, or remove the line and re-run."
      exit 1
    fi
    if branch_exists "$LOCAL_BASE" && git cat-file -e "$LOCAL_BASE:.git-shadow.env" 2>/dev/null; then
      ui_error "Cannot write PUBLIC_BASE_BRANCH: '.git-shadow.env' is tracked on '$LOCAL_BASE'."
      ui_info  "Edit the file on '$LOCAL_BASE' and commit it, then re-run."
      exit 1
    fi
    config_set_in_file "$(project_config_path)" PUBLIC_BASE_BRANCH "$detected"
    load_env
    LOCAL_BASE="${PUBLIC_BASE_BRANCH}${LOCAL_SUFFIX}"
    ui_ok "PUBLIC_BASE_BRANCH set to '$detected' in $(project_config_path)"
  else
    ui_warn "Detected remote default branch '$detected' differs from PUBLIC_BASE_BRANCH=$PUBLIC_BASE_BRANCH."
    ui_info "Run 'git shadow config set PUBLIC_BASE_BRANCH=$detected --project-config' to adopt it."
  fi
fi

# --- base pair gate ----------------------------------------------------

case "$(current_branch)" in
  "$PUBLIC_BASE_BRANCH"|"$LOCAL_BASE") ;;
  *)
    ui_error "git shadow init must run from '$PUBLIC_BASE_BRANCH' or '$LOCAL_BASE'."
    exit 1
    ;;
esac

if ! branch_exists "$PUBLIC_BASE_BRANCH"; then
  ui_error "Public base '$PUBLIC_BASE_BRANCH' resolves to no commit (unborn HEAD or deleted ref)."
  exit 1
fi

# --- install hooks -----------------------------------------------------

"$TOOLKIT_ROOT/commands/install-hooks.sh"

# --- local base: refuse checkpoint-less before checkout ---------------

if branch_exists "$LOCAL_BASE" && [[ -z "$(checkpoint_latest "$LOCAL_BASE")" ]]; then
  ui_error "Local base '$LOCAL_BASE' has no [CHECKPOINT]."
  ui_info  "Establish one with 'git shadow base sync' or bare 'git shadow feature start'."
  exit 1
fi

# --- local base checkout/creation + sync (overlay-safe transaction) ----

_init_resolve_base() {
  checkout_branch_verified "$LOCAL_BASE"
  "$TOOLKIT_ROOT/commands/base/sync.sh"
}

if ! branch_exists "$LOCAL_BASE"; then
  git branch "$LOCAL_BASE" "$PUBLIC_BASE_BRANCH"
fi
patches_transaction _init_resolve_base

# --- agents block ------------------------------------------------------

"$TOOLKIT_ROOT/commands/agents/sync.sh"

# The agents write happens after the sync transaction closed, so a stored
# sidecar on AGENTS.local.md goes stale instead of being stripped and
# reapplied. Re-record it only when the write actually made it stale —
# unconditional re-recording would turn a clean re-run into a side effect.
if [[ -f "$PATCHES_DIR/AGENTS.local.md.patch" ]]; then
  _agents_status="$(git status --porcelain -- AGENTS.local.md | head -n1)"
  _agents_class="$(patches_classify_path "${_agents_status:0:2}" AGENTS.local.md)"
  if [[ "$_agents_class" == "patch-stale" ]]; then
    "$TOOLKIT_ROOT/commands/local/add.sh" AGENTS.local.md
  fi
fi

ui_ok "git-shadow initialized on '$LOCAL_BASE' (hooks installed, base synced, agents block up to date)."
