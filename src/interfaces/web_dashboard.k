// Interfaces Layer: Embedded Single-File KUI Web Dashboard (http://127.0.0.1:10350/)
// Follows KUI Design Spec (pure B&W chrome, Light/Dark theme toggle, EN/ZH i18n, Lucide icons,
// 8px surface radius, capsule switches, sliding-pill segmented controls, zero-jank diff rendering).
// Zero Node/npm/React runtime dependency; talks to Control API via /api/v1alpha1/view & /api/control/*.

namespace web_dashboard;

import std;
import .web_dashboard_k3s;
import .web_dashboard_ci;

fn append_kui_styles(out: u8[>..]&) {
    out.append("<style>");
    out.append(":root,html[data-theme=\"light\"]{");
    out.append("--ink:#000000;--on-ink:#ffffff;--bg:#ffffff;--surface:#ffffff;--surface-muted:#f5f5f5;");
    out.append("--text-secondary:#525252;--muted:#737373;--hairline:#f0f0f0;--border:#e5e5e5;--border-strong:#a3a3a3;");
    out.append("--accent:#000000;--accent-ink:#ffffff;--accent-subtle:#f2f2f2;");
    out.append("--success:#16a34a;--success-subtle:color-mix(in srgb,#16a34a 11%,transparent);");
    out.append("--warning:#d97706;--warning-subtle:color-mix(in srgb,#d97706 12%,transparent);");
    out.append("--danger:#b42318;--danger-subtle:color-mix(in srgb,#b42318 10%,transparent);");
    out.append("--info:#245bc4;--info-subtle:color-mix(in srgb,#245bc4 10%,transparent);");
    out.append("--brand:#171717;--on-brand:#ffffff;--focus:var(--accent);");
    out.append("--log-bg:#fafafa;--log-ink:#171717;--log-ts:#737373;");
    out.append("--radius:8px;--radius-full:9999px;");
    out.append("--m-instant:80ms;--m-snappy:120ms;--m-smooth:220ms;--m-morph:280ms;--ease:cubic-bezier(.16,1,.3,1);");
    out.append("--font:\"Geist Variable\",-apple-system,BlinkMacSystemFont,\"PingFang SC\",\"Noto Sans SC\",\"Segoe UI\",sans-serif;");
    out.append("--mono:\"Fira Code Variable\",ui-monospace,SFMono-Regular,Menlo,Consolas,monospace;");
    out.append("color-scheme:light}");

    out.append("html[data-theme=\"dark\"]{");
    out.append("--ink:#ffffff;--on-ink:#000000;--bg:#000000;--surface:#000000;--surface-muted:#1a1a1a;");
    out.append("--text-secondary:#a3a3a3;--muted:#8a8a8a;--hairline:#1a1a1a;--border:#2a2a2a;--border-strong:#525252;");
    out.append("--accent:#ffffff;--accent-ink:#000000;--accent-subtle:#1f1f1f;");
    out.append("--success:#4ade80;--success-subtle:color-mix(in srgb,#4ade80 14%,transparent);");
    out.append("--warning:#fbbf24;--warning-subtle:color-mix(in srgb,#fbbf24 14%,transparent);");
    out.append("--danger:#f97066;--danger-subtle:color-mix(in srgb,#f97066 14%,transparent);");
    out.append("--info:#8bb4ff;--info-subtle:color-mix(in srgb,#8bb4ff 14%,transparent);");
    out.append("--brand:#e8e8e8;--on-brand:#000000;--focus:var(--accent);");
    out.append("--log-bg:#080808;--log-ink:#e5e5e5;--log-ts:#737373;");
    out.append("color-scheme:dark}");

    out.append("@media(prefers-reduced-motion:reduce){:root{--m-instant:0ms;--m-snappy:0ms;--m-smooth:0ms;--m-morph:0ms}}");
    out.append("*,*::before,*::after{box-sizing:border-box}");
    out.append("html,body{margin:0;height:100%;overflow:hidden}");
    out.append("body{background:var(--bg);color:var(--ink);font:400 14px/1.45 var(--font);letter-spacing:-0.011em;-webkit-font-smoothing:antialiased;text-rendering:optimizeLegibility;display:flex;flex-direction:column;transition:background-color 180ms var(--ease),color 180ms var(--ease)}");

    out.append("[data-kui-control]{font:inherit;color:inherit;cursor:pointer;touch-action:manipulation;outline:none}");
    out.append("[data-kui-control]:focus-visible{outline:2px solid var(--focus);outline-offset:2px}");
    out.append("[data-kui-control]:disabled{opacity:.52;cursor:default;pointer-events:none}");
    out.append(".ic{width:14px;height:14px;flex-shrink:0;display:block;pointer-events:none}");
    out.append(".ic.xs{width:12px;height:12px}");

    // KUI Buttons
    out.append(".kui-btn{display:inline-flex;align-items:center;justify-content:center;gap:6px;height:32px;padding:0 12px;border-radius:var(--radius);border:1px solid var(--border);background:var(--surface);color:var(--ink);font-size:13px;font-weight:500;line-height:1;white-space:nowrap;transition:background-color var(--m-snappy) var(--ease),border-color var(--m-snappy) var(--ease),color var(--m-snappy) var(--ease),transform var(--m-snappy) var(--ease)}");
    out.append(".kui-btn:hover{background:var(--surface-muted);border-color:var(--border-strong)}");
    out.append(".kui-btn:active{transform:scale(.98)}");
    out.append(".kui-btn.sm{height:28px;padding:0 10px;font-size:12px;gap:5px}");
    out.append(".kui-btn.icon{width:32px;padding:0}");
    out.append(".kui-btn.primary{background:var(--accent);color:var(--accent-ink);border-color:var(--accent)}");
    out.append(".kui-btn.primary:hover{opacity:.88;background:var(--accent);border-color:var(--accent)}");
    out.append(".kui-btn.ghost{background:transparent;border-color:transparent;color:var(--text-secondary)}");
    out.append(".kui-btn.ghost:hover{background:var(--surface-muted);color:var(--ink);border-color:transparent}");
    out.append(".kui-btn.danger{background:var(--surface);color:var(--danger);border-color:var(--border)}");
    out.append(".kui-btn.danger:hover{background:var(--danger-subtle);border-color:var(--danger)}");
    out.append(".kui-btn.danger-solid{background:var(--danger);color:#ffffff;border-color:var(--danger)}");
    out.append(".kui-btn.danger-solid:hover{opacity:.9}");

    // Top Chrome Bar
    out.append(".topbar{height:56px;flex:0 0 56px;padding:0 16px;display:flex;align-items:center;justify-content:space-between;gap:12px;background:var(--surface);border-bottom:1px solid var(--border);z-index:20}");
    out.append(".tb-left,.tb-right{display:flex;align-items:center;gap:8px;min-width:0}");
    out.append(".lockup{display:inline-flex;align-items:center;gap:8px;user-select:none;flex-shrink:0}");
    out.append(".kense-mark{width:22px;height:22px;display:block;flex-shrink:0}");
    out.append(".kense-mark .km-ink{fill:var(--brand)}");
    out.append(".lockup-sep{color:var(--border-strong);font-size:14px}");
    out.append(".lockup-name{font-size:15px;font-weight:500;letter-spacing:-0.025em;color:var(--ink)}");
    out.append(".ws-pill{display:inline-flex;align-items:center;gap:6px;height:26px;padding:0 10px;border-radius:var(--radius-full);background:var(--surface-muted);border:1px solid var(--border);font-size:12px;color:var(--text-secondary);max-width:260px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}");
    out.append(".ws-pill b{font-weight:500;color:var(--ink)}");
    out.append(".ready-meter{display:inline-flex;align-items:center;gap:8px;height:26px;padding:0 10px;border-radius:var(--radius-full);border:1px solid var(--border);background:var(--surface);font-size:12px;font-weight:500;color:var(--ink)}");
    out.append(".meter-track{width:44px;height:4px;border-radius:var(--radius-full);background:var(--surface-muted);overflow:hidden}");
    out.append(".meter-fill{height:100%;width:0;border-radius:var(--radius-full);background:var(--success);transition:width var(--m-morph) var(--ease)}");
    out.append(".conn-dot{width:7px;height:7px;border-radius:var(--radius-full);background:var(--success);flex-shrink:0}");
    out.append(".conn-dot.offline{background:var(--danger)}");
    out.append(".gen-tag{font-family:var(--mono);font-size:11px;color:var(--muted)}");

    // Workspace + Left ActivityBar Layout
    out.append(".workspace{flex:1;display:flex;min-height:0;overflow:visible}");
    out.append(".actbar{width:52px;flex:0 0 52px;display:flex;flex-direction:column;align-items:center;padding:10px 0;gap:6px;border-right:1px solid var(--border);background:var(--surface);position:relative;z-index:30;overflow:visible}");
    out.append(".act-btn{position:relative;width:36px;height:36px;padding:0;border-radius:var(--radius);border:1px solid transparent;background:transparent;color:var(--text-secondary);display:inline-flex;align-items:center;justify-content:center;transition:background-color var(--m-snappy) var(--ease),color var(--m-snappy) var(--ease),border-color var(--m-snappy) var(--ease),transform var(--m-snappy) var(--ease)}");
    out.append(".act-btn:hover{background:var(--surface-muted);color:var(--ink)}");
    out.append(".act-btn:active{transform:scale(.96)}");
    out.append(".act-btn[aria-pressed=\"true\"]{background:var(--accent);color:var(--accent-ink);border-color:var(--accent)}");
    out.append(".act-btn svg{width:18px;height:18px;display:block;pointer-events:none}");
    out.append(".act-btn::after{content:attr(data-tip);position:absolute;left:calc(100% + 10px);top:50%;transform:translateY(-50%) translateX(-4px);opacity:0;pointer-events:none;background:var(--brand);color:var(--on-brand);padding:5px 9px;border-radius:6px;font:500 12px/1 var(--font);white-space:nowrap;box-shadow:0 4px 12px rgba(0,0,0,.16);z-index:80;transition:opacity var(--m-snappy) var(--ease),transform var(--m-snappy) var(--ease)}");
    out.append(".act-btn:hover::after,.act-btn:focus-visible::after{opacity:1;transform:translateY(-50%) translateX(0)}");
    out.append(".stage{flex:1;display:flex;min-width:0;min-height:0;overflow:hidden}");
    out.append(".shell{flex:1;display:flex;min-width:0;min-height:0;overflow:hidden}");
    out.append(".sidebar{width:348px;flex:0 0 348px;display:flex;flex-direction:column;border-right:1px solid var(--border);background:var(--bg);min-height:0}");
    out.append(".sb-head{padding:12px;border-bottom:1px solid var(--hairline);display:flex;flex-direction:column;gap:8px}");
    out.append(".search-wrap{position:relative;display:flex;align-items:center}");
    out.append(".search-ic{position:absolute;left:10px;width:14px;height:14px;color:var(--muted);pointer-events:none}");
    out.append(".kui-input{width:100%;height:34px;padding:0 30px 0 30px;border-radius:var(--radius);border:1px solid var(--border);background:var(--surface);color:var(--ink);font:400 13px/1 var(--font);transition:border-color var(--m-snappy) var(--ease)}");
    out.append(".kui-input.plain{padding:0 10px}");
    out.append(".kui-input::placeholder{color:var(--muted)}");
    out.append(".kui-input:hover{border-color:var(--border-strong)}");
    out.append(".kui-input:focus{outline:none;border-color:var(--accent)}");
    out.append(".kbd{position:absolute;right:8px;height:18px;min-width:18px;padding:0 5px;border-radius:4px;border:1px solid var(--border);background:var(--surface-muted);color:var(--muted);font:500 10px/16px var(--mono);text-align:center;pointer-events:none}");

    // KUI Segmented Control
    out.append(".seg{position:relative;display:grid;grid-auto-flow:column;grid-auto-columns:1fr;padding:3px;border-radius:var(--radius);background:var(--surface-muted);border:1px solid var(--hairline);gap:2px}");
    out.append(".seg-pill{position:absolute;top:3px;bottom:3px;left:3px;border-radius:6px;background:var(--surface);border:1px solid var(--border);transition:transform var(--m-morph) var(--ease),width var(--m-morph) var(--ease);pointer-events:none}");
    out.append(".seg-btn{position:relative;z-index:1;height:26px;padding:0 8px;border:0;background:transparent;border-radius:6px;font-size:12px;font-weight:500;color:var(--text-secondary);transition:color var(--m-snappy) var(--ease);white-space:nowrap}");
    out.append(".seg-btn[aria-pressed=\"true\"]{color:var(--ink)}");
    out.append(".seg-cnt{margin-left:4px;font-family:var(--mono);font-size:11px;color:var(--muted)}");

    // Resource Cards
    out.append(".res-list{flex:1;overflow-y:auto;padding:10px 12px 16px;display:flex;flex-direction:column;gap:8px}");
    out.append(".rcard{position:relative;padding:12px;border-radius:var(--radius);border:1px solid var(--border);background:var(--surface);cursor:pointer;user-select:none;transition:border-color var(--m-snappy) var(--ease),background-color var(--m-snappy) var(--ease)}");
    out.append(".rcard:hover{border-color:var(--border-strong)}");
    out.append(".rcard.active{border-color:var(--accent);background:var(--accent-subtle)}");
    out.append(".rcard.disabled{opacity:.54}");
    out.append(".r-top{display:flex;align-items:center;justify-content:space-between;gap:8px}");
    out.append(".r-title{display:flex;align-items:center;gap:8px;min-width:0}");
    out.append(".r-name{font-size:14px;font-weight:500;color:var(--ink);overflow:hidden;text-overflow:ellipsis;white-space:nowrap}");
    out.append(".sdot{width:8px;height:8px;border-radius:var(--radius-full);flex-shrink:0;background:var(--muted)}");
    out.append(".sdot.ok{background:var(--success)}");
    out.append(".sdot.pending{background:var(--warning);animation:kui-pulse 1.4s ease-in-out infinite}");
    out.append(".sdot.error{background:var(--danger)}");
    out.append("@keyframes kui-pulse{0%,100%{opacity:1}50%{opacity:.35}}");
    out.append("@media(prefers-reduced-motion:reduce){.sdot.pending{animation:none}}");
    out.append(".dur{font-family:var(--mono);font-size:11px;color:var(--muted);flex-shrink:0}");
    out.append(".r-tags{display:flex;align-items:center;gap:6px;flex-wrap:wrap;margin-top:8px}");
    out.append(".chip{display:inline-flex;align-items:center;gap:4px;height:20px;padding:0 7px;border-radius:var(--radius-full);font-size:11px;font-weight:500;border:1px solid var(--border);background:var(--surface-muted);color:var(--text-secondary)}");
    out.append(".chip.ok{color:var(--success);background:var(--success-subtle);border-color:color-mix(in srgb,var(--success) 30%,transparent)}");
    out.append(".chip.warn{color:var(--warning);background:var(--warning-subtle);border-color:color-mix(in srgb,var(--warning) 30%,transparent)}");
    out.append(".chip.err{color:var(--danger);background:var(--danger-subtle);border-color:color-mix(in srgb,var(--danger) 30%,transparent)}");
    out.append(".chip.live{color:var(--info);background:var(--info-subtle);border-color:color-mix(in srgb,var(--info) 30%,transparent)}");
    out.append(".r-sub{margin-top:6px;font-family:var(--mono);font-size:11px;color:var(--muted);overflow:hidden;text-overflow:ellipsis;white-space:nowrap}");
    out.append(".r-err{margin-top:6px;padding:6px 8px;border-radius:6px;background:var(--danger-subtle);color:var(--danger);font-family:var(--mono);font-size:11px;word-break:break-word}");
    out.append(".r-hold{margin-top:6px;padding:5px 8px;border-radius:6px;background:var(--warning-subtle);color:var(--warning);font-size:11px}");
    out.append(".r-actions{display:flex;align-items:center;gap:6px;margin-top:10px;padding-top:8px;border-top:1px solid var(--hairline)}");

    // Main Pane: Inspector + Log Console
    out.append(".main{flex:1;display:flex;flex-direction:column;min-width:0;min-height:0;background:var(--bg)}");
    out.append(".kcl-err{padding:10px 16px;background:var(--danger-subtle);border-bottom:1px solid color-mix(in srgb,var(--danger) 35%,transparent);color:var(--danger);font-size:12px;font-family:var(--mono);display:none}");
    out.append(".inspector{padding:12px 16px;border-bottom:1px solid var(--border);background:var(--surface);display:none;flex-direction:column;gap:10px}");
    out.append(".inspector.show{display:flex}");
    out.append(".insp-top{display:flex;align-items:center;justify-content:space-between;gap:12px;flex-wrap:wrap}");
    out.append(".insp-title{display:flex;align-items:center;gap:8px;font-size:15px;font-weight:500}");
    out.append(".insp-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(150px,1fr));gap:8px}");
    out.append(".kv{padding:8px 10px;border-radius:var(--radius);border:1px solid var(--hairline);background:var(--surface-muted)}");
    out.append(".kv-k{font-size:11px;color:var(--muted)}");
    out.append(".kv-v{margin-top:2px;font-family:var(--mono);font-size:12px;color:var(--ink);display:flex;align-items:center;gap:6px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}");
    out.append(".kv-v.copyable{cursor:pointer}.kv-v.copyable:hover{text-decoration:underline}");

    // Log Toolbar & Capsule Switches
    out.append(".log-bar{padding:8px 16px;border-bottom:1px solid var(--border);background:var(--surface);display:flex;align-items:center;justify-content:space-between;gap:10px;flex-wrap:wrap}");
    out.append(".lb-left,.lb-right{display:flex;align-items:center;gap:8px;flex-wrap:wrap}");
    out.append(".scope-pill{display:inline-flex;align-items:center;gap:6px;height:28px;padding:0 10px;border-radius:var(--radius);border:1px solid var(--border);background:var(--surface-muted);font-size:12px;font-weight:500;color:var(--ink)}");
    out.append(".log-search-wrap{width:196px}");
    out.append(".log-search{height:28px;padding:0 10px 0 28px;font-size:12px}");
    out.append(".log-search-wrap .search-ic{left:8px;width:13px;height:13px}");
    out.append(".sw-label{display:inline-flex;align-items:center;gap:6px;font-size:12px;color:var(--text-secondary);cursor:pointer;user-select:none}");
    out.append(".kui-switch{position:relative;width:42px;height:24px;border-radius:var(--radius-full);border:1px solid var(--border-strong);background:var(--surface-muted);padding:0;transition:background-color var(--m-morph) var(--ease),border-color var(--m-morph) var(--ease)}");
    out.append(".kui-switch::after{content:\"\";position:absolute;top:2px;left:2px;width:18px;height:18px;border-radius:var(--radius-full);background:var(--ink);transition:transform var(--m-morph) var(--ease),width var(--m-snappy) var(--ease),background-color var(--m-morph) var(--ease)}");
    out.append(".kui-switch:active::after{width:21.5px}");
    out.append(".kui-switch[aria-checked=\"true\"]{background:var(--accent);border-color:var(--accent)}");
    out.append(".kui-switch[aria-checked=\"true\"]::after{background:var(--accent-ink);transform:translateX(18px)}");
    out.append(".kui-switch[aria-checked=\"true\"]:active::after{transform:translateX(14.5px);width:21.5px}");

    // Log Canvas
    out.append(".log-stage{position:relative;flex:1;min-height:0;display:flex;flex-direction:column;background:var(--log-bg)}");
    out.append("#logs{flex:1;overflow-y:auto;padding:10px 0;font:400 12px/1.62 var(--mono);color:var(--log-ink);contain:content}");
    out.append("#logs.nowrap .ll-msg{white-space:pre;overflow-x:auto}");
    out.append(".ll{display:flex;align-items:baseline;gap:10px;padding:1px 16px;border-left:2px solid transparent}");
    out.append(".ll:hover{background:color-mix(in srgb,var(--ink) 4%,transparent)}");
    out.append(".ll-ts{color:var(--log-ts);font-size:11px;flex-shrink:0;user-select:none}");
    out.append(".ll-res{font-size:11px;font-weight:500;padding:0 6px;border-radius:4px;border:1px solid var(--border);background:var(--surface);color:var(--text-secondary);flex-shrink:0;cursor:pointer}");
    out.append(".ll-res:hover{border-color:var(--accent);color:var(--ink)}");
    out.append(".ll-msg{flex:1;min-width:0;white-space:pre-wrap;word-break:break-word}");
    out.append(".ll.lv-ok{border-left-color:var(--success)}.ll.lv-ok .ll-msg{color:var(--success)}");
    out.append(".ll.lv-error{border-left-color:var(--danger);background:var(--danger-subtle)}.ll.lv-error .ll-msg{color:var(--danger)}");
    out.append(".ll.lv-live{border-left-color:var(--info)}.ll.lv-live .ll-msg{color:var(--info)}");
    out.append(".ll mark{background:var(--warning-subtle);color:var(--ink);border-radius:2px;padding:0 2px}");
    out.append(".empty{padding:48px 24px;text-align:center;color:var(--muted);font-size:13px}");
    out.append(".jump-btn{position:absolute;right:20px;bottom:16px;z-index:5;display:none;box-shadow:0 2px 10px rgba(0,0,0,.12)}");
    out.append(".jump-btn.show{display:inline-flex}");

    // KUI Modal & Toast
    out.append(".modal-backdrop{position:fixed;inset:0;background:rgba(0,0,0,.45);display:none;align-items:center;justify-content:center;padding:16px;z-index:60}");
    out.append(".modal-backdrop.open{display:flex}");
    out.append(".modal{width:min(440px,100%);background:var(--surface);border:1px solid var(--border);border-radius:var(--radius);padding:20px;display:flex;flex-direction:column;gap:14px}");
    out.append(".modal h2{margin:0;font-size:16px;font-weight:500;letter-spacing:-0.02em}");
    out.append(".modal p{margin:0;font-size:13px;color:var(--text-secondary)}");
    out.append(".modal-foot{display:flex;justify-content:flex-end;gap:8px;margin-top:4px}");
    out.append("#kui-toast{position:fixed;bottom:18px;left:50%;transform:translateX(-50%) translateY(8px);opacity:0;pointer-events:none;z-index:90;background:var(--brand);color:var(--on-brand);padding:8px 14px;border-radius:var(--radius);font-size:13px;font-weight:500;transition:opacity var(--m-smooth) var(--ease),transform var(--m-smooth) var(--ease)}");
    out.append("#kui-toast.show{opacity:1;transform:translateX(-50%) translateY(0)}");

    out.append("@media(max-width:860px){.shell{flex-direction:column}.sidebar{width:100%;flex:0 0 260px;border-right:0;border-bottom:1px solid var(--border)}.gen-tag{display:none}}");
    web_dashboard_k3s::append_k3s_styles(out);
    web_dashboard_ci::append_ci_styles(out);
    out.append("</style>");
}

