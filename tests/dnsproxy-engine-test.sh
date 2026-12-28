#!/bin/sh
set -eu
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
mkdir "$d/bin" "$d/config" "$d/runtime" "$d/init" "$d/helpers" "$d/jobs"
awk '/^local_dns_address_awk\(\) \{/ || /^local_dns_ip_key\(\) \{/ {out=1} out{print} /^\}$/ {out=0}
     /^(advanced_upstream_parse|dnsproxy_normalize)\(\) \(/ {parse=1} parse{print} parse&&/^\)$/ {parse=0}' dns-manager-luci.sh > "$d/parse"
. "$d/parse"

normalized=$(printf '%s\n' tls://dns.quad9.net quic://dns.test:853 tls://dns.quad9.net:853 1.1.1.1 '[2001:db8::1]:54' 'h3://dns.google' 'https://dns.test/special' | dnsproxy_normalize)
[ "$(printf '%s\n' "$normalized" | wc -l)" = 6 ]
printf '%s\n' "$normalized" | grep -Fxq 'server|h3://dns.google:443/dns-query'
printf '%s\n' "$normalized" | grep -Fxq 'server|udp://[2001:db8::1]:54'

# Different syntactic spellings of the same upstream are one slot. Keep
# first address bytes and distinguish transport and case-sensitive DoH path.
variants=$(printf '%s\n' 'tls://a.fixture.test' 'tls://A.FIXTURE.TEST:00853' 'tls://[2001:db8::1]' 'tls://[2001:0db8:0:0:0:0:0:1]' | dnsproxy_normalize)
[ "$variants" = "$(printf '%s\n' 'server|tls://a.fixture.test:853' 'server|tls://[2001:db8::1]:853')" ]
six=$(printf '%s\n' tls://a.fixture.test tls://A.FIXTURE.TEST tls://one.fixture.test tls://two.fixture.test tls://three.fixture.test tls://four.fixture.test tls://five.fixture.test | dnsproxy_normalize)
[ "$(printf '%s\n' "$six" | wc -l)" = 6 ]
separate=$(printf '%s\n' 'https://a.fixture.test/Path' 'https://A.FIXTURE.TEST/path' 'tls://a.fixture.test' 'quic://a.fixture.test' | dnsproxy_normalize)
[ "$(printf '%s\n' "$separate" | wc -l)" = 4 ]
# Existing local-route protection uses the same canonical decimal port
# identity; stub the route result without talking to any resolver.
(
 ip(){ printf '%s\n' 'local fixture dev lo'; }
 if printf '%s\n' 'udp://192.0.2.1:00053' | dnsproxy_normalize >/dev/null; then exit 1; fi
)
for bad in 127.0.0.1 127.0.0.2:53 '[::1]:53' 'tcp://localhost' 'tls://user@a.test' 'http://dns.test' 'odoh://dns.test' 'sdns://gQAAAAAAAAAA' 'ftp://example.com' ''; do
    if printf '%s\n' "$bad" | dnsproxy_normalize >/dev/null; then echo "accepted: $bad"; exit 1; fi
done
if printf '%s\n' 1.1.1.1 1.0.0.1 8.8.8.8 8.8.4.4 9.9.9.9 9.9.9.10 9.9.9.11 | dnsproxy_normalize >/dev/null; then exit 1; fi
[ "$(printf '%s\n' 'sdns://AQMAAAAAAAAAETk0LjE0MC4xNC4xNDo1NDQzINErR_JS3PLCu_iZEIbq95zkSV2LFsigxDIuUso_OQhzIjIuZG5zY3J5cHQuZGVmYXVsdC5uczEuYWRndWFyZC5jb20' | dnsproxy_normalize | wc -l)" = 1 ]

# Run the real procd argument builder against a temporary pool.
config_dir="$d/config"; init_dir="$d/init"; runtime="$d/runtime"; job_dir="$d/jobs"; helpers="$d/helpers"
engine_file=$config_dir/dnscrypt-engine
printf 'dnscrypt-proxy2\n' > "$engine_file"
. ./libexec/dns-manager-dnsproxy.sh
printf 'mode|parallel\nprofile|custom\n%s\nbootstrap|9.9.9.9:53\n' "$normalized" > "$dp_pool"
sed "s|/etc/dns-manager/config/dnsproxy.pool|$dp_pool|g;s|/usr/bin/dnsproxy|/bin/true|g" libexec/dns-manager-dnsproxy.init > "$d/service"
. "$d/service"
procd_open_instance(){ :; }
procd_close_instance(){ :; }
procd_set_param(){ printf '%s\n' "$@" >> "$d/args"; }
start_service
grep -Fxq nobody "$d/args"
grep -Fxq '127.0.0.1' "$d/args"
grep -Fxq '15353' "$d/args"
grep -Fxq -- '--upstream-mode=parallel' "$d/args"
[ "$(grep -c '^-u$' "$d/args")" = 6 ]
! grep -Eq '^(-f|--fallback|--insecure|127\.0\.0\.1:53)$' "$d/args"
rm "$dp_pool"

# Prove the proposed pool is verified before any service or settings change,
# including one live member, stale edit, and no response. No network access.
cat > "$d/backend.sh" <<'BACK'
#!/bin/sh
. "$DP_PARSE"
dnsproxy_normalize
BACK
chmod +x "$d/backend.sh"
export DP_PARSE="$d/parse"
executable=/bin/true
BOOTSTRAP_DNS='1.1.1.1,9.9.9.9,8.8.8.8,8.8.4.4'
dig(){ :; }
dp_ready(){ [ "$1" = 15354 ] && [ "$PROBE" = pass ]; }
for PROBE in fail pass stale; do
    (
        expected=dnscrypt-proxy2
        if [ "$PROBE" = stale ]; then expected=https-dns-proxy; fi
        printf '%s\n' "$expected" parallel custom tls://dns.test quic://dns.test > "$dp_request"
        if dp_preflight; then
            [ "$PROBE" = pass ]
            [ "$(grep -c '^bootstrap|' "$dp_tmp")" = 3 ]
            [ "$(grep -c '^server|' "$dp_tmp")" = 2 ]
        else
            [ "$PROBE" != pass ] || { echo "$switch_reason"; exit 1; }
        fi
        dp_clean
        [ ! -e "$dp_request" ] && [ ! -e "$dp_pool" ] && [ ! -e "$dp_init" ]
    )
done
grep -Fq 'dp_preflight || exit 1' libexec/dns-manager-engine-switch.sh
grep -Fq 'dp_start || exit 1' libexec/dns-manager-engine-switch.sh
grep -Fq 'dnsproxy|dnscrypt-proxy2) BACKEND=' dns-manager-luci.sh
[ "$(sed -n "/^    cat .*<<'EOF_DP_LIB'$/,/^EOF_DP_LIB$/p" dns-manager-luci.sh | sed '1d;$d')" = "$(cat libexec/dns-manager-dnsproxy.sh)" ]
[ "$(sed -n "/^    cat .*<<'EOF_DP_INIT'$/,/^EOF_DP_INIT$/p" dns-manager-luci.sh | sed '1d;$d')" = "$(cat libexec/dns-manager-dnsproxy.init)" ]
printf '%s\n' 'OK: dnsproxy mixed pool checks, owner, address limits, staging and conflict detection'

# Exercise the real isolated pool rollback, not only shell pattern matching.
# The shared switch must never reload dnsmasq/firewall or change UCI on a pool edit.
sed -n '/^switch_restore_file() {$/,/^}$/p; /^switch_restore_previous() {$/,/^}$/p' libexec/dns-manager-engine-switch.sh > "$d/rollback"
. "$d/rollback"
snapshot="$d/rollback-state"
mkdir "$snapshot"
dp_reapply=1
switch_new_init=''
printf 'previous\n' > "$snapshot/1"
printf '#!/bin/sh\nprintf "%%s\\n" "$1" >> "%s/restored"\n' "$d" > "$snapshot/2"
chmod 0755 "$snapshot/2"
printf 'current\n' > "$dp_pool"
cp "$snapshot/2" "$dp_init"
printf '%s|1|1\n%s|2|1\n%s|3|1\n' "$dp_pool" "$dp_init" "$d/must-not-touch" > "$snapshot/manifest"
dp_ready(){ [ "$1" = 15353 ] && [ "$(cat "$dp_pool")" = previous ]; }
dp_query(){ printf '%s\n' "$3" >> "$d/transport"; [ "$1" = 53 ] && [ "$2" = example.com ] && [ "$3" != "${fail_transport:-}" ]; }
switch_restore_previous
[ "$(paste -sd' ' "$d/restored")" = 'stop enable start' ]
[ ! -e "$d/must-not-touch" ]
grep -Fxq '+notcp' "$d/transport"
grep -Fxq '+tcp' "$d/transport"
if fail_transport=+tcp switch_restore_previous; then echo 'missing TCP after rollback'; exit 1; fi
echo 'OK: pool change rollback restores the old service and leaves other services alone'

# Package install has its own explicit path; exercise native commands with
# isolated filesystem and simulated package/service state.
grep -Fq 'if [ "$mode" = install ]; then' libexec/dns-manager-engine-switch.sh
grep -Fq "callSwitchEngine('dnsproxy','install'" dns-manager-luci.sh
(
   sed "s|/etc/config/dnsproxy|$d/native.conf|g" libexec/dns-manager-dnsproxy.sh > "$d/native.sh"
   . "$d/native.sh"
   executable="$d/package"
   package_is_installed(){ [ -f "$d/installed.$1" ]; }
   package_owner_record_installed(){ echo "$1" >> "$d/owned"; }
   uci(){ case "$2" in changes) :;; get) echo 0;; *) return 1;; esac; }
   df(){ echo 'root 50000 100 49900 5% /'; }
   apk(){
      printf '%s\n' "$*" >> "$d/install-log"
      [ "$1" = add ] && [ "$2" = dnsproxy ] || return 1
      : > "$d/installed.dnsproxy"
      : > "$d/native.conf"
      printf '#!/bin/sh\nexit 0\n' > "$executable"
      printf '#!/bin/sh\ncase "$1" in enabled) [ ! -e "%s/stopped" ];; disable) touch "%s/stopped";; *) exit 1;; esac\n' "$d" "$d" > "$init_dir/dnsproxy"
      chmod +x "$init_dir/dnsproxy" "$executable"
   }
   PKG_MGR=apk
   : > "$d/native.conf"
   if dp_install_packages; then exit 1; fi
   [ ! -e "$d/install-log" ]
   rm "$d/native.conf"
   dp_install_packages
   dp_install_packages
   [ "$(cat "$d/install-log")" = 'add dnsproxy' ]
   [ "$(cat "$d/owned")" = dnsproxy ]
   [ -s "$config_dir/dnsproxy-package.sha256" ] && [ -f "$d/stopped" ]
   [ "$(cat "$engine_file")" = dnscrypt-proxy2 ]
   rm -f "$d/owned"
   dp_install_packages
   [ ! -e "$d/owned" ]
)
echo 'OK: package-only confirmation, retained config, new ownership, idempotency'

