#!/bin/sh
# Rootless container entrypoint for opencode-box.
# Installs/upgrades mise and OpenCode in /home/dev, prepares git and repos,
# configures service auth, and starts `opencode serve --service`.
set -eu

HOME_DIR=/home/dev
WORKSPACE_DIR=/workspace
TEMP_DIR="$HOME_DIR/.tmp"
OPENCODE_BIN="$HOME_DIR/.opencode/bin/opencode"
MISE_BIN="$HOME_DIR/.local/bin/mise"
MIN_PASSWORD_LENGTH=32

_NL="$(printf '\n.')"
_NL="${_NL%.}"
_CR="$(printf '\r')"
_WS="$(printf ' \t\r\n.')"
_WS="${_WS%.}"

log() {
	echo "[opencode-box] $*"
}

die() {
	echo "[opencode-box] ERROR: $*" >&2
	exit 1
}

trim() {
	_t="$1"
	_t="${_t#"${_t%%[!$_WS]*}"}"
	_t="${_t%"${_t##*[!$_WS]}"}"
	printf '%s' "$_t"
}

parse_bool() {
	case "$2" in
		"") printf '%s' "$3" ;;
		1|true|TRUE|True|yes|YES|Yes|on|ON|On) printf '1' ;;
		0|false|FALSE|False|no|NO|No|off|OFF|Off) printf '0' ;;
		*) die "$1 must be a boolean (0/1/true/false/yes/no), not '$2'" ;;
	esac
}

validate_version() {
	_vv_name="$1"
	_vv_val="$2"
	_vv_check="$_vv_val"
	if [ "$_vv_name" = "MISE_VERSION" ]; then
		_vv_check="${_vv_check#v}"
	fi
	case "$_vv_check" in
		[0-9]*)
			case "$_vv_check" in
				*..*|*[!0-9A-Za-z._+-]*)
					die "$_vv_name contains invalid version characters: '$_vv_val'"
					;;
			esac
			;;
		*)
			die "$_vv_name must be a valid version string, not '$_vv_val'"
			;;
	esac
}

normalize_version() {
	_nv="$(trim "$1")"
	_nv="${_nv#opencode }"
	_nv="${_nv#v}"
	printf '%s' "$_nv"
}

validate_cors_origin() {
	_co="$1"
	case "$_co" in
		""|"*"|-*|*[$_WS]*|*[[:cntrl:]]*)
			die "OPENCODE_CORS_ORIGIN entry is invalid: '$_co'"
			;;
		http://*|https://*)
			_co_host="${_co#*://}"
			_co_host="${_co_host%%/*}"
			case "$_co_host" in
				""|:*|*@*)
					die "OPENCODE_CORS_ORIGIN entry has an invalid host: '$_co'"
					;;
			esac
			;;
		*)
			die "OPENCODE_CORS_ORIGIN entries must start with http:// or https://, not '$_co'"
			;;
	esac
}

redact_url() {
	_ru="$1"
	case "$_ru" in
		*://*@*)
			_ru_scheme="${_ru%%://*}"
			_ru_after="${_ru#*://}"
			_ru_auth="${_ru_after%%/*}"
			case "$_ru_auth" in
				*@*)
					printf '%s://***@%s' "$_ru_scheme" "${_ru_after#*@}"
					return 0
					;;
			esac
			;;
	esac
	printf '%s' "$_ru"
}

download_https() {
	curl --proto '=https' --tlsv1.2 -fsSL \
		--connect-timeout 15 --max-time 120 \
		--retry 3 --retry-delay 2 \
		-o "$2" "$1" && [ -s "$2" ]
}

