#!/bin/sh
set -eu
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT INT TERM
# The CLI and generated RPC backend run independently. Check both implementations.
for script in dns-manager.sh dns-manager-luci.sh; do (
    sed -n '/^nft_list_metadata() {/,/^}/p' "$script" > "$tmp/list.sh"
    . "$tmp/list.sh"
    nft() {
        echo "$*" >> "$tmp/calls"
        case "$*" in
            '-t --version') [ "$mode" != legacy ] ;;
            '-t -a list ruleset')
                case "$mode" in legacy) return 1 ;; error) return 42 ;; esac
                echo rules ;;
            '-a list ruleset') echo rules ;;
            *) return 1 ;;
        esac
    }
    for mode in modern legacy error; do
        : > "$tmp/calls"
        rc=0
        nft_list_metadata -a list ruleset > "$tmp/out" || rc=$?
        case "$mode:$rc:$(wc -l < "$tmp/calls" | tr -d ' '):$(cat "$tmp/out")" in
            modern:0:1:rules|legacy:0:3:rules|error:42:2:) ;;
            *) echo "FAIL: $script nft $mode (rc=$rc)" >&2; cat "$tmp/calls" >&2; exit 1 ;;
        esac
    done
); done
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
sed -n '/^nft_list_metadata() {/,/^}/p; /^detect_runtime_force_state() {/,/^}/p' dns-manager-luci.sh > "$tmp/runtime.sh"
cat > "$tmp/runtime-run.sh" <<'EOF_RUNTIME'
#!/bin/sh
. "$1/runtime.sh"
scenario="$2"
cfg_get() { [ "$scenario" = manager_external ] && printf 1 || printf 0; }
uci() {
    if [ "$scenario" = manager_external ]; then
        case "$*" in *https-dns-proxy.config.force_dns|*https-dns-proxy.config.notrack_dns) printf 1; return 0;; esac
    fi
    return 1
}
runtime_zapret_running() { return 1; }
nft() {
    case "$1" in
        -t) [ "$scenario" != legacy ] || return 1
            shift
            [ "$1" != --version ] || return 0 ;;
        *) [ "$scenario" = legacy ] || return 1 ;;
    esac
    case "$*" in
        'list table inet fw4') return 0 ;;
        '-a list ruleset')
            printf '%s\n' 'table inet steer {' ' chain prerouting_dns {' '  iifname "br-lan" udp dport 53 redirect to :5300' ' }' '}'
            if [ "$scenario" != steer ]; then
                printf '%s\n' 'table inet custom {' ' chain dns {' '  iifname "br-lan" udp dport 53 redirect to :5353' ' }' '}'
            fi ;;
        *) return 1 ;;
    esac
}
STEER_DNS_ACTIVE=1
detect_runtime_force_state
[ "$FORCE_RUNTIME_EXTERNAL" = "$3" ]
EOF_RUNTIME
sh "$tmp/runtime-run.sh" "$tmp" steer 0 || { echo 'FAIL: Steer rule misidentified as external' >&2; exit 1; }
sh "$tmp/runtime-run.sh" "$tmp" external 1 || { echo 'FAIL: external rule not detected alongside Steer' >&2; exit 1; }
sh "$tmp/runtime-run.sh" "$tmp" manager_external 1 || { echo 'FAIL: external rule not detected alongside Manager' >&2; exit 1; }
sh "$tmp/runtime-run.sh" "$tmp" legacy 1 || { echo 'FAIL: external rule not detected without nft -t' >&2; exit 1; }
printf '%s\n' 'OK: forced DNS readback returns valid state for every owner'
