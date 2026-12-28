#!/bin/sh
set -eu
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
awk '/^json_quote\(\) \{/,/^}/' dns-manager-luci.sh > "$tmp/helpers"
awk '/^dns_flow_engine\(\) \{/,/^}/; /^dns_flow_query_enabled\(\) \{/,/^}/' dns-manager-luci.sh >> "$tmp/helpers"
awk '/^dnscrypt_query_normalize\(\) \{/,/^}/; /^flow_dnsmasq_rows\(\) \{/,/^}/; /^flow_log_json\(\) \{/,/^}/' dns-manager-luci.sh |
    sed "s@/tmp/dns-manager-dnscrypt-query.log@$tmp/crypt.log@g; s@/etc/dnscrypt-proxy2/dnscrypt-proxy.toml@$tmp/crypt.toml@g" >> "$tmp/helpers"
uci() {
    printf '%s\n' "$3" >> "$tmp/uci-calls"
    case "$3" in
      dns-manager.global.active_engine) printf '%s' "$engine";;
      dns-manager.global.dc_query_log) printf "%s" "${dc_enabled:-$enabled}";;
      dns-manager.global.hdp_query_log) printf '%s' "$enabled";;
      'dhcp.@dnsmasq[0].logqueries') printf '%s' "$native";;
      *) return 1;;
    esac
}
logread() {
    printf '%s\n' called >> "$tmp/calls"
    # OpenWrt logd applies -l to the ring before logread evaluates -e.
    if [ "${3:-}" = -l ]; then
        tail -n "$4" "$tmp/dnsmasq.log" | grep -E "$2" || :
    else
        grep -E "$2" "$tmp/dnsmasq.log" || :
    fi
}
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
dnsmasq[1]: 12 192.168.1.125/62276 reply dnsmasq-row-12 is <CNAME>
dnsmasq[1]: 12 192.168.1.125/62276 reply edge.example is 192.0.2.7
dnsmasq[1]: 12 192.168.1.125/62276 reply edge.example is 2001:db8::8
dnsmasq[1]: 12 192.168.1.125/62277 reply edge.example is 192.0.2.9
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
# Unrelated daemon entries must not evict client rows still in the ring.
i=0
while [ "$i" -lt 250 ]; do
    printf 'daemon.info firewall: unrelated event %s\n' "$i" >> "$tmp/dnsmasq.log"
    i=$((i+1))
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
        assert.match(lines.at(-4),/forwarded dnsmasq-row-12 to 127\.0\.0\.1#5053$/);
        assert.match(lines.at(-3),/reply dnsmasq-row-12 is 93\.184\.216\.34$/);
        assert.match(lines.at(-2),/reply dnsmasq-row-12 is <CNAME>$/);
        assert.match(lines.at(-1),/reply edge\.example is 192\.0\.2\.7$/);
      }
    ' "$1" "$2" "$3"
}
engine=dnscrypt-proxy2 enabled=0 native=0; check dnscrypt disabled 0
enabled=1; check dnscrypt enabled 8
rm "$tmp/crypt.log"; check dnscrypt enabled 0
engine=https-dns-proxy enabled=1 native=0; check dnsmasq disabled 0
[ ! -e "$tmp/calls" ]
native=1; check dnsmasq enabled 16
[ "$(wc -l < "$tmp/calls")" -eq 1 ]
# A large answer and later loopback traffic must not erase the actual arrival.
cp "$tmp/dnsmasq.log" "$tmp/before-burst"
cat > "$tmp/dnsmasq.log" <<'LOG'
dnsmasq[5]: UDP 71 192.0.2.41/52002 query[A] udp.example from 192.0.2.41
dnsmasq[5]: TCP 71 192.0.2.41/52002 query[A] dns-burst.example from 192.0.2.41
dnsmasq[5]: UDP 71 192.0.2.41/52002 forwarded dns-burst.example to 192.0.2.99
dnsmasq[5]: 72 192.0.2.42/52003 query[A] second.example from 192.0.2.42
LOG
i=0
while [ "$i" -lt 65 ]; do
    printf 'dnsmasq[5]: TCP 71 192.0.2.41/52002 reply dns-burst.example is 198.51.100.%s\n' "$i" >> "$tmp/dnsmasq.log"
    i=$((i+1))
