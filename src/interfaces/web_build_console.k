// Interfaces Layer: Embedded Single-File KUI Local Cross-Platform Build Console
// Served at `GET /` when running `kact ui` (and `GET /build` or `/ui` when running `kact up`).
// Strictly adheres to Kense KUI Design System (exact Light/Dark tokens from web_dashboard.k,
// official Kense SVG brand mark, monochrome Lucide icons, KUI controls, zero alert()/prompt()/confirm(),
// EN/ZH i18n, Cmd+K Command Palette, SVG curved Bezier cross-compile DAG, and live SSE terminal logs).

namespace web_build_console;

import std;
import .kui_web;

fn append_bc_styles(out: u8[>..]&) {
    out.append("<style>");
    // Exact KUI Light & Dark Tokens (shared with web_dashboard.k / KStudio / KCode)
    out.append(":root,html[data-theme=\"light\"]{");
    out.append("--ink:#09090b;--on-ink:#ffffff;--bg:#f8f8f8;--surface:#ffffff;--canvas:#ffffff;--surface-muted:#f4f4f4;");
    out.append("--text-secondary:#4a4a4a;--muted:#595959;--hairline:rgba(0,0,0,.055);--border:rgba(0,0,0,.085);--border-strong:rgba(0,0,0,.16);");
    out.append("--accent:#09090b;--accent-ink:#ffffff;--accent-subtle:#f4f4f4;");
    out.append("--success:#146c34;--success-subtle:color-mix(in srgb,#16a34a 10%,transparent);");
    out.append("--warning:#9a4406;--warning-subtle:color-mix(in srgb,#d97706 11%,transparent);");
    out.append("--danger:#b42318;--danger-subtle:color-mix(in srgb,#b42318 9%,transparent);");
    out.append("--info:#0070d6;--info-subtle:color-mix(in srgb,#0070d6 9%,transparent);");
    out.append("--brand:#171717;--on-brand:#ffffff;--focus:var(--accent);");
    out.append("--log-bg:#ffffff;--log-ink:#18181b;--log-ts:#737373;");
    out.append("--syn-key:#0f56b3;--syn-str:#166534;--syn-num:#9a3412;--syn-kw:#6d28d9;--syn-cmt:#737373;--syn-punc:#737373;");
    out.append("--shadow-xs:0 1px 2px rgba(0,0,0,.035);--shadow-sm:0 2px 8px rgba(0,0,0,.05);--shadow-md:0 14px 36px rgba(0,0,0,.11),0 2px 6px rgba(0,0,0,.04);");
    out.append("--radius:8px;--radius-full:9999px;");
    out.append("--m-instant:80ms;--m-snappy:120ms;--m-smooth:220ms;--m-morph:260ms;--ease:cubic-bezier(.22,1,.36,1);");
    out.append("--font:\"Geist Variable\",\"Inter\",-apple-system,BlinkMacSystemFont,\"PingFang SC\",\"Noto Sans SC\",\"Segoe UI\",sans-serif;");
    out.append("--mono:\"Geist Mono\",\"Fira Code Variable\",ui-monospace,SFMono-Regular,Menlo,Consolas,monospace;");
    out.append("color-scheme:light}");

    out.append("html[data-theme=\"dark\"]{");
    out.append("--ink:#fafafa;--on-ink:#0e0e10;--bg:#0e0e10;--surface:#161619;--canvas:#0a0a0c;--surface-muted:#1f1f23;");
    out.append("--text-secondary:#a8a8b2;--muted:#8a8a95;--hairline:rgba(255,255,255,.06);--border:rgba(255,255,255,.10);--border-strong:rgba(255,255,255,.20);");
    out.append("--accent:#f4f4f5;--accent-ink:#111113;--accent-subtle:#1f1f23;");
    out.append("--success:#4ade80;--success-subtle:rgba(16,185,129,.15);");
    out.append("--warning:#fbbf24;--warning-subtle:rgba(245,158,11,.15);");
    out.append("--danger:#f97066;--danger-subtle:rgba(239,68,68,.15);");
    out.append("--info:#60a5fa;--info-subtle:rgba(96,165,250,.15);");
    out.append("--brand:#f4f4f5;--on-brand:#111113;--focus:var(--accent);");
    out.append("--log-bg:#0a0a0c;--log-ink:#e4e4e7;--log-ts:#8b8b96;");
    out.append("--syn-key:#93c5fd;--syn-str:#86efac;--syn-num:#fdba74;--syn-kw:#c4b5fd;--syn-cmt:#71717a;--syn-punc:#71717a;");
    out.append("--shadow-xs:0 1px 2px rgba(0,0,0,.35);--shadow-sm:0 3px 12px rgba(0,0,0,.45);--shadow-md:0 20px 48px rgba(0,0,0,.72),0 0 0 1px rgba(255,255,255,.08);");
    out.append("color-scheme:dark}");

    out.append("*,*::before,*::after{box-sizing:border-box}");
    out.append("html,body{margin:0;height:100%;overflow:hidden}");
    out.append("body{background:var(--bg);color:var(--ink);font:400 13.5px/1.45 var(--font);letter-spacing:-0.011em;-webkit-font-smoothing:antialiased;display:flex;flex-direction:column;transition:background-color 180ms var(--ease),color 180ms var(--ease)}");
    out.append("::-webkit-scrollbar{width:6px;height:6px}::-webkit-scrollbar-track{background:transparent}::-webkit-scrollbar-thumb{background:var(--border-strong);border-radius:var(--radius-full)}::-webkit-scrollbar-thumb:hover{background:var(--muted)}");
    out.append("[data-kui-control]{font:inherit;color:inherit;cursor:pointer;touch-action:manipulation;outline:none}");
    out.append("[data-kui-control]:focus-visible,.nav-item:focus-visible,.tcard:focus-visible,.dag-node:focus-visible{outline:2px solid var(--focus);outline-offset:2px}");
    out.append("[data-kui-control]:disabled{opacity:.48;cursor:default;pointer-events:none}");
    out.append(".ic{width:14px;height:14px;flex-shrink:0;display:block;pointer-events:none}.ic.xs{width:12px;height:12px}.ic.md{width:16px;height:16px}");
    out.append(".mono{font-family:var(--mono);font-variant-numeric:tabular-nums}");

    // KUI Buttons
    out.append(".kui-btn{display:inline-flex;align-items:center;justify-content:center;gap:6px;height:30px;padding:0 11px;border-radius:var(--radius);border:1px solid var(--border);background:var(--surface);color:var(--ink);font-size:12.5px;font-weight:500;line-height:1;white-space:nowrap;box-shadow:var(--shadow-xs);transition:background-color var(--m-snappy) var(--ease),border-color var(--m-snappy) var(--ease),color var(--m-snappy) var(--ease),transform var(--m-snappy) var(--ease)}");
    out.append(".kui-btn:hover{background:var(--surface-muted);border-color:var(--border-strong)}");
    out.append(".kui-btn:active{transform:scale(.975)}");
    out.append(".kui-btn.sm{height:26px;padding:0 9px;font-size:12px;gap:5px}");
    out.append(".kui-btn.icon{width:30px;padding:0}.kui-btn.sm.icon{width:26px;padding:0}");
    out.append(".kui-btn.primary{background:var(--accent);color:var(--accent-ink);border-color:var(--accent)}");
    out.append(".kui-btn.primary:hover{opacity:.88;background:var(--accent);border-color:var(--accent)}");
    out.append(".kui-btn.ghost{background:transparent;border-color:transparent;color:var(--text-secondary);box-shadow:none}");
    out.append(".kui-btn.ghost:hover{background:var(--surface-muted);color:var(--ink)}");
    out.append(".kui-btn.danger{background:var(--surface);color:var(--danger);border-color:var(--border)}");
    out.append(".kui-btn.danger:hover{background:var(--danger-subtle);border-color:color-mix(in srgb,var(--danger) 40%,transparent)}");
    out.append(".kui-btn.danger-solid{background:var(--danger);color:#fff;border-color:var(--danger)}");
    out.append(".kui-btn.danger-solid:hover{opacity:.9}");

    // KUI Inputs, Segmented Control, Capsule Switches
    out.append(".kui-input,select.kui-input,textarea.kui-input{width:100%;height:32px;padding:0 10px;border-radius:var(--radius);border:1px solid var(--border);background:var(--surface);color:var(--ink);font:400 12.5px/1.3 var(--font);box-shadow:var(--shadow-xs);transition:border-color var(--m-snappy) var(--ease),box-shadow var(--m-snappy) var(--ease)}");
    out.append("textarea.kui-input{height:auto;padding:8px 10px;font-family:var(--mono);font-size:12px;line-height:1.5;resize:vertical}");
    out.append(".kui-input:hover{border-color:var(--border-strong)}.kui-input:focus{outline:none;border-color:var(--accent);box-shadow:0 0 0 2px color-mix(in srgb,var(--accent) 12%,transparent)}");
    out.append(".search-wrap{position:relative;display:flex;align-items:center}");
    out.append(".search-ic{position:absolute;left:9px;width:13px;height:13px;color:var(--muted);pointer-events:none}");
    out.append(".search-wrap .kui-input{padding-left:28px}");
    out.append(".kbd{height:18px;min-width:18px;padding:0 5px;border-radius:4px;border:1px solid var(--border-strong);background:var(--surface);color:var(--text-secondary);font:500 10px/16px var(--mono);text-align:center;display:inline-flex;align-items:center;justify-content:center}");
    out.append(".seg{display:inline-grid;grid-auto-flow:column;grid-auto-columns:1fr;padding:2px;border-radius:var(--radius);background:var(--surface-muted);border:1px solid var(--hairline);gap:2px}");
    out.append(".seg-btn{height:24px;padding:0 9px;border:1px solid transparent;background:transparent;border-radius:6px;font-size:11.5px;font-weight:500;color:var(--text-secondary);white-space:nowrap;transition:all var(--m-snappy) var(--ease)}");
    out.append(".seg-btn[aria-pressed=\"true\"]{background:var(--surface);border-color:var(--border);color:var(--ink);box-shadow:var(--shadow-xs)}");
    out.append(".sw-label{display:inline-flex;align-items:center;gap:7px;font-size:12px;color:var(--text-secondary);cursor:pointer;user-select:none}");
    out.append(".kui-switch{position:relative;width:32px;height:18px;border-radius:var(--radius-full);border:1px solid var(--border-strong);background:#e4e4e7;padding:0;transition:background-color var(--m-morph) var(--ease),border-color var(--m-morph) var(--ease)}");
    out.append("html[data-theme=\"dark\"] .kui-switch{background:#27272a}");
    out.append(".kui-switch::after{content:\"\";position:absolute;top:1.5px;left:1.5px;width:13px;height:13px;border-radius:var(--radius-full);background:#fff;box-shadow:0 1px 2px rgba(0,0,0,.24);transition:transform var(--m-morph) var(--ease)}");
    out.append(".kui-switch[aria-checked=\"true\"]{background:var(--accent);border-color:var(--accent)}");
    out.append(".kui-switch[aria-checked=\"true\"]::after{background:var(--accent-ink);transform:translateX(14px)}");

    // Top Chrome Bar (exact 48px KUI header)
    out.append(".topbar{position:relative;height:48px;flex:0 0 48px;padding:0 14px;display:flex;align-items:center;justify-content:space-between;gap:12px;background:var(--surface);border-bottom:1px solid var(--border);z-index:20}");
    out.append("#top-prog{position:absolute;left:0;right:0;top:0;height:2px;pointer-events:none;overflow:hidden;opacity:0;transition:opacity 120ms var(--ease)}");
    out.append("#top-prog.on{opacity:1}#top-prog::after{content:\"\";position:absolute;inset:0;width:36%;background:var(--accent);animation:kui-prog 1s ease-in-out infinite}");
    out.append("@keyframes kui-prog{0%{transform:translateX(-110%)}100%{transform:translateX(320%)}}");
    out.append(".tb-left,.tb-right{display:flex;align-items:center;gap:6px;min-width:0}");
    out.append(".tb-div{width:1px;height:14px;background:var(--border);margin:0 4px;flex-shrink:0}");
    out.append(".lockup{display:inline-flex;align-items:center;gap:7px;user-select:none;flex-shrink:0}");
    out.append(".kense-mark{width:20px;height:20px;display:block;flex-shrink:0}.kense-mark .km-ink{fill:var(--brand)}");
    out.append(".lockup-sep{color:var(--border-strong);font-size:13px;font-weight:300}");
    out.append(".lockup-name{font-size:14px;font-weight:500;letter-spacing:-0.025em;color:var(--ink)}");
    out.append(".conn-dot{width:7px;height:7px;border-radius:var(--radius-full);background:var(--success);flex-shrink:0;box-shadow:0 0 0 2.5px var(--success-subtle)}");
    out.append(".conn-dot.offline{background:var(--danger);box-shadow:0 0 0 2.5px var(--danger-subtle)}");
    out.append(".ready-meter{white-space:nowrap;display:inline-flex;align-items:center;gap:7px;height:24px;padding:0 9px;border-radius:var(--radius-full);background:var(--surface-muted);border:1px solid var(--hairline);font-size:11.5px;font-weight:500;font-variant-numeric:tabular-nums;color:var(--text-secondary)}");
    out.append(".meter-track{display:inline-flex;align-items:center;width:44px;height:4px;border-radius:var(--radius-full);background:var(--border);overflow:hidden}");
    out.append(".meter-fill{display:block;height:100%;width:0;border-radius:var(--radius-full);background:var(--success);transition:width var(--m-morph) var(--ease)}");
    out.append(".meter-fill.warn{background:var(--warning)}.meter-fill.err{background:var(--danger)}");
    out.append(".cmdk-btn{height:28px;min-width:170px;padding:0 8px 0 10px;justify-content:space-between;background:var(--bg);border-color:var(--border);color:var(--muted);font-size:12px;font-weight:400;box-shadow:none}");
    out.append(".cmdk-btn:hover{background:var(--surface-muted);color:var(--ink);border-color:var(--border-strong)}");
    out.append(".cmdk-btn-l{display:inline-flex;align-items:center;gap:6px}");

    // App Shell & Left Navigation Sidebar
    out.append(".shell{flex:1;display:flex;min-width:0;min-height:0;overflow:hidden}");
    out.append(".sidebar{width:230px;flex:0 0 230px;display:flex;flex-direction:column;border-right:1px solid var(--border);background:var(--bg);min-height:0}");
    out.append(".sb-nav{flex:1;overflow-y:auto;padding:10px 8px;display:flex;flex-direction:column;gap:2px}");
    out.append(".nav-sec{font-size:10.5px;font-weight:600;letter-spacing:0.05em;text-transform:uppercase;color:var(--muted);padding:10px 10px 4px}");
    out.append(".nav-sec:first-child{padding-top:2px}");
    out.append(".nav-item{position:relative;display:flex;align-items:center;gap:8px;width:100%;padding:7px 10px;border-radius:var(--radius);border:1px solid transparent;background:transparent;color:var(--text-secondary);font-size:13px;font-weight:500;text-align:left;cursor:pointer;transition:all var(--m-snappy) var(--ease)}");
    out.append(".nav-item:hover{background:color-mix(in srgb,var(--ink) 4%,transparent);color:var(--ink)}");
    out.append(".nav-item.active{background:var(--surface);border-color:var(--border);color:var(--ink);box-shadow:var(--shadow-xs)}");
    out.append(".nav-item.active::before{content:\"\";position:absolute;left:0;top:6px;bottom:6px;width:2.5px;border-radius:0 2px 2px 0;background:var(--accent)}");
    out.append(".nav-badge{margin-left:auto;font:500 10.5px/1 var(--mono);padding:2px 6px;border-radius:var(--radius-full);background:var(--surface-muted);color:var(--text-secondary);border:1px solid var(--hairline)}");
    out.append(".nav-badge.live{background:var(--info-subtle);color:var(--info);border-color:color-mix(in srgb,var(--info) 30%,transparent)}");
    out.append(".sb-foot{padding:10px 12px;border-top:1px solid var(--border);background:var(--surface);display:flex;flex-direction:column;gap:6px;font-size:11.5px;color:var(--text-secondary)}");
    out.append(".sb-foot-row{display:flex;align-items:center;justify-content:space-between;gap:6px}");

    // Main Workspace
    out.append(".main{flex:1;min-width:0;min-height:0;display:flex;flex-direction:column;background:var(--canvas);overflow:hidden}");
    out.append(".view-head{padding:12px 22px;border-bottom:1px solid var(--border);background:var(--surface);display:flex;align-items:center;justify-content:space-between;gap:12px;flex-wrap:wrap;flex-shrink:0}");
    out.append(".view-h-l{display:flex;flex-direction:column;gap:2px;min-width:0}");
    out.append(".view-title{margin:0;font-size:15.5px;font-weight:600;letter-spacing:-0.02em;color:var(--ink);display:flex;align-items:center;gap:8px}");
    out.append(".view-sub{font-size:12px;color:var(--muted)}");
    out.append(".view-h-r{display:flex;align-items:center;gap:8px;flex-wrap:wrap}");
    out.append(".view-body{flex:1;min-height:0;overflow-y:auto;padding:18px 22px 28px;display:flex;flex-direction:column;gap:16px;background:var(--bg)}");
    out.append(".view-body>*{flex-shrink:0}");
    out.append(".page{display:none;flex-direction:column;flex:1;min-height:0;overflow:hidden}.page.active{display:flex}");

    // Surfaces, KPI Cards, Chips, Status Dots, Tables
    out.append(".card{background:var(--surface);border:1px solid var(--border);border-radius:var(--radius);padding:14px 16px;box-shadow:var(--shadow-xs)}");
    out.append(".card-h{display:flex;align-items:center;justify-content:space-between;gap:10px;margin-bottom:12px;flex-wrap:wrap}");
    out.append(".card-title{font-size:13px;font-weight:600;color:var(--ink);display:inline-flex;align-items:center;gap:6px}");
    out.append(".kpi-grid{display:grid;grid-template-columns:repeat(4,minmax(0,1fr));gap:12px}");
    out.append(".kpi-grid.cols3{grid-template-columns:repeat(3,minmax(0,1fr))}");
    out.append(".kpi{background:var(--surface);border:1px solid var(--border);border-radius:var(--radius);padding:13px 15px;box-shadow:var(--shadow-xs);display:flex;flex-direction:column;gap:4px}");
    out.append(".kpi-lbl{font-size:11.5px;color:var(--muted);display:flex;align-items:center;justify-content:space-between}");
    out.append(".kpi-val{font-size:21px;font-weight:600;letter-spacing:-0.025em;font-variant-numeric:tabular-nums;color:var(--ink)}");
    out.append(".kpi-sub{font-size:11.5px;color:var(--text-secondary)}");
    out.append(".split2{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:14px}");
    out.append(".grid3{display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:12px}");
    out.append(".form-grid{display:grid;grid-template-columns:repeat(4,minmax(0,1fr));gap:10px}");
    out.append(".field{display:flex;flex-direction:column;gap:5px;min-width:0}");
    out.append(".field label{font-size:11.5px;font-weight:500;color:var(--text-secondary)}");
    out.append(".bar-track{width:100%;height:5px;border-radius:var(--radius-full);background:var(--surface-muted);border:1px solid var(--hairline);overflow:hidden}");
    out.append(".bar-fill{height:100%;border-radius:var(--radius-full);background:var(--accent);transition:width var(--m-morph) var(--ease)}");
    out.append(".bar-fill.ok{background:var(--success)}.bar-fill.warn{background:var(--warning)}.bar-fill.err{background:var(--danger)}");
    out.append(".sdot{width:7px;height:7px;border-radius:var(--radius-full);display:inline-block;flex-shrink:0;background:var(--muted)}");
    out.append(".sdot.ok{background:var(--success)}.sdot.warn{background:var(--warning)}.sdot.err{background:var(--danger)}.sdot.live{background:var(--info);animation:kui-pulse 1.4s ease-in-out infinite}");
    out.append("@keyframes kui-pulse{0%,100%{opacity:1}50%{opacity:.35}}");
    out.append(".chip{display:inline-flex;align-items:center;gap:4px;height:20px;padding:0 7px;border-radius:var(--radius-full);font-size:11px;font-weight:500;font-variant-numeric:tabular-nums;white-space:nowrap;border:1px solid var(--border);background:var(--surface-muted);color:var(--text-secondary)}");
    out.append(".chip.ok{color:var(--success);background:var(--success-subtle);border-color:color-mix(in srgb,var(--success) 26%,transparent)}");
    out.append(".chip.warn{color:var(--warning);background:var(--warning-subtle);border-color:color-mix(in srgb,var(--warning) 28%,transparent)}");
    out.append(".chip.err{color:var(--danger);background:var(--danger-subtle);border-color:color-mix(in srgb,var(--danger) 28%,transparent)}");
    out.append(".chip.live{color:var(--info);background:var(--info-subtle);border-color:color-mix(in srgb,var(--info) 28%,transparent)}");
    out.append(".banner{display:flex;align-items:center;justify-content:space-between;gap:12px;padding:10px 14px;border-radius:var(--radius);border:1px solid var(--border);background:var(--surface);font-size:12.5px}");
    out.append(".banner.ok{background:var(--success-subtle);border-color:color-mix(in srgb,var(--success) 30%,transparent);color:var(--success)}");
    out.append(".banner.warn{background:var(--warning-subtle);border-color:color-mix(in srgb,var(--warning) 30%,transparent);color:var(--warning)}");
    out.append(".banner.err{background:var(--danger-subtle);border-color:color-mix(in srgb,var(--danger) 30%,transparent);color:var(--danger)}");
    out.append(".tbl-wrap{overflow-x:auto}");
    out.append("table.kui-tbl{width:100%;border-collapse:collapse;font-size:12.5px}");
    out.append(".kui-tbl th{text-align:left;padding:8px 10px;border-bottom:1px solid var(--border);color:var(--muted);font-size:11px;font-weight:600;text-transform:uppercase;letter-spacing:0.03em;white-space:nowrap}");
    out.append(".kui-tbl td{padding:9px 10px;border-bottom:1px solid var(--hairline);vertical-align:middle;color:var(--ink)}");
    out.append(".kui-tbl tbody tr:last-child td{border-bottom:0}");
    out.append(".kui-tbl tbody tr:hover{background:color-mix(in srgb,var(--ink) 2.5%,transparent)}");
    out.append(".kui-tbl tr.clickable{cursor:pointer}");

    // 6-Architecture Target Selection Cards (Core Builds Page)
    out.append(".target-grid{display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:12px}");
    out.append(".tcard{position:relative;background:var(--surface);border:1px solid var(--border);border-radius:var(--radius);padding:14px;cursor:pointer;display:flex;flex-direction:column;gap:8px;box-shadow:var(--shadow-xs);transition:all var(--m-snappy) var(--ease);user-select:none}");
    out.append(".tcard:hover{border-color:var(--border-strong);transform:translateY(-1px);box-shadow:var(--shadow-sm)}");
    out.append(".tcard.sel{border-color:var(--accent);box-shadow:0 0 0 1px var(--accent),var(--shadow-xs)}");
    out.append(".tcard-top{display:flex;align-items:flex-start;justify-content:space-between;gap:8px}");
    out.append(".tcard-os{display:flex;align-items:center;gap:9px}");
    out.append(".tcard-ic{width:30px;height:30px;border-radius:7px;background:var(--surface-muted);border:1px solid var(--border);display:inline-flex;align-items:center;justify-content:center;color:var(--ink);flex-shrink:0}");
    out.append(".tcard.sel .tcard-ic{background:var(--accent);color:var(--accent-ink);border-color:var(--accent)}");
    out.append(".tcard-chk{width:18px;height:18px;border-radius:5px;border:1.5px solid var(--border-strong);background:var(--surface);display:inline-flex;align-items:center;justify-content:center;color:var(--accent-ink);transition:all var(--m-snappy) var(--ease)}");
    out.append(".tcard.sel .tcard-chk{background:var(--accent);border-color:var(--accent)}");
    out.append(".tcard-meta{display:flex;flex-wrap:wrap;gap:5px;align-items:center}");
    out.append(".tcard-foot{display:flex;align-items:center;justify-content:space-between;padding-top:7px;border-top:1px solid var(--hairline);font-size:11.5px;color:var(--muted)}");

    // Cross-Compile Visual DAG (matching web_dashboard.k dot-grid + curved SVG Bezier edges)
    out.append(".dag-flow{position:relative;display:flex;align-items:stretch;gap:42px;overflow-x:auto;padding:18px;border-radius:var(--radius);border:1px solid var(--border);background:var(--bg);background-image:radial-gradient(var(--border) 1px,transparent 1px);background-size:14px 14px}");
    out.append(".dag-svg{position:absolute;top:0;left:0;pointer-events:none;z-index:1;overflow:visible}");
    out.append(".dag-edge{fill:none;stroke:var(--muted);stroke-width:1.6;opacity:.75;transition:all var(--m-snappy) var(--ease)}");
    out.append(".dag-edge.hi{stroke:var(--accent);stroke-width:2.2;opacity:1}.dag-edge.dim{opacity:.15}");
    out.append(".dag-stage{position:relative;z-index:2;display:flex;flex-direction:column;gap:10px;min-width:210px;flex-shrink:0}");
    out.append(".dag-st-h{font-family:var(--mono);font-size:10.5px;font-weight:600;color:var(--muted);letter-spacing:0.04em;text-transform:uppercase}");
    out.append(".dag-node{padding:10px 12px;border-radius:var(--radius);border:1px solid var(--border);background:var(--surface);box-shadow:var(--shadow-xs);display:flex;flex-direction:column;gap:4px;cursor:pointer;transition:all var(--m-snappy) var(--ease)}");
    out.append(".dag-node:hover{border-color:var(--border-strong);transform:translateY(-1px);box-shadow:var(--shadow-sm)}");
    out.append(".dag-node.active,.dag-node.hi{border-color:var(--accent);box-shadow:0 0 0 1px var(--accent)}");
    out.append(".dag-node.dim{opacity:.35}");
    out.append(".dag-node-t{font-family:var(--mono);font-size:12px;font-weight:600;color:var(--ink);display:flex;align-items:center;justify-content:space-between;gap:6px}");
    out.append(".dag-node-s{font-size:11px;color:var(--muted);display:flex;align-items:center;justify-content:space-between;gap:6px}");

    // Precision Terminal Log Viewer (matching web_dashboard.k)
    out.append(".log-card{background:var(--surface);border:1px solid var(--border);border-radius:var(--radius);overflow:hidden;box-shadow:var(--shadow-xs);display:flex;flex-direction:column}");
    out.append(".log-bar{min-height:42px;padding:6px 14px;border-bottom:1px solid var(--border);background:var(--bg);display:flex;align-items:center;justify-content:space-between;gap:8px;flex-wrap:wrap}");
    out.append(".lb-l,.lb-r{display:flex;align-items:center;gap:6px;flex-wrap:wrap}");
    out.append("#logs{height:340px;overflow-y:auto;padding:10px 0 14px;background:var(--log-bg);color:var(--log-ink);font:400 12px/1.62 var(--mono);font-feature-settings:\"liga\" 0}");
    out.append("#logs.nowrap .ll-msg{white-space:pre;overflow-x:auto}#logs.no-ts .ll-ts{display:none}");
    out.append(".ll{display:flex;align-items:baseline;gap:10px;padding:1.5px 16px 1.5px 14px;border-left:2.5px solid transparent}");
    out.append(".ll:hover{background:color-mix(in srgb,var(--ink) 3%,transparent)}");
    out.append(".ll-ts{color:var(--log-ts);font-size:11px;flex-shrink:0;user-select:none;opacity:.82}");
    out.append(".ll-job{font-size:10.5px;font-weight:600;padding:0 6px;border-radius:4px;background:var(--surface-muted);color:var(--text-secondary);flex-shrink:0}");
    out.append(".ll-msg{flex:1;min-width:0;white-space:pre-wrap;word-break:break-word}");
    out.append(".ll.lv-err{border-left-color:var(--danger);background:var(--danger-subtle)}.ll.lv-err .ll-msg{color:var(--danger)}");
    out.append(".ll.lv-warn{border-left-color:var(--warning);background:var(--warning-subtle)}.ll.lv-warn .ll-msg{color:var(--warning)}");
    out.append(".ll mark{background:rgba(245,158,11,.28);color:var(--ink);border-radius:2px;padding:0 2px}");

    // Syntax-highlighted Code & YAML Viewer
    out.append(".code-box{margin:0;padding:12px 14px;border-radius:var(--radius);border:1px solid var(--border);background:var(--log-bg);color:var(--log-ink);font:400 12px/1.6 var(--mono);overflow:auto;max-height:56vh;white-space:pre}");
    out.append(".sy-k{color:var(--syn-key);font-weight:500}.sy-s{color:var(--syn-str)}.sy-n{color:var(--syn-num)}.sy-c{color:var(--syn-cmt);font-style:italic}");

    // VM Cards, Wizard Stepper, Timeline Bars, Sparkline
    out.append(".vm-grid{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:12px}");
    out.append(".vm-card{background:var(--surface);border:1px solid var(--border);border-radius:var(--radius);padding:14px 16px;box-shadow:var(--shadow-xs);display:flex;flex-direction:column;gap:10px}");
    out.append(".vm-kv{display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:6px;padding:8px 10px;border-radius:6px;background:var(--bg);border:1px solid var(--hairline);font-size:11.5px}");
    out.append(".vm-acts{display:flex;flex-wrap:wrap;gap:6px;padding-top:8px;border-top:1px solid var(--hairline)}");
    out.append(".tl-row{display:grid;grid-template-columns:150px 1fr 64px;align-items:center;gap:10px;padding:4px 0;font-size:12px}");
    out.append(".tl-track{height:10px;border-radius:4px;background:var(--surface-muted);position:relative;overflow:hidden}");
    out.append(".tl-bar{position:absolute;top:0;bottom:0;border-radius:4px;background:var(--accent);min-width:6px}");
    out.append(".tl-bar.ok{background:var(--success)}.tl-bar.err{background:var(--danger)}.tl-bar.live{background:var(--info)}");
    out.append(".wiz-steps{display:flex;align-items:center;gap:6px;flex-wrap:wrap;padding-bottom:8px;border-bottom:1px solid var(--hairline)}");
    out.append(".wiz-step{display:inline-flex;align-items:center;gap:5px;padding:3px 8px;border-radius:var(--radius-full);font-size:11px;font-weight:500;background:var(--surface-muted);color:var(--muted);border:1px solid var(--hairline)}");
    out.append(".wiz-step.on{background:var(--accent);color:var(--accent-ink);border-color:var(--accent)}");
    out.append(".wiz-step.done{background:var(--success-subtle);color:var(--success);border-color:color-mix(in srgb,var(--success) 30%,transparent)}");

    // KUI Modals, Command Palette (Cmd+K), Toast
    out.append(".modal-backdrop{position:fixed;inset:0;background:rgba(0,0,0,.40);backdrop-filter:blur(4px);-webkit-backdrop-filter:blur(4px);display:flex;align-items:center;justify-content:center;padding:16px;z-index:60;opacity:0;visibility:hidden;pointer-events:none;transition:opacity var(--m-smooth) var(--ease),visibility var(--m-smooth)}");
    out.append(".modal-backdrop.open{opacity:1;visibility:visible;pointer-events:auto}");
    out.append("#cmdk-modal{z-index:70}#confirm-modal{z-index:75}");
    out.append(".modal{width:min(540px,100%);max-height:88vh;background:var(--surface);border:1px solid var(--border);border-radius:10px;padding:18px 20px;display:flex;flex-direction:column;gap:14px;box-shadow:var(--shadow-md);overflow:hidden;transform:translateY(8px) scale(.985);transition:transform var(--m-smooth) var(--ease)}");
    out.append(".modal.wide{width:min(760px,100%)}.modal.sm{width:min(420px,100%)}");
    out.append(".modal-backdrop.open .modal{transform:translateY(0) scale(1)}");
    out.append(".modal-h{display:flex;align-items:center;justify-content:space-between;gap:12px;flex-shrink:0}");
    out.append(".modal h2{margin:0;font-size:15px;font-weight:600;letter-spacing:-0.02em;display:inline-flex;align-items:center;gap:8px}");
    out.append(".modal-body{flex:1;min-height:0;overflow-y:auto;display:flex;flex-direction:column;gap:12px}");
    out.append(".modal-foot{display:flex;justify-content:flex-end;gap:8px;padding-top:12px;border-top:1px solid var(--border);flex-shrink:0}");
    out.append(".cfm-ic{width:22px;height:22px;border-radius:var(--radius-full);background:var(--danger-subtle);color:var(--danger);border:1px solid color-mix(in srgb,var(--danger) 32%,transparent);display:inline-flex;align-items:center;justify-content:center;font-size:12px;font-weight:700}");
    out.append(".cmdk-modal{width:min(540px,100%);padding:10px;gap:8px;align-self:flex-start;margin-top:min(12vh,96px)}");
    out.append(".cmdk-list{max-height:320px;overflow-y:auto;display:flex;flex-direction:column;gap:2px}");
    out.append(".cmdk-item{display:flex;align-items:center;justify-content:space-between;gap:8px;width:100%;height:34px;padding:0 10px;border:1px solid transparent;border-radius:var(--radius);background:transparent;color:var(--ink);font-size:13px;text-align:left;cursor:pointer}");
    out.append(".cmdk-item:hover,.cmdk-item.active{background:var(--surface-muted);border-color:var(--border)}");
    out.append(".cmdk-hint{font-family:var(--mono);font-size:11px;color:var(--muted)}");
    out.append("#kui-toast{position:fixed;bottom:18px;left:50%;transform:translateX(-50%) translateY(8px);opacity:0;pointer-events:none;z-index:95;background:var(--brand);color:var(--on-brand);padding:7px 14px;border-radius:var(--radius);font-size:12.5px;font-weight:500;box-shadow:var(--shadow-sm);transition:opacity var(--m-smooth) var(--ease),transform var(--m-smooth) var(--ease)}");
    out.append("#kui-toast.err{background:var(--danger);color:#fff}#kui-toast.show{opacity:1;transform:translateX(-50%) translateY(0)}");
    out.append(".empty{padding:36px 20px;text-align:center;color:var(--muted);font-size:12.5px}");

    out.append("@media(max-width:1100px){.kpi-grid,.form-grid{grid-template-columns:repeat(2,minmax(0,1fr))}.target-grid{grid-template-columns:repeat(2,minmax(0,1fr))}.split2,.vm-grid{grid-template-columns:1fr}}");
    out.append("@media(max-width:780px){.shell{flex-direction:column}.sidebar{width:100%;flex:0 0 auto;border-right:0;border-bottom:1px solid var(--border)}.sb-nav{flex-direction:row;overflow-x:auto;padding:6px}.nav-sec,.sb-foot{display:none}.target-grid,.kpi-grid{grid-template-columns:1fr}.cmdk-btn{min-width:30px;width:30px;padding:0;justify-content:center}.cmdk-btn-txt,.cmdk-btn .kbd{display:none}}");
    out.append(kui_web::metrics);
    out.append("</style>");
}

