#!/bin/sh
# git-shadow hook dispatcher
#
# Generic hook chaining template for environments with a user-global (or
# otherwise out-of-repo) core.hooksPath. Copy this file once per hook name
# into the hooksPath directory (e.g. ~/.githooks/pre-commit,
# ~/.githooks/pre-push). Git executes the copy for every repository; the
# dispatcher re-dispatches to the repository's own hook of the same name
# when one exists and is executable, passing arguments and stdin through
# unchanged, and exits 0 (a no-op) when none exists.
#
# The repository hook location is derived from `git rev-parse
# --git-common-dir` rather than `git rev-parse --git-path`, because
# --git-path itself resolves through core.hooksPath and would point back
# at the hooksPath directory (potentially at this dispatcher itself).

hook_name=$(basename "$0")

common_dir=$(git rev-parse --git-common-dir 2>/dev/null) || exit 0
[ -n "$common_dir" ] || exit 0

repo_hook="$common_dir/hooks/$hook_name"

# Recursion guard: if the repository hook resolves to this dispatcher
# itself (for example a symlink or a copy installed into the repo hooks
# dir), do nothing rather than exec-ing ourselves forever. Canonicalize
# through a portable ladder: realpath, readlink -f (GNU), then a
# cd -P/pwd -P physical resolution of the parent directory plus the
# basename (POSIX-only fallback; readlink -f does not exist on macOS).
canon_path() {
  p=$1
  if command -v realpath >/dev/null 2>&1; then
    realpath "$p" 2>/dev/null && return 0
  fi
  if readlink -f "$p" >/dev/null 2>&1; then
    readlink -f "$p" 2>/dev/null && return 0
  fi
  dir=$(dirname "$p")
  base=$(basename "$p")
  cdir=$(cd -P "$dir" 2>/dev/null && pwd -P) || { printf '%s\n' "$p"; return 0; }
  printf '%s/%s\n' "$cdir" "$base"
}

if [ -e "$repo_hook" ]; then
  self=$(canon_path "$0")
  target=$(canon_path "$repo_hook")
  [ "$self" = "$target" ] && exit 0
fi

if [ -x "$repo_hook" ]; then
  exec "$repo_hook" "$@"
fi

exit 0
