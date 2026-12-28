#!/usr/bin/env python3
# Exercise source functions in a temporary fixture without real UCI/services.
import json, os, pathlib, subprocess, tempfile
s=pathlib.Path('dns-manager-luci.sh').read_text()
start=s.index('engine_package_fields_json() {')
end=s.index('time_status_json() {',start)
func=s[start:end]
with tempfile.TemporaryDirectory() as d:
    base=pathlib.Path(d)
    f=base/'fixture.sh'
    pre=r'''
cfg_get(){ return 0; }
manager_const_num(){ printf '%s' "$2"; }
uci(){
 case "$*" in
  *dhcp*) printf 1000 ;;
  *'[0].listen_port') [ "$CASE" = none ] || printf 5053 ;;
  *'https-dns-proxy[0]') [ "$CASE" != none ];;
  *) return 1;;
 esac
}
ss(){ [ "$CASE" != active ] || printf 'LISTEN 0 128 127.0.0.1:5053 0.0.0.0:*\n'; }
watchdog_service_enabled(){ return 1; }
watchdog_service_running(){ return 1; }
watchdog_loop_running(){ return 1; }
page_header_json(){ :; }
json_quote(){ printf '"%s"' "$1"; }
detect_steer_dns_runtime(){ :; }
browser_dns_status_json(){ :; }
dns_port_path_json(){ printf ',"path_fixture":true'; }
command(){ if [ "$*" = '-v https-dns-proxy' ]; then [ "$CASE" != none ]; else return 1; fi; }
'''
    f.write_text(pre+func+'\nnetwork_status_json "$1"\n')
    env=dict(os.environ,STATE_DIR=d,DNS_MANAGER_DNSCRYPT_BIN=str(base/'crypt'))
    for case,installed,doh in [('none',0,'no'),('stopped',1,'no'),('active',1,'yes')]:
        env['CASE']=case
        for path in ('0','1'):
            st=json.loads(subprocess.check_output(['sh',str(f),path],env=env))
            assert st['engine_installed']==installed and st['doh']==doh,st
            assert st['dnscrypt_installed']==0 and st['dnsproxy_available']==0,st
            assert ('path_fixture' in st)==(path=='1'),st
    (base/'crypt').touch(); (base/'crypt').chmod(0o700)
    env['CASE']='none'
    assert json.loads(subprocess.check_output(['sh',str(f),'1'],env=env))['dnscrypt_installed']==1
print('PASS: 6 isolated network route responses, DNSCrypt package bit and path data presence')
# The modern dnsproxy wrapper must pass the request body to its legacy delegate.
backend=pathlib.Path('libexec/backend-dnscrypt.sh').read_text()
a=backend.index('dnsproxy_status() {'); b=backend.index('dnsproxy_dispatch() {',a)
with tempfile.TemporaryDirectory() as d:
    base=pathlib.Path(d)
    f=base/'wrapper.sh'
    legacy=base/'legacy'
    legacy.write_text('#!/bin/sh\n[ "$(cat)" = \'{"path":1}\' ] || exit 1\nprintf \'{"ok":true,"path_fixture":true}\'\n')
    legacy.chmod(0o700)
    stub=base/'jshn.sh'
    stub.write_text("""json_init(){ :; }
json_add_string(){ :; }
json_add_int(){ :; }
json_add_array(){ :; }
json_close_array(){ :; }
json_dump(){ printf '{"dnscrypt_engine":"dnsproxy","dnsproxy_running":0}'; }
""")
    wrapper=backend[a:b].replace('/usr/share/libubox/jshn.sh',str(stub)).replace('/etc/init.d/dns-manager-dnsproxy running','false')
    f.write_text('dnsproxy_health_fields(){ :; }\nerror(){ printf "%s" "$1"; }\n'+wrapper+'\ndnsproxy_status network_status\n')
    st=json.loads(subprocess.check_output(['sh',str(f)],input=b'{"path":1}',env=dict(os.environ,LEGACY=str(legacy),CONFIG_DIR=d)))
    assert st['path_fixture'] and st['dnscrypt_engine']=='dnsproxy' and st['dnsproxy_running']==0
print('PASS: dnsproxy wrapper forwards the actual network_status request body')
