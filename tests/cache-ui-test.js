'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');

const source = fs.readFileSync(process.argv[2], 'utf8');
const start = source.indexOf('function cacheCard(root,st){');
const end = source.indexOf('function dnsPortCard(st,animate){', start);
assert(start >= 0 && end > start, 'cache controls not found');

const requests = [];
let feedback, settle;

function element(tag, attributes, children) {
  return {
    tag, attributes, children: children == null ? [] : [].concat(children),
    appendChild(child) { this.children.push(child); }
  };
}

const ctx = {
  state: {busy: false, jobRunning: false},
  window: {},
  E: element,
  btn(label, style, click, attrs) { return {...element('button', attrs, label), click}; },
  pendingSettingChoice: () => false,
  settingFeedback: () => null,
  setSettingFeedback(key, message, type) { feedback = {key, message, type}; },
  renderNetwork() {},
  callSetCache(size, ttl) {
    requests.push([size, ttl]);
    return new Promise(resolve => { settle = resolve; });
  },
  awaitSettingResult: result => Promise.resolve(result),
  refresh: () => Promise.resolve(),
  withRpcError: (message, error) => message + error,
};

vm.createContext(ctx);
vm.runInContext(source.slice(start, end), ctx);

function descendants(node) {
  return typeof node === 'object' && node ? [node, ...node.children.flatMap(descendants)] : [];
}

function control(card, startsWith) {
  const match = descendants(card).find(node => node.tag === 'button' && node.children[0].startsWith(startsWith));
  assert(match, 'missing cache control: ' + startsWith);
  return match;
}

(async () => {
  const base = {cache_total: 1200, cache_ttl: 37};
  let card = ctx.cacheCard({}, base);
  assert(descendants(card).some(node => node.children.includes('Текущее значение: 1200 записей')));
  assert(descendants(card).some(node => node.children.includes('Текущее значение: 37 сек.')));
  control(card, 'Расширенный').click();
  assert.deepEqual(requests, [[4096, 37]], 'size must preserve TTL');
  assert.equal(ctx.state.busy, true);

  card = ctx.cacheCard({}, base);
  assert.equal(control(card, 'Расширенный').attributes['aria-pressed'], 'true');
  assert.equal(control(card, '15 минут').attributes.disabled, true);
  control(card, '15 минут').click();
  assert.equal(requests.length, 1, 'no second RPC while apply is pending');
  settle({ok: true});
  await new Promise(setImmediate);
  assert.equal(feedback.type, 'ok');
  assert.equal(ctx.state.busy, false);
  assert.equal(ctx.state.cacheDraft, null);

  card = ctx.cacheCard({}, {cache_total: 4096, cache_ttl: 37});
  control(card, 'Расширенный').click();
  assert.equal(requests.length, 1, 'active choice must not send an RPC');
  control(card, '15 минут').click();
  assert.deepEqual(requests, [[4096, 37], [4096, 900]], 'TTL must preserve cache size');
  settle({ok: false, error: 'test failure'});
  await new Promise(setImmediate);
  assert.equal(feedback.type, 'error');
  assert.equal(ctx.state.busy, false);
  assert.equal(ctx.state.cacheDraft, null);
  console.log('DNS cache form: saved values, pending requests and failure recovery OK');
})().catch(err => { console.error(err); process.exitCode = 1; });
