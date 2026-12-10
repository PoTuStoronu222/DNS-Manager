#!/usr/bin/env python3
"""Exercise the actual update functions against a disposable executable, never /usr/bin."""
from pathlib import Path
import json
import os
import subprocess
import tempfile

root = Path(__file__).resolve().parent.parent
luci = (root / "dns-manager-luci.sh").read_text()
fn = luci[luci.index("update_manager_json() ("):luci.index("update_json() {", luci.index("update_manager_json() ("))]
core = (root / "dns-manager.sh").read_text()
auto = core[core.index("auto_update_manager() {"):core.index("# ==========================================\nlog_msg()")]
old = '#!/bin/sh\nVERSION="4.51.13"\ncase "$1" in\n__watchdog-migrate)\n exit 0;;\nesac\n'
new = old.replace("4.51.13", "4.51.14")
stubs = r'''
MANAGER_PATH="$LAB/dns-manager"
STATE_DIR="$LAB/run"
DM_SOURCE_BASE=fixture
manager_version(){ sed -n 's/^VERSION="\([^"]*\)"$/\1/p' "$MANAGER_PATH"; }
acquire_runtime_lock(){ mkdir -p "$1"; }
release_runtime_lock(){ rmdir "$1"; }
json_error(){ printf '{"ok":false}'; }
json_quote(){ printf '"%s"' "$1"; }
fetch_raw_url(){
  [ "$CASE" != fetch-fail ] || { printf 'partial' > "$1"; return 1; }
  command cp "$LAB/input" "$1"
}
version_gt(){ printf 1; }
cp(){
  if [ "$CASE" = copy-fail ]; then
    for last do :; done
    printf 'partial' > "$last"
    return 1
  fi
  command cp "$@"
}
mv(){
  if [ "$CASE" = rename-fail ] && [ "$2" = "$MANAGER_PATH.manager-update-new" ]; then return 1; fi
  command mv "$@"
}
'''
for mode in ("success", "same", "copy-fail", "rename-fail", "fetch-fail", "syntax-fail", "migration-fail", "recover"):
 with tempfile.TemporaryDirectory() as d:
  p=Path(d)
  manager=p/"dns-manager"
  manager.write_text(old)
  manager.chmod(0o755)
  text=old if mode=="same" else new
  if mode=="syntax-fail": text+="if ;\n"
  if mode=="migration-fail": text=text.replace("exit 0;;","exit 1;;")
  if mode=="recover":
   (p/"dns-manager.manager-update-prev").write_text(old)
   (p/"dns-manager.manager-update-prev").chmod(0o755)
   manager.write_text("partial")
   (p/"dns-manager.manager-update-copy").write_text("stale")
   (p/"dns-manager.manager-update-new").write_text("stale")
  (p/"input").write_text(text)
  env={**os.environ,"CASE":mode,"LAB":d}
  args=["sh","-c",stubs+fn+"\nupdate_manager_json"]
  first=json.loads(subprocess.check_output(args,env=env,text=True))
  if mode in ("success","recover","same"):
   assert first["ok"] and first["updated"] == (mode!="same"), (mode,first)
  else: assert not first["ok"], (mode,first)
  assert manager.read_text()==(new if mode in ("success","recover") else old), mode
  assert sorted(x.name for x in p.iterdir())==["dns-manager","input","run"],mode
  assert list((p/"run").iterdir())==[], mode
  if mode in ("success","recover"):
   result=json.loads(subprocess.check_output(args,env=env,text=True))
   assert result["ok"] and not result["updated"] and sorted(x.name for x in p.iterdir())==["dns-manager","input","run"]
for mode in ("success","copy-fail","current","backup-pending"):
 with tempfile.TemporaryDirectory() as d:
  p=Path(d)
  target=p/"dns-manager"
  target.write_text(old)
  target.chmod(0o755)
  (p/"input").write_text(old if mode=="current" else new)
  if mode=="backup-pending": (p/"dns-manager.manager-update-prev").write_text(old)
  runner=stubs+r'''
VERSION=4.51.13
AUTO_UPDATE=1
AUTO_UPDATE_CHECK_MAX_AGE=100
AUTO_UPDATE_LAST_CHECK_FILE="$LAB/last"
UPDATE_URL=fixture
acquire_auto_update_lock(){ return 0; }
release_auto_update_lock(){ :; }
log_msg(){ :; }
file_hash(){ cksum "$1" | awk '{print $1}'; }
_ver_newer(){ return 0; }
curl(){
 while [ "$#" -gt 0 ]; do
   if [ "$1" = -o ]; then command cp "$LAB/input" "$2"; return; fi
   shift
 done
 return 1
}
'''+auto+'\nDNS_MANAGER_FORCE_UPDATE=1 DNS_MANAGER_UPDATE_NO_EXEC=1 auto_update_manager --force\nprintf "%s" "$AUTO_UPDATE_RESULT"\n'
  result=subprocess.check_output(["sh","-c",runner,str(target)],env={**os.environ,"LAB":d,"CASE":mode},text=True)
  assert result=={"success":"updated","copy-fail":"failed","current":"current","backup-pending":"failed"}[mode],(mode,result)
  assert target.read_text()==(new if mode=="success" else old),mode
  assert not (p/"dns-manager.auto-update-new").exists(),mode
print("core update: 12 atomicity, rollback and cleanup scenarios passed")
