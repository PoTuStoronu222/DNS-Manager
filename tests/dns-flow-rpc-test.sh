#!/bin/sh
set -eu
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
awk '/^json_quote\(\) \{/,/^}/' dns-manager-luci.sh > "$tmp/helpers"
awk '/^flow_log_json\(\) \{/,/^}/' dns-manager-luci.sh | sed "s@/tmp/dns-manager-dnscrypt-query.log@$tmp/crypt.log@g" >> "$tmp/helpers"
uci() {
    case "$3" in
      dns-manager.global.active_engine) printf '%s' "$engine";;
      dns-manager.global.dc_query_log|dns-manager.global.hdp_query_log) printf '%s' "$enabled";;
      'dhcp.@dnsmasq[0].logqueries') printf '%s' "$native";;
      *) return 1;;
    esac
}
logread() { printf '%s\n' called >> "$tmp/calls"; cat "$tmp/dnsmasq.log"; }
. "$tmp/helpers"
i=1
while [ "$i" -le 12 ]; do
    printf 'dnscrypt-row-%s\n' "$i" >> "$tmp/crypt.log"
    printf 'dnsmasq[1]: %s 192.168.1.125/62276 query[A] dnsmasq-row-%s from 192.168.1.125\n' "$i" "$i" >> "$tmp/dnsmasq.log"
    i=$((i+1))
done
# More than one full result window of local probes after the LAN queries.
for addr in ::1 127.0.0.1 ::ffff:127.0.0.1; do
    i=20
    while [ "$i" -le 24 ]; do
        printf 'dnsmasq[1]: %s %s/37047 query[AAAA] ya.ru from %s\n' "$i" "$addr" "$addr" >> "$tmp/dnsmasq.log"
        i=$((i+1))
    done
done
check() {
    flow_log_json | node -e '
      const assert=require("node:assert/strict");
      const r=JSON.parse(require("fs").readFileSync(0,"utf8"));
      const [engine, status, count]=process.argv.slice(1);
      assert.equal(r.flow_engine,engine);
      assert.equal(r.query_status,status);
      const lines=r.query_log.split("\n").filter(Boolean);
      assert.equal(lines.length,Number(count));
      const values=engine==="dnsmasq"?lines.map(line=>line.match(/query\[A\] (\S+) from 192\.168\.1\.125$/)[1]):lines;
      if(lines.length) assert.deepEqual(values,Array.from({length:8},(_,i)=>engine+"-row-"+(i+5)));
    ' "$1" "$2" "$3"
}
engine=dnscrypt-proxy2 enabled=0 native=0; check dnscrypt disabled 0
enabled=1; check dnscrypt enabled 8
rm "$tmp/crypt.log"; check dnscrypt enabled 0
engine=https-dns-proxy enabled=1 native=0; check dnsmasq disabled 0
[ ! -e "$tmp/calls" ]
native=1; check dnsmasq enabled 8
[ "$(wc -l < "$tmp/calls")" -eq 1 ]
echo 'DNS flow RPC: OK'
