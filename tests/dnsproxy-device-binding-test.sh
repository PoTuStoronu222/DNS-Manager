#!/bin/sh
set -eu
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
export FIXTURE="$d"
mkdir -p "$d/manager/config" "$d/manager/device-dns" "$d/init.d"
assignments="$d/manager/config/device-dns.conf"
pool="$d/manager/config/dnsproxy.pool"
service="$d/init.d/dns-manager-device-dns"
mac='02:00:00:0a:0b:0c'
other='02:00:00:00:00:02'
printf 'dnsproxy\n' > "$d/manager/config/dnscrypt-engine"
printf 'device|1|tls://dns.one:853\ndevice|2|tls://dns.two:853\n' > "$pool"
revision="$(sha256sum "$pool" | cut -d' ' -f1)"

# Source the RPC functions only. Every executable and writable path involved in
# assignment is mocked or remapped to this fixture; DNS calls never leave it.
awk '/^EOF_DEVICE_DNS_SERVICE$/ {rpc=1}
     rpc && /^dmd_dp_port\(\) \{/ {out=1}
     /^uninstall_status_json\(\) \{/ {out=0}
     out {print}' dns-manager-luci.sh |
    sed -e "s|/etc/dns-manager|$d/manager|g" -e "s|/etc/init.d/|$d/init.d/|g" > "$d/binding.sh"
. "$d/binding.sh"
export BAD_RESP='' BAD_RULE='' FIREWALL='' ENGINE=dnsproxy
export FAIL_TCP_PORT='' FAIL_RESTART='' MISSING_LIVE_TCP=''
cat > "$service" <<'INIT'
#!/bin/sh
set -eu
f="$FIXTURE"
case "$1" in
    enable) : > "$f/enabled" ;;
    enabled) [ -f "$f/enabled" ] ;;
    disable) rm -f "$f/enabled" ;;
    restart)
        calls="$(cat "$f/restarts" 2>/dev/null || echo 0)"
        calls="$((calls + 1))"; printf '%s\n' "$calls" > "$f/restarts"
        [ "$FAIL_RESTART" != "$calls" ] || exit 1
        file="$f/manager/config/device-dns.conf"
        staged="$f/manager/device-dns/redirects.nft"
        : > "$staged"
        printf 'table inet fw4 {\n chain dstnat {\n' > "$f/nft"
        if [ -f "$file" ]; then
            while IFS='|' read -r mac slots; do
                [ -n "$mac" ] || continue
                mask=0
                for slot in $(printf '%s' "$slots" | tr ',' ' '); do mask=$((mask | (1 << (slot-1)))); done
                port="$((54100 + mask))"
                for proto in udp tcp; do
                    printf 'iifname "br-lan" ether saddr %s %s dport 53 redirect to :%s\n' "$mac" "$proto" "$port" >> "$staged"
                done
                printf 'iifname "br-lan" ether saddr %s udp dport 53 redirect to :%s\n' "$mac" "$port" >> "$f/nft"
                if [ "$MISSING_LIVE_TCP" != "$port" ]; then
                    printf 'iifname "br-lan" ether saddr %s tcp dport 53 redirect to :%s\n' "$mac" "$port" >> "$f/nft"
                fi
            done < "$file"
        fi
        printf ' }\n}\n' >> "$f/nft"
        ;;
    *) exit 99 ;;
