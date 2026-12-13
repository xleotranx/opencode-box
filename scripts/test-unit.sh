#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
REPO_ROOT="$(pwd)"
WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

BOLD=$'\033[1m' GREEN=$'\033[32m' RED=$'\033[31m' RESET=$'\033[0m'
PASS_COUNT=0

heading() { printf '\n  %s%s%s\n' "$BOLD" "$*" "$RESET"; }
ok() {
	PASS_COUNT=$((PASS_COUNT + 1))
	printf '  %s✔%s %s\n' "$GREEN" "$RESET" "$*"
}
die() {
	printf '  %s✖%s %s\n' "$RED" "$RESET" "$*" >&2
	exit 1
}

run_ep() {
	OPENCODE_BOX_SOURCE_ONLY=1 /bin/sh -eu -c '. "$1"; shift; eval "$1"' _ "$REPO_ROOT/entrypoint.sh" "$1"
}

assert_ep_ok() {
	local desc="$1" cmd="$2" expected="${3:-}"
	local out
	if ! out="$(run_ep "$cmd" 2>&1)"; then
		die "$desc: expected success, got error: $out"
	fi
	if [ -n "$expected" ] && [ "$out" != "$expected" ]; then
		die "$desc: expected '$expected', got '$out'"
	fi
	ok "$desc"
}

assert_ep_fail() {
	local desc="$1" cmd="$2"
	if run_ep "$cmd" >/dev/null 2>&1; then
		die "$desc: expected failure, but succeeded"
	fi
	ok "$desc"
}

