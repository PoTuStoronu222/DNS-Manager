#!/usr/bin/env node
'use strict';
const assert=require('node:assert/strict');
const fs=require('node:fs');
const path=require('node:path');
const vm=require('node:vm');

const source=fs.readFileSync(path.resolve(__dirname,'../dns-manager-luci.sh'),'utf8');
const start=source.indexOf('// dnsproxy measurements are scoped');
const end=source.indexOf('function dnsproxyCatalogItem',start);
assert(start>=0&&end>start,'missing dnsproxy catalog helpers');
const helpers=source.slice(start,end);
const normalized=(value)=>JSON.parse(JSON.stringify(value));
const row=(id,url,legacyPing=0)=>({id,url,ping:legacyPing,status:'OK'});
const a=row('a','https://a.example/dns-query',2),b=row('b','https://b.example/dns-query',1),
  c=row('c','https://c.example/dns-query',1000),d=row('d','https://d.example/dns-query',0);
const selector='grouped:doh:country-de:clean';
const root={querySelector:()=>null,querySelectorAll:()=>[]};
const wait=async function(test){
  for(let i=0;i<100;i++){
    if(test())return;
    await new Promise(resolve=>setImmediate(resolve));
  }
  assert.fail('asynchronous check did not reach expected state');
};
function fixture(allPages,probe){
  const calls=[],checks=[],paints=[];
  let route='catalog';
  const base=(offset,servers,total=52,count=4)=>({ok:true,offset,total,server_total:count,version:'v9',regions:['de'],servers});
  const state={category:'clean',catalogCountry:'de',catalogProtocol:'doh',catalogSort:'default',offset:0,limit:2};
  const ctx=vm.createContext({
    isUserDnsRecord:d=>String(d.id||'').startsWith('custom_'),
    setTimeout,clearTimeout, state, window:{dmState:{dnscrypt_engine:'dnsproxy'},dmCurrentRoot:root},
    rootAlive:value=>value===root,currentRoute:()=>route,
    catalogSelectorFor:(engine,cat,protocol,country,sort)=>{
      assert.equal(engine,'dnsproxy');assert.equal(sort,'default');
      return 'grouped:'+protocol+':country-'+country+':'+cat;
    },
    callCatalog:(key,offset,limit,onlyOk)=>{
      calls.push({key,offset,limit,onlyOk});
      assert.equal(key,selector);assert.equal(limit,48);assert.equal(onlyOk,0);
      return Promise.resolve(allPages(offset,base));
    },
    callProbeUpstream:addr=>{checks.push(addr); return Promise.resolve().then(()=>probe(addr));},
    renderCatalog:()=>paints.push('catalog'),
    E:(tag,attrs,children)=>({tag,attrs,children}),
    btn:(label,style,fn,attrs)=>({label,style,fn,attrs})
  });
  vm.runInContext(helpers,ctx);
  return {ctx,state,calls,checks,paints,navigate:value=>{route=value;}};
}
function twoPages(offset,base){
  return offset===0?base(0,[a,b]):base(48,[c,row('a-duplicate',a.url),d]);
}

