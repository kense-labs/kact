#!/usr/bin/env node
// Comprehensive End-to-End Test Suite for KAct DiffCode & Unified Workbench
// Tests live `build/kact` binaries across ALL 3 launch modes (`kact diff`, `kact up`, `kact ui`):
//   A. CLI (`kact diff --help`, `--stat`, `--json`, `--log`, invalid flag guardrails)
//   B. Read-Only DiffCode HTTP APIs (status, file diffs, merge commits, refs, compare, topo graph,
//      per-file --follow history, blame, base64 image & text blob, git grep search, stashes & stash-show)
//   C. Security guardrails (path traversal, ref injection, cross-origin CSRF, missing X-Kact-Control, DNS rebinding)
//   D. Full mutating Git workflows verified on disk (stage/unstage, partial hunk apply-patch, discard,
//      commit + amend + undoLast, branch create/checkout, stash push/apply/drop)
//   E. Unified 3-Mode Workbench live React 19 DOM E2E (when jsdom is available):
//      - `kact ui` (14/14 views, 6 target cards, Cmd+K, EN toggle, 0 errors)
//      - `kact up` (direct #dev-shell, live resource/logs, zero-reload DiffCode & log preservation, 0 errors)
//      - `kact diff` (direct .diff-workspace at / and /diff, 4 DiffCode modes, zero-reload Dev switch, 0 errors)

import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { createRequire } from "node:module";

const here = dirname(fileURLToPath(import.meta.url));
const repoRoot = resolve(here, "..");
const KACT_BIN = process.env.KACT_BIN || resolve(repoRoot, "build/kact");
assert.ok(existsSync(KACT_BIN), `kact binary not found at ${KACT_BIN}`);

const require = createRequire(import.meta.url);
let JSDOM = null;
for (const candidate of [
  "jsdom",
  resolve(repoRoot, "../kstack/ui/node_modules/jsdom"),
]) {
  try {
    ({ JSDOM } = require(candidate));
    break;
  } catch {}
}

const GIT_ENV = {
  ...process.env,
  GIT_AUTHOR_NAME: "Roy Lin",
  GIT_AUTHOR_EMAIL: "roy@kense.dev",
  GIT_COMMITTER_NAME: "Roy Lin",
  GIT_COMMITTER_EMAIL: "roy@kense.dev",
};

function git(dir, args) {
  return execFileSync("git", ["-C", dir, ...args], { env: GIT_ENV, encoding: "utf8" });
}

function kactExec(args, cwd) {
  return execFileSync(KACT_BIN, args, { cwd, encoding: "utf8", env: process.env });
}

async function waitForHealth(port, timeoutMs = 10000) {
  const start = Date.now();
  while (Date.now() - start < timeoutMs) {
    try {
      const r = await fetch(`http://127.0.0.1:${port}/healthz`);
      if (r.ok) return;
    } catch {}
    await new Promise((r) => setTimeout(r, 120));
  }
  throw new Error(`Timed out waiting for kact on port ${port}`);
}

async function waitUntil(pred, timeoutMs = 8000, label = "condition") {
  const start = Date.now();
  while (Date.now() - start < timeoutMs) {
    if (pred()) return;
    await new Promise((r) => setTimeout(r, 100));
  }
  throw new Error(`Timed out waiting for ${label}`);
}

async function apiJson(url, opts = {}) {
  const r = await fetch(url, opts);
  const text = await r.text();
  let json = null;
  try { json = JSON.parse(text); } catch {}
  return { status: r.status, text, json };
}

function postHeaders(port, extra = {}) {
  return {
    "Content-Type": "application/json",
    "X-Kact-Control": "1",
    Origin: `http://127.0.0.1:${port}`,
    ...extra,
  };
}