fn append_kui_markup(out: u8[>..]&) {
    out.append("</head><body>");
    // Top Chrome Bar
    out.append("<header class=\"topbar\">");
    out.append("<div class=\"tb-left\">");
    out.append("<div class=\"lockup\">");
    out.append("<svg class=\"kense-mark\" viewBox=\"0 0 100 100\" fill=\"none\" aria-hidden=\"true\">");
    out.append("<path class=\"km-ink\" d=\"M33.8 14.6V46.7L47.0 35.8L52.2 41.3L38.0 54.0H57.4L85.8 86.4H57.3L34.0 61.2V72.5L17.6 86.8H14.2V34.0Z\"/>");
    out.append("<path class=\"km-ink\" d=\"M42.2 12.8H48.4L62.2 31.1L56.7 36.3L38.1 16.9L41.4 13.4ZM55.3 12.8H65.1L72.9 22.8L66.5 27.9L55.3 13.5ZM71.8 12.8H84.1L76.5 18.9L71.8 12.8Z\"/>");
    out.append("</svg>");
    out.append("<span class=\"lockup-sep\">/</span><span class=\"lockup-name\">kact</span>");
    out.append("</div>");
    out.append("<span class=\"ws-pill dev-only\" id=\"ws-pill\"><span class=\"conn-dot\" id=\"conn-dot\"></span><b id=\"ws-name\">loading</b><span id=\"ws-mode\"></span></span>");
    out.append("<span class=\"ready-meter dev-only\"><span id=\"ready-txt\">0 / 0 ready</span><span class=\"meter-track\"><span class=\"meter-fill\" id=\"meter-fill\"></span></span></span>");
    out.append("<span class=\"gen-tag dev-only\" id=\"gen-tag\"></span>");
    out.append("</div>");

    out.append("<div class=\"tb-right\">");
    out.append("<button class=\"kui-btn\" data-kui-control id=\"lang-btn\" onclick=\"toggleLang()\"><svg class=\"ic\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><circle cx=\"8\" cy=\"8\" r=\"6\"/><path d=\"M2 8h12M8 2a9 9 0 0 1 0 12M8 2a9 9 0 0 0 0 12\"/></svg><span id=\"lang-txt\">EN</span></button>");
    out.append("<button class=\"kui-btn icon\" data-kui-control id=\"theme-btn\" onclick=\"toggleTheme()\"></button>");
    out.append("<button class=\"kui-btn\" data-kui-control id=\"args-btn\" onclick=\"openArgsModal()\"><svg class=\"ic\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\"><path d=\"M2 4h3M9 4h5M2 8h8M14 8h0M2 12h4M10 12h4\"/><circle cx=\"7\" cy=\"4\" r=\"1.5\"/><circle cx=\"12\" cy=\"8\" r=\"1.5\"/><circle cx=\"8\" cy=\"12\" r=\"1.5\"/></svg><span data-i18n=\"args\">Args</span></button>");
    out.append("<button class=\"kui-btn danger\" data-kui-control id=\"stop-btn\" onclick=\"openStopModal()\"><svg class=\"ic\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.6\" stroke-linejoin=\"round\"><rect x=\"3.5\" y=\"3.5\" width=\"9\" height=\"9\" rx=\"1.5\"/></svg><span data-i18n=\"stopSession\">Stop session</span></button>");
    out.append("</div>");
    out.append("</header>");

    // Main Workspace: Left ActivityBar + Active Stage
    out.append("<div class=\"workspace\">");
    out.append("<nav class=\"actbar\" id=\"actbar\" aria-label=\"Primary navigation\">");
    out.append("<button class=\"act-btn\" data-kui-control data-view=\"dev\" data-tip-i18n=\"modeDev\" data-tip=\"Dev\" aria-label=\"Dev\" aria-pressed=\"true\" onclick=\"setAppMode('dev')\"><svg viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M3 4.5L6.5 8 3 11.5M8 11.5h5\"/></svg></button>");
    out.append("<button class=\"act-btn\" data-kui-control data-view=\"k3s\" data-tip-i18n=\"modeK3s\" data-tip=\"Cluster\" aria-label=\"Cluster\" aria-pressed=\"false\" onclick=\"setAppMode('k3s')\"><svg viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><rect x=\"2\" y=\"2.5\" width=\"12\" height=\"4.5\" rx=\"1\"/><rect x=\"2\" y=\"9\" width=\"12\" height=\"4.5\" rx=\"1\"/><circle cx=\"4.6\" cy=\"4.75\" r=\".6\" fill=\"currentColor\"/><circle cx=\"4.6\" cy=\"11.25\" r=\".6\" fill=\"currentColor\"/></svg></button>");
    out.append("<button class=\"act-btn\" data-kui-control data-view=\"ci\" data-tip-i18n=\"modeCi\" data-tip=\"CI\" aria-label=\"CI\" aria-pressed=\"false\" onclick=\"setAppMode('ci')\"><svg viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><circle cx=\"8\" cy=\"8\" r=\"6\"/><path d=\"M6.5 5.4L10.8 8 6.5 10.6V5.4z\"/></svg></button>");
    out.append("</nav>");
    out.append("<div class=\"stage\">");
    out.append("<div class=\"shell\" id=\"dev-shell\">");
    out.append("<aside class=\"sidebar\">");
    out.append("<div class=\"sb-head\">");
    out.append("<div class=\"search-wrap\">");
    out.append("<svg class=\"search-ic\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.6\"><circle cx=\"7\" cy=\"7\" r=\"4.8\"/><path d=\"M10.7 10.7L14 14\" stroke-linecap=\"round\"/></svg>");
    out.append("<input class=\"kui-input\" id=\"filter\" placeholder=\"Filter resources\" oninput=\"renderResources(true)\">");
    out.append("<span class=\"kbd\">/</span>");
    out.append("</div>");
    out.append("<div class=\"seg\" id=\"status-seg\" role=\"group\" aria-label=\"Resource status\">");
    out.append("<span class=\"seg-pill\" id=\"status-pill\"></span>");
    out.append("<button class=\"seg-btn\" data-kui-control data-sf=\"all\" aria-pressed=\"true\" onclick=\"setStatusFilter('all')\"><span data-i18n=\"all\">All</span><span class=\"seg-cnt\" id=\"cnt-all\">0</span></button>");
    out.append("<button class=\"seg-btn\" data-kui-control data-sf=\"ok\" aria-pressed=\"false\" onclick=\"setStatusFilter('ok')\"><span data-i18n=\"ready\">Ready</span><span class=\"seg-cnt\" id=\"cnt-ok\">0</span></button>");
    out.append("<button class=\"seg-btn\" data-kui-control data-sf=\"error\" aria-pressed=\"false\" onclick=\"setStatusFilter('error')\"><span data-i18n=\"error\">Error</span><span class=\"seg-cnt\" id=\"cnt-err\">0</span></button>");
    out.append("</div>");
    out.append("</div>");
    out.append("<div class=\"res-list\" id=\"resources\"></div>");
    out.append("</aside>");

    out.append("<main class=\"main\">");
    out.append("<div class=\"kcl-err\" id=\"kcl-err\"></div>");
    out.append("<section class=\"inspector\" id=\"inspector\"></section>");
    out.append("<div class=\"log-bar\">");
    out.append("<div class=\"lb-left\">");
    out.append("<span class=\"scope-pill\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.6\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M3 4l4 4-4 4M8.5 12H13\"/></svg><span id=\"log-title\">All logs</span></span>");
    out.append("<button class=\"kui-btn sm ghost\" data-kui-control id=\"show-all-btn\" style=\"display:none\" onclick=\"selectRes('')\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M8 2L2 5.5 8 9l6-3.5L8 2zM2 8.5L8 12l6-3.5M2 11.5L8 15l6-3.5\"/></svg><span data-i18n=\"showAll\">Show all</span></button>");
    out.append("<div class=\"search-wrap log-search-wrap\">");
    out.append("<svg class=\"search-ic\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.6\"><circle cx=\"7\" cy=\"7\" r=\"4.8\"/><path d=\"M10.7 10.7L14 14\" stroke-linecap=\"round\"/></svg>");
    out.append("<input class=\"kui-input log-search\" id=\"log-filter\" placeholder=\"Search logs\" oninput=\"renderLogs(true)\">");
    out.append("</div>");
    out.append("<div class=\"seg\" id=\"level-seg\" role=\"group\" aria-label=\"Log level\" style=\"width:228px\">");
    out.append("<span class=\"seg-pill\" id=\"level-pill\"></span>");
    out.append("<button class=\"seg-btn\" data-kui-control data-lv=\"all\" aria-pressed=\"true\" onclick=\"setLevelFilter('all')\" data-i18n=\"all\">All</button>");
    out.append("<button class=\"seg-btn\" data-kui-control data-lv=\"error\" aria-pressed=\"false\" onclick=\"setLevelFilter('error')\" data-i18n=\"error\">Error</button>");
    out.append("<button class=\"seg-btn\" data-kui-control data-lv=\"ok\" aria-pressed=\"false\" onclick=\"setLevelFilter('ok')\" data-i18n=\"ok\">OK</button>");
    out.append("<button class=\"seg-btn\" data-kui-control data-lv=\"live\" aria-pressed=\"false\" onclick=\"setLevelFilter('live')\" data-i18n=\"live\">Live</button>");
    out.append("</div>");
    out.append("</div>");
    out.append("<div class=\"lb-right\">");
    out.append("<label class=\"sw-label\"><span data-i18n=\"follow\">Follow</span> <button type=\"button\" class=\"kui-switch\" data-kui-control role=\"switch\" id=\"sw-follow\" aria-checked=\"true\" onclick=\"toggleFollow()\"></button></label>");
    out.append("<label class=\"sw-label\"><span data-i18n=\"wrap\">Wrap</span> <button type=\"button\" class=\"kui-switch\" data-kui-control role=\"switch\" id=\"sw-wrap\" aria-checked=\"true\" onclick=\"toggleWrap()\"></button></label>");
    out.append("<button class=\"kui-btn sm\" data-kui-control onclick=\"copyLogs()\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><rect x=\"5.5\" y=\"5.5\" width=\"8\" height=\"8\" rx=\"1.5\"/><path d=\"M10.5 5.5V4A1.5 1.5 0 0 0 9 2.5H4A1.5 1.5 0 0 0 2.5 4v5A1.5 1.5 0 0 0 4 10.5h1.5\"/></svg><span data-i18n=\"copy\">Copy</span></button>");
    out.append("<button class=\"kui-btn sm\" data-kui-control onclick=\"clearLogs()\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M2.5 4.5h11M6 4.5V3a1 1 0 0 1 1-1h2a1 1 0 0 1 1 1v1.5M4 4.5l.7 8.2a1.3 1.3 0 0 0 1.3 1.3h4a1.3 1.3 0 0 0 1.3-1.3L12 4.5\"/></svg><span data-i18n=\"clear\">Clear</span></button>");
    out.append("</div>");
    out.append("</div>");

    out.append("<div class=\"log-stage\">");
    out.append("<div id=\"logs\" onscroll=\"onLogScroll()\"></div>");
    out.append("<button class=\"kui-btn sm primary jump-btn\" data-kui-control id=\"jump-btn\" onclick=\"jumpBottom()\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.8\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M8 3v10M4 9l4 4 4-4\"/></svg><span data-i18n=\"jumpBottom\">Jump to bottom</span></button>");
    out.append("</div>");
    out.append("</main>");
    out.append("</div>");

    // Modals
    out.append("<div class=\"modal-backdrop\" id=\"args-modal\" onclick=\"if(event.target===this)closeModals()\">");
    out.append("<div class=\"modal\" role=\"dialog\" aria-modal=\"true\" aria-labelledby=\"args-h\">");
    out.append("<h2 id=\"args-h\" data-i18n=\"argsTitle\">Reload workspace arguments</h2>");
    out.append("<p id=\"args-desc\">Provide comma-separated <code>key=value</code> overrides to hot-reload <code>kact.kcl</code>.</p>");
    out.append("<input class=\"kui-input plain\" id=\"args-input\" placeholder=\"api_port=8000,web_port=3000\" onkeydown=\"if(event.key==='Enter')submitArgs()\">");
    out.append("<div class=\"modal-foot\">");
    out.append("<button class=\"kui-btn\" data-kui-control onclick=\"closeModals()\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.7\" stroke-linecap=\"round\"><path d=\"M4 4l8 8M12 4l-8 8\"/></svg><span data-i18n=\"cancel\">Cancel</span></button>");
    out.append("<button class=\"kui-btn primary\" data-kui-control onclick=\"submitArgs()\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.8\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M3 8.5l3.2 3.2L13 4.8\"/></svg><span data-i18n=\"applyArgs\">Apply args</span></button>");
    out.append("</div></div></div>");

    out.append("<div class=\"modal-backdrop\" id=\"stop-modal\" onclick=\"if(event.target===this)closeModals()\">");
    out.append("<div class=\"modal\" role=\"dialog\" aria-modal=\"true\" aria-labelledby=\"stop-h\">");
    out.append("<h2 id=\"stop-h\" data-i18n=\"stopTitle\">Stop dev session</h2>");
    out.append("<p id=\"stop-desc\">This will stop managed local processes, close port-forwards, and terminate this <code>kact up</code> session.</p>");
    out.append("<div class=\"modal-foot\">");
    out.append("<button class=\"kui-btn\" data-kui-control onclick=\"closeModals()\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.7\" stroke-linecap=\"round\"><path d=\"M4 4l8 8M12 4l-8 8\"/></svg><span data-i18n=\"cancel\">Cancel</span></button>");
    out.append("<button class=\"kui-btn danger-solid\" data-kui-control onclick=\"confirmStop()\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.6\" stroke-linejoin=\"round\"><rect x=\"3.5\" y=\"3.5\" width=\"9\" height=\"9\" rx=\"1.5\"/></svg><span data-i18n=\"stopSession\">Stop session</span></button>");
    out.append("</div></div></div>");

    out.append("<div id=\"kui-toast\" role=\"status\" aria-live=\"polite\"></div>");
    web_dashboard_k3s::append_k3s_markup(out);
    web_dashboard_ci::append_ci_markup(out);
    out.append("</div></div>");
}

