// Comprehensive pure K unit test suite mirroring upstream-act's package tests:
// schema, docker_policy, docker_auth, Kiri endpoint (incl. Windows npipe),
// artifacts v4 binary Protobuf wire protocol, artifactcache (out-of-order chunks, Range 206,
// restart persistence, GC), exprparser, model/anchors, commands, logger, glob.

import std;
import os;
import net;
import base64;
import .src.val;
import .src.crypto;
import .src.glob;
import .src.yaml;
import .src.tar;
import .src.expr;
import .src.model;
import .src.planner;
import .src.schema;
import .src.http;
import .src.kiri;
import .src.docker_policy;
import .src.docker_auth;
import .src.logger;
import .src.commands;
import .src.artifacts;
import .src.artifactcache;
import .src.git_repo;
import .src.cli;

var g_pass: i64 = 0;
var g_fail: i64 = 0;

fn check(cond: bool, msg: const u8[:]) {
    if cond {
        g_pass += 1;
    } else {
        g_fail += 1;
        print("[FAIL] ", msg);
    }
}

fn test_schema_suite() {
    // Mirrors upstream-act/pkg/schema/schema_test.go
    let wf1 = "on: push\njobs:\n  job-with-condition:\n    runs-on: self-hosted\n    if: success() || success('joba', 'jobb') || failure() || failure('joba', 'jobb') || always() || cancelled()\n    steps:\n    - run: exit 0\n";
    let e1 = schema::validate_workflow_yaml(wf1, true);
    check(e1.len == 0, str("schema TestAdditionalFunctions: ", e1));

    let wf2 = "on: push\njobs:\n  job-with-condition:\n    runs-on: self-hosted\n    if: success() || always('error')\n    steps:\n    - run: exit 0\n";
    let e2 = schema::validate_workflow_yaml(wf2, true);
    check(e2.len > 0 && find(e2, "Too many parameters") >= 0, str("schema TestAdditionalFunctionsFailure: ", e2));

    let wf3 = "on: push\njobs:\n  job-with-condition:\n    runs-on: self-hosted\n    steps:\n    - run: exit 0\n      if: success() || failure() || always()\n";
    let e3 = schema::validate_workflow_yaml(wf3, true);
    check(e3.len == 0, str("schema TestAdditionalFunctionsSteps: ", e3));

    let wf4 = "on: push\njobs:\n  job-with-condition:\n    runs-on: self-hosted\n    steps:\n    - run: exit 0\n      if: ${{ success() || failure() || always() }}\n";
    let e4 = schema::validate_workflow_yaml(wf4, true);
    check(e4.len == 0, str("schema TestAdditionalFunctionsStepsExprSyntax: ", e4));

    // Unknown top-level property rejected in strict mode
    let wf5 = "on: push\nbogus_top_level: 123\njobs:\n  j1:\n    runs-on: ubuntu-latest\n    steps:\n    - run: echo hi\n";
    let e5 = schema::validate_workflow_yaml(wf5, true);
    check(e5.len > 0 && find(e5, "Unknown Property bogus_top_level") >= 0, str("schema unknown property: ", e5));

    // Disallowed variable context (secrets not allowed in job `if:`)
    let wf6 = "on: push\njobs:\n  j1:\n    runs-on: ubuntu-latest\n    if: secrets.MY_SEC == 'x'\n    steps:\n    - run: echo hi\n";
    let e6 = schema::validate_workflow_yaml(wf6, true);
    check(e6.len > 0 && find(e6, "Unknown Variable Access secrets") >= 0, str("schema disallowed var in job if: ", e6));

    // Valid & invalid action.yml
    let act_ok = "name: My Action\ndescription: Test\nruns:\n  using: node20\n  main: dist/index.js\n";
    let ea1 = schema::validate_action_yaml(act_ok);
    check(ea1.len == 0, str("schema valid node20 action: ", ea1));

    let act_bad = "name: Bad\nruns:\n  using: node20\n  main: index.js\n  unknown_runs_field: 1\n";
    let ea2 = schema::validate_action_yaml(act_bad);
    check(ea2.len > 0 && find(ea2, "Unknown Property unknown_runs_field") >= 0, str("schema invalid action runs field: ", ea2));
}