parse_repo() {
	_pr_raw="$(trim "$1")"
	[ -n "$_pr_raw" ] || return 1

	case "$_pr_raw" in
		-*|*[$_WS]*|*[[:cntrl:]]*)
			log "WARN: skipping unsafe repository entry '$(redact_url "$_pr_raw")'"
			return 1
			;;
		file://*|ext::*|http://*|git://*)
			log "WARN: skipping unsupported repository scheme '$(redact_url "$_pr_raw")'"
			return 1
			;;
		https://*|ssh://*)
			_pr_url="${_pr_raw%/}"
			_pr_rest="${_pr_url#*://}"
			_pr_host="${_pr_rest%%/*}"
			_pr_path="${_pr_rest#*/}"
			case "$_pr_host" in
				""|-*|*@)
					log "WARN: skipping invalid repository URL '$(redact_url "$_pr_url")'"
					return 1
					;;
			esac
			if [ "$_pr_rest" = "$_pr_host" ] || [ -z "$_pr_path" ]; then
				log "WARN: skipping repository URL without a path '$(redact_url "$_pr_url")'"
				return 1
			fi
			;;
		git@*:*)
			_pr_url="$_pr_raw"
			_pr_host="${_pr_url#git@}"
			_pr_host="${_pr_host%%:*}"
			_pr_path="${_pr_url#*:}"
			if [ -z "$_pr_host" ] || [ -z "$_pr_path" ]; then
				log "WARN: skipping invalid SSH repository entry '$_pr_url'"
				return 1
			fi
			case "$_pr_host" in
				-*)
					log "WARN: skipping invalid SSH repository host '$_pr_url'"
					return 1
					;;
			esac
			;;
		*/*)
			_pr_owner="${_pr_raw%%/*}"
			_pr_repo="${_pr_raw#*/}"
			case "$_pr_repo" in
				*/*)
					log "WARN: skipping invalid repository shorthand '$_pr_raw'"
					return 1
					;;
			esac
			_pr_repo="${_pr_repo%.git}"
			case "$_pr_owner" in
				""|.|..|-*|*[!A-Za-z0-9._-]*)
					log "WARN: skipping invalid repository owner '$_pr_raw'"
					return 1
					;;
			esac
			case "$_pr_repo" in
				""|.|..|-*|*[!A-Za-z0-9._-]*)
					log "WARN: skipping invalid repository name '$_pr_raw'"
					return 1
					;;
			esac
			_pr_url="https://github.com/${_pr_owner}/${_pr_repo}.git"
			;;
		*)
			log "WARN: skipping unrecognized repository entry '$_pr_raw'"
			return 1
			;;
	esac

	_pr_clean="$_pr_url"
	case "$_pr_clean" in
		git@*:*) _pr_clean="${_pr_clean#*:}" ;;
	esac
	_pr_name="$(basename -- "$_pr_clean" .git)"
	case "$_pr_name" in
		""|.|..|-*|*/*)
			log "WARN: skipping repository with unsafe target directory name '$_pr_name'"
			return 1
			;;
	esac

	printf '%s\t%s\n' "$_pr_url" "$_pr_name"
}

main() {
	[ "$#" -gt 0 ] || set -- serve
	if [ "$1" != serve ]; then
		if [ ! -e "$TEMP_DIR" ] || ! can_execute_in "$TEMP_DIR"; then
			{ clear_temp_dir && create_temp_dir; } >/dev/null 2>&1 || true
		fi
		run "$@"
	fi
	shift

	[ -w "$HOME_DIR" ] || die "$HOME_DIR is not writable by $(id -u):$(id -g), expected a volume owned by 1000:1000"
	[ -w "$WORKSPACE_DIR" ] || die "$WORKSPACE_DIR is not writable by $(id -u):$(id -g), expected a volume owned by 1000:1000"

	check_port
	[ -z "${OPENCODE_VERSION:-}" ] || validate_version OPENCODE_VERSION "$OPENCODE_VERSION"
	[ -z "${MISE_VERSION:-}" ] || validate_version MISE_VERSION "$MISE_VERSION"
	auto_upgrade="$(parse_bool OPENCODE_AUTO_UPGRADE "${OPENCODE_AUTO_UPGRADE:-}" 1)"
	print_logs="$(parse_bool OPENCODE_PRINT_LOGS "${OPENCODE_PRINT_LOGS:-}" 0)"

	extra_count=$#
	if [ -n "${OPENCODE_CORS_ORIGIN:-}" ]; then
		rest="$OPENCODE_CORS_ORIGIN"
		while [ -n "$rest" ]; do
			case "$rest" in
				*,*) origin="${rest%%,*}"; rest="${rest#*,}" ;;
				*) origin="$rest"; rest="" ;;
			esac
			origin="$(trim "$origin")"
			if [ -n "$origin" ]; then
				validate_cors_origin "$origin"
				set -- "$@" --cors "$origin"
			fi
		done
	fi
	if [ "$print_logs" = "1" ]; then
		set -- "$@" --print-logs
	fi
	while [ "$extra_count" -gt 0 ]; do
		extra_arg="$1"
		shift
		set -- "$@" "$extra_arg"
		extra_count=$((extra_count - 1))
	done

	resolve_password
	clear_temp_dir
	create_temp_dir || die "neither /tmp nor $HOME_DIR can write and execute temporary files (expected one without noexec)"

	mkdir -p "$HOME_DIR/.local/bin" "$HOME_DIR/.local/share/mise/shims" "$HOME_DIR/.npm-global" "$HOME_DIR/.cache/opencode-box"

	mise_pid=""
	if [ ! -x "$MISE_BIN" ] && [ ! -x "$OPENCODE_BIN" ]; then
		install_mise &
		mise_pid=$!
	else
		install_mise
	fi
	install_or_upgrade_opencode "$auto_upgrade"
	if [ -n "$mise_pid" ]; then
		wait "$mise_pid" || true
	fi

	store_password
	configure_git
	clone_repos

	log "starting opencode serve on :$OPENCODE_PORT"
	cd "$WORKSPACE_DIR"
	exec opencode serve --service --hostname 0.0.0.0 --port "$OPENCODE_PORT" "$@"
}

