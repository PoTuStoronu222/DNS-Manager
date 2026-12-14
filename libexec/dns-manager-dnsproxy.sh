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
    local instance=manager
    case "${1:-}" in 1540[1-6]) instance=slot$(( $1 - 15400 ));; esac
    ubus -t 3 call service list '{"name":"dns-manager-dnsproxy"}' 2>/dev/null |
        jsonfilter -e "@['dns-manager-dnsproxy'].instances.$instance.pid" 2>/dev/null
}
dp_ready() {
    local i=0 pid port="$1"
    while [ "$i" -lt 5 ]; do
        if [ "$port" = 15354 ]; then pid="$dp_child"; else pid="$(dp_pid "$port" || :)"; fi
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
    if [ "$(cat "$engine_file" 2>/dev/null || :)" = dnsproxy ]; then
        if [ -s "$config_dir/device-dns.conf" ]; then
            switch_reason='Не удалось изменить набор: сначала снимите привязки устройств.'; return 1
        fi
        if [ "$profile_line" != routes ] && grep -q '^route|' "$dp_pool"; then
            switch_reason='Не удалось заменить набор: сначала сбросьте маршруты на вкладке «DNS-серверы».'; return 1
        fi
    fi
    if [ "$profile_line" = routes ]; then
        [ "$(cat "$engine_file" 2>/dev/null || :)" = dnsproxy ] || return 1
        umask 077
        dp_tmp="$(mktemp "$runtime/dnsproxy-candidate.XXXXXX")" || return 1
        dp_compile_routes > "$dp_tmp" || {
            switch_reason='Не удалось сохранить маршруты. Проверьте домены, повторы и наличие общего DNS.'; return 1; }
        mode_line="$(sed -n 's/^mode|//p' "$dp_tmp")"
        case "$mode_line" in parallel|load_balance) ;; *) return 1;; esac
        dp_check_slots || return 1
    else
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
    fi
    set -- "$executable" -l 127.0.0.1 -p 15354 --timeout=4s --max-go-routines=16 "--upstream-mode=$mode_line"
    while IFS='|' read -r key entry; do
        case "$key" in server|scoped) set -- "$@" -u "$entry";; bootstrap) set -- "$@" -b "$entry";; esac
    done < "$dp_tmp"
    printf 'phase=Проверка набора dnsproxy до переключения…\n' >> "$job_dir/state"
    switch_reason='Не удалось проверить набор dnsproxy через UDP и TCP. Текущий DNS не менялся.'
    dp_probe_args "$@" || return 1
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
    dp_ready 15353 && dp_bound_ready || { switch_reason='Новый движок не ответил на локальном порту dnsproxy.'; return 1; }
    if [ "$dp_reapply" != 1 ]; then
        DNS_MANAGER_IGNORE_REGIONAL=1 sh "$helpers/dns-manager-dnscrypt-dnsmasq.sh" 15353 || return 1
    fi
    [ "$(uci -q get 'dhcp.@dnsmasq[0].noresolv')" = 1 ] &&
        [ "$(uci -q get 'dhcp.@dnsmasq[0].server')" = '127.0.0.1#15353' ] &&
        dp_own "$(dp_pid)" 15353 && dp_query 53 example.com +notcp && dp_query 53 example.net +tcp
}
# Explicit package-only operation. No engine selection, DNS routing, or firewall
# edits. Never adopt an existing installation or a retained package config.
dp_native_add() {
    local pkg="$1" rc=0
    case "$pkg" in bind-dig|dnsproxy) ;; *) return 1;; esac
    package_is_installed "$pkg" && return 1
    printf 'phase=Установка пакета %s…\n' "$pkg" >> "$job_dir/state"
    case "$PKG_MGR" in
        apk) apk add "$pkg" >/dev/null 2>&1 || rc=$? ;;
        opkg) opkg install "$pkg" >/dev/null 2>&1 || rc=$? ;;
        *) return 1;;
    esac
    if ! package_is_installed "$pkg"; then
        printf 'phase=Обновление списка пакетов…\n' >> "$job_dir/state"
        "$PKG_MGR" update >/dev/null 2>&1 || return 1
        package_is_installed "$pkg" && return 1
        rc=0
        case "$PKG_MGR" in
            apk) apk add "$pkg" >/dev/null 2>&1 || rc=$? ;;
            opkg) opkg install "$pkg" >/dev/null 2>&1 || rc=$? ;;
        esac
    fi
    package_is_installed "$pkg" || return 1
    if [ "$pkg" = dnsproxy ]; then
        # The OpenWrt package ships disabled but postinst may have linked
        # its stock init script. Only disable our new, unused installation.
        [ "$(uci -q get dnsproxy.global.enabled 2>/dev/null)" = 0 ] &&
            [ -x "$init_dir/dnsproxy" ] || return 1
        if "$init_dir/dnsproxy" running >/dev/null 2>&1; then return 1; fi
        if "$init_dir/dnsproxy" enabled >/dev/null 2>&1; then
            "$init_dir/dnsproxy" disable >/dev/null 2>&1 || return 1
        fi
        if "$init_dir/dnsproxy" enabled >/dev/null 2>&1; then return 1; fi
        sha256sum /etc/config/dnsproxy > "$config_dir/dnsproxy-package.sha256" || return 1
    fi
    package_owner_record_installed "$pkg" || return 1
    [ "$rc" = 0 ]
}
dp_install_packages() {
    local fresh=0 available free
    switch_reason='Не удалось установить dnsproxy. Проверьте репозитории и оставшееся место. Действующий DNS не менялся.'
    if [ ! -x "$executable" ]; then
        if package_is_installed dnsproxy || [ -e "$executable" ] || [ -L "$executable" ] ||
           [ -e "$init_dir/dnsproxy" ] || [ -L "$init_dir/dnsproxy" ] ||
           [ -e /etc/config/dnsproxy ] || [ -L /etc/config/dnsproxy ] ||
           [ -n "$(uci -q changes dnsproxy 2>/dev/null || :)" ]; then
            switch_reason='Не удалось установить dnsproxy: обнаружена существующая конфигурация. Проверьте её в OpenWrt.'
            return 1
        fi
        fresh=1
    fi
    if [ "$fresh" = 1 ] || ! command -v dig >/dev/null; then
        available="$(awk '/^MemAvailable:/{print $2}' /proc/meminfo)"
        free="$(df -k /usr | awk 'END{print $(NF-2)}')"
        case "$available:$free" in :*|*:|*[!0-9:]*) return 1;; esac
        if [ "$available" -lt 42000 ] || [ "$free" -lt $((4096 + fresh * 12288)) ]; then
            switch_reason='Не удалось установить пакеты: мало свободной памяти или места в /usr.'
            return 1
        fi
    fi
    if ! command -v dig >/dev/null; then
        dp_native_add bind-dig && command -v dig >/dev/null || {
            switch_reason='Не удалось установить bind-dig. Действующий DNS не менялся.'; return 1; }
    fi
    if [ "$fresh" = 1 ]; then dp_native_add dnsproxy || return 1; fi
    [ -x "$executable" ] || return 1
    switch_outcome='Пакеты dnsproxy готовы. Текущий DNS не изменён.'
    printf 'phase=%s\n' "$switch_outcome" >> "$job_dir/state"
    echo "$switch_outcome"
}
# Rebuild from existing addresses, never from untrusted URLs in route RPC.
# Input: slot|general|device_listener|space-separated domains. One row per slot.
dp_compile_routes() {
    LC_ALL=C awk -F'|' '
        NR==FNR {
            if ($1=="server" || $1=="reserved") address[++n]=$2
            if ($1=="profile" || $1=="mode" || $1=="bootstrap") print
            next
        }
        FNR<4 {next}
        {
            if (NF!=4 || $1!~/^[1-6]$/ || $1!=++i || i>n || $2!~/^[01]$/ || $3!~/^[01]$/ || length($4)>768) exit 1
            g=$2; d=$3; dom=""
            k=split(tolower($4),a,/[ \t]+/)
            for(j=1;j<=k;j++){
                x=a[j]; if(x=="")continue
                sub(/[.]$/,"",x)
                if(length(x)>253 || x~/^[.0-9]+$/ || x~/[.][.]/ || x~/^[.]|[.]$/ || x~/[^a-z0-9.-]/ || taken[x]++ || ++total>96)exit 1
                m=split(x,b,"[.]")
                for(h=1;h<=m;h++) if(length(b[h])>63 || b[h]~/^-|-$|^$/)exit 1
                dom=dom (dom==""?"":" ") x
            }
            if(!g && !d && dom=="")exit 1
            print (g?"server":"reserved") "|" address[i]
            if(g)general++
            if(!g || d || dom!="") print "route|" i "|" g "|" d "|" dom
            if(dom!=""){
                gsub(/ /,"/",dom)
                print "scoped|[/" dom "/]" address[i]
            }
            if(d) print "device|" i "|" address[i]
            if(d || dom!="")print "test|" i "|" address[i]
        }
        END {if(!general || i!=n || n<1 || n>6)exit 1}
    ' "$dp_pool" "$dp_request"
}
dp_probe_args() {
    GOMAXPROCS=2 GOMEMLIMIT=24MiB "$@" --hosts-file-enabled=false </dev/null >/dev/null 2>&1 8>&- &
    dp_child=$!
    dp_ready 15354 || return 1
    kill "$dp_child" 2>/dev/null || :
    wait "$dp_child" 2>/dev/null || :
    dp_child=''
}
dp_check_slots() {
    local tag slot addr key entry n
    n="$(grep -c '^device|' "$dp_tmp" || :)"
    if [ "$n" -gt 0 ]; then
        # No credit for the previous optional listeners before they stop.
        # Reserve 42 MiB plus 24 MiB per additional process and 8 MiB headroom.
        awk -v n="$n" '/^MemAvailable:/{ok=$2>=51200+24576*n} END{exit !ok}' /proc/meminfo || {
            switch_reason='Не удалось создать отдельные DNS для устройств: мало свободной памяти.'; return 1; }
    fi
    while IFS='|' read -r tag slot addr; do
        [ "$tag" = test ] || continue
        printf 'phase=Проверка DNS %s для маршрутов…\n' "$slot" >> "$job_dir/state"
        set -- "$executable" -l 127.0.0.1 -p 15354 --timeout=4s --max-go-routines=16 -u "$addr"
        while IFS='|' read -r key entry; do
            if [ "$key" = bootstrap ]; then set -- "$@" -b "$entry"; fi
        done < "$dp_tmp"
        dp_probe_args "$@" || { switch_reason="Не удалось проверить DNS $slot для маршрутов. Прежний набор сохранён."; return 1; }
    done < "$dp_tmp"
}
dp_bound_ready() {
    local tag slot addr
    while IFS='|' read -r tag slot addr; do
        [ "$tag" = device ] || continue
        dp_ready "$((15400 + slot))" || return 1
    done < "$dp_pool"
}
