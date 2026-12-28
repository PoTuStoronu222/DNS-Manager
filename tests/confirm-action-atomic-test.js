'use strict';
const fs=require('node:fs'),vm=require('node:vm'),assert=require('node:assert/strict');
const src=fs.readFileSync(process.argv[2]||'dns-manager-luci.sh','utf8');
function slice(a,b){const i=src.indexOf(a),j=src.indexOf(b,i+1);assert(i>=0&&j>i,a);return src.slice(i,j);}
const btn=slice('function btn(label,cls,fn,extra)','function row(label,node)');
const code=slice('var dmModalGeneration=0;','function pendingSettingChoice(');
function make(reduced){
 let visible=false,hideCount=0,callbacks=[],buttons=[];
 let classes=new Set();const backdrop=new Set(),props=new Map();
 const list=set=>({contains:x=>set.has(x),add:(...xs)=>xs.forEach(x=>set.add(x)),remove:(...xs)=>xs.forEach(x=>set.delete(x))});
 const overlay={id:'modal_overlay',classList:list(backdrop),style:{setProperty:(k,v)=>props.set(k,v),removeProperty:k=>props.delete(k)},contains:()=>false};
 const makeModal=()=>({parentElement:overlay,inert:false,getClientRects:()=>visible?[{}]:[],classList:list(classes)});
 let modal=makeModal();
 const c={E:(tag,attrs,children)=>({tag,attrs,children}),row:(label,node)=>({label,node}),document:{querySelector:s=>s==='#modal_overlay'?overlay:s.endsWith('.dm-animated-dialog')&&!classes.has('dm-animated-dialog')?null:modal},
 window:{matchMedia:()=>({matches:reduced}),getComputedStyle:()=>({opacity:'.4'}),setTimeout:fn=>callbacks.push(fn)},
 ui:{showModal:(_title,children)=>{visible=true;buttons=children[1].children;},hideModal:()=>{visible=false;hideCount++;}}};
 vm.createContext(c);vm.runInContext(btn+code,c);
 return {c,modal,remount:()=>{classes=new Set();modal=makeModal();visible=false;},buttons:()=>buttons,flush:()=>{for(const cb of callbacks.splice(0))cb()},visible:()=>visible,hideCount:()=>hideCount};
}
function click(button){button.attrs.click.call({getAttribute:()=>null},{preventDefault(){}});}
const failures=[];
function check(name,fn){try{fn();console.log('PASS',name);}catch(e){failures.push(name);console.log('FAIL',name,e.message);}}
for(const reduced of [false,true]){
 for(const action of ['primary','cancel','alternative','stale','external-hide']){
  check((reduced?'reduced':'animated')+' '+action,()=>{
   const h=make(reduced);let first=0,other=0,second=0;
   h.c.confirmAction('first',[],()=>first++,'Apply',true,{label:'Alternative',select:()=>other++});
   const [cancel,alt,apply]=h.buttons();
   // Invoke queued/replayed callbacks directly, not a physical pointer test.
   if(action==='primary'){click(apply);click(apply);click(alt);assert.equal(first,1);assert.equal(other,0);}
   else if(action==='cancel'){click(cancel);click(apply);click(alt);assert.equal(first+other,0);}
   else if(action==='alternative'){click(alt);click(alt);click(apply);assert.equal(other,1);assert.equal(first,0);}
   else if(action==='stale'){
    h.c.confirmAction('second',[],()=>second++,'Apply');
    const fresh=h.buttons().at(-1);click(apply);click(alt);click(cancel);
    assert.equal(first+other,0);assert(h.visible());click(fresh);assert.equal(second,1);
   }else{h.c.hideDnsModal();click(apply);click(alt);assert.equal(first+other,0);}
   h.flush();assert(!h.visible(),'selected/cancelled dialog closes');
   // The next independent modal must be usable; replays of the old modal
   // cannot block it, close it or run a previous callback.
   const oldFirst=first,oldOther=other;let freshCount=0;
   h.c.confirmAction('fresh after close',[],()=>freshCount++,'Apply');
   const fresh=h.buttons().at(-1);click(apply);click(alt);click(cancel);
   assert.equal(first,oldFirst);assert.equal(other,oldOther);assert(h.visible());
   click(fresh);h.flush();assert.equal(freshCount,1);assert(!h.visible());
  });
 }
}


