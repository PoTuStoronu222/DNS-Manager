#!/bin/sh
set -eu
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
awk '/^catalog_validate_file\(\) \{/,/^}/' dns-manager.sh > "$tmp/validate.sh"
awk '/^catalog_migrate_selected_ids\(\) \{/,/^}/' dns-manager.sh > "$tmp/migrate.sh"
awk '/^write_catalogs\(\) \{/,/^}/' dns-manager.sh > "$tmp/update.sh"
. "$tmp/validate.sh"
. "$tmp/migrate.sh"
. "$tmp/update.sh"
DNSCAT_VERSION=$(sed -n "s/^# DNSCATVER=//p" catalogs/dns-8.8-FULL-CONFIG-CLEAN.conf)
DNSCAT_REVISION=$(sed -n "s/^# DNSCATREV=//p" catalogs/dns-8.8-FULL-CONFIG-CLEAN.conf)
# Exercise the CLI layout without LuCI-only PERSIST_STATE_DIR.
BASE_DIR="$tmp/dns-manager"; CFG_DIR="$BASE_DIR/config"
DNS_CATALOG="$CFG_DIR/catalog"; CONFIG_FILE="$CFG_DIR/manager.conf"
TEST_RESULTS="$tmp/results"; DNS_CHECK_STAMP_DIR="$tmp/checks"
mkdir -p "$CFG_DIR" "$BASE_DIR/state" "$DNS_CHECK_STAMP_DIR"
catalog_download() { cp catalogs/dns-8.8-FULL-CONFIG-CLEAN.conf "$1"; }
log_msg() { :; }; err_msg() { :; }
cp catalogs/dns-8.7-RU-NOSOCIAL.conf "$DNS_CATALOG"
printf "%s\n" "SLOT_1='astracat'" "SLOT_2='bebas_unfiltered'" "SLOT_3='libredns_ads'" "SLOT_4='opendns_standard'" "SLOT_5='opendns_family'" "SLOT_6='dns_pub'" "WATCHDOG_ENABLED='1'" > "$CONFIG_FILE"
# Model installed rev.3 with the former URLs and existing per-server results.
sed -e 's@^# DNSCATREV=.*@# DNSCATREV=3@' -e 's@^# ENTRIES=.*@# ENTRIES=120@' -e '/^pereval_free[|]/d' -e '/^dagami_luma[|]/d' \
    -e 's@https://unfiltered.dns.bebasid.com/dns-query@https://dns.bebasid.com/unfiltered@' \
    -e 's@https://doh.libredns.gr/noads@https://doh.libredns.gr/ads@' \
    -e 's@https://dns.opendns.com/dns-query@https://doh.opendns.com/dns-query@' \
    -e 's@https://familyshield.opendns.com/dns-query@https://doh.familyshield.opendns.com/dns-query@' \
    -e 's@https://doh.pub/dns-query@https://dns.pub/dns-query@' \
    catalogs/dns-8.8-FULL-CONFIG-CLEAN.conf > "$DNS_CATALOG"
retired="quic_best mafioznik mafioznik_xyz magicdns oszx meatdns mullvad_family mullvad_all comss_ru dns_surfshark blokada"
for id in $retired; do
    printf "%s|clean|doh|Old DNS|https://%s.example/dns-query|any|old\n" "$id" "$id" >> "$DNS_CATALOG"
done
for f in "$TEST_RESULTS" "$BASE_DIR/state/dns-test-results.conf"; do
    printf '%s\n' 'bebas_unfiltered|stale' 'libredns_ads|stale' 'opendns_standard|stale' 'opendns_family|stale' 'dns_pub|stale' 'cloudflare_clean|keep' > "$f"
    for id in $retired; do printf "%s|stale\n" "$id" >> "$f"; done
done
for id in bebas_unfiltered libredns_ads opendns_standard opendns_family dns_pub cloudflare_clean $retired; do
    printf '%s\n' '1796968800' > "$DNS_CHECK_STAMP_DIR/$id"
done
cp "$CONFIG_FILE" "$tmp/before"
write_catalogs
catalog_validate_file "$DNS_CATALOG"
awk -F'|' '$1 == "pereval_free" { n++; if ($2 != "bypass" || $5 != "https://free.pereval.top/dns-query") bad=1 }
  $5 ~ /pereval[.]portbuddy[.]tech/ { bad=1 }
  END { exit (bad || n != 1) }' "$DNS_CATALOG"