(
    printf 'mode|parallel\nprofile|clean\nserver|tls://dns.one:853\nserver|quic://dns.two:853\nbootstrap|1.1.1.1:53\n' > "$dp_pool"
    routes(){ printf 'hash\nparallel\nroutes\n%s\n%s\n' "$1" "$2" > "$dp_request"; dp_compile_routes; }
    routes '1|1|0|' '2|0|1|Example.org. x.y' > "$d/native.pool"
    grep -Fxq 'scoped|[/example.org/x.y/]quic://dns.two:853' "$d/native.pool"
    grep -Fxq 'device|2|quic://dns.two:853' "$d/native.pool"
    grep -Fxq 'reserved|quic://dns.two:853' "$d/native.pool"
    if routes '1|0|0|example.org' '2|0|1|' >/dev/null; then exit 1; fi
    if routes '1|1|0|example.org' '2|1|0|EXAMPLE.ORG.' >/dev/null; then exit 1; fi
    for bad in '1|1|0|*/' '1|1|0|x|foo' '1|1|0|-root.example' '2|1|0|' '1|0|0|' '1|1|0|foo..org' '1|1|0|example.org:53'; do
        if routes "$bad" '2|1|0|' >/dev/null; then echo "invalid route $bad"; exit 1; fi
    done
    CFG="$d/native.pool"
    procd_open_instance(){ instance=$1; }
    procd_set_param(){ printf '%s\n' "$@" >> "$d/args.$instance"; }
    start_service
    grep -Fxq 'tls://dns.one:853' "$d/args.manager"
    if grep -Fxq 'quic://dns.two:853' "$d/args.manager"; then exit 1; fi
    grep -Fxq '[/example.org/x.y/]quic://dns.two:853' "$d/args.manager"
    grep -Fxq '[/example.org/x.y/]quic://dns.two:853' "$d/args.slot2"
    grep -Fxq 'quic://dns.two:853' "$d/args.slot2"
    grep -Fxq 15402 "$d/args.slot2"
    [ ! -e "$d/args.slot1" ]
)
echo 'OK: domain-only slots, shared routing for assigned devices, collision and input guards'

