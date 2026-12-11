#!/bin/sh
set -eu
here="$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
sed -n '/^connectivity_json() {/,/^}/p' "$here/dns-manager-luci.sh" > "$tmp/probe"
. "$tmp/probe"
json_quote(){ printf '"%s"' "$1"; }
ip(){
    case "$1:${ROUTES:-}" in -4:v4|-4:dual|-6:v6|-6:dual) printf 'default via mock\n';; esac
}
ping(){
    [ "$1:$2:$3:$4:$5:$6:$7" = '-n:-c:1:-W:1:-w:2' ] || exit 99
    shift 7
    printf '%s\n' "$1" >> "$tmp/attempts"
    [ "$1" = "${ANSWER:-}" ] || return 1
    printf '64 bytes: seq=0 time%s ms\n' "${TIMING:-=13.7}"
}
run(){
    ROUTES="$1" ANSWER="$2" TIMING="$3"; : > "$tmp/attempts"
    out="$(connectivity_json)"
    [ "$(paste -sd ' ' "$tmp/attempts")" = "$4" ]
    [ "$out" = "$5" ]
}
run v4 77.88.8.8 '=13.7' '77.88.8.8' '{"ok":true,"reachable":true,"latency":"13.7"}'
run v4 1.1.1.1 '<1' '77.88.8.8 1.1.1.1' '{"ok":true,"reachable":true,"latency":"<1"}'
run v6 '2606:4700:4700::1111' '=16' '2a02:6b8::feed:0ff 2606:4700:4700::1111' '{"ok":true,"reachable":true,"latency":"16"}'
run dual '2606:4700:4700::1111' '=16' '77.88.8.8 1.1.1.1 2606:4700:4700::1111' '{"ok":true,"reachable":true,"latency":"16"}'
run dual '' '' '77.88.8.8 1.1.1.1 2606:4700:4700::1111' '{"ok":true,"reachable":false,"latency":""}'
echo 'OK: system pings use numeric IPv4/IPv6, bounded fallback and preserve sub-millisecond responses'