async function healthControls(){
  const start=source.indexOf('function dnsproxyHealthControls(');
  const end=source.indexOf('function dnsproxyEditor(',start);
  assert(start>=0&&end>start,'missing dnsproxy health controls');
  const controls=source.slice(start,end);
  const pending=()=>{
    let resolve,reject;
    const promise=new Promise((yes,no)=>{resolve=yes;reject=no;});
    return {promise,resolve,reject};
  };
  for(const initialRoute of ['catalog','doh']){
    let route=initialRoute,request=null;
    const calls=[],renders=[];
    const state={busy:false,jobRunning:false};
    const st={dnsproxy_health_auto:0};
    const ctx=vm.createContext({
      state,currentRoute:()=>route,
      E:(tag,attrs,children)=>({
        tag,attrs,children:Array.isArray(children)?children:[],
        textContent:typeof children==='string'?children:''
      }),
      btn:(textContent,style,fn,attrs)=>({
        textContent,disabled:!!attrs.disabled,
        click(){if(!this.disabled)fn.call(this);}
      }),
      callSetting:(setting,value)=>{
        calls.push([setting,value]);
        request=pending();
        return request.promise;
      },
      callSystemDnsTest:()=>{
        calls.push(['manual']);
        request=pending();
        return request.promise;
      },
      withRpcError:(prefix,error)=>prefix+' '+error.message,
      renderDoH:()=>{renders.push(route);route='doh';},
      renderCatalog:()=>{renders.push(route);route='catalog';}
    });
    vm.runInContext(controls,ctx);
    const panel=ctx.dnsproxyHealthControls(root,st,false);
    const info=panel.children[1];
    const [manual,toggle]=panel.children[2].children;
    const locked=()=>manual.disabled&&toggle.disabled;
    const unlocked=()=>!manual.disabled&&!toggle.disabled;

    assert.equal(toggle.textContent,'Включить автопроверку',initialRoute);
    toggle.click();
    assert(locked(),initialRoute+': controls locked until saving completes');
    toggle.click();manual.click();
    assert.deepEqual(calls,[['dnsproxy_health',1]],initialRoute+': no duplicate while saving');
    request.resolve({ok:true});
    await wait(()=>st.dnsproxy_health_auto===1);
    assert.deepEqual(renders,[],initialRoute+': updating the setting must not rerender or replace the route');
    assert.equal(route,initialRoute);
    await wait(unlocked);
    assert.equal(toggle.textContent,'Выключить автопроверку');

    toggle.click();
    assert(locked());
    assert.deepEqual(calls[1],['dnsproxy_health',0],initialRoute+': immediate second click uses the saved value');
    request.resolve({ok:false,error:'Router refused'});
    await wait(unlocked);
    assert.equal(st.dnsproxy_health_auto,1);
    assert.equal(toggle.textContent,'Выключить автопроверку');
    assert.match(info.textContent,/Router refused/);

    toggle.click();
    request.reject(new Error('Connection lost'));
    await wait(unlocked);
    assert.equal(st.dnsproxy_health_auto,1);
    assert.match(info.textContent,/Connection lost/);
    toggle.click();
    request.resolve({ok:true});
    await wait(unlocked);
    assert.doesNotMatch(info.textContent,/Connection lost/);
    assert.equal(st.dnsproxy_health_auto,0);
    assert.equal(toggle.textContent,'Включить автопроверку');

    manual.click();
    assert(locked());
    assert.deepEqual(calls.at(-1),['manual']);
    request.resolve({output:'UDP and TCP answered',dnsproxy_health_time:1,dnsproxy_health_result:'ok',dnsproxy_health_reason:''});
    await wait(unlocked);
    assert.equal(info.textContent,'UDP and TCP answered');
    assert.equal(st.dnsproxy_health_time,1);
    assert.equal(st.dnsproxy_health_result,'ok');
    assert.equal(st.dnsproxy_health_auto,0,initialRoute+': a manual check never changes the setting');

    manual.click();
    request.reject(new Error('DNS timed out'));
    await wait(unlocked);
    assert.match(info.textContent,/DNS timed out/);

    toggle.click();
    state.jobRunning=true;
    request.resolve({ok:true});
    await wait(()=>st.dnsproxy_health_auto===1);
    await new Promise(resolve=>setImmediate(resolve));
    assert(locked(),initialRoute+': completing the request must not unlock an unrelated active job');
    assert.deepEqual(renders,[],initialRoute+': health controls stay on the original panel');
    assert.equal(route,initialRoute);
  }
  console.log('dnsproxy health UI: both routes, saved toggle, retry, manual check and busy preservation passed');
}

