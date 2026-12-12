#!/bin/sh
set -eu
sed -n '/^job_start_setting() {/,/^}/p' dns-manager-luci.sh | grep -Fq 'hdp_query_log:0|hdp_query_log:1' || { echo 'HTTPS query log setting is rejected by job validation'; exit 1; }
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export tmp
DNS_MANAGER_QUERY_UCI_CONFIG="$tmp/dns-manager-config"
export DNS_MANAGER_QUERY_UCI_CONFIG
awk '/^hdp_query_setting\(\) \(/,/^\)/' dns-manager-luci.sh | sed 's|/etc/init.d/dnsmasq reload|mock_reload|g' > "$tmp/helper"
uci() {
    local action key file val
    [ "$1" != -q ] || shift
    action=$1; shift
    case "$action" in
        changes) [ ! -f "$tmp/pending" ] || echo pending;;
        get) key=$1; file="$tmp/$(printf '%s' "$key" | tr '[]@.' '____')"; [ -f "$file" ] && cat "$file";;
        set) key=${1%%=*}; val=${1#*=}; printf '%s' "$val" > "$tmp/$(printf '%s' "$key" | tr '[]@.' '____')";;
        delete) file="$tmp/$(printf '%s' "$1" | tr '[]@.' '____')"; [ -f "$file" ] && rm -f "$file";;
        commit) :;;
        *) return 1;;
    esac
}
mock_reload() { if [ -f "$tmp/fail_reload" ]; then rm -f "$tmp/fail_reload"; return 1; fi; }
. "$tmp/helper"
key='dhcp.@dnsmasq[0].logqueries'
hdp_query_setting 1
[ "$(uci get "$key")" = 1 ] && [ "$(uci get dns-manager.global.hdp_query_previous)" = absent ]
hdp_query_setting 0
if uci get "$key" || uci get dns-manager.global.hdp_query_log; then exit 1; fi
uci set "$key=0"
hdp_query_setting 1 && hdp_query_setting 0
[ "$(uci get "$key")" = 0 ]
uci set "$key=1"
hdp_query_setting 1 && hdp_query_setting 0
[ "$(uci get "$key")" = 1 ]
uci delete "$key"
touch "$tmp/fail_reload"
if hdp_query_setting 1; then echo 'reload failure was ignored'; exit 1; fi
if uci get "$key"; then exit 1; fi
hdp_query_setting 0
touch "$tmp/pending"
if hdp_query_setting 1; then echo 'pending UCI changes were committed'; exit 1; fi
echo 'OK: HTTPS DNS query logging preserves existing settings and handles reload failure'

# Test the real combined transaction and the private child entry point with
# test UCI and DNS reloads, including rollback with the router's pre-existing log.
rm "$tmp/pending"
export DNS_MANAGER_QUERY_UCI_CONFIG
awk '/^uci\(\) \{/,/^}/' tests/hdp-query-log-test.sh > "$tmp/mocks"
sed -n '/^mock_reload() /p' tests/hdp-query-log-test.sh | head -n1 >> "$tmp/mocks"
awk '/^query_setting_locked\(\) \{/,/^}/; /^query_restore_value\(\) \{/,/^}/' dns-manager-luci.sh |
    sed 's|/etc/init.d/dnsmasq reload|mock_reload|g' >> "$tmp/helper"
cat > "$tmp/legacy" <<'STUB'
#!/bin/sh
. "$tmp/mocks"
. "$tmp/helper"
load_manager() { MUTATION_LOCK_DIR="$tmp/lock"; }
[ "$1" = query_setting_locked ] || exit 1
shift
query_setting_locked "$@"
STUB
chmod +x "$tmp/legacy"
LEGACY="$tmp/legacy"
mkdir "$tmp/lock"
printf '%s\n' "$$" > "$tmp/lock/pid"
engine_selected() { [ "${engine:-dnscrypt}" = dnscrypt ]; }
dnscrypt_tuning_apply() {
    [ "$1" = dc_query_log ] || return 1
    printf '%s\n' "$2" >> "$tmp/crypt-calls"
    [ ! -f "$tmp/fail_crypt" ] && uci set "dns-manager.global.dc_query_log=$2"
}
awk '/^dnscrypt_shared_query_log\(\) \{/,/^}/; /^dnscrypt_setting_valid\(\) \{/,/^}/' libexec/backend-dnscrypt.sh > "$tmp/shared"
. "$tmp/shared"
dnscrypt_setting_valid dc_journal 0 && dnscrypt_setting_valid dc_journal 1
! dnscrypt_setting_valid dc_journal 2
if "$LEGACY" query_setting_locked 1 1; then echo 'bypassed lock owner'; exit 1; fi
dnscrypt_shared_query_log 1
[ "$(uci get "$key")" = 1 ] && [ "$(uci get dns-manager.global.dc_query_log)" = 1 ]
[ "$(uci get dns-manager.global.hdp_query_previous)" = absent ]
dnscrypt_shared_query_log 1
[ "$(wc -l < "$tmp/crypt-calls")" -eq 1 ]
touch "$tmp/fail_crypt"
if dnscrypt_shared_query_log 0; then echo 'ignored failed DNSCrypt apply'; exit 1; fi
[ "$(uci get "$key")" = 1 ] && [ "$(uci get dns-manager.global.hdp_query_log)" = 1 ]
[ "$(uci get dns-manager.global.hdp_query_previous)" = absent ]
[ "$(uci get dns-manager.global.dc_query_log)" = 1 ]
rm "$tmp/fail_crypt"
dnscrypt_shared_query_log 0
! uci get "$key"; ! uci get dns-manager.global.hdp_query_log
[ "$(uci get dns-manager.global.dc_query_log)" = 0 ]
uci set "$key=1"
dnscrypt_shared_query_log 1
dnscrypt_shared_query_log 0
[ "$(uci get "$key")" = 1 ] && ! uci get dns-manager.global.hdp_query_log
uci delete "$key"
touch "$tmp/fail_reload"
calls="$(wc -l < "$tmp/crypt-calls")"
if dnscrypt_shared_query_log 1; then echo 'ignored failed dnsmasq reload'; exit 1; fi
[ "$(wc -l < "$tmp/crypt-calls")" -eq "$calls" ]
! uci get "$key"; ! uci get dns-manager.global.hdp_query_previous
touch "$tmp/pending"
if dnscrypt_shared_query_log 1; then echo 'accepted uncommitted UCI changes'; exit 1; fi
[ "$(wc -l < "$tmp/crypt-calls")" -eq "$calls" ]
rm "$tmp/pending"
hdp_query_setting 1
calls="$(wc -l < "$tmp/crypt-calls")"
dnscrypt_shared_query_log 0
[ "$(wc -l < "$tmp/crypt-calls")" -eq "$calls" ]
! uci get "$key"; ! uci get dns-manager.global.hdp_query_log
uci set dns-manager.global.dc_query_log=1
dnscrypt_shared_query_log 0
[ "$(wc -l < "$tmp/crypt-calls")" -eq "$((calls+1))" ]
[ "$(uci get dns-manager.global.dc_query_log)" = 0 ]
! uci get "$key"; ! uci get dns-manager.global.hdp_query_log
echo 'OK: one journal setting, device and resolver flags, private lock, setting rollback, external logging, and direct off from either mixed state'
