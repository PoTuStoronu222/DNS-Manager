'use strict';
const fs=require('fs'),vm=require('vm');
const src=fs.readFileSync(process.argv[2],'utf8');
const start=src.indexOf('function watchNativeCatalog(root){'), end=src.indexOf('function scheduleBackgroundStatus(',start);
if(start<0||end<0)throw Error('catalog watcher not found');
async function test(finalStatus){
 let timers=[],states=['running',finalStatus],events=[];
 let root={contains:()=>false};
 let ctx={window:{dmCurrentRoot:root,dmState:{},setTimeout:f=>timers.push(f)},document:{activeElement:null},state:{},rootAlive:()=>true,callPageMeta:()=>Promise.resolve({catalog_engine:'dnscrypt-proxy2',native_catalog_check:states.shift()}),renderHeader:()=>events.push('header'),invalidateRouteCaches:()=>events.push('invalidate'),refresh:()=>events.push('refresh')};
 vm.createContext(ctx);vm.runInContext(src.slice(start,end),ctx);
 ctx.watchNativeCatalog(root);await Promise.resolve();
 if(ctx.state.nativeCatalogNotice!=='running'||timers.length!==1)throw Error('loading state missing');
 timers.shift()();await Promise.resolve();
 if(ctx.state.nativeCatalogNotice!==(finalStatus==='fail'?'fail':'')||events.join(',')!=='header,invalidate,refresh')throw Error('completion not reflected: '+finalStatus);
}
function progressTest(){
  const start=src.indexOf('function catalogProgressView('),end=src.indexOf('function updateDnscryptCatalogProgress(',start);
  const el=()=>({attrs:{},style:{},textContent:'',getAttribute(k){return this.attrs[k]},setAttribute(k,v){this.attrs[k]=v}});
  const labels=Object.fromEntries(['[data-progress-state]','[data-progress-title]','[data-progress-value]','[data-progress-count]','[data-progress-phase]','[role="progressbar"]'].map(k=>[k,el()]));
  const track=labels['[role="progressbar"]'],fill=track.firstElementChild=el(), stop=el();
  const box={querySelector:k=>labels[k]}, root={querySelector:k=>k==='.dm-catalog-progress'?box:stop};
  let renders=0;
  const ctx=vm.createContext({state:{catalogCollecting:true},renderCatalog:()=>renders++,
    E:(tag,attrs,children)=>({tag,attrs,children}), card:(title,children)=>({title,children})});
  vm.runInContext(src.slice(start,end),ctx);
  ctx.paintCatalogProgress(root,{done:11,total:22,ok:8,fail:2,phase:'DoH'});
  if(fill.style.width!=='50%'||track.attrs['aria-valuenow']!=='50'||!stop.disabled)throw Error('live progress state');
  if(!labels['[data-progress-count]'].textContent.includes('без результата: 1'))throw Error('skipped servers missing');
  ctx.state.catalogCollecting=false;
  ctx.paintCatalogProgress(root,{done:20,total:22,ok:8,fail:12});
  if(fill.style.width!=='91%'||stop.disabled||renders!==0||!labels['[data-progress-phase]'].hidden)throw Error('poll rebuilt progress or did not unlock stop');
  if(ctx.catalogProgressView({done:20,total:22},false,'stopped').pct!==91)throw Error('cancellation displays false completion');
  const failed=ctx.catalogProgressCard({done:20,total:22,detail:'Cold error'},false,'failed');
  if(failed.children.at(-1).children!=='Cold error')throw Error('catalog failure detail hidden');
  for(const [running,outcome] of [[true,'failed'],[false,'done'],[false,'stopped']]){
    const c=ctx.catalogProgressCard({detail:'Cold error'},running,outcome);
    if(JSON.stringify(c).includes('Cold error'))throw Error('catalog shows stale error');
  }
  ctx.window={dmState:{}};
  const formStart=src.indexOf('function saveCustomDns('),formEnd=src.indexOf('// Use the current official display names',formStart);
  vm.runInContext(src.slice(formStart,formEnd),ctx);
  ctx.saveCustomDns({value:''},{value:''},root,'doh');
  if(!ctx.state.openSections['custom-doh']||ctx.state.customDnsNotice.type!=='error')throw Error('validation closes the form');

}
progressTest();
async function testResumedDnscrypt(){
  const start=src.indexOf('function resumeDnscryptCatalogLatency(root){'),end=src.indexOf('function customDohForm(',start);
  for(const [result,want] of [[{ok:true},'done'],[{ok:false,cancelled:true},'stopped'],[{ok:false,output:'No result'},'failed']]){
    const state={pageNotice:{}};
    const ctx=vm.createContext({state,window:{dmState:{dnscrypt_engine:'dnscrypt-proxy2'}},
      callJob:async()=>({name:'dnscrypt_catalog',status:'running'}), waitDnsHealth:async()=>result,
      renderCatalog:()=>{},refresh:()=>{}});
    const clear=src.indexOf('function clearCatalogStop(){');
    vm.runInContext(src.slice(clear,src.indexOf('function stopCatalogCheck(',clear))+src.slice(start,end),ctx);
    ctx.resumeDnscryptCatalogLatency({});
    await new Promise(resolve=>setImmediate(resolve));
    if(state.dnscryptCatalogResult!==want||state.busy||!!state.pageNotice.catalog!==(want==='failed'))throw Error('wrong resumed DNSCrypt result: '+want);
  }
}
(async()=>{await test('ok');await test('fail');await testResumedDnscrypt();console.log('catalog background display: OK');})().catch(e=>{console.error(e);process.exitCode=1});
