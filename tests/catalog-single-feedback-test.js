'use strict';
const fs=require('node:fs'),vm=require('node:vm'),assert=require('node:assert/strict');
const text=fs.readFileSync(process.argv[2],'utf8');
function fn(name){
  const start=text.indexOf('function '+name+'(');
  assert(start>=0,name);
  return text.slice(start,text.indexOf('\n}',start)+2);
}
const root={},state={checking:{alpha:{}},jobRunning:true,offset:0,limit:18};
const renders=[],queries=[];
let route='catalog',category='all',resolve;
const context={state,window:{dmCurrentRoot:root},rootAlive:r=>r===root,currentRoute:()=>route,
  renderCatalog:()=>renders.push(state.catalogSingleResult),
  catalogCategory:()=>category,
  callCatalog:(...args)=>{queries.push(args);return new Promise(r=>{resolve=r;});},
  badge:(kind,label)=>({kind,label}),E:(tag,attrs,children)=>({tag,attrs,children}),
  stateBadge:(status,ping)=>({status,ping}),L:{url:s=>'/luci/'+s}};
vm.createContext(context);
vm.runInContext(['catalogSingleOutcome','catalogSingleBadge','finishCatalogSingle','openDnsCatalogLink'].map(fn).join('\n'),context);
const result=(status,fields={})=>context.catalogSingleOutcome('alpha',{status,dns_id:'alpha',...fields});
assert.equal(result('failed',{dns_status:'OK',ping:'12'}).measured,false);
assert.equal(result('done',{dns_id:'another',dns_status:'OK'}).measured,false);
assert.equal(result('done',{dns_status:'INTERNAL_TEST_QUERY_CREATE_FAIL'}).measured,false);
assert.equal(result('done',{result:'fail',dns_status:'CURL_TIMEOUT'}).measured,true);
assert.equal(context.openDnsCatalogLink().attrs.href,'/luci/admin/services/dns-manager/catalog');
context.finishCatalogSingle(root,'alpha',{status:'failed',error:'Проверка не запущена'});
assert.equal(state.jobRunning,false);
assert.equal(state.checking.alpha,undefined);
assert.equal(queries.length,0);
const warning=context.catalogSingleBadge(renders[0],{status:'OK',ping:'12'});
assert.equal(warning.children[0].label,'Проверка не завершена');
assert.equal(warning.children[1].children[0],'Прошлый замер: ');
assert.equal(warning.children[2].children,'Проверка не запущена');
context.finishCatalogSingle(root,'alpha',{status:'done',dns_id:'alpha',dns_status:'OK',ping:'37'});
assert.equal(renders[1].ping,'37','render before catalog RPC returns');
assert.equal(queries.length,1);
category='other';
resolve({ok:true});
setImmediate(()=>{
  assert.equal(context.window.dmCatalog,undefined,'late result must not replace another filter');
  route='network';
  context.finishCatalogSingle(root,'alpha',{status:'failed',unknown:true});
  assert.equal(renders.length,2,'completion must not redraw departed route');
  assert.equal(context.catalogSingleBadge(state.catalogSingleResult,{}).children[0].label,'Результат проверки пока неизвестен');
  console.log('Single DNS checks distinguish a measured failure from a failed job and render before refresh');
});
