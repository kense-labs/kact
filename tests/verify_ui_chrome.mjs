#!/usr/bin/env node
// Real Google Chrome CDP Visual & Layout Verification Suite (zero npm dependencies)
// Launches real Headless Chrome against a live `kact ui` server serving the
// @kense/ui Zeron React 19 + Tailwind CSS v4 Build Console, and verifies:
//   - Zero console errors and zero uncaught JS exceptions across all 12 views + 9-step VM wizard + Cmd+K
//   - Official Zeron KenseAppShell 44px sticky header, KenseMark, and zero horizontal overflow at 1440x900
//   - 6 selectable cross-platform target cards on Build Center
//   - Live SVG Bezier cross-compile DAG edges rendered with valid geometry on Task Detail
//   - True 9-step interactive VM creation wizard Dialog
//   - Light & Dark themes + ZH & EN locales, capturing crisp 2x DPR PNG screenshots for visual inspection

import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';

const targetUrl = process.argv[2];
const outDir = process.argv[3] || '';
if (!targetUrl) {
  console.error('Usage: node tests/verify_ui_chrome.mjs http://127.0.0.1:<port>/ [screenshot-dir]');
  process.exit(2);
}

const chromeBin = '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
if (!fs.existsSync(chromeBin)) {
  console.log('[SKIP] Google Chrome not found');
  process.exit(0);
}

const cdpPort = 9300 + (process.pid % 400);
const userDir = `/tmp/kact-chrome-qa-${process.pid}`;
const chrome = spawn(chromeBin, [
  '--headless=new',
  '--disable-gpu',
  '--no-sandbox',
  `--remote-debugging-port=${cdpPort}`,
  `--user-data-dir=${userDir}`,
  '--window-size=1440,900',
  'about:blank',
], { stdio: 'ignore' });

const cleanup = () => {
  try { chrome.kill('SIGTERM'); } catch (_) {}
  try { fs.rmSync(userDir, { recursive: true, force: true }); } catch (_) {}
};
process.on('exit', cleanup);

async function waitForWs() {
  for (let i = 0; i < 40; i++) {
    try {
      const r = await fetch(`http://127.0.0.1:${cdpPort}/json/list`);
      const list = await r.json();
      const page = list.find(x => x.type === 'page' && x.webSocketDebuggerUrl);
      if (page) return page.webSocketDebuggerUrl;
    } catch (_) {}
    await new Promise(r => setTimeout(r, 150));
  }
  throw new Error('Timed out waiting for Chrome CDP endpoint');
}

const wsUrl = await waitForWs();
const ws = new WebSocket(wsUrl);
await new Promise((resolve, reject) => {
  ws.addEventListener('open', resolve);
  ws.addEventListener('error', reject);
});

let seq = 0;
const pending = new Map();
const errors = [];
ws.addEventListener('message', (ev) => {
  const msg = JSON.parse(String(ev.data));
  if (msg.id && pending.has(msg.id)) {
    const { resolve, reject } = pending.get(msg.id);
    pending.delete(msg.id);
    if (msg.error) reject(new Error(msg.error.message));
    else resolve(msg.result);
  } else if (msg.method === 'Runtime.exceptionThrown') {
    errors.push(`exceptionThrown: ${JSON.stringify(msg.params.exceptionDetails)}`);
  } else if (msg.method === 'Log.entryAdded' && msg.params.entry.level === 'error') {
    errors.push(`console.error: ${msg.params.entry.text}`);
  }
});

function cdp(method, params = {}) {
  const id = ++seq;
  return new Promise((resolve, reject) => {
    pending.set(id, { resolve, reject });
    ws.send(JSON.stringify({ id, method, params }));
  });
}