fn test_docker_policy_suite() {
    // Mirrors upstream-act/pkg/container/docker_options_policy_test.go
    let r1, pe1 = docker_policy::should_restrict("auto", "-");
    check(r1 && pe1.len == 0, "policy auto with socket '-' restricts");
    let r2, pe2 = docker_policy::should_restrict("auto", "/var/run/docker.sock");
    check(!r2 && pe2.len == 0, "policy auto with real socket allows");
    let r3, pe3 = docker_policy::should_restrict("restrict", "/var/run/docker.sock");
    check(r3 && pe3.len == 0, "policy restrict always restricts");
    let r4, pe4 = docker_policy::should_restrict("allow", "-");
    check(!r4 && pe4.len == 0, "policy allow always allows");
    let _, pe5 = docker_policy::should_restrict("bogus", "");
    check(pe5.len > 0, "policy bogus rejects");

    // Rejected dangerous options
    check(docker_policy::check_restricted_options_str("--privileged", "bridge").len > 0, "policy rejects --privileged");
    check(docker_policy::check_restricted_options_str("--cap-add SYS_ADMIN", "bridge").len > 0, "policy rejects --cap-add");
    check(docker_policy::check_restricted_options_str("--env-file /etc/passwd", "bridge").len > 0, "policy rejects --env-file");
    check(docker_policy::check_restricted_options_str("--label-file /tmp/x", "bridge").len > 0, "policy rejects --label-file");
    check(docker_policy::check_restricted_options_str("--security-opt seccomp=unconfined", "bridge").len > 0, "policy rejects weak --security-opt");
    check(docker_policy::check_restricted_options_str("--pid=host", "bridge").len > 0, "policy rejects --pid=host");
    check(docker_policy::check_restricted_options_str("--ipc host", "bridge").len > 0, "policy rejects --ipc host");
    check(docker_policy::check_restricted_options_str("--uts host", "bridge").len > 0, "policy rejects --uts host");
    check(docker_policy::check_restricted_options_str("--userns host", "bridge").len > 0, "policy rejects --userns host");
    check(docker_policy::check_restricted_options_str("--cgroupns host", "bridge").len > 0, "policy rejects --cgroupns host");
    check(docker_policy::check_restricted_options_str("--device /dev/kvm", "bridge").len > 0, "policy rejects --device");
    check(docker_policy::check_restricted_options_str("--gpus all", "bridge").len > 0, "policy rejects --gpus");
    check(docker_policy::check_restricted_options_str("--volumes-from other", "bridge").len > 0, "policy rejects --volumes-from");
    check(docker_policy::check_restricted_options_str("--network host", "bridge").len > 0, "policy rejects --network host");
    check(docker_policy::check_restricted_options_str("-v /etc:/mnt", "bridge").len > 0, "policy rejects host bind -v");
    check(docker_policy::check_restricted_options_str("--mount type=bind,source=/etc,target=/mnt", "bridge").len > 0, "policy rejects --mount type=bind");

    // Safe options allowed
    check(docker_policy::check_restricted_options_str("--security-opt no-new-privileges:true", "bridge").len == 0, "policy allows no-new-privileges");
    check(docker_policy::check_restricted_options_str("--ipc private --health-cmd pg_isready --env FOO=bar --cpus 2 -v myvol:/data", "bridge").len == 0, "policy allows safe options + named volume");

    // Workflow volumes check
    var p = val::Pool { .. };
    let v_ok = val::new_arr(p);
    val::arr_push(p, v_ok, val::new_str(p, "named_vol:/data"));
    val::arr_push(p, v_ok, val::new_str(p, "/anon/dir"));
    check(docker_policy::check_workflow_volumes("container.volumes", p, v_ok).len == 0, "workflow named & anon volumes allowed");
    let v_bad = val::new_arr(p);
    val::arr_push(p, v_bad, val::new_str(p, "/var/run/docker.sock:/var/run/docker.sock"));
    check(docker_policy::check_workflow_volumes("container.volumes", p, v_bad).len > 0, "workflow host bind volume rejected");

    // keep_operator_cap_drop
    let hc = val::new_obj(p);
    let cadd = val::new_arr(p);
    val::arr_push(p, cadd, val::new_str(p, "CAP_NET_RAW"));
    val::arr_push(p, cadd, val::new_str(p, "SYS_TIME"));
    val::obj_set(p, hc, "CapAdd", cadd);
    let op_drop = val::new_arr(p);
    val::arr_push(p, op_drop, val::new_str(p, "NET_RAW"));
    docker_policy::keep_operator_cap_drop(p, hc, op_drop);
    let new_add = val::obj_get(p, hc, "CapAdd");
    check(val::arr_len(p, new_add) == 1 && val::as_str(p, val::arr_get(p, new_add, 0)) == "SYS_TIME", "keep_operator_cap_drop removes NET_RAW");
}

fn test_docker_auth_and_endpoints() {
    // Registry host extraction & normalization
    check(docker_auth::image_registry_host("ubuntu:latest") == "index.docker.io", "auth default docker hub");
    check(docker_auth::image_registry_host("ghcr.io/nektos/act:latest") == "ghcr.io", "auth ghcr.io");
    check(docker_auth::image_registry_host("localhost:5000/myimg") == "localhost:5000", "auth localhost:5000");

    // Parse Docker config.json auths (base64 user:pass + identitytoken)
    var b64_up: u8[>..] = [];
    base64::encode(b64_up, "alice:s3cr3t");
    let cfg_json = str("{\"auths\":{\"https://index.docker.io/v1/\":{\"auth\":\"", b64_up, "\"},\"ghcr.io\":{\"identitytoken\":\"tok123\"}}}");
    let ac1, ok1 = docker_auth::load_auth_from_config_json(cfg_json, "node:24", false);
    check(ok1 && ac1.username[..] == "alice" && ac1.password[..] == "s3cr3t", "auth docker hub base64 decode");
    let ac2, ok2 = docker_auth::load_auth_from_config_json(cfg_json, "ghcr.io/org/repo:1", false);
    check(ok2 && ac2.identity_token[..] == "tok123", "auth ghcr identitytoken");

    // Endpoints including Windows Named Pipe
    let ep_np, ok_np = kiri::parse_endpoint("npipe:////./pipe/kiri");
    check(ok_np && ep_np.is_pipe && ep_np.unix_path[..] == "\\\\.\\pipe\\kiri", "Kiri npipe endpoint");
    let ep_tcp, ok_tcp = kiri::parse_endpoint("tcp://127.0.0.1:2376");
    check(ok_tcp && !ep_tcp.is_unix && !ep_tcp.is_pipe && ep_tcp.tcp_port == 2376, "Kiri tcp endpoint");
    let ep_local, ok_local = kiri::parse_endpoint("/run/kiri/docker.sock");
    check(ok_local && ep_local.raw_uri[..] == "unix:///run/kiri/docker.sock", "Kiri service socket");
    let _, bad = kiri::parse_endpoint("unix://relative");
    check(!bad, "reject relative socket URI");
    let done, msg = kiri::forge_result("{\"stream\":\"building\"}\n{\"aux\":{\"ID\":\"sha256:abc\"}}\n");
    check(done && msg.len == 0, "Kiri Forge result");
    let skip, _ = kiri::forge_result("{\"fallback\":\"remote context\"}");
    check(!skip, "Kiri Forge requests tar build");
    let off, _ = kiri::forge_result("{\"native\":\"off\"}");
    check(!off, "Kiri Forge disabled");
    let failed, why = kiri::forge_result("{\"error\":\"bad instruction\"}");
    check(failed && find(why, "bad instruction") >= 0, "surface Forge errors");
    let complete, truncated = kiri::forge_result("{\"stream\":\"building\"}");
    check(complete && truncated.len > 0, "truncated Forge build must fail");
}

