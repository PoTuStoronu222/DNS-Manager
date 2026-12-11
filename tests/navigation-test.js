'use strict';
const fs=require('fs'),vm=require('vm');
const source=fs.readFileSync(process.argv[2],'utf8');
const begin=source.indexOf('function setupPageNavigation(root){');
const end=source.indexOf('var managerView=baseclass.extend({',begin);
if(begin<0||end<0)throw Error('navigation code missing');
let click,pop,replaced,rendered,history=[];
const oldNav={querySelectorAll:()=>[],querySelector:()=>null};
const root={addEventListener:(name,fn)=>{if(name==='click')click=fn;},querySelector:()=>oldNav,replaceWith:n=>{replaced=n;}};
const pathname='/cgi-bin/luci/admin/services/dns-manager/network';
const location={pathname,origin:'http://router',href:'http://router'+pathname,assign:()=>{throw Error('unexpected reload');}};
const next={querySelector:()=>({replaceWith:node=>{if(node!==oldNav)throw Error('navigation was replaced');}})};
const ctx={URL,document:{},state:{},rootAlive:()=>true,cachedRouteStatus:()=>null,managerView:{prototype:{render:st=>{rendered=st;return next;}}},window:{location,history:{pushState:(_a,_b,url)=>{history.push(url);location.pathname=url;location.href=location.origin+url;}},addEventListener:(_n,fn)=>{pop=fn;},removeEventListener:()=>{},scrollTo:()=>{}}};
vm.createContext(ctx);vm.runInContext(source.slice(begin,end),ctx);ctx.setupPageNavigation(root);
function event(path){let prevented=false;const link={href:'http://router'+path,target:'',hasAttribute:()=>false};return {button:0,target:{closest:()=>link},preventDefault:()=>{prevented=true;},get prevented(){return prevented;}};}
const dest='/cgi-bin/luci/admin/services/dns-manager/devices';
let ev=event(dest);click(ev);
if(!ev.prevented||history[0]!==dest||replaced!==next||!rendered.__dmLoading)throw Error('normal navigation did not keep the shell');
ctx.state.busy=true;ev=event(pathname);click(ev);if(ev.prevented||history.length!==1)throw Error('busy navigation did not use the normal link');
if(typeof pop!=='function')throw Error('browser history handler missing');
console.log('Navigation shell and busy fallback: OK');


ctx.state.busy=false;
ctx.document.startViewTransition=()=>{throw Error('heavy page snapshots must not be used');};
for (const name of ['slots','catalog','log']) {
  const target='/cgi-bin/luci/admin/services/dns-manager/'+name;
  click(event(target));
  if(location.pathname!==target)throw Error('navigation is not immediate');
}
if(history.length!==4||!history.at(-1).endsWith('/log'))throw Error('rapid navigation lost a link');
console.log('Rapid navigation without page snapshots: OK');

const mBegin=source.indexOf('var dmModalGeneration=0;');
const mEnd=source.indexOf('function confirmAction(',mBegin);
if(mBegin<0||mEnd<0)throw Error('DNS Manager modal motion missing');
const cls=new Set();let visible=false,hideCount=0,reduced=false,callbacks=[];
const modal={inert:false,getClientRects:()=>visible?[{}]:[],classList:{
  contains:c=>cls.has(c),add:(...cs)=>cs.forEach(c=>cls.add(c)),remove:(...cs)=>cs.forEach(c=>cls.delete(c))
}};
const modCtx={document:{querySelector:s=>s.endsWith('.dm-animated-dialog')&&!cls.has('dm-animated-dialog')?null:modal},
  window:{matchMedia:()=>({matches:reduced}),setTimeout:fn=>callbacks.push(fn)},
  ui:{showModal:()=>{visible=true;},hideModal:()=>{visible=false;hideCount++;}}
};
vm.createContext(modCtx);vm.runInContext(source.slice(mBegin,mEnd),modCtx);
modCtx.showDnsModal('test',[]);if(!cls.has('dm-dialog-enter')||modal.inert)throw Error('dialog entrance did not start');
modCtx.hideDnsModal();modCtx.hideDnsModal();if(!modal.inert||!cls.has('dm-dialog-leave')||hideCount)throw Error('dialog dismissal did not prevent repeat clicks');
modCtx.showDnsModal('fresh',[]);for(const cb of callbacks.splice(0))cb();
if(!visible||modal.inert||hideCount)throw Error('old dismissal closed a new dialog');
modCtx.hideDnsModal();for(const cb of callbacks.splice(0))cb();
if(visible||modal.inert||hideCount!==1)throw Error('dialog did not close at animation end');
reduced=true;modCtx.showDnsModal('reduced',[]);
if(cls.has('dm-dialog-enter'))throw Error('dialog ignores reduced motion');
modCtx.hideDnsModal();if(visible||hideCount!==2||callbacks.length)throw Error('reduced-motion close must not wait');
for(const part of ['--dm-motion-panel:','--dm-motion-control:',':not(#dm-page-title)','dm-load-bars','content-visibility .50s allow-discrete']){
  if(!source.includes(part))throw Error('missing motion contract: '+part);
}
const motionDuration=(name)=>Number((source.match(new RegExp('--dm-motion-'+name+':(\\.[0-9]+)s'))||[])[1]);
if(!(motionDuration('panel')>=.35&&motionDuration('panel')<=.55&&motionDuration('control')<motionDuration('panel')))throw Error('route must settle gently and controls must respond sooner');
console.log('Motion: stable route title, reduced-motion bypass and modal lifecycle OK');

const deleteSrc=source.slice(source.indexOf('function deleteCustomDns('),source.indexOf('function dnscryptCatalogBadge('));
if(!deleteSrc.includes('state[key].id===d.id')||!source.includes("customDnsNotice={type:'ok',id:r.id")||!source.includes("customDnscryptNotice={type:'ok',id:r.id"))throw Error('catalog success notices must refer to the current record');
