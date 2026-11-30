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
