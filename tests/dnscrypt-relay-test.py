#!/usr/bin/env python3
"""Exercise the profile worker with private UCI, procd, signed-source and DNS fixtures."""
import os
import pathlib
import subprocess
import tempfile
import tomllib

root = pathlib.Path(__file__).resolve().parent.parent
backend = (root / "libexec/backend-dnscrypt.sh").read_text()
# No host services, real credentials or network are needed for this fixture.
shim = r'''
relay_pid() { cat "$LAB/pid"; }
relay_owns() {
    [ "$2" = 15497 ] && { kill -0 "$1" && [ ! -e "$LAB/wrongowner" ]; return; }
    [ "$1" = "$(relay_pid)" ]
}
sleep() { /bin/sleep 0.02; }
'''
with tempfile.TemporaryDirectory(prefix="dns-manager-relay-") as directory:
    d = pathlib.Path(directory)
    app = d / "rpc"
    entry = '\ncase "${1:-}" in\n    setting_worker)'
    assert backend.count(entry) == 1
    app.write_text(backend.replace(entry, shim + entry))
    jobs = d / "jobs/profile"
    jobs.mkdir(parents=True)
    state = d / "dnscrypt-profile.state"
    live = d / "live.toml"
    pid = d / "pid"
    (d / "dnscrypt-engine").write_text("dnscrypt-proxy2\n")
    state.write_text("profile=bypass\nstrategy=first\nserver=previous|sdns://ABC\n")
    live.write_text("server_names=['previous']\n")
    pid.write_text("42\n")

    def script(name, content):
        path = d / name
        path.write_text("#!/bin/sh\n" + content)
        path.chmod(0o700)
        return str(path)

    manager = script("manager", r'''
preflight_readonly() { :; }
init_dirs() { :; }
load_config() { BOOTSTRAP_DNS=1.1.1.1,9.9.9.9; }
acquire_mutation_lock() { mkdir "$LAB/lock"; }
release_mutation_lock() { rmdir "$LAB/lock"; }
restore_persistent_test_results() { :; }
refresh_runtime_capabilities() { :; }
''')
    init = script("init", r'''
case "$1" in
    running|enabled) exit 0;;
    restart)
        echo "$(( $(cat "$LAB/pid")+1 ))" > "$LAB/pid"
        if [ -e "$LAB/corrupt" ]; then echo stale >> "$LAB/live.toml"; rm "$LAB/corrupt"; fi
        if [ -e "$LAB/failstart" ]; then rm "$LAB/failstart"; exit 1; fi;;
    *) exit 1;;
esac
''')
    script("uci", r'''
case "$*" in
    "-q get dhcp.@dnsmasq[0].noresolv") echo 1;;
    "-q get dhcp.@dnsmasq[0].server") echo '127.0.0.1#5053';;
    "-q get dns-manager.global.dnscrypt_regional_mode") [ -e "$LAB/direct" ] && echo isp || echo doh;;
    "-q get dns-manager.global.dc_query_log") [ -e "$LAB/log" ] && echo 1 || echo 0;;
    "-q get "*|"-q changes "*) :;;
    *) touch "$LAB/unwanted"; exit 1;;
esac
''')
    script("dig", r'''
case "$*" in
  *" -p 15497 "*) [ ! -e "$LAB/timeout" ] || exit 1;;
  *" -p 53 "*) [ ! -e "$LAB/fail53" ] || [ "$(cat "$LAB/pid")" != 43 ] || exit 1;;
esac
for x do case "$x" in example.org|example.net|example.com|openwrt.org) q=$x;; esac; done
printf ';; status: NOERROR,\n%s. 60 IN A 192.0.2.18\n' "$q"
''')
    binary = script("proxy", r'''
if [ "$1" = -version ]; then echo "${VERSION_TEST:-2.1.15}"; exit; fi
exec python3 - "$2" <<'PY'
import os,pathlib,sys,time,tomllib
d = pathlib.Path(os.environ["LAB"])
c = tomllib.loads(pathlib.Path(sys.argv[1]).read_text())
assert c["listen_addresses"] == ["127.0.0.1:15497"] and not c["cache"] and "query_log" not in c
assert "cache_file" not in c, "source table key leaked into global config"
assert c["server_names"] == [c["anonymized_dns"]["routes"][0]["server_name"]]
assert c["anonymized_dns"]["skip_incompatible"] and not c["anonymized_dns"]["direct_cert_fallback"]
assert c["ignore_system_dns"] and c["bootstrap_resolvers"] == ["1.1.1.1:53","9.9.9.9:53"]
t = c["server_names"][0]
v, = c["anonymized_dns"]["routes"][0]["via"]
if (d/"missing").exists(): sys.exit(1)
for src, info in c["sources"].items():
    assert info["minisign_key"] == "RWQf6LRCGA9i53mlYecO4IzT51TGPpvWucNSCh1CBM0QTaLn73Y7GFO3"
    assert all(url.endswith("/v3/"+src+".md") for url in info["urls"])
    id_,tag = {"odoh-servers":(t,"BQ"),"odoh-relays":(v,"hQ"),"public-resolvers":(t,"AQ"),"relays":(v,"gR")}[src]
    if (d/"mismatch").exists(): tag="Ag"
    f = pathlib.Path(info["cache_file"])
    f.write_text("## "+id_+"\n\nsdns://"+tag+"fake\n")
    sig = pathlib.Path(str(f)+".minisig")
    if (d/"nosig").exists(): sig.unlink(missing_ok=True)
    else: sig.write_text("fixture signature")
if (d/"wrongpair").exists(): v="wrong"
if (d/"concurrent").exists(): (d/"live.toml").write_text("# external\n")
print("Anonymizing queries for [%s] via [%s]"%(t,v),flush=True)
time.sleep(5)
PY
''')
    env = {**os.environ, "LAB":directory, "PATH":directory+":"+os.environ["PATH"],
           "DNS_MANAGER_MANAGER":manager, "DNS_MANAGER_DNSCRYPT_CONFIG_DIR":directory,
           "DNS_MANAGER_DNSCRYPT_RUNTIME_DIR":directory,"DNS_MANAGER_DNSCRYPT_JOB_DIR":str(jobs.parent),
           "DNS_MANAGER_DNSCRYPT_BIN":binary, "DNS_MANAGER_DNSCRYPT_INIT":init,
           "DNS_MANAGER_DNSCRYPT_CONFIG":str(live), "DNS_MANAGER_DNSCRYPT_HELPERS":str(root/"libexec"),
           "DNS_MANAGER_HDP_INIT":str(d/"unused")}
    london = "relay:odoh:dnscry.pt-odoh-london:odohrelay-numa"
    lisbon = "relay:odoh:dnscry.pt-odoh-lisbon:odohrelay-sh2o"
    anon = "relay:anon:dnscry.pt-london-ipv4:anon-cs-fr"
    def attempt(pair, ok=False, fault="", **options):
        old = live.read_bytes(), state.read_bytes()
        pid.write_text("42\n")
        if fault: (d/fault).touch()
        (jobs/"state").write_text("")
        (jobs/"output").write_text("")
        result = subprocess.run(["sh",str(app),"worker",pair],env={**env,**options},
                                timeout=12,capture_output=True,text=True)
        if fault: (d/fault).unlink(missing_ok=True)
        out = (jobs/"output").read_text()
        assert (result.returncode == 0) == ok, (pair, fault, result, out)
        assert not list(d.glob("relay.*")) and not (d/"lock").exists()
        assert not (d/"unwanted").exists()
        if ok:
            cfg = tomllib.loads(live.read_text())
            assert ("profile="+pair+"\n") in state.read_text()
            assert cfg["listen_addresses"] == ["127.0.0.1:5053"]
            assert cfg["odoh_servers"] == (pair != anon) and not cfg["doh_servers"]
            assert ("query_log" in cfg) == (d/"log").exists()
            assert cfg["force_tcp"] == (pair == anon)
            assert cfg["anonymized_dns"]["routes"] == [{"server_name":pair.split(":")[2],"via":[pair.split(":")[3]]}]
            assert "status=done" in (jobs/"state").read_text()
        else:
            assert state.read_bytes() == old[1]
            assert live.read_bytes() == (b"# external\n" if fault=="concurrent" else old[0])
            assert int(pid.read_text()) == (44 if fault in ("failstart","fail53","corrupt") else 42), (fault,out)
    for invalid in ("relay:anon:dnscry.pt-london-ipv4:odohrelay-numa","relay:odoh:x:anon-cs-fr",
                    "relay:anon:*:anon-test","relay:odoh:x':odohrelay-numa","relay:anon:x:anon-a,z",
                    "relay:anon:x:anon-fr\nextra","relay:odoh:x:odohrelay-*","relay:anon:x:anon-t:extra"):
        attempt(invalid)
    attempt(anon, VERSION_TEST="2.1.14")
    for problem in ("direct","missing","timeout","wrongowner","wrongpair","nosig","mismatch","failstart","fail53","corrupt"):
        attempt(london, fault=problem)
    attempt(london, True)
    attempt(anon, fault="timeout")
    attempt(anon, True)
    (d/"log").touch()
    attempt(lisbon, True)
    attempt(london, fault="concurrent")
    print("OK: DNSCrypt relay pairs, isolation, source/route rejection, UDP/TCP, rollback and concurrent changes")