(
    printf 'MemAvailable: 92160 kB\n' > "$d/test-mem"
    sed "s|/proc/meminfo|$d/test-mem|g;s|/usr/bin/dnsproxy|/bin/true|g" libexec/dns-manager-dnsproxy.init > "$d/boot-check"
    . "$d/boot-check"
    CFG="$d/native.pool"
    logger(){ :; }
    procd_open_instance(){ echo "$1" >> "$d/boot-instances"; }
    procd_set_param(){ :; }
    start_service
    [ "$(paste -sd' ' "$d/boot-instances")" = 'manager slot2' ]
    printf 'device|1|tls://dns.one:853\n' >> "$CFG"
    : > "$d/boot-instances"
    start_service
    [ "$(cat "$d/boot-instances")" = manager ]
    sed "s|/proc/meminfo|$d/test-mem|g" libexec/dns-manager-dnsproxy.sh > "$d/admit"
    . "$d/admit"
    dp_tmp="$CFG"
    if dp_check_slots; then exit 1; fi
    case "$switch_reason" in *памяти*) :;; *) exit 1;; esac
)
echo 'OK: at 90 MiB admit one additional process, reject two without partial startup'

# Test the real profile picker and overall preflight, with only wire I/O
# replaced. Dead, malformed or duplicate rows must never reach the live set.
(
    . ./libexec/dns-manager-dnsproxy.sh
    chmod +x "$dp_init"
    rm -f "$dp_pool" "$dp_init" "$init_dir/dnsproxy"
    printf 'dnscrypt-proxy2\n' > "$engine_file"
    dp_probe_args(){
        if [ "$1" != quick ]; then
            printf '%s\n' "$@" > "$d/verified-pool"
            return 0
        fi
        printf '%s\n' "$@" | grep -Fxq -- '--timeout=2s' || return 1
        printf '%s\n' "$@" | grep -Fxq -- '9.9.9.9:53' || return 1
        printf '%s\n' "$@" | grep -E '^https://' >> "$d/attempted"
        printf '%s\n' "$@" | grep -Eq '^https://up[0-9]+\.test:443/dns-query$'
    }
    for profile in bypass clean security privacy adblock family; do
        cat > "$config_dir/dns-catalog.conf" <<CATALOG
wrong|gaming|0|unrelated|https://up99.test/dns-query|any|
malformed|$profile|0|invalid|https://bad@host/dns-query|any|
CATALOG
        for n in 1 2 3 4 5 6 7; do
            echo "x$n|$profile|0|down|https://down$n.test/dns-query|any|" >> "$config_dir/dns-catalog.conf"
        done
        printf 'dnscrypt-proxy2\nload_balance\n%s\n\n' "$profile" > "$dp_request"
        if dp_preflight; then echo 'all-dead profile accepted'; exit 1; fi
        [ ! -e "$dp_pool" ] && [ ! -e "$dp_init" ]
        dp_clean
        for url in https://up1.test/dns-query https://up1.test:443/dns-query; do
            echo "good|$profile|0|up|$url|any|" >> "$config_dir/dns-catalog.conf"
        done
        printf 'dnscrypt-proxy2\nload_balance\n%s\n\n' "$profile" > "$dp_request"
        : > "$d/attempted"
        dp_preflight
        [ "$(grep -c '^server|' "$dp_tmp")" = 1 ]
        grep -Fxq "profile|$profile" "$dp_tmp"
        grep -Fxq -- '--upstream-mode=load_balance' "$d/verified-pool"
        grep -Fxq 'server|https://up1.test:443/dns-query' "$dp_tmp"
        [ "$(wc -l < "$d/attempted")" = 8 ]
        dp_clean
    done
    for n in 2 3 4 5 6 7 8; do
        echo "x$n|family|0|up|https://up$n.test/dns-query|any|" >> "$config_dir/dns-catalog.conf"
    done
    printf 'dnscrypt-proxy2\nparallel\nfamily\n\n' > "$dp_request"
    dp_preflight
    [ "$(grep -c '^server|' "$dp_tmp")" = 6 ]
    grep -Fxq -- '--upstream-mode=parallel' "$d/verified-pool"
    if grep -Eq 'down|up99|up7' "$d/verified-pool"; then exit 1; fi
    dp_clean
    # A monotonic deadline cuts off failing pools even when addresses remain.
    dp_now(){ if [ -e "$d/elapsed" ]; then echo 112; else touch "$d/elapsed"; echo 1; fi; }
    printf 'dnscrypt-proxy2\nparallel\nfamily\n\n' > "$dp_request"
    : > "$d/attempted"
    if dp_preflight; then exit 1; fi
    [ ! -s "$d/attempted" ]
    dp_clean
)
(
    . ./libexec/dns-manager-dnsproxy.sh
    dp_ready(){ echo "$dp_child" > "$d/temp-pid"; return 1; }
    if dp_probe_args quick /bin/sh -c 'exec sleep 8'; then exit 1; fi
    [ -z "$dp_child" ]
    if kill -0 "$(cat "$d/temp-pid")" 2>/dev/null; then exit 1; fi
)
echo 'OK: all six profiles, one survivor beyond six dead, strategy, cap, timeout and PID cleanup'

