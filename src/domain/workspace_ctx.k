// Domain Layer (ZERO I/O): DevWorkspace Aggregate, Tilt-equivalent Resource Specs,
// DAG Cycle Verification, Allow-Context Security Policy, and Pure YAML Image Rewriting.

namespace workspace_ctx;

import std;
import kboot_ddd;
import .kcl_ctx;

let TRIGGER_AUTO: i32   = 0;
let TRIGGER_MANUAL: i32 = 1;

let RES_K8S: i32   = 0;
let RES_LOCAL: i32 = 1;

struct WorkspaceSettings {
    max_parallel_updates: i32 = 3,
    k8s_upsert_timeout_sec: i32 = 60,
    ci_timeout_sec: i32 = 300,
    suppress_unused_image_warnings: bool = false,
}

struct ArgDef {
    name: u8[..63] = "",
    arg_type: u8[..15] = "string", // string | bool | int
    default_val: u8[..255] = "",
    usage: u8[..255] = "",
}

struct SyncRule {
    src: u8[..255] = "",
    dst: u8[..255] = "",
}

struct RunRule {
    cmd: u8[..511] = "",
    triggers: u8[..255][..8] = [],
}

struct LiveUpdateSpec {
    enabled: bool = false,
    fall_back_on: u8[..255][..16] = [],
    syncs: SyncRule[..16] = [],
    runs: RunRule[..8] = [],
    restart_container: bool = false,
}

struct ImageSpec {
    name: u8[..63] = "",
    ref: u8[..255] = "",
    context: u8[..255] = ".",
    dockerfile: u8[..255] = "",
    custom_cmd: u8[..511] = "",
    only: u8[..255][..16] = [],
    ignore: u8[..255][..16] = [],
    build_arg_keys: u8[..63][..16] = [],
    build_arg_vals: u8[..255][..16] = [],
    live_update: LiveUpdateSpec = LiveUpdateSpec { .. },
}

struct K8sSourceSpec {
    name: u8[..63] = "",
    yaml_paths: u8[..255][..32] = [],
    helm_chart: u8[..255] = "",
    helm_release: u8[..63] = "",
    helm_values: u8[..255][..8] = [],
    helm_sets: u8[..255][..16] = [],
    kustomize_dir: u8[..255] = "",
}

struct PortForwardSpec {
    local_port: i32 = 0,
    container_port: i32 = 0,
    host: u8[..63] = "127.0.0.1",
}

struct ResourceLink {
    name: u8[..63] = "",
    url: u8[..255] = "",
}

struct DevResource {
    name: u8[..63] = "",
    kind: i32 = 0, // RES_K8S | RES_LOCAL
    workload: u8[..63] = "",
    ns: u8[..63] = "default",
    image_ref: u8[..255] = "",
    image_idx: i32 = -1,
    // Local resource fields
    cmd: u8[..511] = "",
    serve_cmd: u8[..511] = "",
    dir: u8[..255] = ".",
    deps: u8[..255][..16] = [],
    readiness_url: u8[..255] = "",
    // Shared scheduling & UI fields
    sidebar: bool = true,
    cmd_timeout_sec: i32 = 0,
    labels: u8[..63][..8] = [],
    resource_deps: u8[..63][..16] = [],
    port_forwards: PortForwardSpec[..8] = [],
    links: ResourceLink[..8] = [],
    objects: u8[..127][..16] = [],
    trigger_mode: i32 = 0, // TRIGGER_AUTO | TRIGGER_MANUAL
    auto_init: bool = true,
}

struct MobileAppSpec {
    name: u8[..63] = "",
    entry: u8[..255] = "app.k",
    bundle_id: u8[..127] = "dev.kense.mobile",
    device: u8[..31] = "iphone-16-pro",
    scheme: u8[..31] = "kact",
    platforms: u8[..31][..4] = [],
}

root struct DevWorkspace {
    name: u8[..63] = "kact-dev",
    kubeconfig: u8[..255] = "",
    default_registry: u8[..127] = "",
    allow_k8s_contexts: u8[..127][>..] = [],
    ignores: u8[..255][>..] = [],
    includes: u8[..255][>..] = [],
    watch_files: u8[..255][>..] = [],
    settings: WorkspaceSettings = WorkspaceSettings { .. },
    arg_defs: ArgDef[>..] = [],
    images: ImageSpec[>..] = [],
    k8s_sources: K8sSourceSpec[>..] = [],
    mobile_apps: MobileAppSpec[>..] = [],
    resources: DevResource[>..] = [],
}

// Replace root DevWorkspace fields cleanly (K root structs assign field-by-field)
fn replace_workspace(dst: DevWorkspace&, src: const DevWorkspace&) {
    dst.name = src.name;
    dst.kubeconfig = src.kubeconfig;
    dst.default_registry = src.default_registry;
    dst.allow_k8s_contexts.clear();
    dst.allow_k8s_contexts.append(src.allow_k8s_contexts[..]);
    dst.ignores.clear();
    dst.ignores.append(src.ignores[..]);
    dst.includes.clear();
    dst.includes.append(src.includes[..]);
    dst.watch_files.clear();
    dst.watch_files.append(src.watch_files[..]);
    dst.settings = src.settings;
    dst.arg_defs.clear();
    dst.arg_defs.append(src.arg_defs[..]);
    dst.images.clear();
    dst.images.append(src.images[..]);
    dst.k8s_sources.clear();
    dst.k8s_sources.append(src.k8s_sources[..]);
    dst.resources.clear();
    dst.resources.append(src.resources[..]);
}

