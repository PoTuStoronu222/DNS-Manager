#!/bin/sh
set -eu
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin" "$tmp/helpers"
cat > "$tmp/manager" <<'MOCK_MANAGER'
TMP_DIR="$(mktemp -d "/tmp/dnsmgr.$$-XXXXXX")" || return 1
printf '%s\n' "$TMP_DIR" > "$AUDIT_CASE/manager-scratch"
preflight_readonly() { return 0; }
init_dirs() { return 0; }
load_config() {
    [ "$(cat "$AUDIT_CASE/live-config")" = newest ] || return 1
    touch "$AUDIT_CASE/manager-loaded"
}
local_dns_query_ok() { return 1; }
local_dns_pair_ok() { return 1; }
acquire_mutation_lock() {
    [ "${BLOCK_LOCK:-0}" = 0 ] || return 1
    printf '%s\n' newest > "$AUDIT_CASE/live-config"
}
release_mutation_lock() { return 0; }
MOCK_MANAGER
cat > "$tmp/bin/uci" <<'MOCK_UCI'
#!/bin/sh
case "$*" in
    "-q changes $PENDING_CONFIG") printf 'staged edit\n';;
    "-q changes "*) ;;
    "-q get dns-manager.global.hdp_query_log") exit 1;;
    *) echo "Unexpected UCI call: $*" >&2; exit 97;;
esac
MOCK_UCI
cat > "$tmp/helpers/dns-manager-watchdog-common.sh" <<'MOCK_WATCHDOG'
dns_manager_stop_watchdog() {
    touch "$AUDIT_CASE/reached-watchdog"
    return 1
}
MOCK_WATCHDOG
cat > "$tmp/helpers/dns-manager-dnscrypt-source.sh" <<'MOCK_SOURCE'
touch "$AUDIT_CASE/catalog-checked"
[ "${BLOCK_CATALOG:-0}" = 0 ]
MOCK_SOURCE
chmod +x "$tmp/bin/uci"
export PATH="$tmp/bin:$PATH"
export DNS_MANAGER_MANAGER="$tmp/manager"
export DNS_MANAGER_DNSCRYPT_HELPERS="$tmp/helpers"
export DNS_MANAGER_HDP_BIN=/bin/true DNS_MANAGER_DNSCRYPT_BIN=/bin/true
sed -e 's/^switch_snapshot() {/unused_switch_snapshot() {/' \
    -e 's/^switch_restore_previous() {/unused_switch_restore_previous() {/' \
    -e 's/^switch_probe_upstreams() (/unused_switch_probe_upstreams() (/' \
    -e 's/^switch_log() {/unused_switch_log() {/' libexec/dns-manager-engine-switch.sh > "$tmp/switch-original"
awk '/^trap cleanup EXIT/ && !done {
    print "switch_snapshot() { touch \"$AUDIT_CASE/snapshot\"; }"
    print "switch_restore_previous() { touch \"$AUDIT_CASE/restored\"; }"
    print "switch_probe_upstreams() { touch \"$AUDIT_CASE/probed\"; [ \"${BLOCK_PROBE:-0}\" = 0 ]; }"
    print "switch_log() { :; }"
    done=1
} {print}' "$tmp/switch-original" > "$tmp/switch"

for engine in https-dns-proxy dnscrypt-proxy2; do
    for package in firewall https-dns-proxy dhcp dns-manager none; do
        AUDIT_CASE="$tmp/$engine-$package"
        PENDING_CONFIG="$package"
        DNS_MANAGER_DNSCRYPT_RUNTIME_DIR="$AUDIT_CASE/run"
        DNS_MANAGER_DNSCRYPT_CONFIG_DIR="$AUDIT_CASE/config"
        export AUDIT_CASE PENDING_CONFIG DNS_MANAGER_DNSCRYPT_RUNTIME_DIR DNS_MANAGER_DNSCRYPT_CONFIG_DIR
        if sh "$tmp/switch" "$engine"; then
            echo "unexpected successful engine switch" >&2; exit 1
        fi
        [ -f "$AUDIT_CASE/manager-loaded" ] && [ ! -e "$(cat "$AUDIT_CASE/manager-scratch")" ]
        output="$DNS_MANAGER_DNSCRYPT_RUNTIME_DIR/jobs/engine/output"
        if [ "$package" = none ]; then
            [ -e "$AUDIT_CASE/reached-watchdog" ] && [ -e "$AUDIT_CASE/snapshot" ] &&
                [ -e "$AUDIT_CASE/restored" ] || exit 1
            if [ "$engine" = dnscrypt-proxy2 ]; then
                [ -e "$AUDIT_CASE/catalog-checked" ] && [ ! -e "$AUDIT_CASE/probed" ] || exit 1
            else
                [ -e "$AUDIT_CASE/probed" ] && [ ! -e "$AUDIT_CASE/catalog-checked" ] || exit 1
            fi
        else
            [ ! -e "$AUDIT_CASE/reached-watchdog" ] || exit 1
            grep -Fq "UCI: $package" "$output"
        fi
        ! grep -Fq 'Удаляю привязки устройств.' "$output"
    done
