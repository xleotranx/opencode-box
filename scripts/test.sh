#!/usr/bin/env bash
set -euo pipefail

IMAGE="${1:-opencode-box:test}"
CONTAINER="opencode-box-test-$$"
HOME_VOL="${CONTAINER}-home"
WORKSPACE_VOL="${CONTAINER}-workspace"
TEST_PORT="${TEST_PORT:-14096}"
URL="http://127.0.0.1:${TEST_PORT}"
PASSWORD="$(openssl rand -hex 32)"
WORK_DIR="$(mktemp -d)"

BOLD=$'\033[1m' GREEN=$'\033[32m' RED=$'\033[31m' RESET=$'\033[0m'

heading() { printf '\n  %s%s%s\n' "$BOLD" "$*" "$RESET"; }
ok() { printf '  %s✔%s %s\n' "$GREEN" "$RESET" "$*"; }
die() {
	printf '  %s✖%s %s\n' "$RED" "$RESET" "$*" >&2
	exit 1
}

cd "$(dirname "$0")/.."
trap cleanup EXIT

main() {
	preflight
	if [ "$#" -eq 0 ]; then
		heading "Building $IMAGE"
		docker build -t "$IMAGE" .
	fi

	heading "Testing $IMAGE"
	check_passthrough
	check_offline
	check_refusals

	heading "Server"
	start_container
	check_authentication
	check_web_ui
	check_pairing

	heading "Agent"
	check_shell_and_tools
	check_mise
	check_terminal
	check_restart
	check_stop

	heading "Secrets & Read-only"
	check_password_file_and_readonly
	check_generated_password

	heading "All tests passed for $IMAGE"
}

preflight() {
	local cmd
	for cmd in docker curl jq openssl; do
		command -v "$cmd" >/dev/null 2>&1 || die "required tool '$cmd' is not installed"
	done
	docker info >/dev/null 2>&1 || die "Docker daemon is not running or unreachable"
}

check_passthrough() {
	local out
	out="$(docker run --rm "$IMAGE" node --version)"
	[[ "$out" == v* ]] || die "passthrough node --version returned '$out', expected v*"
	ok "command passthrough works (node $out)"
}

check_offline() {
	local name="$CONTAINER-offline"
	docker run -d --name "$name" --network none --read-only --tmpfs /tmp:exec \
		-v /home/dev -v /workspace -e OPENCODE_CONFIG=/etc/opencode/memory.json \
		--health-interval 1s --health-start-period 5s "$IMAGE" >/dev/null
	wait_healthy "$name" 20
	docker exec "$name" mise --version >/dev/null
	# The MCP catalog can finish loading after the HTTP server is ready.
	for _ in $(seq 15); do
		if docker exec "$name" opencode mcp list | grep -Eq 'memory +connected'; then
			docker rm -fv "$name" >/dev/null
			ok "fresh offline boot with bundled mise and local memory MCP"
			return
		fi
		sleep 1
	done
	die "memory MCP did not connect offline"
}

check_refusals() {
	docker run --rm -e OPENCODE_PASSWORD=hunter2 "$IMAGE" >/dev/null 2>&1 \
		&& die "the server started with a password of 7 characters"
	docker run --rm -e OPENCODE_PASSWORD="$PASSWORD" -e OPENCODE_SERVER_PASSWORD="$PASSWORD" "$IMAGE" >/dev/null 2>&1 \
		&& die "the server started with both OPENCODE_PASSWORD and OPENCODE_SERVER_PASSWORD set"
	docker run --rm -e OPENCODE_PORT=0 "$IMAGE" >/dev/null 2>&1 \
		&& die "the server started with OPENCODE_PORT=0"
	docker run --rm --read-only --tmpfs /home/dev:uid=1000,gid=1000,noexec --tmpfs /workspace:uid=1000,gid=1000 --tmpfs /tmp:noexec "$IMAGE" >/dev/null 2>&1 \
		&& die "the server started with /tmp and /home/dev mounted noexec"
	docker run --rm -e OPENCODE_VERSION=--bad "$IMAGE" >/dev/null 2>&1 \
		&& die "the server started with invalid OPENCODE_VERSION=--bad"
	docker run --rm -e OPENCODE_CORS_ORIGIN='*' "$IMAGE" >/dev/null 2>&1 \
		&& die "the server started with wildcard OPENCODE_CORS_ORIGIN=*"
	docker run --rm -e OPENCODE_AUTO_UPGRADE=maybe "$IMAGE" >/dev/null 2>&1 \
		&& die "the server started with invalid OPENCODE_AUTO_UPGRADE=maybe"
	ok "refuses short password, conflicting password env vars, invalid port, noexec temp dirs, and unsafe config values"
}

