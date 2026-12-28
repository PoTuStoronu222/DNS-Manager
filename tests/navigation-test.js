'use strict';
const fs=require('fs'),vm=require('vm');
const source=fs.readFileSync(process.argv[2],'utf8');
const motionStart=source.indexOf('function brandMotionStyle(){');
const begin=source.indexOf('function setupPageNavigation(root){');
let clock=13500;
const brand={Date:{now:()=>clock}};
vm.createContext(brand);vm.runInContext(source.slice(motionStart,begin),brand);
if(brand.brandMotionStyle()!=='--dm-brand-period:9000ms;--dm-brand-delay:-4500ms')throw Error('wrong brand phase on first mount');
clock=13750;
if(!brand.brandMotionStyle().endsWith(':-4750ms'))throw Error('route remount reset the brand phase');
clock=22750;
if(!brand.brandMotionStyle().endsWith(':-4750ms'))throw Error('brand phase did not wrap seamlessly');
const end=source.indexOf('var managerView=baseclass.extend({',begin);
if(begin<0||end<0)throw Error('navigation code missing');
let click,pop,replaced,rendered,history=[];
const newMark={};
let marksReplaced=0;
const oldMark={replaceWith:n=>{if(n!==newMark)throw Error('wrong brand mark');marksReplaced++;}};
const oldNav={querySelectorAll:()=>[],querySelector:s=>s==='.dm-design-brand-mark'?oldMark:null};
const root={addEventListener:(name,fn)=>{if(name==='click')click=fn;},querySelector:()=>oldNav,replaceWith:n=>{replaced=n;}};
const pathname='/cgi-bin/luci/admin/services/dns-manager/network';
const location={pathname,origin:'http://router',href:'http://router'+pathname,assign:()=>{throw Error('unexpected reload');}};
let headingFocus=0;
const next={querySelector:selector=>selector==='#dm-page-title h1'?{focus:opts=>{if(!opts.preventScroll)throw Error('heading focus scrolled');headingFocus++;}}:{querySelector:s=>s==='.dm-design-brand-mark'?newMark:null,replaceWith:node=>{if(node!==oldNav)throw Error('navigation was replaced');}}};
const entries=[];let historyIndex=0,scrolls=[];
const browserHistory={scrollRestoration:'auto',get state(){return entries[historyIndex]?.state||null;},
  replaceState(state){entries[historyIndex]={state,url:location.pathname};},
  pushState(state,_title,url){entries.splice(++historyIndex);entries[historyIndex]={state,url};history.push(url);location.pathname=url;location.href=location.origin+url;}
};
const ctx={URL,document:{},state:{},rootAlive:()=>true,cachedRouteStatus:()=>null,managerView:{prototype:{render:st=>{rendered=st;return next;}}},window:{location,history:browserHistory,scrollY:0,addEventListener:(_n,fn)=>{pop=fn;},removeEventListener:()=>{},scrollTo:(_x,y)=>{ctx.window.scrollY=y;scrolls.push(y);}}};
vm.createContext(ctx);vm.runInContext(source.slice(begin,end),ctx);ctx.setupPageNavigation(root);
function event(path,detail=1){let prevented=false;const link={href:'http://router'+path,target:'',hasAttribute:()=>false};return {button:0,detail,target:{closest:()=>link},preventDefault:()=>{prevented=true;},get prevented(){return prevented;}};}
const dest='/cgi-bin/luci/admin/services/dns-manager/devices';
ctx.window.scrollY=417;
let ev=event(dest,0);click(ev);
if(!ev.prevented||history[0]!==dest||replaced!==next||!rendered.__dmLoading)throw Error('normal navigation did not keep the shell');
if(!marksReplaced)throw Error('the reused navigation did not get a newly phased mark');
ctx.state.busy=true;ev=event(pathname);click(ev);if(ev.prevented||history.length!==1)throw Error('busy navigation did not use the normal link');
if(typeof pop!=='function')throw Error('browser history handler missing');
if(headingFocus!==1||scrolls.at(-1)!==0||browserHistory.scrollRestoration!=='manual')throw Error('keyboard route did not focus heading without scrolling');
ctx.state.busy=false;ctx.setupPageNavigation(root);ctx.window.scrollY=166;
function stepHistory(index){historyIndex=index;location.pathname=entries[index].url;location.href=location.origin+location.pathname;pop();}
stepHistory(0);
if(scrolls.at(-1)!==417)throw Error('Back lost the original entry position');
ctx.setupPageNavigation(root);stepHistory(1);
if(scrolls.at(-1)!==166||headingFocus!==1)throw Error('Forward lost its own position or stole focus');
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
const backdrop=new Set(),props=new Map();
const overlay={id:'modal_overlay',classList:{add:(...cs)=>cs.forEach(c=>backdrop.add(c)),remove:(...cs)=>cs.forEach(c=>backdrop.delete(c))},style:{
  setProperty:(k,v)=>props.set(k,v),removeProperty:k=>props.delete(k)
}};
const modal={parentElement:overlay,inert:false,getClientRects:()=>visible?[{}]:[],classList:{
  contains:c=>cls.has(c),add:(...cs)=>cs.forEach(c=>cls.add(c)),remove:(...cs)=>cs.forEach(c=>cls.delete(c))
}};
const modCtx={document:{querySelector:s=>s==='#modal_overlay'?overlay:s.endsWith('.dm-animated-dialog')&&!cls.has('dm-animated-dialog')?null:modal},
  window:{matchMedia:()=>({matches:reduced}),getComputedStyle:()=>({opacity:'.4'}),setTimeout:fn=>callbacks.push(fn)},
  ui:{showModal:()=>{visible=true;},hideModal:()=>{visible=false;hideCount++;}}
};
vm.createContext(modCtx);vm.runInContext(source.slice(mBegin,mEnd),modCtx);
modCtx.showDnsModal('test',[]);if(!cls.has('dm-dialog-enter')||modal.inert)throw Error('dialog entrance did not start');
if(!backdrop.has('dm-backdrop-enter'))throw Error('dialog and backdrop must enter together');
modCtx.hideDnsModal();modCtx.hideDnsModal();
if(backdrop.has('dm-backdrop-enter')||!backdrop.has('dm-backdrop-leave')||props.get('--dm-backdrop-opacity')!=='.4')throw Error('early close must continue from the current shade opacity');
if(!modal.inert||!cls.has('dm-dialog-leave')||hideCount)throw Error('dialog dismissal did not prevent repeat clicks');
const nextTrigger={isConnected:true,disabled:false,focus(){this.restored=true;}};
overlay.contains=()=>false;
modCtx.document.activeElement=nextTrigger;
modCtx.showDnsModal('fresh',[]);for(const cb of callbacks.splice(0))cb();
if(!visible||modal.inert||hideCount)throw Error('old dismissal closed a new dialog');
modCtx.hideDnsModal();for(const cb of callbacks.splice(0))cb();
if(visible||modal.inert||hideCount!==1||backdrop.size||props.size||!nextTrigger.restored)throw Error('dialog did not close at animation end');
reduced=true;modCtx.showDnsModal('reduced',[]);
if(cls.has('dm-dialog-enter'))throw Error('dialog ignores reduced motion');
modCtx.hideDnsModal();if(visible||hideCount!==2||callbacks.length)throw Error('reduced-motion close must not wait');
for(const part of ['--dm-motion-panel:','--dm-motion-control:',':not(#dm-page-title)','dm-section-load-track','content-visibility 1.64s allow-discrete']){
  if(!source.includes(part))throw Error('missing motion contract: '+part);
}
const motionDuration=(name)=>Number((source.match(new RegExp('--dm-motion-'+name+':([0-9]*\\.[0-9]+)s'))||[])[1]);
if(!(motionDuration('panel')>=1.27&&motionDuration('panel')<=1.30&&motionDuration('control')<motionDuration('panel')))throw Error('route must settle gently and controls must respond sooner');
const motionMs=(name)=>Math.round(Number(source.match(new RegExp(name+' ([0-9]*\\.[0-9]+)s'))?.[1])*1000);
for(const [name,actual] of [['dm-route-switch',modCtx.dmRouteMotionMs],['dm-dialog-in',modCtx.dmDialogEnterMs],
  ['dm-shade-in',modCtx.dmDialogEnterMs],['dm-dialog-out',modCtx.dmDialogExitMs],['dm-shade-out',modCtx.dmDialogExitMs],
  ['dm-readable-leave',modCtx.dmFeedbackExitMs],['dm-notice-collapse',modCtx.dmFeedbackExitMs]]){
  if(motionMs(name)!==actual)throw Error('CSS and cleanup timers disagree: '+name);
}
console.log('Motion: stable route title, reduced-motion bypass and modal lifecycle OK');

