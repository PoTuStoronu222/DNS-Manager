#!/bin/sh
set -eu
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT INT TERM
src=dns-manager-luci.sh
for fn in read_installed_luci_version version_gt validate_candidate; do
    awk -v fn="$fn" '$0 == (fn "() {") { capture=1 } capture { print } capture && $0 == "}" { exit }' "$src"
done > "$tmp/helpers"
awk '/^update_json\(\) \($/ { capture=1 } capture { print } capture && /^\)$/ { exit }' "$src" >> "$tmp/helpers"
. "$tmp/helpers"
grep -Fq 'uclient-fetch -q -T "$limit" -O "$target" "$url"' "$src"
grep -Fq '_lr="$(update_json 2>/dev/null || true)"' "$src"

export TOP="$tmp" VIEW_FILE="$tmp/view" MODE=fail
VERSION_FILE="$tmp/version"
printf '%s\n' 'version=8.8.8' > "$VERSION_FILE"
[ "$(read_installed_luci_version)" = "8.8.8" ]
printf '%s\n' '// DNS Manager LuCI version: 9.9.9' > "$VIEW_FILE"
[ "$(read_installed_luci_version)" = "9.9.9" ]
TMP_ROOT="$tmp" RUNTIME_DIR="$tmp" UPDATE_STATE="$tmp/update-state"
_dm_ref=test/audit
acquire_runtime_lock() { :; }
release_runtime_lock() { :; }
json_quote() { printf '"%s"' "$1"; }
json_error() { printf 'error:%s' "$*"; }
fetch_url() {
    if [ "$MODE" = invalid ]; then printf '%s\n' 'broken' > "$1"; return; fi
    cat > "$1" <<'EOF'
#!/bin/sh
# DNS Manager LuCI companion
# /usr/libexec/rpcd/dns_manager admin/services/dns-manager "update_check"
# Version: 10.0.0
[ "$1" = update ] && [ "$DNS_MANAGER_SOURCE_REF" = test/audit ] || exit 91
printf '%s\n' "$MODE" >> "$TOP/calls"
case "$MODE" in
    fail) exit 1;;
    mismatch) exit 0;;
    pass) printf '%s\n' '// DNS Manager LuCI version: 10.0.0' > "$VIEW_FILE";;
esac
EOF
}
printf '%s\n' unrelated=preserved > "$UPDATE_STATE"
MODE=invalid
case "$(update_json)" in error:*) ;; *) exit 1;; esac
[ ! -e "$tmp/calls" ]
for MODE in fail mismatch; do
    case "$(update_json)" in error:*) ;; *) exit 1;; esac
    [ "$(read_installed_luci_version)" = "9.9.9" ]
    [ "$(cat "$UPDATE_STATE")" = unrelated=preserved ]
done
MODE=pass
case "$(update_json)" in *'"updated":true'*) ;; *) exit 1;; esac
[ "$(read_installed_luci_version)" = "10.0.0" ]
grep -Fxq 'unrelated=preserved' "$UPDATE_STATE"
grep -Fxq 'installed=10.0.0' "$UPDATE_STATE"
case "$(update_json)" in *'"updated":false'*) ;; *) exit 1;; esac
[ "$(cat "$tmp/calls")" = "$(printf 'fail\nmismatch\npass')" ]
printf '%s\n' 'OK: LuCI update validates and stages the candidate; verifies version after installation'