esac
INIT
chmod +x "$service"
uci() {
    case "$*" in
        '-q get dns-manager.global.active_engine') printf '%s\n' "$ENGINE";;
        '-q get network.lan.device') printf 'br-lan\n';;
        '-q changes firewall') case "$FIREWALL" in error) return 1;; pending) echo pending;; esac;;
        *) return 99;;
    esac
}
nft() {
    [ "$*" = '-n list chain inet fw4 dstnat' ] || return 99
    printf 'nft\n' >> "$d/nft-reads"
    case "$BAD_RULE" in
        peer) sed "/$other tcp /d" "$d/nft";;
        peer-once)
            if [ "$(cat "$d/restarts")" = 1 ]; then sed "/$other tcp /d" "$d/nft"; else cat "$d/nft"; fi;;
        partial) cat "$d/nft"; return 1;;
        missing) return 1;;
        wrong-interface) sed 's/br-lan/br-guest/g' "$d/nft";;
        duplicate) cat "$d/nft" "$d/nft";;
        *) cat "$d/nft";;
    esac
}
ubus() {
    case "$*" in
        *'service list'*) printf 'SERVICE\n';;
        *'network.interface.lan status'*) printf 'lan\n' >> "$d/lan-reads"; printf 'LAN\n';;
        *) return 99;;
    esac
}
jsonfilter() {
    local input
    input="$(cat)"
    case "$input:$*" in
        'SERVICE:'*'.instances.slot1.pid') printf '101\n';;
        'SERVICE:'*'.instances.slot2.pid') printf '102\n';;
        'LAN:'*'address'*) printf '%s\n' "$LAN";;
        *) return 99;;
    esac
}
readlink() {
    case "$1" in /proc/101/exe|/proc/102/exe) printf '/usr/bin/dnsproxy\n';; *) return 99;; esac
}
listener_port_exists() {
    case "$1" in 15401|15402|54101|54102|54103|54163) :;; *) return 99;; esac
}
dig() {
    local port='' transport='' expect_port=0 lan=''
    for arg in "$@"; do
        if [ "$expect_port" = 1 ]; then port="$arg"; expect_port=0; continue; fi
        case "$arg" in
            -p) expect_port=1;;
            @*) lan="$arg";;
            +tcp|+notcp) transport="$arg";;
        esac
    done
    [ "$lan" = '@192.0.2.1' ] && [ -n "$transport" ] || return 99
    printf '%s %s\n' "$port" "$transport" >> "$d/queries"
    if [ "$transport" = '+tcp' ] && [ "$FAIL_TCP_PORT" = "$port" ]; then return 1; fi
    case "$BAD_RESP" in
        truncated) printf ';; flags: qr tc rd ra; QUERY: 1, ANSWER: 1\n';;
        loopback) printf ';; status: NOERROR,\nexample.org. 22 IN A 127.0.0.1\n'; return;;
    esac
    printf ';; status: NOERROR,\nexample.org. 22 IN A 192.0.2.2\n'
}
# Re-sourcing the manager would discard its existing lock ownership and
# scratch directory. Keep the real lock functions, mapping paths into $d.
awk '/^acquire_mutation_lock\(\) \{/ || /^release_mutation_lock\(\) \{/ {out=1}
     out {print} /^}$/ {out=0}' dns-manager.sh > "$d/lock.sh"
. "$d/lock.sh"
STATE_DIR="$d/runtime"
MUTATION_LOCK_DIR="$STATE_DIR/mutation.lock"
mkdir -p "$STATE_DIR"
load_manager() {
    MUTATION_LOCK_HELD=0
    printf 'source\n' >> "$d/load"
    load_config
}
load_config() { SLOT_1=doh1; SLOT_2=doh2; PORT_1=15401; PORT_2=15402; }
refresh_runtime_capabilities() { :; }
detect_steer_dns_runtime() { STEER_DNS_ACTIVE=0; }
sleep() { :; }
json_ok() { printf 'ok\n' > "$d/reply"; }
json_error() { printf '%s\n' "$*" > "$d/reply"; }