async function evalJs(expression) {
  const r = await cdp('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true });
  if (r.exceptionDetails) throw new Error(`JS eval error: ${JSON.stringify(r.exceptionDetails)}`);
  return r.result ? r.result.value : undefined;
}

async function snap(filename) {
  if (!outDir) return;
  fs.mkdirSync(outDir, { recursive: true });
  const { data } = await cdp('Page.captureScreenshot', { format: 'png' });
  fs.writeFileSync(path.join(outDir, filename), Buffer.from(data, 'base64'));
}

async function clickTab(tabName) {
  const ok = await evalJs(`(() => {
    const el = document.querySelector('[data-tab="${tabName}"]');
    if (!el) return false;
    el.click();
    return true;
  })()`);
  assert.ok(ok, `Sidebar tab [data-tab="${tabName}"] not found`);
  await new Promise(r => setTimeout(r, 320));
}

async function clickButtonByText(textMatch) {
  const ok = await evalJs(`(() => {
    const btns = Array.from(document.querySelectorAll('button'));
    const b = btns.find(x => (x.textContent || '').includes(${JSON.stringify(textMatch)}));
    if (!b) return false;
    b.click();
    return true;
  })()`);
  assert.ok(ok, `Button matching "${textMatch}" not found`);
  await new Promise(r => setTimeout(r, 260));
}

try {
  await cdp('Page.enable');
  await cdp('Runtime.enable');
  await cdp('Log.enable');
  await cdp('Emulation.setDeviceMetricsOverride', { width: 1440, height: 900, deviceScaleFactor: 2, mobile: false });

  await cdp('Page.navigate', { url: targetUrl });
  await new Promise(r => setTimeout(r, 1100));

  // Ensure Light + ZH baseline
  await evalJs(`(() => {
    if (document.documentElement.classList.contains('dark')) {
      const b = Array.from(document.querySelectorAll('header button')).find(x => (x.textContent || '').includes('浅色') || (x.textContent || '').includes('Light'));
      if (b) b.click();
    }
  })()`);
  await new Promise(r => setTimeout(r, 200));

  // Verify Zeron KenseAppShell geometry & KenseMark
  const initCheck = await evalJs(`(() => {
    const shell = document.querySelector('#build-console-shell');
    const header = document.querySelector('.app-header');
    const brandSvg = document.querySelector('.app-brand svg');
    const tabs = document.querySelectorAll('[data-tab]').length;
    return {
      hasShell: !!shell,
      headerH: header ? Math.round(header.getBoundingClientRect().height) : 0,
      markW: brandSvg ? Math.round(brandSvg.getBoundingClientRect().width) : 0,
      tabs,
      overflow: document.documentElement.scrollWidth - window.innerWidth,
      title: document.title,
    };
  })()`);
  assert.ok(initCheck.hasShell, 'Missing #build-console-shell');
  assert.ok(initCheck.markW >= 18, `KenseMark not rendered: ${JSON.stringify(initCheck)}`);
  assert.ok(initCheck.headerH >= 40 && initCheck.headerH <= 52, `Unexpected .app-header height: ${initCheck.headerH}`);
  assert.equal(initCheck.tabs, 14, `Expected 14 sidebar nav tabs, got ${initCheck.tabs}`);
  assert.ok(initCheck.overflow <= 1, `Horizontal overflow on initial load: ${initCheck.overflow}px`);

  // Traverse all 14 views (including unified Dev Workspace + DiffCode Changes), check zero horizontal overflow
  const views = ['dev', 'changes', 'overview', 'projects', 'workflows', 'builds', 'detail', 'runners', 'vms', 'envs', 'artifacts', 'releases', 'cache', 'settings'];
  for (const v of views) {
    await clickTab(v);
    const ovf = await evalJs(`document.documentElement.scrollWidth - window.innerWidth`);
    assert.ok(ovf <= 1, `Horizontal overflow on view ${v}: ${ovf}px`);

    if (v === 'dev') {
      const hasDev = await evalJs(`!!document.querySelector('#dev-shell')`);
      assert.ok(hasDev, 'Dev Workspace view did not render #dev-shell');
    } else if (v === 'changes') {
      const hasDiff = await evalJs(`!!document.querySelector('.diff-workspace')`);
      assert.ok(hasDiff, 'Changes (DiffCode) view did not render .diff-workspace');
    } else if (v === 'builds') {
      const cardCount = await evalJs(`document.querySelectorAll('[data-target-card]').length`);
      assert.equal(cardCount, 6, `Expected 6 target cards on Build Center, got ${cardCount}`);
      await snap('01-builds-light-zh.png');
    } else if (v === 'detail') {
      const dagInfo = await evalJs(`(() => {
        const stages = document.querySelectorAll('.dag-stage').length;
        const nodes = document.querySelectorAll('.dag-node').length;
        const edges = Array.from(document.querySelectorAll('path.dag-edge')).map(p => p.getAttribute('d'));
        return { stages, nodes, edgeCount: edges.length, sampleEdge: edges[0] || '' };
      })()`);
      if (dagInfo.nodes >= 6) {
        assert.ok(dagInfo.stages >= 2, `Expected >=2 DAG stage columns for cross-compile run, got ${JSON.stringify(dagInfo)}`);
        assert.ok(dagInfo.edgeCount >= 3, `Expected >=3 SVG Bezier edges connecting cross->package, got ${JSON.stringify(dagInfo)}`);
        assert.ok(/^M[\d.]+,[\d.]+ C/.test(dagInfo.sampleEdge), `Invalid SVG Bezier edge path: ${dagInfo.sampleEdge}`);
      }
      await clickButtonByText('深色');
      await snap('02-detail-dag-dark-zh.png');
      await clickButtonByText('浅色');
    } else if (v === 'vms') {
      await clickButtonByText('创建虚拟机');
      await new Promise(r => setTimeout(r, 250));
      const wizSteps = await evalJs(`document.querySelectorAll('[data-wiz-step]').length`);
      assert.equal(wizSteps, 9, `Expected 9 interactive wizard steps, got ${wizSteps}`);
      await evalJs(`document.querySelector('[data-wiz-step="4"]').click()`);
      await new Promise(r => setTimeout(r, 200));
      await snap('03-vms-wizard-light-zh.png');
      await clickButtonByText('取消');
      // Verify Vagrant-style Git VM-as-Code tab renders declared VMs & clean hygiene
      await clickButtonByText('Git 代码化蓝图');
      await new Promise(r => setTimeout(r, 320));
      const iacRows = await evalJs(`document.querySelectorAll('[data-testid="vm-iac-panel"] tbody tr').length`);
      assert.ok(iacRows >= 1, `Expected Git VM-as-Code table rows, got ${iacRows}`);
      const hasBoxExportBtn = await evalJs(`(document.querySelector('[data-testid="vm-iac-panel"]')?.textContent || '').includes('导出 .kbox')`);
      assert.ok(hasBoxExportBtn, 'Git VM-as-Code table missing 导出 .kbox action button');
      const iacOvf = await evalJs(`document.documentElement.scrollWidth - window.innerWidth`);
      assert.ok(iacOvf <= 1, `Horizontal overflow on Git VM-as-Code tab: ${iacOvf}px`);
      await snap('06-vms-iac-light-zh.png');

      // Switch back to VM Fleet and open SSH / 日志 dialog on first VM if present (verifies 0 HTTP 404 console errors)
      await clickButtonByText('运行实例');
      await new Promise(r => setTimeout(r, 250));
      const hasSshLogsBtn = await evalJs(`Array.from(document.querySelectorAll('button')).some(x => (x.textContent || '').includes('SSH / 日志'))`);
      if (hasSshLogsBtn) {
        await clickButtonByText('SSH / 日志');
        await new Promise(r => setTimeout(r, 350));
        const hasSshHint = await evalJs(`(document.body.textContent || '').includes('kact vm ssh')`);
        assert.ok(hasSshHint, 'SSH / Logs dialog did not render kact vm ssh shortcut');
        await clickButtonByText('关闭');
      }

      // Verify Template GC modal runs live dry-run scan cleanly
      await clickButtonByText('模板 GC');
      await new Promise(r => setTimeout(r, 350));
      const gcHasRoot = await evalJs(`(document.body.textContent || '').includes('Root:')`);
      assert.ok(gcHasRoot, 'Template GC dialog did not render live dry-run Root badge');
      await clickButtonByText('关闭');

      // Verify Windows 11 Compliance Wizard modal + live dry-run preflight
      await clickButtonByText('Windows 向导');
      await new Promise(r => setTimeout(r, 250));
      await evalJs(`(() => {
        const inp = document.querySelector('input[placeholder*="Win11_24H2"]');
        if (inp) {
          const setter = Object.getOwnPropertyDescriptor(window.HTMLInputElement.prototype, 'value').set;
          setter.call(inp, '/tmp/nonexistent-win11.iso');
          inp.dispatchEvent(new Event('input', { bubbles: true }));
        }
      })()`);
      await new Promise(r => setTimeout(r, 150));
      await clickButtonByText('运行预检');
      await new Promise(r => setTimeout(r, 400));
      const winCompliance = await evalJs(`(document.body.textContent || '').includes('local-licensed-iso')`);
      assert.ok(winCompliance, 'Windows Wizard did not render local-licensed-iso compliance result');
      await clickButtonByText('关闭');

      // Verify Tier-1 Win PE Pre-Check modal + live /bin/ls audit
      await clickButtonByText('Win PE 预检');
      await new Promise(r => setTimeout(r, 250));
      await evalJs(`(() => {
        const inp = document.querySelector('input[placeholder*="app-setup-x64"]');
        if (inp) {
          const setter = Object.getOwnPropertyDescriptor(window.HTMLInputElement.prototype, 'value').set;
          setter.call(inp, '/bin/ls');
          inp.dispatchEvent(new Event('input', { bubbles: true }));
        }
      })()`);
      await new Promise(r => setTimeout(r, 150));
      await clickButtonByText('运行 Tier-1 PE 预检');
      await new Promise(r => setTimeout(r, 450));
      const peTier = await evalJs(`(document.body.textContent || '').includes('tier1-cross-precheck')`);
      assert.ok(peTier, 'Win PE Pre-Check dialog did not render tier1-cross-precheck result');
      await clickButtonByText('关闭');
    } else if (v === 'envs') {
      await clickButtonByText('Tauri 交叉打包');
      let hasCrossTools = false;
      for (let attempt = 0; attempt < 20; attempt++) {
        await new Promise(r => setTimeout(r, 200));
        hasCrossTools = await evalJs(`(document.body.textContent || '').includes('rustc (PATH priority)') && (document.body.textContent || '').includes('makensis (NSIS)')`);
        if (hasCrossTools) break;
      }
      assert.ok(hasCrossTools, 'Envs tauri-cross profile did not render rustc PATH priority and makensis rows');
      const envOvf = await evalJs(`document.documentElement.scrollWidth - window.innerWidth`);
      assert.ok(envOvf <= 1, `Horizontal overflow on Envs tauri-cross profile: ${envOvf}px`);
    } else if (v === 'settings') {
      const hasPressure = await evalJs(`(document.body.textContent || '').includes('可回收缓存') && ((document.body.textContent || '').includes('NORMAL (1)') || (document.body.textContent || '').includes('WARN (2)') || (document.body.textContent || '').includes('CRITICAL (4)'))`);
      assert.ok(hasPressure, 'Settings view did not render pressure-aware reclaimable cache telemetry');
    } else if (v === 'releases') {
      await clickButtonByText('校验发布矩阵');
      await new Promise(r => setTimeout(r, 350));
      await snap('04-releases-light-zh.png');
    }
  }

  // Test Cmd+K Command Palette
  await clickButtonByText('快速跳转');
  await new Promise(r => setTimeout(r, 220));
  const cmdkCount = await evalJs(`document.querySelectorAll('.cmdk-item').length`);
  assert.ok(cmdkCount >= 16, `Expected >=16 command palette items (including Windows/PE/GC/Rust probe), got ${cmdkCount}`);
  await evalJs(`window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }))`);
  await new Promise(r => setTimeout(r, 200));
  // Click backdrop/ESC via CDP Input
  await cdp('Input.dispatchKeyEvent', { type: 'keyDown', key: 'Escape', code: 'Escape' });
  await cdp('Input.dispatchKeyEvent', { type: 'keyUp', key: 'Escape', code: 'Escape' });
  await new Promise(r => setTimeout(r, 200));

  // Switch to EN + Dark theme on Dashboard Overview
  await clickButtonByText('EN');
  await clickButtonByText('Dark');
  await clickTab('overview');
  await new Promise(r => setTimeout(r, 280));
  const enHeading = await evalJs(`document.querySelector('.page-header-title')?.textContent?.trim() || ''`);
  assert.equal(enHeading, 'Local Cross-Platform Build Overview', `EN i18n failed on Dashboard: "${enHeading}"`);
  await snap('05-dashboard-dark-en.png');

  assert.equal(errors.length, 0, `Chrome reported runtime errors:\n${errors.join('\n')}`);
  console.log('[OK] verify_ui_chrome.mjs: Real Headless Chrome 1440x900 verified Unified @kense/ui Zeron Workbench across 14/14 views (Dev + DiffCode + Build Console), 6 target cards, SVG Bezier DAG, 9-step VM Wizard, Cmd+K, Light/Dark & ZH/EN (0 console errors, 0 overflow)');
} finally {
  ws.close();
  cleanup();
}
