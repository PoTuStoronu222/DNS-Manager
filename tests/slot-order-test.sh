#!/bin/sh
set -eu
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT HUP INT TERM
for f in dnsmasq_slot_order_valid dnsmasq_slot_order dnsmasq_slot_forwarders dnsmasq_slot_order_match dnsmasq_slot_permute dnsmasq_stage_slot_forwarders dnsmasq_slot_order_apply; do
    awk -v fn="$f" '$0 == fn "() {" {p=1} p; p&&/^}$/ {exit}' dns-manager.sh
done > "$d/core"
. "$d/core"
TMP_DIR="$d"
phase="$d/server"
test_config="$d/config"
default='1 2 3 4 5 6'
reordered='2 3 1 4 5 6'
original='127.0.0.1#5053 /example.org/127.0.0.1#5055 127.0.0.1#5054 /ru/127.0.0.1#5059 192.0.2.1'
updated='127.0.0.1#5054 /example.org/127.0.0.1#5055 127.0.0.1#5053 /ru/127.0.0.1#5059 192.0.2.1'
printf '%s\n' "$original" > "$phase"
SLOT_1=a PORT_1=5053 SLOT_2=b PORT_2=5054 SLOT_3=domain_only PORT_3=5055
get_dnsmasq_section(){ printf '%s\n' lab; }
slot_domains_get(){ if [ "$1" = 3 ]; then printf '%s\n' example.org; fi; }
slot_serves_general(){ [ -z "$2" ] || [ "${MIXED:-0}" = 1 ]; }
load_config(){ DNSMASQ_SLOT_ORDER="$(cat "$test_config" 2>/dev/null || true)"; }
save_config(){ [ "${REJECT_SAVE:-0}" = 0 ] && printf '%s\n' "$DNSMASQ_SLOT_ORDER" > "$test_config"; }
acquire_mutation_lock(){ mkdir "$d/lock"; }
release_mutation_lock(){ rmdir "$d/lock"; }
local_dns_query_ok(){ [ "${DNS_OFFLINE:-0}" = 0 ]; }
dnsmasq_restart_checked(){
    printf '%s\n' "$(cat "$phase")" >> "$d/restarts"
    if [ -f "$d/reject-restart" ]; then rm "$d/reject-restart"; return 1; fi
}
uci() {
    local stage='' command token
    if [ "$1" = -t ]; then stage="$2"; shift 2; fi
    if [ "$1" = -q ]; then shift; fi
    command="$1"; token="$2"
    case "$command:$token" in
        get:dns-manager.global.active_engine) printf '%s\n' "${TEST_ENGINE:-https-dns-proxy}";;
        changes:dhcp) printf '%s' "${PENDING:-}";;
        get:dhcp.lab.server) cat "$phase";;
        delete:dhcp.lab.server) : > "$stage/server";;
        add_list:dhcp.lab.server=*) printf '%s\n' "${token#*=}" >> "$stage/server";;
        commit:dhcp) paste -sd ' ' "$stage/server" > "$phase";;
        *) return 1;;
    esac
}
[ "$(dnsmasq_slot_order)" = "$default" ]
if dnsmasq_slot_order_apply '1 1 3 4 5 6' "$default"; then echo "unexpected success" >&2; exit 1; fi
if dnsmasq_slot_order_apply '2 1 3 4 5 RU' "$default"; then echo "unexpected success" >&2; exit 1; fi
if dnsmasq_slot_order_apply "$reordered" "$reordered"; then echo "unexpected success" >&2; exit 1; fi
if PENDING=yes dnsmasq_slot_order_apply "$reordered" "$default"; then echo "unexpected success" >&2; exit 1; fi
if DNS_OFFLINE=1 dnsmasq_slot_order_apply "$reordered" "$default"; then echo "unexpected success" >&2; exit 1; fi
if TEST_ENGINE=dnscrypt-proxy2 dnsmasq_slot_order_apply "$reordered" "$default"; then echo "unexpected success" >&2; exit 1; fi
[ "$(cat "$phase")" = "$original" ] && [ ! -e "$d/restarts" ] && [ ! -e "$test_config" ]
touch "$d/reject-restart"
if dnsmasq_slot_order_apply "$reordered" "$default"; then echo "unexpected success" >&2; exit 1; fi
[ "$(cat "$phase")" = "$original" ] && [ ! -e "$test_config" ]
case "$DNSMASQ_SLOT_ORDER_ERROR" in *восстановлены*) ;; *) exit 1;; esac
if REJECT_SAVE=1 dnsmasq_slot_order_apply "$reordered" "$default"; then echo "unexpected success" >&2; exit 1; fi
[ "$(cat "$phase")" = "$original" ] && [ ! -e "$test_config" ]
dnsmasq_slot_order_apply "$reordered" "$default"
[ "$(cat "$phase")" = "$updated" ] && [ "$(cat "$test_config")" = "$reordered" ]
dnsmasq_slot_order_match lab
[ "$(MIXED=1 dnsmasq_slot_forwarders "$reordered")" = '127.0.0.1#5054 127.0.0.1#5055 127.0.0.1#5053' ]
count="$(wc -l < "$d/restarts")"
dnsmasq_slot_order_apply '2 3 1 6 5 4' "$reordered"
[ "$(wc -l < "$d/restarts")" = "$count" ]
[ -z "$(ls -A "$d" | grep '^dnsmasq-order\.' || true)" ] && [ ! -e "$d/lock" ]
echo 'DNS slot order: stable IDs, no-op, invalid/stale, preservation of routes, rollback and domain-only exclusion'
