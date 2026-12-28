'use strict';
const fs=require('fs'), vm=require('vm'), assert=require('node:assert/strict');
const source=fs.readFileSync(process.argv[2],'utf8');
function extract(start,end){const a=source.indexOf(start),b=source.indexOf(end,a);if(a<0||b<0)throw Error('missing '+start);return source.slice(a,b);}
{
  const ctx={yes:v=>v===true||v===1||v==='1'}; vm.createContext(ctx);
  vm.runInContext(extract('function forceDisplay(st){','function dnscryptAutoCheckBadge(st){'),ctx);
  for(const [st,kind,text] of [
    [{force_owner:'steer',force_status:'other'},'dm-off','перехват Steer'],
    [{force_owner:'steer',force_status:'steer'},'dm-off','перехват Steer'],
    [{force_owner:'external',force_status:'external'},'dm-warn','внешний перехват'],
    [{force_both:1},'dm-warn','DNS Manager и внешний перехват'],
    [{force_owner:'manager',force_status:'manager'},'dm-ok','DNS Manager']
  ]){ const actual=ctx.forceDisplay(st); if(actual.kind!==kind||actual.text!==text)throw Error('wrong force display: '+JSON.stringify(actual)); }
  const external=ctx.forceSettingNotice(true,{force_owner:'external',force_external:1,force_status:'external'});
  if(!external.includes('внешний перехват')||external.includes('не обнаружен'))throw Error('contradictory external interception notice');
  const steer=ctx.forceSettingNotice(true,{force_owner:'steer',force_status:'steer'});
  if(!steer.includes('Steer')||steer.includes('не обнаружен'))throw Error('wrong Steer notice');
  if(!ctx.forceSettingNotice(true,{force_owner:'none',force_status:'off'}).includes('не обнаружен'))throw Error('missing absent interception notice');
}
{
  const state={}, root={}, st={dnscrypt_protocol:'native',dnscrypt_strategy:'wp2'};
  const ctx={state,E:(tag,attrs,children)=>({tag,attrs,children}),btn:(label,cls,click,opts)=>({label,cls,click,opts})};
  vm.createContext(ctx);
  vm.runInContext(extract('function dnscryptOptions(st){','function dnscryptPoolDraft(st){'),ctx);
  const find=(node,label)=>{if(!node||typeof node!=='object')return null;if(node.label===label)return node;for(const child of node.children||[]){const found=find(child,label);if(found)return found;}return null;};
  let view=ctx.dnscryptOptionsControls(root,st,()=>{});
  if(!find(view,'Умный выбор')||!find(view,'Самый быстрый')||find(view,'Из 3 быстрых'))throw Error('strategy options are not compact');
  find(view,'Другие стратегии').click();
  view=ctx.dnscryptOptionsControls(root,st,()=>{});
  if(!find(view,'Из 3 быстрых'))throw Error('additional strategies did not open');
  find(view,'Из 3 быстрых').click();
  if(state.dnscryptStrategy!=='p3')throw Error('additional strategy was not selected');
  state.dnscryptMoreOpen=false;
  view=ctx.dnscryptOptionsControls(root,st,()=>{});
  if(!find(view,'Другие стратегии · Из 3 быстрых'))throw Error('hidden selection is not visible');
  delete state.dnscryptMoreOpen;delete state.dnscryptStrategy;st.dnscrypt_strategy='p2';
  view=ctx.dnscryptOptionsControls(root,st,()=>{});
  if(!find(view,'Другие стратегии')||!find(view,'Из 2 быстрых')||find(view,'Из 2 быстрых').opts['aria-pressed']!=='true')throw Error('saved additional strategy is not visible');
}
{
  const ctx={}; vm.createContext(ctx);
  vm.runInContext(extract('function stripAnsi(s){','function rpcErrorText('),ctx);
  const input='dnsmasq[1]: query[A] example.com; query[AAAA] example.com';
  if(ctx.stripAnsi(input)!==input || ctx.stripAnsi('\x1b[31merror\x1b[0m')!=='error') throw Error('log formatting corrupted DNS records or left ANSI colors');
}
const delay=()=>new Promise(resolve=>setTimeout(resolve,20));
async function testCatalogPageStartAndStop(){
  for(const crypt of [false,true]){
    const calls=[],state={busy:false,jobRunning:false,pageNotice:{}},root={};
    const ctx={state,catalogFamilyKey:()=>'',catalogCategory:()=> 'grouped:country-us:all',callCatalog:(selector,offset)=>{if(selector!=='grouped:country-us:all')throw Error('wrong filters');return Promise.resolve({ok:true,total:49,servers:offset===0?[{id:'one'},{id:'two'},{id:'bad/id'}]:[{id:'three'}]});},window:{dmState:{},dmCatalog:{servers:[{id:'one'},{id:'two'},{id:'bad/id'}]}},renderCatalog:()=>{},renderOverview:()=>{},refresh:()=>Promise.resolve(),withRpcError:(s,e)=>s+(e?e.message:''),backgroundRequest:fn=>Promise.resolve().then(fn),setTimeout:fn=>fn,clearTimeout:()=>{},
      callDnscryptCancel:()=>{calls.push('stop-crypt');return Promise.resolve({ok:true});},callTestPageCancel:()=>{calls.push('stop-https');return Promise.resolve({ok:true});},
      callDnscryptLatencies:ids=>{calls.push('start-crypt:'+ids);return Promise.resolve({ok:true});},callTestPage:ids=>{calls.push('start-https:'+ids);return Promise.resolve({ok:true,job:'test_page'});},
      callTestAll:()=>{throw Error('catalog must not check the entire catalog');},waitDnsHealth:()=>new Promise(()=>{}),pollJob:()=>{}};
    vm.createContext(ctx);vm.runInContext(extract('function catalogFilterCheckActive(){','function resumeDnscryptCatalogLatency(root){'),ctx);
    vm.runInContext(extract('function testAll(root,origin){','function testOne(id,root,origin,done){'),ctx);
    if(crypt)ctx.refreshDnscryptCatalogLatency(root);else ctx.testAll(root,'catalog');
    await ctx.stopCatalogCheck(root,crypt); // Preparing: no early cancel.
    await delay();
    await Promise.all([ctx.stopCatalogCheck(root,crypt),ctx.stopCatalogCheck(root,crypt)]);
    assert.equal(state.catalogStopping,'draining');
    const prefix=crypt?'crypt':'https';
    if(calls.join(',')!=='start-'+prefix+':one,two,three,stop-'+prefix||!state.catalogStopping)throw Error('catalog page start/stop routed incorrectly: '+calls);
    const deadline=state.catalogStopRequest.timer;
    deadline();
    assert.equal(state.catalogStopping,false);
    assert.match(state.pageNotice.catalog,/можно повторить/);
    await ctx.stopCatalogCheck(root,crypt);
    const stale=state.catalogStopRequest.timer;
    ctx.clearCatalogStop();
    stale();
    assert.equal(state.catalogStopping,false);
    assert.equal(state.pageNotice.catalog,'');
  }
}
async function testCatalogFinalProgress(){
  for(const outcome of ['done','stopped','failed']){
    const cancelled=outcome==='stopped';let final;
    const state={busy:false,jobRunning:false,pageNotice:{}},root={};
    const ctx={state,backgroundRequest:fn=>Promise.resolve().then(fn),window:{dmState:{},setTimeout},catalogCategory:()=> 'grouped:native:all',callCatalog:()=>Promise.resolve({servers:[{id:'one'},{id:'two'}],total:1}),callDnscryptLatencies:()=>Promise.resolve({ok:true,job:'health'}),callJob:()=>Promise.resolve({status:'done',result:outcome==='done'?'ok':'fail',cancelled:cancelled?'1':'0',progress_done:'2',progress_total:'2',progress_ok:'1',progress_fail:'1'}),renderCatalog:()=>{},paintCatalogProgress:()=>{},refresh:()=>Promise.resolve(),Error,Promise};
    vm.createContext(ctx);
    vm.runInContext(extract('function updateDnscryptCatalogProgress(root,j){','function dnscryptCatalogCard(d,root,draft,nativeOnly){'),ctx);
    vm.runInContext(extract('function waitDnsHealth(r,longJob,onProgress){','function renderDnscryptDiagnostic(root){'),ctx);
    ctx.refreshDnscryptCatalogLatency(root);await delay();
    final=state.dnscryptCatalogProgress;
    if(!final||final.done!==2||final.ok!==1||state.dnscryptCatalogResult!==outcome||state.busy)throw Error('DNSCrypt final result lost or cancellation shown as success');
    ctx.clearCatalogCheckResult();if(state.dnscryptCatalogResult||state.dnscryptCatalogProgress)throw Error('old result remains after changing filter');
  }
}
async function testSingleError(){
  const ctx={state:{busy:false,jobRunning:false,checking:{},pageNotice:{}},window:{dmState:{}},render:()=>{},refresh:()=>Promise.resolve(),setAction:()=>{},withRpcError:(s,e)=>s+' '+e.message,callTestOne:()=>Promise.reject(Error('timeout'))};
  vm.createContext(ctx);vm.runInContext(extract('function testOne(id,root,origin,done){','function testCurrent(root){'),ctx);
  ctx.testOne('dns1',{},'catalog');await delay();
  if(ctx.state.jobRunning||!String(ctx.state.pageNotice.catalog).includes('timeout'))throw Error('single DNS error hidden');
}
async function testBadgeWithoutDuration(){
  const ctx={badge:(kind,label)=>({kind,label}),ping:x=>x+' мс'};
  vm.createContext(ctx);vm.runInContext(extract('function hasPing(v){','function settingName(n){'),ctx);
  if(ctx.stateBadge('OK','-1').kind!=='dm-ok')throw Error('answer marked unavailable without timing');
  for(const [status,label,kind='dm-bad'] of [
    ['HTTP_451','блокируется · HTTP 451'],
    ['HTTP_403','доступ отклонён · HTTP 403'],
    ['HTTP_401','доступ отклонён · HTTP 401'],
    ['CURL_TIMEOUT','не отвечает · тайм-аут'],
    ['CONNECTION_ERROR','ошибка соединения'],
    ['CURL_ERROR','ошибка запроса'],
    ['TLS_ERROR','ошибка TLS'],
    ['DNS_ERROR','не найден адрес сервера'],
    ['BOOTSTRAP_FAIL','не найден адрес сервера'],
    ['BAD_DOH_RESPONSE','неверный ответ DoH'],
    ['HTTP_503','ошибка HTTP 503'],
    ['HTTP_302','ошибка HTTP 302'],
    ['INTERNAL_TEST_QUERY_CREATE_FAIL','не удалось выполнить проверку','dm-warn'],
    ['UNKNOWN','недоступен'],
    ['HTTP_451_OTHER','недоступен'],
  ]){
    const shown=ctx.stateBadge(status,'-1');
    if(shown.kind!==kind||shown.label!==label)throw Error('wrong DoH result for '+status+': '+JSON.stringify(shown));
  }
  if(ctx.stateBadge('RUNNING','-1').kind!=='dm-warn')throw Error('running test rendered as a failure');
  if(ctx.stateBadge('','').kind!=='dm-off')throw Error('untested DNS not marked unknown');
}
async function testPollNavigation(){
  const root={__dmRoute:'dashboard'},newState={ntp_preset:'new'},oldState={slots:[]};let done=false;
  const ctx={state:{busy:false,jobRunning:true,checking:{x:{}},pageNotice:{}},window:{dmState:newState,dmCurrentRoot:root},currentRoute:()=> 'time',statusDetail:()=>0,callJob:()=>Promise.resolve({status:'done',result:'ok'}),callStatus:()=>Promise.resolve(oldState),render:()=>{},setAction:()=>{},setTimeout,stripAnsi:x=>x,rpcErrorText:()=>''};
  vm.createContext(ctx);vm.runInContext(extract('function clearCatalogStop(){','function stopCatalogCheck(root,crypt){')+extract('function pollJob(root,job,meta,done){','function resumeRunningProfile(root){'),ctx);
  ctx.pollJob(root,'test_current',{mode:'current'},()=>{done=true;});await delay();
  if(!done||ctx.window.dmState!==newState||ctx.state.jobRunning||Object.keys(ctx.state.checking).length)throw Error('late job status replaced another route');
}
async function testLongCatalogProgress(total,statusFails){
  let calls=0,completed;const finished=new Promise(resolve=>{completed=resolve;});
  const state={busy:false,jobRunning:true,checking:{},pageNotice:{},activeTab:'catalog',catalogLoaded:true,fullTest:{status:'RUNNING',origin:'catalog'},catalogProgress:null};
  const ctx={state,window:{dmState:{},dmCatalog:{total:3}},currentRoute:()=> 'catalog',statusDetail:()=>0,callJob:()=>Promise.resolve(++calls<205?{status:'running',output:'Промежуточный результат: проверено 0 из '+total+' | работают 0 | ошибки 0'}:{status:'done',result:'ok',progress_done:String(total),progress_total:String(total),progress_ok:String(total),progress_fail:'0'}),callStatus:()=>statusFails?Promise.reject(Error('status timeout')):Promise.resolve({}),render:()=>{},renderCatalog:()=>{},paintCatalogProgress:()=>{},loadCatalog:()=>{completed();},setAction:()=>{},setTimeout:f=>setImmediate(f),stripAnsi:x=>x,rpcErrorText:()=>''};
  vm.createContext(ctx);vm.runInContext(extract('function clearCatalogStop(){','function stopCatalogCheck(root,crypt){')+extract('function pollJob(root,job,meta,done){','function resumeRunningProfile(root){'),ctx);
  ctx.pollJob({},'test_all',{mode:'all',origin:'catalog'});await Promise.race([finished,new Promise((_,reject)=>setTimeout(()=>reject(Error('catalog poll did not finish')),3000))]);
  if(calls!==205||state.fullTest.status!=='DONE'||state.catalogProgress.total!==total||state.catalogProgress.done!==total||state.catalogProgress.fail!==0)throw Error('long catalog check stopped early or reported wrong counts');
}
async function testRouteCache(){
  let route='dashboard',resolveDashboard,resolveDoh,draws=[];
  const root={};
  const store={};
  const session={setLocalData:(k,v)=>{store[k]=JSON.stringify(v);},getLocalData:k=>store[k]?JSON.parse(store[k]):null};
  const ctx={session,window:{dmCurrentRoot:root},state:{statusError:'',statusFromCache:false},currentRoute:()=>route,rootAlive:()=>true,render:(r,s)=>draws.push(s),callStatus:()=>new Promise(r=>{resolveDashboard=r;}),callDohStatus:()=>new Promise(r=>{resolveDoh=r;}),callTimeStatus:()=>Promise.resolve({}),Date,JSON,Promise,Object,Error};
  vm.createContext(ctx);vm.runInContext(extract('function journalLogView(){','function journalAppendRow('),ctx);vm.runInContext(extract('function catalogEngine(st){','function catalogContextCurrent(')+extract('function catalogSelectorFor(','function catalogSortControl(')+extract('function routeStatusCall(){','function checkUpdate(root,force){'),ctx);
  const a=ctx.ensureStatusPromise('dashboard'),b=ctx.ensureStatusPromise('doh');
  if(a===b||!resolveDashboard||!resolveDoh)throw Error('different routes shared one RPC');
  if(ctx.ensureStatusPromise('slots')!==b)throw Error('compatible pages issued duplicate RPCs');
  resolveDoh({ok:true,force_owner:'steer',slots:[{id:'one'}]});resolveDashboard({ok:true,force_owner:'none',slots:[]});
  await Promise.all([a,b]);
  const cached=ctx.cachedRouteStatus('slots');
  if(!cached||cached.force_owner!=='steer'||cached.__dmCachedRoute!=='slots'||!cached.__dmCacheFresh)throw Error('fresh compatible route cache missing');
  ctx.window.dmRouteCache=undefined;
  if(ctx.cachedRouteStatus('slots').force_owner!=='steer')throw Error('cache did not survive page navigation');
  ctx.window.dmRouteCache={doh:JSON.parse(store['dns-manager-route-2.78-doh'])};
  cached.slots.length=0;
  if(ctx.cachedRouteStatus('doh').slots.length!==1)throw Error('cache was mutated by view');
  ctx.applyStatusToCurrentRoot({ok:true,force_owner:'steer'},'doh');
  if(draws.length)throw Error('late response rendered on another route');
  ctx.applyStatusToCurrentRoot({ok:true,force_owner:'none',slots:[]},'dashboard');
  if(draws.length!==1||ctx.window.dmState.force_owner!=='none'||ctx.window.dmState.slots.length)throw Error('fresh empty values were not applied');
  ctx.window.dmRouteCache.doh.ts=Date.now()-16000;
  if(ctx.cachedRouteStatus('doh').__dmCacheFresh)throw Error('old cache marked immediately interactive');
  ctx.window.dmRouteCache.doh.ts=Date.now()-301000;
  if(ctx.cachedRouteStatus('doh')!==null)throw Error('expired cache was reused');
  let rejected=false;await ctx.ensureStatusPromise('time').catch(()=>{rejected=true;});
  if(!rejected||ctx.cachedRouteStatus('time'))throw Error('invalid status was cached as valid');
  const stale=ctx.ensureStatusPromise('dashboard'), resolveStale=resolveDashboard;
  ctx.state.pageNotice={profiles:'old'};ctx.state.profileProgress={};ctx.window.dmState.profile_job_status='done';
  ctx.clearEngineUiState();
  if(ctx.cachedRouteStatus('doh')||ctx.state.pageNotice.profiles||ctx.state.profileProgress||ctx.window.dmState.profile_job_status)throw Error('engine switch retained old state');
  const fresh=ctx.ensureStatusPromise('dashboard');
  resolveDashboard({ok:true,dnscrypt_engine:'dnscrypt-proxy2'});
  await fresh;
  resolveStale({ok:true,engine_installed:1});
  let staleRejected=false;await stale.catch(()=>{staleRejected=true;});
  if(!staleRejected||ctx.cachedRouteStatus('dashboard').dnscrypt_engine!=='dnscrypt-proxy2')throw Error('stale response replaced new engine state');
}
async function testCachedReadOnly(){
  const controls=[{disabled:false},{disabled:false}],messages=[];
  const root={classList:{contains:()=>false,add:()=>{}},querySelector:()=>({appendChild:x=>messages.push(x)}),querySelectorAll:()=>controls};
  const ctx={document:{querySelectorAll:()=>[]},state:{statusFromCache:true,statusError:'',activeTab:'dashboard'},currentRoute:()=> 'dashboard',renderHeader:(root,st,notice)=>messages.push(notice),renderOverview:()=>{},setActiveTab:()=>{},E:(tag,attrs,text)=>({tag,attrs,text})};
  vm.createContext(ctx);vm.runInContext(extract('function render(root,st){','function routeStatusCall(){'),ctx);
  ctx.render(root,{ok:true});
  if(controls.some(x=>!x.disabled)||!messages.includes('Обновляю данные…'))throw Error('cached state was not marked read-only');
  let retries=0;
  ctx.state.statusError='offline';
  root.querySelector=()=>({querySelector:()=>({appendChild:b=>controls.push(b)})});
  ctx.btn=(label,cls,click,attrs)=>({click,attrs});
  ctx.scheduleBackgroundStatus=()=>{retries++;};
  ctx.render(root,{ok:true});
  const retry=controls.at(-1);
  if(retry.disabled||!retry.attrs['data-dm-status-retry'])throw Error('retry is locked with cached settings');
  retry.click();if(retries!==1||ctx.state.statusError)throw Error('cache retry did not issue status request');
}
async function testInitialStatusDuringJob(){
  let route='dashboard',timer,delayMs,drawn=[],requests=0,mapReads=0;
  const root={querySelector:()=>null},ctx={window:{dmCurrentRoot:root,setTimeout:(fn,ms)=>{timer=fn;delayMs=ms;return 1;},clearTimeout:()=>{}},state:{busy:true,jobRunning:true,catalogLoading:true},document:{activeElement:{tagName:'INPUT'}},
    rootAlive:()=>true,currentRoute:()=>route,ensureStatusPromise:r=>{requests++;return Promise.resolve({ok:true,route:r,dnscrypt_engine:ctx.engine});},
    callLog:(lines,search,mode)=>{if(lines!==48||search!==''||mode!=='flow')throw Error('wrong initial map request');mapReads++;return Promise.resolve({ok:true});},
    applyStatusToCurrentRoot:(st,r)=>drawn.push([st,r]),startPageBackgroundTasks:()=>{root.__dmInitialFlow=null;},scheduleRouteWarmup:()=>{}};
  root.contains=()=>true;
  vm.createContext(ctx);vm.runInContext(extract('function scheduleBackgroundStatus(root,initial){','function checkUpdate(root,force){'),ctx);
  for(const engine of ['https-dns-proxy','dnscrypt-proxy2'])for(const tab of ['dashboard','doh','slots','devices','network','time','catalog','log']){
    ctx.engine=engine;route=tab;ctx.scheduleBackgroundStatus(root,true);timer();await delay();
    const last=drawn.pop();if(!last||last[0].dnscrypt_engine!==engine||last[1]!==tab)throw Error('initial status blocked on '+engine+'/'+tab);
  }
  if(mapReads!==0)throw Error('initial DNS map must wait for real dashboard status');
  ctx.scheduleBackgroundStatus(root,false);timer();await delay();if(drawn.length)throw Error('background refresh interrupted an active action');
  ctx.window.dmSoftSwitch=true;route='dashboard';ctx.scheduleBackgroundStatus(root,true);if(delayMs!==0)throw Error('page status not requested immediately');const before=requests;route='time';timer();await delay();if(requests!==before)throw Error('left page still fetched status');
}
async function testCanceledOverviewStatus(){
  for(const mode of ['recovers','hidden','left','twice','server-error']){
    const assert=require('node:assert/strict'),timers=new Map(), listeners=new Set();
    let route='dashboard', requests=0, rendered=0, errors=0, key=0;
    const root={querySelector:()=>null,contains:()=>false};
    const window={dmCurrentRoot:root,dmState:{ok:true},setTimeout:(fn,ms)=>{const id=++key;timers.set(id,{fn,ms});return id;},clearTimeout:id=>timers.delete(id)};
    const document={hidden:false,activeElement:null,addEventListener:(name,fn)=>listeners.add(fn),removeEventListener:(name,fn)=>listeners.delete(fn)};
    const ctx={window,document,state:{},rootAlive:()=>true,currentRoute:()=>route,
      ensureStatusPromise:()=>{
        requests++;
        if(mode==='server-error')return Promise.reject(new Error('Access denied'));
        return requests===1||mode==='twice'?Promise.reject(new Error('XHR request aborted by browser')):Promise.resolve({ok:true});
      },
      rpcErrorText:e=>e.message,withRpcError:(title,e)=>title+' '+e.message,
      applyStatusToCurrentRoot:()=>{rendered++;},render:()=>{errors++;},startPageBackgroundTasks:()=>{}};
    vm.createContext(ctx);
    vm.runInContext(extract('function scheduleBackgroundStatus(root,initial){','function checkUpdate(root,force){'),ctx);
    async function tick(ms){
      const entry=Array.from(timers).find(([,v])=>v.ms===ms);
      assert.ok(entry,'timer '+ms);
      timers.delete(entry[0]);entry[1].fn();await delay();
    }
    ctx.scheduleBackgroundStatus(root,false);await tick(0);
    if(mode==='server-error'){assert.match(ctx.state.statusError,/Access denied/);assert.equal(errors,1);assert.equal(timers.size,0);continue;}
    assert.equal(errors,0,'first cancellation must not misreport an engine failure');
    if(mode==='left')route='network';
    if(mode==='hidden')document.hidden=true;
    await tick(900);
    if(mode==='left'){assert.equal(requests,1);assert.equal(timers.size,0);continue;}
    if(mode==='hidden'){
      assert.equal(requests,1);assert.equal(listeners.size,1);
      document.hidden=false;for(const listener of listeners)listener();
      assert.equal(listeners.size,0);
    }
    await tick(0);assert.equal(requests,2);assert.equal(timers.size,0,'no retry loop');
    if(mode==='twice'){assert.equal(errors,1);assert.match(ctx.state.statusError,/повторной попытки/);}
    else assert.equal(rendered,1);
  }
}
async function testBackgroundStartsAfterStatus(){
  let resolveStatus, runTimer, started=0, rendered=0;
  const root={contains:()=>false};
  const ctx={window:{dmCurrentRoot:root,setTimeout:fn=>{runTimer=fn;},clearTimeout:()=>{}},state:{},document:{activeElement:null},
    rootAlive:()=>true,currentRoute:()=> 'network',ensureStatusPromise:()=>new Promise(r=>{resolveStatus=r;}),
    applyStatusToCurrentRoot:()=>{rendered++;},startPageBackgroundTasks:()=>{if(!rendered)throw Error('background started before page status');started++;}};
  vm.createContext(ctx);vm.runInContext(extract('function scheduleBackgroundStatus(root,initial){','function checkUpdate(root,force){'),ctx);
  ctx.scheduleBackgroundStatus(root,true);runTimer();await delay();
  if(started||rendered)throw Error('background started while page status was pending');
  resolveStatus({ok:true});await delay();
  if(started!==1||rendered!==1)throw Error('page status and background tasks not started in order');
}
async function testAdditionalRouteCache(){
  const store={};let failDevices=false,failCatalog=false,failLog=false;
  const ctx={window:{},state:{category:'all',catalogCountry:'all',catalogProtocol:'native',offset:0,limit:18,pageNotice:{}},session:{setLocalData:(k,v)=>{store[k]=JSON.stringify(v);},getLocalData:k=>store[k]?JSON.parse(store[k]):null},
    callDohStatus:()=>Promise.resolve({ok:true,engine_installed:1,slots:[]}),
    callLanDevices:()=>Promise.resolve(failDevices?{ok:false}:{ok:true,devices:[{mac:'aa'}]}),
    callCatalog:()=>Promise.resolve(failCatalog?{ok:false}:{ok:true,servers:[{id:'dns'}]}),
    callPageMeta:()=>Promise.resolve({ok:true}),callLog:()=>Promise.resolve(failLog?{ok:false}:{ok:true,log:'log text',query_log:'query text',query_status:'enabled',luci_version:'2.26',last_full_test:'100',watchdog_last_check:200,watchdog_last_category:'clean'}),
    stripAnsi:s=>s,Date,JSON,Promise,Object,Array,Error};
  vm.createContext(ctx);vm.runInContext(extract('function validDeviceInventory(','function invalidateDeviceInventory('),ctx);vm.runInContext(extract('function journalLogView(){','function journalAppendRow('),ctx);vm.runInContext(extract('function catalogEngine(st){','function catalogContextCurrent(')+extract('function catalogSelectorFor(','function catalogSortControl(')+extract('function routeStatusCall(){','function checkUpdate(root,force){'),ctx);
  for(const route of ['devices','catalog','log'])await ctx.ensureStatusPromise(route);
  if(ctx.window.dmRouteCache.log.data.luci_version!=='2.26'||ctx.window.dmRouteCache.log.data.watchdog_last_check!==200||ctx.window.dmRouteCache.log.data.log!==undefined)throw Error('log header metadata missing or log duplicated in status');
  ctx.window.dmRouteCache=undefined;ctx.window.dmLanDevices=undefined;ctx.window.dmCatalog=undefined;ctx.state.logText='';ctx.state.logLoaded=false;ctx.state.catalogLoaded=false;
  for(const route of ['devices','catalog','log'])if(!ctx.cachedRouteStatus(route))throw Error(route+' cache missing after navigation');
  if(ctx.cachedRouteStatus('log').watchdog_last_category!=='clean')throw Error('log header metadata lost after navigation');
  if(ctx.window.dmLanDevices.devices[0].mac!=='aa'||ctx.window.dmCatalog.servers[0].id!=='dns'||ctx.state.logText!=='log text'||ctx.state.queryLog!=='query text'||ctx.state.queryStatus!=='enabled')throw Error('route-specific data not restored');
  ctx.state.category='security';if(ctx.cachedRouteStatus('catalog'))throw Error('wrong catalog category reused');ctx.state.category='all';
  failDevices=true;failCatalog=true;failLog=true;
  const previous={...store};for(const route of ['devices','catalog','log'])await ctx.ensureStatusPromise(route);
  for(const route of ['devices','catalog','log'])if(store['dns-manager-route-2.78-'+route]!==previous['dns-manager-route-2.78-'+route])throw Error('failed '+route+' replaced good cache');
}
async function testResumeCache(){
  let resolveJob, feedback=[];
  const ctx={state:{busy:false,pageNotice:{}},window:{dmState:{}},rootAlive:()=>true,currentRoute:()=> 'network',
    callJob:()=>Promise.resolve({ok:true,status:'running',name:'set_cache'}),awaitSettingResult:()=>new Promise(r=>{resolveJob=r;}),
    setSettingFeedback:(key,msg,type)=>feedback.push({key,msg,type}),render:()=>{},refresh:()=>Promise.resolve(),withRpcError:(s,e)=>s+' '+e.message};
  vm.createContext(ctx);vm.runInContext(extract('function resumeAction(root){','function testAll(root,origin){'),ctx);
  ctx.resumeAction({});await delay();
  if(!ctx.state.busy||ctx.state.busySetting!=='dns_cache'||feedback[0].type!=='info')throw Error('cache action was not resumed');
  resolveJob({ok:true});await delay();
  if(ctx.state.busy||ctx.state.busySetting||feedback[feedback.length-1].type!=='ok')throw Error('cache resume did not complete');
}
{
  const input={disabled:true,__dmCacheLocked:true}, pending={disabled:true};
  const card={querySelectorAll:()=>[input,pending]};
  const ctx={state:{statusFromCache:true,domainDiagnosticCard:card},domainDiagnosticCard:()=>{throw Error('recreated cached diagnostic card');}};
  vm.createContext(ctx);
  const setup=extract('  var diagnostic=state.domainDiagnosticCard||','  var diagnosticFocus=');
  vm.runInContext(setup,ctx);assert.equal(input.disabled,true);
  ctx.state.statusFromCache=false;vm.runInContext(setup,ctx);
  assert.equal(input.disabled,false);assert.equal(input.__dmCacheLocked,undefined);
  assert.equal(pending.disabled,true);
}
async function testReopenNamedJobs(){
  const now=1730000000000;
  let route='network', renders=0, feedback=[], lookups=[], refreshes=0;
  let job={ok:true,status:'failed',result:'fail',name:'force',
    finished:String(Math.floor(now/1000)),output:JSON.stringify({error:'Steer уже обрабатывает DNS'})};
  let ctx={Date:{now:()=>now},state:{pageNotice:{}},window:{dmState:{}},rootAlive:()=>true,currentRoute:()=>route,
    callJob:async id=>{lookups.push(id);return job;},awaitSettingResult:()=>{throw Error('terminal job was polled again');},
    setSettingFeedback:(key,msg,type)=>feedback.push([key,msg,type]),render:()=>{renders++;},
    refresh:()=>{refreshes++;return Promise.resolve();}};
  vm.createContext(ctx);vm.runInContext(extract('function skipSeenFeedbackJob(','function resumeCatalogTest(root){'),ctx);
  await ctx.resumeSetting({});
  assert.deepEqual(feedback.at(-1),['force','Steer уже обрабатывает DNS','error']);
  assert.equal(ctx.state.pageNotice.doh,undefined);
  job={...job,name:'hdp_query_log',status:'done',result:'ok',output:'{"ok":true}'};
  await ctx.resumeSetting({});
  assert.deepEqual(feedback.at(-1),['hdp_query_log','Настройка применена.','ok']);
  job={...job,name:'set_watchdog_setting'};
  await ctx.resumeAction({});
  assert.deepEqual(feedback.at(-1),['watchdog_batch','Операция выполнена.','ok']);
  job={...job,name:'set_ntp'};
  route='time';await ctx.resumeAction({});
  assert.equal(ctx.state.pageNotice.time,'Операция выполнена.');
  assert.equal(ctx.state.timeNoticeType,'ok');
  ctx.state.pageNotice.time='';
  await ctx.resumeAction({});
  assert.equal(ctx.state.pageNotice.time,'','a completed action must not appear again after returning');
  job={...job,name:'set_cache',finished:String(Math.floor(now/1000)-301)};
  route='network';await ctx.resumeAction({});
  assert.equal(renders,4);
  assert.equal(refreshes,0);
  assert.deepEqual(lookups,['setting','setting','action','action','action','action']);
}
async function testReopenDnscryptPool(){
  let routed=false, resumed, lookups=0, root={};
  let job={ok:true,status:'running',profile:'options:mixed:wp2:pool:one,two'};
  const ctx={state:{pageNotice:{}},window:{dmState:{dnscrypt_engine:'dnscrypt-proxy2'}},
    rootAlive:()=>true,currentRoute:()=> 'slots',callJob:async()=>{lookups++;return job;},
    renderSlots:()=>{routed=true;},stripAnsi:x=>x,pollJob:(r,id,meta,finish)=>{assert.equal(id,'profile');assert.equal(meta.origin,'slots');resumed=finish;}};
  vm.createContext(ctx);
  vm.runInContext(extract('function recentCompletedJob(','function resumedMutationResult(')+
    extract('function resumeRunningProfile(root){','function removeLegacyCbiActions(){'),ctx);
  await ctx.resumeRunningProfile(root);await ctx.resumeRunningProfile(root);
  assert.equal(lookups,1);assert.equal(routed,true);assert.equal(ctx.state.busy,true);
  ctx.state.jobRunning=false;resumed({},{status:'done',result:'ok'});
  assert.equal(ctx.state.busy,false);assert.equal(ctx.state.dnscryptDiagnostic,'Набор DNS применён.');
  job={...job,status:'failed',finished:String(Math.floor(Date.now()/1000)),error:'DNS не отвечает'};
  await ctx.resumeRunningProfile({});
  assert.match(ctx.state.dnscryptDiagnostic,/DNS не отвечает/);
}
async function testSettingConnectionLoss(){
  let calls=0,queue=[];
  const ctx={window:{setTimeout:fn=>queue.push(fn)},Date,Promise,callJob:()=>{calls++;return Promise.reject(Error('timeout'));}};
  vm.createContext(ctx);vm.runInContext(extract('function awaitSettingResult(reply){','function setSetting(name,en,root,expected){'),ctx);
  let error='';const pending=ctx.awaitSettingResult({ok:true,job:'action'}).catch(e=>{error=e.message;});
  for(let i=0;i<4&&!error;i++){await delay();if(queue.length)queue.shift()();}
  await pending;
  if(calls!==3||!error.includes('может продолжаться'))throw Error('setting loss did not stop with an uncertain result');
}
async function testSettingResponsivePolling(){
  let calls=0,queue=[],delays=[],settled=false;
  const ctx={window:{setTimeout:(fn,ms)=>{queue.push(fn);delays.push(ms);}},Date,Promise,
    callJob:()=>Promise.resolve(++calls<=5?{status:'running'}:{status:'done',result:'ok',output:'{"ok":true}'})};
  vm.createContext(ctx);vm.runInContext(extract('function awaitSettingResult(reply){','function setSetting(name,en,root,expected){'),ctx);
  const pending=ctx.awaitSettingResult({ok:true,job:'setting'}).then(r=>{settled=r.ok;});
  for(let i=0;i<5;i++){await delay();if(settled)throw Error('setting reported success while still running');queue.shift()();}
  await pending;
  if(!settled||delays.join()!=='500,500,500,500,1500')throw Error('setting polling did not speed up initially or back off');
}
async function testSettingFeedbackBeforeRefresh(){
  let finish, renders=[],refreshes=0;
  const state={busy:false,activeTab:'network'},window={dmState:{dc_query_log:'0'}};
  const ctx={state,window,clearSettingFeedback:()=>{},setSettingFeedback:()=>{},settingName:()=>'',
    renderNetwork:()=>renders.push({busy:state.busy,value:window.dmState.dc_query_log}),renderDoH:()=>{},renderCatalog:()=>{},
    callSetting:()=>new Promise(r=>{finish=r;}),awaitSettingResult:r=>r,refresh:()=>{refreshes++;return new Promise(()=>{});},withRpcError:s=>s};
  vm.createContext(ctx);vm.runInContext(extract('function networkScopedSetting(','function networkSettingCurrent(')+extract('function setSetting(name,en,root,expected){','function setForceMode(mode,root){'),ctx);
  ctx.setSetting('dc_query_log',1,{});await delay();
  if(!state.busy||renders.length!==1||refreshes)throw Error('setting completed before confirmation');
  finish({ok:true});await delay();
  if(state.busy||renders.length!==2||renders[1].value!=='1'||refreshes!==1)throw Error('confirmed setting was not rendered before refresh');
}
async function testRegionalConnectionLoss(){
  let calls=0,queue=[];
  const ctx={state:{busy:true},window:{setTimeout:fn=>queue.push(fn)},Date,callJob:()=>{calls++;return Promise.reject(Error('timeout'));},
    renderProfiles:()=>{},refresh:()=>Promise.resolve(),withRpcError:(s,e)=>s+' '+e.message};
  vm.createContext(ctx);vm.runInContext(extract('function watchRegional(job,enabled,root){','function resumeRegional(root){'),ctx);
  ctx.watchRegional('regional',1,{});
  for(let i=0;i<4&&ctx.state.busy;i++){await delay();if(queue.length)queue.shift()();}
  await delay();
  if(calls!==3||ctx.state.busy||!ctx.state.regionalNotice.includes('может продолжаться'))throw Error('regional loss left the interface locked');
}
async function testProfileMissingJob(){
  const ctx={state:{busy:true,jobRunning:true,checking:{},pageNotice:{}},window:{dmState:{}},setAction:()=>{},render:()=>{}};
  vm.createContext(ctx);vm.runInContext(extract('function clearCatalogStop(){','function stopCatalogCheck(root,crypt){')+extract('function pollJob(root,job,meta,done){','function resumeRunningProfile(root){'),ctx);
  ctx.pollJob({},'',{mode:'profile'});
  if(ctx.state.busy||ctx.state.jobRunning||!ctx.state.pageNotice.profiles)throw Error('missing profile job left interface locked');
}
async function testJobTransientError(){
  let calls=0,queue=[],finished=null;
  const ctx={state:{busy:false,jobRunning:true,checking:{item:{}},pageNotice:{}},window:{dmState:{}},setAction:()=>{},render:()=>{},
    setTimeout:fn=>queue.push(fn),currentRoute:()=> 'slots',statusDetail:()=>0,callStatus:()=>Promise.resolve({ok:true}),
    callJob:()=>{calls++;if(calls===13)return Promise.reject(Error('temporary'));if(calls===14)return Promise.resolve({ok:false,error:'temporary'});return Promise.resolve(calls<15?{status:'running'}:{status:'done',result:'ok'});}};
  vm.createContext(ctx);vm.runInContext(extract('function clearCatalogStop(){','function stopCatalogCheck(root,crypt){')+extract('function pollJob(root,job,meta,done){','function resumeRunningProfile(root){'),ctx);
  ctx.pollJob({},'test_one',{mode:'one',dns_id:'item'},(st,j)=>{finished=j;});
  for(let i=0;i<16&&!finished;i++){await delay();if(queue.length)queue.shift()();}
  await delay();
  if(!finished||finished.status!=='done'||calls!==15||ctx.state.jobRunning)throw Error('transient RPC failure stopped a running job');
}
async function testUninstallUnresponsiveStatus(){
  let now=0,timers=[];
  const clock={setTimeout:(fn,ms)=>{const item={fn,ms};timers.push(item);return item;},clearTimeout:item=>{timers=timers.filter(x=>x!==item);}};
  const ctx={state:{busy:false},window:Object.assign({dmState:{}},clock),Date:{now:()=>now},Promise,
    renderDoH:()=>{},callUninstall:()=>Promise.resolve({ok:true,status_url:'/status'}),fetch:()=>new Promise(()=>{}),withRpcError:(s,e)=>s+' '+e.message};
  vm.createContext(ctx);vm.runInContext(extract('function uninstallManager(root){','function resetDnsCore(root,mode){'),ctx);
  ctx.uninstallManager({});await delay();
  if(!ctx.state.busy||timers.length!==1)throw Error('uninstall did not start polling');
  timers.shift().fn();const timeout=timers.find(x=>x.ms===10000);if(!timeout)throw Error('uninstall status has no request timeout');
  timeout.fn();await delay();now=181000;
  const retry=timers.find(x=>x.ms===2000);if(!retry)throw Error('uninstall did not retry timed-out status');
  retry.fn();
  if(ctx.state.busy||ctx.state.uninstall.status!=='failed'||!ctx.state.uninstall.message.includes('может продолжаться'))throw Error('uninstall remained locked or concealed uncertainty');
}
async function testProfileStatus(){
  const st={regional_mode:'isp',slots:[]};let dohCalls=0,rendered=null;
  const ctx={state:{busy:true,jobRunning:true,checking:{},pageNotice:{},profileProgress:{}},window:{dmState:{}},setAction:()=>{},profileName:x=>x,stripAnsi:x=>x,profileProgressUpdate:()=>{},paintProfileProgress:()=>{},renderProfiles:()=>{},currentRoute:()=> 'doh',callJob:()=>Promise.resolve({status:'done',result:'ok'}),callDohStatus:()=>{dohCalls++;return Promise.resolve(st);},callStatus:()=>{throw Error('wrong status route');},render:(root,s)=>{rendered=s;},setTimeout};
  vm.createContext(ctx);vm.runInContext(extract('function clearCatalogStop(){','function stopCatalogCheck(root,crypt){')+extract('function pollJob(root,job,meta,done){','function resumeRunningProfile(root){'),ctx);
  ctx.pollJob({},'profile',{mode:'profile',profile:'clean'});await delay();
  if(dohCalls!==1||!rendered||rendered.regional_mode!=='isp')throw Error('regional mode lost after profile apply');
}
async function testSlotDraft(){
  const ctx={state:{busy:false,pageNotice:{}},window:{dmState:{}},slotLabel:x=>'DNS '+x,renderSlots:()=>{},refresh:()=>Promise.resolve(),setAction:()=>{},withRpcError:(s,e)=>s+e.message,awaitSettingResult:r=>Promise.resolve(r),callSlotDomains:()=>Promise.resolve({ok:false,error:'bad domain'})};
  vm.createContext(ctx);vm.runInContext(extract('function saveSlotDomains(slot,input,general,root){','function refreshDeviceDnsPanels(root,announce){'),ctx);
  vm.runInContext(extract('function localOperationFeedback(','function setSettingFeedback('),ctx);
  ctx.saveSlotDomains('1',{value:'bad domain'},{checked:true},{});await delay();
  if(ctx.state.slotDomainDrafts['1']!=='bad domain'||ctx.state.slotGeneralDrafts['1']!==1||ctx.state.slotDomainNotice.text!=='bad domain'||ctx.state.slotDomainNotice.type!=='error'||ctx.state.slotDomainNotice.id!=='1')throw Error('domain draft or error lost');
  ctx.callSlotDomains=(slot,domains,general)=>{if(slot!=='1'||domains!=='example.com'||general!==0)throw Error('wrong DNS slot payload');return Promise.resolve({ok:true});};ctx.saveSlotDomains('1',{value:'example.com'},{checked:false},{});await delay();
  if((Object.prototype.hasOwnProperty.call(ctx.state.slotDomainDrafts,'1')||Object.prototype.hasOwnProperty.call(ctx.state.slotGeneralDrafts,'1')))throw Error('saved domain draft was not cleared');
}
async function testDeviceSave(){
  let renders=[];
  const ctx={state:{busy:false,jobRunning:false,pageNotice:{}},window:{dmState:{},dmLanDevices:{}},renderDeviceDns:()=>renders.push(ctx.state.busy),setAction:()=>{},withRpcError:(s,e)=>s+e.message,awaitSettingResult:r=>Promise.resolve(r),callSetDeviceDns:()=>Promise.resolve({ok:true}),callLanDevices:()=>Promise.resolve({ok:true,devices:[]})};
  vm.createContext(ctx);vm.runInContext(extract('function refreshDeviceDnsPanels(root,announce){','function slotOptionsForCatalog(cat){'),ctx);
  vm.runInContext(extract('function localOperationFeedback(','function setSettingFeedback('),ctx);
  ctx.saveDeviceDns('aa:bb:cc:dd:ee:ff',{querySelectorAll:()=>[{checked:true,value:'1',getAttribute:()=> '1'}]},{});await delay();
  if(renders[0]!==true||ctx.state.busy||ctx.state.deviceBindingNotice.type!=='ok'||!ctx.state.deviceBindingNotice.text.includes('сохранена'))throw Error('device save state missing');
}
async function testCatalogError(){
  let resolveFirst,rendered=[];
  const state={catalogLoading:false,category:'all',offset:0,limit:18,pageNotice:{}};
  const root={},ctx={state,window:{dmCatalog:{servers:[{id:'stale'}]},dmState:{engine_installed:1},dmCurrentRoot:root},rootAlive:r=>r===root,currentRoute:()=> 'catalog',catalogCategory:()=>state.category,callCatalog:()=>new Promise(resolve=>{resolveFirst=resolve;}),renderCatalog:()=>rendered.push(state.catalogLoading),renderCatalogBody:()=>{},withRpcError:(s,e)=>s+' '+e.message};
  vm.createContext(ctx);
  vm.runInContext(extract('// dnsproxy measurements are scoped','function dnsproxyCatalogItem'),ctx);
  vm.runInContext(extract('function catalogEngine(st){','function catalogContextCurrent(')+extract('function catalogSelectorFor(','function catalogSortControl(')+extract('function loadCatalog(root,focusSelector){','function showLog(root,fromAuto){'),ctx);
  const pending=ctx.loadCatalog(root);if(!state.catalogLoading||rendered[0]!==true)throw Error('catalog controls were not locked while loading');
  resolveFirst({ok:false,error:'failed'});await pending;
  if(ctx.window.dmCatalog!==null||!state.pageNotice.catalog.includes('failed')||state.catalogLoading)throw Error('catalog failure or stale entries hidden');
  ctx.callCatalog=()=>Promise.resolve({ok:true,servers:[]});await ctx.loadCatalog(root);
  if(state.pageNotice.catalog||state.catalogLoading||!state.catalogLoaded)throw Error('catalog retry did not clear error and unlock controls');
}
async function testFoldState(){
  const ctx={state:{},E:(tag,attrs,children)=>({tag,attrs,children,isConnected:true,open:Object.prototype.hasOwnProperty.call(attrs,'open'),addEventListener(name,fn){this[name]=fn;}})};
  vm.createContext(ctx);vm.runInContext(extract('function foldSection(key,summary,content,classes){','function renderSlots(root,st){'),ctx);
  const first=ctx.foldSection('slot-1','Domains',{},'');
  if(first.open)throw Error('section should start closed');
  first.open=true;first.toggle();
  const second=ctx.foldSection('slot-1','Domains',{},'');
  if(!second.open)throw Error('open section not restored');
  second.open=false;second.toggle();
  if(ctx.foldSection('slot-1','Domains',{},'').open)throw Error('closed section not restored');
  first.isConnected=false;first.toggle();
  if(ctx.foldSection('slot-1','Domains',{},'').open)throw Error('detached section clobbered the latest state');
  if(ctx.foldSection('device-a','Device',{},'').open)throw Error('section state leaked to another entry');
}
async function testCustomDnsFeedback(){
  let reply={ok:false,error:'Этот DoH URL уже есть в каталоге: Пример'};
  let savedArgs=null;
  const root={};
  const ctx={awaitSettingResult:r=>Promise.resolve(r),state:{busy:false,pageNotice:{}},window:{dmCurrentRoot:root,dmState:{engine_installed:1}},rootAlive:()=>true,currentRoute:()=> 'catalog',dnscryptOptions:st=>({protocol:st.dnscrypt_protocol}),renderCatalog:()=>{},refresh:()=>Promise.resolve(),setAction:()=>{},withRpcError:(s,e)=>s+e.message,callAddCustomDns:(...args)=>{savedArgs=args;return Promise.resolve(reply);}};
  vm.createContext(ctx);vm.runInContext(extract('function catalogEngine(st){','function isUserDnsRecord(d){'),ctx);
  const name={value:'Мой DNS'},url={value:'https://example.org/dns-query'};
  ctx.saveCustomDns(name,url,root,'doh','https-dns-proxy');await delay();
  if(ctx.state.customDnsNotice.type!=='error'||!ctx.state.customDnsNotice.text.includes('Пример')||ctx.state.customDnsDraft.url!==url.value||ctx.state.customDnsDraft.name!==name.value)throw Error('duplicate message or input lost');
  ctx.callAddCustomDns=()=>Promise.reject(Error('timeout'));ctx.saveCustomDns(name,url,root,'doh','https-dns-proxy');await delay();
  if(ctx.state.customDnsNotice.type!=='error'||!ctx.state.customDnsNotice.text.includes('timeout')||ctx.state.customDnsDraft.url!==url.value)throw Error('RPC failure or input lost');
  ctx.callAddCustomDns=(...args)=>{savedArgs=args;return Promise.resolve(reply);};
  reply={ok:true,name:'Мой DNS'};ctx.saveCustomDns(name,url,root,'doh','https-dns-proxy');await delay();
  if(ctx.state.customDnsNotice.type!=='ok'||ctx.state.customDnsDraft.url||ctx.state.customDnsDraft.name||ctx.state.category!=='custom')throw Error('custom DNS success feedback incorrect');
  reply={ok:true,name:'Мой DNSCrypt'};const stamp={value:'sdns://valid-stamp'};ctx.window.dmState={dnscrypt_engine:'dnscrypt-proxy2',dnscrypt_protocol:'mixed'};ctx.saveCustomDns({value:'Мой DNSCrypt'},stamp,root,'dnscrypt','dnscrypt-proxy2');await delay();
  if(savedArgs[2]!=='dnscrypt'||ctx.state.catalogProtocol!=='native'||ctx.state.customDnscryptNotice.type!=='ok'||ctx.state.customDnscryptDraft.url)throw Error('custom DNSCrypt flow did not select the native catalog or preserve the result');
  for(const mode of ['mixed','native']){
    ctx.window.dmState={dnscrypt_engine:'dnscrypt-proxy2',dnscrypt_protocol:mode};
    ctx.state.catalogProtocol='native';ctx.state.catalogCountry='de';ctx.state.offset=18;
    ctx.saveCustomDns(name,url,root,'doh','dnscrypt-proxy2');await delay();
    const expected=mode==='mixed'?'добавьте в набор DNSCrypt':'нужен режим DNSCrypt';
    if(savedArgs[2]!=='doh'||ctx.state.catalogProtocol!=='doh'||ctx.state.catalogCountry!=='all'||ctx.state.offset!==0||ctx.state.category!=='custom'||!ctx.state.customDnsNotice.text.includes(expected)||ctx.state.customDnsNotice.text.includes('назначьте в слот'))throw Error('wrong DoH save flow for DNSCrypt '+mode);
  }
  ctx.window.dmState={dnscrypt_engine:'dnsproxy'};ctx.saveCustomDns(name,url,root,'doh','dnsproxy');await delay();
  assert.match(ctx.state.customDnsNotice.text,/добавьте его в набор и примените набор/);assert.doesNotMatch(ctx.state.customDnsNotice.text,/назначьте в слот/);assert.equal(ctx.state.catalogProtocol,'doh');
  savedArgs=null;ctx.saveCustomDns(name,url,root,'doh','https-dns-proxy');await delay();assert.equal(savedArgs,null,'changed engine must not submit stale form');
  ctx.saveCustomDns(name,url,{},'doh','dnsproxy');await delay();assert.equal(savedArgs,null,'detached root must not submit');
}
async function testBootstrapForm(){
  let sent=null, redraws=0, focus=0;
  const ctx={state:{busy:false,jobRunning:false},window:{dmState:{}},E:(tag,attrs,children)=>({tag,attrs,children,value:attrs.value||'',checked:Object.prototype.hasOwnProperty.call(attrs,'checked'),disabled:false,focus(){focus++;},replaceChildren(...v){this.children=v;},addEventListener(k,f){this[k]=f;}}),btn:(label,klass,click,attrs)=>({tag:'button',attrs,label,click,setAttribute(k,v){this.attrs[k]=v;},classList:{toggle(){}}}),card:(title,children)=>({tag:'card',children}),foldSection:(key,summary,content)=>content,renderDoH:()=>{redraws++;},refresh:()=>Promise.resolve(),awaitSettingResult:r=>Promise.resolve(r),withRpcError:(s,e)=>s+e.message,callBootstrap:(m,a,ids,extra)=>{sent=[m,a,ids,extra];return Promise.resolve({ok:true});}};
  ctx.URL=URL;
  vm.createContext(ctx);vm.runInContext(extract('function managedFeedback(','function localOperationFeedback(')+extract('var bootstrapPresets=[','function renderDoH(root,st){'),ctx);
  function form(st){
    const tree=ctx.renderBootstrap({},st||{});
    function find(n,p){if(!n||typeof n!=='object')return;if(p(n))return n;for(const c of Array.isArray(n.children)?n.children:[]){const node=find(c,p);if(node)return node;}}
    const byClass=c=>find(tree,n=>n.attrs&&n.attrs.class===c);
    return {options:byClass('dm-bootstrap-options').children, custom:byClass('dm-bootstrap-custom'),
      mode:byClass('dm-seg dm-bootstrap-mode-options').children, actions:byClass('dm-bootstrap-actions').children,
      input:byClass('dm-bootstrap-extra').children[1], warning:byClass('dm-inline-msg info'), applied:byClass('dm-bootstrap-applied')};
  }
  const f=form(),modes=f.mode,choices=f.options,actions=[f.input,f.actions[1]];
  if(modes[0].attrs['aria-pressed']!=='true'||modes[1].attrs['aria-pressed']!=='false')throw Error('default mode is not visibly selected');
  if(!f.custom.hidden||!f.input.disabled||!choices.every(row=>row.children[0].disabled))throw Error('default mode exposes custom controls');
  modes[1].click();choices[0].children[0].checked=true;choices[0].children[0].change();choices[1].children[0].checked=true;choices[1].children[0].change();
  actions[0].value='https://invalid.example';actions[0].input();actions[1].click();
  if(sent||focus!==1||redraws!==0||ctx.state.bootstrapNotice.type!=='error')throw Error('invalid IP did not produce inline error and preserve form');
  for(const ip of ['999.999.999.999','::::','1::2::3','::','0:0:0:0:0:0:0:1','01.1.1.1','127.0.0.1','224.1.2.3','0.1.2.3','[2001:db8::1]','2001:db8:1','2001:db8::11111']){
    const priorFocus=focus;
    actions[0].value='9.9.9.9,'+ip;actions[0].input();actions[1].click();
    if(sent||focus!==priorFocus+1||redraws||ctx.state.bootstrapNotice.type!=='error'||actions[0].value!=='9.9.9.9,'+ip)throw Error('invalid bootstrap address accepted or draft lost: '+ip);
  }
  for(const ip of ['192.0.2.1','2001:DB8::1','2001:db8:1:2:3:4:5:6','fe80::a','1::']){
    if(!ctx.bootstrapAddressValid(ip))throw Error('valid bootstrap address rejected: '+ip);
  }
  actions[0].value='9.9.9.9,1.1.1.1';actions[0].input();
  if(f.actions[0].textContent!=='Выбрано 9 из 48 адресов')throw Error('unique address count is incorrect');
  modes[0].click();
  if(!f.custom.hidden||!f.input.disabled||!choices[0].children[0].checked)throw Error('default toggle discards draft');
  modes[1].click();
  if(modes[1].attrs['aria-pressed']!=='true'||f.custom.hidden||f.input.disabled)throw Error('chosen mode did not reveal controls');
  actions[1].click();await delay();
  if(!sent||sent[0]!=='custom'||sent[1].split(',').length!==9||!sent[1].includes('9.9.9.9')||ctx.state.bootstrapNotice.type!=='ok'||ctx.state.bootstrapDraft!==null)throw Error('bootstrap combined form values incorrect');
  if(sent[2]!=='cloudflare,google'||sent[3]!=='9.9.9.9,1.1.1.1')throw Error('bootstrap selection metadata lost');
  const restored=ctx.bootstrapSplitSelection(sent[1]);
  if(restored.ids.join(',')!=='cloudflare,google'||restored.addresses!=='9.9.9.9')throw Error('bootstrap combined selection was not restored');
  if(ctx.bootstrapSplitSelection('').mode!=='default')throw Error('default bootstrap mode lost');
  const all=ctx.bootstrapComposeSelection(ctx.bootstrapPresets.map(p=>p.id),'').split(',');
  if(all.length<30||all.length>48||all.some(ip=>!require('net').isIP(ip)))throw Error('invalid or excessive preset addresses');
  ctx.bootstrapPresets[0].ips='1.1.1.9,1.0.0.9';
  const withMetadata=ctx.bootstrapSplitSelection(sent[1],sent[2],sent[3],sent[1]);
  if(withMetadata.ids.join(',')!=='cloudflare,google'||withMetadata.addresses!==sent[3])throw Error('saved choices lost after provider update');
  const updated=form({bootstrap_selected:sent[1],bootstrap_preset_ids:sent[2],bootstrap_extra:sent[3],bootstrap_metadata_snapshot:sent[1]});
  if(!updated.warning||!updated.options[0].children[0].checked||!updated.options[1].children[0].checked)throw Error('updated preset selection or warning not displayed');
  const legacy=ctx.bootstrapSplitSelection(sent[1]);
  if(legacy.ids.join(',')!=='cloudflare,google'||legacy.addresses!=='9.9.9.9')throw Error('legacy choices lost after provider update');
  const stale=ctx.bootstrapSplitSelection(sent[1],'wrong','', 'not-the-current-snapshot');
  if(stale.ids.join(',')!=='cloudflare,google')throw Error('stale metadata was trusted');
  const before=sent.slice();ctx.bootstrapPresets.shift();
  const savedState={bootstrap_selected:before[1],bootstrap_preset_ids:before[2],bootstrap_extra:before[3],bootstrap_metadata_snapshot:before[1]};
  const missing=form(savedState);
  if(!missing.options.some(x=>x.children[1].children[0].children.includes('cloudflare')))throw Error('removed preset was silently discarded');
  sent=null;missing.actions[1].click();
  if(sent||ctx.state.bootstrapNotice.type!=='error')throw Error('removed preset applied without explicit removal');
  ctx.state.busy=true;const pending=form(savedState);
  if(!pending.mode.every(button=>button.attrs.disabled)||!pending.input.disabled||!pending.options.every(row=>row.children[0].disabled)||!pending.actions[1].attrs.disabled)throw Error('pending Bootstrap apply leaves a draft editable');
  ctx.state.busy=false;const reset=form(savedState);
  reset.mode[0].click();reset.actions[1].click();await delay();
  if(sent.join('|')!=='default|||')throw Error('default mode incorrectly submitted an inactive draft');
}
async function testLogScroll(){
  let buttons=[], refreshes=0, searchInput;
  function node(tag,attrs={},children=[]){
    const classes=new Set(String(attrs.class||'').split(' '));
    let n={tag,attrs,children:[],textContent:'',scrollTop:0,scrollHeight:1000,clientHeight:100,on:{},
      classList:{toggle:(key,on)=>on?classes.add(key):classes.delete(key),remove:key=>classes.delete(key)},
      setAttribute:(key,value)=>{attrs[key]=value;},removeAttribute:key=>{delete attrs[key];},
      addEventListener:(key,fn)=>{n.on[key]=fn;},focus:()=>{},
      appendChild(c){this.children.push(c);c.parent=this;return c;},
      replaceChildren(){this.children=[];},
      insertBefore(c,at){if(c.parent)c.remove();const i=this.children.indexOf(at);this.children.splice(i<0?this.children.length:i,0,c);c.parent=this;},
      remove(){const i=this.parent.children.indexOf(this);if(i>=0)this.parent.children.splice(i,1);}
    };
    Object.defineProperties(n,{firstElementChild:{get:()=>n.children[0]||null},nextElementSibling:{get:()=>n.parent.children[n.parent.children.indexOf(n)+1]||null}});
    for(const c of Array.isArray(children)?children:[children])if(typeof c==='string')n.textContent+=c;else if(c)n.appendChild(c);
    if(tag==='input')searchInput=n;
    return n;
  }
  const panel=node('panel'), root={querySelector:()=>panel};
  const dc=(sec,name,code='PASS',server='resolver.1',duration='0ms')=>'[2026-12-11 13:06:'+sec+']\t127.0.0.1\t'+name+'\tA\t'+code+'\t'+duration+'\t'+server;
  const old=dc('01','old.example'), newer=dc('02','new.example','NXDOMAIN'), extra=dc('03','extra.example');
  const ctx={state:{pageNotice:{},logLoaded:true,logText:'[2026-12-11 13:06:01] Service started',queryLog:old+'\n'+newer,queryStatus:'enabled'},
    flowLocalAddress:ip=>ip==='127.0.0.1'||ip==='::1',flowTypeLabel:()=> 'IPv4',
    E:node,badge:(kind,text)=>node('span',{class:kind},text),
    btn:(label,cls,fn,attrs)=>{let b=node('button',attrs,label);b.click=fn;buttons.push(b);return b;},showLog:()=>{refreshes++;},toggleLogAuto:()=>{},
    card:(name,children)=>node('card',{},children)};
  vm.createContext(ctx);
  vm.runInContext(extract('function clientAddressKey(addr){','function flowLogEvent(engine,line){'),ctx);
  vm.runInContext(extract('function animateReading(node){','function internetStatusBadge(){'),ctx);
  vm.runInContext(extract('function managedFeedback(','function localOperationFeedback(')+extract('function journalQueryRow(raw){','function render(root,st){'),ctx);
  let row=ctx.journalQueryRow(dc('01','cached.example','PASS','-  ·  кэш DNSCrypt  ·  запросов: 14'));
  assert.equal(row.source,'Кэш DNSCrypt');assert.equal(row.count,14);assert.equal(row.client,'');
  assert.equal(ctx.journalQueryRow(dc('02','plain.example','PASS','-')).source,'Источник не указан');
  assert.equal(ctx.journalQueryRow(newer).tone,'muted');
  row=ctx.journalQueryRow('Fri Dec 11 13:06:00 2026 daemon.info dnsmasq[5]: 22 192.168.1.3/10 query[AAAA] known.example from 192.168.1.3');
  assert.equal(row.client,'192.168.1.3');assert.equal(row.result,'Запрос принят');assert.equal(row.ms,'—');
  assert.equal(ctx.journalEventRow('Fri Dec 11 13:06:00 2026 daemon.err dns-manager: Broken').level,'Ошибка');
  ctx.renderLog(root);const ui=panel.__dmJournal;const view=ui.view, original=view.body.children[0];
  assert.equal(view.node.scrollTop,1000);
  ui.auto.disabled=true;ui.search.disabled=true;ctx.state.statusFromCache=true;ctx.renderLog(root);
  assert.equal(ui.auto.disabled,true);
  ctx.state.statusFromCache=false;ctx.renderLog(root);
  assert.equal(ui.auto.disabled,false);assert.equal(ui.search.disabled,false);
  view.node.scrollTop=100;ctx.state.queryLog=old+'\n'+newer+'\n'+extra;ctx.renderLog(root,true);
  assert.equal(view.node.scrollTop,100);assert.equal(view.body.children.length,2);assert.equal(ui.pending.hidden,false);
  assert.match(ui.pending.textContent,/строк: 1/);
  ui.pending.click();assert.equal(ui.view,view);assert.equal(view.body.children[0],original);assert.equal(view.body.children.length,3);
  assert.equal(ui.raw.textContent,old+'\n'+newer+'\n'+extra);
  const added=dc('04','latest.example');ctx.state.queryLog=newer+'\n'+extra+'\n'+added;ctx.renderLog(root,true);
  assert.equal(ui.view,view);assert.equal(view.body.children.length,3);assert.notEqual(view.body.children[0],original);
  assert.equal(view.labels.at(-1),'Задержка');
  assert.match(view.body.children[0].children.at(-1).textContent,/ мс/);
  const select=(el,value)=>{el.value=value;el.on.change();};
  const keptRow=view.body.children[0], loadedRaw=ui.raw.textContent;
  select(ui.resultFilter,'Имя не найдено');
  assert.equal(view.body.children.length,1);assert.equal(view.body.children[0],keptRow);
  assert.match(ui.filterCount.textContent,/1 из 3/);
  assert.equal(ui.raw.textContent,loadedRaw);assert.equal(refreshes,0);
  select(ui.sourceFilter,'unknown');
  assert.equal(view.body.children.length,0);assert.equal(ui.area.hidden,true);
  assert.match(ui.message.textContent,/строк нет/);assert.equal(ui.details.hidden,false);
  const aCache=dc('05','cache.example','NXDOMAIN','-  ·  кэш DNSCrypt');
  ctx.state.queryLog=loadedRaw+'\n'+aCache;view.node.scrollTop=1000;ctx.renderLog(root,true);
  assert.equal(view.body.children.length,0);assert.equal(ui.sourceFilter.value,'unknown');
  select(ui.sourceFilter,'cache');
  assert.equal(view.body.children.length,1);assert.equal(ui.area.hidden,false);
  assert.match(view.body.children[0].children[1].children[0].textContent,/cache[.]example/);
  select(ui.resultFilter,'');select(ui.sourceFilter,'');
  assert.equal(view.body.children.length,4);assert.equal(refreshes,0);
  select(ui.resultFilter,'Ответ получен');
  ctx.document={activeElement:ui.resultFilter};
  const refusal=dc('06','refused.example','REFUSED','resolver.2');
  const late=dc('07','late.example','PASS','resolver.2');
  ctx.state.queryLog=loadedRaw+'\n'+refusal+'\n'+late;
  view.node.scrollTop=1000;ctx.renderLog(root,true);
  assert.match(ui.raw.textContent,/refused[.]example/);
  assert.equal(view.body.children.length,3);
  assert.equal(ui.resultFilter.value,'Ответ получен');
  assert.equal(ui.resultFilter.children.some(opt=>opt.attrs.value==='Отказ DNS'),false);
  ctx.document.activeElement=null;ui.resultFilter.on.blur();
  assert.equal(ui.resultFilter.children.some(opt=>opt.attrs.value==='Отказ DNS'),true);
  select(ui.resultFilter,'');
  const stormA=dc('10','vienna.example','PASS','cs-austria');
  const stormB=dc('11','atlanta.example','SERVER_TIMEOUT','cs-ga');
  const pt=dc('12','porto.example','PASS','dnscry.pt-tirana-ipv4');
  const nwps=dc('13','nord.example','PASS','nwps.fi');
  const quad=dc('14','quad.example','PASS','quad9-dnscrypt-ip4-nofilter-ecs-pri');
  const unknown=dc('15','other.example','PASS','cs-unknown-for-test');
  ctx.state.queryLog=[stormA,stormB,pt,nwps,quad,unknown].join('\n');ctx.renderLog(root);
  assert.equal(ui.sourceFilter.children.filter(o=>o.attrs.value==='storm').length,1);
  assert.ok(ui.sourceFilter.children.some(o=>o.textContent==='DNSCry.pt'));
  assert.ok(ui.sourceFilter.children.some(o=>o.textContent==='Другие резолверы'));
  assert.match(ctx.journalSourceInfo(ctx.journalQueryRow(quad)).note,/Без блокировки угроз · ECS · DNSCrypt · IPv4/);
  assert.equal(ctx.journalSourceInfo(ctx.journalQueryRow(unknown)).title,'cs-unknown-for-test');
  assert.match(ctx.journalSourceInfo(ctx.journalQueryRow(nwps)).note,/Хельсинки/);
  select(ui.sourceFilter,'storm');assert.equal(view.body.children.length,2);
  assert.equal(ui.resolverFilter.hidden,false);assert.equal(view.body.children[1].children[4].children[0].tag,'details');
  assert.match(ui.resolverFilter.children.find(o=>o.attrs.value==='cs-ga').textContent,/Атланта/);
  select(ui.resolverFilter,'cs-ga');assert.equal(view.body.children.length,1);
  ctx.state.queryLog=stormA+'\n'+pt;ctx.renderLog(root,true);
  assert.equal(view.body.children.length,0);assert.equal(ui.resolverFilter.value,'cs-ga');
  select(ui.sourceFilter,'pt');assert.equal(view.body.children.length,1);
  assert.equal(ui.resolverFilter.hidden,true);assert.equal(ctx.state.journalResolver,'');
  assert.equal(ui.raw.textContent,stormA+'\n'+pt);
  ctx.state.queryEngine='dnsmasq';
  ctx.state.queryLog='Fri Dec 11 13:06:00 2026 daemon.info dnsmasq[5]: query[A] example.org from 192.168.1.3';
  ctx.renderLog(root);
  assert.equal(ui.view.labels.length,5);assert.equal(ui.view.body.children[0].children.length,5);
  assert.match(ui.hint.textContent,/не измеряет время ответа/);
  assert.equal(ui.sourceFilter.hidden,true);assert.equal(ui.resolverFilter.hidden,true);
  let dnsmasqCell=ui.view.body.children[0].children[4];
  assert.equal(dnsmasqCell.children[0].textContent,'dnsmasq');
  assert.equal(dnsmasqCell.children[1].textContent,'Резолвер не указан');
  ctx.state.journalOperator='';
  const same='Fri Dec 11 13:06:00 2026 daemon.info dnsmasq[5]: query[A] example.org from ';
  const mixed=same+'192.168.1.3\n'+same+'192.168.1.4';
  ctx.stripAnsi=String;
  const mixedLog=mixed+'\n'+dc('01','example.org','PASS','cs-ga');
  ctx.journalAcceptLog({log:'[2026-12-11 13:06:01] Service started',log_engine:'dnscrypt',query_engine:'mixed',query_view:'all',query_status:'enabled',query_log:mixedLog},'',true,'all');
  ctx.state.localClientHints={at:Date.now(),names:{'192.168.1.3':'Телефон','192.168.1.4':'Ноутбук'}};
  ctx.renderLog(root);
  assert.equal(ui.queries.textContent,'DNS-запросы');assert.equal(ui.devices,undefined);
  assert.equal(ui.view.body.children.length,3);
  assert.equal(ui.view.body.children[0].children[1].children.at(-1).textContent,'Телефон · 192.168.1.3');
  assert.equal(ui.view.body.children[1].children[1].children.at(-1).textContent,'Ноутбук · 192.168.1.4');
  assert.equal(ui.view.body.children[2].children[1].children.at(-1).textContent,'Запись DNSCrypt');
  assert.equal(ui.view.body.children[0].children.at(-1).textContent,'—');
  assert.match(ui.view.body.children[2].children.at(-1).textContent,/ мс/);
  assert.equal(ui.resultFilter.hidden,false);
  select(ui.sourceFilter,'arrival');assert.equal(ctx.journalLogView(),'devices');
  ctx.journalAcceptLog({log_engine:'dnscrypt',query_engine:'dnsmasq',query_log:mixed,query_status:'enabled'},'',true,'devices');ctx.renderLog(root);
  assert.equal(ui.view.body.children.length,2);assert.equal(ui.sourceFilter.hidden,false);
  assert.equal(ui.view.labels.length,5);
  select(ui.sourceFilter,'storm');assert.equal(ctx.journalLogView(),'all');
  ctx.journalAcceptLog({log:'[2026-12-11 13:06:01] Service started',log_engine:'dnscrypt',query_engine:'mixed',query_log:mixedLog,query_status:'enabled'},'',true,'all');ctx.renderLog(root);
  assert.equal(ui.view.body.children.length,1);
  select(ui.sourceFilter,'');assert.equal(ui.view.body.children.length,3);
  ui.mask.click();assert.equal(ui.raw.textContent,'');
  assert.equal(ui.view.body.children[0].children[1].children.at(-1).textContent,'Клиент скрыт');
  ui.mask.click();
  ctx.journalAcceptLog({log:'[2026-12-11 13:06:01] Service started',log_engine:'dnsmasq',query_engine:'dnsmasq',query_view:'all',query_status:'enabled',query_log:mixed},'',true,'all');
  ctx.renderLog(root);assert.equal(ui.view.labels.length,5);assert.equal(ui.view.body.children.length,2);
  ctx.state.logEngine='dnscrypt';
  refreshes=0;
  ctx.state.queryEngine='dnscrypt';ctx.state.queryLog=newer+'\n'+extra+'\n'+added;ctx.renderLog(root);
  assert.equal(ui.view.labels.at(-1),'Задержка');
  ui.events.click();assert.match(ui.raw.textContent,/Service started/);assert.equal(ui.rowFilters.hidden,true);
  ui.queries.click();assert.match(ui.raw.textContent,/latest.example/);
  searchInput.value=' Example.COM ';searchInput.on.keydown({key:'Enter',preventDefault:()=>{}});assert.equal(ctx.state.querySearch,'Example.COM');
  ui.group.click();assert.equal(ctx.state.queryGroup,false);
  ui.reload.click();assert.equal(refreshes,5);
  ctx.state.queryLog='';ctx.state.queryStatus='disabled';ctx.state.queryLogSearch='Example.COM';ctx.state.queryLogGrouped=false;ctx.renderLog(root);
  assert.match(ui.message.textContent,/выключен/);assert.equal(ui.raw.textContent,'');
  ctx.state.queryStatus='unsupported';ctx.renderLog(root);assert.match(ui.message.textContent,/недоступно/);
  const localKV=new Map();
  ctx.window={sessionStorage:{getItem:key=>localKV.get(key),setItem:(key,value)=>localKV.set(key,value)}};
  ctx.state.queryStatus='enabled';ctx.state.queryLog=dc('09','private.example').replace('127.0.0.1','192.0.2.42');
  ctx.renderLog(root);assert.equal(ui.view.body.children[0].children[1].children.at(-1).textContent,'192.0.2.42');
  assert.match(ui.raw.textContent,/192[.]0[.]2[.]42/);
  const beforeMask=refreshes;
  ui.mask.click();
  assert.equal(ui.mask.attrs['aria-pressed'],'true');assert.equal(ui.details.hidden,true);assert.equal(ui.raw.textContent,'');
  assert.equal(ui.view.body.children[0].children[1].children.at(-1).textContent,'Клиент скрыт');
  assert.equal(ctx.state.queryLog.includes('192.0.2.42'),true);assert.equal(refreshes,beforeMask);
  ctx.state.queryLog+='\n'+dc('10','fresh.example').replace('127.0.0.1','192.0.2.43');
  ctx.renderLog(root,true);assert.equal(ui.raw.textContent,'');
  assert.equal(ui.view.body.children.length,2);
  assert.equal(ui.view.body.children[1].children[1].children.at(-1).textContent,'Клиент скрыт');
  assert.equal(localKV.get('dns-manager.journal.hide-clients'),'1');
  delete ctx.state.journalHideClients;ctx.renderLog(root);assert.equal(ui.mask.attrs['aria-pressed'],'true');
  ui.events.click();assert.equal(ui.rowFilters.hidden,true);assert.match(ui.raw.textContent,/Service started/);
  const eventLines=Array.from({length:3},(_,s)=>[s===0?'Журнал DNS Manager:':s===1?'Фоновая проверка и события DNS Manager:':'События HTTPS DNS Proxy:',...Array.from({length:160},(_,i)=>'event '+s+'/'+i)].join('\n')).join('\n');
  ctx.state.logText=eventLines;ctx.renderLog(root);
  assert.equal(ui.view.body.children.length,123);assert.equal(ui.more.hidden,false);
  ui.more.click();assert.equal(ui.view.body.children.length,243);
  assert.equal(ui.raw.textContent,eventLines);
  ui.queries.click();assert.equal(ui.raw.textContent,'');
  ui.mask.click();assert.equal(ui.mask.attrs['aria-pressed'],'false');assert.match(ui.raw.textContent,/192[.]0[.]2[.]43/);
  assert.equal(ui.view.body.children[1].children[1].children.at(-1).textContent,'192.0.2.43');
}
async function testJournalReadModes(){
  let calls=[], deferred=[];
  const root={},state={logEngine:'dnscrypt',pageNotice:{},queryLog:'before'};
  const ctx={state,window:{dmCurrentRoot:root},rootAlive:r=>r===root,currentRoute:()=> 'log',
    stripAnsi:String,renderLog:()=>{},withRpcError:(title,e)=>title+' '+e.message,
    callLog:(...args)=>{calls.push(args);return new Promise(resolve=>deferred.push(resolve));}};
  vm.createContext(ctx);
  vm.runInContext(extract('function journalLogView(){','function journalAppendRow('),ctx);
  vm.runInContext(extract('function showLog(root,fromAuto){','var logAutoTimer=null;'),ctx);
  const settle=()=>delay();
  const response=(query,log='event')=>({ok:true,query_log:query,log,log_engine:'dnscrypt',query_engine:'mixed',query_status:'enabled'});
  const request=ctx.showLog(root,true);await settle();
  assert.deepEqual(calls[0],[160,'','1','all']);
  state.querySearch='first.example';await ctx.showLog(root);
  state.querySearch='latest.example';await ctx.showLog(root);
  deferred.shift()(response('stale unrelated snapshot'));await settle();
  assert.equal(state.queryLog,'before');
  assert.deepEqual(calls[1],[160,'latest.example','1','all']);
  assert.equal(calls.length,2);
  deferred.shift()(response('matching'));await request;
  assert.equal(state.queryLog,'matching');
  state.logTab='events';
  const events=ctx.showLog(root);await settle();
  assert.deepEqual(calls[2],[160,'','1','events']);
  deferred.shift()(response('','new event'));await events;
  assert.equal(state.logText,'new event');assert.equal(state.queryLog,'matching');
  state.logTab='queries';state.journalOperator='arrival';
  const devices=ctx.showLog(root);await settle();
  assert.deepEqual(calls[3],[160,'latest.example','1','devices']);
  deferred.shift()(response('device result'));await devices;
  assert.equal(state.queryLog,'device result');
}
async function testLogAutoRefresh(){
  let tick,cleared=0,refreshes=0,renders=0,interval=0;
  const root={contains:el=>!!el},state={logLoading:false},doc={hidden:false,activeElement:null};
  const ctx={state,document:doc,window:{dmCurrentRoot:root},rootAlive:()=>true,currentRoute:()=> 'log',
    setInterval:(fn,ms)=>{tick=fn;interval=ms;return 7;},clearInterval:()=>{cleared++;},showLog:()=>{refreshes++;},renderLog:()=>{renders++;}};
  vm.createContext(ctx);vm.runInContext(extract('var logAutoTimer=null;','var dashboardPollTimer=null, dashboardVisibility=null;'),ctx);
  ctx.toggleLogAuto(root);if(!state.logAuto||interval!==5000)throw Error('log auto refresh not enabled at 5 seconds');
  tick();if(refreshes!==1)throw Error('log auto refresh did not run');
  state.logLoading=true;tick();state.logLoading=false;doc.hidden=true;tick();doc.hidden=false;doc.activeElement={tagName:'INPUT'};tick();
  if(refreshes!==1)throw Error('log auto refresh interrupted input or ran while busy or hidden');
  doc.activeElement={tagName:'SELECT'};tick();tick();
  if(refreshes!==3)throw Error('log auto refresh stalled while a filter kept focus');
  doc.activeElement=null;ctx.toggleLogAuto(root);if(state.logAuto||cleared!==1||renders!==2)throw Error('log auto refresh did not stop');
  ctx.toggleLogAuto(root);ctx.window.dmCurrentRoot={};tick();if(state.logAuto||cleared!==2)throw Error('log auto refresh continued after navigation');
}
async function testHeaderCheckKind(){
  let children=[];
  const header={innerHTML:'',appendChild:x=>{children=x.children;}};
  const ctx={state:{},E:(tag,attrs,children)=>({children}),dateText:t=>t?String(t):'—',shortVal:x=>x||'—'};
  vm.createContext(ctx);vm.runInContext(extract('function renderHeader(root,st){','function setActiveTab(root,name){'),ctx);
  function text(st){ctx.renderHeader({querySelector:()=>header},st);return children.map(x=>x.children).join(' ');}
  ctx.state.statusFromCache=true;header.innerHTML='cached error';
  ctx.renderHeader({querySelector:()=>header},{});
  if(header.innerHTML!=='cached error')throw Error('watchdog removed a cached status error');
  ctx.state.statusFromCache=false;
  if(!text({last_full_test:100,last_full_test_scope:'all'}).includes('Проверка всего каталога: 100'))throw Error('full check label missing');
  if(!text({last_full_test:100,last_full_test_scope:'clean'}).includes('Проверка категории: 100 · Без фильтрации'))throw Error('category check label missing');
  if(!text({last_full_test:100,watchdog_last_check:200,watchdog_last_category:'clean'}).includes('Автопроверка слотов: 200 · Без фильтрации'))throw Error('automatic check label missing');
  if(!text({watchdog_last_check:200,watchdog_last_category:'dnscrypt',watchdog_dnscrypt_status:'OK'}).includes('Автопроверка DNSCrypt: 200 · отвечает'))throw Error('DNSCrypt success label missing');
  if(!text({watchdog_last_check:200,watchdog_last_category:'dnscrypt',watchdog_dnscrypt_status:'FAIL'}).includes('Автопроверка DNSCrypt: 200 · нет ответа'))throw Error('DNSCrypt failure label missing');
  if(!text({}).includes('Проверка DNS: не выполнялась'))throw Error('empty check label missing');
  children=[];ctx.renderHeader({__dmRoute:'dashboard',querySelector:()=>header},{},'Загружаю данные…');
  if(children.length)throw Error('initial loading duplicated in header');
  children=[];ctx.renderHeader({__dmRoute:'network',querySelector:()=>header},{last_full_test:100});
  if(children.length)throw Error('old check status appeared on an inner page');
  ctx.renderHeader({__dmRoute:'network',querySelector:()=>header},{},'Ошибка загрузки');
  if(!children.map(x=>x.children).join(' ').includes('Ошибка загрузки'))throw Error('inner page error was hidden');
}
async function testDnscryptAutoBadge(){
  const ctx={badge:(kind,label)=>({kind,label}),E:(tag,attrs,children)=>({tag,attrs,children})};
  vm.createContext(ctx);vm.runInContext(extract('function dnscryptAutoCheckBadge(st){','function watchdogComponentItem(st,wd,wdDetails){'),ctx);
  for(const [status,kind,label] of [['OK','dm-ok','отвечает'],['FAIL','dm-bad','нет ответа'],['','dm-muted','нет данных']]){
    const b=ctx.dnscryptAutoCheckBadge({watchdog_last_category:'dnscrypt',watchdog_dnscrypt_status:status});if(b.kind!==kind||b.label!==label)throw Error('incorrect DNSCrypt auto-check result');
  }
  if(ctx.dnscryptAutoCheckBadge({watchdog_last_category:'clean',watchdog_dnscrypt_status:'OK'}).label!=='нет данных')throw Error('old engine check incorrectly displayed');
}
async function testDoHRemove(){
  let request;const root={};
  const ctx={state:{busy:false,jobRunning:false,pageNotice:{}},window:{dmCurrentRoot:root,dmState:{ok:true,engine_installed:1,doh:'yes',slots:[{slot:'1',id:'old'}]}},rootAlive:r=>r===root,currentRoute:()=> 'doh',slotLabel:s=>'DNS '+s,confirmAction:(title,rows,fn)=>fn(),renderDoH:()=>{},callSlot:(...args)=>{request=args;return Promise.resolve({ok:true});},awaitSettingResult:x=>Promise.resolve(x),setAction:()=>{},refresh:()=>Promise.resolve(),withRpcError:(s,e)=>s+e};
  vm.createContext(ctx);vm.runInContext(extract('function dnsEnginePresentation(st){','function renderOverviewLoading(root){')+extract('function removeSelectedSlot(d,root){','// Public resolver addresses'),ctx);
  ctx.removeSelectedSlot({slot:'1',id:'old',name:'Old'},root);await delay();
  if(!request||request.join('|')!=='1||old'||ctx.state.busy||!ctx.state.pageNotice.doh.includes('удалён'))throw Error('DoH removal did not preserve expected slot id or report success');
}
async function testBackgroundNavigation(){
  for(const id of ['update','combined']){
    let response={ok:true,status:'running'}, timers=[], notices=[], starts=0;
    const root={alive:true},state={updatingAll:false,jobRunning:false,busy:false,pageNotice:{}};
    const ctx={state,window:{dmCurrentRoot:root,dmState:{},setTimeout:fn=>timers.push(fn)},currentRoute:()=>'dashboard',
      ensureStatusPromise:()=>Promise.resolve({ok:true,luci_version:'3.30.167'}),invalidateRouteCaches:()=>{},applyStatusToCurrentRoot:()=>{},
      dmUiLoadedVersion:'3.30.167',document:{hidden:false},rootAlive:r=>r.alive,
      setTimeout,clearTimeout,callJob:()=>Promise.resolve(response),globalUpdateNotice:(m,k)=>notices.push([m,k]),
      renderOverview:()=>{},renderDoH:()=>{},refresh:()=>Promise.resolve(),
      displayDnsRows:()=>[{slot:'1',id:'one'}],callBackgroundUpdate:()=>{starts++;return Promise.resolve({ok:true});},
      callCombinedTest:()=>{starts++;return Promise.resolve({ok:true});}};
    vm.createContext(ctx);vm.runInContext(extract('function backgroundRequest(fn){','function uninstallManager(root){'),ctx);
    vm.runInContext(extract('function testCurrent(root){','function pollJob(root,job,meta,done){'),ctx);
    if(id==='update'){ctx.updateAll(root);ctx.updateAll(root);}else{ctx.testCurrent(root);ctx.testCurrent(root);}
    await delay();if(starts!==1||!timers.length)throw Error(id+' did not start once or show progress');
    root.alive=false;timers.shift()();response={ok:true,status:'done',result:'ok',output:'{"message":"Готово"}'};
    const next={alive:true};ctx.window.dmCurrentRoot=next;ctx.watchBackground(next,id);await delay();
    if(state.updatingAll||state.jobRunning)throw Error(id+' remained locked after return');
    if(id==='update'&&!notices.some(n=>n[0].includes('Готово')))throw Error('update result missing after return');
    if(id==='combined'&&state.currentTest.status!=='DONE')throw Error('DNS result missing after return');
  }
}
async function testBackgroundFailure(){
  let timers=[],notices=[];const root={alive:true},state={updatingAll:false,jobRunning:false,busy:false,pageNotice:{}};
  const ctx={state,window:{dmState:{},setTimeout:f=>timers.push(f)},rootAlive:r=>r.alive,setTimeout,clearTimeout,
    callJob:()=>Promise.resolve({ok:true,status:'failed',result:'fail',output:'{"message":"Ошибка загрузки"}'}),
    globalUpdateNotice:(m,k)=>notices.push([m,k]),renderOverview:()=>{},renderDoH:()=>{},refresh:()=>Promise.resolve(),
    callBackgroundUpdate:()=>Promise.resolve({ok:true})};
  vm.createContext(ctx);vm.runInContext(extract('function backgroundRequest(fn){','function uninstallManager(root){'),ctx);
  await ctx.updateAll(root);await delay();
  if(state.updatingAll||!notices.some(n=>n[1]==='error'&&n[0].includes('Ошибка загрузки')))throw Error('background failure not shown');
}
async function testBackgroundUnknown(){
  const root={alive:true},state={jobRunning:true,updatingAll:false,busy:false,pageNotice:{},currentTest:{status:'RUNNING'}};
  const ctx={state,window:{dmState:{},setTimeout:()=>{}},rootAlive:r=>r.alive,setTimeout,clearTimeout,
    callJob:()=>Promise.resolve({ok:false,error:'missing'}),globalUpdateNotice:()=>{},renderOverview:()=>{},renderDoH:()=>{},refresh:()=>Promise.resolve()};
  vm.createContext(ctx);vm.runInContext(extract('function backgroundRequest(fn){','function uninstallManager(root){'),ctx);
  ctx.watchBackground(root,'combined');await delay();
  if(state.jobRunning||state.currentTest.status!=='UNKNOWN'||!state.currentTest.message.includes('может продолжаться'))throw Error('unknown DNS result locked button or reported success');
}
async function testBackgroundStartTimeout(){
  for(const id of ['update','combined']){
    let timeoutFn,scheduled=[];const root={alive:true},state={updatingAll:false,jobRunning:false,busy:false,pageNotice:{}};
    const ctx={state,window:{dmState:{},setTimeout:f=>scheduled.push(f)},rootAlive:r=>r.alive,
      setTimeout:(f)=>{timeoutFn=f;return 1;},clearTimeout:()=>{},callJob:()=>Promise.resolve({ok:true,status:'running'}),
      globalUpdateNotice:()=>{},renderOverview:()=>{},renderDoH:()=>{},refresh:()=>Promise.resolve(),
      displayDnsRows:()=>[{id:'one',slot:'1'}],callBackgroundUpdate:()=>new Promise(()=>{}),callCombinedTest:()=>new Promise(()=>{})};
    vm.createContext(ctx);vm.runInContext(extract('function backgroundRequest(fn){','function uninstallManager(root){'),ctx);
    vm.runInContext(extract('function testCurrent(root){','function pollJob(root,job,meta,done){'),ctx);
    const pending=id==='update'?ctx.updateAll(root):ctx.testCurrent(root);
    if(!timeoutFn)throw Error('start timeout not armed');timeoutFn();await pending;await delay();
    if(id==='update'&&!state.updatingAll)throw Error('running update lost after start timeout');
    if(id==='combined'&&!state.jobRunning)throw Error('running DNS check lost after start timeout');
  }
}
async function testResumeCatalog(){
  for(const status of ['running','done']){
    let polled=0;const root={},state={jobRunning:false,pageNotice:{}};
    const ctx={state,rootAlive:()=>true,backgroundRequest:f=>f(),callJob:()=>Promise.resolve({ok:true,status,result:status==='done'?'ok':'',progress_done:'8',progress_total:'8',progress_ok:'5',progress_fail:'3'}),renderCatalog:()=>{},pollJob:()=>{polled++;}};
    vm.createContext(ctx);vm.runInContext(extract('function resumeCatalogTest(root){','function testAll(root,origin){'),ctx);
    ctx.resumeCatalogTest(root);await delay();
    if(status==='running'&&(!state.jobRunning||polled!==1))throw Error('catalog job was not resumed');
    if(status==='done'&&(state.fullTest.status!=='DONE'||state.catalogProgress.done!==8||state.catalogProgress.ok!==5||state.catalogProgress.fail!==3||state.pageNotice.catalog))throw Error('catalog result was not restored');
  }
}
async function testRegionalSelection(){
  for(const engine of ['https-dns-proxy','dnscrypt-proxy2']){
    const calls=[],state={busy:false,jobRunning:false,pendingRegional:null},root={},st={dnscrypt_engine:engine};let buttons=[],regionalContent=[];
    const ctx={state,st,regionalMode:'doh',hasGeneral:true,root,regionalContent,E:(tag,attrs,children)=>tag==='div'&&attrs.class==='dm-seg'?{appendChild:x=>buttons.push(x)}:{tag,children},btn:(text,cls,click,opts)=>({text,cls,click,opts}),setRegional:v=>calls.push(v),renderProfiles:()=>{}};
    vm.createContext(ctx);const snippet=extract("  var regionalChoices=E('div',{'class':'dm-seg'","  if(regionalMode==='legacy')regionalContent.push(");
    vm.runInContext(snippet,ctx);if(regionalContent.length!==1)throw Error('regional apply visible before changes');
    buttons.find(b=>b.text==='Яндекс DNS').click();if(calls.length||state.pendingRegional!==2)throw Error('regional selection applied early');
    buttons=[];regionalContent=[];ctx.regionalContent=regionalContent;vm.runInContext(snippet,ctx);const action=regionalContent[1].children[0];action.click();if(calls.join(',')!=='2')throw Error('regional change not applied');
    state.pendingRegional=2;buttons=[];regionalContent=[];ctx.regionalContent=regionalContent;vm.runInContext(snippet,ctx);buttons.find(b=>b.text.includes('Через')).click();
    if(state.pendingRegional!==null)throw Error('regional change not cancelled by selecting current mode');
  }
}
async function testSettingToggle(){
  const calls=[],state={busy:false,jobRunning:false,busySetting:''};
  const ctx={state,E:(tag,attrs,children)=>({tag,attrs,children}),badge:(kind,label)=>({kind,label}),settingFeedback:()=>null,setSetting:(...args)=>calls.push(args)};
  vm.createContext(ctx);vm.runInContext(extract('function networkWriteCurrent(','function watchdogCard(root,st){'),ctx);
  let card=ctx.settingToggle({},'Проверка','Описание',false,'watchdog',false),button=card.children[0];
  if(button.tag!=='button'||button.attrs.disabled||button.attrs['aria-pressed']!=='false')throw Error('setting toggle is not an accessible button');
  button.attrs.click();if(calls.length!==1||calls[0][0]!=='watchdog'||calls[0][1]!==1)throw Error('setting toggle did not enable DNS checking');
  card=ctx.settingToggle({},'Автозамена','Описание',false,'watchdog_autoreplace',true,'Сначала включите проверку DNS.');button=card.children[0];button.attrs.click();
  if(!button.attrs.disabled||calls.length!==1)throw Error('disabled setting toggle invoked RPC');
  state.busy=true;button=ctx.settingToggle({},'Проверка','Описание',true,'watchdog',false).children[0];button.attrs.click();
  if(!button.attrs.disabled||calls.length!==1)throw Error('busy setting toggle invoked RPC');
}
async function testDnscryptPoolPresentation(){
  const state={busy:false,jobRunning:false},root={};
  const ctx={state,window:{sessionStorage:{getItem:()=>null,setItem:()=>{}}},E:(tag,attrs,children)=>({tag,attrs,children}),dnscryptServerName:(st,id)=>id,badge:(kind,label)=>({kind,label}),dateText:()=> '17.11.2026, 12:00:00',
    btn:(label,cls,click,opts)=>({label,click,opts}),renderSlots:()=>{}};
  vm.createContext(ctx);vm.runInContext(extract('function dnscryptLatencyBadge(st,index){','function renderDoH(root,st){'),ctx);
  const st={dnscrypt_servers:['cloudflare'],dnscrypt_available_servers:['cloudflare','google'],dnscrypt_selected_server:'cloudflare'};
  st.dnscrypt_running=1;st.dnscrypt_server_latency={'manager-1':48};st.dnscrypt_server_latency_times={'manager-1':'17.11.2026,12:00:00'};
  const current=ctx.dnscryptCurrentPool(st);
  if(current.children[0].children[1].label!=='48 мс · замер DNSCrypt 17.11.2026, 12:00:00'||ctx.dnscryptLatencyBadge(st,1).label!=='нет данных')throw Error('DNSCrypt latency display incorrect');
  state.busy=true;state.dnscryptDiagnosticKind='test';state.dnscryptDiagnosticResult='';if(ctx.dnscryptLatencyBadge(st,0).label!=='Проверяю DNS…')throw Error('server checking state missing');state.busy=false;
  st.dnscrypt_server_checks={cloudflare:'OK:35'};st.dnscrypt_server_check_times={cloudflare:1000};st.dnscrypt_check_now=1050;if(ctx.dnscryptLatencyBadge(st,0).kind!=='dm-ok'||ctx.dnscryptLatencyBadge(st,0).label!=='35 мс · доступен · проверено 17.11.2026, 12:00:00')throw Error('fresh result not shown');
  st.dnscrypt_check_now=1400;if(ctx.dnscryptLatencyBadge(st,0).kind!=='dm-muted'||ctx.dnscryptLatencyBadge(st,0).label!=='35 мс · старая проверка · 17.11.2026, 12:00:00')throw Error('stale result shown as current');st.dnscrypt_check_now=1050;
  st.dnscrypt_server_checks={cloudflare:'fail'};if(ctx.dnscryptLatencyBadge(st,0).kind!=='dm-bad')throw Error('failed server not shown');
  st.dnscrypt_running=0;if(ctx.dnscryptLatencyBadge(st,0).label!=='нет данных')throw Error('stopped DNSCrypt showed old latency');
  if(current.children.length!==1||current.children[0].children[0].children!=='cloudflare')throw Error('current DNS list includes unused servers');
  const draft=ctx.dnscryptPoolDraft(st);
  if(draft.items.length!==1||draft.items[0].id!=='cloudflare')throw Error('draft does not begin with current pool');
  if(ctx.dnscryptPoolRows(st,root).children.length!==1)throw Error('pool editor does not show current server');
  st.dnscrypt_running=1;st.dnscrypt_server_checks={cloudflare:'OK:35'};
  ctx.window.sessionStorage.getItem=()=>JSON.stringify({base:'cloudflare',items:[{id:'google',name:'Google'},{id:'cloudflare',name:'Cloudflare'}]});
  const rows=ctx.dnscryptPoolRows(st,root).children;
  if(rows[0].children[1].children[0].label!=='ещё не применён')throw Error('draft server was shown as tested');
  if(rows[1].children[1].children[0].kind!=='dm-ok'||!rows[1].children[1].children[0].label.includes('35 мс'))throw Error('current server check was not matched by id');
  state.busy=true;state.dnscryptDiagnosticKind='test';state.dnscryptDiagnosticResult='';
  if(ctx.dnscryptPoolRows(st,root).children[1].children[1].children[0].label!=='Проверяю DNS…')throw Error('pool row does not show checking');
}
async function testProfileClickBothEngines(){
  for(const engine of ['dnscrypt-proxy2','https-dns-proxy']){
    const calls=[],state={busy:false,jobRunning:false,pendingProfile:''},root={};let buttons=[];
    const ctx={state,st:{dnscrypt_engine:engine,engine_installed:1},root,PROFILE:[['clean','Без фильтрации'],['privacy','Конфиденциальность'],['dnssec','DNSSEC']],activeProfileId:()=>'clean',dnscryptOptions:()=>({protocol:'mixed'}),dnscryptOptionsChanged:()=>false,
      E:(tag,attrs,children)=>attrs.class==='dm-seg dm-profile-seg'?{appendChild:b=>buttons.push(b)}:{tag,children},btn:(label,cls,click,opts)=>({label,click,opts}),applyProfile:(...args)=>calls.push(args),renderProfiles:()=>{}};
    vm.createContext(ctx);const snippet=extract("  var g=E('div',{'class':'dm-seg dm-profile-seg'","  var current=activeProfileLabel(st);");
    vm.runInContext(extract('function profileTiles(','function renderProfiles(root,st){'),ctx);
    vm.runInContext(snippet,ctx);if(!ctx.profileAction||ctx.profileAction.children[0].label!=='Проверить и обновить DNS')throw Error('profile recheck missing');
    if(buttons.length!==2||buttons.some(b=>b.opts['data-dm-profile-id']==='dnssec'))throw Error('DNSSEC repeated in the regular profile grid');
    if(buttons.some(b=>b.label.length!==2))throw Error('profile card should contain only title and purpose');
    ctx.profileAction.children[0].click();if(calls.length!==1||calls[0][0]!=='clean'||calls[0][2]!==true)throw Error('profile recheck did not use current profile');calls.length=0;
    buttons[1].click();if(calls.length||state.pendingProfile!=='privacy')throw Error('profile selection applied early');
    buttons=[];vm.runInContext(snippet,ctx);ctx.profileAction.children[0].click();if(calls.length!==1||calls[0][0]!=='privacy'||calls[0][2]!==true)throw Error('profile change not applied');
    state.pendingProfile='privacy';buttons=[];vm.runInContext(snippet,ctx);buttons[0].click();if(state.pendingProfile!=='')throw Error('profile change not cancelled by selecting current profile');
    buttons[1].click();buttons[1].click();if(state.pendingProfile)throw Error('repeat click did not cancel the draft');
    state.pendingProfile='privacy';state.dnscryptProtocol='native';state.dnscryptStrategy='first';
    buttons=[];vm.runInContext(snippet,ctx);ctx.profileAction.children.find(x=>x.label==='Отмена').click();
    if(state.pendingProfile||state.dnscryptProtocol||state.dnscryptStrategy||calls.length!==1)throw Error('Cancel did not undo the local draft without RPC');

  }
}
async function testDnsproxyProfileCards(){
  const state={}, sent=[];
  const initialRoot={}, browser={dmCurrentRoot:initialRoot};
  let release, route='doh';
  const st={dnscrypt_engine:'dnsproxy',dnsproxy_running:1,dnsproxy_revision:'42',dnsproxy_profile:'clean',dnsproxy_mode:'load_balance',dnsproxy_servers:['tls://dns.quad9.net']};
  browser.dmState=st;
  function el(tag,attrs={},children){
    const classes=new Set((attrs.class||'').split(' '));
    return {tag,attrs,children:Array.isArray(children)?children.slice():[],parent:null,textContent:typeof children==='string'?children:'',
      value:'',hidden:false,disabled:!!attrs.disabled,style:{removeProperty(){},setProperty(){}},
      classList:{toggle:(key,on)=>on?classes.add(key):classes.delete(key),contains:key=>classes.has(key)},
      remove(){this.removed=true;},setAttribute(k,v){this.attrs[k]=v;},addEventListener(k,v){const previous=this[k];this[k]=(...args)=>{if(previous)previous(...args);v(...args);};},appendChild(n){if(n.parent)n.parent.children=n.parent.children.filter(x=>x!==n);n.parent=this;this.children.push(n);},
      set innerHTML(v){this.children=[];}};
  }
  const ctx={state,E:el,btn:(label,cls,fn,opts)=>Object.assign(el('button',{class:cls,...opts},label),{click:fn}),
    window:browser,rootAlive:node=>!!node,dnsproxyCatalogActive:()=>true,renderCatalog:()=>{},
    dnsproxyCatalogTimed:p=>p,callProbeUpstream:()=>new Promise(resolve=>{release=resolve;}),
    currentRoute:()=>route,card:(name,items)=>el('section',{},items),badge:(kind,label)=>el('span',{class:kind},label),
    row:()=>null,dnsproxyHealthControls:()=>null};
  vm.createContext(ctx);
  vm.runInContext(extract('var PROFILE = [','var CATEGORY = [')+
    extract('function profileName(p){','function isProfileId(p){')+
    extract('function dnsEnginePresentation(st){','function renderOverviewLoading(root){')+
    extract('function dnsproxyDraft(st){','function dnsproxyAction(root,st,d){')+
    extract('var dnsproxyEditors=new WeakMap();','// dnsproxy measurements')+
    extract('function profileTiles(','function renderProfiles(root,st){'),ctx);
  ctx.dnsproxyAction=(root,st,d)=>sent.push(d.profile);
  const root=ctx.dnsproxyEditor(initialRoot,st);
  const all=()=>{const out=[];function visit(n){if(n){out.push(n);(n.children||[]).forEach(visit);}}visit(root);return out;};
  const item=id=>all().find(n=>n.attrs['data-dm-profile-id']===id);
  const action=name=>all().find(n=>n.tag==='button'&&n.textContent===name);
  if(all().filter(n=>n.classList.contains('dm-profile-tile')).length!==6||item('dnssec')||
     !item('clean').classList.contains('active')||item('clean').attrs['aria-pressed']!=='true')
    throw Error('dnsproxy does not share the six standard cards and applied status');
  item('privacy').click();
  if(sent.length||item('privacy').attrs['aria-pressed']!=='true'||!item('privacy').classList.contains('dm-policy-draft')||
      !item('clean').classList.contains('active'))throw Error('dnsproxy selection misrepresented or applied before confirmation');
  action('Применить профиль').click();
  if(sent.join(',')!=='privacy')throw Error('wrong profile applied');
  action('Отмена').click();
  if(item('clean').attrs['aria-pressed']!=='true'||!action('Отмена').hidden)throw Error('discard did not restore applied profile');
  item('custom').click();
  const input=all().find(n=>n.tag==='textarea');
  if(input.hidden||action('Применить набор').disabled||
    item('custom').attrs['aria-pressed']!=='true')throw Error('custom collection unavailable');
  input.value='';input.input();
  if(!action('Применить набор').disabled)throw Error('empty custom collection can be applied');
  action('Отмена').click();
  if(input.value!==st.dnsproxy_servers[0]||!input.hidden)throw Error('cancel lost the saved custom address');
  action('Параллельно').click();
  if(action('Применить настройки').disabled)throw Error('mode-only edit missing its action');
  if(item('clean').attrs['aria-pressed']!=='true')throw Error('strategy updated selected profile');

  action('Отмена').click();
  item('custom').click();
  action('Проверить набор').click();
  if(!state.dpChecking||!input.disabled)throw Error('manual probe did not lock controls');
  root.isConnected=false;
  route='slots';browser.dmCurrentRoot={};
  const live=ctx.dnsproxyEditor(browser.dmCurrentRoot,st);
  const find=(tree,match)=>match(tree)?tree:(tree.children||[]).map(n=>find(n,match)).find(Boolean);
  const current=find(live,n=>n.tag==='textarea');
  if(!current.disabled)throw Error('editor opened during probe was not locked');
  release({ok:true,latency_ms:25});await delay();
  if(state.dpChecking||current.disabled||!find(live,n=>n.textContent==='1: 25 мс'))
    throw Error('probe did not unlock the live editor and show its result');
  if(!input.disabled)throw Error('probe repainted using a detached editor');

  let moveSlot;ctx.attachSlotDrag=(handle,entry,id,table,move)=>{moveSlot=move;};
  ctx.foldSection=(key,caption,contents)=>el('details',{},[caption,contents]);
  ctx.dnsproxyLabel=addr=>addr;
  vm.runInContext(extract('function dnsproxyRouteRows(st){','function renderSlots(root,st){'),ctx);
  const slotState={ok:true,dnscrypt_engine:'dnsproxy',dnsproxy_running:1,dnsproxy_revision:'42',dnsproxy_servers:['tls://dns.quad9.net','https://dns.google/dns-query'],dnsproxy_routes:['1|1|0|applied.example']};
  browser.dmState=slotState;const slotsRoot={};browser.dmCurrentRoot=slotsRoot;route='slots';
  const tree=ctx.dnsproxyRoutes(slotsRoot,slotState);
  const device=find(tree,n=>n.tag==='input'&&n.attrs.type==='checkbox'&&!n.checked);
  device.checked=true;device.change();
  assert(find(tree,n=>n.textContent==='Не применено'));
  assert(!find(tree,n=>n.textContent==='Для устройств'));
  state.engineNoticeScope='dp-routes';state.engineNoticeType='error';state.engineNotice='Не удалось включить DNS для устройств: недостаточно памяти.';
  const rejected=ctx.dnsproxyRoutes(slotsRoot,slotState);
  assert.equal(rejected.children[1].attrs.role,'alert');
  assert(!find(rejected,n=>n.textContent==='Для устройств'));
  const field=find(tree,n=>n.tag==='textarea');
  field.value='sub.domain.example\nother.example';field.input();
  const later=ctx.dnsproxyRoutes(slotsRoot,slotState);
  const laterField=find(later,n=>n.tag==='textarea');
  const save=find(later,n=>n.textContent==='Применить маршруты');
  if(laterField.value!==field.value||save.disabled)throw Error('route draft was lost after rerender');
  moveSlot('2','1',false);
  const table=find(later,n=>n.attrs.class==='dm-slot-table');
  assert.deepEqual(table.children.map(n=>n.attrs['data-dm-order-slot']),['2','1']);
  assert.equal(find(table.children[1],n=>n.tag==='textarea').value,field.value);
  let request=null;ctx.confirmAction=(title,summary,run)=>run();ctx.renderSlots=()=>{};
  ctx.callSwitchEngine=(engine,mode,body)=>{request=body;return Promise.resolve({ok:false,error:'Тестовый отказ'});};
  save.click();await delay();
  assert(request.startsWith('1|1|1|sub.domain.example other.example\n2|1|0|'));
  moveSlot('1','2',false);
  find(later,n=>n.textContent==='Отмена').click();
  if(laterField.value!=='applied.example'||!save.disabled)throw Error('route cancellation did not recover the applied domains');
  laterField.value='temporary.example';laterField.input();
  const newRevision=ctx.dnsproxyRoutes(slotsRoot,Object.assign({},slotState,{dnsproxy_revision:'43'}));
  if(find(newRevision,n=>n.tag==='textarea').value!=='applied.example')throw Error('old route draft leaked across upstream revisions');
}
async function testTimePresetWhitespace(){
  const ctx={};vm.createContext(ctx);vm.runInContext(extract('function ntpPresetName(p){','function renderTime(root,st){'),ctx);
  if(ctx.ntpActualPreset('0.openwrt.pool.ntp.org 1.openwrt.pool.ntp.org 2.openwrt.pool.ntp.org 3.openwrt.pool.ntp.org')!=='openwrt_default')throw Error('default time preset not recognized');
  if(ctx.ntpActualPreset('162.159.200.1  162.159.200.123')!=='cf_ip')throw Error('time preset whitespace not recognized');
}
async function testPoolSelectionRefresh(){
  let dohCalls=0,completed=false;const st={dnscrypt_engine:'dnscrypt-proxy2',dnscrypt_servers:['new']},root={__dmRoute:'slots'};
  const ctx={state:{busy:true,jobRunning:true,checking:{},pageNotice:{}},window:{dmState:{},dmCurrentRoot:root},currentRoute:()=> 'slots',statusDetail:()=>0,
    callJob:()=>Promise.resolve({status:'done',result:'ok'}),callDohStatus:()=>{dohCalls++;return Promise.resolve(st);},callStatus:()=>Promise.resolve({}),render:()=>{},setAction:()=>{},setTimeout,stripAnsi:x=>x,rpcErrorText:()=>''};
  vm.createContext(ctx);vm.runInContext(extract('function clearCatalogStop(){','function stopCatalogCheck(root,crypt){')+extract('function pollJob(root,job,meta,done){','function resumeRunningProfile(root){'),ctx);
  ctx.pollJob(root,'profile',{mode:'server',origin:'doh'},()=>{completed=true;});await delay();
  if(!completed||dohCalls!==1||ctx.window.dmState!==st)throw Error('server selection did not refresh pool status');
}
async function testRunningProfileTimeout(){
  const state={busy:true,jobRunning:true,checking:{},pageNotice:{},profileProgress:{}};
  const ctx={state,window:{dmState:{}},setAction:()=>{},profileName:x=>x,stripAnsi:x=>x,profileProgressUpdate:()=>{},paintProfileProgress:()=>{},renderProfiles:()=>{},currentRoute:()=> 'doh',
    callJob:()=>Promise.resolve({status:'running',started:String(Math.floor(Date.now()/1000)-1000)}),callDohStatus:()=>Promise.resolve({}),render:()=>{},setTimeout};
  vm.createContext(ctx);vm.runInContext(extract('function clearCatalogStop(){','function stopCatalogCheck(root,crypt){')+extract('function pollJob(root,job,meta,done){','function resumeRunningProfile(root){'),ctx);
  ctx.pollJob({},'profile',{mode:'profile',profile:'clean'});await delay();
  if(state.busy||state.jobRunning||!state.pageNotice.profiles.includes('может продолжаться'))throw Error('running profile timeout reported as definite failure');
}
async function testDnscryptCatalogNativeLatency(){
  const ctx={badge:(kind,label)=>({kind,label})};vm.createContext(ctx);
  vm.runInContext(extract('function dnscryptCatalogBadge(st,id){','function renderCatalog(root,arrival){'),ctx);
  const st={dnscrypt_running:1,dnscrypt_servers:['cloudflare','google'],dnscrypt_catalog_results:JSON.stringify({cloudflare:42,google:99})};
  if(ctx.dnscryptCatalogBadge(st,'google').label!=='99 мс · последний замер')throw Error('native DNSCrypt latency missing');
  st.dnscrypt_catalog_results=JSON.stringify({cloudflare:42,google:99,broken:-1});if(ctx.dnscryptCatalogBadge(st,'broken').label!=='недоступен')throw Error('failed DNS shown as available');
  if(ctx.dnscryptCatalogBadge(st,'other').label!=='нет данных')throw Error('unmeasured catalog server marked available');
  st.dnscrypt_catalog_results='{}';if(ctx.dnscryptCatalogBadge(st,'google').label!=='нет данных')throw Error('unmeasured server shown as measured');
}
async function testDnscryptCatalogCardActions(){
  const checks=[],state={busy:false,jobRunning:false},draft={items:[]},root={};
  const ctx={state,window:{dmCurrentRoot:root,dmState:{dnscrypt_engine:'dnscrypt-proxy2',dnscrypt_catalog_results:'{}'}},rootAlive:()=>true,currentRoute:()=> 'catalog',catalogDisplayName:d=>d.name||d.id,catName:x=>x,badge:(kind,label)=>({kind,label}),
    E:(tag,attrs,children)=>({tag,attrs,children}),btn:(text,cls,click,attrs)=>({text,click,attrs}),
    refreshDnscryptCatalogLatency:(r,id)=>checks.push(id),saveDnscryptPoolDraft:()=>{},renderCatalog:()=>{}};
  vm.createContext(ctx);vm.runInContext(extract('function dnscryptCatalogBadge(st,id){','function updateDnscryptCatalogProgress(root,j){'),ctx);
  vm.runInContext(extract('function catalogEngine(st){','function saveCustomDns(')+extract('function isUserDnsRecord(', 'function dnscryptCatalogBadge('),ctx);
  vm.runInContext(extract('function dnscryptCatalogCard(d,root,draft,nativeOnly){','function resumeDnscryptCatalogLatency(root){'),ctx);
  const d={id:'server',name:'Server',url:'sdns://abc',category:'clean'};
  let actions=ctx.dnscryptCatalogCard(d,root,draft,false).children[4].children;
  if(actions.length!==1||actions[0].text!=='Проверить')throw Error('untested server should offer a check');
  actions[0].click();if(checks.join()!=='server')throw Error('single server check not routed');
  ctx.window.dmState.dnscrypt_catalog_results='{"server":-1}';actions=ctx.dnscryptCatalogCard(d,root,draft,false).children[4].children;
  if(actions.length!==1)throw Error('unavailable server can be added');
  ctx.window.dmState.dnscrypt_catalog_results='{"server":42}';actions=ctx.dnscryptCatalogCard(d,root,draft,false).children[4].children;
  if(actions.length!==2||actions[1].text!=='Добавить в набор')throw Error('available server cannot be added');
  actions[1].click();if(draft.items.length!==1)throw Error('server not added');
  ctx.window.dmState.dnscrypt_catalog_results='{"server":-1}';actions=ctx.dnscryptCatalogCard(d,root,draft,false).children[4].children;
  if(actions[1].text!=='Убрать из набора')throw Error('selected unavailable server cannot be removed');
  state.busy=true;state.dnscryptCatalogChecking=true;state.dnscryptCatalogId='server';actions=ctx.dnscryptCatalogCard(d,root,draft,false).children[4].children;
  if(actions[0].text!=='Проверяю…'||!actions[0].attrs.disabled)throw Error('checking state missing');
  Object.assign(state,{busy:false,dnscryptCatalogChecking:false,dnscryptCatalogId:'',pageNotice:{},catalogCountry:'de'});
  const custom={id:'custom_004',category:'custom',name:'Lab',url:'sdns://fixture'};
  const remove=()=>ctx.dnscryptCatalogCard(custom,root,draft,true).children[4].children.find(b=>b.text==='Удалить');
  assert.equal(remove().attrs.disabled,false);
  draft.items.push(custom);
  assert.equal(remove().attrs.disabled,true);
  draft.items.pop();
  ctx.window.dmState.dnscrypt_servers=[custom.id];
  assert.equal(remove().attrs.disabled,true);
  ctx.window.dmState.dnscrypt_servers=[];
  let confirm, deleted=[], reply={ok:false,error:'Занят'};
  Object.assign(ctx,{
    confirmAction:(_title,_fields,cb)=>{confirm=cb;},
    callDeleteCustomDns:id=>{deleted.push(id);return Promise.resolve(reply);},
    awaitSettingResult:x=>x,setAction:()=>{},refresh:()=>{}
  });
  remove().click();
  assert.equal(deleted.length,0);
  confirm();
  assert.equal(state.pageNotice.catalog.type,'info');
  await new Promise(resolve=>setImmediate(resolve));
  assert.equal(state.pageNotice.catalog.type,'error');
  assert.equal(state.pageNotice.catalog.text,'Занят');
  reply={ok:true};remove().click();confirm();
  await new Promise(resolve=>setImmediate(resolve));
  assert.deepEqual(deleted,[custom.id,custom.id]);
  assert.equal(state.pageNotice.catalog.type,'ok');
  assert.equal(state.catalogCountry,'all');
  ctx.window.dmState={dnscrypt_engine:'dnsproxy'};
  let fields;ctx.confirmAction=(_title,rows,cb)=>{fields=rows;confirm=cb;};
  ctx.deleteCustomDns(custom,root);assert.match(JSON.stringify(fields),/Адреса действующего набора AdGuard не меняются/);
  ctx.window.dmState={dnscrypt_engine:'https-dns-proxy'};confirm();
  assert.equal(deleted.length,2,'stale engine confirmation must not delete');
  ctx.window.dmState={dnscrypt_engine:'dnsproxy'};ctx.deleteCustomDns(custom,root);confirm();
  await new Promise(resolve=>setImmediate(resolve));assert.deepEqual(deleted,[custom.id,custom.id,custom.id]);
}
async function testDnscryptCatalogProgress(){
  const state={};let renders=0;
  const ctx={state,paintCatalogProgress:()=>{renders++;}};vm.createContext(ctx);
  vm.runInContext(extract('function updateDnscryptCatalogProgress(root,j){','function refreshDnscryptCatalogLatency(root,id){'),ctx);
  ctx.updateDnscryptCatalogProgress({}, {progress_done:'6',progress_total:'116',progress_ok:'4',progress_fail:'1',phase:'Cloudflare, Google'});
  const p=state.dnscryptCatalogProgress;
  if(p.done!==6||p.total!==116||p.ok!==4||p.fail!==1||p.phase!=='Cloudflare, Google'||renders!==1)throw Error('DNSCrypt catalog progress incorrect');
}
async function testDnscryptDiagnosticDisplay(){
  const state={dnscryptDiagnosticKind:'test',dnscryptDiagnosticResult:'ok',dnscryptDiagnostic:'raw output'};
  const ctx={state,E:(tag,attrs,children)=>({tag,attrs,children})};vm.createContext(ctx);
  vm.runInContext(extract('function dnscryptDiagnosticView(){','function dnscryptDiagnostic(root,log){'),ctx);
  let view=ctx.dnscryptDiagnosticView();
  if(view!==null)throw Error('successful DNS check should not leave a banner');
  state.dnscryptDiagnosticResult='';if(ctx.dnscryptDiagnosticView()!==null)throw Error('checking banner should be hidden');
  state.dnscryptDiagnosticResult='waiting';view=ctx.dnscryptDiagnosticView();
  if(!view.children.includes('Ожидание')||view.attrs.class.includes('ok'))throw Error('offline state shown as successful DNS');
  state.dnscryptDiagnosticResult='error';view=ctx.dnscryptDiagnosticView();
  if(!view.attrs.class.includes('error'))throw Error('DNS error not shown');
  state.dnscryptDiagnosticKind='log';if(ctx.dnscryptDiagnosticView().tag!=='pre')throw Error('journal display changed');
}
async function testProfileApplyWithoutPopup(){
  let called=0,modal=0,goal='';const root={},state={busy:false,pageNotice:{}};
  const ctx={state,window:{dmState:{engine_installed:1,doh:'yes'}},activeProfileId:()=>'',activeProfileLabel:()=>'',profileName:x=>x,confirmAction:()=>{modal++;},renderProfiles:()=>{},
    dnscryptGoal:x=>x,callProfile:x=>{called++;goal=x;return Promise.resolve({ok:true,job:'profile'});},pollJob:()=>{},refresh:()=>{},setAction:()=>{},withRpcError:s=>s};
  vm.createContext(ctx);vm.runInContext(extract('function dnsEnginePresentation(st){','function renderOverviewLoading(root){')+extract('function applyProfile(name,root,confirmed){','function awaitSettingResult(reply){'),ctx);
  ctx.applyProfile('clean',root,true);await delay();
  if(modal||called!==1)throw Error('confirmed profile unexpectedly showed a popup or did not start');
  ctx.window.dmState={dnscrypt_engine:'dnscrypt-proxy2',dnscrypt_auto_catalog:1,dnscrypt_running:1};
  state.busy=false;ctx.applyProfile('clean',root,true);await delay();
  if(goal!=='clean')throw Error('manual clean should replace catalog mode');
  state.busy=false;ctx.applyProfile('auto',root,true);await delay();
  if(goal!=='auto')throw Error('auto is not an independent mode');
}
async function testDnscryptCatalogToggle(){
  const calls=[],root={},state={busy:false,jobRunning:false};
  const ctx={state,E:(tag,attrs,children)=>({tag,attrs,children}),badge:(kind,text)=>({kind,text}),applyProfile:(...args)=>calls.push(args),btn:(label,kind,click,attrs)=>({label,click,attrs})};
  vm.createContext(ctx);vm.runInContext(extract('function dnscryptAutoCard(root,st,currentId){','function renderProfiles(root,st){'),ctx);
  let card=ctx.dnscryptAutoCard(root,{dnscrypt_running:1},'auto');
  if(card.children[1].text!=='Активен'||card.children[1].click)throw Error('active automatic mode should not be a toggle');
  card=ctx.dnscryptAutoCard(root,{dnscrypt_running:0},'auto');
  card.children[1].click();
  assert.deepEqual(calls,[['auto',root,true]]);
  state.jobRunning=true;
  card=ctx.dnscryptAutoCard(root,{dnscrypt_running:1},'clean');
  if(!card.children[1].attrs.disabled)throw Error('automatic mode starts during a job');
}
async function testTimePresetCards(){
  let cards=[],calls=[],refreshes=0,body;
  const state={busy:false,jobRunning:false,pageNotice:{}},st={ok:true,ntp_servers:'162.159.200.1 162.159.200.123'},container={innerHTML:'',appendChild:()=>{},querySelector:()=>null},root={querySelector:()=>container};
  const ctx={state,window:{dmState:st,dmCurrentRoot:root},rootAlive:r=>r===root,currentRoute:()=> 'time',E:(tag,attrs,children)=>{let el={tag,attrs:attrs||{},children};if(tag==='button'&&attrs.class.includes('dm-toggle-card'))cards.push(el);return el;},row:()=>({}),card:(title,items)=>{body=items;return {};},badge:(kind,text)=>({kind,text}),callNtp:id=>{calls.push(id);return Promise.resolve({ok:true});},awaitSettingResult:r=>r,refresh:()=>{refreshes++;},withRpcError:s=>s};
  vm.createContext(ctx);vm.runInContext(extract('function pendingSettingChoice(', 'function setSettingFeedback('),ctx);vm.runInContext(extract('function ntpPresetName(p){','function saveCustomDns('),ctx);ctx.renderTime(root,st);
  if(cards.length!==4||cards[2].attrs['aria-pressed']!=='true')throw Error('time preset cards or active state incorrect');
  cards[2].attrs.click();if(calls.length)throw Error('active time preset reapplied');
  cards[1].attrs.click();await delay();if(calls.join()!=='nist_ip'||refreshes!==1||state.busy)throw Error('time preset card did not apply');

  let finish;
  const doc=ctx.document={activeElement:null};
  container.contains=el=>cards.includes(el);
  container.setAttribute=()=>{};
  container.focus=()=>{doc.activeElement=container;};
  container.querySelector=selector=>cards.slice().reverse().find(el=>selector.includes('"'+el.attrs['data-dm-ntp-preset']+'"'));
  const create=ctx.E;ctx.E=(tag,attrs,children)=>{
    const el=create(tag,attrs,children);
    el.getAttribute=k=>el.attrs[k];el.disabled=!!el.attrs.disabled;
    el.focus=()=>{doc.activeElement=el;};
    return el;
  };
  ctx.callNtp=()=>new Promise(r=>{finish=r;});
  ctx.renderTime(root,st);
  const preset=()=>container.querySelector('[data-dm-ntp-preset="google_ip"]');
  preset().focus();preset().attrs.click();
  assert.equal(doc.activeElement,container,'preserve focus inside time while buttons are disabled');
  finish({ok:false,error:'fixture'});await delay();
  assert.equal(doc.activeElement,preset(),'restore the preset for a keyboard retry');
  const googleRow=body.find(node=>Array.isArray(node.children)&&node.children[0]===preset());
  assert.equal(googleRow.children[1].attrs['data-dm-feedback'],'time-preset','feedback must follow the pressed button without displacing it');
  assert.equal(body.at(-2).children,'Текущие серверы времени','new server lines must not push the presets down');
  preset().attrs.click();
  const outside={};doc.activeElement=outside;
  finish({ok:false,error:'fixture'});await delay();
  assert.equal(doc.activeElement,outside,'do not steal focus after the user moves away');
}
async function testCachePresets(){
  let buttons=[],calls=[],resolve;const state={busy:false,jobRunning:false},st={cache_total:777,cache_ttl:42},root={};
  const ctx={state,window:{dmState:st},E:(tag,attrs,children)=>({tag,attrs,children,appendChild:function(x){this.children=this.children||[];this.children.push(x);}}),btn:(text,cls,click,attrs)=>{let b={text,cls,click,attrs};buttons.push(b);return b;},settingFeedback:()=>null,setSettingFeedback:()=>{},renderNetwork:()=>{},callSetCache:(a,b)=>{calls.push([a,b]);return new Promise(r=>{resolve=r;});},awaitSettingResult:r=>r,refresh:()=>Promise.resolve(),withRpcError:s=>s};
  vm.createContext(ctx);vm.runInContext(extract('function pendingSettingChoice(', 'function setSettingFeedback('),ctx);vm.runInContext(extract('function cacheCard(root,st){','function renderNetwork(root,st){'),ctx);
  ctx.cacheCard(root,st);if(buttons.some(b=>b.text==='Применить изменения'))throw Error('cache requires confirmation');
  buttons.find(b=>b.text.startsWith('Расширенный')).click();if(JSON.stringify(calls)!=='[[4096,42]]'||!state.busy)throw Error('size did not preserve TTL');
  buttons.find(b=>b.text==='15 минут').click();if(calls.length!==1)throw Error('parallel cache application allowed');
  st.cache_total=4096;resolve({ok:true});await delay();if(state.busy||state.cacheDraft!==null)throw Error('cache remains locked');
  buttons=[];ctx.cacheCard(root,st);buttons.find(b=>b.text==='15 минут').click();if(JSON.stringify(calls[1])!=='[4096,900]')throw Error('TTL did not preserve size');
  resolve({ok:false,error:'failed'});await delay();if(state.busy||state.cacheDraft!==null)throw Error('failed cache setting left a draft or lock');
}

