'use strict';
const fs = require('fs'), vm = require('vm');
const src = fs.readFileSync(process.argv[2], 'utf8');
function extract(a, b) { const i = src.indexOf(a), j = src.indexOf(b, i); if (i < 0 || j < 0) throw Error('missing ' + a); return src.slice(i, j); }
const ctx = { E: (tag, attrs, children) => ({ tag, attrs, children }) };
vm.createContext(ctx);
vm.runInContext(extract('function btn(label,cls,fn,extra)', 'function row(label,node)'), ctx);
const pending = ctx.btn('Проверяю…', '', null, { disabled: true, busy: true });
const blocked = ctx.btn('Проверить', '', null, { disabled: true, busy: false });
if (!pending.attrs.class.includes('dm-pending') || pending.attrs['aria-busy'] !== 'true') throw Error('running button has no indicator');
if (blocked.attrs.class.includes('dm-pending') || blocked.attrs['aria-busy']) throw Error('disabled button appears to be running');
if (!src.includes('@media(prefers-reduced-motion:reduce)')) throw Error('reduced motion not supported');
console.log('loading indicators: OK');
const overview=extract('function renderOverview(root,st){','function resolverRows(st,root){');
if(overview.includes("card('Общий набор'")||!overview.includes('overview.insertBefore(statusCard'))throw Error('dashboard pool card was not removed');
if(!extract('function buildVersionsCard','function repaintVersionsCard').includes('dm-versions-scan')||!src.includes('@keyframes dm-version-sweep'))throw Error('version check has no activity strip');
const meters=extract('function renderSystemCard(root,st){','/* The saved slot configuration');
if(meters.includes('old.replaceWith(')||!meters.includes('bar.style.width=width')||meters.includes('buildSystemCard('))throw Error('system meters must update without replacing the card');
const primer=extract('function renderOverviewLoading(root){','function renderOverview(root,st){');
if(primer.includes('buildDnsFlow(')||!overview.includes('statusCard=existing;'))throw Error('the live map must wait for status, then survive an ordinary refresh');
const connectivity=extract('function pollConnectivity(root){','function startAutoStatus(root){');
if((connectivity.match(/renderInternetStatus\(root\)/g)||[]).length!==2)throw Error('connectivity check does not mark its start and finish');
if(!src.includes('.dm-system-card .dm-system-meter-track i,.dm-system-internet .dm-badge{transition:none}'))throw Error('system meters ignore reduced motion');
const internet=extract('function animateReading(node){','function systemNetworkBadge(');
let badgeClass='', classWrites=0, motion=0, cancels=0;
const label={textContent:'',isConnected:true,animate:()=>{motion++;return {cancel:()=>{cancels++;}};}},badgeNode={attrs:{},querySelector:()=>label,
  get className(){return badgeClass;},set className(value){classWrites++;badgeClass=value;},
  setAttribute(n,v){this.attrs[n]=v;},removeAttribute(n){delete this.attrs[n];}};
const internetCtx={state:{internetPollBusy:true,internetCheck:{reachable:true,latency:'8.123'}},
  window:{matchMedia:()=>({matches:true})}};