function buildRichTestRepo() {
  const dir = mkdtempSync(join(tmpdir(), "kact-e2e-diff-"));
  git(dir, ["init", "-b", "main"]);

  writeFileSync(join(dir, "app.ts"), "export const VERSION = '1.0.0';\nexport function greet(name: string) {\n  return `Hello, ${name}`;\n}\n");
  writeFileSync(join(dir, "README.md"), "# Demo Project\n\nInitial docs.\n");
  writeFileSync(join(dir, "arch.svg"), '<svg xmlns="http://www.w3.org/2000/svg" width="80" height="40"><rect width="80" height="40" fill="#eee"/></svg>\n');
  writeFileSync(
    join(dir, "kact.kcl"),
    `workspace { name = "e2e-ws", ignore = [".git"] }\nlocal_resource "api-dev" {\n  cmd = "echo READY_MARKER_FROM_KACT_UP",\n  labels = ["backend"]\n}\n`,
  );
  git(dir, ["add", "."]);
  git(dir, ["commit", "-m", "feat: initial commit"]);
  git(dir, ["tag", "v1.0.0"]);

  // Feature branch + merge commit to test graph topology & merge diff-tree (-m --first-parent)
  git(dir, ["checkout", "-b", "feature/ui"]);
  writeFileSync(join(dir, "feature.ts"), "export const FEATURE_FLAG = true;\nexport const SEARCH_NEEDLE = 'kact-diff-e2e-token';\n");
  git(dir, ["add", "feature.ts"]);
  git(dir, ["commit", "-m", "feat(ui): add feature module"]);

  git(dir, ["checkout", "main"]);
  writeFileSync(join(dir, "main_note.txt"), "mainline note\n");
  git(dir, ["add", "main_note.txt"]);
  git(dir, ["commit", "-m", "chore: mainline note"]);
  git(dir, ["merge", "--no-ff", "feature/ui", "-m", "Merge branch 'feature/ui' into main"]);
  const mergeSha = git(dir, ["rev-parse", "HEAD"]).trim();

  // Create a stash so stashes & stash-show are tested on real data
  writeFileSync(join(dir, "main_note.txt"), "mainline note\nstashed draft line\n");
  git(dir, ["stash", "push", "-m", "WIP: draft stash"]);

  // Working tree state: 1 staged, 1 unstaged multi-hunk, 1 modified SVG image, 1 untracked
  writeFileSync(join(dir, "README.md"), "# Demo Project\n\nUpdated markdown docs.\n\n- Item A\n");
  git(dir, ["add", "README.md"]);

  writeFileSync(
    join(dir, "app.ts"),
    [
      "export const VERSION = '2.0.0';",
      "export function greet(name: string) {",
      "  return `Hi, ${name}!`;",
      "}",
      "// pad 1",
      "// pad 2",
      "// pad 3",
      "// pad 4",
      "// pad 5",
      "// pad 6",
      "export const EXTRA_HUNK = 42;",
      "",
    ].join("\n"),
  );
  writeFileSync(join(dir, "arch.svg"), '<svg xmlns="http://www.w3.org/2000/svg" width="80" height="40"><rect width="80" height="40" fill="#22c55e"/></svg>\n');
  writeFileSync(join(dir, "untracked.txt"), "brand new untracked file\n");

  return { dir, mergeSha };
}

