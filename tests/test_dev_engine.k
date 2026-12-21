// Integration Test: KCL Loader (with include), SQLite WAL StateStore, FileWatcher,
// and Live Loopback :10350 Control API + Embedded Web Dashboard + RemoteClient.

import std;
import os;
import net;
import kboot_ddd;
import kboot_orm;
import kact from "..";
import kact.src.tar;
import kact.src.domain.kcl_ctx;
import kact.src.domain.workspace_ctx;
import kact.src.domain.session_ctx;
import kact.src.infrastructure.kcl_loader;
import kact.src.infrastructure.state_store;
import kact.src.infrastructure.file_watcher;
import kact.src.infrastructure.k8s_adapter;
import kact.src.infrastructure.k3s_admin;
import kact.src.infrastructure.ci_scheduler;
import kact.src.infrastructure.ssh_runners;
import kact.src.infrastructure.kiri_builder;
import kact.src.interfaces.control_api;
import kact.src.interfaces.remote_client;
import kact.src.application.dev_engine_service;

fn assert_true(cond: bool, msg: const u8[:]) {
    if !cond {
        print("ASSERT FAILED: ", msg);
        abort(msg);
    }
}

fn main() {
    var tmp_root: u8[>..] = [];
    format(tmp_root, "/tmp/kact_dev_it_", kboot_ddd::now_ms());
    let _ = make_dir(tmp_root[..]);
    let _ = make_dir(str(tmp_root[..], "/sub")[..]);
    let _ = make_dir(str(tmp_root[..], "/src")[..]);

    // 1. Write kact.kcl + included sub/extra.kcl (verifies cross-file resource_deps AND root arg inheritance!)
    let main_kcl = str(tmp_root[..], "/kact.kcl");
    let sub_kcl = str(tmp_root[..], "/sub/extra.kcl");
    assert_true(write_file(sub_kcl[..], "local_resource \"lint\" { sidebar = false, cmd = \"echo ${arg.msg}\", deps = [\"./src\"] }\n"), "write sub kcl");
    var msrc: u8[>..] = [];
    msrc.append("args { msg = \"from-root-arg\" }\n");
    msrc.append("workspace { name = \"it-ws\", include = [\"sub/extra.kcl\"], ignore = [\".git\"] }\n");
    msrc.append("k8s_resource \"api\" { workload = \"api\", labels = [\"backend\", \"api\"], resource_deps = [\"lint\"], port_forwards = [\"8080:8080\"] }\n");
    assert_true(write_file(main_kcl[..], msrc[..]), "write main kcl");
    assert_true(write_file(str(tmp_root[..], "/src/a.txt")[..], "v1"), "write a.txt");

    var ws = workspace_ctx::DevWorkspace { .. };
    var loaded: u8[..255][>..] = [];
    var ak: u8[..63][>..] = []; var av: u8[..255][>..] = [];
    let lerr = kcl_loader::load_workspace(main_kcl[..], ak[..], av[..], ws, loaded);
    assert_true(!kboot_ddd::is_err(lerr), str("load_workspace failed: ", lerr.message[..])[..]);
    assert_true(loaded.len == 2, "expected 2 loaded kcl files (main + include)");
    assert_true(ws.resources.len == 2, "expected 2 resources (api + included lint)");
    assert_true(ws.resources[1].cmd[..] == "echo from-root-arg", "included file inherits root arg default");

    // 2. FileWatcher diff test
    var s1: file_watcher::FileStamp[>..] = [];
    var s2: file_watcher::FileStamp[>..] = [];
    var ch: u8[..255][>..] = [];
    file_watcher::scan_dir_iter(tmp_root[..], ws, s1);
    assert_true(write_file(str(tmp_root[..], "/src/a.txt")[..], "v2_updated_bytes"), "update a.txt");
    file_watcher::scan_dir_iter(tmp_root[..], ws, s2);
    file_watcher::diff_snapshots(s1[..], s2[..], ch);
    assert_true(ch.len == 1 && ch[0][..] == "src/a.txt", "file_watcher detected src/a.txt");

    // 3. SQLite WAL StateStore + Live Loopback Control API (:19355) + Web Dashboard + RemoteClient
    let db_path = str(tmp_root[..], "/state.db");
    var db, derr = state_store::open_and_migrate(db_path[..]);
    assert_true(!kboot_ddd::is_err(derr), "open_and_migrate");
    var sess = session_ctx::SessionState { workspace_name: ws.name, mode: "up", started_at_ms: 1000, global_gen: 1, kcl_path: kboot_ddd::clip(main_kcl[..], 255), .. };
    var ad_json: u8[>..] = [];
    session_ctx::format_arg_defs_json(ws, ad_json);
    sess.arg_defs_json = kboot_ddd::clip(ad_json[..], 1023);
    assert_true(!kboot_ddd::is_err(state_store::save_session(db, sess)), "save_session");
    var states: session_ctx::ResourceState[>..] = [];
    session_ctx::init_resource_states(ws, states);
    states[0].update_status = session_ctx::UPD_OK;
    states[0].runtime_status = session_ctx::RT_OK;
    states[0].last_pod_name = "api-123456";
    states[0].last_pod_ip = "192.168.1.10";
    assert_true(!kboot_ddd::is_err(state_store::upsert_resource(db, states[0])), "upsert api");
    assert_true(!kboot_ddd::is_err(state_store::upsert_resource(db, states[1])), "upsert lint");
    state_store::append_log(db, "api", "ok", "ready on :8080");

    var api_srv = control_api::RunningControlApi { .. };
    assert_true(control_api::start("127.0.0.1", 19355, db_path[..], api_srv), "start control_api");
    sleep_ms(100);

    var body: u8[>..] = [];
    let sc_ui = remote_client::http_call("127.0.0.1", 19355, "GET", "/", "", body);
    assert_true(find(body[..], "dev-shell") >= 0 && find(body[..], "id=\"actbar\"") < 0 &&
        find(body[..], "setAppMode") < 0 && find(body[..], "kact-view") < 0 &&
        find(body[..], "/api/ci/") < 0, "Web Dashboard opens only the development workspace");
    assert_true(find(body[..], "--surface-base") >= 0 &&
        find(body[..], "--surface-floating") >= 0 &&
        find(body[..], "--app-header-height") >= 0, "KStack Zeron design tokens embedded");
    assert_true(find(body[..], "/api/v1alpha1/view") >= 0 &&
        find(body[..], "/api/control/") >= 0 &&
        find(body[..], "ep-chip") >= 0 &&
        find(body[..], "dag-flow") >= 0, "Dashboard exposes view, control API, endpoints, and DAG");
    assert_true(find(body[..], "--kact-rc-0") >= 0 &&
        find(body[..], "--kact-rc-11") >= 0 &&
        find(body[..], "data-rcolor") >= 0, "Dashboard embeds 12-tone per-service log module colors");
    let c_khub = dev_engine_service::resource_ansi_color("khub");
    let c_kstack = dev_engine_service::resource_ansi_color("kstack");
    let c_kreg = dev_engine_service::resource_ansi_color("kregistry");
    assert_true(c_khub == dev_engine_service::resource_ansi_color("khub"), "CLI module color is deterministic");
    assert_true(c_khub != c_kstack || c_kstack != c_kreg, "CLI distinguishes service module names by color");
    assert_true(sc_ui == 200 && find(body[..], "kact dev dashboard") >= 0, "GET / returns Web Dashboard");

    let sc_h = remote_client::http_call("127.0.0.1", 19355, "GET", "/healthz", "", body);
    assert_true(sc_h == 200 && find(body[..], "\"ok\"") >= 0, "GET /healthz");

    let sc_v = remote_client::http_call("127.0.0.1", 19355, "GET", "/api/v1alpha1/view", "", body);
    assert_true(sc_v == 200 && find(body[..], "\"it-ws\"") >= 0 && find(body[..], "api-123456") >= 0, "GET /api/v1alpha1/view");
    assert_true(find(body[..], "\"argDefs\":[{\"name\":\"msg\"") >= 0 && find(body[..], "\"default\":\"from-root-arg\"") >= 0, "view exposes argDefs metadata");
    assert_true(find(body[..], "\"localPort\":8080") >= 0 && find(body[..], "\"resourceDeps\":[\"lint\"]") >= 0 && find(body[..], "\"lastFinishMs\":") >= 0, "view exposes resource spec & lastFinishMs");

    assert_true(find(body[..], "\"labels\":[\"backend\",\"api\"]") >= 0, "view preserves group and secondary label order");

    assert_true(find(body[..], "\"oneShot\":true") >= 0 && find(body[..], "\"oneShot\":false") >= 0,
        "View distinguishes local tasks from services");

    assert_true(find(body[..], "\"sidebar\":false") >= 0 && find(body[..], "\"sidebar\":true") >= 0,
        "Sidebar visibility defaults to true and keeps hidden resources in the runtime view");

    assert_true(find(body[..], "\"declarationOrder\":0") >= 0 && find(body[..], "\"declarationOrder\":1") >= 0,
        "View exposes KCL declaration order for resources in the same stage");

    let sc_t = remote_client::http_call("127.0.0.1", 19355, "POST", "/api/control/trigger", "{\"name\":\"api\",\"force\":true}", body);
    assert_true(sc_t == 200, "POST /api/control/trigger");
    var cmds: state_store::ControlCommand[>..] = [];
    state_store::drain_commands(db, cmds);
    assert_true(cmds.len == 1 && cmds[0].kind[..] == "trigger" && cmds[0].target[..] == "api" && cmds[0].payload[..] == "full", "drained trigger full cmd");

    // 4. Security & Robustness Regression Tests
    // 4a. Live CSRF / Origin / Content-Type / DNS-rebinding rejections on :19355 Control API
    assert_true(!control_api::is_control_post_authorized("Host: 127.0.0.1:19355\r\nOrigin: https://evil.example\r\nContent-Type: application/json\r\nX-Kact-Control: 1", "127.0.0.1", 19355), "cross-origin POST rejected");
    assert_true(!control_api::is_control_post_authorized("Host: evil.example:19355\r\nContent-Type: application/json\r\nX-Kact-Control: 1", "127.0.0.1", 19355), "DNS-rebinding Host rejected");
    assert_true(!control_api::is_control_post_authorized("Host: 127.0.0.1:19355\r\nContent-Type: text/plain\r\nX-Kact-Control: 1", "127.0.0.1", 19355), "text/plain CSRF POST rejected");
    assert_true(!control_api::is_control_post_authorized("Host: 127.0.0.1:19355\r\nOrigin: http://127.0.0.1:19355\r\nContent-Type: application/json", "127.0.0.1", 19355), "POST missing X-Kact-Control rejected");
    assert_true(control_api::is_control_post_authorized("Host: 127.0.0.1:19355\r\nOrigin: http://127.0.0.1:19355\r\nContent-Type: application/json; charset=utf-8\r\nX-Kact-Control: 1", "127.0.0.1", 19355), "same-origin JSON POST with X-Kact-Control allowed");
    // Verify over live TCP socket that DNS-rebinding GET on /api/k3s/ops?op=kubeconfig is blocked with 403
    let rfd = net::connect_tcp("127.0.0.1", 19355, 2000);
    assert_true(rfd > 0, "connect for dns-rebinding live test");
    let rebind_req = "GET /api/k3s/ops?op=kubeconfig HTTP/1.1\r\nHost: evil.example:19355\r\nConnection: close\r\n\r\n";
    assert_true(net::write_all(rfd, rebind_req), "send rebind req");
    var rebind_resp: u8[>..] = [];
    let _ = net::read(rfd, rebind_resp, 4096);
    net::close(rfd);
    assert_true(find(rebind_resp[..], "403 Forbidden") >= 0, "live API rejected DNS-rebinding GET with 403");
    // Verify over live TCP socket that a no-cors text/plain POST returns 403 and does NOT enqueue a command
    let cfd = net::connect_tcp("127.0.0.1", 19355, 2000);
    assert_true(cfd > 0, "connect for csrf live test");
    let csrf_req = "POST /api/control/down HTTP/1.1\r\nHost: 127.0.0.1:19355\r\nOrigin: https://attacker.test\r\nContent-Type: text/plain\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}";
    assert_true(net::write_all(cfd, csrf_req), "send csrf req");
    var csrf_resp: u8[>..] = [];
    let _ = net::read(cfd, csrf_resp, 4096);
    net::close(cfd);
    assert_true(find(csrf_resp[..], "403 Forbidden") >= 0, "live control API rejected CSRF with 403");
    state_store::drain_commands(db, cmds);
    assert_true(cmds.len == 0, "CSRF attempt did not enqueue down command");

    // 4b. CRLF injection rejected by remote_client::http_call
    assert_true(remote_client::http_call("127.0.0.1", 19355, "GET", "/healthz\r\nX-Evil: 1", "", body) < 0, "CRLF in path rejected");

    // 4c. Fixed-capacity array guard returns DomainError (no trap/crash)
    var ovf_doc = kcl_ctx::KclDoc { .. };
    let ovf_src = "k8s_resource \"many\" { port_forwards = [\"8001:80\",\"8002:80\",\"8003:80\",\"8004:80\",\"8005:80\",\"8006:80\",\"8007:80\",\"8008:80\",\"8009:80\"] }\n";
    assert_true(!kboot_ddd::is_err(kcl_ctx::parse(ovf_src, ovf_doc)), "parse ovf_doc");
    var ovf_ws = workspace_ctx::DevWorkspace { .. };
    assert_true(kboot_ddd::is_err(workspace_ctx::compile_kcl_doc(ovf_doc, ak[..], av[..], ak[..], av[..], ovf_ws)), "9 port_forwards returns validation error");

    // 4d. Workspace path traversal rejected in include / yaml / live_update.sync
    assert_true(!kcl_loader::is_safe_workspace_rel("../secret.kcl"), "reject ../ path");
    assert_true(!kcl_loader::is_safe_workspace_rel("/etc/passwd"), "reject absolute path");
    assert_true(kcl_loader::is_safe_workspace_rel("./sub/extra.kcl"), "allow safe relative path");

    // 4e. Tar Zip-Slip symlink escape rejected
    var bad_tar: u8[>..] = [];
    tar::append_entry_bytes(bad_tar, "escape-link", "../../../etc/passwd", 493, 0, tar::TYPE_SYM, "");
    tar::finish(bad_tar);
    let tar_dir = str(tmp_root[..], "/tar_out");
    assert_true(!tar::extract_to_dir(bad_tar[..], tar_dir[..]), "tar Zip-Slip symlink rejected");
    let _ = delete_dir(tar_dir[..]);

    // 4f. K8s YAML container name & inline comment stripping + image :tag stripping
    let sample_dep = "apiVersion: apps/v1\nkind: Deployment # main\nmetadata:\n  name: web-dep\n  namespace: prod\nspec:\n  template:\n    spec:\n      containers:\n        - name: app-ctr\n          image: \"localhost:5000/myapp:v1\" # pin\n";
    var dk: u8[>..] = []; var dn: u8[>..] = []; var dns: u8[>..] = []; var dcn: u8[>..] = []; var dimg: u8[>..] = [];
    k8s_adapter::inspect_yaml_doc_meta(sample_dep, dk, dn, dns, dcn, dimg);
    assert_true(dk[..] == "Deployment" && dn[..] == "web-dep" && dns[..] == "prod" && dcn[..] == "app-ctr" && dimg[..] == "localhost:5000/myapp:v1", "inspect_yaml_doc_meta extracts container name and strips comments/quotes");
    var timg = workspace_ctx::ImageSpec { name: "app", ref: "localhost:5000/myapp:latest", .. };
    var out_tag: u8[>..] = [];
    kiri_builder::compute_image_tag(timg, "payload", "", out_tag);
    assert_true(starts_with(out_tag[..], "localhost:5000/myapp:kact-") && find(out_tag[..], ":latest:") < 0, "compute_image_tag strips existing :tag");

    // 4g. replace_workspace updates DevWorkspace root fields cleanly (kact args reload path)
    var ws2 = workspace_ctx::DevWorkspace { name: "reloaded-ws", .. };
    workspace_ctx::replace_workspace(ws, ws2);
    assert_true(ws.name[..] == "reloaded-ws" && ws.resources.len == 0, "replace_workspace updates root struct");

    // 4h. Idle browser preconnect socket must not head-of-line block Control API requests
    let idle_fd = net::connect_tcp("127.0.0.1", 19355, 1000);
    assert_true(idle_fd > 0, "connect idle preconnect socket");
    sleep_ms(30);
    let t_hol0 = kboot_ddd::now_ms();
    let sc_hol = remote_client::http_call("127.0.0.1", 19355, "GET", "/healthz", "", body);
    let dt_hol = kboot_ddd::now_ms() - t_hol0;
    net::close(idle_fd);
    assert_true(sc_hol == 200 && dt_hol < 300, "idle preconnect socket did not stall /healthz");

    // 4i. K3s Control Plane admin endpoints & validation
    assert_true(k3s_admin::is_safe_k8s_name("kube-system"), "valid k8s name");
    assert_true(!k3s_admin::is_safe_k8s_name("../etc/passwd"), "path traversal rejected");
    assert_true(!k3s_admin::is_safe_k8s_name("--all-namespaces"), "leading dash flag rejected");
    var kpath: u8[>..] = [];
    assert_true(k3s_admin::build_resource_api_path("pods", "kspace", kpath) && kpath[..] == "/api/v1/namespaces/kspace/pods", "pods path");
    assert_true(k3s_admin::build_resource_api_path("deployments", "", kpath) && kpath[..] == "/apis/apps/v1/deployments", "deployments cluster path");
    assert_true(k3s_admin::build_resource_api_path("replicasets", "", kpath) && kpath[..] == "/apis/apps/v1/replicasets", "replicasets cluster path");
    assert_true(k3s_admin::build_resource_api_path("jobs", "", kpath) && kpath[..] == "/apis/batch/v1/jobs", "jobs cluster path");
    assert_true(k3s_admin::build_resource_api_path("cronjobs", "", kpath) && kpath[..] == "/apis/batch/v1/cronjobs", "cronjobs cluster path");
    assert_true(!k3s_admin::build_resource_api_path("unknown", "", kpath), "unknown kind rejected");
    let sc_k3s_ov = remote_client::http_call("127.0.0.1", 19355, "GET", "/api/k3s/overview", "", body);
    assert_true(sc_k3s_ov == 200 && find(body[..], "\"connected\":") >= 0, "GET /api/k3s/overview returns JSON");
    let sc_k3s_bad = remote_client::http_call("127.0.0.1", 19355, "GET", "/api/k3s/resources?kind=badkind", "", body);
    assert_true(sc_k3s_bad == 400, "invalid K3s resource kind returns 400");
    let sc_k3s_del_bad = remote_client::http_call("127.0.0.1", 19355, "POST", "/api/k3s/delete", "{\"kind\":\"pod\",\"ns\":\"default\",\"name\":\"--all\"}", body);
    assert_true(sc_k3s_del_bad == 400, "flag-like resource name rejected on POST /api/k3s/delete");
    let sc_k3s_rst_bad = remote_client::http_call("127.0.0.1", 19355, "POST", "/api/k3s/restart", "{\"ns\":\"default\",\"name\":\"--all\"}", body);
    assert_true(sc_k3s_rst_bad == 400, "flag-like deployment name rejected on POST /api/k3s/restart");
    assert_true(k3s_admin::is_deletable_kind("replicaset") && k3s_admin::is_deletable_kind("pv") && k3s_admin::is_deletable_kind("storageclass") && k3s_admin::is_deletable_kind("crd"), "expanded deletable kinds");
    assert_true(k3s_admin::is_cluster_scoped_kind("pv") && k3s_admin::is_cluster_scoped_kind("storageclass") && k3s_admin::is_cluster_scoped_kind("crd") && !k3s_admin::is_cluster_scoped_kind("pod"), "cluster-scoped kind classification");
    let sc_k3s_ev_bad = remote_client::http_call("127.0.0.1", 19355, "GET", "/api/k3s/events?ns=default&name=--all", "", body);
    assert_true(sc_k3s_ev_bad == 400, "flag-like object name rejected on GET /api/k3s/events");
    let sc_k3s_ap_bad = remote_client::http_call("127.0.0.1", 19355, "POST", "/api/k3s/apply", "{\"yaml\":\"\",\"dryRun\":true}", body);
    assert_true(sc_k3s_ap_bad == 400, "empty YAML rejected on POST /api/k3s/apply dryRun");
    assert_true(k3s_admin::is_safe_rbac_resource("*") && k3s_admin::is_safe_rbac_resource("pods/log") && !k3s_admin::is_safe_rbac_resource("../pods"), "RBAC wildcard and subresource validation");

    // 4j. CI Scheduler endpoints & input validation
    assert_true(ci_scheduler::is_safe_wf_rel("release.yml"), "valid workflow filename");
    assert_true(!ci_scheduler::is_safe_wf_rel("../secret.yml"), "workflow path traversal rejected");
    let sc_ci_ov = remote_client::http_call("127.0.0.1", 19355, "GET", "/api/ci/overview", "", body);
    assert_true(sc_ci_ov == 200 && find(body[..], "\"workflows\":[") >= 0 && find(body[..], "\"runs\":[") >= 0, "GET /api/ci/overview returns workflows & runs JSON");
    let sc_ci_bad = remote_client::http_call("127.0.0.1", 19355, "POST", "/api/ci/run", "{\"workflow\":\"../evil.yml\",\"event\":\"push\"}", body);
    assert_true(sc_ci_bad == 400, "POST /api/ci/run rejects path traversal workflow");

    // 4k. Multi-OS / Multi-Arch SSH Runner registry validation (including ~/.ssh/config alias + nested jump host)
    assert_true(ssh_runners::is_safe_host("4090") && ssh_runners::is_safe_host("toyou") && ssh_runners::is_safe_host("192.168.1.50"), "valid SSH hosts & aliases");
    assert_true(ssh_runners::is_safe_jump_host("4090") && ssh_runners::is_safe_jump_host("user@4090:2222"), "valid jump hosts");
    assert_true(!ssh_runners::is_safe_host("-oProxyCommand=id"), "leading-dash SSH host rejected");
    assert_true(!ssh_runners::is_safe_jump_host("-oProxyCommand=id"), "leading-dash jump host rejected");
    assert_true(!ssh_runners::is_safe_remote_path("/tmp/ok;rm -rf /", 255), "shell metacharacter in remote path rejected");
    var b64_ok: u8[>..] = [];
    ssh_runners::encode_ps_b64("ok", b64_ok);
    assert_true(b64_ok[..] == "bwBrAA==", "UTF-16LE base64 for PowerShell -EncodedCommand");
    var win_r = ssh_runners::SshRunner { host: "4090", os_kind: "windows", kact_bin: "kact.exe", .. };
    var win_probe: u8[>..] = [];
    ssh_runners::format_probe_inner(win_r, win_probe);
    assert_true(find(win_probe[..], "powershell -NoProfile -EncodedCommand ") == 0 && find(win_probe[..], "|") < 0 && find(win_probe[..], "&") < 0, "Windows probe uses metachar-free -EncodedCommand");
    let sc_ssh_cfg = remote_client::http_call("127.0.0.1", 19355, "GET", "/api/ci/ssh-config-hosts", "", body);
    assert_true(sc_ssh_cfg == 200 && find(body[..], "\"hosts\":[") >= 0, "GET /api/ci/ssh-config-hosts returns JSON");
    let sc_ssh_bad = remote_client::http_call("127.0.0.1", 19355, "POST", "/api/ci/ssh-runner/add", "{\"name\":\"bad\",\"host\":\"10.0.0.1\",\"username\":\"root\",\"os\":\"solaris\",\"arch\":\"amd64\"}", body);
    assert_true(sc_ssh_bad == 400, "unsupported SSH runner OS rejected");

    control_api::stop(api_srv);
    kboot_orm::db_close(db);
    let _ = delete_file(db_path[..]);
    let _ = delete_file(str(db_path[..], "-wal")[..]);
    let _ = delete_file(str(db_path[..], "-shm")[..]);
    let _ = delete_file(str(tmp_root[..], "/src/a.txt")[..]);
    let _ = delete_dir(str(tmp_root[..], "/src")[..]);
    let _ = delete_file(sub_kcl[..]);
    let _ = delete_dir(str(tmp_root[..], "/sub")[..]);
    let _ = delete_file(main_kcl[..]);
    let _ = delete_dir(tmp_root[..]);
    print("dev_engine_integration_tests: ALL PASSED");
}