reset_fixture() {
    rm -f "$assignments" "$d/reply" "$d/enabled" "$d/queries" "$d/restarts" "$d/nft"
    [ ! -d "$MUTATION_LOCK_DIR" ] || { echo 'leaked mutation lock'; exit 1; }
    : > "$d/load"
    : > "$d/nft-reads"
    : > "$d/lan-reads"
    ENGINE=dnsproxy
    printf 'dnsproxy\n' > "$d/manager/config/dnscrypt-engine"
    LAN=192.0.2.1
    BAD_RESP=''; BAD_RULE=''; FIREWALL=''
    FAIL_TCP_PORT=''
    FAIL_RESTART=''
    MISSING_LIVE_TCP=''
}
replace() { set_device_dns_json "$mac" "dp:$revision:2"; }
bind_old() {
    printf '%s|1\n%s|1\n' "$mac" "$other" > "$assignments"
    cp "$assignments" "$d/previous"
    : > "$d/enabled"
}
reset_fixture
replace
grep -Fxq ok "$d/reply"
grep -Fxq "$mac|2" "$assignments"
grep -Fxq '54102 +notcp' "$d/queries"
grep -Fxq '54102 +tcp' "$d/queries"
[ "$(wc -l < "$d/load")" = 1 ] || { echo 'manager sourced twice'; exit 1; }

reset_fixture
bind_old
FAIL_TCP_PORT=54102
replace
cmp "$assignments" "$d/previous"
[ -f "$d/enabled" ]
grep -Fq 'Прежняя привязка восстановлена.' "$d/reply"
grep -Fxq '54102 +notcp' "$d/queries"
grep -Fxq '54102 +tcp' "$d/queries"
grep -Fxq '54101 +notcp' "$d/queries"
grep -Fxq '54101 +tcp' "$d/queries"

for initial in absent empty; do
    reset_fixture
    if [ "$initial" = empty ]; then
        : > "$assignments"
        : > "$d/enabled"
    fi
    FAIL_TCP_PORT=54102
    replace
    grep -Fq 'DNS Manager не перенаправляет запросы этого устройства.' "$d/reply"
    ! grep -Fq "$mac" "$d/nft"
    if [ "$initial" = absent ]; then
        [ ! -e "$assignments" ] && [ ! -e "$d/enabled" ]
    else
        [ -f "$assignments" ] && [ ! -s "$assignments" ] && [ -f "$d/enabled" ]
    fi
done

reset_fixture
bind_old
FAIL_TCP_PORT=54102
FAIL_RESTART=2
replace
cmp "$assignments" "$d/previous"
grep -Fq 'Откат не подтверждён' "$d/reply"
! grep -Fq 'Прежняя привязка восстановлена' "$d/reply"

reset_fixture
MISSING_LIVE_TCP=54102
replace
[ ! -e "$assignments" ]
grep -Fq 'DNS Manager не перенаправляет запросы этого устройства.' "$d/reply"
[ ! -e "$d/queries" ]

reset_fixture
bind_old
set_device_dns_json "$mac" "dp:$revision:"
grep -Fxq ok "$d/reply"
! grep -Fq "$mac" "$d/nft"
grep -Fxq "$other|1" "$assignments"
[ -f "$d/enabled" ]
echo 'OK: device binding UDP/TCP, live redirects, prior assignment, no/bare config, failed rollback and removal'

use_doh() {
    ENGINE=https-dns-proxy
    printf '%s\n' "$ENGINE" > "$d/manager/config/dnscrypt-engine"
}
for e in dnsproxy https-dns-proxy; do
    for reason in pending error; do
        reset_fixture
        [ "$e" = dnsproxy ] || use_doh
        FIREWALL=$reason
        if [ "$e" = dnsproxy ]; then replace; else set_device_dns_json "$mac" 2; fi
        grep -Fq firewall "$d/reply"
        [ ! -e "$d/restarts" ] && [ ! -e "$assignments" ] || exit 1
    done
    for bad in wrong-interface missing duplicate; do
        reset_fixture
        [ "$e" = dnsproxy ] || use_doh
        BAD_RULE=$bad
        if [ "$e" = dnsproxy ]; then replace; else set_device_dns_json "$mac" 2; fi
        [ ! -e "$assignments" ]
        grep -Fq 'Привязку не удалось применить' "$d/reply"
    done