fn test_artifacts_v4_protobuf() {
    var td: u8[>..] = [];
    let _ = temp_dir(td);
    let art_dir = val::path_join(td, str("kact_unit_pb_", getpid()));
    let _ = val::remove_all(art_dir);
    let srv = artifacts::start(art_dir, "127.0.0.1", 0, "");
    check(srv.active && srv.port > 0, "artifact server started for protobuf test");
    if !srv.active { return; }

    let jwt = artifacts::create_auth_token(srv.auth_key[..], 42, 42, 99);
    let auth_hdr = str("Authorization: Bearer ", jwt, "\r\n");

    // 1. CreateArtifact via binary application/protobuf
    var req1: u8[>..] = [];
    artifacts::pb_put_str(req1, 1, "42");
    artifacts::pb_put_str(req1, 2, "99");
    artifacts::pb_put_str(req1, 3, "pb-artifact");
    artifacts::pb_put_i64(req1, 5, 4);

    let s1 = net::connect_tcp("127.0.0.1", srv.port, 5000);
    var rh1: u8[>..] = [];
    var rb1: u8[>..] = [];
    let c1 = http::request_on_sock(s1, "POST", "/twirp/github.actions.results.api.v1.ArtifactService/CreateArtifact",
                                   str("127.0.0.1:", srv.port), "application/protobuf", auth_hdr, req1, rh1, rb1);
    net::close(s1);
    check(c1 == 200 && find(http::header_get(rh1, "Content-Type"), "application/protobuf") >= 0, str("pb CreateArtifact 200 protobuf: ", c1));

    // Decode CreateArtifactResponse (field 1=ok bool, field 2=signed_upload_url string)
    var pos: i64 = 0;
    var ok_flag = false;
    var upload_url: u8[>..] = [];
    while pos < rb1.len {
        let tag, tok = artifacts::pb_get_varint(rb1, pos);
        if !tok { break; }
        let fn_num = tag >> 3;
        let wt = tag & 7;
        if fn_num == 1 && wt == 0 {
            let v, _ = artifacts::pb_get_varint(rb1, pos);
            ok_flag = v != 0;
        } else if fn_num == 2 && wt == 2 {
            let ln, _ = artifacts::pb_get_varint(rb1, pos);
            upload_url.append(rb1[pos..pos + (ln as! i64)]);
            pos += ln as! i64;
        } else {
            let _ = artifacts::pb_skip_field(rb1, pos, wt);
        }
    }
    check(ok_flag && find(upload_url, "/UploadArtifact?") >= 0, "pb CreateArtifactResponse decoded");

    // 2. Upload zip bytes to signedUploadUrl
    let path_idx = find(upload_url, "/twirp/");
    let up_target = if path_idx >= 0 { upload_url[path_idx..] } else { "" };
    let s2 = net::connect_tcp("127.0.0.1", srv.port, 5000);
    var rh2: u8[>..] = [];
    var rb2: u8[>..] = [];
    let c2 = http::request_on_sock(s2, "PUT", up_target, str("127.0.0.1:", srv.port), "application/octet-stream", "", "PK_FAKE_ZIP_DATA", rh2, rb2);
    net::close(s2);
    check(c2 == 201, str("pb UploadArtifact PUT 201: ", c2));

    // 3. FinalizeArtifact via binary application/protobuf
    var req3: u8[>..] = [];
    artifacts::pb_put_str(req3, 1, "42");
    artifacts::pb_put_str(req3, 2, "99");
    artifacts::pb_put_str(req3, 3, "pb-artifact");
    artifacts::pb_put_i64(req3, 4, 16);
    let s3 = net::connect_tcp("127.0.0.1", srv.port, 5000);
    var rh3: u8[>..] = [];
    var rb3: u8[>..] = [];
    let c3 = http::request_on_sock(s3, "POST", "/twirp/github.actions.results.api.v1.ArtifactService/FinalizeArtifact",
                                   str("127.0.0.1:", srv.port), "application/protobuf", auth_hdr, req3, rh3, rb3);
    net::close(s3);
    check(c3 == 200 && rb3.len > 2, str("pb FinalizeArtifact 200: ", c3));

    // 4. ListArtifacts via binary application/protobuf with StringValue name_filter
    var nf_wrap: u8[>..] = [];
    artifacts::pb_put_str(nf_wrap, 1, "pb-artifact");
    var req4: u8[>..] = [];
    artifacts::pb_put_str(req4, 1, "42");
    artifacts::pb_put_str(req4, 2, "99");
    artifacts::pb_put_bytes(req4, 3, nf_wrap);
    let s4 = net::connect_tcp("127.0.0.1", srv.port, 5000);
    var rh4: u8[>..] = [];
    var rb4: u8[>..] = [];
    let c4 = http::request_on_sock(s4, "POST", "/twirp/github.actions.results.api.v1.ArtifactService/ListArtifacts",
                                   str("127.0.0.1:", srv.port), "application/protobuf", auth_hdr, req4, rh4, rb4);
    net::close(s4);
    check(c4 == 200 && find(rb4, "pb-artifact") >= 0, "pb ListArtifacts 200 contains pb-artifact");

    // 5. GetSignedArtifactURL via binary application/protobuf -> DownloadArtifact
    var req5: u8[>..] = [];
    artifacts::pb_put_str(req5, 1, "42");
    artifacts::pb_put_str(req5, 2, "99");
    artifacts::pb_put_str(req5, 3, "pb-artifact");
    let s5 = net::connect_tcp("127.0.0.1", srv.port, 5000);
    var rh5: u8[>..] = [];
    var rb5: u8[>..] = [];
    let c5 = http::request_on_sock(s5, "POST", "/twirp/github.actions.results.api.v1.ArtifactService/GetSignedArtifactURL",
                                   str("127.0.0.1:", srv.port), "application/protobuf", auth_hdr, req5, rh5, rb5);
    net::close(s5);
    var dl_url: u8[>..] = [];
    var p5: i64 = 0;
    while p5 < rb5.len {
        let tag, tok = artifacts::pb_get_varint(rb5, p5);
        if !tok { break; }
        if (tag >> 3) == 1 && (tag & 7) == 2 {
            let ln, _ = artifacts::pb_get_varint(rb5, p5);
            dl_url.append(rb5[p5..p5 + (ln as! i64)]);
            p5 += ln as! i64;
        } else { let _ = artifacts::pb_skip_field(rb5, p5, tag & 7); }
    }
    check(c5 == 200 && find(dl_url, "/DownloadArtifact?") >= 0, "pb GetSignedArtifactURL decoded");

    let dl_idx = find(dl_url, "/twirp/");
    let s6 = net::connect_tcp("127.0.0.1", srv.port, 5000);
    var rh6: u8[>..] = [];
    var rb6: u8[>..] = [];
    let c6 = http::request_on_sock(s6, "GET", dl_url[dl_idx..], str("127.0.0.1:", srv.port), "", "", "", rh6, rb6);
    net::close(s6);
    check(c6 == 200 && rb6 == "PK_FAKE_ZIP_DATA", "pb DownloadArtifact matches uploaded bytes");

    // 6. DeleteArtifact via binary application/protobuf
    let s7 = net::connect_tcp("127.0.0.1", srv.port, 5000);
    var rh7: u8[>..] = [];
    var rb7: u8[>..] = [];
    let c7 = http::request_on_sock(s7, "POST", "/twirp/github.actions.results.api.v1.ArtifactService/DeleteArtifact",
                                   str("127.0.0.1:", srv.port), "application/protobuf", auth_hdr, req5, rh7, rb7);
    net::close(s7);
    check(c7 == 200, "pb DeleteArtifact 200");

    artifacts::stop(srv);
    let _ = val::remove_all(art_dir);
}

