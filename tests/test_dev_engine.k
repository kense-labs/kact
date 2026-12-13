// Integration Test: KCL Loader (with include), SQLite WAL StateStore, FileWatcher,
// and Live Loopback :10350 Control API + Embedded Web Dashboard + RemoteClient.

import std;
import os;
import kboot_ddd;
import kboot_orm;
import kact from "..";
import kact.src.domain.workspace_ctx;
import kact.src.domain.session_ctx;
import kact.src.infrastructure.kcl_loader;
import kact.src.infrastructure.state_store;
import kact.src.infrastructure.file_watcher;
import kact.src.interfaces.control_api;
import kact.src.interfaces.remote_client;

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

    // 1. Write kact.kcl + included sub/extra.kcl
    let main_kcl = str(tmp_root[..], "/kact.kcl");
    let sub_kcl = str(tmp_root[..], "/sub/extra.kcl");
    assert_true(write_file(sub_kcl[..], "local_resource \"lint\" { cmd = \"echo lint\", deps = [\"./src\"] }\n"), "write sub kcl");
    var msrc: u8[>..] = [];
    msrc.append("workspace { name = \"it-ws\", include = [\"sub/extra.kcl\"], ignore = [\".git\"] }\n");
    msrc.append("k8s_resource \"api\" { workload = \"api\", port_forwards = [\"8080:8080\"] }\n");
    assert_true(write_file(main_kcl[..], msrc[..]), "write main kcl");
    assert_true(write_file(str(tmp_root[..], "/src/a.txt")[..], "v1"), "write a.txt");

    var ws = workspace_ctx::DevWorkspace { .. };
    var loaded: u8[..255][>..] = [];
    var ak: u8[..63][>..] = []; var av: u8[..255][>..] = [];
    let lerr = kcl_loader::load_workspace(main_kcl[..], ak[..], av[..], ws, loaded);
    assert_true(!kboot_ddd::is_err(lerr), str("load_workspace failed: ", lerr.message[..])[..]);
    assert_true(loaded.len == 2, "expected 2 loaded kcl files (main + include)");
    assert_true(ws.resources.len == 2, "expected 2 resources (api + included lint)");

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
    assert_true(sc_ui == 200 && find(body[..], "kact dev dashboard") >= 0, "GET / returns Web Dashboard");

    let sc_h = remote_client::http_call("127.0.0.1", 19355, "GET", "/healthz", "", body);
    assert_true(sc_h == 200 && find(body[..], "\"ok\"") >= 0, "GET /healthz");

    let sc_v = remote_client::http_call("127.0.0.1", 19355, "GET", "/api/v1alpha1/view", "", body);
    assert_true(sc_v == 200 && find(body[..], "\"it-ws\"") >= 0 && find(body[..], "api-123456") >= 0, "GET /api/v1alpha1/view");

    let sc_t = remote_client::http_call("127.0.0.1", 19355, "POST", "/api/control/trigger", "{\"name\":\"api\",\"force\":true}", body);
    assert_true(sc_t == 200, "POST /api/control/trigger");
    var cmds: state_store::ControlCommand[>..] = [];
    state_store::drain_commands(db, cmds);
    assert_true(cmds.len == 1 && cmds[0].kind[..] == "trigger" && cmds[0].target[..] == "api" && cmds[0].payload[..] == "full", "drained trigger full cmd");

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
