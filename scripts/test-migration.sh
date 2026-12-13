#!/usr/bin/env bash
# Exercise both directions without ever targeting an existing Compose project.
set -euo pipefail
cd "$(dirname "$0")/.."
export COMPOSE_PROJECT_NAME="boxcheck-$(openssl rand -hex 10)"
export SERVICE_PASSWORD_64_OPENCODE="$(openssl rand -hex 32)"
export OPENCODE_BOX_IMAGE="${1:?Pass a locally built image}"
export OPENCODE_AUTO_UPGRADE=0 OPENCODE_VERSION='' MISE_VERSION='' REPOS=''
export GH_TOKEN='' MISE_GITHUB_TOKEN='' OPENCODE_CONFIG=''
export OPENCODE_CORS_ORIGIN='' OPENCODE_PRINT_LOGS=''
docker image inspect "$OPENCODE_BOX_IMAGE" >/dev/null

compose() {
    local file=$1
    shift
    docker compose --env-file /dev/null -p "$COMPOSE_PROJECT_NAME" -f "$file" "$@"
}
source_file=docker-compose.yml
registry_file=docker-compose.ghcr.yml
# Require identical configuration apart from the image source.
diff -u <(sed '/^    build:$/,+1d' "$source_file") <(sed '/^    image:/d' "$registry_file")
compose "$source_file" config -q
compose "$registry_file" config -q
fallback="$COMPOSE_PROJECT_NAME-opencode"
docker tag "$OPENCODE_BOX_IMAGE" "$fallback"
cleanup() {
    compose "$source_file" down -v
    docker image rm "$fallback" >/dev/null
}
trap cleanup EXIT

start() {
    compose "$1" up -d --no-build --pull never --force-recreate --wait --wait-timeout 60
}
mounts() {
    docker inspect -f '{{range .Mounts}}{{if eq .Type "volume"}}{{println .Destination .Name}}{{end}}{{end}}'         "$(compose "$1" ps -q opencode)" | sort
}

start "$source_file"
original=$(mounts "$source_file")
grep -Fxq "/home/dev ${COMPOSE_PROJECT_NAME}_opencode-home" <<<"$original"
grep -Fxq "/workspace ${COMPOSE_PROJECT_NAME}_opencode-workspace" <<<"$original"
compose "$source_file" exec -T opencode sh -ec '
    echo persistent > "$HOME/.migration-check"
    echo uncommitted > /workspace/.migration-check
'
for file in "$registry_file" "$source_file"; do
    start "$file"
    [[ "$(mounts "$file")" == "$original" ]]
    compose "$file" exec -T opencode sh -ec '
        test "$(cat "$HOME/.migration-check")" = persistent
        test "$(cat /workspace/.migration-check)" = uncommitted
        test "$(opencode service get password)" = "$OPENCODE_PASSWORD"
    '
done
echo "Compose switch and rollback preserved both volumes, files and password."
