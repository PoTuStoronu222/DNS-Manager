#!/bin/sh
set -eu

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
cd "$ROOT"
fail() { printf '%s\n' "FAIL: $*" >&2; exit 1; }

if [ "${1:-}" = signal-child ]; then
    . "$2/setup"
    make_case term
    tx_snapshot_start
    trap cleanup_runtime EXIT
    trap 'exit 130' INT TERM
    mutate_case
    kill -TERM "$$"
    exit 9
fi
d="$(mktemp -d)"
trap 'rm -rf "$d"' EXIT HUP INT TERM
for fn in tx_snapshot_paths tx_service tx_uci_edits tx_write_snapshot tx_snapshot_start \
    tx_restore_watchdog_state tx_restore_file tx_restore_service tx_restore_on_failure \
    tx_commit cleanup_runtime verify_requested_apply; do
    awk -v fn="$fn" '$0 == fn "() {" {p=1} p; p&&/^}$/ {exit}' dns-manager.sh
done > "$d/core"
cat > "$d/setup" <<'FIXTURES'
d="${2:?}"
. "$d/core"
make_case() {
    c="$d/$1"
    mkdir -p "$c/state" "$c/tmp"
    STATE_DIR="$c/state"
    TMP_DIR="$c/tmp"
    TX_ID="fixture-$$"
    TX_DIR=""
    TX_ACTIVE=0
    DEFER_CONFIG_SAVE=0
    CONFIG_FILE="$c/manager.conf"
    DHCP="$c/dhcp"
    OPTIONAL="$c/new.conf"
    ERRORS="$c/errors"
    LOGS="$c/logs"
    CALLS="$c/calls"
    PENDING="$c/pending"
    FAULT=""
    HDP_RUNNING=1
    HDP_ENABLED=0
    DNS_WORKS=1
    printf '%s\n' 'SLOT_1=old' > "$CONFIG_FILE"
    printf '%s\n' 'previous network' > "$DHCP"
    : > "$CALLS"
}
mutate_case() {
    DEFER_CONFIG_SAVE=1
    SLOT_1=new
    printf '%s\n' 'SLOT_1=new' > "$CONFIG_FILE"
    printf '%s\n' 'new network' > "$DHCP"
    printf '%s\n' 'new optional file' > "$OPTIONAL"
    printf '%s\n' 'pending dhcp changes' > "$PENDING"
}
expect_failure() {
    if "$@"; then fail "unexpected success: $*"; fi
}
tx_snapshot_paths() {
    if [ "$FAULT" = path-write ]; then
        printf '%s\n' "$CONFIG_FILE"
        return 1
    fi
    printf '%s\n' "$CONFIG_FILE" "$DHCP" "$OPTIONAL"
}
mkdir() {
    command mkdir "$@" || return 1
    # Block the manifest redirection without relying on temp FS privileges.
    if [ "${FAULT:-}" = manifest-write ]; then
        case "$*" in */files) command mkdir "${1%/files}/manifest";; esac
    fi
    return 0
}
cp() {
    case "$FAULT:$2:$3" in
        snapshot-copy:*:"$TX_DIR"/files/2|restore-copy:"$TX_DIR"/files/2:*) return 1 ;;
    esac
    command cp "$@"
}
uci() {
    case "$*" in
        '-q changes dhcp') [ ! -f "$PENDING" ] || cat "$PENDING" ;;
        '-q changes '*) return 0 ;;
        '-q revert dhcp')
            printf '%s\n' uci-revert >> "$CALLS"
            [ "$FAULT" != uci-revert ] && rm -f "$PENDING"
            ;;
        *) fail "unexpected uci call: $*" ;;
    esac
}
tx_service() {
    case "$1:$2" in
        https-dns-proxy:running) [ "$HDP_RUNNING" = 1 ]; return $? ;;
        https-dns-proxy:enabled) [ "$HDP_ENABLED" = 1 ]; return $? ;;
        sysntpd:running) return 1 ;;
    esac
    printf '%s\n' "$1-$2" >> "$CALLS"
    [ "$FAULT" != "$1-$2" ] || return 1
    case "$1:$2" in
        https-dns-proxy:stop) HDP_RUNNING=0 ;;
        https-dns-proxy:disable) HDP_ENABLED=0 ;;
        https-dns-proxy:enable) HDP_ENABLED=1 ;;
    esac
}
watchdog_service_enabled() { return 1; }
watchdog_service_stop_disable() { printf '%s\n' watchdog-disabled >> "$CALLS"; }
dnsmasq_restart_checked() {
    printf '%s\n' dnsmasq-restart >> "$CALLS"
    [ "$FAULT" != dnsmasq-restart ]
}
reload_fw() {
    printf '%s\n' firewall-reload >> "$CALLS"
    [ "$FAULT" != firewall-reload ]
}
local_dns_pair_ok() { local_dns_query_ok "$@"; }
local_dns_query_ok() {
    [ "$*" = '53 example.com' ] || fail "unexpected DNS probe: $*"
    printf '%s\n' dns-query >> "$CALLS"
    [ "$DNS_WORKS" = 1 ]
}
verify_after_apply_with_repair() { printf '%s\n' repair >> "$CALLS"; }
apply_progress() { :; }
apply_progress_ok() { :; }
load_config() { printf '%s\n' load-config >> "$CALLS"; . "$CONFIG_FILE"; }
warn_msg() { printf '%s\n' "$*" >> "$ERRORS"; }
err_msg() { warn_msg "$@"; }
log_tx() { printf '%s %s %s %s\n' "$1" "$2" "$3" "$4" >> "$LOGS"; }
pgrep() { return 1; }
release_mutation_lock() { printf '%s\n' release-lock >> "$CALLS"; }
release_test_lock() { :; }
FIXTURES
set -- fixtures "$d"
. "$d/setup"

