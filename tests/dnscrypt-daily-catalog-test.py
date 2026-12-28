from pathlib import Path
import tempfile, os, subprocess, shutil, fcntl, time
root=Path.cwd()
script=root/'libexec/dns-manager-dnscrypt-catalog-update.sh'
with tempfile.TemporaryDirectory(prefix='dm-daily-') as name:
 d=Path(name); config=d/'config'; config.mkdir(); helpers=d/'helpers'; helpers.mkdir(); bin=d/'bin'; bin.mkdir()
 runtime=d/'runtime'; cron_dir=d/'cron-tables'; cron_dir.mkdir(); cron=cron_dir/'root'; cron.write_text('# preserve\n5 1 * * * /example\n')
 engine=config/'dnscrypt-engine'; engine.write_text('dnscrypt-proxy2\n')
 catalog=config/'dnscrypt-native-catalog.conf'; catalog.write_text('old catalog\n')
 pool=config/'dnscrypt-pool-state'; pool.write_text('server=selected\nprofile=clean\n')
 shutil.copy(root/'libexec/dns-manager-dnscrypt-catalog.conf',helpers)
 def file(p,text): p.write_text(text); p.chmod(0o755)
 file(helpers/'dns-manager-dnscrypt-source.sh','''#!/bin/sh
[ ! -e "$LAB/fail" ] || exit 1
if [ -e "$LAB/wait" ]; then
 touch "$LAB/entered"
 i=0
 while [ -e "$LAB/wait" ] && [ "$i" -lt 100 ]; do i=$((i+1)); sleep .05; done
fi
[ -n "$DNS_MANAGER_SOURCE_CACHE" ] && [ ! -e "$DNS_MANAGER_SOURCE_CACHE" ] || exit 2
mkdir -p "$DNS_MANAGER_SOURCE_CACHE"
printf '%s' "mock-signed-source$(cat "$LAB/raw-version" 2>/dev/null || :)" > "$DNS_MANAGER_SOURCE_CACHE/public-resolvers.md"
printf 'mock signature validated by dependency fixture' > "$DNS_MANAGER_SOURCE_CACHE/public-resolvers.md.minisig"
printf '[]'
''')
 # The local runner has util-linux flock, not BusyBox. Use the actual
 # native FD locks behind a strict BusyBox option-contract adapter; unlike
 # util-linux, the adapter rejects -w with a nonzero result.
 real_flock=shutil.which('flock')
 assert real_flock
 file(bin/'flock', '''#!/bin/sh
 printf '%s\\n' "$*" >> "$LAB/flock-args"
 case "$1" in
  -n|-u) [ "$#" = 2 ] || exit 2;;
  *) printf 'flock: unrecognized option: %s\\n' "$1" >&2; exit 2;;
 esac
 case "$2" in ''|*[!0-9]*) exit 2;; esac
 exec "'''+real_flock+'''" "$@"
 ''')
 file(bin/'dnscrypt-proxy','#!/bin/sh\nexit 1\n')
 file(bin/'ucode','#!/bin/sh\ncat >/dev/null\nif [ -e "$LAB/randomized" ]; then stamp=OTHER; else stamp=ABCDEF; fi\nprintf "example-test|sdns://$stamp|clean|Test description\\n"\n')
 file(bin/'cron-init','''#!/bin/sh
case "$1" in
 running) [ ! -e "$LAB/stopped" ];;
 enabled) [ ! -e "$LAB/disabled" ];;
 start) [ ! -e "$LAB/start-fail" ] && rm -f "$LAB/stopped";;
 reload) [ ! -e "$LAB/reload-fail" ] && [ -n "$(ls "$LAB/cron-tables")" ];;
 *) exit 1;;
esac
''')
 file(bin/'crontab',"""#!/bin/sh
[ "$1" = -c ] && [ "$3" = -u ] && [ "$4" = root ] || exit 1
dir="$2"
case "$5" in
 -l) cat "$dir/root";;
 *)
  [ ! -e "$LAB/apply-no-change" ] || exit 0
  [ ! -e "$LAB/reload-fail" ] || exit 1
  case "$5" in
   -r) rm -f "$dir/root";;
   *) cp "$5" "$dir/root";;
  esac
  printf 'root\n' > "$dir/cron.update"
 ;;
esac
""")
 env={**os.environ,'PATH':str(bin)+':'+os.environ['PATH'],'LAB':str(d),'DNS_MANAGER_DNSCRYPT_HELPERS':str(helpers),'DNS_MANAGER_DNSCRYPT_CONFIG_DIR':str(config),'DNS_MANAGER_CATALOG_CRON_FILE':str(cron),'DNS_MANAGER_CATALOG_CRON_INIT':str(bin/'cron-init'),'DNS_MANAGER_CATALOG_CRONTAB':str(bin/'crontab'),'DNS_MANAGER_CATALOG_RUNTIME':str(runtime)}
 def run(*args,code=0):
  r=subprocess.run(['sh',str(script),*args],env=env,capture_output=True,text=True)
  assert r.returncode==code,(args,r.returncode,r.stderr)
 def test(label,cond):
  assert cond,label
  print('PASS',label)
 run('--enabled',code=1); run('--daily'); test('default OFF',catalog.read_text()=='old catalog\n')
 original=cron.read_bytes(); (d/'stopped').touch(); run('--set-daily','1'); run('--enabled'); test('intentionally stopped cron remains stopped and schedule saved',(d/'stopped').exists()); run('--set-daily','0'); test('original preserved',cron.read_bytes()==original); (d/'stopped').unlink()
 run('--set-daily','1'); run('--set-daily','1'); run('--enabled'); test('exact one task and preserved lines',cron.read_text().count('# dm-native-catalog-daily')==1 and cron.read_bytes().startswith(original))
 run('--daily'); success=config/'native-catalog-daily.success'; status=config/'native-catalog-daily.status'; old=catalog.read_bytes(); stamp=success.read_bytes()
 test('signed-source export mock success',status.read_text()=='ok\n' and int(stamp)>0 and b'sdns://ABCDEF' in old)
 (d/'fail').touch(); run('--daily',code=1); test('failed source preserves last good and timestamp',catalog.read_bytes()==old and success.read_bytes()==stamp and status.read_text()=='fail\n'); (d/'fail').unlink()
 engine.write_text('dnsproxy\n'); run('--daily'); test('inactive DNSCrypt no write',catalog.read_bytes()==old and success.read_bytes()==stamp)
 engine.write_text('dnscrypt-proxy2\n'); (d/'reload-fail').touch(); before=cron.read_bytes(); run('--set-daily','0',code=1); test('crontab notification failure rollback',cron.read_bytes()==before); (d/'reload-fail').unlink()
 run('--set-daily','0'); run('--enabled',code=1); run('--daily'); test('OFF persistent and no changed catalog',cron.read_bytes()==original and catalog.read_bytes()==old and success.read_bytes()==stamp)
 run('--set-daily','1')
 with open(runtime/'native-catalog-export.lock','w') as active:
  fcntl.flock(active,fcntl.LOCK_EX)
  run('--daily')
  test('scheduled overlap skips locked manual exporter',catalog.read_bytes()==old and success.read_bytes()==stamp)
 before_stat=catalog.stat()
 run('--daily')
 test('unchanged catalog neither inode nor mtime rewritten',catalog.stat().st_ino==before_stat.st_ino and catalog.stat().st_mtime_ns==before_stat.st_mtime_ns)
 test('no persistent or tmpfs staging remains',not list(config.glob('.native-catalog-*')) and not list(runtime.glob('.native-catalog.*')))
 test('retry and unchanged signed content still success',catalog.read_bytes()==old and status.read_text()=='ok\n' and int(success.read_bytes())>=int(stamp))
 (d/'wait').touch()
 process=subprocess.Popen(['sh',str(script),'--daily'],env=env,stdout=subprocess.PIPE,stderr=subprocess.PIPE)
 for i in range(100):
  if (d/'entered').exists(): break
  time.sleep(.05)
 assert (d/'entered').exists()
 run('--daily-active'); test('active daily only while alive and lock held',True)
 run('--set-daily','0')
 before=success.read_bytes()
 (d/'wait').unlink()
 assert process.wait(timeout=10)==0
 test('disable during fetch prevents publish',catalog.read_bytes()==old and success.read_bytes()==before)
 run('--daily-active',code=1); test('interrupted or stale status not reported active without live worker',True)
 test('fixed profile preserved' ,pool.read_text()=='server=selected\nprofile=clean\n')
 run('--set-daily','2',code=1); test('invalid value rejected',cron.read_bytes()==original)

 # Actual OpenWrt idle case: absent table and cron enabled but not running.
 cron.unlink(); (d/'stopped').touch(); (d/'start-fail').touch()
 run('--set-daily','1',code=1); test('failed idle start rollback',not cron.exists())
 (d/'start-fail').unlink()
 run('--set-daily','1'); test('boot enabled idle starts only on ON',not (d/'stopped').exists() and cron.exists())
 run('--set-daily','0'); test('self-created empty table removed, cron not stopped',not cron.exists() and not (d/'stopped').exists())
 (d/'stopped').touch(); (d/'disabled').touch()
 run('--set-daily','1'); test('administratively disabled cron not started',(d/'stopped').exists())
 run('--set-daily','0'); test('disabled cron table cleaned',not cron.exists())


 # Administrator edits/removes the Manager job out of band while the
 # root spool file remains. Stale ownership must not delete their table.
 owner=config/'native-catalog-cron-created'
 run('--set-daily','1'); assert owner.is_file()
 foreign=b'# administrator table\n5 1 * * * /another-job\n'
 cron.write_bytes(foreign); status.write_text('running\n')
 run('--set-daily','0')
 test('no-op OFF preserves foreign table bytes',cron.read_bytes()==foreign)
 test('no-op OFF clears stale cron ownership',not owner.exists())
 test('no-op OFF clears stale running status',not status.exists())
 saved_success=success.read_bytes()
 for outcome in ('ok','fail','interrupted','degraded'):
  status.write_text(outcome+'\n')
  run('--set-daily','0')
  test('no-op OFF retains '+outcome+' and last success',status.read_text()==outcome+'\n' and success.read_bytes()==saved_success)
 cron.write_bytes(b'')
 run('--set-daily','1'); run('--set-daily','0')
 test('later ON/OFF preserves administrator empty table',cron.is_file() and cron.read_bytes()==b'')
 cron.unlink()
 run('--set-daily','1'); assert owner.is_file()
 cron.write_bytes(b'')
 run('--set-daily','1')
 test('ON recognizes externally replaced empty table',not owner.exists())
 run('--set-daily','0')
 test('direct ON/OFF leaves administrator empty table intact',cron.is_file() and cron.read_bytes()==b'')
 cron.unlink()
 run('--set-daily','1'); run('--set-daily','0')
 test('truly owned table still cleaned',not cron.exists() and not owner.exists())
 # When the table still contains our owned job, a failed remove
 # must not forget its ownership or any metadata.
 run('--set-daily','1'); assert owner.is_file()
 owned_bytes=cron.read_bytes(); owner_bytes=owner.read_bytes()
 status.write_text('running\n')
 (d/'reload-fail').touch(); run('--set-daily','0',code=1)
 test('failed removal retains own row, owner and last metadata',cron.read_bytes()==owned_bytes and owner.read_bytes()==owner_bytes and status.read_text()=='running\n' and success.read_bytes()==saved_success)
 (d/'reload-fail').unlink(); run('--set-daily','0')
 test('successful retry clears only own table/owner/running',not cron.exists() and not owner.exists() and not status.exists() and success.read_bytes()==saved_success)

 # Test the real DNSCrypt setting worker, with only manager/dependency interfaces
 # mocked. The exact scheduler helper from the source tree is still executed.
 shutil.copy(script,helpers)
 backend=(root/'libexec/backend-dnscrypt.sh').read_text()
 section=backend[backend.index('dnscrypt_setting_valid() {'):backend.index('# The setting worker is managed by procd')]
 file(bin/'jsonfilter', """#!/usr/bin/env python3
import sys,json
key=sys.argv[sys.argv.index('-e')+1][2:]
print(json.load(sys.stdin)[key])
""")
 driver=d/'worker'
 driver.write_text("""load_manager_functions(){ :; }
load_config(){ :; }
acquire_mutation_lock(){ :; }
release_mutation_lock(){ :; }
error(){ printf '{"ok":false}\\n'; }
dnscrypt_tuning_apply(){ exit 99; }
"""+section+chr(10)+"dnscrypt_set_setting"+chr(10))
 import json
 env['HELPERS']=str(helpers)
 def rpc(value):
  r=subprocess.run(['sh',str(driver)],input=json.dumps({'name':'dc_catalog_daily','enabled':value}),text=True,env=env,capture_output=True)
  assert r.returncode==0,(r.returncode,r.stderr)
  return json.loads(r.stdout)
 test('actual setting worker validates and saves ON',rpc(1)['ok'] is True and cron.exists())
 test('actual setting worker rejects invalid values',rpc(2)['ok'] is False)
 test('actual setting worker OFF without pool change',rpc(0)['ok'] is True and not cron.exists() and pool.read_text()=='server=selected\nprofile=clean\n')
 cron.write_text('0 2 * * * /another-job # dm-native-catalog-daily\n')
 collision=cron.read_bytes()
 run('--set-daily','1',code=1)
 test('other owner marker preserved',cron.read_bytes()==collision)
 # Upstream may choose a different alternate stamp for identical signed bytes.
 cron.unlink()
 run('--set-daily','1')
 (d/'randomized').touch()
 previous=catalog.read_bytes()
 prior_meta=config/'native-catalog-verified.fingerprint'
 assert prior_meta.exists()
 before=prior_meta.read_bytes()
 run('--daily')
 test('verified same raw source preserves existing IDs despite alternate stamp',catalog.read_bytes()==previous and prior_meta.read_bytes()==before)
 (d/'raw-version').write_text('v2')
 run('--daily')
 test('changed signed source regenerates catalogue rather than hiding a new list',prior_meta.read_bytes()!=before and b'sdns://OTHER' in catalog.read_bytes())
 (d/'randomized').unlink(); (d/'raw-version').unlink()
 run('--daily')
 old=catalog.read_bytes()
 run('--set-daily','0')
 cron.write_bytes(collision)


 cron.unlink()
 owner=config/'native-catalog-cron-created'; owner.mkdir()
 run('--set-daily','1',code=1)
 test('owner marker cannot be created: no root schedule changed',not cron.exists() and (d/'stopped').exists())
 owner.rmdir()
 (d/'apply-no-change').touch()
 run('--set-daily','1',code=1)
 test('applet false success rejected by readback',not cron.exists() and not owner.exists())
 (d/'apply-no-change').unlink()

 # Use actual direct LuCI uninstall entry, with all system paths redirected to
 # a temporary simulated root and no production services.
 def await_file(path):
  for i in range(100):
   if path.exists(): return
   time.sleep(.05)
  raise AssertionError(str(path))
 env['DNS_MANAGER_DNSCRYPT_INSTALL_DIR']=str(helpers)
 env['DNS_MANAGER_CATALOG_WAIT_SECONDS']='2'
 sysroot=d/'mock-root'
 firewall=sysroot/'etc/init.d/firewall'; firewall.parent.mkdir(parents=True)
 file(firewall,'#!/bin/sh\\nexit 0\\n'.replace('\\n',chr(10)))
 raw=(root/'dns-manager-luci.sh').read_text()
 start=raw.index('uninstall_files() {'); end=raw.index(chr(10)+'}'+chr(10),start)+3
 uninstall=raw[start:end]
 # Absolute paths in the actual production function are fixture-remapped.
 import re
 uninstall=re.sub(r'/(?:etc|usr|tmp)/',lambda m:str(sysroot)+m.group(0),uninstall)
 runner=d/'uninstall-entry'
 fixture_vars={k:str(d/k.lower()) for k in ('RPC_PLUGIN','BACKEND_FILE','ACL_FILE','MENU_FILE','VIEW_FILE','VIEW_DIR','RESOURCE_DIR','BACKUP_DIR','STATE_FILE')}
 fixture_vars['RUNTIME_DIR']=str(runtime)
 runenv={**env,**fixture_vars}
 runner.write_text(uninstall+chr(10)+"uci(){ return 1; }; err(){ :; }; say(){ :; }; uninstall_files"+chr(10))
 run('--set-daily','1')
 (d/'entered').unlink(missing_ok=True); (d/'wait').touch()
 process=subprocess.Popen(['sh',str(script),'--daily'],env=env,stdout=subprocess.PIPE,stderr=subprocess.PIPE)
 await_file(d/'entered')
 gate=config/'native-catalog-quiesced'
 uproc=subprocess.Popen(['sh',str(runner)],env=runenv,stdout=subprocess.PIPE,stderr=subprocess.PIPE)
 await_file(gate)
 assert gate.read_text().strip()=='--quiesce'
 test('actual uninstall quiesces while exporter and runtime still live',uproc.poll() is None and runtime.is_dir())
 run('--resume',code=1)
 # timeout: gate retained, runtime not removed; retry after drain.
 assert uproc.wait(timeout=6)!=0
 test('bounded uninstall refuses to delete active worker runtime',runtime.is_dir() and gate.read_text().strip()=='--quiesce')
 (d/'wait').unlink()
 assert process.wait(timeout=6)==0
 test('quiesced worker cannot publish or update success',catalog.read_bytes()==old and config.joinpath('native-catalog-daily.success').exists())
 result=subprocess.run(['sh',str(runner)],env=runenv,capture_output=True,text=True)
 assert result.returncode==0,(result.returncode,result.stderr)
 test('actual uninstall retry drains then removes runtime and own schedule',not runtime.exists() and not cron.exists() and gate.read_text().strip()=='--removed')
 previous_source_mock=(helpers/'dns-manager-dnscrypt-source.sh').read_text()
 # Actual installer asset entry, remap only fixed paths in the tested copy,
 # preserve source staging function and backend digest validation.
 start=raw.index('install_dnscrypt_assets() ('); end=raw.index(chr(10)+')'+chr(10)*2+'install_files()',start)+3
 installer=raw[start:end]
 installer=installer.replace('_dc_catalog=/etc/dns-manager/config/dnscrypt-native-catalog.conf','_dc_catalog='+str(catalog))
 # Prevent real service branch through the uci mock, use exact local backend.
 install_entry=d/'install-entry'
 install_entry.write_text(chr(10).join(['SOURCE_BASE=local','fetch_installer_source(){ cp "$TEST_BACKEND" "$1"; }','uci(){ return 1; }','err(){ echo "$*" >&2; }',installer,'install_dnscrypt_assets','']))
 r=subprocess.run(['sh',str(install_entry)],env={**env,'TEST_BACKEND':str(root/'libexec/backend-dnscrypt.sh')},capture_output=True,text=True)
 assert r.returncode==0,(r.returncode,r.stderr)
 test('actual reinstall restores exporter only after staged assets, stays OFF',not gate.exists() and not cron.exists())
 # Repeat pause path with test-only source fixture restored after asset test.
 file(helpers/'dns-manager-dnscrypt-source.sh',previous_source_mock)
 # Repeat pause path against running tracked/manual worker: no stale status.
 run('--set-daily','1')
 (d/'entered').unlink(missing_ok=True); (d/'wait').touch()
 menv={**env,'DNS_MANAGER_SOURCE_CACHE':str(d/'manual-source')}
 manual=subprocess.Popen(['sh',str(script),'--tracked'],env=menv,stdout=subprocess.PIPE,stderr=subprocess.PIPE)
 await_file(d/'entered')
 pause=subprocess.Popen(['sh',str(script),'--pause'],env=env,stdout=subprocess.PIPE,stderr=subprocess.PIPE)
 await_file(gate)
 test('reinstall pause gate keeps schedule and closes manual export',gate.read_text().strip()=='--pause' and cron.exists())
 (d/'wait').unlink(); assert manual.wait(timeout=6)==0 and pause.wait(timeout=6)==0
 run('--resume')
 test('pause resumes after bounded drain, schedule retained',not gate.exists() and cron.exists() and (runtime/'native-catalog-update.status').read_text()=='fail\n')
 run('--set-daily','0')

 assert '"set_setting"' in raw and "params:['name','enabled']" in raw
 assert 'set_setting) dnscrypt_setting_start' in backend
 test('existing ACL and RPC method used, no new privileged endpoint',True)
 # Test BusyBox-compatible lock contract and real contention, with no spin.
 test('BusyBox-contract adapter explicitly rejects util-linux -w',subprocess.run([str(bin/'flock'),'-w','2','9'],env=env,capture_output=True).returncode!=0)
 runtime.mkdir(exist_ok=True)
 env['DNS_MANAGER_CATALOG_WAIT_SECONDS']='2'
 log=d/'flock-args'
 with open(runtime/'native-catalog-schedule.lock','w') as active_lock:
  fcntl.flock(active_lock,fcntl.LOCK_EX)
  before=len(log.read_text().splitlines()); started=time.monotonic()
  run('--set-daily','1',code=1)
  elapsed=time.monotonic()-started
  attempts=log.read_text().splitlines()[before:]
  test('bounded schedule lock timeout uses three nonbusy attempts',1.8<=elapsed<5 and attempts==['-n 9','-n 9','-n 9'])
 # Once the live descriptor is released, ON obtains the lock normally.
 run('--set-daily','1'); run('--set-daily','0')
 test('BusyBox-compatible retry acquires lock after prior FD released',True)


 # Read actual backend status code, not a separately invented status model.
 status_start=backend.index('    daily=0; scheduler=0')
 status_end=backend.index('    for setting in cache',status_start)
 read_status=d/'status-readback'
 read_status.write_text("""json_add_int(){ printf '%s|%s\\n' "$1" "$2"; }; json_add_string(){ json_add_int "$1" "$2"; }"""+chr(10)+backend[status_start:status_end])
 env['CONFIG_DIR']=str(config)
 def actual_status():
  r=subprocess.run(['sh',str(read_status)],env=env,capture_output=True,text=True)
  assert r.returncode==0,(r.returncode,r.stderr)
  return dict(line.split('|',1) for line in r.stdout.splitlines())
 run('--set-daily','1')
 (d/'raw-version').write_text('v4-base')
 run('--daily')
 pending=config/'native-catalog-transaction.pending'
 finger=config/'native-catalog-verified.fingerprint'
 keys=(catalog,finger,success)
 real_mv=shutil.which('mv',path=os.environ['PATH'])
 file(bin/'mv',"""#!/bin/sh
dest="$3"; src="$2"; name=$(basename "$dest")
case "$src" in
 */new.*)
  if [ "$(cat "$LAB/fail-target" 2>/dev/null || :)" = "$name" ]; then
   exec /bin/mv -f "$src" "$dest/not-a-directory"
  fi
 ;;
 */restore.dnscrypt-native-catalog.conf)
  if [ -e "$LAB/rollback-catalog-fail" ]; then
   exec /bin/mv -f "$src" "$dest/not-a-directory"
  fi
 ;;
esac
/bin/mv "$@" || exit $?
case "$src" in
 */new.dnscrypt-native-catalog.conf)
  if [ -e "$LAB/cut-after-catalog" ]; then
   touch "$LAB/cut-reached"
   sleep 20
  fi
 ;;
esac
""")
 for target in ('dnscrypt-native-catalog.conf','native-catalog-verified.fingerprint','native-catalog-daily.success','native-catalog-daily.status'):
  success.write_text('100\n')
  previous={key:key.read_bytes() for key in keys}
  (d/'raw-version').write_text('v4-changed-'+target)
  (d/'randomized').touch()
  (d/'fail-target').write_text(target)
  r=subprocess.run(['sh',str(script),'--daily'],env=env,capture_output=True,text=True)
  assert r.returncode!=0,(target,r.stdout,r.stderr)
  assert 'Not a directory' in r.stderr or 'not a directory' in r.stderr or 'cannot stat' in r.stderr,(target,r.stderr)
  test('late I/O rollback '+target,all(key.read_bytes()==previous[key] for key in keys) and not pending.exists() and actual_status().get('dc_catalog_daily_result')=='fail')
  (d/'fail-target').unlink()
 # An ordinary late rollback error must not claim the old catalogue was saved.
 success.write_text('100\n')
 previous=catalog.read_bytes()
 (d/'raw-version').write_text('v4-rollback-fail'); (d/'rollback-catalog-fail').touch(); (d/'fail-target').write_text('native-catalog-daily.success')
 r=subprocess.run(['sh',str(script),'--daily'],env=env,capture_output=True,text=True)
 assert r.returncode!=0
 st=actual_status()
 test('rollback OS error exposes degraded state and hides unverified timestamp',pending.exists() and catalog.read_bytes()!=previous and st.get('dc_catalog_daily_result')=='degraded' and 'dc_catalog_daily_success' not in st)
 retained_name=pending.read_text().split()[0]
 retained_dir=config/retained_name
 retained_catalog=retained_dir/'old.dnscrypt-native-catalog.conf'
 test('retained original catalogue byte digest after failed rollback',retained_catalog.read_bytes()==previous and (retained_dir/'hash.dnscrypt-native-catalog.conf').read_text().strip()==__import__('hashlib').sha256(previous).hexdigest())
 run('--backup-verified')
 # Deliberately corrupt only this disposable backup fixture, verify rejection,
 # then restore it before the unchanged-backup stress scenarios.
 retained_catalog.write_bytes(previous+b'broken-test')
 run('--backup-verified',code=1)
 retained_catalog.write_bytes(previous)
 run('--backup-verified')
 test('corrupt backup bytes rejected by recorded digest',True)
 backup_ref=pending.read_bytes()
 pending.write_text('../unrelated ignored\n')
 run('--backup-verified',code=1)
 pending.write_bytes(backup_ref)
 test('unsafe pending path rejected without touching original',retained_catalog.read_bytes()==previous)
 retained_snapshot={f.name:f.read_bytes() for f in retained_dir.iterdir() if f.is_file()}
 # Subsequent failures leave the original pending reference and all backups
 # untouched and remove only the explicitly owned recovery scratch.
 for i in range(3):
  (d/'raw-version').write_text('v5-repeat-fail-'+str(i))
  success.write_text('100\n')
  r=subprocess.run(['sh',str(script),'--daily'],env=env,capture_output=True,text=True)
  assert r.returncode!=0
  run('--backup-verified')
  assert pending.read_text().split()[0]==retained_name
  assert {f.name:f.read_bytes() for f in retained_dir.iterdir() if f.is_file()}==retained_snapshot
 test('three repeated recovery failures preserve one original backup and no scratch',len(list(config.glob('.native-catalog-commit.*')))==1 and not (config/'.native-catalog-recovery-stage').exists() and not (runtime/'.native-catalog-recovery-tmp').exists())
 # Second abrupt interruption during recovery, while original remains intact.
 import signal
 (d/'raw-version').write_text('v5-second-cut')
 (d/'randomized').unlink(missing_ok=True)
 (d/'rollback-catalog-fail').unlink(); (d/'fail-target').unlink()
 (d/'cut-after-catalog').touch()
 process=subprocess.Popen(['sh',str(script),'--daily'],env=env,stdout=subprocess.PIPE,stderr=subprocess.PIPE,start_new_session=True)
 await_file(d/'cut-reached')
 os.killpg(process.pid,signal.SIGKILL); process.wait(timeout=5)
 (d/'cut-after-catalog').unlink(); (d/'cut-reached').unlink()
 run('--backup-verified')
 test('second cut preserves original reference and one claimed scratch',pending.read_text().split()[0]==retained_name and {f.name:f.read_bytes() for f in retained_dir.iterdir() if f.is_file()}==retained_snapshot and (config/'native-catalog-recovery.pending').exists())
 (d/'raw-version').write_text('v5-second-cut-retry')
 (d/'fail-target').write_text('native-catalog-daily.status')
 r=subprocess.run(['sh',str(script),'--daily'],env=env,capture_output=True,text=True)
 assert r.returncode!=0
 (d/'fail-target').unlink()
 run('--backup-verified')
 test('recovery after second cut cleans old scratch without altering original',not (config/'native-catalog-recovery.pending').exists() and not (config/'.native-catalog-recovery-stage').exists() and retained_catalog.read_bytes()==previous)
 # A similarly named but unreferenced directory is not owned by Manager.
 foreign=config/'.native-catalog-commit.ZZZZZZ'; foreign.mkdir(); (foreign/'keep').write_text('unrelated fixture')
 run('--daily')
 test('similarly named unreferenced directory untouched',(foreign/'keep').read_text()=='unrelated fixture')
 (foreign/'keep').unlink(); foreign.rmdir()
 test('fresh verified retry heals degraded marker and fingerprint',not pending.exists() and actual_status().get('dc_catalog_daily_result')=='ok' and not retained_dir.exists() and not (config/'native-catalog-recovery.pending').exists())
 # Simulate abrupt termination of only the private child worker/process group,
 # after the actual test filesystem rename and before metadata publication.
 import signal
 (d/'raw-version').write_text('v4-powerloss'); (d/'randomized').touch()
 (d/'cut-after-catalog').touch()
 process=subprocess.Popen(['sh',str(script),'--daily'],env=env,stdout=subprocess.PIPE,stderr=subprocess.PIPE,start_new_session=True)
 await_file(d/'cut-reached')
 os.killpg(process.pid,signal.SIGKILL); process.wait(timeout=5)
 (d/'cut-after-catalog').unlink()
 st=actual_status()
 test('abrupt interruption between catalog and metadata detected',pending.exists() and st.get('dc_catalog_daily_result')=='degraded' and 'dc_catalog_daily_success' not in st)
 run('--daily')
 test('fresh retry after interruption restores coherence',not pending.exists() and actual_status().get('dc_catalog_daily_result')=='ok' and not list(config.glob('.native-catalog-commit.*')))
 # External removal followed by OFF must forget stale ownership, not delete
 # an administrator's later empty root table.
 run('--set-daily','0')
 run('--set-daily','1')
 assert owner.exists()
 cron.unlink()
 run('--set-daily','0')
 assert not owner.exists()
 cron.write_text('')
 run('--set-daily','1'); run('--set-daily','0')
 test('external removal/OFF/foreign empty table preserved',cron.exists() and cron.read_bytes()==b'' and not owner.exists())
 run('--pause')
 test('actual paused state exposed with no active worker',actual_status().get('dc_catalog_daily_gate')=='pause')
 run('--resume')
 run('--quiesce')
 run('--resume',code=1)
 test('unfinished removal stays quiesced',actual_status().get('dc_catalog_daily_gate')=='quiesce')

 # Missing projected ID must be exposed by the real backend logic; the
 # active selected stamp and profile state remain byte-for-byte unchanged.
 state=config/'dnscrypt-profile.state'
 state.write_text('profile=clean\nserver=vanished_test|sdns://ABC\nserver=kept_test|sdns://DEF\n')
 before=state.read_bytes()
 catalog.write_text('kept_test|clean|dnscrypt|Kept|sdns://DEF|any|official\n')
 missing_start=backend.index('    json_add_array dnscrypt_missing_catalog_servers')
 missing_end=backend.index('    json_add_object dnscrypt_server_names',missing_start)
 canonical_start=backend.index('dnscrypt_catalog_canonical_id() {')
 canonical_end=backend.index('# A manually selected server',canonical_start)
 missing_script=d/'missing-readback'
 missing_script.write_text("""json_add_array(){ :; }
json_close_array(){ :; }
json_add_string(){ printf '%s\\n' "$2"; }
"""+backend[canonical_start:canonical_end]+backend[missing_start:missing_end])
 result=subprocess.run(['sh',str(missing_script)],env={**env,'STATE_FILE':str(state),'NATIVE_CATALOG':str(catalog)},capture_output=True,text=True)
 assert result.returncode==0,(result.returncode,result.stderr)
 test('removed selected ID exposed while selected stamps unchanged',result.stdout.splitlines()==['vanished_test'] and state.read_bytes()==before)