main() {
	heading "Static syntax & config checks"
	for f in start.sh entrypoint.sh rootfs/usr/local/bin/healthcheck.sh rootfs/etc/profile.d/opencode-box.sh; do
		sh -n "$f" || die "sh -n failed for $f"
	done
	for f in rootfs/etc/bash/mise.sh scripts/test.sh scripts/test-unit.sh; do
		bash -n "$f" || die "bash -n failed for $f"
	done
	jq empty rootfs/etc/opencode/*.json mcp/package*.json || die "invalid JSON in rootfs/etc/opencode/opencode.json"
	ok "POSIX sh, bash syntax, and JSON config are valid"

	heading "entrypoint.sh: port, bool, version, CORS"
	assert_ep_ok "check_port accepts 1" "OPENCODE_PORT=1; check_port"
	assert_ep_ok "check_port accepts 4096" "OPENCODE_PORT=4096; check_port"
	assert_ep_ok "check_port accepts 65535" "OPENCODE_PORT=65535; check_port"
	assert_ep_fail "check_port rejects 0" "OPENCODE_PORT=0; check_port"
	assert_ep_fail "check_port rejects 65536" "OPENCODE_PORT=65536; check_port"
	assert_ep_fail "check_port rejects -1" "OPENCODE_PORT=-1; check_port"
	assert_ep_fail "check_port rejects abc" "OPENCODE_PORT=abc; check_port"
	assert_ep_fail "check_port rejects leading zero 04096" "OPENCODE_PORT=04096; check_port"

	assert_ep_ok "parse_bool empty uses default" 'parse_bool F "" 1' "1"
	assert_ep_ok "parse_bool true -> 1" 'parse_bool F true 0' "1"
	assert_ep_ok "parse_bool yes -> 1" 'parse_bool F yes 0' "1"
	assert_ep_ok "parse_bool false -> 0" 'parse_bool F false 1' "0"
	assert_ep_ok "parse_bool off -> 0" 'parse_bool F off 1' "0"
	assert_ep_fail "parse_bool rejects maybe" 'parse_bool F maybe 1'

	assert_ep_ok "validate_version accepts semver" 'validate_version OPENCODE_VERSION 2.3.2'
	assert_ep_ok "validate_version accepts prerelease+build" 'validate_version OPENCODE_VERSION 2.3.2-rc.1+build4'
	assert_ep_ok "validate_version accepts MISE_VERSION with leading v" 'validate_version MISE_VERSION v2026.1.0'
	assert_ep_fail "validate_version rejects --flag" 'validate_version OPENCODE_VERSION --flag'
	assert_ep_fail "validate_version rejects path traversal" 'validate_version OPENCODE_VERSION 1.0/../x'
	assert_ep_fail "validate_version rejects shell metachar" 'validate_version OPENCODE_VERSION "1.0;id"'
	assert_ep_fail "validate_version rejects empty" 'validate_version OPENCODE_VERSION ""'

	assert_ep_ok "normalize_version strips opencode v prefix" 'normalize_version "opencode v2.3.2"' "2.3.2"
	assert_ep_ok "normalize_version strips leading v" 'normalize_version "v2.3.2"' "2.3.2"
	assert_ep_ok "normalize_version keeps plain version" 'normalize_version "2.3.2"' "2.3.2"

	assert_ep_ok "validate_cors_origin accepts https" 'validate_cors_origin "https://app.example.com"'
	assert_ep_ok "validate_cors_origin accepts http localhost with port" 'validate_cors_origin "http://localhost:3000"'
	assert_ep_fail "validate_cors_origin rejects wildcard" 'validate_cors_origin "*"'
	assert_ep_fail "validate_cors_origin rejects flag injection" 'validate_cors_origin "--hostname"'
	assert_ep_fail "validate_cors_origin rejects ftp scheme" 'validate_cors_origin "ftp://example.com"'
	assert_ep_fail "validate_cors_origin rejects whitespace" 'validate_cors_origin "https://a b.com"'
	assert_ep_fail "validate_cors_origin rejects empty host" 'validate_cors_origin "https://"'

	heading "entrypoint.sh: password resolution"
	local valid_pw="0123456789abcdef0123456789abcdef"
	assert_ep_ok "resolve_password accepts 32-char password and unsets env" \
		"export OPENCODE_PASSWORD='$valid_pw'; resolve_password; printf '%s:%s:%s:%s' \"\$PASSWORD\" \"\${OPENCODE_PASSWORD-unset}\" \"\${OPENCODE_SERVER_PASSWORD-unset}\" \"\${OPENCODE_PASSWORD_FILE-unset}\"" \
		"${valid_pw}:unset:unset:unset"

	printf '%s\r\n' "$valid_pw" > "$WORK_DIR/pw_crlf"
	assert_ep_ok "resolve_password reads CRLF file, strips CR, and unsets OPENCODE_PASSWORD_FILE" \
		"export OPENCODE_PASSWORD_FILE='$WORK_DIR/pw_crlf'; resolve_password; printf '%s:%s' \"\$PASSWORD\" \"\${OPENCODE_PASSWORD_FILE-unset}\"" \
		"${valid_pw}:unset"

	assert_ep_fail "resolve_password rejects <32 chars" "export OPENCODE_PASSWORD=shortpw; resolve_password"
	assert_ep_fail "resolve_password rejects 32 spaces" "export OPENCODE_PASSWORD='                                '; resolve_password"
	assert_ep_fail "resolve_password rejects embedded newline" "export OPENCODE_PASSWORD='0123456789abcdef
0123456789abcdef'; resolve_password"
	assert_ep_fail "resolve_password rejects conflicting sources" "export OPENCODE_PASSWORD='$valid_pw' OPENCODE_SERVER_PASSWORD='$valid_pw'; resolve_password"
	assert_ep_fail "resolve_password rejects directory path" "export OPENCODE_PASSWORD_FILE='$WORK_DIR'; resolve_password"

	heading "entrypoint.sh: URL redaction, repo parsing, temp probe"
	assert_ep_ok "redact_url strips user:pass" 'redact_url "https://user:secret@github.com/org/repo.git"' "https://***@github.com/org/repo.git"
	assert_ep_ok "redact_url strips token" 'redact_url "https://ghp_secret@github.com/org/repo.git"' "https://***@github.com/org/repo.git"
	assert_ep_ok "redact_url keeps clean HTTPS" 'redact_url "https://github.com/org/repo.git"' "https://github.com/org/repo.git"
	assert_ep_ok "redact_url keeps SCP SSH" 'redact_url "git@github.com:org/repo.git"' "git@github.com:org/repo.git"

	assert_ep_ok "parse_repo expands owner/repo" 'parse_repo "octocat/hello-world"' $'https://github.com/octocat/hello-world.git\thello-world'
	assert_ep_ok "parse_repo handles owner/repo.git without .git.git" 'parse_repo "octocat/hello-world.git"' $'https://github.com/octocat/hello-world.git\thello-world'
	assert_ep_ok "parse_repo strips trailing slash on HTTPS" 'parse_repo "https://github.com/org/repo/"' $'https://github.com/org/repo\trepo'
	assert_ep_ok "parse_repo accepts ssh:// URL" 'parse_repo "ssh://git@github.com/org/repo.git"' $'ssh://git@github.com/org/repo.git\trepo'
	assert_ep_ok "parse_repo accepts git@host:path" 'parse_repo "git@github.com:org/repo.git"' $'git@github.com:org/repo.git\trepo'

	assert_ep_fail "parse_repo rejects flag injection" 'parse_repo "--upload-pack=id://x"'
	assert_ep_fail "parse_repo rejects file:// scheme" 'parse_repo "file:///etc/passwd"'
	assert_ep_fail "parse_repo rejects ext:: scheme" 'parse_repo "ext::sh -c id://x"'
	assert_ep_fail "parse_repo rejects insecure http:// scheme" 'parse_repo "http://example.com/a/b.git"'
	assert_ep_fail "parse_repo rejects .. target name" 'parse_repo "https://github.com/org/.."'
	assert_ep_fail "parse_repo rejects leading-dash target name" 'parse_repo "https://github.com/org/-bad"'
	assert_ep_fail "parse_repo rejects traversal shorthand" 'parse_repo "owner/../evil"'

	local probe_dir="$WORK_DIR/probe"
	mkdir -p "$probe_dir"
	assert_ep_ok "can_execute_in succeeds and leaves no probe files" \
		"can_execute_in '$probe_dir' && ls -A '$probe_dir'" ""

	heading "rootfs: mise.sh, profile.d, healthcheck.sh"
	test_mise_sh
	test_profile_d
	test_healthcheck_sh

	heading "All $PASS_COUNT unit checks passed"
}

test_mise_sh() {
	local bin_dir="$WORK_DIR/mise_bin" cache_home="$WORK_DIR/cache" log_file="$WORK_DIR/mise_calls.log"
	mkdir -p "$bin_dir" "$cache_home"
	cat > "$bin_dir/mise" <<'EOF'
#!/usr/bin/env bash
set -eu
printf '%s\n' "$*" >> "$MISE_TEST_LOG"
case "${1:-}" in
	activate)
		printf 'export MISE_SHELL=bash\n'
		;;
	hook-not-found)
		if [ "${4:-}" = "--" ] && [ "${5:-}" = "faketool" ]; then
			exit 0
		fi
		exit 1
		;;
	hook-env)
		cat > "$MISE_TEST_BIN/faketool" <<'TOOL'
#!/usr/bin/env sh
echo "faketool:$*"
TOOL
		chmod +x "$MISE_TEST_BIN/faketool"
		printf 'export PATH="%s"\n' "$PATH"
		;;
esac
EOF
	chmod +x "$bin_dir/mise"

	# 1. Non-interactive normal command: ZERO mise forks
	: > "$log_file"
	PATH="$bin_dir:/usr/bin:/bin" MISE_TEST_LOG="$log_file" MISE_TEST_BIN="$bin_dir" \
		bash -c '. ./rootfs/etc/bash/mise.sh; true'
	[ ! -s "$log_file" ] || die "non-interactive mise.sh called mise on normal command: $(cat "$log_file")"
	ok "non-interactive mise.sh incurs 0 mise forks on startup"

	# 2. command_not_found_handle works in top-level AND nested MISE_SHELL=bash subshell
	rm -f "$bin_dir/faketool"
	local out
	if [ "${BASH_VERSINFO[0]}" -ge 4 ]; then
		out="$(PATH="$bin_dir:/usr/bin:/bin" MISE_TEST_LOG="$log_file" MISE_TEST_BIN="$bin_dir" \
			MISE_SHELL=bash bash -c '. ./rootfs/etc/bash/mise.sh; faketool hi')"
	else
		out="$(PATH="$bin_dir:/usr/bin:/bin" MISE_TEST_LOG="$log_file" MISE_TEST_BIN="$bin_dir" \
			MISE_SHELL=bash bash -c '. ./rootfs/etc/bash/mise.sh; declare -F command_not_found_handle >/dev/null && command_not_found_handle faketool hi')"
	fi
	[ "$out" = "faketool:hi" ] || die "nested MISE_SHELL=bash subshell command_not_found_handle returned '$out'"
	ok "command_not_found_handle works in nested MISE_SHELL=bash subshells"

	# 3. Unknown command returns 127 cleanly
	local rc=0
	if [ "${BASH_VERSINFO[0]}" -ge 4 ]; then
		PATH="$bin_dir:/usr/bin:/bin" MISE_TEST_LOG="$log_file" MISE_TEST_BIN="$bin_dir" \
			bash -c '. ./rootfs/etc/bash/mise.sh; totally_unknown_cmd_xyz' >/dev/null 2>&1 || rc=$?
	else
		PATH="$bin_dir:/usr/bin:/bin" MISE_TEST_LOG="$log_file" MISE_TEST_BIN="$bin_dir" \
			bash -c '. ./rootfs/etc/bash/mise.sh; command_not_found_handle totally_unknown_cmd_xyz' >/dev/null 2>&1 || rc=$?
	fi
	[ "$rc" -eq 127 ] || die "unknown command returned $rc, expected 127"
	ok "unknown command returns 127 without infinite recursion"

	# 4. Interactive activation cache created, reused, and invalidated when binary is newer
	: > "$log_file"
	PATH="$bin_dir:/usr/bin:/bin" MISE_SHELL="" XDG_CACHE_HOME="$cache_home" MISE_TEST_LOG="$log_file" MISE_TEST_BIN="$bin_dir" \
		bash -ic '. ./rootfs/etc/bash/mise.sh' </dev/null 2>/dev/null
	local calls
	calls="$(grep -c '^activate bash$' "$log_file" || true)"
	[ "$calls" = "1" ] || die "expected 1 activate call on cold cache, got $calls"

	PATH="$bin_dir:/usr/bin:/bin" MISE_SHELL="" XDG_CACHE_HOME="$cache_home" MISE_TEST_LOG="$log_file" MISE_TEST_BIN="$bin_dir" \
		bash -ic '. ./rootfs/etc/bash/mise.sh' </dev/null 2>/dev/null
	calls="$(grep -c '^activate bash$' "$log_file" || true)"
	[ "$calls" = "1" ] || die "expected cache hit (still 1 activate call), got $calls"

	touch -t 202001010000 "$cache_home/opencode-box/mise-activate.bash"
	PATH="$bin_dir:/usr/bin:/bin" MISE_SHELL="" XDG_CACHE_HOME="$cache_home" MISE_TEST_LOG="$log_file" MISE_TEST_BIN="$bin_dir" \
		bash -ic '. ./rootfs/etc/bash/mise.sh' </dev/null 2>/dev/null
	calls="$(grep -c '^activate bash$' "$log_file" || true)"
	[ "$calls" = "2" ] || die "expected cache invalidation when mise binary is newer (2 calls), got $calls"
	ok "interactive mise activation cache creates, hits, and invalidates on binary update"
}

test_profile_d() {
	local out
	out="$(PATH=/usr/bin:/bin /bin/sh -c '. ./rootfs/etc/profile.d/opencode-box.sh; . ./rootfs/etc/profile.d/opencode-box.sh; printf "%s" "$PATH"')"
	[ "$out" = "/home/dev/.local/share/mise/shims:/home/dev/.local/bin:/home/dev/.npm-global/bin:/usr/bin:/bin" ] \
		|| die "profile.d PATH was not idempotent or wrong order: '$out'"
	ok "profile.d/opencode-box.sh prepends PATH idempotently in exact order"
}

test_healthcheck_sh() {
	local hc_bin="$WORK_DIR/hc_bin"
	mkdir -p "$hc_bin"
	cat > "$hc_bin/curl" <<'EOF'
#!/usr/bin/env sh
printf '%s' "${FAKE_HTTP_CODE:-000}"
EOF
	chmod +x "$hc_bin/curl"

	local code rc
	for code in 200 401; do
		PATH="$hc_bin:/usr/bin:/bin" FAKE_HTTP_CODE="$code" ./rootfs/usr/local/bin/healthcheck.sh \
			|| die "healthcheck.sh failed on HTTP $code"
	done
	for code in 500 000; do
		rc=0
		PATH="$hc_bin:/usr/bin:/bin" FAKE_HTTP_CODE="$code" ./rootfs/usr/local/bin/healthcheck.sh || rc=$?
		[ "$rc" -ne 0 ] || die "healthcheck.sh succeeded unexpectedly on HTTP $code"
	done
	ok "healthcheck.sh passes on 200/401 and fails on 500/000"
}

main "$@"
