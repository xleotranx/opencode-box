#!/bin/sh
set -eu
cd "$(dirname "$0")"
compose() {
    docker compose -f docker-compose.yml -f compose.local.yaml "$@"
}
compose up -d --build --wait --wait-timeout 300
printf 'Open http://%s and sign in as opencode.\n' "$(compose port opencode 4096)"
printf 'Show the password with: docker compose exec opencode opencode service get password\n'