async function testCatalogCardActions(){
  let nodes=[],checked=[],selected=[],removed=[];const status={ok:'OK',bad:'FAIL',running:'RUNNING',custom:'OK'},state={busy:false,jobRunning:false,catalogLoading:false,catalogLoaded:true,category:'all',offset:0,limit:20},root={querySelector:()=>({innerHTML:'',classList:{add:()=>{},remove:()=>{}},appendChild:()=>{}})};
  const E=(tag,attrs,children)=>{let n={tag,attrs,children:Array.isArray(children)?children:[],appendChild(x){this.children.push(x);},insertBefore(x){this.children.unshift(x);}};Object.defineProperty(n,'firstChild',{get(){return this.children[0];}});nodes.push(n);return n;};
  const ctx={state,window:{dmState:{engine_installed:1,doh:"yes"}},catalogFilterCheckActive:()=>false,E,CATEGORY:[],catalogCountryControls:()=>null,catalogDisplayName:d=>d.name||d.id,checkInfo:id=>({status:status[id]}),resolverAvailable:ci=>ci.status==='OK',stateBadge:()=>({}),catName:x=>x,isUserDnsRecord:d=>d.id==='custom',btn:(text,cls,click,attrs)=>({text,cls,click,attrs}),testOne:id=>checked.push(id),openCatalogSlotPicker:d=>selected.push(d.id),deleteCustomDns:d=>removed.push(d.id),loadCatalog:()=>{}};
  vm.createContext(ctx);vm.runInContext(extract('function dnsEnginePresentation(st){','function renderOverviewLoading(root){'),ctx);vm.runInContext(extract('function renderCatalogAssign(d,root){','function openCatalogSlotPicker('),ctx);vm.runInContext(extract('var catalogFamilies=','function renderLog('),ctx);
  let grouped=ctx.catalogGroups([{id:'quad9_secure'},{id:'quad9_ecs'},{id:'custom'}],d=>d.id,()=>{});
  if(grouped.length!==2||grouped[0].attrs['aria-expanded']!=='false')throw Error('catalog family was not grouped');
  grouped[0].attrs.click();
  grouped=ctx.catalogGroups([{id:'quad9_secure'},{id:'quad9_ecs'},{id:'custom'}],d=>d.id,()=>{});
  if(grouped[1].attrs.class!=='dm-catalog-disclosure'||grouped[1].children[0].children[0].children[1].children.join()!=='quad9_secure,quad9_ecs')throw Error('catalog family did not expose variants');
  ctx.renderCatalogBody(root,{servers:[{id:'ok'},{id:'bad'},{id:'running'},{id:'custom'}],total:4});
  const rows=nodes.filter(n=>n.attrs&&n.attrs.class==='dm-catalog-assign');if(rows.length!==4)throw Error('catalog controls missing');
  for(const row of rows)if(!row.children[0].text.startsWith('Провер'))throw Error('catalog check action missing');
  if(rows[0].children[1].text!=='Выбрать'||rows[0].children[1].attrs.disabled||rows[1].children.length!==1||rows[2].children.length!==1)throw Error('catalog availability guard incorrect');
  rows[0].children[0].click();rows[0].children[1].click();rows[3].children[2].click();if(checked.join()!=='ok'||selected.join()!=='ok'||removed.join()!=='custom')throw Error('catalog action routing incorrect');
  const oldChoice=rows[0].children[1], live=ctx.window.dmState;
  for(const bad of [{engine_installed:0},{dnscrypt_engine:'dnscrypt-proxy2',dnscrypt_running:1},{dnscrypt_engine:'dnsproxy',dnsproxy_running:1},{}]){
    ctx.window.dmState=bad;oldChoice.click();if(selected.length!==1)throw Error('catalog stale engine click opened assignment');
  }
  ctx.window.dmState=live;
  for(const flag of ['statusFromCache','statusError','busy','jobRunning']){
    state[flag]=true;oldChoice.click();state[flag]=false;if(selected.length!==1)throw Error('catalog stale state click opened assignment');
  }
  status.ok='FAIL';oldChoice.click();status.ok='OK';if(selected.length!==1)throw Error('catalog stale health click opened assignment');
  oldChoice.click();if(selected.length!==2)throw Error('catalog valid recovered click blocked');
  ctx.window.dmState.engine_installed=0;
  if(ctx.renderCatalogAssign({id:'ok'},root).attrs.class!=='dm-mini')throw Error('catalog allows assignment without engine');
}
async function testTestAgePresets(){
  let buttons=[],calls=[],refreshes=0;const state={busy:false,jobRunning:false},root={};
  const ctx={awaitSettingResult:r=>Promise.resolve(r),state,E:(tag,attrs,children)=>({tag,attrs,children,appendChild:function(x){this.children=this.children||[];this.children.push(x);}}),btn:(text,cls,click,attrs)=>{let b={text,cls,click,attrs};buttons.push(b);return b;},card:(name,children)=>({name,children}),settingFeedback:()=>null,clearSettingFeedback:()=>{},setSettingFeedback:()=>{},renderCatalog:()=>{},callTestAge:(cat,n)=>{calls.push([cat,n]);return Promise.resolve({ok:true});},refresh:()=>{refreshes++;},withRpcError:s=>s};
  vm.createContext(ctx);vm.runInContext(extract('function renderTestAgeCommon(root,st){','function cacheCard(root,st){'),ctx);
  ctx.renderTestAgeCommon(root,{test_age_common:7});if(!buttons.some(b=>b.text==='7 ч · текущий'&&b.attrs['aria-pressed']==='true'))throw Error('custom test age lost');
  if(buttons.some(b=>b.text.includes('Применить')||b.text==='Сохранить'))throw Error('unnecessary confirmation');
  buttons.find(b=>b.text==='7 ч · текущий').click();if(calls.length)throw Error('current age reapplied');
  buttons.find(b=>b.text==='1 день').click();await delay();if(JSON.stringify(calls)!=='[["all",24]]'||state.busy||refreshes!==1)throw Error('age preset not saved');
}
async function testCurrentDnsNotice(){
  const panel=extract('function currentDnsCheckNotice(test){','function renderDoH(root,st){');
  const ctx={E:(tag,attrs,text)=>({tag,attrs,text:text[0]})};
  vm.createContext(ctx);vm.runInContext(panel,ctx);
  for(const [status,result,word] of [['DONE','ok',''],['RUNNING','','Проверка текущих DNS…'],['FAILED','fail','ошибками'],['UNKNOWN','','неизвестен'],['DONE','fail','ошибками']]){
    const node=ctx.currentDnsCheckNotice({status,result});
    if(!word&&node||word&&(!node||!node.text.includes(word)))throw Error('incorrect current DNS notice: '+status+'/'+result);
  }
  const exact=ctx.currentDnsCheckNotice({status:'FAILED',message:'Ошибка запуска'});
  if(exact.text!=='Ошибка запуска')throw Error('specific DNS error is lost');
  const waiting=ctx.currentDnsCheckNotice({status:'DONE',result:'ok',message:'Ожидание подключения к сети.'});
  if(!waiting.attrs.class.endsWith('info'))throw Error('informational DNS result looks like an error');
  const job=extract('function watchBackground(root,id,reloadAfter){','function updateEngine(root){');
  const start=extract('function testCurrent(root){','function pollJob(root,job,meta,done){');
  if(job.includes('state.pageNotice.doh')||/state\.pageNotice\.doh\s*=\s*[^;]*[А-Яа-я]/.test(start))throw Error('DNS check also sets a second notice');
}
async function testForcedDnsControls(){
  const snippet=extract('  var fm=forceMode(st);','  var encryptedEnabled=yes(st.encrypted_dns);');
  for(const [mode,busy,job,expected] of [['off',false,false,[false,true]],['auto',false,false,[true,false]],['off',false,true,[true,true]],['auto',true,false,[true,true]]]){
    let actions=[],ctx={st:{mode},state:{busy,jobRunning:job},root:{},forceMode:st=>st.mode,E:(tag,attrs,children)=>children,btn:(label,cls,click,attrs)=>{actions.push({label,attrs});return {};},setForceMode:()=>{}};
    vm.createContext(ctx);vm.runInContext(extract('function pendingSettingChoice(', 'function setSettingFeedback('),ctx);vm.runInContext(snippet,ctx);
    if(actions.length!==2||actions.some((b,i)=>b.attrs.disabled!==expected[i]))throw Error('wrong force DNS buttons for '+mode);
    if(actions[mode==='auto'?0:1].attrs['aria-pressed']!=='true')throw Error('selected force state is not marked');
  }
}
async function testEncryptedDnsControls(){
  const snippet=extract('  var encryptedEnabled=yes(st.encrypted_dns);','  var steer=st.force_owner');
  for(const [enabled,busy,job,expected] of [[false,false,false,[false,true]],[true,false,false,[true,false]],[false,false,true,[true,true]],[true,true,false,[true,true]]]){
    const buttons=[],ctx={st:{encrypted_dns:enabled},state:{busy,jobRunning:job},root:{},yes:v=>v,E:(tag,attrs,children)=>({attrs,children}),btn:(label,cls,click,attrs)=>{buttons.push({cls,attrs});return {};},setSetting:()=>{}};
    vm.createContext(ctx);vm.runInContext(extract('function pendingSettingChoice(', 'function setSettingFeedback('),ctx);vm.runInContext(snippet,ctx);
    if(ctx.encryptedButtons.attrs.class!=='dm-seg dm-force-seg'||buttons.some((b,i)=>b.attrs.disabled!==expected[i]))throw Error('incorrect encrypted DNS control');
    if(buttons[enabled?0:1].attrs['aria-pressed']!=='true')throw Error('selected encrypted DNS state is not marked');
  }
}
async function testBrowserDnsControls(){
  const network=extract('function dnsPortCard(st,animate){','function ntpPresetName(p){');
  if(!network.includes("card('Браузеры и DNS'"))throw Error('browser DNS control missing from network');
  const code=extract('  var browserEnabled=yes(st.browser_dns)',"}\nfunction ntpPresetName(p){");
  for(const engine of ['https-dns-proxy','dnscrypt-proxy2'])for(const enabled of [false,true]){
    const calls=[],buttons=[],cards=[],root={},state={busy:false,jobRunning:false};
    const st={ok:true,dnscrypt_engine:engine,dnscrypt_running:1,doh:'yes',browser_dns:enabled,browser_dns_loaded:enabled};
    const ctx={root,state,st,window:{dmState:st,dmCurrentRoot:root},rootAlive:r=>r===root,currentRoute:()=> 'network',e:{appendChild(x){cards.push(x)}},yes:v=>!!v,E:(tag,attrs,children)=>({tag,attrs,children}),card:(title,children)=>({title,children}),badge:(kind,label)=>({kind,label}),settingFeedback:()=>null,setSetting:(name,value)=>calls.push([name,value]),btn:(label,cls,click,attrs)=>{buttons.push({label,click,attrs});return {};}};
    vm.createContext(ctx);
    vm.runInContext(extract('function dnsEnginePresentation(st){','function renderOverviewLoading(root){')+extract('function networkWriteCurrent(', 'function watchdogCard(')+extract('function pendingSettingChoice(', 'function setSettingFeedback('),ctx);
    ctx.networkLocked=!ctx.networkWriteCurrent(root,st);
    vm.runInContext(code,ctx);
    const toggle=cards[0].children[0].children[0];
    assert.equal(toggle.attrs['aria-pressed'],String(enabled));
    assert.equal(buttons.length,0);
    const hint=cards[0].children.map(x=>typeof x.children==='string'?x.children:'').join(' ');
    assert.equal(hint.includes('DNSCrypt сам подсказывает Firefox'),engine==='dnscrypt-proxy2');
    toggle.attrs.click();
    assert.deepEqual(calls,[['browser_dns',enabled?0:1]]);
    if(enabled){
      ctx.st.browser_dns_loaded=false;
      vm.runInContext(code,ctx);
      assert.equal(buttons.length,1);
      buttons[0].click();
      assert.deepEqual(calls,[['browser_dns',0],['browser_dns',1]]);
    }
  }
}
async function testDnscryptAutoCatalogNetworkControls(){
  const code=extract('function dnsPortCard(st,animate){','function ntpPresetName(p){');
  function render(st,state){
    const toggles=[],cards=[],buttons=[],calls=[],network={innerHTML:'',appendChild:x=>cards.push(x)};
    st={ok:true,dnscrypt_running:1,engine_installed:1,doh:'yes',...st};
    const root={querySelector:()=>network};
    const ctx={root,window:{dmState:st,dmCurrentRoot:root},rootAlive:r=>r===root,currentRoute:()=> 'network',state,yes:v=>!!v,E:(tag,attrs,children)=>({tag,attrs,children}),card:(title,children)=>({title,children}),badge:(kind,label)=>({kind,label}),setSetting:(key,value)=>calls.push([key,value]),settingFeedback:()=>null,btn:(label,cls,click,attrs)=>{const b={label,attrs};buttons.push(b);return b;},watchdogCard:()=>null,cacheCard:()=>null,dateText:()=>''};
    vm.createContext(ctx);vm.runInContext(extract('function dnsEnginePresentation(st){','function renderOverviewLoading(root){')+extract('function pendingSettingChoice(', 'function setSettingFeedback(')+extract('function networkWriteCurrent(', 'function watchdogCard('),ctx);const toggle=ctx.settingToggle;ctx.settingToggle=(...args)=>{const [,title,,enabled,key,disabled,reason,status,,mixed]=args;const element=toggle(...args);toggles.push({title,enabled,key,disabled,reason,status,mixed,button:element.children[0]});return element;};vm.runInContext(code,ctx);ctx.renderNetwork(ctx.root,st);return {toggles,buttons,calls};
  }
  const base={dnscrypt_engine:'dnscrypt-proxy2',dnscrypt_servers:[],dc_cache:1,dc_cache_size:4096,dc_cache_ttl:0};
  const automatic=render({...base,dnscrypt_auto_catalog:1},{busy:false,jobRunning:false});
  for(const title of ['Кэш DNSCrypt','Только TCP','Не возвращать IPv6-адреса (AAAA)','Блокировать короткие имена','Блокировать локальные домены','Записывать DNS-запросы']){
    const toggle=automatic.toggles.find(x=>x.title===title);if(!toggle||toggle.disabled)throw Error('DNSCrypt network control disabled with automatic catalog: '+title);
  }
  if(!automatic.buttons.some(x=>x.label.includes('10 000')&&!x.attrs.disabled))throw Error('cache size choices disabled with automatic catalog');
  const noPool=render(base,{busy:false,jobRunning:false});
  const autoLog=automatic.toggles.filter(x=>x.title==='Записывать DNS-запросы');
  assert.equal(autoLog.length,1);assert.equal(autoLog[0].key,'dc_journal');
  const on=render({...base,dnscrypt_auto_catalog:1,dc_query_log:1,hdp_query_log:1},{busy:false,jobRunning:false});
  assert.equal(on.toggles.find(x=>x.key==='dc_journal').enabled,true);
  for(const [hdp_query_log,dc_query_log] of [[1,0],[0,1]]){
    const partial=render({...base,dnscrypt_auto_catalog:1,hdp_query_log,dc_query_log},{busy:false,jobRunning:false});
    const control=partial.toggles.find(x=>x.key==='dc_journal');
    assert.equal(control.status,'частично');
    assert.equal(control.button.attrs['aria-pressed'],'mixed');
    assert.match(control.reason,/выключить журнал/);
    assert.deepEqual(partial.calls,[],'rendering old settings must not change anything');
    control.button.attrs.click();
    assert.deepEqual(partial.calls,[['dc_journal',0]],'one click stops recording, never enables the second source');
  }
  autoLog[0].button.attrs.click();
  assert.deepEqual(automatic.calls,[['dc_journal',1]]);
  assert.ok(noPool.toggles.some(x=>x.key==='hdp_query_log'&&!x.disabled),'LAN recording remains available without a DNSCrypt pool');
  const doh=render({dnscrypt_engine:'https-dns-proxy',hdp_query_log:1},{busy:false,jobRunning:false});
  assert.equal(doh.toggles.find(x=>x.key==='hdp_query_log').enabled,true);
  for(const title of ['Кэш DNSCrypt','Только TCP','Не возвращать IPv6-адреса (AAAA)']){
    const toggle=noPool.toggles.find(x=>x.title===title);if(!toggle||!toggle.disabled)throw Error('DNSCrypt network control enabled without a server pool: '+title);
  }
}
async function testProfileNotice(){
  const part=extract('  var pj=String(st.profile_job_status', "\n\n  if(state.profileProgress)");
  for(const [status,result,count] of [['done','ok',0],['running','',1],['failed','fail',1]]){
    const pch=[],ctx={st:{profile_job_status:status,profile_job_result:result,profile_job_profile:'clean',profile_job_message:'Ошибка',profile_job_finished:String(Math.floor(Date.now()/1000))},state:{busy:false},pch,stripAnsi:x=>x,profileName:x=>x,dateText:()=>'',E:(tag,attrs,text)=>({text})};
    vm.createContext(ctx);vm.runInContext(part,ctx);if(pch.length!==count)throw Error('incorrect profile notice '+status);
  }
}
async function testEngineCardsBothDirections(){
  const code=extract('  function engineChoice(id,title,description){',"  e.appendChild(card('DNS-движок'");
  for(const current of ['https-dns-proxy','dnscrypt-proxy2']){
    const calls=[],root={},state={busy:false,jobRunning:false};
    const ctx={engine:current,state,root,E:(tag,attrs,children)=>({tag,attrs,children}),badge:(kind,label)=>({kind,label}),switchEngine:(id,r)=>calls.push([id,r])};
    vm.createContext(ctx);vm.runInContext(code,ctx);
    for(const id of ['https-dns-proxy','dnscrypt-proxy2']){
      const el=ctx.engineChoice(id,id,'description');
      if(el.tag!=='button'||!!el.attrs.disabled!==(id===current)||el.attrs['aria-pressed']!==(id===current?'true':'false'))throw Error('wrong engine card '+current+'/'+id);
      el.attrs.click();
    }
    if(calls.length!==1||calls[0][0]===current||calls[0][1]!==root)throw Error('engine card routed incorrectly from '+current);
    state.jobRunning=true;const disabled=ctx.engineChoice(current==='dnscrypt-proxy2'?'https-dns-proxy':'dnscrypt-proxy2','other','description');disabled.attrs.click();
    if(!disabled.attrs.disabled||calls.length!==1)throw Error('engine card active during job');
  }
}
async function testEngineSwitchConfirmation(){
  for(const target of ['https-dns-proxy','dnscrypt-proxy2'])for(const mode of ['verify','setup']){
    let confirm,alternative,requests=[],watching=0;const root={},state={busy:false,jobRunning:false},ctx={state,window:{dmCurrentRoot:root,dmState:{engine_installed:1,profile:'clean',doh:'yes',dnscrypt_engine:target==='https-dns-proxy'?'dnscrypt-proxy2':'https-dns-proxy',dnscrypt_running:1}},rootAlive:()=>true,currentRoute:()=> 'doh',displayDnsRows:()=>[{id:'dns'}],confirmAction:(message,rows,accept,label,danger,other)=>{confirm=accept;alternative=other;},clearEngineUiState:()=>{},renderDoH:()=>{},callSwitchEngine:(id,mode)=>{requests.push(id+':'+mode);return Promise.resolve({ok:true,job:'engine'});},watchEngine:()=>{watching++;},withRpcError:(s,e)=>s+e.message};
    vm.createContext(ctx);vm.runInContext(extract('function dnsEnginePresentation(st){','function renderOverviewLoading(root){')+extract('function switchEngine(target,root){','function resetDnsCore(root,mode){'),ctx);
    ctx.switchEngine(target,root);if(requests.length||typeof confirm!=='function')throw Error('engine switch did not require confirmation');
    if(mode==='verify')confirm();else alternative.select();await delay();if(requests.join(',')!==target+':'+mode||watching!==1||!state.busy)throw Error('engine switch did not start '+target);
  }
}
async function testSystemDnsSuccessNotice(){
  for(const [result,output,expected] of [[true,'DNS работает',''],[true,'Ожидание подключения к сети.','Ожидание подключения к сети.'],[false,'Ошибка DNS','Ошибка DNS']]){
    const state={busy:false,jobRunning:false,pageNotice:{}},root={};
    const ctx={state,window:{dmState:{}},displayDnsRows:()=>[],renderDoH:()=>{},callSystemDnsTest:()=>Promise.resolve({}),waitDnsHealth:()=>Promise.resolve({ok:result,output}),withRpcError:(s,e)=>s+e.message};
    vm.createContext(ctx);vm.runInContext(extract('function testCurrent(root){','function pollJob(root,job,meta,done){'),ctx);
    await ctx.testCurrent(root);
    if(state.busy||state.pageNotice.doh||state.currentTest.message!==expected)throw Error('incorrect system DNS result notice');
  }
}
async function testVersionCheckBackground(){
  let resolveJob,progressJob,painted=0,started=0,probe={ok:true,status:'running',phase:'engine'};
  const root={},st={dnscrypt_engine:'',lan:'192.0.2.1',luci_version:'3.30.72'};
  const ctx={state:{pageNotice:{}},window:{dmCurrentRoot:root,dmState:st},globalUpdateNotice:()=>{},
    currentRoute:()=> 'dashboard',rootAlive:()=>true,repaintVersionsCard:()=>{painted++;},yes:v=>Number(v)===1,
    hasAvailableUpdates:s=>Number(s.luci_update_available)===1,
    callUpdateCheck:()=>{started++;return Promise.resolve({ok:true,job:'version'});},
    callJob:()=>Promise.resolve(probe),
    awaitSettingResult:(_,progress)=>new Promise(r=>{resolveJob=r;progressJob=progress;})};
  vm.createContext(ctx);
  vm.runInContext(extract('function paintVersionCheckOnDashboard(root){','function backgroundRequest(fn){'),ctx);
  const pending=ctx.checkUpdate(root,true);
  ctx.checkUpdate(root,true);
  await delay();
  if(started!==1||!ctx.state.versionCheck.running||painted!==1)throw Error('version check does not wait for its background job');
  progressJob({status:'running',started:Math.floor(Date.now()/1000)-8,phase:'luci'});
  if(ctx.state.versionCheck.phase!=='luci'||painted!==2)throw Error('real version phase was not displayed');
  resolveJob({ok:true,dnscrypt_engine:'',manager_check_ok:1,luci_update_checked:1,catalog_check_ok:1,luci_update_available:1,lan:'203.0.113.1'});
  await pending;
  if(ctx.state.versionCheck.running||painted!==3||ctx.state.versionCheck.type!=='ok'||!ctx.state.versionCheck.message.includes('есть обновления')||ctx.window.dmState.lan!==st.lan)throw Error('version result did not complete locally');
  const resumed=ctx.resumeVersionCheck(root);
  await delay();
  if(!ctx.state.versionCheck.running)throw Error('resumed version check did not display progress');
  resolveJob({ok:false,error:'Тестовая ошибка'});
  await resumed;
  if(ctx.state.versionCheck.running||ctx.state.versionCheck.message!=='Тестовая ошибка'||ctx.state.versionCheck.type!=='error')throw Error('resumed check left loading or hid its failure');
  const current=Math.floor(Date.now()/1000);
  ctx.window.dmState={dnscrypt_engine:'dnscrypt-proxy2',hdp_version:'2.1.15',hdp_check_ok:1};
  ctx.state.versionCheck={running:false,jobStarted:current-7,resultConfirmed:false};
  probe={ok:true,status:'done',result:'ok',started:current-7,finished:current,output:JSON.stringify({
    ok:true,version_engine:'dnscrypt-proxy2',manager_check_ok:1,luci_update_checked:1,catalog_check_ok:1,
    hdp_version:'2.1.15',hdp_check_ok:0,hdp_update_error:'Репозиторий не ответил',
    native_catalog_updater:1,native_catalog_check:'fail'
  })};
  await ctx.resumeVersionCheck(root);
  if(ctx.state.versionCheck.running||ctx.state.versionCheck.type!=='info'||ctx.window.dmState.hdp_check_ok!==0||
      ctx.window.dmState.hdp_update_error!=='Репозиторий не ответил'||!ctx.state.versionCheck.message.includes('DNSCrypt Proxy 2: Репозиторий не ответил')||
      !ctx.state.versionCheck.message.includes('Каталог DNSCrypt: не обновился'))throw Error('completed version check was not recovered or its DNSCrypt error was hidden');
  const paints=painted;await ctx.resumeVersionCheck(root);
  if(painted!==paints)throw Error('same completed version check painted twice');

}
async function testCatalogProtocolOnFirstOpen(){
  for(const engine of ['dnscrypt-proxy2','https-dns-proxy'])for(const protocol of ['native','doh']){
    let selectors=[];const state={category:'all',catalogCountry:'all',catalogProtocol:protocol,offset:0,limit:18,pageNotice:{}};
    let releaseStatus;const status=new Promise(resolve=>{releaseStatus=resolve;});
    const ctx={state,window:{},Promise,Object,Array,JSON,Date,Error,callDohStatus:()=>status,callPageMeta:()=>Promise.resolve({ok:true,catalog_engine:engine}),callCatalog:(category)=>{selectors.push(category);return Promise.resolve({ok:true,servers:[]});}};
    vm.createContext(ctx);vm.runInContext(extract('function catalogEngine(st){','function catalogContextCurrent(')+extract('function catalogSelectorFor(','function catalogSortControl(')+extract('function routeStatusCall(){','function ensureStatusPromise('),ctx);
    const pending=ctx.routeStatusCall('catalog');await delay();
    if(selectors.length!==1)throw Error('catalog waited for slow status');
    releaseStatus({ok:true,dnscrypt_engine:engine});await pending;
    const expected='grouped:'+(engine==='dnscrypt-proxy2'?protocol+':':'')+'all';
    if(selectors[0]!==expected||state.catalogCacheSelector!==expected)throw Error('incorrect first catalog: '+selectors[0]);
  }
  const selectors=[],state={category:'all',catalogCountry:'all',catalogProtocol:'native',offset:0,limit:18,pageNotice:{}};
  const ctx={state,window:{},Promise,Object,Array,JSON,Date,Error,callDohStatus:()=>Promise.resolve({ok:true,dnscrypt_engine:'https-dns-proxy'}),callPageMeta:()=>Promise.resolve({ok:true,catalog_engine:'dnscrypt-proxy2'}),callCatalog:category=>{selectors.push(category);return Promise.resolve({ok:true,servers:[]});}};
  vm.createContext(ctx);vm.runInContext(extract('function catalogEngine(st){','function catalogContextCurrent(')+extract('function catalogSelectorFor(','function catalogSortControl(')+extract('function routeStatusCall(){','function ensureStatusPromise('),ctx);
  await ctx.routeStatusCall('catalog');
  if(selectors.join()!=='grouped:native:all,grouped:all'||state.catalogCacheSelector!=='grouped:all')throw Error('catalog did not recover from engine change');
}
async function testRecentJobUsesSingleRequest(){
  const calls=[],inserted=[];
  const root={children:[],querySelector:()=>null,insertBefore:box=>inserted.push(box)};
  const ctx={callJob:id=>{calls.push(id);return Promise.resolve({ok:true,job:'setting',status:'running',started:'1'});},rootAlive:()=>true,E:()=>({}),badge:()=>'',window:{setTimeout:()=>{},sessionStorage:{getItem:()=>null,setItem:()=>{}}},Date,JSON,String,Number,Promise};
  vm.createContext(ctx);vm.runInContext(extract('function showRecentJob(root){','function resumeRunningProfile(root){'),ctx);
  ctx.showRecentJob(root);await delay();
  if(calls.join()!=='recent'||inserted.length!==1)throw Error('recent job recovery must use one request and render its result');
}
async function testDomainDiagnosticStaleResult(){
  const assert=require('node:assert/strict');
  let respond, reject, domainSent;
  const ctx={
    E:(tag,attrs,children)=>({tag,attrs,children,value:'',textContent:'',addEventListener(k,fn){this[k]=fn;},replaceChildren(node){this.textContent=node.children.join('');},appendChild(){}}),
    btn:(label,cls,click)=>({click,disabled:false,classList:new Set(),setAttribute(){},removeAttribute(){}}),
    card:(label,nodes)=>nodes,
    callDiagnoseDomain:(domain,qtype)=>new Promise((resolve,fail)=>{domainSent=[domain,qtype];respond=resolve;reject=fail;})
  };
  vm.createContext(ctx);
  vm.runInContext(extract('function domainDiagnosticCard(){',"\n  var e=root.querySelector('#dm-network')"),ctx);
  const [,controls,result]=ctx.domainDiagnosticCard();
  const [input,type,button]=controls.children;
  button.classList.remove=button.classList.delete;
  const edit=value=>{input.value=value;input.input();};
  for(const [kind,edited] of [['reject',true],['reject',false],['error',true],['error',false],['success',true],['revert',true]]){
    edit('old.example');button.click();
    assert.deepEqual(domainSent,['old.example','A']);
    assert.equal(button.disabled,true);
    if(edited)edit('new.example');
    if(kind==='revert')edit('old.example');
    if(kind==='reject'||kind==='revert')reject(new Error('transport'));
    else if(kind==='error')respond({ok:false,error:'Тестовая ошибка'});
    else respond({ok:true,query_ok:true,answer:'192.0.2.10'});
    await new Promise(resolve=>setImmediate(resolve));
    assert.equal(button.disabled,false);
    assert.equal(button.classList.has('dm-pending'),false);
    assert.equal(result.textContent,edited?'':kind==='reject'?'Не удалось выполнить проверку.':'Тестовая ошибка');
  }  edit('example.com');
  type.value='AAAA';type.change();button.click();
  assert.deepEqual(domainSent,['example.com','AAAA']);
  type.value='HTTPS';type.change();
  respond({ok:true,qtype:'AAAA',outcome:'record'});
  await new Promise(resolve=>setImmediate(resolve));
  assert.equal(result.textContent,'');
  button.click();
  respond({ok:true,outcome:'address'});
  await new Promise(resolve=>setImmediate(resolve));
  assert.match(result.textContent,/DNS-тип не подтверждён/);
  button.click();
  respond({ok:true,qtype:'HTTPS',outcome:'nodata',answer:'NOERROR',configured_rules:''});
  await new Promise(resolve=>setImmediate(resolve));
  assert.match(result.textContent,/записи HTTPS нет/);
  edit('192.168.1.20');button.click();
  assert.deepEqual(domainSent,['192.168.1.20','PTR']);
  respond({ok:true,qtype:'PTR',scope:'local',outcome:'record',answer:'nas.lan.'});
  await new Promise(resolve=>setImmediate(resolve));
  assert.match(result.textContent,/Найдено локальное имя/);
  edit('fd00::4');button.click();
  assert.deepEqual(domainSent,['fd00::4','PTR']);
  respond({ok:true,qtype:'PTR',scope:'local',outcome:'local_miss',answer:''});
  await new Promise(resolve=>setImmediate(resolve));
  assert.match(result.textContent,/Локальное имя для этого IP не найдено/);
  edit('example.com');button.click();
  assert.deepEqual(domainSent,['example.com','HTTPS']);
  respond({ok:true,qtype:'HTTPS',outcome:'record'});
  await new Promise(resolve=>setImmediate(resolve));
}

