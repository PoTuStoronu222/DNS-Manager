'use strict';
const fs=require('fs'),vm=require('vm'),assert=require('node:assert/strict');
function createFixture(src){
const part=(a,b)=>{const x=src.indexOf(a),y=src.indexOf(b,x+a.length);assert(x>=0&&y>x,[a,b].join(' -> '));return src.slice(x,y)};
const one=(a)=>{const x=src.indexOf(a);assert(x>=0,a);return src.slice(x,src.indexOf('\n',x)+1)};
const baseCode=one('function btn(label,cls,fn,extra)')+one('function yes(v)')+
 part('function dnsEnginePresentation(st){','function renderOverviewLoading(root){')+
 part('function pendingSettingChoice(name,value){','/* Each completion has one timer.')+
 part('function setSettingFeedback(key,msg,type){','function setAction(ok,text,kind){')+
 one('function settingName(n)')+
 part(src.includes('function networkWriteCurrent(root,st){')?'function networkWriteCurrent(root,st){':'function settingToggle(root,title,desc,enabled,key,disabled,disabledReason,statusText,statusClass,mixed){','function renderTestAgeCommon(root,st){')+
 part('function cacheCard(root,st){','function localDnsNamesPanel(){')+
 part('function renderNetwork(root,st){','// HTTPS status historically omits dnscrypt_engine;')+
 part('function awaitSettingResult(reply){','function setForceMode(mode,root){')+
 part('function render(root,st){','function routeStatusCall(){')+
 '';
const results=[];
const tick=()=>new Promise(r=>setImmediate(r));
function make(st={},extra={},route='network'){
 const doc={activeElement:null,hidden:false,querySelectorAll:()=>[]};
 function node(tag,attrs={},children=[]){
  const classes=new Set(String(attrs.class||'').split(' ').filter(Boolean));
  const n={tag,attrs:{...attrs},children:[],on:{},style:{},value:attrs.value||'',disabled:!!attrs.disabled,hidden:!!attrs.hidden,scrollTop:0,scrollHeight:1000,clientHeight:100,
   classList:{toggle:(k,on)=>on?classes.add(k):classes.delete(k),contains:k=>classes.has(k),add:k=>classes.add(k),remove:k=>classes.delete(k)},
   setAttribute(k,v){this.attrs[k]=String(v);},getAttribute(k){return this.attrs[k]??null;},removeAttribute(k){delete this.attrs[k];},
   addEventListener(k,f){this.on[k]=f;},focus(){doc.activeElement=this;},contains(el){return this===el||this.children.some(c=>typeof c==='object'&&c.contains?.(el));},
   appendChild(c){if(c==null)return c;if(typeof c==='object'){if(c.parent)c.remove();c.parent=this;}this.children.push(c);return c;},
   replaceChildren(...cs){for(const c of this.children)if(typeof c==='object')c.parent=null;this.children=[];for(const c of cs)this.appendChild(c);},
   insertBefore(c,at){if(typeof c==='object'&&c.parent)c.remove();let i=this.children.indexOf(at);this.children.splice(i<0?this.children.length:i,0,c);if(typeof c==='object')c.parent=this;},
   remove(){if(!this.parent)return;const i=this.parent.children.indexOf(this);if(i>=0)this.parent.children.splice(i,1);this.parent=null;},
   querySelectorAll(sel){const sels=sel.split(',').map(s=>s.trim());return walk(this).slice(1).filter(x=>sels.some(s=>matches(x,s)));},
   querySelector(sel){return this.querySelectorAll(sel)[0]||null;},
   getClientRects(){return [];}
  };
  Object.defineProperties(n,{textContent:{get(){return this.children.map(c=>typeof c==='object'?c.textContent:String(c)).join('');},set(v){this.replaceChildren(String(v));}},innerHTML:{get(){return this.textContent;},set(v){this.replaceChildren();}},
    firstChild:{get(){return this.children[0]||null;}},firstElementChild:{get(){return this.children.find(x=>typeof x==='object')||null;}},nextElementSibling:{get(){return this.parent?.children[this.parent.children.indexOf(this)+1]||null;}}});
  n.click=()=>{if(n.disabled||n.hidden)return;let f=n.attrs.click||n.on.click;if(f)return f.call(n,{preventDefault(){}});};
  for(let c of [].concat(children??[]))n.appendChild(c);
  if(tag==='select'&&n.children[0]&&typeof n.children[0]==='object')n.value=n.children[0].attrs.value||'';
  return n;
 }
 function matches(x,s){if(s.startsWith('#'))return x.attrs.id===s.slice(1);if(s.startsWith('.'))return x.classList.contains(s.slice(1));if(s.startsWith('[')){const m=/^\[([^=\]]+)(?:="([^"]*)")?\]$/.exec(s);return !!m&&(m[2]===undefined?m[1] in x.attrs:x.attrs[m[1]]===m[2]);}return x.tag===s;}
 const walk=n=>typeof n==='object'&&n?[n,...n.children.flatMap(walk)]:[];
 const root=node('main',{},[node('section',{id:'dm-network'}),node('section',{id:'dm-time'}),node('section',{id:'dm-log'}),node('section',{id:'dm-overview'})]);
 const state={busy:false,jobRunning:false,pageNotice:{},activeTab:route,...extra};
 const calls=[], pending=[], notices=[],timers=[],storage=new Map();let modal=null;
 function rpc(kind,args){calls.push([kind,...args]);return new Promise((resolve,reject)=>pending.push({resolve,reject,kind}));}
 const ctx={state,E:node,document:doc,window:{dmState:st,dmCurrentRoot:root,sessionStorage:{getItem:k=>storage.get(k),setItem:(k,v)=>storage.set(k,v)},setTimeout:f=>timers.push(f),clearTimeout(){},innerHeight:900},
  card:(title,items,cls)=>node('section',{class:cls||'',title},[node('h3',{},title),...items]),badge:(cls,text)=>node('span',{class:cls},text),row:(a,b)=>node('div',{},[a,b]),
  dateText:x=>x?String(x):'—',shortVal:x=>String(x||'—'),withRpcError:(t,e)=>t+' '+e.message,dnsMotionReduced:()=>true,
  managedFeedback:(key,msg,type,clear)=>msg?node('div',{'data-dm-feedback':key,class:type},msg):null,
  foldSection:(a,b,c)=>node('details',{id:a},[b,c]),localDnsNamesPanel:()=>node('details',{},'local panel mock'),
  renderHeader:()=>{},setActiveTab:()=>{},currentRoute:()=>route,rootAlive:x=>x===root,renderOverview:()=>{},
  callSetting:(...a)=>rpc('setting',a),callNtp:(...a)=>rpc('ntp',a),callSetCache:(...a)=>rpc('cache',a),callWatchdogSetting:(...a)=>rpc('watchdog',a),
  callDiagnoseDomain:(...a)=>rpc('diagnose',a),callLog:(...a)=>rpc('log',a),callJob:(...a)=>rpc('job',a),
  refresh:()=>{calls.push(['refresh']);return Promise.resolve();},stripAnsi:String,
  flowLocalAddress:a=>a==='127.0.0.1'||a==='::1',flowDnsmasqLine:()=>null,flowTypeLabel:x=>x,currentClientName:()=>'',refreshLocalClientHints:()=>null,animateReading:()=>{},
  setInterval:(fn,delay)=>{timers.push(fn);return timers.length},clearInterval:()=>{},
  showDnsModal:(title,items)=>{modal=node('dialog',{title},items);},hideDnsModal:()=>{modal=null;},
  updateAll:()=>calls.push(['mock-update-manager']),updateEngine:()=>calls.push(['mock-update-engine']),
  scheduleBackgroundStatus:()=>{},renderDoH:()=>{},renderCatalog:()=>{}};
 vm.createContext(ctx);
 vm.runInContext(baseCode,ctx);
 const panel=()=>root.querySelector('#dm-'+route);
 const button=label=>walk(panel()).find(n=>n.tag==='button'&&n.textContent.includes(label));
 const render=()=>ctx.render(root,st);
 return {ctx,state,st,calls,pending,notices,timers,root,panel,button,render,doc,walk,modal:()=>modal,resolve:async(v)=>{assert(pending.length);pending.shift().resolve(v);await tick();await tick();},reject:async(e)=>{assert(pending.length);pending.shift().reject(new Error(e));await tick();await tick();}};
}
async function test(id,scenario,fn){
 try{let detail=await fn();results.push({id,scenario,result:'PASS',detail:detail||''});}
 catch(e){results.push({id,scenario,result:'FAIL',detail:e.message});}
}
function defect(id,scenario,observed){results.push({id,scenario,result:'DEFECT',detail:observed});}
function eq(a,b){assert.deepEqual(a,b)}
const crypt={ok:true,dnscrypt_engine:'dnscrypt-proxy2',dnscrypt_running:1,dnscrypt_servers:['fixture'],dc_cache:1,dc_cache_size:4096,dc_cache_ttl:0,dc_query_log:1,hdp_query_log:1,dc_query_log_format:'tsv',watchdog:1};
const hdp={ok:true,engine_installed:1,doh:'yes',browser_dns:1,browser_dns_loaded:0};
const dp={ok:true,dnscrypt_engine:'dnsproxy',dnsproxy_running:1};
const callsOf=(x,k)=>x.calls.filter(c=>c[0]===k);
return {make,test,results,eq,callsOf,crypt,hdp,dp};
}
module.exports={createFixture};
