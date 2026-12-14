'use strict';
const fs=require('node:fs'),vm=require('node:vm'),assert=require('node:assert/strict');
const text=fs.readFileSync(process.argv[2],'utf8');
function extract(a,b){
  const i=text.indexOf(a), j=text.indexOf(b,i+1);
  assert(i>=0&&j>i,a);
  return text.slice(i,j);
}
let current=100000;
const map=new Map();
const state={};
const ctx={state,bootstrapPresets:[],Date:{now:()=>current},
  E:(tag,attrs,children)=>({tag,attrs,children}),
  managedFeedback:(key,msg,type)=>{
    if(!msg){map.delete(key);return null;}
    const r={msg,type};map.set(key,r);return r;
  }};
vm.createContext(ctx);
vm.runInContext(extract('function bootstrapComposeSelection(ids,extra){','// Match bootstrap_normalize_addresses')+
  extract('function bootstrapDraftChanged(saved,draft,presetsChanged){','function renderBootstrap(root,st){')+
  extract('function overviewFullTestFeedback(test){','function resolverRows(st,root){'),ctx);
const defaultMode={mode:'default',ids:[],addresses:''};
const chosen={mode:'choose',ids:['quad9','cloudflare'],addresses:'9.9.9.9, 1.1.1.1'};
assert.equal(ctx.bootstrapDraftChanged(defaultMode,defaultMode,false),false);
assert.equal(ctx.bootstrapDraftChanged(defaultMode,{...chosen,mode:'default'},false),false);
assert.equal(ctx.bootstrapDraftChanged(defaultMode,chosen,false),true);
assert.equal(ctx.bootstrapDraftChanged(chosen,chosen,false),false);
assert.equal(ctx.bootstrapDraftChanged(chosen,{...chosen,ids:['cloudflare','quad9'],addresses:' 9.9.9.9 1.1.1.1 '},false),false);
assert.equal(ctx.bootstrapDraftChanged(chosen,{...chosen,addresses:'1.1.1.1,9.9.9.9'},false),true);
assert.equal(ctx.bootstrapDraftChanged(chosen,chosen,true),true);
const report={status:'DONE',origin:'catalog',finished:current};
assert.equal(ctx.overviewFullTestFeedback(report).type,'ok');
assert.match(ctx.overviewFullTestFeedback(report).msg,/в каталоге/);
current+=5500;
assert.equal(ctx.overviewFullTestFeedback(report),null);
assert.equal(report.status,'DONE','overview does not clear catalog results');
assert.equal(ctx.overviewFullTestFeedback({status:'DONE',finished:0}),null);
assert.equal(ctx.overviewFullTestFeedback({status:'RUNNING'}).attrs.class,'dm-inline-msg info');
assert.equal(ctx.overviewFullTestFeedback({status:'FAILED',finished:current}).type,'error');
current+=60000;
assert.equal(ctx.overviewFullTestFeedback({status:'FAILED',finished:current-60000}),null);
console.log('Bootstrap drafts and limited overview feedback: OK');
