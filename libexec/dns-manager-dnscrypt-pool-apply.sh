#!/bin/sh
# Apply a Manager-owned pool. Caller must hold DNS Manager's mutation lock.
# Reads DoH URLs from stdin; no dnsmasq, firewall or other package settings
# are changed here. For initial setup the caller must keep dnsmasq on its
# previous working upstream until this function has succeeded.
set -eu

mode=pool
case ${1:-} in
    --log-format|--upgrade-log) mode=$1; shift ;;
esac
if [ "$mode" != --log-format ]; then
    [ "$#" -eq 2 ] || { echo 'Expected local port and bootstrap IP list' >&2; exit 1; }
    port=$1
    bootstrap=$2
fi
binary=${DNS_MANAGER_DNSCRYPT_BIN:-/usr/sbin/dnscrypt-proxy}
init=${DNS_MANAGER_DNSCRYPT_INIT:-/etc/init.d/dnscrypt-proxy}
config=${DNS_MANAGER_DNSCRYPT_CONFIG:-/etc/dnscrypt-proxy2/dnscrypt-proxy.toml}
generator="$(dirname "$0")/dns-manager-dnscrypt-pool.sh"
# Only touch the Manager journal section, not other logging sections or custom paths.
managed_log_format() {
    awk -v upgrade="$1" '
        /^[[:space:]]*\[/ {
            inlog=($0 ~ /^[[:space:]]*\[query_log\][[:space:]]*(#.*)?$/)
            if (inlog) sections++
        }
        inlog && /^[[:space:]]*file[[:space:]]*=/ {
            files++
            file=$0
            sub(/^[[:space:]]*file[[:space:]]*=[[:space:]]*/, "", file)
            sub(/[[:space:]]*(#.*)?$/, "", file)
            if (file=="\047/tmp/dns-manager-dnscrypt-query.log\047" ||
                file=="\"/tmp/dns-manager-dnscrypt-query.log\"") owned=1
        }
        inlog && /^[[:space:]]*format[[:space:]]*=/ {
            formats++
            if ($0 ~ /=[[:space:]]*(\047tsv\047|"tsv")[[:space:]]*(#.*)?$/) {
                format="tsv"
                if (upgrade) sub(/tsv/, "ltsv")
            } else if ($0 ~ /=[[:space:]]*(\047ltsv\047|"ltsv")[[:space:]]*(#.*)?$/) format="ltsv"
        }
        upgrade { print }
        END {
            if (sections!=1 || files!=1 || !owned || formats!=1 || !format) exit 1
            if (!upgrade) print format
            else if (format!="tsv") exit 1
        }
    ' "$config"
}
if [ "$mode" = --log-format ]; then
    [ -f "$config" ] && [ ! -L "$config" ] && managed_log_format 0
    exit $?
fi
if [ "$mode" = --upgrade-log ]; then
    [ -f "$config" ] && [ ! -L "$config" ] || exit 1
    old_format=$(managed_log_format 0) || exit 1
    [ "$old_format" != ltsv ] || exit 0
    "$init" running >/dev/null 2>&1 || { echo 'DNSCrypt is not running' >&2; exit 1; }
fi

[ -x "$binary" ] && [ -x "$init" ] && [ ! -L "$config" ] || { echo 'DNSCrypt service or config unavailable' >&2; exit 1; }
had_config=0
if [ -e "$config" ]; then
    [ -f "$config" ] || { echo 'DNSCrypt config is not a regular file' >&2; exit 1; }
    had_config=1
fi

dir=$(dirname "$config")
candidate=$(mktemp "$dir/.dnscrypt-pool-new.XXXXXX") || exit 1
backup=$(mktemp "$dir/.dnscrypt-pool-old.XXXXXX") || { rm -f "$candidate"; exit 1; }
changed=0
cleanup() {
    rm -f "$candidate"
    if [ "$changed" -eq 1 ]; then
        if [ "$had_config" -eq 0 ]; then
            "$init" stop >/dev/null 2>&1 || echo 'Failed to stop new DNSCrypt service' >&2
            rm -f "$config" "$backup" || echo 'Failed to remove new DNSCrypt config' >&2
        elif mv -f "$backup" "$config"; then
            "$init" restart >/dev/null 2>&1 || echo 'Failed to restart restored DNSCrypt config' >&2
        else
            echo "Failed to restore previous DNSCrypt config; backup retained at $backup" >&2
        fi
    else
        rm -f "$backup"
    fi
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
if [ "$mode" = --upgrade-log ]; then
    managed_log_format 1 > "$candidate" || exit 1
else
    DNS_MANAGER_QUERY_LOG=$(uci -q get dns-manager.global.dc_query_log 2>/dev/null || :)
    export DNS_MANAGER_QUERY_LOG
    sh "$generator" "$port" "$bootstrap" > "$candidate" || exit 1
fi
"$binary" -config "$candidate" -check >/dev/null 2>&1 || { echo 'Invalid DNSCrypt pool configuration' >&2; exit 1; }
[ "$had_config" -eq 0 ] || cp -p "$config" "$backup" || exit 1
chmod 0600 "$candidate" || exit 1
mv -f "$candidate" "$config" || exit 1
changed=1

pool_query_ok() {
    if command -v dig >/dev/null 2>&1; then
        dig @127.0.0.1 -p "$port" example.com A +time=2 +tries=1 +short 2>/dev/null |
            awk '/^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ && $0 !~ /^127\./ && $0 != "0.0.0.0" {ok=1} END {exit !ok}'
    elif command -v nslookup >/dev/null 2>&1; then
        nslookup -port="$port" example.com 127.0.0.1 2>/dev/null |
            awk '/^Address [0-9]+: / {a=$NF} /^Address: / {a=$2} a ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ && a !~ /^127\./ && a != "0.0.0.0" {ok=1} END {exit !ok}'
    else
        return 1
    fi
}

ok=0
if "$init" restart >/dev/null 2>&1; then
    attempts=10
    [ "${DNS_MANAGER_AUTO_CATALOG:-0}" != 1 ] || attempts=20
    while [ "$attempts" -gt 0 ]; do
        if "$init" running >/dev/null 2>&1 && pool_query_ok; then ok=1; break; fi
        attempts=$((attempts - 1))
        [ "$attempts" -eq 0 ] || sleep 1
    done
fi
if [ "$ok" -eq 1 ]; then changed=0; exit 0; fi

# Preserve the previous pool when the new service or DNS query fails.
echo 'New DNSCrypt pool did not answer; restoring previous config' >&2
exit 1