(
    . ./libexec/dns-manager-dnsproxy.sh
    dp_pid(){ printf 123; }
    dp_own(){ return 0; }
    dp_query(){ [ "$1:$3" != 15402:+tcp ]; }
    printf 'server|tls://dns.one:853\ndevice|2|quic://dns.two:853\ntest|2|quic://dns.two:853\n' > "$dp_pool"
    dp_ready 15353
    if dp_bound_ready; then exit 1; fi
    [ "$dp_failed_port" = 15402 ] && [ "$dp_failed_stage" = 'нет ответа по TCP' ]
    dp_query(){ return 0; }
    dp_bound_ready
)
echo 'OK: readback distinguishes device listener TCP loss from common DNS'

(
    # Same threshold in preflight and procd, including the 1 KiB boundary.
    [ "$(sed -n '/^dp_budget() {$/,/^}$/p' libexec/dns-manager-dnsproxy.sh)" = "$(sed -n '/^dp_budget() {$/,/^}$/p' libexec/dns-manager-dnsproxy.init)" ]
    . "$d/admit"
    printf 'device|2|tls://dns.local:853\n' > "$d/one"
    printf 'server|tls://dns.local:853\n' > "$dp_pool"
    dp_reclaimable(){ printf 6144; }
    printf 'MemAvailable: 86015 kB\n' > "$d/test-mem"
    if dp_admit "$d/one" replacing; then exit 1; fi
    case "$switch_reason" in *'90 МиБ'*'89 МиБ'*) :;; *) exit 1;; esac
    printf 'MemAvailable: 86016 kB\n' > "$d/test-mem"
    dp_admit "$d/one" replacing
    if dp_admit "$d/one" starting; then exit 1; fi
    printf 'MemAvailable: 92159 kB\n' > "$d/test-mem"
    if dp_admit "$d/one" starting; then exit 1; fi
    printf 'MemAvailable: 92160 kB\n' > "$d/test-mem"
    dp_admit "$d/one" starting
    printf 'device|1|tls://dns.one:853\ndevice|6|tls://dns.six:853\n' > "$d/two"
    printf 'MemAvailable: 116735 kB\n' > "$d/test-mem"
    if dp_admit "$d/two" starting; then exit 1; fi
    printf 'MemAvailable: 116736 kB\n' > "$d/test-mem"
    dp_admit "$d/two" starting
)
echo 'OK: same apply/start reserve, only verified anonymous RSS credited before stop'

sh tests/dnsproxy-device-binding-test.sh
