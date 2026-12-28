#!/usr/bin/env python3
"""Ordinary file I/O failure: preserve last-good DNS settings. No network or live system."""
import pathlib
import subprocess
import tempfile

root = pathlib.Path(__file__).resolve().parents[1]
source = (root / 'dns-manager-luci.sh').read_text()
funcs = 'add_custom_dns_json() {' + source.split('\nadd_custom_dns_json() {', 1)[1].split('\nread_installed_luci_version()', 1)[0]
old = b'custom_001|custom|custom|Existing|https://existing.example/dns-query|manual|USER\n'
new = b'custom_002|custom|custom|New|https://new.example/dns-query|manual|USER\n'
setup = r"""RUNTIME_DIR="$1"; CUSTOM_CATALOG_FILE="$1/catalog"
STATE_DIR="$1/state"; PERSIST_STATE_DIR="$1/persist"; CHECK_DIR="$1/check"; CFG_DIR="$1/config"
acquire_runtime_lock(){ [ ! -e "$1" ] && : > "$1"; }
release_runtime_lock(){ rm -f "$1"; }
acquire_test_lock(){ : > "$RUNTIME_DIR/test.lock"; }
release_test_lock(){ rm -f "$RUNTIME_DIR/test.lock"; }
load_manager(){ :; }; catalog_url_normalize(){ printf '%s' "$1"; }; catalog_id_for_url(){ :; }; catalog_field(){ :; }; dns_cat(){ [ "$1" != custom_001 ] || printf custom; }; cfg_get(){ :; }
jget(){ case "$1" in name) printf New;; url) printf https://new.example/dns-query;; protocol) printf doh;; id) printf custom_001;; esac; }
json_error(){ printf 'error:%s\n' "$1"; }; json_quote(){ printf '"%s"' "$1"; }
cat(){ if [ "$MODE" = add-read-error ] && [ "$1" = "$CUSTOM_CATALOG_FILE" ]; then return 1; else command cat "$@"; fi; }
awk(){ if [ "$MODE" = delete-read-error ]; then case "$*" in *'$1!=id {print}'*) return 1;; esac; fi; command awk "$@"; }
"""
with tempfile.TemporaryDirectory(prefix='rpc-catalog-io-') as tmp:
    path = pathlib.Path(tmp); data = path / 'catalog'; script = path / 'fixture.sh'
    for mode, call, expected, ok in (
        ('add-read-error', 'add_custom_dns_json', old, False),
        ('add-normal', 'add_custom_dns_json', old+new, True),
        ('delete-read-error', 'delete_custom_dns_json', old+new, False),
        ('delete-normal', 'delete_custom_dns_json', new, True),
    ):
        data.write_bytes(old+new if mode.startswith('delete') else old)
        script.write_text('MODE='+mode+'\n'+setup+funcs+'\n'+call+'\n')
        res = subprocess.run(['sh', str(script), tmp], check=True, text=True, capture_output=True)
        assert data.read_bytes() == expected, (mode, res.stdout, data.read_bytes())
        assert ('"ok":true' in res.stdout) == ok, (mode, res.stdout)
        assert not list(path.glob('*.lock')) and not list(path.glob('catalog.*')), mode
        print(mode, 'PASS')
# Reuse real assignment/verification functions with the existing isolated test setup:
# a mocked append failure must return before changing the binding or restarting services.
base_test = (root / 'tests/dnsproxy-device-binding-test.sh').read_text()
extra = r"""
reset_fixture
bind_old
printf() {
    if [ "${1:-}" = '%s|%s\n' ]; then return 1; fi
    command printf "$@"
}
if replace; then :; fi
unset -f printf
cmp "$assignments" "$d/previous"
grep -Fq 'Не удалось записать привязку' "$d/reply"
[ ! -e "$d/restarts" ]
[ -z "$(find "$d/manager/config" -name 'device-dns.conf.tmp.*' -o -name 'device-dns.conf.backup.*')" ]
echo 'device append-error PASS: old state, no service restart, no staging'
"""
with tempfile.TemporaryDirectory(prefix='rpc-device-io-') as tmp:
    script = pathlib.Path(tmp) / 'device.sh'; script.write_text(base_test + '\n' + extra)
    subprocess.run(['sh', str(script)], cwd=root, check=True)
