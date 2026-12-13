// Infrastructure Layer: KCL File Loader (`kact.kcl` ONLY — zero Tiltfile naming),
// recursive `include` resolution, process env capture, and local `./k3s` kubeconfig discovery.

namespace kcl_loader;

import std;
import os;
import kboot_ddd;
import src.val;
import src.domain.kcl_ctx;
import src.domain.workspace_ctx;

fn is_safe_workspace_rel(rel: const u8[:]) -> bool {
    if rel.len == 0 { return false; }
    if rel[0] == '/' || rel[0] == '\\' { return false; }
    let cleaned = val::path_clean(rel);
    if cleaned[..] == ".." || starts_with(cleaned[..], "../") { return false; }
    return true;
}

fn path_dirname(p: const u8[:]) -> const u8[:] {
    let sl = rfind(p, "/");
    if sl < 0 { return "."; }
    if sl == 0 { return "/"; }
    return p[..sl];
}

fn path_join_rel(base: const u8[:], rel: const u8[:]) -> u8[>..] {
    if rel.len == 0 { return str(base); }
    if rel[0] == '/' { return str(rel); }
    if base.len == 0 || base == "." { return str(rel); }
    if base[base.len - 1] == '/' { return str(base, rel); }
    return str(base, "/", rel);
}

fn collect_process_env(keys_out: u8[..63][>..]&, vals_out: u8[..255][>..]&) {
    keys_out.clear();
    vals_out.clear();
    var raw: u8[>..] = [];
    if !env_all(raw) { return; }
    var pos: i64 = 0;
    while pos < raw.len {
        var end = pos;
        while end < raw.len && raw[end] != 0 && raw[end] != '\n' { end += 1; }
        let line = raw[pos..end];
        let eq = find(line, "=");
        if eq > 0 && eq <= 63 {
            keys_out.push(kboot_ddd::clip(line[..eq], 63));
            vals_out.push(kboot_ddd::clip(line[eq + 1..], 255));
        }
        pos = end + 1;
    }
}

// Resolve `kact.kcl` path (strictly `kact.kcl`, or explicit `-f <path>`).
fn resolve_kcl_path(explicit_file: const u8[:], work_dir: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    if explicit_file.len > 0 {
        let p = path_join_rel(work_dir, explicit_file);
        if file_exists(p[..]) {
            out.append(p[..]);
            return true;
        }
        return false;
    }
    let def_p = path_join_rel(work_dir, "kact.kcl");
    if file_exists(def_p[..]) {
        out.append(def_p[..]);
        return true;
    }
    return false;
}

// Discover kubeconfig prioritizing: workspace.kubeconfig -> $KUBECONFIG -> local ./k3s-data -> ../k3s/k3s-data -> ~/.kube/config
fn resolve_kubeconfig(ws: const workspace_ctx::DevWorkspace&, base_dir: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    if ws.kubeconfig.len > 0 {
        let p = path_join_rel(base_dir, ws.kubeconfig[..]);
        if file_exists(p[..]) { out.append(p[..]); return true; }
    }
    var env_kc: u8[>..] = [];
    if env("KUBECONFIG", env_kc) && env_kc.len > 0 {
        let col = find(env_kc[..], ":");
        let first = if col >= 0 { env_kc[..col] } else { env_kc[..] };
        if file_exists(first) { out.append(first); return true; }
    }
    let c_k3s = path_join_rel(base_dir, ".k3s/kubeconfig.yaml");
    if file_exists(c_k3s[..]) { out.append(c_k3s[..]); return true; }
    let c0 = path_join_rel(base_dir, ".k3s-dev/kubeconfig.yaml");
    if file_exists(c0[..]) { out.append(c0[..]); return true; }
    let c1 = path_join_rel(base_dir, "k3s-data/kubeconfig.yaml");
    if file_exists(c1[..]) { out.append(c1[..]); return true; }
    let c2 = path_join_rel(base_dir, "kubeconfig.yaml");
    if file_exists(c2[..]) { out.append(c2[..]); return true; }
    let c3 = path_join_rel(base_dir, "../k3s/k3s-data/kubeconfig.yaml");
    if file_exists(c3[..]) { out.append(c3[..]); return true; }
    var home: u8[>..] = [];
    if env("HOME", home) && home.len > 0 {
        let c4 = str(home[..], "/.kube/config");
        if file_exists(c4[..]) { out.append(c4[..]); return true; }
    }
    return false;
}

