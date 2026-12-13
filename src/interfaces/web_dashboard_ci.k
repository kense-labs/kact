// Interfaces Layer: Unified Local & Cloud (K3s/ARC) CI Scheduler UI for Embedded KUI Dashboard
// Pure B&W KUI design, EN/ZH i18n, Lucide stroke icons, 0ms instant tab switching & incremental run logs.

namespace web_dashboard_ci;

import std;

fn append_ci_styles(out: u8[>..]&) {
    out.append("#ci-shell{display:none}");
    out.append("body.mode-ci #dev-shell,body.mode-ci #k3s-shell{display:none}");
    out.append("body.mode-ci #ci-shell{display:flex}");
    out.append("body.mode-ci .dev-only{display:none!important}");

    out.append(".ci-split{display:grid;grid-template-columns:340px 1fr;gap:12px;flex:1;min-height:420px}");
    out.append(".ci-run-list{display:flex;flex-direction:column;gap:8px;overflow-y:auto;max-height:calc(100vh - 175px)}");
    out.append(".ci-run-card{padding:10px 12px;border-radius:var(--radius);border:1px solid var(--border);background:var(--surface);cursor:pointer;transition:border-color var(--m-snappy) var(--ease),background-color var(--m-snappy) var(--ease)}");
    out.append(".ci-run-card:hover{border-color:var(--border-strong)}");
    out.append(".ci-run-card.active{border-color:var(--accent);background:var(--accent-subtle)}");
    out.append(".ci-log-pane{display:flex;flex-direction:column;border:1px solid var(--border);border-radius:var(--radius);background:var(--surface);overflow:hidden;min-height:420px;max-height:calc(100vh - 175px)}");
    out.append(".ci-log-body{flex:1;overflow-y:auto;padding:10px 14px;background:var(--log-bg);color:var(--log-ink);font:400 12px/1.58 var(--mono);white-space:pre-wrap;word-break:break-word;contain:content}");
    out.append(".dag-chip{display:inline-flex;align-items:center;gap:4px;height:20px;padding:0 6px;border-radius:4px;border:1px solid var(--border);background:var(--surface-muted);font-family:var(--mono);font-size:11px;color:var(--text-secondary)}");
    out.append(".ci-field{display:flex;flex-direction:column;gap:4px;font-size:12px;color:var(--text-secondary)}");
    out.append(".ci-grid2{display:grid;grid-template-columns:1fr 1fr;gap:10px}");
    out.append("@media(max-width:960px){.ci-split{grid-template-columns:1fr}.ci-grid2{grid-template-columns:1fr}}");
}

