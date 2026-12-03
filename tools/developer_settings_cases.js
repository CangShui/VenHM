'use strict';
// Developer-tool entry placement contracts; source inspection only.
const fs = require('node:fs');
const path = require('node:path');
const assert = require('node:assert/strict');
const root = path.resolve(__dirname, '..');
const read = p => fs.readFileSync(path.join(root, p), 'utf8');
let count = 0;
function test(name, body) {
  body();
  count++;
  console.log(`PASS ${name}`);
}
function between(text, start, end) {
  const a = text.indexOf(start);
  const b = text.indexOf(end, a + start.length);
  assert.ok(a >= 0 && b > a, `missing range ${start}`);
  return text.slice(a, b);
}

test('Settings exposes diagnostics under About only in debug builds', () => {
  const settings = read('entry/src/main/ets/features/SettingsView.ets');
  const about = between(settings, "this.groupHeader('关于')", "}.width('100%').backgroundColor(UiTheme.surface)");
  assert.match(about, /title: '开发者设置'/);
  assert.match(about, /if \(BuildProfile\.DEBUG\)[\s\S]*subtitle: '诊断与自检'/);
  assert.match(about, /pages\/UsabilityPage/);
});

test('developer page is titled as developer settings rather than a history-only entry', () => {
  const page = read('entry/src/main/ets/pages/UsabilityPage.ets');
  assert.match(page, /title: '开发者设置'/);
  assert.match(page, /subtitle: '调试、自检与验收工具'/);
  assert.doesNotMatch(page, /title: '离线可用性验收'/);
});

test('history page no longer owns an offline/debug entry', () => {
  const history = read('entry/src/main/ets/pages/HistoryPage.ets');
  assert.doesNotMatch(history, /离线验收/);
  assert.doesNotMatch(history, /openOfflineCheck/);
  assert.doesNotMatch(history, /pages\/UsabilityPage/);
});

test('source manager no longer owns a runtime self-test action', () => {
  const manager = read('entry/src/main/ets/pages/SourceManagerPage.ets');
  assert.doesNotMatch(manager, /重新自检/);
  assert.doesNotMatch(manager, /JsEngine\.evaluate/);
});

test('all diagnostic groups live in the developer page', () => {
  const page = read('entry/src/main/ets/pages/UsabilityPage.ets');
  for (const label of ['离线逻辑与对话框', '联网与公开模板诊断', 'CLI 本机验收',
    '离线样本与阅读进度', '启动源自检', '运行深度源矩阵', '运行历史逻辑回归',
    '运行收藏夹逻辑回归', '运行本机图片HTTP回归']) {
    assert.ok(page.includes(label), label);
  }
});

test('only SettingsView routes to the developer page', () => {
  const files = [];
  function walk(dir) {
    for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
      const full = path.join(dir, entry.name);
      if (entry.isDirectory()) { walk(full); }
      else if (entry.name.endsWith('.ets')) { files.push(full); }
    }
  }
  walk(path.join(root, 'entry/src/main/ets'));
  const routeOwners = files.filter(file => fs.readFileSync(file, 'utf8').includes("pages/UsabilityPage"))
    .map(file => path.relative(root, file).replace(/\\/g, '/'));
  assert.deepEqual(routeOwners, ['entry/src/main/ets/features/SettingsView.ets']);
});

test('developer page remains registered in the route table', () => {
  const pages = JSON.parse(read('entry/src/main/resources/base/profile/main_pages.json'));
  assert.ok(pages.src.includes('pages/UsabilityPage'));
});

console.log(`PASS ${count} developer-settings placement contracts; source only, no UI render or device claim.`);