async function catalogRouteKeepsSessionSort(){
  function extract(first,last){
    const from=source.indexOf(first),to=source.indexOf(last,from);
    assert(from>=0&&to>from,first);
    return source.slice(from,to);
  }
  const route=extract('function catalogEngine(st){','function catalogContextCurrent(')+extract('function routeStatusCall(){','function ensureStatusPromise(')+
    extract('function catalogSelectorFor(','function catalogSortControl(')+
    extract('function loadCatalog(root,focusSelector){','function showLog(root,fromAuto){');
  const state={category:'clean',catalogCountry:'de',catalogProtocol:'doh',catalogSort:'default',
    offset:0,limit:8,pageNotice:{}};
  const calls=[];
  let engine='dnsproxy', legacyAllowed=false, page='catalog';
  const window={dmState:{dnscrypt_engine:engine},dmCurrentRoot:root};
  const ctx=vm.createContext({
    state,window,setTimeout,clearTimeout,renderCatalog:()=>{},currentRoute:()=>page,rootAlive:n=>n===window.dmCurrentRoot,
    callDohStatus:async()=>({ok:true,dnscrypt_engine:engine}),
    callPageMeta:async()=>({ok:true,catalog_engine:'dnsproxy'}),
    callCatalog:async(key,offset,limit)=>{
      calls.push({key,offset,limit});
      if(key!==selector){
        assert(legacyAllowed,'dnsproxy used legacy latency results: '+key);
        assert.equal(key,'grouped:sort-up:doh:country-de:clean');
      }
      const servers=key===selector?[a,b,c,d]:[b];
      return {ok:true,offset,total:servers.length,server_total:servers.length,version:'v9',regions:['de'],servers};
    }
  });
  vm.runInContext(helpers+route,ctx);
  ctx.dnsproxyCatalogStore(c.url,{ok:true,latency_ms:7});
  ctx.dnsproxyCatalogStore(a.url,{ok:true,latency_ms:60});
  ctx.dnsproxyCatalogStore(b.url,{ok:false,error:'Нет рабочего DNS-ответа от этого сервера.'});
  for(const [sort,expected] of [
    ['up',['a','c']],['ping',['c','a','b','d']],['health',['a','c','b','d']]
  ]){
    state.catalogSort=sort;
    await ctx.loadCatalog(root);
    assert.deepEqual(normalized(window.dmCatalog.servers.map(row=>row.id)),expected,sort+' filtered');
    page='doh';await ctx.routeStatusCall(page);
    page='catalog';await ctx.routeStatusCall(page);
    assert.deepEqual(normalized(window.dmCatalog.servers.map(row=>row.id)),expected,sort+' after re-entering');
  }
  assert.deepEqual(calls,[{key:selector,offset:0,limit:48}],'one uncached catalog read for this session');
  // DNSCrypt and dnsproxy have the same encoded selector but different metrics.
  // Live engine status wins if page metadata was read during a switch.
  state.catalogSort='up';
  legacyAllowed=true;engine='dnscrypt-proxy2';
  await ctx.routeStatusCall('catalog');
  assert.deepEqual(normalized(window.dmCatalog.servers.map(row=>row.id)),['b'],'actual engine after switch');
  assert.deepEqual(calls.at(-1),{key:'grouped:sort-up:doh:country-de:clean',offset:0,limit:8});
}

