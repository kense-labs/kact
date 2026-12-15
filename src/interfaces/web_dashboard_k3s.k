// Pod inspection dialogs and shared resource styles for the development dashboard.

namespace web_dashboard_k3s;

import std;
import .kui_web;

fn append_k3s_styles(out: u8[>..]&) {
    out.append(".kui-select{flex:1;min-width:0;height:28px;padding:0 26px 0 9px;border-radius:var(--radius);border:1px solid var(--border);background:var(--surface) url(\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='12' height='12' viewBox='0 0 16 16' fill='none' stroke='%2371717a' stroke-width='1.7' stroke-linecap='round' stroke-linejoin='round'%3E%3Cpath d='M4.5 6.5L8 10l3.5-3.5'/%3E%3C/svg%3E\") no-repeat right 8px center;color:var(--ink);font:500 12px/1 var(--font);cursor:pointer;appearance:none;-webkit-appearance:none;box-shadow:var(--shadow-xs);transition:border-color var(--m-snappy) var(--ease)}");
    out.append(".kui-select:hover{border-color:var(--border-strong)}");
    out.append(".kui-select:focus{outline:none;border-color:var(--accent)}");
    out.append(".k3s-cnt{font-family:var(--mono);font-size:11px;font-variant-numeric:tabular-nums;color:var(--muted);padding:0 5px;border-radius:var(--radius-full);background:var(--surface-muted)}");

    // Shared Main Stage & Filter Pills
    out.append(".k3s-main{flex:1;display:flex;flex-direction:column;min-width:0;min-height:0;background:var(--bg)}");
    out.append(".k3s-bar{min-height:48px;padding:8px 20px;border-bottom:1px solid var(--border);background:var(--surface);display:flex;align-items:center;justify-content:space-between;gap:10px;flex-wrap:wrap}");
    out.append(".k3s-bar-l,.k3s-bar-r{display:flex;align-items:center;gap:8px;flex-wrap:wrap;min-width:0}");
    out.append(".k3s-h{font-size:15px;font-weight:500;letter-spacing:-0.025em}");
    out.append(".k3s-body{flex:1;overflow-y:auto;padding:20px;display:flex;flex-direction:column;gap:16px;min-height:0}");
    out.append(".k3s-body>*{flex-shrink:0}");
    out.append(".pill-strip{display:inline-flex;align-items:center;gap:5px;flex-wrap:wrap}");
    out.append(".pill-btn{height:26px;padding:0 10px;border-radius:var(--radius-full);border:1px solid var(--border);background:var(--surface);color:var(--text-secondary);font-size:12px;font-weight:500;font-variant-numeric:tabular-nums;box-shadow:var(--shadow-xs);transition:border-color var(--m-snappy) var(--ease),background-color var(--m-snappy) var(--ease),color var(--m-snappy) var(--ease)}");
    out.append(".pill-btn:hover{border-color:var(--border-strong);color:var(--ink)}");
    out.append(".pill-btn.active{background:var(--accent);color:var(--accent-ink);border-color:var(--accent)}");
    out.append("html[data-theme=\"dark\"] .pill-btn.active{background:rgba(255,255,255,.16);color:#ffffff;border-color:rgba(255,255,255,.32)}");

    // Shared Cards & Data Tables
    out.append(".k3s-card{border:1px solid var(--border);border-radius:var(--radius);background:var(--surface);box-shadow:var(--shadow-xs);overflow:hidden}");
    out.append(".k3s-card-h{padding:11px 16px;border-bottom:1px solid var(--border);display:flex;align-items:center;justify-content:space-between;gap:8px;flex-wrap:wrap}");
    out.append(".k3s-card-title{font-size:13px;font-weight:500;letter-spacing:-0.01em;display:inline-flex;align-items:center;gap:7px;color:var(--ink)}");
    out.append(".k3s-card-title svg{color:var(--muted)}");
    out.append(".k3s-card-b{padding:14px 16px}");

    out.append(".k3s-tbl-wrap{overflow-x:auto;border:1px solid var(--border);border-radius:var(--radius);background:var(--surface);box-shadow:var(--shadow-xs)}");
    out.append(".k3s-tbl{width:100%;border-collapse:collapse;font-size:12.5px}");
    out.append(".k3s-tbl th{position:sticky;top:0;z-index:1;text-align:left;padding:9px 14px;font-size:11.5px;font-weight:500;color:var(--muted);background:var(--bg);border-bottom:1px solid var(--border);white-space:nowrap}");
    out.append(".k3s-tbl td{padding:10px 14px;border-bottom:1px solid var(--hairline);vertical-align:middle;color:var(--ink)}");
    out.append(".k3s-tbl:has(.row-acts) th:last-child,.k3s-tbl:has(.row-acts) td:last-child{position:sticky;right:0;z-index:2;background:var(--surface);border-left:1px solid var(--hairline);box-shadow:-8px 0 14px -6px rgba(0,0,0,.13)}");
    out.append(".k3s-tbl:has(.row-acts) th:last-child{z-index:3;background:var(--bg);border-left:1px solid var(--border)}");
    out.append("html[data-theme=\"dark\"] .k3s-tbl:has(.row-acts) th:last-child,html[data-theme=\"dark\"] .k3s-tbl:has(.row-acts) td:last-child{box-shadow:-8px 0 14px -4px rgba(0,0,0,.55)}");
    out.append(".k3s-tbl tr:last-child td{border-bottom:0}");
    out.append(".k3s-tbl tr:hover td{background:color-mix(in srgb,var(--ink) 2.6%,transparent)}.k3s-tbl:has(.row-acts) tr:hover td:last-child{background:color-mix(in srgb,var(--ink) 3%,var(--surface))}");
    out.append(".mono{font-family:var(--mono);font-size:11.5px;font-variant-numeric:tabular-nums}");
    out.append(".row-acts{display:inline-flex;align-items:center;gap:4px;flex-wrap:wrap}");
    out.append(".k3s-tbl .row-acts{flex-wrap:nowrap;white-space:nowrap}");
    out.append(".k3s-pre{margin:0;padding:12px 14px;background:var(--bg);color:var(--log-ink);font:400 12px/1.6 var(--mono);white-space:pre-wrap;word-break:break-word;max-height:min(62vh,540px);overflow:auto;border-radius:6px;border:1px solid var(--border)}");
    out.append(".k3s-pre.nowrap{white-space:pre;overflow-x:auto}");
    out.append(".k3s-form{display:flex;align-items:flex-end;gap:8px;flex-wrap:wrap}");
    out.append(".k3s-form .kui-input{width:auto;min-width:140px;height:30px;padding:0 10px;font-size:12px}");
    out.append(".pill-kv{display:inline-flex;align-items:center;gap:4px;padding:2px 7px;border-radius:5px;border:1px solid var(--border);background:var(--bg);font-family:var(--mono);font-size:11px;color:var(--text-secondary);cursor:pointer;max-width:100%;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}");
    out.append(".pill-kv:hover{border-color:var(--accent);color:var(--ink)}");
    out.append(".modal.wide{width:min(920px,92vw)}");
    out.append(".tpl-row{display:flex;align-items:center;gap:6px;flex-wrap:wrap}");
    out.append(".k3s-logs-bar{display:flex;align-items:center;justify-content:space-between;gap:8px;flex-wrap:wrap}");
    out.append("@media(max-width:1280px){.k3s-tbl th,.k3s-tbl td{padding:8px 10px}}");
    out.append("@media(max-width:1180px){.k3s-tbl .row-acts .kui-btn.sm{padding:0 6px;font-size:11.5px;gap:3px}.k3s-card-h .row-acts .kui-btn.sm{padding:0 7px;font-size:11.5px}}");
}

