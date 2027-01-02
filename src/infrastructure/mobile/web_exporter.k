// Infrastructure Layer: Peach-Style Standalone Pure-K -> WebAssembly + HTML5 Canvas Exporter.
// Compiles user `app.k` via `k --standalone --target wasm32-wasip1` + `zig cc -target wasm32-wasi -mexec-model=reactor`
// into a self-contained static web preview (`app.wasm` + `index.html`, zero npm/Node/CDN dependencies)
// that decodes KMOB v1/v2 binary DrawLists directly onto an interactive browser Canvas!

namespace mobile_web_exporter;

import std;
import os;
import .host_exec;
import src.domain.mobile.toolchain;

fn write_preview_html(html_path: const u8[:], app_name: const u8[:]) -> bool {
    var h: u8[>..] = [];
    h.append("<!doctype html>\n<html lang=\"en\">\n<head>\n<meta charset=\"utf-8\">\n");
    h.append("<meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">\n");
    h.append("<title>"); h.append(app_name); h.append(" — KMobile Pure-K Web Preview (KMOB v3 Wasm)</title>\n");
    h.append("<style>\n");
    h.append("*{box-sizing:border-box}body{margin:0;min-height:100vh;display:flex;flex-direction:column;align-items:center;justify-content:center;background:#09090b;color:#f4f4f5;font:13px/1.4 -apple-system,BlinkMacSystemFont,'SF Pro Text',sans-serif}\n");
    h.append(".hdr{display:flex;gap:10px;align-items:center;margin-bottom:14px;padding:8px 14px;border-radius:10px;background:#18181b;border:1px solid #27272a}\n");
    h.append(".badge{padding:2px 8px;border-radius:999px;background:#14532d;color:#4ade80;font-weight:600;font-size:11px}\n");
    h.append(".bezel{padding:12px;border-radius:46px;background:#0c0e12;border:2px solid #3f3f46;box-shadow:0 24px 64px rgba(0,0,0,.6)}\n");
    h.append("canvas{display:block;border-radius:36px;cursor:pointer;touch-action:none}\n");
    h.append("button{background:#27272a;color:#f4f4f5;border:1px solid #3f3f46;border-radius:7px;padding:4px 10px;cursor:pointer;font-size:12px}\n");
    h.append("</style>\n</head>\n<body>\n");
    h.append("<div class=\"hdr\"><strong>"); h.append(app_name); h.append("</strong><span class=\"badge\" id=\"st\">Loading Wasm...</span><button id=\"thm\">Toggle Theme</button><button id=\"rst\">Reset</button></div>\n");
    h.append("<div class=\"bezel\"><canvas id=\"cv\" width=\"393\" height=\"852\" style=\"width:393px;height:852px\"></canvas></div>\n");
    h.append("<script>\n");
    h.append("const cv=document.getElementById('cv'),ctx=cv.getContext('2d'),st=document.getElementById('st');\n");
    h.append("let ex=null,mem=null,dark=1,frameNo=0,lastHash=0;const kmImages=new Map();\n");
    h.append("const dv=()=>new DataView(mem.buffer);\n");
    h.append("function rgba(u){return `rgba(${(u>>>24)&255},${(u>>>16)&255},${(u>>>8)&255},${(u&255)/255})`;}\n");
    h.append("function rrect(x,y,w,h,r){ctx.beginPath();ctx.roundRect(x,y,w,h,Math.max(0,r));}\n");
    h.append("function renderKmob(buf){\n");
    h.append("  const v=new DataView(buf.buffer,buf.byteOffset,buf.byteLength);\n");
    h.append("  if(buf.byteLength<32||v.getUint32(0,true)!==0x4B4D4F42)return;\n");
    h.append("  const ver=v.getUint16(4,true),opCnt=v.getUint16(14,true),semCnt=v.getUint16(16,true),txtLen=v.getInt32(20,true);\n");
    h.append("  const txtBase=32+opCnt*40+semCnt*24;if(txtBase+txtLen>buf.byteLength)return;\n");
    h.append("  const dec=new TextDecoder();\n");
    h.append("  ctx.fillStyle=rgba(v.getUint32(24,true));ctx.fillRect(0,0,cv.width,cv.height);\n");
    h.append("  for(let i=0,p=32;i<opCnt;i++,p+=40){\n");
    h.append("    const k=v.getInt32(p,true),x=v.getInt32(p+4,true),y=v.getInt32(p+8,true),w=v.getInt32(p+12,true),h=v.getInt32(p+16,true);\n");
    h.append("    const ra=v.getUint32(p+20,true),rad=ra&65535,aux=(ra>>>16)&65535;\n");
    h.append("    const fill=v.getUint32(p+24,true),border=v.getUint32(p+28,true),aux2=v.getInt32(p+32,true),tp=v.getUint32(p+36,true);\n");
    h.append("    const tOff=tp&65535,tLen=(tp>>>16)&65535;\n");
    h.append("    if(k===1||k===10){\n");
    h.append("      rrect(x,y,w,h,rad);if((fill&255)>0){ctx.fillStyle=rgba(fill);ctx.fill();}\n");
    h.append("      if(k===1&&aux>0&&(border&255)>0){ctx.lineWidth=aux;ctx.strokeStyle=rgba(border);ctx.stroke();}\n");
    h.append("    }else if(k===5){\n");
    h.append("      ctx.save();ctx.shadowColor=rgba(fill);ctx.shadowBlur=aux>0?aux:8;ctx.shadowOffsetY=2;ctx.fillStyle=rgba(fill);rrect(x,y,w,h,rad);ctx.fill();ctx.restore();\n");
    h.append("    }else if(k===11){\n");
    h.append("      const img=kmImages.get(aux);\n");
    h.append("      ctx.save();rrect(x,y,w,h,rad);ctx.clip();\n");
    h.append("      if(img&&w>0&&h>0){ctx.drawImage(img,x,y,w,h);}else{ctx.fillStyle=(fill&255)>0?rgba(fill):'rgba(56,72,96,1)';ctx.fillRect(x,y,w,h);}\n");
    h.append("      ctx.restore();\n");
    h.append("    }else if(k===2&&tLen>0&&tOff+tLen<=txtLen){\n");
    h.append("      const s=dec.decode(buf.subarray(txtBase+tOff,txtBase+tOff+tLen));\n");
    h.append("      const fsz=aux>0?aux/10:13;const wt=aux2&1023;const al=(aux2>>>10)&3;ctx.font=`${wt>=600?600:400} ${fsz}px -apple-system,sans-serif`;\n");
    h.append("      ctx.fillStyle=rgba(fill);ctx.textBaseline='top';ctx.textAlign=al===1?'center':(al===2?'right':'left');\n");
    h.append("      const tx=al===1?(x+(w>0?w/2:0)):(al===2?(x+(w>0?w:0)):x);ctx.fillText(s,tx,y,w>0?w:600);ctx.textAlign='left';\n");
    h.append("    }else if(k===3){ctx.save();rrect(x,y,w,h,rad);ctx.clip();}\n");
    h.append("    else if(k===4){ctx.restore();}\n");
    h.append("    else if(k===7){ctx.save();if(aux2>0&&aux2<255)ctx.globalAlpha=aux2/255;}\n");
    h.append("    else if(k===8){ctx.restore();}\n");
    h.append("    else if(k===9){ctx.translate(x,y);}\n");
    h.append("    else if(k===6){ctx.strokeStyle=rgba(fill);ctx.lineWidth=aux>0?aux/10:1.5;ctx.beginPath();ctx.moveTo(x,y);ctx.lineTo(w,h);ctx.stroke();}\n");
    h.append("  }\n");
    h.append("  st.textContent=`KMOB v${ver} · ${opCnt} ops · Wasm Live`;\n");
    h.append("}\n");
    h.append("function pullWasmFrame(){\n");
    h.append("  if(!ex)return;\n");
    h.append("  if(ex.kact_mobile_tick)ex.kact_mobile_tick(++frameNo,Math.floor(performance.now()));\n");
    h.append("  const n=ex.kact_mobile_render_frame();if(n<32||n>524288)return;\n");
    h.append("  let buf;\n");
    h.append("  const fp=ex.kact_mobile_frame_ptr?Number(ex.kact_mobile_frame_ptr()):0;\n");
    h.append("  if(fp>0&&fp+n<=mem.buffer.byteLength){buf=new Uint8Array(mem.buffer,fp,n);}\n");
    h.append("  else{const words=(n+3)>>2;buf=new Uint8Array(words*4);for(let i=0;i<words;i++){const w=ex.kact_mobile_frame_u32(i)>>>0;buf[i*4]=w&255;buf[i*4+1]=(w>>>8)&255;buf[i*4+2]=(w>>>16)&255;buf[i*4+3]=(w>>>24)&255;}buf=buf.subarray(0,n);}\n");
    h.append("  let h=2166136261>>>0;for(let i=0;i<n;i++)h=Math.imul(h^buf[i],16777619)>>>0;\n");
    h.append("  if(h!==lastHash){lastHash=h;renderKmob(buf);}\n");
    h.append("}\n");
    h.append("const wasi={args_sizes_get:(a,b)=>{dv().setUint32(a,0,true);dv().setUint32(b,0,true);return 0},args_get:()=>0,environ_sizes_get:(a,b)=>{dv().setUint32(a,0,true);dv().setUint32(b,0,true);return 0},environ_get:()=>0,clock_time_get:(i,p,o)=>{dv().setBigUint64(o,BigInt(Date.now())*1000000n,true);return 0},fd_write:(f,iv,l,nw)=>{let t=0;for(let i=0;i<l;i++)t+=dv().getUint32(iv+i*8+4,true);dv().setUint32(nw,t,true);return 0},fd_read:(f,iv,l,nr)=>{dv().setUint32(nr,0,true);return 0},fd_close:()=>0,fd_seek:()=>0,fd_fdstat_get:()=>0,fd_fdstat_set_flags:()=>0,fd_prestat_get:()=>8,fd_prestat_dir_name:()=>8,path_open:()=>8,path_filestat_get:()=>8,proc_exit:()=>{},random_get:(b,l)=>{crypto.getRandomValues(new Uint8Array(mem.buffer,b,l));return 0},poll_oneoff:()=>0,fd_filestat_get:()=>0,fd_readdir:()=>0,path_create_directory:()=>8,path_unlink_file:()=>8,path_remove_directory:()=>8,path_rename:()=>8,sched_yield:()=>0};\n");
    h.append("function kmUploadRgba(id,w,h,ptr,len){const p=Number(ptr);if(id<1||w<1||h<1||len!==w*h*4)return 0;const oc=document.createElement('canvas');oc.width=w;oc.height=h;const c2=oc.getContext('2d');c2.putImageData(new ImageData(new Uint8ClampedArray(mem.buffer.slice(p,p+len)),w,h),0,0);kmImages.set(id,oc);queueMicrotask(pullWasmFrame);return 1;}\n");
    h.append("function kmUploadEnc(id,ptr,len){const p=Number(ptr);if(id<1||len<=0)return 0;const blob=new Blob([new Uint8Array(mem.buffer,p,len)]);createImageBitmap(blob).then(bm=>{kmImages.set(id,bm);lastHash=0;pullWasmFrame();}).catch(()=>{});return 1;}\n");
    h.append("const kmEnv={kmobile_host_request_redraw:()=>queueMicrotask(pullWasmFrame),kmobile_host_upload_image_rgba:kmUploadRgba,kmobile_host_upload_image_encoded:(id,p,l)=>kmUploadEnc(id,p,l),kmobile_host_evict_image:(id)=>{kmImages.delete(id);},kmobile_host_haptic:()=>{},kmobile_host_set_clipboard:(p,l)=>{try{const o=Number(p);navigator.clipboard&&navigator.clipboard.writeText(new TextDecoder().decode(new Uint8Array(mem.buffer,o,l)));}catch(_){}},kmobile_host_get_clipboard:()=>0,kmobile_host_sandbox_dir:()=>0,kmobile_host_open_url:(p,l)=>{try{const o=Number(p);const u=new TextDecoder().decode(new Uint8Array(mem.buffer,o,l));if(/^https?:\\/\\//i.test(u)){window.open(u,'_blank','noopener');return 1;}}catch(_){}return 0;},kmobile_host_pick_media:()=>{},kmobile_host_audio_record_start:()=>0,kmobile_host_audio_record_stop:()=>0,kmobile_host_audio_play:()=>0,kmobile_host_audio_stop:()=>{},kmobile_host_notify:()=>{},kmobile_host_request_permission:()=>{},kmobile_host_measure_text:()=>0,kmobile_host_http_request:()=>-1,kmobile_host_audio_level:()=>0,kmobile_host_save_image:()=>0,kmobile_host_share_file:()=>0,kmobile_host_set_badge:()=>{}};\n");
    h.append("fetch('app.wasm').then(r=>r.arrayBuffer()).then(b=>WebAssembly.instantiate(b,{wasi_snapshot_preview1:wasi,env:kmEnv})).then(({instance})=>{\n");
    h.append("  ex=instance.exports;mem=ex.memory;if(ex._initialize)ex._initialize();ex.k_init(0,0);ex.kact_mobile_init(393,852,3);pullWasmFrame();\n");
    h.append("}).catch(e=>{st.textContent='Wasm load error: '+e.message;});\n");
    h.append("let pDown=false;\n");
    h.append("function sendTouch(ph,e){if(!ex)return;const r=cv.getBoundingClientRect();ex.kact_mobile_touch(ph,Math.round(e.clientX-r.left),Math.round(e.clientY-r.top),e.pointerId||0);lastHash=0;pullWasmFrame();}\n");
    h.append("cv.addEventListener('pointerdown',e=>{pDown=true;sendTouch(0,e);});\n");
    h.append("cv.addEventListener('pointermove',e=>{if(pDown)sendTouch(1,e);});\n");
    h.append("cv.addEventListener('pointerup',e=>{if(pDown){pDown=false;sendTouch(2,e);}});\n");
    h.append("cv.addEventListener('pointercancel',e=>{if(pDown){pDown=false;sendTouch(3,e);}});\n");
    h.append("window.addEventListener('keydown',e=>{if(!ex)return;if(e.key==='Backspace'){ex.kact_mobile_key(0,1);lastHash=0;pullWasmFrame();}else if(e.key.length===1){ex.kact_mobile_key(e.key.codePointAt(0),0);lastHash=0;pullWasmFrame();}});\n");
    h.append("document.getElementById('thm').onclick=()=>{if(!ex)return;dark=dark?0:1;ex.kact_mobile_set_viewport(393,852,3,36,24,dark);lastHash=0;pullWasmFrame();};\n");
    h.append("document.getElementById('rst').onclick=()=>{if(!ex)return;ex.kact_mobile_init(393,852,3);lastHash=0;pullWasmFrame();};\n");
    h.append("</script>\n</body>\n</html>\n");
    return write_file(html_path, h[..]);
}

fn export_web_preview(project_dir: const u8[:], entry_file: const u8[:], app_name: const u8[:],
                      out_dir: const u8[:], html_out: u8[>..]&, log_out: u8[>..]&) -> bool {
    html_out.clear();
    log_out.clear();
    if !mobile_toolchain_ctx::validate_app_name(app_name) {
        log_out.append("invalid app_name");
        return false;
    }
    var k_bin: u8[>..] = [];
    if !host_exec::find_bin("k", k_bin) {
        log_out.append("k compiler not found on PATH");
        return false;
    }
    var zig_bin: u8[>..] = [];
    if !host_exec::find_bin("zig", zig_bin) {
        log_out.append("zig compiler not found on PATH (required for wasm32-wasi export)");
        return false;
    }

    let dist = if out_dir.len > 0 { str(out_dir) } else { str(project_dir, "/build/mobile/web") };
    let _ = host_exec::mkdir_all(dist[..]);
    let rel_c = "build/mobile/web/kact_wasm_app.c";
    let rel_h = "build/mobile/web/kact_wasm_app.h";
    let full_c = str(project_dir, "/", rel_c);
    let _ = host_exec::mkdir_all(str(project_dir, "/build/mobile/web")[..]);
    let wasm_p = str(dist[..], "/app.wasm");
    let html_p = str(dist[..], "/index.html");

    // Step 1: Emit Pure-K WASI C11 via `k --standalone --target wasm32-wasip1`
    var kargs: u8[>..] = [];
    host_exec::push_arg(kargs, "-c");
    host_exec::push_arg(kargs, "cd \"$1\" && shift && exec \"$@\"");
    host_exec::push_arg(kargs, "--");
    host_exec::push_arg(kargs, project_dir);
    host_exec::push_arg(kargs, k_bin[..]);
    host_exec::push_arg(kargs, "-o");
    host_exec::push_arg(kargs, rel_c);
    host_exec::push_arg(kargs, "--standalone");
    host_exec::push_arg(kargs, "--target");
    host_exec::push_arg(kargs, "wasm32-wasip1");
    host_exec::push_arg(kargs, "--header");
    host_exec::push_arg(kargs, rel_h);
    if file_exists(str(project_dir, "/k.lock")[..]) { host_exec::push_arg(kargs, "--locked"); }
    host_exec::push_arg(kargs, entry_file);
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    let krc = host_exec::run_bin("/bin/sh", kargs[..], "", sout, serr, 90000);
    if serr.len > 0 { log_out.append(serr[..]); }
    if krc != 0 || !file_exists(full_c[..]) {
        log_out.append("k --standalone --target wasm32-wasip1 failed");
        return false;
    }

    var hdr_txt: u8[>..] = [];
    let _ = read_file(str(project_dir, "/", rel_h)[..], hdr_txt);
    // Write explicit fail-closed Wasm `env` import header for all 18 kmobile_host_* C-ABI callbacks
    let host_h = str(project_dir, "/build/mobile/web/kmobile_wasm_host.h");
    var hh: u8[>..] = [];
    hh.append("#pragma once\n#include <stdint.h>\n");
    hh.append("#define KM_IMP(n) __attribute__((import_module(\"env\"), import_name(#n)))\n");
    hh.append("KM_IMP(kmobile_host_request_redraw) extern void kmobile_host_request_redraw(void);\n");
    hh.append("KM_IMP(kmobile_host_upload_image_rgba) extern int32_t kmobile_host_upload_image_rgba(int32_t, int32_t, int32_t, uint64_t, int32_t);\n");
    hh.append("KM_IMP(kmobile_host_upload_image_encoded) extern int32_t kmobile_host_upload_image_encoded(int32_t, uint64_t, int32_t, int32_t);\n");
    hh.append("KM_IMP(kmobile_host_evict_image) extern void kmobile_host_evict_image(int32_t);\n");
    hh.append("KM_IMP(kmobile_host_haptic) extern void kmobile_host_haptic(int32_t);\n");
    hh.append("KM_IMP(kmobile_host_set_clipboard) extern void kmobile_host_set_clipboard(uint64_t, int32_t);\n");
    hh.append("KM_IMP(kmobile_host_get_clipboard) extern int32_t kmobile_host_get_clipboard(uint64_t, int32_t);\n");
    hh.append("KM_IMP(kmobile_host_sandbox_dir) extern int32_t kmobile_host_sandbox_dir(uint64_t, int32_t);\n");
    hh.append("KM_IMP(kmobile_host_open_url) extern int32_t kmobile_host_open_url(uint64_t, int32_t);\n");
    hh.append("KM_IMP(kmobile_host_pick_media) extern void kmobile_host_pick_media(int32_t, int32_t);\n");
    hh.append("KM_IMP(kmobile_host_audio_record_start) extern int32_t kmobile_host_audio_record_start(uint64_t, int32_t, int32_t);\n");
    hh.append("KM_IMP(kmobile_host_audio_record_stop) extern int32_t kmobile_host_audio_record_stop(void);\n");
    hh.append("KM_IMP(kmobile_host_audio_play) extern int32_t kmobile_host_audio_play(uint64_t, int32_t);\n");
    hh.append("KM_IMP(kmobile_host_audio_stop) extern void kmobile_host_audio_stop(void);\n");
    hh.append("KM_IMP(kmobile_host_notify) extern void kmobile_host_notify(int32_t, uint64_t, int32_t, uint64_t, int32_t);\n");
    hh.append("KM_IMP(kmobile_host_request_permission) extern void kmobile_host_request_permission(int32_t);\n");
    hh.append("KM_IMP(kmobile_host_measure_text) extern int32_t kmobile_host_measure_text(uint64_t, int32_t, int32_t, int32_t, int32_t, uint64_t, uint64_t);\n");
    hh.append("KM_IMP(kmobile_host_http_request) extern int32_t kmobile_host_http_request(uint64_t, int32_t, uint64_t, int32_t, uint64_t, int32_t, uint64_t, int32_t, uint64_t, int32_t, uint64_t, int32_t, uint64_t);\n");
    hh.append("KM_IMP(kmobile_host_audio_level) extern int32_t kmobile_host_audio_level(void);\n");
    hh.append("KM_IMP(kmobile_host_save_image) extern int32_t kmobile_host_save_image(uint64_t, int32_t);\n");
    hh.append("KM_IMP(kmobile_host_share_file) extern int32_t kmobile_host_share_file(uint64_t, int32_t, uint64_t, int32_t);\n");
    hh.append("KM_IMP(kmobile_host_set_badge) extern void kmobile_host_set_badge(int32_t);\n");
    let _ = write_file(host_h[..], hh[..]);
    // Step 2: Compile Wasm Reactor exporting all present kact_mobile_* / kmobile_* C-ABI functions
    var zargs: u8[>..] = [];
    host_exec::push_arg(zargs, "cc");
    host_exec::push_arg(zargs, "-target"); host_exec::push_arg(zargs, "wasm32-wasi");
    host_exec::push_arg(zargs, "-mexec-model=reactor");
    host_exec::push_arg(zargs, "-O1"); host_exec::push_arg(zargs, "-w");
    host_exec::push_arg(zargs, "-include"); host_exec::push_arg(zargs, host_h[..]);
    host_exec::push_arg(zargs, "-Wl,--export=_initialize");
    host_exec::push_arg(zargs, "-Wl,--export=k_init");
    host_exec::push_arg(zargs, "-Wl,--export=kact_mobile_init");
    host_exec::push_arg(zargs, "-Wl,--export=kact_mobile_set_viewport");
    if find(hdr_txt[..], "kact_mobile_tick(") >= 0 { host_exec::push_arg(zargs, "-Wl,--export=kact_mobile_tick"); }
    host_exec::push_arg(zargs, "-Wl,--export=kact_mobile_touch");
    host_exec::push_arg(zargs, "-Wl,--export=kact_mobile_pinch");
    host_exec::push_arg(zargs, "-Wl,--export=kact_mobile_key");
    if find(hdr_txt[..], "kmobile_ime_event(") >= 0 { host_exec::push_arg(zargs, "-Wl,--export=kmobile_ime_event"); }
    if find(hdr_txt[..], "kmobile_set_keyboard_height(") >= 0 { host_exec::push_arg(zargs, "-Wl,--export=kmobile_set_keyboard_height"); }
    host_exec::push_arg(zargs, "-Wl,--export=kact_mobile_render_frame");
    host_exec::push_arg(zargs, "-Wl,--export=kact_mobile_frame_u32");
    if find(hdr_txt[..], "kact_mobile_frame_ptr(") >= 0 { host_exec::push_arg(zargs, "-Wl,--export=kact_mobile_frame_ptr"); }
    host_exec::push_arg(zargs, full_c[..]);
    host_exec::push_arg(zargs, "-o"); host_exec::push_arg(zargs, wasm_p[..]);
    sout.clear(); serr.clear();
    let zrc = host_exec::run_bin(zig_bin[..], zargs[..], "", sout, serr, 120000);
    if serr.len > 0 { log_out.append(serr[..]); }
    if zrc != 0 || !file_exists(wasm_p[..]) {
        log_out.append("zig cc wasm32-wasi link failed");
        return false;
    }

    if !write_preview_html(html_p[..], app_name) {
        log_out.append("failed writing index.html");
        return false;
    }
    html_out.append(html_p[..]);
    log_out.append(str("exported Pure-K Wasm + Canvas KMOB v2 web preview to ", dist[..])[..]);
    return true;
}
