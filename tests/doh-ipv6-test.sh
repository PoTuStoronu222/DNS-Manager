#!/bin/sh
# Bracketed IPv6 DoH URLs use a direct connection and the same TLS checks.
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT HUP INT TERM
awk '/^    cat > .*EOF_DNSCRYPT_ASSET_1/{show=1; next} /^EOF_DNSCRYPT_ASSET_1$/{exit} show' dns-manager-luci.sh > "$work/stamp"
sh -n "$work/stamp"
cmp "$work/stamp" libexec/dns-manager-doh-stamp.sh
for url in 'https://[2606:4700:4700::1111]/dns-query' \
           'https://[2001:DB8::5]:8443/dns-query' \
           'https://[::1]:65535/dns-query' \
           'https://[::ffff:192.0.2.1]/dns-query' \
           'https://dns.example:8443/dns-query' \
           'https://192.0.2.1/dns-query'; do
    encoded=$(sh "$work/stamp" "$url")
    case "$encoded" in sdns://Ag*) ;; *) exit 1 ;; esac
done
for url in 'https://2001:db8::1/dns-query' 'https://[2001:::1]/dns-query' \
           'https://[1::2::3]/dns-query' 'https://[::ffff:192.0.2.999]/dns-query' \
           'https://[::]/dns-query' 'https://[fe80::1%25eth0]/dns-query' \
           'https://[192.0.2.1]/dns-query' 'https://[::1]:0/dns-query' \
           'https://[::1]:65536/dns-query' 'https://[::1]evil/dns-query'; do
    if sh "$work/stamp" "$url" >/dev/null 2>&1; then
        printf 'Accepted invalid HTTPS URL: %s\n' "$url" >&2
        exit 1
    fi
done
encoded=$(sh "$work/stamp" 'https://[2001:db8::1]:8443/dns-query')
raw=${encoded#sdns://}
case $((${#raw} % 4)) in 2) raw="$raw==";; 3) raw="$raw=";; esac
decode_stamp() {
    if command -v base64 >/dev/null 2>&1; then base64 -d
    else ucode -e 'import { stdin } from "fs"; print(b64dec(stdin.read("all")));'
    fi
}
host_path=$(printf '%s' "$raw" | tr '_-' '/+' | decode_stamp | tr -cd '[:print:]')
[ "$host_path" = '[2001:db8::1]:8443/dns-query' ]
awk '/^(doh_host_is_literal|doh_curl_for_ip|url_host|url_port|test_one_dns)\(\) \{/ {show=1} show{print} /^\}$/ {show=0}' dns-manager.sh > "$work/core"
. "$work/core"
TMP_DIR="$work"
HAS_DIG=yes
BOOTSTRAP_DNS=192.0.2.53
dns_url() { printf '%s\n' "$endpoint"; }
dns_name() { printf 'fixture'; }
dns_cat() { printf 'custom'; }
dig() {
    printf '%s\n' "$*" >> "$work/bootstrap"
    printf '192.0.2.33\n'
}
resolve_host_fallback() { return 1; }
validate_dns_message() { [ -s "$1" ]; }
curl() {
    printf '%s\n' "$@" > "$work/curl-args"
    while [ "$#" -gt 0 ]; do
        case "$1" in
            -o) printf 'fixture-response' > "$2"; shift ;;
            -D) printf 'Content-Type: application/dns-message\r\n' > "$2"; shift ;;
        esac
        shift
    done
    printf '200|0.008|\n'
}
endpoint='https://[2001:db8::42]:8443/dns-query'
test_one_dns fixture6
[ ! -e "$work/bootstrap" ]
! grep -Fxq -- --resolve "$work/curl-args"
grep -Fxq -- --globoff "$work/curl-args"
grep -Fxq "$endpoint" "$work/curl-args"
grep -Fxq 'fixture6|custom|fixture|8|OK' "$work/t.fixture6"
endpoint='https://192.0.2.1:8443/dns-query'
test_one_dns literal4
[ ! -e "$work/bootstrap" ]
! grep -Fxq -- --resolve "$work/curl-args"
grep -Fxq 'literal4|custom|fixture|8|OK' "$work/t.literal4"
endpoint='https://dns.example:8443/dns-query'
test_one_dns fixture4
grep -Fq 'dns.example A' "$work/bootstrap"
grep -Fxq 'dns.example:8443:192.0.2.33' "$work/curl-args"
grep -Fxq 'fixture4|custom|fixture|8|OK' "$work/t.fixture4"
printf 'DoH IPv6 and existing hostname checks passed\n'