done
AUDIT_CASE="$tmp/verify-offline"; DNS_MANAGER_DNSCRYPT_RUNTIME_DIR="$AUDIT_CASE/run"; DNS_MANAGER_DNSCRYPT_CONFIG_DIR="$AUDIT_CASE/config"
export AUDIT_CASE DNS_MANAGER_DNSCRYPT_RUNTIME_DIR DNS_MANAGER_DNSCRYPT_CONFIG_DIR
if BLOCK_PROBE=1 sh "$tmp/switch" https-dns-proxy verify; then exit 1; fi
[ -e "$AUDIT_CASE/probed" ] && [ ! -e "$AUDIT_CASE/snapshot" ] && [ ! -e "$AUDIT_CASE/reached-watchdog" ]
grep -Fq 'Текущий DNS не менялся.' "$AUDIT_CASE/run/jobs/engine/output"
AUDIT_CASE="$tmp/catalog-offline"; DNS_MANAGER_DNSCRYPT_RUNTIME_DIR="$AUDIT_CASE/run"; DNS_MANAGER_DNSCRYPT_CONFIG_DIR="$AUDIT_CASE/config"
export AUDIT_CASE DNS_MANAGER_DNSCRYPT_RUNTIME_DIR DNS_MANAGER_DNSCRYPT_CONFIG_DIR
if BLOCK_CATALOG=1 sh "$tmp/switch" dnscrypt-proxy2 verify; then exit 1; fi
[ -e "$AUDIT_CASE/catalog-checked" ] && [ ! -e "$AUDIT_CASE/probed" ] &&
    [ ! -e "$AUDIT_CASE/reached-watchdog" ] && [ -e "$AUDIT_CASE/restored" ]
AUDIT_CASE="$tmp/setup-offline"; DNS_MANAGER_DNSCRYPT_RUNTIME_DIR="$AUDIT_CASE/run"; DNS_MANAGER_DNSCRYPT_CONFIG_DIR="$AUDIT_CASE/config"
export AUDIT_CASE DNS_MANAGER_DNSCRYPT_RUNTIME_DIR DNS_MANAGER_DNSCRYPT_CONFIG_DIR
if BLOCK_PROBE=1 sh "$tmp/switch" https-dns-proxy setup; then exit 1; fi
[ ! -e "$AUDIT_CASE/probed" ] && [ -e "$AUDIT_CASE/snapshot" ] && [ -e "$AUDIT_CASE/reached-watchdog" ]
AUDIT_CASE="$tmp/busy-lock"; DNS_MANAGER_DNSCRYPT_RUNTIME_DIR="$AUDIT_CASE/run"; DNS_MANAGER_DNSCRYPT_CONFIG_DIR="$AUDIT_CASE/config"
export AUDIT_CASE DNS_MANAGER_DNSCRYPT_RUNTIME_DIR DNS_MANAGER_DNSCRYPT_CONFIG_DIR
mkdir -p "$DNS_MANAGER_DNSCRYPT_RUNTIME_DIR/jobs/engine"
printf '%s\n' owned-by-active-job > "$DNS_MANAGER_DNSCRYPT_RUNTIME_DIR/jobs/engine/dnsproxy.request"
if BLOCK_LOCK=1 sh "$tmp/switch" dnsproxy verify; then exit 1; fi
[ ! -e "$AUDIT_CASE/manager-loaded" ] && [ ! -e "$(cat "$AUDIT_CASE/manager-scratch")" ]
[ "$(cat "$DNS_MANAGER_DNSCRYPT_RUNTIME_DIR/jobs/engine/dnsproxy.request")" = owned-by-active-job ]
printf 'OK: engine switch locks before reading and cleans only its own scratch state\n'