fn append_bc_markup(out: u8[>..]&) {
    out.append("</head><body>");
    // Sleek 48px KUI Top Chrome Bar
    out.append("<header class=\"topbar\"><div id=\"top-prog\"></div>");
    out.append("<div class=\"tb-left\">");
    out.append("<div class=\"lockup\">");
    out.append("<svg class=\"kense-mark\" viewBox=\"0 0 100 100\" fill=\"none\" aria-hidden=\"true\">");
    out.append("<path class=\"km-ink\" d=\"M33.8 14.6V46.7L47.0 35.8L52.2 41.3L38.0 54.0H57.4L85.8 86.4H57.3L34.0 61.2V72.5L17.6 86.8H14.2V34.0Z\"/>");
    out.append("<path class=\"km-ink\" d=\"M42.2 12.8H48.4L62.2 31.1L56.7 36.3L38.1 16.9L41.4 13.4ZM55.3 12.8H65.1L72.9 22.8L66.5 27.9L55.3 13.5ZM71.8 12.8H84.1L76.5 18.9L71.8 12.8Z\"/>");
    out.append("</svg>");
    out.append("<span class=\"lockup-sep\">/</span><span class=\"lockup-name\">KAct</span>");
    out.append("</div>");
    out.append("<span class=\"conn-dot\" id=\"conn-dot\" title=\"Control API\"></span>");
    out.append("<span class=\"tb-div\"></span>");
    out.append("<span class=\"chip\" data-i18n=\"consoleTag\">Build Control Plane</span>");
    out.append("<span class=\"ready-meter\" id=\"tb-ram-meter\"><span id=\"tb-ram-txt\">RAM --</span><span class=\"meter-track\"><span class=\"meter-fill\" id=\"tb-ram-fill\"></span></span></span>");
    out.append("<span class=\"chip mono\" id=\"tb-vm-chip\">VMs 0</span>");
    out.append("</div>");

    out.append("<div class=\"tb-right\">");
    out.append(kui_web::secondary); out.append(" class=\"kui-btn cmdk-btn\" id=\"cmdk-btn\" onclick=\"openCmdk()\"><span class=\"cmdk-btn-l\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.6\"><circle cx=\"7\" cy=\"7\" r=\"4.8\"/><path d=\"M10.7 10.7L14 14\" stroke-linecap=\"round\"/></svg><span class=\"cmdk-btn-txt\" data-i18n=\"quickJump\">Quick jump</span></span><span class=\"kbd\">⌘K</span></button>");
    out.append("<span class=\"tb-div\"></span>");
    out.append(kui_web::ghost); out.append(" class=\"kui-btn ghost sm icon\" id=\"keys-btn\" onclick=\"openKeysModal()\" title=\"Shortcuts (?)\"><svg class=\"ic\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><circle cx=\"8\" cy=\"8\" r=\"6\"/><path d=\"M6.4 6.2a1.7 1.7 0 0 1 3.1.9c0 1.1-1.5 1.4-1.5 2.4\"/><circle cx=\"8\" cy=\"11.7\" r=\".5\" fill=\"currentColor\"/></svg></button>");
    out.append(kui_web::ghost); out.append(" class=\"kui-btn ghost sm\" id=\"lang-btn\" onclick=\"toggleLang()\"><svg class=\"ic\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\"><circle cx=\"8\" cy=\"8\" r=\"6\"/><path d=\"M2 8h12M8 2a9 9 0 0 1 0 12M8 2a9 9 0 0 0 0 12\"/></svg><span id=\"lang-txt\">ZH</span></button>");
    out.append(kui_web::ghost); out.append(" class=\"kui-btn ghost sm icon\" id=\"theme-btn\" onclick=\"toggleTheme()\" title=\"Toggle theme\"></button>");
    out.append(kui_web::ghost); out.append(" class=\"kui-btn ghost sm icon\" onclick=\"refreshAll(true)\" title=\"Refresh\"><svg class=\"ic\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.6\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M13.5 8a5.5 5.5 0 1 1-1.4-3.7\"/><path d=\"M13.5 2.8v2.7h-2.7\"/></svg></button>");
    out.append("<span class=\"tb-div\"></span>");
    out.append(kui_web::primary); out.append(" class=\"kui-btn primary sm\" onclick=\"nav('builds')\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.8\" stroke-linecap=\"round\"><path d=\"M8 3.2v9.6M3.2 8h9.6\"/></svg><span data-i18n=\"newBuild\">New Build</span></button>");
    out.append("</div></header>");

    // App Shell
    out.append("<div class=\"shell\">");
    out.append("<aside class=\"sidebar\"><nav class=\"sb-nav\" id=\"sb-nav\">");
    out.append("<div class=\"nav-sec\" data-i18n=\"secBuild\">Workspace & Build</div>");
    out.append("<button type=\"button\" class=\"nav-item active\" data-page=\"dashboard\" onclick=\"nav('dashboard')\"><svg class=\"ic\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\"><rect x=\"2\" y=\"2\" width=\"5\" height=\"5\" rx=\"1\"/><rect x=\"9\" y=\"2\" width=\"5\" height=\"5\" rx=\"1\"/><rect x=\"2\" y=\"9\" width=\"5\" height=\"5\" rx=\"1\"/><rect x=\"9\" y=\"9\" width=\"5\" height=\"5\" rx=\"1\"/></svg><span data-i18n=\"navDash\">Dashboard</span></button>");
    out.append("<button type=\"button\" class=\"nav-item\" data-page=\"projects\" onclick=\"nav('projects')\"><svg class=\"ic\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\"><path d=\"M2.5 4.2A1.2 1.2 0 0 1 3.7 3h3l1.3 1.5h4.3a1.2 1.2 0 0 1 1.2 1.2v6.1a1.2 1.2 0 0 1-1.2 1.2H3.7a1.2 1.2 0 0 1-1.2-1.2V4.2z\"/></svg><span data-i18n=\"navProjects\">Projects</span><span class=\"nav-badge\" id=\"nb-proj\">0</span></button>");
    out.append("<button type=\"button\" class=\"nav-item\" data-page=\"workflows\" onclick=\"nav('workflows')\"><svg class=\"ic\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\"><circle cx=\"4\" cy=\"4\" r=\"1.8\"/><circle cx=\"12\" cy=\"4\" r=\"1.8\"/><circle cx=\"12\" cy=\"12\" r=\"1.8\"/><path d=\"M5.8 4h4.4M12 5.8v4.4M5.3 5.3l5.4 5.4\"/></svg><span data-i18n=\"navWf\">Workflows</span></button>");
    out.append("<button type=\"button\" class=\"nav-item\" data-page=\"builds\" onclick=\"nav('builds')\"><svg class=\"ic\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\"><path d=\"M8 2l5.5 3v6L8 14l-5.5-3V5L8 2z\"/><path d=\"M2.5 5L8 8l5.5-3M8 8v6\"/></svg><span data-i18n=\"navBuilds\">Build Center</span><span class=\"nav-badge\" id=\"nb-runs\">0</span></button>");
    out.append("<button type=\"button\" class=\"nav-item\" data-page=\"detail\" onclick=\"nav('detail')\"><svg class=\"ic\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\"><path d=\"M2.5 4h11M2.5 8h7M2.5 12h9\"/></svg><span data-i18n=\"navDetail\">Run Detail & DAG</span></button>");

    out.append("<div class=\"nav-sec\" data-i18n=\"secInfra\">Infrastructure</div>");
    out.append("<button type=\"button\" class=\"nav-item\" data-page=\"runners\" onclick=\"nav('runners')\"><svg class=\"ic\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\"><rect x=\"2\" y=\"3\" width=\"12\" height=\"4\" rx=\"1\"/><rect x=\"2\" y=\"9\" width=\"12\" height=\"4\" rx=\"1\"/><circle cx=\"4.5\" cy=\"5\" r=\".6\" fill=\"currentColor\"/><circle cx=\"4.5\" cy=\"11\" r=\".6\" fill=\"currentColor\"/></svg><span data-i18n=\"navRunners\">Runners</span></button>");
    out.append("<button type=\"button\" class=\"nav-item\" data-page=\"vms\" onclick=\"nav('vms')\"><svg class=\"ic\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\"><rect x=\"2\" y=\"2.5\" width=\"12\" height=\"8.5\" rx=\"1.5\"/><path d=\"M5.5 13.5h5M8 11v2.5\"/></svg><span data-i18n=\"navVms\">Virtual Machines</span><span class=\"nav-badge\" id=\"nb-vms\">0</span></button>");
    out.append("<button type=\"button\" class=\"nav-item\" data-page=\"envs\" onclick=\"nav('envs')\"><svg class=\"ic\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\"><path d=\"M5.5 2.5h5M6.5 2.5v3.8L3.2 12a1 1 0 0 0 .9 1.5h7.8a1 1 0 0 0 .9-1.5L9.5 6.3V2.5\"/></svg><span data-i18n=\"navEnvs\">Environments</span></button>");

    out.append("<div class=\"nav-sec\" data-i18n=\"secRel\">Delivery & System</div>");
    out.append("<button type=\"button\" class=\"nav-item\" data-page=\"artifacts\" onclick=\"nav('artifacts')\"><svg class=\"ic\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\"><path d=\"M3 5.5L8 3l5 2.5v5L8 13l-5-2.5v-5z\"/><path d=\"M3 5.5L8 8l5-2.5\"/></svg><span data-i18n=\"navArtifacts\">Artifacts</span></button>");
    out.append("<button type=\"button\" class=\"nav-item\" data-page=\"releases\" onclick=\"nav('releases')\"><svg class=\"ic\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\"><path d=\"M3 8.5l4.8 4.8a1.2 1.2 0 0 0 1.7 0l3.8-3.8a1.2 1.2 0 0 0 0-1.7L8.5 3H3v5.5z\"/><circle cx=\"5.8\" cy=\"5.8\" r=\".9\" fill=\"currentColor\"/></svg><span data-i18n=\"navReleases\">Releases</span></button>");
    out.append("<button type=\"button\" class=\"nav-item\" data-page=\"cache\" onclick=\"nav('cache')\"><svg class=\"ic\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\"><ellipse cx=\"8\" cy=\"4\" rx=\"5.5\" ry=\"2\"/><path d=\"M2.5 4v4c0 1.1 2.5 2 5.5 2s5.5-.9 5.5-2V4M2.5 8v4c0 1.1 2.5 2 5.5 2s5.5-.9 5.5-2V8\"/></svg><span data-i18n=\"navCache\">Cache</span></button>");
    out.append("<button type=\"button\" class=\"nav-item\" data-page=\"settings\" onclick=\"nav('settings')\"><svg class=\"ic\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\"><circle cx=\"8\" cy=\"8\" r=\"2.2\"/><path d=\"M8 2v1.6M8 12.4V14M2 8h1.6M12.4 8H14M3.8 3.8l1.1 1.1M11.1 11.1l1.1 1.1M12.2 3.8l-1.1 1.1M4.9 11.1l-1.1 1.1\"/></svg><span data-i18n=\"navSettings\">Settings</span></button>");
    out.append("</nav>");

    out.append("<div class=\"sb-foot\">");
    out.append("<div class=\"sb-foot-row\"><span data-i18n=\"hostMem\">Host Memory</span><span class=\"mono\" id=\"sb-ram\">--</span></div>");
    out.append("<div class=\"bar-track\"><div class=\"bar-fill\" id=\"sb-ram-bar\" style=\"width:0%\"></div></div>");
    out.append("<div class=\"sb-foot-row\"><span id=\"sb-swap\">Swap --</span><span class=\"mono\" id=\"sb-disk\">NVMe --</span></div>");
    out.append("</div></aside>");

    // Main Content Area (12 Pages)
    out.append("<main class=\"main\">");

    // Page 1: Dashboard
    out.append("<section class=\"page active\" id=\"page-dashboard\">");
    out.append("<div class=\"view-head\"><div class=\"view-h-l\"><h1 class=\"view-title\" data-i18n=\"dashTitle\">Build Overview</h1><div class=\"view-sub\" data-i18n=\"dashSub\">Single Apple Silicon Mac · 6-Architecture Local CI/CD & QEMU Control Plane</div></div>");
    out.append("<div class=\"view-h-r\">");
    out.append(kui_web::primary); out.append(" class=\"kui-btn primary sm\" onclick=\"nav('builds')\" data-i18n=\"qaNewBuild\">New Build</button>");
    out.append(kui_web::secondary); out.append(" class=\"kui-btn sm\" onclick=\"nav('workflows')\" data-i18n=\"qaRunWf\">Run Workflow</button>");
    out.append(kui_web::secondary); out.append(" class=\"kui-btn sm\" onclick=\"openVmWizard()\" data-i18n=\"qaCreateVm\">Create VM</button>");
    out.append(kui_web::secondary); out.append(" class=\"kui-btn sm\" onclick=\"nav('releases')\" data-i18n=\"qaRelease\">Release Gate</button>");
    out.append("</div></div>");
    out.append("<div class=\"view-body\" id=\"dash-body\"></div></section>");

    // Page 2: Projects
    out.append("<section class=\"page\" id=\"page-projects\">");
    out.append("<div class=\"view-head\"><div class=\"view-h-l\"><h1 class=\"view-title\" data-i18n=\"projTitle\">Projects</h1><div class=\"view-sub\" data-i18n=\"projSub\">Discovered Kense repositories with .kact/build.kcl and standard GitHub Actions workflows</div></div>");
    out.append("<div class=\"view-h-r\">");
    out.append(kui_web::primary); out.append(" class=\"kui-btn primary sm\" onclick=\"discoverProjects()\" data-i18n=\"rescanProjects\">Re-scan Workspace</button>");
    out.append("</div></div><div class=\"view-body\" id=\"proj-body\"></div></section>");

    // Page 3: Workflows
    out.append("<section class=\"page\" id=\"page-workflows\">");
    out.append("<div class=\"view-head\"><div class=\"view-h-l\"><h1 class=\"view-title\" data-i18n=\"wfTitle\">Workflows</h1><div class=\"view-sub\" data-i18n=\"wfSub\">Standard .github/workflows/*.yml definitions executed locally without GitHub Hosted Runners</div></div>");
    out.append("<div class=\"view-h-r\"><select class=\"kui-input\" id=\"wf-proj-filter\" style=\"width:170px;height:28px\" onchange=\"loadWorkflows()\"><option value=\"\">All Projects</option></select>");
    out.append(kui_web::secondary); out.append(" class=\"kui-btn sm\" onclick=\"loadWorkflows()\" data-i18n=\"refresh\">Refresh</button>");
    out.append("</div></div><div class=\"view-body\" id=\"wf-body\"></div></section>");

    // Page 4: Cross-Platform Build Center (Hero Core Page)
    out.append("<section class=\"page\" id=\"page-builds\">");
    out.append("<div class=\"view-head\"><div class=\"view-h-l\"><h1 class=\"view-title\" data-i18n=\"buildsTitle\">Cross-Platform Build Center</h1><div class=\"view-sub\" data-i18n=\"buildsSub\">Select targets across macOS, Windows, and Linux — HVF cross-compilation paired with native QEMU verification</div></div>");
    out.append("<div class=\"view-h-r\">");
    out.append(kui_web::secondary); out.append(" class=\"kui-btn sm\" onclick=\"selectAllTargets(true)\" data-i18n=\"selectAll6\">Select All 6</button>");
    out.append(kui_web::ghost); out.append(" class=\"kui-btn ghost sm\" onclick=\"selectPreset('macos')\">macOS</button>");
    out.append(kui_web::ghost); out.append(" class=\"kui-btn ghost sm\" onclick=\"selectPreset('linux')\">Linux</button>");
    out.append(kui_web::ghost); out.append(" class=\"kui-btn ghost sm\" onclick=\"selectPreset('windows')\">Windows</button>");
    out.append(kui_web::primary); out.append(" class=\"kui-btn primary sm\" id=\"start-build-btn\" onclick=\"startBuild()\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"currentColor\"><path d=\"M4.5 3.2L12.8 8l-8.3 4.8V3.2z\"/></svg><span data-i18n=\"startBuild\">Start Cross-Build</span></button>");
    out.append("</div></div><div class=\"view-body\" id=\"builds-body\"></div></section>");

    // Page 5: Build Task Detail & DAG
    out.append("<section class=\"page\" id=\"page-detail\">");
    out.append("<div class=\"view-head\"><div class=\"view-h-l\"><h1 class=\"view-title\" id=\"det-title\" data-i18n=\"detailTitle\">Build Task Detail</h1><div class=\"view-sub\" id=\"det-sub\">Select a build run to inspect Cross-Compile DAG, timeline, and live SSE logs</div></div>");
    out.append("<div class=\"view-h-r\">");
    out.append("<select class=\"kui-input mono\" id=\"det-run-sel\" style=\"width:230px;height:28px\" onchange=\"openRun(Number(this.value))\"></select>");
    out.append("<span class=\"chip\" id=\"sse-chip\">IDLE</span>");
    out.append(kui_web::secondary); out.append(" class=\"kui-btn sm\" id=\"det-retry-btn\" onclick=\"retryRun(false)\" data-i18n=\"retryFailed\">Retry Failed</button>");
    out.append(kui_web::danger); out.append(" class=\"kui-btn danger sm\" id=\"det-cancel-btn\" onclick=\"confirmCancelRun()\" data-i18n=\"cancelRun\">Cancel</button>");
    out.append("</div></div><div class=\"view-body\" id=\"detail-body\"></div></section>");

    // Page 6: Runners
    out.append("<section class=\"page\" id=\"page-runners\">");
    out.append("<div class=\"view-head\"><div class=\"view-h-l\"><h1 class=\"view-title\" data-i18n=\"runnersTitle\">Build Runners</h1><div class=\"view-sub\" data-i18n=\"runnersSub\">Unified Local Native and QEMU VM runners ranked by hardware acceleration capability</div></div>");
    out.append("<div class=\"view-h-r\">");
    out.append(kui_web::secondary); out.append(" class=\"kui-btn sm\" onclick=\"loadRunners()\" data-i18n=\"refresh\">Refresh</button>");
    out.append("</div></div><div class=\"view-body\" id=\"runners-body\"></div></section>");

    // Page 7: Virtual Machines
    out.append("<section class=\"page\" id=\"page-vms\">");
    out.append("<div class=\"view-head\"><div class=\"view-h-l\"><h1 class=\"view-title\" data-i18n=\"vmsTitle\">QEMU Virtual Machines</h1><div class=\"view-sub\" data-i18n=\"vmsSub\">Lifecycle control, HVF/TCG profiles, CoW cloning, snapshots, QMP console & safe NVMe eject</div></div>");
    out.append("<div class=\"view-h-r\">");
    out.append("<div class=\"seg\" id=\"vm-view-seg\"><button type=\"button\" class=\"seg-btn\" aria-pressed=\"true\" onclick=\"setVmView('cards')\" data-i18n=\"cardsView\">Cards</button><button type=\"button\" class=\"seg-btn\" aria-pressed=\"false\" onclick=\"setVmView('list')\" data-i18n=\"listView\">List</button></div>");
    out.append(kui_web::primary); out.append(" class=\"kui-btn primary sm\" onclick=\"openVmWizard()\" data-i18n=\"createVm\">Create VM</button>");
    out.append(kui_web::secondary); out.append(" class=\"kui-btn sm\" onclick=\"openImportVmModal()\" data-i18n=\"importVmRoot\">Import VM Root</button>");
    out.append(kui_web::secondary); out.append(" class=\"kui-btn sm\" onclick=\"reapIdleVms()\" data-i18n=\"reapIdle\">Reap Idle</button>");
    out.append(kui_web::danger); out.append(" class=\"kui-btn danger sm\" onclick=\"confirmStopAllVms()\" data-i18n=\"stopAllVms\">Stop All</button>");
    out.append("</div></div><div class=\"view-body\" id=\"vms-body\"></div></section>");

    // Page 8: Environments
    out.append("<section class=\"page\" id=\"page-envs\">");
    out.append("<div class=\"view-head\"><div class=\"view-h-l\"><h1 class=\"view-title\" data-i18n=\"envsTitle\">Build Environments</h1><div class=\"view-sub\" data-i18n=\"envsSub\">Live host toolchain version probes, drift detection & locked environment requirements</div></div>");
    out.append("<div class=\"view-h-r\">");
    out.append(kui_web::primary); out.append(" class=\"kui-btn primary sm\" onclick=\"loadEnvs(true)\" data-i18n=\"reprobe\">Re-probe Host</button>");
    out.append("</div></div><div class=\"view-body\" id=\"envs-body\"></div></section>");

    // Page 9: Artifacts
    out.append("<section class=\"page\" id=\"page-artifacts\">");
    out.append("<div class=\"view-head\"><div class=\"view-h-l\"><h1 class=\"view-title\" data-i18n=\"artsTitle\">Build Artifacts</h1><div class=\"view-sub\" data-i18n=\"artsSub\">SHA-256 verified installers, archives, checksums, and update feed manifests</div></div>");
    out.append("<div class=\"view-h-r\"><select class=\"kui-input\" id=\"art-target-filter\" style=\"width:165px;height:28px\" onchange=\"renderArtifacts()\"><option value=\"\">All Targets</option><option value=\"darwin-arm64\">darwin-arm64</option><option value=\"darwin-x64\">darwin-x64</option><option value=\"win32-arm64\">win32-arm64</option><option value=\"win32-x64\">win32-x64</option><option value=\"linux-arm64\">linux-arm64</option><option value=\"linux-x64\">linux-x64</option></select>");
    out.append(kui_web::secondary); out.append(" class=\"kui-btn sm\" onclick=\"loadArtifacts()\" data-i18n=\"refresh\">Refresh</button>");
    out.append("</div></div><div class=\"view-body\" id=\"arts-body\"></div></section>");

    // Page 10: Releases
    out.append("<section class=\"page\" id=\"page-releases\">");
    out.append("<div class=\"view-head\"><div class=\"view-h-l\"><h1 class=\"view-title\" data-i18n=\"relTitle\">Release Management</h1><div class=\"view-sub\" data-i18n=\"relSub\">6-Architecture completeness matrix & strict two-phase GitHub Releases publish barrier</div></div>");
    out.append("<div class=\"view-h-r\">");
    out.append(kui_web::secondary); out.append(" class=\"kui-btn sm\" onclick=\"openStageReleaseModal()\" data-i18n=\"stageFeeds\">Stage Checksums & Feeds</button>");
    out.append(kui_web::secondary); out.append(" class=\"kui-btn sm\" onclick=\"probeGithubRelease()\" data-i18n=\"probeGh\">Probe GitHub Release</button>");
    out.append(kui_web::primary); out.append(" class=\"kui-btn primary sm\" onclick=\"verifyRelease()\" data-i18n=\"verifyGate\">Verify Gate</button>");
    out.append("</div></div><div class=\"view-body\" id=\"rel-body\"></div></section>");

    // Page 11: Cache
    out.append("<section class=\"page\" id=\"page-cache\">");
    out.append("<div class=\"view-head\"><div class=\"view-h-l\"><h1 class=\"view-title\" data-i18n=\"cacheTitle\">Build Cache Pools</h1><div class=\"view-sub\" data-i18n=\"cacheSub\">Shared Cargo, Rustup, Bun, Zig, K/Klang, and KAct caches across workspace projects</div></div>");
    out.append("<div class=\"view-h-r\">");
    out.append(kui_web::secondary); out.append(" class=\"kui-btn sm\" onclick=\"loadCache(false)\" data-i18n=\"fastRefresh\">Fast Refresh</button>");
    out.append(kui_web::primary); out.append(" class=\"kui-btn primary sm\" onclick=\"loadCache(true)\" data-i18n=\"deepScan\">Deep Scan (du -sk)</button>");
    out.append("</div></div><div class=\"view-body\" id=\"cache-body\"></div></section>");

    // Page 12: Settings
    out.append("<section class=\"page\" id=\"page-settings\">");
    out.append("<div class=\"view-head\"><div class=\"view-h-l\"><h1 class=\"view-title\" data-i18n=\"setTitle\">Control Plane Settings</h1><div class=\"view-sub\" data-i18n=\"setSub\">Formally verified 32 GiB host admission policy, appearance, and keyboard shortcuts</div></div></div>");
    out.append("<div class=\"view-body\" id=\"set-body\"></div></section>");

    out.append("</main></div>");
}

