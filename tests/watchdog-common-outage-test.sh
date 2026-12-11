#!/bin/sh
set -u
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
awk '/^watchdog_embedded_loop\(\) \{/,/^watchdog_dnscrypt_check\(\) \{/' dns-manager.sh | sed '$d' > "$tmp/loop.sh"
awk '/^watchdog_loop_reset_slot\(\) \{/,/^}/' dns-manager.sh > "$tmp/reset.sh"
awk '/^watchdog_loop_track_slot\(\) \{/,/^}/' dns-manager.sh > "$tmp/track.sh"
. "$tmp/loop.sh"; . "$tmp/reset.sh"; . "$tmp/track.sh"
STATE_DIR="$tmp" WATCHDOG_ENABLED=1 WATCHDOG_AUTOREPLACE=1 WATCHDOG_FAIL_THRESHOLD=2 FORCE_DOH=0
SLOT_1=first SLOT_2=second SLOT_3='' SLOT_4='' SLOT_5='' SLOT_6='' SLOT_RU=''
PORT_1=5053 PORT_2=5054 REPAIRS=0 saved1=0 saved2=0 MODE=offline
MISSING_PORT='' SNAPSHOT_OK=1
command() { [ "$*" = "-v dig" ]; }
watchdog_legacy_engine_allowed() { :; }; load_config() { :; }; refresh_runtime_capabilities() { :; }
load_watchdog_state() { WD_FAIL_1=$saved1; WD_FAIL_2=$saved2; WD_ID_1=first; WD_ID_2=second; }
save_watchdog_state() { saved1=$WD_FAIL_1; saved2=$WD_FAIL_2; }
watchdog_check_due() { :; }; detect_forced_dns_path() { :; }; watchdog_resource_guard() { :; }
acquire_mutation_lock() { :; }; release_mutation_lock() { :; }; watchdog_service_recover() { :; }
watchdog_refresh_listener_snapshot() { [ "$SNAPSHOT_OK" = 1 ]; }
watchdog_listener_snapshot_has_port() { [ "$1" != "$MISSING_PORT" ]; }
dns_cat() { printf clean; }
watchdog_append_check_record() { printf '%s:%s\n' "$2" "$5" >> "$1"; }
watchdog_save_check_results() { mv "$1" "$tmp/records"; }
local_dns_query_ok() { [ "$MODE" = healthy ] || { [ "$MODE" = partial ] && [ "$1" = 5053 ]; }; }
watchdog_loop_repair_cooldown_ok() { :; }; watchdog_loop_mark_repair() { :; }
watchdog_slot_target_run() { REPAIRS=$((REPAIRS+1)); }
log_msg() { :; }
watchdog_embedded_loop; watchdog_embedded_loop
[ "$saved1:$saved2:$REPAIRS" = 0:0:0 ] || { echo 'common outage accumulated failures' >&2; exit 1; }
MODE=partial; watchdog_embedded_loop
[ "$saved1:$saved2:$REPAIRS" = 0:1:0 ] || { echo 'first individual failure triggered replacement' >&2; exit 1; }
watchdog_embedded_loop
[ "$REPAIRS" = 1 ] || { echo 'persistent individual failure did not trigger replacement' >&2; exit 1; }
MODE=healthy; watchdog_embedded_loop
[ "$saved1:$saved2" = 0:0 ] || { echo 'healthy servers did not clear failures' >&2; exit 1; }
# A listener that disappears after one upstream failure resets the streak.
MODE=partial; watchdog_embedded_loop
[ "$saved1:$saved2:$REPAIRS" = 0:1:1 ] || exit 1
MISSING_PORT=5054
watchdog_embedded_loop; watchdog_embedded_loop
grep -qx '2:NO_LISTENER' "$tmp/records" || { echo 'missing port is not classified as NO_LISTENER' >&2; exit 1; }
[ "$saved1:$saved2:$REPAIRS" = 0:0:1 ] || { echo 'missing port reused the upstream failure streak' >&2; exit 1; }
MISSING_PORT=''
watchdog_embedded_loop
grep -qx '2:FAIL' "$tmp/records" || exit 1
[ "$saved1:$saved2:$REPAIRS" = 0:1:1 ] || { echo 'first upstream failure after listener recovery triggered replacement' >&2; exit 1; }
watchdog_embedded_loop
[ "$REPAIRS" = 2 ] || { echo 'replacement never resumed after listener recovery' >&2; exit 1; }
SNAPSHOT_OK=0
watchdog_embedded_loop
[ "$REPAIRS" = 2 ] || { echo 'unavailable listener snapshot triggered replacement' >&2; exit 1; }
echo 'OK: common outage, upstream DNS failure and missing listener are handled separately'

# Delay-heavy probes must not shift the persisted next check by a full cron slot.
grep -Fq 'WATCHDOG_CYCLE_STARTED="$(date +%s 2>/dev/null)"' dns-manager.sh
grep -Fq '_now="${WATCHDOG_CYCLE_STARTED:-}"' dns-manager.sh
