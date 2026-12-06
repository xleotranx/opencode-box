#!/bin/bash

_opencode_mise_bin="/home/dev/.local/bin/mise"
if [ ! -x "$_opencode_mise_bin" ]; then
  _opencode_mise_bin="$(command -v mise 2>/dev/null || true)"
fi
if [ -z "$_opencode_mise_bin" ]; then
  unset _opencode_mise_bin
  return 0 2>/dev/null || exit 0
fi

case $- in
  *i*)
    if [ "${MISE_SHELL:-}" != "bash" ]; then
      _opencode_mise_dir="${XDG_CACHE_HOME:-/home/dev/.cache}/opencode-box"
      _opencode_mise_cache="$_opencode_mise_dir/mise-activate.bash"
      if [ ! -r "$_opencode_mise_cache" ] || [ "$_opencode_mise_bin" -nt "$_opencode_mise_cache" ]; then
        if (umask 077 && mkdir -p "$_opencode_mise_dir") 2>/dev/null && [ -w "$_opencode_mise_dir" ]; then
          _opencode_mise_tmp="$(mktemp "$_opencode_mise_dir/mise-activate.XXXXXX" 2>/dev/null || true)"
          if [ -n "$_opencode_mise_tmp" ]; then
            if "$_opencode_mise_bin" activate bash > "$_opencode_mise_tmp" 2>/dev/null && [ -s "$_opencode_mise_tmp" ]; then
              mv -f "$_opencode_mise_tmp" "$_opencode_mise_cache"
            else
              rm -f "$_opencode_mise_tmp"
            fi
          fi
        fi
      fi
      if [ -r "$_opencode_mise_cache" ] && [ -s "$_opencode_mise_cache" ]; then
        # shellcheck disable=SC1090
        . "$_opencode_mise_cache"
      else
        eval "$("$_opencode_mise_bin" activate bash)"
      fi
    fi
    ;;
  *)
    if ! declare -F command_not_found_handle >/dev/null 2>&1; then
      command_not_found_handle() {
        local cmd="${1:-}"
        local mise_cmd="/home/dev/.local/bin/mise"
        if [ ! -x "$mise_cmd" ]; then
          mise_cmd="$(command -v mise 2>/dev/null || true)"
        fi
        if [ -n "$cmd" ] && [ -n "$mise_cmd" ] && "$mise_cmd" hook-not-found -s bash -- "$cmd"; then
          eval "$("$mise_cmd" hook-env -s bash)"
          hash -r
          if command -v "$cmd" >/dev/null 2>&1; then
            "$@"
            return $?
          fi
        fi
        printf 'bash: %s: command not found\n' "$cmd" >&2
        return 127
      }
    fi
    ;;
esac

unset _opencode_mise_bin _opencode_mise_cache _opencode_mise_dir _opencode_mise_tmp
