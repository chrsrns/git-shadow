#!/usr/bin/env bash
set -euo pipefail

# -------------------------------------------------------------------
# Library: env.sh
# Purpose: load configuration using a three-tier hierarchy.
#
# Priority (highest to lowest):
#   1. Project-level : .git-shadow.env  (in $PWD when command runs)
#   2. User-level    : ~/.config/git-shadow/config.env  (XDG-aware)
#   3. Built-in defaults : config/defaults.env  (shipped with the tool)
# -------------------------------------------------------------------

TOOLKIT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# Warn about any key in FILE that is not declared in config/defaults.env.
_check_unknown_keys() {
  local file="$1"
  local line key
  while IFS= read -r line; do
    [[ "$line" =~ ^([A-Z_][A-Z0-9_]*)= ]] || continue
    key="${BASH_REMATCH[1]}"
    if ! grep -qE "^${key}=" "$TOOLKIT_ROOT/config/defaults.env"; then
      printf '⚠️  [git-shadow] Unknown config key "%s" in: %s\n' "$key" "$file" >&2
    fi
  done < "$file"
}

# Source a single config file and optionally warn on unknown keys.
_load_config_file() {
  local file="$1"
  local check_unknown="${2:-0}"

  [[ -f "$file" ]] || return 0

  set -a
  # shellcheck disable=SC1090,SC1091  # sources a user-supplied config path resolved at runtime
  source "$file"
  set +a

  if [[ "$check_unknown" == "1" ]]; then
    _check_unknown_keys "$file"
  fi
}

load_env() {
  # 1. Built-in defaults (always present, shipped with the tool)
  _load_config_file "$TOOLKIT_ROOT/config/defaults.env" 0

  # 2. User-level config (XDG-aware, optional)
  local user_config="${XDG_CONFIG_HOME:-$HOME/.config}/git-shadow/config.env"
  _load_config_file "$user_config" 1

  # 3. Project-level config (optional, anchored at the worktree toplevel;
  #    $PWD fallback outside a worktree — V284)
  local project_dir
  project_dir="$(git rev-parse --show-toplevel 2>/dev/null || printf '%s' "$PWD")"
  _load_config_file "$project_dir/.git-shadow.env" 1

  # Warn on an invalid effective SHADOW_COMMIT_PREFIX (V288): a colliding
  # prefix emits sidecar subjects the literal consumers misread; an
  # empty/blank prefix emits unclassifiable subjects.
  if [[ -z "${SHADOW_COMMIT_PREFIX:-}" || "$SHADOW_COMMIT_PREFIX" =~ ^[[:space:]]*$ || "$SHADOW_COMMIT_PREFIX" == "[CHECKPOINT]"* || "$SHADOW_COMMIT_PREFIX" == "[SYNC]"* ]]; then
    printf '⚠️  [git-shadow] SHADOW_COMMIT_PREFIX "%s" is invalid (empty, blank, or collides with [CHECKPOINT]/[SYNC]).\n' "${SHADOW_COMMIT_PREFIX:-}" >&2
  elif [[ "$SHADOW_COMMIT_PREFIX" != "$(printf '%s' "$SHADOW_COMMIT_PREFIX" | LC_ALL=C tr -dc '\040-\176')" ]]; then
    printf '⚠️  [git-shadow] SHADOW_COMMIT_PREFIX "%s" contains non-printable-ASCII bytes; normalized sidecar subjects would lose memory-class classification.\n' "${SHADOW_COMMIT_PREFIX:-}" >&2
  fi
}
