#!/bin/sh
set -eu
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
awk '/^json_quote\(\) \{/,/^}/' dns-manager-luci.sh > "$tmp/functions"
awk '/^catalog_json\(\) \{/,/^}/' dns-manager-luci.sh >> "$tmp/functions"
. "$tmp/functions"
TMP_ROOT="$tmp"; STATE_DIR="$tmp/state"; PERSIST_STATE_DIR="$tmp/persist"; CHECK_DIR="$tmp/check"
CATALOG_FILE="$tmp/catalog"; CUSTOM_CATALOG_FILE="$tmp/custom"
mkdir -p "$STATE_DIR" "$PERSIST_STATE_DIR" "$CHECK_DIR"
printf '%s\n' 'first|clean|tag|First "DNS"|https://first.example/dns-query|global|yes' 'second|clean|tag|Second DNS|https://second.example/dns-query|us|yes' 'third|clean|tag|Third DNS|https://third.example/dns-query|us|yes' > "$CATALOG_FILE"
printf '%s\n' 'first|clean|tag|17|OK' 'first|clean|tag|99|FAIL' 'second|clean|tag|25|FAIL' > "$STATE_DIR/dns-test-results.conf"
printf 'timestamp=100\n' > "$STATE_DIR/dns-test-results.meta"
printf '200\n' > "$CHECK_DIR/first"
printf 'invalid\n' > "$CHECK_DIR/second"
jget() { case "$1" in category) printf grouped:all;; offset) printf 0;; limit) printf 48;; only_ok) printf 0;; esac; }
uci() { return 1; }
load_manager() { :; }
test_results_max_age_for_category() { printf 3600; }
catalog_version() { printf test; }
catalog_json > "$tmp/result.json"
node - "$tmp/result.json" <<'NODE'
const x=require(process.argv[2]);
const [a,b,c]=x.servers;
if (!x.ok || x.total!==3 || a.name!=='First "DNS"' || a.ping!=='17' || a.status!=='OK' || a.last_check!=='200' || b.ping!=='25' || b.status!=='FAIL' || b.last_check!=='100' || c.ping!=='' || c.status!=='' || c.last_check!=='') process.exit(1);
NODE
printf '%s\n' 'OK: catalog preserves test results and timestamps'