done
reset_fixture
use_doh
MISSING_LIVE_TCP=54102
set_device_dns_json "$mac" 2
[ ! -e "$assignments" ]
grep -Fq 'DNS Manager не перенаправляет' "$d/reply"
reset_fixture
use_doh
set_device_dns_json "$mac" 2
grep -Fxq ok "$d/reply"
[ -f "$d/enabled" ]
grep -Fxq '54102 +tcp' "$d/queries"
set_device_dns_json "$mac" ''
grep -Fxq ok "$d/reply"
[ ! -f "$d/enabled" ]
reset_fixture
use_doh
bind_old
FAIL_TCP_PORT=54102
set_device_dns_json "$mac" 2
cmp "$assignments" "$d/previous"
grep -Fq 'Прежняя привязка восстановлена.' "$d/reply"
grep -Fxq '54101 +tcp' "$d/queries"
reset_fixture
printf '%s|1\n' "$(printf '%s' "$mac" | tr 'a-f' 'A-F')" > "$assignments"
replace
[ "$(wc -l < "$assignments")" = 1 ]
grep -Fxq "$mac|2" "$assignments"
for bad in truncated loopback; do
    reset_fixture
    BAD_RESP=$bad
    replace
    [ ! -e "$assignments" ]
    grep -Fq 'Привязку не удалось применить' "$d/reply"
done
reset_fixture
set_device_dns_json "$mac" "dp:$revision:$(printf '1\n2')"
[ ! -e "$assignments" ] && [ ! -e "$d/restarts" ] || exit 1
set_device_dns_json "$(printf '%s\nbad' "$mac")" "dp:$revision:1"
[ ! -e "$assignments" ] && [ ! -e "$d/restarts" ] || exit 1
reset_fixture
echo 'OK: DoH and AdGuard guard firewall, lock, LAN and DNS readback, autostart, malformed input'

# Service restart replaces the whole set. A healthy requested device cannot
# compensate for another device losing one transport.
for engine in dnsproxy https-dns-proxy; do
    for failure in peer-once peer; do
        reset_fixture
        bind_old
        BAD_RULE=$failure
        if [ "$engine" = dnsproxy ]; then replace; else use_doh; set_device_dns_json "$mac" 2; fi
        if grep -Fxq ok "$d/reply"; then echo 'FAIL: missing TCP on peer was accepted'; exit 1; fi
        cmp "$assignments" "$d/previous"
        if [ "$failure" = peer ]; then
            grep -Fq 'Откат не подтверждён' "$d/reply"
        else
            grep -Fq 'Прежняя привязка восстановлена.' "$d/reply"
        fi
    done
done

reset_fixture
bind_old
printf '02:00:00:00:00:03|2,1\n02:00:00:00:00:04|1,2\n02:00:00:00:00:05|1,2,3,4,5,6\n' >> "$assignments"
"$service" restart
dmd_verify_bindings
[ "$(wc -l < "$d/nft-reads")" = 1 ] || { echo 'FAIL: repeated nft reads'; exit 1; }
[ "$(wc -l < "$d/lan-reads")" = 1 ] || { echo 'FAIL: repeated LAN reads'; exit 1; }
[ "$(wc -l < "$d/queries")" = 6 ]
for port in 54101 54103 54163; do
    for proto in +notcp +tcp; do [ "$(grep -Fxc "$port $proto" "$d/queries")" = 1 ]; done
done
for bad in peer partial wrong-interface missing duplicate; do
    BAD_RULE=$bad
    : > "$d/queries"
    if dmd_verify_bindings; then echo "FAIL: invalid snapshot $bad"; exit 1; fi
    [ ! -s "$d/queries" ] || { echo "FAIL: queried before validating $bad"; exit 1; }
