'use strict';
const fs=require('node:fs'),vm=require('node:vm'),assert=require('node:assert/strict');
const text=fs.readFileSync(process.argv[2],'utf8');
function pick(a,b){
  const i=text.indexOf(a), j=text.indexOf(b,i+1);
  assert(i>=0&&j>i,a);
  return text.slice(i,j);
}
const scope=pick('function overviewFullTestFeedback(test){','function resolverRows(st,root){')+
  pick('function testAll(root,origin){','function catalogSingleOutcome(id,j){');
(async()=>{
  for(const origin of ['catalog','overview']){
    for(const mode of ['refused','transport','missingId','success']){
      const root={},paint=[],poll=[];const state={pageNotice:{}};
      const response=()=>mode==='transport'?Promise.reject(new Error('Связь потеряна')):
        Promise.resolve(mode==='refused'?{ok:false,error:'Проверка уже запущена'}:mode==='missingId'?{ok:true}:{ok:true,job:'job-x'});
      const ctx={state,window:{dmCurrentRoot:root,dmState:{}},
        clearCatalogStop:()=>{state.catalogStopping=false;},
        backgroundRequest:f=>f(),catalogFilteredIds:()=>Promise.resolve('cloudflare'),
        callTestAll:response,callTestPage:response,withRpcError:(prefix,err)=>prefix+' '+err.message,
        renderCatalog:()=>paint.push(state.fullTest.status),renderOverview:()=>paint.push(state.fullTest.status),
        refresh:()=>new Promise(()=>{}),pollJob:(...args)=>poll.push(args),
        E:(tag,attrs,children)=>({tag,attrs,children}),managedFeedback:(key,msg,type)=>msg?{msg,type}:null};
      vm.createContext(ctx);vm.runInContext(scope,ctx);
      ctx.testAll(root,origin);
      assert.equal(state.jobRunning,true);
      await new Promise(resolve=>setImmediate(resolve));
      if(mode==='success'){assert.equal(poll.length,1);assert.equal(poll[0][1],'job-x');continue;}
      assert.equal(poll.length,0);
      assert.equal(state.jobRunning,false);
      assert.equal(state.fullTest.status,'FAILED');
      assert(state.fullTest.finished>0);
      const note=ctx.overviewFullTestFeedback(state.fullTest);
      assert.equal(note.type,'error');
      assert.match(note.msg,mode==='refused'?/Проверка уже запущена/:mode==='transport'?/Связь потеряна/:/не вернула номер/);
      assert.equal(paint.at(-1),'FAILED','failure must paint without waiting for status refresh');
      if(origin==='catalog'){assert.equal(state.catalogProgress.detail,note.msg);assert.equal(state.catalogStarting,false);assert.equal(state.catalogCollecting,false);}
    }
  }
  console.log('Catalog start failure: readable reason, visible on both pages, retry unlocked');
})().catch(err=>{console.error(err);process.exit(1)});
