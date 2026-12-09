#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
sed -n '/^diagnose_domain_json() {/,/^}/p' "$ROOT/dns-manager-luci.sh" > "$tmp/function"
cat > "$tmp/run" <<'EOF'
jget() { printf '%s' "$TEST_DOMAIN"; }
json_quote() { printf '"%s"' "$1"; }
json_error() { printf 'ERROR:%s' "$1"; }
cfg_get() { case "$1" in SLOT_1_DOMAINS) printf 'example.com';; SLOT_1) printf 'test-server';; esac; }
catalog_field() { printf 'Test DNS'; }
nslookup() { printf 'DNS answer'; }
uci() { printf 'https-dns-proxy'; }
ubus() { printf '{"running": true}'; }
steer() { printf 'diagnostic rule'; }
. "$FUNCTION_FILE"
diagnose_domain_json
EOF
out=$(TEST_DOMAIN='www.example.com' FUNCTION_FILE="$tmp/function" sh "$tmp/run")
printf '%s' "$out" | grep -q 'DNS 1: Test DNS (example.com)' || { echo 'Domain rule did not match subdomain' >&2; exit 1; }
printf '%s' "$out" | grep -q 'diagnostic rule' || { echo 'Steer result missing' >&2; exit 1; }
out=$(TEST_DOMAIN='notexample.com' FUNCTION_FILE="$tmp/function" sh "$tmp/run")
printf '%s' "$out" | grep -q 'отдельное правило DNS Manager не задано' || { echo 'Unrelated domain matched' >&2; exit 1; }
out=$(TEST_DOMAIN='example.com;id' FUNCTION_FILE="$tmp/function" sh "$tmp/run")
case "$out" in ERROR:*) ;; *) echo 'Invalid domain accepted' >&2; exit 1;; esac
printf '%s\n' 'OK: domain diagnostics matches rules, shows Steer and rejects invalid input'