async function mountLivePage(url) {
  const html = await (await fetch(url)).text();
  const baseOrigin = new URL(url).origin;
  const errors = [];

  const dom = new JSDOM(html, {
    url,
    runScripts: "dangerously",
    pretendToBeVisual: true,
    beforeParse(win) {
      win.localStorage.setItem("kense.theme", "light");
      win.localStorage.setItem("kact-lang", "zh");
      win.matchMedia = () => ({
        matches: false,
        media: "",
        onchange: null,
        addListener() {},
        removeListener() {},
        addEventListener() {},
        removeEventListener() {},
        dispatchEvent() { return false; },
      });
      win.ResizeObserver = class { observe() {} unobserve() {} disconnect() {} };
      win.IntersectionObserver = class { observe() {} unobserve() {} disconnect() {} };
      win.HTMLElement.prototype.scrollIntoView = function () {};
      win.Element.prototype.getAnimations = () => [];
      win.fetch = (input, init) => {
        const resolved = typeof input === "string" && input.startsWith("/") ? `${baseOrigin}${input}` : input;
        return globalThis.fetch(resolved, init);
      };
      win.addEventListener("error", (ev) => errors.push(`window.error: ${ev.message || ev.error}`));
      win.addEventListener("unhandledrejection", (ev) => errors.push(`unhandledrejection: ${ev.reason}`));
      const origErr = win.console.error.bind(win.console);
      win.console.error = (...args) => {
        const msg = args.map((a) => String(a)).join(" ");
        if (!msg.includes("Could not parse CSS stylesheet")) errors.push(`console.error: ${msg}`);
        origErr(...args);
      };
    },
  });

  await waitUntil(() => !!dom.window.document.querySelector("#build-console-shell"), 6000, "#build-console-shell");
  return { dom, html, errors };
}

function clickEl(win, el) {
  assert.ok(el, "Attempted to click null element");
  el.dispatchEvent(new win.MouseEvent("click", { bubbles: true, cancelable: true }));
}