done
i=0
while [ "$i" -lt 300 ]; do
    printf 'dnsmasq[5]: %s 127.0.0.1/52003 query[A] local.example from 127.0.0.1\n' "$((100+i))" >> "$tmp/dnsmasq.log"
    i=$((i+1))
done
flow_dnsmasq_rows > "$tmp/burst-out"
grep -Fq 'query[A] udp.example from 192.0.2.41' "$tmp/burst-out"
grep -Fq 'query[A] dns-burst.example from 192.0.2.41' "$tmp/burst-out"
grep -Fq 'query[A] second.example from 192.0.2.42' "$tmp/burst-out"
grep -Fq 'reply dns-burst.example is 198.51.100.64' "$tmp/burst-out"
! grep -q '192.0.2.99\|local.example' "$tmp/burst-out"
[ "$(wc -l < "$tmp/burst-out")" -eq 48 ]
# Restore state and the expected count of separate poll reads for existing tests.
mv "$tmp/before-burst" "$tmp/dnsmasq.log"
printf '%s\n' called > "$tmp/calls"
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

# Independent opt-ins and no accidental attribution for a foreign listener.
engine=dnscrypt-proxy2 enabled=1 native=1 dc_enabled=0
printf "listen_addresses = ['127.0.0.1:5053']\n" > "$tmp/crypt.toml"
printf '%s\n' 'only-crypt' > "$tmp/crypt.log"
assert_sources(){
    flow_log_json | node -e '
      const a=require("node:assert/strict"), r=JSON.parse(require("fs").readFileSync(0,"utf8"));
      const [lan, crypt, listen]=process.argv.slice(1);
      a.equal(r.flow_engine,"dnscrypt");
      a.equal(r.query_status,lan==="1"||crypt==="1"?"enabled":"disabled");
      a.equal(r.dnsmasq_log_enabled,Number(lan));
      a.equal(r.dnscrypt_log_enabled,Number(crypt));
      a.equal(r.dnsmasq_log.includes("dnsmasq-row-12"),lan==="1");
      a.equal(r.query_log.includes("only-crypt"),crypt==="1");
      a.equal(r.dnscrypt_listen_port,listen);
    ' "$1" "$2" "$3"
}
assert_sources 1 0 5053
mode=default; assert_metrics 1 '' dnscrypt enabled
dc_enabled=1; assert_sources 1 1 5053
native=0; assert_sources 0 1 ''
enabled=0 native=1; assert_sources 0 1 ''
dc_enabled=0; assert_sources 0 0 ''
enabled=1
printf "listen_addresses = ['127.0.0.1:65536']\n" > "$tmp/crypt.toml"
assert_sources 1 0 ''
printf "listen_addresses = ['127.0.0.1:5053', '0.0.0.0:5054']\n" > "$tmp/crypt.toml"
assert_sources 1 0 ''

# With DNSCrypt selected, only the LAN journal setting goes through the
# existing dnsmasq transaction. A log poll must not collect catalog status.
awk '/^dnscrypt_setting_valid\(\) \{/,/^}/; /^dnscrypt_set_setting\(\) \{/,/^}/; /^status_extra\(\) \{/,/^}/' libexec/backend-dnscrypt.sh > "$tmp/crypt-dispatch"
. "$tmp/crypt-dispatch"
LEGACY=legacy
legacy(){
    [ "$1" = call ]
    payload=$(cat)
    printf '%s|%s|%s\n' "${DNSMGR_SETTING_WORKER:-}" "$2" "$payload" >> "$tmp/legacy-calls"
    printf '{"ok":true}'
}
jsonfilter(){
    if [ "$1" = -e ]; then
        node -e 'const key=process.argv[1].slice(2);const x=JSON.parse(require("fs").readFileSync(0,"utf8"))[key];if(x!==undefined)console.log(x)' "$2"
    else
        return 1
    fi
}
error(){ printf '{"ok":false}'; }
load_manager_functions(){ printf '%s\n' unexpected >> "$tmp/legacy-calls"; return 1; }
for enabled in 1 0; do
    result=$(printf '{"name":"hdp_query_log","enabled":%s}' "$enabled" | dnscrypt_set_setting)
    [ "$result" = '{"ok":true}' ]