for(const reduced of [false,true]){
 check((reduced?'reduced':'animated')+' navigation remount fresh modal',()=>{
  const h=make(reduced);let stale=0,fresh=0;
  h.c.confirmAction('old page',[],()=>stale++,'Apply');
  const oldApply=h.buttons().at(-1);
  // Mock route exit/back-forward with old dismissal timer still queued.
  h.c.hideDnsModal();h.remount();
  h.c.confirmAction('new page',[],()=>fresh++,'Apply');
  const newApply=h.buttons().at(-1);h.flush();
  assert(h.visible(),'old exit timer cannot close remounted page modal');
  click(oldApply);assert.equal(stale,0);assert(h.visible());
  click(newApply);h.flush();assert.equal(fresh,1);assert(!h.visible());
 });
}
// Exercise real profile/reset callbacks while another job acquires ownership
// after confirmation is displayed; mock confirmation solely to isolate guards.
function makeActions(){
 const calls=[],confirmations=[],finishes=[];
 const state={busy:false,jobRunning:false,pageNotice:{}};
 const c={state,window:{dmState:{dnscrypt_engine:'https-dns-proxy',profile:'clean',doh:'yes'}},activeProfileId:()=> 'clean',activeProfileLabel:()=> 'clean',profileName:x=>x,dnscryptGoal:x=>x,
 confirmAction:(_title,_rows,cb)=>confirmations.push(cb),renderProfiles(){},renderDoH(){},setAction(){},refresh(){return Promise.resolve()},awaitSettingResult:x=>x,pollJob(){},withRpcError:(x,e)=>x+e,
 callProfile:x=>{calls.push(['profile',x]);return new Promise(resolve=>finishes.push(resolve));},callResetDns:x=>{calls.push(['reset',x]);return new Promise(resolve=>finishes.push(resolve));}};
 vm.createContext(c);
 vm.runInContext(slice('function dnsEnginePresentation(st){','function renderOverviewLoading(root){')+slice('function resetDnsCore(root,mode){','function setRegional(')+slice('function applyProfile(name,root,confirmed){','function awaitSettingResult('),c);
 return {c,state,calls,confirmations,finishes};
}
for(const action of ['profile','reset']){
 for(const lock of ['busy','jobRunning','statusError','statusFromCache']){
  check(action+' late competing '+lock,()=>{
   const h=makeActions();
   if(action==='profile')h.c.applyProfile('family',{},false);else h.c.resetDnsCore({},'disable');
   assert.equal(h.confirmations.length,1);h.state[lock]=true;h.confirmations[0]();
   assert.equal(h.calls.length,0);assert(h.state[lock]);
  });
 }
 check(action+' normal accepted',()=>{
  const h=makeActions();
  if(action==='profile')h.c.applyProfile('family',{},false);else h.c.resetDnsCore({},'disable');
  h.confirmations[0]();assert.equal(h.calls.length,1);
 });
}
for(const action of ['profile','reset']){
 for(const mode of ['statusError','statusFromCache','unknown']){
  check(action+' direct blocked '+mode,()=>{
   const h=makeActions();
   if(mode==='unknown')h.c.window.dmState={ok:true};else h.state[mode]=true;
   if(action==='profile')h.c.applyProfile('family',{},true);else h.c.resetDnsCore({},'disable');
   assert.equal(h.calls.length,0);assert.equal(h.confirmations.length,0);
  });
 }
 check(action+' late malformed state then fresh stopped state',()=>{
  const h=makeActions();
  const open=()=>action==='profile'?h.c.applyProfile('family',{},false):h.c.resetDnsCore({},'disable');
  open();assert.equal(h.confirmations.length,1);
  h.c.window.dmState={ok:true,dnscrypt_engine:'unexpected',engine_installed:1};
  h.confirmations[0]();assert.equal(h.calls.length,0);
  h.c.window.dmState={dnscrypt_engine:'https-dns-proxy',profile:'clean',doh:'no'};
  open();assert.equal(h.confirmations.length,2);
  h.confirmations[1]();assert.equal(h.calls.length,1);
 });
}
for(const action of ['profile','reset']){
 for(const [label,next] of [['none',{engine_installed:0}],['AdGuard',{dnscrypt_engine:'dnsproxy',dnsproxy_running:1}],['DNSCrypt',{dnscrypt_engine:'dnscrypt-proxy2',dnscrypt_running:1}]]){
  check(action+' late engine change '+label+' then fresh stopped',()=>{
   const h=makeActions(),open=()=>action==='profile'?h.c.applyProfile('family',{},false):h.c.resetDnsCore({},'disable');
   open();assert.equal(h.confirmations.length,1);h.c.window.dmState=next;
   h.confirmations[0]();assert.equal(h.calls.length,0);
   h.c.window.dmState={dnscrypt_engine:'https-dns-proxy',profile:'clean',doh:'no'};
   open();assert.equal(h.confirmations.length,2);h.confirmations[1]();assert.equal(h.calls.length,1);
  });
  if(label!=='DNSCrypt')check(action+' direct blocked '+label,()=>{
   const h=makeActions();h.c.window.dmState=next;
   if(action==='profile')h.c.applyProfile('family',{},true);else h.c.resetDnsCore({},'disable');
   assert.equal(h.calls.length,0);assert.equal(h.confirmations.length,0);
  });
 }
}
for(const action of ['profile','reset'])check(action+' late DNSCrypt to HTTPS, then confirmed stopped DNSCrypt',()=>{
 const h=makeActions(),open=()=>action==='profile'?h.c.applyProfile('family',{},false):h.c.resetDnsCore({},'disable');
 h.c.window.dmState={dnscrypt_engine:'dnscrypt-proxy2',dnscrypt_running:1};
 open();assert.equal(h.confirmations.length,1);
 h.c.window.dmState={engine_installed:1,doh:'yes'};h.confirmations[0]();assert.equal(h.calls.length,0);
 h.c.window.dmState={dnscrypt_engine:'dnscrypt-proxy2',dnscrypt_running:0};
 open();assert.equal(h.confirmations.length,2);h.confirmations[1]();assert.equal(h.calls.length,1);
});
check('direct profile blocked by running job',()=>{
 const h=makeActions();h.state.jobRunning=true;h.c.applyProfile('family',{},true);assert.equal(h.calls.length,0);
});
check('reset not opened while job running',()=>{
 const h=makeActions();h.state.jobRunning=true;h.c.resetDnsCore({},'disable');assert.equal(h.confirmations.length,0);
});

