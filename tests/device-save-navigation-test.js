'use strict';
const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm');
const source=fs.readFileSync('dns-manager-luci.sh','utf8');
const start=source.indexOf('function refreshDeviceDnsPanels('),end=source.indexOf('function slotOptionsForCatalog(',start);
assert(start>=0&&end>start);
const turn=()=>new Promise(resolve=>setImmediate(resolve));
async function run(){
  const oldRoot={},newRoot={},state={deviceDnsDrafts:{test:['1']}};
  const window={dmCurrentRoot:oldRoot,dmState:{dnscrypt_engine:'dnsproxy',dnsproxy_revision:'rev'}};
  let finishSave,finishInventory,calls=0,rendered=[];
  const ctx=vm.createContext({state,window,currentRoute:()=> 'network',setAction(){},localOperationFeedback(){},
    renderDeviceDns:r=>rendered.push(r),withRpcError:(s,e)=>s+e.message,awaitSettingResult:r=>r,
    callSetDeviceDns:(id,slots)=>{calls++;assert.equal(slots,'dp:rev:1');return new Promise(resolve=>finishSave=resolve);},
    callLanDevices:()=>new Promise(resolve=>finishInventory=resolve)});
  vm.runInContext(source.slice(start,end),ctx);
  const controls={querySelectorAll:()=>[{checked:true,value:'1',getAttribute:()=> '1'}]};
  ctx.saveDeviceDns('test',controls,oldRoot);
  assert(state.busy);window.dmCurrentRoot=newRoot;
  state.deviceDnsDrafts.test=['2'];
  ctx.saveDeviceDns('test',controls,newRoot);
  assert.equal(calls,1,'second save must be blocked while first is pending');
  finishSave({ok:true});await turn();
  assert.deepEqual(state.deviceDnsDrafts.test,['2'],'newer draft must survive old completion');
  assert(state.lanDevicesLoading);assert(!state.busy);
  ctx.saveDeviceDns('test',controls,newRoot);assert.equal(calls,1,'save must wait for readback');
  finishInventory({ok:true,devices:[{assigned_slots:'1'}]});await turn();
  assert(!state.lanDevicesLoading&&!state.deviceInventoryStale);
  assert.equal(window.dmLanDevices.devices[0].assigned_slots,'1');
  assert.equal(rendered.at(-1),newRoot,'readback must target current root');
  console.log('OK: device save pending across navigation, duplicate blocked, newer draft retained, readback uses current root');
}
async function failedReadback(){
  const oldRoot={},newRoot={},draft=['2'],state={deviceDnsDrafts:{test:draft}};
  const window={dmCurrentRoot:oldRoot,dmState:{dnscrypt_engine:'dnsproxy',dnsproxy_revision:'rev'}};
  let rejectSave,rejectInventory,calls=0,feedback=[];
  const ctx=vm.createContext({state,window,currentRoute:()=> 'network',setAction(){},localOperationFeedback:(...x)=>feedback.push(x),
    renderDeviceDns(){},withRpcError:(s,e)=>s+e.message,awaitSettingResult:r=>r,
    callSetDeviceDns:()=>{calls++;return new Promise((ok,fail)=>rejectSave=fail)},callLanDevices:()=>new Promise((ok,fail)=>rejectInventory=fail)});
  vm.runInContext(source.slice(start,end),ctx);
  const controls={querySelectorAll:()=>[{checked:true,value:'2',getAttribute:()=> '1'}]};
  ctx.saveDeviceDns('test',controls,oldRoot);window.dmCurrentRoot=newRoot;rejectSave(Error('transport'));await turn();
  assert(!state.busy);assert.equal(state.deviceDnsDrafts.test,draft);assert(state.deviceInventoryStale);assert.equal(feedback.at(-1)[2],'error');
  ctx.saveDeviceDns('test',controls,newRoot);assert.equal(calls,1,'failed mutation requires fresh inventory');
  const readback=ctx.refreshDeviceDnsPanels(newRoot,true);await turn();rejectInventory(Error('offline'));await readback;
  assert(state.deviceInventoryStale&&!state.lanDevicesLoading);ctx.saveDeviceDns('test',controls,newRoot);assert.equal(calls,1,'failed inventory must keep save blocked');
  console.log('OK: failed device save after navigation preserves draft and blocks retry until valid inventory');
}
run().then(failedReadback).catch(e=>{console.error(e);process.exitCode=1;});
