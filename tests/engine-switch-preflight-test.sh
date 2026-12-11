#!/bin/sh
set -eu
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin" "$tmp/helpers"
cat > "$tmp/manager" <<'MOCK_MANAGER'
preflight_readonly() { return 0; }
init_dirs() { return 0; }
load_config() { return 0; }
local_dns_query_ok() { return 1; }
acquire_mutation_lock() { return 0; }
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
chmod +x "$tmp/bin/uci"
export PATH="$tmp/bin:$PATH"
export DNS_MANAGER_MANAGER="$tmp/manager"
export DNS_MANAGER_DNSCRYPT_HELPERS="$tmp/helpers"
export DNS_MANAGER_HDP_BIN=/bin/true DNS_MANAGER_DNSCRYPT_BIN=/bin/true
for engine in https-dns-proxy dnscrypt-proxy2; do
    for package in firewall https-dns-proxy dhcp dns-manager none; do
        AUDIT_CASE="$tmp/$engine-$package"
        PENDING_CONFIG="$package"
        DNS_MANAGER_DNSCRYPT_RUNTIME_DIR="$AUDIT_CASE/run"
        DNS_MANAGER_DNSCRYPT_CONFIG_DIR="$AUDIT_CASE/config"
        export AUDIT_CASE PENDING_CONFIG DNS_MANAGER_DNSCRYPT_RUNTIME_DIR DNS_MANAGER_DNSCRYPT_CONFIG_DIR
        if sh libexec/dns-manager-engine-switch.sh "$engine"; then
            echo "unexpected successful engine switch" >&2; exit 1
        fi
        output="$DNS_MANAGER_DNSCRYPT_RUNTIME_DIR/jobs/engine/output"
        if [ "$package" = none ]; then
            [ -e "$AUDIT_CASE/reached-watchdog" ] || exit 1
        else
            [ ! -e "$AUDIT_CASE/reached-watchdog" ] || exit 1
            grep -Fq "UCI: $package" "$output"
        fi
        ! grep -Fq 'Удаляю привязки устройств.' "$output"
    done
done
printf 'OK: engine switches reject staged changes before resetting DNS\n'

# Read-only probe on the exact script: no routers or services involved.
body="$tmp/verify.sh"
awk '/^verify_engine_dns_path\(\) \{/,/^}/' libexec/dns-manager-engine-switch.sh > "$body"
[ -s "$body" ]
. "$body"
local_dns_query_ok() {
    [ "$2" = example.com ] || return 1
    printf '%s\n' "$1" >> "$tmp/queries"
    case " $answers " in *" $1 "*) return 0;; *) return 1;; esac
}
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
probe_line=$(grep -n '^verify_engine_dns_path "\$target"' libexec/dns-manager-engine-switch.sh | cut -d: -f1)
commit_line=$(grep -n '^uci commit dns-manager' libexec/dns-manager-engine-switch.sh | cut -d: -f1)
[ "$probe_line" -lt "$commit_line" ]
printf 'OK: engine switches require live proxy and router DNS readback\n'
