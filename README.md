# opencode-box

Rootless [OpenCode](https://opencode.ai) v2 workspace container built for self-hosting on a VPS. Connect from your browser, the OpenCode desktop or mobile app, or the terminal CLI—everything runs inside `/workspace` on your server and persists across redeploys.

- **Rootless & hardened:** Runs as unprivileged user `dev` (`1000:1000`, `0700` home) with no `sudo`, no SUID/SGID binaries, a read-only root filesystem, dropped Linux capabilities, and `no-new-privileges`.
- **Ready on first boot** — the image includes OpenCode 2.5.1, [mise](https://mise.jdx.dev) 2026.12.7 and an optional local memory MCP server. The server can start without internet access.
- **Persistent workspace & toolchains:** Repositories, sessions, provider logins, `mise` runtimes, and global `npm` packages survive container rebuilds.
- **Coolify & Docker Compose ready:** Deploys with zero required environment variables and works with Coolify's magic variables or standard Docker Compose.

## Prebuilt GHCR image for Coolify

The [GitHub Actions workflow](.github/workflows/ghcr.yml) publishes images separately from deployment. The existing `/docker-compose.yml` still builds the Dockerfile. Switch to `/docker-compose.ghcr.yml` only when ready. Both files use the same service, mount paths, volume keys and password variable.

### Publish an image

1. **Before pushing to a branch watched by Coolify**, disable automatic deployments on the existing resource if you want a maintenance window. Check any other deployment webhooks too. A Git push can trigger Coolify independently of this workflow.
2. Once the workflow is on the default branch, open **Actions → Publish GHCR image → Run workflow** and select the trusted revision. Publishing a GitHub release also runs it. The job uses the repository's `GITHUB_TOKEN` with package write access. No Coolify API token is needed.
3. GitHub builds and tests on native Linux amd64 and arm64 runners. Each architecture gets a staging tag. Once both pass, the workflow publishes a combined `sha-<full-commit>` tag and, for releases like `v1.2.3`, the release tag. It never publishes `latest`.
4. Copy the combined **OPENCODE_BOX_IMAGE** value from the successful run summary. It looks like `ghcr.io/xleotranx/opencode-box@sha256:<64 hex digits>`. Use the digest to keep redeploys on the same image even after a rebuild.
5. Check the package visibility on GitHub. For anonymous pulls, make the package public if appropriate. For private packages, configure [GHCR read access](https://docs.github.com/en/packages/working-with-a-github-packages-registry/working-with-the-container-registry) on the deployment host. Verify the host can pull the exact digest before switching.

### Switch an existing Coolify deployment

- Finish running tasks and schedule a brief interruption. Record the current Git revision, settings, domain and actual volume names. Back up both volumes with writes stopped and verify the backup. Keep the current password and environment variables.
- Edit the **same Coolify resource**. Keep the Docker Compose build pack, base directory, service `opencode` and domain. Set `OPENCODE_BOX_IMAGE` to the full digest reference and change only the Compose file path to `/docker-compose.ghcr.yml`. Reload the definition and review the generated settings before deploying.
- Confirm the existing volumes still map to `opencode-home` at `/home/dev` and `opencode-workspace` at `/workspace`. Coolify can prefix actual names with the resource ID. Stop if either mapping changes. Never delete volumes or run two servers against the same home.
- Deploy and check sign-in, existing sessions and repositories. In the Coolify terminal, run `command -v opencode` and `opencode --version`. Existing home-installed binaries can take precedence over the bundled versions.

**Rollback** by restoring the previous working image digest, or select `/docker-compose.yml` and rebuild the previous working Git revision on the same resource. Keep the same volumes. Replacing an image does not reverse application data migrations. If the older version cannot read the data, recover from a verified backup with the service stopped.

## Build from the Dockerfile in Coolify

1. Select the repository and branch containing these changes. For an existing deployment, keep the same Coolify resource and volumes.
2. Choose the **Docker Compose** build pack and set the Compose file to `/docker-compose.yml`. Leave the start command empty. The local launcher is for laptops only.
3. In **Domains**, select the `opencode` service and route your HTTPS domain to internal port **4096**, for example `https://code.example.com:4096`. Skip this step if Coolify already generated the correct route. No host port mapping is needed.
4. Under **Environment Variables**, keep the generated `SERVICE_PASSWORD_64_OPENCODE`. For fast startup, set `OPENCODE_AUTO_UPGRADE=0` if an old deployment still has it enabled. Leave `OPENCODE_VERSION` and `MISE_VERSION` empty unless you need overrides.
5. Click **Deploy**. Open the HTTPS domain without the internal port and sign in as `opencode` with the generated password.

**Optional memory MCP** — set `OPENCODE_CONFIG=/etc/opencode/memory.json` in Coolify and redeploy. Open **Terminal** for the service and run `opencode mcp list`. Allow a few seconds for the connection. The preset shares memory across projects in this box.

For automatic repository setup, set `REPOS=owner/repo,owner/another`. See [Coolify’s Compose documentation](https://coolify.io/docs/applications/builds/docker-compose) for domain routing and generated credentials.

## Start locally

Use Docker with BuildKit and a recent Compose plugin on Linux amd64 or arm64, including Docker Desktop. From the repository root, run

```sh
./start.sh
docker compose exec opencode opencode service get password
```

Open [localhost:4096](http://127.0.0.1:4096) and sign in as **opencode** with the displayed password. Keep it private. OpenCode creates it on first use and saves it in the home volume. Compose may warn about an unset Coolify password variable. That is expected locally.

The launcher builds the image, binds only to loopback, waits for health and prints the address. Use `BOX_PORT=8080 ./start.sh` if 4096 is busy. Run `docker compose stop` to stop the service and `./start.sh` to start it again. The base Compose file leaves host ports closed for reverse proxies. Use HTTPS for remote access.

## Optional local memory

To share a persistent knowledge graph across projects in this box, run

```sh
OPENCODE_CONFIG=/etc/opencode/memory.json ./start.sh
docker compose exec opencode opencode mcp list
```

Allow a few seconds for **memory** to connect. Set the same variable in `.env` or Coolify to keep it enabled across redeploys. If you already use a custom config, merge the [memory server entry](rootfs/etc/opencode/memory.json) into it. The image includes the locked npm dependencies, so startup requires no package downloads or API key.

Memory is disabled by default. Its data lives in `/home/dev/.local/share/opencode-box-memory.jsonl` and is shared by all projects using this preset. Keep secrets out of it. Remove the setting and recreate the service to disable the integration while retaining its data.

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

Fresh volumes use the image binaries in `/usr/local/bin`. BuildKit caches the two checksum-verified downloads and the MCP dependencies separately. The first build needs internet access. Repository cloning, model requests and installing additional tools may also require network access.

**Upgrade change** — automatic startup updates now default to off. Rebuild from an updated checkout to receive new bundled versions. Existing executables in `~/.opencode/bin/opencode` and `~/.local/bin/mise` still take precedence. To switch back to bundled versions, clear override settings, move those executables aside and restart. Keep the home volume to preserve credentials and sessions.

Set `OPENCODE_AUTO_UPGRADE=1` for the previous online install and update behavior. An explicit `OPENCODE_VERSION` requests a volume install or upgrade even with automatic updates off. Watch the startup log for failed upgrades.

## Shell Access & Persistence

- **Coolify:** Open your resource → **Terminal** tab → select the `opencode` container.
- **Docker Compose:** Run `docker compose exec opencode bash`.

You land in `/workspace` as user `dev` (`uid 1000`).

| Volume | Mount | Contents |
|---|---|---|
| `opencode-home` | `/home/dev` | OpenCode binary, config, service password, provider logins, session history, `mise` runtimes, and global user-space tools (`npm -g`, `~/.local/bin`) |
| `opencode-workspace` | `/workspace` | Cloned repositories and uncommitted project work |

## Installing Extra Runtimes (`mise`)

`mise` is bundled and activated across both interactive and non-interactive `bash` shells via `BASH_ENV=/etc/bash/mise.sh` and `/etc/mise/config.toml`:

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
| `OPENCODE_AUTO_UPGRADE` | `0` | Set to `1` to install and update a volume-managed OpenCode on startup |
| `OPENCODE_CONFIG` | unset | Additional OpenCode configuration path inside the container, e.g. `/etc/opencode/memory.json` |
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

Verify the Compose switch and rollback with `./scripts/test-migration.sh opencode-box:test`. This tests the two definitions using a local image and disposable Compose project, without contacting GHCR or Coolify. It checks volume identity, file persistence and password configuration. It does not test application upgrades between versions.

### Benchmark startup

Run `python3 scripts/benchmark.py opencode-box:test` after building. Pass multiple image tags to compare. The benchmark creates isolated anonymous volumes, times three fresh starts and three restarts with a configured password, then removes the test containers and volumes. It polls HTTP readiness every 100 ms. Build, pull, container creation, MCP discovery and model latency are outside the measurement.

## Security Best Practices

- Always serve the web UI and API behind HTTPS (handled automatically by Coolify's proxy, or via a reverse proxy such as Caddy/Nginx/Traefik).
- Scope `GH_TOKEN` with fine-grained permissions limited to the specific repositories you want the agent to access, and use revocable provider API keys.
- Enable branch protection on `main` and instruct the agent to work on feature branches.
- Set `OPENCODE_CONFIG_PROJECT_DISABLE=1` when inspecting untrusted third-party repositories.
- Never reuse the server password elsewhere; regenerate `SERVICE_PASSWORD_64_OPENCODE` (or rotate your secret) immediately if exposed.

## License

MIT — see [LICENSE](LICENSE).

## Daily updates on Coolify

Use a Coolify scheduled task in the existing `opencode` container to run
[`scripts/daily-update.sh`](scripts/daily-update.sh) once a day. Run it as
the container user with Bash. Keep `OPENCODE_AUTO_UPGRADE=0` to avoid a
second update mechanism. A nonempty `OPENCODE_VERSION` skips the task.

The task checks the stable v2 channel, verifies npm SHA-512 integrity and
tests the candidate's version before atomically replacing the home binary.
New CLI invocations use the replacement immediately. The running server
keeps its existing executable until a normal restart. No restart is scheduled.
The image digest stays pinned. Check the scheduled task history for errors.

To roll back, disable the scheduled task first. In the container run
`cd ~/.opencode/bin && mv -fT opencode.previous opencode` if a backup exists.
Restart only after active work finishes. This restores the previous executable
only. Keep independent backups of application data.
