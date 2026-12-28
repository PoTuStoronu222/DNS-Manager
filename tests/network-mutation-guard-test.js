'use strict';
const fs=require('fs'),assert=require('node:assert/strict');
const {createFixture}=require('./ui-network-time-fixture.js');
const {make,test,results,eq,callsOf,crypt,hdp,dp}=createFixture(fs.readFileSync(process.argv[2],'utf8'));
(async()=>{
 const options=[
 ['U14733.9.button','Обновить формат журнала',crypt,'dc_log_upgrade',1],
 ['U14745.16.button','Большой · 10 000',crypt,'dc_cache_size',10000],
 ['U14770.36.button','Повторить применение',hdp,'browser_dns',1],
 ['U14725.36.switch','Записывать DNS-запросы',hdp,'hdp_query_log',1]];
 for(const [id,label,st,key,value] of options){
   for(const [name,lock] of [['busy',{busy:true,busySetting:'force'}],['job',{jobRunning:true}],['status error',{statusError:'fixture failure'}],['cache',{statusFromCache:true}]]){
    await test(id,label+' initial '+name,async()=>{const x=make({...st},lock);x.render();const b=x.button(label);assert(b&&b.disabled);b.click();eq(callsOf(x,'setting'),[]);});
   }
   for(const [name,change] of [['late status error',x=>{x.state.statusError='fixture';}],['late job',x=>{x.state.jobRunning=true;}],['late cache',x=>{x.state.statusFromCache=true;}],['root changed',x=>{x.ctx.window.dmCurrentRoot={};}],['late engine/snapshot change',x=>{x.ctx.window.dmState={...dp};}]]){
    await test(id,label+' '+name,async()=>{const x=make({...st});x.render();const b=x.button(label);assert(b&&!b.disabled);change(x);b.click();eq(callsOf(x,'setting'),[]);});
   }
   await test(id,label+' blocked error then fresh recovery, no duplicate, failure',async()=>{const x=make({...st},{statusError:'fixture'});x.render();assert(x.button(label).disabled);
     x.state.statusError='';x.render();const b=x.button(label);assert(b&&!b.disabled);b.click();eq(callsOf(x,'setting'),[['setting',key,value]]);const next=x.button(label);assert(next.disabled);next.click();eq(callsOf(x,'setting').length,1);await x.resolve({ok:false,error:'fixture refusal'});eq(x.state.settingMessageType,'error');x.render();assert(!x.button(label).disabled);
   });
 }
 await test('U14745.16.button','active cache size direct guard no action; stale size changed in place',()=>{const x=make({...crypt});x.render();let b=x.button('Расширенный · 4 096');assert(b.disabled);b.click();eq(callsOf(x,'setting'),[]);x.ctx.setSetting('dc_cache_size',4096,x.root,x.st);eq(callsOf(x,'setting'),[]);let next=x.button('Большой · 10 000');x.st.dc_cache_size=10000;next.click();eq(callsOf(x,'setting'),[]);});
 await test('U14770.36.button','browser retry no longer applicable after fresh loaded status; direct nochange',()=>{const x=make({...hdp});x.render();let b=x.button('Повторить применение');x.st.browser_dns_loaded=1;b.click();eq(callsOf(x,'setting'),[]);x.render();assert(!x.button('Повторить применение'));x.ctx.setSetting('browser_dns',1,x.root,x.st);eq(callsOf(x,'setting'),[]);});
 await test('U14725.36.switch','journal state changed in place → no implicit replay',()=>{const x=make({...hdp,hdp_query_log:0});x.render();const b=x.button('Записывать DNS-запросы');x.st.hdp_query_log=1;b.click();eq(callsOf(x,'setting'),[]);});
 await test('U14733.9.button','legacy format no longer valid after fresh state',()=>{const x=make({...crypt});x.render();const b=x.button('Обновить формат журнала');x.st.dc_query_log_format='ltsv';b.click();eq(callsOf(x,'setting'),[]);});
 for(const [name,lock] of [['jobRunning',{jobRunning:true}],['statusError',{statusError:'fixture'}],['busy',{busy:true}],['cached',{statusFromCache:true}]]){
   await test('U14387.14.button','watchdog save initial '+name,()=>{const x=make({...hdp,watchdog:1,watchdog_repair_cooldown:300},{...lock,watchdogCooldownDraft:10});x.render();const b=x.button('Сохранить настройки');assert(b&&b.style.display==='');assert(b.disabled);b.click();eq(callsOf(x,'watchdog'),[]);});
 }
 for(const [name,change] of [['late job',x=>{x.state.jobRunning=true;}],['late statusError',x=>{x.state.statusError='fixture';}],['engine changed',x=>{x.ctx.window.dmState={...dp};}],['cooldown changed',x=>{x.st.watchdog_repair_cooldown=600; }]]){
   await test('U14387.14.button','watchdog save '+name,()=>{const x=make({...hdp,watchdog:1,watchdog_repair_cooldown:300},{watchdogCooldownDraft:10});x.render();const b=x.button('Сохранить настройки');assert(b&&!b.disabled);change(x);b.click();eq(callsOf(x,'watchdog'),[]);});
 }
 await test('U14387.14.button','watchdog invalid draft/nochange/actual apply + pending duplicate failure recovery',async()=>{
   const x=make({...hdp,watchdog:1,watchdog_repair_cooldown:300},{watchdogCooldownDraft:4});x.render();let b=x.button('Сохранить настройки');b.click();eq(callsOf(x,'watchdog'),[]);eq(x.state.settingMessageType,'error');
   x.state.watchdogCooldownDraft=5;x.render();b=x.button('Сохранить настройки');eq(b.style.display,'none');b.attrs.click.call(b,{});eq(callsOf(x,'watchdog'),[]);
   x.state.watchdogCooldownDraft=10;x.render();b=x.button('Сохранить настройки');assert(!b.disabled);b.click();eq(callsOf(x,'watchdog'),[['watchdog','repair_cooldown',600]]);assert(x.button('Сохраняю…').disabled);await x.resolve({ok:false,error:'fixture refusal'});eq(x.state.settingMessageType,'error');x.render();assert(!x.button('Сохранить настройки').disabled);x.button('Сохранить настройки').click();await x.resolve({ok:true});eq(x.state.watchdogCooldownDraft,null);eq(x.state.settingMessageType,'ok');
 });
 await test('U14657.14.button','read-only diagnostic remains usable on status error',async()=>{const x=make({...hdp},{statusError:'fixture'});x.render();const b=x.button('Проверить'),inp=x.panel().querySelector('[aria-label="Домен или IP-адрес"]');assert(!b.disabled);inp.value='fixture.test';inp.on.input();b.click();eq(callsOf(x,'diagnose'),[['diagnose','fixture.test','A']]);await x.resolve({ok:true,qtype:'A',outcome:'nxdomain'});assert.match(x.panel().textContent,/NXDOMAIN/);});
 if(process.argv[3])fs.writeFileSync(process.argv[3],JSON.stringify(results,null,2));for(const r of results)console.log(r.result,r.id,r.scenario,r.detail);
 console.log('TOTAL',results.length,results.reduce((a,r)=>(a[r.result]=(a[r.result]||0)+1,a),{}));
 if(results.some(r=>r.result==='FAIL'))process.exitCode=1;
})().catch(e=>{console.error(e);process.exitCode=1});
