'use strict';
const fs=require('node:fs'),vm=require('node:vm'),assert=require('node:assert/strict');
const src=fs.readFileSync(process.argv[2]||'dns-manager-luci.sh','utf8');
const a=src.indexOf('function catalogEngine(st){'),b=src.indexOf('// Use the current official display names',a);
assert(a>=0&&b>a);
function make(engine){
 const root={},calls=[],state={busy:false,jobRunning:false,pageNotice:{}},status=engine==='none'?{engine_installed:0}:engine==='https-dns-proxy'?{engine_installed:1}:{dnscrypt_engine:engine};
 const c={state,window:{dmState:status,dmCurrentRoot:root},renderCatalog(){},refresh(){return Promise.resolve()},setAction(){},awaitSettingResult:x=>x,withRpcError:(x,e)=>x+e.message,dnscryptOptions:()=>({protocol:'mixed'}),
 rootAlive:r=>r===root&&!c.dead,currentRoute:()=>c.route||'catalog',
 callAddCustomDns:(...args)=>{calls.push(args);return new Promise(ok=>c.finish=ok);}};
 vm.createContext(c);vm.runInContext(src.slice(a,b),c);return {c,calls,state,root};
}
const faults=[];let count=0;
async function check(name,fn){count++;try{await fn();console.log('PASS',name);}catch(e){faults.push(name);console.log('FAIL',name,e.message);}}
const turn=()=>new Promise(setImmediate);
(async()=>{
 for(const [engine,protocol] of [['https-dns-proxy','doh'],['dnsproxy','doh'],['dnscrypt-proxy2','doh'],['dnscrypt-proxy2','dnscrypt'],['none','doh']]){
  const url=protocol==='doh'?'https://example.test/dns-query':'sdns://fixture';
  const notice=protocol==='doh'?'customDnsNotice':'customDnscryptNotice';
  const draft=protocol==='doh'?'customDnsDraft':'customDnscryptDraft';
  for(const [name,value] of [['',url],['  ','   '],['Fixture','']]){
   await check(engine+' '+protocol+' empty name/url',async()=>{
    const h=make(engine);h.c.saveCustomDns({value:name},{value},h.root,protocol,engine);
    assert.equal(h.calls.length,0);assert.equal(h.state[notice].type,'error');assert.equal(h.state.busy,false);
    assert.equal(h.state[draft].name,name.trim());assert.equal(h.state[draft].url,value.trim());
   });
  }
  await check(engine+' '+protocol+' pending duplicate and refused backend retry',async()=>{
   const h=make(engine),name={value:'Test'},addr={value:url};
   h.c.saveCustomDns(name,addr,h.root,protocol,engine);h.c.saveCustomDns(name,addr,h.root,protocol,engine);
   assert.equal(h.calls.length,1);assert(h.state.busy);
   h.c.finish({ok:false,error:'fixture error invalid/duplicate'});await turn();
   assert.equal(h.state[notice].type,'error');assert.equal(h.state[draft].url,url);assert(!h.state.busy);
   h.c.saveCustomDns(name,addr,h.root,protocol,engine);assert.equal(h.calls.length,2);
   h.c.finish({ok:false,error:'fixture repeat'});await turn();
  });
  await check(engine+' '+protocol+' status error blocks save and permits confirmed retry',async()=>{
   const h=make(engine),name={value:'Test'},addr={value:url};
   h.state.statusError='fixture status request failed';h.c.saveCustomDns(name,addr,h.root,protocol,engine);
   assert.equal(h.calls.length,0);
   h.state.statusError='';h.c.saveCustomDns(name,addr,h.root,protocol,engine);
   assert.equal(h.calls.length,1);h.c.finish({ok:false,error:'fixture refusal'});await turn();
   assert.equal(h.state[notice].type,'error');assert.equal(h.state.busy,false);
  });
  for(const guard of ['jobRunning','dpChecking','statusFromCache','statusError','detached','wrongRoute','changedEngine']){
   await check(engine+' '+protocol+' queued click blocked '+guard,async()=>{
    const h=make(engine);
    if(guard==='detached')h.c.dead=true;else if(guard==='wrongRoute')h.c.route='dashboard';else if(guard==='changedEngine')h.c.window.dmState={dnscrypt_engine:engine==='dnsproxy'?'dnscrypt-proxy2':'dnsproxy'};else h.state[guard]=true;
    h.c.saveCustomDns({value:'Test'},{value:url},h.root,protocol,engine);assert.equal(h.calls.length,0);
   });
  }
 }
 await check('strict catalog engine package contract',()=>{
  const h=make('none');
  for(const value of [null,false,'',[],true,{},2,'2',3,'3','bad',undefined])assert.equal(h.c.catalogEngine({engine_installed:value}),'');
  for(const value of [0,'0'])assert.equal(h.c.catalogEngine({engine_installed:value}),'none');
  for(const value of [1,'1'])assert.equal(h.c.catalogEngine({engine_installed:value}),'https-dns-proxy');
  for(const id of ['dnsproxy','dnscrypt-proxy2','https-dns-proxy'])assert.equal(h.c.catalogEngine({dnscrypt_engine:id,engine_installed:0}),id);
 });
 for(const engine of ['https-dns-proxy','dnsproxy','dnscrypt-proxy2','none']){
  await check(engine+' stale delete confirmation blocked then recovery',async()=>{
   const h=make(engine);let confirmed;let deleted=0;
   h.c.isUserDnsRecord=()=>true;h.c.confirmAction=(title,rows,fn)=>confirmed=fn;
   h.c.callDeleteCustomDns=()=>{deleted++;return Promise.resolve({ok:false,error:'fixture refusal'})};
   const a=src.indexOf('function deleteCustomDns(d,root){'),b=src.indexOf('function dnscryptCatalogBadge(st,id){',a);
   vm.runInContext(src.slice(a,b),h.c);
   h.c.deleteCustomDns({id:'custom',name:'Fixture',url:'https://example.test/dns-query'},h.root);
   assert.equal(typeof confirmed,'function');
   h.state.statusError='fixture status request failed';confirmed();await turn();assert.equal(deleted,0);
   h.state.statusError='';confirmed();await turn();assert.equal(deleted,1);assert.equal(h.state.busy,false);
  });
 }
 for(const engine of ['https-dns-proxy','dnsproxy','dnscrypt-proxy2','none']){
  await check(engine+' status error keeps loaded snapshot read-only',()=>{
   const h=make(engine),panel={children:[],appendChild(v){this.children.push(v)}};
   let refreshes=0;
   h.root.querySelector=id=>id==='#dm-catalog'?panel:null;
   const E=(tag,attrs,text)=>({tag,attrs,text});
   Object.assign(h.c,{E,card:(title,children)=>({title,children}),btn:(text,cls,click)=>({button:text,click}),
    catalogDisplayName:d=>d.name,catName:x=>x,catalogLifecycleBadge:()=>null,dnsproxyCatalogResult:()=>({status:'ok',ms:7}),
    dnsproxyCatalogAddress:d=>d.url,dnsproxyLabel:()=>'<redacted host>',dnsproxyCatalogPublicPath:()=>'',
    dnscryptCatalogBadge:()=>E('span',{},'7 мс · последний замер'),checkInfo:()=>({status:'OK',ping:7}),stateBadge:()=>E('span',{},'последний результат'),
    refresh:()=>refreshes++});
   h.state.statusError='fixture status failed';h.state.catalogLoaded=true;h.state.customCatalogEngine=engine;h.state.catalogLoadedEngine=engine;
   h.c.window.dmCatalog={servers:[{id:'one',name:'Previous DNS',url:'https://example.test/dns-query'}],server_total:1,total:1};
   const a=src.indexOf('function renderCatalog(root,arrival){'),b=src.indexOf('// Group only known catalog entries',a);
   vm.runInContext(src.slice(a,b),h.c);
   h.c.renderCatalog(h.root);
   let text=JSON.stringify(panel.children);
   assert(text.includes('Previous DNS'));assert(text.includes('Последний замер'));assert(text.includes('Только просмотр'));
   const card=panel.children[0],buttons=card.children.filter(x=>x.button);assert.deepEqual(Array.from(buttons.map(b=>b.button)),['Обновить состояние']);
   assert(!text.includes('Добавить DNS'));assert(!text.includes('Удалить'));assert(!text.includes('Назначить'));
   buttons[0].click();assert.equal(refreshes,1);
   h.state.catalogLoadedEngine='another-engine';panel.children=[];h.c.renderCatalog(h.root);
   assert(!JSON.stringify(panel.children).includes('Previous DNS'));
   h.state.customCatalogEngine=engine;h.state.catalogLoadedEngine=engine;h.c.window.dmCatalog.servers=[];panel.children=[];h.c.renderCatalog(h.root);
   assert(JSON.stringify(panel.children).includes('нет DNS-серверов'));
  });
 }
 console.log('cases='+count+' failed='+faults.length);if(faults.length)process.exitCode=1;
})().catch(e=>{console.error(e);process.exitCode=1});
