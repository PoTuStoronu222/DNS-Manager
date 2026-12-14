#!/bin/sh
set -eu
file=${1:-dns-manager-luci.sh}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
mkdir -p "$tmp/jobs/test_one.123" "$tmp/results"
awk '/^job_execute_test_one\(\) \{/,/^}/' "$file" > "$tmp/worker"
export QA_DIR="$tmp"
(
    JOB_DIR="$tmp/jobs"
    TMP_DIR="$tmp/results"
    new_job_id() { printf '%s\n' test_one.123; }
    job_write() { printf '%s=%s\n' "$2" "$3" >> "$JOB_DIR/$1/state"; }
    job_record_pid() { :; }
    json_quote() { printf '"%s"' "$1"; }
    load_manager() { :; }
    acquire_test_lock() { :; }
    release_test_lock() { touch "$QA_DIR/released"; }
    dns_url() { :; }
    test_one_dns() { touch "$QA_DIR/probed"; return 1; }
    commit_single_test_result() { touch "$QA_DIR/committed"; return 1; }
    . "$tmp/worker"
    job_execute_test_one stale_id > "$tmp/response"
    wait || true
)
grep -qx '{"ok":true,"job":"test_one.123"}' "$tmp/response"
grep -qx 'status=failed' "$tmp/jobs/test_one.123/state"
grep -qx 'result=fail' "$tmp/jobs/test_one.123/state"
grep -q '^error=Этого DNS больше нет в каталоге' "$tmp/jobs/test_one.123/state"
test -f "$tmp/released"
test ! -e "$tmp/probed" && test ! -e "$tmp/committed"
! grep -q '^dns_status=' "$tmp/jobs/test_one.123/state"
printf '%s\n' 'A removed resolver produces an explicit job failure before a DNS probe or result write'