const root={querySelector:s=>{if(s!=='#dm-runtime-internet .dm-badge')throw Error('badge replaced');return badgeNode;}};
vm.createContext(internetCtx);
vm.runInContext(extract('function dnsMotionReduced(){','function showDnsModal(')+internet,internetCtx);
internetCtx.renderInternetStatus(root);
if(!badgeNode.className.includes('dm-ok')||label.textContent!=='Связь есть · 8.1 мс'||badgeNode.attrs['aria-busy']!=='true')throw Error('polling hid the last network reading');
internetCtx.renderInternetStatus(root);
if(motion!==0)throw Error('the same value must not animate');
internetCtx.state.internetPollBusy=false;
internetCtx.state.internetCheck.latency='9.04';
internetCtx.renderInternetStatus(root);
if(!badgeNode.className.includes('dm-ok')||label.textContent!=='Связь есть · 9 мс'||badgeNode.attrs['aria-busy']||motion!==0)throw Error('network value or motion did not update');
if(classWrites!==1)throw Error('polling restarted the status indicator');
internetCtx.window.matchMedia=()=>({matches:false});
for(const [i,[check,notice]] of [[{reachable:false},'Связь не подтверждена'],[{error:true},'Не удалось проверить']].entries()){
  internetCtx.state.internetCheck=check;
  internetCtx.renderInternetStatus(root);
  if(badgeNode.className.includes('dm-ok')||label.textContent!==notice||motion!==i+1||cancels!==i)throw Error('failed check looks online or did not use one finite fade per change');
}
internetCtx.renderInternetStatus(root);
if(motion!==2)throw Error('unchanged failure restarted its fade');
if(!src.includes('.dm-badge.dm-ok .dm-dot:after{content:none;animation:none}'))throw Error('internet pulse ignores reduced motion');
internetCtx.state.internetCheck=null;
internetCtx.renderInternetStatus(root);
if(label.textContent!=='Нет данных'||badgeNode.className.includes('dm-ok'))throw Error('first poll implies a result');
{
  const c={state:{runtimeCpuLoad:null,runtimeMemoryTotal:null,runtimeMemoryAvailable:null},
    rootAlive:()=>true,document:{hidden:false},currentRoute:()=> 'dashboard',
    syncLocalUptime:()=>{},renderSystemCard:()=>{},applyDnsFlowOverview:()=>{},loadPercent:()=>null,
    memory:(t,a)=>t-a+' kB',memoryPercent:(t,a)=>Math.round((t-a)*100/t)};
  let calls=0;
  c.callRuntime=()=>{calls++;return Promise.resolve({ok:true,cpu_load:29,memory_total_kb:4096,memory_available_kb:calls===1?2048:1024,uptime:10});};
  vm.createContext(c);
  vm.runInContext(extract('function systemReading(', 'function systemMeter('),c);
  vm.runInContext(extract('function applyRuntime(root,rt)', 'function pollConnectivity(root)'),c);
  const check=(ok,msg)=>{if(!ok)throw Error(msg);};
  (async()=>{
    check(c.systemReadings({})[0].value==='—','unknown CPU must not show false 0');
    await c.pollSystem({querySelector:()=>null});
    check(c.systemReadings({memory_total_kb:1000,memory_available_kb:200})[1].value==='2048 kB','resources must use runtime values');
    const pending=c.pollSystem({querySelector:()=>null});await c.pollSystem({querySelector:()=>null});await pending;
    check(calls===2&&c.systemReadings({})[1].value==='3072 kB','RAM must update from same RPC without overlap');
    c.document.hidden=true;await c.pollSystem({querySelector:()=>null});
    check(calls===2,'hidden tab still polls runtime');
    c.document.hidden=false;
    const good=c.callRuntime, clock={textContent:'stale'};
    c.callRuntime=()=>Promise.reject(Error('offline'));
    await c.pollSystem({querySelector:sel=>sel==='#dm-runtime-uptime'?clock:null});
    check(clock.textContent==='—'&&c.systemReadings({load1:4,memory_total_kb:1000,memory_available_kb:20}).every(x=>x.value==='—'),'offline readings must not look live');
    c.callRuntime=good;await c.pollSystem({querySelector:()=>null});
    check(c.systemReadings({})[0].value==='29%','runtime recovery failed');
  })().catch(e=>{console.error(e);process.exitCode=1;});
}
{
  const c={state:{},document:{hidden:false},rootAlive:()=>true,currentRoute:()=> 'dashboard',
    renderInternetStatus:()=>{},Date:{now:()=>now},callConnectivity:()=>new Promise(resolve=>{calls++;release=resolve;})};
  let now=0,calls=0,release;
  vm.createContext(c);vm.runInContext(connectivity,c);
  (async()=>{
    const initial=c.pollConnectivity({});await c.pollConnectivity({});
    if(calls!==1)throw Error('overlapping connectivity check');
    release({ok:true,reachable:true});await initial;
    now=4999;await c.pollConnectivity({});if(calls!==1)throw Error('ping ran too early');
    now=5000;c.document.hidden=true;await c.pollConnectivity({});if(calls!==1)throw Error('ping ran in hidden tab');
    c.document.hidden=false;const second=c.pollConnectivity({});if(calls!==2)throw Error('ping did not resume after 5s');
    now=11000;await c.pollConnectivity({});if(calls!==2)throw Error('a slow probe may not overlap the next interval');
    release({ok:true,reachable:true});await second;
    const resumed=c.pollConnectivity({});if(calls!==3)throw Error('ping stalled after a slow probe');
    release({ok:true,reachable:true});await resumed;
  })().catch(e=>{console.error(e);process.exitCode=1;});
}
if(overview.includes('firstElementChild.replaceWith(sysCard)')||!overview.includes('systemDetails(system.firstElementChild,st)'))
  throw Error('full status refresh must preserve the system card');
