#!/bin/sh
# Apply only a complete, isolated DHCP candidate. Never commit the caller's UCI deltas.
set -eu
umask 077
mode=encrypted
case "${1:-}" in restore|clean) mode=stock; shift ;; rollback) mode=rollback; shift ;; esac
[ "$#" -eq 1 ] || exit 2
port=$1
case "$port" in ''|*[!0-9]*) exit 2;; esac
[ "$port" -gt 0 ] && [ "$port" -le 65535 ] || exit 2
live=${DNS_MANAGER_DHCP_FILE:-/etc/config/dhcp}
delta=${DNS_MANAGER_DHCP_DELTA:-/tmp/.uci/dhcp}
[ -f "$live" ] && [ ! -L "$live" ] && [ ! -L "$delta" ] || exit 1
tx=${DNS_MANAGER_DNSCRYPT_DHCP_TX:-}
owned=0
if [ -z "$tx" ]; then
    [ "$mode" != rollback ] || exit 2
    tx=$(mktemp -d /tmp/dnscrypt-dhcp.XXXXXX) || exit 1
    owned=1
fi
[ -d "$tx" ] && [ ! -L "$tx" ] || exit 1
# -P can leave all changes in the delta file even after commit. Use -t
# to commit the private package, then read the file with a separate empty
# savedir so a staged change cannot masquerade as an on-disk update.
stage() { uci -c "$tx" -t "$tx/delta" "$@"; }
readback() { uci -c "$tx" -t "$tx/readback" -q get "$1"; }
same_file() {
    a=$(sha256sum "$1") && b=$(sha256sum "$2") && [ "${a%% *}" = "${b%% *}" ]
}
publish() (
    [ -s "$1" ] && [ -f "$live" ] && [ ! -L "$live" ] || return 1
    mkdir -p "$(dirname "$delta")" || return 1
    exec 8<"$live" 9>>"$delta"
    flock -n 8 && flock -n 9 || return 1
    [ ! -s "$delta" ] && same_file "$live" "$2" || return 1
    tmp=$(mktemp "$live.dnscrypt.XXXXXX") || return 1
    trap 'rm -f "$tmp"' EXIT
    cp -p "$1" "$tmp" && same_file "$tmp" "$1" && mv -f "$tmp" "$live"
)
recover() {
    if ! same_file "$live" "$tx/before"; then
        publish "$tx/before" "$tx/dmdhcp" || return 1
    fi
    [ ! -s "$delta" ] && service dnsmasq restart
}
changed=0
cleanup() {
    trap - EXIT HUP INT TERM
    if [ "$changed" = 1 ]; then
        recover || echo 'Не удалось восстановить dnsmasq. Проверьте конфигурацию DHCP и службу.' >&2
    fi
    [ "$owned" != 1 ] || rm -rf "$tx"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
if [ "$mode" = rollback ]; then
    recover
    exit $?
fi
[ ! -s "$delta" ] || { echo 'Сначала примените или отмените несохранённые изменения DHCP.' >&2; exit 1; }
mkdir "$tx/delta" "$tx/readback"
cp -p "$live" "$tx/before"
cp -p "$tx/before" "$tx/dmdhcp"
[ "$(stage -q get 'dmdhcp.@dnsmasq[0]')" = dnsmasq ] || exit 1
for option in noresolv localuse cachesize server; do
    key="dmdhcp.@dnsmasq[0].$option"
    if stage -q get "$key" >/dev/null; then stage delete "$key"; fi
done
add_regional_servers() {
    [ "${DNS_MANAGER_IGNORE_REGIONAL:-0}" != 1 ] || return 0
    regional_mode=$(uci -q get dns-manager.global.dnscrypt_regional_mode || :)
    case "$regional_mode" in
        yandex) regional_ips='77.88.8.8 77.88.8.1' ;;
        isp) regional_ips=$(uci -q get dns-manager.global.dnscrypt_regional_ips || :)
             [ -n "$regional_ips" ] || return 1 ;;
        *) return 0 ;;
    esac
    for zone in ru su xn--p1ai by kz avito.st wbcontent.net wbstatic.net ozonusercontent.com ae-pic-a1.aliexpress-media.com yastatic.net; do
        for ip in $regional_ips; do
            stage add_list "dmdhcp.@dnsmasq[0].server=/$zone/$ip" || return 1
        done
    done
}
if [ "$mode" = encrypted ]; then
    stage set 'dmdhcp.@dnsmasq[0].noresolv=1'
    stage set 'dmdhcp.@dnsmasq[0].localuse=1'
    stage set 'dmdhcp.@dnsmasq[0].cachesize=0'
    stage add_list "dmdhcp.@dnsmasq[0].server=127.0.0.1#$port"
    add_regional_servers
fi
stage commit dmdhcp
[ "$(readback 'dmdhcp.@dnsmasq[0]')" = dnsmasq ] || exit 1
if [ "$mode" = encrypted ]; then
    [ "$(readback 'dmdhcp.@dnsmasq[0].noresolv')" = 1 ] || exit 1
    [ "$(readback 'dmdhcp.@dnsmasq[0].localuse')" = 1 ] || exit 1
    [ "$(readback 'dmdhcp.@dnsmasq[0].cachesize')" = 0 ] || exit 1
    set -f
    set -- $(readback 'dmdhcp.@dnsmasq[0].server')
    [ "${1:-}" = "127.0.0.1#$port" ] || exit 1
else
    for option in noresolv localuse cachesize server; do
        if readback "dmdhcp.@dnsmasq[0].$option" >/dev/null; then exit 1; fi
    done
fi
changed=1
publish "$tx/dmdhcp" "$tx/before" || { changed=0; echo 'Конфигурация DHCP изменилась или занята.' >&2; exit 1; }
[ ! -s "$delta" ] && service dnsmasq restart || exit 1
changed=0