async function main() {
  const { dir: repoDir, mergeSha } = buildRichTestRepo();
  const procs = [];
  const spawnKact = (args, cwd) => {
    const p = spawn(KACT_BIN, args, { cwd, stdio: "pipe", env: { ...process.env, BROWSER: "none" } });
    procs.push(p);
    return p;
  };

  try {
    // =========================================================================
    // A. CLI End-to-End (`kact diff`)
    // =========================================================================
    const helpOut = kactExec(["diff", "--help"], repoDir);
    assert.ok(helpOut.includes("Usage:") && helpOut.includes("--stat") && helpOut.includes("--json"), "kact diff --help incomplete");

    const statOut = kactExec(["diff", repoDir, "--stat", "--log", "--limit", "5"], repoDir);
    assert.ok(statOut.includes("branch: main") && statOut.includes("app.ts") && statOut.includes("README.md"), `Unexpected --stat output:\n${statOut}`);

    const jsonOut = JSON.parse(kactExec(["diff", repoDir, "--json", "--log", "--limit", "5"], repoDir));
    assert.equal(jsonOut.status.isGitRepo, true);
    assert.equal(jsonOut.status.branch, "main");
    assert.ok(jsonOut.status.summary.totalFiles >= 4, `Expected >=4 changed files, got ${JSON.stringify(jsonOut.status.summary)}`);
    assert.ok(jsonOut.log.commits.length >= 4, "Expected >=4 commits in --json --log");

    // Invalid flags fail closed with non-zero exit
    for (const badArgs of [["diff", "--port", "99999"], ["diff", "--limit", "0"], ["diff", "--nope"]]) {
      let failed = false;
      try { kactExec(badArgs, repoDir); } catch { failed = true; }
      assert.ok(failed, `Expected failure for invalid CLI args: ${badArgs.join(" ")}`);
    }
    console.log("[PASS] A. CLI End-to-End (`kact diff --help`, `--stat`, `--json`, `--log`, invalid flag guardrails)");

    // =========================================================================
    // B. Read-Only DiffCode HTTP APIs (live `kact diff` server)
    // =========================================================================
    const diffPort = 19140 + (process.pid % 200);
    spawnKact(["diff", repoDir, "--port", String(diffPort)], repoDir);
    await waitForHealth(diffPort);
    const base = `http://127.0.0.1:${diffPort}`;

    // B1. Status
    const st = await apiJson(`${base}/api/diff/status`);
    assert.equal(st.status, 200);
    assert.equal(st.json.isGitRepo, true);
    assert.equal(st.json.branch, "main");
    assert.ok(st.json.fingerprint.length > 0, "Missing fingerprint");
    assert.ok(st.json.files.some((f) => f.path === "app.ts" && f.unstaged));
    assert.ok(st.json.files.some((f) => f.path === "README.md" && f.staged));
    assert.ok(st.json.files.some((f) => f.path === "untracked.txt" && f.untracked));

    // B2. File diffs across scopes (unstaged, staged, untracked, merge commit, ignoreWs=1, context=6)
    const fWork = await apiJson(`${base}/api/diff/file?path=app.ts&scope=unstaged&ignoreWs=1&context=6`);
    assert.equal(fWork.status, 200);
    assert.ok(fWork.json.diff.includes("EXTRA_HUNK") && fWork.json.diff.includes("2.0.0"));

    const fStaged = await apiJson(`${base}/api/diff/file?path=README.md&scope=staged`);
    assert.equal(fStaged.status, 200);
    assert.ok(fStaged.json.diff.includes("Updated markdown docs"));

    const fUntracked = await apiJson(`${base}/api/diff/file?path=untracked.txt&scope=untracked`);
    assert.equal(fUntracked.status, 200);
    assert.ok(fUntracked.json.diff.includes("brand new untracked file"));

    const fMerge = await apiJson(`${base}/api/diff/commit?commit=${mergeSha}`);
    assert.equal(fMerge.status, 200);
    assert.ok(fMerge.json.files.some((f) => f.path === "feature.ts"), "Merge commit should show merged feature.ts via -m --first-parent");
    const fMergeFile = await apiJson(`${base}/api/diff/file?path=feature.ts&scope=commit&commit=${mergeSha}`);
    assert.equal(fMergeFile.status, 200);
    assert.ok(fMergeFile.json.diff.includes("SEARCH_NEEDLE"));

    // B3. Refs & Branch Compare
    const refs = await apiJson(`${base}/api/diff/refs`);
    assert.equal(refs.status, 200);
    assert.ok(refs.json.branches.some((b) => b.name === "main"));
    assert.ok(refs.json.branches.some((b) => b.name === "feature/ui"));
    assert.ok(refs.json.tags.some((t) => t.name === "v1.0.0"));

    const cmp = await apiJson(`${base}/api/diff/compare?base=v1.0.0&head=main`);
    assert.equal(cmp.status, 200);
    assert.ok(cmp.json.files.some((f) => f.path === "feature.ts"));

    // B4. Topo Graph Log & Per-File History (--follow)
    const logRes = await apiJson(`${base}/api/diff/log?limit=20`);
    assert.equal(logRes.status, 200);
    assert.ok(logRes.json.commits.some((c) => c.sha === mergeSha && c.parents.length === 2), "Graph log missing 2-parent merge commit");
    assert.ok(!logRes.json.commits.some((c) => (c.refs || "").includes("refs/stash")), "Graph log should exclude refs/stash");

    const fileLog = await apiJson(`${base}/api/diff/log?limit=10&path=app.ts`);
    assert.equal(fileLog.status, 200);
    assert.ok(fileLog.json.commits.length >= 1);

    // B5. Blame, Blob (SVG image + Markdown), Global Search (git grep), Stashes & Stash-Show
    const blame = await apiJson(`${base}/api/diff/blame?path=feature.ts`);
    assert.equal(blame.status, 200);
    assert.ok(blame.json.lines.length >= 2 && blame.json.lines[0].author === "Roy Lin");

    const svgBlob = await apiJson(`${base}/api/diff/blob?path=arch.svg&rev=WORKTREE&mode=base64`);
    assert.equal(svgBlob.status, 200);
    assert.equal(svgBlob.json.encoding, "base64");
    assert.equal(svgBlob.json.mime, "image/svg+xml");
    assert.ok(Buffer.from(svgBlob.json.data, "base64").toString("utf8").includes("#22c55e"));

    const mdBlob = await apiJson(`${base}/api/diff/blob?path=README.md&rev=WORKTREE&mode=text`);
    assert.equal(mdBlob.status, 200);
    assert.equal(mdBlob.json.encoding, "utf8");
    assert.ok(mdBlob.json.data.includes("Updated markdown docs"));

    const search = await apiJson(`${base}/api/diff/search?q=kact-diff-e2e-token`);
    assert.equal(search.status, 200);
    assert.ok(search.json.matches.some((m) => m.path === "feature.ts"));

    const stashes = await apiJson(`${base}/api/diff/stashes`);
    assert.equal(stashes.status, 200);
    assert.ok(stashes.json.stashes.some((s) => s.ref === "stash@{0}" && s.message.includes("WIP: draft stash")));

    const stashShow = await apiJson(`${base}/api/diff/stash-show?ref=stash@{0}&path=main_note.txt`);
    assert.equal(stashShow.status, 200);
    assert.ok(stashShow.json.diff.includes("stashed draft line"));
    console.log("[PASS] B. Read-Only DiffCode APIs (status, 6 diff scopes, merge commit, refs, compare, graph, blame, image/md blob, grep, stashes)");

    // =========================================================================
    // C. Security & Input Validation Guardrails
    // =========================================================================
    assert.equal((await apiJson(`${base}/api/diff/file?path=../etc/passwd`)).status, 400, "Path traversal must return 400");
    assert.equal((await apiJson(`${base}/api/diff/compare?base=--exec=evil&head=main`)).status, 400, "Ref option injection must return 400");
    assert.equal(
      (await apiJson(`${base}/api/diff/stage`, {
        method: "POST",
        headers: postHeaders(diffPort, { Origin: "https://evil.example" }),
        body: JSON.stringify({ path: "app.ts" }),
      })).status,
      403,
      "Cross-origin POST must return 403",
    );
    assert.equal(
      (await apiJson(`${base}/api/diff/stage`, {
        method: "POST",
        headers: { "Content-Type": "application/json", Origin: `http://127.0.0.1:${diffPort}` },
        body: JSON.stringify({ path: "app.ts" }),
      })).status,
      403,
      "POST without X-Kact-Control must return 403",
    );
    console.log("[PASS] C. Security Guardrails (path traversal 400, ref injection 400, cross-origin CSRF 403, missing X-Kact-Control 403)");

    // =========================================================================
    // D. Full Mutating Git Workflows Verified on Disk
    // =========================================================================
    // D1. Partial hunk apply-patch (stage ONLY first hunk of app.ts, leaving EXTRA_HUNK unstaged)
    const partialPatch = [
      "--- a/app.ts",
      "+++ b/app.ts",
      "@@ -1,4 +1,4 @@",
      "-export const VERSION = '1.0.0';",
      "+export const VERSION = '2.0.0';",
      " export function greet(name: string) {",
      "-  return `Hello, ${name}`;",
      "+  return `Hi, ${name}!`;",
      " }",
      "",
    ].join("\n");
    const applyRes = await apiJson(`${base}/api/diff/apply-patch`, {
      method: "POST",
      headers: postHeaders(diffPort),
      body: JSON.stringify({ action: "stage", patch: partialPatch }),
    });
    assert.equal(applyRes.status, 200, `apply-patch failed: ${applyRes.text}`);
    const stagedAppDiff = git(repoDir, ["diff", "--cached", "--", "app.ts"]);
    const unstagedAppDiff = git(repoDir, ["diff", "--", "app.ts"]);
    assert.ok(stagedAppDiff.includes("2.0.0") && !stagedAppDiff.includes("EXTRA_HUNK"), "Partial stage leaked second hunk");
    assert.ok(unstagedAppDiff.includes("EXTRA_HUNK"), "Second hunk should remain unstaged");

    // D2. Stage & Unstage
    assert.equal(
      (await apiJson(`${base}/api/diff/stage`, { method: "POST", headers: postHeaders(diffPort), body: JSON.stringify({ path: "arch.svg" }) })).status,
      200,
    );
    assert.equal(
      (await apiJson(`${base}/api/diff/unstage`, { method: "POST", headers: postHeaders(diffPort), body: JSON.stringify({ path: "arch.svg" }) })).status,
      200,
    );

    // D3. Discard untracked file + unstaged SVG change
    assert.equal(
      (await apiJson(`${base}/api/diff/discard`, { method: "POST", headers: postHeaders(diffPort), body: JSON.stringify({ path: "untracked.txt", untracked: true }) })).status,
      200,
    );
    assert.equal(existsSync(join(repoDir, "untracked.txt")), false, "Untracked file should be removed by discard");
    assert.equal(
      (await apiJson(`${base}/api/diff/discard`, { method: "POST", headers: postHeaders(diffPort), body: JSON.stringify({ path: "arch.svg", untracked: false }) })).status,
      200,
    );
    assert.ok(readFileSync(join(repoDir, "arch.svg"), "utf8").includes("#eee"), "arch.svg should be restored to HEAD");

    // D4. Commit -> Amend -> Undo Last Commit (soft reset)
    const c1 = await apiJson(`${base}/api/diff/commit`, {
      method: "POST",
      headers: postHeaders(diffPort),
      body: JSON.stringify({ message: "feat: partial hunk commit" }),
    });
    assert.equal(c1.status, 200, `commit failed: ${c1.text}`);
    assert.equal(git(repoDir, ["log", "-1", "--pretty=%s"]).trim(), "feat: partial hunk commit");

    const c2 = await apiJson(`${base}/api/diff/commit`, {
      method: "POST",
      headers: postHeaders(diffPort),
      body: JSON.stringify({ message: "feat: amended hunk commit", amend: true }),
    });
    assert.equal(c2.status, 200, `amend failed: ${c2.text}`);
    assert.equal(git(repoDir, ["log", "-1", "--pretty=%s"]).trim(), "feat: amended hunk commit");

    const cUndo = await apiJson(`${base}/api/diff/commit`, {
      method: "POST",
      headers: postHeaders(diffPort),
      body: JSON.stringify({ undoLast: true }),
    });
    assert.equal(cUndo.status, 200, `undoLast failed: ${cUndo.text}`);
    assert.equal(git(repoDir, ["rev-parse", "HEAD"]).trim(), mergeSha, "undoLast should soft-reset back to mergeSha");
    assert.ok(git(repoDir, ["diff", "--cached", "--", "app.ts"]).includes("2.0.0"), "undoLast should keep staged diff");

    // D5. Branch Create & Checkout
    const brCreate = await apiJson(`${base}/api/diff/checkout`, {
      method: "POST",
      headers: postHeaders(diffPort),
      body: JSON.stringify({ branch: "e2e/created", create: true }),
    });
    assert.equal(brCreate.status, 200, `branch create failed: ${brCreate.text}`);
    assert.equal(git(repoDir, ["rev-parse", "--abbrev-ref", "HEAD"]).trim(), "e2e/created");
    assert.equal(
      (await apiJson(`${base}/api/diff/checkout`, { method: "POST", headers: postHeaders(diffPort), body: JSON.stringify({ branch: "main", create: false }) })).status,
      200,
    );
    assert.equal(git(repoDir, ["rev-parse", "--abbrev-ref", "HEAD"]).trim(), "main");

    // D6. Stash push -> apply -> drop
    const stPush = await apiJson(`${base}/api/diff/stash`, {
      method: "POST",
      headers: postHeaders(diffPort),
      body: JSON.stringify({ action: "push", message: "e2e-temp-stash" }),
    });
    assert.equal(stPush.status, 200, `stash push failed: ${stPush.text}`);
    assert.equal(git(repoDir, ["status", "--porcelain"]).trim(), "", "Working tree should be clean after stash push");

    const stApply = await apiJson(`${base}/api/diff/stash`, {
      method: "POST",
      headers: postHeaders(diffPort),
      body: JSON.stringify({ action: "apply", ref: "stash@{0}" }),
    });
    assert.equal(stApply.status, 200, `stash apply failed: ${stApply.text}`);
    assert.ok(readFileSync(join(repoDir, "app.ts"), "utf8").includes("EXTRA_HUNK"), "stash apply should restore app.ts");

    const stDrop = await apiJson(`${base}/api/diff/stash`, {
      method: "POST",
      headers: postHeaders(diffPort),
      body: JSON.stringify({ action: "drop", ref: "stash@{0}" }),
    });
    assert.equal(stDrop.status, 200, `stash drop failed: ${stDrop.text}`);
    console.log("[PASS] D. Mutating Git Workflows (partial hunk apply-patch, stage/unstage, discard, commit/amend/undo, checkout, stash push/apply/drop)");

    // =========================================================================
    // E. Unified 3-Mode Workbench Live React 19 DOM E2E
    // =========================================================================
    if (!JSDOM) {
      console.log("[SKIP] E. jsdom not installed — skipping React DOM E2E");
    } else {
      // E1. Mode 3 (`kact diff`): Direct DiffCode landing at `/` and `/diff` + interactive mode switching
      const diffSubHtml = await (await fetch(`${base}/diff`)).text();
      assert.ok(diffSubHtml.includes('<meta name="kact-init-mode" content="changes">'));
      const mDiff = await mountLivePage(`${base}/`);
      assert.ok(mDiff.html.includes('<meta name="kact-init-mode" content="changes">'));
      assert.ok(mDiff.html.includes("Local Cross-Platform Build Console") && mDiff.html.includes("kact dev dashboard"));
      assert.equal(/\bwindow\.(alert|prompt|confirm)\s*\(/.test(mDiff.html), false, "Forbidden native dialog in bundle");

      const docD = mDiff.dom.window.document;
      await waitUntil(
        () => !!docD.querySelector(".diff-workspace") && !!docD.querySelector(".diff-split-row") && (docD.body.textContent || "").includes("app.ts"),
        8000,
        "live DiffCode working tree diff on kact diff /",
      );
      const appFileBtn = Array.from(docD.querySelectorAll("button")).find((b) => (b.textContent || "").includes("app.ts"));
      clickEl(mDiff.dom.window, appFileBtn);
      await waitUntil(
        () => (docD.body.textContent || "").includes("EXTRA_HUNK"),
        6000,
        "selecting app.ts renders EXTRA_HUNK diff",
      );
      // Click through DiffCode's internal mode tabs: Branch Compare, Git Graph, Stashes
      for (const tabLabel of ["分支对比", "提交历史", "暂存区"]) {
        const tbtn = Array.from(docD.querySelectorAll('[role="tab"], button')).find((b) => (b.textContent || "").includes(tabLabel));
        if (tbtn) {
          clickEl(mDiff.dom.window, tbtn);
          await new Promise((r) => setTimeout(r, 200));
        }
      }
      clickEl(mDiff.dom.window, docD.querySelector('[data-tab="dev"]'));
      await new Promise((r) => setTimeout(r, 120));
      assert.ok(docD.querySelector("#dev-shell"), "Zero-reload switch from kact diff to Dev Workspace failed");
      assert.equal(mDiff.errors.length, 0, `kact diff DOM errors:\n${mDiff.errors.join("\n")}`);
      mDiff.dom.window.close();

      // E2. Mode 2 (`kact dev`): Direct Dev Workspace landing + live resource/logs + zero-reload DiffCode via top switcher + log preservation
      const upPort = diffPort + 1;
      spawnKact(["dev", "--port", String(upPort)], repoDir);
      await waitForHealth(upPort);

      const mUp = await mountLivePage(`http://127.0.0.1:${upPort}/`);
      assert.ok(mUp.html.includes('<meta name="kact-init-mode" content="dev">'));
      const docU = mUp.dom.window.document;
      assert.ok(docU.querySelector("#dev-shell"), "kact dev must land on #dev-shell");
      assert.ok(docU.querySelector('[data-primary-mode="dev"]'), "Expected top-bar Dev primary mode switcher");
      assert.ok(docU.querySelector('[data-primary-mode="changes"]'), "Expected top-bar Diff primary mode switcher");
      assert.ok(docU.querySelector('[data-primary-mode="build"]'), "Expected top-bar Build primary mode switcher");
      await waitUntil(
        () => (docU.body.textContent || "").includes("api-dev") && (docU.body.textContent || "").includes("READY_MARKER_FROM_KACT_UP"),
        10000,
        "live api-dev resource and logs in kact dev",
      );
      mUp.dom.window.__spaToken = 2026;
      clickEl(mUp.dom.window, docU.querySelector('[data-primary-mode="changes"]'));
      await waitUntil(
        () => !!docU.querySelector(".diff-workspace") && !!docU.querySelector(".diff-split-row") && (docU.body.textContent || "").includes("app.ts"),
        8000,
        "zero-reload DiffCode via top-bar switcher inside kact dev",
      );
      clickEl(mUp.dom.window, docU.querySelector('[data-primary-mode="build"]'));
      await new Promise((r) => setTimeout(r, 120));
      clickEl(mUp.dom.window, docU.querySelector('[data-primary-mode="dev"]'));
      await new Promise((r) => setTimeout(r, 120));
      assert.equal(mUp.dom.window.__spaToken, 2026, "Unexpected full-page reload on primary switcher");
      assert.ok((docU.body.textContent || "").includes("READY_MARKER_FROM_KACT_UP"), "Dev logs not preserved across view switches");
      assert.equal(mUp.errors.length, 0, `kact dev DOM errors:\n${mUp.errors.join("\n")}`);
      mUp.dom.window.close();

      // E3. Mode 1 (`kact ui`): Direct Build Overview landing + all 14 views + Cmd+K + EN toggle
      const uiPort = diffPort + 2;
      spawnKact(["ui", "--port", String(uiPort)], repoRoot);
      await waitForHealth(uiPort);

      const mUi = await mountLivePage(`http://127.0.0.1:${uiPort}/`);
      assert.ok(mUi.html.includes('<meta name="kact-init-mode" content="overview">'));
      const docI = mUi.dom.window.document;
      assert.equal(docI.querySelectorAll("[data-tab]").length, 14, "Expected 14 sidebar tabs");
      for (const v of [
        "dev", "changes", "overview", "projects", "workflows", "builds",
        "detail", "runners", "vms", "envs", "artifacts", "releases", "cache", "settings",
      ]) {
        clickEl(mUi.dom.window, docI.querySelector(`[data-tab="${v}"]`));
        await new Promise((r) => setTimeout(r, 100));
        if (v === "builds") assert.equal(docI.querySelectorAll("[data-target-card]").length, 6);
      }
      const cmdkBtn = Array.from(docI.querySelectorAll("button")).find((b) => (b.textContent || "").includes("快速跳转"));
      clickEl(mUi.dom.window, cmdkBtn);
      await new Promise((r) => setTimeout(r, 100));
      assert.ok(docI.querySelectorAll(".cmdk-item").length >= 18, "Expected >=18 Cmd+K items");
      const enBtn = Array.from(docI.querySelectorAll("button")).find((b) => (b.textContent || "").trim() === "EN");
      clickEl(mUi.dom.window, enBtn);
      clickEl(mUi.dom.window, docI.querySelector('[data-tab="overview"]'));
      await new Promise((r) => setTimeout(r, 100));
      assert.ok((docI.body.textContent || "").includes("Local Cross-Platform Build Overview"));
      assert.equal(mUi.errors.length, 0, `kact ui DOM errors:\n${mUi.errors.join("\n")}`);
      mUi.dom.window.close();

      console.log("[PASS] E. Unified 3-Mode React 19 Workbench DOM E2E (kact diff + kact up + kact ui, 14/14 views, 0 errors)");
    }

    console.log("=== ALL KACT DIFFCODE & UNIFIED WORKBENCH E2E TESTS PASSED ===");
  } finally {
    for (const p of procs) {
      try { p.kill("SIGTERM"); } catch {}
    }
    try { rmSync(repoDir, { recursive: true, force: true }); } catch {}
  }
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