fn test_cache_persistence_chunks_range_gc() {
    var td: u8[>..] = [];
    let _ = temp_dir(td);
    let cdir = val::path_join(td, str("kact_unit_cache_", getpid()));
    let _ = val::remove_all(cdir);

    var srv = artifactcache::start(cdir, "127.0.0.1", 0, "");
    check(srv.active && srv.port > 0, "cache server started");
    if !srv.active { return; }

    let ext = str(srv.external_url[..]);
    let sl = rfind(ext, "/");
    let tok = ext[sl + 1..];
    let pfx = str("/", tok, "/_apis/artifactcache");
    let host = str("127.0.0.1:", srv.port);

    // 1. Reserve
    let s1 = net::connect_tcp("127.0.0.1", srv.port, 5000);
    var rh1: u8[>..] = [];
    var rb1: u8[>..] = [];
    let c1 = http::request_on_sock(s1, "POST", str(pfx, "/caches"), host, "application/json", "",
                                   "{\"key\":\"my-key-1\",\"version\":\"v1\",\"cacheSize\":10}", rh1, rb1);
    net::close(s1);
    check(c1 == 200, "cache reserve 200");
    var jp = val::Pool { .. };
    let r1, _ = val::parse_json(jp, rb1);
    let cid = val::obj_get_int(jp, r1, "cacheId", -1);
    check(cid > 0, "cache reserve returned valid cacheId");

    // 2. Upload OUT-OF-ORDER chunks: bytes 5-9 first, then bytes 0-4!
    let s2 = net::connect_tcp("127.0.0.1", srv.port, 5000);
    var rh2: u8[>..] = [];
    var rb2: u8[>..] = [];
    let c2 = http::request_on_sock(s2, "PATCH", str(pfx, "/caches/", cid), host, "application/octet-stream",
                                   "Content-Range: bytes 5-9/*\r\n", "WORLD", rh2, rb2);
    net::close(s2);
    check(c2 == 204, "cache PATCH chunk 2 (5-9) 204");

    let s3 = net::connect_tcp("127.0.0.1", srv.port, 5000);
    var rh3: u8[>..] = [];
    var rb3: u8[>..] = [];
    let c3 = http::request_on_sock(s3, "PATCH", str(pfx, "/caches/", cid), host, "application/octet-stream",
                                   "Content-Range: bytes 0-4/*\r\n", "HELLO", rh3, rb3);
    net::close(s3);
    check(c3 == 204, "cache PATCH chunk 1 (0-4) 204");

    // 3. Commit with exact size 10
    let s4 = net::connect_tcp("127.0.0.1", srv.port, 5000);
    var rh4: u8[>..] = [];
    var rb4: u8[>..] = [];
    let c4 = http::request_on_sock(s4, "POST", str(pfx, "/caches/", cid), host, "application/json", "", "{\"size\":10}", rh4, rb4);
    net::close(s4);
    check(c4 == 204, "cache commit 204");

    // 4. Download with HTTP Range 206 (bytes=2-6 -> "LLOWO")
    let s5 = net::connect_tcp("127.0.0.1", srv.port, 5000);
    var rh5: u8[>..] = [];
    var rb5: u8[>..] = [];
    let c5 = http::request_on_sock(s5, "GET", str(pfx, "/artifacts/", cid), host, "", "Range: bytes=2-6\r\n", "", rh5, rb5);
    net::close(s5);
    check(c5 == 206 && rb5 == "LLOWO", str("cache GET Range 206: ", c5, " body=", rb5));

    // 5. Full GET verifies assembled out-of-order chunks == "HELLOWORLD"
    let s6 = net::connect_tcp("127.0.0.1", srv.port, 5000);
    var rh6: u8[>..] = [];
    var rb6: u8[>..] = [];
    let c6 = http::request_on_sock(s6, "GET", str(pfx, "/artifacts/", cid), host, "", "", "", rh6, rb6);
    net::close(s6);
    check(c6 == 200 && rb6 == "HELLOWORLD", str("cache GET full assembled: ", rb6));

    // 6. Restart persistence: stop server, start brand new server on same cdir, query GET /cache!
    artifactcache::stop(srv);

    // Plant an orphan blob file to verify startup GC removes it
    let orphan_path = val::path_join(val::path_join(cdir, "blobs"), "99999");
    let _ = write_file(orphan_path, "orphan");
    check(file_exists(orphan_path), "orphan blob planted");

    var srv2 = artifactcache::start(cdir, "127.0.0.1", 0, "");
    check(srv2.active, "restarted cache server active");
    sleep_ms(100);
    check(!file_exists(orphan_path), "startup GC removed orphan blob 99999");

    let ext2 = str(srv2.external_url[..]);
    let sl2 = rfind(ext2, "/");
    let pfx2 = str("/", ext2[sl2 + 1..], "/_apis/artifactcache");
    let host2 = str("127.0.0.1:", srv2.port);
    let s7 = net::connect_tcp("127.0.0.1", srv2.port, 5000);
    var rh7: u8[>..] = [];
    var rb7: u8[>..] = [];
    let c7 = http::request_on_sock(s7, "GET", str(pfx2, "/cache?keys=my-key&version=v1"), host2, "", "", "", rh7, rb7);
    net::close(s7);
    check(c7 == 200 && find(rb7, "my-key-1") >= 0, str("cache hit persisted across restart: ", c7, " ", rb7));

    // 7. POST /clean returns 204
    let s8 = net::connect_tcp("127.0.0.1", srv2.port, 5000);
    var rh8: u8[>..] = [];
    var rb8: u8[>..] = [];
    let c8 = http::request_on_sock(s8, "POST", str(pfx2, "/clean"), host2, "application/json", "", "", rh8, rb8);
    net::close(s8);
    check(c8 == 204, "cache POST /clean 204");

    artifactcache::stop(srv2);
    let _ = val::remove_all(cdir);
}

