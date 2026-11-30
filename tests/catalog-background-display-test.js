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
(async()=>{await test('ok');await test('fail');console.log('catalog background display: OK');})().catch(e=>{console.error(e);process.exitCode=1});