fn append_ci_markup(out: u8[>..]&) {
    out.append("<div class=\"shell\" id=\"ci-shell\">");
    out.append("<aside class=\"k3s-side\">");
    out.append("<div class=\"k3s-ns-bar\">");
    out.append("<button class=\"kui-btn sm primary\" style=\"flex:1\" data-kui-control onclick=\"ciOpenRunModal('','','push')\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.6\" stroke-linejoin=\"round\"><path d=\"M5 3.5L12.5 8 5 12.5V3.5z\"/></svg><span data-i18n=\"ciRunWorkflow\">Run workflow</span></button>");
    out.append("</div>");
    out.append("<nav class=\"k3s-nav\" id=\"ci-nav\"></nav>");
    out.append("</aside>");

    out.append("<main class=\"k3s-main\">");
    out.append("<div class=\"k3s-bar\">");
    out.append("<div class=\"k3s-bar-l\">");
    out.append("<span class=\"k3s-h\" id=\"ci-title\">CI Overview</span>");
    out.append("<span class=\"chip\" id=\"ci-run-chip\">0 running</span>");
    out.append("</div>");
    out.append("<div class=\"k3s-bar-r\">");
    out.append("<div class=\"search-wrap log-search-wrap\">");
    out.append("<svg class=\"search-ic\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.6\"><circle cx=\"7\" cy=\"7\" r=\"4.8\"/><path d=\"M10.7 10.7L14 14\" stroke-linecap=\"round\"/></svg>");
    out.append("<input class=\"kui-input log-search\" id=\"ci-search\" placeholder=\"Filter\" oninput=\"ciRender()\">");
    out.append("</div>");
    out.append("<button class=\"kui-btn sm\" data-kui-control onclick=\"ciValidateAll()\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.8\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M3 8.5l3.2 3.2L13 4.8\"/></svg><span data-i18n=\"ciValidate\">Validate</span></button>");
    out.append("<button class=\"kui-btn sm\" data-kui-control onclick=\"ciOpenRunnerModal()\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.6\" stroke-linecap=\"round\"><path d=\"M8 3v10M3 8h10\"/></svg><span data-i18n=\"ciSpawnRunner\">Spawn runner</span></button>");
    out.append("<button class=\"kui-btn sm\" data-kui-control onclick=\"ciFetchActive(true)\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M13.5 8a5.5 5.5 0 1 1-1.4-3.7M13.5 3v2.8h-2.8\"/></svg><span data-i18n=\"refresh\">Refresh</span></button>");
    out.append("</div></div>");
    out.append("<div class=\"k3s-body\" id=\"ci-body\"></div>");
    out.append("</main></div>");

    // CI Run Launcher Modal
    out.append("<div class=\"modal-backdrop\" id=\"ci-run-modal\" onclick=\"if(event.target===this)closeModals()\">");
    out.append("<div class=\"modal\" role=\"dialog\" aria-modal=\"true\">");
    out.append("<h2 data-i18n=\"ciLaunchTitle\">Schedule CI run</h2>");
    out.append("<div class=\"ci-field\"><span data-i18n=\"ciWorkflow\">Workflow</span><select class=\"kui-select\" id=\"ci-m-wf\"></select></div>");
    out.append("<div class=\"ci-grid2\">");
    out.append("<div class=\"ci-field\"><span data-i18n=\"ciEvent\">Event</span><input class=\"kui-input plain\" id=\"ci-m-ev\" value=\"push\" placeholder=\"push\"></div>");
    out.append("<div class=\"ci-field\"><span data-i18n=\"ciJobOpt\">Job (optional)</span><input class=\"kui-input plain\" id=\"ci-m-job\" placeholder=\"all jobs\"></div>");
    out.append("</div>");
    out.append("<div class=\"ci-grid2\">");
    out.append("<div class=\"ci-field\"><span data-i18n=\"ciBackend\">Runner backend</span><select class=\"kui-select\" id=\"ci-m-be\"><option value=\"host\">Host (-self-hosted)</option><option value=\"kiri\">Kiri Container</option><option value=\"k3s-pod\">K3s Ephemeral Pod (ARC)</option></select></div>");
    out.append("<div class=\"ci-field\"><span data-i18n=\"ciConcurrency\">Concurrency</span><input class=\"kui-input plain\" id=\"ci-m-conc\" type=\"number\" min=\"1\" max=\"16\" value=\"2\"></div>");
    out.append("</div>");
    out.append("<div class=\"ci-grid2\">");
    out.append("<div class=\"ci-field\"><span data-i18n=\"ciTenantNs\">Tenant namespace (K3s)</span><input class=\"kui-input plain\" id=\"ci-m-ns\" value=\"default\" placeholder=\"default\"></div>");
    out.append("<label class=\"sw-label\" style=\"align-self:end;padding-bottom:6px\"><span data-i18n=\"ciDryRun\">Dry run (-n)</span> <button type=\"button\" class=\"kui-switch\" data-kui-control role=\"switch\" id=\"ci-m-dry\" aria-checked=\"false\" onclick=\"this.setAttribute('aria-checked',this.getAttribute('aria-checked')==='true'?'false':'true')\"></button></label>");
    out.append("</div>");
    out.append("<div class=\"modal-foot\">");
    out.append("<button class=\"kui-btn\" data-kui-control onclick=\"closeModals()\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.7\" stroke-linecap=\"round\"><path d=\"M4 4l8 8M12 4l-8 8\"/></svg><span data-i18n=\"cancel\">Cancel</span></button>");
    out.append("<button class=\"kui-btn primary\" data-kui-control onclick=\"ciSubmitRun()\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.6\" stroke-linejoin=\"round\"><path d=\"M5 3.5L12.5 8 5 12.5V3.5z\"/></svg><span data-i18n=\"run\">Run</span></button>");
    out.append("</div></div></div>");

    // CI Spawn Ephemeral Runner Pod Modal
    out.append("<div class=\"modal-backdrop\" id=\"ci-runner-modal\" onclick=\"if(event.target===this)closeModals()\">");
    out.append("<div class=\"modal\" role=\"dialog\" aria-modal=\"true\">");
    out.append("<h2 data-i18n=\"ciSpawnTitle\">Spawn K3s ephemeral runner pod</h2>");
    out.append("<div class=\"ci-grid2\">");
    out.append("<div class=\"ci-field\"><span data-i18n=\"ciTenantNs\">Tenant namespace</span><input class=\"kui-input plain\" id=\"ci-r-ns\" value=\"default\"></div>");
    out.append("<div class=\"ci-field\"><span>Pod name (optional)</span><input class=\"kui-input plain\" id=\"ci-r-name\" placeholder=\"auto-generated\"></div>");
    out.append("</div>");
    out.append("<div class=\"ci-field\"><span>Image</span><input class=\"kui-input plain\" id=\"ci-r-img\" value=\"busybox:1.36\"></div>");
    out.append("<div class=\"ci-field\"><span>Command</span><input class=\"kui-input plain\" id=\"ci-r-cmd\" value=\"echo 'kact runner ready'; sleep 3600\"></div>");
    out.append("<div class=\"modal-foot\">");
    out.append("<button class=\"kui-btn\" data-kui-control onclick=\"closeModals()\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.7\" stroke-linecap=\"round\"><path d=\"M4 4l8 8M12 4l-8 8\"/></svg><span data-i18n=\"cancel\">Cancel</span></button>");
    out.append("<button class=\"kui-btn primary\" data-kui-control onclick=\"ciSubmitRunner()\"><svg class=\"ic xs\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.8\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M3 8.5l3.2 3.2L13 4.8\"/></svg><span data-i18n=\"create\">Create</span></button>");
    out.append("</div></div></div>");
}