fn append_kui_script(out: u8[>..]&) {
    out.append("<script>");
    out.append("const IC={");
    out.append("play:'<svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.6\" stroke-linejoin=\"round\"><path d=\"M5 3.5L12.5 8 5 12.5V3.5z\"/></svg>',");
    out.append("rebuild:'<svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M13.5 8a5.5 5.5 0 1 1-1.4-3.7M13.5 3v2.8h-2.8\"/></svg>',");
    out.append("pause:'<svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.7\" stroke-linecap=\"round\"><path d=\"M5.8 3.5v9M10.2 3.5v9\"/></svg>',");
    out.append("power:'<svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.6\" stroke-linecap=\"round\"><path d=\"M8 2.5v5M5 4.2a5 5 0 1 0 6 0\"/></svg>',");
    out.append("term:'<svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M3 4.5L6.5 8 3 11.5M8 11.5h5\"/></svg>',");
    out.append("box:'<svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M8 2L2.5 5v6L8 14l5.5-3V5L8 2zM2.5 5L8 8l5.5-3M8 8v6\"/></svg>',");
    out.append("copy:'<svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><rect x=\"5.5\" y=\"5.5\" width=\"8\" height=\"8\" rx=\"1.5\"/><path d=\"M10.5 5.5V4A1.5 1.5 0 0 0 9 2.5H4A1.5 1.5 0 0 0 2.5 4v5A1.5 1.5 0 0 0 4 10.5h1.5\"/></svg>',");
    out.append("sun:'<svg class=\"ic\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\"><circle cx=\"8\" cy=\"8\" r=\"3.2\"/><path d=\"M8 1.5v1.6M8 12.9v1.6M1.5 8h1.6M12.9 8h1.6M3.4 3.4l1.1 1.1M11.5 11.5l1.1 1.1M12.6 3.4l-1.1 1.1M4.5 11.5l-1.1 1.1\" stroke-linecap=\"round\"/></svg>',");
    out.append("moon:'<svg class=\"ic\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\"><path d=\"M13.2 10.1A5.5 5.5 0 0 1 5.9 2.8a5.5 5.5 0 1 0 7.3 7.3Z\" stroke-linejoin=\"round\"/></svg>'");
    out.append("};");

    out.append("const I18N={");
    out.append("en:{all:'All',ready:'Ready',error:'Error',ok:'OK',live:'Live',building:'Building',pending:'Pending',disabled:'Disabled',args:'Args',stopSession:'Stop session',toggleTheme:'Toggle theme',switchLang:'Switch to Chinese',filterRes:'Filter resources',searchLogs:'Search logs',allLogs:'All logs',showAll:'Show all',follow:'Follow',wrap:'Wrap',copy:'Copy',clear:'Clear',jumpBottom:'Jump to bottom',trigger:'Trigger',rebuild:'Rebuild',forceRebuild:'Force rebuild',enable:'Enable',disable:'Disable',localProc:'Local process',k8s:'Kubernetes',mode:'mode',waiting:'Waiting',noRes:'No matching resources',noLogs:'No logs yet',logsCleared:'Logs cleared',copied:'Copied',copyFailed:'Copy failed',clipUnavail:'Clipboard unavailable',copiedLines:'Copied {n} log lines',actionSent:'Sent {a}',actionFailed:'Action failed ({s})',apiUnavail:'Control API unreachable',triggered:'Triggered {n}',rebuilding:'Rebuilding {n}',enabled:'Enabled {n}',disabledMsg:'Disabled {n}',reloadingArgs:'Reloading workspace args',stopping:'Stopping dev session',kclErr:'KCL error: ',readyFmt:'{ok} / {tot} ready',updRun:'Update / runtime',buildsLu:'Builds / live updates',podIp:'Pod / IP',buildMode:'Build mode',gen:'Generation',genFmt:'completed {c} / pending {p}',buildsFmt:'{b} builds · {lu} LU ({d})',argsTitle:'Reload workspace arguments',argsDesc:'Provide comma-separated <code>key=value</code> overrides to hot-reload <code>kact.kcl</code>.',applyArgs:'Apply args',stopTitle:'Stop dev session',stopDesc:'This will stop managed local processes, close port-forwards, and terminate this <code>kact up</code> session.',cancel:'Cancel'},");
    out.append("zh:{all:'全部',ready:'就绪',error:'错误',ok:'正常',live:'热更新',building:'构建中',pending:'等待中',disabled:'已禁用',args:'参数',stopSession:'停止会话',toggleTheme:'切换主题',switchLang:'Switch to English',filterRes:'筛选资源',searchLogs:'搜索日志',allLogs:'全部日志',showAll:'查看全部',follow:'跟随',wrap:'换行',copy:'复制',clear:'清空',jumpBottom:'跳至底部',trigger:'触发',rebuild:'重建',forceRebuild:'强制重建',enable:'启用',disable:'禁用',localProc:'本地进程',k8s:'Kubernetes',mode:'模式',waiting:'等待依赖',noRes:'无匹配资源',noLogs:'暂无日志',logsCleared:'日志已清空',copied:'已复制',copyFailed:'复制失败',clipUnavail:'剪贴板不可用',copiedLines:'已复制 {n} 行日志',actionSent:'已发送 {a}',actionFailed:'操作失败 ({s})',apiUnavail:'无法连接控制接口',triggered:'已触发 {n}',rebuilding:'正在重建 {n}',enabled:'已启用 {n}',disabledMsg:'已禁用 {n}',reloadingArgs:'正在重载参数',stopping:'正在停止会话',kclErr:'KCL 错误：',readyFmt:'{ok} / {tot} 就绪',updRun:'更新 / 运行状态',buildsLu:'构建 / 热更新',podIp:'Pod / IP',buildMode:'构建模式',gen:'版本代次',genFmt:'已完成 {c} / 待处理 {p}',buildsFmt:'{b} 次构建 · {lu} 次热更新 ({d})',argsTitle:'重载工作区参数',argsDesc:'输入逗号分隔的 <code>key=value</code> 覆盖项以热重载 <code>kact.kcl</code>。',applyArgs:'应用参数',stopTitle:'停止开发会话',stopDesc:'将停止所有托管本地进程、关闭端口转发，并终止当前 <code>kact up</code> 会话。',cancel:'取消'}");
    out.append("};");

    out.append("let lang='en',sel='',statusF='all',levelF='all',follow=true,wrap=true,lastSeq=0,online=true,inFlight=false,toastT=0;");
    out.append("let state={session:{},resources:[]},logLines=[];");
    out.append("let lastResSig='',lastInspSig='',lastLogKey='',renderedEmpty=true;");

    out.append("function t(k,vars){let s=(I18N[lang]&&I18N[lang][k])||I18N.en[k]||k;if(vars){for(const p in vars)s=s.replace('{'+p+'}',vars[p]);}return s;}");
    out.append("function detectSysLang(){const raw=(navigator.languages&&navigator.languages[0])||navigator.language||'en';return String(raw).toLowerCase().startsWith('zh')?'zh':'en';}");
    out.append("function applyTheme(th){document.documentElement.setAttribute('data-theme',th);try{localStorage.setItem('kui-theme',th)}catch(e){}");
    out.append("const btn=document.getElementById('theme-btn');if(btn)btn.innerHTML=(th==='dark'?IC.sun:IC.moon);}");
    out.append("function toggleTheme(){applyTheme(document.documentElement.getAttribute('data-theme')==='dark'?'light':'dark');}");

    out.append("function applyLang(l){lang=(l==='zh')?'zh':'en';document.documentElement.lang=(lang==='zh'?'zh-CN':'en');try{localStorage.setItem('kui-lang',lang)}catch(e){}");
    out.append("const lt=document.getElementById('lang-txt'),lb=document.getElementById('lang-btn');if(lt)lt.textContent=(lang==='zh'?'EN':'中文');if(lb){lb.title=t('switchLang');lb.setAttribute('aria-label',t('switchLang'));}");
    out.append("const tb=document.getElementById('theme-btn');if(tb){tb.title=t('toggleTheme');tb.setAttribute('aria-label',t('toggleTheme'));}");
    out.append("document.getElementById('filter').placeholder=t('filterRes');");
    out.append("document.getElementById('log-filter').placeholder=t('searchLogs');");
    out.append("document.getElementById('args-desc').innerHTML=t('argsDesc');");
    out.append("document.getElementById('stop-desc').innerHTML=t('stopDesc');");
    out.append("document.querySelectorAll('[data-i18n]').forEach(el=>{el.textContent=t(el.getAttribute('data-i18n'));});");
    out.append("document.querySelectorAll('[data-tip-i18n]').forEach(el=>{const lb=t(el.getAttribute('data-tip-i18n'));el.setAttribute('data-tip',lb);el.setAttribute('aria-label',lb);});");
    out.append("renderHeader();renderResources(true);renderInspector(true);renderLogs(true);syncSeg('status-seg','status-pill','data-sf',statusF);syncSeg('level-seg','level-pill','data-lv',levelF);if(typeof k3sRenderNav==='function'){k3sRenderNav(true);if(appMode==='k3s')k3sRender();}if(typeof ciRenderNav==='function'){ciRenderNav(true);if(appMode==='ci')ciRender();}}");
    out.append("function toggleLang(){applyLang(lang==='zh'?'en':'zh');}");

    out.append("function toast(msg){const el=document.getElementById('kui-toast');el.textContent=msg;el.classList.add('show');clearTimeout(toastT);toastT=setTimeout(()=>el.classList.remove('show'),2000);}");
    out.append("function copyText(txt,label){if(!txt)return;if(navigator.clipboard&&navigator.clipboard.writeText){navigator.clipboard.writeText(txt).then(()=>toast(label||t('copied'))).catch(()=>toast(t('copyFailed')));}else{toast(t('clipUnavail'));}}");
    out.append("function esc(s){return String(s||'').replace(/[&<>\"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','\"':'&quot;',\"'\":'&#39;'}[c]));}");
    out.append("function fmtDur(ms){if(!ms||ms<=0)return '0ms';return ms<1000?(ms+'ms'):((ms/1000).toFixed(1)+'s');}");
    out.append("function fmtTs(ms){if(!ms)return '--:--:--';const d=new Date(ms);return d.toTimeString().slice(0,8)+'.'+String(d.getMilliseconds()).padStart(3,'0');}");

    out.append("function syncSeg(segId,pillId,attr,val){const seg=document.getElementById(segId),pill=document.getElementById(pillId);if(!seg||!pill)return;");
    out.append("let active=null;seg.querySelectorAll('.seg-btn').forEach(b=>{const on=b.getAttribute(attr)===val;b.setAttribute('aria-pressed',on?'true':'false');if(on)active=b;});");
    out.append("if(active){pill.style.width=active.offsetWidth+'px';pill.style.transform='translateX('+(active.offsetLeft-3)+'px)';}}");

    out.append("function resState(r){if(r.disabled)return 'none';if(r.updateStatus==='error'||r.runtimeStatus==='error')return 'error';if(r.updateStatus==='in_progress'||r.updateStatus==='pending')return 'pending';if(r.runtimeStatus==='ok'||r.runtimeStatus==='not_applicable')return 'ok';return 'pending';}");
    out.append("function statusLabel(st,r){if(r.disabled)return t('disabled');if(st==='ok')return t('ready');if(st==='error')return t('error');if(r.updateStatus==='in_progress')return t('building');return t('pending');}");

    // Instant O(N) selection toggle without tearing down sidebar DOM!
    out.append("function selectRes(name){const next=name||'';if(sel===next)return;sel=next;");
    out.append("document.querySelectorAll('#resources .rcard').forEach(c=>c.classList.toggle('active',c.dataset.res===sel));");
    out.append("renderInspector(true);renderLogs(true);}");

    out.append("function setStatusFilter(v){if(statusF===v)return;statusF=v;syncSeg('status-seg','status-pill','data-sf',v);renderResources(true);}");
    out.append("function setLevelFilter(v){if(levelF===v)return;levelF=v;syncSeg('level-seg','level-pill','data-lv',v);renderLogs(true);}");
    out.append("function toggleFollow(){follow=!follow;document.getElementById('sw-follow').setAttribute('aria-checked',follow?'true':'false');if(follow)jumpBottom();}");
    out.append("function toggleWrap(){wrap=!wrap;document.getElementById('sw-wrap').setAttribute('aria-checked',wrap?'true':'false');document.getElementById('logs').classList.toggle('nowrap',!wrap);}");
    out.append("function onLogScroll(){const el=document.getElementById('logs');const near=el.scrollHeight-el.scrollTop-el.clientHeight<36;document.getElementById('jump-btn').classList.toggle('show',!near);if(!near&&follow){follow=false;document.getElementById('sw-follow').setAttribute('aria-checked','false');}}");
    out.append("function jumpBottom(){const el=document.getElementById('logs');el.scrollTop=el.scrollHeight;follow=true;document.getElementById('sw-follow').setAttribute('aria-checked','true');document.getElementById('jump-btn').classList.remove('show');}");

    out.append("async function ctrl(action,name,extra,msg){try{const r=await fetch('/api/control/'+action,{method:'POST',headers:{'Content-Type':'application/json','X-Kact-Control':'1'},body:JSON.stringify(Object.assign({name:name||''},extra||{}))});if(r.ok){toast(msg||t('actionSent',{a:action}));setTimeout(()=>refresh(false),150);}else{toast(t('actionFailed',{s:r.status}));}}catch(e){toast(t('apiUnavail'));}}");
    out.append("function runResAction(act,name){if(!name)return;if(act==='trigger')ctrl('trigger',name,{force:false},t('triggered',{n:name}));else if(act==='rebuild')ctrl('trigger',name,{force:true},t('rebuilding',{n:name}));else if(act==='enable')ctrl('enable',name,{},t('enabled',{n:name}));else if(act==='disable')ctrl('disable',name,{},t('disabledMsg',{n:name}));}");
    out.append("function clearLogs(){logLines=[];lastLogKey='';renderedEmpty=true;document.getElementById('logs').innerHTML='<div class=\"empty\">'+esc(t('logsCleared'))+'</div>';toast(t('logsCleared'));}");
    out.append("function logMatches(l,q){return (!sel||l.resource===sel)&&(levelF==='all'||l.level===levelF)&&(!q||(l.line||'').toLowerCase().includes(q)||(l.resource||'').toLowerCase().includes(q));}");
    out.append("function copyLogs(){const q=(document.getElementById('log-filter').value||'').toLowerCase();const ls=logLines.filter(l=>logMatches(l,q));const txt=ls.map(l=>`${fmtTs(l.tsMs)} [${l.resource}] ${l.line}`).join('\\n');copyText(txt,t('copiedLines',{n:ls.length}));}");

    out.append("function openArgsModal(){document.getElementById('args-modal').classList.add('open');setTimeout(()=>document.getElementById('args-input').focus(),20);}");
    out.append("function openStopModal(){document.getElementById('stop-modal').classList.add('open');}");
    out.append("function closeModals(){document.querySelectorAll('.modal-backdrop.open').forEach(m=>m.classList.remove('open'));}");
    out.append("function submitArgs(){const v=(document.getElementById('args-input').value||'').trim();closeModals();ctrl('args','',{args:v},t('reloadingArgs'));}");
    out.append("function confirmStop(){closeModals();ctrl('down','',{},t('stopping'));}");

    out.append("function renderHeader(){const s=state.session||{};const rs=state.resources||[];");
    out.append("document.getElementById('ws-name').textContent=s.workspace||'kact';");
    out.append("document.getElementById('ws-mode').textContent=s.mode?('· '+s.mode):'';");
    out.append("document.getElementById('gen-tag').textContent=s.globalGen?('gen #'+s.globalGen):'';");
    out.append("document.getElementById('conn-dot').classList.toggle('offline',!online||!!s.shuttingDown);");
    out.append("const ke=document.getElementById('kcl-err');if(s.kclError){ke.style.display='block';ke.textContent=t('kclErr')+s.kclError;}else{ke.style.display='none';}");
    out.append("let okc=0,errc=0;for(const r of rs){const st=resState(r);if(st==='ok')okc++;if(st==='error')errc++;}");
    out.append("document.getElementById('ready-txt').textContent=t('readyFmt',{ok:okc,tot:rs.length});");
    out.append("document.getElementById('meter-fill').style.width=(rs.length?(Math.round(okc*100/rs.length)):0)+'%';");
    out.append("document.getElementById('cnt-all').textContent=rs.length;document.getElementById('cnt-ok').textContent=okc;document.getElementById('cnt-err').textContent=errc;}");

    out.append("function renderResources(force){const f=(document.getElementById('filter').value||'').toLowerCase();const rs=state.resources||[];");
    out.append("const sig=lang+'|'+statusF+'|'+f+'|'+rs.map(r=>[r.name,r.kind,r.updateStatus,r.runtimeStatus,r.disabled,r.liveUpdateCount,r.lastDurationMs,r.lastBuildMode,r.podName,r.podIP,r.lastError,r.holdReason].join(',')).join(';');");
    out.append("if(!force&&sig===lastResSig)return;lastResSig=sig;");
    out.append("const vis=rs.filter(r=>{if(f&&!r.name.toLowerCase().includes(f))return false;const st=resState(r);if(statusF==='ok')return st==='ok';if(statusF==='error')return st==='error';return true;});");
    out.append("const box=document.getElementById('resources');");
    out.append("if(!vis.length){box.innerHTML='<div class=\"empty\">'+esc(t('noRes'))+'</div>';return;}");
    out.append("box.innerHTML=vis.map(r=>{");
    out.append("const st=resState(r),sl=statusLabel(st,r),cc=st==='ok'?'ok':(st==='error'?'err':(st==='pending'?'warn':''));");
    out.append("const kic=r.kind==='local'?IC.term:IC.box;");
    out.append("const lu=r.liveUpdateCount>0?`<span class=\"chip live\">LU ${r.liveUpdateCount}</span>`:'';");
    out.append("const sub=r.podName?`${esc(r.podName)} · ${esc(r.podIP||t('pending'))}`:(r.lastBuildMode&&r.lastBuildMode!=='none'?`${esc(t('mode'))}: ${esc(r.lastBuildMode)}`:(r.kind==='local'?esc(t('localProc')):esc(t('k8s'))));");
    out.append("const err=r.lastError?`<div class=\"r-err\">${esc(r.lastError)}</div>`:'';");
    out.append("const hold=r.holdReason?`<div class=\"r-hold\">${esc(t('waiting'))}: ${esc(r.holdReason)}</div>`:'';");
    out.append("const enAct=r.disabled?'enable':'disable',enLbl=r.disabled?t('enable'):t('disable'),enIc=r.disabled?IC.power:IC.pause;");
    out.append("return `<div class=\"rcard ${sel===r.name?'active':''} ${r.disabled?'disabled':''}\" data-res=\"${esc(r.name)}\">");
    out.append("<div class=\"r-top\"><div class=\"r-title\"><span class=\"sdot ${st}\"></span><span class=\"r-name\">${esc(r.name)}</span></div><span class=\"dur\">${fmtDur(r.lastDurationMs)}</span></div>");
    out.append("<div class=\"r-tags\"><span class=\"chip ${cc}\">${esc(sl)}</span><span class=\"chip\">${kic}${esc(r.kind)}</span>${lu}</div>");
    out.append("<div class=\"r-sub\">${sub}</div>${hold}${err}");
    out.append("<div class=\"r-actions\">");
    out.append("<button class=\"kui-btn sm\" data-kui-control data-act=\"trigger\" data-res=\"${esc(r.name)}\">${IC.play}${esc(t('trigger'))}</button>");
    out.append("<button class=\"kui-btn sm\" data-kui-control data-act=\"rebuild\" data-res=\"${esc(r.name)}\">${IC.rebuild}${esc(t('rebuild'))}</button>");
    out.append("<button class=\"kui-btn sm ghost\" data-kui-control data-act=\"${enAct}\" data-res=\"${esc(r.name)}\">${enIc}${esc(enLbl)}</button>");
    out.append("</div></div>`;}).join('');}");

    out.append("function renderInspector(force){const rs=state.resources||[];const cur=rs.find(x=>x.name===sel);");
    out.append("const sig=lang+'|'+(cur?[cur.name,cur.kind,cur.updateStatus,cur.runtimeStatus,cur.disabled,cur.buildCount,cur.liveUpdateCount,cur.lastDurationMs,cur.podName,cur.podIP,cur.lastBuildMode,cur.completedGen,cur.pendingGen,cur.lastError].join(','):'');");
    out.append("if(!force&&sig===lastInspSig)return;lastInspSig=sig;");
    out.append("const insp=document.getElementById('inspector');");
    out.append("document.getElementById('log-title').textContent=cur?cur.name:t('allLogs');");
    out.append("document.getElementById('show-all-btn').style.display=cur?'inline-flex':'none';");
    out.append("if(!cur){insp.classList.remove('show');insp.innerHTML='';return;}");
    out.append("const st=resState(cur),cc=st==='ok'?'ok':(st==='error'?'err':(st==='pending'?'warn':''));");
    out.append("const kic=cur.kind==='local'?IC.term:IC.box,enAct=cur.disabled?'enable':'disable',enLbl=cur.disabled?t('enable'):t('disable'),enIc=cur.disabled?IC.power:IC.pause;");
    out.append("const copyVal=cur.podName||cur.lastBuildMode||'';");
    out.append("insp.classList.add('show');");
    out.append("insp.innerHTML=`<div class=\"insp-top\"><div class=\"insp-title\"><span class=\"sdot ${st}\"></span><span>${esc(cur.name)}</span><span class=\"chip ${cc}\">${esc(statusLabel(st,cur))}</span><span class=\"chip\">${kic}${esc(cur.kind)}</span></div>");
    out.append("<div class=\"lb-right\"><button class=\"kui-btn sm primary\" data-kui-control data-act=\"trigger\" data-res=\"${esc(cur.name)}\">${IC.play}${esc(t('trigger'))}</button>");
    out.append("<button class=\"kui-btn sm\" data-kui-control data-act=\"rebuild\" data-res=\"${esc(cur.name)}\">${IC.rebuild}${esc(t('forceRebuild'))}</button>");
    out.append("<button class=\"kui-btn sm\" data-kui-control data-act=\"${enAct}\" data-res=\"${esc(cur.name)}\">${enIc}${esc(enLbl)}</button></div></div>");
    out.append("<div class=\"insp-grid\"><div class=\"kv\"><div class=\"kv-k\">${esc(t('updRun'))}</div><div class=\"kv-v\">${esc(cur.updateStatus)} / ${esc(cur.runtimeStatus)}</div></div>");
    out.append("<div class=\"kv\"><div class=\"kv-k\">${esc(t('buildsLu'))}</div><div class=\"kv-v\">${esc(t('buildsFmt',{b:cur.buildCount||0,lu:cur.liveUpdateCount||0,d:fmtDur(cur.lastDurationMs)}))}</div></div>");
    out.append("<div class=\"kv\"><div class=\"kv-k\">${esc(cur.podName?t('podIp'):t('buildMode'))}</div><div class=\"kv-v copyable\" data-copy=\"${esc(copyVal)}\"><span>${esc(cur.podName?(cur.podName+' ('+(cur.podIP||t('pending'))+')'):(cur.lastBuildMode||'local'))}</span>${copyVal?IC.copy:''}</div></div>");
    out.append("<div class=\"kv\"><div class=\"kv-k\">${esc(t('gen'))}</div><div class=\"kv-v\">${esc(t('genFmt',{c:cur.completedGen||0,p:cur.pendingGen||0}))}</div></div></div>${cur.lastError?`<div class=\"r-err\">${esc(cur.lastError)}</div>`:''}`;}");

    // Incremental log DOM builder (zero full-list innerHTML thrash on poll!)
    out.append("function makeLogRow(l,re){const d=document.createElement('div');d.className='ll lv-'+(l.level||'info');");
    out.append("const ts=document.createElement('span');ts.className='ll-ts';ts.textContent=fmtTs(l.tsMs);");
    out.append("const rb=document.createElement('button');rb.className='ll-res';rb.dataset.res=l.resource||'';rb.textContent=l.resource||'';");
    out.append("const ms=document.createElement('span');ms.className='ll-msg';");
    out.append("if(re){ms.innerHTML=esc(l.line).replace(re,'<mark>$1</mark>');}else{ms.textContent=l.line||'';}");
    out.append("d.append(ts,rb,ms);return d;}");

    out.append("function buildLogRegex(q){return q?new RegExp('('+q.replace(/[.*+?^${}()|[\\]\\\\]/g,'\\\\$&')+')','gi'):null;}");

    out.append("function renderLogs(force){const el=document.getElementById('logs');const q=(document.getElementById('log-filter').value||'').trim();const ql=q.toLowerCase();");
    out.append("const key=sel+'|'+levelF+'|'+ql+'|'+lang;if(!force&&key===lastLogKey)return;lastLogKey=key;");
    out.append("const list=logLines.filter(l=>logMatches(l,ql)).slice(-300);");
    out.append("if(!list.length){renderedEmpty=true;el.innerHTML='<div class=\"empty\">'+esc(t('noLogs'))+'</div>';return;}");
    out.append("renderedEmpty=false;const re=buildLogRegex(q);const frag=document.createDocumentFragment();");
    out.append("for(const l of list)frag.appendChild(makeLogRow(l,re));");
    out.append("el.replaceChildren(frag);");
    out.append("if(follow){el.scrollTop=el.scrollHeight;document.getElementById('jump-btn').classList.remove('show');}}");

    out.append("function appendLogs(newEntries){if(!newEntries.length)return;const q=(document.getElementById('log-filter').value||'').trim();const ql=q.toLowerCase();");
    out.append("const matched=newEntries.filter(l=>logMatches(l,ql));if(!matched.length)return;");
    out.append("const el=document.getElementById('logs');const re=buildLogRegex(q);const frag=document.createDocumentFragment();");
    out.append("for(const l of matched)frag.appendChild(makeLogRow(l,re));");
    out.append("if(renderedEmpty){renderedEmpty=false;el.replaceChildren(frag);}else{el.appendChild(frag);while(el.childNodes.length>400)el.removeChild(el.firstChild);}");
    out.append("if(follow){el.scrollTop=el.scrollHeight;document.getElementById('jump-btn').classList.remove('show');}}");

    out.append("async function refresh(reset){if(inFlight)return;inFlight=true;try{const r=await fetch('/api/v1alpha1/view?after='+lastSeq);if(!r.ok)throw new Error(r.status);const d=await r.json();online=true;state=d;");
    out.append("const added=[];if(d.logs&&d.logs.length){for(const l of d.logs){if(l.seq>lastSeq){logLines.push(l);added.push(l);lastSeq=l.seq;}}if(logLines.length>1500)logLines=logLines.slice(-1000);}");
    out.append("renderHeader();renderResources(false);renderInspector(false);if(reset)renderLogs(true);else appendLogs(added);}");
    out.append("catch(e){online=false;document.getElementById('conn-dot').classList.add('offline');}finally{inFlight=false;}}");

    // Delegated click handlers (never dropped during polling!)
    out.append("document.getElementById('resources').addEventListener('click',e=>{const btn=e.target.closest('button[data-act]');if(btn){e.stopPropagation();runResAction(btn.dataset.act,btn.dataset.res);return;}const card=e.target.closest('.rcard');if(card&&card.dataset.res)selectRes(card.dataset.res);});");
    out.append("document.getElementById('inspector').addEventListener('click',e=>{const btn=e.target.closest('button[data-act]');if(btn){runResAction(btn.dataset.act,btn.dataset.res);return;}const cp=e.target.closest('[data-copy]');if(cp&&cp.dataset.copy)copyText(cp.dataset.copy,t('copied'));});");
    out.append("document.getElementById('logs').addEventListener('click',e=>{const rb=e.target.closest('.ll-res');if(rb&&rb.dataset.res)selectRes(rb.dataset.res);});");

    out.append("document.addEventListener('keydown',e=>{const tag=(e.target&&e.target.tagName)||'';const inInput=tag==='INPUT'||tag==='TEXTAREA';");
    out.append("if(e.key==='Escape'){closeModals();if(inInput){e.target.blur();}return;}");
    out.append("if(inInput)return;");
    out.append("if(e.key==='/'){e.preventDefault();document.getElementById('filter').focus();}");
    out.append("else if(e.key==='r'&&sel){runResAction('trigger',sel);}");
    out.append("else if(e.key==='j'||e.key==='k'){const rs=state.resources||[];if(!rs.length)return;const idx=rs.findIndex(x=>x.name===sel);const next=e.key==='j'?((idx+1)%rs.length):((idx<=0?rs.length:idx)-1);selectRes(rs[next].name);}});");

    web_dashboard_k3s::append_k3s_script(out);
    web_dashboard_ci::append_ci_script(out);
    out.append("window.addEventListener('resize',()=>{syncSeg('status-seg','status-pill','data-sf',statusF);syncSeg('level-seg','level-pill','data-lv',levelF);});");
    out.append("(function init(){let th='light',lg=detectSysLang(),vm='dev';try{th=localStorage.getItem('kui-theme')||(matchMedia('(prefers-color-scheme:dark)').matches?'dark':'light');lg=localStorage.getItem('kui-lang')||lg;vm=localStorage.getItem('kact-view')||'dev';}catch(e){}");
    out.append("applyTheme(th);applyLang(lg);setAppMode(vm);if(vm==='dev')refresh(true);setInterval(()=>{if(appMode==='dev')refresh(false);},900);setInterval(()=>{if(appMode==='k3s'&&!k3sAbort&&!document.querySelector('.modal-backdrop.open'))k3sFetchActive(false);},10000);setInterval(()=>{if(appMode==='ci'&&!ciAbort&&!document.querySelector('.modal-backdrop.open')){const hasRun=ciOverview&&ciOverview.stats&&ciOverview.stats.running>0;if(hasRun||ciTab==='runs')ciFetchActive(false);}},1500);})();");
    out.append("</script></body></html>");
}

fn render_html(out: u8[>..]&) {
    out.clear();
    out.append("<!DOCTYPE html><html lang=\"en\" data-theme=\"light\"><head><meta charset=\"utf-8\">");
    out.append("<meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">");
    out.append("<title>kact dev dashboard</title>");
    append_kui_styles(out);
    append_kui_markup(out);
    append_kui_script(out);
}
