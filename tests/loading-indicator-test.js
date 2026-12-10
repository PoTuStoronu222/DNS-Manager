'use strict';
const fs = require('fs'), vm = require('vm');
const src = fs.readFileSync(process.argv[2], 'utf8');
function extract(a, b) { const i = src.indexOf(a), j = src.indexOf(b, i); if (i < 0 || j < 0) throw Error('missing ' + a); return src.slice(i, j); }
const ctx = { E: (tag, attrs, children) => ({ tag, attrs, children }) };
vm.createContext(ctx);
vm.runInContext(extract('function btn(label,cls,fn,extra)', 'function row(label,node)'), ctx);
const pending = ctx.btn('Проверяю…', '', null, { disabled: true, busy: true });
const blocked = ctx.btn('Проверить', '', null, { disabled: true, busy: false });
if (!pending.attrs.class.includes('dm-pending') || pending.attrs['aria-busy'] !== 'true') throw Error('running button has no indicator');
if (blocked.attrs.class.includes('dm-pending') || blocked.attrs['aria-busy']) throw Error('disabled button appears to be running');
if (!src.includes('@media(prefers-reduced-motion:reduce)')) throw Error('reduced motion not supported');
console.log('loading indicators: OK');
const overview=extract('function renderOverview(root,st){','function resolverRows(st,root){');
if(overview.includes("card('Общий набор'")||!overview.includes('e.appendChild(statusCard)'))throw Error('dashboard pool card was not removed');
if(!overview.includes('dm-versions-scan')||!src.includes('@keyframes dm-version-sweep'))throw Error('version check has no activity strip');
const meters=extract('function renderSystemCard(root){','/* The saved slot configuration');
if(meters.includes('old.replaceWith(')||!meters.includes('.style.width=values[i]'))throw Error('system meters must update without replacing the card');
const connectivity=extract('function pollConnectivity(root){','function startAutoStatus(root){');
if(!connectivity.includes('renderInternetStatus(root,false)')||!connectivity.includes('renderInternetStatus(root,!document.hidden)'))throw Error('connectivity check does not mark its start and finish');
if(!src.includes('.dm-system-card .dm-system-meter-track i{transition:none}'))throw Error('system meters ignore reduced motion');

const internet=extract('function internetStatusBadge(finished){','function renderInternetStatus(root,finished){');
const internetCtx={
  state:{internetPollBusy:true,internetCheck:{reachable:true,latency:'8.1'}},
  badge:(kind,text)=>({kind,text,classList:{add(){ }},setAttribute(){ }})
};
vm.createContext(internetCtx);
vm.runInContext(internet,internetCtx);
const last=internetCtx.internetStatusBadge(false);
if(last.kind!=='dm-ok'||last.text!=='8.1 мс · отвечает')throw Error('polling hid the last network reading');
internetCtx.state.internetCheck=null;
if(internetCtx.internetStatusBadge(false).text!=='нет данных')throw Error('first poll implies a result');
