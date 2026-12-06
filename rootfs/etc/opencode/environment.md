This is a Debian Linux container running as the unprivileged user `dev` (no `sudo`) with a read-only root filesystem.

Writable directories:
- `/workspace` — persistent across redeploys; clone repositories and keep project work here.
- `/home/dev` — persistent across redeploys; OpenCode state, `mise` runtimes, and user-space global tools (`npm install -g`, `~/.local/bin`).
- `/tmp` — ephemeral temporary directory cleared on container restarts.

Pre-installed tools include Node.js, Python 3 (`venv`), `git`, `gh`, `ssh`, `ripgrep`, `curl`, `jq`, `patch`, `file`, `less`, and `mise`.
Install additional languages and CLIs with `mise` (for example `mise use -g go rust bun`, or `mise trust && mise install` in a repository with `mise.toml` or `.tool-versions`); they persist in `/home/dev`. Missing commands from the `mise` registry install themselves automatically on first use.
