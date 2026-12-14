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
dp_query(){ [ "$1" = 53 ] && [ "$2" = example.com ]; }
switch_restore_previous
[ "$(paste -sd' ' "$d/restored")" = 'stop enable start' ]
[ ! -e "$d/must-not-touch" ]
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
