// Interfaces Layer: K3s Control Plane Management Extension for Embedded KUI Dashboard
// Pure B&W KUI design, EN/ZH i18n, Lucide stroke icons, full K3s API + CLI control-plane ops.

namespace web_dashboard_k3s;

import std;

fn append_k3s_styles(out: u8[>..]&) {
    out.append("#k3s-shell{display:none}");
    out.append("body.mode-k3s #dev-shell{display:none}");
    out.append("body.mode-k3s #k3s-shell{display:flex}");
    out.append("body.mode-k3s .dev-only{display:none!important}");

    // K3s Sidebar Navigation
    out.append(".k3s-side{width:248px;flex:0 0 248px;display:flex;flex-direction:column;border-right:1px solid var(--border);background:var(--bg);min-height:0}");
    out.append(".k3s-ns-bar{padding:10px 12px;border-bottom:1px solid var(--hairline);display:flex;align-items:center;gap:6px}");
    out.append(".kui-select{flex:1;min-width:0;height:30px;padding:0 8px;border-radius:var(--radius);border:1px solid var(--border);background:var(--surface);color:var(--ink);font:500 12px/1 var(--font);cursor:pointer}");
    out.append(".kui-select:hover{border-color:var(--border-strong)}");
    out.append(".kui-select:focus{outline:none;border-color:var(--accent)}");
    out.append(".k3s-nav{flex:1;overflow-y:auto;padding:8px 10px 16px;display:flex;flex-direction:column;gap:2px}");
    out.append(".k3s-grp{padding:10px 8px 4px;font-size:11px;font-weight:500;color:var(--muted);letter-spacing:0.02em}");
    out.append(".k3s-item{display:flex;align-items:center;justify-content:space-between;gap:8px;width:100%;height:30px;padding:0 8px;border:1px solid transparent;border-radius:var(--radius);background:transparent;color:var(--text-secondary);font-size:13px;font-weight:400;text-align:left;transition:background-color var(--m-snappy) var(--ease),color var(--m-snappy) var(--ease),border-color var(--m-snappy) var(--ease)}");
    out.append(".k3s-item:hover{background:var(--surface-muted);color:var(--ink)}");
    out.append(".k3s-item.active{background:var(--accent-subtle);border-color:var(--border);color:var(--ink);font-weight:500}");
    out.append(".k3s-item-l{display:inline-flex;align-items:center;gap:7px;min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}");
    out.append(".k3s-cnt{font-family:var(--mono);font-size:11px;color:var(--muted)}");

    // K3s Main Stage
    out.append(".k3s-main{flex:1;display:flex;flex-direction:column;min-width:0;min-height:0;background:var(--bg)}");
    out.append(".k3s-bar{padding:10px 16px;border-bottom:1px solid var(--border);background:var(--surface);display:flex;align-items:center;justify-content:space-between;gap:10px;flex-wrap:wrap}");
    out.append(".k3s-bar-l,.k3s-bar-r{display:flex;align-items:center;gap:8px;flex-wrap:wrap}");
    out.append(".k3s-h{font-size:15px;font-weight:500;letter-spacing:-0.02em}");
    out.append(".k3s-body{flex:1;overflow-y:auto;padding:16px;display:flex;flex-direction:column;gap:14px;min-height:0}");

    // Overview Cards & Tables
    out.append(".k3s-stats{display:grid;grid-template-columns:repeat(auto-fit,minmax(148px,1fr));gap:10px}");
    out.append(".stat-card{padding:12px 14px;border-radius:var(--radius);border:1px solid var(--border);background:var(--surface);cursor:pointer;transition:border-color var(--m-snappy) var(--ease)}");
    out.append(".stat-card:hover{border-color:var(--border-strong)}");
    out.append(".stat-k{font-size:12px;color:var(--muted);display:flex;align-items:center;gap:6px}");
    out.append(".stat-v{margin-top:6px;font-size:22px;font-weight:500;letter-spacing:-0.03em;font-family:var(--mono)}");
    out.append(".stat-sub{margin-top:2px;font-size:11px;color:var(--text-secondary)}");

    out.append(".k3s-card{border:1px solid var(--border);border-radius:var(--radius);background:var(--surface);overflow:hidden}");
    out.append(".k3s-card-h{padding:10px 14px;border-bottom:1px solid var(--hairline);display:flex;align-items:center;justify-content:space-between;gap:8px;flex-wrap:wrap}");
    out.append(".k3s-card-title{font-size:13px;font-weight:500;display:inline-flex;align-items:center;gap:7px}");
    out.append(".k3s-card-b{padding:12px 14px}");

    out.append(".k3s-tbl-wrap{overflow-x:auto;border:1px solid var(--border);border-radius:var(--radius);background:var(--surface)}");
    out.append(".k3s-tbl{width:100%;border-collapse:collapse;font-size:12px}");
    out.append(".k3s-tbl th{text-align:left;padding:9px 12px;font-weight:500;color:var(--muted);background:var(--surface-muted);border-bottom:1px solid var(--border);white-space:nowrap}");
    out.append(".k3s-tbl td{padding:9px 12px;border-bottom:1px solid var(--hairline);vertical-align:middle;color:var(--ink)}");
    out.append(".k3s-tbl tr:last-child td{border-bottom:0}");
    out.append(".k3s-tbl tr:hover td{background:color-mix(in srgb,var(--ink) 2.5%,transparent)}");
    out.append(".mono{font-family:var(--mono);font-size:11.5px}");
    out.append(".row-acts{display:inline-flex;align-items:center;gap:4px;flex-wrap:wrap}");
    out.append(".scale-box{display:inline-flex;align-items:center;gap:4px}");
    out.append(".scale-num{min-width:24px;text-align:center;font-family:var(--mono);font-weight:500}");
    out.append(".k3s-pre{margin:0;padding:12px 14px;background:var(--log-bg);color:var(--log-ink);font:400 12px/1.55 var(--mono);white-space:pre-wrap;word-break:break-word;max-height:420px;overflow:auto;border-radius:6px;border:1px solid var(--hairline)}");
    out.append(".k3s-form{display:flex;align-items:center;gap:8px;flex-wrap:wrap}");
    out.append(".k3s-form .kui-input{width:auto;min-width:140px;height:30px;padding:0 10px;font-size:12px}");
    out.append(".k3s-banner{padding:12px 14px;border-radius:var(--radius);border:1px solid var(--border);background:var(--surface-muted);font-size:13px;color:var(--text-secondary);display:flex;align-items:center;justify-content:space-between;gap:10px;flex-wrap:wrap}");

    // Larger Modals for YAML / Logs / Exec / JSON
    out.append(".modal.wide{width:min(760px,100%)}");
    out.append(".kui-textarea{width:100%;min-height:260px;padding:10px 12px;border-radius:var(--radius);border:1px solid var(--border);background:var(--log-bg);color:var(--log-ink);font:400 12px/1.55 var(--mono);resize:vertical}");
    out.append(".kui-textarea:focus{outline:none;border-color:var(--accent)}");
    out.append(".tpl-row{display:flex;align-items:center;gap:6px;flex-wrap:wrap}");
    out.append("@media(max-width:860px){.k3s-side{width:100%;flex:0 0 210px;border-right:0;border-bottom:1px solid var(--border)}}");
}

