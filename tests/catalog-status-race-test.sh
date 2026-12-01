#!/bin/sh
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
RUNTIME_DIR="$(mktemp -d)"
trap 'rm -rf "$RUNTIME_DIR"' EXIT INT TERM
awk '/^page_meta_json\(\) \{/,/^}/' "$ROOT/dns-manager-luci.sh" > "$RUNTIME_DIR/function"
. "$RUNTIME_DIR/function"
cfg_get() { printf 21600; }
cat() {
    case "$1" in
        /etc/dns-manager/config/dnscrypt-engine) printf 'dnscrypt-proxy2\n' ;;
        "$RUNTIME_DIR/native-catalog-update.status")
            if [ -n "${RACE_RESULT:-}" ] && [ ! -e "$RUNTIME_DIR/seen" ]; then
                printf 'running\n'
                printf '%s\n' "$RACE_RESULT" > "$1"
                : > "$RUNTIME_DIR/seen"
            else command cat "$@"; fi ;;
        *) command cat "$@" ;;
    esac
}
kill() { [ "${PROCESS_ALIVE:-0}" = 1 ]; }
check() {
    actual="$(page_meta_json)"
    case "$actual" in *"\"native_catalog_check\":\"$1\""*) ;; *) printf 'Unexpected status: %s\n' "$actual" >&2; exit 1 ;; esac
}
printf '123\n' > "$RUNTIME_DIR/native-catalog-update.pid"
printf 'running\n' > "$RUNTIME_DIR/native-catalog-update.status"
RACE_RESULT=ok; check ok
rm -f "$RUNTIME_DIR/seen"
printf 'running\n' > "$RUNTIME_DIR/native-catalog-update.status"
RACE_RESULT=fail; check fail
RACE_RESULT=; printf 'running\n' > "$RUNTIME_DIR/native-catalog-update.status"
check fail
PROCESS_ALIVE=1; check running
printf 'ok\n' > "$RUNTIME_DIR/native-catalog-update.status"
check ok
printf '%s\n' 'OK: catalog status handles completion during process check'
