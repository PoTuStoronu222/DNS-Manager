#!/bin/sh
# Check only: never changes DNS, writes UCI, or starts/stops a service.
# Exit 0: healthy or inactive; 1: a measured failure; 2: could not check;
# 75: another check or a configuration change; previous result is untouched.
set -eu
LC_ALL=C
export LC_ALL
umask 077

# Environment overrides are for the fixture; production invokes with a clean environment.
runtime=${DNS_MANAGER_DNSPROXY_HEALTH_RUNTIME:-/var/run/dns-manager-luci}
config=${DNS_MANAGER_DNSPROXY_HEALTH_CONFIG:-/etc/dns-manager/config}
binary=${DNS_MANAGER_DNSPROXY_HEALTH_BIN:-/usr/bin/dnsproxy}
proc=${DNS_MANAGER_DNSPROXY_HEALTH_PROC:-/proc}
proxy_port=${DNS_MANAGER_DNSPROXY_HEALTH_PROXY_PORT:-15353}
router_port=${DNS_MANAGER_DNSPROXY_HEALTH_ROUTER_PORT:-53}
mutation_lock=${DNS_MANAGER_DNSPROXY_HEALTH_MUTATION_LOCK:-/var/run/dns-manager/mutation.lock}

record="$runtime/dnsproxy-health.state"
stage=''
cleanup() { [ -z "$stage" ] || rm -f "$stage"; }
trap cleanup EXIT
trap 'exit 2' HUP INT TERM

active() {
    [ "$(cat "$config/dnscrypt-engine" 2>/dev/null || :)" = dnsproxy ] &&
        [ "$(uci -q get dns-manager.global.active_engine 2>/dev/null || :)" = dnsproxy ]
}
revision() {
    [ -f "$config/dnsproxy.pool" ] && [ ! -L "$config/dnsproxy.pool" ] || return 1
    sha256sum "$config/dnsproxy.pool" 2>/dev/null | awk '$1~/^[0-9a-f]+$/ && length($1)==64 {print $1; ok=1} END{exit !ok}'
}
route() {
    [ "$(uci -q get 'dhcp.@dnsmasq[0].noresolv' 2>/dev/null || :)" = 1 ] || return 1
    uci -q get 'dhcp.@dnsmasq[0].server' 2>/dev/null | awk -v expected="127.0.0.1#$proxy_port" '
      {for(i=1;i<=NF;i++) {
         if ($i==expected) live++
         else if ($i !~ /^\/[A-Za-z0-9_][A-Za-z0-9_.-]*\//) bad=1
      }} END{exit !(live==1 && !bad)}'
}
service_pid() {
    local pid
    pid="$(ubus -t 3 call service list '{"name":"dns-manager-dnsproxy"}' 2>/dev/null |
        jsonfilter -e "@['dns-manager-dnsproxy'].instances.manager.pid" 2>/dev/null)" || return 1
    case "$pid" in ''|*[!0-9]*|0) return 1;; esac
    printf '%s\n' "$pid"
}
owns_listener() {
    local pid="$1" hex proto node fd found
    [ -n "$expected_exe" ] && [ "$(readlink "$proc/$pid/exe" 2>/dev/null || :)" = "$expected_exe" ] || return 1
    hex="$(printf '%04X' "$proxy_port")"
    for proto in udp tcp; do
        node="$(awk -v a="0100007F:$hex" -v p="$proto" '$2==a && $10>0 && (p=="udp" || $4=="0A"){print $10; exit}' "$proc/net/$proto")"
        [ -n "$node" ] || return 1
        found=0
        for fd in "$proc/$pid/fd/"*; do
            if [ "$(readlink "$fd" 2>/dev/null || :)" = "socket:[$node]" ]; then
                found=1
                break
            fi
        done
        [ "$found" = 1 ] || return 1
    done
}
probe() {
    local port="$1" name="$2" protocol="$3"
    case "$protocol" in
        udp) set -- +notcp +ignore ;;
        tcp) set -- +tcp ;;
        *) return 1 ;;
    esac
    dig -r +nosearch +noedns +time=2 +tries=1 "$@" @127.0.0.1 -p "$port" "$name" A 2>/dev/null |
        awk -v name="$name." '
            /status: NOERROR[, ]/{ok=1}
            /flags:/ && $0 ~ /(^|[ ])tc([ ;]|$)/ {truncated=1}
            $1==name && $3=="IN" && $4=="A" &&
            $5 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ &&
            $5 !~ /^127\./ && $5!="0.0.0.0" {answer=1}
            END{exit !(ok && !truncated && answer)}'
}

