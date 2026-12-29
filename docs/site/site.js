/* KAct Website Interactive Runtime — 1:1 Aligned with Klang KUI Transitions, Syntax & FAB */
(function () {
  const rootEl = document.documentElement;
  const isZh = rootEl.getAttribute("data-lang") !== "en";
  const isReducedMotion = () => !!(window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches);

  /* ---------- 0. Accurate Single-Pass Syntax Highlighter (never breaks HTML tags) ---------- */
  const esc = (s) => s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");

  const highlightLine = (raw, lang) => {
    const mode = (lang || "").toLowerCase();
    // Whole-line comments
    if (/^\s*(\/\/|#|\*\\)/.test(raw)) return `<span class="co">${esc(raw)}</span>`;
    // YAML key: value lines
    if (mode === "yaml" || mode === "yml") {
      const m = raw.match(/^(\s*-?\s*)([A-Za-z0-9_.-]+)(:)(\s*)(.*)$/);
      if (m) {
        return `${esc(m[1])}<span class="fu">${esc(m[2])}</span><span class="op">:</span>${esc(m[4])}${highlightTokens(m[5], mode)}`;
      }
    }
    return highlightTokens(raw, mode);
  };

  const highlightTokens = (line, mode) => {
    const KW = new Set([
      "workspace", "local_resource", "k8s_resource", "live_update", "vm", "base_image", "mount", "provision",
      "host", "project", "guard", "if", "else", "fn", "let", "var", "return", "true", "false",
      "name", "on", "jobs", "steps", "strategy", "matrix", "runs-on", "uses", "run",
      "kact", "curl", "git", "tlc", "cbmc", "export", "sh", "bash", "make",
    ]);
    const TY = new Set(["arm64", "x64", "hvf", "tcg", "cloudimg", "persistent", "linux", "macos", "windows", "VM", "Targets", "Jobs", "CacheVol"]);
    const tokenRe = /(\/\/.*$|#.*$|\\\*.*$|"(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*'|\$\{\{[^}]*\}\}|\$[A-Za-z_][A-Za-z0-9_]*|--?[A-Za-z][A-Za-z0-9-]*|\b\d+(?:\.\d+)?(?:GiB|MB|ms|G|s)?\b|\b[A-Za-z_][A-Za-z0-9_-]*\b(?=\s*=)|\b[A-Za-z_][A-Za-z0-9_-]*\b)/g;
    let out = "", last = 0, m;
    while ((m = tokenRe.exec(line)) !== null) {
      if (m.index > last) out += esc(line.slice(last, m.index));
      const tok = m[0];
      if (tok.startsWith("//") || tok.startsWith("#") || tok.startsWith("\\*")) {
        out += `<span class="co">${esc(tok)}</span>`;
      } else if (tok.startsWith('"') || tok.startsWith("'")) {
        out += `<span class="st">${esc(tok)}</span>`;
      } else if (tok.startsWith("${{") || tok.startsWith("$")) {
        out += `<span class="cn">${esc(tok)}</span>`;
      } else if (tok.startsWith("-")) {
        out += `<span class="bu">${esc(tok)}</span>`;
      } else if (/^\d/.test(tok)) {
        out += `<span class="dv">${esc(tok)}</span>`;
      } else if (KW.has(tok)) {
        out += `<span class="kw">${esc(tok)}</span>`;
      } else if (TY.has(tok)) {
        out += `<span class="dt">${esc(tok)}</span>`;
      } else if (line.slice(tokenRe.lastIndex).match(/^\s*=/)) {
        out += `<span class="fu">${esc(tok)}</span>`;
      } else {
        out += esc(tok);
      }
      last = tokenRe.lastIndex;
    }
    if (last < line.length) out += esc(line.slice(last));
    return out;
  };

  const highlightCode = (raw, lang) => raw.split("\n").map((l) => highlightLine(l, lang)).join("\n");

  /* ---------- 1. KUI Reversible Frozen-Viewport Theme Wipe (1:1 with Klang) ---------- */
  (function initThemeWipe() {
    let wipeState = null;
    let epoch = 0;

    const isDarkNow = () => rootEl.getAttribute("data-theme") === "dark";
    const intentNow = () => (wipeState ? wipeState.intent : isDarkNow());
    const nameOf = (dark) => (dark ? "dark" : "light");

    const releaseWipe = () => {
      if (wipeState) {
        if (wipeState.layer && wipeState.layer.parentNode) wipeState.layer.remove();
        wipeState.animations.forEach((a) => { try { a.cancel(); } catch (_) {} });
        wipeState = null;
      }
      rootEl.removeAttribute("data-kui-theme-intent");
    };

    const openingMaskPath = (el) => {
      const r = el.getBoundingClientRect();
      const l = r.left, t = r.top, rt = r.left + r.width, b = r.top + r.height, rad = 8;
      return `<path fill="black" d="M${l + rad} ${t}H${rt - rad}Q${rt} ${t} ${rt} ${t + rad}V${b - rad}Q${rt} ${b} ${rt - rad} ${b}H${l + rad}Q${l} ${b} ${l} ${b - rad}V${t + rad}Q${l} ${t} ${l + rad} ${t}Z"/>`;
    };

    const cloneNodeSafe = (src, scrolls) => {
      if (src.nodeType === 3) return src.cloneNode(false);
      if (src.nodeType !== 1) return null;
      const tag = src.tagName;
      if (tag === "SCRIPT" || tag === "STYLE" || tag === "LINK" || src.hasAttribute("data-kui-surface")) return null;
      const copy = src.cloneNode(false);
      copy.removeAttribute("id");
      if (src.scrollTop || src.scrollLeft) scrolls.push([copy, src.scrollLeft, src.scrollTop]);
      if (!src.hasAttribute("hidden")) {
        for (let ch = src.firstChild; ch; ch = ch.nextSibling) {
          const c = cloneNodeSafe(ch, scrolls);
          if (c) copy.appendChild(c);
        }
      }
      return copy;
    };

    const freezeOutgoing = (fromTheme, triggerEl) => {
      if (!document.body || typeof document.body.animate !== "function") return null;
      const layer = document.createElement("div");
      layer.setAttribute("data-kui-surface", fromTheme);
      layer.setAttribute("aria-hidden", "true");
      const vp = document.createElement("div");
      vp.className = "kui-frozen-viewport";
      const scrolls = [];
      for (let i = 0; i < document.body.children.length; i++) {
        const n = cloneNodeSafe(document.body.children[i], scrolls);
        if (n) vp.appendChild(n);
      }
      if (triggerEl) {
        const w = rootEl.clientWidth || window.innerWidth || 1;
        const h = window.innerHeight || 1;
        const svg = `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${w} ${h}"><mask id="cuts"><rect width="100%" height="100%" fill="white"/>${openingMaskPath(triggerEl)}</mask><rect width="100%" height="100%" fill="white" mask="url(#cuts)"/></svg>`;
        vp.style.maskImage = `url("data:image/svg+xml,${encodeURIComponent(svg)}")`;
        vp.style.webkitMaskImage = vp.style.maskImage;
      }
      layer.appendChild(vp);
      document.body.appendChild(layer);
      vp.scrollTo(window.scrollX || 0, window.scrollY || 0);
      scrolls.forEach(([el, sx, sy]) => { el.scrollLeft = sx; el.scrollTop = sy; });
      const opts = { duration: 380, easing: "cubic-bezier(.22,1,.36,1)", fill: "both" };
      const a1 = layer.animate({ transform: ["translateX(0%)", "translateX(100%)"] }, opts);
      const a2 = vp.animate({ transform: ["translateX(0%)", "translateX(-100%)"] }, opts);
      return { layer, animations: [a1, a2] };
    };

    const toggleTheme = (triggerEl) => {
      const dark = !intentNow();
      try { localStorage.setItem("kact-site-theme", nameOf(dark)); } catch (_) {}
      const ep = ++epoch;
      if (wipeState) {
        wipeState.intent = dark;
        const rev = dark !== wipeState.to;
        wipeState.animations.forEach((a) => { a.playbackRate = rev ? -1 : 1; a.play(); });
        rootEl.setAttribute("data-kui-theme-intent", nameOf(dark));
        if (!rev) rootEl.setAttribute("data-theme", nameOf(dark));
        wipeState.animations[0].finished.then(() => {
          if (ep !== epoch) return;
          if (rev) rootEl.setAttribute("data-theme", nameOf(dark));
          releaseWipe();
        }).catch(() => {});
        return;
      }
      if (isReducedMotion() || document.hidden) {
        rootEl.setAttribute("data-theme", nameOf(dark));
        return;
      }
      const frozen = freezeOutgoing(nameOf(!dark), triggerEl);
      if (!frozen) { rootEl.setAttribute("data-theme", nameOf(dark)); return; }
      wipeState = { layer: frozen.layer, animations: frozen.animations, to: dark, intent: dark };
      rootEl.setAttribute("data-theme", nameOf(dark));
      rootEl.setAttribute("data-kui-theme-intent", nameOf(dark));
      frozen.animations[0].finished.then(() => { if (ep === epoch) releaseWipe(); }).catch(() => {});
    };

    const themeBtn = document.getElementById("k-theme-toggle");
    if (themeBtn) themeBtn.addEventListener("click", () => toggleTheme(themeBtn));
  })();

  /* ---------- 2. Accent Picker & Language Dropdown ---------- */
  const accBtn = document.querySelector("[data-accent-trigger]");
  const accMenu = document.querySelector("[data-accent-menu]");
  const langBtn = document.querySelector("[data-lang-trigger]");
  const langMenu = document.querySelector("[data-lang-menu]");

  const closeMenus = () => {
    if (accBtn) accBtn.setAttribute("aria-expanded", "false");
    if (langBtn && langMenu) { langBtn.setAttribute("aria-expanded", "false"); langMenu.setAttribute("hidden", ""); }
  };

  if (accBtn && accMenu) {
    const syncAccent = (val) => {
      rootEl.setAttribute("data-accent", val);
      accMenu.querySelectorAll(".accent-option").forEach((o) => {
        o.setAttribute("aria-checked", o.getAttribute("data-accent-value") === val ? "true" : "false");
      });
      try { localStorage.setItem("kact-site-accent", val); } catch (_) {}
    };
    syncAccent(rootEl.getAttribute("data-accent") || "neutral");
    accBtn.addEventListener("click", (e) => {
      e.stopPropagation();
      const willOpen = accBtn.getAttribute("aria-expanded") !== "true";
      closeMenus();
      accBtn.setAttribute("aria-expanded", String(willOpen));
    });
    accMenu.querySelectorAll(".accent-option").forEach((opt) => {
      opt.addEventListener("click", () => { syncAccent(opt.getAttribute("data-accent-value") || "neutral"); closeMenus(); });
    });
  }

  if (langBtn && langMenu) {
    langBtn.addEventListener("click", (e) => {
      e.stopPropagation();
      const willOpen = langBtn.getAttribute("aria-expanded") !== "true";
      closeMenus();
      langBtn.setAttribute("aria-expanded", String(willOpen));
      if (willOpen) langMenu.removeAttribute("hidden");
      else langMenu.setAttribute("hidden", "");
    });
  }
  document.addEventListener("click", closeMenus);

  /* Mobile Nav Drawer */
  const mobBtn = document.getElementById("k-mobile-nav");
  const aside = document.querySelector("aside.aside");
  if (mobBtn && aside) {
    mobBtn.addEventListener("click", () => {
      const open = aside.classList.toggle("is-open");
      mobBtn.setAttribute("aria-expanded", String(open));
    });
  }

  /* ---------- 3. Sliding Capsule Pill Bar Indicator (1:1 with Klang) ---------- */
  const syncPillBar = (bar, animate) => {
    const ind = bar.querySelector(":scope > .k-pill-indicator");
    const active = bar.querySelector('.k-pill-tab[aria-pressed="true"]');
    if (!ind || !active) return;
    if (animate) bar.setAttribute("data-indicator-animate", "");
    bar.style.setProperty("--pill-x", active.offsetLeft + "px");
    bar.style.setProperty("--pill-y", active.offsetTop + "px");
    bar.style.setProperty("--pill-w", active.offsetWidth + "px");
    bar.style.setProperty("--pill-h", active.offsetHeight + "px");
    bar.setAttribute("data-indicator-ready", "");
  };
  const pillBars = Array.from(document.querySelectorAll("[data-k-pill-bar]"));
  pillBars.forEach((b) => syncPillBar(b, false));
  window.addEventListener("resize", () => pillBars.forEach((b) => syncPillBar(b, false)));

  /* ---------- 4. Hero 3D Ticket Reel + Command Dock ---------- */
  const reel = document.querySelector("[data-k-reel]");
  const cmdTabs = Array.from(document.querySelectorAll(".k-cmd-tab"));
  const cmdCode = document.getElementById("k-hero-cmd");
  const cmdCopy = document.getElementById("k-hero-cmd-copy");

  if (reel) {
    const tickets = Array.from(reel.querySelectorAll(".k-ticket"));
    let idx = 0;
    const renderReel = () => {
      const n = tickets.length;
      tickets.forEach((el, i) => {
        const diff = (i - idx + n) % n;
        el.setAttribute("data-slot", String(diff === 0 ? 0 : diff === 1 ? 1 : -1));
      });
    };
    const nextReel = () => { idx = (idx + 1) % tickets.length; renderReel(); };
    reel.addEventListener("click", nextReel);
    reel.addEventListener("keydown", (e) => { if (e.key === "Enter" || e.key === " ") { e.preventDefault(); nextReel(); } });
    window.setInterval(() => { if (!document.hidden) nextReel(); }, 3400);
  }
  if (cmdTabs.length && cmdCode) {
    cmdTabs.forEach((tab) => {
      tab.addEventListener("click", () => {
        cmdTabs.forEach((t) => t.setAttribute("aria-selected", t === tab ? "true" : "false"));
        cmdCode.textContent = tab.getAttribute("data-cmd") || "";
      });
    });
  }
  if (cmdCopy && cmdCode) {
    cmdCopy.addEventListener("click", () => {
      navigator.clipboard?.writeText(cmdCode.textContent || "");
      const orig = cmdCopy.textContent;
      cmdCopy.setAttribute("data-copied", "true");
      cmdCopy.textContent = isZh ? "已复制" : "Copied";
      window.setTimeout(() => { cmdCopy.removeAttribute("data-copied"); cmdCopy.textContent = orig; }, 1400);
    });
  }

  /* ---------- 5. Live Typing Syntax Showcase (Plain Language + Full Highlight) ---------- */
  const typeCodeEl = document.getElementById("k-type-code");
  if (typeCodeEl) {
    const gutterEl = document.getElementById("k-type-gutter");
    const caretEl = document.getElementById("k-type-caret");
    const fileEl = document.getElementById("k-type-filename");
    const tagEl = document.getElementById("k-type-lang-tag");
    const cmdEl = document.getElementById("k-type-cmd");
    const verdictEl = document.getElementById("k-type-verdict");
    const termEl = document.getElementById("k-type-term-out");
    const descEl = document.getElementById("k-type-desc");
    const chipsEl = document.getElementById("k-type-chips");
    const tabs = Array.from(document.querySelectorAll(".k-type-tab"));

    const CHAPTERS = {
      dev: {
        file: "kact.kcl", lang: "kcl", langLabel: "KCL · 本地开发", cmd: "$ kact up --port 10350",
        verdict: isZh ? "服务全部就绪" : "ALL SERVICES READY",
        code: `// 一份配置同时启动数据库、K8s 服务与代码热更新
workspace "my-shop" {
  k3s_bundled = true          // 内置轻量 K3s，免装 Docker Desktop
}

local_resource "postgres" {
  cmd = "docker compose up postgres"
  readiness_probe = "tcp://127.0.0.1:5432"
}

k8s_resource "api-server" {
  deps = ["postgres"]         // 等数据库就绪后再启动接口
  live_update {
    sync = ["./src", "/app/src"]
    run  = "k build server.k -o /app/server"
  }
}`,
        term: [
          { cls: "k-term-dim", txt: "[00:00.1] 读取 kact.kcl（共 2 个服务，自动按依赖顺序启动）" },
          { cls: "k-term-ok", txt: "[00:00.4] ✓ 内置 K3s v1.37.7 已就绪 (127.0.0.1:6443)" },
          { cls: "k-term-ok", txt: "[00:01.2] ✓ postgres 就绪 → 自动拉起 api-server" },
          { cls: "k-term-ok", txt: "[00:01.9] ✓ 检测到源码改动，180ms 热同步完成" },
          { cls: "k-term-dim", txt: "[00:02.0] 本地日志面板 → http://127.0.0.1:10350/" },
        ],
        desc: isZh
          ? "日常写代码只需敲一条 `kact up`：本机进程和容器按顺序拉起，改代码自动热更新，退出时按逆序一键清理，绝不留僵尸进程。"
          : "Run one `kact up` for daily coding: start local services & K8s together, hot-sync edits in 180ms, and clean up every child process on exit.",
        chips: isZh ? ["自带 K3s", "改代码热更新", "按依赖顺序启动", "退出自动清理"] : ["Bundled K3s", "Hot Reload", "Ordered Startup", "Clean Exit"],
      },
      cross: {
        file: ".kact/build.kcl", lang: "kcl", langLabel: "KCL · 六平台打包", cmd: "$ kact build --project kstudio --targets all",
        verdict: isZh ? "6 个安装包已生成" : "6 INSTALLERS BUILT",
        code: `// 一台 32G Mac 自动编出 macOS / Windows / Linux 全部 6 个版本
host {
  ram_limit_gb     = 32
  reserve_host_gb  = 7        // 永远给 macOS 留出 7G，办公不卡顿
  max_guest_ram_gb = 13       // 虚拟机总内存上限
  max_parallel_vms = 2        // 最多同时跑 2 台虚拟机
}

project "kstudio" {
  workflow = ".github/workflows/cross-build.yml"
  targets  = [
    "darwin-arm64", "darwin-x64",
    "win32-arm64",  "win32-x64",
    "linux-arm64",  "linux-x64",
  ]
}`,
        term: [
          { cls: "k-term-dim", txt: "[计划] 6 个目标平台 → 自动拆分为 3 个波次（并发上限 2 台 VM）" },
          { cls: "k-term-ok", txt: "[波次 1] 本机编 macOS + Linux HVF 虚拟机同时交叉编译 ✓" },
          { cls: "k-term-ok", txt: "[波次 2] 在 Linux HVF 上飞快编完 Windows & Linux-x64 二进制 ✓" },
          { cls: "k-term-ok", txt: "[波次 3] 进入对应系统虚拟机打包 DMG / EXE / AppImage 并冒烟 ✓" },
          { cls: "k-term-ok", txt: "[完成] 6 份安装包与 SHA-256 校验值已存入本地产物库" },
        ],
        desc: isZh
          ? "不用买 3 台电脑，也不用在 GitHub Actions 排队。KAct 把耗时的编译任务放到原生与硬件加速虚拟机里完成，再交给目标系统打包验证。"
          : "No extra build boxes or CI queues. KAct compiles heavy workloads natively or on HVF, then hands minimal packaging & smoke tests to target VMs.",
        chips: isZh ? ["6 种架构全覆盖", "32G 内存防卡死", "自带网页控制台", "产物自动算校验值"] : ["6 Target Arches", "32G RAM Guard", "Web Console", "Auto SHA-256"],
      },
      vm: {
        file: ".kact/vms.kcl", lang: "kcl", langLabel: "KCL · 代码化虚拟机", cmd: "$ kact vm up && kact vm start linux-arm64-builder --wait && kact vm ssh linux-arm64-builder",
        verdict: isZh ? "免配 SSH · 可秒级重置" : "ZERO-CONFIG SSH · INSTANT RESET",
        code: `// 像 Vagrant 一样把构建虚拟机配置放进 Git 管理
vm "linux-arm64-builder" {
  os = "linux"  arch = "arm64"  accel = "hvf"
  vcpus = 4     ram_mb = 4096   mode = "persistent"   // 调配 ram_mb/vcpus 不重建模板

  base_image {
    kind    = "cloudimg"       // 自动下载 + SHA-256 校验 + 镜像加速
    mirrors = ["https://mirrors.tuna.tsinghua.edu.cn/ubuntu-cloud-images/..."]
    sha256  = "e3b0c442...855"
  }
  mount "cargo-xwin-cache" { target = "/mnt/kact-cache" }
  provision "tools" { layer = "tools" script = "provision/xwin.sh" }
}`,
        term: [
          { cls: "k-term-ok", txt: "[安全检查] ✓ Git 卫生通过；自动生成独立 Ed25519 密钥并注入 seed.iso" },
          { cls: "k-term-dim", txt: "[三层 CoW] L0 只读云镜像 → L1 工具链快照（与 ram_mb 解耦）→ L2 增量盘" },
          { cls: "k-term-ok", txt: "[压力守卫] 32G 宿主机计入可回收缓存，支持 --ram 降配与 QMP+SSH+cloud-init 等待 ✓" },
          { cls: "k-term-ok", txt: "[运维完备] kact vm ssh / cp / logs / gc / init-windows / verify-win-pe 开箱即用 ✓" },
        ],
        desc: isZh
          ? "团队里再也不用手工下载云镜像、拼 SSH 端口或维护脆弱脚本。把 `.kact/vms.kcl` 提交进 Git，一条命令完成镜像加速下载、密钥注入、三层快照与直连 SSH。"
          : "Stop hand-downloading cloud images or copying SSH ports. Commit `.kact/vms.kcl` to Git for mirror-accelerated cloudimg convergence, auto SSH keys, 3-layer CoW, and `kact vm ssh`.",
        chips: isZh ? ["镜像加速 + 自动 SSH", "指纹与内存解耦", "<0.1 秒还原", "模板 GC & Win 预检"] : ["Mirror + Auto SSH", "Decoupled L1 Hash", "<0.1s Reset", "Template GC & Win PE"],
      },
      gha: {
        file: ".github/workflows/ci.yml", lang: "yaml", langLabel: "YAML · 本地跑 GHA", cmd: "$ kact push --dry-run -W .github/workflows/ci.yml",
        verdict: isZh ? "零修改本地兼容" : "100% LOCAL COMPAT",
        code: `# 直接跑你仓库里现成的 GitHub Actions 配置，一行都不用改
name: Cross Platform CI
on: [push, workflow_dispatch]
jobs:
  build:
    strategy:
      matrix:
        os: [macos, linux, windows]
        arch: [arm64, x64]
    runs-on: [self-hosted, \${{ matrix.os }}, \${{ matrix.arch }}]
    steps:
      - uses: actions/checkout@v4
      - run: ./scripts/build && ./scripts/test`,
        term: [
          { cls: "k-term-dim", txt: "[解析] 已展开 matrix 矩阵，共 6 个跨平台任务" },
          { cls: "k-term-ok", txt: "[路由] macos/arm64 → 本机原生执行器" },
          { cls: "k-term-ok", txt: "[路由] linux/arm64 → 本地硬件加速虚拟机 (HVF)" },
          { cls: "k-term-ok", txt: "[脱敏] 日志自动隐藏 GitHub Token 与签名密钥" },
        ],
        desc: isZh
          ? "不用为 KAct 重写私有 YAML。仓库里标准的 `.github/workflows/*.yml` 直接在本机跑，既省下昂贵的云端 Runner 费用，又能本地秒级调试 CI。"
          : "No proprietary workflow lock-in. Run standard `.github/workflows/*.yml` right on your laptop — zero cloud runner bills and instant CI debugging.",
        chips: isZh ? ["零私有语法", "矩阵任务展开", "日志自动脱敏", "省下云端账单"] : ["Standard YAML", "Matrix Jobs", "Secret Masking", "Zero Cloud Cost"],
      },
      release: {
        file: "release.sh", lang: "bash", langLabel: "Shell · 安全发版", cmd: "$ kact release verify --project kstudio --tag v0.3.32",
        verdict: isZh ? "6 平台校验通过" : "ALL 6 VERIFIED",
        code: `# 三步安全发版：先验包，再放行自动更新，杜绝 404 事故
# 第 1 步：核对 6 个平台安装包、测试记录与 macOS 公证签名
kact release verify --project kstudio --tag v0.3.32 --commit "$SHA"

# 第 2 步：从公网真实试下 GitHub Release 资产并核对 SHA-256
kact release probe --repo kense-labs/kstudio --tag v0.3.32

# 第 3 步：前两步全通过，才解锁生成并发布 latest.json 更新清单
kact release stage --project kstudio --tag v0.3.32 --stage-dir ./dist`,
        term: [
          { cls: "k-term-ok", txt: "[第 1 步] ✓ 6/6 安装包齐全、冒烟测试通过、macOS 已公证" },
          { cls: "k-term-ok", txt: "[第 2 步] ✓ 公网下载回读 v0.3.32 全部 32 个文件校验一致" },
          { cls: "k-term-ok", txt: "[第 3 步] ✓ 已安全解锁并生成 SHA256SUMS 与更新清单" },
        ],
        desc: isZh
          ? "最怕发版时某个平台漏传包，用户点升级却报 404。KAct 强制先验完所有平台的公开下载链接与哈希值，才允许发布客户端更新清单。"
          : "Never ship a broken update prompt. KAct verifies every platform asset is publicly downloadable with matching SHA-256 before unlocking update feeds.",
        chips: isZh ? ["防漏传防 404", "公网回读校验", "按架构单独补发", "支持一键回滚"] : ["No 404 Updates", "Public Readback", "Per-Arch Backfill", "Safe Rollback"],
      },
    };

    const keys = Object.keys(CHAPTERS);
    let curKey = "dev", autoCycle = true, timer = null, nextTimer = null;

    const finishChapter = (ch) => {
      typeCodeEl.innerHTML = highlightCode(ch.code, ch.lang);
      gutterEl.textContent = Array.from({ length: ch.code.split("\n").length }, (_, i) => i + 1).join("\n");
      caretEl.classList.add("is-done");
      tagEl.textContent = ch.langLabel;
      verdictEl.textContent = ch.verdict;
      termEl.innerHTML = ch.term.map((l) => `<span class="${l.cls}">${esc(l.txt)}</span>`).join("\n");
      if (autoCycle) {
        nextTimer = window.setTimeout(() => startChapter(keys[(keys.indexOf(curKey) + 1) % keys.length]), 5800);
      }
    };

    const startChapter = (key, instant = false) => {
      window.clearInterval(timer);
      window.clearTimeout(nextTimer);
      curKey = key;
      const ch = CHAPTERS[key];
      tabs.forEach((t) => t.setAttribute("aria-pressed", t.getAttribute("data-type-chapter") === key ? "true" : "false"));
      fileEl.textContent = ch.file;
      cmdEl.textContent = ch.cmd;
      descEl.innerHTML = esc(ch.desc).replace(/`([^`]+)`/g, '<code style="font:450 0.85em var(--mono);padding:0.1rem 0.32rem;border-radius:4px;background:var(--code-bg);border:1px solid var(--border-subtle);color:var(--ink);">$1</code>');
      chipsEl.innerHTML = ch.chips.map((c) => `<span class="k-type-chip">${esc(c)}</span>`).join("");
      if (instant) { finishChapter(ch); return; }
      caretEl.classList.remove("is-done");
      tagEl.textContent = isZh ? "输入演示中…" : "typing…";
      verdictEl.textContent = isZh ? "执行中…" : "running…";
      termEl.innerHTML = `<span class="k-term-dim">${esc(ch.cmd)}</span>`;
      let pos = 0;
      timer = window.setInterval(() => {
        pos = Math.min(ch.code.length, pos + 16);
        const slice = ch.code.slice(0, pos);
        typeCodeEl.innerHTML = highlightCode(slice, ch.lang);
        gutterEl.textContent = Array.from({ length: slice.split("\n").length }, (_, i) => i + 1).join("\n");
        if (pos >= ch.code.length) { window.clearInterval(timer); finishChapter(ch); }
      }, 22);
    };

    tabs.forEach((t) => t.addEventListener("click", () => startChapter(t.getAttribute("data-type-chapter"))));
    document.getElementById("k-type-replay")?.addEventListener("click", () => startChapter(curKey, false));
    document.getElementById("k-type-skip")?.addEventListener("click", () => startChapter(curKey, true));
    const autoBtn = document.getElementById("k-type-auto");
    autoBtn?.addEventListener("click", () => {
      autoCycle = !autoCycle;
      autoBtn.setAttribute("aria-pressed", String(autoCycle));
      if (!autoCycle) window.clearTimeout(nextTimer);
    });
    startChapter("dev", false);
  }

  /* ---------- 6. Interactive Workbench (Plain Language) ---------- */
  const wbTabs = Array.from(document.querySelectorAll("[data-studio-tab]"));
  const wbPanes = Array.from(document.querySelectorAll("[data-studio-pane]"));
  const wbBar = document.querySelector('[data-k-pill-bar="studio"]');
  wbTabs.forEach((tab) => {
    tab.addEventListener("click", () => {
      const target = tab.getAttribute("data-studio-tab");
      wbTabs.forEach((t) => t.setAttribute("aria-pressed", t === tab ? "true" : "false"));
      wbPanes.forEach((p) => {
        if (p.getAttribute("data-studio-pane") === target) p.removeAttribute("hidden");
        else p.setAttribute("hidden", "");
      });
      if (wbBar) syncPillBar(wbBar, true);
    });
  });

  // Tab 1: 32G Mac RAM Guard
  const waveSteps = [
    {
      lineTag: isZh ? "第 1 步 · 检查空闲内存" : "step 1 · check budget", activeLine: 0,
      hostW: 34, vm1W: 0, vm2W: 0, cursor: 35,
      readout: isZh ? "虚拟机已用 0G / 上限 13G" : "Guest 0G / 13G Cap", activeVms: "0 / 2", swap: "0.4 GiB", status: isZh ? "准备就绪" : "Ready",
      narr: isZh ? "收到跨平台任务后，KAct 按本机物理内存自动标定安全水位（16G 机保留 3G、32G 机保留 6G、64G+ 机自动扩容），并支持 `--ram auto` 避免卡死。" : "Before starting any VM, KAct checks host free RAM with a host-RAM-adaptive reserve (3 GiB on 16 GiB, 6 GiB on 32 GiB, 8 GiB on 64+ GiB) and supports `--ram auto`.",
    },
    {
      lineTag: isZh ? "第 2 步 · 本机 + Linux 并行编译" : "step 2 · Native + HVF", activeLine: 1,
      hostW: 34, vm1W: 20, vm2W: 0, cursor: 56,
      readout: isZh ? "虚拟机已用 6G / 上限 13G" : "Guest 6G / 13G Cap", activeVms: "1 / 2", swap: "0.8 GiB", status: isZh ? "波次 1 并行" : "Wave 1 Parallel",
      narr: isZh ? "本机直接编 macOS 版本，同时拉起 1 台硬件加速 Linux 虚拟机（6G）把 Windows 和 Linux 的代码一次性交叉编完。" : "macOS compiles natively while 1 HVF Linux VM (6 GiB) cross-compiles Windows and Linux binaries simultaneously.",
    },
    {
      lineTag: isZh ? "第 3 步 · 最多同时 2 台虚拟机" : "step 3 · 2 VM ceiling", activeLine: 2,
      hostW: 34, vm1W: 20, vm2W: 20, cursor: 76,
      readout: isZh ? "虚拟机已用 12G ≤ 13G" : "Guest 12G ≤ 13G Cap", activeVms: "2 / 2 (上限)", swap: "1.5 GiB", status: isZh ? "满载但流畅" : "Peak Bounded",
      narr: isZh ? "拉起 Windows 虚拟机（6G）做最后一步安装包封装；此时已达 2 台上限，第 3 台会自动排队等前面释放再启动。" : "Windows VM (6 GiB) boots solely for installer packaging; any 3rd VM waits cleanly in queue.",
    },
    {
      lineTag: isZh ? "第 4 步 · Swap 过高自动刹车" : "step 4 · Swap brake", activeLine: 3,
      hostW: 50, vm1W: 20, vm2W: 0, cursor: 72,
      readout: isZh ? "Swap ≥ 4G · 自动限流" : "Swap ≥ 4G · Clamped", activeVms: "1 / 2 (限流)", swap: "4.1 GiB (!)", status: isZh ? "保护宿主机" : "Protected",
      narr: isZh ? "如果你同时开了 IDE 和几十个浏览器标签导致 Swap 飙到 4G，KAct 会自动暂缓启动新虚拟机，保证电脑不死机。" : "If host Swap reaches 4 GiB, KAct pauses new VM launches automatically so your Mac never freezes.",
    },
  ];
  let waveIdx = 0;
  const renderWave = (i) => {
    waveIdx = i;
    const s = waveSteps[i];
    document.querySelectorAll("[data-wave-step]").forEach((b) =>
      b.setAttribute("aria-pressed", Number(b.getAttribute("data-wave-step")) === i ? "true" : "false")
    );
    document.querySelectorAll("#wb-wave-code .k-sim-line").forEach((l) =>
      l.classList.toggle("is-active", Number(l.getAttribute("data-line")) === s.activeLine)
    );
    const set = (id, fn) => { const el = document.getElementById(id); if (el) fn(el); };
    set("wb-wave-line-tag", (e) => (e.textContent = s.lineTag));
    set("wb-ram-host", (e) => (e.style.width = s.hostW + "%"));
    set("wb-ram-vm1", (e) => (e.style.width = s.vm1W + "%"));
    set("wb-ram-vm2", (e) => (e.style.width = s.vm2W + "%"));
    set("wb-sp-cursor", (e) => (e.style.left = s.cursor + "%"));
    set("wb-ram-readout", (e) => (e.textContent = s.readout));
    set("wb-stat-vms", (e) => (e.textContent = s.activeVms));
    set("wb-stat-swap", (e) => (e.textContent = s.swap));
    set("wb-stat-status", (e) => (e.textContent = s.status));
    set("wb-wave-log", (e) => (e.textContent = s.narr));
  };
  document.querySelectorAll("[data-wave-step]").forEach((b) =>
    b.addEventListener("click", () => renderWave(Number(b.getAttribute("data-wave-step"))))
  );
  document.getElementById("wb-wave-next")?.addEventListener("click", () => renderWave((waveIdx + 1) % waveSteps.length));
  if (document.getElementById("wb-ram-host")) renderWave(0);

  // Tab 2: 3-Layer Disk Snapshot
  const COW_ACTIONS = {
    bake_l1: {
      node: "l1", pill: isZh ? "只更新工具层 · 不重装系统" : "Tools Layer Only · 0 OS Reinstall", pillCls: "k-diag-pill--ok",
      detail: isZh ? "升级编译器或改安装脚本时，只重新生成「工具层」快照，完全跳过漫长的操作系统重装，42G 编译缓存完好无损。" : "Updating compiler scripts only rebuilds the tools layer, skipping OS install while keeping 42 GiB caches intact.",
      out: isZh
        ? "$ kact vm provision linux-arm64-builder\n✓ 底层系统盘未变 → 跳过 15 分钟 OS 安装\n✓ 基于系统盘重新封存只读工具层快照 (chmod 0444)\n✓ 独立 42 GiB 编译缓存盘完好无损"
        : "$ kact vm provision linux-arm64-builder\n✓ OS layer unchanged → skipped OS reinstall\n✓ Sealed new read-only tools layer (chmod 0444)\n✓ Detached 42 GiB build cache preserved",
    },
    reset_l2: {
      node: "l2", pill: isZh ? "<0.1 秒恢复干净系统" : "<0.1s Clean Reset", pillCls: "k-diag-pill--ok",
      detail: isZh ? "每次打完包，删除最上层的临时写入盘并瞬间重建，下一次构建又是绝对干净的系统，没有旧版本文件或注册表残留。" : "Drop and recreate the top overlay in <100ms for a guaranteed clean OS on every single build.",
      out: isZh
        ? "$ kact vm reset win11-x64-packager\n✓ 确认虚拟机已安全停机且无任务占用\n✓ 42ms 内重建干净的临时增量盘\n✓ 零历史残留，且独立编译缓存盘零损耗"
        : "$ kact vm reset win11-x64-packager\n✓ Confirmed VM is stopped with 0 active leases\n✓ Recreated fresh overlay disk in 42ms\n✓ Zero leftover files; detached cache untouched",
    },
    export_linux: {
      node: "cache", pill: isZh ? "导出 Linux 镜像包给队友" : "Linux .kbox Exported", pillCls: "k-diag-pill--ok",
      detail: isZh ? "基于开源 Linux 镜像制作的编译机，可以打包成一个压缩文件发给队友，对方导入后直接就能跑。" : "Export open Linux build VMs into a single zstd archive so teammates import and build immediately.",
      out: isZh
        ? "$ kact vm box-export linux-arm64-builder --out linux-arm64.kbox.tar.zst\n✓ 检查来源：开源 Linux Cloud Image（允许分发）\n✓ 自动写入 SHA-256 校验清单元数据\n✓ 队友执行 kact vm box-import 即可秒级复用"
        : "$ kact vm box-export linux-arm64-builder --out linux-arm64.kbox.tar.zst\n✓ Verified open Linux Cloud Image (exportable)\n✓ Wrote metadata.json + SHA256SUMS\n✓ Teammates run `kact vm box-import` to replicate",
    },
    block_win: {
      node: "l0", pill: isZh ? "禁止导出 Windows 镜像 (403)" : "Windows Export Blocked (403)", pillCls: "k-diag-pill--err",
      detail: isZh ? "为了遵守软件授权合规，KAct 从底层硬阻断 Windows 系统镜像导出：Git 里只放无人值守安装脚本，系统盘由每台电脑本地合法导入。" : "To respect OS licensing, KAct hard-blocks exporting Windows disks (403); Git stores scripts only.",
      out: isZh
        ? "$ kact vm box-export win11-x64-packager\n✗ HTTP 403 Forbidden: 禁止导出 Windows 或本地授权系统镜像\n✓ 团队仅通过 Git 同步安装脚本，合法系统介质留在各自本机"
        : "$ kact vm box-export win11-x64-packager\n✗ HTTP 403 Forbidden: exporting Windows or licensed ISO images is blocked\n✓ Only scripts are shared in Git; licensed OS stays local",
    },
  };
  const renderCow = (k) => {
    const a = COW_ACTIONS[k];
    if (!a) return;
    document.querySelectorAll("[data-cow-act]").forEach((b) => b.setAttribute("aria-pressed", b.getAttribute("data-cow-act") === k ? "true" : "false"));
    document.querySelectorAll("[data-cow-node]").forEach((n) => n.classList.toggle("is-selected", n.getAttribute("data-cow-node") === a.node));
    const pill = document.getElementById("wb-cow-pill");
    const det = document.getElementById("wb-cow-detail");
    const out = document.getElementById("wb-cow-out");
    if (pill) { pill.textContent = a.pill; pill.className = "k-diag-pill " + a.pillCls; }
    if (det) det.textContent = a.detail;
    if (out) out.innerHTML = highlightCode(a.out, "bash");
  };
  document.querySelectorAll("[data-cow-act]").forEach((b) => b.addEventListener("click", () => renderCow(b.getAttribute("data-cow-act"))));
  document.querySelectorAll("[data-cow-node]").forEach((n) => n.addEventListener("click", () => {
    const map = { l1: "bake_l1", l2: "reset_l2", cache: "export_linux", l0: "block_win" };
    renderCow(map[n.getAttribute("data-cow-node")] || "bake_l1");
  }));

  // Tab 3: 6-Platform Build Routing
  const ARCH_DATA = {
    "darwin-arm64": { title: isZh ? "macOS ARM64 · 本机原生编译" : "macOS ARM64 · Host Native", tag: "NATIVE", detail: isZh ? "直接在你的 Apple Silicon Mac 上编译、测试、签名并提交 Apple 公证，无需启动任何虚拟机。" : "Compiles, tests, signs, and notarizes directly on Apple Silicon with zero VM overhead.", log: `$ kact build --target darwin-arm64\n# 执行环境: 本机原生 macOS\n# 产出文件: KStudio-arm64.dmg, KStudio-arm64.zip\n# 签名公证: codesign + xcrun notarytool 已通过` },
    "darwin-x64":   { title: isZh ? "macOS Intel x64 · 本机交叉编译" : "macOS Intel x64 · Cross Native", tag: "ROSETTA 2", detail: isZh ? "同样不需要虚拟机：在 ARM64 Mac 上直接交叉编译出 Intel 版应用，并用自带的 Rosetta 2 跑通启动验证。" : "Cross-compiles x86_64 macOS binaries natively and verifies startup under Rosetta 2.", log: `$ kact build --target darwin-x64\n# 执行环境: 本机交叉编译 + Rosetta 2 验证\n# 产出文件: KStudio-x64.dmg, KStudio-x64.zip\n# 签名公证: codesign + Apple Notary 已通过` },
    "linux-arm64":  { title: isZh ? "Linux ARM64 · 硬件加速主力机" : "Linux ARM64 · HVF Workhorse", tag: "HVF 加速", detail: isZh ? "开启 Apple 硬件虚拟化（接近原生速度），既是 Linux ARM64 打包机，也顺便帮 Linux x64 和 Windows 做快速交叉编译。" : "Near-native Apple HVF virtualization — builds Linux ARM64 and cross-compiles Linux x64 & Windows.", log: `$ kact build --target linux-arm64\n# 执行环境: Linux ARM64 虚拟机 (Apple HVF 硬件加速)\n# 产出文件: KStudio-arm64.AppImage, .tar.gz\n# 编译缓存: 挂载 42 GiB 独立持久化缓存盘` },
    "linux-x64":    { title: isZh ? "Linux x64 · 先交叉编译再打包" : "Linux x64 · Cross then Package", tag: "提速 4.7×", detail: isZh ? "重编译在 ARM64 硬件加速机里 5 分钟跑完，x64 模拟机只负责最后 3 分钟的 AppImage 打包和真实启动验证。" : "Heavy compile runs on ARM64 HVF; x64 VM only packages the AppImage and runs a real smoke test.", log: `$ kact build --target linux-x64\n# 第 1 步: Linux ARM64 HVF 交叉编译 (fast)\n# 第 2 步: Linux x64 虚拟机打包 + 启动冒烟\n# 产出文件: KStudio-x64.AppImage, .tar.gz` },
    "win32-arm64":  { title: isZh ? "Windows ARM64 · 单目标精准打包" : "Windows ARM64 · Single-Target", tag: "CARGO-XWIN", detail: isZh ? "在 Linux HVF 虚拟机里用 cargo-xwin 交叉编出 Windows 程序，再传进 Windows 虚拟机用 Inno Setup 封装成 EXE 并实测安装。" : "Cross-compiled via cargo-xwin on HVF, then packaged & smoke-tested with Inno Setup on Windows.", log: `$ kact build --target win32-arm64\n# 第 1 步: cargo-xwin 交叉编译 Windows ARM64\n# 第 2 步: Windows 虚拟机执行 Inno Setup 封装与静默安装测试\n# 产出文件: KStudio-Setup-arm64.exe, .zip` },
    "win32-x64":    { title: isZh ? "Windows x64 · 绕开模拟编译瓶颈" : "Windows x64 · Fast Cross + Win11", tag: "WIN11 + TPM2", detail: isZh ? "不在慢速 x86 模拟机里编 Rust/C++，而是交叉编好二进制后送进带 TPM2 的 Win11 虚拟机，几分钟内打完 EXE 并验证启动。" : "Skips slow x86 emulated compilation; ships the binary into Win11 + TPM2 for fast EXE packaging.", log: `$ kact build --target win32-x64\n# 第 1 步: cargo-xwin 交叉编译 Windows x64\n# 第 2 步: Win11 24H2 虚拟机封装 EXE 并验证安装启动\n# 产出文件: KStudio-Setup-x64.exe, .zip` },
  };
  document.querySelectorAll("[data-arch-id]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const d = ARCH_DATA[btn.getAttribute("data-arch-id")];
      if (!d) return;
      document.querySelectorAll("[data-arch-id]").forEach((b) => b.classList.toggle("is-selected", b === btn));
      const set = (elId, txt) => { const el = document.getElementById(elId); if (el) el.textContent = txt; };
      set("arch-d-title", d.title);
      set("arch-d-tag", d.tag);
      set("arch-d-detail", d.detail);
      const logEl = document.getElementById("arch-d-log");
      if (logEl) logEl.innerHTML = highlightCode(d.log, "bash");
    });
  });

  // Tab 4: Safety Guardrails (Plain Language + Highlighted Rules)
  const FV_DATA = {
    budget: {
      file: "规则 1 · 内存防卡死与进程清理", cmd: "$ tlc VmLeaseAndBudget.tla && cbmc bmc/build_budget.c",
      pill: isZh ? "数学验证通过 · 0 反例" : "VERIFIED · 0 COUNTEREXAMPLES",
      code: `// 无论并发任务以什么顺序到达，永远保证：\n// 1. 所有运行中虚拟机总内存 ≤ 13 GiB\n// 2. 同时最多运行 2 台虚拟机\n// 3. 虚拟机停止或崩溃后绝不残留僵尸虚拟机进程\nInv_GuestRamWithinBudget == SumGuestRam(active) <= 13312\nInv_MaxParallelVms       == Cardinality(active) <= 2`,
      out: isZh ? "✓ TLA+ 全状态检验通过（5/5 规则，0 死锁）\n✓ CBMC 有界模型检验通过（5/5 断言，6/6 覆盖）" : "✓ TLA+ passed (5/5 invariants, 0 deadlocks)\n✓ CBMC 6.11 passed (5/5 assertions, 6/6 covers)",
      note: isZh ? "不用担心本地跑 6 个平台把工作 Mac 撑爆，或者强杀任务后后台留下吃内存的孤儿虚拟机。" : "Guarantees local 6-arch builds never freeze your Mac or leave orphan VM processes behind.",
    },
    cow: {
      file: "规则 2 · 磁盘分层与 Windows 合规", cmd: "$ tlc VmAsCodeCoW.tla && cbmc bmc/vm_iac_policy.c",
      pill: isZh ? "6 条规则全通过" : "6/6 INVARIANTS PASS",
      code: `// 1. 正在跑构建的虚拟机绝不允许中途重置磁盘\n// 2. 底层系统盘与工具盘永远只读锁定，绝不被污染\n// 3. 独立的 42G 编译缓存盘不受任何重置影响\n// 4. Windows 授权系统镜像在任何路径下都禁止导出\nInv_NoResetWhileLeased        == leases[v] > 0 => ~resetting[v]\nInv_LicensedImageNeverExported == is_licensed[v] => ~exported[v]`,
      out: isZh ? "✓ TLA+ 全状态检验通过（6/6 规则）\n✓ CBMC 策略检查 + 变异体注入 100% 拦截" : "✓ TLA+ passed (6/6 invariants)\n✓ CBMC policy + 2/2 mutants caught",
      note: isZh ? "既保护你辛苦攒下的几十 GB 编译缓存不被误删，也防止误把 Windows 系统镜像导出分享。" : "Protects 40+ GiB build caches from accidental wipes and blocks licensed Windows exports.",
    },
    release: {
      file: "规则 3 · 发版防 404 安全门禁", cmd: "$ tlc ReleaseTwoPhaseGate.tla",
      pill: isZh ? "4 条发布门禁全通过" : "4/4 GATE RULES PASS",
      code: `// 1. 6 个平台安装包全部上传并公网验证前，绝不发布更新清单\n// 2. 正式版强制要求 macOS 包已完成 Apple 签名公证\n// 3. 不同 Git Commit 编出来的包严禁混发到同一个版本\nInv_NoFeedBeforeAllVerified == feed_live => All6PublicVerified`,
      out: isZh ? "✓ TLA+ 发布门禁检验通过（4/4 规则）\n✓ 不存在任何跳过校验直接推更新清单的执行路径" : "✓ TLA+ passed (4/4 invariants)\n✓ Zero paths can publish feeds before all 6 verify",
      note: isZh ? "彻底告别“客户端弹出新版本提示，用户一点更新却报 404 或下载损坏包”的线上事故。" : "Eliminates broken auto-update prompts where users hit 404 or mismatched checksums.",
    },
    dag: {
      file: "规则 4 · 任务顺序与退出清理", cmd: "$ tlc WaveSchedulerDag.tla + Dev TLA+",
      pill: isZh ? "22 条并发规则全通过" : "22/22 CONCURRENCY PASS",
      code: `// 1. 交叉编译没成功前，绝不浪费时间启动下游打包虚拟机\n// 2. 按 Ctrl+C 退出开发环境时，严格按依赖逆序关闭每个服务\nInv_DepOrderPreserved == started[j] => AllDepsSucceeded(j)`,
      out: isZh ? "✓ 波次调度 (4/4) + 开发引擎 (18/18) 全部通过\n✓ MallocScribble 高并发压力测试 20/20 通过" : "✓ Wave DAG (4/4) + Dev Engine (18/18) PASS\n✓ MallocScribble stress suite 20/20 PASS",
      note: isZh ? "保证多任务并行时不乱序、不死锁、退出不卡住。" : "Ensures parallel jobs never run out of order, deadlock, or hang on shutdown.",
    },
  };
  document.querySelectorAll("[data-fv-spec]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const d = FV_DATA[btn.getAttribute("data-fv-spec")];
      if (!d) return;
      document.querySelectorAll("[data-fv-spec]").forEach((b) => b.setAttribute("aria-pressed", b === btn ? "true" : "false"));
      const set = (id, txt) => { const el = document.getElementById(id); if (el) el.textContent = txt; };
      set("wb-fv-file", d.file);
      set("wb-fv-cmd", d.cmd);
      set("wb-fv-pill", d.pill);
      set("wb-fv-out", d.out);
      set("wb-fv-note", d.note);
      const codeEl = document.getElementById("wb-fv-code");
      if (codeEl) codeEl.innerHTML = highlightCode(d.code, "tla");
    });
  });

  // Highlight initial pre-rendered workbench code snippets
  const initPre = (id, lang) => {
    const el = document.getElementById(id);
    if (el) el.innerHTML = highlightCode(el.textContent || "", lang);
  };
  initPre("wb-cow-out", "bash");
  initPre("arch-d-log", "bash");
  initPre("wb-fv-code", "tla");

  /* ---------- 7. Benchmark Gradient Bar Explorer (Plain Language) ---------- */
  const benchRowsEl = document.getElementById("k-bench-rows");
  const benchBar = document.querySelector('[data-k-pill-bar="bench"]');
  if (benchRowsEl) {
    const METRICS = {
      speed: [
        { name: isZh ? "干净虚拟机重置" : "Clean VM Reset", sub: isZh ? "对比重新安装系统 (~35 分钟)" : "vs ~35 min OS reinstall", pct: 98, val: "<0.1 秒" },
        { name: isZh ? "Linux x64 打包" : "Linux x64 Build", sub: isZh ? "对比纯模拟编译 (~38 分钟)" : "vs ~38 min TCG compile", pct: 86, val: "快 4.7× (~8m)" },
        { name: isZh ? "Windows 单架构编译" : "Win Single-Target", sub: isZh ? "不再重复编译双架构" : "No double-target waste", pct: 74, val: "提速 2.0×" },
        { name: isZh ? "更新虚拟机工具脚本" : "Update Tool Script", sub: isZh ? "免重装系统，42G 缓存零损耗" : "0 OS reinstall, cache kept", pct: 92, val: "~2 分钟" },
      ],
      safety: [
        { name: isZh ? "并发与防卡死验证" : "Concurrency Proofs", sub: isZh ? "TLA+ 全部不变量通过" : "TLA+ Build + Dev specs", pct: 100, val: "37 / 37 通过" },
        { name: isZh ? "边界与合规检查" : "Policy & Bounds", sub: isZh ? "CBMC 6.11 + 变异体测试" : "CBMC 6.11 + mutants", pct: 100, val: "12 / 12 覆盖" },
        { name: isZh ? "高并发内存压测" : "Stress Regression", sub: isZh ? "MallocScribble 连续回归" : "MallocScribble stress", pct: 100, val: "20 / 20 通过" },
        { name: isZh ? "实机多系统端到端" : "Real Hardware E2E", sub: isZh ? "macOS + Linux + Win 实测" : "macOS + Linux + Win", pct: 100, val: "3 / 3 通过" },
      ],
    };
    const renderBench = (m, anim) => {
      document.querySelectorAll("[data-bench-metric]").forEach((b) =>
        b.setAttribute("aria-pressed", b.getAttribute("data-bench-metric") === m ? "true" : "false")
      );
      if (benchBar) syncPillBar(benchBar, anim);
      benchRowsEl.innerHTML = (METRICS[m] || METRICS.speed)
        .map((r) =>
          `<div class="k-bench-row"><div class="k-bench-name">${r.name}<small>${r.sub}</small></div>` +
          `<div class="k-bench-track"><span class="k-bench-baseline" aria-hidden="true"></span><div class="k-bench-fill" style="width:${r.pct}%"></div></div>` +
          `<span class="k-bench-val">${r.val}</span></div>`
        ).join("");
    };
    document.querySelectorAll("[data-bench-metric]").forEach((b) =>
      b.addEventListener("click", () => renderBench(b.getAttribute("data-bench-metric"), true))
    );
    renderBench("speed", false);
  }

  /* ---------- 8. Docs Code Copy Buttons & TOC ScrollSpy (1:1 with Klang) ---------- */
  document.querySelectorAll(".kui-copy-btn").forEach((btn) => {
    btn.addEventListener("click", () => {
      const wrap = btn.closest(".kui-code-wrap");
      const code = wrap?.querySelector("pre code") || wrap?.querySelector("pre");
      if (!code) return;
      navigator.clipboard?.writeText((code.textContent || "").replace(/\n$/, ""));
      const orig = btn.textContent;
      btn.setAttribute("data-copied", "true");
      btn.textContent = isZh ? "已复制 ✓" : "Copied ✓";
      window.setTimeout(() => { btn.removeAttribute("data-copied"); btn.textContent = orig; }, 1400);
    });
  });

  (function initDocOutlineSpy() {
    if (rootEl.getAttribute("data-layout") !== "docs") return;
    const links = Array.from(document.querySelectorAll(".doc-outline a[href^='#']"));
    if (!links.length) return;
    const pairs = links
      .map((a) => ({ link: a, el: document.getElementById(decodeURIComponent(a.getAttribute("href").slice(1))) }))
      .filter((p) => p.el);
    if (!pairs.length) return;
    const syncOutline = () => {
      let best = pairs[0];
      for (let i = 0; i < pairs.length; i++) {
        if (pairs[i].el.getBoundingClientRect().top <= 116) best = pairs[i];
        else break;
      }
      pairs.forEach((p) => p.link.classList.toggle("is-active", p === best));
    };
    window.addEventListener("scroll", syncOutline, { passive: true });
    syncOutline();
  })();

  /* ---------- 9. Back-to-Top Scroll Progress Ring FAB (1:1 with Klang) ---------- */
  (function initBackToTopFab() {
    if (document.getElementById("k-btt-fab")) return;
    const label = isZh ? "返回顶部" : "Back to top";
    const btn = document.createElement("button");
    btn.type = "button";
    btn.id = "k-btt-fab";
    btn.className = "k-btt-fab";
    btn.setAttribute("aria-label", label);
    btn.setAttribute("title", label);
    btn.setAttribute("aria-hidden", "true");
    btn.tabIndex = -1;
    btn.innerHTML =
      '<svg class="k-btt-ring" viewBox="0 0 40 40" aria-hidden="true">' +
        '<circle class="k-btt-ring-track" cx="20" cy="20" r="18.5"/>' +
        '<circle class="k-btt-ring-fill" cx="20" cy="20" r="18.5"/>' +
      "</svg>" +
      '<svg class="k-btt-arrow" width="16" height="16" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.65" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">' +
        '<path d="M8 12.5V3.5M4 7.5 8 3.5l4 4"/>' +
      "</svg>";
    document.body.appendChild(btn);

    const ringFill = btn.querySelector(".k-btt-ring-fill");
    const circ = 2 * Math.PI * 18.5;
    if (ringFill) {
      ringFill.style.strokeDasharray = circ.toFixed(2);
      ringFill.style.strokeDashoffset = circ.toFixed(2);
    }

    let rafId = 0;
    const sync = () => {
      rafId = 0;
      const y = window.scrollY || window.pageYOffset || 0;
      const max = Math.max(1, document.documentElement.scrollHeight - window.innerHeight);
      const visible = y > 320;
      btn.classList.toggle("is-visible", visible);
      btn.setAttribute("aria-hidden", visible ? "false" : "true");
      btn.tabIndex = visible ? 0 : -1;
      if (ringFill) {
        const p = Math.min(1, Math.max(0, y / max));
        ringFill.style.strokeDashoffset = (circ * (1 - p)).toFixed(2);
      }
    };
    const schedule = () => { if (!rafId) rafId = window.requestAnimationFrame(sync); };
    btn.addEventListener("click", () => window.scrollTo({ top: 0, behavior: isReducedMotion() ? "auto" : "smooth" }));
    window.addEventListener("scroll", schedule, { passive: true });
    window.addEventListener("resize", schedule, { passive: true });
    sync();
  })();

  /* ---------- 10. Command Palette Search Modal (⌘K) ---------- */
  const backdrop = document.getElementById("k-cmdk-backdrop");
  const input = document.getElementById("k-cmdk-input");
  const resultsEl = document.getElementById("k-cmdk-results");
  const countEl = document.getElementById("k-cmdk-count");
  let indexCache = null;

  const loadIndex = async () => {
    if (indexCache) return indexCache;
    try { indexCache = await (await fetch((window.__KACT_ROOT__ || "./") + "search.json")).json(); }
    catch (_) { indexCache = []; }
    return indexCache;
  };
  const renderSearch = async (q) => {
    const items = await loadIndex();
    const term = (q || "").trim().toLowerCase();
    const filtered = term ? items.filter((it) => (it.title + " " + it.section + " " + it.snippet).toLowerCase().includes(term)) : items.slice(0, 10);
    const root = window.__KACT_ROOT__ || "./";
    resultsEl.innerHTML = filtered.length
      ? filtered.slice(0, 14).map((it, i) =>
          `<a class="kui-cmdk-item${i === 0 ? " is-active" : ""}" href="${root}${it.url}"><strong>${it.title}</strong><small>${it.section} · ${it.snippet}</small></a>`
        ).join("")
      : `<div style="padding:1.5rem;text-align:center;color:var(--muted);font-size:0.86rem;">${isZh ? "没有匹配的文档条目" : "No matching docs"}</div>`;
    if (countEl) countEl.textContent = `${filtered.length} ${isZh ? "条结果" : "results"}`;
  };
  const openCmdk = () => {
    if (!backdrop) return;
    backdrop.classList.add("is-open");
    if (input) { input.value = ""; input.focus(); }
    void renderSearch("");
  };
  const closeCmdk = () => backdrop?.classList.remove("is-open");
  document.querySelectorAll("[data-search-open]").forEach((b) => b.addEventListener("click", openCmdk));
  document.getElementById("k-cmdk-close")?.addEventListener("click", closeCmdk);
  backdrop?.addEventListener("click", (e) => { if (e.target === backdrop) closeCmdk(); });
  input?.addEventListener("input", () => void renderSearch(input.value));
  window.addEventListener("keydown", (e) => {
    if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === "k") {
      e.preventDefault();
      if (backdrop?.classList.contains("is-open")) closeCmdk(); else openCmdk();
    } else if (e.key === "Escape") { closeMenus(); closeCmdk(); }
  });

  /* ---------- 11. Documentation Table Scroll Affordance ---------- */
  (() => {
    const hintText = isZh ? "左右滚动查看完整表格 ↔" : "Scroll horizontally to view full table ↔";
    document.querySelectorAll(".doc-body table").forEach((tbl) => {
      let wrap = tbl.parentElement;
      if (!wrap || !wrap.classList.contains("table-wrap")) {
        wrap = document.createElement("div");
        wrap.className = "table-wrap";
        tbl.parentNode.insertBefore(wrap, tbl);
        wrap.appendChild(tbl);
      }
      if (wrap.dataset.kTableEnhanced === "1") return;
      wrap.dataset.kTableEnhanced = "1";
      let box = wrap.parentElement;
      if (!box || !box.classList.contains("table-box")) {
        box = document.createElement("div");
        box.className = "table-box";
        wrap.parentNode.insertBefore(box, wrap);
        box.appendChild(wrap);
      }
      const hint = document.createElement("div");
      hint.className = "table-scroll-hint";
      hint.setAttribute("aria-hidden", "true");
      hint.textContent = hintText;
      hint.hidden = true;
      box.insertBefore(hint, wrap);
      const syncScroll = () => {
        const maxScroll = wrap.scrollWidth - wrap.clientWidth;
        const scrollable = maxScroll > 2;
        hint.hidden = !scrollable;
        wrap.classList.toggle("can-scroll-left", scrollable && wrap.scrollLeft > 2);
        wrap.classList.toggle("can-scroll-right", scrollable && wrap.scrollLeft < maxScroll - 2);
      };
      wrap.addEventListener("scroll", syncScroll, { passive: true });
      if (typeof ResizeObserver === "function") {
        const ro = new ResizeObserver(syncScroll);
        ro.observe(wrap);
        ro.observe(tbl);
      } else {
        window.addEventListener("resize", syncScroll, { passive: true });
      }
      syncScroll();
    });
  })();
})();


