#!/bin/sh
set -eu
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
awk '/^json_quote\(\) \{/,/^}/' dns-manager-luci.sh > "$tmp/core"
awk '/^catalog_json\(\) \{/,/^}/' dns-manager-luci.sh >> "$tmp/core"
. "$tmp/core"
TMP_ROOT="$tmp"; STATE_DIR="$tmp/state"; PERSIST_STATE_DIR="$tmp/persist"; CHECK_DIR="$tmp/check"; RUNTIME_DIR="$tmp/run"
CATALOG_FILE="$tmp/catalog"; CUSTOM_CATALOG_FILE="$tmp/custom"
mkdir -p "$STATE_DIR" "$PERSIST_STATE_DIR" "$CHECK_DIR" "$RUNTIME_DIR"
cat > "$CATALOG_FILE" <<'EOT'
quad9_one|clean||Quad9 one|https://slow.example/dns-query|us|active
quad9_two|clean||Quad9 two|https://fast.example/dns-query|us|active
west|clean||West|https://west.example/dns-query|gb|active
fail|clean||Fail|https://fail.example/dns-query|us|active
unknown|clean||Unknown|https://unknown.example/dns-query|us|active
internal|clean||Internal|https://internal.example/dns-query|us|active
zero|clean||Zero|https://zero.example/dns-query|us|active
mixed|security||Mixed|https://mixed.example/dns-query|us/gb|active
EOT
cat > "$tmp/dnscrypt-native-catalog.conf" <<'EOT'
native_slow|clean||Native S|sdns://s|us|active
native_fast|clean||Native F|sdns://f|us|active
native_failed|clean||Native B|sdns://b|us|active
native_unchecked|clean||Native U|sdns://u|us|active
native_error|clean||Native E|sdns://e|us|active
EOT
cat > "$STATE_DIR/dns-test-results.conf" <<'EOT'
quad9_one|clean||120|OK
quad9_two|clean||12|OK
west|clean||2|OK
fail|clean||1|CURL_TIMEOUT
internal|clean||0|INTERNAL_TEST_QUERY_CREATE_FAIL
zero|clean||0|OK
EOT
printf '%s\n' '{"native_slow":44, "native_fast":7, "native_failed":-1, "native_error":-2, "quad9_two":99, "west":88, "zero":9}' > "$RUNTIME_DIR/dnscrypt-catalog-latencies.json"
printf '%s\n%s\n%s\n' "$(sha256sum "$CATALOG_FILE")" '' "$(sha256sum "$tmp/dnscrypt-native-catalog.conf")" > "$RUNTIME_DIR/dnscrypt-catalog-checksum"
jget(){ case "$1" in category) printf '%s' "$sel";; offset) printf '%s' "$off";; limit) printf '%s' "$cap";; only_ok) printf 0;; esac; }
uci(){ printf '%s\n' "$engine"; }
load_manager(){ :; }
test_results_max_age_for_category(){ printf 3600; }
catalog_version(){ printf fixture; }
# OpenWrt ships the limited BusyBox sort variant without field keys.
sort(){ if [ "$1" = -u ]; then command sort "$@"; return; fi; [ "$#" -eq 1 ] || { echo "unexpected sort flags: $*" >&2; return 1; }; command sort "$1"; }
json_error(){ printf '{"ok":false}'; }
run(){
 engine="$1"; sel="$2"; off="$3"; cap="$4"; expected="$5"; total="$6"; requested_offset="${7:-$off}"
 catalog_json > "$tmp/result.json"
 node - "$tmp/result.json" "$expected" "$total" "$requested_offset" <<'NODE'
const assert=require('node:assert/strict');
const [file,ids,total,offset]=process.argv.slice(2);
const data=require(file);
assert(data.ok);
assert.equal(data.servers.map(row=>row.id).join(','),ids);
assert.equal(data.total,Number(total));
assert.equal(data.offset,Number(offset));
NODE
}
run https-dns-proxy grouped:country-us:clean 0 1 quad9_one,quad9_two 5
run https-dns-proxy grouped:sort-ping:country-us:clean 0 2 zero,quad9_two 6
run https-dns-proxy grouped:sort-ping:country-us:clean 2 2 quad9_one,fail 6
run https-dns-proxy grouped:sort-health:country-us:clean 0 8 quad9_one,quad9_two,zero,fail,unknown,internal 6
run https-dns-proxy grouped:sort-up:country-us:clean 18 2 quad9_one 3 2
run dnscrypt-proxy2 grouped:sort-ping:native:country-us:clean 0 2 native_fast,native_slow 5
run dnscrypt-proxy2 grouped:sort-health:native:country-us:clean 0 5 native_slow,native_fast,native_failed,native_unchecked,native_error 5
run dnscrypt-proxy2 grouped:sort-up:doh:country-us:clean 0 4 zero,quad9_two 2
printf 'stale\n' > "$RUNTIME_DIR/dnscrypt-catalog-checksum"
run dnscrypt-proxy2 grouped:sort-up:native:country-us:clean 0 4 '' 0
echo 'Catalog filters and global pagination: DoH, DNSCrypt and DoH via DNSCrypt; stale cache ignored'
