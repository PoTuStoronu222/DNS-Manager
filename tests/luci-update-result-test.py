import json
import pathlib
import subprocess
import tempfile

source = pathlib.Path('dns-manager-luci.sh').read_text()
def extract(name, delimiter='}'):
    i = source.index('\n'+name+'() ')
    j = source.index('\n'+delimiter+'\n', i)
    return source[i:j+3]

with tempfile.TemporaryDirectory() as work:
    shell = (
        extract('fetch_url', ')') + extract('update_json', ')') +
        ''.join(extract(n) for n in ('validate_candidate', 'update_all_json',
                                    'append_update_message', 'append_failure_message',
                                    'json_update_state', 'json_quote', 'version_gt')) +
        r'''
TMP_ROOT=$1 RUNTIME_DIR=$1 COMPANION_URL=https://example.invalid/fixture
mode=$2
acquire_runtime_lock() { mkdir "$1"; }
release_runtime_lock() { rmdir "$1"; }
json_error() { printf '{"ok":false,"error":'; json_quote "$1"; printf '}'; }
read_installed_luci_version() { echo 3.30.75; }
manager_version() { echo 4.51.14; }
package_version() { echo 1.0; }
catalog_version() { echo 8.8; }
catalog_revision() { echo 3; }
uci() { :; }
jsonfilter() { python3 -c 'import json,sys; print(json.load(sys.stdin).get("error",""))'; }
update_manager_json() {
  if [ "$mode" = partial ] || [ "$mode" = only-core ]; then printf '{"ok":true,"updated":true}'; else printf '{"ok":true,"updated":false}'; fi
}
update_hdp_json() { printf '{"ok":true,"updated":false}'; }
update_catalog_direct() { return 2; }
curl() {
  while [ "$1" != -o ]; do shift; done
  output=$2
  case "$3" in
      *-1) [ "$mode" != retry ] && [ "$mode" != unavailable ] || { printf rejected > "$output"; return 18; } ;;
  esac
  [ "$mode" != unavailable ] && [ "$mode" != partial ] || { printf rejected > "$output"; return 18; }
  [ "$mode" != invalid ] || { printf invalid > "$output"; return 0; }
  [ "$mode" != oversized ] || { dd if=/dev/zero of="$output" bs=1048576 count=3 2>/dev/null; return; }
  printf '%s\n' '#!/bin/sh' '# DNS Manager LuCI companion' '# /usr/libexec/rpcd/dns_manager' '# admin/services/dns-manager' '# "update_check"' '# Version: 3.30.75' > "$output"
}
case "$mode" in current|partial|only-core) update_all_json ;; *) update_json ;; esac
'''
    )
    for mode in ('current','partial','only-core','retry','unavailable','invalid','oversized'):
        result = json.loads(subprocess.check_output(
            ['sh','-c',shell,'test',work,mode], text=True))
        assert not list(pathlib.Path(work).iterdir()), mode
        if mode in ('current','partial','only-core'):
            assert result['updated'] == (mode != 'current') and not result['reload'], result
            assert result['ok'] == (mode != 'partial'), result
        elif mode == 'retry':
            assert result['ok'] and not result['updated'], result
        else:
            assert not result['ok'], result
            assert {'unavailable':'скачать','invalid':'не прошёл проверку','oversized':'размер'}[mode] in result['error'], result
        print('OK', mode)
