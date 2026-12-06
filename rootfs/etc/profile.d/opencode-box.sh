export NPM_CONFIG_PREFIX=/home/dev/.npm-global
for _opencode_dir in /home/dev/.npm-global/bin /home/dev/.local/bin /home/dev/.local/share/mise/shims; do
  case ":$PATH:" in
    *":$_opencode_dir:"*) ;;
    *) PATH="$_opencode_dir:$PATH" ;;
  esac
done
export PATH
unset _opencode_dir
if [ -n "${BASH_VERSION:-}" ] && [ -r /etc/bash/mise.sh ]; then
  . /etc/bash/mise.sh
fi
