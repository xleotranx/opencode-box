#!/bin/sh
set -eu

port="${OPENCODE_PORT:-4096}"
code="$(curl -sS --max-time 5 -o /dev/null -w '%{http_code}' "http://127.0.0.1:${port}/" 2>/dev/null || true)"
case "$code" in
	200|204|301|302|307|308|401) exit 0 ;;
	*) exit 1 ;;
esac