fn test_expr_anchors_commands_glob() {
    // Nested single-quoted ${{ }} expression rewriting (regression guard)
    var p = val::Pool { .. };
    let root = val::new_obj(p);
    let gh = val::new_obj(p);
    val::obj_set_str(p, gh, "ref", "refs/heads/main");
    val::obj_set(p, root, "github", gh);
    var ctx = expr::EvalContext { root_obj: root, .. };

    let out1, e1 = expr::interpolate(p, ctx, "A=${{ github.ref }} B=${{ '${{github.ref}}' }}");
    check(e1.len == 0 && out1 == "A=refs/heads/main B=${{github.ref}}", str("nested expr quote rewrite: ", out1));

    // YAML anchors & merge keys (model/anchors_test.go)
    let ysrc = "defaults: &def\n  a: 1\n  b: 2\nmerged:\n  <<: *def\n  b: 99\n";
    let yd, ye = yaml::parse(p, ysrc);
    check(ye.len == 0 && yd >= 0, "yaml anchors parse");
    let mobj = val::obj_get(p, yd, "merged");
    check(val::obj_get_int(p, mobj, "a", 0) == 1 && val::obj_get_int(p, mobj, "b", 0) == 99, "yaml merge override");

    // Workflow patterns & gitignore globbing
    check(glob::match_path("**/*.yml", "a/b/ci.yml"), "glob doublestar match");
    check(!glob::match_path("*.yml", "a/ci.yml"), "glob single star no slash");
    check(glob::gitignore_match_lines("*.log\n!keep.log\nbuild/\n", "app.log", false), "gitignore matches app.log");
    check(!glob::gitignore_match_lines("*.log\n!keep.log\nbuild/\n", "keep.log", false), "gitignore negation !keep.log");

    // Commands streaming line buffer + secret masking
    var lg = logger::Logger { quiet: true, .. };
    var cst = commands::CmdState {
        allow_unsecure: true,
        env_obj: val::new_obj(p),
        global_env_obj: val::new_obj(p),
        step_outputs_obj: val::new_obj(p),
        step_state_obj: val::new_obj(p),
        extra_paths_arr: val::new_arr(p),
        ..
    };
    var lbuf: u8[>..] = [];
    commands::feed_stream_lines(p, lg, cst, lbuf, "::set-output name=k1::val");
    check(val::obj_get_str(p, cst.step_outputs_obj, "k1").len == 0, "partial line buffered until newline");
    commands::feed_stream_lines(p, lg, cst, lbuf, "1\n::add-mask::SUPER_SECRET\n::save-state name=s1::sv");
    check(val::obj_get_str(p, cst.step_outputs_obj, "k1") == "val1", "streamed set-output parsed live");
    commands::flush_stream_lines(p, lg, cst, lbuf);
    check(val::obj_get_str(p, cst.step_state_obj, "s1") == "sv", "flushed trailing partial line");
    var masked: u8[>..] = [];
    logger::mask_text(lg, "token=SUPER_SECRET!", masked);
    check(masked == "token=***!", "secret masked after streamed add-mask");
}