# Read-only probe on the exact script: no routers or services involved.
body="$tmp/verify.sh"
awk '/^[[:space:]]*verify_engine_dns_path\(\) \{/,/^}/' libexec/dns-manager-engine-switch.sh > "$body"
[ -s "$body" ]
. "$body"
local_dns_query_ok() {
    [ "$2" = example.com ] || return 1
    printf '%s\n' "$1" >> "$tmp/queries"
    case " $answers " in *" $1 "*) return 0;; *) return 1;; esac
}
local_dns_pair_ok() { local_dns_query_ok "$@"; }
check_probes() {
    expect=$1; answers=$2; sequence=$3; shift 3
    : > "$tmp/queries"
    actual=0
    verify_engine_dns_path "$@" >/dev/null || actual=$?
    [ "$actual" -eq "$expect" ] && [ "$(paste -sd' ' "$tmp/queries")" = "$sequence" ]
}
check_probes 0 '5053 53' '5053 53' https-dns-proxy 5053 5054
check_probes 0 '5054 53' '5053 5054 53' https-dns-proxy 5053 5054
check_probes 1 '53' '5053 5054' https-dns-proxy 5053 5054
check_probes 1 '5053' '5053 53' https-dns-proxy 5053 5054
check_probes 0 '53' '53' dnscrypt-proxy2
check_probes 1 '' '53' dnscrypt-proxy2
probe_line=$(grep -n '^[[:space:]]*verify_engine_dns_path "\$target"' libexec/dns-manager-engine-switch.sh | cut -d: -f1)
commit_line=$(grep -n '^uci commit dns-manager' libexec/dns-manager-engine-switch.sh | cut -d: -f1)
[ "$probe_line" -lt "$commit_line" ]
printf 'OK: engine switches require live proxy and router DNS readback\n'

# Both settings share the same guard: do not globally commit an administrator's
# pending UCI edits to the firewall, proxy or DHCP package.
eval "$(sed -n '/^apply_live_setting() {$/,/^}$/p' dns-manager-luci.sh)"
effects=
acquire_mutation_lock(){ return 0; }
release_mutation_lock(){ return 0; }
load_config(){ FORCE_DOH=1; }
_apply_extras_now_impl(){ effects="$effects $1"; }
uci(){ [ "$3" != "$pending" ] || printf 'staged edit\n'; }
for set_name in force encrypted_dns; do
    for pending in firewall https-dns-proxy dhcp; do
        if apply_live_setting "$set_name" 1; then
            echo "unsafe apply accepted staged $pending for $set_name" >&2
            exit 1
        fi
        [ -z "$effects" ] && [ -n "$LIVE_SETTING_ERROR" ]
    done
    pending=none
    apply_live_setting "$set_name" 1
    [ "$effects" = " $set_name" ]
    effects=
done
echo 'OK: DNS policy changes refuse unrelated staged packages'

# OpenWrt on Xiaomi has hexdump but may not ship od.
awk '/^switch_probe_upstreams\(\) \(/ {seen=1} seen {print} seen && /^\)$/ {exit}' libexec/dns-manager-engine-switch.sh > "$tmp/wire-probe"
. "$tmp/wire-probe"
runtime="$tmp"
(
    command(){
        case "$*" in '-v curl'|'-v hexdump') return 0;; '-v od') return 1;; *) builtin command "$@";; esac
    }
    curl(){ return "${BAD_HTTP:-0}"; }
    hexdump(){ printf '%s\n' "${DNS_HEADER:-18 52 129 128 0 1 0 1 0 0 0 0}"; }
    switch_probe_upstreams
    if BAD_HTTP=1 switch_probe_upstreams; then exit 1; fi
    if DNS_HEADER='18 52 129 130 0 1 0 0 0 0 0 0' switch_probe_upstreams; then exit 1; fi
    if DNS_HEADER='18 52 1 128 0 1 0 1 0 0 0 0' switch_probe_upstreams; then exit 1; fi
)
echo 'OK: BusyBox hexdump validates positive DNS answers without od'

# Verify real transport selection and reject misleading answers without WAN.
(
    awk '/^local_dns_pair_ok\(\) \{/ {p=1} p{print} p&&/^}$/ {exit}' dns-manager.sh > "$tmp/pair"
    . "$tmp/pair"
    sleep(){ :; }
    dig(){
        case " $* " in
            *" +notcp +ignore "*) echo udp >> "$tmp/probes";;
            *" +tcp +ignore "*) echo tcp >> "$tmp/probes"; [ "$fault" != tcp ] || return 1;;
            *) return 1;;
        esac
        [ "$fault" != tc ] || echo ';; flags: qr tc rd; QUERY: 1'
        echo ';; status: NOERROR,'
        echo 'example.com. 42 IN A 192.0.2.7'
    }
    fault=none
    local_dns_pair_ok 53 example.com
    [ "$(paste -sd' ' "$tmp/probes")" = 'udp tcp' ]
    for fault in tcp tc; do
        if local_dns_pair_ok 53 example.com; then exit 1; fi
    done
)
echo 'OK: explicit router UDP/TCP, no fallback on truncated replies'
