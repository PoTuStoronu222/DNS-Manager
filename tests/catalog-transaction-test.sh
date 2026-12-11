#!/bin/sh
set -eu
src="${1:-dns-manager-luci.sh}"
w="$(mktemp -d)"
trap 'rm -rf "$w"' EXIT
awk '
  /^acquire_runtime_lock\(\) \{|^release_runtime_lock\(\) \{|^update_catalog_json\(\) \{|^update_catalog_direct\(\) \{|^version_check_phase\(\) \{|^component_update_check\(\) \{/ { capture=1 }
  capture { print }
  capture && /^}/ { capture=0 }
' "$src" > "$w/functions"
. "$w/functions"
mkdir "$w/tmp" "$w/run" "$w/config" "$w/state" "$w/persist" "$w/check"
RUNTIME_DIR="$w/run"; TMP_ROOT="$w/tmp"; UPDATE_STATE="$w/update"
CONFIG_FILE="$w/config/manager.conf"; CATALOG_FILE="$w/config/catalog"; MANAGER_PATH="$w/manager"
STATE_DIR="$w/state"; PERSIST_STATE_DIR="$w/persist"; CHECK_DIR="$w/check"
DM_SOURCE_BASE=https://example.invalid/ref
export CONFIG_FILE
cat > "$w/manager" <<'STUB'
#!/bin/sh
[ "$1" = __catalog-migrate ] || exit 89
printf 'migrated\n' >> "$CONFIG_FILE"
[ "${fail:-}" != migration ]
STUB
chmod +x "$w/manager"
catalog_version() { sed -n 's/^# DNSCATVER=//p' "$CATALOG_FILE"; }
catalog_revision() { sed -n 's/^# DNSCATREV=//p' "$CATALOG_FILE"; }
manager_version() { printf '4.51.12'; }
version_gt(){ printf 0; }
package_version(){ :; }
uci(){ printf 'https-dns-proxy'; }
fetch_raw_url(){
  case "$2" in
    */dns-manager.sh) printf '#!/bin/sh\nVERSION="4.51.12"\n' > "$1"; return ;;
  esac
  case "${fail:-}" in
    fetch) printf partial > "$1"; return 1 ;;
    background) : > "$w/started"; while [ ! -e "$w/unblock" ]; do sleep .02; done ;;
  esac
  cp "$w/remote" "$1"
}
json_quote() { printf '"%s"' "$1"; }
json_error() { printf '{"ok":false,"error":"%s"}' "$1"; }
mktemp(){
  case "$*" in *manager.conf.catalog-backup.*) [ "${fail:-}" != backupdir ] || return 1;; esac
  command mktemp "$@"
}
cp(){
  case "$*" in *manager.conf.catalog-backup.*) [ "${fail:-}" != backupcopy ] || { printf partial > "$3"; return 1; };; esac
  command cp "$@"
}
mv(){
  if [ "${fail:-}" = publish ] && [ "$3" = "$CATALOG_FILE" ]; then return 1; fi
  command mv "$@"
}
dataset(){
 printf '# DNSCATVER=demo\n# DNSCATREV=%s\n# ENTRIES=%s\nshecan|clean|DOH|DNS|https://%s.example/dns-query|all|QA\n' "$1" "$3" "$2"
}
reset(){
  dataset 2 original 1 > "$CATALOG_FILE"
  dataset 3 candidate 1 > "$w/remote"
  for catalog in "$CATALOG_FILE" "$w/remote"; do
    sed -i 's/^# ENTRIES=1$/# ENTRIES=7/' "$catalog"
  done
  printf '%s\n' 'astracat|clean|DOH|DNS|https://old-astracat.example/dns-query|all|QA' >> "$CATALOG_FILE"
  printf '%s\n' 'astracat|clean|DOH|DNS|https://new-astracat.example/dns-query|all|QA' >> "$w/remote"
  printf '%s\n' 'bebas_unfiltered|clean|DOH|DNS|https://old-bebas.example/dns-query|all|QA' 'libredns_ads|adblock|DOH|DNS|https://old-libre.example/ads|all|QA' >> "$CATALOG_FILE"
  printf '%s\n' 'bebas_unfiltered|clean|DOH|DNS|https://new-bebas.example/dns-query|all|QA' 'libredns_ads|adblock|DOH|DNS|https://new-libre.example/noads|all|QA' >> "$w/remote"
  printf '%s\n' 'opendns_standard|security|DOH|DNS|https://old-open.example/dns-query|all|QA' 'opendns_family|family|DOH|DNS|https://old-family.example/dns-query|all|QA' >> "$CATALOG_FILE"
  printf '%s\n' 'opendns_standard|security|DOH|DNS|https://new-open.example/dns-query|all|QA' 'opendns_family|family|DOH|DNS|https://new-family.example/dns-query|all|QA' >> "$w/remote"
  sed -i 's/^# ENTRIES=7$/# ENTRIES=9/' "$CATALOG_FILE"
  printf '%s\n' 'mullvad_all|family|DOH|DNS|https://old-mullvad.example/dns-query|all|QA' >> "$CATALOG_FILE"
  printf '%s\n' 'dns_pub|clean|DOH|DNSPod|https://dns.pub/dns-query|all|QA' 'comss_ru|bypass|DOH|Comss|https://dns.comss.ru/dns-query|all|QA' >> "$CATALOG_FILE"
  printf '%s\n' 'dns_pub|clean|DOH|DNSPod|https://doh.pub/dns-query|all|QA' >> "$w/remote"
  cat "$CATALOG_FILE" > "$w/original"
  printf 'original config\n' > "$CONFIG_FILE"
  for f in "$STATE_DIR/dns-test-results.conf" "$PERSIST_STATE_DIR/dns-test-results.conf"; do
    printf 'shecan|old\nastracat|old\nbebas_unfiltered|old\nlibredns_ads|old\nopendns_standard|old\nopendns_family|old\nmullvad_all|old\ndns_pub|old\ncomss_ru|old\nother|keep\n' > "$f"
  done
  printf keep > "$CHECK_DIR/shecan"
  printf keep > "$CHECK_DIR/astracat"
  printf keep > "$CHECK_DIR/bebas_unfiltered"
  printf keep > "$CHECK_DIR/libredns_ads"
  printf keep > "$CHECK_DIR/opendns_standard"
  printf keep > "$CHECK_DIR/opendns_family"
  printf keep > "$CHECK_DIR/mullvad_all"
  printf keep > "$CHECK_DIR/dns_pub"
  printf keep > "$CHECK_DIR/comss_ru"
  fail=''; export fail
}
code(){
  actual=0
  update_catalog_direct || actual=$?
  [ "$actual" -eq "$1" ] || { printf 'expected %s, got %s (%s)\n' "$1" "$actual" "$fail" >&2; exit 1; }
}
clean(){
  [ -z "$(find "$w/tmp" "$w/config" "$w/state" "$w/persist" -name '*update.??????' -o -name '*catalog-backup.??????' -o -name '*.catalog.??????')" ]
  [ ! -d "$RUNTIME_DIR/catalog-update.lock" ]
}
unchanged(){
  cmp -s "$w/original" "$CATALOG_FILE"
  [ "$(cat "$CONFIG_FILE")" = 'original config' ]
  grep -qx 'shecan|old' "$STATE_DIR/dns-test-results.conf"
  [ -f "$CHECK_DIR/shecan" ]
  [ -f "$CHECK_DIR/astracat" ]
  [ -f "$CHECK_DIR/bebas_unfiltered" ]
  [ -f "$CHECK_DIR/libredns_ads" ]
[ -f "$CHECK_DIR/opendns_standard" ]
[ -f "$CHECK_DIR/opendns_family" ]
[ -f "$CHECK_DIR/mullvad_all" ]
[ -f "$CHECK_DIR/dns_pub" ]
[ -f "$CHECK_DIR/comss_ru" ]
}
for failure in fetch malformed old backupdir backupcopy migration publish; do
  reset
  fail="$failure"
  expected=5
  case "$failure" in
    fetch) expected=3;;
    malformed) dataset 3 candidate 2 > "$w/remote"; expected=4;;
    old) dataset 1 candidate 1 > "$w/remote"; expected=2;;
  esac
  code "$expected"; unchanged; clean