function testCustomCatalogFormsMatchEngine(){
  let nodes=[];
  const pane={classList:{toggle(){}},appendChild(n){nodes.push(n);}};
  const ctx={
    window:{dmState:{},dmCatalog:{servers:[]}},state:{pageNotice:{}},L:{url:s=>s},CATEGORY:[],
    catalogFilterCheckActive:()=>false,catalogCountryControls:()=>null,catalogSortControl:()=>null,catalogGroups:()=>[],
    dnsproxyEditor:()=>null,dnsproxyCatalogControls:()=>null,resumeEngine:()=>{},dnscryptPoolDraft:()=>({items:[]}),dnscryptOptions:()=>({protocol:'native'}),
    renderTestAgeCommon:()=>null,renderCatalogBody:()=>{},
    customDnscryptForm:()=>({title:'Добавить свой DNSCrypt'}),
    card:(title,children)=>({title,children}),foldSection:(key,title,content)=>({children:[content]}),
    btn:()=>null,E:(tag,attrs,children)=>({tag,attrs,children,appendChild(){},addEventListener(){}})
  };
  vm.createContext(ctx);
  vm.runInContext(extract('function catalogEngine(st){','function saveCustomDns(')+extract('function customDohForm(','function customDnscryptForm(')+extract('function renderCatalog(root,arrival){','// Group only known catalog entries'),ctx);
  for(const [engine,expected] of [['https-dns-proxy',['Добавить свой DoH']],['dnscrypt-proxy2',['Добавить свой DoH','Добавить свой DNSCrypt']],['dnsproxy',['Добавить свой DoH']],['unknown',[]]]){
    nodes=[];ctx.window.dmState={dnscrypt_engine:engine};
    ctx.renderCatalog({querySelector:()=>pane});
    function formsIn(node){return !node?[]:Array.isArray(node)?node.flatMap(formsIn):String(node.title||'').startsWith('Добавить свой ')?[node.title]:formsIn(node.children);}
    const forms=formsIn(nodes);
    if(forms.join('|')!==expected.join('|'))throw Error('wrong custom DNS form(s) for '+engine+': '+forms.join(', '));
  }
}
function testCatalogDisclosureMotion(){
  for(const reduced of [false,true]){
    let renders=0, focus=0;
    const elements=[],frames=[],timers=new Map();
    const parent={insertBefore(node,before){const i=elements.indexOf(before);elements.splice(i>=0?i:elements.length,0,node);node.parentNode=this;}};
    function E(tag,attrs,children){
      return {tag,attrs,children,parentNode:null,classList:{toggle(){}},focus(){focus++;},
        remove(){elements.splice(elements.indexOf(this),1);this.parentNode=null;},
        setAttribute(k,v){this.attrs[k]=v;},removeAttribute(k){delete this.attrs[k];}};
    }
    const ctx={state:{},E,btn:(label,cls,click)=>({label,click}),isUserDnsRecord:()=>false,catalogDisplayName:d=>d.id,
      window:{matchMedia:()=>({matches:reduced}),requestAnimationFrame:fn=>frames.push(fn),
        setTimeout:fn=>{const key={};timers.set(key,fn);return key;},clearTimeout:key=>timers.delete(key)}};
    vm.createContext(ctx);
    vm.runInContext(extract('var dmRouteMotionMs=','var dmModalOpener=')+extract('var catalogFamilies=','function catalogLifecycleBadge('),ctx);
    assert(ctx.dmCatalogCloseMs>=1500,'catalog cards survive their extended close transition');
    elements.push(...ctx.catalogGroups([{id:'quad9_secure'},{id:'quad9_ecs'}],d=>{renders++;return d.id;},()=>{throw Error('catalog redrawn on provider disclosure');}));
    const toggle=elements[0];
    toggle.parentNode=parent;
    assert.equal(renders,0,'closed provider variants should be lazy');
    toggle.attrs.click();
    assert.equal(toggle.attrs['aria-expanded'],'true');
    assert.equal(renders,2);
    assert.equal(elements.length,2);
    const panel=elements[1];
    if(!reduced){assert.equal(panel.attrs['data-open'],'0');while(frames.length)frames.shift()();}
    assert.equal(panel.attrs['data-open'],'1');
    const close=panel.children[0].children[0].children[0].children[1].click;
    close();
    assert.equal(focus,1,'closing with inner button restores focus to provider');
    assert.equal(toggle.attrs['aria-expanded'],'false');
    assert.equal(panel.attrs['aria-hidden'],'true');
    if(!reduced){
      assert.equal(elements.length,2,'panel stays mounted during collapse');
      toggle.attrs.click();
      assert.equal(panel.attrs['data-open'],'1');
      assert.equal(timers.size,0,'reopen cancels pending removal');
      assert.equal(renders,2,'reopen reverses the existing transition');
      toggle.attrs.click();
      const f=timers.values().next().value;f();
    }
    assert.equal(elements.length,1);
    assert.equal(toggle.attrs['aria-controls'],undefined);
  }
}
testCatalogDisclosureMotion();
async function testUpdateVersionReadback(){
  let reads=0,invalidations=0,paints=0,reloads=0;
  let installed='3.30.167';
  const root={},prev=Object.create(null);
  const ctx={state:{},window:{dmCurrentRoot:root,location:{reload(){reloads++;}},setTimeout(fn){fn();}},
    document:{hidden:false},sessionStorage:{getItem:k=>prev[k],setItem:(k,v)=>{prev[k]=v;}},
    dmUiLoadedVersion:'3.30.167',rootAlive:()=>true,currentRoute:()=>'dashboard',
    backgroundRequest:f=>f(),invalidateRouteCaches:()=>{invalidations++;},
    ensureStatusPromise:async function(route){assert.equal(route,'dashboard');reads++;return {luci_version:installed,ok:true};},
    applyStatusToCurrentRoot:(reported)=>{assert.equal(reported.luci_version,installed);paints++;}};
  vm.createContext(ctx);
  vm.runInContext(extract('function refreshAfterPackageUpdate(','function watchBackground('),ctx);
  await ctx.refreshAfterPackageUpdate(root,true);
  assert.equal(paints,1,'no-op update repaints fresh versions');
  assert.equal(invalidations,1,'do not reuse status requested before update');
  installed='3.30.168';
  ctx.document.hidden=true;
  await ctx.refreshAfterPackageUpdate(root,true);
  assert.equal(reloads,0,'hidden page must not be reloaded');
  ctx.document.hidden=false;
  assert.equal((await ctx.refreshAfterPackageUpdate(root,true)).reloading,true);
  assert.equal((await ctx.refreshAfterPackageUpdate(root,true)).outdatedPage,true);
  assert.equal(reloads,1,'reload at most once for this version');
  assert.equal(reads,4);
}
async function testUpdatedPageReload(){
  for(const mode of ['own','overlap','passive','hidden','failed','other-root','no-luci']){
    let reloads=0,notices=[];
    const root={}, done=mode==='failed'?'fail':'ok';
    const ctx={state:{},window:{dmCurrentRoot:mode==='other-root'?{}:root,dmState:{},
      location:{reload:()=>{reloads++;}},setTimeout:()=>{}},
      document:{hidden:mode==='hidden'},rootAlive:()=>true,setTimeout,clearTimeout,
      callJob:()=>Promise.resolve({ok:true,status:done==='ok'?'done':'failed',result:done,output:
        JSON.stringify({reload:mode!=='no-luci',message:'Готово'})}),
      globalUpdateNotice:m=>notices.push(m),renderOverview:()=>{},refresh:()=>Promise.resolve(),
      currentRoute:()=>'dashboard',invalidateRouteCaches:()=>{},ensureStatusPromise:()=>Promise.resolve({luci_version:'3.30.167'}),
      dmUiLoadedVersion:'3.30.167',applyStatusToCurrentRoot:()=>{}};
    vm.createContext(ctx);
    vm.runInContext(extract('function backgroundRequest(fn){','function updateEngine(root){'),ctx);
    if(mode==='overlap')ctx.watchBackground(root,'update');
    ctx.watchBackground(root,'update',mode!=='passive');
    await delay();
    assert.equal(reloads,mode==='own'||mode==='overlap'?1:0,mode);
    if(mode==='passive')assert.ok(notices.every(m=>!m.includes('Обновите страницу')));
  }
}
function testOperationFeedbackLifetime(){
  const timers=[],completed=[];
  const ctx={state:{},E:(tag,attrs,children)=>({tag,attrs,children}),dnsMotionReduced:()=>false,window:{
    setTimeout(fn,ms){timers.push({fn,ms});return timers.length-1;},
    clearTimeout(id){timers[id].cleared=true;}
  }};
  vm.createContext(ctx);
  vm.runInContext(extract('function managedFeedback(','function localOperationFeedback('),ctx);
  const draw=(text,type)=>ctx.managedFeedback('operation-example',text,type,()=>completed.push(text));
  assert.equal(draw('Применяю…','info').children[0].attrs.role,'status');
  assert.equal(timers.length,0);
  assert.match(draw('Сохранено','ok').attrs.class,/dm-feedback-arrival/);
  assert.equal(timers[0].ms,5500);
  assert.doesNotMatch(draw('Сохранено','ok').attrs.class,/dm-feedback-arrival/);
  assert.equal(timers.length,1,'ordinary repaint cannot reset expiry');
  const err=draw('Не сохранено','error');
  assert.equal(err.children[0].attrs.role,'alert');
  assert.equal(err.children[1].attrs['aria-label'],'Закрыть уведомление');
  assert.equal(timers.length,1,'errors do not expire on a timer');
  assert.equal(timers[0].cleared,true);
  timers[0].fn();assert.equal(completed.length,0,'an older timer cannot dismiss a new result');
  err.children[1].attrs.click();assert.deepEqual(completed,['Не сохранено']);
  assert.equal(draw('Не сохранено','error'),null,'a dismissed error does not reappear on repaint');
  draw('Применяю…','info');draw('Сохранено','ok');timers[1].fn();
  assert.deepEqual(completed,['Не сохранено','Сохранено']);
}
testOperationFeedbackLifetime();
testCustomCatalogFormsMatchEngine();
Promise.all([testUpdatedPageReload(),testUpdateVersionReadback(),testReopenNamedJobs(),testReopenDnscryptPool(),testDomainDiagnosticStaleResult(),testRecentJobUsesSingleRequest(),testCatalogFinalProgress(),testSettingFeedbackBeforeRefresh(),testSettingResponsivePolling(),testDnscryptCatalogToggle(),testCatalogProtocolOnFirstOpen(),testDnscryptCatalogCardActions(),testCatalogPageStartAndStop(),testDnscryptAutoBadge(),testDnscryptCatalogProgress(),testDnscryptCatalogNativeLatency(),testVersionCheckBackground(),testEngineCardsBothDirections(),testEngineSwitchConfirmation(),testSystemDnsSuccessNotice(),testProfileNotice(),testForcedDnsControls(),testEncryptedDnsControls(),testBrowserDnsControls(),testDnscryptAutoCatalogNetworkControls(),testCurrentDnsNotice(),testTestAgePresets(),testCatalogCardActions(),testCachePresets(),testTimePresetCards(),testSettingToggle(),testProfileApplyWithoutPopup(),testDnscryptDiagnosticDisplay(),testRunningProfileTimeout(),testTimePresetWhitespace(),testPoolSelectionRefresh(),testProfileClickBothEngines(),testDnsproxyProfileCards(),testDnscryptPoolPresentation(),testRegionalSelection(),testResumeCatalog(),testBackgroundStartTimeout(),testBackgroundUnknown(),testBackgroundNavigation(),testBackgroundFailure(),testDoHRemove(),testSingleError(),testBadgeWithoutDuration(),testPollNavigation(),testLongCatalogProgress(117),testLongCatalogProgress(5,true),testRouteCache(),testCachedReadOnly(),testInitialStatusDuringJob(),testCanceledOverviewStatus(),testBackgroundStartsAfterStatus(),testAdditionalRouteCache(),testResumeCache(),testSettingConnectionLoss(),testRegionalConnectionLoss(),testProfileMissingJob(),testJobTransientError(),testUninstallUnresponsiveStatus(),testProfileStatus(),testSlotDraft(),testDeviceSave(),testCatalogError(),testFoldState(),testCustomDnsFeedback(),testBootstrapForm(),testLogScroll(),testJournalReadModes(),testLogAutoRefresh(),testHeaderCheckKind()]).catch(e=>{console.error(e);process.exitCode=1;});

