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
