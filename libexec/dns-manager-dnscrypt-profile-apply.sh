#!/bin/sh
# Sourced by the DNSCrypt backend after the manager and selector are loaded.
# The caller owns the mutation lock. Workers request atomic metadata publication;
# direct callers receive the applied catalog ID|URL list on stdout.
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
    # Keep both the prior service and the *exact* DHCP file until the worker
    # has verified port 53 and atomically published the selected profile.
    local pending dhcp_tx was_enabled was_running dns_changed pool_changed prior_ok enabled_changed
    dhcp_tx=$(mktemp -d "${TMP_DIR:-/tmp}/dnscrypt-route.XXXXXX") || return 1
    was_enabled=0; was_running=0; dns_changed=0; pool_changed=0; enabled_changed=0
    "$init" enabled >/dev/null 2>&1 && was_enabled=1
    "$init" running >/dev/null 2>&1 && was_running=1
    finish_profile() {
        trap - EXIT HUP INT TERM
        if [ "$pool_changed" = 1 ]; then
            prior_ok=1
            if [ "$was_running" = 1 ] && [ "$had_config" = 0 ]; then prior_ok=0; fi
            if [ "$had_config" = 1 ]; then
                if mv -f "$backup" "$config"; then
                    backup=''
                    if [ "$was_running" = 1 ]; then
                        "$init" restart >/dev/null 2>&1 || prior_ok=0
                    fi
                else
                    echo "Не удалось восстановить DNSCrypt. Копия: $backup" >&2
                    backup=''; prior_ok=0
                fi
            fi
            if [ "$dns_changed" = 1 ]; then
                DNS_MANAGER_DNSCRYPT_DHCP_TX="$dhcp_tx" sh "$dnsmasq_apply" rollback "$port" >&2 || prior_ok=0
            fi
            if [ "$enabled_changed" = 1 ] && [ "$was_enabled" = 0 ]; then
                "$init" disable >/dev/null 2>&1 || prior_ok=0
            fi
            if [ "$was_running" = 0 ] && [ "$prior_ok" = 1 ] && [ "${4:-}" = publish ]; then
                # Never remove the only listener if dnsmasq still routes to it.
                if ! uci -q get 'dhcp.@dnsmasq[0].server' 2>/dev/null | tr ' ' '\n' | grep -Fxq "127.0.0.1#$port"; then
                    "$init" stop >/dev/null 2>&1 || prior_ok=0
                    if [ "$had_config" = 0 ] && [ "$prior_ok" = 1 ]; then rm -f "$config" || prior_ok=0; fi
                else
                    prior_ok=0
                fi
            fi
            if [ "${4:-}" = publish ]; then
                local_dns_query_ok 53 example.com || prior_ok=0
            fi
            [ "$prior_ok" = 1 ] || echo 'Не удалось подтвердить восстановление прежнего DNS. Проверьте конфигурацию и службы.' >&2
        fi
        rm -f "$records" "$urls"
        [ -z "$backup" ] || rm -f "$backup"
        rm -rf "$dhcp_tx"
    }
    trap 'finish_profile "$@"' EXIT
    if [ "${4:-}" = publish ]; then
        pending=$(uci -q changes dhcp) || return 1
        [ -z "$pending" ] || { echo 'Сначала примените или отмените несохранённые изменения DHCP.' >&2; return 1; }
        command -v local_dns_query_ok >/dev/null 2>&1 || return 1
        command -v dnscrypt_publish_profile >/dev/null 2>&1 || return 1
    fi
    sh "$apply" "$port" "$bootstrap" < "$urls" || return 1
    pool_changed=1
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
        echo 'Применяю настройки dnsmasq.' >&2
        DNS_MANAGER_DNSCRYPT_DHCP_TX="$dhcp_tx" sh "$dnsmasq_apply" "$port" || return 1
        dns_changed=1
    fi
    if [ "${4:-}" = publish ]; then
        local_dns_query_ok 53 example.org || { echo 'DNS роутера не ответил. Возвращаю прежние настройки.' >&2; return 1; }
        enabled_changed=1
        "$init" enable && dnscrypt_publish_profile "$records" || {
            echo 'Не удалось включить автозапуск или сохранить профиль. Возвращаю прежние настройки.' >&2
            return 1
        }
    else
        cat "$records" || return 1
    fi
    pool_changed=0
)