{
  const nodes=Object.create(null);
  const panel={__dmFlowRouterDetail:'dnsmasq · 192.168.1.1',querySelector:selector=>nodes[selector]||(nodes[selector]={textContent:'',getAttribute(){return null;},setAttribute(){},removeAttribute(){}})};
  panel.querySelector('.dm-flow-history').__dmHistoryRows=[];
  const ctx={flowTimeKey:()=>'',currentClientName:()=> 'Fixture-PC',flowRoute:event=>({edges:event.edges,note:'',raw:''}),flowResultTone:()=>null,flowTypeLabel:()=> 'IPv4',flowCryptLabel:()=> 'ответ',flowDnsmasqLine:()=>null};
  vm.createContext(ctx);
  vm.runInContext(extract('function flowLocalAddress(addr){','// Host hints')+extract('function flowLogEvent(engine,line){','function flowLogEvents(engine,rows){')+extract('function paintDnsFlowClient(panel,event){','function flowResultTone(event){'),ctx);
  const query=ip=>ctx.flowLogEvent('dnscrypt','[2026-12-14 14:13:28]\t'+ip+'\tqa.example\tA\tPASS\t0ms\t-\tcached:1');
  for(const [raw,expected] of [['127.0.0.1','127.0.0.1'],['"::1"','::1']]){
    const event=query(raw);assert.equal(event.client,'');assert.equal(event.localSender,expected);
    ctx.showDnsFlowEvent(panel,event,false);
    assert.equal(nodes['.dm-flow-client strong'].textContent,'Исходный клиент неизвестен');
    assert.equal(nodes['.dm-flow-router strong'].textContent,'Локальный вход');
    assert.match(nodes['.dm-flow-router span'].textContent,/служба не определена/);
    assert.equal(nodes['.dm-flow-router span'].textContent.split(' ')[0],expected);
  }
  const direct=query('192.168.1.7');assert.equal(direct.client,'192.168.1.7');assert.equal(direct.localSender,'');
  ctx.showDnsFlowEvent(panel,direct,false);
  assert.equal(nodes['.dm-flow-client strong'].textContent,'192.168.1.7');
  assert.equal(nodes['.dm-flow-router span'].textContent,'dnsmasq · 192.168.1.1');
  ctx.showDnsFlowEvent(panel,{origin:'dnsmasq',client:'192.168.1.7',name:'qa.example'},false);
  assert.equal(nodes['.dm-flow-client strong'].textContent,'Fixture-PC');
  ctx.showDnsFlowEvent(panel,null,false);
  assert.equal(nodes['.dm-flow-router strong'].textContent,'DNS роутера');
}