fn append_k3s_markup(out: u8[>..]&) {
    out.append("<div class=\"shell\" id=\"k3s-shell\">");
    out.append("<aside class=\"k3s-side\">");
    out.append("<div class=\"k3s-ns-bar\">");
    out.append("<select class=\"kui-select\" id=\"k3s-ns\" onchange=\"k3sSetNs(this.value)\"><option value=\"\" data-i18n=\"allNs\">All namespaces</option></select>");
    out.append("<button class=\"kui-btn sm icon\" data-kui-control id=\"k3s-new-ns-btn\" onclick=\"k3sOpenNsModal()\" title=\"Create namespace\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.8\" stroke-linecap=\"round\"><path d=\"M8 3.2v9.6M3.2 8h9.6\"/></svg></button>");
    out.append("</div>");
    out.append("<nav class=\"k3s-nav\" id=\"k3s-nav\"></nav>");
    out.append("</aside>");

    out.append("<main class=\"k3s-main\">");
    out.append("<div class=\"k3s-bar\">");
    out.append("<div class=\"k3s-bar-l\">");
    out.append("<span class=\"k3s-h\" id=\"k3s-title\">Overview</span>");
    out.append("<span class=\"chip\" id=\"k3s-conn-chip\">--</span>");
    out.append("<span class=\"chip\" id=\"k3s-ver-chip\" style=\"display:none\"></span>");
    out.append("</div>");
    out.append("<div class=\"k3s-bar-r\">");
    out.append("<div class=\"search-wrap log-search-wrap\">");
    out.append("<svg class=\"search-ic\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.6\"><circle cx=\"7\" cy=\"7\" r=\"4.8\"/><path d=\"M10.7 10.7L14 14\" stroke-linecap=\"round\"/></svg>");
    out.append("<input class=\"kui-input log-search\" id=\"k3s-search\" placeholder=\"Filter\" oninput=\"k3sRender()\">");
    out.append("</div>");
    out.append("<button class=\"kui-btn sm primary\" data-kui-control onclick=\"k3sOpenYamlModal('')\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.6\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M8 3v10M3 8h10\"/></svg><span data-i18n=\"applyYaml\">Apply YAML</span></button>");
    out.append("<button class=\"kui-btn sm\" data-kui-control onclick=\"k3sRefresh(true)\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M13.5 8a5.5 5.5 0 1 1-1.4-3.7M13.5 3v2.8h-2.8\"/></svg><span data-i18n=\"refresh\">Refresh</span></button>");
    out.append("</div></div>");
    out.append("<div class=\"k3s-body\" id=\"k3s-body\"></div>");
    out.append("</main></div>");

    // K3s YAML Apply Modal
    out.append("<div class=\"modal-backdrop\" id=\"k3s-yaml-modal\" onclick=\"if(event.target===this)closeModals()\">");
    out.append("<div class=\"modal wide\" role=\"dialog\" aria-modal=\"true\">");
    out.append("<h2 data-i18n=\"applyYamlTitle\">Apply Kubernetes YAML</h2>");
    out.append("<div class=\"tpl-row\" id=\"k3s-tpl-row\"></div>");
    out.append("<textarea class=\"kui-textarea\" id=\"k3s-yaml-in\" spellcheck=\"false\" placeholder=\"apiVersion: v1&#10;kind: ConfigMap&#10;...\"></textarea>");
    out.append("<pre class=\"k3s-pre\" id=\"k3s-yaml-out\" style=\"display:none\"></pre>");
    out.append("<div class=\"modal-foot\">");
    out.append("<button class=\"kui-btn\" data-kui-control onclick=\"closeModals()\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.7\" stroke-linecap=\"round\"><path d=\"M4 4l8 8M12 4l-8 8\"/></svg><span data-i18n=\"cancel\">Cancel</span></button>");
    out.append("<button class=\"kui-btn primary\" data-kui-control onclick=\"k3sSubmitYaml()\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.8\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M3 8.5l3.2 3.2L13 4.8\"/></svg><span data-i18n=\"apply\">Apply</span></button>");
    out.append("</div></div></div>");

    // K3s Pod Logs Modal
    out.append("<div class=\"modal-backdrop\" id=\"k3s-logs-modal\" onclick=\"if(event.target===this)closeModals()\">");
    out.append("<div class=\"modal wide\" role=\"dialog\" aria-modal=\"true\">");
    out.append("<div class=\"insp-top\"><h2 id=\"k3s-logs-h\">Pod logs</h2><div class=\"lb-right\">");
    out.append("<select class=\"kui-select\" id=\"k3s-logs-tail\" style=\"width:96px\" onchange=\"k3sReloadPodLogs()\"><option value=\"100\">100 lines</option><option value=\"200\" selected>200 lines</option><option value=\"500\">500 lines</option><option value=\"1000\">1000 lines</option></select>");
    out.append("<button class=\"kui-btn sm\" data-kui-control onclick=\"k3sReloadPodLogs()\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M13.5 8a5.5 5.5 0 1 1-1.4-3.7M13.5 3v2.8h-2.8\"/></svg><span data-i18n=\"refresh\">Refresh</span></button>");
    out.append("<button class=\"kui-btn sm\" data-kui-control onclick=\"copyText(document.getElementById('k3s-logs-pre').textContent,t('copied'))\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><rect x=\"5.5\" y=\"5.5\" width=\"8\" height=\"8\" rx=\"1.5\"/><path d=\"M10.5 5.5V4A1.5 1.5 0 0 0 9 2.5H4A1.5 1.5 0 0 0 2.5 4v5A1.5 1.5 0 0 0 4 10.5h1.5\"/></svg><span data-i18n=\"copy\">Copy</span></button>");
    out.append("</div></div>");
    out.append("<pre class=\"k3s-pre\" id=\"k3s-logs-pre\" style=\"min-height:240px\"></pre>");
    out.append("<div class=\"modal-foot\"><button class=\"kui-btn\" data-kui-control onclick=\"closeModals()\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.7\" stroke-linecap=\"round\"><path d=\"M4 4l8 8M12 4l-8 8\"/></svg><span data-i18n=\"close\">Close</span></button></div>");
    out.append("</div></div>");

    // K3s Pod Exec Modal
    out.append("<div class=\"modal-backdrop\" id=\"k3s-exec-modal\" onclick=\"if(event.target===this)closeModals()\">");
    out.append("<div class=\"modal wide\" role=\"dialog\" aria-modal=\"true\">");
    out.append("<h2 id=\"k3s-exec-h\">Pod exec</h2>");
    out.append("<div class=\"tpl-row\">");
    out.append("<button class=\"kui-btn sm ghost\" data-kui-control onclick=\"k3sRunExecPreset('id && uname -a')\">id</button>");
    out.append("<button class=\"kui-btn sm ghost\" data-kui-control onclick=\"k3sRunExecPreset('env | sort')\">env</button>");
    out.append("<button class=\"kui-btn sm ghost\" data-kui-control onclick=\"k3sRunExecPreset('ls -la')\">ls -la</button>");
    out.append("<button class=\"kui-btn sm ghost\" data-kui-control onclick=\"k3sRunExecPreset('ps aux')\">ps aux</button>");
    out.append("<button class=\"kui-btn sm ghost\" data-kui-control onclick=\"k3sRunExecPreset('cat /etc/resolv.conf')\">resolv.conf</button>");
    out.append("</div>");
    out.append("<div class=\"k3s-form\"><input class=\"kui-input\" id=\"k3s-exec-in\" style=\"flex:1\" placeholder=\"sh -c command (e.g. env | sort)\" onkeydown=\"if(event.key==='Enter')k3sSubmitExec()\">");
    out.append("<button class=\"kui-btn sm primary\" data-kui-control onclick=\"k3sSubmitExec()\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.6\" stroke-linejoin=\"round\"><path d=\"M5 3.5L12.5 8 5 12.5V3.5z\"/></svg><span data-i18n=\"run\">Run</span></button></div>");
    out.append("<pre class=\"k3s-pre\" id=\"k3s-exec-pre\" style=\"min-height:200px\"></pre>");
    out.append("<div class=\"modal-foot\"><button class=\"kui-btn\" data-kui-control onclick=\"closeModals()\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.7\" stroke-linecap=\"round\"><path d=\"M4 4l8 8M12 4l-8 8\"/></svg><span data-i18n=\"close\">Close</span></button></div>");
    out.append("</div></div>");

    // K3s JSON / Secret / Kubeconfig Inspector Modal
    out.append("<div class=\"modal-backdrop\" id=\"k3s-json-modal\" onclick=\"if(event.target===this)closeModals()\">");
    out.append("<div class=\"modal wide\" role=\"dialog\" aria-modal=\"true\">");
    out.append("<div class=\"insp-top\"><h2 id=\"k3s-json-h\">Inspect</h2>");
    out.append("<button class=\"kui-btn sm\" data-kui-control onclick=\"copyText(document.getElementById('k3s-json-pre').textContent,t('copied'))\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><rect x=\"5.5\" y=\"5.5\" width=\"8\" height=\"8\" rx=\"1.5\"/><path d=\"M10.5 5.5V4A1.5 1.5 0 0 0 9 2.5H4A1.5 1.5 0 0 0 2.5 4v5A1.5 1.5 0 0 0 4 10.5h1.5\"/></svg><span data-i18n=\"copy\">Copy</span></button>");
    out.append("</div>");
    out.append("<pre class=\"k3s-pre\" id=\"k3s-json-pre\" style=\"min-height:240px\"></pre>");
    out.append("<div class=\"modal-foot\"><button class=\"kui-btn\" data-kui-control onclick=\"closeModals()\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.7\" stroke-linecap=\"round\"><path d=\"M4 4l8 8M12 4l-8 8\"/></svg><span data-i18n=\"close\">Close</span></button></div>");
    out.append("</div></div>");

    // K3s Create Namespace Modal
    out.append("<div class=\"modal-backdrop\" id=\"k3s-ns-modal\" onclick=\"if(event.target===this)closeModals()\">");
    out.append("<div class=\"modal\" role=\"dialog\" aria-modal=\"true\">");
    out.append("<h2 data-i18n=\"createNs\">Create namespace</h2>");
    out.append("<input class=\"kui-input plain\" id=\"k3s-ns-in\" placeholder=\"my-namespace\" onkeydown=\"if(event.key==='Enter')k3sSubmitNs()\">");
    out.append("<div class=\"modal-foot\">");
    out.append("<button class=\"kui-btn\" data-kui-control onclick=\"closeModals()\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.7\" stroke-linecap=\"round\"><path d=\"M4 4l8 8M12 4l-8 8\"/></svg><span data-i18n=\"cancel\">Cancel</span></button>");
    out.append("<button class=\"kui-btn primary\" data-kui-control onclick=\"k3sSubmitNs()\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.8\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M3 8.5l3.2 3.2L13 4.8\"/></svg><span data-i18n=\"create\">Create</span></button>");
    out.append("</div></div></div>");
}

