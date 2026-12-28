'use strict';
const fs=require('fs'),assert=require('node:assert/strict');
const {createFixture}=require('./ui-network-time-fixture.js');
const {make,test,results,eq,callsOf,crypt,hdp,dp}=createFixture(fs.readFileSync(process.argv[2],'utf8'));
(async()=>{
 const fresh=()=>({ok:true,ntp_servers:'162.159.200.1 162.159.200.123'});
 const preset=x=>x.panel().querySelector('[data-dm-ntp-preset="nist_ip"]');
 const blocked=async(x)=>{preset(x).click();assert.equal(callsOf(x,'ntp').length,0);};
 for(const [name,st,lock] of [
   ['other mutation',fresh(),{busy:true,busySetting:'force'}],['job running',fresh(),{jobRunning:true}],['status error',fresh(),{statusError:'fixture failure'}],['cached',fresh(),{statusFromCache:true}],
   ['busy setting',fresh(),{busySetting:'other'}],['missing success',{ntp_servers:''},{}],['failed status',{ok:false,ntp_servers:''},{}],['malformed servers',{ok:true,ntp_servers:3},{}],['missing servers',{ok:true},{}]
 ]) await test('U14855.54.button','initial '+name,async()=>{const x=make(st,lock,'time');x.render();assert(preset(x).disabled);await blocked(x);assert.match(x.panel().textContent,/Текущие серверы времени/);});
 for(const [name,change] of [
   ['late busy',x=>{x.state.busy=true;x.state.busySetting='force';}],['late job',x=>{x.state.jobRunning=true;}],['late readback error',x=>{x.state.statusError='fixture';}],['late cache',x=>{x.state.statusFromCache=true;}],['new snapshot',x=>{x.ctx.window.dmState={...fresh()};}],
   ['root replaced',x=>{x.ctx.window.dmCurrentRoot={};}],['route left',x=>{x.ctx.currentRoute=()=> 'network';}],['live current value changed',x=>{x.st.ntp_servers='129.6.15.28 129.6.15.29 129.6.15.30 129.6.15.27 129.6.15.26';}]
 ]) await test('U14855.54.button',name,async()=>{const x=make(fresh(),{},'time');x.render();assert(!preset(x).disabled);change(x);await blocked(x);});
 await test('U14855.54.button','fresh confirmed current preset nochange; another pending one call, failure retry, success',async()=>{
   const x=make(fresh(),{},'time');x.render();const active=x.panel().querySelector('[data-dm-ntp-preset="cf_ip"]');assert.equal(active.attrs['aria-pressed'],'true');active.click();assert.equal(callsOf(x,'ntp').length,0);preset(x).click();eq(callsOf(x,'ntp'),[['ntp','nist_ip']]);assert(x.state.busy&&preset(x).disabled);preset(x).click();assert.equal(callsOf(x,'ntp').length,1);await x.resolve({ok:false,error:'fixture refusal'});assert(!preset(x).disabled&&x.state.timeNoticeType==='error');preset(x).click();await x.resolve({ok:true});assert.equal(x.state.timeNoticeType,'ok');eq(callsOf(x,'refresh'),[['refresh']]);
 });
 await test('U14855.54.button','cached/error recovery with fresh empty servers and actual NTP request (no engine required)',async()=>{
   const x=make({ok:true,ntp_servers:''},{statusFromCache:true,statusError:'fixture'},'time');x.render();assert(preset(x).disabled);await blocked(x);
   x.state.statusFromCache=false;x.state.statusError='';x.render();assert(!preset(x).disabled);preset(x).click();eq(callsOf(x,'ntp'),[['ntp','nist_ip']]);await x.reject('fixture transport');assert(!x.state.busy&&x.state.timeNoticeType==='error');
 });
 if(process.argv[3])fs.writeFileSync(process.argv[3],JSON.stringify(results,null,2));for(const r of results)console.log(r.result,r.id,r.scenario,r.detail);
 console.log('TOTAL',results.length,results.reduce((a,r)=>(a[r.result]=(a[r.result]||0)+1,a),{}));
 if(results.some(r=>r.result==='FAIL'))process.exitCode=1;
})().catch(e=>{console.error(e);process.exitCode=1});