done
result=$(printf '{"name":"hdp_query_log","enabled":2}' | dnscrypt_set_setting)
[ "$result" = '{"ok":false}' ]
result=$(printf '{"grouped":"flow"}' | status_extra log)
[ "$result" = '{"ok":true}' ]
printf '%s\n' '1|set_setting|{"name":"hdp_query_log","enabled":1}' '1|set_setting|{"name":"hdp_query_log","enabled":0}' '|log|{"grouped":"flow"}' > "$tmp/expected"
cmp "$tmp/expected" "$tmp/legacy-calls"
echo 'DNSCrypt routing for LAN logging and bounded flow RPC: OK'

# DNSCrypt 2.1.15 exposes its real cache flag in native LTSV, not old TSV.
printf '%s\n' 'legacy row' > "$tmp/mixed.log"
printf 'time:1796900000\thost:127.0.0.1\tmessage:cache.test\ttype:A\treturn:PASS\tcached:1\tduration:3\tserver:-\n' >> "$tmp/mixed.log"
printf 'time:1796900000\thost:127.0.0.1\tmessage:remote.test\ttype:A\treturn:PASS\tcached:0\tduration:0\tserver:quad9\n' >> "$tmp/mixed.log"
printf 'time:1796900000\thost:127.0.0.1\tmessage:bad.test\ttype:A\treturn:PASS\tcached:2\tduration:0\tserver:-\n' >> "$tmp/mixed.log"
dnscrypt_query_normalize < "$tmp/mixed.log" > "$tmp/normalized.log"
[ "$(wc -l < "$tmp/normalized.log")" -eq 3 ]
grep -Fqx 'legacy row' "$tmp/normalized.log"
grep -Fq "$(printf '\tcache.test\tA\tPASS\t3ms\t-\tcached:1')" "$tmp/normalized.log"
grep -Fq "$(printf '\tremote.test\tA\tPASS\t0ms\tquad9\tcached:0')" "$tmp/normalized.log"

# Optional stock eviction counter. It must not be derived from insertions,
# read with caching disabled, or returned for the DNSCrypt engine.
awk '/^dnsmasq_cache_evictions_json\(\) \{/,/^}/' dns-manager-luci.sh > "$tmp/cache-metric"
. "$tmp/cache-metric"
dns_flow_engine(){ printf '%s' "$engine"; }
ubus(){
    printf '%s\n' call >> "$tmp/eviction-calls"
    [ "$4:$5:$6" = call:dnsmasq:metrics ] || return 1
    printf '%s' "$payload"
}
jsonfilter(){
    node -e 'const fs=require("fs"),r=JSON.parse(fs.readFileSync(0,"utf8"))[process.argv[1].slice(2)];
      if(r===undefined)process.exit(1);console.log(String(r));' "$2"
}
engine=dnsmasq payload='{"dns_cache_inserted":247,"dns_cache_live_freed":0}'
[ "$(dnsmasq_cache_evictions_json 0)" = '' ] && [ ! -e "$tmp/eviction-calls" ]
engine=dnscrypt
[ "$(dnsmasq_cache_evictions_json 1000)" = '' ] && [ ! -e "$tmp/eviction-calls" ]
engine=dnsmasq
[ "$(dnsmasq_cache_evictions_json 1000)" = ',"dnsmasq_cache_evicted":0' ]
payload='{"dns_cache_inserted":247,"dns_cache_live_freed":13}'
[ "$(dnsmasq_cache_evictions_json 1000)" = ',"dnsmasq_cache_evicted":13' ]
for payload in '{"dns_cache_inserted":247}' '{"dns_cache_live_freed":-3}' '{"dns_cache_live_freed":"00"}' '{"dns_cache_live_freed":"4294967296"}'; do
    [ -z "$(dnsmasq_cache_evictions_json 1000)" ]