awk -F'|' '
  $1=="dagami_luma" && $2=="bypass" && $5=="https://luma.dagami.ru/dns-query" {luma++}
  $1=="opendns_standard" && $2=="security" && $5=="https://dns.opendns.com/dns-query" {standard++}
  $1=="opendns_family" && $2=="family" && $5=="https://familyshield.opendns.com/dns-query" {family++}
  $1=="18bit_cn" && $2=="adblock" {ads++}
  $1 ~ /^cira_/ && $6=="ca" && $4 ~ /\[CA\]$/ {canada++}
  $1 ~ /^(quic_best|mafioznik|mafioznik_xyz|magicdns|oszx|meatdns|mullvad_family|mullvad_all|comss_ru|dns_surfshark|blokada)$/ {old++}
  $1=="dns_pub" && $5=="https://doh.pub/dns-query" {tencent++}
  $1=="comss_bypass" && $5=="https://dns.comss.one/dns-query" {comss++}
  $1=="yo1nk" && $5=="https://dns.yo1nk.app/dns-query" {yo1nk++}
  $1=="blahdns_de" && $2=="adblock" && $5=="https://doh-de.blahdns.com/dns-query" {blah++}
  $1=="ledns" && $2=="privacy" && $5=="https://ledns.eu/dns-query" {le++}
  END {exit !(luma==1 && standard==1 && family==1 && ads==1 && canada==3 && old==0 && tencent==1 && comss==1 && yo1nk==1 && blah==1 && le==1)}
' "$DNS_CATALOG"
cmp "$CONFIG_FILE" "$tmp/before"
grep -q '^bebas_unfiltered|clean|[^|]*|[^|]*|https://unfiltered.dns.bebasid.com/dns-query|' "$DNS_CATALOG"
grep -q '^libredns_ads|adblock|[^|]*|[^|]*|https://doh.libredns.gr/noads|' "$DNS_CATALOG"
for f in "$TEST_RESULTS" "$BASE_DIR/state/dns-test-results.conf"; do
    [ "$(cat "$f")" = 'cloudflare_clean|keep' ]
done
[ ! -e "$DNS_CHECK_STAMP_DIR/bebas_unfiltered" ]
[ ! -e "$DNS_CHECK_STAMP_DIR/libredns_ads" ]
[ ! -e "$DNS_CHECK_STAMP_DIR/opendns_standard" ]
[ ! -e "$DNS_CHECK_STAMP_DIR/opendns_family" ]
[ ! -e "$DNS_CHECK_STAMP_DIR/dns_pub" ]
[ -e "$DNS_CHECK_STAMP_DIR/cloudflare_clean" ]
for id in $retired; do [ ! -e "$DNS_CHECK_STAMP_DIR/$id" ]; done
# Old IDs survive; only the named, audited URL migrations may change.
awk -F'|' 'NR==FNR {if ($1 !~ /^#/ && NF>=5 && $1!="cznic_odvr" &&  $1!="cznic_odvr_doh" && $1 !~ /^(quic_best|mafioznik|mafioznik_xyz|magicdns|oszx|meatdns|mullvad_family|mullvad_all|comss_ru|dns_surfshark|blokada)$/) {url[$1]=$5; count++}; next}
  $1 in url {if ($1!="shecan" && $1!="bebas_unfiltered" && $1!="libredns_ads" && $1!="opendns_standard" && $1!="opendns_family" && $1!="dns_pub" && $5!=url[$1]) bad=1; seen++}
  END {exit (bad || seen!=count)}' catalogs/dns-8.7-RU-NOSOCIAL.conf "$DNS_CATALOG"
# The formerly shared Zapret endpoint moves selected slots to the new ID.
awk -F'|' 'BEGIN{OFS="|"} $1=="shecan" {$5="https://dns.zapret.moe/dns-query"} {print}' catalogs/dns-8.7-RU-NOSOCIAL.conf > "$tmp/legacy"
printf "%s\n" "SLOT_1='shecan'" "WATCHDOG_ENABLED='1'" > "$CONFIG_FILE"
catalog_migrate_selected_ids "$tmp/legacy" "$DNS_CATALOG"
grep -qx "SLOT_1='zapret_moe'" "$CONFIG_FILE"
grep -qx "WATCHDOG_ENABLED='1'" "$CONFIG_FILE"
awk -F'|' '$5 ~ /^https:\/\/odvr[.]nic[.]cz\// {n++; if ($5 != "https://odvr.nic.cz/dns-query" || $4 != "CZ.NIC ODVR [CZ]") bad=1} END {exit (bad || n != 1)}' "$DNS_CATALOG"
cp "$tmp/before" "$CONFIG_FILE"
# An unavailable source must retain the usable old catalogue and settings.
cp catalogs/dns-8.7-RU-NOSOCIAL.conf "$DNS_CATALOG"
catalog_download() { return 1; }
write_catalogs
cmp catalogs/dns-8.7-RU-NOSOCIAL.conf "$DNS_CATALOG"
cmp "$CONFIG_FILE" "$tmp/before"
printf 'OK: current catalog upgrade and fallback preserve settings\n'
