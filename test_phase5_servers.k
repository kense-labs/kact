import std;
import os;
import net;
import src.val;
import src.crypto;
import src.http;
import src.logger;
import src.commands;
import src.artifacts;
import src.artifactcache;

fn http_call(port: i32, method: const u8[:], target: const u8[:], hdrs: const u8[:], body: const u8[:], out_body: u8[>..]&) -> i32 {
    let sock = net::connect_tcp("127.0.0.1", port, 5000);
    assert(sock > 0);
    let _ = net::set_timeout(sock, 5000, 5000);
    var rh: u8[>..] = [];
    let code = wire_http::request_on_sock(sock, method, target, str("127.0.0.1:", port), "", hdrs, body, rh, out_body);
    net::close(sock);
    assert(code > 0);
    return code;
}

fn main() {
    // 1. Test logger secret masking
    var lg = logger::Logger { quiet: true, .. };
    logger::add_mask(lg, "super-secret\nline2-secret");
    var m1: u8[>..] = [];
    logger::mask_text(lg, "token=super-secret and line2-secret!", m1);
    assert(m1 == "token=*** and ***!");
    print("[ok] logger masking\n");

    // 2. Test commands & env file parsing
    var p = val::Pool { .. };
    let env_obj = val::new_obj(p);
    let out_obj = val::new_obj(p);
    let state_obj = val::new_obj(p);
    let paths_arr = val::new_arr(p);
    commands::parse_env_file(p, "FOO=bar=baz\nMULTI<<EOF\nline1\nline2\nEOF\nNODE_OPTIONS=bad\nEMPTY=\n", env_obj, true);
    assert(val::obj_get_str(p, env_obj, "FOO") == "bar=baz");
    assert(val::obj_get_str(p, env_obj, "MULTI") == "line1\nline2");
    assert(val::obj_get(p, env_obj, "NODE_OPTIONS") < 0);
    assert(val::obj_get_str(p, env_obj, "EMPTY") == "");

    var cs = commands::CmdState {
        allow_unsecure: true,
        env_obj: env_obj,
        global_env_obj: env_obj,
        step_outputs_obj: out_obj,
        step_state_obj: state_obj,
        extra_paths_arr: paths_arr,
        ..
    };
    commands::process_output(p, lg, cs, "::set-output name=res::hello%0Aworld\n::save-state name=st::s1\n::add-path::/opt/custom\n::stop-commands::endtok\n::set-output name=res::ignored\n::endtok::\n::set-output name=res2::ok\n");
    assert(val::obj_get_str(p, out_obj, "res") == "hello\nworld");
    assert(val::obj_get_str(p, out_obj, "res2") == "ok");
    assert(val::obj_get_str(p, state_obj, "st") == "s1");
    assert(val::arr_len(p, paths_arr) == 1);
    print("[ok] commands & env file\n");

    // 3. Test artifacts v3 & v4 server + auth + path traversal protection
    var td: u8[>..] = [];
    temp_dir(td);
    let tmp_art = str(td, "/kact_test_art_", getpid());
    let _ = val::remove_all(tmp_art);
    var asrv = artifacts::start(tmp_art, "127.0.0.1", 0, "");
    assert(asrv.active && asrv.port > 0);
    let tok = artifacts::create_auth_token(asrv.auth_key[..], 1, 1, 1);
    let auth_hdr = str("Authorization: Bearer ", tok, "\r\n");

    // Unauthorized without bearer
    var b: u8[>..] = [];
    assert(http_call(asrv.port, "GET", "/_apis/pipelines/workflows/1/artifacts", "", "", b) == 401);

    // Path traversal rejected
    b.clear();
    assert(http_call(asrv.port, "PUT", "/upload/1?itemPath=../escape.txt", auth_hdr, "evil", b) == 400);

    // V3 upload -> list -> download -> get file
    b.clear();
    assert(http_call(asrv.port, "POST", "/_apis/pipelines/workflows/1/artifacts", auth_hdr, "{\"Name\":\"test\"}", b) == 200);
    assert(find(b, "/upload/1") >= 0);

    b.clear();
    assert(http_call(asrv.port, "PUT", "/upload/1?itemPath=myart/hello.txt", auth_hdr, "hello artifact!", b) == 200);
    b.clear();
    assert(http_call(asrv.port, "GET", "/download/1?itemPath=myart", auth_hdr, "", b) == 200);
    assert(find(b, "myart/hello.txt") >= 0);
    b.clear();
    assert(http_call(asrv.port, "GET", "/artifact/1/myart/hello.txt", auth_hdr, "", b) == 200);
    assert(b == "hello artifact!");

    // V4 CreateArtifact -> UploadArtifact -> FinalizeArtifact -> ListArtifacts -> GetSignedArtifactURL -> DownloadArtifact
    b.clear();
    let st_c = http_call(asrv.port, "POST", "/twirp/github.actions.results.api.v1.ArtifactService/CreateArtifact",
        str(auth_hdr, "Content-Type: application/json\r\n"),
        "{\"workflow_run_backend_id\":\"1\",\"workflow_job_run_backend_id\":\"1\",\"name\":\"v4art\",\"version\":4}", b);
    assert(st_c == 200);
    let jc, errc = val::parse_json(p, b);
    assert(errc.len == 0);
    let up_url = str(val::obj_get_str(p, jc, "signedUploadUrl"));
    let up_idx = find(up_url, "/twirp/");
    assert(up_idx > 0);
    let up_target = str(up_url[up_idx..], "&comp=block");

    b.clear();
    assert(http_call(asrv.port, "PUT", up_target, "", "PK\x03\x04zipdata", b) == 201);

    b.clear();
    assert(http_call(asrv.port, "POST", "/twirp/github.actions.results.api.v1.ArtifactService/GetSignedArtifactURL",
        str(auth_hdr, "Content-Type: application/json\r\n"),
        "{\"workflow_run_backend_id\":\"1\",\"workflow_job_run_backend_id\":\"1\",\"name\":\"v4art\"}", b) == 200);
    let jd, errd = val::parse_json(p, b);
    assert(errd.len == 0);
    let dl_url = str(val::obj_get_str(p, jd, "signedUrl"));
    let dl_idx = find(dl_url, "/twirp/");
    assert(dl_idx > 0);

    b.clear();
    assert(http_call(asrv.port, "GET", dl_url[dl_idx..], "", "", b) == 200);
    assert(b == "PK\x03\x04zipdata");

    artifacts::stop(asrv);
    let _ = val::remove_all(tmp_art);
    print("[ok] artifacts server v3 + v4\n");

    // 4. Test artifactcache server
    let tmp_cache = str(td, "/kact_test_cache_", getpid());
    let _ = val::remove_all(tmp_cache);
    var csrv = artifactcache::start(tmp_cache, "127.0.0.1", 0, "");
    assert(csrv.active && csrv.port > 0);
    let ext = str(csrv.external_url[..]);
    let tok_pos = rfind(ext, "/");
    let cprefix = str(ext[tok_pos..], "/_apis/artifactcache");

    // Miss initially (204)
    b.clear();
    assert(http_call(csrv.port, "GET", str(cprefix, "/cache?keys=mykey&version=v1"), "", "", b) == 204);

    // Reserve -> Upload -> Commit -> Hit -> Download
    b.clear();
    assert(http_call(csrv.port, "POST", str(cprefix, "/caches"), "Content-Type: application/json\r\n",
        "{\"key\":\"mykey-123\",\"version\":\"v1\",\"cacheSize\":11}", b) == 200);
    let jres, _ = val::parse_json(p, b);
    let cid = val::obj_get_int(p, jres, "cacheId", 0);
    assert(cid > 0);

    b.clear();
    assert(http_call(csrv.port, "PATCH", str(cprefix, "/caches/", cid), "Content-Range: bytes 0-10/*\r\n", "hello cache", b) == 204);
    b.clear();
    assert(http_call(csrv.port, "POST", str(cprefix, "/caches/", cid), "Content-Type: application/json\r\n", "{\"size\":11}", b) == 204);

    b.clear();
    assert(http_call(csrv.port, "GET", str(cprefix, "/cache?keys=mykey&version=v1"), "", "", b) == 200);
    assert(find(b, "mykey-123") >= 0);

    b.clear();
    assert(http_call(csrv.port, "GET", str(cprefix, "/artifacts/", cid), "", "", b) == 200);
    assert(b == "hello cache");

    artifactcache::stop(csrv);
    let _ = val::remove_all(tmp_cache);
    print("[ok] artifactcache server\n");

    print("PHASE 5 SERVERS ALL PASSED\n");
}
