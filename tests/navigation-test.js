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
