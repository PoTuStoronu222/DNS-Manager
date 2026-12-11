#!/bin/sh
set -eu
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
awk '/^dns_manager_rpc_contract\(\) \{/,/^install_dnscrypt_assets\(\) \(/ {if (!/^install_dnscrypt_assets/) print}' dns-manager-luci.sh > "$tmp/helpers"
. "$tmp/helpers"

RPC_PLUGIN="$tmp/plugin"
ACL_FILE="$tmp/acl"
cat > "$RPC_PLUGIN" <<'PLUGIN'
#!/bin/sh
[ "$1" = list ] && printf '{"page_meta":{},"status":{}}\n'
PLUGIN
printf '{"dns-manager":{}}\n' > "$ACL_FILE"
cat > "$tmp/rpcd" <<'INIT'
#!/bin/sh
printf '%s\n' "$1" >> "$TEST_TMP/actions"
case "$1" in
    reload) printf '%s\n' "$AFTER_RELOAD" > "$TEST_TMP/state"; printf '%s\n' "$AFTER_RELOAD_ID" > "$TEST_TMP/object"; exit "${RELOAD_RC:-0}" ;;
    restart) printf '%s\n' "$AFTER_RESTART" > "$TEST_TMP/state"; printf '%s\n' "00000003" > "$TEST_TMP/object" ;;
    *) exit 1 ;;
esac
INIT
chmod +x "$RPC_PLUGIN" "$tmp/rpcd"
export TEST_TMP="$tmp" AFTER_RELOAD AFTER_RESTART RELOAD_RC AFTER_RELOAD_ID
ubus() {
    if [ "$*" = "-v -t 2 list dns_manager" ]; then
        [ "$(cat "$tmp/state")" != absent ] || return 1
        printf "'dns_manager' @%s\n" "$(cat "$tmp/object")"
        return
    fi
    [ "$*" = "-S -t 2 call dns_manager page_meta {}" ] || return 1
    case "$(cat "$tmp/state")" in
        ok) printf '{"ok":true}\n';;
        bad) printf '{"ok":false}\n';;
        absent) return 1;;
    esac
}
jsonfilter() { grep -o 'true\|false'; }
logger() { printf '%s\n' "$*" >> "$tmp/log"; }
say() { printf '%s\n' "$*" >> "$tmp/warnings"; }
sleep() { :; }
reset() {
    printf '%s\n' "$1" > "$tmp/state"
    printf '00000001\n' > "$tmp/object"
    AFTER_RELOAD=$2 AFTER_RESTART=$3 RELOAD_RC=${4:-0} AFTER_RELOAD_ID=${5:-00000002}
    : > "$tmp/actions"
    : > "$tmp/log"
    : > "$tmp/warnings"
}
before=$(dns_manager_rpc_contract)
reset ok absent absent
dns_manager_finish_rpc_install "$before" "$tmp/rpcd"
[ ! -s "$tmp/actions" ]

# ACL changes require re-registration even when the method signature matches.
printf '{"new-acl":{}}\n' > "$ACL_FILE"
reset ok ok absent
dns_manager_finish_rpc_install "$before" "$tmp/rpcd"
[ "$(cat "$tmp/actions")" = reload ]
[ ! -s "$tmp/warnings" ]
before=$(dns_manager_rpc_contract)

# Signal delivery is not proof of registration: even a healthy reply might
# come from the old object. Require a new object before accepting recovery.
reset ok ok ok 0 00000001
dns_manager_rpc_recover "$tmp/rpcd"
[ "$(cat "$tmp/actions" | paste -sd ',' -)" = reload,restart ]
[ "$(dns_manager_rpc_object_id)" = 00000003 ]

# A successful reload command can still leave the plugin missing. Force a
# restart only after the actual bus call fails; use the deferred self-update path.
reset absent absent ok
DNS_MANAGER_LUCI_SKIP_RPC_RELOAD=1 dns_manager_finish_rpc_install "$before" "$tmp/rpcd"
wait
[ "$(cat "$tmp/actions" | paste -sd ',' -)" = reload,restart ]
dns_manager_rpc_ready
grep -q 'restarting rpcd' "$tmp/log"

# A JSON error is not readiness, and a failed reload must also recover.
reset bad absent ok 1
dns_manager_finish_rpc_install "$before" "$tmp/rpcd"
[ "$(cat "$tmp/actions" | paste -sd ',' -)" = reload,restart ]
dns_manager_rpc_ready

# Leave an actionable warning if recovery itself fails; do not loop forever.
reset absent absent absent
if dns_manager_finish_rpc_install "$before" "$tmp/rpcd"; then exit 1; fi
[ "$(cat "$tmp/actions" | paste -sd ',' -)" = reload,restart ]
[ -s "$tmp/warnings" ]
grep -q 'unavailable after' "$tmp/log"

echo 'LuCI RPC: unchanged contract, ACL reload, checked fallback and bounded failure OK'
