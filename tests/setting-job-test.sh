#!/bin/sh
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT INT TERM
awk '/^job_start_setting\(\) \{/,/^}/' "$ROOT/dns-manager-luci.sh" > "$tmp/job"
awk '/^job_start_action\(\) \{/,/^}/' "$ROOT/dns-manager-luci.sh" > "$tmp/action"
awk '/^mutation_worker\(\) \{/,/^}/' "$ROOT/dns-manager-luci.sh" > "$tmp/worker"
awk '/^apply_live_setting\(\) \{/,/^}/' "$ROOT/dns-manager-luci.sh" > "$tmp/apply"
(
    . "$tmp/job"
    . "$tmp/worker"
    bg_service_idle() { :; }
    run_bg_job() { ( mutation_worker "$1" "$2" "$3" ) & }
    INPUT='{"name":"force","enabled":1}'
    JOB_DIR="$tmp/jobs"; mkdir -p "$JOB_DIR"
    RUNTIME_DIR="$tmp/runtime"; mkdir -p "$RUNTIME_DIR"
    acquire_runtime_lock() { :; }; release_runtime_lock() { :; }
    job_active() { return 1; }
    job_prepare() { mkdir -p "$JOB_DIR/$1"; : > "$JOB_DIR/$1/state"; : > "$JOB_DIR/$1/output"; }
    job_write() { printf '%s=%s\n' "$2" "$3" >> "$JOB_DIR/$1/state"; }
    job_record_pid() { :; }
    json_error() { echo ERROR; }
    json_quote() { printf '"%s"' "$1"; }
    run_action() {
        while [ ! -f "$tmp/continue" ]; do sleep 1; done
        [ "$DNSMGR_SETTING_WORKER" = 1 ] && [ "$RPC_METHOD" = set_setting ]
        printf '{"ok":true,"force_owner":"steer"}'
    }
    job_start_setting force 1 > "$tmp/reply"
    grep -Fq '"job":"setting"' "$tmp/reply"
    run_id="$(sed -n 's/^run_id=//p' "$JOB_DIR/setting/state")"
    [ -n "$run_id" ]
    grep -Fq "\"run_id\":\"$run_id\"" "$tmp/reply"
    grep -Fqx 'status=running' "$JOB_DIR/setting/state"
    : > "$tmp/continue"
    wait
    grep -Fqx 'result=ok' "$JOB_DIR/setting/state"
    grep -Fqx 'status=done' "$JOB_DIR/setting/state"
    grep -Fq '"force_owner":"steer"' "$JOB_DIR/setting/output"
)
(
    . "$tmp/apply"
    acquire_mutation_lock() { echo lock >> "$tmp/order"; }
    release_mutation_lock() { echo unlock >> "$tmp/order"; }
    load_config() { echo load >> "$tmp/order"; FORCE_DOH=0; BLOCK_EXTERNAL_DNS=1; }
    _apply_extras_now_impl() { echo "apply:$1:$FORCE_DOH:$BLOCK_EXTERNAL_DNS" >> "$tmp/order"; }
    FORCE_DOH=1 BLOCK_EXTERNAL_DNS=0
    apply_live_setting force 1
    [ "$(cat "$tmp/order")" = "$(printf 'lock\nload\napply:force:1:1\nunlock')" ]
    : > "$tmp/order"
    apply_live_setting force 0
    [ "$(cat "$tmp/order")" = "$(printf 'lock\nload\nunlock')" ]
)
(
    . "$tmp/action"
    . "$tmp/worker"
    bg_service_idle() { :; }
    run_bg_job() { ( mutation_worker "$1" "$2" "$3" ) & }
    JOB_DIR="$tmp/actions"; RUNTIME_DIR="$tmp/runtime-actions"; mkdir -p "$JOB_DIR" "$RUNTIME_DIR"
    acquire_runtime_lock() { :; }; release_runtime_lock() { :; }
    job_active() { return 1; }
    job_prepare() { mkdir -p "$JOB_DIR/$1"; : > "$JOB_DIR/$1/state"; : > "$JOB_DIR/$1/output"; }
    job_write() { printf '%s=%s\n' "$2" "$3" >> "$JOB_DIR/$1/state"; }
    job_record_pid() { :; }; json_error() { echo ERROR; }; json_quote() { printf '"%s"' "$1"; }
    INPUT='{"mac":"aa:bb:cc:dd:ee:ff","slots":"1,2"}'
    run_action() { [ "$DNSMGR_ACTION_WORKER:$RPC_METHOD" = '1:set_device_dns' ]; [ "$INPUT" = '{"mac":"aa:bb:cc:dd:ee:ff","slots":"1,2"}' ]; printf '{"ok":true}'; }
    job_start_action set_device_dns > "$tmp/action-reply"
    grep -Fq '"job":"action"' "$tmp/action-reply"
    run_id="$(sed -n 's/^run_id=//p' "$JOB_DIR/action/state")"
    [ -n "$run_id" ]
    grep -Fq "\"run_id\":\"$run_id\"" "$tmp/action-reply"
    wait
    grep -Fqx 'name=set_device_dns' "$JOB_DIR/action/state"
    grep -Fqx 'result=ok' "$JOB_DIR/action/state"
    grep -Fqx 'status=done' "$JOB_DIR/action/state"
)
echo 'OK: settings run as background jobs and reload state under lock'

