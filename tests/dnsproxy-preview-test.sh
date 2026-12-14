#!/bin/sh
set -eu
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
awk '/^(local_dns_address_awk|local_dns_ip_key)\(\) \{/ {out=1} out{print} /^\}$/ {out=0}
     /^advanced_upstream_parse\(\) \(/ {parse=1} parse{print} parse&&/^\)$/ {parse=0}' dns-manager-luci.sh > "$tmp/helpers"
. "$tmp/helpers"
ok() { [ "$(advanced_upstream_parse "$1")" = "$2" ] || { printf 'FAIL: did not accept %s\n' "$1" >&2; exit 1; }; }
bad() { if advanced_upstream_parse "$1" > /dev/null; then printf 'FAIL: accepted %s\n' "$1" >&2; exit 1; fi; }
ok '1.1.1.1' 'udp|udp://1.1.1.1:53'
ok '1.1.1.1:5353' 'udp|udp://1.1.1.1:5353'
ok '2606:4700:4700::1111' 'udp|udp://[2606:4700:4700::1111]:53'
ok '[::1]:5353' 'udp|udp://[::1]:5353'
ok 'udp://[2001:db8::1]:1053' 'udp|udp://[2001:db8::1]:1053'
ok 'tcp://dns.example' 'tcp|tcp://dns.example:53'
ok 'tls://dns.example' 'tls|tls://dns.example:853'
ok 'quic://dns.example:8853' 'quic|quic://dns.example:8853'
ok 'https://dns.example' 'https|https://dns.example:443/dns-query'
ok 'https://[::1]:8443/dns-query' 'https|https://[::1]:8443/dns-query'
ok 'h3://dns.example/DoH' 'h3|h3://dns.example:443/DoH'
ok 'sdns://AgAAAAAAAAAAAAALWzo6MV06NjU1MzUKL2Rucy1xdWVyeQ' 'stamp|sdns://AgAAAAAAAAAAAAALWzo6MV06NjU1MzUKL2Rucy1xdWVyeQ'
for input in 'http://dns.example' 'dns.example?private=1' 'tls://user@dns.example' \
    'tls://dns.example/path' 'https://::1/dns-query' 'quic://[::1]other:853' 'tls://[:::1]' \
    'https://[fe80::1%25eth0]/dns-query' 'dns..example' 'dns.example:0' '1.1.1.1:65536' \
    '001.1.1.1' '999.1.1.1' 'udp://0.0.0.0' 'udp://[::]' 'udp://dns.example|1' \
    'sdns://invalid' 'https://dns example/path' 'sdns://AA$AAAAAAAAAAAA'; do bad "$input"; done
# The new RPC must be delegated to the same implementation for both engines.
grep -Fq 'case "${2:-}" in probe_upstream|local_dns_records|' dns-manager-luci.sh
grep -Fq '"probe_upstream":{"upstream":"String"}' dns-manager-luci.sh
grep -Fq 'probe_upstream_owned_udp "$pid" "$p"' dns-manager-luci.sh
printf 'DNS proxy preview address and dispatch tests passed\n'
