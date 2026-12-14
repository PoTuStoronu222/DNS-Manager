'use strict';
const fs=require('node:fs');
const vm=require('node:vm');
const assert=require('node:assert/strict');
const text=fs.readFileSync(process.argv[2],'utf8');
const start=text.indexOf('var dmThemeWatch=null;');
const end=text.indexOf('function injectStyle(root){',start);
assert(start>=0&&end>start,'theme controller not found');
const make=(attrs={},bg='rgba(0, 0, 0, 0)',classes=[])=>({
  getAttribute:k=>attrs[k]??null,style:{backgroundColor:bg},classList:{contains:k=>classes.includes(k)}
});
const main=make();
const ctx={document:{getElementById:()=>main}};
vm.runInNewContext(text.slice(start,end),ctx);
const detect=(root,body,os)=>ctx.dmResolveTheme(root,body,{matches:os},n=>n.style);
assert.equal(detect(make({'data-argon-mode':'dark','data-darkmode':'false'}),make(),false),'dark');
assert.equal(detect(make({'data-argon-mode':'light'}),make({},'rgb(8, 8, 8)'),true),'light');
assert.equal(detect(make({'data-argon-mode':'normal'}),make(),true),'dark');
assert.equal(detect(make({'data-darkmode':'false'}),make(),true),'light');
assert.equal(detect(make({'data-bs-theme':'dark'}),make(),false),'dark');
assert.equal(detect(make(),make({'data-theme':'light'}),true),'light');
assert.equal(detect(make(),make({},undefined,['theme-dark']),false),'dark');
assert.equal(detect(make(),make({},'rgb(30, 30, 30)'),false),'dark');
assert.equal(detect(make(),make({},'rgb(245, 245, 245)'),true),'light');
assert.equal(detect(make(),make(),true),'dark');
assert.equal(detect(make(),make(),false),'light');
console.log('LuCI palette: explicit modes, system preference, legacy backgrounds');

const chrome=text.match(/var nestedShell='([^']+)'/)?.[1];
assert(chrome&&chrome.includes('[data-argon-mode]')&&chrome.includes('/argon/css/')&&chrome.includes('/material/'),'nested chrome is guarded by the target theme');
assert(chrome.includes(':has(>.main-left#mainmenu)')&&chrome.includes(':has(>.main-right>#maincontent .dm-dashboard)'),'only the mounted DNS Manager may suppress the native nested chrome');
const suppression=text.split('\n').find(x=>x.includes('css+=nestedShell'));
assert(suppression&&suppression.includes('>.main-left#mainmenu')&&suppression.includes('>.main-right>.darkMask')&&suppression.includes('{display:none!important}'),'sidebar and its click-blocking cover must both be suppressed');
console.log('LuCI navigation: native sidebar suppression scoped to Argon and Material');

assert.match(text,/background:var\(--dm-btn-bg\)!important;color:var\(--dm-btn-ink\)!important/,'theme gradients cannot cover the managed button background');
function luminance(hex){
  const rgb=hex.match(/../g).map(x=>parseInt(x,16)/255).map(x=>x<=.04045?x/12.92:((x+.055)/1.055)**2.4);
  return rgb[0]*.2126+rgb[1]*.7152+rgb[2]*.0722;
}
const dangerPairs=[...text.matchAll(/--dm-ui-danger:#([0-9a-f]{6});--dm-ui-danger-ink:#([0-9a-f]{6});--dm-ui-danger-edge:#[0-9a-f]{6};--dm-ui-danger-hover:#([0-9a-f]{6})/gi)];
assert.equal(dangerPairs.length,2,'light and dark warning palettes need explicit text, background and hover colors');
for(const [,bg,ink,hover] of dangerPairs){
  for(const surface of [bg,hover]){
    const [low,high]=[luminance(ink),luminance(surface)].sort((a,b)=>a-b);
    assert((high+.05)/(low+.05)>=4.5,'warning text remains readable on its normal and hover surfaces');
  }
}
console.log('LuCI palette: warning buttons keep readable text on opaque normal and hover backgrounds');

for(const kind of ['ok','bad','warn','off','muted']){
  const pairs=[...text.matchAll(new RegExp('--dm-status-'+kind+'-bg:#([0-9a-f]{6});--dm-status-'+kind+'-ink:#([0-9a-f]{6})','gi'))];
  assert.equal(pairs.length,2,'a status needs a readable background and text in each palette: '+kind);
  for(const [,bg,ink] of pairs){
    const [low,high]=[luminance(ink),luminance(bg)].sort((a,b)=>a-b);
    assert((high+.05)/(low+.05)>=4.5,'status text remains readable: '+kind);
  }
}
console.log('LuCI palette: all status badges contrast in light and dark modes');