for fault in snapshot-copy path-write manifest-write; do
    make_case "$fault"
    FAULT="$fault"
    expect_failure tx_snapshot_start 2>"$c/stderr"
    [ "$TX_ACTIVE" = 0 ] && [ -z "$TX_DIR" ] && [ -z "$(ls -A "$STATE_DIR")" ] || fail "$fault left active snapshot"
    [ "$(cat "$DHCP")" = 'previous network' ] && [ ! -s "$CALLS" ] || fail "$fault caused a live mutation"
    grep -Fxq 'TX transaction SNAPSHOT FAIL' "$LOGS"
done
make_case pending
printf '%s\n' "other pending edit" > "$PENDING"
expect_failure tx_snapshot_start
[ "$TX_ACTIVE" = 0 ] && [ -z "$(ls -A "$STATE_DIR")" ] && [ -s "$PENDING" ] && [ ! -s "$CALLS" ] || fail "preexisting staged UCI edits must stay unrelated"
make_case symlink
ln -s manager.conf "$OPTIONAL"
expect_failure tx_snapshot_start
[ "$TX_ACTIVE" = 0 ] && [ -L "$OPTIONAL" ] && [ -z "$(ls -A "$STATE_DIR")" ] || fail "symlink must not be used for snapshot"

make_case healthy
chmod 600 "$CONFIG_FILE"
tx_snapshot_start
backup="$TX_DIR"
[ "$TX_ACTIVE" = 1 ] && [ "$(wc -l < "$TX_DIR/manifest")" = 3 ] || fail "snapshot is active only with a complete manifest"
mutate_case
chmod 644 "$CONFIG_FILE"
HDP_ENABLED=1
tx_restore_on_failure
[ "$SLOT_1" = old ] && [ "$(cat "$DHCP")" = 'previous network' ] && [ ! -e "$OPTIONAL" ] && [ ! -e "$PENDING" ] || fail "files, manager variables and staged UCI restored"
[ "$TX_ACTIVE" = 0 ] && [ "$DEFER_CONFIG_SAVE" = 0 ] && [ ! -e "$backup" ] && [ "$HDP_ENABLED" = 0 ] || fail "transaction cleared and boot setting restored"
[ "$(stat -c '%a' "$CONFIG_FILE")" = 600 ]
grep -Fxq 'ROLLBACK transaction RESTORE OK' "$LOGS"
expected="$(printf '%s\n' uci-revert load-config https-dns-proxy-restart https-dns-proxy-disable dnsmasq-restart firewall-reload dns-query)"
[ "$(cat "$CALLS")" = "$expected" ] || fail "rollback service sequence"

for fault in restore-copy uci-revert https-dns-proxy-restart dnsmasq-restart firewall-reload dns-query short-manifest; do
    make_case "$fault"
    tx_snapshot_start
    backup="$TX_DIR"
    mutate_case
    FAULT="$fault"
    [ "$FAULT" != dns-query ] || DNS_WORKS=0
    [ "$FAULT" != short-manifest ] || sed -i '$d' "$TX_DIR/manifest"
    expect_failure tx_restore_on_failure
    [ "$TX_ACTIVE" = 0 ] && [ "$DEFER_CONFIG_SAVE" = 0 ] && [ -f "$backup/files/1" ] || fail "failed rollback retains the backup"
    grep -Fxq 'ROLLBACK transaction RESTORE FAIL' "$LOGS"
    if grep -Fq 'ROLLBACK transaction RESTORE OK' "$LOGS"; then fail "$fault falsely reported success"; fi
    case "$FAULT" in
        restore-copy)
            [ "$(cat "$DHCP")" = 'new network' ]
            [ -z "$(find "$c" -name '*.tx.*')" ]
            ;;
        uci-revert) [ -s "$PENDING" ] ;;
        *) ;;
    esac
    case "$FAULT" in
        restore-copy|uci-revert|short-manifest)
            if grep -Fxq 'dnsmasq-restart' "$CALLS"; then fail "$fault restarted an unverified DNS config"; fi
            ;;
        *) grep -Fxq 'dns-query' "$CALLS" ;;
    esac
done

make_case stopped
HDP_RUNNING=0
tx_snapshot_start
mutate_case
HDP_RUNNING=1
tx_restore_on_failure
[ "$HDP_RUNNING" = 0 ]
grep -Fxq 'https-dns-proxy-stop' "$CALLS"

make_case commit
tx_snapshot_start
backup="$TX_DIR"
mutate_case
tx_commit
[ "$TX_ACTIVE" = 0 ] && [ ! -e "$backup" ] && [ "$(cat "$DHCP")" = 'new network' ] || fail "commit keeps the applied config and removes the backup"
grep -Fxq 'TX transaction COMMIT OK' "$LOGS"

make_case manual
SKIP_POST_APPLY_VERIFY=1
verify_requested_apply
DNS_WORKS=0
expect_failure verify_requested_apply
[ "$(cat "$CALLS")" = "$(printf '%s\n' dns-query dns-query)" ]
SKIP_POST_APPLY_VERIFY=0 verify_requested_apply
grep -Fxq repair "$CALLS"

rc=0
sh "$0" signal-child "$d" || rc=$?
[ "$rc" = 130 ]
[ "$(cat "$d/term/dhcp")" = 'previous network' ] && [ ! -e "$d/term/pending" ] || fail "SIGTERM restored file and staged DNS state"
[ "$(tail -n1 "$d/term/calls")" = release-lock ]
grep -Fxq 'ROLLBACK transaction RESTORE OK' "$d/term/logs"
printf '%s\n' 'OK: fail-closed core DNS snapshots, healthy and failed rollback, manual check and TERM recovery'
