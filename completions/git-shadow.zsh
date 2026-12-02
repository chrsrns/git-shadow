#compdef git-shadow
# git-shadow zsh completion
#
# Installation:
#   Add to your ~/.zshrc:
#     source /path/to/git-shadow/completions/git-shadow.zsh
#
#   Or place this file in a directory on your $fpath and run:
#     compinit

_git_shadow() {
  local context state line
  typeset -A opt_args

  _arguments -C \
    '(-h --help)'{-h,--help}'[show usage]' \
    '1: :_git_shadow_commands' \
    '*:: :->args'

  case $state in
    args)
      case $line[1] in
        feature)    _git_shadow_feature ;;
        base)       _git_shadow_base ;;
        check)      _git_shadow_check ;;
        config)     _git_shadow_config ;;
        doctor)     _arguments '--fix[apply mechanical repairs: prune stale worktrees, refresh stale hooks]' '(-h --help)'{-h,--help}'[show usage]' ;;
        status)     _arguments '--json[output as JSON]' '(-h --help)'{-h,--help}'[show usage]' ;;
        commit)     _arguments '-m[public commit message]:message:' '--message[public commit message]:message:' '(-h --help)'{-h,--help}'[show usage]' ;;
        show)       _arguments '--with-annotations[render the annotated view]' '--color[accepted no-op]' '(-h --help)'{-h,--help}'[show usage]' ;;
        annotations) _git_shadow_annotations ;;
        agents)     _arguments '1: :_git_shadow_agents_subcommands' '(-h --help)'{-h,--help}'[show usage]' ;;
        local)      _git_shadow_local ;;
        completion) _arguments '1: :_git_shadow_completion_subcommands' '(-h --help)'{-h,--help}'[show usage]' ;;
        push|re-anchor) _arguments '*:branch:__git_refs2' '(-h --help)'{-h,--help}'[show usage]' ;;
        version|install-hooks) _arguments '(-h --help)'{-h,--help}'[show usage]' ;;
        init)       _arguments '--yes[adopt the detected remote default without prompting]' '--no-prompt[warn only; never prompt or write]' '(-h --help)'{-h,--help}'[show usage]' ;;
      esac
      ;;
  esac
}

_git_shadow_commands() {
  local commands
  commands=(
    'version:show the current git-shadow version'
    'install-hooks:install pre-commit and pre-push git hooks'
    'init:one-shot repo onboarding'
    'doctor:run diagnostic checks on the environment and repository'
    'status:show publishable/public-ahead/diverged state'
    'commit:split staged changes into public and [MEMORY] commits'
    'show:render source with local annotations'
    'annotations:manage local annotation sidecars'
    'agents:sync the managed AGENTS.local.md block'
    'local:manage local patch sidecars'
    'completion:manage shell completion'
    'feature:manage the feature branch lifecycle'
    'base:sync the public/@local base pair'
    're-anchor:re-anchor a @local branch to new public history'
    'push:push a public branch with GIT_SHADOW=1'
    'check:audit a public branch'
    'config:manage git-shadow configuration'
    'help:show command help'
  )
  _describe 'command' commands
}

_git_shadow_feature() {
  local context state line

  _arguments -C \
    '(-h --help)'{-h,--help}'[show usage]' \
    '1: :_git_shadow_feature_subcommands' \
    '*:: :->args'

  case $state in
    args)
      case $line[1] in
        sync)
          _arguments \
            '--recover[recover after public history rewrite]' \
            '--continue[resume after manual conflict resolution]' \
            '--abort[abort the sync]' \
            '(-h --help)'{-h,--help}'[show usage]'
          ;;
        start)
          _arguments \
            '--onto[stack the new pair on an existing feature pair]:parent:' \
            '--worktree[create a worktree under WORKTREE_ROOT for <name>@local]' \
            '--worktree-dir[create the feature worktree at the given path]:path:_files -/' \
            '(-h --help)'{-h,--help}'[show usage]'
          ;;
        list)
          _arguments \
            '--json[print the feature pairs as a JSON array]' \
            '(-h --help)'{-h,--help}'[show usage]'
          ;;
        finish)
          _arguments \
            '--no-pull[skip git pull of the public base]' \
            '--keep-branches[keep both feature branches]' \
            '--keep-worktree[keep the feature worktree and <name>@local]' \
            '--continue[resume after manual conflict resolution]' \
            '--abort[abort the finish]' \
            '--mark-applied[record a [MEMORY] sha as already applied]:sha' \
            '(-h --help)'{-h,--help}'[show usage]'
          ;;
        publish)
          _arguments \
            '(-h --help)'{-h,--help}'[show usage]'
          ;;
        reparent)
          _arguments \
            '--onto[reparent onto an existing feature pair or the base pair]:parent:' \
            '(-h --help)'{-h,--help}'[show usage]'
          ;;
      esac
      ;;
  esac
}

_git_shadow_feature_subcommands() {
  local subcommands
  subcommands=(
    'start:create a new public/@local feature branch pair'
    'publish:publish public commits from the @local feature branch'
    'finish:finalize the feature and integrate [MEMORY] commits'
    'sync:apply public net diff onto the @local feature branch'
    'list:list open feature pairs'
    'reparent:rewrite a feature pair'"'"'s shadow-parent'
    'help:show group help'
  )
  _describe 'subcommand' subcommands
}