(function initKenseUnifiedMega() {
  var cluster = document.querySelector("[data-kense-nav-cluster]");
  var veil = document.querySelector("[data-kense-nav-veil]");
  if (!cluster || cluster.hasAttribute("data-nav-bound")) return;
  cluster.setAttribute("data-nav-bound", "");
  var openKey = null, timer = 0;
  function clearTimer() { if (timer) { clearTimeout(timer); timer = 0; } }
  function clearHl(scope) {
    if (!scope) return;
    scope.querySelectorAll("[data-mega-col]").forEach(function (col) {
      col.removeAttribute("data-has-highlight");
      var hl = col.querySelector(".kense-mega-highlight");
      if (hl) hl.style.opacity = "0";
    });
  }
  function moveHl(entry) {
    var col = entry.closest("[data-mega-col]");
    if (!col) return;
    var panel = col.closest(".kense-mega-panel");
    if (panel) panel.querySelectorAll("[data-mega-col]").forEach(function (o) {
      if (o !== col) { o.removeAttribute("data-has-highlight"); var h = o.querySelector(".kense-mega-highlight"); if (h) h.style.opacity = "0"; }
    });
    var hl = col.querySelector(".kense-mega-highlight");
    if (!hl) return;
    var cr = col.getBoundingClientRect(), er = entry.getBoundingClientRect();
    col.setAttribute("data-has-highlight", "");
    hl.style.width = er.width.toFixed(1) + "px";
    hl.style.height = er.height.toFixed(1) + "px";
    hl.style.transform = "translate3d(" + (er.left - cr.left).toFixed(1) + "px," + (er.top - cr.top).toFixed(1) + "px,0)";
    hl.style.opacity = "1";
  }
  function setMenu(next) {
    clearTimer();
    if (openKey === next) return;
    openKey = next;
    if (next) cluster.setAttribute("data-menu-active", ""); else cluster.removeAttribute("data-menu-active");
    cluster.querySelectorAll("[data-kense-menu-toggle]").forEach(function (b) {
      b.setAttribute("aria-expanded", b.getAttribute("data-kense-menu-toggle") === next ? "true" : "false");
    });
    cluster.querySelectorAll("[data-kense-mega]").forEach(function (p) {
      var on = p.getAttribute("data-kense-mega") === next;
      if (on) { p.setAttribute("data-open", ""); p.removeAttribute("inert"); p.setAttribute("aria-hidden", "false"); }
      else { p.removeAttribute("data-open"); p.setAttribute("inert", ""); p.setAttribute("aria-hidden", "true"); clearHl(p); }
    });
    if (veil) { if (next) veil.setAttribute("data-open", ""); else veil.removeAttribute("data-open"); }
  }
  cluster.addEventListener("pointerover", function (e) {
    if (e.pointerType === "touch") return;
    clearTimer();
    var btn = e.target.closest && e.target.closest("[data-kense-menu-toggle]");
    if (btn) { clearHl(cluster); if ((window.innerWidth || 1024) >= 760) setMenu(btn.getAttribute("data-kense-menu-toggle")); return; }
    if (e.target.closest && e.target.closest(".company-nav-link")) { setMenu(null); return; }
    var entry = e.target.closest && e.target.closest("[data-mega-entry]");
    if (entry) moveHl(entry); else clearHl(cluster);
  });
  cluster.addEventListener("pointerleave", function (e) {
    if (e.pointerType === "touch") return;
    clearHl(cluster);
    if (!openKey) return;
    clearTimer();
    timer = setTimeout(function () { setMenu(null); timer = 0; }, 175);
  });
  cluster.addEventListener("click", function (e) {
    var btn = e.target.closest && e.target.closest("[data-kense-menu-toggle]");
    if (btn) { e.preventDefault(); var k = btn.getAttribute("data-kense-menu-toggle"); setMenu(openKey === k ? null : k); return; }
    if (e.target.closest && e.target.closest(".kense-mega-panel a")) setMenu(null);
  });
  if (veil) veil.addEventListener("click", function () { setMenu(null); });
  document.addEventListener("keydown", function (e) { if (e.key === "Escape" && openKey) setMenu(null); });
})();
