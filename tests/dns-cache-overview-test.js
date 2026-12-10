'use strict';
const fs=require('node:fs'),vm=require('node:vm'),assert=require('node:assert/strict');
const src=fs.readFileSync(process.argv[2],'utf8');
const parts=src.match(/function dnsCacheComponent[\s\S]*?(?=function renderOverview)/);
assert.ok(parts,'dashboard cache component missing');
const ctx={badge:(kind,text)=>({kind,text}),componentItem:(title,status,details)=>({title,status,details})};
vm.createContext(ctx);
vm.runInContext(parts[0],ctx);
const render=ctx.dnsCacheComponent;
const crypt={dnscrypt_engine:'dnscrypt-proxy2',dc_cache:1,dc_cache_size:4096};
assert.equal(render({dnsmasq_cache_size:'1000'}).status.text,'Лимит: 1000 записей');
assert.equal(render({dnsmasq_cache_size:'1000'}).details,'');
for(const n of [0,5]){
  const stock=render({dnsmasq_cache_size:'1000',dnsmasq_cache_evicted:n});
  assert.equal(stock.status.text,'Лимит: 1000 записей');
  assert.match(stock.details,new RegExp('Вытеснено до истечения TTL: '+n+' с последнего сброса кэша'));
}
assert.equal(render({dnsmasq_cache_size:'1000',dnsmasq_cache_inserted:247}).details,'');
assert.equal(render({dnsmasq_cache_size:'1000',dnsmasq_cache_evicted:'?'}).details,'');
assert.equal(render({dnsmasq_cache_size:'0'}).status.text,'выключен');
assert.equal(render({dnsmasq_cache_size:''}).status.text,'Лимит не прочитан');
assert.equal(render({...crypt,dnscrypt_cache_entries:'0'}).status.text,'0 / 4096 записей');
assert.equal(render({...crypt,dnscrypt_cache_entries:'129'}).status.text,'129 / 4096 записей');
assert.equal(render({...crypt,dc_cache:0,dnscrypt_cache_entries:'129'}).status.text,'выключен');
assert.equal(render(crypt).status.text,'Лимит: 4096 записей');
assert.equal(render({...crypt,dnscrypt_cache_entries:'4097'}).status.kind,'dm-muted');
assert.equal(render({...crypt,dnscrypt_cache_entries:'bad'}).status.kind,'dm-muted');
console.log('DNS cache overview: OK');
