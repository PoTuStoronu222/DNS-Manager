'use strict';
const fs=require('node:fs'),vm=require('node:vm'),assert=require('node:assert/strict');
const script=fs.readFileSync('dns-manager-luci.sh','utf8');
const src=script.split("<<'EOF_COMMON'\n")[1].split('\nEOF_COMMON\n')[0];
function part(a,b){const i=src.indexOf(a),j=src.indexOf(b,i);assert(i>=0&&j>i,a);return src.slice(i,j);}
const engineFn=part('function dnsEnginePresentation(st){','function renderOverviewLoading(root){');
const choiceFn=part('  function engineChoice(id,title,description){',"  e.appendChild(card('DNS-движок'");
const engines=['https-dns-proxy','dnscrypt-proxy2','dnsproxy'];
const profiles=['bypass','clean','security','privacy','adblock','family'];
const E=(tag,attrs,text)=>({tag,attrs,text}), badge=(kind,label)=>({kind,label}), card=(title,children)=>({title,children});
const stateOf=(engine,profile,running)=>engine==='https-dns-proxy'?{engine_installed:1,doh:running==null?undefined:running?'yes':'no',selection_category:profile,profile_mode:'profile'}:engine==='dnscrypt-proxy2'?{dnscrypt_engine:engine,dnscrypt_profile:profile,dnscrypt_running:running==null?undefined:Number(running),engine_installed:0}:{dnscrypt_engine:engine,dnsproxy_profile:profile,dnsproxy_running:running==null?undefined:Number(running),dnsproxy_available:1,engine_installed:0};
const helper=vm.createContext({});vm.runInContext(engineFn,helper);
let counter=0;
function choice(st,stale=false,busy=false){
 const v=helper.dnsEnginePresentation(st),calls=[],root={},state={busy,jobRunning:false,dpOpen:false};
 const c=vm.createContext({engine:v.id,state,st,root,E,badge,switchEngine:(id,r)=>calls.push([id,r]),renderDoH:()=>{}});
 vm.runInContext(choiceFn,c);
 const view={running:v.running,status:v.status,stale,httpsInstalled:st.engine_installed,dnscryptInstalled:st.dnscrypt_installed,dnsproxyAvailable:st.dnsproxy_available};
 return {v,state,calls,cards:engines.map(id=>c.engineChoice(id,id,'description',view))};
}
for(const engine of engines)for(const profile of profiles)for(const running of [true,false,null]){
 const st=stateOf(engine,profile,running), result=choice(st);
 assert.equal(result.v.id,engine);
 assert.equal(result.v.status,running===null?'unknown':running?'running':'stopped');
 assert.equal(result.v.running,running);
 const selected=result.cards[engines.indexOf(engine)];
 assert.equal(selected.attrs['aria-pressed'],'true');
 assert.equal(selected.attrs.disabled,true);
 const marker=selected.text[0].text[1];
 assert.equal(marker.kind,running===true?'dm-ok':'dm-muted');
 assert.equal(marker.label,running===true?'выбран · запущен':running===false?'выбран · не запущен':'выбран');
 assert.equal(choice(st,true).cards[engines.indexOf(engine)].text[0].text[1].kind,'dm-muted');
 counter++;
}
const explicitMissing=choice({dnscrypt_engine:'https-dns-proxy',engine_installed:0,doh:'no'});
assert.equal(explicitMissing.v.id,'https-dns-proxy');assert.equal(explicitMissing.v.status,'stopped');
assert.equal(explicitMissing.cards[0].attrs['aria-pressed'],'true');
for(const malformed of [true,false,'','2',2,-1,'bad',[],{},null,undefined]){
 const bad=choice({engine_installed:malformed});
 assert.equal(bad.v.id,'unknown');assert.equal(bad.v.status,'unknown');assert(bad.cards.every(x=>x.attrs.disabled));
 bad.cards.forEach(x=>x.attrs.click());assert.equal(bad.calls.length,0);
}
assert.equal(choice({dnscrypt_engine:'unexpected',engine_installed:1,doh:'yes'}).v.status,'unknown');
for(const engine of engines)for(const malformed of [true,false,'',2,'2','bad',[],{},null,undefined]){
 const st=stateOf(engine,'clean',true);
 if(engine==='https-dns-proxy')st.doh=malformed;else if(engine==='dnsproxy')st.dnsproxy_running=malformed;else st.dnscrypt_running=malformed;
 const bad=choice(st);
 assert.equal(bad.v.id,engine);assert.equal(bad.v.running,null);assert.equal(bad.v.status,'unknown');
 assert(bad.cards.every(x=>x.attrs.disabled));assert.equal(bad.cards[engines.indexOf(engine)].text[0].text[1].kind,'dm-muted');
 bad.cards.forEach(x=>x.attrs.click());assert.equal(bad.calls.length,0);
}
assert.equal(helper.dnsEnginePresentation({engine_installed:'1',doh:'yes'}).status,'running');
assert.equal(helper.dnsEnginePresentation({engine_installed:'0'}).id,'none');
const absent=choice({engine_installed:0,dnscrypt_installed:0,dnsproxy_available:0});
assert.equal(absent.v.status,'none');
assert.equal(absent.v.headline,'Движок не выбран');
assert.deepEqual(absent.cards.map(x=>x.text[0].text[1].text),['Установить','Установить','Установить']);
assert(absent.cards.every(x=>x.attrs['aria-pressed']==='false'));
for(const installed of [1,'1',undefined,null,'bad',false,'']){
 const v=choice({engine_installed:0,dnscrypt_installed:installed,dnsproxy_available:0});
 assert.equal(v.cards[1].text[0].text[1].text,'Выбрать');
}
absent.cards[2].attrs.click();assert.equal(absent.state.dpOpen,true);assert.equal(absent.calls.length,0);
absent.cards[0].attrs.click();assert.equal(absent.calls[0][0],'https-dns-proxy');
const unknown=choice({});
assert.equal(unknown.v.status,'unknown');assert(unknown.cards.every(x=>x.attrs.disabled));
unknown.cards.forEach(x=>x.attrs.click());assert.equal(unknown.calls.length,0);
assert(choice({engine_installed:0,dnsproxy_available:0},false,true).cards.every(x=>x.attrs.disabled));
assert.match(src,/\.dm-wrap \.dm-profile-seg>\.dm-profile-tile\{[^}]*height:auto;min-height:62px;[^}]*word-break:normal;overflow-wrap:anywhere\}/);
assert.match(src,/\.dm-design-status-icon\{[^}]*background:rgba\(127,139,150,\.13\)/);
assert.match(src,/\.dm-design-status-icon\.dm-dns-live\{background:rgba\(44,165,100,\.13\)/);
assert(src.includes('var engineLive=engineView.status===\'running\'&&!staleEngine'));
const renderCode=part('function renderDoH(root,st){','function renderSlots(');
function renderChoices(st,state){
 const panel={children:[],appendChild(v){this.children.push(v);}};
 const ctx=vm.createContext({state,E,card,badge,btn:()=>({}),resumeEngine:()=>{},advancedUpstreamPanel:()=>({title:'preview'}),window:{dmState:st}});
 vm.runInContext(engineFn+renderCode,ctx);
 ctx.renderDoH({querySelector:id=>id==='#dm-doh'?panel:null},st);
 return JSON.stringify(panel.children);
}
assert.doesNotMatch(renderChoices({engine_installed:0,dnsproxy_available:0},{busy:false,jobRunning:false,engineNotice:'Движок выбран для настройки.',engineNoticeType:'setup'}),/Движок выбран для настройки|Выбор движка пока не подтверждён/);
assert.match(renderChoices({},{busy:false,jobRunning:false}),/дождитесь получения состояния/);
assert.match(renderChoices({engine_installed:0,dnsproxy_available:0},{busy:false,jobRunning:false,engineNotice:'Не удалось запустить',engineNoticeType:'error'}),/Не удалось запустить/);
const devicesCode=part('function renderDeviceDns(root,st){','function watchdogSlotResult(');
for(const st of [{engine_installed:0},{},{dnscrypt_engine:'dnscrypt-proxy2',dnscrypt_running:1}]){
 const panel={children:[],appendChild(v){this.children.push(v);}};
 const ctx=vm.createContext({state:{},window:{dmLanDevices:{ok:true,devices:[{mac:'02:00:00:00:00:01'}]}},E,card,btn:(label)=>({label}),searchableLanRows:(_d,r)=>r,deviceListHead:(_d,label)=>({label})});
 vm.runInContext(engineFn+devicesCode,ctx);
 ctx.renderDeviceDns({querySelector:()=>panel},st);
 assert.equal(panel.children[0].title,'Устройства LAN');
 const text=JSON.stringify(panel.children);
 assert(!text.includes('Сохранить привязку'));
 assert(text.includes(st.dnscrypt_engine?'Общий DNS':'Без индивидуальной привязки'));
}
const wdCode=part('function watchdogCard(root,st){','function renderTestAgeCommon(');
for(const [st,disabled] of [[{engine_installed:0,watchdog:0},true],[{engine_installed:0,watchdog:1},false],[{watchdog:1},true]]){
 let captured;
 const ctx=vm.createContext({state:{},E,yes:v=>Number(v)===1,settingToggle:(...args)=>{captured=args;return {toggle:true};}});
 vm.runInContext(engineFn+wdCode,ctx);
 const result=ctx.watchdogCard({},st);
 assert.equal(captured[4],'watchdog');assert.equal(captured[5],disabled);
 assert.equal(captured[8],'dm-muted');
 assert.equal(captured[3],Number(st.watchdog)===1);
 assert(!result.text.some(x=>x&&x.title==='Автозамена DNS'));
}
// These are actual renderer excerpts: the Network panel is common to all engines;
// an ordinary DNS read is not proof of routing through a separate per-device slot.
const localCopy='Имена устройств в зоне .lan обслуживает dnsmasq роутера. Они доступны, когда DNS-запрос проходит через него; отдельный DNS или внешний резолвер может их не знать.';
const noneCopy='DNS-движок не выбран. Периодический контроль предназначен для настроенного защищённого DNS, а не для обычного DNS роутера.';
const cryptRegionalCopy='Сначала примените DNS-профиль или общий набор DNSCrypt.';
const hdpRegionalCopy='Сначала примените DNS-профиль или заполните хотя бы один общий слот.';
const localCode=part('function localDnsNamesPanel(){','function renderNetwork(root,st){');
const networkStart=part("  var e=root.querySelector('#dm-network');if(!e)return;","  var pathSignature=JSON.stringify([st.dns53_listeners,st.dns53_redirects]);");
let localCases=0;
function node(tag,attrs,text){
 return {tag,attrs,text,children:[],appendChild(v){this.children.push(v);}};
}
for(const context of ['https-dns-proxy','dnscrypt-proxy2','dnsproxy','none','unknown']){
 const cases=engines.includes(context)?profiles:['none'];
 for(const profile of cases){
  const st=engines.includes(context)?stateOf(context,profile,true):context==='none'?{engine_installed:0}:{};
  const panel=node('root',{},null);
  const c=vm.createContext({state:{},E:node,card,btn:(label)=>({label}),root:{querySelector:()=>panel},st,domainDiagnosticCard:()=>({}),watchdogCard:()=>({}),cacheCard:()=>({}),yes:v=>Number(v)===1,settingToggle:()=>({})});
  vm.runInContext(localCode+'function renderNetworkPartial(root,st){'+networkStart+'}',c);
  c.renderNetworkPartial(c.root,st);
  const text=JSON.stringify(panel.children);
  assert(text.includes(localCopy),context+' '+profile);
  assert(!text.includes('на обоих движках'),context+' legacy');
  assert.equal(panel.children.filter(x=>x.tag==='details').length,1);
  // A fresh render in a live state reuses the same panel; the neutral wording must remain.
  const prev=c.state.localDnsNamesPanel;
  c.renderNetworkPartial(c.root,st);
  assert.equal(c.state.localDnsNamesPanel,prev);
  localCases++;
 }
}
for(const st of [{engine_installed:0,watchdog:0},{engine_installed:0,watchdog:1}]){
 const c=vm.createContext({state:{},E,yes:v=>Number(v)===1,settingToggle:()=>({})});
 vm.runInContext(engineFn+wdCode,c);
 const text=JSON.stringify(c.watchdogCard({},st));
 assert(text.includes(noneCopy));
 assert(!text.includes('HTTPS DNS Proxy не выбран'));
}
const regionalCode=part('  var regionalSlot=(st.slots||[])','  var pj=String(st.profile_job_status');
let regionalCases=0;
for(const engine of ['https-dns-proxy','dnscrypt-proxy2'])for(const profile of profiles)for(const ready of [true,false]){
 const crypt=engine==='dnscrypt-proxy2',st=stateOf(engine,profile,ready);
 st.slots=!crypt&&ready?[{slot:'1',id:'example'}]:[];
 const c=vm.createContext({state:{},st,crypt,E:node,badge,btn:()=>({}),foldSection:()=>({})});
 vm.runInContext(regionalCode,c);
 const text=JSON.stringify(c.regionalContent);
 assert.equal(text.includes(crypt?cryptRegionalCopy:hdpRegionalCopy),!ready,engine+' '+profile);
 assert(!text.includes(crypt?hdpRegionalCopy:cryptRegionalCopy),engine+' opposite hint');
 regionalCases++;
}
console.log('PASS: '+localCases+' Local DNS panel contexts, 2 neutral absent watchdog states, '+regionalCases+' regional profile contexts; no unsupported promise or DNSCrypt slot hint.');
console.log('PASS: 3 engines x 6 profiles x 3 runtime states = '+counter+' status/card cases; stale/absent/loading/error, install action, LAN read-only, watchdog opt-out and neutral CSS; explicit selected-uninstalled, malformed package/running stay unknown and engine choices are inert.');