done
reset
sed 's/^# DNSCATREV=2$/# DNSCATREV=3/' "$CATALOG_FILE" > "$w/remote"
component_update_check
grep -qx 'catalog_available=1' "$UPDATE_STATE"
fail=backupdir
out="$(update_catalog_json)"
case "$out" in *'"ok":true,"updated":true,"version":"demo","revision":"3"'*) :;; *) echo "$out"; exit 1;; esac
cmp -s "$w/remote" "$CATALOG_FILE"
[ "$(cat "$CONFIG_FILE")" = 'original config' ]
grep -qx 'shecan|old' "$STATE_DIR/dns-test-results.conf"
[ -f "$CHECK_DIR/shecan" ]
[ "$(stat -c '%a' "$CATALOG_FILE")" = 600 ]
code 2; clean
reset
code 0
cmp -s "$w/remote" "$CATALOG_FILE"
grep -qx migrated "$CONFIG_FILE"
[ ! -f "$CHECK_DIR/shecan" ]
[ ! -f "$CHECK_DIR/astracat" ]
[ ! -f "$CHECK_DIR/bebas_unfiltered" ]
[ ! -f "$CHECK_DIR/libredns_ads" ]
[ ! -f "$CHECK_DIR/opendns_standard" ]
[ ! -f "$CHECK_DIR/opendns_family" ]
[ ! -f "$CHECK_DIR/mullvad_all" ]
[ ! -f "$CHECK_DIR/dns_pub" ]
[ ! -f "$CHECK_DIR/comss_ru" ]
for f in "$STATE_DIR/dns-test-results.conf" "$PERSIST_STATE_DIR/dns-test-results.conf"; do
  [ "$(cat "$f")" = 'other|keep' ]
done
clean
reset
fail=background
update_catalog_direct &
child=$!
i=0
while [ ! -e "$w/started" ]; do
  i=$((i+1)); [ "$i" -lt 100 ] || { kill "$child" 2>/dev/null || true; exit 99; }
  sleep .02
done
code 6
out="$(update_catalog_json)"
case "$out" in *'"ok":false,'*'Обновление каталога DNS уже выполняется'*) :;; *) echo "$out"; exit 1;; esac
unchanged
: > "$w/unblock"
wait "$child"
cmp -s "$w/remote" "$CATALOG_FILE"
clean
printf '%s\n' 'OK: catalog RPC revision-only, stale, staged rollback, temp cleanup, and concurrent lock'