fn test_actrc_and_project_files() {
    var p = val::Pool { .. };

    // 1. pflag short-flag bundling & attached value expansion
    let e1 = val::new_arr(p);
    cli::expand_short_flag_token(p, "-rq", e1);
    check(val::arr_len(p, e1) == 2 && val::as_str(p, val::arr_get(p, e1, 0)) == "-r" && val::as_str(p, val::arr_get(p, e1, 1)) == "-q", "expand -rq");

    let e2 = val::new_arr(p);
    cli::expand_short_flag_token(p, "-Pubuntu-20.04=node:16", e2);
    check(val::arr_len(p, e2) == 2 && val::as_str(p, val::arr_get(p, e2, 0)) == "-P" && val::as_str(p, val::arr_get(p, e2, 1)) == "ubuntu-20.04=node:16", "expand -P attached");

    let e3 = val::new_arr(p);
    cli::expand_short_flag_token(p, "-P=ubuntu-22.04=node:20", e3);
    check(val::arr_len(p, e3) == 2 && val::as_str(p, val::arr_get(p, e3, 0)) == "-P" && val::as_str(p, val::arr_get(p, e3, 1)) == "ubuntu-22.04=node:20", "expand -P= attached");

    let e4 = val::new_arr(p);
    cli::expand_short_flag_token(p, "-rPfoo=bar", e4);
    check(val::arr_len(p, e4) == 3 && val::as_str(p, val::arr_get(p, e4, 0)) == "-r" && val::as_str(p, val::arr_get(p, e4, 1)) == "-P" && val::as_str(p, val::arr_get(p, e4, 2)) == "foo=bar", "expand -rPfoo=bar cluster");

    // 2. Untrusted project .actrc security filtering (mirroring cmd/actrc_test.go)
    var td: u8[>..] = [];
    temp_dir(td);
    let root_dir = val::path_join(td, str("kact_ut_actrc_", getpid(), "_", clock_ns()));
    let _ = val::mkdir_all(root_dir);
    let proj_rc = val::path_join(root_dir, ".actrc");
    let rc_content = "-P ubuntu-latest=catthehacker/ubuntu:act-latest\n-Pubuntu-20.04=node:16\n-P=ubuntu-22.04=node:20\n-rq\n-P self=-self-hosted\n-Pother=-self-hosted\n-rP self=-self-hosted\n--privileged\n--reuse --privileged\n-r --privileged\n--container-daemon-socket /var/run/docker.sock\n--container-options --privileged\n--container-options-policy allow\n--local-repository org/repo@v1=/\n--secret GITHUB_TOKEN\n--env HOME\n--env FOO=bar\n--env=TOKEN=$GITHUB_TOKEN\n--var-file ../../.aws/credentials\n--secret-file .secrets\n-W .github/workflows/ci.yml\n";
    let _ = write_file(proj_rc, rc_content);

    let out_arr = val::new_arr(p);
    cli::read_untrusted_project_actrc(p, proj_rc, out_arr);
    var joined: u8[>..] = [];
    for i in val::arr_len(p, out_arr) {
        if i > 0 { joined.push('|'); }
        joined.append(val::as_str(p, val::arr_get(p, out_arr, i)));
    }
    check(find(joined, "ubuntu-latest=catthehacker/ubuntu:act-latest") >= 0, "untrusted actrc keeps -P image");
    check(find(joined, "ubuntu-20.04=node:16") >= 0, "untrusted actrc keeps attached -Pubuntu-20.04=node:16");
    check(find(joined, "ubuntu-22.04=node:20") >= 0, "untrusted actrc keeps -P=ubuntu-22.04=node:20");
    check(find(joined, "-r|-q") >= 0, "untrusted actrc keeps safe cluster -rq");
    check(find(joined, "FOO=bar") >= 0, "untrusted actrc keeps --env FOO=bar");
    check(find(joined, "--env=TOKEN=$GITHUB_TOKEN") >= 0, "untrusted actrc does NOT expand $VAR");
    check(find(joined, "--secret-file|.secrets") >= 0, "untrusted actrc keeps local .secrets");
    check(find(joined, "-self-hosted") < 0, "untrusted actrc rejects all -self-hosted vectors");
    check(find(joined, "--privileged") < 0, "untrusted actrc rejects --privileged & trailing vectors");
    check(find(joined, "docker.sock") < 0, "untrusted actrc rejects --container-daemon-socket");
    check(find(joined, "credentials") < 0, "untrusted actrc rejects .. traversal");
    check(find(joined, "HOME") < 0, "untrusted actrc rejects bare --env HOME");
    check(find(joined, "GITHUB_TOKEN") == find(joined, "$GITHUB_TOKEN") + 1, "untrusted actrc rejects --secret GITHUB_TOKEN");

    // 3. Project file symlink containment (mirroring cmd/project_files_test.go)
    let wd = val::path_join(root_dir, "proj");
    let outside = val::path_join(root_dir, "outside.secrets");
    let _ = val::mkdir_all(wd);
    let _ = write_file(outside, "LEAK=1\n");
    let inside_real = val::path_join(wd, "real.env");
    let _ = write_file(inside_real, "OK=1\n");
    let esc_link = val::path_join(wd, ".secrets");
    let safe_link = val::path_join(wd, ".env");
    let _ = symlink(outside, esc_link);
    let _ = symlink(inside_real, safe_link);

    check(cli::escapes_workdir(wd, esc_link), "symlink escaping workdir detected");
    check(!cli::escapes_workdir(wd, safe_link), "in-workdir symlink allowed");
    check(!cli::escapes_workdir(wd, outside), "explicit outside path trusted as given");

    let sec_obj = val::new_obj(p);
    check(!cli::read_project_dotenv_file(p, wd, esc_link, sec_obj, true), "read_project_dotenv_file refuses escaping symlink");
    check(!val::obj_has(p, sec_obj, "LEAK"), "leaked secret not loaded");
    let env_obj = val::new_obj(p);
    check(cli::read_project_dotenv_file(p, wd, safe_link, env_obj, false), "read_project_dotenv_file allows in-workdir symlink");
    check(val::obj_get_str(p, env_obj, "OK") == "1", "safe env loaded");

    let _ = val::remove_all(root_dir);
}