const choiceCtx={state:{busy:true,busySetting:'force',busySettingValue:0}};
vm.createContext(choiceCtx);
vm.runInContext(extract('function pendingSettingChoice(', 'function setSettingFeedback('),choiceCtx);
if(!choiceCtx.pendingSettingChoice('force',0)||choiceCtx.pendingSettingChoice('force',1)||choiceCtx.pendingSettingChoice('encrypted_dns',0))
  throw Error('button spinner must mark the requested operation only');
choiceCtx.state.busySettingValue=null;
if(choiceCtx.pendingSettingChoice('force',0))throw Error('unknown action direction must not imply a button');
const toggleCtx={state:{busy:true,busySetting:'hdp_query_log'},E:ctx.E,badge:(kind,text)=>({kind,text}),settingFeedback:()=>null,setSetting:()=>{throw Error('locked toggle fired');}};
vm.createContext(toggleCtx);
vm.runInContext(extract('function networkWriteCurrent(', 'function watchdogCard('),toggleCtx);
let toggle=toggleCtx.settingToggle({},'Log','',true,'hdp_query_log',false).children[0];
if(!toggle.attrs.class.includes('dm-setting-saving')||toggle.attrs['aria-busy']!=='true'||!toggle.attrs.disabled)
  throw Error('saving toggle must display its progress and block a second click');
toggle.attrs.click();
toggle=toggleCtx.settingToggle({},'Other','',true,'browser_dns',false).children[0];
if(toggle.attrs.class.includes('dm-setting-saving')||toggle.attrs['aria-busy'])
  throw Error('unrelated toggle must not look busy');
if(!src.includes('prefers-reduced-motion:reduce){.dm-flow-details[open] .dm-flow-history{animation:none}}'))
  throw Error('history reveal must respect reduced motion');

const map=extract('function buildDnsFlow(st,crypt){','function showDnsFlowEvent(');
const resultRow=map.slice(map.indexOf("'dm-flow-result'"),map.indexOf("'dm-flow-details'"));
if(map.includes('__dmFlowPreview')||!resultRow.includes("E('a',")||/dm-startup-track|dm-startup-skeleton/.test(primer))throw Error('cold load must show one status indicator and keep the live map link');

// A skipped poll must never leave a completed check disguised as a stale green result.
{
  const vm=require('vm'), steps={};
  vm.createContext(steps);
  steps.Date={now:()=>65000};
  vm.runInContext(extract('function versionProgressParts','function buildVersionsCard'),steps);
  const phase=steps.versionProgressParts({running:true,phase:'luci',started:3000});
  if(phase.phase!=='Сверяю LuCI на GitHub'||phase.elapsed!=='1 мин 2 с')throw Error('clock must not be part of the phase text');
  if(steps.versionProgressParts({running:false}).elapsed)throw Error('finished check must not show a progress clock');
  const paint=extract('function repaintVersionsCard','function renderOverviewLoading');
  if(!paint.includes("['.dm-version-phase','.dm-version-clock']")||/\[data-dm-version-rows\].*dm-versions-scan/.test(paint))
    throw Error('version progress and scan strip should survive readbacks');
  const get=(phase,step,enabled=true)=>steps.versionStepProgress({running:true,phase},step,enabled);
  if(get('native','manager').label!=='Ожидает проверки')throw Error('manager must be shown as queued');
  if(get('manager','manager').busy!==true)throw Error('manager must be shown as active');
  if(get('catalog','catalog').busy!==true)throw Error('DNS catalog must be shown as active');
  if(!get('engine','manager').label.startsWith('Этап завершён')||!get('engine','catalog').label.startsWith('Этап завершён'))throw Error('fast stages must remain visible as completed');
  if(get('engine','native',false)!==null||steps.versionStepProgress({running:false},'catalog',true)!==null)throw Error('optional and finished stages must use their real result');
  const card=extract('function buildVersionsCard','function repaintVersionsCard');
  const order=['native','luci','manager','catalog','engine'].map(id=>card.indexOf("step('"+id+"'"));
  if(order.some((pos,i)=>pos<0||(i>0&&pos<=order[i-1])))throw Error('display order differs from the worker');
}

