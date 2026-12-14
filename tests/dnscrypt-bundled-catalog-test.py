#!/usr/bin/env python3
"""Check the bundled catalog and DNSCrypt stamp used for QUIC DNS."""
import base64
import hashlib
from pathlib import Path

root = Path(__file__).resolve().parent.parent
installer = (root / 'dns-manager-luci.sh').read_text(encoding='utf-8')
catalog = (root / 'libexec/dns-manager-dnscrypt-catalog.conf').read_text(encoding='utf-8')
embedded = installer.split("<<'EOF_DNSCRYPT_CATALOG'\n", 1)[1].split('\nEOF_DNSCRYPT_CATALOG', 1)[0]
assert embedded == catalog.rstrip('\n'), 'installer and bundled catalog differ'
entry = next(line.split('|') for line in catalog.splitlines() if line.startswith('native_quic_best|'))
assert entry[1:3] == ['bypass', 'dnscrypt']
stamp = entry[4].removeprefix('sdns://')
wire = base64.urlsafe_b64decode(stamp + '=' * (-len(stamp) % 4))
assert wire[0] == 1 and b'192.166.219.30:5353' in wire and b'2.dnscrypt-cert.w.quic.best' in wire
rows = [line.split('|') for line in catalog.splitlines() if line and not line.startswith('#')]
assert len({r[0] for r in rows}) == len(rows)
assert len({r[4] for r in rows}) == len(rows)
quad9 = next(r for r in rows if r[0] == 'native_quad9_privacy')
stamp = quad9[4].removeprefix('sdns://')
wire = base64.urlsafe_b64decode(stamp + '=' * (-len(stamp) % 4))
assert quad9[1:3] == ['privacy', 'dnscrypt']
assert wire[:2] == bytes([1, 7]) and b'149.112.112.10:8443' in wire
assert next(r for r in rows if r[0] == 'native_quad9_unfiltered')[1] == 'clean'
updater = (root / 'libexec/dns-manager-dnscrypt-catalog-update.sh').read_text(encoding='utf-8')
assert updater.rstrip('\n') == installer.split("<<'EOF_DNSCRYPT_UPDATE'\n", 1)[1].split('\nEOF_DNSCRYPT_UPDATE', 1)[0]
assert 's.name == "dnscrypt.ca-ipv4" && s.nolog && s.nofilter' in updater
families = [r for r in rows if r[0] == 'native_cleanbrowsing_family']
assert len(families) == 1
stamp = families[0][4].removeprefix('sdns://')
wire = base64.urlsafe_b64decode(stamp + '=' * (-len(stamp) % 4))
assert wire[:2] == bytes([1, 2]) and b'185.228.168.168:8443' in wire
backend = (root / 'libexec/backend-dnscrypt.sh').read_bytes()
assert hashlib.sha256(backend).hexdigest() in installer, 'installer backend hash is stale'
print('DNSCrypt bundled catalog and backend hash checks passed')