(async()=>{
 const turn=()=>new Promise(setImmediate);
 for(const action of ['profile','reset']){
  async function freshAfter(mode){
   const h=makeActions();
   const open=()=>action==='profile'?h.c.applyProfile('family',{},false):h.c.resetDnsCore({},'disable');
   if(mode==='after-success'){
    open();h.confirmations.at(-1)();assert.equal(h.calls.length,1);assert(h.state.busy);
    h.finishes[0]({ok:true});await turn();assert(!h.state.busy);
   }else{
    open();h.state[mode]=true;h.confirmations.at(-1)();assert.equal(h.calls.length,0);
    h.state[mode]=false;
   }
   const expected=mode==='after-success'?2:1;
   open();h.confirmations.at(-1)();assert.equal(h.calls.length,expected);
   h.finishes.at(-1)({ok:true});await turn();assert(!h.state.busy);
  }
  for(const mode of ['after-success','busy','jobRunning','statusError','statusFromCache']){
   const name=action+' later independent after '+mode;
   try{await freshAfter(mode);console.log('PASS',name);}
   catch(e){failures.push(name);console.log('FAIL',name,e.message);}
  }
 }
 const code=slice('function dmRpc(o){','var callStatus');
 const requests=[];
 for(const test of [
  {name:'object-not-found retries',outcomes:['Object not found','Object not found','OK'],count:3,ok:true},
  {name:'bounded object-not-found',outcomes:Array(7).fill('Object not found'),count:7,ok:false},
  {name:'transport error no mutation retry',outcomes:['Connection lost','OK'],count:1,ok:false},
  {name:'timeout no blind mutation retry',outcomes:['Timeout','OK'],count:1,ok:false}]){
   let i=0,timers=0;
   const c={rpc:{declare:()=>function(...args){requests.push(args);const value=test.outcomes[i++];return value==='OK'?Promise.resolve({ok:true}):Promise.reject(new Error(value));}},setTimeout:fn=>{timers++;fn();}};
   vm.createContext(c);vm.runInContext(code,c);let ok=false;
   try{ok=(await c.dmRpc({method:'fixture'})('x','y')).ok===true;}catch(e){}
   check(test.name,()=>{assert.equal(i,test.count);assert.equal(ok,test.ok);assert.equal(timers,i-1);});
 }
 assert(requests.every(x=>x[0]==='x'&&x[1]==='y'));
 console.log('cases='+ (10+4+12+8+12+2+10) +' failed='+failures.length);
 if(failures.length)process.exitCode=1;
})().catch(e=>{console.error(e);process.exitCode=1;});
