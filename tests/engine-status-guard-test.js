'use strict';
const fs=require('fs'),vm=require('vm'),assert=require('assert/strict');
const src=fs.readFileSync(process.argv[2],'utf8');
let failed=0,passed=0;
function test(name,fn){try{fn();console.log('PASS '+name);passed++;}catch(e){console.log('FAIL '+name+': '+e.message);failed++;}}
function part(a,b){const x=src.indexOf(a),y=src.indexOf(b,x);assert(x>=0&&y>x);return src.slice(x,y)}
const code=part('function dnsEnginePresentation(st){','function renderOverviewLoading(root){')+part('function profileTiles(group,','function foldSection(')+part('function savedSlotOrder(st){','function slotOrderControls(')+part('function renderSlots(root,st){','function deviceListHead(');
function check(st,stateExtra={}){
 const buttons=[], events=[];
 function E(tag,attrs={},children){return {tag,attrs,children,items:[],appendChild(v){this.items.push(v)},addEventListener(){},querySelector(){return null}}}
 function btn(label,cls,fn,attrs={}){const b={label,attrs,click:fn};buttons.push(b);return b}
 const rootPanel=E('root'),root={querySelector:()=>rootPanel,querySelectorAll:()=>[]};
 const state={busy:false,jobRunning:false,statusFromCache:false,pageNotice:{},...stateExtra};
 const ctx=vm.createContext({E,btn,state,card:(title,items)=>({title,items}),foldSection:(_id,title,items)=>({title,items}),badge:()=>({}),PROFILE:['bypass','clean','security','privacy','adblock','family'].map(x=>[x,x]),activeProfileId:()=>'',activeProfileLabel:()=>'',stripAnsi:x=>x,slotLabel:x=>x,stateBadge:()=>({}),slotOrderControls:()=>({}),attachSlotDrag:()=>{},openSlotPicker:()=>events.push('mock picker'),resetDnsCore:()=>events.push('mock reset'),dnsproxyRoutes:()=>({}),dnsproxyEditor:()=>({}),resumeEngine:()=>{},dnscryptPoolDraft:()=>({items:[],base:''}),dnscryptOptionsChanged:()=>false,dnscryptOptionsControls:()=>({}),dnsPoolInfo:()=>({}),dnscryptPoolRows:()=>({}),window:{location:{}},root,st});
 vm.runInContext(code,ctx);
 const status=ctx.dnsEnginePresentation(st);
 ctx.renderProfiles(root,st);
 const profiles=buttons.slice();
 ctx.renderSlots(root,st);
 const slots=buttons.slice(profiles.length);
 const reset=profiles.find(b=>b.label==='Отключить защищённый DNS');
 const pick=slots.find(b=>b.label==='Выбрать');
 // Invoke only mock callbacks when rendered enabled, not real RPC.
 if(reset&&!reset.attrs.disabled)reset.click();
 if(pick&&!pick.attrs.disabled)pick.click();
 return {status:status.status,profiles:profiles.length,enabledProfiles:profiles.filter(b=>!b.attrs.disabled).length,slotButtons:slots.length,enabledSlots:slots.filter(b=>!b.attrs.disabled).length,events};
}
const slot={slot:'1',id:'',name:'',port:0};
for(const [name,st,state] of [
 ['confirmed none',{engine_installed:0,slots:[slot]},{}],
 ['unknown missing',{ok:true,slots:[slot]},{}],
 ['unknown malformed package',{ok:true,engine_installed:'invalid',slots:[slot]},{}],
 ['unknown explicit engine',{ok:true,dnscrypt_engine:'unexpected',engine_installed:1,slots:[slot]},{}],
 ['unknown running',{ok:true,engine_installed:1,slots:[slot]},{}],
 ['confirmed stopped',{ok:true,engine_installed:1,doh:'no',slots:[slot]},{}],
 ['confirmed running',{ok:true,engine_installed:1,doh:'yes',slots:[slot]},{}],
 ['busy',{ok:true,engine_installed:1,doh:'yes',slots:[slot]},{busy:true}],
 ['jobRunning',{ok:true,engine_installed:1,doh:'yes',slots:[slot]},{jobRunning:true}],
 ['live status error stale known',{ok:true,engine_installed:1,doh:'yes',slots:[slot]},{statusError:'RPC status error'}],
 ['empty with unknown',{ok:true},{}]
]) test(name,()=>{const r=check(st,state);const shouldBlock=r.status==='unknown'||r.status==='none'||!!state.busy||!!state.jobRunning||!!state.statusError||!!state.statusFromCache;if(shouldBlock){assert.equal(r.enabledProfiles,0);assert.equal(r.enabledSlots,0);assert.equal(r.events.length,0);}else{assert(r.enabledProfiles>0);assert(r.enabledSlots>0);assert.deepEqual(r.events,['mock reset','mock picker']);}});
test('cached status controls stay inert',()=>{const r=check({engine_installed:1,doh:'yes',slots:[slot]},{statusFromCache:true});assert.equal(r.enabledProfiles,0);assert.equal(r.enabledSlots,0);assert.equal(r.events.length,0);});
test('fresh confirmation after error',()=>{assert.equal(check({engine_installed:1,doh:'yes',slots:[slot]},{statusError:'RPC status error'}).events.length,0);assert.deepEqual(check({engine_installed:1,doh:'yes',slots:[slot]}).events,['mock reset','mock picker']);});
const choices=part('  function engineChoice(id,title,description){',"  e.appendChild(card('DNS-движок'");
for(const engine of ['https-dns-proxy','dnscrypt-proxy2','dnsproxy','none'])for(const kind of ['stale','error','cached','busy','jobRunning','unknown','recovery']){
 test('engine choice '+engine+' '+kind,()=>{
  const state={busy:false,jobRunning:false,dpOpen:false},calls=[];
  const ctx=vm.createContext({state,engine,root:{},E:(tag,attrs,text)=>({tag,attrs,text}),badge:(k,t)=>({k,t}),switchEngine:(id)=>calls.push(id),renderDoH:()=>calls.push('editor'),st:{}});
  vm.runInContext(choices,ctx);
  const target=engine==='https-dns-proxy'?'dnscrypt-proxy2':'https-dns-proxy';
  const base={status:engine==='none'?'none':'running',running:engine!=='none',stale:false};
  const fresh=()=>ctx.engineChoice(target,target,'',base);
  const before=fresh();
  if(kind==='stale'){const stale=ctx.engineChoice(target,target,'',{...base,stale:true});assert.equal(stale.attrs.disabled,true);stale.attrs.click();assert.equal(calls.length,0);}
  if(kind==='unknown'){const stale=ctx.engineChoice(target,target,'',{...base,status:'unknown'});assert.equal(stale.attrs.disabled,true);stale.attrs.click();assert.equal(calls.length,0);}
  if(kind==='error'||kind==='cached'||kind==='busy'||kind==='jobRunning'){const key={error:'statusError',cached:'statusFromCache',busy:'busy',jobRunning:'jobRunning'}[kind];state[key]=true;assert.equal(fresh().attrs.disabled,true);before.attrs.click();assert.equal(calls.length,0);state[key]=false;}
  if(kind==='recovery'){state.statusError='RPC';const stale=ctx.engineChoice(target,target,'',{...base,stale:true});stale.attrs.click();assert.equal(calls.length,0);state.statusError='';stale.attrs.click();assert.equal(calls.length,0);}
  const after=fresh();assert.notEqual(after.attrs.disabled,true);after.attrs.click();assert.deepEqual(calls,[target]);
 });
}
const statusCode=part('function dnsEnginePresentation(st){','function renderOverviewLoading(root){');
const switchCode=statusCode+part('function switchEngine(target,root){','function resetDnsCore(root,mode){');
for(const kind of ['statusError','statusFromCache','malformed'])for(const mode of ['verify','setup']){
 test('switchEngine late '+kind+' '+mode+' then fresh stopped',()=>{
 const state={},calls=[],confirmations=[],root={},win={dmCurrentRoot:root,dmState:{engine_installed:1,doh:'yes'}};
 const ctx=vm.createContext({window:win,state,rootAlive:()=>true,currentRoute:()=> 'doh',displayDnsRows:()=>[],confirmAction:(_q,_rows,cb,_label,_danger,alt)=>confirmations.push({verify:cb,setup:alt.select}),clearEngineUiState:()=>{},renderDoH:()=>{},callSwitchEngine:(id,mode)=>{calls.push([id,mode]);return new Promise(()=>{});},watchEngine:()=>{}});
 vm.runInContext(switchCode,ctx);
 ctx.switchEngine('dnscrypt-proxy2',root);assert.equal(confirmations.length,1);
 if(kind==='malformed')win.dmState={ok:true,dnscrypt_engine:'bad'};else state[kind]=true;
 confirmations[0][mode]();assert.equal(calls.length,0);
 ctx.switchEngine('dnscrypt-proxy2',root);assert.equal(confirmations.length,1);
 win.dmState={engine_installed:1,doh:'no'};state[kind]=false;
 ctx.switchEngine('dnscrypt-proxy2',root);assert.equal(confirmations.length,2);
 confirmations[1][mode]();assert.deepEqual(calls,[['dnscrypt-proxy2',mode]]);
 });
}
test('switchEngine confirmed none allows initial setup',()=>{
 const state={},calls=[],confirmations=[],root={};
 const ctx=vm.createContext({state,window:{dmCurrentRoot:root,dmState:{engine_installed:0}},rootAlive:()=>true,currentRoute:()=> 'doh',displayDnsRows:()=>[],confirmAction:(_q,_rows,cb)=>confirmations.push(cb),clearEngineUiState:()=>{},renderDoH:()=>{},callSwitchEngine:id=>{calls.push(id);return new Promise(()=>{});},watchEngine:()=>{}});
 vm.runInContext(switchCode,ctx);ctx.switchEngine('https-dns-proxy',root);assert.equal(confirmations.length,1);confirmations[0]();assert.deepEqual(calls,['https-dns-proxy']);
});
const pickerCode=statusCode+part('function openSlotPicker(slot,root,requestedCategory,requestedOffset,preserveScroll){','function profileProgressUpdate(j){');
for(const lock of ['statusError','statusFromCache','jobRunning','unknown']){
 test('slot picker direct '+lock+' then fresh stopped',()=>{
  const state={},calls=[],root={},win={dmCurrentRoot:root,dmState:{ok:true,engine_installed:1,doh:'yes',slots:[]}};
  const ctx=vm.createContext({state,window:win,rootAlive:()=>true,currentRoute:()=> 'slots',CATEGORY:[['bypass','test']],profileName:x=>x,callCatalog:(...args)=>{calls.push(args);return new Promise(()=>{});}});
  vm.runInContext(pickerCode,ctx);
  if(lock==='unknown')win.dmState={ok:true};else state[lock]=true;
  ctx.openSlotPicker('1',root);assert.equal(calls.length,0);
  state[lock]=false;win.dmState={ok:true,engine_installed:1,doh:'no',slots:[]};
  ctx.openSlotPicker('1',root);assert.equal(calls.length,1);
 });
}
const assignCode=statusCode+part('function assign(id,slot,root,nextName){','function saveSlotDomains(')+part('function assignDirect(id,slot,root,nextName,nextUrl){','function renderCatalogAssign(');
for(const [kind,status] of [['statusError',null],['statusFromCache',null],['jobRunning',null],['none',{engine_installed:0}],['DNSCrypt',{dnscrypt_engine:'dnscrypt-proxy2',dnscrypt_running:1}],['AdGuard',{dnscrypt_engine:'dnsproxy',dnsproxy_running:1}],['unknown',{ok:true}],['missing HTTPS package',{dnscrypt_engine:'https-dns-proxy',engine_installed:0,doh:'no'}]]){
 for(const action of ['assign','assignDirect'])test(action+' blocks '+kind+' then fresh stopped HTTPS',()=>{
 const state={pageNotice:{}},calls=[],confirmations=[],win={dmState:{engine_installed:1,doh:'yes'}};
 const ctx=vm.createContext({window:win,state,assignedSlotInfo:()=>null,slotCurrentName:()=>'',slotCatalogInfo:()=>({id:''}),slotLabel:x=>x,currentRoute:()=> 'slots',confirmAction:(_q,_rows,cb)=>confirmations.push(cb),render:()=>{},renderCatalog:()=>{},callSlot:(...args)=>{calls.push(args);return new Promise(()=>{});},awaitSettingResult:x=>x});
 vm.runInContext(assignCode,ctx);
 if(action==='assign'){ctx.assign('fixture-one','1',{},'Fixture');assert.equal(confirmations.length,1);}
 if(status)win.dmState=status;else state[kind]=true;
 if(action==='assign')confirmations[0]();else ctx.assignDirect('fixture-one','1',{},'Fixture','https://fixture.test/dns-query');
 assert.equal(calls.length,0);
 if(action==='assign'){ctx.assign('fixture-one','1',{},'Fixture');assert.equal(confirmations.length,1);}
 state[kind]=false;win.dmState={engine_installed:1,doh:'no'};
 if(action==='assign'){ctx.assign('fixture-one','1',{},'Fixture');assert.equal(confirmations.length,2);confirmations[1]();}
 else ctx.assignDirect('fixture-one','1',{},'Fixture','https://fixture.test/dns-query');
 assert.deepEqual(calls,[['1','fixture-one','']]);
 });
}
const dpEditorCode=statusCode+part('function dnsproxyDraft(st){','function dnsproxyHealthControls(root,st,busy){');
for(const kind of ['statusError','statusFromCache','unknown','engine','revision','root']){
 test('dnsproxy editor blocks initial and late '+kind+' then accepts fresh recovery',()=>{
  const base={dnscrypt_engine:'dnsproxy',dnsproxy_running:1,dnsproxy_revision:'qa-rev',dnsproxy_profile:'clean',dnsproxy_servers:['https://resolver.example.test/dns-query']};
  const state={},calls=[],confirmations=[],root={},win={dmState:base,dmCurrentRoot:root};
  const ctx=vm.createContext({window:win,state,rootAlive:()=>true,profileName:x=>x,confirmAction:(_q,_rows,cb)=>confirmations.push(cb),render:()=>{},callSwitchEngine:(...args)=>{calls.push(args);return new Promise(()=>{});}});
  vm.runInContext(dpEditorCode,ctx);const draft=ctx.dnsproxyDraft(base);draft.profile='family';
  const stale=()=>{if(kind==='statusError'||kind==='statusFromCache')state[kind]=true;else if(kind==='root')win.dmCurrentRoot={};else if(kind==='revision')win.dmState={...base,dnsproxy_revision:'qa-new'};else if(kind==='engine')win.dmState={engine_installed:1,doh:'yes'};else win.dmState={dnscrypt_engine:'invalid'};};
  const recover=()=>{state.statusError=state.statusFromCache=false;win.dmState=base;win.dmCurrentRoot=root;};
  stale();ctx.dnsproxyAction(root,base,draft);assert.equal(confirmations.length,0);recover();ctx.dnsproxyAction(root,base,draft);assert.equal(confirmations.length,1);stale();confirmations[0]();assert.equal(calls.length,0);recover();ctx.dnsproxyAction(root,base,draft);assert.equal(confirmations.length,2);confirmations[1]();assert.deepEqual(calls,[['dnsproxy','verify','','load_balance','family','qa-rev']]);
 });
}
for(const base of [{engine_installed:0},{dnscrypt_engine:'dnsproxy',dnsproxy_running:0,dnsproxy_revision:'qa-rev',dnsproxy_profile:'clean',dnsproxy_servers:[]}])test('dnsproxy editor known '+JSON.stringify(base)+' allows apply',()=>{
 const state={},calls=[],root={},win={dmState:base,dmCurrentRoot:root};const ctx=vm.createContext({window:win,state,rootAlive:()=>true,profileName:x=>x,confirmAction:(_q,_rows,cb)=>cb(),render:()=>{},callSwitchEngine:(...args)=>{calls.push(args);return new Promise(()=>{});}});vm.runInContext(dpEditorCode,ctx);const d=ctx.dnsproxyDraft(base);d.profile='family';ctx.dnsproxyAction(root,base,d);assert.equal(calls.length,1);assert.equal(calls[0][4],'family');
});
for(const kind of ['selected','other-engine','status','profile','revision','root','route'])for(const mode of ['verify','setup'])test('switch stale context '+kind+' '+mode+' then fresh',()=>{
 const base={dnscrypt_engine:'dnsproxy',dnsproxy_running:1,dnsproxy_revision:'qa-rev',profile:'clean'},root={},state={},calls=[],confirmations=[],win={dmCurrentRoot:root,dmState:{...base}};let route='doh';
 const ctx=vm.createContext({window:win,state,rootAlive:()=>true,currentRoute:()=>route,displayDnsRows:()=>[],confirmAction:(_q,_rows,cb,_l,_d,alt)=>confirmations.push({verify:cb,setup:alt.select}),clearEngineUiState:()=>{},renderDoH:()=>{},callSwitchEngine:(...a)=>{calls.push(a);return new Promise(()=>{});}});vm.runInContext(switchCode,ctx);
 ctx.switchEngine('dnscrypt-proxy2',root);assert.equal(confirmations.length,1);
 if(kind==='selected')win.dmState={dnscrypt_engine:'dnscrypt-proxy2',dnscrypt_running:1};else if(kind==='other-engine')win.dmState={dnscrypt_engine:'https-dns-proxy',doh:'yes'};else if(kind==='status')win.dmState.dnsproxy_running=0;else if(kind==='profile')win.dmState.profile='family';else if(kind==='revision')win.dmState.dnsproxy_revision='qa-next';else if(kind==='root')win.dmCurrentRoot={};else route='dashboard';
 confirmations[0][mode]();assert.equal(calls.length,0);win.dmCurrentRoot=root;win.dmState={...base};route='doh';ctx.switchEngine('dnscrypt-proxy2',root);assert.equal(confirmations.length,2);confirmations[1][mode]();assert.equal(calls.length,1);assert.equal(calls[0][1],mode);
});
const versionDialogCode=statusCode+part('function hasAvailableUpdates(st){','var dmThemeWatch=')+part('function versionUpdateOptions(st){','function buildVersionsCard(root,st){');
for(const kind of ['manager','engine'])for(const stale of ['engine','revision','root','route','statusError','statusFromCache','eligibility','version','reopen','cancel'])test('dashboard '+kind+' guards '+stale+' and fresh option',()=>{
 const base={dnscrypt_engine:'https-dns-proxy',doh:'yes',manager_check_ok:1,manager_update_available:1,manager_latest_version:'4.1',hdp_check_ok:1,hdp_update_available:1,hdp_latest_version:'2.0'},root={},state={},calls=[],dialogs=[],win={dmCurrentRoot:root,dmState:{...base}};let route='dashboard';
 const ctx=vm.createContext({window:win,state,rootAlive:()=>true,currentRoute:()=>route,yes:x=>x===1||x===true||x==='1',dmModalGeneration:0,E:(tag,attrs,children)=>({tag,attrs,children}),btn:(label,cls,click,attrs)=>({label,click,attrs}),showDnsModal:(_title,children)=>{ctx.dmModalGeneration++;dialogs.push(children.flatMap(x=>x.children||[]));},hideDnsModal:()=>{ctx.dmModalGeneration++;},updateAll:()=>calls.push('manager'),updateEngine:()=>calls.push('engine')});vm.runInContext(versionDialogCode,ctx);
 const button=dialog=>dialog.find(x=>x.attrs&&Object.hasOwn(x.attrs,'data-dm-version-'+kind));
 ctx.openVersionUpdates(root);assert.equal(dialogs.length,1);const old=button(dialogs[0]);assert(old);
 if(stale==='engine')win.dmState={...base,dnscrypt_engine:'dnsproxy',dnsproxy_running:1};else if(stale==='revision')win.dmState.doh='no';else if(stale==='root')win.dmCurrentRoot={};else if(stale==='route')route='time';else if(stale==='statusError'||stale==='statusFromCache')state[stale]=true;else if(stale==='eligibility')win.dmState[kind==='manager'?'manager_update_available':'hdp_update_available']=0;else if(stale==='version')win.dmState[kind==='manager'?'manager_latest_version':'hdp_latest_version']='3.0';else if(stale==='reopen')ctx.openVersionUpdates(root);else dialogs[0].at(-1).click();
 old.click();assert.equal(calls.length,0);win.dmState={...base};win.dmCurrentRoot=root;route='dashboard';state.statusError=state.statusFromCache=false;ctx.openVersionUpdates(root);const fresh=button(dialogs.at(-1));fresh.click();fresh.click();assert.deepEqual(calls,[kind]);
});
const packageCardCode=part('function dnsproxyPackageCard(root,st){','function dnsproxyDraft(st){');
for(const stale of ['root','route','detached'])test('package install blocks late '+stale+' and fresh retry',()=>{
 const root={},state={},calls=[],confirmations=[],win={dmCurrentRoot:root,dmState:{dnsproxy_available:0}};let route='doh',attached=true;
 const ctx=vm.createContext({window:win,state,rootAlive:()=>attached,currentRoute:()=>route,E:()=>({}),btn:(_l,_c,click)=>({click}),card:(_t,items)=>items.at(-1),confirmAction:(_q,_rows,cb)=>confirmations.push(cb),renderDoH:()=>{},callSwitchEngine:(...a)=>{calls.push(a);return new Promise(()=>{});}});vm.runInContext(packageCardCode,ctx);const initial=ctx.dnsproxyPackageCard(root,{});initial.click();assert.equal(confirmations.length,1);
 if(stale==='root')win.dmCurrentRoot={};else if(stale==='route')route='dashboard';else attached=false;
 confirmations[0]();assert.equal(calls.length,0);initial.click();assert.equal(confirmations.length,1);
 win.dmCurrentRoot=root;route='doh';attached=true;ctx.dnsproxyPackageCard(root,{}).click();assert.equal(confirmations.length,2);confirmations[1]();assert.deepEqual(calls,[['dnsproxy','install','','','','']]);
});
console.log('cases='+String(passed+failed)+' passed='+passed+' failed='+failed);if(failed)process.exitCode=1;
