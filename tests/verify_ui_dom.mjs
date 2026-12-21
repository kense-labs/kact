#!/usr/bin/env node
// Headless KUI Build Console Verifier:
// 1. Fetches live HTML from `kact ui` (`GET /`), verifies KUI Design System invariants:
//    - Official Kense brand mark (`.kense-mark`), KUI controls (`data-kui-control="button"` / `field`),
//      Command Palette (`cmdk-modal`), KUI Confirm Modal (`confirm-modal`), KUI Toast (`kui-toast`),
//      and ZERO native browser alert() / prompt() / confirm() calls.
// 2. Compiles extracted `<script>` with `new Function(...)` (syntax verification).
// 3. Executes the live frontend script in a lightweight DOM runtime across ALL 12 views,
//    toggling Light/Dark theme, EN/ZH i18n, Command Palette, VM Creation Wizard, VM Clone Modal,
//    Import VM Modal, Stage Release Modal, Shortcuts Modal, and SVG Cross-Compile DAG renderer
//    with ZERO runtime exceptions.

import assert from 'node:assert/strict';

const url = process.argv[2];
if (!url) {
  console.error('Usage: node tests/verify_ui_dom.mjs http://127.0.0.1:<port>/');
  process.exit(2);
}

const res = await fetch(url);
assert.equal(res.status, 200, `expected HTTP 200 from ${url}, got ${res.status}`);
const html = await res.text();

// 1. Static KUI Design System & Product Spec checks
for (const marker of [
  'class="kense-mark"',
  'data-kui-control="button"',
  'data-kui-control="field"',
  'id="cmdk-modal"',
  'id="confirm-modal"',
  'id="kui-toast"',
  'id="top-prog"',
  'darwin-arm64',
  'darwin-x64',
  'win32-arm64',
  'win32-x64',
  'linux-arm64',
  'linux-x64',
]) {
  assert.ok(html.includes(marker), `HTML missing required KUI marker: ${marker}`);
}

const m = html.match(/<script>([\s\S]*?)<\/script>/);
assert.ok(m && m[1], 'HTML missing inline <script> block');
const scriptSrc = m[1];