run() {
	case "$1" in
		-*) exec opencode "$@" ;;
		*/*) [ -x "$1" ] && exec "$@" ;;
		*) command -v "$1" >/dev/null 2>&1 && exec "$@" ;;
	esac
	exec opencode "$@"
}

check_port() {
	case "${OPENCODE_PORT:=4096}" in
		[1-9] | [1-9][0-9] | [1-9][0-9][0-9] | [1-9][0-9][0-9][0-9] | [1-9][0-9][0-9][0-9][0-9])
			if [ "$OPENCODE_PORT" -le 65535 ]; then
				return 0
			fi
			;;
	esac
	die "OPENCODE_PORT must be a port from 1 to 65535, not '$OPENCODE_PORT'"
}

resolve_password() {
	_rp_sources=0
	if [ -n "${OPENCODE_PASSWORD_FILE:-}" ]; then _rp_sources=$((_rp_sources + 1)); fi
	if [ -n "${OPENCODE_PASSWORD:-}" ]; then _rp_sources=$((_rp_sources + 1)); fi
	if [ -n "${OPENCODE_SERVER_PASSWORD:-}" ]; then _rp_sources=$((_rp_sources + 1)); fi
	if [ "$_rp_sources" -gt 1 ]; then
		die "set only one of OPENCODE_PASSWORD, OPENCODE_PASSWORD_FILE, or OPENCODE_SERVER_PASSWORD"
	fi

	PASSWORD=""
	if [ -n "${OPENCODE_PASSWORD_FILE:-}" ]; then
		[ -f "$OPENCODE_PASSWORD_FILE" ] || die "$OPENCODE_PASSWORD_FILE is not a regular file"
		[ -r "$OPENCODE_PASSWORD_FILE" ] || die "$OPENCODE_PASSWORD_FILE is not readable by $(id -u):$(id -g)"
		PASSWORD="$(cat "$OPENCODE_PASSWORD_FILE")"
		PASSWORD="${PASSWORD%"$_CR"}"
		[ -n "$PASSWORD" ] || die "$OPENCODE_PASSWORD_FILE is empty"
	else
		PASSWORD="${OPENCODE_PASSWORD:-${OPENCODE_SERVER_PASSWORD:-}}"
	fi

	unset OPENCODE_PASSWORD OPENCODE_SERVER_PASSWORD OPENCODE_PASSWORD_FILE

	if [ -n "$PASSWORD" ]; then
		case "$PASSWORD" in
			*"$_NL"*) die "the password must not contain newline characters" ;;
		esac
		if [ -z "$(trim "$PASSWORD")" ]; then
			die "the password must not be only whitespace"
		fi
		if [ "${#PASSWORD}" -lt "$MIN_PASSWORD_LENGTH" ]; then
			die "the password has ${#PASSWORD} characters, expected at least $MIN_PASSWORD_LENGTH"
		fi
	fi
}

clear_temp_dir() {
	rm -rf "$TEMP_DIR"
}

create_temp_dir() {
	if can_execute_in /tmp; then
		ln -s /tmp "$TEMP_DIR"
		return 0
	fi
	mkdir -m 0700 "$TEMP_DIR" || return 1
	can_execute_in "$TEMP_DIR" || return 1
	log "/tmp is read-only or mounted noexec; using $TEMP_DIR for temporary files (cleared on every start)"
}

can_execute_in() {
	_ce_probe="$(mktemp "$1/.opencode-box-probe.XXXXXX" 2>/dev/null)" || return 1
	_ce_status=0
	{ printf '#!/bin/sh\nexit 0\n' > "$_ce_probe" && chmod 0700 "$_ce_probe" && "$_ce_probe"; } 2>/dev/null || _ce_status=$?
	rm -f "$_ce_probe"
	return "$_ce_status"
}

install_mise() {
	[ ! -x "$MISE_BIN" ] || return 0
	log "installing mise into $HOME_DIR/.local/bin (first start)..."
	_im_script="$(mktemp "$TEMP_DIR/mise-install.XXXXXX" 2>/dev/null || true)"
	if [ -z "$_im_script" ]; then
		log "WARN: could not create temp file for mise installer; continuing without mise"
		return 0
	fi
	if ! download_https "https://mise.run" "$_im_script"; then
		rm -f "$_im_script"
		log "WARN: mise download failed; continuing without mise"
		return 0
	fi
	if ! MISE_INSTALL_PATH="$MISE_BIN" BASH_ENV='' sh "$_im_script"; then
		log "WARN: mise install failed; continuing without mise"
	fi
	rm -f "$_im_script"
}

install_or_upgrade_opencode() {
	_io_auto_upgrade="${1:-1}"
	_io_just_installed=0
	_io_current_version=""

	if [ ! -x "$OPENCODE_BIN" ]; then
		log "installing OpenCode into $HOME_DIR (first start)..."
		_io_script="$(mktemp "$TEMP_DIR/opencode-install.XXXXXX" 2>/dev/null || true)"
		if [ -n "$_io_script" ] && download_https "https://opencode.ai/v2/install" "$_io_script"; then
			if [ -n "${OPENCODE_VERSION:-}" ]; then
				BASH_ENV='' bash "$_io_script" --version "$OPENCODE_VERSION" \
					|| log "WARN: OpenCode install command failed"
			else
				BASH_ENV='' bash "$_io_script" \
					|| log "WARN: OpenCode install command failed"
			fi
		else
			log "WARN: OpenCode installer download failed"
		fi
		rm -f "${_io_script:-}"
		[ -x "$OPENCODE_BIN" ] || die "OpenCode is not installed; check network access to opencode.ai and registry.npmjs.org"
		_io_just_installed=1
	fi

	# Upgrade on every start, so a redeploy (or restart) picks up new releases.
	#   OPENCODE_AUTO_UPGRADE=1  upgrade on every start (default)
	#   OPENCODE_VERSION=x.y.z   upgrade to (or pin) that release instead of latest
	#   OPENCODE_AUTO_UPGRADE=0  keep the version already installed
	if [ "$_io_just_installed" = "0" ] && [ "$_io_auto_upgrade" = "1" ]; then
		if [ -n "${OPENCODE_VERSION:-}" ]; then
			_io_current_version="$(opencode --version 2>/dev/null || true)"
			if [ "$(normalize_version "$_io_current_version")" = "$(normalize_version "$OPENCODE_VERSION")" ]; then
				log "OpenCode already at pinned version ${OPENCODE_VERSION}"
			else
				log "upgrading OpenCode to pinned version ${OPENCODE_VERSION}..."
				if opencode upgrade --method curl "$OPENCODE_VERSION"; then
					_io_current_version=""
				else
					log "WARN: OpenCode upgrade failed; keeping the version already installed"
				fi
			fi
		else
			log "checking for a newer OpenCode release..."
			if ! opencode upgrade --method curl; then
				log "WARN: OpenCode upgrade failed; keeping the version already installed"
			fi
		fi
	fi

	if [ -z "$_io_current_version" ]; then
		_io_current_version="$(opencode --version 2>/dev/null || echo unknown)"
	fi
	# Always report what will actually run, including when upgrading is disabled
	# or failed, so container logs show the real version.
	log "OpenCode version: $_io_current_version"
}

store_password() {
	[ -n "${PASSWORD:-}" ] || return 0
	(umask 077 && opencode service set password "$PASSWORD") || die "could not store the password in the OpenCode service configuration"
	unset PASSWORD
	for _sp_dir in "$HOME_DIR/.config/opencode" "$HOME_DIR/.local/share/opencode"; do
		if [ -d "$_sp_dir" ]; then
			chmod 0700 "$_sp_dir" 2>/dev/null || true
		fi
	done
}

configure_git() {
	if [ -n "${GIT_USER_NAME:-}" ]; then git config --global -- user.name "$GIT_USER_NAME"; fi
	if [ -n "${GIT_USER_EMAIL:-}" ]; then git config --global -- user.email "$GIT_USER_EMAIL"; fi
}

clone_repos() {
	[ -n "${REPOS:-}" ] || return 0
	_cr_old_ifs=$IFS
	IFS=','
	set -f
	# shellcheck disable=SC2086
	set -- $REPOS
	set +f
	IFS=$_cr_old_ifs

	for _cr_raw in "$@"; do
		_cr_parsed="$(parse_repo "$_cr_raw")" || continue
		_cr_url="${_cr_parsed%%	*}"
		_cr_name="${_cr_parsed#*	}"
		_cr_safe_url="$(redact_url "$_cr_url")"
		if [ -d "$WORKSPACE_DIR/$_cr_name/.git" ]; then
			log "$_cr_name already cloned"
		elif [ -e "$WORKSPACE_DIR/$_cr_name" ]; then
			log "WARN: $WORKSPACE_DIR/$_cr_name already exists and is not a git repo; skipping $_cr_safe_url"
		else
			log "cloning $_cr_safe_url"
			(cd "$WORKSPACE_DIR" && git -c protocol.ext.allow=never clone -- "$_cr_url" "$_cr_name") \
				|| log "WARN: could not clone $_cr_safe_url"
		fi
	done
}

if [ "${OPENCODE_BOX_SOURCE_ONLY:-0}" != "1" ]; then
	main "$@"
fi
