#!/bin/sh
set -eu
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
awk '/^package_is_installed\(\) \{/,/^}/; /^package_owner_record_installed\(\) \{/,/^}/; /^install_dependency_candidate\(\) \{/,/^}/; /^package_owner_remove_owned\(\) \{/,/^}/; /^install_missing_dependencies\(\)\{/,/^}/' dns-manager.sh > "$tmp/code"
. "$tmp/code"
C_YELLOW='' C_PINK='' C_NC='' HAS_DNSMASQ=yes
err_msg() { :; }
warn_msg() { echo "$*" >&2; exit 97; }
is_present() { [ -e "$case_dir/$1.installed" ]; }
ensure_dependencies() {
    [ "$mode" != partial ] || {
        is_present curl || printf ' curl'
        is_present ca-bundle || printf ' ca-bundle'
    }
    printf '\n'
}
run_discovery() {
    HAS_DIG=no
    if is_present bind-dig || is_present knot-dig; then HAS_DIG=yes; fi
}
mock_install() {
    case "$1" in
      bind-dig) [ "$mode" != fallback ] || return 1; touch "$case_dir/bind-dig.installed";;
      knot-dig) touch "$case_dir/knot-dig.installed";;
      curl) shift; [ "$1" = ca-bundle ]; touch "$case_dir/curl.installed"; return 1;;
      *) echo "Unexpected install: $*" >&2; return 98;;
    esac
}
apk() {
    case "$1" in
      update) return 0;;
      info) [ "$2" = -e ] && is_present "$3";;
      add) shift; mock_install "$@";;
      del) printf '%s\n' "$2" >> "$case_dir/removed";;
      *) return 98;;
    esac
}
opkg() {
    case "$1" in
      update) return 0;;
      status) if is_present "$2"; then printf 'Status: install ok installed\n'; elif [ "$2" = ca-bundle ]; then printf 'Status: deinstall ok not-installed\n'; fi;;
      install) shift; mock_install "$@";;
      remove) printf '%s\n' "$2" >> "$case_dir/removed";;
      *) return 98;;
    esac
}
for PKG_MGR in apk opkg; do
    for mode in bind fallback partial; do
        case_dir="$tmp/$PKG_MGR-$mode"
        CFG_DIR="$case_dir/config"
        PACKAGE_OWNERSHIP="$CFG_DIR/owned"
        mkdir -p "$CFG_DIR"
        # Existing records remain exactly as recorded, even if not installed now.
        printf '%s\n' existing-history > "$PACKAGE_OWNERSHIP"
        HAS_DIG=no
        if [ "$mode" = partial ]; then
            touch "$case_dir/bind-dig.installed"
            HAS_DIG=yes
            if install_missing_dependencies >/dev/null; then echo 'partial install reported success' >&2; exit 1; fi
            [ "$(cat "$PACKAGE_OWNERSHIP")" = "$(printf 'existing-history\ncurl')" ]
            # An admin subsequently corrected the missing package.
            touch "$case_dir/ca-bundle.installed"
            expected=curl
        else
            install_missing_dependencies >/dev/null
            if [ "$mode" = bind ]; then
                [ "$(cat "$PACKAGE_OWNERSHIP")" = "$(printf 'existing-history\nbind-dig')" ]
                touch "$case_dir/knot-dig.installed"
                expected=bind-dig
            else
                [ "$(cat "$PACKAGE_OWNERSHIP")" = "$(printf 'existing-history\nknot-dig')" ]
                touch "$case_dir/bind-dig.installed"
                expected=knot-dig
            fi
        fi
        package_owner_remove_owned
        [ "$(cat "$case_dir/removed")" = "$expected" ]
    done
done
printf 'OK: newly installed dependencies alone are recorded on apk and opkg\n'