_git_shadow_agents_subcommands() {
  local subcommands
  subcommands=(
    'sync:create or refresh the managed AGENTS.local.md block'
    'help:show group help'
  )
  _describe 'subcommand' subcommands
}

_git_shadow_base() {
  local context state line

  _arguments -C \
    '(-h --help)'{-h,--help}'[show usage]' \
    '1: :_git_shadow_base_subcommands' \
    '*:: :->args'

  case $state in
    args)
      case $line[1] in
        sync)
          _arguments \
            '--recover[recover after public history rewrite]' \
            '--continue[resume after manual conflict resolution]' \
            '--abort[abort the sync]' \
            '(-h --help)'{-h,--help}'[show usage]'
          ;;
      esac
      ;;
  esac
}

_git_shadow_base_subcommands() {
  local subcommands
  subcommands=(
    'sync:sync the public/@local base pair'
    'help:show group help'
  )
  _describe 'subcommand' subcommands
}

_git_shadow_config_keys() {
  local -a keys
  keys=(${(f)"$(git-shadow config list 2>/dev/null | awk '{print $1}')"})
  _describe 'config key' keys
}

_git_shadow_config() {
  local context state line

  _arguments -C \
    '(-h --help)'{-h,--help}'[show usage]' \
    '1: :_git_shadow_config_subcommands' \
    '*:: :->args'

  case $state in
    args)
      case $line[1] in
        get)
          _arguments \
            '1: :_git_shadow_config_keys' \
            '--json[output as JSON]' \
            '(-h --help)'{-h,--help}'[show usage]'
          ;;
        set|unset)
          _arguments \
            '1: :_git_shadow_config_keys' \
            '--project-config[save to project-level config (.git-shadow.env)]' \
            '--user-config[save to user-level config (~/.config/git-shadow/config.env)]' \
            '(-h --help)'{-h,--help}'[show usage]'
          ;;
        show|list)
          _arguments '--json[output as JSON]' '(-h --help)'{-h,--help}'[show usage]'
          ;;
      esac
      ;;
  esac
}

_git_shadow_config_subcommands() {
  local subcommands
  subcommands=(
    'list:list all known configuration keys'
    'show:display the effective merged configuration with source tiers'
    'get:get a single configuration value'
    'set:set a configuration value'
    'unset:remove a configuration value'
    'help:show group help'
  )
  _describe 'subcommand' subcommands
}

_git_shadow_annotations() {
  _arguments -C \
    '(-h --help)'{-h,--help}'[show usage]' \
    '1: :_git_shadow_annotations_subcommands' \
    '*:: :->args'

  case $state in
    args)
      case $line[1] in
        reapply) _arguments '*:path:_path_files' '(-h --help)'{-h,--help}'[show usage]' ;;
      esac
      ;;
  esac
}

_git_shadow_annotations_subcommands() {
  local subcommands
  subcommands=(
    'reapply:write stored markers into the working tree'
    'help:show group help'
  )
  _describe 'subcommand' subcommands
}

_git_shadow_local() {
  _arguments -C \
    '(-h --help)'{-h,--help}'[show usage]' \
    '1: :_git_shadow_local_subcommands' \
    '*:: :->args'

  case $state in
    args)
      case $line[1] in
        add|diff) _arguments '*:path:_path_files' '(-h --help)'{-h,--help}'[show usage]' ;;
        apply)    _arguments '(-h --help)'{-h,--help}'[show usage]' ;;
        rm)       _arguments '--revert[reverse-apply overlay before removing sidecar]' '*:path:_path_files' '(-h --help)'{-h,--help}'[show usage]' ;;
      esac
      ;;
  esac
}

_git_shadow_local_subcommands() {
  local subcommands
  subcommands=(
    'add:capture working-tree delta as a local patch sidecar'
    'rm:remove a local patch sidecar'
    'diff:print stored local patch sidecars'
    'apply:re-apply all stored local patch sidecars'
    'status:report classified working-tree dirt'
    'help:show group help'
  )
  _describe 'subcommand' subcommands
}

_git_shadow_check() {
  _arguments -C \
    '(-h --help)'{-h,--help}'[show usage]' \
    '1: :_git_shadow_check_subcommands' \
    '*:branch:__git_refs2'
}

_git_shadow_check_subcommands() {
  local subcommands
  subcommands=(
    'public:audit a public branch for unpromoted files'
    'help:show group help'
  )
  _describe 'subcommand' subcommands
}

_git_shadow_completion_subcommands() {
  local subcommands
  subcommands=(
    'install:install shell completion into your shell config'
    'help:show group help'
  )
  _describe 'subcommand' subcommands
}

# Register completion for git-shadow binary
compdef _git_shadow git-shadow

# Register for "git shadow" invocation (zsh git completion integration)
# zsh's _git function calls _git-<subcommand> for external git commands.
_git-shadow() { _git_shadow }
