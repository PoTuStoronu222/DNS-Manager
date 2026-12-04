#!/bin/sh
set -eu
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT INT TERM
sed -n '/^force_readback_json() {/,/^}/p' dns-manager-luci.sh > "$tmp/readback.sh"
cat > "$tmp/run.sh" <<'EOF'
#!/bin/sh
set -eu
. "$1/readback.sh"
test_active="$2" test_external="$3" test_steer="$4" test_force="$5"
detect_runtime_force_state() {
    FORCE_RUNTIME_ACTIVE="$test_active" FORCE_RUNTIME_EXTERNAL="$test_external" FORCE_RUNTIME_SOURCE=external FORCE_RUNTIME_TARGETS=''
}
detect_steer_dns_runtime() { STEER_DNS_ACTIVE="$test_steer"; }
cfg_get() { printf '%s' "$test_force"; }
runtime_zapret_running() { return 1; }
uci() { return 1; }
json_quote() { node -e 'process.stdout.write(JSON.stringify(process.argv[1]))' "$1"; }
force_readback_json
EOF
for scenario in '1 0 0 1 manager 1 1' '0 0 1 1 steer 1 1' '0 0 1 0 steer 2 0' '0 1 0 0 external 2 0' '0 0 0 0 none 0 0'; do
    set -- $scenario
    result="$(sh "$tmp/run.sh" "$tmp" "$1" "$2" "$3" "$4")"
    node -e 'const s=JSON.parse(process.argv[1]); if(s.force_owner!==process.argv[2] || s.force_state!==Number(process.argv[3]) || s.force_consistent!==Number(process.argv[4]) || (s.force_owner==="manager" && s.force_source!=="DNS Manager")) process.exit(1)' "$result" "$5" "$6" "$7"
done
printf '%s\n' 'OK: forced DNS readback returns valid state for every owner'
