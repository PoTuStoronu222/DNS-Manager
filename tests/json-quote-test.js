'use strict';
const fs=require('fs');
const {execFileSync}=require('child_process');
const backend=fs.readFileSync(process.argv[2],'utf8');
const match=backend.match(/^json_quote\(\) \{[\s\S]*?^\}/m);
if(!match) throw Error('json_quote not found');
const cases=['', 'plain', 'aZ09_./:@+-', 'space value', 'русский', '"quotes"', String.raw`one\two\\three`, 'a\tb\rc\nd', 'trailing\n\n', '\nfirst'];
for(const value of cases){
  const actual=execFileSync('sh',['-c',match[0]+'\njson_quote "$1"','quote-test',value],{encoding:'utf8'});
  const expected=JSON.stringify(value.replace(/\r/g,' ').replace(/\n$/,''));
  if(actual!==expected)throw Error('Incorrect JSON escaping for '+JSON.stringify(value)+': '+actual+' != '+expected);
}
console.log('OK: backend JSON quoting preserves special characters');
