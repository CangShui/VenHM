'use strict';
const fs = require('node:fs'), path = require('node:path'), vm = require('node:vm');
const assert = require('node:assert/strict');
const { stripTypeScriptTypes } = require('node:module');
const root = path.join(__dirname, '..');
const log = path.join(root, 'logs', 'reader-ui-preferences-cases.log');
fs.mkdirSync(path.dirname(log), { recursive: true });
fs.writeFileSync(log, '[请求到达] TraceID=reader-ui-preferences 外观、宽屏与批量收藏回归\n');
const read = f => fs.readFileSync(path.join(root, f), 'utf8');
const clean = s => s.replace(/^import .*;\r?\n/gm, '').replace(/\bexport /g, '');
function load(source, type, env = {}) {
  return vm.runInNewContext(stripTypeScriptTypes(clean(source), { mode: 'transform' }) +
    `\n${type};`, env);
}

async function appearance() {
  let pref = 'system', fail = false;
  const applied = [], audit = [];
  const A = load(read('entry/src/main/ets/foundation/AppAppearance.ets'), 'AppAppearance', {
    ConfigurationConstant: { ColorMode: { COLOR_MODE_DARK: 0, COLOR_MODE_LIGHT: 1, COLOR_MODE_NOT_SET: -1 } },
    Settings: { getString: () => pref, setString: async (_, value) => {
      if (fail) throw Error('fixture write'); pref = value;
    } },
    AppContext: { context: { getApplicationContext: () => ({ setColorMode: mode => applied.push(mode) }) } },
    Log: { audit: (...args) => audit.push(args) }
  });
  assert.equal(A.current(), 'system');
  await A.select('dark'); assert.equal(A.current(), 'dark'); assert.equal(applied.at(-1), 0);
  fail = true;
  await assert.rejects(A.select('light')); assert.equal(A.current(), 'dark');
  assert.deepEqual(applied, [0, 1, 0]); assert.match(audit.at(-1)[1], /保存未完成/);
  fail = false; await A.select('system'); assert.equal(applied.at(-1), -1);
  const normal = JSON.parse(read('entry/src/main/resources/base/element/color.json')).color;
  const dark = JSON.parse(read('entry/src/main/resources/dark/element/color.json')).color;
  assert.deepEqual(normal.map(x => x.name), dark.map(x => x.name));
  assert.notEqual(normal.find(x => x.name === 'ven_page').value, dark.find(x => x.name === 'ven_page').value);
}

function responsive() {
  const L = load(read('entry/src/main/ets/components/UiLayout.ets'), 'UiLayout');
  for (const [w, columns, wide] of [[0, 3, false], [310, 2, false], [360, 3, false], [840, 7, true], [1600, 8, true]]) {
    assert.equal(L.coverColumns(w), columns);
    assert.equal(L.wide(w), wide);
    assert.equal(L.grid(L.coverColumns(w)).split(' ').length, columns);
  }
}

async function bookshelf() {
  const calls = [], toasts = [], audits = [];
  const rows = [{ title:'Beta 卷', subtitle:'北', sourceKey:'a', id:'1' },
    { title:'Alpha', subtitle:'南', sourceKey:'b', id:'1' },
    { title:'Archive', subtitle:'南', sourceKey:'a', id:'2' }];
  const raw = read('entry/src/main/ets/features/BookshelfView.ets');
  const s = raw.split('  @Builder')[0] + '}';
  const Shelf = load(s.replace(/@Component\s*|@State\s*|@Prop\s*|@Watch\('[^']+'\)\s*/g, '')
    .replace('struct BookshelfView', 'class BookshelfView'), 'BookshelfView', {
    FavoritesDao:{
      batchMove:async (...v)=> { calls.push(['move',...v]);return 1 },
      batchDelete:async (...v)=> { calls.push(['remove',...v]); }
    },
    promptAction:{showToast:t=>toasts.push(t.message)},Log:{audit:(...v)=>audits.push(v)}
  });
  const p = new Shelf();
  p.reloadFavorites = async () => {};
  p.favorites = rows; p.folders = [{name:''},{name:'Later'}]; p.selecting = true;
  p.comicTap(rows[0],false);p.comicTap(rows[1],false);
  assert.equal(p.selection.length,2,'same comic ID from distinct sources must be selected separately');
  p.beginTransfer('move');await p.runBatch('move');
  assert.equal(calls[0][1],'');assert.equal(calls[0][2],'Later');assert.equal(calls[0][3].length,2);
  assert.match(toasts[0],/1 部已在目标/);assert.equal(audits[0][0],audits[1][0]);
  p.shelfQuery='南';p.sortByName=true;assert.deepEqual(Array.from(p.filteredComics(rows),r=>r.title),['Alpha','Archive']);
  p.selecting=true;p.comicTap(rows[2],false);
  let confirm;
  p.getUIContext=()=>({showAlertDialog:dialog=>{confirm=dialog.secondaryButton.action}});
  p.confirmRemoveSelected();assert.equal(calls.length,1,'opening the prompt cannot remove');
  confirm();await Promise.resolve();assert.equal(calls[1][0],'remove');assert.equal(calls[1][2][0],rows[2]);
}

(async () => {
  for (const test of [appearance, responsive, bookshelf]) {
    await test();
    fs.appendFileSync(log, `[响应返回] TraceID=reader-ui-preferences PASS ${test.name}\n`);
  }
  console.log('PASS appearance, adaptive panes and bookshelf batch actions');
})().catch(error => {
  fs.appendFileSync(log, `[异常] TraceID=reader-ui-preferences ${error.stack}\n`);
  console.error(error); process.exitCode = 1;
});