# An engine job directory is reused. Two starts in one second must be distinct.
(
    awk '/^switch_start\(\) \{/,/^}/' "$ROOT/libexec/backend-dnscrypt.sh" > "$tmp/start"
    . "$tmp/start"
    JOB_DIR="$tmp/switch"; RUNTIME_DIR="$tmp/run"; HELPERS="$tmp/helpers"
    SWITCH_SERVICE=test-switch
    mkdir -p "$HELPERS" "$JOB_DIR/engine"
    touch "$HELPERS/dns-manager-engine-switch.sh"
    chmod +x "$HELPERS/dns-manager-engine-switch.sh"
    jsonfilter() { cat >/dev/null; case "$*" in *target_engine*) echo https-dns-proxy;; *) echo verify;; esac; }
    ubus() {
        case "$*" in
            *'service list'*) echo '{}';;
            *'service set'*) [ ! -s "$JOB_DIR/engine/output" ] && grep -q '^run_id=.' "$JOB_DIR/engine/state";;
            *'service delete'*) return 0;;
            *) return 1;;
        esac
    }
    date() { echo 123; }
    error() { echo "FAIL: $*" >&2; exit 1; }
    last=''
    for attempt in 1 2; do
        printf '__DONE__ 0\n' > "$JOB_DIR/engine/output"
        printf '{}\n' | switch_start > "$tmp/started"
        id=$(sed -n 's/^run_id=//p' "$JOB_DIR/engine/state")
        [ -n "$id" ] && [ "$id" != "$last" ] || exit 1
        grep -Fq "\"run_id\":\"$id\"" "$tmp/started"
        last="$id"
    done
)
echo 'OK: engine job IDs and cleared output on reuse'

# Reproduce a second owner between mkdir and the PID write. Separate shells
# are important here because a POSIX subshell inherits the caller's $$.
awk '/^(acquire|release)_runtime_lock\(\) \{/{out=1} out{print} /^}$/{out=0}' "$ROOT/dns-manager-luci.sh" > "$tmp/locks"
lock="$tmp/run/action-start.lock"
mkdir -p "$lock"
if sh -c '. "$1"; acquire_runtime_lock "$2"' sh "$tmp/locks" "$lock"; then
    echo 'FAIL: accepted a lock without a published PID'; exit 1
fi
[ -d "$lock" ]
printf '%s\n' "$$" > "$lock/pid"
sh -c '. "$1"; release_runtime_lock "$2"' sh "$tmp/locks" "$lock"
[ "$(cat "$lock/pid")" = "$$" ] || { echo 'FAIL: non-owner released lock'; exit 1; }
. "$tmp/locks"
release_runtime_lock "$lock"
[ ! -e "$lock" ]
mkdir "$lock"; printf '99999999\n' > "$lock/pid"
acquire_runtime_lock "$lock"
[ "$(cat "$lock/pid")" = "$$" ]
if sh -c '. "$1"; acquire_runtime_lock "$2"' sh "$tmp/locks" "$lock"; then exit 1; fi
release_runtime_lock "$lock"
[ ! -e "$lock" ]
echo 'OK: runtime locks reject incomplete ownership and foreign release, recover stale owners'
