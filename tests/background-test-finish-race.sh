#!/bin/sh
set -eu
source_file="${1:-dns-manager-luci.sh}"
t="$(mktemp -d)"
trap 'rm -rf "$t"' EXIT
JOB_DIR="$t"
mkdir "$JOB_DIR/system"
state_file="$JOB_DIR/system/state"
# Only load the polling functions; no services or system files are touched.
awk '/^background_test_snapshot\(\) \{/{load=1} /^background_worker\(\) \{/{load=0} load' "$source_file" > "$t/wait.sh"
. "$t/wait.sh"
sleep(){ :; }
job_process_alive(){
    [ "${2:-}" = inspect ] || { printf wrong > "$t/mutated"; return 1; }
    case "$case_name" in
      completes_on_exit) printf 'status=done\nresult=ok\nfinished=42\n' >> "$state_file" ;;
      partial_then_done) printf 'finished=42\n' >> "$state_file" ;;
      dead) : ;;
      *) exit 99 ;;
    esac
    return 1
}
case_name=completes_on_exit
printf 'status=running\n' > "$state_file"
background_wait_test system
case_name=partial_then_done
printf 'status=running\nstatus=done\nresult=ok\n' > "$state_file"
background_wait_test system
case_name=dead
printf 'status=running\n' > "$state_file"
if background_wait_test system; then exit 3; fi
printf 'status=running\nstatus=done\nresult=fail\nfinished=42\n' > "$state_file"
if background_wait_test system; then exit 4; fi
[ ! -e "$t/mutated" ]
echo 'PASS: job completion race, partial final state, actual failure, dead child'