fn test_full_container_options() {
    let b1, ok1 = kiri::parse_byte_size("512m");
    check(ok1 && b1 == 536870912, "parse_byte_size 512m");
    let b2, ok2 = kiri::parse_byte_size("1.5g");
    check(ok2 && b2 == 1610612736, "parse_byte_size 1.5g");
    let b3, ok3 = kiri::parse_byte_size("64kb");
    check(ok3 && b3 == 65536, "parse_byte_size 64kb");

    var p = val::Pool { .. };
    let cfg = val::new_obj(p);
    let hc = val::new_obj(p);
    let env_a = val::new_arr(p);
    let binds_a = val::new_arr(p);
    let mounts_a = val::new_arr(p);
    let opts = "--cpus 1.5 --memory 512m --memory-swap -1 --shm-size 64m --pids-limit 256 --ulimit nofile=1024:2048 --device /dev/null:/dev/null:r --gpus all --mount type=bind,source=/a,target=/b,readonly --pid host --ipc shareable --uts host --cgroupns private --dns 8.8.8.8 --dns-search example.local --dns-opt ndots:2 --label app=kact -l tier=test --read-only --tmpfs /tmp:rw,size=32m --group-add wheel --domainname localdomain --stop-signal SIGTERM --oom-kill-disable --volumes-from data1";
    kiri::apply_container_options(p, cfg, hc, env_a, binds_a, opts, mounts_a);

    check(val::obj_get_int(p, hc, "NanoCpus", 0) == 1500000000, "NanoCpus 1.5");
    check(val::obj_get_int(p, hc, "Memory", 0) == 536870912, "Memory 512m");
    check(val::obj_get_int(p, hc, "MemorySwap", 0) == -1, "MemorySwap -1");
    check(val::obj_get_int(p, hc, "ShmSize", 0) == 67108864, "ShmSize 64m");
    check(val::obj_get_int(p, hc, "PidsLimit", 0) == 256, "PidsLimit 256");
    check(val::obj_get_bool(p, hc, "ReadonlyRootfs", false), "ReadonlyRootfs");
    check(val::obj_get_bool(p, hc, "OomKillDisable", false), "OomKillDisable");
    check(val::obj_get_str(p, hc, "PidMode") == "host", "PidMode host");
    check(val::obj_get_str(p, hc, "IpcMode") == "shareable", "IpcMode shareable");
    check(val::obj_get_str(p, hc, "UTSMode") == "host", "UTSMode host");
    check(val::obj_get_str(p, hc, "CgroupnsMode") == "private", "CgroupnsMode private");
    check(val::obj_get_str(p, cfg, "Domainname") == "localdomain", "Domainname");
    check(val::obj_get_str(p, cfg, "StopSignal") == "SIGTERM", "StopSignal");
    let ul = val::obj_get(p, hc, "Ulimits");
    check(ul >= 0 && val::arr_len(p, ul) == 1 && val::obj_get_str(p, val::arr_get(p, ul, 0), "Name") == "nofile" && val::obj_get_int(p, val::arr_get(p, ul, 0), "Hard", 0) == 2048, "Ulimits nofile");
    let devs = val::obj_get(p, hc, "Devices");
    check(devs >= 0 && val::arr_len(p, devs) == 1 && val::obj_get_str(p, val::arr_get(p, devs, 0), "CgroupPermissions") == "r", "Devices /dev/null");
    let gpus = val::obj_get(p, hc, "DeviceRequests");
    check(gpus >= 0 && val::arr_len(p, gpus) == 1 && val::obj_get_int(p, val::arr_get(p, gpus, 0), "Count", 0) == -1, "DeviceRequests gpus=all");
    check(val::arr_len(p, mounts_a) == 1 && val::obj_get_str(p, val::arr_get(p, mounts_a, 0), "Target") == "/b" && val::obj_get_bool(p, val::arr_get(p, mounts_a, 0), "ReadOnly", false), "Mounts bind readonly");
    let lbs = val::obj_get(p, cfg, "Labels");
    check(lbs >= 0 && val::obj_get_str(p, lbs, "app") == "kact" && val::obj_get_str(p, lbs, "tier") == "test", "Labels");
    let tmpfs = val::obj_get(p, hc, "Tmpfs");
    check(tmpfs >= 0 && val::obj_get_str(p, tmpfs, "/tmp") == "rw,size=32m", "Tmpfs");
    let dns = val::obj_get(p, hc, "Dns");
    check(dns >= 0 && val::arr_len(p, dns) == 1 && val::as_str(p, val::arr_get(p, dns, 0)) == "8.8.8.8", "Dns");
    let vf = val::obj_get(p, hc, "VolumesFrom");
    check(vf >= 0 && val::arr_len(p, vf) == 1 && val::as_str(p, val::arr_get(p, vf, 0)) == "data1", "VolumesFrom");
}

