# opencode-box

Rootless [OpenCode](https://opencode.ai) v2 workspace container built for self-hosting on a VPS. Connect from your browser, the OpenCode desktop or mobile app, or the terminal CLI—everything runs inside `/workspace` on your server and persists across redeploys.

- **Rootless & hardened:** Runs as unprivileged user `dev` (`1000:1000`, `0700` home) with no `sudo`, no SUID/SGID binaries, a read-only root filesystem, dropped Linux capabilities, and `no-new-privileges`.
- **Slim image, volume-managed runtime:** OpenCode and [`mise`](https://mise.jdx.dev) are installed into persistent volumes on first boot instead of baked into the image.
- **Auto-upgrading:** Checks for OpenCode updates on container start (`OPENCODE_AUTO_UPGRADE=1`) or pins to `OPENCODE_VERSION`.
- **Persistent workspace & toolchains:** Repositories, sessions, provider logins, `mise` runtimes, and global `npm` packages survive container rebuilds.
- **Coolify & Docker Compose ready:** Deploys with zero required environment variables and works with Coolify's magic variables or standard Docker Compose.

## Deploy with Coolify

1. In Coolify, go to **Project → + New → Public Repository** and enter `https://github.com/xleotranx/opencode-box` (or your fork).
2. Select build pack **Docker Compose** (compose file: `/docker-compose.yml`).
3. Under **Environment Variables**, nothing is required to deploy. Optionally configure:
   - `GIT_USER_NAME`, `GIT_USER_EMAIL` – git commit author identity (or run `git config --global` later)
   - `GH_TOKEN` – a fine-grained GitHub personal access token (*Contents: Read and write*, plus *Pull requests* if opening PRs), or run `gh auth login` later
   - `MISE_GITHUB_TOKEN` – GitHub token for `mise` tool downloads (avoids GitHub's 60 req/hr unauthenticated rate limit)
   - `REPOS` – comma-separated repositories (`owner/repo`, `https://...`, `ssh://...`, or `git@host:path`) to clone into `/workspace` on first start
4. Click **Deploy**. The image builds quickly; on first start, the container installs `mise` and OpenCode into the `opencode-home` volume.

## Deploy with Docker Compose (Self-Hosted / Local)

Because `docker-compose.yml` is designed for reverse-proxy deployments (such as Coolify) without a host `ports:` binding by default, create a `docker-compose.override.yml` (or bind through your reverse proxy) to expose port `4096` to localhost and pass a password:

```yaml
# docker-compose.override.yml
services:
  opencode:
    ports:
      - "127.0.0.1:4096:4096"
```

Generate a strong password (minimum 32 characters) and start the container:

```sh
export SERVICE_PASSWORD_64_OPENCODE="$(openssl rand -base64 48)"
docker compose up -d
```

Place a TLS-terminating reverse proxy (Caddy, Nginx, Traefik, etc.) in front of `127.0.0.1:4096` before exposing it to the internet. Alternatively, you can set `OPENCODE_PASSWORD` or `OPENCODE_PASSWORD_FILE` (for example via Docker secrets).

## Connecting

Connect using either the server password or a one-time pairing link:

- **Web UI (password):** Open your HTTPS domain (or `http://127.0.0.1:4096` locally) and sign in with username `opencode` and `SERVICE_PASSWORD_64_OPENCODE` (or `OPENCODE_PASSWORD`).
- **One-time link / QR code (web, desktop, or mobile app):** Open a shell in the container (Coolify → **Terminal** tab, or `docker compose exec opencode bash`) and run:

  ```sh
  opencode pair --url "$SERVICE_URL_OPENCODE_4096"
  ```

  *(Outside Coolify, pass your public HTTPS URL instead of `$SERVICE_URL_OPENCODE_4096`.)*
- **Terminal UI from your laptop:**

  ```sh
  export OPENCODE_PASSWORD=your-password
  opencode --server https://your-opencode-domain
  ```

## Models

In the OpenCode UI, run `/connect` and sign in to a provider (such as Anthropic, OpenAI, OpenRouter, or OpenCode Zen / Go) or paste an API key. Credentials are stored inside the `opencode-home` volume and persist across redeploys.

## First-Boot & Upgrades

On first start, `entrypoint.sh` installs `mise` and OpenCode into the `opencode-home` volume (~120 MB), so the initial startup takes longer than subsequent restarts. Expected startup logs:

- `[opencode-box] installing OpenCode into /home/dev (first start)...`
- `[opencode-box] OpenCode version: ...`
- `[opencode-box] starting opencode serve on :4096`

By default (`OPENCODE_AUTO_UPGRADE=1`), each container start checks for a newer OpenCode release unless `OPENCODE_VERSION` is pinned and already installed. To disable automatic upgrades, set `OPENCODE_AUTO_UPGRADE=0`.

To force a clean reinstall of OpenCode and `mise`, remove the `opencode-home` volume and redeploy (note: this also clears provider logins, config, installed runtimes, and session history).

## Shell Access & Persistence

- **Coolify:** Open your resource → **Terminal** tab → select the `opencode` container.
- **Docker Compose:** Run `docker compose exec opencode bash`.

You land in `/workspace` as user `dev` (`uid 1000`).

| Volume | Mount | Contents |
|---|---|---|
| `opencode-home` | `/home/dev` | OpenCode binary, config, service password, provider logins, session history, `mise` runtimes, and global user-space tools (`npm -g`, `~/.local/bin`) |
| `opencode-workspace` | `/workspace` | Cloned repositories and uncommitted project work |

## Installing Extra Runtimes (`mise`)

`mise` is installed into `/home/dev/.local/bin` on first start and activated across both interactive and non-interactive `bash` shells via `BASH_ENV=/etc/bash/mise.sh` and `/etc/mise/config.toml`:

- **Auto-install on first run:** Missing commands known to the `mise` registry (for example `yq`, `pnpm`, or `uv`) install automatically into `/home/dev` (`not_found_auto_install_registry = true`).
- **Explicit installs:** Run `mise use -g go@latest rust@latest`, or `mise trust && mise install` inside a repository with `mise.toml` or `.tool-versions`.
- **Prebuilt binaries:** `all_compile = false` avoids compiling toolchains from source when prebuilt binaries are available.
- **Global npm packages:** `NPM_CONFIG_PREFIX=/home/dev/.npm-global` ensures `npm install -g` packages persist in `opencode-home`.

## What's in the Image & Security Hardening

Built on `node:26-bookworm-slim` (`C.UTF-8` locale + `tzdata`) with Node 26, `git`, `gh`, `openssh-client`, `curl`, `ripgrep`, `jq`, `procps`, `python3` (+ `venv`), `unzip`, `xz-utils`, `zstd`, `less`, `patch`, `file`, and `tini`.

- **Rootless & hardened:** Runs as `dev` (`1000:1000`, `0700` home directory) without `sudo` or SUID/SGID binaries, using `read_only: true`, an owner-only RAM `/tmp` (`512m,mode=0700,uid=1000,gid=1000`), `pids_limit: 512`, `nofile: 65536`, `cap_drop: [ALL]`, `no-new-privileges:true`, `stop_grace_period: 20s`, fast HTTP localhost healthchecks, and rotating container logs (`10m × 3`).
- **Validated & safe startup:** Enforces TLS 1.2+ HTTPS-only installer downloads; validates ports, version strings, booleans, CORS origins, and repository specs (`owner/repo`, `https://`, `ssh://`, or `git@host:path`—rejecting `protocol.ext`, `file://`, `http://`, and `git://`); redacts embedded credentials from clone logs; and unsets password variables from child shells.
- **Agent environment context:** `/etc/opencode/opencode.json` loads `/etc/opencode/environment.md` into every session so OpenCode knows to work in `/workspace`, store tools in `/home/dev`, and use `mise`.
- **GitHub credentials:** `/etc/gitconfig` configures `gh auth git-credential` for `github.com` and `gist.github.com` automatically whenever `GH_TOKEN` or `gh auth login` is present, and disables `protocol.ext`.
- **No C compiler by default:** `build-essential` is omitted to keep the image small. If a project requires native compilation that `mise` cannot satisfy, add `build-essential` to `Dockerfile` and rebuild.

## Configuration

| Variable | Default | Meaning |
|---|---|---|
| `OPENCODE_PASSWORD` | unset | Server password (minimum 32 characters, no newlines or whitespace-only values). Unset from child shells after configuring the service. If no password is set anywhere, OpenCode generates a 43-char password on first start and stores it in the volume (out of logs). |
| `OPENCODE_PASSWORD_FILE` | unset | Path to a regular file containing the server password (strips trailing CR/LF, unset from child shells; alternative to `OPENCODE_PASSWORD`, e.g. Docker secrets) |
| `OPENCODE_PORT` | `4096` | Port the OpenCode server listens on (`1`–`65535`) |
| `OPENCODE_AUTO_UPGRADE` | `1` | `1` (`true`/`yes`/`on`) upgrades OpenCode on start (skips network call when already at pinned `OPENCODE_VERSION`); `0` (`false`/`no`/`off`) keeps the installed binary |
| `OPENCODE_VERSION` | unset | Pin or roll back to a specific OpenCode version (e.g. `2.3.2`) |
| `OPENCODE_CONFIG_PROJECT_DISABLE` | unset | Set to `1` to ignore per-repo `opencode.json`, plugins, and `AGENTS.md` when working on untrusted repositories |
| `OPENCODE_CORS_ORIGIN` | unset | Comma-separated allowed `http://` or `https://` CORS origins forwarded in order as `--cors` flags (wildcards rejected) |
| `OPENCODE_PRINT_LOGS` | unset | Set to `1` or `true` to pass `--print-logs` to `opencode serve` |
| `TZ` | `UTC` | Container timezone in `docker-compose.yml` |
| `GIT_USER_NAME`, `GIT_USER_EMAIL` | unset | Global git commit author identity |
| `GH_TOKEN` | unset | Token used by `gh` and `git` for `github.com` / `gist.github.com` |
| `MISE_GITHUB_TOKEN` | unset | GitHub token for `mise` API requests |
| `MISE_VERSION` | unset | Pin a specific `mise` version on first install (e.g. `2026.1.0` or `v2026.1.0`) |
| `REPOS` | unset | Comma-separated repositories (`owner/repo`, `https://...`, `ssh://...`, or `git@host:path`) to clone into `/workspace` if not already cloned |

## Testing Locally

Run the fast unit test suite without Docker (validates shell syntax, JSON config, input validation, URL redaction, password handling, `mise.sh` caching/hooks, and `healthcheck.sh`):

```sh
./scripts/test-unit.sh
```

With Docker running, build and verify the container end-to-end (command passthrough, auth, `opencode pair`, `mise`, PTY/inotify, restart persistence, SIGTERM exit, secret file, and auto-generated password):

```sh
./scripts/test.sh
```

## Security Best Practices

- Always serve the web UI and API behind HTTPS (handled automatically by Coolify's proxy, or via a reverse proxy such as Caddy/Nginx/Traefik).
- Scope `GH_TOKEN` with fine-grained permissions limited to the specific repositories you want the agent to access, and use revocable provider API keys.
- Enable branch protection on `main` and instruct the agent to work on feature branches.
- Set `OPENCODE_CONFIG_PROJECT_DISABLE=1` when inspecting untrusted third-party repositories.
- Never reuse the server password elsewhere; regenerate `SERVICE_PASSWORD_64_OPENCODE` (or rotate your secret) immediately if exposed.

## License

MIT — see [LICENSE](LICENSE).
