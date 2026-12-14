'use strict';
const fs = require('fs'), vm = require('vm'), assert = require('node:assert/strict');
const src = fs.readFileSync(process.argv[2], 'utf8');
assert.doesNotMatch(src,/dm-flow-observations|dm-flow-sources|Две независимые записи/);
assert.match(src, /@keyframes dm-path-x\{0%\{transform:translateX/);
assert.match(src, /@keyframes dm-path-y\{0%\{transform:translateY/);
assert.match(src, /queue=fresh\.slice\(0,3\)\.reverse\(\)/);
let refreshes=0, reads = 0, hidden = false, route = 'dashboard', result, waiter;
const scope = {
  scheduleBackgroundStatus:()=>{refreshes++;},
  E: (tag, attrs, children) => {
    // Native LuCI turns array members that are not Nodes into text, including null.
    if (attrs && attrs.class==='dm-dns-flow') assert.ok(children.every(v=>v!=null),'map passes null to LuCI; it becomes visible text');
    return Object.assign(node(attrs||{}),{tag,children:Array.isArray(children)?children.slice():[children]});
  },
  state:{}, L: {url: path => path}, yes: v => v === 1,
  window:{matchMedia:q => ({matches:!q.includes('reduce)')}),requestAnimationFrame:cb=>cb()},
  rootAlive: () => true, document: {get hidden(){ return hidden; }},
  currentRoute: () => route, stripAnsi: String,
  callLog: (...args) => {
    assert.deepEqual(args,[48,'','flow']);
    reads++;
    return waiter || Promise.resolve(result);
  }
};
vm.createContext(scope);
vm.runInContext(src.slice(src.indexOf('function flowLocalAddress('),src.indexOf('function renderOverview(')),scope);
{
  scope.URL=URL;scope.state={};
  const phone={mac:'aa:bb:cc:dd:ee:01',name:'Phone',observed_ips:['192.0.2.41','2001:db8:0:0::1','fe80::100']};
  const pc={mac:'aa:bb:cc:dd:ee:02',name:'Laptop',observed_ips:['192.0.2.42']};
  const stale={mac:'aa:bb:cc:dd:ee:03',name:'Offline',ip:'192.0.2.43',observed_ips:[]};
  const prior=Object.create(null),changed=Object.create(null);
  const x=scope.clientHintsIndex({ok:true,devices:[phone,pc,stale]},prior,changed);
  assert.equal(x['192.0.2.41'],'Phone');assert.equal(x['192.0.2.42'],'Laptop');assert.equal(x['2001:db8::1'],'Phone');
  assert.equal(x['192.0.2.43'],undefined);assert.equal(x['fe80::100'],undefined);
  scope.state.localClientHints={at:Date.now(),names:x};
  assert.equal(scope.currentClientName('2001:0db8:0:0:0:0:0:1'),'Phone');
  const reassigned={...pc,observed_ips:['192.0.2.41','192.0.2.42']};
  const next=scope.clientHintsIndex({ok:true,devices:[reassigned]},prior,changed);
  assert.equal(next['192.0.2.41'],undefined);assert.equal(next['192.0.2.42'],'Laptop');
  assert.equal(scope.clientHintsIndex({ok:true,devices:[phone,reassigned]},Object.create(null),Object.create(null))['192.0.2.41'],undefined);
  scope.state.localClientHints.at-=50000;
  assert.equal(scope.currentClientName('192.0.2.41'),'');
}
const log = (stamp, name, server, status='PASS', source='127.0.0.1') =>
  `[2026-12-10 12:28:${stamp}]\t${source}\t"${name}"\tAAAA\t${status}\t8ms\t"${server}"`;
const line1 = log('01','one.test','quad9');
const line2 = log('02','two.test','cloudflare');
assert.equal(scope.flowLogEvent('dnscrypt',line1).edges,'23');
const roundTrip=log('03','cache.test','-')+'\tcached:1';
assert.equal(scope.flowLogEvent('dnscrypt',roundTrip).edges,'2k');
assert.equal(scope.flowRoute(scope.flowLogEvent('dnscrypt',roundTrip),{}).proxyNote,'Ответ из своего кэша');
assert.match(scope.flowRoute(scope.flowLogEvent('dnscrypt',roundTrip),{}).note,/из кэша DNSCrypt/);
assert.equal(scope.flowResultTone(scope.flowLogEvent('dnscrypt',roundTrip)),'dnscrypt-cache');
assert.equal(scope.flowResultTone(scope.flowLogEvent('dnscrypt',line1)),'external');
assert.equal(scope.flowResultTone(scope.flowLogEvent('dnscrypt',log('01','unknown.test','-'))),null);
assert.equal(scope.flowResultTone({cached:true}),'router-cache');

assert.equal(scope.flowLogEvent('dnscrypt',log('01','fast.test','quad9')+'\tcached:0').edges,'23');
assert.equal(scope.flowLogEvent('dnscrypt',log('01','cache.test','-')).server,'');
assert.equal(scope.flowLogEvent('dnscrypt',log('01','cache.test','-')).edges,'2');
assert.equal(scope.flowLogEvent('dnscrypt',log('01','blocked.test','quad9','CLOAK')).server,'');
assert.equal(scope.flowLogEvent('dnscrypt',log('01','direct.test','quad9','PASS','192.0.2.2')).edges,'3');
assert.equal(scope.flowLogEvent('dnscrypt',line1.split('\t').slice(0,5).join('\t')).edges,'2');
assert.equal(scope.flowLogEvent('dnscrypt','broken row'),null);
assert.equal(scope.flowLogEvent('dnsmasq','Thu user.info dnsmasq[32]: query[A] dom.test from 192.0.2.1').edges,'1');
assert.equal(scope.flowLogEvent('dnsmasq','dnsmasq[32]: 5 192.0.2.1/4262 query[AAAA] dom.test from 192.0.2.1').edges,'1');
for (const addr of ['::1','127.0.0.1','::ffff:127.0.0.1']) {
  assert.equal(scope.flowLogEvent('dnsmasq',`dnsmasq[32]: 201 ${addr}/37047 query[AAAA] ya.ru from ${addr}`),null);
}
assert.equal(scope.flowLogEvent('dnsmasq','dnsmasq[32]: forwarded dom.test to 127.0.0.1#5053'),null);
// dnsmasq's --log-queries=proto places the transport before the serial.
const protoRows=[
  'dnsmasq[32]: TCP 5 192.0.2.1/4262 query[A] proto.test from 192.0.2.1',
  'dnsmasq[32]: UDP 5 192.0.2.1/4262 forwarded proto.test to 192.0.2.99',
  'dnsmasq[32]: TCP 5 192.0.2.1/4262 forwarded proto.test to 127.0.0.1#5053',
  'dnsmasq[32]: UDP 5 192.0.2.1/4262 reply proto.test is 192.0.2.98',
  'dnsmasq[32]: TCP 5 192.0.2.1/4262 reply proto.test is 192.0.2.7',
  'dnsmasq[32]: UDP 6 2001:db8::23/4262 query[AAAA] other.test from 2001:db8::23'
];
const parsedProto=scope.flowLogEvents('dnsmasq',protoRows.join('\n'));
assert.equal(parsedProto.length,2);
assert.equal(parsedProto.find(e=>e.name==='other.test').client,'2001:db8::23');
const protoResult=parsedProto.find(e=>e.name==='proto.test');
assert.equal(protoResult.client,'192.0.2.1');
assert.deepEqual(Array.from(protoResult.sent),['127.0.0.1#5053']);
assert.equal(protoResult.result,'192.0.2.7');
assert.equal(scope.buildDnsFlow({dc_query_log:0},true).attrs['data-dm-flow-enabled'],'0');
assert.equal(scope.buildDnsFlow({hdp_query_log:1},false).attrs['data-dm-flow-engine'],'dnsmasq');
const detailsOf=flow=>flow.children.find(x=>x&&x.tag==='details');
const historyShell=detailsOf(scope.buildDnsFlow({hdp_query_log:1},false));
assert.equal(historyShell.children[0].tag,'summary');
assert.equal(historyShell.attrs.open,null);
assert.equal(detailsOf(scope.buildDnsFlow({hdp_query_log:0},false)).attrs.hidden,'');
historyShell.attrs.toggle({currentTarget:{isConnected:true,open:true}});
assert.equal(detailsOf(scope.buildDnsFlow({hdp_query_log:1},false)).attrs.open,'');
historyShell.attrs.toggle({currentTarget:{isConnected:true,open:false}});
assert.equal(detailsOf(scope.buildDnsFlow({hdp_query_log:1},false)).attrs.open,null);

function node(attrs={}){
 return {attrs,children:[],isConnected:true,
 setAttribute(n,v){attrs[n]=v;},getAttribute(n){return attrs[n];},removeAttribute(n){delete attrs[n];},
 get classList(){return {remove:name=>{attrs.class=(attrs.class||'').split(' ').filter(x=>x!==name).join(' ');}};},
 get textContent(){return this.children.map(x=>typeof x==='string'?x:(x?.textContent||'')).join('');},
 set textContent(value){this.children=[String(value)];},
 get nextSibling(){return this.parent?.children[this.parent.children.indexOf(this)+1]||null;},
 set innerHTML(_){this.replaceChildren();},
 contains(){return false;},matches(){return !!this.hovered;},
 querySelector(sel){return this.children.find(x=>x?.attrs?.class?.split(' ').includes(sel.slice(1)))||null;},
 remove(){if(this.parent){const i=this.parent.children.indexOf(this);if(i>=0)this.parent.children.splice(i,1);this.parent=null;}},
 replaceChildren(...items){this.children.slice().forEach(x=>x?.remove?.());this.children=[];items.forEach(x=>this.appendChild(x));},
 insertBefore(child,ref){child.remove?.();const i=this.children.indexOf(ref);this.children.splice(i<0?this.children.length:i,0,child);child.parent=this;},
 appendChild(child){this.insertBefore(child,null);}
 };
}
const nodes = Object.fromEntries(['.dm-flow-sample','.dm-flow-grid','.dm-flow-mode','.dm-flow-result a','.dm-flow-upstream strong','.dm-flow-upstream span','.dm-flow-client strong','.dm-flow-client span','.dm-flow-router strong','.dm-flow-router span','.dm-flow-engine span','.dm-flow-history','.dm-flow-details','.dm-flow-legend-note','.dm-flow-sources','.dm-flow-source'].map(k=>[k,node()]));
const grid=nodes['.dm-flow-grid'], sample=nodes['.dm-flow-sample'];
const panel=Object.assign(node({'data-dm-flow-enabled':'1','data-dm-flow-engine':'dnscrypt'}),{querySelector:k=>nodes[k]});
const root={querySelector:s=>s==='.dm-dns-flow'||s===`.dm-dns-flow[data-dm-flow-enabled="${panel.attrs['data-dm-flow-enabled']}"]`?panel:null};
function fixture(rows){return {ok:true,flow_engine:'dnscrypt',query_status:'enabled',query_log:rows};}
async function run(){
  const activity=(forwarded,local,source='dnsmasq')=>({ok:true,dns_activity:{forwarded,local,source}});
  scope.paintDnsFlowActivity(panel,activity(35,12));
  assert.match(sample.textContent,/ждём следующего обновления/);
  assert.equal(grid.attrs['data-flow-activity'],undefined);
  scope.paintDnsFlowActivity(panel,activity(40,13));
  assert.match(sample.textContent,/пересылок 5 · локальных ответов 1/);
  assert.equal(grid.attrs['data-flow-activity'],'1');
  assert.equal(grid.attrs['data-path'],undefined,'aggregate readings do not assert packet paths');
  scope.paintDnsFlowActivity(panel,activity(40,13));
  assert.match(sample.textContent,/Новых пересылок/);
  assert.equal(grid.attrs['data-flow-activity'],undefined);
  scope.paintDnsFlowActivity(panel,activity(1,1));
  assert.match(sample.textContent,/ждём следующего обновления/);
  assert.equal(grid.attrs['data-flow-activity'],undefined,'reset is baseline only');
  panel.__dmActivity.at=0;
  scope.paintDnsFlowActivity(panel,activity(90,91));
  assert.equal(grid.attrs['data-flow-activity'],undefined,'do not replay a missed period');
  scope.paintDnsFlowActivity(panel,activity(91,92,'dnsmasq.other'));
  assert.equal(grid.attrs['data-flow-activity'],undefined,'different process is baseline only');
  scope.paintDnsFlowActivity(panel,null);
  assert.match(sample.textContent,/недоступны/);
  assert.equal(panel.__dmActivity,null);
  hidden=true;await scope.pollDnsFlow(root);
  hidden=false;route='catalog';await scope.pollDnsFlow(root);
  route='dashboard';panel.attrs['data-dm-flow-enabled']='0';await scope.pollDnsFlow(root);
  assert.equal(reads,0);
  panel.attrs['data-dm-flow-enabled']='1';
  result=fixture(line1);await scope.pollDnsFlow(root);
  assert.equal(grid.attrs['data-pulse'],undefined,'historical entries must not animate');
  assert.match(sample.textContent,/one\.test/);
  result=fixture(line1+'\n'+line2);
  const list=nodes['.dm-flow-history'];
  list.hovered=true;await scope.pollDnsFlow(root);
  assert.match(sample.textContent,/one\.test/,'history is stationary until the pointer leaves');
  assert.equal(panel.__dmFlowRows,JSON.stringify(['',line1]));
  list.hovered=false;await scope.pollDnsFlow(root);
  assert.equal(grid.attrs['data-pulse'],'23');
  assert.equal(nodes['.dm-flow-upstream strong'].textContent,'cloudflare');
  result=fixture(line2+'\n<invalid>');await scope.pollDnsFlow(root);
  assert.equal(grid.attrs['data-pulse'],undefined,'unparsed rows must not replay old events');
  result=fixture(line2+'\n'+log('03','local.test','-'));await scope.pollDnsFlow(root);
  assert.equal(grid.attrs['data-pulse'],'2');
  assert.equal(nodes['.dm-flow-upstream strong'].textContent,'Резолверы');
  let respond;
  waiter=new Promise(resolve=>{respond=resolve;});
  const pending=scope.pollDnsFlow(root);
  const started=reads;await scope.pollDnsFlow(root);assert.equal(reads,started,'overlapping polls');
  hidden=true;respond(fixture(log('04','hidden.test','quad9')));await pending;
  assert.match(sample.textContent,/local\.test/);
  waiter=null;hidden=false;panel.__dmFlowPollAt=0;
  result=fixture(line1);await scope.pollDnsFlow(root);
  assert.equal(grid.attrs['data-pulse'],undefined,'do not replay while returning from background');
  result={...fixture(line2),query_status:'disabled'};await scope.pollDnsFlow(root);
  assert.equal(panel.attrs['data-dm-flow-enabled'],'0');
  assert.match(sample.textContent,/выключен/);
  assert.equal(grid.attrs['data-pulse'],undefined);
  assert.match(nodes['.dm-flow-result a'].attrs.href,/network$/);
  assert.equal(nodes['.dm-flow-result a'].textContent,'Настроить журнал →');
  assert.equal(nodes['.dm-flow-details'].hidden,true);
  const beforeReenable=reads;
  await scope.applyDnsFlowOverview(root,{},fixture(line2));
  await scope.applyDnsFlowOverview(root,panel,{...fixture(''),flow_engine:'dnsmasq'});
  await scope.applyDnsFlowOverview(root,panel,{...fixture(''),flow_engine:'dnsmasq'});
  assert.equal(refreshes,1,'an engine switch must trigger exactly one full status request');
  assert.match(nodes['.dm-flow-mode'].textContent,/Движок изменился/);
  await scope.applyDnsFlowOverview(root,panel,{...fixture(''),query_status:'disabled'});
  assert.equal(reads,beforeReenable,'stale panel, different engine and disabled state cannot start detailed polling');
  assert.match(sample.textContent,/Счётчики DNS недоступны/);
  result=fixture(line2);
  // No aggregate metrics are needed to detect a newly active journal.
  await scope.applyDnsFlowOverview(root,panel,fixture(''));
  assert.equal(reads,beforeReenable+1,'resume detailed polling immediately when enabled');
  assert.equal(panel.attrs['data-dm-flow-enabled'],'1');
  assert.equal(nodes['.dm-flow-details'].hidden,false);
  assert.equal(nodes['.dm-flow-mode'].textContent,'Журнал включён');
  assert.match(nodes['.dm-flow-result a'].attrs.href,/log$/);
  assert.equal(grid.attrs['data-flow-activity'],undefined);
  assert.equal(grid.attrs['data-pulse'],undefined,'stored rows are not fresh traffic');
  assert.match(sample.textContent,/two\.test/);
  await scope.applyDnsFlowOverview(root,panel,{...activity(45,34),flow_engine:'dnscrypt',query_status:'disabled'});
  assert.match(sample.textContent,/two\.test/,'an outdated aggregate result must not overwrite live details');
  result={...fixture(''),flow_engine:'dnsmasq'};
  await scope.pollDnsFlow(root);await scope.pollDnsFlow(root);
  assert.equal(refreshes,2,'a fresh mismatch in live mode must also recover just once');
  panel.attrs['data-dm-flow-engine']='dnsmasq';
  const client='Thu Dec 10 09:53:47 2026 daemon.info dnsmasq[1]: 196 192.168.1.125/62276 query[A] example.org from 192.168.1.125';
  const probe='Thu Dec 10 09:53:51 2026 daemon.info dnsmasq[1]: 198 127.0.0.1/37047 query[A] ya.ru from 127.0.0.1';
  result={...fixture(probe),flow_engine:'dnsmasq'};
  await scope.pollDnsFlow(root);
  assert.match(sample.textContent,/пока нет записей/);
  result.query_log=client+'\n'+probe;
  await scope.pollDnsFlow(root);
  assert.match(sample.textContent,/example\.org/);
  assert.equal(grid.attrs['data-pulse'],'1','new LAN request still pulses after newer local probes');
  const visibleSample=sample.textContent;
  const visibleRecord=panel.__dmDisplayedEvent;
  panel.__dmFlowPollAt=0; // prolonged gap must not erase the last confirmed row.
  waiter=Promise.reject(new Error('XHR request aborted by browser'));
  await scope.pollDnsFlow(root);
  assert.equal(sample.textContent,visibleSample);
  assert.equal(panel.__dmDisplayedEvent,visibleRecord);
  assert.equal(nodes['.dm-flow-mode'].textContent,'Журнал · данные не обновились');
  waiter=null;await scope.pollDnsFlow(root);
  assert.equal(nodes['.dm-flow-mode'].textContent,'Журнал включён');
  assert.equal(panel.__dmDisplayedEvent,visibleRecord,'same payload recovers without clearing client');
  scope.paintDnsFlow(panel,{...fixture(''),flow_engine:'dnscrypt'});
  assert.equal(panel.__dmDisplayedEvent,null,'wrong engine never presents previous data as current');
  await scope.pollDnsFlow(root);
  assert.match(sample.textContent,/example\.org/,'identical valid data must repopulate after incompatible response');
  const tail='dnsmasq[1]: 196 192.168.1.125/62276 ';
  const hop=tail+'forwarded example.org to 127.0.0.1#5053';
  const direct=tail+'forwarded example.org to 1.1.1.1';
  const reply=tail+'reply example.org is 93.184.216.34';
  const unrelated='dnsmasq[2]: 196 192.168.1.125/62276 forwarded example.org to 127.0.0.1#5056';
  const differentName=tail+'forwarded other.org to 127.0.0.1#5058';
  const differentPort='dnsmasq[1]: 196 192.168.1.125/62275 cached example.org is 93.184.216.34';
  const ports=scope.flowDestinations({doh_instances:[{port:'5053',name:'Cloudflare'}]});
  const routed=scope.flowLogEvents('dnsmasq',[client,unrelated,differentName,differentPort,hop,direct,reply].join('\n'))[0];
  assert.equal(routed.time,'09:53:47');
  assert.equal(routed.client,'192.168.1.125');
  assert.deepEqual(Array.from(routed.sent),['127.0.0.1#5053','1.1.1.1']);
  assert.equal(routed.cached,undefined);
  assert.match(scope.flowRoute(routed,ports).note,/ответ: 93\.184\.216\.34/);
  assert.equal(scope.flowRoute(routed,ports).edges,'12d');
  assert.equal(scope.flowRoute(routed,ports).destination,'Cloudflare +1');
  const cached=scope.flowLogEvents('dnsmasq',client+'\n'+tail+'cached example.org is NXDOMAIN')[0];
  const alias=tail+'reply example.org is <CNAME>';
  const cname=scope.flowLogEvents('dnsmasq',[client,hop,alias].join('\n'))[0];
  assert.match(scope.flowRoute(cname,ports).note,/DNS-алиас \(CNAME\)/);
  assert.equal(scope.flowRoute(cname,ports).raw,'CNAME');
  assert.equal(scope.flowTypeLabel('HTTPS'),'Параметры подключения');
  assert.equal(scope.flowTypeLabel('AAAA'),'IPv6-адрес');
  assert.equal(scope.flowTypeLabel('TYPE999'),'Другой тип записи');
  assert.equal(scope.flowLogEvents('dnsmasq',[client,hop,reply,alias].join('\n'))[0].result,'93.184.216.34');
  assert.equal(scope.flowLogEvents('dnsmasq',[client,hop,alias,reply].join('\n'))[0].result,'93.184.216.34');
  scope.renderDnsFlowHistory(panel,[cname],cname);
  const history=nodes['.dm-flow-history'].children;
  const kept=history[1];
  scope.renderDnsFlowHistory(panel,[cname,cname],cname,true);
  assert.equal(history[1],kept,'first occurrence survives a poll');
  assert.equal(history.length,2,'identical adjacent events share a row');
  assert.match(history[1].children[1].textContent,/×2/);
  const target=tail+'reply example.cdn.net is 93.184.216.55';
  const cnameAnswer=scope.flowLogEvents('dnsmasq',[client,hop,alias,target].join('\n'))[0];
  assert.equal(cnameAnswer.result,'93.184.216.55');
  assert.match(scope.flowRoute(cnameAnswer,ports).note,/93\.184\.216\.55 через CNAME/);
  assert.notEqual(scope.flowLogEvents('dnsmasq',[client,hop,target].join('\n'))[0].result,'93.184.216.55');
  const unrelatedTarget=target.replace(/\/\d+ reply /,'/1 reply ');
  assert.equal(scope.flowLogEvents('dnsmasq',[client,hop,alias,unrelatedTarget].join('\n'))[0].result,'<CNAME>');
  assert.deepEqual(Array.from(history[1].children.at(-1).children),[scope.flowRoute(cname,{}).note]);
  assert.equal(history[1].children.at(-1).attrs.title,'Код ответа: CNAME');
  assert.equal(history[1].children[2].attrs.title,'Тип записи: A');
  assert.equal(history[1].children[2].children[0],'IPv4-адрес');
  assert.equal(scope.flowRoute(cached,ports).edges,'1c');
  assert.equal(scope.flowRoute(cached,ports).note,'Ответ из кэша dnsmasq · имя не найдено');
  const local=scope.flowLogEvents('dnsmasq',client+'\n'+tail+'config example.org is 192.168.1.1')[0];
  assert.equal(scope.flowRoute(local,ports).note,'Локально на роутере · ответ: 192.168.1.1');
  const missing=scope.flowLogEvents('dnsmasq',client+'\n'+tail+'config example.org is NXDOMAIN')[0];
  assert.equal(scope.flowRoute(missing,ports).note,'Локально на роутере · имя не найдено');
  assert.match(scope.flowRoute({...missing,result:'NODATA-IPv6'},ports).note,/нет записи этого типа/);
  assert.match(scope.flowRoute({...missing,result:'SERVFAIL'},ports).note,/ошибка DNS/);

  const older=scope.flowLogEvents('dnsmasq','dnsmasq[1]: query[A] example.org from 192.168.1.125\n'+hop)[0];
  assert.equal(scope.flowRoute(older,ports).edges,'1');
  assert.equal(scope.flowRoute({...routed,sent:['127.0.0.1']},ports).edges,'1d','do not infer a local port from the address');
  panel.__dmFlowPorts=ports;
  result.query_log=client+'\n'+hop;
  await scope.pollDnsFlow(root);
  assert.equal(grid.attrs['data-pulse'],'12','new route info for the most recent request animates');
  assert.match(sample.textContent,/Cloudflare/);
  assert.equal(nodes['.dm-flow-engine span'].textContent,'127.0.0.1:5053');
  assert.equal(nodes['.dm-flow-upstream strong'].textContent,'Cloudflare');
  assert.equal(grid.attrs['data-configured'],'1');
  assert.equal(grid.attrs['data-path'],'12');
  assert.equal(grid.attrs['data-configured-pulse'],'1','animate the configured segment separately');
  assert.equal(grid.attrs['data-pulse'],'12','configured destination is not a confirmed hop');
  scope.showDnsFlowEvent(panel,routed,false);
  assert.equal(grid.attrs['data-configured-pulse'],undefined,'historical selection stays static');
  const dnsmasqResponse={...fixture(client+'\n'+hop),flow_engine:'dnsmasq'};
  result={...dnsmasqResponse,query_status:'disabled'};
  await scope.pollDnsFlow(root);
  assert.equal(panel.attrs['data-dm-flow-enabled'],'0');
  await scope.applyDnsFlowOverview(root,panel,{...activity(7,11),flow_engine:'dnsmasq',query_status:'disabled'});
  assert.match(sample.textContent,/ждём следующего обновления/);
  assert.equal(panel.__dmActivity.forwarded,7);
  result=dnsmasqResponse;
  await scope.applyDnsFlowOverview(root,panel,{ok:true,flow_engine:'dnsmasq',query_status:'enabled'});
  assert.equal(panel.attrs['data-dm-flow-enabled'],'1');
  assert.equal(panel.__dmActivity,null);
  assert.equal(grid.attrs['data-configured-pulse'],undefined);
  assert.match(sample.textContent,/Cloudflare/);

  // One map and one list, without inferring a match even at the same second.
  panel.attrs['data-dm-flow-engine']='dnscrypt';
  const recentLAN=client.replace('09:53:47','12:28:48').replace('query[A]','query[AAAA]');
  const cache=tail+'cached example.org is 2001:db8::7';
  const sources={...fixture(log('48','example.org','quad9')),dnscrypt_log_enabled:1,dnsmasq_log_enabled:1,
    dnsmasq_log:recentLAN+'\n'+cache,dnscrypt_listen_port:'5053'};
  scope.paintDnsFlow(panel,{...sources,dnsmasq_log:''});
  assert.equal(panel.__dmDisplayedEvent.origin,'dnscrypt','no blank map when there are resolver records only');
  assert.match(sample.textContent,/quad9/);
  assert.equal(grid.attrs['data-pulse'],undefined);
  scope.paintDnsFlow(panel,sources);
  assert.equal(grid.attrs['data-path'],'1c');
  assert.match(sample.textContent,/кэша dnsmasq/);
  assert.doesNotMatch(sample.textContent,/quad9/);
  const newerResolver=log('49','later.test','cloudflare');
  const laterSnapshot={...sources,query_log:sources.query_log+'\n'+newerResolver};
  scope.paintDnsFlow(panel,laterSnapshot);
  assert.match(sample.textContent,/Последний запрос от устройства: example[.]org.*12:28:48/);
  assert.equal(panel.__dmDisplayedEvent.client,'192.168.1.125');
  assert.equal(list.children.find(row=>row.__dmFlowEvent).__dmFlowEvent.name,'later.test');
  assert.equal(grid.attrs['data-pulse'],undefined,'a new resolver row does not replay the older device event');
  const sameDomain=list.children.filter(row=>row.__dmFlowEvent?.name==='example.org');
  assert.deepEqual(sameDomain.map(row=>row.__dmFlowEvent.origin),['dnsmasq','dnscrypt']);
  sameDomain[1].attrs.click({currentTarget:sameDomain[1]});
  assert.equal(grid.attrs['data-path'],'23');
  assert.match(sample.textContent,/quad9/);
  assert.equal(nodes['.dm-flow-client strong'].textContent,'Исходный клиент неизвестен');
  assert.equal(nodes['.dm-flow-router strong'].textContent,'Локальный вход');
  assert.match(nodes['.dm-flow-router span'].textContent,/^127[.]0[.]0[.]1/);
  assert.doesNotMatch(nodes['.dm-flow-client strong'].textContent,/192[.]168[.]1[.]125/);
  list.hovered=true;
  scope.paintDnsFlow(panel,{...sources,dnscrypt_log_enabled:0,dnsmasq_log:recentLAN+'\n'+hop});
  list.hovered=false;
  assert.equal(grid.attrs['data-path'],'12');
  assert.match(sample.textContent,/Переслано в DNSCrypt/);
  assert.equal(grid.attrs['data-pulse'],undefined,'changes in source settings do not replay history');
  assert.equal(list.children.filter(row=>row.__dmFlowEvent?.origin==='dnscrypt').length,0);
  assert.equal(nodes['.dm-flow-upstream strong'].textContent,'Резолверы');
  scope.paintDnsFlow(panel,{...sources,dnsmasq_log_enabled:0});
  assert.equal(grid.attrs['data-path'],'23');
  assert.equal(list.children.filter(row=>row.__dmFlowEvent?.origin==='dnsmasq').length,0);
  assert.equal(scope.flowTimeKey('Fri Dec  1 08:31:59 2026 daemon.info dnsmasq[5]:'),'2026-12-01 08:31:59');
  assert.equal(scope.flowTimeKey('[2026-12-31 23:59:59]'),'2026-12-31 23:59:59');
  scope.paintDnsFlow(panel,{...sources,query_status:'disabled'});
  assert.equal(list.children.length,0);
  assert.equal(panel.attrs['data-dm-flow-enabled'],'0');
  assert.equal(scope.flowRoute(routed,{},'5058').edges,'1d','do not assume the listener port');
  assert.equal(scope.buildDnsFlow({dc_query_log:0,hdp_query_log:1},true).attrs['data-dm-flow-enabled'],'1');
  const keys=(...values)=>values.map(key=>({key}));
  const fresh=(prev,now)=>Array.from(scope.newDnsFlowEvents(keys(...prev),keys(...now)),e=>e.key);
  assert.deepEqual(fresh(['b','a'],['d','c','b','a']),['d','c']);
  assert.deepEqual(fresh(['b','a'],['b','b','a']),['b']);
  assert.deepEqual(fresh(['x','b','a'],['y','x','b']),['y']);
  assert.deepEqual(fresh(['a','b','c'],['a','b']),[]);
  assert.deepEqual(fresh(['a'],['v','z']),['v','z']);
  const queued=new Map();
  let nextId=0;
  scope.window.setTimeout=(fn,ms)=>{assert.equal(ms,1580);queued.set(++nextId,fn);return nextId;};
  scope.window.clearTimeout=id=>queued.delete(id);
  const step=()=>{const [key,fn]=queued.entries().next().value;queued.delete(key);fn();};
  scope.setDnsFlowJournal(panel,true);
  scope.paintDnsFlow(panel,fixture(line1));
  assert.equal(queued.size,0,'opening the dashboard does not replay history');
  const batch=[line1,line2,roundTrip].join('\n');
  scope.paintDnsFlow(panel,fixture(batch));
  assert.match(sample.textContent,/Запрос в потоке: two.test/);
  const activeHistoryRow=()=>nodes['.dm-flow-history'].children.find(row=>row.attrs['aria-pressed']==='true');
  assert.equal(activeHistoryRow().__dmFlowEvent.name,'two.test');
  assert.equal(activeHistoryRow().attrs['data-flow-result'],'external');

  assert.equal(grid.attrs['data-pulse'],'23');
  assert.equal(queued.size,1);
  scope.paintDnsFlow(panel,fixture(batch));
  assert.equal(queued.size,1,'an unchanged snapshot neither replays nor interrupts a burst');
  step();
  assert.match(sample.textContent,/Последний запрос: cache.test/);
  assert.equal(grid.attrs['data-pulse'],'2k');
  assert.equal(activeHistoryRow().__dmFlowEvent.name,'cache.test');
  assert.equal(activeHistoryRow().attrs['data-flow-result'],'dnscrypt-cache');
  assert.equal(sample.attrs['data-flow-result'],'dnscrypt-cache');

  assert.equal(queued.size,0);
  scope.paintDnsFlow(panel,fixture([batch,log('42','next-a.test','resolver'),log('43','next-b.test','resolver')].join('\n')));
  assert.equal(queued.size,1);
  const burstHistory=nodes['.dm-flow-history'];
  const old=burstHistory.children.find(row=>row.__dmFlowEvent?.name==='next-a.test');
  old.attrs.click({currentTarget:old});
  assert.equal(queued.size,0,'manual selection cancels playback');
  assert.match(sample.textContent,/Выбранный запрос: next-a.test/);
  assert.equal(grid.attrs['data-dm-flow-burst'],undefined);
  scope.clearDnsFlowHistory(panel);
  const media=scope.window.matchMedia;
  scope.window.matchMedia=()=>({matches:true});
  scope.paintDnsFlow(panel,fixture(line1));
  scope.paintDnsFlow(panel,fixture(batch));
  assert.match(sample.textContent,/Последний запрос: cache.test/);
  assert.equal(queued.size,0);
  assert.equal(grid.attrs['data-pulse'],undefined);
  scope.window.matchMedia=media;
  const summary=nodes['.dm-flow-details summary']={focus(opts){
    assert.equal(opts.preventScroll,true);scope.document.activeElement=this;
  }};
  burstHistory.contains=el=>!!el&&burstHistory.children.includes(el);
  for(const engine of ['dnscrypt','dnsmasq']){
    scope.clearDnsFlowHistory(panel);
    panel.attrs['data-dm-flow-engine']=engine;
    const clientSample=ip=>{
      const q='dnsmasq[32]: UDP 5 '+ip+'/4262 query[A] follow.test from '+ip;
      return {ok:true,flow_engine:engine,query_status:'enabled',dnsmasq_log_enabled:1,dnscrypt_log_enabled:1,
        dnsmasq_log:q,query_log:engine==='dnscrypt'?line1:q};
    };
    scope.paintDnsFlow(panel,clientSample('192.0.2.41'),true);
    const row=activeHistoryRow();
    scope.document.activeElement=row;
    row.attrs.click({currentTarget:row});
    scope.paintDnsFlow(panel,clientSample('192.0.2.42'),true);
    assert.equal(panel.__dmDisplayedEvent.client,'192.0.2.41','manual reading remains stable');
    burstHistory.querySelector('.dm-flow-history-title').children[0].attrs.click();
    assert.equal(scope.document.activeElement,summary,'auto-selection must release the history focus lock');
    scope.paintDnsFlow(panel,clientSample('192.0.2.42'),true);
    assert.equal(panel.__dmDisplayedEvent.client,'192.0.2.42','auto-selection must resume live updates');
  }
  console.log('DNS flow: OK');
}
run().catch(e=>{console.error(e);process.exitCode=1;});