fn test_expr_js_coercion_and_edge_cases() {
    var p = val::Pool { .. };
    let root = val::new_obj(p);
    let items = val::new_arr(p);
    let o1 = val::new_obj(p); val::obj_set_str(p, o1, "name", "alpha"); val::arr_push(p, items, o1);
    let o2 = val::new_obj(p); val::obj_set_str(p, o2, "name", "beta");  val::arr_push(p, items, o2);
    val::obj_set(p, root, "items", items);
    var ctx = expr::EvalContext { root_obj: root, .. };

    let b1, e1 = expr::eval_bool(p, ctx, "true == 1", expr::STATUS_NONE);
    check(e1.len == 0 && b1, "expr true == 1");
    let b2, e2 = expr::eval_bool(p, ctx, "'' == 0", expr::STATUS_NONE);
    check(e2.len == 0 && b2, "expr '' == 0");
    let b3, e3 = expr::eval_bool(p, ctx, "null == false", expr::STATUS_NONE);
    check(e3.len == 0 && b3, "expr null == false");
    let b4, e4 = expr::eval_bool(p, ctx, "contains(items.*.name, 'beta')", expr::STATUS_NONE);
    check(e4.len == 0 && b4, "expr items.*.name deref");
    let s5, e5 = expr::interpolate(p, ctx, "${{ join(items.*.name, ',') }}");
    check(e5.len == 0 && s5 == "alpha,beta", str("expr join star deref: ", s5));
    let s6, e6 = expr::interpolate(p, ctx, "${{ format('hello {0} {{escaped}}', 'world') }}");
    check(e6.len == 0 && s6 == "hello world {escaped}", str("expr format escaped braces: ", s6));
    let s7, e7 = expr::interpolate(p, ctx, "${{ false && 'no' || 'yes' }}");
    check(e7.len == 0 && s7 == "yes", str("expr ternary short-circuit: ", s7));
}

fn test_cancel_slots_locks_and_insecure_secrets() {
    // 1. Atomic cancel slots
    let s1 = cancel_slot_alloc();
    let s2 = cancel_slot_alloc();
    check(s1 >= 0 && s2 >= 0 && s1 != s2, "cancel_slot_alloc unique");
    check(!cancel_slot_get(s1) && !cancel_slot_get(s2), "cancel_slot initial false");
    cancel_slot_set(s1);
    check(cancel_slot_get(s1) && !cancel_slot_get(s2), "cancel_slot_set isolated");
    cancel_slot_free(s1);
    cancel_slot_free(s2);

    // 2. Global cancel flag request/reset & stdout lock
    reset_cancel();
    check(!is_cancelled(), "reset_cancel clears flag");
    request_cancel();
    check(is_cancelled(), "request_cancel sets flag");
    reset_cancel();
    check(!is_cancelled(), "reset_cancel clears again");
    stdout_lock();
    stdout_unlock();
    check(true, "stdout_lock/unlock succeeds");

    // 3. git_repo atomic lockfile
    var td: u8[>..] = [];
    temp_dir(td);
    let lp = val::path_join(td, str("kact_ut_lock_", getpid(), "_", clock_ns(), ".lock"));
    check(git_repo::acquire_dir_lock(lp, 1000), "acquire_dir_lock first succeeds");
    check(!git_repo::acquire_dir_lock(lp, 60), "acquire_dir_lock contested times out");
    git_repo::release_dir_lock(lp);
    check(git_repo::acquire_dir_lock(lp, 1000), "acquire_dir_lock succeeds after release");
    git_repo::release_dir_lock(lp);

    // 4. Logger insecure_secrets skips masking
    var lg_insec = logger::Logger { quiet: true, insecure_secrets: true, .. };
    logger::add_mask(lg_insec, "SECRET123");
    var raw_out: u8[>..] = [];
    logger::mask_text(lg_insec, "val=SECRET123", raw_out);
    check(raw_out == "val=SECRET123", "insecure_secrets preserves secret unmasked");
}

fn main() {
    test_schema_suite();
    test_docker_policy_suite();
    test_docker_auth_and_endpoints();
    test_artifacts_v4_protobuf();
    test_cache_persistence_chunks_range_gc();
    test_expr_anchors_commands_glob();
    test_actrc_and_project_files();
    test_full_container_options();
    test_expr_js_coercion_and_edge_cases();
    test_cancel_slots_locks_and_insecure_secrets();

    print("UNIT SUITE RESULT: PASSED=", g_pass, " FAILED=", g_fail);
    if g_fail > 0 { exit(1); }
}
