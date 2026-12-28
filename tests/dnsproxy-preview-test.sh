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

# Exercise the RPC and device readback against the same dig output. The probe
# starts a shell function here, never a real proxy or external DNS request.
awk '/^probe_upstream_json\(\) \(/ {show=1} show{print} show && /^\)/{exit}' dns-manager-luci.sh > "$tmp/check"
awk '/^(dm_example_answer_ok|dmd_dp_device_dns_query)\(\) \{/ {show=1} show{print} show && /^}/{show=0}' dns-manager-luci.sh >> "$tmp/check"
. "$tmp/check"
RUNTIME_DIR="$tmp/runtime"
jget() { echo 'https://dns.example.invalid'; }
dnsproxy() { :; }
probe_upstream_owned_udp(){ return 0; }
json_error(){ echo rejected; }
dig(){
    echo ';; ->>HEADER<<- opcode: QUERY, status: NOERROR, id: 1'
    case "$sample" in
        truncated) echo ';; flags: qr tc rd ra; QUERY: 1, ANSWER: 1';;
        *) echo ';; flags: qr rd ra; QUERY: 1, ANSWER: 1';;
    esac
    case "$sample" in
        loop) echo 'example.org. 2 IN A 127.0.0.1';;
        zero) echo 'example.org. 2 IN A 0.0.0.0';;
        empty) :;;
        other) echo 'example.net. 60 IN A 192.0.2.10';;
        *) echo 'example.org. 3600 IN A 192.0.2.10';;
    esac
    echo ';; Query time: 1 msec'
}
for sample in valid truncated loop zero empty other; do
    result=$(probe_upstream_json)
    if [ "$sample" = valid ]; then
        [ "$result" = '{"ok":true,"protocol":"https","latency_ms":1}' ]
        dmd_dp_device_dns_query 192.0.2.1 54101 +notcp
    else
        [ "$result" = rejected ] || { echo "FAIL: preview accepted $sample"; exit 1; }
        if dmd_dp_device_dns_query 192.0.2.1 54101 +notcp; then echo "FAIL: binding accepted $sample";exit 1;fi
    fi
done
[ -z "$(find "$RUNTIME_DIR" -mindepth 1 -type d)" ]
echo 'OK: preview and binding require a complete matching non-sinkhole DNS answer'
