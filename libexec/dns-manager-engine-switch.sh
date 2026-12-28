#!/bin/sh
# Background engine switch. This script is intended to run under procd.
# The existing DNS Manager mutation lock serializes changes with profile jobs.
set -e
target=${1:-}
mode=${2:-verify}
case "$mode" in install) [ "$target" = dnsproxy ] || exit 2;; verify|setup) ;; *) exit 2;; esac
case "$target" in dnsproxy) [ "$mode" != setup ] || exit 2;; https-dns-proxy|dnscrypt-proxy2) ;; *) exit 2;; esac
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
switch_manager_tmp=''
switch_new_init=''
switch_reason='Не удалось завершить настройку DNS-движка.'
switch_outcome=''
switch_log() {
    logger -t dns-manager -- "$1" 2>/dev/null || true
}
switch_pending_check() {
    for config_package in firewall https-dns-proxy dhcp dns-manager; do
        if ! pending=$(uci -q changes "$config_package" 2>/dev/null); then
            [ ! -e "/etc/config/$config_package" ] && continue
            switch_reason="Не удалось проверить правки UCI: $config_package"
            return 1
        fi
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
    # Device profiles use the active upstream's procd instances and ports.
    for service in https-dns-proxy dnscrypt-proxy dns-manager-dnscrypt dns-manager-dnsproxy \
        dns-manager-device-dns dns-watchdog dns-manager-watchdog dns-manager-regional; do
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
            dp_ready 15353 && dp_bound_ready && dp_query 53 example.com +notcp && dp_query 53 example.com +tcp || rc=1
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
        if [ "$running" = 1 ]; then
            "$init_dir/$service" start >/dev/null 2>&1 || rc=1
            if [ "$service" = dns-manager-dnsproxy ]; then
                # The target can be DoH or DNSCrypt, so load the original
                # engine's readiness helpers in their own shell.
                ( executable=/usr/bin/dnsproxy
                  . "$helpers/dns-manager-dnsproxy.sh" &&
                  dp_ready 15353 && dp_bound_ready ) || rc=1
            fi
        fi
    done < "$snapshot/services"
    # The stock DoH init script may update the dnsmasq UCI settings during start.
    [ -n "$dhcp_seq" ] && switch_restore_file /etc/config/dhcp "$dhcp_seq" "$dhcp_present" || rc=1
    "$init_dir/firewall" reload >/dev/null 2>&1 || rc=1
    "$init_dir/dnsmasq" restart >/dev/null 2>&1 || rc=1
    [ ! -x "$init_dir/cron" ] || "$init_dir/cron" reload >/dev/null 2>&1 || rc=1
    local_dns_pair_ok 53 example.com || rc=1
    if [ -s "$config_dir/device-dns.conf" ]; then
        "$helpers/../backend.sh" verify_device_bindings || rc=1
    fi
    return "$rc"
}
cleanup() {
    trap - EXIT HUP INT TERM
    if [ "$target" = dnsproxy ] && [ "$locked" = 1 ]; then
        if command -v dp_clean >/dev/null; then dp_clean || :; else rm -f "$job_dir/dnsproxy.request" || :; fi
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
        if [ "$mode" = install ]; then switch_log "$switch_outcome"; else switch_log "Движок $target выбран. $switch_outcome"; fi
        printf 'result=ok\nstatus=done\n' >> "$job_dir/state"
    fi
    printf 'finished=%s\n' "$(date +%s)" >> "$job_dir/state"
    [ -z "$snapshot" ] || rm -rf "$snapshot"
    case "$switch_manager_tmp" in
        "/tmp/dnsmgr.$$"|"/tmp/dnsmgr.$$-"*)
            rm -rf "$switch_manager_tmp" 2>/dev/null || : ;;
    esac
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
    local_dns_pair_ok 53 example.com || {
        echo 'После переключения не подтверждены UDP и TCP на 127.0.0.1:53.'
        return 1
    }
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
src=$(mktemp "$runtime/engine-manager.XXXXXX") || exit 1
if ! sed '/^case "${1:-}" in$/,$d' "$manager" > "$src"; then rm -f "$src"; exit 1; fi
source_rc=0
TMP_DIR=
. "$src" || source_rc=$?
switch_manager_tmp=${TMP_DIR:-}
# The manager installs its own traps when sourced; keep the switch cleanup.
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
rm -f "$src"
[ "$source_rc" -eq 0 ] || exit 1
preflight_readonly >/dev/null 2>&1 && init_dirs >/dev/null 2>&1 || exit 1
command -v local_dns_query_ok >/dev/null 2>&1 && command -v local_dns_pair_ok >/dev/null 2>&1 || { echo 'DNS Manager не может проверить ответ локального DNS.'; exit 1; }
acquire_mutation_lock || { switch_reason='Другая операция DNS Manager уже выполняется.'; exit 1; }
locked=1
load_config >/dev/null 2>&1 || { switch_reason='Не удалось прочитать текущие настройки DNS Manager.'; exit 1; }
if [ "$target" = dnsproxy ]; then
    package=dnsproxy; executable=/usr/bin/dnsproxy
    . "$helpers/dns-manager-dnsproxy.sh" || exit 1
    switch_pending_check || exit 1
    if [ "$mode" = install ]; then
        dp_install_packages || exit 1
        success=1
        exit 0
    fi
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
    local_dns_pair_ok 53 example.com || { switch_reason='Обычный DNS не ответил; выбор не применён.'; exit 1; }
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
    (sh "$helpers/dns-manager-dnscrypt-catalog-update.sh" --tracked > /tmp/dns-manager-native-catalog.log 2>&1 < /dev/null) &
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
if grep -Fqx '# DNS_MANAGER_DNSPROXY_HEALTH=1' "$init_dir/dns-manager-dnsproxy-health" 2>/dev/null; then
    if [ "$target" = dnsproxy ]; then
        if "$init_dir/dns-manager-dnsproxy-health" enabled >/dev/null 2>&1 && ! "$init_dir/dns-manager-dnsproxy-health" running >/dev/null 2>&1; then
            "$init_dir/dns-manager-dnsproxy-health" start >/dev/null 2>&1 || echo 'Не удалось запустить автопроверку DNS.'
        fi
    else
        "$init_dir/dns-manager-dnsproxy-health" stop >/dev/null 2>&1 || :
    fi
fi
success=1
