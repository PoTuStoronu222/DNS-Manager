#!/bin/sh
set -eu
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
awk '/^json_quote\(\) \{/,/^}/' dns-manager-luci.sh > "$tmp/helpers"
awk '/^dns_flow_engine\(\) \{/,/^}/; /^dns_flow_query_enabled\(\) \{/,/^}/' dns-manager-luci.sh >> "$tmp/helpers"
awk '/^flow_log_json\(\) \{/,/^}/' dns-manager-luci.sh | sed "s@/tmp/dns-manager-dnscrypt-query.log@$tmp/crypt.log@g" >> "$tmp/helpers"
uci() {
    printf '%s\n' "$3" >> "$tmp/uci-calls"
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
cat >> "$tmp/dnsmasq.log" <<'LOG'
dnsmasq[1]: 12 192.168.1.125/62276 forwarded dnsmasq-row-12 to 127.0.0.1#5053
dnsmasq[1]: 12 192.168.1.125/62276 reply dnsmasq-row-12 is 93.184.216.34
dnsmasq[1]: 12 192.168.1.125/62276 cached other-domain is 192.0.2.3
dnsmasq[2]: 12 192.168.1.125/62276 forwarded dnsmasq-row-12 to 127.0.0.1#5054
dnsmasq[1]: forwarded dnsmasq-row-12 to 127.0.0.1#5056
LOG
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
      const values=engine==="dnsmasq"?lines.filter(line=>line.includes("query[")).map(line=>line.match(/query\[A\] (\S+) from 192\.168\.1\.125$/)[1]):lines;
      if(lines.length) assert.deepEqual(values,Array.from({length:engine==="dnsmasq"?12:8},(_,i)=>engine+"-row-"+(i+(engine==="dnsmasq"?1:5))));
      if(engine==="dnsmasq"&&lines.length) {
        assert.match(lines.at(-2),/forwarded dnsmasq-row-12 to 127\.0\.0\.1#5053$/);
        assert.match(lines.at(-1),/reply dnsmasq-row-12 is 93\.184\.216\.34$/);
      }
    ' "$1" "$2" "$3"
}
engine=dnscrypt-proxy2 enabled=0 native=0; check dnscrypt disabled 0
enabled=1; check dnscrypt enabled 8
rm "$tmp/crypt.log"; check dnscrypt enabled 0
engine=https-dns-proxy enabled=1 native=0; check dnsmasq disabled 0
[ ! -e "$tmp/calls" ]
native=1; check dnsmasq enabled 14
[ "$(wc -l < "$tmp/calls")" -eq 1 ]
echo 'DNS flow RPC: OK'

awk '/^dns_flow_metrics_json\(\) \{/,/^}/' dns-manager-luci.sh > "$tmp/metrics"
awk '/^runtime_json\(\) \{/,/^}/' dns-manager-luci.sh >> "$tmp/metrics"
. "$tmp/metrics"
runtime_uptime_seconds(){ printf 123; }
cpu_load_percent(){ printf 4; }
jsonfilter(){
    node -e 'const fs=require("fs"),r=JSON.parse(fs.readFileSync(0,"utf8"))[process.argv[1].slice(2)];
      if(r===undefined)process.exit(1);console.log(String(r));' "$2"
}
ubus(){
    printf '%s\n' "$4:$5:${6:-}" >> "$tmp/ubus-calls"
    case "$4:$5:${6:-}" in
      call:dnsmasq:metrics)
        [ "$mode" = default ] || return 1
        printf '%s' "$payload" ;;
      list:dnsmasq.\*:) printf '%s' "$named" ;;
      call:dnsmasq.lan:metrics) printf '%s' "$payload" ;;
      *) return 1 ;;
    esac
}
assert_metrics(){
    runtime_json "$1" | node -e '
      const assert=require("node:assert/strict");
      const data=JSON.parse(require("fs").readFileSync(0,"utf8"));
      const [source,engine,status]=process.argv.slice(1);
      assert.equal(data.ok,true);
      assert.equal(data.flow_engine,engine||undefined);
      assert.equal(data.query_status,status||undefined);
      assert.equal(data.query_log,undefined);
      assert.equal(data.cpu_load,4);
      if(source)assert.deepEqual(data.dns_activity,{source,forwarded:25,local:0});
      else assert.equal(data.dns_activity,undefined);
    ' "$2" "${3:-}" "${4:-}"
}
mode=default payload='{"dns_queries_forwarded":25,"dns_local_answered":0}' named=''
enabled=0 native=0
assert_metrics 1 dnsmasq dnsmasq disabled
rm "$tmp/uci-calls" "$tmp/ubus-calls"
assert_metrics 0 ''
[ ! -e "$tmp/uci-calls" ] && [ ! -e "$tmp/ubus-calls" ]
mode=named named=dnsmasq.lan
assert_metrics 1 dnsmasq.lan dnsmasq disabled
named="$(printf 'dnsmasq.lan\ndnsmasq.guest')"
assert_metrics 1 '' dnsmasq disabled
mode=default payload='{"dns_queries_forwarded":25}'
assert_metrics 1 '' dnsmasq disabled
payload='{"dns_queries_forwarded":"07","dns_local_answered":0}'
assert_metrics 1 '' dnsmasq disabled

# Switching the real settings must be visible even when the counters are absent.
# Read neither the counters nor individual queries once the journal returns.
rm "$tmp/ubus-calls"
enabled=1 native=1
assert_metrics 1 '' dnsmasq enabled
[ ! -e "$tmp/ubus-calls" ]
enabled=1 native=0 mode=named named=''
assert_metrics 1 '' dnsmasq disabled
engine=dnscrypt-proxy2 enabled=0
assert_metrics 1 '' dnscrypt disabled
rm "$tmp/ubus-calls"
enabled=1
assert_metrics 1 '' dnscrypt enabled
[ ! -e "$tmp/ubus-calls" ]
[ "$(wc -l < "$tmp/calls")" -eq 1 ]
echo 'DNS aggregate read-only runtime and journal detection: OK'