fn append_k3s_script(out: u8[>..]&) {
    out.append("Object.assign(IC,{");
    out.append("srv:'<svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><rect x=\"2\" y=\"2.5\" width=\"12\" height=\"4.5\" rx=\"1\"/><rect x=\"2\" y=\"9\" width=\"12\" height=\"4.5\" rx=\"1\"/><circle cx=\"4.8\" cy=\"4.75\" r=\".6\" fill=\"currentColor\"/><circle cx=\"4.8\" cy=\"11.25\" r=\".6\" fill=\"currentColor\"/></svg>',");
    out.append("grid:'<svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linejoin=\"round\"><rect x=\"2.5\" y=\"2.5\" width=\"4.5\" height=\"4.5\" rx=\"1\"/><rect x=\"9\" y=\"2.5\" width=\"4.5\" height=\"4.5\" rx=\"1\"/><rect x=\"2.5\" y=\"9\" width=\"4.5\" height=\"4.5\" rx=\"1\"/><rect x=\"9\" y=\"9\" width=\"4.5\" height=\"4.5\" rx=\"1\"/></svg>',");
    out.append("net:'<svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><circle cx=\"8\" cy=\"3.5\" r=\"1.8\"/><circle cx=\"3.5\" cy=\"12.5\" r=\"1.8\"/><circle cx=\"12.5\" cy=\"12.5\" r=\"1.8\"/><path d=\"M8 5.3V8.5M8 8.5L4.5 11M8 8.5L11.5 11\"/></svg>',");
    out.append("shield:'<svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linejoin=\"round\"><path d=\"M8 2L3 4v4c0 3.2 2.1 5.3 5 6 2.9-.7 5-2.8 5-6V4L8 2z\"/></svg>',");
    out.append("key:'<svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><circle cx=\"5.5\" cy=\"8\" r=\"2.8\"/><path d=\"M8.3 8H14M11.8 8v2.2M13.8 8v1.6\"/></svg>',");
    out.append("db:'<svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\"><ellipse cx=\"8\" cy=\"4\" rx=\"5\" ry=\"1.8\"/><path d=\"M3 4v8c0 1 2.2 1.8 5 1.8s5-.8 5-1.8V4M3 8c0 1 2.2 1.8 5 1.8s5-.8 5-1.8\"/></svg>',");
    out.append("file:'<svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linejoin=\"round\"><path d=\"M4 2.5h5.2L12.5 5.8V13.5H4V2.5z\"/><path d=\"M9 2.5v3.5h3.5\"/></svg>',");
    out.append("bell:'<svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M12 10.5H4c.8-.8 1.2-1.8 1.2-3.3a2.8 2.8 0 1 1 5.6 0c0 1.5.4 2.5 1.2 3.3zM6.8 12.8a1.4 1.4 0 0 0 2.4 0\"/></svg>',");
    out.append("eye:'<svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M1.8 8S4.2 3.8 8 3.8 14.2 8 14.2 8 11.8 12.2 8 12.2 1.8 8 1.8 8z\"/><circle cx=\"8\" cy=\"8\" r=\"1.8\"/></svg>',");
    out.append("trash:'<svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M2.5 4.5h11M6 4.5V3a1 1 0 0 1 1-1h2a1 1 0 0 1 1 1v1.5M4 4.5l.7 8.2a1.3 1.3 0 0 0 1.3 1.3h4a1.3 1.3 0 0 0 1.3-1.3L12 4.5\"/></svg>',");
    out.append("code:'<svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M5.5 4.5L2 8l3.5 3.5M10.5 4.5L14 8l-3.5 3.5M9 3.5L7 12.5\"/></svg>',");
    out.append("heart:'<svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M2 8.5h2.8l1.6-4 2.4 7 1.6-3H14\"/></svg>'");
    out.append("});");

    out.append("Object.assign(I18N.en,{");
    out.append("modeDev:'Dev',modeK3s:'Cluster',allNs:'All namespaces',applyYaml:'Apply YAML',applyYamlTitle:'Apply Kubernetes YAML',apply:'Apply',refresh:'Refresh',close:'Close',run:'Run',create:'Create',createNs:'Create namespace',");
    out.append("k3sConnected:'Connected',k3sOffline:'Disconnected',k3sNoCluster:'No K3s / Kubernetes cluster reachable.',k3sNoItems:'No resources found',");
    out.append("k3sGrpCluster:'Cluster',k3sGrpWorkloads:'Workloads',k3sGrpNetwork:'Network',k3sGrpConfig:'Config & Storage',k3sGrpSecurity:'Security & Ext',k3sGrpOps:'K3s Control Plane Ops',");
    out.append("k3sOverview:'Overview',k3sNodes:'Nodes',k3sNamespaces:'Namespaces',k3sEvents:'Events',k3sPods:'Pods',k3sDeployments:'Deployments',k3sDaemonSets:'DaemonSets',k3sReplicaSets:'ReplicaSets',k3sJobs:'Jobs',k3sCronJobs:'CronJobs',");
    out.append("k3sServices:'Services',k3sEndpoints:'Endpoints',k3sIngresses:'Ingresses',k3sNetPols:'NetworkPolicies',k3sConfigMaps:'ConfigMaps',k3sSecrets:'Secrets',k3sPvcs:'PVCs',k3sPvs:'PVs',k3sStorageClasses:'StorageClasses',");
    out.append("k3sServiceAccounts:'ServiceAccounts',k3sRbac:'RBAC Check',k3sCrds:'CRDs',k3sTokens:'Join Tokens',k3sSnapshots:'Snapshots',k3sCerts:'Certificates',k3sSecEnc:'Secrets Encryption',k3sDoctor:'Doctor & Metrics',");
    out.append("logs:'Logs',exec:'Exec',del:'Delete',inspect:'JSON',reveal:'Reveal',mintToken:'Mint token',cordon:'Cordon',uncordon:'Uncordon',scopeNs:'Scope',");
    out.append("viewKubeconfig:'View Kubeconfig',copyKubeconfig:'Copy Kubeconfig',saveSnap:'Save snapshot',pruneSnaps:'Prune snapshots',checkCerts:'Check expiry',rotateCerts:'Rotate certs',");
    out.append("createToken:'Create token',deleteToken:'Delete token',rotateToken:'Rotate server token',rbacTest:'Check permission (auth can-i)',confirmDel:'Delete {k} \"{n}\"?'");
    out.append("});");

    out.append("Object.assign(I18N.zh,{");
    out.append("modeDev:'开发',modeK3s:'集群',allNs:'全部命名空间',applyYaml:'应用 YAML',applyYamlTitle:'应用 Kubernetes YAML',apply:'应用',refresh:'刷新',close:'关闭',run:'执行',create:'创建',createNs:'创建命名空间',");
    out.append("k3sConnected:'已连接',k3sOffline:'未连接',k3sNoCluster:'未检测到可连接的 K3s / Kubernetes 集群。',k3sNoItems:'暂无资源',");
    out.append("k3sGrpCluster:'集群概览',k3sGrpWorkloads:'工作负载',k3sGrpNetwork:'网络服务',k3sGrpConfig:'配置与存储',k3sGrpSecurity:'安全与扩展',k3sGrpOps:'K3s 控制面运维',");
    out.append("k3sOverview:'集群总览',k3sNodes:'节点 Nodes',k3sNamespaces:'命名空间',k3sEvents:'集群事件',k3sPods:'容器组 Pods',k3sDeployments:'部署 Deployments',k3sDaemonSets:'守护集 DaemonSets',k3sReplicaSets:'副本集 ReplicaSets',k3sJobs:'任务 Jobs',k3sCronJobs:'定时任务 CronJobs',");
    out.append("k3sServices:'服务 Services',k3sEndpoints:'端点 Endpoints',k3sIngresses:'入口 Ingresses',k3sNetPols:'网络策略',k3sConfigMaps:'配置字典',k3sSecrets:'密钥 Secrets',k3sPvcs:'存储声明 PVCs',k3sPvs:'持久卷 PVs',k3sStorageClasses:'存储类',");
    out.append("k3sServiceAccounts:'服务账号',k3sRbac:'RBAC 权限诊断',k3sCrds:'自定义资源 CRDs',k3sTokens:'节点加入令牌',k3sSnapshots:'数据快照',k3sCerts:'TLS 证书',k3sSecEnc:'密钥落盘加密',k3sDoctor:'健康诊断与指标',");
    out.append("logs:'日志',exec:'命令',del:'删除',inspect:'JSON',reveal:'明文',mintToken:'签发令牌',cordon:'隔离',uncordon:'恢复调度',scopeNs:'切换',");
    out.append("viewKubeconfig:'查看 Kubeconfig',copyKubeconfig:'复制 Kubeconfig',saveSnap:'创建快照',pruneSnaps:'清理旧快照',checkCerts:'检查有效期',rotateCerts:'轮换证书',");
    out.append("createToken:'创建令牌',deleteToken:'删除令牌',rotateToken:'轮换服务端令牌',rbacTest:'权限校验 (auth can-i)',confirmDel:'确认删除 {k} \"{n}\"？'");
    out.append("});");

    out.append("const K3S_NAV=[");
    out.append("{grp:'k3sGrpCluster',items:[{id:'overview',lbl:'k3sOverview',ic:'grid'},{id:'nodes',lbl:'k3sNodes',ic:'srv',cnt:'nodes'},{id:'namespaces',lbl:'k3sNamespaces',ic:'box',cnt:'namespaces'},{id:'events',lbl:'k3sEvents',ic:'bell'}]},");
    out.append("{grp:'k3sGrpWorkloads',items:[{id:'pods',lbl:'k3sPods',ic:'box',cnt:'pods'},{id:'deployments',lbl:'k3sDeployments',ic:'srv',cnt:'deployments'},{id:'daemonsets',lbl:'k3sDaemonSets',ic:'srv'},{id:'replicasets',lbl:'k3sReplicaSets',ic:'box'},{id:'jobs',lbl:'k3sJobs',ic:'play'},{id:'cronjobs',lbl:'k3sCronJobs',ic:'rebuild'}]},");
    out.append("{grp:'k3sGrpNetwork',items:[{id:'services',lbl:'k3sServices',ic:'net',cnt:'services'},{id:'endpoints',lbl:'k3sEndpoints',ic:'net'},{id:'ingresses',lbl:'k3sIngresses',ic:'net'},{id:'networkpolicies',lbl:'k3sNetPols',ic:'shield'}]},");
    out.append("{grp:'k3sGrpConfig',items:[{id:'configmaps',lbl:'k3sConfigMaps',ic:'file'},{id:'secrets',lbl:'k3sSecrets',ic:'key'},{id:'pvcs',lbl:'k3sPvcs',ic:'db'},{id:'pvs',lbl:'k3sPvs',ic:'db'},{id:'storageclasses',lbl:'k3sStorageClasses',ic:'db'}]},");
    out.append("{grp:'k3sGrpSecurity',items:[{id:'serviceaccounts',lbl:'k3sServiceAccounts',ic:'shield'},{id:'rbac',lbl:'k3sRbac',ic:'shield'},{id:'crds',lbl:'k3sCrds',ic:'code'}]},");
    out.append("{grp:'k3sGrpOps',items:[{id:'tokens',lbl:'k3sTokens',ic:'key'},{id:'snapshots',lbl:'k3sSnapshots',ic:'db'},{id:'certs',lbl:'k3sCerts',ic:'shield'},{id:'secrets-encrypt',lbl:'k3sSecEnc',ic:'key'},{id:'doctor',lbl:'k3sDoctor',ic:'heart'}]}");
    out.append("];");

    out.append("const K3S_TPLS={");
    out.append("Pod:'apiVersion: v1\\nkind: Pod\\nmetadata:\\n  name: demo-pod\\n  namespace: default\\n  labels:\\n    app: demo\\nspec:\\n  containers:\\n    - name: app\\n      image: busybox:1.36\\n      command: [\"sh\",\"-c\",\"sleep 3600\"]\\n',");
    out.append("Deployment:'apiVersion: apps/v1\\nkind: Deployment\\nmetadata:\\n  name: demo-web\\n  namespace: default\\nspec:\\n  replicas: 2\\n  selector:\\n    matchLabels:\\n      app: demo-web\\n  template:\\n    metadata:\\n      labels:\\n        app: demo-web\\n    spec:\\n      containers:\\n        - name: web\\n          image: nginx:alpine\\n          ports:\\n            - containerPort: 80\\n',");
    out.append("Service:'apiVersion: v1\\nkind: Service\\nmetadata:\\n  name: demo-web\\n  namespace: default\\nspec:\\n  selector:\\n    app: demo-web\\n  ports:\\n    - port: 80\\n      targetPort: 80\\n',");
    out.append("ConfigMap:'apiVersion: v1\\nkind: ConfigMap\\nmetadata:\\n  name: demo-cfg\\n  namespace: default\\ndata:\\n  APP_MODE: production\\n',");
    out.append("Secret:'apiVersion: v1\\nkind: Secret\\nmetadata:\\n  name: demo-secret\\n  namespace: default\\ntype: Opaque\\nstringData:\\n  API_KEY: change-me\\n',");
    out.append("Ingress:'apiVersion: networking.k8s.io/v1\\nkind: Ingress\\nmetadata:\\n  name: demo-ing\\n  namespace: default\\nspec:\\n  rules:\\n    - host: demo.local\\n      http:\\n        paths:\\n          - path: /\\n            pathType: Prefix\\n            backend:\\n              service:\\n                name: demo-web\\n                port:\\n                  number: 80\\n',");
    out.append("NetworkPolicy:'apiVersion: networking.k8s.io/v1\\nkind: NetworkPolicy\\nmetadata:\\n  name: deny-all\\n  namespace: default\\nspec:\\n  podSelector: {}\\n  policyTypes: [\"Ingress\"]\\n',");
    out.append("Job:'apiVersion: batch/v1\\nkind: Job\\nmetadata:\\n  name: demo-job\\n  namespace: default\\nspec:\\n  template:\\n    spec:\\n      restartPolicy: Never\\n      containers:\\n        - name: worker\\n          image: busybox:1.36\\n          command: [\"echo\",\"hello k3s\"]\\n',");
    out.append("Role:'apiVersion: rbac.authorization.k8s.io/v1\\nkind: Role\\nmetadata:\\n  name: pod-reader\\n  namespace: default\\nrules:\\n  - apiGroups: [\"\"]\\n    resources: [\"pods\"]\\n    verbs: [\"get\",\"list\",\"watch\"]\\n',");
    out.append("Quota:'apiVersion: v1\\nkind: ResourceQuota\\nmetadata:\\n  name: tenant-quota\\n  namespace: default\\nspec:\\n  hard:\\n    pods: \"10\"\\n'");
    out.append("};");

    out.append("let appMode='dev',k3sTab='overview',k3sNs='',k3sOverview=null,k3sList=[],k3sFiltered=[],k3sOpText='',k3sOpExtra='',k3sCache={},k3sNavBuilt=false,k3sReqGen=0,k3sAbort=null,k3sPodTarget={ns:'',name:''},k3sRbacRes='';");

    out.append("function setAppMode(m){const next=(m==='k3s'||m==='ci')?m:'dev';const changed=(appMode!==next);appMode=next;");
    out.append("document.body.classList.toggle('mode-k3s',appMode==='k3s');document.body.classList.toggle('mode-ci',appMode==='ci');document.querySelectorAll('#actbar .act-btn').forEach(b=>b.setAttribute('aria-pressed',b.dataset.view===appMode?'true':'false'));try{localStorage.setItem('kact-view',appMode)}catch(e){}");
    out.append("if(appMode!=='k3s'&&k3sAbort){try{k3sAbort.abort()}catch(e){}k3sAbort=null;}");
    out.append("if(appMode!=='ci'&&typeof ciAbort!=='undefined'&&ciAbort){try{ciAbort.abort()}catch(e){}ciAbort=null;}");
    out.append("if(appMode==='k3s'){k3sRenderNav();k3sRender();if(!k3sOverview||changed)k3sFetchActive(false);}");
    out.append("else if(appMode==='ci'){if(typeof ciRenderNav==='function'){ciRenderNav();ciRender();if(!ciOverview||changed)ciFetchActive(false);}}");
    out.append("else{syncSeg('status-seg','status-pill','data-sf',statusF);syncSeg('level-seg','level-pill','data-lv',levelF);if(changed)refresh(false);}}");

    out.append("function k3sItemsOf(obj){return (obj&&Array.isArray(obj.items))?obj.items:[];}");
    out.append("function k3sUnpackOverview(d){if(!d)return d;const items=k3sItemsOf(d.bundle);const map={Node:[],Namespace:[],Pod:[],Deployment:[],Service:[]};");
    out.append("for(const it of items){if(map[it.kind])map[it.kind].push(it);}");
    out.append("d.nodes={items:map.Node};d.namespaces={items:map.Namespace};d.pods={items:map.Pod};d.deployments={items:map.Deployment};d.services={items:map.Service};");
    out.append("k3sCache['nodes|']=map.Node;k3sCache['namespaces|']=map.Namespace;k3sCache['pods|']=map.Pod;k3sCache['deployments|']=map.Deployment;k3sCache['services|']=map.Service;return d;}");
    out.append("function k3sCounts(){const o=k3sOverview||{};return {nodes:k3sItemsOf(o.nodes).length,namespaces:k3sItemsOf(o.namespaces).length,pods:k3sItemsOf(o.pods).length,deployments:k3sItemsOf(o.deployments).length,services:k3sItemsOf(o.services).length};}");

    out.append("function k3sRenderNav(forceRebuild){const nav=document.getElementById('k3s-nav');if(!nav)return;const cnt=k3sCounts();");
    out.append("if(!k3sNavBuilt||forceRebuild){k3sNavBuilt=true;");
    out.append("nav.innerHTML=K3S_NAV.map(g=>`<div class=\"k3s-grp\">${esc(t(g.grp))}</div>`+g.items.map(it=>`<button class=\"k3s-item ${k3sTab===it.id?'active':''}\" data-kui-control data-ktab=\"${it.id}\"><span class=\"k3s-item-l\">${IC[it.ic]||''}<span>${esc(t(it.lbl))}</span></span>${it.cnt?`<span class=\"k3s-cnt\" data-kcnt=\"${it.cnt}\"></span>`:''}</button>`).join('')).join('');}");
    out.append("nav.querySelectorAll('.k3s-item').forEach(b=>b.classList.toggle('active',b.dataset.ktab===k3sTab));");
    out.append("const showCnt=!!(k3sOverview&&k3sOverview.connected);nav.querySelectorAll('[data-kcnt]').forEach(el=>{el.textContent=showCnt?String(cnt[el.dataset.kcnt]||0):'';});");
    out.append("const cur=K3S_NAV.flatMap(g=>g.items).find(x=>x.id===k3sTab);if(cur)document.getElementById('k3s-title').textContent=t(cur.lbl);}");

    out.append("function k3sSyncHeader(){const cc=document.getElementById('k3s-conn-chip'),vc=document.getElementById('k3s-ver-chip');if(!cc||!k3sOverview)return;");
    out.append("if(k3sOverview.connected){cc.className='chip ok';cc.textContent=t('k3sConnected')+(k3sOverview.context?(' · '+k3sOverview.context):'');");
    out.append("const gv=k3sOverview.version&&k3sOverview.version.gitVersion;if(gv){vc.style.display='inline-flex';vc.textContent=gv;}else{vc.style.display='none';}}");
    out.append("else{cc.className='chip err';cc.textContent=t('k3sOffline');vc.style.display='none';}}");

    out.append("function k3sSyncNsSelect(){const selEl=document.getElementById('k3s-ns');if(!selEl)return;const nss=k3sItemsOf(k3sOverview&&k3sOverview.namespaces).map(x=>(x.metadata&&x.metadata.name)||'').filter(Boolean);");
    out.append("const opts=[`<option value=\"\">${esc(t('allNs'))}</option>`].concat(nss.map(n=>`<option value=\"${esc(n)}\" ${n===k3sNs?'selected':''}>${esc(n)}</option>`));selEl.innerHTML=opts.join('');selEl.value=k3sNs;}");

    out.append("function k3sCacheKey(tab,ns){return tab+'|'+(ns||'');}");
    out.append("function k3sHydrateFromCache(){const key=k3sCacheKey(k3sTab,k3sNs);");
    out.append("if(['tokens','snapshots','certs','secrets-encrypt','doctor'].includes(k3sTab)){const c=k3sCache[key];k3sOpText=c?c.text:'';k3sOpExtra=c?c.extra:'';return !!c;}");
    out.append("if(k3sTab==='overview'||k3sTab==='rbac'){return !!k3sOverview;}");
    out.append("if(k3sCache[key]){k3sList=k3sCache[key];return true;}");
    out.append("if(k3sNs&&k3sCache[k3sTab+'|']){k3sList=k3sCache[k3sTab+'|'].filter(it=>((it.metadata&&it.metadata.namespace)||'')===k3sNs);return true;}");
    out.append("k3sList=[];return false;}");

    // Instant 0ms tab switching: update UI immediately from cache, cancel stale fetch, refresh active tab only!
    out.append("function k3sSetNs(ns){k3sNs=ns||'';k3sHydrateFromCache();k3sRender();k3sFetchActive(false);}");
    out.append("function k3sSelectTab(id){if(!id)return;if(k3sTab===id)return;k3sTab=id;k3sRenderNav(false);const hit=k3sHydrateFromCache();");
    out.append("if(hit||k3sTab==='rbac'){k3sRender();}else{const box=document.getElementById('k3s-body');if(box)box.innerHTML='<div class=\"empty\">Loading...</div>';}");
    out.append("k3sFetchActive(false);}");

    out.append("async function k3sPost(path,payload){const r=await fetch('/api/k3s/'+path,{method:'POST',headers:{'Content-Type':'application/json','X-Kact-Control':'1'},body:JSON.stringify(payload||{})});return await r.json();}");

    out.append("function k3sRefresh(forceOverview){k3sFetchActive(!!forceOverview);}");
    out.append("async function k3sFetchActive(withOverview){if(k3sAbort){try{k3sAbort.abort()}catch(e){}}const ac=new AbortController();k3sAbort=ac;const gen=++k3sReqGen;const tab=k3sTab,ns=k3sNs;");
    out.append("try{if(!k3sOverview||tab==='overview'||withOverview){const ovR=await fetch('/api/k3s/overview',{signal:ac.signal});const ov=k3sUnpackOverview(await ovR.json());if(gen!==k3sReqGen)return;k3sOverview=ov;k3sSyncHeader();k3sSyncNsSelect();k3sRenderNav(false);if(tab==='overview'){k3sRender();return;}}");
    out.append("if(tab==='rbac'){k3sRender();return;}");
    out.append("if(['tokens','snapshots','certs','secrets-encrypt','doctor'].includes(tab)){");
    out.append("const r1=await fetch('/api/k3s/ops?op='+encodeURIComponent(tab),{signal:ac.signal});const d1=await r1.json();if(gen!==k3sReqGen)return;");
    out.append("const tx=(d1.stdout||'')+(d1.stderr?((d1.stdout?'\\n':'')+d1.stderr):'');let ex='';");
    out.append("if(tab==='doctor'){const r2=await fetch('/api/k3s/ops?op=check-config',{signal:ac.signal});const d2=await r2.json();if(gen!==k3sReqGen)return;ex=(d2.stdout||'')+(d2.stderr?('\\n'+d2.stderr):'');}");
    out.append("k3sCache[k3sCacheKey(tab,ns)]={text:tx,extra:ex};k3sOpText=tx;k3sOpExtra=ex;k3sRender();return;}");
    out.append("const rr=await fetch('/api/k3s/resources?kind='+encodeURIComponent(tab)+'&ns='+encodeURIComponent(ns),{signal:ac.signal});const rd=await rr.json();if(gen!==k3sReqGen)return;");
    out.append("const items=(rd.ok&&rd.data)?k3sItemsOf(rd.data):[];k3sCache[k3sCacheKey(tab,ns)]=items;k3sList=items;k3sRender();");
    out.append("}catch(e){if(e&&e.name==='AbortError')return;if(gen===k3sReqGen)toast(t('apiUnavail'));}finally{if(k3sAbort===ac)k3sAbort=null;}}");

    out.append("function k3sMatchQ(obj,q){if(!q)return true;try{return JSON.stringify(obj).toLowerCase().includes(q);}catch(e){return true;}}");

    out.append("function k3sRenderOverview(box){const o=k3sOverview||{};const cnt=k3sCounts();const pods=k3sItemsOf(o.pods);");
    out.append("const runPods=pods.filter(p=>((p.status&&p.status.phase)||'')==='Running').length;");
    out.append("const nodes=k3sItemsOf(o.nodes);const readyNodes=nodes.filter(n=>((n.status&&n.status.conditions)||[]).some(c=>c.type==='Ready'&&c.status==='True')).length;");
    out.append("let html='';if(!o.connected){html+=`<div class=\"k3s-banner\"><span>${esc(t('k3sNoCluster'))} ${o.error?('('+esc(o.error)+')'):''}</span><button class=\"kui-btn sm\" data-kui-control onclick=\"k3sRefresh(true)\">${IC.rebuild}${esc(t('refresh'))}</button></div>`;}");
    out.append("html+=`<div class=\"k3s-stats\">");
    out.append("<div class=\"stat-card\" onclick=\"k3sSelectTab('nodes')\"><div class=\"stat-k\">${IC.srv}${esc(t('k3sNodes'))}</div><div class=\"stat-v\">${readyNodes}/${cnt.nodes}</div><div class=\"stat-sub\">Ready / Total</div></div>");
    out.append("<div class=\"stat-card\" onclick=\"k3sSelectTab('namespaces')\"><div class=\"stat-k\">${IC.box}${esc(t('k3sNamespaces'))}</div><div class=\"stat-v\">${cnt.namespaces}</div><div class=\"stat-sub\">Active</div></div>");
    out.append("<div class=\"stat-card\" onclick=\"k3sSelectTab('pods')\"><div class=\"stat-k\">${IC.box}${esc(t('k3sPods'))}</div><div class=\"stat-v\">${runPods}/${cnt.pods}</div><div class=\"stat-sub\">Running / Total</div></div>");
    out.append("<div class=\"stat-card\" onclick=\"k3sSelectTab('deployments')\"><div class=\"stat-k\">${IC.srv}${esc(t('k3sDeployments'))}</div><div class=\"stat-v\">${cnt.deployments}</div><div class=\"stat-sub\">Workloads</div></div>");
    out.append("<div class=\"stat-card\" onclick=\"k3sSelectTab('services')\"><div class=\"stat-k\">${IC.net}${esc(t('k3sServices'))}</div><div class=\"stat-v\">${cnt.services}</div><div class=\"stat-sub\">ClusterIP / NodePort</div></div></div>`;");
    out.append("html+=`<div class=\"k3s-card\"><div class=\"k3s-card-h\"><span class=\"k3s-card-title\">${IC.srv}Control Plane</span><div class=\"row-acts\">");
    out.append("<button class=\"kui-btn sm\" data-kui-control onclick=\"k3sViewKubeconfig(false)\">${IC.file}${esc(t('viewKubeconfig'))}</button>");
    out.append("<button class=\"kui-btn sm\" data-kui-control onclick=\"k3sViewKubeconfig(true)\">${IC.copy}${esc(t('copyKubeconfig'))}</button>");
    out.append("<button class=\"kui-btn sm\" data-kui-control onclick=\"k3sViewOpModal('ddd','K3s DDD (/k3s/ddd)')\">${IC.code}DDD</button>");
    out.append("<button class=\"kui-btn sm\" data-kui-control onclick=\"k3sViewOpModal('metrics','Prometheus Metrics (/metrics)')\">${IC.heart}Metrics</button>");
    out.append("</div></div><div class=\"k3s-card-b\"><div class=\"insp-grid\">");
    out.append("<div class=\"kv\"><div class=\"kv-k\">Version</div><div class=\"kv-v\">${esc((o.version&&o.version.gitVersion)||'--')}</div></div>");
    out.append("<div class=\"kv\"><div class=\"kv-k\">Context</div><div class=\"kv-v\">${esc(o.context||'--')}</div></div>");
    out.append("<div class=\"kv\"><div class=\"kv-k\">Kubeconfig</div><div class=\"kv-v\">${esc(o.kubeconfig||'--')}</div></div>");
    out.append("<div class=\"kv\"><div class=\"kv-k\">Data Dir</div><div class=\"kv-v\">${esc(o.dataDir||'--')}</div></div></div></div></div>`;");
    out.append("box.innerHTML=html;}");

    out.append("function k3sRenderTable(box){const q=(document.getElementById('k3s-search').value||'').trim().toLowerCase();");
    out.append("const list=k3sList.filter(it=>k3sMatchQ(it,q));k3sFiltered=list;");
    out.append("if(!list.length){box.innerHTML='<div class=\"empty\">'+esc(t('k3sNoItems'))+'</div>';return;}");
    out.append("const delMap={nodes:'node',namespaces:'namespace',pods:'pod',deployments:'deployment',daemonsets:'daemonset',jobs:'job',cronjobs:'cronjob',services:'service',ingresses:'ingress',networkpolicies:'networkpolicy',configmaps:'configmap',secrets:'secret',pvcs:'pvc',serviceaccounts:'serviceaccount'};");
    out.append("const dk=delMap[k3sTab]||'';let head='',rows='';");
    out.append("if(k3sTab==='nodes'){head='<th>Name</th><th>Status</th><th>Version</th><th>IP</th><th>Schedulable</th><th>Actions</th>';");
    out.append("rows=list.map((it,i)=>{const nm=(it.metadata&&it.metadata.name)||'';const conds=(it.status&&it.status.conditions)||[];const rdy=conds.some(c=>c.type==='Ready'&&c.status==='True');const unsched=!!(it.spec&&it.spec.unschedulable);");
    out.append("const addrs=(it.status&&it.status.addresses)||[];const ip=(addrs.find(a=>a.type==='InternalIP')||addrs[0]||{}).address||'--';const ver=(it.status&&it.status.nodeInfo&&it.status.nodeInfo.kubeletVersion)||'--';");
    out.append("return `<tr><td class=\"mono\"><b>${esc(nm)}</b></td><td><span class=\"chip ${rdy?'ok':'err'}\">${rdy?'Ready':'NotReady'}</span></td><td class=\"mono\">${esc(ver)}</td><td class=\"mono\">${esc(ip)}</td><td><span class=\"chip ${unsched?'warn':'ok'}\">${unsched?'Cordoned':'Schedulable'}</span></td><td><div class=\"row-acts\">");
    out.append("<button class=\"kui-btn sm\" data-kui-control data-kact=\"${unsched?'uncordon':'cordon'}\" data-kname=\"${esc(nm)}\">${unsched?IC.play:IC.pause}${esc(t(unsched?'uncordon':'cordon'))}</button>");
    out.append("<button class=\"kui-btn sm ghost\" data-kui-control data-kact=\"json\" data-kidx=\"${i}\">${IC.code}${esc(t('inspect'))}</button>");
    out.append("<button class=\"kui-btn sm danger\" data-kui-control data-kact=\"del\" data-kkind=\"node\" data-kname=\"${esc(nm)}\">${IC.trash}</button></div></td></tr>`;}).join('');}");
    out.append("else if(k3sTab==='namespaces'){head='<th>Name</th><th>Status</th><th>Actions</th>';");
    out.append("rows=list.map((it,i)=>{const nm=(it.metadata&&it.metadata.name)||'';const ph=(it.status&&it.status.phase)||'Active';");
    out.append("return `<tr><td class=\"mono\"><b>${esc(nm)}</b></td><td><span class=\"chip ok\">${esc(ph)}</span></td><td><div class=\"row-acts\">");
    out.append("<button class=\"kui-btn sm\" data-kui-control data-kact=\"scope\" data-kname=\"${esc(nm)}\">${IC.box}${esc(t('scopeNs'))}</button>");
    out.append("<button class=\"kui-btn sm ghost\" data-kui-control data-kact=\"json\" data-kidx=\"${i}\">${IC.code}${esc(t('inspect'))}</button>");
    out.append("<button class=\"kui-btn sm danger\" data-kui-control data-kact=\"del\" data-kkind=\"namespace\" data-kname=\"${esc(nm)}\">${IC.trash}</button></div></td></tr>`;}).join('');}");
    out.append("else if(k3sTab==='pods'){head='<th>Namespace</th><th>Name</th><th>Phase</th><th>Node</th><th>Pod IP</th><th>Image</th><th>Actions</th>';");
    out.append("rows=list.map((it,i)=>{const nm=(it.metadata&&it.metadata.name)||'';const ns=(it.metadata&&it.metadata.namespace)||'default';const ph=(it.status&&it.status.phase)||'Pending';");
    out.append("const cc=ph==='Running'||ph==='Succeeded'?'ok':(ph==='Failed'?'err':'warn');const nd=(it.spec&&it.spec.nodeName)||'--';const ip=(it.status&&it.status.podIP)||'--';const img=(it.spec&&it.spec.containers&&it.spec.containers[0]&&it.spec.containers[0].image)||'--';");
    out.append("return `<tr><td class=\"mono\">${esc(ns)}</td><td class=\"mono\"><b>${esc(nm)}</b></td><td><span class=\"chip ${cc}\">${esc(ph)}</span></td><td class=\"mono\">${esc(nd)}</td><td class=\"mono\">${esc(ip)}</td><td class=\"mono\">${esc(img)}</td><td><div class=\"row-acts\">");
    out.append("<button class=\"kui-btn sm\" data-kui-control data-kact=\"logs\" data-kns=\"${esc(ns)}\" data-kname=\"${esc(nm)}\">${IC.term}${esc(t('logs'))}</button>");
    out.append("<button class=\"kui-btn sm\" data-kui-control data-kact=\"exec\" data-kns=\"${esc(ns)}\" data-kname=\"${esc(nm)}\">${IC.play}${esc(t('exec'))}</button>");
    out.append("<button class=\"kui-btn sm ghost\" data-kui-control data-kact=\"json\" data-kidx=\"${i}\">${IC.code}</button>");
    out.append("<button class=\"kui-btn sm danger\" data-kui-control data-kact=\"del\" data-kkind=\"pod\" data-kns=\"${esc(ns)}\" data-kname=\"${esc(nm)}\">${IC.trash}</button></div></td></tr>`;}).join('');}");
    out.append("else if(k3sTab==='deployments'){head='<th>Namespace</th><th>Name</th><th>Ready / Desired</th><th>Image</th><th>Scale</th><th>Actions</th>';");
    out.append("rows=list.map((it,i)=>{const nm=(it.metadata&&it.metadata.name)||'';const ns=(it.metadata&&it.metadata.namespace)||'default';const des=(it.spec&&it.spec.replicas!=null)?it.spec.replicas:1;const rdy=(it.status&&it.status.readyReplicas)||0;");
    out.append("const img=(it.spec&&it.spec.template&&it.spec.template.spec&&it.spec.template.spec.containers&&it.spec.template.spec.containers[0]&&it.spec.template.spec.containers[0].image)||'--';");
    out.append("return `<tr><td class=\"mono\">${esc(ns)}</td><td class=\"mono\"><b>${esc(nm)}</b></td><td><span class=\"chip ${rdy>=des&&des>0?'ok':'warn'}\">${rdy} / ${des}</span></td><td class=\"mono\">${esc(img)}</td><td><div class=\"scale-box\">");
    out.append("<button class=\"kui-btn sm\" data-kui-control data-kact=\"scale\" data-kns=\"${esc(ns)}\" data-kname=\"${esc(nm)}\" data-krep=\"${Math.max(0,des-1)}\">-</button><span class=\"scale-num\">${des}</span><button class=\"kui-btn sm\" data-kui-control data-kact=\"scale\" data-kns=\"${esc(ns)}\" data-kname=\"${esc(nm)}\" data-krep=\"${des+1}\">+</button></div></td><td><div class=\"row-acts\">");
    out.append("<button class=\"kui-btn sm ghost\" data-kui-control data-kact=\"json\" data-kidx=\"${i}\">${IC.code}${esc(t('inspect'))}</button>");
    out.append("<button class=\"kui-btn sm danger\" data-kui-control data-kact=\"del\" data-kkind=\"deployment\" data-kns=\"${esc(ns)}\" data-kname=\"${esc(nm)}\">${IC.trash}</button></div></td></tr>`;}).join('');}");
    out.append("else if(k3sTab==='services'){head='<th>Namespace</th><th>Name</th><th>Type</th><th>ClusterIP</th><th>Ports</th><th>Actions</th>';");
    out.append("rows=list.map((it,i)=>{const nm=(it.metadata&&it.metadata.name)||'';const ns=(it.metadata&&it.metadata.namespace)||'default';const tp=(it.spec&&it.spec.type)||'ClusterIP';const ip=(it.spec&&it.spec.clusterIP)||'--';");
    out.append("const ps=((it.spec&&it.spec.ports)||[]).map(p=>(p.port||'')+(p.nodePort?(':'+p.nodePort):'')+'/'+(p.protocol||'TCP')).join(', ')||'--';");
    out.append("return `<tr><td class=\"mono\">${esc(ns)}</td><td class=\"mono\"><b>${esc(nm)}</b></td><td><span class=\"chip\">${esc(tp)}</span></td><td class=\"mono\">${esc(ip)}</td><td class=\"mono\">${esc(ps)}</td><td><div class=\"row-acts\">");
    out.append("<button class=\"kui-btn sm ghost\" data-kui-control data-kact=\"json\" data-kidx=\"${i}\">${IC.code}${esc(t('inspect'))}</button>");
    out.append("<button class=\"kui-btn sm danger\" data-kui-control data-kact=\"del\" data-kkind=\"service\" data-kns=\"${esc(ns)}\" data-kname=\"${esc(nm)}\">${IC.trash}</button></div></td></tr>`;}).join('');}");
    out.append("else if(k3sTab==='events'){head='<th>Namespace</th><th>Type</th><th>Reason</th><th>Object</th><th>Message</th>';");
    out.append("rows=list.map((it)=>{const ns=(it.metadata&&it.metadata.namespace)||'default';const tp=it.type||'Normal';const rsn=it.reason||'--';const obj=(it.involvedObject&&((it.involvedObject.kind||'')+'/'+it.involvedObject.name))||'--';const msg=it.message||'';");
    out.append("return `<tr><td class=\"mono\">${esc(ns)}</td><td><span class=\"chip ${tp==='Warning'?'warn':'ok'}\">${esc(tp)}</span></td><td class=\"mono\">${esc(rsn)}</td><td class=\"mono\">${esc(obj)}</td><td>${esc(msg)}</td></tr>`;}).join('');}");
    out.append("else{head='<th>Namespace</th><th>Name</th><th>Summary</th><th>Actions</th>';");
    out.append("rows=list.map((it,i)=>{const nm=(it.metadata&&it.metadata.name)||'';const ns=(it.metadata&&it.metadata.namespace)||'--';let sum='--';");
    out.append("if(k3sTab==='secrets'){const ks=Object.keys(it.data||{});sum=(it.type||'Opaque')+' · '+ks.length+' keys ('+ks.join(', ')+')';}");
    out.append("else if(k3sTab==='configmaps'){const ks=Object.keys(it.data||{});sum=ks.length+' keys ('+ks.join(', ')+')';}");
    out.append("else if(k3sTab==='pvcs'){sum=((it.status&&it.status.phase)||'Pending')+' · '+((it.spec&&it.spec.resources&&it.spec.resources.requests&&it.spec.resources.requests.storage)||'--');}");
    out.append("else if(k3sTab==='ingresses'){sum=((it.spec&&it.spec.rules)||[]).map(r=>r.host||'*').join(', ')||'--';}");
    out.append("else if(k3sTab==='endpoints'){sum=((it.subsets)||[]).flatMap(s=>(s.addresses||[]).map(a=>a.ip)).join(', ')||'none';}");
    out.append("else if(k3sTab==='jobs'){sum='succeeded='+((it.status&&it.status.succeeded)||0)+' failed='+((it.status&&it.status.failed)||0);}");
    out.append("else if(k3sTab==='cronjobs'){sum=(it.spec&&it.spec.schedule)||'--';}");
    out.append("else if(k3sTab==='crds'){sum=((it.spec&&it.spec.group)||'')+'/'+((it.spec&&it.spec.names&&it.spec.names.plural)||'');}");
    out.append("else if(it.status&&it.status.phase){sum=it.status.phase;}");
    out.append("let extra='';if(k3sTab==='secrets')extra=`<button class=\"kui-btn sm\" data-kui-control data-kact=\"reveal\" data-kidx=\"${i}\">${IC.eye}${esc(t('reveal'))}</button>`;");
    out.append("if(k3sTab==='serviceaccounts')extra=`<button class=\"kui-btn sm\" data-kui-control data-kact=\"mint\" data-kns=\"${esc(ns)}\" data-kname=\"${esc(nm)}\">${IC.key}${esc(t('mintToken'))}</button>`;");
    out.append("const delBtn=dk?`<button class=\"kui-btn sm danger\" data-kui-control data-kact=\"del\" data-kkind=\"${dk}\" data-kns=\"${esc(ns)}\" data-kname=\"${esc(nm)}\">${IC.trash}</button>`:'';");
    out.append("return `<tr><td class=\"mono\">${esc(ns)}</td><td class=\"mono\"><b>${esc(nm)}</b></td><td class=\"mono\">${esc(sum)}</td><td><div class=\"row-acts\">${extra}<button class=\"kui-btn sm ghost\" data-kui-control data-kact=\"json\" data-kidx=\"${i}\">${IC.code}${esc(t('inspect'))}</button>${delBtn}</div></td></tr>`;}).join('');}");
    out.append("box.innerHTML=`<div class=\"k3s-tbl-wrap\"><table class=\"k3s-tbl\"><thead><tr>${head}</tr></thead><tbody>${rows}</tbody></table></div>`;}");

    out.append("function k3sRenderRbac(box){box.innerHTML=`<div class=\"k3s-card\"><div class=\"k3s-card-h\"><span class=\"k3s-card-title\">${IC.shield}${esc(t('rbacTest'))}</span></div><div class=\"k3s-card-b\"><div class=\"k3s-form\">");
    out.append("<select class=\"kui-select\" id=\"rbac-verb\" style=\"width:110px;flex:0 0 110px\"><option>get</option><option>list</option><option>watch</option><option>create</option><option>update</option><option>patch</option><option>delete</option><option>*</option></select>");
    out.append("<input class=\"kui-input\" id=\"rbac-res\" value=\"pods\" placeholder=\"resource (pods, secrets...)\">");
    out.append("<input class=\"kui-input\" id=\"rbac-ns\" value=\"${esc(k3sNs||'default')}\" placeholder=\"namespace\">");
    out.append("<button class=\"kui-btn sm primary\" data-kui-control onclick=\"k3sRunCanI()\">${IC.play}${esc(t('run'))}</button></div>");
    out.append("${k3sRbacRes?`<pre class=\"k3s-pre\" style=\"margin-top:10px\">${esc(k3sRbacRes)}</pre>`:''}</div></div>");
    out.append("<div class=\"k3s-card\"><div class=\"k3s-card-h\"><span class=\"k3s-card-title\">${IC.file}RBAC & Governance Templates</span></div><div class=\"k3s-card-b\"><div class=\"tpl-row\">");
    out.append("<button class=\"kui-btn sm\" data-kui-control onclick=\"k3sOpenYamlModal('Role')\">${IC.shield}Role YAML</button>");
    out.append("<button class=\"kui-btn sm\" data-kui-control onclick=\"k3sOpenYamlModal('Quota')\">${IC.srv}ResourceQuota YAML</button>");
    out.append("<button class=\"kui-btn sm\" data-kui-control onclick=\"k3sOpenYamlModal('NetworkPolicy')\">${IC.net}NetworkPolicy YAML</button></div></div></div>`;}");

    out.append("function k3sRenderOps(box){let ctrl='';");
    out.append("if(k3sTab==='tokens'){ctrl=`<div class=\"k3s-card\"><div class=\"k3s-card-h\"><span class=\"k3s-card-title\">${IC.key}${esc(t('createToken'))}</span></div><div class=\"k3s-card-b\"><div class=\"k3s-form\">");
    out.append("<input class=\"kui-input\" id=\"tok-role\" value=\"system:nodes\" placeholder=\"role\">");
    out.append("<input class=\"kui-input\" id=\"tok-ttl\" value=\"24h\" placeholder=\"ttl (e.g. 24h)\">");
    out.append("<input class=\"kui-input\" id=\"tok-desc\" placeholder=\"description\">");
    out.append("<button class=\"kui-btn sm primary\" data-kui-control onclick=\"k3sRunOp('token-create',valOf('tok-role'),valOf('tok-ttl'),valOf('tok-desc'))\">${IC.key}${esc(t('createToken'))}</button></div>");
    out.append("<div class=\"k3s-form\" style=\"margin-top:10px\"><input class=\"kui-input\" id=\"tok-del\" placeholder=\"token id\"><button class=\"kui-btn sm danger\" data-kui-control onclick=\"k3sRunOp('token-delete',valOf('tok-del'))\">${IC.trash}${esc(t('deleteToken'))}</button>");
    out.append("<input class=\"kui-input\" id=\"tok-rot\" placeholder=\"new server token\"><button class=\"kui-btn sm\" data-kui-control onclick=\"k3sRunOp('token-rotate',valOf('tok-rot'))\">${IC.rebuild}${esc(t('rotateToken'))}</button></div></div></div>`;}");
    out.append("else if(k3sTab==='snapshots'){ctrl=`<div class=\"k3s-card\"><div class=\"k3s-card-h\"><span class=\"k3s-card-title\">${IC.db}${esc(t('k3sSnapshots'))}</span></div><div class=\"k3s-card-b\"><div class=\"k3s-form\">");
    out.append("<input class=\"kui-input\" id=\"snap-name\" placeholder=\"snapshot name (optional)\"><button class=\"kui-btn sm primary\" data-kui-control onclick=\"k3sRunOp('snapshot-save',valOf('snap-name'))\">${IC.db}${esc(t('saveSnap'))}</button>");
    out.append("<input class=\"kui-input\" id=\"snap-ret\" value=\"5\" style=\"min-width:70px;width:70px\"><button class=\"kui-btn sm\" data-kui-control onclick=\"k3sRunOp('snapshot-prune',valOf('snap-ret'))\">${IC.trash}${esc(t('pruneSnaps'))}</button></div></div></div>`;}");
    out.append("else if(k3sTab==='certs'){ctrl=`<div class=\"k3s-card\"><div class=\"k3s-card-h\"><span class=\"k3s-card-title\">${IC.shield}${esc(t('k3sCerts'))}</span><div class=\"row-acts\">");
    out.append("<button class=\"kui-btn sm\" data-kui-control onclick=\"k3sRunOp('cert-check')\">${IC.heart}${esc(t('checkCerts'))}</button>");
    out.append("<button class=\"kui-btn sm primary\" data-kui-control onclick=\"k3sRunOp('cert-rotate')\">${IC.rebuild}${esc(t('rotateCerts'))}</button></div></div></div>`;}");
    out.append("else if(k3sTab==='secrets-encrypt'){ctrl=`<div class=\"k3s-card\"><div class=\"k3s-card-h\"><span class=\"k3s-card-title\">${IC.key}${esc(t('k3sSecEnc'))}</span><div class=\"row-acts\">");
    out.append("<button class=\"kui-btn sm\" data-kui-control onclick=\"k3sRunOp('secrets-enable')\">Enable</button><button class=\"kui-btn sm\" data-kui-control onclick=\"k3sRunOp('secrets-prepare')\">Prepare</button>");
    out.append("<button class=\"kui-btn sm primary\" data-kui-control onclick=\"k3sRunOp('secrets-rotate-keys')\">Rotate Keys</button><button class=\"kui-btn sm\" data-kui-control onclick=\"k3sRunOp('secrets-reencrypt')\">Reencrypt</button>");
    out.append("<button class=\"kui-btn sm danger\" data-kui-control onclick=\"k3sRunOp('secrets-disable')\">Disable</button></div></div></div>`;}");
    out.append("let outCard=`<div class=\"k3s-card\"><div class=\"k3s-card-h\"><span class=\"k3s-card-title\">${IC.term}Output</span><button class=\"kui-btn sm\" data-kui-control onclick=\"copyText(k3sOpText,t('copied'))\">${IC.copy}${esc(t('copy'))}</button></div><div class=\"k3s-card-b\"><pre class=\"k3s-pre\">${esc(k3sOpText||'(empty)')}</pre></div></div>`;");
    out.append("if(k3sTab==='doctor'&&k3sOpExtra){outCard+=`<div class=\"k3s-card\"><div class=\"k3s-card-h\"><span class=\"k3s-card-title\">${IC.heart}check-config</span></div><div class=\"k3s-card-b\"><pre class=\"k3s-pre\">${esc(k3sOpExtra)}</pre></div></div>`;}");
    out.append("box.innerHTML=ctrl+outCard;}");

    out.append("function valOf(id){const el=document.getElementById(id);return el?el.value.trim():'';}");
    out.append("function k3sRender(){const box=document.getElementById('k3s-body');if(!box)return;if(k3sTab==='overview')k3sRenderOverview(box);else if(k3sTab==='rbac')k3sRenderRbac(box);else if(['tokens','snapshots','certs','secrets-encrypt','doctor'].includes(k3sTab))k3sRenderOps(box);else k3sRenderTable(box);}");

    out.append("function k3sOpenYamlModal(tpl){const row=document.getElementById('k3s-tpl-row');row.innerHTML=Object.keys(K3S_TPLS).map(k=>`<button class=\"kui-btn sm ghost\" data-kui-control onclick=\"document.getElementById('k3s-yaml-in').value=K3S_TPLS['${k}']\">${esc(k)}</button>`).join('');");
    out.append("if(tpl&&K3S_TPLS[tpl])document.getElementById('k3s-yaml-in').value=K3S_TPLS[tpl];");
    out.append("document.getElementById('k3s-yaml-out').style.display='none';document.getElementById('k3s-yaml-modal').classList.add('open');}");
    out.append("async function k3sSubmitYaml(){const y=document.getElementById('k3s-yaml-in').value||'';if(!y.trim())return;const d=await k3sPost('apply',{yaml:y});");
    out.append("const o=document.getElementById('k3s-yaml-out');o.style.display='block';o.textContent=(d.stdout||'')+(d.stderr?('\\n'+d.stderr):'')||(d.error||'');");
    out.append("if(d.ok){toast('Applied');k3sRefresh(true);}else{toast(d.error||'Apply failed');}}");

    out.append("function k3sOpenNsModal(){document.getElementById('k3s-ns-in').value='';document.getElementById('k3s-ns-modal').classList.add('open');setTimeout(()=>document.getElementById('k3s-ns-in').focus(),20);}");
    out.append("async function k3sSubmitNs(){const nm=valOf('k3s-ns-in');if(!nm)return;closeModals();const d=await k3sPost('namespace-create',{name:nm});toast(d.ok?('Created '+nm):(d.stderr||d.error||'Failed'));k3sRefresh(true);}");

    out.append("async function k3sViewKubeconfig(copyOnly){const r=await fetch('/api/k3s/ops?op=kubeconfig');const d=await r.json();if(!d.ok){toast(d.stderr||'Kubeconfig unavailable');return;}");
    out.append("if(copyOnly){copyText(d.stdout,t('copied'));return;}k3sShowJson('Kubeconfig',d.stdout);}");
    out.append("async function k3sViewOpModal(op,title){k3sShowJson(title,'Loading...');const r=await fetch('/api/k3s/ops?op='+encodeURIComponent(op));const d=await r.json();let tx=(d.stdout||d.stderr||'(empty)');if(op==='ddd'){try{tx=JSON.stringify(JSON.parse(tx),null,2);}catch(e){}}document.getElementById('k3s-json-pre').textContent=tx;}");
    out.append("function k3sShowJson(title,txt){document.getElementById('k3s-json-h').textContent=title;document.getElementById('k3s-json-pre').textContent=txt;document.getElementById('k3s-json-modal').classList.add('open');}");

    out.append("async function k3sOpenPodLogs(ns,name){k3sPodTarget={ns,name};document.getElementById('k3s-logs-h').textContent=ns+'/'+name+' · '+t('logs');document.getElementById('k3s-logs-pre').textContent='Loading...';document.getElementById('k3s-logs-modal').classList.add('open');await k3sReloadPodLogs();}");
    out.append("async function k3sReloadPodLogs(){const tail=valOf('k3s-logs-tail')||'200';const r=await fetch('/api/k3s/pod-logs?ns='+encodeURIComponent(k3sPodTarget.ns)+'&name='+encodeURIComponent(k3sPodTarget.name)+'&tail='+tail);const d=await r.json();document.getElementById('k3s-logs-pre').textContent=d.ok?(d.logs||'(no logs)'):(d.error||'Failed');}");

    out.append("function k3sOpenPodExec(ns,name){k3sPodTarget={ns,name};document.getElementById('k3s-exec-h').textContent=ns+'/'+name+' · '+t('exec');document.getElementById('k3s-exec-pre').textContent='';document.getElementById('k3s-exec-modal').classList.add('open');setTimeout(()=>document.getElementById('k3s-exec-in').focus(),20);}");
    out.append("function k3sRunExecPreset(cmd){document.getElementById('k3s-exec-in').value=cmd;k3sSubmitExec();}");
    out.append("async function k3sSubmitExec(){const cmd=valOf('k3s-exec-in');if(!cmd)return;document.getElementById('k3s-exec-pre').textContent='$ '+cmd+'\\n...';const d=await k3sPost('exec',{ns:k3sPodTarget.ns,name:k3sPodTarget.name,cmd});document.getElementById('k3s-exec-pre').textContent='$ '+cmd+'\\n'+(d.stdout||'')+(d.stderr?('\\n[stderr]\\n'+d.stderr):'');}");

    out.append("async function k3sRunCanI(){const verb=valOf('rbac-verb')||'get',resource=valOf('rbac-res')||'pods',ns=valOf('rbac-ns')||'default';const d=await k3sPost('can-i',{verb,resource,ns});k3sRbacRes=`kubectl auth can-i ${verb} ${resource} -n ${ns}\\n=> ${(d.stdout||d.stderr||d.error||'').trim()} (exit ${d.exitCode})`;k3sRender();}");
    out.append("async function k3sRunOp(op,a1,a2,a3){const d=await k3sPost('op',{op,arg1:a1||'',arg2:a2||'',arg3:a3||''});toast(d.ok?'OK':(d.stderr||d.error||'Failed'));if(d.stdout||d.stderr)k3sShowJson(op,(d.stdout||'')+(d.stderr?('\\n'+d.stderr):''));k3sRefresh(true);}");

    // Delegated click handlers for K3s Nav & Table Actions
    out.append("document.getElementById('k3s-nav').addEventListener('click',e=>{const b=e.target.closest('button[data-ktab]');if(b)k3sSelectTab(b.dataset.ktab);});");
    out.append("document.getElementById('k3s-body').addEventListener('click',async e=>{const b=e.target.closest('button[data-kact]');if(!b)return;const act=b.dataset.kact,ns=b.dataset.kns||'',nm=b.dataset.kname||'';");
    out.append("if(act==='json'){const it=k3sFiltered[Number(b.dataset.kidx)];if(it)k3sShowJson((it.kind||k3sTab)+' · '+(it.metadata&&it.metadata.name||''),JSON.stringify(it,null,2));}");
    out.append("else if(act==='reveal'){const it=k3sFiltered[Number(b.dataset.kidx)];if(it){const dec={};for(const k in (it.data||{})){try{dec[k]=atob(it.data[k]);}catch(er){dec[k]=it.data[k];}}k3sShowJson('Secret · '+((it.metadata&&it.metadata.name)||''),JSON.stringify(dec,null,2));}}");
    out.append("else if(act==='logs'){k3sOpenPodLogs(ns,nm);}");
    out.append("else if(act==='exec'){k3sOpenPodExec(ns,nm);}");
    out.append("else if(act==='scope'){k3sSetNs(nm);k3sSelectTab('pods');}");
    out.append("else if(act==='cordon'||act==='uncordon'){const d=await k3sPost('node-action',{name:nm,action:act});toast(d.ok?(act+' '+nm):(d.stderr||'Failed'));k3sRefresh(true);}");
    out.append("else if(act==='scale'){const rep=Number(b.dataset.krep);const d=await k3sPost('scale',{ns,name:nm,replicas:rep});toast(d.ok?('Scaled '+nm+' -> '+rep):(d.stderr||'Failed'));k3sRefresh(true);}");
    out.append("else if(act==='mint'){const d=await k3sPost('sa-token',{ns,name:nm});if(d.ok)k3sShowJson('ServiceAccount Token · '+ns+'/'+nm,d.stdout);else toast(d.stderr||'Failed');}");
    out.append("else if(act==='del'){const kk=b.dataset.kkind||'';if(!confirm(t('confirmDel',{k:kk,n:nm})))return;const d=await k3sPost('delete',{kind:kk,ns,name:nm});toast(d.ok?('Deleted '+nm):(d.stderr||'Failed'));k3sRefresh(true);}});");
}
