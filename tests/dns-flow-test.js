'use strict';
const fs = require('fs'), vm = require('vm'), assert = require('node:assert/strict');
const src = fs.readFileSync(process.argv[2], 'utf8');
let reads = 0, hidden = false, route = 'dashboard', result, waiter;
const scope = {
  E: (tag, attrs, children) => ({tag, attrs, children}),
  state:{}, L: {url: path => path}, yes: v => v === 1,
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
const log = (stamp, name, server, status='PASS', source='127.0.0.1') =>
  `[2026-12-10 12:28:${stamp}]\t${source}\t"${name}"\tAAAA\t${status}\t8ms\t"${server}"`;
const line1 = log('01','one.test','quad9');
const line2 = log('02','two.test','cloudflare');
assert.equal(scope.flowLogEvent('dnscrypt',line1).edges,'23');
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
assert.equal(scope.buildDnsFlow({dc_query_log:0},true).attrs['data-dm-flow-enabled'],'0');
assert.equal(scope.buildDnsFlow({hdp_query_log:1},false).attrs['data-dm-flow-engine'],'dnsmasq');
const detailsOf=flow=>flow.children.find(x=>x.tag==='details');
const historyShell=detailsOf(scope.buildDnsFlow({hdp_query_log:1},false));
assert.equal(historyShell.children[0].tag,'summary');
assert.equal(historyShell.attrs.open,null);
assert.equal(detailsOf(scope.buildDnsFlow({hdp_query_log:0},false)).attrs.hidden,'');
historyShell.attrs.toggle({currentTarget:{isConnected:true,open:true}});
assert.equal(detailsOf(scope.buildDnsFlow({hdp_query_log:1},false)).attrs.open,'');
historyShell.attrs.toggle({currentTarget:{isConnected:true,open:false}});
assert.equal(detailsOf(scope.buildDnsFlow({hdp_query_log:1},false)).attrs.open,null);

function node(attrs={}){return {attrs,setAttribute(n,v){attrs[n]=v;},getAttribute(n){return attrs[n];},removeAttribute(n){delete attrs[n];},contains(){return false;},appendChild(){}};}
const nodes = Object.fromEntries(['.dm-flow-sample','.dm-flow-grid','.dm-flow-mode','.dm-flow-result a','.dm-flow-upstream strong','.dm-flow-upstream span','.dm-flow-client strong','.dm-flow-client span','.dm-flow-engine span','.dm-flow-history','.dm-flow-details','.dm-flow-legend-note'].map(k=>[k,node()]));
const grid=nodes['.dm-flow-grid'], sample=nodes['.dm-flow-sample'];
const panel=Object.assign(node({'data-dm-flow-enabled':'1','data-dm-flow-engine':'dnscrypt'}),{querySelector:k=>nodes[k]});
const root={querySelector:s=>s==='.dm-dns-flow'||panel.attrs['data-dm-flow-enabled']==='1'?panel:null};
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
  result=fixture(line1+'\n'+line2);await scope.pollDnsFlow(root);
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
  panel.attrs['data-dm-flow-enabled']='1';
  panel.attrs['data-dm-flow-engine']='dnsmasq';
  const client='Thu Dec 10 09:53:47 2026 daemon.info dnsmasq[1]: 196 192.168.1.125/62276 query[A] example.org from 192.168.1.125';
  const probe='Thu Dec 10 09:53:51 2026 daemon.info dnsmasq[1]: 198 127.0.0.1/37047 query[A] ya.ru from 127.0.0.1';
  result={...fixture(probe),flow_engine:'dnsmasq'};
  await scope.pollDnsFlow(root);
  assert.match(sample.textContent,/Жду запросы/);
  result.query_log=client+'\n'+probe;
  await scope.pollDnsFlow(root);
  assert.match(sample.textContent,/example\.org/);
  assert.equal(grid.attrs['data-pulse'],'1','new LAN request still pulses after newer local probes');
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
  assert.match(scope.flowRoute(cname,ports).note,/имя ссылается на другое/);
  assert.equal(scope.flowRoute(cname,ports).raw,'CNAME');
  assert.equal(scope.flowTypeLabel('HTTPS'),'Параметры подключения');
  assert.equal(scope.flowTypeLabel('AAAA'),'IPv6-адрес');
  assert.equal(scope.flowTypeLabel('TYPE999'),'Другой тип записи');
  assert.equal(scope.flowLogEvents('dnsmasq',[client,hop,reply,alias].join('\n'))[0].result,'93.184.216.34');
  assert.equal(scope.flowLogEvents('dnsmasq',[client,hop,alias,reply].join('\n'))[0].result,'93.184.216.34');
  const history=[];
  nodes['.dm-flow-history'].appendChild=x=>history.push(x);
  scope.renderDnsFlowHistory(panel,[cname],cname);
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

  console.log('DNS flow: OK');
}
run().catch(e=>{console.error(e);process.exitCode=1;});
