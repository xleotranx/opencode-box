#!/bin/bash
# Run in the opencode service. Never stop, reload or signal the server.
set -euo pipefail
umask 077
export PATH=/usr/local/bin:/usr/bin:/bin
if [[ -n ${OPENCODE_VERSION:-} ]]; then
    echo "Version pinned. Skipping daily update."
    exit 0
fi
cd "$HOME"
mkdir -p .opencode/bin
cd .opencode/bin
exec 9>.update-lock
flock -n 9 || exit 0
fetch() {
    curl -q --proto '=https' --proto-redir '=https' -fsSL --max-time 180 --retry 1 "$1"
}
version() {
    local output
    output=$(timeout 20 "$1" --version)
    [[ $output =~ ^(opencode[[:space:]]+)?v?([0-9]+\.[0-9]+\.[0-9]+)$ ]] || return 1
    echo "${BASH_REMATCH[2]}"
}
current=./opencode
if [[ ! -e $current ]]; then current=/usr/local/bin/opencode; fi
installed=$(version "$current")
latest=$(fetch https://opencode.ai/update/api/latest/cli/npm |
    jq -er 'select(.active and .channel=="latest" and .metadata.package=="@opencode/cli") | .version')
[[ $latest =~ ^2\.[0-9]+\.[0-9]+$ ]] || { echo "Unexpected release, skipping"; exit 1; }
if ! dpkg --compare-versions "$latest" gt "$installed"; then
    echo "OpenCode $installed already up to date"
    exit 0
fi
case $(uname -m) in
    aarch64) arch=arm64 ;;
    x86_64) arch=x64-baseline ;;
    *) exit 1 ;;
esac
# Stay on the home filesystem for atomic rename. Keep the prior executable.
available=$(df -Pk . | awk 'END {print $4}')
(( available >= 2097152 )) || { echo "Less than 2 GiB free, skipping"; exit 1; }
tmp=$(mktemp -d .update.XXXXXX)
trap 'rm -rf -- "$tmp"' EXIT
pkg=cli-linux-$arch
registry=https://registry.npmjs.org
integrity=$(fetch "$registry/@opencode%2f$pkg/$latest" | jq -er '.dist.integrity')
[[ $integrity == sha512-* ]]
fetch "$registry/@opencode/$pkg/-/$pkg-$latest.tgz" > "$tmp/archive"
expected=$(node -p 'Buffer.from(process.argv[1].slice(7),"base64").toString("hex")' "$integrity")
echo "$expected  $tmp/archive" | sha512sum --check --status
tar -xOzf "$tmp/archive" package/bin/opencode > "$tmp/new"
chmod 755 "$tmp/new"
[[ $(version "$tmp/new") == "$latest" ]]
cp -p "$current" "$tmp/previous"
mv -fT "$tmp/previous" opencode.previous
mv -fT "$tmp/new" opencode
echo "Installed $latest over $installed. Running server unchanged until next startup."
