#!/usr/bin/env python3
"""Check that the self-contained installer stages the exact runtime scripts."""
import os
import pathlib
import re
import subprocess
import tempfile

root = pathlib.Path(__file__).resolve().parent.parent
source = (root / 'dns-manager-luci.sh').read_text(encoding='utf-8')
start = source.index('install_dnscrypt_assets() (\n')
end = source.index('\n)\n\ninstall_files()', start) + 2
function = source[start:end]
pattern = r'cat > "\$_dc_stage/([^"\n]+)" <<\'(EOF_DNSCRYPT_ASSET_[0-9]+)\'\n(.*?)\n\2\n'
assets = re.findall(pattern, function, re.DOTALL)
assert len(assets) == 12
assert 'fetch_installer_source "$_dc_stage/backend-dnscrypt.sh"' in function
assert any(name == 'dns-manager-watchdog-common.sh' for name, _, _ in assets)
for name, _, content in assets:
    assert content + '\n' == (root / 'libexec' / name).read_text(encoding='utf-8'), name

with tempfile.TemporaryDirectory(prefix='dnscrypt-assets-') as tmp:
    destination = pathlib.Path(tmp) / 'installed'
    def installed(name):
        return destination.parent / name if name == 'backend-dnscrypt.sh' else destination / name
    env = {**os.environ, 'DNS_MANAGER_DNSCRYPT_INSTALL_DIR': str(destination)}
    setup = 'SOURCE_BASE=local\nfetch_installer_source() { cp "$TEST_BACKEND" "$1"; }\nerr() { echo "$*" >&2; }\n'
    env['TEST_BACKEND'] = str(root / 'libexec/backend-dnscrypt.sh')
    result = subprocess.run(['sh'], input=setup + function + '\ninstall_dnscrypt_assets\n',
                            text=True, capture_output=True, env=env)
    assert result.returncode == 0, result.stderr
    for name, _, content in assets:
        path = installed(name)
        assert path.read_text(encoding='utf-8') == content + '\n'
        assert os.access(path, os.X_OK)

    # Offline deployment uses exactly the same content check. Never fetch
    # from another branch on a supplied file error or a digest mismatch.
    companion = installed('backend-dnscrypt.sh')
    original = companion.read_bytes()
    assert original == pathlib.Path(env['TEST_BACKEND']).read_bytes()
    local = pathlib.Path(tmp) / 'companion'
    offline = dict(env, DNS_MANAGER_DNSCRYPT_BACKEND_FILE=str(local))
    offline_script = 'fetch_installer_source(){ exit 99; }\nerr(){ echo "$*" >&2; }\n' + function + '\ninstall_dnscrypt_assets\n'
    for candidate in ('missing', 'tampered', 'symlink', 'valid'):
        if candidate == 'tampered':
            local.write_bytes(original + b'\n# edited\n')
        elif candidate == 'symlink':
            local.unlink()
            local.symlink_to(env['TEST_BACKEND'])
        elif candidate == 'valid':
            local.unlink()
            local.write_bytes(original)
        result = subprocess.run(['sh'], input=offline_script, env=offline, text=True, capture_output=True)
        assert result.returncode == (0 if candidate == 'valid' else 1), (candidate, result.stderr)
        assert companion.read_bytes() == original
        assert not list(destination.glob('.stage.*'))

    # A syntax error in one staged asset must be detected before any file is
    # replaced. The existing installation remains available to the caller.
    before = {name: installed(name).read_bytes() for name, _, _ in assets}
    name, marker, _ = assets[-1]
    broken = re.sub(r'(cat > "\$_dc_stage/' + re.escape(name) + r'" <<\'' + marker +
                    r'\'\n).*?(\n' + marker + r'\n)', r'\1if\2', function,
                    count=1, flags=re.DOTALL)
    assert broken != function
    result = subprocess.run(['sh'], input=setup + broken + '\ninstall_dnscrypt_assets\n',
                            text=True, capture_output=True, env=env)
    assert result.returncode != 0
    assert all(installed(name).read_bytes() == old for name, old in before.items())
    assert not list(destination.glob('.stage.*'))

print('DNSCrypt installer assets match source and stage before replacement')