async function catalogProbeRepaintFollowsRoute(){
  function extract(first,last){
    const from=source.indexOf(first),to=source.indexOf(last,from);
    assert(from>=0&&to>from,first);
    return source.slice(from,to);
  }
  const route=extract('function catalogEngine(st){','function catalogContextCurrent(')+extract('function routeStatusCall(){','function ensureStatusPromise(')+
    extract('function catalogSelectorFor(','function catalogSortControl(')+
    extract('function loadCatalog(root,focusSelector){','function showLog(root,fromAuto){')+
    extract('function applyStatusToCurrentRoot(st,route){','function refresh(root,keepPosition){');
  const item=extract('function dnsproxyCatalogItem','function advancedUpstreamPanel(');
  const old=Object.assign({},root),fresh=Object.assign({},root),other=Object.assign({},root);
  for(const probe of ['batch','single'])for(const landing of ['catalog','different-filter','doh']){
    let page='catalog', release;
    const draws=[], checked=[], st={ok:true,dnscrypt_engine:'dnsproxy'};
    const window={dmCurrentRoot:old,dmState:st};
    const state={category:'clean',catalogCountry:'de',catalogProtocol:'doh',catalogSort:probe==='batch'?'up':'ping',
      offset:0,limit:8,pageNotice:{}};
    const ctx=vm.createContext({
      state,window,setTimeout,clearTimeout,rootAlive:node=>node===window.dmCurrentRoot,currentRoute:()=>page,
      callDohStatus:async()=>st,callPageMeta:async()=>({ok:true,catalog_engine:'dnsproxy'}),
      callCatalog:async(key,offset)=>{assert.equal(key,selector);return {ok:true,offset,total:2,server_total:2,version:'v9',servers:[a,b]};},
      callProbeUpstream:addr=>{checked.push(addr);return new Promise(resolve=>{release=resolve;});},
      render:draw,renderCatalog:draw,
      dnsproxyDraft:()=>({raw:''}),dnsproxyLines:()=>[],catalogDisplayName:d=>d.id,catName:()=>'',dnsproxyLabel:addr=>addr,
      isUserDnsRecord:()=>false,withRpcError:(prefix,err)=>prefix+' '+err.message,
      E:(tag,attrs,children)=>({tag,attrs,children}),btn:(label,style,fn,attrs)=>({label,style,fn,attrs})
    });
    function draw(node){
      const data=window.dmCatalog||{servers:[],server_total:0};
      draws.push({node,ids:normalized(data.servers.map(row=>row.id)),
        control:ctx.dnsproxyCatalogControls(node,data).children[0].label,
        locked:!!state.dpChecking,feedback:ctx.dnsproxyCatalogFeedback(a.url)});
    }
    vm.runInContext(helpers+item+route,ctx);
    if(probe==='single')ctx.dnsproxyCatalogStore(b.url,{ok:true,latency_ms:44});
    await ctx.loadCatalog(old);
    if(probe==='batch')ctx.dnsproxyCatalogControls(old,window.dmCatalog).children[0].fn();
    else ctx.dnsproxyCatalogItem(a,old).children[4].children[0].fn();
    await wait(()=>release);
    page='doh';window.dmCurrentRoot=other;
    // LuCI soft navigation is allowed while a diagnostic probe is in flight.
    await ctx.routeStatusCall(page);
    let unchanged;
    if(landing!=='doh'){
      page='catalog';window.dmCurrentRoot=fresh;
      ctx.applyStatusToCurrentRoot(await ctx.routeStatusCall(page),page);
      if(landing==='different-filter'){
        state.catalogCountry='fr';state.offset=8;
        unchanged={servers:[d],total:9,server_total:9,offset:8};
        window.dmCatalog=unchanged;
        draw(fresh);
      }
    }
    const before=draws.length;
    release({ok:true,latency_ms:22});
    await wait(()=>!state.dpChecking);
    assert.deepEqual(checked,[a.url],probe+': no additional checks after leaving the original route');
    assert.match(ctx.dnsproxyCatalogFeedback(a.url),/22 мс/,probe+': completed probe is retained for the session');
    if(landing==='doh')assert.equal(draws.length,before,probe+': do not draw the catalog on another route');
    else{
      assert.equal(draws.length,before+1,probe+': probe completion repaints the new catalog root');
      assert.equal(draws.at(-1).node,fresh,probe+': no detached catalog repaint');
      assert.equal(draws.at(-1).control,'Проверить DNS по фильтрам');
      assert.equal(draws.at(-1).locked,false);
      if(landing==='different-filter'){
        assert.equal(window.dmCatalog,unchanged,probe+': preserve another filter’s current data');
        assert.equal(state.offset,8,probe+': preserve another filter’s page');
      }else{
        assert.deepEqual(draws.at(-1).ids,probe==='batch'?['a']:['a','b']);
        assert.match(draws.at(-1).feedback,/22 мс/);
      }
    }
  }
}

