import os
from pathlib import Path
import json
import subprocess
import tempfile

source = Path('dns-manager-luci.sh').read_text()
a = source.index('\nengine_update_package() {')
b = source.index('\nupdate_catalog_json() {', a)
functions = source[a:b]
cases = ('current', 'updated', 'index-fail', 'install-fail', 'restart-fail',
         'no-answer', 'loopback-answer', 'fallback-port', 'version-unchanged', 'init-missing',
         'no-endpoints', 'lock-busy', 'engine-changed')
for pm in ('apk', 'opkg'):
    for engine in ('https-dns-proxy', 'dnscrypt-proxy2'):
        for scenario in cases:
            if scenario == 'init-missing' and engine != 'dnscrypt-proxy2':
                continue
            with tempfile.TemporaryDirectory() as d:
                w = Path(d)
                (w / 'init.d').mkdir()
                name = 'dnscrypt-proxy' if engine == 'dnscrypt-proxy2' else engine
                service = w / 'init.d' / name
                service.write_text('''#!/bin/sh
echo "service:${0##*/}:$1" >> "$T/calls"
if [ "$1" = restart ] && [ "$MODE" = restart-fail ]; then exit 1; fi
exit 0
''')
                service.chmod(0o755)
                if scenario != 'init-missing':
                    (w / 'dnscrypt.init').write_text(service.read_text())
                (w / 'dnscrypt.toml').write_text(
                    ("listen_addresses = ['127.0.0.1:5053', '[::1]:5054'] # comment\n"
                     if scenario != 'no-endpoints' else "listen_addresses = ['192.0.2.1:5053']\n"))
                executable = w / pm
                executable.write_text('''#!/bin/sh
echo "package:${0##*/}:$*" >> "$T/calls"
[ "$MODE" != install-fail ] || exit 1
[ "$MODE" = version-unchanged ] || printf 2.0 > "$T/installed"
''')
                executable.chmod(0o755)
                script = functions.replace('/etc/init.d/', d + '/init.d/').replace(
                    '/usr/lib/dns-manager-luci/dnscrypt/dns-manager-dnscrypt.init', d + '/dnscrypt.init').replace(
                    '/etc/dnscrypt-proxy2/dnscrypt-proxy.toml', d + '/dnscrypt.toml')
                script += r'''
PATH="$T:/usr/bin:/bin"
RUNTIME_DIR="$T" UPDATE_STATE="$T/state"
printf 1.0 > "$T/installed"
printf 'unrelated=keep\nhdp_checked=0\n' > "$UPDATE_STATE"
: > "$T/calls"
load_manager() { trap 'printf stale > "$T/wrong-cleanup"' EXIT; return 0; }
acquire_runtime_lock() { mkdir "$1"; }
release_runtime_lock() { rmdir "$1"; }
acquire_mutation_lock() { [ "$MODE" != lock-busy ] && mkdir "$T/settings.lock"; }
release_mutation_lock() { rmdir "$T/settings.lock"; }
package_version() { cat "$T/installed"; }
package_candidate_version() { [ "$MODE" = current ] || printf 2.0; }
package_version_cmp() { [ "$1" = 2.0 ] && [ "$2" = 1.0 ]; }
package_update_index() {
  [ "$MODE" != index-fail ] || return 1
  if [ "$MODE" = engine-changed ]; then touch "$T/changed"; fi
}
uci() {
  case "$3" in
    dns-manager.global.active_engine)
      if [ -e "$T/changed" ] && [ "$ENGINE" = dnscrypt-proxy2 ]; then echo https-dns-proxy
      elif [ -e "$T/changed" ]; then echo dnscrypt-proxy2
      else echo "$ENGINE"; fi;;
    'https-dns-proxy.@https-dns-proxy[0]'|'https-dns-proxy.@https-dns-proxy[1]'|'https-dns-proxy.@https-dns-proxy[2]') :;;
    'https-dns-proxy.@https-dns-proxy[0].listen_port') echo 5053;;
    'https-dns-proxy.@https-dns-proxy[1].listen_port') echo 5054;;
    'https-dns-proxy.@https-dns-proxy[2].listen_port') echo 5055;;
    'https-dns-proxy.@https-dns-proxy[2].enabled') echo 0;;
    'https-dns-proxy.@https-dns-proxy[0].listen_addr') if [ "$MODE" = no-endpoints ]; then echo 192.0.2.1; else echo 0.0.0.0; fi;;
    'https-dns-proxy.@https-dns-proxy[1].listen_addr') if [ "$MODE" = no-endpoints ]; then echo 192.0.2.1; else echo ::; fi;;
    *) return 1;;
  esac
}
dig() {
  printf 'dns:%s\n' "$*" >> "$T/calls"
  case "$MODE:$3" in no-answer:*) return 9;; loopback-answer:*) echo 127.0.0.1; return;; fallback-port:5053) return 9;; esac
  echo 93.184.216.34
}
sleep() { :; }
json_quote() { printf '"%s"' "$1"; }
json_error() { printf '{"ok":false,"error":"%s"}' "$1"; }
update_hdp_json
'''
                env = dict(os.environ, T=d, MODE=scenario, ENGINE=engine)
                result = json.loads(subprocess.check_output(['sh', '-c', script], env=env, text=True))
                calls = (w / 'calls').read_text().splitlines()
                upgrades = [x for x in calls if x.startswith('package:')]
                restarts = [x for x in calls if x.startswith('service:') and x.endswith(':restart')]
                dig = [x for x in calls if x.startswith('dns:')]
                no_mutation = ('current', 'index-fail', 'init-missing', 'no-endpoints', 'lock-busy', 'engine-changed')
                assert upgrades == ([] if scenario in no_mutation else [f'package:{pm}:upgrade {engine}']), (scenario, calls)
                assert bool(restarts) == (scenario in ('updated', 'restart-fail', 'no-answer', 'loopback-answer', 'fallback-port')), (scenario, calls)
                assert all('@127.0.0.1 -p 5053' in s or '@::1 -p 5054' in s for s in dig), calls
                if scenario == 'fallback-port': assert any('@::1 -p 5054' in s for s in dig)
                assert result['ok'] == (scenario in ('current', 'updated', 'fallback-port')), (scenario, result)
                if scenario in ('no-answer', 'loopback-answer'): assert 'Автоматического отката нет' in result['error']
                if scenario == 'init-missing': assert (w / 'installed').read_text() == '1.0'
                assert 'unrelated=keep' in (w / 'state').read_text()
                assert not list(w.glob('*.lock')) and not list(w.glob('*.tmp.*')) and not list((w / 'init.d').glob('*.update.*'))
                assert not (w / 'wrong-cleanup').exists()
print('OK: 50 engine-update scenarios across both engines and package managers, with direct DNS probes and safe errors')
