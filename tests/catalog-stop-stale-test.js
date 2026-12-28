'use strict';
const fs=require('fs'),vm=require('vm'),assert=require('assert');
const src=fs.readFileSync(process.argv[2],'utf8');
const a=src.indexOf('function clearCatalogStop(){'),b=src.indexOf('function refreshDnscryptCatalogLatency(',a);
assert(a>=0&&b>a);
async function run(crypt){
 const pending=[],state={pageNotice:{}},root={},timers=[];let renders=0;
 const ctx=vm.createContext({state,Promise,clearTimeout(){},setTimeout(fn){timers.push(fn);return timers.length;},renderCatalog(){renders++;},withRpcError:(m)=>m,backgroundRequest:fn=>fn(),callDnscryptCancel:()=>new Promise(resolve=>pending.push(resolve)),callTestPageCancel:()=>new Promise(resolve=>pending.push(resolve))});
 vm.runInContext(src.slice(a,b),ctx);
 const first=ctx.stopCatalogCheck(root,crypt);assert.equal(state.catalogStopping,'sending');
 ctx.clearCatalogStop();const second=ctx.stopCatalogCheck(root,crypt);const active=state.catalogStopRequest;
 pending[0]({ok:true});await first;assert.equal(state.catalogStopRequest,active);assert.equal(state.catalogStopping,'sending');assert.equal(timers.length,0);
 pending[1]({ok:true});await second;assert.equal(state.catalogStopping,'draining');assert.equal(timers.length,1);
}
(async()=>{await run(false);await run(true);console.log('PASS: stale catalog stop acknowledgement cannot replace newer stop request');})().catch(e=>{console.error(e);process.exitCode=1;});
