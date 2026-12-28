#!/bin/sh
set -eu
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
for f in normalize_slot_domains slot_domains_get slot_domains_set slot_general_enabled slot_serves_general slot_domains_apply dnsmasq_query_mode dnsmasq_query_options dnsmasq_query_options_match dnsmasq_slot_order_valid dnsmasq_slot_order dnsmasq_slot_forwarders reconcile_dnsmasq watchdog_expected_servers; do
    awk -v fn="$f" '$0 == fn "() {" {p=1} p; p&&/^}$/ {exit}' dns-manager.sh
done > "$tmp/core"
. "$tmp/core"
TMP_DIR="$tmp"; SLOT_GENERAL_DNS=; REGIONAL_MODE=legacy
TLD_RU_ENABLED=0; BALANCER_ENABLED=0; SLOT_RU=; PORT_RU=
for i in 1 2 3 4 5 6; do
    eval "SLOT_$i=dns$i; PORT_$i=$((5052+i)); SLOT_${i}_DOMAINS=slot$i.example"
done
get_dnsmasq_section() { printf '%s\n' dns; }
err_msg() { :; }
load_config() { :; }
acquire_mutation_lock() { :; }
release_mutation_lock() { :; }
save_config() { printf '%s\n' "$SLOT_GENERAL_DNS" > "$tmp/settings"; }
record_own() { :; }
log_msg() { :; }
refresh_device_dns_runtime() { :; }
dnsmasq_restart_checked() {
    if [ -e "$tmp/fail-once" ]; then rm "$tmp/fail-once"; return 1; fi
    [ "${FAIL_RESTART:-0}" = 0 ]
}
local_dns_pair_ok() { [ ! -f "$tmp/fail-readback" ]; }
exact_list_has() {
    case "$1" in *.server) grep -Fxq "$2" "$tmp/servers";; *) return 0;; esac
}
uci() {
    if [ "$1" = -q ]; then shift; fi
    case "$1:$2" in
        get:dns-manager.global.active_engine) printf '%s' "${ENGINE:-https-dns-proxy}";;
        changes:dhcp) printf '%s' "${STAGED_DHCP:-}";;
        delete:dhcp.dns.server) : > "$tmp/servers";;
        add_list:dhcp.dns.server=*) printf '%s\n' "${2#*=}" >> "$tmp/servers";;
    esac
    return 0
}
printf 'old\n' > "$tmp/servers"
! reconcile_dnsmasq || exit 1
grep -qx old "$tmp/servers"
! slot_domains_apply 1 slot1.example 0 || exit 2
! slot_domains_apply 1 slot1.example invalid || exit 3
! STAGED_DHCP=1 slot_domains_apply 1 slot1.example 1 || exit 4
! ENGINE=dnscrypt-proxy2 slot_domains_apply 1 slot1.example 1 || exit 5
grep -qx old "$tmp/servers"
slot_domains_apply 1 slot1.example 1
grep -qx 1 "$tmp/settings"
grep -Fxq '127.0.0.1#5053' "$tmp/servers"
grep -Fxq '/slot1.example/127.0.0.1#5053' "$tmp/servers"
grep -Fxq '/slot6.example/127.0.0.1#5058' "$tmp/servers"
! grep -Fxq '127.0.0.1#5058' "$tmp/servers"
sort "$tmp/servers" > "$tmp/servers.sorted"; cmp "$tmp/servers.sorted" "$(watchdog_expected_servers)"
! slot_domains_apply 1 slot1.example 0 || exit 6
slot_domains_apply 1 slot1.example # old LuCI must not disable saved opt-in
[ "$SLOT_GENERAL_DNS" = 1 ]
! FAIL_RESTART=1 slot_domains_apply 2 changed.example 1 || exit 7
case "$SLOT_DOMAINS_ERROR" in *"Откат не подтверждён"*) ;; *) echo 'rollback falsely confirmed'; exit 8;; esac
touch "$tmp/fail-once"
! slot_domains_apply 2 changed.example 1 || exit 9
case "$SLOT_DOMAINS_ERROR" in *"Предыдущая настройка восстановлена"*) ;; *) exit 10;; esac
touch "$tmp/fail-readback"
! slot_domains_apply 2 changed.example 1 || exit 11
case "$SLOT_DOMAINS_ERROR" in *"Откат не подтверждён"*) ;; *) exit 12;; esac
rm "$tmp/fail-readback"
[ "$SLOT_GENERAL_DNS" = 1 ] && [ "$SLOT_2_DOMAINS" = slot2.example ]
grep -qx 1 "$tmp/settings"
sort "$tmp/servers" > "$tmp/servers.sorted"; cmp "$tmp/servers.sorted" "$(watchdog_expected_servers)"
slot_domains_apply 2 slot2.example 1
slot_domains_apply 1 slot1.example 0
[ "$SLOT_GENERAL_DNS" = 2 ]
! grep -Fxq '127.0.0.1#5053' "$tmp/servers"
slot_domains_apply 2 '' 1 # removing rules automatically clears explicit opt-in
[ -z "$SLOT_GENERAL_DNS" ]
grep -Fxq '127.0.0.1#5054' "$tmp/servers"
! grep -Fxq '/slot2.example/127.0.0.1#5054' "$tmp/servers"
sort "$tmp/servers" > "$tmp/servers.sorted"; cmp "$tmp/servers.sorted" "$(watchdog_expected_servers)"
printf '%s\n' 'Slot ordinary DNS opt-in preserves explicit routing and rollback (including six occupied slots)'
