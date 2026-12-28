#!/bin/sh
set -eu
umask 077
helpers=${DNS_MANAGER_DNSCRYPT_HELPERS:-/usr/lib/dns-manager-luci/dnscrypt}
config=${DNS_MANAGER_DNSCRYPT_CONFIG_DIR:-/etc/dns-manager/config}
# Optional UI-catalogue refresh. Never changes DNS services.
cron=${DNS_MANAGER_CATALOG_CRON_FILE:-/etc/crontabs/root}
cron_init=${DNS_MANAGER_CATALOG_CRON_INIT:-/etc/init.d/cron}
cron_table=${DNS_MANAGER_CATALOG_CRONTAB:-crontab}
runtime=${DNS_MANAGER_CATALOG_RUNTIME:-/var/run/dns-manager-luci}
line='17 3 * * * /bin/sh /usr/lib/dns-manager-luci/dnscrypt/dns-manager-dnscrypt-catalog-update.sh --daily >/dev/null 2>&1 # dm-native-catalog-daily'
enabled() { grep -Fqx "$line" "$cron" 2>/dev/null; }
gate="$config/native-catalog-quiesced"
wait_seconds=${DNS_MANAGER_CATALOG_WAIT_SECONDS:-15}
case "$wait_seconds" in 1|2|3|4|5|6|7|8|9|1[0-9]|2[0-9]|30) ;; *) exit 1;; esac
# BusyBox flock on OpenWrt supports -n/-u but not util-linux -w.
# The caller opens the descriptor and keeps its open file description.
# One initial attempt plus at most wait_seconds one-second retries.
lock_wait() {
    local _lock_fd="$1" _lock_left="$wait_seconds"
    while ! flock -n "$_lock_fd"; do
        [ "$_lock_left" -gt 0 ] || return 1
        sleep 1 || return 1
        _lock_left=$((_lock_left - 1))
    done
    return 0
}

