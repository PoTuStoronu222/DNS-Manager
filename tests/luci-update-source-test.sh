#!/bin/sh
set -eu
file=${1:-dns-manager-luci.sh}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
cp "$file" "$tmp/run"
awk '/^select_direct_update_source\(\) \{/,/^}/' "$file" > "$tmp/helper"
cat >> "$tmp/helper" <<'DRIVER'
fetch_installer_source() {
    case "$2" in
        */main/dns-manager-luci.sh) cp "$QA_MAIN" "$1";;
        *) cp "$QA_PINNED" "$1";;
    esac
}
select_direct_update_source
printf '%s\n' "$SOURCE_REF"
DRIVER
cat "$tmp/helper" > "$tmp/driver"
# Use the driver's own bytes in cmp, matching the installer entry point.
cp "$tmp/driver" "$tmp/main"
printf 'old installer\n' > "$tmp/pinned"
pin=0123456789abcdef0123456789abcdef01234567
QA_MAIN="$tmp/main"; export QA_MAIN
QA_PINNED="$tmp/pinned"; export QA_PINNED
SOURCE_REF="$pin"; export SOURCE_REF
COMPANION_URL="https://raw.githubusercontent.com/PoTuStoronu222/DNS-Manager/$pin/dns-manager-luci.sh"; export COMPANION_URL
test "$(DNS_MANAGER_SOURCE_REF= sh "$tmp/driver")" = main
test "$(DNS_MANAGER_SOURCE_REF="$pin" sh "$tmp/driver")" = "$pin"
cp "$tmp/driver" "$tmp/pinned"
test "$(DNS_MANAGER_SOURCE_REF= sh "$tmp/driver")" = "$pin"
printf 'not the same release\n' > "$tmp/pinned"
printf 'also different\n' > "$tmp/main"
test "$(DNS_MANAGER_SOURCE_REF= sh "$tmp/driver")" = "$pin"
test "$(SOURCE_REF=feature/test DNS_MANAGER_SOURCE_REF= sh "$tmp/driver")" = feature/test
printf '%s\n' 'LuCI update stays on explicit or matching pinned sources; only identical main may replace a stale implicit pin'