const deleteSrc=source.slice(source.indexOf('function deleteCustomDns('),source.indexOf('function dnscryptCatalogBadge('));
if(!deleteSrc.includes('state[key].id===d.id')||!source.includes("customDnsNotice={type:'ok',id:r.id")||!source.includes("customDnscryptNotice={type:'ok',id:r.id"))throw Error('catalog success notices must refer to the current record');

const catalogStart=source.indexOf('function loadCatalog(root');
const catalogEnd=source.indexOf('function showLog(root',catalogStart);
if(catalogStart<0||catalogEnd<0)throw Error('catalog loader missing');
(async()=>{
  for(const selector of ['#dm-catalog-country','#dm-catalog-sort'])for(const mode of ['success','failure','manual-focus','other-route']){
    const body={},oldSelect={},external={};let focused='',current=oldSelect,route='catalog';
    const title={tagName:'H1',focus:o=>{if(!o.preventScroll)throw Error('heading restored with scroll');focused='title';}};
    const country={focus:o=>{if(!o.preventScroll)throw Error('select restored with scroll');focused='country';}};
    const root={querySelector:s=>s===selector?current:title};
    const ctx={state:{pageNotice:{},category:'all',catalogProtocol:'doh',catalogCountry:'all',catalogSort:'default',offset:0,limit:18},document:{activeElement:oldSelect,body},window:{dmCurrentRoot:root,dmState:{engine_installed:1,doh:'yes'}},
      renderCatalog(_root,arrival){current=arrival?country:null;if(ctx.document.activeElement===oldSelect)ctx.document.activeElement=body;},
      rootAlive:()=>true,currentRoute:()=>route,catalogCategory:()=>'all',
      callCatalog:()=>Promise.resolve().then(()=>{if(mode==='failure')throw Error('RPC failed');if(mode==='manual-focus')ctx.document.activeElement=external;if(mode==='other-route')route='log';return {ok:true};}),
      withRpcError:(_prefix,err)=>err.message
    };
    vm.createContext(ctx);vm.runInContext(source.slice(source.indexOf('// dnsproxy measurements are scoped'),source.indexOf('function dnsproxyCatalogItem')),ctx);
    vm.runInContext(source.slice(source.indexOf('function catalogEngine(st){'),source.indexOf('function catalogContextCurrent('))+source.slice(source.indexOf('function catalogSelectorFor('),source.indexOf('function catalogSortControl('))+source.slice(catalogStart,catalogEnd),ctx);
    await ctx.loadCatalog(root,selector);
    if(focused!==({success:'country',failure:'title'}[mode]||''))throw Error('catalog focus: '+mode+' -> '+focused);
  }
  console.log('Catalog filter reload: focus restored without stealing focus');
})().catch(err=>{console.error(err);process.exitCode=1;});