pending="$config/native-catalog-transaction.pending"
recovery_ref="$config/native-catalog-recovery.pending"
# The first pending transaction owns its immutable original backup. A
# subsequent recovery uses a single explicitly labelled scratch location.
recovery_commit="$config/.native-catalog-recovery-stage"
recovery_tmp="$runtime/.native-catalog-recovery-tmp"
verify_backup() (
    dir=$1
    [ -d "$dir" ] && [ ! -L "$dir" ] && [ -f "$dir/changed.keys" ] && [ ! -L "$dir/changed.keys" ] || exit 1
    count=0
    while IFS= read -r key; do
        case "$key" in dnscrypt-native-catalog.conf|native-catalog-verified.fingerprint|native-catalog-daily.success|native-catalog-daily.status) ;; *) exit 1;; esac
        count=$((count+1))
        if [ -f "$dir/absent.$key" ] && [ ! -L "$dir/absent.$key" ]; then
            [ ! -e "$dir/old.$key" ] && [ ! -e "$dir/hash.$key" ] || exit 1
        else
            [ -f "$dir/old.$key" ] && [ ! -L "$dir/old.$key" ] &&
            [ -f "$dir/hash.$key" ] && [ ! -L "$dir/hash.$key" ] || exit 1
            actual=$(sha256sum "$dir/old.$key") || exit 1
            expected=$(cat "$dir/hash.$key") || exit 1
            [ "${actual%% *}" = "$expected" ] || exit 1
        fi
    done < "$dir/changed.keys"
    [ "$count" -gt 0 ] && [ "$count" -le 4 ]
)
case "${1:-}" in
    --pause|--quiesce)
        mkdir -p "$config" "$runtime"
        exec 9>"$runtime/native-catalog-schedule.lock"
        lock_wait 9 || exit 1
        # Quiesce supersedes a paused install; a later resume must not
        # reopen the exporter while an uninstall is draining it.
        if [ "$1" = --pause ] && [ "$(cat "$gate" 2>/dev/null || :)" = --quiesce ]; then exit 1; fi
        gate_stage=$(mktemp "$config/.native-catalog-gate.XXXXXX")
        if ! printf '%s\n' "$1" > "$gate_stage" || ! mv -f "$gate_stage" "$gate"; then
            rm -f "$gate_stage"
            exit 1
        fi
        flock -u 9
        if [ "$1" = --quiesce ]; then
            sh "$0" --set-daily 0 || exit 1
        fi
        exec 8>"$runtime/native-catalog-export.lock"
        lock_wait 8 || exit 1
        exit 0;;
    --resume)
        [ -e "$gate" ] || exit 0
        mkdir -p "$runtime"
        exec 8>"$runtime/native-catalog-export.lock"
        lock_wait 8 || exit 1
        exec 9>"$runtime/native-catalog-schedule.lock"
        lock_wait 9 || exit 1
        # Never resume a removal that has not finished.
        case "$(cat "$gate")" in --pause|--removed) ;; *) exit 1;; esac
        if [ "$(cat "$runtime/native-catalog-update.status" 2>/dev/null || :)" = running ]; then
            printf 'fail\n' > "$runtime/native-catalog-update.status"
            rm -f "$runtime/native-catalog-update.pid"
        fi
        rm -f "$gate"
        exit 0;;

    --enabled) enabled; exit $?;;
    --backup-verified)
        [ -f "$pending" ] && [ ! -L "$pending" ] || exit 1
        read -r backup_name ignored < "$pending" || exit 1
        case "$backup_name" in
          .native-catalog-commit.[A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9])
            verify_backup "$config/$backup_name"; exit $?;;
          *) exit 1;;
        esac;;
    --export-active)
        [ -f "$runtime/native-catalog-export.lock" ] || exit 1
        exec 8<"$runtime/native-catalog-export.lock"
        if flock -n 8; then exit 1; else exit 0; fi;;
    --scheduler-running) "$cron_init" running >/dev/null 2>&1; exit $?;;
    --daily-active)
        pid=$(cat "$runtime/native-catalog-daily.pid" 2>/dev/null || :)
        case "$pid" in ''|*[!0-9]*) exit 1;; esac
        [ "$pid" -gt 1 ] && kill -0 "$pid" 2>/dev/null || exit 1
        [ -f "$runtime/native-catalog-export.lock" ] || exit 1
        exec 8<"$runtime/native-catalog-export.lock"
        if flock -n 8; then exit 1; else exit 0; fi;;
    --set-daily)
        case "${2:-}" in 0|1) ;; *) exit 1;; esac
        [ "$2" != 1 ] || command -v dnscrypt-proxy >/dev/null || exit 1
        [ ! -L "$cron" ] || exit 1
        mkdir -p "$config" "$runtime"
        exec 9>"$runtime/native-catalog-schedule.lock"
        lock_wait 9 || exit 1
        [ "$2" != 1 ] || [ ! -e "$gate" ] || exit 1
        owner="$config/native-catalog-cron-created"
        clear_daily_running() {
            if [ "$(cat "$config/native-catalog-daily.status" 2>/dev/null || :)" = running ]; then
                rm -f "$config/native-catalog-daily.status"
            fi
        }
        if [ "$2" = 0 ] && [ ! -e "$cron" ]; then
            # The owned table was removed outside Manager. Forget ownership
            # so a later administrator-created empty table stays theirs.
            [ ! -f "$owner" ] || rm -f "$owner"
            clear_daily_running || exit 1
            exit 0
        fi
        cron_dir=$(dirname "$cron")
        [ "$(basename "$cron")" = root ] || exit 1
        table_apply() {
            if [ "$1" = remove ]; then
                [ ! -e "$cron" ] || "$cron_table" -c "$cron_dir" -u root -r || return 1
                [ ! -e "$cron" ]
            else
                "$cron_table" -c "$cron_dir" -u root "$1" || return 1
                # Some BusyBox file/notify failures return success. Check both
                # the actual table bytes and the applet's readback.
                cmp -s "$1" "$cron" || return 1
                "$cron_table" -c "$cron_dir" -u root -l > "$readback" || return 1
                cmp -s "$1" "$readback"
            fi
        }
        no_tables=1
        for table in "$cron_dir"/*; do
            [ -e "$table" ] || continue
            [ "$(basename "$table")" = cron.update ] || no_tables=0
        done
        # A boot-enabled cron with no tables is normally idle on OpenWrt.
        # Only explicit ON may start that service; never enable a disabled cron.
        idle_start=0
        if [ "$2" = 1 ] && ! "$cron_init" running >/dev/null 2>&1 &&
           "$cron_init" enabled >/dev/null 2>&1 &&
           [ "$no_tables" = 1 ]; then idle_start=1; fi
        if [ -f "$cron" ] &&
           awk -v line="$line" 'index($0,"# dm-native-catalog-daily") && $0!=line {found=1} END{exit !found}' "$cron"; then
            # A different job using this marker is not ours to replace.
            exit 1
        fi
        stage=$(mktemp "$cron_dir/.dm-native.XXXXXX")
        backup=$(mktemp "$cron_dir/.dm-native.XXXXXX")
        readback=$(mktemp "$cron_dir/.dm-native.XXXXXX")
        created_owner=0
        trap 'rc=$?; rm -f "$stage" "$backup" "$readback"; if [ "$rc" -ne 0 ] && [ "$created_owner" = 1 ] && ! enabled; then rm -f "$owner"; fi; exit "$rc"' EXIT
        trap 'exit 1' HUP INT TERM
        existed=0
        if [ -f "$cron" ]; then
            existed=1
            cp -p "$cron" "$backup"
            awk -v line="$line" '$0 != line' "$cron" > "$stage"
        fi
        [ "$2" != 1 ] || printf '%s\n' "$line" >> "$stage"
        chmod 600 "$stage"
        if [ -f "$cron" ] && ! cmp -s "$backup" "$cron"; then exit 1; fi
        # The administrator may have removed our job but retained/recreated
        # the root table. Ownership expires with our actual row; do not
        # later delete that administrator's empty table on OFF.
        if [ "$existed" = 1 ] && [ -f "$owner" ] && ! enabled; then
            rm -f "$owner" || exit 1
        fi
        if [ -f "$cron" ] && cmp -s "$stage" "$cron"; then
            [ "$2" != 0 ] || clear_daily_running || exit 1
            exit 0
        fi
        if [ "$2" = 1 ] && [ "$existed" = 0 ]; then
            # Reserve ownership before exposing a new crontab to cron.
            [ ! -e "$owner" ] || [ -f "$owner" ] || exit 1
            owner_stage=$(mktemp "$config/.native-catalog-owner.XXXXXX")
            if ! printf '%s\n' created > "$owner_stage" || ! mv -f "$owner_stage" "$owner"; then
                rm -f "$owner_stage"
                exit 1
            fi
            created_owner=1
        fi
        rollback_schedule() {
            if [ "$existed" = 1 ]; then table_apply "$backup"; else table_apply remove; fi
            rc=$?
            [ "$rc" = 0 ] || return 1
            [ "$created_owner" != 1 ] || rm -f "$owner"
        }
        apply_target="$stage"
        if [ "$2" = 0 ] && [ -f "$owner" ] && [ ! -s "$stage" ]; then apply_target=remove; fi
        if ! table_apply "$apply_target"; then
            rollback_schedule || :
            exit 1
        fi
        if [ "$idle_start" = 1 ]; then
            if ! "$cron_init" start >/dev/null 2>&1 || ! "$cron_init" running >/dev/null 2>&1; then
                rollback_schedule || :
                exit 1
            fi
        fi
        if [ "$2" = 0 ]; then
            rm -f "$owner"
            clear_daily_running || exit 1
        fi
        exit 0;;
    --daily) [ ! -e "$gate" ] && enabled || exit 0
        [ "$(cat "$config/dnscrypt-engine" 2>/dev/null || :)" = dnscrypt-proxy2 ] || exit 0
        daily=1; tracked=0;;
    --tracked) daily=0; tracked=1;;
    '') daily=0; tracked=0;;
    *) exit 1;;
esac
[ ! -e "$gate" ] || exit 0
mkdir -p "$config" "$runtime"
exec 8>"$runtime/native-catalog-export.lock"
if [ "$daily" = 1 ]; then flock -n 8 || exit 0; else flock -n 8 || exit 1; fi
[ ! -e "$gate" ] || exit 0
recovery_mode=0
# Exclusive export lock is already held. Only paths recorded by our exact
# recovery marker are removed, never wildcard scans of unrelated files.
if [ -e "$recovery_ref" ]; then
    [ -f "$recovery_ref" ] && [ ! -L "$recovery_ref" ] &&
    [ "$(cat "$recovery_ref")" = v1 ] || exit 1
    for owned in "$recovery_commit" "$recovery_tmp"; do
        [ ! -L "$owned" ] || exit 1
        [ ! -e "$owned" ] || { [ -d "$owned" ] && rm -rf "$owned"; } || exit 1
    done
    rm -f "$recovery_ref" || exit 1
fi
if [ -e "$pending" ]; then
    [ ! -e "$recovery_commit" ] && [ ! -L "$recovery_commit" ] &&
    [ ! -e "$recovery_tmp" ] && [ ! -L "$recovery_tmp" ] || exit 1
    printf 'v1\n' > "$recovery_ref" || exit 1
    recovery_mode=1
    tmp="$recovery_tmp"
    mkdir -m 700 "$tmp" || exit 1
else
    tmp=$(mktemp -d "$runtime/.native-catalog.XXXXXX")
fi
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM
# Only final changed output and small state markers reach persistent storage.
atomic_meta() {
    meta_stage=$(mktemp "$config/.native-catalog-meta.XXXXXX") || return 1
    printf '%s\n' "$2" > "$meta_stage" || { rm -f "$meta_stage"; return 1; }
    if cmp -s "$meta_stage" "$config/$1"; then rm -f "$meta_stage"; else
        mv -f "$meta_stage" "$config/$1" || { rm -f "$meta_stage"; return 1; }
    fi
}
daily_status() { atomic_meta native-catalog-daily.status "$1"; }
finish() {
    rc=${1:-$?}
    if [ "$tracked" = 1 ] && [ ! -e "$gate" ]; then
        if [ "$rc" = 0 ]; then printf 'ok\n' > "$runtime/native-catalog-update.status"
        else printf 'fail\n' > "$runtime/native-catalog-update.status"; fi
    fi
    if [ "$daily" = 1 ] && [ "$rc" -ne 0 ]; then
        status_locked=1
        if [ "${publish_locked:-0}" != 1 ]; then
            exec 9>"$runtime/native-catalog-schedule.lock"
            lock_wait 9 || status_locked=0
        fi
        # A timed-out failure status is read back as interrupted. Never
        # write it without owning the schedule lock.
        if [ "$status_locked" = 1 ] && [ ! -e "$gate" ] && enabled; then
            if [ -e "$config/native-catalog-transaction.pending" ]; then daily_status degraded || :; else daily_status fail || :; fi
        fi
    fi
    if [ "$daily" = 1 ] && [ "$(cat "$runtime/native-catalog-daily.pid" 2>/dev/null || :)" = "$$" ]; then
        rm -f "$runtime/native-catalog-daily.pid"
    fi
    rm -rf "$tmp"
    if [ "$recovery_mode" = 1 ]; then
        [ ! -e "$recovery_commit" ] || rm -rf "$recovery_commit"
        [ -e "$recovery_commit" ] || [ -e "$recovery_tmp" ] || rm -f "$recovery_ref"
    fi
    [ -z "${publish_stage:-}" ] || rm -f "$publish_stage"
    exit "$rc"
}
trap finish EXIT
if [ "$tracked" = 1 ]; then
    printf '%s\n' "$$" > "$runtime/native-catalog-update.pid"
    printf 'running\n' > "$runtime/native-catalog-update.status"
fi
if [ "$daily" = 1 ]; then
    # Fresh isolated cache: successful -list-all cannot silently reuse the
    # previous source. The upstream proxy verifies its signature.
    exec 9>"$runtime/native-catalog-schedule.lock"
    lock_wait 9 || exit 1
    [ ! -e "$gate" ] && enabled || exit 0
    atomic_meta native-catalog-daily.attempt "$(date +%s)"
    printf "%s\n" "$$" > "$runtime/native-catalog-daily.pid"
    daily_status running
    flock -u 9
    DNS_MANAGER_SOURCE_CACHE="$tmp/source-cache"
    export DNS_MANAGER_SOURCE_CACHE
fi
source_cache=${DNS_MANAGER_SOURCE_CACHE:-$config/dnscrypt-sources}
fresh_source=0
[ -e "$source_cache/public-resolvers.md" ] || [ -e "$source_cache/public-resolvers.md.minisig" ] || fresh_source=1
sh "$helpers/dns-manager-dnscrypt-source.sh" > "$tmp/source.json"
ucode -e '''import { stdin } from "fs";
let servers = json(stdin.read("all"));
map(servers, s => {
 if (s.proto == "DNSCrypt" && !s.ipv6 && match(s.name, /^[A-Za-z0-9_.-]+$/) && match(s.stamp, /^sdns:\/\/[A-Za-z0-9_-]+$/))
  print(s.name, "|", s.stamp, "|", s.name == "dnscrypt.ca-ipv4" && s.nolog && s.nofilter ? "privacy" : s.nofilter ? "clean" : "unknown", "|", replace(replace(s.description || "", /\n/g, " "), /\|/g, "/"), "\n");
});''' < "$tmp/source.json" > "$tmp/records"
[ -s "$tmp/records" ] || { echo "В подписанном списке нет серверов DNSCrypt" >&2; exit 1; }
cat "$helpers/dns-manager-dnscrypt-catalog.conf" > "$tmp/catalog"
# Location metadata: https://www.dnscry.pt/resolvers.json (snapshot).
cat > "$tmp/locations" <<'EOF_LOCATIONS'
adelaide|Adelaide|AU
allendale|Allendale|US
allentown|Allentown|US
amsterdam|Amsterdam|NL
ashburn|Ashburn|US
atlanta|Atlanta|US
auckland|Auckland|NZ
bengaluru|Bengaluru|IN
berkeleysprings|Berkeley Springs|US
bratislava|Bratislava|SK
bremen|Bremen|DE
brisbane|Brisbane|AU
bucharest|Bucharest|RO
calgary|Calgary|CA
capetown|Cape Town|ZA
chicago|Chicago|US
chisinau|Chișinău|MD
copenhagen|Copenhagen|DK
coventry|Coventry|GB
dallas|Dallas|US
denver|Denver|US
detroit|Detroit|US
dhaka|Dhaka|BD
dublin|Dublin|IE
dusseldorf|Düsseldorf|DE
ebene|Ebène|MU
ebenecity|Ebène|MU
eygelshoven|Eygelshoven|NL
flint|Flint|US
frankfurt|Frankfurt|DE
fremont|Fremont|NG
gdansk|Gdansk|PL
geneva|Geneva|CH
grandrapids|Grand Rapids|US
hafnarfjordur|Hafnarfjordur|IS
halifax|Halifax|CA
hanoi|Hanoi|VN
helsinki|Helsinki|FI
hochiminhcity|Ho-Chi-Minh City|VN
hongkong|Hong Kong|HK
houston|Houston|US
hudiksvall|Hudiksvall|SE
ikeja|Ikeja|NG
indianapolis|Indianapolis|US
islamabad|Islamabad|PK
istanbul|Istanbul|TR
jacksonville|Jacksonville|US
jakarta|Jakarta|ID
johannesburg|Johannesburg|ZA
johor|Johor|MY
kansascity|Kansas City|US
kyiv|Kyiv|UA
lasvegas|Las Vegas|US
libertylake|Liberty Lake|US
lisbon|Lisbon|PT
london|London|GB
losangeles|Los Angeles|US
madrid|Madrid|ES
manchester|Manchester|GB
marseille|Marseille|FR
melbourne|Melbourne|AU
miami|Miami|US
milan|Milan|IT
molln|Mölln|DE
montreal|Montreal|CA
moscow|Moscow|RU
mumbai|Mumbai|IN
munich|Munich|DE
newcastle|Newcastle|GB
newyork|New York|US
nuremberg|Nuremberg|DE
ogden|Ogden|US
oradea|Oradea|RO
ottoville|Ottoville|US
paris|Paris|FR
perth|Perth|AU
phoenix|Phoenix|US
portedwards|Port Edwards|US
portland|Portland|US
prague|Prague|CZ
redditch|Redditch|GB
riga|Riga|LV
saltlakecity|Salt Lake City|US
sandefjord|Sandefjord|NO
sanjose|San Jose|US
santaclara|Santa Clara|US
saopaulo|São Paulo|BR
seattle|Seattle|US
seoul|Seoul|KR
singapore|Singapore|SG
sofia|Sofia|BG
spokane|Spokane|US
stockholm|Stockholm|SE
sydney|Sydney|AU
taipeh|Taipeh|TW
tallinn|Tallinn|EE
tampa|Tampa|US
taos|Taos|US
tbilisi|Tbilisi|GE
thessaloniki|Thessaloniki|GR
timisoara|Timișoara|RO
tirana|Tirana|AL
tokyo|Tokyo|JP
toronto|Toronto|CA
tuusula|Tuusula|FI
valdivia|Valdivia|CL
vancouver|Vancouver|CA
vienna|Vienna|AT
vientiane|Vientiane|LA
vilnius|Vilnius|LT
warsaw|Warsaw|PL
zurich|Zürich|CH
EOF_LOCATIONS
while IFS='|' read -r name stamp category description; do
    [ "$name" != dnscry.pt-moscow-ipv4 ] || continue
    case "$name" in
        adguard-dns-family|cisco-familyshield|cleanbrowsing-adult|cleanbrowsing-family|dnsforfamily|dnsforfamily-no-safe-search|sfw.scaleway-fr) category=family ;;
        adguard-dns|doh.tiar.app) category=adblock ;;
        cisco|cleanbrowsing-security|quad9-dnscrypt-ip4-filter-ecs-pri|quad9-dnscrypt-ip4-filter-pri) category=security ;;
    esac
    display=$(printf '%s\n' "$name" | awk '{
        if ($0 ~ /^cs-/) sub(/^cs-/, "CryptoStorm-")
        else if ($0 ~ /^adguard-/) sub(/^adguard-/, "AdGuard-")
        else if ($0 ~ /^cleanbrowsing-/) sub(/^cleanbrowsing-/, "CleanBrowsing-")
        else if ($0 ~ /^cisco/) sub(/^cisco/, "Cisco OpenDNS")
        sub(/-ipv4$/, ""); gsub(/[-_]/, " ");
        for (i=1; i<=NF; i++) { if ($i == "dns") $i="DNS"; else if ($i ~ /^[a-z]/) $i=toupper(substr($i,1,1)) substr($i,2); }
        print
    }')
    # Only use an explicit country in the signed source description.
    region=$(printf '%s\n' "$description" | awk '
        BEGIN {n=split("Austria:AT,Spain:ES,Belgium:BE,Germany:DE,Switzerland:CH,Czech Republic:CZ,Finland:FI,France:FR,Hungary:HU,England:GB,United Kingdom:GB,Italy:IT,Canada:CA,Moldova:MD,Netherlands:NL,Norway:NO,Poland:PL,Portugal:PT,Romania:RO,Serbia:RS,Singapore:SG,Sweden:SE,Australia:AU,Japan:JP,United States:US,USA:US,Mexico:MX,Canadian:CA,Swedish:SE", a, ",")}
        {for(i=1;i<=n;i++){split(a[i], b, ":"); if(index($0,b[1])) {print b[2]; exit}}}
    ')
    case "$name" in
        dnscry.pt-*-ipv4)
            location_key=${name#dnscry.pt-}; location_key=${location_key%-ipv4}
            location_base=$(printf '%s' "$location_key" | sed 's/[0-9]*$//')
            location_number=${location_key#"$location_base"}
            location=$(awk -F'|' -v key="$location_base" '$1==key {print $2 "|" $3; exit}' "$tmp/locations")
            if [ -n "$location" ]; then
                city=${location%|*}; region=${location##*|}
                display="dnscry.pt $city${location_number:+ $location_number}"
            fi
            ;;
        cs-*)
            # The signed list uses US state abbreviations for these locations.
            case "$name" in cs-dc|cs-fl|cs-ga|cs-il|cs-la|cs-nv|cs-nyc|cs-ore|cs-sea|cs-tx) region=US;; esac
            case "$description" in 'CryptoStorm '*resolver.*)
                display=${description%% resolver.*}; display=${display%%,*} ;;
            esac
            ;;
        quad9-dnscrypt-ip4-filter-ecs-pri) display='Quad9 защита от угроз · ECS';;
        quad9-dnscrypt-ip4-filter-pri) display='Quad9 защита от угроз';;
        quad9-dnscrypt-ip4-nofilter-ecs-pri) display='Quad9 без фильтрации · ECS';;
        quad9-dnscrypt-ip4-nofilter-pri) display='Quad9 без фильтрации';;
        dnsforfamily-no-safe-search) display='DNS for Family без безопасного поиска';;
        ksol.io-ns2-dnscrypt) display='KSOL DNS';;
        dct-de) display='DCT Berlin'; region=DE;;
        dct-de2) display='DCT Karlsruhe'; region=DE;;
        dct-fr) display='DCT Paris'; region=FR;;
        deffer-dns.au) display='deffer-dns.au Sydney'; region=AU;;
        dnscrypt.ca-ipv4) display='dnscrypt.ca'; region=CA;;
        nwps.fi) display='NWPS.fi Helsinki'; region=FI;;
        plan9dns-fl) display='Plan9 DNS Miami'; region=US;;
        plan9dns-nj) display='Plan9 DNS New Jersey'; region=US;;
        plan9dns-mx) display='Plan9 DNS Mexico City'; region=MX;;
        saldns01-conoha-ipv4) display='salDNS Tokyo 01'; region=JP;;
        saldns02-conoha-ipv4) display='salDNS Tokyo 02'; region=JP;;
        saldns03-conoha-ipv4) display='salDNS Tokyo 03'; region=JP;;
        scaleway-ams) display='Scaleway Amsterdam'; region=NL;;
        searx-se-ipv4) display='searx.se'; region=SE;;
        sfw.scaleway-fr) display='Scaleway Family'; region=FR;;
    esac
    if [ -n "$region" ]; then
        display=$(printf '%s\n' "$display" | awk -v region="$region" '{if (NF>1 && toupper($NF)==region) NF--; print}')
        display="$display [$region]"
    fi
    hash=$(printf %s "$name" | sha256sum)
    id=official_${hash%% *}
    printf '%s|%s|dnscrypt|%s|%s|%s|official\n' "$id" "$category" "$display" "$stamp" "$(printf '%s' "${region:-any}" | tr 'A-Z' 'a-z')"
done < "$tmp/records" >> "$tmp/catalog"
awk -F'|' '/^#/ {print; next} !seen[$5]++ && !ids[$1]++ {print}' "$tmp/catalog" > "$tmp/final"
[ -s "$tmp/final" ] || exit 1
chmod 600 "$tmp/final"
exec 9>"$runtime/native-catalog-schedule.lock"
lock_wait 9 || exit 1
publish_locked=1
[ ! -e "$gate" ] || exit 0
if [ "$daily" = 1 ]; then
    enabled || exit 0
    [ "$(cat "$config/dnscrypt-engine" 2>/dev/null || :)" = dnscrypt-proxy2 ] || exit 0
fi
# DNSCrypt can randomly choose alternative stamps while exporting the
# exact same signed source. Preserve existing catalogue IDs only when the
# previously verified raw source, local inputs and actual catalogue match.
digest() {
    hash=$(sha256sum "$1") || return 1
    hash=${hash%% *}
    case "$hash" in *[!0-9a-f]*|'') return 1;; esac
    [ "${#hash}" = 64 ] || return 1
    printf '%s' "$hash"
}
fingerprint=''
if [ -s "$source_cache/public-resolvers.md" ] && [ -s "$source_cache/public-resolvers.md.minisig" ]; then
    raw_hash=$(digest "$source_cache/public-resolvers.md") || exit 1
    bundled_hash=$(digest "$helpers/dns-manager-dnscrypt-catalog.conf") || exit 1
    source_hash=$(digest "$helpers/dns-manager-dnscrypt-source.sh") || exit 1
    exporter_hash=$(digest "$0") || exit 1
    fingerprint="v1 $raw_hash $bundled_hash $source_hash $exporter_hash"
fi
catalog_file="$config/dnscrypt-native-catalog.conf"
if [ "$daily" = 1 ]; then [ "$fresh_source" = 1 ] && [ -n "$fingerprint" ] || exit 1; fi
same_verified=0
if [ -n "$fingerprint" ] && [ -f "$catalog_file" ]; then
    previous_hash=$(digest "$catalog_file") || exit 1
    if [ "$(cat "$config/native-catalog-verified.fingerprint" 2>/dev/null || :)" = "$fingerprint $previous_hash" ]; then
        same_verified=1
    fi
fi
# Catalogue, fingerprint and success state form a recoverable transaction.
# These files are not jointly atomic; the durable pending marker prevents
# claiming a verified state after abrupt termination or failed rollback.
pending="$config/native-catalog-transaction.pending"
prior_pending=0
prior_commit=''
prior_tmp=''
if [ -e "$pending" ]; then
    prior_pending=1
    read -r prior_commit prior_tmp < "$pending" || :
fi
if [ "$recovery_mode" = 1 ]; then
    commit_dir="$recovery_commit"
    mkdir -m 700 "$commit_dir" || exit 1
else
    commit_dir=$(mktemp -d "$config/.native-catalog-commit.XXXXXX")
fi
commit_list=''
attempted=''
prepare_file() {
    key=$1 source=$2
    if [ -f "$config/$key" ] && cmp -s "$source" "$config/$key"; then return 0; fi
    if [ -e "$config/$key" ]; then
        [ -f "$config/$key" ] && [ ! -L "$config/$key" ] || return 1
        cp -p "$config/$key" "$commit_dir/old.$key" || return 1
    else
        : > "$commit_dir/absent.$key" || return 1
    fi
    cp "$source" "$commit_dir/new.$key" || return 1
    chmod 600 "$commit_dir/new.$key" || return 1
    commit_list="$commit_list $key"
}
rollback_commit() {
    failed=0
    for key in $attempted; do
        if [ -f "$commit_dir/old.$key" ]; then
            if ! cmp -s "$commit_dir/old.$key" "$config/$key"; then
                # Preserve the original immutable backup; restore from a
                # same-filesystem staging copy instead of consuming it.
                if ! cp -p "$commit_dir/old.$key" "$commit_dir/restore.$key" ||
                   ! mv -f "$commit_dir/restore.$key" "$config/$key"; then failed=1; fi
            fi
            restored=$(digest "$config/$key" 2>/dev/null || :)
            [ "$restored" = "$(cat "$commit_dir/hash.$key")" ] || failed=1
        else
            rm -f "$config/$key" || failed=1
            [ ! -e "$config/$key" ] || failed=1
        fi
    done
    if [ "$failed" = 0 ] && [ "$prior_pending" = 0 ]; then rm -f "$pending" || failed=1; fi
    [ "$failed" = 0 ]
}
finish_commit() {
    rc=$1
    retain=0
    if [ "$rc" -ne 0 ] && [ -n "$attempted" ] && ! rollback_commit; then
        # The first failed restoration must retain the original backup
        # linked by pending. Later failures discard only recovery scratch.
        if [ "$prior_pending" = 0 ] && [ -e "$pending" ]; then
            retain=1
            verify_backup "$commit_dir" || :
        fi
    fi
    [ "$retain" = 1 ] || rm -rf "$commit_dir"
    finish "$rc"
}
trap 'finish_commit $?' EXIT
if [ "$same_verified" != 1 ] && ! cmp -s "$tmp/final" "$catalog_file"; then
    prepare_file dnscrypt-native-catalog.conf "$tmp/final" || exit 1
    final_hash=$(digest "$tmp/final") || exit 1
else
    final_hash=$(digest "$catalog_file") || exit 1
fi
if [ "$fresh_source" = 1 ] && [ -n "$fingerprint" ]; then
    printf '%s\n' "$fingerprint $final_hash" > "$tmp/fingerprint"
    prepare_file native-catalog-verified.fingerprint "$tmp/fingerprint" || exit 1
fi
if [ "$daily" = 1 ]; then
    date +%s > "$tmp/success"
    printf 'ok\n' > "$tmp/status"
    prepare_file native-catalog-daily.success "$tmp/success" || exit 1
    prepare_file native-catalog-daily.status "$tmp/status" || exit 1
fi
# All backups and contents must exist before recording the pending transaction.
: > "$commit_dir/changed.keys" || exit 1
for key in $commit_list; do
    printf '%s\n' "$key" >> "$commit_dir/changed.keys" || exit 1
    if [ -f "$commit_dir/old.$key" ]; then digest "$commit_dir/old.$key" > "$commit_dir/hash.$key" || exit 1; fi
done
if [ -n "$commit_list" ]; then verify_backup "$commit_dir" || exit 1; fi
if [ -n "$commit_list" ]; then
    if [ "$prior_pending" = 0 ]; then
        atomic_meta native-catalog-transaction.pending "${commit_dir##*/} ${tmp##*/}" || exit 1
    fi
    for key in $commit_list; do
        attempted="$key $attempted"
        mv -f "$commit_dir/new.$key" "$config/$key" || exit 1
    done
fi
# A fresh signed list is necessary to clear an earlier uncertain transaction.
if [ "$fresh_source" = 1 ] && [ -n "$fingerprint" ]; then
    rm -f "$pending" || exit 1
    # Clean only our prior interrupted transaction's known private paths.
    case "$prior_commit" in
      .native-catalog-commit.[A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9])
        [ ! -d "$config/$prior_commit" ] || [ -L "$config/$prior_commit" ] || rm -rf "$config/$prior_commit" || :;;
    esac
    case "$prior_tmp" in
      .native-catalog.[A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9])
        [ ! -d "$runtime/$prior_tmp" ] || [ -L "$runtime/$prior_tmp" ] || rm -rf "$runtime/$prior_tmp" || :;;
    esac
elif [ "$prior_pending" = 0 ]; then
    rm -f "$pending" || exit 1
fi
attempted=''
rm -rf "$commit_dir"
trap finish EXIT
