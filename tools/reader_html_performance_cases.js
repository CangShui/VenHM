'use strict';
const fs = require('node:fs'), path = require('node:path'), vm = require('node:vm');
const assert = require('node:assert/strict');
const root = path.resolve(__dirname, '..');
const log = path.join(root, 'logs/reader-html-performance.log');
fs.mkdirSync(path.dirname(log), { recursive: true });
fs.writeFileSync(log, 'TraceID=reader-html 请求到达：真实HTML引擎，离线缩略图结构；无网络/账号\n');
const raw = fs.readFileSync(path.join(root, 'entry/src/main/resources/rawfile/html_engine.js'), 'utf8');
const context = vm.createContext({ sendMessage: () => null, counts: { parse: 0, match: 0 } });
vm.runInContext(raw.replace('function parseSelector(selector) {', 'function parseSelector(selector) { counts.parse++;')
  .replace('function matchCompound(node, compound) {', 'function matchCompound(node, compound) { counts.match++;'), context);
const send = context.sendMessage;
const html = '<div id="gdt">' + Array.from({ length: 500 }, (_, i) =>
  `<section class="gdtm"><a href="/${i}"><img src="${i}.jpg"></a></section>`).join('') + '</div>';
send({ method: 'html', function: 'parse', key: 1, data: html });
let count = 0;
function test(name, body) {
  body();count++;
  fs.appendFileSync(log, `TraceID=reader-html 响应返回 PASS ${name}\n`);
}
try {
  test('a full document query compiles the selector once, not once per node', () => {
    context.counts.parse = 0;
    const result = send({ method: 'html', function: 'querySelectorAll', key: 1, query: 'div#gdt .gdtm > a > img' });
    assert.equal(result.length, 500);assert.equal(context.counts.parse, 1);
  });
  test('querySelector stops after its first matching descendant', () => {
    context.counts.match = 0;context.counts.parse = 0;
    assert.notEqual(send({ method: 'html', function: 'querySelector', key: 1, query: 'img' }), null);
    assert.equal(context.counts.parse, 1);assert.ok(context.counts.match <= 4);
  });
  test('groups, scoped queries, sibling combinators and not selectors keep their meaning', () => {
    const section = send({ method: 'html', function: 'querySelector', key: 1, query: 'section' });
    assert.equal(send({ method: 'html', function: 'dom_querySelectorAll', key: section, doc: 1, query: 'a > img' }).length, 1);
    assert.equal(send({ method: 'html', function: 'querySelectorAll', key: 1,
      query: 'section + section, section:not(.gdtm)' }).length, 499);
  });
  test('reading images show a loading indicator for both natural and fixed heights', () => {
    const image = fs.readFileSync(path.join(root, 'entry/src/main/ets/components/ComicWidgets.ets'), 'utf8');
    assert.match(image, /} else \{\s*LoadingProgress\(\)/);
    assert.doesNotMatch(image, /else if \(!this\.naturalHeight\)/);
  });
  test('device debug builds optimize the interpreter while retaining debug symbols', () => {
    const cmake = fs.readFileSync(path.join(root, 'entry/src/main/cpp/CMakeLists.txt'), 'utf8');
    assert.match(cmake, /target_compile_options\(quickjs PRIVATE "\$<\$<CONFIG:Debug>:-O2>"\)/);
  });
  test('disabled info logs do not cross the native bridge; warnings and data calls still do', () => {
    const messages = [];
    const shim = vm.createContext({ __nativeSendMessage: m => { messages.push(m);return 42; } });
    vm.runInContext(fs.readFileSync(path.join(root, 'entry/src/main/resources/rawfile/sendmessage_shim.js'), 'utf8'), shim);
    assert.equal(shim.sendMessage({ method: 'log', level: 'info', title: 'HtmlAudit' }), null);
    assert.equal(messages.length, 0);
    assert.equal(shim.sendMessage({ method: 'log', level: 'warn' }), 42);
    assert.equal(shim.sendMessage({ method: 'log', level: 'error' }), 42);
    assert.equal(shim.sendMessage({ method: 'load_data' }), 42);
    assert.equal(messages.length, 3);
  });
  test('source continuations yield between jobs while retaining the separate runaway deadline', () => {
    const native = fs.readFileSync(path.join(root, 'entry/src/main/cpp/napi_init.cpp'), 'utf8');
    assert.match(native, /kMainEntryBudget = std::chrono::seconds\(5\)/);
    assert.match(native, /kMainDrainSlice = std::chrono::milliseconds\(4\)/);
    const gate = native.slice(native.indexOf('bool MainJobGate('), native.indexOf('void FinishDeferredDestroy('));
    assert.match(gate, /now\(\) >= g_main_budget\.slice_deadline/);
    assert.doesNotMatch(gate, /RejectDeferred|JS_SetInterruptHandler|RecoverInterruptedCalls/);
  });
  send({ method: 'html', function: 'dispose', key: 1 });
  console.log(`PASS ${count} online reader HTML workload/indicator/build contracts; not device FPS proof.`);
} catch (error) {
  fs.appendFileSync(log, `TraceID=reader-html 异常 ${error.stack}\n`);throw error;
}