async function testLocalDnsAliasEditor(){
  let dialog, closed=0, calls=[], rows=[{name:'nas.lan',ip:'192.0.2.1',type:'A'},{name:'nas.lan',ip:'2001:db8::1',type:'AAAA'},{name:'box.lan',ip:'192.0.2.2',type:'A'}];
  const make=(tag,attrs={},children=[])=>{
    const n={tag,attrs,children:Array.isArray(children)?children:[children],on:{},value:attrs.value||'',addEventListener(k,f){this.on[k]=f;},replaceChildren(...v){this.children=v;}};
    if(tag==='select'&&n.children[0])n.value=n.children[0].attrs.value;
    return n;
  };
  const ctx={E:make,document:{createTextNode:v=>v},btn:(text,k,click,attrs={})=>({...make('button',attrs,[text]),click}),
    showDnsModal:(title,fields)=>{dialog=make('dialog',{},fields);},hideDnsModal:()=>{closed++;},
    callLocalRecords:async()=>({ok:true,records:rows}),
    callSaveLocalRecord:async(...a)=>{calls.push(['save',...a]); rows=rows.filter(r=>r.name!==a[0]).concat({name:a[0],type:'CNAME',target:a[4]}); return {ok:true,records:rows};},
    callDeleteLocalRecord:async(...a)=>{calls.push(['remove',...a]);rows=rows.filter(r=>r.name!==a[0]);return {ok:true,records:rows};}
  };
  vm.createContext(ctx);
  vm.runInContext(extract('function localDnsNamesPanel(){','function renderNetwork('),ctx);
  const walk=(n,fn)=>{if(!n||typeof n!=='object')return null;if(fn(n))return n;for(const c of n.children||[]){const result=walk(c,fn);if(result)return result;}return null;};
  const label=(n,s)=>walk(n,v=>v.attrs?.['aria-label']===s);
  const btnText=(n,s)=>walk(n,v=>v.tag==='button'&&v.children[0]===s);
  const next=()=>new Promise(resolve=>setImmediate(resolve));
  const panel=ctx.localDnsNamesPanel();panel.open=true;panel.on.toggle();await next();
  btnText(panel,'Добавить имя').click();
  const kind=label(dialog,'Тип локальной записи'); assert.equal(kind.value,'address');
  kind.value='alias';kind.on.change();assert.equal(label(dialog,'IP-адрес устройства').hidden,true);
  const target=label(dialog,'На какое имя указывает алиас');
  assert.equal(target.hidden,false);assert.equal(target.children.filter(x=>x.attrs.value==='nas.lan').length,1);
  label(dialog,'Локальное имя').value='storage.lan';target.value='nas.lan';
  btnText(dialog,'Добавить запись').click();await next();
  assert.deepEqual(calls[0],['save','storage.lan','','','CNAME','nas.lan']);assert.equal(closed,1);
  label(panel,'Изменить storage.lan CNAME').click();
  const nextTarget=label(dialog,'На какое имя указывает алиас');assert.equal(nextTarget.value,'nas.lan');nextTarget.value='box.lan';
  btnText(dialog,'Сохранить запись').click();await next();
  assert.deepEqual(calls[1],['save','storage.lan','','nas.lan','CNAME','box.lan']);
  label(panel,'Удалить storage.lan CNAME').click();btnText(dialog,'Удалить запись').click();await next();
  assert.deepEqual(calls[2],['remove','storage.lan','','CNAME','box.lan']);assert.equal(closed,3);
}
testLocalDnsAliasEditor().catch(e=>{console.error(e);process.exitCode=1;});
