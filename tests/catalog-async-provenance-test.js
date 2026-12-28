'use strict';
const fs=require('fs'),vm=require('vm'),assert=require('node:assert/strict');
const s=fs.readFileSync(process.argv[2],'utf8');
function part(a,b){let i=s.indexOf(a),j=s.indexOf(b,i);assert(i>=0&&j>i,a);return s.slice(i,j)}
const functions=part('function catalogEngine(st){','function customDohWorkflow(')
 +part('function catalogSelectorFor(engine,category,protocol,country,sort){','function catalogCategory(){')
 +part('function loadCatalog(root,focusSelector){','function showLog(')
 +part('function invalidateRouteCaches(){','function routeCacheEntry(')
 +part('function applyStatusToCurrentRoot(st,route){','function refresh(root,keepPosition){');
let pending=[],renders=[];
const root={querySelector:()=>null},state={category:'all',catalogProtocol:'doh',catalogCountry:'all',catalogSort:'default',offset:0,limit:16,catalogLoaded:true,catalogLoading:false,pageNotice:{}};
const old={dnscrypt_engine:'dnscrypt-proxy2',dnscrypt_running:1},next={dnscrypt_engine:'dnsproxy',dnsproxy_running:1};
const window={dmCurrentRoot:root,dmState:old,dmCatalog:{servers:[{id:'old-loaded'}]},dmCacheGeneration:1};
const c={state,window,root,rootAlive:()=>true,currentRoute:()=> 'catalog',document:{activeElement:null},renderCatalog(r){state.customCatalogEngine=c.catalogEngine(window.dmState);renders.push([state.customCatalogEngine,window.dmCatalog&&window.dmCatalog.servers[0].id])},
 render(r,st){c.renderCatalog(r)},withRpcError:(x,e)=>x+e.message,readCatalogPage:(...args)=>new Promise((resolve,reject)=>pending.push({args,resolve,reject}))};
vm.createContext(c);vm.runInContext(functions,c);
(async()=>{
 const task=c.loadCatalog(root);assert.equal(pending[0].args[0],'dnscrypt-proxy2');
 c.clearEngineUiState();
 c.applyStatusToCurrentRoot(next,'catalog');
 assert.equal(state.customCatalogEngine,'dnsproxy');
 state.statusError='fixture transport failure';
 pending[0].resolve({ok:true,servers:[{id:'old-late'}],total:1});await task;
 console.log('current=',c.catalogEngine(window.dmState),'marker=',state.customCatalogEngine,'rows=',window.dmCatalog&&window.dmCatalog.servers[0].id,'generation=',window.dmCacheGeneration);
 assert.equal(window.dmCatalog,null);assert.equal(state.catalogLoaded,false);assert.equal(state.catalogLoading,false);
 state.statusError='';const fresh=c.loadCatalog(root);
 assert.equal(pending[1].args[0],'dnsproxy');
 pending[1].resolve({ok:true,servers:[{id:'fresh'}],total:1});await fresh;
 assert.equal(window.dmCatalog.servers[0].id,'fresh');assert.equal(state.catalogLoadedEngine,'dnsproxy');
 // A second old request is invalidated by a new switch; its failure must not
 // clear the current request, provenance, or visible snapshot.
 const oldPending=c.loadCatalog(root);c.clearEngineUiState();c.applyStatusToCurrentRoot(old,'catalog');
 const newPending=c.loadCatalog(root);pending[2].reject(new Error('old failed'));await oldPending;
 assert.equal(state.catalogLoading,true);assert.equal(state.catalogLoadFailed,false);
 pending[3].resolve({ok:true,servers:[{id:'new-crypt'}],total:1});await newPending;
 assert.equal(window.dmCatalog.servers[0].id,'new-crypt');assert.equal(state.catalogLoadedEngine,'dnscrypt-proxy2');
 // Same root status update without an explicit user switch also invalidates
 // the old request if the reported engine changed.
 const sameRoot=c.loadCatalog(root);c.applyStatusToCurrentRoot(next,'catalog');
 pending[4].resolve({ok:true,servers:[{id:'stale-same-root'}],total:1});await sameRoot;
 assert.equal(state.catalogLoadedEngine,'dnscrypt-proxy2');assert.equal(window.dmCatalog.servers[0].id,'new-crypt');
 assert.equal(state.catalogLoading,false);
 console.log('PASS old success/reject after engine change, fresh acceptance and same-root engine status race');
})().catch(err=>{console.error(err);process.exitCode=1});