fn append_k3s_markup(out: u8[>..]&) {
    // Shared Pod Logs Modal (used by Dev K8s resources & CI Ephemeral Runner Pods)
    out.append("<div class=\"modal-backdrop\" id=\"k3s-logs-modal\" onclick=\"if(event.target===this)closeModalEl('k3s-logs-modal')\">");
    out.append("<div class=\"modal wide\" role=\"dialog\" aria-modal=\"true\" aria-labelledby=\"k3s-logs-h\">");
    out.append("<div class=\"modal-h\"><h2 id=\"k3s-logs-h\">Pod logs</h2><div class=\"lb-right\">");
    out.append("<select class=\"kui-select\" id=\"k3s-logs-ctr\" aria-label=\"Container\" style=\"width:138px;display:none\" onchange=\"k3sReloadPodLogs(true)\"></select>");
    out.append("<select class=\"kui-select\" id=\"k3s-logs-tail\" aria-label=\"Tail lines\" style=\"width:104px\" onchange=\"k3sReloadPodLogs(true)\"><option value=\"100\">100 lines</option><option value=\"200\" selected>200 lines</option><option value=\"500\">500 lines</option><option value=\"1000\">1000 lines</option></select>");
    out.append(kui_web::ghost); out.append(" class=\"kui-btn sm ghost icon\" onclick=\"closeModalEl('k3s-logs-modal')\" data-i18n-aria=\"close\" aria-label=\"Close\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.7\" stroke-linecap=\"round\"><path d=\"M4 4l8 8M12 4l-8 8\"/></svg></button>");
    out.append("</div></div>");
    out.append("<div class=\"k3s-logs-bar\"><div class=\"lb-left\" style=\"flex-wrap:wrap\">");
    out.append(kui_web::ghost); out.append(" class=\"icon-tog\" role=\"switch\" id=\"k3s-logs-live\" aria-checked=\"false\" onclick=\"k3sTogglePodLogsLive()\"><span data-i18n=\"liveTail\">Live</span></button>");
    out.append(kui_web::ghost); out.append(" class=\"icon-tog\" role=\"switch\" id=\"k3s-logs-err\" aria-checked=\"false\" onclick=\"k3sTogglePodLogsErr()\"><span data-i18n=\"errorsOnly\">Errors</span></button>");
    out.append(kui_web::ghost); out.append(" class=\"icon-tog\" role=\"switch\" id=\"k3s-logs-prev\" aria-checked=\"false\" onclick=\"k3sTogglePodLogsOpt('prev')\"><span data-i18n=\"prevLogs\">Previous</span></button>");
    out.append(kui_web::ghost); out.append(" class=\"icon-tog\" role=\"switch\" id=\"k3s-logs-ts\" aria-checked=\"false\" onclick=\"k3sTogglePodLogsOpt('ts')\"><span data-i18n=\"timestamps\">Time</span></button>");
    out.append(kui_web::ghost); out.append(" class=\"icon-tog\" role=\"switch\" id=\"k3s-logs-wrap\" aria-checked=\"true\" onclick=\"k3sTogglePodLogsWrap()\"><span data-i18n=\"wrap\">Wrap</span></button>");
    out.append("</div><div class=\"lb-right\">");
    out.append(kui_web::secondary); out.append(" class=\"kui-btn sm icon\" id=\"k3s-logs-ref-btn\" onclick=\"k3sReloadPodLogs(false)\" data-i18n-aria=\"refresh\" title=\"Refresh\" aria-label=\"Refresh\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M13.5 8a5.5 5.5 0 1 1-1.4-3.7M13.5 3v2.8h-2.8\"/></svg></button>");
    out.append(kui_web::secondary); out.append(" class=\"kui-btn sm icon\" id=\"k3s-logs-cp-btn\" onclick=\"copyText(stripAnsi(k3sPodLogsRaw),t('copied'),this)\" data-i18n-aria=\"copy\" title=\"Copy\" aria-label=\"Copy\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><rect x=\"5.5\" y=\"5.5\" width=\"8\" height=\"8\" rx=\"1.5\"/><path d=\"M10.5 5.5V4A1.5 1.5 0 0 0 9 2.5H4A1.5 1.5 0 0 0 2.5 4v5A1.5 1.5 0 0 0 4 10.5h1.5\"/></svg></button>");
    out.append(kui_web::secondary); out.append(" class=\"kui-btn sm icon\" id=\"k3s-logs-dl-btn\" onclick=\"k3sDownloadPodLogs()\" data-i18n-aria=\"download\" title=\"Export\" aria-label=\"Export\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M8 2.5v8M4.8 7.5L8 10.7l3.2-3.2M2.5 13h11\"/></svg></button>");
    out.append("</div></div>");
    out.append("<div style=\"display:flex;align-items:center;gap:8px\"><div class=\"search-wrap\" style=\"flex:1\"><svg class=\"search-ic\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.6\"><circle cx=\"7\" cy=\"7\" r=\"4.8\"/><path d=\"M10.7 10.7L14 14\" stroke-linecap=\"round\"/></svg>"); out.append(kui_web::search); out.append(" class=\"kui-input log-search\" id=\"k3s-logs-q\" data-i18n-ph=\"searchLogs\" placeholder=\"Search logs\" aria-label=\"Search logs\" oninput=\"syncSearchClr(this);k3sRenderPodLogs(false)\">"); out.append(kui_web::ghost); out.append(" class=\"search-clr\" onclick=\"clearSearchInput('k3s-logs-q',()=>k3sRenderPodLogs(false))\" data-i18n-aria=\"clearSearch\" aria-label=\"Clear search\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.7\" stroke-linecap=\"round\"><path d=\"M4.5 4.5l7 7M11.5 4.5l-7 7\"/></svg></button></div><span class=\"log-cnt\" id=\"k3s-logs-cnt\">0 lines</span></div>");
    out.append("<div style=\"position:relative;display:flex;flex-direction:column;min-height:0\"><pre class=\"k3s-pre\" id=\"k3s-logs-pre\" style=\"min-height:340px\" onscroll=\"k3sOnPodLogScroll()\"></pre>"); out.append(kui_web::primary); out.append(" class=\"kui-btn sm primary jump-btn\" id=\"k3s-logs-jump\" onclick=\"k3sJumpPodLogs()\" data-i18n=\"jumpBottom\">Jump to bottom</button></div>");
    out.append("<div class=\"modal-foot\">"); out.append(kui_web::secondary); out.append(" class=\"kui-btn\" onclick=\"closeModalEl('k3s-logs-modal')\"><span data-i18n=\"close\">Close</span></button></div>");
    out.append("</div></div>");

    // Shared Pod Exec Modal
    out.append("<div class=\"modal-backdrop\" id=\"k3s-exec-modal\" onclick=\"if(event.target===this)closeModalEl('k3s-exec-modal')\">");
    out.append("<div class=\"modal wide\" role=\"dialog\" aria-modal=\"true\" aria-labelledby=\"k3s-exec-h\">");
    out.append("<div class=\"modal-h\"><h2 id=\"k3s-exec-h\">Pod exec</h2><div class=\"lb-right\"><select class=\"kui-select\" id=\"k3s-exec-ctr\" aria-label=\"Container\" style=\"width:138px;display:none\"></select><span class=\"chip\" id=\"k3s-exec-rc\" style=\"display:none\"></span>"); out.append(kui_web::secondary); out.append(" class=\"kui-btn sm icon\" onclick=\"copyText(document.getElementById('k3s-exec-pre').textContent,t('copied'),this)\" data-i18n-aria=\"copy\" title=\"Copy\" aria-label=\"Copy\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><rect x=\"5.5\" y=\"5.5\" width=\"8\" height=\"8\" rx=\"1.5\"/><path d=\"M10.5 5.5V4A1.5 1.5 0 0 0 9 2.5H4A1.5 1.5 0 0 0 2.5 4v5A1.5 1.5 0 0 0 4 10.5h1.5\"/></svg></button>"); out.append(kui_web::ghost); out.append(" class=\"kui-btn sm ghost icon\" onclick=\"closeModalEl('k3s-exec-modal')\" data-i18n-aria=\"close\" aria-label=\"Close\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.7\" stroke-linecap=\"round\"><path d=\"M4 4l8 8M12 4l-8 8\"/></svg></button></div></div>");
    out.append("<div class=\"tpl-row\" id=\"k3s-exec-presets\">");
    out.append(kui_web::secondary); out.append(" class=\"kui-btn sm\" onclick=\"k3sRunExecPreset('id && uname -a')\">id</button>");
    out.append(kui_web::secondary); out.append(" class=\"kui-btn sm\" onclick=\"k3sRunExecPreset('env | sort')\">env</button>");
    out.append(kui_web::secondary); out.append(" class=\"kui-btn sm\" onclick=\"k3sRunExecPreset('ls -la')\">ls -la</button>");
    out.append(kui_web::secondary); out.append(" class=\"kui-btn sm\" onclick=\"k3sRunExecPreset('ps aux')\">ps aux</button>");
    out.append(kui_web::secondary); out.append(" class=\"kui-btn sm\" onclick=\"k3sRunExecPreset('df -h')\">df -h</button>");
    out.append(kui_web::secondary); out.append(" class=\"kui-btn sm\" onclick=\"k3sRunExecPreset('cat /etc/resolv.conf')\">resolv.conf</button>");
    out.append("</div>");
    out.append("<div class=\"k3s-form\">"); out.append(kui_web::field); out.append(" class=\"kui-input mono\" id=\"k3s-exec-in\" aria-label=\"Command\" style=\"flex:1\" data-i18n-ph=\"k3sExecPh\" placeholder=\"sh -c command (↑/↓ history)\" onkeydown=\"k3sExecKey(event)\">");
    out.append(kui_web::primary); out.append(" class=\"kui-btn sm primary\" id=\"k3s-exec-btn\" onclick=\"k3sSubmitExec()\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.6\" stroke-linejoin=\"round\"><path d=\"M5 3.5L12.5 8 5 12.5V3.5z\"/></svg><span data-i18n=\"run\">Run</span></button>");
    out.append(kui_web::secondary); out.append(" class=\"kui-btn sm\" onclick=\"k3sExecTranscript='';document.getElementById('k3s-exec-pre').textContent='';document.getElementById('k3s-exec-rc').style.display='none'\"><span data-i18n=\"clear\">Clear</span></button></div>");
    out.append("<pre class=\"k3s-pre\" id=\"k3s-exec-pre\" style=\"min-height:280px\"></pre>");
    out.append("<div class=\"modal-foot\">"); out.append(kui_web::secondary); out.append(" class=\"kui-btn\" onclick=\"closeModalEl('k3s-exec-modal')\"><span data-i18n=\"close\">Close</span></button></div>");
    out.append("</div></div>");

    // Shared Code / YAML / Diagnostics Inspector Modal
    out.append("<div class=\"modal-backdrop\" id=\"k3s-json-modal\" onclick=\"if(event.target===this)closeModalEl('k3s-json-modal')\">");
    out.append("<div class=\"modal wide\" tabindex=\"-1\" style=\"outline:none\" role=\"dialog\" aria-modal=\"true\" aria-labelledby=\"k3s-json-h\">");
    out.append("<div class=\"modal-h\"><h2 id=\"k3s-json-h\">Inspect</h2><div class=\"lb-right\"><span class=\"chip mono\" id=\"k3s-json-lang\" style=\"display:none;font-size:10.5px\"></span>"); out.append(kui_web::ghost); out.append(" class=\"kui-btn sm ghost icon\" onclick=\"closeModalEl('k3s-json-modal')\" data-i18n-aria=\"close\" aria-label=\"Close\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.7\" stroke-linecap=\"round\"><path d=\"M4 4l8 8M12 4l-8 8\"/></svg></button></div></div>");
    out.append("<pre class=\"k3s-pre nowrap kui-code\" id=\"k3s-json-pre\" style=\"min-height:260px;padding:12px 14px 16px\"></pre>");
    out.append("<div class=\"modal-foot\">"); out.append(kui_web::secondary); out.append(" class=\"kui-btn\" onclick=\"copyText(document.getElementById('k3s-json-pre').textContent,t('copied'),this)\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><rect x=\"5.5\" y=\"5.5\" width=\"8\" height=\"8\" rx=\"1.5\"/><path d=\"M10.5 5.5V4A1.5 1.5 0 0 0 9 2.5H4A1.5 1.5 0 0 0 2.5 4v5A1.5 1.5 0 0 0 4 10.5h1.5\"/></svg><span data-i18n=\"copy\">Copy</span></button>"); out.append(kui_web::secondary); out.append(" class=\"kui-btn\" onclick=\"downloadText((document.getElementById('k3s-json-h').textContent||'export').replace(/[^A-Za-z0-9._-]+/g,'_'),document.getElementById('k3s-json-pre').textContent)\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M8 2.5v8M4.8 7.5L8 10.7l3.2-3.2M2.5 13h11\"/></svg><span data-i18n=\"download\">Export</span></button>"); out.append(kui_web::secondary); out.append(" class=\"kui-btn\" onclick=\"closeModalEl('k3s-json-modal')\"><span data-i18n=\"close\">Close</span></button></div>");
    out.append("</div></div>");
}

