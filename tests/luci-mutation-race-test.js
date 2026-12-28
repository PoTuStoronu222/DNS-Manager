'use strict';
const assert = require('node:assert/strict');
const vm = require('node:vm');
const src = require('node:fs').readFileSync('dns-manager-luci.sh','utf8');
function part(a,b){
  const i=src.indexOf('function '+a+'('), end=src.indexOf('function '+b+'(',i+1);
  assert(i>0 && end>i);
  return src.slice(i,end);
}
const turn=()=>new Promise(done=>setImmediate(done));
async function mutations(){
  const state={}, response={name:'set_cache',run_id:'other',started:1,finished:2,
    status:'done',result:'ok',output:'{"ok":true}'};
  const ctx=vm.createContext({state,window:{setTimeout},callJob:async()=>response});
  vm.runInContext(part('awaitSettingResult','setSetting'),ctx);
  const reply={ok:true,job:'action',name:'set_device_dns',run_id:'first'};
  await assert.rejects(ctx.awaitSettingResult(reply),/результат|Результат/);
  response.name=reply.name;
  await assert.rejects(ctx.awaitSettingResult(reply),/результат|Результат/);
  assert(!state.seenFeedbackJobs);
  response.run_id=reply.run_id;
  assert((await ctx.awaitSettingResult(reply)).ok);
  assert.equal(Object.keys(state.seenFeedbackJobs).length,1);
}
async function devices(){
  const state={deviceDnsDrafts:{test:['1']},lanDevicesMessageType:'ok'};
  const root={},window={dmState:{},dmCurrentRoot:root};
  let save, refresh, calls=0;
  const ctx=vm.createContext({state,window,setAction(){},rootAlive:()=>true,
    renderDeviceDns(){},localOperationFeedback(){},withRpcError:(s,e)=>s+e.message,
    awaitSettingResult:r=>r,
    callSetDeviceDns(){calls++;return new Promise(ok=>{save=ok;});},
    callLanDevices:()=>new Promise((ok,fail)=>{refresh=fail;})});
  vm.runInContext(part('refreshDeviceDnsPanels','slotOptionsForCatalog'),ctx);
  const controls={querySelectorAll:()=>[{checked:true,value:'1',getAttribute:()=> '1'}]};
  state.lanDevicesLoading=true;
  ctx.saveDeviceDns('test',controls,root);
  assert.equal(calls,0);
  state.lanDevicesLoading=false;
  ctx.saveDeviceDns('test',controls,root);
  assert.equal(calls,1);
  state.deviceDnsDrafts.test=['2'];
  save({ok:true});await turn();
  assert.deepEqual(state.deviceDnsDrafts.test,['2']);
  ctx.saveDeviceDns('test',controls,root);
  assert.equal(calls,1);
  refresh(new Error('timeout'));await turn();
  assert.equal(state.lanDevicesMessageType,'error');
  assert(!state.busy&&!state.lanDevicesLoading);
}
async function inventory(){
  const state={}, root={}, current={};
  const window={dmCurrentRoot:root,dmState:{},dmLanDevices:{ok:true,devices:[{id:'prior'}]}};
  const pending=[], renders=[];
  const ctx=vm.createContext({state,window,withRpcError:(s,e)=>s+e.message,
    renderDeviceDns:r=>renders.push(r),
    callLanDevices:()=>new Promise((ok,fail)=>{pending.push({ok,fail});})});
  vm.runInContext(part('refreshDeviceDnsPanels','slotOptionsForCatalog'),ctx);
  const update=()=>ctx.refreshDeviceDnsPanels(root,true);
  const manual=update();await turn();
  assert.equal(state.lanDevicesMessageType,'info');
  assert.equal(state.lanDevicesLoading,true);
  await update();
  assert.equal(pending.length,1);
  window.dmCurrentRoot=current;
  pending.shift().ok({ok:true,devices:[{id:'new'}]});await manual;
  assert.equal(renders.pop(),current);
  assert.equal(state.lanDevicesMessageType,'ok');
  for(const invalid of [{}, {ok:true}, {ok:false,devices:[]}, {ok:true,devices:'wrong'}]){
    const afterSave=ctx.refreshDeviceDnsPanels(root);await turn();
    pending.shift().ok(invalid);await afterSave;
    assert.equal(window.dmLanDevices.devices[0].id,'new');
    assert.equal(state.lanDevicesMessageType,'error');
    assert(!state.lanDevicesLoading);
  }
  const empty=update();await turn();
  pending.shift().ok({ok:true,devices:[]});await empty;
  assert.equal(state.lanDevicesMessageType,'warn');
  for(const reject of [false,true]){
    const stale=update();await turn();
    state.deviceRequest++;state.lanDevicesLoading=false;
    const latest=update();await turn();
    const renderCount=renders.length;
    const old=pending.shift();
    if(reject)old.fail(Error('obsolete'));else old.ok({ok:true,devices:[{id:'obsolete'}]});
    await stale;
    assert.equal(renders.length,renderCount);
    assert.equal(state.lanDevicesLoading,true);
    assert.equal(state.lanDevicesMessageType,'info');
    assert.notEqual(window.dmLanDevices.devices[0]?.id,'obsolete');
    pending.shift().ok({ok:true,devices:[{id:'latest'}]});await latest;
    assert.equal(window.dmLanDevices.devices[0].id,'latest');
  }
  const afterSave=ctx.refreshDeviceDnsPanels(root);await turn();
  pending.shift().ok({ok:true,devices:[]});await afterSave;
  assert.equal(state.lanDevicesMessage,'');
  assert.equal(state.lanDevicesMessageType,'');
  ctx.callLanDevices=()=>{throw Error('transport');};
  await update();
  assert.match(state.lanDevicesMessage,/transport/);
  assert(!state.lanDevicesLoading);
}
async function deviceCache(){
  const root={},store={},state={pageNotice:{},deviceDnsDrafts:{test:['2']}};
  const st={ok:true,slots:[{slot:1},{slot:2}]};
  const window={dmState:st,dmCurrentRoot:root};
  let calls=0,reply={ok:true,devices:[{mac:'test',assigned_slots:'1'}]};
  const ctx=vm.createContext({state,window,currentRoute:()=> 'devices',
    session:{setLocalData:(k,v)=>{store[k]=v;},getLocalData:k=>store[k]},
    setAction(){},localOperationFeedback(){},renderDeviceDns(){},
    withRpcError:(s,e)=>s+e.message,awaitSettingResult:r=>r,
    callSetDeviceDns:async()=>{calls++;return {ok:true};},
    callLanDevices:async()=>reply,callDohStatus:async()=>st});
  vm.runInContext(part('routeStatusCall','cachedHeaderStatus')+part('refreshDeviceDnsPanels','slotOptionsForCatalog'),ctx);
  const save=()=>ctx.saveDeviceDns('test',{querySelectorAll:()=>[{checked:true,value:'2',getAttribute:()=> '1'}]},root);
  await ctx.ensureStatusPromise('devices');
  assert.equal(window.dmRouteCache.devices.aux.devices.devices[0].assigned_slots,'1');
  reply={ok:true,devices:[{mac:'test',assigned_slots:'2'}]};
  save();await turn();
  assert.equal(window.dmLanDevices.devices[0].assigned_slots,'2');
  for(const persisted of [false,true]){
    if(persisted)window.dmRouteCache=undefined;
    const cached=ctx.cachedRouteStatus('devices');
    assert(cached&&cached.__dmCacheFresh);
    assert.equal(window.dmLanDevices.devices[0].assigned_slots,'2','stale inventory after back navigation');
  }
  reply={ok:true,devices:'invalid'};
  save();await turn();
  save();await turn();
  assert.equal(calls,2,'resave before readback');
  assert(!ctx.cachedRouteStatus('devices'));
  await ctx.ensureStatusPromise('devices');
  assert(!ctx.cachedRouteStatus('devices'));
  assert(!window.dmLanDevices?.ok||Array.isArray(window.dmLanDevices.devices));
  save();await turn();
  assert.equal(calls,2);
  reply={ok:true,devices:[]};
  await ctx.refreshDeviceDnsPanels(root,true);
  assert(!state.deviceInventoryStale);
  save();await turn();
  assert.equal(calls,3);
}
async function checks(){
  const state={}, root={}, st={dnscrypt_engine:'dnsproxy',dnsproxy_revision:'abc'};
  let finish;
  const ctx=vm.createContext({state,window:{dmState:st,dmCurrentRoot:root},rootAlive:()=>true,
    E:(tag,attrs,children)=>({tag,attrs,children}),
    btn:(title,style,fn)=>({title,fn}),callSystemDnsTest:()=>new Promise(ok=>{finish=ok;})});
  vm.runInContext(part('dnsproxyHealthControls','dnsproxyEditor'),ctx);
  const mount=()=>ctx.dnsproxyHealthControls(root,st,false).children;
  const first=mount();
  first[2].children[0].fn();
  const second=mount();
  assert(second[2].children[0].disabled);
  const now=Math.floor(Date.now()/1000);
  finish({ok:true,output:'previous success',dnsproxy_health_time:now-1,dnsproxy_health_result:'ok'});
  await turn();
  assert(!second[2].children[0].disabled);
  assert.equal(second[1].textContent,'previous success');
  Object.assign(st,{dnsproxy_health_time:now,dnsproxy_health_result:'failed',dnsproxy_health_reason:'proxy'});
  assert.match(mount()[1].textContent,/не ответил/);
}
async function engineIdentity(){
  for(const id of ['other',null,undefined,'requested']){
    const state={busy:true,dpDraft:{custom:true}}, root={};
    let applied=false,cleared=false;
    const ctx=vm.createContext({state,window:{dmState:{},dmCurrentRoot:root},
      clearEngineUiState(){cleared=true;},engineJobNotice:(j,ok)=>{applied=ok;},
      refresh(){},watchNativeCatalog(){},renderDnscryptDiagnostic(){},
      callJob:async()=>({ok:true,run_id:id,status:'done',result:'ok'})});
    vm.runInContext(part('watchEngine','resumeEngine'),ctx);
    ctx.watchEngine(root,{run_id:'requested'});await turn();
    assert.equal(applied,id==='requested','accepted a different engine job');
    assert.equal(cleared,applied);
    assert.equal(!!state.dpDraft,!applied);
    if(!applied)assert.match(state.engineNotice,/не подтверждён/i);
    assert(!state.busy&&!state.engineWatching);
  }
}
async function engine(){
  for(const route of ["slots","catalog"])for(const timeout of [false,true]){
    let slots=0,polls=0;
    const state={busy:true,engineNoticeScope:'dp-routes'},root={};
    const ctx=vm.createContext({state,window:{dmCurrentRoot:root,dmState:{},setTimeout:fn=>setImmediate(fn)},
      rootAlive:()=>true,currentRoute:()=>route,renderCatalog:()=>{if(route==='catalog')slots++;},renderSlots:()=>{if(route==='slots')slots++;},renderDoH(){},
      callJob:async()=>{polls++;if(timeout&&polls<500)return {status:'running'};throw Error('offline');}});
    vm.runInContext(part('watchEngine','resumeEngine')+part('renderDnscryptDiagnostic','dnscryptDiagnosticView'),ctx);
    ctx.watchEngine(root);
    for(let i=0;i<520&&state.busy;i++)await turn();
    assert(!state.busy&&!state.engineWatching&&state.engineNoticeType==='error');
    assert(slots>0&&polls<500);
  }
}
(async()=>{
  let failed=false;
  for(const check of [mutations,devices,inventory,deviceCache,checks,engineIdentity,engine]){
    try{await check(); console.log('OK:',check.name);}
    catch(err){failed=true;console.error('FAIL:',check.name,err.message);}
  }
  if(failed)process.exitCode=1;
})();