fn append_bc_modals(out: u8[>..]&) {
    // 1. Generic KUI Modal (YAML Viewer, KCL Config, VM Wizard, VM Clone, VM Console/Probe, Import VM, Stage Release, Keys)
    out.append("<div class=\"modal-backdrop\" id=\"kui-modal\" onclick=\"if(event.target===this)closeModal()\">");
    out.append("<div class=\"modal\" id=\"kui-modal-box\" role=\"dialog\" aria-modal=\"true\">");
    out.append("<div class=\"modal-h\"><h2 id=\"kui-modal-title\">Dialog</h2>");
    out.append(kui_web::ghost); out.append(" class=\"kui-btn ghost sm icon\" onclick=\"closeModal()\" aria-label=\"Close\"><svg class=\"ic\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.7\" stroke-linecap=\"round\"><path d=\"M4 4l8 8M12 4l-8 8\"/></svg></button></div>");
    out.append("<div class=\"modal-body\" id=\"kui-modal-body\"></div>");
    out.append("<div class=\"modal-foot\" id=\"kui-modal-foot\"></div>");
    out.append("</div></div>");

    // 2. KUI Destructive Confirmation Modal (replaces native confirm())
    out.append("<div class=\"modal-backdrop\" id=\"confirm-modal\" onclick=\"if(event.target===this)closeConfirm()\">");
    out.append("<div class=\"modal sm\" role=\"alertdialog\" aria-modal=\"true\">");
    out.append("<div class=\"modal-h\"><h2><span class=\"cfm-ic\">!</span><span id=\"cfm-title\">Confirm Action</span></h2></div>");
    out.append("<div class=\"modal-body\"><p id=\"cfm-msg\" style=\"margin:0;color:var(--text-secondary);font-size:13px;line-height:1.55\"></p></div>");
    out.append("<div class=\"modal-foot\">");
    out.append(kui_web::secondary); out.append(" class=\"kui-btn\" onclick=\"closeConfirm()\" data-i18n=\"cancel\">Cancel</button>");
    out.append(kui_web::danger); out.append(" class=\"kui-btn danger-solid\" id=\"cfm-ok-btn\" onclick=\"runConfirm()\">Confirm</button>");
    out.append("</div></div></div>");

    // 3. KUI Command Palette (Cmd/Ctrl+K)
    out.append("<div class=\"modal-backdrop\" id=\"cmdk-modal\" onclick=\"if(event.target===this)closeCmdk()\">");
    out.append("<div class=\"modal cmdk-modal\" role=\"dialog\" aria-modal=\"true\">");
    out.append("<div class=\"search-wrap\"><svg class=\"search-ic\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.6\"><circle cx=\"7\" cy=\"7\" r=\"4.8\"/><path d=\"M10.7 10.7L14 14\" stroke-linecap=\"round\"/></svg>");
    out.append(kui_web::search); out.append(" class=\"kui-input\" id=\"cmdk-in\" placeholder=\"Jump to page, project, VM, or action...\" oninput=\"renderCmdkList()\"></div>");
    out.append("<div class=\"cmdk-list\" id=\"cmdk-list\"></div>");
    out.append("</div></div>");

    // 4. Bottom-center KUI Toast
    out.append("<div id=\"kui-toast\" role=\"status\" aria-live=\"polite\"></div>");
}

