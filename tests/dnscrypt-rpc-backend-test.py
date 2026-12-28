#!/usr/bin/env python3
"""Exercise DNSCrypt RPC dispatch and profile-worker state in a sandbox."""
import json
import os
import pathlib
import subprocess
import tempfile

root = pathlib.Path(__file__).resolve().parent.parent
backend_source = root / 'libexec/backend-dnscrypt.sh'
with tempfile.TemporaryDirectory(prefix='dnscrypt-rpc-') as tmp:
    d = pathlib.Path(tmp)
    # OpenWrt supplies jshn through libubox; the local test supplies the same
    # shell interface to exercise status_extra and RPC dispatch off-device.
    backend = d / 'backend-dnscrypt.sh'
    backend.write_text(backend_source.read_text().replace(
        '. /usr/share/libubox/jshn.sh', '. "$LAB_ROOT/jshn.sh"'))
    (d / 'jshn.sh').write_text('''
json_init() { :; }
json_add_string() { :; }
json_add_int() { :; }
json_add_object() { :; }
json_add_array() { :; }
json_close_object() { :; }
json_close_array() { :; }
json_dump() { printf '%s' '{"dnscrypt_engine":"dnscrypt-proxy2"}'; }
''')
    helpers = d / 'helpers'
    helpers.mkdir()
    jobs = d / 'jobs'
    runtime = d / 'runtime'
    config = d / 'config'
    runtime.mkdir()
    config.mkdir()
    (config / 'dnscrypt-engine').write_text('dnscrypt-proxy2\n')
    init = d / 'dnscrypt-init'
    init.write_text('#!/bin/sh\n[ "$1" = enable ] && [ ! -e "$LAB_ROOT/enable-fail" ]\n')
    init.chmod(0o755)
    hdp = d / 'https-dns-proxy'
    hdp.write_text('''#!/bin/sh
case "$1" in
 enabled) [ -e "$LAB_ROOT/hdp-active" ] || [ -e "$LAB_ROOT/hdp-enabled" ];;
 running) [ -e "$LAB_ROOT/hdp-active" ];;
 disable) [ ! -e "$LAB_ROOT/hdp-disable-fail" ] && rm -f "$LAB_ROOT/hdp-enabled";;
 *) exit 1;;
esac
''')
    hdp.chmod(0o755)
    legacy = d / 'legacy'
    legacy.write_text('#!/bin/sh\nprintf "{\\"ok\\":true,\\"method\\":\\"%s\\"}\\n" "$2"\n')
    legacy.chmod(0o755)
    jf = d / 'jsonfilter'
    jf.write_text('''#!/usr/bin/env python3
import json,sys
if '-s' in sys.argv:
 data=json.loads(sys.argv[sys.argv.index('-s')+1]); expr=sys.argv[sys.argv.index('-e')+1]
 if expr=='@': print(json.dumps(data)); sys.exit(0)
 if 'dns-watchdog' not in data: sys.exit(1)
 print(json.dumps(data['dns-watchdog'])); sys.exit(0)
print(json.load(sys.stdin).get("profile", ""))
''')
    jf.chmod(0o755)
    ubus = d / 'ubus'
    ubus.write_text('''#!/usr/bin/env python3
import os,pathlib,sys
p=pathlib.Path(os.environ['LAB_ROOT'])
if (p/'ubus-fail').exists(): sys.exit(1)
if 'dns-watchdog' in sys.argv[-1]:
 print('{"dns-watchdog":{}}' if (p/'watchdog-still-active').exists() else '{}'); sys.exit(0)
if sys.argv[-2:] == ['service','list']: print('{}'); sys.exit(0)
if 'list' in sys.argv:
 print('{"service":{"instances":{"main":{"running":true}}}}' if (p/'running').exists() else '{}')
elif 'set' in sys.argv:
 (p/'request').write_text(sys.argv[-1]); print('{}')
else: print('{}')
''')
    ubus.chmod(0o755)
    uci = d / 'uci'
    uci.write_text('#!/bin/sh\nexit 0\n')
    uci.chmod(0o755)
    manager = d / 'manager'
    manager.write_text('''#!/bin/sh
preflight_readonly() { :; }
init_dirs() { :; }
load_config() { BOOTSTRAP_DNS=1.1.1.1; WATCHDOG_ENABLED=1; WATCHDOG_AUTOREPLACE=1; }
watchdog_service_stop_disable() { [ ! -e "$LAB_ROOT/watchdog-fail" ]; }
watchdog_cron_remove_owned_block() { [ ! -e "$LAB_ROOT/cron-fail" ]; }
save_config() { [ ! -e "$LAB_ROOT/save-fail" ] && [ "$WATCHDOG_ENABLED:$WATCHDOG_AUTOREPLACE" = 0:0 ] && touch "$LAB_ROOT/watchdog-disabled"; }
acquire_mutation_lock() { [ "${LAB_SWITCH:-0}" != 1 ] || printf 'https-dns-proxy\\n' > "$DNS_MANAGER_DNSCRYPT_CONFIG_DIR/dnscrypt-engine"; }
release_mutation_lock() { :; }
restore_persistent_test_results() { :; }
refresh_runtime_capabilities() { :; }
dns_url() { case "$1" in cloudflare) printf 'https://cloudflare-dns.com/dns-query';; google) printf 'https://dns.google/dns-query';; *) return 1;; esac; }
normalize_url() { printf '%s' "$1"; }
case "${1:-}" in
  *) exit 1;;
esac
''')
    (helpers / 'dns-manager-watchdog-common.sh').write_text((root / 'libexec/dns-manager-watchdog-common.sh').read_text())
    (helpers / 'dns-manager-dnscrypt-profile.sh').write_text('#!/bin/sh\n')
    (helpers / 'dns-manager-dnscrypt-profile-apply.sh').write_text('''#!/bin/sh
mock_choose_profile() {
    [ "${LAB_FAIL:-0}" != 1 ] || return 1
    printf '%s' "${DNS_MANAGER_AUTO_CATALOG:-0}" > "$LAB_ROOT/catalog-mode"
    [ "${DNS_MANAGER_AUTO_CATALOG:-0}" != 1 ] || return 0
    case "$1" in server:*|pool:*) dnscrypt_select_profile "$1"; return $?;; esac
    [ "${LAB_REUSE:-0}" != 1 ] || { dnscrypt_select_profile "$1"; return $?; }
    printf 'cloudflare|https://cloudflare-dns.com/dns-query\\n'
}
dnscrypt_apply_profile_pool() {
    [ "$4" = publish ] && mock_choose_profile "$@" > "$LAB_ROOT/records" &&
        "$DNSCRYPT_INIT" enable && dnscrypt_publish_profile "$LAB_ROOT/records"

}
''')
    (helpers / 'dns-manager-dnscrypt-dnsmasq.sh').write_text('#!/bin/sh\nprintf "%s\\n" "$*" > "$LAB_ROOT/restore"\n[ ! -e "$LAB_ROOT/restore-fail" ]\n')
    (helpers / 'dns-manager-engine-services.sh').write_text('#!/bin/sh\n[ ! -e "$LAB_ROOT/quiesce-fail" ]\n')
    (helpers / 'dns-manager-device-detach.sh').write_text('#!/bin/sh\n[ ! -e "$LAB_ROOT/detach-fail" ]\n')
    env = {**os.environ, 'PATH': str(d) + os.pathsep + os.environ['PATH'],
           'LAB_ROOT': str(d), 'DNS_MANAGER_MANAGER': str(manager),
           'DNS_MANAGER_LEGACY_BACKEND': str(legacy),
           'DNS_MANAGER_DNSCRYPT_HELPERS': str(helpers),
           'DNS_MANAGER_DNSCRYPT_CONFIG_DIR': str(config),
           'DNS_MANAGER_DNSCRYPT_CONFIG': str(d / 'dnscrypt.toml'),
           'DNS_MANAGER_DNSCRYPT_INIT': str(init),
           'DNS_MANAGER_HDP_INIT': str(hdp),
           'DNS_MANAGER_DNSCRYPT_JOB_DIR': str(jobs),
           'DNS_MANAGER_DNSCRYPT_RUNTIME_DIR': str(runtime)}

    def run(*args, input='', extra=None):
        return subprocess.run(['sh', str(backend), *args], input=input, text=True,
                              capture_output=True, env={**env, **(extra or {})})

    assert json.loads(run('call', 'set_slot', input='{}').stdout)['ok'] is False
    assert json.loads(run('call', 'diagnose_domain', input='{"domain":"example.com"}').stdout)['method'] == 'diagnose_domain'
    log_reply = json.loads(run('call', 'log', input='{}').stdout)
    assert log_reply['method'] == 'log' and log_reply['dnscrypt_engine'] == 'dnscrypt-proxy2'
    assert json.loads(run('call', 'set_profile', input='{"profile":"invalid"}').stdout)['ok'] is False
    (config / 'dnscrypt-engine').write_text('https-dns-proxy\n')
    assert json.loads(run('call', 'set_profile', input='{"profile":"clean"}').stdout)['ok'] is False
    (config / 'dnscrypt-engine').write_text('dnscrypt-proxy2\n')
    (d / 'ubus-fail').touch()
    assert json.loads(run('call', 'set_profile', input='{"profile":"clean"}').stdout)['ok'] is False
    (d / 'ubus-fail').unlink()
    (d / 'running').touch()
    assert json.loads(run('call', 'set_profile', input='{"profile":"clean"}').stdout)['ok'] is False
    (d / 'running').unlink()
    assert json.loads(run('call', 'set_profile', input='{"profile":"clean"}').stdout)['job'] == 'profile'
    request = json.loads((d / 'request').read_text())
    assert request['instances']['main']['command'][-2:] == ['worker', 'clean']
    result = run('worker', 'clean')
    assert result.returncode == 0, result.stderr
    state = (config / 'dnscrypt-profile.state').read_text()
    assert state == 'profile=clean\nprotocol=mixed\nstrategy=wp2\nserver=cloudflare|https://cloudflare-dns.com/dns-query\n'
    assert 'status=done\n' in (jobs / 'profile/state').read_text()
    (d / 'hdp-enabled').touch()
    assert run('worker', 'clean').returncode == 0
    assert not (d / 'hdp-enabled').exists()
    (d / 'hdp-enabled').touch()
    (d / 'hdp-disable-fail').touch()
    assert run('worker', 'clean').returncode != 0
    assert (d / 'hdp-enabled').exists()
    (d / 'hdp-enabled').unlink()
    (d / 'hdp-disable-fail').unlink()
    (d / 'hdp-active').touch()
    assert run('worker', 'clean').returncode != 0
    (d / 'hdp-active').unlink()
    result = run('worker', 'catalog-on', extra={'LAB_REUSE': '1'})
    assert result.returncode == 0 and (d / 'catalog-mode').read_text() == '1'
    assert 'auto_catalog=1\n' in (config / 'dnscrypt-profile.state').read_text()
    result = run('worker', 'catalog-off')
    assert result.returncode == 0 and (d / 'catalog-mode').read_text() == '0'
    assert 'auto_catalog=' not in (config / 'dnscrypt-profile.state').read_text()
    assert json.loads(run('call', 'set_profile', input='{"profile":"options:mixed:wp2:auto:family"}').stdout)['ok'] is False
    result = run('worker', 'options:mixed:wp2:auto:clean')
    assert result.returncode == 0 and (d / 'catalog-mode').read_text() == '1'
    assert 'auto_catalog=1\n' in (config / 'dnscrypt-profile.state').read_text()
    result = run('worker', 'options:mixed:wp2:clean')
    assert result.returncode == 0 and (d / 'catalog-mode').read_text() == '0'
    assert 'auto_catalog=' not in (config / 'dnscrypt-profile.state').read_text()
    state_path = config / 'dnscrypt-profile.state'
    previous_state = state_path.read_bytes()
    assert run('worker', 'auto', extra={'LAB_FAIL': '1'}).returncode != 0
    assert state_path.read_bytes() == previous_state
    state_path.unlink()
    assert json.loads(run('call', 'set_profile', input='{"profile":"options:native:p2:auto"}').stdout)['job'] == 'profile'
    assert run('worker', 'options:native:p2:auto').returncode == 0
    assert state_path.read_text() == 'profile=auto\nprotocol=native\nstrategy=p2\nauto_catalog=1\n'
    assert run('worker', 'default').returncode == 0
    assert 'server=' not in state_path.read_text()
    for goal in ['options:invalid:p2:clean', 'options:native:invalid:clean']:
        assert json.loads(run('call', 'set_profile', input=json.dumps({'profile': goal})).stdout)['ok'] is False
    assert json.loads(run('call', 'set_profile', input=json.dumps({'profile': 'options:mixed:first:clean'})).stdout)['job'] == 'profile'
    result = run('worker', 'options:mixed:first:clean')
    assert result.returncode == 0 and 'strategy=first\n' in (config / 'dnscrypt-profile.state').read_text()
    result = run('worker', 'clean')
    assert result.returncode == 0 and 'strategy=first\n' in (config / 'dnscrypt-profile.state').read_text()
    (config / 'dnscrypt-profile.state').write_text('profile=clean\n')
    (d / 'dnscrypt.toml').write_text("lb_strategy = 'p2'\n")
    result = run('worker', 'clean')
    assert result.returncode == 0 and 'strategy=p2\n' in (config / 'dnscrypt-profile.state').read_text()
    (d / 'dnscrypt.toml').unlink()
    pool = ('profile=none\nserver=cloudflare|https://cloudflare-dns.com/dns-query\n'
            'server=google|https://dns.google/dns-query\n')
    (config / 'dnscrypt-profile.state').write_text(pool)
    assert json.loads(run('call', 'set_profile', input='{"profile":"server:google"}').stdout)['job'] == 'profile'
    result = run('worker', 'server:google')
    assert result.returncode == 0, result.stderr
    selected = (config / 'dnscrypt-profile.state').read_text()
    assert 'selected=google\n' in selected and 'server=google|https://dns.google/dns-query\n' in selected
    assert 'available=cloudflare|' in selected and 'available=google|' in selected
    result = run('worker', 'server:cloudflare')
    assert result.returncode == 0 and 'selected=cloudflare\n' in (config / 'dnscrypt-profile.state').read_text()
    selected = (config / 'dnscrypt-profile.state').read_text()
    result = run('worker', 'server:missing')
    assert result.returncode != 0 and (config / 'dnscrypt-profile.state').read_text() == selected
    for invalid in ['pool:', 'pool:google,google', 'pool:google,', 'pool:a,b,c,d,e,f,g', 'pool:bad/name']:
        assert json.loads(run('call', 'set_profile', input=json.dumps({'profile': invalid})).stdout)['ok'] is False
    assert json.loads(run('call', 'set_profile', input='{"profile":"pool:google,cloudflare"}').stdout)['job'] == 'profile'
    result = run('worker', 'pool:google,cloudflare')
    assert result.returncode == 0, result.stderr
    assert (config / 'dnscrypt-profile.state').read_text() == ('profile=none\nprotocol=mixed\nstrategy=wp2\nserver=google|https://dns.google/dns-query\nserver=cloudflare|https://cloudflare-dns.com/dns-query\n')
    legacy_family = 'official_0b8b2775549d60c0bd027cc22bedc6a9931c3dc3f4c5abd952e18e4b40a64b3e'
    family = next(x for x in (root / 'libexec/dns-manager-dnscrypt-catalog.conf').read_text().splitlines() if x.startswith('native_cleanbrowsing_family|'))
    (config / 'dnscrypt-native-catalog.conf').write_text(family + '\n')
    assert run('worker', 'options:native:wp2:pool:' + legacy_family + ',native_cleanbrowsing_family').returncode == 0
    family_state = (config / 'dnscrypt-profile.state').read_text()
    assert family_state.count('server=') == 1 and 'server=' + legacy_family + '|' + family.split('|')[4] + '\n' in family_state
    before = (config / 'dnscrypt-profile.state').read_text()
    result = run('worker', 'pool:google,missing')
    assert result.returncode != 0 and (config / 'dnscrypt-profile.state').read_text() == before
    (config / 'dnscrypt-profile.state').write_text(state)
    result = run('worker', 'clean', extra={'LAB_FAIL': '1'})
    assert result.returncode != 0
    assert (config / 'dnscrypt-profile.state').read_text() == state
    assert 'status=failed\n' in (jobs / 'profile/state').read_text()
    (d / 'enable-fail').touch()
    result = run('worker', 'clean')
    assert result.returncode != 0
    assert (config / 'dnscrypt-profile.state').read_text() == state
    assert not (d / 'restore').exists()
    (d / 'enable-fail').unlink()
    (config / 'dnscrypt-profile.state').write_text(state)
    result = run('worker', 'clean', extra={'LAB_SWITCH': '1'})
    assert result.returncode != 0
    assert (config / 'dnscrypt-profile.state').read_text() == state
    (config / 'dnscrypt-engine').write_text('dnscrypt-proxy2\n')
    (d / 'hdp-active').touch()
    result = run('worker', 'clean')
    assert result.returncode != 0 and (config / 'dnscrypt-profile.state').read_text() == state
    (d / 'hdp-active').unlink()
    assert json.loads(run('call', 'reset_dns', input='{}').stdout)['job'] == 'action'
    request = json.loads((d / 'request').read_text())
    assert request['instances']['main']['command'][-1] == 'reset_worker'
    (d / 'hdp-active').touch()
    (d / 'restore').unlink(missing_ok=True)
    result = run('reset_worker')
    assert result.returncode != 0 and (config / 'dnscrypt-profile.state').exists()
    assert not (d / 'restore').exists()
    (d / 'hdp-active').unlink()
    (d / 'watchdog-fail').touch()
    result = run('reset_worker')
    assert result.returncode != 0 and (config / 'dnscrypt-profile.state').exists()
    assert not (d / 'restore').exists()
    (d / 'watchdog-fail').unlink()
    for flag in ('watchdog-still-active', 'ubus-fail'):
        (d / flag).touch()
        result = run('reset_worker')
        assert result.returncode != 0 and (config / 'dnscrypt-profile.state').exists()
        assert not (d / 'restore').exists()
        (d / flag).unlink()
    (d / 'cron-fail').touch()
    result = run('reset_worker')
    assert result.returncode != 0 and (config / 'dnscrypt-profile.state').exists()
    assert not (d / 'restore').exists()
    (d / 'cron-fail').unlink()
    (d / 'save-fail').touch()
    result = run('reset_worker')
    assert result.returncode != 0 and (config / 'dnscrypt-profile.state').exists()
    assert not (d / 'restore').exists()
    (d / 'save-fail').unlink()
    (d / 'detach-fail').touch()
    result = run('reset_worker')
    assert result.returncode != 0 and (config / 'dnscrypt-profile.state').exists()
    assert not (d / 'restore').exists()
    (d / 'detach-fail').unlink()
    (d / 'restore-fail').touch()
    result = run('reset_worker')
    assert result.returncode != 0 and (config / 'dnscrypt-profile.state').exists()
    (d / 'restore-fail').unlink()
    (d / 'quiesce-fail').touch()
    result = run('reset_worker')
    assert result.returncode != 0 and not (config / 'dnscrypt-profile.state').exists()
    assert json.loads((jobs / 'action/output').read_text())['ok'] is False
    (d / 'quiesce-fail').unlink()
    result = run('reset_worker')
    assert result.returncode == 0 and not (config / 'dnscrypt-profile.state').exists()
    assert (d / 'watchdog-disabled').exists()
    assert json.loads((jobs / 'action/output').read_text())['ok'] is True

print('DNSCrypt RPC dispatch and profile job use isolated state and reject unsupported actions')