async function main(){
  await catalogRouteKeepsSessionSort();
  await catalogProbeRepaintFollowsRoute();
  let f=fixture(twoPages,addr=>{
    if(addr===b.url)return {ok:false,error:'Нет рабочего DNS-ответа от этого сервера.'};
    if(addr===d.url)return {ok:false,error:'Адрес не распознан.'};
    return {ok:true,latency_ms:addr===a.url?60:7};
  });
  const {ctx,state}=f;
  ctx.dnsproxyCatalogStart(root);
  await wait(()=>state.dpCatalogRun&&!state.dpCatalogRun.active);
  assert.deepEqual(f.calls.map(x=>x.offset),[0,48]);
  assert.deepEqual(f.checks,[a.url,b.url,c.url,d.url], 'each distinct address once across pages');
  assert.equal(state.dpCatalogRun.done,4);
  assert.equal(state.dpCatalogRun.ok,2);
  assert.equal(state.dpCatalogRun.down,1);
  assert.equal(state.dpCatalogRun.errors,1);
  assert.match(ctx.dnsproxyCatalogFeedback(a.url),/60 мс/);
  assert.match(ctx.dnsproxyCatalogFeedback(b.url),/Нет DNS-ответа/);
  assert.equal(ctx.dnsproxyCatalogFeedback('https://new.example/'),'Не проверен в этом сеансе');
  for(const [sort,from,to,expected] of [
    ['ping',0,2,['c','a']],['ping',2,2,['a-duplicate','b']],
    ['health',0,2,['a','c']],['up',0,8,['a','c','a-duplicate']],
  ]){
    const page=ctx.dnsproxyCatalogSorted(state.dpCatalogRaw,sort,from,to);
    assert.deepEqual(normalized(page.servers.map(x=>x.id)),expected,sort);
  }
  assert.equal(ctx.dnsproxyCatalogPublicPath(row('cleanbrowsing_family','https://doh.cleanbrowsing.org/doh/family-filter/')),'/doh/family-filter/');
  assert.equal(ctx.dnsproxyCatalogPublicPath(row('cleanbrowsing_adult','https://doh.cleanbrowsing.org/doh/adult-filter/')),'/doh/adult-filter/');
  assert.equal(ctx.dnsproxyCatalogPublicPath(row('nextdns','https://dns.nextdns.io/private-id')),'');
  assert.equal(ctx.dnsproxyCatalogPublicPath(row('custom_x','https://doh.cleanbrowsing.org/doh/adult-filter/')),'');
  assert.equal(ctx.dnsproxyCatalogPublicPath(row('x','https://doh.cleanbrowsing.org/doh/adult-filter/token')),'');
  const unseen={rows:[a,b,d],meta:{regions:['de']}};
  let unverified=fixture(twoPages,()=>({}));
  assert.equal(unverified.ctx.dnsproxyCatalogSorted(unseen,'up',0,18).servers.length,0,
    'legacy OK measurements must not influence the new engine');

  let release;
  f=fixture(twoPages,()=>new Promise(resolve=>{release=resolve;}));
  f.ctx.dnsproxyCatalogStart(root);
  await wait(()=>release);
  assert.equal(f.checks.length,1);
  const control=f.ctx.dnsproxyCatalogControls(root,{server_total:4}).children[0];
  assert.equal(control.label,'Остановить');
  control.fn();
  assert.equal(f.state.dpCatalogRun.stop,true);
  assert.equal(f.state.dpCatalogRun.active,true,'stop drains the one in-flight check');
  release({ok:true,latency_ms:17});
  await wait(()=>!f.state.dpCatalogRun.active);
  assert.deepEqual(f.checks,[a.url]);
  assert.equal(f.state.dpCatalogRun.done,1);
  assert.match(f.state.dpCatalogRun.message,/остановлена/);
  assert.match(f.ctx.dnsproxyCatalogFeedback(a.url),/17 мс/);

  f=fixture(twoPages,()=>Promise.reject(new Error('offline')));
  f.ctx.dnsproxyCatalogStart(root);
  await wait(()=>!f.state.dpCatalogRun.active);
  assert.equal(f.checks.length,1,'no next request after failed transport');
  assert.equal(f.state.dpCatalogRun.errors,1);

  f=fixture(twoPages,()=>new Promise(resolve=>{release=resolve;}));
  release=null;f.ctx.dnsproxyCatalogStart(root);await wait(()=>release);
  f.navigate('doh');release({ok:true,latency_ms:3});
  await wait(()=>!f.state.dpCatalogRun.active);
  assert.equal(f.checks.length,1,'leaving catalog does not leave unattended requests');

  f=fixture((offset,base)=>base(offset,[],513,513),()=>{throw new Error('probed despite oversized data');});
  f.ctx.dnsproxyCatalogStart(root);
  await wait(()=>!f.state.dpCatalogRun.active);
  assert.match(f.state.dpCatalogRun.message,/Слишком много серверов/);
  assert.equal(f.calls.length,1);
  assert.equal(f.checks.length,0);
  assert(source.includes('catalogSortControl(root),dnsproxyCatalogControls(root,data)'));
  assert(source.includes('state.dpCatalogRun.active)||!!state.catalogCollecting'));
  console.log('dnsproxy catalog: pages, sequential/stop, real-result sorting and work limits passed');
  await healthControls();
}
main().catch(error=>{console.error(error);process.exitCode=1;});
