#!/usr/bin/env python3
"""Verify pool replacement and failure recovery with isolated fake services."""
import os
import pathlib
import subprocess
import tempfile
import tomllib

root = pathlib.Path(__file__).resolve().parent.parent
apply = root / 'libexec/dns-manager-dnscrypt-pool-apply.sh'
with tempfile.TemporaryDirectory(prefix='dnscrypt-pool-apply-') as tmp:
    path = pathlib.Path(tmp)
    config = path / 'pool.toml'
    config.write_text('old config\n')
    binary = path / 'dnscrypt'
    binary.write_text('#!/bin/sh\n[ ! -e "$TEST_ROOT/invalid" ]\n')
    binary.chmod(0o755)
    init = path / 'init'
    init.write_text('''#!/bin/sh
case "$1" in
  restart) echo restart >> "$TEST_ROOT/restarts"; [ ! -e "$TEST_ROOT/restart-fails" ]; ;;
  stop) echo stop >> "$TEST_ROOT/restarts"; exit 0 ;;
  running) exit 0 ;;
  *) exit 1 ;;
esac
''')
    init.chmod(0o755)
    dig = path / 'dig'
    dig.write_text('#!/bin/sh\n[ ! -e "$TEST_ROOT/no-answer" ] && echo 192.0.2.1\n')
    dig.chmod(0o755)
    sleep = path / 'sleep'
    sleep.write_text('#!/bin/sh\nexit 0\n')
    sleep.chmod(0o755)
    env = {**os.environ, 'TEST_ROOT': str(path), 'PATH': str(path) + os.pathsep + os.environ['PATH'],
           'DNS_MANAGER_DNSCRYPT_BIN': str(binary), 'DNS_MANAGER_DNSCRYPT_INIT': str(init),
           'DNS_MANAGER_DNSCRYPT_CONFIG': str(config)}

    def run(url='https://dns.google/dns-query\n'):
        return subprocess.run(['sh', str(apply), '5053', '1.1.1.1'], input=url,
                              env=env, capture_output=True, text=True)

    (path / 'invalid').touch()
    assert run().returncode != 0 and config.read_text() == 'old config\n'
    assert not (path / 'restarts').exists()
    (path / 'invalid').unlink()
    result = run()
    assert result.returncode == 0, result.stderr
    installed = config.read_text()
    assert tomllib.loads(installed)['server_names'] == ['manager-1']
    assert len((path / 'restarts').read_text().splitlines()) == 1
    (path / 'no-answer').touch()
    result = run('https://cloudflare-dns.com/dns-query\n')
    assert result.returncode != 0 and config.read_text() == installed
    assert len((path / 'restarts').read_text().splitlines()) == 3
    assert not list(path.glob('.dnscrypt-pool-*'))
    (path / 'no-answer').unlink()
    (path / 'restart-fails').touch()
    result = run('https://cloudflare-dns.com/dns-query\n')
    assert result.returncode != 0 and config.read_text() == installed
    assert 'Failed to restart restored DNSCrypt config' in result.stderr
    (path / 'restart-fails').unlink()
    config.unlink()
    (path / 'no-answer').touch()
    result = run()
    assert result.returncode != 0 and not config.exists()
    assert (path / 'restarts').read_text().splitlines()[-1] == 'stop'
    assert not list(path.glob('.dnscrypt-pool-*'))
    (path / 'no-answer').unlink()
    result = run()
    assert result.returncode == 0, result.stderr
    assert tomllib.loads(config.read_text())['server_names'] == ['manager-1']
    assert not list(path.glob('.dnscrypt-pool-*'))

    def log_command(*args):
        return subprocess.run(['sh', str(apply), *args], env=env, capture_output=True, text=True)

    def upgrade():
        return log_command('--upgrade-log', '5053', '1.1.1.1')

    legacy = """# Keep this config and provider list exactly as-is.
server_names = ['manager-1', 'manager-2']
[query_log] # Manager
file = "/tmp/dns-manager-dnscrypt-query.log"
  format  =  "tsv"  # legacy
[nx_log]
file = '/tmp/other.log'
format = 'tsv'
"""
    config.write_text(legacy)
    previous_restarts = (path / 'restarts').read_bytes()
    assert log_command('--log-format').stdout.strip() == 'tsv'
    (path / 'invalid').touch()
    assert upgrade().returncode != 0 and config.read_text() == legacy
    assert (path / 'restarts').read_bytes() == previous_restarts
    (path / 'invalid').unlink()
    (path / 'no-answer').touch()
    assert upgrade().returncode != 0 and config.read_text() == legacy
    assert (path / 'restarts').read_bytes() == previous_restarts + b'restart\nrestart\n'
    assert not list(path.glob('.dnscrypt-pool-*'))
    (path / 'no-answer').unlink()
    result = upgrade()
    assert result.returncode == 0, result.stderr
    assert config.read_text() == legacy.replace('"tsv"', '"ltsv"')
    assert log_command('--log-format').stdout.strip() == 'ltsv'
    done_restarts = (path / 'restarts').read_bytes()
    assert upgrade().returncode == 0
    assert (path / 'restarts').read_bytes() == done_restarts
    for unmanaged in (legacy.replace('dns-manager-dnscrypt-query', 'custom-query'),
                      legacy.replace('[query_log]', '[nx_log]'),
                      legacy.replace('[nx_log]', '[query_log]')):
        config.write_text(unmanaged)
        assert upgrade().returncode != 0 and config.read_text() == unmanaged
        assert log_command('--log-format').returncode != 0
    assert (path / 'restarts').read_bytes() == done_restarts
    assert not list(path.glob('.dnscrypt-pool-*'))

print('DNSCrypt pool apply validates first and restores previous config on failed DNS')
