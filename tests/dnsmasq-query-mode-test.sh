#!/bin/sh
set -eu
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT HUP INT TERM
for f in dnsmasq_query_mode dnsmasq_query_options dnsmasq_query_options_match dnsmasq_slot_order_valid dnsmasq_slot_order dnsmasq_slot_forwarders dnsmasq_slot_order_match dnsmasq_query_mode_apply; do
    awk -v fn="$f" '$0 == fn "() {" {p=1} p; p&&/^}$/ {exit}' dns-manager.sh
done > "$d/core"
. "$d/core"
TMP_DIR="$d"
phase="$d/dhcp"
printf 'allservers=1\nstrictorder=0\nserver=127.0.0.1#5053 127.0.0.1#5054\n' > "$phase"
cp "$phase" "$d/original"
BALANCER_ENABLED=1
SLOT_1=a; PORT_1=5053; SLOT_2=b; PORT_2=5054
dnsmasq_query_mode | grep -qx parallel
get_dnsmasq_section(){ printf '%s\n' lab; }
slot_domains_get(){ :; }
slot_serves_general(){ return 0; }
load_config(){ DNSMASQ_QUERY_MODE="$(cat "$d/mode" 2>/dev/null || true)"; }
save_config(){ printf '%s\n' "$DNSMASQ_QUERY_MODE" > "$d/mode"; }
acquire_mutation_lock(){ :; }
release_mutation_lock(){ :; }
record_own(){ :; }
local_dns_query_ok(){ :; }
dnsmasq_restart_checked(){
    count="$(cat "$d/restarts" 2>/dev/null || printf 0)"
    printf '%s\n' "$((count+1))" > "$d/restarts"
    if [ -f "$d/reject-restart" ]; then rm "$d/reject-restart"; return 1; fi
}
uci() {
    local stage='' field item token command key
    if [ "$1" = -t ]; then stage="$2"; shift 2; fi
    if [ "$1" = -q ]; then shift; fi
    command="$1"; token="$2"; field="${token##*.}"; field="${field%%=*}"
    case "$command:$token" in
        get:dns-manager.global.active_engine) printf '%s\n' "${TEST_ENGINE:-https-dns-proxy}";;
        changes:dhcp) printf '%s' "${PENDING:-}";;
        get:dhcp.lab.*) sed -n "s/^$field=//p" "$phase";;
        set:dhcp.lab.*) printf '%s\n' "${token##*.}" >> "$stage/changes";;
        delete:dhcp.lab.*) printf '%s\n' "$field=0" >> "$stage/changes";;
        commit:dhcp)
            cp "$phase" "$stage/out"
            while IFS= read -r item; do
                key="${item%%=*}"
                sed "/^$key=/d" "$stage/out" > "$stage/next"
                printf '%s\n' "$item" >> "$stage/next"
                mv "$stage/next" "$stage/out"
            done < "$stage/changes"
            cp "$stage/out" "$phase";;
        *) return 1;;
    esac
}
! PENDING=yes dnsmasq_query_mode_apply ordered
! TEST_ENGINE=dnscrypt-proxy2 dnsmasq_query_mode_apply ordered
cmp "$phase" "$d/original"
touch "$d/reject-restart"
! dnsmasq_query_mode_apply ordered
[ "$DNSMASQ_MODE_ERROR" = 'Режим не применён. Предыдущие настройки и ответы DNS восстановлены.' ]
[ "$(sort "$phase")" = "$(sort "$d/original")" ]
dnsmasq_query_mode_apply ordered
grep -qx ordered "$d/mode"
dnsmasq_query_options_match lab ordered
grep -Fqx 'server=127.0.0.1#5053 127.0.0.1#5054' "$phase"
count="$(cat "$d/restarts")"
dnsmasq_query_mode_apply ordered
[ "$(cat "$d/restarts")" = "$count" ]
dnsmasq_query_mode_apply parallel
dnsmasq_query_options_match lab parallel
sed -i 's|^server=.*$|server=127.0.0.1#5054 127.0.0.1#5053|' "$phase"
! dnsmasq_query_mode_apply ordered
dnsmasq_query_options_match lab parallel
printf '%s\n' 'DNS query modes: parallel, ordered, idempotence, staged edits, wrong order and rollback'
