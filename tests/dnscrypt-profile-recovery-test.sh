#!/bin/sh
# No network, root, UCI, or real init services. Simulate failures after the
# pool has changed and exercise the real DHCP helper and metadata publisher.
set -eu
root=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
lab=$(mktemp -d)
trap 'rm -rf "$lab"' EXIT
export lab
export TMP_DIR="$lab" DNS_MANAGER_DHCP_FILE="$lab/dhcp" DNS_MANAGER_DHCP_DELTA="$lab/delta"
export DNS_MANAGER_DNSCRYPT_CONFIG="$lab/toml" DNS_MANAGER_DNSCRYPT_INIT="$lab/init"
export DNS_MANAGER_DNSCRYPT_DNSMASQ_APPLY="$root/libexec/dns-manager-dnscrypt-dnsmasq.sh"
export DNS_MANAGER_DNSCRYPT_POOL_APPLY="$lab/pool"
export DNS_MANAGER_PROTOCOL=mixed DNS_MANAGER_LB_STRATEGY=wp2 DNS_MANAGER_AUTO_CATALOG=0
PATH="$lab:$PATH"; export PATH
cat > "$lab/uci" <<'UCI'
#!/bin/sh
set -eu
if [ "$1" != -c ]; then
    case "$*" in
        '-q changes dhcp') cat "$lab/delta";;
        '-q get dns-manager.global.dnscrypt_regional_mode') echo doh;;
        '-q get dhcp.@dnsmasq[0].server') sed -n 's/^server=//p' "$lab/dhcp";;
        *) echo "$*" >>"$lab/unexpected"; exit 1;;
    esac
    exit 0
fi
f="$2/dmdhcp"
[ "$3" = -P ] && [ "$4" = "$2/delta" ] || exit 1
shift 4
if [ "$1" = -q ]; then shift; fi
case "$1" in
    get)
        case "$2" in
            'dmdhcp.@dnsmasq[0]') echo dnsmasq ;;
            *) key=${2##*.}; grep "^$key=" "$f" | cut -d= -f2- ;;
        esac;;
    delete)
        key=${2##*.}
        sed "/^$key=/d" "$f" > "$f.tmp"; mv "$f.tmp" "$f";;
    set|add_list) printf '%s\n' "${2#*].}" >> "$f";;
    commit)
        [ "$2" = dmdhcp ] || exit 1
        if [ -e "$lab/edit" ]; then echo 'external' >> "$lab/dhcp"; fi
        if [ -e "$lab/late" ]; then echo 'pending' > "$lab/delta"; fi
        [ ! -e "$lab/no-space" ];;
    *) exit 1;;
esac
UCI
cat > "$lab/pool" <<'POOL'
#!/bin/sh
cat >/dev/null
echo 'new' >"$lab/toml"
echo 'pool' >>"$lab/messages"
POOL
cat > "$lab/init" <<'INIT'
#!/bin/sh
echo "proxy $*" >>"$lab/messages"
case "$1" in
  enabled) [ -f "$lab/enabled" ];;
  running) [ -f "$lab/running" ];;
  enable) [ ! -f "$lab/enable-fail" ] && touch "$lab/enabled";;
  disable) rm -f "$lab/enabled";;
  restart) touch "$lab/running";;
  stop) rm -f "$lab/running";;
  *) exit 1;;
esac
INIT
cat > "$lab/service" <<'SERVICE'
#!/bin/sh
[ "$*" = 'dnsmasq restart' ] || exit 1
echo 'restart' >>"$lab/messages"
if [ -e "$lab/restart-fail" ]; then rm -f "$lab/restart-fail"; exit 1; fi
SERVICE
# Git Bash does not ship flock; the fixture tests compare-and-swap separately.
if ! command -v flock >/dev/null; then printf '#!/bin/sh\nexit 0\n' >"$lab/flock"; chmod +x "$lab/flock"; fi
chmod +x "$lab/uci" "$lab/pool" "$lab/init" "$lab/service"
. "$root/libexec/dns-manager-dnscrypt-profile-apply.sh"
sed -n '/^dnscrypt_publish_profile() {/,/^}/p' "$root/libexec/backend-dnscrypt.sh" >"$lab/publisher"
. "$lab/publisher"
dnscrypt_select_profile() { echo 'one|https://one.example/dns-query'; }
local_dns_query_ok() {
    [ "$1" = 53 ] && { [ "$2" = example.com ] || [ ! -e "$lab/dns-fail" ]; }
}
STATE_FILE="$lab/profile"
state_tmp="$lab/state.tmp"
printf '%s\n' 'noresolv=1' 'server=127.0.0.1#5454' 'server=/example.org/192.0.2.1' 'cachesize=1200' 'other=preserved' > "$lab/baseline"
touch "$lab/running" "$lab/enabled"
apply_profile() { dnscrypt_apply_profile_pool clean 5053 1.1.1.1 publish; }
for fail in pending late edit no-space restart-fail dns-fail enable-fail state-fail; do
    cp "$lab/baseline" "$lab/dhcp"
    echo previous > "$lab/toml"; echo original > "$STATE_FILE"; : > "$lab/delta"; : > "$lab/messages"
    touch "$lab/$fail"
    case "$fail" in
        pending) echo 'pending' > "$lab/delta";;
        state-fail) state_tmp="$lab/no-dir/state"; rm -f "$lab/enabled";;
    esac
    if apply_profile; then echo "unexpected success: $fail" >&2; exit 1; fi
    [ "$(cat "$lab/toml")" = previous ] && [ "$(cat "$STATE_FILE")" = original ] || exit 1
    [ -f "$lab/running" ] || exit 1
    if [ "$fail" = edit ]; then
        [ "$(tail -n1 "$lab/dhcp")" = external ] || exit 1
    else
        cmp "$lab/baseline" "$lab/dhcp"
    fi
    case "$fail" in
        pending|late) [ "$(cat "$lab/delta")" = pending ] || exit 1;;
        restart-fail) [ "$(grep -c '^restart$' "$lab/messages")" -eq 2 ] || exit 1;;
        state-fail) [ ! -e "$lab/enabled" ] || exit 1;;
    esac
    [ "$fail" != pending ] || ! grep -q '^pool$' "$lab/messages" || exit 1
    rm -f "$lab/$fail"
    echo "PASS: DNSCrypt rollback $fail"
done
state_tmp="$lab/state.tmp"
apply_profile
[ "$(cat "$lab/toml")" = new ] && [ -f "$lab/enabled" ] && [ ! -e "$lab/unexpected" ] || exit 1
grep -Fxq 'server=127.0.0.1#5053' "$lab/dhcp"
grep -Fxq 'other=preserved' "$lab/dhcp"
grep -Fxq 'profile=clean' "$STATE_FILE"
grep -Fxq 'server=one|https://one.example/dns-query' "$STATE_FILE"
[ -z "$(find "$lab" -name 'dnscrypt-route.*' -o -name '.dnscrypt-previous.*')" ] || exit 1
echo 'PASS: DNSCrypt publishes only the confirmed profile'
