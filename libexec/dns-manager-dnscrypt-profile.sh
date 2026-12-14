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