fn load_workspace(kcl_path: const u8[:], cli_arg_keys: const u8[..63][:], cli_arg_vals: const u8[..255][:],
                  ws_out: workspace_ctx::DevWorkspace&, loaded_files_out: u8[..255][>..]&) -> kboot_ddd::DomainError {
    loaded_files_out.clear();
    var ek: u8[..63][>..] = [];
    var ev: u8[..255][>..] = [];
    collect_process_env(ek, ev);

    var queue: u8[..255][>..] = [];
    let root_norm = val::path_clean(kcl_path);
    queue.push(kboot_ddd::clip(root_norm[..], 255));
    var qi: i64 = 0;

    while qi < queue.len {
        if qi >= 32 {
            return kboot_ddd::err_validation("include", "too many included kact.kcl files (max 32)");
        }
        let cur_path = queue[qi][..];
        qi += 1;

        var seen = false;
        for si in loaded_files_out.len {
            if loaded_files_out[si][..] == cur_path { seen = true; break; }
        }
        if seen { continue; }
        loaded_files_out.push(kboot_ddd::clip(cur_path, 255));

        var raw: u8[>..] = [];
        if !read_file(cur_path, raw) {
            return kboot_ddd::err_not_found("kcl_file", str("cannot read KCL config: ", cur_path)[..]);
        }

        var doc = kcl_ctx::KclDoc { .. };
        let perr = kcl_ctx::parse(raw[..], doc);
        if kboot_ddd::is_err(perr) {
            return kboot_ddd::err_validation("kcl_syntax", str(cur_path, ": ", perr.message[..])[..]);
        }

        let prev_inc = ws_out.includes.len;
        let cerr = workspace_ctx::compile_kcl_doc_ex(doc, ek[..], ev[..], cli_arg_keys, cli_arg_vals, ws_out, false);
        if kboot_ddd::is_err(cerr) {
            return cerr;
        }
        let cur_dir = path_dirname(cur_path);
        var inc_i = prev_inc;
        while inc_i < ws_out.includes.len {
            let inc_rel = ws_out.includes[inc_i][..];
            if !is_safe_workspace_rel(inc_rel) {
                return kboot_ddd::err_validation("include", str("include path escapes workspace: ", inc_rel)[..]);
            }
            let child_p = val::path_clean(path_join_rel(cur_dir, inc_rel)[..]);
            queue.push(kboot_ddd::clip(child_p[..], 255));
            inc_i += 1;
        }
    }
    // Validate workspace-contained paths for k8s_source.yaml and live_update.sync.src
    for ki in ws_out.k8s_sources.len {
        for yi in ws_out.k8s_sources[ki].yaml_paths.len {
            let yp = ws_out.k8s_sources[ki].yaml_paths[yi][..];
            if !is_safe_workspace_rel(yp) {
                return kboot_ddd::err_validation("k8s_source.yaml", str("yaml path escapes workspace: ", yp)[..]);
            }
        }
    }
    for ii in ws_out.images.len {
        for si in ws_out.images[ii].live_update.syncs.len {
            let sp = ws_out.images[ii].live_update.syncs[si].src[..];
            if !is_safe_workspace_rel(sp) {
                return kboot_ddd::err_validation("live_update.sync", str("sync src escapes workspace: ", sp)[..]);
            }
        }
    }
    return workspace_ctx::bind_and_validate(ws_out);
}
