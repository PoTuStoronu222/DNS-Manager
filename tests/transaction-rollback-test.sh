#!/bin/sh
# Exercise the real snapshot, rollback and exit handlers with isolated services.
set -eu
backend="${1:-dns-manager.sh}"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
awk '
    /^cleanup_runtime\(\) \{/ { section=1 }
    /^tx_snapshot_start\(\) \{/ { section=2 }
    /^C_GREEN=/ || (section==2 && /^# ===/) { section=0 }
    section { print }
' "$backend" | sed 's@/etc/init.d/https-dns-proxy@proxy@g; s@/etc/init.d/dnsmasq@masq@g; s@/etc/config/@$WORK/config/@g; s@/etc/dnsmasq.d/@$WORK/dnsmasq.d/@g' > "$tmp/helpers"
grep -q '^tx_commit()' "$tmp/helpers"
cat > "$tmp/run" <<'RUN'
#!/bin/sh
set -eu
WORK="$2"; CASE="$3"
mkdir -p "$WORK/config" "$WORK/job"
TMP_DIR="$WORK/job"
STATE_DIR="$WORK/state"
CONFIG_FILE="$WORK/config/manager"
OWNERSHIP="$WORK/ownership"
WATCHDOG_SERVICE_PATH="$WORK/watchdog-service"
WATCHDOG_LEGACY_DAEMON_PATH="$WORK/watchdog-legacy"
TX_ID=case
TX_ACTIVE=0
CRON_TMP_FILE=
UPDATE_TMP_FILE=
LOG="$WORK/log"
PROXY=1; ATTEMPTS=0
[ "$CASE" != initially_off ] || PROXY=0
printf 'SLOT_1=old\n' > "$CONFIG_FILE"
file_hash() { cksum < "$1"; }
warn_msg() { :; }
log_tx() { printf '%s|%s|%s|%s|%s\n' "$@" >> "$LOG"; }
load_config() { . "$CONFIG_FILE"; }
watchdog_service_enabled() { :; }
watchdog_cron_remove_owned_block() { :; }
watchdog_service_start_enable() { :; }
reload_fw() { :; }
pgrep() { return 1; }
sleep() { :; }
cp() { [ "$CASE" != snapshot_fail ] || return 1; command cp "$@"; }
release_mutation_lock() { printf 'UNLOCK\n' >> "$LOG"; }
release_test_lock() { :; }
local_dns_query_ok() {
    [ "$1" = 53 ] && [ "$2" = example.com ] && [ "$CASE" != dns_dead ]
}
proxy() {
    case "$1" in
        running) [ "$PROXY" = 1 ];;
        restart)
            printf 'proxy-restart\n' >> "$LOG"
            ATTEMPTS=$((ATTEMPTS+1))
            [ "$CASE" != proxy_fail ] || return 1
            if [ "$CASE" = retry ] && [ "$ATTEMPTS" = 1 ]; then return 1; fi
            if [ "$CASE" != proxy_dead ]; then PROXY=1; fi
            ;;
        stop) PROXY=0; printf 'proxy-stop\n' >> "$LOG";;
        *) return 99;;
    esac
}
masq() {
    [ "$1" = restart ] && [ "$CASE" != masq_fail ]
}
. "$1"
if [ "$CASE" = snapshot_fail ]; then
    if tx_snapshot_start; then exit 6; fi
    [ "$TX_ACTIVE" = 0 ]; exit
fi
tx_snapshot_start
DEFER_CONFIG_SAVE=1
SLOT_1=new
printf 'SLOT_1=new\n' > "$CONFIG_FILE"
PROXY=0
case "$CASE" in
    interrupted) kill -TERM "$$"; exit 91;;
    hangup) kill -HUP "$$"; exit 91;;
    committed) tx_commit; exit 0;;
    initially_off) PROXY=1;;
    missing_backup) rm "$TX_DIR/files/"*;;
esac
rc=0
tx_restore_on_failure || rc=$?
printf 'return|%s|%s|%s|%s\n' "$rc" "$SLOT_1" "$TX_ACTIVE" "$DEFER_CONFIG_SAVE" >> "$LOG"
RUN
for case_name in healthy retry proxy_fail masq_fail proxy_dead dns_dead missing_backup initially_off interrupted hangup committed snapshot_fail; do
    work="$tmp/$case_name"
    rc=0
    "${TEST_SHELL:-sh}" "$tmp/run" "$tmp/helpers" "$work" "$case_name" || rc=$?
    log="$work/log"
    case "$case_name" in
        interrupted) [ "$rc" = 130 ];;
        hangup) [ "$rc" = 129 ];;
        *) [ "$rc" = 0 ];;
    esac
    case "$case_name" in
        committed|snapshot_fail)
            if grep -q '^ROLLBACK|' "$log"; then exit 7; fi
            if [ "$case_name" = snapshot_fail ]; then
                grep -qx 'SLOT_1=old' "$work/config/manager"
            fi
            continue;;
        proxy_fail|masq_fail|proxy_dead|dns_dead|missing_backup)
            grep -q '^ROLLBACK|transaction|RESTORE|FAIL|' "$log"
            grep -q '^return|1|.*|0|0$' "$log"
            [ -s "$work/state/tx-case/manifest" ]
            ;;
        *)
            grep -q '^ROLLBACK|transaction|RESTORE|OK|' "$log"
            [ ! -e "$work/state/tx-case" ]
            ;;
    esac
    [ "$(grep -c '^ROLLBACK|' "$log")" = 1 ]
    [ "$(tail -n1 "$log")" = UNLOCK ]
    [ "$case_name" = missing_backup ] || grep -qx 'SLOT_1=old' "$work/config/manager"
    case "$case_name" in
        healthy|retry|initially_off) grep -qx 'return|0|old|0|0' "$log";;
    esac
    case "$case_name" in
        retry) [ "$(grep -c '^proxy-restart$' "$log")" = 2 ];;
        initially_off) grep -qx 'proxy-stop' "$log"; if grep -q '^proxy-restart$' "$log"; then exit 8; fi;;
        proxy_fail) grep -q 'failures=.*https-dns-proxy-restart' "$log";;
        masq_fail) grep -q 'failures=.*dnsmasq-restart' "$log";;
        proxy_dead) grep -q 'failures=.*https-dns-proxy-not-running' "$log";;
        dns_dead) grep -q 'failures=.*dns-port-53' "$log";;
        missing_backup) grep -q 'failures=.*files' "$log";;
    esac
done
printf 'PASS: rollback success, service retry/failure, DNS readback, inactive service, missing snapshots, signal, and commit cases\n'
