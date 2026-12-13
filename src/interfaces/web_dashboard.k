// Interfaces Layer: Embedded Single-File Pure HTML/CSS/ES6 Web Dashboard (http://127.0.0.1:10350/)
// Zero Node/npm/React runtime dependency; communicates with Control API via /api/v1alpha1/view & /api/control/*.

namespace web_dashboard;

import std;

fn render_html(out: u8[>..]&) {
    out.clear();
    out.append("<!DOCTYPE html><html lang=\"en\"><head><meta charset=\"utf-8\">");
    out.append("<meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">");
    out.append("<title>kact dev dashboard</title><style>");
    out.append(":root{--bg:#0b1020;--panel:#121a30;--border:#233055;--text:#e6edf7;--muted:#8b9bb8;--ok:#22c55e;--warn:#f59e0b;--err:#ef4444;--live:#38bdf8;--accent:#6366f1}");
    out.append("*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--text);font-family:-apple-system,BlinkMacSystemFont,Segoe UI,Roboto,monospace;height:100vh;display:flex;flex-direction:column}");
    out.append("header{display:flex;align-items:center;justify-content:space-between;padding:10px 16px;background:var(--panel);border-bottom:1px solid var(--border)}");
    out.append(".brand{font-weight:700;font-size:15px;letter-spacing:.3px}.badge{font-size:11px;padding:2px 8px;border-radius:999px;background:#1e293b;color:var(--live);margin-left:8px}");
    out.append("main{flex:1;display:flex;min-height:0}.sidebar{width:340px;border-right:1px solid var(--border);overflow-y:auto;padding:10px;background:#0e1528}");
    out.append(".card{padding:10px 12px;margin-bottom:8px;border:1px solid var(--border);border-radius:8px;background:var(--panel);cursor:pointer;transition:border-color .15s}");
    out.append(".card.active{border-color:var(--accent)}.card.disabled{opacity:.55}.row{display:flex;align-items:center;justify-content:space-between;gap:6px}");
    out.append(".dot{width:9px;height:9px;border-radius:50%;display:inline-block;margin-right:6px}.dot.ok{background:var(--ok)}.dot.pending,.dot.in_progress{background:var(--warn)}.dot.error{background:var(--err)}.dot.none,.dot.not_applicable{background:#64748b}");
    out.append(".meta{font-size:11px;color:var(--muted);margin-top:4px;word-break:break-all}.btns{display:flex;gap:6px;margin-top:8px;flex-wrap:wrap}");
    out.append("button{background:#1e2a4a;color:var(--text);border:1px solid var(--border);border-radius:5px;padding:3px 8px;font-size:11px;cursor:pointer}button:hover{border-color:var(--live)}button.danger{border-color:#7f1d1d;color:#fca5a5}");
    out.append(".logs-wrap{flex:1;display:flex;flex-direction:column;min-width:0}.toolbar{padding:8px 14px;border-bottom:1px solid var(--border);display:flex;align-items:center;justify-content:space-between;background:var(--panel);font-size:12px}");
    out.append("#logs{flex:1;overflow-y:auto;padding:12px 14px;font-size:12px;line-height:1.5;white-space:pre-wrap;font-family:ui-monospace,SFMono-Regular,Menlo,monospace}");
    out.append(".ln-ok{color:#86efac}.ln-error{color:#fca5a5}.ln-live{color:#7dd3fc}.ln-info{color:#cbd5e1}");
    out.append("input{background:#0b1020;color:var(--text);border:1px solid var(--border);border-radius:5px;padding:4px 8px;font-size:12px}");
    out.append("</style></head><body>");
    out.append("<header><div><span class=\"brand\">kact dev</span><span id=\"ws\" class=\"badge\">loading...</span><span id=\"summary\" class=\"badge\"></span></div>");
    out.append("<div><input id=\"filter\" placeholder=\"Filter resources...\" oninput=\"render()\"> <button class=\"danger\" onclick=\"ctrl('down','')\">Stop Session</button></div></header>");
    out.append("<main><aside class=\"sidebar\" id=\"resources\"></aside><section class=\"logs-wrap\">");
    out.append("<div class=\"toolbar\"><span id=\"log-title\">All Logs</span><div><button onclick=\"sel='';render();refresh(true)\">All</button> <button onclick=\"clearLogs()\">Clear</button></div></div>");
    out.append("<div id=\"logs\"></div></section></main><script>");
    out.append("let sel='',lastSeq=0,state={session:{},resources:[]},logLines=[];");
    out.append("async function ctrl(action,name,extra){await fetch('/api/control/'+action,{method:'POST',headers:{'Content-Type':'application/json','X-Kact-Control':'1'},body:JSON.stringify(Object.assign({name},extra||{}))});setTimeout(()=>refresh(false),120);}");
    out.append("function clearLogs(){logLines=[];document.getElementById('logs').innerHTML='';}");
    out.append("function esc(s){return String(s||'').replace(/[&<>\"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','\"':'&quot;',\"'\":'&#39;'}[c]));}");
    out.append("function render(){const f=(document.getElementById('filter').value||'').toLowerCase();const box=document.getElementById('resources');");
    out.append("const s=state.session||{};document.getElementById('ws').textContent=(s.workspace||'kact')+' ('+(s.mode||'up')+')';");
    out.append("const rs=state.resources||[];const okc=rs.filter(r=>!r.disabled&&r.updateStatus==='ok'&&(r.runtimeStatus==='ok'||r.runtimeStatus==='not_applicable')).length;");
    out.append("document.getElementById('summary').textContent=okc+'/'+rs.length+' Ready';");
    out.append("box.innerHTML=rs.filter(r=>!f||r.name.toLowerCase().includes(f)).map(r=>{");
    out.append("const st=r.disabled?'none':(r.updateStatus==='error'||r.runtimeStatus==='error'?'error':(r.updateStatus==='in_progress'||r.updateStatus==='pending'?'pending':(r.runtimeStatus==='ok'||r.runtimeStatus==='not_applicable'?'ok':'pending')));");
    out.append("const lu=r.liveUpdateCount>0?`<span class=\"badge\">LU ${r.liveUpdateCount}</span>`:'';");
    out.append("const pod=r.podName?`Pod: ${esc(r.podName)} (${esc(r.podIP||'pending')})`:(r.kind==='local'?'Local resource':'');");
    out.append("const err=r.lastError?`<div class=\"meta\" style=\"color:#fca5a5\">${esc(r.lastError)}</div>`:'';");
    out.append("const hold=r.holdReason?`<div class=\"meta\" style=\"color:#fcd34d\">Hold: ${esc(r.holdReason)}</div>`:'';");
    out.append("return `<div class=\"card ${sel===r.name?'active':''} ${r.disabled?'disabled':''}\" onclick=\"sel='${esc(r.name)}';render();renderLogs()\">");
    out.append("<div class=\"row\"><div><span class=\"dot ${st}\"></span><b>${esc(r.name)}</b>${lu}</div><span class=\"meta\">${r.lastDurationMs||0} ms</span></div>");
    out.append("<div class=\"meta\">update=${esc(r.updateStatus)} · runtime=${esc(r.runtimeStatus)} · mode=${esc(r.lastBuildMode)}</div>");
    out.append("${pod?`<div class=\"meta\">${pod}</div>`:''}${hold}${err}");
    out.append("<div class=\"btns\" onclick=\"event.stopPropagation()\">");
    out.append("<button onclick=\"ctrl('trigger','${esc(r.name)}',{force:false})\">Trigger</button>");
    out.append("<button onclick=\"ctrl('trigger','${esc(r.name)}',{force:true})\">Rebuild</button>");
    out.append("<button onclick=\"ctrl('${r.disabled?'enable':'disable'}','${esc(r.name)}')\">${r.disabled?'Enable':'Disable'}</button>");
    out.append("</div></div>`;}).join('');");
    out.append("document.getElementById('log-title').textContent=sel?('Logs: '+sel):'All Logs';renderLogs();}");
    out.append("function renderLogs(){const el=document.getElementById('logs');const filtered=sel?logLines.filter(l=>l.resource===sel):logLines;");
    out.append("el.innerHTML=filtered.slice(-400).map(l=>`<div class=\"ln-${esc(l.level)}\">[${esc(l.resource)}] ${esc(l.line)}</div>`).join('');el.scrollTop=el.scrollHeight;}");
    out.append("async function refresh(reset){try{const r=await fetch('/api/v1alpha1/view?after='+lastSeq);const d=await r.json();state=d;");
    out.append("if(d.logs&&d.logs.length){for(const l of d.logs){logLines.push(l);if(l.seq>lastSeq)lastSeq=l.seq;}if(logLines.length>1200)logLines=logLines.slice(-800);}");
    out.append("render();}catch(e){}}");
    out.append("refresh(true);setInterval(()=>refresh(false),600);</script></body></html>");
}