if [ "${1:-}" = monitor ] && [ "$#" -eq 1 ]; then
    # Keep one small process and no logs. Reuse the same lock as manual checks.
    # An inactive engine never causes a query, even during a service transition.
    sleeper=''
    monitor_exit() {
        trap - EXIT HUP INT TERM
        if [ -n "$sleeper" ]; then
            kill "$sleeper" 2>/dev/null || :
            wait "$sleeper" 2>/dev/null || :
        fi
        exit 0
    }
    trap monitor_exit HUP INT TERM
    for tool in uci flock ubus jsonfilter dig; do command -v "$tool" >/dev/null 2>&1 || exit 2; done
    while active; do
        sh "$0" check || :
        sleep 300 &
        sleeper=$!
        wait "$sleeper" || :
        sleeper=''
    done
    exit 0
fi
case "${1:-check}:$#" in check:0|check:1|status:1) ;; *) exit 2;; esac
command -v uci >/dev/null 2>&1 || exit 2
if ! active; then
    # A manual request must never report an inactive engine as healthy.
    [ "${1:-}" != check ] || exit 2
    exit 0
fi
if [ "${1:-check}" = status ]; then
    current="$(revision)" || exit 0
    [ -f "$record" ] && [ ! -L "$record" ] || exit 0
    # Open and consume one inode: the writer uses rename. Never source state.
    awk -v wanted="$current" '
        NR>8 {exit}
        {line[NR]=$0}
        $0=="revision=" wanted {match_revision=1}
        END{if(match_revision && NR==8) for(n=1;n<=8;n++) print line[n]}' "$record"
    exit
fi
for port in "$proxy_port" "$router_port"; do
    case "$port" in ''|0*|*[!0-9]*) exit 2;; esac
    [ "${#port}" -le 5 ] && [ "$port" -le 65535 ] || exit 2
done
for tool in flock ubus jsonfilter dig; do command -v "$tool" >/dev/null 2>&1 || exit 2; done
mkdir -p "$runtime" || exit 2
[ ! -L "$runtime/dnsproxy-health.lock" ] || exit 2
exec 9>"$runtime/dnsproxy-health.lock" || exit 2
flock -n 9 || exit 75
[ ! -d "$mutation_lock" ] || exit 75
start_revision="$(revision)" || exit 2
expected_exe="$(readlink -f "$binary" 2>/dev/null || :)"
before_pid="$(service_pid || :)"
route_before=bad
if route; then route_before=ok; fi
result=failed; reason=service
proxy_udp=skipped; proxy_tcp=skipped; router_udp=skipped; router_tcp=skipped
if [ -n "$before_pid" ] && owns_listener "$before_pid"; then
    reason=proxy
    proxy_udp=failed; proxy_tcp=failed
    if probe "$proxy_port" example.org udp; then proxy_udp=ok; fi
    if probe "$proxy_port" example.net tcp; then proxy_tcp=ok; fi
    if [ "$proxy_udp:$proxy_tcp" = ok:ok ]; then
        reason=route
        if [ "$route_before" = ok ]; then
            reason=router
            router_udp=failed; router_tcp=failed
            if probe "$router_port" example.com udp; then router_udp=ok; fi
            if probe "$router_port" example.org tcp; then router_tcp=ok; fi
            if [ "$router_udp:$router_tcp" = ok:ok ]; then result=ok; reason=none; fi
        fi
    fi
fi
# Do not publish a result for a superseded config or another process.
[ ! -d "$mutation_lock" ] && active && [ "$(revision || :)" = "$start_revision" ] &&
    [ "$(service_pid || :)" = "$before_pid" ] || exit 75
case "$route_before" in ok) route || exit 75;; bad) if route; then exit 75; fi;; esac
if [ "$reason" != service ]; then owns_listener "$before_pid" || exit 75; fi
[ ! -L "$record" ] && [ ! -d "$record" ] || exit 2
stage="$(mktemp "$runtime/dnsproxy-health.XXXXXX")" || exit 2
printf '%s\n' "result=$result" "reason=$reason" "revision=$start_revision" "checked_at=$(date +%s)" \
    "proxy_udp=$proxy_udp" "proxy_tcp=$proxy_tcp" "router_udp=$router_udp" "router_tcp=$router_tcp" > "$stage"
mv -f "$stage" "$record"
stage=''
[ "$result" = ok ]