fn is_valid_name(s: const u8[:]) -> bool {
    if s.len == 0 || s.len > 63 { return false; }
    for c in s {
        let ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                 (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.';
        if !ok { return false; }
    }
    return true;
}

// CRI supplies a quoted directory and a generation-specific sandbox ID.
// The KRun client validates the directory contents before opening the socket.
struct PodRoute {
    sandbox_id: u8[..32] = "",
    socket_info: u8[..81] = "",
}

fn accepts_pod_route(same_id: bool, same_ip: bool, id_len: i64, info_len: i64) -> bool
    ensures identity: !result || (same_id && same_ip)
    ensures complete: result == (same_id && same_ip && id_len == 32 && info_len == 81)
{
    return same_id && same_ip && id_len == 32 && info_len == 81;
}

fn parse_port_forward(spec: const u8[:], out: PortForwardSpec&) -> bool {
    let s = trim(spec);
    if s.len == 0 { return false; }
    out.host = "127.0.0.1";
    let c1 = find(s, ":");
    if c1 < 0 {
        let p, ok = parse_int(s);
        if !ok || p < 1 || p > 65535 { return false; }
        out.local_port = p as! i32;
        out.container_port = p as! i32;
        return true;
    }
    let left = s[..c1];
    let right = s[c1 + 1..];
    let c2 = find(right, ":");
    if c2 >= 0 {
        // host:local:container
        let lp, ok1 = parse_int(right[..c2]);
        let cp, ok2 = parse_int(right[c2 + 1..]);
        if !ok1 || !ok2 || lp < 1 || lp > 65535 || cp < 1 || cp > 65535 { return false; }
        out.host = kboot_ddd::clip(left, 63);
        out.local_port = lp as! i32;
        out.container_port = cp as! i32;
        return true;
    }
    let lp, ok1 = parse_int(left);
    let cp, ok2 = parse_int(right);
    if !ok1 || !ok2 || lp < 1 || lp > 65535 || cp < 1 || cp > 65535 { return false; }
    out.local_port = lp as! i32;
    out.container_port = cp as! i32;
    return true;
}

fn is_context_allowed(ws: const DevWorkspace&, ctx: const u8[:]) -> bool {
    if ws.allow_k8s_contexts.len == 0 { return true; }
    for i in ws.allow_k8s_contexts.len {
        if ws.allow_k8s_contexts[i][..] == ctx || ws.allow_k8s_contexts[i][..] == "*" {
            return true;
        }
    }
    return false;
}

fn find_resource_idx(ws: const DevWorkspace&, name: const u8[:]) -> i32 {
    for i in ws.resources.len {
        if ws.resources[i].name[..] == name { return i as! i32; }
    }
    return -1;
}

fn find_image_idx(ws: const DevWorkspace&, ref_or_name: const u8[:]) -> i32 {
    for i in ws.images.len {
        if ws.images[i].name[..] == ref_or_name || ws.images[i].ref[..] == ref_or_name {
            return i as! i32;
        }
    }
    return -1;
}

fn read_str_expanded(doc: const kcl_ctx::KclDoc&, id: i64,
                     ek: const u8[..63][:], ev: const u8[..255][:],
                     ak: const u8[..63][:], av: const u8[..255][:], out: u8[>..]&) -> bool {
    if id < 0 || doc.nodes[id].kind != kcl_ctx::KCL_STR { return false; }
    kcl_ctx::expand_template(kcl_ctx::node_str(doc, id), ek, ev, ak, av, out);
    return true;
}

fn append_str_list_255<Dst>(doc: const kcl_ctx::KclDoc&, list_id: i64,
                            ek: const u8[..63][:], ev: const u8[..255][:],
                            ak: const u8[..63][:], av: const u8[..255][:], dst: Dst&, max_items: i64) {
    if list_id < 0 { return; }
    if doc.nodes[list_id].kind == kcl_ctx::KCL_STR {
        if dst.len < max_items {
            var tmp: u8[>..] = [];
            kcl_ctx::expand_template(kcl_ctx::node_str(doc, list_id), ek, ev, ak, av, tmp);
            dst.push(kboot_ddd::clip(tmp[..], 255));
        }
        return;
    }
    if doc.nodes[list_id].kind != kcl_ctx::KCL_LIST { return; }
    var c = doc.nodes[list_id].first_child;
    var tmp: u8[>..] = [];
    while c >= 0 {
        if doc.nodes[c].kind == kcl_ctx::KCL_STR && dst.len < max_items {
            kcl_ctx::expand_template(kcl_ctx::node_str(doc, c), ek, ev, ak, av, tmp);
            dst.push(kboot_ddd::clip(tmp[..], 255));
        }
        c = doc.nodes[c].next_sibling;
    }
}

fn append_str_list_63<Dst>(doc: const kcl_ctx::KclDoc&, list_id: i64,
                           ek: const u8[..63][:], ev: const u8[..255][:],
                           ak: const u8[..63][:], av: const u8[..255][:], dst: Dst&, max_items: i64) {
    if list_id < 0 { return; }
    if doc.nodes[list_id].kind == kcl_ctx::KCL_STR {
        if dst.len < max_items {
            var tmp: u8[>..] = [];
            kcl_ctx::expand_template(kcl_ctx::node_str(doc, list_id), ek, ev, ak, av, tmp);
            dst.push(kboot_ddd::clip(tmp[..], 63));
        }
        return;
    }
    if doc.nodes[list_id].kind != kcl_ctx::KCL_LIST { return; }
    var c = doc.nodes[list_id].first_child;
    var tmp: u8[>..] = [];
    while c >= 0 {
        if doc.nodes[c].kind == kcl_ctx::KCL_STR && dst.len < max_items {
            kcl_ctx::expand_template(kcl_ctx::node_str(doc, c), ek, ev, ak, av, tmp);
            dst.push(kboot_ddd::clip(tmp[..], 63));
        }
        c = doc.nodes[c].next_sibling;
    }
}

fn append_str_list_127<Dst>(doc: const kcl_ctx::KclDoc&, list_id: i64,
                            ek: const u8[..63][:], ev: const u8[..255][:],
                            ak: const u8[..63][:], av: const u8[..255][:], dst: Dst&, max_items: i64) {
    if list_id < 0 { return; }
    if doc.nodes[list_id].kind == kcl_ctx::KCL_STR {
        if dst.len < max_items {
            var tmp: u8[>..] = [];
            kcl_ctx::expand_template(kcl_ctx::node_str(doc, list_id), ek, ev, ak, av, tmp);
            dst.push(kboot_ddd::clip(tmp[..], 127));
        }
        return;
    }
    if doc.nodes[list_id].kind != kcl_ctx::KCL_LIST { return; }
    var c = doc.nodes[list_id].first_child;
    var tmp: u8[>..] = [];
    while c >= 0 {
        if doc.nodes[c].kind == kcl_ctx::KCL_STR && dst.len < max_items {
            kcl_ctx::expand_template(kcl_ctx::node_str(doc, c), ek, ev, ak, av, tmp);
            dst.push(kboot_ddd::clip(tmp[..], 127));
        }
        c = doc.nodes[c].next_sibling;
    }
}

// Validate DAG acyclicity & referential integrity via Kahn's topological sort (pure domain invariant)
fn validate_dag(ws: const DevWorkspace&, order_out: i32[>..]&) -> kboot_ddd::DomainError {
    order_out.clear();
    let n = ws.resources.len;
    if n == 0 { return kboot_ddd::ok_err(); }

    // Check duplicate names & dangling deps
    for i in n {
        if !is_valid_name(ws.resources[i].name[..]) {
            return kboot_ddd::err_validation("resource.name", ws.resources[i].name[..]);
        }
        for j in i {
            if ws.resources[i].name[..] == ws.resources[j].name[..] {
                return kboot_ddd::err_validation("resource.duplicate", ws.resources[i].name[..]);
            }
        }
        for d in ws.resources[i].resource_deps.len {
            let dep_name = ws.resources[i].resource_deps[d][..];
            if find_resource_idx(ws, dep_name) < 0 {
                return kboot_ddd::err_validation("resource_deps", str("unknown dependency '", dep_name, "' on resource '", ws.resources[i].name[..], "'")[..]);
            }
        }
    }

    // Kahn's topological sort
    var indeg: i32[>..] = [];
    for i in n { indeg.push(ws.resources[i].resource_deps.len as! i32); }
    var visited: bool[>..] = [];
    for _ in n { visited.push(false); }

    for _ in n {
        var picked: i64 = -1;
        for i in n {
            if !visited[i] && indeg[i] == 0 {
                picked = i;
                break;
            }
        }
        if picked < 0 {
            return kboot_ddd::err_invariant("dag_cycle", "cyclic resource_deps detected in workspace");
        }
        visited[picked] = true;
        order_out.push(picked as! i32);
        let pname = ws.resources[picked].name[..];
        for j in n {
            if visited[j] { continue; }
            for d in ws.resources[j].resource_deps.len {
                if ws.resources[j].resource_deps[d][..] == pname {
                    indeg[j] -= 1;
                }
            }
        }
    }
    return kboot_ddd::ok_err();
}

// Bind image_idx across merged resources and validate DAG acyclicity & referential integrity
fn bind_and_validate(ws: DevWorkspace&) -> kboot_ddd::DomainError {
    for i in ws.resources.len {
        if ws.resources[i].image_ref.len > 0 {
            ws.resources[i].image_idx = find_image_idx(ws, ws.resources[i].image_ref[..]);
        } else if ws.resources[i].kind == RES_K8S {
            ws.resources[i].image_idx = find_image_idx(ws, ws.resources[i].name[..]);
        }
    }
    var order: i32[>..] = [];
    return validate_dag(ws, order);
}

// Compile parsed KclDoc into a DevWorkspace aggregate (merges into ws so `include` composes cleanly)
fn compile_kcl_doc_ex(doc: const kcl_ctx::KclDoc&,
                      env_keys: const u8[..63][:], env_vals: const u8[..255][:],
                      cli_arg_keys: const u8[..63][:], cli_arg_vals: const u8[..255][:],
                      ws: DevWorkspace&, validate_now: bool) -> kboot_ddd::DomainError {
    if doc.root < 0 {
        return kboot_ddd::err_validation("kcl", "empty KCL document");
    }

    // Pass 1: collect `args { ... }` definitions and compute effective arg map (CLI overrides + existing ws defaults + doc defaults)
    var eff_ak: u8[..63][>..] = [];
    var eff_av: u8[..255][>..] = [];
    for i in cli_arg_keys.len {
        eff_ak.push(cli_arg_keys[i]);
        eff_av.push(cli_arg_vals[i]);
    }
    for i in ws.arg_defs.len {
        var exists = false;
        for j in eff_ak.len {
            if eff_ak[j][..] == ws.arg_defs[i].name[..] { exists = true; break; }
        }
        if !exists {
            eff_ak.push(ws.arg_defs[i].name);
            eff_av.push(ws.arg_defs[i].default_val);
        }
    }
    var cur = doc.nodes[doc.root].first_child;
    while cur >= 0 {
        if doc.nodes[cur].kind == kcl_ctx::KCL_BLOCK && kcl_ctx::node_key(doc, cur) == "args" {
            var ac = doc.nodes[cur].first_child;
            while ac >= 0 {
                let aname = kcl_ctx::node_key(doc, ac);
                var ad = ArgDef { name: kboot_ddd::clip(aname, 63), .. };
                if doc.nodes[ac].kind == kcl_ctx::KCL_STR {
                    ad.default_val = kboot_ddd::clip(kcl_ctx::node_str(doc, ac), 255);
                } else if doc.nodes[ac].kind == kcl_ctx::KCL_BOOL {
                    ad.arg_type = "bool";
                    ad.default_val = if doc.nodes[ac].bool_val { "true" } else { "false" };
                } else if doc.nodes[ac].kind == kcl_ctx::KCL_INT {
                    ad.arg_type = "int";
                    var nb: u8[>..] = [];
                    format(nb, doc.nodes[ac].int_val);
                    ad.default_val = kboot_ddd::clip(nb[..], 255);
                } else if doc.nodes[ac].kind == kcl_ctx::KCL_MAP {
                    let tn = kcl_ctx::find_child(doc, ac, "type");
                    if tn >= 0 && doc.nodes[tn].kind == kcl_ctx::KCL_STR {
                        ad.arg_type = kboot_ddd::clip(kcl_ctx::node_str(doc, tn), 15);
                    }
                    let dn = kcl_ctx::find_child(doc, ac, "default");
                    if dn >= 0 {
                        if doc.nodes[dn].kind == kcl_ctx::KCL_STR {
                            ad.default_val = kboot_ddd::clip(kcl_ctx::node_str(doc, dn), 255);
                        } else if doc.nodes[dn].kind == kcl_ctx::KCL_BOOL {
                            ad.default_val = if doc.nodes[dn].bool_val { "true" } else { "false" };
                        } else if doc.nodes[dn].kind == kcl_ctx::KCL_INT {
                            var nb: u8[>..] = [];
                            format(nb, doc.nodes[dn].int_val);
                            ad.default_val = kboot_ddd::clip(nb[..], 255);
                        }
                    }
                    let un = kcl_ctx::find_child(doc, ac, "usage");
                    if un >= 0 && doc.nodes[un].kind == kcl_ctx::KCL_STR {
                        ad.usage = kboot_ddd::clip(kcl_ctx::node_str(doc, un), 255);
                    }
                }
                ws.arg_defs.push(ad);
                var has_override = false;
                for j in eff_ak.len {
                    if eff_ak[j][..] == aname { has_override = true; break; }
                }
                if !has_override {
                    eff_ak.push(ad.name);
                    eff_av.push(ad.default_val);
                }
                ac = doc.nodes[ac].next_sibling;
            }
        }
        cur = doc.nodes[cur].next_sibling;
    }

    // Pass 2: compile workspace, settings, image, k8s_source, k8s_resource, local_resource
    var tmp: u8[>..] = [];
    cur = doc.nodes[doc.root].first_child;
    while cur >= 0 {
        let kind = kcl_ctx::node_key(doc, cur);
        let lbl = kcl_ctx::node_label(doc, cur);

        if doc.nodes[cur].kind != kcl_ctx::KCL_BLOCK {
            return kboot_ddd::err_validation("kcl", str("top-level entry '", kind, "' must be a block")[..]);
        }

        if kind == "args" {
            // Already handled in pass 1
        } else if kind == "workspace" {
            let nn = kcl_ctx::find_child(doc, cur, "name");
            if read_str_expanded(doc, nn, env_keys, env_vals, eff_ak[..], eff_av[..], tmp) {
                ws.name = kboot_ddd::clip(tmp[..], 63);
            }
            let kn = kcl_ctx::find_child(doc, cur, "kubeconfig");
            if read_str_expanded(doc, kn, env_keys, env_vals, eff_ak[..], eff_av[..], tmp) {
                ws.kubeconfig = kboot_ddd::clip(tmp[..], 255);
            }
            let rn = kcl_ctx::find_child(doc, cur, "default_registry");
            if read_str_expanded(doc, rn, env_keys, env_vals, eff_ak[..], eff_av[..], tmp) {
                ws.default_registry = kboot_ddd::clip(tmp[..], 127);
            }
            append_str_list_127(doc, kcl_ctx::find_child(doc, cur, "allow_k8s_contexts"), env_keys, env_vals, eff_ak[..], eff_av[..], ws.allow_k8s_contexts, 64);
            append_str_list_255(doc, kcl_ctx::find_child(doc, cur, "ignore"), env_keys, env_vals, eff_ak[..], eff_av[..], ws.ignores, 128);
            append_str_list_255(doc, kcl_ctx::find_child(doc, cur, "include"), env_keys, env_vals, eff_ak[..], eff_av[..], ws.includes, 64);
            append_str_list_255(doc, kcl_ctx::find_child(doc, cur, "watch_file"), env_keys, env_vals, eff_ak[..], eff_av[..], ws.watch_files, 128);
        } else if kind == "settings" {
            let mp = kcl_ctx::find_child(doc, cur, "max_parallel_updates");
            if mp >= 0 && doc.nodes[mp].kind == kcl_ctx::KCL_INT && doc.nodes[mp].int_val > 0 {
                ws.settings.max_parallel_updates = doc.nodes[mp].int_val as! i32;
            }
            let kt = kcl_ctx::find_child(doc, cur, "k8s_upsert_timeout_sec");
            if kt >= 0 && doc.nodes[kt].kind == kcl_ctx::KCL_INT && doc.nodes[kt].int_val > 0 {
                ws.settings.k8s_upsert_timeout_sec = doc.nodes[kt].int_val as! i32;
            }
            let ct = kcl_ctx::find_child(doc, cur, "ci_timeout_sec");
            if ct >= 0 && doc.nodes[ct].kind == kcl_ctx::KCL_INT && doc.nodes[ct].int_val > 0 {
                ws.settings.ci_timeout_sec = doc.nodes[ct].int_val as! i32;
            }
            let su = kcl_ctx::find_child(doc, cur, "suppress_unused_image_warnings");
            if su >= 0 && doc.nodes[su].kind == kcl_ctx::KCL_BOOL {
                ws.settings.suppress_unused_image_warnings = doc.nodes[su].bool_val;
            }
        } else if kind == "image" {
            if !is_valid_name(lbl) {
                return kboot_ddd::err_validation("image", "image block requires a valid label name");
            }
            var img = ImageSpec { name: kboot_ddd::clip(lbl, 63), .. };
            if read_str_expanded(doc, kcl_ctx::find_child(doc, cur, "ref"), env_keys, env_vals, eff_ak[..], eff_av[..], tmp) {
                img.ref = kboot_ddd::clip(tmp[..], 255);
            } else {
                img.ref = kboot_ddd::clip(lbl, 255);
            }
            if read_str_expanded(doc, kcl_ctx::find_child(doc, cur, "context"), env_keys, env_vals, eff_ak[..], eff_av[..], tmp) {
                img.context = kboot_ddd::clip(tmp[..], 255);
            }
            if read_str_expanded(doc, kcl_ctx::find_child(doc, cur, "dockerfile"), env_keys, env_vals, eff_ak[..], eff_av[..], tmp) {
                img.dockerfile = kboot_ddd::clip(tmp[..], 255);
            }
            if read_str_expanded(doc, kcl_ctx::find_child(doc, cur, "custom_cmd"), env_keys, env_vals, eff_ak[..], eff_av[..], tmp) {
                img.custom_cmd = kboot_ddd::clip(tmp[..], 511);
            }
            append_str_list_255(doc, kcl_ctx::find_child(doc, cur, "only"), env_keys, env_vals, eff_ak[..], eff_av[..], img.only, 16);
            append_str_list_255(doc, kcl_ctx::find_child(doc, cur, "ignore"), env_keys, env_vals, eff_ak[..], eff_av[..], img.ignore, 16);

            let ba = kcl_ctx::find_child(doc, cur, "build_args");
            if ba >= 0 && doc.nodes[ba].kind == kcl_ctx::KCL_MAP {
                var bc = doc.nodes[ba].first_child;
                while bc >= 0 {
                    if read_str_expanded(doc, bc, env_keys, env_vals, eff_ak[..], eff_av[..], tmp) {
                        if img.build_arg_keys.len >= 16 {
                            return kboot_ddd::err_validation("build_args", "too many build_args (max 16)");
                        }
                        img.build_arg_keys.push(kboot_ddd::clip(kcl_ctx::node_key(doc, bc), 63));
                        img.build_arg_vals.push(kboot_ddd::clip(tmp[..], 255));
                    }
                    bc = doc.nodes[bc].next_sibling;
                }
            }

            let lu = kcl_ctx::find_child(doc, cur, "live_update");
            if lu >= 0 && doc.nodes[lu].kind == kcl_ctx::KCL_BLOCK {
                img.live_update.enabled = true;
                append_str_list_255(doc, kcl_ctx::find_child(doc, lu, "fall_back_on"), env_keys, env_vals, eff_ak[..], eff_av[..], img.live_update.fall_back_on, 16);
                let rc = kcl_ctx::find_child(doc, lu, "restart_container");
                if rc >= 0 && doc.nodes[rc].kind == kcl_ctx::KCL_BOOL {
                    img.live_update.restart_container = doc.nodes[rc].bool_val;
                }
                let sn = kcl_ctx::find_child(doc, lu, "sync");
                if sn >= 0 && doc.nodes[sn].kind == kcl_ctx::KCL_LIST {
                    var sc = doc.nodes[sn].first_child;
                    while sc >= 0 {
                        if doc.nodes[sc].kind == kcl_ctx::KCL_MAP {
                            var sr = SyncRule { .. };
                            if read_str_expanded(doc, kcl_ctx::find_child(doc, sc, "src"), env_keys, env_vals, eff_ak[..], eff_av[..], tmp) {
                                sr.src = kboot_ddd::clip(tmp[..], 255);
                            }
                            if read_str_expanded(doc, kcl_ctx::find_child(doc, sc, "dst"), env_keys, env_vals, eff_ak[..], eff_av[..], tmp) {
                                sr.dst = kboot_ddd::clip(tmp[..], 255);
                            }
                            if sr.src.len > 0 && sr.dst.len > 0 {
                                if img.live_update.syncs.len >= 16 {
                                    return kboot_ddd::err_validation("live_update.sync", "too many sync rules (max 16)");
                                }
                                img.live_update.syncs.push(sr);
                            }
                        }
                        sc = doc.nodes[sc].next_sibling;
                    }
                }
                let rn_id = kcl_ctx::find_child(doc, lu, "run");
                if rn_id >= 0 && doc.nodes[rn_id].kind == kcl_ctx::KCL_LIST {
                    var rc_it = doc.nodes[rn_id].first_child;
                    while rc_it >= 0 {
                        if doc.nodes[rc_it].kind == kcl_ctx::KCL_MAP {
                            var rr = RunRule { .. };
                            if read_str_expanded(doc, kcl_ctx::find_child(doc, rc_it, "cmd"), env_keys, env_vals, eff_ak[..], eff_av[..], tmp) {
                                rr.cmd = kboot_ddd::clip(tmp[..], 511);
                            }
                            append_str_list_255(doc, kcl_ctx::find_child(doc, rc_it, "triggers"), env_keys, env_vals, eff_ak[..], eff_av[..], rr.triggers, 8);
                            if rr.cmd.len > 0 {
                                if img.live_update.runs.len >= 8 {
                                    return kboot_ddd::err_validation("live_update.run", "too many live_update run rules (max 8)");
                                }
                                img.live_update.runs.push(rr);
                            }
                        } else if read_str_expanded(doc, rc_it, env_keys, env_vals, eff_ak[..], eff_av[..], tmp) {
                            if img.live_update.runs.len >= 8 {
                                return kboot_ddd::err_validation("live_update.run", "too many live_update run rules (max 8)");
                            }
                            var rr = RunRule { cmd: kboot_ddd::clip(tmp[..], 511), .. };
                            img.live_update.runs.push(rr);
                        }
                        rc_it = doc.nodes[rc_it].next_sibling;
                    }
                }
            }
            ws.images.push(img);
        } else if kind == "k8s_source" {
            var ks = K8sSourceSpec { name: kboot_ddd::clip(if lbl.len > 0 { lbl } else { "default" }, 63), .. };
            append_str_list_255(doc, kcl_ctx::find_child(doc, cur, "yaml"), env_keys, env_vals, eff_ak[..], eff_av[..], ks.yaml_paths, 32);
            let hm = kcl_ctx::find_child(doc, cur, "helm");
            if hm >= 0 && (doc.nodes[hm].kind == kcl_ctx::KCL_MAP || doc.nodes[hm].kind == kcl_ctx::KCL_BLOCK) {
                if read_str_expanded(doc, kcl_ctx::find_child(doc, hm, "chart"), env_keys, env_vals, eff_ak[..], eff_av[..], tmp) {
                    ks.helm_chart = kboot_ddd::clip(tmp[..], 255);
                }
                if read_str_expanded(doc, kcl_ctx::find_child(doc, hm, "release"), env_keys, env_vals, eff_ak[..], eff_av[..], tmp) {
                    ks.helm_release = kboot_ddd::clip(tmp[..], 63);
                }
                append_str_list_255(doc, kcl_ctx::find_child(doc, hm, "values"), env_keys, env_vals, eff_ak[..], eff_av[..], ks.helm_values, 8);
                append_str_list_255(doc, kcl_ctx::find_child(doc, hm, "set"), env_keys, env_vals, eff_ak[..], eff_av[..], ks.helm_sets, 16);
            }
            let kz = kcl_ctx::find_child(doc, cur, "kustomize");
            if kz >= 0 && (doc.nodes[kz].kind == kcl_ctx::KCL_MAP || doc.nodes[kz].kind == kcl_ctx::KCL_BLOCK) {
                if read_str_expanded(doc, kcl_ctx::find_child(doc, kz, "dir"), env_keys, env_vals, eff_ak[..], eff_av[..], tmp) {
                    ks.kustomize_dir = kboot_ddd::clip(tmp[..], 255);
                }
            } else if read_str_expanded(doc, kz, env_keys, env_vals, eff_ak[..], eff_av[..], tmp) {
                ks.kustomize_dir = kboot_ddd::clip(tmp[..], 255);
            }
            ws.k8s_sources.push(ks);
        } else if kind == "k8s_resource" || kind == "local_resource" || kind == "kgpui_app" || kind == "kui_mobile_app" {
            if !is_valid_name(lbl) {
                return kboot_ddd::err_validation("resource", str(kind, " block requires a valid label name")[..]);
            }
            var res = DevResource {
                name: kboot_ddd::clip(lbl, 63),
                kind: if kind == "k8s_resource" { RES_K8S } else { RES_LOCAL },
                workload: kboot_ddd::clip(lbl, 63),
                ..
            };
            if kind == "kgpui_app" || kind == "kui_mobile_app" {
                res.labels.push(kboot_ddd::clip(if kind == "kui_mobile_app" { "kui-mobile" } else { "kgpui" }, 63));
                var entry_p: u8[..255] = "app.k";
                if read_str_expanded(doc, kcl_ctx::find_child(doc, cur, "entry"), env_keys, env_vals, eff_ak[..], eff_av[..], tmp) {
                    entry_p = kboot_ddd::clip(tmp[..], 255);
                    res.cmd = kboot_ddd::clip(str("k build --locked ", tmp[..], " -o build/", lbl)[..], 511);
                }
                if kind == "kui_mobile_app" {
                    var mspec = MobileAppSpec {
                        name: kboot_ddd::clip(lbl, 63),
                        entry: entry_p,
                        ..
                    };
                    if read_str_expanded(doc, kcl_ctx::find_child(doc, cur, "bundle_id"), env_keys, env_vals, eff_ak[..], eff_av[..], tmp) {
                        mspec.bundle_id = kboot_ddd::clip(tmp[..], 127);
                    }
                    if read_str_expanded(doc, kcl_ctx::find_child(doc, cur, "device"), env_keys, env_vals, eff_ak[..], eff_av[..], tmp) {
                        mspec.device = kboot_ddd::clip(tmp[..], 31);
                    }
                    if read_str_expanded(doc, kcl_ctx::find_child(doc, cur, "scheme"), env_keys, env_vals, eff_ak[..], eff_av[..], tmp) {
                        mspec.scheme = kboot_ddd::clip(tmp[..], 31);
                    }
                    ws.mobile_apps.push(mspec);
                }
            }
            if read_str_expanded(doc, kcl_ctx::find_child(doc, cur, "workload"), env_keys, env_vals, eff_ak[..], eff_av[..], tmp) {
                res.workload = kboot_ddd::clip(tmp[..], 63);
            }
            if read_str_expanded(doc, kcl_ctx::find_child(doc, cur, "namespace"), env_keys, env_vals, eff_ak[..], eff_av[..], tmp) {
                res.ns = kboot_ddd::clip(tmp[..], 63);
            }
            if read_str_expanded(doc, kcl_ctx::find_child(doc, cur, "image"), env_keys, env_vals, eff_ak[..], eff_av[..], tmp) {
                res.image_ref = kboot_ddd::clip(tmp[..], 255);
            }
            if read_str_expanded(doc, kcl_ctx::find_child(doc, cur, "cmd"), env_keys, env_vals, eff_ak[..], eff_av[..], tmp) {
                res.cmd = kboot_ddd::clip(tmp[..], 511);
            }
            if read_str_expanded(doc, kcl_ctx::find_child(doc, cur, "serve_cmd"), env_keys, env_vals, eff_ak[..], eff_av[..], tmp) {
                res.serve_cmd = kboot_ddd::clip(tmp[..], 511);
            }
            if read_str_expanded(doc, kcl_ctx::find_child(doc, cur, "dir"), env_keys, env_vals, eff_ak[..], eff_av[..], tmp) {
                res.dir = kboot_ddd::clip(tmp[..], 255);
            }
            if read_str_expanded(doc, kcl_ctx::find_child(doc, cur, "readiness_url"), env_keys, env_vals, eff_ak[..], eff_av[..], tmp) {
                res.readiness_url = kboot_ddd::clip(tmp[..], 255);
            }
            append_str_list_255(doc, kcl_ctx::find_child(doc, cur, "deps"), env_keys, env_vals, eff_ak[..], eff_av[..], res.deps, 16);
            append_str_list_63(doc, kcl_ctx::find_child(doc, cur, "labels"), env_keys, env_vals, eff_ak[..], eff_av[..], res.labels, 8);
            append_str_list_63(doc, kcl_ctx::find_child(doc, cur, "resource_deps"), env_keys, env_vals, eff_ak[..], eff_av[..], res.resource_deps, 16);
            append_str_list_127(doc, kcl_ctx::find_child(doc, cur, "objects"), env_keys, env_vals, eff_ak[..], eff_av[..], res.objects, 16);

            // trigger_mode: "auto" | "manual"
            if read_str_expanded(doc, kcl_ctx::find_child(doc, cur, "trigger_mode"), env_keys, env_vals, eff_ak[..], eff_av[..], tmp) {
                if tmp[..] == "manual" { res.trigger_mode = TRIGGER_MANUAL; }
                else if tmp[..] == "auto" { res.trigger_mode = TRIGGER_AUTO; }
                else { return kboot_ddd::err_validation("trigger_mode", str("invalid trigger_mode: ", tmp[..])[..]); }
            }
            let cmd_limit = kcl_ctx::find_child(doc, cur, "cmd_timeout_sec");
            if cmd_limit >= 0 {
                if res.kind != RES_LOCAL || doc.nodes[cmd_limit].kind != kcl_ctx::KCL_INT ||
                   doc.nodes[cmd_limit].int_val < 1 || doc.nodes[cmd_limit].int_val > 2147483 {
                    return kboot_ddd::err_validation("cmd_timeout_sec", "expected a positive local command timeout in seconds (max 2147483)");
                }
                res.cmd_timeout_sec = doc.nodes[cmd_limit].int_val as! i32;
            }
            let sb = kcl_ctx::find_child(doc, cur, "sidebar");
            if sb >= 0 {
                if doc.nodes[sb].kind != kcl_ctx::KCL_BOOL {
                    return kboot_ddd::err_validation("sidebar", "expected true or false");
                }
                res.sidebar = doc.nodes[sb].bool_val;
            }
            let ai = kcl_ctx::find_child(doc, cur, "auto_init");
            if ai >= 0 {
                if doc.nodes[ai].kind == kcl_ctx::KCL_BOOL {
                    res.auto_init = doc.nodes[ai].bool_val;
                } else if read_str_expanded(doc, ai, env_keys, env_vals, eff_ak[..], eff_av[..], tmp) {
                    res.auto_init = (tmp[..] == "true" || tmp[..] == "1");
                }
            }

            // port_forwards
            let pf = kcl_ctx::find_child(doc, cur, "port_forwards");
            if pf >= 0 && doc.nodes[pf].kind == kcl_ctx::KCL_LIST {
                var pc = doc.nodes[pf].first_child;
                while pc >= 0 {
                    var pfs = PortForwardSpec { .. };
                    if doc.nodes[pc].kind == kcl_ctx::KCL_INT {
                        let pv = doc.nodes[pc].int_val;
                        if pv < 1 || pv > 65535 { return kboot_ddd::err_validation("port_forwards", "port out of range 1..65535"); }
                        if res.port_forwards.len >= 8 { return kboot_ddd::err_validation("port_forwards", "too many port_forwards (max 8)"); }
                        pfs.local_port = pv as! i32;
                        pfs.container_port = pv as! i32;
                        res.port_forwards.push(pfs);
                    } else if read_str_expanded(doc, pc, env_keys, env_vals, eff_ak[..], eff_av[..], tmp) {
                        if !parse_port_forward(tmp[..], pfs) {
                            return kboot_ddd::err_validation("port_forwards", str("invalid port_forward spec: ", tmp[..])[..]);
                        }
                        if res.port_forwards.len >= 8 { return kboot_ddd::err_validation("port_forwards", "too many port_forwards (max 8)"); }
                        res.port_forwards.push(pfs);
                    }
                    pc = doc.nodes[pc].next_sibling;
                }
            }

            // links
            let lk = kcl_ctx::find_child(doc, cur, "links");
            if lk >= 0 && doc.nodes[lk].kind == kcl_ctx::KCL_LIST {
                var lc = doc.nodes[lk].first_child;
                while lc >= 0 {
                    if doc.nodes[lc].kind == kcl_ctx::KCL_MAP {
                        var rl = ResourceLink { .. };
                        if read_str_expanded(doc, kcl_ctx::find_child(doc, lc, "name"), env_keys, env_vals, eff_ak[..], eff_av[..], tmp) {
                            rl.name = kboot_ddd::clip(tmp[..], 63);
                        }
                        if read_str_expanded(doc, kcl_ctx::find_child(doc, lc, "url"), env_keys, env_vals, eff_ak[..], eff_av[..], tmp) {
                            rl.url = kboot_ddd::clip(tmp[..], 255);
                        }
                        if rl.url.len > 0 {
                            if res.links.len >= 8 { return kboot_ddd::err_validation("links", "too many links (max 8)"); }
                            res.links.push(rl);
                        }
                    } else if read_str_expanded(doc, lc, env_keys, env_vals, eff_ak[..], eff_av[..], tmp) {
                        if res.links.len >= 8 { return kboot_ddd::err_validation("links", "too many links (max 8)"); }
                        res.links.push(ResourceLink { name: kboot_ddd::clip(tmp[..], 63), url: kboot_ddd::clip(tmp[..], 255) });
                    }
                    lc = doc.nodes[lc].next_sibling;
                }
            }
            ws.resources.push(res);
        } else {
            return kboot_ddd::err_validation("kcl", str("unknown top-level KCL block '", kind, "'")[..]);
        }

        cur = doc.nodes[cur].next_sibling;
    }

    if validate_now {
        return bind_and_validate(ws);
    }
    return kboot_ddd::ok_err();
}

fn compile_kcl_doc(doc: const kcl_ctx::KclDoc&,
                   env_keys: const u8[..63][:], env_vals: const u8[..255][:],
                   cli_arg_keys: const u8[..63][:], cli_arg_vals: const u8[..255][:],
                   ws: DevWorkspace&) -> kboot_ddd::DomainError {
    return compile_kcl_doc_ex(doc, env_keys, env_vals, cli_arg_keys, cli_arg_vals, ws, true);
}

// Pure K YAML image tag injector: rewrites `image: <ref>` / `image: "<ref>"` lines to `image: <built_tag>`
fn rewrite_yaml_images(yaml_text: const u8[:], refs: const u8[..255][:], built_tags: const u8[..255][:],
                       out_yaml: u8[>..]&, rewrites_out: i32&) {
    out_yaml.clear();
    rewrites_out = 0;
    var pos: i64 = 0;
    while pos < yaml_text.len {
        var end = pos;
        while end < yaml_text.len && yaml_text[end] != '\n' { end += 1; }
        let line = yaml_text[pos..end];
        let trimmed = trim(line);
        var rewritten = false;

        if starts_with(trimmed, "image:") || starts_with(trimmed, "- image:") {
            let colon = find(line, "image:");
            if colon >= 0 {
                let prefix = line[..colon + 6];
                var rhs = trim(line[colon + 6..]);
                // Strip optional inline comment
                let hidx = find(rhs, " #");
                if hidx >= 0 { rhs = trim(rhs[..hidx]); }
                // Strip optional quotes
                if rhs.len >= 2 && ((rhs[0] == '"' && rhs[rhs.len - 1] == '"') || (rhs[0] == '\'' && rhs[rhs.len - 1] == '\'')) {
                    rhs = rhs[1..rhs.len - 1];
                }
                // Match against exact ref or ref:<tag>
                for j in refs.len {
                    let r = refs[j][..];
                    if r.len == 0 || j >= built_tags.len || built_tags[j].len == 0 { continue; }
                    let exact = (rhs == r);
                    let with_tag = starts_with(rhs, r) && rhs.len > r.len && rhs[r.len] == ':';
                    if exact || with_tag {
                        out_yaml.append(prefix);
                        out_yaml.append(" ");
                        out_yaml.append(built_tags[j][..]);
                        rewrites_out += 1;
                        rewritten = true;
                        break;
                    }
                }
            }
        }
        if !rewritten {
            out_yaml.append(line);
        }
        if end < yaml_text.len { out_yaml.push('\n'); }
        pos = end + 1;
    }
}