// Zero native browser alert()/prompt()/confirm() dialogs allowed in KUI console
assert.equal(/\b(alert|prompt|confirm)\s*\(/.test(scriptSrc), false,
  'Forbidden native alert()/prompt()/confirm() call detected in web_build_console.k');

// 2. Syntax check
new Function(scriptSrc);

// 3. Minimal DOM harness to execute all 12 views & modals with live-shaped API fixtures
const elements = new Map();
function makeEl(id = '', tag = 'DIV') {
  const attrs = new Map();
  const classes = new Set();
  const el = {
    id,
    tagName: tag,
    value: '',
    checked: false,
    scrollWidth: 640,
    scrollHeight: 240,
    scrollLeft: 0,
    scrollTop: 0,
    style: {},
    _innerHTML: '',
    _textContent: '',
    get innerHTML() { return this._innerHTML; },
    set innerHTML(v) { this._innerHTML = String(v); },
    get textContent() { return this._textContent; },
    set textContent(v) { this._textContent = String(v); },
    get className() { return Array.from(classes).join(' '); },
    set className(v) { classes.clear(); String(v).split(/\s+/).filter(Boolean).forEach(c => classes.add(c)); },
    classList: {
      add: (...c) => c.forEach(x => classes.add(x)),
      remove: (...c) => c.forEach(x => classes.delete(x)),
      toggle: (c, force) => { if (force === undefined) { if (classes.has(c)) classes.delete(c); else classes.add(c); } else if (force) classes.add(c); else classes.delete(c); },
      contains: (c) => classes.has(c),
    },
    setAttribute: (k, v) => attrs.set(k, String(v)),
    getAttribute: (k) => attrs.get(k) ?? null,
    focus: () => {},
    getBoundingClientRect: () => ({ left: 10, top: 10, right: 200, bottom: 70, width: 190, height: 60 }),
    querySelectorAll: () => [],
  };
  if (id) elements.set(id, el);
  return el;
}

const knownIds = [
  'top-prog', 'conn-dot', 'tb-ram-txt', 'tb-ram-fill', 'tb-vm-chip', 'lang-txt', 'theme-btn',
  'nb-proj', 'nb-runs', 'nb-vms', 'sb-ram', 'sb-ram-bar', 'sb-swap', 'sb-disk',
  'dash-body', 'proj-body', 'wf-body', 'wf-proj-filter', 'builds-body', 'detail-body',
  'det-title', 'det-sub', 'det-run-sel', 'sse-chip', 'runners-body', 'vms-body',
  'envs-body', 'arts-body', 'art-target-filter', 'rel-body', 'cache-body', 'set-body',
  'kui-modal', 'kui-modal-box', 'kui-modal-title', 'kui-modal-body', 'kui-modal-foot',
  'confirm-modal', 'cfm-title', 'cfm-msg', 'cfm-ok-btn', 'cmdk-modal', 'cmdk-in', 'cmdk-list',
  'kui-toast', 'logs', 'log-cnt', 'dag-flow', 'dag-svg',
  'page-dashboard', 'page-projects', 'page-workflows', 'page-builds', 'page-detail',
  'page-runners', 'page-vms', 'page-envs', 'page-artifacts', 'page-releases', 'page-cache', 'page-settings',
];
for (const id of knownIds) makeEl(id);

const storage = new Map();
const sandbox = {
  window: {},
  localStorage: {
    getItem: (k) => storage.get(k) ?? null,
    setItem: (k, v) => storage.set(k, String(v)),
  },
  document: {
    documentElement: makeEl('html', 'HTML'),
    activeElement: null,
    getElementById: (id) => elements.get(id) || makeEl(id),
    querySelectorAll: () => [],
    addEventListener: () => {},
  },
  navigator: { clipboard: { writeText: async () => {} } },
  requestAnimationFrame: (fn) => fn(),
  setInterval: () => 1,
  setTimeout: () => 1,
  clearTimeout: () => {},
  fetch: async (path) => {
    const base = new URL(url);
    const full = new URL(path, base.origin).toString();
    return globalThis.fetch(full);
  },
  console,
  Date,
  Math,
  JSON,
  Set,
  Array,
  Number,
  String,
  RegExp,
  Promise,
  encodeURIComponent,
};
sandbox.window = sandbox;

// Bind exported functions onto sandbox so we can drive every view & modal
const runner = new Function(
  ...Object.keys(sandbox),
  `${scriptSrc}\nreturn { S, nav, toggleTheme, toggleLang, openCmdk, closeCmdk, openVmWizard, openCloneVmModal, openImportVmModal, openSnapModal, openStageReleaseModal, openKeysModal, openConfirm, closeModal, renderDetail, drawDagEdges, setVmView, selectAllTargets, selectPreset, refreshAll };`
);

const api = runner(...Object.values(sandbox));
await api.refreshAll(false);

// Inject a representative multi-stage run so Detail DAG + Logs + Timeline render fully
api.S.activeRunId = 1;
api.S.runDetail = {
  run: { id: 1, project: 'kstudio', version: '0.3.33', gitRef: 'main', mode: 'candidate', concurrency: 2, targets: 'darwin-arm64,win32-x64,linux-x64', status: 'succeeded', startedAtMs: 1000, finishedAtMs: 3200 },
  jobs: [
    { jobKey: 'darwin-arm64', targetId: 'darwin-arm64', stage: 0, runnerId: 'macos-local', needs: '', status: 'succeeded', startedAtMs: 1000, finishedAtMs: 1800 },
    { jobKey: 'cross-win32-x64', targetId: 'win32-x64', stage: 0, runnerId: 'krun-arm64', needs: '', status: 'succeeded', startedAtMs: 1000, finishedAtMs: 2100 },
    { jobKey: 'package-win32-x64', targetId: 'win32-x64', stage: 1, runnerId: 'win-x64', needs: 'cross-win32-x64', status: 'succeeded', startedAtMs: 2100, finishedAtMs: 3200 },
  ],
};
api.S.runLogs = [
  { seq: 1, tsMs: 1100, job: 'darwin-arm64', level: 'info', line: '[wave #1] dispatched 2 parallel job(s)' },
  { seq: 2, tsMs: 2200, job: 'package-win32-x64', level: 'warn', line: 'TCG emulation active' },
];

const pages = [
  'dashboard', 'projects', 'workflows', 'builds', 'detail',
  'runners', 'vms', 'envs', 'artifacts', 'releases', 'cache', 'settings',
];
for (const p of pages) {
  api.nav(p);
}

// Exercise interactive controls, theme, i18n, and all KUI modals
api.toggleTheme();
assert.equal(api.S.theme, 'dark', 'Theme toggle to dark failed');
api.toggleTheme();
assert.equal(api.S.theme, 'light', 'Theme toggle back to light failed');

api.toggleLang();
api.toggleLang();

api.setVmView('list');
api.setVmView('cards');
api.selectPreset('linux');
api.selectAllTargets(true);
assert.equal(api.S.selectedTargets.size, 6, 'Select All 6 targets failed');

api.openCmdk();
assert.ok(elements.get('cmdk-list').innerHTML.includes('Cross-Platform Build Center'), 'Cmd+K list missing Build Center');
api.closeCmdk();

api.openVmWizard();
assert.ok(elements.get('kui-modal-body').innerHTML.includes('wz-accel'), 'VM Wizard modal missing accel selector');
api.openCloneVmModal('krun-arm64');
assert.ok(elements.get('kui-modal-body').innerHTML.includes('cl-port'), 'VM Clone modal missing port input');
api.openImportVmModal();
api.openSnapModal('krun-arm64');
api.openStageReleaseModal();
api.openKeysModal();
api.openConfirm('Test', 'Confirm body', 'OK', () => {});
api.closeModal();

// Verify Detail rendered DAG + logs cleanly
api.nav('detail');
assert.ok(elements.get('detail-body').innerHTML.includes('dag-flow'), 'Detail page missing DAG container');
assert.ok(elements.get('logs').innerHTML.includes('dispatched 2 parallel job(s)'), 'Detail page missing rendered logs');

console.log('[OK] verify_ui_dom.mjs: 12/12 KUI pages, modals, Cmd+K, Theme, i18n & live API bindings passed (0 runtime errors)');