done
echo 'Stock dnsmasq eviction counter: OK'

# Network's explicit path check reports actual sockets and active redirect rules,
# never attributing a random rule to a package based on process names.
awk '/^nft_list_metadata\(\) \{/,/^}/; /^dns_port_path_json\(\) \{/,/^}/' dns-manager-luci.sh > "$tmp/port53"
. "$tmp/port53"
netstat(){
    cat <<'SOCKETS'
tcp 0 0 192.168.1.1:53 0.0.0.0:* LISTEN 54/dnsmasq
udp 0 0 127.0.0.1:53 0.0.0.0:* 54/dnsmasq
udp 0 0 0.0.0.0:5354 0.0.0.0:* 1000/other
SOCKETS
}
nft(){
    case "$*" in
        '-t --version') return 0 ;;
        '-t list ruleset') ;;
        *) return 1 ;;
    esac
    cat <<'RULES'
table inet steer {
    chain prerouting_dns {
        iifname "br-lan" tcp dport 53 redirect to :5300
    }
}
table inet dawnline {
    chain dns {
        iifname "dawn0" th dport { 53, 853 } redirect to :5354
        iifname "dawn0" udp dport 853 redirect to :5355
    }
}
table inet other {
    chain custom {
        udp dport 53 dnat ip to 192.168.1.1:53
    }
}
RULES
}
{ printf '{"ok":true'; dns_port_path_json; printf '}\n'; } | node -e '
  const assert=require("node:assert/strict");
  const x=JSON.parse(require("fs").readFileSync(0,"utf8"));
  assert.deepEqual(x.dns53_listeners,[{program:"dnsmasq",protocol:"TCP"},{program:"dnsmasq",protocol:"UDP"}]);
  assert.deepEqual(x.dns53_redirects,[{owner:"Steer",scope:"br-lan",target:":5300"},{owner:"Dawnline",scope:"dawn0",target:":5354"},{owner:"other/custom",scope:"other/custom",target:"192.168.1.1:53"}]);
'
echo 'DNS port 53: confirmed sockets, nftables path and protocol scope OK'

# A single journal stream preserves independent rows and never reads a disabled source.
awk '/^dns_flow_engine\(\) \{/,/^}/' dns-manager-luci.sh > "$tmp/journal-engine"
. "$tmp/journal-engine"
awk '/^local_dns_address_awk\(\) \{/,/^}/; /^merge_query_log_rows\(\) \{/,/^}/; /^log_json\(\) \{/,/^}/' dns-manager-luci.sh |
    sed "s@/tmp/dns-manager-dnscrypt-query.log@$tmp/crypt.log@g; s@/var/log/dns-manager.log@$tmp/manager.log@g" > "$tmp/journal"
. "$tmp/journal"
: > "$tmp/manager.log"
page_header_json() { :; }
logread() {
    case "$2" in
      'dnsmasq.*query\[') printf '%s\n' called >> "$tmp/lan-journal-reads"; cat "$tmp/dnsmasq.log" ;;
    esac
}
cat > "$tmp/dnsmasq.log" <<'LOG'
Fri Dec 11 23:59:59 2026 daemon.info dnsmasq[5]: query[A] example.org from 192.0.2.41
Sat Dec 12 00:00:01 2026 daemon.info dnsmasq[5]: query[A] example.org from 192.0.2.41
Sat Dec 12 00:00:01 2026 daemon.info dnsmasq[5]: query[A] example.org from 192.0.2.42
Sat Dec 12 00:00:03 2026 daemon.info dnsmasq[5]: query[AAAA] other.example from 2001:db8::40
LOG
printf '[2026-12-12 00:00:00]\t127.0.0.1\texample.org\tA\tPASS\t12ms\tcs-poland\tcached:0\n[2026-12-12 00:00:01]\t127.0.0.1\texample.org\tA\tPASS\t0ms\t-\tcached:1\n' > "$tmp/crypt.log"
engine=dnscrypt-proxy2 enabled=1 native=1 dc_enabled=1
log_json 160 example.org 1 all | node -e '
  const a=require("node:assert/strict"), r=JSON.parse(require("fs").readFileSync(0,"utf8"));
  a.equal(r.query_status,"enabled"); a.equal(r.query_view,"all"); a.equal(r.query_engine,"mixed");
  const rows=r.query_log.split("\n");
  a.equal(rows.length,4); a.match(rows[0],/cs-poland$/); a.match(rows[1],/192\.0\.2\.41.*запросов: 2$/);
  a.match(rows[2],/192\.0\.2\.42$/); a.match(rows[3],/кэш DNSCrypt$/);