fn append_bc_script_core(out: u8[>..]&) {
    out.append("<script>");
    out.append("const TARGETS=[");
    out.append("{id:'darwin-arm64',os:'macos',osName:'macOS',arch:'ARM64',mode:'Native',accel:'Apple Silicon',ext:'DMG, ZIP',est:'~3m',vm:null,stage0:'macos-local',stage1:null},");
    out.append("{id:'darwin-x64',os:'macos',osName:'macOS',arch:'Intel x64',mode:'Cross Compile',accel:'Native + Rosetta',ext:'DMG, ZIP',est:'~4m',vm:null,stage0:'macos-local',stage1:null},");
    out.append("{id:'win32-arm64',os:'windows',osName:'Windows',arch:'ARM64',mode:'QEMU Cross+Native',accel:'HVF Cross -> TCG',ext:'EXE, ZIP',est:'~9m',vm:'win-arm64',stage0:'krun-arm64',stage1:'win-arm64'},");
    out.append("{id:'win32-x64',os:'windows',osName:'Windows',arch:'x64',mode:'QEMU Cross+Native',accel:'HVF Cross -> TCG',ext:'EXE, ZIP',est:'~14m',vm:'win-x64',stage0:'krun-arm64',stage1:'win-x64'},");
    out.append("{id:'linux-arm64',os:'linux',osName:'Linux',arch:'ARM64',mode:'QEMU HVF',accel:'HVF Hardware',ext:'AppImage, tar.gz',est:'~4m',vm:'krun-arm64',stage0:'krun-arm64',stage1:null},");
    out.append("{id:'linux-x64',os:'linux',osName:'Linux',arch:'x64',mode:'QEMU Cross+TCG',accel:'HVF Cross -> TCG',ext:'AppImage, tar.gz',est:'~7m',vm:'krun-amd64',stage0:'krun-arm64',stage1:'krun-amd64'}");
    out.append("];\n");

    out.append("const I18N={en:{consoleTag:'Build Control Plane',quickJump:'Quick jump',newBuild:'New Build',secBuild:'Workspace & Build',secInfra:'Infrastructure',secRel:'Delivery & System',");
    out.append("navDash:'Dashboard',navProjects:'Projects',navWf:'Workflows',navBuilds:'Build Center',navDetail:'Run Detail & DAG',navRunners:'Runners',navVms:'Virtual Machines',navEnvs:'Environments',navArtifacts:'Artifacts',navReleases:'Releases',navCache:'Cache',navSettings:'Settings',");
    out.append("hostMem:'Host Memory',dashTitle:'Build Overview',dashSub:'Single Apple Silicon Mac · 6-Architecture Local CI/CD & QEMU Control Plane',qaNewBuild:'New Build',qaRunWf:'Run Workflow',qaCreateVm:'Create VM',qaRelease:'Release Gate',");
    out.append("projTitle:'Projects',projSub:'Discovered Kense repositories with .kact/build.kcl and standard GitHub Actions workflows',rescanProjects:'Re-scan Workspace',");
    out.append("wfTitle:'Workflows',wfSub:'Standard .github/workflows/*.yml definitions executed locally without GitHub Hosted Runners',refresh:'Refresh',");
    out.append("buildsTitle:'Cross-Platform Build Center',buildsSub:'Select targets across macOS, Windows, and Linux — HVF cross-compilation paired with native QEMU verification',selectAll6:'Select All 6',startBuild:'Start Cross-Build',");
    out.append("detailTitle:'Build Task Detail',retryFailed:'Retry Failed',cancelRun:'Cancel',runnersTitle:'Build Runners',runnersSub:'Unified Local Native and QEMU VM runners ranked by hardware acceleration capability',");
    out.append("vmsTitle:'QEMU Virtual Machines',vmsSub:'Lifecycle control, HVF/TCG profiles, CoW cloning, snapshots, QMP console & safe NVMe eject',cardsView:'Cards',listView:'List',createVm:'Create VM',importVmRoot:'Import VM Root',reapIdle:'Reap Idle',stopAllVms:'Stop All',");
    out.append("envsTitle:'Build Environments',envsSub:'Live host toolchain version probes, drift detection & locked environment requirements',reprobe:'Re-probe Host',");
    out.append("artsTitle:'Build Artifacts',artsSub:'SHA-256 verified installers, archives, checksums, and update feed manifests',");
    out.append("relTitle:'Release Management',relSub:'6-Architecture completeness matrix & strict two-phase GitHub Releases publish barrier',stageFeeds:'Stage Checksums & Feeds',probeGh:'Probe GitHub Release',verifyGate:'Verify Gate',");
    out.append("cacheTitle:'Build Cache Pools',cacheSub:'Shared Cargo, Rustup, Bun, Zig, K/Klang, and KAct caches across workspace projects',fastRefresh:'Fast Refresh',deepScan:'Deep Scan (du -sk)',");
    out.append("setTitle:'Control Plane Settings',setSub:'Formally verified 32 GiB host admission policy, appearance, and keyboard shortcuts',cancel:'Cancel'},");
    out.append("zh:{consoleTag:'本地构建控制台',quickJump:'快速跳转',newBuild:'新建构建',secBuild:'工作区与构建',secInfra:'基础设施',secRel:'发布与系统',");
    out.append("navDash:'构建概览',navProjects:'项目管理',navWf:'工作流',navBuilds:'跨平台构建中心',navDetail:'任务详情与 DAG',navRunners:'构建节点',navVms:'虚拟机管理',navEnvs:'构建环境',navArtifacts:'构建产物',navReleases:'发布管理',navCache:'缓存管理',navSettings:'系统设置',");
    out.append("hostMem:'宿主机内存',dashTitle:'构建概览',dashSub:'单台 Apple Silicon Mac 完成六架构本地 CI/CD 与 QEMU 虚拟化调度',qaNewBuild:'新建构建',qaRunWf:'运行工作流',qaCreateVm:'创建虚拟机',qaRelease:'发布校验',");
    out.append("projTitle:'项目列表',projSub:'自动发现工作区中的 Kense 项目、.kact/build.kcl 与标准 GitHub Actions 工作流',rescanProjects:'重新扫描工作区',");
    out.append("wfTitle:'工作流',wfSub:'完全兼容 .github/workflows/*.yml，本地直接执行，不依赖 GitHub 托管 Runner',refresh:'刷新',");
    out.append("buildsTitle:'跨平台构建中心',buildsSub:'选择 macOS / Windows / Linux 六大目标架构 — HVF 交叉编译 + 目标架构 QEMU 原生验证',selectAll6:'全选六架构',startBuild:'启动跨平台构建',");
    out.append("detailTitle:'构建任务详情',retryFailed:'重试失败节点',cancelRun:'取消任务',runnersTitle:'构建节点',runnersSub:'统一管理本机原生与 QEMU 虚拟机 Runner，按硬件加速能力自动匹配',");
    out.append("vmsTitle:'QEMU 虚拟机管理',vmsSub:'生命周期管理、HVF/TCG 加速配置、CoW 克隆、快照恢复、QMP 控制台与安全弹出',cardsView:'卡片',listView:'列表',createVm:'创建虚拟机',importVmRoot:'导入虚拟机目录',reapIdle:'回收空闲',stopAllVms:'全部停止',");
    out.append("envsTitle:'构建环境管理',envsSub:'实时探测宿主机工具链版本、漂移检测与版本锁定状态',reprobe:'重新探测',");
    out.append("artsTitle:'构建产物',artsSub:'统一管理安装包、压缩包、SHA-256 校验与更新清单',");
    out.append("relTitle:'发布管理',relSub:'六架构产物完整性矩阵与两阶段 GitHub Releases 安全发布门禁',stageFeeds:'生成校验与清单',probeGh:'探测 GitHub Release',verifyGate:'校验发布门禁',");
    out.append("cacheTitle:'构建缓存池',cacheSub:'跨项目共享 Cargo、Rustup、Bun、Zig、K/Klang 与 KAct 缓存',fastRefresh:'快速刷新',deepScan:'深度扫描 (du -sk)',");
    out.append("setTitle:'控制面设置',setSub:'经过 TLA+ / CBMC 形式化验证的 32 GiB 资源预算策略、主题与快捷键',cancel:'取消'}};\n");

    out.append("const S={page:'dashboard',lang:(localStorage.getItem('kact-lang')||'zh'),theme:(localStorage.getItem('kact-theme')||'light'),");
    out.append("metrics:null,ramHist:[],overview:null,projects:[],workflows:[],runners:[],vms:[],ejectSafe:true,envs:null,artifacts:[],cache:null,releaseMat:null,ghProbe:null,");
    out.append("selectedTargets:new Set(['darwin-arm64','darwin-x64','win32-arm64','win32-x64','linux-arm64','linux-x64']),");
    out.append("buildForm:{project:'kstudio',gitRef:'HEAD',version:'0.3.33-rc1',mode:'candidate',concurrency:2,runTests:true,codeSign:false,autoRelease:false,dryRun:false},");
    out.append("vmView:'cards',activeRunId:0,runDetail:null,runLogs:[],lastSeq:0,sse:null,logSearch:'',logLevel:'all',logJob:'',logTs:true,logWrap:true,cfmCb:null,");
    out.append("relForm:{project:'kstudio',tag:'v0.3.32',commit:'e1a2b3c',repo:'kense-labs/kstudio',notes:''}};\n");

    out.append("function esc(s){return String(s==null?'':s).replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;').replace(/\"/g,'&quot;');}\n");
    out.append("function fmtBytes(b){const n=Number(b||0);if(n<1024)return n+' B';if(n<1048576)return (n/1024).toFixed(1)+' KB';if(n<1073741824)return (n/1048576).toFixed(1)+' MB';return (n/1073741824).toFixed(2)+' GB';}\n");
    out.append("function fmtDur(ms){const n=Number(ms||0);if(n<=0)return '--';if(n<1000)return n+'ms';const s=n/1000;if(s<60)return s.toFixed(1)+'s';return Math.floor(s/60)+'m '+Math.round(s%60)+'s';}\n");
    out.append("function fmtTime(ms){if(!ms)return '';const d=new Date(Number(ms));return d.toTimeString().slice(0,8);}\n");
    out.append("function osSvg(os){if(os==='macos')return '<svg class=\"ic md\" viewBox=\"0 0 16 16\" fill=\"currentColor\"><path d=\"M11.6 8.4c0-1.6 1.3-2.4 1.4-2.5-.8-1.1-2-1.3-2.4-1.3-1-.1-2 .6-2.5.6-.5 0-1.3-.6-2.2-.6-1.1 0-2.1.7-2.7 1.7-1.2 2-.3 5 .8 6.6.6.8 1.2 1.7 2.1 1.6.8 0 1.2-.5 2.2-.5 1 0 1.3.5 2.2.5.9 0 1.5-.8 2-1.6.6-.9.9-1.8.9-1.9-.1 0-1.8-.7-1.8-2.6zM9.9 3.5c.4-.6.8-1.3.7-2-.7 0-1.5.5-2 1-.4.5-.8 1.2-.7 2 .8.1 1.5-.4 2-1z\"/></svg>';");
    out.append("if(os==='windows')return '<svg class=\"ic md\" viewBox=\"0 0 16 16\" fill=\"currentColor\"><path d=\"M2 3.2l5.2-.7v5H2V3.2zm5.8-.8L14 1.5v6H7.8v-5.1zM2 8.2h5.2v5L2 12.5V8.2zm5.8 0H14v6.3l-6.2-.9V8.2z\"/></svg>';");
    out.append("return '<svg class=\"ic md\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.4\"><circle cx=\"8\" cy=\"5\" r=\"2.4\"/><path d=\"M4.2 13.5c.4-3.1 1.8-5.1 3.8-5.1s3.4 2 3.8 5.1\"/><path d=\"M6.4 13.5h3.2\" stroke-linecap=\"round\"/></svg>';}\n");
    out.append("function chipForStatus(st){const s=String(st||'idle').toLowerCase();if(s==='succeeded'||s==='ready'||s==='ok'||s==='verified')return '<span class=\"chip ok\"><span class=\"sdot ok\"></span>'+esc(st)+'</span>';");
    out.append("if(s==='running'||s==='starting'||s==='busy')return '<span class=\"chip live\"><span class=\"sdot live\"></span>'+esc(st)+'</span>';");
    out.append("if(s==='failed'||s==='error'||s==='missing'||s==='cancelled')return '<span class=\"chip err\"><span class=\"sdot err\"></span>'+esc(st)+'</span>';");
    out.append("if(s==='drift'||s==='queued'||s==='pending'||s==='stopping')return '<span class=\"chip warn\"><span class=\"sdot warn\"></span>'+esc(st)+'</span>';");
    out.append("return '<span class=\"chip\"><span class=\"sdot\"></span>'+esc(st||'stopped')+'</span>';}\n");

    out.append("let toastTimer=null;function toast(msg,isErr){const el=document.getElementById('kui-toast');if(!el)return;el.textContent=msg;el.className='show'+(isErr?' err':'');clearTimeout(toastTimer);toastTimer=setTimeout(()=>{el.className='';},3000);}\n");
    out.append("function setProg(on){const el=document.getElementById('top-prog');if(el)el.className=on?'on':'';}\n");
    out.append("function applyTheme(){document.documentElement.setAttribute('data-theme',S.theme);localStorage.setItem('kact-theme',S.theme);const b=document.getElementById('theme-btn');if(b)b.innerHTML=S.theme==='dark'?'<svg class=\"ic\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\"><circle cx=\"8\" cy=\"8\" r=\"3\"/><path d=\"M8 1.8v1.4M8 12.8v1.4M1.8 8h1.4M12.8 8h1.4M3.6 3.6l1 1M11.4 11.4l1 1M12.4 3.6l-1 1M4.6 11.4l-1 1\" stroke-linecap=\"round\"/></svg>':'<svg class=\"ic\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\"><path d=\"M12.8 10.2A5.5 5.5 0 0 1 5.8 3.2a5.5 5.5 0 1 0 7 7z\"/></svg>';}\n");
    out.append("function toggleTheme(){S.theme=S.theme==='dark'?'light':'dark';applyTheme();}\n");
    out.append("function applyI18n(){const d=I18N[S.lang]||I18N.en;document.querySelectorAll('[data-i18n]').forEach(el=>{const k=el.getAttribute('data-i18n');if(d[k])el.textContent=d[k];});const lt=document.getElementById('lang-txt');if(lt)lt.textContent=S.lang==='zh'?'EN':'ZH';localStorage.setItem('kact-lang',S.lang);}\n");
    out.append("function toggleLang(){S.lang=S.lang==='zh'?'en':'zh';applyI18n();renderCurrentPage();}\n");
    out.append("async function apiGet(url){const r=await fetch(url,{cache:'no-store'});const j=await r.json();if(!r.ok&&j&&j.error)throw new Error(j.error);return j;}\n");
    out.append("async function apiPost(url,body){setProg(true);try{const r=await fetch(url,{method:'POST',headers:{'Content-Type':'application/json','X-Kact-Control':'1'},body:JSON.stringify(body||{})});const j=await r.json();if(!r.ok||j.ok===false)throw new Error(j.error||j.reason||('HTTP '+r.status));return j;}finally{setProg(false);}}\n");
    out.append("function openModal(title,bodyHtml,footHtml,sizeCls){document.getElementById('kui-modal-title').textContent=title;document.getElementById('kui-modal-body').innerHTML=bodyHtml;document.getElementById('kui-modal-foot').innerHTML=footHtml||'<button type=\"button\" data-kui-control=\"button\" class=\"kui-btn\" onclick=\"closeModal()\">Close</button>';const box=document.getElementById('kui-modal-box');box.className='modal'+(sizeCls?' '+sizeCls:'');document.getElementById('kui-modal').classList.add('open');}\n");
    out.append("function closeModal(){document.getElementById('kui-modal').classList.remove('open');}\n");
    out.append("function openConfirm(title,msg,okLbl,cb){document.getElementById('cfm-title').textContent=title;document.getElementById('cfm-msg').textContent=msg;document.getElementById('cfm-ok-btn').textContent=okLbl||'Confirm';S.cfmCb=cb;document.getElementById('confirm-modal').classList.add('open');}\n");
    out.append("function closeConfirm(){document.getElementById('confirm-modal').classList.remove('open');S.cfmCb=null;}\n");
    out.append("async function runConfirm(){const fn=S.cfmCb;closeConfirm();if(fn)await fn();}\n");
    out.append("function copyText(t,lbl){if(navigator.clipboard&&navigator.clipboard.writeText){navigator.clipboard.writeText(t).then(()=>toast((lbl||'Copied')+' ✓'));}else{toast(t);}}\n");
    out.append("function hlYaml(raw){return esc(raw).split('\\n').map(ln=>{if(/^\\s*#/.test(ln))return '<span class=\"sy-c\">'+ln+'</span>';return ln.replace(/^(\\s*[A-Za-z0-9_.-]+)(:)/,'<span class=\"sy-k\">$1</span>$2').replace(/('[^']*'|\"[^\"]*\")/g,'<span class=\"sy-s\">$1</span>');}).join('\\n');}\n");
}