{
  const vm=require('vm'),card={E:(tag,attrs,children)=>({tag,attrs,children}),card:(title,body)=>({title,body})};
  vm.createContext(card);
  vm.runInContext(extract('function dnsPortCard','function renderNetwork'),card);
  const a=card.dnsPortCard({dns53_listeners:[{program:'dnsmasq',protocol:'TCP'},{program:'dnsmasq',protocol:'UDP'},{program:'dnsmasq',protocol:'TCP'}],dns53_redirects:[{owner:'Dawnline',scope:'dawn0',target:':5354'},{owner:'Dawnline',scope:'dawn0',target:'192.168.1.1:53'},{owner:'Dawnline',scope:'dawn0',target:':5354'}]});
  const columns=a.body[0].children;
  if(columns[0].children.length!==2||columns[0].children[1].children[1].children.length!==2||columns[1].children.length!==2||columns[1].children[1].children[2].children.length!==3)throw Error('port 53 must group listeners and routes without losing destinations');
  if(!JSON.stringify(a).includes('Локальный порт 5354')||!JSON.stringify(a).includes('не фактический путь запросов'))throw Error('port 53 must explain its evidence');
  if(!JSON.stringify(card.dnsPortCard({dns53_listeners:[]})).includes('Не удалось прочитать правила nftables'))throw Error('missing diagnostics must not be reported as empty rules');
}

{
  const vm=require('vm'),state={category:'all',catalogCountry:'all',offset:30,catalogOpenGroups:{old:true}},calls=[];
  const ctx={state,E:(tag,attrs,children)=>({tag,attrs,children}),catalogFilterCheckActive:()=>false,clearCatalogCheckResult:()=>calls.push('clear'),loadCatalog:()=>calls.push('load')};
  vm.createContext(ctx);
  vm.runInContext(extract('function catalogCountryControls','function loadCatalog'),ctx);
  const c=ctx.catalogCountryControls({}, {regions:['all','us','de','de','ru','any']}).children[1];
  if(c.tag!=='select'||c.children.length!==4||c.children[0].attrs.value!=='all')throw Error('countries must be compact, deduplicated and retain all countries');
  c.attrs.change({target:{value:'de'}});
  if(state.catalogCountry!=='de'||state.offset!==0||Object.keys(state.catalogOpenGroups).length||calls.join(',')!=='clear,load')throw Error('country change failed to reload the first page');
  state.catalogLoading=true;
  const next=ctx.catalogCountryControls({}, {regions:['us']}).children[1];
  if(!next.attrs.disabled||!next.children.some(o=>o.attrs.value==='de'&&o.attrs.selected))throw Error('country filter lost its selected value while refreshing');
  next.attrs.change({target:{value:'us'}});
  if(state.catalogCountry!=='de')throw Error('country changed during loading');
}

{
  const vm=require('vm');
  const context={E:(tag,attrs,children)=>({tag,attrs,children})};
  vm.createContext(context);
  vm.runInContext(extract('function sectionLoadTrack(){','function renderOverviewLoading(root){'),context);
  const routes=['doh','slots','devices','network','time','catalog','log'];
  const labels=routes.map(context.sectionLoadingLabel);
  if(new Set(labels).size!==routes.length||!labels.every(s=>s.startsWith('Загружаем ')&&s!=='Загружаем данные…'))throw Error('cold navigation must name the section being loaded');
  const track=context.sectionLoadTrack();
  if(track.attrs['aria-hidden']!=='true'||track.children.length!==1)throw Error('loading motion is decorative and must be a single line');
}

const cold=extract('function scheduleBackgroundStatus(root,initial){','function paintVersionCheckOnDashboard');
if(!primer.includes('sectionLoadTrack()')||!primer.includes('Запрашиваю состояние роутера.')||!overview.includes('dm-startup-ready'))throw Error('dashboard cold start must show loading without faking traffic');
if(!cold.includes('},2800)')||!cold.includes('},14000)')||!cold.includes('data-dm-startup-error')||!cold.includes("'Повторить'"))throw Error('cold startup must exit loading with a retry');
if(cold.includes('callLog('))throw Error('initial dashboard status must not compete with the log RPC');

{
  let now=0,tick,resume,reads=0,logs=0;
  const c={document:{hidden:false,addEventListener:(k,fn)=>{resume=fn;}},Date:{now:()=>now},
    stopAutoStatus:()=>{},rootAlive:()=>true,currentRoute:()=>'dashboard',tickLocalUptime:()=>{},
    pollSystem:()=>reads++,pollDnsFlow:()=>logs++,pollConnectivity:()=>{},setInterval:fn=>{tick=fn;}};
  vm.createContext(c);vm.runInContext(extract('function startAutoStatus(root){','function startPageBackgroundTasks('),c);
  c.startAutoStatus({});now=100;resume();resume();tick();
  if(reads!==1||logs!==1)throw Error('visibility events caused a burst');
  c.document.hidden=true;now=8000;tick();resume();
  if(reads!==1||logs!==1)throw Error('hidden dashboard polled');
  c.document.hidden=false;resume();tick();
  if(reads!==2||logs!==2)throw Error('visible dashboard failed to resume just once');
}
