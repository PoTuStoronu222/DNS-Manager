#!/bin/sh
set -eu
file=${1:-dns-manager-luci.sh}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
mkdir -p "$tmp/jobs/test_one" "$tmp/results"
awk '/^job_execute_test_one\(\) \{/,/^}/' "$file" > "$tmp/worker"
awk '/^job_json\(\) \{/,/^}/' "$file" > "$tmp/reader"
JOB_DIR="$tmp/jobs"
TMP_DIR="$tmp/results"
new_job_id() { printf '%s\n' test_one; }
job_state_value(){ sed -n "s/^$2=//p" "$1" | tail -1; }
job_write() {
    printf '%s=%s\n' "$2" "$3" >> "$JOB_DIR/$1/state"
    if [ "$2" = status ] && [ "$3" != running ]; then
        job_json "$1" > "$tmp/first-terminal"
    fi
}
job_record_pid() { :; }
json_quote() { printf '"%s"' "$1"; }
load_manager() { :; }
acquire_test_lock() { :; }
release_test_lock() { :; }
dns_url() { printf 'https://test.invalid/dns-query'; }
test_one_dns() { printf '%s|lab|addr|18|OK\n' "$1" > "$TMP_DIR/t.$1"; }
commit_single_test_result() { [ "$FAIL_SAVE" -eq 0 ]; }
set_check_stamp(){ :; }
. "$tmp/reader"
. "$tmp/worker"
for FAIL_SAVE in 0 1; do
    job_execute_test_one fixture > /dev/null
    wait || true
    job_json test_one > "$tmp/final"
    python3 - "$FAIL_SAVE" "$tmp/first-terminal" "$tmp/final" <<'PY'
import json,sys
def pick(path):
    x=json.load(open(path))
    return {k:x[k] for k in ('status','result','dns_status','finished','error')}
first, final = pick(sys.argv[2]), pick(sys.argv[3])
assert first == final, f'published incomplete RPC result: {first!r} != {final!r}'
assert first['finished'].isdigit(), first
assert first['dns_status'] == 'OK', first
if sys.argv[1] == '1':
    assert first['status'] == 'failed' and first['result'] == 'fail' and first['error'], first
else:
    assert first['status'] == 'done' and first['result'] == 'ok' and not first['error'], first
PY
done
printf '%s\n' 'Single DNS terminal status publishes result, error and timestamp together'