fn append_bc_script_views(out: u8[>..]&) {
    out.append("function nav(p){S.page=p;document.querySelectorAll('.page').forEach(el=>el.classList.toggle('active',el.id==='page-'+p));document.querySelectorAll('.nav-item').forEach(el=>el.classList.toggle('active',el.getAttribute('data-page')===p));if(p!=='detail')stopSse();renderCurrentPage();if(p==='projects'&&!S.projects.length)loadProjects();if(p==='workflows'&&!S.workflows.length)loadWorkflows();if(p==='runners')loadRunners();if(p==='vms')loadVms();if(p==='envs'&&!S.envs)loadEnvs(false);if(p==='artifacts')loadArtifacts();if(p==='releases'&&!S.releaseMat)verifyRelease();if(p==='cache'&&!S.cache)loadCache(false);if(p==='detail'&&S.activeRunId)openRun(S.activeRunId);}\n");
    out.append("function renderCurrentPage(){if(S.page==='dashboard')renderDashboard();else if(S.page==='projects')renderProjects();else if(S.page==='workflows')renderWorkflows();else if(S.page==='builds')renderBuilds();else if(S.page==='detail')renderDetail();else if(S.page==='runners')renderRunners();else if(S.page==='vms')renderVms();else if(S.page==='envs')renderEnvs();else if(S.page==='artifacts')renderArtifacts();else if(S.page==='releases')renderReleases();else if(S.page==='cache')renderCache();else if(S.page==='settings')renderSettings();}\n");

    out.append("function updateChrome(){const m=S.metrics;const ov=S.overview;const vms=S.vms||[];const liveVms=vms.filter(v=>v.state==='ready'||v.state==='busy'||v.state==='starting').length;");
    out.append("if(m){const pct=m.totalRamMb>0?Math.min(100,Math.round(m.usedRamMb*100/m.totalRamMb)):0;const usedG=(m.usedRamMb/1024).toFixed(1),totG=(m.totalRamMb/1024).toFixed(0);");
    out.append("const cls=pct>=85?'err':pct>=70?'warn':'';const rt=document.getElementById('tb-ram-txt');if(rt)rt.textContent='RAM '+usedG+'/'+totG+'G';");
    out.append("const rf=document.getElementById('tb-ram-fill');if(rf){rf.style.width=pct+'%';rf.className='meter-fill'+(cls?' '+cls:'');}");
    out.append("const sr=document.getElementById('sb-ram');if(sr)sr.textContent=usedG+' / '+totG+' GiB';");
    out.append("const sb=document.getElementById('sb-ram-bar');if(sb){sb.style.width=pct+'%';sb.className='bar-fill'+(cls?' '+cls:' ok');}");
    out.append("const sw=document.getElementById('sb-swap');if(sw)sw.textContent='Swap '+(m.swapUsedMb/1024).toFixed(1)+'G';");
    out.append("const sd=document.getElementById('sb-disk');if(sd)sd.textContent='NVMe '+m.dataDiskFreeGb+'G';}");
    out.append("const vc=document.getElementById('tb-vm-chip');if(vc)vc.textContent='VMs '+liveVms+'/'+vms.length;");
    out.append("const nv=document.getElementById('nb-vms');if(nv){nv.textContent=liveVms+'/'+vms.length;nv.className='nav-badge'+(liveVms>0?' live':'');}");
    out.append("const np=document.getElementById('nb-proj');if(np)np.textContent=String((S.projects&&S.projects.length)||((ov&&ov.stats&&ov.stats.projects)||0));");
    out.append("const nr=document.getElementById('nb-runs');if(nr&&ov&&ov.stats){nr.textContent=String(ov.stats.running||ov.stats.totalRuns||0);nr.className='nav-badge'+(ov.stats.running>0?' live':'');}}\n");

    // Page 1: Dashboard
    out.append("function renderDashboard(){const el=document.getElementById('dash-body');if(!el)return;const ov=S.overview||{stats:{},runs:[],releases:[]};const st=ov.stats||{};const m=S.metrics||{};const runs=ov.runs||[];");
    out.append("const fin=runs.filter(r=>r.status==='succeeded'||r.status==='failed');const rate=fin.length?Math.round(runs.filter(r=>r.status==='succeeded').length*100/fin.length):100;");
    out.append("const durs=fin.map(r=>(r.finishedAtMs&&r.startedAtMs)?(r.finishedAtMs-r.startedAtMs):0).filter(x=>x>0);const avgD=durs.length?Math.round(durs.reduce((a,b)=>a+b,0)/durs.length):0;");
    out.append("const liveVms=(S.vms||[]).filter(v=>v.state==='ready'||v.state==='busy').length;const ramPct=m.totalRamMb?Math.round(m.usedRamMb*100/m.totalRamMb):0;");
    out.append("let h='<div class=\"kpi-grid\">';");
    out.append("h+='<div class=\"kpi\"><div class=\"kpi-lbl\"><span>Active / Total Runs</span><span class=\"sdot '+(st.running>0?'live':'ok')+'\"></span></div><div class=\"kpi-val\">'+(st.running||0)+' <span style=\"font-size:13px;color:var(--muted);font-weight:400\">/ '+(st.totalRuns||0)+'</span></div><div class=\"kpi-sub\">SQLite WAL persistent queue</div></div>';");
    out.append("h+='<div class=\"kpi\"><div class=\"kpi-lbl\"><span>Success Rate</span><span class=\"mono\">Avg '+fmtDur(avgD)+'</span></div><div class=\"kpi-val\">'+rate+'%</div><div class=\"kpi-sub\">'+(st.succeeded||0)+' succeeded · '+(st.failed||0)+' failed</div></div>';");
    out.append("h+='<div class=\"kpi\"><div class=\"kpi-lbl\"><span>Active Runners & VMs</span><span class=\"chip '+(S.ejectSafe?'ok':'warn')+'\">'+(S.ejectSafe?'Eject Safe':'VM Active')+'</span></div><div class=\"kpi-val\">'+(1+liveVms)+' <span style=\"font-size:13px;color:var(--muted);font-weight:400\">online</span></div><div class=\"kpi-sub\">1 Native Mac + '+liveVms+'/'+(S.vms||[]).length+' QEMU VMs</div></div>';");
    out.append("h+='<div class=\"kpi\"><div class=\"kpi-lbl\"><span>Host Memory Guard</span><span class=\"mono\">'+ramPct+'%</span></div><div class=\"kpi-val\">'+((m.usedRamMb||0)/1024).toFixed(1)+' <span style=\"font-size:13px;color:var(--muted);font-weight:400\">/ '+((m.totalRamMb||32768)/1024).toFixed(0)+' GiB</span></div><div class=\"bar-track\" style=\"margin-top:4px\"><div class=\"bar-fill '+(ramPct>85?'err':ramPct>70?'warn':'ok')+'\" style=\"width:'+ramPct+'%\"></div></div><div class=\"kpi-sub\">Swap '+((m.swapUsedMb||0)/1024).toFixed(1)+'G · QEMU RSS '+(m.activeQemuRssMb||0)+' MB · NVMe '+(m.dataDiskFreeGb||0)+'G free</div></div></div>';");
    out.append("h+='<div class=\"split2\"><div class=\"card\"><div class=\"card-h\"><span class=\"card-title\">Recent Cross-Platform Builds</span><button type=\"button\" data-kui-control=\"button\" class=\"kui-btn ghost sm\" onclick=\"nav(\\'builds\\')\">New Build</button></div><div class=\"tbl-wrap\">';");
    out.append("if(!runs.length){h+='<div class=\"empty\">No build runs recorded yet. Launch a 6-architecture build from Build Center.</div>';}else{h+='<table class=\"kui-tbl\"><thead><tr><th>ID</th><th>Project</th><th>Version</th><th>Targets</th><th>Status</th><th>Duration</th></tr></thead><tbody>';");
    out.append("runs.slice(0,8).forEach(r=>{const cnt=String(r.targets||'').split(',').filter(Boolean).length;h+='<tr class=\"clickable\" onclick=\"openRun('+r.id+')\"><td class=\"mono\">#'+r.id+'</td><td><b>'+esc(r.project)+'</b></td><td class=\"mono\">'+esc(r.version)+'</td><td class=\"mono\">'+cnt+' arch</td><td>'+chipForStatus(r.status)+'</td><td class=\"mono\">'+fmtDur(r.finishedAtMs&&r.startedAtMs?r.finishedAtMs-r.startedAtMs:0)+'</td></tr>';});h+='</tbody></table>';}");
    out.append("h+='</div></div><div class=\"card\"><div class=\"card-h\"><span class=\"card-title\">6-Architecture Fleet Readiness</span><button type=\"button\" data-kui-control=\"button\" class=\"kui-btn ghost sm\" onclick=\"nav(\\'vms\\')\">Manage VMs</button></div><div class=\"tbl-wrap\"><table class=\"kui-tbl\"><thead><tr><th>Target</th><th>Execution Path</th><th>Runner</th><th>Status</th></tr></thead><tbody>';");
    out.append("TARGETS.forEach(t=>{const vm=t.vm?(S.vms||[]).find(x=>x.name===t.vm):null;const stTxt=t.vm?(vm?vm.state:'unimported'):'ready';h+='<tr><td><b>'+t.osName+' '+t.arch+'</b> <span class=\"mono\" style=\"color:var(--muted);font-size:11px\">'+t.id+'</span></td><td>'+esc(t.accel)+'</td><td class=\"mono\">'+esc(t.vm||'macos-local')+'</td><td>'+chipForStatus(stTxt)+'</td></tr>';});");
    out.append("h+='</tbody></table></div></div></div>';el.innerHTML=h;}\n");

    // Page 2: Projects
    out.append("function renderProjects(){const el=document.getElementById('proj-body');if(!el)return;const ps=S.projects||[];");
    out.append("if(!ps.length){el.innerHTML='<div class=\"card empty\">No projects discovered yet. Click <b>Re-scan Workspace</b>.</div>';return;}");
    out.append("let h='<div class=\"card\"><div class=\"tbl-wrap\"><table class=\"kui-tbl\"><thead><tr><th>Project</th><th>Repository</th><th>.kact/build.kcl</th><th>Workflow</th><th>Version Source</th><th>Actions</th></tr></thead><tbody>';");
    out.append("ps.forEach(p=>{h+='<tr><td><b>'+esc(p.name)+'</b><div class=\"mono\" style=\"font-size:11px;color:var(--muted)\">'+esc(p.rootDir)+'</div></td><td class=\"mono\">'+esc(p.repo)+'</td><td>'+(p.hasBuildKcl?'<span class=\"chip ok\">build.kcl</span>':'<span class=\"chip\">none</span>')+'</td><td>'+(p.hasWorkflow?'<span class=\"chip ok\">cross-build.yml</span>':'<span class=\"chip\">none</span>')+'</td><td class=\"mono\">'+esc(p.versionSource||'-')+'</td><td><div style=\"display:flex;gap:6px\"><button type=\"button\" data-kui-control=\"button\" class=\"kui-btn sm\" onclick=\"inspectProjectConfig(\\''+esc(p.name)+'\\')\">Inspect KCL</button><button type=\"button\" data-kui-control=\"button\" class=\"kui-btn primary sm\" onclick=\"S.buildForm.project=\\''+esc(p.name)+'\\';nav(\\'builds\\')\">Build</button></div></td></tr>';});");
    out.append("h+='</tbody></table></div></div>';el.innerHTML=h;}\n");

    // Page 3: Workflows
    out.append("function renderWorkflows(){const el=document.getElementById('wf-body');if(!el)return;const wfs=S.workflows||[];");
    out.append("if(!wfs.length){el.innerHTML='<div class=\"card empty\">No .github/workflows/*.yml files found in current filter.</div>';return;}");
    out.append("let h='<div class=\"card\"><div class=\"tbl-wrap\"><table class=\"kui-tbl\"><thead><tr><th>Project</th><th>Workflow File</th><th>Compatibility</th><th>Actions</th></tr></thead><tbody>';");
    out.append("wfs.forEach(w=>{h+='<tr><td><b>'+esc(w.project)+'</b></td><td class=\"mono\">'+esc(w.path)+'</td><td><span class=\"chip ok\">Standard GHA</span> '+(w.crossBuild?'<span class=\"chip live\">6-Arch Matrix</span>':'')+'</td><td><div style=\"display:flex;gap:6px\"><button type=\"button\" data-kui-control=\"button\" class=\"kui-btn sm\" onclick=\"viewWorkflowYaml(\\''+esc(w.project)+'\\',\\''+esc(w.file)+'\\')\">View YAML</button><button type=\"button\" data-kui-control=\"button\" class=\"kui-btn primary sm\" onclick=\"S.buildForm.project=\\''+esc(w.project)+'\\';nav(\\'builds\\')\">Run</button></div></td></tr>';});");
    out.append("h+='</tbody></table></div></div>';el.innerHTML=h;}\n");

    // Page 4: Cross-Platform Build Center
    out.append("function renderBuilds(){const el=document.getElementById('builds-body');if(!el)return;const f=S.buildForm;const projs=(S.projects&&S.projects.length)?S.projects.map(p=>p.name):['kstudio','kcode','kact','krun'];");
    out.append("if(!projs.includes(f.project))projs.unshift(f.project);const lastByTarget={};((S.overview&&S.overview.runs)||[]).forEach(r=>{String(r.targets||'').split(',').forEach(tid=>{if(tid&&!lastByTarget[tid])lastByTarget[tid]=r.status;});});");
    out.append("let h='<div class=\"card\"><div class=\"form-grid\">';");
    out.append("h+='<div class=\"field\"><label>Project</label><select class=\"kui-input\" onchange=\"S.buildForm.project=this.value\">'+projs.map(p=>'<option value=\"'+esc(p)+'\"'+(p===f.project?' selected':'')+'>'+esc(p)+'</option>').join('')+'</select></div>';");
    out.append("h+='<div class=\"field\"><label>Git Ref (Branch / Tag / Commit)</label><input data-kui-control=\"field\" class=\"kui-input mono\" value=\"'+esc(f.gitRef)+'\" oninput=\"S.buildForm.gitRef=this.value\"></div>';");
    out.append("h+='<div class=\"field\"><label>Build Version</label><input data-kui-control=\"field\" class=\"kui-input mono\" value=\"'+esc(f.version)+'\" oninput=\"S.buildForm.version=this.value\"></div>';");
    out.append("h+='<div class=\"field\"><label>Build Mode</label><div class=\"seg\" style=\"height:32px\">'+['candidate','signed','release'].map(m=>'<button type=\"button\" class=\"seg-btn\" aria-pressed=\"'+(f.mode===m?'true':'false')+'\" onclick=\"S.buildForm.mode=\\''+m+'\\';renderBuilds()\">'+m+'</button>').join('')+'</div></div>';");
    out.append("h+='</div><div style=\"display:flex;align-items:center;justify-content:space-between;gap:14px;flex-wrap:wrap;margin-top:12px;padding-top:12px;border-top:1px solid var(--hairline)\">';");
    out.append("h+='<div style=\"display:flex;align-items:center;gap:16px;flex-wrap:wrap\">';");
    out.append("h+='<div style=\"display:inline-flex;align-items:center;gap:6px;font-size:12px;color:var(--text-secondary)\"><span>Concurrency</span><div class=\"seg\">'+[1,2,3,4].map(n=>'<button type=\"button\" class=\"seg-btn\" aria-pressed=\"'+(f.concurrency===n?'true':'false')+'\" onclick=\"S.buildForm.concurrency='+n+';renderBuilds()\">'+n+'</button>').join('')+'</div></div>';");
    out.append("h+='<label class=\"sw-label\"><button type=\"button\" data-kui-control=\"switch\" role=\"switch\" class=\"kui-switch\" aria-checked=\"'+f.runTests+'\" onclick=\"S.buildForm.runTests=!S.buildForm.runTests;renderBuilds()\"></button><span>Run Tests</span></label>';");
    out.append("h+='<label class=\"sw-label\"><button type=\"button\" data-kui-control=\"switch\" role=\"switch\" class=\"kui-switch\" aria-checked=\"'+f.codeSign+'\" onclick=\"S.buildForm.codeSign=!S.buildForm.codeSign;renderBuilds()\"></button><span>Code Sign</span></label>';");
    out.append("h+='<label class=\"sw-label\"><button type=\"button\" data-kui-control=\"switch\" role=\"switch\" class=\"kui-switch\" aria-checked=\"'+f.autoRelease+'\" onclick=\"S.buildForm.autoRelease=!S.buildForm.autoRelease;renderBuilds()\"></button><span>Auto Release</span></label>';");
    out.append("h+='<label class=\"sw-label\"><button type=\"button\" data-kui-control=\"switch\" role=\"switch\" class=\"kui-switch\" aria-checked=\"'+f.dryRun+'\" onclick=\"S.buildForm.dryRun=!S.buildForm.dryRun;renderBuilds()\"></button><span>Dry-Run Plan</span></label>';");
    out.append("h+='</div><span class=\"chip\">'+S.selectedTargets.size+' / 6 targets selected</span></div></div>';");
    out.append("if(f.concurrency>2){h+='<div class=\"banner warn\"><span>32 GiB Host Memory Guard: max parallel QEMU VMs is clamped to 2 (12 GiB guest ceiling) by resource_budget_ctx.</span></div>';}");
    out.append("h+='<div class=\"target-grid\">';");
    out.append("TARGETS.forEach(t=>{const sel=S.selectedTargets.has(t.id);const vm=t.vm?(S.vms||[]).find(v=>v.name===t.vm):null;const ready=!t.vm||(vm&&(vm.state==='ready'||vm.state==='busy'));const vmLbl=t.vm?(vm?(vm.name+' · '+vm.state):(t.vm+' · not imported')):'macos-local · ready';");
    out.append("h+='<div class=\"tcard'+(sel?' sel':'')+'\" tabindex=\"0\" onclick=\"toggleTarget(\\''+t.id+'\\')\"><div class=\"tcard-top\"><div class=\"tcard-os\"><div class=\"tcard-ic\">'+osSvg(t.os)+'</div><div><div style=\"font-weight:600;font-size:13.5px\">'+t.osName+' '+t.arch+'</div><div class=\"mono\" style=\"font-size:11px;color:var(--muted)\">'+t.id+'</div></div></div>';");
    out.append("h+='<div class=\"tcard-chk\">'+(sel?'<svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2.2\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M3.5 8.5l3 3 6-6.5\"/></svg>':'')+'</div></div>';");
    out.append("h+='<div class=\"tcard-meta\"><span class=\"chip\">'+esc(t.mode)+'</span><span class=\"chip\">'+esc(t.accel)+'</span><span class=\"chip mono\">'+esc(t.ext)+'</span></div>';");
    out.append("h+='<div class=\"tcard-foot\"><span><span class=\"sdot '+(ready?'ok':'warn')+'\" style=\"margin-right:5px\"></span>'+esc(vmLbl)+'</span><span class=\"mono\">'+t.est+(lastByTarget[t.id]?' · '+lastByTarget[t.id]:'')+'</span></div></div>';});");
    out.append("h+='</div>';el.innerHTML=h;}\n");

    // Page 5: Build Detail + Interactive SVG DAG + Timeline + RAM Sparkline + Precision Logs
    out.append("function renderDetail(){const el=document.getElementById('detail-body');if(!el)return;const runs=(S.overview&&S.overview.runs)||[];const sel=document.getElementById('det-run-sel');");
    out.append("if(sel){sel.innerHTML=runs.length?runs.map(r=>'<option value=\"'+r.id+'\"'+(r.id===S.activeRunId?' selected':'')+'>#'+r.id+' · '+esc(r.project)+' '+esc(r.version)+' ('+esc(r.status)+')</option>').join(''):'<option value=\"0\">No runs</option>';}");
    out.append("const d=S.runDetail;if(!d||!d.run){el.innerHTML='<div class=\"card empty\">Select a build run above or start a new cross-platform build.</div>';return;}");
    out.append("const run=d.run,jobs=d.jobs||[];document.getElementById('det-title').innerHTML='Run #'+run.id+' · '+esc(run.project)+' <span class=\"mono\" style=\"color:var(--muted);font-weight:400\">'+esc(run.version)+'</span> '+chipForStatus(run.status);");
    out.append("document.getElementById('det-sub').textContent='Ref: '+run.gitRef+' · Mode: '+run.mode+' · Concurrency: '+run.concurrency+' · Targets: '+run.targets;");
    out.append("const s0=jobs.filter(j=>Number(j.stage||0)===0),s1=jobs.filter(j=>Number(j.stage||0)>0);");
    out.append("let h='<div class=\"card\"><div class=\"card-h\"><span class=\"card-title\">Cross-Compile & Verification DAG</span><span class=\"mono\" style=\"font-size:11.5px;color:var(--muted)\">Click a node to filter terminal logs · Stage 0 Cross/Native -> Stage 1 Target-Native QEMU</span></div>';");
    out.append("h+='<div class=\"dag-flow\" id=\"dag-flow\"><svg class=\"dag-svg\" id=\"dag-svg\"></svg>';");
    out.append("h+='<div class=\"dag-stage\"><div class=\"dag-st-h\">Stage 0 · Compile / Native ('+s0.length+')</div>'+s0.map(j=>dagNodeHtml(j)).join('')+'</div>';");
    out.append("if(s1.length){h+='<div class=\"dag-stage\"><div class=\"dag-st-h\">Stage 1 · Target-Native Package & Smoke ('+s1.length+')</div>'+s1.map(j=>dagNodeHtml(j)).join('')+'</div>';}");
    out.append("h+='</div></div>';");
    out.append("h+='<div class=\"split2\"><div class=\"card\"><div class=\"card-h\"><span class=\"card-title\">Job Execution Timeline</span><span class=\"mono\" style=\"font-size:11px;color:var(--muted)\">'+jobs.length+' jobs</span></div>';");
    out.append("const t0=Math.min(...jobs.map(j=>j.startedAtMs||run.startedAtMs||Date.now()));const t1=Math.max(...jobs.map(j=>j.finishedAtMs||Date.now()),t0+1000);const span=Math.max(1000,t1-t0);");
    out.append("jobs.forEach(j=>{const st=j.startedAtMs||t0,en=j.finishedAtMs||(j.status==='running'?Date.now():st+50);const left=Math.max(0,Math.min(95,((st-t0)/span)*100));const wid=Math.max(3,Math.min(100-left,((en-st)/span)*100));const bc=j.status==='succeeded'?'ok':j.status==='failed'?'err':j.status==='running'?'live':'';");
    out.append("h+='<div class=\"tl-row\"><span class=\"mono\" style=\"overflow:hidden;text-overflow:ellipsis;white-space:nowrap\">'+esc(j.jobKey)+'</span><div class=\"tl-track\"><div class=\"tl-bar '+bc+'\" style=\"left:'+left.toFixed(1)+'%;width:'+wid.toFixed(1)+'%\"></div></div><span class=\"mono\" style=\"text-align:right;color:var(--muted)\">'+fmtDur(en-st)+'</span></div>';});");
    out.append("h+='</div><div class=\"card\"><div class=\"card-h\"><span class=\"card-title\">Live Host Memory & Swap Telemetry</span><span class=\"mono\" style=\"font-size:11px;color:var(--muted)\">32 GiB Guard</span></div>'+renderSparklineSvg()+'</div></div>';");
    out.append("h+='<div class=\"log-card\"><div class=\"log-bar\"><div class=\"lb-l\"><span class=\"chip mono\">'+(S.logJob?('Job: '+esc(S.logJob)):'All Jobs')+'</span>'+(S.logJob?'<button type=\"button\" data-kui-control=\"button\" class=\"kui-btn ghost sm\" onclick=\"S.logJob=\\'\\';renderDetail()\">Clear</button>':'');");
    out.append("h+='<div class=\"search-wrap\" style=\"width:190px\"><svg class=\"search-ic\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.6\"><circle cx=\"7\" cy=\"7\" r=\"4.8\"/><path d=\"M10.7 10.7L14 14\" stroke-linecap=\"round\"/></svg><input data-kui-control=\"field\" type=\"search\" class=\"kui-input\" style=\"height:26px;font-size:12px\" placeholder=\"Search logs...\" value=\"'+esc(S.logSearch)+'\" oninput=\"S.logSearch=this.value;renderLogs()\"></div>';");
    out.append("h+='<div class=\"seg\">'+['all','info','warn','error'].map(lv=>'<button type=\"button\" class=\"seg-btn\" aria-pressed=\"'+(S.logLevel===lv?'true':'false')+'\" onclick=\"S.logLevel=\\''+lv+'\\';renderDetail()\">'+lv+'</button>').join('')+'</div></div>';");
    out.append("h+='<div class=\"lb-r\"><span class=\"mono\" id=\"log-cnt\" style=\"font-size:11px;color:var(--muted)\">0 lines</span><button type=\"button\" data-kui-control=\"button\" class=\"kui-btn sm\" onclick=\"S.logTs=!S.logTs;renderLogs()\">TS</button><button type=\"button\" data-kui-control=\"button\" class=\"kui-btn sm\" onclick=\"S.logWrap=!S.logWrap;renderLogs()\">Wrap</button><button type=\"button\" data-kui-control=\"button\" class=\"kui-btn sm\" onclick=\"copyLogs()\">Copy</button></div></div>';");
    out.append("h+='<div id=\"logs\" class=\"'+(S.logWrap?'':'nowrap')+(S.logTs?'':' no-ts')+'\"></div></div>';");
    out.append("el.innerHTML=h;renderLogs();requestAnimationFrame(drawDagEdges);}\n");

    out.append("function dagNodeHtml(j){const act=S.logJob===j.jobKey?' active':'';return '<div class=\"dag-node'+act+'\" data-job=\"'+esc(j.jobKey)+'\" data-needs=\"'+esc(j.needs||'')+'\" onclick=\"S.logJob=(S.logJob===\\''+esc(j.jobKey)+'\\'?\\'\\':\\''+esc(j.jobKey)+'\\');renderDetail()\" onmouseenter=\"hiDag(\\''+esc(j.jobKey)+'\\')\" onmouseleave=\"hiDag(\\'\\')\"><div class=\"dag-node-t\"><span>'+esc(j.jobKey)+'</span>'+chipForStatus(j.status)+'</div><div class=\"dag-node-s\"><span class=\"mono\">'+esc(j.runnerId)+'</span><span class=\"mono\">'+fmtDur(j.finishedAtMs&&j.startedAtMs?j.finishedAtMs-j.startedAtMs:0)+'</span></div></div>';}\n");
    out.append("function drawDagEdges(){const flow=document.getElementById('dag-flow'),svg=document.getElementById('dag-svg');if(!flow||!svg||!flow.getBoundingClientRect)return;const fr=flow.getBoundingClientRect();svg.setAttribute('width',String(flow.scrollWidth||600));svg.setAttribute('height',String(flow.scrollHeight||240));const nodes={};flow.querySelectorAll('.dag-node').forEach(n=>{nodes[n.getAttribute('data-job')]=n;});let paths='';flow.querySelectorAll('.dag-node').forEach(n=>{const to=n.getAttribute('data-job');const needs=(n.getAttribute('data-needs')||'').split(',').filter(Boolean);needs.forEach(src=>{const sn=nodes[src];if(!sn)return;const r1=sn.getBoundingClientRect(),r2=n.getBoundingClientRect();const x1=r1.right-fr.left+flow.scrollLeft,y1=r1.top-fr.top+r1.height/2,x2=r2.left-fr.left+flow.scrollLeft,y2=r2.top-fr.top+r2.height/2,dx=Math.max(24,(x2-x1)*0.5);paths+='<path class=\"dag-edge\" data-src=\"'+esc(src)+'\" data-dst=\"'+esc(to)+'\" d=\"M'+x1+','+y1+' C'+(x1+dx)+','+y1+' '+(x2-dx)+','+y2+' '+x2+','+y2+'\"/>';});});svg.innerHTML=paths;}\n");
    out.append("function hiDag(job){const flow=document.getElementById('dag-flow');if(!flow)return;flow.querySelectorAll('.dag-edge').forEach(e=>{if(!job){e.classList.remove('hi','dim');return;}const m=e.getAttribute('data-src')===job||e.getAttribute('data-dst')===job;e.classList.toggle('hi',m);e.classList.toggle('dim',!m);});}\n");
    out.append("function renderSparklineSvg(){const pts=S.ramHist.length?S.ramHist:[{ram:50,swap:0}];const W=360,H=90;const p1=pts.map((p,i)=>{const x=pts.length>1?(i*(W-12)/(pts.length-1))+6:W/2;const y=H-8-(Math.min(100,p.ram)/100)*(H-18);return x.toFixed(1)+','+y.toFixed(1);}).join(' ');const m=S.metrics||{};return '<svg viewBox=\"0 0 '+W+' '+H+'\" style=\"width:100%;height:96px;display:block\"><polyline fill=\"none\" stroke=\"var(--accent)\" stroke-width=\"1.8\" points=\"'+p1+'\"/><line x1=\"0\" y1=\"'+(H-8-0.78*(H-18))+'\" x2=\"'+W+'\" y2=\"'+(H-8-0.78*(H-18))+'\" stroke=\"var(--warning)\" stroke-dasharray=\"3 3\" stroke-width=\"1\"/></svg><div style=\"display:flex;justify-content:space-between;font-size:11.5px;color:var(--muted)\" class=\"mono\"><span>RAM '+((m.usedRamMb||0)/1024).toFixed(1)+' / '+((m.totalRamMb||32768)/1024).toFixed(0)+' GiB</span><span>Swap '+((m.swapUsedMb||0)/1024).toFixed(1)+' GiB</span><span>QEMU RSS '+(m.activeQemuRssMb||0)+' MB</span></div>';}\n");
    out.append("function renderLogs(){const box=document.getElementById('logs');if(!box)return;box.className=(S.logWrap?'':'nowrap')+(S.logTs?'':' no-ts');const q=S.logSearch.trim().toLowerCase();const rows=(S.runLogs||[]).filter(l=>{if(S.logJob&&l.job!==S.logJob)return false;if(S.logLevel!=='all'&&String(l.level||'info').toLowerCase()!==S.logLevel)return false;if(q&&!(String(l.line||'').toLowerCase().includes(q)||String(l.job||'').toLowerCase().includes(q)))return false;return true;});");
    out.append("const lc=document.getElementById('log-cnt');if(lc)lc.textContent=rows.length+' lines';");
    out.append("if(!rows.length){box.innerHTML='<div class=\"empty\">No matching log lines yet.</div>';return;}");
    out.append("box.innerHTML=rows.map(l=>{let msg=esc(l.line);if(q){const re=new RegExp('('+q.replace(/[.*+?^${}()|[\\]\\\\]/g,'\\\\$&')+')','gi');msg=msg.replace(re,'<mark>$1</mark>');}const lv=String(l.level||'info').toLowerCase();const cls=lv==='error'?' lv-err':lv==='warn'?' lv-warn':'';return '<div class=\"ll'+cls+'\"><span class=\"ll-ts\">'+fmtTime(l.tsMs)+'</span><span class=\"ll-job\">'+esc(l.job)+'</span><span class=\"ll-msg\">'+msg+'</span></div>';}).join('');box.scrollTop=box.scrollHeight;}\n");
    out.append("function copyLogs(){const txt=(S.runLogs||[]).map(l=>'['+fmtTime(l.tsMs)+'] ['+l.job+'] '+l.line).join('\\n');copyText(txt,'Logs');}\n");

    // Page 6: Runners
    out.append("function renderRunners(){const el=document.getElementById('runners-body');if(!el)return;const rs=S.runners||[];");
    out.append("let h='<div class=\"card\"><div class=\"tbl-wrap\"><table class=\"kui-tbl\"><thead><tr><th>Runner ID</th><th>Kind</th><th>OS / Arch</th><th>Accel (Rank)</th><th>Resources</th><th>Leases</th><th>Status</th><th>Labels</th></tr></thead><tbody>';");
    out.append("rs.forEach(r=>{h+='<tr><td><b>'+esc(r.id)+'</b></td><td class=\"mono\">'+esc(r.kind)+'</td><td class=\"mono\">'+esc(r.os)+'/'+esc(r.arch)+'</td><td><span class=\"chip\">'+esc(r.accel)+' ('+r.accelRank+')</span></td><td class=\"mono\">'+r.vcpus+'c / '+Math.round((r.ramMb||0)/1024)+'G</td><td class=\"mono\">'+r.activeLeases+'</td><td>'+chipForStatus(r.state)+'</td><td>'+String(r.labels||'').split(',').filter(Boolean).slice(0,5).map(l=>'<span class=\"chip mono\" style=\"margin-right:3px\">'+esc(l)+'</span>').join('')+'</td></tr>';});");
    out.append("h+='</tbody></table></div></div>';el.innerHTML=h;}\n");

    // Page 7: Virtual Machines
    out.append("function setVmView(v){S.vmView=v;document.querySelectorAll('#vm-view-seg .seg-btn').forEach((b,i)=>b.setAttribute('aria-pressed',String((i===0&&v==='cards')||(i===1&&v==='list'))));renderVms();}\n");
    out.append("function renderVms(){const el=document.getElementById('vms-body');if(!el)return;const vms=S.vms||[];");
    out.append("let h='<div class=\"banner '+(S.ejectSafe?'ok':'warn')+'\"><span><b>External NVMe Safety:</b> '+(S.ejectSafe?'All QEMU VMs & swtpm daemons are stopped — safe to eject external disk.':'One or more QEMU VMs are live — stop all VMs before ejecting external NVMe.')+'</span><span class=\"mono\">'+vms.length+' registered VMs</span></div>';");
    out.append("if(!vms.length){h+='<div class=\"card empty\">No QEMU VMs registered. Click <b>Import VM Root</b> or <b>Create VM</b>.</div>';el.innerHTML=h;return;}");
    out.append("if(S.vmView==='cards'){h+='<div class=\"vm-grid\">';vms.forEach(v=>{const live=v.state==='ready'||v.state==='busy'||v.state==='starting';");
    out.append("h+='<div class=\"vm-card\"><div style=\"display:flex;align-items:center;justify-content:space-between;gap:8px\"><div style=\"display:flex;align-items:center;gap:9px\"><div class=\"tcard-ic\">'+osSvg(v.os)+'</div><div><div style=\"font-weight:600;font-size:14px\">'+esc(v.name)+'</div><div style=\"font-size:11.5px;color:var(--muted)\">'+esc(v.role||v.os+' '+v.arch)+'</div></div></div>'+chipForStatus(v.state)+'</div>';");
    out.append("h+='<div class=\"vm-kv\"><div><div style=\"color:var(--muted)\">Arch / Accel</div><div class=\"mono\">'+esc(v.arch)+' · '+esc(v.accel).toUpperCase()+'</div></div><div><div style=\"color:var(--muted)\">Hardware</div><div class=\"mono\">'+v.vcpus+'c / '+Math.round(v.ramMb/1024)+'G'+(v.tpm?' · TPM2':'')+'</div></div><div><div style=\"color:var(--muted)\">SSH / PID</div><div class=\"mono\">:'+v.sshPort+' · '+(v.pid>0?v.pid:'-')+'</div></div></div>';");
    out.append("h+='<div class=\"vm-acts\">';");
    out.append("if(!live){h+='<button type=\"button\" data-kui-control=\"button\" class=\"kui-btn primary sm\" onclick=\"vmStart(\\''+esc(v.name)+'\\')\">Start</button>';}else{h+='<button type=\"button\" data-kui-control=\"button\" class=\"kui-btn danger sm\" onclick=\"confirmStopVm(\\''+esc(v.name)+'\\')\">Stop</button>';}");
    out.append("h+='<button type=\"button\" data-kui-control=\"button\" class=\"kui-btn sm\" onclick=\"openVmProbe(\\''+esc(v.name)+'\\')\">Probe & Console</button>';");
    out.append("h+='<button type=\"button\" data-kui-control=\"button\" class=\"kui-btn sm\" onclick=\"runVmSmoke(\\''+esc(v.name)+'\\')\">SSH Smoke</button>';");
    out.append("h+='<button type=\"button\" data-kui-control=\"button\" class=\"kui-btn sm\" onclick=\"openSnapModal(\\''+esc(v.name)+'\\')\">Snapshots</button>';");
    out.append("h+='<button type=\"button\" data-kui-control=\"button\" class=\"kui-btn sm\" onclick=\"openCloneVmModal(\\''+esc(v.name)+'\\')\">Clone CoW</button>';");
    out.append("h+='</div></div>';});h+='</div>';}else{");
    out.append("h+='<div class=\"card\"><div class=\"tbl-wrap\"><table class=\"kui-tbl\"><thead><tr><th>Name</th><th>OS / Arch</th><th>Accel</th><th>vCPU / RAM</th><th>SSH</th><th>PID</th><th>State</th><th>Actions</th></tr></thead><tbody>';");
    out.append("vms.forEach(v=>{const live=v.state==='ready'||v.state==='busy';h+='<tr><td><b>'+esc(v.name)+'</b></td><td class=\"mono\">'+esc(v.os)+'/'+esc(v.arch)+'</td><td class=\"mono\">'+esc(v.accel)+'</td><td class=\"mono\">'+v.vcpus+'c / '+Math.round(v.ramMb/1024)+'G</td><td class=\"mono\">:'+v.sshPort+'</td><td class=\"mono\">'+(v.pid||'-')+'</td><td>'+chipForStatus(v.state)+'</td><td><div style=\"display:flex;gap:4px\">'+(live?'<button type=\"button\" data-kui-control=\"button\" class=\"kui-btn danger sm\" onclick=\"confirmStopVm(\\''+esc(v.name)+'\\')\">Stop</button>':'<button type=\"button\" data-kui-control=\"button\" class=\"kui-btn primary sm\" onclick=\"vmStart(\\''+esc(v.name)+'\\')\">Start</button>')+'<button type=\"button\" data-kui-control=\"button\" class=\"kui-btn sm\" onclick=\"openVmProbe(\\''+esc(v.name)+'\\')\">Console</button><button type=\"button\" data-kui-control=\"button\" class=\"kui-btn sm\" onclick=\"openCloneVmModal(\\''+esc(v.name)+'\\')\">Clone</button></div></td></tr>';});h+='</tbody></table></div></div>';}");
    out.append("el.innerHTML=h;}\n");

    // Page 8: Environments
    out.append("function renderEnvs(){const el=document.getElementById('envs-body');if(!el)return;const ev=S.envs;if(!ev){el.innerHTML='<div class=\"card empty\">Probing host toolchains...</div>';return;}const sum=ev.summary||{};");
    out.append("let h='<div class=\"kpi-grid cols3\"><div class=\"kpi\"><div class=\"kpi-lbl\"><span>Healthy</span><span class=\"sdot ok\"></span></div><div class=\"kpi-val\">'+(sum.ok||0)+'</div></div><div class=\"kpi\"><div class=\"kpi-lbl\"><span>Version Drift</span><span class=\"sdot warn\"></span></div><div class=\"kpi-val\">'+(sum.drift||0)+'</div></div><div class=\"kpi\"><div class=\"kpi-lbl\"><span>Missing</span><span class=\"sdot err\"></span></div><div class=\"kpi-val\">'+(sum.missing||0)+'</div></div></div>';");
    out.append("h+='<div class=\"card\"><div class=\"tbl-wrap\"><table class=\"kui-tbl\"><thead><tr><th>Toolchain</th><th>Locked Requirement</th><th>Detected Version</th><th>Status</th></tr></thead><tbody>';");
    out.append("(ev.tools||[]).forEach(t=>{h+='<tr><td><b>'+esc(t.name)+'</b></td><td class=\"mono\">'+esc(t.locked)+'</td><td class=\"mono\" style=\"font-size:11.5px\">'+esc(t.detected)+'</td><td>'+chipForStatus(t.status)+'</td></tr>';});");
    out.append("h+='</tbody></table></div></div>';el.innerHTML=h;}\n");

    // Page 9: Artifacts
    out.append("function renderArtifacts(){const el=document.getElementById('arts-body');if(!el)return;const tf=(document.getElementById('art-target-filter')||{}).value||'';const rows=(S.artifacts||[]).filter(a=>!tf||a.targetId===tf);");
    out.append("if(!rows.length){el.innerHTML='<div class=\"card empty\">No build artifacts registered for this filter.</div>';return;}");
    out.append("let h='<div class=\"card\"><div class=\"tbl-wrap\"><table class=\"kui-tbl\"><thead><tr><th>Project / Ver</th><th>Target</th><th>Kind</th><th>Filename</th><th>Size</th><th>SHA-256</th><th>Sign</th></tr></thead><tbody>';");
    out.append("rows.forEach(a=>{h+='<tr><td><b>'+esc(a.project)+'</b> <span class=\"mono\" style=\"color:var(--muted)\">'+esc(a.version)+'</span></td><td class=\"mono\">'+esc(a.targetId)+'</td><td><span class=\"chip\">'+esc(a.kind)+'</span></td><td class=\"mono\">'+esc(a.name)+'</td><td class=\"mono\">'+fmtBytes(a.sizeBytes)+'</td><td><button type=\"button\" data-kui-control=\"button\" class=\"kui-btn ghost sm mono\" onclick=\"copyText(\\''+esc(a.sha256)+'\\',\\'SHA-256\\')\">'+esc(String(a.sha256||'').slice(0,16))+'...</button></td><td>'+chipForStatus(a.signStatus)+'</td></tr>';});");
    out.append("h+='</tbody></table></div></div>';el.innerHTML=h;}\n");

    // Page 10: Releases
    out.append("function renderReleases(){const el=document.getElementById('rel-body');if(!el)return;const rf=S.relForm,mat=S.releaseMat;");
    out.append("let h='<div class=\"card\"><div class=\"form-grid\"><div class=\"field\"><label>Project</label><input data-kui-control=\"field\" class=\"kui-input\" value=\"'+esc(rf.project)+'\" oninput=\"S.relForm.project=this.value\"></div><div class=\"field\"><label>Release Tag</label><input data-kui-control=\"field\" class=\"kui-input mono\" value=\"'+esc(rf.tag)+'\" oninput=\"S.relForm.tag=this.value\"></div><div class=\"field\"><label>Commit SHA</label><input data-kui-control=\"field\" class=\"kui-input mono\" value=\"'+esc(rf.commit)+'\" oninput=\"S.relForm.commit=this.value\"></div><div class=\"field\"><label>GitHub Repo (read-only probe)</label><input data-kui-control=\"field\" class=\"kui-input mono\" value=\"'+esc(rf.repo)+'\" oninput=\"S.relForm.repo=this.value\"></div></div></div>';");
    out.append("if(mat){h+='<div class=\"split2\"><div class=\"banner '+(mat.phase1Allowed?'ok':'warn')+'\"><span><b>Phase 1 (Binary Upload):</b> '+(mat.phase1Allowed?'READY':esc(mat.phase1Reason||'blocked'))+'</span></div><div class=\"banner '+(mat.phase2Allowed?'ok':'warn')+'\"><span><b>Phase 2 (Feed Manifests Barrier):</b> '+(mat.phase2Allowed?'UNLOCKED':esc(mat.phase2Reason||'blocked'))+'</span></div></div>';");
    out.append("h+='<div class=\"card\"><div class=\"card-h\"><span class=\"card-title\">6-Platform Release Completeness Matrix ('+esc(mat.project)+' '+esc(mat.tag)+')</span></div><div class=\"tbl-wrap\"><table class=\"kui-tbl\"><thead><tr><th>Platform Target</th><th>Installer</th><th>Archive</th><th>SHA256SUMS</th><th>Update Feed</th><th>Tests</th><th>Signed</th></tr></thead><tbody>';");
    out.append("const ck=b=>b?'<span style=\"color:var(--success);font-weight:700\">✓</span>':'<span style=\"color:var(--muted)\">—</span>';(mat.platforms||[]).forEach(p=>{h+='<tr><td class=\"mono\"><b>'+esc(p.target)+'</b></td><td>'+ck(p.installer)+'</td><td>'+ck(p.archive)+'</td><td>'+ck(p.checksums)+'</td><td>'+ck(p.feed)+'</td><td>'+ck(p.testsPassed)+'</td><td>'+ck(p.signed)+'</td></tr>';});h+='</tbody></table></div></div>';}");
    out.append("if(S.ghProbe&&S.ghProbe.release){const gr=S.ghProbe.release;h+='<div class=\"card\"><div class=\"card-h\"><span class=\"card-title\">Live GitHub Release Probe: '+esc(gr.tagName)+'</span><span class=\"chip ok\">'+((gr.assets||[]).length)+' published assets</span></div><div class=\"mono\" style=\"font-size:11.5px;color:var(--text-secondary)\">Published: '+esc(gr.publishedAt)+' · Draft: '+gr.isDraft+' · Prerelease: '+gr.isPrerelease+'</div></div>';}");
    out.append("h+='<div class=\"card\"><div class=\"card-h\"><span class=\"card-title\">Release Notes Draft (Markdown)</span></div><textarea data-kui-control=\"field\" class=\"kui-input\" rows=\"4\" placeholder=\"## Highlights...\" oninput=\"S.relForm.notes=this.value\">'+esc(rf.notes)+'</textarea></div>';");
    out.append("el.innerHTML=h;}\n");

    // Page 11: Cache
    out.append("function renderCache(){const el=document.getElementById('cache-body');if(!el)return;const c=S.cache;if(!c){el.innerHTML='<div class=\"card empty\">Loading cache pools...</div>';return;}");
    out.append("let h='<div class=\"banner\"><span>Measured Local Cache Footprint: <b class=\"mono\">'+(c.totalMb>=1024?(c.totalMb/1024).toFixed(2)+' GiB':c.totalMb+' MB')+'</b> '+(c.deep?'(Deep Scan)':'(Fast Mode — click Deep Scan for Rustup/Zig/Bun sizes)')+'</span></div>';");
    out.append("h+='<div class=\"card\"><div class=\"tbl-wrap\"><table class=\"kui-tbl\"><thead><tr><th>Cache Pool</th><th>Kind</th><th>Shared Across</th><th>Path</th><th>Status</th><th>Size</th></tr></thead><tbody>';");
    out.append("(c.pools||[]).forEach(p=>{h+='<tr><td><b>'+esc(p.name)+'</b></td><td><span class=\"chip\">'+esc(p.kind)+'</span></td><td>'+esc(p.sharedAcross)+'</td><td class=\"mono\" style=\"font-size:11.5px;color:var(--muted)\">'+esc(p.path)+'</td><td>'+(p.exists?'<span class=\"chip ok\">present</span>':'<span class=\"chip\">absent</span>')+'</td><td class=\"mono\">'+(p.measured?(p.sizeMb>=1024?(p.sizeMb/1024).toFixed(2)+' GiB':p.sizeMb+' MB'):(p.exists?'click Deep Scan':'0 MB'))+'</td></tr>';});");
    out.append("h+='</tbody></table></div></div>';el.innerHTML=h;}\n");

    // Page 12: Settings
    out.append("function renderSettings(){const el=document.getElementById('set-body');if(!el)return;const pol=(S.metrics&&S.metrics.policy)||{reserveHostRamMb:8192,maxGuestRamMb:12288,maxParallelVms:2,swapPauseMb:4096,minFreeDiskGb:25};");
    out.append("let h='<div class=\"split2\"><div class=\"card\"><div class=\"card-h\"><span class=\"card-title\">32 GiB Host Resource Budget Policy</span><span class=\"chip ok\">TLA+ & CBMC Verified</span></div><table class=\"kui-tbl\"><tbody>';");
    out.append("h+='<tr><td>Host OS RAM Reserve</td><td class=\"mono\">'+pol.reserveHostRamMb+' MiB</td></tr><tr><td>Max Concurrent Guest RAM</td><td class=\"mono\">'+pol.maxGuestRamMb+' MiB</td></tr><tr><td>Max Parallel QEMU VMs</td><td class=\"mono\">'+pol.maxParallelVms+'</td></tr><tr><td>Swap Admission Pause</td><td class=\"mono\">'+pol.swapPauseMb+' MiB</td></tr><tr><td>Min Free Disk Guard</td><td class=\"mono\">'+pol.minFreeDiskGb+' GiB</td></tr></tbody></table></div>';");
    out.append("h+='<div class=\"card\"><div class=\"card-h\"><span class=\"card-title\">Appearance & Keyboard Shortcuts</span></div><div style=\"display:flex;gap:8px;margin-bottom:12px\"><button type=\"button\" data-kui-control=\"button\" class=\"kui-btn\" onclick=\"toggleTheme()\">Toggle Light / Dark</button><button type=\"button\" data-kui-control=\"button\" class=\"kui-btn\" onclick=\"toggleLang()\">Switch EN / 中文</button><button type=\"button\" data-kui-control=\"button\" class=\"kui-btn\" onclick=\"openCmdk()\">Command Palette (⌘K)</button></div>';");
    out.append("h+='<table class=\"kui-tbl\"><tbody><tr><td>Quick Jump Command Palette</td><td class=\"mono\"><span class=\"kbd\">⌘K</span> / <span class=\"kbd\">Ctrl+K</span></td></tr><tr><td>Shortcuts Help</td><td class=\"mono\"><span class=\"kbd\">?</span></td></tr><tr><td>Close Active Modal</td><td class=\"mono\"><span class=\"kbd\">Esc</span></td></tr></tbody></table></div></div>';el.innerHTML=h;}\n");
}