'
log_json 2 '' 0 all | node -e '
 const a=require("node:assert/strict"), r=JSON.parse(require("fs").readFileSync(0,"utf8"));
 const rows=r.query_log.split("\n"); a.equal(rows.length,2);
 a.match(rows[0],/кэш DNSCrypt$/); a.match(rows[1],/2001:db8::40$/);
'
check_journal(){
    log_json 160 '' 0 "$1" | node -e '
      const a=require("node:assert/strict"), r=JSON.parse(require("fs").readFileSync(0,"utf8"));
      const [view,engine,status,lan,crypt]=process.argv.slice(1);
      a.equal(r.query_view,view); a.equal(r.query_engine,engine); a.equal(r.query_status,status);
      a.equal(r.query_log.includes("192.0.2.42"),lan==="1");
      a.equal(r.query_log.includes("cs-poland"),crypt==="1");
    ' "$@"
}
check_journal default dnscrypt enabled 0 1
check_journal devices dnsmasq enabled 1 0
rm "$tmp/lan-journal-reads"
enabled=0; check_journal all dnscrypt enabled 0 1
[ ! -e "$tmp/lan-journal-reads" ]
enabled=1 dc_enabled=0; check_journal all dnsmasq enabled 1 0
dc_enabled=1 engine=https-dns-proxy; check_journal all dnsmasq enabled 1 0
echo 'Unified journal: ordering, search, grouping and independent opt-ins OK'

# The Events request must not read either DNS query source. The upstream stream
# can fill the combined cap without hiding a client from the Devices view.
engine=dnscrypt-proxy2 enabled=1 native=1 dc_enabled=1
i=0
: > "$tmp/crypt.log"
while [ "$i" -lt 200 ]; do
    printf '[2026-12-12 00:01:%02d]\t127.0.0.1\tresolver-%d.example\tA\tPASS\t9ms\tcs-berlin\tcached:0\n' "$((i%60))" "$i" >> "$tmp/crypt.log"
    i=$((i+1))
done
printf 'Sat Dec 12 00:00:08 2026 daemon.info dnsmasq[5]: query[A] visible-client.example from 192.0.2.41\nSat Dec 12 00:00:10 2026 daemon.info dnsmasq[5]: query[A] local-probe.example from ::1\n' > "$tmp/dnsmasq.log"
log_json 160 '' 1 all | node -e '
 const x=JSON.parse(require("fs").readFileSync(0,"utf8"));
 if(x.query_log.includes("visible-client")||x.query_log.split("\n").length!==160)process.exit(1);'
log_json 160 '' 1 devices | node -e '
 const x=JSON.parse(require("fs").readFileSync(0,"utf8"));
 if(x.query_engine!=="dnsmasq"||x.query_log.split("\n").length!==1||!x.query_log.includes("visible-client"))process.exit(1);'
rm "$tmp/lan-journal-reads"
tail(){
    case "$*" in *"$tmp/crypt.log"*) printf 'read disabled query source\n' >> "$tmp/engine-journal-reads";; esac
    command tail "$@"
}
log_json 160 '' 1 events | node -e '
 const x=JSON.parse(require("fs").readFileSync(0,"utf8"));
 if(x.query_view!=="events"||x.query_log!==""||x.log_engine!=="dnscrypt")process.exit(1);'
[ ! -e "$tmp/lan-journal-reads" ] && [ ! -e "$tmp/engine-journal-reads" ]
echo 'Journal RPC: events-only skips both query sources; device filter precedes the merged cap OK'