done
BAD_RULE=''
FAIL_TCP_PORT=54103
if dmd_verify_bindings; then echo 'FAIL: TCP failure on a shared port'; exit 1; fi
FAIL_TCP_PORT=''
cp "$assignments" "$d/set"
for bad in "$mac|1" "$mac|1,7" 'invalid|1' "$other|2|"; do
    cp "$d/set" "$assignments"
    printf '%s\n' "$bad" >> "$assignments"
    if dmd_verify_bindings; then echo 'FAIL: malformed or duplicate binding'; exit 1; fi
done
reset_fixture
echo 'OK: single nft snapshot, every peer validated, one UDP/TCP pair per distinct port, peer rollback'

# rc.common invokes procd_kill regardless of the return status of stop_service.
# An unsuccessful firewall reload must abort that shell before listeners are killed.
awk '/^EOF_DEVICE_DNS_SERVICE$/{exit}
    /^(stop_service|dmd_remove_include|dmd_firewall_clean|dmd_fail_open|reload_service)\(\) \{/{out=1}
    out {print} /^}$/{out=0}' dns-manager-luci.sh |
    sed -e "s|/etc/init.d/firewall|$d/fw|g" -e "s|/etc/nftables.d|$d/nftables.d|g" > "$d/stop"
(
    . "$d/stop"
    DMD_INCLUDE=dns_manager_device_dns
    DMD_BASE="$d/manager/device-dns"; DMD_NFT="$DMD_BASE/redirects.nft"
    mkdir -p "$DMD_BASE/profiles"
    dmd_log() { printf '%s\n' "$1" >> "$d/stopping"; }
    uci(){ case "$*" in '-q changes firewall') return 0;; *) return 1;; esac; }
    printf '#!/bin/sh\nexit 1\n' > "$d/fw"
    chmod +x "$d/fw"
    printf 'iifname "br-lan" ether saddr %s tcp dport 53 redirect to :54101\n' "$mac" > "$DMD_NFT"
    cp "$DMD_NFT" "$d/nft"
    if (stop_service; echo kill >> "$d/stopping"); then echo 'FAIL: killed listener after firewall failure'; exit 1; fi
    if dmd_fail_open; then echo 'FAIL: claimed fallback after firewall failure'; exit 1; fi
    [ -d "$DMD_BASE/profiles" ] && [ -s "$DMD_NFT" ]
    ! grep -qE 'kill|clients fall back' "$d/stopping"
    printf '#!/bin/sh\nexit 0\n' > "$d/fw"
    if (stop_service; echo kill >> "$d/stopping"); then echo 'FAIL: residual live rule'; exit 1; fi
    : > "$d/nft"
    (stop_service; echo kill >> "$d/stopping")
    [ "$(grep -c '^kill$' "$d/stopping")" = 1 ]
    [ ! -e "$DMD_NFT" ]
)
echo 'OK: failed firewall reload or live redirects retain listeners'

# Core/rollback starts backend.sh as a separate program, without sourcing
# dns-manager. Exercise its real CLI dispatch and only mock external commands.
reset_fixture
bind_old
"$service" restart
{
    echo 'd=$FIXTURE; LAN=192.0.2.1'
    echo 'sleep() { :; }'
    awk '/^(uci|nft|ubus|jsonfilter|dig)\(\) \{/{out=1} out{print} /^}$/{out=0}' "$0"
    awk '/^EOF_RPC$/{exit} out{print} /cat > "\$BACKEND_STAGE" <<.EOF_RPC.$/{out=1}' dns-manager-luci.sh |
        sed -e "s|/etc/dns-manager|$d/manager|g" -e "s|/var/run/dns-manager|$d/run|g"
} > "$d/cli"
sh "$d/cli" verify_device_bindings
[ "$(wc -l < "$d/queries")" = 2 ]
FAIL_TCP_PORT=54101
if sh "$d/cli" verify_device_bindings; then echo 'FAIL: CLI accepted TCP loss'; exit 1; fi
echo 'OK: backend CLI verifies actual UDP/TCP independently of the manager process'