fn append_bc_script_actions(out: u8[>..]&) {
    // Data Loaders & Live SSE Stream
    out.append("async function loadMetrics(){try{const m=await apiGet('/api/metrics/host');S.metrics=m;const pct=m.totalRamMb?Math.round(m.usedRamMb*100/m.totalRamMb):0;S.ramHist.push({ram:pct,swap:m.swapUsedMb});if(S.ramHist.length>40)S.ramHist.shift();const cd=document.getElementById('conn-dot');if(cd)cd.className='conn-dot';updateChrome();if(S.page==='dashboard'||S.page==='settings')renderCurrentPage();}catch(e){const cd=document.getElementById('conn-dot');if(cd)cd.className='conn-dot offline';}}\n");
    out.append("async function loadOverview(){try{S.overview=await apiGet('/api/build/overview');if(!S.activeRunId&&S.overview.runs&&S.overview.runs.length)S.activeRunId=S.overview.runs[0].id;updateChrome();if(S.page==='dashboard'||S.page==='builds')renderCurrentPage();}catch(e){}}\n");
    out.append("async function loadProjects(){try{const r=await apiGet('/api/projects');S.projects=r.projects||[];const wfSel=document.getElementById('wf-proj-filter');if(wfSel){const cur=wfSel.value;wfSel.innerHTML='<option value=\"\">All Projects</option>'+S.projects.map(p=>'<option value=\"'+esc(p.name)+'\">'+esc(p.name)+'</option>').join('');wfSel.value=cur;}updateChrome();if(S.page==='projects'||S.page==='builds')renderCurrentPage();}catch(e){}}\n");
    out.append("async function discoverProjects(){try{const r=await apiPost('/api/projects/discover',{});S.projects=r.projects||[];toast('Discovered '+S.projects.length+' projects');renderProjects();updateChrome();}catch(e){toast(e.message,true);}}\n");
    out.append("async function inspectProjectConfig(name){try{const c=await apiGet('/api/projects/config?project='+encodeURIComponent(name));let b='<div class=\"mono\" style=\"font-size:11.5px;color:var(--muted)\">Path: '+esc(c.path||'not found')+'</div><pre class=\"code-box\">'+esc(JSON.stringify(c,null,2))+'</pre>';openModal(name+' · .kact/build.kcl',b,'','wide');}catch(e){toast(e.message,true);}}\n");
    out.append("async function loadWorkflows(){try{const pj=(document.getElementById('wf-proj-filter')||{}).value||'';const r=await apiGet('/api/workflows'+(pj?'?project='+encodeURIComponent(pj):''));S.workflows=r.workflows||[];renderWorkflows();}catch(e){toast(e.message,true);}}\n");
    out.append("async function viewWorkflowYaml(pj,fl){try{const r=await apiGet('/api/workflows/yaml?project='+encodeURIComponent(pj)+'&file='+encodeURIComponent(fl));const body='<div style=\"display:flex;justify-content:space-between;align-items:center\"><span class=\"mono\" style=\"font-size:11.5px;color:var(--muted)\">'+esc(r.path)+'</span><button type=\"button\" data-kui-control=\"button\" class=\"kui-btn sm\" onclick=\"copyText(window._lastYaml,\\'YAML\\')\">Copy YAML</button></div><pre class=\"code-box\">'+hlYaml(r.yaml||'')+'</pre>';window._lastYaml=r.yaml||'';openModal(pj+' / '+fl,body,'','wide');}catch(e){toast(e.message,true);}}\n");
    out.append("async function loadRunners(){try{const r=await apiGet('/api/runners');S.runners=r.runners||[];renderRunners();}catch(e){toast(e.message,true);}}\n");
    out.append("async function loadVms(){try{const r=await apiGet('/api/vms');S.vms=r.vms||[];S.ejectSafe=r.ejectSafe!==false;updateChrome();if(S.page==='vms'||S.page==='dashboard'||S.page==='builds')renderCurrentPage();}catch(e){}}\n");
    out.append("async function loadEnvs(showToast){try{S.envs=await apiGet('/api/envs');renderEnvs();if(showToast)toast('Host toolchains probed');}catch(e){toast(e.message,true);}}\n");
    out.append("async function loadArtifacts(){try{const r=await apiGet('/api/artifacts');S.artifacts=r.artifacts||[];renderArtifacts();}catch(e){toast(e.message,true);}}\n");
    out.append("async function loadCache(deep){setProg(true);try{S.cache=await apiGet('/api/cache'+(deep?'?deep=1':''));renderCache();if(deep)toast('Deep cache scan complete');}catch(e){toast(e.message,true);}finally{setProg(false);}}\n");
    out.append("async function refreshAll(manual){await Promise.all([loadMetrics(),loadOverview(),loadVms(),loadProjects()]);if(manual)toast('Refreshed');}\n");

    // Build Actions
    out.append("function toggleTarget(id){if(S.selectedTargets.has(id))S.selectedTargets.delete(id);else S.selectedTargets.add(id);renderBuilds();}\n");
    out.append("function selectAllTargets(on){S.selectedTargets=new Set(on?TARGETS.map(t=>t.id):[]);renderBuilds();}\n");
    out.append("function selectPreset(os){S.selectedTargets=new Set(TARGETS.filter(t=>t.os===os).map(t=>t.id));renderBuilds();}\n");
    out.append("async function startBuild(){if(!S.selectedTargets.size){toast('Select at least 1 target architecture',true);return;}const f=S.buildForm;try{const r=await apiPost('/api/build/start',{project:f.project,version:f.version,gitRef:f.gitRef,mode:f.mode,targets:Array.from(S.selectedTargets).join(','),concurrency:f.concurrency,runTests:f.runTests,codeSign:f.codeSign,autoRelease:f.autoRelease,dryRun:f.dryRun});toast('Started build run #'+r.id);await loadOverview();openRun(r.id);}catch(e){toast(e.message,true);}}\n");
    out.append("function stopSse(){if(S.sse){try{S.sse.close();}catch(_){}S.sse=null;}const sc=document.getElementById('sse-chip');if(sc){sc.className='chip';sc.textContent='IDLE';}}\n");
    out.append("async function openRun(id){if(!id)return;stopSse();S.activeRunId=id;S.runLogs=[];S.lastSeq=0;S.logJob='';nav('detail');try{const d=await apiGet('/api/build/run?id='+id+'&after=0');S.runDetail=d;S.runLogs=d.logs||[];if(S.runLogs.length)S.lastSeq=S.runLogs[S.runLogs.length-1].seq;renderDetail();if(d.run&&(d.run.status==='running'||d.run.status==='queued'))startSse(id);}catch(e){toast(e.message,true);}}\n");
    out.append("function startSse(id){if(typeof EventSource==='undefined')return;const sc=document.getElementById('sse-chip');if(sc){sc.className='chip live';sc.textContent='SSE LIVE';}const es=new EventSource('/api/build/stream?id='+id+'&after='+S.lastSeq);S.sse=es;es.addEventListener('snapshot',ev=>{try{const d=JSON.parse(ev.data);S.runDetail=d;(d.logs||[]).forEach(l=>{if(l.seq>S.lastSeq){S.runLogs.push(l);S.lastSeq=l.seq;}});renderDetail();}catch(_){}});es.addEventListener('done',()=>{stopSse();loadOverview();});es.onerror=()=>{stopSse();};}\n");
    out.append("async function retryRun(dry){if(!S.activeRunId)return;try{await apiPost('/api/build/retry',{id:S.activeRunId,dryRun:!!dry});toast('Resuming run #'+S.activeRunId);openRun(S.activeRunId);}catch(e){toast(e.message,true);}}\n");
    out.append("function confirmCancelRun(){if(!S.activeRunId)return;openConfirm('Cancel Build Run #'+S.activeRunId,'Running child steps will be terminated and VM leases released.','Cancel Run',async()=>{try{await apiPost('/api/build/cancel',{id:S.activeRunId});toast('Cancel requested');openRun(S.activeRunId);}catch(e){toast(e.message,true);}});}\n");

    // VM Modals & Actions (Zero prompt()/confirm())
    out.append("async function vmStart(name){try{await apiPost('/api/vms/start',{name});toast('Started VM '+name);await loadVms();}catch(e){toast(e.message,true);}}\n");
    out.append("function confirmStopVm(name){openConfirm('Stop VM '+name,'Sends graceful ACPI powerdown via QMP and updates VM lease state.','Stop VM',async()=>{try{await apiPost('/api/vms/stop',{name,force:false});toast('Stopped VM '+name);await loadVms();}catch(e){toast(e.message,true);}});}\n");
    out.append("function confirmStopAllVms(){openConfirm('Stop All QEMU VMs','Gracefully shuts down all running QEMU VMs and swtpm daemons so external NVMe storage can be safely ejected.','Stop All VMs',async()=>{try{await apiPost('/api/vms/stop-all',{force:false});toast('All VMs stopped');await loadVms();}catch(e){toast(e.message,true);}});}\n");
    out.append("async function reapIdleVms(){try{const r=await apiPost('/api/vms/reap-idle',{});toast('Reaped '+(r.reaped||0)+' idle VM(s)');await loadVms();}catch(e){toast(e.message,true);}}\n");
    out.append("async function openVmProbe(name){try{const [p,c]=await Promise.all([apiGet('/api/vms/probe?name='+encodeURIComponent(name)),apiGet('/api/vms/console?name='+encodeURIComponent(name))]);const body='<div class=\"vm-kv\"><div><div style=\"color:var(--muted)\">State / PID</div><div class=\"mono\">'+esc(p.state)+' · '+(p.pid||'-')+'</div></div><div><div style=\"color:var(--muted)\">SSH TCP</div><div class=\"mono\">'+(p.sshTcpReachable?'reachable :'+p.sshPort:'offline')+'</div></div><div><div style=\"color:var(--muted)\">QMP</div><div class=\"mono\">'+esc(p.qmpStatus||'offline')+'</div></div></div><div style=\"display:flex;align-items:center;justify-content:space-between;gap:8px\"><code class=\"mono\" style=\"font-size:12px\">'+esc(c.sshHint||'')+'</code><button type=\"button\" data-kui-control=\"button\" class=\"kui-btn sm\" onclick=\"copyText(\\''+esc(c.sshHint||'')+'\\',\\'SSH Command\\')\">Copy SSH</button></div><pre class=\"code-box\">'+esc(c.consoleTail||'(no console.log output yet)')+'</pre>';openModal('VM Probe & Console · '+name,body,'','wide');}catch(e){toast(e.message,true);}}\n");
    out.append("async function runVmSmoke(name){toast('Running read-only SSH smoke on '+name+'...');try{const r=await apiPost('/api/vms/exec-smoke',{name});const body='<div class=\"banner '+(r.exitCode===0?'ok':'err')+'\"><span>Exit Code: '+r.exitCode+' · Duration: '+fmtDur(r.durationMs)+'</span></div><pre class=\"code-box\">'+esc(r.output||r.error||'')+'</pre>';openModal('SSH Read-Only Smoke · '+name,body,'','wide');}catch(e){toast(e.message,true);}}\n");
    out.append("function openImportVmModal(){const b='<div class=\"field\"><label>VM Root Directory (contains krun-arm64, krun-amd64, win-ARM64, win-x64)</label><input data-kui-control=\"field\" class=\"kui-input mono\" id=\"imp-vm-root\" value=\"/Volumes/GXF-Q-8T/kact-vms\"></div><p style=\"margin:0;font-size:12px;color:var(--muted)\">Zero-destructive import: detects live QEMU/swtpm PIDs and never overwrites existing qcow2 disks.</p>';const f='<button type=\"button\" data-kui-control=\"button\" class=\"kui-btn\" onclick=\"closeModal()\">Cancel</button><button type=\"button\" data-kui-control=\"button\" class=\"kui-btn primary\" onclick=\"submitImportVm()\">Import VMs</button>';openModal('Import Existing VM Root',b,f);}\n");
    out.append("async function submitImportVm(){const vr=(document.getElementById('imp-vm-root')||{}).value||'';try{const r=await apiPost('/api/vms/import-root',{vmRoot:vr});closeModal();toast('Imported '+(r.imported||0)+' VM(s)');await loadVms();}catch(e){toast(e.message,true);}}\n");
    out.append("function openSnapModal(name){const b='<div class=\"field\"><label>Snapshot Name</label><input data-kui-control=\"field\" class=\"kui-input mono\" id=\"snap-name\" value=\"clean-base\"></div><p style=\"margin:0;font-size:12px;color:var(--muted)\">Snapshots require the VM to be stopped (enforced by vm_fsm_ctx).</p>';const f='<button type=\"button\" data-kui-control=\"button\" class=\"kui-btn\" onclick=\"closeModal()\">Cancel</button><button type=\"button\" data-kui-control=\"button\" class=\"kui-btn\" onclick=\"submitSnap(\\''+esc(name)+'\\',true)\">Restore</button><button type=\"button\" data-kui-control=\"button\" class=\"kui-btn primary\" onclick=\"submitSnap(\\''+esc(name)+'\\',false)\">Create Snapshot</button>';openModal('Snapshots · '+name,b,f);}\n");
    out.append("async function submitSnap(name,restore){const sn=(document.getElementById('snap-name')||{}).value||'';try{await apiPost(restore?'/api/vms/restore':'/api/vms/snapshot',{name,snapshot:sn});closeModal();toast((restore?'Restored ':'Created ')+'snapshot '+sn);}catch(e){toast(e.message,true);}}\n");
    out.append("function openCloneVmModal(src){const b='<div class=\"form-grid\" style=\"grid-template-columns:1fr 1fr\"><div class=\"field\"><label>Source VM</label><input data-kui-control=\"field\" class=\"kui-input mono\" value=\"'+esc(src)+'\" disabled></div><div class=\"field\"><label>New Clone Name</label><input data-kui-control=\"field\" class=\"kui-input mono\" id=\"cl-name\" value=\"'+esc(src)+'-clone\"></div><div class=\"field\"><label>SSH Port (unique)</label><input data-kui-control=\"field\" type=\"number\" class=\"kui-input mono\" id=\"cl-port\" value=\"22699\"></div><div class=\"field\"><label>Target VM Directory (optional)</label><input data-kui-control=\"field\" class=\"kui-input mono\" id=\"cl-dir\" placeholder=\"sibling dir\"></div></div><p style=\"margin:0;font-size:12px;color:var(--muted)\">Creates a qcow2 Copy-on-Write backing overlay; source VM must be stopped.</p>';const f='<button type=\"button\" data-kui-control=\"button\" class=\"kui-btn\" onclick=\"closeModal()\">Cancel</button><button type=\"button\" data-kui-control=\"button\" class=\"kui-btn primary\" onclick=\"submitCloneVm(\\''+esc(src)+'\\')\">Create CoW Clone</button>';openModal('Clone VM (CoW) · '+src,b,f);}\n");
    out.append("async function submitCloneVm(source){const name=(document.getElementById('cl-name')||{}).value||'';const sshPort=Number((document.getElementById('cl-port')||{}).value||22699);const vmDir=(document.getElementById('cl-dir')||{}).value||'';try{await apiPost('/api/vms/clone',{source,name,sshPort,vmDir});closeModal();toast('Cloned '+source+' -> '+name);await loadVms();}catch(e){toast(e.message,true);}}\n");
    out.append("function openVmWizard(){const b='<div class=\"wiz-steps\"><span class=\"wiz-step on\">1. OS & Arch</span><span class=\"wiz-step on\">2. Hardware & Accel</span><span class=\"wiz-step on\">3. Network & CoW Disk</span></div><div class=\"form-grid\" style=\"grid-template-columns:1fr 1fr\">'");
    out.append("+'<div class=\"field\"><label>VM Name</label><input data-kui-control=\"field\" class=\"kui-input mono\" id=\"wz-name\" placeholder=\"linux-arm64-ci\"></div>'");
    out.append("+'<div class=\"field\"><label>Operating System</label><select class=\"kui-input\" id=\"wz-os\"><option value=\"linux\">Linux</option><option value=\"windows\">Windows 11</option></select></div>'");
    out.append("+'<div class=\"field\"><label>CPU Architecture</label><select class=\"kui-input\" id=\"wz-arch\"><option value=\"arm64\">ARM64 (aarch64)</option><option value=\"x64\">x64 (x86_64)</option></select></div>'");
    out.append("+'<div class=\"field\"><label>Acceleration Mode</label><select class=\"kui-input\" id=\"wz-accel\"><option value=\"hvf\">HVF Hardware (ARM64 Linux)</option><option value=\"tcg\">TCG Software (x64 / Windows)</option></select></div>'");
    out.append("+'<div class=\"field\"><label>vCPUs</label><input data-kui-control=\"field\" type=\"number\" class=\"kui-input mono\" id=\"wz-vcpus\" value=\"4\"></div>'");
    out.append("+'<div class=\"field\"><label>RAM (MiB)</label><input data-kui-control=\"field\" type=\"number\" class=\"kui-input mono\" id=\"wz-ram\" value=\"6144\"></div>'");
    out.append("+'<div class=\"field\"><label>Disk Size (GiB)</label><input data-kui-control=\"field\" type=\"number\" class=\"kui-input mono\" id=\"wz-disk\" value=\"40\"></div>'");
    out.append("+'<div class=\"field\"><label>SSH Host Port</label><input data-kui-control=\"field\" type=\"number\" class=\"kui-input mono\" id=\"wz-port\" value=\"22664\"></div>'");
    out.append("+'<div class=\"field\"><label>VM Directory</label><input data-kui-control=\"field\" class=\"kui-input mono\" id=\"wz-dir\" placeholder=\"/Volumes/GXF-Q-8T/kact-vms/my-vm\"></div>'");
    out.append("+'<div class=\"field\"><label>Base Template qcow2 (CoW optional)</label><input data-kui-control=\"field\" class=\"kui-input mono\" id=\"wz-base\" placeholder=\"blank for fresh qcow2\"></div>'");
    out.append("+'</div><label class=\"sw-label\"><input type=\"checkbox\" id=\"wz-tpm\"><span>Enable swtpm TPM 2.0 (required for Windows 11)</span></label>';");
    out.append("const f='<button type=\"button\" data-kui-control=\"button\" class=\"kui-btn\" onclick=\"closeModal()\">Cancel</button><button type=\"button\" data-kui-control=\"button\" class=\"kui-btn primary\" onclick=\"submitVmWizard()\">Provision VM & qcow2</button>';openModal('Create QEMU Virtual Machine',b,f,'wide');}\n");
    out.append("async function submitVmWizard(){const payload={name:document.getElementById('wz-name').value.trim(),os:document.getElementById('wz-os').value,arch:document.getElementById('wz-arch').value,accel:document.getElementById('wz-accel').value,vcpus:Number(document.getElementById('wz-vcpus').value||4),ramMb:Number(document.getElementById('wz-ram').value||6144),diskGb:Number(document.getElementById('wz-disk').value||40),sshPort:Number(document.getElementById('wz-port').value||22664),vmDir:document.getElementById('wz-dir').value.trim(),baseTemplate:document.getElementById('wz-base').value.trim(),tpm:document.getElementById('wz-tpm').checked,role:'User provisioned QEMU builder'};try{await apiPost('/api/vms/create',payload);closeModal();toast('Created VM '+payload.name);await loadVms();}catch(e){toast(e.message,true);}}\n");

    // Release Actions
    out.append("async function verifyRelease(){const rf=S.relForm;try{S.releaseMat=await apiGet('/api/releases/verify?project='+encodeURIComponent(rf.project)+'&tag='+encodeURIComponent(rf.tag)+'&commit='+encodeURIComponent(rf.commit));renderReleases();}catch(e){toast(e.message,true);}}\n");
    out.append("async function probeGithubRelease(){const rf=S.relForm;setProg(true);try{S.ghProbe=await apiGet('/api/releases/probe-gh?repo='+encodeURIComponent(rf.repo)+'&tag='+encodeURIComponent(rf.tag));toast('Probed '+rf.repo+' '+rf.tag);renderReleases();}catch(e){toast(e.message,true);}finally{setProg(false);}}\n");
    out.append("function openStageReleaseModal(){const rf=S.relForm;const b='<div class=\"field\"><label>Local Staging Output Directory</label><input data-kui-control=\"field\" class=\"kui-input mono\" id=\"stg-dir\" value=\"/tmp/kact-release-stage\"></div><p style=\"margin:0;font-size:12px;color:var(--muted)\">Generates SHA256SUMS-*.txt and update feed *.json locally for '+esc(rf.project)+' '+esc(rf.tag)+'. Never uploads to GitHub automatically.</p>';const f='<button type=\"button\" data-kui-control=\"button\" class=\"kui-btn\" onclick=\"closeModal()\">Cancel</button><button type=\"button\" data-kui-control=\"button\" class=\"kui-btn primary\" onclick=\"submitStageRelease()\">Stage Locally</button>';openModal('Stage Checksums & Update Feeds',b,f);}\n");
    out.append("async function submitStageRelease(){const rf=S.relForm,sd=(document.getElementById('stg-dir')||{}).value||'';try{const r=await apiPost('/api/releases/stage-checksums',{project:rf.project,tag:rf.tag,commit:rf.commit,stageDir:sd});closeModal();if(r.matrix)S.releaseMat=r.matrix;toast('Staged '+(r.stagedTargets||0)+' target(s)');renderReleases();}catch(e){toast(e.message,true);}}\n");

    // Command Palette (Cmd+K) & Keyboard Shortcuts
    out.append("function openCmdk(){document.getElementById('cmdk-modal').classList.add('open');const inp=document.getElementById('cmdk-in');if(inp){inp.value='';inp.focus();}renderCmdkList();}\n");
    out.append("function closeCmdk(){document.getElementById('cmdk-modal').classList.remove('open');}\n");
    out.append("function renderCmdkList(){const q=((document.getElementById('cmdk-in')||{}).value||'').trim().toLowerCase();const items=[{lbl:'Dashboard',hint:'Page',fn:()=>nav('dashboard')},{lbl:'Projects',hint:'Page',fn:()=>nav('projects')},{lbl:'Workflows',hint:'Page',fn:()=>nav('workflows')},{lbl:'Cross-Platform Build Center',hint:'Page',fn:()=>nav('builds')},{lbl:'Build Task Detail & DAG',hint:'Page',fn:()=>nav('detail')},{lbl:'Build Runners',hint:'Page',fn:()=>nav('runners')},{lbl:'QEMU Virtual Machines',hint:'Page',fn:()=>nav('vms')},{lbl:'Build Environments',hint:'Page',fn:()=>nav('envs')},{lbl:'Build Artifacts',hint:'Page',fn:()=>nav('artifacts')},{lbl:'Release Management',hint:'Page',fn:()=>nav('releases')},{lbl:'Build Cache Pools',hint:'Page',fn:()=>nav('cache')},{lbl:'Settings',hint:'Page',fn:()=>nav('settings')},{lbl:'Create QEMU VM Wizard',hint:'Action',fn:()=>{nav('vms');openVmWizard();}},{lbl:'Toggle Light / Dark Theme',hint:'Action',fn:()=>toggleTheme()},{lbl:'Toggle EN / 中文 Language',hint:'Action',fn:()=>toggleLang()}];");
    out.append("(S.vms||[]).forEach(v=>items.push({lbl:'VM: '+v.name+' ('+v.state+')',hint:'QEMU',fn:()=>{nav('vms');openVmProbe(v.name);}}));");
    out.append("const fil=items.filter(x=>!q||x.lbl.toLowerCase().includes(q)||x.hint.toLowerCase().includes(q));window._cmdkItems=fil;const list=document.getElementById('cmdk-list');if(list)list.innerHTML=fil.map((it,i)=>'<button type=\"button\" class=\"cmdk-item\" onclick=\"closeCmdk();window._cmdkItems['+i+'].fn()\"><span>'+esc(it.lbl)+'</span><span class=\"cmdk-hint\">'+esc(it.hint)+'</span></button>').join('');}\n");
    out.append("function openKeysModal(){openModal('Keyboard Shortcuts','<table class=\"kui-tbl\"><tbody><tr><td>Open Quick Jump Palette</td><td class=\"mono\"><span class=\"kbd\">⌘K</span> / <span class=\"kbd\">Ctrl+K</span></td></tr><tr><td>Close Dialog</td><td class=\"mono\"><span class=\"kbd\">Esc</span></td></tr><tr><td>Refresh Metrics & Runs</td><td class=\"mono\"><span class=\"kbd\">R</span></td></tr></tbody></table>','','sm');}\n");

    out.append("document.addEventListener('keydown',e=>{if((e.metaKey||e.ctrlKey)&&e.key.toLowerCase()==='k'){e.preventDefault();openCmdk();}else if(e.key==='Escape'){closeCmdk();closeModal();closeConfirm();}else if(e.key==='?'&&!/INPUT|TEXTAREA|SELECT/.test((document.activeElement||{}).tagName||'')){e.preventDefault();openKeysModal();}});\n");
    out.append("applyTheme();applyI18n();renderBuilds();refreshAll(false);setInterval(()=>{loadMetrics();if(S.page==='dashboard'||S.page==='vms')loadVms();},5000);\n");
    out.append("</script></body></html>");
}

fn render_html(out: u8[>..]&) {
    out.clear();
    out.append("<!doctype html><html lang=\"en\" data-theme=\"light\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><title>KAct · Local Cross-Platform Build Console</title>");
    append_bc_styles(out);
    append_bc_markup(out);
    append_bc_modals(out);
    append_bc_script_core(out);
    append_bc_script_views(out);
    append_bc_script_actions(out);
}