fn append_ci_script(out: u8[>..]&) {
    out.append("Object.assign(I18N.en,{");
    out.append("modeCi:'CI',ciRunWorkflow:'Run workflow',ciValidate:'Validate',ciSpawnRunner:'Spawn runner',ciLaunchTitle:'Schedule CI run',ciSpawnTitle:'Spawn K3s ephemeral runner pod',");
    out.append("ciWorkflow:'Workflow',ciEvent:'Event',ciJobOpt:'Job (optional)',ciBackend:'Runner backend',ciConcurrency:'Concurrency',ciTenantNs:'Tenant namespace',ciDryRun:'Dry run (-n)',");
    out.append("ciGrpSched:'CI Scheduler',ciOverview:'Overview & Queue',ciWorkflows:'Workflows & DAG',ciRuns:'Runs & Live Logs',ciRunners:'Runner Pools (ARC)',");
    out.append("ciNoWfs:'No .github/workflows/*.yml found in workspace',ciNoRuns:'No CI runs yet — launch a workflow or dry-run to start',ciAllWfs:'All workflows',ciDry:'Dry-run',ciYaml:'YAML',ciClearRuns:'Clear finished',ciRunningFmt:'{n} running'");
    out.append("});");

    out.append("Object.assign(I18N.zh,{");
    out.append("modeCi:'CI',ciRunWorkflow:'运行工作流',ciValidate:'校验语法',ciSpawnRunner:'启动 Runner',ciLaunchTitle:'调度 CI 任务',ciSpawnTitle:'拉起 K3s 临时 Runner Pod',");
    out.append("ciWorkflow:'工作流',ciEvent:'触发事件',ciJobOpt:'指定 Job（可选）',ciBackend:'执行后端',ciConcurrency:'并发度',ciTenantNs:'租户命名空间',ciDryRun:'干跑模式 (-n)',");
    out.append("ciGrpSched:'CI 调度器',ciOverview:'概览与队列',ciWorkflows:'工作流与 DAG',ciRuns:'执行记录与日志',ciRunners:'Runner 调度池',");
    out.append("ciNoWfs:'当前工作区未发现 .github/workflows/*.yml',ciNoRuns:'暂无执行记录，可点击运行工作流或干跑测试',ciAllWfs:'全部工作流',ciDry:'干跑',ciYaml:'查看 YAML',ciClearRuns:'清理已结束',ciRunningFmt:'{n} 运行中'");
    out.append("});");

    out.append("const CI_NAV=[{grp:'ciGrpSched',items:[{id:'overview',lbl:'ciOverview',ic:'grid'},{id:'workflows',lbl:'ciWorkflows',ic:'code',cnt:'workflows'},{id:'runs',lbl:'ciRuns',ic:'term',cnt:'totalRuns'},{id:'runners',lbl:'ciRunners',ic:'srv'}]}];");
    out.append("let ciTab='overview',ciOverview=null,ciRunners=null,ciSelRunId=0,ciRunLogs=[],ciRunLogSeq=0,ciNavBuilt=false,ciReqGen=0,ciAbort=null;");

    out.append("function ciRenderNav(forceRebuild){const nav=document.getElementById('ci-nav');if(!nav)return;const st=(ciOverview&&ciOverview.stats)||{};");
    out.append("if(!ciNavBuilt||forceRebuild){ciNavBuilt=true;");
    out.append("nav.innerHTML=CI_NAV.map(g=>`<div class=\"k3s-grp\">${esc(t(g.grp))}</div>`+g.items.map(it=>`<button class=\"k3s-item ${ciTab===it.id?'active':''}\" data-kui-control data-ctab=\"${it.id}\"><span class=\"k3s-item-l\">${IC[it.ic]||''}<span>${esc(t(it.lbl))}</span></span>${it.cnt?`<span class=\"k3s-cnt\" data-ccnt=\"${it.cnt}\"></span>`:''}</button>`).join('')).join('');}");
    out.append("nav.querySelectorAll('.k3s-item').forEach(b=>b.classList.toggle('active',b.dataset.ctab===ciTab));");
    out.append("nav.querySelectorAll('[data-ccnt]').forEach(el=>{el.textContent=ciOverview?String(st[el.dataset.ccnt]||0):'';});");
    out.append("const cur=CI_NAV[0].items.find(x=>x.id===ciTab);if(cur)document.getElementById('ci-title').textContent=t(cur.lbl);");
    out.append("const rc=document.getElementById('ci-run-chip');if(rc){const rn=st.running||0;rc.className='chip '+(rn>0?'live':'');rc.textContent=t('ciRunningFmt',{n:rn});}}");

    out.append("function ciSelectTab(id){if(!id||ciTab===id)return;ciTab=id;ciRenderNav(false);ciRender();ciFetchActive(false);}");
    out.append("async function ciPost(path,payload){const r=await fetch('/api/ci/'+path,{method:'POST',headers:{'Content-Type':'application/json','X-Kact-Control':'1'},body:JSON.stringify(payload||{})});return await r.json();}");

    out.append("async function ciFetchActive(force){if(ciAbort){try{ciAbort.abort()}catch(e){}}const ac=new AbortController();ciAbort=ac;const gen=++ciReqGen;const tab=ciTab;");
    out.append("try{if(!ciOverview||tab!=='runners'||force){const r=await fetch('/api/ci/overview',{signal:ac.signal});const d=await r.json();if(gen!==ciReqGen)return;ciOverview=d;ciRenderNav(false);");
    out.append("if(!ciSelRunId&&d.runs&&d.runs.length)ciSelRunId=d.runs[0].id;}");
    out.append("if(tab==='runners'){const r2=await fetch('/api/ci/runners',{signal:ac.signal});const d2=await r2.json();if(gen!==ciReqGen)return;ciRunners=d2;}");
    out.append("if(tab==='runs'&&ciSelRunId){await ciFetchRunLogs(ciSelRunId,false,ac.signal);if(gen!==ciReqGen)return;}");
    out.append("ciRender();}catch(e){if(e&&e.name==='AbortError')return;}finally{if(ciAbort===ac)ciAbort=null;}}");

    out.append("async function ciFetchRunLogs(runId,reset,sig){if(!runId)return;if(reset){ciRunLogs=[];ciRunLogSeq=0;}");
    out.append("const r=await fetch('/api/ci/run-logs?id='+runId+'&after='+ciRunLogSeq,sig?{signal:sig}:{});const d=await r.json();");
    out.append("if(d.ok&&d.logs&&d.logs.length){for(const l of d.logs){if(l.seq>ciRunLogSeq){ciRunLogs.push(l);ciRunLogSeq=l.seq;}}if(ciRunLogs.length>2000)ciRunLogs=ciRunLogs.slice(-1500);}");
    out.append("if(d.run&&ciOverview&&ciOverview.runs){const idx=ciOverview.runs.findIndex(x=>x.id===d.run.id);if(idx>=0)ciOverview.runs[idx]=d.run;}}");

    out.append("function ciSelectRun(id){if(!id)return;if(ciSelRunId===id&&ciTab==='runs')return;ciSelRunId=id;ciRunLogs=[];ciRunLogSeq=0;ciTab='runs';ciRenderNav(false);ciRender();ciFetchRunLogs(id,true).then(()=>ciRender());}");

    out.append("function ciStatusChip(st){const cc=st==='succeeded'?'ok':(st==='failed'?'err':(st==='running'?'live':'warn'));return `<span class=\"chip ${cc}\">${esc(st)}</span>`;}");
    out.append("function ciDur(r){if(!r.startedAtMs)return '--';const end=r.finishedAtMs||Date.now();return fmtDur(Math.max(0,end-r.startedAtMs));}");

    out.append("function ciRenderOverview(box){const o=ciOverview||{};const st=o.stats||{};const be=o.backends||{};const runs=(o.runs||[]).slice(0,8);");
    out.append("let html=`<div class=\"k3s-stats\">");
    out.append("<div class=\"stat-card\" onclick=\"ciSelectTab('workflows')\"><div class=\"stat-k\">${IC.code}${esc(t('ciWorkflows'))}</div><div class=\"stat-v\">${st.workflows||0}</div><div class=\"stat-sub\">.github/workflows</div></div>");
    out.append("<div class=\"stat-card\" onclick=\"ciSelectTab('runs')\"><div class=\"stat-k\">${IC.play}Running</div><div class=\"stat-v\">${st.running||0}</div><div class=\"stat-sub\">Active workers</div></div>");
    out.append("<div class=\"stat-card\" onclick=\"ciSelectTab('runs')\"><div class=\"stat-k\">${IC.heart}Succeeded</div><div class=\"stat-v\">${st.succeeded||0}</div><div class=\"stat-sub\">Completed OK</div></div>");
    out.append("<div class=\"stat-card\" onclick=\"ciSelectTab('runs')\"><div class=\"stat-k\">${IC.bell}Failed</div><div class=\"stat-v\">${st.failed||0}</div><div class=\"stat-sub\">Cancelled: ${st.cancelled||0}</div></div></div>`;");
    out.append("html+=`<div class=\"k3s-card\"><div class=\"k3s-card-h\"><span class=\"k3s-card-title\">${IC.srv}Execution Backends (Local + Cloud ARC)</span><button class=\"kui-btn sm\" data-kui-control onclick=\"ciSelectTab('runners')\">${IC.srv}${esc(t('ciRunners'))}</button></div><div class=\"k3s-card-b\"><div class=\"insp-grid\">");
    out.append("<div class=\"kv\"><div class=\"kv-k\">Host Runner (-self-hosted)</div><div class=\"kv-v\"><span class=\"chip ok\">Ready</span></div></div>");
    out.append("<div class=\"kv\"><div class=\"kv-k\">Kiri Container Engine</div><div class=\"kv-v\"><span class=\"chip ${be.kiri?'ok':'warn'}\">${be.kiri?'Connected':'Not running'}</span></div></div>");
    out.append("<div class=\"kv\"><div class=\"kv-k\">K3s Ephemeral Pods (ARC)</div><div class=\"kv-v\"><span class=\"chip ${be.k3s?'ok':'warn'}\">${be.k3s?'Available':'No kubeconfig'}</span></div></div>");
    out.append("<div class=\"kv\"><div class=\"kv-k\">Workspace</div><div class=\"kv-v\">${esc(o.baseDir||'.')}</div></div></div></div></div>`;");
    out.append("if(o.parseError){html+=`<div class=\"r-err\">${esc(o.parseError)}</div>`;}");
    out.append("html+=`<div class=\"k3s-card\"><div class=\"k3s-card-h\"><span class=\"k3s-card-title\">${IC.term}Recent Runs</span><button class=\"kui-btn sm\" data-kui-control onclick=\"ciSelectTab('runs')\">${esc(t('ciRuns'))}</button></div><div class=\"k3s-card-b\">`;");
    out.append("if(!runs.length){html+=`<div class=\"empty\" style=\"padding:20px\">${esc(t('ciNoRuns'))}</div>`;}else{");
    out.append("html+=`<table class=\"k3s-tbl\"><thead><tr><th>ID</th><th>Workflow / Job</th><th>Event</th><th>Backend</th><th>Status</th><th>Duration</th></tr></thead><tbody>`+runs.map(r=>`<tr style=\"cursor:pointer\" onclick=\"ciSelectRun(${r.id})\"><td class=\"mono\">#${r.id}</td><td class=\"mono\"><b>${esc(r.workflow||'all')}</b>${r.job?(' / '+esc(r.job)):''}${r.dryrun?' <span class=\"chip\">dry</span>':''}</td><td class=\"mono\">${esc(r.event)}</td><td><span class=\"chip\">${esc(r.backend)}</span></td><td>${ciStatusChip(r.status)}</td><td class=\"mono\">${ciDur(r)}</td></tr>`).join('')+'</tbody></table>';}");
    out.append("html+='</div></div>';box.innerHTML=html;}");

    out.append("function ciRenderWorkflows(box){const q=(document.getElementById('ci-search').value||'').trim().toLowerCase();const wfs=((ciOverview&&ciOverview.workflows)||[]).filter(w=>!q||JSON.stringify(w).toLowerCase().includes(q));");
    out.append("if(!wfs.length){box.innerHTML='<div class=\"empty\">'+esc(t('ciNoWfs'))+'</div>';return;}");
    out.append("box.innerHTML=wfs.map(w=>{const evs=(w.events||[]).map(e=>`<span class=\"chip\">${esc(e)}</span>`).join('');const defEv=(w.events&&w.events[0])||'push';");
    out.append("const jrows=(w.jobs||[]).map(j=>{const nds=(j.needs&&j.needs.length)?j.needs.map(n=>`<span class=\"dag-chip\">→ ${esc(n)}</span>`).join(' '):'<span class=\"mono\" style=\"color:var(--muted)\">root</span>';");
    out.append("const ros=(j.runsOn&&j.runsOn.length)?j.runsOn.join(', '):(j.uses||'reusable');");
    out.append("return `<tr><td class=\"mono\"><b>${esc(j.id)}</b></td><td>${esc(j.name)}</td><td class=\"mono\">${esc(ros)}</td><td>${nds}</td><td class=\"mono\">${j.matrixCount>1?(j.matrixCount+'x'):'1x'}</td><td class=\"mono\">${j.stepsCount}</td><td><div class=\"row-acts\">");
    out.append("<button class=\"kui-btn sm\" data-kui-control data-cact=\"dry\" data-cwf=\"${esc(w.file)}\" data-cjob=\"${esc(j.id)}\" data-cev=\"${esc(defEv)}\">${IC.eye}${esc(t('ciDry'))}</button>");
    out.append("<button class=\"kui-btn sm primary\" data-kui-control data-cact=\"run\" data-cwf=\"${esc(w.file)}\" data-cjob=\"${esc(j.id)}\" data-cev=\"${esc(defEv)}\">${IC.play}${esc(t('run'))}</button></div></td></tr>`;}).join('');");
    out.append("return `<div class=\"k3s-card\"><div class=\"k3s-card-h\"><div class=\"k3s-bar-l\"><span class=\"k3s-card-title\">${IC.code}${esc(w.name)}</span><span class=\"mono\" style=\"color:var(--muted)\">${esc(w.file)}</span>${evs}</div><div class=\"row-acts\">");
    out.append("<button class=\"kui-btn sm\" data-kui-control data-cact=\"yaml\" data-cwf=\"${esc(w.file)}\">${IC.file}${esc(t('ciYaml'))}</button>");
    out.append("<button class=\"kui-btn sm\" data-kui-control data-cact=\"val\" data-cwf=\"${esc(w.file)}\">${IC.heart}${esc(t('ciValidate'))}</button>");
    out.append("<button class=\"kui-btn sm\" data-kui-control data-cact=\"dry\" data-cwf=\"${esc(w.file)}\" data-cev=\"${esc(defEv)}\">${IC.eye}${esc(t('ciDry'))}</button>");
    out.append("<button class=\"kui-btn sm primary\" data-kui-control data-cact=\"launch\" data-cwf=\"${esc(w.file)}\" data-cev=\"${esc(defEv)}\">${IC.play}${esc(t('run'))}</button></div></div>");
    out.append("<div class=\"k3s-card-b\" style=\"padding:0\"><table class=\"k3s-tbl\"><thead><tr><th>Job ID</th><th>Name</th><th>Runs-on</th><th>DAG Needs</th><th>Matrix</th><th>Steps</th><th>Actions</th></tr></thead><tbody>${jrows}</tbody></table></div></div>`;}).join('');}");

    out.append("function ciRenderRuns(box){const q=(document.getElementById('ci-search').value||'').trim().toLowerCase();const runs=((ciOverview&&ciOverview.runs)||[]).filter(r=>!q||JSON.stringify(r).toLowerCase().includes(q));");
    out.append("if(!runs.length){box.innerHTML='<div class=\"empty\">'+esc(t('ciNoRuns'))+'</div>';return;}");
    out.append("const cur=runs.find(r=>r.id===ciSelRunId)||runs[0];if(cur&&cur.id!==ciSelRunId){ciSelRunId=cur.id;}");
    out.append("const listHtml=`<div class=\"ci-run-list\"><div style=\"display:flex;justify-content:flex-end\"><button class=\"kui-btn sm ghost\" data-kui-control onclick=\"ciClearRuns()\">${IC.trash}${esc(t('ciClearRuns'))}</button></div>`+runs.map(r=>`<div class=\"ci-run-card ${r.id===ciSelRunId?'active':''}\" data-crun=\"${r.id}\"><div class=\"r-top\"><span class=\"mono\"><b>#${r.id} ${esc(r.workflow||'all')}</b></span><span class=\"dur\">${ciDur(r)}</span></div><div class=\"r-tags\">${ciStatusChip(r.status)}<span class=\"chip\">${esc(r.backend)}</span><span class=\"chip\">${esc(r.event)}</span>${r.job?`<span class=\"chip\">${esc(r.job)}</span>`:''}${r.dryrun?'<span class=\"chip\">dry</span>':''}</div></div>`).join('')+'</div>';");
    out.append("const logTxt=ciRunLogs.length?ciRunLogs.map(l=>`${fmtTs(l.tsMs)}  ${l.line}`).join('\\n'):'(waiting for output...)';");
    out.append("const canBtn=(cur&&cur.status==='running')?`<button class=\"kui-btn sm danger\" data-kui-control onclick=\"ciCancelRun(${cur.id})\">${IC.pause}Cancel</button>`:'';");
    out.append("const paneHtml=`<div class=\"ci-log-pane\"><div class=\"k3s-card-h\"><div class=\"k3s-bar-l\"><span class=\"k3s-card-title\">${IC.term}#${cur.id} ${esc(cur.workflow||'all')}${cur.job?(' / '+esc(cur.job)):''}</span>${ciStatusChip(cur.status)}<span class=\"mono\" style=\"color:var(--muted)\">exit ${cur.exitCode}</span></div><div class=\"row-acts\">${canBtn}<button class=\"kui-btn sm\" data-kui-control onclick=\"copyText(ciRunLogs.map(x=>x.line).join('\\n'),t('copied'))\">${IC.copy}${esc(t('copy'))}</button></div></div><div class=\"ci-log-body\" id=\"ci-log-body\">${esc(logTxt)}</div></div>`;");
    out.append("box.innerHTML=`<div class=\"ci-split\">${listHtml}${paneHtml}</div>`;");
    out.append("const lb=document.getElementById('ci-log-body');if(lb)lb.scrollTop=lb.scrollHeight;}");

    out.append("function ciRenderRunners(box){const d=ciRunners||{local:{host:true,kiri:false},k3sConnected:false,pods:null};const pods=k3sItemsOf(d.pods);");
    out.append("let html=`<div class=\"k3s-card\"><div class=\"k3s-card-h\"><span class=\"k3s-card-title\">${IC.srv}Local Runners</span></div><div class=\"k3s-card-b\"><div class=\"insp-grid\">");
    out.append("<div class=\"kv\"><div class=\"kv-k\">Host Process Runner</div><div class=\"kv-v\"><span class=\"chip ok\">Online</span> (-self-hosted)</div></div>");
    out.append("<div class=\"kv\"><div class=\"kv-k\">Kiri OCI Runner</div><div class=\"kv-v\"><span class=\"chip ${d.local&&d.local.kiri?'ok':'warn'}\">${d.local&&d.local.kiri?'Online':'Offline'}</span></div></div>");
    out.append("<div class=\"kv\"><div class=\"kv-k\">K3s Ephemeral Runner Controller</div><div class=\"kv-v\"><span class=\"chip ${d.k3sConnected?'ok':'warn'}\">${d.k3sConnected?'Connected':'Disconnected'}</span> (${pods.length} active pods)</div></div></div></div></div>`;");
    out.append("html+=`<div class=\"k3s-card\"><div class=\"k3s-card-h\"><span class=\"k3s-card-title\">${IC.box}K3s Ephemeral Runner Pods (label: kact.dev/runner=true)</span><button class=\"kui-btn sm primary\" data-kui-control onclick=\"ciOpenRunnerModal()\">${IC.play}${esc(t('ciSpawnRunner'))}</button></div><div class=\"k3s-card-b\" style=\"padding:0\">`;");
    out.append("if(!pods.length){html+='<div class=\"empty\" style=\"padding:24px\">No ephemeral K3s runner pods currently scheduled.</div>';}else{");
    out.append("html+='<table class=\"k3s-tbl\"><thead><tr><th>Tenant NS</th><th>Pod</th><th>Phase</th><th>IP</th><th>Image</th><th>Actions</th></tr></thead><tbody>'+pods.map(p=>{const nm=(p.metadata&&p.metadata.name)||'';const ns=(p.metadata&&p.metadata.namespace)||'default';const ph=(p.status&&p.status.phase)||'Pending';const cc=ph==='Running'||ph==='Succeeded'?'ok':(ph==='Failed'?'err':'warn');const ip=(p.status&&p.status.podIP)||'--';const img=(p.spec&&p.spec.containers&&p.spec.containers[0]&&p.spec.containers[0].image)||'--';");
    out.append("return `<tr><td class=\"mono\">${esc(ns)}</td><td class=\"mono\"><b>${esc(nm)}</b></td><td><span class=\"chip ${cc}\">${esc(ph)}</span></td><td class=\"mono\">${esc(ip)}</td><td class=\"mono\">${esc(img)}</td><td><div class=\"row-acts\"><button class=\"kui-btn sm\" data-kui-control onclick=\"k3sOpenPodLogs('${esc(ns)}','${esc(nm)}')\">${IC.term}${esc(t('logs'))}</button><button class=\"kui-btn sm\" data-kui-control onclick=\"k3sOpenPodExec('${esc(ns)}','${esc(nm)}')\">${IC.play}${esc(t('exec'))}</button><button class=\"kui-btn sm danger\" data-kui-control onclick=\"ciTermRunner('${esc(ns)}','${esc(nm)}')\">${IC.trash}</button></div></td></tr>`;}).join('')+'</tbody></table>';}");
    out.append("html+='</div></div>';box.innerHTML=html;}");

    out.append("function ciRender(){const box=document.getElementById('ci-body');if(!box)return;if(ciTab==='overview')ciRenderOverview(box);else if(ciTab==='workflows')ciRenderWorkflows(box);else if(ciTab==='runs')ciRenderRuns(box);else if(ciTab==='runners')ciRenderRunners(box);}");

    out.append("function ciOpenRunModal(wf,job,ev){const selW=document.getElementById('ci-m-wf');const wfs=(ciOverview&&ciOverview.workflows)||[];");
    out.append("selW.innerHTML=`<option value=\"\">${esc(t('ciAllWfs'))}</option>`+wfs.map(w=>`<option value=\"${esc(w.file)}\">${esc(w.name)} (${esc(w.file)})</option>`).join('');");
    out.append("selW.value=wf||'';document.getElementById('ci-m-job').value=job||'';document.getElementById('ci-m-ev').value=ev||'push';");
    out.append("document.getElementById('ci-run-modal').classList.add('open');}");
    out.append("async function ciSubmitRun(){const workflow=valOf('ci-m-wf'),job=valOf('ci-m-job'),event=valOf('ci-m-ev')||'push',backend=valOf('ci-m-be')||'host',tenantNs=valOf('ci-m-ns')||'default',concurrency=Number(valOf('ci-m-conc')||2),dryrun=document.getElementById('ci-m-dry').getAttribute('aria-checked')==='true';");
    out.append("closeModals();await ciLaunch({workflow,job,event,backend,tenantNs,concurrency,dryrun});}");
    out.append("async function ciLaunch(payload){const d=await ciPost('run',payload);if(!d.ok){toast(d.error||'Failed to start run');return;}toast('Started CI run #'+d.id);ciSelRunId=d.id;ciRunLogs=[];ciRunLogSeq=0;ciTab='runs';ciRenderNav(false);await ciFetchActive(true);}");
    out.append("async function ciCancelRun(id){const d=await ciPost('cancel',{id});toast(d.ok?('Cancelling #'+id):'Cancel failed');setTimeout(()=>ciFetchActive(true),300);}");
    out.append("async function ciClearRuns(){await ciPost('clear-runs',{});ciSelRunId=0;ciRunLogs=[];ciRunLogSeq=0;ciFetchActive(true);}");
    out.append("async function ciValidateAll(file){const d=await ciPost('validate',{file:file||''});if(d.ok)toast('Valid ('+d.workflowCount+' workflows)');else k3sShowJson('Workflow Validation Error',d.error||'Invalid');}");
    out.append("async function ciViewYaml(file){const r=await fetch('/api/ci/workflow-yaml?file='+encodeURIComponent(file));const d=await r.json();if(d.ok)k3sShowJson(file,d.content);else toast(d.error||'Failed');}");

    out.append("function ciOpenRunnerModal(){document.getElementById('ci-runner-modal').classList.add('open');}");
    out.append("async function ciSubmitRunner(){const ns=valOf('ci-r-ns')||'default',name=valOf('ci-r-name'),image=valOf('ci-r-img')||'busybox:1.36',cmd=valOf('ci-r-cmd');closeModals();const d=await ciPost('spawn-runner',{ns,name,image,cmd});toast(d.ok?'Runner pod scheduled':(d.stderr||d.error||'Failed'));ciTab='runners';ciRenderNav(false);ciFetchActive(true);}");
    out.append("async function ciTermRunner(ns,name){if(!confirm(t('confirmDel',{k:'runner pod',n:name})))return;const d=await k3sPost('delete',{kind:'pod',ns,name});toast(d.ok?('Terminated '+name):(d.stderr||'Failed'));ciFetchActive(true);}");

    out.append("document.getElementById('ci-nav').addEventListener('click',e=>{const b=e.target.closest('button[data-ctab]');if(b)ciSelectTab(b.dataset.ctab);});");
    out.append("document.getElementById('ci-body').addEventListener('click',e=>{const rc=e.target.closest('.ci-run-card');if(rc&&rc.dataset.crun){ciSelectRun(Number(rc.dataset.crun));return;}");
    out.append("const b=e.target.closest('button[data-cact]');if(!b)return;const act=b.dataset.cact,wf=b.dataset.cwf||'',job=b.dataset.cjob||'',ev=b.dataset.cev||'push';");
    out.append("if(act==='yaml')ciViewYaml(wf);else if(act==='val')ciValidateAll(wf);else if(act==='launch')ciOpenRunModal(wf,job,ev);else if(act==='dry')ciLaunch({workflow:wf,job,event:ev,backend:'host',dryrun:true,concurrency:2});else if(act==='run')ciLaunch({workflow:wf,job,event:ev,backend:'host',dryrun:false,concurrency:2});});");
}
