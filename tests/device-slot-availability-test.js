'use strict';
const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm');
const source=fs.readFileSync('dns-manager-luci.sh','utf8');
function extract(name,next){const a=source.indexOf('function '+name+'('),b=source.indexOf('function '+next+'(',a);assert(a>=0&&b>a);return source.slice(a,b);}
class Node {
  constructor(tag,attrs={},children=[]){this.tag=tag;this.attrs=attrs||{};this.children=Array.isArray(children)?children:[children];this.checked=Object.hasOwn(this.attrs,'checked');this.disabled=Object.hasOwn(this.attrs,'disabled')?this.attrs.disabled!==false:false;this.value=this.attrs.value;this.handlers={};}
  getAttribute(k){return this.attrs[k]??null;} addEventListener(k,f){this.handlers[k]=f;} appendChild(n){this.children.push(n);} set innerHTML(v){this.children=[];}
  get text(){return this.children.map(x=>x instanceof Node?x.text:String(x||'')).join(' ');}
  get textContent(){return this.children.map(x=>x instanceof Node?x.textContent:String(x||'')).join('');}
  querySelectorAll(sel){const result=[];for(const c of this.children){if(!(c instanceof Node))continue;if((c.attrs.class||'').split(' ').includes(sel.split('.').at(-1)))result.push(c);result.push(...c.querySelectorAll(sel));}return result;}
  querySelector(sel){return this.querySelectorAll(sel)[0];}
}
const rev='a'.repeat(64), mac='02:00:00:00:00:01', urls=Array.from({length:6},(_,i)=>'https://dns'+(i+1)+'.example/dns-query');
const dp={ok:true,dnscrypt_engine:'dnsproxy',dnsproxy_running:1,dnsproxy_revision:rev,dnsproxy_servers:urls,dnsproxy_routes:[]};
function fixture(st,assigned='',extra={}){
 const panel=new Node('section'),root={querySelector:s=>s==='#dm-devices'?panel:null};
 const state={pageNotice:{},...extra};const window={dmState:st,dmLanDevices:{ok:true,devices:[{mac,assigned_slots:assigned,source:'DHCP'}]}};let sends=[];
 const E=(tag,attrs,children)=>new Node(tag,attrs,children);
 const ctx=vm.createContext({state,window,E,card:(title,content)=>E('card',{},content),btn:(label,cls,fn,opts={})=>{const b=E('button',{class:cls,disabled:!!opts.disabled},label);b.click=fn;return b;},deviceListHead:()=>E('header'),foldSection:(id,head,body)=>body,searchableLanRows:(ds,rows)=>E('section',{},rows),managedFeedback:()=>null,saveDeviceDns:(id,c)=>sends.push(c.querySelectorAll('input.dm-device-dns-checkbox').filter(x=>x.checked&&x.getAttribute('data-available')==='1').map(x=>x.value).join(','))});
 vm.runInContext(extract('dnsEnginePresentation','renderOverviewLoading')+extract('dnsproxyLabel','dnsproxyAction')+extract('dnsproxyRouteRows','dnsproxyRoutes')+extract('renderDeviceDns','watchdogSlotResult'),ctx);ctx.renderDeviceDns(root,st);
 return {state,window,sends,panel,save:panel.querySelector('.dm-device-dns-save'),options:panel.querySelectorAll('.dm-device-dns-option-name'),inputs:panel.querySelectorAll('input.dm-device-dns-checkbox'),control:panel.querySelector('.dm-device-dns-options')};
}
let f=fixture(dp);assert.equal(f.options.length,6);assert(f.options.every((n,i)=>n.text.includes('dns'+(i+1)+'.example')&&n.text.includes('недоступен устройствам')));assert(f.inputs.every(n=>n.disabled));assert(f.save.disabled);f.save.click();assert.equal(f.sends.length,0);
f=fixture({...dp,dnsproxy_routes:['1|1|1|']});assert(!f.inputs[0].disabled);assert(!Object.hasOwn(f.inputs[0].attrs,'disabled'));assert(!Object.hasOwn(f.inputs[0].attrs,'checked'));assert(f.inputs.slice(1).every(n=>n.disabled&&Object.hasOwn(n.attrs,'disabled')));assert(f.save.disabled);f.inputs[0].checked=true;f.control.handlers.change();assert(!f.save.disabled);f.save.click();assert.deepEqual(f.sends,['1']);f.inputs[0].checked=false;f.control.handlers.change();assert(f.save.disabled);
f=fixture({...dp,dnsproxy_servers:urls.slice(0,1),dnsproxy_routes:['1|1|1|']},'1');assert.equal(f.options[1].text,'Слот пуст');assert(f.save.disabled);f.inputs[0].checked=false;f.control.handlers.change();assert(!f.save.disabled);f.save.click();assert.deepEqual(f.sends,['']);
f=fixture(dp,'2');assert(f.inputs[1].disabled&&f.inputs[1].checked);assert(Object.hasOwn(f.inputs[1].attrs,'disabled')&&Object.hasOwn(f.inputs[1].attrs,'checked'));assert(!f.save.disabled);f.save.click();assert.deepEqual(f.sends,['']);
f=fixture({...dp,dnsproxy_routes:['1|1|1|']},'1,2');assert(!f.save.disabled);f.save.click();assert.deepEqual(f.sends,['1']);
const hdp={ok:true,dnscrypt_engine:'https-dns-proxy',doh:'yes',slots:[{slot:'1',id:'one',port:5053,name:'First'},{slot:'2',id:'two',name:'Second'}]};
f=fixture(hdp,'1');assert.equal(f.options[0].text,'First');assert.equal(f.options[1].text,'Second · недоступен');assert.equal(f.options[2].text,'Слот пуст');assert(f.save.disabled);f.inputs[0].checked=false;f.control.handlers.change();assert(!f.save.disabled);f.save.click();assert.deepEqual(f.sends,['']);
for(const [st,extra] of [[{...dp,dnsproxy_running:0},{}],[{...dp,dnsproxy_running:null},{}],[{...dp,dnsproxy_revision:'bad'},{}],[{...dp,ok:false},{}],[dp,{statusError:'offline'}],[dp,{statusFromCache:true}],[dp,{deviceInventoryStale:true}],[dp,{busy:true}],[dp,{jobRunning:true}],[dp,{lanDevicesLoading:true}],[{...hdp,doh:'no'},{}]]){f=fixture(st,'1',extra);assert(f.save.disabled&&f.inputs.every(n=>n.disabled));f.save.click();assert.equal(f.sends.length,0);}
for(const [st,extra] of [[{...dp,dnsproxy_routes:['1|1|1|']},{busy:true}],[{...dp,dnsproxy_routes:['1|1|1|']},{jobRunning:true}],[{...dp,dnsproxy_routes:['1|1|1|']},{statusError:'offline'}],[{...dp,dnsproxy_routes:['1|1|1|'],dnsproxy_running:0},{}],[{...dp,dnsproxy_routes:['1|1|1|']},{deviceInventoryStale:true}],[hdp,{busy:true}]]){f=fixture(st,'1',extra);assert.equal(f.inputs[0].getAttribute('data-available'),'1');assert(f.inputs.every(n=>n.disabled&&Object.hasOwn(n.attrs,'disabled')));assert(f.save.disabled);f.save.click();assert.equal(f.sends.length,0);}
for(const st of [{ok:true,dnscrypt_engine:'dnscrypt-proxy2',dnscrypt_running:1},{ok:true,engine_installed:0},{ok:false,dnscrypt_engine:'unknown'}]){f=fixture(st);assert(!f.save);assert.equal(f.inputs.length,0);}
f=fixture({...dp,dnsproxy_routes:['1|1|1|']});f.inputs[0].checked=true;f.control.handlers.change();f.window.dmState={...f.window.dmState,dnsproxy_revision:'b'.repeat(64)};f.save.click();assert.equal(f.sends.length,0);
// Display-only atomic suffix: exact label text and unavailable marker remain unchanged.
for(const [servers,labels,ports] of [
 [['https://very-long-synthetic-host-label.example.test:443/dns-query','tls://resolver.example.test:853','h3://[2001:db8::53]:443/dns-query','udp://2001:db8::53','tls://resolver.example.test/path:853','https://resolver.example.test:99999/dns-query'],
  ['https://very-long-synthetic-host-label.example.test:443','tls://resolver.example.test:853','h3://[2001:db8::53]:443','udp://2001:db8::53','tls://resolver.example.test/path:853','https://resolver.example.test:99999'],[':443',':853',':443',null,null,null]],
 [['quic://resolver.example.test:853','udp://192.0.2.53:53','resolver.example.test:65535','https://resolver.example.test?x=:443','resolver.example.test:0','sdns://fixture'],
  ['quic://resolver.example.test:853','udp://192.0.2.53:53','resolver.example.test:65535','https://resolver.example.test?x=:443','resolver.example.test:0','DNS-штамп'],[':853',':53',':65535',null,null,null]]
]){
  f=fixture({...dp,dnsproxy_servers:servers,dnsproxy_routes:['1|1|1|','3|1|1|']});
  assert.deepEqual(f.options.map((n,i)=>n.textContent),labels.map((n,i)=>n+([0,2].includes(i)?'':' · недоступен устройствам')));
  assert.deepEqual(f.options.map(n=>n.querySelector('.dm-device-dns-port')?.textContent||null),ports);
  assert.deepEqual(f.inputs.map(n=>n.disabled),[false,true,false,true,true,true]);assert(f.save.disabled);assert.equal(f.sends.length,0);
}
console.log('PASS: all six filled, available vs unavailable vs empty, no change, clear stale/old, HTTPS, DNSCrypt/none/unknown, busy/status/stale revision locks');
