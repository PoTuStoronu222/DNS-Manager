#!/bin/sh
# DNS Manager LuCI companion and full installer
# Version: 3.30.193
# install bootstraps the backend, required packages and native LuCI UI.
# update refreshes only the LuCI companion for the in-panel updater.
# It does not install ttyd and does not open another HTTP port.

set -eu

APP="dns-manager-luci"
MANAGER="/usr/bin/dns-manager"
RPC_PLUGIN="/usr/libexec/rpcd/dns_manager"
BACKEND_FILE="/usr/lib/dns-manager-luci/backend.sh"
ACL_FILE="/usr/share/rpcd/acl.d/luci-app-dns-manager.json"
MENU_FILE="/usr/share/luci/menu.d/luci-app-dns-manager.json"
VIEW_DIR="/www/luci-static/resources/view/dns-manager"
RESOURCE_DIR="/www/luci-static/resources/dns-manager"
COMMON_FILE="$RESOURCE_DIR/common.js"
VIEW_FILE="/www/luci-static/resources/view/dns-manager/dashboard.js"
RUNTIME_DIR="/var/run/dns-manager-luci"
JOB_DIR="$RUNTIME_DIR/jobs"
# Hard wall-clock limits for persistent background jobs. Browser timer throttling
# must not make a DNS job appear to run forever.
JOB_MAX_AGE_PROFILE=900
JOB_MAX_AGE_TEST_ALL=1800
JOB_MAX_AGE_TEST_CURRENT=300
JOB_MAX_AGE_TEST_ONE=60

BACKUP_DIR="/etc/dns-manager-luci"
CONFIG_FILE="/etc/dns-manager/config/manager.conf"
STATE_FILE="/etc/dns-manager/config/luci-state.conf"
# Legacy update compatibility: admin/services/dns_manager
VERSION_FILE="$BACKUP_DIR/version"
VERSION="3.30.193"
ASSET_VERSION="v$(printf '%s' "$VERSION" | tr '.' '_')"

say() { printf '%s\n' "$*"; }
err() { printf 'ERROR: %s\n' "$*" >&2; }

# A test or development branch can be selected explicitly for a complete
# installer run. Released installs keep using main by default.
SOURCE_REF="${DNS_MANAGER_SOURCE_REF:-}"
if [ -z "$SOURCE_REF" ]; then
    _installed_source="$(sed -n 's/^source=//p' "$VERSION_FILE" 2>/dev/null | head -n1)"
    case "$_installed_source" in
        https://raw.githubusercontent.com/PoTuStoronu222/DNS-Manager/*/dns-manager-luci.sh)
            SOURCE_REF="${_installed_source#https://raw.githubusercontent.com/PoTuStoronu222/DNS-Manager/}"
            SOURCE_REF="${SOURCE_REF%/dns-manager-luci.sh}"
            ;;
    esac
fi
SOURCE_REF="${SOURCE_REF:-main}"
case "$SOURCE_REF" in
    ''|/*|*//*|*..*|*[!A-Za-z0-9._/-]*)
        err "Некорректное имя ветки DNS_MANAGER_SOURCE_REF."
        exit 2
        ;;
esac
SOURCE_BASE="https://raw.githubusercontent.com/PoTuStoronu222/DNS-Manager/$SOURCE_REF"
COMPANION_URL="$SOURCE_BASE/dns-manager-luci.sh"
BACKEND_URL="$SOURCE_BASE/dns-manager.sh"

fetch_installer_source() {
    _out="$1"
    _url="$2"
    rm -f "$_out" 2>/dev/null || true
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --connect-timeout 5 --max-time 60 -o "$_out" "$_url" || return 1
    elif command -v wget >/dev/null 2>&1; then
        wget -q -T 60 -O "$_out" "$_url" || return 1
    elif command -v uclient-fetch >/dev/null 2>&1; then
        uclient-fetch -q -T 60 -O "$_out" "$_url" || return 1
    else
        err "Не найден curl, wget или uclient-fetch для загрузки установщика."
        return 1
    fi
    [ -s "$_out" ] || { err "Загруженный файл пуст: $_url"; return 1; }
}

# Direct updates from a freshly downloaded main installer must not borrow a
# dependency from an older immutable install. Never change an explicit ref,
# and only move an implicit commit pin when this exact file is published on main.
select_direct_update_source() {
    [ -z "${DNS_MANAGER_SOURCE_REF:-}" ] || return 0
    case "$SOURCE_REF" in *[!0-9a-f]*|'') return 0;; esac
    [ "${#SOURCE_REF}" = 40 ] && [ -f "$0" ] || return 0
    local candidate base
    candidate="$(mktemp /tmp/dns-manager-luci-source.XXXXXX)" || return 0
    base="https://raw.githubusercontent.com/PoTuStoronu222/DNS-Manager/main"
    if fetch_installer_source "$candidate" "$COMPANION_URL" && cmp -s "$0" "$candidate"; then
        : # Keep reproducible direct runs of the actual pinned installer.
    elif fetch_installer_source "$candidate" "$base/dns-manager-luci.sh" && cmp -s "$0" "$candidate"; then
        SOURCE_REF=main
        SOURCE_BASE="$base"
        COMPANION_URL="$base/dns-manager-luci.sh"
        BACKEND_URL="$base/dns-manager.sh"
    fi
    rm -f "$candidate"
}

install_runtime_packages() {
    if command -v apk >/dev/null 2>&1; then
        apk update || { err "Не удалось обновить индекс пакетов apk."; return 1; }
        apk add "$@" || { err "Не удалось установить пакеты: $*"; return 1; }
    elif command -v opkg >/dev/null 2>&1; then
        opkg update || { err "Не удалось обновить список пакетов opkg."; return 1; }
        opkg install "$@" || { err "Не удалось установить пакеты: $*"; return 1; }
    else
        err "Не найден менеджер пакетов apk/opkg."
        return 1
    fi
}

ensure_luci_webui() {
    if [ -x /www/cgi-bin/luci ]; then
        say "✓ Системный LuCI уже установлен."
        return 0
    fi

    say "↻ Системный LuCI не найден. Устанавливаю официальный пакет luci..."
    install_runtime_packages luci || return 1
    [ -x /www/cgi-bin/luci ] || {
        err "Пакет luci установлен, но точка входа /www/cgi-bin/luci не найдена."
        return 1
    }

    if [ -x /etc/init.d/uhttpd ]; then
        /etc/init.d/uhttpd enable >/dev/null 2>&1 || true
        /etc/init.d/uhttpd start >/dev/null 2>&1 || true
    fi
    if [ -x /etc/init.d/rpcd ]; then
        /etc/init.d/rpcd enable >/dev/null 2>&1 || true
        /etc/init.d/rpcd start >/dev/null 2>&1 || /etc/init.d/rpcd restart >/dev/null 2>&1 || true
    fi
    say "✓ Системный LuCI установлен."
}

install_backend() {
    _candidate="/tmp/dns-manager-backend.$$.download"
    _stage="/usr/bin/dns-manager.new.$$"
    _backup="/tmp/dns-manager-backend.$$.backup"
    _had_manager=0
    _mark_first_run=0

    fetch_installer_source "$_candidate" "$BACKEND_URL" || {
        rm -f "$_candidate" "$_stage" 2>/dev/null || true
        err "Не удалось загрузить backend DNS Manager с GitHub."
        return 1
    }
    sh -n "$_candidate" || {
        rm -f "$_candidate" "$_stage" 2>/dev/null || true
        err "Backend DNS Manager не прошёл проверку shell-синтаксиса."
        return 1
    }
    grep -Eq '^VERSION="[0-9]+([.][0-9]+)*"$' "$_candidate" || {
        rm -f "$_candidate" "$_stage" 2>/dev/null || true
        err "В backend не найдена корректная версия."
        return 1
    }
    grep -Fq 'install-dependencies|--install-dependencies)' "$_candidate" || {
        rm -f "$_candidate" "$_stage" 2>/dev/null || true
        err "Backend не поддерживает подготовку зависимостей без запуска консольного меню."
        return 1
    }
    mkdir -p /usr/bin || return 1
    if [ -x "$MANAGER" ]; then
        cp "$MANAGER" "$_backup" || {
            rm -f "$_candidate" "$_stage" 2>/dev/null || true
            err "Не удалось сохранить backend для отката."
            return 1
        }
        _had_manager=1
    fi
    if [ ! -f "$CONFIG_FILE" ] && [ ! -f "/etc/dns-manager/config/.first-run.done" ]; then
        _mark_first_run=1
    fi
    cp "$_candidate" "$_stage" &&
        chmod 0755 "$_stage" &&
        mv -f "$_stage" "$MANAGER" || {
            [ "$_had_manager" = 1 ] && cp "$_backup" "$MANAGER" 2>/dev/null || true
            rm -f "$_candidate" "$_stage" "$_backup" 2>/dev/null || true
            err "Не удалось безопасно установить backend DNS Manager."
            return 1
        }
    rm -f "$_candidate" 2>/dev/null || true

    if ! DNS_MANAGER_BOOTSTRAP_MARK_FIRST_RUN="$_mark_first_run" "$MANAGER" --install-dependencies; then
        if [ "$_had_manager" = 1 ]; then
            cp "$_backup" "$MANAGER" 2>/dev/null || true
        else
            rm -f "$MANAGER" 2>/dev/null || true
        fi
        rm -f "$_backup" 2>/dev/null || true
        err "Не удалось подготовить зависимости backend. Предыдущий backend восстановлен, если он был."
        return 1
    fi

    rm -f "$_backup" 2>/dev/null || true
    say "✓ DNS Manager backend установлен; зависимости проверены."
}

full_install() {
    [ "$(id -u 2>/dev/null)" = 0 ] || { err "Установщик нужно запускать с правами root."; return 1; }
    [ -f /etc/openwrt_release ] || { err "Этот установщик предназначен для OpenWrt."; return 1; }
    say "DNS Manager — установка Native LuCI"
    ensure_luci_webui || return 1
    install_backend || return 1
    install_files || return 1
    say ""
    say "✓ Установка завершена."
    say "Откройте веб-интерфейс роутера → LuCI → Службы → DNS Manager."
    say "DNS-профиль автоматически не применялся. Завершите настройку в панели."
}

manager_version() {
    [ -r "$MANAGER" ] || return 1
    awk -F'"' '/^[[:space:]]*VERSION="/ { print $2; exit }' "$MANAGER" 2>/dev/null
}

require_manager() {
    [ -x "$MANAGER" ] || { err "Не найден $MANAGER. Сначала установите DNS Manager."; return 1; }
    [ -n "$(manager_version 2>/dev/null || true)" ] || { err "Не удалось определить версию DNS Manager."; return 1; }
}

# Publish every asset before changing the menu. The old menu and its files
# remain usable if any step fails. Keep the previous version for open tabs.
publish_versioned_assets() {
    [ -s "$COMMON_FILE" ] || { err 'Общий модуль LuCI не готов.'; return 1; }
    for _asset_page in dashboard doh slots devices network time catalog log; do
        [ -s "$VIEW_DIR/${_asset_page}.js" ] || { err "Страница LuCI $_asset_page не готова."; return 1; }
    done
    _asset_hash="$(cat "$COMMON_FILE" "$VIEW_DIR/dashboard.js" "$VIEW_DIR/doh.js" "$VIEW_DIR/slots.js" "$VIEW_DIR/devices.js" "$VIEW_DIR/network.js" "$VIEW_DIR/time.js" "$VIEW_DIR/catalog.js" "$VIEW_DIR/log.js" 2>/dev/null | sha256sum 2>/dev/null | awk '{print $1}')"
    case "$_asset_hash" in ''|*[!0-9a-f]*) err 'Не удалось вычислить версию файлов LuCI.'; return 1;; esac
    [ "${#_asset_hash}" = 64 ] || { err 'Неполная контрольная сумма файлов LuCI.'; return 1; }
    _asset_id="${ASSET_VERSION}_${_asset_hash}"
    case "${_asset_id#v}" in ''|*[!0-9a-f_]*) err 'Некорректная версия файлов LuCI.'; return 1;; esac
    _prev_asset="$(sed -n 's|.*"path": "dns-manager/\(v[0-9a-f_]*\)/dashboard".*|\1|p' "$MENU_FILE" 2>/dev/null | head -n1)"
    case "${_prev_asset#v}" in ''|*[!0-9a-f_]*) _prev_asset='';; esac
    mkdir -p "$RESOURCE_DIR/$_asset_id" "$VIEW_DIR/$_asset_id" || return 1
    _common_tmp="$RESOURCE_DIR/$_asset_id/common.js.new.$$"
    cp "$COMMON_FILE" "$_common_tmp" && chmod 0644 "$_common_tmp" && mv -f "$_common_tmp" "$RESOURCE_DIR/$_asset_id/common.js" || { rm -f "$_common_tmp"; return 1; }
    for _asset_page in dashboard doh slots devices network time catalog log; do
        _asset_tmp="$VIEW_DIR/$_asset_id/${_asset_page}.js.new.$$"
        sed "s|'require dns-manager.common as DM';|'require dns-manager.${_asset_id}.common as DM';|" "$VIEW_DIR/${_asset_page}.js" > "$_asset_tmp" || return 1
        grep -Fq "'require dns-manager.${_asset_id}.common as DM';" "$_asset_tmp" || return 1
        chmod 0644 "$_asset_tmp" && mv -f "$_asset_tmp" "$VIEW_DIR/$_asset_id/${_asset_page}.js" || return 1
    done
    _template_dir="/usr/share/ucode/luci/template/dns-manager/$_asset_id"
    if [ -f /usr/share/ucode/luci/template/view.ut ]; then
        mkdir -p "$_template_dir" || return 1
        for _asset_page in dashboard doh slots devices network time catalog log; do
            _template_tmp="$_template_dir/${_asset_page}.ut.new.$$"
            cat > "$_template_tmp" <<'EOF_DM_HEADER'
{% include('header', { css: 'body>header,body>footer,#tabmenu{display:none!important}#maincontent{width:auto;max-width:none;margin:0;padding:0}#maincontent>.alert-message{box-sizing:border-box;max-width:1160px;margin:12px 36px 0 254px;padding:12px 14px;border:1px solid #e8cc8b;border-radius:10px;background:#fff8e6;color:#60460c}#maincontent>.alert-message h4{margin:0 0 4px;font-size:13px}#maincontent>.alert-message p{margin:0;font-size:12px}#maincontent>.alert-message .right{float:none;margin-top:8px}html[data-dm-palette="dark"] #maincontent>.alert-message{background:#302817;color:#f2dda7;border-color:#695524}@media(max-width:740px){#maincontent>.alert-message{margin:10px 16px 0}}' }) %}
<style>.vt-shell>.vt-rail,.vt-shell>.vt-flyout,.vt-shell>.vt-scrim,.vt-frame>.vt-topbar,.vt-frame>.vt-tabs,.vt-frame>.vt-foot,.vt-skip{display:none!important}.vt-shell:before{display:none!important}.vt-frame{margin:0!important;padding:0!important;min-height:100vh}.vt-frame>#maincontent{width:auto;max-width:none;margin:0;padding:0}.dm-dashboard .vt-repeat{position:static!important;width:auto;height:auto;margin:0 0 7px!important;padding:0!important;overflow:visible;clip-path:none;white-space:normal}#view>.dm-view-loading{display:flex;align-items:center;gap:9px;box-sizing:border-box;margin:24px 36px 0 254px;color:inherit;font-size:13px}#view>.dm-view-loading:before{content:"";width:8px;height:8px;border-radius:50%;background:#249455;animation:dm-view-pulse 1s ease-in-out infinite alternate}@keyframes dm-view-pulse{from{opacity:.35}to{opacity:1}}html[data-dm-palette="dark"] #view>.dm-view-loading{color:#aab3bf}@media(max-width:740px){ #view>.dm-view-loading{margin:16px}}@media(prefers-reduced-motion:reduce){ #view>.dm-view-loading:before{animation:none}}</style>
<div id="view"><div class="dm-view-loading" role="status">Загружаем раздел…</div>
<script>L.require('ui').then(function(ui) {
EOF_DM_HEADER
            printf "ui.instantiateView('dns-manager/%s/%s');\n" "$_asset_id" "$_asset_page" >> "$_template_tmp" || return 1
            cat >> "$_template_tmp" <<'EOF_DM_FOOTER'
 });</script></div>
{% include('footer') %}
EOF_DM_FOOTER
            chmod 0644 "$_template_tmp" && mv -f "$_template_tmp" "$_template_dir/${_asset_page}.ut" || return 1
        done
    fi
    _menu_versioned="${_menu_stage}.versioned"
    sed "s|\"path\": \"dns-manager/|\"path\": \"dns-manager/${_asset_id}/|g" "$_menu_stage" > "$_menu_versioned" || return 1
    [ "$(grep -c "\"path\": \"dns-manager/${_asset_id}/" "$_menu_versioned")" = 8 ] || return 1
    if [ -f /usr/share/ucode/luci/template/view.ut ]; then
        sed 's/"type": "view", "path": "dns-manager\//"type": "template", "path": "dns-manager\//g' "$_menu_versioned" > "${_menu_versioned}.tmp" || return 1
        mv -f "${_menu_versioned}.tmp" "$_menu_versioned" || return 1
    fi
    chmod 0644 "$_menu_versioned" && mv -f "$_menu_versioned" "$MENU_FILE" || return 1
    rm -f "$_menu_stage" 2>/dev/null || true
    for _asset_dir in "$RESOURCE_DIR"/v* "$VIEW_DIR"/v* /usr/share/ucode/luci/template/dns-manager/v*; do
        [ -d "$_asset_dir" ] || continue
        _asset_name="${_asset_dir##*/}"
        case "${_asset_name#v}" in ''|*[!0-9a-f_]*) continue;; esac
        [ "$_asset_name" = "$_asset_id" ] && continue
        [ -n "$_prev_asset" ] && [ "$_asset_name" = "$_prev_asset" ] && continue
        rm -rf "$_asset_dir" 2>/dev/null || true
    done
}

# rpcd invokes the plugin by path. If its method contract and ACL did not
# change, replacing the executable backend does not require re-registration.
dns_manager_rpc_contract() {
    local manifest acl
    [ -x "$RPC_PLUGIN" ] && [ -s "$ACL_FILE" ] || return 1
    manifest=$("$RPC_PLUGIN" list 2>/dev/null) || return 1
    case "$manifest" in \{*\"page_meta\":*\}) ;; *) return 1;; esac
    acl=$(sha256sum < "$ACL_FILE") || return 1
    printf '%s\n%s\n' "$manifest" "$acl"
}

dns_manager_rpc_ready() {
    local reply
    reply=$(ubus -S -t 2 call dns_manager page_meta '{}' 2>/dev/null) || return 1
    [ "$(printf '%s' "$reply" | jsonfilter -e '@.ok' 2>/dev/null)" = true ]
}

dns_manager_rpc_object_id() {
    ubus -v -t 2 list dns_manager 2>/dev/null |
        sed -n "s/^'dns_manager' @\([[:xdigit:]][[:xdigit:]]*\)$/\1/p"
}

dns_manager_rpc_wait() {
    local i=0 previous=${2:-} current
    while [ "$i" -lt "$1" ]; do
        if [ -z "$previous" ]; then
            dns_manager_rpc_ready && return 0
        else
            current=$(dns_manager_rpc_object_id)
            # Do not mistake a reply from the old registration for a successful reload.
            [ -n "$current" ] && [ "$current" != "$previous" ] && dns_manager_rpc_ready && return 0
        fi
        i=$((i + 1))
        [ "$i" -ge "$1" ] || sleep 1
    done
    return 1
}

dns_manager_rpc_recover() {
    local init=$1 previous
    previous=$(dns_manager_rpc_object_id)
    if "$init" reload >/dev/null 2>&1; then
        sleep 1
        dns_manager_rpc_wait 5 "$previous" && return 0
    fi
    # Fall back only if reload could not register the plugin. A hard restart
    # may invalidate LuCI sessions but does not touch the DNS services.
    logger -t dns-manager-luci 'rpcd reload did not restore DNS Manager; restarting rpcd' || true
    "$init" restart >/dev/null 2>&1 && dns_manager_rpc_wait 8 "$previous" && return 0
    logger -t dns-manager-luci 'DNS Manager RPC is unavailable after rpcd restart' || true
    return 1
}

dns_manager_finish_rpc_install() {
    local previous=$1 current init=$2
    [ -x "$init" ] && command -v ubus >/dev/null 2>&1 || return 0
    current=$(dns_manager_rpc_contract) || current=
    if [ -n "$previous" ] && [ "$previous" = "$current" ] && dns_manager_rpc_ready; then
        return 0
    fi
    if [ "${DNS_MANAGER_LUCI_SKIP_RPC_RELOAD:-0}" = 1 ]; then
        # The old RPC handler must be allowed to return before rpcd is signaled.
        (sleep 2; dns_manager_rpc_recover "$init") >/dev/null 2>&1 </dev/null &
    elif ! dns_manager_rpc_recover "$init"; then
        say "Файлы LuCI обновлены, но rpcd не зарегистрировал DNS Manager. Проверьте системный журнал."
        return 1
    fi
}

install_dnscrypt_assets() (
    set -eu
    _dc_dest="${DNS_MANAGER_DNSCRYPT_INSTALL_DIR:-/usr/lib/dns-manager-luci/dnscrypt}"
    mkdir -p "$_dc_dest"
    _dc_stage="$(mktemp -d "$_dc_dest/.stage.XXXXXX")"
    trap 'rm -rf "$_dc_stage"' EXIT
    cat > "$_dc_stage/dns-manager-doh-stamp.sh" <<'EOF_DNSCRYPT_ASSET_1'
#!/bin/sh
# Convert an HTTPS DoH endpoint or validate a DNSCrypt stamp.
# This helper does not change DNS settings or start any service.
set -eu
LC_ALL=C
export LC_ALL

fail() { printf '%s\n' "Unsupported DoH URL: $1" >&2; exit 1; }
check_ipv6_authority() (
    case "$1" in \[*\]*) ;; *) return 1;; esac
    literal=${1#\[}; literal=${literal%%\]*}
    suffix=${1#*\]}
    case "$suffix" in
        '') ;;
        :*) port=${suffix#:}
            case "$port" in ''|*[!0-9]*) return 1;; esac
            [ "${#port}" -le 5 ] && [ "$port" -gt 0 ] && [ "$port" -le 65535 ] || return 1 ;;
        *) return 1 ;;
    esac
    case "$literal" in ''|*[!0-9a-fA-F:.]*) return 1;; esac
    printf '%s\n' "$literal" | awk '
# Normalize IPv6, including compressed and IPv4-mapped notation, without extra tools.
          function ipv4(s, a,i,n,out) {
            n=split(s,a,/[.]/)
            if (n!=4) return ""
            for (i=1;i<=4;i++) {
              if (a[i]!~/^[0-9][0-9]?[0-9]?$/ || a[i]+0>255) return ""
              out=out (i>1?".":"") (a[i]+0)
            }
            return out
          }
          function ip_key(v, pos,value4,part,n,pair,left,right,l,r,i,j,out) {
            if (length(v)>45 || v=="") return ""
            if (index(v,":")==0) {
              value4=ipv4(v)
              return value4==""?"":"4/" value4
            }
            if (v~/[.]/) {
              match(v,/[^:]+$/); pos=RSTART
              if (!pos) return ""
              value4=ipv4(substr(v,pos))
              if (value4=="") return ""
              split(value4,pair,/[.]/)
              v=substr(v,1,pos-1) sprintf("%x:%x",pair[1]*256+pair[2],pair[3]*256+pair[4])
            }
            if (v!~/^[0-9a-f:]+$/) return ""
            pos=index(v,"::")
            if (pos) {
              left=substr(v,1,pos-1); right=substr(v,pos+2)
              if (index(right,"::") || substr(left,length(left),1)==":" || substr(right,1,1)==":") return ""
              l=left==""?0:split(left,part,":")
              r=right==""?0:split(right,pair,":")
              if (l+r>=8) return ""
            } else {
              l=split(v,part,":"); r=0
              if (l!=8) return ""
            }
            out="6/"
            for (i=1;i<=8;i++) {
              j=i-(8-r)
              n=i<=l?part[i]:j>0?pair[j]:"0"
              if (n!~/^[0-9a-f]+$/ || length(n)>4) return ""
              sub(/^0+/,"",n)
              out=out (i>1?":":"") (n==""?"0":n)
            }
            return out
          }
          { key=ip_key(tolower($0)); if (key !~ /^6\// || key=="6/0:0:0:0:0:0:0:0") exit 1 }
    '
)
if [ "$#" -eq 2 ] && [ "$1" = --ipv6-authority ]; then
    check_ipv6_authority "$2"
    exit $?
fi
[ "$#" -eq 1 ] || fail 'expected one URL'
case "$1" in
    sdns://*)
        stamp=${1#sdns://}
        case "$stamp" in ''|*[!A-Za-z0-9_-]*) fail 'invalid stamp encoding' ;; esac
        [ "${#stamp}" -le 1024 ] || fail 'stamp too long'
        case $((${#stamp} % 4)) in 0) padding= ;; 2) padding='==' ;; 3) padding='=' ;; *) fail 'invalid stamp encoding' ;; esac
        if printf 'test' | base64 >/dev/null 2>&1; then
            decode() { base64 -d; }
        elif command -v ucode >/dev/null 2>&1; then
            decode() { ucode -e 'import { stdin } from "fs"; print(b64dec(stdin.read("all")));'; }
        else
            fail 'neither base64 nor ucode is available'
        fi
        if command -v hexdump >/dev/null 2>&1; then
            decimal_bytes() { hexdump -v -e '1/1 "%u "'; }
        elif command -v od >/dev/null 2>&1; then
            decimal_bytes() { od -An -v -tu1; }
        else
            fail 'neither hexdump nor od is available'
        fi
        bytes=$(printf '%s%s' "$stamp" "$padding" | tr '_-' '/+' | decode | decimal_bytes) || fail 'invalid stamp encoding'
        printf '%s\n' "$bytes" | awk '
            { for (i = 1; i <= NF; i++) b[++n] = $i }
            END {
                if (n < 44 || b[1] != 1) exit 1
                p = 10; addr = b[p]; p += addr + 1
                if (addr < 1 || p > n || b[p] != 32) exit 1
                p += 33
                if (p > n || b[p] < 1 || p + b[p] != n) exit 1
            }
        ' || fail 'invalid DNSCrypt stamp'
        printf '%s\n' "$1"
        exit 0
        ;;
esac
case "$1" in https://*) rest=${1#https://} ;; *) fail 'HTTPS is required' ;; esac
case "$rest" in *'?'*|*'#'*|*'@'*|*[![:graph:]]*) fail 'query, fragment, credentials or whitespace' ;; esac
case "$rest" in */*) host=${rest%%/*}; path=/${rest#*/} ;; *) host=$rest; path=/ ;; esac
[ -n "$host" ] || fail 'missing hostname'
case "$host" in
    \[*) check_ipv6_authority "$host" || fail 'invalid IPv6 address or port' ;;
    *)
        case "$host" in *[!a-zA-Z0-9.:-]*|.*|*..*|*:|:*|*:*:*) fail 'invalid hostname or port' ;; esac
        case "$host" in
            *:*) port=${host##*:}
                case "$port" in ''|*[!0-9]*) fail 'invalid port' ;; esac
                [ "${#port}" -le 5 ] && [ "$port" -gt 0 ] && [ "$port" -le 65535 ] || fail 'invalid port' ;;
        esac ;;
esac
case "$path" in *[!a-zA-Z0-9._~/%!\$\&\'\(\)\*\+,\;=:@-]*) fail 'unsupported path character' ;; esac
[ "${#host}" -le 255 ] && [ "${#path}" -le 255 ] || fail 'hostname or path too long'

lp() {
    length=${#1}
    octal=$(printf '%03o' "$length")
    printf "\\$octal%s" "$1"
}

# DNS-over-HTTPS, zero properties, no fixed IP or certificate pin.
# With no pin dnscrypt-proxy uses its normal TLS certificate validation.
if printf 'test' | base64 >/dev/null 2>&1; then
    encode() { base64; }
elif command -v ucode >/dev/null 2>&1; then
    encode() { ucode -e 'import { stdin } from "fs"; print(b64enc(stdin.read("all")));'; }
else
    fail 'neither base64 nor ucode is available'
fi
encoded=$({
    printf '\002\000\000\000\000\000\000\000\000\000\000'
    lp "$host"
    lp "$path"
} | encode) || fail 'base64 encoding failed'
[ -n "$encoded" ] || fail 'base64 encoding failed'
encoded=$(printf '%s' "$encoded" | tr -d '\n=' | tr '/+' '_-')
printf 'sdns://%s\n' "$encoded"
EOF_DNSCRYPT_ASSET_1
    cat > "$_dc_stage/dns-manager-dnscrypt-config.sh" <<'EOF_DNSCRYPT_ASSET_2'
#!/bin/sh
# Experimental config generator. It only prints TOML; it never starts a service.
set -eu
LC_ALL=C
export LC_ALL

fail() { printf '%s\n' "$1" >&2; exit 1; }
[ "$#" -eq 3 ] || fail 'Expected local port, DoH URL and bootstrap IP list'
port=$1
case "$port" in ''|*[!0-9]*) fail 'Invalid local port' ;; esac
[ "${#port}" -le 5 ] && [ "$port" -gt 0 ] && [ "$port" -le 65535 ] || fail 'Invalid local port'
catalog=${DNS_MANAGER_AUTO_CATALOG:-0}
if [ "$catalog" != 1 ]; then
    helper="$(dirname "$0")/dns-manager-doh-stamp.sh"
    stamp=$(sh "$helper" "$2") || fail 'Unable to encode DoH address'
fi

# Same public literal-address rules as bootstrap_normalize_addresses in the
# manager. Formatting is performed only after validating the complete list.
resolvers=$(printf '%s\n' "$3" | awk '
function ipv4(s,a,n,i) {
 n=split(s,a,"."); if(n!=4) return 0
 for(i=1;i<=4;i++) if(a[i] !~ /^[0-9]+$/ || length(a[i])>3 || a[i]+0>255 || (length(a[i])>1 && substr(a[i],1,1)=="0")) return 0
 return a[1]+0>0 && a[1]+0!=127 && a[1]+0<224
}
function ipv6(s,a,n,i,parts,compressed,nonzero) {
 if(s !~ /^[0-9a-fA-F:]+$/ || index(s,":")==0 || s=="::" || s=="::1") return 0
 if(s ~ /^:[^:]/ || s ~ /[^:]:$/ || s ~ /:::/) return 0
 compressed=(index(s,"::")>0)
 if(compressed) { if(index(substr(s,index(s,"::")+2),"::")>0) return 0; sub(/::/,":Z:",s); sub(/^:/,"",s); sub(/:$/,"",s) }
 if(s ~ /^:/ || s ~ /:$/ || s ~ /::/) return 0
 n=split(s,a,":"); parts=0; nonzero=0
 for(i=1;i<=n;i++) { if(a[i]=="Z") continue; if(a[i] !~ /^[0-9a-fA-F]+$/ || length(a[i])>4) return 0; parts++; if(a[i] !~ /^0+$/) nonzero++ }
 if(nonzero==0 || (nonzero==1 && a[n] ~ /^0*1$/)) return 0
 return compressed ? parts<8 : parts==8
}
NR>1 { bad=1; exit }
{
 gsub(/[,[:space:]]+/," "); sub(/^ /,""); sub(/ $/,"")
 n=split($0,a," "); if(n<1 || n>48 || a[1]=="") { bad=1; exit }
 for(i=1;i<=n;i++) {
  ip=tolower(a[i]); if((!ipv4(ip) && !ipv6(ip)) || seen[ip]++) { bad=1; exit }
  addr=index(ip,":") ? "[" ip "]:53" : ip ":53"
  result=result (i==1 ? "" : ", ") "\047" addr "\047"
 }
}
END { if(bad || NR!=1) exit 1; print result }
') || fail 'Invalid bootstrap addresses'
[ -n "$resolvers" ] || fail 'Empty bootstrap list'

if [ "$catalog" = 1 ]; then
    printf 'server_names = []\n'
else
    printf "server_names = ['manager-slot']\n"
fi
strategy=${DNS_MANAGER_LB_STRATEGY:-wp2}
case "$strategy" in wp2|p2|p3|p4|p5|p6|ph|first|random) ;; *) fail 'Invalid load balancing strategy';; esac
protocol=${DNS_MANAGER_PROTOCOL:-mixed}
case "$protocol" in mixed|native) ;; *) fail 'Invalid DNS protocol';; esac
printf "lb_strategy = '%s'\n" "$strategy"
if [ "$protocol" = native ]; then
    printf "dnscrypt_servers = true\ndoh_servers = false\n"
fi
printf "listen_addresses = ['127.0.0.1:%s']\n" "$port"
# Values are Manager-owned and survive regeneration after profile changes.
setting() {
    value=$(uci -q get "dns-manager.global.dc_$1" 2>/dev/null || :)
    case "$value" in 0) printf false;; 1) printf true;; *) printf "%s" "$2";; esac
}
printf "cache = %s\n" "$(setting cache true)"
printf "force_tcp = %s\n" "$(setting force_tcp false)"
printf "block_ipv6 = %s\n" "$(setting block_ipv6 false)"
printf "block_unqualified = %s\n" "$(setting block_unqualified true)"
printf "block_undelegated = %s\n" "$(setting block_undelegated true)"
# Keep existing defaults unless a Manager preset has been selected.
cache_size=$(uci -q get dns-manager.global.dc_cache_size 2>/dev/null || :)
case "$cache_size" in 1000|4096|10000) ;; *) cache_size=4096;; esac
cache_ttl=$(uci -q get dns-manager.global.dc_cache_ttl 2>/dev/null || :)
case "$cache_ttl" in 0|300|900|1800) ;; *) cache_ttl=0;; esac
printf "cache_size = %s\ncache_min_ttl = %s\n" "$cache_size" "$cache_ttl"
printf "cache_neg_min_ttl = 0\n"
if [ "${DNS_MANAGER_QUERY_LOG:-0}" = 1 ]; then
    printf "log_files_max_size = 1\nlog_files_max_backups = 1\n"
fi
printf "bootstrap_resolvers = [%s]\n" "$resolvers"
printf "ignore_system_dns = true\n"
if [ "$catalog" = 1 ]; then
    cache_dir=${DNS_MANAGER_SOURCE_CACHE:?DNSCrypt source cache is required}
    case "$cache_dir" in /*) ;; *) fail 'Source cache must be an absolute path';; esac
    case "$cache_dir" in *[!A-Za-z0-9_./-]*) fail 'Invalid source cache directory';; esac
    mkdir -p "$cache_dir"
    printf "require_nofilter = true\n"
    printf "disabled_server_names = ['dnscry.pt-moscow-ipv4', 'dnscry.pt-moscow-ipv6', 'dnscry.pt-doh-moscow-ipv4', 'dnscry.pt-doh-moscow-ipv6']\n"
    printf "[sources.'public-resolvers']\n"
    printf "urls = ['https://raw.githubusercontent.com/DNSCrypt/dnscrypt-resolvers/master/v3/public-resolvers.md', 'https://download.dnscrypt.info/resolvers-list/v3/public-resolvers.md']\n"
    printf "cache_file = '%s/public-resolvers.md'\n" "$cache_dir"
    printf "minisign_key = 'RWQf6LRCGA9i53mlYecO4IzT51TGPpvWucNSCh1CBM0QTaLn73Y7GFO3'\n"
    if [ "${DNS_MANAGER_QUERY_LOG:-0}" = 1 ]; then
        printf "[query_log]\nfile = '/tmp/dns-manager-dnscrypt-query.log'\nformat = 'ltsv'\n"
    fi
else
    printf "[static.manager-slot]\n"
    printf "stamp = '%s'\n" "$stamp"
fi
EOF_DNSCRYPT_ASSET_2
    cat > "$_dc_stage/dns-manager-dnscrypt-pool.sh" <<'EOF_DNSCRYPT_ASSET_3'
#!/bin/sh
# Experimental one-process DoH pool. Reads one endpoint URL per input line.
# Prints a complete config only after all endpoints and bootstrap IPs validate.
set -eu
LC_ALL=C
export LC_ALL

[ "$#" -eq 2 ] || { echo 'Expected local port and bootstrap IP list' >&2; exit 1; }
port=$1
bootstrap=$2
generator="$(dirname "$0")/dns-manager-dnscrypt-config.sh"
if [ "${DNS_MANAGER_AUTO_CATALOG:-0}" = 1 ]; then
    exec sh "$generator" "$port" '' "$bootstrap"
fi
dir=$(mktemp -d /tmp/dns-manager-pool.XXXXXX) || exit 1
trap 'rm -rf "$dir"' EXIT HUP INT TERM
: > "$dir/urls"
: > "$dir/stamps"
count=0

while IFS= read -r url || [ -n "$url" ]; do
    [ -n "$url" ] || { echo 'Empty DoH URL' >&2; exit 1; }
    count=$((count + 1))
    [ "$count" -le 6 ] || { echo 'At most six DoH endpoints are supported' >&2; exit 1; }
    # An absent path and the root path name the same HTTP endpoint.
    key=$url
    case "${url#https://}" in */*) [ "${url#https://*/}" != '' ] || key=${url%/} ;; esac
    if grep -Fqx -- "$key" "$dir/urls"; then echo 'Duplicate DoH URL' >&2; exit 1; fi
    printf '%s\n' "$key" >> "$dir/urls"
    sh "$generator" "$port" "$url" "$bootstrap" > "$dir/item" || exit 1
    stamp=$(sed -n "s/^stamp = '\(sdns:\/\/[A-Za-z0-9_-]*\)'$/\1/p" "$dir/item")
    [ -n "$stamp" ] || { echo 'Invalid generated DNS stamp' >&2; exit 1; }
    [ "$count" -ne 1 ] || cp "$dir/item" "$dir/first"
    printf '%s\n' "$stamp" >> "$dir/stamps"
done
[ "$count" -gt 0 ] || { echo 'At least one DoH endpoint is required' >&2; exit 1; }

{
    printf 'server_names = ['
    i=1
    while [ "$i" -le "$count" ]; do
        [ "$i" -eq 1 ] || printf ', '
        printf "'manager-%s'" "$i"
        i=$((i + 1))
    done
    printf ']\n'
    sed -n '2,/^\[static\./{ /^\[static\./d; p; }' "$dir/first"
    i=1
    while IFS= read -r stamp; do
        printf "[static.manager-%s]\nstamp = '%s'\n" "$i" "$stamp"
        i=$((i + 1))
    done < "$dir/stamps"
    if [ "${DNS_MANAGER_QUERY_LOG:-0}" = 1 ]; then
        printf "[query_log]\nfile = '/tmp/dns-manager-dnscrypt-query.log'\nformat = 'ltsv'\n"
    fi
} > "$dir/output"
cat "$dir/output"
EOF_DNSCRYPT_ASSET_3
    cat > "$_dc_stage/dns-manager-dnscrypt-pool-apply.sh" <<'EOF_DNSCRYPT_ASSET_4'
#!/bin/sh
# Apply a Manager-owned pool. Caller must hold DNS Manager's mutation lock.
# Reads DoH URLs from stdin; no dnsmasq, firewall or other package settings
# are changed here. For initial setup the caller must keep dnsmasq on its
# previous working upstream until this function has succeeded.
set -eu

mode=pool
case ${1:-} in
    --log-format|--upgrade-log) mode=$1; shift ;;
esac
if [ "$mode" != --log-format ]; then
    [ "$#" -eq 2 ] || { echo 'Expected local port and bootstrap IP list' >&2; exit 1; }
    port=$1
    bootstrap=$2
fi
binary=${DNS_MANAGER_DNSCRYPT_BIN:-/usr/sbin/dnscrypt-proxy}
init=${DNS_MANAGER_DNSCRYPT_INIT:-/etc/init.d/dnscrypt-proxy}
config=${DNS_MANAGER_DNSCRYPT_CONFIG:-/etc/dnscrypt-proxy2/dnscrypt-proxy.toml}
generator="$(dirname "$0")/dns-manager-dnscrypt-pool.sh"
# Only touch the Manager journal section, not other logging sections or custom paths.
managed_log_format() {
    awk -v upgrade="$1" '
        /^[[:space:]]*\[/ {
            inlog=($0 ~ /^[[:space:]]*\[query_log\][[:space:]]*(#.*)?$/)
            if (inlog) sections++
        }
        inlog && /^[[:space:]]*file[[:space:]]*=/ {
            files++
            file=$0
            sub(/^[[:space:]]*file[[:space:]]*=[[:space:]]*/, "", file)
            sub(/[[:space:]]*(#.*)?$/, "", file)
            if (file=="\047/tmp/dns-manager-dnscrypt-query.log\047" ||
                file=="\"/tmp/dns-manager-dnscrypt-query.log\"") owned=1
        }
        inlog && /^[[:space:]]*format[[:space:]]*=/ {
            formats++
            if ($0 ~ /=[[:space:]]*(\047tsv\047|"tsv")[[:space:]]*(#.*)?$/) {
                format="tsv"
                if (upgrade) sub(/tsv/, "ltsv")
            } else if ($0 ~ /=[[:space:]]*(\047ltsv\047|"ltsv")[[:space:]]*(#.*)?$/) format="ltsv"
        }
        upgrade { print }
        END {
            if (sections!=1 || files!=1 || !owned || formats!=1 || !format) exit 1
            if (!upgrade) print format
            else if (format!="tsv") exit 1
        }
    ' "$config"
}
if [ "$mode" = --log-format ]; then
    [ -f "$config" ] && [ ! -L "$config" ] && managed_log_format 0
    exit $?
fi
if [ "$mode" = --upgrade-log ]; then
    [ -f "$config" ] && [ ! -L "$config" ] || exit 1
    old_format=$(managed_log_format 0) || exit 1
    [ "$old_format" != ltsv ] || exit 0
    "$init" running >/dev/null 2>&1 || { echo 'DNSCrypt is not running' >&2; exit 1; }
fi

[ -x "$binary" ] && [ -x "$init" ] && [ ! -L "$config" ] || { echo 'DNSCrypt service or config unavailable' >&2; exit 1; }
had_config=0
if [ -e "$config" ]; then
    [ -f "$config" ] || { echo 'DNSCrypt config is not a regular file' >&2; exit 1; }
    had_config=1
fi

dir=$(dirname "$config")
candidate=$(mktemp "$dir/.dnscrypt-pool-new.XXXXXX") || exit 1
backup=$(mktemp "$dir/.dnscrypt-pool-old.XXXXXX") || { rm -f "$candidate"; exit 1; }
changed=0
cleanup() {
    rm -f "$candidate"
    if [ "$changed" -eq 1 ]; then
        if [ "$had_config" -eq 0 ]; then
            "$init" stop >/dev/null 2>&1 || echo 'Failed to stop new DNSCrypt service' >&2
            rm -f "$config" "$backup" || echo 'Failed to remove new DNSCrypt config' >&2
        elif mv -f "$backup" "$config"; then
            "$init" restart >/dev/null 2>&1 || echo 'Failed to restart restored DNSCrypt config' >&2
        else
            echo "Failed to restore previous DNSCrypt config; backup retained at $backup" >&2
        fi
    else
        rm -f "$backup"
    fi
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
if [ "$mode" = --upgrade-log ]; then
    managed_log_format 1 > "$candidate" || exit 1
else
    DNS_MANAGER_QUERY_LOG=$(uci -q get dns-manager.global.dc_query_log 2>/dev/null || :)
    export DNS_MANAGER_QUERY_LOG
    sh "$generator" "$port" "$bootstrap" > "$candidate" || exit 1
fi
"$binary" -config "$candidate" -check >/dev/null 2>&1 || { echo 'Invalid DNSCrypt pool configuration' >&2; exit 1; }
[ "$had_config" -eq 0 ] || cp -p "$config" "$backup" || exit 1
chmod 0600 "$candidate" || exit 1
mv -f "$candidate" "$config" || exit 1
changed=1

pool_query_ok() {
    if command -v dig >/dev/null 2>&1; then
        dig @127.0.0.1 -p "$port" example.com A +time=2 +tries=1 +short 2>/dev/null |
            awk '/^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ && $0 !~ /^127\./ && $0 != "0.0.0.0" {ok=1} END {exit !ok}'
    elif command -v nslookup >/dev/null 2>&1; then
        nslookup -port="$port" example.com 127.0.0.1 2>/dev/null |
            awk '/^Address [0-9]+: / {a=$NF} /^Address: / {a=$2} a ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ && a !~ /^127\./ && a != "0.0.0.0" {ok=1} END {exit !ok}'
    else
        return 1
    fi
}

ok=0
if "$init" restart >/dev/null 2>&1; then
    attempts=10
    [ "${DNS_MANAGER_AUTO_CATALOG:-0}" != 1 ] || attempts=20
    while [ "$attempts" -gt 0 ]; do
        if "$init" running >/dev/null 2>&1 && pool_query_ok; then ok=1; break; fi
        attempts=$((attempts - 1))
        [ "$attempts" -eq 0 ] || sleep 1
    done
fi
if [ "$ok" -eq 1 ]; then changed=0; exit 0; fi

# Preserve the previous pool when the new service or DNS query fails.
echo 'New DNSCrypt pool did not answer; restoring previous config' >&2
exit 1
EOF_DNSCRYPT_ASSET_4
    cat > "$_dc_stage/dns-manager-dnscrypt-profile.sh" <<'EOF_DNSCRYPT_ASSET_5'
#!/bin/sh
# Sourced by a future DNSCrypt backend after the existing manager functions are
# loaded. Selects DNS using the existing checks without applying configuration.
# On success stdout contains one catalog ID and URL per line, separated by '|'.
dnscrypt_select_profile() (
    local goal tmp started id url count ms priority native_id native_ms native_url native_scope native_category snapshot_rc native_done native_total
    goal=${1:-}
    case "$goal" in bypass|clean|security|privacy|adblock|family|all|dnssec) ;; *) return 1 ;; esac
    tmp=$(mktemp "${TMP_DIR:-/tmp}/dnscrypt-profile.XXXXXX") || return 1
    started=0
    cleanup_dnscrypt_profile() {
        if [ "$started" = 1 ]; then profile_apply_end >&2; fi
        rm -f "$tmp" "$tmp.native"
    }
    trap cleanup_dnscrypt_profile EXIT
    trap 'exit 1' HUP INT TERM
    # Never carry a configured or stale DoH slot into this selection.
    SLOT_1=''; SLOT_2=''; SLOT_3=''; SLOT_4=''; SLOT_5=''; SLOT_6=''
    if [ "${DNS_MANAGER_PROTOCOL:-mixed}" != native ]; then
        started=1
        if profile_apply_begin "$goal" >&2; then
            DNSCRYPT_FASTEST_ALL=1 auto_fill_slots "$goal" >&2 || {
                SLOT_1=''; SLOT_2=''; SLOT_3=''; SLOT_4=''; SLOT_5=''; SLOT_6=''
            }
        elif [ "$goal" = dnssec ] && ! command -v dig >/dev/null 2>&1; then
            return 1
        fi
        # A failed DoH screen must not prevent independent DNSCrypt probes.
    fi
    count=0
    for id in "${SLOT_1:-}" "${SLOT_2:-}" "${SLOT_3:-}" "${SLOT_4:-}" "${SLOT_5:-}" "${SLOT_6:-}"; do
        [ -n "$id" ] || continue
        case "$id" in *[!A-Za-z0-9_-]*) return 1 ;; esac
        url=$(normalize_url "$(dns_url "$id")") || return 1
        case "$url" in https://*) ;; *) return 1 ;; esac
        case "$url" in *'|'*|*[![:graph:]]*) return 1 ;; esac
        ms=$(awk -F'|' -v id="$id" '$1==id && $5=="OK" && $4 ~ /^[0-9]+$/ {print $4; exit}' "${TEST_RESULTS:-/dev/null}" 2>/dev/null)
        case "$ms" in ''|*[!0-9]*) ms=2147483647;; esac
        priority=0
        if [ "$goal" = dnssec ]; then
            [ "$(awk -F'|' -v id="$id" '$1==id {print $2; exit}' "${TEST_RESULTS:-/dev/null}")" != privacy ] || priority=1
        fi
        printf '%s|%s|%s|%s\n' "$id" "$url" "$ms" "$priority" >> "$tmp" || return 1
        count=$((count + 1))
    done
    if command -v dnscrypt_catalog_snapshot >/dev/null 2>&1; then
        native_scope=$goal; case "$goal" in all) native_scope=native;; esac
        snapshot_rc=0
        DNS_MANAGER_PROFILE_PROGRESS=1 dnscrypt_catalog_snapshot "$native_scope" > "$tmp.native" || snapshot_rc=$?
        native_done=0
        native_total=$(wc -l < "$tmp.native" | tr -d ' ')
        if [ -n "${JOB_DIR:-}" ]; then
            if [ "$goal" = dnssec ]; then
                printf 'phase=Проверяю поддержку DNSSEC у кандидатов\nprogress_total=%s\nprogress_done=0\n' "$native_total" >> "$JOB_DIR/profile/state"
            else
                printf 'phase=Отбираю подходящие серверы профиля\nprogress_total=0\n' >> "$JOB_DIR/profile/state"
            fi
        fi
        if [ "$snapshot_rc" -ne 0 ]; then
            echo 'Не удалось проверить серверы DNSCrypt. Проверьте доступность службы и сети.' >&2
        fi
        while IFS='|' read -r native_id native_ms; do
            if [ "$goal" = dnssec ] && [ -n "${JOB_DIR:-}" ]; then
                printf 'progress_done=%s\n' "$native_done" >> "$JOB_DIR/profile/state"
                native_done=$((native_done + 1))
            fi
            case "$native_ms" in ''|*[!0-9]*) continue;; esac
            native_url=$(awk -F'|' -v id="$native_id" '$1==id {print $5; exit}' "${NATIVE_CATALOG:-$HELPERS/dns-manager-dnscrypt-catalog.conf}")
            priority=0
            if [ "$goal" = dnssec ]; then
                native_category=$(awk -F'|' -v id="$native_id" '$1==id {print $2; exit}' "${NATIVE_CATALOG:-$HELPERS/dns-manager-dnscrypt-catalog.conf}")
                case "$native_category" in clean|privacy) ;; *) continue;; esac
                [ "$native_category" != privacy ] || priority=1
                [ -n "$native_url" ] && dnscrypt_native_dnssec_probe "$native_url" || continue
            fi
            [ -n "$native_url" ] && printf '%s|%s|%s|%s\n' "$native_id" "$native_url" "$native_ms" "$priority" >> "$tmp"
        done < "$tmp.native"
        if [ "$goal" = dnssec ] && [ -n "${JOB_DIR:-}" ]; then
            printf 'progress_done=%s\n' "$native_done" >> "$JOB_DIR/profile/state"
        fi
        if [ "$snapshot_rc" -eq 0 ] && [ -s "$tmp.native" ] && ! awk -F'|' '$2 ~ /^[0-9]+$/ {found=1} END {exit !found}' "$tmp.native"; then
            echo 'Серверы DNSCrypt не ответили или проверка не завершилась. Проверьте доступ к сети и повторите.' >&2
        fi
        rm -f "$tmp.native"
    fi
    if [ ! -s "$tmp" ]; then
        if [ "${DNS_MANAGER_PROTOCOL:-mixed}:$goal" = native:bypass ]; then
            echo 'Не найдено доступных DNSCrypt-серверов для обхода геоблокировок. Проверьте сеть или выберите смешанный режим либо другой профиль.' >&2
        else
            echo 'Для выбранного профиля и протокола не найдено доступных серверов.' >&2
        fi
        return 1
    fi
    awk -F'|' '{printf "%d|%010.0f|%s\n", $4, $3, $0}' "$tmp" | LC_ALL=C sort | awk -F'|' 'NR<=6 {print $3 "|" $4}'
)
EOF_DNSCRYPT_ASSET_5
    cat > "$_dc_stage/dns-manager-dnscrypt-profile-apply.sh" <<'EOF_DNSCRYPT_ASSET_6'
#!/bin/sh
# Sourced by the DNSCrypt backend after the manager and selector are loaded.
# The caller owns the DNS Manager mutation lock and commits UI metadata only
# after this function succeeds. stdout is the applied catalog ID|URL list.
dnscrypt_apply_profile_pool() (
    local goal port bootstrap apply dnsmasq_apply records urls config init backup had_config dnsmasq_ready server found
    goal=${1:-}
    port=${2:-}
    bootstrap=${3:-}
    apply=${DNS_MANAGER_DNSCRYPT_POOL_APPLY:-/usr/lib/dns-manager-luci/dnscrypt/dns-manager-dnscrypt-pool-apply.sh}
    dnsmasq_apply=${DNS_MANAGER_DNSCRYPT_DNSMASQ_APPLY:-/usr/lib/dns-manager-luci/dnscrypt/dns-manager-dnscrypt-dnsmasq.sh}
    config=${DNS_MANAGER_DNSCRYPT_CONFIG:-/etc/dnscrypt-proxy2/dnscrypt-proxy.toml}
    init=${DNS_MANAGER_DNSCRYPT_INIT:-/etc/init.d/dnscrypt-proxy}
    [ -r "$apply" ] || { echo 'DNSCrypt pool apply helper is unavailable' >&2; return 1; }
    [ -r "$dnsmasq_apply" ] || { echo 'DNSCrypt dnsmasq helper is unavailable' >&2; return 1; }
    records=$(mktemp "${TMP_DIR:-/tmp}/dnscrypt-selected.XXXXXX") || return 1
    urls=$(mktemp "${TMP_DIR:-/tmp}/dnscrypt-urls.XXXXXX") || { rm -f "$records"; return 1; }
    backup=$(mktemp "$(dirname "$config")/.dnscrypt-previous.XXXXXX") || { rm -f "$records" "$urls"; return 1; }
    trap 'rm -f "$records" "$urls"; [ -z "$backup" ] || rm -f "$backup"' EXIT
    trap 'exit 1' HUP INT TERM
    if [ "${DNS_MANAGER_AUTO_CATALOG:-0}" != 1 ]; then
        dnscrypt_select_profile "$goal" > "$records" || return 1
        [ -s "$records" ] || return 1
    fi
    if [ -n "${JOB_DIR:-}" ]; then
        printf 'phase=Применяю выбранные серверы и проверяю DNS\nprogress_total=0\n' >> "$JOB_DIR/profile/state"
    fi
    if [ "${DNS_MANAGER_PROTOCOL:-mixed}" = native ]; then
        if awk -F'|' 'NF != 2 || $2 !~ /^sdns:\/\// {bad=1} END {exit !bad}' "$records"; then
            echo 'Удалите DoH-серверы из набора: выбран только DNSCrypt.' >&2
            return 1
        fi
    fi
    # Selector validates and bounds the records; pool helper independently
    # validates every URL and the bootstrap list before changing anything.
    cut -d '|' -f 2 "$records" > "$urls" || return 1
    had_config=0
    [ ! -L "$config" ] || return 1
    if [ -e "$config" ]; then
        [ -f "$config" ] && cp -p "$config" "$backup" || return 1
        had_config=1
    fi
    sh "$apply" "$port" "$bootstrap" < "$urls" || return 1
    dnsmasq_ready=0
    if [ "${DNS_MANAGER_KEEP_DNSMASQ:-0}" = 1 ] &&
       [ "$(uci -q get 'dhcp.@dnsmasq[0].noresolv')" = 1 ] && service dnsmasq running >/dev/null 2>&1; then
        found=0
        for server in $(uci -q get 'dhcp.@dnsmasq[0].server'); do
            case "$server" in
                "127.0.0.1#$port") found=1;;
                /*) ;;
                *) found=0; break;;
            esac
        done
        [ "$found" = 1 ] && dnsmasq_ready=1
    fi
    if [ "$dnsmasq_ready" != 1 ]; then
        echo "Запускаю dnsmasq; udhcpc может проверять наличие другого DHCP-сервера." >&2
    fi
    if [ "$dnsmasq_ready" != 1 ] && ! sh "$dnsmasq_apply" "$port"; then
        # The pool helper has already switched the proxy. Restore its previous
        # configuration so a failed dnsmasq update does not silently change
        # the DNS servers behind an existing profile.
        if [ "$had_config" = 1 ]; then
            if mv -f "$backup" "$config"; then
                backup=''
                "$init" restart >/dev/null 2>&1 || echo 'Failed to restart previous DNSCrypt pool' >&2
            else
                echo "Failed to restore DNSCrypt configuration; backup retained at $backup" >&2
                backup=''
            fi
        else
            # dnsmasq may still reference this listener if even its fallback
            # restart failed; keep the answering pool alive in that case.
            echo 'Previous DNSCrypt configuration absent; keeping the new listener running' >&2
        fi
        return 1
    fi
    cat "$records"
)
EOF_DNSCRYPT_ASSET_6
    cat > "$_dc_stage/dns-manager-dnscrypt-dnsmasq.sh" <<'EOF_DNSCRYPT_ASSET_7'
#!/bin/sh
# Configure the main dnsmasq instance for DNSCrypt or restore OpenWrt defaults.
set -e
mode=encrypted
case "${1:-}" in restore|clean) mode=stock; shift ;; esac
[ "$#" -eq 1 ] || exit 2
port=$1
case "$port" in ''|*[!0-9]*) exit 2;; esac
[ "$port" -gt 0 ] && [ "$port" -le 65535 ] || exit 2

restore_dns() {
    for option in noresolv localuse cachesize server; do
        uci -q delete "dhcp.@dnsmasq[0].$option" || :
    done
    uci commit dhcp
}

add_regional_servers() {
    [ "${DNS_MANAGER_IGNORE_REGIONAL:-0}" != 1 ] || return 0
    regional_mode=$(uci -q get dns-manager.global.dnscrypt_regional_mode || :)
    case "$regional_mode" in
        yandex) regional_ips='77.88.8.8 77.88.8.1' ;;
        isp) regional_ips=$(uci -q get dns-manager.global.dnscrypt_regional_ips || :)
             [ -n "$regional_ips" ] || return 1 ;;
        *) return 0 ;;
    esac
    for zone in ru su xn--p1ai by kz avito.st wbcontent.net wbstatic.net ozonusercontent.com ae-pic-a1.aliexpress-media.com yastatic.net; do
        for ip in $regional_ips; do
            uci add_list "dhcp.@dnsmasq[0].server=/$zone/$ip" || return 1
        done
    done
}

service dnsmasq stop
trap 'restore_dns || :; service dnsmasq start || :; exit 1' HUP INT TERM
if [ "$mode" = encrypted ]; then
    if ! {
        uci set 'dhcp.@dnsmasq[0].noresolv=1' &&
        uci set 'dhcp.@dnsmasq[0].localuse=1' &&
        uci set 'dhcp.@dnsmasq[0].cachesize=0' &&
        { uci -q delete 'dhcp.@dnsmasq[0].server' || :; } &&
        uci add_list "dhcp.@dnsmasq[0].server=127.0.0.1#$port" &&
        add_regional_servers &&
        uci commit dhcp && service dnsmasq start
    }; then
        restore_dns || :
        service dnsmasq start || :
        exit 1
    fi
else
    if ! restore_dns; then
        service dnsmasq start || :
        exit 1
    fi
    service dnsmasq start
fi
trap - HUP INT TERM
EOF_DNSCRYPT_ASSET_7
    cat > "$_dc_stage/dns-manager-engine-services.sh" <<'EOF_DNSCRYPT_ASSET_8'
#!/bin/sh
# Experimental service lifecycle helper; does not install packages or change DNS.
set -eu

initdir=${DNS_MANAGER_INIT_DIR:-/etc/init.d}
action=${1:-}
engine=${2:-}
case "$action:$engine" in
    quiesce:dnsproxy|start:dnsproxy|quiesce:https-dns-proxy|quiesce:dnscrypt-proxy2|start:https-dns-proxy|start:dnscrypt-proxy2) ;;
    *) printf '%s\n' 'Expected quiesce|start and https-dns-proxy|dnscrypt-proxy2' >&2; exit 2 ;;
esac

service_absent() {
    # A failed procd delete can mean either "already absent" or a real ubus
    # failure. Only accept the former after a successful, valid service list.
    _service_reply=$(ubus -t 5 call service list "{\"name\":\"$1\"}" 2>/dev/null) || return 2
    _service_root=$(jsonfilter -s "$_service_reply" -e '@' 2>/dev/null) || return 2
    case "$_service_root" in \{*\}) ;; *) return 2 ;; esac
    if jsonfilter -s "$_service_reply" -e "@['$1']" >/dev/null 2>&1; then
        return 1
    else
        _service_filter_rc=$?
        [ "$_service_filter_rc" -eq 1 ] || return 2
    fi
}

stop_disable() {
    script="$initdir/$1"
    if [ ! -x "$script" ]; then
        # A removed package can leave a procd instance alive until reboot.
        # Do not start a competing engine unless absence is confirmed.
        service_absent "$1" || { printf 'Service exists without init script: %s\n' "$1" >&2; return 1; }
        return 0
    fi
    # rc.common may run stop_service even when procd has no instance.
    # In https-dns-proxy this can restore old dnsmasq settings, so do not
    # call it a second time after the service has already stopped.
    _service_state=0
    service_absent "$1" || _service_state=$?
    case "$_service_state" in
        0) ;;
        1) if ! "$script" stop && ! service_absent "$1"; then
               printf 'Failed to stop %s\n' "$1" >&2; return 1
           fi ;;
        *) printf 'Cannot verify service state: %s\n' "$1" >&2; return 1 ;;
    esac
    "$script" disable || { printf 'Failed to disable %s\n' "$1" >&2; return 1; }
    # procd can keep the service registered briefly while its process exits.
    _stopped=0
    for _attempt in 1 2 3 4 5 6 7 8 9 10; do
        if service_absent "$1"; then _stopped=1; break; fi
        [ "$_attempt" -eq 10 ] || sleep 1
    done
    if [ "$_stopped" != 1 ]; then
        printf 'Service still registered or procd unavailable: %s\n' "$1" >&2
        return 1
    fi
    if "$script" enabled >/dev/null 2>&1; then
        printf 'Still enabled: %s\n' "$1" >&2
        return 1
    fi
}

if [ "$action" = quiesce ]; then
    # The package may auto-start its own service during installation.
    for service in https-dns-proxy dnscrypt-proxy dns-manager-dnscrypt dns-manager-dnsproxy; do
    if [ "$service" = dns-manager-dnsproxy ]; then
        [ -e "$initdir/$service" ] || continue
        grep -Fqx '# DNS_MANAGER_DNSPROXY_SERVICE=1' "$initdir/$service" || continue
    fi
        stop_disable "$service" || exit 1
    done
    exit 0
fi

case "$engine" in
    https-dns-proxy) target=https-dns-proxy ;;
    dnscrypt-proxy2) target=dnscrypt-proxy ;;
    dnsproxy) target=dns-manager-dnsproxy
        grep -Fqx '# DNS_MANAGER_DNSPROXY_SERVICE=1' "$initdir/$target" || exit 1 ;;
esac

# Never knowingly start a second manager while another service is enabled or
# running. The caller must have restored DNS and performed quiesce first.
for service in https-dns-proxy dnscrypt-proxy dns-manager-dnscrypt dns-manager-dnsproxy; do
    if [ "$service" = dns-manager-dnsproxy ]; then
        [ -e "$initdir/$service" ] || continue
        grep -Fqx '# DNS_MANAGER_DNSPROXY_SERVICE=1' "$initdir/$service" || continue
    fi
    [ "$service" = "$target" ] && continue
    script="$initdir/$service"
    if { [ -x "$script" ] && "$script" enabled >/dev/null 2>&1; } || ! service_absent "$service"; then
        printf 'Conflicting service is active or enabled: %s\n' "$service" >&2
        exit 1
    fi
done
script="$initdir/$target"
[ -x "$script" ] || { printf 'Missing service: %s\n' "$target" >&2; exit 1; }
# rc.common's procd start may not propagate start_service's failure. Validate
# the Manager-owned single-process configuration before enabling it at boot.
if [ "$engine" = https-dns-proxy ]; then
    # Keep packet interception disabled; dnsmasq integration may be managed
    # by the package for its default resolvers or by DNS Manager for profiles.
    force=$(uci -q get https-dns-proxy.config.force_dns 2>/dev/null) || force=''
    integration=$(uci -q get https-dns-proxy.config.dnsmasq_config_update 2>/dev/null) || integration=''
    if [ "$force" != 0 ] || { [ "$integration" != - ] && [ "$integration" != "*" ]; }; then
        printf 'Invalid HTTPS DNS Proxy integration or forced DNS setting\n' >&2
        exit 1
    fi
fi
if [ "$engine" = dnscrypt-proxy2 ]; then
    binary=${DNS_MANAGER_DNSCRYPT_BIN:-/usr/sbin/dnscrypt-proxy}
    config=${DNS_MANAGER_DNSCRYPT_CONFIG:-/etc/dnscrypt-proxy2/dnscrypt-proxy.toml}
    [ -x "$binary" ] && [ -f "$config" ] && "$binary" -config "$config" -check >/dev/null 2>&1 || {
        printf 'Invalid dnscrypt-proxy2 configuration\n' >&2
        exit 1
    }
fi
"$script" enable || { printf 'Failed to enable %s\n' "$target" >&2; exit 1; }
if ! "$script" start; then
    "$script" disable >/dev/null 2>&1 || true
    printf 'Failed to start %s\n' "$target" >&2
    exit 1
fi
# rc.common may report a successful start even if no procd instance was
# registered. Do not tell the caller it is safe to point dnsmasq at it then.
for attempt in 1 2 3; do
    if "$script" running >/dev/null 2>&1; then exit 0; fi
    [ "$attempt" -eq 3 ] || sleep 1
done
"$script" stop >/dev/null 2>&1 || true
"$script" disable >/dev/null 2>&1 || true
printf 'Service did not become ready: %s\n' "$target" >&2
exit 1
EOF_DNSCRYPT_ASSET_8
    fetch_installer_source "$_dc_stage/backend-dnscrypt.sh" "$SOURCE_BASE/libexec/backend-dnscrypt.sh" || { err "Не удалось скачать backend DNSCrypt из выбранного источника."; return 1; }
    [ "$(sha256sum "$_dc_stage/backend-dnscrypt.sh" | cut -d' ' -f1)" = "2f80b562e5f54d9918a808e987c23ee40864525d647a4e0e27b4221985106fc9" ] || { err "Файл backend DNSCrypt не прошёл проверку."; return 1; }
    cat > "$_dc_stage/dns-manager-device-detach.sh" <<'EOF_DNSCRYPT_ASSET_10'
#!/bin/sh
# Detach the Manager-owned per-device redirect before stopping its listeners.
# Caller serializes Manager mutations. This script does not touch Steer rules.
set -e
guard=${DNS_MANAGER_UCI_GUARD:-/usr/lib/dns-manager-luci/cache/uci-read-guard.sh}
device_init=${DNS_MANAGER_DEVICE_INIT:-/etc/init.d/dns-manager-device-dns}
firewall_init=${DNS_MANAGER_FIREWALL_INIT:-/etc/init.d/firewall}
assignments=${DNS_MANAGER_DEVICE_ASSIGNMENTS:-/etc/dns-manager/config/device-dns.conf}
default_assignments=${DNS_MANAGER_DEVICE_DEFAULT_ASSIGNMENTS:-/etc/dns-manager/config/device-dns-default.conf}
nft_file=${DNS_MANAGER_DEVICE_NFT:-/etc/dns-manager/device-dns/redirects.nft}
legacy_nft=${DNS_MANAGER_DEVICE_LEGACY_NFT:-/etc/nftables.d/90-dns-manager-device-dns.nft}
name=dns_manager_device_dns
sid=''
cleanup() {
    [ -z "$sid" ] || ubus call session destroy "{\"ubus_rpc_session\":\"$sid\"}" >/dev/null 2>&1 || :
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
[ -r "$guard" ] && [ -x "$firewall_init" ] || { echo 'Firewall guard or service missing' >&2; exit 1; }
sh "$guard" firewall /bin/true || { echo 'Pending firewall changes' >&2; exit 1; }
sid=$(ubus call session create '{"timeout":60}' | jsonfilter -e '@.ubus_rpc_session') || exit 1
case "$sid" in ''|*[!0-9a-f]*) exit 1;; esac
[ "${#sid}" -eq 32 ] || exit 1
ubus call session grant "{\"ubus_rpc_session\":\"$sid\",\"scope\":\"uci\",\"objects\":[[\"firewall\",\"read\"],[\"firewall\",\"write\"]]}" >/dev/null
reply=$(ubus call uci get "{\"ubus_rpc_session\":\"$sid\",\"config\":\"firewall\"}") || exit 1
. /usr/share/libubox/jshn.sh
json_load "$reply" || exit 1
json_select values || exit 1
changed=0
if json_select "$name" 2>/dev/null; then
    json_get_var type '.type'
    json_get_var include_type type
    json_get_var include_path path
    json_get_var position position
    json_get_var chain chain
    [ "$type" = include ] && [ "$include_type" = nftables ] &&
    [ "$include_path" = "$nft_file" ] && [ "$position" = chain-pre ] &&
    { [ "$chain" = dstnat ] || [ "$chain" = dstnat_lan ]; } || { echo 'Unrelated firewall include with Manager name' >&2; exit 1; }
    ubus call uci delete "{\"ubus_rpc_session\":\"$sid\",\"config\":\"firewall\",\"section\":\"$name\"}" >/dev/null
    ubus call uci commit "{\"ubus_rpc_session\":\"$sid\",\"config\":\"firewall\"}" >/dev/null
    changed=1
fi
ubus call session destroy "{\"ubus_rpc_session\":\"$sid\"}" >/dev/null || exit 1
sid=''
# Reload while listeners are still alive. If reload fails, do not stop them.
if [ "$changed" = 1 ] || [ -x "$device_init" ]; then
    sh "$guard" firewall "$firewall_init" reload || { echo 'Firewall reload failed; listeners retained' >&2; exit 1; }
fi
service_absent() {
    _reply=$(ubus -t 5 call service list '{"name":"dns-manager-device-dns"}') || return 1
    _root=$(jsonfilter -s "$_reply" -e '@') || return 1
    case "$_root" in \{*\}) ;; *) return 1;; esac
    if jsonfilter -s "$_reply" -e "@['dns-manager-device-dns']" >/dev/null 2>&1; then
        return 1
    else
        [ "$?" -eq 1 ]
    fi
}
if [ -x "$device_init" ]; then
    # stop_service itself reloads firewall. Holding the read guard prevents it
    # from consuming or committing another process's staged firewall changes.
    if ! service_absent && ! sh "$guard" firewall /bin/sh -c '
        if uci -q get firewall.dns_manager_device_dns >/dev/null 2>&1; then exit 1; fi
        "$1" stop
    ' sh "$device_init"; then
        sh "$guard" firewall /bin/sh -c '
            if uci -q get firewall.dns_manager_device_dns >/dev/null 2>&1; then exit 1; fi
        ' && service_absent || { echo 'Device DNS stop failed' >&2; exit 1; }
    fi
    "$device_init" disable || { echo 'Device DNS autostart disable failed' >&2; exit 1; }
    if ! service_absent || "$device_init" enabled >/dev/null 2>&1; then
        echo 'Device DNS remains running or enabled' >&2; exit 1
    fi
else
    service_absent || { echo 'Device DNS service exists without an init script' >&2; exit 1; }
fi
rm -f "$assignments" "$default_assignments" "$nft_file" "$legacy_nft"
EOF_DNSCRYPT_ASSET_10
    cat > "$_dc_stage/dns-manager-engine-switch.sh" <<'EOF_DNSCRYPT_ASSET_11'
#!/bin/sh
# Background engine switch. This script is intended to run under procd.
# The existing DNS Manager mutation lock serializes changes with profile jobs.
set -e
target=${1:-}
mode=${2:-verify}
case "$mode" in verify|setup) ;; *) exit 2;; esac
case "$target" in dnsproxy) [ "$mode" = verify ] || exit 2;; https-dns-proxy|dnscrypt-proxy2) ;; *) exit 2;; esac
manager=${DNS_MANAGER_MANAGER:-/usr/bin/dns-manager}
helpers=${DNS_MANAGER_DNSCRYPT_HELPERS:-/usr/lib/dns-manager-luci/dnscrypt}
runtime=${DNS_MANAGER_DNSCRYPT_RUNTIME_DIR:-/var/run/dns-manager-luci}
config_dir=${DNS_MANAGER_DNSCRYPT_CONFIG_DIR:-/etc/dns-manager/config}
job_dir=${DNS_MANAGER_DNSCRYPT_JOB_DIR:-$runtime/jobs}/engine
init_dir=${DNS_MANAGER_INIT_DIR:-/etc/init.d}
engine_file=${DNS_MANAGER_DNSCRYPT_ENGINE_FILE:-$config_dir/dnscrypt-engine}
mkdir -p "$job_dir" "$runtime" "$config_dir"
exec >>"$job_dir/output" 2>&1 </dev/null
printf 'pid=%s\n' "$$" >> "$job_dir/state"
token=$(awk '{print $22}' "/proc/$$/stat" 2>/dev/null || true)
[ -z "$token" ] || printf 'pid_start=%s\n' "$token" >> "$job_dir/state"
dp_reapply=0
locked=0
changed=0
success=0
install_error=''
snapshot=''
switch_new_init=''
switch_reason='Не удалось завершить настройку DNS-движка.'
switch_outcome=''
switch_log() {
    logger -t dns-manager -- "$1" 2>/dev/null || true
}
switch_pending_check() {
    for config_package in firewall https-dns-proxy dhcp dns-manager; do
        pending=$(uci -q changes "$config_package" 2>/dev/null) || pending=''
        [ -z "$pending" ] || { switch_reason="Есть несохранённые изменения UCI: $config_package"; return 1; }
    done
}
switch_snapshot() {
    snapshot=$(mktemp -d "$runtime/engine-rollback.XXXXXX") || return 1
    : > "$snapshot/manifest" || return 1
    : > "$snapshot/services" || return 1
    local f seq=0 present service enabled running
    for f in "$config_dir/dnsproxy.pool" "$init_dir/dns-manager-dnsproxy" /etc/config/dhcp /etc/config/firewall /etc/config/https-dns-proxy /etc/config/dns-manager \
        "${CONFIG_FILE:-$config_dir/manager.conf}" "${OWNERSHIP:-$config_dir/ownership.conf}" "$engine_file" \
        "$config_dir/dnscrypt-profile.state" "$config_dir/device-dns.conf" "$config_dir/device-dns-default.conf" \
        "$config_dir/dns-custom-catalog.conf" /etc/dns-manager/device-dns/redirects.nft \
        /etc/nftables.d/90-dns-manager-device-dns.nft /etc/dnsmasq.d/91-dns-manager-browser.conf \
        "${DNS_MANAGER_DNSCRYPT_CONFIG:-/etc/dnscrypt-proxy2/dnscrypt-proxy.toml}" \
        "$init_dir/dnscrypt-proxy" "$init_dir/https-dns-proxy" "${WATCHDOG_SERVICE_PATH:-$init_dir/dns-watchdog}" \
        "${WATCHDOG_LEGACY_DAEMON_PATH:-/usr/bin/dns-manager-watchdog}" /etc/crontabs/root \
        /var/run/dns-manager-watchdog.json; do
        seq=$((seq+1)); present=0
        if [ -f "$f" ] || [ -L "$f" ]; then
            cp -pP "$f" "$snapshot/$seq" || return 1
            present=1
        elif [ -e "$f" ]; then
            return 1
        fi
        printf '%s|%s|%s\n' "$f" "$seq" "$present" >> "$snapshot/manifest" || return 1
    done
    for service in https-dns-proxy dnscrypt-proxy dns-manager-dnscrypt dns-manager-device-dns \
        dns-watchdog dns-manager-watchdog dns-manager-regional dns-manager-dnsproxy; do
        if [ "$service" = dns-manager-dnsproxy ]; then
            grep -Fqx '# DNS_MANAGER_DNSPROXY_SERVICE=1' "$init_dir/$service" 2>/dev/null || continue
        fi
        enabled=0; running=0
        if [ -x "$init_dir/$service" ]; then
            "$init_dir/$service" enabled >/dev/null 2>&1 && enabled=1
            "$init_dir/$service" running >/dev/null 2>&1 && running=1
        fi
        printf '%s|%s|%s\n' "$service" "$enabled" "$running" >> "$snapshot/services" || return 1
    done
}
switch_restore_file() {
    local f="$1" seq="$2" present="$3" staged
    if [ "$present" = 0 ]; then
        [ "$f" = "$switch_new_init" ] && return 0
        rm -f "$f"; return
    fi
    mkdir -p "${f%/*}" || return 1
    staged=$(mktemp "${f}.engine-restore.XXXXXX") || return 1
    rm -f "$staged"
    if cp -pP "$snapshot/$seq" "$staged" && mv -f "$staged" "$f"; then return 0; fi
    rm -f "$staged"
    return 1
}
switch_restore_previous() {
    local f seq present service enabled running rc=0 dhcp_seq='' dhcp_present=0
    if [ "$dp_reapply" = 1 ]; then
        # A pool edit never touches firewall, DHCP, the old engine, or device rules.
        "$dp_init" stop >/dev/null 2>&1 || :
        while IFS='|' read -r f seq present; do
            case "$f" in "$dp_pool"|"$dp_init") switch_restore_file "$f" "$seq" "$present" || rc=1;; esac
        done < "$snapshot/manifest"
        "$dp_init" enable >/dev/null 2>&1 && "$dp_init" start >/dev/null 2>&1 &&
            dp_ready 15353 && dp_query 53 example.com +notcp || rc=1
        return "$rc"
    fi
    sh "$helpers/dns-manager-engine-services.sh" quiesce "$target" || rc=1
    # Keep any uncommitted LuCI edits intact. Do not silently commit/revert them.
    switch_pending_check || rc=1
    while IFS='|' read -r f seq present; do
        switch_restore_file "$f" "$seq" "$present" || rc=1
        if [ "$f" = /etc/config/dhcp ]; then dhcp_seq=$seq; dhcp_present=$present; fi
    done < "$snapshot/manifest"
    while IFS='|' read -r service enabled running; do
        [ -x "$init_dir/$service" ] || continue
        if [ "$enabled" = 1 ]; then "$init_dir/$service" enable >/dev/null 2>&1 || rc=1
        else "$init_dir/$service" disable >/dev/null 2>&1 || rc=1; fi
        if [ "$running" = 1 ]; then "$init_dir/$service" start >/dev/null 2>&1 || rc=1; fi
    done < "$snapshot/services"
    # The stock DoH init script may update the dnsmasq UCI settings during start.
    [ -n "$dhcp_seq" ] && switch_restore_file /etc/config/dhcp "$dhcp_seq" "$dhcp_present" || rc=1
    "$init_dir/firewall" reload >/dev/null 2>&1 || rc=1
    "$init_dir/dnsmasq" restart >/dev/null 2>&1 || rc=1
    [ ! -x "$init_dir/cron" ] || "$init_dir/cron" reload >/dev/null 2>&1 || rc=1
    local_dns_query_ok 53 example.com || rc=1
    return "$rc"
}
cleanup() {
    trap - EXIT HUP INT TERM
    if [ "$target" = dnsproxy ]; then
        if command -v dp_clean >/dev/null; then dp_clean; else rm -f "$job_dir/dnsproxy.request"; fi
    fi
    if [ "$success" != 1 ]; then
        [ -z "$install_error" ] || switch_reason="$install_error"
        echo "$switch_reason"
        if [ "$changed" = 1 ]; then
            if switch_restore_previous; then
                switch_outcome='Прежние настройки DNS восстановлены, роутер отвечает.'
            else
                switch_outcome='Не удалось подтвердить восстановление прежнего DNS. Проверьте состояние роутера.'
            fi
            echo "$switch_outcome"
        fi
        switch_log "Ошибка переключения на $target. $switch_reason $switch_outcome"
        printf 'result=fail\nstatus=failed\n' >> "$job_dir/state"
    else
        switch_log "Движок $target выбран. $switch_outcome"
        printf 'result=ok\nstatus=done\n' >> "$job_dir/state"
    fi
    printf 'finished=%s\n' "$(date +%s)" >> "$job_dir/state"
    [ -z "$snapshot" ] || rm -rf "$snapshot"
    [ "$locked" != 1 ] || release_mutation_lock
    if [ "$success" = 1 ]; then printf '__DONE__ 0\n'; else printf '__DONE__ 1\n'; fi
}
switch_probe_upstreams() (
    if ! command -v curl >/dev/null 2>&1 ||
       { ! command -v hexdump >/dev/null 2>&1 && ! command -v od >/dev/null 2>&1; }; then
        echo 'Предварительный тест DoH недоступен. Ответы нового движка будут проверены после запуска.'
        return 0
    fi
    d=$(mktemp -d "$runtime/engine-probe.XXXXXX") || return 1
    trap 'rm -rf "$d"' EXIT
    trap 'exit 1' HUP INT TERM
    printf '\022\064\001\000\000\001\000\000\000\000\000\000\007example\003com\000\000\001\000\001' > "$d/query" || return 1
    for url in https://cloudflare-dns.com/dns-query https://dns.google/dns-query; do
        curl -q --noproxy '*' -fsS --connect-timeout 2 --max-time 4 --max-filesize 65535 \
            -H 'Content-Type: application/dns-message' -H 'Accept: application/dns-message' \
            --data-binary "@$d/query" -o "$d/answer" "$url" 2>/dev/null || continue
        if command -v hexdump >/dev/null 2>&1; then
            header=$(hexdump -v -n 12 -e '12/1 "%u "' "$d/answer" 2>/dev/null) || continue
        else
            header=$(od -An -v -tu1 -N12 "$d/answer" 2>/dev/null) || continue
        fi
        set -- $header
        [ "$#" = 12 ] || continue
        [ "$1" = 18 ] && [ "$2" = 52 ] && [ $(($3 & 128)) -ne 0 ] && \
            [ $(($4 & 15)) -eq 0 ] && [ $(($7 + $8)) -gt 0 ] && return 0
    done
    return 1
)
verify_engine_dns_path() {
    # Two configured default HDP listeners provide redundancy; require one
    # actual upstream response as well as an answer on the router's DNS port.
    if [ "$1" = https-dns-proxy ]; then
        if ! local_dns_query_ok "$2" example.com && ! local_dns_query_ok "$3" example.com; then
            echo 'Ни один настроенный HTTPS DNS Proxy не ответил на контрольный DNS-запрос.'
            return 1
        fi
    fi
    local_dns_query_ok 53 example.com || {
        echo 'После переключения DNS роутера на 127.0.0.1:53 не отвечает.'
        return 1
    }
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
src=$(mktemp "$runtime/engine-manager.XXXXXX") || exit 1
if ! sed '/^case "${1:-}" in$/,$d' "$manager" > "$src"; then rm -f "$src"; exit 1; fi
source_rc=0
. "$src" || source_rc=$?
# The manager installs its own traps when sourced; keep the switch cleanup.
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
rm -f "$src"
[ "$source_rc" -eq 0 ] || exit 1
preflight_readonly >/dev/null 2>&1 && init_dirs >/dev/null 2>&1 && load_config >/dev/null 2>&1 || exit 1
command -v local_dns_query_ok >/dev/null 2>&1 || { echo 'DNS Manager не может проверить ответ локального DNS.'; exit 1; }
acquire_mutation_lock || { switch_reason='Другая операция DNS Manager уже выполняется.'; exit 1; }
locked=1
if [ "$target" = dnsproxy ]; then
    package=dnsproxy; executable=/usr/bin/dnsproxy
    . "$helpers/dns-manager-dnsproxy.sh" || exit 1
    switch_pending_check || exit 1
    dp_preflight || exit 1
    if [ "$(cat "$engine_file" 2>/dev/null || :)" = dnsproxy ]; then dp_reapply=1; fi
elif [ "$target" = dnscrypt-proxy2 ]; then
    package=dnscrypt-proxy2; executable=${DNS_MANAGER_DNSCRYPT_BIN:-/usr/sbin/dnscrypt-proxy}
else
    package=https-dns-proxy; executable=${DNS_MANAGER_HDP_BIN:-/usr/sbin/https-dns-proxy}
fi
# Check for an upstream route before clearing the current DNS configuration.
if [ ! -x "$executable" ]; then
    printf 'phase=Проверка подключения к сети…\n' >> "$job_dir/state"
    if ! ip -4 route get 8.8.8.8 >/dev/null 2>&1 && ! ip -6 route get 2606:4700:4700::1111 >/dev/null 2>&1; then
        switch_reason='Нет подключения к интернету для загрузки пакета: отсутствует маршрут.'
        exit 1
    fi
fi
# Refuse a global commit when another interface has staged changes.
switch_pending_check || exit 1
if [ "$mode" = verify ] && [ "$target" = https-dns-proxy ]; then
    printf 'phase=Проверяю доступность серверов до переключения…\n' >> "$job_dir/state"
    switch_probe_upstreams || {
        switch_reason='Ни один сервер нового движка не ответил на тестовый DoH-запрос. Текущий DNS не менялся.'
        exit 1
    }
fi
switch_snapshot || { switch_reason='Не удалось сохранить прежние настройки. Текущий DNS не менялся.'; exit 1; }
changed=1
# Download DNSCrypt while the current DNS path is still available. Resetting
# dnsmasq first can remove the only resolver able to reach package feeds.
if [ "$target" = dnscrypt-proxy2 ] && [ ! -x "$executable" ]; then
    echo "Устанавливаю $package до сброса текущего DNS."
    package_was_missing=0
    if ! package_is_installed "$package"; then
        package_was_missing=1
        case "$target" in dnscrypt-proxy2) switch_new_init="$init_dir/dnscrypt-proxy";; *) switch_new_init="$init_dir/https-dns-proxy";; esac
    fi
    printf 'phase=Загрузка и установка пакета…\n' >> "$job_dir/state"
    if [ "$PKG_MGR" = apk ]; then
        apk add "$package" || { printf 'phase=Обновление списка пакетов…\n' >> "$job_dir/state"; apk update && apk add "$package"; } || install_error="Не удалось установить пакет $package. Текущие настройки DNS сохранены; проверьте интернет и репозитории."
    elif [ "$PKG_MGR" = opkg ]; then
        opkg install "$package" || { printf 'phase=Обновление списка пакетов…\n' >> "$job_dir/state"; opkg update && opkg install "$package"; } || install_error="Не удалось установить пакет $package. Текущие настройки DNS сохранены; проверьте интернет и репозитории."
    else
        install_error='Менеджер пакетов не найден.'
    fi
    [ -z "$install_error" ] || exit 1
    [ -x "$executable" ] || { install_error="Пакет $package установлен, но исполняемый файл не найден."; exit 1; }
    if [ "$package_was_missing" = 1 ]; then
        touch "$PACKAGE_OWNERSHIP" && { grep -Fqx -- "$package" "$PACKAGE_OWNERSHIP" || printf '%s\n' "$package" >> "$PACKAGE_OWNERSHIP"; } || echo 'Не удалось записать установленный пакет.'
    fi
    # Package installation may enable or start its own service.
    if [ -x "$init_dir/dnscrypt-proxy" ]; then
        "$init_dir/dnscrypt-proxy" disable || exit 1
        if "$init_dir/dnscrypt-proxy" running >/dev/null 2>&1; then
            "$init_dir/dnscrypt-proxy" stop || exit 1
        fi
    fi
fi
if [ "$mode" = verify ] && [ "$target" = dnscrypt-proxy2 ]; then
    printf 'phase=Проверяю подпись официального каталога DNSCrypt…\n' >> "$job_dir/state"
    if ! DNS_MANAGER_DNSCRYPT_BIN="$executable" DNS_MANAGER_SOURCE_CACHE="$config_dir/dnscrypt-sources" \
        sh "$helpers/dns-manager-dnscrypt-source.sh" >/dev/null; then
        switch_reason='Не удалось загрузить и проверить подпись официального каталога DNSCrypt.'
        exit 1
    fi
fi
if [ "$target" = dnscrypt-proxy2 ] && [ "$(uci -q get dns-manager.global.hdp_query_log 2>/dev/null || :)" = 1 ]; then
    sh /usr/lib/dns-manager-luci/backend.sh hdp_query_cleanup || { echo 'Не удалось выключить журнал запросов dnsmasq.'; exit 1; }
fi
if [ "$dp_reapply" = 1 ]; then
    "$dp_init" stop || exit 1
    for wait_i in 1 2 3 4 5; do
        [ -n "$(dp_pid || :)" ] || break
        sleep 1
    done
    [ -z "$(dp_pid || :)" ] || exit 1
else
. "$helpers/dns-manager-watchdog-common.sh" || exit 1
dns_manager_stop_watchdog || { echo 'Не удалось остановить DNS Watchdog.'; exit 1; }
# Old failure counts and candidate history must not survive a clean engine switch.
rm -f /var/run/dns-manager-watchdog.json || exit 1
WATCHDOG_ENABLED=0; WATCHDOG_AUTOREPLACE=0
save_config || exit 1
printf 'phase=Сброс настроек DNS…\n' >> "$job_dir/state"
echo 'Удаляю привязки устройств.'
sh "$helpers/dns-manager-device-detach.sh" || exit 1
rollback_firewall_targeted || exit 1
echo 'Останавливаю DNS-службы.'
sh "$helpers/dns-manager-engine-services.sh" quiesce "$target" || exit 1
UNINSTALL_DEFER_PROXY_RESTART=1
rollback_hdp_targeted || exit 1
unset UNINSTALL_DEFER_PROXY_RESTART
if [ "$target" != dnsproxy ]; then
    echo 'Восстанавливаю стандартный DNS.'
    sh "$helpers/dns-manager-dnscrypt-dnsmasq.sh" clean 5053 || exit 1
fi
SLOT_1_DOMAINS=''; SLOT_2_DOMAINS=''; SLOT_3_DOMAINS=''; SLOT_4_DOMAINS=''; SLOT_5_DOMAINS=''; SLOT_6_DOMAINS=''
REGIONAL_SAVED_ID=''; FORCE_DOH=0; BLOCK_EXTERNAL_DNS=0
clear_dns_core_runtime_state || exit 1
# Completed profile jobs belong to the old engine after the DNS reset.
rm -f "$(dirname "$job_dir")/profile/state" "$(dirname "$job_dir")/profile/output" || exit 1
rm -f "$config_dir/dnscrypt-profile.state" || exit 1
fi
if [ "$target" = dnsproxy ] && [ ! -x "$executable" ]; then exit 1; fi
if [ ! -x "$executable" ]; then
    echo "Устанавливаю $package."
    if [ "$target" = https-dns-proxy ]; then
        # Package installation can start the service immediately. Prevent its
        # default forced DNS/firewall integration from racing with Steer.
        hdp_config=${DNS_MANAGER_HDP_CONFIG_FILE:-/etc/config/https-dns-proxy}
        [ -f "$hdp_config" ] || : > "$hdp_config"
        uci -q get https-dns-proxy.config >/dev/null 2>&1 || uci set https-dns-proxy.config=main
        uci set https-dns-proxy.config.force_dns=0
        uci set https-dns-proxy.config.dnsmasq_config_update=-
        uci commit https-dns-proxy
    fi
    package_was_missing=0
    if ! package_is_installed "$package"; then
        package_was_missing=1
        case "$target" in dnscrypt-proxy2) switch_new_init="$init_dir/dnscrypt-proxy";; *) switch_new_init="$init_dir/https-dns-proxy";; esac
    fi
    # Try existing package indexes first; refresh only if installation fails.
    printf 'phase=Загрузка и установка пакета…\n' >> "$job_dir/state"
    if [ "$PKG_MGR" = apk ]; then
        apk add "$package" || { printf 'phase=Обновление списка пакетов…\n' >> "$job_dir/state"; apk update && { printf 'phase=Загрузка и установка пакета…\n' >> "$job_dir/state"; apk add "$package"; }; } || install_error="Не удалось установить пакет $package. Проверьте интернет и репозитории."
    elif [ "$PKG_MGR" = opkg ]; then
        opkg install "$package" || { printf 'phase=Обновление списка пакетов…\n' >> "$job_dir/state"; opkg update && { printf 'phase=Загрузка и установка пакета…\n' >> "$job_dir/state"; opkg install "$package"; }; } || install_error="Не удалось установить пакет $package. Проверьте интернет и репозитории."
    else
        install_error='Менеджер пакетов не найден.'
    fi
    [ -z "$install_error" ] || exit 1
    if [ "$package_was_missing" = 1 ]; then
        touch "$PACKAGE_OWNERSHIP" && { grep -Fqx -- "$package" "$PACKAGE_OWNERSHIP" || printf '%s\n' "$package" >> "$PACKAGE_OWNERSHIP"; } || echo 'Не удалось записать установленный пакет.'
    fi
    sh "$helpers/dns-manager-engine-services.sh" quiesce "$target" || exit 1
fi
printf 'phase=Запуск службы и настройка DNS…\n' >> "$job_dir/state"
if [ "$target" = dnscrypt-proxy2 ]; then
    # Package installation may replace the init script; install our boot guard afterwards.
    [ -r "$helpers/dns-manager-dnscrypt.init" ] || exit 1
    cp "$helpers/dns-manager-dnscrypt.init" "$init_dir/dnscrypt-proxy.new" || exit 1
    chmod 0755 "$init_dir/dnscrypt-proxy.new" && mv -f "$init_dir/dnscrypt-proxy.new" "$init_dir/dnscrypt-proxy" || exit 1
fi
if [ "$mode" = setup ]; then
    switch_outcome='Движок выбран для настройки. Пока работает обычный DNS без шифрования.'
elif [ "$target" = dnsproxy ]; then
    dp_start || exit 1
elif [ "$target" = dnscrypt-proxy2 ]; then
    echo 'Запускаю DNSCrypt и проверяю DNS.'
    bootstrap=$(printf '%s' "$BOOTSTRAP_DNS" | tr ',' '\n' | awk 'NF {if(n++) printf ","; printf "%s", $0; if(n==3) exit}')
    printf 'phase=Подбираю серверы из официального каталога DNSCrypt…\n' >> "$job_dir/state"
    if ! DNS_MANAGER_PROTOCOL=mixed DNS_MANAGER_LB_STRATEGY=wp2 DNS_MANAGER_AUTO_CATALOG=1 \
        DNS_MANAGER_SOURCE_CACHE="$config_dir/dnscrypt-sources" \
        sh "$helpers/dns-manager-dnscrypt-pool-apply.sh" 5053 "$bootstrap" </dev/null; then
        switch_reason='Автоподбор не смог получить ответ DNS из официального каталога.'
        exit 1
    fi
    "$init_dir/dnscrypt-proxy" enable || exit 1
    DNS_MANAGER_IGNORE_REGIONAL=1 sh "$helpers/dns-manager-dnscrypt-dnsmasq.sh" 5053 || exit 1
    state_tmp=$(mktemp "$config_dir/.dnscrypt-state.XXXXXX") || exit 1
    if ! { printf '%s\n' 'profile=auto' 'protocol=mixed' 'strategy=wp2' 'auto_catalog=1' > "$state_tmp" && chmod 600 "$state_tmp" && mv -f "$state_tmp" "$config_dir/dnscrypt-profile.state"; }; then
        rm -f "$state_tmp"; exit 1
    fi
else
    echo 'Настраиваю HTTPS DNS Proxy.'
    restore_hdp_package_defaults || exit 1
    uci set https-dns-proxy.config.force_dns=0 || exit 1
    uci set 'https-dns-proxy.config.dnsmasq_config_update=*' || exit 1
    bootstrap=$(printf '%s' "$BOOTSTRAP_DNS" | tr ',' '\n' | awk 'NF {if(n++) printf ","; printf "%s", $0; if(n==6) exit}')
    if [ -n "$bootstrap" ]; then
        for instance in 0 1; do
            uci set "https-dns-proxy.@https-dns-proxy[$instance].bootstrap_dns=$bootstrap" || exit 1
        done
    fi
    uci commit https-dns-proxy || exit 1
    sh "$helpers/dns-manager-engine-services.sh" start https-dns-proxy || exit 1
    [ "$(uci -q get 'dhcp.@dnsmasq[0].noresolv')" = 1 ] || exit 1
    port1=$(uci -q get 'https-dns-proxy.@https-dns-proxy[0].listen_port') || exit 1
    port2=$(uci -q get 'https-dns-proxy.@https-dns-proxy[1].listen_port') || exit 1
    for port in "$port1" "$port2"; do
        case "$port" in ''|*[!0-9]*) exit 1 ;; esac
        case " $(uci -q get 'dhcp.@dnsmasq[0].server') " in *" 127.0.0.1#$port "*) ;; *) exit 1 ;; esac
    done
fi
printf 'phase=Проверка DNS-ответов после запуска…\n' >> "$job_dir/state"
if [ "$mode" = setup ]; then
    local_dns_query_ok 53 example.com || { switch_reason='Обычный DNS не ответил; выбор не применён.'; exit 1; }
else
    verify_engine_dns_path "$target" "${port1:-}" "${port2:-}" || {
        switch_reason='Новый движок запущен, но не прошёл контрольный DNS-запрос.'
        exit 1
    }
fi
if [ "$dp_reapply" = 1 ]; then
    switch_outcome='Набор dnsproxy применён. DNS роутера отвечает.'
    echo "$switch_outcome"
    success=1
    exit 0
fi
# Persist the selection in UCI as well as the existing dispatch marker. Refuse
# to commit somebody else's pending changes to this package.
engine_uci=${DNS_MANAGER_ENGINE_UCI_CONFIG:-/etc/config/dns-manager}
if [ ! -f "$engine_uci" ]; then (umask 077; : > "$engine_uci") || exit 1; fi
pending=$(uci -q changes dns-manager 2>/dev/null || true)
[ -z "$pending" ] || { echo 'Есть несохранённые изменения UCI: dns-manager'; exit 1; }
uci -q get dns-manager.global >/dev/null 2>&1 || uci set dns-manager.global=manager
uci -q delete dns-manager.global.dnscrypt_regional_mode || :
uci -q delete dns-manager.global.dnscrypt_regional_ips || :
uci set "dns-manager.global.active_engine=$target" || exit 1
uci commit dns-manager || exit 1
tmp=$(mktemp "$config_dir/.dnscrypt-engine.XXXXXX") || exit 1
printf '%s\n' "$target" > "$tmp" && chmod 600 "$tmp" && mv -f "$tmp" "$engine_file" || { rm -f "$tmp"; exit 1; }
[ ! -x "$init_dir/dns-manager-regional" ] || "$init_dir/dns-manager-regional" restart >/dev/null 2>&1 || :
if [ -f /etc/dnsmasq.d/91-dns-manager-browser.conf ] && [ "$(sed -n '1p' /etc/dnsmasq.d/91-dns-manager-browser.conf 2>/dev/null)" = '# DNS Manager browser DNS hints' ]; then
    set_browser_dns_hint 1 || echo 'Не удалось восстановить подсказку браузерам; проверьте её в LuCI.'
fi
if [ "$target" = dnscrypt-proxy2 ]; then
    rm -f "$runtime/native-catalog-update.pid"
    printf 'running\n' > "$runtime/native-catalog-update.status"
    (
        if sh "$helpers/dns-manager-dnscrypt-catalog-update.sh" > /tmp/dns-manager-native-catalog.log 2>&1 < /dev/null; then
            printf 'ok\n' > "$runtime/native-catalog-update.status"
        else
            printf 'fail\n' > "$runtime/native-catalog-update.status"
        fi
    ) &
    printf '%s\n' "$!" > "$runtime/native-catalog-update.pid"
fi
if [ "$mode" = setup ]; then
    printf 'phase=Движок выбран для настройки. Пока работает обычный DNS без шифрования.\n' >> "$job_dir/state"
    echo "$switch_outcome"
else
    switch_outcome='Контрольный DNS-запрос прошёл.'
    if [ "$target" = dnsproxy ]; then
        echo 'Набор dnsproxy применён. DNS роутера отвечает.'
    else
        if grep -Fqx '# DNS_MANAGER_DNSPROXY_SERVICE=1' "$init_dir/dns-manager-dnsproxy" 2>/dev/null; then
            rm -f "$config_dir/dnsproxy.pool" "$init_dir/dns-manager-dnsproxy" || exit 1
        fi
        echo 'Движок переключён. Выберите DNS-профиль.'
    fi
fi
success=1
EOF_DNSCRYPT_ASSET_11
    cat > "$_dc_stage/dns-manager-dnscrypt.init" <<'EOF_DNSCRYPT_ASSET_12'
#!/bin/sh /etc/rc.common
USE_PROCD=1
START=99
STOP=89

PROG=/usr/sbin/dnscrypt-proxy
CONFIG=/etc/dnscrypt-proxy2/dnscrypt-proxy.toml
extra_command 'network_ready' 'Restart DNSCrypt after a network interface event'

boot() {
    [ "$(uci -q get dns-manager.global.active_engine 2>/dev/null)" = dnscrypt-proxy2 ] || return 0
    start "$@"
}

start_service() {
    procd_open_instance dns-manager
    procd_set_param command "$PROG" -config "$CONFIG"
    procd_set_param file "$CONFIG"
    procd_set_param stdout 1
    procd_set_param stderr 1
    procd_set_param respawn 3600 5 5
    procd_close_instance
}

service_triggers() {
    local iface
    for iface in wan wan6; do
        uci -q get "network.$iface" >/dev/null 2>&1 || continue
        procd_add_interface_trigger "interface.up" "$iface" /etc/init.d/dnscrypt-proxy network_ready
        procd_add_interface_trigger "interface.update" "$iface" /etc/init.d/dnscrypt-proxy network_ready
    done
    if ! uci -q get network.wan >/dev/null 2>&1 && ! uci -q get network.wan6 >/dev/null 2>&1; then
        procd_add_interface_trigger "interface.up" lan /etc/init.d/dnscrypt-proxy network_ready
        procd_add_interface_trigger "interface.update" lan /etc/init.d/dnscrypt-proxy network_ready
    fi
}

network_ready() {
    [ "$(uci -q get dns-manager.global.active_engine 2>/dev/null)" = dnscrypt-proxy2 ] || return 0
    enabled || return 0
    restart
}
EOF_DNSCRYPT_ASSET_12
    cat > "$_dc_stage/dns-manager-watchdog-common.sh" <<'EOF_DNSCRYPT_ASSET_13'
#!/bin/sh
# Stop the legacy watchdog before DNSCrypt operations or engine changes.
dns_manager_stop_watchdog() {
    watchdog_service_stop_disable || return 1
    wd_reply=$(ubus -t 5 call service list '{"name":"dns-watchdog"}' 2>/dev/null) || return 1
    wd_root=$(jsonfilter -s "$wd_reply" -e '@' 2>/dev/null) || return 1
    case "$wd_root" in \{*\}) ;; *) return 1 ;; esac
    if jsonfilter -s "$wd_reply" -e "@['dns-watchdog']" >/dev/null 2>&1; then
        return 1
    else
        wd_rc=$?
        [ "$wd_rc" -eq 1 ] || return 1
    fi
    watchdog_cron_remove_owned_block
}
EOF_DNSCRYPT_ASSET_13
    cat > "$_dc_stage/dns-manager-dnscrypt-catalog.conf" <<'EOF_DNSCRYPT_CATALOG'
# DNSCrypt stamps from https://github.com/DNSCrypt/dnscrypt-resolvers/blob/master/v3/public-resolvers.md
# id|category|tags|name|stamp|region|status
# QUIC DNS: https://dns.quic.best/ (provided by the server operator)
native_quic_best|bypass|dnscrypt|QUIC DNS [RU/EU]|sdns://AQIAAAAAAAAAEzE5Mi4xNjYuMjE5LjMwOjUzNTMgpXrEwx8mE3akbSa3sPa-mj9UiQyvkcdDmTY1c8nxJFcbMi5kbnNjcnlwdC1jZXJ0LncucXVpYy5iZXN0|ru/eu|provider
native_adguard_unfiltered|clean|dnscrypt|AdGuard DNS без фильтрации (DNSCrypt)|sdns://AQcAAAAAAAAAEjk0LjE0MC4xNC4xNDA6NTQ0MyC16ETWuDo-PhJo62gfvqcN48X6aNvWiBQdvy7AZrLa-iUyLmRuc2NyeXB0LnVuZmlsdGVyZWQubnMxLmFkZ3VhcmQuY29t|any|official
native_adguard_default|adblock|dnscrypt|AdGuard DNS (DNSCrypt)|sdns://AQMAAAAAAAAAETk0LjE0MC4xNC4xNDo1NDQzINErR_JS3PLCu_iZEIbq95zkSV2LFsigxDIuUso_OQhzIjIuZG5zY3J5cHQuZGVmYXVsdC5uczEuYWRndWFyZC5jb20|any|official
native_adguard_family|family|dnscrypt|AdGuard DNS семейный (DNSCrypt)|sdns://AQMAAAAAAAAAETk0LjE0MC4xNC4xNTo1NDQzILgxXdexS27jIKRw3C7Wsao5jMnlhvhdRUXWuMm1AFq6ITIuZG5zY3J5cHQuZmFtaWx5Lm5zMS5hZGd1YXJkLmNvbQ|any|official
native_quad9_unfiltered|clean|dnscrypt|Quad9 без фильтрации (DNSCrypt)|sdns://AQcAAAAAAAAADTkuOS45LjEwOjg0NDMgZ8hHuMh1jNEgJFVDvnVnRt803x2EwAuMRwNo34Idhj4ZMi5kbnNjcnlwdC1jZXJ0LnF1YWQ5Lm5ldA|any|official
native_quad9_secure|security|dnscrypt|Quad9 защита от угроз (DNSCrypt)|sdns://AQMAAAAAAAAADDkuOS45Ljk6ODQ0MyBnyEe4yHWM0SAkVUO-dWdG3zTfHYTAC4xHA2jfgh2GPhkyLmRuc2NyeXB0LWNlcnQucXVhZDkubmV0|any|official
native_scaleway_fr|clean|dnscrypt|Scaleway France (DNSCrypt)|sdns://AQcAAAAAAAAADjIxMi40Ny4yMjguMTM2IOgBuE6mBr-wusDOQ0RbsV66ZLAvo8SqMa4QY2oHkDJNHzIuZG5zY3J5cHQtY2VydC5mci5kbnNjcnlwdC5vcmc|fr|official
native_quad9_privacy|privacy|dnscrypt|Quad9 без фильтрации · резерв|sdns://AQcAAAAAAAAAEzE0OS4xMTIuMTEyLjEwOjg0NDMgZ8hHuMh1jNEgJFVDvnVnRt803x2EwAuMRwNo34Idhj4ZMi5kbnNjcnlwdC1jZXJ0LnF1YWQ5Lm5ldA|any|official
native_cryptostorm_fr|privacy|dnscrypt|CryptoStorm France (DNSCrypt)|sdns://AQcAAAAAAAAADTE2My4xNzIuMzQuNTYgMTNyrVlWMsJBa4cvCY-FG925ZShMbL6aTxkJZDDbqVoeMi5kbnNjcnlwdC1jZXJ0LmNyeXB0b3N0b3JtLmlz|fr|official
native_adguard_family_2|family|dnscrypt|AdGuard DNS семейный 2 (DNSCrypt)|sdns://AQMAAAAAAAAAETk0LjE0MC4xNS4xNjo1NDQzILgxXdexS27jIKRw3C7Wsao5jMnlhvhdRUXWuMm1AFq6ITIuZG5zY3J5cHQuZmFtaWx5Lm5zMS5hZGd1YXJkLmNvbQ|any|official
native_cleanbrowsing_family|family|dnscrypt|CleanBrowsing семейный (DNSCrypt)|sdns://AQIAAAAAAAAAFDE4NS4yMjguMTY4LjE2ODo4NDQzILysMvrVQ2kXHwgy1gdQJ8MgjO7w6OmflBjcd2Bl1I8pEWNsZWFuYnJvd3Npbmcub3Jn|any|official
native_cisco_family|family|dnscrypt|OpenDNS FamilyShield (DNSCrypt)|sdns://AQEAAAAAAAAADjIwOC42Ny4yMjAuMTIzILc1EUAgbyJdPivYItf9aR6hwzzI1maNDL4Ev6vKQ_t5GzIuZG5zY3J5cHQtY2VydC5vcGVuZG5zLmNvbQ|any|official
native_dnsforfamily|family|dnscrypt|DNS for Family (DNSCrypt)|sdns://AQMAAAAAAAAADjk0LjEzMC4xODAuMjI1ILtn1Ada3rLi6VNcj4pB-I5eHBqFzFbs_XFRHG-6KenTEGRuc2ZvcmZhbWlseS5jb20|de|official
native_cryptostorm_at|privacy|dnscrypt|CryptoStorm Austria (DNSCrypt)|sdns://AQcAAAAAAAAADTk0LjE5OC40MS4yMzUgMTNyrVlWMsJBa4cvCY-FG925ZShMbL6aTxkJZDDbqVoeMi5kbnNjcnlwdC1jZXJ0LmNyeXB0b3N0b3JtLmlz|at|official
native_cryptostorm_nl|privacy|dnscrypt|CryptoStorm Netherlands (DNSCrypt)|sdns://AQcAAAAAAAAADTE4NS4xMDcuODAuODQgMTNyrVlWMsJBa4cvCY-FG925ZShMbL6aTxkJZDDbqVoeMi5kbnNjcnlwdC1jZXJ0LmNyeXB0b3N0b3JtLmlz|nl|official
native_cryptostorm_berlin|privacy|dnscrypt|CryptoStorm Berlin (DNSCrypt)|sdns://AQcAAAAAAAAADTM3LjEyMC4yMTcuNzUgMTNyrVlWMsJBa4cvCY-FG925ZShMbL6aTxkJZDDbqVoeMi5kbnNjcnlwdC1jZXJ0LmNyeXB0b3N0b3JtLmlz|de|official
EOF_DNSCRYPT_CATALOG
    mv -f "$_dc_stage/dns-manager-dnscrypt-catalog.conf" "$_dc_dest/dns-manager-dnscrypt-catalog.conf"
    cat > "$_dc_stage/dns-manager-dnscrypt-source.sh" <<'EOF_DNSCRYPT_SOURCE'
#!/bin/sh
# Export the DNSCrypt project's signed resolver source as JSON without changing DNS.
set -eu
umask 077
cache_dir=${DNS_MANAGER_SOURCE_CACHE:-/etc/dns-manager/config/dnscrypt-sources}
binary=${DNS_MANAGER_DNSCRYPT_BIN:-/usr/sbin/dnscrypt-proxy}
mkdir -p "$cache_dir"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/dns-manager-source.XXXXXX")
trap 'rm -f "$tmp/config.toml" "$tmp/list.json"; rmdir "$tmp" 2>/dev/null || :' EXIT
trap 'exit 1' HUP INT TERM
# The proxy downloads and verifies the project's minisign signature before parsing.
case "$cache_dir" in *[!A-Za-z0-9_./-]*) echo 'Invalid source cache directory' >&2; exit 1;; esac
cat > "$tmp/config.toml" <<EOF
listen_addresses = ['127.0.0.1:55399']
server_names = []
[sources.'public-resolvers']
urls = ['https://raw.githubusercontent.com/DNSCrypt/dnscrypt-resolvers/master/v3/public-resolvers.md', 'https://download.dnscrypt.info/resolvers-list/v3/public-resolvers.md']
cache_file = '$cache_dir/public-resolvers.md'
minisign_key = 'RWQf6LRCGA9i53mlYecO4IzT51TGPpvWucNSCh1CBM0QTaLn73Y7GFO3'
EOF
"$binary" -config "$tmp/config.toml" -list-all -json > "$tmp/list.json"
[ -s "$tmp/list.json" ] || { echo 'Empty DNSCrypt resolver list' >&2; exit 1; }
cat "$tmp/list.json"
EOF_DNSCRYPT_SOURCE
    cat > "$_dc_stage/dns-manager-dnscrypt-catalog-update.sh" <<'EOF_DNSCRYPT_UPDATE'
#!/bin/sh
set -eu
umask 077
helpers=${DNS_MANAGER_DNSCRYPT_HELPERS:-/usr/lib/dns-manager-luci/dnscrypt}
config=${DNS_MANAGER_DNSCRYPT_CONFIG_DIR:-/etc/dns-manager/config}
mkdir -p "$config"
tmp=$(mktemp -d "$config/.native-catalog.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM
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
mv -f "$tmp/final" "$config/dnscrypt-native-catalog.conf"
EOF_DNSCRYPT_UPDATE
    cat > "$_dc_stage/dns-manager-dnsproxy.init" <<'EOF_DP_INIT'
#!/bin/sh /etc/rc.common
# DNS_MANAGER_DNSPROXY_SERVICE=1
USE_PROCD=1
START=95
STOP=10
CFG=/etc/dns-manager/config/dnsproxy.pool

boot() {
    [ "$(uci -q get dns-manager.global.active_engine)" = dnsproxy ] || return 0
    start "$@"
}

start_service() {
    [ -s "$CFG" ] && [ -x /usr/bin/dnsproxy ] || return 1
    local tag value count=0 boot=0
    set -- /usr/bin/dnsproxy -l 127.0.0.1 -p 15353 --timeout=4s --max-go-routines=32
    while IFS='|' read -r tag value; do
        case "$tag" in
            server) count=$((count+1)); set -- "$@" -u "$value" ;;
            bootstrap) boot=$((boot+1)); set -- "$@" -b "$value" ;;
            mode) case "$value" in parallel|load_balance) set -- "$@" "--upstream-mode=$value";; *) return 1;; esac ;;
            profile) : ;;
            *) return 1 ;;
        esac
    done < "$CFG"
    [ "$count" -ge 1 ] && [ "$count" -le 6 ] && [ "$boot" -ge 1 ] && [ "$boot" -le 3 ] || return 1
    procd_open_instance manager
    procd_set_param command "$@" --hosts-file-enabled=false
    procd_set_param user nobody
    procd_set_param env GOMAXPROCS=2 GOMEMLIMIT=24MiB
    procd_set_param file "$CFG"
    procd_set_param respawn 3600 5 5
    procd_close_instance
}
EOF_DP_INIT
    cat > "$_dc_stage/dns-manager-dnsproxy.sh" <<'EOF_DP_LIB'
#!/bin/sh
# Sourced by the engine transaction. Only the Manager-owned service is changed.
dp_pool="$config_dir/dnsproxy.pool"
dp_init="$init_dir/dns-manager-dnsproxy"
dp_request="$job_dir/dnsproxy.request"
dp_tmp=''
dp_child=''
dp_clean() {
    if [ -n "$dp_child" ]; then
        kill "$dp_child" 2>/dev/null || :
        wait "$dp_child" 2>/dev/null || :
        dp_child=''
    fi
    [ -z "$dp_tmp" ] || rm -f "$dp_tmp"
    rm -f "$dp_request"
}
dp_own() {
    local pid="$1" port="$2" hex proto node fd found
    case "$pid" in ''|*[!0-9]*) return 1;; esac
    [ "$(readlink "/proc/$pid/exe" 2>/dev/null)" = "$executable" ] || return 1
    hex="$(printf '%04X' "$port")"
    for proto in tcp udp; do
        node="$(awk -v a="0100007F:$hex" '$2==a && $10>0 {print $10; exit}' "/proc/net/$proto")"
        [ -n "$node" ] || return 1
        found=0
        for fd in /proc/"$pid"/fd/*; do
            if [ "$(readlink "$fd" 2>/dev/null)" = "socket:[$node]" ]; then found=1; break; fi
        done
        [ "$found" = 1 ] || return 1
    done
}
dp_query() {
    local port="$1" name="$2" tcp="$3"
    dig -r +nosearch +noedns +time=5 +tries=1 "$tcp" @127.0.0.1 -p "$port" "$name" A 2>/dev/null |
        awk -v name="$name." '/status: NOERROR[, ]/{ok=1} $1==name && $3=="IN" && $4=="A" && $5~/^[0-9]+[.][0-9]+[.][0-9]+[.][0-9]+$/ && $5!="0.0.0.0"{hit=1} END{exit !(ok&&hit)}'
}
dp_pid() {
    ubus -t 3 call service list '{"name":"dns-manager-dnsproxy"}' 2>/dev/null |
        jsonfilter -e "@['dns-manager-dnsproxy'].instances.manager.pid" 2>/dev/null
}
dp_ready() {
    local i=0 pid port="$1"
    while [ "$i" -lt 5 ]; do
        if [ "$port" = 15354 ]; then pid="$dp_child"; else pid="$(dp_pid || :)"; fi
        if dp_own "$pid" "$port"; then
            dp_query "$port" example.org +notcp && dp_query "$port" example.net +tcp && dp_own "$pid" "$port"
            return $?
        fi
        i=$((i+1)); sleep 1
    done
    return 1
}
dp_preflight() {
    local auth mode_line profile_line servers bootstrap ip count=0 key entry old expected
    switch_reason='Не удалось проверить настройки dnsproxy.'
    [ -r "$dp_request" ] && [ ! -L "$dp_request" ] || return 1
    [ ! -L "$dp_pool" ] && [ ! -L "$dp_init" ] || return 1
    if [ -e "$dp_init" ] && ! grep -Fxq '# DNS_MANAGER_DNSPROXY_SERVICE=1' "$dp_init"; then return 1; fi
    if [ -e "$dp_pool" ] && [ ! -f "$dp_init" ]; then return 1; fi
    if [ -x "$init_dir/dnsproxy" ] && { "$init_dir/dnsproxy" running >/dev/null 2>&1 || [ "$(uci -q get dnsproxy.global.enabled || :)" = 1 ]; }; then
        switch_reason='Не удалось начать: уже настроена отдельная служба dnsproxy. Её настройки не изменены.'
        return 1
    fi
    [ -x "$executable" ] && command -v dig >/dev/null && id nobody >/dev/null 2>&1 || {
        switch_reason='Не удалось запустить dnsproxy. Нужны пакеты dnsproxy, bind-dig и системный пользователь nobody.'
        return 1
    }
    awk '/^MemAvailable:/{ok=$2>=36000} END{exit !ok}' /proc/meminfo || {
        switch_reason='Не удалось начать: мало доступной памяти. Текущий DNS не менялся.'; return 1
    }
    exec 8>"$runtime/upstream-probe.lock" || return 1
    flock -n 8 || { switch_reason='Другая операция проверки DNS уже выполняется.'; return 1; }
    old="$(cat "$engine_file" 2>/dev/null || printf '%s' https-dns-proxy)"
    expected="$(sed -n '1p' "$dp_request")"
    if [ "$old" = dnsproxy ]; then old="$(sha256sum "$dp_pool" | cut -d' ' -f1)"; fi
    if [ "$(cat "$engine_file" 2>/dev/null || :)" = dnsproxy ]; then
        [ -x "$dp_init" ] && [ -f "$dp_pool" ] &&
            [ "$(uci -q get 'dhcp.@dnsmasq[0].noresolv')" = 1 ] &&
            [ "$(uci -q get 'dhcp.@dnsmasq[0].server')" = '127.0.0.1#15353' ] || {
            switch_reason='Не удалось применить: настройки DNS изменены вне менеджера.'; return 1; }
    fi
    [ "$old" = "$expected" ] || { switch_reason='Не удалось применить: настройки уже изменены. Обновите страницу.'; return 1; }
    mode_line="$(sed -n '2p' "$dp_request")"
    case "$mode_line" in parallel|load_balance) ;; *) return 1;; esac
    profile_line="$(sed -n '3p' "$dp_request")"
    case "$profile_line" in
        custom) servers="$(sed '1,3d' "$dp_request" | "$helpers/../backend.sh" dnsproxy_normalize)" || return 1 ;;
        bypass|clean|security|privacy|adblock|family)
            servers="$(awk -F'|' -v c="$profile_line" '$2==c && $5~/^https:\/\// && !seen[$5]++ {print $5; if(++n==6)exit}' "$config_dir/dns-catalog.conf" | "$helpers/../backend.sh" dnsproxy_normalize)" || {
                switch_reason='Не удалось найти серверы этого профиля в каталоге DoH.'; return 1; } ;;
        *) return 1;;
    esac
    umask 077
    dp_tmp="$(mktemp "$runtime/dnsproxy-candidate.XXXXXX")" || return 1
    printf 'mode|%s\nprofile|%s\n%s\n' "$mode_line" "$profile_line" "$servers" > "$dp_tmp" || return 1
    bootstrap="$(printf '%s' "$BOOTSTRAP_DNS" | tr ',' '\n' | awk 'NF && !seen[$0]++ {print; if(++n==3)exit}')"
    while IFS= read -r ip; do
        case "$ip" in ''|*[!0-9a-fA-F.:]*|127.*|::1|0.0.0.0|::) return 1;; esac
        case "$ip" in *:*) ip="[$ip]";; esac
        printf 'bootstrap|%s:53\n' "$ip" >> "$dp_tmp" || return 1
        count=$((count+1))
    done <<EOF_DP_BOOT
$bootstrap
EOF_DP_BOOT
    [ "$count" -gt 0 ] || return 1
    set -- "$executable" -l 127.0.0.1 -p 15354 --timeout=4s --max-go-routines=16 "--upstream-mode=$mode_line"
    while IFS='|' read -r key entry; do
        case "$key" in server) set -- "$@" -u "$entry";; bootstrap) set -- "$@" -b "$entry";; esac
    done < "$dp_tmp"
    printf 'phase=Проверка набора dnsproxy до переключения…\n' >> "$job_dir/state"
    GOMAXPROCS=2 GOMEMLIMIT=24MiB "$@" --hosts-file-enabled=false </dev/null >/dev/null 2>&1 8>&- &
    dp_child=$!
    switch_reason='Не удалось проверить набор dnsproxy через UDP и TCP. Текущий DNS не менялся.'
    dp_ready 15354 || return 1
    kill "$dp_child" 2>/dev/null || :
    wait "$dp_child" 2>/dev/null || :
    dp_child=''
    switch_reason='Не удалось применить набор dnsproxy.'
}
dp_install_file() {
    local tmp
    tmp="$(mktemp "$2.new.XXXXXX")" || return 1
    if cat "$1" > "$tmp" && chmod "$3" "$tmp" && mv -f "$tmp" "$2"; then return 0; fi
    rm -f "$tmp"; return 1
}
dp_start() {
    dp_install_file "$helpers/dns-manager-dnsproxy.init" "$dp_init" 0755 || return 1
    dp_install_file "$dp_tmp" "$dp_pool" 0600 || return 1
    sh "$helpers/dns-manager-engine-services.sh" start dnsproxy || return 1
    dp_ready 15353 || { switch_reason='Новый движок не ответил на локальном порту dnsproxy.'; return 1; }
    if [ "$dp_reapply" != 1 ]; then
        DNS_MANAGER_IGNORE_REGIONAL=1 sh "$helpers/dns-manager-dnscrypt-dnsmasq.sh" 15353 || return 1
    fi
    [ "$(uci -q get 'dhcp.@dnsmasq[0].noresolv')" = 1 ] &&
        [ "$(uci -q get 'dhcp.@dnsmasq[0].server')" = '127.0.0.1#15353' ] &&
        dp_own "$(dp_pid)" 15353 && dp_query 53 example.com +notcp && dp_query 53 example.net +tcp
}
EOF_DP_LIB
    sh -n "$_dc_stage/backend-dnscrypt.sh"
    _dc_names="dns-manager-dnscrypt-source.sh dns-manager-dnscrypt-catalog-update.sh dns-manager-watchdog-common.sh dns-manager-doh-stamp.sh dns-manager-dnscrypt-config.sh dns-manager-dnscrypt-pool.sh dns-manager-dnscrypt-pool-apply.sh dns-manager-dnscrypt-profile.sh dns-manager-dnscrypt-profile-apply.sh dns-manager-dnscrypt-dnsmasq.sh dns-manager-engine-services.sh dns-manager-device-detach.sh dns-manager-engine-switch.sh dns-manager-dnscrypt.init dns-manager-dnsproxy.sh dns-manager-dnsproxy.init"
    for _dc_name in $_dc_names; do
        sh -n "$_dc_stage/$_dc_name"
    done
    for _dc_name in $_dc_names; do
        chmod 0755 "$_dc_stage/$_dc_name"
        mv -f "$_dc_stage/$_dc_name" "$_dc_dest/$_dc_name"
    done
    chmod 0755 "$_dc_stage/backend-dnscrypt.sh"
    mv -f "$_dc_stage/backend-dnscrypt.sh" "${_dc_dest%/*}/backend-dnscrypt.sh"
    # Remove the retired resolver from an existing downloaded catalog too.
    _dc_catalog=/etc/dns-manager/config/dnscrypt-native-catalog.conf
    if [ -f "$_dc_catalog" ]; then
        _dc_catalog_tmp=$(mktemp "$_dc_catalog.XXXXXX") || return 1
        awk -F'|' -v canadaid="official_39ce4c70600dec62eef55c5b2ca5476a083037b3e069ad1fe5cefb73c9119c60" -v canadastamp="sdns://AQcAAAAAAAAAEzE4NS4xMTEuMTg4LjQ2Ojg0NDMgC-tbTwd-08e_JtBJmgsvjAG9i10itE-LBNCwjTflezQiMi5kbnNjcnlwdC1jZXJ0LmRuc2NyeXB0LmNhLTEtaXB2NA" 'BEGIN {OFS="|"}
            FNR==NR {
                if ($1=="native_quad9_privacy" || $1=="native_cleanbrowsing_family") {
                    reserved_id[$1]=1; reserved_stamp[$5]=1; print
                }
                next
            }
            $1 in reserved_id || $5 in reserved_stamp {next}
            $1=="official_0b8b2775549d60c0bd027cc22bedc6a9931c3dc3f4c5abd952e18e4b40a64b3e" {next}
            $1=="official_b6d178ddc78ec4c443de81b28e25a2cb8b1bfbe741fea5ee62390428556f704a" && $4=="Dorriere [FR]" {next}
            $1==canadaid && $5==canadastamp {$2="privacy"}
            $1 == "official_c682a5209242ecbd51fd17c7078c8708aa10a1344adb2cfb2a0f8549715a8869" {next}
            $1 ~ /^official_/ {
                if ($4 == "Quad9 Dnscrypt Ip4 Filter Ecs Pri") $4="Quad9 защита от угроз · ECS"
                else if ($4 == "Quad9 Dnscrypt Ip4 Filter Pri") $4="Quad9 защита от угроз"
                else if ($4 == "Quad9 Dnscrypt Ip4 Nofilter Ecs Pri") $4="Quad9 без фильтрации · ECS"
                else if ($4 == "Quad9 Dnscrypt Ip4 Nofilter Pri") $4="Quad9 без фильтрации"
                else if ($4 == "Dnsforfamily No Safe Search") $4="DNS for Family без безопасного поиска"
                else if ($4 == "Ksol.io Ns2 Dnscrypt [HU]") $4="KSOL DNS [HU]"
            } {print}' "$_dc_dest/dns-manager-dnscrypt-catalog.conf" "$_dc_catalog" > "$_dc_catalog_tmp" &&
        mv -f "$_dc_catalog_tmp" "$_dc_catalog" || { rm -f "$_dc_catalog_tmp"; return 1; }
    fi
    # Existing DNSCrypt installations receive the same boot guard on update.
    if [ "$(uci -q get dns-manager.global.active_engine 2>/dev/null)" = dnscrypt-proxy2 ] && [ -x /etc/init.d/dnscrypt-proxy ]; then
        cp "$_dc_dest/dns-manager-dnscrypt.init" /etc/init.d/dnscrypt-proxy.new
        chmod 0755 /etc/init.d/dnscrypt-proxy.new
        mv -f /etc/init.d/dnscrypt-proxy.new /etc/init.d/dnscrypt-proxy
        /etc/init.d/dnscrypt-proxy enable
        (sh "$_dc_dest/dns-manager-dnscrypt-catalog-update.sh" > /tmp/dns-manager-native-catalog.log 2>&1 < /dev/null &)
    fi
)

install_files() {
    require_manager || return 1
    local previous_rpc_contract
    previous_rpc_contract=$(dns_manager_rpc_contract) || previous_rpc_contract=

    grep -Fq '__watchdog-migrate)' "$MANAGER" || { err "Сначала обновите DNS Manager, затем повторите обновление LuCI."; return 1; }
    install_dnscrypt_assets || { err "Не удалось установить файлы dnscrypt-proxy2."; return 1; }
    DNS_MANAGER_NO_UPDATE=1 "$MANAGER" __watchdog-migrate || { err "Не удалось перенести DNS Watchdog на cron."; return 1; }

    # Run only on interface events and only while the provider mode is selected.
    # The marker prevents replacing another package's hook at the same path.
    _rh=/etc/hotplug.d/iface/95-dns-manager-regional
    if [ -e "$_rh" ] && ! grep -Fqx '# DNS_MANAGER_REGIONAL_HOOK=1' "$_rh"; then
        err "Найден чужой файл $_rh; обновление остановлено."
        return 1
    fi
    mkdir -p /etc/hotplug.d/iface || return 1
    cat > "$_rh.tmp.$$" <<'EOF_REGIONAL_HOOK'
#!/bin/sh
# DNS_MANAGER_REGIONAL_HOOK=1
case "${ACTION:-}" in ifup|ifupdate) ;; *) exit 0;; esac
if [ "$(uci -q get dns-manager.global.active_engine)" = dnscrypt-proxy2 ]; then
    [ "$(uci -q get dns-manager.global.dnscrypt_regional_mode)" = isp ] || exit 0
    ( sleep 3; /usr/lib/dns-manager-luci/backend-dnscrypt.sh refresh_regional >/dev/null 2>&1 ) </dev/null >/dev/null 2>&1 &
else
    grep -q "^REGIONAL_MODE='isp'$" /etc/dns-manager/config/manager.conf 2>/dev/null || exit 0
    ( sleep 3; DNS_MANAGER_NO_UPDATE=1 /usr/bin/dns-manager __regional-refresh >/dev/null 2>&1 ) </dev/null >/dev/null 2>&1 &
fi
EOF_REGIONAL_HOOK
    chmod 0755 "$_rh.tmp.$$" && mv -f "$_rh.tmp.$$" "$_rh" || { rm -f "$_rh.tmp.$$"; return 1; }

    # DNS-only updates do not necessarily emit a netifd interface event.
    # A sleeping procd process watches the resolver file only in provider mode.
    _rs=/etc/init.d/dns-manager-regional
    if [ -e "$_rs" ] && ! grep -Fqx '# DNS_MANAGER_REGIONAL_SERVICE=1' "$_rs"; then
        err "Найден чужой файл $_rs; обновление остановлено."
        return 1
    fi
    mkdir -p /usr/lib/dns-manager-luci || return 1
    cat > /usr/lib/dns-manager-luci/regional-watch.sh <<'EOF_REGIONAL_WATCH'
#!/bin/sh
_last=''
while :; do
    if [ "$(uci -q get dns-manager.global.active_engine)" = dnscrypt-proxy2 ]; then
        [ "$(uci -q get dns-manager.global.dnscrypt_regional_mode)" = isp ] || break
        _backend=dnscrypt
    else
        grep -q "^REGIONAL_MODE='isp'$" /etc/dns-manager/config/manager.conf 2>/dev/null || break
        _backend=https
    fi
    _file=/tmp/resolv.conf.d/resolv.conf.auto
    [ -s "$_file" ] || _file=/tmp/resolv.conf.auto
    _current="$(cat "$_file" 2>/dev/null || true)"
    if [ -n "$_current" ] && [ "$_current" != "$_last" ]; then
        if { [ "$_backend" = dnscrypt ] && /usr/lib/dns-manager-luci/backend-dnscrypt.sh refresh_regional >/dev/null 2>&1; } ||
           { [ "$_backend" = https ] && DNS_MANAGER_NO_UPDATE=1 /usr/bin/dns-manager __regional-refresh >/dev/null 2>&1; }; then
            _last="$_current"
        fi
    fi
    sleep 60
done
EOF_REGIONAL_WATCH
    cat > "$_rs.tmp.$$" <<'EOF_REGIONAL_SERVICE'
#!/bin/sh /etc/rc.common
# DNS_MANAGER_REGIONAL_SERVICE=1
USE_PROCD=1
START=99
STOP=10
start_service() {
    if [ "$(uci -q get dns-manager.global.active_engine)" = dnscrypt-proxy2 ]; then
        [ "$(uci -q get dns-manager.global.dnscrypt_regional_mode)" = isp ] || return 0
    else
        grep -q "^REGIONAL_MODE='isp'$" /etc/dns-manager/config/manager.conf 2>/dev/null || return 0
    fi
    procd_open_instance
    procd_set_param command /bin/sh /usr/lib/dns-manager-luci/regional-watch.sh
    procd_set_param respawn 3600 5 5
    procd_close_instance
}
EOF_REGIONAL_SERVICE
    chmod 0755 "$_rs.tmp.$$" && mv -f "$_rs.tmp.$$" "$_rs" || { rm -f "$_rs.tmp.$$"; return 1; }
    "$_rs" enable >/dev/null 2>&1 || return 1
    "$_rs" restart >/dev/null 2>&1 || return 1

    command -v jsonfilter >/dev/null 2>&1 || say "ℹ jsonfilter не найден — используется встроенный обработчик RPC-параметров."
    mkdir -p "$VIEW_DIR" "$RESOURCE_DIR" /usr/libexec/rpcd /usr/lib/dns-manager-luci /usr/share/rpcd/acl.d /usr/share/luci/menu.d "$RUNTIME_DIR/checks" "$JOB_DIR" "$BACKUP_DIR" "$(dirname "$STATE_FILE")" /etc/dns-manager/device-dns /etc/nftables.d || return 1
    if [ -d "$JOB_DIR" ]; then
        for _jd in "$JOB_DIR"/*; do
            [ -d "$_jd" ] || continue
            _bn="${_jd##*/}"
            case "$_bn" in
                [0-9]*-[0-9]*) ;;
                *) continue ;;
            esac
            _st="$(sed -n 's/^status=//p' "$_jd/state" 2>/dev/null | tail -n1)"
            [ "$_st" = running ] && continue
            rm -rf "$_jd" 2>/dev/null || true
        done
    fi
    mkdir -p /usr/lib/dns-manager-luci/cache || return 1
    cat > /usr/lib/dns-manager-luci/cache/uci-read-guard.sh <<'EOF_DM_HELPER_UCI_READ_GUARD'
#!/bin/sh
# Experimental: guard a read/reload using UCI's shared file-lock convention.
# Usage: package command [args...]. No cache configuration is modified here.
set -eu
[ "$#" -ge 2 ] || exit 2
package=$1
shift
case "$package" in ''|*[!A-Za-z0-9_-]*) exit 2 ;; esac
file="/etc/config/$package"
delta="/tmp/.uci/$package"
[ -f "$file" ] && [ ! -L "$file" ] || exit 1
mkdir -p /tmp/.uci
exec 8<"$file"
exec 9>>"$delta"
# The base file is always locked first, matching libuci commit order. Nonblocking
# locks fail instead of stalling the UI if another UCI operation is in progress.
flock -s -n 8 || exit 1
flock -s -n 9 || exit 1
[ ! -s "$delta" ] || { echo 'Pending UCI changes; refusing to reload' >&2; exit 1; }
"$@"
EOF_DM_HELPER_UCI_READ_GUARD
    chmod 0755 /usr/lib/dns-manager-luci/cache/uci-read-guard.sh || return 1
    cat > /usr/lib/dns-manager-luci/cache/cache-transaction.sh <<'EOF_DM_HELPER_CACHE_TRANSACTION'
#!/bin/sh
# Experimental cache apply/restore. Caller must serialize DNS Manager changes.
# section size ttl guard restart-command [args...]
set -eu
[ "$#" -ge 5 ] || exit 2
section=$1; wanted_size=$2; wanted_ttl=$3; guard=$4
shift 4
package=dhcp
case "$section" in '@dnsmasq[0]') ;; ''|*[!A-Za-z0-9_]*) exit 2 ;; esac
for n in "$wanted_size" "$wanted_ttl"; do
    case "$n" in ''|*[!0-9]*|0[0-9]*) exit 2 ;; esac
    [ "${#n}" -le 5 ] || exit 2
done
[ "$wanted_size" -le 10000 ] && [ "$wanted_ttl" -le 3600 ] || exit 2
[ -r "$guard" ] || exit 1
t="$(mktemp -d /tmp/dns-cache-tx.XXXXXX)" || exit 1
sid=''
cleanup() {
    [ -z "$sid" ] || ubus call session destroy "{\"ubus_rpc_session\":\"$sid\"}" >/dev/null 2>&1 || true
    rm -rf "$t"
}
trap cleanup EXIT HUP INT TERM
new_session() {
    sid="$(ubus call session create '{"timeout":60}' | jsonfilter -e '@.ubus_rpc_session')"
    case "$sid" in *[!a-f0-9]*|'') return 1;; esac
    [ "${#sid}" -eq 32 ] || return 1
    ubus call session grant "{\"ubus_rpc_session\":\"$sid\",\"scope\":\"uci\",\"objects\":[[\"dhcp\",\"read\"],[\"dhcp\",\"write\"]]}" >/dev/null
}
end_session() {
    ubus call session destroy "{\"ubus_rpc_session\":\"$sid\"}" >/dev/null
    sid=''
}
read_options() {
    ubus call uci get "{\"ubus_rpc_session\":\"$sid\",\"config\":\"dhcp\",\"section\":\"$section\"}" > "$t/current" || return 1
    grep -Eq '"\.type"[[:space:]]*:[[:space:]]*"dnsmasq"' "$t/current" || return 1
    instance="$(sed -n 's/.*"\.name"[[:space:]]*:[[:space:]]*"\([A-Za-z0-9_]*\)".*/\1/p' "$t/current")"
    case "$instance" in ''|*[!A-Za-z0-9_]*) return 1 ;; esac
    current_size='unset'; current_ttl='unset'
    if grep -q '"cachesize"[[:space:]]*:' "$t/current"; then current_size="$(jsonfilter -i "$t/current" -e '@.values.cachesize')"; fi
    if grep -q '"min_cache_ttl"[[:space:]]*:' "$t/current"; then current_ttl="$(jsonfilter -i "$t/current" -e '@.values.min_cache_ttl')"; fi
    for val in "$current_size" "$current_ttl"; do
        case "$val" in unset) ;; ''|*[!0-9]*) return 1 ;; *) [ "${#val}" -le 10 ] || return 1;; esac
    done
}
write_option() {
    key=$1; value=$2; prior=$3
    if [ "$value" = unset ]; then
        [ "$prior" = unset ] || ubus call uci delete "{\"ubus_rpc_session\":\"$sid\",\"config\":\"dhcp\",\"section\":\"$section\",\"option\":\"$key\"}" >/dev/null
    else
        ubus call uci set "{\"ubus_rpc_session\":\"$sid\",\"config\":\"dhcp\",\"section\":\"$section\",\"values\":{\"$key\":\"$value\"}}" >/dev/null
    fi
}
sh "$guard" "$package" /bin/true || { echo 'Pending or busy UCI configuration' >&2; exit 1; }
new_session; read_options
old_size=$current_size; old_ttl=$current_ttl
expected_instance=$instance
if [ "$old_size" = "$wanted_size" ] && [ "$old_ttl" = "$wanted_ttl" ]; then
    end_session
    state="$(ubus call service list '{"name":"dnsmasq"}' | jsonfilter -e "@.dnsmasq.instances.$expected_instance.running")" || exit 1
    [ "$state" = true ] || { echo 'dnsmasq is not running' >&2; exit 1; }
    exit 0
fi
write_option cachesize "$wanted_size" "$old_size"
write_option min_cache_ttl "$wanted_ttl" "$old_ttl"
ubus call uci commit "{\"ubus_rpc_session\":\"$sid\",\"config\":\"dhcp\"}" >/dev/null
end_session
# Marker distinguishes a refused guard from a service that was actually run.
if sh "$guard" "$package" /bin/sh -c '
    touch "$1"; shift
    instance=$1; shift
    "$@" || exit 1
    sleep 1
    state=$(ubus call service list '\''{"name":"dnsmasq"}'\'' | jsonfilter -e "@.dnsmasq.instances.$instance.running") || exit 1
    [ "$state" = true ]
' sh "$t/restarted" "$expected_instance" "$@"; then
    exit 0
fi
echo 'Cache restart failed; attempting to restore previous cache options' >&2
new_session; read_options
if [ "$current_size" != "$wanted_size" ] || [ "$current_ttl" != "$wanted_ttl" ]; then
    echo 'Cache settings changed externally; not overwriting them' >&2; exit 1
fi
write_option cachesize "$old_size" "$current_size"
write_option min_cache_ttl "$old_ttl" "$current_ttl"
ubus call uci commit "{\"ubus_rpc_session\":\"$sid\",\"config\":\"dhcp\"}" >/dev/null
end_session
if [ -e "$t/restarted" ]; then
    sh "$guard" "$package" "$@" || { echo 'Previous settings restored, but dnsmasq restart failed' >&2; exit 1; }
fi
exit 1
EOF_DM_HELPER_CACHE_TRANSACTION
    chmod 0755 /usr/lib/dns-manager-luci/cache/cache-transaction.sh || return 1
    cat > /etc/init.d/dns-manager-device-dns <<'EOF_DEVICE_DNS_SERVICE'
#!/bin/sh /etc/rc.common
# DNS Manager per-device DoH listeners. This does not provide DHCP.
START=99
STOP=10
USE_PROCD=1
DMD_BASE="/etc/dns-manager/device-dns"
DMD_ASSIGNMENTS="/etc/dns-manager/config/device-dns.conf"
DMD_MANAGER_CONFIG="/etc/dns-manager/config/manager.conf"
DMD_NFT="/etc/dns-manager/device-dns/redirects.nft"
DMD_INCLUDE="dns_manager_device_dns"
DMD_CHAIN="dstnat"
DMD_STAGE=""

dmd_log() { logger -t dns-manager-device-dns -- "$*" 2>/dev/null || true; }
dmd_cleanup_stage() { [ -n "${DMD_STAGE:-}" ] && rm -rf "$DMD_STAGE" 2>/dev/null || true; }

dmd_valid_mac() {
    printf '%s\n' "$1" | awk '
        /^[[:xdigit:]][[:xdigit:]]:[[:xdigit:]][[:xdigit:]]:[[:xdigit:]][[:xdigit:]]:[[:xdigit:]][[:xdigit:]]:[[:xdigit:]][[:xdigit:]]:[[:xdigit:]][[:xdigit:]]$/ { ok=1 }
        END { exit ok ? 0 : 1 }
    '
}

dmd_slot_id() {
    case "$1" in
        1) printf '%s' "${SLOT_1:-}" ;; 2) printf '%s' "${SLOT_2:-}" ;;
        3) printf '%s' "${SLOT_3:-}" ;; 4) printf '%s' "${SLOT_4:-}" ;;
        5) printf '%s' "${SLOT_5:-}" ;; 6) printf '%s' "${SLOT_6:-}" ;;
        *) return 1 ;;
    esac
}
dmd_slot_port() {
    case "$1" in
        1) printf '%s' "${PORT_1:-}" ;; 2) printf '%s' "${PORT_2:-}" ;;
        3) printf '%s' "${PORT_3:-}" ;; 4) printf '%s' "${PORT_4:-}" ;;
        5) printf '%s' "${PORT_5:-}" ;; 6) printf '%s' "${PORT_6:-}" ;;
        *) return 1 ;;
    esac
}
dmd_slot_domains() {
    case "$1" in
        1) printf '%s' "${SLOT_1_DOMAINS:-}" ;; 2) printf '%s' "${SLOT_2_DOMAINS:-}" ;;
        3) printf '%s' "${SLOT_3_DOMAINS:-}" ;; 4) printf '%s' "${SLOT_4_DOMAINS:-}" ;;
        5) printf '%s' "${SLOT_5_DOMAINS:-}" ;; 6) printf '%s' "${SLOT_6_DOMAINS:-}" ;;
        *) return 1 ;;
    esac
}

dmd_normalize_slots() {
    if printf '%s' "$1" | grep -q '[^1-6,[:space:]]'; then return 1; fi
    _dmd_raw="$(printf '%s' "$1" | tr ',' ' ')"
    _dmd_list=""
    for _dmd_slot in $_dmd_raw; do
        case "$_dmd_slot" in 1|2|3|4|5|6) ;; *) return 1 ;; esac
        case " $_dmd_list " in *" $_dmd_slot "*) ;; *) _dmd_list="${_dmd_list:+$_dmd_list }$_dmd_slot" ;; esac
    done
    [ -n "$_dmd_list" ] || return 1
    printf '%s\n' $_dmd_list | tr ' ' '\n' | sort -n -u | tr '\n' ',' | sed 's/,$//'
}

dmd_mask_for_slots() {
    _dmd_mask=0
    for _dmd_slot in $(printf '%s' "$1" | tr ',' ' '); do
        case "$_dmd_slot" in
            1) _dmd_bit=1 ;; 2) _dmd_bit=2 ;; 3) _dmd_bit=4 ;;
            4) _dmd_bit=8 ;; 5) _dmd_bit=16 ;; 6) _dmd_bit=32 ;;
            *) return 1 ;;
        esac
        _dmd_mask=$((_dmd_mask + _dmd_bit))
    done
    [ "$_dmd_mask" -gt 0 ] || return 1
    printf '%s' "$_dmd_mask"
}

dmd_upstream_port_exists() {
    _dmd_uport="$1"
    case "$_dmd_uport" in ''|*[!0-9]*) return 1 ;; esac
    if command -v ss >/dev/null 2>&1; then
        ss -lntu 2>/dev/null | grep -Eq "(^|[[:space:]])[^[:space:]]*:${_dmd_uport}([[:space:]]|$)" && return 0
    fi
    if command -v netstat >/dev/null 2>&1; then
        netstat -lntu 2>/dev/null | grep -Eq "(^|[[:space:]])[^[:space:]]*:${_dmd_uport}([[:space:]]|$)" && return 0
    fi
    _dmd_hex="$(printf '%04X' "$_dmd_uport" 2>/dev/null || true)"
    [ -n "$_dmd_hex" ] || return 1
    awk -v p="$_dmd_hex" 'NR>1 {split($2,a,":"); if (toupper(a[2])==p && ($4=="0A" || $4=="07" || $4=="01")) ok=1} END {exit ok?0:1}' /proc/net/tcp 2>/dev/null && return 0
    awk -v p="$_dmd_hex" 'NR>1 {split($2,a,":"); if (toupper(a[2])==p && $4=="07") ok=1} END {exit ok?0:1}' /proc/net/udp 2>/dev/null && return 0
    return 1
}

dmd_port_busy() {
    _dmd_port="$1"
    if command -v netstat >/dev/null 2>&1; then
        netstat -ln 2>/dev/null | awk -v p=":$_dmd_port" '
            $4 ~ (p "$") { found=1 }
            END { exit found ? 0 : 1 }
        '
        return $?
    fi
    if command -v ss >/dev/null 2>&1; then
        ss -lnut 2>/dev/null | awk -v p=":$_dmd_port" '
            { if ($5 ~ (p "$")) found=1 }
            END { exit found ? 0 : 1 }
        '
        return $?
    fi
    return 1
}

dmd_include_is_owned() {
    [ "$(uci -q get "firewall.$DMD_INCLUDE" 2>/dev/null || true)" = include ] &&
    [ "$(uci -q get "firewall.$DMD_INCLUDE.type" 2>/dev/null || true)" = nftables ] &&
    [ "$(uci -q get "firewall.$DMD_INCLUDE.path" 2>/dev/null || true)" = "$DMD_NFT" ] &&
    [ "$(uci -q get "firewall.$DMD_INCLUDE.position" 2>/dev/null || true)" = chain-pre ] &&
    { [ "$(uci -q get "firewall.$DMD_INCLUDE.chain" 2>/dev/null || true)" = "$DMD_CHAIN" ] ||
      [ "$(uci -q get "firewall.$DMD_INCLUDE.chain" 2>/dev/null || true)" = dstnat_lan ]; }
}

dmd_remove_include() {
    if uci -q get "firewall.$DMD_INCLUDE" >/dev/null 2>&1; then
        dmd_include_is_owned || {
            dmd_log "Refusing to remove unrelated firewall include named $DMD_INCLUDE."
            return 1
        }
        uci -q delete "firewall.$DMD_INCLUDE" || return 1
        uci commit firewall || return 1
    fi
    rm -f "$DMD_NFT" "$DMD_NFT".tmp.* /etc/nftables.d/90-dns-manager-device-dns.nft /etc/nftables.d/90-dns-manager-device-dns.nft.tmp.* 2>/dev/null || true
    /etc/init.d/firewall reload >/dev/null 2>&1 || return 1
    return 0
}

dmd_configure_include() {
    if uci -q get "firewall.$DMD_INCLUDE" >/dev/null 2>&1; then
        dmd_include_is_owned || {
            dmd_log "Refusing to overwrite unrelated firewall include named $DMD_INCLUDE."
            return 1
        }
    else
        uci set "firewall.$DMD_INCLUDE=include" || return 1
    fi
    uci set "firewall.$DMD_INCLUDE.enabled=1" || return 1
    uci set "firewall.$DMD_INCLUDE.type=nftables" || return 1
    uci set "firewall.$DMD_INCLUDE.path=$DMD_NFT" || return 1
    uci set "firewall.$DMD_INCLUDE.position=chain-pre" || return 1
    uci set "firewall.$DMD_INCLUDE.chain=$DMD_CHAIN" || return 1
    uci commit firewall || return 1

    DMD_FW4_CHECK="$DMD_STAGE/fw4-check.nft"
    fw4 print > "$DMD_FW4_CHECK" 2>/dev/null || return 1
    nft -c -f "$DMD_FW4_CHECK" >/dev/null 2>&1 || {
        dmd_log "fw4/nft rejected the per-device DNS include."
        return 1
    }
    /etc/init.d/firewall reload >/dev/null 2>&1 || return 1
    return 0
}

dmd_fail_open() {
    dmd_remove_include >/dev/null 2>&1 || true
    rm -rf "$DMD_BASE/profiles" 2>/dev/null || true
    dmd_log "Per-device DNS rules disabled after a configuration error; clients fall back to the normal LAN DNS path."
}

dmd_ensure_profile() {
    _dmd_slots="$1"
    _dmd_label="$2"
    _dmd_count=0

    for _dmd_slot in $(printf '%s' "$_dmd_slots" | tr ',' ' '); do
        _dmd_id="$(dmd_slot_id "$_dmd_slot" 2>/dev/null || true)"
        _dmd_port="$(dmd_slot_port "$_dmd_slot" 2>/dev/null || true)"
        case "$_dmd_port" in ''|*[!0-9]*) dmd_log "Missing upstream port for DNS slot $_dmd_slot ($_dmd_label)."; return 1 ;; esac
        [ -n "$_dmd_id" ] || { dmd_log "DNS slot $_dmd_slot is not assigned ($_dmd_label)."; return 1; }
        [ "$_dmd_port" -ge 1 ] 2>/dev/null && [ "$_dmd_port" -le 65535 ] 2>/dev/null || { dmd_log "Invalid upstream port for DNS slot $_dmd_slot ($_dmd_label)."; return 1; }
        dmd_upstream_port_exists "$_dmd_port" || {
            dmd_log "DNS slot $_dmd_slot has no listening DoH upstream on port $_dmd_port ($_dmd_label)."
            return 1
        }
        _dmd_count=$((_dmd_count + 1))
    done
    [ "$_dmd_count" -gt 0 ] || return 1

    _dmd_mask="$(dmd_mask_for_slots "$_dmd_slots" 2>/dev/null)" || return 1
    _dmd_listener_port=$((54100 + _dmd_mask))
    _dmd_map_line="$_dmd_slots|$_dmd_mask|$_dmd_listener_port"
    if grep -Fqx "$_dmd_map_line" "$DMD_STAGE/profiles.map" 2>/dev/null; then
        printf '%s' "$_dmd_listener_port"
        return 0
    fi
    if dmd_port_busy "$_dmd_listener_port"; then
        dmd_log "Port $_dmd_listener_port is busy; cannot activate $_dmd_label."
        return 1
    fi

    _dmd_profile="$DMD_STAGE/profiles/profile_$_dmd_mask.conf"
    {
        printf 'port=%s\n' "$_dmd_listener_port"
        printf 'pid-file=/var/run/dns-manager-device-dns/profile_%s.pid\n' "$_dmd_mask"
        printf 'interface=%s\n' "$DMD_LAN_DEV"
        printf 'bind-dynamic\nexcept-interface=lo\nno-dhcp-interface=%s\n' "$DMD_LAN_DEV"
        printf 'no-resolv\nno-poll\nno-hosts\ndomain-needed\nbogus-priv\ncache-size=0\n'
        printf 'server=/lan/127.0.0.1#53\n'
        [ "$_dmd_count" -le 1 ] || printf 'all-servers\n'
        _dmd_explicit_domains=""
        for _dmd_slot in $(printf '%s' "$_dmd_slots" | tr ',' ' '); do
            _dmd_upstream_port="$(dmd_slot_port "$_dmd_slot" 2>/dev/null || true)"
            printf 'server=127.0.0.1#%s\n' "$_dmd_upstream_port"
        done
        for _dmd_slot in 1 2 3 4 5 6; do
            _dmd_slot_domains="$(dmd_slot_domains "$_dmd_slot" 2>/dev/null | tr 'A-Z' 'a-z' || true)"
            [ -n "$_dmd_slot_domains" ] || continue
            _dmd_id="$(dmd_slot_id "$_dmd_slot" 2>/dev/null || true)"
            _dmd_upstream_port="$(dmd_slot_port "$_dmd_slot" 2>/dev/null || true)"
            [ -n "$_dmd_id" ] || continue
            case "$_dmd_upstream_port" in ''|*[!0-9]*) continue ;; esac
            [ "$_dmd_upstream_port" -ge 1 ] 2>/dev/null && [ "$_dmd_upstream_port" -le 65535 ] 2>/dev/null || continue
            for _dmd_domain in $_dmd_slot_domains; do
                case "$_dmd_domain" in ''|.*|*.|*[!A-Za-z0-9.-]*) continue ;; esac
                _dmd_explicit_domains="$_dmd_explicit_domains $_dmd_domain"
                printf 'server=/%s/127.0.0.1#%s\n' "$_dmd_domain" "$_dmd_upstream_port"
            done
        done
        if [ "${REGIONAL_MODE:-legacy}" = yandex ] || [ "${REGIONAL_MODE:-legacy}" = isp ]; then
            if [ "$REGIONAL_MODE" = yandex ]; then _dmd_ru_ips='77.88.8.8 77.88.8.1'; else _dmd_ru_ips="${REGIONAL_ISP_IPS:-}"; fi
            for _dmd_tld in /ru /su /xn--p1ai /by /kz /avito.st /wbcontent.net /wbstatic.net /ozonusercontent.com /ae-pic-a1.aliexpress-media.com /yastatic.net; do
                _dmd_overridden=0
                for _dmd_custom in $_dmd_explicit_domains; do
                    case "${_dmd_tld#/}" in "$_dmd_custom"|*."$_dmd_custom") _dmd_overridden=1; break;; esac
                done
                [ "$_dmd_overridden" = 0 ] || continue
                for _dmd_ru_ip in $_dmd_ru_ips; do printf 'server=%s/%s\n' "$_dmd_tld" "$_dmd_ru_ip"; done
            done
        elif [ -n "${SLOT_RU:-}" ] && [ -n "${PORT_RU:-}" ]; then
            for _dmd_tld in /ru /su /xn--p1ai /by /kz /avito.st /wbcontent.net /wbstatic.net /ozonusercontent.com /ae-pic-a1.aliexpress-media.com /yastatic.net; do
                _dmd_overridden=0
                for _dmd_custom in $_dmd_explicit_domains; do
                    case "${_dmd_tld#/}" in "$_dmd_custom"|*."$_dmd_custom") _dmd_overridden=1; break;; esac
                done
                [ "$_dmd_overridden" = 0 ] || continue
                printf 'server=%s/127.0.0.1#%s\n' "$_dmd_tld" "$PORT_RU"
            done
        fi
        if [ "${BLOCK_EXTERNAL_DNS:-0}" = 1 ]; then
            printf 'server=/mask.icloud.com/\nserver=/mask-h2.icloud.com/\nserver=/use-application-dns.net/\n'
        fi
    } > "$_dmd_profile" || return 1

    /usr/sbin/dnsmasq --test --conf-file="$_dmd_profile" >/dev/null 2>&1 || {
        dmd_log "dnsmasq rejected profile $_dmd_mask for $_dmd_label."
        rm -f "$_dmd_profile" 2>/dev/null || true
        return 1
    }
    printf '%s\n' "$_dmd_map_line" >> "$DMD_STAGE/profiles.map" || return 1
    printf '%s' "$_dmd_listener_port"
}

dmd_build_and_install() {
    # Check a same-named UCI include before writing its target path. Never overwrite
    # an unrelated user's nftables snippet even if it happens to use our filename.
    if uci -q get "firewall.$DMD_INCLUDE" >/dev/null 2>&1; then
        dmd_include_is_owned || {
            dmd_log "Refusing per-device DNS activation because firewall include $DMD_INCLUDE is not owned by DNS Manager."
            return 1
        }
    fi
    command -v fw4 >/dev/null 2>&1 || { dmd_log "fw4 is unavailable."; return 1; }
    [ -x /usr/sbin/dnsmasq ] || { dmd_log "dnsmasq is unavailable."; return 1; }

    dmd_cleanup_stage
    DMD_STAGE="$(mktemp -d /tmp/dns-manager-device-dns.stage.XXXXXX 2>/dev/null)" || return 1
    mkdir -p "$DMD_STAGE/profiles" "$DMD_BASE" "$(dirname "$DMD_NFT")" /var/run/dns-manager-device-dns || { dmd_cleanup_stage; return 1; }
    : > "$DMD_STAGE/profiles.map"
    : > "$DMD_STAGE/nft.rules"

    SLOT_1=""; SLOT_2=""; SLOT_3=""; SLOT_4=""; SLOT_5=""; SLOT_6=""; SLOT_RU=""
    PORT_1=""; PORT_2=""; PORT_3=""; PORT_4=""; PORT_5=""; PORT_6=""; PORT_RU=""
    [ ! -r "$DMD_MANAGER_CONFIG" ] || . "$DMD_MANAGER_CONFIG" || { dmd_cleanup_stage; return 1; }

    DMD_LAN_DEV="$(uci -q get network.lan.device 2>/dev/null || true)"
    [ -n "$DMD_LAN_DEV" ] || DMD_LAN_DEV="br-lan"
    case "$DMD_LAN_DEV" in ''|*[!A-Za-z0-9_.:-]*) dmd_cleanup_stage; return 1 ;; esac

    DMD_ACTIVE=0
    : > "$DMD_STAGE/nft.rules"

    if [ -r "$DMD_ASSIGNMENTS" ]; then
        while IFS='|' read -r DMD_MAC DMD_RAW_SLOTS DMD_EXTRA; do
            DMD_MAC="$(printf '%s' "$DMD_MAC" | tr 'A-F' 'a-f')"
            [ -n "$DMD_MAC" ] || continue
            dmd_valid_mac "$DMD_MAC" || continue
            [ -z "$DMD_EXTRA" ] || continue
            DMD_SLOTS="$(dmd_normalize_slots "$DMD_RAW_SLOTS" 2>/dev/null || true)"
            [ -n "$DMD_SLOTS" ] || continue
            DMD_LISTENER_PORT="$(dmd_ensure_profile "$DMD_SLOTS" "device $DMD_MAC" 2>/dev/null || true)"
            case "$DMD_LISTENER_PORT" in ''|*[!0-9]*)
                dmd_log "Device $DMD_MAC has no usable DoH profile; it will use the normal LAN DNS path."
                continue
                ;;
            esac

            printf 'iifname "%s" ether saddr %s udp dport 53 redirect to :%s\n' "$DMD_LAN_DEV" "$DMD_MAC" "$DMD_LISTENER_PORT" >> "$DMD_STAGE/nft.rules"
            printf 'iifname "%s" ether saddr %s tcp dport 53 redirect to :%s\n' "$DMD_LAN_DEV" "$DMD_MAC" "$DMD_LISTENER_PORT" >> "$DMD_STAGE/nft.rules"
            DMD_ACTIVE=$((DMD_ACTIVE + 1))
        done < "$DMD_ASSIGNMENTS"
    fi

    if [ "$DMD_ACTIVE" -gt 0 ]; then
        mv "$DMD_STAGE/nft.rules" "$DMD_STAGE/device-rules.nft" || { dmd_cleanup_stage; return 1; }
    else
        rm -f "$DMD_STAGE/nft.rules"
    fi

    rm -rf "$DMD_BASE/profiles.new" "$DMD_BASE/profiles.old" 2>/dev/null || true
    [ ! -d "$DMD_BASE/profiles" ] || mv "$DMD_BASE/profiles" "$DMD_BASE/profiles.old" || { dmd_cleanup_stage; return 1; }
    mv "$DMD_STAGE/profiles" "$DMD_BASE/profiles" || {
        [ ! -d "$DMD_BASE/profiles.old" ] || mv "$DMD_BASE/profiles.old" "$DMD_BASE/profiles" 2>/dev/null || true
        dmd_cleanup_stage
        return 1
    }

    if [ -f "$DMD_STAGE/device-rules.nft" ]; then
        DMD_NFT_TMP="$(mktemp "$DMD_NFT.tmp.XXXXXX" 2>/dev/null)" || { dmd_cleanup_stage; return 1; }
        cp "$DMD_STAGE/device-rules.nft" "$DMD_NFT_TMP" || { rm -f "$DMD_NFT_TMP"; dmd_cleanup_stage; return 1; }
        chmod 0644 "$DMD_NFT_TMP" 2>/dev/null || true
        mv -f "$DMD_NFT_TMP" "$DMD_NFT" || { dmd_cleanup_stage; return 1; }
        dmd_configure_include || { dmd_cleanup_stage; return 1; }
    else
        dmd_remove_include || { dmd_cleanup_stage; return 1; }
    fi

    rm -rf "$DMD_BASE/profiles.old" 2>/dev/null || true
    rm -f "$DMD_STAGE/profiles.map" "$DMD_STAGE/nft.rules" "$DMD_STAGE/fw4-check.nft" 2>/dev/null || true
    dmd_cleanup_stage
    return 0
}

stop_service() {
    # Never leave clients redirected to local ports after these dnsmasq listeners stop.
    dmd_remove_include >/dev/null 2>&1 || true
}

start_service() {
    if ! dmd_build_and_install; then
        dmd_fail_open
        return 1
    fi
    for DMD_PROFILE in "$DMD_BASE"/profiles/profile_*.conf; do
        [ -f "$DMD_PROFILE" ] || continue
        DMD_NAME="${DMD_PROFILE##*/}"
        DMD_NAME="${DMD_NAME%.conf}"
        procd_open_instance "$DMD_NAME"
        procd_set_param command /usr/sbin/dnsmasq --keep-in-foreground --conf-file="$DMD_PROFILE"
        procd_set_param respawn 3600 5 5
        procd_close_instance
    done
}

reload_service() {
    /etc/init.d/dns-manager-device-dns stop >/dev/null 2>&1 || true
    /etc/init.d/dns-manager-device-dns start
}
EOF_DEVICE_DNS_SERVICE
    chmod 0755 /etc/init.d/dns-manager-device-dns || return 1
    /etc/init.d/dns-manager-device-dns enable >/dev/null 2>&1 || return 1
    rm -f /etc/nftables.d/90-dns-manager-device-dns.nft /etc/nftables.d/90-dns-manager-device-dns.nft.tmp.* 2>/dev/null || true
    rm -f /etc/dns-manager/config/device-dns-default.conf 2>/dev/null || true
    /etc/init.d/firewall reload >/dev/null 2>&1 || true
    if ! /etc/init.d/dns-manager-device-dns restart >/dev/null 2>&1; then
        say "ПРЕДУПРЕЖДЕНИЕ: не удалось запустить проверку привязок DNS по устройствам; они остаются без активных правил."
    fi

    _menu_stage="${MENU_FILE}.new.$$"
    cat > "$_menu_stage" <<'EOF_MENU'
{
  "admin/services/dns-manager": {
    "title": "DNS Manager",
    "order": 71,
    "action": {
      "type": "alias",
      "path": "admin/services/dns-manager/dashboard"
    },
    "depends": {
      "acl": [ "luci-app-dns-manager" ]
    }
  },
  "admin/services/dns-manager/dashboard": {
    "title": "Обзор",
    "order": 10,
    "action": { "type": "view", "path": "dns-manager/dashboard" }
  },
  "admin/services/dns-manager/doh": {
    "title": "Защищённый DNS",
    "order": 20,
    "action": { "type": "view", "path": "dns-manager/doh" }
  },
  "admin/services/dns-manager/slots": {
    "title": "DNS-серверы",
    "order": 25,
    "action": { "type": "view", "path": "dns-manager/slots" }
  },
  "admin/services/dns-manager/devices": {
    "title": "Устройства",
    "order": 27,
    "action": { "type": "view", "path": "dns-manager/devices" }
  },
  "admin/services/dns-manager/network": {
    "title": "Сеть",
    "order": 30,
    "action": { "type": "view", "path": "dns-manager/network" }
  },
  "admin/services/dns-manager/time": {
    "title": "Время",
    "order": 40,
    "action": { "type": "view", "path": "dns-manager/time" }
  },
  "admin/services/dns-manager/catalog": {
    "title": "Каталог DNS",
    "order": 50,
    "action": { "type": "view", "path": "dns-manager/catalog" }
  },
  "admin/services/dns-manager/log": {
    "title": "Журнал",
    "order": 80,
    "action": { "type": "view", "path": "dns-manager/log" }
  }
}
EOF_MENU

    cat > "$ACL_FILE" <<'EOF_ACL'
{
  "luci-app-dns-manager": {
    "description": "DNS Manager native LuCI interface",
    "read": {
      "ubus": {
        "dns_manager": [ "diagnose_domain", "local_dns_records", "dnscrypt_test", "dnscrypt_log", "system_dns_test", "status", "runtime", "connectivity", "doh_status", "network_status", "lan_devices", "time_status", "page_meta", "catalog", "job", "job_status", "multi", "log", "update_check", "uninstall_status" ]
      }
    },
    "write": {
      "ubus": {
        "dns_manager": [ "probe_upstream", "dnscrypt_latencies", "dnscrypt_cancel", "test_page", "test_page_cancel", "switch_engine", "set_profile", "set_regional", "reset_dns", "set_slot", "set_slot_domains", "set_dns_query_mode", "set_slot_order", "set_device_dns", "set_cache", "save_local_dns_record", "delete_local_dns_record", "add_custom_dns", "delete_custom_dns", "set_setting", "set_bootstrap", "set_watchdog_setting", "set_watchdog_settings", "set_ntp", "set_test_age", "test_all", "test_current", "test_one", "test_system", "test_combined", "update", "update_manager", "update_hdp", "update_catalog", "update_all", "update_background", "uninstall" ]
      }
    }
  }
}
EOF_ACL

    BACKEND_STAGE="${BACKEND_FILE}.new.$$"
    rm -f "$BACKEND_STAGE" 2>/dev/null || true
    cat > "$BACKEND_STAGE" <<'EOF_RPC'
#!/bin/sh
# DNS Manager LuCI rpcd plugin
# Lightweight read path for dashboard; mutations and DNS tests use the
# authoritative /usr/bin/dns-manager backend through a strict allowlist.

MANAGER="/usr/bin/dns-manager"
MANAGER_PATH="$MANAGER"
CONFIG_FILE="/etc/dns-manager/config/manager.conf"
CATALOG_FILE="/etc/dns-manager/config/dns-catalog.conf"
CUSTOM_CATALOG_FILE="/etc/dns-manager/config/dns-custom-catalog.conf"
STATE_DIR="/var/run/dns-manager"
PERSIST_STATE_DIR="/etc/dns-manager/state"
RUNTIME_DIR="/var/run/dns-manager-luci"
JOB_DIR="$RUNTIME_DIR/jobs"
# Hard wall-clock limits for persistent background jobs.
JOB_MAX_AGE_PROFILE=900
JOB_MAX_AGE_TEST_ALL=1800
JOB_MAX_AGE_TEST_CURRENT=300
JOB_MAX_AGE_TEST_ONE=60
CHECK_DIR="$RUNTIME_DIR/checks"
TMP_ROOT="$RUNTIME_DIR/tmp"
UPDATE_STATE="/etc/dns-manager-luci/update.state"
UPDATE_CHECK_LOCK="$RUNTIME_DIR/update-check.lock"
COMPANION_URL="$(sed -n 's/^source=//p' /etc/dns-manager-luci/version 2>/dev/null | head -n1)"
case "$COMPANION_URL" in
    https://raw.githubusercontent.com/PoTuStoronu222/DNS-Manager/*/dns-manager-luci.sh) _dm_ref="${COMPANION_URL#https://raw.githubusercontent.com/PoTuStoronu222/DNS-Manager/}"; _dm_ref="${_dm_ref%/dns-manager-luci.sh}";;
    *) _dm_ref=main;;
esac
case "$_dm_ref" in ''|/*|*//*|*..*|*[!A-Za-z0-9._/-]*) _dm_ref=main;; esac
DM_SOURCE_BASE="https://raw.githubusercontent.com/PoTuStoronu222/DNS-Manager/$_dm_ref"
COMPANION_URL="$DM_SOURCE_BASE/dns-manager-luci.sh"
VERSION_FILE="/etc/dns-manager-luci/version"
VIEW_FILE="$VIEW_DIR/dashboard.js"
SELF_VERSION="3.30.193"

umask 077
if [ "${1:-}" != "call" ] || [ "${2:-}" != "runtime" ]; then
    mkdir -p "$RUNTIME_DIR" "$JOB_DIR" "$CHECK_DIR" "$TMP_ROOT" 2>/dev/null || exit 1
fi

acquire_runtime_lock() {
    _lock="$1"
    _parent="${_lock%/*}"
    mkdir -p "$_parent" 2>/dev/null || return 1
    if mkdir "$_lock" 2>/dev/null; then
        printf '%s\n' "$$" > "$_lock/pid" 2>/dev/null || true
        return 0
    fi
    _pid="$(cat "$_lock/pid" 2>/dev/null)"
    case "$_pid" in ''|*[!0-9]*) _pid="" ;; esac
    if [ -n "$_pid" ] && kill -0 "$_pid" 2>/dev/null; then
        return 1
    fi
    rm -rf "$_lock" 2>/dev/null || true
    mkdir "$_lock" 2>/dev/null || return 1
    printf '%s\n' "$$" > "$_lock/pid" 2>/dev/null || true
    return 0
}
release_runtime_lock() {
    [ -n "${1:-}" ] || return 0
    rm -rf "$1" 2>/dev/null || true
}
json_update_state() {
    case "$1" in
        *'"ok":true,"updated":true'*) printf '%s' updated ;;
        *'"ok":true,"updated":false'*) printf '%s' current ;;
        *'"ok":false'*) printf '%s' error ;;
        *) printf '%s' unknown ;;
    esac
}
json_quote() {
    case "$1" in
        *[!a-zA-Z0-9_./:@+-]*) ;;
        *) printf '"%s"' "$1"; return ;;
    esac
    printf '"'
    printf '%s' "$1" | awk '
        NR > 1 { printf "\\n" }
        {
            for (i = 1; i <= length($0); i++) {
                c = substr($0, i, 1)
                if (c == "\\") printf "\\\\"
                else if (c == "\"") printf "\\\""
                else if (c == "\t") printf "\\t"
                else if (c == "\r") printf " "
                else printf "%s", c
            }
        }
    '
    printf '"'
}
json_error() { printf '{"ok":false,"error":'; json_quote "$1"; printf '}'; }
json_ok() { printf '{"ok":true}'; }

jget() {
    _key="$1"
    [ -n "${INPUT:-}" ] || return 0
    if command -v jsonfilter >/dev/null 2>&1; then
        printf %s "$INPUT" | jsonfilter -q -e "@.$_key" 2>/dev/null || true
        return 0
    fi
    # Minimal fallback for this RPC's controlled scalar arguments.
    # Allowed keys are fixed by the rpcd list/call dispatch below.
    printf '%s\n' "$INPUT" | sed -n \
        -e 's/.*"'"$_key"'"[[:space:]]*:[[:space:]]*"\([^"\\]*\)".*/\1/p' \
        -e 's/.*"'"$_key"'"[[:space:]]*:[[:space:]]*\([0-9][0-9]*\).*/\1/p' | head -n1
}

manager_version() {
    [ -r "$MANAGER" ] || return 1
    sed -n 's/^[[:space:]]*VERSION=["'"'"']\([^"'"'"']*\)["'"'"'][[:space:]]*$/\1/p' "$MANAGER" 2>/dev/null | head -n1
}

manager_const_num() {
    _key="$1"
    _fallback="$2"
    case "$_key" in
        WATCHDOG_FAIL_THRESHOLD) _min=1; _max=5 ;;
        WATCHDOG_REPAIR_COOLDOWN) _min=300; _max=7200 ;;
        WATCHDOG_MAX_RESTARTS) _min=1; _max=5 ;;
        WATCHDOG_GUARD_INTERVAL) _min=900; _max=10800 ;;
        *) printf '%s' "$_fallback"; return 0 ;;
    esac
    _v="$(sed -n "s/^${_key}=\"\([0-9][0-9]*\)\"$/\1/p" "$CONFIG_FILE" 2>/dev/null | head -n1)"
    case "$_v" in
        ''|*[!0-9]*) printf '%s' "$_fallback" ;;
        *)
            if [ "$_v" -ge "$_min" ] 2>/dev/null && [ "$_v" -le "$_max" ] 2>/dev/null; then
                printf '%s' "$_v"
            else
                printf '%s' "$_fallback"
            fi
            ;;
    esac
}

watchdog_service_enabled() {
    grep -Fqx '* * * * * /usr/bin/dns-manager-watchdog >/dev/null 2>&1 # dm-watchdog' /etc/crontabs/root 2>/dev/null || grep -Fqx '*/2 * * * * /usr/bin/dns-manager-watchdog >/dev/null 2>&1 # dm-watchdog' /etc/crontabs/root 2>/dev/null
}
watchdog_service_running() {
    watchdog_service_enabled && /etc/init.d/cron running >/dev/null 2>&1
}
watchdog_loop_running() {
    watchdog_service_running
}

cfg_get() {
    _key="$1"
    [ -r "$CONFIG_FILE" ] || return 0
    awk -v k="$_key" 'BEGIN { q=sprintf("%c",39) } index($0,k"=")==1 { v=substr($0,length(k)+2); sub(/^"/,"",v); sub(/"$/,"",v); sub("^" q,"",v); sub(q "$","",v); print v; exit }' "$CONFIG_FILE" 2>/dev/null
}

catalog_field() {
    _id="$1"; _n="$2"
    for _cf_file in "$CATALOG_FILE" "$CUSTOM_CATALOG_FILE"; do
        [ -r "$_cf_file" ] || continue
        _cf_value="$(awk -F'|' -v id="$_id" -v n="$_n" '$1==id { if (n==2) print $2; else if (n==4) print $4; else if (n==5) print $5; exit }' "$_cf_file" 2>/dev/null)"
        [ -n "$_cf_value" ] && { printf '%s' "$_cf_value"; return 0; }
    done
    return 1
}

catalog_version() { sed -n 's/^# DNSCATVER=//p' "$CATALOG_FILE" 2>/dev/null | head -n1; }
catalog_revision() { sed -n 's/^# DNSCATREV=//p' "$CATALOG_FILE" 2>/dev/null | head -n1; }

catalog_url_normalize() {
    _cun_url="$(printf '%s' "$1" | sed 's/[[:space:]]//g')"
    # Normalize only a slash at the origin root. Keep path-ending slashes.
    case "$_cun_url" in
        https://*/*)
            _cun_authority_path="${_cun_url#https://}"
            _cun_path="${_cun_authority_path#*/}"
            [ -n "$_cun_path" ] || _cun_url="${_cun_url%/}"
            ;;
    esac
    printf '%s' "$_cun_url"
}
catalog_id_for_url() {
    _cui_url="$(catalog_url_normalize "$1")"
    [ -n "$_cui_url" ] || return 1
    for _cui_file in "$CATALOG_FILE" "$CUSTOM_CATALOG_FILE"; do
        [ -r "$_cui_file" ] || continue
        _cui_id="$(awk -F'|' -v u="$_cui_url" '
            function norm_url(x) {
                gsub(/[[:space:]]/, "", x)
                if (x ~ /^https:\/\/[^/]+\/$/) sub(/\/$/, "", x)
                return x
            }
            $1 !~ /^#/ && $1 != "" && $5 != "" && norm_url($5) == u { print $1; exit }
        ' "$_cui_file" 2>/dev/null)"
        [ -n "$_cui_id" ] && { printf '%s' "$_cui_id"; return 0; }
    done
    return 1
}


add_custom_dns_json() {
    if ! acquire_runtime_lock "$RUNTIME_DIR/custom-catalog.lock"; then
        json_error "Список пользовательских DNS уже изменяется"
        return
    fi
    # load_manager() sources backend functions into this shell; keep request values out
    # of its shared underscore-prefixed temporary-variable namespace.
    DNSMGR_ADD_CUSTOM_NAME="$(jget name)"
    DNSMGR_ADD_CUSTOM_URL="$(catalog_url_normalize "$(jget url)")"
    DNSMGR_ADD_CUSTOM_PROTOCOL="$(jget protocol 2>/dev/null || true)"
    case "$DNSMGR_ADD_CUSTOM_PROTOCOL" in ''|doh) DNSMGR_ADD_CUSTOM_PROTOCOL=doh;; dnscrypt) ;; *) release_runtime_lock "$RUNTIME_DIR/custom-catalog.lock"; json_error "Выберите DoH или DNSCrypt"; return;; esac
    if [ -z "$DNSMGR_ADD_CUSTOM_NAME" ] || [ -z "$DNSMGR_ADD_CUSTOM_URL" ]; then
        release_runtime_lock "$RUNTIME_DIR/custom-catalog.lock"
        json_error "Укажите название DNS и адрес или stamp"
        return
    fi
    _name_len="$(printf '%s' "$DNSMGR_ADD_CUSTOM_NAME" | wc -c | tr -d ' ')"
    _url_len="$(printf '%s' "$DNSMGR_ADD_CUSTOM_URL" | wc -c | tr -d ' ')"
    case "$_name_len" in ''|*[!0-9]*) _name_len=999;; esac
    case "$_url_len" in ''|*[!0-9]*) _url_len=999;; esac
    if [ "$_name_len" -gt 80 ] || printf '%s' "$DNSMGR_ADD_CUSTOM_NAME" | LC_ALL=C grep -q '[|[:cntrl:]]'; then
        release_runtime_lock "$RUNTIME_DIR/custom-catalog.lock"
        json_error "Название должно быть до 80 байт, без служебных символов и вертикальной черты"
        return
    fi
    if [ "$DNSMGR_ADD_CUSTOM_PROTOCOL" = dnscrypt ]; then
        _stamp_helper="${DNS_MANAGER_DNSCRYPT_HELPERS:-/usr/lib/dns-manager-luci/dnscrypt}/dns-manager-doh-stamp.sh"
        if [ "$_url_len" -gt 1031 ] || ! sh "$_stamp_helper" "$DNSMGR_ADD_CUSTOM_URL" >/dev/null 2>&1; then
            release_runtime_lock "$RUNTIME_DIR/custom-catalog.lock"
            json_error "Укажите корректный DNSCrypt stamp в формате sdns://"
            return
        fi
    elif [ "$_url_len" -gt 512 ] || ! printf '%s' "$DNSMGR_ADD_CUSTOM_URL" | LC_ALL=C grep -Eq '^https://(\[[0-9A-Fa-f:.]+\](:[0-9]{1,5})?|[A-Za-z0-9._~:@!$&()*+,;=%-]+)([/?#][A-Za-z0-9._~:/?#@!$&()*+,;=%-]*)?$'; then
        release_runtime_lock "$RUNTIME_DIR/custom-catalog.lock"
        json_error "Укажите корректный HTTPS URL DoH без пробелов и служебных символов"
        return
    fi
    if [ "$DNSMGR_ADD_CUSTOM_PROTOCOL" = doh ]; then
        _authority="$(printf '%s' "$DNSMGR_ADD_CUSTOM_URL" | sed -e 's|^https://||' -e 's|[/#?].*$||')"
        case "$_authority" in
            \[*)
                _authority_helper="${DNS_MANAGER_DNSCRYPT_HELPERS:-/usr/lib/dns-manager-luci/dnscrypt}/dns-manager-doh-stamp.sh"
                if ! sh "$_authority_helper" --ipv6-authority "$_authority" >/dev/null 2>&1; then
                    release_runtime_lock "$RUNTIME_DIR/custom-catalog.lock"
                    json_error "Укажите корректный IPv6 в квадратных скобках, например https://[2001:db8::1]/dns-query"
                    return
                fi ;;
            *)
                if ! printf '%s' "$_authority" | LC_ALL=C grep -Eq '^([A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?)(:[0-9]{1,5})?$'; then
                    release_runtime_lock "$RUNTIME_DIR/custom-catalog.lock"
                    json_error "В HTTPS URL указан некорректный адрес сервера"
                    return
                fi ;;
        esac
        case "$_authority" in
            \[*) ;; # The literal and its optional port were already validated.
            *:*)
                _port="$(printf '%s' "$_authority" | sed 's/^.*://')"
                case "$_port" in ''|*[!0-9]*) _port=0;; esac
                if [ "$_port" -lt 1 ] 2>/dev/null || [ "$_port" -gt 65535 ] 2>/dev/null; then
                    release_runtime_lock "$RUNTIME_DIR/custom-catalog.lock"
                    json_error "Порт в HTTPS URL должен быть от 1 до 65535"
                    return
                fi
                ;;
        esac
    fi
    load_manager || {
        release_runtime_lock "$RUNTIME_DIR/custom-catalog.lock"
        json_error "DNS Manager недоступен"
        return
    }
    _duplicate="$(catalog_id_for_url "$DNSMGR_ADD_CUSTOM_URL" 2>/dev/null || true)"
    if [ -z "$_duplicate" ] && [ "$DNSMGR_ADD_CUSTOM_PROTOCOL" = dnscrypt ]; then
        _native_catalog="${DNS_MANAGER_DNSCRYPT_CONFIG_DIR:-/etc/dns-manager/config}/dnscrypt-native-catalog.conf"
        [ -r "$_native_catalog" ] || _native_catalog="${DNS_MANAGER_DNSCRYPT_HELPERS:-/usr/lib/dns-manager-luci/dnscrypt}/dns-manager-dnscrypt-catalog.conf"
        _duplicate="$(awk -F'|' -v stamp="$DNSMGR_ADD_CUSTOM_URL" '$1 !~ /^#/ && $5 == stamp {print $1; exit}' "$_native_catalog" 2>/dev/null || true)"
    fi
    if [ -n "$_duplicate" ]; then
        _duplicate_name="$(catalog_field "$_duplicate" 4 2>/dev/null || true)"
        [ -n "$_duplicate_name" ] || _duplicate_name="$_duplicate"
        release_runtime_lock "$RUNTIME_DIR/custom-catalog.lock"
        json_error "Этот DNS уже есть в каталоге: $_duplicate_name"
        return
    fi
    mkdir -p "$(dirname "$CUSTOM_CATALOG_FILE")" 2>/dev/null || {
        release_runtime_lock "$RUNTIME_DIR/custom-catalog.lock"
        json_error "Не удалось создать каталог пользовательских DNS"
        return
    }
    [ -f "$CUSTOM_CATALOG_FILE" ] || : > "$CUSTOM_CATALOG_FILE"
    chmod 600 "$CUSTOM_CATALOG_FILE" 2>/dev/null || true
    _n=1
    while [ "$_n" -le 999 ]; do
        _id="$(printf 'custom_%03d' "$_n")"
        [ -z "$(dns_cat "$_id" 2>/dev/null || true)" ] && break
        _n=$((_n + 1))
    done
    if [ "$_n" -gt 999 ]; then
        release_runtime_lock "$RUNTIME_DIR/custom-catalog.lock"
        json_error "Достигнут лимит пользовательских DNS"
        return
    fi
    _tmp="$(mktemp "$CUSTOM_CATALOG_FILE.tmp.XXXXXX" 2>/dev/null || true)"
    if [ -z "$_tmp" ]; then
        release_runtime_lock "$RUNTIME_DIR/custom-catalog.lock"
        json_error "Не удалось подготовить файл пользовательских DNS"
        return
    fi
    cat "$CUSTOM_CATALOG_FILE" > "$_tmp" 2>/dev/null || : > "$_tmp"
    if [ "$DNSMGR_ADD_CUSTOM_PROTOCOL" = dnscrypt ]; then
        printf '%s|custom|dnscrypt|%s|%s|any|USER\n' "$_id" "$DNSMGR_ADD_CUSTOM_NAME" "$DNSMGR_ADD_CUSTOM_URL" >> "$_tmp" || {
            rm -f "$_tmp" 2>/dev/null || true
            release_runtime_lock "$RUNTIME_DIR/custom-catalog.lock"
            json_error "Не удалось записать пользовательский DNSCrypt"
            return
        }
    else
        printf '%s|custom|custom|%s|%s|manual|USER\n' "$_id" "$DNSMGR_ADD_CUSTOM_NAME" "$DNSMGR_ADD_CUSTOM_URL" >> "$_tmp" || {
        rm -f "$_tmp" 2>/dev/null || true
        release_runtime_lock "$RUNTIME_DIR/custom-catalog.lock"
        json_error "Не удалось записать пользовательский DNS"
        return
        }
    fi
    chmod 600 "$_tmp" 2>/dev/null || true
    mv -f "$_tmp" "$CUSTOM_CATALOG_FILE" || {
        rm -f "$_tmp" 2>/dev/null || true
        release_runtime_lock "$RUNTIME_DIR/custom-catalog.lock"
        json_error "Не удалось сохранить пользовательский DNS"
        return
    }
    release_runtime_lock "$RUNTIME_DIR/custom-catalog.lock"
    printf '{"ok":true,"id":'; json_quote "$_id"
    printf ',"name":'; json_quote "$DNSMGR_ADD_CUSTOM_NAME"
    printf ',"url":'; json_quote "$DNSMGR_ADD_CUSTOM_URL"
    printf ',"protocol":'; json_quote "$DNSMGR_ADD_CUSTOM_PROTOCOL"
    printf '}'
}

delete_custom_dns_json() {
    DNSMGR_DCD_ID="$(jget id)"
    case "$DNSMGR_DCD_ID" in custom_[0-9][0-9][0-9]) ;; *) json_error "Можно удалять только пользовательские DNS"; return;; esac
    if ! acquire_runtime_lock "$RUNTIME_DIR/custom-catalog.lock"; then
        json_error "Список пользовательских DNS уже изменяется"
        return
    fi
    load_manager || { release_runtime_lock "$RUNTIME_DIR/custom-catalog.lock"; json_error "DNS Manager недоступен"; return; }
    if ! awk -F"|" -v id="$DNSMGR_DCD_ID" '$1==id {found=1} END {exit !found}' "$CUSTOM_CATALOG_FILE" 2>/dev/null; then
        release_runtime_lock "$RUNTIME_DIR/custom-catalog.lock"
        json_error "Пользовательский DNS не найден"
        return
    fi
    if ! acquire_test_lock; then
        release_runtime_lock "$RUNTIME_DIR/custom-catalog.lock"
        json_error "Проверка DNS выполняется. Дождитесь её завершения и повторите удаление"
        return
    fi
    for DNSMGR_DCD_SLOT in 1 2 3 4 5 6 RU; do
        DNSMGR_DCD_ASSIGNED="$(cfg_get "SLOT_$DNSMGR_DCD_SLOT" 2>/dev/null || true)"
        if [ "$DNSMGR_DCD_ASSIGNED" = "$DNSMGR_DCD_ID" ]; then
            release_test_lock
            release_runtime_lock "$RUNTIME_DIR/custom-catalog.lock"
            json_error "DNS назначен в слоте $DNSMGR_DCD_SLOT. Сначала замените DNS в этом слоте"
            return
        fi
    done
    DNSMGR_DCD_STATE_FILE="${CFG_DIR:-/etc/dns-manager/config}/dnscrypt-profile.state"
    if grep -Fqx "server=$DNSMGR_DCD_ID|$(catalog_field "$DNSMGR_DCD_ID" 5 2>/dev/null || true)" "$DNSMGR_DCD_STATE_FILE" 2>/dev/null ||
       grep -Fqx "available=$DNSMGR_DCD_ID|$(catalog_field "$DNSMGR_DCD_ID" 5 2>/dev/null || true)" "$DNSMGR_DCD_STATE_FILE" 2>/dev/null; then
        release_test_lock
        release_runtime_lock "$RUNTIME_DIR/custom-catalog.lock"
        json_error "DNSCrypt-сервер добавлен в активный набор. Сначала уберите его из набора DNSCrypt"
        return
    fi
    DNSMGR_DCD_TMP="$(mktemp "$CUSTOM_CATALOG_FILE.delete.XXXXXX" 2>/dev/null || true)"
    if [ -z "$DNSMGR_DCD_TMP" ]; then
        release_test_lock
        release_runtime_lock "$RUNTIME_DIR/custom-catalog.lock"
        json_error "Не удалось подготовить удаление пользовательского DNS"
        return
    fi
    if ! awk -F"|" -v id="$DNSMGR_DCD_ID" '$1!=id {print} $1==id {found=1} END {if(!found) exit 1}' "$CUSTOM_CATALOG_FILE" > "$DNSMGR_DCD_TMP"; then
        rm -f "$DNSMGR_DCD_TMP" 2>/dev/null || true
        release_test_lock
        release_runtime_lock "$RUNTIME_DIR/custom-catalog.lock"
        json_error "Не удалось прочитать пользовательский каталог DNS"
        return
    fi
    chmod 600 "$DNSMGR_DCD_TMP" 2>/dev/null || true
    if ! mv -f "$DNSMGR_DCD_TMP" "$CUSTOM_CATALOG_FILE"; then
        rm -f "$DNSMGR_DCD_TMP" 2>/dev/null || true
        release_test_lock
        release_runtime_lock "$RUNTIME_DIR/custom-catalog.lock"
        json_error "Не удалось сохранить изменения пользовательского каталога DNS"
        return
    fi
    for DNSMGR_DCD_RESULTS in "$STATE_DIR/dns-test-results.conf" "$PERSIST_STATE_DIR/dns-test-results.conf"; do
        [ -f "$DNSMGR_DCD_RESULTS" ] || continue
        DNSMGR_DCD_RESULT_TMP="$(mktemp "$DNSMGR_DCD_RESULTS.tmp.XXXXXX" 2>/dev/null || true)"
        [ -n "$DNSMGR_DCD_RESULT_TMP" ] || continue
        if awk -F"|" -v id="$DNSMGR_DCD_ID" '$1!=id {print}' "$DNSMGR_DCD_RESULTS" > "$DNSMGR_DCD_RESULT_TMP" && mv -f "$DNSMGR_DCD_RESULT_TMP" "$DNSMGR_DCD_RESULTS"; then
            chmod 600 "$DNSMGR_DCD_RESULTS" 2>/dev/null || true
        else
            rm -f "$DNSMGR_DCD_RESULT_TMP" 2>/dev/null || true
        fi
    done
    rm -f "$CHECK_DIR/$DNSMGR_DCD_ID" 2>/dev/null || true
    release_test_lock
    release_runtime_lock "$RUNTIME_DIR/custom-catalog.lock"
    printf '{"ok":true,"id":'; json_quote "$DNSMGR_DCD_ID"; printf '}'
}

read_installed_luci_version() {
    _v=""
    # The view is the code that LuCI actually loads, so it is the authoritative
    # installed-version marker. Persistent markers are only fallbacks for
    # partially migrated/legacy installations.
    [ -r "$VIEW_FILE" ] && _v="$(sed -n 's|^// DNS Manager LuCI version: *||p' "$VIEW_FILE" 2>/dev/null | head -n1)"
    [ -n "$_v" ] || [ ! -r "$VERSION_FILE" ] || _v="$(sed -n 's/^version=//p' "$VERSION_FILE" 2>/dev/null | head -n1)"
    [ -n "$_v" ] || [ ! -r "/etc/dns-manager/config/luci-state.conf" ] || _v="$(sed -n 's/^version=//p' /etc/dns-manager/config/luci-state.conf 2>/dev/null | head -n1)"
    [ -n "$_v" ] || _v="$SELF_VERSION"
    printf '%s' "$_v"
}

version_gt() {
    _a="$1"; _b="$2"
    awk -F. -v a="$_a" -v b="$_b" 'BEGIN { split(a,A,"."); split(b,B,"."); for(i=1;i<=5;i++){ ai=(A[i]==""?0:A[i]+0); bi=(B[i]==""?0:B[i]+0); if(ai>bi){print 1;exit} if(ai<bi){print 0;exit} } print 0 }'
}

fetch_raw_url() {
    _out="$1"; _url="$2"
    rm -f "$_out" 2>/dev/null || true
    _cb="$(date +%s 2>/dev/null || printf 0)-$$"
    case "$_url" in
        *\?*) _fetch_url="$_url&_dmcb=$_cb" ;;
        *) _fetch_url="$_url?_dmcb=$_cb" ;;
    esac
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --connect-timeout 4 --max-time 20 -H "Cache-Control: no-cache" -H "Pragma: no-cache" -o "$_out" "$_fetch_url" >/dev/null 2>&1
    elif command -v wget >/dev/null 2>&1; then
        wget -q -T 20 --header="Cache-Control: no-cache" --header="Pragma: no-cache" -O "$_out" "$_fetch_url" >/dev/null 2>&1
    elif command -v uclient-fetch >/dev/null 2>&1; then
        uclient-fetch -q -O "$_out" "$_fetch_url" >/dev/null 2>&1
    else
        return 1
    fi
    [ -s "$_out" ] || return 1
    [ "$(wc -c < "$_out" 2>/dev/null | tr -d ' ')" -le 2097152 ] 2>/dev/null || return 1
    return 0
}

fetch_url() (
    target="$1"
    attempt=1
    while [ "$attempt" -le 2 ]; do
        rm -f "$target" || return 1
        limit=20
        [ "$attempt" = 1 ] || limit=10
        cache_key="$(date +%s 2>/dev/null || printf 0)-$$-$attempt"
        case "$COMPANION_URL" in
            *\?*) url="$COMPANION_URL&_dmcb=$cache_key" ;;
            *) url="$COMPANION_URL?_dmcb=$cache_key" ;;
        esac
        rc=0
        if command -v curl >/dev/null 2>&1; then
            curl -fsSL --connect-timeout 5 --max-time "$limit" -H 'User-Agent: DNS-Manager-LuCI' -H 'Cache-Control: no-cache' -o "$target" "$url" >/dev/null 2>&1 || rc=$?
        elif command -v wget >/dev/null 2>&1; then
            wget -q -T "$limit" --header='User-Agent: DNS-Manager-LuCI' --header='Cache-Control: no-cache' -O "$target" "$url" >/dev/null 2>&1 || rc=$?
        elif command -v uclient-fetch >/dev/null 2>&1; then
            uclient-fetch -q -T "$limit" -O "$target" "$url" >/dev/null 2>&1 || rc=$?
        else
            return 1
        fi
        if [ "$rc" = 0 ] && [ -s "$target" ]; then
            size="$(wc -c < "$target" 2>/dev/null | tr -d ' ')"
            if [ "$size" -le 2097152 ] 2>/dev/null; then return 0; fi
            rm -f "$target"
            return 2
        fi
        attempt=$((attempt + 1))
    done
    rm -f "$target"
    return 1
)
validate_candidate() {
    _f="$1"
    head -n1 "$_f" 2>/dev/null | grep -q '^#!/bin/sh$' || return 1
    grep -Fq '# DNS Manager LuCI companion' "$_f" 2>/dev/null || return 1
    grep -Fq '/usr/libexec/rpcd/dns_manager' "$_f" 2>/dev/null || return 1
    grep -Eq 'admin/services/dns-manager|admin/services/dns_manager' "$_f" 2>/dev/null || return 1
    grep -Fq '"update_check"' "$_f" 2>/dev/null || return 1
    grep -Fq 'Version:' "$_f" 2>/dev/null || return 1
    sh -n "$_f" >/dev/null 2>&1 || return 1
    return 0
}

update_check_json_luci() {
    UPDATE_CHECK_LUCI_OK=0
    _installed="$(read_installed_luci_version)"
    _tmp="$TMP_ROOT/companion-check.$$"
    if ! fetch_url "$_tmp"; then
        rm -f "$_tmp" 2>/dev/null || true
        _ts="$(date +%s 2>/dev/null || printf 0)"
        _state_tmp="$UPDATE_STATE.tmp.$$"
        if [ -r "$UPDATE_STATE" ]; then sed '/^installed=/d;/^latest=/d;/^available=/d;/^checked_at=/d;/^error=/d' "$UPDATE_STATE" > "$_state_tmp" 2>/dev/null || true; else : > "$_state_tmp"; fi
        printf 'installed=%s\nlatest=\navailable=0\nchecked_at=%s\nerror=%s\n' "$_installed" "$_ts" "Не удалось получить DNS Manager LuCI с GitHub" >> "$_state_tmp"
        mv "$_state_tmp" "$UPDATE_STATE" 2>/dev/null || rm -f "$_state_tmp" 2>/dev/null || true
        printf '{"ok":false,"installed_version":'; json_quote "$_installed"; printf ',"latest_version":"","available":false,"checked_at":%s,"error":' "$_ts"; json_quote "Не удалось получить DNS Manager LuCI с GitHub"; printf '}'
        return 0
    fi
    if ! validate_candidate "$_tmp"; then
        rm -f "$_tmp" 2>/dev/null || true
        _ts="$(date +%s 2>/dev/null || printf 0)"
        _state_tmp="$UPDATE_STATE.tmp.$$"
        if [ -r "$UPDATE_STATE" ]; then sed '/^installed=/d;/^latest=/d;/^available=/d;/^checked_at=/d;/^error=/d' "$UPDATE_STATE" > "$_state_tmp" 2>/dev/null || true; else : > "$_state_tmp"; fi
        printf 'installed=%s\nlatest=\navailable=0\nchecked_at=%s\nerror=%s\n' "$_installed" "$_ts" "Полученный файл DNS Manager LuCI не прошёл проверку" >> "$_state_tmp"
        mv "$_state_tmp" "$UPDATE_STATE" 2>/dev/null || rm -f "$_state_tmp" 2>/dev/null || true
        printf '{"ok":false,"installed_version":'; json_quote "$_installed"; printf ',"latest_version":"","available":false,"checked_at":%s,"error":' "$_ts"; json_quote "Полученный файл DNS Manager LuCI не прошёл проверку"; printf '}'
        return 0
    fi
    _latest="$(sed -n 's/^# Version:[[:space:]]*//p' "$_tmp" 2>/dev/null | head -n1)"
    UPDATE_CHECK_LUCI_OK=1
    _available=0
    [ -n "$_latest" ] && [ "$(version_gt "$_latest" "$_installed")" = 1 ] && _available=1
    _ts="$(date +%s 2>/dev/null || printf 0)"
    {
        printf 'installed=%s\n' "$_installed"
        printf 'latest=%s\n' "$_latest"
        printf 'available=%s\n' "$_available"
        printf 'checked_at=%s\n' "$_ts"
        printf 'error=\n'
    } > "${UPDATE_STATE}.tmp.$$" 2>/dev/null || true
    [ -s "${UPDATE_STATE}.tmp.$$" ] && mv "${UPDATE_STATE}.tmp.$$" "$UPDATE_STATE" 2>/dev/null || rm -f "${UPDATE_STATE}.tmp.$$" 2>/dev/null || true
    rm -f "$_tmp" 2>/dev/null || true
    printf '{"ok":true,"installed_version":'; json_quote "$_installed"; printf ',"latest_version":'; json_quote "$_latest"; printf ',"available":%s,"checked_at":%s}' "$_available" "$_ts"
}

catalog_cached_update_available() {
    # A cached check can predate installation of the very revision it found.
    if [ "$1" = 1 ] && [ "$2" = 1 ] && [ -n "$3" ] && [ "$3" = "$6" ]; then
        case "$4:$7" in
            *[!0-9:]*|:*|*:) ;;
            *) if [ "$7" -gt "$4" ] 2>/dev/null; then printf 0; return; fi ;;
        esac
    fi
    # Only clear its flag when all published metadata matches the local file.
    if [ "$1" = 1 ] && [ "$2" = 1 ] && [ -n "$3" ] && [ -n "$4" ] &&
       [ "$5" != 0 ] && [ -n "$5" ] && [ "$3" = "$6" ] && [ "$4" = "$7" ] && [ "$5" = "$8" ]; then
        printf 0
    else
        printf '%s' "$1"
    fi
}
version_check_phase() {
    [ "${DNSMGR_WORK_JOB:-}" != version ] || job_write version phase "$1" || true
}

component_update_check() {
    version_check_phase manager
    UPDATE_CHECK_COMPONENTS_OK=1
    _ts="$(date +%s 2>/dev/null || printf 0)"
    _manager_installed="$(manager_version 2>/dev/null || true)"
    _manager_latest=""; _manager_available=0; _manager_ok=0; _manager_error=""
    _tmp="$TMP_ROOT/manager-check.$$"
    if [ -z "$_manager_installed" ]; then
        _manager_error="DNS Manager не найден на роутере"
        UPDATE_CHECK_COMPONENTS_OK=0
    elif { [ "$(uci -q get dns-manager.global.active_engine 2>/dev/null)" = dnscrypt-proxy2 ] &&
           fetch_raw_url "$_tmp" "$DM_SOURCE_BASE/dns-manager.sh"; } ||
         { [ "$(uci -q get dns-manager.global.active_engine 2>/dev/null)" != dnscrypt-proxy2 ] &&
           fetch_raw_url "$_tmp" "$DM_SOURCE_BASE/dns-manager.sh"; }; then
        _manager_latest="$(sed -n 's/^VERSION="\([^"]*\)"$/\1/p' "$_tmp" 2>/dev/null | head -n1)"
        if [ -n "$_manager_latest" ]; then
            _manager_ok=1
            [ "$(version_gt "$_manager_latest" "$_manager_installed")" = 1 ] && _manager_available=1
        else
            _manager_error="в файле DNS Manager не найдена версия"
            UPDATE_CHECK_COMPONENTS_OK=0
        fi
    else
        _manager_error="не удалось получить DNS Manager с GitHub"
        UPDATE_CHECK_COMPONENTS_OK=0
    fi
    rm -f "$_tmp" 2>/dev/null || true

    version_check_phase catalog
    _catalog_latest=""; _catalog_latest_rev=""; _catalog_latest_total=0; _catalog_available=0; _catalog_ok=0; _catalog_error=""
    _tmp="$TMP_ROOT/catalog-check.$$"
    if fetch_raw_url "$_tmp" "$DM_SOURCE_BASE/catalogs/dns-8.8-FULL-CONFIG-CLEAN.conf"; then
        _catalog_latest="$(sed -n 's/^# DNSCATVER=//p' "$_tmp" 2>/dev/null | head -n1)"
        _catalog_latest_rev="$(sed -n 's/^# DNSCATREV=//p' "$_tmp" 2>/dev/null | head -n1)"
        _catalog_latest_total="$(grep -v '^#' "$_tmp" 2>/dev/null | grep -c '^[^|][^|]*|' 2>/dev/null || printf 0)"
        if [ -n "$_catalog_latest" ]; then
            _catalog_ok=1
        else
            _catalog_error="полученный каталог DNS не содержит версии"
            UPDATE_CHECK_COMPONENTS_OK=0
        fi
        _local_rev="$(sed -n 's/^# DNSCATREV=//p' "$CATALOG_FILE" 2>/dev/null | head -n1)"
        _local_total="$(grep -v '^#' "$CATALOG_FILE" 2>/dev/null | grep -c '^[^|][^|]*|' 2>/dev/null || printf 0)"
        _catalog_same=0
        _remote_body="$TMP_ROOT/catalog-remote-body.$$"
        _local_body="$TMP_ROOT/catalog-local-body.$$"
        sed '/^[[:space:]]*#/d;/^[[:space:]]*$/d' "$_tmp" > "$_remote_body" 2>/dev/null || true
        if [ -r "$CATALOG_FILE" ]; then
            sed '/^[[:space:]]*#/d;/^[[:space:]]*$/d' "$CATALOG_FILE" > "$_local_body" 2>/dev/null || true
            if cmp -s "$_remote_body" "$_local_body" 2>/dev/null; then _catalog_same=1; fi
        fi
        if [ "$_catalog_same" != 1 ] && [ "$_catalog_ok" = 1 ]; then
            [ "$_catalog_latest" != "$(catalog_version)" ] && _catalog_available=1
            [ -n "$_catalog_latest_rev" ] && [ "$_catalog_latest_rev" != "$_local_rev" ] && _catalog_available=1
            [ "$_catalog_latest_total" != "$_local_total" ] && _catalog_available=1
        elif [ "$_catalog_ok" = 1 ] && [ "$_catalog_latest" = "$(catalog_version)" ]; then
            # A header-only revision bump is downloadable without migrating rows.
            case "$_catalog_latest_rev:$_local_rev" in
                *[!0-9:]*|:*|*:) ;;
                *) [ "$_catalog_latest_rev" -gt "$_local_rev" ] 2>/dev/null && _catalog_available=1 ;;
            esac
        fi
        rm -f "$_remote_body" "$_local_body" 2>/dev/null || true
    else
        _catalog_error="не удалось получить каталог DNS с GitHub"
        UPDATE_CHECK_COMPONENTS_OK=0
    fi
    rm -f "$_tmp" 2>/dev/null || true

    version_check_phase engine
    _engine_check_package=https-dns-proxy
    [ "$(uci -q get dns-manager.global.active_engine 2>/dev/null)" = dnsproxy ] && _engine_check_package=dnsproxy
    [ "$(uci -q get dns-manager.global.active_engine 2>/dev/null)" = dnscrypt-proxy2 ] && _engine_check_package=dnscrypt-proxy2
    _hdp_installed="$(package_version "$_engine_check_package" 2>/dev/null || true)"
    _hdp_latest=""; _hdp_checked=0; _hdp_available=0; _hdp_error=""
    if [ -n "$_hdp_installed" ]; then
        _index_output="$(package_update_index verbose 2>&1)"
        if [ "$?" -ne 0 ]; then
            _hdp_error="$(package_index_error_text "$_index_output")"
            UPDATE_CHECK_COMPONENTS_OK=0
        elif _hdp_candidate="$(package_candidate_version "$_engine_check_package")"; then
            _hdp_checked=1
            _hdp_latest="${_hdp_candidate:-$_hdp_installed}"
            [ -n "$_hdp_candidate" ] && package_version_cmp "$_hdp_candidate" "$_hdp_installed" && _hdp_available=1
        else
            _hdp_error="Индекс обновлён, но не удалось прочитать список обновлений пакетов"
            UPDATE_CHECK_COMPONENTS_OK=0
        fi
    fi

    _state_tmp="$UPDATE_STATE.tmp.$$"
    if [ -r "$UPDATE_STATE" ]; then
        sed '/^manager_/d;/^catalog_/d;/^hdp_/d;/^components_checked_at=/d' "$UPDATE_STATE" > "$_state_tmp" 2>/dev/null || true
    else
        : > "$_state_tmp"
    fi
    printf 'manager_latest=%s\n' "$_manager_latest" >> "$_state_tmp"
    printf 'manager_available=%s\n' "$_manager_available" >> "$_state_tmp"
    printf 'manager_checked=%s\n' "$_manager_ok" >> "$_state_tmp"
    printf 'manager_error=%s\n' "$_manager_error" >> "$_state_tmp"
    printf 'catalog_latest=%s\n' "$_catalog_latest" >> "$_state_tmp"
    printf 'catalog_latest_rev=%s\n' "$_catalog_latest_rev" >> "$_state_tmp"
    printf 'catalog_latest_total=%s\n' "$_catalog_latest_total" >> "$_state_tmp"
    printf 'catalog_available=%s\n' "$_catalog_available" >> "$_state_tmp"
    printf 'catalog_checked=%s\n' "$_catalog_ok" >> "$_state_tmp"
    printf 'catalog_error=%s\n' "$_catalog_error" >> "$_state_tmp"
    printf 'hdp_package=%s\nhdp_error=%s\n' "$_engine_check_package" "$_hdp_error" >> "$_state_tmp"
    printf 'hdp_latest=%s\n' "$_hdp_latest" >> "$_state_tmp"
    printf 'hdp_available=%s\n' "$_hdp_available" >> "$_state_tmp"
    printf 'hdp_checked=%s\n' "$_hdp_checked" >> "$_state_tmp"
    printf 'components_checked_at=%s\n' "$_ts" >> "$_state_tmp"
    mv "$_state_tmp" "$UPDATE_STATE" 2>/dev/null || rm -f "$_state_tmp" 2>/dev/null || true
}

engine_update_package() {
    if [ "$(uci -q get dns-manager.global.active_engine 2>/dev/null)" = dnscrypt-proxy2 ]; then
        printf '%s\n' dnscrypt-proxy2
    else
        printf '%s\n' https-dns-proxy
    fi
}

engine_update_endpoints() (
    local package="$1" section i addr port enabled
    if [ "$package" = dnscrypt-proxy2 ]; then
        awk '
            /^[[:space:]]*\[/ {exit}
            /^[[:space:]]*listen_addresses[[:space:]]*=/ {
                line=$0; sub(/#.*/, "", line); sub(/^[^=]*=/, "", line)
                gsub(/[[:space:]\047"]/, "", line); sub(/^\[/, "", line); sub(/\]$/, "", line)
                n=split(line, a, ",")
                for(i=1;i<=n;i++) {
                    if(a[i] ~ /^(127\.0\.0\.1|0\.0\.0\.0):[1-9][0-9]*$/) {
                        sub(/^[^:]+:/,"",a[i]); if(a[i]+0<=65535) print "127.0.0.1|" a[i]
                    } else if(a[i] ~ /^\[::1?\]:[1-9][0-9]*$/) {
                        sub(/^.*\]:/,"",a[i]); if(a[i]+0<=65535) print "::1|" a[i]
                    }
                }
                exit
            }' /etc/dnscrypt-proxy2/dnscrypt-proxy.toml 2>/dev/null | awk '!seen[$0]++'
        return
    fi
    for i in 0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
        section="https-dns-proxy.@https-dns-proxy[$i]"
        uci -q get "$section" >/dev/null 2>&1 || break
        enabled="$(uci -q get "$section.enabled" 2>/dev/null || true)"
        case "$enabled" in 0|false|off) continue;; esac
        port="$(uci -q get "$section.listen_port" 2>/dev/null || true)"
        case "$port" in ''|0*|*[!0-9]*) continue;; esac
        [ "${#port}" -le 5 ] && [ "$port" -le 65535 ] || continue
        addr="$(uci -q get "$section.listen_addr" 2>/dev/null || true)"
        case "$addr" in
            ''|127.0.0.1|0.0.0.0) addr=127.0.0.1;;
            ::|::1|\[::\]|\[::1\]) addr=::1;;
            *) continue;;
        esac
        printf '%s|%s\n' "$addr" "$port"
    done | awk '!seen[$0]++'
)

engine_update_health() (
    local service="$1" endpoints="$2" started now name addr port endpoint
    started="$(date +%s)"
    # Wait briefly for procd, then ask the proxy directly, not dnsmasq's cache.
    for name in example.com example.net example.org; do
        while ! "$service" running >/dev/null 2>&1; do
            now="$(date +%s)"
            [ "$((now-started))" -lt 6 ] || return 1
            sleep 1
        done
        for endpoint in $endpoints; do
            now="$(date +%s)"
            [ "$((now-started))" -lt 14 ] || return 1
            addr="${endpoint%|*}"; port="${endpoint#*|}"
            if dig "@$addr" -p "$port" "$name" A +time=2 +tries=1 +short 2>/dev/null |
                awk -F. 'NF==4 && $0 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ && $1>0 && $1<224 && $1!=127 && $1!=10 && !($1==192 && $2==168) && !($1==172 && $2>=16 && $2<=31) && $2>=0 && $2<=255 && $3>=0 && $3<=255 && $4>=0 && $4<=255 {ok=1} END{exit !ok}'; then
                "$service" running >/dev/null 2>&1 && return 0
            fi
        done
        sleep 1
    done
    return 1
)

update_hdp_json() { (
    local engine installed candidate after service endpoints stage='' helper updated=false state_tmp=''
    local locked_config=0 loaded=false lockdir
    # Loading the manager also sets its own process-wide traps. Install our
    # cleanup afterwards so it cannot replace the lock/stage cleanup below.
    load_manager && loaded=true
    lockdir="$RUNTIME_DIR/hdp-update.lock"
    cleanup_engine_update() {
        if [ -n "$stage" ]; then rm -f "$stage"; fi
        if [ -n "$state_tmp" ]; then rm -f "$state_tmp"; fi
        if [ "$locked_config" = 1 ]; then release_mutation_lock; fi
        if [ -n "$lockdir" ]; then release_runtime_lock "$lockdir"; fi
        case "${TMP_DIR:-}" in /tmp/dnsmgr."$$"-*|/tmp/dnsmgr."$$") rmdir "$TMP_DIR" 2>/dev/null || true;; esac
    }
    trap cleanup_engine_update EXIT
    trap 'exit 130' HUP INT TERM
    if [ "$loaded" != true ]; then lockdir=''; json_error "DNS Manager недоступен. Пакет не изменён"; return; fi
    if ! acquire_runtime_lock "$lockdir"; then
        lockdir=''; json_error "Обновление DNS-движка уже выполняется"; return
    fi
    engine="$(engine_update_package)"
    installed="$(package_version "$engine" 2>/dev/null || true)"
    [ -n "$installed" ] || { json_error "DNS-движок не установлен"; return; }
    package_update_index || { json_error "Не удалось обновить списки пакетов"; return; }
    candidate="$(package_candidate_version "$engine")" || { json_error "Не удалось проверить версию пакета"; return; }

    # Hold the manager's configuration lock so engine switches and profiles
    # cannot race an upgrade, service restart or verification of its listeners.
    acquire_mutation_lock || { json_error "Не удалось заблокировать настройки DNS. Повторите после завершения другой операции"; return; }
    locked_config=1
    [ "$(engine_update_package)" = "$engine" ] || { json_error "Активный DNS-движок изменился. Обновление не запущено"; return; }
    command -v dig >/dev/null 2>&1 || { json_error "Для проверки DNS после обновления нужна команда dig. Пакет не изменён"; return; }
    endpoints="$(engine_update_endpoints "$engine")"
    [ -n "$endpoints" ] || { json_error "Нет настроенного локального порта активного DNS-движка. Пакет не изменён"; return; }
    if [ "$engine" = dnscrypt-proxy2 ]; then service=/etc/init.d/dnscrypt-proxy; else service=/etc/init.d/https-dns-proxy; fi
    [ -x "$service" ] || { json_error "Не найдена служба активного DNS-движка. Пакет не изменён"; return; }
    after="$installed"

    if [ -n "$candidate" ] && package_version_cmp "$candidate" "$installed"; then
        if [ "$engine" = dnscrypt-proxy2 ]; then
            helper=/usr/lib/dns-manager-luci/dnscrypt/dns-manager-dnscrypt.init
            if ! [ -r "$helper" ] || ! stage="$(mktemp "$service.update.XXXXXX")" ||
               ! cp "$helper" "$stage" || ! chmod 0755 "$stage"; then
                json_error "Не удалось подготовить службу DNSCrypt. Пакет не изменён"; return
            fi
        fi
        if command -v apk >/dev/null 2>&1; then
            apk upgrade "$engine" >/dev/null 2>&1 || { json_error "Не удалось обновить пакет DNS-движка"; return; }
        elif command -v opkg >/dev/null 2>&1; then
            opkg upgrade "$engine" >/dev/null 2>&1 || { json_error "Не удалось обновить пакет DNS-движка"; return; }
        else
            json_error "Менеджер пакетов не найден"; return
        fi
        after="$(package_version "$engine" 2>/dev/null || true)"
        if [ -n "$stage" ]; then
            mv -f "$stage" "$service" || { json_error "Пакет обновлён, но не удалось восстановить службу DNSCrypt"; return; }
            stage=''
        fi
        [ -n "$after" ] || { json_error "Не удалось определить установленную версию пакета"; return; }
        package_version_cmp "$after" "$installed" || { json_error "Пакет не обновился: проверьте ограничения версий и репозитории"; return; }
        "$service" restart >/dev/null 2>&1 || { json_error "Пакет $after установлен, но служба не перезапустилась"; return; }
        updated=true
    fi

    if ! engine_update_health "$service" "$endpoints"; then
        if [ "$updated" = true ]; then json_error "Пакет $after установлен, но DNS-движок не отвечает на контрольный запрос. Автоматического отката нет"
        else json_error "Пакет $after не изменён, но DNS-движок не отвечает на контрольный запрос"; fi
        return
    fi
    state_tmp="$(mktemp "$UPDATE_STATE.tmp.XXXXXX")" || { json_error "DNS отвечает, но не удалось сохранить результат проверки"; return; }
    if [ -r "$UPDATE_STATE" ]; then sed '/^hdp_/d' "$UPDATE_STATE" > "$state_tmp" || { json_error "DNS отвечает, но не удалось сохранить результат проверки"; return; }; fi
    if ! printf 'hdp_package=%s\nhdp_latest=%s\nhdp_available=0\nhdp_checked=1\nhdp_error=\n' "$engine" "$after" >> "$state_tmp" ||
       ! mv -f "$state_tmp" "$UPDATE_STATE"; then json_error "DNS отвечает, но не удалось сохранить результат проверки"; return; fi
    state_tmp=''
    printf '{"ok":true,"updated":%s,"version":' "$updated"; json_quote "$after"; printf '}'
); }

update_catalog_json() {
    _old_v="$(catalog_version 2>/dev/null || true)"
    _old_r="$(catalog_revision 2>/dev/null || true)"
    _rc=0
    update_catalog_direct || _rc=$?
    _new_v="$(catalog_version 2>/dev/null || true)"
    _new_r="$(catalog_revision 2>/dev/null || true)"
    case "$_rc" in
        0)
            printf "{\"ok\":true,\"updated\":true,\"version\":"
            json_quote "$_new_v"
            printf ",\"revision\":"
            json_quote "$_new_r"
            printf "}"
            ;;
        2)
            printf "{\"ok\":true,\"updated\":false,\"version\":"
            json_quote "$_old_v"
            printf ",\"revision\":"
            json_quote "$_old_r"
            printf ",\"message\":"
            json_quote "Каталог DNS уже актуален"
            printf "}"
            ;;
        6) json_error "Обновление каталога DNS уже выполняется" ;;
        *) json_error "Каталог DNS не удалось обновить" ;;
    esac
}
update_check_json() {
    # Every requested check contacts the sources; an old local result is not
    # evidence that no newer release exists.
    if ! acquire_runtime_lock "$UPDATE_CHECK_LOCK"; then
        json_error "Проверка актуальности уже выполняется. Попробуйте ещё раз."
        return 1
    fi
    version_check_phase luci
    update_check_json_luci >/dev/null 2>&1 || true
    component_update_check || true
    version_check_phase final
    release_runtime_lock "$UPDATE_CHECK_LOCK"
    status_json
}

update_catalog_direct() {
    # Share this lock between direct and bulk RPC paths. The subshell keeps
    # temp names/traps from overwriting the caller's job or its update lock.
    (
        umask 077
        _catalog_lock="$RUNTIME_DIR/catalog-update.lock"
        acquire_runtime_lock "$_catalog_lock" || return 6
        _catalog_dir=''; _catalog_config_dir=''; _catalog_result_tmp=''; _catalog_migrating=0
        _catalog_cleanup() {
            trap '' HUP INT TERM
            # The payload is removed by a successful atomic publication.
            # Until then, restore the previous settings if migration changed them.
            if [ "$_catalog_migrating" = 1 ] && [ -f "$_catalog_candidate" ] &&
               ! cmp -s "$_catalog_backup" "$CONFIG_FILE"; then
                if ! mv -f "$_catalog_backup" "$CONFIG_FILE"; then
                    printf 'Не удалось восстановить конфигурацию из %s\n' "$_catalog_backup" >&2
                    _catalog_config_dir=''
                fi
            fi
            [ -z "$_catalog_result_tmp" ] || rm -f "$_catalog_result_tmp"
            [ -z "$_catalog_config_dir" ] || rm -rf "$_catalog_config_dir"
            [ -z "$_catalog_dir" ] || rm -rf "$_catalog_dir"
            release_runtime_lock "$_catalog_lock"
        }
        trap '_catalog_cleanup' EXIT
        trap 'exit 1' HUP INT TERM

        # Stage on the destination filesystem so publishing is a rename.
        [ ! -d "$CATALOG_FILE" ] || return 5
        _catalog_dir="$(mktemp -d "${CATALOG_FILE}.update.XXXXXX")" || return 5
        _catalog_candidate="$_catalog_dir/catalog"
        fetch_raw_url "$_catalog_candidate" "$DM_SOURCE_BASE/catalogs/dns-8.8-FULL-CONFIG-CLEAN.conf" || return 3
        _remote_ver="$(sed -n 's/^# DNSCATVER=//p' "$_catalog_candidate" | head -n1)"
        _remote_rev="$(sed -n 's/^# DNSCATREV=//p' "$_catalog_candidate" | head -n1)"
        _decl="$(sed -n 's/^# ENTRIES=//p' "$_catalog_candidate" | head -n1)"
        _count="$(grep -v '^[[:space:]]*#' "$_catalog_candidate" | grep -v '^[[:space:]]*$' | wc -l | tr -d ' ')"
        case "$_count" in ''|*[!0-9]*) _count=0;; esac
        [ -n "$_remote_ver" ] && [ -n "$_remote_rev" ] && [ "$_decl" = "$_count" ] && [ "$_count" -gt 0 ] || return 4
        awk -F'|' '/^[[:space:]]*#/ || /^[[:space:]]*$/ {next} {if(NF!=7 || $1=="" || $4=="" || $5 !~ /^https:\/\//) bad=1; if($1 !~ /^[A-Za-z0-9_-]+$/) bad=1; if($2 !~ /^(bypass|clean|security|privacy|adblock|family|gaming|regional)$/) bad=1; ids[$1]++; if(ids[$1]>1) bad=1; n++} END{if(bad || n<1) exit 1}' "$_catalog_candidate" >/dev/null 2>&1 || return 4
        _local_ver="$(catalog_version 2>/dev/null || true)"
        _local_rev="$(catalog_revision 2>/dev/null || true)"
        _revision_increased=0
        case "$_remote_rev:$_local_rev" in
            *[!0-9:]*|:*|*:) ;;
            *) if [ "$_remote_ver" = "$_local_ver" ]; then
                   [ "$_remote_rev" -ge "$_local_rev" ] 2>/dev/null || return 2
                   if [ "$_remote_rev" -gt "$_local_rev" ] 2>/dev/null; then _revision_increased=1; fi
               fi ;;
        esac
        _rb="$_catalog_dir/remote-body"; _lb="$_catalog_dir/local-body"
        sed '/^[[:space:]]*#/d;/^[[:space:]]*$/d' "$_catalog_candidate" > "$_rb" || return 5
        if [ -e "$CATALOG_FILE" ]; then
            sed '/^[[:space:]]*#/d;/^[[:space:]]*$/d' "$CATALOG_FILE" > "$_lb" || return 5
        else
            : > "$_lb" || return 5
        fi
        chmod 600 "$_catalog_candidate" || return 5
        if cmp -s "$_rb" "$_lb"; then
            [ "$_revision_increased" = 1 ] || return 2
            # The validated rows are identical: no migration or cache changes.
            mv -f "$_catalog_candidate" "$CATALOG_FILE" || return 5
            return 0
        fi

        if [ -f "$CONFIG_FILE" ]; then
            _catalog_config_dir="$(mktemp -d "${CONFIG_FILE}.catalog-backup.XXXXXX")" || return 5
            _catalog_backup="$_catalog_config_dir/config"
            cp -p "$CONFIG_FILE" "$_catalog_backup" || return 5
            _catalog_migrating=1
        fi
        "$MANAGER_PATH" __catalog-migrate "$_catalog_candidate" >/dev/null 2>&1 || return 5
        mv -f "$_catalog_candidate" "$CATALOG_FILE" 2>/dev/null || return 5
        _catalog_migrating=0
        for _catalog_id in shecan astracat magicdns geohide bebas_unfiltered libredns_ads opendns_standard opendns_family quic_best mafioznik mafioznik_xyz oszx meatdns mullvad_family mullvad_all dns_pub comss_ru dns_surfshark blokada; do
            _cat_old_url="$(awk -F'|' -v id="$_catalog_id" '$1==id {print $5; exit}' "$_lb")"
            _cat_new_url="$(awk -F'|' -v id="$_catalog_id" '$1==id {print $5; exit}' "$_rb")"
            [ "$_cat_old_url" != "$_cat_new_url" ] || continue
            for _result_file in "$STATE_DIR/dns-test-results.conf" "$PERSIST_STATE_DIR/dns-test-results.conf"; do
                [ -s "$_result_file" ] || continue
                _catalog_result_tmp="$(mktemp "${_result_file}.catalog.XXXXXX")" || continue
                if ! awk -F'|' -v id="$_catalog_id" '$1!=id {print}' "$_result_file" > "$_catalog_result_tmp" ||
                   ! mv -f "$_catalog_result_tmp" "$_result_file" 2>/dev/null; then
                    rm -f "$_catalog_result_tmp"
                fi
                _catalog_result_tmp=''
            done
            rm -f "$CHECK_DIR/$_catalog_id" 2>/dev/null || true
        done
        return 0
    )
}

append_update_message() {
    if [ -n "$_message" ]; then _message="$_message; $1"; else _message="$1"; fi
}

append_failure_message() {
    if [ -n "$_failed" ]; then _failed="$_failed; $1"; else _failed="$1"; fi
}

update_all_json() {
    if ! acquire_runtime_lock "$RUNTIME_DIR/update-all.lock"; then
        json_error "Обновление уже выполняется"
        return
    fi
    _message=""
    _failed=""
    _any_changed=false
    _luci_changed=false

    [ "${DM_BACKGROUND_ID:-}" != update ] || job_write update name 'DNS Manager'
    _old_m="$(manager_version 2>/dev/null || true)"
    _mr="$(update_manager_json 2>/dev/null || true)"
    _new_m="$(manager_version 2>/dev/null || true)"
    case "$(json_update_state "$_mr")" in
        updated)
            _any_changed=true
            if [ -n "$_old_m" ] && [ -n "$_new_m" ] && [ "$_new_m" != "$_old_m" ]; then append_update_message "DNS Manager $_old_m → $_new_m"; else append_update_message "DNS Manager обновлён"; fi
            ;;
        current) append_update_message "DNS Manager $_old_m · актуален" ;;
        *) _detail="$(printf '%s' "$_mr" | jsonfilter -e '@.error' 2>/dev/null)"; append_failure_message "DNS Manager: ${_detail:-не удалось обновить}" ;;
    esac

    # Active DNS engine packages are intentionally handled by their separate action.

    [ "${DM_BACKGROUND_ID:-}" != update ] || job_write update name 'Каталог DNS'
        _old_cv="$(catalog_version 2>/dev/null || true)"
        _old_cr="$(catalog_revision 2>/dev/null || true)"
        _rc=0
        update_catalog_direct || _rc=$?
        _new_cv="$(catalog_version 2>/dev/null || true)"
        _new_cr="$(catalog_revision 2>/dev/null || true)"
        case "$_rc" in
            0) _any_changed=true; append_update_message "Каталог DNS $_old_cv rev.$_old_cr → $_new_cv rev.$_new_cr" ;;
            2) append_update_message "Каталог DNS $_old_cv rev.$_old_cr · актуален" ;;
            6) append_failure_message "Каталог DNS: другое обновление уже выполняется" ;;
            *) append_failure_message "Каталог DNS: не удалось обновить" ;;
        esac

    [ "${DM_BACKGROUND_ID:-}" != update ] || job_write update name 'LuCI'
    _old_l="$(read_installed_luci_version)"
    _lr="$(update_json 2>/dev/null || true)"
    _new_l="$(read_installed_luci_version)"
    case "$(json_update_state "$_lr")" in
        updated)
            _any_changed=true
            _luci_changed=true
            if [ -n "$_old_l" ] && [ -n "$_new_l" ] && [ "$_new_l" != "$_old_l" ]; then append_update_message "LuCI $_old_l → $_new_l"; else append_update_message "LuCI обновлена"; fi
            ;;
        current) append_update_message "LuCI $_old_l · актуальна" ;;
        *) _detail="$(printf '%s' "$_lr" | jsonfilter -e '@.error' 2>/dev/null)"; append_failure_message "LuCI: ${_detail:-не удалось обновить}" ;;
    esac

    release_runtime_lock "$RUNTIME_DIR/update-all.lock"
    if [ -n "$_failed" ]; then
        [ -n "$_message" ] && _message="$_message; "
        _message="$_message""Ошибки: $_failed"
        printf '{"ok":false,"updated":%s,"reload":%s,"message":' "$_any_changed" "$_luci_changed"
        json_quote "$_message"
        printf '%s' '}'
    else
        printf '{"ok":true,"updated":%s,"reload":%s,"message":' "$_any_changed" "$_luci_changed"
        if [ "$_any_changed" = false ]; then
            json_quote "Обновления не нужны. ${_message}"
        else
            json_quote "${_message:-Обновление завершено.}"
        fi
        printf '%s' '}'
    fi
}
update_manager_json() (
    local stage="$MANAGER_PATH.manager-update-new" saved="$MANAGER_PATH.manager-update-prev"
    local copy="$MANAGER_PATH.manager-update-copy" lock="$STATE_DIR/auto-update.lock"
    local installed latest restore=0
    if ! acquire_runtime_lock "$lock"; then
        json_error "Обновление DNS Manager уже выполняется"; return
    fi
    # Fixed paths under the same lock: an interrupted run cannot accumulate copies.
    trap '
        if [ "$restore" = 1 ]; then
            mv -f "$saved" "$MANAGER_PATH" 2>/dev/null || true
        fi
        rm -f "$stage" "$copy" 2>/dev/null || true
        release_runtime_lock "$lock"
    ' EXIT
    trap 'exit 130' HUP INT TERM
    if [ -e "$saved" ]; then
        # The previous run stopped before committing the new executable.
        if ! mv -f "$saved" "$MANAGER_PATH"; then
            json_error "Не удалось восстановить прежний DNS Manager; резервная копия сохранена"; return
        fi
    fi
    if ! rm -f "$stage" "$copy"; then
        json_error "Не удалось удалить временный файл предыдущего обновления"; return
    fi
    installed="$(manager_version 2>/dev/null || true)"
    [ -n "$installed" ] || { json_error "DNS Manager не найден"; return; }
    if ! fetch_raw_url "$stage" "$DM_SOURCE_BASE/dns-manager.sh" ||
       ! sh -n "$stage" ||
       ! grep -Fxq '__watchdog-migrate)' "$stage"; then
        json_error "Не удалось загрузить корректный DNS Manager из выбранной ветки"; return
    fi
    latest="$(sed -n 's/^VERSION="\([^"]*\)"$/\1/p' "$stage" | head -n1)"
    if ! printf '%s\n' "$latest" | grep -Eq '^[0-9]+(\.[0-9]+)+$'; then
        json_error "Не удалось определить версию DNS Manager"; return
    fi
    if { [ "$latest" = "$installed" ] && cmp -s "$stage" "$MANAGER_PATH"; } ||
       { [ "$latest" != "$installed" ] && [ "$(version_gt "$latest" "$installed")" != 1 ]; }; then
        DNS_MANAGER_NO_UPDATE=1 "$MANAGER_PATH" __watchdog-migrate >/dev/null 2>&1 || { json_error "Перенос проверки DNS не завершён"; return; }
        printf '{"ok":true,"updated":false,"version":'; json_quote "$installed"; printf '}'
        return
    fi
    # Publish a backup only after the whole copy is verified.
    if ! chmod 755 "$stage" ||
       ! cp -p "$MANAGER_PATH" "$copy" ||
       ! cmp -s "$MANAGER_PATH" "$copy" ||
       ! mv -f "$copy" "$saved"; then
        json_error "Не удалось подготовить безопасную замену DNS Manager"; return
    fi
    restore=1
    if ! mv -f "$stage" "$MANAGER_PATH"; then
        json_error "Не удалось установить DNS Manager"; return
    fi
    if ! DNS_MANAGER_NO_UPDATE=1 "$MANAGER_PATH" __watchdog-migrate >/dev/null 2>&1; then
        if mv -f "$saved" "$MANAGER_PATH"; then
            restore=0
            json_error "Новый DNS Manager не прошёл перенос проверки DNS; прежний файл восстановлен"
        else
            restore=0
            json_error "Не удалось откатить DNS Manager; резервная копия сохранена"
        fi
        return
    fi
    # Once this atomic unlink succeeds, there is nothing to roll back.
    if ! rm -f "$saved"; then
        json_error "Не удалось завершить обновление и удалить резервную копию"; return
    fi
    restore=0
    printf '{"ok":true,"updated":true,"version":'; json_quote "$latest"; printf '}'
)
update_json() (
    if ! acquire_runtime_lock "$RUNTIME_DIR/update.lock"; then
        json_error "Обновление LuCI уже выполняется"; return
    fi
    _tmp="$TMP_ROOT/companion-update.$$"
    _log="$TMP_ROOT/companion-update.log"
    trap 'rm -f "$_tmp" "$_log"; release_runtime_lock "$RUNTIME_DIR/update.lock"' EXIT
    trap 'exit 130' HUP INT TERM
    _installed="$(read_installed_luci_version)"
    _fetch_rc=0
    fetch_url "$_tmp" || _fetch_rc=$?
    case "$_fetch_rc" in
        0) ;;
        2) json_error "Файл обновления LuCI превышает допустимый размер"; return ;;
        *) json_error "Не удалось скачать обновление LuCI с GitHub после повторной попытки"; return ;;
    esac
    if ! validate_candidate "$_tmp"; then
        json_error "Скачанный файл обновления LuCI не прошёл проверку"; return
    fi
    _latest="$(sed -n 's/^# Version:[[:space:]]*//p' "$_tmp" 2>/dev/null | head -n1)"
    if [ -z "$_latest" ] || [ "$(version_gt "$_latest" "$_installed")" != 1 ]; then
        rm -f "$_tmp" 2>/dev/null || true
        printf '{"ok":true,"updated":false,"version":'; json_quote "$_installed"; printf ',"message":'; json_quote "DNS Manager LuCI уже актуальна"; printf '}'
        return
    fi
    rm -f "$_log" 2>/dev/null || true
    # The procd worker may wait for recovery without interrupting its own RPC
    # response. Only the legacy direct handler needs to defer the reload.
    local _defer_rpc_reload=1
    [ "${DM_BACKGROUND_ID:-}" != update ] || _defer_rpc_reload=0
    if ! DNS_MANAGER_SOURCE_REF="$_dm_ref" DNS_MANAGER_LUCI_SKIP_RPC_RELOAD="$_defer_rpc_reload" sh "$_tmp" update >"$_log" 2>&1; then
        _detail="$(tail -n 12 "$_log" 2>/dev/null | awk 'BEGIN{ORS=" "} {print}' | cut -c1-900)"
        rm -f "$_tmp" "$_log" 2>/dev/null || true
        [ -n "$_detail" ] || _detail="Установщик завершился с ненулевым кодом."
        json_error "LuCI не обновлена: $_detail"; return
    fi
    rm -f "$_tmp" 2>/dev/null || true
    _after="$(read_installed_luci_version)"
    if [ "$_after" != "$_latest" ]; then
        _detail="$(tail -n 12 "$_log" 2>/dev/null | awk 'BEGIN{ORS=" "} {print}' | cut -c1-900)"
        rm -f "$_log" 2>/dev/null || true
        [ -n "$_detail" ] || _detail="Установленная версия не совпала с ожидаемой."
        json_error "LuCI обновление не подтверждено: $_detail"; return
    fi
    rm -f "$_log" 2>/dev/null || true
    _state_tmp="$UPDATE_STATE.tmp.$$"
    if [ -r "$UPDATE_STATE" ]; then
        sed '/^installed=/d;/^latest=/d;/^available=/d;/^checked_at=/d' "$UPDATE_STATE" > "$_state_tmp" 2>/dev/null || true
    else
        : > "$_state_tmp"
    fi
    _update_ts="$(date +%s 2>/dev/null || printf 0)"
    printf 'installed=%s\nlatest=%s\navailable=0\nchecked_at=%s\n' "$_after" "$_after" "$_update_ts" >> "$_state_tmp"
    mv "$_state_tmp" "$UPDATE_STATE" 2>/dev/null || rm -f "$_state_tmp" 2>/dev/null || true
    printf '{"ok":true,"updated":true,"version":'; json_quote "$_after"; printf '}'
)

result_for_id() {
    _id="$1"
    [ -s "$STATE_DIR/dns-test-results.conf" ] || [ -s "$PERSIST_STATE_DIR/dns-test-results.conf" ] || return 1
    _f="$STATE_DIR/dns-test-results.conf"
    [ -s "$_f" ] || _f="$PERSIST_STATE_DIR/dns-test-results.conf"
    awk -F'|' -v id="$_id" '$1==id {print; found=1; exit} END {if(!found) exit 1}' "$_f" 2>/dev/null
}

system_result_id() {
    _sri_url="$1"; _sri_port="$2"; _sri_index="$3"
    _sri_url="$(catalog_url_normalize "$_sri_url")"
    _sri_cat_id="$(catalog_id_for_url "$_sri_url" 2>/dev/null || true)"
    if [ -n "$_sri_cat_id" ]; then
        printf '%s' "$_sri_cat_id"
        return 0
    fi
    case "$_sri_port" in
        ''|*[!0-9]*) printf 'system_%s' "$_sri_index" ;;
        *) printf 'system_port_%s' "$_sri_port" ;;
    esac
}

last_check_for_id() {
    _id="$1"
    [ -n "$_id" ] || return 1

    _luci_ts="$(cat "$CHECK_DIR/$_id" 2>/dev/null | head -n1)"
    case "$_luci_ts" in ''|*[!0-9]*) _luci_ts="";; esac

    _manager_meta="$STATE_DIR/dns-test-results.meta"
    [ -r "$_manager_meta" ] || _manager_meta="$PERSIST_STATE_DIR/dns-test-results.meta"
    _manager_ts="$(sed -n 's/^timestamp=//p' "$_manager_meta" 2>/dev/null | head -n1)"
    case "$_manager_ts" in ''|*[!0-9]*) _manager_ts="";; esac

    result_for_id "$_id" >/dev/null 2>&1 || return 0
    if [ -n "$_luci_ts" ] && [ -n "$_manager_ts" ]; then
        if [ "$_manager_ts" -gt "$_luci_ts" ] 2>/dev/null; then
            printf '%s' "$_manager_ts"
        else
            printf '%s' "$_luci_ts"
        fi
        return 0
    fi
    [ -n "$_luci_ts" ] && { printf '%s' "$_luci_ts"; return 0; }
    [ -n "$_manager_ts" ] && printf '%s' "$_manager_ts"
}

package_version() {
    _pkg="$1"
    [ -n "$_pkg" ] || return 0
    if command -v apk >/dev/null 2>&1; then
        _v="$(apk info -e -v "$_pkg" 2>/dev/null | head -n1)"
        [ -n "$_v" ] && {
            case "$_v" in
                "$_pkg"-*) printf '%s' "${_v#$_pkg-}"; return 0 ;;
            esac
        }
        _v="$(apk list --installed --manifest 2>/dev/null | awk -v p="$_pkg" 'index($1,p"-")==1 || $1==p {print $2; exit}')"
        [ -n "$_v" ] && printf '%s' "$_v"
    elif command -v opkg >/dev/null 2>&1; then
        opkg status "$_pkg" 2>/dev/null | sed -n 's/^Version:[[:space:]]*//p' | head -n1
    fi
}
package_candidate_version() {
    _candidate_pkg="$1"
    [ -n "$_candidate_pkg" ] || return 1
    _candidate_file="$(mktemp "$TMP_ROOT/package-candidate.XXXXXX")" || return 1
    if command -v apk >/dev/null 2>&1; then
        apk list --upgradeable "$_candidate_pkg" > "$_candidate_file" 2>/dev/null || { rm -f "$_candidate_file"; return 1; }
        awk -v p="$_candidate_pkg" 'index($1,p"-")==1 {print substr($1,length(p)+2); exit}' "$_candidate_file"
    elif command -v opkg >/dev/null 2>&1; then
        opkg list-upgradable > "$_candidate_file" 2>/dev/null || { rm -f "$_candidate_file"; return 1; }
        awk -v p="$_candidate_pkg" '$1==p {print $5; exit}' "$_candidate_file"
    else
        rm -f "$_candidate_file"; return 1
    fi
    rm -f "$_candidate_file"
}

package_version_cmp() {
    _a="$1"; _b="$2"
    [ -n "$_a" ] && [ -n "$_b" ] || return 2
    if command -v apk >/dev/null 2>&1 && apk version -t "$_a" "$_b" >/dev/null 2>&1; then
        apk version -t "$_a" "$_b" 2>/dev/null | grep -q '^>' && return 0 || return 1
    fi
    if command -v opkg >/dev/null 2>&1; then opkg compare-versions "$_a" '>>' "$_b"; return $?; fi
    awk -F'[^0-9]+' -v a="$_a" -v b="$_b" 'BEGIN{split(a,A);split(b,B);for(i=1;i<=8;i++){x=A[i]+0;y=B[i]+0;if(x>y){exit 0}if(x<y){exit 1}}exit 1}'
}
package_index_error_text() {
    local msg
    msg="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
    case "$msg" in
        *'temporary failure in name resolution'*|*'could not resolve'*|*'name or service not known'*|*'bad address'*) printf '%s' 'Индекс пакетов недоступен: не удалось разрешить адрес репозитория';;
        *'certificate'*|*'tls handshake'*|*'ssl error'*) printf '%s' 'Индекс пакетов недоступен: ошибка TLS или сертификата';;
        *'timed out'*|*'timeout'*) printf '%s' 'Репозиторий не ответил вовремя';;
        *'403'*|*'permission denied'*) printf '%s' 'Не удалось прочитать индекс пакетов: доступ запрещён';;
        *'404'*|*'not found'*|*'no such file'*) printf '%s' 'Индекс пакетов не найден в репозитории';;
        *'connection refused'*|*'network unreachable'*|*'network is unreachable'*) printf '%s' 'Не удалось подключиться к репозиторию пакетов';;
        *) printf '%s' 'Не удалось обновить индекс репозиториев пакетов';;
    esac
}
package_update_index() {
    if command -v apk >/dev/null 2>&1; then
        if [ "${1:-}" = verbose ]; then apk update; else apk update >/dev/null 2>&1; fi
    elif command -v opkg >/dev/null 2>&1; then
        if [ "${1:-}" = verbose ]; then opkg update; else opkg update >/dev/null 2>&1; fi
    else
        return 1
    fi
}
runtime_lan_input_match() {
    _ref="$1"
    [ -n "$_ref" ] || return 1
    case "$_ref" in
        lan) return 0 ;;
        @zone\[*\]) _nets="$(uci -q get "firewall.$_ref.network" 2>/dev/null || true)" ;;
        *) _nets="$(uci -q get "firewall.$_ref.network" 2>/dev/null || true)" ;;
    esac
    printf '%s\n' "$_nets" | tr ' ' '\n' | grep -qxF lan 2>/dev/null
}
runtime_zapret_running() {
    ps w 2>/dev/null | grep -Eq '[z]ms([[:space:]]|/)|[z]apret([[:space:]]|/)|[z]apret2([[:space:]]|/)|[z]aproxy2([[:space:]]|/)'
}
detect_runtime_force_state() {
    FORCE_RUNTIME_ACTIVE=0
    FORCE_RUNTIME_EXTERNAL=0
    FORCE_RUNTIME_SOURCE="none"
    FORCE_RUNTIME_TARGETS=""
    _manager_force=0
    _cfg_force="$(cfg_get FORCE_DOH)"
    [ "$_cfg_force" = 1 ] && [ "$(uci -q get https-dns-proxy.config.force_dns 2>/dev/null || true)" = 1 ] && [ "$(uci -q get https-dns-proxy.config.notrack_dns 2>/dev/null || true)" = 1 ] && _manager_force=1
    _external=0
    _lan_dev="$(uci -q get network.lan.device 2>/dev/null || true)"
    _lan_if="$(uci -q get network.lan.ifname 2>/dev/null || true)"
    _secs="$(uci show firewall 2>/dev/null | sed -n 's/^firewall\.\([^.=]*\)=redirect$/\1/p')"
    for _sec in $_secs; do
        [ "$(uci -q get "firewall.$_sec.disabled" 2>/dev/null)" = 1 ] && continue
        runtime_lan_input_match "$(uci -q get "firewall.$_sec.src" 2>/dev/null || true)" || continue
        _sd="$(uci -q get "firewall.$_sec.src_dport" 2>/dev/null || true)"
        printf '%s\n' "$_sd" | tr ' ' '\n' | grep -qxF 53 2>/dev/null || continue
        _target="$(uci -q get "firewall.$_sec.target" 2>/dev/null || true)"
        case "$_target" in DNAT|dnat|REDIRECT|redirect) ;; *) continue ;; esac
        _dp="$(uci -q get "firewall.$_sec.dest_port" 2>/dev/null || true)"
        [ -n "$_dp" ] || continue
        case "$_dp" in 53|53-53) continue ;; esac
        FORCE_RUNTIME_ACTIVE=1
        FORCE_RUNTIME_TARGETS="$FORCE_RUNTIME_TARGETS $_dp"
        [ "$_manager_force" = 1 ] || _external=1
    done
    if command -v nft >/dev/null 2>&1 && nft list table inet fw4 >/dev/null 2>&1; then
        _rt="$(nft -a list ruleset 2>/dev/null || true)"
        _nft_ports="$(printf '%s\n' "$_rt" | awk -v ld="$_lan_dev" -v li="$_lan_if" -v steer="${STEER_DNS_ACTIVE:-0}" -v manager="$_manager_force" '
            /^table / { steer_table=($2=="inet" && $3=="steer"); manager_table=($2=="inet" && $3=="fw4") }
            (steer==1 && steer_table) || (manager==1 && manager_table) { next }
            /iifname[[:space:]]+"[^"]+"/ && /dport[[:space:]]+53/ && /(redirect[[:space:]]+to[[:space:]]+:[0-9]+|dnat[[:space:]]+to[[:space:]]+[^[:space:]]+:[0-9]+)/ {
                ok=0
                if ($0 ~ /iifname[[:space:]]+"br-lan"/) ok=1
                if (ld != "" && index($0,"iifname \"" ld "\"")>0) ok=1
                if (li != "" && index($0,"iifname \"" li "\"")>0) ok=1
                if (!ok) next
                line=$0
                if ($0 ~ /redirect[[:space:]]+to[[:space:]]+:[0-9]+/) sub(/^.*redirect[[:space:]]+to[[:space:]]+:/,"",line)
                else sub(/^.*dnat[[:space:]]+to[[:space:]]+[^:[:space:]]+:/,"",line)
                sub(/[^0-9].*$/,"",line)
                if (line != "" && line != 53) print line
            }' | sort -n -u)"
        if [ -n "$_nft_ports" ]; then
            FORCE_RUNTIME_ACTIVE=1
            for _p in $_nft_ports; do FORCE_RUNTIME_TARGETS="$FORCE_RUNTIME_TARGETS $_p"; done
            _external=1
        fi
    elif command -v iptables-save >/dev/null 2>&1; then
        _rt="$(iptables-save -t nat 2>/dev/null || true)"
        _ipt_ports="$(printf '%s\n' "$_rt" | awk -v ld="$_lan_dev" -v li="$_lan_if" '
            function has_input_dev(    i) {
                for(i=1;i<NF;i++) if($i=="-i" && $(i+1)!="") {
                    if($(i+1)=="br-lan" || (ld!="" && $(i+1)==ld) || (li!="" && $(i+1)==li)) return 1
                }
                return 0
            }
            /-A PREROUTING / {
                if(!has_input_dev() || $0 !~ /--dport 53([[:space:]]|$)/) next
                if($0 ~ / -j REDIRECT([[:space:]]|$)/ && $0 ~ /--to-ports[[:space:]]+[0-9]+/ && $0 !~ /--to-ports[[:space:]]+53([[:space:]]|$)/) {
                    line=$0; sub(/^.*--to-ports[[:space:]]+/,"",line); sub(/[^0-9].*$/,"",line); print line; next
                }
                if($0 ~ / -j DNAT([[:space:]]|$)/ && $0 ~ /--to-destination[[:space:]]+[^[:space:]]+:[0-9]+/ && $0 !~ /--to-destination[[:space:]]+[^[:space:]]+:53([[:space:]]|$)/) {
                    line=$0; sub(/^.*:/,"",line); sub(/[^0-9].*$/,"",line); if(line ~ /^[0-9]+$/) print line
                }
            }' | sort -n -u)"
        if [ -n "$_ipt_ports" ]; then
            FORCE_RUNTIME_ACTIVE=1
            for _p in $_ipt_ports; do FORCE_RUNTIME_TARGETS="$FORCE_RUNTIME_TARGETS $_p"; done
            [ "$_manager_force" = 1 ] || _external=1
        fi
    fi
    if [ "$_external" = 1 ]; then
        FORCE_RUNTIME_EXTERNAL=1
        if runtime_zapret_running; then FORCE_RUNTIME_SOURCE="Zapret / внешний"; else FORCE_RUNTIME_SOURCE="внешний сервис"; fi
    elif [ "$_manager_force" = 1 ]; then
        FORCE_RUNTIME_ACTIVE=1
        FORCE_RUNTIME_SOURCE="DNS Manager"
    fi
    FORCE_RUNTIME_TARGETS="$(printf '%s\n' "$FORCE_RUNTIME_TARGETS" | tr ' ' '\n' | sed '/^$/d' | sort -n -u | tr '\n' ' ' | sed 's/[[:space:]]*$//')"
}

force_readback_json() {
    detect_steer_dns_runtime >/dev/null 2>&1 || true
    detect_runtime_force_state

    _fr_force="$(cfg_get FORCE_DOH)"; [ -n "$_fr_force" ] || _fr_force=0
    _fr_external="${FORCE_RUNTIME_EXTERNAL:-0}"
    _fr_owner=none
    _fr_status=off
    _fr_source=none

    if [ "$_fr_external" = 1 ]; then
        _fr_owner=external
        _fr_status=external
        _fr_source="${FORCE_RUNTIME_SOURCE:-внешний сервис}"
    elif [ "${STEER_DNS_ACTIVE:-0}" = 1 ]; then
        _fr_owner=steer
        _fr_source=Steer
        if [ "$_fr_force" = 1 ]; then
            _fr_status=steer
        else
            _fr_status=other
        fi
    elif [ "${FORCE_RUNTIME_ACTIVE:-0}" = 1 ]; then
        _fr_owner=manager
        _fr_status=manager
        _fr_source='DNS Manager'
    fi

    _fr_manager=0
    [ "$_fr_owner" = manager ] && _fr_manager=1
    _fr_state=0
    [ "$_fr_manager" = 1 ] && _fr_state=1
    [ "$_fr_owner" = steer ] && [ "$_fr_force" = 1 ] && _fr_state=1
    [ "$_fr_owner" = steer ] && [ "$_fr_force" != 1 ] && _fr_state=2
    [ "$_fr_external" = 1 ] && _fr_state=2

    printf '{"ok":true,"force":'; json_quote "$_fr_force"
    printf ',"force_external":'; json_quote "$_fr_external"
    printf ',"force_owner":'; json_quote "$_fr_owner"
    printf ',"force_manager":%s,"force_both":0' "$_fr_manager"
    printf ',"force_source":'; json_quote "$_fr_source"
    printf ',"force_targets":'; json_quote "${FORCE_RUNTIME_TARGETS:-}"
    printf ',"force_state":%s' "$_fr_state"
    printf ',"force_status":'; json_quote "$_fr_status"
    printf ',"steer_dns_active":%s' "${STEER_DNS_ACTIVE:-0}"
    printf ',"force_notrack":'; json_quote "$(uci -q get https-dns-proxy.config.notrack_dns 2>/dev/null || true)"
    printf ',"force_update":'; json_quote "$(uci -q get https-dns-proxy.config.dnsmasq_config_update 2>/dev/null || true)"
    printf ',"force_family":'; json_quote "$(uci -q get https-dns-proxy.config.force_ip_family 2>/dev/null || true)"
    printf ',"force_ports":'; json_quote "$(uci -q get https-dns-proxy.config.force_dns_port 2>/dev/null || true)"
    printf ',"force_src":'; json_quote "$(uci -q get https-dns-proxy.config.force_dns_src_interface 2>/dev/null || true)"
    printf ',"force_canary_icloud":'; json_quote "$(uci -q get https-dns-proxy.config.canary_domains_icloud 2>/dev/null || true)"
    printf ',"force_canary_mozilla":'; json_quote "$(uci -q get https-dns-proxy.config.canary_domains_mozilla 2>/dev/null || true)"
    printf ',"force_procd_trigger_wan6":'; json_quote "$(uci -q get https-dns-proxy.config.procd_trigger_wan6 2>/dev/null || true)"
    printf ',"force_heartbeat_domain":'; json_quote "$(uci -q get https-dns-proxy.config.heartbeat_domain 2>/dev/null || true)"
    printf ',"force_heartbeat_sleep":'; json_quote "$(uci -q get https-dns-proxy.config.heartbeat_sleep_timeout 2>/dev/null || true)"
    printf ',"force_heartbeat_wait":'; json_quote "$(uci -q get https-dns-proxy.config.heartbeat_wait_timeout 2>/dev/null || true)"
    printf ',"force_user":'; json_quote "$(uci -q get https-dns-proxy.config.user 2>/dev/null || true)"
    printf ',"force_group":'; json_quote "$(uci -q get https-dns-proxy.config.group 2>/dev/null || true)"
    printf ',"force_listen":'; json_quote "$(uci -q get https-dns-proxy.config.listen_addr 2>/dev/null || true)"
    printf ',"force_consistent":%s' "$(if [ "$_fr_manager" = 1 ] || { [ "$_fr_owner" = steer ] && [ "$_fr_force" = 1 ]; }; then printf 1; else printf 0; fi)"
    printf ',"force_owner_label":'; case "$_fr_owner" in manager) json_quote "DNS Manager";; steer) json_quote "Steer";; external) json_quote "внешний";; *) json_quote "нет";; esac
    printf ',"zapret_running":%s}\n' "$(runtime_zapret_running && printf 1 || printf 0)"
}


device_model() {
    _model="$(cat /tmp/sysinfo/model 2>/dev/null | tr -d "\000\r\n" || true)"
    [ -n "$_model" ] || _model="$(cat /sys/firmware/devicetree/base/model 2>/dev/null | tr -d "\000\r\n" || true)"
    [ -n "$_model" ] || _model="$(cat /proc/device-tree/model 2>/dev/null | tr -d "\000\r\n" || true)"
    [ -n "$_model" ] || _model="неизвестно"
    printf "%s" "$_model"
}

openwrt_release() { sed -n "s/^DISTRIB_RELEASE='\([^']*\)'.*/\1/p" /etc/openwrt_release 2>/dev/null | head -n1; }

cpu_stat() {
    awk '/^cpu / { t=0; for(i=2;i<=NF;i++) t+=$i; print t, $5+$6; exit }' /proc/stat 2>/dev/null
}
cpu_load_percent() {
    local f="$RUNTIME_DIR/cpu.stat" now prev t1 i1 t2 i2
    [ -d "$RUNTIME_DIR" ] || mkdir -p "$RUNTIME_DIR" 2>/dev/null || return 0
    now="$(cpu_stat)"
    [ -n "$now" ] || return 0
    if [ -s "$f" ]; then
        prev="$(cat "$f" 2>/dev/null || true)"
    else
        printf '%s\n' "$now" > "$f" 2>/dev/null || true
        printf '0'
        printf '%s\n' '0' > "$f.pct" 2>/dev/null || true
        return 0
    fi
    set -- $prev $now
    t1=$1; i1=$2; t2=$3; i2=$4
    if [ -z "$t1" ] || [ -z "$i1" ] || [ -z "$t2" ] || [ -z "$i2" ]; then
        printf '0'
        return 0
    fi
    if [ $((t2 - t1)) -lt 50 ] 2>/dev/null && [ -s "$f.pct" ]; then
        cat "$f.pct" 2>/dev/null
        return 0
    fi
    [ "$t2" -gt "$t1" ] 2>/dev/null || { printf '0'; return 0; }
    printf '%s\n' "$now" > "$f" 2>/dev/null || true
    printf '%s\n' "$(( (100 * ((t2-t1) - (i2-i1)) + (t2-t1)/2) / (t2-t1) ))" | tee "$f.pct"
}

runtime_uptime_seconds() {
    _u="$(awk 'NR==1 {v=int($1); if(v>=0) print v; exit}' /proc/uptime 2>/dev/null || true)"
    case "$_u" in ''|*[!0-9]*) return 1;; esac
    printf '%s' "$_u"
}

dns_flow_engine() {
    if [ "$(uci -q get dns-manager.global.active_engine 2>/dev/null || :)" = dnscrypt-proxy2 ]; then
        printf '%s' dnscrypt
    else
        printf '%s' dnsmasq
    fi
}
dns_flow_query_enabled() {
    if [ "$1" = dnscrypt ]; then
        [ "$(uci -q get dns-manager.global.dc_query_log 2>/dev/null || :)" = 1 ]
    else
        [ "$(uci -q get dns-manager.global.hdp_query_log 2>/dev/null || :)" = 1 ] &&
            [ "$(uci -q get 'dhcp.@dnsmasq[0].logqueries' 2>/dev/null || :)" = 1 ]
    fi
}
# Read only aggregate dnsmasq counters, without enabling or reading query logs.
dns_flow_metrics_json() {
    local _flow_stats _flow_obj=dnsmasq _flow_forward _flow_local _flow_count
    _flow_stats="$(ubus -S -t 1 call "$_flow_obj" metrics 2>/dev/null)" || {
        # The default OpenWrt instance is "dnsmasq"; some builds name it.
        # If there are multiple alternatives, do not guess which one serves LAN.
        _flow_obj="$(ubus -S -t 1 list 'dnsmasq.*' 2>/dev/null)" || return 0
        case "$_flow_obj" in dnsmasq.*) ;; *) return 0;; esac
        case "$_flow_obj" in *[!A-Za-z0-9._-]*) return 0;; esac
        _flow_stats="$(ubus -S -t 1 call "$_flow_obj" metrics 2>/dev/null)" || return 0
    }
    _flow_forward="$(printf '%s' "$_flow_stats" | jsonfilter -e '@.dns_queries_forwarded' 2>/dev/null)" || return 0
    _flow_local="$(printf '%s' "$_flow_stats" | jsonfilter -e '@.dns_local_answered' 2>/dev/null)" || return 0
    for _flow_count in "$_flow_forward" "$_flow_local"; do
        case "$_flow_count" in ''|*[!0-9]*|0[0-9]*) return 0;; esac
        [ "${#_flow_count}" -le 10 ] || return 0
    done
    printf ',"dns_activity":{"forwarded":%s,"local":%s,"source":' "$_flow_forward" "$_flow_local"
    json_quote "$_flow_obj"
    printf '}'
}
# Read the stock counter: only evictions of still-valid records, not occupancy.
dnsmasq_cache_evictions_json() {
    local _cache_metrics _cache_evicted
    [ "${1:-}" != 0 ] || return 0
    [ "$(dns_flow_engine)" = dnsmasq ] || return 0
    _cache_metrics="$(ubus -S -t 1 call dnsmasq metrics 2>/dev/null)" || return 0
    _cache_evicted="$(printf '%s' "$_cache_metrics" | jsonfilter -e '@.dns_cache_live_freed' 2>/dev/null)" || return 0
    case "$_cache_evicted" in ''|*[!0-9]*|0[0-9]*) return 0;; esac
    [ "${#_cache_evicted}" -le 10 ] || return 0
    [ "$_cache_evicted" -le 4294967295 ] 2>/dev/null || return 0
    printf ',"dnsmasq_cache_evicted":%s' "$_cache_evicted"
}
runtime_json() {
    _uptime="$(runtime_uptime_seconds 2>/dev/null || true)"
    [ -n "$_uptime" ] || _uptime=0
    _load="$(cpu_load_percent)"
    _memory="$(awk '
        $1=="MemTotal:" {total=$2}
        $1=="MemAvailable:" {available=$2}
        $1=="MemFree:" {free=$2}
        $1=="Buffers:" {buffers=$2}
        $1=="Cached:" {cached=$2}
        END {
            if (total=="" || total !~ /^[0-9]+$/) {print "null null"; exit}
            if (available=="" && free ~ /^[0-9]+$/) available=free+buffers+cached
            if (available !~ /^[0-9]+$/) available="null"
            print total, available
        }' /proc/meminfo 2>/dev/null || true)"
    _mem_t="${_memory%% *}"; _mem_a="${_memory#* }"
    [ -n "$_mem_t" ] || _mem_t=null
    [ -n "$_mem_a" ] || _mem_a=null
    printf '{"ok":true,"uptime":'; json_quote "$_uptime"
    printf ',"cpu_load":%s,"memory_total_kb":%s,"memory_available_kb":%s' "$_load" "$_mem_t" "$_mem_a"
    if [ "${1:-0}" = 1 ]; then
        local _flow_engine
        _flow_engine="$(dns_flow_engine)"
        printf ',"flow_engine":"%s"' "$_flow_engine"
        if dns_flow_query_enabled "$_flow_engine" || { [ "$_flow_engine" = dnscrypt ] && dns_flow_query_enabled dnsmasq; }; then
            printf ',"query_status":"enabled"'
        else
            printf ',"query_status":"disabled"'
            dns_flow_metrics_json
        fi
    fi
    printf '}'
}
connectivity_json() {
    # Probe numeric addresses, not DNS. Use an alternate network only after failure;
    # IPv6-only routers should not wait for IPv4 timeouts.
    local _targets _host _output _latency _v4 _v6
    _v4="$(ip -4 route show default 2>/dev/null || true)"
    _v6="$(ip -6 route show default 2>/dev/null || true)"
    if [ -n "$_v6" ] && [ -z "$_v4" ]; then
        _targets='2a02:6b8::feed:0ff 2606:4700:4700::1111'
    elif [ -n "$_v6" ]; then
        _targets='77.88.8.8 1.1.1.1 2606:4700:4700::1111'
    else
        _targets='77.88.8.8 1.1.1.1'
    fi
    for _host in $_targets; do
        if _output="$(LC_ALL=C ping -n -c 1 -W 1 -w 2 "$_host" 2>/dev/null)"; then
            _latency="$(printf '%s\n' "$_output" | awk 'match($0, /time[=<][0-9]+([.][0-9]+)?/) {print substr($0, RSTART+4, RLENGTH-4); exit}')"
            _latency="${_latency#=}"
            printf '{"ok":true,"reachable":true,"latency":'
            json_quote "$_latency"
            printf '}\n'
            return
        fi
    done
    printf '{"ok":true,"reachable":false,"latency":""}\n'
}
detect_steer_dns_runtime() {
    STEER_DNS_ACTIVE=0
    STEER_DNS_SOURCE="none"
    # Steer is optional. Absence of Steer is the normal standalone mode.
    if [ -x /etc/init.d/steer ] && /etc/init.d/steer running >/dev/null 2>&1; then
        :
    elif ps w 2>/dev/null | grep -Eq '[s]teer(d)?([[:space:]]|/)' ; then
        :
    else
        return 0
    fi
    _lan_dev="$(uci -q get network.lan.device 2>/dev/null)"
    _lan_if="$(uci -q get network.lan.ifname 2>/dev/null)"
    if command -v nft >/dev/null 2>&1 && nft -a list chain inet steer prerouting_dns 2>/dev/null |
        awk '/dport[[:space:]]+53/ && /redirect[[:space:]]+to[[:space:]]*:5300([[:space:]]|$)/ { found=1 } END { exit(found ? 0 : 1) }'; then
        STEER_DNS_ACTIVE=1
        STEER_DNS_SOURCE="Steer"
        return 0
    fi
    if command -v nft >/dev/null 2>&1 && nft -a list ruleset 2>/dev/null | awk -v ld="$_lan_dev" -v li="$_lan_if" '
        /dport[[:space:]]+53/ && /5300/ && /(redirect[[:space:]]+to|dnat[[:space:]]+to)/ {
            ok=0
            if ($0 ~ /iifname[[:space:]]+"br-lan"/) ok=1
            if (ld != "" && index($0,"iifname \"" ld "\"")>0) ok=1
            if (li != "" && index($0,"iifname \"" li "\"")>0) ok=1
            if (ok) found=1
        }
        END { exit(found ? 0 : 1) }
    ' >/dev/null 2>&1; then
        STEER_DNS_ACTIVE=1
        STEER_DNS_SOURCE="Steer"
    elif command -v iptables >/dev/null 2>&1; then
        _rules=""
        if command -v iptables-save >/dev/null 2>&1; then
            _rules="$(iptables-save -t nat 2>/dev/null || true)"
        else
            _rules="$(iptables -t nat -S PREROUTING 2>/dev/null || true)"
        fi
        if [ -n "$_rules" ] && printf '%s\n' "$_rules" | awk -v ld="$_lan_dev" -v li="$_lan_if" '
            function has_input_dev(    i) {
                for (i=1; i<NF; i++) if ($i=="-i" && $(i+1)!="") {
                    if ($(i+1)=="br-lan" || (ld!="" && $(i+1)==ld) || (li!="" && $(i+1)==li)) return 1
                }
                return 0
            }
            /-A PREROUTING / && has_input_dev() && /--dport[[:space:]]+53/ &&
            (/(REDIRECT.*--to-ports[[:space:]]+5300([[:space:]]|$))/ ||
             /(DNAT.*:[[:space:]]*5300([[:space:]]|$))/) { found=1 }
            END { exit(found ? 0 : 1) }
        ' >/dev/null 2>&1; then
            STEER_DNS_ACTIVE=1
            STEER_DNS_SOURCE="Steer"
        fi
    fi
    return 0
}
steer_service_present() {
    [ -x /etc/init.d/steer ]
}
steer_service_running() {
    [ -x /etc/init.d/steer ] && /etc/init.d/steer running >/dev/null 2>&1
}


page_header_json() {
    _ph_meta="$STATE_DIR/dns-test-results.meta"
    [ -r "$_ph_meta" ] || _ph_meta="$PERSIST_STATE_DIR/dns-test-results.meta"
    _ph_last="$(sed -n 's/^timestamp=//p' "$_ph_meta" 2>/dev/null | head -n1)"
    _ph_scope="$(sed -n 's/^test_scope=//p' "$_ph_meta" 2>/dev/null | head -n1)"
    [ -n "$_ph_scope" ] || _ph_scope=all
    _ph_lv="$(read_installed_luci_version)"
    printf ',"luci_version":'; json_quote "$_ph_lv"
    printf ',"last_full_test":'; json_quote "$_ph_last"
    printf ',"last_full_test_scope":'; json_quote "$_ph_scope"
    _ph_watchdog_file="$STATE_DIR/dns-watchdog-check-results.conf"
    _ph_watchdog_at="$(sed -n 's/^timestamp=//p' "$_ph_watchdog_file" 2>/dev/null | head -n1)"
    _ph_watchdog_cat="$(sed -n 's/^category=//p' "$_ph_watchdog_file" 2>/dev/null | head -n1)"
    case "$_ph_watchdog_at" in ''|*[!0-9]*) _ph_watchdog_at=0;; esac
    [ -n "$_ph_watchdog_cat" ] || _ph_watchdog_cat=unknown
    printf ',"watchdog_last_check":%s,"watchdog_last_category":' "$_ph_watchdog_at"; json_quote "$_ph_watchdog_cat"
    _ph_dnscrypt_status="$(awk -F'|' '$1=="record" && $3=="dnscrypt_pool" {print $6; exit}' "$_ph_watchdog_file" 2>/dev/null)"
    case "$_ph_dnscrypt_status" in OK|FAIL) ;; *) _ph_dnscrypt_status=unknown;; esac
    printf ',"watchdog_dnscrypt_status":'; json_quote "$_ph_dnscrypt_status"
    _ph_regional="$(cfg_get REGIONAL_MODE)"
    case "$_ph_regional" in doh|legacy|yandex|isp) ;; *) [ -n "$(cfg_get SLOT_RU)" ] && _ph_regional=legacy || _ph_regional=doh;; esac
    printf ',"regional_mode":'; json_quote "$_ph_regional"
    printf ',"regional_isp_ips":'; json_quote "$(cfg_get REGIONAL_ISP_IPS)"
    printf ',"bootstrap_selected":'; json_quote "$(cfg_get BOOTSTRAP_DNS_SELECTED)"
    printf ',"bootstrap_preset_ids":'; json_quote "$(cfg_get BOOTSTRAP_PRESET_IDS)"
    printf ',"bootstrap_extra":'; json_quote "$(cfg_get BOOTSTRAP_EXTRA)"
    printf ',"bootstrap_metadata_snapshot":'; json_quote "$(cfg_get BOOTSTRAP_METADATA_SNAPSHOT)"
}

lan_devices_json() {
    _ld_tmp="$(mktemp /tmp/dns-manager-lan-devices.XXXXXX 2>/dev/null)" || {
        printf '{"ok":false,"error":"Не удалось создать временный файл","devices":[]}\n'
        return 0
    }
    _ld_merged="$_ld_tmp.merged"
    : > "$_ld_tmp"

    # Active DHCP leases known to dnsmasq.
    if [ -r /tmp/dhcp.leases ]; then
        awk -F '[[:space:]]+' -v now="$(date +%s 2>/dev/null || true)" '
            NF >= 3 && ($1 == 0 || $1+0 > now+0) &&
            $2 ~ /^[[:xdigit:]][[:xdigit:]]:[[:xdigit:]][[:xdigit:]]:[[:xdigit:]][[:xdigit:]]:[[:xdigit:]][[:xdigit:]]:[[:xdigit:]][[:xdigit:]]:[[:xdigit:]][[:xdigit:]]$/ &&
            $3 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ {
                name = (NF >= 4 && $4 != "*" ? $4 : "")
                gsub(/[|\t\r\n]/, " ", name)
                printf "%s|%s|%s|DHCP|1\n", tolower($2), $3, name
            }
        ' /tmp/dhcp.leases >> "$_ld_tmp" 2>/dev/null || true
    fi

    # IPv4 neighbours on the LAN bridge, including recent statically addressed clients.
    _ld_dev="$(uci -q get network.lan.device 2>/dev/null || true)"
    [ -n "$_ld_dev" ] || _ld_dev=br-lan
    if [ -r /proc/net/arp ]; then
        awk -v dev="$_ld_dev" '
            NR > 1 && $3 == "0x2" &&
            $4 ~ /^[[:xdigit:]][[:xdigit:]]:[[:xdigit:]][[:xdigit:]]:[[:xdigit:]][[:xdigit:]]:[[:xdigit:]][[:xdigit:]]:[[:xdigit:]][[:xdigit:]]:[[:xdigit:]][[:xdigit:]]$/ &&
            ($6 == "br-lan" || $6 == dev) {
                printf "%s|%s||ARP|1\n", tolower($4), $1
            }
        ' /proc/net/arp >> "$_ld_tmp" 2>/dev/null || true
    fi

    # IPv6 neighbours are discovered from the Linux NDP table when iproute2 is available.
    if command -v ip >/dev/null 2>&1; then
        ip -6 neigh show dev "$_ld_dev" 2>/dev/null | awk '
            $1 ~ /:/ && $0 !~ /[[:space:]](FAILED|INCOMPLETE)([[:space:]]|$)/ {
                mac = ""
                for (i = 2; i < NF; i++) if ($i == "lladdr") mac = tolower($(i + 1))
                if (mac ~ /^[[:xdigit:]][[:xdigit:]]:[[:xdigit:]][[:xdigit:]]:[[:xdigit:]][[:xdigit:]]:[[:xdigit:]][[:xdigit:]]:[[:xdigit:]][[:xdigit:]]:[[:xdigit:]][[:xdigit:]]$/)
                    printf "%s|%s||NDP|1\n", mac, $1
            }
        ' >> "$_ld_tmp" 2>/dev/null || true
    fi

    # Static DHCP host entries remain visible while their devices are offline.
    _ld_hosts="$(uci -q show dhcp 2>/dev/null | sed -n 's/^dhcp\.\([^.=]*\)=host$/\1/p')"
    for _ld_sec in $_ld_hosts; do
        _ld_macs="$(uci -q get "dhcp.$_ld_sec.mac" 2>/dev/null || true)"
        _ld_ip="$(uci -q get "dhcp.$_ld_sec.ip" 2>/dev/null || true)"
        _ld_name="$(uci -q get "dhcp.$_ld_sec.name" 2>/dev/null || true)"
        case "$_ld_ip" in ignore|*:* ) _ld_ip="" ;; esac
        case "$_ld_ip" in *[!0-9.]* ) _ld_ip="" ;; esac
        _ld_name="$(printf '%s' "$_ld_name" | tr '\011\012\015|' '    ')"
        for _ld_mac in $_ld_macs; do
            printf '%s|%s|%s|static DHCP|0\n' "$(printf '%s' "$_ld_mac" | tr 'A-F' 'a-f')" "$_ld_ip" "$_ld_name" >> "$_ld_tmp"
        done
    done

    # Keep saved individual bindings visible after devices go offline.
    if [ -r /etc/dns-manager/config/device-dns.conf ]; then
        awk -F '|' '
            NF >= 2 && $2 ~ /^[1-6](,[1-6])*$/ &&
            $1 ~ /^[[:xdigit:]][[:xdigit:]]:[[:xdigit:]][[:xdigit:]]:[[:xdigit:]][[:xdigit:]]:[[:xdigit:]][[:xdigit:]]:[[:xdigit:]][[:xdigit:]]:[[:xdigit:]][[:xdigit:]]$/ {
                printf "%s|||ASSIGN|0|%s\n", tolower($1), $2
            }
        ' /etc/dns-manager/config/device-dns.conf >> "$_ld_tmp" 2>/dev/null || true
    fi

    # Merge records by MAC; quote every value via json_quote after aggregation.
    awk -F '|' '
        function ismac(m) {
            return m ~ /^[[:xdigit:]][[:xdigit:]]:[[:xdigit:]][[:xdigit:]]:[[:xdigit:]][[:xdigit:]]:[[:xdigit:]][[:xdigit:]]:[[:xdigit:]][[:xdigit:]]:[[:xdigit:]][[:xdigit:]]$/
        }
        {
            mac = tolower($1)
            if (!ismac(mac)) next
            if (!(mac in seen)) { seen[mac] = 1; order[++n] = mac }
            if ($2 != "" && $2 != "ignore" && ip[mac] == "") ip[mac] = $2
            if ($3 != "" && $3 != "*" && name[mac] == "") name[mac] = $3
            if ($4 == "DHCP") source[mac] = "DHCP"
            else if ($4 == "ARP" && source[mac] != "DHCP") source[mac] = "ARP"
            else if ($4 == "NDP" && source[mac] != "DHCP" && source[mac] != "ARP") source[mac] = "NDP"
            else if ($4 == "static DHCP" && source[mac] == "") source[mac] = "static DHCP"
            else if ($4 == "ASSIGN" && source[mac] == "") source[mac] = "ASSIGN"
            if ($6 != "") assigned[mac] = $6
            if ($5 == "1") {
                online[mac] = 1
                addr = $2
                if (addr != "" && !(mac SUBSEP addr in observed)) {
                    observed[mac SUBSEP addr] = 1
                    ips[mac] = ips[mac] (ips[mac] == "" ? "" : ",") addr
                }
            }
        }
        END {
            for (i = 1; i <= n; i++) {
                mac = order[i]
                printf "%s|%s|%s|%s|%s|%s|%s\n", mac, ip[mac], name[mac], source[mac], (online[mac] ? 1 : 0), assigned[mac], ips[mac]
            }
        }
    ' "$_ld_tmp" | LC_ALL=C sort > "$_ld_merged"

    printf '{"ok":true,"devices":['
    _ld_sep=""
    while IFS='|' read -r _ld_mac _ld_ip _ld_name _ld_source _ld_online _ld_assigned_slots _ld_observed; do
        [ -n "$_ld_mac" ] || continue
        printf '%s{"mac":' "$_ld_sep"; json_quote "$_ld_mac"
        printf ',"ip":'; json_quote "$_ld_ip"
        printf ',"name":'; json_quote "$_ld_name"
        printf ',"source":'; json_quote "$_ld_source"
        printf ',"online":%s' "$([ "$_ld_online" = 1 ] && printf 1 || printf 0)"
        printf ',"assigned_slots":'; json_quote "$_ld_assigned_slots"
        printf ',"observed_ips":['
        _ld_ip_sep=""
        while [ -n "$_ld_observed" ]; do
            printf '%s' "$_ld_ip_sep"; json_quote "${_ld_observed%%,*}"
            case "$_ld_observed" in *,*) _ld_observed="${_ld_observed#*,}";; *) _ld_observed="";; esac
            _ld_ip_sep=","
        done
        printf ']}'
        _ld_sep=","
    done < "$_ld_merged"
    printf ']}\n'
    rm -f "$_ld_tmp" "$_ld_merged" 2>/dev/null || true
}

browser_dns_status_json() {
    _browser_dns=0; _browser_loaded=0
    if [ -f /etc/dnsmasq.d/91-dns-manager-browser.conf ] && [ "$(sed -n '1p' /etc/dnsmasq.d/91-dns-manager-browser.conf 2>/dev/null)" = '# DNS Manager browser DNS hints' ]; then
        _browser_dns=1
        _browser_sec=''
        for _browser_candidate in $(uci show dhcp 2>/dev/null | sed -n 's/^dhcp\.\([^. =]*\)=dnsmasq$/\1/p'); do
            [ -n "$_browser_sec" ] || _browser_sec="$_browser_candidate"
            [ "$(uci -q get "dhcp.$_browser_candidate.interface" 2>/dev/null)" != lan ] || { _browser_sec="$_browser_candidate"; break; }
        done
        [ -n "$_browser_sec" ] && uci -q get "dhcp.$_browser_sec.confdir" 2>/dev/null | tr ' ' '\n' | grep -Fxq /etc/dnsmasq.d && _browser_loaded=1
    fi
    printf ',"browser_dns":%s,"browser_dns_loaded":%s' "$_browser_dns" "$_browser_loaded"
}

diagnose_reverse_dns_json() {
    local address="$1" key ptr outcome=local_miss path now
    # Discover an address only from local state. Even a non-recursive DNS
    # request can be forwarded by some resolvers; do not send one at all.
    case "$address" in ''|*[!0-9a-fA-F:.]*) json_error 'Введите IPv4 или IPv6 без порта и зоны интерфейса.'; return;; esac
    key="$(local_dns_ip_key "$address")"
    [ -n "$key" ] || { json_error 'Введите корректный IPv4 или IPv6.'; return; }
    address="${key#*/}"
    now="$(date +%s)"
    ptr="$(
        {
            for path in /etc/hosts /tmp/hosts/*; do
                [ -f "$path" ] && [ -r "$path" ] || continue
                awk '{sub(/#.*/,""); if(NF>1) for(i=2;i<=NF;i++) print $1,$i}' "$path"
            done
            if [ -r /tmp/dhcp.leases ]; then
                awk -v now="$now" '$1~/^[0-9]+$/ && ($1==0||$1>now) && $4!="*" { print $3,$4 }' /tmp/dhcp.leases
            fi
            uci -q show dhcp | awk -F= '
                { key=$1; val=substr($0,index($0,"=")+1); gsub(/\047/,"",val)
                  if(key~/^dhcp[.][^.]+$/) types[key]=val
                  else if(key~/[.]ip$/){sub(/[.]ip$/,"",key);ips[key]=val}
                  else if(key~/[.]name$/){sub(/[.]name$/,"",key);names[key]=val}
                }
                END{for(key in ips) if((types[key]=="domain"||types[key]=="host")&&names[key]!="") print ips[key],names[key]}
            '
        } | awk -v want="$key" "$(local_dns_address_awk)"'
          NF==2 && ip_key(tolower($1))==want {
            name=tolower($2); sub(/[.]$/,"",name)
            if(length(name)<=253 && name~/^[a-z0-9_][a-z0-9_.-]*$/ && !seen[name]++) {
                print name; if(++n==16) exit
            }
          }
        '
    )"
    [ -z "$ptr" ] || outcome=record
    printf '{"ok":true,"qtype":"PTR","scope":"local","address":'; json_quote "$address"
    printf ',"outcome":'; json_quote "$outcome"
    printf ',"answer":'; json_quote "$ptr"
    printf '}\n'
}

# Preview runs an independent probe without touching dnsmasq, UCI, or the active engine.
advanced_upstream_parse() (
    local input="$1" scheme authority suffix host port key default normalized
    [ "${#input}" -gt 0 ] && [ "${#input}" -le 640 ] || return 1
    case "$input" in *[![:graph:]]*|*'@'*|*'?'*|*'#'*|*'\'*|*'|'*) return 1;; esac
    case "$input" in
        sdns://*)
            suffix=${input#sdns://}
            case "$suffix" in ''|*[!A-Za-z0-9_-]*) return 1;; esac
            [ "${#suffix}" -ge 12 ] || return 1
            printf '%s|%s' stamp "$input"
            return ;;
        *://*)
            scheme=${input%%://*}; authority=${input#*://} ;;
        *) scheme=udp; authority=$input ;;
    esac
    case "$scheme" in https|h3) default=443;; tls|quic) default=853;; udp|tcp) default=53;; *) return 1;; esac
    case "$authority" in
        */*) suffix=/${authority#*/}; authority=${authority%%/*} ;;
        *) suffix='' ;;
    esac
    if [ "$scheme" = https ] || [ "$scheme" = h3 ]; then
        [ -n "$suffix" ] || suffix='/dns-query'
        case "$suffix" in *[!A-Za-z0-9._~/%!\$\&\'\(\)\*\+,\;=:-]*) return 1;; esac
    else
        [ -z "$suffix" ] || return 1
    fi
    [ -n "$authority" ] || return 1
    port=$default
    case "$authority" in
        \[*)
            case "$authority" in *\]*) ;; *) return 1;; esac
            host=${authority#\[}; host=${host%%\]*}
            case "${authority#*\]}" in '') ;; :*) port=${authority##*:};; *) return 1;; esac
            [ "$authority" = "[$host]" ] || [ "$authority" = "[$host]:$port" ] || return 1
            case "$host" in ''|*[!0-9a-fA-F:.]*) return 1;; esac
            key="$(local_dns_ip_key "$host")"
            case "$key" in 6/0:0:0:0:0:0:0:0) return 1;; 6/*) ;; *) return 1;; esac
            normalized="[$host]" ;;
        *:*:*)
            # Only a plain address can omit IPv6 brackets. A URL must be unambiguous.
            [ "$input" = "$authority" ] || return 1
            case "$authority" in *[!0-9a-fA-F:.]*) return 1;; esac
            key="$(local_dns_ip_key "$authority")"
            case "$key" in 6/0:0:0:0:0:0:0:0) return 1;; 6/*) ;; *) return 1;; esac
            normalized="[$authority]" ;;
        *)
            host=${authority%%:*}
            [ "$host" = "$authority" ] || port=${authority##*:}
            case "$host" in ''|*[!A-Za-z0-9.-]*) return 1;; esac
            case "$host" in
                *[!0-9.]*) printf '%s\n' "$host" | LC_ALL=C awk '
                    {sub(/[.]$/,""); if(length($0)<1||length($0)>253) exit 1
                     n=split($0,a,/[.]/); for(i=1;i<=n;i++) if(length(a[i])>63||a[i]!~/^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?$/) exit 1}
                    ' || return 1 ;;
                *) key="$(local_dns_ip_key "$host")"; [ "$key" = "4/$host" ] && [ "$host" != 0.0.0.0 ] || return 1 ;;
            esac
            normalized=$host ;;
    esac
    case "$port" in ''|*[!0-9]*) return 1;; esac
    [ "${#port}" -le 5 ] && [ "$port" -gt 0 ] && [ "$port" -le 65535 ] || return 1
    printf '%s|%s://%s:%s%s' "$scheme" "$scheme" "$normalized" "$port" "$suffix"
)
# Called only by the switch worker / RPC dispatcher. Persist canonical values,
# not a shell command. No UCI, network, or service side effects.
dnsproxy_normalize() (
    local raw parsed addr n=0 seen='|' host proto key port
    while IFS= read -r raw || [ -n "$raw" ]; do
        [ -n "$raw" ] || continue
        parsed="$(advanced_upstream_parse "$raw")" || return 1
        proto=${parsed%%|*}; addr=${parsed#*|}
        case "$proto" in
            stamp)
                # First 8 bits of the stamp: DNSCrypt (1), DoH (2), DoT (3)
                # or DoQ (4). Reject relays, Oblivious and plain DNS stamps.
                case "$addr" in sdns://A[QRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-]*|sdns://B[ABCDEFGHIJKLMNOP]*) ;; *) return 1;; esac ;;
            *)
                host=${addr#*://}; host=${host%%/*}; port=${host##*:}
                host=${host%:*}; host=${host#\[}; host=${host%\]}
                key="$(local_dns_ip_key "$host" 2>/dev/null || true)"
                case "$key" in 4/127.*|6/0:0:0:0:0:0:0:1|6/0:0:0:0:0:ffff:7f*) return 1;; esac
                case "$(printf '%s' "$host" | tr A-Z a-z)" in localhost|localhost.|*.localhost|*.localhost.) return 1;; esac
                case "$proto:$port" in
                    udp:53|tcp:53)
                        # Avoid forwarding dnsmasq back to the router's own LAN IP.
                        if command -v ip >/dev/null 2>&1 && ip route get "$host" 2>/dev/null | grep -q '^local '; then return 1; fi ;;
                esac ;;
        esac
        case "$seen" in *"|$addr|"*) continue;; esac
        seen="$seen$addr|"; n=$((n+1)); [ "$n" -le 6 ] || return 1
        printf 'server|%s\n' "$addr"
    done
    [ "$n" -gt 0 ]
)

probe_upstream_owned_udp() {
    local proc="$1" port="$2" hex node fd
    hex="$(printf '%04X' "$port")"
    node="$(awk -v a="0100007F:$hex" '$2==a {print $10; exit}' /proc/net/udp)"
    [ -n "$node" ] || return 1
    for fd in /proc/"$proc"/fd/*; do
        [ "$(readlink "$fd" 2>/dev/null)" = "socket:[$node]" ] && return 0
    done
    return 1
}
probe_upstream_json() (
    local raw parsed protocol addr bin available temp pid p i start end ms
    raw="$(jget upstream)"
    parsed="$(advanced_upstream_parse "$raw")" || { json_error 'Адрес не распознан. Для IPv6 с портом используйте квадратные скобки.'; return; }
    protocol=${parsed%%|*}; addr=${parsed#*|}
    bin="$(command -v dnsproxy 2>/dev/null)" || { json_error 'Для этой проверки нужен пакет dnsproxy.'; return; }
    command -v dig >/dev/null 2>&1 || { json_error 'Для этой проверки нужен пакет bind-dig.'; return; }
    available="$(awk '/^MemAvailable:/{print $2}' /proc/meminfo)"
    case "$available" in ''|*[!0-9]*) available=0;; esac
    [ "$available" -ge 32000 ] || { json_error 'Недостаточно свободной памяти для отдельной проверки. Текущий DNS не изменён.'; return; }
    mkdir -p "$RUNTIME_DIR" || { json_error 'Не удалось создать временное состояние проверки.'; return; }
    command -v flock >/dev/null 2>&1 || { json_error 'Для безопасного запуска проверки нужен flock.'; return; }
    umask 077
    exec 9>"$RUNTIME_DIR/upstream-probe.lock"
    flock -n 9 || { json_error 'Уже идёт проверка другого DNS-сервера.'; return; }
    pid=''; temp=''
    probe_finish() {
        trap - EXIT HUP INT TERM
        if [ -n "$pid" ]; then
            kill "$pid" 2>/dev/null || :
            wait "$pid" 2>/dev/null || :
        fi
        [ -z "$temp" ] || { rm -f -- "$temp/wire"; rmdir "$temp" 2>/dev/null || :; }
    }
    trap probe_finish EXIT
    trap 'exit 1' HUP INT TERM
    umask 077
    temp="$(mktemp -d "$RUNTIME_DIR/upstream-probe.XXXXXX")" || { json_error 'Не удалось создать временное состояние проверки.'; return; }
    p=$(( 15500 + $$ % 400 ))
    # The kernel is authoritative: never query a port belonging to another process.
    GOMAXPROCS=2 GOMEMLIMIT=24MiB "$bin" -l 127.0.0.1 -p "$p" -u "$addr" -b 127.0.0.1:53 --timeout=4s --max-go-routines=16 </dev/null >/dev/null 2>&1 9>&- &
    pid=$!
    i=0
    until probe_upstream_owned_udp "$pid" "$p"; do
        if ! kill -0 "$pid" 2>/dev/null || [ "$i" -ge 3 ]; then
            json_error 'dnsproxy не запустил проверку. Проверьте формат адреса и версию пакета.'
            return
        fi
        i=$((i+1)); sleep 1
    done
    start="$(date +%s)"
    dig -r +notcp +ignore +noedns +time=5 +tries=1 "@127.0.0.1" -p "$p" example.org A > "$temp/wire" 2>/dev/null || :
    if ! awk '/status: NOERROR[, ]/{ok=1} /^example[.]org[.][[:space:]]/ && $4=="A" && $5~/^[0-9]+[.][0-9]+[.][0-9]+[.][0-9]+$/ {answer=1} END{exit !(ok&&answer)}' "$temp/wire"; then
        json_error 'Нет рабочего DNS-ответа от этого сервера. Другой протокол автоматически не подставлялся.'
        return
    fi
    end="$(date +%s)"
    ms="$(awk '$1==";;" && $2=="Query" && $3=="time:" && $4~/^[0-9]+$/ {print $4; exit}' "$temp/wire")"
    if [ -z "$ms" ]; then ms=$(( (end-start)*1000 )); fi
    printf '{"ok":true,"protocol":"%s","latency_ms":%s}\n' "$protocol" "$ms"
)

diagnose_domain_json() {
    local domain qtype answer rc outcome rcode lookup slot names item rules explain engine id label
    domain="$(jget domain | tr 'A-Z' 'a-z')"
    qtype="$(jget qtype | tr 'a-z' 'A-Z')"
    case "$qtype" in
        '') qtype=A;;
        PTR) diagnose_reverse_dns_json "$domain"; return;;
        A|AAAA|HTTPS|SVCB|CNAME|MX|TXT) ;;
        *) json_error 'Неизвестный тип DNS-записи.'; return;;
    esac
    case "$domain" in ''|.*|*.|*..*|*[!a-z0-9.-]*) json_error 'Введите домен латиницей или в формате Punycode.'; return;; esac
    [ "${#domain}" -le 253 ] || { json_error 'Слишком длинное имя домена.'; return; }
    if ! printf '%s\n' "$domain" | awk -F. '{for(i=1;i<=NF;i++) if(length($i)>63 || $i !~ /^[a-z0-9]([a-z0-9-]*[a-z0-9])?$/) exit 1}'; then
        json_error 'Проверьте длину и дефисы в имени домена.'; return
    fi
    # Always inspect the router's listener. Do not query public resolvers or guess
    # which upstream answered. Older BusyBox builds have no HTTPS/SVCB names.
    outcome=unknown
    if command -v dig >/dev/null 2>&1; then
        lookup=dig
        rc=0
        answer="$(LC_ALL=C dig +nosearch +time=3 +tries=1 +noall +comments +answer @127.0.0.1 "$domain" "$qtype" 2>&1)" || rc=$?
        rcode="$(printf '%s\n' "$answer" | sed -n 's/^;; ->>HEADER<<- .*status: \([A-Z0-9]*\),.*/\1/p' | head -n1)"
        if [ "$rc" -eq 0 ] && [ -n "$rcode" ]; then
            case "$rcode" in
                NXDOMAIN) outcome=nxdomain;;
                NOERROR)
                    if printf '%s\n' "$answer" | awk -v t="$qtype" '$0 !~ /^;/ && $3=="IN" && ($4==t || (t=="HTTPS" && $4=="TYPE65") || (t=="SVCB" && $4=="TYPE64")) { found=1 } END { exit !found }'; then
                        outcome=record
                    else outcome=nodata; fi;;
                *) outcome=dns_error;;
            esac
        elif printf '%s\n' "$answer" | grep -qiE 'timed out|no servers could be reached|connection refused'; then outcome=timeout; fi
    else
        case "$qtype" in A|AAAA) ;; *) json_error 'Для этого типа записи нужен пакет bind-dig. A и AAAA доступны без него.'; return;; esac
        command -v nslookup >/dev/null 2>&1 || { json_error 'Не найден инструмент проверки DNS (nslookup или dig).'; return; }
        lookup=nslookup
        rc=0
        answer="$(LC_ALL=C nslookup -type="$qtype" -timeout=3 -retry=1 "$domain" 127.0.0.1 2>&1)" || rc=$?
        if printf '%s\n' "$answer" | grep -qiE ':[[:space:]]*NXDOMAIN[[:space:]]*$'; then outcome=nxdomain
        elif printf '%s\n' "$answer" | grep -qiE ':[[:space:]]*(SERVFAIL|REFUSED|FORMERR|NOTIMP)[[:space:]]*$'; then outcome=dns_error
        elif printf '%s\n' "$answer" | grep -qiE 'timed out|no servers could be reached|connection refused'; then outcome=timeout
        elif [ "$rc" -eq 0 ] && printf '%s\n' "$answer" | awk -v t="$qtype" '
            /^Name[[:space:]]*:/ { name=1 }
            name && /^Address([[:space:]]+[0-9]+)?[[:space:]]*:/ {
                addr=$0; sub(/^[^:]*:[[:space:]]*/, "", addr); sub(/[[:space:]].*$/, "", addr)
                if (t=="A" && addr ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/) found=1
                if (t=="AAAA" && addr ~ /^[a-fA-F0-9:.]+$/ && index(addr,":")) found=1
            }
            END { exit !found }
        '; then outcome=record
        elif printf '%s\n' "$answer" | grep -qiE ':[[:space:]]*(no answer|NODATA)[[:space:]]*$'; then outcome=nodata
        # BusyBox emits only its trusted local-server heading for a successful NOERROR without records.
        elif [ "$rc" -eq 0 ] && printf '%s\n' "$answer" | awk '
            /^[[:space:]]*$/ || /^Non-authoritative answer:[[:space:]]*$/ { next }
            /^Server:[[:space:]]+127\.0\.0\.1[[:space:]]*$/ && !server && !addr { server=1; next }
            /^Address:[[:space:]]+127\.0\.0\.1([:#][0-9]+)?[[:space:]]*$/ && server && !addr { addr=1; next }
            { unexpected=1 }
            END { exit !(server && addr && !unexpected) }
        '; then outcome=nodata; fi
    fi
    rules=''
    for slot in 1 2 3 4 5 6; do
        names="$(cfg_get "SLOT_${slot}_DOMAINS" | tr 'A-Z,' 'a-z ')"
        id="$(cfg_get "SLOT_${slot}")"
        label="$(catalog_field "$id" 4 2>/dev/null || true)"
        [ -n "$label" ] || label="${id:-сервер не выбран}"
        for item in $names; do
            case "$domain" in "$item"|*."$item") rules="${rules}${rules:+, }DNS $slot: $label ($item)";; esac
        done
    done
    [ -n "$rules" ] || rules='Для домена отдельное правило DNS Manager не задано.'
    explain='Steer недоступен или не запущен.'
    if command -v steer >/dev/null 2>&1 && ubus call service list '{"name":"steer"}' 2>/dev/null | grep -q '"running": *true'; then
        explain="$(steer explain "$domain" 2>&1)" || explain='Не удалось получить данные Steer.'
    fi
    engine="$(uci -q get dns-manager.global.active_engine 2>/dev/null || true)"
    printf '{"ok":true,"query_ok":%s,"engine":' "$( [ "$rc" -eq 0 ] && printf true || printf false )"
    json_quote "$engine"; printf ',"qtype":'; json_quote "$qtype"; printf ',"lookup":'; json_quote "$lookup"; printf ',"outcome":'; json_quote "$outcome"; printf ',"answer":'
    json_quote "$answer"; printf ',"configured_rules":'; json_quote "$rules"
    printf ',"steer":'; json_quote "$explain"; printf '}'
}

dns_port_path_json() {
    local sockets listeners rules routes proc proto owner scope target sep
    sockets=''
    if sockets="$(netstat -lnptu 2>/dev/null)"; then
        printf ',"dns53_listeners":['
        listeners="$(printf '%s\n' "$sockets" | awk '
            $1 ~ /^(tcp|udp)6?$/ && $4 ~ /:53$/ {
                p=$NF; if(p ~ /^[0-9]+\//) sub(/^[0-9]+\//,"",p); else p="?"
                t=toupper(substr($1,1,3)); if(!seen[p,t]++) print p "|" t
            }' | head -n 16)"
        sep=""
        while IFS='|' read -r proc proto; do
            [ -n "$proc" ] || continue
            printf '%s{"program":' "$sep"; json_quote "$proc"; printf ',"protocol":'; json_quote "$proto"; printf '}'
            sep=,
        done <<EOF_PORT53_LISTEN
$listeners
EOF_PORT53_LISTEN
        printf ']'
    fi
    if rules="$(nft list ruleset 2>/dev/null)"; then
        printf ',"dns53_redirects":['
        # Identify a service only when the active table/chain or a Manager-owned
        # rule label establishes it. A running process is not proof of ownership.
        routes="$(printf '%s\n' "$rules" | awk '
            /^table[[:space:]]/ { table=$3; chain="" }
            $1=="chain" { chain=$2 }
            /dport[[:space:]]+(53([[:space:]]|$)|\{[^}]*([ ,{])53([ ,}]))/ &&
            /(redirect|dnat)([[:space:]]+(ip|ip6))?[[:space:]]+to[[:space:]]+/ {
                path=table "/" chain; iface=""
                if(match($0,/iifname[[:space:]]+"[^"]+"/)) {
                    iface=substr($0,RSTART,RLENGTH);gsub(/"/,"",iface);sub(/^iifname[[:space:]]+/,"",iface)
                }
                destination=""
                if(match($0,/(redirect|dnat)([[:space:]]+(ip|ip6))?[[:space:]]+to[[:space:]]+/))destination=substr($0,RSTART+RLENGTH)
                split(destination,part,/[[:space:]]+/); destination=part[1]
                endpoint=destination; sub(/^\[/,"",endpoint); sub(/\]/,"",endpoint)
                if(endpoint ~ /^[0-9a-fA-F.:-]+$/ && endpoint ~ /[0-9]/) {
                    label=path
                    if(table=="steer" && chain=="prerouting_dns" && destination ~ /:5300$/) label="Steer"
                    else if(table=="dawnline") label="Dawnline"
                    else if(table=="dm_device_dns" || $0 ~ /!fw4: Force-DNS-DNSCrypt"/) label="DNS Manager"
                    scope=iface!=""?iface:path
                    if(!seen[label,scope,destination]++) print label "|" scope "|" destination
                }
            }' | head -n 20)"
        sep=""
        while IFS='|' read -r owner scope target; do
            [ -n "$target" ] || continue
            printf '%s{"owner":' "$sep"; json_quote "$owner"; printf ',"scope":'; json_quote "$scope"; printf ',"target":'; json_quote "$target"; printf '}'
            sep=,
        done <<EOF_PORT53_ROUTE
$routes
EOF_PORT53_ROUTE
        printf ']'
    fi
}

network_status_json() {
    _profile="$(cfg_get DNS_PROFILE)"; [ -n "$_profile" ] || _profile=none
    _mode="$(cfg_get DNS_SELECTION_MODE)"; [ -n "$_mode" ] || _mode=none
    _selection_category="$(cfg_get DNS_SELECTION_CATEGORY)"; [ -n "$_selection_category" ] || _selection_category=none
    _watchdog="$(cfg_get WATCHDOG_ENABLED)"; [ -n "$_watchdog" ] || _watchdog=0
    _watchdog_autoreplace="$(cfg_get WATCHDOG_AUTOREPLACE)"
    case "$_watchdog_autoreplace" in 0|1) ;; *) _watchdog_autoreplace="$_watchdog";; esac
    _watchdog_interval="$(cfg_get WATCHDOG_INTERVAL 2>/dev/null || printf 120)"
    case "$_watchdog_interval" in ''|*[!0-9]*) _watchdog_interval=120;; esac
    _watchdog_backend=cron
    _watchdog_threshold="$(cfg_get WATCHDOG_FAIL_THRESHOLD 2>/dev/null || printf 2)"
    case "$_watchdog_threshold" in ''|*[!0-9]*) _watchdog_threshold=2;; esac
    _watchdog_repair_cooldown="$(manager_const_num WATCHDOG_REPAIR_COOLDOWN 300)"
    _watchdog_max_restarts="$(manager_const_num WATCHDOG_MAX_RESTARTS 2)"
    _watchdog_guard_interval="$(manager_const_num WATCHDOG_GUARD_INTERVAL 3600)"
    _cache_cur="$(uci -q get dhcp.@dnsmasq[0].cachesize 2>/dev/null || true)"
    _cache_stock=""
    if [ -r /rom/etc/config/dhcp ]; then _cache_stock="$(uci -q -c /rom/etc/config get dhcp.@dnsmasq[0].cachesize 2>/dev/null || true)"; fi
    [ -n "$_cache_stock" ] || _cache_stock=1000
    if [ "$_cache_cur" = "$_cache_stock" ]; then _cache_state=0
    elif [ "$_cache_cur" = 4096 ]; then _cache_state=1
    else _cache_state=2
    fi
    _ws=0; watchdog_service_enabled && _ws=1 || true
    _wr=0; watchdog_service_running && _wr=1 || true
    _wl=0; watchdog_loop_running && _wl=1 || true
    printf '{"ok":true'; page_header_json
    printf ',"watchdog":'; json_quote "$_watchdog"
    printf ',"profile":'; json_quote "$_profile"; printf ',"profile_mode":'; json_quote "$_mode"; printf ',"selection_category":'; json_quote "$_selection_category"
    printf ',"watchdog_backend":'; json_quote "$_watchdog_backend"
    printf ',"watchdog_interval":%s,"watchdog_service":%s,"watchdog_service_enabled":%s,"watchdog_loop":%s' "$_watchdog_interval" "$_wr" "$_ws" "$_wl"
    printf ',"watchdog_autoreplace":%s' "$_watchdog_autoreplace"
    printf ',"watchdog_fail_threshold":%s,"watchdog_repair_cooldown":%s,"watchdog_max_restarts":%s,"watchdog_guard_interval":%s' "$_watchdog_threshold" "$_watchdog_repair_cooldown" "$_watchdog_max_restarts" "$_watchdog_guard_interval"
    _watchdog_check_file="$STATE_DIR/dns-watchdog-check-results.conf"
    _watchdog_last_check="$(sed -n 's/^timestamp=//p' "$_watchdog_check_file" 2>/dev/null | head -n1)"
    _watchdog_last_checked="$(sed -n 's/^checked=//p' "$_watchdog_check_file" 2>/dev/null | head -n1)"
    _watchdog_last_failed="$(sed -n 's/^failed=//p' "$_watchdog_check_file" 2>/dev/null | head -n1)"
    _watchdog_last_category="$(sed -n 's/^category=//p' "$_watchdog_check_file" 2>/dev/null | head -n1)"
    case "$_watchdog_last_check" in ''|*[!0-9]*) _watchdog_last_check=0;; esac
    case "$_watchdog_last_checked" in ''|*[!0-9]*) _watchdog_last_checked=0;; esac
    case "$_watchdog_last_failed" in ''|*[!0-9]*) _watchdog_last_failed=0;; esac
    [ -n "$_watchdog_last_category" ] || _watchdog_last_category=unknown
    printf ',"watchdog_last_check":%s,"watchdog_last_checked":%s,"watchdog_last_failed":%s' "$_watchdog_last_check" "$_watchdog_last_checked" "$_watchdog_last_failed"
    printf ',"watchdog_last_records":['
    _wd_rec_sep=""
    if [ -r "$_watchdog_check_file" ]; then
        while IFS='|' read -r _wd_rec_tag _wd_rec_slot _wd_rec_id _wd_rec_cat _wd_rec_name _wd_rec_status; do
            [ "$_wd_rec_tag" = record ] || continue
            case "$_wd_rec_status" in OK|FAIL|NO_LISTENER|SKIPPED) ;; *) _wd_rec_status=SKIPPED;; esac
            [ -n "$_wd_rec_name" ] || _wd_rec_name="DNS $_wd_rec_slot"
            printf '%s{"slot":' "$_wd_rec_sep"; json_quote "$_wd_rec_slot"
            printf ',"id":'; json_quote "$_wd_rec_id"
            printf ',"name":'; json_quote "$_wd_rec_name"
            printf ',"category":'; json_quote "$_wd_rec_cat"
            printf ',"status":'; json_quote "$_wd_rec_status"
            printf '}'
            _wd_rec_sep=","
        done < "$_watchdog_check_file"
    fi
    printf ']'
    _cache_total="${_cache_cur:-1000}"
    _cache_ttl="$(uci -q get 'dhcp.@dnsmasq[0].min_cache_ttl' 2>/dev/null || true)"
    case "$_cache_total" in ''|*[!0-9]*|0[0-9]*) _cache_total=1000;; esac
    case "$_cache_ttl" in ''|*[!0-9]*|0[0-9]*) _cache_ttl=0;; esac
    printf ',"dnsmasq_perf_state":%s,"cache_total":%s,"cache_ttl":%s' "$_cache_state" "$_cache_total" "$_cache_ttl"
    _query_enabled=0
    [ "$(uci -q get dns-manager.global.hdp_query_log 2>/dev/null || :)" = 1 ] && [ "$(uci -q get 'dhcp.@dnsmasq[0].logqueries' 2>/dev/null || :)" = 1 ] && _query_enabled=1
    printf ',"hdp_query_log":%s' "$_query_enabled"
    detect_steer_dns_runtime >/dev/null 2>&1 || true
    printf ',"steer_dns_active":%s' "${STEER_DNS_ACTIVE:-0}"
    browser_dns_status_json
    [ "${1:-0}" != 1 ] || dns_port_path_json
    printf '}'
}

time_status_json() {
    _ntp_preset="$(cfg_get NTP_PRESET)"
    _ntp_servers="$(uci -q get system.ntp.server 2>/dev/null || true)"
    printf '{"ok":true'; page_header_json
    printf ',"ntp_preset":'; json_quote "$_ntp_preset"
    printf ',"ntp_servers":'; json_quote "$_ntp_servers"
    printf '}'
}

page_meta_json() {
    _age="$(cfg_get TEST_RESULTS_MAX_AGE)"
    case "$_age" in ''|*[!0-9]*) _hours=6;; *) _hours=$((_age/3600)); [ "$_hours" -ge 1 ] || _hours=1;; esac
    _engine="$(cat /etc/dns-manager/config/dnscrypt-engine 2>/dev/null)"
    case "$_engine" in dnscrypt-proxy2|dnsproxy) ;; *) _engine=https-dns-proxy;; esac
    _native_status="$(cat "$RUNTIME_DIR/native-catalog-update.status" 2>/dev/null || true)"
    if [ "$_native_status" = running ]; then
        _native_pid="$(cat "$RUNTIME_DIR/native-catalog-update.pid" 2>/dev/null || true)"
        case "$_native_pid" in
            ''|*[!0-9]*) ;;
            *) if ! kill -0 "$_native_pid" 2>/dev/null; then
                _native_status="$(cat "$RUNTIME_DIR/native-catalog-update.status" 2>/dev/null || true)"
                case "$_native_status" in ok|fail) ;; *) _native_status=fail ;; esac
            fi ;;
        esac
    fi
    case "$_native_status" in running|ok|fail) ;; *) _native_status='' ;; esac
    printf '{"ok":true,"test_age_common":%s,"catalog_engine":"%s","native_catalog_check":"%s"}' "$_hours" "$_engine" "$_native_status"
}

doh_status_json() {
    _force="$(cfg_get FORCE_DOH)"; [ -n "$_force" ] || _force=0
    _encrypted_dns="$(cfg_get BLOCK_EXTERNAL_DNS)"
    [ -n "$_encrypted_dns" ] || _encrypted_dns="$_force"
    case "$_encrypted_dns" in 0|1) ;; *) _encrypted_dns=0 ;; esac
    _force_cfg="$(uci -q get https-dns-proxy.config.force_dns 2>/dev/null || true)"
    _force_notrack="$(uci -q get https-dns-proxy.config.notrack_dns 2>/dev/null || true)"
    _force_manager=0
    if [ "$_force" = 1 ]; then
        _force_state="$("$MANAGER_PATH" --force-state 2>/dev/null || true)"
        case "$_force_state" in 1) _force_manager=1;; esac
    fi
    [ "$_force_manager" = 1 ] || { [ "$_force" = 1 ] && [ "$_force_cfg" = 1 ] && [ "$_force_notrack" = 1 ] && _force_manager=1; }

    _steer_installed=0; steer_service_present && _steer_installed=1 || true
    _steer_running=0; steer_service_running && _steer_running=1 || true
    STEER_DNS_ACTIVE=0; STEER_DNS_SOURCE=none
    detect_steer_dns_runtime >/dev/null 2>&1 || true

    # Use the same live-rule check as the toggle readback. Run it in a
    # subshell so its temporary variables cannot change this status response.
    _force_external="$(detect_runtime_force_state; printf '%s' "$FORCE_RUNTIME_EXTERNAL")"
    _force_source=none
    _zapret_running=0
    ps w 2>/dev/null | grep -Eq '[z]ms([[:space:]]|/)|[z]apret([[:space:]]|/)|[z]apret2([[:space:]]|/)|[z]aproxy2([[:space:]]|/)' && _zapret_running=1

    _force_owner=none; _force_status=off
    if [ "$_force_external" = 1 ]; then
        _force_owner=external; _force_status=external
        [ "$_zapret_running" = 1 ] && _force_source='Zapret / внешний' || _force_source='внешний сервис'
    elif [ "$STEER_DNS_ACTIVE" = 1 ]; then
        _force_owner=steer; _force_source=Steer
        [ "$_force" = 1 ] && _force_status=steer || _force_status=other
    elif [ "$_force_manager" = 1 ]; then
        _force_owner=manager; _force_status=manager; _force_source='DNS Manager'
    fi
    _force_both=0; [ "$_force_manager" = 1 ] && [ "$_force_external" = 1 ] && _force_both=1

    _listen="$(ss -lnt 2>/dev/null || netstat -lnt 2>/dev/null || true)"
    _doh_total=0; _doh_running=0; _system_dns_total=0; _doh_instances=""; _doh_first=1
    _i=0
    while uci -q get https-dns-proxy.@https-dns-proxy[$_i] >/dev/null 2>&1; do
        _p="$(uci -q get https-dns-proxy.@https-dns-proxy[$_i].listen_port 2>/dev/null || true)"
        _a="$(uci -q get https-dns-proxy.@https-dns-proxy[$_i].listen_addr 2>/dev/null || true)"
        _u="$(catalog_url_normalize "$(uci -q get https-dns-proxy.@https-dns-proxy[$_i].resolver_url 2>/dev/null || true)")"
        _n="$(uci -q get https-dns-proxy.@https-dns-proxy[$_i].name 2>/dev/null || true)"
        if [ -z "$_n" ] && [ -n "$_u" ]; then _lookup_id="$(catalog_id_for_url "$_u" 2>/dev/null || true)"; [ -n "$_lookup_id" ] && _n="$(catalog_field "$_lookup_id" 4 2>/dev/null || true)"; fi
        case "$_u" in
            https://cloudflare-dns.com/dns-query) [ "$_n" = Cloudflare ] && _n='Cloudflare (Стандарт)';;
            https://dns.google/dns-query) [ "$_n" = 'Google Public DNS' ] && _n='Google';;
        esac
        [ -n "$_n" ] || _n='Пользовательский DNS'
        _run=0
        [ -n "$_p" ] && printf '%s\n' "$_listen" | grep -qE "(^|[[:space:]])[^[:space:]]*:$_p([[:space:]]|$)" && _run=1
        [ "$_run" = 1 ] && _doh_running=$((_doh_running+1))
        _doh_total=$((_doh_total+1))
        _instance_id="$(catalog_id_for_url "$_u" 2>/dev/null || true)"
        _slot=""
        for _s in 1 2 3 4 5 6 RU; do
            _sid="$(cfg_get SLOT_"$_s")"; _sport="$(cfg_get PORT_"$_s")"
            [ -n "$_sid" ] || continue
            [ -n "$_instance_id" ] && [ "$_sid" = "$_instance_id" ] && { _slot="$_s"; break; }
            [ -n "$_sport" ] && [ "$_sport" = "$_p" ] && { _slot="$_s"; break; }
        done
        _result_id="$_instance_id"
        if [ -z "$_slot" ] && [ -n "$_u" ] && [ -n "$_p" ]; then _system_dns_total=$((_system_dns_total+1)); _result_id="$(system_result_id "$_u" "$_p" "$_i")"; fi
        _r=""; [ -n "$_result_id" ] && _r="$(result_for_id "$_result_id" 2>/dev/null || true)"
        _ms="$(printf '%s' "$_r" | awk -F'|' 'NF>=5 {print $4;exit}')"
        _rawst="$(printf '%s' "$_r" | awk -F'|' 'NF>=5 {print $5;exit}')"
        case "$_rawst" in OK) _result_status=OK;; '') _result_status="";; *) _result_status=FAIL;; esac
        [ "$_doh_first" = 1 ] || _doh_instances="$_doh_instances,"
        _doh_first=0
        _last_check=""; [ -n "$_result_id" ] && _last_check="$(last_check_for_id "$_result_id")"
        _obj='{"index":'$(($_i+1))',"id":'$(json_quote "$_instance_id")',"name":'$(json_quote "$_n")',"port":'$(json_quote "$_p")',"listen_addr":'$(json_quote "$_a")',"url":'$(json_quote "$_u")',"running":'$_run',"slot":'$(json_quote "$_slot")',"ping":'$(json_quote "$_ms")',"status":'$(json_quote "$_result_status")',"last_check":'$(json_quote "$_last_check")'}'
        _doh_instances="$_doh_instances$_obj"
        _i=$((_i+1))
    done

    _expected=0; _match=0
    for _s in 1 2 3 4 5 6 RU; do
        _id="$(cfg_get SLOT_"$_s")"; _port="$(cfg_get PORT_"$_s")"
        [ -n "$_id" ] && [ -n "$_port" ] || continue
        _expected=$((_expected+1))
        _url="$(catalog_field "$_id" 5 2>/dev/null || true)"
        [ -n "$_url" ] || continue
        _url_cmp="$(catalog_url_normalize "$_url")"
        _j=0
        while uci -q get https-dns-proxy.@https-dns-proxy[$_j] >/dev/null 2>&1; do
            _up="$(uci -q get https-dns-proxy.@https-dns-proxy[$_j].listen_port 2>/dev/null || true)"
            _uu="$(catalog_url_normalize "$(uci -q get https-dns-proxy.@https-dns-proxy[$_j].resolver_url 2>/dev/null || true)")"
            [ "$_up" = "$_port" ] && [ "$_uu" = "$_url_cmp" ] && { _match=$((_match+1)); break; }
            _j=$((_j+1))
        done
    done
    _mode_cfg="$(cfg_get DNS_SELECTION_MODE)"; _selection_category_cfg="$(cfg_get DNS_SELECTION_CATEGORY)"
    _profile=none; _mode=none; _selection_category=none
    if [ "$_doh_total" -gt 0 ] && [ "$_doh_total" -eq "$_expected" ] && [ "$_match" -eq "$_expected" ]; then
        case "$_mode_cfg:$_selection_category_cfg" in
            quick:bypass|profile:bypass|profile:clean|profile:security|profile:privacy|profile:adblock|profile:family|profile:dnssec) _profile=hybrid; _mode="$_mode_cfg"; _selection_category="$_selection_category_cfg";;
            *) _profile=custom; _mode=manual;;
        esac
    fi

    _pjs=""; _pjr=""; _pjp=""; _pjsd=""; _pjf=""; _pjm=""
    if [ -r "$JOB_DIR/profile/state" ]; then
        _pjs="$(sed -n 's/^status=//p' "$JOB_DIR/profile/state" 2>/dev/null | tail -n1)"
        _pjr="$(sed -n 's/^result=//p' "$JOB_DIR/profile/state" 2>/dev/null | tail -n1)"
        _pjp="$(sed -n 's/^profile=//p' "$JOB_DIR/profile/state" 2>/dev/null | head -n1)"
        _pjsd="$(sed -n 's/^started=//p' "$JOB_DIR/profile/state" 2>/dev/null | head -n1)"
        _pjf="$(sed -n 's/^finished=//p' "$JOB_DIR/profile/state" 2>/dev/null | tail -n1)"
        _pjm="$(tail -n 12 "$JOB_DIR/profile/output" 2>/dev/null | sed '/^[[:space:]]*$/d' | tail -n1 | tr '\r\t' '  ' | cut -c1-360)"
    fi

    printf '{"ok":true'; page_header_json
    if [ -x /usr/bin/dnsproxy ] && command -v dig >/dev/null 2>&1; then printf ',"dnsproxy_available":1'; else printf ',"dnsproxy_available":0'; fi
    if command -v https-dns-proxy >/dev/null 2>&1; then printf ',"engine_installed":1'; else printf ',"engine_installed":0'; fi
    printf ',"doh_total":%s,"doh":' "$_doh_total"; json_quote "$([ "$_doh_running" -gt 0 ] && printf yes || printf no)"
    printf ',"force":'; json_quote "$_force"
    printf ',"force_manager":%s,"force_external":%s,"force_owner":' "$_force_manager" "$_force_external"; json_quote "$_force_owner"
    printf ',"force_status":'; json_quote "$_force_status"; printf ',"force_source":'; json_quote "$_force_source"; printf ',"force_both":%s' "$_force_both"
    printf ',"steer_installed":%s,"steer_running":%s,"steer_dns_active":%s,"steer_dns_source":' "$_steer_installed" "$_steer_running" "$STEER_DNS_ACTIVE"; json_quote "$STEER_DNS_SOURCE"
    printf ',"profile":'; json_quote "$_profile"; printf ',"profile_mode":'; json_quote "$_mode"; printf ',"selection_category":'; json_quote "$_selection_category"
    # Read the dnsmasq section selected by DNS Manager without changing UCI.
    _allservers_state=unknown
    if _dnsmasq_sections="$(uci -q show dhcp 2>/dev/null)"; then
        _dnsmasq_sections="$(printf '%s\n' "$_dnsmasq_sections" | sed -n 's/^dhcp\.\([^.=]*\)=dnsmasq$/\1/p')"
        _dnsmasq_section=''
        for _dnsmasq_candidate in $_dnsmasq_sections; do
            [ "$(uci -q get "dhcp.$_dnsmasq_candidate.interface" 2>/dev/null || true)" = lan ] && { _dnsmasq_section="$_dnsmasq_candidate"; break; }
        done
        [ -n "$_dnsmasq_section" ] || _dnsmasq_section="$(printf '%s\n' $_dnsmasq_sections | head -n1)"
        if [ -n "$_dnsmasq_section" ]; then
            _allservers_value="$(uci -q get "dhcp.$_dnsmasq_section.allservers" 2>/dev/null || true)"
            case "$_allservers_value" in 1) _allservers_state=on;; ''|0) _allservers_state=off;; esac
        fi
    fi
    printf ',"dnsmasq_allservers":'; json_quote "$_allservers_state"
    _query_mode=unknown
    if [ -n "$_dnsmasq_section" ]; then
        _strict_order="$(uci -q get "dhcp.$_dnsmasq_section.strictorder" 2>/dev/null || true)"
        case "$_allservers_state:${_strict_order:-0}" in
            on:0) _query_mode=parallel;;
            off:1) _query_mode=ordered;;
            off:0) _query_mode=adaptive;;
            on:1) _query_mode=conflict;;
        esac
    fi
    printf ',"dnsmasq_query_mode":'; json_quote "$_query_mode"
    printf ',"slot_order":'; json_quote "$(cfg_get DNSMASQ_SLOT_ORDER)"
    printf ',"doh_instances":[%s],"slots":[' "$_doh_instances"
    _slot_general_list="$(cfg_get SLOT_GENERAL_DNS)"
    _first=1
    for _s in 1 2 3 4 5 6 RU; do
        _id="$(cfg_get SLOT_"$_s")"; _port="$(cfg_get PORT_"$_s")"; _domains="$(cfg_get "SLOT_${_s}_DOMAINS")"
        _cat=''; _name=''; _ms=''; _rawst=''; _last_check=''
        if [ -n "$_id" ]; then
            _cat="$(catalog_field "$_id" 2>/dev/null || true)"
            [ -n "$_cat" ] || _cat="$(cfg_get SLOT_"$_s"_CAT)"
            _name="$(catalog_field "$_id" 4 2>/dev/null || true)"
            _r="$(result_for_id "$_id" 2>/dev/null || true)"
            if [ -n "$_r" ]; then
                _ms="$(printf '%s' "$_r" | awk -F'|' 'NF>=5 {print $4;exit}')"
                _rawst="$(printf '%s' "$_r" | awk -F'|' 'NF>=5 {print $5;exit}')"
                _last_check="$(last_check_for_id "$_id")"
            fi
        fi
        [ -n "$_name" ] || _name='Не задан'
        _st=""; case "$_rawst" in OK) _st=OK;; RUNNING) _st=RUNNING;; '') ;; *) _st=FAIL;; esac
        [ "$_first" = 1 ] || printf ','; _first=0
        printf '{"slot":'; json_quote "$_s"; printf ',"id":'; json_quote "$_id"; printf ',"name":'; json_quote "$_name"; printf ',"category":'; json_quote "$_cat"; printf ',"port":'; json_quote "$_port"; printf ',"ping":'; json_quote "$_ms"; printf ',"status":'; json_quote "$_st"; printf ',"last_check":'; json_quote "$_last_check"; printf ',"domains":'; json_quote "$_domains"; case "$_s:$_domains" in RU:*|*:) printf ',"use_general":0';; *) case " $_slot_general_list " in *" $_s "*) printf ',"use_general":1';; *) printf ',"use_general":0';; esac;; esac; printf '}'
    done
    printf '],"system_dns_count":%s' "$_system_dns_total"
    printf ',"profile_job_status":'; json_quote "$_pjs"; printf ',"profile_job_result":'; json_quote "$_pjr"; printf ',"profile_job_profile":'; json_quote "$_pjp"; printf ',"profile_job_started":'; json_quote "$_pjsd"; printf ',"profile_job_finished":'; json_quote "$_pjf"; printf ',"profile_job_message":'; json_quote "$_pjm"
    printf ',"encrypted_dns":%s' "$_encrypted_dns"
    browser_dns_status_json
    printf '}'
}

status_json() {
    _mv="$(manager_version 2>/dev/null || true)"
    # Do not use load_config() defaults here. An untouched OpenWrt router must
    # remain "not selected", not appear as the Manager's default bypass profile.
    _profile_cfg="$(cfg_get DNS_PROFILE)"
    _mode_cfg="$(cfg_get DNS_SELECTION_MODE)"
    _selection_category_cfg="$(cfg_get DNS_SELECTION_CATEGORY)"
    _profile=none
    _mode=none
    _selection_category=none
    _watchdog="$(cfg_get WATCHDOG_ENABLED)"; [ -n "$_watchdog" ] || _watchdog=0
    _watchdog_autoreplace="$(cfg_get WATCHDOG_AUTOREPLACE)"
    case "$_watchdog_autoreplace" in 0|1) ;; *) _watchdog_autoreplace="$_watchdog";; esac
    _watchdog_interval="$(cfg_get WATCHDOG_INTERVAL 2>/dev/null || printf 120)"
    case "$_watchdog_interval" in ''|*[!0-9]*) _watchdog_interval=120;; esac
    _watchdog_backend=cron
    _watchdog_threshold="$(cfg_get WATCHDOG_FAIL_THRESHOLD 2>/dev/null || printf 2)"
    case "$_watchdog_threshold" in ''|*[!0-9]*) _watchdog_threshold=2;; esac
    _watchdog_repair_cooldown="$(manager_const_num WATCHDOG_REPAIR_COOLDOWN 300)"
    _watchdog_max_restarts="$(manager_const_num WATCHDOG_MAX_RESTARTS 2)"
    _watchdog_guard_interval="$(manager_const_num WATCHDOG_GUARD_INTERVAL 3600)"

    # DNS cache tuning changes only dnsmasq cachesize. Do not let the
    # manager config flag or unrelated dnsmasq options distort the state.
    _dnsmasq_cache_cur="$(uci -q get "dhcp.@dnsmasq[0].cachesize" 2>/dev/null || true)"
    _dnsmasq_cache_stock=""
    if [ -r /rom/etc/config/dhcp ]; then
        _dnsmasq_cache_stock="$(uci -q -c /rom/etc/config get "dhcp.@dnsmasq[0].cachesize" 2>/dev/null || true)"
    fi
    [ -n "$_dnsmasq_cache_stock" ] || _dnsmasq_cache_stock=1000
    _dnsmasq_cache_desired=4096
    if [ "$_dnsmasq_cache_cur" = "$_dnsmasq_cache_stock" ]; then
        _dnsmasq_perf_state=0
    elif [ "$_dnsmasq_cache_cur" = "$_dnsmasq_cache_desired" ]; then
        _dnsmasq_perf_state=1
    else
        _dnsmasq_perf_state=2
    fi
    _force="$(cfg_get FORCE_DOH)"; [ -n "$_force" ] || _force=0
    _force_cfg="$(uci -q get https-dns-proxy.config.force_dns 2>/dev/null || true)"
    _force_notrack="$(uci -q get https-dns-proxy.config.notrack_dns 2>/dev/null || true)"
    # Prefer the DNS Manager authoritative check when supported by the installed manager.
    # Older Manager versions remain fully supported by the legacy exact UCI/runtime check below.
    _force_manager=0
    if [ "$_force" = 1 ]; then
        _force_state="$("$MANAGER_PATH" --force-state 2>/dev/null || true)"
        [ "$_force_state" = 1 ] && _force_manager=1
    fi
    [ "$_force_manager" = 1 ] || { [ "$_force" = 1 ] && [ "$_force_cfg" = 1 ] && [ "$_force_notrack" = 1 ] && _force_manager=1; }
    _steer_installed=0
    _steer_running=0
    steer_service_present && _steer_installed=1 || true
    steer_service_running && _steer_running=1 || true
    detect_steer_dns_runtime >/dev/null 2>&1 || true

    # Live nftables rules can exist without a corresponding UCI redirect.
    _runtime_force="$(detect_runtime_force_state; printf '%s|%s' "$FORCE_RUNTIME_EXTERNAL" "$FORCE_RUNTIME_TARGETS")"
    _force_external="${_runtime_force%%|*}"
    _force_targets="${_runtime_force#*|}"

    _zapret_running=0
    ps w 2>/dev/null | grep -Eq '[z]ms([[:space:]]|/)|[z]apret([[:space:]]|/)|[z]apret2([[:space:]]|/)|[z]aproxy2([[:space:]]|/)' && _zapret_running=1

    _force_owner=none
    _force_status=off
    _force_source=none
    if [ "$_force_external" = 1 ]; then
        _force_external=1
        _force_owner=external
        _force_status=external
        [ "$_zapret_running" = 1 ] && _force_source='Zapret / внешний' || _force_source='внешний сервис'
    elif [ "${STEER_DNS_ACTIVE:-0}" = 1 ]; then
        _force_owner=steer
        _force_source='Steer'
        if [ "$_force" = 1 ]; then
            _force_status=steer
        else
            _force_status=other
        fi
    elif [ "$_force_manager" = 1 ]; then
        _force_owner=manager
        _force_status=manager
        _force_source='DNS Manager'
    fi
    _force_targets="$(printf '%s\n' "$_force_targets" | tr ' ' '\n' | sed '/^$/d' | sort -n -u | tr '\n' ' ' | sed 's/[[:space:]]*$//')"
    _force_both=0
    [ "$_force_manager" = 1 ] && [ "$_force_external" = 1 ] && _force_both=1

    _doh_total=0
    _doh_running=0
    _listen="$(ss -lnt 2>/dev/null || netstat -lnt 2>/dev/null || true)"
    _i=0
    while uci -q get "https-dns-proxy.@https-dns-proxy[$_i]" >/dev/null 2>&1; do
        _doh_total=$((_doh_total + 1))
        _p="$(uci -q get "https-dns-proxy.@https-dns-proxy[$_i].listen_port" 2>/dev/null || true)"
        if [ -n "$_p" ] && printf '%s\n' "$_listen" | grep -qE "(^|[[:space:]])[^[:space:]]*:${_p}([[:space:]]|$)"; then _doh_running=$((_doh_running + 1)); fi
        _i=$((_i + 1))
    done
    _doh=no; [ "$_doh_running" -gt 0 ] && _doh=yes

    _expected=0
    for _s in 1 2 3 4 5 6 RU; do [ -n "$(cfg_get "SLOT_${_s}")" ] && _expected=$((_expected + 1)); done
    _match=0
    for _s in 1 2 3 4 5 6 RU; do
        _id="$(cfg_get "SLOT_${_s}")"; _port="$(cfg_get "PORT_${_s}")"
        [ -n "$_id" ] && [ -n "$_port" ] || continue
        _url="$(catalog_field "$_id" 5 2>/dev/null || true)"
        [ -n "$_url" ] || continue
        _url_cmp="$(catalog_url_normalize "$_url")"
        _j=0
        while uci -q get "https-dns-proxy.@https-dns-proxy[$_j]" >/dev/null 2>&1; do
            _up="$(uci -q get "https-dns-proxy.@https-dns-proxy[$_j].listen_port" 2>/dev/null || true)"
            _uu="$(catalog_url_normalize "$(uci -q get "https-dns-proxy.@https-dns-proxy[$_j].resolver_url" 2>/dev/null || true)")"
            if [ "$_up" = "$_port" ] && [ "$_uu" = "$_url_cmp" ]; then _match=$((_match + 1)); break; fi
            _j=$((_j + 1))
        done
    done

    # A profile is active only when the real DoH scheme matches completely.
    if [ "$_doh_total" -gt 0 ] 2>/dev/null && [ "$_doh_total" -eq "$_expected" ] 2>/dev/null && [ "$_match" -eq "$_expected" ] 2>/dev/null; then
        # The saved profile category is the intended category. A runtime clean
        # fallback does not turn a profile into a custom selection.
        case "${_mode_cfg}:${_selection_category_cfg}" in
            quick:bypass|profile:bypass|profile:clean|profile:security|profile:privacy|profile:adblock|profile:family|profile:dnssec)
                _profile=hybrid
                _mode="${_mode_cfg}"
                _selection_category="${_selection_category_cfg}"
                ;;
            *)
                _profile=custom
                _mode=manual
                _selection_category=none
                ;;
        esac
    fi

    _ipv4=no; ip -4 route show default 2>/dev/null | grep -q . && _ipv4=yes
    _ipv6=no; ip -6 route show default 2>/dev/null | grep -q . && _ipv6=yes
    _dnsmasq=no; pgrep -x dnsmasq >/dev/null 2>&1 && _dnsmasq=yes
    _fw=unknown; command -v fw4 >/dev/null 2>&1 && _fw=fw4; command -v fw3 >/dev/null 2>&1 && [ "$_fw" = unknown ] && _fw=fw3
    _lan="$(uci -q get network.lan.ipaddr 2>/dev/null | cut -d/ -f1 | head -n1)"; [ -n "$_lan" ] || _lan=—
    _model="$(device_model)"
    _arch="$(sed -n "s/^DISTRIB_ARCH='\([^']*\)'.*/\1/p" /etc/openwrt_release 2>/dev/null | head -n1)"
    _target="$(sed -n "s/^DISTRIB_TARGET='\([^']*\)'.*/\1/p" /etc/openwrt_release 2>/dev/null | head -n1)"
    _host="$(uci -q get system.@system[0].hostname 2>/dev/null || cat /proc/sys/kernel/hostname 2>/dev/null || true)"
    _uptime="$(awk '{printf "%s",int($1)}' /proc/uptime 2>/dev/null || true)"
    _load="$(awk '{printf "%s",$1}' /proc/loadavg 2>/dev/null || true)"
    _mem_t="$(awk '/MemTotal:/ {print $2;exit}' /proc/meminfo 2>/dev/null || true)"; [ -n "$_mem_t" ] || _mem_t=0
    _mem_a="$(awk '/MemAvailable:/ {print $2;exit}' /proc/meminfo 2>/dev/null || true)"; [ -n "$_mem_a" ] || _mem_a=0
    _cpu_count="$(awk '/^processor[[:space:]]*:/ {n++} END {print n+0}' /proc/cpuinfo 2>/dev/null)"; case "$_cpu_count" in ''|*[!0-9]*|0) _cpu_count=1;; esac

    _last=""; _test_scope="all"; _meta="$STATE_DIR/dns-test-results.meta"; [ -r "$_meta" ] || _meta="$PERSIST_STATE_DIR/dns-test-results.meta"; _last="$(sed -n 's/^timestamp=//p' "$_meta" 2>/dev/null | head -n1)"; _test_scope="$(sed -n 's/^test_scope=//p' "$_meta" 2>/dev/null | head -n1)"; [ -n "$_test_scope" ] || _test_scope=all
    _watchdog_check_file="$STATE_DIR/dns-watchdog-check-results.conf"
    _watchdog_cron_last_run="$(jsonfilter -i /var/run/dns-manager-watchdog.json -e '@.last_check' 2>/dev/null || true)"
    case "$_watchdog_cron_last_run" in ''|*[!0-9]*) _watchdog_cron_last_run=0;; esac
    _watchdog_last_check="$(sed -n 's/^timestamp=//p' "$_watchdog_check_file" 2>/dev/null | head -n1)"
    _watchdog_last_checked="$(sed -n 's/^checked=//p' "$_watchdog_check_file" 2>/dev/null | head -n1)"
    _watchdog_last_failed="$(sed -n 's/^failed=//p' "$_watchdog_check_file" 2>/dev/null | head -n1)"
    _watchdog_last_category="$(sed -n 's/^category=//p' "$_watchdog_check_file" 2>/dev/null | head -n1)"
    case "$_watchdog_last_check" in ''|*[!0-9]*) _watchdog_last_check=0;; esac
    case "$_watchdog_last_checked" in ''|*[!0-9]*) _watchdog_last_checked=0;; esac
    case "$_watchdog_last_failed" in ''|*[!0-9]*) _watchdog_last_failed=0;; esac
    [ -n "$_watchdog_last_category" ] || _watchdog_last_category=unknown
    _cat_total="$(grep -v '^#' "$CATALOG_FILE" 2>/dev/null | grep -c '^[^|][^|]*|' 2>/dev/null || printf 0)"

    _luciv="$(read_installed_luci_version)"
    _luci_latest="$(sed -n 's/^latest=//p' "$UPDATE_STATE" 2>/dev/null | head -n1)"
    _luci_avail="$(sed -n 's/^available=//p' "$UPDATE_STATE" 2>/dev/null | head -n1)"; [ -n "$_luci_avail" ] || _luci_avail=0
    _luci_checked_at="$(sed -n 's/^checked_at=//p' "$UPDATE_STATE" 2>/dev/null | head -n1)"; [ -n "$_luci_checked_at" ] || _luci_checked_at=0
    _luci_error="$(sed -n 's/^error=//p' "$UPDATE_STATE" 2>/dev/null | head -n1)"
    if [ "$_luci_avail" = 1 ] && [ -n "$_luci_latest" ] && [ -n "$_luciv" ] && [ "$(version_gt "$_luci_latest" "$_luciv")" != 1 ]; then _luci_avail=0; fi
    _luci_checked=0; [ "$_luci_checked_at" -gt 0 ] 2>/dev/null && _luci_checked=1 || true
    _manager_latest="$(sed -n 's/^manager_latest=//p' "$UPDATE_STATE" 2>/dev/null | head -n1)"
    _manager_avail="$(sed -n 's/^manager_available=//p' "$UPDATE_STATE" 2>/dev/null | head -n1)"; [ -n "$_manager_avail" ] || _manager_avail=0
    _manager_checked="$(sed -n 's/^manager_checked=//p' "$UPDATE_STATE" 2>/dev/null | head -n1)"; [ -n "$_manager_checked" ] || _manager_checked=0
    _manager_error="$(sed -n 's/^manager_error=//p' "$UPDATE_STATE" 2>/dev/null | head -n1)"
    [ -n "$_manager_latest" ] && [ "$_manager_latest" = "$_mv" ] && _manager_avail=0
    _catalog_latest="$(sed -n 's/^catalog_latest=//p' "$UPDATE_STATE" 2>/dev/null | head -n1)"
    _catalog_latest_rev="$(sed -n 's/^catalog_latest_rev=//p' "$UPDATE_STATE" 2>/dev/null | head -n1)"
    _catalog_latest_total="$(sed -n 's/^catalog_latest_total=//p' "$UPDATE_STATE" 2>/dev/null | head -n1)"; [ -n "$_catalog_latest_total" ] || _catalog_latest_total=0
    _catalog_avail="$(sed -n 's/^catalog_available=//p' "$UPDATE_STATE" 2>/dev/null | head -n1)"; [ -n "$_catalog_avail" ] || _catalog_avail=0
    _catalog_checked="$(sed -n 's/^catalog_checked=//p' "$UPDATE_STATE" 2>/dev/null | head -n1)"; [ -n "$_catalog_checked" ] || _catalog_checked=0
    _catalog_error="$(sed -n 's/^catalog_error=//p' "$UPDATE_STATE" 2>/dev/null | head -n1)"
    if [ "$_catalog_avail" = 1 ]; then
        _catalog_avail="$(catalog_cached_update_available "$_catalog_avail" "$_catalog_checked" "$_catalog_latest" "$_catalog_latest_rev" "$_catalog_latest_total" "$(catalog_version)" "$(catalog_revision)" "$_cat_total")"
    fi
    _engine_package=https-dns-proxy
    [ "$(uci -q get dns-manager.global.active_engine 2>/dev/null)" = dnsproxy ] && _engine_package=dnsproxy
    [ "$(uci -q get dns-manager.global.active_engine 2>/dev/null)" = dnscrypt-proxy2 ] && _engine_package=dnscrypt-proxy2
    _hdp_installed="$(package_version "$_engine_package" 2>/dev/null || true)"
    _hdp_latest="$(sed -n 's/^hdp_latest=//p' "$UPDATE_STATE" 2>/dev/null | head -n1)"
    _hdp_avail="$(sed -n 's/^hdp_available=//p' "$UPDATE_STATE" 2>/dev/null | head -n1)"; [ -n "$_hdp_avail" ] || _hdp_avail=0
    _hdp_checked="$(sed -n 's/^hdp_checked=//p' "$UPDATE_STATE" 2>/dev/null | head -n1)"; [ -n "$_hdp_checked" ] || _hdp_checked=0
    _hdp_package="$(sed -n 's/^hdp_package=//p' "$UPDATE_STATE" 2>/dev/null | head -n1)"
    _hdp_error="$(sed -n 's/^hdp_error=//p' "$UPDATE_STATE" 2>/dev/null | head -n1)"
    [ "$_hdp_package" = "$_engine_package" ] || { _hdp_checked=0; _hdp_avail=0; _hdp_error=""; }
    [ -n "$_hdp_latest" ] && [ "$_hdp_latest" = "$_hdp_installed" ] && _hdp_avail=0
    _components_checked_at="$(sed -n 's/^components_checked_at=//p' "$UPDATE_STATE" 2>/dev/null | head -n1)"
    _ntp_enabled="$(uci -q get system.ntp.enabled 2>/dev/null || true)"; [ -n "$_ntp_enabled" ] || _ntp_enabled=0
    _ntp_use_dhcp="$(uci -q get system.ntp.use_dhcp 2>/dev/null || true)"; [ -n "$_ntp_use_dhcp" ] || _ntp_use_dhcp=0
    _ntp_preset="$(cfg_get NTP_PRESET)"
    _ntp_servers="$(uci -q get system.ntp.server 2>/dev/null || true)"
    _test_age_v="$(cfg_get TEST_RESULTS_MAX_AGE)"
    case "$_test_age_v" in ''|*[!0-9]*) _test_age_h=6;; *) _test_age_h=$((_test_age_v/3600)); [ "$_test_age_h" -ge 1 ] || _test_age_h=1;; esac

    # Keep the most recent background DNS operation visible after LuCI is closed and reopened.
    _last_job_id=""; _last_job_status=""; _last_job_result=""; _last_job_mode=""; _last_job_profile=""; _last_job_dns_id=""; _last_job_started=""; _last_job_finished=""; _last_job_message=""
    for _last_kind in profile test_all test_current test_one; do
        _last_state="$JOB_DIR/$_last_kind/state"
        [ -r "$_last_state" ] || continue
        _ls="$(sed -n 's/^status=//p' "$_last_state" 2>/dev/null | tail -n1)"
        _lr="$(sed -n 's/^result=//p' "$_last_state" 2>/dev/null | tail -n1)"
        _lm="$(sed -n 's/^mode=//p' "$_last_state" 2>/dev/null | head -n1)"
        _lp="$(sed -n 's/^profile=//p' "$_last_state" 2>/dev/null | head -n1)"
        _ld="$(sed -n 's/^dns_id=//p' "$_last_state" 2>/dev/null | head -n1)"
        _lst="$(sed -n 's/^started=//p' "$_last_state" 2>/dev/null | head -n1)"
        _lfi="$(sed -n 's/^finished=//p' "$_last_state" 2>/dev/null | tail -n1)"
        case "$_lst" in ''|*[!0-9]*) continue;; esac
        case "$_last_job_started" in
            ''|*[!0-9]*) _take=1;;
            *) [ "$_lst" -ge "$_last_job_started" ] 2>/dev/null && _take=1 || _take=0;;
        esac
        [ "$_take" = 1 ] || continue
        _last_job_id="$_last_kind"
        _last_job_status="$_ls"; _last_job_result="$_lr"; _last_job_mode="$_lm"
        _last_job_profile="$_lp"; _last_job_dns_id="$_ld"
        _last_job_started="$_lst"; _last_job_finished="$_lfi"
        _last_job_message="$(tail -n 12 "$JOB_DIR/$_last_kind/output" 2>/dev/null | sed '/^[[:space:]]*$/d' | tail -n1 | tr '\r\t' '  ' | cut -c1-360)"
    done

    # Keep dedicated profile fields for the profile page; the generic fields above
    # additionally cover long-running DNS checks and single resolver tests.
    _profile_job_status=""; _profile_job_result=""; _profile_job_profile=""; _profile_job_started=""; _profile_job_finished=""; _profile_job_message=""
    if [ -r "$JOB_DIR/profile/state" ]; then
        _profile_job_status="$(sed -n 's/^status=//p' "$JOB_DIR/profile/state" 2>/dev/null | tail -n1)"
        _profile_job_result="$(sed -n 's/^result=//p' "$JOB_DIR/profile/state" 2>/dev/null | tail -n1)"
        _profile_job_profile="$(sed -n 's/^profile=//p' "$JOB_DIR/profile/state" 2>/dev/null | head -n1)"
        _profile_job_started="$(sed -n 's/^started=//p' "$JOB_DIR/profile/state" 2>/dev/null | head -n1)"
        _profile_job_finished="$(sed -n 's/^finished=//p' "$JOB_DIR/profile/state" 2>/dev/null | tail -n1)"
        _profile_job_message="$(tail -n 12 "$JOB_DIR/profile/output" 2>/dev/null | sed '/^[[:space:]]*$/d' | tail -n1 | tr '\r\t' '  ' | cut -c1-360)"
    fi

    printf '{"ok":true,"manager_version":'; json_quote "$_mv"
    _engine_running=0
    /etc/init.d/https-dns-proxy running >/dev/null 2>&1 && _engine_running=1 || true
    printf ',"engine_running":%s,"watchdog_cron_last_run":%s' "$_engine_running" "$_watchdog_cron_last_run"
    if [ -x /usr/bin/dnsproxy ] && command -v dig >/dev/null 2>&1; then printf ',"dnsproxy_available":1'; else printf ',"dnsproxy_available":0'; fi
    if command -v https-dns-proxy >/dev/null 2>&1; then printf ',"engine_installed":1'; else printf ',"engine_installed":0'; fi
    printf ',"luci_version":'; json_quote "$_luciv"; printf ',"luci_latest_version":'; json_quote "$_luci_latest"
    printf ',"luci_update_available":%s,"luci_update_checked":%s,"luci_update_checked_at":%s' "$_luci_avail" "$_luci_checked" "$_luci_checked_at"
    printf ',"luci_update_error":'; json_quote "$_luci_error"
    printf ',"manager_latest_version":'; json_quote "$_manager_latest"; printf ',"manager_update_available":%s,"manager_check_ok":%s' "$_manager_avail" "$_manager_checked"; printf ',"manager_update_error":'; json_quote "$_manager_error"
    printf ',"catalog_latest_version":'; json_quote "$_catalog_latest"; printf ',"catalog_latest_rev":'; json_quote "$_catalog_latest_rev"; printf ',"catalog_latest_total":%s,"catalog_update_available":%s,"catalog_check_ok":%s' "$_catalog_latest_total" "$_catalog_avail" "$_catalog_checked"; printf ',"catalog_update_error":'; json_quote "$_catalog_error"
    printf ',"model":'; json_quote "$_model"; printf ',"arch":'; json_quote "$_arch"; printf ',"target":'; json_quote "$_target"; printf ',"ipv4":'; json_quote "$_ipv4"; printf ',"ipv6":'; json_quote "$_ipv6"; printf ',"dnsmasq":'; json_quote "$_dnsmasq"; printf ',"doh":'; json_quote "$_doh"; printf ',"firewall":'; json_quote "$_fw"; printf ',"openwrt":'; json_quote "$(openwrt_release)"; printf ',"lan":'; json_quote "$_lan"
    printf ',"profile":'; json_quote "$_profile"; printf ',"profile_mode":'; json_quote "$_mode"; printf ',"selection_category":'; json_quote "$_selection_category"
    printf ',"last_job_id":'; json_quote "$_last_job_id"; printf ',"last_job_status":'; json_quote "$_last_job_status"; printf ',"last_job_result":'; json_quote "$_last_job_result"; printf ',"last_job_mode":'; json_quote "$_last_job_mode"
    printf ',"last_job_profile":'; json_quote "$_last_job_profile"; printf ',"last_job_dns_id":'; json_quote "$_last_job_dns_id"; printf ',"last_job_started":'; json_quote "$_last_job_started"; printf ',"last_job_finished":'; json_quote "$_last_job_finished"; printf ',"last_job_message":'; json_quote "$_last_job_message"
    printf ',"profile_job_status":'; json_quote "$_profile_job_status"; printf ',"profile_job_result":'; json_quote "$_profile_job_result"
    printf ',"profile_job_profile":'; json_quote "$_profile_job_profile"; printf ',"profile_job_started":'; json_quote "$_profile_job_started"; printf ',"profile_job_finished":'; json_quote "$_profile_job_finished"; printf ',"profile_job_message":'; json_quote "$_profile_job_message"
    printf ',"watchdog":'; json_quote "$_watchdog"; printf ',"watchdog_backend":'; json_quote "$_watchdog_backend"
    _watchdog_service_enabled=0; watchdog_service_enabled && _watchdog_service_enabled=1 || true
    _watchdog_service_running=0; watchdog_service_running && _watchdog_service_running=1 || true
    _watchdog_loop_running=0; watchdog_loop_running && _watchdog_loop_running=1 || true
    printf ',"watchdog_interval":%s,"watchdog_service":%s,"watchdog_service_enabled":%s,"watchdog_loop":%s,"watchdog_fail_threshold":%s,"watchdog_repair_cooldown":%s,"watchdog_max_restarts":%s,"watchdog_guard_interval":%s,"watchdog_autoreplace":%s' "$_watchdog_interval" "$_watchdog_service_running" "$_watchdog_service_enabled" "$_watchdog_loop_running" "$_watchdog_threshold" "$_watchdog_repair_cooldown" "$_watchdog_max_restarts" "$_watchdog_guard_interval" "$_watchdog_autoreplace"
     printf ',"watchdog_last_check":%s,"watchdog_last_checked":%s,"watchdog_last_failed":%s,"watchdog_last_category":' "$_watchdog_last_check" "$_watchdog_last_checked" "$_watchdog_last_failed"
     json_quote "$_watchdog_last_category"
     _watchdog_dnscrypt_status="$(awk -F'|' '$1=="record" && $3=="dnscrypt_pool" {print $6; exit}' "$_watchdog_check_file" 2>/dev/null)"
     case "$_watchdog_dnscrypt_status" in OK|FAIL) ;; *) _watchdog_dnscrypt_status=unknown;; esac
     printf ',"watchdog_dnscrypt_status":'; json_quote "$_watchdog_dnscrypt_status"
     printf ',"watchdog_last_records":['
     _wd_rec_sep=""
     if [ -r "$_watchdog_check_file" ]; then
         while IFS='|' read -r _wr_tag _wr_slot _wr_id _wr_cat _wr_name _wr_status; do
             [ "$_wr_tag" = record ] || continue
             case "$_wr_status" in OK|FAIL|NO_LISTENER|SKIPPED) ;; *) _wr_status=SKIPPED;; esac
             [ -n "$_wr_name" ] || _wr_name="DNS $_wr_slot"
             printf '%s{"slot":' "$_wd_rec_sep"; json_quote "$_wr_slot"
             printf ',"id":'; json_quote "$_wr_id"
             printf ',"name":'; json_quote "$_wr_name"
             printf ',"category":'; json_quote "$_wr_cat"
             printf ',"status":'; json_quote "$_wr_status"
             printf '}'
             _wd_rec_sep=","
         done < "$_watchdog_check_file"
     fi
     printf ']'
     printf ',"dnsmasq_perf_state":%s' "$_dnsmasq_perf_state"
     printf ',"dnsmasq_cache_size":'; json_quote "$_dnsmasq_cache_cur"
    dnsmasq_cache_evictions_json "$_dnsmasq_cache_cur"
    printf ',"ntp_enabled":%s,"ntp_use_dhcp":%s' "$_ntp_enabled" "$_ntp_use_dhcp"
    printf ',"ntp_preset":'; json_quote "$_ntp_preset"
    printf ',"ntp_servers":'; json_quote "$_ntp_servers"
    printf ',"test_age_common":%s' "$_test_age_h"
    printf ',"force":'; json_quote "$_force"; printf ',"force_external":'; json_quote "$_force_external"; printf ',"force_owner":'; json_quote "$_force_owner"; printf ',"force_manager":%s,"force_both":%s' "$_force_manager" "$_force_both"
    printf ',"force_source":'; json_quote "$_force_source"; printf ',"force_targets":'; json_quote "$_force_targets"
    printf ',"force_notrack":'; json_quote "$_force_notrack"; printf ',"force_update":'; json_quote "$(uci -q get https-dns-proxy.config.dnsmasq_config_update 2>/dev/null || true)"
    printf ',"force_family":'; json_quote "$(uci -q get https-dns-proxy.config.force_ip_family 2>/dev/null || true)"; printf ',"force_ports":'; json_quote "$(uci -q get https-dns-proxy.config.force_dns_port 2>/dev/null || true)"
    printf ',"force_src":'; json_quote "$(uci -q get https-dns-proxy.config.force_dns_src_interface 2>/dev/null || true)"; printf ',"force_canary_icloud":'; json_quote "$(uci -q get https-dns-proxy.config.canary_domains_icloud 2>/dev/null || true)"
    printf ',"force_canary_mozilla":'; json_quote "$(uci -q get https-dns-proxy.config.canary_domains_mozilla 2>/dev/null || true)"; printf ',"force_procd_trigger_wan6":'; json_quote "$(uci -q get https-dns-proxy.config.procd_trigger_wan6 2>/dev/null || true)"
    printf ',"force_heartbeat_domain":'; json_quote "$(uci -q get https-dns-proxy.config.heartbeat_domain 2>/dev/null || true)"; printf ',"force_heartbeat_sleep":'; json_quote "$(uci -q get https-dns-proxy.config.heartbeat_sleep_timeout 2>/dev/null || true)"
    printf ',"force_heartbeat_wait":'; json_quote "$(uci -q get https-dns-proxy.config.heartbeat_wait_timeout 2>/dev/null || true)"; printf ',"force_user":'; json_quote "$(uci -q get https-dns-proxy.config.user 2>/dev/null || true)"
    printf ',"force_group":'; json_quote "$(uci -q get https-dns-proxy.config.group 2>/dev/null || true)"; printf ',"force_listen":'; json_quote "$(uci -q get https-dns-proxy.config.listen_addr 2>/dev/null || true)"
    printf ',"steer_installed":%s,"steer_running":%s,"steer_dns_active":%s,"steer_dns_source":' "$_steer_installed" "$_steer_running" "${STEER_DNS_ACTIVE:-0}"; json_quote "${STEER_DNS_SOURCE:-none}"
    printf ',"force_consistent":%s' "$(if [ "$_force_manager" = 1 ] || { [ "$_force_owner" = steer ] && [ "$_force" = 1 ]; }; then printf 1; else printf 0; fi)"
    printf ',"force_state":%s' "$(if [ "$_force_manager" = 1 ] || { [ "$_force_owner" = steer ] && [ "$_force" = 1 ]; }; then printf 1; elif [ "$_force_owner" = steer ] || [ "$_force_external" = 1 ]; then printf 2; else printf 0; fi)"
    printf ',"force_status":'; json_quote "$_force_status"
    _owner_label=нет; [ "$_force_owner" = manager ] && _owner_label='DNS Manager'; [ "$_force_owner" = steer ] && _owner_label='Steer'; [ "$_force_owner" = external ] && _owner_label=внешний
    printf ',"force_owner_label":'; json_quote "$_owner_label"; printf ',"zapret_running":%s' "$_zapret_running"
    _system_dns_total=0
    _test_lock=0
    if [ -r "$STATE_DIR/dns-test.lock/pid" ]; then _test_pid="$(cat "$STATE_DIR/dns-test.lock/pid" 2>/dev/null || true)"; case "$_test_pid" in ''|*[!0-9]*) ;; *) kill -0 "$_test_pid" 2>/dev/null && _test_lock=1;; esac; fi
    printf ',"doh_total":%s,"doh_match":%s,"configured_dns":%s' "$_doh_total" "$_match" "$_expected"
    printf ",\"test_lock\":%s" "$_test_lock"
    printf ',"last_full_test":'; json_quote "$_last"; printf ',"last_full_test_scope":'; json_quote "$_test_scope"; printf ',"components_checked_at":'; json_quote "$_components_checked_at"
    printf ',"hostname":'; json_quote "$_host"; printf ',"uptime":'; json_quote "$_uptime"; printf ',"load1":'; json_quote "$_load"
    printf ',"cpu_count":%s,"memory_total_kb":%s,"memory_available_kb":%s' "$_cpu_count" "$_mem_t" "$_mem_a"
    printf ',"catalog_total":%s,"catalog_version":' "$_cat_total"; json_quote "$(catalog_version)"; printf ',"catalog_revision":'; json_quote "$(catalog_revision)"
    _native_catalog_updater=0; command -v dnscrypt-proxy >/dev/null 2>&1 && [ -r /usr/lib/dns-manager-luci/dnscrypt/dns-manager-dnscrypt-catalog-update.sh ] && _native_catalog_updater=1
    _flow_logging=0
    [ "$(uci -q get dns-manager.global.hdp_query_log 2>/dev/null || :)" = 1 ] &&
        [ "$(uci -q get 'dhcp.@dnsmasq[0].logqueries' 2>/dev/null || :)" = 1 ] && _flow_logging=1
    printf ',"hdp_query_log":%s' "$_flow_logging"
    printf ',"native_catalog_updater":%s' "$_native_catalog_updater"
    _native_catalog="${CATALOG_FILE%/*}/dnscrypt-native-catalog.conf"
    _native_catalog_source=downloaded
    if [ ! -r "$_native_catalog" ]; then
        _native_catalog=/usr/lib/dns-manager-luci/dnscrypt/dns-manager-dnscrypt-catalog.conf
        _native_catalog_source=builtin
    fi
    _native_count=''; _native_updated=''
    if [ -r "$_native_catalog" ]; then
        _native_count="$(awk -F'|' '$1 !~ /^#/ && $5 ~ /^sdns:\/\// {n++} END {print n+0}' "$_native_catalog")"
        _native_updated="$(stat -c %Y "$_native_catalog" 2>/dev/null || true)"
    else
        _native_catalog_source=none
    fi
    printf ',"native_catalog_count":'; json_quote "$_native_count"
    printf ',"native_catalog_updated":'; json_quote "$_native_updated"
    printf ',"native_catalog_source":'; json_quote "$_native_catalog_source"
    printf ',"native_catalog_check":'; json_quote "$(cat "$RUNTIME_DIR/native-catalog-update.status" 2>/dev/null || true)"
    printf ',"version_engine":'; json_quote "$_engine_package"
    printf ',"hdp_version":'; json_quote "$_hdp_installed"; printf ',"hdp_latest_version":'; json_quote "$_hdp_latest"; printf ',"hdp_update_available":%s,"hdp_check_ok":%s,"hdp_update_error":' "$_hdp_avail" "$_hdp_checked"; json_quote "$_hdp_error"
    printf ',"doh_instances":['
    _doh_first=1
    _i=0
    while uci -q get "https-dns-proxy.@https-dns-proxy[$_i]" >/dev/null 2>&1; do
        _p="$(uci -q get "https-dns-proxy.@https-dns-proxy[$_i].listen_port" 2>/dev/null || true)"
        _a="$(uci -q get "https-dns-proxy.@https-dns-proxy[$_i].listen_addr" 2>/dev/null || true)"
        _u="$(catalog_url_normalize "$(uci -q get "https-dns-proxy.@https-dns-proxy[$_i].resolver_url" 2>/dev/null || true)")"
        _n="$(uci -q get "https-dns-proxy.@https-dns-proxy[$_i].name" 2>/dev/null || true)"
        if [ -z "$_n" ] && [ -n "$_u" ]; then
            _lookup_id="$(catalog_id_for_url "$_u" 2>/dev/null || true)"
            [ -n "$_lookup_id" ] && _n="$(catalog_field "$_lookup_id" 4 2>/dev/null || true)"
        fi
        case "$_u" in
            https://cloudflare-dns.com/dns-query) [ -n "$_n" ] && [ "$_n" = "Cloudflare" ] && _n="Cloudflare (Стандарт)" ;;
            https://dns.google/dns-query) [ -n "$_n" ] && [ "$_n" = "Google Public DNS" ] && _n="Google" ;;
        esac
        [ -n "$_n" ] || _n="Пользовательский DNS"
        _run=0
        [ -n "$_p" ] && printf '%s\n' "$_listen" | grep -qE "(^|[[:space:]])[^[:space:]]*:$_p([[:space:]]|$)" && _run=1
        _slot=""
        _instance_id="$(catalog_id_for_url "$_u" 2>/dev/null || true)"
        for _s in 1 2 3 4 5 6 RU; do
            _sid="$(cfg_get "SLOT_$_s")"; _sport="$(cfg_get "PORT_$_s")"
            [ -n "$_sid" ] || continue
            if [ -n "$_instance_id" ] && [ "$_sid" = "$_instance_id" ]; then
                _slot="$_s"
                break
            fi
            if [ -n "$_sport" ] && [ "$_sport" = "$_p" ]; then
                _slot="$_s"
                break
            fi
        done
        _r=""
        _ms=""
        _rawst=""
        _system_ts=""
        _result_id="$_instance_id"
        if [ -z "$_slot" ] && [ -n "$_u" ] && [ -n "$_p" ]; then
            _system_dns_total=$((_system_dns_total + 1))
            _result_id="$(system_result_id "$_u" "$_p" "$_i")"
        fi
        [ -n "$_result_id" ] && _r="$(result_for_id "$_result_id" 2>/dev/null || true)"
        if [ -n "$_r" ]; then
            _ms="$(printf '%s' "$_r" | awk -F'|' 'NF>=5 {print $4;exit}')"
            _rawst="$(printf '%s' "$_r" | awk -F'|' 'NF>=5 {print $5;exit}')"
        fi
        case "$_rawst" in
            OK) _result_status=OK ;;
            '')
                _result_status=""
                ;;
            *)
                _result_status=FAIL
                ;;
        esac
        [ "$_doh_first" = 1 ] || printf ','
        _doh_first=0
        printf '{"index":%s,"id":' "$((_i + 1))"; json_quote "$_instance_id"
        printf ',"name":'; json_quote "$_n"
        printf ',"port":'; json_quote "$_p"
        printf ',"listen_addr":'; json_quote "$_a"
        printf ',"url":'; json_quote "$_u"
        printf ',"running":%s,"slot":' "$_run"; json_quote "$_slot"
        printf ',"ping":'; json_quote "$_ms"
        printf ',"status":'; json_quote "$_result_status"
        if [ -z "$_system_ts" ] && [ -n "$_result_id" ]; then _system_ts="$(last_check_for_id "$_result_id")"; fi
        printf ',"last_check":'; json_quote "$_system_ts"; printf '}'
        _i=$((_i + 1))
    done
    printf ']'
    printf ",\"system_dns_count\":%s" "$_system_dns_total"
    printf ',"slot_order":'; json_quote "$(cfg_get DNSMASQ_SLOT_ORDER)"
    printf ',"slots":['
    _slot_general_list="$(cfg_get SLOT_GENERAL_DNS)"
    _first=1
    for _s in 1 2 3 4 5 6 RU; do
        _id="$(cfg_get "SLOT_${_s}")"; _cat="$(catalog_field "$_id" 2>/dev/null || true)"; _port="$(cfg_get "PORT_${_s}")"; _domains="$(cfg_get "SLOT_${_s}_DOMAINS")"
        [ -n "$_cat" ] || [ -z "$_id" ] || _cat="$(cfg_get "SLOT_${_s}_CAT")"
        _name="$(catalog_field "$_id" 4 2>/dev/null || true)"; [ -n "$_name" ] || _name='Не задан'
        _r="$(result_for_id "$_id" 2>/dev/null || true)"
        _ms="$(printf '%s' "$_r" | awk -F'|' 'NF>=5 {print $4;exit}')"; _rawst="$(printf '%s' "$_r" | awk -F'|' 'NF>=5 {print $5;exit}')"
        _st=""; case "$_rawst" in OK) _st=OK;; RUNNING) _st=RUNNING;; '') ;; *) _st=FAIL;; esac
        [ "$_first" = 1 ] || printf ','; _first=0
        printf '{"slot":'; json_quote "$_s"; printf ',"id":'; json_quote "$_id"; printf ',"name":'; json_quote "$_name"; printf ',"category":'; json_quote "$_cat"; printf ',"port":'; json_quote "$_port"; printf ',"ping":'; json_quote "$_ms"; printf ',"status":'; json_quote "$_st"; printf ',"last_check":'; json_quote "$(last_check_for_id "$_id")"; printf ',"domains":'; json_quote "$_domains"; case "$_s:$_domains" in RU:*|*:) printf ',"use_general":0';; *) case " $_slot_general_list " in *" $_s "*) printf ',"use_general":1';; *) printf ',"use_general":0';; esac;; esac; printf '}'
    done
    printf ']}'
}
# ---------- Heavy/authoritative path below ----------
INPUT=""
load_manager() {
    [ -x "$MANAGER" ] || return 1
    _src="$TMP_ROOT/manager-functions.$$"
    sed '/^case "${1:-}" in$/,$d' "$MANAGER" > "$_src" 2>/dev/null || { rm -f "$_src"; return 1; }
    . "$_src" || { rm -f "$_src"; return 1; }
    rm -f "$_src"
    preflight_readonly >/dev/null 2>&1 || return 1
    init_dirs >/dev/null 2>&1 || return 1
    load_config >/dev/null 2>&1 || return 1
    restore_persistent_test_results >/dev/null 2>&1 || true
    refresh_runtime_capabilities >/dev/null 2>&1 || true
    return 0
}
system_instance_slot() {
    _url="$(catalog_url_normalize "$(normalize_url "$1" 2>/dev/null || true)")"; _port="$2"
    _catalog_id="$(catalog_id_for_url "$_url" 2>/dev/null || true)"
    for _s in 1 2 3 4 5 6 RU; do
        _sid="$(cfg_get "SLOT_$_s")"; _sport="$(cfg_get "PORT_$_s")"
        [ -n "$_sid" ] && [ -n "$_catalog_id" ] && [ "$_sid" = "$_catalog_id" ] && return 0
        [ -n "$_sport" ] && [ -n "$_port" ] && [ "$_sport" = "$_port" ] && return 0
    done
    return 1
}

job_execute_test_system() {
    _jid="$(new_job_id test_system)"
    printf 'status=running\nstarted=%s\nmode=system\n' "$(date +%s)" > "$JOB_DIR/$_jid/state"
    (
        exec >>"$JOB_DIR/$_jid/output" 2>&1
        if ! load_manager; then
            job_write "$_jid" status failed; job_write "$_jid" result fail; job_write "$_jid" finished "$(date +%s)"; exit 1
        fi
        if ! acquire_test_lock; then
            job_write "$_jid" status failed; job_write "$_jid" result fail; job_write "$_jid" finished "$(date +%s)"
            printf '%s\n' "Другая проверка DNS уже выполняется." >> "$JOB_DIR/$_jid/output"
            exit 1
        fi
        _saved_catalog="$DNS_CATALOG"; _saved_bootstrap="$BOOTSTRAP_DNS"
        _system_catalog="$TMP_ROOT/system-catalog-$$"
        _total=0; _done=0; _fail=0; _i=0
        while uci -q get "https-dns-proxy.@https-dns-proxy[$_i]" >/dev/null 2>&1; do
            _u="$(uci -q get "https-dns-proxy.@https-dns-proxy[$_i].resolver_url" 2>/dev/null || true)"
            _p="$(uci -q get "https-dns-proxy.@https-dns-proxy[$_i].listen_port" 2>/dev/null || true)"
            if [ -n "$_u" ] && [ -n "$_p" ] && ! system_instance_slot "$_u" "$_p"; then
                _total=$((_total+1))
                _sid="$(system_result_id "$_u" "$_p" "$_i")"
                _norm_url="$(normalize_url "$_u" 2>/dev/null || true)"
                printf '%s|system|System DNS|System DNS|%s\n' "$_sid" "$_norm_url" > "$_system_catalog"
                DNS_CATALOG="$_system_catalog"; BOOTSTRAP_DNS="$(uci -q get "https-dns-proxy.@https-dns-proxy[$_i].bootstrap_dns" 2>/dev/null || true)"
                rm -f "$TMP_DIR/t.$_sid" 2>/dev/null || true
                test_one_dns "$_sid" >/dev/null 2>&1 || true
                _rf="$TMP_DIR/t.$_sid"
                if [ -s "$_rf" ]; then
                    _line="$(head -n1 "$_rf")"
                    _ms="$(printf '%s' "$_line" | awk -F'|' 'NF>=5 {print $4;exit}')"
                    _st="$(printf '%s' "$_line" | awk -F'|' 'NF>=5 {print $5;exit}')"
                    case "$_ms" in ''|*[!0-9]*) _ms=-1;; esac
                else
                    _ms=-1
                    _st="TEST_NO_RESULT"
                fi

                if [ -n "$_st" ] && [ "$_st" != "TEST_NO_RESULT" ]; then
                    job_write "$_jid" ping "$_ms"
                    job_write "$_jid" dns_status "$_st"
                    if ! commit_single_test_result "$_sid" "$_rf"; then
                        job_write "$_jid" status failed
                        job_write "$_jid" result fail
                        job_write "$_jid" finished "$(date +%s)"
                        job_write "$_jid" error "Не удалось сохранить результат проверки системного DNS."
                        rm -f "$_rf" "$_system_catalog" 2>/dev/null || true
                        DNS_CATALOG="$_saved_catalog"; BOOTSTRAP_DNS="$_saved_bootstrap"
                        release_test_lock
                        exit 1
                    fi
                    set_check_stamp "$_sid" "$(date +%s)" || true
                    [ "$_st" = OK ] || _fail=$((_fail+1))
                else
                    _fail=$((_fail+1))
                fi

                rm -f "$_rf" 2>/dev/null || true
                _done=$((_done+1))
                job_write "$_jid" progress_done "$_done"
                job_write "$_jid" progress_total "$_total"
                job_write "$_jid" progress_fail "$_fail"
            fi
            _i=$((_i+1))
        done
        DNS_CATALOG="$_saved_catalog"; BOOTSTRAP_DNS="$_saved_bootstrap"
        rm -f "$_system_catalog" 2>/dev/null || true
        release_test_lock
        _now="$(date +%s)"
        if [ "$_total" -gt 0 ] && [ "$_fail" -eq 0 ]; then
            job_write "$_jid" status done; job_write "$_jid" result ok
        elif [ "$_total" -eq 0 ]; then
            job_write "$_jid" status failed; job_write "$_jid" result fail
            printf '%s\n' "Системных DNS без привязки к слотам не найдено." >> "$JOB_DIR/$_jid/output"
        else
            job_write "$_jid" status done; job_write "$_jid" result fail
        fi
        job_write "$_jid" finished "$_now"
    ) &
    _job_pid=$!; job_record_pid "$_jid" "$_job_pid"
    printf '{"ok":true,"job":'; json_quote "$_jid"; printf '}'
}

watchdog_apply_values() {
    _ni="$1"; _nt="$2"; _nrc="$3"; _nms="$4"; _ngi="$5"

    case "$_ni" in ''|*[!0-9]*) json_error "Интервал проверки: значение должно быть целым числом"; return 1;; esac
    case "$_nt" in ''|*[!0-9]*) json_error "Порог сбоя: значение должно быть целым числом"; return 1;; esac
    case "$_nrc" in ''|*[!0-9]*) json_error "Пауза между заменами: значение должно быть целым числом"; return 1;; esac
    case "$_nms" in ''|*[!0-9]*) json_error "Перезапуски DNS: значение должно быть целым числом"; return 1;; esac
    case "$_ngi" in ''|*[!0-9]*) json_error "Полная сверка: значение должно быть целым числом"; return 1;; esac

    [ "$_ni" -ge 60 ] 2>/dev/null && [ "$_ni" -le 3600 ] 2>/dev/null || { json_error "Интервал проверки должен быть от 60 до 3600 с"; return 1; }
    [ "$_nt" -ge 1 ] 2>/dev/null && [ "$_nt" -le 5 ] 2>/dev/null || { json_error "Порог сбоя должен быть от 1 до 5 проверок"; return 1; }
    [ "$_nrc" -ge 300 ] 2>/dev/null && [ "$_nrc" -le 7200 ] 2>/dev/null || { json_error "Пауза между заменами должна быть от 300 до 7200 с"; return 1; }
    [ "$_nms" -ge 1 ] 2>/dev/null && [ "$_nms" -le 5 ] 2>/dev/null || { json_error "Перезапусков DNS должно быть от 1 до 5"; return 1; }
    [ "$_ngi" -ge 900 ] 2>/dev/null && [ "$_ngi" -le 10800 ] 2>/dev/null || { json_error "Полная сверка должна быть от 900 до 10800 с"; return 1; }

    _old_interval="$WATCHDOG_INTERVAL"
    _old_threshold="$WATCHDOG_FAIL_THRESHOLD"
    _old_repair_cooldown="$WATCHDOG_REPAIR_COOLDOWN"
    _old_max_restarts="$WATCHDOG_MAX_RESTARTS"
    _old_guard_interval="$WATCHDOG_GUARD_INTERVAL"

    if [ "$_old_interval" = "$_ni" ] &&
       [ "$_old_threshold" = "$_nt" ] &&
       [ "$_old_repair_cooldown" = "$_nrc" ] &&
       [ "$_old_max_restarts" = "$_nms" ] &&
       [ "$_old_guard_interval" = "$_ngi" ]; then
        json_ok
        return 0
    fi

    _old_service_enabled=0; watchdog_service_enabled && _old_service_enabled=1 || true
    _old_service_running=0; watchdog_service_running && _old_service_running=1 || true

    if [ -x /etc/init.d/dns-watchdog ]; then
        watchdog_service_stop_disable >/dev/null 2>&1 || {
            json_error "Не удалось безопасно остановить watchdog; настройки не изменены"
            return 1
        }
    fi

    WATCHDOG_INTERVAL="$_ni"
    WATCHDOG_FAIL_THRESHOLD="$_nt"
    WATCHDOG_REPAIR_COOLDOWN="$_nrc"
    WATCHDOG_MAX_RESTARTS="$_nms"
    WATCHDOG_GUARD_INTERVAL="$_ngi"

    watchdog_restore_values() {
        WATCHDOG_INTERVAL="$_old_interval"
        WATCHDOG_FAIL_THRESHOLD="$_old_threshold"
        WATCHDOG_REPAIR_COOLDOWN="$_old_repair_cooldown"
        WATCHDOG_MAX_RESTARTS="$_old_max_restarts"
        WATCHDOG_GUARD_INTERVAL="$_old_guard_interval"
        save_config >/dev/null 2>&1 || true
        watchdog_restore_service_state "$_old_service_enabled" "$_old_service_running" >/dev/null 2>&1 || true
    }

    if ! save_config >/dev/null 2>&1; then
        watchdog_restore_values
        json_error "Не удалось сохранить настройки watchdog; прежние значения восстановлены"
        return 1
    fi

    [ "$(cfg_get WATCHDOG_INTERVAL)" = "$_ni" ] &&
    [ "$(cfg_get WATCHDOG_FAIL_THRESHOLD)" = "$_nt" ] &&
    [ "$(cfg_get WATCHDOG_REPAIR_COOLDOWN)" = "$_nrc" ] &&
    [ "$(cfg_get WATCHDOG_MAX_RESTARTS)" = "$_nms" ] &&
    [ "$(cfg_get WATCHDOG_GUARD_INTERVAL)" = "$_ngi" ] || {
        watchdog_restore_values
        json_error "Настройки watchdog не прошли проверку после сохранения; прежние значения восстановлены"
        return 1
    }

    if [ "${WATCHDOG_ENABLED:-0}" = 1 ]; then
        if ! watchdog_service_start_enable >/dev/null 2>&1; then
            watchdog_restore_values
            json_error "Watchdog не удалось перезапустить; прежние настройки восстановлены"
            return 1
        fi
    fi

    if ! watchdog_cron_remove_owned_block >/dev/null 2>&1; then
        [ -x /etc/init.d/dns-watchdog ] && watchdog_service_stop_disable >/dev/null 2>&1 || true
        watchdog_restore_values
        json_error "Не удалось убрать старый manager-owned cron watchdog; изменение отменено"
        return 1
    fi

    json_ok
    return 0
}

watchdog_apply_single() {
    _name="$1"; _value="$2"
    case "$_name" in
        interval) _key=WATCHDOG_INTERVAL ;;
        threshold) _key=WATCHDOG_FAIL_THRESHOLD ;;
        repair_cooldown) _key=WATCHDOG_REPAIR_COOLDOWN ;;
        max_restarts) _key=WATCHDOG_MAX_RESTARTS ;;
        guard_interval) _key=WATCHDOG_GUARD_INTERVAL ;;
        *) json_error "Недопустимый параметр watchdog"; return 1 ;;
    esac
    case "$_value" in ''|*[!0-9]*) json_error "Значение watchdog должно быть целым числом"; return 1;; esac

    load_manager || { json_error "DNS Manager недоступен"; return 1; }
    _interval="$WATCHDOG_INTERVAL"
    _threshold="$WATCHDOG_FAIL_THRESHOLD"
    _repair_cooldown="$WATCHDOG_REPAIR_COOLDOWN"
    _max_restarts="$WATCHDOG_MAX_RESTARTS"
    _guard_interval="$WATCHDOG_GUARD_INTERVAL"
    case "$_key" in
        WATCHDOG_INTERVAL) _min=60; _max=3600; _interval="$_value" ;;
        WATCHDOG_FAIL_THRESHOLD) _min=1; _max=5; _threshold="$_value" ;;
        WATCHDOG_REPAIR_COOLDOWN) _min=300; _max=7200; _repair_cooldown="$_value" ;;
        WATCHDOG_MAX_RESTARTS) _min=1; _max=5; _max_restarts="$_value" ;;
        WATCHDOG_GUARD_INTERVAL) _min=900; _max=10800; _guard_interval="$_value" ;;
    esac
    [ "$_value" -ge "$_min" ] 2>/dev/null && [ "$_value" -le "$_max" ] 2>/dev/null || {
        json_error "Значение вне допустимого диапазона ($_min–$_max)"
        return 1
    }
    watchdog_apply_values "$_interval" "$_threshold" "$_repair_cooldown" "$_max_restarts" "$_guard_interval"
}

watchdog_apply_batch() {
    _interval="$(jget interval)"
    _threshold="$(jget threshold)"
    _repair_cooldown="$(jget repair_cooldown)"
    _max_restarts="$(jget max_restarts)"
    _guard_interval="$(jget guard_interval)"
    load_manager || { json_error "DNS Manager недоступен"; return 1; }
    watchdog_apply_values "$_interval" "$_threshold" "$_repair_cooldown" "$_max_restarts" "$_guard_interval"
}


set_check_stamp() {
    _id="$1"; _ts="$2"; _previous_stamp=""
    case "$_id" in ''|*[!A-Za-z0-9_-]*) return 1;; esac
    case "$_ts" in ''|*[!0-9]*) return 1;; esac
    if [ -r "$CHECK_DIR/$_id" ]; then IFS= read -r _previous_stamp < "$CHECK_DIR/$_id" || true; fi
    case "$_previous_stamp" in ''|*[!0-9]*) _previous_stamp=0;; esac
    [ "$_previous_stamp" -le "$_ts" ] 2>/dev/null || return 0
    printf '%s\n' "$_ts" > "$CHECK_DIR/$_id" 2>/dev/null
}
commit_single_test_result() {
    _id="$1"
    _result_file="$2"
    [ -n "$_id" ] && [ -s "$_result_file" ] || return 1

    # Accept exactly one fresh result line for this DNS. A failed/incomplete
    # write must never be reported as a successful test, otherwise the next
    # LuCI page load falls back to the previous common-test result.
    _line="$(awk -F"|" -v id="$_id" '$1==id && NF>=5 {print;exit}' "$_result_file" 2>/dev/null || true)"
    [ -n "$_line" ] || return 1

    _tmp="$(mktemp "$STATE_DIR/dns-test-results.single.XXXXXX" 2>/dev/null || true)"
    [ -n "$_tmp" ] || return 1

    if [ -s "$TEST_RESULTS" ]; then
        awk -F"|" -v id="$_id" '$1!=id {print}' "$TEST_RESULTS" > "$_tmp" 2>/dev/null || {
            rm -f "$_tmp" 2>/dev/null || true
            return 1
        }
    fi
    printf '%s\n' "$_line" >> "$_tmp" || {
        rm -f "$_tmp" 2>/dev/null || true
        return 1
    }

    # Atomic replacement on the same filesystem. Do not hide a failure.
    mv -f "$_tmp" "$TEST_RESULTS" 2>/dev/null || {
        rm -f "$_tmp" 2>/dev/null || true
        return 1
    }

    # Read back the exact ID. This is the result that future status/catalog
    # requests will consume after LuCI is closed and opened again.
    _saved_line="$(awk -F"|" -v id="$_id" '$1==id && NF>=5 {print;exit}' "$TEST_RESULTS" 2>/dev/null || true)"
    [ "$_saved_line" = "$_line" ] || return 1
    return 0
}
# Assigned DNS checks use the real local listener port. Unassigned catalog DNS
# keeps the remote DoH check until the DNS is assigned to a slot.
new_job_id() {
    case "${1:-}" in
        profile) printf 'profile' ;;
        regional) printf 'regional' ;;
        test_all) printf 'test_all' ;;
        test_page) printf 'test_page' ;;
        test_current) printf 'test_current' ;;
        test_one) printf 'test_one' ;;
        test_system) printf 'test_system' ;;
        *) printf 'job' ;;
    esac
}
job_active() {
    _id="$1"
    [ -r "$JOB_DIR/$_id/state" ] || return 1
    [ "$(sed -n 's/^status=//p' "$JOB_DIR/$_id/state" 2>/dev/null | tail -n1)" = running ]
}
job_prepare() {
    _id="$1"
    mkdir -p "$JOB_DIR/$_id" 2>/dev/null || return 1
    : > "$JOB_DIR/$_id/state" || return 1
    : > "$JOB_DIR/$_id/output" || return 1
}
job_write() { _id="$1"; _key="$2"; _value="$3"; mkdir -p "$JOB_DIR/$_id" 2>/dev/null || return 1; printf '%s=%s\n' "$_key" "$_value" >> "$JOB_DIR/$_id/state" 2>/dev/null; }

job_pid_start_token() {
    _pid="$1"
    case "$_pid" in ''|*[!0-9]*) return 1;; esac
    [ -r "/proc/$_pid/stat" ] || return 1
    awk '{print $22}' "/proc/$_pid/stat" 2>/dev/null | head -n1
}
job_max_age() {
    _mode="$1"
    case "$_mode" in
        profile) printf '%s\n' "$JOB_MAX_AGE_PROFILE" ;;
        regional) printf '%s\n' "$JOB_MAX_AGE_PROFILE" ;;
        all) printf '%s\n' "$JOB_MAX_AGE_TEST_ALL" ;;
        current) printf '%s\n' "$JOB_MAX_AGE_TEST_CURRENT" ;;
        combined) printf '%s\n' 900 ;;
        update) printf '%s\n' 1800 ;;
        one) printf '%s\n' "$JOB_MAX_AGE_TEST_ONE" ;;
        *) printf '%s\n' 300 ;;
    esac
}
job_mark_failed() {
    _id="$1"
    _d="$JOB_DIR/$_id"
    _now="$2"
    _msg="$3"
    # The worker can finish between the first state read and the PID check.
    # Never overwrite a result it has already recorded.
    [ "$(job_state_value "$_d/state" status)" = running ] || return 0
    [ -n "$_now" ] || _now="$(date +%s 2>/dev/null || printf 0)"
    job_write "$_id" status failed
    job_write "$_id" result fail
    job_write "$_id" finished "$_now"
    printf '%s\n' "$_msg" >> "$_d/output" 2>/dev/null || true
}
job_record_pid() {
    _id="$1"
    _pid="$2"
    job_write "$_id" pid "$_pid"
    _token="$(job_pid_start_token "$_pid" 2>/dev/null || true)"
    [ -n "$_token" ] && job_write "$_id" pid_start "$_token"
}
job_terminate_pid() {
    _pid="$1"
    case "$_pid" in ''|*[!0-9]*) return 0;; esac
    kill "$_pid" 2>/dev/null || true
    for _n in 1 2 3; do
        kill -0 "$_pid" 2>/dev/null || return 0
        sleep 1
    done
    kill -9 "$_pid" 2>/dev/null || true
}

job_state_value() {
    _file="$1"; _key="$2"; _last="$3"
    [ -n "$_last" ] || _last=tail
    [ -r "$_file" ] || return 0
    case "$_last" in
        head) sed -n "s/^$_key=//p" "$_file" 2>/dev/null | head -n1 ;;
        *) sed -n "s/^$_key=//p" "$_file" 2>/dev/null | tail -n1 ;;
    esac
}
job_process_alive() {
    local _inspect="${2:-}"
    _d="$1"; _state="$_d/state"
    [ -r "$_state" ] || return 1
    [ "$(job_state_value "$_state" status)" = running ] || return 1

    _id="$(basename "$_d")"
    _mode="$(job_state_value "$_state" mode head)"
    _pid="$(job_state_value "$_state" pid)"
    case "$_pid" in ''|*[!0-9]*) _pid="";; esac
    _started="$(job_state_value "$_state" started head)"
    case "$_started" in ''|*[!0-9]*) _started="";; esac
    _now="$(date +%s 2>/dev/null || printf 0)"
    case "$_now" in ''|*[!0-9]*) _now="";; esac

    # Verify process identity to avoid PID reuse turning an old job into a
    # permanently "running" job.
    if [ -n "$_pid" ]; then
        _stored_token="$(job_state_value "$_state" pid_start)"
        _current_token="$(job_pid_start_token "$_pid" 2>/dev/null || true)"
        if [ -n "$_stored_token" ] && [ -n "$_current_token" ] && [ "$_stored_token" != "$_current_token" ]; then
            [ "$_inspect" != inspect ] || return 1
            job_mark_failed "$_id" "$_now" "Фоновая задача DNS Manager стала недействительной: сохранённый PID уже принадлежит другому процессу."
            return 1
        fi
    fi

    _max_age="$(job_max_age "$_mode")"
    case "$_max_age" in ''|*[!0-9]*) _max_age=300;; esac
    if [ -n "$_started" ] && [ -n "$_now" ] && [ "$_now" -ge "$_started" ] 2>/dev/null; then
        _age=$((_now-_started))
        if [ "$_age" -ge "$_max_age" ] 2>/dev/null; then
            # Do not interrupt live state changes merely because a page polled late.
            case "$_mode" in
                update|profile|regional|action|setting|version)
                    if [ -n "$_pid" ] && kill -0 "$_pid" 2>/dev/null; then return 0; fi ;;
            esac
            [ "$_inspect" != inspect ] || return 1
            if [ -n "$_pid" ]; then
                _safe_to_kill=1
                if [ -n "$_stored_token" ] && [ -n "$_current_token" ]; then
                    [ "$_stored_token" = "$_current_token" ] || _safe_to_kill=0
                fi
                [ "$_safe_to_kill" = 1 ] && job_terminate_pid "$_pid"
            fi
            job_mark_failed "$_id" "$_now" "Фоновая задача DNS Manager превышает допустимое время выполнения ($_max_age с) и была остановлена."
            return 1
        fi
    fi

    if [ -z "$_pid" ]; then
        # procd starts the worker asynchronously; allow it time to record PID.
        if { [ "$_mode" = update ] || [ "$_mode" = combined ] || [ "$_mode" = profile ] || [ "$_mode" = action ] || [ "$_mode" = setting ] || [ "$_mode" = regional ] || [ "$_mode" = version ] || [ "$_mode" = all ] || [ "$_mode" = current ] || [ "$_mode" = one ] || [ "$_mode" = system ]; } &&
           [ -n "$_started" ] && [ -n "$_now" ] && [ "$_now" -ge "$_started" ] &&
           [ $((_now-_started)) -lt 30 ]; then
            return 0
        fi
        [ "$_inspect" != inspect ] || return 1
        job_mark_failed "$_id" "$_now" "Фоновая задача DNS Manager не имеет рабочего PID."
        return 1
    fi

    if kill -0 "$_pid" 2>/dev/null; then
        return 0
    fi

    [ "$_inspect" != inspect ] || return 1
    job_mark_failed "$_id" "$_now" "Фоновая задача DNS Manager завершена аварийно: рабочий процесс больше не существует."
    return 1
}

profile_job_running() {
    PROFILE_RUNNING_JOB=""
    PROFILE_RUNNING_PROFILE=""
    for _jd in "$JOB_DIR"/*; do
        [ -d "$_jd" ] || continue
        _state="$_jd/state"
        _st="$(job_state_value "$_state" status)"
        _mode="$(job_state_value "$_state" mode head)"
        if [ "$_mode" = "profile" ] && [ "$_st" = "running" ]; then
            if job_process_alive "$_jd"; then
                PROFILE_RUNNING_JOB="$(basename "$_jd")"
                PROFILE_RUNNING_PROFILE="$(job_state_value "$_state" profile head)"
                return 0
            fi
        fi
    done
    return 1
}

# Operations that span multiple RPC calls must be owned by procd rather than
# by a browser page or rpcd. The worker writes its result to the normal job
# directory so another page (or a new browser session) can read it.
background_start() {
    case "$1" in update|combined|engine-update) DM_BACKGROUND_ID="$1";; *) json_error "Недопустимая задача"; return;; esac
    DM_BACKGROUND_SERVICE="dns-manager-job-$DM_BACKGROUND_ID"
    acquire_runtime_lock "$RUNTIME_DIR/$DM_BACKGROUND_ID-start.lock" || { json_error "Задача уже запускается"; return; }
    if job_active "$DM_BACKGROUND_ID" && job_process_alive "$JOB_DIR/$DM_BACKGROUND_ID"; then
        release_runtime_lock "$RUNTIME_DIR/$DM_BACKGROUND_ID-start.lock"
        printf '{"ok":true,"job":'; json_quote "$DM_BACKGROUND_ID"; printf ',"resumed":true}'
        return
    fi
    if ubus call service list "{\"name\":\"$DM_BACKGROUND_SERVICE\"}" 2>/dev/null | grep -qE '"running"[[:space:]]*:[[:space:]]*true'; then
        release_runtime_lock "$RUNTIME_DIR/$DM_BACKGROUND_ID-start.lock"
        json_error "Предыдущая задача ещё завершается"
        return
    fi
    ubus call service delete "{\"name\":\"$DM_BACKGROUND_SERVICE\"}" >/dev/null 2>&1 || true
    job_prepare "$DM_BACKGROUND_ID" || { release_runtime_lock "$RUNTIME_DIR/$DM_BACKGROUND_ID-start.lock"; json_error "Не удалось подготовить задачу"; return; }
    printf 'status=running\nstarted=%s\nmode=%s\n' "$(date +%s)" "$DM_BACKGROUND_ID" > "$JOB_DIR/$DM_BACKGROUND_ID/state"
    DM_BACKGROUND_REQUEST="{\"name\":\"$DM_BACKGROUND_SERVICE\",\"instances\":{\"main\":{\"command\":[\"/bin/sh\",\"/usr/lib/dns-manager-luci/backend.sh\",\"worker\",\"$DM_BACKGROUND_ID\"]}}}"
    if ! ubus call service set "$DM_BACKGROUND_REQUEST" >/dev/null 2>&1; then
        job_write "$DM_BACKGROUND_ID" result fail
        job_write "$DM_BACKGROUND_ID" finished "$(date +%s)"
        job_write "$DM_BACKGROUND_ID" status failed
        release_runtime_lock "$RUNTIME_DIR/$DM_BACKGROUND_ID-start.lock"
        json_error "Не удалось запустить фоновую задачу"
        return
    fi
    release_runtime_lock "$RUNTIME_DIR/$DM_BACKGROUND_ID-start.lock"
    printf '{"ok":true,"job":'; json_quote "$DM_BACKGROUND_ID"; printf '}'
}

# The worker publishes status, result and finished separately. Read them
# together and accept only a complete terminal record.
background_test_snapshot() {
    awk -F= '
        $1=="status" { status=$2 }
        $1=="result" { result=$2 }
        $1=="finished" { finished=$2 }
        END {
            if (finished ~ /^[0-9]+$/ && (status=="done" || status=="failed") && (result=="ok" || result=="fail")) {
                if (status=="done" && result=="ok") print "ok"; else print "fail"
            }
        }
    ' "$1" 2>/dev/null
}

background_wait_test() {
    local _wait_dir="$JOB_DIR/$1" _wait_start _wait_now _dead=0
    _wait_start="$(date +%s)"
    while :; do
        case "$(background_test_snapshot "$_wait_dir/state")" in ok) return 0;; fail) return 1;; esac
        _wait_now="$(date +%s)"
        [ $((_wait_now-_wait_start)) -lt 600 ] || return 1
        # The child may have finished between the state and process reads.
        # Inspect without marking it failed, and give the final writes time
        # to appear even if the worker has just exited.
        if (job_process_alive "$_wait_dir" inspect) >/dev/null 2>&1; then
            _dead=0
        else
            _dead=$((_dead+1))
            [ "$_dead" -lt 3 ] || return 1
        fi
        sleep 1
    done
}

background_worker() {
    case "$1" in update|combined|engine-update) DM_BACKGROUND_ID="$1";; *) exit 1;; esac
    job_record_pid "$DM_BACKGROUND_ID" "$$"
    if [ "$DM_BACKGROUND_ID" = update ]; then
        update_all_json > "$JOB_DIR/update/output" 2>&1
        if grep -q '"ok":true' "$JOB_DIR/update/output"; then DM_BACKGROUND_RESULT=ok; else DM_BACKGROUND_RESULT=fail; fi
    elif [ "$DM_BACKGROUND_ID" = engine-update ]; then
        update_hdp_json > "$JOB_DIR/engine-update/output" 2>&1
        if grep -q '"ok":true' "$JOB_DIR/engine-update/output"; then DM_BACKGROUND_RESULT=ok; else DM_BACKGROUND_RESULT=fail; fi
    else
        DM_BACKGROUND_RESULT=ok
        DM_BACKGROUND_SLOTS=0
        load_manager || DM_BACKGROUND_RESULT=fail
        for DM_BACKGROUND_SLOT in 1 2 3 4 5 6 RU; do
            [ -z "$(cfg_get "SLOT_$DM_BACKGROUND_SLOT" 2>/dev/null)" ] || DM_BACKGROUND_SLOTS=1
        done
        DM_BACKGROUND_SYSTEM=0
        DM_BACKGROUND_INDEX=0
        while uci -q get "https-dns-proxy.@https-dns-proxy[$DM_BACKGROUND_INDEX]" >/dev/null 2>&1; do
            DM_BACKGROUND_URL="$(uci -q get "https-dns-proxy.@https-dns-proxy[$DM_BACKGROUND_INDEX].resolver_url" 2>/dev/null)"
            DM_BACKGROUND_PORT="$(uci -q get "https-dns-proxy.@https-dns-proxy[$DM_BACKGROUND_INDEX].listen_port" 2>/dev/null)"
            if [ -n "$DM_BACKGROUND_URL" ] && [ -n "$DM_BACKGROUND_PORT" ] && ! system_instance_slot "$DM_BACKGROUND_URL" "$DM_BACKGROUND_PORT"; then DM_BACKGROUND_SYSTEM=1; fi
            DM_BACKGROUND_INDEX=$((DM_BACKGROUND_INDEX+1))
        done
        if [ "$DM_BACKGROUND_SLOTS" = 1 ]; then
            printf '%s\n' 'Проверяю DNS в слотах…' >> "$JOB_DIR/combined/output"
            DM_BACKGROUND_REPLY="$(job_start_test_current)"
            case "$DM_BACKGROUND_REPLY" in *'"ok":true'*) background_wait_test test_current || DM_BACKGROUND_RESULT=fail;; *) DM_BACKGROUND_RESULT=fail;; esac
        fi
        if [ "$DM_BACKGROUND_SYSTEM" = 1 ]; then
            printf '%s\n' 'Проверяю системные DNS…' >> "$JOB_DIR/combined/output"
            DM_BACKGROUND_REPLY="$(job_start_test_system)"
            case "$DM_BACKGROUND_REPLY" in *'"ok":true'*) background_wait_test test_system || DM_BACKGROUND_RESULT=fail;; *) DM_BACKGROUND_RESULT=fail;; esac
        fi
        [ "$DM_BACKGROUND_SLOTS$DM_BACKGROUND_SYSTEM" != 00 ] || DM_BACKGROUND_RESULT=fail
    fi
    job_write "$DM_BACKGROUND_ID" result "$DM_BACKGROUND_RESULT"
    job_write "$DM_BACKGROUND_ID" finished "$(date +%s)"
    if [ "$DM_BACKGROUND_RESULT" = ok ]; then
        job_write "$DM_BACKGROUND_ID" status done
        printf '\n__DONE__ 0\n' >> "$JOB_DIR/$DM_BACKGROUND_ID/output"
    else
        job_write "$DM_BACKGROUND_ID" status failed
        printf '\n__DONE__ 1\n' >> "$JOB_DIR/$DM_BACKGROUND_ID/output"
    fi
}

# Check the old service before clearing its previous result.
bg_service_idle() {
    DNSMGR_BG_SERVICE="dns-manager-job-$1"
    DNSMGR_BG_REPLY="$(ubus -t 5 call service list "{\"name\":\"$DNSMGR_BG_SERVICE\"}" 2>/dev/null)" || { json_error "Служба фоновых задач недоступна"; return 1; }
    if printf '%s' "$DNSMGR_BG_REPLY" | grep -qE '"running"[[:space:]]*:[[:space:]]*true'; then
        json_error "Предыдущее действие ещё выполняется"; return 1
    fi
}

# Start a worker under procd so it survives rpcd and browser disconnects.
run_bg_job() {
    DNSMGR_BG_JOB="$1"; DNSMGR_BG_KIND="$2"; DNSMGR_BG_ARG="$3"
    DNSMGR_BG_SERVICE="dns-manager-job-$DNSMGR_BG_JOB"
    if ubus call service list "{\"name\":\"$DNSMGR_BG_SERVICE\"}" 2>/dev/null | grep -qE '"running"[[:space:]]*:[[:space:]]*true'; then
        json_error "Предыдущее действие ещё выполняется"; return 1
    fi
    ubus call service delete "{\"name\":\"$DNSMGR_BG_SERVICE\"}" >/dev/null 2>&1 || true
    # setsid is optional in OpenWrt builds; procd already owns the worker.
    if command -v setsid >/dev/null 2>&1; then
        DNSMGR_BG_COMMAND="\"$(command -v setsid)\",\"/bin/sh\""
    else
        DNSMGR_BG_COMMAND='"/bin/sh"'
    fi
    if [ "$DNSMGR_BG_KIND" = test ]; then DNSMGR_BG_ENTRY=test_worker; DNSMGR_BG_ARGS="\"$DNSMGR_BG_JOB\",\"$DNSMGR_BG_ARG\""; else DNSMGR_BG_ENTRY=mutation_worker; DNSMGR_BG_ARGS="\"$DNSMGR_BG_JOB\",\"$DNSMGR_BG_KIND\",\"$DNSMGR_BG_ARG\""; fi
    DNSMGR_BG_REQUEST="{\"name\":\"$DNSMGR_BG_SERVICE\",\"instances\":{\"main\":{\"command\":[$DNSMGR_BG_COMMAND,\"/usr/lib/dns-manager-luci/backend.sh\",\"$DNSMGR_BG_ENTRY\",$DNSMGR_BG_ARGS]}}}"
    if ! ubus call service set "$DNSMGR_BG_REQUEST" >/dev/null 2>&1; then
        job_write "$DNSMGR_BG_JOB" result fail; job_write "$DNSMGR_BG_JOB" status failed; job_write "$DNSMGR_BG_JOB" finished "$(date +%s)"
        json_error "Не удалось запустить фоновую задачу"; return 1
    fi
    return 0
}

mutation_worker() {
    DNSMGR_WORK_JOB="$1"; DNSMGR_WORK_KIND="$2"; DNSMGR_WORK_ARG="$3"
    case "$DNSMGR_WORK_JOB:$DNSMGR_WORK_KIND" in action:action|setting:setting|profile:profile|regional:regional|version:version) ;; *) return 1;; esac
    job_record_pid "$DNSMGR_WORK_JOB" "$$"
    exec >>"$JOB_DIR/$DNSMGR_WORK_JOB/output" 2>&1 </dev/null
    DNSMGR_WORK_RC=1
    case "$DNSMGR_WORK_KIND" in
        action|setting)
            INPUT="$(cat "$JOB_DIR/$DNSMGR_WORK_JOB/input" 2>/dev/null)"
            RPC_METHOD="$DNSMGR_WORK_ARG"
            DNSMGR_ACTION_WORKER=1; DNSMGR_SETTING_WORKER=1
            run_action
            grep -q '"ok"[[:space:]]*:[[:space:]]*true' "$JOB_DIR/$DNSMGR_WORK_JOB/output" && DNSMGR_WORK_RC=0
            ;;
        version)
            version_check_phase preparing
            INPUT="{\"force\":$DNSMGR_WORK_ARG}"
            if command -v dnscrypt-proxy >/dev/null 2>&1 && [ -r /usr/lib/dns-manager-luci/dnscrypt/dns-manager-dnscrypt-catalog-update.sh ]; then
                version_check_phase native
                _source_cache="$(mktemp -d "$TMP_ROOT/catalog-source.XXXXXX")"
                if [ -n "$_source_cache" ] && DNS_MANAGER_SOURCE_CACHE="$_source_cache" sh /usr/lib/dns-manager-luci/dnscrypt/dns-manager-dnscrypt-catalog-update.sh > "$RUNTIME_DIR/native-catalog-update.log" 2>&1; then
                    printf 'ok\n' > "$RUNTIME_DIR/native-catalog-update.status"
                else
                    printf 'fail\n' > "$RUNTIME_DIR/native-catalog-update.status"
                fi
                [ -z "$_source_cache" ] || rm -rf "$_source_cache"
            fi
            update_check_json
            grep -q '"ok"[[:space:]]*:[[:space:]]*true' "$JOB_DIR/$DNSMGR_WORK_JOB/output" && DNSMGR_WORK_RC=0
            ;;
        profile)
            if load_manager; then
                DNS_MANAGER_NO_UPDATE=1 SILENT_APPLY=1 HYBRID_SELECTION_QUIET=1 PROFILE_APPLY=1 apply_profile_now "$DNSMGR_WORK_ARG" && DNSMGR_WORK_RC=0
            else printf '%s\n' 'DNS Manager недоступен.'; fi
            ;;
        regional) load_manager && DNS_MANAGER_NO_UPDATE=1 regional_apply_toggle "$DNSMGR_WORK_ARG" && DNSMGR_WORK_RC=0;;
    esac
    rm -f "$JOB_DIR/$DNSMGR_WORK_JOB/input"
    if [ "$DNSMGR_WORK_RC" = 0 ]; then
        job_write "$DNSMGR_WORK_JOB" result ok; job_write "$DNSMGR_WORK_JOB" status done
    else
        job_write "$DNSMGR_WORK_JOB" result fail; job_write "$DNSMGR_WORK_JOB" status failed
    fi
    job_write "$DNSMGR_WORK_JOB" finished "$(date +%s)"
    printf '\n__DONE__ %s\n' "$DNSMGR_WORK_RC"
}

job_start_action() {
    DNSMGR_ACTION_METHOD="$1"
    case "$DNSMGR_ACTION_METHOD" in set_slot|set_slot_domains|set_dns_query_mode|set_slot_order|set_device_dns|set_cache|reset_dns|set_ntp|set_bootstrap|add_custom_dns|delete_custom_dns|set_watchdog_setting|set_watchdog_settings|set_test_age) ;; *) json_error "Неверное действие"; return;; esac
    acquire_runtime_lock "$RUNTIME_DIR/action-start.lock" || { json_error "Другое действие уже запускается"; return; }
    if job_active action && job_process_alive "$JOB_DIR/action"; then release_runtime_lock "$RUNTIME_DIR/action-start.lock"; json_error "Другое действие уже выполняется"; return; fi
    bg_service_idle action || { release_runtime_lock "$RUNTIME_DIR/action-start.lock"; return; }
    job_prepare action && printf '%s' "$INPUT" > "$JOB_DIR/action/input" || { release_runtime_lock "$RUNTIME_DIR/action-start.lock"; json_error "Не удалось подготовить задачу"; return; }
    printf 'status=running\nstarted=%s\nmode=action\nname=%s\n' "$(date +%s)" "$DNSMGR_ACTION_METHOD" > "$JOB_DIR/action/state"
    if run_bg_job action action "$DNSMGR_ACTION_METHOD"; then printf '{"ok":true,"job":"action"}'; fi
    release_runtime_lock "$RUNTIME_DIR/action-start.lock"
}

job_start_version_check() {
    DNSMGR_VERSION_FORCE="$(jget force 2>/dev/null || true)"
    [ "$DNSMGR_VERSION_FORCE" = 1 ] || DNSMGR_VERSION_FORCE=0
    acquire_runtime_lock "$RUNTIME_DIR/version-start.lock" || { json_error "Проверка версий уже запускается"; return; }
    if job_active version && job_process_alive "$JOB_DIR/version"; then
        release_runtime_lock "$RUNTIME_DIR/version-start.lock"
        printf '{"ok":true,"job":"version","resumed":true}'
        return
    fi
    bg_service_idle version || { release_runtime_lock "$RUNTIME_DIR/version-start.lock"; return; }
    job_prepare version || { release_runtime_lock "$RUNTIME_DIR/version-start.lock"; json_error "Не удалось подготовить проверку версий"; return; }
    printf 'status=running\nstarted=%s\nmode=version\n' "$(date +%s)" > "$JOB_DIR/version/state"
    if run_bg_job version version "$DNSMGR_VERSION_FORCE"; then printf '{"ok":true,"job":"version"}'; fi
    release_runtime_lock "$RUNTIME_DIR/version-start.lock"
}

job_start_setting() {
    DNSMGR_SETTING_NAME="$1"; DNSMGR_SETTING_VALUE="$2"
    case "$DNSMGR_SETTING_NAME:$DNSMGR_SETTING_VALUE" in force:0|force:1|encrypted_dns:0|encrypted_dns:1|browser_dns:0|browser_dns:1|watchdog:0|watchdog:1|watchdog_autoreplace:0|watchdog_autoreplace:1|dnsmasq_perf:0|dnsmasq_perf:1|hdp_query_log:0|hdp_query_log:1) ;; *) json_error "Неверная настройка"; return;; esac
    acquire_runtime_lock "$RUNTIME_DIR/setting-start.lock" || { json_error "Другая настройка уже запускается"; return; }
    if job_active setting && job_process_alive "$JOB_DIR/setting"; then release_runtime_lock "$RUNTIME_DIR/setting-start.lock"; json_error "Другая настройка уже применяется"; return; fi
    bg_service_idle setting || { release_runtime_lock "$RUNTIME_DIR/setting-start.lock"; return; }
    job_prepare setting && printf '%s' "$INPUT" > "$JOB_DIR/setting/input" || { release_runtime_lock "$RUNTIME_DIR/setting-start.lock"; json_error "Не удалось подготовить задачу"; return; }
    printf 'status=running\nstarted=%s\nmode=setting\nname=%s\nenabled=%s\n' "$(date +%s)" "$DNSMGR_SETTING_NAME" "$DNSMGR_SETTING_VALUE" > "$JOB_DIR/setting/state"
    if run_bg_job setting setting set_setting; then printf '{"ok":true,"job":"setting"}'; fi
    release_runtime_lock "$RUNTIME_DIR/setting-start.lock"
}

job_start_regional() {
    DNSMGR_REGIONAL_ENABLED="$1"
    case "$DNSMGR_REGIONAL_ENABLED" in 0|1|2|3) ;; *) json_error "Неверное состояние регионального DNS"; return;; esac
    acquire_runtime_lock "$RUNTIME_DIR/regional-start.lock" || { json_error "Настройка уже запускается"; return; }
    if job_active regional && job_process_alive "$JOB_DIR/regional"; then release_runtime_lock "$RUNTIME_DIR/regional-start.lock"; json_error "Региональный DNS уже изменяется"; return; fi
    bg_service_idle regional || { release_runtime_lock "$RUNTIME_DIR/regional-start.lock"; return; }
    job_prepare regional || { release_runtime_lock "$RUNTIME_DIR/regional-start.lock"; json_error "Не удалось подготовить задачу"; return; }
    printf 'status=running\nstarted=%s\nmode=regional\nenabled=%s\n' "$(date +%s)" "$DNSMGR_REGIONAL_ENABLED" > "$JOB_DIR/regional/state"
    if run_bg_job regional regional "$DNSMGR_REGIONAL_ENABLED"; then printf '{"ok":true,"job":"regional"}'; fi
    release_runtime_lock "$RUNTIME_DIR/regional-start.lock"
}

job_start_profile() {
    DNSMGR_PROFILE_REQUEST="$1"
    case "$DNSMGR_PROFILE_REQUEST" in clean2) DNSMGR_PROFILE_REQUEST=clean;; bypass|clean|security|privacy|adblock|family|all|dnssec) ;; *) json_error "Неверный профиль"; return;; esac
    acquire_runtime_lock "$RUNTIME_DIR/profile-start.lock" || { json_error "Профиль уже запускается"; return; }
    if profile_job_running; then
        if [ "$PROFILE_RUNNING_PROFILE" = "$DNSMGR_PROFILE_REQUEST" ]; then
            printf '{"ok":true,"job":"profile","resumed":true,"profile":'; json_quote "$DNSMGR_PROFILE_REQUEST"; printf '}'
        else json_error "Сейчас уже применяется другой профиль."; fi
        release_runtime_lock "$RUNTIME_DIR/profile-start.lock"; return
    fi
    bg_service_idle profile || { release_runtime_lock "$RUNTIME_DIR/profile-start.lock"; return; }
    job_prepare profile || { release_runtime_lock "$RUNTIME_DIR/profile-start.lock"; json_error "Не удалось подготовить задачу"; return; }
    printf 'status=running\nstarted=%s\nmode=profile\nprofile=%s\n' "$(date +%s)" "$DNSMGR_PROFILE_REQUEST" > "$JOB_DIR/profile/state"
    if run_bg_job profile profile "$DNSMGR_PROFILE_REQUEST"; then printf '{"ok":true,"job":"profile"}'; fi
    release_runtime_lock "$RUNTIME_DIR/profile-start.lock"
}

# Catalog tests are launched by procd, not by the rpcd request process.
job_start_test() {
    DNSMGR_TEST_ID="$1"; DNSMGR_TEST_ARG="${2:-}"
    case "$DNSMGR_TEST_ID" in test_all|test_current|test_system) ;; test_page) case "$DNSMGR_TEST_ARG" in ''|*[!A-Za-z0-9_,-]*) json_error "Неверный список DNS"; return;; esac ;; test_one) case "$DNSMGR_TEST_ARG" in ''|*[!A-Za-z0-9_-]*) json_error "Неверный ID DNS"; return;; esac ;; *) json_error "Неверная проверка"; return;; esac
    acquire_runtime_lock "$RUNTIME_DIR/$DNSMGR_TEST_ID-start.lock" || { json_error "Проверка уже запускается"; return; }
    if job_active "$DNSMGR_TEST_ID" && job_process_alive "$JOB_DIR/$DNSMGR_TEST_ID"; then release_runtime_lock "$RUNTIME_DIR/$DNSMGR_TEST_ID-start.lock"; json_error "Проверка уже выполняется"; return; fi
    bg_service_idle "$DNSMGR_TEST_ID" || { release_runtime_lock "$RUNTIME_DIR/$DNSMGR_TEST_ID-start.lock"; return; }
    job_prepare "$DNSMGR_TEST_ID" || { release_runtime_lock "$RUNTIME_DIR/$DNSMGR_TEST_ID-start.lock"; json_error "Не удалось подготовить проверку"; return; }
    case "$DNSMGR_TEST_ID" in test_all|test_page) DNSMGR_TEST_MODE=all;; test_current) DNSMGR_TEST_MODE=current;; test_one) DNSMGR_TEST_MODE=one;; test_system) DNSMGR_TEST_MODE=system;; esac
    printf 'status=running\nstarted=%s\nmode=%s\n' "$(date +%s)" "$DNSMGR_TEST_MODE" > "$JOB_DIR/$DNSMGR_TEST_ID/state"
    [ "$DNSMGR_TEST_ID" != test_page ] || rm -f "$JOB_DIR/test_page/cancel"
    [ "$DNSMGR_TEST_ID" != test_one ] || job_write "$DNSMGR_TEST_ID" dns_id "$DNSMGR_TEST_ARG"
    if run_bg_job "$DNSMGR_TEST_ID" test "$DNSMGR_TEST_ARG"; then printf '{"ok":true,"job":'; json_quote "$DNSMGR_TEST_ID"; printf '}'; fi
    release_runtime_lock "$RUNTIME_DIR/$DNSMGR_TEST_ID-start.lock"
}
job_start_test_all() { job_start_test test_all; }
job_start_test_current() { job_start_test test_current; }
job_start_test_one() { job_start_test test_one "$1"; }
job_start_test_system() { job_start_test test_system; }

test_worker() {
    DM_TEST_ID="$1"; DM_TEST_ARG="${2:-}"
    case "$DM_TEST_ID" in
        test_all) job_execute_test_all >/dev/null ;;
        test_current) job_execute_test_current >/dev/null ;;
        test_page) job_execute_test_page "$DM_TEST_ARG" >/dev/null ;;
        test_system) job_execute_test_system >/dev/null ;;
        test_one) job_execute_test_one "$DM_TEST_ARG" >/dev/null ;;
        *) exit 1 ;;
    esac
    while [ "$(job_state_value "$JOB_DIR/$DM_TEST_ID/state" status)" = running ]; do
        if ! (job_process_alive "$JOB_DIR/$DM_TEST_ID") >/dev/null 2>&1; then break; fi
        sleep 1
    done
    if [ "$(job_state_value "$JOB_DIR/$DM_TEST_ID/state" status)" = done ]; then
        printf '\n__DONE__ 0\n' >> "$JOB_DIR/$DM_TEST_ID/output"
    else
        printf '\n__DONE__ 1\n' >> "$JOB_DIR/$DM_TEST_ID/output"
    fi
}

job_execute_test_all() {
    _jid="$(new_job_id test_all)"
    printf 'status=running\nstarted=%s\nmode=all\n' "$(date +%s)" > "$JOB_DIR/$_jid/state"
    (
        exec >>"$JOB_DIR/$_jid/output" 2>&1
        trap 'job_write "$_jid" status failed; job_write "$_jid" finished "$(date +%s)"; exit 1' INT TERM
        if load_manager && SILENT_APPLY=1 test_dns_catalog; then
            _final_total="$(wc -l < "$TEST_RESULTS" 2>/dev/null | tr -d ' ')"
            _final_ok="$(grep -c '|OK$' "$TEST_RESULTS" 2>/dev/null || printf 0)"
            case "$_final_total" in ''|*[!0-9]*) _final_total=0;; esac
            case "$_final_ok" in ''|*[!0-9]*) _final_ok=0;; esac
            [ "$_final_ok" -le "$_final_total" ] 2>/dev/null || _final_ok=0
            _final_fail=$((_final_total-_final_ok))
            job_write "$_jid" progress_done "$_final_total"
            job_write "$_jid" progress_total "$_final_total"
            job_write "$_jid" progress_ok "$_final_ok"
            job_write "$_jid" progress_fail "$_final_fail"
            now="$(date +%s)"
            _full_stamp="$(sed -n 's/^timestamp=//p' "$TEST_RESULTS_META" 2>/dev/null | head -n1)"
            case "$_full_stamp" in ''|*[!0-9]*) _full_stamp="$now";; esac
            while IFS='|' read -r _id _rest; do [ -n "$_id" ] && set_check_stamp "$_id" "$_full_stamp"; done < "$TEST_RESULTS"
            job_write "$_jid" status done; job_write "$_jid" result ok; job_write "$_jid" finished "$now"
        else
            job_write "$_jid" status failed; job_write "$_jid" result fail; job_write "$_jid" finished "$(date +%s)"
        fi
    ) &
    _job_pid=$!
    job_record_pid "$_jid" "$_job_pid"
    printf '{"ok":true,"job":'; json_quote "$_jid"; printf '}'
}

job_execute_test_current() {
    _jid="$(new_job_id test_current)"
    printf 'status=running\nstarted=%s\nmode=current\n' "$(date +%s)" > "$JOB_DIR/$_jid/state"
    (
        exec >>"$JOB_DIR/$_jid/output" 2>&1
        if ! load_manager; then
            job_write "$_jid" status failed; job_write "$_jid" result fail; job_write "$_jid" finished "$(date +%s)"; exit 1
        fi
        if ! acquire_test_lock; then
            job_write "$_jid" status failed; job_write "$_jid" result fail; job_write "$_jid" finished "$(date +%s)"; exit 1
        fi

        _ids="$TMP_ROOT/current-dns-ids.$$"
        _results="$TMP_ROOT/current-test-results.$$"
        _merged="$TMP_ROOT/current-merged.$$"
        : > "$_ids"
        : > "$_results"
        rm -f "$TMP_DIR/t."* 2>/dev/null || true

        _total=0
        _done=0
        _fail=0
        for _s in 1 2 3 4 5 6 RU; do
            _id="$(cfg_get "SLOT_$_s" 2>/dev/null || true)"
            [ -n "$_id" ] || continue
            printf "%s\n" "$_id" >> "$_ids"
            _total=$((_total+1))
        done

        if [ "$_total" -eq 0 ]; then
            release_test_lock
            rm -f "$_ids" "$_results" "$_merged"
            job_write "$_jid" status failed
            job_write "$_jid" result fail
            job_write "$_jid" finished "$(date +%s)"
            exit 1
        fi

        # test_one_dns workers share this immutable packet. Create it here
        # before forking, exactly as the full catalog test does.
        q="$TMP_DIR/dns_query.bin"
        if ! printf '\022\064\001\000\000\001\000\000\000\000\000\000\007example\003com\000\000\001\000\001' > "$q" 2>/dev/null; then
            rm -f "$q" "$_ids" "$_results" "$_merged" 2>/dev/null || true
            release_test_lock
            job_write "$_jid" status failed
            job_write "$_jid" result fail
            job_write "$_jid" finished "$(date +%s)"
            job_write "$_jid" error "Не удалось создать общий DNS-тестовый пакет."
            exit 1
        fi

        _batch="${TEST_BATCH:-${TEST_BATCH_DEFAULT:-4}}"
        case "$_batch" in ''|*[!0-9]*) _batch=4;; esac
        [ "$_batch" -ge 1 ] 2>/dev/null || _batch=1
        [ "$_batch" -le 4 ] 2>/dev/null || _batch=4

        _batch_pids=""
        _batch_ids=""
        _batch_n=0
        collect_current_batch() {
            for _wp in $_batch_pids; do
                wait "$_wp" 2>/dev/null || true
            done
            for _cid in $_batch_ids; do
                _rfile="$TMP_DIR/t.$_cid"
                if [ -s "$_rfile" ]; then
                    cat "$_rfile" >> "$_results" 2>/dev/null || true
                    grep -q '|OK$' "$_rfile" 2>/dev/null || _fail=$((_fail+1))
                else
                    printf '%s|%s|%s|-1|TEST_NO_RESULT\n' "$_cid" "$(dns_cat "$_cid" 2>/dev/null || printf unknown)" "$(dns_name "$_cid" 2>/dev/null || printf "%s" "$_cid")" >> "$_results"
                    _fail=$((_fail+1))
                fi
                _done=$((_done+1))
            done
            printf "Проверка выбранных DNS: %s из %s | ошибки %s\n" "$_done" "$_total" "$_fail"
            _batch_pids=""
            _batch_ids=""
            _batch_n=0
        }

        while IFS= read -r _id; do
            [ -n "$_id" ] || continue
            printf "Проверяю DoH: %s\n" "$_id"
            (trap - EXIT; test_one_dns "$_id") &
            _batch_pids="$_batch_pids $!"
            _batch_ids="$_batch_ids $_id"
            _batch_n=$((_batch_n+1))
            if [ "$_batch_n" -ge "$_batch" ]; then
                collect_current_batch
            fi
        done < "$_ids"
        [ -n "$_batch_pids" ] && collect_current_batch

        : > "$_merged"
        if [ -s "$TEST_RESULTS" ]; then
            awk -F"|" -v ids_file="$_ids" 'BEGIN { while ((getline x < ids_file)>0) ids[x]=1 } !($1 in ids) { print }' "$TEST_RESULTS" > "$_merged" 2>/dev/null || true
        fi
        [ -s "$_results" ] && cat "$_results" >> "$_merged"
        mv -f "$_merged" "$TEST_RESULTS" 2>/dev/null || {
            release_test_lock
            rm -f "$_ids" "$_results" "$_merged"
            job_write "$_jid" status failed
            job_write "$_jid" result fail
            job_write "$_jid" finished "$(date +%s)"
            exit 1
        }

        _stamp="$(date +%s)"
        while IFS="|" read -r _id _rest; do
            [ -n "$_id" ] && set_check_stamp "$_id" "$_stamp"
        done < "$_results"

        rm -f "$_ids" "$_results" "$_merged" "$TMP_DIR/t."* "$TMP_DIR/dns_query.bin" 2>/dev/null || true
        release_test_lock

        job_write "$_jid" status done
        if [ "$_fail" -eq 0 ]; then
            job_write "$_jid" result ok
        else
            job_write "$_jid" result fail
        fi
        job_write "$_jid" finished "$_stamp"
    ) &
    _job_pid=$!
    job_record_pid "$_jid" "$_job_pid"
    printf '{"ok":true,"job":'; json_quote "$_jid"; printf '}'
}
job_execute_test_page() {
    _page_ids="$1"
    _jid="$(new_job_id test_page)"
    printf 'status=running\nstarted=%s\nmode=current\n' "$(date +%s)" > "$JOB_DIR/$_jid/state"
    (
        exec >>"$JOB_DIR/$_jid/output" 2>&1
        if ! load_manager; then
            job_write "$_jid" status failed; job_write "$_jid" result fail; job_write "$_jid" finished "$(date +%s)"; exit 1
        fi
        if ! acquire_test_lock; then
            job_write "$_jid" status failed; job_write "$_jid" result fail; job_write "$_jid" finished "$(date +%s)"; exit 1
        fi

        _ids="$TMP_ROOT/current-dns-ids.$$"
        _results="$TMP_ROOT/current-test-results.$$"
        _merged="$TMP_ROOT/current-merged.$$"
        : > "$_ids"
        : > "$_results"
        rm -f "$TMP_DIR/t."* 2>/dev/null || true

        _total=0
        _done=0
        _fail=0
        printf '%s\n' "$_page_ids" | tr ',' '\n' | awk 'NF && !seen[$0]++ {print}' > "$_ids"
        _total=$(wc -l < "$_ids" | tr -d ' ')
        [ "$_total" -le 512 ] || _total=0
        job_write "$_jid" progress_total "$_total"

        if [ "$_total" -eq 0 ]; then
            release_test_lock
            rm -f "$_ids" "$_results" "$_merged"
            job_write "$_jid" status failed
            job_write "$_jid" result fail
            job_write "$_jid" finished "$(date +%s)"
            exit 1
        fi

        # test_one_dns workers share this immutable packet. Create it here
        # before forking, exactly as the full catalog test does.
        q="$TMP_DIR/dns_query.bin"
        if ! printf '\022\064\001\000\000\001\000\000\000\000\000\000\007example\003com\000\000\001\000\001' > "$q" 2>/dev/null; then
            rm -f "$q" "$_ids" "$_results" "$_merged" 2>/dev/null || true
            release_test_lock
            job_write "$_jid" status failed
            job_write "$_jid" result fail
            job_write "$_jid" finished "$(date +%s)"
            job_write "$_jid" error "Не удалось создать общий DNS-тестовый пакет."
            exit 1
        fi

        _batch="${TEST_BATCH:-${TEST_BATCH_DEFAULT:-4}}"
        case "$_batch" in ''|*[!0-9]*) _batch=4;; esac
        [ "$_batch" -ge 1 ] 2>/dev/null || _batch=1
        [ "$_batch" -le 4 ] 2>/dev/null || _batch=4

        _batch_pids=""
        _batch_ids=""
        _batch_n=0
        collect_current_batch() {
            for _wp in $_batch_pids; do
                wait "$_wp" 2>/dev/null || true
            done
            for _cid in $_batch_ids; do
                _rfile="$TMP_DIR/t.$_cid"
                if [ -s "$_rfile" ]; then
                    cat "$_rfile" >> "$_results" 2>/dev/null || true
                    grep -q '|OK$' "$_rfile" 2>/dev/null || _fail=$((_fail+1))
                else
                    printf '%s|%s|%s|-1|TEST_NO_RESULT\n' "$_cid" "$(dns_cat "$_cid" 2>/dev/null || printf unknown)" "$(dns_name "$_cid" 2>/dev/null || printf "%s" "$_cid")" >> "$_results"
                    _fail=$((_fail+1))
                fi
                _done=$((_done+1))
            done
            job_write "$_jid" progress_done "$_done"
            job_write "$_jid" progress_ok "$((_done-_fail))"
            job_write "$_jid" progress_fail "$_fail"
            printf "Проверка выбранных DNS: %s из %s | ошибки %s\n" "$_done" "$_total" "$_fail"
            _batch_pids=""
            _batch_ids=""
            _batch_n=0
        }

        while IFS= read -r _id; do
            [ ! -f "$JOB_DIR/test_page/cancel" ] || break
            [ -n "$_id" ] || continue
            printf "Проверяю DoH: %s\n" "$_id"
            (trap - EXIT; test_one_dns "$_id") &
            _batch_pids="$_batch_pids $!"
            _batch_ids="$_batch_ids $_id"
            _batch_n=$((_batch_n+1))
            if [ "$_batch_n" -ge "$_batch" ]; then
                collect_current_batch
            fi
        done < "$_ids"
        [ -n "$_batch_pids" ] && collect_current_batch

        : > "$_merged"
        if [ -s "$TEST_RESULTS" ]; then
            awk -F"|" -v ids_file="$_results" 'BEGIN { while ((getline x < ids_file)>0) { split(x, fields, "|"); ids[fields[1]]=1 } } !($1 in ids) { print }' "$TEST_RESULTS" > "$_merged" 2>/dev/null || true
        fi
        [ -s "$_results" ] && cat "$_results" >> "$_merged"
        mv -f "$_merged" "$TEST_RESULTS" 2>/dev/null || {
            release_test_lock
            rm -f "$_ids" "$_results" "$_merged"
            job_write "$_jid" status failed
            job_write "$_jid" result fail
            job_write "$_jid" finished "$(date +%s)"
            exit 1
        }

        _stamp="$(date +%s)"
        while IFS="|" read -r _id _rest; do
            [ -n "$_id" ] && set_check_stamp "$_id" "$_stamp"
        done < "$_results"

        rm -f "$_ids" "$_results" "$_merged" "$TMP_DIR/t."* "$TMP_DIR/dns_query.bin" 2>/dev/null || true
        release_test_lock

        [ ! -f "$JOB_DIR/test_page/cancel" ] || [ "$_done" -ge "$_total" ] || job_write "$_jid" cancelled 1
        job_write "$_jid" status done
        job_write "$_jid" result ok
        job_write "$_jid" finished "$_stamp"
    ) &
    _job_pid=$!
    job_record_pid "$_jid" "$_job_pid"
    printf '{"ok":true,"job":'; json_quote "$_jid"; printf '}'
}
job_execute_test_one() {
    # Keep the requested DNS ID separate from helpers such as job_active(),
    # job_prepare() and job_write(), which reuse the global variable _id.
    DNSMGR_SINGLE_TEST_DNS_ID="$1"
    case "$DNSMGR_SINGLE_TEST_DNS_ID" in ''|*[!A-Za-z0-9_-]*) json_error "Неверный ID DNS"; return;; esac
    DNSMGR_SINGLE_TEST_JOB_ID="$(new_job_id test_one)"
    printf 'status=running\nstarted=%s\nmode=one\n' "$(date +%s)" > "$JOB_DIR/$DNSMGR_SINGLE_TEST_JOB_ID/state"
    job_write "$DNSMGR_SINGLE_TEST_JOB_ID" dns_id "$DNSMGR_SINGLE_TEST_DNS_ID"
    (
        exec >>"$JOB_DIR/$DNSMGR_SINGLE_TEST_JOB_ID/output" 2>&1
        if ! load_manager; then
            job_write "$DNSMGR_SINGLE_TEST_JOB_ID" result fail; job_write "$DNSMGR_SINGLE_TEST_JOB_ID" finished "$(date +%s)"; job_write "$DNSMGR_SINGLE_TEST_JOB_ID" status failed; exit 1
        fi
        if ! acquire_test_lock; then
            job_write "$DNSMGR_SINGLE_TEST_JOB_ID" result fail; job_write "$DNSMGR_SINGLE_TEST_JOB_ID" finished "$(date +%s)"; job_write "$DNSMGR_SINGLE_TEST_JOB_ID" status failed; exit 1
        fi
        # A stale browser card can outlive catalog refresh or deletion. Do
        # not try to resolve an empty URL or publish a false network failure.
        if [ -z "$(dns_url "$DNSMGR_SINGLE_TEST_DNS_ID")" ]; then
            job_write "$DNSMGR_SINGLE_TEST_JOB_ID" error "Этого DNS больше нет в каталоге. Обновите список."
            job_write "$DNSMGR_SINGLE_TEST_JOB_ID" result fail
            job_write "$DNSMGR_SINGLE_TEST_JOB_ID" finished "$(date +%s)"
            release_test_lock
            job_write "$DNSMGR_SINGLE_TEST_JOB_ID" status failed
            exit 1
        fi
        # Keep single-DNS checks identical to the full/selected catalog test path.
        printf "Проверяю реальный DoH endpoint: %s.\n" "$DNSMGR_SINGLE_TEST_DNS_ID"
        rm -f "$TMP_DIR/t.$DNSMGR_SINGLE_TEST_DNS_ID" 2>/dev/null || true
        test_one_dns "$DNSMGR_SINGLE_TEST_DNS_ID" || true
        DNSMGR_SINGLE_TEST_RESULT_FILE="$TMP_DIR/t.$DNSMGR_SINGLE_TEST_DNS_ID"
        if [ -s "$DNSMGR_SINGLE_TEST_RESULT_FILE" ]; then
            DNSMGR_SINGLE_TEST_MS="$(awk -F"|" -v id="$DNSMGR_SINGLE_TEST_DNS_ID" '$1==id && NF>=5 {print $4;exit}' "$DNSMGR_SINGLE_TEST_RESULT_FILE" 2>/dev/null || true)"
            DNSMGR_SINGLE_TEST_STATUS="$(awk -F"|" -v id="$DNSMGR_SINGLE_TEST_DNS_ID" '$1==id && NF>=5 {print $5;exit}' "$DNSMGR_SINGLE_TEST_RESULT_FILE" 2>/dev/null || true)"
        else
            DNSMGR_SINGLE_TEST_MS=""
            DNSMGR_SINGLE_TEST_STATUS="TEST_NO_RESULT"
        fi
        if [ -n "$DNSMGR_SINGLE_TEST_STATUS" ] && [ "$DNSMGR_SINGLE_TEST_STATUS" != "TEST_NO_RESULT" ]; then
            job_write "$DNSMGR_SINGLE_TEST_JOB_ID" ping "$DNSMGR_SINGLE_TEST_MS"
            job_write "$DNSMGR_SINGLE_TEST_JOB_ID" dns_status "$DNSMGR_SINGLE_TEST_STATUS"
            if ! commit_single_test_result "$DNSMGR_SINGLE_TEST_DNS_ID" "$DNSMGR_SINGLE_TEST_RESULT_FILE"; then
                job_write "$DNSMGR_SINGLE_TEST_JOB_ID" result fail
                job_write "$DNSMGR_SINGLE_TEST_JOB_ID" finished "$(date +%s)"
                job_write "$DNSMGR_SINGLE_TEST_JOB_ID" error "Не удалось сохранить результат одиночной проверки в общий журнал DNS."
                rm -f "$DNSMGR_SINGLE_TEST_RESULT_FILE" 2>/dev/null || true
                release_test_lock
                job_write "$DNSMGR_SINGLE_TEST_JOB_ID" status failed
                exit 1
            fi
            # Only after the common result was verified do we advance the
            # per-DNS freshness stamp used by LuCI.
            DNSMGR_SINGLE_TEST_STAMP="$(date +%s)"
            set_check_stamp "$DNSMGR_SINGLE_TEST_DNS_ID" "$DNSMGR_SINGLE_TEST_STAMP" || true
            rm -f "$DNSMGR_SINGLE_TEST_RESULT_FILE" 2>/dev/null || true
            release_test_lock
            # Terminal status is the publication barrier for readers of job_status.
            if [ "$DNSMGR_SINGLE_TEST_STATUS" = "OK" ]; then
                job_write "$DNSMGR_SINGLE_TEST_JOB_ID" result ok
            else
                job_write "$DNSMGR_SINGLE_TEST_JOB_ID" result fail
            fi
            job_write "$DNSMGR_SINGLE_TEST_JOB_ID" finished "$DNSMGR_SINGLE_TEST_STAMP"
            job_write "$DNSMGR_SINGLE_TEST_JOB_ID" status done
            exit 0
        fi
        release_test_lock
        job_write "$DNSMGR_SINGLE_TEST_JOB_ID" result fail
        job_write "$DNSMGR_SINGLE_TEST_JOB_ID" finished "$(date +%s)"
        job_write "$DNSMGR_SINGLE_TEST_JOB_ID" status failed
    ) &
    DNSMGR_SINGLE_TEST_PID=$!
    job_record_pid "$DNSMGR_SINGLE_TEST_JOB_ID" "$DNSMGR_SINGLE_TEST_PID"
    printf '{"ok":true,"job":'; json_quote "$DNSMGR_SINGLE_TEST_JOB_ID"; printf '}'
}
recent_job_json() {
    set --
    for _recent_id in profile regional action setting engine update version test_all test_current test_one test_system; do
        [ ! -r "$JOB_DIR/$_recent_id/state" ] || set -- "$@" "$JOB_DIR/$_recent_id/state"
    done
    [ "$#" -gt 0 ] || { json_error "Задача не найдена"; return; }
    _recent_id="$(awk '
        function finish() {
            if ((status == "running" || status == "done" || status == "failed") && (!found || started + 0 > best)) {
                found = 1; best = started + 0; best_id = id
            }
        }
        FNR == 1 { if (NR > 1) finish(); n = split(FILENAME, path, "/"); id = path[n-1]; status = ""; started = "" }
        /^started=/ && started == "" { started = substr($0, 9) }
        /^status=/ { status = substr($0, 8) }
        END { finish(); if (found) print best_id }
    ' "$@")"
    [ -n "$_recent_id" ] || { json_error "Задача не найдена"; return; }
    job_json "$_recent_id"
}
job_json() {
    _jid="$1"; case "$_jid" in ''|*[!A-Za-z0-9_-]*) json_error "Неверный job ID"; return;; esac
    _d="$JOB_DIR/$_jid"; [ -d "$_d" ] || { json_error "Задача не найдена"; return; }
    if [ "$(job_state_value "$_d/state" status)" = running ]; then
        job_process_alive "$_d" >/dev/null 2>&1 || true
    fi
    printf '{"ok":true,"job":'; json_quote "$_jid"
    _job_status="$(sed -n 's/^status=//p' "$_d/state" 2>/dev/null | tail -n1)"
    _job_result="$(sed -n 's/^result=//p' "$_d/state" 2>/dev/null | tail -n1)"
    # New workers finish with a marker; older workers remain compatible.
    if [ -z "$_job_status" ] || [ "$_job_status" = running ]; then
        case "$(tail -n1 "$_d/output" 2>/dev/null)" in
            '__DONE__ 0') _job_status=done; _job_result=ok;;
            '__DONE__ 1') _job_status=failed; _job_result=fail;;
        esac
    fi
    # A DNSCrypt setting is not ready for the next request until procd has
    # reaped its worker, even if the worker has already written its result.
    if [ "$_jid" = setting ] && { [ "$_job_status" = done ] || [ "$_job_status" = failed ]; } &&
       ubus -t 3 call service list '{"name":"dns-manager-dnscrypt-setting"}' 2>/dev/null |
           grep -q '"running"[[:space:]]*:[[:space:]]*true'; then
        _job_status=running
    fi
    printf ',"status":'; json_quote "$_job_status"
    printf ',"result":'; json_quote "$_job_result"
    printf ',"mode":'; json_quote "$(sed -n 's/^mode=//p' "$_d/state" 2>/dev/null | head -n1)"
    printf ',"enabled":'; json_quote "$(sed -n 's/^enabled=//p' "$_d/state" 2>/dev/null | head -n1)"
    printf ',"name":'; json_quote "$(sed -n 's/^name=//p' "$_d/state" 2>/dev/null | tail -n1)"
    printf ',"profile":'; json_quote "$(sed -n 's/^profile=//p' "$_d/state" 2>/dev/null | head -n1)"
    printf ',"dns_id":'; json_quote "$(sed -n 's/^dns_id=//p' "$_d/state" 2>/dev/null | head -n1)"
    printf ',"phase":'; json_quote "$(sed -n 's/^phase=//p' "$_d/state" 2>/dev/null | tail -n1)"
    printf ',"progress_done":'; json_quote "$(sed -n 's/^progress_done=//p' "$_d/state" 2>/dev/null | tail -n1)"
    printf ',"progress_total":'; json_quote "$(sed -n 's/^progress_total=//p' "$_d/state" 2>/dev/null | tail -n1)"
    printf ',"progress_ok":'; json_quote "$(sed -n 's/^progress_ok=//p' "$_d/state" 2>/dev/null | tail -n1)"
    printf ',"progress_fail":'; json_quote "$(sed -n 's/^progress_fail=//p' "$_d/state" 2>/dev/null | tail -n1)"
    printf ',"cancelled":'; json_quote "$(sed -n 's/^cancelled=//p' "$_d/state" 2>/dev/null | tail -n1)"
    _job_mode="$(sed -n 's/^mode=//p' "$_d/state" 2>/dev/null | head -n1)"
    _job_dns_id="$(sed -n 's/^dns_id=//p' "$_d/state" 2>/dev/null | head -n1)"
    if [ "$_job_mode" = "one" ] && [ -n "$_job_dns_id" ]; then
        _jms="$(sed -n 's/^ping=//p' "$_d/state" 2>/dev/null | tail -n1)"
        _jst="$(sed -n 's/^dns_status=//p' "$_d/state" 2>/dev/null | tail -n1)"
        printf ',"ping":'; json_quote "$_jms"
        printf ',"dns_status":'; json_quote "$_jst"
    fi
    printf ',"started":'; json_quote "$(sed -n 's/^started=//p' "$_d/state" 2>/dev/null | head -n1)"
    printf ',"finished":'; json_quote "$(sed -n 's/^finished=//p' "$_d/state" 2>/dev/null | tail -n1)"
    printf ',"error":'; json_quote "$(sed -n 's/^error=//p' "$_d/state" 2>/dev/null | tail -n1)"
    printf ',"output":'; printf '"'; tail -n 80 "$_d/output" 2>/dev/null | sed '/^__DONE__ [01]$/d' | sed 's/\\/\\\\/g; s/"/\\"/g; s/\r/ /g; s/\t/\\t/g' | awk 'NR>1 {printf "\\n"} {printf "%s", $0}'; printf '"'
    printf '}'
}
# Reuse the journal's read ACL without collecting status or manager events on
# every dashboard refresh. Never read query records when logging is disabled.
flow_dnsmasq_rows() {
    # Filter out other daemons before limiting work. Keep client arrivals
    # ahead of their extra records: a large answer must not erase its query.
    logread -e dnsmasq 2>/dev/null | tail -n 1024 | awk '
        function remember(owner) { rows[NR]=substr($0,1,512); owners[NR]=owner }
        {
            for (i=1;i<=NF;i++) if ($i ~ /^dnsmasq(\[[0-9]+\])?:$/) {
                tag=$i; j=i+1; key=""; proto=""
                if ($j=="UDP" || $j=="TCP") { proto=$j; j++ }
                if ($j ~ /^-?[0-9]+$/ && $(j+1) ~ /\/[0-9]+$/) {
                    if ($j ~ /^[1-9][0-9]*$/ && tag ~ /\[/) key=tag SUBSEP proto SUBSEP $j SUBSEP $(j+1)
                    j+=2
                }
                kind=$j; name=tolower($(j+1)); verb=$(j+2); value=$(j+3)
                if (kind ~ /^query\[/ && verb=="from") {
                    addr=tolower(value)
                    if (key!="") { delete devices[key]; delete aliases[key]; delete types[key]; delete current[key] }
                    if (addr!="" && addr !~ /^(127\.|::ffff:127\.)/ && addr!="::1" && addr!="0:0:0:0:0:0:0:1") {
                        if (key!="") { devices[key]=name; types[key]=kind; current[key]=NR }
                        recent[++num]=NR
                        remember(NR)
                    }
                } else if (key!="" && key in devices) {
                    if (devices[key]==name) {
                        if (kind=="forwarded" && verb=="to") remember(current[key])
                        else if (kind ~ /^(cached(-stale)?|config|reply)$/ && verb=="is") {
                            if (value=="<CNAME>") aliases[key]=1
                            remember(current[key])
                        }
                    } else if (key in aliases && verb=="is" && kind ~ /^(cached(-stale)?|reply)$/) {
                        if ((types[key]=="query[A]" && value ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/) ||
                            (types[key]=="query[AAAA]" && value ~ /:/ && value ~ /^[0-9a-fA-F:.]+$/)) remember(current[key])
                    }
                }
                break
            }
        }
        END {
            # Reserve up to half of the 48-line payload for actual queries.
            for (i=num; i>0 && kept<24; i--) { keep[recent[i]]=1; kept++ }
            for (i=NR; i>0 && kept<48; i--) {
                if (!(i in rows) || i in keep) continue
                if (owners[i]==i || owners[i] in keep) { keep[i]=1; kept++ }
            }
            for (i=1; i<=NR; i++) if (i in keep) print rows[i]
        }
    ' | cut -c1-512
}

# Normalize native LTSV with the explicit cache flag. Keep old TSV available
# across an upgrade until existing DNSCrypt settings are reapplied.
dnscrypt_query_normalize() {
    awk -F '\t' '
        $1 ~ /^time:[0-9]+$/ && $2 ~ /^host:/ && $3 ~ /^message:/ &&
        $4 ~ /^type:/ && $5 ~ /^return:/ && $6 ~ /^cached:[01]$/ &&
        $7 ~ /^duration:[0-9]+$/ && $8 ~ /^server:/ {
            stamp=strftime("%Y-%m-%d %H:%M:%S",substr($1,6)+0)
            if (stamp=="") next
            printf "[%s]\t%s\t%s\t%s\t%s\t%sms\t%s\t%s\n", stamp,
                substr($2,6),substr($3,9),substr($4,6),substr($5,8),substr($7,10),substr($8,8),$6
            next
        }
        $1 !~ /^time:/ { print }
    '
}

flow_log_json() {
    local _flow_engine _flow_status=disabled _flow_rows="" _flow_lan="" _flow_dc=0 _flow_lan_on=0 _flow_port=""
    _flow_engine="$(dns_flow_engine)"
    if dns_flow_query_enabled dnsmasq; then
        _flow_lan_on=1
        _flow_lan="$(flow_dnsmasq_rows)"
        _flow_status=enabled
    fi
    if [ "$_flow_engine" = dnscrypt ]; then
        if dns_flow_query_enabled dnscrypt; then
            _flow_dc=1
            _flow_status=enabled
            if [ -r /tmp/dns-manager-dnscrypt-query.log ]; then
                _flow_rows="$(tail -n 8 /tmp/dns-manager-dnscrypt-query.log 2>/dev/null | cut -c1-1024 | dnscrypt_query_normalize)"
            fi
        fi
        if [ "$_flow_lan_on" = 1 ]; then
            # This is the configured proxy listener, not proof of an upstream answer.
            _flow_port="$(awk '/^listen_addresses[[:space:]]*=/ {
                if ($0 ~ /^listen_addresses[[:space:]]*=[[:space:]]*\[\047127\.0\.0\.1:[1-9][0-9]*\047\][[:space:]]*$/) {
                    sub(/^.*127\.0\.0\.1:/,""); sub(/\047.*$/,"")
                    if ($0+0<=65535) print
                }
                exit
            }' /etc/dnscrypt-proxy2/dnscrypt-proxy.toml 2>/dev/null || :)"
        fi
    else
        _flow_rows="$_flow_lan"
    fi
    printf '{"ok":true,"flow_engine":"%s","query_status":"%s","query_log":' "$_flow_engine" "$_flow_status"
    json_quote "$_flow_rows"
    if [ "$_flow_engine" = dnscrypt ]; then
        printf ',"dnscrypt_log_enabled":%s,"dnsmasq_log_enabled":%s,"dnsmasq_log":' "$_flow_dc" "$_flow_lan_on"
        json_quote "$_flow_lan"
        printf ',"dnscrypt_listen_port":'
        json_quote "$_flow_port"
    fi
    printf '}'
}

# Group within each journal first, then merge by the router's local timestamp.
# Keep both rows even if their timestamps, names and types match.
merge_query_log_rows() {
    LC_ALL=C awk '
        BEGIN { split("Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec", m); for (i in m) month[m[i]]=i }
        NF {
            stamp="0000-00-00 00:00:00"
            if ($0 ~ /^\[[0-9][0-9][0-9][0-9]-/) stamp=substr($0,2,19)
            else if ($1 ~ /^[A-Z][a-z][a-z]$/ && $2 in month && $3 ~ /^[0-9]+$/ &&
                     $4 ~ /^[0-9][0-9]:[0-9][0-9]:[0-9][0-9]$/ && $5 ~ /^[0-9][0-9][0-9][0-9]$/)
                stamp=sprintf("%04d-%02d-%02d %s",$5,month[$2],$3,$4)
            else if ($0 ~ /^[0-9][0-9][0-9][0-9]-/) {
                stamp=substr($0,1,19); sub(/T/," ",stamp)
            }
            printf "%s\t%08d\t%s\n",stamp,NR,$0
        }
    ' | LC_ALL=C sort | tail -n "$1" | cut -f3-
}

local_dns_address_awk() {
    cat <<'EOF_DM_ADDRESS_AWK'
          # Normalize IPv6, including compressed and IPv4-mapped notation, without extra tools.
          function ipv4(s, a,i,n,out) {
            n=split(s,a,/[.]/)
            if (n!=4) return ""
            for (i=1;i<=4;i++) {
              if (a[i]!~/^[0-9][0-9]?[0-9]?$/ || a[i]+0>255) return ""
              out=out (i>1?".":"") (a[i]+0)
            }
            return out
          }
          function ip_key(v, pos,value4,part,n,pair,left,right,l,r,i,j,out) {
            if (length(v)>45 || v=="") return ""
            if (index(v,":")==0) {
              value4=ipv4(v)
              return value4==""?"":"4/" value4
            }
            if (v~/[.]/) {
              match(v,/[^:]+$/); pos=RSTART
              if (!pos) return ""
              value4=ipv4(substr(v,pos))
              if (value4=="") return ""
              split(value4,pair,/[.]/)
              v=substr(v,1,pos-1) sprintf("%x:%x",pair[1]*256+pair[2],pair[3]*256+pair[4])
            }
            if (v!~/^[0-9a-f:]+$/) return ""
            pos=index(v,"::")
            if (pos) {
              left=substr(v,1,pos-1); right=substr(v,pos+2)
              if (index(right,"::") || substr(left,length(left),1)==":" || substr(right,1,1)==":") return ""
              l=left==""?0:split(left,part,":")
              r=right==""?0:split(right,pair,":")
              if (l+r>=8) return ""
            } else {
              l=split(v,part,":"); r=0
              if (l!=8) return ""
            }
            out="6/"
            for (i=1;i<=8;i++) {
              j=i-(8-r)
              n=i<=l?part[i]:j>0?pair[j]:"0"
              if (n!~/^[0-9a-f]+$/ || length(n)>4) return ""
              sub(/^0+/,"",n)
              out=out (i>1?":":"") (n==""?"0":n)
            }
            return out
          }

EOF_DM_ADDRESS_AWK
}
local_dns_ip_key() {
    printf '%s\n' "$1" | awk "$(local_dns_address_awk)"' NR==1 {print ip_key(tolower($0))}'
}
local_record_name() {
    printf '%s\n' "$1" | awk '
        NR!=1 {bad=1}
        NR==1 {
            s=tolower($0); sub(/[.]$/,"",s)
            if (s!~/[.]/) s=s ".lan"
            if (length(s)>253 || s!~/[.]lan$/ || s!~/^[a-z0-9.-]+$/) {bad=1; next}
            n=split(s,a,/[.]/)
            for(i=1;i<=n;i++) if (length(a[i])>63 || a[i]!~/^[a-z0-9]([a-z0-9-]*[a-z0-9])?$/) bad=1
        }
        END {if(!bad&&NR==1) print s}
    '
}
local_record_ids() {
    uci -q show dhcp | awk -F= '
      $1 ~ /^dhcp[.]dm_host_[a-f0-9]+_[46]$/ && $2=="domain" ||
      $1 ~ /^dhcp[.]dm_host_[a-f0-9]+_c$/ && $2=="cname" {sub(/^dhcp[.]/,"",$1); if(length($1)==26) print $1}
    '
}
local_record_list_json() {
    local id name address type sep=''
    printf '{"ok":true,"records":['
    for id in $(local_record_ids); do
        [ "$(uci -q get "dhcp.$id.dm_local")" = 1 ] || continue
        case "$id" in
            *_c) type=CNAME; name="$(uci -q get "dhcp.$id.cname")"; address="$(uci -q get "dhcp.$id.target")";;
            *) name="$(uci -q get "dhcp.$id.name")"; address="$(uci -q get "dhcp.$id.ip")"
               case "$id" in *_6) type=AAAA;; *) type=A;; esac;;
        esac
        [ -n "$name" ] && [ -n "$address" ] || continue
        printf '%s{"name":' "$sep"; json_quote "$name"
        if [ "$type" = CNAME ]; then printf ',"target":'; else printf ',"ip":'; fi
        json_quote "$address"
        printf ',"type":'; json_quote "$type"
        printf '}'; sep=,
    done
    printf ']}\n'
}
local_record_alias_target_exists() {
    local name="$1" skip="${2:-}" digest id
    digest="$(printf '%s' "$name" | sha256sum | cut -c1-16)"
    for id in "dm_host_${digest}_4" "dm_host_${digest}_6"; do
        [ "$id" != "$skip" ] && [ "$(uci -q get "dhcp.$id")" = domain ] &&
            [ "$(uci -q get "dhcp.$id.dm_local")" = 1 ] &&
            [ "$(uci -q get "dhcp.$id.name")" = "$name" ] && return 0
    done
    return 1
}
local_record_has_alias() {
    local id
    for id in $(local_record_ids); do
        case "$id" in *_c) ;; *) continue;; esac
        [ "$(uci -q get "dhcp.$id.dm_local")" = 1 ] &&
            [ "$(uci -q get "dhcp.$id.target")" = "$1" ] && return 0
    done
    return 1
}
local_record_existing_conflict() {
    local name="$1" short="${1%.lan}" family="$2"
    [ "$(uci -q get 'system.@system[0].hostname' | tr '[:upper:]' '[:lower:]')" != "$short" ] || return 0
    uci -q show dhcp | awk -v name="$name" -v short="$short" -v family="$family" '
        {
          eq=index($0,"="); if(!eq)next
          key=substr($0,1,eq-1); value=substr($0,eq+1)
          gsub(/\047/,"",value)
          if (key~/^dhcp[.][^.]+$/) types[key]=value
          else if (key~/[.]dm_local$/ && value=="1") {sub(/[.]dm_local$/,"",key); managed[key]=1}
          else if (key~/[.](name|cname)$/) {sub(/[.](name|cname)$/,"",key); labels[key]=value}
        }
        END {
          for (key in labels) {
            if(types[key]!="domain"&&types[key]!="hostrecord"&&types[key]!="host"&&types[key]!="cname")continue
            if(family!="c"&&managed[key]&&key~/^dhcp[.]dm_host_[a-f0-9]+_[46]$/&&types[key]=="domain")continue
            n=split(tolower(labels[key]),a,/[[:space:],]+/)
            for(i=1;i<=n;i++){sub(/[.]$/,"",a[i]);if(a[i]==name||a[i]==short)exit 0}
          }
          exit 1
        }
    ' && return 0
    awk -v name="$name" -v short="$short" '
      {sub(/#.*/,"");for(i=2;i<=NF;i++){x=tolower($i);sub(/[.]$/,"",x);if(x==name||x==short)found=1}}
      END{exit !found}
    ' /etc/hosts 2>/dev/null && return 0
    [ -r /tmp/dhcp.leases ] && awk -v name="$name" -v short="$short" '
      tolower($4)==name||tolower($4)==short{found=1} END{exit !found}
    ' /tmp/dhcp.leases
}
local_record_lookup_matches() {
    local name="$1" key="$2" answers kind
    case "$key" in
        c/*)
            answers="$(dig @127.0.0.1 +short +time=1 +tries=1 "$name" CNAME 2>/dev/null)" || return 2
            printf '%s\n' "$answers" | awk -v want="${key#c/}" '{x=tolower($1);sub(/[.]$/,"",x);if(x==want)found=1} END{exit !found}'
            return $?;;
        6/*) kind=AAAA;; *) kind=A;;
    esac
    if command -v dig >/dev/null 2>&1; then
        answers="$(dig @127.0.0.1 +short +time=1 +tries=1 "$name" "$kind" 2>/dev/null)" || return 2
    else
        answers="$(timeout 2 nslookup "-type=$kind" "$name" 127.0.0.1 2>/dev/null | awk '
          /^Name:/ {record=1}
          record && /^Address([[:space:]]+[0-9]+)?:/ {print $NF}
        ')"
    fi
    printf '%s\n' "$answers" | awk -v want="$key" "$(local_dns_address_awk)"'
        ip_key(tolower($1))==want {found=1} END {exit !found}
    '
}
local_record_change_json() (
    local op="$1" name ip key family id digest before after current tmp set_path config
    local oldip oldname expected target kind confirmed=0 committed=0 locked=0 was_present=0 message='' i lookup_rc
    name="$(local_record_name "$(jget name)")"
    ip="$(jget ip | tr '[:upper:]' '[:lower:]')"
    expected="$(jget expected)"
    [ -n "$name" ] || { json_error 'Укажите короткое имя или имя в зоне .lan.'; return; }
    kind="$(jget type)"
    case "$kind" in
      CNAME)
        target="$(local_record_name "$(jget target)")"
        [ -n "$target" ] && [ "$target" != "$name" ] || { json_error 'Укажите другое локальное имя в зоне .lan.'; return; }
        command -v dig >/dev/null 2>&1 || { json_error 'Для проверки CNAME нужен dig.'; return; }
        family=c; ip="$target"; key="c/$target"
        ;;
      ''|A|AAAA)
        key="$(local_dns_ip_key "$ip")"
        case "$ip" in ''|*[!0-9a-f:.]*) json_error 'Укажите IPv4 или IPv6 без порта.'; return;; esac
        case "$key" in
          4/0.0.0.0|4/255.255.255.255|6/0:0:0:0:0:0:0:0|'') json_error 'Укажите корректный IPv4 или IPv6 устройства.'; return;;
          4/*) family=4;; 6/*) family=6;; *) json_error 'Некорректный адрес.'; return;;
        esac
        ;;
      *) json_error 'Неизвестный тип локальной записи.'; return;;
    esac
    digest="$(printf '%s' "$name" | sha256sum | cut -c1-16)"
    [ "${#digest}" -eq 16 ] || { json_error 'Не удалось создать идентификатор записи.'; return; }
    id="dm_host_${digest}_${family}"
    load_manager || { json_error 'DNS Manager недоступен.'; return; }
    acquire_mutation_lock || { json_error 'Подождите завершения текущей настройки DNS.'; return; }
    locked=1
    config=/etc/config/dhcp
    tmp=''
    cleanup_local_record() {
        trap - EXIT HUP INT TERM
        if [ "$committed" = 1 ] && [ "$confirmed" = 0 ]; then
            current="$(sha256sum "$config" | awk '{print $1}')"
            if [ -n "$after" ] && [ "$current" = "$after" ] && [ -z "$(uci -q changes dhcp)" ] &&
               cp -p "$tmp/dhcp.before" "$config.dm-local.$$" && mv -f "$config.dm-local.$$" "$config"; then
                /etc/init.d/dnsmasq restart >/dev/null 2>&1 || true
                if local_dns_query_ok 53 example.org; then message="$message Прежние настройки восстановлены."; else message="$message Настройки восстановлены, но ответ DNS не подтверждён."; fi
            else
                rm -f "$config.dm-local.$$"
                message="$message Автооткат остановлен: настройки DNS изменились параллельно."
            fi
        fi
        [ "$locked" != 1 ] || release_mutation_lock
        if [ -n "$tmp" ]; then
            rm -f "$tmp/dhcp.before" "$tmp/check.conf" "$tmp/delta/dhcp"
            rmdir "$tmp/delta" "$tmp" 2>/dev/null || true
        fi
        if [ "$confirmed" = 1 ]; then local_record_list_json; else json_error "${message:-Локальная запись не изменена.}"; fi
    }
    trap cleanup_local_record EXIT
    trap 'message="Операция прервана."; exit 1' HUP INT TERM
    [ -z "$(uci -q changes dhcp)" ] || { message='Сначала примените несохранённые сетевые настройки.'; return; }
    [ -f "$config" ] && [ ! -L "$config" ] && local_dns_query_ok 53 example.org ||
        { message='Текущий DNS не прошёл контрольную проверку. Запись не менялась.'; return; }
    if uci -q get "dhcp.$id" >/dev/null; then
        if [ "$family" = c ]; then
            [ "$(uci -q get "dhcp.$id")" = cname ] || { message='Найдена запись, не принадлежащая DNS Manager.'; return; }
            oldname="$(uci -q get "dhcp.$id.cname")"; oldip="$(uci -q get "dhcp.$id.target")"
        else
            [ "$(uci -q get "dhcp.$id")" = domain ] || { message='Найдена запись, не принадлежащая DNS Manager.'; return; }
            oldname="$(uci -q get "dhcp.$id.name")"; oldip="$(uci -q get "dhcp.$id.ip")"
        fi
        [ "$oldname" = "$name" ] && [ "$(uci -q get "dhcp.$id.dm_local")" = 1 ] ||
            { message='Найдена запись, не принадлежащая DNS Manager.'; return; }
        was_present=1
    fi
    if [ "$op" = remove ]; then
        [ "$was_present" = 1 ] && [ "$oldip" = "$ip" ] || { message='Запись уже изменилась. Обновите список.'; return; }
        if [ "$family" != c ] && ! local_record_alias_target_exists "$name" "$id" && local_record_has_alias "$name"; then
            message='У имени есть алиасы. Сначала удалите их или назначьте им другое имя.'; return
        fi
    else
        if [ "$family" = c ] && ! local_record_alias_target_exists "$target"; then
            message='Выберите локальное имя с записью IPv4 или IPv6 в DNS Manager.'; return
        fi
        if [ "$was_present" = 1 ]; then
            [ "$oldip" = "$expected" ] || { message='Запись этого типа уже есть или была изменена. Обновите список.'; return; }
            if [ "$oldip" = "$ip" ]; then confirmed=1; return; fi
        else
            [ -z "$expected" ] || { message='Для смены типа добавьте отдельную запись.'; return; }
            ! local_record_existing_conflict "$name" "$family" || { message='Имя уже используется в настройках роутера или выдано устройству через DHCP.'; return; }
            [ "$(local_record_ids | wc -l)" -lt 64 ] || { message='Достигнут предел: 64 локальные записи.'; return; }
        fi
    fi
    umask 077
    tmp="$(mktemp -d /tmp/dm-local-record.XXXXXX)" || { message='Не удалось создать резервную копию.'; return; }
    mkdir "$tmp/delta" && cp -p "$config" "$tmp/dhcp.before" || { message='Не удалось создать резервную копию.'; return; }
    before="$(sha256sum "$tmp/dhcp.before" | awk '{print $1}')"
    set_path="$tmp/delta"
    if [ "$op" = remove ]; then
        uci -q -P "$set_path" delete "dhcp.$id" || { message='Не удалось подготовить удаление.'; return; }
    elif [ "$family" = c ]; then
        printf 'cname=%s,%s\n' "$name" "$target" > "$tmp/check.conf" &&
        /usr/sbin/dnsmasq --test --conf-file="$tmp/check.conf" >/dev/null 2>&1 ||
            { message='dnsmasq не принял формат алиаса.'; return; }
        uci -q -P "$set_path" set "dhcp.$id=cname" &&
        uci -q -P "$set_path" set "dhcp.$id.cname=$name" &&
        uci -q -P "$set_path" set "dhcp.$id.target=$target" &&
        uci -q -P "$set_path" set "dhcp.$id.dm_local=1" ||
            { message='Не удалось подготовить DNS-алиас.'; return; }
    else
        printf 'host-record=%s,%s\n' "$name" "$ip" > "$tmp/check.conf" &&
        /usr/sbin/dnsmasq --test --conf-file="$tmp/check.conf" >/dev/null 2>&1 ||
            { message='dnsmasq не принял формат записи.'; return; }
        uci -q -P "$set_path" set "dhcp.$id=domain" &&
        uci -q -P "$set_path" set "dhcp.$id.name=$name" &&
        uci -q -P "$set_path" set "dhcp.$id.ip=$ip" &&
        uci -q -P "$set_path" set "dhcp.$id.dm_local=1" ||
            { message='Не удалось подготовить DNS-запись.'; return; }
    fi
    [ -z "$(uci -q changes dhcp)" ] && [ "$(sha256sum "$config" | awk '{print $1}')" = "$before" ] ||
        { message='Настройки роутера изменились. Повторите операцию.'; return; }
    uci -q -p "$set_path" commit dhcp || { message='Не удалось сохранить запись.'; return; }
    committed=1
    after="$(sha256sum "$config" | awk '{print $1}')"
    /etc/init.d/dnsmasq restart >/dev/null 2>&1 || { message='Не удалось перезапустить dnsmasq.'; return; }
    i=0
    while [ "$i" -lt 5 ]; do
        if local_dns_query_ok 53 example.org; then
            if [ "$op" = remove ]; then
                lookup_rc=0
                local_record_lookup_matches "$name" "$key" || lookup_rc=$?
                if ! uci -q get "dhcp.$id" >/dev/null && [ "$lookup_rc" = 1 ]; then confirmed=1; break; fi
            elif local_record_lookup_matches "$name" "$key"; then
                confirmed=1; break
            fi
        fi
        i=$((i+1)); sleep 1
    done
    [ "$confirmed" = 1 ] || message='Не удалось подтвердить применение записи.'
)

log_json() {
    if [ "${3:-}" = flow ]; then flow_log_json; return; fi
    _n="$1"; case "$_n" in ''|*[!0-9]*) _n=80;; esac
    [ "$_n" -gt 300 ] && _n=300
    _query_search="${2:-}"; _query_group="${3:-}"
    local _query_view=default _log_engine _lan_rows="" _crypt_rows="" _lan_on=0 _crypt_on=0 _lan_via_steer=0
    case "${4:-}" in devices|all|events) _query_view="$4";; esac
    _log_engine="$(dns_flow_engine)"
    query_log_format() {
        DNSMGR_LOG_SEARCH="$_query_search" DNSMGR_LOG_GROUP="$_query_group" awk -v engine="$1" -v view="$_query_view" "$(local_dns_address_awk)"'
          BEGIN {
            search=tolower(ENVIRON["DNSMGR_LOG_SEARCH"]); search_ip=ip_key(search)
            grouped=ENVIRON["DNSMGR_LOG_GROUP"]=="1"; FS="\t"
          }
          {
            line=$0; domain=""; kind=""; client=""; result=""
            if (engine=="dnscrypt" && NF>=5) {
              client=$2; domain=$3; kind=$4; result=$5
              if ($8=="cached:1") { result=result ":cache"; sub(/	cached:1$/, "  ·  кэш DNSCrypt",line) }
              if ($8!="cached:1") result=result SUBSEP $7
              if ($8=="cached:0") sub(/	cached:0$/, "",line)
            }
            else if (engine=="dnsmasq") {
              n=split(line,fields,/[[:space:]]+/)
              for (i=1;i<=n;i++) if (fields[i] ~ /^query\[[^]]+\]$/ && i+3<=n && fields[i+2]=="from") {
                kind=fields[i]; domain=fields[i+1]; client=fields[i+3]; break
              }
            }
            if (view=="devices" && (client=="" || tolower(client) ~ /^(127\.|::ffff:127\.)/ ||
                tolower(client)=="::1" || client=="0:0:0:0:0:0:0:1")) next
            if (search_ip!="") {
              if (engine!="dnsmasq" || ip_key(tolower(client))!=search_ip) next
            } else if (search!="" && index(tolower(domain),search)==0) next
            if (!grouped) { print line; next }
            key=(domain=="" ? "unknown:" line : tolower(domain) SUBSEP kind SUBSEP client SUBSEP result)
            count[key]++; last[key]=NR; lines[key]=line; keys[NR]=key
          }
          END { if (grouped) for (i=1;i<=NR;i++) { key=keys[i]; if (key!="" && last[key]==i) print lines[key] (count[key]>1 ? "  ·  запросов: " count[key] : "") } }
        ' | tail -n "$_n"
    }
    _manager_log="$(awk '
        !/^\[[^]]+\] (Автоматическое подтверждение:|Текущая DNS-схема отличается;|Останавливаю текущие экземпляры |Текущие экземпляры https-dns-proxy остановлены|Пересобираю DNS-секции |Удаляется DNS-секция:|Старых DNS-секций удалено:|Конфигурация https-dns-proxy сохранена|Обновляю конфигурацию dnsmasq|Конфигурация dnsmasq обновлена|Включаю одновременный опрос DNS|Запускаю https-dns-proxy с выбранными экземплярами|Перезапускаю dnsmasq|Вывод команды перезапуска dnsmasq:|Перезапуск dnsmasq: udhcpc: (started|broadcasting discover)|Повторно проверяю параметры dnsmasq|Обновляю правила firewall|Firewall обновлён|Выполняю итоговое обнаружение|Итоговое обнаружение завершено|Проверяю dnsmasq, все локальные|Все локальные проверки после применения пройдены)/ {print}
    ' /var/log/dns-manager.log 2>/dev/null | tail -n "$_n" || true)"
    _system_log=""
    if command -v logread >/dev/null 2>&1; then
        _system_log="$(logread -e 'dns-manager:' 2>/dev/null | grep -vE 'dns-manager: Проверка DNS: проверено [0-9]+, проблем: 0\.$' | tail -n "$_n" || true)"
    fi
    _log_text=""
    [ -z "$_manager_log" ] || _log_text="Журнал DNS Manager:
$_manager_log"
    if [ -n "$_system_log" ]; then
        [ -z "$_log_text" ] || _log_text="$_log_text

"
        _log_text="${_log_text}Фоновая проверка и события DNS Manager:
$_system_log"
    fi
    if [ "$(uci -q get dns-manager.global.active_engine 2>/dev/null || :)" != dnscrypt-proxy2 ] && command -v logread >/dev/null 2>&1; then
        _proxy_log="$(logread -e 'https-dns-proxy' 2>/dev/null | tail -n "$_n" || true)"
        if [ -n "$_proxy_log" ]; then
            [ -z "$_log_text" ] || _log_text="$_log_text

"
            _log_text="${_log_text}События HTTPS DNS Proxy:
$_proxy_log"
        fi
    fi
    # dnscrypt-proxy2 stores query details in tmpfs, not in the Manager event log.
    # Never expose an old query file after logging has been disabled or the engine changed.
    _query_log=""
    _query_status=disabled
    _query_engine=dnsmasq
    if [ "$_log_engine" = dnscrypt ] && [ "$_query_view" != devices ] && [ "$_query_view" != events ]; then
        _query_engine=dnscrypt
        if dns_flow_query_enabled dnscrypt; then
            _crypt_on=1
            _query_status=enabled
            if [ -r /tmp/dns-manager-dnscrypt-query.log ]; then
                _crypt_rows="$(tail -n 10000 /tmp/dns-manager-dnscrypt-query.log 2>/dev/null | dnscrypt_query_normalize | query_log_format dnscrypt || true)"
            fi
        fi
    fi
    if [ "$_query_view" != events ] && { [ "$_log_engine" != dnscrypt ] || [ "$_query_view" != default ]; } && dns_flow_query_enabled dnsmasq; then
        _lan_on=1
        _query_status=enabled
        _lan_rows="$(logread -e 'dnsmasq.*query\[' 2>/dev/null | tail -n 10000 | query_log_format dnsmasq || true)"
    fi
    if [ "$_lan_on" = 1 ]; then
        _query_engine=dnsmasq
        _query_log="$_lan_rows"
        if [ "$_crypt_on" = 1 ]; then
            _query_engine=mixed
            _query_log="$(printf '%s\n%s\n' "$_lan_rows" "$_crypt_rows" | merge_query_log_rows "$_n")"
        fi
    elif [ "$_query_engine" = dnscrypt ]; then
        _query_log="$_crypt_rows"
    fi

    # A loopback forwarding hop has no client address to recover.
    # Check the firewall only for an empty, enabled DNSCrypt device view.
    if [ "$_log_engine" = dnscrypt ] && [ "$_lan_on" = 1 ] && [ -z "$_lan_rows" ]; then
        detect_steer_dns_runtime >/dev/null 2>&1 || true
        [ "${STEER_DNS_ACTIVE:-0}" != 1 ] || _lan_via_steer=1
    fi
    printf '{"ok":true'; page_header_json
    printf ',"log":'; json_quote "$_log_text"
    printf ',"query_log":'; json_quote "$_query_log"
    printf ',"query_lan_via_steer":%s' "$_lan_via_steer"
    printf ',"query_engine":'; json_quote "$_query_engine"
    printf ',"log_engine":'; json_quote "$_log_engine"
    printf ',"query_view":'; json_quote "$_query_view"
    printf ',"query_status":'; json_quote "$_query_status"; printf '}'
}

catalog_json() {
    _category="$(jget category)"; _offset="$(jget offset)"; _limit="$(jget limit)"; _only_ok="$(jget only_ok)"
    _protocol=all; _grouped=0; _country=all; _sort=default
    case "$_category" in grouped:*) _grouped=1; _category=${_category#grouped:};; esac
    case "$_category" in
        sort-*:*)
            _sort=${_category%%:*}; _sort=${_sort#sort-}; _category=${_category#*:}
            case "$_sort" in ping|health|up) ;; *) json_error "Неверная сортировка DNS"; return;; esac
            ;;
    esac
    case "$_category" in native:*) _protocol=native; _category=${_category#native:};; doh:*) _protocol=doh; _category=${_category#doh:};; esac
    case "$_category" in country-*:*) _country=${_category#country-}; _country=${_country%%:*}; _category=${_category#*:};; esac
    case "$_country" in all|any|[a-z][a-z]|global|asia) ;; *) json_error "Неверная страна DNS"; return;; esac
    case "$_offset" in ''|*[!0-9]*) _offset=0;; esac; case "$_limit" in ''|*[!0-9]*) _limit=18;; esac; [ "$_limit" -gt 48 ] && _limit=48; [ -n "$_category" ] || _category=all
    case "$_category" in all|bypass|security|privacy|adblock|family|clean|gaming|regional|custom) ;; *) json_error "Неверная категория DNS"; return;; esac
    case "$_only_ok" in 1|0) ;; *) _only_ok=0;; esac
    [ -s "$CATALOG_FILE" ] || [ -s "$CUSTOM_CATALOG_FILE" ] || { json_error "Каталог DNS недоступен"; return; }
    _filtered="$TMP_ROOT/catalog-filtered.$$"; _paged="$TMP_ROOT/catalog-page.$$"; _regions="$TMP_ROOT/catalog-regions.$$"; : > "$_filtered"; : > "$_paged"; : > "$_regions"
    _native_catalog=''
    if [ "$(uci -q get dns-manager.global.active_engine 2>/dev/null)" = dnscrypt-proxy2 ] || [ "$(uci -q get dns-manager.global.active_engine 2>/dev/null)" = dnsproxy ]; then
        _native_catalog="${CATALOG_FILE%/*}/dnscrypt-native-catalog.conf"
        [ -r "$_native_catalog" ] || _native_catalog=/usr/lib/dns-manager-luci/dnscrypt/dns-manager-dnscrypt-catalog.conf
    fi
    for _catalog_source in "$CATALOG_FILE" "$CUSTOM_CATALOG_FILE" "$_native_catalog"; do
        [ -r "$_catalog_source" ] || continue
        while IFS='|' read -r _id _cat _prof _name _url _region _status; do
            case "$_id" in ''|\#*) continue;; esac
            [ "$_id" != official_c682a5209242ecbd51fd17c7078c8708aa10a1344adb2cfb2a0f8549715a8869 ] || continue
            [ "$_category" = all ] || [ "$_cat" = "$_category" ] || continue
            case "$_protocol:$_url" in native:sdns://*|doh:https://*|all:*) ;; *) continue;; esac
            if [ "$_only_ok" = 1 ]; then _r="$(result_for_id "$_id" 2>/dev/null || true)"; _st="$(printf '%s' "$_r" | awk -F'|' 'NF>=5 {print $5;exit}')"; [ "$_st" = OK ] || continue; fi
            printf '%s|%s|%s|%s|%s|%s|%s\n' "$_id" "$_cat" "$_prof" "$_name" "$_url" "$_region" "$_status" >> "$_filtered"
        done < "$_catalog_source"
    done
    if [ "$_grouped" = 1 ]; then
        # Older catalogues store country codes in the displayed name only.
        awk -F'|' -v OFS='|' -v country="$_country" -v regions="$_regions" '
          {region=tolower($6); if ((region=="" || region=="any") && match($4,/\[[A-Z][A-Z]\]$/)) region=tolower(substr($4,RSTART+1,2));
           if(region=="")region="any"; if(region=="uk")region="gb"; $6=region; n=split(region,a,"/"); found=(country=="all");
           for(i=1;i<=n;i++){if(a[i] ~ /^([a-z][a-z]|any|global|asia)$/) print a[i] >> regions; if(a[i]==country)found=1} if(found)print}
        ' "$_filtered" > "$_paged"
        cat "$_paged" > "$_filtered"; : > "$_paged"
    fi
    if [ "$_sort" != default ]; then
        _rank_file="$STATE_DIR/dns-test-results.conf"
        [ -s "$_rank_file" ] || _rank_file="$PERSIST_STATE_DIR/dns-test-results.conf"
        _rank_kind=doh
        if [ -n "$_native_catalog" ]; then
            _rank_kind=crypt
            _rank_file=/dev/null
            _rank_checksum="${RUNTIME_DIR:-/var/run/dns-manager-luci}/dnscrypt-catalog-checksum"
            _rank_cache="${RUNTIME_DIR:-/var/run/dns-manager-luci}/dnscrypt-catalog-latencies.json"
            if [ -r "$_rank_checksum" ] && [ -r "$_rank_cache" ] &&
               [ "$(cat "$_rank_checksum")" = "$(printf '%s\n%s\n%s\n' "$(sha256sum "$CATALOG_FILE" 2>/dev/null || :)" "$(sha256sum "$CUSTOM_CATALOG_FILE" 2>/dev/null || :)" "$(sha256sum "$_native_catalog" 2>/dev/null || :)")" ]; then
                _rank_file="$_rank_cache"
            fi
        fi
        # Rank the complete filtered result before slicing any page. The native
        # cache is a flat map of validated resolver IDs to integer latencies.
        # OpenWrt BusyBox sort has no reliable field keys. Encode one fixed-width
        # lexical key (availability, delay, stable original position) instead.
        LC_ALL=C awk -F'|' -v mode="$_sort" -v kind="$_rank_kind" -v results="$_rank_file" '
          BEGIN {
            if (kind=="crypt") {
              while ((getline line < results)>0) json=json line
              gsub(/[{}[:space:]]/, "", json)
              count=split(json, list, ",")
              for(i=1;i<=count;i++) if(list[i] ~ /^"[A-Za-z0-9_-]+":-?[0-9]+$/) {
                split(list[i], rec, ":"); id=substr(rec[1],2,length(rec[1])-2); ms=rec[2]+0
                state[id]=(ms>=0 ? "OK" : (ms==-1 ? "FAIL" : ""))
                if(ms>=0) delay[id]=ms
              }
            } else {
              while ((getline line < results)>0) {
                count=split(line, rec, "|"); id=rec[1]
                if(count>=5 && !(id in state)) {
                  state[id]=rec[5]
                  if(rec[5]=="OK" && rec[4] ~ /^[0-9]+$/) delay[id]=rec[4]+0
                }
              }
            }
            close(results)
          }
          {
            s=state[$1]
            rank=(s=="OK" ? 0 : (s=="" || s=="RUNNING" || s=="CANCELLED" || s ~ /^INTERNAL_/ ? 2 : 1))
            if(mode=="up" && rank!=0) next
            ms=(mode!="health" && ($1 in delay) && delay[$1]<2147483647 ? delay[$1] : 2147483647)
            if(mode!="health" && rank!=0) rank=2
            printf "%d%010.0f%010d|%s\n", rank,ms,NR,$0
          }
        ' "$_filtered" > "$_paged"
        LC_ALL=C sort "$_paged" | cut -d '|' -f 2- > "$_filtered"
        : > "$_paged"
    fi
    _server_total="$(wc -l < "$_filtered" | tr -d ' ')"
    if [ "$_grouped" = 1 ] && [ "$_sort" = default ]; then
        # Paginate provider cards, so all variants stay together on one page.
        _total=$(awk -F'|' -v start="$_offset" -v limit="$_limit" -v out="$_paged" '
          function family(id, name, url,   n,i,parts,k,label) {
            if (id ~ /^custom_[0-9][0-9][0-9]$/) return ""
            n=split("cloudflare:cloudflare,quad9:quad9,controld:control d,dns4eu:dns4eu,yandex:яндекс,geohide:geohide,adguard:adguard dns,cleanbrowsing:cleanbrowsing,dagami:dagami,opendns:opendns,cryptostorm:cryptostorm,scaleway:scaleway,dnscryptpt:dnscry.pt", parts, ",")
            name=tolower(name)
            for(i=1;i<=n;i++) {split(parts[i],p,":"); k=p[1]; label=p[2]; if(id==k || index(id,k "_")==1 || index(id,"native_" k "_")==1 || (url ~ /^sdns:\/\// && index(name,label)==1)) return k}
            return ""
          }
          {key=family($1,$4,$5); if(key=="")key="id:" $1; if(!(key in seen)){seen[key]=1; order[++count]=key} rows[key]=rows[key] $0 "\n"}
          END {for(i=start+1;i<=count && i<=start+limit;i++) printf "%s", rows[order[i]] > out; print count+0}
        ' "$_filtered")
    else
        _total="$_server_total"
        if [ "$_sort" != default ] && [ "$_offset" -ge "$_total" ] && [ "$_limit" -gt 0 ]; then
            if [ "$_total" -gt 0 ]; then _offset=$(((_total-1)/_limit*_limit)); else _offset=0; fi
        fi
        [ "$_total" -gt "$_offset" ] && sed -n "$((_offset+1)),$((_offset+_limit))p" "$_filtered" > "$_paged" 2>/dev/null || true
    fi
    printf '{"ok":true,"regions":['; _first_region=1
    for _region_item in $(sort -u "$_regions"); do [ "$_first_region" = 1 ] || printf ','; _first_region=0; json_quote "$_region_item"; done
    _catalog_max_age="$(load_manager >/dev/null 2>&1 && test_results_max_age_for_category "$_category")"; _catalog_now="$(date +%s)"
    printf '],"version":'; json_quote "$(catalog_version)"; printf ',"category":'; json_quote "$_category"; printf ',"server_time":'; json_quote "$_catalog_now"; printf ',"result_max_age":'; json_quote "$_catalog_max_age"; printf ',"offset":%s,"limit":%s,"total":%s,"server_total":%s,"servers":[' "$_offset" "$_limit" "$_total" "$_server_total"
    if [ "$_grouped" = 1 ] && [ -n "$_native_catalog" ]; then
        # A grouped page can contain hundreds of variants. Encode the page in
        # one awk process instead of starting sed and awk for every field.
        awk -F'|' '
          function quote(s,  i,c,out) {
            out="\""
            for (i=1; i<=length(s); i++) {
              c=substr(s,i,1)
              if (c=="\\" || c=="\"") out=out "\\" c
              else if (c=="\t") out=out "\\t"
              else if (c=="\r") out=out " "
              else out=out c
            }
            return out "\""
          }
          $1 != "" {
            if (first++) printf ","
            printf "{\"id\":%s,\"category\":%s,\"name\":%s,\"url\":%s,\"region\":%s,\"catalog_status\":%s,\"ping\":\"\",\"status\":\"\",\"last_check\":\"\"}", quote($1),quote($2),quote($4),quote($5),quote($6),quote($7)
          }
        ' "$_paged"
    else
    _results="$STATE_DIR/dns-test-results.conf"
    [ -s "$_results" ] || _results="$PERSIST_STATE_DIR/dns-test-results.conf"
    _meta="$STATE_DIR/dns-test-results.meta"
    [ -r "$_meta" ] || _meta="$PERSIST_STATE_DIR/dns-test-results.meta"
    awk -F'|' -v results="$_results" -v meta="$_meta" -v checks="$CHECK_DIR" '
      function quote(s, i,c,out) {
        out="\""
        for (i=1; i<=length(s); i++) {
          c=substr(s,i,1)
          if (c=="\\" || c=="\"") out=out "\\" c
          else if (c=="\t") out=out "\\t"
          else if (c=="\r") out=out " "
          else out=out c
        }
        return out "\""
      }
      BEGIN {
        while ((getline line < results)>0) {
          n=split(line, fields, "|"); id=fields[1]
          if (!(id in found)) { found[id]=1; if(n>=5){ping[id]=fields[4]; status[id]=fields[5]} }
        }
        close(results)
        while ((getline line < meta)>0) if (index(line,"timestamp=")==1) { ts=substr(line,11); break }
        close(meta); if (ts !~ /^[0-9]+$/) ts=""
      }
      $1 != "" {
        last=""; check=""; file=checks "/" $1
        if ($1 in found) {
          if ((getline check < file)<=0 || check !~ /^[0-9]+$/) check=""
          close(file)
          if (check!="" && ts!="") last=(ts+0>check+0 ? ts : check)
          else last=(check!="" ? check : ts)
        }
        if (first++) printf ","
        printf "{\"id\":%s,\"category\":%s,\"name\":%s,\"url\":%s,\"region\":%s,\"catalog_status\":%s,\"ping\":%s,\"status\":%s,\"last_check\":%s}", quote($1),quote($2),quote($4),quote($5),quote($6),quote($7),quote(ping[$1]),quote(status[$1]),quote(last)
      }
    ' "$_paged"
    fi
    printf ']}'; rm -f "$_filtered" "$_paged" "$_regions" 2>/dev/null || true
}

device_dns_slot_id() {
    case "$1" in
        1) printf '%s' "${SLOT_1:-}" ;; 2) printf '%s' "${SLOT_2:-}" ;;
        3) printf '%s' "${SLOT_3:-}" ;; 4) printf '%s' "${SLOT_4:-}" ;;
        5) printf '%s' "${SLOT_5:-}" ;; 6) printf '%s' "${SLOT_6:-}" ;;
        *) return 1 ;;
    esac
}
device_dns_slot_port() {
    case "$1" in
        1) printf '%s' "${PORT_1:-}" ;; 2) printf '%s' "${PORT_2:-}" ;;
        3) printf '%s' "${PORT_3:-}" ;; 4) printf '%s' "${PORT_4:-}" ;;
        5) printf '%s' "${PORT_5:-}" ;; 6) printf '%s' "${PORT_6:-}" ;;
        *) return 1 ;;
    esac
}

set_device_dns_json() {
    DMD_RPC_MAC="$(printf '%s' "${1:-}" | tr 'A-F' 'a-f')"
    DMD_RPC_RAW_SLOTS="${2:-}"
    if [ -n "$DMD_RPC_RAW_SLOTS" ]; then
        printf '%s' "$DMD_RPC_RAW_SLOTS" | awk '
            { gsub(/[[:space:]]/, ""); if ($0 !~ /^[1-6](,[1-6])*$/) bad=1 }
            END { exit bad ? 1 : 0 }
        ' || { json_error "Список DNS должен содержать номера слотов 1–6 через запятую"; return; }
    fi
    printf '%s\n' "$DMD_RPC_MAC" | awk '
        /^[[:xdigit:]][[:xdigit:]]:[[:xdigit:]][[:xdigit:]]:[[:xdigit:]][[:xdigit:]]:[[:xdigit:]][[:xdigit:]]:[[:xdigit:]][[:xdigit:]]:[[:xdigit:]][[:xdigit:]]$/ { ok=1 }
        END { exit ok ? 0 : 1 }
    ' || { json_error "Неверный MAC-адрес устройства"; return; }

    DMD_RPC_SLOTS=""
    for DMD_RPC_SLOT in $(printf '%s' "$DMD_RPC_RAW_SLOTS" | tr ',' ' '); do
        case "$DMD_RPC_SLOT" in 1|2|3|4|5|6) ;; *) json_error "Выберите DNS 1–6"; return ;; esac
        case " $DMD_RPC_SLOTS " in
            *" $DMD_RPC_SLOT "*) ;;
            *) DMD_RPC_SLOTS="${DMD_RPC_SLOTS:+$DMD_RPC_SLOTS }$DMD_RPC_SLOT" ;;
        esac
    done
    if [ -n "$DMD_RPC_SLOTS" ]; then
        DMD_RPC_SLOTS="$(printf '%s\n' $DMD_RPC_SLOTS | sort -n -u | tr '\n' ',' | sed 's/,$//')"
    fi

    load_manager || { json_error "DNS Manager недоступен"; return; }
    for DMD_RPC_SLOT in $(printf '%s' "$DMD_RPC_SLOTS" | tr ',' ' '); do
        DMD_RPC_ID="$(device_dns_slot_id "$DMD_RPC_SLOT" 2>/dev/null || true)"
        DMD_RPC_PORT="$(device_dns_slot_port "$DMD_RPC_SLOT" 2>/dev/null || true)"
        [ -n "$DMD_RPC_ID" ] && [ -n "$DMD_RPC_PORT" ] || {
            json_error "Сначала назначьте DNS в выбранный слот: DNS $DMD_RPC_SLOT"
            return
        }
        listener_port_exists "$DMD_RPC_PORT" || {
            json_error "Выбранный DNS $DMD_RPC_SLOT сейчас не слушает порт $DMD_RPC_PORT. Проверьте DoH и повторите."
            return
        }
    done

    acquire_mutation_lock || { json_error "Другая операция DNS Manager уже выполняется"; return; }
    load_manager || {
        release_mutation_lock
        json_error "Не удалось перечитать выбранные DNS"
        return
    }
    for DMD_RPC_SLOT in $(printf '%s' "$DMD_RPC_SLOTS" | tr ',' ' '); do
        DMD_RPC_ID="$(device_dns_slot_id "$DMD_RPC_SLOT" 2>/dev/null || true)"
        DMD_RPC_PORT="$(device_dns_slot_port "$DMD_RPC_SLOT" 2>/dev/null || true)"
        [ -n "$DMD_RPC_ID" ] && [ -n "$DMD_RPC_PORT" ] && listener_port_exists "$DMD_RPC_PORT" || {
            release_mutation_lock
            json_error "Слот DNS $DMD_RPC_SLOT изменился или его DoH не слушает порт. Обновите страницу и повторите."
            return
        }
    done

    DMD_RPC_FILE="/etc/dns-manager/config/device-dns.conf"
    mkdir -p "$(dirname "$DMD_RPC_FILE")" || {
        release_mutation_lock
        json_error "Не удалось создать каталог привязок"
        return
    }
    DMD_RPC_TMP="$(mktemp "$DMD_RPC_FILE.tmp.XXXXXX" 2>/dev/null)" || { release_mutation_lock; json_error "Не удалось создать временный файл привязок"; return; }
    DMD_RPC_BACKUP="$(mktemp "$DMD_RPC_FILE.backup.XXXXXX" 2>/dev/null)" || { rm -f "$DMD_RPC_TMP"; release_mutation_lock; json_error "Не удалось создать резервную копию привязок"; return; }
    DMD_RPC_HAD_FILE=0
    if [ -f "$DMD_RPC_FILE" ]; then
        DMD_RPC_HAD_FILE=1
        cp -p "$DMD_RPC_FILE" "$DMD_RPC_BACKUP" || {
            rm -f "$DMD_RPC_TMP" "$DMD_RPC_BACKUP"
            release_mutation_lock
            json_error "Не удалось сохранить прежние привязки"
            return
        }
    else
        : > "$DMD_RPC_BACKUP"
    fi
    : > "$DMD_RPC_TMP" || {
        rm -f "$DMD_RPC_BACKUP"
        release_mutation_lock
        json_error "Не удалось подготовить файл привязок"
        return
    }
    if [ -r "$DMD_RPC_FILE" ]; then
        awk -F '|' -v mac="$DMD_RPC_MAC" '$1 != mac {print}' "$DMD_RPC_FILE" > "$DMD_RPC_TMP" || {
            rm -f "$DMD_RPC_TMP" "$DMD_RPC_BACKUP"
            release_mutation_lock
            json_error "Не удалось прочитать прежние привязки"
            return
        }
    fi
    if [ -n "$DMD_RPC_SLOTS" ]; then
        printf '%s|%s\n' "$DMD_RPC_MAC" "$DMD_RPC_SLOTS" >> "$DMD_RPC_TMP"
    fi
    if ! sort "$DMD_RPC_TMP" > "${DMD_RPC_TMP}.sorted" || ! mv -f "${DMD_RPC_TMP}.sorted" "$DMD_RPC_TMP"; then
        rm -f "$DMD_RPC_TMP" "${DMD_RPC_TMP}.sorted" "$DMD_RPC_BACKUP"
        release_mutation_lock
        json_error "Не удалось отсортировать привязки"
        return
    fi
    chmod 0600 "$DMD_RPC_TMP" 2>/dev/null || true
    mv -f "$DMD_RPC_TMP" "$DMD_RPC_FILE" || {
        rm -f "$DMD_RPC_TMP" "$DMD_RPC_BACKUP"
        release_mutation_lock
        json_error "Не удалось сохранить привязку"
        return
    }

    if [ ! -x /etc/init.d/dns-manager-device-dns ] || ! /etc/init.d/dns-manager-device-dns restart >/dev/null 2>&1; then
        if [ "$DMD_RPC_HAD_FILE" = 1 ]; then
            mv -f "$DMD_RPC_BACKUP" "$DMD_RPC_FILE" 2>/dev/null || true
        else
            rm -f "$DMD_RPC_FILE" "$DMD_RPC_BACKUP" 2>/dev/null || true
        fi
        [ ! -x /etc/init.d/dns-manager-device-dns ] || /etc/init.d/dns-manager-device-dns restart >/dev/null 2>&1 || true
        release_mutation_lock
        json_error "Привязку не удалось применить. Устройство оставлено на обычном DNS-маршруте."
        return
    fi
    rm -f "$DMD_RPC_BACKUP"
    release_mutation_lock
    json_ok
}

uninstall_status_json() {
    _un_result="/var/run/dns-manager-uninstall/result"
    if [ -r "$_un_result" ]; then
        _un_code="$(cat "$_un_result" 2>/dev/null)"
        case "$_un_code" in 0) _un_state=done ;; *) _un_state=failed ;; esac
    else
        _un_state=running
    fi
    printf '{"ok":true,"status":'
    json_quote "$_un_state"
    printf ',"output":'
    json_quote "$(tail -n 30 /var/run/dns-manager-uninstall/output 2>/dev/null | tr '\n' ' ' || true)"
    printf ',"phase":'
    json_quote "$(cat /var/run/dns-manager-uninstall/phase 2>/dev/null || true)"
    printf '}'
}

uninstall_start_json() {
    [ -x "$MANAGER" ] || { json_error "DNS Manager недоступен"; return; }
    if ubus call service list '{"name":"dns-manager-uninstall"}' 2>/dev/null | grep -qE '"running"[[:space:]]*:[[:space:]]*true'; then
        json_error "Удаление уже выполняется"
        return
    fi
    _un_dir="/var/run/dns-manager-uninstall"
    [ ! -L "$_un_dir" ] || { json_error "Недопустимый каталог удаления"; return; }
    mkdir -p "$_un_dir" && chmod 0700 "$_un_dir" || { json_error "Не удалось подготовить удаление"; return; }
    rm -f "$_un_dir/result" "$_un_dir/output" "$_un_dir/phase" || { json_error "Не удалось подготовить журнал удаления"; return; }
    _un_web_dir="$(mktemp -d /www/dns-manager-uninstall.XXXXXX)" || { json_error "Не удалось подготовить отображение результата удаления"; return; }
    if ! chmod 0755 "$_un_web_dir" || ! printf '%s\n' '{"status":"running"}' > "$_un_web_dir/status.json" || ! chmod 0644 "$_un_web_dir/status.json"; then
        rm -f "$_un_web_dir/status.json"; rmdir "$_un_web_dir" 2>/dev/null
        json_error "Не удалось подготовить отображение результата удаления"
        return
    fi
    # The worker is a separate procd service so it survives rpcd reload while
    # its own LuCI plugin is being removed. No user input enters the command.
    _un_command='sleep 2; if sh /usr/lib/dns-manager-luci/backend.sh hdp_query_cleanup > /var/run/dns-manager-uninstall/output 2>&1; then DNS_MANAGER_UNINSTALL_PROGRESS=1 SILENT_APPLY=1 /usr/bin/dns-manager --uninstall >> /var/run/dns-manager-uninstall/output 2>&1; rc=$?; else echo "Не удалось восстановить настройку журнала dnsmasq." >> /var/run/dns-manager-uninstall/output; rc=1; fi; echo "$rc" > /var/run/dns-manager-uninstall/result; if [ "$rc" = 0 ]; then printf "%s\\n" "{\"status\":\"done\"}" > "$1/status.json"; else printf "%s\\n" "{\"status\":\"failed\"}" > "$1/status.json"; fi; sleep 120; rm -f "$1/status.json"; rmdir "$1" 2>/dev/null; ubus call service delete "{\"name\":\"dns-manager-uninstall\"}" >/dev/null 2>&1'
    _un_request="$(printf '%s' '{"name":"dns-manager-uninstall","instances":{"main":{"command":["/bin/sh","-c",'; json_quote "$_un_command"; printf '%s' ',"dns-manager-uninstall",'; json_quote "$_un_web_dir"; printf '%s' ']}}}')"
    if ! ubus call service set "$_un_request" >/dev/null 2>&1; then
        rm -f "$_un_web_dir/status.json"; rmdir "$_un_web_dir" 2>/dev/null
        json_error "Не удалось запустить удаление"
        return
    fi
    printf '{"ok":true,"status_url":'
    json_quote "/${_un_web_dir##*/}/status.json"
    printf '}'
}

apply_live_setting() {
    local _als_name _als_value _als_rc _als_package
    _als_name="$1"; _als_value="$2"; _als_rc=0
    LIVE_SETTING_ERROR=''
    acquire_mutation_lock || return 1
    case "$_als_name" in force|encrypted_dns)
        for _als_package in firewall https-dns-proxy dhcp; do
            if [ -n "$(uci -q changes "$_als_package" 2>/dev/null || true)" ]; then
                LIVE_SETTING_ERROR="Есть несохранённые изменения UCI: $_als_package. Сначала примените или отмените их."
                release_mutation_lock
                return 1
            fi
        done
        ;;
    esac
    if ! load_config >/dev/null 2>&1; then
        release_mutation_lock
        return 1
    fi
    case "$_als_name" in
        force)
            if [ "$_als_value" = 0 ] && [ "${FORCE_DOH:-0}" != 1 ]; then release_mutation_lock; return 0; fi
            FORCE_DOH="$_als_value" ;;
        encrypted_dns) BLOCK_EXTERNAL_DNS="$_als_value" ;;
        browser_dns) set_browser_dns_hint "$_als_value" || _als_rc=$?; release_mutation_lock; return "$_als_rc" ;;
        *) release_mutation_lock; return 1 ;;
    esac
    SILENT_APPLY=1 _apply_extras_now_impl "$_als_name" >/dev/null 2>&1 || _als_rc=$?
    release_mutation_lock
    return "$_als_rc"
}

hdp_query_setting() (
    _want="$1"
    _key='dhcp.@dnsmasq[0].logqueries'
    _current="$(uci -q get "$_key" 2>/dev/null || :)"
    _saved="$(uci -q get dns-manager.global.hdp_query_previous 2>/dev/null || :)"
    _active="$(uci -q get dns-manager.global.hdp_query_log 2>/dev/null || :)"
    [ "$_want" != 0 ] || [ "$_active" = 1 ] || [ -n "$_saved" ] || return 0
    [ -z "$(uci -q changes dhcp 2>/dev/null)$(uci -q changes dns-manager 2>/dev/null)" ] || return 1
    _uci_config="${DNS_MANAGER_QUERY_UCI_CONFIG:-/etc/config/dns-manager}"
    [ -e "$_uci_config" ] || (umask 077; : > "$_uci_config") || return 1
    uci -q get dns-manager.global >/dev/null 2>&1 || uci set dns-manager.global=manager || return 1
    if [ "$_want" = 1 ]; then
        if [ "$_current" != 1 ]; then
            case "$_current" in '') _previous=absent;; 0) _previous=0;; *) return 1;; esac
            [ -n "$_saved" ] || _saved="$_previous"
            uci set "dns-manager.global.hdp_query_previous=$_saved" && uci commit dns-manager || return 1
            uci set "$_key=1" && uci commit dhcp || return 1
            if ! /etc/init.d/dnsmasq reload >/dev/null 2>&1; then
                if [ "$_previous" = absent ]; then uci -q delete "$_key"; else uci set "$_key=$_previous"; fi
                uci commit dhcp; /etc/init.d/dnsmasq reload >/dev/null 2>&1 || :
                return 1
            fi
        fi
        if ! uci set dns-manager.global.hdp_query_log=1 || ! uci commit dns-manager; then
            if [ "$_current" != 1 ]; then
                if [ "$_current" = 0 ]; then uci set "$_key=0"; else uci -q delete "$_key"; fi
                uci commit dhcp; /etc/init.d/dnsmasq reload >/dev/null 2>&1 || :
            fi
            return 1
        fi
    else
        if [ "$_current" = 1 ] && { [ "$_active" = 1 ] || [ -n "$_saved" ]; }; then
            case "$_saved" in
                absent) uci -q delete "$_key" || return 1;;
                0) uci set "$_key=0" || return 1;;
                *) _saved='';;
            esac
            if [ -n "$_saved" ]; then
                uci commit dhcp || return 1
                if ! /etc/init.d/dnsmasq reload >/dev/null 2>&1; then
                    uci set "$_key=1"; uci commit dhcp; /etc/init.d/dnsmasq reload >/dev/null 2>&1 || :
                    return 1
                fi
            fi
        fi
        uci -q delete dns-manager.global.hdp_query_log || :
        uci -q delete dns-manager.global.hdp_query_previous || :
        uci commit dns-manager || return 1
    fi
)

# Internal CLI only: the DNSCrypt settings worker must be our live parent and
# already own the shared mutation lock. Never expose this as an RPC method.
query_setting_locked() {
    local caller="$1" action="$2" parent flag native owner key prior
    parent="$(awk '/^PPid:/ { print $2; exit }' "/proc/$$/status")"
    [ -n "$parent" ] && [ "$parent" = "$caller" ] || return 1
    load_manager >/dev/null 2>&1 || return 1
    [ "$(cat "$MUTATION_LOCK_DIR/pid" 2>/dev/null)" = "$caller" ] || return 1
    case "$action" in
        0|1) hdp_query_setting "$action"; return;;
        restore) flag="$3"; native="$4"; owner="$5";;
        *) return 1;;
    esac
    case "$flag" in ''|0|1) ;; *) return 1;; esac
    case "$native" in ''|0|1) ;; *) return 1;; esac
    case "$owner" in ''|0|absent) ;; *) return 1;; esac
    key='dhcp.@dnsmasq[0].logqueries'
    prior="$(uci -q get "$key" 2>/dev/null || :)"
    query_restore_value "$key" "$native" &&
        query_restore_value dns-manager.global.hdp_query_log "$flag" &&
        query_restore_value dns-manager.global.hdp_query_previous "$owner" || return 1
    uci commit dhcp && uci commit dns-manager || return 1
    [ "$prior" = "$native" ] || /etc/init.d/dnsmasq reload >/dev/null 2>&1
}
query_restore_value() {
    if [ -n "$2" ]; then uci set "$1=$2"
    elif uci -q get "$1" >/dev/null 2>&1; then uci -q delete "$1"
    fi
}


run_action() {
    _profile="$(jget profile)"
    if [ "${DNSMGR_ACTION_WORKER:-0}" != 1 ]; then
        case "${RPC_METHOD:-}" in set_slot|set_slot_domains|set_dns_query_mode|set_slot_order|set_device_dns|set_cache|reset_dns|set_ntp|set_bootstrap|add_custom_dns|delete_custom_dns|set_watchdog_setting|set_watchdog_settings|set_test_age) job_start_action "$RPC_METHOD"; return;; esac
    fi
    case "${RPC_METHOD:-}" in
        set_bootstrap)
            DNSMGR_BOOTSTRAP_MODE="$(jget mode)"; DNSMGR_BOOTSTRAP_INPUT="$(jget addresses)"
            DNSMGR_BOOTSTRAP_IDS="$(jget preset_ids)"; DNSMGR_BOOTSTRAP_EXTRA="$(jget extra_addresses)"
            case "$DNSMGR_BOOTSTRAP_MODE" in
                default) DNSMGR_BOOTSTRAP_INPUT=''; DNSMGR_BOOTSTRAP_IDS=''; DNSMGR_BOOTSTRAP_EXTRA='' ;;
                cloudflare) DNSMGR_BOOTSTRAP_IDS=cloudflare; DNSMGR_BOOTSTRAP_EXTRA=''; DNSMGR_BOOTSTRAP_INPUT='1.1.1.1,1.0.0.1,2606:4700:4700::1111,2606:4700:4700::1001' ;;
                google) DNSMGR_BOOTSTRAP_IDS=google; DNSMGR_BOOTSTRAP_EXTRA=''; DNSMGR_BOOTSTRAP_INPUT='8.8.8.8,8.8.4.4,2001:4860:4860::8888,2001:4860:4860::8844' ;;
                quad9) DNSMGR_BOOTSTRAP_IDS=quad9; DNSMGR_BOOTSTRAP_EXTRA=''; DNSMGR_BOOTSTRAP_INPUT='9.9.9.9,149.112.112.112,2620:fe::fe,2620:fe::9' ;;
                custom) [ -n "$DNSMGR_BOOTSTRAP_INPUT" ] || { json_error 'Введите IP-адреса bootstrap DNS'; return; } ;;
                *) json_error 'Неверный набор bootstrap DNS'; return ;;
            esac
            load_manager || { json_error 'DNS Manager недоступен'; return; }
            type bootstrap_metadata_supported >/dev/null 2>&1 || { json_error 'Обновите backend DNS Manager для сохранения выбранных наборов'; return; }
            acquire_mutation_lock || { json_error 'Другая операция DNS Manager уже выполняется'; return; }
            load_config >/dev/null 2>&1 || { release_mutation_lock; json_error 'Не удалось загрузить настройки'; return; }
            if bootstrap_apply_selection "$DNSMGR_BOOTSTRAP_INPUT" "$DNSMGR_BOOTSTRAP_IDS" "$DNSMGR_BOOTSTRAP_EXTRA" >/dev/null 2>&1; then
                release_mutation_lock; json_ok
            else
                DNSMGR_BOOTSTRAP_ERROR="${BOOTSTRAP_ERROR:-Не удалось применить bootstrap DNS}"
                release_mutation_lock; json_error "$DNSMGR_BOOTSTRAP_ERROR"
            fi
            ;;
        add_custom_dns)
            add_custom_dns_json
            ;;
        delete_custom_dns)
            delete_custom_dns_json
            ;;
        set_cache)
            CACHE_REQUEST_TOTAL="$(jget total)"; CACHE_REQUEST_TTL="$(jget ttl)"
            for CACHE_N in "$CACHE_REQUEST_TOTAL" "$CACHE_REQUEST_TTL"; do
                case "$CACHE_N" in ''|*[!0-9]*|0[0-9]*) json_error 'Введите целые значения кэша и TTL'; return;; esac
                [ "${#CACHE_N}" -le 5 ] || { json_error 'Значение слишком велико'; return; }
            done
            [ "$CACHE_REQUEST_TOTAL" -le 10000 ] && [ "$CACHE_REQUEST_TTL" -le 3600 ] || { json_error 'Кэш: 0–10000 записей, TTL: 0–3600 секунд'; return; }
            load_manager || { json_error 'DNS Manager недоступен'; return; }
            type dns_cache_total_supported >/dev/null 2>&1 || { json_error 'Для настройки кэша обновите backend DNS Manager из тестовой ветки'; return; }
            acquire_mutation_lock || { json_error 'Другая операция DNS Manager уже выполняется'; return; }
            CACHE_GUARD=/usr/lib/dns-manager-luci/cache/uci-read-guard.sh
            CACHE_TX=/usr/lib/dns-manager-luci/cache/cache-transaction.sh
            if ! sh "$CACHE_GUARD" dhcp /bin/true >/dev/null 2>&1; then
                release_mutation_lock; json_error 'Есть несохранённые изменения DHCP. Завершите их применение и повторите.'; return
            fi
            CACHE_FILE=/etc/dns-manager/config/cache.conf
            mkdir -p /etc/dns-manager/config || { release_mutation_lock; json_error 'Не удалось создать каталог настроек'; return; }
            CACHE_TMP="$(mktemp "$CACHE_FILE.tmp.XXXXXX")" || { release_mutation_lock; json_error 'Не удалось подготовить настройки'; return; }
            CACHE_BACK="$(mktemp "$CACHE_FILE.backup.XXXXXX")" || { rm -f "$CACHE_TMP"; release_mutation_lock; json_error 'Не удалось сохранить прежние настройки'; return; }
            CACHE_HAD=0
            if [ -f "$CACHE_FILE" ]; then CACHE_HAD=1; cp -p "$CACHE_FILE" "$CACHE_BACK" || { rm -f "$CACHE_TMP" "$CACHE_BACK"; release_mutation_lock; json_error 'Не удалось сохранить прежние настройки'; return; }; fi
            printf 'total=%s\nttl=%s\n' "$CACHE_REQUEST_TOTAL" "$CACHE_REQUEST_TTL" > "$CACHE_TMP"
            chmod 0600 "$CACHE_TMP" && mv -f "$CACHE_TMP" "$CACHE_FILE" || { rm -f "$CACHE_TMP" "$CACHE_BACK"; release_mutation_lock; json_error 'Не удалось записать настройки'; return; }
            if ! CACHE_OUTPUT="$(sh "$CACHE_TX" '@dnsmasq[0]' "$CACHE_REQUEST_TOTAL" "$CACHE_REQUEST_TTL" "$CACHE_GUARD" /etc/init.d/dnsmasq restart 2>&1)"; then
                if [ "$CACHE_HAD" = 1 ]; then mv -f "$CACHE_BACK" "$CACHE_FILE"; else rm -f "$CACHE_FILE" "$CACHE_BACK"; fi
                release_mutation_lock; json_error 'Не удалось применить кэш. Проверьте состояние dnsmasq и незавершённые изменения DHCP.'; return
            fi
            rm -f "$CACHE_BACK"
            release_mutation_lock; json_ok
            ;;
        set_device_dns)
            set_device_dns_json "$(jget mac)" "$(jget slots)"
            ;;
        set_profile)
            case "$_profile" in clean2) _profile=clean;; bypass|clean|security|privacy|adblock|family|all|dnssec) ;; *) json_error "Неверный профиль"; return;; esac
            job_start_profile "$_profile"
            ;;
        set_regional)
            job_start_regional "$(jget enabled)"
            ;;
        reset_dns)
            load_manager || { json_error "DNS Manager недоступен"; return; }
            _reset_mode="$(jget mode)"
            case "$_reset_mode" in
                disable) if disable_https_dns >/dev/null 2>&1; then json_ok; else json_error "Не удалось отключить защищённый DNS"; fi ;;
                ''|default) if SILENT_APPLY=1 restore_dns_core >/dev/null 2>&1 && /etc/init.d/https-dns-proxy enable >/dev/null 2>&1; then json_ok; else json_error "Не удалось восстановить стандартные DNS"; fi ;;
                *) json_error "Неверное действие" ;;
            esac
            ;;
        uninstall)
            uninstall_start_json
            ;;
        set_slot)
            RPC_SLOT="$(jget slot)"; RPC_ID="$(jget id)"; RPC_EXPECTED="$(jget expected)"
            case "$RPC_SLOT" in 1|2|3|4|5|6|RU) ;; *) json_error "Неверный слот"; return;; esac
            case "$RPC_ID" in *[!A-Za-z0-9_-]*) json_error "Неверный DNS ID"; return;; esac
            if [ "$(uci -q get dns-manager.global.active_engine 2>/dev/null)" = dnscrypt-proxy2 ] || ! command -v https-dns-proxy >/dev/null 2>&1; then
                json_error "Сначала установите и выберите HTTPS DNS Proxy"; return
            fi
            load_manager || { json_error "DNS Manager недоступен"; return; }
            acquire_mutation_lock || { json_error "Другая операция DNS Manager уже выполняется"; return; }
            load_config >/dev/null 2>&1 || { release_mutation_lock; json_error "Не удалось загрузить настройки"; return; }
            _slot="$RPC_SLOT"; _id="$RPC_ID"
            if [ -z "$RPC_ID" ]; then
                case "$RPC_SLOT" in RU) release_mutation_lock; json_error "Региональный DNS меняется в настройках регионального DNS"; return;; esac
                eval "_remove_id=\${SLOT_${RPC_SLOT}:-}"
                [ -n "$_remove_id" ] || { release_mutation_lock; json_error "Слот уже пуст"; return; }
                [ -n "$RPC_EXPECTED" ] && [ "$RPC_EXPECTED" = "$_remove_id" ] || { release_mutation_lock; json_error "DNS в слоте изменился. Обновите страницу и повторите."; return; }
                _remaining=0
                for _check_slot in 1 2 3 4 5 6; do
                    [ "$_check_slot" = "$RPC_SLOT" ] && continue
                    eval "_check_id=\${SLOT_${_check_slot}:-}"
                    [ -z "$_check_id" ] || _remaining=$((_remaining+1))
                done
                [ "$_remaining" -gt 0 ] || { release_mutation_lock; json_error "Последний общий DNS удалить нельзя. Для отключения используйте восстановление стандартной настройки DNS."; return; }
                for _bindings in /etc/dns-manager/config/device-dns.conf /etc/dns-manager/config/device-dns-default.conf; do
                    [ -r "$_bindings" ] || continue
                    if awk -F '[|,[:space:]]+' -v slot="$RPC_SLOT" '{for (i=2;i<=NF;i++) if ($i==slot) found=1} END {exit !found}' "$_bindings"; then
                        release_mutation_lock; json_error "Слот используется в привязке устройств. Сначала измените привязку."; return
                    fi
                done
                eval "SLOT_${RPC_SLOT}=''"
                slot_cat_set "$RPC_SLOT" "" || { release_mutation_lock; json_error "Не удалось освободить слот"; return; }
                _old_hybrid_stage_skip="${HYBRID_STAGE_SKIP:-0}"
                [ "$DNS_PROFILE" = hybrid ] && HYBRID_STAGE_SKIP=1
                _rc=0
                if SILENT_APPLY=1 CORE_ONLY=1 SKIP_POST_APPLY_VERIFY=1 DNS_MANAGER_NO_UPDATE=1 _apply_settings_impl >/dev/null 2>&1; then _rc=0; else _rc=$?; fi
                HYBRID_STAGE_SKIP="$_old_hybrid_stage_skip"
                release_mutation_lock
                [ "$_rc" -eq 0 ] && json_ok || json_error "Не удалось удалить DNS из слота"
                return
            fi
            _cat="$(dns_cat "$RPC_ID" 2>/dev/null || true)"; [ -n "$_cat" ] || { release_mutation_lock; json_error "DNS не найден в каталоге"; return; }
            _slot_result="$(result_for_id "$RPC_ID" 2>/dev/null || true)"
            _slot_status="$(printf '%s\n' "$_slot_result" | awk -F'|' '{print $5}')"
            _slot_checked="$(last_check_for_id "$RPC_ID" 2>/dev/null || true)"
            _slot_now="$(date +%s 2>/dev/null || true)"
            _slot_max_age="$(test_results_max_age_for_category "$_cat")"
            case "$_slot_checked:$_slot_now:$_slot_max_age" in *[!0-9:]*|*::*|:*|*:) _slot_status=;; esac
            if [ "$_slot_status" != OK ] || [ "$_slot_checked" -gt "$_slot_now" ] 2>/dev/null || [ "$((_slot_now-_slot_checked))" -gt "$_slot_max_age" ] 2>/dev/null; then
                release_mutation_lock; json_error "Сначала проверьте доступность выбранного DNS"; return
            fi
            for _check_slot in 1 2 3 4 5 6 RU; do
                [ "$_check_slot" = "$RPC_SLOT" ] && continue
                _check_id="$(cfg_get "SLOT_$_check_slot")"
                if [ -n "$_check_id" ] && [ "$_check_id" = "$RPC_ID" ]; then
                    release_mutation_lock
                    json_error "DNS уже назначен в слоте $_check_slot"
                    return
                fi
            done
            case "$RPC_SLOT" in RU) [ "$_cat" = regional ] || { release_mutation_lock; json_error "Этот DNS нельзя поставить в региональный слот"; return; } ;; *) [ "$_cat" != regional ] || { release_mutation_lock; json_error "Региональный DNS нельзя поставить в общий слот"; return; } ;; esac
            eval "SLOT_${RPC_SLOT}=\"$RPC_ID\""
            slot_cat_set "$RPC_SLOT" "$_cat" || { release_mutation_lock; json_error "Не удалось сохранить категорию DNS"; return; }
            if [ "$RPC_SLOT" = RU ]; then SLOT_RU_CAT=regional; REGIONAL_MODE=legacy; fi
            sync_profile_from_selected_categories >/dev/null
            _old_hybrid_stage_skip="${HYBRID_STAGE_SKIP:-0}"
            [ "$DNS_PROFILE" = hybrid ] && HYBRID_STAGE_SKIP=1
            _rc=0
            if install_missing_dependencies >/dev/null 2>&1; then _rc=0; else _rc=$?; fi
            if [ "$_rc" -eq 0 ]; then
                if SILENT_APPLY=1 CORE_ONLY=1 SKIP_POST_APPLY_VERIFY=1 DNS_MANAGER_NO_UPDATE=1 MANUAL_SLOT_APPLY=1 _apply_settings_impl >/dev/null 2>&1; then _rc=0; else _rc=$?; fi
            fi
            HYBRID_STAGE_SKIP="$_old_hybrid_stage_skip"
            release_mutation_lock
            [ "$_rc" -eq 0 ] && json_ok || json_error "DNS не удалось применить"
            ;;
        set_dns_query_mode)
            RPC_MODE="$(jget mode)"
            load_manager || { json_error "DNS Manager недоступен"; return; }
            command -v dnsmasq_query_mode_apply >/dev/null 2>&1 || { json_error "Обновите DNS Manager вместе с LuCI"; return; }
            if dnsmasq_query_mode_apply "$RPC_MODE"; then
                json_ok
            else
                json_error "${DNSMASQ_MODE_ERROR:-Не удалось сменить режим dnsmasq}"
            fi
            ;;
        set_slot_order)
            RPC_ORDER="$(jget order)"; RPC_EXPECTED="$(jget expected)"
            load_manager || { json_error "DNS Manager недоступен"; return; }
            command -v dnsmasq_slot_order_apply >/dev/null 2>&1 || { json_error "Обновите DNS Manager вместе с LuCI"; return; }
            if dnsmasq_slot_order_apply "$RPC_ORDER" "$RPC_EXPECTED"; then
                json_ok
            else
                json_error "${DNSMASQ_SLOT_ORDER_ERROR:-Не удалось сохранить порядок слотов}"
            fi
            ;;
        set_slot_domains)
            RPC_SLOT="$(jget slot)"; RPC_DOMAINS="$(jget domains)"; RPC_USE_GENERAL="$(jget use_general)"
            case "$RPC_SLOT" in 1|2|3|4|5|6) ;; *) json_error "Неверный слот DNS"; return;; esac
            load_manager || { json_error "DNS Manager недоступен"; return; }
            if [ "$(uci -q get dns-manager.global.active_engine 2>/dev/null)" = dnscrypt-proxy2 ]; then
                json_error "Правила слотов доступны только в HTTPS DNS Proxy"; return
            fi
            if [ -n "$RPC_USE_GENERAL" ] && ! command -v slot_general_enabled >/dev/null 2>&1; then
                json_error "Обновите DNS Manager вместе с LuCI"; return
            fi
            if slot_domains_apply "$RPC_SLOT" "$RPC_DOMAINS" "$RPC_USE_GENERAL"; then
                json_ok
            else
                json_error "${SLOT_DOMAINS_ERROR:-Не удалось применить список доменов}"
            fi
            ;;
        set_ntp)
            _preset="$(jget preset)"
            case "$_preset" in
                vniiftri_moscow|nist_ip|cf_ip|google_ip) ;;
                *) json_error "Неверный набор серверов точного времени"; return;;
            esac
            DNSMGR_NTP_REQUEST="$_preset"
            load_manager || { json_error "DNS Manager недоступен"; return; }
            acquire_mutation_lock || { json_error "Другая операция DNS Manager уже выполняется"; return; }
            load_config >/dev/null 2>&1 || { release_mutation_lock; json_error "Не удалось загрузить настройки"; return; }
            NTP_PRESET="$DNSMGR_NTP_REQUEST"
            if apply_ntp_ip_fallback >/dev/null 2>&1; then
                NTP_PRESET_USER_SET=1
                save_config >/dev/null 2>&1 || { release_mutation_lock; json_error "Набор серверов времени применён, но выбор не удалось сохранить"; return; }
                release_mutation_lock
                json_ok
            else
                release_mutation_lock
                json_error "Не удалось применить выбранный набор серверов времени"
            fi
            ;;
        set_test_age)
            _category="$(jget category)"; _hours="$(jget hours)"
            case "$_category" in all|bypass|clean|security|privacy|adblock|family|gaming|regional) ;; *) json_error "Неверная категория DNS"; return;; esac
            case "$_hours" in ''|*[!0-9]*) json_error "Неверный срок проверки"; return;; esac
            [ "$_hours" -ge 1 ] 2>/dev/null && [ "$_hours" -le 168 ] 2>/dev/null || { json_error "Срок проверки должен быть от 1 до 168 часов"; return; }
            DNSMGR_AGE_CATEGORY="$_category"; DNSMGR_AGE_HOURS="$_hours"
            load_manager || { json_error "DNS Manager недоступен"; return; }
            acquire_mutation_lock || { json_error "Другая операция DNS Manager уже выполняется"; return; }
            load_config >/dev/null 2>&1 || { release_mutation_lock; json_error "Не удалось загрузить настройки"; return; }
            _category="$DNSMGR_AGE_CATEGORY"; _hours="$DNSMGR_AGE_HOURS"
            _expected="$((_hours*3600))"
            if [ "$_category" = all ]; then
                TEST_RESULTS_MAX_AGE="$_expected"
                for _age_var in TEST_RESULTS_MAX_AGE_BYPASS TEST_RESULTS_MAX_AGE_CLEAN TEST_RESULTS_MAX_AGE_SECURITY TEST_RESULTS_MAX_AGE_PRIVACY TEST_RESULTS_MAX_AGE_ADBLOCK TEST_RESULTS_MAX_AGE_FAMILY TEST_RESULTS_MAX_AGE_GAMING TEST_RESULTS_MAX_AGE_REGIONAL; do
                    eval "$_age_var=$_expected"
                done
                save_config >/dev/null 2>&1 || { release_mutation_lock; json_error "Срок проверки не удалось сохранить"; return; }
                _saved="$(cfg_get TEST_RESULTS_MAX_AGE)"
            else
                _var="TEST_RESULTS_MAX_AGE_$(printf '%s' "$_category" | tr '[:lower:]' '[:upper:]')"
                eval "$_var=$_expected"
                save_config >/dev/null 2>&1 || { release_mutation_lock; json_error "Срок проверки не удалось сохранить"; return; }
                _saved="$(cfg_get "$_var")"
            fi
            [ "$_saved" = "$_expected" ] || { release_mutation_lock; json_error "Срок проверки не сохранился"; return; }
            release_mutation_lock
            json_ok
            ;;
        set_setting)
            _name="$(jget name)"
            _enabled="$(jget enabled)"
            case "$_enabled" in
                0|1) ;;
                *) json_error "Неверное значение enabled"; return;;
            esac
            case "$_name" in
                watchdog|watchdog_autoreplace|force|encrypted_dns|browser_dns|dnsmasq_perf|hdp_query_log) ;;
                *) json_error "Недопустимая настройка"; return;;
            esac
            if [ "${DNSMGR_SETTING_WORKER:-0}" != 1 ]; then
                job_start_setting "$_name" "$_enabled"; return
            fi
            DNSMGR_SETTING_REQUEST_NAME="$_name"
            DNSMGR_SETTING_REQUEST_VALUE="$_enabled"
            load_manager || { json_error "DNS Manager недоступен"; return; }
            _name="$DNSMGR_SETTING_REQUEST_NAME"
            _enabled="$DNSMGR_SETTING_REQUEST_VALUE"
            _rc=0
            case "$_name" in
                watchdog|watchdog_autoreplace)
                    # Serialize the controls with Watchdog recovery and other
                    # DNS changes, then decide using the current configuration.
                    DNSMGR_WD_REQUEST_NAME="$_name"
                    DNSMGR_WD_REQUEST_VALUE="$_enabled"
                    if ! acquire_mutation_lock; then
                        _rc=1
                    else
                        if ! load_config >/dev/null 2>&1; then
                            _rc=1
                        elif [ "$DNSMGR_WD_REQUEST_NAME" = watchdog ]; then
                            SILENT_APPLY=1 watchdog_apply_toggle "$DNSMGR_WD_REQUEST_VALUE" >/dev/null 2>&1 || _rc=$?
                        else
                            watchdog_apply_autoreplace_toggle "$DNSMGR_WD_REQUEST_VALUE" >/dev/null 2>&1 || _rc=$?
                        fi
                        release_mutation_lock
                    fi
                    ;;
                force)
                    if apply_live_setting force "$DNSMGR_SETTING_REQUEST_VALUE"; then _rc=0; else _rc=$?; fi
                    if [ "$_rc" -eq 0 ]; then
                        force_readback_json
                        return
                    fi
                    if [ -n "$LIVE_SETTING_ERROR" ]; then json_error "$LIVE_SETTING_ERROR"; return; fi
                    if [ "$DNSMGR_SETTING_REQUEST_VALUE" = 1 ]; then
                        detect_steer_dns_path >/dev/null 2>&1 || true
                        if [ "${STEER_DNS_ACTIVE:-0}" = 1 ] && [ -n "${SLOT_1:-}${SLOT_2:-}${SLOT_3:-}${SLOT_4:-}${SLOT_5:-}${SLOT_6:-}${SLOT_RU:-}" ] && ! (steer_dns_upstream_ready); then
                            json_error "Steer активен, но текущие DNS-серверы dnsmasq не совпадают с выбранными в DNS Manager. Проверьте применённый DNS-профиль."
                            return
                        fi
                    fi
                    ;;
                encrypted_dns)
                    if apply_live_setting encrypted_dns "$DNSMGR_SETTING_REQUEST_VALUE"; then _rc=0; else _rc=$?; fi
                    if [ -n "$LIVE_SETTING_ERROR" ]; then json_error "$LIVE_SETTING_ERROR"; return; fi
                    ;;
                browser_dns)
                    if apply_live_setting browser_dns "$DNSMGR_SETTING_REQUEST_VALUE"; then _rc=0; else _rc=$?; fi
                    ;;
                hdp_query_log)
                    if acquire_mutation_lock; then
                        hdp_query_setting "$DNSMGR_SETTING_REQUEST_VALUE" || _rc=$?
                        release_mutation_lock
                    else _rc=1; fi
                    ;;
                dnsmasq_perf)
                    if [ -f /etc/dns-manager/config/cache.conf ]; then json_error 'Используйте настройки кэша на вкладке «Сеть»'; return; fi
                    DNSMASQ_PERF="$_enabled"
                    SILENT_APPLY=1 apply_extras_now dnsmasq_perf >/dev/null 2>&1 || _rc=$?
                    ;;
            esac
            [ "$_rc" -eq 0 ] || { json_error "Настройку «$_name» не удалось применить"; return; }
            json_ok
            ;;
        set_watchdog_setting)
            _name="$(jget name)"
            _value="$(jget value)"
            watchdog_apply_single "$_name" "$_value"
            ;;
        set_watchdog_settings)
            watchdog_apply_batch
            ;;
        *) json_error "Недопустимый метод";;
    esac
}

watchdog_restore_service_state() {
    if [ "$1" = 1 ]; then watchdog_service_start_enable; else watchdog_service_stop_disable; fi
}

# Batch only methods already available to the read-only ACL. Dispatch through
# the installed rpcd executable so engine-specific status stays authoritative.
multi_json() {
    _multi_calls="$(jget calls)"
    _multi_count=0
    for _multi_method in $_multi_calls; do
        case "$_multi_method" in status|runtime|doh_status|network_status|time_status|page_meta) ;; *) json_error "Недопустимый метод"; return;; esac
        _multi_count=$((_multi_count + 1))
        [ "$_multi_count" -le 4 ] || { json_error "Слишком много методов"; return; }
    done
    [ "$_multi_count" -gt 0 ] || { json_error "Не указаны методы"; return; }
    printf '{"ok":true,"results":{'
    _multi_sep=''
    for _multi_method in $_multi_calls; do
        _multi_result="$(printf '%s' '{}' | /usr/libexec/rpcd/dns_manager call "$_multi_method" 2>/dev/null)" || _multi_result=''
        case "$_multi_result" in \{*\}) ;; *) _multi_result='{"ok":false}';; esac
        printf '%s"%s":%s' "$_multi_sep" "$_multi_method" "$_multi_result"
        _multi_sep=','
    done
    printf '}}'
}
test_json() { case "${RPC_METHOD:-}" in test_all) job_start_test_all;; test_page) job_start_test test_page "$(jget ids)";; test_current) job_start_test_current;; test_one) job_start_test_one "$(jget id)";; test_system) job_start_test_system;; *) json_error "Недопустимый метод проверки";; esac; }

case "${1:-}" in
    dnsproxy_normalize) dnsproxy_normalize;;
    hdp_query_cleanup) hdp_query_setting 0;;
    query_setting_locked) query_setting_locked "$2" "$3" "${4:-}" "${5:-}" "${6:-}";;
    worker) background_worker "$2";;
    mutation_worker) mutation_worker "$2" "$3" "$4";;
    test_worker) test_worker "$2" "$3";;
    list)
        printf '{"probe_upstream":{"upstream":"String"},"diagnose_domain":{"domain":"String","qtype":"String"},"local_dns_records":{},"save_local_dns_record":{"name":"String","ip":"String","expected":"String","type":"String","target":"String"},"delete_local_dns_record":{"name":"String","ip":"String","type":"String","target":"String"},"status":{},"runtime":{"flow":0},"connectivity":{},"doh_status":{},"network_status":{"path":0},"lan_devices":{},"set_device_dns":{"mac":"String","slots":"String"},"set_cache":{"total":0,"ttl":0},"time_status":{},"page_meta":{},"catalog":{"category":"String","offset":0,"limit":0,"only_ok":0},"update_check":{"force":0},"update":{},"update_manager":{},"update_hdp":{},"update_catalog":{},"update_all":{},"update_background":{},"test_combined":{},"switch_engine":{"target_engine":"String","mode":"String","upstreams":"String","strategy":"String","profile":"String","expected":"String"},"dnscrypt_test":{},"dnscrypt_latencies":{"ids":"String"},"dnscrypt_cancel":{},"test_page":{"ids":"String"},"test_page_cancel":{},"dnscrypt_log":{},"system_dns_test":{},"set_profile":{"profile":"String"},"set_regional":{"enabled":0},"reset_dns":{"mode":"String"},"uninstall":{},"uninstall_status":{},"set_slot":{"slot":"String","id":"String","expected":"String"},"set_slot_domains":{"slot":"String","domains":"String","use_general":0},"set_dns_query_mode":{"mode":"String"},"set_slot_order":{"order":"String","expected":"String"},"add_custom_dns":{"name":"String","url":"String","protocol":"String"},"delete_custom_dns":{"id":"String"},"set_setting":{"name":"String","enabled":0},"set_bootstrap":{"mode":"String","addresses":"String","preset_ids":"String","extra_addresses":"String"},"set_watchdog_setting":{"name":"String","value":0},"set_watchdog_settings":{"interval":0,"threshold":0,"repair_cooldown":0,"max_restarts":0,"guard_interval":0},"set_ntp":{"preset":"String"},"set_test_age":{"category":"String","hours":0},"test_all":{},"test_current":{},"test_one":{"id":"String"},"test_system":{},"job":{"id":"String"},"job_status":{"id":"String"},"multi":{"calls":"String"},"log":{"lines":0,"search":"String","grouped":"String","view":"String"}}\n'
        ;;
    call)
        case "${2:-}" in
            local_dns_records) local_record_list_json;;
            save_local_dns_record) INPUT="$(cat 2>/dev/null || true)"; local_record_change_json save;;
            delete_local_dns_record) INPUT="$(cat 2>/dev/null || true)"; local_record_change_json remove;;
            probe_upstream) INPUT="$(cat 2>/dev/null || true)"; probe_upstream_json;;
            diagnose_domain) INPUT="$(cat 2>/dev/null || true)"; diagnose_domain_json;;
            status) INPUT="$(cat 2>/dev/null || true)"; status_json;;
            doh_status) doh_status_json;;
            network_status) INPUT="$(cat 2>/dev/null || true)"; network_status_json "$(jget path)";;
            lan_devices) lan_devices_json;;
            time_status) time_status_json;;
            page_meta) page_meta_json;;
            runtime) INPUT="$(cat 2>/dev/null || true)"; runtime_json "$(jget flow)";;
            connectivity) connectivity_json;;
            catalog) INPUT="$(cat 2>/dev/null || true)"; catalog_json;;
            update_check) INPUT="$(cat 2>/dev/null || true)"; job_start_version_check;;            update_catalog) update_catalog_json;;            update_all) update_all_json;;            update) update_json;;            update_manager) update_manager_json;;            update_hdp) background_start engine-update;;
            update_background) background_start update;;
            test_combined) background_start combined;;
            add_custom_dns|delete_custom_dns|set_device_dns|set_cache|reset_dns|uninstall|set_profile|set_regional|set_slot|set_slot_domains|set_dns_query_mode|set_slot_order|set_setting|set_bootstrap|set_watchdog_setting|set_watchdog_settings|set_ntp|set_test_age) INPUT="$(cat 2>/dev/null || true)"; RPC_METHOD="$2"; run_action;;
            uninstall_status) uninstall_status_json;;
            test_page_cancel) cat >/dev/null; if job_active test_page; then : > "$JOB_DIR/test_page/cancel" || { json_error "Не удалось записать запрос остановки"; exit 0; }; fi; printf '{"ok":true}\n';;
            test_all|test_page|test_current|test_one|test_system) INPUT="$(cat 2>/dev/null || true)"; RPC_METHOD="$2"; test_json;;
            job|job_status) INPUT="$(cat 2>/dev/null || true)"; _id="$(jget id)"; if [ "$_id" = recent ]; then recent_job_json; else job_json "$_id"; fi;;
            multi) INPUT="$(cat 2>/dev/null || true)"; multi_json;;
            log) INPUT="$(cat 2>/dev/null || true)"; log_json "$(jget lines)" "$(jget search)" "$(jget grouped)" "$(jget view)";;
            *) json_error "Недопустимый метод";;
        esac
        ;;
    *) exit 1;;
esac
EOF_RPC
    if ! sh -n "$BACKEND_STAGE" >/dev/null 2>&1; then
        rm -f "$BACKEND_STAGE" 2>/dev/null || true
        err "Сгенерированный LuCI backend не прошёл shell-проверку."
        return 1
    fi
    chmod 0755 "$BACKEND_STAGE"
    mv -f "$BACKEND_STAGE" "$BACKEND_FILE" || {
        rm -f "$BACKEND_STAGE" 2>/dev/null || true
        err "Не удалось заменить LuCI backend."
        return 1
    }
    RPC_STAGE="${RPC_PLUGIN}.new.$$"
    rm -f "$RPC_STAGE" 2>/dev/null || true
    cat > "$RPC_STAGE" <<'EOF_RPC_WRAPPER'
#!/bin/sh
# DNS Manager LuCI rpcd plugin
# Fail closed if the selected engine has no backend; do not run the other one.
if [ "${1:-}" = call ] && { [ "${2:-}" = switch_engine ] || [ "${2:-}" = system_dns_test ]; }; then
    exec /usr/lib/dns-manager-luci/backend-dnscrypt.sh "$@"
fi
if [ "${1:-}" = call ]; then
    case "${2:-}" in probe_upstream|local_dns_records|save_local_dns_record|delete_local_dns_record)
        exec /usr/lib/dns-manager-luci/backend.sh "$@" ;;
    esac
fi
ENGINE_FILE="/etc/dns-manager/config/dnscrypt-engine"
ENGINE='https-dns-proxy'
if [ -e "$ENGINE_FILE" ] || [ -L "$ENGINE_FILE" ]; then
    [ -r "$ENGINE_FILE" ] || { printf '{"ok":false,"error":"DNS engine selection is unreadable"}'; exit 1; }
    ENGINE="$(cat "$ENGINE_FILE")" || { printf '{"ok":false,"error":"DNS engine selection is unreadable"}'; exit 1; }
fi
case "$ENGINE" in
    https-dns-proxy) BACKEND="/usr/lib/dns-manager-luci/backend.sh" ;;
    dnsproxy|dnscrypt-proxy2) BACKEND="/usr/lib/dns-manager-luci/backend-dnscrypt.sh" ;;
    *) printf '{"ok":false,"error":"Unknown DNS engine"}'; exit 1 ;;
esac
[ -x "$BACKEND" ] || { printf '{"ok":false,"error":"Selected DNS engine backend not found"}'; exit 1; }
exec "$BACKEND" "$@"
EOF_RPC_WRAPPER
    chmod 0755 "$RPC_STAGE"
    mv -f "$RPC_STAGE" "$RPC_PLUGIN" || {
        rm -f "$RPC_STAGE" 2>/dev/null || true
        err "Не удалось заменить LuCI RPC plugin."
        return 1
    }

    COMMON_STAGE="$COMMON_FILE.new.$$"
    rm -f "$COMMON_STAGE" 2>/dev/null || true
    cat > "$COMMON_STAGE" <<'EOF_COMMON'
'use strict';
'require baseclass';
'require rpc';
'require ui';
'require session';

// DNS Manager LuCI common module version: 3.30.193
var dmUiLoadedVersion='3.30.193';
function dmRpc(o){
  var fn=rpc.declare(o);
  return function(){
    var self=this,args=arguments,left=6;
    function go(){
      return fn.apply(self,args).catch(function(e){
        var msg=String((e&&e.message)||e||'');
        if(left-- > 0 && /Object not found/i.test(msg))
          return new Promise(function(resolve){setTimeout(resolve,1500);}).then(go);
        throw e;
      });
    }
    return go();
  };
}
var callStatus = dmRpc({ object:'dns_manager', method:'status', params:['detail'], expect:{} });
var callDohStatus = dmRpc({ object:'dns_manager', method:'doh_status', expect:{} });
var callNetworkStatus = dmRpc({ object:'dns_manager', method:'network_status', params:['path'], expect:{} });
var callProbeUpstream = dmRpc({ object:'dns_manager', method:'probe_upstream', params:['upstream'], expect:{} });
var callDiagnoseDomain = dmRpc({ object:'dns_manager', method:'diagnose_domain', params:['domain','qtype'], expect:{} });
var callLocalRecords = dmRpc({ object:'dns_manager', method:'local_dns_records', expect:{} });
var callSaveLocalRecord = dmRpc({ object:'dns_manager', method:'save_local_dns_record', params:['name','ip','expected','type','target'], expect:{} });
var callDeleteLocalRecord = dmRpc({ object:'dns_manager', method:'delete_local_dns_record', params:['name','ip','type','target'], expect:{} });
var callLanDevices = dmRpc({ object:'dns_manager', method:'lan_devices', expect:{} });
var callSetDeviceDns = dmRpc({ object:'dns_manager', method:'set_device_dns', params:['mac','slots'], expect:{} });
var callSetCache = dmRpc({ object:'dns_manager', method:'set_cache', params:['total','ttl'], expect:{} });
var callTimeStatus = dmRpc({ object:'dns_manager', method:'time_status', expect:{} });
var callPageMeta = dmRpc({ object:'dns_manager', method:'page_meta', expect:{} });
var callRuntime = dmRpc({ object:'dns_manager', method:'runtime', params:['flow'], expect:{} });
var callConnectivity = dmRpc({ object:'dns_manager', method:'connectivity', expect:{} });
function statusDetail(){return currentRoute()==='network'?1:0;}
var callCatalog = dmRpc({ object:'dns_manager', method:'catalog', params:['category','offset','limit','only_ok'], expect:{} });
var callUpdateCheck = dmRpc({ object:'dns_manager', method:'update_check', params:['force'], expect:{} });
var callBackgroundUpdate = dmRpc({ object:'dns_manager', method:'update_background', expect:{} });
var callCombinedTest = dmRpc({ object:'dns_manager', method:'test_combined', expect:{} });
var callHdpUpdate = dmRpc({ object:'dns_manager', method:'update_hdp', expect:{} });
var callProfile = dmRpc({ object:'dns_manager', method:'set_profile', params:['profile'], expect:{} });
var callRegional = dmRpc({ object:'dns_manager', method:'set_regional', params:['enabled'], expect:{} });
var callResetDns = dmRpc({ object:'dns_manager', method:'reset_dns', params:['mode'], expect:{} });
var callSystemDnsTest = dmRpc({ object:'dns_manager', method:'system_dns_test', expect:{} });
var callDnscryptTest = dmRpc({ object:'dns_manager', method:'dnscrypt_test', expect:{} });
var callDnscryptLatencies = dmRpc({ object:'dns_manager', method:'dnscrypt_latencies', params:['ids'], expect:{} });
var callDnscryptLog = dmRpc({ object:'dns_manager', method:'dnscrypt_log', expect:{} });
var callSwitchEngine = dmRpc({ object:'dns_manager', method:'switch_engine', params:['target_engine','mode','upstreams','strategy','profile','expected'], expect:{} });
var callUninstall = dmRpc({ object:'dns_manager', method:'uninstall', expect:{} });
var callUninstallStatus = rpc.declare({ object:'dns_manager', method:'uninstall_status', expect:{} });
var callSlot = dmRpc({ object:'dns_manager', method:'set_slot', params:['slot','id','expected'], expect:{} });
var callDnsQueryMode = dmRpc({ object:'dns_manager', method:'set_dns_query_mode', params:['mode'], expect:{} });
var callSlotOrder = dmRpc({ object:'dns_manager', method:'set_slot_order', params:['order','expected'], expect:{} });
var callSlotDomains = dmRpc({ object:'dns_manager', method:'set_slot_domains', params:['slot','domains','use_general'], expect:{} });
var callAddCustomDns = dmRpc({ object:'dns_manager', method:'add_custom_dns', params:['name','url','protocol'], expect:{} });
var callDeleteCustomDns = dmRpc({ object:'dns_manager', method:'delete_custom_dns', params:['id'], expect:{} });
var callSetting = dmRpc({ object:'dns_manager', method:'set_setting', params:['name','enabled'], expect:{} });
var callBootstrap = dmRpc({ object:'dns_manager', method:'set_bootstrap', params:['mode','addresses','preset_ids','extra_addresses'], expect:{} });
var callWatchdogSetting = dmRpc({ object:'dns_manager', method:'set_watchdog_setting', params:['name','value'], expect:{} });
var callNtp = dmRpc({ object:'dns_manager', method:'set_ntp', params:['preset'], expect:{} });
var callTestAge = dmRpc({ object:'dns_manager', method:'set_test_age', params:['category','hours'], expect:{} });
var callDnscryptCancel = dmRpc({ object:'dns_manager', method:'dnscrypt_cancel', expect:{} });
var callTestPage = dmRpc({ object:'dns_manager', method:'test_page', params:['ids'], expect:{} });
var callTestPageCancel = dmRpc({ object:'dns_manager', method:'test_page_cancel', expect:{} });
var callTestAll = dmRpc({ object:'dns_manager', method:'test_all', expect:{} });
var callTestOne = dmRpc({ object:'dns_manager', method:'test_one', params:['id'], expect:{} });
var callJob = dmRpc({ object:'dns_manager', method:'job_status', params:['id'], expect:{} });
var callLog = dmRpc({ object:'dns_manager', method:'log', params:['lines','search','grouped','view'], expect:{} });

var PROFILE = [
  ['bypass','Обход геоблока'], ['clean','Без фильтрации'],
  ['security','Защита от угроз'], ['privacy','Конфиденциальность'],
  ['adblock','Блокировка рекламы'], ['family','Семейная фильтрация'], ['dnssec','DNSSEC']
];
var CATEGORY = [
  ['all','Все DNS'], ['bypass','Обход геоблока'], ['security','Защита от угроз'], ['privacy','Конфиденциальность'],
  ['adblock','Блокировка рекламы'], ['family','Семейная фильтрация'], ['clean','Без фильтрации'], ['gaming','Игровые DNS'], ['regional','Региональные DNS'], ['custom','Мои DNS']
];
var state = { slotPickerCheck:null, slotPickerRequest:0, lanDevicesLoading:false, lanDevicesMessage:'', luciUpdateReloadTimer:null, hdpUpdating:false, managerUpdating:false, updatingAll:false, category:'all', catalogCountry:'all', catalogSort:'default', catalogProtocol:'native', offset:0, limit:18, catalogLoaded:false, catalogLoading:false, advanced:true, logLoaded:false, logLoading:false, busy:false, busySetting:'', settingMessage:'', settingMessageType:'', settingMessageKey:'', pageNotice:{}, statusError:'', activeTab:'dashboard', jobRunning:false, lastJob:null, checking:{}, fullTest:null, catalogProgress:null, profileProgress:null, profileOutput:'', versionCheck:null, lastAction:null, runtimeCpuLoad:null, runtimeMemoryTotal:null, runtimeMemoryAvailable:null, systemPollBusy:false, profileResumeStarted:false };

function profileName(p){
  if(String(p||'').indexOf('options:')===0)p=String(p).split(':').slice(3).join(':');
  if(p==='auto'||p==='auto:clean'||p==='catalog-on')return 'Автоподбор';
  if(p==='catalog-off')p='clean';
  var x=PROFILE.filter(function(v){return v[0]===p;})[0];
  return x?x[1]:(p==='default'?'DNS по умолчанию':p==='hybrid'?'Обход геоблока':p==='custom'?'Собственный выбор':p==='none'?'Не выбран':(p||'—'));
}
function isProfileId(p){
  for(var i=0;i<PROFILE.length;i++)if(PROFILE[i][0]===p)return true;
  return false;
}
function activeProfileId(st){
  st=st||{};
  if(st.dnscrypt_engine==='dnscrypt-proxy2')return Number(st.dnscrypt_auto_catalog)===1?'auto':isProfileId(st.dnscrypt_profile)?st.dnscrypt_profile:'';
  var mode=String(st.profile_mode||'').toLowerCase();
  var category=String(st.selection_category||'').toLowerCase();
  if(mode==='profile' && isProfileId(category))return category;
  var profile=String(st.profile||'').toLowerCase();
  if(isProfileId(profile))return profile;
  if(profile==='hybrid' && category==='bypass')return 'bypass';
  return '';
}
function activeProfileLabel(st){
  if(st&&st.dnscrypt_engine==='dnsproxy')return st.dnsproxy_profile==='custom'?'Свой набор':profileName(st.dnsproxy_profile);
  st=st||{};
  var id=activeProfileId(st);
  if(id)return profileName(id);
  if(st.dnscrypt_engine==='dnscrypt-proxy2')return st.dnscrypt_selected_server?dnscryptServerName(st,st.dnscrypt_selected_server):profileName('none');
  if(String(st.profile_mode||'').toLowerCase()==='profile'){
    var category=String(st.selection_category||'').toLowerCase();
    if(category==='all')return 'Все категории';
  }
  return profileName(st.profile);
}
function catName(c){ if(c==='unknown')return 'DNSCrypt'; var x=CATEGORY.filter(function(v){return v[0]===c;})[0]; return x?x[1]:(c||'—'); }
function ping(v){ return v && /^\d+$/.test(String(v)) ? v+' мс' : '—'; }
function uptime(sec){
  var n=Number(sec);
  if(!isFinite(n)||n<0)return '—';
  n=Math.floor(n);
  var d=Math.floor(n/86400);n%=86400;
  var h=Math.floor(n/3600);n%=3600;
  var m=Math.floor(n/60);var s=Math.floor(n%60);
  return (d?d+' дн ':'')+(d||h?h+' ч ':'')+m+' мин '+s+' с';
}
function memory(total,avail){ var t=Number(total||0),a=Number(avail||0); if(!t)return '—'; return Math.max(0,Math.round((t-a)/1024))+' / '+Math.round(t/1024)+' МБ'; }
function memoryPercent(total,avail){
  var t=Number(total||0),a=Number(avail||0);
  if(!isFinite(t)||t<=0||!isFinite(a))return null;
  var p=Math.round(((t-Math.max(0,a))/t)*100);
  return Math.max(0,Math.min(100,p));
}
function loadPercent(load1,cores){
  var n=Number(load1),c=Number(cores||1);
  if(!isFinite(n)||n<0||!isFinite(c)||c<1)return null;
  var p=Math.round((n/c)*100);
  return Math.max(0,Math.min(100,p));
}
function badge(kind,text,busy){ return E('span',{'class':'dm-badge '+kind+(busy?' dm-badge-checking':''),'role':busy?'status':null},[E('span',{'class':'dm-dot'}),text]); }
function btn(label,cls,fn,extra){ var a={'class':'cbi-button '+(cls||''),'type':'button','click':function(ev){ if(ev&&ev.preventDefault)ev.preventDefault(); if(this&&this.getAttribute&&this.getAttribute('aria-disabled')==='true')return; return fn?fn.call(this,ev):undefined; }}; Object.keys(extra||{}).forEach(function(k){ if(k==='disabled'){ if(extra[k]) a.disabled=true; } else if(k==='busy'){ if(extra[k]){a['class']+=' dm-pending';a['aria-busy']='true';} } else { a[k]=extra[k]; } }); return E('button',a,label); }
function row(label,node){ return E('div',{'class':'dm-row'},[E('span',{'class':'dm-label'},label),E('span',{'class':'dm-row-value'},node)]); }
function card(title,children,cls){ return E('div',{'class':'dm-card '+(cls||'')},[E('h3',{},title)].concat(children||[])); }
function forceMode(st){
  if(st.force!==undefined && st.force!==null)return yes(st.force)?'auto':'off';
  return (st.force_status==='manager'||st.force_status==='steer')?'auto':'off';
}
function yes(v){ return v===1 || v==='1' || v===true; }
function dateText(v){ if(!v || !/^\d+$/.test(String(v))) return '—'; try { return new Date(Number(v)*1000).toLocaleString(); } catch(e){ return '—'; } }
function shortVal(v){ return (v===undefined || v===null || v==='') ? '—' : String(v); }
var dmModalGeneration=0;
var dmRouteMotionMs=1270,dmDialogEnterMs=1280,dmDialogExitMs=220,dmFeedbackExitMs=1540,dmCatalogCloseMs=1500;
var dmModalOpener=null;
function dnsMotionReduced(){
  return !!(window.matchMedia&&window.matchMedia('(prefers-reduced-motion: reduce)').matches);
}
function showDnsModal(title,children){
  var previous=document.querySelector('#modal_overlay>.modal.dm-animated-dialog');
  var alreadyOpen=!!(previous&&previous.getClientRects().length&&!previous.classList.contains('dm-dialog-leave'));
  var generation=++dmModalGeneration;
  var focused=document.activeElement;
  var newOpener=previous&&previous.parentElement&&focused&&
    typeof previous.parentElement.contains==='function'&&!previous.parentElement.contains(focused);
  if(!alreadyOpen&&(!previous||!previous.classList.contains('dm-dialog-leave')||newOpener))dmModalOpener=focused;
  ui.showModal(title,children);
  var modal=document.querySelector('#modal_overlay>.modal');
  if(!modal)return;
  var overlay=modal.parentElement;
  modal.inert=false;
  modal.classList.remove('dm-dialog-leave','dm-dialog-enter');
  if(overlay&&overlay.id==='modal_overlay'){
    overlay.classList.add('dm-dialog-backdrop');
    overlay.classList.remove('dm-backdrop-leave');
    overlay.style.removeProperty('--dm-backdrop-opacity');
  }
  modal.classList.add('dm-animated-dialog');
  if(!alreadyOpen&&!dnsMotionReduced()){
    modal.classList.add('dm-dialog-enter');
    if(overlay&&overlay.id==='modal_overlay')overlay.classList.add('dm-backdrop-enter');
    window.setTimeout(function(){
      if(generation!==dmModalGeneration)return;
      modal.classList.remove('dm-dialog-enter');
      if(overlay&&overlay.id==='modal_overlay')overlay.classList.remove('dm-backdrop-enter');
    },dmDialogEnterMs+35);
  }
}
function finishDnsModal(focusAlreadyReturned){
  var opener=dmModalOpener;
  dmModalOpener=null;
  var overlay=document.querySelector('#modal_overlay');
  ui.hideModal();
  if(overlay&&overlay.id==='modal_overlay'){
    overlay.classList.remove('dm-dialog-backdrop','dm-backdrop-enter','dm-backdrop-leave');
    overlay.style.removeProperty('--dm-backdrop-opacity');
  }
  if(!focusAlreadyReturned&&opener&&opener.isConnected&&!opener.disabled&&typeof opener.focus==='function')opener.focus({preventScroll:true});
}
function hideDnsModal(){
  var modal=document.querySelector('#modal_overlay>.modal.dm-animated-dialog');
  if(!modal||dnsMotionReduced()){
    dmModalGeneration++;
    finishDnsModal();
    if(modal){modal.inert=false;modal.classList.remove('dm-dialog-enter','dm-dialog-leave','dm-animated-dialog');}
    return;
  }
  if(modal.classList.contains('dm-dialog-leave'))return;
  var generation=++dmModalGeneration;
  if(window.getComputedStyle&&modal.style){
    var current=window.getComputedStyle(modal);
    modal.style.setProperty('--dm-dialog-opacity',current.opacity);
    modal.style.setProperty('--dm-dialog-transform',current.transform);
  }
  var overlay=modal.parentElement;
  if(overlay&&overlay.id==='modal_overlay'){
    var opacity=window.getComputedStyle?window.getComputedStyle(overlay,'::before').opacity:'1';
    overlay.style.setProperty('--dm-backdrop-opacity',opacity);
    overlay.classList.remove('dm-backdrop-enter');
    overlay.classList.add('dm-backdrop-leave');
  }
  modal.inert=true;
  modal.classList.remove('dm-dialog-enter');
  modal.classList.add('dm-dialog-leave');
  // The fade is decorative: keyboard focus must leave the inert dialog now.
  var opener=dmModalOpener, focusAlreadyReturned=false;
  if(opener&&opener.isConnected&&!opener.disabled&&typeof opener.focus==='function'){
    opener.focus({preventScroll:true});
    focusAlreadyReturned=document.activeElement===opener;
  }
  window.setTimeout(function(){
    if(generation!==dmModalGeneration)return;
    modal.inert=false;
    finishDnsModal(focusAlreadyReturned);
    modal.classList.remove('dm-dialog-leave','dm-animated-dialog');
    if(modal.style){modal.style.removeProperty('--dm-dialog-opacity');modal.style.removeProperty('--dm-dialog-transform');}
  },dmDialogExitMs+15);
}
function confirmAction(title, rows, onConfirm, action, danger, alternative){
  var body=[], buttons=[btn('Отмена','cbi-button-neutral',hideDnsModal)];
  (rows||[]).forEach(function(x){ body.push(row(x[0],E('span',{},String(x[1])))); });
  if(alternative)buttons.push(btn(alternative.label,'cbi-button-neutral',function(){hideDnsModal();alternative.select();}));
  buttons.push(btn(action||'Применить',danger||action==='Удалить'||action==='Отключить'?'cbi-button-negative':'cbi-button-apply',function(){hideDnsModal();onConfirm();}));
  showDnsModal(title,[E('div',{'class':'dm-confirm-body'},body),E('div',{'class':'right'},buttons)]);
}

function pendingSettingChoice(name,value){
  return state.busySetting===name&&state.busySettingValue!=null&&String(state.busySettingValue)===String(value);
}
/* Each completion has one timer. A repaint or tab switch does not extend it. */
function managedFeedback(key,text,type,clear,cls,tag){
  var messages=state.feedbackLife||(state.feedbackLife=Object.create(null));
  var record=messages[key];
  var firstInFlow=!record||record.closed;
  if(!text||!record||record.text!==text||record.type!==type){
    if(record&&record.timer!=null&&typeof window!=='undefined'&&window.clearTimeout)window.clearTimeout(record.timer);
    if(!text){delete messages[key];return null;}
    record=messages[key]={text:text,type:type,shown:false,timer:null,closed:false};
  }
  if(record.closed)return null;
  var root,anim=!record.shown;
  record.shown=true;
  function dismiss(){
    if(messages[key]!==record||record.closed)return;
    record.closed=true;
    if(record.timer!=null&&typeof window!=='undefined'&&window.clearTimeout)window.clearTimeout(record.timer);
    record.timer=null;
    if(clear)clear();
    var live=typeof window!=='undefined'&&window.dmCurrentRoot;
    var nodes=live&&live.querySelectorAll?Array.prototype.filter.call(live.querySelectorAll('[data-dm-feedback]'),function(node){
      return node.getAttribute('data-dm-feedback')===key;
    }):[];
    if(!nodes.length&&root)nodes=[root];
    nodes.forEach(function(node){
      if(!node.isConnected||!node.classList)return;
      if(typeof document!=='undefined'&&node.contains(document.activeElement)){
        var content=node.closest('section[id^="dm-"]');
        if(content){content.tabIndex=-1;content.focus({preventScroll:true});}
      }
      if(typeof window==='undefined'||!window.setTimeout||dnsMotionReduced()){node.remove();return;}
      // Collapse the space as well as fading the text; siblings should not jump.
      if(window.getComputedStyle&&node.style){
        var box=window.getComputedStyle(node);
        var metrics={
          'height':node.getBoundingClientRect().height+'px','opacity':box.opacity,
          'pt':box.paddingTop,'pb':box.paddingBottom,'mt':box.marginTop,'mb':box.marginBottom,
          'bt':box.borderTopWidth,'bb':box.borderBottomWidth
        };
        Object.keys(metrics).forEach(function(k){node.style.setProperty('--dm-notice-'+k,metrics[k]);});
        if(node.__dmNoticeExpand)node.__dmNoticeExpand.cancel();
        node.classList.add('dm-feedback-collapse');
      }
      node.classList.add('dm-feedback-leaving');
      window.setTimeout(function(){if(node.isConnected)node.remove();},dmFeedbackExitMs+20);
    });
  }
  if(type==='ok'&&record.timer===null&&typeof window!=='undefined'&&window.setTimeout)record.timer=window.setTimeout(dismiss,5500);
  root=E(tag||'div',{'class':(cls||'dm-inline-msg')+' '+type+' dm-feedback-managed'+(anim?' dm-feedback-arrival':''),
    'data-dm-feedback':key},[
    E('span',{'class':'dm-feedback-copy','role':type==='error'?'alert':'status'},text),
    (type==='error'||type==='warn')?E('button',{'type':'button','class':'cbi-button cbi-button-neutral dm-feedback-dismiss','aria-label':'Закрыть уведомление','click':dismiss},'×'):null
  ].filter(Boolean));
  if(firstInFlow&&anim&&root.animate&&typeof window!=='undefined'&&window.requestAnimationFrame&&!dnsMotionReduced()){
    window.requestAnimationFrame(function(){
      if(!root.isConnected||record.closed||messages[key]!==record)return;
      var style=window.getComputedStyle(root);
      root.__dmNoticeExpand=root.animate([
        {maxHeight:'0px',paddingTop:'0px',paddingBottom:'0px',marginTop:'0px',marginBottom:'0px',borderTopWidth:'0px',borderBottomWidth:'0px',overflow:'hidden'},
        {maxHeight:root.offsetHeight+'px',paddingTop:style.paddingTop,paddingBottom:style.paddingBottom,marginTop:style.marginTop,marginBottom:style.marginBottom,borderTopWidth:style.borderTopWidth,borderBottomWidth:style.borderBottomWidth,overflow:'hidden'}
      ],{duration:1530,easing:'cubic-bezier(.30,.28,.36,1)'});
    });
  }
  return root;
}

function localOperationFeedback(key,text,type,identity){
  var notice={key:key,text:text,type:type,id:identity};
  if(key==='slot-domains')state.slotDomainNotice=notice;
  else if(key==='device-dns')state.deviceBindingNotice=notice;
  return notice;
}
function renderLocalOperationFeedback(key,notice){
  return notice?managedFeedback(key,notice.text,notice.type,function(){
    if(key==='slot-domains'&&state.slotDomainNotice===notice)state.slotDomainNotice=null;
    else if(key==='device-dns'&&state.deviceBindingNotice===notice)state.deviceBindingNotice=null;
  }):null;
}

function setSettingFeedback(key,msg,type){
  state.settingMessageKey=String(key||'');
  state.settingMessage=String(msg||'');
  state.settingMessageType=type||'info';
}
function clearSettingFeedback(){
  state.settingMessageKey='';
  state.settingMessage='';
  state.settingMessageType='';
}
function settingFeedback(label,key){
  if(String(state.settingMessageKey||'')!==String(key||''))return null;
  var msg=String(state.settingMessage||'');
  if(!msg)return null;
  return managedFeedback('setting-'+key,msg,state.settingMessageType||'info',function(){
    if(state.settingMessageKey===key&&state.settingMessage===msg)clearSettingFeedback();
  },'dm-setting-feedback','span');
}
function setAction(ok,text,kind){state.lastActionRoute=state.activeTab;state.lastAction={ok:!!ok,text:String(text||''),kind:String(kind||((ok===true)?'ok':'error'))};}
function renderActionStatus(){
  var action=state.lastActionRoute==='dashboard'&&state.lastAction&&state.lastAction.text?{
    kind:state.lastAction.kind||((state.lastAction.ok===true)?'ok':'error'),
    text:state.lastAction.text
  }:null;
  if(!action)return null;
  return managedFeedback('overview-action',action.text,action.kind,function(){
    if(state.lastAction&&state.lastAction.text===action.text)state.lastAction=null;
  },'dm-applied');
}
function stripAnsi(s){
  return String(s||'')
    .replace(/\x1B\[[0-?]*[ -\/]*[@-~]/g,'')
    .replace(/\[[0-9;?]+m/g,'')
    .replace(/\r/g,'');
}
function rpcErrorText(err){
  var msg='';
  if(err){
    if(typeof err==='string')msg=err;
    else msg=err.message||err.error||err.description||'';
    if(!msg&&err.code!==undefined)msg='код '+err.code;
  }
  msg=stripAnsi(msg).replace(/\s+/g,' ').trim();
  return msg.length>220?msg.slice(0,217)+'…':msg;
}
function withRpcError(fallback,err){
  var d=rpcErrorText(err);
  return d?fallback+' '+d:fallback;
}
function hasPing(v){ return /^\d+$/.test(String(v===undefined||v===null?'':v)); }
function stateBadge(status,pingValue){
  var s=String(status||'').toUpperCase();
  if(s==='RUNNING')return badge('dm-warn','проверяется…',true);
  if(!s)return badge('dm-off','нет данных');
  if(s==='OK')return badge('dm-ok',hasPing(pingValue)?ping(pingValue)+' · доступен':'ответ получен');
  // A timeout, reset or 403 alone does not establish network filtering.
  switch(s){
  case 'HTTP_451': return badge('dm-bad','блокируется · HTTP 451');
  case 'HTTP_401':
  case 'HTTP_403': return badge('dm-bad','доступ отклонён · '+s.replace('_',' '));
  case 'CURL_TIMEOUT': return badge('dm-bad','не отвечает · тайм-аут');
  case 'CONNECTION_ERROR': return badge('dm-bad','ошибка соединения');
  case 'CURL_ERROR': return badge('dm-bad','ошибка запроса');
  case 'TLS_ERROR': return badge('dm-bad','ошибка TLS');
  case 'DNS_ERROR':
  case 'BOOTSTRAP_FAIL': return badge('dm-bad','не найден адрес сервера');
  case 'BAD_DOH_RESPONSE': return badge('dm-bad','неверный ответ DoH');
  case 'INTERNAL_TEST_QUERY_CREATE_FAIL': return badge('dm-warn','не удалось выполнить проверку');
  default:
    if(/^HTTP_[345][0-9]{2}$/.test(s))return badge('dm-bad','ошибка '+s.replace('_',' '));
  }
  return badge('dm-bad','недоступен');
}
function settingName(n){ var m={watchdog:'Проверка DNS',watchdog_autoreplace:'Автозамена DNS',force:'Принудительный DNS',browser_dns:'Подсказка браузерам',encrypted_dns:'Блокировка внешнего DNS на 853',dnsmasq_perf:'Увеличенный кэш DNS',hdp_query_log:'Журнал запросов',dc_cache:'Кэш DNSCrypt',dc_cache_size:'Размер кэша DNSCrypt',dc_cache_ttl:'Время хранения DNSCrypt',dc_force_tcp:'Только TCP',dc_block_ipv6:'Не возвращать IPv6-адреса (AAAA)',dc_block_unqualified:'Блокировать короткие имена',dc_block_undelegated:'Блокировать локальные домены',dc_query_log:'Журнал запросов',dc_journal:'Журнал DNS',dc_log_upgrade:'Формат журнала DNSCrypt'}; return m[n]||n; }
function versionState(v,available,latest,checked,okWord,pending,error,errorLabel){
  if(pending)return badge('dm-warn',(v?shortVal(v)+' · ':'')+'проверяется…',true);
  if(error)return E('span',{'class':'dm-version-error'},[badge(errorLabel?'dm-warn':'dm-bad',errorLabel||'ошибка'),E('span',{'class':'dm-version-error-text'},String(error).slice(0,180))]);
  if(!v)return badge('dm-bad','не установлена');
  if(yes(checked)&&yes(available))return badge('dm-warn',shortVal(v)+' → '+shortVal(latest||'новая версия')+' · неактуальна');
  if(yes(checked))return badge('dm-ok',shortVal(v)+' · '+okWord);
  return badge('dm-off',shortVal(v)+' · проверка не выполнена');
}
function catalogVersionState(v,rev,total,available,latest,latestRev,checked,pending,error){
  if(pending)return badge('dm-warn',(v?shortVal(v)+(rev?' rev.'+shortVal(rev):'')+' · ':'')+'проверяется…',true);
  if(error)return E('span',{'class':'dm-version-error'},[badge('dm-bad','ошибка'),E('span',{'class':'dm-version-error-text'},String(error).slice(0,180))]);
  if(!v)return badge('dm-bad','не установлен');
  var local=shortVal(v)+(rev?' rev.'+shortVal(rev):'');
  if(yes(checked)&&yes(available)){
    var tail=latest?shortVal(latest):'новая версия';
    if(latestRev)tail+=' rev.'+shortVal(latestRev);
    return badge('dm-warn',local+' → '+tail+' · неактуален');
  }
  if(yes(checked)&&latest)return badge('dm-ok',local+' · актуален');
  return badge('dm-off',local+' · проверка не выполнена');
}

function hasAvailableUpdates(st){
  return (yes(st.manager_check_ok)&&!st.manager_update_error&&yes(st.manager_update_available)) ||
    (yes(st.luci_update_checked)&&!st.luci_update_error&&yes(st.luci_update_available)) ||
    (yes(st.catalog_check_ok)&&!st.catalog_update_error&&yes(st.catalog_update_available)) ||
    false;
}

var dmThemeWatch=null;
function dmThemeValue(value){
  value=String(value||'').trim().toLowerCase();
  return value==='dark'||value==='light'?value:'';
}
function dmThemeBackground(style){
  // Computed colors for conventional LuCI themes are sRGB rgb()/rgba().
  var c=String(style&&style.backgroundColor||'').match(/^rgba?\(\s*([\d.]+)[, ]+([\d.]+)[, ]+([\d.]+)(?:[, /]+([\d.]+))?\s*\)$/i);
  if(!c||(c[4]!=null&&Number(c[4])<0.7))return '';
  return (0.2126*Number(c[1])+0.7152*Number(c[2])+0.0722*Number(c[3]))<128?'dark':'light';
}
function dmResolveTheme(html,body,media,readStyle){
  var argon=html.getAttribute('data-argon-mode');
  var theme=dmThemeValue(argon);
  if(theme)return theme;
  if(argon==='normal'||argon==='auto'||argon==='system')return media&&media.matches?'dark':'light';
  var hosts=[html,body].filter(Boolean);
  for(var i=0;i<hosts.length;i++){
    var el=hosts[i];
    theme=dmThemeValue(el.getAttribute('data-bs-theme'))||dmThemeValue(el.getAttribute('data-theme'))||
      dmThemeValue(el.getAttribute('data-color-mode'))||dmThemeValue(el.getAttribute('data-color-scheme'));
    if(theme)return theme;
    var native=el.getAttribute('data-darkmode');
    if(native==='true'||native==='false')return native==='true'?'dark':'light';
  }
  for(var k=0;k<hosts.length;k++){
    var cls=hosts[k].classList;
    if(cls&&(cls.contains('dark')||cls.contains('dark-mode')||cls.contains('theme-dark')))return 'dark';
    if(cls&&(cls.contains('light')||cls.contains('light-mode')||cls.contains('theme-light')))return 'light';
  }
  // Old Argon and custom themes can set CSS alone. Sample LuCI surfaces,
  // never cards or elements painted by DNS Manager itself.
  var main=document.getElementById('maincontent');
  var surfaces=[main,main&&main.closest?main.closest('.main-right,.vt-frame'):null,body,html];
  for(var j=0;j<surfaces.length;j++){
    if(!surfaces[j]||!readStyle)continue;
    var style=readStyle(surfaces[j]);
    theme=dmThemeValue(style.colorScheme)||dmThemeBackground(style);
    if(theme)return theme;
  }
  return media&&media.matches?'dark':'light';
}
function dmWatchTheme(){
  if(!document.documentElement)return;
  if(dmThemeWatch){dmThemeWatch.sync();return;}
  var html=document.documentElement,body=document.body;
  var media=window.matchMedia?window.matchMedia('(prefers-color-scheme: dark)'):null;
  var readStyle=window.getComputedStyle?window.getComputedStyle.bind(window):null;
  var frame=null,watch=null;
  function sync(){
    var theme=dmResolveTheme(html,body,media,readStyle);
    if(html.getAttribute('data-dm-palette')!==theme)html.setAttribute('data-dm-palette',theme);
  }
  function queue(){
    if(frame!==null)return;
    frame=window.requestAnimationFrame(function(){frame=null;sync();});
  }
  function assetLoaded(e){if(e.target&&e.target.rel==='stylesheet')queue();}
  function hostTransition(e){
    if(e.propertyName!=='background-color'&&e.propertyName!=='color')return;
    if(e.target===html||e.target===body||(e.target.matches&&e.target.matches('#maincontent,.main-right,.vt-frame')))queue();
  }
  if(typeof MutationObserver!=='undefined'&&window.requestAnimationFrame){
    watch=new MutationObserver(queue);
    var attrs={attributes:true,attributeFilter:['class','style','data-darkmode','data-theme','data-bs-theme','data-color-mode','data-color-scheme','data-argon-mode']};
    [html,body,document.getElementById('maincontent')].filter(Boolean).forEach(function(node){watch.observe(node,attrs);});
    if(document.head)watch.observe(document.head,{childList:true});
    document.addEventListener('load',assetLoaded,true);
    document.addEventListener('transitionend',hostTransition,true);
  }
  if(media&&media.addEventListener)media.addEventListener('change',sync);
  else if(media&&media.addListener)media.addListener(sync);
  dmThemeWatch={sync:sync,stop:function(){
    if(watch)watch.disconnect();
    if(frame!==null)window.cancelAnimationFrame(frame);
    document.removeEventListener('load',assetLoaded,true);
    document.removeEventListener('transitionend',hostTransition,true);
    if(media&&media.removeEventListener)media.removeEventListener('change',sync);
    else if(media&&media.removeListener)media.removeListener(sync);
    html.removeAttribute('data-dm-palette');dmThemeWatch=null;
  }};
  sync();
}

function injectStyle(root){
  var css = ''+
  '.dm-dashboard .dm-dns-live{animation:dm-dns-breathe 3s ease-in-out infinite}'+
  '@keyframes dm-dns-breathe{0%,100%{box-shadow:0 0 0 0 rgba(44,165,100,.18)}50%{box-shadow:0 0 0 6px rgba(44,165,100,.08),0 0 18px rgba(44,165,100,.3)}}'+
  '.dm-dashboard .dm-dns-flow{--path-ink:#223344;--path-muted:#526678;--path-panel:#f3f6f7;--path-node:#fff;--path-line:#ced9df;--path-pulse:#116e59;--path-cache:#2d58a6;--path-pattern:rgba(80,113,130,.18);container-type:inline-size;margin-top:18px;padding-top:14px;border-top:1px solid var(--design-line);min-width:0}'+
  'html[data-dm-palette="dark"] .dm-dashboard .dm-dns-flow{--path-ink:#edf5ee;--path-muted:#9caca8;--path-panel:#151a1b;--path-node:#1d2525;--path-line:#3b4c49;--path-pulse:#c2f35b;--path-cache:#79dafa;--path-pattern:rgba(166,198,181,.16)}'+
  '.dm-flow-head,.dm-flow-result,.dm-flow-legend,.dm-flow-history-title{display:flex;align-items:center;justify-content:space-between;gap:7px 12px;flex-wrap:wrap}'+
  '.dm-flow-mode{font-size:11px;padding:3px 8px;border:1px solid var(--design-line);border-radius:20px}'+
  '.dm-flow-grid{--dm-flow-motion:dm-path-x;display:grid;grid-template-columns:1fr minmax(20px,.27fr) 1.15fr minmax(20px,.27fr) 1fr minmax(20px,.27fr) 1.3fr;grid-template-areas:"client w1 router w2 engine w3 upstream" ". . wc cache cache . ." ". . wd wd wd wd wd";grid-template-rows:auto auto auto;align-items:center;min-width:0;margin:12px 0 8px;padding:clamp(12px,2.4vw,25px);border:1px solid var(--path-line);border-radius:12px;background:radial-gradient(var(--path-pattern) .75px,transparent 1px) 0 0/14px 14px,var(--path-panel);color:var(--path-ink)}'+
  '@media(prefers-reduced-motion:no-preference){.dm-flow-node{transition:border-color 1.58s cubic-bezier(.27,.57,.33,1),background-color 1.58s cubic-bezier(.27,.57,.33,1)}.dm-flow-wire{transition:color 1.58s ease}.dm-flow-log-new{animation:dm-flow-row-in 1.67s cubic-bezier(.27,.57,.33,1) both}@keyframes dm-flow-row-in{from{opacity:.66}to{opacity:1}}}'+
  '.dm-flow-node{min-width:0;padding:12px;border:1px solid var(--path-line);border-radius:9px;background:var(--path-node);overflow-wrap:anywhere;box-shadow:0 3px 12px rgba(0,0,0,.06)}'+
  '.dm-flow-node small{display:block;color:var(--path-muted);margin-bottom:5px;font:10px/1.35 monospace;letter-spacing:.045em}'+
  '.dm-flow-node strong{display:block;font-size:13px;line-height:1.3}'+
  '.dm-flow-node span,.dm-flow-legend{display:block;color:var(--path-muted);font-size:11px;margin-top:4px}'+
  '.dm-flow-client{grid-area:client}.dm-flow-router{grid-area:router;border-color:var(--path-pulse)}.dm-flow-engine{grid-area:engine}.dm-flow-upstream{grid-area:upstream}.dm-flow-cache{grid-area:cache;margin-top:14px}'+
  '.dm-flow-wire{position:relative;display:grid;place-items:center;min-height:20px;color:var(--path-line);overflow:hidden}'+
  '.dm-flow-wire:before{content:"";height:1px;width:100%;background:currentColor}'+
  '.dm-flow-wire:after{content:"";position:absolute;right:2px;width:5px;height:5px;border-right:1px solid currentColor;border-top:1px solid currentColor;transform:rotate(45deg)}'+
  '.dm-flow-wire-1{grid-area:w1}.dm-flow-wire-2{grid-area:w2}.dm-flow-wire-3{grid-area:w3}'+
  '.dm-flow-wire-c{grid-area:wc;align-self:stretch;color:var(--path-line)}'+
  '.dm-flow-wire-c:before{position:absolute;height:55%;top:0;left:50%;width:50%;background:transparent;border-left:1px solid currentColor;border-bottom:1px solid currentColor;border-bottom-left-radius:9px}'+
  '.dm-flow-wire-c:after{top:calc(55% - 3px)}'+
  '.dm-flow-wire-d{grid-area:wd;display:none;margin:5px 5% 0 11%}'+
  '.dm-flow-grid[data-path*="d"] .dm-flow-wire-d{display:grid}'+
  '.dm-dns-flow[data-dm-flow-enabled="1"] .dm-flow-grid:not([data-path*="d"]) .dm-flow-wire-d{display:grid;visibility:hidden}'+
  '.dm-flow-wire-d:before{width:100%;border-top:1px dashed currentColor;background:none;height:0}'+
  '.dm-flow-wire-d:after{right:1px}'+
  '.dm-flow-wire i{position:absolute;left:0;top:calc(50% - 2px);width:100%;height:4px;pointer-events:none;background:linear-gradient(90deg,transparent 11%,color-mix(in srgb,currentColor 24%,transparent) 31%,currentColor 54%,color-mix(in srgb,currentColor 58%,transparent) 62%,transparent 72%);opacity:0}'+
  '.dm-flow-wire-c i{left:50%;top:55%;width:5px;height:5px;border-radius:50%;background:currentColor;box-shadow:0 0 5px color-mix(in srgb,currentColor 58%,transparent)}'+
  '.dm-flow-grid[data-path*="1"] .dm-flow-wire-1,.dm-flow-grid[data-path*="2"] .dm-flow-wire-2,.dm-flow-grid[data-path*="3"] .dm-flow-wire-3,.dm-flow-grid[data-path*="d"] .dm-flow-wire-d{color:var(--path-pulse)}'+
  '.dm-flow-grid[data-path*="c"] .dm-flow-wire-c{color:var(--path-cache)}'+
  '.dm-flow-grid[data-path*="2"] .dm-flow-engine,.dm-flow-grid[data-path*="3"] .dm-flow-upstream,.dm-flow-grid[data-path*="d"] .dm-flow-upstream{border-color:var(--path-pulse)}'+
  '.dm-flow-grid[data-dm-flow-burst]{--dm-flow-pulse-duration:.96s;--dm-flow-cache-duration:.85s;--dm-flow-cache-delay:.18s;--dm-flow-configured-delay:.48s;--dm-flow-wire-delay:.27s}'+
  '.dm-flow-grid[data-configured-pulse] .dm-flow-wire-3 i{color:var(--path-muted);animation:var(--dm-flow-motion) var(--dm-flow-pulse-duration,1.25s) cubic-bezier(.28,.50,.40,.96) var(--dm-flow-configured-delay,.62s) both}'+
  '.dm-flow-grid[data-configured] .dm-flow-wire-3:before{height:0;border-top:1px dashed var(--path-muted);background:none}.dm-flow-grid[data-configured] .dm-flow-wire-3:after{color:var(--path-muted)}'+
  '@container(max-width:620px){.dm-flow-grid[data-configured] .dm-flow-wire-3:before{height:100%;width:0;border-top:0;border-left:1px dashed var(--path-muted)}}'+
  '.dm-flow-grid[data-path*="c"] .dm-flow-cache,.dm-flow-grid[data-path*="k"] .dm-flow-engine{border-color:var(--path-cache)}'+
  '.dm-flow-grid[data-pulse*="k"] .dm-flow-engine{animation:dm-path-cache-node var(--dm-flow-cache-duration,1.15s) ease-out var(--dm-flow-cache-delay,.4s) both}'+
  '@keyframes dm-path-cache-node{0%,100%{box-shadow:0 3px 12px rgba(0,0,0,.06)}45%{box-shadow:0 0 13px color-mix(in srgb,var(--path-cache) 42%,transparent)}}'+
  '.dm-flow-grid[data-pulse*="1"] .dm-flow-wire-1 i,.dm-flow-grid[data-pulse*="2"] .dm-flow-wire-2 i,.dm-flow-grid[data-pulse*="3"] .dm-flow-wire-3 i,.dm-flow-grid[data-pulse*="d"] .dm-flow-wire-d i{animation:var(--dm-flow-motion) var(--dm-flow-pulse-duration,1.25s) cubic-bezier(.28,.50,.40,.96) both}'+
  '.dm-flow-grid[data-pulse*="c"] .dm-flow-wire-c i{animation:dm-path-c var(--dm-flow-pulse-duration,1.25s) cubic-bezier(.28,.50,.40,.96) both}'+
  '.dm-flow-grid[data-pulse^="1"] .dm-flow-wire-2 i,.dm-flow-grid[data-pulse*="c"] .dm-flow-wire-c i{animation-delay:var(--dm-flow-wire-delay,.45s)}'+
  '.dm-flow-grid[data-pulse*="23"] .dm-flow-wire-3 i{animation-delay:var(--dm-flow-wire-delay,.36s)}.dm-flow-grid[data-pulse*="123"] .dm-flow-wire-3 i{animation-delay:calc(var(--dm-flow-wire-delay,.36s) + var(--dm-flow-wire-delay,.36s))}'+
  '@keyframes dm-path-x{0%{transform:translateX(-73%);opacity:0}28%{opacity:.68}56%{opacity:.9}100%{transform:translateX(69%);opacity:0}}'+
  '@keyframes dm-path-y{0%{transform:translateY(-73%);opacity:0}28%{opacity:.68}56%{opacity:.9}100%{transform:translateY(69%);opacity:0}}'+
  '@keyframes dm-path-c{0%{left:50%;top:0;opacity:0}23%{opacity:.52}50%{left:50%;top:55%;opacity:.82}100%{left:calc(100% - 5px);top:55%;opacity:0}}'+
  '.dm-flow-legend{display:flex;margin-bottom:9px}'+
  '.dm-flow-result{padding:9px 11px;border:1px solid var(--path-line);border-radius:8px;background:var(--path-panel);font-size:12px}'+
  '.dm-flow-sample{min-width:0;min-block-size:1.35em;overflow-wrap:anywhere}'+
  '.dm-dns-flow[data-dm-flow-enabled="1"] .dm-flow-result{display:grid;grid-template-columns:minmax(0,1fr) auto;align-items:center}.dm-dns-flow[data-dm-flow-enabled="1"] .dm-flow-sample{display:-webkit-box;-webkit-box-orient:vertical;-webkit-line-clamp:2;min-block-size:2lh;overflow:hidden}.dm-dns-flow[data-dm-flow-enabled="1"] :is(.dm-flow-client,.dm-flow-engine,.dm-flow-upstream){align-self:stretch}.dm-dns-flow[data-dm-flow-enabled="1"] :is(.dm-flow-client,.dm-flow-engine,.dm-flow-upstream) strong,.dm-dns-flow[data-dm-flow-enabled="1"] :is(.dm-flow-client,.dm-flow-engine,.dm-flow-upstream) span{display:-webkit-box;-webkit-box-orient:vertical;-webkit-line-clamp:2;min-block-size:2lh;overflow:hidden}'+
  '@container(max-width:620px){.dm-dns-flow[data-dm-flow-enabled="1"] .dm-flow-result{grid-template-columns:minmax(0,1fr)}.dm-dns-flow[data-dm-flow-enabled="1"] .dm-flow-sample{-webkit-line-clamp:4;min-block-size:4lh}.dm-dns-flow[data-dm-flow-enabled="1"] :is(.dm-flow-client,.dm-flow-engine,.dm-flow-upstream){display:grid;grid-template-columns:max-content minmax(0,1fr);align-items:start;gap:3px 6px}.dm-dns-flow[data-dm-flow-enabled="1"] :is(.dm-flow-client,.dm-flow-engine,.dm-flow-upstream) small{margin:2px 0 0}.dm-dns-flow[data-dm-flow-enabled="1"] :is(.dm-flow-client,.dm-flow-engine,.dm-flow-upstream) :is(strong,span){margin:0}.dm-dns-flow[data-dm-flow-enabled="1"] :is(.dm-flow-client,.dm-flow-engine,.dm-flow-upstream) span{grid-column:1/-1;-webkit-line-clamp:1;min-block-size:1lh}}'+
  '.dm-flow-details{margin-top:13px;border-top:1px solid var(--design-line);padding-top:8px}.dm-flow-details>summary{cursor:pointer;padding:5px 2px;font-size:12px;font-weight:650}.dm-flow-details>summary::marker{color:var(--path-pulse)}.dm-flow-details>summary:focus-visible{outline:2px solid var(--path-pulse);outline-offset:1px}.dm-flow-details[open] .dm-flow-history{padding-top:5px;animation:dm-flow-reveal 1.64s cubic-bezier(.27,.57,.33,1) both}@keyframes dm-flow-reveal{from{opacity:.72}to{opacity:1}}@media(prefers-reduced-motion:reduce){.dm-flow-details[open] .dm-flow-history{animation:none}}'+
  '.dm-flow-history-title{font-size:12px;margin-bottom:5px;min-height:26px}'+
  '.dm-dashboard .dm-flow-row-client{display:block;color:var(--path-muted,inherit);font-size:10px;font-weight:450;line-height:1.35;margin-top:2px}.dm-dashboard .dm-flow-row-client:empty{display:none}'+
  '.dm-dashboard .dm-flow-logrow,.dm-dashboard .dm-flow-follow{border:1px solid var(--path-line);background:var(--path-node);color:var(--path-ink);border-radius:6px;cursor:pointer}'+
  '.dm-dashboard .dm-flow-follow{padding:4px 8px;font-size:11px}'+
  '.dm-dashboard .dm-flow-logrow,.dm-dashboard .dm-flow-loghead{width:100%;margin-bottom:4px;display:grid;grid-template-columns:64px minmax(110px,1fr) minmax(120px,.6fr) minmax(0,1.6fr);gap:7px;text-align:left;align-items:baseline;font-size:11px;overflow-wrap:anywhere}.dm-dashboard .dm-flow-logrow{padding:6px 8px}.dm-dashboard .dm-flow-loghead{box-sizing:border-box;padding:2px 9px;color:var(--path-muted);font-weight:600}'+
  '@container(max-width:620px){.dm-dashboard .dm-flow-loghead{display:none}}'+
  '.dm-flow-logrow span,.dm-flow-logrow small{color:var(--path-muted)}.dm-flow-qtype{font-variant-numeric:tabular-nums}'+
  '.dm-flow-sample[data-flow-result],.dm-flow-logrow[data-flow-result]{--dm-flow-result-ink:var(--path-pulse)}'+
  '.dm-flow-sample[data-flow-result$="-cache"],.dm-flow-logrow[data-flow-result$="-cache"]{--dm-flow-result-ink:var(--path-cache)}'+
  '.dm-flow-sample[data-flow-result]{border-inline-start:2px solid var(--dm-flow-result-ink);padding-inline-start:8px}'+
  '.dm-flow-logrow[data-flow-result] span:last-child{justify-self:start;padding:2px 6px;border-radius:5px;color:var(--dm-flow-result-ink);background:color-mix(in srgb,var(--dm-flow-result-ink) 10%,var(--path-node))}'+
  '.dm-dashboard .dm-flow-logrow[data-flow-result$="-cache"][aria-pressed="true"]{border-color:var(--path-cache)}'+
  '.dm-flow-grid[data-path*="k"] .dm-flow-engine{background:color-mix(in srgb,var(--path-cache) 8%,var(--path-node))}'+
  '.dm-dashboard .dm-flow-logrow[aria-pressed="true"],.dm-dashboard .dm-flow-logrow:hover,.dm-dashboard .dm-flow-follow:hover{border-color:var(--path-pulse)}'+
  '.dm-dashboard .dm-flow-logrow:focus-visible,.dm-dashboard .dm-flow-follow:focus-visible{outline:2px solid var(--path-pulse);outline-offset:1px}'+
  '@container(max-width:620px){.dm-flow-grid{--dm-flow-motion:dm-path-y;grid-template-columns:1fr;grid-template-areas:"client" "w1" "router" "w2" "engine" "w3" "wd" "upstream" "cache";padding:12px}.dm-flow-node{padding:7px 9px}.dm-flow-node small,.dm-flow-node strong,.dm-flow-node span{display:inline;margin-right:6px}.dm-flow-cache{margin-top:10px}.dm-flow-wire-c{display:none}.dm-flow-grid[data-pulse*="c"] .dm-flow-cache{animation:dm-path-local var(--dm-flow-pulse-duration,1.2s) ease-out both}.dm-flow-wire:before,.dm-flow-wire-c:before{position:static;width:1px;height:100%;background:currentColor;border:0;margin:0}.dm-flow-wire:after,.dm-flow-wire-c:after{right:auto;left:calc(50% - 3px);top:auto;bottom:3px;transform:rotate(135deg)}.dm-flow-wire i,.dm-flow-wire-c i{top:0;left:calc(50% - 2px);width:4px;height:100%;background:linear-gradient(180deg,transparent 11%,color-mix(in srgb,currentColor 24%,transparent) 31%,currentColor 54%,color-mix(in srgb,currentColor 58%,transparent) 62%,transparent 72%)}.dm-flow-wire-d{display:none;margin:0}.dm-flow-grid[data-path*="d"] .dm-flow-wire-d{display:grid}.dm-flow-grid[data-pulse*="c"] .dm-flow-wire-c i{animation-name:dm-path-y}.dm-dashboard .dm-flow-logrow{grid-template-columns:54px minmax(0,1fr) minmax(72px,96px)}.dm-flow-logrow span{grid-column:2/-1}}'+
  '.dm-flow-grid[data-flow-activity] .dm-flow-router{animation:dm-flow-activity 1.85s cubic-bezier(.27,.57,.33,1) both}@keyframes dm-flow-activity{0%,100%{box-shadow:0 3px 12px rgba(0,0,0,.06)}48%{box-shadow:0 0 0 3px color-mix(in srgb,var(--path-pulse) 11%,transparent),0 0 16px color-mix(in srgb,var(--path-pulse) 17%,transparent)}}'+
  '@media(prefers-reduced-motion:reduce){.dm-flow-grid[data-flow-activity] .dm-flow-router{animation:none}}'+
  '@keyframes dm-path-local{from{box-shadow:0 0 0 2px var(--path-cache)}to{box-shadow:0 0 0 7px transparent}}'+
  '@media(prefers-reduced-motion:reduce){.dm-dashboard .dm-dns-live,.dm-flow-grid[data-pulse] .dm-flow-wire i,.dm-flow-grid[data-configured-pulse] .dm-flow-wire i,.dm-flow-grid[data-pulse] .dm-flow-cache,.dm-flow-grid[data-pulse*="k"] .dm-flow-engine{animation:none!important}}'+
  '.dm-dashboard #dm-runtime-internet .dm-dot{position:relative}.dm-internet-reading{font-variant-numeric:tabular-nums}'+
  '.dm-dashboard #dm-runtime-internet .dm-badge.dm-ok .dm-dot:after{content:"";position:absolute;inset:0;border-radius:inherit;background:currentColor;pointer-events:none;animation:dm-internet-breathe 3.8s ease-in-out infinite}'+
  '@keyframes dm-internet-breathe{0%,100%{opacity:.13;transform:scale(1.05)}50%{opacity:.34;transform:scale(1.66)}}'+
  '.dm-versions-card [data-dm-version-check][aria-disabled="true"]{opacity:.65;cursor:progress}'+
  '.dm-wrap #dm-overview .dm-versions-card .dm-version-line{display:grid;grid-template-columns:minmax(0,.92fr) minmax(0,1.08fr);align-items:center;gap:8px}.dm-versions-card .dm-version-name{min-width:0;overflow-wrap:anywhere}.dm-versions-card .dm-version-state .dm-badge{white-space:normal;overflow-wrap:anywhere}.dm-versions-card .dm-version-line[data-dm-version-busy] .dm-version-state{display:flex;align-items:center;min-block-size:2.55em}.dm-versions-card [data-dm-version-progress]{display:grid;grid-template-columns:minmax(0,1fr) auto;align-items:center;gap:10px;font-size:13px;line-height:1.35}.dm-versions-card [data-dm-version-intro][hidden],.dm-versions-card [data-dm-version-progress][hidden]{display:none}.dm-version-phase{display:flex;align-items:center;min-block-size:3.1em;overflow-wrap:anywhere}.dm-version-clock{font-variant-numeric:tabular-nums;white-space:nowrap;min-inline-size:8ch;text-align:end;opacity:.82}'+
  '.dm-profile-run[data-dm-profile-progress-live] .dm-profile-progress-status,.dm-profile-run[data-dm-profile-progress-live] .dm-profile-progress-detail{min-block-size:2lh}.dm-profile-run[data-dm-profile-progress-live] .dm-profile-progress-detail{min-block-size:3lh}.dm-catalog-progress:has([data-dm-catalog-progress-live]) [data-progress-title],.dm-catalog-progress:has([data-dm-catalog-progress-live]) [data-progress-count],.dm-catalog-progress:has([data-dm-catalog-progress-live]) [data-progress-phase]{min-block-size:2lh}@media(max-width:480px){.dm-catalog-progress:has([data-dm-catalog-progress-live]) [data-progress-count]{min-block-size:3lh}}'+
  '.dm-dashboard .dm-versions-scan{height:3px;margin:6px 0 10px;border-radius:4px;overflow:hidden;background:rgba(127,127,127,.17)}'+
  '.dm-dashboard .dm-versions-scan:before{content:"";display:block;width:40%;height:100%;border-radius:4px;background:linear-gradient(90deg,transparent,#9a71dd,#238755);animation:dm-version-sweep 1.25s ease-in-out infinite}'+
  '@keyframes dm-version-sweep{from{transform:translateX(-100%)}to{transform:translateX(250%)}}'+
  '@media(prefers-reduced-motion:reduce){.dm-dashboard .dm-system-card .dm-system-meter-track i,.dm-system-internet .dm-badge{transition:none}.dm-dashboard #dm-runtime-internet .dm-badge.dm-ok .dm-dot,.dm-dashboard .dm-versions-scan:before{animation:none}.dm-dashboard #dm-runtime-internet .dm-badge.dm-ok .dm-dot:after{content:none;animation:none}}'+
  '@keyframes dm-check-pulse{from{opacity:.35}to{opacity:1}}.dm-badge-checking .dm-dot{animation:dm-check-pulse .8s ease-in-out infinite alternate}@media(prefers-reduced-motion:reduce){.dm-badge-checking .dm-dot{animation:none}}'+
  '@keyframes dm-spin{to{transform:rotate(360deg)}}.dm-pending:before,.dm-setting-saving .dm-setting-title:before,.dm-applied.running strong:before{content:"";display:inline-block;width:11px;height:11px;margin-right:7px;vertical-align:-1px;border:2px solid currentColor;border-right-color:transparent;border-radius:50%;animation:dm-spin .85s linear infinite}@media(prefers-reduced-motion:reduce){.dm-pending:before,.dm-setting-saving .dm-setting-title:before,.dm-applied.running strong:before{animation:none}}'+
  '.dm-wrap{display:flex;flex-direction:column;gap:12px;width:100%;max-width:none;box-sizing:border-box;padding-bottom:28px}'+
  '.dm-header{display:flex;align-items:center;gap:9px;flex-wrap:wrap}.dm-header h2{margin:0;font-size:13px;font-weight:600}.dm-header-by{font-size:13px;opacity:.60}.dm-header-actions{display:flex;gap:7px;margin-left:auto;flex-wrap:wrap}.dm-header-actions .cbi-button{padding:5px 11px;font-size:12.5px}'+
  '.dm-load-wrap{min-width:220px;max-width:430px;width:100%}.dm-load-line{display:flex;align-items:center;gap:9px}.dm-load-track{height:8px;flex:1;min-width:120px;border-radius:999px;background:rgba(110,118,129,.16);overflow:hidden}.dm-load-fill{height:100%;border-radius:999px;background:#1a7f37;transition:width 1.65s cubic-bezier(.22,.61,.36,1)}.dm-load-value{min-width:38px;font-size:12px;font-weight:700;text-align:right}.dm-load-meta{font-size:10.5px;opacity:.58;margin-top:3px}'+
  '.dm-profile-run .dm-mem-line{margin:10px 0}.dm-profile-run .dm-mem-fill{background:linear-gradient(95deg,#578ac9,#4bbca6);transition:width 1.65s cubic-bezier(.22,.61,.36,1)}.dm-profile-run .dm-profile-indeterminate .dm-mem-fill{animation:dm-profile-drift 2.45s ease-in-out infinite alternate}.dm-profile-run .dm-profile-output{max-height:230px;overflow:auto;white-space:pre-wrap;overflow-wrap:anywhere;margin:8px 0 0;padding:10px;border-radius:8px;font:11px/1.5 ui-monospace,monospace;background:rgba(127,127,127,.08)}.dm-profile-run [hidden]{display:none!important}@keyframes dm-profile-drift{from{transform:translateX(-45%)}to{transform:translateX(345%)}}@media(prefers-reduced-motion:reduce){.dm-profile-run .dm-mem-fill{transition:none!important;animation:none!important}}'+
  '.dm-mem-wrap{min-width:220px;max-width:430px;width:100%}.dm-mem-line{display:flex;align-items:center;gap:9px}.dm-mem-track{height:8px;flex:1;min-width:120px;border-radius:999px;background:rgba(110,118,129,.16);overflow:hidden}.dm-mem-fill{height:100%;border-radius:999px;background:#1a7f37;transition:width 1.65s cubic-bezier(.22,.61,.36,1)}.dm-mem-value{font-size:12px;font-weight:700;white-space:nowrap}.dm-mem-meta{font-size:10.5px;opacity:.58;margin-top:3px}'+
  ".dm-test-age-list{display:flex;flex-direction:column;gap:0;margin:0;padding:0}.dm-test-age-row{display:grid;grid-template-columns:minmax(0,1fr) 90px 20px;align-items:center;gap:8px;min-height:36px;margin:0;padding:3px 0;border:0!important}.dm-test-age-label{font-size:13px;font-weight:600;white-space:nowrap}.dm-test-age-unit,.dm-watchdog-unit{font-size:12px;opacity:.62;white-space:nowrap}.dm-test-age-common{display:flex;align-items:center;gap:8px;flex-wrap:wrap}.dm-test-age-common .dm-input{width:60px!important;min-width:60px!important;margin:0;box-sizing:border-box}.dm-test-age-common .cbi-button{margin:0}.dm-test-age-row .dm-input{width:90px!important;margin:0;box-sizing:border-box}.dm-test-age-list + .dm-actions{margin-top:10px}.dm-watchdog-list{display:flex;flex-direction:column;gap:1px;margin-top:5px}.dm-watchdog-row{display:grid;grid-template-columns:minmax(180px,1fr) 105px 90px;align-items:center;gap:9px;min-height:36px;padding:3px 0}.dm-watchdog-row .dm-setting-title{font-size:12.5px}.dm-setting-range{font-size:11px;opacity:.55;white-space:nowrap}.dm-watchdog-row .dm-input{width:105px!important;margin:0;box-sizing:border-box}.dm-watchdog-save{display:flex;align-items:center;gap:9px;flex-wrap:wrap;margin-top:12px}.dm-watchdog-save .cbi-button{padding:5px 12px;font-size:12.5px}.dm-watchdog-advanced{margin-top:8px;border-top:1px solid rgba(110,118,129,.14);padding-top:8px}.dm-watchdog-advanced>summary{cursor:pointer;font-size:12.5px;font-weight:600;opacity:.72;list-style:none}.dm-watchdog-advanced>summary::-webkit-details-marker{display:none}.dm-watchdog-advanced>summary:before{content:'▸';display:inline-block;margin-right:6px;transition:transform 1.15s ease}.dm-watchdog-advanced[open]>summary:before{transform:rotate(90deg)}.dm-setting-feedback{font-size:11.5px;line-height:1.3;white-space:nowrap}.dm-setting-feedback.ok{color:#1a7f37}.dm-setting-feedback.error{color:#cf222e}.dm-setting-feedback.info{opacity:.65}"+
  '.dm-card{min-width:0;box-sizing:border-box;background:var(--background-color-medium,transparent);border:1px solid rgba(0,0,0,.08);border-radius:11px;padding:15px 18px;box-shadow:0 1px 3px rgba(0,0,0,.04),0 1px 2px rgba(0,0,0,.03);overflow-wrap:break-word}.dm-card:hover{box-shadow:0 2px 7px rgba(0,0,0,.06)}'+
  'html[data-dm-palette="dark"] .dm-card{background:#1c2128;border-color:rgba(255,255,255,.10);box-shadow:0 1px 3px rgba(0,0,0,.22)}'+
  '.dm-diagnostic-controls{align-items:center}.dm-diagnostic-controls input{min-width:0;max-width:100%;flex:1 1 195px}.dm-diagnostic-controls select{width:auto;max-width:100%}.dm-diagnostic-result{display:flow-root}.dm-diagnostic-result pre{white-space:pre-wrap;overflow-wrap:anywhere}'+
  '.dm-version-action{display:flex;align-items:center;gap:7px;flex-wrap:wrap}.dm-version-action .cbi-button{padding:4px 9px;font-size:12px}.dm-version-error{display:inline-flex;align-items:center;gap:7px;flex-wrap:wrap}.dm-version-error-text{font-size:11.5px;opacity:.72}.dm-version-line{display:flex;align-items:center;gap:9px;margin:7px 0;flex-wrap:wrap}.dm-version-name{font-size:13px;font-weight:600;flex:0 1 160px;min-width:135px}.dm-version-state{min-width:0;flex:1 1 auto}.dm-card h3{margin:0 0 10px;font-size:15px;font-weight:600;display:flex;align-items:center;gap:7px;flex-wrap:wrap}.dm-doh-profile{display:inline-flex;align-items:center;gap:5px;margin-left:auto;padding:4px 9px;border:1px solid rgba(110,118,129,.18);border-radius:999px;background:rgba(110,118,129,.06);font-size:11.5px;font-weight:500;white-space:nowrap}.dm-doh-profile-label{opacity:.62}.dm-doh-profile-value{font-weight:650}.dm-row{display:flex;align-items:center;gap:10px;margin:6px 0;font-size:13px;flex-wrap:wrap}.dm-label{opacity:.65;flex-shrink:0}.dm-row-value{overflow-wrap:anywhere}'+
  '.dm-badge{display:inline-flex;align-items:center;gap:6px;padding:3px 10px;border-radius:999px;font-size:12px;font-weight:600;white-space:nowrap}.dm-dot{width:8px;height:8px;border-radius:50%;display:inline-block;flex-shrink:0}'+
  '.dm-ok{background:rgba(46,160,67,.12);color:#1a7f37}.dm-ok .dm-dot{background:#1a7f37}.dm-bad{background:rgba(207,34,46,.10);color:#cf222e}.dm-bad .dm-dot{background:#cf222e}.dm-warn{background:rgba(191,135,0,.12);color:#9a6700}.dm-warn .dm-dot{background:#9a6700}.dm-off{background:rgba(9,105,218,.10);color:#0969da}.dm-off .dm-dot{background:#0969da}.dm-muted{background:transparent;color:inherit;opacity:.6}.dm-muted .dm-dot{background:currentColor}'+
  '.dm-engine-choices{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,240px),1fr));gap:12px;margin:14px 0}.dm-engine-choice{display:flex;flex-direction:column;align-items:flex-start;gap:10px;padding:16px;border:1px solid rgba(110,118,129,.24);border-radius:12px;background:rgba(110,118,129,.04)}.dm-engine-choice-head{display:flex;align-items:center;gap:8px;flex-wrap:wrap}.dm-engine-choice{width:100%;text-align:left;color:inherit;font:inherit;cursor:pointer;transition:border-color 1.18s,background-color 1.18s,box-shadow 1.18s}.dm-engine-choice:hover:not(:disabled){border-color:rgba(35,134,54,.7);background:rgba(35,134,54,.08)}.dm-engine-choice:focus-visible{outline:2px solid #238636;outline-offset:2px}.dm-engine-choice:disabled{cursor:default;opacity:1}.dm-engine-choice-head{width:100%;justify-content:space-between}.dm-engine-choice-action{color:#35a86a;font-size:.85em}.dm-engine-selected{border-color:rgba(35,134,54,.55);background:rgba(35,134,54,.06)}'+
  '.dm-system-rows .dm-row{min-width:0;overflow-wrap:anywhere}.dm-system-meters{padding-top:3px}.dm-system-card .dm-system-meter-track i{background:linear-gradient(90deg,#238572,#64cdb2);transition:width 2.25s cubic-bezier(.22,.61,.36,1)}.dm-system-card .dm-system-meter[data-dm-meter=ram] .dm-system-meter-track i{background:linear-gradient(90deg,#6254ae,#a298e6)}.dm-system-meter-head strong,.dm-internet-reading{display:inline-block;font-variant-numeric:tabular-nums}.dm-system-internet .dm-badge{white-space:normal;transition:background-color 1.28s ease,color 1.28s ease}.dm-system-internet .dm-row-value{min-width:0}.dm-system-meter-track{position:relative}'+
  '.dm-grid2{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:12px}.dm-system-card{margin-bottom:0}.dm-system-layout{display:flex;flex-direction:column;gap:10px}.dm-system-rows{min-width:0}.dm-system-meters{min-width:0;width:100%}.dm-system-meter{padding:7px 0}.dm-system-meter-head{display:flex;align-items:center;justify-content:space-between;gap:10px;font-size:12.5px}.dm-system-meter-head strong{font-size:12px;white-space:nowrap}.dm-system-meter-track{height:8px;margin-top:6px;border-radius:999px;background:rgba(110,118,129,.16);overflow:hidden}.dm-system-meter-track i{display:block;height:100%;border-radius:999px;background:#1a7f37}.dm-system-hint{font-size:10.5px;opacity:.58;margin-top:3px}.dm-grid3{display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:8px}.dm-grid4{display:grid;grid-template-columns:repeat(4,minmax(0,1fr));gap:8px}'+
  '.dm-actions{display:flex;gap:8px;align-items:center;flex-wrap:wrap;margin-top:11px}.dm-slot-picker-categories{gap:5px;margin:0 0 9px}.dm-slot-picker-categories .cbi-button{padding:4px 8px;font-size:11.5px}.dm-picker-list{display:flex;flex-direction:column;gap:7px;max-height:60vh;overflow:auto}.dm-picker-item{display:flex;align-items:center;justify-content:space-between;gap:10px;padding:8px 0;border-bottom:1px solid rgba(110,118,129,.14)}.dm-picker-main{min-width:0;flex:1}.dm-picker-name{font-size:13px;font-weight:600;overflow-wrap:anywhere}.dm-picker-meta{display:flex;align-items:center;gap:6px;flex-wrap:wrap;margin-top:3px}.dm-picker-actions{display:flex;gap:6px;flex-shrink:0;flex-wrap:wrap}.dm-component-item{padding:8px 0;border-bottom:1px solid rgba(110,118,129,.14)}.dm-component-group{padding:8px 0;border-bottom:1px solid rgba(110,118,129,.14)}.dm-component-dns-list{margin-top:6px;display:flex;flex-direction:column;gap:5px}.dm-component-dns{display:flex;align-items:center;justify-content:space-between;gap:10px;padding:6px 0;border-top:1px solid rgba(110,118,129,.08);flex-wrap:wrap}.dm-component-dns:first-child{border-top:0}.dm-component-dns-main{display:flex;align-items:center;gap:8px;min-width:0;flex:1 1 260px}.dm-component-dns-slot{font-size:11.5px;font-weight:700;opacity:.62;min-width:118px}.dm-component-dns-name{font-size:12.5px;font-weight:600;overflow-wrap:anywhere}.dm-component-dns-meta{display:flex;align-items:center;gap:9px;font-size:11.5px;opacity:.78;flex:0 0 auto}.dm-component-dns-ping{font-size:12px;white-space:nowrap;opacity:.8}.dm-component-item:last-of-type{border-bottom:0}.dm-component-head{display:flex;align-items:center;justify-content:space-between;gap:10px;flex-wrap:wrap}.dm-component-title{font-size:13px;font-weight:600}.dm-component-details{font-size:11.5px;line-height:1.45;opacity:.66;margin-top:3px;overflow-wrap:anywhere}.dm-component-date{font-size:12.5px;opacity:.82}.dm-profile-progress{margin-top:11px}.dm-profile-progress-status{font-size:12.5px;font-weight:600;margin-top:8px}.dm-profile-progress-detail{font-size:11px;opacity:.62;margin-top:4px;overflow-wrap:anywhere}'+'.dm-actions .cbi-button{margin:0;padding:5px 11px;font-size:12.5px}'+
  '.dm-hint{font-size:12.5px;opacity:.68;line-height:1.5;margin:0 0 8px}.dm-mini{font-size:11px;opacity:.62}.dm-meta{font-size:11px;line-height:1.45;opacity:.66}.dm-update{padding:8px 10px;border-radius:8px;background:rgba(26,127,55,.08);border:1px solid rgba(26,127,55,.18);font-size:12.5px;display:flex;gap:8px;align-items:center;flex-wrap:wrap}'+
  '.dm-seg{display:flex;flex-wrap:wrap;gap:6px;margin:5px 0}.dm-profile-seg{flex-wrap:wrap}.dm-seg .cbi-button{padding:5px 11px;border-radius:7px;font-size:12.5px;font-weight:600}'+
  '.dm-force-note{font-size:12px;line-height:1.56;opacity:.72}.dm-inline-msg{display:block;margin:8px 0 0;padding:7px 10px;border-radius:7px;font-size:12px;line-height:1.4}.dm-inline-msg.info{background:rgba(9,105,218,.08);border:1px solid rgba(9,105,218,.16)}.dm-inline-msg.ok{background:rgba(26,127,55,.08);border:1px solid rgba(26,127,55,.16)}.dm-inline-msg.error{background:rgba(207,34,46,.08);border:1px solid rgba(207,34,46,.16)}.dm-applied{display:flex;align-items:center;gap:9px;padding:9px 11px;border-radius:8px;font-size:12.5px;line-height:1.45}.dm-applied.ok{background:rgba(26,127,55,.08);border:1px solid rgba(26,127,55,.18)}.dm-applied.running{background:rgba(191,135,0,.08);border:1px solid rgba(191,135,0,.18)}.dm-applied.error{background:rgba(207,34,46,.08);border:1px solid rgba(207,34,46,.18)}.dm-applied strong{font-weight:700}.dm-confirm-body{min-width:min(440px,calc(100vw - 70px))}.dm-setting{padding:11px 12px}.dm-setting-title{font-size:13px;font-weight:600}.dm-setting-desc{font-size:11.5px;line-height:1.45;opacity:.68;margin-top:3px}.dm-setting-line{display:flex;align-items:center;justify-content:space-between;gap:10px}.dm-setting-text{min-width:0}.dm-setting-controls{display:flex;align-items:center;justify-content:flex-end;gap:7px;margin-top:9px}.dm-setting-actions{display:flex;align-items:center;gap:7px;flex-shrink:0}.dm-setting-actions .cbi-button{padding:4px 9px;font-size:12px}.dm-setting-saving{opacity:.7}.dm-force-external{padding:8px 10px;border-radius:8px;background:rgba(191,135,0,.10);border:1px solid rgba(191,135,0,.22);font-size:12.5px;line-height:1.5;margin-top:8px}'+
  '.dm-doh-list{display:flex;flex-direction:column}.dm-doh-row{display:grid;grid-template-columns:max-content minmax(0,max-content) max-content max-content minmax(0,1fr);gap:8px;align-items:center;padding:7px 0;border-top:1px solid rgba(0,0,0,.07);font-size:13px}.dm-doh-row:first-child{border-top:0}.dm-doh-slot{font-size:12px;white-space:nowrap;opacity:.7}.dm-doh-name{font-weight:600;min-width:0;max-width:260px;overflow-wrap:anywhere}.dm-doh-url{overflow-wrap:anywhere;opacity:.88}.dm-doh-state{white-space:nowrap}.dm-doh-port,.dm-doh-ping{font-size:12px;opacity:.7;white-space:nowrap}.dm-doh-actions{display:flex;gap:6px;justify-content:flex-start;flex-wrap:wrap}.dm-doh-actions .cbi-button{padding:4px 8px;font-size:12px}'+
  '.dm-device-dns-options{display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:8px;margin-top:3px}.dm-device-dns-option{display:flex;align-items:flex-start;gap:9px;min-width:0;min-height:56px;padding:10px;border:1px solid rgba(110,118,129,.24);border-radius:9px;background:rgba(110,118,129,.035);cursor:pointer;font-size:12px;transition:border-color 1.15s,background 1.15s}.dm-device-dns-option.is-selected{border-color:var(--primary-color,#0069c7);background:rgba(31,111,235,.07)}.dm-device-dns-option.is-empty{opacity:.55;cursor:default}.dm-device-dns-checkbox{flex:0 0 auto;width:16px;height:16px;margin:2px 0 0;accent-color:var(--primary-color,#0069c7)}.dm-device-dns-option-content{display:flex;flex-direction:column;gap:3px;min-width:0}.dm-device-dns-option-slot{font-size:10.5px;font-weight:700;letter-spacing:.04em;opacity:.68}.dm-device-dns-option-name{font-size:12px;font-weight:600;line-height:1.35;overflow-wrap:anywhere}.dm-slot-entry.dm-device-dns-entry{gap:12px;padding:14px;margin:8px 0 0;border:1px solid rgba(110,118,129,.22);border-radius:11px;background:rgba(110,118,129,.025)}.dm-device-dns-head{display:flex;align-items:center;justify-content:space-between;gap:12px;min-width:0}.dm-device-dns-name{font-size:15px;font-weight:700;line-height:1.35;overflow-wrap:anywhere}.dm-device-dns-status{flex:0 0 auto;padding:4px 8px;border-radius:999px;font-size:10.5px;font-weight:700;white-space:nowrap}.dm-device-dns-status.is-online{color:var(--success-color,#238636);background:rgba(35,134,54,.1)}.dm-device-dns-status.is-offline{color:var(--text-color-high,#666);background:rgba(110,118,129,.1)}.dm-device-dns-meta{display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:8px}.dm-device-dns-meta-item{display:flex;flex-direction:column;gap:3px;min-width:0;padding:8px 10px;border-radius:7px;background:rgba(110,118,129,.055)}.dm-device-dns-meta-label{font-size:10.5px;font-weight:700;letter-spacing:.035em;opacity:.62;text-transform:uppercase}.dm-device-dns-meta-value{font-size:12px;line-height:1.4;overflow-wrap:anywhere}.dm-device-dns-mac{font-family:ui-monospace,SFMono-Regular,Menlo,monospace;font-size:11.5px}.dm-device-dns-current{display:flex;align-items:flex-start;gap:8px;flex-wrap:wrap;padding:9px 11px;border-radius:8px;background:rgba(110,118,129,.07)}.dm-device-dns-current.has-selection{background:rgba(35,134,54,.075)}.dm-device-dns-current-label{flex:0 0 auto;font-size:11px;font-weight:700;opacity:.75}.dm-device-dns-current-value{min-width:0;font-size:12px;line-height:1.45;overflow-wrap:anywhere}.dm-device-dns-section-title{font-size:12.5px;font-weight:700;margin-bottom:-7px}.dm-device-dns-section-help{font-size:11.5px;opacity:.65;margin-top:-6px}.dm-device-dns-actions{display:flex;justify-content:flex-end;margin-top:1px}.dm-device-dns-save{padding:7px 14px;font-weight:600}.dm-device-dns-note{padding:11px 13px;margin-top:12px;border:1px solid rgba(110,118,129,.18);border-radius:9px;background:rgba(110,118,129,.045)}.dm-device-dns-note-title{font-size:12px;font-weight:700;margin-bottom:5px}.dm-device-dns-note-text{font-size:11.5px;line-height:1.5;opacity:.78;margin-top:3px}.dm-slot-table{display:flex;flex-direction:column}.dm-slot-entry{display:flex;flex-direction:column;gap:4px;border-top:1px solid rgba(0,0,0,.07);padding:6px 0}.dm-slot-entry:first-child{border-top:0}.dm-slot-domain-panel{display:flex;flex-direction:column;gap:5px;padding:0 0 10px 68px}.dm-slot-domains-heading{font-size:12px;font-weight:600}.dm-slot-domains-help{font-size:12px;opacity:.72}.dm-slot-domain-controls{display:flex;align-items:stretch;gap:8px}.dm-slot-domains-input{width:100%;min-width:0;min-height:48px;resize:vertical}.dm-slot-domain-controls .cbi-button{align-self:flex-start;white-space:nowrap}@media(max-width:560px){.dm-slot-domain-panel{padding-left:0}.dm-slot-domain-controls{flex-direction:column}.dm-slot-domain-controls .cbi-button{align-self:flex-start}}.dm-slot-row{display:grid;grid-template-columns:42px minmax(0,max-content) max-content max-content max-content minmax(175px,auto);gap:8px;align-items:center;padding:7px 0;border-top:1px solid rgba(0,0,0,.07);font-size:13px}.dm-slot-row:first-child{border-top:0}.dm-slot-id{font-weight:700;opacity:.62;white-space:nowrap}.dm-slot-name{font-weight:600;min-width:0;max-width:220px;overflow-wrap:anywhere}.dm-slot-endpoint,.dm-slot-ping{font-size:12px;opacity:.72;white-space:nowrap}.dm-inline{display:flex;gap:6px;justify-content:flex-end}.dm-inline .cbi-button{padding:4px 9px;font-size:12px}.dm-assign-list{display:flex;flex-direction:column;gap:7px;min-width:min(430px,calc(100vw - 70px))}.dm-assign-item{display:flex;align-items:center;justify-content:space-between;gap:12px;padding:9px 10px;border:1px solid rgba(0,0,0,.08);border-radius:8px}.dm-assign-info{min-width:0;flex:1}.dm-assign-slot{font-weight:700}.dm-assign-current{font-size:12px;opacity:.7;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}'+
  '.dm-catalog{display:grid;grid-template-columns:repeat(auto-fill,minmax(min(100%,max(210px,18%)),1fr));gap:9px;margin-top:8px}.dm-catalog-item{padding:11px 12px}.dm-catalog-item-custom{grid-column:auto}.dm-catalog-item h4{margin:0 0 4px;font-size:13px;line-height:1.35}.dm-catalog-controls{display:flex;flex-direction:column;gap:8px;margin-top:8px;min-width:0}.dm-catalog-controls-custom{display:flex;flex-direction:row;align-items:center;min-width:0}.dm-catalog-toolbar{display:flex;align-items:center;justify-content:flex-start;gap:8px;min-width:0}.dm-catalog-controls-custom .dm-assign-inline{display:flex;align-items:center;gap:6px;min-width:0;flex-wrap:nowrap;width:100%;flex:1 1 auto}.dm-catalog-controls-custom .dm-assign-inline select{height:30px;min-width:0;width:auto;max-width:100%;flex:1 1 160px;padding:3px 8px;border-radius:7px;border:1px solid rgba(110,118,129,.32);background:var(--background-color-medium,transparent);color:inherit;font-size:12px;box-shadow:none}.dm-assign-inline select:focus{outline:none;box-shadow:none}.dm-assign-inline .cbi-button{padding:5px 10px;font-size:12px;flex:0 0 auto}.dm-page{display:flex;justify-content:center;align-items:center;gap:7px;margin-top:9px}.dm-log{white-space:pre-wrap;max-height:360px;overflow:auto;font:11px/1.45 monospace;padding:10px;background:#111820;color:#dbe4ec;border-radius:8px;margin-top:8px}'+
  '.dm-page-nav{position:sticky;top:0;z-index:20;padding:7px 0;background:var(--background-color-base,transparent);border-bottom:1px solid rgba(0,0,0,.08)}.dm-page-nav::before,.dm-page-nav::after{content:"";position:absolute;left:0;right:0;height:7px;background:var(--background-color-base,transparent);pointer-events:none}.dm-page-nav::before{top:-7px}.dm-page-nav::after{bottom:-7px}.dm-page-tabs{display:flex;align-items:stretch;gap:4px;overflow-x:auto;scrollbar-width:none;padding:0 2px}.dm-page-tabs::-webkit-scrollbar{display:none}.dm-page-tab{flex:0 0 auto;padding:7px 12px!important;border-radius:8px 8px 0 0!important;font-size:12.5px!important;font-weight:600!important;border:1px solid transparent!important;background:transparent!important;box-shadow:none!important}.dm-page-tab:hover{background:rgba(0,0,0,.05)!important}.dm-page-tab.active{background:var(--background-color-medium,transparent)!important;border-color:rgba(0,0,0,.12)!important;border-bottom-color:var(--background-color-medium,transparent)!important}.dm-page-nav-title{display:none}.dm-content>section{scroll-margin-top:58px}'+
  '.dm-section-title{font-size:12px;letter-spacing:.02em;text-transform:none;opacity:.62;margin:3px 0 0;padding:0 2px}'+
  '@media(max-width:850px){.dm-test-age-common{flex-wrap:wrap}.dm-grid2{grid-template-columns:1fr}.dm-grid4{grid-template-columns:repeat(2,minmax(0,1fr))}.dm-doh-row{grid-template-columns:max-content minmax(0,max-content) max-content max-content minmax(0,1fr);gap:7px}.dm-doh-name{max-width:220px}.dm-doh-ping{display:block}.dm-slot-row{grid-template-columns:40px minmax(0,max-content) max-content max-content max-content minmax(140px,auto);gap:7px}.dm-slot-name{max-width:190px}}'+
  '@media(max-width:560px){.dm-grid3,.dm-grid4,.dm-catalog{grid-template-columns:1fr}.dm-catalog-item-custom{grid-column:auto}.dm-catalog-controls-custom{flex-direction:column;align-items:stretch}.dm-catalog-controls-custom .dm-assign-inline{flex-wrap:wrap}.dm-catalog-controls-custom .dm-assign-inline select{flex:1 1 100%;width:100%}.dm-header-actions{margin-left:0}.dm-doh-row{grid-template-columns:max-content minmax(0,1fr) max-content max-content;gap:6px}.dm-doh-name{max-width:180px}.dm-doh-actions{grid-column:1/5;justify-content:flex-start}.dm-doh-url{grid-column:1/3}.dm-doh-port{grid-column:1}.dm-slot-row{grid-template-columns:40px minmax(0,1fr) auto}.dm-slot-endpoint{display:none}.dm-slot-state{display:none}.dm-inline{grid-column:2/4;justify-content:flex-start}.dm-device-dns-meta{grid-template-columns:minmax(0,1fr)}.dm-device-dns-options{grid-template-columns:repeat(2,minmax(0,1fr));gap:6px}.dm-device-dns-option{padding:8px;min-height:52px;gap:7px}.dm-device-dns-head{align-items:flex-start}.dm-device-dns-name{font-size:14px}.dm-slot-entry.dm-device-dns-entry{padding:11px;gap:10px}.dm-device-dns-current{flex-direction:column;gap:3px}.dm-device-dns-actions{justify-content:stretch}.dm-device-dns-save{width:100%}}'+
  '.dm-wrap{gap:15px;padding-bottom:32px}'+
  '.dm-wrap .dm-header{align-items:center;gap:8px;padding:13px 15px;border:1px solid rgba(110,118,129,.2);border-radius:13px;background:linear-gradient(135deg,rgba(110,118,129,.075),rgba(110,118,129,.02))}'+
  '.dm-wrap .dm-header h2{font-size:18px;line-height:1.25;font-weight:750;letter-spacing:-.025em;margin-right:3px}'+
  '.dm-wrap .dm-header-by{display:inline-flex;align-items:center;max-width:100%;padding:4px 8px;border:1px solid rgba(110,118,129,.17);border-radius:7px;background:rgba(110,118,129,.055);font-size:11.5px;line-height:1.4;opacity:.82;overflow-wrap:anywhere}'+
  '.dm-wrap .dm-header-by:last-child{flex-basis:100%;padding:0;border:0;border-radius:0;background:transparent;font-size:11.5px;opacity:.67}'+
  '.dm-wrap .dm-card{padding:18px;border:1px solid rgba(110,118,129,.2);border-radius:14px;box-shadow:0 2px 9px rgba(15,23,42,.045);transition:border-color 1.18s ease,box-shadow 1.18s ease}'+
  '.dm-wrap .dm-card:hover{border-color:rgba(110,118,129,.3);box-shadow:0 4px 14px rgba(15,23,42,.065)}'+
  '.dm-wrap .dm-card>h3{display:flex;align-items:center;gap:8px;margin:0 0 14px;padding:0 0 11px;border-bottom:1px solid rgba(110,118,129,.16);font-size:14px;line-height:1.4;font-weight:750;letter-spacing:-.012em}'+
  '.dm-wrap .dm-card>h3:before{content:"";display:inline-block;flex:0 0 3px;width:3px;height:15px;border-radius:99px;background:var(--primary-color,#238636)}'+
  '.dm-wrap .dm-grid2,.dm-wrap .dm-grid3,.dm-wrap .dm-grid4{gap:12px}'+
  '.dm-wrap #dm-overview .dm-overview-heading{margin:2px 0 2px;font-size:20px;line-height:1.25;font-weight:700;letter-spacing:-.035em}.dm-wrap #dm-overview .dm-overview-subtitle{margin:0 0 13px;opacity:.7;font-size:12.5px}.dm-wrap #dm-overview .dm-overview-system{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:12px;align-items:start}.dm-wrap #dm-overview .dm-overview-section{margin:22px 0 10px;font-size:14px;font-weight:700;letter-spacing:-.01em}.dm-wrap #dm-overview .dm-card{border-radius:12px;box-shadow:0 3px 16px rgba(15,23,42,.04)}.dm-wrap #dm-overview .dm-card:hover{box-shadow:0 3px 16px rgba(15,23,42,.04)}.dm-wrap #dm-overview .dm-card>h3{letter-spacing:-.015em}.dm-wrap #dm-overview .dm-component-dns{border-radius:8px}.dm-wrap #dm-overview .dm-version-line{padding:3px 0}@media(max-width:850px){.dm-wrap #dm-overview .dm-overview-system{grid-template-columns:minmax(0,1fr)}}'+
  '.dm-wrap .dm-row{gap:12px;margin:0;padding:9px 0;border-bottom:1px solid rgba(110,118,129,.12);line-height:1.45}'+
  '.dm-wrap .dm-label{font-size:12px;font-weight:650;opacity:.67}'+
  '.dm-wrap .dm-row-value{font-weight:550;min-width:0}'+
  '.dm-wrap .dm-hint{padding:10px 12px;margin:0 0 10px;border-left:3px solid rgba(110,118,129,.28);border-radius:8px;background:rgba(110,118,129,.055);font-size:12px;line-height:1.55;opacity:.82}'+
  '.dm-wrap .dm-mini{font-size:11.5px;line-height:1.5}'+
  '.dm-wrap .dm-section-title{font-size:12px;font-weight:750;letter-spacing:.015em;opacity:.7;margin:15px 0 7px;padding:0 1px}'+
  '.dm-wrap .dm-badge{padding:4px 9px;border-radius:7px;font-size:11px;line-height:1.35;letter-spacing:.005em}'+
  '.dm-wrap .dm-inline-msg{margin-top:10px;padding:10px 12px;border-radius:9px;font-size:12px;line-height:1.5}'+
  '.dm-wrap .dm-applied{gap:10px;padding:11px 13px;margin-bottom:10px;border-radius:10px}'+
  '.dm-wrap .cbi-button{min-height:30px;border-radius:8px;font-weight:650;transition:filter 1.15s ease,border-color 1.15s ease,box-shadow 1.15s ease}'+
  '.dm-wrap .cbi-button-neutral{border:1px solid rgba(110,118,129,.30);background:rgba(110,118,129,.05);color:inherit;box-shadow:none}'+
  '.dm-wrap .cbi-button-neutral:hover:not(:disabled){background:rgba(110,118,129,.11);border-color:rgba(110,118,129,.55)}'+
  '.dm-wrap .cbi-button:hover:not(:disabled){filter:brightness(.98);box-shadow:0 1px 4px rgba(15,23,42,.07)}'+
  '.dm-wrap .cbi-button:focus-visible{outline:2px solid var(--primary-color,#0969da);outline-offset:2px}'+
  '.dm-wrap .cbi-button:disabled{opacity:.48;cursor:not-allowed;box-shadow:none}'+
  '.dm-wrap .dm-seg{gap:7px;margin:8px 0}.dm-wrap .dm-force-seg .cbi-button.active:disabled{opacity:1;cursor:default}'+
  '.dm-custom-dns-content{margin-top:10px}.dm-bootstrap-options{display:grid;grid-template-columns:repeat(auto-fit,minmax(220px,1fr));gap:7px;margin:10px 0}.dm-bootstrap-option{display:flex;align-items:center;gap:7px;font-size:12px}.dm-bootstrap-option input{flex:none}'+
  '.dm-fold>summary{cursor:pointer;list-style:none;font-size:12px;font-weight:600}.dm-fold>summary::-webkit-details-marker{display:none}.dm-fold>summary:before{content:"▸";display:inline-block;margin-right:7px;transition:transform 1.15s}.dm-fold[open]>summary:before{transform:rotate(90deg)}.dm-device-fold>summary{display:flex;align-items:center;gap:7px}.dm-device-fold>summary .dm-device-dns-head{flex:1;min-width:0}.dm-device-fold-body{display:flex;flex-direction:column;gap:12px;margin-top:12px}'+
  '.dm-pool-heading{display:flex;align-items:center;justify-content:space-between;gap:12px;margin:4px 0 10px}.dm-pool-heading .dm-mini{margin:0}.dm-pool-actions{margin-top:12px}.dm-pool-manual{padding-top:8px}'+
  '.dm-dnscrypt-server{display:flex;align-items:center;gap:10px;justify-content:space-between;padding:10px 12px;margin-top:6px;border:1px solid rgba(110,118,129,.22);border-radius:9px;background:rgba(110,118,129,.035);font-weight:600}.dm-dnscrypt-result{margin-top:12px}.dm-dnscrypt-result .dm-fold{margin-top:8px}.dm-dnscrypt-result .dm-log{margin-top:8px}'+
  '.dm-wrap .dm-pool-row{display:flex;align-items:center;justify-content:space-between;gap:12px;padding:11px 14px;border:1px solid rgba(110,118,129,.25);border-radius:10px;background:rgba(110,118,129,.04)}.dm-wrap .dm-pool-list{display:grid;gap:7px}.dm-wrap .dm-pool-identity{display:flex;align-items:center;gap:10px;min-width:0}.dm-wrap .dm-pool-name{font-weight:650;overflow-wrap:anywhere}.dm-wrap .dm-pool-side{display:flex;align-items:center;justify-content:flex-end;gap:10px;flex-wrap:wrap}.dm-wrap .dm-pool-controls{display:flex;gap:5px}.dm-wrap .dm-pool-controls .cbi-button{margin:0;min-width:32px}.dm-wrap .dm-pool-note{margin:10px 0 2px}.dm-wrap .dm-pool-pending{margin-top:12px}.dm-wrap .dm-pool-buttons{display:flex;gap:8px;flex-wrap:wrap;margin-top:14px}.dm-wrap .dm-pool-buttons .cbi-button{margin:0}@media(max-width:600px){.dm-wrap .dm-pool-row{align-items:flex-start;flex-direction:column}.dm-wrap .dm-pool-side{width:100%;justify-content:space-between}.dm-wrap .dm-pool-controls{margin-left:auto}}'+
  '.dm-wrap .dm-seg .cbi-button{min-height:32px;padding:7px 12px;border-radius:9px}'+
  '.dm-seg .cbi-button{border:1px solid rgba(110,118,129,.30)!important;border-radius:10px!important;background:rgba(110,118,129,.05)!important;color:inherit!important;box-shadow:none!important;white-space:normal;text-align:center;transition:background 1.15s ease,border-color 1.15s ease,box-shadow 1.15s ease}'+
  '.dm-seg .cbi-button:hover:not(:disabled){background:rgba(110,118,129,.11)!important;border-color:rgba(110,118,129,.55)!important}'+
  '.dm-seg .cbi-button.active{border-color:rgba(35,134,54,.65)!important;background:rgba(35,134,54,.10)!important;color:inherit!important}'+
  '.dm-strategy-options .dm-seg .cbi-button.active:disabled{opacity:1}.dm-strategy-options .dm-strategy-more{margin-top:8px}.dm-strategy-options .dm-strategy-description{margin-top:7px;line-height:1.45}'+
  '.dm-catalog-pool{display:flex;align-items:center;justify-content:space-between;gap:12px;flex-wrap:wrap}.dm-catalog-pool .cbi-button{white-space:nowrap}'+
  '.dm-catalog-checking .dm-seg .cbi-button.active{box-shadow:0 0 0 2px rgba(45,164,78,.22),0 0 14px rgba(45,164,78,.30)!important;border-color:#2da44e!important;opacity:1!important}'+
  '.dm-seg .cbi-button.active::before{content:"";display:inline-block;width:7px;height:7px;margin-right:7px;border-radius:50%;background:#2da44e;vertical-align:middle}'+
  '.dm-seg .cbi-button:focus-visible{outline:2px solid var(--primary-color,#0969da);outline-offset:2px}.dm-seg .cbi-button:disabled{opacity:.5;cursor:not-allowed}'+
  '.dm-wrap .dm-input,.dm-wrap input:not([type=checkbox]):not([type=radio]),.dm-wrap select,.dm-wrap textarea{max-width:100%;border:1px solid rgba(110,118,129,.28);border-radius:8px;background:var(--background-color-medium,transparent);color:inherit;box-shadow:none}'+
  'html[data-dm-palette="dark"] .dm-wrap .dm-input,html[data-dm-palette="dark"] .dm-wrap input:not([type=checkbox]):not([type=radio]),html[data-dm-palette="dark"] .dm-wrap select,html[data-dm-palette="dark"] .dm-wrap textarea{background:#22272e;color:#e6edf3;border-color:#545d68;color-scheme:dark}'+
  'html[data-dm-palette="dark"] .dm-wrap input::placeholder,html[data-dm-palette="dark"] .dm-wrap textarea::placeholder{color:#a5adb7;opacity:1}'+
  '.dm-wrap .dm-input:focus,.dm-wrap input:not([type=checkbox]):not([type=radio]):focus,.dm-wrap select:focus,.dm-wrap textarea:focus{outline:none;border-color:var(--primary-color,#0969da);box-shadow:0 0 0 3px rgba(9,105,218,.1)}'+
  '.dm-wrap .dm-setting{margin-top:8px;padding:13px;border:1px solid rgba(110,118,129,.18);border-radius:10px;background:rgba(110,118,129,.035)}'+
  '.dm-wrap .dm-setting-title{font-size:12.5px;font-weight:750;line-height:1.4}'+
  '.dm-wrap .dm-setting-desc{font-size:11.5px;line-height:1.55;opacity:.73}'+
  '.dm-wrap .dm-setting-line{align-items:center;flex-wrap:wrap;gap:12px}'+
  '.dm-wrap .dm-setting-controls,.dm-wrap .dm-setting-actions{flex-wrap:wrap}'+
  '.dm-wrap .dm-setting-saving{opacity:1;border-color:rgba(35,134,54,.3);background:rgba(35,134,54,.055)}'+
  '.dm-wrap .dm-component-item,.dm-wrap .dm-component-group{margin-top:8px;padding:12px;border:1px solid rgba(110,118,129,.18);border-radius:10px;background:rgba(110,118,129,.035)}'+
  '.dm-wrap .dm-component-item:last-of-type{border-bottom:1px solid rgba(110,118,129,.18)}'+
  '.dm-wrap .dm-component-dns-list{gap:7px;margin-top:8px}'+
  '.dm-wrap .dm-component-dns{gap:10px;padding:10px 11px;border:1px solid rgba(110,118,129,.17);border-radius:9px;background:rgba(110,118,129,.035)}'+
  '.dm-wrap .dm-component-dns:first-child{border-top:1px solid rgba(110,118,129,.17)}'+
  '.dm-wrap .dm-component-dns-slot{min-width:0;padding:4px 7px;border-radius:6px;background:rgba(110,118,129,.07);opacity:.8}'+
  '.dm-wrap .dm-doh-list{gap:7px}'+
  '.dm-wrap .dm-doh-row{grid-template-columns:max-content minmax(0,1fr) minmax(0,max-content) max-content;gap:10px;padding:11px 12px;border:1px solid rgba(110,118,129,.17);border-radius:10px;background:rgba(110,118,129,.03)}'+
  '.dm-wrap .dm-doh-row:first-child{border-top:1px solid rgba(110,118,129,.17)}'+
  '.dm-wrap .dm-doh-slot{padding:4px 7px;border-radius:6px;background:rgba(110,118,129,.07);font-size:11px;font-weight:700;opacity:.8}'+
  '.dm-wrap .dm-doh-name{font-size:12.5px;line-height:1.4}'+
  '.dm-wrap .dm-doh-actions .cbi-button{min-height:28px;border-radius:7px}'+
  '.dm-wrap .dm-slot-order-controls{display:flex;align-items:center;justify-content:space-between;flex-wrap:wrap;gap:6px 12px;margin:6px 0 10px}.dm-wrap .dm-slot-order-controls p,.dm-wrap .dm-slot-order-controls .dm-actions{margin:0}.dm-wrap .dm-slot-id{display:inline-flex;align-items:center;gap:4px}.dm-wrap .dm-slot-drag{display:inline-grid;place-items:center;min-width:28px;min-height:32px;margin:0;padding:0 4px;line-height:1;letter-spacing:-.12em;touch-action:none;user-select:none;cursor:grab}.dm-wrap .dm-slot-movable{position:relative;cursor:grab}.dm-wrap .dm-slot-movable .dm-slot-row{touch-action:none}.dm-wrap .dm-slot-movable summary{cursor:pointer}.dm-wrap .dm-slot-movable textarea{cursor:text}.dm-wrap .dm-slot-grabbed{translate:0 var(--dm-slot-dy,0px);z-index:5;pointer-events:none;user-select:none;transition:none!important;border-color:var(--dm-ui-focus,var(--dm-catalog-accent));box-shadow:0 12px 28px #0005}.dm-wrap .dm-slot-grabbed *{pointer-events:none}.dm-wrap .dm-slot-table:has(.dm-slot-grabbed){cursor:grabbing;user-select:none}.dm-wrap .dm-slot-drop-before{box-shadow:0 -3px 0 var(--dm-ui-focus,var(--dm-catalog-accent))}.dm-wrap .dm-slot-drop-after{box-shadow:0 3px 0 var(--dm-ui-focus,var(--dm-catalog-accent))}@media(pointer:coarse){.dm-wrap .dm-slot-drag{min-height:40px}}'+
  '.dm-wrap .dm-slot-row{grid-template-columns:42px minmax(0,1fr) max-content max-content max-content;gap:10px}'+
  '.dm-wrap .dm-slot-table>.dm-slot-entry:not(.dm-device-dns-entry){margin:8px 0 0;padding:12px;border:1px solid rgba(110,118,129,.18);border-radius:10px;background:rgba(110,118,129,.025)}'+
  '.dm-wrap .dm-slot-entry:not(.dm-device-dns-entry) .dm-slot-row{padding:3px 0;border:0}'+
  '.dm-wrap .dm-slot-entry:not(.dm-device-dns-entry) .dm-slot-domain-panel{padding:10px 0 0;margin-top:5px;border-top:1px solid rgba(110,118,129,.14)}'+
  '.dm-wrap .dm-slot-domains-heading{font-size:12.5px;font-weight:750}'+
  '.dm-wrap .dm-slot-domains-help{font-size:11.5px;line-height:1.55}'+
  '.dm-wrap .dm-slot-domains-input{padding:9px 10px;line-height:1.5}'+
  '.dm-slot-domain-empty{margin:0}.dm-slot-domain-controls{display:flex;flex-wrap:wrap;justify-content:space-between;align-items:center;gap:7px 12px}.dm-slot-domain-option{display:inline-flex;align-items:center;gap:7px;font-size:12px;line-height:1.4;min-height:32px}.dm-slot-domain-option input{margin:0;flex:none}.dm-slot-domain-option input:disabled+span{color:var(--dm-status-muted-ink,inherit)}.dm-slot-domain-option input:focus-visible{outline:2px solid var(--dm-ui-focus);outline-offset:3px}'+
  '.dm-wrap .dm-picker-list{gap:8px;padding:2px;border-radius:10px}'+
  '.dm-wrap .dm-picker-item{gap:12px;padding:11px;border:1px solid rgba(110,118,129,.18);border-radius:10px;background:rgba(110,118,129,.025)}'+
  '.dm-wrap .dm-picker-item:last-child{border-bottom:1px solid rgba(110,118,129,.18)}'+
  '.dm-wrap .dm-picker-name{font-size:13px;line-height:1.45}'+
  '.dm-wrap .dm-picker-meta{gap:7px;margin-top:5px}'+
  '.dm-wrap .dm-slot-picker-categories{gap:6px;margin:8px 0 12px}'+
  '.dm-wrap .dm-slot-picker-categories .cbi-button{border-radius:8px;padding:6px 9px}'+
  '.dm-wrap .dm-catalog-family{width:100%;min-width:0;display:flex;align-items:center;justify-content:space-between;gap:12px;text-align:left;cursor:pointer;color:inherit}.dm-wrap .dm-catalog-family-main{display:flex;min-width:0;flex-direction:column;gap:5px}.dm-wrap .dm-catalog-family.is-open{border-color:rgba(35,134,54,.55);background:rgba(35,134,54,.07)}.dm-wrap .dm-catalog-family-panel{grid-column:1/-1;min-width:0;padding:12px;border:1px solid rgba(35,134,54,.3);border-radius:12px;background:rgba(35,134,54,.04)}.dm-wrap .dm-catalog-family-head{display:flex;align-items:center;justify-content:space-between;gap:8px;margin-bottom:10px}.dm-wrap .dm-catalog-family-items{display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:9px}.dm-wrap .dm-catalog-family:focus-visible{outline:2px solid var(--primary-color,#0969da);outline-offset:2px}@media(max-width:850px){.dm-wrap .dm-catalog-family-items{grid-template-columns:repeat(2,minmax(0,1fr))}}@media(max-width:560px){.dm-wrap .dm-catalog-family-items{grid-template-columns:minmax(0,1fr)}}'+
  '.dm-wrap .dm-catalog{gap:12px;margin-top:12px}'+
  '.dm-wrap .dm-catalog-item{gap:9px;padding:14px;border:1px solid rgba(110,118,129,.19);border-radius:12px;background:var(--background-color-medium,transparent);box-shadow:0 1px 4px rgba(15,23,42,.035);transition:border-color 1.18s ease,box-shadow 1.18s ease}'+
  '.dm-wrap .dm-catalog-item:hover{border-color:rgba(110,118,129,.34);box-shadow:0 4px 12px rgba(15,23,42,.065)}'+
  '.dm-wrap .dm-catalog-item h4{font-size:14px;font-weight:750;line-height:1.45;overflow-wrap:anywhere}'+
  '.dm-wrap .dm-catalog-item{display:flex;flex-direction:column;gap:7px;min-width:0;padding:12px}.dm-wrap .dm-catalog-item h4{margin:0;font-size:13px}.dm-wrap .dm-catalog-address{font-size:11px;line-height:1.4;opacity:.65;overflow-wrap:anywhere}.dm-wrap .dm-catalog-status{min-height:18px}.dm-wrap .dm-catalog-item .dm-catalog-controls{margin-top:auto}.dm-wrap .dm-catalog-item .cbi-button{margin:0}.dm-wrap .dm-catalog-item .dm-catalog-controls-custom{flex-wrap:wrap}'+
  '.dm-wrap .dm-catalog-item>.dm-meta{display:inline-flex;align-self:flex-start;padding:4px 8px;border-radius:6px;background:rgba(110,118,129,.075);font-size:10.5px;opacity:.82}'+
  '.dm-wrap .dm-catalog-item .dm-catalog-controls{margin-top:auto;padding-top:2px}'+
  '.dm-wrap .dm-catalog-assign{display:flex;align-items:center;gap:8px;flex-wrap:wrap;min-width:0}'+
  '.dm-wrap .dm-catalog-controls-custom .dm-catalog-assign>.cbi-button-negative{flex:0 0 auto}'+
  '.dm-catalog-slot-picker{display:flex;flex-direction:column;gap:8px;min-width:min(460px,calc(100vw - 64px));margin-top:10px}'+
  '.dm-catalog-slot-option{display:grid;grid-template-columns:minmax(0,1fr) auto;align-items:center;gap:12px;padding:11px 12px;border:1px solid rgba(110,118,129,.18);border-radius:10px;background:rgba(110,118,129,.035)}'+
  '.dm-catalog-slot-option.is-current{border-color:rgba(35,134,54,.3);background:rgba(35,134,54,.06)}'+
  '.dm-catalog-slot-option.is-occupied{border-color:rgba(191,135,0,.22)}'+
  '.dm-catalog-slot-main{display:flex;flex-direction:column;gap:4px;min-width:0}'+
  '.dm-catalog-slot-title{font-size:12px;font-weight:750;letter-spacing:.015em;opacity:.75}'+
  '.dm-catalog-slot-current{font-size:12.5px;font-weight:600;line-height:1.45;overflow-wrap:anywhere}'+
  '.dm-catalog-slot-status{margin-top:1px}'+
  '.dm-catalog-slot-port{font-size:10.5px;opacity:.6}'+
  'html[data-dm-palette="dark"] .dm-catalog-slot-option{background:rgba(255,255,255,.025);border-color:rgba(255,255,255,.1)}'+
  '@media(max-width:560px){.dm-catalog-slot-picker{min-width:0;width:100%}.dm-catalog-slot-option{grid-template-columns:minmax(0,1fr);gap:8px}.dm-catalog-slot-option>.cbi-button{width:100%}.dm-wrap .dm-catalog-assign>.cbi-button{max-width:100%}}'+
  '.dm-wrap .dm-custom-dns-form{display:grid;grid-template-columns:minmax(180px,1fr) minmax(240px,1.4fr) auto;align-items:end;gap:12px;margin:12px 0}'+
  '.dm-wrap .dm-custom-dns-form>div{display:flex;flex-direction:column;gap:6px;min-width:0}'+
  '.dm-wrap .dm-custom-dns-form>.cbi-button{justify-self:start}'+
  '.dm-wrap .dm-test-age-row{min-height:40px;border-bottom:1px solid rgba(110,118,129,.1)}'+
  '.dm-wrap .dm-watchdog-row{min-height:42px;padding:6px 0;border-bottom:1px solid rgba(110,118,129,.1)}'+
   '.dm-wrap .dm-toggle-card{width:100%;display:flex;align-items:center;justify-content:space-between;gap:16px;text-align:left;color:inherit;font:inherit;padding:14px 16px;border:1px solid rgba(110,118,129,.25);border-radius:11px;background:rgba(110,118,129,.035);cursor:pointer;transition:border-color 1.16s,background 1.16s,box-shadow 1.16s}.dm-wrap .dm-toggle-card:hover:not(:disabled){background:rgba(110,118,129,.08);border-color:rgba(110,118,129,.5)}.dm-wrap .dm-toggle-card:focus-visible{outline:2px solid var(--primary-color,#0969da);outline-offset:2px}.dm-wrap .dm-toggle-card.is-on{border-color:rgba(35,134,54,.55);background:rgba(35,134,54,.07)}.dm-wrap .dm-toggle-card:disabled{cursor:not-allowed;opacity:.65}.dm-wrap .dm-toggle-main{min-width:0;flex:1}.dm-wrap .dm-toggle-main .dm-setting-title,.dm-wrap .dm-toggle-main .dm-setting-desc{display:block}.dm-wrap .dm-toggle-side{display:flex;align-items:flex-end;flex-direction:column;gap:5px;flex-shrink:0}.dm-wrap .dm-toggle-action{font-size:11px;opacity:.67}.dm-wrap .dm-toggle-feedback{margin:5px 2px 0}@media(max-width:480px){.dm-wrap .dm-toggle-card{gap:8px;padding:12px}.dm-wrap .dm-toggle-side{align-items:flex-end}}'+
   '.dm-wrap .dm-watchdog-card{display:flex;flex-direction:column;gap:14px;padding:2px 0 15px;border-bottom:1px solid rgba(110,118,129,.18)}'+
   '.dm-wrap .dm-watchdog-status{gap:10px}'+
   '.dm-wrap .dm-watchdog-status .dm-row{min-width:0;padding:11px 12px;border:1px solid rgba(110,118,129,.16);border-radius:9px;background:rgba(110,118,129,.035)}'+
   '.dm-wrap .dm-watchdog-lastcheck{display:flex;flex-direction:column;gap:9px;padding:12px;border:1px solid rgba(110,118,129,.18);border-radius:11px;background:rgba(110,118,129,.035)}'+
   '.dm-wrap .dm-watchdog-lastcheck-head{display:flex;align-items:center;justify-content:space-between;gap:10px;flex-wrap:wrap;font-size:12px}'+
   '.dm-wrap .dm-watchdog-lastcheck-head strong{font-size:12.5px;font-weight:750}'+
   '.dm-wrap .dm-watchdog-lastcheck-head span{font-size:11px;opacity:.72}'+
   '.dm-wrap .dm-watchdog-records{display:flex;flex-direction:column;gap:6px}'+
   '.dm-wrap .dm-watchdog-record{display:grid;grid-template-columns:58px minmax(0,1fr) auto;align-items:center;gap:10px;padding:8px 9px;border:1px solid rgba(110,118,129,.12);border-radius:8px;background:var(--background-color-medium,transparent)}'+
   '.dm-wrap .dm-watchdog-record-slot{font-size:11px;font-weight:750;opacity:.75}'+
   '.dm-wrap .dm-watchdog-record-main{display:flex;flex-direction:column;gap:2px;min-width:0}'+
   '.dm-wrap .dm-watchdog-record-name{font-size:12px;line-height:1.4;overflow-wrap:anywhere}'+
   '.dm-wrap .dm-watchdog-record-category{font-size:10.5px;opacity:.68}'+
   'html[data-dm-palette="dark"] .dm-wrap .dm-watchdog-status .dm-row,html[data-dm-palette="dark"] .dm-wrap .dm-watchdog-lastcheck{border-color:rgba(255,255,255,.1);background:rgba(255,255,255,.025)}'+
   'html[data-dm-palette="dark"] .dm-wrap .dm-watchdog-record{border-color:rgba(255,255,255,.08);background:rgba(255,255,255,.025)}'+
   '@media(max-width:560px){.dm-wrap .dm-watchdog-record{grid-template-columns:48px minmax(0,1fr);gap:7px}.dm-wrap .dm-watchdog-record>.dm-badge{grid-column:2;justify-self:start}.dm-wrap .dm-watchdog-lastcheck-head{align-items:flex-start;flex-direction:column;gap:4px}}'+

  '.dm-wrap .dm-watchdog-row:last-child{border-bottom:0}'+
  '.dm-wrap .dm-profile-progress{padding:13px;border:1px solid rgba(110,118,129,.19);border-radius:10px;background:rgba(110,118,129,.04)}'+
  '.dm-wrap .dm-page-nav{padding:5px;border:1px solid rgba(110,118,129,.17);border-radius:11px;background:var(--background-color-base,transparent);box-shadow:0 2px 8px rgba(15,23,42,.035)}'+
  '.dm-wrap .dm-page-tabs{gap:5px;padding:0}'+
  '.dm-wrap .dm-page-tab{border-radius:8px!important;padding:8px 12px!important}'+
  '.dm-wrap .dm-page-tab.active{box-shadow:0 1px 3px rgba(15,23,42,.05)!important}'+
  '.dm-wrap .dm-page{gap:8px;margin-top:14px;padding-top:10px;border-top:1px solid rgba(110,118,129,.14)}'+
  '.dm-wrap .dm-log{padding:13px;border:1px solid rgba(255,255,255,.08);border-radius:10px;line-height:1.6;box-shadow:inset 0 1px 4px rgba(0,0,0,.16)}'+
  '.dm-wrap .dm-confirm-body{display:flex;flex-direction:column;gap:4px;padding:2px}'+
  '.dm-wrap .dm-confirm-body .dm-row{padding:9px 10px;border:1px solid rgba(110,118,129,.15);border-radius:8px;background:rgba(110,118,129,.035)}'+
  'html[data-dm-palette="dark"] .dm-wrap .dm-header{border-color:rgba(255,255,255,.1);background:linear-gradient(135deg,rgba(255,255,255,.055),rgba(255,255,255,.015))}'+
  'html[data-dm-palette="dark"] .dm-wrap .dm-card{background:#1c2128;border-color:rgba(255,255,255,.1);box-shadow:0 2px 9px rgba(0,0,0,.2)}'+
  'html[data-dm-palette="dark"] .dm-wrap .dm-card:hover{border-color:rgba(255,255,255,.18);box-shadow:0 4px 14px rgba(0,0,0,.25)}'+
  'html[data-dm-palette="dark"] .dm-wrap .dm-card>h3{border-bottom-color:rgba(255,255,255,.1)}'+
  'html[data-dm-palette="dark"] .dm-wrap .dm-hint{background:rgba(255,255,255,.035);border-left-color:rgba(255,255,255,.2)}'+
  'html[data-dm-palette="dark"] .dm-wrap .dm-setting,html[data-dm-palette="dark"] .dm-wrap .dm-component-item,html[data-dm-palette="dark"] .dm-wrap .dm-component-group,html[data-dm-palette="dark"] .dm-wrap .dm-component-dns,html[data-dm-palette="dark"] .dm-wrap .dm-doh-row,html[data-dm-palette="dark"] .dm-wrap .dm-slot-table>.dm-slot-entry:not(.dm-device-dns-entry),html[data-dm-palette="dark"] .dm-wrap .dm-picker-item{background:rgba(255,255,255,.025);border-color:rgba(255,255,255,.09)}'+
  'html[data-dm-palette="dark"] .dm-wrap .dm-catalog-item{background:#1c2128;border-color:rgba(255,255,255,.1);box-shadow:0 1px 4px rgba(0,0,0,.2)}'+
  'html[data-dm-palette="dark"] .dm-wrap .dm-page-nav{border-color:rgba(255,255,255,.1);box-shadow:0 2px 8px rgba(0,0,0,.2)}'+
  'html[data-dm-palette="dark"] .dm-wrap .dm-page-tab.active{border-color:rgba(255,255,255,.13)!important;border-bottom-color:#1c2128!important;background:#1c2128!important}'+
  '.dm-wrap #dm-overview{--ov-card:#fff;--ov-line:#e0e4e8;--ov-text:#202831;--ov-muted:#6c7784;--ov-soft:#f6f7f8;--ov-shadow:0 6px 24px #233a4b09;color:var(--ov-text);font-family:system-ui,-apple-system,Segoe UI,sans-serif}'+
  'html[data-dm-palette="dark"] .dm-wrap #dm-overview{--ov-card:#191e25;--ov-line:#303640;--ov-text:#edf0f5;--ov-muted:#aab3bf;--ov-soft:#14181e;--ov-shadow:0 10px 30px #0002}'+
  '.dm-wrap #dm-overview .dm-overview-heading{font-size:26px;letter-spacing:-.045em;margin:8px 0 5px}.dm-wrap #dm-overview .dm-overview-subtitle{color:var(--ov-muted);opacity:1;font-size:13px;margin-bottom:24px}.dm-wrap #dm-overview .dm-overview-system{gap:14px}.dm-wrap #dm-overview .dm-overview-section{font-size:15px;margin:24px 0 12px}'+
  '.dm-wrap #dm-overview .dm-card,html[data-dm-palette="dark"] .dm-wrap #dm-overview .dm-card{background:var(--ov-card);color:var(--ov-text);border:1px solid var(--ov-line);border-radius:12px;padding:18px;box-shadow:var(--ov-shadow)}.dm-wrap #dm-overview .dm-card:hover,html[data-dm-palette="dark"] .dm-wrap #dm-overview .dm-card:hover{border-color:var(--ov-line);box-shadow:var(--ov-shadow)}.dm-wrap #dm-overview .dm-card>h3{font-size:15px;font-weight:650;letter-spacing:-.01em;border-bottom:1px solid var(--ov-line);margin:0 0 14px;padding:0 0 14px}.dm-wrap #dm-overview .dm-card>h3:before{display:none}'+
  '.dm-wrap #dm-overview .dm-component-item,.dm-wrap #dm-overview .dm-component-group,.dm-wrap #dm-overview .dm-component-dns,html[data-dm-palette="dark"] .dm-wrap #dm-overview .dm-component-item,html[data-dm-palette="dark"] .dm-wrap #dm-overview .dm-component-group,html[data-dm-palette="dark"] .dm-wrap #dm-overview .dm-component-dns{background:transparent;border:0;border-bottom:1px solid var(--ov-line);border-radius:0;margin:0;padding:11px 0}.dm-wrap #dm-overview .dm-component-dns:first-child{border-top:0}.dm-wrap #dm-overview .dm-component-item:last-child,.dm-wrap #dm-overview .dm-component-group:last-child,.dm-wrap #dm-overview .dm-component-dns:last-child{border-bottom:0}.dm-wrap #dm-overview .dm-component-dns-list{gap:0;margin:0}.dm-wrap #dm-overview .dm-component-dns-slot{background:var(--ov-soft);color:var(--ov-muted);opacity:1;font-weight:600}.dm-wrap #dm-overview .dm-component-details{color:var(--ov-muted);opacity:1}.dm-wrap #dm-overview .dm-version-line{margin:0;padding:9px 0;border-bottom:1px solid var(--ov-line)}.dm-wrap #dm-overview .dm-label{color:var(--ov-muted);opacity:1}.dm-wrap #dm-overview .dm-actions{margin-top:16px}.dm-wrap #dm-overview .cbi-button{border-radius:8px}'+
  '@media(max-width:850px){.dm-wrap #dm-overview .dm-overview-system{grid-template-columns:minmax(0,1fr)}}@media(max-width:560px){.dm-wrap #dm-overview .dm-overview-heading{font-size:23px}.dm-wrap #dm-overview .dm-overview-subtitle{margin-bottom:18px}.dm-wrap #dm-overview .dm-card,html[data-dm-palette="dark"] .dm-wrap #dm-overview .dm-card{padding:15px}.dm-wrap #dm-overview .dm-doh-profile{margin-left:0}}'+
  '#maincontent:has(.dm-dashboard) #tabmenu{display:none}.dm-wrap.dm-dashboard{display:grid;grid-template-columns:210px minmax(0,1fr);column-gap:24px;row-gap:14px;align-items:start}.dm-dashboard .dm-design-nav{grid-column:1;grid-row:1;position:relative;padding:18px 12px;border:1px solid #e0e4e8;border-radius:12px;background:#fff}.dm-dashboard>.dm-content{grid-column:2;grid-row:1;min-width:0;width:100%}.dm-dashboard .dm-design-brand{font-size:15px;font-weight:750;letter-spacing:-.03em;padding:2px 10px 20px;color:#202831}.dm-dashboard .dm-design-brand small{display:block;color:#6c7784;font-size:10px;letter-spacing:.06em;font-weight:500}.dm-dashboard .dm-design-label{padding:0 10px 8px;color:#6c7784;text-transform:uppercase;letter-spacing:.1em;font-size:10px}.dm-dashboard .dm-design-links{display:grid;gap:3px}.dm-dashboard .dm-design-link{display:flex;align-items:center;gap:10px;text-decoration:none;color:#6c7784;padding:9px 10px;border-radius:8px;font-size:13px;line-height:1.3}.dm-dashboard .dm-design-link:hover,.dm-dashboard .dm-design-link:focus-visible{background:#f4f6f7;color:#202831}.dm-dashboard .dm-design-link.active{color:#202831;background:#f4f6f7;font-weight:650}.dm-dashboard .dm-design-icon{width:17px;text-align:center;font-size:16px}.dm-dashboard .dm-design-caption{margin:20px 10px 0;padding-top:12px;border-top:1px solid #e0e4e8;color:#6c7784;font-size:11px}'+
  'html[data-dm-palette="dark"] .dm-dashboard .dm-design-nav{background:#14181e;border-color:#303640}html[data-dm-palette="dark"] .dm-dashboard .dm-design-brand{color:#edf0f5}html[data-dm-palette="dark"] .dm-dashboard .dm-design-label,html[data-dm-palette="dark"] .dm-dashboard .dm-design-caption,html[data-dm-palette="dark"] .dm-dashboard .dm-design-link{color:#aab3bf}html[data-dm-palette="dark"] .dm-dashboard .dm-design-link.active,html[data-dm-palette="dark"] .dm-dashboard .dm-design-link:hover,html[data-dm-palette="dark"] .dm-dashboard .dm-design-link:focus-visible{background:#252b34;color:#edf0f5}html[data-dm-palette="dark"] .dm-dashboard .dm-design-caption{border-color:#303640}'+
  '@media(max-width:740px){.dm-wrap.dm-dashboard{display:flex;gap:12px}.dm-dashboard .dm-design-nav{position:static;padding:8px;width:100%;box-sizing:border-box}.dm-dashboard .dm-design-brand,.dm-dashboard .dm-design-label,.dm-dashboard .dm-design-caption{display:none}.dm-dashboard .dm-design-links{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:3px}.dm-dashboard .dm-design-link{min-width:0;padding:8px;font-size:12px}.dm-dashboard .dm-design-icon{font-size:14px}}'+
  '.dm-wrap.dm-dashboard{--design-card:#fff;--design-line:#e0e4e8;--design-text:#202831;--design-shadow:0 6px 24px #233a4b09;font-family:system-ui,-apple-system,Segoe UI,sans-serif}html[data-dm-palette="dark"] .dm-wrap.dm-dashboard{--design-card:#191e25;--design-line:#303640;--design-text:#edf0f5;--design-shadow:0 10px 30px #0002}.dm-dashboard section .dm-card,html[data-dm-palette="dark"] .dm-dashboard section .dm-card{background:var(--design-card);border:1px solid var(--design-line);color:var(--design-text);border-radius:12px;box-shadow:var(--design-shadow)}.dm-dashboard section .dm-card>h3{border-bottom:1px solid var(--design-line);font-size:15px;letter-spacing:-.01em}.dm-dashboard section .dm-card>h3:before{display:none}.dm-dashboard section .cbi-button{border-radius:8px}@media(max-width:740px){.dm-dashboard section{min-width:0;width:100%}}'+
  '.dm-dashboard .dm-content>section+section:not(#dm-page-title){margin-top:14px}.dm-dashboard section>.dm-card+.dm-card{margin-top:14px}.dm-dashboard .dm-mobile-nav{display:none}.dm-dashboard .dm-design-caption a{color:inherit;text-decoration:none}.dm-dashboard .dm-design-caption a:hover{text-decoration:underline}.dm-dashboard .dm-header{background:transparent!important;border:0!important;border-bottom:1px solid var(--design-line)!important;border-radius:0!important;box-shadow:none!important;padding:9px 0 12px!important}.dm-dashboard .dm-header h2{font-size:14px;font-weight:650}.dm-dashboard .dm-header-by{background:transparent!important;border:0!important;padding:0!important}.dm-dashboard .dm-design-status{display:flex;align-items:center;gap:12px;margin:2px 0 18px}.dm-dashboard .dm-design-status-icon{display:grid;place-items:center;flex:none;width:38px;height:38px;background:rgba(44,165,100,.13);color:#238755;border-radius:11px;font-size:20px}.dm-dashboard .dm-design-status strong,.dm-dashboard .dm-design-status small,.dm-dashboard .dm-design-facts small,.dm-dashboard .dm-design-facts strong{display:block}.dm-dashboard .dm-design-status small,.dm-dashboard .dm-design-facts small{font-size:11px;opacity:.7}.dm-dashboard .dm-design-status .dm-badge{margin-left:auto}.dm-dashboard .dm-design-facts{display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:12px;border-top:1px solid var(--design-line);padding-top:14px}.dm-dashboard .dm-design-facts strong{font-size:12px;overflow-wrap:anywhere}.dm-dashboard .dm-design-open{display:inline-block;margin-top:14px;font-size:12px;font-weight:650;text-decoration:none}.dm-dashboard .dm-design-open:focus-visible,.dm-dashboard .dm-mobile-link:focus-visible{outline:2px solid #2ca564;outline-offset:2px}'+
  '@media(max-width:740px){.dm-wrap.dm-dashboard{padding-bottom:86px}.dm-dashboard .dm-design-nav{display:none}.dm-dashboard .dm-mobile-nav{display:flex;position:fixed;bottom:0;left:0;right:0;z-index:40;align-items:stretch;justify-content:space-around;background:var(--design-card);border-top:1px solid var(--design-line);padding:6px 3px max(6px,env(safe-area-inset-bottom));box-shadow:0 -3px 16px #0002}.dm-dashboard .dm-mobile-link,.dm-dashboard .dm-mobile-more summary{display:flex;flex-direction:column;align-items:center;justify-content:center;gap:2px;min-width:0;color:var(--design-text);text-decoration:none;font-size:10px;line-height:1.25;padding:3px 5px;cursor:pointer}.dm-dashboard .dm-mobile-link.active{color:#249455;font-weight:700}.dm-dashboard .dm-mobile-icon{font-size:17px;line-height:1}.dm-dashboard .dm-mobile-more{position:relative}.dm-dashboard .dm-mobile-more summary{list-style:none}.dm-dashboard .dm-mobile-more summary::-webkit-details-marker{display:none}.dm-dashboard .dm-mobile-menu{position:absolute;bottom:100%;right:0;width:165px;background:var(--design-card);border:1px solid var(--design-line);border-radius:10px;padding:6px;box-shadow:var(--design-shadow)}.dm-dashboard .dm-mobile-menu .dm-mobile-link{display:flex;flex-direction:row;justify-content:flex-start;gap:8px;font-size:12px;padding:9px}.dm-dashboard .dm-design-facts{gap:7px}.dm-dashboard .dm-design-facts strong{font-size:11px}}'+
  // Keep the desktop rail inside the LuCI content area, below any theme navigation.
  'body:has(.dm-dashboard)>header,body:has(.dm-dashboard)>footer{display:none}body:has(.dm-dashboard) #maincontent{width:auto;max-width:none;margin:0;padding:0}body:has(.dm-dashboard) #maincontent>.alert-message{margin:12px 24px}body:has(.dm-dashboard) #view{margin:0}.dm-wrap.dm-dashboard,#maincontent #view .dm-wrap.dm-dashboard{display:grid;grid-template-columns:230px minmax(0,1fr);align-content:start;gap:0 24px;padding:0 36px 64px 0;max-width:none;min-height:100vh;box-sizing:border-box}.dm-dashboard .dm-design-nav{position:relative;top:auto;width:auto;min-width:0;box-sizing:border-box;border:0;border-right:1px solid var(--design-line);border-radius:0;padding:24px 14px}.dm-dashboard .dm-content>section{min-width:0;max-width:none;width:100%;margin-inline:0}.dm-dashboard #dm-page-title{padding:26px 0 12px}.dm-dashboard #dm-page-title h1{font-size:26px;letter-spacing:-.045em;line-height:1.2;margin:0 0 7px}.dm-dashboard #dm-page-title p{font-size:13px;opacity:.7;margin:0}.dm-dashboard section .dm-card:hover{border-color:var(--design-line);box-shadow:var(--design-shadow)}@media(max-width:740px){body:has(.dm-dashboard) #maincontent>.alert-message{margin:10px 16px}.dm-wrap.dm-dashboard,#maincontent #view .dm-wrap.dm-dashboard{display:block;padding:0 16px 86px}.dm-dashboard #dm-page-title{padding:20px 0 10px}.dm-dashboard #dm-page-title h1{font-size:23px}}'+
  '.dm-dashboard .dm-design-brand{display:flex;align-items:center;gap:10px;padding:0 9px 28px}.dm-dashboard .dm-design-brand-mark{display:grid;place-items:center;flex:none;width:32px;height:32px;border:1px solid #75c99b;border-radius:10px;color:#168451;font-size:18px}html[data-dm-palette="dark"] .dm-dashboard .dm-design-brand-mark{color:#65d494}.dm-dashboard .dm-design-nav{display:flex;flex-direction:column}.dm-dashboard .dm-design-caption{margin-top:auto;padding-top:16px}.dm-dashboard .dm-design-links{margin-bottom:20px}@media(max-width:740px){.dm-dashboard .dm-design-nav{display:none}}'+
  '.dm-dashboard section .dm-toggle-card{background:transparent;border-color:var(--design-line);border-radius:10px}.dm-dashboard section .dm-toggle-card.is-on{background:rgba(35,134,54,.07);border-color:rgba(35,134,54,.55)}.dm-dashboard section .dm-toggle-card:hover:not(:disabled){border-color:rgba(110,118,129,.55)}.dm-dashboard section .dm-input,.dm-dashboard section input:not([type=checkbox]):not([type=radio]),.dm-dashboard section select,.dm-dashboard section textarea{border-color:var(--design-line);border-radius:8px}.dm-dashboard section .cbi-button:focus-visible,.dm-dashboard section input:focus-visible,.dm-dashboard section select:focus-visible,.dm-dashboard section textarea:focus-visible{outline:2px solid #2ca564;outline-offset:2px}.dm-dashboard section .dm-hint{border-radius:8px}.dm-dashboard section .dm-seg .cbi-button{border-radius:8px!important}.dm-dashboard section .dm-setting-desc{line-height:1.5}@media(prefers-reduced-motion:reduce){.dm-dashboard section .dm-toggle-card,.dm-dashboard section .cbi-button{transition:none}}'+
  '@keyframes dm-page-enter{from{opacity:.65}to{opacity:1}}.dm-dashboard.dm-enter>.dm-content>section:not(#dm-header){animation:dm-page-enter 1.24s cubic-bezier(.16,1,.3,1)}.dm-dashboard .dm-design-link,.dm-dashboard .dm-mobile-link{transition:background-color 1.15s ease,color 1.15s ease}.dm-dashboard .cbi-button:active:not(:disabled),.dm-dashboard .dm-toggle-card:active:not(:disabled){transform:scale(.99)}@media(prefers-reduced-motion:reduce){.dm-dashboard.dm-enter>.dm-content>section:not(#dm-header){animation:none}.dm-dashboard .dm-design-link,.dm-dashboard .dm-mobile-link{transition:none}.dm-dashboard .cbi-button:active:not(:disabled),.dm-dashboard .dm-toggle-card:active:not(:disabled){transform:none}}'+
  '.dm-dashboard .dm-loading-card{color:var(--design-text);font-size:13px}'+
  '@media(max-width:480px){.dm-dashboard section .dm-toggle-card{flex-wrap:wrap}.dm-dashboard section .dm-toggle-main{flex-basis:100%}.dm-dashboard section .dm-toggle-side{width:100%;flex-direction:row;align-items:center;justify-content:space-between}}'+
  '@media(max-width:850px){.dm-wrap .dm-custom-dns-form{grid-template-columns:repeat(2,minmax(0,1fr))}.dm-wrap .dm-custom-dns-form>.cbi-button{grid-column:1/-1}.dm-wrap .dm-doh-row{grid-template-columns:minmax(0,1fr) max-content}.dm-wrap .dm-doh-slot{grid-column:1;grid-row:1}.dm-wrap .dm-doh-name{grid-column:1;grid-row:2;max-width:none}.dm-wrap .dm-doh-state{grid-column:2;grid-row:2;justify-self:end}.dm-wrap .dm-doh-actions{grid-column:1/-1;grid-row:3;justify-content:flex-start}.dm-wrap .dm-slot-row{grid-template-columns:40px minmax(0,1fr) auto}.dm-wrap .dm-slot-endpoint{display:none}.dm-wrap .dm-slot-state{grid-column:2/4;grid-row:2;display:block}.dm-wrap .dm-inline{grid-column:2/4;grid-row:3;justify-content:flex-start}}'+
  '@media(max-width:560px){.dm-wrap{gap:11px}.dm-wrap .dm-header{padding:11px 12px;border-radius:11px}.dm-wrap .dm-header h2{font-size:16px}.dm-wrap .dm-card{padding:13px;border-radius:12px}.dm-wrap .dm-card>h3{margin-bottom:11px;padding-bottom:9px;font-size:13.5px}.dm-wrap .dm-card>h3:before{height:14px}.dm-wrap .dm-grid2,.dm-wrap .dm-grid3,.dm-wrap .dm-grid4{gap:9px}.dm-wrap .dm-row{align-items:flex-start;gap:7px}.dm-wrap .dm-hint{padding:9px 10px}.dm-wrap .dm-doh-row{gap:7px;padding:9px}.dm-wrap .dm-catalog{grid-template-columns:minmax(0,1fr);gap:9px}.dm-wrap .dm-catalog-item{padding:12px}.dm-wrap .dm-custom-dns-form{grid-template-columns:minmax(0,1fr)}.dm-wrap .dm-custom-dns-form>.cbi-button{grid-column:auto;width:100%}.dm-wrap .dm-setting-line{align-items:flex-start}.dm-wrap .dm-setting-controls{justify-content:flex-start}.dm-wrap .dm-watchdog-row{grid-template-columns:minmax(0,1fr) 82px auto;gap:7px}.dm-wrap .dm-watchdog-row .dm-input{width:82px!important}.dm-wrap .dm-picker-item{align-items:flex-start;flex-direction:column}.dm-wrap .dm-picker-actions{width:100%}.dm-wrap .dm-picker-actions .cbi-button{flex:1 1 auto}.dm-wrap .dm-page-tabs{gap:3px}.dm-wrap .dm-page-tab{padding:7px 9px!important;font-size:11.5px!important}.dm-wrap .dm-page-nav{top:0}.dm-wrap .dm-page{margin-top:10px}}';
  css +=
    '.dm-dashboard :is(button.cbi-button,.dm-toggle-card,.dm-catalog-family,.dm-flow-logrow,.dm-flow-follow){transition:transform 1.32s cubic-bezier(.24,.62,.27,1),box-shadow 1.30s ease,border-color 1.28s ease,background-color 1.28s ease,color 1.28s ease,opacity 1.26s ease}'+
    '@media(hover:hover) and (pointer:fine){.dm-dashboard :is(button.cbi-button,.dm-toggle-card,.dm-catalog-family,.dm-flow-logrow,.dm-flow-follow):hover:not(:disabled):not([aria-disabled="true"]){transform:translateY(-2px);box-shadow:0 5px 13px #0f172a29}}'+
    '.dm-dashboard :is(button.cbi-button,.dm-toggle-card,.dm-catalog-family,.dm-flow-logrow,.dm-flow-follow):active:not(:disabled):not([aria-disabled="true"]){transform:scale(.976);box-shadow:inset 0 0 0 2px color-mix(in srgb,currentColor 25%,transparent)}'+
    '.dm-dashboard :is(button.cbi-button,.dm-toggle-card,.dm-catalog-family,.dm-flow-logrow,.dm-flow-follow):focus-visible{outline:2px solid #568ae0;outline-offset:2px}'+
    '.dm-dashboard [data-dm-version-check]{min-inline-size:12.5rem}.dm-dashboard [data-dm-version-engine]{min-inline-size:12.5rem}.dm-dashboard [data-dm-version-update]{min-inline-size:7rem}'+
    '.dm-dashboard [data-dm-version-actions] button{max-inline-size:100%}'+
    '.dm-dashboard button[aria-disabled="true"]:not(.dm-pending){opacity:.65;cursor:default}'+
    '.dm-dashboard button.dm-pending{background-image:linear-gradient(112deg,transparent 33%,rgba(81,151,226,.20) 50%,transparent 67%);background-size:230% 100%;animation:dm-action-sweep 1.55s linear infinite}'+
    '@keyframes dm-action-sweep{from{background-position:100% 0}to{background-position:-80% 0}}'+
    '.dm-dashboard .dm-operation-result{animation:dm-operation-enter 1.48s cubic-bezier(.24,.62,.27,1) both}'+
    '@keyframes dm-operation-enter{from{opacity:.42;transform:translateY(3px)}to{opacity:1;transform:none}}'+
    '@media(prefers-reduced-motion:reduce){.dm-dashboard :is(button.cbi-button,.dm-toggle-card,.dm-catalog-family,.dm-flow-logrow,.dm-flow-follow){transition:none!important;transform:none!important}.dm-dashboard button.dm-pending,.dm-dashboard .dm-operation-result{animation:none!important}.dm-dashboard button.dm-pending{background-image:none}}';
  css += '.dm-feedback-managed{box-sizing:border-box;min-height:0;display:flex;align-items:flex-start;justify-content:space-between;gap:8px;max-width:100%;overflow-wrap:anywhere}.dm-feedback-copy{min-width:0}.dm-feedback-managed.warn{background:#b982141a;border-color:#b9821470;color:var(--design-text,inherit)}.dm-feedback-managed .dm-feedback-dismiss{flex:none;padding:0 6px;min-height:24px;min-width:26px;margin:0;font:inherit}.dm-dashboard :is(.dm-inline-msg,.dm-setting-feedback,.dm-applied).dm-feedback-managed{animation:none}.dm-dashboard .dm-feedback-managed.dm-feedback-arrival{animation:dm-readable-appear 1.30s var(--dm-motion-ease) both}.dm-dashboard .dm-feedback-managed.dm-feedback-leaving{animation:dm-readable-leave 1.54s var(--dm-motion-ease) both;pointer-events:none}@keyframes dm-readable-appear{from{opacity:.45}to{opacity:1}}@keyframes dm-readable-leave{from{opacity:1}to{opacity:0}}.dm-dashboard .dm-feedback-leaving.dm-feedback-collapse{box-sizing:border-box;min-height:0;overflow:hidden;animation:dm-notice-collapse 1.54s var(--dm-motion-ease) both}@keyframes dm-notice-collapse{from{opacity:var(--dm-notice-opacity,1);height:var(--dm-notice-height);padding-top:var(--dm-notice-pt);padding-bottom:var(--dm-notice-pb);margin-top:var(--dm-notice-mt);margin-bottom:var(--dm-notice-mb);border-top-width:var(--dm-notice-bt);border-bottom-width:var(--dm-notice-bb)}to{opacity:0;height:0;padding-top:0;padding-bottom:0;margin-top:0;margin-bottom:0;border-top-width:0;border-bottom-width:0}}@media(prefers-reduced-motion:reduce){.dm-dashboard .dm-feedback-managed{animation:none!important}}';
  // Do not stack a full section fade and a separate entrance on its children.
  css +=
    '.dm-dashboard,#modal_overlay>.modal.dm-animated-dialog{--dm-motion-ease:cubic-bezier(.30,.28,.36,1);--dm-motion-control:.22s;--dm-motion-panel:1.28s;--dm-motion-fade:1.54s}'+
    '#modal_overlay>.modal.dm-animated-dialog{--dm-dialog-line:#6e76812e;border:1px solid var(--dm-dialog-line);border-radius:14px;box-shadow:0 12px 40px #10192a38;overflow-wrap:anywhere}'+
    '#modal_overlay.dm-dialog-backdrop{background:transparent!important;isolation:isolate}#modal_overlay.dm-dialog-backdrop::before{content:"";position:fixed;inset:0;z-index:-1;background:#0b14249c;pointer-events:none}'+
    '@media(prefers-reduced-motion:no-preference){#modal_overlay.dm-backdrop-enter::before{animation:dm-shade-in 1.28s cubic-bezier(.30,.28,.36,1) both}#modal_overlay.dm-backdrop-leave::before{animation:dm-shade-out .22s cubic-bezier(.30,.28,.36,1) both}}@keyframes dm-shade-in{from{opacity:0}to{opacity:1}}@keyframes dm-shade-out{from{opacity:var(--dm-backdrop-opacity,1)}to{opacity:0}}'+
    '#modal_overlay.dm-backdrop-leave{pointer-events:none}'+
    '#modal_overlay>.modal.dm-animated-dialog>h4{margin:0 0 12px;padding:0 0 10px;border-bottom:1px solid var(--dm-dialog-line);line-height:1.35}'+
    '#modal_overlay>.modal.dm-animated-dialog>.right{display:flex;flex-wrap:wrap;justify-content:flex-end;align-items:center;gap:8px;margin-top:12px;padding-top:10px;border-top:1px solid var(--dm-dialog-line)}'+
    '#modal_overlay>.modal.dm-animated-dialog .dm-confirm-body{display:grid;min-width:0;gap:6px}#modal_overlay>.modal.dm-animated-dialog .dm-confirm-body .dm-row{display:flex;align-items:baseline;justify-content:space-between;gap:6px 12px;flex-wrap:wrap;padding:9px 10px;border:1px solid var(--dm-dialog-line);border-radius:8px;background:#6e768109}#modal_overlay>.modal.dm-animated-dialog .dm-confirm-body .dm-row-value{min-width:0;overflow-wrap:anywhere}'+
    '.dm-dashboard #dm-time [data-dm-feedback]{scroll-margin-block-end:86px}'+
    '.dm-dashboard :is(details)>summary:focus-visible,.dm-dashboard :is(.dm-design-link,.dm-mobile-link):focus-visible,#modal_overlay>.modal.dm-animated-dialog button:focus-visible{outline:2px solid #568ae0;outline-offset:3px}'+
    '.dm-dashboard #dm-initial-loading{display:grid;gap:8px;max-inline-size:32rem;padding:8px 0 12px}.dm-dashboard #dm-initial-loading[hidden]{display:none}'+
    '.dm-dashboard .dm-section-load-track{display:block;width:100%;max-inline-size:32rem;height:3px;border-radius:99px;overflow:hidden;background:color-mix(in srgb,var(--dm-catalog-accent) 18%,transparent)}.dm-section-load-track i{display:block;width:36%;height:100%;border-radius:inherit;background:linear-gradient(90deg,transparent,var(--dm-catalog-accent),transparent);transform:translateX(89%)}'+
    '.dm-dashboard{--dm-catalog-accent:#2168a0;--dm-catalog-ok:#147449;--dm-catalog-stop:#a35413;--dm-catalog-error:#aa293d}html[data-dm-palette="dark"] .dm-dashboard{--dm-catalog-accent:#82bdff;--dm-catalog-ok:#5bdcaa;--dm-catalog-stop:#ffb978;--dm-catalog-error:#ff879d}'+
    '.dm-wrap .dm-catalog-progress{border:1px solid color-mix(in srgb,var(--dm-catalog-accent) 23%,var(--design-line));background:linear-gradient(125deg,color-mix(in srgb,var(--dm-catalog-accent) 8%,transparent),transparent 72%),var(--design-panel,transparent);border-radius:14px}'+
    '.dm-catalog-progress-status{display:grid;grid-template-columns:10px minmax(0,1fr) auto;align-items:center;gap:9px;color:var(--dm-catalog-accent)}.dm-catalog-progress-status[data-progress-state="done"]{color:var(--dm-catalog-ok)}.dm-catalog-progress-status[data-progress-state="stopped"],.dm-catalog-progress-status[data-progress-state="draining"]{color:var(--dm-catalog-stop)}.dm-catalog-progress-status[data-progress-state="failed"]{color:var(--dm-catalog-error)}'+
    '.dm-catalog-progress-lamp{inline-size:7px;block-size:7px;background:currentColor;border-radius:50%}.dm-catalog-progress-value{font-size:15px;font-weight:700;font-variant-numeric:tabular-nums}.dm-catalog-progress-count{margin-top:8px;font-size:12px;opacity:.82;font-variant-numeric:tabular-nums}'+
    '.dm-catalog-progress-track{overflow:hidden;height:8px;border-radius:999px;margin-top:8px;background:color-mix(in srgb,var(--dm-catalog-accent) 14%,transparent)}.dm-catalog-progress-fill{display:block;position:relative;overflow:hidden;height:100%;border-radius:inherit;background:linear-gradient(90deg,var(--dm-catalog-accent),var(--dm-catalog-ok))}.dm-catalog-progress-fill:after{content:"";position:absolute;inset:0 auto 0 0;width:58%;opacity:0;background:linear-gradient(90deg,transparent,#ffffff70,transparent)}'+
    '.dm-catalog-progress-phase:not([hidden]){margin-top:6px}'+
    '@media(prefers-reduced-motion:no-preference){'+
    '.dm-dashboard.dm-enter>.dm-content>section:not(#dm-header){animation:none}'+
    '.dm-dashboard .dm-catalog-progress{animation:dm-feedback-in 1.68s var(--dm-motion-ease) both}'+
    '.dm-dashboard .dm-catalog-progress-fill{transition:width 1.72s cubic-bezier(.22,.62,.27,1)}'+
    '.dm-catalog-progress-status[data-progress-state="running"] .dm-catalog-progress-lamp,.dm-catalog-progress-status[data-progress-state="preparing"] .dm-catalog-progress-lamp{animation:dm-catalog-beacon 2s ease-in-out infinite}'+
    '.dm-catalog-progress:has([data-progress-state="running"]) .dm-catalog-progress-fill:after{animation:dm-catalog-sweep 2.5s ease-in-out infinite}'+
    '@keyframes dm-catalog-beacon{0%,100%{opacity:1;box-shadow:0 0 0 0 transparent}50%{opacity:.68;box-shadow:0 0 0 4px color-mix(in srgb,currentColor 18%,transparent)}}'+
    '@keyframes dm-catalog-sweep{0%{transform:translateX(-140%);opacity:0}30%{opacity:.8}75%,100%{transform:translateX(215%);opacity:0}}'+
    '.dm-dashboard :is(.dm-card,.dm-design-link,.dm-mobile-link){transition:background-color 1.42s var(--dm-motion-ease),border-color 1.42s var(--dm-motion-ease),box-shadow 1.42s var(--dm-motion-ease),transform 1.42s var(--dm-motion-ease),color 1.36s ease}'+
    '@media(hover:hover) and (pointer:fine){.dm-dashboard .dm-catalog-item:hover{transform:translateY(-2px);border-color:color-mix(in srgb,var(--dm-catalog-accent) 48%,var(--design-line));box-shadow:0 9px 24px #10192a18}}'+
    '.dm-dashboard.dm-motion-enter>.dm-content>section:not(#dm-header):not(#dm-page-title){animation:dm-route-settle var(--dm-motion-panel) var(--dm-motion-ease) both}'+
    '.dm-dashboard.dm-route-fade>.dm-content>section:not(#dm-header):not(#dm-page-title){animation:dm-route-switch 1.27s var(--dm-motion-ease) both}'+
    '@keyframes dm-route-switch{from{opacity:.8}to{opacity:1}}'+
    '.dm-dashboard :is(.dm-design-open,.dm-flow-result a,.dm-design-brand-author,.dm-design-caption a,a.cbi-button){transition:opacity 1.38s ease,color 1.42s ease,filter 1.42s ease}'+
    '@media(hover:hover) and (pointer:fine){.dm-dashboard :is(.dm-design-open,.dm-flow-result a,.dm-design-brand-author,.dm-design-caption a,a.cbi-button):hover{filter:brightness(1.22);opacity:.84}}'+
    '.dm-dashboard :is(.dm-design-open,.dm-flow-result a,.dm-design-brand-author,.dm-design-caption a,a.cbi-button):active{opacity:.68}'+
    '@keyframes dm-route-settle{from{opacity:.8}to{opacity:1}}'+
    '.dm-section-load-track i{animation:dm-load-sweep 1.65s linear infinite}'+
    '@keyframes dm-load-sweep{from{transform:translateX(-100%)}to{transform:translateX(279%)}}'+
    '.dm-wrap.dm-dashboard :is(button,.dm-toggle-card,.dm-catalog-family,.dm-flow-logrow,.dm-flow-follow,.dm-design-link,.dm-mobile-link,details>summary,.dm-device-dns-option,input,select,textarea),#modal_overlay>.modal.dm-animated-dialog button{transition-property:transform,box-shadow,border-color,background-color,color,opacity;transition-duration:var(--dm-motion-control);transition-timing-function:var(--dm-motion-ease)}'+
    '@media(hover:hover) and (pointer:fine){.dm-wrap.dm-dashboard :is(button,.dm-design-link,.dm-mobile-link,details>summary,.dm-device-dns-option):hover:not(:disabled):not([aria-disabled="true"]),#modal_overlay>.modal.dm-animated-dialog button:hover:not(:disabled){filter:brightness(1.05)}}'+
    '.dm-wrap.dm-dashboard :is(button,.dm-design-link,.dm-mobile-link,details>summary,.dm-device-dns-option):active:not(:disabled):not([aria-disabled="true"]),#modal_overlay>.modal.dm-animated-dialog button:active:not(:disabled){transform:none;filter:brightness(1.2)}'+
    '.dm-wrap.dm-dashboard :is(button,.dm-design-link,.dm-mobile-link,details>summary,.dm-device-dns-option):active:not(:disabled):not([aria-disabled="true"]),#modal_overlay>.modal.dm-animated-dialog button:active:not(:disabled){transition-duration:.14s,var(--dm-motion-control),var(--dm-motion-control),var(--dm-motion-control),var(--dm-motion-control),var(--dm-motion-control)}'+
    '.dm-dashboard :is(.dm-mobile-link,.dm-mobile-more>summary,button),#modal_overlay>.modal.dm-animated-dialog button{-webkit-tap-highlight-color:transparent}.dm-dashboard .dm-mobile-more>summary:active{opacity:.76}.dm-dashboard :is(.dm-mobile-link,.dm-design-link):active{opacity:.78}'+
    '.dm-dashboard :is(.dm-design-link,.dm-mobile-link)[aria-current="page"]{box-shadow:inset 3px 0 color-mix(in srgb,currentColor 44%,transparent)}'+
    '.dm-dashboard :is(.dm-design-icon,.dm-mobile-icon),.dm-dashboard .dm-fold>summary:before{transition:transform var(--dm-motion-control) var(--dm-motion-ease),color var(--dm-motion-fade) ease}'+
    '.dm-dashboard button.dm-pending,.dm-dashboard .dm-setting-saving{background-image:linear-gradient(112deg,transparent 36%,#5197e21c 53%,transparent 70%);background-size:230% 100%;animation:dm-action-sweep 2.15s linear infinite}'+
    '.dm-dashboard :is(.dm-operation-result,.dm-setting-feedback.ok,.dm-setting-feedback.error,.dm-applied){animation:dm-feedback-in 1.30s var(--dm-motion-ease) both}'+
    '@keyframes dm-feedback-in{from{opacity:.45}to{opacity:1}}'+
    '.dm-dashboard :is(.dm-badge,.dm-dot){transition:background-color var(--dm-motion-fade) ease,color var(--dm-motion-fade) ease,border-color var(--dm-motion-fade) ease}'+
    '.dm-dashboard :is(.dm-input,.dm-slot-domains-input):focus,.dm-dashboard .dm-device-dns-option:has(input:focus-visible){box-shadow:0 0 0 3px #568ae039}'+
    '#modal_overlay>.modal.dm-animated-dialog.dm-dialog-enter{animation:dm-dialog-in 1.28s var(--dm-motion-ease) both}#modal_overlay>.modal.dm-animated-dialog.dm-dialog-leave{animation:dm-dialog-out .22s var(--dm-motion-ease) both}'+
    '@keyframes dm-dialog-in{from{opacity:0}to{opacity:1}}@keyframes dm-dialog-out{from{opacity:var(--dm-dialog-opacity,1)}to{opacity:0}}'+
    '.dm-dashboard .dm-flow-grid[data-pulse]~.dm-flow-result .dm-flow-sample{animation:dm-reading-in 1.58s var(--dm-motion-ease)}@keyframes dm-reading-in{from{opacity:.68}to{opacity:1}}'+
    '@supports (interpolate-size:allow-keywords) and selector(details::details-content){.dm-dashboard :is(.dm-fold,.dm-flow-details,.dm-mobile-more){interpolate-size:allow-keywords}.dm-dashboard :is(.dm-fold,.dm-flow-details,.dm-mobile-more)::details-content{block-size:0;overflow:clip;opacity:0;transition:block-size 1.64s var(--dm-motion-ease),opacity 1.52s var(--dm-motion-ease),content-visibility 1.64s allow-discrete}.dm-dashboard :is(.dm-fold,.dm-flow-details,.dm-mobile-more)[open]::details-content{block-size:auto;opacity:1}.dm-dashboard .dm-mobile-more::details-content{overflow:visible}}'+
    '@supports not ((interpolate-size:allow-keywords) and selector(details::details-content)){.dm-dashboard :is(.dm-fold,.dm-flow-details,.dm-mobile-more)[open]>:not(summary){animation:dm-feedback-in 1.60s var(--dm-motion-ease)}}'+
    '}'+
    '@media(prefers-reduced-motion:reduce){.dm-wrap.dm-dashboard :is(button,details>summary,.dm-fold>summary:before,.dm-design-link,.dm-mobile-link,.dm-toggle-card,.dm-catalog-family,.dm-flow-logrow,.dm-flow-follow,.dm-device-dns-option,input,select,textarea),#modal_overlay>.modal.dm-animated-dialog,#modal_overlay>.modal.dm-animated-dialog button{transition:none!important;animation:none!important;transform:none!important}.dm-dashboard .dm-fold>summary:before,.dm-dashboard .dm-mem-fill{transition:none!important}}';
  // Animate newly fetched results, not progress polls or a single card's status redraw.
  css += '@media(prefers-reduced-motion:no-preference){'+
    '#dm-catalog .dm-catalog[data-dm-catalog-arrival]>:is(.dm-catalog-item,.dm-catalog-family){animation:dm-catalog-arrive 1.30s var(--dm-motion-ease) both}'+
    '#dm-catalog .dm-catalog[data-dm-catalog-arrival]>:nth-child(3n+2){animation-delay:.025s}#dm-catalog .dm-catalog[data-dm-catalog-arrival]>:nth-child(3n+3){animation-delay:.05s}'+
    '@keyframes dm-catalog-arrive{from{opacity:.8}to{opacity:1}}'+
    '#dm-catalog .dm-catalog-loading{animation:dm-feedback-in 1.54s var(--dm-motion-ease) both}'+
    '@media(hover:hover) and (pointer:fine){#dm-catalog :is(.dm-seg button,.dm-page button,.dm-catalog-item button,.dm-actions button):hover:not(:disabled):not([aria-disabled="true"]){border-color:var(--dm-catalog-accent);box-shadow:0 5px 15px color-mix(in srgb,var(--dm-catalog-accent) 24%,transparent)}'+
    '#dm-catalog .dm-catalog-item:hover{transform:translateY(-3px);box-shadow:0 9px 23px color-mix(in srgb,var(--dm-catalog-accent) 16%,transparent)}}'+
    '#dm-catalog :is(.dm-seg button,.dm-page button,.dm-catalog-item button,.dm-actions button):active:not(:disabled):not([aria-disabled="true"]){transform:none;filter:brightness(1.2)}'+
    '}'+
    '#dm-catalog :is(.dm-catalog-summary,.dm-catalog-loading){min-height:1.55em;font-size:12px;margin:6px 0}#dm-catalog .dm-catalog-loading{display:flex;align-items:center;gap:8px;color:var(--dm-catalog-accent)}#dm-catalog .dm-catalog-loading:before{content:"";width:7px;height:7px;border-radius:50%;background:currentColor}'+
    '@media(prefers-reduced-motion:no-preference){#dm-catalog .dm-catalog-loading:before{animation:dm-catalog-beacon 1.8s ease-in-out infinite}}';
  css += '#dm-catalog .dm-catalog{gap:9px}#dm-catalog .dm-catalog-item{display:grid;grid-template-columns:minmax(0,1fr) minmax(0,1.3fr);grid-template-areas:"name name" "address address" "category status" "actions actions";align-items:center;gap:5px 8px;padding:10px 11px;background:var(--design-panel,transparent)}'+
    '#dm-catalog .dm-catalog-item h4{grid-area:name;overflow-wrap:anywhere;line-height:1.3}#dm-catalog .dm-catalog-address{grid-area:address;opacity:.78}'+
    '#dm-catalog .dm-catalog-item .dm-meta{grid-area:category;justify-self:start;max-width:100%;margin:0;padding:2px 6px;line-height:1.3;white-space:normal}'+
    '#dm-catalog .dm-catalog-status{grid-area:status;min-width:0;justify-self:end;text-align:right}#dm-catalog .dm-catalog-status .dm-badge{white-space:normal;text-align:left}'+
    '#dm-catalog .dm-catalog-item .dm-catalog-controls{grid-area:actions;margin-top:3px;padding-top:6px;border-top:1px solid var(--design-line)}'+
    '#dm-catalog .dm-catalog-family{padding:10px 11px;background:color-mix(in srgb,var(--dm-catalog-accent) 6%,var(--design-panel,transparent))}'+
    '.dm-catalog-disclosure{display:grid;grid-column:1/-1;grid-template-rows:0fr;min-width:0;margin-block-start:-9px;opacity:0}.dm-catalog-disclosure[data-open="1"]{grid-template-rows:1fr;margin-block-start:0;opacity:1}.dm-catalog-disclosure-clip{min-height:0;overflow:clip}.dm-catalog-family-chevron{display:inline-block}.dm-catalog-family.is-open .dm-catalog-family-chevron{transform:rotate(90deg)}'+
    '@media(prefers-reduced-motion:no-preference){.dm-catalog-disclosure{transition:grid-template-rows 1.48s var(--dm-motion-ease),margin-block-start 1.48s var(--dm-motion-ease),opacity 1.36s var(--dm-motion-ease)}.dm-catalog-family-chevron{transition:transform 1.38s var(--dm-motion-ease)}.dm-wrap.dm-dashboard button:active:not(:disabled):not([aria-disabled="true"]){transition-duration:.11s}}'+
    '@media(max-width:375px){#dm-catalog .dm-catalog-item{grid-template-columns:minmax(0,1fr);grid-template-areas:"name" "address" "category" "status" "actions"}#dm-catalog .dm-catalog-status{justify-self:start;text-align:left}}';
  css += '.dm-lan-tools{display:flex;align-items:center;justify-content:space-between;gap:12px;flex-wrap:wrap;margin:0 0 11px}.dm-lan-search{inline-size:min(100%,290px);min-height:36px}.dm-lan-count{font-variant-numeric:tabular-nums}'+
    '.dm-lan-rows{display:grid;gap:5px}.dm-lan-list [hidden]{display:none!important}.dm-lan-row{padding:9px 12px;border:1px solid var(--design-line);border-radius:11px}.dm-lan-head{display:grid;grid-template-columns:34px minmax(0,1fr) max-content;align-items:center;gap:10px;width:100%;text-align:left}'+
    '.dm-lan-avatar{display:grid;place-items:center;block-size:32px;inline-size:32px;border-radius:8px;color:var(--dm-catalog-accent);background:color-mix(in srgb,var(--dm-catalog-accent) 15%,transparent);font-size:11px;font-weight:700}.dm-lan-id{min-width:0;display:grid;gap:3px;overflow-wrap:anywhere}.dm-lan-ip{font-size:11px;opacity:.73;font-variant-numeric:tabular-nums}'+
    '.dm-lan-route{border:1px solid var(--design-line);border-radius:7px;padding:3px 7px;font-size:11px;white-space:nowrap;opacity:.8}.dm-lan-route.is-assigned{color:var(--dm-catalog-ok);background:color-mix(in srgb,var(--dm-catalog-ok) 11%,transparent);opacity:1}'+
    '.dm-wrap .dm-lan-rows .dm-device-dns-entry{margin:0;padding:0}.dm-wrap .dm-lan-rows .dm-device-fold>summary{padding:8px 11px}.dm-wrap .dm-lan-rows .dm-device-fold[open]>summary{border-bottom:1px solid var(--design-line)}'+
    '@media(max-width:420px){.dm-lan-head{grid-template-columns:28px minmax(0,1fr) max-content;gap:7px}.dm-lan-avatar{inline-size:26px;block-size:26px}.dm-lan-route{padding-inline:4px}}';
  css += '.dm-dns-policies{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:10px;margin-top:12px}.dm-dns-policy{min-width:0;padding:12px;border:1px solid var(--design-line);border-radius:11px;background:var(--design-panel,transparent)}.dm-dns-policy .dm-row{border:0;padding:0;gap:7px;flex-wrap:wrap}.dm-dns-policy .dm-mini{margin:8px 0;line-height:1.55}.dm-dns-policy .dm-force-seg{margin:8px 0}.dm-dns-policy .dm-dns-policy-note{margin-bottom:0;opacity:.76}@media(max-width:850px){.dm-dns-policies{grid-template-columns:minmax(0,1fr)}}'+
   '@media(prefers-reduced-motion:no-preference){.dm-dns-policy .dm-badge{transition:background-color 1.42s var(--dm-motion-ease),color 1.42s ease}.dm-dns-policy .dm-setting-feedback{animation:dm-feedback-in 1.60s var(--dm-motion-ease) both}}';
  css += '.dm-bootstrap-form{display:grid;gap:14px;margin-top:12px}.dm-bootstrap-form>p{margin:0}.dm-bootstrap-form [hidden]{display:none!important}.dm-bootstrap-applied{display:grid;gap:4px;padding:12px 14px;border:1px solid var(--design-line);border-inline-start:3px solid var(--dm-catalog-ok);border-radius:11px;background:color-mix(in srgb,var(--dm-catalog-ok) 7%,var(--design-panel,transparent))}.dm-bootstrap-kicker{font-size:11px;color:var(--dm-catalog-ok);font-weight:650}.dm-bootstrap-saved{font-size:12px}.dm-bootstrap-saved code{display:block;white-space:normal;overflow-wrap:anywhere;padding-block:4px}'+
    '.dm-bootstrap-mode{display:grid;grid-template-columns:max-content minmax(0,max-content) minmax(0,1fr);align-items:center;gap:8px 12px}.dm-bootstrap-mode>strong,.dm-bootstrap-extra>label,.dm-bootstrap-fieldset legend{font-weight:650}.dm-bootstrap-custom{display:grid;gap:10px}.dm-bootstrap-fieldset{min-width:0;border:0;padding:0;margin:0}.dm-bootstrap-fieldset legend{margin-bottom:5px}.dm-bootstrap-options{grid-template-columns:repeat(auto-fit,minmax(min(100%,188px),1fr));gap:7px;margin:0}.dm-bootstrap-option{padding:7px 9px;border:1px solid var(--design-line);border-radius:9px;min-width:0;background:var(--design-panel,transparent)}.dm-bootstrap-option-copy{display:grid;gap:2px;min-width:0;overflow-wrap:anywhere}.dm-bootstrap-option-copy small{opacity:.68}.dm-bootstrap-option:has(input:checked){border-color:color-mix(in srgb,var(--dm-catalog-ok) 40%,var(--design-line));background:color-mix(in srgb,var(--dm-catalog-ok) 9%,var(--design-panel,transparent))}.dm-bootstrap-option:has(input:focus-visible){outline:2px solid var(--dm-catalog-accent);outline-offset:2px}.dm-bootstrap-option:has(input:disabled){opacity:.6;cursor:not-allowed}.dm-bootstrap-option.is-missing{border-color:var(--dm-catalog-stop)}'+
    '.dm-bootstrap-extra{display:grid;gap:5px}.dm-bootstrap-extra .dm-input{width:min(100%,42rem)}.dm-bootstrap-actions[hidden],.dm-bootstrap-actions button[hidden]{display:none!important}.dm-bootstrap-actions{display:flex;align-items:center;justify-content:flex-end;gap:12px;flex-wrap:wrap}.dm-bootstrap-count{margin-inline-end:auto;font-size:12px;opacity:.75;font-variant-numeric:tabular-nums}.dm-bootstrap-count.is-over{color:var(--dm-catalog-error);opacity:1}'+
    '@media(max-width:600px){.dm-bootstrap-mode{grid-template-columns:minmax(0,1fr)}.dm-bootstrap-actions{justify-content:flex-start}}'+
    '@media(prefers-reduced-motion:no-preference){.dm-bootstrap-custom:not([hidden]){animation:dm-feedback-in 1.48s var(--dm-motion-ease) both}.dm-bootstrap-option{transition:border-color 1.28s var(--dm-motion-ease),background-color 1.28s var(--dm-motion-ease),opacity 1.24s var(--dm-motion-ease)}}';
  css += '.dm-journal-privacy{margin:0 0 8px;padding:5px 8px;border-left:2px solid var(--dm-catalog-accent,#5cbab0)}.dm-journal-row-filters .cbi-button.active{border-color:var(--dm-catalog-accent,#5cbab0);background:color-mix(in srgb,var(--dm-catalog-accent,#5cbab0) 15%,transparent)}'+
    '@media(prefers-reduced-motion:no-preference){.dm-journal-privacy:not([hidden]){animation:dm-feedback-in 1.42s var(--dm-motion-ease) both}}';
  css += '.dm-journal-row-filters{display:flex;align-items:center;gap:7px;min-width:0;flex-wrap:wrap;margin:8px 0}.dm-journal-row-filters select{width:auto;min-width:0;max-width:min(100%,255px);flex:0 1 auto;border-radius:8px}.dm-journal-row-filters select.is-filtered{border-color:var(--dm-catalog-accent,#5cbab0)}.dm-journal-filter-count{font-variant-numeric:tabular-nums}'+
    '@media(max-width:480px){.dm-journal-row-filters select{flex:1 1 125px;max-width:100%}}';
  css += '.dm-journal-source strong{font-weight:650}.dm-journal-source small{display:block;color:var(--design-muted,inherit);font-size:11px;opacity:.85}.dm-journal-resolver summary{cursor:pointer;list-style:none;padding-inline-end:15px;position:relative}.dm-journal-resolver summary::-webkit-details-marker{display:none}.dm-journal-resolver summary::after{content:"";position:absolute;inset-inline-end:2px;inset-block-start:5px;width:5px;height:5px;border-right:1px solid currentColor;border-bottom:1px solid currentColor;transform:rotate(45deg);opacity:.75}.dm-journal-resolver[open] summary::after{transform:rotate(225deg)}.dm-journal-resolver summary:focus-visible,.dm-journal-row-filters select:focus-visible{outline:2px solid var(--dm-catalog-accent,#65aaff);outline-offset:2px}.dm-journal-source .dm-journal-resolver-id{padding:3px 0 0;font-family:monospace;overflow-wrap:anywhere}@media(prefers-reduced-motion:no-preference){.dm-journal-resolver summary::after,.dm-journal-row-filters select{transition:transform 1.24s var(--dm-motion-ease,ease),border-color 1.24s ease}.dm-journal-resolver[open] .dm-journal-resolver-id{animation:dm-feedback-in 1.36s var(--dm-motion-ease,ease) both}}';
  css += ".dm-journal-view{position:relative;min-width:0;container:dm-dns-journal / inline-size}.dm-journal-view [data-dm-journal-latest]{position:absolute;inset:auto 10px 10px auto;z-index:3;max-inline-size:calc(100% - 20px);white-space:normal;box-shadow:0 2px 10px #0005}.dm-journal [hidden]{display:none!important}.dm-journal-tabs,.dm-journal-toolbar,.dm-journal-filter{display:flex;align-items:center;flex-wrap:wrap;gap:7px;min-width:0}.dm-journal-tabs{margin-bottom:10px}.dm-journal-toolbar{margin-bottom:7px}.dm-journal-filter{flex:1 1 420px}.dm-journal-filter input.dm-input{flex:1 1 175px;width:auto;min-width:0;margin:0}.dm-journal-hint{margin:6px 0 10px}.dm-journal-scroll{max-height:min(56vh,490px);overflow:auto;border:1px solid var(--design-line,#77889955);border-radius:11px;scrollbar-gutter:stable;overflow-anchor:none}.dm-journal-table{border-collapse:separate;border-spacing:0;table-layout:fixed;width:100%;min-width:720px;margin:0;font:inherit;font-size:12px}.dm-journal-table :is(th,td){padding:8px 10px;overflow-wrap:anywhere;text-align:left;border:0;border-bottom:1px solid var(--design-line,#77889955);vertical-align:middle}.dm-journal-table thead th{position:sticky;z-index:1;top:0;background:var(--design-panel,var(--background-color-medium,#20252b));font-weight:650}.dm-journal-table tbody tr:last-child td{border-bottom:0}.dm-journal-queries th:nth-child(1),.dm-journal-events th:nth-child(1){width:82px}.dm-journal-queries th:nth-child(3){width:75px}.dm-journal-queries th:nth-child(4),.dm-journal-events th:nth-child(2){width:158px}.dm-journal-queries th:nth-child(5){width:23%}.dm-journal-queries th:nth-child(6){width:84px}.dm-journal-time,.dm-journal-ms,.dm-journal-count{font-variant-numeric:tabular-nums;white-space:nowrap}.dm-journal-name strong{font-weight:660}.dm-journal-name small{display:block;color:var(--design-muted,inherit);opacity:.83;font-size:11px}.dm-journal-count{margin-left:6px;padding:2px 6px;border-radius:20px;background:#8194a025;font-size:11px}.dm-journal-source.is-cache{color:var(--dm-catalog-accent,inherit)}.dm-journal-section th{background:#8194a018}.dm-journal-raw{margin-top:10px}.dm-journal .dm-journal-toolbar .cbi-button{transition:background-color 1.37s var(--dm-motion-ease,ease),border-color 1.37s ease,transform 1.34s ease}.dm-journal .cbi-button:active:not([aria-disabled=\"true\"]){transform:translateY(1px)}.dm-journal :is(.dm-journal-scroll,.cbi-button,input):focus-visible{outline:2px solid var(--dm-catalog-accent,#65aaff);outline-offset:2px}@media(prefers-reduced-motion:no-preference){.dm-journal-new td{animation:dm-journal-ripple 2.05s var(--dm-motion-ease) both}@keyframes dm-journal-ripple{from{background:color-mix(in srgb,var(--dm-catalog-accent,#65aaff) 19%,transparent)}to{background:transparent}}}@media(prefers-reduced-motion:reduce){.dm-journal .cbi-button{transition:none!important;transform:none!important}}";
  var journalCompactCss = ".dm-journal-scroll{max-height:58vh}.dm-journal-table,.dm-journal-table tbody{display:block;min-width:0}.dm-journal-table thead{position:absolute;width:1px;height:1px;overflow:hidden;clip-path:inset(50%)}.dm-journal-table tbody tr{display:grid;grid-template-columns:minmax(0,.82fr) minmax(0,.78fr) minmax(0,1.4fr);gap:4px 9px;border-bottom:1px solid var(--design-line,#77889955);padding:8px}.dm-journal-table tbody :is(td,th){border:0;padding:0;min-width:0}.dm-journal-table .dm-journal-name,.dm-journal-table .dm-journal-detail,.dm-journal-section th{grid-column:1/-1}.dm-journal-table .dm-journal-name{grid-row:1}.dm-journal-events .dm-journal-level{grid-column:2/-1}.dm-journal-queries .dm-journal-source{grid-column:span 2}.dm-journal-no-delay .dm-journal-source{grid-column:1/-1}.dm-journal-table td:before{content:attr(data-label);display:block;opacity:.72;font-size:10px}.dm-journal-table :is(.dm-journal-name,.dm-journal-detail) :is(strong,small){overflow-wrap:anywhere}.dm-journal-table .dm-journal-name:before{content:none}.dm-journal-table .dm-badge{max-width:100%;white-space:normal;overflow-wrap:anywhere}";
  css += "@media(max-width:720px){" + journalCompactCss + "}@container dm-dns-journal (max-width:760px){" + journalCompactCss + "}";
  css += ".dm-dashboard .dm-design-brand{gap:11px}.dm-dashboard .dm-design-brand-label{min-width:0}.dm-dashboard .dm-design-brand-mark{--dm-signal-ink:#107c61;--dm-signal-edge:#2caa96;--dm-signal-field:#e3faf0;--dm-signal-light:#156f8a;--dm-signal-violet:#7765dc;position:relative;display:grid;place-items:center;width:40px;height:40px;isolation:isolate;border-radius:13px;border:1px solid var(--dm-signal-edge);color:var(--dm-signal-ink);background:radial-gradient(ellipse at 27% 14%,#7ef4c95c,transparent 58%),radial-gradient(ellipse at 100% 100%,#a78eff55,transparent 60%),var(--dm-signal-field);box-shadow:inset 0 0 12px #58d7b326,0 3px 12px #40c0ae22}.dm-design-brand-mark .dm-brand-orbit,.dm-design-brand-mark .dm-brand-hub,.dm-design-brand-mark .dm-brand-ray{position:absolute;display:block;pointer-events:none}.dm-brand-orbit{inset:5px;border:1px solid currentColor;border-radius:50%;opacity:.62;transform:rotate(-30deg)}.dm-brand-orbit:after{content:\"\";position:absolute;inset:-1px;border-radius:50%;background:conic-gradient(from 25deg,transparent 0 54%,var(--dm-signal-violet) 72%,var(--dm-signal-light) 88%,#97ffea 96%,transparent 100%);mask:radial-gradient(farthest-side,transparent calc(100% - 1.6px),#000 calc(100% - 1.1px))}.dm-brand-orbit:before{content:\"\";position:absolute;z-index:1;top:3px;right:3px;width:4px;height:4px;border-radius:50%;background:#a6fff0;box-shadow:0 0 4px 1px var(--dm-signal-light)}.dm-brand-hub{z-index:2;width:6px;height:6px;border-radius:2px;transform:rotate(45deg);background:currentColor;box-shadow:0 0 6px var(--dm-signal-light)}.dm-brand-ray{width:9px;height:1px;left:50%;top:calc(50% - .5px);transform-origin:left center;background:linear-gradient(90deg,currentColor,transparent);transform:rotate(var(--dm-ray-angle))}.dm-brand-ray:after{content:\"\";position:absolute;right:-2px;top:-1px;width:3px;height:3px;border-radius:50%;background:currentColor}.dm-brand-ray-a{--dm-ray-angle:-93deg}.dm-brand-ray-b{--dm-ray-angle:27deg}.dm-brand-ray-c{--dm-ray-angle:147deg}.dm-dashboard .dm-design-brand-author{display:inline-block;margin-top:3px;color:#117358;font-size:10px;font-weight:650;letter-spacing:.015em;text-decoration:none}.dm-dashboard .dm-design-brand-author:is(:hover,:focus-visible){text-decoration:underline;text-underline-offset:2px}html[data-dm-palette=\"dark\"] .dm-dashboard .dm-design-brand-mark{--dm-signal-ink:#9affd1;--dm-signal-edge:#69d7bb;--dm-signal-field:#10252c;--dm-signal-light:#58d4ff;--dm-signal-violet:#b9a2ff;color:var(--dm-signal-ink);box-shadow:inset 0 0 12px #66f8d018,0 3px 14px #59ebcf28}html[data-dm-palette=\"dark\"] .dm-dashboard .dm-design-brand-author{color:#87dfc2}@media(prefers-reduced-motion:no-preference){.dm-brand-orbit{animation:dm-brand-orbit-in var(--dm-brand-period,9s) linear var(--dm-brand-delay,0ms) infinite}.dm-brand-hub{animation:dm-brand-heart var(--dm-brand-period,9s) ease-in-out var(--dm-brand-delay,0ms) infinite}.dm-design-brand-mark{transition:box-shadow 1.45s ease,transform 1.45s var(--dm-motion-ease,ease)}.dm-design-brand:hover .dm-design-brand-mark{transform:translateY(-1px);box-shadow:inset 0 0 12px #58d7b338,0 4px 16px #40c0ae45}}@keyframes dm-brand-orbit-in{0%{transform:rotate(-30deg);opacity:.62}50%{opacity:.94}100%{transform:rotate(330deg);opacity:.62}}@keyframes dm-brand-heart{0%,100%{transform:rotate(45deg) scale(1)}50%{transform:rotate(45deg) scale(1.1)}}";
  css += '.dm-dashboard #dm-overview .dm-overview-dns-status[data-dm-preview]:not([data-dm-startup-error]){padding:8px 0 12px;border:0;background:none;box-shadow:none}.dm-overview-dns-status[data-dm-preview]:not([data-dm-startup-error])>h3,[data-dm-startup-error] .dm-section-load-track{display:none}.dm-startup-note{margin:3px 0 0;font-size:12px;opacity:.82}.dm-startup .dm-section-load-track{margin-top:11px}.dm-dashboard:has(#dm-overview) #dm-header .dm-header-by{line-height:1.35}@media(max-width:560px){.dm-dashboard:has(#dm-overview) #dm-header .dm-header-by{min-block-size:2.7em}}@media(prefers-reduced-motion:no-preference){.dm-startup-ready{animation:dm-startup-reveal 1.28s var(--dm-motion-ease) both}}@keyframes dm-startup-reveal{from{opacity:.8}to{opacity:1}}';
  css += '.dm-dashboard #dm-log>.dm-flat-section,.dm-dashboard #dm-catalog>.dm-flat-section{padding:0;border:0;background:none;box-shadow:none;border-radius:0}.dm-dashboard .dm-flat-section>h3{display:none}';
  css += '@media(prefers-reduced-motion:no-preference){.dm-fold[open]>.dm-fold-content{animation:dm-fold-reveal 1.64s var(--dm-motion-ease) both}@keyframes dm-fold-reveal{from{opacity:.52;transform:translateY(-3px)}to{opacity:1;transform:none}}}@supports (interpolate-size:allow-keywords) and selector(details::details-content){@media(prefers-reduced-motion:no-preference){.dm-fold{interpolate-size:allow-keywords}.dm-fold::details-content{block-size:0;overflow:clip;opacity:0;transition:block-size 1.64s var(--dm-motion-ease),opacity 1.52s var(--dm-motion-ease),content-visibility 1.64s allow-discrete}.dm-fold[open]::details-content{block-size:auto;opacity:1}.dm-fold[open]>.dm-fold-content{animation:none}}}';
  css += '.dm-wrap .dm-catalog-filters{display:flex;flex-wrap:wrap;align-items:flex-end;gap:8px 12px;margin:9px 0 6px}.dm-wrap .dm-catalog-filters .dm-catalog-country{display:grid;min-width:0;gap:4px;margin:0}.dm-wrap .dm-catalog-filters select{width:100%;margin:0}.dm-wrap .dm-catalog-help{margin:0 0 9px}.dm-wrap .dm-catalog-tools{margin-top:12px}@media(max-width:550px){.dm-wrap .dm-catalog-filters{display:grid;grid-template-columns:repeat(2,minmax(0,1fr))}.dm-wrap .dm-catalog-filters>button{grid-column:1/-1;justify-self:start}.dm-wrap .dm-catalog-filters select{min-width:0}}';
  css += '.dm-catalog-country{display:flex;align-items:center;flex-wrap:wrap;gap:6px 10px;margin:9px 0 7px}.dm-catalog-country>label{font-size:12px;font-weight:650}.dm-catalog-country>select{min-width:min(100%,180px);max-width:100%;margin:0;transition:border-color 1.33s ease,background 1.33s ease}.dm-catalog-country>select:focus-visible{outline:2px solid var(--dm-catalog-accent);outline-offset:2px}@media(prefers-reduced-motion:reduce){.dm-catalog-country>select{transition:none}}';
  css += '.dm-crypt-status-tile{grid-template-columns:minmax(0,1fr);overflow-wrap:anywhere}.dm-crypt-status-tile>.dm-badge{box-sizing:border-box;max-width:100%;min-width:0;white-space:normal}.dm-crypt-status-tile>.dm-badge>.dm-dot{flex:none}';
  css += '.dm-crypt-summary{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,150px),1fr));gap:7px}.dm-crypt-status-tile,.dm-crypt-pool-info{display:grid;justify-items:start;gap:4px;padding:8px 10px;border:1px solid var(--design-line);border-radius:8px;min-width:0;background:color-mix(in srgb,var(--design-line) 18%,transparent)}.dm-crypt-status-new .dm-crypt-status-tile,.dm-crypt-status-new .dm-crypt-pool-info{animation:dm-dns53-enter 1.56s ease both}.dm-crypt-pool-info{margin-top:8px}.dm-crypt-pool-info>.dm-doh-list{width:100%}.dm-crypt-pool-info .dm-mini{margin:0}.dm-wrap .dm-profile-seg .dm-profile-count{display:inline-block;margin-left:5px;padding:1px 5px;border-radius:4px;font-size:10px;font-weight:650;white-space:nowrap;color:var(--dm-catalog-accent);background:rgba(95,154,224,.13)}.dm-wrap .dm-profile-seg>.cbi-button{transition:background 1.34s ease,border-color 1.34s ease,box-shadow 1.34s ease}@media(prefers-reduced-motion:reduce){.dm-crypt-status-new .dm-crypt-status-tile,.dm-crypt-status-new .dm-crypt-pool-info{animation:none}.dm-wrap .dm-profile-seg>.cbi-button{transition:none}}';
  css += '.dm-dns53-layout{display:grid;grid-template-columns:minmax(0,1fr) minmax(0,2fr);gap:10px}.dm-dns53-section{min-width:0;padding:10px;border:1px solid var(--design-line);border-radius:10px;background:color-mix(in srgb,var(--design-line) 22%,transparent)}.dm-dns53-section h4{margin:0 0 7px;font-size:12px}.dm-dns53-listener,.dm-dns53-route{padding:7px 8px;display:flex;align-items:center;gap:8px;min-width:0;border-radius:7px;transition:background 1.34s ease}.dm-dns53-new .dm-dns53-listener,.dm-dns53-new .dm-dns53-route{animation:dm-dns53-enter 1.56s ease both}.dm-dns53-listener:hover,.dm-dns53-route:hover{background:color-mix(in srgb,var(--dm-catalog-accent) 9%,transparent)}.dm-dns53-listener{justify-content:space-between;flex-wrap:wrap;overflow-wrap:anywhere}.dm-dns53-chips{display:flex;gap:4px}.dm-dns53-proto,.dm-dns53-targets code{border-radius:5px;padding:2px 6px;background:rgba(95,154,224,.13);color:var(--dm-catalog-accent);overflow-wrap:anywhere}.dm-dns53-route{display:grid;grid-template-columns:minmax(0,1fr) auto minmax(0,1.35fr)}.dm-dns53-route+.dm-dns53-route{border-top:1px solid var(--design-line)}.dm-dns53-scope,.dm-dns53-targets{display:grid;justify-items:start;gap:3px;min-width:0;overflow-wrap:anywhere}.dm-dns53-wire{color:var(--dm-catalog-accent);opacity:.75}.dm-dns53-note{margin:8px 0 0}@keyframes dm-dns53-enter{from{opacity:.6;transform:translateY(3px)}to{opacity:1;transform:none}}@media(max-width:720px){.dm-dns53-layout{grid-template-columns:minmax(0,1fr)}}@media(prefers-reduced-motion:reduce){.dm-dns53-listener,.dm-dns53-route{transition:none}.dm-dns53-new .dm-dns53-listener,.dm-dns53-new .dm-dns53-route{animation:none}}';
  css += '.dm-wrap .dm-profile-seg{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,max(144px,calc((100% - 16px) / 3))),1fr));gap:8px;margin:7px 0 0}.dm-wrap .dm-profile-seg>.dm-profile-tile{box-sizing:border-box;display:flex;flex-direction:column;align-items:flex-start;justify-content:flex-start;gap:4px;min-width:0;min-height:62px;margin:0;padding:10px 12px;text-align:left;white-space:normal;line-height:1.35;overflow-wrap:anywhere}.dm-profile-seg>.dm-profile-tile.active::before{display:none}.dm-profile-name{display:block;font-weight:750;hyphens:manual}.dm-profile-tile-desc{display:block;font-size:12px;font-weight:450;opacity:.9}.dm-profile-group-title{display:block;margin:11px 0 2px}.dm-profile-strict{display:flex;flex-wrap:wrap;align-items:center;justify-content:space-between;gap:6px 12px;padding:8px 0}.dm-profile-strict p{margin:0}.dm-profile-active+.dm-seg{margin-top:9px}.dm-profile-tile-meta{display:flex;flex-wrap:wrap;gap:4px 8px;align-items:center;margin-top:auto;padding-top:3px;font-size:10.5px;font-weight:650}.dm-profile-current-mark,.dm-profile-draft-mark{padding:1px 5px;border-radius:4px;color:inherit;background:color-mix(in srgb,currentColor 12%,transparent)}.dm-profile-seg>.dm-policy-draft{border-color:var(--dm-ui-focus,var(--dm-catalog-accent))!important;box-shadow:inset 0 0 0 1px color-mix(in srgb,var(--dm-ui-focus,var(--dm-catalog-accent)) 32%,transparent)}.dm-profile-lead,.dm-profile-regional-head{display:flex;flex-wrap:wrap;justify-content:space-between;align-items:baseline;gap:6px 12px}.dm-profile-lead p,.dm-profile-regional-head p{margin:0}.dm-wrap .dm-profile-auto{align-items:center;margin:10px 0;padding:12px 14px;border:1px solid var(--design-line);border-radius:10px}.dm-wrap .dm-profile-auto p{margin:4px 0 0}.dm-profile-active{display:flex;align-items:center;gap:7px;flex-wrap:wrap;font-size:11.5px}.dm-profile-actions{padding-top:9px;border-top:1px solid var(--design-line)}.dm-policy-pending{color:var(--dm-catalog-accent);margin:0}.dm-profile-catalog-note{margin:7px 0 0}.dm-profile-recovery{margin-top:9px}.dm-profile-dnscrypt-options{margin:11px 0 0}.dm-profile-dnscrypt-options>summary{display:flex;align-items:baseline;gap:6px;flex-wrap:wrap}.dm-profile-dnscrypt-options>summary:before{margin-right:2px}.dm-profile-dnscrypt-options .dm-strategy-options{margin:0 0 8px}.dm-profile-region p{margin:6px 0;line-height:1.55}.dm-profile-region .dm-seg{margin:9px 0}.dm-profile-regional-route{padding:8px 10px;border-left:3px solid var(--design-line);overflow-wrap:anywhere}.dm-profile-regional-route[data-dm-cleartext]{border-left-color:var(--dm-warn-ink,#ab783c)}.dm-profile-danger{display:flex;gap:8px 14px;flex-wrap:wrap;justify-content:space-between;align-items:center}.dm-profile-danger p,.dm-uninstall-card p{margin:0}'+
    '@media(max-width:410px){.dm-wrap .dm-profile-seg{grid-template-columns:repeat(2,minmax(0,1fr));gap:6px}.dm-wrap .dm-profile-seg>.dm-profile-tile{padding:9px}.dm-profile-tile-meta{font-size:10px}.dm-wrap .dm-profile-seg>.dm-profile-tile:last-child{grid-column:span 2;min-height:60px}}@media(max-width:340px){.dm-wrap .dm-profile-seg{grid-template-columns:minmax(0,1fr)}.dm-wrap .dm-profile-seg>.dm-profile-tile:last-child{grid-column:auto}}@media(prefers-reduced-motion:no-preference){.dm-policy-pending{animation:dm-feedback-in 1.58s var(--dm-motion-ease) both}}';
  // Keep the Manager's surfaces and controls on one palette, including LuCI's off-root modal.
  // Use the full background property: LuCI Bootstrap sets a gradient image over the background color.
  css += 'html[data-dm-palette]{--dm-ui-bg:#f6f7f8;--dm-ui-text:#202831;--dm-ui-control:#eef1f4;--dm-ui-border:#aab4be;--dm-ui-action:#075eb1;--dm-ui-action-ink:#fff;--dm-ui-danger:#fff1f3;--dm-ui-danger-ink:#882238;--dm-ui-danger-edge:#b87280;--dm-ui-danger-hover:#f9dce2;--dm-ui-selected:#d9ecdf;--dm-ui-selected-ink:#17452a;--dm-ui-focus:#0765bd;--dm-status-ok-bg:#e2f2e7;--dm-status-ok-ink:#1c5930;--dm-status-bad-bg:#fbe7eb;--dm-status-bad-ink:#84243a;--dm-status-warn-bg:#fff1d2;--dm-status-warn-ink:#654406;--dm-status-off-bg:#e5f1fc;--dm-status-off-ink:#1b527e;--dm-status-muted-bg:#e9edf1;--dm-status-muted-ink:#465366}'+
    'html[data-dm-palette="dark"]{--dm-ui-bg:#101318;--dm-ui-text:#edf0f5;--dm-ui-control:#2b3441;--dm-ui-border:#586676;--dm-ui-action:#91c8ff;--dm-ui-action-ink:#102740;--dm-ui-danger:#442532;--dm-ui-danger-ink:#ffd0da;--dm-ui-danger-edge:#ac687e;--dm-ui-danger-hover:#592d3e;--dm-ui-selected:#234835;--dm-ui-selected-ink:#d0f9dc;--dm-ui-focus:#8bc5ff;--dm-status-ok-bg:#1d392d;--dm-status-ok-ink:#99e5b7;--dm-status-bad-bg:#452833;--dm-status-bad-ink:#ffbccc;--dm-status-warn-bg:#42351e;--dm-status-warn-ink:#ffd58a;--dm-status-off-bg:#20384d;--dm-status-off-ink:#acd9ff;--dm-status-muted-bg:#2a3440;--dm-status-muted-ink:#c2cedb}'+
    'html[data-dm-palette] .dm-wrap.dm-dashboard{background:var(--dm-ui-bg);color:var(--dm-ui-text)}'+
    'html[data-dm-palette] .dm-wrap.dm-dashboard .dm-card>h3{background:transparent!important;color:var(--dm-ui-text)!important}'+
    'html[data-dm-palette] :is(.dm-wrap.dm-dashboard,#modal_overlay>.modal.dm-animated-dialog) .cbi-button{--dm-btn-bg:var(--dm-ui-control);--dm-btn-ink:var(--dm-ui-text);background:var(--dm-btn-bg)!important;color:var(--dm-btn-ink)!important;text-shadow:none!important;border-color:var(--dm-ui-border);text-transform:none}'+
    'html[data-dm-palette] :is(.dm-wrap.dm-dashboard,#modal_overlay>.modal.dm-animated-dialog) :is(.cbi-button-action,.cbi-button-apply,.cbi-button-save){--dm-btn-bg:var(--dm-ui-action);--dm-btn-ink:var(--dm-ui-action-ink)}'+
    'html[data-dm-palette] :is(.dm-wrap.dm-dashboard,#modal_overlay>.modal.dm-animated-dialog) .cbi-button:is(.cbi-button-negative,.cbi-button-remove,.cbi-button-reset){--dm-btn-bg:var(--dm-ui-danger);--dm-btn-ink:var(--dm-ui-danger-ink);border-color:var(--dm-ui-danger-edge)!important}'+
    'html[data-dm-palette] :is(.dm-wrap.dm-dashboard,#modal_overlay>.modal.dm-animated-dialog) .cbi-button:is(.cbi-button-negative,.cbi-button-remove,.cbi-button-reset):hover:not(:disabled){--dm-btn-bg:var(--dm-ui-danger-hover)}'+
    'html[data-dm-palette] :is(.dm-wrap.dm-dashboard,#modal_overlay>.modal.dm-animated-dialog) .cbi-button:is(.cbi-button-negative,.cbi-button-remove,.cbi-button-reset):disabled{opacity:.76}'+
    'html[data-dm-palette] .dm-wrap.dm-dashboard .cbi-button:is(.active,[aria-pressed="true"]):not(.cbi-button-negative,.cbi-button-remove,.cbi-button-reset){--dm-btn-bg:var(--dm-ui-selected);--dm-btn-ink:var(--dm-ui-selected-ink)}'+
    'html[data-dm-palette] :is(.dm-wrap.dm-dashboard,#modal_overlay>.modal.dm-animated-dialog) .cbi-button:focus-visible{outline:2px solid var(--dm-ui-focus);outline-offset:2px}'+
    'html[data-dm-palette] :is(.dm-wrap.dm-dashboard,#modal_overlay>.modal.dm-animated-dialog) .dm-badge.dm-ok{background:var(--dm-status-ok-bg);color:var(--dm-status-ok-ink);opacity:1}'+
    'html[data-dm-palette] :is(.dm-wrap.dm-dashboard,#modal_overlay>.modal.dm-animated-dialog) .dm-badge.dm-bad{background:var(--dm-status-bad-bg);color:var(--dm-status-bad-ink);opacity:1}'+
    'html[data-dm-palette] :is(.dm-wrap.dm-dashboard,#modal_overlay>.modal.dm-animated-dialog) .dm-badge.dm-warn{background:var(--dm-status-warn-bg);color:var(--dm-status-warn-ink);opacity:1}'+
    'html[data-dm-palette] :is(.dm-wrap.dm-dashboard,#modal_overlay>.modal.dm-animated-dialog) .dm-badge.dm-off,html[data-dm-palette] :is(.dm-wrap.dm-dashboard,#modal_overlay>.modal.dm-animated-dialog) .dm-badge.dm-info{background:var(--dm-status-off-bg);color:var(--dm-status-off-ink);opacity:1}'+
    'html[data-dm-palette] :is(.dm-wrap.dm-dashboard,#modal_overlay>.modal.dm-animated-dialog) .dm-badge.dm-muted{background:var(--dm-status-muted-bg);color:var(--dm-status-muted-ink);opacity:1}'+
    'html[data-dm-palette] :is(.dm-wrap.dm-dashboard,#modal_overlay>.modal.dm-animated-dialog) .dm-badge .dm-dot{background:currentColor}'+
    'html[data-dm-palette] #modal_overlay>.modal.dm-animated-dialog{background:var(--dm-ui-bg)!important;color:var(--dm-ui-text)!important}';
  // Argon and Material put their sidebar above the application navigation.
  // Match their actual assets and shell, only while DNS Manager is mounted.
  var nestedShell='html:is([data-argon-mode],:has(head>link[rel="stylesheet"]:is([href*="/argon/css/"],[href*="/material/"]))) .main:has(>.main-left#mainmenu):has(>.main-right>#maincontent .dm-dashboard)';
  css+=nestedShell+'>.main-left#mainmenu,'+nestedShell+'>.main-right>header,'+nestedShell+'>.main-right>.darkMask{display:none!important}';
  root.appendChild(E('style',{},css));
}

function rootAlive(root){return !!root&&!!document&&!!document.documentElement&&document.documentElement.contains(root);}
function globalUpdateNotice(msg,type){state.updateNotice=msg?{text:String(msg),type:type||'info'}:null;}
function renderHeader(root,st){
  var notice=arguments[2];
  // A lightweight watchdog or catalog response cannot unlock cached controls.
  if(arguments.length<3&&(state.statusFromCache||state.statusError))return;
  var e=root.querySelector('#dm-header');if(!e)return;e.innerHTML='';
  var fullAt=Number(st.last_full_test||0),watchdogAt=Number(st.watchdog_last_check||0);
  var useWatchdog=watchdogAt>0&&watchdogAt>=fullAt;
  var lastTest=dateText(useWatchdog?st.watchdog_last_check:st.last_full_test);
  var scope=String(useWatchdog?st.watchdog_last_category:(st.last_full_test_scope||'all'));
  var scopeNames={all:'весь каталог',bypass:'Обход геоблока',clean:'Без фильтрации',security:'Защита от угроз',privacy:'Конфиденциальность',adblock:'Блокировка рекламы',family:'Семейная фильтрация',gaming:'Игры',regional:'Региональный DNS',custom:'Пользовательский DNS',mixed:'Несколько категорий',unknown:'DNS'};
  var scopeLabel=scopeNames[scope]||scope;
  var dnscryptCheck=useWatchdog&&scope==='dnscrypt';
  var testKind=useWatchdog?(dnscryptCheck?'Автопроверка DNSCrypt':'Автопроверка слотов'):(scope==='all'?'Проверка всего каталога':'Проверка категории');
  var dnscryptResult=st.watchdog_dnscrypt_status==='OK'?' · отвечает':st.watchdog_dnscrypt_status==='FAIL'?' · нет ответа':' · нет данных';
  var testText=lastTest==='—'?'Проверка DNS: не выполнялась':testKind+': '+lastTest+(dnscryptCheck?dnscryptResult:(scope==='all'&&!useWatchdog?'':' · '+scopeLabel));
  var items=[];
  var loading=notice==='Загружаю данные…'||notice==='Обновляю данные…';
  if(notice!=='Загружаю данные…'&&((root.__dmRoute||'dashboard')==='dashboard'||(notice&&!loading)))items.push(E('span',{'class':'dm-header-by'+(loading?' dm-pending':''),'role':loading?'status':null},notice||'· '+testText));
  if(state.nativeCatalogNotice)items.push(E('span',{'class':'dm-header-by'+(state.nativeCatalogNotice==='running'?' dm-pending':''),'role':'status'},state.nativeCatalogNotice==='running'?'Загружается каталог DNSCrypt…':'Не удалось загрузить каталог DNSCrypt; используется сохранённый набор.'));
  if(!items.length)return;
  e.appendChild(E('div',{'class':'dm-header'},items));
}
function setActiveTab(root,name){
  var groups={
    dashboard:['overview','test-inline'],
    doh:['doh','profiles'],
    slots:['slots'],
    devices:['devices'],
    network:['network'],
    time:['time'],
    catalog:['catalog'],
    log:['log']
  };
  var nextTab=groups[name]?name:'dashboard';
  if(state.activeTab!==nextTab)state.lastAction=null;
  state.activeTab=nextTab;
  ['overview','doh','slots','devices','profiles','network','time','job','catalog','log','test-inline'].forEach(function(id){
    var panel=root.querySelector('#dm-'+id);
    if(panel) panel.style.display='none';
  });
  (groups[state.activeTab]||groups.dashboard).forEach(function(id){
    var panel=root.querySelector('#dm-'+id);
    if(panel) panel.style.display='block';
  });
  if(state.activeTab==='catalog'&&!window.dmCatalog&&!state.catalogLoading)loadCatalog(root);
  if(state.activeTab==='log'&&!state.logLoading&&(!state.logLoaded||(state.logTab!=='events'&&(state.queryLogView||'default')!==journalLogView())))showLog(root);
}
function currentRoute(){
  var p=String((window.location&&window.location.pathname)||'');
  var m=p.match(/\/admin\/services\/dns-manager\/([^/?#]+)/);
  return m&&m[1]?m[1]:'dashboard';
}
function checkKey(id,d){
  if(id)return String(id);
  if(d&&d.index!==undefined&&d.index!==null)return 'system:'+String(d.index);
  return 'system:'+(d&&d.port?String(d.port):(d&&d.url?String(d.url):'unknown'));
}
function checkInfo(id,d){
  var key=checkKey(id,d);
  var x=state.checking&&state.checking[key];
  if(x&&String(x.status||'').toUpperCase()==='RUNNING')return {status:'RUNNING',ping:''};
  var r={status:d&&d.status?d.status:'',ping:d&&d.ping?d.ping:''};
  return r;
}
function resolverAvailable(ci){
  return String(ci&&ci.status||'').toUpperCase()==='OK';
}
function componentItem(title,statusNode,details){
  return E('div',{'class':'dm-component-item'},[
    E('div',{'class':'dm-component-head'},[
      E('span',{'class':'dm-component-title'},title),
      statusNode
    ]),
    details?E('div',{'class':'dm-component-details'},details):E('span',{})
  ]);
}
function forceComponentItem(st){
  if(st.dnscrypt_engine==='dnscrypt-proxy2'){
    var dnscryptForce=Number(st.dnscrypt_forced_dns)===1;
    var steerActive=Number(st.steer_dns_active)===1;
    if(st.force_owner==='external'||yes(st.force_external))return componentItem('Принудительный DNS для устройств',badge('dm-warn','внешний перехват'));
    return componentItem('Принудительный DNS для устройств',badge(dnscryptForce?'dm-ok':steerActive?'dm-off':'dm-muted',dnscryptForce?'DNS Manager':steerActive?'перехват Steer':'выключен'));
  }
  st=st||{};
  var busy=!!state.busy;
  var display=forceDisplay(st);
  return componentItem('Принудительный DNS для устройств',
    badge(busy?'dm-warn':display.kind,busy?'изменение':display.text)
  );
}
function forceDisplay(st){
  st=st||{};
  if(yes(st.force_both))return {kind:'dm-warn',text:'DNS Manager и внешний перехват'};
  if(st.force_owner==='external')return {kind:'dm-warn',text:'внешний перехват'};
  if(st.force_owner==='steer')return {kind:'dm-off',text:'перехват Steer'};
  if(st.force_owner==='manager'||st.force_status==='manager')return {kind:'dm-ok',text:'DNS Manager'};
  if(st.force_status==='other')return {kind:'dm-warn',text:'другой перехват'};
  return {kind:'dm-off',text:'выключен'};
}
function forceSettingNotice(enabled,r){
  if(enabled){
    if(r.force_owner==='external'||yes(r.force_external))return 'Настройка сохранена. Обнаружен внешний перехват DNS; его источник и влияние на DNS Manager нужно проверить.';
    if(r.force_owner==='steer'||r.force_status==='steer')return 'Настройка сохранена. DNS-запросы перехватывает Steer.';
    if(r.force_status==='manager')return 'Принудительный DNS включён.';
    return 'Настройка сохранена, но перехват DNS не обнаружен. Проверьте службу DNS и правила сети.';
  }
  if(r.force_owner==='steer')return 'Настройка DNS Manager выключена; перехват Steer продолжает работать.';
  if(r.force_owner==='external'||yes(r.force_external))return 'Настройка DNS Manager выключена; внешний перехват может продолжать работать.';
  return 'Настройка принудительного DNS Manager выключена.';
}
function dnscryptAutoCheckBadge(st){
  var status=st.watchdog_last_category==='dnscrypt'?String(st.watchdog_dnscrypt_status||''):'';
  var label=status==='OK'?'отвечает':status==='FAIL'?'нет ответа':'нет данных';
  return badge(status==='OK'?'dm-ok':status==='FAIL'?'dm-bad':'dm-muted',label);
}
function dnscryptAutoCheckNode(st){
  return E('span',{'data-dm-dnscrypt-check':'1'},[dnscryptAutoCheckBadge(st)]);
}
function watchdogComponentItem(st,wd,wdDetails){
  return componentItem(st.dnscrypt_engine==='dnscrypt-proxy2'?'Автопроверка DNSCrypt':'Проверка DNS',
    wd,
    E('div',{'class':'dm-component-details'},wdDetails)
  );
}
function watchdogReplacementComponentItem(wd,wdDetails){
  return componentItem('Автозамена DNS',
    wd,
    E('div',{'class':'dm-component-details'},wdDetails)
  );
}

function systemReading(value){
  if(value===undefined||value===null||value==='')return null;
  var n=Number(value);
  return isFinite(n)&&n>=0?n:null;
}
function systemReadings(st){
  var cpu=systemReading(state.runtimeCpuLoad);
  if(!state.runtimeSampled&&cpu===null&&st.load1!=null)cpu=systemReading(loadPercent(st.load1,st.cpu_count));
  var total=systemReading(state.runtimeMemoryTotal)||(!state.runtimeSampled?systemReading(st.memory_total_kb):null);
  var avail=systemReading(state.runtimeMemoryAvailable);
  if(!state.runtimeSampled&&avail===null)avail=systemReading(st.memory_available_kb);
  var mp=total>0&&avail!==null?memoryPercent(total,avail):null;
  return [
    {key:'cpu',label:'Нагрузка ЦП',pct:cpu===null?null:Math.min(100,Math.round(cpu)),value:cpu===null?'—':Math.min(100,Math.round(cpu))+'%'},
    {key:'ram',label:'ОЗУ',pct:mp,value:mp===null?'—':memory(total,avail)}
  ];
}
function systemMeter(item){
  return E('div',{'class':'dm-system-meter','data-dm-meter':item.key},[
    E('div',{'class':'dm-system-meter-head'},[E('span',{},item.label),E('strong',{},item.value)]),
    E('div',{'class':'dm-system-meter-track','aria-hidden':'true'},[E('i',{'style':'width:'+(item.pct||0)+'%'})])
  ]);
}
function animateReading(node){
  if(!node||typeof node.animate!=='function'||dnsMotionReduced())return;
  if(node.__dmReadingAnimation)node.__dmReadingAnimation.cancel();
  // Opacity only: avoid layout changes and never delay revealing a fresh value.
  node.__dmReadingAnimation=node.animate([{opacity:.72},{opacity:1}],{
    duration:1600,easing:'cubic-bezier(.30,.28,.36,1)'
  });
}
function systemText(node,value,animate){
  if(!node||node.textContent===value)return;
  var previous=node.textContent;
  node.textContent=value;
  if(animate&&previous)animateReading(node);
}
function internetStatusBadge(){
  return E('span',{'class':'dm-badge','title':'Автопроверка по IP с роутера, не проверка сайтов или DNS'},[
    E('span',{'class':'dm-dot','aria-hidden':'true'}),E('span',{'class':'dm-internet-reading'})
  ]);
}
function renderInternetStatus(root){
  var badgeNode=root.querySelector('#dm-runtime-internet .dm-badge');
  if(!badgeNode)return;
  var check=state.internetCheck, live=check&&!check.error&&check.reachable;
  var kind=live?'dm-ok':check&&!check.error?'dm-warn':'dm-muted';
  var cls='dm-badge '+kind;
  if(badgeNode.className!==cls)badgeNode.className=cls;
  if(state.internetPollBusy)badgeNode.setAttribute('aria-busy','true');
  else badgeNode.removeAttribute('aria-busy');
  var label=badgeNode.querySelector('.dm-internet-reading');
  var sample=live?/^(<?)([0-9]+(?:[.][0-9]+)?)$/.exec(String(check.latency==null?'':check.latency)):null;
  var value=sample?Number(sample[2]):NaN;
  var latency=isFinite(value)?' · '+sample[1]+Number(value.toFixed(1))+' мс':'';
  var text=check==null?(state.internetPollBusy?'Проверяю…':'Нет данных'):check.error?'Не удалось проверить':live?'Связь есть'+latency:'Связь не подтверждена';
  systemText(label,text,true);
}
function systemNetworkBadge(key,st){
  var value=st[key],v6=key==='ipv6';
  return value==='yes'?badge('dm-ok',v6?'маршрут есть':'есть'):
    badge('dm-off',value==='no'?(v6?'нет маршрута по умолчанию':'нет'):'нет данных');
}
function systemDetails(panel,st){
  ['model','openwrt','arch','target','lan'].forEach(function(key){
    systemText(panel.querySelector('[data-dm-system="'+key+'"]'),shortVal(st[key]));
  });
  ['ipv4','ipv6'].forEach(function(key){
    var node=panel.querySelector('#dm-runtime-'+key);
    if(!node||node.__dmSystemStatus===st[key])return;
    node.__dmSystemStatus=st[key];
    node.replaceChildren(systemNetworkBadge(key,st));animateReading(node.firstElementChild);
  });
}
function buildSystemCard(st){
  st=st||{};
  function detail(key){return E('span',{'data-dm-system':key},shortVal(st[key]));}
  var up=state.runtimeUptimeAt?state.runtimeUptimeBase+Math.max(0,Math.floor((Date.now()-state.runtimeUptimeAt)/1000)):st.uptime;
  var panel=E('div',{'class':'dm-card dm-system-card','id':'dm-system-card'},[
    E('h3',{},'Система'),
    E('div',{'class':'dm-system-layout'},[
      E('div',{'class':'dm-system-rows'},[
        E('div',{'class':'dm-system-internet'},[row('Интернет',E('span',{'id':'dm-runtime-internet'},internetStatusBadge()))]),
        row('Модель',detail('model')),
        row('OpenWrt',detail('openwrt')),
        row('Архитектура',detail('arch')),
        row('Платформа',detail('target')),
        row('Время работы',E('span',{'id':'dm-runtime-uptime','class':'dm-uptime'},uptime(up))),
        row('IPv4',E('span',{'id':'dm-runtime-ipv4'},systemNetworkBadge('ipv4',st))),
        row('IPv6',E('span',{'id':'dm-runtime-ipv6'},systemNetworkBadge('ipv6',st))),
        row('LAN',detail('lan'))
      ]),
      E('div',{'class':'dm-system-meters'},systemReadings(st).map(systemMeter))
    ])
  ]);
  ['ipv4','ipv6'].forEach(function(key){panel.querySelector('#dm-runtime-'+key).__dmSystemStatus=st[key];});
  renderInternetStatus(panel);
  return panel;
}
function renderSystemCard(root,st){
  if(!rootAlive(root))return;
  var old=root.querySelector('#dm-system-card');
  if(!old)return;
  systemReadings(st||window.dmState||{}).forEach(function(item){
    var node=old.querySelector('[data-dm-meter="'+item.key+'"]');
    if(!node)return;
    var label=node.querySelector('.dm-system-meter-head strong'), bar=node.querySelector('.dm-system-meter-track i');
    var width=(item.pct||0)+'%';
    systemText(label,item.value,true);
    if(bar.style.width!==width)bar.style.width=width;
  });
  tickLocalUptime(root);
}
/* The saved slot configuration is authoritative for selected DNS. Live https-dns-proxy
 * instances are supplementary: port/name detection can fail on a partially migrated
 * router, but that must not hide a DNS already assigned to a slot. */
function dnscryptServerName(st,id){return String((st.dnscrypt_server_names||{})[id]||id);}
function displayDnsRows(st){
  if(st&&st.dnscrypt_engine==='dnsproxy')return (st.dnsproxy_servers||[]).map(function(url){return {name:dnsproxyLabel(url),running:Number(st.dnsproxy_running)===1};});
  if(st.dnscrypt_engine==='dnscrypt-proxy2'&&Number(st.dnscrypt_auto_catalog)===1)return [];
  st=st||{};
  if(st.dnscrypt_engine==='dnscrypt-proxy2')return (Array.isArray(st.dnscrypt_servers)?st.dnscrypt_servers:[]).map(function(id){return {id:String(id),name:dnscryptServerName(st,id),slot:'',running:Number(st.dnscrypt_running)===1};});
  var slots=Array.isArray(st.slots)?st.slots:[];
  var instances=Array.isArray(st.doh_instances)?st.doh_instances:[];
  var rows=[];
  slots.forEach(function(slot){
    if(!slot||!String(slot.id||''))return;
    var slotKey=String(slot.slot||'');
    var id=String(slot.id);
    var instance=null;
    instances.some(function(candidate){
      if(!candidate)return false;
      var sameSlot=!!(slotKey&&String(candidate.slot||'')===slotKey);
      var sameId=String(candidate.id||'')===id;
      var samePort=!!(slot.port&&candidate.port&&String(slot.port)===String(candidate.port));
      if(sameSlot||sameId||samePort){instance=candidate;return true;}
      return false;
    });
    var ci=checkInfo(id,slot);
    var name=String(slot.name||'').trim();
    if(!name||name==='Не задан')name=String(instance&&instance.name||'').trim()||id;
    rows.push({
      slot:slotKey,
      id:id,
      name:name,
      port:String(slot.port||(instance&&instance.port)||''),
      url:String((instance&&instance.url)||''),
      status:String(ci.status||slot.status||(instance&&instance.status)||''),
      ping:String(ci.ping||slot.ping||(instance&&instance.ping)||''),
      last_check:String(slot.last_check||(instance&&instance.last_check)||''),
      running:instance?instance.running:0
    });
  });
  instances.forEach(function(instance){
    if(!instance)return;
    var represented=rows.some(function(row){
      return !!((instance.slot&&row.slot&&String(instance.slot)===row.slot)||
        (instance.id&&row.id&&String(instance.id)===row.id)||
        (instance.port&&row.port&&String(instance.port)===row.port));
    });
    if(represented)return;
    var ci=checkInfo(instance.id,instance);
    rows.push({
      slot:'',
      id:String(instance.id||''),
      index:instance.index,
      name:String((instance.name&&instance.name!=='Пользовательский DNS'&&instance.name)||instance.url||instance.name||'Пользовательский DNS'),
      port:String(instance.port||''),
      url:String(instance.url||''),
      status:String(ci.status||instance.status||''),
      ping:String(ci.ping||instance.ping||''),
      last_check:String(instance.last_check||''),
      running:instance.running
    });
  });
  return rows;
}

function flowLocalAddress(addr){
  return /^(127\.|::ffff:127\.|::1$|0:0:0:0:0:0:0:1$)/i.test(addr);
}
// Host hints are local and best-effort. The observed client IP is never replaced.
function clientAddressKey(addr){
  var value=String(addr||'').toLowerCase();
  if(/^(?:[0-9]{1,3}\.){3}[0-9]{1,3}$/.test(value)){
    var octets=value.split('.').map(Number);
    return octets.every(function(x){return x<=255;})?octets.join('.'):'';
  }
  // The log does not include a zone for link-local addresses. Do not guess its interface.
  if(!/^[a-f0-9:.]+$/.test(value)||value.indexOf(':')<0||typeof URL==='undefined')return '';
  try{
    value=new URL('http://['+value+']/').hostname.slice(1,-1);
    return /^fe[89ab][0-9a-f]:/i.test(value)?'':value;
  }catch(e){return '';}
}
function clientHintsIndex(raw,previous,changed){
  var index=Object.create(null), claims=Object.create(null);
  var devices=raw&&raw.ok===true&&Array.isArray(raw.devices)?raw.devices:[];
  devices.forEach(function(hint){
    var mac=String(hint&&hint.mac||'').toLowerCase();
    if(!/^([0-9a-f]{2}:){5}[0-9a-f]{2}$/.test(mac)||!Array.isArray(hint.observed_ips))return;
    var ips=hint.observed_ips;
    var name=String(hint.name||'').trim();
    if(/^[*]$|[\x00-\x1f\x7f]/.test(name)||clientAddressKey(name))name='';
    ips.forEach(function(addr){
      var key=clientAddressKey(addr);if(!key||flowLocalAddress(key))return;
      if(claims[key]&&claims[key]!==mac.toLowerCase())changed[key]=true;
      claims[key]=mac.toLowerCase();
      if(previous[key]&&previous[key]!==claims[key])changed[key]=true;
      previous[key]=claims[key];
      if(name&&!changed[key])index[key]=name.slice(0,100);
      else if(changed[key])delete index[key];
    });
  });
  return index;
}
function currentClientName(addr){
  var cache=state.localClientHints;
  return cache&&Date.now()-cache.at<45000?cache.names[clientAddressKey(addr)]||'':'';
}
function refreshLocalClientHints(){
  if(typeof callLanDevices!=='function')return null;
  var now=Date.now();
  if(state.localClientHintsPending)return state.localClientHintsPending;
  if(state.localClientHintsChecked!=null&&now-state.localClientHintsChecked<30000)return null;
  state.localClientHintsChecked=now;
  var previous=state.localClientOwners||(state.localClientOwners=Object.create(null));
  var changed=state.localClientReused||(state.localClientReused=Object.create(null));
  state.localClientHintsPending=Promise.resolve().then(function(){return callLanDevices();}).then(function(raw){
    state.localClientHints={at:Date.now(),names:clientHintsIndex(raw,previous,changed)};
    return true;
  },function(){state.localClientHints=null;return true;}).finally(function(){state.localClientHintsPending=null;});
  return state.localClientHintsPending;
}
function flowDnsmasqLine(line){
  var m=line.match(/\b(dnsmasq(?:\[\d+\])?):\s+(?:(?:(UDP|TCP)\s+)?(-?\d+)\s+(\S+\/\d+)\s+)?(?:(query\[([^\]]+)\])|(forwarded|cached(?:-stale)?|reply|config))\s+(\S+)\s+(from|to|is)\s+(\S+)/);
  if(!m)return null;
  var key=m[3]&&m[3]!=='0'&&m[3][0]!=='-'&&m[1].indexOf('[')>=0?m[1]+' '+(m[2]?m[2]+' ':'')+m[3]+' '+m[4]:'';
  var time=(line.slice(0,m.index).match(/\b(\d\d:\d\d:\d\d)\b/)||[])[1]||'';
  return {key:key,kind:m[5]?'query':m[7],type:m[6],name:m[8],verb:m[9],value:m[10],time:time};
}
function flowTimeKey(line){
  var iso=/^\[?(\d{4}-\d\d-\d\d)[T ](\d\d:\d\d:\d\d)/.exec(line);
  if(iso)return iso[1]+' '+iso[2];
  var sys=/^\w{3}\s+(\w{3})\s+(\d\d?)\s+(\d\d:\d\d:\d\d)\s+(\d{4})\b/.exec(line);
  if(!sys)return '';
  var month='Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec'.split(' ').indexOf(sys[1])+1;
  return month?sys[4]+'-'+('0'+month).slice(-2)+'-'+('0'+sys[2]).slice(-2)+' '+sys[3]:'';
}
function mergeDnsFlowEvents(lan,resolver){
  // Router timestamps order independent observations, never pair them.
  return lan.concat(resolver).sort(function(a,b){
    return a.order===b.order?0:a.order>b.order?-1:1;
  });
}
function defaultDnsFlowEvent(events){
  // Do not let a newer resolver entry without a client replace the last
  // observed device. History still keeps both sources in timestamp order.
  return events.find(function(event){return event.origin==='dnsmasq'&&event.client;})||events[0];
}
function flowLogEvent(engine,line){
  if(engine==='dnscrypt'){
    // Legacy TSV has no reliable cache flag. The backend adds it for native LTSV.
    // In particular, "-" or a 0 ms duration alone does not establish a cache hit.
    var f=line.split('\t');
    if(f.length<5||!/^\[\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\]$/.test(f[0])||!f[2]||!f[3]||!f[4])return null;
    var server=(f[6]||'').replace(/^"(.*)"$/,'$1');
    var sender=f[1].replace(/^"(.*)"$/,'$1'), localSender=flowLocalAddress(sender)?sender:'';
    var cached=f[7]==='cached:1';
    var named=!cached&&server&&server!=='-'&&!/^(SYNTH|CLOAK|PARSE_ERROR|DROP|REJECT|NOT_READY)$/.test(f[4]);
    return {key:line,origin:'dnscrypt',order:flowTimeKey(line),cryptCached:cached,name:f[2].replace(/^"(.*)"$/,'$1'),type:f[3],source:cached?'Ответ из кэша DNSCrypt':'DNSCrypt · '+flowCryptLabel(f[4]),code:f[4],
      time:f[0].slice(12,20),client:localSender?'':sender,localSender:localSender,duration:/^\d+ms$/.test(f[5])?f[5].replace('ms',' мс'):'',
      server:named?server:'',edges:(localSender?'2':'')+(named?'3':'')+(cached?'k':'')};
  }
  var q=flowDnsmasqLine(line);
  return q&&q.kind==='query'&&q.verb==='from'&&!flowLocalAddress(q.value)?{
    key:line,origin:'dnsmasq',order:flowTimeKey(line),name:q.name,type:q.type,time:q.time,client:q.value,source:'Принят dnsmasq',server:'',edges:'1',sent:[],result:''
  }:null;
}
function flowLogEvents(engine,rows){
  var events=[], active=Object.create(null);
  rows.split('\n').forEach(function(line){
    if(engine==='dnscrypt'){
      var crypt=flowLogEvent(engine,line);
      if(crypt)events.push(crypt);
      return;
    }
    var q=flowDnsmasqLine(line);
    if(!q)return;
    if(q.kind==='query'){
      var incoming=flowLogEvent(engine,line);
      if(q.key)active[q.key]=incoming;
      if(incoming)events.push(incoming);
      return;
    }
    var event=q.key&&active[q.key];
    // dnsmasq's extra logging assigns the same key to the original question
    // and its CNAME's address records. Forwarding and unrelated result codes
    // still require the original name. Never join separate log sources.
    if(!event)return;
    var sameName=event.name.toLowerCase()===q.name.toLowerCase();
    var addressKind=q.value.indexOf(':')>=0&&/^[\da-f:.]+$/i.test(q.value)?'AAAA':/^\d{1,3}(?:\.\d{1,3}){3}$/.test(q.value)?'A':'';
    if(!sameName){
      if(!event.alias||q.verb!=='is'||!/^(?:reply|cached(?:-stale)?)$/.test(q.kind)||addressKind!==event.type)return;
    }
    if(sameName&&q.verb==='is'&&q.value.toUpperCase()==='<CNAME>')event.alias=true;
    if(q.kind==='forwarded'&&q.verb==='to'&&/^[\da-f:.]+(?:%[A-Za-z0-9_.-]+)?(?:#\d+)?$/i.test(q.value)){
      if(event.sent.indexOf(q.value)<0&&event.sent.length<6)event.sent.push(q.value);
    }else if(q.verb==='is'&&(q.kind==='cached'||q.kind==='cached-stale'||q.kind==='config'||q.kind==='reply')){
      if((q.kind==='cached'||q.kind==='cached-stale')&&(q.value.toUpperCase()!=='<CNAME>'||event.type==='CNAME'))event.cached=true;
      if(q.kind==='config')event.local=true;
      if(q.kind==='reply')event.replied=true;
      // Preserve a concrete result when the same query also logs a CNAME.
      if(/^(?:[\da-f:.]+|NXDOMAIN|NODATA[^ ]*|REFUSED|SERVFAIL|<CNAME>)$/i.test(q.value)&&
         (!event.result||q.value.toUpperCase()!=='<CNAME>')){
        event.result=q.value;
        if(addressKind===event.type){
          var addresses=event.answers||(event.answers=[]);
          if(addresses.length<16&&addresses.indexOf(q.value)<0)addresses.push(q.value);
        }
      }
    }
  });
  return events.slice(-6).reverse();
}
function flowDestinations(st){
  if(st.dnscrypt_engine==='dnsproxy')return {'15353':'AdGuard dnsproxy'};
  var ports=Object.create(null);
  (Array.isArray(st.doh_instances)?st.doh_instances:[]).forEach(function(d){
    if(!d||!/^\d+$/.test(String(d.port||'')))return;
    var label=(d.name&&d.name!=='Пользовательский DNS'?d.name:'')||String(d.url||'').replace(/^https?:\/\//i,'').split('/')[0];
    if(!label)return;
    var port=String(d.port),previous=ports[port];
    ports[port]=previous===undefined||previous===label?label:'';
  });
  return ports;
}
function flowTypeLabel(type){
  var labels={A:'IPv4-адрес',AAAA:'IPv6-адрес',HTTPS:'Параметры подключения',SVCB:'Параметры сервиса',
    PTR:'Имя по адресу',CNAME:'Псевдоним',MX:'Почтовый сервер',TXT:'Текстовые данные',SRV:'Адрес и порт службы',
    NS:'DNS-серверы домена',SOA:'Сведения о DNS-зоне',DNSKEY:'Ключ DNSSEC',DS:'Отпечаток ключа DNSSEC',
    CAA:'Центры сертификации',TLSA:'Данные TLS-сертификата',NAPTR:'Правила поиска сервиса',ANY:'Любой тип записи'};
  return labels[String(type||'').toUpperCase()]||'Другой тип записи';
}
function flowCryptLabel(status){
  var labels={PASS:'ответ обработан',FORWARD:'запрос переслан',NXDOMAIN:'имя не найдено',
    SERVFAIL:'ошибка DNS',SERVER_TIMEOUT:'сервер не ответил вовремя',NETWORK_ERROR:'ошибка сети',
    DROP:'запрос отброшен',REJECT:'запрос отклонён',SYNTH:'локальный ответ',CLOAK:'локальная подмена адреса',
    PARSE_ERROR:'ошибка разбора запроса',RESPONSE_ERROR:'ошибка ответа',NOT_READY:'служба не готова'};
  return labels[String(status||'').toUpperCase()]||'запись в журнале';
}
function flowRoute(event,ports,cryptPort){
  var configured=[], proxies=[], other=[], toCrypt=false;
  (event.sent||[]).forEach(function(addr){
    var parts=addr.split('#'), label=parts.length===2&&flowLocalAddress(parts[0])&&ports[parts[1]];
    if(cryptPort&&parts[0]==='127.0.0.1'&&parts[1]===cryptPort){
      toCrypt=true;proxies.push(parts[0]+':'+parts[1]);
    }else if(label){
      if(configured.indexOf(label)<0)configured.push(label);
      proxies.push(parts[0].indexOf(':')>=0?'['+parts[0]+']:'+parts[1]:parts[0]+':'+parts[1]);
    }else other.push(addr);
  });
  var edges=event.edges+(proxies.length?'2':'')+(other.length?'d':'')+(event.cached||event.local?'c':'');
  var note=event.source;
  if(event.server)note=event.server+' · '+event.source;
  else if(toCrypt||configured.length||other.length)note=[
    toCrypt?'Переслано в DNSCrypt':'',
    configured.length?'Защищённый DNS: '+configured.join(', '):'',other.length?'Переслано: '+other.join(', '):''
  ].filter(Boolean).join(' · ');
  else if(event.cached)note='Ответ из кэша dnsmasq';
  else if(event.local)note='Локально на роутере';
  else if(event.replied)note='Ответ получен · маршрут не записан';
  var result=String(event.result||''), code=result.toUpperCase();
  if(code==='NXDOMAIN')note+=' · имя не найдено';
  else if(/^NODATA/.test(code))note+=' · нет записи этого типа';
  else if(code==='SERVFAIL')note+=' · ошибка DNS';
  else if(code==='REFUSED')note+=' · запрос отклонён';
  else if(code==='<CNAME>')note+=' · DNS-алиас (CNAME)'+(event.type==='CNAME'?'':' · адрес в журнале не виден');
  else if(result){
    var answers=(event.answers||[]).slice().sort();
    note+=' · ответ: '+(answers.length?answers[0]+(answers.length>1?' +'+(answers.length-1):''):result)+(event.alias?' через CNAME':'');
  }
  else if(event.replied&&(toCrypt||configured.length||other.length))note+=' · ответ получен';
  if(event.duration)note+=' · '+event.duration;
  var targets=configured.concat(other);
  var raw=event.code||(/^(?:NXDOMAIN|NODATA.*|SERVFAIL|REFUSED|<CNAME>)$/.test(code)?code.replace(/[<>]/g,''):'');
  return {edges:edges,note:note,raw:raw,configured:configured.length>0,proxyNote:event.cryptCached?'Ответ из своего кэша':proxies.join(', '),
    destination:event.server||(targets.length?targets[0]+(targets.length>1?' +'+(targets.length-1):''):''),
    destinationLabel:event.server?'Сервер из журнала DNSCrypt':configured.length?'Настроено в DNS Manager':'Адресат пересылки dnsmasq'};
}
function buildDnsFlow(st,crypt){
  function node(area,tag,title,desc){return E('div',{'class':'dm-flow-node dm-flow-'+area},[
    E('small',{},[tag]), E('strong',{},[title]), E('span',{},[desc])
  ]);}
  function wire(n){return E('span',{'class':'dm-flow-wire dm-flow-wire-'+n,'aria-hidden':'true'},[E('i')]);}
  var on=yes(st.hdp_query_log)||(crypt&&yes(st.dc_query_log));
  var routerDetail='dnsmasq'+(st.lan?' · '+st.lan:'');
  var flow=E('div',{'class':'dm-dns-flow','data-dm-flow-engine':crypt?'dnscrypt':'dnsmasq','data-dm-flow-enabled':on?'1':'0'},[
    E('div',{'class':'dm-flow-head'},[E('strong',{},'Карта DNS-запросов'),E('span',{'class':'dm-flow-mode'},on?'Журнал включён':'Активность без журнала')]),
    E('div',{'class':'dm-flow-grid','aria-label':on?'Маршрут выбранного DNS-запроса':'Схема DNS и активность роутера'},[
      node('client','01 · КЛИЕНТ','Устройства','Локальная сеть'), wire(1),
      node('router','02 · РОУТЕР','DNS роутера',routerDetail),wire(2),
      node('engine','03 · ДВИЖОК',crypt?'DNSCrypt Proxy 2':st.dnscrypt_engine==='dnsproxy'?'AdGuard dnsproxy':'HTTPS DNS Proxy',st.dnscrypt_engine==='dnsproxy'?'Общий набор DNS':'Защищённый DNS'),wire(3),
      node('upstream','04 · НАЗНАЧЕНИЕ','Резолверы',crypt?'Выбранный набор DNSCrypt':'Настроенные DNS'),
      wire('c'),node('cache','ЛОКАЛЬНЫЙ ОТВЕТ','Кэш dnsmasq / правила','Ответ DNS роутера, без обращения к движку'),
      wire('d')
    ]),
    E('div',{'class':'dm-flow-legend'},[
      E('span',{'class':'dm-flow-legend-note'},on?'Сплошная: видно в журнале · пунктир: настроено':'Общие счётчики dnsmasq, включая фоновые запросы роутера'),
      E('span',{},'Обновление раз в 5 сек')
    ]),
    E('div',{'class':'dm-flow-result'},[
      E('span',{'class':'dm-flow-sample'},on?'Читаю последние запросы…':'Читаю общие счётчики DNS…'),
      E('a',{'href':L.url('admin/services/dns-manager/'+(on?'log':'network'))},on?'Открыть журнал →':'Настроить журнал →')
    ]),
    E('details',{'class':'dm-flow-details','hidden':on?null:'','open':state.flowHistoryOpen?'':null,toggle:function(e){
      if(e.currentTarget.isConnected)state.flowHistoryOpen=e.currentTarget.open;
    }},[
      E('summary',{},'Последние запросы'),
      E('div',{'class':'dm-flow-history','aria-label':'Последние DNS-запросы'},E('p',{'class':'dm-mini'},'Пока нет записей.'))
    ])
  ]);
  flow.__dmProxy=st.dnscrypt_engine==='dnsproxy';
  flow.__dmFlowRouterDetail=routerDetail;
  flow.__dmFlowPorts=crypt?{}:flowDestinations(st);
  return flow;
}
function newDnsFlowEvents(previous,events){
  // Snapshots are newest first. Align the overlapping suffix with the old prefix
  // so identical DNSCrypt rows are counted without replaying older rows.
  for(var count=Math.min(previous.length,events.length);count>0;count--){
    var offset=events.length-count;
    if(events.slice(offset).every(function(event,i){return event.key===previous[i].key;}))return events.slice(0,offset);
  }
  return events;
}
function stopDnsFlowBurst(panel){
  if(panel.__dmBurstId!=null){window.clearTimeout(panel.__dmBurstId);panel.__dmBurstId=null;}
  var grid=panel.querySelector('.dm-flow-grid');
  grid.removeAttribute('data-dm-flow-burst');
}
function playDnsFlowBurst(panel,fresh,latest){
  stopDnsFlowBurst(panel);
  if(fresh.length<2||!window.setTimeout||!window.requestAnimationFrame||document.hidden||
     (window.matchMedia&&window.matchMedia('(prefers-reduced-motion: reduce)').matches))return false;
  var queue=fresh.slice(0,3).reverse(), grid=panel.querySelector('.dm-flow-grid');
  grid.setAttribute('data-dm-flow-burst','');
  function next(){
    panel.__dmBurstId=null;
    if(!grid.isConnected)return;
    if(document.hidden||(window.matchMedia&&window.matchMedia('(prefers-reduced-motion: reduce)').matches)){
      stopDnsFlowBurst(panel);showDnsFlowEvent(panel,latest,false);return;
    }
    var event=queue.shift();
    showDnsFlowEvent(panel,event,true,event!==latest);
    if(queue.length)panel.__dmBurstId=window.setTimeout(next,1580);
  }
  next();
  return true;
}
function paintDnsFlowClient(panel,event){
  var addr=event&&event.client, crypt=event&&event.origin==='dnscrypt';
  var name=addr&&!crypt&&currentClientName(addr);
  var title=panel.querySelector('.dm-flow-client strong'), detail=panel.querySelector('.dm-flow-client span');
  var headline=name||addr||(event&&event.localSender?'Исходный клиент неизвестен':crypt?'Клиент не указан':'Устройства');
  var sub=name?addr+' · имя сейчас':event&&event.localSender?'Запрос пришёл с роутера':event&&crypt?(addr?'Отправитель по журналу DNSCrypt':'Запись от DNSCrypt'):'Локальная сеть';
  if(title&&title.textContent!==headline){title.textContent=headline;title.setAttribute('title',headline);}
  if(detail&&detail.textContent!==sub){detail.textContent=sub;detail.setAttribute('title',sub);}
}
function showDnsFlowEvent(panel,event,animate,inBurst){
  var grid=panel.querySelector('.dm-flow-grid'), sample=panel.querySelector('.dm-flow-sample');
  function label(sel,value){var node=panel.querySelector(sel);if(node.textContent!==value)node.textContent=value;if(sel!=='.dm-flow-sample'&&node.getAttribute('title')!==value)node.setAttribute('title',value);}
  function attr(node,name,value){
    if(value==null)node.removeAttribute(name);
    else if(node.getAttribute(name)!==value)node.setAttribute(name,value);
  }
  var route=event?flowRoute(event,panel.__dmFlowPorts||{},panel.__dmCryptPort):null;
  paintDnsFlowClient(panel,event);
  var localSender=event&&event.localSender;
  label('.dm-flow-router strong',localSender?'Локальный вход':'DNS роутера');
  label('.dm-flow-router span',localSender?localSender+' · служба не определена':panel.__dmFlowRouterDetail||'dnsmasq');
  label('.dm-flow-engine span',event&&event.cryptCached?'Из кэша DNSCrypt':route&&route.proxyNote?route.proxyNote:panel.__dmProxy?'Общий набор DNS':'Защищённый DNS');
  label('.dm-flow-upstream strong',route&&route.destination?route.destination:'Резолверы');
  label('.dm-flow-upstream span',event&&event.cryptCached?'Не понадобился':route&&route.destination?route.destinationLabel:'Внешний DNS не подтверждён');
  attr(grid,'data-configured',route&&route.configured?'1':null);
  panel.__dmDisplayedEvent=event;
  attr(sample,'data-flow-result',event?flowResultTone(event):null);
  var history=panel.querySelector('.dm-flow-history').__dmHistoryRows;
  if(history)history.forEach(function(row){attr(row,'aria-pressed',String(row.__dmFlowEvent===event));});
  attr(grid,'data-path',route?route.edges:null);
  var ticket=grid.__dmPulseTicket=(grid.__dmPulseTicket||0)+1;
  grid.removeAttribute('data-pulse');
  grid.removeAttribute('data-configured-pulse');
  if(!event){sample.removeAttribute('title');return;}
  var observedDevice=event.origin==='dnsmasq'&&event.client;
  var title=panel.__dmSelectedKey?'Выбранный запрос: ':inBurst?'Запрос в потоке: ':observedDevice?'Последний запрос от устройства: ':'Последний запрос: ';
  label('.dm-flow-sample',title+event.name+' · '+flowTypeLabel(event.type)+' · '+route.note+(observedDevice&&event.time?' · '+event.time:''));

  attr(sample,'title',sample.textContent+(route.raw?' · Код ответа: '+route.raw:''));
  if(animate&&route.edges&&window.requestAnimationFrame&&!(window.matchMedia&&window.matchMedia('(prefers-reduced-motion: reduce)').matches)){
    // Restart the short pulse on a painted frame, without forcing a layout.
    window.requestAnimationFrame(function(){
      window.requestAnimationFrame(function(){
        if(!grid.isConnected||grid.__dmPulseTicket!==ticket)return;
        grid.setAttribute('data-pulse',route.edges);
        if(route.configured)grid.setAttribute('data-configured-pulse','1');
      });
    });
  }
}
function flowResultTone(event){
  if(event.cryptCached)return 'dnscrypt-cache';
  if(event.cached)return 'router-cache';
  if(event.local)return 'local';
  return event.server?'external':null;
}
function flowRowClient(panel,event){
  if(!event||event.origin!=='dnsmasq'||!event.client)return '';
  var name=currentClientName(event.client);
  return name?name+' · '+event.client:event.client;
}
function paintDnsFlowRowClients(panel){
  var list=panel.querySelector('.dm-flow-history');
  if(!list||!list.__dmHistoryRows)return;
  list.__dmHistoryRows.forEach(function(row){
    var client=row.children[1].children[1], text=flowRowClient(panel,row.__dmFlowEvent);
    if(client&&client.textContent!==text)client.textContent=text;
  });
}
function renderDnsFlowHistory(panel,events,selected,soften){
  var list=panel.querySelector('.dm-flow-history');
  list.__dmLatestEvents=events;
  if(!events.length){
    if(list.__dmHistoryRows||!list.querySelector('.dm-mini'))list.replaceChildren(E('p',{'class':'dm-mini'},'Пока нет записей.'));
    list.__dmHistoryRows=null;
    return;
  }
  var head=list.querySelector('.dm-flow-loghead');
  if(!head){
    head=E('div',{'class':'dm-flow-loghead'},[
      E('span',{},'Время'),E('span',{},'Домен'),E('span',{},'Что искали'),E('span',{},'Куда / результат')
    ]);
    list.replaceChildren(head);
    list.__dmHistoryRows=null;
  }
  var follow=list.querySelector('.dm-flow-history-title');
  if(panel.__dmSelectedKey&&!follow){
    follow=E('div',{'class':'dm-flow-history-title'},[
      E('button',{'type':'button','class':'dm-flow-follow',click:function(){
        var latest=list.__dmLatestEvents, current=defaultDnsFlowEvent(latest);
        stopDnsFlowBurst(panel);panel.__dmSelectedKey='';showDnsFlowEvent(panel,current,false);renderDnsFlowHistory(panel,latest,current);
        // Focus inside the history pauses live updates. Return to its stable disclosure instead.
        var summary=panel.querySelector('.dm-flow-details summary');
        if(summary)summary.focus({preventScroll:true});
      }},'Автовыбор →')
    ]);
    list.insertBefore(follow,head);
  }else if(!panel.__dmSelectedKey&&follow)follow.remove();
  var old=list.__dmHistoryRows||new Map(), next=new Map(), seen=new Map();
  var groups=[];
  function seconds(time){
    var t=/^(\d\d):(\d\d):(\d\d)$/.exec(time||'');
    return t?Number(t[1])*3600+Number(t[2])*60+Number(t[3]):-1;
  }
  events.forEach(function(event){
    var route=flowRoute(event,panel.__dmFlowPorts||{},panel.__dmCryptPort),recent=groups[groups.length-1];
    var signature=JSON.stringify([event.origin,event.name.toLowerCase(),event.type,event.client||'',route.note,route.edges,route.raw,(event.answers||[]).slice().sort()]);
    var at=seconds(event.time);
    // Group presentation only. Keep the original events for playback and selection.
    if(recent&&recent.signature===signature&&at>=0&&recent.at>=at&&recent.at-at<=(event.client?3:0))recent.events.push(event);
    else groups.push({signature:signature,at:at,route:route,events:[event]});
  });
  groups.forEach(function(group){
    var event=group.events[0], route=group.route;
    var shownName=event.name+(group.events.length>1?' · ×'+group.events.length:'');
    // DNSCrypt can log byte-identical requests in the same second.
    var occurrence=seen.get(event.key)||0;seen.set(event.key,occurrence+1);
    var key=JSON.stringify([event.key,occurrence]);
    var row=old.get(key);
    if(!row){
      row=E('button',{'type':'button','class':'dm-flow-logrow'+(soften?' dm-flow-log-new':''),
        click:function(ev){
          var current=ev.currentTarget.__dmFlowEvent,currentEvents=ev.currentTarget.__dmFlowEvents;
          stopDnsFlowBurst(panel);panel.__dmSelectedKey=current.key;
          showDnsFlowEvent(panel,current,true);
          renderDnsFlowHistory(panel,currentEvents,current);
        }},[
          E('small',{},[event.time||'—']),E('strong',{'title':event.name},[E('b',{},shownName),E('small',{'class':'dm-flow-row-client'},flowRowClient(panel,event))]),
          E('small',{'class':'dm-flow-qtype','title':'Тип записи: '+event.type},[flowTypeLabel(event.type)]),
          E('span',{'title':route.raw?'Код ответа: '+route.raw:null},[route.note])
        ]);
    }else{
      row.classList.remove('dm-flow-log-new');
      var result=row.children[3];
      var domain=row.children[1].children[0], client=row.children[1].children[1], clientText=flowRowClient(panel,event);
      if(domain.textContent!==shownName)domain.textContent=shownName;
      if(client.textContent!==clientText)client.textContent=clientText;
      if(result.textContent!==route.note)result.textContent=route.note;
      if(route.raw){var title='Код ответа: '+route.raw;if(result.getAttribute('title')!==title)result.setAttribute('title',title);}
      else result.removeAttribute('title');
    }
    row.__dmFlowEvent=event;row.__dmFlowEvents=events;
    var tone=flowResultTone(event);
    if(tone)row.setAttribute('data-flow-result',tone);
    else row.removeAttribute('data-flow-result');
    var pressed=String(group.events.indexOf(selected)>=0);
    if(row.getAttribute('aria-pressed')!==pressed)row.setAttribute('aria-pressed',pressed);
    next.set(key,row);
  });
  old.forEach(function(row,key){if(!next.has(key))row.remove();});
  var anchor=head.nextSibling;
  next.forEach(function(row){
    if(row!==anchor)list.insertBefore(row,anchor);
    anchor=row.nextSibling;
  });
  list.__dmHistoryRows=next;
}
function clearDnsFlowHistory(panel){
  stopDnsFlowBurst(panel);panel.__dmFlowLAN=[];panel.__dmFlowCrypt=[];panel.__dmFlowRows=null;panel.__dmFlowMask=0;panel.__dmLastSignature='';panel.__dmSelectedKey='';
  var list=panel.querySelector('.dm-flow-history');list.innerHTML='';list.__dmHistoryRows=null;list.__dmLatestEvents=[];showDnsFlowEvent(panel,null,false);
}
function setDnsFlowJournal(panel,on){
  var enabled=on?'1':'0';
  if(panel.getAttribute('data-dm-flow-enabled')===enabled)return false;
  var details=panel.querySelector('.dm-flow-details'), link=panel.querySelector('.dm-flow-result a');
  var refocus=!on&&details&&details.contains(document.activeElement);
  clearDnsFlowHistory(panel);
  panel.__dmActivity=null;
  panel.setAttribute('data-dm-flow-enabled',enabled);
  if(details)details.hidden=!on;
  panel.querySelector('.dm-flow-mode').textContent=on?'Журнал включён':'Активность без журнала';
  panel.querySelector('.dm-flow-legend-note').textContent=on?'Сплошная: видно в журнале · пунктир: настроено':'Общие счётчики dnsmasq, включая фоновые запросы роутера';
  var grid=panel.querySelector('.dm-flow-grid');
  grid.__dmActivityTicket=(grid.__dmActivityTicket||0)+1;
  grid.removeAttribute('data-flow-activity');
  grid.setAttribute('aria-label',on?'Маршрут выбранного DNS-запроса':'Схема DNS и активность роутера');
  link.setAttribute('href',L.url('admin/services/dns-manager/'+(on?'log':'network')));
  link.textContent=on?'Открыть журнал →':'Настроить журнал →';
  panel.querySelector('.dm-flow-sample').textContent=on?'Читаю последние запросы…':'Журнал выключен · переключаюсь на общую активность';
  if(refocus)link.focus();
  return true;
}
function paintDnsFlow(panel,r,suppressBurst){
  var sample=panel.querySelector('.dm-flow-sample'), list=panel.querySelector('.dm-flow-history');
  var hovered=window.matchMedia&&window.matchMedia('(hover: hover)').matches&&list.matches(':hover');
  var prev=panel.__dmFlowRows, held=prev!=null&&(hovered||list.contains(document.activeElement));
  var mode=panel.querySelector('.dm-flow-mode');
  if(!r||r.ok!==true){
    // A disconnected browser has no new evidence; don't clear the last confirmed sample.
    mode.textContent=prev!=null?'Журнал · данные не обновились':'Журнал недоступен';
    if(prev!=null)return;
    sample.textContent='Не удалось прочитать журнал · повторю при обновлении';return;
  }
  if(r.flow_engine!==panel.getAttribute('data-dm-flow-engine')){
    clearDnsFlowHistory(panel);
    mode.textContent='Движок изменился';
    sample.textContent='Журнал относится к другому движку · показана схема';return;
  }
  if(r.query_status!=='enabled'){setDnsFlowJournal(panel,false);return;}
  mode.textContent='Журнал включён';
  var crypt=r.flow_engine==='dnscrypt';
  var mask=(crypt?(r.dnsmasq_log_enabled===1?1:0)|(r.dnscrypt_log_enabled===0?0:2):1);
  var prevMask=panel.__dmFlowMask||0;
  // Refresh immediately if logging was turned off, even during interaction.
  if(held&&(prevMask&mask)===prevMask)return;
  var lanRows=(mask&1)?stripAnsi((crypt?r.dnsmasq_log:r.query_log)||''):'';
  var cryptRows=(mask&2)?stripAnsi(r.query_log||''):'';
  var rows=JSON.stringify([lanRows,cryptRows]);
  var port=String(r.dnscrypt_listen_port||'');
  port=/^[1-9][0-9]{0,4}$/.test(port)&&Number(port)<=65535?port:'';
  if(prev===rows&&prevMask===mask&&panel.__dmCryptPort===port){paintDnsFlowClient(panel,panel.__dmDisplayedEvent);paintDnsFlowRowClients(panel);return;}
  var lan=flowLogEvents('dnsmasq',lanRows), resolver=flowLogEvents('dnscrypt',cryptRows);
  var events=mergeDnsFlowEvents(lan,resolver), latest=defaultDnsFlowEvent(events);
  var mayAnimate=!suppressBurst&&prev!=null&&mask===prevMask;
  var fresh=mayAnimate?mergeDnsFlowEvents(
    newDnsFlowEvents(panel.__dmFlowLAN||[],lan),newDnsFlowEvents(panel.__dmFlowCrypt||[],resolver)):[];
  panel.__dmFlowLAN=lan;panel.__dmFlowCrypt=resolver;panel.__dmFlowMask=mask;
  panel.__dmFlowRows=rows;panel.__dmCryptPort=port;
  var signature=latest?JSON.stringify(latest):'';
  var chosen=panel.__dmSelectedKey&&events.find(function(event){return event.key===panel.__dmSelectedKey;});
  if(!chosen)panel.__dmSelectedKey='';
  var event=chosen||latest;
  var recent=fresh.indexOf(latest);
  var playing=mayAnimate&&!chosen&&recent>=0&&playDnsFlowBurst(panel,fresh.slice(recent),latest);
  if(!playing){
    stopDnsFlowBurst(panel);
    showDnsFlowEvent(panel,event,mayAnimate&&!chosen&&(recent>=0||signature!==panel.__dmLastSignature));
  }
  panel.__dmLastSignature=signature;
  renderDnsFlowHistory(panel,events,playing?panel.__dmDisplayedEvent:event,mayAnimate);
  if(!event)sample.textContent='В журнале пока нет записей';
}
function paintDnsFlowActivity(panel,r){
  var grid=panel.querySelector('.dm-flow-grid'), sample=panel.querySelector('.dm-flow-sample');
  var data=r&&r.ok&&r.dns_activity, now=Date.now(), prev=panel.__dmActivity;
  var valid=!!data&&typeof data.source==='string'&&data.source&&
    Number.isSafeInteger(data.forwarded)&&data.forwarded>=0&&Number.isSafeInteger(data.local)&&data.local>=0;
  panel.__dmActivity=valid?{source:data.source,forwarded:data.forwarded,local:data.local,at:now}:null;
  var activityTicket=grid.__dmActivityTicket=(grid.__dmActivityTicket||0)+1;
  grid.removeAttribute('data-flow-activity');
  if(!valid){sample.textContent='Счётчики DNS недоступны · показана схема настроек';return;}
  if(!prev||prev.source!==data.source||now-prev.at>12000||data.forwarded<prev.forwarded||data.local<prev.local){
    sample.textContent='Счётчики DNS подключены · ждём следующего обновления';return;
  }
  var forward=data.forwarded-prev.forwarded, local=data.local-prev.local;
  sample.textContent=forward||local?'С прошлого обновления: пересылок '+forward+' · локальных ответов '+local:
    'Новых пересылок и локальных ответов пока нет';
  if((forward||local)&&window.requestAnimationFrame&&!(window.matchMedia&&window.matchMedia('(prefers-reduced-motion: reduce)').matches)){
    window.requestAnimationFrame(function(){
      window.requestAnimationFrame(function(){
        if(grid.isConnected&&grid.__dmActivityTicket===activityTicket)grid.setAttribute('data-flow-activity','1');
      });
    });
  }
}
function checkFlowEngine(root,panel,r){
  if(!r||!r.ok||(r.flow_engine!=='dnsmasq'&&r.flow_engine!=='dnscrypt'))return false;
  if(r.flow_engine===panel.getAttribute('data-dm-flow-engine')){
    root.__dmFlowMismatch=null;return false;
  }
  // One full status read per continuous mismatch, never a five-second retry loop.
  if(root.__dmFlowMismatch!==r.flow_engine&&!state.statusFromCache&&!state.statusError&&!state.busy&&!state.jobRunning){
    root.__dmFlowMismatch=r.flow_engine;
    scheduleBackgroundStatus(root);
  }
  return true;
}
function applyDnsFlowOverview(root,panel,r){
  if(panel!==root.querySelector('.dm-dns-flow[data-dm-flow-enabled="0"]'))return;
  if(checkFlowEngine(root,panel,r)){paintDnsFlow(panel,r,true);return;}
  if(r&&r.ok&&r.flow_engine===panel.getAttribute('data-dm-flow-engine')&&r.query_status==='enabled'){
    setDnsFlowJournal(panel,true);
    return pollDnsFlow(root);
  }
  paintDnsFlowActivity(panel,r);
}
function pollDnsFlow(root){
  if(!rootAlive(root)||document.hidden||currentRoute()!=='dashboard'||root.__dmFlowBusy)return;
  var panel=root.querySelector('.dm-dns-flow[data-dm-flow-enabled="1"]');
  if(!panel){root.__dmInitialFlow=null;return;}
  root.__dmFlowBusy=true;
  var suppressBurst=Date.now()-(panel.__dmFlowPollAt||0)>10000;
  function current(){return rootAlive(root)&&!document.hidden&&currentRoute()==='dashboard'&&root.querySelector('.dm-dns-flow')===panel;}
  var request=root.__dmInitialFlow||callLog(48,'','flow');
  root.__dmInitialFlow=null;
  return request.then(function(r){
    if(!current())return;
    if(r&&r.ok===true&&r.flow_engine===panel.getAttribute('data-dm-flow-engine'))panel.__dmFlowPollAt=Date.now();
    checkFlowEngine(root,panel,r);
    paintDnsFlow(panel,r,suppressBurst);
    if((panel.__dmFlowLAN||[]).length){
      var hints=refreshLocalClientHints();
      if(hints)hints.then(function(){if(current()){paintDnsFlowClient(panel,panel.__dmDisplayedEvent);paintDnsFlowRowClients(panel);}});
    }
  },function(){if(current())paintDnsFlow(panel,null);})
    .finally(function(){root.__dmFlowBusy=false;});
}

function dnsCacheComponent(st){
  var crypt=st.dnscrypt_engine==='dnscrypt-proxy2';
  var title=crypt?'Кэш DNSCrypt':'Кэш DNS';
  function count(v){
    return /^(0|[1-9][0-9]*)$/.test(String(v))&&Number.isSafeInteger(Number(v))?Number(v):null;
  }
  var limit=count(crypt?st.dc_cache_size:st.dnsmasq_cache_size);
  if((crypt&&String(st.dc_cache)==='0')||limit===0)
    return componentItem(title,badge('dm-off','выключен'));
  if(!crypt){
    var evicted=count(st.dnsmasq_cache_evicted);
    return componentItem(title,badge('dm-muted',limit==null?'Лимит не прочитан':'Лимит: '+limit+' записей'),
      evicted==null?'':'Вытеснено до истечения TTL: '+evicted.toLocaleString('ru-RU')+' с последнего сброса кэша.');
  }
  var used=count(st.dnscrypt_cache_entries);
  if(used!=null&&limit!=null&&used<=limit)
    return componentItem(title,badge('dm-ok',used+' / '+limit+' записей'));
  if(used!=null&&limit==null)
    return componentItem(title,badge('dm-muted','Занято: '+used+' записей'),'Лимит не прочитан.');
  return componentItem(title,badge('dm-muted',limit==null?'Лимит не прочитан':'Лимит: '+limit+' записей'),
    'Занято: нет данных мониторинга.');
}

function versionProgressParts(check){
  if(!check||!check.running)return {phase:'',elapsed:''};
  var phases={preparing:'Подготавливаю проверку',native:'Обновляю каталог DNSCrypt',luci:'Сверяю LuCI на GitHub',manager:'Сверяю DNS Manager на GitHub',catalog:'Сверяю каталог DNS на GitHub',engine:'Сверяю пакеты DNS-движка',final:'Собираю результаты'};
  var elapsed=Math.max(0,Math.floor((Date.now()-(check.started||Date.now()))/1000));
  return {phase:phases[check.phase]||'Определяю текущий этап',
    elapsed:(elapsed>=60?Math.floor(elapsed/60)+' мин '+elapsed%60:elapsed)+' с'};
}

function versionStepProgress(check,step,enabled){
  if(!check||!check.running||!enabled)return null;
  var order=['preparing','native','luci','manager','catalog','engine','final'];
  var now=order.indexOf(check.phase), pos=order.indexOf(step);
  if(pos<0)return null;
  if(now===pos)return {kind:'dm-warn',label:step==='native'?'Обновляется…':'Проверяется…',busy:true};
  if(now>pos)return {kind:'dm-muted',label:'Этап завершён'};
  return {kind:'dm-muted',label:'Ожидает проверки'};
}

function versionUpdateOptions(st){
  return {manager:st.dnscrypt_engine!=='dnsproxy'&&!!hasAvailableUpdates(st),engine:st.dnscrypt_engine!=='dnsproxy'&&yes(st.hdp_check_ok)&&yes(st.hdp_update_available)};
}

function openVersionUpdates(root){
  if(state.updatingAll||state.updatingEngine||state.busy||(state.versionCheck&&state.versionCheck.running))return;
  var options=versionUpdateOptions(window.dmState||{});
  var choices=[];
  function option(label,detail,action,attrs){
    return E('div',{'class':'dm-hint'},[
      E('p',{'class':'dm-mini'},detail),
      btn(label,'cbi-button-positive',function(){hideDnsModal();action(root);},attrs)
    ]);
  }
  if(options.manager)choices.push(option('Обновить менеджер и каталог','DNS Manager, LuCI и каталог DNS. Пакет DNS-движка не меняется.',updateAll,{'data-dm-version-manager':''}));
  if(options.engine)choices.push(option('Обновить DNS-движок','Обновляется только пакет DNS-движка. DNS может ненадолго прерваться.',updateEngine,{'data-dm-version-engine':''}));
  if(!choices.length)return;
  showDnsModal('Доступные обновления',choices.concat([
    E('div',{'class':'right dm-actions'},[btn('Отмена','cbi-button-neutral',hideDnsModal)])
  ]));
}

function buildVersionsCard(root,st){
  var check=state.versionCheck, running=!!(check&&check.running), progress=versionProgressParts(check);
  var options=versionUpdateOptions(st), updating=!!(state.updatingAll||state.updatingEngine);
  var refreshNativeCatalog=Number(st.native_catalog_updater)===1;
  function step(id,name,enabled,renderResult){
    var live=versionStepProgress(check,id,enabled);
    return E('div',{'class':'dm-version-line','data-dm-version-step':id,'data-dm-version-busy':running?'':null},[
      E('span',{'class':'dm-version-name'},name),
      E('span',{'class':'dm-version-state'},live?badge(live.kind,live.label,!!live.busy):renderResult())
    ]);
  }
  return card('Версии',[
    E('div',{'data-dm-version-intro':'','hidden':running?null:''},[
      E('div',{'class':'dm-versions-scan','aria-hidden':'true'}),
      E('p',{'class':'dm-mini'},'Результаты появятся после завершения всех этапов.')
    ]),
    E('div',{'data-dm-version-rows':''},[
    step('native','Каталог DNSCrypt',refreshNativeCatalog,function(){
      return Number(st.native_catalog_updater)===0
        ?badge('dm-muted','пропускается · модуль обновления не установлен')
        :st.native_catalog_check==='fail'
          ?badge('dm-warn','не удалось обновить · сохранён прежний список')
          :st.native_catalog_source==='none'||st.native_catalog_count==null||st.native_catalog_count===''
            ?badge('dm-muted','нет данных')
            :badge(st.native_catalog_check==='ok'?'dm-ok':'dm-muted',String(st.native_catalog_count)+' серверов · '+(st.native_catalog_source==='builtin'?'встроенный набор':'загружен')+(st.native_catalog_updated?' · '+dateText(st.native_catalog_updated):''));
    }),
    step('luci','LuCI',true,function(){
      return versionState(st.luci_version,st.luci_update_available,st.luci_latest_version,st.luci_update_checked,'актуальна',false,st.luci_update_error);
    }),
    step('manager','DNS Manager',true,function(){
      return versionState(st.manager_version,st.manager_update_available,st.manager_latest_version,st.manager_check_ok,'актуальна',false,st.manager_update_error);
    }),
    step('catalog','Каталог DNS',true,function(){
      return catalogVersionState(st.catalog_version,st.catalog_revision,st.catalog_total,st.catalog_update_available,st.catalog_latest_version,st.catalog_latest_rev,st.catalog_check_ok,false,st.catalog_update_error);
    }),
    step('engine',st.dnscrypt_engine==='dnsproxy'?'AdGuard dnsproxy':st.dnscrypt_engine==='dnscrypt-proxy2'?'DNSCrypt Proxy 2':'HTTPS DNS Proxy',true,function(){
      return versionState(st.hdp_version,st.hdp_update_available,st.hdp_latest_version,st.hdp_check_ok,'актуален',false,st.hdp_update_error,'версия не проверена');
    }),
    row(running?'Предыдущая проверка':'Проверено',dateText(st.components_checked_at))
    ].filter(Boolean)),
    E('div',{'class':'dm-actions','data-dm-version-actions':''},[
      btn(running?'Проверяю актуальность…':'Проверить актуальность','cbi-button-neutral',function(){checkUpdate(root,true);},{'data-dm-version-check':'','aria-describedby':refreshNativeCatalog?'dm-version-native-catalog-scope':null,'aria-disabled':state.updatingAll||state.updatingEngine||running?'true':null,busy:running}),
      updating||options.manager||options.engine ?
        btn(updating?(state.updatingEngine?'Обновляю DNS-движок…':'Обновляю менеджер и каталог…'):'Обновить…','cbi-button-positive',function(){openVersionUpdates(root);},{'data-dm-version-update':'','aria-haspopup':'dialog','aria-disabled':updating||state.busy||running?'true':null,busy:updating}) : null
    ].filter(Boolean)),
    E('div',{'data-dm-version-scope':''},[
      refreshNativeCatalog?E('div',{'id':'dm-version-native-catalog-scope','class':'dm-muted'},'Проверка актуальности также обновляет каталог DNSCrypt.'):null
    ].filter(Boolean)),
    E('div',{'data-dm-version-notices':''},[
      state.updateNotice?managedFeedback('updates-result',state.updateNotice.text,state.updateNotice.type,function(){state.updateNotice=null;}):null,
      state.pageNotice.overview?E('div',{'class':'dm-inline-msg error'},[state.pageNotice.overview]):null
    ].filter(Boolean)),
    E('div',{'class':'dm-inline-msg info','data-dm-version-progress':'','hidden':running?null:''},[
      E('span',{'class':'dm-version-phase','role':'status'},progress.phase),
      E('span',{'class':'dm-version-clock','aria-hidden':'true'},progress.elapsed)
    ]),
    E('div',{'data-dm-version-result':'','aria-atomic':'true'},[
      managedFeedback('version-check',!running&&check&&check.message||'',check&&check.type==='info'?'warn':(check&&check.type||'info'),function(){
        if(state.versionCheck===check&&check&&!check.running)check.message='';
      })
    ].filter(Boolean))
  ],'dm-versions-card');
}

function repaintVersionsCard(root,st){
  var old=root.querySelector('.dm-versions-card');if(!old)return;
  var next=buildVersionsCard(root,st);
  ['[data-dm-version-intro]','[data-dm-version-progress]'].forEach(function(sel){
    var current=old.querySelector(sel), updated=next.querySelector(sel);
    if(current.hidden!==updated.hidden)current.hidden=updated.hidden;
  });
  // Keep the scan and progress nodes mounted as counters and phases change.
  ['.dm-version-phase','.dm-version-clock'].forEach(function(sel){
    var node=old.querySelector(sel), updated=next.querySelector(sel);
    if(node.textContent!==updated.textContent)node.textContent=updated.textContent;
  });
  ['[data-dm-version-rows]','[data-dm-version-scope]','[data-dm-version-notices]'].forEach(function(sel){
    var node=old.querySelector(sel), updated=next.querySelector(sel);
    if(!node.isEqualNode(updated))node.replaceWith(updated);
  });
  // Keep the action nodes and focus while status changes.
  var actions=old.querySelector('[data-dm-version-actions]');
  ['[data-dm-version-check]','[data-dm-version-update]'].forEach(function(sel){
    var button=actions.querySelector(sel), updated=next.querySelector(sel);
    if(!updated){
      if(button){
        if(document.activeElement===button){var check=actions.querySelector('[data-dm-version-check]');if(check)check.focus({preventScroll:true});}
        button.remove();
      }
      return;
    }
    if(!button){
      actions.appendChild(updated);
      return;
    }
    if(button.textContent!==updated.textContent)button.textContent=updated.textContent;
    if(button.className!==updated.className)button.className=updated.className;
    ['aria-busy','aria-disabled','aria-describedby','disabled'].forEach(function(key){
      if(updated.hasAttribute(key)){if(button.getAttribute(key)!==updated.getAttribute(key))button.setAttribute(key,updated.getAttribute(key));}
      else if(button.hasAttribute(key))button.removeAttribute(key);
    });
  });
  var result=old.querySelector('[data-dm-version-result]'), newResult=next.querySelector('[data-dm-version-result]');
  if(result.textContent!==newResult.textContent||!!result.querySelector('.error')!==!!newResult.querySelector('.error')){
    result.replaceChildren.apply(result,Array.prototype.slice.call(newResult.childNodes));
  }
}

function sectionLoadTrack(){
  return E('div',{'class':'dm-section-load-track','aria-hidden':'true'},[E('i')]);
}
function sectionLoadingLabel(route){
  return ({doh:'Загружаем настройки DNS…',slots:'Загружаем DNS-серверы…',devices:'Загружаем список устройств…',
    network:'Загружаем сетевые настройки…',time:'Загружаем настройки времени…',catalog:'Загружаем каталог DNS…',log:'Загружаем журнал DNS…'})[route]||'Загружаем данные…';
}
function renderOverviewLoading(root){
  var overview=root.querySelector('#dm-overview');
  if(!overview||overview.firstChild)return;
  var panel=card('Состояние DNS',[
    E('div',{'class':'dm-startup','role':'status'},[
      E('strong',{'class':'dm-startup-title'},'Загружаем состояние DNS…'),
      E('p',{'class':'dm-startup-note'},'Запрашиваю состояние роутера.'),sectionLoadTrack()
    ])
  ],'dm-overview-dns-status');
  panel.setAttribute('data-dm-preview','');
  overview.appendChild(E('h2',{'class':'dm-overview-heading'},'Обзор'));
  overview.appendChild(E('p',{'class':'dm-overview-subtitle'},'Состояние DNS, настройки и информация о системе.'));
  overview.appendChild(panel);
}

function renderOverview(root,st){
  var overview=root.querySelector('#dm-overview');if(!overview)return;
  var system=overview.querySelector('.dm-overview-system');
  var existing=overview.querySelector('.dm-overview-dns-status');
  var e=document.createDocumentFragment(), lower=document.createDocumentFragment();
  var applied=renderActionStatus();if(applied)e.appendChild(applied);
  if(state.statusError&&!state.statusFromCache)e.appendChild(E('div',{'class':'dm-inline-msg error','role':'status'},[
    E('span',{},state.statusError+' Показано последнее полученное состояние. '),
    btn('Повторить','cbi-button-neutral',function(){
      state.statusError='';render(root,st);scheduleBackgroundStatus(root);
    })
  ]));

  var isDp=st.dnscrypt_engine==='dnsproxy';
  var noEngine=!isDp&&st.dnscrypt_engine!=='dnscrypt-proxy2'&&Number(st.engine_installed)===0;
  var dohState=isDp?(Number(st.dnsproxy_running)===1?'ok':'down'):st.dnscrypt_engine==='dnscrypt-proxy2'?(Number(st.dnscrypt_running)===1?'ok':'down'):(String(st.doh||'').toLowerCase()==='yes'?'ok':'down');
  var forceState=forceDisplay(st);
  var force=badge(forceState.kind,forceState.text);

  var watchdogEnabled=yes(st.watchdog);
  var watchdogService=Number(st.watchdog_service||0)===1;
  var watchdogScheduled=Number(st.watchdog_service_enabled||0)===1;
  var watchdogAutoReplace=yes(st.watchdog_autoreplace);
  var wd=watchdogEnabled?(watchdogService?badge('dm-ok','cron работает'):badge('dm-warn',watchdogScheduled?'cron не запущен':'задание cron отсутствует')):badge('dm-muted','выключена');
  if(st.dnscrypt_engine==='dnscrypt-proxy2'&&watchdogEnabled&&watchdogService)wd=dnscryptAutoCheckNode(st);
  var isDnscrypt=st.dnscrypt_engine==='dnscrypt-proxy2';
  var currentCheck=Number(st.watchdog_last_check)>0 && (isDnscrypt?st.watchdog_last_category==='dnscrypt':st.watchdog_last_category!=='dnscrypt');
  var wdDetails=!watchdogEnabled?'Периодическая проверка выключена.':
    !currentCheck?'Интервал проверки: '+Number(st.watchdog_interval||120)+' сек. Результатов пока нет.':
    'Последняя проверка: '+dateText(st.watchdog_last_check)+'.';
  if(watchdogEnabled&&currentCheck&&!isDnscrypt)wdDetails+=' Проверено: '+Number(st.watchdog_last_checked||0)+', ошибок: '+Number(st.watchdog_last_failed||0)+'.';
  var wdAuto=!watchdogEnabled?badge('dm-muted','проверка выключена'):watchdogAutoReplace?(watchdogService?badge('dm-ok','включена'):badge('dm-warn','проверка не работает')):badge('dm-muted','выключена');
  var wdAutoDetails='Замена после '+(Number(st.watchdog_fail_threshold)||2)+' последовательных сбоев.';

  var components=card('Компоненты',[
    componentItem('DNS-движок',isDp?badge(Number(st.dnsproxy_running)===1?'dm-ok':'dm-bad','AdGuard dnsproxy · '+(Number(st.dnsproxy_running)===1?'работает':'остановлен')):st.dnscrypt_engine==='dnscrypt-proxy2'?badge(Number(st.dnscrypt_running)===1?'dm-ok':'dm-bad','DNSCrypt Proxy 2 · '+(Number(st.dnscrypt_running)===1?'работает':'остановлен')):Number(st.engine_installed)===0?badge('dm-off','не выбран'):badge(Number(st.engine_running)===1?'dm-ok':'dm-bad','HTTPS DNS Proxy · '+(Number(st.engine_running)===1?'работает':'остановлен'))),
    st.dnscrypt_engine==='dnscrypt-proxy2'?componentItem('Выбор сервера',Number(st.dnscrypt_auto_catalog)===1?badge('dm-ok','официальный каталог'):st.dnscrypt_selected_server?badge('dm-ok',dnscryptServerName(st,st.dnscrypt_selected_server)):badge('dm-muted',Array.isArray(st.dnscrypt_servers)&&st.dnscrypt_servers.length?'автоматически из пула':'серверы не настроены')):null,
    st.dnscrypt_engine==='dnscrypt-proxy2'&&st.dnscrypt_avg_response_ms!=null?componentItem('Среднее время ответа DNS',badge('dm-ok',String(st.dnscrypt_avg_response_ms)+' мс')):null,
    isDp?componentItem('Серверы',badge('dm-muted','В наборе: '+(st.dnsproxy_servers||[]).length)):watchdogComponentItem(st,wd,wdDetails),
    isDp||st.dnscrypt_engine==='dnscrypt-proxy2'?null:watchdogReplacementComponentItem(wdAuto,wdAutoDetails),
    forceComponentItem(st),
    dnsCacheComponent(st),
  ].filter(Boolean));

  if(!system)system=E('div',{'class':'dm-overview-system'},[buildSystemCard(st),buildVersionsCard(root,st)]);
  else{
    systemDetails(system.firstElementChild,st);
    renderSystemCard(root,st);
    repaintVersionsCard(root,st);
  }
  e.appendChild(E('h2',{'class':'dm-overview-heading'},'Обзор'));
  e.appendChild(E('p',{'class':'dm-overview-subtitle'},'Состояние DNS, настройки и информация о системе.'));
  var statusCard=card('Состояние DNS',[
    E('div',{'class':'dm-design-status'},[E('span',{'class':'dm-design-status-icon'+(!noEngine&&dohState==='ok'?' dm-dns-live':''),'aria-hidden':'true'},dohState==='ok'?'✓':'•'),E('strong',{},noEngine?'Движок не выбран':dohState==='ok'?'DNS-движок запущен':'DNS-движок не запущен')]),
    E('div',{'class':'dm-design-facts'},[E('div',{},[E('small',{},'Движок'),E('strong',{},noEngine?'Не выбран':isDp?'AdGuard dnsproxy':isDnscrypt?'DNSCrypt Proxy 2':'HTTPS DNS Proxy')]),E('div',{},[E('small',{},'Профиль'),E('strong',{},activeProfileLabel(st))]),E('div',{},[E('small',{},'Последняя проверка'),E('strong',{},dateText(Math.max(Number(st.watchdog_last_check)||0,Number(st.last_full_test)||0)))])]),
    !noEngine?buildDnsFlow(st,isDnscrypt):null,
    E('a',{'class':'dm-design-open','href':L.url('admin/services/dns-manager/doh')},noEngine?'Выбрать DNS-движок →':'Настроить DNS →')
  ].filter(Boolean),'dm-overview-dns-status');
  var liveFlow=existing&&existing.querySelector('.dm-dns-flow');
  var proposed=statusCard.querySelector('.dm-dns-flow');
  if(liveFlow&&proposed&&liveFlow.getAttribute('data-dm-flow-engine')===proposed.getAttribute('data-dm-flow-engine')&&
     liveFlow.getAttribute('data-dm-flow-enabled')===proposed.getAttribute('data-dm-flow-enabled')&&
     JSON.stringify(liveFlow.__dmFlowPorts)===JSON.stringify(proposed.__dmFlowPorts)){
    // Leave the actual map mounted. A status refresh is not a DNS-query event.
    ['.dm-design-status','.dm-design-facts','.dm-design-open'].forEach(function(sel){
      var old=existing.querySelector(sel), fresh=statusCard.querySelector(sel);
      if(old&&fresh&&!old.isEqualNode(fresh))old.replaceWith(fresh);
    });
    statusCard=existing;
  }else if(existing){if(existing.hasAttribute('data-dm-preview'))statusCard.classList.add('dm-startup-ready');existing.replaceWith(statusCard);}
  lower.appendChild(E('h2',{'class':'dm-overview-section'},'Управление и события'));
  lower.appendChild(components);
  lower.appendChild(E('h2',{'class':'dm-overview-section'},'Система и обновления'));
  Array.from(overview.children).forEach(function(child){if(child!==system&&child!==statusCard)child.remove();});
  if(statusCard.parentNode===overview)overview.insertBefore(e,statusCard);
  else{overview.insertBefore(e,system.parentNode===overview?system:null);overview.insertBefore(statusCard,system.parentNode===overview?system:null);}
  overview.insertBefore(lower,system.parentNode===overview?system:null);
  if(system.parentNode!==overview)overview.appendChild(system);


  var fullState=overviewFullTestFeedback(state.fullTest);
  if(fullState)overview.appendChild(fullState);
}
function overviewFullTestFeedback(test){
  var key='overview-full-test';
  if(!test||test.status==='RUNNING'){
    managedFeedback(key,'','info');
    return test?E('div',{'class':'dm-inline-msg info'},'Полная проверка DNS выполняется. Интерфейс обновляется автоматически.'):null;
  }
  if(test.origin==='catalog'&&state.catalogCancelled)return null;
  var finished=Number(test.finished||0);
  var age=Date.now()-finished;
  if(finished<=0||age<0||(test.status==='DONE'?age>=5500:age>=60000))return null;
  if(state.overviewFullTestFinished!==finished){
    state.overviewFullTestFinished=finished;
    managedFeedback(key,'','info');
  }
  if(test.status==='DONE')return managedFeedback(key,test.origin==='catalog'?'Проверка DNS в каталоге завершена.':'Полная проверка DNS завершена.','ok');
  if(test.status==='FAILED')return managedFeedback(key,test.message||'Проверка DNS завершилась с ошибкой.','error');
  return null;
}

function resolverRows(st,root){
  var out=[],rows=displayDnsRows(st);
  rows.forEach(function(d){
    var slot=d.slot?slotLabel(d.slot):'HTTPS DNS Proxy';
    var name=d.name||'Пользовательский DNS';
    var ci=checkInfo(d.id,d);
    var status=String(ci.status||d.status||'').toUpperCase();
    var statusNode=stateBadge(status,ci.ping||d.ping);
    var actions=[];
    if(/^[1-6]$/.test(String(d.slot||'')) && d.id && (st.slots||[]).some(function(s){return s&&String(s.slot)===String(d.slot)&&String(s.id||'')===String(d.id);})){
      actions.push(btn('Заменить','cbi-button-neutral',function(){openSlotPicker(d.slot,root);},{disabled:!!state.busy||!!state.jobRunning}));
      actions.push(btn('Удалить','cbi-button-negative',function(){removeSelectedSlot(d,root);},{disabled:!!state.busy||!!state.jobRunning}));
    }
    out.push(E('div',{'class':'dm-doh-row'},[
      E('span',{'class':'dm-doh-slot'},slot),
      E('span',{'class':'dm-doh-name'},name),
      E('span',{'class':'dm-doh-state'},[
        statusNode,
        E('span',{'class':'dm-watchdog-slot-result','data-dns-slot':String(d.slot||('system_'+d.port)),'data-dns-id':String(d.slot?d.id:('system_'+d.port))},
          [watchdogSlotResult(st,d.slot||('system_'+d.port),d.slot?d.id:('system_'+d.port))].filter(Boolean))
      ]),
      E('span',{'class':'dm-doh-actions'},actions)
    ]));
  });
  return [out,rows.length];
}
function removeSelectedSlot(d,root){
  if(state.busy||state.jobRunning||!d||!/^[1-6]$/.test(String(d.slot||'')))return;
  confirmAction('Удалить DNS из слота?',[['Слот',slotLabel(d.slot)],['DNS',d.name||d.id],['Домены','Маршруты слота перестанут действовать до назначения другого DNS.']],function(){
    state.busy=true;state.dohNoticeType='info';state.pageNotice.doh='Удаляю DNS из '+slotLabel(d.slot)+'…';renderDoH(root,window.dmState||{});
    callSlot(String(d.slot),'',String(d.id)).then(awaitSettingResult).then(function(r){
      state.busy=false;
      state.dohNoticeType=r&&r.ok?'ok':'error';state.pageNotice.doh=r&&r.ok?'DNS удалён из '+slotLabel(d.slot)+'.':((r&&r.error)||'Не удалось удалить DNS.');
      setAction(!!(r&&r.ok),state.pageNotice.doh);return refresh(root,true);
    }).catch(function(err){state.busy=false;state.dohNoticeType='error';state.pageNotice.doh=withRpcError('Не удалось удалить DNS.',err);setAction(false,state.pageNotice.doh);return refresh(root,true);});
  },'Удалить');
}
// Public resolver addresses checked against provider documentation on 2026-10-30:
// https://developers.cloudflare.com/1.1.1.1/ip-addresses/
// https://developers.google.com/speed/public-dns/docs/using
// https://docs.quad9.net/services/ | https://dns.yandex.com/
// https://adguard-dns.io/kb/general/dns-providers/ | https://docs.controld.com/docs/free-dns
// https://www.opendns.com/setupguide/ | https://cleanbrowsing.org/filters
// https://www.cira.ca/en/canadian-shield/configure/summary-cira-canadian-shield-dns-resolver-addresses/
var bootstrapPresets=[
  {id:'cloudflare',name:'Cloudflare',ips:'1.1.1.1,1.0.0.1,2606:4700:4700::1111,2606:4700:4700::1001'},
  {id:'google',name:'Google',ips:'8.8.8.8,8.8.4.4,2001:4860:4860::8888,2001:4860:4860::8844'},
  {id:'quad9',name:'Quad9 Secure',ips:'9.9.9.9,149.112.112.112,2620:fe::fe,2620:fe::9'},
  {id:'quad9plain',name:'Quad9 (9.9.9.10)',ips:'9.9.9.10,149.112.112.10,2620:fe::10,2620:fe::fe:10'},
  {id:'yandex',name:'Яндекс DNS',ips:'77.88.8.8,77.88.8.1,2a02:6b8::feed:0ff,2a02:6b8:0:1::feed:0ff'},
  {id:'adguardplain',name:'AdGuard DNS (94.140.14.140)',ips:'94.140.14.140,94.140.14.141,2a10:50c0::1:ff,2a10:50c0::2:ff'},
  {id:'adguard',name:'AdGuard Default',ips:'94.140.14.14,94.140.15.15,2a10:50c0::ad1:ff,2a10:50c0::ad2:ff'},
  {id:'controld',name:'Control D (76.76.2.0)',ips:'76.76.2.0,76.76.10.0,2606:1a40::0,2606:1a40:1::0'},
  {id:'controlduncensored',name:'Control D (76.76.2.5)',ips:'76.76.2.5,76.76.10.5,2606:1a40::5,2606:1a40:1::5'},
  {id:'opendns',name:'OpenDNS',ips:'208.67.222.222,208.67.220.220'},
  {id:'cira',name:'CIRA Canadian Shield Private',ips:'149.112.121.10,149.112.122.10,2620:10a:80bb::10,2620:10a:80bc::10'},
  {id:'cleanbrowsing',name:'CleanBrowsing Security',ips:'185.228.168.9,185.228.169.9,2a0d:2a00:1::2,2a0d:2a00:2::2'}
];
// Historical 2.07 snapshot: never edit these entries when updating providers.
// Existing installations saved only IPs, so this recovers their selected IDs.
var bootstrapLegacyPresets=[
  {id:'cloudflare',ips:'1.1.1.1,1.0.0.1,2606:4700:4700::1111,2606:4700:4700::1001'},
  {id:'google',ips:'8.8.8.8,8.8.4.4,2001:4860:4860::8888,2001:4860:4860::8844'},
  {id:'quad9',ips:'9.9.9.9,149.112.112.112,2620:fe::fe,2620:fe::9'},
  {id:'quad9plain',ips:'9.9.9.10,149.112.112.10,2620:fe::10,2620:fe::fe:10'},
  {id:'yandex',ips:'77.88.8.8,77.88.8.1,2a02:6b8::feed:0ff,2a02:6b8:0:1::feed:0ff'},
  {id:'adguardplain',ips:'94.140.14.140,94.140.14.141,2a10:50c0::1:ff,2a10:50c0::2:ff'},
  {id:'adguard',ips:'94.140.14.14,94.140.15.15,2a10:50c0::ad1:ff,2a10:50c0::ad2:ff'},
  {id:'controld',ips:'76.76.2.0,76.76.10.0,2606:1a40::0,2606:1a40:1::0'},
  {id:'controlduncensored',ips:'76.76.2.5,76.76.10.5,2606:1a40::5,2606:1a40:1::5'},
  {id:'opendns',ips:'208.67.222.222,208.67.220.220'},
  {id:'cira',ips:'149.112.121.10,149.112.122.10,2620:10a:80bb::10,2620:10a:80bc::10'},
  {id:'cleanbrowsing',ips:'185.228.168.9,185.228.169.9,2a0d:2a00:1::2,2a0d:2a00:2::2'}
];
function bootstrapSplitSelection(selected,storedIds,storedExtra,snapshot){
  if(selected&&snapshot===selected)return {mode:'choose',ids:String(storedIds||'').split(',').filter(Boolean),addresses:String(storedExtra||'')};
  var remaining=String(selected||'').split(',').filter(Boolean),ids=[];
  bootstrapLegacyPresets.concat(bootstrapPresets).forEach(function(p){var parts=p.ips.split(',');if(ids.indexOf(p.id)<0&&parts.every(function(x){return remaining.indexOf(x)>=0;})){ids.push(p.id);parts.forEach(function(x){remaining.splice(remaining.indexOf(x),1);});}});
  return {mode:selected?'choose':'default',ids:ids,addresses:remaining.join(', ')};
}
function bootstrapComposeSelection(ids,extra){
  var out=[],seen=Object.create(null);
  bootstrapPresets.forEach(function(p){if(ids.indexOf(p.id)>=0)p.ips.split(',').forEach(add);});
  String(extra||'').split(/[\s,]+/).filter(Boolean).forEach(add);
  function add(x){var key=x.toLowerCase();if(!seen[key]){seen[key]=true;out.push(key);}}
  return out.join(',');
}
// Match bootstrap_normalize_addresses; clientAddressKey has different rules for LAN addresses.
function bootstrapAddressValid(ip){
  if(/^(?:0|[1-9][0-9]{0,2})(?:\.(?:0|[1-9][0-9]{0,2})){3}$/.test(ip)){
    var parts=ip.split('.').map(Number);
    return parts[0]>0&&parts[0]!==127&&parts[0]<224&&parts.every(function(n){return n<=255;});
  }
  if(!/^[a-f0-9:]+$/i.test(ip)||ip.indexOf(':')<0)return false;
  try{
    var host=new URL('http://['+ip+']/').hostname;
    return host!=='[::]'&&host!=='[::1]';
  }catch(e){return false;}
}
function bootstrapDraftChanged(saved,draft,presetsChanged){
  if(saved.mode!==draft.mode)return true;
  if(draft.mode==='default')return false;
  return !!presetsChanged||
    saved.ids.slice().sort().join(',')!==draft.ids.slice().sort().join(',')||
    bootstrapComposeSelection([],saved.addresses)!==bootstrapComposeSelection([],draft.addresses);
}
function renderBootstrap(root,st){
  var selected=String(st.bootstrap_selected||''),saved=bootstrapSplitSelection(selected,st.bootstrap_preset_ids,st.bootstrap_extra,st.bootstrap_metadata_snapshot),draft=state.bootstrapDraft||saved;
  var knownIds=bootstrapPresets.map(function(p){return p.id;});
  var missingIds=draft.ids.filter(function(id){return knownIds.indexOf(id)<0;});
  var current=bootstrapComposeSelection(saved.ids,saved.addresses), changed=selected&&current.split(',').sort().join(',')!==selected.split(',').sort().join(',');
  var locked=!!state.busy||!!state.jobRunning;
  var mode=draft.mode;
  var modeButtons=[['default','По умолчанию'],['choose','Выбрать наборы и IP']].map(function(choice){
    return btn(choice[1],'cbi-button',function(){if(locked||state.busy||state.jobRunning||mode===choice[0])return;mode=choice[0];edit();},{
      'aria-pressed':mode===choice[0]?'true':'false','aria-describedby':'dm-bootstrap-mode-help',disabled:locked
    });
  });
  var input=E('input',{'class':'dm-input','id':'dm-bootstrap-extra','type':'text','placeholder':'1.1.1.1, 2606:4700:4700::1111','autocomplete':'off','spellcheck':'false','aria-describedby':'dm-bootstrap-extra-help'});
  input.value=draft.addresses||'';
  var controls=[], options=bootstrapPresets.map(function(p){
    var attrs={'type':'checkbox','value':p.id};if(draft.ids.indexOf(p.id)>=0)attrs.checked='';
    var checkbox=E('input',attrs),ips=p.ips.split(',');controls.push(checkbox);
    checkbox.addEventListener('change',edit);
    var ipv4=ips.filter(function(ip){return ip.indexOf(':')<0;}),ipv6=ips.length-ipv4.length;
    return E('label',{'class':'dm-bootstrap-option'},[checkbox,E('span',{'class':'dm-bootstrap-option-copy'},[
      E('strong',{},p.name),E('small',{},(ipv4.length?ipv4.length+' IPv4':'')+(ipv6?(ipv4.length?' · ':'')+ipv6+' IPv6':''))
    ])]);
  });
  missingIds.forEach(function(id){
    var checkbox=E('input',{'type':'checkbox','value':id,'checked':''});controls.push(checkbox);checkbox.addEventListener('change',edit);
    options.push(E('label',{'class':'dm-bootstrap-option is-missing'},[checkbox,E('span',{'class':'dm-bootstrap-option-copy'},[E('strong',{},'Недоступный набор: '+id),E('small',{},'Снимите отметку, чтобы сохранить свой список')])]));
  });
  var count=E('span',{'class':'dm-bootstrap-count','role':'status'});
  var modeHelp=E('span',{'class':'dm-mini','id':'dm-bootstrap-mode-help'});
  var notice=E('div',{'id':'dm-bootstrap-notice','role':'status'});
  var custom=E('div',{'class':'dm-bootstrap-custom'},[
    E('fieldset',{'class':'dm-bootstrap-fieldset'},[
      E('legend',{},'Готовые наборы'),E('div',{'class':'dm-bootstrap-options'},options)
    ]),
    E('div',{'class':'dm-bootstrap-extra'},[
      E('label',{'for':'dm-bootstrap-extra'},'Дополнительные IP-адреса'),
      input,E('div',{'class':'dm-mini','id':'dm-bootstrap-extra-help'},'Необязательно. Разделяйте IPv4 и IPv6 запятыми или пробелами. IPv6 используется только при наличии маршрута.')
    ])
  ]);
  var button, actions;
  function bootstrapFormDraft(){
    return {mode:mode,ids:controls.filter(function(c){return c.checked;}).map(function(c){return c.value;}),addresses:input.value};
  }
  function remember(){
    var next=bootstrapFormDraft();
    state.bootstrapDraft=bootstrapDraftChanged(saved,next,false)?next:null;
    return next;
  }
  function showNotice(kind,message){
    notice.hidden=!message;
    var result=managedFeedback('bootstrap',message,kind,function(){
      if(state.bootstrapNotice&&state.bootstrapNotice.text===message)state.bootstrapNotice=null;
    });
    notice.replaceChildren.apply(notice,result?[result]:[]);
  }
  function paintChoice(){
    var choosing=mode==='choose';
    modeButtons.forEach(function(button,index){var active=index===(choosing?1:0);button.setAttribute('aria-pressed',String(active));button.classList.toggle('active',active);});
    input.disabled=locked||!choosing;
    controls.forEach(function(c){c.disabled=locked||!choosing;});
    custom.hidden=!choosing;
    modeHelp.textContent=choosing?'Объедините наборы и при необходимости добавьте свои адреса.':'Используется встроенный список. Чтобы увидеть настройки, выберите «Выбрать наборы и IP».';
    var n=bootstrapComposeSelection(controls.filter(function(c){return c.checked;}).map(function(c){return c.value;}),input.value).split(',').filter(Boolean).length;
    count.hidden=!choosing;
    count.textContent='Выбрано '+n+' из 48 адресов';
    count.className='dm-bootstrap-count'+(n>48?' is-over':'');
    if(button){
      var editing=bootstrapDraftChanged(saved,bootstrapFormDraft(),false), applying=state.busySetting==='bootstrap';
      button.hidden=!editing&&!changed&&!applying;
      button.disabled=locked||button.hidden;
      button.textContent=applying?'Применяю…':editing?'Применить Bootstrap DNS':'Обновить адреса наборов';
      button.classList.toggle('cbi-button-action',editing||applying);
      button.classList.toggle('cbi-button-neutral',!editing&&!applying);
      if(actions)actions.hidden=count.hidden&&button.hidden;
    }
  }
  function edit(){if(locked)return;remember();paintChoice();state.bootstrapNotice=null;showNotice('','');}
  input.addEventListener('input',edit);paintChoice();
  if(state.bootstrapNotice)showNotice(state.bootstrapNotice.type,state.bootstrapNotice.text);
  else showNotice('','');
  function fail(text,focus){
    state.bootstrapNotice={type:'error',text:text};showNotice('error',text);
    if(focus&&focus.focus)focus.focus({preventScroll:true});
  }
  button=btn(state.busySetting==='bootstrap'?'Применяю…':'Применить Bootstrap DNS','cbi-button-action',function(){
    if(state.busy||state.jobRunning||!bootstrapDraftChanged(saved,bootstrapFormDraft(),changed))return;
    var request=remember(), value=request.mode, addresses=bootstrapComposeSelection(request.ids,request.addresses);
    if(value==='choose'&&request.ids.some(function(id){return knownIds.indexOf(id)<0;})){fail('Снимите отметку с недоступных наборов перед применением.',controls.find(function(c){return c.checked&&knownIds.indexOf(c.value)<0;}));return;}
    if(value==='choose'&&!addresses){fail('Выберите набор или укажите свои IP-адреса.',input);return;}
    if(value==='choose'&&addresses.split(',').length>48){fail('Можно выбрать не более 48 разных IP-адресов.',input);return;}
    var extra=bootstrapComposeSelection([],request.addresses);
    if(value==='choose'&&extra.split(',').some(function(ip){return ip&&!bootstrapAddressValid(ip);})){
      fail('Укажите корректные IPv4- или IPv6-адреса DNS-серверов без имён, URL и квадратных скобок.',input);return;
    }
    state.busy=true;state.busySetting='bootstrap';
    state.bootstrapNotice={type:'info',text:'Применяю Bootstrap DNS и проверяю выбранные DNS…'};renderDoH(root,window.dmState||{});
    callBootstrap(value==='default'?'default':'custom',value==='default'?'':addresses,value==='default'?'':request.ids.join(','),value==='default'?'':extra).then(awaitSettingResult).then(function(r){
      state.busy=false;state.busySetting='';
      if(r&&r.ok){state.bootstrapDraft=null;state.bootstrapNotice={type:'ok',text:'Bootstrap DNS сохранён.'};}
      else state.bootstrapNotice={type:'error',text:(r&&r.error)||'Не удалось применить Bootstrap DNS.'};
      return refresh(root,true);
    }).catch(function(err){state.busy=false;state.busySetting='';state.bootstrapNotice={type:'error',text:withRpcError('Не удалось получить результат Bootstrap DNS.',err)};renderDoH(root,window.dmState||{});});
  },{disabled:locked||!bootstrapDraftChanged(saved,bootstrapFormDraft(),changed),busy:state.busySetting==='bootstrap'});
  actions=E('div',{'class':'dm-bootstrap-actions'},[count,button]);
  paintChoice();
  input.addEventListener('keydown',function(ev){if(ev.key==='Enter'&&!button.hidden&&!button.disabled&&mode==='choose'){ev.preventDefault();button.click();}});
  var appliedNames=saved.ids.map(function(id){var preset=bootstrapPresets.find(function(p){return p.id===id;});return preset?preset.name:'Недоступный набор: '+id;});
  return card('Bootstrap DNS',[E('div',{'class':'dm-bootstrap-form'},[
    E('p',{'class':'dm-mini'},'Находит IP-адрес DoH-сервера перед защищённым подключением. Начальные запросы не шифруются и не меняют DNS-профиль.'),
    E('div',{'class':'dm-bootstrap-applied'},[
      E('span',{'class':'dm-bootstrap-kicker'},'Сейчас настроено'),
      E('strong',{},selected?'Свой список · '+selected.split(',').filter(Boolean).length+' IP':'По умолчанию'),
      appliedNames.length?E('span',{'class':'dm-mini'},appliedNames.join(' · ')):null,
      selected?E('details',{'class':'dm-bootstrap-saved'},[E('summary',{},'Сохранённые адреса'),E('code',{},selected.split(',').join(', '))]):null
    ].filter(Boolean)),
    changed?E('div',{'class':'dm-inline-msg info'},'Наборы обновились. До применения изменений используются прежние адреса.'):null,
    E('div',{'class':'dm-bootstrap-mode'},[E('strong',{},'Режим'),E('div',{'class':'dm-seg dm-bootstrap-mode-options','role':'group','aria-label':'Режим Bootstrap DNS'},modeButtons),modeHelp]),
    custom,
    actions,notice
  ].filter(Boolean))]);}
function appendUninstall(ch,root){
  var un=state.uninstall;
  if(un){
    ch.push(E('div',{'class':'dm-inline-msg '+(un.status==='failed'?'error':'info')},[
      E('strong',{},un.status==='done'?'Удаление завершено':un.status==='failed'?'Удаление не завершено':'Удаление DNS Manager'),
      E('p',{},un.message),
      un.output?E('pre',{},un.output):null
    ].filter(Boolean)));
  }
  ch.push(E('div',{'class':'dm-actions'},un&&un.status==='done'?[
    btn('Открыть LuCI','cbi-button-action',function(){window.location.href=L.url('admin/status/overview');})
  ]:[
    btn('Удалить DNS Manager','cbi-button-negative',function(){
      if(state.busy||state.jobRunning)return;
      confirmAction('Удалить DNS Manager?',[
        ['DNS','Функции менеджера будут отключены, стандартный DNS будет восстановлен.'],
        ['Интерфейс и пакеты','Интерфейс и установленные менеджером пакеты будут удалены, если они не используются сторонними настройками.']
      ],function(){if(rootAlive(root))uninstallManager(root);},'Подтвердить удаление',true);
    },{disabled:!!state.busy||!!state.jobRunning,'data-dm-uninstall-action':'1'})
  ]));
}
function dnscryptLatencyBadge(st,index){
  if(state.busy&&state.dnscryptDiagnosticKind==='test'&&!state.dnscryptDiagnosticResult)return badge('dm-off','Проверяю DNS…',true);
  var id=(st.dnscrypt_servers||[])[index], check=(st.dnscrypt_server_checks||{})[id];
  var checked=Number((st.dnscrypt_server_check_times||{})[id]||0), now=Number(st.dnscrypt_check_now||0);
  if(Number(st.dnscrypt_running)===1&&check&&checked>0){
    var fresh=now>=checked&&now-checked<=300, when=dateText(checked);
    if(check==='fail')return badge(fresh?'dm-bad':'dm-muted',(fresh?'недоступен':'старая проверка: не ответил')+' · '+when);
    if(/^OK:[0-9]+$/.test(String(check)))return badge(fresh?'dm-ok':'dm-muted',String(check).slice(3)+' мс'+(fresh?' · доступен · проверено ':' · старая проверка · ')+when);
  }
  var values=st.dnscrypt_server_latency||{}, value=values['manager-'+(index+1)];
  var time=(st.dnscrypt_server_latency_times||{})['manager-'+(index+1)];
  return Number(st.dnscrypt_running)===1&&value!=null&&/^\d+$/.test(String(value))
    ? badge('dm-muted',String(value)+' мс · замер DNSCrypt'+(time?' '+String(time).replace(',',', '):' · время неизвестно'))
    : badge('dm-muted','нет данных');
}
function dnscryptCurrentPool(st){
  if(Number(st.dnscrypt_auto_catalog)===1)return E('div',{'class':'dm-hint'},'Серверы подбирает DNSCrypt.');
  var servers=Array.isArray(st.dnscrypt_servers)?st.dnscrypt_servers:[];
  return servers.length?E('div',{'class':'dm-doh-list'},servers.map(function(id,index){
    return E('div',{'class':'dm-dnscrypt-server'},[E('span',{},dnscryptServerName(st,id)),dnscryptLatencyBadge(st,index)]);
  })):E('div',{'class':'dm-hint'},'DNS ещё не выбраны: примените профиль.');
}
function dnscryptOptions(st){
  return {protocol:state.dnscryptProtocol||st.dnscrypt_protocol||'mixed',strategy:state.dnscryptStrategy||st.dnscrypt_strategy||'wp2'};
}
function dnscryptOptionsChanged(st){
  var o=dnscryptOptions(st);
  return o.protocol!==(st.dnscrypt_protocol||'mixed')||o.strategy!==(st.dnscrypt_strategy||'wp2');
}
function dnscryptGoal(goal,st){
  var o=dnscryptOptions(st);return 'options:'+o.protocol+':'+o.strategy+':'+goal;
}
function dnscryptOptionsControls(root,st,render){
  var o=dnscryptOptions(st);
  function select(label,key,items,value){
    return E('label',{'class':'dm-mini'},[label,E('select',{'class':'cbi-input-select','disabled':(state.busy||state.jobRunning)?'':null,'change':function(ev){
      if(state.busy||state.jobRunning)return;
      state[key]=ev.target.value;render(root,st);
    }},items.map(function(item){var attrs={'value':item[0]};if(item[0]===value)attrs.selected='selected';return E('option',attrs,item[1]);}))]);
  }
  var descriptions={wp2:'Учитывает скорость и успешность ответов. При отказе может выбрать другой сервер из набора.',p2:'Случайный выбор из двух самых быстрых серверов.',p3:'Случайный выбор из трёх самых быстрых серверов.',p4:'Случайный выбор из четырёх самых быстрых серверов.',p5:'Случайный выбор из пяти самых быстрых серверов.',p6:'Случайный выбор из шести самых быстрых серверов.',ph:'Случайный выбор из быстрой половины доступных серверов.',first:'Запрос направляется самому быстрому доступному серверу по оценке DNSCrypt.',random:'Случайный выбор из всех доступных серверов.'};
  var primary=[['wp2','Умный выбор'],['first','Самый быстрый']];
  var other=[['p2','Из 2 быстрых'],['p3','Из 3 быстрых'],['p4','Из 4 быстрых'],['p5','Из 5 быстрых'],['p6','Из 6 быстрых'],['ph','Из быстрой половины'],['random','Случайный']];
  var selectedOther=other.filter(function(item){return item[0]===o.strategy;})[0];
  var moreOpen=state.dnscryptMoreOpen==null?!!selectedOther:state.dnscryptMoreOpen;
  function chooseStrategy(value){state.dnscryptStrategy=value;render(root,st);}
  function strategyButton(item){
    var active=o.strategy===item[0];
    return btn(item[1],'cbi-button'+(active?' active':''),function(){chooseStrategy(item[0]);},
      {disabled:active||!!state.busy||!!state.jobRunning,'aria-pressed':active?'true':'false'});
  }
  return E('div',{'class':'dm-hint dm-strategy-options'},[
    select('Протокол: ','dnscryptProtocol',[['mixed','DNSCrypt и DoH'],['native','Только DNSCrypt']],o.protocol),
    E('div',{'class':'dm-setting-title'},'Как выбирать DNS-сервер'),
    E('div',{'class':'dm-seg'},primary.map(strategyButton).concat([
      btn('Другие стратегии'+(selectedOther&&!moreOpen?' · '+selectedOther[1]:''),'cbi-button',function(){state.dnscryptMoreOpen=!moreOpen;render(root,st);},
        {'aria-expanded':moreOpen?'true':'false'})
    ])),
    moreOpen?E('div',{'class':'dm-seg dm-strategy-more'},other.map(strategyButton)):null,
    E('div',{'class':'dm-mini dm-strategy-description'},descriptions[o.strategy]||''),
    E('div',{'class':'dm-mini'},'DNSCrypt выбирает среди доступных серверов набора; порядок списка не задаёт приоритет. Изменения сохраняются при применении набора или профиля.')
  ].filter(Boolean));
}
function dnscryptPoolDraft(st){
  var current=Array.isArray(st.dnscrypt_servers)?st.dnscrypt_servers:[], base=current.join(','), draft;
  try{draft=JSON.parse(window.sessionStorage.getItem('dm-dnscrypt-pool')||'null');}catch(e){draft=state.dnscryptPoolDraft;}
  if(!draft||draft.base!==base||!Array.isArray(draft.items))draft={base:base,items:current.map(function(id){return {id:id,name:dnscryptServerName(st,id)};})};
  return draft;
}
function saveDnscryptPoolDraft(draft){state.dnscryptPoolDraft=draft;try{window.sessionStorage.setItem('dm-dnscrypt-pool',JSON.stringify(draft));}catch(e){}}
function dnscryptPoolRows(st,root){
  var draft=dnscryptPoolDraft(st),items=draft.items,active=Array.isArray(st.dnscrypt_servers)?st.dnscrypt_servers:[];
  if(!items.length)return E('p',{'class':'dm-mini'},'Добавьте серверы из каталога.');
  return E('div',{'class':'dm-pool-list'},items.map(function(item,index){
    function remove(){items.splice(index,1);saveDnscryptPoolDraft(draft);renderSlots(root,st);}
    var activeIndex=active.indexOf(item.id), result=activeIndex<0?badge('dm-muted','ещё не применён'):dnscryptLatencyBadge(st,activeIndex);
    return E('div',{'class':'dm-pool-row'},[
      E('div',{'class':'dm-pool-identity'},[E('span',{'class':'dm-pool-name'},item.name)]),
      E('div',{'class':'dm-pool-side'},[result,E('div',{'class':'dm-pool-controls'},[
        btn('Убрать','cbi-button-neutral',remove,{disabled:!!state.busy||!!state.jobRunning,'aria-label':'Убрать '+item.name})])])]);
  }));
}
function applyDnscryptPool(root,st){
  var ids=dnscryptPoolDraft(st).items.map(function(x){return x.id;});
  if(!ids.length||state.busy||state.jobRunning)return;
  state.busy=true;state.dnscryptDiagnostic='Применяю набор DNS…';state.dnscryptDiagnosticKind='action';renderSlots(root,st);
  callProfile(dnscryptGoal('pool:'+ids.join(','),st)).then(function(r){
    if(!r||!r.ok||r.job!=='profile')throw new Error((r&&r.error)||'Не удалось запустить применение.');
    state.jobRunning=true;pollJob(root,r.job,{mode:'server',origin:'slots'},function(ns,j){
      var ok=j&&j.status==='done'&&j.result==='ok';
      if(ok){try{window.sessionStorage.removeItem('dm-dnscrypt-pool');}catch(e){}state.dnscryptPoolDraft=null;}
      state.busy=false;state.dnscryptDiagnostic=ok?'Набор DNS применён.':('Не удалось применить набор. '+stripAnsi(String(j&&j.output||'')));
      state.dnscryptDiagnosticKind='action';renderSlots(root,ns||window.dmState||{});
    });
  }).catch(function(err){state.busy=false;state.dnscryptDiagnostic=withRpcError('Не удалось применить набор.',err);renderSlots(root,window.dmState||{});});
}
function dnsQueryModeControl(root,st){
  var mode=st.dnsmasq_query_mode;
  var title={parallel:'Параллельно',ordered:'По порядку',adaptive:'Автовыбор dnsmasq',conflict:'Оба режима включены вне менеджера',unknown:'Не удалось определить'}[mode]||'—';
  var help={parallel:'Запрос уходит всем подходящим серверам. Возвращается первый ответ.',
    ordered:'Сначала первый подходящий сервер, затем следующие при отказе. Если первый не отвечает, запрос может идти дольше.',
    adaptive:'dnsmasq сам выбирает один из подходящих серверов.',
    conflict:'Выберите один режим, чтобы убрать конфликт настроек.'};
  var pool=orderedSlots(st.slots,savedSlotOrder(st)).filter(function(d){return /^[1-6]$/.test(String(d.slot))&&d.id&&d.port&&(!d.domains||String(d.use_general)==='1');});
  var locked=!!state.busy||!!state.jobRunning||st.doh!=='yes'||mode==='unknown';
  var choices=E('div',{'class':'dm-seg','role':'group','aria-label':'Режим опроса dnsmasq'},[
    ['parallel','Параллельно'],['ordered','По порядку']
  ].map(function(item){
    return btn(item[1],mode===item[0]?'cbi-button active':'cbi-button',function(){
      if(locked||mode===item[0]||state.busy||state.jobRunning)return;
      confirmAction('Сменить режим опроса DNS?',[['Сейчас',title],['Будет',item[1]],['Перезапуск','dnsmasq ненадолго перезапустится. Привязки доменов сохранятся.']],function(){
        state.busy=true;state.pageNotice.doh='Применяю режим опроса…';render(root,window.dmState||{});
        callDnsQueryMode(item[0]).then(awaitSettingResult).then(function(r){
          state.busy=false;
          state.pageNotice.doh=r&&r.ok?'Режим опроса применён.':(r&&r.error)||'Не удалось применить режим опроса.';
          state.dohNoticeType=r&&r.ok?'ok':'error';refresh(root,true);
        }).catch(function(err){
          state.busy=false;state.dohNoticeType='error';state.pageNotice.doh=withRpcError('Не удалось подтвердить смену режима.',err);refresh(root,true);
        });
      });
    },{disabled:locked,'aria-pressed':mode===item[0]?'true':'false'});
  }));
  return E('section',{'class':'dm-strategy-options'},[
    row('Режим опроса dnsmasq',badge(mode==='conflict'?'dm-warn':'dm-info',title)),
    choices,
    E('p',{'class':'dm-mini'},help[mode]||'Сначала запустите HTTPS DNS Proxy.'),
    E('p',{'class':'dm-mini'},pool.length>1?'Очередь в режиме «По порядку»: '+pool.map(function(d){return 'DNS '+d.slot;}).join(' → ')+'. Меняется во вкладке «DNS-серверы».':
      'Разница заметна, только если для запроса подходят два сервера или больше.'),
    E('p',{'class':'dm-mini'},'Кэш и отдельные правила доменов имеют приоритет.')
  ]);
}
function dnsPoolInfo(st,root){
  var isCrypt=st.dnscrypt_engine==='dnscrypt-proxy2';
  if(isCrypt&&Number(st.dnscrypt_auto_catalog)===1)return [row('Общий набор DNS',E('span',{},'Официальный каталог DNSCrypt')),E('p',{'class':'dm-mini'},'Серверы без фильтрации выбирает DNSCrypt; их текущая доступность здесь не показана.')];
  var known=isCrypt?Array.isArray(st.dnscrypt_servers):Array.isArray(st.slots);
  var count=!known?null:isCrypt?st.dnscrypt_servers.length:
    st.slots.filter(function(slot){return slot&&/^[1-6]$/.test(String(slot.slot||''))&&!!slot.id&&!!slot.port;}).length;
  // Unassigned system instances are not necessarily the dnsmasq upstream pool.
  if(!isCrypt&&count===0&&Array.isArray(st.doh_instances)&&st.doh_instances.length)count=null;
  var content=!isCrypt?[
    row('DNS Manager',count===null?badge('dm-muted','Нет данных о выбранном наборе'):E('span',{},'Настроено в общем наборе: '+count)),
    E('p',{'class':'dm-mini'},'Настроенные серверы не обязательно отвечают. Проверка доступности запускается отдельно.')
  ]:[row('Общий набор DNS',E('span',{},count===null?'Нет данных о выбранном наборе':'Выбрано в DNS Manager: '+count)),
    E('p',{'class':'dm-mini'},'Число показывает сохранённый выбор DNS Manager, а не текущую доступность серверов. При изменениях вне DNS Manager настройки службы могут отличаться.')];
  if(count===1)content.push(E('p',{'class':'dm-inline-msg info'},'В выбранном наборе один DNS-сервер: резервного сервера в этом наборе нет.'+(isCrypt?' Добавьте ещё один и примените набор.':'')));
  if(!isCrypt&&root&&st.dnsmasq_query_mode)content.push(dnsQueryModeControl(root,st));
  else if(!isCrypt){
    var balance=st.dnsmasq_allservers;
    content.push(row('Режим опроса dnsmasq',balance==='on'?badge('dm-info','Параллельно · первый ответ'):balance==='off'?E('span',{},'Обычно один сервер · есть переключение между серверами'):badge('dm-muted','нет данных')));
    content.push(E('p',{'class':'dm-mini'},balance==='on'?'Если ответа нет в кэше, dnsmasq отправляет перенаправляемый запрос всем подходящим серверам и возвращает первый ответ.':'Это настройка dnsmasq, а не проверка доступности серверов.'));
  }
  return content;
}
function currentDnsCheckNotice(test){
  if(!test)return null;
  var running=test.status==='RUNNING', success=test.status==='DONE'&&(!test.result||test.result==='ok');
  if(success&&!test.message)return null;
  var message=running?'Проверка текущих DNS…':test.message||
    (test.status==='UNKNOWN'?'Результат проверки пока неизвестен.':test.total===0?'Текущих DNS для проверки нет.':'Проверка текущих DNS завершилась с ошибками.');
  return E('div',{'class':'dm-inline-msg dm-current-test-notice '+(running||success?'info':'error')},[message]);
}
function dnsproxyDraft(st){
  var rev=st.dnscrypt_engine==='dnsproxy'?st.dnsproxy_revision:(st.dnscrypt_engine||'https-dns-proxy');
  var d=state.dpDraft;
  if(!d||d.rev!==rev){
    var servers=(st.dnsproxy_servers||[]).join('\n'), strategy=st.dnsproxy_mode||'load_balance';
    d=state.dpDraft={rev:rev,raw:servers,base:servers,strategy:strategy,oldStrategy:strategy,profile:'custom'};
  }
  return d;
}
function dnsproxyLines(d){
  return d.raw.split(/\r?\n/).map(function(v){return v.trim();}).filter(Boolean);
}
function dnsproxyLabel(addr){
  if(/^sdns:\/\//i.test(addr))return 'DNS-штамп';
  return addr.replace(/^(https|h3):\/\/([^/]+)\/.*/i,'$1://$2');
}
function dnsproxyAction(root,st,d){
  if(state.busy||state.jobRunning)return;
  var list=dnsproxyLines(d), active=st.dnscrypt_engine==='dnsproxy', profile=d.profile;
  var request=profile==='custom'?list.join('\n'):'';
  var rows=[['Серверы',profile==='custom'?list.map(dnsproxyLabel).join(', '):profileName(profile)+' · до 6 DoH из каталога'],
    ['Режим',d.strategy==='parallel'?'Каждый запрос отправляется всем выбранным серверам.':'Балансировка между выбранными серверами.']];
  if(!active)rows.unshift(['Смена движка','Профили, слоты и привязки текущего движка будут сброшены.']);
  if(profile==='custom'&&list.some(function(url){return !/^(?:https|h3|tls|quic|sdns):\/\//i.test(url);}))
    rows.push(['Без шифрования','В наборе есть обычный DNS. Он может получить запросы устройств.']);
  rows.push(['Проверка','Нужен ответ хотя бы одного сервера. При ошибке переключения прежние настройки будут восстановлены.']);
  var strategy=d.strategy, expected=d.rev;
  confirmAction(active?'Применить набор dnsproxy?':'Перейти на AdGuard dnsproxy?',rows,function(){
    if(state.busy||state.jobRunning)return;
    state.busy=true;state.engineNoticeType='info';state.engineNotice='Проверяю набор dnsproxy…';
    render(root,window.dmState||st);
    callSwitchEngine('dnsproxy','verify',request,strategy,profile,expected).then(function(r){
      if(!r||!r.ok||r.job!=='engine')throw new Error((r&&r.error)||'Не удалось запустить настройку dnsproxy.');
      watchEngine(root);
    }).catch(function(err){
      state.busy=false;state.engineNoticeType='error';state.engineNotice=String(err.message||err);
      render(root,window.dmState||st);
    });
  },active?'Применить':'Переключить');
}
function dnsproxyEditor(root,st){
  var d=dnsproxyDraft(st),active=st.dnscrypt_engine==='dnsproxy',busy=!!state.busy||!!state.jobRunning;
  var input=E('textarea',{'class':'dm-input','style':'width:100%;max-width:100%;min-height:6em;resize:vertical;box-sizing:border-box','rows':4,'maxlength':4000,'spellcheck':'false','autocomplete':'off','aria-label':'Серверы dnsproxy','placeholder':'tls://dns.quad9.net\nquic://unfiltered.adguard-dns.com'});
  input.value=d.raw;input.disabled=busy;
  var profile=E('select',{'class':'dm-input','aria-label':'Источник серверов'},[['custom','Свой набор']].concat(PROFILE.filter(function(p){return p[0]!=='dnssec';})).map(function(p){return E('option',{'value':p[0]},p[1]);}));
  profile.value=d.profile;profile.disabled=busy;
  var mode=E('select',{'class':'dm-input','aria-label':'Режим dnsproxy'},[E('option',{'value':'load_balance'},'Балансировка'),E('option',{'value':'parallel'},'Параллельно')]);
  mode.value=d.strategy;mode.disabled=busy;
  var hint=E('p',{'class':'dm-mini'}),note=E('div',{'role':'status','aria-live':'polite'});
  var apply=btn(active?'Применить набор':'Включить dnsproxy','cbi-button-action',function(){dnsproxyAction(root,st,d);});
  var check=btn('Проверить набор','cbi-button-neutral',function(){
    if(state.dpChecking||busy)return;
    var list=dnsproxyLines(d), done=0, results=[];
    state.dpChecking=true;input.disabled=true;mode.disabled=true;profile.disabled=true;sync();
    function finish(){
      state.dpChecking=false;input.disabled=busy;mode.disabled=busy;profile.disabled=busy;sync();
      note.className='dm-inline-msg '+(results.some(function(v){return v.ok;})?'info':'error');
      note.textContent=results.map(function(v,i){return (i+1)+': '+(v.ok?v.latency_ms+' мс':v.error||'нет ответа');}).join(' · ');
    }
    function next(){
      if(done===list.length||!note.isConnected){finish();return;}
      note.textContent='Проверяю сервер '+(done+1)+' из '+list.length+'…';
      callProbeUpstream(list[done++]).then(function(r){results.push(r||{});},function(){results.push({error:'ошибка проверки'});}).then(next);
    }
    next();
  });
  function sync(){
    var list=dnsproxyLines(d),manual=d.profile==='custom',invalid=manual&&(!list.length||list.length>6);
    input.hidden=!manual;check.hidden=!manual;
    hint.textContent=manual?(list.length>6?'В наборе может быть не больше шести серверов.':'По одному адресу в строке, до шести. IP с портом, udp://, tcp://, tls://, quic://, https://, h3:// или sdns://. Без схемы используется UDP.'):'Из профиля выбираются первые шесть DoH-адресов каталога. Набор проверяется до применения.';
    apply.hidden=active&&manual&&d.base===list.join('\n')&&d.strategy===d.oldStrategy;
    apply.disabled=check.disabled=busy||invalid||!!state.dpChecking;
  }
  input.addEventListener('input',function(){d.raw=input.value;note.textContent='';note.className='';sync();});
  mode.addEventListener('change',function(){d.strategy=mode.value;sync();});
  profile.addEventListener('change',function(){d.profile=profile.value;note.textContent='';note.className='';sync();});
  sync();
  return card('AdGuard dnsproxy',[
    active?row('Процесс',badge(Number(st.dnsproxy_running)===1?'dm-ok':'dm-bad',Number(st.dnsproxy_running)===1?'запущен':'остановлен')):null,
    E('div',{'class':'dm-actions'},[profile,mode]),hint,input,
    E('div',{'class':'dm-actions'},[check,apply]),note,
    currentRoute()!=='doh'&&state.engineNotice?E('div',{'class':'dm-inline-msg '+(state.engineNoticeType||'info')},state.engineNotice):null
  ].filter(Boolean));
}
function dnsproxyCatalogItem(d,root){
  var draft=dnsproxyDraft(window.dmState||{}),list=dnsproxyLines(draft),addr=String(d.url||'');
  var canonical=addr.replace(/^https:\/\/(\[[^\]]+\]|[^/:]+)\//i,'https://$1:443/');
  var index=list.findIndex(function(v){return v===addr||v===canonical;}), chosen=index>=0;
  var feedback=E('div',{'class':'dm-catalog-status','role':'status'});
  var probe=btn('Проверить','cbi-button-neutral',function(){
    if(state.dpChecking)return;
    state.dpChecking=true;probe.disabled=true;feedback.textContent='Проверка…';
    callProbeUpstream(addr).then(function(r){feedback.textContent=r&&r.ok?r.latency_ms+' мс':r&&r.error||'Нет ответа';},function(){feedback.textContent='Ошибка проверки';}).finally(function(){state.dpChecking=false;probe.disabled=false;});
  },{disabled:!!state.busy});
  return E('div',{'class':'dm-card dm-catalog-item'},[
    E('h4',{},catalogDisplayName(d)),E('div',{'class':'dm-meta'},catName(d.category)),
    E('div',{'class':'dm-catalog-address'},dnsproxyLabel(addr)),feedback,
    E('div',{'class':'dm-catalog-controls'},[probe,btn(chosen?'Убрать из набора':'Добавить в набор','cbi-button-neutral'+(chosen?' active':''),function(){
      if(chosen)list.splice(index,1);else list.push(addr);
      draft.raw=list.join('\n');draft.profile='custom';renderCatalog(root);
    },{disabled:!!state.busy||!addr||(!chosen&&list.length>=6)})])
  ]);
}

function advancedUpstreamPanel(){
  var input=E('input',{'class':'dm-input','type':'text','maxlength':'640','autocomplete':'off','spellcheck':'false','aria-label':'Адрес DNS-сервера','placeholder':'Например, tls://dns.google'});
  var feedback=E('div',{'role':'status','aria-live':'polite'});
  var button=btn('Проверить сервер','cbi-button-action',run);
  var pending=false;
  function show(message,type){
    feedback.textContent=message;
    feedback.className='dm-inline-msg '+type;
  }
  function run(){
    if(pending)return;
    var upstream=String(input.value||'').trim();
    if(!upstream){show('Введите адрес DNS-сервера.','error');input.focus();return;}
    pending=true;button.disabled=true;input.disabled=true;button.setAttribute('aria-busy','true');
    show('Проверяю ответ через dnsproxy…','info');
    callProbeUpstream(upstream).then(function(r){
      if(r&&r.ok){show('DNS отвечает · '+r.latency_ms+' мс','ok');return;}
      show(r&&r.error||'Не удалось проверить DNS.','error');
    }).catch(function(){show('Роутер не вернул результат проверки.','error');}).finally(function(){
      pending=false;button.disabled=false;input.disabled=false;button.removeAttribute('aria-busy');
    });
  }
  input.addEventListener('keydown',function(ev){if(ev.key==='Enter'){ev.preventDefault();run();}});
  input.addEventListener('input',function(){feedback.textContent='';feedback.className='';});
  return foldSection('dnsproxy-preview','AdGuard dnsproxy · тест протоколов',E('div',{},[
    E('p',{'class':'dm-mini'},'IPv4/IPv6, UDP, TCP, DoT, DoQ, DoH, DoH3 и DNS-штампы. Проверяется один сервер; DNS устройств не меняется.'),
    E('div',{'class':'dm-actions dm-diagnostic-controls'},[input,button]),feedback
  ]),'dm-advanced-dns-preview');
}
function renderDoH(root,st){
  var e=root.querySelector('#dm-doh');if(!e)return;e.innerHTML='';
  var uninstall=root.querySelector('#dm-uninstall');
  if(uninstall){uninstall.innerHTML='';var danger=[E('p',{'class':'dm-mini'},'Удаляет менеджер и возвращает стандартный DNS. Для временного отключения используйте кнопку в блоке профилей.')];appendUninstall(danger,root);uninstall.appendChild(card('Удаление DNS Manager',danger,'dm-uninstall-card'));}
  var engine=st.dnscrypt_engine==='dnsproxy'?'dnsproxy':st.dnscrypt_engine==='dnscrypt-proxy2'?'dnscrypt-proxy2':(Number(st.engine_installed)===0?'none':'https-dns-proxy');
  function engineChoice(id,title,description){
    var selected=engine===id;
    var attrs={'type':'button','class':'dm-engine-choice'+(selected?' dm-engine-selected':''),'aria-pressed':selected?'true':'false','click':function(){if(selected||state.busy||state.jobRunning)return;if(id==='dnsproxy'){state.dpOpen=!state.dpOpen;renderDoH(root,st);return;}state.dpOpen=false;switchEngine(id,root);}};
    if(selected||state.busy||state.jobRunning)attrs.disabled=true;
    return E('button',attrs,[
      E('span',{'class':'dm-engine-choice-head'},[E('strong',{},title),selected?badge('dm-ok','выбран'):E('span',{'class':'dm-engine-choice-action'},id==='dnsproxy'?(state.dpOpen?'Свернуть':'Настроить'):engine==='none'?'Установить':'Выбрать')]),
      E('span',{'class':'dm-mini'},description)
    ]);
  }
  e.appendChild(card('DNS-движок',[
    E('p',{'class':'dm-hint'},engine==='none'?'Выберите и установите DNS-движок, затем настройте профиль.':'При смене движка профили, слоты и привязки сбрасываются.'),
    E('div',{'class':'dm-engine-choices'},[
      engineChoice('https-dns-proxy','HTTPS DNS Proxy','Отдельные DNS-слоты и привязки устройств.'),
      engineChoice('dnscrypt-proxy2','DNSCrypt Proxy 2','Один процесс и общий набор DNS-серверов.'),
      engineChoice('dnsproxy','AdGuard dnsproxy','UDP, TCP, DoT, DoQ, DoH, DoH3 и DNSCrypt в одном наборе.')
    ]),
    state.engineNotice&&!(state.engineNoticeType==='setup'&&(engine==='dnscrypt-proxy2'?yes(st.dnscrypt_running):st.doh==='yes'))?E('div',{'class':'dm-inline-msg '+(state.engineNoticeType==='setup'?'info':state.engineNoticeType||'info')+(state.busy&&state.engineNoticeType==='info'?' dm-pending':''),'role':state.busy&&state.engineNoticeType==='info'?'status':null},state.engineNotice):null,
    engine==='dnsproxy'||state.dpOpen?null:state.advancedUpstreamPanel||(state.advancedUpstreamPanel=advancedUpstreamPanel())
  ].filter(Boolean)));
  resumeEngine(root);
  if(engine==='dnsproxy'||state.dpOpen){
    if(Number(st.dnsproxy_available)===0)e.appendChild(card('AdGuard dnsproxy',[E('p',{'class':'dm-hint'},'Для работы нужны пакеты dnsproxy и bind-dig. Установите их в OpenWrt, оставив отдельную службу dnsproxy выключенной.')]));
    else e.appendChild(dnsproxyEditor(root,st));
    if(engine==='dnsproxy')return;
  }
  if(engine==='none'){
    return;
  }
  if(st.dnscrypt_engine==='dnscrypt-proxy2'){
    var servers=Array.isArray(st.dnscrypt_servers)?st.dnscrypt_servers:[];
    var selectedServer=String(st.dnscrypt_selected_server||''), auto=Number(st.dnscrypt_auto_catalog)===1;
    var active=Number(st.dnscrypt_running)===1, locked=!!state.busy||!!state.jobRunning;
    var diagnostic=state.dnscryptDiagnosticKind==='test'?state.dnscryptDiagnosticResult:null;
    var runningTest=state.dnscryptDiagnosticKind==='test'&&state.busy&&!diagnostic;
    function tile(label,value){return E('div',{'class':'dm-crypt-status-tile'},[E('span',{'class':'dm-mini'},label),value]);}
    var answer=runningTest?badge('dm-muted','проверяются…'):diagnostic==='ok'?badge('dm-ok','проверка пройдена'):diagnostic==='waiting'?badge('dm-muted','ожидание сети'):diagnostic==='error'?badge('dm-bad','проверка с ошибкой'):badge('dm-muted','не проверены в этом сеансе');
    var details=[E('div',{'class':'dm-crypt-summary'},[
      tile('Процесс',badge(active?'dm-ok':'dm-bad',active?'запущен':'остановлен')),
      tile('Ответы DNS',answer)
    ])];
    if(yes(st.watchdog))details.push(row('Автопроверка DNSCrypt',dnscryptAutoCheckNode(st)));
    if(!auto&&servers.length)details.push(foldSection('crypt-current-pool','Текущие серверы',dnscryptCurrentPool(st),'dm-crypt-pool-info'));
    details.push(E('div',{'class':'dm-actions'},[
      btn(runningTest?'Проверяю DNS…':'Проверить DNS','cbi-button-action',function(){dnscryptDiagnostic(root,false);},{disabled:locked,busy:runningTest})
    ]));
    if(state.dnscryptDiagnostic){var diagnosticView=dnscryptDiagnosticView();if(diagnosticView)details.push(diagnosticView);}
    var cryptSignature=JSON.stringify([active,selectedServer,activeProfileId(st),auto,servers.length,runningTest,diagnostic]);
    e.appendChild(card('DNSCrypt Proxy 2',details,'dm-crypt-status-card'+(state.dnscryptVisualSignature!==cryptSignature?' dm-crypt-status-new':'')));
    state.dnscryptVisualSignature=cryptSignature;
    return;
  }
  var rr=resolverRows(st,root), rows=rr[0], count=rr[1];
  var ch=[];
  var dohInstalled=st.engine_installed!=null&&Number(st.engine_installed)>0, dohInstances=Array.isArray(st.doh_instances)?st.doh_instances:null;
  ch.push(row('https-dns-proxy',st.engine_installed==null?badge('dm-muted','нет данных'):dohInstalled?badge('dm-ok','пакет установлен'):badge('dm-off','пакет не установлен')));
  ch.push(row('Порты DoH',dohInstances&&dohInstances.length?E('span',{},'Слушают '+dohInstances.filter(function(x){return x&&Number(x.running)===1;}).length+' из '+dohInstances.length):st.doh==='yes'?badge('dm-ok','есть активные порты'):dohInstalled?badge('dm-muted','нет активных портов'):badge('dm-muted','нет сведений об активных портах')));
  ch=ch.concat(dnsPoolInfo(st,root));
  if(count)ch.push(foldSection('hdp-current-pool','Текущие серверы',E('div',{'class':'dm-doh-list'},rows)));
  else ch.push(row('Текущие серверы',badge('dm-muted','не настроены')));
  ch.push(E('div',{'class':'dm-actions'},[
    btn('Вернуть начальные серверы','cbi-button-neutral',function(){resetDnsCore(root,'default');},{disabled:!!state.busy||!!state.jobRunning}),
    btn(state.currentTest&&state.currentTest.status==='RUNNING'?'Проверяю…':'Проверить текущие DNS','cbi-button-action',function(){testCurrent(root);},{disabled:!!state.busy||!!state.jobRunning,busy:!!(state.currentTest&&state.currentTest.status==='RUNNING')})
  ]));
  var t=state.currentTest;
  ch.push(row('Ответы DNS',!t?badge('dm-muted','не проверены в этом сеансе'):t.status==='RUNNING'?badge('dm-muted','проверяются'):t.status==='DONE'&&t.result==='ok'?badge('dm-ok','последняя проверка пройдена'):t.status==='FAILED'||t.status==='DONE'?badge('dm-warn','последняя проверка с ошибками'):badge('dm-muted','результат неизвестен')));
  var testNotice=currentDnsCheckNotice(t);
  if(testNotice)ch.push(testNotice);
  var fm=forceMode(st);
  var forceButtons=E('div',{'class':'dm-seg dm-force-seg'},[
    btn('Авто (рекомендуется)',fm==='auto'?'active cbi-button':'cbi-button',function(){setForceMode('auto',root);},{disabled:!!state.busy||!!state.jobRunning||fm==='auto',busy:pendingSettingChoice('force',1),'aria-pressed':fm==='auto'?'true':'false'}),
    btn('Выключено',fm==='off'?'active cbi-button':'cbi-button',function(){setForceMode('off',root);},{disabled:!!state.busy||!!state.jobRunning||fm==='off',busy:pendingSettingChoice('force',0),'aria-pressed':fm==='off'?'true':'false'})
  ]);
  var encryptedEnabled=yes(st.encrypted_dns);
  var encryptedButtons=E('div',{'class':'dm-seg dm-force-seg'},[
    btn('Включено',encryptedEnabled?'active cbi-button':'cbi-button',function(){setSetting('encrypted_dns',1,root);},{disabled:!!state.busy||!!state.jobRunning||encryptedEnabled,busy:pendingSettingChoice('encrypted_dns',1),'aria-pressed':encryptedEnabled?'true':'false'}),
    btn('Выключено',!encryptedEnabled?'active cbi-button':'cbi-button',function(){setSetting('encrypted_dns',0,root);},{disabled:!!state.busy||!!state.jobRunning||!encryptedEnabled,busy:pendingSettingChoice('encrypted_dns',0),'aria-pressed':!encryptedEnabled?'true':'false'})
  ]);
  var steer=st.force_owner==='steer', forceLabel=forceDisplay(st);
  var dnsPolicies=[E('section',{'class':'dm-dns-policy'},[
    E('div',{'class':'dm-row'},[
      E('strong',{'class':'dm-label'},'Принудительный DNS'),
      badge(forceLabel.kind,forceLabel.text)
    ]),
    E('p',{'class':'dm-mini'},'Перенаправляет обычный DNS устройств (TCP и UDP, порт 53) на DNS роутера. В режиме «Авто» учитывает активный перехват Steer.'),
    forceButtons,
    E('p',{'class':'dm-mini dm-dns-policy-note'},'Штатная схема HTTPS DNS Proxy с портами 53 и 853 может сама отклонять внешний DNS на 853.')
  ]),E('section',{'class':'dm-dns-policy'},[
    E('div',{'class':'dm-row'},[
      E('strong',{'class':'dm-label'},'Блокировка внешнего DNS на 853'),
      badge(encryptedEnabled?'dm-ok':'dm-off',encryptedEnabled?'в настройках включено':'в настройках выключено')
    ]),
    E('p',{'class':'dm-mini'},'Отклоняет внешний DoT (TCP) и DoQ (UDP) на порту 853. Работает независимо от принудительного DNS.'),
    encryptedButtons,
    settingFeedback('','encrypted_dns'),
    E('p',{'class':'dm-mini dm-dns-policy-note'},'Подсказки Firefox и Частному узлу iCloud не перекрывают произвольный DoH на HTTPS/443. Выключение не удаляет сторонние правила.')
  ].filter(Boolean))];
  ch.push(E('div',{'class':'dm-dns-policies'},dnsPolicies));
  if(st.force_both){
    ch.push(E('div',{'class':'dm-force-external'},'Принудительный DNS обнаружен одновременно с внешним перехватом. Источник: '+shortVal(st.force_source)+'. При переключении DNS Manager приведёт общую конфигурацию forced-DNS к своей схеме.'));
  } else if(st.force_owner==='external'){
    ch.push(E('div',{'class':'dm-force-external'},'Обнаружен внешний перехват DNS. Его источник не определён. Переключение выше может изменить правила принудительного DNS.'));
  } else if(steer){
    ch.push(E('div',{'class':'dm-inline-msg info'},'Steer перехватывает DNS :53. DNS Manager не создаёт второй перехват. Выключение настройки DNS Manager не отключает перехват Steer.'));
  } else if(Number(st.steer_running)===1 && Number(st.steer_dns_active)!==1){
    ch.push(E('div',{'class':'dm-inline-msg info'},'Steer запущен, но активный перехват DNS :53→:5300 не обнаружен. Поэтому DNS Manager не считает Steer владельцем forced-DNS и сохраняет обычную схему принудительного DNS.'));
  }
  if(state.pageNotice.doh){
    var dohNotice=state.pageNotice.doh;
    ch.push(managedFeedback('doh-result',dohNotice,state.dohNoticeType||'info',function(){if(state.pageNotice.doh===dohNotice){state.pageNotice.doh='';state.dohNoticeType='';}}));
  }
  e.appendChild(card('DNS over HTTPS',ch));
  e.appendChild(renderBootstrap(root,st));
}

function slotLabel(slot){var m={'1':'DNS 1','2':'DNS 2','3':'DNS 3','4':'DNS 4','5':'DNS 5','6':'DNS 6','RU':'Региональный DNS'};return m[slot]||('DNS '+slot);}
function slotCurrentName(slot){var st=window.dmState||{};for(var i=0;i<(st.slots||[]).length;i++){if(String(st.slots[i].slot)===String(slot))return st.slots[i].name||st.slots[i].id||'не назначен';}return 'не назначен';}
function assignedSlotInfo(id,excludeSlot){
  var st=window.dmState||{},out=null;
  (st.slots||[]).forEach(function(d){
    if(d&&d.id===id&&String(d.slot)!==String(excludeSlot))out={slot:String(d.slot||''),name:d.name||id,port:String(d.port||'')};
  });
  return out;
}
function assign(id,slot,root,nextName){
  if(state.busy)return;
  var noticeKey=currentRoute()==='doh'?'doh':'slots';
  var occupied=assignedSlotInfo(id,slot);
  if(occupied){
    state.pageNotice[noticeKey]='DNS «'+(nextName||id)+'» уже назначен в '+slotLabel(occupied.slot)+(occupied.port?' · 127.0.0.1:'+occupied.port:'')+'. Сначала освободите тот слот.';
    render(root,window.dmState||{});
    return;
  }
  var current=slotCurrentName(slot),next=nextName||id;
  if(current===next)return;
  confirmAction('Подтвердить назначение DNS',[['Слот',slotLabel(slot)],['Сейчас',current],['Новый DNS',next]],function(){
    state.busy=true;state.pageNotice[noticeKey]='Назначаю «'+slotLabel(slot)+'»…';render(root,window.dmState||{});
    callSlot(slot,id).then(awaitSettingResult).then(function(r){
      state.busy=false;
      if(r&&r.ok){setAction(true,slotLabel(slot)+': «'+next+'».');state.pageNotice[noticeKey]='DNS назначен в '+slotLabel(slot)+'.';}
      else{setAction(false,(r&&r.error)||'DNS не удалось применить.');state.pageNotice[noticeKey]=(r&&r.error)||'DNS не удалось применить.';}
      refresh(root,true);
    }).catch(function(){state.busy=false;setAction(false,'DNS не удалось применить.');state.pageNotice[noticeKey]='DNS не удалось применить.';refresh(root,true);});
  });
}
function saveSlotDomains(slot,input,general,root){
  if(state.busy||!input)return;
  var raw=String(input.value||'');
  var value=raw.replace(/\r/g,'').split(/[\s,]+/).filter(Boolean).join(',');
  state.slotDomainDrafts=state.slotDomainDrafts||{};
  state.slotDomainDrafts[String(slot)]=raw;
  state.slotGeneralDrafts=state.slotGeneralDrafts||{};
  var useGeneral=value&&general.checked?1:0;
  state.slotGeneralDrafts[String(slot)]=useGeneral;
  state.busy=true;
  state.pageNotice.slots='';localOperationFeedback('slot-domains','Применяю список доменов для '+slotLabel(slot)+'…','info',String(slot));
  renderSlots(root,window.dmState||{});
  callSlotDomains(slot,value,useGeneral).then(awaitSettingResult).then(function(r){
    state.busy=false;
    if(r&&r.ok){
      delete state.slotDomainDrafts[String(slot)];
      delete state.slotGeneralDrafts[String(slot)];
      setAction(true,'Домены для '+slotLabel(slot)+' сохранены.');
      localOperationFeedback('slot-domains','Маршруты доменов для '+slotLabel(slot)+' обновлены.','ok',String(slot));
    }else{
      var msg=(r&&r.error)||'Не удалось применить домены.';
      setAction(false,msg);localOperationFeedback('slot-domains',msg,'error',String(slot));
    }
    refresh(root,true);
  }).catch(function(err){
    state.busy=false;
    var msg=withRpcError('Не удалось применить домены.',err);
    setAction(false,msg);localOperationFeedback('slot-domains',msg,'error',String(slot));refresh(root,true);
  });
}
function refreshDeviceDnsPanels(root){
  return callLanDevices().then(function(v){
    if(!v||v.ok===false)throw new Error((v&&v.error)||'список устройств недоступен');
    window.dmLanDevices=v;
    state.lanDevicesMessage='';
    renderDeviceDns(root,window.dmState||{});
  }).catch(function(err){
    state.lanDevicesMessage=withRpcError('Не удалось обновить список устройств.',err);
    renderDeviceDns(root,window.dmState);
  });
}
function saveDeviceDns(mac,controls,root){
  if(state.busy||state.jobRunning||!controls)return;
  var selected=[];
  var inputs=controls.querySelectorAll('input.dm-device-dns-checkbox');
  Array.prototype.forEach.call(inputs,function(input){
    if(input.checked&&input.getAttribute('data-available')==='1')selected.push(String(input.value));
  });
  selected.sort(function(a,b){return Number(a)-Number(b);});
  state.busy=true;
  localOperationFeedback('device-dns','Сохраняю привязку DNS…','info',String(mac));
  renderDeviceDns(root,window.dmState||{});
  callSetDeviceDns(String(mac||''),selected.join(',')).then(awaitSettingResult).then(function(r){
    state.busy=false;
    if(r&&r.ok){
      if(state.deviceDnsDrafts)delete state.deviceDnsDrafts[String(mac||'')];
      localOperationFeedback('device-dns',selected.length?'Индивидуальная привязка DNS сохранена.':'Индивидуальная привязка удалена. Устройство использует обычный DNS роутера.','ok',String(mac));
      setAction(true,selected.length?'Индивидуальная привязка DNS сохранена.':'Индивидуальная привязка удалена.');
    }else{
      var msg=(r&&r.error)||'Не удалось применить DNS для устройства.';
      localOperationFeedback('device-dns',msg,'error',String(mac));setAction(false,msg);
    }
    return refreshDeviceDnsPanels(root);
  }).catch(function(err){
    state.busy=false;
    var msg=withRpcError('Не удалось применить DNS для устройства.',err);
    localOperationFeedback('device-dns',msg,'error',String(mac));setAction(false,msg);
    renderDeviceDns(root,window.dmState||{});
  });
}

function slotOptionsForCatalog(cat){
  return String(cat||'').toLowerCase()==='regional'?['RU']:['1','2','3','4','5','6'];
}
function slotCatalogInfo(slot){
  var st=window.dmState||{},d=null;
  (st.slots||[]).forEach(function(x){if(x&&String(x.slot)===String(slot))d=x;});
  if(!d||!d.id)return {id:'',port:'',name:'не назначен',status:'',ping:''};
  var ci=checkInfo(d.id,d);
  return {id:String(d.id),port:String(d.port||''),name:d.name||d.id,status:String(ci.status||d.status||''),ping:String(ci.ping||d.ping||'')};
}
function assignDirect(id,slot,root,nextName,nextUrl){
  if(state.busy||!id||!slot)return;
  var occupied=assignedSlotInfo(id,slot);
  if(occupied){
    state.pageNotice.catalog='«'+(nextName||id)+'» уже назначен в '+slotLabel(occupied.slot)+(occupied.port?' · 127.0.0.1:'+occupied.port:'')+'. Дублирование не разрешено.';
    renderCatalog(root);
    return;
  }
  var current=slotCurrentName(slot),next=nextName||id,activeUrl='';
  (window.dmState&&window.dmState.doh_instances||[]).forEach(function(x){
    if(x&&String(x.slot)===String(slot))activeUrl=String(x.url||'');
  });
  var normalizeUrl=function(u){u=String(u||'');return u.replace(/^(https:\/\/[^/]+)\/+$/i,'$1');};
  if(current===next&&normalizeUrl(activeUrl)===normalizeUrl(nextUrl))return;
  state.busy=true;
  state.pageNotice.catalog={type:'info',text:'Назначаю «'+next+'» в '+slotLabel(slot)+'…'};
  renderCatalog(root);
  callSlot(slot,id).then(awaitSettingResult).then(function(r){
    state.busy=false;
    if(r&&r.ok){
      setAction(true,slotLabel(slot)+': «'+next+'».');
      state.pageNotice.catalog={type:'ok',text:'«'+next+'» назначен в '+slotLabel(slot)+'.'};
    }else{
      setAction(false,(r&&r.error)||'DNS не удалось назначить.');
      state.pageNotice.catalog={type:'error',text:(r&&r.error)||'DNS не удалось назначить.'};
    }
    refresh(root,true);
  }).catch(function(){
    state.busy=false;
    setAction(false,'DNS не удалось назначить.');
    state.pageNotice.catalog={type:'error',text:'DNS не удалось назначить.'};
    refresh(root,true);
  });
}
function renderCatalogAssign(d,root){
  var ci=checkInfo(d.id,d);
  var checking=String(ci.status||'').toUpperCase()==='RUNNING';
  var unavailable=!checking&&!resolverAvailable(ci);
  if(Number((window.dmState||{}).engine_installed)===0)return E('div',{'class':'dm-mini'},'Для назначения сначала установите HTTPS DNS Proxy.');
  return E('div',{'class':'dm-catalog-assign'},unavailable||checking?[]:[
    btn('Выбрать','cbi-button-neutral',function(){
      if(unavailable||checking)return;
      openCatalogSlotPicker(d,root);
    },{disabled:!!state.busy||!!state.jobRunning||unavailable||checking,title:unavailable?'DNS не прошёл последнюю проверку. Повторите проверку после восстановления.':''})
  ]);
}
function openCatalogSlotPicker(d,root){
  if(state.busy||state.jobRunning||!d)return;
  var ci=checkInfo(d.id,d);
  var checking=String(ci.status||'').toUpperCase()==='RUNNING';
  if(checking||!resolverAvailable(ci))return;
  var slots=slotOptionsForCatalog(d.category);
  var name=d.name||d.id;
  var children=[
    E('div',{'class':'dm-mini'},'Выберите слот для «'+name+'». Если слот занят другим DNS, кнопка будет помечена «Заменить».'),
    E('div',{'class':'dm-catalog-slot-picker'},[])
  ];
  var list=children[1];
  slots.forEach(function(slot){
    var info=slotCatalogInfo(slot);
    var current=String(info.id||'')===String(d.id);
    var elsewhere=assignedSlotInfo(d.id,slot);
    var occupied=!!info.id&&!current;
    var buttonText=current?'Уже назначен':(elsewhere?'Уже в '+slotLabel(elsewhere.slot):(occupied?'Заменить':'Назначить'));
    var disabled=!!state.busy||!!state.jobRunning||current||!!elsewhere;
    var main=[
      E('div',{'class':'dm-catalog-slot-title'},slotLabel(slot)),
      E('div',{'class':'dm-catalog-slot-current'},info.name==='не назначен'?'Не назначен':info.name)
    ];
    if(info.id&&info.status){
      main.push(E('div',{'class':'dm-catalog-slot-status'},stateBadge(info.status,info.ping)));
    }
    if(info.port){
      main.push(E('div',{'class':'dm-catalog-slot-port'},'127.0.0.1:'+info.port));
    }
    list.appendChild(E('div',{'class':'dm-catalog-slot-option'+(current?' is-current':'')+(occupied?' is-occupied':'')},[
      E('div',{'class':'dm-catalog-slot-main'},main),
      btn(buttonText,'cbi-button-'+(occupied?'negative':'action'),function(){
        if(disabled||state.busy||state.jobRunning)return;
        hideDnsModal();
        assignDirect(d.id,slot,root,name,d.url);
      },{disabled:disabled,title:elsewhere?'Этот DNS уже назначен в '+slotLabel(elsewhere.slot)+'. Дублирование не разрешено.':(current?'Этот DNS уже назначен в выбранный слот.':'')})
    ]));
  });
  children.push(E('div',{'class':'right'},[btn('Отмена','cbi-button-neutral',hideDnsModal)]));
  showDnsModal('Назначить «'+name+'»',children);
}

function openSlotPicker(slot,root,requestedCategory,requestedOffset,preserveScroll){
  if(state.busy)return;
  var pickerScrollTop=0;
  if(preserveScroll){
    var activePickerList=document.querySelector('.dm-picker-list');
    if(activePickerList)pickerScrollTop=activePickerList.scrollTop||0;
  }
  var pickerRequest=(Number(state.slotPickerRequest)||0)+1;
  state.slotPickerRequest=pickerRequest;
  var st=window.dmState||{};
  var currentSlot=null;
  (st.slots||[]).forEach(function(d){if(String(d.slot)===String(slot))currentSlot=d;});
  var regional=String(slot)==='RU';
  var currentCategory=String(currentSlot&&currentSlot.category||'').toLowerCase();
  var selectedCategory=String(st.selection_category||'').toLowerCase();
  function selectableCategory(value){
    value=String(value||'').toLowerCase();
    return value!=='all'&&value!=='regional'&&CATEGORY.some(function(x){return x[0]===value;});
  }
  var askedCategory=String(requestedCategory||'').toLowerCase();
  var category=regional
    ? 'regional'
    : (selectableCategory(askedCategory)
      ? askedCategory
      : (selectableCategory(currentCategory)
        ? currentCategory
        : (selectableCategory(selectedCategory)?selectedCategory:'bypass')));
  var offset=Number(requestedOffset);
  if(!isFinite(offset)||offset<0)offset=0;
  offset=Math.floor(offset/48)*48;
  if(regional)offset=0;
  var profile=profileName(st.profile);
  callCatalog(category,offset,48,0).then(function(d){
    if(pickerRequest!==state.slotPickerRequest)return;
    var rows=d&&d.servers||[];
    var total=Number(d&&d.total||0);
    var cur=currentSlot&&currentSlot.name?currentSlot.name:slotCurrentName(slot);
    var list=E('div',{'class':'dm-picker-list'});
    if(!rows.length){
      list.appendChild(E('div',{'class':'dm-hint'},'В этой категории DNS не найдены.'));
    }else{
      rows.forEach(function(x){
        var ci=checkInfo(x.id,x);
        var pickerChecking=!!(state.slotPickerCheck&&String(state.slotPickerCheck.id)===String(x.id)&&String(state.slotPickerCheck.slot)===String(slot));
        var checking=pickerChecking||String(ci.status||'').toUpperCase()==='RUNNING';
        var checked=Number(x.last_check), now=Number(d.server_time), maxAge=Number(d.result_max_age);
        var stale=String(ci.status||'').toUpperCase()==='OK'&&(!checked||!now||d.result_max_age===''||d.result_max_age==null||!isFinite(maxAge)||maxAge<0||checked>now||now-checked>maxAge);
        var status=checking?badge('dm-warn','проверяется…',true):(stale?badge('dm-warn','проверка устарела'):stateBadge(ci.status,ci.ping));
        var currentMark=x.name===cur?badge('dm-ok','выбран'):null;
        var assignedSlot='',assignedPort='';
        (st.slots||[]).forEach(function(sd){
          if(sd&&sd.id===x.id){
            assignedSlot=String(sd.slot||'');
            assignedPort=String(sd.port||'');
          }
        });
        var elsewhere=assignedSlot && assignedSlot!==String(slot);
        var occupiedMark=elsewhere
          ? badge('dm-warn','занят в '+slotLabel(assignedSlot)+(assignedPort?' · 127.0.0.1:'+assignedPort:''))
          : null;
        var unavailable=!checking&&(stale||!resolverAvailable(ci));
        var actionLabel=elsewhere?('Уже в '+slotLabel(assignedSlot)):((x.name===cur)?'Выбран':(checking?'Проверяется…':(unavailable?'Недоступен':'Выбрать')));
        var action=btn(actionLabel,'cbi-button-neutral',function(){
          if(elsewhere||unavailable||checking)return;
          if(x.name===cur){hideDnsModal();return;}
          hideDnsModal();
          assign(x.id,slot,root,x.name);
        },{disabled:!!state.busy||!!state.jobRunning||!!elsewhere||checking||(unavailable&&x.name!==cur),title:unavailable?(stale?'Результат устарел. Нажмите «Проверить» перед назначением.':'DNS не прошёл проверку или нет результатов. Нажмите «Проверить» перед назначением.'):''});
        var check=btn(checking?'Проверяется…':'Проверить','cbi-button-neutral',function(){
          if(state.jobRunning||state.busy)return;
          state.slotPickerCheck={id:String(x.id),slot:String(slot)};
          openSlotPicker(slot,root,category,offset,true);
          testOne(x.id,root,'doh',function(){
            if(state.slotPickerCheck&&String(state.slotPickerCheck.id)===String(x.id)&&String(state.slotPickerCheck.slot)===String(slot))
              state.slotPickerCheck=null;
            openSlotPicker(slot,root,category,offset,true);
          });
        },{disabled:checking||!!state.busy||!!state.jobRunning,busy:checking});
        var mainChildren=[
          E('div',{'class':'dm-picker-name'},x.name||x.id),
          E('div',{'class':'dm-picker-meta'},[
            status,
            occupiedMark||currentMark||E('span',{})
          ])
        ];
        list.appendChild(E('div',{'class':'dm-picker-item'},[
          E('div',{'class':'dm-picker-main'},mainChildren),
          E('div',{'class':'dm-picker-actions'},[check,action])
        ]));
      });
    }

    var categoryControls=E('div',{'class':'dm-seg dm-slot-picker-categories'},[]);
    if(!regional){
      CATEGORY.forEach(function(c){
        if(c[0]==='all'||c[0]==='regional')return;
        categoryControls.appendChild(btn(c[1],c[0]===category?'active cbi-button':'cbi-button',function(){
          openSlotPicker(slot,root,c[0],0);
        },{disabled:!!state.busy||!!state.jobRunning}));
      });
    }
    var slotPort=currentSlot&&currentSlot.port?currentSlot.port:'';
    var occupied=currentSlot&&currentSlot.id;
    var slotInfo=occupied
      ? 'Слот '+slotLabel(slot)+' занят: '+cur+(slotPort?' · 127.0.0.1:'+slotPort:'')
      : 'Слот '+slotLabel(slot)+' свободен';
    var modalChildren=[
      E('div',{'class':'dm-slot-occupied-note'},slotInfo)
    ];
    if(!regional){
      modalChildren.push(E('div',{'class':'dm-mini'},'Выберите категорию, затем DNS из неё. Доступны все обычные категории каталога; региональные DNS назначаются только в слот RU.'));
      modalChildren.push(categoryControls);
    }else{
      modalChildren.push(E('div',{'class':'dm-mini'},'Категория: '+catName(category)));
    }
    modalChildren.push(list);
    if(!regional&&total>48){
      modalChildren.push(E('div',{'class':'dm-page'},[
        btn('←','cbi-button-neutral',function(){openSlotPicker(slot,root,category,Math.max(0,offset-48));},{disabled:offset<=0||!!state.busy||!!state.jobRunning}),
        E('span',{'class':'dm-mini'},(Math.floor(offset/48)+1)+' / '+Math.max(1,Math.ceil(total/48))+' · '+total+' DNS'),
        btn('→','cbi-button-neutral',function(){openSlotPicker(slot,root,category,offset+48);},{disabled:offset+48>=total||!!state.busy||!!state.jobRunning})
      ]));
    }
    modalChildren.push(E('div',{'class':'right'},[btn('Закрыть','cbi-button-neutral',hideDnsModal)]));
    showDnsModal('Выбор DNS · '+slotLabel(slot),modalChildren);
    if(preserveScroll){
      var updatedPickerList=document.querySelector('.dm-picker-list');
      if(updatedPickerList)updatedPickerList.scrollTop=pickerScrollTop;
    }
  }).catch(function(){
    if(pickerRequest!==state.slotPickerRequest)return;
    state.pageNotice.slots='Не удалось открыть список DNS.';
    renderSlots(root,window.dmState||{});
  });
}

function profileProgressUpdate(j){
  var out=stripAnsi(j&&j.output||''), text=String(out||'');
  var stages=[
    {p:8,keys:['Запускаю применение','Подготавливаю новый набор'],label:'Подготавливаю профиль и новый набор DNS'},
    {p:16,keys:['Автоматически выбран набор DNS','подтверждено только','Проверяю DNS для профиля'],label:'Выбираю DNS из свежих результатов'},
    {p:28,keys:['Текущая DNS-схема','Текущих DNS-секций'],label:'Сверяю текущую DNS-схему'},
    {p:38,keys:['Останавливаю текущие экземпляры'],label:'Останавливаю старые экземпляры DNS'},
    {p:48,keys:['Конфигурация https-dns-proxy сохранена'],label:'Сохраняю конфигурацию DoH'},
    {p:56,keys:['Обновляю конфигурацию dnsmasq'],label:'Обновляю dnsmasq'},
    {p:64,keys:['Включаю одновременный опрос DNS'],label:'Включаю одновременный опрос DNS'},
    {p:73,keys:['Запускаю https-dns-proxy'],label:'Запускаю выбранные DoH-серверы'},
    {p:77,keys:['Перезапускаю dnsmasq'],label:'Перезапускаю dnsmasq'},
    {p:84,keys:['Обновляю правила firewall'],label:'Обновляю сетевые правила'},
    {p:89,keys:['итоговое обнаружение состояния системы','Итоговое обнаружение завершено'],label:'Проверяю итоговое состояние роутера'},
    {p:95,keys:['Проверяю dnsmasq, все локальные DoH-порты'],label:'Проверяю выбранные DNS'},
    {p:98,keys:['Все локальные проверки после применения'],label:'Проверка применения завершена'}
  ];
  var best={p:null,label:'Подготавливаю применение профиля…',detail:''};
  var mlines=text.split('\n'),mprog='';
  for(var mi=mlines.length-1;mi>=0;mi--){
    if(mlines[mi].indexOf('Промежуточный результат:')>=0){mprog=String(mlines[mi]);break;}
  }
  var mp=mprog.match(/Промежуточный результат:\s*проверено\s+(\d+)\s+из\s+(\d+)\s*\|\s*работают\s+(\d+)\s*\|\s*ошибки\s+(\d+)/i);
  if(mp){
    var md=Number(mp[1]||0),mt=Number(mp[2]||0),mo=Number(mp[3]||0),mf=Number(mp[4]||0);
    var mpp=mt>0?8+Math.round(md*14/mt):8;
    best={p:Math.max(8,Math.min(22,mpp)),label:'Проверяю DNS выбранного профиля — проверено '+md+' из '+mt,detail:''};
  }
  stages.forEach(function(s){
    var hit=false,at=-1;
    s.keys.forEach(function(k){var x=text.lastIndexOf(k);if(x>at){at=x;hit=x>=0;}});
    if(hit&&s.p>=best.p){
      best={p:s.p,label:s.label,detail:''};
    }
  });
  if(j&&j.phase){
    var total=Number(j.progress_total)||0, checked=Number(j.progress_done)||0;
    best={p:total>0?Math.min(72,8+Math.round(checked*64/total)):null,
      label:total>0?String(j.phase)+' — обработано '+checked+' из '+total:String(j.phase),
      detail:total>0?'Проверяются серверы выбранного профиля. После проверки настройки применятся автоматически.':''};
  }
  var done=String(j&&j.status||'').toUpperCase()==='DONE', ok=String(j&&j.result||'')==='ok';
  if(done&&ok)best={p:100,label:'Профиль применён.',detail:''};
  state.profileProgress=best;
}
function paintProfileProgress(root){
  var panel=root.querySelector('.dm-profile-run');
  if(!panel){renderProfiles(root,window.dmState||{});return;}
  updateProfileProgressNodes(panel);
}
function updateProfileProgressNodes(panel){
  var p=state.profileProgress||{}, pct=p.p==null?null:Math.max(0,Math.min(100,Number(p.p)||0));
  function write(sel,val){var e=panel.querySelector(sel);if(e.textContent!==val)e.textContent=val;return e;}
  write('.dm-profile-progress-status',p.label||'Подготавливаю применение…');
  var detail=write('.dm-profile-progress-detail',p.detail||'');
  var running=!!(state.busy||state.jobRunning);
  panel.toggleAttribute('data-dm-profile-progress-live',running);
  detail.hidden=!running&&!p.detail;
  var track=panel.querySelector('.dm-profile-track');
  track.classList.toggle('dm-profile-indeterminate',pct===null);
  if(pct===null)track.removeAttribute('aria-valuenow');else track.setAttribute('aria-valuenow',pct);
  var fill=track.firstElementChild, width=(pct===null?25:pct)+'%';
  if(fill.style.width!==width)fill.style.width=width;
  write('.dm-mem-value',pct===null?'…':pct+'%');
  var raw=String(state.profileOutput||'').trim().split('\n').filter(function(x){return x.trim();}).slice(-40).join('\n');
  write('.dm-profile-output',raw);
  panel.querySelector('.dm-profile-journal').hidden=!raw;
}
function renderProfileProgress(root){
  if(!state.profileProgress)return null;
  var panel=card('Ход применения',[
    E('div',{'class':'dm-profile-progress-status','role':'status'}),
    E('div',{'class':'dm-mem-line'},[
      E('div',{'class':'dm-mem-track dm-profile-track','role':'progressbar','aria-label':'Применение DNS-профиля'},[E('div',{'class':'dm-mem-fill'})]),
      E('span',{'class':'dm-mem-value','aria-hidden':'true'})
    ]),
    E('div',{'class':'dm-profile-progress-detail dm-mini'}),
    foldSection('profile-run-journal','Журнал применения',E('pre',{'class':'dm-profile-output'}),'dm-profile-journal')
  ],'dm-profile-run');
  updateProfileProgressNodes(panel);
  return panel;
}

function dnscryptAutoCard(root,st,currentId){
  var active=currentId==='auto',locked=!!state.busy||!!state.jobRunning;
  var running=Number(st.dnscrypt_running)===1;
  return E('div',{'class':'dm-profile-lead dm-profile-auto'},[
    E('div',{},[
      E('strong',{},'Автоподбор DNS'),
      E('p',{'class':'dm-mini'},'Доступные серверы без фильтрации из официального каталога.')
    ]),
    active&&running?badge('dm-ok','Активен'):btn('Включить автоподбор','cbi-button-action',function(){applyProfile('auto',root,true);},{disabled:locked,'data-dm-profile-auto':''})
  ]);
}
function renderProfiles(root,st){
  Array.prototype.forEach.call(root.querySelectorAll('[data-dm-uninstall-action]'),function(button){button.disabled=!!state.busy||!!state.jobRunning;});
  var e=root.querySelector('#dm-profiles');if(!e)return;
  if(st.dnscrypt_engine==='dnsproxy'){e.innerHTML='';return;}
  var oldOut=e.querySelector('.dm-profile-output');
  var oldScrollTop=oldOut?oldOut.scrollTop:0;
  var oldAtBottom=oldOut?((oldOut.scrollHeight-oldOut.clientHeight-oldOut.scrollTop)<=8):false;
  e.innerHTML='';
  if(st.dnscrypt_engine!=='dnscrypt-proxy2'&&Number(st.engine_installed)===0)return;
  var g=E('div',{'class':'dm-seg dm-profile-seg','role':'group','aria-label':'Профиль DNS'});
  var currentId=activeProfileId(st);
  var chosenProfile=state.pendingProfile||currentId;
  var candidates=st.dnscrypt_engine==='dnscrypt-proxy2'?st.dnscrypt_profile_candidates:null;
  var nativeOnly=st.dnscrypt_engine==='dnscrypt-proxy2'&&dnscryptOptions(st).protocol==='native';
  var descriptions={bypass:'DNS для сервисов с геоограничениями',clean:'Без дополнительной фильтрации',security:'Блокирует известные опасные сайты',privacy:'DNS с упором на приватность',adblock:'Блокирует рекламу и трекеры',family:'Ограничивает взрослый контент'};
  function chooseProfile(id,button){
    var keepFocus=button&&typeof document!=='undefined'&&document.activeElement===button;
    state.pendingProfile=id===currentId||state.pendingProfile===id?'':id;
    renderProfiles(root,st);
    if(keepFocus&&root&&root.querySelector){
      var next=root.querySelector('[data-dm-profile-id="'+id+'"]');
      if(next&&next.focus)next.focus({preventScroll:true});
    }
  }
  PROFILE.filter(function(p){return p[0]!=='dnssec';}).forEach(function(p){
    var id=p[0],active=id===currentId,draft=state.pendingProfile===id;
    var unavailable=nativeOnly&&candidates&&Object.prototype.hasOwnProperty.call(candidates,id)&&Number(candidates[id])===0;
    var hint=unavailable?'Нет серверов для выбранного протокола':descriptions[id]||'';
    var labelNode=[
      E('span',{'class':'dm-profile-name'},p[1]),
      E('span',{'class':'dm-profile-tile-desc'},hint)
    ];
    g.appendChild(btn(labelNode,'dm-profile-tile cbi-button'+(active?' active':'')+(draft?' dm-policy-draft':''),function(){chooseProfile(id,this);},
      {'data-dm-profile-id':id,disabled:!!unavailable||!!state.busy||!!state.jobRunning,'aria-label':p[1]+'. '+hint,'aria-pressed':chosenProfile===id?'true':'false'}));
  });
  var profileChanged=(state.pendingProfile&&state.pendingProfile!==currentId)||(st.dnscrypt_engine==='dnscrypt-proxy2'&&currentId&&dnscryptOptionsChanged(st));
  var profileAction=profileChanged?E('div',{'class':'dm-actions dm-profile-actions'},[
    btn('Применить профиль','cbi-button-action',function(){var selected=state.pendingProfile||currentId;state.pendingProfile='';applyProfile(selected,root,true);},{disabled:!!state.busy||!!state.jobRunning||(nativeOnly&&candidates&&Number(candidates[state.pendingProfile||currentId])===0)}),
    btn('Отмена','cbi-button-neutral',function(){
      state.pendingProfile='';state.dnscryptProtocol=null;state.dnscryptStrategy=null;renderProfiles(root,st);
    },{disabled:!!state.busy||!!state.jobRunning}),
    E('span',{'class':'dm-mini dm-policy-pending','role':'status'},state.pendingProfile?'Новый профиль ещё не применён.':'Настройки DNSCrypt ещё не применены.')
  ]):currentId&&currentId!=='auto'?E('div',{'class':'dm-actions dm-profile-actions'},[
    btn('Проверить и обновить DNS','cbi-button-neutral',function(){applyProfile(currentId,root,true);},{disabled:!!state.busy||!!state.jobRunning}),
    E('span',{'class':'dm-mini'},'Заново проверяет серверы и может обновить набор. Профиль не меняется.')
  ]):null;
  var current=activeProfileLabel(st);
  var crypt=st.dnscrypt_engine==='dnscrypt-proxy2',options=[];
  var statusVisible=currentId!=='auto';
  if(crypt)options.push(dnscryptOptionsControls(root,st,renderProfiles));
  // Preserve strict selection and saved profiles without treating DNSSEC as a category.
  options.push(E('div',{'class':'dm-profile-strict'},[
    E('p',{'class':'dm-mini'},'Если нужно, подберите только серверы, которые прошли проверку DNSSEC. Это заменит текущий профиль.'),
    btn('Подобрать DNS с проверкой подписей','cbi-button-neutral'+(chosenProfile==='dnssec'?' active':''),function(){chooseProfile('dnssec',this);},
      {'data-dm-profile-id':'dnssec',disabled:!!state.busy||!!state.jobRunning,'aria-pressed':chosenProfile==='dnssec'?'true':'false'})
  ]));
  var pch=[
    statusVisible?E('div',{'class':'dm-profile-active'},[E('span',{},'Текущий режим:'),badge(currentId?'dm-ok':'dm-muted',current)]):null,
    crypt?dnscryptAutoCard(root,st,currentId):null,
    crypt?E('strong',{'class':'dm-profile-group-title'},'Ручные профили'):null,
    g,
    profileAction,
    foldSection('profile-dnscrypt-options','Дополнительно',E('div',{},options),'dm-profile-dnscrypt-options')
  ].filter(Boolean);
  var regionalSlot=(st.slots||[]).filter(function(s){return String(s.slot)==='RU';})[0]||{};
  var regionalMode=String(st.dnscrypt_engine==='dnscrypt-proxy2'?(st.dnscrypt_regional_mode||'doh'):(st.regional_mode|| (regionalSlot.id?'legacy':'doh')));
  var hasGeneral=st.dnscrypt_engine==='dnscrypt-proxy2'?Number(st.dnscrypt_running)===1:(st.slots||[]).some(function(s){return String(s.slot)!=='RU'&&!!s.id;});
  var regionalContent=[];
  regionalContent.push(E('div',{'class':'dm-profile-regional-head'},[
    E('p',{'class':'dm-mini'},'Для .ru, .su, .рф, .by, .kz и отдельных сервисов. Не зависит от профиля.'),
    badge(regionalMode==='isp'||regionalMode==='yandex'?'dm-warn':'dm-ok',regionalMode==='isp'||regionalMode==='yandex'?'Без шифрования':'Защищённый DNS')
  ]));
  var regionalChoices=E('div',{'class':'dm-seg','role':'group','aria-label':'Маршрут регионального DNS'});
  var regionalOptions=[['doh',st.dnscrypt_engine==='dnscrypt-proxy2'?'Через DNSCrypt':'Через DoH',0],['yandex','Яндекс DNS',2],['isp','DNS провайдера',3]];
  var appliedRegional=regionalMode==='yandex'?2:regionalMode==='isp'?3:regionalMode==='legacy'?1:0;
  var regionalSelected=state.pendingRegional==null?appliedRegional:state.pendingRegional;
  regionalOptions.forEach(function(choice){
    regionalChoices.appendChild(btn(choice[1],regionalSelected===choice[2]?'active cbi-button':'cbi-button',function(){
      var keepFocus=this&&typeof document!=='undefined'&&document.activeElement===this;
      state.pendingRegional=choice[2]===appliedRegional?null:choice[2];renderProfiles(root,st);
      if(keepFocus){var next=root.querySelector('[data-dm-regional-choice="'+choice[2]+'"]');if(next)next.focus({preventScroll:true});}
    },{'data-dm-regional-choice':String(choice[2]),disabled:!!state.busy||!!state.jobRunning||!hasGeneral,'aria-pressed':regionalSelected===choice[2]?'true':'false'}));
  });
  regionalContent.push(regionalChoices);
  if(state.pendingRegional!=null&&state.pendingRegional!==appliedRegional)regionalContent.push(E('div',{'class':'dm-actions'},[
    btn('Применить региональный DNS','cbi-button-action',function(){var selected=state.pendingRegional;state.pendingRegional=null;setRegional(selected,root);},{disabled:!!state.busy||!!state.jobRunning||!hasGeneral}),
    E('span',{'class':'dm-mini dm-policy-pending','role':'status'},'Выбранный региональный маршрут ещё не применён.')
  ]));
  if(regionalMode==='legacy')regionalContent.push(E('p',{'class':'dm-mini dm-profile-regional-route'},'Сохранён прежний региональный DNS: '+String(regionalSlot.name||regionalSlot.id)+'.'));
  if(regionalMode==='yandex'||regionalMode==='isp'){
    var ips=regionalMode==='yandex'?'77.88.8.8 · 77.88.8.1':String((crypt?st.dnscrypt_regional_ips:st.regional_isp_ips)||'Не получены');
    regionalContent.push(foldSection('profile-regional-addresses','Адреса серверов',E('p',{'class':'dm-mini dm-profile-regional-route','data-dm-cleartext':''},ips)));
  }
  if(Number(st.steer_dns_active)===1)regionalContent.push(E('p',{'class':'dm-mini'},'Steer может обработать часть запросов раньше dnsmasq.'));
  if(!hasGeneral)regionalContent.push(E('div',{'class':'dm-inline-msg info'},'Сначала примените DNS-профиль или заполните хотя бы один общий слот.'));
  if(state.regionalNotice)regionalContent.push(E('div',{'class':'dm-inline-msg '+(state.regionalNoticeType||'info')},state.regionalNotice));

  var pj=String(st.profile_job_status||'').toLowerCase();
  var pp=String(st.profile_job_profile||'');
  if(pp.indexOf('server:')===0)pj='';
  var pm=stripAnsi(String(st.profile_job_message||'')).trim();
  var pf=String(st.profile_job_finished||'');
  var localProfileRunning=!!(state.busy&&state.profileProgress);
  if(!localProfileRunning&&pj==='running'){
    pch.push(E('div',{'class':'dm-inline-msg info'},'⟳ Сейчас выполняется: профиль «'+(pp?profileName(pp):'DNS')+'». Закрытие LuCI не останавливает операцию; при открытии она продолжится здесь.'));
  }else if(!localProfileRunning&&!(state.pageNotice&&state.pageNotice.profiles)&&pf&&Number(pf)>0&&Date.now()/1000>=Number(pf)&&Date.now()/1000-Number(pf)<600&&pj==='failed'){
    var failText='✗ Последняя операция: профиль «'+(pp?profileName(pp):'DNS')+'» не применён.';
    if(pm)failText+=' Причина: '+pm;
    pch.push(E('div',{'class':'dm-inline-msg error'},failText+(pf?' · '+dateText(pf):'')));
  }

  if(state.profileProgress){
    var pp=renderProfileProgress(root);
    if(pp)pch.push(pp);
  }
  if(state.pageNotice.profiles){
    var profileNotice=state.pageNotice.profiles;
    pch.push(managedFeedback('profile-result',profileNotice,state.profileNoticeType||'info',function(){if(state.pageNotice.profiles===profileNotice)state.pageNotice.profiles='';}));
  }
  pch.push(foldSection('profile-restore','Восстановление обычного DNS',E('div',{'class':'dm-profile-danger'},[
    E('p',{'class':'dm-mini'},'Возвращает обычный DNS роутера. Приложение не удаляется.'),
    btn('Отключить защищённый DNS','cbi-button-negative',function(){resetDnsCore(root,'disable');},{disabled:!!state.busy||!!state.jobRunning})
  ]),'dm-profile-recovery'));
  e.appendChild(card('Профили DNS',pch));
  e.appendChild(card('Региональный DNS',regionalContent,'dm-profile-region'));
  var newOut=e.querySelector('.dm-profile-output');
  if(newOut){
    if(oldAtBottom)newOut.scrollTop=newOut.scrollHeight;
    else newOut.scrollTop=Math.min(oldScrollTop,newOut.scrollHeight);
  }
}

function foldSection(key,summary,content,classes){
  state.openSections=state.openSections||{};
  var attrs={'class':'dm-fold '+(classes||'')};
  if(state.openSections[key])attrs.open='';
  var details=E('details',attrs,[E('summary',{},summary),E('div',{'class':'dm-fold-content'},[content])]);
  details.addEventListener('toggle',function(){if(details.isConnected)state.openSections[key]=details.open;});
  return details;
}

function savedSlotOrder(st){
  var value=String(st.slot_order||'').trim().split(/\s+/);
  return value.slice().sort().join(' ')==='1 2 3 4 5 6'?value:['1','2','3','4','5','6'];
}
function orderedSlots(slots,order){
  return (slots||[]).filter(Boolean).slice().sort(function(a,b){
    function rank(d){var i=order.indexOf(String(d.slot));return i<0?order.length:i;}
    return rank(a)-rank(b);
  });
}
function slotOrderControls(base,order,root,st,locked){
  var pending=order.join(' ')!==base.join(' ');
  function note(message,type){
    state.pageNotice.slots=message;
    state.slotsNoticeType=type;
  }
  var apply=btn('Применить порядок','cbi-button-action',function(){
    if(!pending||locked||state.busy||state.jobRunning||state.statusFromCache)return;
    state.busy=true;
    note('Сохраняю порядок DNS…','info');
    renderSlots(root,st);
    callSlotOrder(order.join(' '),base.join(' ')).then(awaitSettingResult).then(function(r){
      if(r&&r.ok){st.slot_order=order.join(' ');state.slotOrderDraft=null;note('Порядок DNS сохранён.','ok');}
      else note((r&&r.error)||'Не удалось сохранить порядок DNS.','error');
    },function(err){note(withRpcError('Не удалось подтвердить сохранение порядка DNS.',err),'error');}).then(function(){
      state.busy=false;
      if(rootAlive(root)&&currentRoute()==='slots'){renderSlots(root,st);refresh(root,true);}
    });
  },{disabled:!pending||locked});
  var undo=btn('Отменить','cbi-button-neutral',function(){
    if(locked||state.busy||state.jobRunning||state.statusFromCache)return;
    state.slotOrderDraft=null;note('','');renderSlots(root,st);
  },{disabled:locked});
  return E('div',{'class':'dm-slot-order-controls'},[
    E('p',{'class':'dm-mini'},'Перетащите карточку вверх или вниз. В режиме «По порядку» верхний подходящий DNS опрашивается первым.'),
    pending?E('div',{'class':'dm-actions'},[apply,undo]):null
  ].filter(Boolean));
}
function attachSlotDrag(handle,entry,slot,table,move){
  var pointer=null,target=null,after=false,frame=0,x=0,y=0,startY=0,shift=0,moved=false,escape=null;
  var interactive='button,a,input,textarea,select,summary,label,[role="button"],[contenteditable]';
  function showTarget(next,below){
    if(target===next&&after===below)return;
    if(target)target.classList.remove('dm-slot-drop-before','dm-slot-drop-after');
    target=next;after=below;
    if(target)target.classList.add(after?'dm-slot-drop-after':'dm-slot-drop-before');
  }
  function locate(){
    var hit=document.elementFromPoint(x,y);
    var candidate=hit&&hit.closest('[data-dm-order-slot]');
    if(!candidate||candidate.parentElement!==table||candidate===entry){showTarget(null,false);return;}
    var box=candidate.getBoundingClientRect();
    showTarget(candidate,y>box.top+box.height/2);
  }
  function paintDrag(){
    frame=0;
    if(pointer===null||!moved)return;
    if(!entry.isConnected){stop({pointerId:pointer},false);return;}
    var h=window.innerHeight;
    if(y<55||y>h-75)window.scrollBy(0,y<55?-9:9);
    shift=y-startY+(entry.__dmLiftTop-(entry.getBoundingClientRect().top-shift));
    entry.style.setProperty('--dm-slot-dy',shift+'px');
    locate();
    if(y<55||y>h-75)frame=window.requestAnimationFrame(paintDrag);
  }
  function stop(ev,commit){
    if(pointer===null||ev.pointerId!==pointer)return;
    if(commit&&moved){x=ev.clientX;y=ev.clientY;locate();}
    var to=target&&target.getAttribute('data-dm-order-slot'), below=after;
    var liftTop=moved?entry.getBoundingClientRect().top:null, captured=pointer;
    if(frame)window.cancelAnimationFrame(frame);
    frame=0;pointer=null;showTarget(null,false);
    entry.classList.remove('dm-slot-grabbed');entry.style.removeProperty('--dm-slot-dy');
    if(escape){document.removeEventListener('keydown',escape,true);escape=null;}
    if(entry.hasPointerCapture(captured))entry.releasePointerCapture(captured);
    if(commit&&moved&&to)move(slot,to,below,liftTop);
  }
  entry.addEventListener('pointerdown',function(ev){
    if(handle.disabled||pointer!==null||!ev.isPrimary||ev.button!==0)return;
    var control=ev.target.closest(interactive);
    if(control&&control!==handle)return;
    try{entry.setPointerCapture(ev.pointerId);}catch(err){return;}
    pointer=ev.pointerId;moved=false;startY=ev.clientY;shift=0;
    if(ev.pointerType==='mouse'&&control!==handle)ev.preventDefault();
  });
  entry.addEventListener('pointermove',function(ev){
    if(pointer===null||pointer!==ev.pointerId)return;
    x=ev.clientX;y=ev.clientY;
    if(!moved&&Math.abs(y-startY)<5)return;
    if(!moved){
      moved=true;entry.__dmLiftTop=entry.getBoundingClientRect().top;
      entry.classList.add('dm-slot-grabbed');
      escape=function(key){if(key.key==='Escape'){key.preventDefault();stop({pointerId:pointer},false);}};
      document.addEventListener('keydown',escape,true);
    }
    if(!frame)frame=window.requestAnimationFrame(paintDrag);
  });
  entry.addEventListener('pointerup',function(ev){stop(ev,true);});
  entry.addEventListener('pointercancel',function(ev){stop(ev,false);});
  entry.addEventListener('lostpointercapture',function(ev){stop(ev,false);});
  handle.addEventListener('keydown',function(ev){
    if(handle.disabled||pointer!==null||!['ArrowUp','ArrowDown'].includes(ev.key))return;
    ev.preventDefault();
    var after=ev.key==='ArrowDown', adjacent=after?entry.nextElementSibling:entry.previousElementSibling;
    if(adjacent&&adjacent.hasAttribute('data-dm-order-slot'))move(slot,adjacent.getAttribute('data-dm-order-slot'),after);
  });
}

function renderSlots(root,st){
  var e=root.querySelector('#dm-slots');if(!e)return;e.innerHTML='';
  if(st.dnscrypt_engine==='dnsproxy'){e.appendChild(dnsproxyEditor(root,st));resumeEngine(root);return;}
  if(st.dnscrypt_engine!=='dnscrypt-proxy2'&&Number(st.engine_installed)===0){
    e.appendChild(card('DNS-серверы',[E('p',{'class':'dm-hint'},'Сначала установите и выберите DNS-движок на вкладке «Защищённый DNS».')]));
    return;
  }
  if(st.dnscrypt_engine==='dnscrypt-proxy2'){
    var draft=dnscryptPoolDraft(st), changed=draft.items.map(function(x){return x.id;}).join(',')!==draft.base||dnscryptOptionsChanged(st);
    var poolContent=[E('p',{'class':'dm-mini'},Number(st.dnscrypt_auto_catalog)===1?'Сейчас работает автоподбор. Если примените свой набор, он заменит автоподбор.':'Выберите до шести DNS в каталоге. DNSCrypt автоматически использует доступные серверы.'),
      dnscryptOptionsControls(root,st,renderSlots),
      E('div',{'class':'dm-pool-status'},dnsPoolInfo(st)),
      E('div',{'class':'dm-pool-heading'},[E('strong',{},'Ваш набор DNS'),E('span',{'class':'dm-mini'},draft.items.length+' из 6')]),dnscryptPoolRows(st,root),
      E('p',{'class':'dm-mini dm-pool-note'},'DNSCrypt выбирает доступный сервер по выбранной стратегии.'),
      E('div',{'class':'dm-pool-buttons'},[btn('Выбрать в каталоге','cbi-button-neutral',function(){window.location.href=L.url('admin/services/dns-manager/catalog');}),btn('Проверить DNS','cbi-button-neutral',function(){dnscryptDiagnostic(root,false);},{disabled:!!state.busy||!!state.jobRunning})])];
    if(changed){poolContent.push(E('div',{'class':'dm-hint dm-pool-pending'},'Есть неприменённые изменения. Проверка показывает доступность только текущих серверов.'));poolContent.push(E('div',{'class':'dm-pool-buttons'},[btn('Применить набор','cbi-button-action',function(){applyDnscryptPool(root,st);},{disabled:!draft.items.length||!!state.busy||!!state.jobRunning}),btn('Отменить изменения','cbi-button-neutral',function(){try{window.sessionStorage.removeItem('dm-dnscrypt-pool');}catch(e){}state.dnscryptPoolDraft=null;state.dnscryptProtocol=null;state.dnscryptStrategy=null;renderSlots(root,st);},{disabled:!!state.busy})]));}
    if(state.dnscryptDiagnostic){var diagnosticView=dnscryptDiagnosticView();if(diagnosticView)poolContent.push(diagnosticView);}
    e.appendChild(card('DNS-серверы',poolContent));
    return;
  }
  var rows=[], base=savedSlotOrder(st), draft=state.slotOrderDraft;
  if(draft&&draft.base!==base.join(' ')){state.slotOrderDraft=null;draft=null;}
  var order=draft?draft.order:base, slots=orderedSlots(st.slots,order);
  var canSort=slots.filter(function(d){return /^[1-6]$/.test(String(d.slot));}).length===6;
  var locked=!!(state.busy||state.jobRunning||state.statusFromCache);
  var table=E('div',{'class':'dm-slot-table'}), handles=[];
  function move(slot,target,after,liftTop){
    if(locked||state.busy||state.jobRunning||state.statusFromCache||slot===target)return;
    var result=order.filter(function(id){return id!==slot;});
    var index=result.indexOf(target);
    if(index<0)return;
    result.splice(index+(after?1:0),0,slot);
    if(result.join(' ')===order.join(' '))return;
    state.slotOrderDraft=result.join(' ')===base.join(' ')?null:{order:result,base:base.join(' ')};
    state.pageNotice.slots='';
    renderSlots(root,st);
    var focus=e.querySelector('[data-dm-order-slot="'+slot+'"] .dm-slot-drag');
    if(focus){
      focus.focus({preventScroll:true});
      var card=focus.closest('.dm-slot-entry');
      if(liftTop!=null&&card&&card.animate&&!window.matchMedia('(prefers-reduced-motion: reduce)').matches){
        var distance=Math.max(-48,Math.min(48,liftTop-card.getBoundingClientRect().top));
        if(Math.abs(distance)>2)card.animate([{transform:'translateY('+distance+'px)'},{transform:'translateY(0)'}],{duration:240,easing:'cubic-bezier(.16,1,.3,1)'});
      }
    }
  }
  slots.forEach(function(d){
    var slot=String(d.slot), draggableSlot=canSort&&/^[1-6]$/.test(slot);
    var handleAttrs={'type':'button','class':'cbi-button dm-slot-drag','aria-label':'Переместить DNS '+slot,
      'title':'Перетащить; с клавиатуры — стрелки вверх и вниз'};
    if(locked)handleAttrs.disabled=true;
    var handle=draggableSlot?E('button',handleAttrs,'⋮⋮'):null;
    var assigned=!!d.id;
    var checking=assigned&&state.checking&&state.checking[d.id];
    var running=checking&&String(checking.status||'').toUpperCase()==='RUNNING';
    var shownStatus=running?'RUNNING':d.status;
    var shownPing=running?'':d.ping;
    var rowNode=E('div',{'class':'dm-slot-row '+(running?'dm-slot-checking':'')},[
      E('span',{'class':'dm-slot-id'},[handle,E('span',{},slot)].filter(Boolean)),
      E('span',{'class':'dm-slot-name'},assigned?(d.name||d.id):'Не назначен'),
      E('span',{'class':'dm-slot-endpoint'},d.port?'127.0.0.1:'+d.port:'—'),
      E('span',{'class':'dm-slot-state'},running?badge('dm-warn','проверяется…',true):(assigned?stateBadge(shownStatus,shownPing):badge('dm-off','не назначен'))),
      E('span',{'class':'dm-inline'},[
        btn('Выбрать','cbi-button-neutral',function(){openSlotPicker(d.slot,root);},{disabled:running||!!state.busy||!!state.jobRunning}),
        btn(running?'Проверяю…':'Проверить','cbi-button-neutral',function(){if(assigned)testOne(d.id,root);},{disabled:!assigned||running||!!state.busy||!!state.jobRunning,busy:running})
      ])
    ]);
    var children=[rowNode];
    if(String(d.slot)==='RU'){
      children.push(foldSection('slot-RU','Что направляется через региональный DNS',E('div',{'class':'dm-slot-domain-panel dm-slot-regional-panel'},[
        E('div',{'class':'dm-slot-domains-help'},assigned
          ? 'После применения настроек запросы к зонам .ru, .su и .рф направляются через назначенный здесь DNS. Правило действует и при ручной настройке DNS 1–6.'
          : 'Слот RU не назначен: отдельного маршрута для .ru, .su и .рф нет. Настройка DNS 1–6 вручную его не включает.')
      ])));
    }else if(!assigned){
      children.push(foldSection('slot-'+d.slot,'Домены через '+slotLabel(d.slot),E('p',{'class':'dm-mini dm-slot-domain-empty'},
        'Сначала нажмите «Выбрать» и назначьте DNS в этот слот.')));
    }else{
      var initial=state.slotDomainDrafts&&Object.prototype.hasOwnProperty.call(state.slotDomainDrafts,String(d.slot))
        ? state.slotDomainDrafts[String(d.slot)] : String(d.domains||'').trim().split(/\s+/).filter(Boolean).join('\n');
      var domainAttrs={'class':'dm-slot-domains-input','rows':'2','spellcheck':'false','placeholder':'youtube.com\nexample.org'};
      domainAttrs['aria-label']='Домены через '+slotLabel(d.slot);
      var domainInput=E('textarea',domainAttrs);
      domainInput.value=initial;
      domainInput.addEventListener('input',function(){state.slotDomainDrafts=state.slotDomainDrafts||{};state.slotDomainDrafts[String(d.slot)]=domainInput.value;});
      var slotKey=String(d.slot);
      var generalInput=E('input',{'type':'checkbox'});
      var generalDraft=state.slotGeneralDrafts||{};
      generalInput.checked=Object.prototype.hasOwnProperty.call(generalDraft,slotKey)?!!generalDraft[slotKey]:String(d.use_general)==='1';
      function updateGeneralControl(){
        var hasDomains=domainInput.value.split(/[\s,]+/).some(Boolean);
        generalInput.disabled=!!state.busy||!!state.jobRunning||!hasDomains;
      }
      generalInput.addEventListener('change',function(){
        state.slotGeneralDrafts=state.slotGeneralDrafts||{};
        state.slotGeneralDrafts[slotKey]=generalInput.checked?1:0;
      });
      domainInput.addEventListener('input',updateGeneralControl);
      updateGeneralControl();
      children.push(foldSection('slot-'+d.slot,'Домены через '+slotLabel(d.slot),E('div',{'class':'dm-slot-domain-panel'},[
        E('div',{'class':'dm-slot-domains-help'},'Один домен на строку. Правило также применяется к поддоменам. Для кириллицы используйте Punycode.'),
        domainInput,
        E('div',{'class':'dm-slot-domain-controls'},[
          E('label',{'class':'dm-slot-domain-option'},[generalInput,E('span',{},'Также использовать для обычных запросов')]),
          btn(state.busy&&state.slotDomainNotice&&state.slotDomainNotice.id===String(d.slot)?'Применяю…':'Сохранить домены','cbi-button-neutral',function(){saveSlotDomains(d.slot,domainInput,generalInput,root);},{disabled:!assigned||!!state.busy||!!state.jobRunning,busy:state.busy&&state.slotDomainNotice&&state.slotDomainNotice.id===String(d.slot)})
        ]),
        state.slotDomainNotice&&state.slotDomainNotice.id===String(d.slot)?renderLocalOperationFeedback('slot-domains',state.slotDomainNotice):null
      ].filter(Boolean))));
    }
    var entryAttrs={'class':'dm-slot-entry'};
    if(draggableSlot){
      entryAttrs['data-dm-order-slot']=slot;
      if(!locked)entryAttrs['class']+=' dm-slot-movable';
    }
    var entry=E('div',entryAttrs,children);
    if(handle)handles.push([handle,entry,slot]);
    rows.push(entry);
  });
  if(!rows.length)rows.push(E('div',{'class':'dm-hint'},'DNS пока не настроены.'));
  rows.forEach(function(row){table.appendChild(row);});
  handles.forEach(function(pair){attachSlotDrag(pair[0],pair[1],pair[2],table,move);});
  var sch=[
    E('div',{'class':'dm-mini'},'DNS 1–6 без списка доменов используются для обычных запросов. DNS с привязкой тоже может обслуживать обычные запросы, если включить галочку в его настройках. RU — отдельный региональный слот: в него выбирается DNS из категории «Региональные DNS».'),
    canSort?slotOrderControls(base,order,root,st,locked):null, table
  ].filter(Boolean);
  if(state.pageNotice.slots){
    var slotsNotice=state.pageNotice.slots;
    sch.push(managedFeedback('slots-status',slotsNotice,state.slotsNoticeType||'error',function(){if(state.pageNotice.slots===slotsNotice)state.pageNotice.slots='';}));
  }
  e.appendChild(card('DNS по слотам и маршруты доменов',sch));

}

function deviceListHead(d,dns){
  var name=String(d.name||'').trim()||'Устройство без имени';
  var letters=name==='Устройство без имени'?'·':name.slice(0,2).toUpperCase();
  return E('span',{'class':'dm-lan-head'},[
    E('span',{'class':'dm-lan-avatar','aria-hidden':'true'},letters),
    E('span',{'class':'dm-lan-id'},[
      E('strong',{},name),
      E('span',{'class':'dm-lan-ip'},[d.ip||'—',d.mac?' · '+d.mac:''])
    ]),
    E('span',{'class':'dm-lan-route'+(/^DNS /.test(dns)?' is-assigned':'')},dns)
  ]);
}
function searchableLanRows(devices,rows){
  var input=E('input',{'type':'search','class':'dm-input dm-lan-search','aria-label':'Поиск устройств','placeholder':'Имя, IP или MAC'});
  input.value=state.lanDeviceFilter||'';
  var count=E('span',{'class':'dm-mini dm-lan-count','role':'status'});
  var empty=E('div',{'class':'dm-hint','hidden':true},'По этому поиску ничего не найдено.');
  var assigned=devices.filter(function(d){return !!String(d.assigned_slots||'').trim();}).length;
  function apply(){
    var value=String(input.value||'').trim().toLowerCase();
    var n=0;
    devices.forEach(function(d,i){
      var match=[d.name,d.ip,d.mac].some(function(x){return String(x||'').toLowerCase().indexOf(value)>=0;});
      rows[i].hidden=!match;if(match)n++;
    });
    count.textContent='Показано '+n+' из '+devices.length+(assigned?' · с привязкой '+assigned:'');
    empty.hidden=n>0;
  }
  input.addEventListener('input',function(){state.lanDeviceFilter=input.value;apply();});
  apply();
  return E('div',{'class':'dm-lan-list'},[
    E('div',{'class':'dm-lan-tools'},[input,count]),empty,
    E('div',{'class':'dm-lan-rows'},rows)
  ]);
}
function renderDeviceDns(root,st){
  var e=root.querySelector('#dm-devices');if(!e)return;e.innerHTML='';
  function appendInventoryAction(content){
    var busy=!!state.lanDevicesLoading;
    content.push(E('div',{'class':'dm-actions'},[
      btn(busy?'Обновляю список…':'Обновить список устройств','cbi-button-neutral',function(){
        if(state.lanDevicesLoading||state.busy||state.jobRunning)return;
        state.lanDevicesLoading=true;
        state.lanDevicesMessage='Обновляю список устройств LAN…';state.lanDevicesMessageType='info';
        renderDeviceDns(root,window.dmState||{});
        callLanDevices().then(function(r){
          if(!r||!r.ok)throw new Error((r&&r.error)||'Список устройств недоступен.');
          window.dmLanDevices=r;
          var count=Array.isArray(r.devices)?r.devices.length:0;
          state.lanDevicesMessageType=count?'ok':'warn';
          state.lanDevicesMessage=count?'Список обновлён. Найдено устройств: '+count+'.':'Список обновлён. Устройства LAN не обнаружены.';
        }).catch(function(err){
          state.lanDevicesMessageType='error';state.lanDevicesMessage=withRpcError('Не удалось обновить список устройств.',err);
        }).then(function(){
          state.lanDevicesLoading=false;
          renderDeviceDns(root,window.dmState||{});
        });
      },{disabled:busy||!!state.busy||!!state.jobRunning,busy:busy})
    ]));
    var msg=state.lanDevicesMessage;
    if(msg)content.push(managedFeedback('devices-refresh',msg,state.lanDevicesMessageType||'error',function(){
      if(state.lanDevicesMessage===msg)state.lanDevicesMessage='';
    }));
  }
  if(st.dnscrypt_engine==='dnscrypt-proxy2'||st.dnscrypt_engine==='dnsproxy'){
    var inventory=window.dmLanDevices||{}, devices=Array.isArray(inventory.devices)?inventory.devices:[];
    var content=[E('p',{'class':'dm-hint'},st.dnscrypt_engine==='dnsproxy'?'Для dnsproxy используется общий набор DNS роутера без индивидуальных привязок.':'В DNS Manager для DNSCrypt нет индивидуальных привязок: запросы к DNS роутера используют общий набор. Заданный на устройстве DNS может перехватываться правилами сети.')];
    if(!inventory.ok)content.push(E('p',{'class':'dm-hint'},'Не удалось получить список устройств LAN.'));
    else if(!devices.length)content.push(E('p',{'class':'dm-hint'},'Роутер пока не обнаружил устройства LAN.'));
    else content.push(searchableLanRows(devices,devices.map(function(d){
      return E('div',{'class':'dm-lan-row'},[deviceListHead(d,'Общий DNS')]);
    })));
    appendInventoryAction(content);
    e.appendChild(card('Устройства LAN',content));
    return;
  }
  var deviceChildren=[];
  if(Number(st.steer_dns_active)===1){
    deviceChildren.push(E('div',{'class':'dm-force-external'},'Steer перехватывает DNS-запросы. Индивидуальная привязка устройства может не применяться ко всем сайтам.'));
  }
  var inventory=window.dmLanDevices||{};
  var available={};
  var slotNames={};
  (st.slots||[]).forEach(function(x){
    var n=String(x&&x.slot||'');
    if(/^[1-6]$/.test(n)){
      available[n]=!!(x.id&&x.port);
      slotNames[n]=String(x.name||x.id||'');
    }
  });
  if(state.pageNotice.devices){
    var resumed=state.pageNotice.devices;
    deviceChildren.push(managedFeedback('device-resumed',resumed,state.deviceResumeType||'info',function(){if(state.pageNotice.devices===resumed)state.pageNotice.devices='';}));
  }
  var devices=Array.isArray(inventory.devices)?inventory.devices:[];
  var deviceNoticeVisible=false;
  if(!inventory.ok){
    deviceChildren.push(E('div',{'class':'dm-hint'},'Не удалось получить список устройств LAN.'));
  }else if(!devices.length){
    deviceChildren.push(E('div',{'class':'dm-hint'},'Роутер пока не обнаружил устройства LAN.'));
  }else{
    var deviceRows=[];
    devices.forEach(function(d){
      var source=String(d.source||'');
      var sourceLabel=source==='DHCP'?'DHCP-аренда':(source==='ARP'?'ARP-кэш':(source==='NDP'?'IPv6-сосед (NDP)':(source==='ASSIGN'?'сохранённая привязка':'статическая DHCP-запись')));
      var chosen=String(d.assigned_slots||'').split(',').filter(Boolean);
      var draft=state.deviceDnsDrafts&&state.deviceDnsDrafts[String(d.mac||'')];
      var selectedSlots=Array.isArray(draft)?draft:chosen;
      var options=[];
      for(var i=1;i<=6;i++){
        var key=String(i);
        var selected=selectedSlots.indexOf(key)>=0;
        var usable=available[key]===true;
        var cbAttrs={'type':'checkbox','class':'dm-device-dns-checkbox','value':key,'data-available':usable?'1':'0'};
        if(selected)cbAttrs.checked='';
        if(!usable&&!selected)cbAttrs.disabled='';
        var cb=E('input',cbAttrs);
        var optionClass='dm-device-dns-option'+(selected?' is-selected':'')+(usable?' is-available':' is-empty');
        options.push(E('label',{'class':optionClass},[
          cb,
          E('span',{'class':'dm-device-dns-option-content'},[
            E('span',{'class':'dm-device-dns-option-slot'},'DNS '+key),
            E('span',{'class':'dm-device-dns-option-name'},usable?(slotNames[key]||'Назначен'):'Слот пуст')
          ])
        ]));
      }
      var controls=E('div',{'class':'dm-device-dns-options'},options);
      controls.addEventListener('change',function(){
        state.deviceDnsDrafts=state.deviceDnsDrafts||{};
        state.deviceDnsDrafts[String(d.mac||'')]=Array.prototype.filter.call(controls.querySelectorAll('input.dm-device-dns-checkbox'),function(input){return input.checked;}).map(function(input){return String(input.value);});
      });
      var effectiveText=chosen.length
        ? 'DNS '+chosen.join(', ')+' назначены этому устройству.'
        : 'Индивидуальная привязка не задана; используется обычный DNS-маршрут роутера.';
      var savedWarning=chosen.some(function(n){return available[n]!==true;})
        ? E('div',{'class':'dm-inline-msg info'},'В привязке есть слот, который сейчас не назначен. При сохранении он будет удалён из выбора.')
        : null;
      var deviceHeading=deviceListHead(d,chosen.length?'DNS '+chosen.join(', '):'Общий DNS');
      var children=[
        E('div',{'class':'dm-device-dns-meta'},[
          E('div',{'class':'dm-device-dns-meta-item'},[
            E('span',{'class':'dm-device-dns-meta-label'},'IP'),
            E('span',{'class':'dm-device-dns-meta-value'},d.ip||'—')
          ]),
          E('div',{'class':'dm-device-dns-meta-item'},[
            E('span',{'class':'dm-device-dns-meta-label'},'MAC'),
            E('span',{'class':'dm-device-dns-meta-value dm-device-dns-mac'},d.mac||'—')
          ]),
          E('div',{'class':'dm-device-dns-meta-item'},[
            E('span',{'class':'dm-device-dns-meta-label'},'Источник'),
            E('span',{'class':'dm-device-dns-meta-value'},sourceLabel)
          ])
        ]),
        E('div',{'class':'dm-device-dns-current '+(chosen.length?'has-selection':'')},[
          E('span',{'class':'dm-device-dns-current-label'},chosen.length?'Индивидуальный выбор':'Общий маршрут'),
          E('span',{'class':'dm-device-dns-current-value'},effectiveText)
        ]),
        E('div',{'class':'dm-device-dns-section-title'},'Использовать DoH'),
        E('div',{'class':'dm-device-dns-section-help'},'Отметьте один или несколько назначенных DNS-слотов.'),
        controls
      ];
      if(savedWarning)children.push(savedWarning);
      children.push(E('div',{'class':'dm-device-dns-actions'},[
        btn(state.busy&&state.deviceBindingNotice&&state.deviceBindingNotice.id===String(d.mac)?'Сохраняю…':'Сохранить привязку','cbi-button-apply dm-device-dns-save',function(){saveDeviceDns(d.mac,controls,root);},{disabled:!!state.busy||!!state.jobRunning,busy:state.busy&&state.deviceBindingNotice&&state.deviceBindingNotice.id===String(d.mac)})
      ]));
      if(state.deviceBindingNotice&&state.deviceBindingNotice.id===String(d.mac)&&[d.name,d.ip,d.mac].some(function(value){
        return String(value||'').toLowerCase().indexOf(String(state.lanDeviceFilter||'').trim().toLowerCase())>=0;
      })){
        deviceNoticeVisible=true;
        children.push(renderLocalOperationFeedback('device-dns',state.deviceBindingNotice));
      }
      deviceRows.push(E('div',{'class':'dm-slot-entry dm-device-dns-entry'},[
        foldSection('device-'+String(d.mac||''),deviceHeading,E('div',{'class':'dm-device-fold-body'},children),'dm-device-fold')
      ]));
    });

    deviceChildren.push(searchableLanRows(devices,deviceRows));
  }
  deviceChildren.push(E('div',{'class':'dm-device-dns-note'},[
    E('div',{'class':'dm-device-dns-note-title'},'ⓘ О привязке устройств'),
    E('div',{'class':'dm-device-dns-note-text'},'Список объединяет DHCP-записи и соседей IPv4/IPv6. Наличие в списке не означает, что устройство сейчас онлайн.'),
    E('div',{'class':'dm-device-dns-note-text'},'Привязка действует для обычного DNS на порту 53. Собственный DoH через HTTPS/443 и DoT на порту 853 не перенаправляются.'),
    E('div',{'class':'dm-device-dns-note-text'},'После подключения нового устройства нажмите «Обновить список устройств».')
  ]));
  if(state.deviceBindingNotice&&!deviceNoticeVisible)deviceChildren.push(renderLocalOperationFeedback('device-dns',state.deviceBindingNotice));
  appendInventoryAction(deviceChildren);
  e.appendChild(card('Устройства LAN — привязка к DoH',deviceChildren));
}

function watchdogSlotResult(st,slot,id){
  if(!slot||!id)return null;
  var records=Array.isArray(st.watchdog_last_records)?st.watchdog_last_records:[];
  var record=records.filter(function(d){return String(d.slot||'')===String(slot)&&String(d.id||'')===String(id);})[0];
  if(!record)return null;
  var status=String(record.status||'SKIPPED');
  var kind=status==='OK'?'dm-ok':(status==='SKIPPED'?'dm-off':'dm-bad');
  var label=status==='OK'?'доступен':status==='FAIL'?'не отвечает':status==='NO_LISTENER'?'нет локального порта':'не проверен';
  return badge(kind,'Авто: '+label);
}

function settingToggle(root,title,desc,enabled,key,disabled,disabledReason,statusText,statusClass,mixed){
  var saving=state.busySetting===key;
  var locked=!!state.busy||!!state.jobRunning||!!disabled;
  var attrs={'type':'button','class':'dm-toggle-card'+(enabled&&!mixed?' is-on':'')+(saving?' dm-setting-saving':''),'aria-busy':saving?'true':null,'aria-pressed':mixed?'mixed':enabled?'true':'false','click':function(){if(!locked)setSetting(key,enabled||mixed?0:1,root);}};
  if(locked)attrs.disabled=true;
  var status=saving?'изменение':(statusText||(enabled?'включено':'выключено'));
  var action=saving?'Применяется…':(disabledReason|| (enabled?'Нажмите, чтобы выключить':'Нажмите, чтобы включить'));
  var feedback=settingFeedback('',key);
  return E('div',{'class':'dm-toggle-wrap'},[
    E('button',attrs,[
      E('span',{'class':'dm-toggle-main'},[E('span',{'class':'dm-setting-title'},title),E('span',{'class':'dm-setting-desc'},desc)]),
      E('span',{'class':'dm-toggle-side'},[badge(saving?'dm-warn':(statusClass||(enabled?'dm-ok':'dm-muted')),status),E('span',{'class':'dm-toggle-action'},action)])
    ]),
    feedback?E('div',{'class':'dm-toggle-feedback'},[feedback]):null
  ].filter(Boolean));
}
function watchdogCard(root,st){
  var en=yes(st.watchdog);
  var auto=yes(st.watchdog_autoreplace);
  var busy=state.busySetting==='watchdog' || state.busySetting==='watchdog_autoreplace' || state.busySetting==='watchdog_batch';
  var inputs={};

  function minuteValue(seconds,fallback){
    var n=Number(seconds);
    if(!isFinite(n)||n<=0)n=fallback;
    return Math.max(1,Math.round(n/60));
  }
  function param(name,title,min,max,unit,desc,minutes){
    var value=minutes?minuteValue(st[name],min):Number(st[name]||min);
    var input=E('input',{'type':'number','min':String(min),'max':String(max),'step':'1','value':String(state.watchdogCooldownDraft==null?value:state.watchdogCooldownDraft),'class':'dm-input'});
    input.addEventListener('input',function(){state.watchdogCooldownDraft=input.value;save.style.display=String(input.value)===String(value)?'none':'';});
    inputs[name]=input;
    return E('div',{'class':'dm-watchdog-row'},[
      E('div',{},[
        E('div',{'class':'dm-setting-title'},title),
        E('div',{'class':'dm-setting-desc'},desc)
      ]),
      input,
      E('span',{'class':'dm-setting-range'},min+'–'+max+' '+unit)
    ]);
  }

  var intervalMinutes=minuteValue(st.watchdog_interval,120);
  var failThreshold=Number(st.watchdog_fail_threshold)||2;
  var cooldownMinutes=minuteValue(st.watchdog_repair_cooldown,300);
  var spec=[
    ['watchdog_repair_cooldown','Пауза между попытками восстановления DNS',5,120,'мин','Минимальная пауза перед следующей попыткой восстановления или замены того же слота.',true]
  ];
  var save=btn(busy?'Сохраняю…':'Сохранить настройки','cbi-button-apply',function(){
    if(state.busy)return;
    var values=[],invalid='';
    spec.forEach(function(x){
      var raw=String(inputs[x[0]].value||'').trim(),n=Number(raw);
      var valid=/^\d+$/.test(raw)&&isFinite(n)&&n>=x[2]&&n<=x[3];
      if(!valid){if(!invalid)invalid=x[1]+': от '+x[2]+' до '+x[3]+' '+x[4]+'.';return;}
      values.push(x[6]?Math.round(n*60):Math.round(n));
    });
    if(invalid){
      setSettingFeedback('watchdog_batch',invalid,'error');
      renderNetwork(root,window.dmState||{});
      return;
    }
    clearSettingFeedback();
    state.busy=true;state.busySetting='watchdog_batch';
    renderNetwork(root,window.dmState||{});
    callWatchdogSetting('repair_cooldown',values[0]).then(awaitSettingResult).then(function(r){
      state.busy=false;state.busySetting='';
      if(r&&r.ok)state.watchdogCooldownDraft=null;
      setSettingFeedback('watchdog_batch',r&&r.ok?'Настройки проверки сохранены.':((r&&r.error)||'Не удалось сохранить настройки контроля.'),r&&r.ok?'ok':'error');
      refresh(root,true);
    }).catch(function(err){
      state.busy=false;state.busySetting='';
      setSettingFeedback('watchdog_batch',withRpcError('Не удалось сохранить настройки контроля.',err),'error');
      refresh(root,true);
    });
  },{disabled:!!state.busy});

  save.style.display=state.watchdogCooldownDraft!=null&&String(state.watchdogCooldownDraft)!==String(cooldownMinutes)?'':'none';

  function toggleRow(title,desc,enabled,key,disabled){
    return settingToggle(root,title,desc,enabled,key,disabled,disabled?'Сначала включите проверку DNS.':'');
  }

  var feedback=settingFeedback('','watchdog_batch')||E('span',{'class':'dm-setting-feedback'});
  return E('div',{'class':'dm-watchdog-card'},[
    E('div',{'class':'dm-section-title'},'Контроль текущих DNS'),
    E('div',{'class':'dm-setting-desc'},'Контроль выполняется каждые '+intervalMinutes+' мин: проверяется локальный порт назначенного DoH и DNS-ответ на запрос example.com (для слота RU — yandex.ru). Это проверка рабочего пути, а не полный тест каталога DNS. Профиль не требуется.'),
    toggleRow('Проверка DNS','Проверяет DoH в слотах или системные DoH, если слоты не заданы.',en,'watchdog',false),
    toggleRow('Автозамена DNS','Порог ошибок подряд: '+failThreshold+'. После этого ищет DNS той же категории. При общем сбое сети подбор замены может не завершиться. Пауза между попытками — не менее '+cooldownMinutes+' мин. Системные и пользовательские DoH не заменяются.',auto,'watchdog_autoreplace',!en),
    E('div',{'class':'dm-hint'},'Разовая проверка текущих DoH и дополнительных системных экземпляров доступна на вкладке «Защищённый DNS» кнопкой «Проверить текущие DNS». Она проверяет реальные DoH-endpoint’ы и не включает периодический контроль.'),
    foldSection('watchdog-advanced','Дополнительные параметры',E('div',{},[
      E('div',{'class':'dm-watchdog-list'},spec.map(function(x){return param(x[0],x[1],x[2],x[3],x[4],x[5],x[6]);})),
      E('div',{'class':'dm-watchdog-save'},[save,feedback])
    ]),'dm-watchdog-advanced')
  ]);
}

function renderTestAgeCommon(root,st){
  var current=Number(st.test_age_common)||6;
  var locked=!!state.busy||!!state.jobRunning;
  var presets=[[1,'1 час'],[6,'6 часов'],[12,'12 часов'],[24,'1 день'],[72,'3 дня'],[168,'7 дней']];
  if(!presets.some(function(p){return p[0]===current;}))presets.push([current,current+' ч · текущий']);
  var choices=E('div',{'class':'dm-seg'});
  presets.forEach(function(p){
    var active=current===p[0];
    choices.appendChild(btn(p[1],active?'active cbi-button':'cbi-button',function(){
      if(locked||active)return;
      state.busy=true;state.busySetting='testages';clearSettingFeedback();
      setSettingFeedback('testages','Сохраняю срок результатов…','info');renderCatalog(root);
      callTestAge('all',p[0]).then(awaitSettingResult).then(function(r){
        state.busy=false;state.busySetting='';
        if(r&&r.ok)setSettingFeedback('testages','Срок результатов проверки сохранён.','ok');
        else setSettingFeedback('testages',(r&&r.error)||'Срок результатов проверки не удалось сохранить.','error');
        return refresh(root,true);
      }).catch(function(err){
        state.busy=false;state.busySetting='';setSettingFeedback('testages',withRpcError('Срок результатов проверки не удалось сохранить.',err),'error');refresh(root,true);
      });
    },{disabled:locked,'aria-pressed':active?'true':'false'}));
  });
  return card('Срок результатов проверки',[
    E('div',{'class':'dm-setting-desc'},'Как долго считать результаты проверки DNS актуальными.'),
    choices,settingFeedback('','testages')
  ].filter(Boolean));
}

function cacheCard(root,st){
  var currentTotal=Number(st.cache_total==null?1000:st.cache_total), currentTtl=Number(st.cache_ttl)||0;
  var values=state.cacheDraft||{total:currentTotal,ttl:currentTtl}, locked=!!state.busy||!!state.jobRunning;
  var sizes=[[1000,'Стандартный','1 000 записей'],[4096,'Расширенный','4 096 записей'],[10000,'Большой','10 000 записей']];
  var times=[[0,'Как у DNS-сервера'],[300,'5 минут'],[900,'15 минут'],[1800,'30 минут']];
  function apply(key,value){
    if(state.busy||state.jobRunning||values[key]===value)return;
    var next={total:currentTotal,ttl:currentTtl};next[key]=value;
    state.cacheDraft=next;state.busy=true;state.busySetting='dns_cache';state.busySettingValue=key;
    setSettingFeedback('dns_cache','Применяю настройки…','info');renderNetwork(root,st);
    callSetCache(next.total,next.ttl).then(awaitSettingResult).then(function(r){
      state.cacheDraft=null;
      setSettingFeedback('dns_cache',r&&r.ok?'Настройки кэша сохранены.':((r&&r.error)||'Не удалось применить кэш.'),r&&r.ok?'ok':'error');
      return refresh(root,true);
    }).catch(function(e){state.cacheDraft=null;setSettingFeedback('dns_cache',withRpcError('Не удалось применить кэш.',e),'error');return refresh(root,true);}).finally(function(){
      state.busy=false;state.busySetting='';state.busySettingValue=null;renderNetwork(root,window.dmState||st);
    });
  }
  function choices(items,key){
    var group=E('div',{'class':'dm-seg'});
    items.forEach(function(x){
      var active=values[key]===x[0];
      group.appendChild(btn(x[1]+(x[2]?' · '+x[2]:''),active?'active cbi-button':'cbi-button',function(){apply(key,x[0]);},{disabled:locked||active,busy:active&&pendingSettingChoice('dns_cache',key),'aria-pressed':active?'true':'false'}));
    });
    if(!items.some(function(x){return x[0]===values[key];}))group.appendChild(E('span',{'class':'dm-setting-desc'},'Текущее значение: '+values[key]+(key==='total'?' записей':' сек.')));
    return group;
  }
  return E('div',{'class':'dm-card'},[
    E('div',{'class':'dm-section-title'},'Кэш DNS'),
    E('div',{'class':'dm-setting-desc'},'Кэш основного DNS роутера. Для привязанных устройств кэш отключён. Кэш Steer настраивается отдельно.'),
    E('div',{'class':'dm-section-title'},'Размер кэша'),choices(sizes,'total'),
    E('div',{'class':'dm-section-title'},'Минимальное время хранения'),choices(times,'ttl'),
    E('div',{'class':'dm-setting-desc'},'Если DNS-сервер задал больший срок, он сохраняется. Увеличение срока может сохранять устаревшие адреса.'),
    settingFeedback('','dns_cache')
  ].filter(Boolean));
}
function dnsPortCard(st,animate){
  var hasListeners=Array.isArray(st.dns53_listeners),hasRoutes=Array.isArray(st.dns53_redirects);
  if(!hasListeners&&!hasRoutes)return null;
  var listeners=Object.create(null), groups=[], byScope=Object.create(null);
  (hasListeners?st.dns53_listeners:[]).forEach(function(r){
    if(!r||!r.program||!/^TCP$|^UDP$/.test(r.protocol))return;
    var name=String(r.program), list=listeners[name]||(listeners[name]=[]);
    if(list.indexOf(r.protocol)<0)list.push(r.protocol);
  });
  (hasRoutes?st.dns53_redirects:[]).forEach(function(r){
    if(!r||!r.target)return;
    var owner=String(r.owner||'Правило'),scope=String(r.scope||''),key=JSON.stringify([owner,scope]);
    var group=byScope[key];
    if(!group){group={owner:owner,scope:scope,targets:[]};byScope[key]=group;groups.push(group);}
    if(group.targets.indexOf(String(r.target))<0)group.targets.push(String(r.target));
  });
  var sockets=Object.keys(listeners).map(function(name){
    return E('div',{'class':'dm-dns53-listener'},[
      E('strong',{},name==='?'?'Процесс не определён':name),
      E('span',{'class':'dm-dns53-chips'},['TCP','UDP'].filter(function(proto){return listeners[name].indexOf(proto)>=0;}).map(function(proto){return E('span',{'class':'dm-dns53-proto'},proto);}))
    ]);
  });
  var routes=groups.map(function(group){
    return E('div',{'class':'dm-dns53-route'},[
      E('div',{'class':'dm-dns53-scope'},[E('strong',{},group.owner),E('span',{'class':'dm-mini'},group.scope?(group.scope.indexOf('/')>=0?'Цепочка: ':'Вход: ')+group.scope:'Вход не определён')]),
      E('span',{'class':'dm-dns53-wire','aria-hidden':'true'},'→'),
      E('div',{'class':'dm-dns53-targets'},[E('span',{'class':'dm-mini'},group.targets.length===1?'Назначение':'Назначения')].concat(group.targets.map(function(target){
        return E('code',{},target.charAt(0)===':'?'Локальный порт '+target.slice(1):target);
      })))
    ]);
  });
  return card('DNS · порт 53',[
    E('div',{'class':'dm-dns53-layout'},[
      E('section',{'class':'dm-dns53-section','aria-label':'Кто принимает DNS'},[E('h4',{},'Кто принимает DNS')].concat(sockets.length?sockets:[E('p',{'class':'dm-mini'},hasListeners?'Слушателей не обнаружено.':'Не удалось прочитать список портов.')])),
      E('section',{'class':'dm-dns53-section','aria-label':'Куда перенаправляют правила'},[E('h4',{},'Куда перенаправляют правила')].concat(routes.length?routes:[E('p',{'class':'dm-mini'},hasRoutes?'Правил перенаправления с порта 53 не найдено.':'Не удалось прочитать правила nftables.')]))
    ]),
    E('p',{'class':'dm-mini dm-dns53-note'},'Показаны открытые порты и правила nftables, а не фактический путь запросов. Правила могут действовать только для отдельных интерфейсов или клиентов.')
  ],'dm-dns53-card'+(animate?' dm-dns53-new':''));
}
function localDnsNamesPanel(){
  var list=E('div',{'class':'dm-card-list'});
  var feedback=E('div',{'class':'dm-mini','role':'status','aria-live':'polite'});
  var loaded=false,busy=false;
  function notice(text,kind){
    feedback.replaceChildren(text?E('div',{'class':'dm-inline-msg '+kind},text):document.createTextNode(''));
  }
  function failed(err){return (err&&err.message)||'Не удалось прочитать локальные DNS-имена.';}
  function applyResult(r){
    if(!r||!r.ok||!Array.isArray(r.records))throw new Error((r&&r.error)||'Ответ роутера не получен.');
    loaded=true;draw(r.records);
  }
  var records=[];
  function editor(record,remove){
    var alias=record&&record.type==='CNAME';
    var targets=records.filter(function(row){return row.type==='A'||row.type==='AAAA';}).map(function(row){return row.name;});
    targets=targets.filter(function(target,i){return targets.indexOf(target)===i;}).sort();
    var kind=E('select',{'aria-label':'Тип локальной записи','class':'cbi-input-select'},[
      E('option',{'value':'address'},'IP-адрес'),
      E('option',{'value':'alias','disabled':!targets.length?'':null},'Алиас (CNAME)')
    ]);
    if(alias)kind.value='alias';
    var name=E('input',{'type':'text','maxlength':'253','aria-label':'Локальное имя','placeholder':'nas.lan','value':record?record.name:''});
    var ip=E('input',{'type':'text','maxlength':'45','aria-label':'IP-адрес устройства','placeholder':'IPv4 или IPv6','value':record?record.ip||'':''});
    var target=E('select',{'aria-label':'На какое имя указывает алиас','class':'cbi-input-select'},[
      E('option',{'value':''},'Выберите локальное имя')
    ].concat(targets.map(function(v){return E('option',{'value':v},v);})));
    if(alias)target.value=record.target;
    if(record)name.readOnly=true;
    var description=E('p',{'class':'dm-mini'});
    var status=E('div',{'class':'dm-mini','role':'status','aria-live':'polite'});
    var confirm=btn(remove?'Удалить запись':record?'Сохранить запись':'Добавить запись',remove?'cbi-button-negative':'cbi-button-positive',submit);
    var cancel=btn('Отмена','cbi-button-neutral',function(){if(!busy)hideDnsModal();});
    function isAlias(){return record?alias:kind.value==='alias';}
    function updateType(){
      ip.hidden=!!isAlias();target.hidden=!isAlias();
      description.textContent=isAlias()?'Алиас указывает на существующее локальное имя. Если у устройства изменится IP, менять алиас не нужно.':
        targets.length?'К короткому имени добавится .lan. Введите IPv4 или IPv6 устройства.':
          'К короткому имени добавится .lan. Сохраните IP-адрес устройства, прежде чем добавлять для него алиас.';
    }
    function submit(){
      if(busy)return;
      var hostname=name.value.trim(), cname=!!isAlias();
      var address=cname?(remove?record.target:target.value):ip.value.trim();
      if(!hostname||!address){status.textContent=cname?'Укажите алиас и выберите локальное имя.':'Укажите имя и IP-адрес.';return;}
      busy=true;confirm.disabled=true;cancel.disabled=true;
      status.textContent='Применяю и проверяю DNS…';
      var rpc=remove?callDeleteLocalRecord(hostname,cname?'':address,cname?'CNAME':'',cname?address:''):
        callSaveLocalRecord(hostname,cname?'':address,record?(cname?record.target:record.ip):'',cname?'CNAME':'',cname?address:'');
      rpc.then(function(r){
        applyResult(r);
        hideDnsModal();
        notice(remove?'Запись удалена. DNS отвечает.':'Запись сохранена. DNS отвечает.','ok');
      }).catch(function(err){status.textContent=failed(err);}).finally(function(){busy=false;confirm.disabled=false;cancel.disabled=false;});
    }
    [name,ip].forEach(function(input){input.addEventListener('keydown',function(ev){if(ev.key==='Enter'){ev.preventDefault();submit();}});});
    kind.addEventListener('change',updateType);updateType();
    var fields=remove?[E('p',{},record.name+' → '+(alias?record.target:record.ip))]:[
      description,E('div',{'class':'dm-actions dm-diagnostic-controls'},(record?[name]:[kind,name]).concat([ip,target]))
    ];
    showDnsModal(remove?'Удалить локальную DNS-запись?':record?'Изменить локальную DNS-запись':'Добавить локальное DNS-имя',
      fields.concat([status,E('div',{'class':'right dm-actions'},[cancel,confirm])]));
  }
  function draw(rows){
    records=rows;
    var items=rows.map(function(r){
      return E('div',{'class':'dm-actions'},[
        E('strong',{},r.name),
        E('span',{'class':'dm-muted'},(r.type==='CNAME'?'Алиас → '+r.target:r.type+' · '+r.ip)),
        btn('Изменить','cbi-button-neutral',function(){if(!busy)editor(r,false);},{'aria-label':'Изменить '+r.name+' '+r.type}),
        btn('Удалить','cbi-button-neutral',function(){if(!busy)editor(r,true);},{'aria-label':'Удалить '+r.name+' '+r.type})
      ]);
    });
    if(!items.length)items.push(E('p',{'class':'dm-mini'},'Пока локальных записей нет.'));
    list.replaceChildren.apply(list,items);
  }
  var add=btn('Добавить имя','cbi-button-positive',function(){if(!busy)editor(null,false);},{disabled:true});
  var panel=E('details',{'class':'dm-card dm-fold'},[E('summary',{},'Локальные DNS-имена'),
    E('div',{'class':'dm-fold-content'},[
      E('p',{'class':'dm-mini'},'Имена для устройств в зоне .lan. Работают на обоих движках, если клиент использует DNS роутера.'),
      feedback,list,E('div',{'class':'dm-actions'},[add])
    ])
  ]);
  if(panel.addEventListener)panel.addEventListener('toggle',function(){
    if(!panel.open||busy||loaded)return;
    busy=true;notice('Загружаю записи…','info');
    callLocalRecords().then(function(r){applyResult(r);notice('','info');add.disabled=false;})
      .catch(function(err){notice(failed(err),'error');}).finally(function(){busy=false;});
  });
  return panel;
}

function renderNetwork(root,st){
function domainDiagnosticCard(){
  var input=E('input',{'type':'text','placeholder':'example.com или 192.168.1.20','aria-label':'Домен или IP-адрес','maxlength':'253'});
  var result=E('div',{'class':'dm-mini dm-diagnostic-result','role':'status','aria-live':'polite'});
  var resize;
  function changeResult(write){
    var motion=result.isConnected&&typeof result.animate==='function'&&!dnsMotionReduced();
    var before=motion?result.getBoundingClientRect().height:0;
    if(resize){resize.cancel();resize=null;}
    write();
    if(!motion)return;
    var after=result.getBoundingClientRect().height;
    if(Math.abs(after-before)<1)return;
    resize=result.animate([{height:before+'px',overflow:'clip'},{height:after+'px',overflow:'clip'}],
      {duration:dmFeedbackExitMs,easing:'cubic-bezier(.30,.28,.36,1)'});
  }
  function message(text,kind){return E('p',{'class':'dm-inline-msg dm-operation-result '+kind},[text]);}
  function feedback(text,kind){changeResult(function(){result.replaceChildren(message(text,kind));});}
  var inputRevision=0, automaticType=null;
  function clearResult(){inputRevision++;changeResult(function(){result.textContent='';});}
  function isAddress(value){return value.indexOf(':')>=0||/^(?:[0-9]{1,3}[.]){3}[0-9]{1,3}$/.test(value);}
  function syncAddressType(){
    if(isAddress(input.value.trim())){
      if(type.value!=='PTR'){automaticType=type.value||'A';type.value='PTR';}
    }else if(automaticType){
      type.value=automaticType;automaticType=null;
    }
  }
  var type=E('select',{'class':'cbi-input-select','aria-label':'Тип DNS-записи'},[
    ['A','A · IPv4'],['AAAA','AAAA · IPv6'],['PTR','Имя по IP · локально'],['CNAME','CNAME · алиас'],['MX','MX · почта'],['TXT','TXT · текст'],['HTTPS','HTTPS'],['SVCB','SVCB']
  ].map(function(item){return E('option',{'value':item[0]},[item[1]]);}));
  if(input.addEventListener)input.addEventListener('input',function(){syncAddressType();clearResult();});
  if(type.addEventListener)type.addEventListener('change',function(){automaticType=null;clearResult();});
  var button=btn('Проверить','cbi-button',function(){
    syncAddressType();
    var domain=input.value.trim(), qtype=type.value||'A', revision=inputRevision;
    function isCurrent(){return revision===inputRevision&&input.value.trim()===domain&&(type.value||'A')===qtype;}
    if(!domain){feedback('Введите домен или IP-адрес.','error');return;}
    button.disabled=true;button.classList.add('dm-pending');button.setAttribute('aria-busy','true');feedback('Проверяю…','info');
    callDiagnoseDomain(domain,qtype).then(function(r){
      button.disabled=false;button.classList.remove('dm-pending');button.removeAttribute('aria-busy');
      if(!isCurrent())return;
      if(!r||!r.ok){feedback((r&&r.error)||'Не удалось выполнить проверку.','error');return;}
      if((r.qtype||'A')!==qtype){feedback('DNS-тип не подтверждён сервером. Обновите DNS Manager и перезагрузите страницу.','error');return;}
      if(qtype==='PTR'){
        if(r.scope!=='local'){feedback('Роутер не подтвердил локальный режим PTR.','error');return;}
        var ptrOutcomes={record:['Найдено локальное имя для '+domain+'.','ok'],local_miss:['Локальное имя для этого IP не найдено.','info'],
          timeout:['Локальный DNS не ответил вовремя.','error'],dns_error:['Локальный DNS вернул ошибку.','error'],unknown:['Не удалось разобрать ответ локального DNS.','error']};
        var ptrStatus=ptrOutcomes[r.outcome]||ptrOutcomes.unknown;
        changeResult(function(){
          result.replaceChildren(message(ptrStatus[0],ptrStatus[1]),
            r.answer?E('pre',{},[r.answer]):E('span',{},[]),
            E('p',{'class':'dm-mini'},'По локальным DNS-записям, hosts и DHCP. Сетевой запрос не отправлялся.'));
        });
        return;
      }
      var outcomes={record:['DNS роутера вернул запись '+qtype+'.','ok'],address:['DNS роутера вернул запись A.','ok'],nxdomain:['DNS роутера ответил: домен не найден (NXDOMAIN).','info'],nodata:['DNS роутера ответил, но записи '+qtype+' нет.','info'],timeout:['Не удалось связаться с локальным DNS или дождаться ответа.','error'],dns_error:['DNS роутера вернул ошибку.','error'],unknown:['Не удалось определить результат ответа DNS.','error']};
      var status=outcomes[r.outcome]||(r.query_ok?['Ответ DNS роутера:','ok']:['Не удалось получить ответ DNS роутера.','error']);
      changeResult(function(){
        result.replaceChildren(message(status[0],status[1]),
          E('pre',{},[r.answer||'Нет ответа']),
          E('p',{},'Настроенный движок: '+(r.engine||'не определён')),
          E('p',{},'Настроенные правила DNS Manager: '+r.configured_rules),
          E('p',{},'Проверка Steer:'),
          E('pre',{},[r.steer||'Нет данных']),
          E('p',{},'Запрос выполнен с роутера. Путь устройства может отличаться; фактически ответивший внешний DNS не определён.'));
      });
    }).catch(function(){button.disabled=false;button.classList.remove('dm-pending');button.removeAttribute('aria-busy');if(isCurrent())feedback('Не удалось выполнить проверку.','error');});
  });
  return card('Диагностика DNS',[E('p',{'class':'dm-mini'},'Домен: запись и правила DNS. IP-адрес: имя из локальных записей роутера. Для DNS-типов кроме A и AAAA нужен bind-dig.'),E('div',{'class':'dm-actions dm-diagnostic-controls'},[input,type,button]),result]);
}
  var e=root.querySelector('#dm-network');if(!e)return;
  var diagnostic=state.domainDiagnosticCard||(state.domainDiagnosticCard=domainDiagnosticCard());
  var diagnosticFocus=typeof document!=='undefined'&&diagnostic.contains&&diagnostic.contains(document.activeElement)?document.activeElement:null;
  e.innerHTML='';
  var body=st.dnscrypt_engine==='dnsproxy'?[cacheCard(root,st)]:st.dnscrypt_engine==='dnscrypt-proxy2'
    ? [E('div',{'class':'dm-watchdog-card'},[
        settingToggle(root,'Проверка DNS','Каждые 2 минуты проверяется ответ DNSCrypt. При повторном сбое и наличии связи служба перезапускается один раз. Профиль не меняется.',yes(st.watchdog),'watchdog',false),
        yes(st.watchdog)&&Number(st.watchdog_last_failed)>0&&(st.watchdog_last_records||[]).some(function(r){return r.id==='dnscrypt_pool'&&r.status==='FAIL';})?E('div',{'class':'dm-inline-msg error'},'DNSCrypt не ответил при последней проверке ('+dateText(st.watchdog_last_check)+'). Проверьте подключение и DNS-серверы.'):null,
        E('div',{'class':'dm-setting-desc'},'DNSCrypt автоматически выбирает доступные серверы из выбранного набора. Профиль не меняется.'),
        settingToggle(root,'Принудительный DNS','Направляет обычные DNS-запросы устройств на DNS роутера. Если перехват выполняет Steer, управление находится в Steer.',Number(st.dnscrypt_forced_dns)===1||Number(st.steer_dns_active)===1,'force',Number(st.steer_dns_active)===1&&Number(st.dnscrypt_forced_dns)!==1,Number(st.steer_dns_active)===1&&Number(st.dnscrypt_forced_dns)!==1?'Настраивается в Steer.':'',Number(st.dnscrypt_forced_dns)===1?'включён':Number(st.steer_dns_active)===1?'перехват Steer':'выключен')
      ].filter(Boolean))]
    : [watchdogCard(root,st), cacheCard(root,st)];
  e.appendChild(diagnostic);
  e.appendChild(state.localDnsNamesPanel||(state.localDnsNamesPanel=localDnsNamesPanel()));
  if(diagnosticFocus&&diagnosticFocus.focus)diagnosticFocus.focus({preventScroll:true});
  e.appendChild(card('Сетевой тюнинг',body));
  var pathSignature=JSON.stringify([st.dns53_listeners,st.dns53_redirects]);
  var dns53=dnsPortCard(st,state.dns53VisualSignature!==pathSignature);
  if(dns53){e.appendChild(dns53);state.dns53VisualSignature=pathSignature;}
  var journalCrypt=st.dnscrypt_engine==='dnscrypt-proxy2';
  var journalLAN=yes(st.hdp_query_log), journalResolver=journalCrypt&&yes(st.dc_query_log);
  var journalHasPool=journalCrypt&&(Number(st.dnscrypt_auto_catalog)===1||!!(st.dnscrypt_servers||[]).length);
  var journalBoth=journalHasPool||journalResolver;
  var journalPartial=journalBoth&&journalLAN!==journalResolver;
  var journalLocked=journalResolver&&!journalHasPool;
  e.appendChild(card('Журнал DNS',[settingToggle(root,'Записывать DNS-запросы',
    journalBoth?'Устройства, резолверы и кэш в одном журнале. Изменение может ненадолго перезапустить DNS.':
      'Запросы устройств сохраняются в системном журнале роутера.',
    journalLAN&&(!journalBoth||journalResolver),journalBoth?'dc_journal':'hdp_query_log',
    journalLocked,journalLocked?'Сначала настройте набор DNS-серверов.':journalPartial?'Нажмите, чтобы выключить журнал.':'',
    journalPartial?'частично':'',journalPartial?'dm-warn':'',journalPartial),
      journalResolver&&st.dc_query_log_format==='tsv'?E('div',{'class':'dm-inline-msg'},[
        E('p',{'class':'dm-mini'},'Старый формат не показывает ответы из кэша DNSCrypt. Смена формата перезапустит DNSCrypt.'),
        btn('Обновить формат журнала','cbi-button',function(){setSetting('dc_log_upgrade',1,root);},{disabled:!yes(st.dnscrypt_running)||!!state.busy||!!state.jobRunning,busy:state.busySetting==='dc_log_upgrade'})
      ]):null,
      settingFeedback('','dc_log_upgrade')
  ].filter(Boolean)));

  if(st.dnscrypt_engine==='dnscrypt-proxy2'){
    var noPool=Number(st.dnscrypt_auto_catalog)!==1&&!(st.dnscrypt_servers||[]).length;
    var why=noPool?'Сначала настройте набор DNS-серверов.':'';
    var cacheLocked=noPool||!yes(st.dc_cache)||!!state.busy||!!state.jobRunning;
    function cacheOptions(key,current,options){
      return E('div',{'class':'dm-seg'},options.map(function(option){
        var selected=Number(current)===option[0];
        return btn(option[1],selected?'active cbi-button':'cbi-button',function(){setSetting(key,option[0],root);},{disabled:cacheLocked||selected,busy:pendingSettingChoice(key,option[0]),'aria-pressed':selected?'true':'false'});
      }));
    }
    e.appendChild(card('Настройки DNSCrypt',[
      settingToggle(root,'Кэш DNSCrypt','Сохраняет ответы DNS до истечения срока их действия.',yes(st.dc_cache),'dc_cache',noPool,why),
      E('div',{'class':'dm-section-title'},'Размер кэша'),
      cacheOptions('dc_cache_size',st.dc_cache_size==null?4096:st.dc_cache_size,[[1000,'Стандартный · 1 000'],[4096,'Расширенный · 4 096'],[10000,'Большой · 10 000']]),
      settingFeedback('','dc_cache_size'),
      E('div',{'class':'dm-section-title'},'Минимальное время хранения'),
      cacheOptions('dc_cache_ttl',st.dc_cache_ttl==null?0:st.dc_cache_ttl,[[0,'Как у DNS-сервера'],[300,'5 минут'],[900,'15 минут'],[1800,'30 минут']]),
      E('div',{'class':'dm-setting-desc'},'Увеличение срока может сохранять устаревшие адреса.'),
      settingFeedback('','dc_cache_ttl'),
      settingToggle(root,'Только TCP','Использовать TCP для связи с DNS-серверами. Может увеличить задержку; шифрование работает и через UDP.',yes(st.dc_force_tcp),'dc_force_tcp',noPool,why),
      settingToggle(root,'Не возвращать IPv6-адреса (AAAA)','Возвращать пустой ответ на запросы адресов IPv6 (AAAA). Может мешать работе некоторых устройств.',yes(st.dc_block_ipv6),'dc_block_ipv6',noPool,why),
      settingToggle(root,'Блокировать короткие имена','Отвечать на запросы A и AAAA для имён без домена, не передавая их DNS-серверам.',yes(st.dc_block_unqualified),'dc_block_unqualified',noPool,why),
      settingToggle(root,'Блокировать локальные домены','Отвечать на запросы локальных зон, не передавая их DNS-серверам.',yes(st.dc_block_undelegated),'dc_block_undelegated',noPool,why)
    ].filter(Boolean)));
  }
  if(st.dnscrypt_engine==='dnsproxy')return;
  var browserEnabled=yes(st.browser_dns), browserLoaded=yes(st.browser_dns_loaded);
  e.appendChild(card('Браузеры и DNS',[
    settingToggle(root,'Предлагать браузерам использовать DNS роутера',
      'Подсказывает Firefox и Частному узлу iCloud не включать собственный DNS автоматически. Ручные настройки браузеров могут это игнорировать.',
      browserEnabled,'browser_dns',false,'',browserEnabled&&!browserLoaded?'не применено':'',browserEnabled&&!browserLoaded?'dm-bad':''),
    browserEnabled&&!browserLoaded?btn('Повторить применение','cbi-button-neutral',function(){setSetting('browser_dns',1,root);},
      {disabled:!!state.busy||!!state.jobRunning,busy:pendingSettingChoice('browser_dns',1)}):null,
    E('div',{'class':'dm-mini'},st.dnscrypt_engine==='dnscrypt-proxy2'
      ? 'DNSCrypt сам подсказывает Firefox использовать DNS роутера, даже когда эта настройка выключена. Кнопка управляет дополнительной подсказкой менеджера для Firefox и Частного узла iCloud. Правила Steer и DNS отдельных устройств могут обрабатывать запросы отдельно.'
      : 'После выключения те же подсказки могут остаться из-за других настроек. Правила Steer и DNS отдельных устройств также могут обрабатывать запросы отдельно.')
  ].filter(Boolean)));
}
function ntpPresetName(p){
  var map={
    vniiftri_moscow:'ВНИИФТРИ',
    nist_ip:'NIST',
    cf_ip:'Cloudflare',
    google_ip:'Google',
    openwrt_default:'Стандарт OpenWrt',
    other:'ДРУГОЕ'
  };
  return map[String(p||'')]||'Не выбран';
}
function ntpPresetServers(p){
  var map={
    vniiftri_moscow:'89.109.251.21, 89.109.251.22, 89.109.251.23, 89.109.251.24, 89.109.251.25',
    nist_ip:'129.6.15.28, 129.6.15.29, 129.6.15.30, 129.6.15.27, 129.6.15.26',
    cf_ip:'162.159.200.1, 162.159.200.123',
    google_ip:'216.239.35.0, 216.239.35.4, 216.239.35.8, 216.239.35.12'
  };
  return map[String(p||'')]||'';
}
function ntpActualPreset(servers){
  var cur=String(servers||'').trim().split(/\s+/).filter(function(x){return x;}).join(' ');
  if(!cur)return 'none';
  if(cur==='0.openwrt.pool.ntp.org 1.openwrt.pool.ntp.org 2.openwrt.pool.ntp.org 3.openwrt.pool.ntp.org')return 'openwrt_default';
  var ids=['vniiftri_moscow','nist_ip','cf_ip','google_ip'];
  for(var i=0;i<ids.length;i++){
    var expected=String(ntpPresetServers(ids[i])||'').split(',').map(function(x){return String(x).trim();}).filter(function(x){return x;}).join(' ');
    if(cur===expected)return ids[i];
  }
  return 'other';
}
function renderTime(root,st){
  var e=root.querySelector('#dm-time');if(!e)return;
  var focus=typeof document!=='undefined'&&document.activeElement;
  var focusedPreset=focus&&focus.getAttribute&&focus.getAttribute('data-dm-ntp-preset');
  if(focusedPreset&&e.contains(focus))e.__dmTimeFocus=focusedPreset;
  else if(focus!==e)e.__dmTimeFocus=null;
  e.innerHTML='';
  var preset=String(st.ntp_preset||'');
  var servers=String(st.ntp_servers||'').trim();
  preset=ntpActualPreset(servers);
  var selected=ntpPresetName(preset);
  var body=[];
  body.push(E('div',{'class':'dm-hint'},'Нажатие сразу применяет набор NTP-серверов. Список показывает настройки, а не факт синхронизации часов.'));
  body.push(E('div',{'class':'dm-grid2'},[
    row('Выбранный набор',selected)
  ]));
  var presets=[
    ['vniiftri_moscow','ВНИИФТРИ','Российские серверы времени по IP'],
    ['nist_ip','NIST','Серверы NIST по IP'],
    ['cf_ip','Cloudflare','Серверы Cloudflare по IP'],
    ['google_ip','Google','Серверы Google по IP']
  ];
  body.push(E('div',{'class':'dm-section-title'},'Наборы серверов'));
  presets.forEach(function(x){
    var active=preset===x[0];
    var locked=state.busySetting==='ntp', saving=pendingSettingChoice('ntp',x[0]);
    var addresses=ntpPresetServers(x[0]).split(', '), addressNodes=[x[2]+' · '];
    addresses.forEach(function(ip,i){if(i)addressNodes.push(' ');addressNodes.push(E('span',{'style':'white-space:nowrap'},ip+(i<addresses.length-1?',':'')));});
    var attrs={'type':'button','data-dm-ntp-preset':x[0],'class':'dm-toggle-card'+(active?' is-on':'')+(saving?' dm-setting-saving':''),'aria-busy':saving?'true':null,'aria-pressed':active?'true':'false','click':function(){
      if(state.busySetting==='ntp'||active)return;
      state.timeNoticePreset=x[0];state.busy=true;state.busySetting='ntp';state.busySettingValue=x[0];state.pageNotice.time='Применяю набор серверов времени…';state.timeNoticeType='info';
      renderTime(root,window.dmState||{});
      callNtp(x[0]).then(awaitSettingResult).then(function(r){
        state.busy=false;state.busySetting='';state.busySettingValue=null;
        if(r&&r.ok){
          state.timeNoticeType='ok';state.pageNotice.time='Набор серверов времени «'+x[1]+'» применён.';
          return refresh(root,true);
        }
        state.timeNoticeType='error';state.pageNotice.time=(r&&r.error)||'Не удалось применить набор серверов времени.';
        renderTime(root,window.dmState||{});
      }).catch(function(err){
        state.busy=false;state.busySetting='';state.busySettingValue=null;state.timeNoticeType='error';
        state.pageNotice.time=withRpcError('Не удалось применить серверы точного времени.',err);
        renderTime(root,window.dmState||{});
      });
    }};
    if(locked)attrs.disabled=true;
    body.push(E('div',{'style':'margin-bottom:8px'},[E('button',attrs,[
      E('span',{'class':'dm-toggle-main'},[E('span',{'class':'dm-setting-title'},x[1]),E('span',{'class':'dm-setting-desc'},addressNodes)]),
      E('span',{'class':'dm-toggle-side'},[badge(active?'dm-ok':'dm-muted',active?'применён':'применить')])
    ]),state.timeNoticePreset===x[0]?timeFeedback():null].filter(Boolean)));
  });
  function timeFeedback(){
    var msg=state.pageNotice.time;
    return managedFeedback('time-preset',msg,state.timeNoticeType||'info',function(){
      if(state.pageNotice.time===msg){state.pageNotice.time='';state.timeNoticePreset='';}
    });
  }
  body.push(E('div',{'class':'dm-section-title'},'Текущие серверы времени'));
  if(servers){
    body.push(E('div',{'class':'dm-log','style':'max-height:none;overflow:visible'},servers.split(/\s+/).filter(function(x){return x;}).join('\n')));
  }else{
    body.push(E('div',{'class':'dm-hint'},'Серверы времени не настроены.'));
  }
  if(state.pageNotice.time&&!state.timeNoticePreset)body.unshift(timeFeedback());
  e.appendChild(card('Серверы точного времени',body));
  // The notice follows its button. On small screens keep it clear of the fixed navigation.
  var notice=e.querySelector('[data-dm-feedback="time-preset"].dm-feedback-arrival');
  if(notice&&notice.getBoundingClientRect&&notice.scrollIntoView){
    var nav=root.querySelector('.dm-mobile-nav');
    var edge=nav&&nav.getClientRects().length?nav.getBoundingClientRect().top:window.innerHeight;
    if(notice.getBoundingClientRect().bottom+12>edge)
      notice.scrollIntoView({block:'end',behavior:dnsMotionReduced()?'instant':'smooth'});
  }
  if(e.__dmTimeFocus){
    var target=e.querySelector('[data-dm-ntp-preset="'+e.__dmTimeFocus+'"]');
    if(target&&!target.disabled){
      e.__dmTimeFocus=null;
      target.focus({preventScroll:true});
    }else if(target&&focus!==e){
      e.setAttribute('tabindex','-1');
      e.focus({preventScroll:true});
    }
  }
}

function saveCustomDns(nameInput,urlInput,root,protocol){
  if(state.busy||!nameInput||!urlInput)return;
  if(state.pageNotice&&state.pageNotice.catalog&&state.pageNotice.catalog.type)state.pageNotice.catalog='';
  var name=String(nameInput.value||'').trim();
  var url=String(urlInput.value||'').trim(),crypt=protocol==='dnscrypt';
  if(crypt)state.customDnscryptDraft={name:name,url:url};else state.customDnsDraft={name:name,url:url};
  var noticeKey=crypt?'customDnscryptNotice':'customDnsNotice';
  // Submitting may beat the native details toggle event. Keep errors visible.
  state.openSections=state.openSections||{};
  state.openSections[crypt?'custom-dnscrypt':'custom-doh']=true;
  var st=window.dmState||{}, usingDnscrypt=st.dnscrypt_engine==='dnscrypt-proxy2';
  if(!name||!url){
    state[noticeKey]={type:'error',text:crypt?'Укажите название и DNSCrypt stamp в формате sdns://.':'Заполните название DNS и HTTPS URL DoH.'};
    renderCatalog(root);
    return;
  }
  state.busy=true;
  state[noticeKey]={type:'info',text:crypt?'Сохраняю пользовательский DNSCrypt…':'Сохраняю пользовательский DoH…'};
  renderCatalog(root);
  callAddCustomDns(name,url,crypt?'dnscrypt':'doh').then(awaitSettingResult).then(function(r){
    state.busy=false;
    if(r&&r.ok){
      state.category='custom';
      if(crypt)state.catalogProtocol='native';
      else if(usingDnscrypt)state.catalogProtocol='doh';
      state.catalogCountry='all';
      state.offset=0;
      window.dmCatalog=null;
      state.catalogLoaded=false;
      if(crypt){state.customDnscryptDraft={name:'',url:''};state.customDnscryptNotice={type:'ok',id:r.id,text:'DNSCrypt-сервер добавлен. Проверьте его, затем нажмите «Добавить в набор». Он сохранится отдельно от официального каталога.'};}
      else {
        var next=usingDnscrypt?(dnscryptOptions(st).protocol==='native'?
          ' Для добавления в набор нужен режим DNSCrypt, который разрешает DoH.':
          ' Проверьте его и добавьте в набор DNSCrypt.'):
          ' Откройте «Мои DNS», проверьте его и назначьте в слот.';
        state.customDnsDraft={name:'',url:''};
        state.customDnsNotice={type:'ok',id:r.id,text:'DNS «'+(r.name||name)+'» добавлен.'+next};
      }
      setAction(true,crypt?'Пользовательский DNSCrypt добавлен.':'Пользовательский DoH добавлен.');
      refresh(root,true);
    }else{
      var msg=(r&&r.error)||(crypt?'Не удалось сохранить пользовательский DNSCrypt.':'Не удалось сохранить пользовательский DoH.');
      state[noticeKey]={type:'error',text:msg};
      renderCatalog(root);
    }
  }).catch(function(err){
    state.busy=false;
    var msg=withRpcError(crypt?'Не удалось сохранить пользовательский DNSCrypt.':'Не удалось сохранить пользовательский DoH.',err);
    state[noticeKey]={type:'error',text:msg};
    renderCatalog(root);
  });
}

// Use the current official display names even when an older catalog is installed.
var CATALOG_DISPLAY_NAMES={pereval_free:'Pereval Free',"semqka":"Semqka DNS [RU/EU]","tamaev":"Tamaev DNS [RU/EU]","astracat":"AstraCat DNS [RU/EU]","malw_link":"Malw.link [Global]","malw_cloudflare":"Malw.link Cloudflare [Global]","geohide":"GeoHide DNS [RU]","geohide_8443":"GeoHide DNS :8443 [RU]","geohide_eu":"GeoHide EU [EU]","geohide_us":"GeoHide US [US]","comss_bypass":"Comss.one [RU/EU]","dns_ai_ru":"DNS-AI.RU [RU/EU]","wlrus":"Wlrus DNS [RU/EU]","geodema":"Geodema DNS [RU/EU]","bezmezhau":"Bezmezhau DNS [RU/EU]","dagami":"Dagami DNS · основной","webshift":"WebShift DNS [RU/EU]","yo1nk":"YO1NK DNS [RU/EU]","zapret_moe":"Zapret.moe DNS [RU/EU]","shecan":"Shecan [Asia]","nulls_proxy":"NullsProxy DNS [Global]","xbox_dns":"Xbox DNS [RU/EU]","bebas_unfiltered":"BebasDNS Unfiltered [Asia]","dns4all":"DNS4all [EU]","dns4eu_unfiltered":"DNS4EU Unfiltered [EU]","cloudflare_clean":"Cloudflare [Global]","google_clean":"Google Public DNS [Global]","quad9_unfiltered":"Quad9 · без блокировки угроз","adguard_unfiltered":"AdGuard Unfiltered [Global]","controld_p0":"Control D Unfiltered [Global]","controld_uncensored":"Control D Uncensored [Global]","he_public":"Hurricane Electric Public Recursor [US]","18bit_cn":"18Bit DNS [Asia]","aa_dns":"Andrews & Arnold [EU]","aquilenet":"Aquilenet DNS [EU]","belnet":"Belnet DNS [EU]","cynthia":"CynthiaLabs DNS [Global]","digitalsize":"DigitalSize DNS [EU]","dnshome":"DNSHome [EU]","one_dns_pure":"OneDNS Pure [Asia]","dns_pub":"DNSPod Public DNS [Asia]","dns_fdn0":"FDN DNS 0 [EU]","dns_fdn1":"FDN DNS 1 [EU]","doh_lacontrevoie":"LaContreVoie DNS [EU]","doh_seby":"Seby DNS [Global]","dns_surfshark":"Surfshark DNS [Global]","hostux":"Hostux DNS [EU]","nextdns_fast":"NextDNS [Global]","nextdns_anycast":"NextDNS Anycast [Global]","dns_sb":"DNS.SB [Global]","cubedns":"CubeDNS [Global]","applied_privacy":"Applied Privacy [EU]","cznic_odvr":"CZ.NIC ODVR [EU]","digitale_gesellschaft":"Digitale Gesellschaft [EU]","cira_private":"CIRA Canadian Shield · Private [CA]","wikimedia":"Wikimedia DNS [Global]","pumplex":"PumpleX [EU]","ffmuc":"FFMUC [EU]","ahadns":"AhaDNS [EU]","rethinkdns":"RethinkDNS [Asia]","libredns_clean":"LibreDNS [EU]","njalla":"Njalla [EU]","cloudflare_security":"Cloudflare Security [Global]","quad9_secure":"Quad9 Secure [Global]","quad9_ecs":"Quad9 Secure ECS [Global]","controld_p1":"Control D Malware [Global]","opendns_standard":"OpenDNS · Standard","cleanbrowsing_security":"CleanBrowsing Security [Global]","dns4eu_protective":"DNS4EU Protective [EU]","cert_ee":"CERT-EE [EU]","cira_protected":"CIRA Canadian Shield · Protected [CA]","one_dns_block":"OneDNS Block [Asia]","hagezi_root":"HaGeZi Root [EU]","hagezi_wurzn":"HaGeZi Wurzn [EU]","hagezi_juuri":"HaGeZi Juuri [EU]","hagezi_ctif":"HaGeZi CTIF [EU]","openbld_ada":"OpenBLD ADA [EU]","openbld_ric":"OpenBLD RIC [EU]","dnsforge_strict":"dnsforge Strict [EU]","dnsbunker":"DNSBUNKER Pro+TIF [EU]","nsec_arnor":"arnor.org [EU]","switch_ch":"SWITCH Public DNS [CH]","dynx":"DynX DNS Adblock [EU]","paesa":"Paesa DNS [EU]","anon_no":"Anon.no DNS [EU]","adguard_default":"AdGuard DNS [Global]","controld_p2":"Control D Ads+Tracking [Global]","dns4eu_noads":"DNS4EU No Ads [EU]","libredns_ads":"LibreDNS Ads [EU]","dnsguard":"DNSGuard [EU]","nwps_standard":"NWPS.fi Standard [EU]","angry_im":"Angry.im [Global]","dns_bebas_default":"BebasDNS [Asia]","blokada":"Blokada DNS [Global]","comss_adblock_bypass":"Comss Router · без рекламы [RU/EU]","dnsforge":"dnsforge [EU]","cloudflare_family":"Cloudflare Family [Global]","adguard_family":"AdGuard Family [Global]","controld_family":"Control D Family [Global]","opendns_family":"OpenDNS · FamilyShield","cleanbrowsing_adult":"CleanBrowsing Adult [Global]","cleanbrowsing_family":"CleanBrowsing Family [Global]","dns4eu_child":"DNS4EU Child [EU]","dns4eu_child_noads":"DNS4EU Child No Ads [EU]","dns_for_family":"DNS for Family [EU]","cira_family":"CIRA Canadian Shield · Family [CA]","nwps_kids":"NWPS.fi Kids [EU]","dnsforge_youth":"dnsforge Youth Protection [EU]","yandex_ru":"Yandex RU [RU]","yandex_safe":"Yandex Safe [RU]","yandex_family":"Yandex Family [RU]","iijjp":"IIJ Public DNS [Asia]","cznic_odvr_doh":"CZ.NIC ODVR (тот же адрес)","cznic_odvr_query":"CZ.NIC ODVR [CZ]","dagami_luma":"Dagami DNS · резерв Luma"};
function catalogDisplayName(d){
  var name=String((!isUserDnsRecord(d)&&CATALOG_DISPLAY_NAMES[d.id])||d.name||d.id||'');
  if(/^sdns:\/\//.test(String(d.url||'')))name=name.replace(/\s*\(DNSCrypt\)/i,'');
  var region=String(d.region||'').trim();
  if(/^sdns:\/\//.test(String(d.url||'')) && /^[a-z]{2}$/i.test(region) && !/\[[^\]]+\]$/.test(name))name+=' ['+region.toUpperCase()+']';
  return name;
}
function isUserDnsRecord(d){
  return !!(d&&d.category==='custom'&&/^custom_[0-9]{3}$/.test(String(d.id||'')));
}
function deleteCustomDns(d,root){
  if(state.busy||state.jobRunning||!isUserDnsRecord(d))return;
  function notice(type,text){state.pageNotice.catalog={type:type,text:text};}
  confirmAction('Удалить пользовательский DNS?',[['Название',d.name||d.id],[/^sdns:\/\//.test(String(d.url||''))?'Штамп DNSCrypt':'URL DoH',d.url||'—'],['Важно','Удалится только эта пользовательская запись. Встроенные DNS не затрагиваются.']],function(){
    if(state.busy||state.jobRunning)return;
    state.busy=true;
    notice('info','Удаляю пользовательский DNS…');
    renderCatalog(root);
    callDeleteCustomDns(d.id).then(awaitSettingResult).then(function(r){
      state.busy=false;
      if(r&&r.ok){
        ['customDnsNotice','customDnscryptNotice'].forEach(function(key){
          if(state[key]&&state[key].id===d.id)state[key]=null;
        });
        state.category='custom';state.catalogCountry='all';state.offset=0;window.dmCatalog=null;state.catalogLoaded=false;
        notice('ok','Пользовательский DNS «'+(d.name||d.id)+'» удалён.');
        setAction(true,'Пользовательский DNS удалён.');
        refresh(root,true);
      }else{
        var msg=(r&&r.error)||'Не удалось удалить пользовательский DNS.';
        notice('error',msg);setAction(false,msg);renderCatalog(root);
      }
    }).catch(function(err){
      state.busy=false;
      var msg=withRpcError('Не удалось удалить пользовательский DNS.',err);
      notice('error',msg);setAction(false,msg);renderCatalog(root);
    });
  },'Удалить');
}

function dnscryptCatalogBadge(st,id){
  var latency=dnscryptCatalogLatency(st,id);
  if(latency===-1)return badge('dm-bad','недоступен');
  if(latency===-2)return badge('dm-muted','не удалось проверить');
  return latency!==null&&latency>=0
    ? badge('dm-ok',String(latency)+' мс · последний замер')
    : badge('dm-muted','нет данных');
}
function dnscryptCatalogLatency(st,id){
  var results={};try{results=JSON.parse(st.dnscrypt_catalog_results||'{}');}catch(e){}
  var latency=results[String(id)];
  return latency!=null&&/^-?\d+$/.test(String(latency))?Number(latency):null;
}
function catalogProgressView(p,running,result){
  p=p||{};
  var done=Number(p.done||0),total=Number(p.total||0),ok=Number(p.ok||0),fail=Number(p.fail||0);
  var stopping=running&&state.catalogStopping;
  var title=running?(stopping==='draining'?'Дожидаюсь конца текущей группы':stopping?'Запрашиваю остановку':total?'Проверяю DNS-серверы':'Собираю список серверов'):
    result==='stopped'?'Проверка остановлена':result==='failed'?'Проверка не завершена':'Проверка завершена';
  var summary=total?'Проверено '+done+' из '+total+' · доступно: '+ok+' · не ответили: '+fail+
    (done-ok-fail>0?' · без результата: '+(done-ok-fail):''):
    running?'Подготавливаю серверы выбранных фильтров…':'Нет данных о количестве проверенных серверов.';
  return {title:title,summary:summary,pct:total>0?Math.max(0,Math.min(100,Math.round(done*100/total))):0,
    phase:stopping==='draining'?'Новая группа не запустится. Готовые результаты сохранятся.':running&&p.phase?'Сейчас: '+p.phase:'',mode:running?(stopping==='draining'?'draining':total?'running':'preparing'):result||'done'};
}
function catalogProgressCard(p,running,result){
  var v=catalogProgressView(p,running,result);
  return card(running?'Ход проверки':'Результат проверки',[
    E('div',{'class':'dm-catalog-progress-status','data-progress-state':v.mode,'data-dm-catalog-progress-live':running?'':null},[
      E('i',{'class':'dm-catalog-progress-lamp','aria-hidden':'true'}),
      E('strong',{'data-progress-title':'','role':'status'},v.title),
      E('span',{'class':'dm-catalog-progress-value','data-progress-value':''},v.pct+'%')
    ]),
    E('div',{'class':'dm-catalog-progress-track','role':'progressbar','aria-label':'Проверено серверов DNS','aria-valuemin':'0','aria-valuemax':'100','aria-valuenow':String(v.pct)},[
      E('i',{'class':'dm-catalog-progress-fill','style':'width:'+v.pct+'%'})
    ]),
    E('div',{'class':'dm-catalog-progress-count','data-progress-count':''},v.summary),
    E('div',{'class':'dm-mini dm-catalog-progress-phase','data-progress-phase':'','hidden':running||v.phase?null:true},v.phase)
  ].concat(!running&&result==='failed'&&p&&p.detail?[E('div',{'class':'dm-inline-msg error'},p.detail)]:[]),'dm-catalog-progress');
}
function paintCatalogProgress(root,p){
  var box=root.querySelector('.dm-catalog-progress');
  if(!box){renderCatalog(root);return;}
  var v=catalogProgressView(p,true,'');
  function label(sel,value){var node=box.querySelector(sel);if(node.textContent!==value)node.textContent=value;return node;}
  var status=box.querySelector('[data-progress-state]');
  if(status.getAttribute('data-progress-state')!==v.mode)status.setAttribute('data-progress-state',v.mode);
  label('[data-progress-title]',v.title);
  label('[data-progress-value]',v.pct+'%');
  label('[data-progress-count]',v.summary);
  label('[data-progress-phase]',v.phase).hidden=false;
  var track=box.querySelector('[role="progressbar"]'), fill=track.firstElementChild;
  if(track.getAttribute('aria-valuenow')!==String(v.pct)){
    track.setAttribute('aria-valuenow',String(v.pct));
    fill.style.width=v.pct+'%';
  }
  var stop=root.querySelector('[data-dm-catalog-stop]');
  if(stop)stop.disabled=!!state.catalogStopping||!!state.catalogCollecting||!!state.catalogStarting;
}

function updateDnscryptCatalogProgress(root,j){
  state.dnscryptCatalogProgress={done:Number(j.progress_done)||0,total:Number(j.progress_total)||0,ok:Number(j.progress_ok)||0,fail:Number(j.progress_fail)||0,phase:String(j.phase||'')};
  if(arguments[2]!==false&&!state.dnscryptCatalogId)paintCatalogProgress(root,state.dnscryptCatalogProgress);
}
function clearCatalogCheckResult(){state.dnscryptCatalogResult='';state.dnscryptCatalogProgress=null;if(state.fullTest&&state.fullTest.origin==='catalog'&&!state.jobRunning){state.fullTest=null;state.catalogProgress=null;}}
function catalogFilterCheckActive(){return !!state.catalogCollecting||!!(state.dnscryptCatalogChecking&&!state.dnscryptCatalogId)||!!(state.jobRunning&&state.fullTest&&state.fullTest.origin==='catalog'&&state.fullTest.status==='RUNNING');}
function catalogFilteredIds(){
  var selector=catalogCategory(), offset=0, limit=48, ids=[], seen={};
  state.catalogCollecting=true;
  function next(){return callCatalog(selector,offset,limit,0).then(function(d){
    if(!d||d.ok===false||!Array.isArray(d.servers))throw new Error('Не удалось получить список серверов.');
    d.servers.forEach(function(row){var id=String(row.id||'');if(/^[A-Za-z0-9_-]+$/.test(id)&&!seen[id]){seen[id]=true;ids.push(id);}});
    if(ids.length>512)throw new Error('Слишком много серверов для одной проверки. Выберите категорию или страну.');
    offset+=limit;
    if(offset<Number(d.total||0))return next();
    if(!ids.length)throw new Error('По выбранным фильтрам нет DNS-серверов.');
    return ids.join(',');
  });}
  return next().then(function(ids){state.catalogCollecting=false;return ids;},function(err){state.catalogCollecting=false;throw err;});
}
function clearCatalogStop(){
  if(state.catalogStopRequest)clearTimeout(state.catalogStopRequest.timer);
  state.catalogStopRequest=null;
  state.catalogStopping=false;
}
function stopCatalogCheck(root,crypt){
  if(state.catalogStopping||state.catalogCollecting||state.catalogStarting)return Promise.resolve();
  var req={};
  state.catalogStopRequest=req;
  state.catalogStopping='sending';state.pageNotice.catalog='';renderCatalog(root);
  function retry(err){
    if(state.catalogStopRequest!==req)return;
    clearCatalogStop();
    state.pageNotice.catalog=withRpcError('Остановка ещё не подтверждена. Проверка может продолжаться; можно повторить запрос.',err);
    renderCatalog(root);
  }
  return backgroundRequest(crypt?callDnscryptCancel:callTestPageCancel).then(function(r){
    if(state.catalogStopRequest!==req)return;
    if(!r||r.ok!==true)throw new Error((r&&r.error)||'Ошибка остановки');
    state.catalogStopping='draining';
    req.timer=setTimeout(function(){retry();},20000);
    renderCatalog(root);
  }).catch(retry);
}
function refreshDnscryptCatalogLatency(root,id){
  if(state.busy||state.jobRunning)return;
  clearCatalogStop();state.catalogStarting=true;state.busy=true;state.dnscryptCatalogChecking=true;state.dnscryptCatalogId=id||'';state.catalogCollecting=!id;state.dnscryptCatalogProgress=null;state.dnscryptCatalogResult='';state.pageNotice.catalog='';renderCatalog(root);
  (id?Promise.resolve(id):catalogFilteredIds()).then(function(ids){return backgroundRequest(function(){return callDnscryptLatencies(ids);});}).then(function(r){state.catalogStarting=false;return waitDnsHealth(r,true,function(j){
    updateDnscryptCatalogProgress(root,j);
  });}).then(function(result){
    if(!result.ok&&!result.cancelled)throw new Error(result.output||'Не удалось получить замеры DNSCrypt.');
    clearCatalogStop();
    if(!id)state.dnscryptCatalogResult=result.cancelled?'stopped':'done';
    state.busy=false;state.dnscryptCatalogChecking=false;state.dnscryptCatalogId='';return refresh(root,true);
  }).catch(function(err){
    clearCatalogStop();state.catalogStarting=false;state.busy=false;state.dnscryptCatalogChecking=false;state.dnscryptCatalogId='';
    if(!id)state.dnscryptCatalogResult='failed';
    state.pageNotice.catalog=(err&&err.message)||'Не удалось получить замеры DNSCrypt.';renderCatalog(root);
  });
}
function dnscryptCatalogCard(d,root,draft,nativeOnly){
  var index=draft.items.findIndex(function(x){return x.id===d.id;}),chosen=index>=0;
  var checking=state.dnscryptCatalogChecking&&state.dnscryptCatalogId===d.id;
  var latency=dnscryptCatalogLatency(window.dmState||{},d.id);
  var actions=[btn(checking?'Проверяю…':'Проверить','cbi-button-neutral',function(){refreshDnscryptCatalogLatency(root,d.id);},{disabled:!!state.busy||!!state.jobRunning,busy:checking})];
  if(chosen||(!checking&&latency!==null&&latency>=0))actions.push(btn(chosen?'Убрать из набора':'Добавить в набор','cbi-button-neutral'+(chosen?' active':''),function(){if(chosen)draft.items.splice(index,1);else draft.items.push({id:d.id,name:catalogDisplayName(d)});saveDnscryptPoolDraft(draft);renderCatalog(root);},{disabled:!!state.busy||!!state.jobRunning||(!chosen&&(draft.items.length>=6||(nativeOnly&&!/^sdns:\/\//.test(String(d.url||'')))))}));
  if(isUserDnsRecord(d)){
    var active=(window.dmState||{}).dnscrypt_servers;
    var inUse=Array.isArray(active)&&active.indexOf(d.id)!==-1;
    actions.push(btn('Удалить','cbi-button-negative',function(){deleteCustomDns(d,root);},{
      disabled:!!state.busy||!!state.jobRunning||chosen||inUse,
      title:chosen?'Сначала уберите сервер из набора DNSCrypt.':inUse?'Сначала примените набор без этого сервера.':''
    }));
  }
  return E('div',{'class':'dm-card dm-catalog-item'},[E('h4',{},catalogDisplayName(d)),E('div',{'class':'dm-meta'},catName(d.category)),E('div',{'class':'dm-catalog-address'},(/^sdns:\/\//.test(String(d.url||''))?'Протокол DNSCrypt':String(d.url||'').replace(/^https?:\/\//,''))),E('div',{'class':'dm-catalog-status'},[checking?badge('dm-muted','проверяю…',true):dnscryptCatalogBadge(window.dmState||{},d.id)]),E('div',{'class':'dm-catalog-controls'},actions)]);
}
function resumeDnscryptCatalogLatency(root){
  if(root.__dmDnscryptCatalogResume||state.dnscryptCatalogChecking||(window.dmState||{}).dnscrypt_engine!=='dnscrypt-proxy2')return;
  root.__dmDnscryptCatalogResume=true;
  function finish(result){
    clearCatalogStop();
    state.dnscryptCatalogId='';
    state.dnscryptCatalogResult=result.cancelled?'stopped':result.ok?'done':'failed';
    state.pageNotice.catalog=result.ok||result.cancelled?'':result.output||'Не удалось проверить каталог DNS.';
  }
  return callJob('health').then(function(j){
    if(!rootAlive(root)||!j||j.name!=='dnscrypt_catalog'||state.dnscryptCatalogChecking)return;
    if(j.status!=='running'){
      if(!recentCompletedJob(j))return;
      finish({cancelled:j.cancelled==='1',ok:j.status==='done'&&j.result==='ok',output:j.error||j.output});
      updateDnscryptCatalogProgress(root,j,false);
      renderCatalog(root);
      return;
    }
    state.busy=true;state.dnscryptCatalogChecking=true;
    updateDnscryptCatalogProgress(root,j,false);renderCatalog(root);
    return waitDnsHealth({ok:true,job:'health'},true,function(progress){
      updateDnscryptCatalogProgress(root,progress);
    }).then(function(result){
      state.busy=false;state.dnscryptCatalogChecking=false;
      finish(result);
      return refresh(root,true);
    }).catch(function(err){
      state.busy=false;state.dnscryptCatalogChecking=false;
      finish({output:err&&err.message||'Не удалось получить результат проверки.'});
      renderCatalog(root);
    });
  }).catch(function(){root.__dmDnscryptCatalogResume=false;});
}
function customDohForm(root,usingDnscrypt,nativeOnly){
  var customName=E('input',{'class':'dm-input','type':'text','maxlength':'80','placeholder':'Например, Мой DNS'});
  var customUrl=E('input',{'class':'dm-input','type':'url','maxlength':'512','placeholder':'https://dns.example/dns-query'});
  var customDraft=state.customDnsDraft||{};
  customName.value=customDraft.name||'';customUrl.value=customDraft.url||'';
  function rememberCustomDns(){state.customDnsDraft={name:customName.value,url:customUrl.value};}
  customName.addEventListener('input',rememberCustomDns);customUrl.addEventListener('input',rememberCustomDns);
  return card('Добавить свой DoH',[E('div',{'class':'dm-custom-dns-content'},[
    E('div',{'class':'dm-mini'},'Добавь собственный HTTPS-адрес DNS over HTTPS. Он сохранится отдельно от официального каталога и не исчезнет при обновлении каталога.'),
    E('div',{'class':'dm-custom-dns-form'},[
      E('div',{},[
        E('div',{'class':'dm-setting-title'},'Название'),
        customName
      ]),
      E('div',{},[
        E('div',{'class':'dm-setting-title'},'URL DoH'),
        customUrl
      ]),
      btn(state.busy?'Сохраняю…':'Добавить DNS','cbi-button-action',function(){saveCustomDns(customName,customUrl,root,'doh');},{disabled:!!state.busy||!!state.jobRunning})
    ]),
    state.customDnsNotice?managedFeedback('customDnsNotice',state.customDnsNotice.text,state.customDnsNotice.type,function(){state.customDnsNotice=null;}):null,
    E('div',{'class':'dm-mini'},usingDnscrypt?(nativeOnly?'Сервер сохранится в «Мои DNS». Для добавления в набор выбери режим DNSCrypt, который разрешает DoH.':'После добавления проверь сервер в «Мои DNS» и добавь его в набор DNSCrypt.'):'После добавления выбери «Мои DNS», нажми «Проверить», затем назначь сервер в слот DNS 1–6.')
  ].filter(Boolean))]);
}
function customDnscryptForm(root){
  var draft=state.customDnscryptDraft||{};
  var name=E('input',{'class':'dm-input','type':'text','maxlength':'80','placeholder':'Например, Мой DNSCrypt'});
  var stamp=E('input',{'class':'dm-input','type':'text','maxlength':'1031','placeholder':'sdns://…','autocomplete':'off','spellcheck':'false'});
  name.value=draft.name||'';stamp.value=draft.url||'';
  function remember(){state.customDnscryptDraft={name:name.value,url:stamp.value};}
  name.addEventListener('input',remember);stamp.addEventListener('input',remember);
  return card('Добавить свой DNSCrypt',[E('div',{'class':'dm-custom-dns-content'},[
    E('div',{'class':'dm-mini'},'Вставь DNSCrypt stamp sdns:// из настроек своего провайдера. Запись хранится отдельно от официального каталога и сохраняется при его обновлении.'),
    E('div',{'class':'dm-custom-dns-form'},[
      E('div',{},[E('div',{'class':'dm-setting-title'},'Название'),name]),
      E('div',{},[E('div',{'class':'dm-setting-title'},'DNSCrypt stamp'),stamp]),
      btn(state.busy?'Сохраняю…':'Добавить DNSCrypt','cbi-button-action',function(){saveCustomDns(name,stamp,root,'dnscrypt');},{disabled:!!state.busy||!!state.jobRunning})
    ]),
    state.customDnscryptNotice?managedFeedback('customDnscryptNotice',state.customDnscryptNotice.text,state.customDnscryptNotice.type,function(){state.customDnscryptNotice=null;}):null,
    E('div',{'class':'dm-mini'},'После добавления выбери DNSCrypt → «Мои DNS», проверь сервер и добавь его в общий набор.')
  ].filter(Boolean))]);
}
function renderCatalog(root,arrival){
  var e=root.querySelector('#dm-catalog');if(!e)return;e.innerHTML='';
  var st=window.dmState||{}, crypt=st.dnscrypt_engine==='dnscrypt-proxy2', data=window.dmCatalog||{};
  var nativeOnly=crypt&&dnscryptOptions(st).protocol==='native';
  var notice=state.pageNotice.catalog, busy=catalogFilterCheckActive(), controls=E('div',{'class':'dm-seg','role':'group','aria-label':'Категория DNS'});
  e.classList.toggle('dm-catalog-checking',busy);
  function restartFilters(){
    clearCatalogCheckResult();state.offset=0;state.catalogOpenGroups={};loadCatalog(root);
  }
  var dp=st.dnscrypt_engine==='dnsproxy';
  var protocols=null;
  if(crypt||dp){
    protocols=E('div',{'class':'dm-seg','role':'group','aria-label':'Протокол каталога'});
    [['native','DNSCrypt'],['doh','DNS over HTTPS']].forEach(function(p){
      protocols.appendChild(btn(p[1],state.catalogProtocol===p[0]?'active cbi-button':'cbi-button',function(){
        if(state.catalogLoading||busy||state.catalogProtocol===p[0])return;
        state.catalogProtocol=p[0];state.catalogCountry='all';window.dmCatalog=null;restartFilters();
      },{disabled:!!state.catalogLoading||busy,'aria-pressed':state.catalogProtocol===p[0]?'true':'false'}));
    });
  }
  CATEGORY.forEach(function(c){
    controls.appendChild(btn(c[1],c[0]===state.category?'active cbi-button':'cbi-button',function(){
      if(state.catalogLoading||busy||state.category===c[0])return;
      state.category=c[0];restartFilters();
    },{disabled:!!state.catalogLoading||busy,'aria-pressed':c[0]===state.category?'true':'false'}));
  });
  var checks=crypt?state.dnscryptCatalogChecking:state.jobRunning&&state.fullTest&&state.fullTest.origin==='catalog';
  var actions=checks?btn(state.catalogStopping==='draining'?'Завершаю группу…':state.catalogStopping?'Останавливаю…':'Остановить','cbi-button-neutral',function(){stopCatalogCheck(root,crypt);},
    {'data-dm-catalog-stop':'',busy:!!state.catalogStopping,disabled:!!state.catalogStopping||!!state.catalogCollecting||!!state.catalogStarting}):
    btn('Проверить DNS по фильтрам','cbi-button-action',function(){if(crypt)refreshDnscryptCatalogLatency(root);else testAll(root,'catalog');},
    {disabled:!!state.busy||!!state.jobRunning||!!state.catalogLoading||!Number(data.server_total||0)});
  var statusNotice=notice?managedFeedback('catalog-result',notice.type?notice.text:notice,notice.type||'error',function(){
    if(state.pageNotice.catalog===notice)state.pageNotice.catalog='';
  }):null;
  var progress=null;
  if(crypt&&((state.dnscryptCatalogChecking&&!state.dnscryptCatalogId)||state.dnscryptCatalogResult)){
    progress=catalogProgressCard(state.dnscryptCatalogProgress,state.dnscryptCatalogChecking,state.dnscryptCatalogResult);
  }else if(!crypt&&state.fullTest&&state.fullTest.origin==='catalog'&&state.catalogProgress){
    progress=catalogProgressCard(state.catalogProgress,state.jobRunning&&state.fullTest.status==='RUNNING',
      state.catalogCancelled?'stopped':state.fullTest.status==='FAILED'?'failed':'done');
  }
  var draft=crypt?dnscryptPoolDraft(st):null;
  var pool=draft?E('div',{'class':'dm-hint dm-catalog-pool'},[E('div',{},[E('strong',{},'Общий набор DNSCrypt'),E('div',{'class':'dm-mini'},'Выбрано серверов: '+draft.items.length+' из 6')]),E('a',{'class':'cbi-button cbi-button-neutral','href':L.url('admin/services/dns-manager/slots')},'Открыть набор')]):null;
  var body=E('div',{'id':'dm-cat-body'});
  if(dp){
    e.appendChild(dnsproxyEditor(root,st));resumeEngine(root);
    e.appendChild(card('Каталог DNS',[protocols,controls,catalogCountryControls(root,data),statusNotice,body].filter(Boolean),'dm-flat-section'));
    renderCatalogBody(root,data,arrival,false,null,false);return;
  }
  var extras=[customDohForm(root,crypt,nativeOnly)];
  if(crypt)extras.push(customDnscryptForm(root));
  else extras.push(renderTestAgeCommon(root,st));
  e.appendChild(card('Каталог DNS',[
    protocols, controls,
    E('div',{'class':'dm-catalog-filters'},[catalogCountryControls(root,data),catalogSortControl(root),actions]),
    E('p',{'class':'dm-mini dm-catalog-help'},nativeOnly&&state.catalogProtocol==='doh'?'DoH можно проверить, но нельзя добавить в набор в режиме «Только DNSCrypt».':'Сортировка использует последний замер. Проверка не меняет DNS роутера.'),
    pool,progress,statusNotice,body,
    foldSection('catalog-tools','Добавление своего DNS и настройки',E('div',{},extras.filter(Boolean)),'dm-catalog-tools')
  ].filter(Boolean),'dm-flat-section'));
  renderCatalogBody(root,data,arrival,crypt,draft,nativeOnly);
}

// Group only known catalog entries on the current page; IDs and category filters stay unchanged.
var catalogFamilies={cloudflare:'Cloudflare',quad9:'Quad9',controld:'Control D',dns4eu:'DNS4EU',yandex:'Яндекс',geohide:'GeoHide',adguard:'AdGuard DNS',cleanbrowsing:'CleanBrowsing',dagami:'Dagami DNS',opendns:'OpenDNS',cryptostorm:'CryptoStorm',scaleway:'Scaleway',dnscryptpt:'dnscry.pt'};
function catalogFamilyKey(d){
    if(isUserDnsRecord(d))return '';
    var id=String(d.id||''), name=catalogDisplayName(d).toLowerCase();
    var keys=Object.keys(catalogFamilies);
    for(var i=0;i<keys.length;i++){var k=keys[i];if(id===k||id.indexOf(k+'_')===0||id.indexOf('native_'+k+'_')===0||(/^sdns:\/\//.test(String(d.url||''))&&name.indexOf(catalogFamilies[k].toLowerCase())===0))return k;}
    return '';
  }
function catalogGroups(servers,renderItem,rerender){
  var families=catalogFamilies;
  var members={}, result=[], emitted={};
  servers.forEach(function(d){
    if(isUserDnsRecord(d))return;
    var key=catalogFamilyKey(d);
    if(families[key])(members[key]=members[key]||[]).push(d);
  });
  state.catalogOpenGroups=state.catalogOpenGroups||{};
  servers.forEach(function(d){
    var key=catalogFamilyKey(d), group=members[key];
    if(isUserDnsRecord(d)||!group||group.length<2){result.push(renderItem(d));return;}
    if(emitted[key])return;
    emitted[key]=true;
    var open=!!state.catalogOpenGroups[key], panel=null, closeTimer=null;
    var panelId='dm-catalog-provider-'+key;
    var toggle=E('button',{'type':'button','class':'dm-card dm-catalog-family'+(open?' is-open':''),'aria-expanded':String(open),'aria-controls':open?panelId:null,'click':function(){setOpen(!open);}},[
      E('span',{'class':'dm-catalog-family-main'},[E('strong',{},families[key]),E('span',{'class':'dm-mini'},group.length+' DNS')]),E('span',{'class':'dm-catalog-family-chevron','aria-hidden':'true'},'›')
    ]);
    function disclosure(opened){
      return E('div',{'id':panelId,'class':'dm-catalog-disclosure','data-open':opened?'1':'0'},[
        E('div',{'class':'dm-catalog-disclosure-clip'},[
          E('div',{'class':'dm-catalog-family-panel'},[
            E('div',{'class':'dm-catalog-family-head'},[E('strong',{},families[key]+' — выберите вариант'),btn('Закрыть','cbi-button-neutral',function(){setOpen(false,true);},{'aria-label':'Закрыть варианты '+families[key]})]),
            E('div',{'class':'dm-catalog-family-items'},group.map(renderItem))
          ])
        ])
      ]);
    }
    function setOpen(next,restoreFocus){
      if(open===next)return;
      open=next;
      state.catalogOpenGroups[key]=next;
      if(!toggle.parentNode){rerender();return;}
      if(closeTimer!==null){window.clearTimeout(closeTimer);closeTimer=null;}
      toggle.classList.toggle('is-open',next);
      toggle.setAttribute('aria-expanded',String(next));
      var motion=!(window.matchMedia&&window.matchMedia('(prefers-reduced-motion: reduce)').matches);
      if(next){
        var created=!panel;
        if(created){
          panel=disclosure(!motion);
          toggle.parentNode.insertBefore(panel,toggle.nextSibling);
        }
        toggle.setAttribute('aria-controls',panelId);
        panel.removeAttribute('inert');
        panel.removeAttribute('aria-hidden');
        var current=panel;
        function reveal(){if(open&&current===panel)current.setAttribute('data-open','1');}
        if(created&&motion&&window.requestAnimationFrame)window.requestAnimationFrame(function(){window.requestAnimationFrame(reveal);});
        else reveal();
      }else if(panel){
        if(restoreFocus)toggle.focus({preventScroll:true});
        panel.setAttribute('inert','');
        panel.setAttribute('aria-hidden','true');
        panel.setAttribute('data-open','0');
        function remove(){
          if(!open&&panel){panel.remove();panel=null;toggle.removeAttribute('aria-controls');}
          closeTimer=null;
        }
        if(motion)closeTimer=window.setTimeout(remove,dmCatalogCloseMs);
        else remove();
      }
    }
    result.push(toggle);
    if(open){panel=disclosure(true);result.push(panel);}
  });
  return result;
}

function catalogLifecycleBadge(d){
  if(isUserDnsRecord(d))return null;
  if(d.catalog_status==='obsolete-endpoint')return badge('dm-warn','Адрес устарел');
  if(d.catalog_status==='shutdown-announced')return badge('dm-warn','Оператор объявил закрытие');
  return null;
}
function catalogLoadingHint(){
  return E('div',{'class':'dm-catalog-loading','role':'status'},'Загрузка каталога DNS…');
}
function renderCatalogBody(root,data,arrival,crypt,draft,nativeOnly){
  var b=root.querySelector('#dm-cat-body');if(!b)return;
  if(state.catalogLoading){b.appendChild(catalogLoadingHint());return;}
  if(!state.catalogLoaded&&!window.dmCatalog){
    if(!state.pageNotice.catalog)b.appendChild(E('div',{'class':'dm-hint'},'Каталог DNS недоступен.'));
    return;
  }
  var servers=Array.isArray(data.servers)?data.servers:[], sorted=(state.catalogSort||'default')!=='default';
  if(!servers.length){b.appendChild(E('div',{'class':'dm-hint'},state.catalogSort==='up'?'По этим фильтрам пока нет DNS с успешной проверкой. Выберите другой порядок, чтобы увидеть все серверы.':'По этим фильтрам нет DNS-серверов.'));return;}
  b.appendChild(E('div',{'class':'dm-mini dm-catalog-summary'},'На странице: '+servers.length+' DNS · всего: '+data.server_total+' DNS'+(sorted?'':' · варианты провайдера можно раскрыть.')));
  var g=E('div',arrival?{'class':'dm-catalog','data-dm-catalog-arrival':''}:{'class':'dm-catalog'});
  function renderItem(d){
    if((window.dmState||{}).dnscrypt_engine==='dnsproxy')return dnsproxyCatalogItem(d,root);
    if(crypt)return dnscryptCatalogCard(d,root,draft,nativeOnly);
    var ci=checkInfo(d.id,d);
    var recent=state.catalogSingleResult;
    var current=recent&&recent.id===d.id&&ci.status!=='RUNNING'?recent:null;
    var statusText=current?catalogSingleBadge(current,ci):stateBadge(ci.status,ci.ping);
    return E('div',{'class':'dm-card dm-catalog-item'+(isUserDnsRecord(d)?' dm-catalog-item-custom':'')},[
      E('h4',{},catalogDisplayName(d)),
      E('div',{'class':'dm-meta'},catName(d.category)),
      E('div',{'class':'dm-catalog-address'},String(d.url||'').replace(/^https?:\/\//,'')),
      E('div',{'class':'dm-catalog-status'},[catalogLifecycleBadge(d),statusText].filter(Boolean)),
      E('div',{'class':'dm-catalog-controls'+(isUserDnsRecord(d)?' dm-catalog-controls-custom':'' )},(function(){
        var assignment=renderCatalogAssign(d,root);
        assignment.insertBefore(btn(ci.status==='RUNNING'?'Проверяю…':'Проверить','cbi-button-neutral',function(){testOne(d.id,root,'catalog');},{disabled:ci.status==='RUNNING'||!!state.busy||!!state.jobRunning,busy:ci.status==='RUNNING'}),assignment.firstChild);
        if(isUserDnsRecord(d)){
          assignment.appendChild(btn('Удалить','cbi-button-negative',function(){deleteCustomDns(d,root);},{disabled:!!state.busy||!!state.jobRunning}));
          return [assignment];
        }
        return [E('div',{'class':'dm-catalog-toolbar'},[assignment])];
      })())
    ]);
  }
  (sorted?servers.map(renderItem):catalogGroups(servers,renderItem,function(){renderCatalog(root);})).forEach(function(item){g.appendChild(item);});
  b.appendChild(g);
  var pages=Math.max(1,Math.ceil((data.total||0)/state.limit));
  if(pages>1)b.appendChild(E('div',{'class':'dm-page'},[
    btn('←','cbi-button-neutral',function(){if(!state.catalogLoading&&state.offset>0){state.offset=Math.max(0,state.offset-state.limit);loadCatalog(root);}},{disabled:!!state.catalogLoading||state.offset<=0,'aria-label':'Предыдущая страница'}),
    E('span',{'class':'dm-mini'},(Math.floor(state.offset/state.limit)+1)+' / '+pages),
    btn('→','cbi-button-neutral',function(){if(!state.catalogLoading&&state.offset+state.limit<(data.total||0)){state.offset+=state.limit;loadCatalog(root);}},{disabled:!!state.catalogLoading||state.offset+state.limit>=(data.total||0),'aria-label':'Следующая страница'})
  ]));
}

function journalQueryRow(raw){
  var count=raw.match(/  ·  запросов: ([1-9]\d*)$/);
  var line=count?raw.slice(0,count.index):raw, repetitions=count?Number(count[1]):1;
  var f=line.split('\t');
  var dc=f.length>=5&&/^\[\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\]$/.test(f[0])&&f[2]&&f[3]&&f[4];
  if(dc){
    var cache=/  ·  кэш DNSCrypt$/.test(line)||f[7]==='cached:1', code=f[4].toUpperCase();
    var server=(f[6]||'').replace(/  ·  кэш DNSCrypt$/,'').replace(/^"(.*)"$/,'$1');
    var local=/^(SYNTH|CLOAK)$/.test(code), cannotAttribute=/^(PARSE_ERROR|DROP|REJECT|NOT_READY)$/.test(code);
    var words={PASS:'Ответ получен',NXDOMAIN:'Имя не найдено',NODATA:'Нет записи этого типа',FORWARD:'Запрос переслан',
      SERVFAIL:'Ошибка DNS',SERVER_TIMEOUT:'Тайм-аут',NETWORK_ERROR:'Ошибка сети',DROP:'Запрос отброшен',
      REFUSED:'Отказ DNS',REJECT:'Запрос отклонён',SYNTH:'Локальный ответ',CLOAK:'Локальная подмена адреса',
      PARSE_ERROR:'Ошибка разбора запроса',RESPONSE_ERROR:'Ошибка ответа',NOT_READY:'Служба не готова'};
    var source=cache?'Кэш DNSCrypt':local?'Локально в DNSCrypt':server&&server!=='-'&&!cannotAttribute?server:'Источник не указан';
    return {time:f[0].slice(12,20),date:f[0].slice(1,-1),name:f[2].replace(/^"(.*)"$/,'$1'),type:f[3],
      result:Object.prototype.hasOwnProperty.call(words,code)?words[code]:code,
      tone:code==='PASS'?'ok':/^(SERVFAIL|SERVER_TIMEOUT|NETWORK_ERROR|PARSE_ERROR|RESPONSE_ERROR|NOT_READY)$/.test(code)?'bad':'muted',
      code:code,source:source,sourceTone:cache?'cache':'',ms:/^\d+ms$/.test(f[5])?f[5].slice(0,-2)+' мс':'—',
      client:f[1]&&f[1]!=='-'&&!flowLocalAddress(f[1])?f[1]:'',count:repetitions,raw:raw};
  }
  var q=flowDnsmasqLine(line);
  if(q&&q.kind==='query'&&q.verb==='from')return {time:q.time,name:q.name,type:q.type,result:'Запрос принят',tone:'muted',source:'dnsmasq',
    ms:'—',client:flowLocalAddress(q.value)?'':q.value,count:repetitions,raw:raw};
  return {time:'',name:'',type:'',result:'Формат строки не распознан',tone:'muted',source:'',ms:'',client:'',count:repetitions,raw:raw};
}

function journalEventRow(raw){
  var header=/^(Журнал DNS Manager|Фоновая проверка и события DNS Manager|События HTTPS DNS Proxy):$/.exec(raw);
  if(header)return {heading:header[1],raw:raw};
  var full=/^\[(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)\]\s*/.exec(raw);
  var time=full?full[1]:(raw.match(/^.{0,28}\b(\d\d:\d\d:\d\d)\b/)||[])[1];
  var sys=/^\w{3}\s+\w{3}\s+\d{1,2}\s+\d\d:\d\d:\d\d\s+\d{4}\s+\w+\.(emerg|alert|crit|err|warning|notice|info|debug)\s+/i.exec(raw);
  var level=sys?sys[1].toLowerCase():'';
  var tone=/^(emerg|alert|crit|err)$/.test(level)?'bad':level==='warning'?'warn':'muted';
  return {time:time?time.slice(-8):'',date:time||'',tone:tone,level:tone==='bad'?'Ошибка':tone==='warn'?'Предупреждение':'Событие',
    text:raw.slice(full?full[0].length:sys?sys[0].length:0),raw:raw};
}

function journalRecords(body,tab){
  var seen=Object.create(null), parse=tab==='events'?journalEventRow:journalQueryRow;
  return String(body||'').split('\n').filter(Boolean).map(function(raw){
    var row=parse(raw);seen[raw]=(seen[raw]||0)+1;row.key=raw+'\u001f'+seen[raw];return row;
  });
}

// Exact resolver IDs from the DNSCrypt public-resolvers v3 catalog.
var journalKnownResolvers=Object.create(null);
('cs-austria cs-austria6 cs-barcelona cs-barcelona6 cs-belgium cs-belgium6 cs-berlin cs-berlin6 cs-ch cs-ch6 cs-czech cs-czech6 cs-dc cs-dc6 cs-de cs-de6 cs-dus cs-dus6 cs-finland cs-finland6 cs-fl cs-fl6 cs-fr cs-fr6 cs-ga cs-ga6 cs-hungary cs-hungary6 cs-il cs-il6 cs-la cs-la6 cs-london cs-manchester cs-manchester6 cs-md cs-md6 cs-milan cs-milan6 cs-montreal cs-montreal6 cs-nl cs-nl6 cs-norway cs-norway6 cs-nv cs-nv6 cs-nyc cs-nyc6 cs-ore cs-ore6 cs-poland cs-poland6 cs-pt cs-pt6 cs-ro cs-sea cs-sea6 cs-serbia cs-serbia6 cs-singapore cs-singapore6 cs-swe cs-swe6 cs-sydney cs-sydney6 cs-tokyo cs-tokyo6 cs-tx cs-tx6 cs-vancouver cs-vancouver6').split(' ').forEach(function(id){journalKnownResolvers[id]='storm';});
('quad9-dnscrypt-ip4-filter-ecs-pri quad9-dnscrypt-ip4-filter-pri quad9-dnscrypt-ip4-nofilter-ecs-pri quad9-dnscrypt-ip4-nofilter-pri quad9-dnscrypt-ip6-filter-ecs-pri quad9-dnscrypt-ip6-filter-pri quad9-dnscrypt-ip6-nofilter-ecs-pri quad9-dnscrypt-ip6-nofilter-pri quad9-doh-ip4-port443-filter-ecs-pri quad9-doh-ip4-port443-filter-pri quad9-doh-ip4-port443-nofilter-ecs-pri quad9-doh-ip4-port443-nofilter-pri quad9-doh-ip6-port443-filter-ecs-pri quad9-doh-ip6-port443-filter-pri quad9-doh-ip6-port443-nofilter-ecs-pri quad9-doh-ip6-port443-nofilter-pri').split(' ').forEach(function(id){journalKnownResolvers[id]='quad';});
('allendale allentown amsterdam amsterdam02 amsterdam03 ashburn atlanta auckland bengaluru bratislava bremen bucharest calgary capetown capetown02 chicago chisinau copenhagen coventry dallas denver detroit dhaka dublin dusseldorf dusseldorf02 dusseldorf03 ebenecity02 eygelshoven frankfurt frankfurt02 fremont02 grandrapids hafnarfjordur halifax hanoi helsinki hongkong hongkong02 hongkong03 houston hudiksvall ikeja indianapolis istanbul jacksonville jakarta johannesburg johannesburg02 johor kansascity kyiv02 lasvegas libertylake lisbon lisbon02 london losangeles losangeles02 madrid manchester marseille melbourne miami molln montreal moscow mumbai02 munich newcastle newyork nuremberg ogden oradea ottoville paris phoenix portland prague redditch saltlakecity sandefjord saopaulo seattle seoul02 singapore singapore02 sofia stockholm stockholm02 sydney02 tallinn tampa timisoara tirana tokyo tokyo02 toronto toronto02 tuusula valdivia vancouver vienna vientiane vilnius warsaw zurich').split(' ').forEach(function(loc){journalKnownResolvers['dnscry.pt-'+loc+'-ipv4']='pt';});
('allendale allentown amsterdam amsterdam02 amsterdam03 ashburn atlanta auckland bengaluru bratislava bremen bucharest calgary capetown capetown02 chicago chisinau copenhagen coventry dallas denver detroit dhaka dublin dusseldorf dusseldorf02 dusseldorf03 ebenecity02 eygelshoven frankfurt frankfurt02 fremont02 grandrapids hafnarfjordur halifax hanoi helsinki hochiminhcity hongkong hongkong02 hongkong03 houston hudiksvall ikeja indianapolis istanbul jacksonville jakarta johannesburg johannesburg02 johor kansascity lasvegas libertylake lisbon lisbon02 london losangeles losangeles02 madrid manchester marseille melbourne miami molln montreal moscow mumbai02 munich newcastle newyork nuremberg ogden oradea ottoville paris phoenix portland prague redditch saltlakecity sandefjord saopaulo seattle seoul02 singapore singapore02 sofia stockholm stockholm02 sydney02 tallinn tampa timisoara tirana tokyo tokyo02 toronto toronto02 tuusula valdivia vancouver vienna vientiane vilnius warsaw zurich').split(' ').forEach(function(loc){journalKnownResolvers['dnscry.pt-'+loc+'-ipv6']='pt';});
('allendale allentown amsterdam amsterdam02 amsterdam03 ashburn atlanta auckland bengaluru bratislava bremen bucharest calgary capetown capetown02 chicago chisinau copenhagen coventry dallas denver detroit dhaka dublin dusseldorf dusseldorf02 dusseldorf03 ebenecity02 eygelshoven frankfurt frankfurt02 fremont02 grandrapids hafnarfjordur halifax hanoi helsinki hochiminhcity hongkong hongkong02 hongkong03 houston hudiksvall ikeja indianapolis islamabad istanbul jacksonville jakarta johannesburg johannesburg02 johor kansascity kyiv02 lasvegas libertylake lisbon lisbon02 london losangeles losangeles02 madrid manchester marseille melbourne miami molln montreal moscow mumbai02 munich newcastle newyork nuremberg ogden oradea ottoville paris phoenix portland prague redditch saltlakecity sandefjord saopaulo seattle seoul02 singapore singapore02 sofia stockholm stockholm02 sydney02 tallinn tampa timisoara tirana tokyo tokyo02 toronto toronto02 tuusula valdivia vancouver vienna vilnius warsaw zurich').split(' ').forEach(function(loc){journalKnownResolvers['dnscry.pt-doh-'+loc+'-ipv4']='pt';});
('allendale allentown amsterdam amsterdam02 amsterdam03 ashburn atlanta auckland bengaluru bratislava bremen bucharest calgary capetown capetown02 chicago chisinau copenhagen coventry dallas denver detroit dhaka dublin dusseldorf dusseldorf02 dusseldorf03 ebenecity02 eygelshoven frankfurt frankfurt02 fremont02 grandrapids hafnarfjordur halifax hanoi helsinki hochiminhcity hongkong hongkong02 hongkong03 houston hudiksvall ikeja indianapolis islamabad istanbul jacksonville jakarta johannesburg johannesburg02 johor kansascity kyiv02 lasvegas libertylake lisbon lisbon02 london losangeles losangeles02 madrid manchester marseille melbourne miami molln montreal moscow mumbai02 munich newcastle newyork nuremberg ogden oradea ottoville paris phoenix portland prague redditch saltlakecity sandefjord saopaulo seattle seoul02 singapore singapore02 sofia stockholm stockholm02 sydney02 tallinn tampa timisoara tirana tokyo tokyo02 toronto toronto02 tuusula valdivia vancouver vienna vilnius warsaw zurich').split(' ').forEach(function(loc){journalKnownResolvers['dnscry.pt-doh-'+loc+'-ipv6']='pt';});
journalKnownResolvers['nwps.fi']='nwps';
var journalOperators={storm:'CryptoStorm',pt:'DNSCry.pt',quad:'Quad9',nwps:'NWPS.fi',cache:'Кэш DNSCrypt',local:'Локально в DNSCrypt',arrival:'Запросы устройств',unknown:'Не указан',other:'Другие резолверы'};
var journalPlaces={
  'cs-austria':'Вена, Австрия','cs-belgium':'Брюссель, Бельгия','cs-de':'Франкфурт, Германия','cs-fr':'Франция',
  'cs-ga':'Атланта, США','cs-london':'Лондон, Великобритания','cs-milan':'Милан, Италия',
  helsinki:'Хельсинки, Финляндия',munich:'Мюнхен, Германия',newcastle:'Ньюкасл, Великобритания',
  sofia:'София, Болгария',stockholm:'Стокгольм, Швеция',tampa:'Тампа, США',tirana:'Тирана, Албания'
};
function journalSourceInfo(row){
  var id=row.source||'';
  if(row.sourceTone==='cache')return {key:'cache',title:journalOperators.cache};
  if(id==='Локально в DNSCrypt')return {key:'local',title:id};
  if(id==='dnsmasq')return {key:'arrival',title:id,note:'Резолвер не указан'};
  if(!id||id==='Источник не указан')return {key:'unknown',title:'Резолвер не указан'};
  var key=journalKnownResolvers[id], note='';
  if(key==='storm'){var place=journalPlaces[id.replace(/6$/,'')];if(place)note=place+' · '+(/6$/.test(id)?'IPv6':'IPv4');}
  if(key==='pt'){var m=/^dnscry[.]pt-(doh-)?([a-z0-9-]+)-ipv([46])$/.exec(id);
    if(m&&Object.prototype.hasOwnProperty.call(journalPlaces,m[2]))note=journalPlaces[m[2]]+' · '+(m[1]?'DoH · ':'')+'IPv'+m[3];}
  if(key==='nwps')note='Хельсинки, Финляндия';
  if(key==='quad')note=(id.indexOf('-nofilter-')>=0?'Без блокировки угроз':'С блокировкой угроз')+' · '+(id.indexOf('-ecs-')>=0?'ECS · ':'')+
    (id.indexOf('-doh-')>=0?'DoH':'DNSCrypt')+' · '+(id.indexOf('-ip6-')>=0?'IPv6':'IPv4');
  return {key:key||'other',id:id,title:key?journalOperators[key]:id,note:note};
}

function journalFilterRecords(rows,result,operator,resolver){
  return !result&&!operator&&!resolver?rows:rows.filter(function(row){
    var src=journalSourceInfo(row);
    return (!result||row.result===result)&&(!operator||src.key===operator)&&(!resolver||src.id===resolver);
  });
}

function journalFilterOptions(select,labels,selected,all){
  // Keep the user's choice if new data no longer contains it; never silently broaden the rows.
  var items=Array.from(new Set(selected?labels.concat([selected]):labels)).sort(function(a,b){return a.localeCompare(b,'ru');});
  journalNamedOptions(select,items.map(function(label){return [label,label];}),selected,all);
}

function journalNamedOptions(select,items,selected,all){
  var key=JSON.stringify(items);
  if(select.__dmKeys!==key){
    if(select.__dmKeys!==undefined&&typeof document!=='undefined'&&document.activeElement===select){
      select.__dmPendingOptions=function(){journalNamedOptions(select,items,selected,all);};
    }else{
      select.__dmPendingOptions=null;
      select.__dmKeys=key;
      select.replaceChildren(E('option',{'value':''},all));
      items.forEach(function(item){select.appendChild(E('option',{'value':item[0]},item[1]));});
    }
  }else select.__dmPendingOptions=null;
  if(select.value!==selected)select.value=selected;
  select.classList.toggle('is-filtered',!!selected);
}

var JOURNAL_CLIENT_MASK_KEY='dns-manager.journal.hide-clients';

function journalMaskClients(value){
  if(typeof value==='boolean'){
    state.journalHideClients=value;
    try{window.sessionStorage.setItem(JOURNAL_CLIENT_MASK_KEY,value?'1':'0');}catch(e){}
  }else if(typeof state.journalHideClients!=='boolean'){
    var saved=false;
    try{saved=window.sessionStorage.getItem(JOURNAL_CLIENT_MASK_KEY)==='1';}catch(e){}
    state.journalHideClients=saved;
  }
  return state.journalHideClients;
}

function journalTable(tab,showLatency,hideClients){
  var labels=tab==='events'?['Время','Уровень','Описание']:['Время','Домен','Тип','Результат','Запись DNS'];
  if(tab==='queries'&&showLatency)labels.push('Задержка');
  var body=E('tbody',{'role':'rowgroup'}), table=E('table',{'class':'dm-journal-table dm-journal-'+tab+(tab==='queries'&&!showLatency?' dm-journal-no-delay':''),'role':'table',
    'aria-label':tab==='events'?'События DNS Manager':'DNS-запросы'},[
    E('thead',{'role':'rowgroup'},[E('tr',{'role':'row'},labels.map(function(label){return E('th',{'scope':'col','role':'columnheader'},label);}))]),body
  ]);
  var viewport=E('div',{'class':'dm-journal-scroll','tabindex':'0','aria-label':'Прокручиваемый журнал','role':'region'},[table]);
  return {labels:labels,body:body,node:viewport,hideClients:!!hideClients,rows:Object.create(null)};
}

function journalClientLabel(view,record){
  if(view.hideClients)return 'Клиент скрыт';
  if(!record.client)return record.source==='dnsmasq'?'Роутер / локальный запрос':'Запись DNSCrypt';
  var name=record.source==='dnsmasq'?currentClientName(record.client):'';
  return name?name+' · '+record.client:record.client;
}
function paintJournalClientNames(view,records){
  if(!view||view.hideClients)return;
  records.forEach(function(record){
    if(!record.client||record.source!=='dnsmasq')return;
    var row=view.rows[record.key], node=row&&row.querySelector&&row.querySelector('.dm-journal-client');
    var text=journalClientLabel(view,record);
    if(node&&node.textContent!==text)node.textContent=text;
  });
}
function journalLogView(){
  if(state.logTab==='events')return 'events';
  return state.journalOperator==='arrival'&&state.logEngine==='dnscrypt'?'devices':'all';
}
function journalAcceptLog(r,search,grouped,wanted){
  state.logLoaded=true;
  state.logText=stripAnsi(r.log||'');
  if(wanted==='events'){
    if(r.log_engine)state.logEngine=r.log_engine;
    return;
  }
  state.queryLog=stripAnsi(r.query_log||'');
  state.queryEngine=r.query_engine||'';
  state.logEngine=r.log_engine||state.queryEngine;
  // Older backends return their single available journal. Do not retry in a loop.
  state.queryLogView=wanted;
  state.queryStatus=r.query_status||'unsupported';
  state.queryLanViaSteer=Number(r.query_lan_via_steer)===1;
  state.queryLogSearch=search;state.queryLogGrouped=grouped;
}
function journalAppendRow(view,record,tab,fresh){
  var tr=E('tr',{'role':'row','class':record.heading?'dm-journal-section':fresh?'dm-journal-new':''});
  if(record.heading){tr.appendChild(E('th',{'colspan':view.labels.length,'scope':'rowgroup'},record.heading));return tr;}
  function cell(i,value,cls,attrs){tr.appendChild(E('td',Object.assign({'role':'cell','class':cls||'','data-label':view.labels[i]},attrs||{}),value));}
  cell(0,record.time||'—','dm-journal-time',{'title':record.date||''});
  if(tab==='events'){
    cell(1,badge('dm-'+record.tone,record.level),'dm-journal-level');
    cell(2,record.text,'dm-journal-detail');
  }else{
    var name=record.name?[E('strong',{},record.name),E('small',{'class':'dm-journal-client'},journalClientLabel(view,record))]:[E('small',{},'См. сырые строки')];
    if(record.count>1)name.splice(1,0,E('span',{'class':'dm-journal-count','title':'Число запросов в просмотренных записях, не за всё время'},'×'+record.count));
    cell(1,name,'dm-journal-name');
    cell(2,record.type?E('span',{'title':flowTypeLabel(record.type)},record.type):'—','dm-journal-type');
    cell(3,badge('dm-'+record.tone,record.result),'dm-journal-result',{'title':record.code||''});
    var src=journalSourceInfo(record);
    var sourceLabel=[E('strong',{},src.title)];
    if(src.note)sourceLabel.push(E('small',{},src.note));
    var content=src.id&&src.key!=='other'?E('details',{'class':'dm-journal-resolver'},[
      E('summary',{'aria-label':'Резолвер: '+src.title+(src.note?' · '+src.note:'')+'; показать ID'},sourceLabel),
      E('small',{'class':'dm-journal-resolver-id'},src.id)
    ]):sourceLabel;
    cell(4,content,'dm-journal-source '+(src.key==='cache'?'is-cache':''));
    if(view.labels.length===6)cell(5,record.ms||'—','dm-journal-ms');
  }
  if(fresh)tr.addEventListener('animationend',function(){tr.classList.remove('dm-journal-new');},{once:true});
  return tr;
}

function journalUpdateRows(view,records,tab,animate){
  var old=view.rows, next=Object.create(null);
  records.forEach(function(record,i){next[record.key]=old[record.key]||journalAppendRow(view,record,tab,animate&&i>=records.length-8);});
  Object.keys(old).forEach(function(key){if(!next[key])old[key].remove();});
  var at=view.body.firstElementChild;
  records.forEach(function(record){
    var row=next[record.key];
    if(row===at)at=at.nextElementSibling;
    else view.body.insertBefore(row,at);
  });
  view.rows=next;
}

function journalEventWindow(records,limit){
  var groups=[], active=[];
  records.forEach(function(row){
    if(row.heading&&active.length){groups.push(active);active=[];}
    active.push(row);
  });
  if(active.length)groups.push(active);
  var offset=groups.map(function(group){return group[0].heading?1:0;});
  var sizes=groups.map(function(group,i){return group.length-offset[i];});
  var visible=groups.map(function(){return 0;});
  var remaining=limit;
  while(remaining>0){
    var advanced=false;
    for(var i=0;i<groups.length&&remaining>0;i++){
      if(visible[i]<sizes[i]){visible[i]++;remaining--;advanced=true;}
    }
    if(!advanced)break;
  }
  return groups.reduce(function(out,group,i){
    if(visible[i])return out.concat(offset[i]?[group[0]]:[],group.slice(group.length-visible[i]));
    return out;
  },[]);
}

function renderLog(root,fromAuto){
  var e=root.querySelector('#dm-log');if(!e)return;
  var ui=e.__dmJournal, tab=state.logTab||'queries';
  if(!ui){
    ui={};e.__dmJournal=ui;
    function control(label,fn,attrs){return btn(label,'cbi-button-neutral',fn,attrs);}
    function choose(next){
      if((state.logTab||'queries')===next)return;
      state.logTab=next;
      renderLog(root);showLog(root);
    }
    ui.queries=control('DNS-запросы',function(){choose('queries');});
    ui.events=control('События и ошибки',function(){choose('events');});
    ui.reload=control('Обновить',function(){if(!state.logLoading)showLog(root);});
    ui.auto=control('Автообновление',function(){toggleLogAuto(root);});
    ui.search=E('input',{'class':'dm-input','type':'search','maxlength':'253','placeholder':'Домен или IP клиента','aria-label':'Поиск по домену или IP клиента'});
    ui.search.value=state.querySearch||'';
    function searchLog(){state.querySearch=String(ui.search.value||'').trim();showLog(root);}
    ui.search.addEventListener('keydown',function(ev){if(ev.key==='Enter'){ev.preventDefault();searchLog();}});
    ui.find=control('Найти',searchLog);
    ui.group=control('Группировать',function(){if(!state.logLoading){state.queryGroup=state.queryGroup===false;showLog(root);}});
    ui.filter=E('div',{'class':'dm-journal-filter'},[ui.search,ui.find,ui.group]);
    ui.resultFilter=E('select',{'class':'cbi-input-select','aria-label':'Фильтр по результату'});
    ui.sourceFilter=E('select',{'class':'cbi-input-select','aria-label':'Оператор или тип записи'});
    ui.resolverFilter=E('select',{'class':'cbi-input-select','aria-label':'Конкретный резолвер',hidden:true});
    ui.resultFilter.addEventListener('change',function(){state.journalResult=ui.resultFilter.value;renderLog(root);});
    ui.sourceFilter.addEventListener('change',function(){
      var before=journalLogView();
      state.journalOperator=ui.sourceFilter.value;state.journalResolver='';
      if(journalLogView()!==before){state.journalResult='';showLog(root);}
      else renderLog(root);
    });
    ui.resolverFilter.addEventListener('change',function(){state.journalResolver=ui.resolverFilter.value;renderLog(root);});
    [ui.resultFilter,ui.sourceFilter,ui.resolverFilter].forEach(function(select){
      select.addEventListener('blur',function(){
        if(select.__dmPendingOptions)select.__dmPendingOptions();
      });
    });
    ui.mask=control('Скрыть клиентов',function(){journalMaskClients(!journalMaskClients());renderLog(root);},{'aria-describedby':'dm-journal-privacy-note'});
    ui.maskHint=E('p',{'id':'dm-journal-privacy-note','class':'dm-mini dm-journal-privacy','role':'status',hidden:true},'Клиенты и сырые строки скрыты только здесь. Домены и источники видны.');
    ui.filterCount=E('span',{'class':'dm-mini dm-journal-filter-count','aria-live':'polite'});
    ui.rowFilters=E('div',{'class':'dm-journal-row-filters','role':'group','aria-label':'Фильтры загруженных запросов'},[ui.resultFilter,ui.sourceFilter,ui.resolverFilter,ui.mask,ui.filterCount]);
    ui.notice=E('div',{'class':'dm-journal-notice',hidden:true});
    ui.hint=E('div',{'class':'dm-mini dm-journal-hint'});
    ui.pending=control('К последним записям',function(){if(ui.view)ui.view.node.scrollTop=ui.view.node.scrollHeight;renderLog(root);if(ui.view)ui.view.node.focus({preventScroll:true});},{hidden:true,'aria-live':'polite','data-dm-journal-latest':''});
    ui.message=E('div',{'class':'dm-hint','role':'status',hidden:true});
    ui.area=E('div',{'class':'dm-journal-content'});
    ui.eventLimit=120;
    ui.more=control('Показать ещё события',function(){
      ui.eventLimit+=120;renderLog(root);
      if(ui.more.hidden&&ui.view)ui.view.node.focus({preventScroll:true});
    },{hidden:true});
    ui.raw=E('pre',{'class':'dm-log','tabindex':'0','aria-label':'Сырые строки журнала'});
    ui.details=E('details',{'class':'dm-fold dm-journal-raw',hidden:true},[E('summary',{},'Подробности · сырые строки'),E('div',{'class':'dm-fold-content'},[ui.raw])]);
    var tabs=E('div',{'class':'dm-journal-tabs','role':'group','aria-label':'Раздел журнала'},[ui.queries,ui.events]);
    var toolbar=E('div',{'class':'dm-journal-toolbar'},[ui.filter,ui.reload,ui.auto]);
    var content=E('div',{'class':'dm-journal-view'},[ui.area,ui.pending]);
    e.appendChild(card('Журнал',[ui.notice,tabs,toolbar,ui.rowFilters,ui.maskHint,ui.hint,ui.message,content,ui.more,ui.details],'dm-journal dm-flat-section'));
  }
  function toggle(el,on){el.classList.toggle('active',on);el.setAttribute('aria-pressed',String(on));}
  if(ui.drawnTab&&ui.drawnTab!==tab)ui.pendingTabMotion=true;
  ui.drawnTab=tab;
  var queries=tab!=='events', busy=!!state.logLoading, grouped=state.queryGroup!==false, masked=queries&&journalMaskClients();
  // Cached route rendering disables all controls. The journal preserves its DOM,
  // so unlock those same nodes once a fresh snapshot is available.
  if(!state.statusFromCache)[ui.queries,ui.events,ui.reload,ui.auto,ui.search,ui.find,ui.group,ui.pending,ui.more,ui.resultFilter,ui.sourceFilter,ui.resolverFilter,ui.mask].forEach(function(el){el.disabled=false;});
  toggle(ui.queries,tab==='queries');toggle(ui.events,!queries);toggle(ui.auto,!!state.logAuto);toggle(ui.group,grouped);toggle(ui.mask,masked);
  ui.maskHint.hidden=!masked;
  ui.filter.hidden=!queries;
  ui.rowFilters.hidden=!queries;
  var wantedView=journalLogView();
  var arrivalOnly=queries&&(state.queryEngine==='dnsmasq'||wantedView==='devices');
  var allowSources=queries&&(!arrivalOnly||state.logEngine==='dnscrypt');
  var wantedResult=queries&&!arrivalOnly?(state.journalResult||''):'', wantedOperator=allowSources?(state.journalOperator||''):'',
    wantedResolver=wantedOperator?(state.journalResolver||''):'';
  ui.sourceFilter.hidden=!allowSources;ui.resultFilter.hidden=arrivalOnly;
  if(queries)ui.more.hidden=true;
  var rowFilterKey=JSON.stringify([wantedResult,wantedOperator,wantedResolver,queries?0:ui.eventLimit]);
  function updateRowFilters(all,visible){
    if(!queries)return;
    journalFilterOptions(ui.resultFilter,all.map(function(row){return row.result;}),wantedResult,'Все результаты');
    var sources=all.map(journalSourceInfo), operators=Object.keys(journalOperators).filter(function(k){
      return k===wantedOperator||(k==='arrival'&&state.logEngine==='dnscrypt')||sources.some(function(src){return src.key===k;});
    }).map(function(k){return [k,journalOperators[k]];});
    if(allowSources){
      if(wantedView==='devices'&&ui.allOperators)operators=ui.allOperators;
      else if(wantedView!=='devices')ui.allOperators=operators;
      if(!operators.some(function(option){return option[0]==='arrival';})&&state.logEngine==='dnscrypt')operators=operators.concat([['arrival',journalOperators.arrival]]);
      journalNamedOptions(ui.sourceFilter,operators,wantedOperator,'Все источники');
    }
    var variants=Object.create(null);
    if(wantedOperator)sources.forEach(function(src){if(src.key===wantedOperator&&src.id)variants[src.id]=src;});
    if(wantedResolver&&!variants[wantedResolver])variants[wantedResolver]=journalSourceInfo({source:wantedResolver});
    var ids=Object.keys(variants), counts=Object.create(null);
    ids.forEach(function(id){var note=variants[id].note;if(note)counts[note]=(counts[note]||0)+1;});
    ui.resolverFilter.hidden=arrivalOnly||!wantedOperator||(!wantedResolver&&ids.length<2);
    journalNamedOptions(ui.resolverFilter,ids.map(function(id){
      var note=variants[id].note;return [id,note&&counts[note]===1?note:id];
    }).sort(function(a,b){return a[1].localeCompare(b[1],'ru');}),wantedResolver,'Все серверы');
    var count=(wantedResult||wantedOperator||wantedResolver)?'Строк: '+visible.length+' из '+all.length:'';
    if(ui.filterCount.textContent!==count)ui.filterCount.textContent=count;
  }
  ui.auto.textContent=state.logAuto?'Автообновление · 5 сек':'Автообновление выкл.';
  [ui.reload,ui.group].forEach(function(el){if(busy)el.setAttribute('aria-disabled','true');else el.removeAttribute('aria-disabled');});
  ui.reload.textContent=busy?'Обновляю…':'Обновить';
  ui.reload.classList.toggle('dm-pending',busy);
  var journalError=state.pageNotice.log||'';
  ui.notice.hidden=!journalError;
  if(ui.notice.__dmText!==journalError){
    ui.notice.__dmText=journalError;
    var result=managedFeedback('journal-error',journalError,'error',function(){
      if(state.pageNotice.log!==journalError)return;
      state.pageNotice.log='';ui.notice.__dmText='';
    });
    ui.notice.replaceChildren.apply(ui.notice,result?[result]:[]);
  }
  var body=queries?state.queryLog:state.logText;
  var correctView=!state.queryLogView||state.queryLogView===wantedView||
    (wantedView==='devices'&&state.queryLogView==='all'&&busy);
  var currentFilter=!queries||(correctView&&((state.queryLogSearch==null&&!state.querySearch)||(state.queryLogSearch===(state.querySearch||'')&&state.queryLogGrouped===grouped)));
  var filterKey=JSON.stringify([tab,queries?state.querySearch||'':'',queries&&grouped,arrivalOnly,masked]);
  if(ui.filterKey!==filterKey){
    ui.filterKey=filterKey;ui.view=null;ui.snapshot=null;ui.rowsFilterKey=null;ui.parsedBody=null;ui.area.replaceChildren();ui.raw.textContent='';ui.details.open=false;
  }
  ui.hint.textContent=queries?'Поиск по домену или точному IP клиента. IP ищется в журнале dnsmasq. До 160 результатов из последних 10 000 записей каждого источника. '+(arrivalOnly?'Устройства по входящим записям dnsmasq. Имена из текущего списка роутера; если имени нет, показан IP. Резолвер не указан, журнал не измеряет время ответа. ':(state.queryEngine==='mixed'?'Запросы устройств и записи DNSCrypt показаны в одной ленте, без привязки друг к другу. ':'Выберите оператора или кэш; ID резолвера раскрывается в строке. '))+(grouped?'Повторы сгруппированы.':'Без группировки.')+' Фильтры действуют на загруженные строки; сырые строки не меняются.':'События разделены по источникам.';
  ui.pending.hidden=true;
  var empty=!queries?'Событий пока нет.':state.queryStatus==='disabled'?'Показ запросов выключен. Включите журнал в настройках сети.':
    state.queryStatus==='unsupported'?'Состояние журнала запросов недоступно.':
    arrivalOnly&&state.queryLanViaSteer?'DNS перехватывает Steer. Запросы, которые он пересылает локально, видны без IP устройства.':state.querySearch?'Запросов по этому поиску нет.':'Запросов пока нет.';
  var present=!!(state.logLoaded&&currentFilter&&body);
  var view=ui.view, atEnd=!view||view.node.scrollHeight-view.node.clientHeight-view.node.scrollTop<30;
  // Do not discard the old tail or move the viewport while a person reads it.
  var keep=!!(fromAuto&&view&&!atEnd&&(!queries||state.queryStatus==='enabled')&&currentFilter);
  if(!present&&!keep){
    ui.more.hidden=true;
    ui.message.hidden=!!state.pageNotice.log;
    ui.message.textContent=busy?'Загружаю журнал…':state.logLoaded&&currentFilter?empty:'Журнал загрузится автоматически.';
    ui.area.hidden=true;ui.details.hidden=true;ui.area.replaceChildren();
    ui.view=null;ui.snapshot=null;ui.rowsFilterKey=null;ui.raw.textContent='';updateRowFilters([],[]);
    return;
  }
  if(ui.snapshot===body&&ui.rowsFilterKey===rowFilterKey){
    ui.message.hidden=!!(view&&Object.keys(view.rows).length)||!!state.pageNotice.log;
    refreshNames(view,ui.visibleRows||[]);
    return;
  }
  if(ui.parsedBody!==body){ui.parsedBody=body;ui.parsedRows=journalRecords(body,tab);}
  var records=queries?journalFilterRecords(ui.parsedRows,wantedResult,wantedOperator,wantedResolver):journalEventWindow(ui.parsedRows,ui.eventLimit);
  ui.more.hidden=queries||records.filter(function(row){return !row.heading;}).length>=ui.parsedRows.filter(function(row){return !row.heading;}).length;
  if(keep){
    var changed=records.filter(function(row){return !view.rows[row.key];}).length;
    ui.pending.hidden=false;
    ui.pending.textContent=changed?'Новых или изменённых строк: '+changed+' · к последним':'Журнал обновился · к последним';
    return;
  }
  updateRowFilters(ui.parsedRows,records);
  var filteredOut=!records.length;
  ui.message.hidden=!filteredOut||!!state.pageNotice.log;
  ui.message.textContent=filteredOut?'По этим фильтрам строк нет.':'';
  ui.area.hidden=filteredOut;ui.details.hidden=masked;
  if(ui.pendingTabMotion&&!filteredOut){ui.pendingTabMotion=false;animateReading(ui.area);}
  if(!view){view=ui.view=journalTable(queries?'queries':'events',!arrivalOnly,masked);ui.area.appendChild(view.node);}
  var top=view.node.scrollTop;
  journalUpdateRows(view,records,tab,ui.snapshot!==null&&(!!fromAuto||ui.rowsFilterKey!==rowFilterKey));
  ui.rowsFilterKey=rowFilterKey;ui.snapshot=body;ui.visibleRows=records;
  refreshNames(view,records);
  var rawText=masked?'':body;
  if(ui.raw.textContent!==rawText)ui.raw.textContent=rawText;
  view.node.scrollTop=atEnd?view.node.scrollHeight:top;
  function refreshNames(view,records){
    if(masked||!view||!records.some(function(row){return row.source==='dnsmasq'&&row.client;}))return;
    paintJournalClientNames(view,records);
    var hints=refreshLocalClientHints();
    if(hints&&ui.hintWait!==hints){
      ui.hintWait=hints;
      hints.then(function(){
        if(ui.hintWait===hints&&ui.view&&!journalMaskClients())paintJournalClientNames(ui.view,ui.visibleRows||[]);
      });
    }
  }

}

function render(root,st){
  document.querySelectorAll('a[href*="/dns-manager/slots"]').forEach(function(link){
    var label=link.querySelector('.dm-design-icon + span, .dm-mobile-icon + span')||link;
    label.textContent='DNS-серверы';
  });
  renderHeader(root,st,state.statusFromCache?(state.statusError||'Обновляю данные…'):null);
  state.activeTab=currentRoute();
  switch(state.activeTab){
    case 'doh':
      renderDoH(root,st);
      renderProfiles(root,st);
      break;
    case 'slots':
      renderSlots(root,st);
      break;
    case 'devices':
      renderDeviceDns(root,st);
      break;
    case 'network':
      renderNetwork(root,st);
      break;
    case 'time':
      renderTime(root,st);
      break;
    case 'catalog':
      renderCatalog(root);
      break;
    case 'log':
      renderLog(root);
      break;
    default:
      state.activeTab='dashboard';
      renderOverview(root,st);
      break;
  }
  setActiveTab(root,state.activeTab);
  if(root.__dmDeferredScroll){
    var restore=root.__dmDeferredScroll;root.__dmDeferredScroll=null;
    if((window.scrollY||0)===restore.at)window.scrollTo(0,restore.target);
  }
  if(!root.classList.contains('dm-enter')){
    root.classList.add('dm-enter');
    // The cold Overview reveals its status card separately after the reply.
    if(!root.__dmOverviewStartup)root.classList.add('dm-motion-enter');
    if(typeof window!=='undefined'&&window.setTimeout)window.setTimeout(function(){root.classList.remove('dm-motion-enter');},1345);
  }
  if(state.statusFromCache){
    var header=root.querySelector('#dm-header');
    root.querySelectorAll('button,input,select,textarea').forEach(function(el){
      if(!el.disabled){el.__dmCacheLocked=true;el.disabled=true;}
    });
    if(header&&state.statusError)header.querySelector('.dm-header').appendChild(btn('Повторить','cbi-button-neutral',function(){
      state.statusError='';render(root,st);scheduleBackgroundStatus(root);
    },{'data-dm-status-retry':'1'}));
  }
}
function routeStatusCall(){
  var route=arguments[0]||currentRoute();
  switch(route){
    case 'doh':
    case 'slots':
      return callDohStatus();
    case 'devices':
      return Promise.all([
        callDohStatus(),
        callLanDevices().catch(function(){return {ok:false,devices:[]};})
      ]).then(function(v){window.dmLanDevices=v[1]||{};return v[0]||{};});
    case 'network': return callNetworkStatus(1);
    case 'time': return callTimeStatus();
    case 'catalog':
      var requestedCategory=state.category, requestedProtocol=state.catalogProtocol, requestedCountry=state.catalogCountry, requestedSort=state.catalogSort, requestedOffset=state.offset, requestedLimit=state.limit;
      function catalogSelector(engine){
        return catalogSelectorFor(engine,requestedCategory,requestedProtocol,requestedCountry,requestedSort);
      }
      var statusPromise=callDohStatus();
      var catalogPromise=callPageMeta().then(function(meta){
        if(!meta||meta.ok===false||!meta.catalog_engine)return statusPromise.then(function(st){return {meta:meta,engine:(st||{}).dnscrypt_engine};});
        return {meta:meta,engine:meta.catalog_engine};
      }).then(function(v){
        v.selector=catalogSelector(v.engine);
        return callCatalog(v.selector,requestedOffset,requestedLimit,0).then(function(data){v.data=data;return v;});
      });
      return Promise.all([statusPromise,catalogPromise]).then(function(values){
        var st=values[0]||{}, v=values[1], selector=catalogSelector(st.dnscrypt_engine);
        return (v.selector===selector?Promise.resolve(v.data):callCatalog(selector,requestedOffset,requestedLimit,0)).then(function(data){
          if(state.category!==requestedCategory||state.catalogProtocol!==requestedProtocol||state.catalogCountry!==requestedCountry||state.catalogSort!==requestedSort||state.offset!==requestedOffset||state.limit!==requestedLimit)return Object.assign({},st,v.meta||{});
          if(!data||data.ok===false){
            window.dmCatalog=null;state.catalogLoaded=false;state.catalogLoadFailed=true;
            state.pageNotice.catalog=(data&&data.error)||'Не удалось загрузить каталог DNS.';
          }else{if(Number.isInteger(data.offset)&&data.offset>=0)state.offset=data.offset;window.dmCatalog=data;state.catalogLoaded=true;state.catalogCacheSelector=selector;if(state.catalogLoadFailed)state.pageNotice.catalog='';state.catalogLoadFailed=false;}
          return Object.assign({},st,v.meta||{});
        });
      });
    case 'log':
      var logView=journalLogView(), logSearch=logView==='events'?'':state.querySearch||'', logGrouped=state.queryGroup!==false;
      return callLog(160,logSearch,logGrouped?'1':'0',logView).then(function(r){
        var relevant=logView===journalLogView()&&(logView==='events'||(logSearch===(state.querySearch||'')&&logGrouped===(state.queryGroup!==false)));
        if(!r||r.ok===false){if(relevant){state.logLoaded=false;state.pageNotice.log=(r&&r.error)||'Не удалось загрузить журнал.';}return {ok:true};}
        if(relevant){journalAcceptLog(r,logSearch,logGrouped,logView);state.pageNotice.log='';}
        var st=Object.assign({},r);delete st.log;delete st.query_log;delete st.query_status;delete st.query_engine;delete st.query_view;delete st.log_engine;return st;
      });
    case 'dashboard':
      return callStatus(0);
    default:
      return callStatus(0);
  }
}
function ensureStatusPromise(){
  var route=arguments[0]||currentRoute(),promiseKey=statusCacheKey(route)||route;
  var generation=window.dmCacheGeneration||0;
  window.dmStatusPromises=window.dmStatusPromises||Object.create(null);
  if(window.dmStatusPromises[promiseKey])return window.dmStatusPromises[promiseKey];
  var promise=routeStatusCall(route).then(function(st){
    if(generation!==(window.dmCacheGeneration||0))throw new Error('Состояние устарело после переключения движка');
    if(!st||st.ok!==true)throw new Error((st&&st.error)||'Пустой ответ состояния');
    var key=statusCacheKey(route);
    var aux=routeCacheAux(route);
    if(key&&aux!==false)saveRouteCache(key,st,aux);
    return st;
  }).catch(function(err){
    window.dmStatusError=err;
    throw err;
  }).then(function(st){
    if(window.dmStatusPromises[promiseKey]===promise)delete window.dmStatusPromises[promiseKey];
    return st;
  },function(err){
    if(window.dmStatusPromises[promiseKey]===promise)delete window.dmStatusPromises[promiseKey];
    throw err;
  });
  window.dmStatusPromises[promiseKey]=promise;
  return promise;
}

function statusCacheKey(route){
  if(route==='doh'||route==='slots')return 'doh';
  return ['dashboard','network','time','devices','catalog','log'].indexOf(route)>=0?route:'';
}
function saveRouteCache(key,st,aux){
  try{
    window.dmRouteCache=window.dmRouteCache||Object.create(null);
    var entry=JSON.parse(JSON.stringify({ts:Date.now(),data:st,aux:aux}));
    window.dmRouteCache[key]=entry;
    // Provider URLs may contain private account paths. Keep them out of persistent UI caches.
    if(st&&st.dnscrypt_engine==='dnsproxy')return;
    if(typeof session!=='undefined'&&session.setLocalData)
      session.setLocalData('dns-manager-route-2.78-'+key,entry);
  }catch(e){}
}
function invalidateRouteCaches(){
  window.dmCacheGeneration=(window.dmCacheGeneration||0)+1;
  window.dmRouteCache=Object.create(null);
  window.dmStatusPromises=Object.create(null);
  ['dashboard','doh','network','time','devices','catalog','log'].forEach(function(key){
    try{if(typeof session!=='undefined'&&session.setLocalData)session.setLocalData('dns-manager-route-2.78-'+key,null);}catch(e){}
  });
}
function clearEngineUiState(){
  invalidateRouteCaches();
  state.dnscryptProtocol=null;state.dnscryptStrategy=null;state.dnscryptPoolDraft=null;
  state.pageNotice={};state.profileProgress=null;state.profileOutput='';state.profileResumeStarted=false;
  state.regionalNotice='';state.pendingProfile='';state.pendingRegional=null;state.pendingDnscryptServer='';state.dnscryptDiagnostic='';state.dnscryptDiagnosticKind='';state.dnscryptDiagnosticResult='';
  state.domainDiagnosticCard=null;
  state.lastAction=null;state.lastJob=null;state.checking={};state.fullTest=null;state.catalogProgress=null;state.dnscryptCatalogResult='';state.dnscryptCatalogProgress=null;
  if(window.dmState){
    ['profile_job_status','profile_job_result','profile_job_profile','profile_job_started','profile_job_finished','profile_job_message'].forEach(function(key){delete window.dmState[key];});
  }
}
function routeCacheEntry(key){
  var entry=key&&window.dmRouteCache&&window.dmRouteCache[key];
  if(!entry&&key){
    try{if(typeof session!=='undefined'&&session.getLocalData)entry=session.getLocalData('dns-manager-route-2.78-'+key);}catch(e){}
  }
  if(!entry||typeof entry.ts!=='number'||Date.now()-entry.ts<0||Date.now()-entry.ts>300000||!entry.data||entry.data.ok!==true)return null;
  return entry;
}
function routeCacheAux(route){
  if(route==='devices')return window.dmLanDevices&&window.dmLanDevices.ok?{devices:window.dmLanDevices}:false;
  if(route==='catalog')return state.catalogLoaded&&state.category==='all'&&state.catalogCountry==='all'&&state.offset===0&&window.dmCatalog?{catalog:window.dmCatalog,limit:state.limit,selector:state.catalogCacheSelector}:false;
  if(route==='log')return state.logLoaded&&state.queryLogSearch===''&&state.queryLogGrouped===true?{log:String(state.logText||'').slice(-131072),queryLog:String(state.queryLog||'').slice(-131072),queryStatus:state.queryStatus||'unsupported',queryLanViaSteer:state.queryLanViaSteer===true,queryEngine:state.queryEngine||'',logEngine:state.logEngine||'',queryView:state.queryLogView||'',querySearch:'',queryGrouped:true}:false;
  return null;
}
function restoreRouteAux(route,aux,routeData){
  if(route==='devices'){
    if(!aux||!aux.devices||aux.devices.ok!==true||!Array.isArray(aux.devices.devices))return false;
    window.dmLanDevices=aux.devices;
  }else if(route==='catalog'){
    if(!aux||!aux.catalog||aux.catalog.ok===false||!Array.isArray(aux.catalog.servers)||aux.limit!==state.limit||state.category!=='all'||state.catalogCountry!=='all'||state.offset!==0)return false;
    var selector=catalogSelectorFor((routeData||{}).dnscrypt_engine,'all',state.catalogProtocol,'all',state.catalogSort);
    if(aux.selector!==selector)return false;
    state.catalogCacheSelector=selector;window.dmCatalog=aux.catalog;state.catalogLoaded=true;state.catalogLoadFailed=false;
  }else if(route==='log'){
    if(!aux||typeof aux.log!=='string'||aux.log.length>131072||aux.querySearch!==''||aux.queryGrouped!==true||state.querySearch||state.queryGroup===false)return false;
    state.queryLogSearch='';state.queryLogGrouped=true;state.logText=aux.log;state.queryLog=String(aux.queryLog||'').slice(-131072);state.queryStatus=aux.queryStatus||'unsupported';state.queryLanViaSteer=aux.queryLanViaSteer===true;state.queryEngine=aux.queryEngine||'';state.logEngine=aux.logEngine||'';state.queryLogView=aux.queryView||'';state.logLoaded=true;
  }
  return true;
}
function cachedRouteStatus(route){
  var key=statusCacheKey(route),entry=routeCacheEntry(key);
  if(!entry)return null;
  try{
    var copy=JSON.parse(JSON.stringify(entry));
    if(!restoreRouteAux(route,copy.aux,copy.data))return null;
    var st=copy.data;st.__dmCachedRoute=route;st.__dmCacheFresh=Date.now()-copy.ts<=15000;return st;
  }catch(e){return null;}
}
function cachedHeaderStatus(){
  var keys=['dashboard','doh','network','time','devices','catalog','log'];
  for(var i=0;i<keys.length;i++){
    var entry=routeCacheEntry(keys[i]);
    if(entry&&entry.data.luci_version)return {luci_version:entry.data.luci_version};
  }
  return {};
}
function applyStatusToCurrentRoot(st,route){
  if(route&&currentRoute()!==route)return;
  var root=window.dmCurrentRoot;
  if(!rootAlive(root))return;
  if(state.statusFromCache)root.querySelectorAll('button,input,select,textarea').forEach(function(el){
    if(el.__dmCacheLocked){delete el.__dmCacheLocked;el.disabled=false;}
  });
  state.statusError='';
  state.statusFromCache=false;
  var loading=root.querySelector&&root.querySelector('#dm-initial-loading');
  var reveal=loading&&route!=='dashboard'&&root.__dmSoftRoute;
  if(loading)loading.remove();
  window.dmState=st||{};
  render(root,st||{});
  if(reveal)animateRouteEntry(root);
}
function refresh(root,keepPosition){
  if(!rootAlive(root))root=window.dmCurrentRoot;
  if(!rootAlive(root))return Promise.resolve();
  var route=currentRoute();
  return ensureStatusPromise(route).then(function(st){
    if(window.dmCurrentRoot!==root)return;
    applyStatusToCurrentRoot(st,route);
  }).catch(function(err){
    if(!rootAlive(root)||window.dmCurrentRoot!==root||currentRoute()!==route)return;
    state.statusError=withRpcError('Не удалось получить состояние DNS Manager через RPC (status).',err);
    window.dmState=window.dmState||{};
    render(root,window.dmState||{});
  });
}
function watchNativeCatalog(root){
  if(root.__dmCatalogWatch)return;
  root.__dmCatalogWatch=true;
  var wasRunning=false;
  function poll(){
    if(!rootAlive(root)||window.dmCurrentRoot!==root){root.__dmCatalogWatch=false;return;}
    callPageMeta().then(function(meta){
      if(!rootAlive(root)||window.dmCurrentRoot!==root){root.__dmCatalogWatch=false;return;}
      var status=meta&&meta.catalog_engine==='dnscrypt-proxy2'?meta.native_catalog_check:'';
      if(status==='running'){
        wasRunning=true;state.nativeCatalogNotice='running';renderHeader(root,window.dmState||{});
        window.setTimeout(poll,4000);return;
      }
      if(wasRunning&&(state.busy||state.jobRunning||(root.contains(document.activeElement)&&/^(INPUT|TEXTAREA|SELECT)$/.test(document.activeElement.tagName)))){window.setTimeout(poll,4000);return;}
      root.__dmCatalogWatch=false;
      state.nativeCatalogNotice=status==='fail'?'fail':'';
      if(wasRunning){invalidateRouteCaches();refresh(root,true);}else if(state.nativeCatalogNotice)renderHeader(root,window.dmState||{});
    }).catch(function(){root.__dmCatalogWatch=false;});
  }
  poll();
}
function scheduleBackgroundStatus(root,initial){
  var route=currentRoute(),retried=arguments[2]===true;
  if(window.dmStatusRefreshTimer)window.clearTimeout(window.dmStatusRefreshTimer);
  window.dmStatusRefreshTimer=window.setTimeout(function(){
    window.dmStatusRefreshTimer=null;
    if(!rootAlive(root)||window.dmCurrentRoot!==root||currentRoute()!==route)return;
    var request=ensureStatusPromise(route);
    var previewCard=initial&&route==='dashboard'?root.querySelector('.dm-overview-dns-status[data-dm-preview]'):null;
    var slowTimer=null,deadlineTimer=null;
    if(previewCard){
      var title=previewCard.querySelector('.dm-startup-title'),note=previewCard.querySelector('.dm-startup-note');
      previewCard.removeAttribute('data-dm-startup-error');previewCard.setAttribute('aria-busy','true');
      title.textContent='Загружаем состояние DNS…';
      note.textContent='Запрашиваю состояние роутера.';
      slowTimer=window.setTimeout(function(){
        if(!rootAlive(root)||window.dmCurrentRoot!==root)return;
        title.textContent='Роутер отвечает дольше обычного…';
        note.textContent='Запрос состояния ещё выполняется. Настройки не меняются.';
      },2800);
      var original=request;
      request=Promise.race([original,new Promise(function(resolve,reject){
        deadlineTimer=window.setTimeout(function(){
          if(window.dmStatusPromises&&window.dmStatusPromises.dashboard===original)delete window.dmStatusPromises.dashboard;
          reject(new Error('Роутер не ответил вовремя'));
        },14000);
      })]);
    }
    function clearStartupTimers(){if(slowTimer)window.clearTimeout(slowTimer);if(deadlineTimer)window.clearTimeout(deadlineTimer);}
    request.then(function(st){
      clearStartupTimers();
      if(window.dmCurrentRoot===root&&(initial||(!state.busy&&!state.jobRunning&&!state.catalogLoading&&!(root.contains(document.activeElement)&&/^(INPUT|TEXTAREA|SELECT)$/.test(document.activeElement.tagName))))){applyStatusToCurrentRoot(st,route);}
      startPageBackgroundTasks(root,route);
    }).catch(function(err){
      clearStartupTimers();
      if(!rootAlive(root)||window.dmCurrentRoot!==root||currentRoute()!==route)return;
      var canceled=route==='dashboard'&&((err&&err.name)==='AbortError'||rpcErrorText(err)==='XHR request aborted by browser');
      if(canceled&&!retried){
        if(previewCard){
          previewCard.querySelector('.dm-startup-title').textContent='Соединение прервалось';
          previewCard.querySelector('.dm-startup-note').textContent='Повторю запрос, когда вкладка доступна.';
        }
        retryCanceledDashboardStatus(root,initial);
        return;
      }
      state.statusError=canceled?'Не удалось обновить состояние LuCI после повторной попытки.':withRpcError('Не удалось загрузить состояние DNS Manager.',err);
      if(previewCard){
        previewCard.removeAttribute('aria-busy');previewCard.setAttribute('data-dm-startup-error','');
        previewCard.querySelector('.dm-startup-title').textContent='Нет ответа от DNS Manager';
        previewCard.querySelector('.dm-startup-note').textContent='Не удалось получить текущее состояние. Нажмите «Повторить».';
      }
      if(initial){
        root.__dmInitialFlow=null;
        var loading=root.querySelector('#dm-initial-loading');
        if(loading){loading.hidden=true;renderHeader(root,cachedHeaderStatus(),state.statusError);root.querySelector('#dm-header .dm-header').appendChild(btn('Повторить','cbi-button-neutral',function(){loading.hidden=false;renderHeader(root,cachedHeaderStatus(),'Загружаю данные…');scheduleBackgroundStatus(root,true);}));}
      }else render(root,window.dmState||{});
      startPageBackgroundTasks(root,route);
    });
  },0);
}
function retryCanceledDashboardStatus(root,initial){
  function resume(){
    if(!rootAlive(root)||window.dmCurrentRoot!==root||currentRoute()!=='dashboard')return;
    if(document.hidden){
      function visible(){
        if(document.hidden)return;
        document.removeEventListener('visibilitychange',visible);
        resume();
      }
      document.addEventListener('visibilitychange',visible);
      return;
    }
    scheduleBackgroundStatus(root,initial,true);
  }
  window.setTimeout(resume,900);
}
function paintVersionCheckOnDashboard(root){
  if(currentRoute()!=='dashboard')return;
  var target=window.dmCurrentRoot||root;
  if(rootAlive(target))repaintVersionsCard(target,window.dmState||{});
}

function finishVersionCheck(root,result,error){
  var check=state.versionCheck;
  check.running=false;
  check.resultConfirmed=!error;
  check.type='error';
  if(error)check.message=withRpcError('Результат проверки актуальности не подтверждён.',error);
  else if(!result||!result.ok)check.message=(result&&result.error)||'Проверка актуальности не выполнена.';
  else{
    // The version worker returns status_json; merge only version fields so
    // finishing a check never repaints DNS state or replaces the open map.
    function withVersions(st){
      var copy=Object.assign({},st);
      Object.keys(result).forEach(function(key){
        if(/^(?:manager_(?:version|latest_version|check_ok|update_available|update_error)|luci_(?:version|latest_version|update_checked(?:_at)?|update_available|update_error)|hdp_(?:version|latest_version|check_ok|update_available|update_error)|catalog_(?:version|revision|total|latest_(?:version|rev|total)|check_ok|update_available|update_error)|native_catalog_(?:count|updated|source|check|updater)|components_checked_at)$/.test(key)){
          var observedEngine=result.version_engine||result.dnscrypt_engine;
          if(key.indexOf('hdp_')===0&&observedEngine&&(st.dnscrypt_engine==='dnscrypt-proxy2')!==(observedEngine==='dnscrypt-proxy2'))return;
          copy[key]=result[key];
        }
      });
      return copy;
    }
    var cached=window.dmRouteCache&&window.dmRouteCache.dashboard;
    if(cached&&cached.data)cached.data=withVersions(cached.data);
    if(currentRoute()==='dashboard'&&window.dmState)window.dmState=withVersions(window.dmState);
    var issues=[];
    function issue(name,error,checked){
      if(error||!yes(checked))issues.push(name+': '+(error||'результат не получен'));
    }
    issue('DNS Manager',result.manager_update_error,result.manager_check_ok);
    issue('LuCI',result.luci_update_error,result.luci_update_checked);
    issue('Каталог DNS',result.catalog_update_error,result.catalog_check_ok);
    if(result.hdp_version||result.hdp_update_error)issue((result.version_engine||result.dnscrypt_engine)==='dnscrypt-proxy2'?'DNSCrypt Proxy 2':'DNS-движок',result.hdp_update_error,result.hdp_check_ok);
    if(yes(result.native_catalog_updater)&&result.native_catalog_check!=='ok')issues.push('Каталог DNSCrypt: '+(result.native_catalog_check==='fail'?'не обновился, сохранён прежний список':'результат не получен'));
    var updates=hasAvailableUpdates(result)||(yes(result.hdp_check_ok)&&!result.hdp_update_error&&yes(result.hdp_update_available));
    if(issues.length){
      check.type='info';check.message=(updates?'Есть обновления. ':'')+'Не удалось проверить всё: '+issues.join('; ')+'.';
    }else{
      check.type='ok';check.message=updates?'Проверка завершена: есть обновления.':'Проверка завершена. Новых версий не найдено.';
    }
  }
  paintVersionCheckOnDashboard(root);
}

function checkUpdate(root,force){
  if(state.updatingEngine||state.updatingAll||(state.versionCheck&&state.versionCheck.running))return;
  globalUpdateNotice('', 'info');
  state.versionCheck={running:true,phase:'preparing',started:Date.now()};
  paintVersionCheckOnDashboard(root);
  return callUpdateCheck(force?1:0).then(function(reply){return awaitSettingResult(reply,function(j){observeVersionCheck(root,j);});}).then(function(r){
    finishVersionCheck(root,r);
  },function(err){finishVersionCheck(root,null,err);});
}

function observeVersionCheck(root,j){
  var check=state.versionCheck;
  if(!check||!check.running||!j)return;
  var stamp=Number(j.started);
  if(stamp>0){check.jobStarted=stamp;check.started=stamp*1000;}
  if(j.phase)check.phase=j.phase;
  if(j.status==='running'){
    var elapsed=Math.floor((Date.now()-(check.started||Date.now()))/1000);
    var paintKey=(check.phase||'unknown')+':'+elapsed;
    if(check.paintKey!==paintKey){check.paintKey=paintKey;paintVersionCheckOnDashboard(root);}
  }
}

function versionJobResult(j){
  var result;
  try{result=JSON.parse(String(j.output||'').trim());}catch(e){result=null;}
  if(j.status==='done'&&j.result==='ok'&&result&&result.ok)return result;
  return {ok:false,error:(result&&result.error)||j.error||'Не удалось подтвердить результат проверки версий.'};
}

function resumeVersionCheck(root){
  if(state.versionResumeStarted||!rootAlive(root)||state.updatingAll||(state.versionCheck&&state.versionCheck.running))return;
  state.versionResumeStarted=true;
  return callJob('version').then(function(j){
    if(!j||!j.ok||state.updatingAll||(state.versionCheck&&state.versionCheck.running))return;
    if(j.status==='running'){
      state.versionCheck={running:true,phase:j.phase||'',started:Number(j.started)>0?Number(j.started)*1000:Date.now()};
      observeVersionCheck(root,j);
      return awaitSettingResult({ok:true,job:'version'},function(progress){observeVersionCheck(root,progress);}).then(function(r){
        finishVersionCheck(root,r);
      },function(err){finishVersionCheck(root,null,err);});
    }
    var finished=Number(j.finished);
    if((j.status==='done'||j.status==='failed')&&finished>0&&Date.now()/1000-finished<=600&&
       (!state.versionCheck||!state.versionCheck.resultConfirmed||!state.versionCheck.jobStarted||state.versionCheck.jobStarted!==Number(j.started))){
      state.versionCheck={running:false,jobStarted:Number(j.started)||0};
      finishVersionCheck(root,versionJobResult(j));
    }
  }).catch(function(){}).then(function(){state.versionResumeStarted=false;});
}

function backgroundRequest(fn){
  var timer;
  var timeout=new Promise(function(resolve,reject){timer=setTimeout(function(){reject(new Error('Время ожидания ответа истекло'));},20000);});
  return Promise.race([Promise.resolve().then(fn),timeout]).then(function(v){clearTimeout(timer);return v;},function(e){clearTimeout(timer);throw e;});
}
function showUpdateResult(root,job,msg){
  var key='dns-manager-update-'+String(job.started||'')+'-'+String(job.finished||'');
  var finished=Number(job.finished||0), age=finished?Date.now()/1000-finished:0;
  try { if(sessionStorage.getItem(key)==='seen')return; } catch(e) {}
  if(age>300){try {sessionStorage.setItem(key,'seen');} catch(e) {} return;}
  globalUpdateNotice(msg,'ok');
  var notice=state.updateNotice;
  window.setTimeout(function(){
    try {sessionStorage.setItem(key,'seen');} catch(e) {}
    if(state.updateNotice===notice){state.updateNotice=null;if(rootAlive(root))renderOverview(root,window.dmState||{});}
  },8000);
}
function refreshAfterPackageUpdate(root,allowReload){
  invalidateRouteCaches();
  function fetch(attempt){
    if(!rootAlive(root)||window.dmCurrentRoot!==root||currentRoute()!=='dashboard')return Promise.resolve({left:true});
    return backgroundRequest(function(){return ensureStatusPromise('dashboard');}).then(function(st){
      if(!rootAlive(root)||window.dmCurrentRoot!==root||currentRoute()!=='dashboard')return {left:true};
      if(allowReload&&!document.hidden&&st.luci_version&&st.luci_version!==dmUiLoadedVersion){
        var key='dm-update-page-'+dmUiLoadedVersion+'-'+st.luci_version;
        var seen=state.updatePageReloadKey===key;
        try{seen=seen||sessionStorage.getItem(key)==='1';}catch(e){}
        if(!seen){
          state.updatePageReloadKey=key;
          try{sessionStorage.setItem(key,'1');}catch(e){}
          window.location.reload();
          return {reloading:true};
        }
        applyStatusToCurrentRoot(st,'dashboard');
        return {outdatedPage:true};
      }
      applyStatusToCurrentRoot(st,'dashboard');
      return {};
    }).catch(function(err){
      if(attempt<2){
        // A completed installer may still be restarting rpcd.
        invalidateRouteCaches();
        return new Promise(function(resolve){window.setTimeout(resolve,1300);}).then(function(){return fetch(attempt+1);});
      }
      return {stale:true};
    });
  }
  return fetch(0);
}

function watchBackground(root,id,reloadAfter){
  if(!rootAlive(root))return;
  var watch=root.__dmBackgroundWatch;
  if(watch&&watch.id===id){if(reloadAfter)watch.reloadAfter=true;return;}
  watch=root.__dmBackgroundWatch={id:id,reloadAfter:!!reloadAfter};
  var errors=0;
  function poll(){
    if(!rootAlive(root)){root.__dmBackgroundWatch=null;return;}
    backgroundRequest(function(){return callJob(id);}).then(function(j){
      if(!rootAlive(root)){root.__dmBackgroundWatch=null;return;}
      if(!j||!j.ok){root.__dmBackgroundWatch=null;if(id==='update'&&state.updatingAll){state.updatingAll=false;globalUpdateNotice('Не удалось получить состояние обновления; проверьте версии перед повтором.','error');renderOverview(root,window.dmState||{});}else if(id==='combined'&&state.jobRunning){state.jobRunning=false;state.currentTest={status:'UNKNOWN',message:'Не удалось получить состояние проверки. Она может продолжаться на роутере.'};renderDoH(root,window.dmState||{});}return;}
      errors=0;var running=String(j.status||'')==='running';
      if(id==='update'){
        var wasUpdating=state.updatingAll;
        var msg=j.name?'Проверяю и при необходимости обновляю: '+j.name+'…':'Обновление выполняется на роутере…';
        if(running){
          state.updatingAll=true;watch.sawRunning=true;
          if(j.name==='LuCI')msg+=' Панель может ненадолго потерять связь.';
          globalUpdateNotice(msg,'info');
          renderOverview(root,window.dmState||{});
        }else{
          var result={};
          try{result=JSON.parse(j.output||'{}')||{};}catch(e){}
          msg=result.message||result.error||(j.result==='ok'?'Обновление завершено.':'Не удалось завершить обновление.');
          if(j.result!=='ok'){
            root.__dmBackgroundWatch=null;state.updatingAll=false;
            globalUpdateNotice(msg,'error');renderOverview(root,window.dmState||{});
            return refresh(root,true);
          }
          // The installer can confirm it replaced LuCI even before status is readable again.
          if(j.result==='ok'&&result.reload===true&&watch.reloadAfter&&window.dmCurrentRoot===root&&!document.hidden){
            invalidateRouteCaches();
            window.location.reload();
            return;
          }
          var fresh=j.finished&&Date.now()/1000-Number(j.finished)<300;
          if(wasUpdating||watch.reloadAfter||watch.sawRunning||(fresh&&result.reload===true)){
            state.updatingAll=true;
            globalUpdateNotice('Обновляю данные о версиях…','info');
            renderOverview(root,window.dmState||{});
            return refreshAfterPackageUpdate(root,true).then(function(readback){
              root.__dmBackgroundWatch=null;state.updatingAll=false;
              if(readback.reloading||readback.left)return;
              if(readback.stale)globalUpdateNotice(msg+' Не удалось подтвердить версии на экране. Нажмите «Проверить актуальность».','error');
              else if(readback.outdatedPage)globalUpdateNotice(msg+' Обновите страницу для загрузки нового интерфейса.','info');
              else if(j.result==='ok')showUpdateResult(root,j,msg);
              else globalUpdateNotice(msg,'error');
              renderOverview(root,window.dmState||{});
            });
          }
          root.__dmBackgroundWatch=null;state.updatingAll=false;
          if(j.result==='ok')showUpdateResult(root,j,msg);
          renderOverview(root,window.dmState||{});
          return;
        }
      }else{
        state.jobRunning=running;state.currentTest={status:running?'RUNNING':(j.result==='ok'?'DONE':'FAILED'),result:j.result||''};
        renderDoH(root,window.dmState||{});
      }
      if(running)window.setTimeout(poll,1500);else{root.__dmBackgroundWatch=null;refresh(root,true);}
    }).catch(function(){
      if(!rootAlive(root)){root.__dmBackgroundWatch=null;return;}
      if(++errors<5){window.setTimeout(poll,1500);return;}
      root.__dmBackgroundWatch=null;
      if(id==='update'){state.updatingAll=false;globalUpdateNotice('Не удалось получить состояние обновления. Оно может продолжаться на роутере.','error');renderOverview(root,window.dmState||{});}
      else{state.jobRunning=false;state.currentTest={status:'UNKNOWN',message:'Не удалось получить состояние проверки. Она может продолжаться на роутере.'};renderDoH(root,window.dmState||{});}
    });
  }poll();
}
function updateEngine(root){
  if(state.updatingEngine||state.updatingAll||state.busy||(state.versionCheck&&state.versionCheck.running))return;
  state.updatingEngine=true;globalUpdateNotice('Обновляю DNS-движок…','info');renderOverview(root,window.dmState||{});
  callHdpUpdate().then(function(r){
    if(!r||!r.ok||!r.job)throw new Error((r&&r.error)||'Не удалось запустить обновление');
    var started=Date.now();
    function poll(){return callJob(r.job).then(function(j){
      if(j&&j.status==='running'&&Date.now()-started<330000)return new Promise(function(resolve){window.setTimeout(resolve,1500);}).then(poll);
      if(j&&(j.status==='done'||j.status==='failed')){
        var result;try{result=JSON.parse(String(j.output||'').split('\n')[0]);}catch(e){result=null;}
        if(j.result!=='ok'||!result||!result.ok)throw new Error(result&&result.error||'Не удалось обновить DNS-движок');
        globalUpdateNotice('Обновляю данные о версиях…','info');renderOverview(root,window.dmState||{});
        return refreshAfterPackageUpdate(root,false).then(function(readback){
          state.updatingEngine=false;
          if(readback.left)return;
          var message=result.updated?'DNS-движок обновлён. DNS отвечает.':'Пакет уже актуален. DNS отвечает.';
          globalUpdateNotice(readback.stale?message+' Не удалось подтвердить версии на экране.':message,readback.stale?'error':'ok');
          renderOverview(root,window.dmState||{});
        });
      }
      throw new Error('Результат пока неизвестен: проверьте состояние позже');
    });}return poll();
  }).catch(function(err){state.updatingEngine=false;globalUpdateNotice(err.message||'Не удалось получить результат обновления.','error');renderOverview(root,window.dmState||{});return refresh(root,true).catch(function(){});});
}
function updateAll(root){
  if(state.updatingAll||state.updatingEngine||state.busy||(state.versionCheck&&state.versionCheck.running))return;
  state.updatingAll=true;state.versionCheck=null;globalUpdateNotice('Запускаю обновление на роутере…','info');renderOverview(root,window.dmState||{});
  return backgroundRequest(callBackgroundUpdate).then(function(r){
    if(r&&r.ok){watchBackground(root,'update',r.resumed!==true);return;}
    state.updatingAll=false;globalUpdateNotice((r&&r.error)||'Не удалось запустить обновление.','error');renderOverview(root,window.dmState||{});
  }).catch(function(){state.updatingAll=false;globalUpdateNotice('Ответ о запуске не получен. Проверяю состояние задачи.','info');watchBackground(root,'update');});
}
function uninstallManager(root){
  if(state.busy||state.jobRunning)return;
  state.busy=true;
  state.uninstall={status:'running',message:'Запускаю удаление…'};
  renderDoH(root,window.dmState||{});
  callUninstall().then(function(r){
    if(!r||!r.ok||!r.status_url)throw new Error((r&&r.error)||'Не удалось запустить удаление.');
    var attempts=0, started=Date.now();
    function show(status,message,output){
      state.uninstall={status:status,message:message,output:output||''};
      if(status==='failed')state.busy=false;
      renderDoH(root,window.dmState||{});
    }
    function poll(){
      if(++attempts>90||Date.now()-started>=180000){
        show('failed','Не удалось получить окончательный результат. Удаление может продолжаться; проверьте главную страницу LuCI.');
        return;
      }
      var controller=typeof AbortController==='function'?new AbortController():null;
      var options={cache:'no-store'};if(controller)options.signal=controller.signal;
      var timer;
      var request=fetch(r.status_url,options).then(function(response){
        if(!response.ok)throw new Error('status unavailable');
        return response.json();
      });
      var timeout=new Promise(function(resolve,reject){timer=window.setTimeout(function(){if(controller)controller.abort();reject(new Error('status timeout'));},10000);});
      Promise.race([request,timeout]).then(function(result){
        window.clearTimeout(timer);
        if(result.status==='done'){
          show('done','Функции отключены, системный DNS восстановлен, файлы менеджера удалены.');
        }else if(result.status==='failed'){
          callUninstallStatus().then(function(detail){
            show('failed','Проверьте сообщение ниже и повторите попытку.',detail&&detail.output);
          }).catch(function(){show('failed','Проверьте состояние DNS Manager в LuCI.');});
        }else{
          callUninstallStatus().then(function(detail){
            show('running',(detail&&detail.phase)||'Подготавливаю удаление…');
          }).catch(function(){
            show('running','Завершаю удаление интерфейса и служебных файлов…');
          }).then(function(){window.setTimeout(poll,2000);});
        }
      }).catch(function(){window.clearTimeout(timer);window.setTimeout(poll,2000);});
    }
    window.setTimeout(poll,1000);
  }).catch(function(err){
    state.busy=false;
    state.uninstall={status:'failed',message:withRpcError('Не удалось запустить удаление.',err)};
    renderDoH(root,window.dmState||{});
  });
}
function engineFailureMessage(j){
  if(j&&j.error)return String(j.error);
  var lines=String(j&&j.output||'').split('\n').map(function(x){return stripAnsi(x).trim();}).filter(function(x){return x&&!/^udhcpc:/.test(x)&&!/^__DONE__/.test(x)&&!/^Ошибка переключения\. Восстанавливаю/.test(x);});
  for(var i=lines.length-1;i>=0;i--){
    if(/^Service still registered or procd unavailable:/.test(lines[i]))return 'Не удалось остановить предыдущий DNS-движок. Повторите переключение; если ошибка повторится, проверьте журнал.';
    if(/^Прежние настройки DNS восстановлены/.test(lines[i])&&i>0)return lines[i-1]+' '+lines[i];
    if(/^(Не удалось|Ошибка|Есть несохранённые|Нет подключения|Другая операция|Ни один|Новый движок|Обычный DNS)/.test(lines[i]))return lines[i];
  }
  return 'Не удалось переключить DNS-движок. Проверьте журнал и работу DNS.';
}
function engineJobNotice(j,ok){
  var manual=ok&&/^Движок выбран для настройки\./.test(String(j.phase||''));
  state.engineNoticeType=manual?'setup':ok?'ok':'error';
  state.engineNotice=manual?String(j.phase):ok?'':engineFailureMessage(j);
}
function watchEngine(root){
  if(state.engineWatching)return;
  state.engineWatching=true;
  var errors=0;
  function poll(){
    callJob('engine').then(function(j){
      errors=0;
      if(j&&j.status==='running'){state.engineNotice=String(j.phase||'Переключение выполняется на роутере…');renderDoH(root,window.dmState||{});window.setTimeout(poll,2000);return;}
      state.engineWatching=false;state.busy=false;
      var ok=j&&j.status==='done'&&j.result==='ok';
      if(ok){state.dpDraft=null;state.dpOpen=false;clearEngineUiState();}
      engineJobNotice(j,ok);
      refresh(root,true);
      if(ok&&String(j.output||'').indexOf('Набор dnsproxy применён')<0)watchNativeCatalog(root);
    }).catch(function(){
      if(++errors<3){window.setTimeout(poll,2000);return;}
      state.engineWatching=false;state.busy=false;state.engineNoticeType='error';
      state.engineNotice='Не удалось получить состояние. Операция может продолжаться на роутере.';
      renderDoH(root,window.dmState||{});
    });
  }
  poll();
}
function resumeEngine(root){
  if(state.engineResumeStarted)return;
  state.engineResumeStarted=true;
  callJob('engine').then(function(j){
    if(!j||!j.ok)return;
    if(j.status==='running'){
      clearEngineUiState();
      state.busy=true;state.engineNoticeType='info';state.engineNotice=String(j.phase||'Переключение выполняется на роутере…');
      renderDoH(root,window.dmState||{});watchEngine(root);
    }else if(j.status==='done'||j.status==='failed'){
      var ok=j.status==='done'&&j.result==='ok';
      engineJobNotice(j,ok);
      renderDoH(root,window.dmState||{});
    }
  }).catch(function(){});
}
function waitDnsHealth(r,longJob,onProgress){
  if(!r||!r.ok||r.job!=='health')return Promise.reject(new Error((r&&r.error)||'Не удалось запустить проверку DNS.'));
  var tries=0,errors=0;
  function retry(){return new Promise(function(resolve){window.setTimeout(resolve,1000);}).then(poll);}
  function poll(){return callJob('health').then(function(j){
    errors=0;
    if(j&&j.status==='running'&&tries++<(longJob?7200:120)){if(onProgress)onProgress(j);return retry();}
    if(!j||(j.status!=='done'&&j.status!=='failed'))throw new Error('Не удалось получить результат проверки DNS.');
    if(onProgress)onProgress(j);
    return {ok:j.status==='done'&&j.result==='ok',output:j.error||j.output,cancelled:j.cancelled==='1'};
  },function(err){if(++errors<3)return retry();throw err;});}
  return poll();
}
function renderDnscryptDiagnostic(root){if(currentRoute()==='slots')renderSlots(root,window.dmState||{});else renderDoH(root,window.dmState||{});}
function dnscryptDiagnosticView(){
  if(state.dnscryptDiagnosticKind==='log')return E('pre',{'class':'dm-log'},state.dnscryptDiagnostic);
  if(state.dnscryptDiagnosticKind==='test'&&!state.dnscryptDiagnosticResult)return null;
  if(state.dnscryptDiagnosticKind!=='test')return E('div',{'class':'dm-inline-msg info'},state.dnscryptDiagnostic);
  var result=state.dnscryptDiagnosticResult;
  if(result==='ok')return null;
  return E('div',{'class':'dm-inline-msg '+(result==='waiting'?'info':'error')},result==='waiting'?'Ожидание подключения к сети.':(state.dnscryptDiagnostic==='Не удалось проверить серверы DNSCrypt.'?state.dnscryptDiagnostic:'Не удалось проверить DNS роутера.'));
}
function dnscryptDiagnostic(root,log){
  if(state.busy)return;
  state.busy=true;state.dnscryptDiagnosticKind=log?'log':'test';state.dnscryptDiagnosticResult='';state.dnscryptDiagnostic=log?'Загружаю журнал…':'Проверяю DNS…';renderDnscryptDiagnostic(root);
  (log?callDnscryptLog():callDnscryptTest().then(waitDnsHealth)).then(function(r){
    state.dnscryptDiagnosticResult=r&&r.ok?(String(r.output||'').trim()==='Ожидание подключения к сети.'?'waiting':'ok'):'error';
    state.dnscryptDiagnostic=String(r&&r.output||(log?'Записей пока нет.':'Нет данных.'));
    if(log&&(!r||!r.ok))state.dnscryptDiagnostic='Не удалось получить журнал.\n'+state.dnscryptDiagnostic;
  }).catch(function(err){state.dnscryptDiagnosticResult='error';state.dnscryptDiagnostic=withRpcError('Не удалось выполнить действие.',err);}).then(function(){state.busy=false;if(log)renderDnscryptDiagnostic(root);else refresh(root,true);});
}
function switchEngine(target,root){
  if(state.busy||state.jobRunning)return;
  var st=window.dmState||{};
  var firstInstall=st.dnscrypt_engine!=='dnsproxy'&&st.dnscrypt_engine!=='dnscrypt-proxy2'&&Number(st.engine_installed)===0&&!displayDnsRows(st).length&&(!st.profile||st.profile==='none');
  var message=firstInstall?'Установить выбранный DNS-движок? DNS роутера будет возвращён к стандартным настройкам OpenWrt. Сохранённые настройки DNS Manager, если они есть, будут сброшены.':'Внимание! Переключение движка полностью сбросит текущие профили, слоты и привязки. Продолжить?';
  function start(mode){
      if(state.busy||state.jobRunning)return;
      clearEngineUiState();
      state.busy=true;state.engineNoticeType='info';state.engineNotice='Запускаю настройку DNS-движка…';
      renderDoH(root,window.dmState||{});
      callSwitchEngine(target,mode,'','','','').then(function(r){
        if(!r||!r.ok||r.job!=='engine')throw new Error((r&&r.error)||'Не удалось запустить переключение.');
        state.engineNotice='Переключение выполняется на роутере…';renderDoH(root,window.dmState||{});watchEngine(root);
      }).catch(function(err){state.busy=false;state.engineNoticeType='error';state.engineNotice=withRpcError('Не удалось запустить переключение.',err);renderDoH(root,window.dmState||{});});
  }
  confirmAction(message,[
    ['DNS-движок',target==='dnscrypt-proxy2'?'DNSCrypt Proxy 2':'HTTPS DNS Proxy'],
    ['Переключить с проверкой','Сначала проверяются серверы и ответы нового движка. Если проверка не пройдёт, прежние настройки будут сохранены.'],
    ['Всё равно переключить','Новый движок будет выбран без запуска. До применения профиля или серверов будет использоваться обычный DNS без шифрования.']
  ],function(){start('verify');},'С проверкой',false,{label:'Всё равно переключить',select:function(){start('setup');}});

}
function resetDnsCore(root,mode){
  if(state.busy)return;
  var disable=mode==='disable', dnscrypt=(window.dmState||{}).dnscrypt_engine==='dnscrypt-proxy2';
  confirmAction(disable?'Отключить защищённый DNS':'Вернуть начальные серверы',[
    ['Действие',disable?(dnscrypt?'Остановить DNSCrypt и вернуть обычный DNS роутера':'Остановить HTTPS DNS Proxy и вернуть обычный DNS роутера'):'Сбросить настройки DNS Manager и вернуть Cloudflare и Google']
  ],function(){
    state.busy=true;
    state.profileNoticeType='info';
    state.pageNotice.profiles=disable?'Отключаю защищённый DNS…':'Восстанавливаю начальные серверы…';
    renderProfiles(root,window.dmState||{});
    callResetDns(disable?'disable':'default').then(awaitSettingResult).then(function(r){
      state.busy=false;
      if(r&&r.ok){
        state.profileNoticeType='ok';
        setAction(true,(disable?'Защищённый DNS отключён.':'Начальные серверы восстановлены.'));
        state.pageNotice.profiles=(disable?'Защищённый DNS отключён.':'Начальные серверы восстановлены.');
      }else{
        state.profileNoticeType='error';
        setAction(false,(r&&r.error)||(disable?'Не удалось отключить защищённый DNS.':'Не удалось восстановить начальные серверы.'));
        state.pageNotice.profiles=(r&&r.error)||(disable?'Не удалось отключить защищённый DNS.':'Не удалось восстановить начальные серверы.');
      }
      refresh(root,true);
    }).catch(function(err){
      state.busy=false;
      state.profileNoticeType='error';
      setAction(false,withRpcError((disable?'Не удалось отключить защищённый DNS.':'Не удалось восстановить начальные серверы.'),err));
      state.pageNotice.profiles=withRpcError((disable?'Не удалось отключить защищённый DNS.':'Не удалось восстановить начальные серверы.'),err);
      refresh(root,true);
    });
  },disable?'Отключить':'Вернуть');
}
function setRegional(enabled,root){
  if(state.busy)return;
  state.busy=true;
  state.regionalNotice='Применяю региональный DNS…';
  state.regionalNoticeType='info';
  renderProfiles(root,window.dmState||{});
  callRegional(enabled).then(function(r){
    if(!r||!r.ok||!r.job)throw new Error((r&&r.error)||'Не удалось запустить изменение.');
    watchRegional(r.job,enabled,root);
  }).catch(function(err){
    state.busy=false;
    state.regionalNoticeType='error';
    state.regionalNotice=withRpcError('Не удалось запустить изменение.',err);
    renderProfiles(root,window.dmState||{});
  });
}
function watchRegional(job,enabled,root){
    var attempts=0,errors=0,started=Date.now();
    function poll(){
      callJob(job).then(function(j){
        errors=0;
        if(j&&j.status==='running'&&++attempts<450&&Date.now()-started<930000){window.setTimeout(poll,2000);return;}
        state.busy=false;
        var ok=j&&j.status==='done'&&j.result==='ok';
        state.regionalNoticeType=ok?'ok':'error';
        state.regionalNotice=ok?'Настройка российских сайтов применена.':
          ((j&&j.status==='running')?'Результат неизвестен: операция может продолжаться. Проверьте состояние перед повтором.':((j&&j.output&&stripAnsi(j.output).split('\n').filter(function(x){return String(x||'').trim();}).pop())||'Не удалось подтвердить изменение регионального DNS.'));
        refresh(root,true);
      }).catch(function(err){
        if(++errors<3&&Date.now()-started<930000){window.setTimeout(poll,2000);return;}
        state.busy=false;
        state.regionalNoticeType='error';
        state.regionalNotice=withRpcError('Результат неизвестен: операция может продолжаться. Проверьте состояние перед повтором.',err);
        renderProfiles(root,window.dmState||{});
      });
    }
    poll();
}
function resumeRegional(root){
  if(state.regionalResumeStarted||!rootAlive(root))return;
  state.regionalResumeStarted=true;
  callJob('regional').then(function(j){
    if(!j||!j.ok||j.status!=='running'||state.busy)return;
    state.busy=true;
    state.regionalNotice='Применяю региональный DNS…';
    state.regionalNoticeType='info';
    renderProfiles(root,window.dmState||{});
    watchRegional('regional',Number(j.enabled),root);
  }).catch(function(){});
}
function applyProfile(name,root,confirmed){
  if(state.busy)return;
  var st=window.dmState||{};

  var currentId=activeProfileId(st),current=currentId?profileName(currentId):activeProfileLabel(st),next=profileName(name);
  var repeat=currentId===name;
  if(name==='auto')state.pendingProfile='';
  function startProfile(){
    state.busy=true;
    state.profileProgress={p:null,label:'Подготавливаю профиль…',detail:''};
    state.profileOutput='';
    state.pageNotice.profiles='';
    renderProfiles(root,window.dmState||{});
    callProfile(st.dnscrypt_engine==='dnscrypt-proxy2'?dnscryptGoal(name,st):name).then(function(r){
      if(r&&r.ok&&r.job){
        pollJob(root,r.job,{mode:'profile',profile:name});
        return;
      }
      state.busy=false;
      if(r&&r.ok){
        state.profileProgress={p:100,label:'Профиль применён.',detail:''};
        state.pageNotice.profiles='';
      }else{
        state.profileNoticeType='error';
        setAction(false,(r&&r.error)||'Профиль не удалось запустить.');
        state.pageNotice.profiles=(r&&r.error)||'Профиль не удалось запустить.';
      }
      refresh(root,true);
    }).catch(function(err){
      state.busy=false;
      state.profileProgress=null;
      state.profileNoticeType='error';
      setAction(false,withRpcError('Не удалось запустить применение профиля.',err));
      state.pageNotice.profiles=withRpcError('Не удалось запустить применение профиля.',err);
      refresh(root,true);
    });
  }
  if(confirmed)startProfile();
  else confirmAction(repeat?'Повторно применить профиль':'Подтвердить изменение профиля',[['Сейчас',current],[repeat?'Профиль':'Новый профиль',next]],startProfile);
}
function awaitSettingResult(reply){
  function recordCompletion(j){
    if(!j||!j.name||!j.finished||typeof state==='undefined')return;
    var seen=state.seenFeedbackJobs||(state.seenFeedbackJobs=Object.create(null));
    seen[reply.job+':'+j.name+':'+j.started+':'+j.finished]=true;
    var keys=Object.keys(seen);if(keys.length>24)delete seen[keys[0]];
  }
  var onProgress=arguments[1];
  if(!reply||!reply.ok||!reply.job)return Promise.resolve(reply);
  var attempts=0,errors=0,started=Date.now();
  return new Promise(function(resolve,reject){
    function poll(){
      callJob(reply.job).then(function(j){
        errors=0;
        if(typeof onProgress==='function')onProgress(j);
        if(j&&j.status==='running'&&attempts++<200&&Date.now()-started<330000){window.setTimeout(poll,attempts<=4?500:1500);return;}
        if(j&&(j.status==='done'||j.status==='failed')){
          recordCompletion(j);
          var result;
          try{result=JSON.parse(String(j.output||'').trim());}catch(e){result=null;}
          if(j.status==='done'&&j.result==='ok'&&result&&result.ok){resolve(result);return;}
          resolve({ok:false,error:(result&&result.error)||String(j.output||'').trim()||'Не удалось подтвердить результат настройки.'});
          return;
        }
        reject(new Error('Результат неизвестен: операция может продолжаться. Проверьте состояние перед повтором.'));
      }).catch(function(err){if(++errors<3&&Date.now()-started<330000){window.setTimeout(poll,1500);return;}reject(new Error('Результат неизвестен: операция может продолжаться. Проверьте состояние перед повтором.'));});
    }
    poll();
  });
}
function setSetting(name,en,root){
  if(state.busy)return;
  clearSettingFeedback();
  state.busy=true;state.busySetting=name;state.busySettingValue=en;
  setSettingFeedback(name,'Применяю настройку…','info');
  if(state.activeTab==='network')renderNetwork(root,window.dmState||{});
  else if(state.activeTab==='doh')renderDoH(root,window.dmState||{});
  else if(state.activeTab==='catalog')renderCatalog(root);
  callSetting(name,en).then(awaitSettingResult).then(function(r){
    state.busy=false;state.busySetting='';state.busySettingValue=null;
    if(r&&r.ok){
      if(window.dmState){
        if(name==='dc_log_upgrade')window.dmState.dc_query_log_format='ltsv';
        else if(name==='dc_journal'){window.dmState.hdp_query_log=String(en);window.dmState.dc_query_log=String(en);}
        else window.dmState[name]=String(en);
      }
      setSettingFeedback(name,name==='dc_log_upgrade'?'Формат журнала обновлён. Карта отметит новые ответы из кэша.':
        'Настройка «'+settingName(name)+'»: '+(name==='dc_cache_size'||name==='dc_cache_ttl'?'сохранена.':(en?'включена.':'выключена.')),'ok');
    }else{
      setSettingFeedback(name,'Настройка «'+settingName(name)+'»: '+((r&&r.error)||'не удалось изменить.'),'error');
    }
    if(state.activeTab==='network'&&name.indexOf('dc_')===0)renderNetwork(root,window.dmState||{});
    refresh(root,true);
  }).catch(function(err){
    state.busy=false;state.busySetting='';state.busySettingValue=null;
    setSettingFeedback(name,'Настройка «'+settingName(name)+'»: '+withRpcError('не удалось изменить.',err),'error');
    refresh(root,true);
  });
}
function setForceMode(mode,root){
  if(state.busy)return;
  var en=mode==='auto'?1:0;
  state.busy=true;
  state.busySetting='force';state.busySettingValue=en;
  state.dohNoticeType='info';state.pageNotice.doh='Изменение перехвата DNS…';
  renderDoH(root,window.dmState||{});
  callSetting('force',en).then(awaitSettingResult).then(function(r){
    state.busy=false;state.busySetting='';state.busySettingValue=null;
    if(r&&r.ok){
      window.dmState=window.dmState||{};
      [
        'force','force_external','force_owner','force_manager','force_both',
        'force_source','force_targets','force_state','force_status',
        'force_notrack','force_update','force_family','force_ports','force_src',
        'force_canary_icloud','force_canary_mozilla','force_procd_trigger_wan6',
        'force_heartbeat_domain','force_heartbeat_sleep','force_heartbeat_wait',
        'force_user','force_group','force_listen','force_consistent',
        'force_owner_label','zapret_running','steer_dns_active'
      ].forEach(function(k){if(Object.prototype.hasOwnProperty.call(r,k))window.dmState[k]=r[k];});
      var external=r.force_owner==='external'||yes(r.force_external);
      var known=r.force_owner==='steer'||r.force_status==='steer'||r.force_status==='manager';
      state.dohNoticeType=external||(en&&!known)?'warn':'ok';
      state.pageNotice.doh=forceSettingNotice(en,r);
      renderDoH(root,window.dmState);
    }else{
      state.dohNoticeType='error';state.pageNotice.doh=(r&&r.error)||'Не удалось изменить перехват DNS.';
      renderDoH(root,window.dmState||{});
    }
  }).catch(function(err){
    state.busy=false;state.busySetting='';state.busySettingValue=null;
    state.dohNoticeType='error';state.pageNotice.doh=withRpcError('Не удалось изменить перехват DNS.',err);
    renderDoH(root,window.dmState||{});
  });
}
function skipSeenFeedbackJob(job,j){
  if(!j||!j.name||!j.finished)return false;
  var seen=state.seenFeedbackJobs||(state.seenFeedbackJobs=Object.create(null));
  var key=job+':'+j.name+':'+j.started+':'+j.finished;
  if(seen[key])return true;
  seen[key]=true;
  var keys=Object.keys(seen);if(keys.length>24)delete seen[keys[0]];
  return false;
}
function recentCompletedJob(j){
  var finished=Number(j&&j.finished),age=Date.now()/1000-finished;
  return !!finished&&age>=-5&&age<=300&&(j.status==='done'||j.status==='failed');
}
function resumedMutationResult(j){
  var result;
  try{result=JSON.parse(String(j.output||'').trim());}catch(e){result=null;}
  if(j.status==='done'&&j.result==='ok'&&result&&result.ok)return result;
  return {ok:false,error:(result&&result.error)||j.error||String(j.output||'').trim().slice(0,320)||'Не удалось подтвердить результат.'};
}
function resumeSetting(root){
  if(root.__dmSettingResume||!rootAlive(root))return;
  root.__dmSettingResume=true;
  var route=currentRoute();
  return callJob('setting').then(function(j){
    if(!rootAlive(root)||currentRoute()!==route||!j||!j.ok||state.busy||state.jobRunning)return;
    var name=String(j.name||''), running=j.status==='running';
    if(['force','encrypted_dns','browser_dns','watchdog','watchdog_autoreplace','dnsmasq_perf','hdp_query_log','dc_cache','dc_cache_size','dc_cache_ttl','dc_force_tcp','dc_block_ipv6','dc_block_unqualified','dc_block_undelegated','dc_query_log','dc_journal','dc_log_upgrade'].indexOf(name)<0)return;
    if(!running&&(!recentCompletedJob(j)||skipSeenFeedbackJob('setting',j)))return;
    function feedback(message,type){
      if(route==='doh'&&name==='force'){state.pageNotice.doh=message;state.dohNoticeType=type;}
      else setSettingFeedback(name,message,type);
    }
    function finish(r){
      feedback(r&&r.ok?'Настройка применена.':((r&&r.error)||'Не удалось подтвердить результат настройки.'),r&&r.ok?'ok':'error');
    }
    if(!running){finish(resumedMutationResult(j));render(root,window.dmState||{});return;}
    state.busy=true;state.busySetting=name;state.busySettingValue=j.enabled;
    feedback(name==='force'?'Изменение перехвата DNS…':'Применяю настройку…','info');
    render(root,window.dmState||{});
    return awaitSettingResult({ok:true,job:'setting'}).then(finish,function(err){
      feedback(withRpcError('Не удалось получить результат настройки.',err),'error');
    }).then(function(){
      state.busy=false;state.busySetting='';state.busySettingValue=null;
      return refresh(root,true);
    });
  }).catch(function(){root.__dmSettingResume=false;});
}
function resumeAction(root){
  if(root.__dmActionResume||!rootAlive(root))return;
  root.__dmActionResume=true;
  var route=currentRoute();
  return callJob('action').then(function(j){
    if(!rootAlive(root)||currentRoute()!==route||!j||!j.ok||state.busy||state.jobRunning)return;
    var name=String(j.name||''), running=j.status==='running';
    var applies=(name==='set_slot'&&(route==='slots'||route==='catalog'||route==='doh'))||
      ((name==='set_slot_domains'||name==='set_slot_order')&&route==='slots')||(name==='set_device_dns'&&route==='devices')||
      (name==='set_ntp'&&route==='time')||((name==='set_cache'||name==='set_watchdog_setting'||name==='set_watchdog_settings')&&route==='network')||((name==='add_custom_dns'||name==='delete_custom_dns'||name==='set_test_age')&&route==='catalog')||((name==='reset_dns'||name==='set_bootstrap'||name==='set_dns_query_mode')&&route==='doh');
    if(!applies||(!running&&(!recentCompletedJob(j)||skipSeenFeedbackJob('action',j))))return;
    var noticeKey=route==='devices'?'devices':route==='doh'?((name==='set_slot'||name==='set_dns_query_mode')?'doh':'profiles'):route;
    var feedbackKey={set_cache:'dns_cache',set_watchdog_setting:'watchdog_batch',set_watchdog_settings:'watchdog_batch',set_test_age:'testages'}[name];
    function feedback(message,type){
      if(name==='set_bootstrap'){
        state.bootstrapNotice={type:type,text:message};
        if(type==='ok')state.bootstrapDraft=null;
      }else if(feedbackKey){
        if(name==='set_cache'&&type==='ok')state.cacheDraft=null;
        setSettingFeedback(feedbackKey,message,type);
      }else state.pageNotice[noticeKey]=route==='catalog'?{type:type,text:message}:message;
      if(route==='doh')state.profileNoticeType=type;
      if(route==='time'){state.timeNoticeType=type;state.timeNoticePreset='';}
      if(route==='devices')state.deviceResumeType=type;
      if(route==='slots')state.slotsNoticeType=type;
      if(route==='doh'&&noticeKey==='doh')state.dohNoticeType=type;
    }
    function finish(r){
      feedback(r&&r.ok?'Операция выполнена.':((r&&r.error)||'Не удалось подтвердить результат.'),r&&r.ok?'ok':'error');
    }
    if(!running){finish(resumedMutationResult(j));render(root,window.dmState||{});return;}
    state.busy=true;state.busySetting=name==='set_bootstrap'?'bootstrap':feedbackKey||'';
    feedback(name==='set_bootstrap'?'Применяю bootstrap DNS…':'Операция выполняется…','info');
    render(root,window.dmState||{});
    return awaitSettingResult({ok:true,job:'action'}).then(finish,function(err){
      feedback(withRpcError('Не удалось получить результат операции.',err),'error');
    }).then(function(){
      state.busy=false;state.busySetting='';
      return refresh(root,true);
    });
  }).catch(function(){root.__dmActionResume=false;});
}
function resumeCatalogTest(root){
  if(!rootAlive(root)||root.__dmCatalogResumed||state.jobRunning)return;
  root.__dmCatalogResumed=true;
  backgroundRequest(function(){return callJob('test_page');}).then(function(j){
    if(!rootAlive(root)||!j||!j.ok||state.jobRunning)return;
    if(j.status==='running'){
      state.jobRunning=true;state.fullTest={status:'RUNNING',origin:'catalog'};
      state.pageNotice.catalog='';
      renderCatalog(root);pollJob(root,'test_page',{mode:'all',origin:'catalog'});
    }else if(j.status==='done'||j.status==='failed'){
      var ok=j.status==='done'&&j.result==='ok';
      state.catalogCancelled=j.cancelled==='1';state.fullTest={status:ok?'DONE':'FAILED',result:j.result||'fail',origin:'catalog',finished:Number(j.finished||0)*1000};
      state.catalogProgress={done:Number(j.progress_done||0),total:Number(j.progress_total||0),ok:Number(j.progress_ok||0),fail:Number(j.progress_fail||0),detail:ok?'':'Полная проверка DNS завершилась с ошибкой.'};
      state.pageNotice.catalog='';
      renderCatalog(root);
    }
  }).catch(function(){root.__dmCatalogResumed=false;});
}
function testAll(root,origin){
  if(state.jobRunning||state.busy)return;
  var from=origin||state.activeTab||'overview';
  state.jobRunning=true;
  if(from==='catalog'){clearCatalogStop();state.catalogStarting=true;state.catalogSingleResult=null;}
  state.catalogCollecting=from==='catalog';
  state.fullTest={status:'RUNNING',origin:from,started:Date.now()};
  if(from==='catalog'){
    state.catalogProgress={
      done:0,
      total:0,
      ok:0,
      fail:0,
      detail:'Подготавливаю серверы выбранных фильтров…'
    };
  }
  if(from==='catalog')state.pageNotice.catalog='';
  if(from==='catalog')renderCatalog(root);else renderOverview(root,window.dmState||{});
  state.catalogCancelled=false;
  function failedToStart(message){
    state.fullTest={status:'FAILED',result:'fail',origin:from,finished:Date.now(),message:message};
    state.jobRunning=false;
    state.catalogStarting=false;
    state.catalogCollecting=false;
    if(from==='catalog'){
      clearCatalogStop();
      state.catalogProgress.detail=message;
    }
    // A failed start must be reported even if the status RPC is also slow.
    // After leaving the page, the current overview can show the same recent result.
    if(!window.dmCurrentRoot||root===window.dmCurrentRoot){
      if(from==='catalog')renderCatalog(root);else renderOverview(root,window.dmState||{});
    }
  }
  (from==='catalog'?catalogFilteredIds().then(function(ids){return backgroundRequest(function(){return callTestPage(ids);});}):callTestAll()).then(function(r){
    if(from==='catalog')state.catalogStarting=false;
    var id=r&&r.job, jobId=typeof id==='string'?id:(id&&id.id)||'';
    if(r&&r.ok&&jobId)pollJob(root,id,{mode:'all',origin:from});
    else if(r&&r.ok)failedToStart('Проверка DNS не вернула номер задачи. Проверьте состояние перед повтором.');
    else failedToStart((r&&r.error)||'Не удалось запустить проверку DNS.');
  }).catch(function(err){
    failedToStart(withRpcError('Не удалось запустить проверку DNS.',err));
  });
}

function catalogSingleOutcome(id,j){
  j=j||{};
  // A committed probe can report result=fail for an actual DNS timeout.
  // A failed job without a committed probe is not evidence against the DNS.
  var measured=String(j.status||'').toUpperCase()==='DONE'&&j.dns_id===id&&
    typeof j.dns_status==='string'&&j.dns_status!==''&&j.dns_status!=='TEST_NO_RESULT'&&!/^INTERNAL_/.test(j.dns_status);
  return {id:id,measured:measured,unknown:!!j.unknown,status:j.dns_status,ping:j.ping,
    error:String(j.error||'').trim().slice(0,240)};
}
function catalogSingleBadge(result,previous){
  if(result.measured)return stateBadge(result.status,result.ping);
  var label=result.unknown?'Результат проверки пока неизвестен':'Проверка не завершена';
  return E('div',{'role':'status'},[
    badge('dm-warn',label),
    previous.status?E('div',{'class':'dm-mini'},['Прошлый замер: ',stateBadge(previous.status,previous.ping)]):null,
    result.error?E('div',{'class':'dm-mini'},result.error):null
  ]);
}
function finishCatalogSingle(root,id,j){
  var result=catalogSingleOutcome(id,j);
  delete state.checking[id];
  state.jobRunning=false;
  state.catalogSingleResult=result;
  var current=function(){return rootAlive(root)&&window.dmCurrentRoot===root&&currentRoute()==='catalog';};
  if(!current())return;
  renderCatalog(root); // The result is already available in the job reply.
  if(!result.measured)return;
  var category=catalogCategory(),offset=state.offset,limit=state.limit;
  callCatalog(category,offset,limit,0).then(function(cd){
    if(!cd||cd.ok===false||!current()||state.catalogSingleResult!==result||
       category!==catalogCategory()||offset!==state.offset||limit!==state.limit||state.catalogLoading)return;
    if(Number.isInteger(cd.offset)&&cd.offset>=0)state.offset=cd.offset;window.dmCatalog=cd;renderCatalog(root);
  }).catch(function(){ /* Keep the measured result visible if refresh fails. */ });
}
function testOne(id,root,origin,done){
  if(state.jobRunning||state.busy||!id)return;
  state.lastJob=null;state.jobRunning=true;
  if(origin==='catalog')state.catalogSingleResult=null;
  state.checking[id]={status:'RUNNING',ping:'',started:Date.now()};
  render(root,window.dmState||{});
  callTestOne(id).then(function(r){
    if(r&&r.ok){
      var onDone=done?function(ns){
        // The modal picker callback replaces only the modal. Re-render the page
        // first so controls disabled by jobRunning are enabled without F5.
        render(root,ns||window.dmState||{});
        done(ns||window.dmState||{});
      }:undefined;
      pollJob(root,r.job,{mode:'one',dns_id:id,origin:origin||''},onDone);
    }else{
      delete state.checking[id];
      state.jobRunning=false;
      var msg=(r&&r.error)||'Не удалось запустить проверку DNS.';
      setAction(false,msg);
      if(origin==='catalog')state.pageNotice.catalog=msg;else state.pageNotice.slots=msg;
      refresh(root,true);
      if(done)done(window.dmState||{});
    }
  }).catch(function(err){
    delete state.checking[id];
    state.jobRunning=false;
    var msg=withRpcError('Не удалось запустить проверку DNS.',err);
    setAction(false,msg);
    if(origin==='catalog')state.pageNotice.catalog=msg;else state.pageNotice.slots=msg;
    refresh(root,true);
    if(done)done(window.dmState||{});
  });
}
function testCurrent(root){
  if(state.jobRunning||state.busy)return;
  var targets=displayDnsRows(window.dmState||{}).filter(function(d){return d&&((d.slot&&d.id)||(!d.slot&&d.url&&d.port));});
  state.pageNotice.doh='';
  state.currentTest={status:'RUNNING'};
  if(!targets.length){
    state.busy=true;renderDoH(root,window.dmState||{});
    return callSystemDnsTest().then(waitDnsHealth).then(function(r){
      var output=String(r&&r.output||'').trim();
      state.currentTest=r&&r.ok?{status:'DONE',result:'ok',message:output==='Ожидание подключения к сети.'?output:''}:
        {status:'FAILED',message:output||'Не удалось проверить системный DNS.'};
    }).catch(function(err){state.currentTest={status:'FAILED',message:withRpcError('Не удалось проверить системный DNS.',err)};})
      .then(function(){state.busy=false;renderDoH(root,window.dmState||{});});
  }
  state.jobRunning=true;renderDoH(root,window.dmState||{});
  return backgroundRequest(callCombinedTest).then(function(r){
    if(r&&r.ok){watchBackground(root,'combined');return;}
    state.jobRunning=false;state.currentTest={status:'FAILED',message:(r&&r.error)||'Не удалось запустить проверку.'};renderDoH(root,window.dmState||{});
  }).catch(function(){watchBackground(root,'combined');});
}
function pollJob(root,job,meta,done){
  var catalogOne=meta&&meta.mode==='one'&&meta.origin==='catalog'&&!done;
  var jobId=(typeof job==='string')?job:(job&&job.id)||'';
  if(!jobId){
    state.jobRunning=false;
    var noJob='Фоновая задача DNS Manager не вернула идентификатор.';
    if(catalogOne){finishCatalogSingle(root,meta.dns_id,{status:'failed',error:noJob});return;}
    setAction(false,noJob);
    if(meta&&meta.mode==='profile'){state.busy=false;state.profileProgress=null;state.profileNoticeType='error';state.pageNotice.profiles=noJob;}
    if(meta&&meta.mode==='one'&&meta.dns_id)delete state.checking[meta.dns_id];
    if(meta&&meta.mode==='all')state.fullTest={status:'FAILED',result:'fail',origin:meta.origin||''};
    if(done)done(window.dmState||{},{status:'failed',result:'fail'});
    else render(root,window.dmState||{});
    return;
  }
  var ticks=0, errors=0;
  var maxTicks=(meta&&meta.mode==='profile')?900:((meta&&meta.mode==='all')?1600:180);
  var maxErrors=(meta&&meta.mode==='profile')?30:8;
  function profileFinish(j){
    if(!meta||meta.mode!=='profile')return;
    var label=profileName(meta.profile||'');
    var ok=String(j&&j.status||'').toUpperCase()==='DONE' && String(j&&j.result||'')==='ok';
    state.busy=false;
    if(ok){
      state.profileProgress=null;
      state.profileNoticeType='ok';
      setAction(true,'Профиль: «'+label+'».');
      state.pageNotice.profiles='Профиль «'+label+'» применён.';
    }else{
      state.profileNoticeType='error';
      var out=stripAnsi(j&&j.output||'').trim().split('\n').filter(function(x){return String(x||'').trim();});
      var detail=out.length?String(out[out.length-1]).trim():'';
      if(detail.length>360)detail=detail.slice(0,357)+'…';
      var msg=j&&j.unknown?'Не удалось получить результат применения профиля «'+label+'». Операция может продолжаться; проверьте состояние перед повтором.':'Профиль «'+label+'» не удалось применить.';
      if(detail)msg+=' '+detail;
      state.profileProgress=null;
      setAction(false,msg);
      state.pageNotice.profiles=msg;
    }
  }
  function finish(j){
    if(catalogOne){finishCatalogSingle(root,meta.dns_id,j);return;}
    if(meta&&meta.mode==='all'&&meta.origin==='catalog')clearCatalogStop();
    if(meta&&meta.mode==='profile'){
      profileFinish(j);
    }
    (meta&&((['profile','server','current','system'].indexOf(meta.mode)!==-1&&currentRoute()==='doh')||(meta.mode==='server'&&currentRoute()==='slots'))?callDohStatus():callStatus(statusDetail())).then(function(ns){
      ns=ns||{};if((!window.dmCurrentRoot||window.dmCurrentRoot===root)&&(!root.__dmRoute||currentRoute()===root.__dmRoute))window.dmState=ns;
      if(meta&&meta.mode==='one'&&meta.dns_id)delete state.checking[meta.dns_id];
      if(meta&&meta.mode==='current')state.checking={};
      state.jobRunning=false;
      if(done)done(ns,j);
      else{
        if(meta&&meta.mode==='all'){
          state.catalogCancelled=j.cancelled==='1';
          var allOk=String(j.status||'').toUpperCase()==='DONE'&&j.result==='ok';
          state.fullTest={status:allOk?'DONE':'FAILED',result:j.result||'fail',finished:Date.now(),origin:meta.origin||''};
          if(meta.origin==='catalog'){
            if(!state.catalogProgress)state.catalogProgress={done:0,total:0,ok:0,fail:0,detail:''};
            if(j.progress_done!==''&&j.progress_done!=null)state.catalogProgress.done=Number(j.progress_done);
            if(j.progress_total!==''&&j.progress_total!=null)state.catalogProgress.total=Number(j.progress_total);
            if(j.progress_ok!==''&&j.progress_ok!=null)state.catalogProgress.ok=Number(j.progress_ok);
            if(j.progress_fail!==''&&j.progress_fail!=null)state.catalogProgress.fail=Number(j.progress_fail);
            state.catalogProgress.detail=allOk?'':((j.output&&stripAnsi(j.output).split('\n').filter(function(x){return String(x||'').trim();}).pop())||'Полная проверка DNS завершилась с ошибкой.');
            state.pageNotice.catalog='';
            window.dmCatalog=null;
            state.catalogLoaded=false;
          }
        }
        if(meta&&meta.mode==='current')state.currentTest={status:String(j.status||'').toUpperCase()==='DONE'?'DONE':'FAILED',result:j.result||'fail',finished:Date.now()};
        if(meta&&meta.mode==='system'){var systemOk=String(j.status||'').toUpperCase()==='DONE'&&j.result==='ok';state.currentSystemTest={status:systemOk?'DONE':'FAILED',result:j.result||'fail',finished:Date.now()};state.pageNotice.doh=systemOk?'Проверка системных DNS завершена.':'Проверка системных DNS завершена с ошибками.';}
        render(root,ns);
        if(meta&&meta.mode==='all'&&meta.origin==='catalog'&&state.activeTab==='catalog'){
          loadCatalog(root);
        }
      }
    }).catch(function(err){
      if(meta&&meta.mode==='profile'){
        state.busy=false;
        state.profileProgress=null;
        state.profileNoticeType='error';
        setAction(false,'Применение профиля завершилось, но состояние роутера не удалось обновить.');
        state.pageNotice.profiles='Применение профиля завершилось, но состояние роутера не удалось обновить.';
      }
      if(meta&&meta.mode==='one'&&meta.dns_id)delete state.checking[meta.dns_id];
      var jobErr=rpcErrorText(err);
      if(jobErr){
        if(meta.origin==='doh')state.pageNotice.doh='Проверка DNS не выполнена: '+jobErr;
      }
      if(meta&&meta.mode==='current')state.checking={};
      state.jobRunning=false;
      if(meta&&meta.mode==='all'&&!done){
        var allOk=String(j&&j.status||'').toUpperCase()==='DONE'&&j.result==='ok';
        state.fullTest={status:allOk?'DONE':'FAILED',result:j.result||'fail',finished:Date.now(),origin:meta.origin||''};
        if(meta.origin==='catalog'){
          if(!state.catalogProgress)state.catalogProgress={done:0,total:0,ok:0,fail:0,detail:''};
          ['done','total','ok','fail'].forEach(function(k){var v=j['progress_'+k];if(v!==''&&v!=null)state.catalogProgress[k]=Number(v);});
          state.catalogProgress.detail=allOk?'': 'Проверка завершилась с ошибкой.';
          state.pageNotice.catalog=allOk?'Проверка завершена, но состояние роутера не удалось обновить.':'';
          window.dmCatalog=null;state.catalogLoaded=false;
        }
        render(root,window.dmState||{});
        if(meta.origin==='catalog'&&state.activeTab==='catalog')loadCatalog(root);
        return;
      }
      if(done)done(window.dmState||{},meta&&meta.mode==='server'?Object.assign({},j,{status_error:true}):{status:'failed',result:'fail'});
      else{if(meta&&meta.mode==='all')state.fullTest={status:'FAILED',result:'fail'};if(meta&&meta.mode==='current')state.currentTest={status:'FAILED',result:'fail'};render(root,window.dmState||{});}
    });
  }
  function poll(){
    callJob(jobId).then(function(j){
      j=j||{};
      if(j.ok===false)throw new Error(j.error||'RPC задачи недоступен');
      errors=0;
      if(meta&&meta.mode==='profile'){
        state.profileOutput=stripAnsi(j.output||'');
        profileProgressUpdate(j);
        paintProfileProgress(root);
      }
      if(meta&&meta.mode==='all'&&meta.origin==='catalog'){
        var pout=stripAnsi(j.output||'');
        var lines=pout.split('\n').filter(function(x){return String(x||'').trim();});
        var lastProgress='';
        var pd=0,pt=0,po=0,pf=0;
        for(var pi=lines.length-1;pi>=0;pi--){
          var pl=String(lines[pi]||'').trim();
          if(pl.indexOf('Промежуточный результат:')>=0){
            lastProgress=pl;
            var pm=pl.match(/Промежуточный результат:\s*проверено\s+(\d+)\s+из\s+(\d+)\s*\|\s*работают\s+(\d+)\s*\|\s*ошибки\s+(\d+)/i);
            if(pm){pd=Number(pm[1]||0);pt=Number(pm[2]||0);po=Number(pm[3]||0);pf=Number(pm[4]||0);}
            break;
          }
        }
        state.catalogProgress={
          done:pd||Number(j.progress_done||0),
          total:pt||Number(j.progress_total||0),
          ok:po||Number(j.progress_ok||0),
          fail:pf||Number(j.progress_fail||0),
          detail:''
        };
        if(String(j.status||'running').toUpperCase()==='RUNNING')paintCatalogProgress(root,state.catalogProgress);
      }
      var s=String(j.status||'running').toUpperCase();
      if(s==='RUNNING'){
        var startedTs=Number(j.started||0);
        var maxSeconds=(meta&&meta.mode==='profile')?900:((meta&&meta.mode==='all')?1800:((meta&&meta.mode==='one')?60:300));
        if(startedTs>0&&Math.floor(Date.now()/1000)-startedTs>=maxSeconds){
          finish({status:'FAILED',result:'fail',unknown:true,started:j.started,output:'Операция может продолжаться на роутере. Проверьте состояние перед повтором.'});
          return;
        }
      }
      if(s==='DONE'||s==='FAILED'){finish(j);return;}
      if(ticks++>maxTicks){finish({status:'FAILED',result:'fail',unknown:true,output:'Превышено время ожидания фоновой задачи; её результат неизвестен.'});return;}
      setTimeout(poll,ticks<=4?500:1200);
    }).catch(function(){
      if(++errors>maxErrors){finish({status:'FAILED',result:'fail',unknown:true,output:'RPC задачи недоступен; её результат неизвестен.'});return;}
      setTimeout(poll,1200);
    });
  }
  poll();
}

// Recover the most recent operation when a page is opened again.
function showRecentJob(root){
  var labels={profile:'Применение профиля',regional:'Региональный DNS',action:'Изменение настроек',setting:'Изменение настройки',engine:'Смена DNS-движка',update:'Обновление',version:'Проверка версий',test_all:'Проверка каталога DNS',test_current:'Проверка выбранных DNS',test_one:'Проверка DNS',test_system:'Проверка системных DNS'};
  function read(id){return callJob(id).catch(function(){return null;});}
  function display(j){
    if(!rootAlive(root)||!j)return;
    var running=j.status==='running',ok=j.status==='done'&&j.result==='ok';
    var key='dns-manager-job-'+j.job+'-'+j.started;
    var age=Date.now()/1000-Number(j.finished||0);
    if(!running&&(age<0||age>300))return;
    try{if(!running&&window.sessionStorage.getItem(key))return;}catch(e){}
    var text=(labels[j.job]||'Операция')+': '+(running?'выполняется…':ok?'выполнено':'ошибка');
    if(!running&&!ok){
      var detail=String(j.error||'');
      if(!detail){try{detail=String(JSON.parse(String(j.output||'')).error||'');}catch(e){}}
      if(detail)text+=' — '+detail;
    }
    var old=root.querySelector('.dm-job-recovery');if(old)old.remove();
    var box=E('div',{'class':'dm-job-recovery'},[badge(running?'dm-warn':ok?'dm-ok':'dm-bad',text)]);
    var content=root.querySelector('.dm-content')||root;
    content.insertBefore(box,content.firstChild||null);
    if(running){
      window.setTimeout(function(){read(j.job).then(display);},1000);
    }else{
      try{window.sessionStorage.setItem(key,'1');}catch(e){}
      window.setTimeout(function(){if(box.parentNode)box.remove();},8000);
    }
  }
  read('recent').then(function(j){if(j&&j.ok)display(j);});
}

function resumeRunningProfile(root){
  if(root.__dmProfileResume||!rootAlive(root))return;
  root.__dmProfileResume=true;
  var route=currentRoute();
  return callJob('profile').then(function(j){
    if(!rootAlive(root)||currentRoute()!==route||!j||state.busy||state.jobRunning)return;
    var status=String(j.status||'').toLowerCase(), p=String(j.profile||'');
    var pool=/(^|:)pool:/.test(p);
    if(route==='slots'){
      if(!pool||(window.dmState||{}).dnscrypt_engine!=='dnscrypt-proxy2')return;
      function finish(ns,job){
        state.busy=false;
        var ok=job&&job.status==='done'&&job.result==='ok';
        state.dnscryptDiagnosticKind='action';
        state.dnscryptDiagnostic=ok?'Набор DNS применён.':
          'Не удалось подтвердить применение набора. '+stripAnsi(String(job&&(job.error||job.output)||''));
        if(rootAlive(root))renderSlots(root,ns||window.dmState||{});
      }
      if(status!=='running'){
        if(recentCompletedJob(j))finish(window.dmState||{},j);
        return;
      }
      state.busy=true;state.jobRunning=true;
      state.dnscryptDiagnosticKind='action';state.dnscryptDiagnostic='Набор DNS уже применяется…';
      renderSlots(root,window.dmState||{});
      pollJob(root,'profile',{mode:'server',origin:'slots'},finish);
      return;
    }
    if(status!=='running')return;
    state.busy=true;state.jobRunning=true;state.lastJob='profile';
    state.profileProgress={p:5,label:'Профиль уже применяется…',detail:'Связь с задачей восстановлена. Продолжаю отслеживание.'};
    setAction(true,p?'Профиль «'+profileName(p)+'» уже применяется. Связь восстановлена.':'Применение профиля уже выполняется. Связь восстановлена.','running');
    renderProfiles(root,window.dmState||{});
    pollJob(root,'profile',{mode:'profile',profile:p});
  }).catch(function(){root.__dmProfileResume=false;});
}
function removeLegacyCbiActions(){
  var nodes=document.querySelectorAll('.cbi-page-actions');
  Array.prototype.forEach.call(nodes,function(n){
    if(n.closest && n.closest('.dm-wrap'))return;
    var t=String(n.textContent||'').replace(/\s+/g,' ').trim();
    if(/(Применить|Сохранить|Сброс|Save & Apply|Save|Reset)/i.test(t))n.remove();
  });
}

function catalogSelectorFor(engine,category,protocol,country,sort){
  return 'grouped:'+(sort&&sort!=='default'?'sort-'+sort+':':'')+(engine==='dnscrypt-proxy2'||engine==='dnsproxy'?protocol+':':'')+(country&&country!=='all'?'country-'+country+':':'')+category;
}
function catalogCategory(){
  return catalogSelectorFor((window.dmState||{}).dnscrypt_engine,state.category,state.catalogProtocol,state.catalogCountry,state.catalogSort);
}
function catalogSortControl(root){
  var disabled=!!state.catalogLoading||catalogFilterCheckActive();
  var attrs={'id':'dm-catalog-sort','class':'cbi-input-select','change':function(ev){
    var value=ev.target.value;
    if(state.catalogLoading||catalogFilterCheckActive()||state.catalogSort===value||!['default','ping','health','up'].includes(value))return;
    clearCatalogCheckResult();state.catalogSort=value;state.offset=0;state.catalogOpenGroups={};loadCatalog(root,'#dm-catalog-sort');
  }};
  if(disabled)attrs.disabled=true;
  return E('div',{'class':'dm-catalog-country'},[
    E('label',{'for':'dm-catalog-sort'},'Сортировка'),
    E('select',attrs,[['default','По провайдерам'],['ping','По задержке'],['health','По доступности'],['up','Только отвечающие']].map(function(pair){
      var option={'value':pair[0]};if(pair[0]===(state.catalogSort||'default'))option.selected='selected';
      return E('option',option,pair[1]);
    }))
  ]);
}
function catalogCountryControls(root,data){
  var labels={all:'Все страны',any:'Страна не указана',global:'По всему миру',asia:'Азия',eu:'Европа',ru:'Россия',us:'США',bg:'Болгария',br:'Бразилия',cl:'Чили',dk:'Дания',ee:'Эстония',ge:'Грузия',ie:'Ирландия',gr:'Греция',hk:'Гонконг',is:'Исландия',kr:'Южная Корея',la:'Лаос',lt:'Литва',lv:'Латвия',mu:'Маврикий',mx:'Мексика',my:'Малайзия',ng:'Нигерия',nz:'Новая Зеландия',pk:'Пакистан',sk:'Словакия',tr:'Турция',tw:'Тайвань',ua:'Украина',vn:'Вьетнам',za:'ЮАР',bd:'Бангладеш',in:'Индия',al:'Албания',gb:'Великобритания',uk:'Великобритания',by:'Беларусь',cn:'Китай',id:'Индонезия',de:'Германия',fr:'Франция',nl:'Нидерланды',ca:'Канада',au:'Австралия',at:'Австрия',be:'Бельгия',ch:'Швейцария',cz:'Чехия',es:'Испания',fi:'Финляндия',hu:'Венгрия',it:'Италия',jp:'Япония',md:'Молдова',no:'Норвегия',pl:'Польша',pt:'Португалия',ro:'Румыния',rs:'Сербия',se:'Швеция',sg:'Сингапур'};
  var codes=(Array.isArray(data.regions)?data.regions:[]).filter(function(code,i,all){return code!=='ru'&&code!=='all'&&/^[a-z]{2,6}$/.test(code)&&all.indexOf(code)===i;});
  var selected=state.catalogCountry||'all';
  if(selected!=='all'&&codes.indexOf(selected)<0)codes.push(selected);
  codes.sort(function(a,b){return (labels[a]||a).localeCompare(labels[b]||b,'ru');});
  var attrs={'id':'dm-catalog-country','class':'cbi-input-select','change':function(ev){
    var code=ev.target.value;
    if(state.catalogLoading||catalogFilterCheckActive()||code===selected||(code!=='all'&&codes.indexOf(code)<0))return;
    clearCatalogCheckResult();state.catalogCountry=code;state.offset=0;state.catalogOpenGroups={};loadCatalog(root,'#dm-catalog-country');
  }};
  if(state.catalogLoading||catalogFilterCheckActive())attrs.disabled=true;
  var options=['all'].concat(codes).map(function(code){
    var item={'value':code};if(code===selected)item.selected='selected';
    return E('option',item,labels[code]||code.toUpperCase());
  });
  return E('div',{'class':'dm-catalog-country'},[
    E('label',{'for':'dm-catalog-country'},'Страна сервера'),
    E('select',attrs,options)
  ]);
}
function loadCatalog(root,focusSelector){
  if(state.catalogLoading)return Promise.resolve();
  if(!state.busy&&state.pageNotice&&state.pageNotice.catalog&&state.pageNotice.catalog.type)state.pageNotice.catalog='';
  var original=focusSelector&&root.querySelector(focusSelector);
  var hadFocus=original&&document.activeElement===original;
  function restoreFocus(){
    if(!hadFocus||!rootAlive(root)||window.dmCurrentRoot!==root||currentRoute()!=='catalog')return;
    var active=document.activeElement;
    if(active&&active!==document.body&&active!==document.documentElement&&active!==original)return;
    var target=root.querySelector(focusSelector)||root.querySelector('#dm-page-title h1');
    if(target&&!target.disabled){if(target.tagName==='H1')target.tabIndex=-1;target.focus({preventScroll:true});}
  }
  state.catalogLoading=true;renderCatalog(root);
  return callCatalog(catalogCategory(),state.offset,state.limit,0).then(function(d){
    if(!d||d.ok===false)throw new Error((d&&d.error)||'Каталог DNS недоступен.');
    if(state.catalogLoadFailed)state.pageNotice.catalog='';state.catalogLoadFailed=false;
    state.catalogLoading=false;state.catalogLoaded=true;state.catalogCacheSelector=catalogCategory();if(Number.isInteger(d.offset)&&d.offset>=0)state.offset=d.offset;window.dmCatalog=d||{};renderCatalog(root,true);restoreFocus();
  }).catch(function(err){
    state.catalogLoading=false;state.catalogLoaded=false;state.catalogLoadFailed=true;window.dmCatalog=null;state.pageNotice.catalog=withRpcError('Не удалось загрузить каталог DNS.',err);renderCatalog(root);restoreFocus();
  });
}
function showLog(root,fromAuto){
  if(state.logLoading){
    if(!fromAuto){state.logQueuedRoot=root;renderLog(root);}
    return Promise.resolve();
  }
  var wanted=journalLogView(), search=wanted==='events'?'':state.querySearch||'', grouped=state.queryGroup!==false;
  state.logLoading=true;state.pageNotice.log='';
  function current(){return rootAlive(root)&&window.dmCurrentRoot===root&&currentRoute()==='log';}
  if(!fromAuto)renderLog(root);
  return Promise.resolve().then(function(){return callLog(160,search,grouped?'1':'0',wanted);}).then(function(r){
    if(!r||r.ok===false)throw new Error((r&&r.error)||'Журнал недоступен.');
    if(current()&&wanted===journalLogView()&&(wanted==='events'||search===(state.querySearch||'')))
      journalAcceptLog(r,search,grouped,wanted);
  }).catch(function(err){
    if(current()&&wanted===journalLogView()&&(wanted==='events'||search===(state.querySearch||'')))
      state.pageNotice.log=withRpcError('Не удалось загрузить журнал.',err);
  }).finally(function(){
    var queued=state.logQueuedRoot;
    state.logQueuedRoot=null;state.logLoading=false;
    if(queued&&rootAlive(queued)&&window.dmCurrentRoot===queued&&currentRoute()==='log')return showLog(queued,false);
    if(current())renderLog(root,fromAuto);
  });
}

var logAutoTimer=null;
function toggleLogAuto(root){
  if(logAutoTimer){clearInterval(logAutoTimer);logAutoTimer=null;state.logAuto=false;}
  else{
    state.logAuto=true;
    logAutoTimer=setInterval(function(){
      if(!rootAlive(root)||window.dmCurrentRoot!==root||currentRoute()!=='log'){clearInterval(logAutoTimer);logAutoTimer=null;state.logAuto=false;return;}
      if(document.hidden||state.logLoading||(root.contains(document.activeElement)&&/^(INPUT|TEXTAREA)$/.test(document.activeElement.tagName)))return;
      showLog(root,true);
    },5000);
  }
  renderLog(root);
}

var autoStatusTimer=null;
var uptimeTimer=null;
var fullStatusTimer=null;
var dashboardPollTimer=null, dashboardVisibility=null;
function stopAutoStatus(){
  if(logAutoTimer){clearInterval(logAutoTimer);logAutoTimer=null;}
  state.logAuto=false;
  if(autoStatusTimer){clearInterval(autoStatusTimer);autoStatusTimer=null;}
  if(uptimeTimer){clearInterval(uptimeTimer);uptimeTimer=null;}
  if(fullStatusTimer){clearInterval(fullStatusTimer);fullStatusTimer=null;}
  if(dashboardPollTimer){clearInterval(dashboardPollTimer);dashboardPollTimer=null;}
  if(dashboardVisibility){document.removeEventListener('visibilitychange',dashboardVisibility);dashboardVisibility=null;}
}
function syncLocalUptime(root,sec){
  var n=Number(sec);
  if(!isFinite(n)||n<0)return;
  state.runtimeUptimeBase=Math.floor(n);
  state.runtimeUptimeAt=Date.now();
  var node=root&&root.querySelector?root.querySelector('#dm-runtime-uptime'):null;
  if(node)node.textContent=uptime(state.runtimeUptimeBase);
}
function tickLocalUptime(root){
  if(!rootAlive(root)||!state.runtimeUptimeAt)return;
  var elapsed=Math.max(0,Math.floor((Date.now()-state.runtimeUptimeAt)/1000));
  var value=state.runtimeUptimeBase+elapsed;
  var node=root.querySelector('#dm-runtime-uptime');
  if(node)node.textContent=uptime(value);
}
function applyRuntime(root,rt){
  if(!rt||rt.ok!==true)rt={};
  state.runtimeSampled=true;
  var cl=systemReading(rt.cpu_load), total=systemReading(rt.memory_total_kb), avail=systemReading(rt.memory_available_kb);
  var up=systemReading(rt.uptime);
  state.runtimeCpuLoad=cl===null?null:Math.min(100,cl);
  state.runtimeMemoryTotal=total;
  state.runtimeMemoryAvailable=avail;
  if(up!==null&&up>0)syncLocalUptime(root,up);
  else{
    state.runtimeUptimeAt=null;
    var node=root.querySelector('#dm-runtime-uptime');
    if(node)node.textContent='—';
  }
}
function pollSystem(root){
  if(!rootAlive(root)||document.hidden||currentRoute()!=='dashboard'||state.systemPollBusy)return Promise.resolve();
  state.systemPollBusy=true;
  var panel=root.querySelector('.dm-dns-flow[data-dm-flow-enabled="0"]');
  return callRuntime(panel?1:0).catch(function(){return null;}).then(function(rt){
    if(!rootAlive(root)||document.hidden||currentRoute()!=='dashboard')return;
    applyRuntime(root,rt);
    if(panel)applyDnsFlowOverview(root,panel,rt);
    renderSystemCard(root);
  }).catch(function(){}).then(function(){
    state.systemPollBusy=false;
  });
}
function pollConnectivity(root){
  if(!rootAlive(root)||document.hidden||currentRoute()!=='dashboard'||state.internetPollBusy)return Promise.resolve();
  var now=Date.now();
  if(state.internetProbeStarted!=null&&now>=state.internetProbeStarted&&now-state.internetProbeStarted<5000)return Promise.resolve();
  state.internetPollBusy=true;
  state.internetProbeStarted=now;
  renderInternetStatus(root);
  return callConnectivity().then(function(result){
    state.internetCheck=result&&result.ok?result:{error:true};
  },function(){state.internetCheck={error:true};}).then(function(){
    state.internetPollBusy=false;
    if(rootAlive(root)&&currentRoute()==='dashboard')renderInternetStatus(root);
  });
}
function startAutoStatus(root){
  stopAutoStatus();
  var tick=0;
  var watchdogPollBusy=false;
  var lastSample=null;
  function sampleDashboard(){
    if(document.hidden)return;
    var now=Date.now();
    if(lastSample!==null&&now>=lastSample&&now-lastSample<4500)return;
    lastSample=now;
    pollSystem(root);pollDnsFlow(root);
  }
  if(currentRoute()==='dashboard'){sampleDashboard();pollConnectivity(root);}
  dashboardVisibility=function(){
    if(!rootAlive(root)||document.hidden||currentRoute()!=='dashboard')return;
    sampleDashboard();
    pollConnectivity(root);
  };
  document.addEventListener('visibilitychange',dashboardVisibility);
  dashboardPollTimer=setInterval(function(){
    if(!rootAlive(root)){
      stopAutoStatus();
      return;
    }
    var route=currentRoute();
    if(document.hidden||(route!=='dashboard'&&route!=='doh'))return;
    tick++;
    if(route==='dashboard')tickLocalUptime(root);
    if(route==='dashboard')sampleDashboard();
    if(route==='dashboard')pollConnectivity(root);
    if(tick%30===0&&!watchdogPollBusy){
      watchdogPollBusy=true;
      callNetworkStatus(0).then(function(st){
        if(!rootAlive(root)||currentRoute()!==route||!st||!st.ok)return;
        var combined=Object.assign({},window.dmState||{},st);
        renderHeader(root,combined);
        root.querySelectorAll('[data-dm-dnscrypt-check]').forEach(function(el){el.innerHTML='';el.appendChild(dnscryptAutoCheckBadge(combined));});
        root.querySelectorAll('.dm-watchdog-slot-result').forEach(function(el){
          var result=watchdogSlotResult(st,el.getAttribute('data-dns-slot'),el.getAttribute('data-dns-id'));
          el.innerHTML='';
          if(result)el.appendChild(result);
        });
      }).catch(function(){}).then(function(){watchdogPollBusy=false;});
    }
  },1000);
}
function startPageBackgroundTasks(root,route){
  if(!rootAlive(root)||window.dmCurrentRoot!==root||currentRoute()!==route||root.__dmBackgroundStarted)return;
  root.__dmBackgroundStarted=true;
  if(route==='dashboard'||route==='doh')startAutoStatus(root);
  showRecentJob(root);
  if(route==='dashboard'||route==='doh'||route==='catalog')watchNativeCatalog(root);
  if(route==='dashboard'){watchBackground(root,'update');resumeVersionCheck(root);}
  if(route==='doh')watchBackground(root,'combined');
  if(route==='catalog'){
    if((window.dmState||{}).dnscrypt_engine==='dnscrypt-proxy2')resumeDnscryptCatalogLatency(root);
    else resumeCatalogTest(root);
  }
  if(route==='doh'||route==='slots')resumeRunningProfile(root);
  if(!state.regionalResumeStarted&&route==='doh')resumeRegional(root);
  if(route==='doh'||route==='network')resumeSetting(root);
  resumeAction(root);
}
function brandMotionStyle(){
  // Every route starts at the same clock phase, even after a hard navigation.
  var period=9000;
  return '--dm-brand-period:'+period+'ms;--dm-brand-delay:'+(-(Date.now()%period))+'ms';
}
function setupPageNavigation(root){
  var history=window.history, historyKey='dmPageEntry';
  var positions=window.dmPageScroll||(window.dmPageScroll=new Map());
  function newEntry(){return String(Date.now())+'-'+String(window.dmPageEntrySequence=(window.dmPageEntrySequence||0)+1);}
  var entry=history.state&&history.state[historyKey];
  if(!entry){
    entry=newEntry();
    var currentState=Object.assign({},history.state);currentState[historyKey]=entry;
    history.replaceState(currentState,'');
  }
  if('scrollRestoration' in history)history.scrollRestoration='manual';
  function navigate(url,addHistory,keyboard){
    var match=String(url.pathname||'').match(/\/admin\/services\/dns-manager\/(dashboard|doh|slots|devices|network|time|catalog|log)$/);
    if(!match||!rootAlive(root)||state.busy||state.jobRunning||state.updatingAll||state.updatingEngine||state.managerUpdating||state.hdpUpdating||state.catalogLoading||state.logLoading||state.lanDevicesLoading)return false;
    if(addHistory&&url.pathname===window.location.pathname)return true;
    function swap(){
      if(addHistory&&url.pathname===window.location.pathname)return;
      positions.delete(entry);
      positions.set(entry,window.scrollY||0);
      if(positions.size>64)positions.delete(positions.keys().next().value);
      if(addHistory){
        var nextState={};nextState[historyKey]=newEntry();
        history.pushState(nextState,'',url.pathname+url.search+url.hash);
      }
      var destination=history.state&&history.state[historyKey];
      var targetY=!addHistory&&positions.get(destination)||0;
      var next;
      try{
        window.dmSoftSwitch=true;
        next=managerView.prototype.render(cachedRouteStatus(match[1])||{__dmLoading:true});
        ['.dm-design-nav','.dm-mobile-nav'].forEach(function(selector){
          var oldNav=root.querySelector(selector),newNav=next.querySelector(selector);
          if(!oldNav||!newNav)return;
          oldNav.querySelectorAll('a[href*="/dns-manager/"]').forEach(function(link){
            var active=String(link.getAttribute('href')||'').split('?')[0]===url.pathname;
            link.classList.toggle('active',active);
            if(active)link.setAttribute('aria-current','page');else link.removeAttribute('aria-current');
          });
          var more=oldNav.querySelector('details');if(more)more.open=false;
          // Reparenting the old sidebar can reset its CSS animations. Keep the
          // navigation nodes, but use the new mark already set to the current phase.
          var oldBrand=oldNav.querySelector('.dm-design-brand-mark'),newBrand=newNav.querySelector('.dm-design-brand-mark');
          if(oldBrand&&newBrand)oldBrand.replaceWith(newBrand);
          newNav.replaceWith(oldNav);
        });
        root.replaceWith(next);
        if(keyboard){
          var heading=next.querySelector('#dm-page-title h1')||next.querySelector('.dm-overview-heading');
          if(heading){heading.tabIndex=-1;heading.focus({preventScroll:true});}
        }
        window.scrollTo(0,targetY);
        if(targetY&&(window.scrollY||0)<targetY)next.__dmDeferredScroll={target:targetY,at:window.scrollY||0};
        return true;
      }catch(err){window.location.assign(url.href);return true;}
      finally{window.dmSoftSwitch=false;}
    }
    // No whole-page snapshots or geometry interpolation; keep navigation immediate.
    swap();
    return true;
  }
  root.addEventListener('click',function(ev){
    if(ev.defaultPrevented||ev.button!==0||ev.metaKey||ev.ctrlKey||ev.shiftKey||ev.altKey)return;
    var link=ev.target&&ev.target.closest&&ev.target.closest('a[href]');
    if(!link||link.target||link.hasAttribute('download'))return;
    var url=new URL(link.href,window.location.href);
    if(url.origin===window.location.origin&&navigate(url,true,ev.detail===0))ev.preventDefault();
  });
  if(window.dmPagePopstate)window.removeEventListener('popstate',window.dmPagePopstate);
  window.dmPagePopstate=function(){if(!navigate(new URL(window.location.href),false))window.location.reload();};
  window.addEventListener('popstate',window.dmPagePopstate);
}
function animateRouteEntry(root){
  root.classList.add('dm-route-fade');
  window.setTimeout(function(){root.classList.remove('dm-route-fade');},dmRouteMotionMs+65);
}
var managerView=baseclass.extend({
  load:function(){
    var route=currentRoute(),cached=cachedRouteStatus(route);
    return Promise.resolve(cached||{__dmLoading:true});
  },
  render:function(st){
    var root=E('div',{'class':'dm-wrap'});
    var route=currentRoute();
    root.__dmRoute=route;
    root.__dmSoftRoute=!!window.dmSoftSwitch;
    var cached=!!(st&&st.__dmCachedRoute===route);
    state.statusFromCache=cached&&!st.__dmCacheFresh;
    state.statusRefreshAfterRender=cached;
    state.statusError='';
    if(st&&st.__dmCachedRoute){delete st.__dmCachedRoute;delete st.__dmCacheFresh;}
    root.addEventListener('click',function(ev){if(state.statusFromCache&&!ev.target.closest('.dm-design-nav, .dm-mobile-nav, #dm-header [data-dm-status-retry]')){ev.preventDefault();ev.stopPropagation();}},true);
    root.addEventListener('keydown',function(ev){if(state.statusFromCache&&!ev.target.closest('.dm-design-nav, .dm-mobile-nav, #dm-header [data-dm-status-retry]')&&(ev.key==='Enter'||ev.key===' '||/^(INPUT|TEXTAREA|SELECT)$/.test(String(ev.target&&ev.target.tagName||'')))){ev.preventDefault();ev.stopPropagation();}},true);
    root.addEventListener('beforeinput',function(ev){if(state.statusFromCache){ev.preventDefault();ev.stopPropagation();}},true);
    var ids={
      dashboard:['dm-header','dm-overview'],
      doh:['dm-header','dm-doh','dm-profiles','dm-uninstall'],
      slots:['dm-header','dm-slots'],
      devices:['dm-header','dm-devices'],
      network:['dm-header','dm-network'],
      time:['dm-header','dm-time'],
      catalog:['dm-header','dm-catalog'],
      log:['dm-header','dm-log']
    }[route]||['dm-header','dm-overview'];
    {
      root.classList.add('dm-dashboard');
      var navItems=[['dashboard','◫','Обзор'],['doh','◇','Защищённый DNS'],['slots','▤','DNS-серверы'],['devices','▣','Устройства'],['network','◎','Сеть'],['time','◷','Время'],['catalog','⌕','Каталог DNS'],['log','≡','Журнал']];
      root.appendChild(E('aside',{'class':'dm-design-nav','aria-label':'Разделы DNS Manager'},[
        E('div',{'class':'dm-design-brand'},[
          E('span',{'class':'dm-design-brand-mark','aria-hidden':'true','style':brandMotionStyle()},[
            E('i',{'class':'dm-brand-orbit'}),E('i',{'class':'dm-brand-hub'}),
            E('i',{'class':'dm-brand-ray dm-brand-ray-a'}),E('i',{'class':'dm-brand-ray dm-brand-ray-b'}),E('i',{'class':'dm-brand-ray dm-brand-ray-c'})
          ]),
          E('span',{'class':'dm-design-brand-label'},['DNS Manager',E('small',{},'OPENWRT / LUCI'),
            E('a',{'class':'dm-design-brand-author','href':'https://github.com/PoTuStoronu222','target':'_blank','rel':'noopener noreferrer'},'PoTuStoronu222')
          ])
        ]),
        E('div',{'class':'dm-design-label'},'Управление'),
        E('nav',{'class':'dm-design-links'},navItems.map(function(item){return E('a',{'class':'dm-design-link'+(item[0]===route?' active':''),'href':L.url('admin/services/dns-manager/'+item[0]),'aria-current':item[0]===route?'page':null},[E('span',{'class':'dm-design-icon','aria-hidden':'true'},item[1]),E('span',{},item[2])]);})),
        E('div',{'class':'dm-design-caption'},[E('a',{'href':L.url('admin/status/overview')},'← Вернуться в LuCI')])
      ]));
    }
    var mobileItems=navItems.filter(function(item){return ['dashboard','slots','devices','network'].indexOf(item[0])!==-1;});
    var moreItems=navItems.filter(function(item){return ['doh','time','catalog','log'].indexOf(item[0])!==-1;});
    function mobileLink(item){return E('a',{'class':'dm-mobile-link'+(item[0]===route?' active':''),'href':L.url('admin/services/dns-manager/'+item[0]),'aria-current':item[0]===route?'page':null},[E('span',{'class':'dm-mobile-icon','aria-hidden':'true'},item[1]),E('span',{},item[2])]);}
    root.appendChild(E('nav',{'class':'dm-mobile-nav','aria-label':'Разделы DNS Manager'},mobileItems.map(mobileLink).concat([E('details',{'class':'dm-mobile-more'},[E('summary',{},[E('span',{'class':'dm-mobile-icon','aria-hidden':'true'},'⋯'),E('span',{},'Ещё')]),E('div',{'class':'dm-mobile-menu'},moreItems.map(mobileLink).concat([E('a',{'class':'dm-mobile-link','href':L.url('admin/status/overview')},'← Вернуться в LuCI')]))])])));
    var pageInfo={doh:['Защищённый DNS','Настройки движка и профилей DNS.'],slots:['DNS-серверы','Выбор и настройка DNS-серверов.'],devices:['Устройства','DNS для устройств вашей сети.'],network:['Сеть','Проверка DNS, журнал и сетевые настройки.'],time:['Время','Серверы точного времени роутера.'],catalog:['Каталог DNS','Выбор и проверка DNS-серверов.'],log:['Журнал','DNS-запросы, события и ошибки.']}[route];
    var content=E('div',{'class':'dm-content'});
    ids.forEach(function(id){content.appendChild(E('section',{'id':id}));if(id==='dm-header'&&pageInfo)content.appendChild(E('section',{'id':'dm-page-title'},[E('h1',{},pageInfo[0]),E('p',{},pageInfo[1])]));});
    root.appendChild(content);
    dmWatchTheme();injectStyle(root);window.dmState=st||{};state.activeTab=route;window.dmCurrentRoot=root;
    setupPageNavigation(root);
    // Cold navigation reveals the real content after the reply, not the loading line.
    if(root.__dmSoftRoute){
      root.classList.add('dm-enter');
      if(!st||!st.__dmLoading)animateRouteEntry(root);
    }
    if(st&&st.__dmLoading){
      renderHeader(root,cachedHeaderStatus(),route==='dashboard'?'Последняя проверка DNS: —':'Загружаю данные…');
      if(route==='dashboard'){root.__dmOverviewStartup=true;renderOverviewLoading(root);}
      var loading=E('div',{'id':'dm-initial-loading','hidden':route==='dashboard'?'':null},route==='dashboard'?[]:[E('div',{'class':'dm-loading-card','role':'status'},sectionLoadingLabel(route)),sectionLoadTrack()]);
      (root.querySelector('#'+ids[1])||root).appendChild(loading);
      scheduleBackgroundStatus(root,true);
    }else render(root,st||{});
    removeLegacyCbiActions();if(window.setTimeout)window.setTimeout(removeLegacyCbiActions,0);
    stopAutoStatus();
    if(state.statusRefreshAfterRender){
      state.statusRefreshAfterRender=false;
      scheduleBackgroundStatus(root);
    }else if(!st||!st.__dmLoading){
      window.setTimeout(function(){startPageBackgroundTasks(root,route);},0);
    }
    return root;
  },
  remove:function(){if(dmThemeWatch)dmThemeWatch.stop();stopAutoStatus();if(window.dmPagePopstate){window.removeEventListener('popstate',window.dmPagePopstate);window.dmPagePopstate=null;}}
});
return managerView;
EOF_COMMON
    chmod 0644 "$COMMON_STAGE"
    mv -f "$COMMON_STAGE" "$COMMON_FILE" || {
        rm -f "$COMMON_STAGE" 2>/dev/null || true
        err "Не удалось заменить общий модуль DNS Manager LuCI."
        return 1
    }

    rm -f "$VIEW_DIR/overview.js" 2>/dev/null || true
    for _page in dashboard doh slots devices network time catalog log; do
        _page_stage="/tmp/dns-manager-luci-${_page}.$$"
        rm -f "$_page_stage" 2>/dev/null || true
        cat > "${_page_stage}" <<'EOF_PAGE'
'use strict';
'require view';
'require dns-manager.common as DM';
// DNS Manager LuCI version: 3.30.193
return view.extend({
  load: DM.load,
  render: DM.render,
  remove: DM.remove
});
EOF_PAGE
        [ -s "$_page_stage" ] || {
            rm -f "$_page_stage" 2>/dev/null || true
            err "Не удалось создать страницу DNS Manager LuCI: ${_page}."
            return 1
        }
        chmod 0644 "$_page_stage"
        mv -f "$_page_stage" "$VIEW_DIR/${_page}.js" || {
            rm -f "$_page_stage" 2>/dev/null || true
            err "Не удалось заменить страницу DNS Manager LuCI: ${_page}."
            return 1
        }
    done
    publish_versioned_assets || return 1
    chmod 0644 "$MENU_FILE" "$ACL_FILE"

    # The current native LuCI page is a JavaScript view and no longer uses
    # the former dns_manager Lua controller. Remove only that DNS Manager-owned
    # controller so an old CBI/redirect route cannot shadow the native view.
    if [ -f /usr/lib/lua/luci/controller/dns_manager.lua ] && grep -q 'module("luci.controller.dns_manager"' /usr/lib/lua/luci/controller/dns_manager.lua 2>/dev/null; then
        rm -f /usr/lib/lua/luci/controller/dns_manager.lua
    fi
    rm -rf /tmp/luci-* /tmp/luci-indexcache* /tmp/luci-modulecache* 2>/dev/null || true

    {
        printf 'installed=1\nversion=%s\ninstalled_at=%s\nsource=%s\n' "$VERSION" "$(date +%s 2>/dev/null || printf 0)" "$COMPANION_URL"
    } > "${BACKUP_DIR}/version" 2>/dev/null || true
    chmod 600 "${BACKUP_DIR}/version" 2>/dev/null || true
    {
        printf 'installed=1\nversion=%s\ninstalled_at=%s\nsource=%s\n' "$VERSION" "$(date +%s 2>/dev/null || printf 0)" "$COMPANION_URL"
    } > "${STATE_FILE}.tmp.$$" 2>/dev/null || true
    [ -s "${STATE_FILE}.tmp.$$" ] && chmod 600 "${STATE_FILE}.tmp.$$" 2>/dev/null || true
    [ -s "${STATE_FILE}.tmp.$$" ] && mv "${STATE_FILE}.tmp.$$" "$STATE_FILE" 2>/dev/null || rm -f "${STATE_FILE}.tmp.$$" 2>/dev/null || true
    dns_manager_finish_rpc_install "$previous_rpc_contract" /etc/init.d/rpcd || return 1
    say "DNS Manager LuCI $VERSION обновлён/установлен."
    say "Меню: LuCI → Службы → DNS Manager"
}

uninstall_files() {
    # Refuse to remove a similarly named include if it is not exactly ours.
    if uci -q get firewall.dns_manager_device_dns >/dev/null 2>&1; then
        if [ "$(uci -q get firewall.dns_manager_device_dns 2>/dev/null || true)" != include ] ||
           [ "$(uci -q get firewall.dns_manager_device_dns.type 2>/dev/null || true)" != nftables ] ||
           [ "$(uci -q get firewall.dns_manager_device_dns.path 2>/dev/null || true)" != /etc/dns-manager/device-dns/redirects.nft ] ||
           [ "$(uci -q get firewall.dns_manager_device_dns.position 2>/dev/null || true)" != chain-pre ] ||
           { [ "$(uci -q get firewall.dns_manager_device_dns.chain 2>/dev/null || true)" != dstnat ] &&
             [ "$(uci -q get firewall.dns_manager_device_dns.chain 2>/dev/null || true)" != dstnat_lan ]; }; then
            err "Найден чужой firewall include с именем dns_manager_device_dns; ничего не удалено."
            return 1
        fi
        uci -q delete firewall.dns_manager_device_dns || return 1
        uci commit firewall || return 1
    fi
    if [ -x /etc/init.d/dns-manager-device-dns ]; then
        /etc/init.d/dns-manager-device-dns stop >/dev/null 2>&1 || true
        /etc/init.d/dns-manager-device-dns disable >/dev/null 2>&1 || true
    fi
    if [ -f /etc/hotplug.d/iface/95-dns-manager-regional ] && grep -Fqx '# DNS_MANAGER_REGIONAL_HOOK=1' /etc/hotplug.d/iface/95-dns-manager-regional; then
        rm -f /etc/hotplug.d/iface/95-dns-manager-regional || return 1
    fi
    if [ -f /etc/init.d/dns-manager-regional ] && grep -Fqx '# DNS_MANAGER_REGIONAL_SERVICE=1' /etc/init.d/dns-manager-regional; then
        /etc/init.d/dns-manager-regional stop >/dev/null 2>&1 || true
        /etc/init.d/dns-manager-regional disable >/dev/null 2>&1 || true
        rm -f /etc/init.d/dns-manager-regional /usr/lib/dns-manager-luci/regional-watch.sh || return 1
    fi
    rm -f /etc/nftables.d/90-dns-manager-device-dns.nft /etc/nftables.d/90-dns-manager-device-dns.nft.tmp.* 2>/dev/null || true
    rm -f /etc/init.d/dns-manager-device-dns /etc/dns-manager/config/device-dns.conf /etc/dns-manager/config/device-dns-default.conf /etc/dns-manager/device-dns/redirects.nft /etc/dns-manager/device-dns/redirects.nft.tmp.* 2>/dev/null || true
    rm -rf /etc/dns-manager/device-dns 2>/dev/null || true
    /etc/init.d/firewall reload >/dev/null 2>&1 || return 1
    rm -f "$RPC_PLUGIN" "$BACKEND_FILE" "$ACL_FILE" "$MENU_FILE" "$VIEW_FILE" 2>/dev/null || true
    rm -rf "$VIEW_DIR" "$RESOURCE_DIR" "$RUNTIME_DIR" "$BACKUP_DIR" /usr/share/ucode/luci/template/dns-manager 2>/dev/null || true
    rm -f "$STATE_FILE" 2>/dev/null || true
    # the former dns_manager Lua controller. Remove only that DNS Manager-owned
    # controller so an old CBI/redirect route cannot shadow the native view.
    if [ -f /usr/lib/lua/luci/controller/dns_manager.lua ] && grep -q 'module("luci.controller.dns_manager"' /usr/lib/lua/luci/controller/dns_manager.lua 2>/dev/null; then
        rm -f /usr/lib/lua/luci/controller/dns_manager.lua
    fi
    rm -rf /tmp/luci-* /tmp/luci-indexcache* /tmp/luci-modulecache* 2>/dev/null || true
    [ -x /etc/init.d/rpcd ] && /etc/init.d/rpcd reload >/dev/null 2>&1 || true
    say "DNS Manager LuCI удалён. Основной /usr/bin/dns-manager не изменён."
}

case "${1:-install}" in
    install|bootstrap)
        full_install
        ;;
    update)
        select_direct_update_source
        install_files
        ;;
    remove|uninstall)
        uninstall_files
        ;;
    version)
        say "$VERSION"
        ;;
    *)
        err "Использование: $0 [install|update|remove|version]"
        exit 2
        ;;
esac