start_container() {
	docker volume create "$HOME_VOL" >/dev/null
	docker volume create "$WORKSPACE_VOL" >/dev/null
	docker run -d --name "$CONTAINER" -p "${URL#http://}:4097" \
		-v "$HOME_VOL:/home/dev" -v "$WORKSPACE_VOL:/workspace" \
		--read-only --tmpfs /tmp:rw,nosuid,nodev,exec,size=512m \
		--pids-limit 512 \
		--cap-drop ALL --security-opt no-new-privileges:true \
		-e TZ=Asia/Ho_Chi_Minh \
		-e OPENCODE_PASSWORD="$PASSWORD" -e OPENCODE_PORT=4097 \
		--health-interval 2s --health-start-period 5s "$IMAGE" >/dev/null
	wait_healthy "$CONTAINER" "${FIRST_BOOT_TIMEOUT:-600}"
	version="$(docker exec "$CONTAINER" opencode --version)"
	version="${version#opencode v}"
	ok "healthy on OPENCODE_PORT with read_only rootfs, pids_limit, cap_drop=ALL, no-new-privileges, and OpenCode v$version"
}

check_authentication() {
	local path code
	for path in /api/info /api/session /api/shell; do
		code="$(curl -s -m 10 -o /dev/null -w '%{http_code}' "$URL$path")"
		[ "$code" = 401 ] || die "GET $path without the password answers $code, expected 401"
	done
	code="$(curl -s -m 10 -o /dev/null -w '%{http_code}' -u "opencode:wrong-$PASSWORD" "$URL/api/info")"
	[ "$code" = 401 ] || die "GET /api/info with a wrong password answers $code, expected 401"
	[ "$(api GET /api/info | jq -r .version)" = "$version" ] || die "GET /api/info with OPENCODE_PASSWORD does not report version $version"
	ok "API returns 401 without/wrong password and version $version with valid password"
}

check_web_ui() {
	local headers
	headers="$(curl -s -m 10 -o /dev/null -D - "$URL/" | tr -d '\r' | tr '[:upper:]' '[:lower:]')"
	[[ "$headers" == *"content-type: text/html"* ]] || die "GET / does not return the web UI: $headers"
	ok "web UI is served"
}

