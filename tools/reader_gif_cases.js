'use strict';
const fs = require('node:fs'), path = require('node:path'), vm = require('node:vm');
const assert = require('node:assert/strict');
const { stripTypeScriptTypes } = require('node:module');
const root = path.join(__dirname, '..');
const log = path.join(root, 'logs/reader-gif-cases.log');
const source = fs.readFileSync(path.join(root, 'entry/src/main/ets/components/ReaderGifPlayer.ets'), 'utf8')
  .replace(/^import .*;\r?\n/gm, '').replace('export class', 'class');
fs.mkdirSync(path.dirname(log), { recursive: true });
fs.writeFileSync(log, '[请求到达] TraceID=reader-gif-tests GIF帧时序、离屏取消与解码资源回归\n');
const tick = () => new Promise(resolve => setImmediate(resolve));

function fixture(options = {}) {
  let now = 0, number = 0;
  const timers = new Map(), decoded = [], displayed = [], releasedFrames = [], events = [];
  const decoder = {
    getDelayTimeList: async () => options.delays ?? [80, 180, 20],
    getImageProperty: async key => { assert.equal(key, 'loop'); return options.loop ?? '0'; },
    createPixelMap: async ({ index, desiredSize }) => {
      decoded.push([index, desiredSize]);
      if (options.gate) { await options.gate; }
      if (options.badFrame === index) { throw Error('decoder failure'); }
      const id = ++number;
      return { index, id, release: async () => { releasedFrames.push(id); } };
    },
    release: async () => { events.push('close-decoder'); }
  };
  const P = vm.runInNewContext(stripTypeScriptTypes(source, { mode: 'transform' }) + '\nReaderGifPlayer;', {
    Date: class extends Date { static now() { return now; } },
    setTimeout: (fn, ms) => { const id = ++number; timers.set(id, {fn, ms}); return id; },
    clearTimeout: id => { timers.delete(id); },
    fs: { OpenMode:{READ_ONLY:0}, open:async path=>{events.push(path);return {fd:12};},
      close:async file=>{assert.equal(file.fd,12);events.push('close-file');} },
    image: { PropertyKey:{GIF_LOOP_COUNT:'loop'}, createImageSource: value => {
      events.push(typeof value === 'number' ? 'decoder-file' : 'decoder-bytes');return decoder;
    } },
    Log: { audit: (trace, stage, detail) => { fs.appendFileSync(log, `TraceID=${trace} [${stage}] ${detail}\n`); },
      warn: () => {} }
  });
  const p = new P();
  return { p, timers, decoded, displayed, releasedFrames, events,
    start: data => p.start(data ?? { bytes: new ArrayBuffer(6) }, 400, 300, 'reader-gif-tests', f => displayed.push(f)),
    step: async () => {
      const [id, timer] = [...timers][0]; timers.delete(id); now += timer.ms; timer.fn(); await tick();
    } };
}

(async () => {
  const e = fixture(); e.start(); await tick();
  assert.equal([...e.timers.values()][0].ms, 80, 'hold the still first frame for its duration');
  assert.equal(e.decoded[0][1].width, 400, 'keep the existing bitmap decode cap');
  for (const delay of [180, 20, 80]) {
    await e.step(); assert.equal([...e.timers.values()][0].ms, delay);
  }
  assert.deepEqual(e.displayed.map(f => f.index), [1, 2, 0]);
  assert.deepEqual(e.releasedFrames, e.displayed.slice(0, 2).map(f => f.id));
  e.p.stop(); await tick();
  assert.equal(e.timers.size,0);
  assert.equal(e.releasedFrames.length,4,'all three displayed frames and the pending frame are retired');
  assert.deepEqual(e.events,['decoder-bytes','close-decoder']);

  let unblock;
  const late = fixture({ gate: new Promise(resolve => { unblock = resolve; }) });
  late.start({path:'/sandbox/PAGE.GIF'});await tick();
  late.p.stop();unblock();await tick();
  assert.equal(late.displayed.length,0);
  assert.equal(late.releasedFrames.length,1);
  assert.deepEqual(late.events,['/sandbox/PAGE.GIF','decoder-file','close-decoder','close-file']);

  const once = fixture({ loop:'1', delays:[100, 200] });once.start();await tick();await once.step();
  assert.deepEqual(once.displayed.map(f=>f.index),[1]);assert.equal(once.timers.size,0);
  assert.deepEqual(once.events,['decoder-bytes','close-decoder']);once.p.stop();
  const bad = fixture({ badFrame:1 });bad.start();await tick();
  assert.equal(bad.displayed.length,0);assert.equal(bad.timers.size,0);
  assert.deepEqual(bad.events,['decoder-bytes','close-decoder']);
  fs.appendFileSync(log,'[响应返回] TraceID=reader-gif-tests PASS 4 playback lifecycle cases\n');
  console.log('PASS 4 GIF playback lifecycle cases');
})().catch(error => { fs.appendFileSync(log,error.stack+'\n');console.error(error);process.exitCode=1; });
