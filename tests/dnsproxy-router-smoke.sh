#!/bin/sh
# On an OpenWrt test router: sh tests/dnsproxy-router-smoke.sh
# Requires dnsproxy, dnsmasq and bind-dig. Starts two loopback-only instances.
# It deliberately does not enable a service, commit UCI, or touch firewall rules.
set -eu
LC_ALL=C; export LC_ALL
proxy_bin=${DNSPROXY_TEST_BIN:-/usr/bin/dnsproxy}
[ -x "$proxy_bin" ] || { echo 'dnsproxy binary is not available' >&2; exit 1; }
for bin in dig dnsmasq; do command -v "$bin" >/dev/null || exit 1; done
[ "$(awk '/^MemAvailable:/{print $2}' /proc/meminfo)" -ge 40000 ]
command -v flock >/dev/null || exit 1
[ -d /var/lock ] || exit 1
exec 8>/var/lock/dns-manager-router-smoke.lock
flock -n 8 || { echo 'A router DNS smoke test is already running' >&2; exit 1; }
umask 077
d=$(mktemp -d /tmp/dm-route.XXXXXX)
px=''; dm=''
clean() { for pid in "$dm" "$px"; do [ -z "$pid" ] || { kill "$pid" 2>/dev/null || :; wait "$pid" 2>/dev/null || :; }; done; rm -f "$d/before" "$d/after" "$d/response"; rmdir "$d"; }
trap clean EXIT
trap 'exit 1' HUP INT TERM
state() { sha256sum /etc/config/dhcp /etc/config/firewall /etc/config/dnsproxy /etc/dns-manager/config/dnscrypt-engine; }
state > "$d/before"
P=15489; M=15490
own() {
 local pid="$1" port="$2" typ="$3" hex node fd
 hex=$(printf '%04X' "$port")
 node=$(awk -v a="0100007F:$hex" '$2==a {print $10; exit}' /proc/net/"$typ")
 [ -n "$node" ] || return 1
 for fd in /proc/"$pid"/fd/*; do [ "$(readlink "$fd" 2>/dev/null)" = "socket:[$node]" ] && return 0; done
 return 1
}
await_own() { local i=0; until own "$1" "$2" udp && own "$1" "$2" tcp; do kill -0 "$1" 2>/dev/null || return 1; i=$((i+1)); [ "$i" -le 3 ] || return 1; sleep 1; done; }
query() {
 dig -r +nosearch +noedns +time=5 +tries=1 ${3:-+notcp} @127.0.0.1 -p "$1" "$2" A > "$d/response" 2>&1 || return 1
 awk '/status: NOERROR[, ]/{ok=1} $3=="IN" && $4=="A" {hit=1} END{exit !(ok&&hit)}' "$d/response"
}
run_proxy() { GOMAXPROCS=2 GOMEMLIMIT=24MiB "$proxy_bin" -l 127.0.0.1 -p "$P" -b 1.1.1.1:53 --timeout=3s --max-go-routines=16 "$@" </dev/null >/dev/null 2>&1 8>&- & px=$!; await_own "$px" "$P"; }
# Both TCP and UDP must be free even if a process bound a wildcard address.
awk -v p="$(printf '%04X' "$P")" -v m="$(printf '%04X' "$M")" '
    NR > 1 { split($2, a, ":"); if (a[2] == p || a[2] == m) busy = 1 }
    END { exit busy }
' /proc/net/udp /proc/net/tcp /proc/net/udp6 /proc/net/tcp6 || {
    echo 'A loopback test port is already in use' >&2; exit 3
}
# A single healthy member must be sufficient. Explicit parallel mode avoids
# making this depend on which address wins the initial load-balancer choice.
run_proxy -u tls://dns.quad9.net -u quic://unfiltered.adguard-dns.com --upstream-mode=parallel
dnsmasq --keep-in-foreground --conf-file=/dev/null --port="$M" --listen-address=127.0.0.1 --bind-interfaces --no-resolv --no-hosts --cache-size=0 --server="127.0.0.1#$P" </dev/null >/dev/null 2>&1 8>&- &
dm=$!
await_own "$dm" "$M"
query "$M" example.org; echo MIXED_VIA_DNSMASQ_UDP_OK
query "$M" example.net +tcp; echo MIXED_VIA_DNSMASQ_TCP_OK
awk '/^VmRSS:/{print "Proxy RSS: "$2" KiB"}' /proc/"$px"/status
kill "$px"; wait "$px" || :; px=''
run_proxy -u tcp://127.0.0.1:1 -u tls://dns.quad9.net --upstream-mode=parallel
query "$M" example.com; echo ONE_WORKING_OF_TWO_OK
kill "$px"; wait "$px" || :; px=''
run_proxy -u tcp://127.0.0.1:1
if query "$M" example.org; then echo UNEXPECTED_SUCCESS; exit 1; fi
echo FAILED_UPSTREAM_DID_NOT_FALL_BACK
query 53 example.net; echo NORMAL_DNS_OK
state > "$d/after"; cmp "$d/before" "$d/after"; echo CONFIG_UNCHANGED