check_pairing() {
	local link token code
	link="$(docker exec "$CONTAINER" opencode pair --url https://opencode.example.com | grep -o 'https://opencode\.example\.com/auth/connect/[A-Za-z0-9_-]*' | head -n 1)"
	[ -n "$link" ] || die "opencode pair prints no link to https://opencode.example.com/auth/connect/"
	token="$(curl -s -m 10 -H 'accept: application/json' "$URL/auth/connect/${link##*/}" | jq -r .token)"
	[ "$(curl -s -m 10 -u "opencode:$token" "$URL/api/info" | jq -r .version)" = "$version" ] || die "opencode pair link does not sign in"
	code="$(curl -s -m 10 -o /dev/null -w '%{http_code}' -H 'accept: application/json' "$URL/auth/connect/${link##*/}")"
	[ "$code" = 401 ] || die "reusing a pairing link answered $code, expected 401"
	[ "$(docker exec "$CONTAINER" pgrep -f 'opencode serve' | wc -l | tr -d ' ')" = 1 ] || die "opencode pair started a second server"
	ok "opencode pair issues a one-time link and attaches to the running server"
}

check_shell_and_tools() {
	local output
	output="$(shell '
		printf "%s\n" "$SHELL"
		id -u
		command -v sudo >/dev/null 2>&1 && echo has-sudo || echo no-sudo
		printenv OPENCODE_PASSWORD >/dev/null 2>&1 && echo has-pw || echo no-pw
		for cmd in node python3 git gh rg jq ssh mise unzip xz zstd less patch file; do command -v "$cmd" >/dev/null; done && echo tools-ok
		touch /workspace/.probe && rm /workspace/.probe && echo workspace-ok
		test -r /etc/opencode/opencode.json && test -r /etc/opencode/environment.md && echo instructions-ok
		printf "%s:%s:%s\n" "$(date +%z)" "$LANG" "$GIT_TERMINAL_PROMPT"
		touch /etc/.ro-probe 2>/dev/null && echo rootfs-rw || echo rootfs-ro
		[ -z "$(find / -xdev -perm /6000 -type f 2>/dev/null)" ] && echo no-suid || echo has-suid
		git config --get protocol.ext.allow || true
	')"
	[ "$output" = $'/bin/bash\n1000\nno-sudo\nno-pw\ntools-ok\nworkspace-ok\ninstructions-ok\n+0700:C.UTF-8:0\nrootfs-ro\nno-suid\nnever' ] \
		|| die "shell environment check failed: '$output'"

	output="$(shell 'printf "protocol=https\nhost=github.com\n" | GH_TOKEN=token git credential fill | grep password')"
	[ "$output" = password=token ] || die "git credential helper returned '$output', expected password=token"
	ok "agent shell runs as uid 1000 without sudo/password env, all tools & /etc/gitconfig work"
}

check_mise() {
	local output
	output="$(shell 'yq --version >/dev/null 2>&1; mise where yq')"
	[[ "$output" == /home/dev/* ]] || die "auto-installed yq reported '$output', expected path inside /home/dev/"
	output="$(shell 'MISE_SHELL=bash bash -c "shfmt --version >/dev/null 2>&1; mise where shfmt"')"
	[[ "$output" == /home/dev/* ]] || die "nested subshell auto-installed shfmt reported '$output', expected path inside /home/dev/"
	ok "mise auto-installs missing registry CLI tools into /home/dev (including nested subshells)"
}

check_terminal() {
	local status
	status="$(api POST /api/pty '{}' | jq -r .data.status)"
	[ "$status" = running ] || die "terminal status is '$status', expected running"
	docker exec "$CONTAINER" sh -c 'grep -q "watcher started.*backend=inotify" ~/.local/share/opencode/log/*' \
		|| die "the file watcher did not start with inotify"
	ok "terminal starts and file watcher runs on inotify"
}

check_restart() {
	local session
	session="$(api POST /api/session '{}' | jq -r .data.id)"
	docker restart -t 20 "$CONTAINER" >/dev/null
	wait_healthy "$CONTAINER" 60
	[ "$(api GET "/api/session/$session" | jq -r .data.id)" = "$session" ] || die "session $session disappeared after restart"
	ok "restart preserves session in /home/dev"
}

check_stop() {
	local code
	SECONDS=0
	docker stop -t 20 "$CONTAINER" >/dev/null
	code="$(docker inspect -f '{{.State.ExitCode}}' "$CONTAINER")"
	[ "$code" = 143 ] || die "container exited with $code on docker stop, expected 143"
	[ "$SECONDS" -lt 10 ] || die "docker stop took ${SECONDS}s, expected <10s"
	ok "docker stop exits cleanly on SIGTERM (143) in ${SECONDS}s"
}

check_password_file_and_readonly() {
	printf '%s\r\n' "$PASSWORD" > "$WORK_DIR/password"
	chmod 0444 "$WORK_DIR/password"
	docker run -d --name "$CONTAINER-file" --read-only \
		-v "$HOME_VOL:/home/dev" -v "$WORKSPACE_VOL:/workspace" \
		-v "$WORK_DIR/password:/run/secrets/password:ro" \
		--cap-drop ALL --security-opt no-new-privileges:true \
		-e OPENCODE_AUTO_UPGRADE=0 \
		-e OPENCODE_PASSWORD_FILE=/run/secrets/password \
		--health-interval 2s --health-start-period 2s "$IMAGE" >/dev/null
	wait_healthy "$CONTAINER-file" 60
	[ "$(docker exec "$CONTAINER-file" opencode service get password)" = "$PASSWORD" ] \
		|| die "server did not load password from OPENCODE_PASSWORD_FILE"
	# docker exec inherits Docker's original env, not the running server's.
	docker exec "$CONTAINER-file" sh -ec '
		pid=$(pgrep -xo opencode)
		grep -zq "^HOME=" "/proc/$pid/environ"
		! grep -zq "^OPENCODE_PASSWORD_FILE=" "/proc/$pid/environ"
	' \
		|| die "OPENCODE_PASSWORD_FILE remained exported in container environment"
	docker exec "$CONTAINER-file" sh -c 'ls /home/dev/.tmp/.bun-*.so' >/dev/null \
		|| die "server did not unpack runtime libraries into /home/dev/.tmp under read-only rootfs"
	docker rm -f "$CONTAINER-file" >/dev/null
	ok "OPENCODE_PASSWORD_FILE (CRLF-safe, unset from env) and --read-only fallback (/home/dev/.tmp) work"
}

check_generated_password() {
	local generated
	# Start with an empty home, independent of prior service state.
	docker volume create "$CONTAINER-generated-home" >/dev/null
	docker run -d --name "$CONTAINER-generated" \
		-v "$CONTAINER-generated-home:/home/dev" -v "$WORKSPACE_VOL:/workspace" \
		--cap-drop ALL --security-opt no-new-privileges:true \
		-e OPENCODE_AUTO_UPGRADE=0 \
		--health-interval 2s --health-start-period 2s "$IMAGE" >/dev/null
	wait_healthy "$CONTAINER-generated" 60
	generated="$(docker exec "$CONTAINER-generated" opencode service get password)"
	[ "${#generated}" = 43 ] || die "generated password has ${#generated} chars, expected 43"
	docker logs "$CONTAINER-generated" 2>&1 | grep -qF "$generated" && die "logs exposed generated password"
	docker restart -t 20 "$CONTAINER-generated" >/dev/null
	wait_healthy "$CONTAINER-generated" 60
	[ "$(docker exec "$CONTAINER-generated" opencode service get password)" = "$generated" ] \
		|| die "restart changed the generated password"
	docker rm -f "$CONTAINER-generated" >/dev/null
	ok "auto-generated 43-char password stays out of logs and persists across restarts"
}

wait_healthy() {
	local name="$1" timeout="${2:-60}" status health
	for _ in $(seq "$timeout"); do
		status="$(docker inspect -f '{{.State.Status}}' "$name" 2>/dev/null || true)"
		if [ "$status" = exited ] || [ "$status" = dead ]; then
			die "$name exited unexpectedly: $(docker logs "$name" 2>&1 | tail -n 10)"
		fi
		health="$(docker inspect -f '{{.State.Health.Status}}' "$name" 2>/dev/null || true)"
		[ "$health" = healthy ] && return 0
		sleep 1
	done
	die "$name did not become healthy: $(docker logs "$name" 2>&1 | tail -n 10)"
}

api() {
	local method="$1" path="$2" body="${3:-}"
	local -a args=(-s -m 30 -u "opencode:$PASSWORD" -X "$method" -H 'content-type: application/json')
	if [ -n "$body" ]; then
		args+=(-d "$body")
	fi
	curl "${args[@]}" "$URL$path"
}

shell() {
	local id
	id="$(api POST /api/shell "$(jq -n --arg command "$1" '{command: $command}')" | jq -r .data.id)"
	for _ in $(seq 180); do
		[ "$(api GET "/api/shell/$id" | jq -r .data.status)" = running ] || break
		sleep 1
	done
	api GET "/api/shell/$id/output" | jq -r .data.output
}

cleanup() {
	docker rm -fv "$CONTAINER-offline" >/dev/null 2>&1 || true
	docker rm -f "$CONTAINER" "$CONTAINER-file" "$CONTAINER-generated" >/dev/null 2>&1 || true
	docker volume rm -f "$CONTAINER-generated-home" "$HOME_VOL" "$WORKSPACE_VOL" >/dev/null 2>&1 || true
	rm -rf "$WORK_DIR"
}

main "$@"
