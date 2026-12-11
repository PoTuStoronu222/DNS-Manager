#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
sed -n '/^lan_devices_json() {/,/^}/p' dns-manager-luci.sh |
  sed -e "s|/tmp/dhcp.leases|$tmp/leases|g" -e "s|/proc/net/arp|$tmp/arp|g" -e "s|/etc/dns-manager/config/device-dns.conf|$tmp/assign|g" > "$tmp/method"
printf '%s\n' '2000 aa:bb:cc:dd:ee:01 192.0.2.41 Phone *' '0 aa:bb:cc:dd:ee:02 192.0.2.42 Laptop *' '999 aa:bb:cc:dd:ee:03 192.0.2.43 Expired *' > "$tmp/leases"
printf '%s\n' 'IP address HW type Flags HW address Mask Device' '192.0.2.41 0x1 0x2 aa:bb:cc:dd:ee:01 * br-lan' '192.0.2.44 0x1 0x2 aa:bb:cc:dd:ee:04 * br-lan' > "$tmp/arp"
. "$tmp/method"
date(){ printf '1000\n'; }
json_quote(){ printf '"%s"' "$1"; }
ip(){ printf '%s\n' '2001:db8::1 lladdr aa:bb:cc:dd:ee:01 REACHABLE' '2001:db8::2 lladdr aa:bb:cc:dd:ee:02 STALE'; }
uci(){
 case "$*" in
   '-q get network.lan.device') printf 'br-lan\n';;
   '-q show dhcp') printf 'dhcp.test=host\n';;
   '-q get dhcp.test.ip') printf '192.0.2.45\n';;
   '-q get dhcp.test.mac') printf 'aa:bb:cc:dd:ee:05\n';;
   '-q get dhcp.test.name') printf 'Offline\n';;
 esac
}
lan_devices_json > "$tmp/result.json"
node - "$tmp/result.json" <<'JS'
const a=require(process.argv[2]).devices;
const get=id=>a.find(x=>x.mac.endsWith(':'+id));
const assert=require('node:assert/strict');
assert.equal(get('01').name,'Phone');
assert.deepEqual(get('01').observed_ips,['192.0.2.41','2001:db8::1']);
assert.deepEqual(get('02').observed_ips,['192.0.2.42','2001:db8::2']);
assert.equal(get('03'),undefined);
assert.deepEqual(get('04').observed_ips,['192.0.2.44']);
assert.equal(get('05').name,'Offline');
assert.deepEqual(get('05').observed_ips,[]);
JS
echo "OK: active IPv4 and IPv6 evidence retained; expired leases and offline aliases do not claim client IPs"