fn append_k3s_script(out: u8[>..]&) {
    out.append("Object.assign(IC,{");
    out.append("srv:'<svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><rect x=\"2\" y=\"2.5\" width=\"12\" height=\"4.5\" rx=\"1\"/><rect x=\"2\" y=\"9\" width=\"12\" height=\"4.5\" rx=\"1\"/><circle cx=\"4.8\" cy=\"4.75\" r=\".6\" fill=\"currentColor\"/><circle cx=\"4.8\" cy=\"11.25\" r=\".6\" fill=\"currentColor\"/></svg>',");
    out.append("grid:'<svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linejoin=\"round\"><rect x=\"2.5\" y=\"2.5\" width=\"4.5\" height=\"4.5\" rx=\"1\"/><rect x=\"9\" y=\"2.5\" width=\"4.5\" height=\"4.5\" rx=\"1\"/><rect x=\"2.5\" y=\"9\" width=\"4.5\" height=\"4.5\" rx=\"1\"/><rect x=\"9\" y=\"9\" width=\"4.5\" height=\"4.5\" rx=\"1\"/></svg>',");
    out.append("file:'<svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linejoin=\"round\"><path d=\"M4 2.5h5.2L12.5 5.8V13.5H4V2.5z\"/><path d=\"M9 2.5v3.5h3.5\"/></svg>',");
    out.append("eye:'<svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M1.8 8S4.2 3.8 8 3.8 14.2 8 14.2 8 11.8 12.2 8 12.2 1.8 8 1.8 8z\"/><circle cx=\"8\" cy=\"8\" r=\"1.8\"/></svg>',");
    out.append("trash:'<svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M2.5 4.5h11M6 4.5V3a1 1 0 0 1 1-1h2a1 1 0 0 1 1 1v1.5M4 4.5l.7 8.2a1.3 1.3 0 0 0 1.3 1.3h4a1.3 1.3 0 0 0 1.3-1.3L12 4.5\"/></svg>',");
    out.append("code:'<svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M5.5 4.5L2 8l3.5 3.5M10.5 4.5L14 8l-3.5 3.5M9 3.5L7 12.5\"/></svg>',");
    out.append("heart:'<svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M2 8.5h2.8l1.6-4 2.4 7 1.6-3H14\"/></svg>'");
    out.append("});");

    out.append("Object.assign(I18N.en,{");
    out.append("modeDev:'Dev',refresh:'Refresh',close:'Close',run:'Run',create:'Create',loading:'Loading...',");
    out.append("k3sConnected:'Connected',k3sOffline:'Disconnected',logs:'Logs',exec:'Exec',del:'Delete',confirmDel:'Delete {k} \"{n}\"?',");
    out.append("colName:'Name',colActions:'Actions',colPhase:'Phase',colIp:'IP',colImage:'Image',");
    out.append("liveTail:'Live',prevLogs:'Previous',linesFmt:'{n} lines',k3sNoLogs:'(no logs)',k3sExecPh:'sh -c command (↑/↓ history)',k3sLoadErr:'Failed to load',");
    out.append("phRunning:'Running',phPending:'Pending',phSucceeded:'Succeeded',phFailed:'Failed',deletedFmt:'Deleted {n}'");
    out.append("});");

    out.append("Object.assign(I18N.zh,{");
    out.append("modeDev:'开发',refresh:'刷新',close:'关闭',run:'执行',create:'创建',loading:'加载中...',");
    out.append("k3sConnected:'已连接',k3sOffline:'未连接',logs:'日志',exec:'命令',del:'删除',confirmDel:'确认删除 {k} \"{n}\"？',");
    out.append("colName:'名称',colActions:'操作',colPhase:'阶段',colIp:'IP 地址',colImage:'镜像',");
    out.append("liveTail:'实时跟踪',prevLogs:'上一次容器',linesFmt:'{n} 行',k3sNoLogs:'（暂无日志）',k3sExecPh:'输入 sh -c 命令（↑/↓ 切换历史）',k3sLoadErr:'加载失败',");
    out.append("phRunning:'运行中',phPending:'等待中',phSucceeded:'已完成',phFailed:'失败',deletedFmt:'已删除 {n}'");
    out.append("});");

    out.append("let k3sPodTarget={ns:'',name:'',containers:[],selectedCtr:''},k3sPodLogsRaw='',k3sPodLogsLive=false,k3sPodLogsTimer=0,k3sPodLogsGen=0,k3sPodLogsAbort=null,k3sPodLogsInFlight=false,k3sPodLogsPrev=false,k3sPodLogsTs=false,k3sPodLogsWrap=true,k3sPodLogsErr=false,k3sPodLogsUnread=0,k3sPodLogsLastLines=[],k3sPodLogsLastRenderKey='',k3sExecHist=[],k3sExecIdx=-1,k3sExecDraft='',k3sExecBusy=false,k3sExecTranscript='';");

    out.append("function k3sItemsOf(obj){return (obj&&Array.isArray(obj.items))?obj.items:[];}");
    out.append("async function k3sPost(path,payload){try{const r=await fetch('/api/k3s/'+path,{method:'POST',headers:{'Content-Type':'application/json','X-Kact-Control':'1'},body:JSON.stringify(payload||{})});const tx=await r.text();let d=null;try{d=tx?JSON.parse(tx):null;}catch(e){}if(!r.ok)return {ok:false,error:(d&&(d.error||d.stderr))||('HTTP '+r.status)};return d||{ok:true};}catch(e){return {ok:false,error:t('apiUnavail')};}}");
    out.append("function k3sLocalizedPhase(ph){if(ph==='Running')return t('phRunning');if(ph==='Pending')return t('phPending');if(ph==='Succeeded')return t('phSucceeded');if(ph==='Failed')return t('phFailed');return ph||'--';}");
    out.append("function valOf(id){const el=document.getElementById(id);return el?el.value.trim():'';}");
    out.append("function k3sSetJsonCode(txt,langHint){const pre=document.getElementById('k3s-json-pre'),chip=document.getElementById('k3s-json-lang');if(!pre)return;const s=String(txt==null?'':txt);const hl=kuiHighlightCode(s,langHint||'',true);pre.innerHTML=hl.html;if(chip){const show=(hl.lang&&hl.lang!=='text');chip.style.display=show?'inline-flex':'none';if(show)chip.textContent=hl.lang.toUpperCase();}}");
    out.append("function k3sShowJson(title,txt,langHint){document.getElementById('k3s-json-h').textContent=title;k3sSetJsonCode(txt,langHint||title);openModalEl('k3s-json-modal','.modal');}");

    // Lazy container discovery so Dev K8s multi-container pods work without full K3s overview
    out.append("async function k3sLazyFetchPodCtrs(ns,name,includeInit,selectId,selectedCtr){try{const r=await fetch('/api/k3s/resources?kind=pods&ns='+encodeURIComponent(ns||'default'));if(!r.ok)return;const d=await r.json();const pods=k3sItemsOf(d&&d.data);const p=pods.find(x=>(x.metadata&&x.metadata.name)===name);if(!p||k3sPodTarget.name!==name||k3sPodTarget.ns!==ns)return;const cs=(p.spec&&p.spec.containers)||[];const ics=includeInit?((p.spec&&p.spec.initContainers)||[]):[];const ctrs=cs.concat(ics).map(c=>c.name).filter(Boolean);if(ctrs.length<=1)return;k3sPodTarget.containers=ctrs;const el=document.getElementById(selectId);if(!el)return;el.style.display='inline-block';el.innerHTML=ctrs.map(c=>`<option value=\"${esc(c)}\">${esc(c)}</option>`).join('');if(selectedCtr&&ctrs.includes(selectedCtr))el.value=selectedCtr;if(typeof kuiSyncSelect==='function')kuiSyncSelect(el);}catch(e){}}");

    out.append("function k3sDownloadPodLogs(){const ctrEl=document.getElementById('k3s-logs-ctr');const ctr=(ctrEl&&ctrEl.style.display!=='none'&&ctrEl.value)?('-'+ctrEl.value):'';downloadText((k3sPodTarget.name||'pod')+ctr+'.log',stripAnsi(k3sPodLogsRaw));}");
    out.append("function k3sSyncPodLogsI18n(){const sel=document.getElementById('k3s-logs-tail');if(sel){[...sel.options].forEach(o=>{o.textContent=t('linesFmt',{n:o.value});});if(typeof kuiSyncSelect==='function')kuiSyncSelect(sel);}[['k3s-logs-ref-btn','refresh'],['k3s-logs-cp-btn','copy'],['k3s-logs-dl-btn','download']].forEach(([id,k])=>{const el=document.getElementById(id);if(el){el.title=t(k);el.setAttribute('aria-label',t(k));}});}");
    out.append("function k3sStopPodLogsTail(){if(k3sPodLogsTimer){clearInterval(k3sPodLogsTimer);k3sPodLogsTimer=0;}if(k3sPodLogsAbort){try{k3sPodLogsAbort.abort()}catch(e){}k3sPodLogsAbort=null;}k3sPodLogsInFlight=false;k3sPodLogsLive=false;const sw=document.getElementById('k3s-logs-live');if(sw)sw.setAttribute('aria-checked','false');}");
    out.append("function k3sTogglePodLogsLive(){k3sPodLogsLive=!k3sPodLogsLive;const sw=document.getElementById('k3s-logs-live');if(sw)sw.setAttribute('aria-checked',k3sPodLogsLive?'true':'false');if(k3sPodLogsTimer){clearInterval(k3sPodLogsTimer);k3sPodLogsTimer=0;}if(k3sPodLogsLive){k3sReloadPodLogs(false);k3sPodLogsTimer=setInterval(()=>{if(document.hidden)return;if(document.getElementById('k3s-logs-modal').classList.contains('open'))k3sReloadPodLogs(false);else k3sStopPodLogsTail();},2000);}}");
    out.append("function k3sTogglePodLogsOpt(which){if(which==='prev'){k3sPodLogsPrev=!k3sPodLogsPrev;document.getElementById('k3s-logs-prev').setAttribute('aria-checked',k3sPodLogsPrev?'true':'false');}else{k3sPodLogsTs=!k3sPodLogsTs;document.getElementById('k3s-logs-ts').setAttribute('aria-checked',k3sPodLogsTs?'true':'false');}k3sReloadPodLogs(true);}");
    out.append("function k3sTogglePodLogsWrap(){k3sPodLogsWrap=!k3sPodLogsWrap;document.getElementById('k3s-logs-wrap').setAttribute('aria-checked',k3sPodLogsWrap?'true':'false');document.getElementById('k3s-logs-pre').classList.toggle('nowrap',!k3sPodLogsWrap);}");
    out.append("function k3sTogglePodLogsErr(){k3sPodLogsErr=!k3sPodLogsErr;const sw=document.getElementById('k3s-logs-err');if(sw)sw.setAttribute('aria-checked',k3sPodLogsErr?'true':'false');k3sRenderPodLogs(false);}");
    out.append("function k3sOnPodLogScroll(){const pre=document.getElementById('k3s-logs-pre');const jb=document.getElementById('k3s-logs-jump');if(!pre||!jb)return;const near=pre.scrollHeight-pre.scrollTop-pre.clientHeight<40;jb.classList.toggle('show',!near);if(near){k3sPodLogsUnread=0;jb.textContent=t('jumpBottom');}}");
    out.append("function k3sJumpPodLogs(){const pre=document.getElementById('k3s-logs-pre');const jb=document.getElementById('k3s-logs-jump');if(pre)pre.scrollTop=pre.scrollHeight;k3sPodLogsUnread=0;if(jb){jb.textContent=t('jumpBottom');jb.classList.remove('show');}}");
    out.append("function k3sCountNewLines(prev,curr){if(!prev.length||!curr.length)return curr.length;if(prev.length===curr.length&&prev[prev.length-1]===curr[curr.length-1]&&prev[0]===curr[0])return 0;const maxOv=Math.min(prev.length,curr.length);for(let ov=maxOv;ov>0;ov--){let match=true;for(let i=0;i<ov;i++){if(prev[prev.length-ov+i]!==curr[i]){match=false;break;}}if(match)return curr.length-ov;}return curr.length;}");
    out.append("async function k3sOpenPodLogs(ns,name,containers,selectedCtr){k3sStopPodLogsTail();const ctrs=(Array.isArray(containers)&&containers.length)?containers:[];k3sPodTarget={ns,name,containers:ctrs,selectedCtr:selectedCtr||''};k3sPodLogsRaw='';k3sPodLogsPrev=false;k3sPodLogsTs=false;k3sPodLogsErr=false;k3sPodLogsUnread=0;k3sPodLogsLastLines=[];k3sPodLogsLastRenderKey='';");
    out.append("['k3s-logs-prev','k3s-logs-ts','k3s-logs-err'].forEach(id=>{const el=document.getElementById(id);if(el)el.setAttribute('aria-checked','false');});");
    out.append("const jb=document.getElementById('k3s-logs-jump');if(jb){jb.textContent=t('jumpBottom');jb.classList.remove('show');}");
    out.append("const ctrEl=document.getElementById('k3s-logs-ctr');if(ctrs.length>1){ctrEl.style.display='inline-block';ctrEl.innerHTML=ctrs.map(c=>`<option value=\"${esc(c)}\">${esc(c)}</option>`).join('');if(selectedCtr&&ctrs.includes(selectedCtr))ctrEl.value=selectedCtr;}else{ctrEl.style.display='none';ctrEl.innerHTML='';}if(typeof kuiSyncSelect==='function')kuiSyncSelect(ctrEl);");
    out.append("k3sSyncPodLogsI18n();const lq=document.getElementById('k3s-logs-q');if(lq){lq.value='';syncSearchClr(lq);}document.getElementById('k3s-logs-h').textContent=ns+'/'+name+' · '+t('logs');document.getElementById('k3s-logs-pre').textContent=t('loading');openModalEl('k3s-logs-modal','#k3s-logs-q');if(typeof kuiUpgradeAll==='function')kuiUpgradeAll(document.getElementById('k3s-logs-modal'));if(!ctrs.length)k3sLazyFetchPodCtrs(ns,name,true,'k3s-logs-ctr',selectedCtr);await k3sReloadPodLogs(true);}");
    out.append("function k3sRenderPodLogs(forceBottom){const pre=document.getElementById('k3s-logs-pre');const jb=document.getElementById('k3s-logs-jump');const near=forceBottom||(pre.scrollHeight-pre.scrollTop-pre.clientHeight<40);const q=(document.getElementById('k3s-logs-q').value||'').trim();const ql=q.toLowerCase();const clean=(k3sPodLogsRaw||'').replace(/^\\n+/,'');const rKey=lang+'|'+ql+'|'+(k3sPodLogsErr?1:0)+'|'+clean.length+'|'+clean.slice(-120);");
    out.append("if(!forceBottom&&rKey===k3sPodLogsLastRenderKey)return;k3sPodLogsLastRenderKey=rKey;");
    out.append("const all=clean?clean.split('\\n'):[];const cntEl=document.getElementById('k3s-logs-cnt');");
    out.append("const delta=k3sPodLogsLastLines.length?k3sCountNewLines(k3sPodLogsLastLines,all):0;k3sPodLogsLastLines=all;");
    out.append("const errRe=/\\b(error|failed|panic|fatal|err|warn)\\b/i;const filtered=all.filter(l=>(!k3sPodLogsErr||errRe.test(stripAnsi(l)))&&(!ql||stripAnsi(l).toLowerCase().includes(ql)));");
    out.append("if(!ql&&!k3sPodLogsErr){if(cntEl)cntEl.textContent=t('linesFmt',{n:all.length});pre.innerHTML=clean?linkifyHtml(renderAnsiHtml(clean)):esc(t('k3sNoLogs'));}else{const re=buildLogRegex(q,false);if(cntEl)cntEl.textContent=filtered.length+'/'+all.length;pre.innerHTML=filtered.length?filtered.map(l=>re?highlightRawText(l,re):linkifyHtml(renderAnsiHtml(l))).join('\\n'):esc(t('noMatches'));}");
    out.append("if(near){pre.scrollTop=pre.scrollHeight;k3sPodLogsUnread=0;if(jb){jb.textContent=t('jumpBottom');jb.classList.remove('show');}}else if(delta>0&&jb){k3sPodLogsUnread+=delta;jb.textContent=t('jumpBottom')+' ('+t('unreadFmt',{n:k3sPodLogsUnread})+')';jb.classList.add('show');}}");
    out.append("async function k3sReloadPodLogs(forceBottom){if(k3sPodLogsInFlight&&!forceBottom)return;if(k3sPodLogsAbort){try{k3sPodLogsAbort.abort()}catch(e){}}const ac=new AbortController();k3sPodLogsAbort=ac;k3sPodLogsInFlight=true;const gen=++k3sPodLogsGen;const tail=valOf('k3s-logs-tail')||'200';const ctrEl=document.getElementById('k3s-logs-ctr');const ctr=(ctrEl&&ctrEl.style.display!=='none')?(ctrEl.value||''):(k3sPodTarget.selectedCtr||(k3sPodTarget.containers.length===1?k3sPodTarget.containers[0]:''));");
    out.append("try{const r=await fetch('/api/k3s/pod-logs?ns='+encodeURIComponent(k3sPodTarget.ns)+'&name='+encodeURIComponent(k3sPodTarget.name)+'&tail='+tail+(ctr?('&container='+encodeURIComponent(ctr)):'')+(k3sPodLogsPrev?'&previous=true':'')+(k3sPodLogsTs?'&timestamps=true':''),{signal:ac.signal});const d=await r.json();if(gen!==k3sPodLogsGen)return;k3sPodLogsRaw=d.ok?(d.logs||''):(d.error||d.stderr||t('k3sLoadErr'));k3sRenderPodLogs(!!forceBottom);}catch(e){if(e&&e.name==='AbortError')return;if(gen===k3sPodLogsGen){k3sPodLogsRaw=t('apiUnavail');k3sRenderPodLogs(false);}}finally{if(k3sPodLogsAbort===ac)k3sPodLogsAbort=null;k3sPodLogsInFlight=false;}}");

    out.append("function k3sOpenPodExec(ns,name,containers,selectedCtr){const ctrs=(Array.isArray(containers)&&containers.length)?containers:[];k3sPodTarget={ns,name,containers:ctrs,selectedCtr:selectedCtr||''};k3sExecIdx=k3sExecHist.length;k3sExecDraft='';k3sExecTranscript='';const ce=document.getElementById('k3s-exec-ctr');if(ctrs.length>1){ce.style.display='inline-block';ce.innerHTML=ctrs.map(c=>`<option value=\"${esc(c)}\">${esc(c)}</option>`).join('');if(selectedCtr&&ctrs.includes(selectedCtr))ce.value=selectedCtr;}else{ce.style.display='none';ce.innerHTML='';}if(typeof kuiSyncSelect==='function')kuiSyncSelect(ce);document.getElementById('k3s-exec-rc').style.display='none';document.getElementById('k3s-exec-h').textContent=ns+'/'+name+' · '+t('exec');document.getElementById('k3s-exec-pre').textContent='';openModalEl('k3s-exec-modal','#k3s-exec-in');if(typeof kuiUpgradeAll==='function')kuiUpgradeAll(document.getElementById('k3s-exec-modal'));if(!ctrs.length)k3sLazyFetchPodCtrs(ns,name,false,'k3s-exec-ctr',selectedCtr);}");
    out.append("function k3sRunExecPreset(cmd){if(k3sExecBusy)return;document.getElementById('k3s-exec-in').value=cmd;k3sSubmitExec();}");
    out.append("function k3sExecKey(e){if(e.key==='Enter'){e.preventDefault();k3sSubmitExec();return;}if(e.key==='ArrowUp'&&k3sExecHist.length){e.preventDefault();if(k3sExecIdx===k3sExecHist.length)k3sExecDraft=e.target.value;k3sExecIdx=Math.max(0,k3sExecIdx-1);e.target.value=k3sExecHist[k3sExecIdx]||'';}else if(e.key==='ArrowDown'&&k3sExecHist.length){e.preventDefault();k3sExecIdx=Math.min(k3sExecHist.length,k3sExecIdx+1);e.target.value=k3sExecIdx===k3sExecHist.length?k3sExecDraft:(k3sExecHist[k3sExecIdx]||'');}}");
    out.append("async function k3sSubmitExec(){if(k3sExecBusy)return;const inp=document.getElementById('k3s-exec-in');const cmd=(inp&&inp.value||'').trim();if(!cmd)return;k3sExecBusy=true;const btn=document.getElementById('k3s-exec-btn');if(btn)btn.disabled=true;if(inp)inp.disabled=true;document.querySelectorAll('#k3s-exec-presets button').forEach(b=>b.disabled=true);if(k3sExecHist[k3sExecHist.length-1]!==cmd)k3sExecHist.push(cmd);k3sExecIdx=k3sExecHist.length;k3sExecDraft='';const ce=document.getElementById('k3s-exec-ctr');const container=(ce&&ce.style.display!=='none')?(ce.value||''):(k3sPodTarget.selectedCtr||(k3sPodTarget.containers.length===1?k3sPodTarget.containers[0]:''));const pre=document.getElementById('k3s-exec-pre');const prev=k3sExecTranscript?k3sExecTranscript+'\\n':'';pre.innerHTML=renderAnsiHtml(prev+'$ '+cmd+'\\n...');beginBusy();try{const d=await k3sPost('exec',{ns:k3sPodTarget.ns,name:k3sPodTarget.name,container,cmd});const errTxt=d.stderr||(!d.ok?d.error:'')||'';k3sExecTranscript=prev+'$ '+cmd+'\\n'+(d.stdout||'')+(errTxt?('\\n[stderr]\\n'+errTxt):'');pre.innerHTML=renderAnsiHtml(k3sExecTranscript);pre.scrollTop=pre.scrollHeight;const rcEl=document.getElementById('k3s-exec-rc');if(rcEl){rcEl.style.display='inline-flex';rcEl.className='chip '+(d.ok?'ok':'err');rcEl.textContent=t('exitLbl',{c:(d.exitCode!=null?d.exitCode:1)});}}catch(e){k3sExecTranscript=prev+'$ '+cmd+'\\n[error] '+t('apiUnavail');pre.innerHTML=renderAnsiHtml(k3sExecTranscript);}finally{endBusy();k3sExecBusy=false;if(btn)btn.disabled=false;if(inp){inp.disabled=false;inp.value='';inp.focus();}document.querySelectorAll('#k3s-exec-presets button').forEach(b=>b.disabled=false);}}");
}
